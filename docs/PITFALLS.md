# Plan A 复现踩坑清单

> 一套 Google Play 多商品订阅「Item 级换购」链路（30 GB + Add-on → AI Ultra）的实测记录。
> 已脱敏：不含任何账号、邮箱、卡号、订单号、token、内网地址、主机名与本机路径。

---

## 0. 一句话结论

**脚本本身没问题，真正的门槛全在 Play 侧：计费国家、付款方式、订阅状态。**
三步都跑通过的判据只有一个：

```
Google One 应用首页「当前方案」= Google AI Ultra
```

Play 订阅页显示有 Ultra **不代表**权益已开通。

---

## 1. 环境层

### 1.1 frida 版本必须 16.x，且与设备端完全一致
- 现象：`等待 Frida 事件超时：ready`
- 原因：主机 frida 与 `frida-server` 版本不一致，脚本注入后 BillingClient 无法就绪
- 处理：主机装 `frida==16.x` 到独立 venv（不要动系统那份），设备推同版本 `frida-server`，路径固定为 `/data/local/tmp/frida-server-<version>`

### 1.2 adb 必须是 root
- 现象：`adb: error: failed to get feature set: device offline`、回查 `library.db` 失败
- 原因：`adb root` 会重启 adbd，连接短暂 offline；若脚本运行中触发，后续所有 adb 操作全崩
- 处理：**跑脚本之前先手动 `adb root` 并确认 `id` 为 `uid=0`**，让脚本里的 `ensure_root()` 直接跳过

### 1.3 模拟器联网方式决定能否出网
- 桥接模式：设备直连局域网，需要局域网内有可用代理
- NAT 模式：设备经宿主机出网，宿主机的代理/TUN 自动生效
- 现象：Play 商店一直「请重试」
- 原因：Wi-Fi 配置里写死了失效的静态代理（`ProxySettings=STATIC`）
- 处理：切 NAT，或把代理改成可用地址；`cmd wifi` 在 Android 12 无 proxy 子命令，改配置文件会被服务重写

### 1.4 NAT 模式下必须设置全局代理
```
adb shell settings put global http_proxy <GATEWAY>:<PROXY_PORT>
```
- NAT 模式下 `<GATEWAY>` 通常就是宿主机的回环（如 `10.0.2.2`）
- **注意**：工具原版 `ensure_network()` 会执行 `settings put global http_proxy :0` 把代理清掉，在 NAT 模式下等于立刻断网，Play 收银台拉不起来 → 需要改成本地补丁：保留代理

### 1.5 磁盘
- frida-server 解压后 100 MB+，模拟器镜像十几 GB，别放系统盘

---

## 2. 账号层（最容易误判的地方）

### 2.1 商品目录由**计费国家**决定，不是账号“国家”
- 判据：目录里有没有 `g1.30gb`
- 没有 = 该账号计费国家不在美区，第一步组不出来
- `g1.30gb` 只在美区目录出现

### 2.2 没有付款方式 → 目录回落到设备侧商店国家
- 现象：同一个账号，网页显示国家是 US，设备上查到的却是本地货币价目、且没有 30 GB
- 原因：Play 的商店国家由**付款方式所在国家**决定；没有付款方式时按设备/账号缓存回落
- 处理：给账号加一张对应国家的卡（账单地址也要对），目录立刻变

### 2.3 Play 的 `country<account>` 是**加号时刻**写下的缓存
- 加号时出口 IP 在哪个国家，就记哪个
- 现象：刚移除旧账号的几分钟内，查询用的是旧账号的价目 → 误判成“美区”
- 处理：换号后**等缓存收敛再查**，别拿第一次结果下结论

### 2.4 促销/后台授予的权益不出现在 Play 订阅列表
- 现象：Google One 显示某项会员权益，但 `queryPurchasesAsync` 返回空
- 结论：这类权益不影响第一步（Play 认为你无订阅），但会干扰“当前方案”的判断

### 2.5 第一步要求账号**没有**活跃 Google One 订阅

---

## 3. 脚本层

### 3.1 收银台 `code=0` 只代表“弹窗拉起成功”
不代表 Play 接受你的参数。真正的结果看 `ProxyBillingActivity` 的 `responseCode`。

### 3.2 `library.db` 才是可靠的回查源
- `queryPurchasesAsync` 在注入环境里会超时或返回空列表，别用它做判据
- 回查方式：
```
adb shell cp /data/data/com.android.vending/databases/library.db /data/local/tmp/lib.db
adb pull /data/local/tmp/lib.db
# 表 ownership，字段 inapp_purchase_data 是 JSON
```

### 3.3 library JSON 的两种形态
| 订阅形态 | `productIds` | 说明 |
|---|---|---|
| 多商品 | `['g1.30gb','g1.ai.pro']` | 直接读 |
| 单商品 | `null` | 只能从 `doc_id`（`subs:<pkg>:<sku>`）反推 |

解析函数若强制要求 `productIds`，单项订阅会被过滤掉 → 轮询永远匹配不到。

### 3.4 阶段校验会拦住跨阶段
状态文件要求 `last_stage` 和 `products` 完全匹配，才能进入下一阶段。手工改状态文件恢复时要两个字段一起改。

### 3.5 一个账号一个别名 = 一个状态文件
不同账号的 token 绝不能混用，混了必然 `state 不匹配`。

---

## 4. Play 行为层（最容易踩的坑）

### 4.1 `WITHOUT_PRORATION` = 立即生效、不立即扣费
账单挂到下一个周期。这是“免费一个月”的来源，不是永久免费。

### 4.2 移除基础项经常被**延后到周期末**
- 现象：第三步提交成功，但商品集合一直不变，下次付款金额里仍含旧项的价钱
- 工具对此有专门的 deferred 分支（同 token + 商品集合不变也算成功）
- **别把这个当成真正的完成**

### 4.3 关键结论：基础项不移除，权益不生效
Google One 的会员等级按订阅的**基础项**判定：

| 订阅内容 | Google One 显示 |
|---|---|
| `g1.30gb` + `g1.ai.pro` | Lite（30 GB），AI 项不生效 |
| 只剩 `g1.ai.pro` | **Google AI Ultra**，权益立即开通 |

所以第三步不是“省钱步骤”，而是**开通权益的必要步骤**。

### 4.4 已取消续订的订阅不接受方案变更
- 现象：第三步连拉多次，`code=0` 但 Play 秒退
- 证据：`ProxyBillingActivity: Activity finished with resultCode 3 and billing's responseCode: 6`
- 原因：`autoRenewing = False` 的订阅，服务端直接 ERROR，换购/增删项全部失败
- 处理：先把续订恢复成 True，再做方案变更

### 4.5 responseCode 速查
| code | 含义 | 常见原因 |
|---|---|---|
| 0 | OK | 正常 |
| 4 | ITEM_UNAVAILABLE | 商品/地区不支持 |
| 5 | DEVELOPER_ERROR | 参数组合非法（如单商品订阅用 item 级替换） |
| 6 | ERROR | 订阅状态不允许该操作（常见于已取消续订） |

### 4.6 item 级替换只对多商品订阅有效
单商品订阅用 `SubscriptionProductReplacementParams` 会直接 `DEVELOPER_ERROR`。
这也是为什么第一步必须有两个 item 作锚点。

---

## 5. 权益验证（三步都做完后）

按顺序看三处，全对才算成功：

1. **Google One 首页**「当前方案」= Google AI Ultra，按钮为「管理」而不是「升级」
2. **Google One 福利页**列出对应权益（存储空间、Gemini 倍数等）
3. **Play 订阅页**套装只剩一项，下次付款金额等于该单项价格

---

## 6. 资金与止损

- 每一步都会**真扣款**，没有“模拟下单”
- 账号从设备移除 **≠ 退订**：订阅跟账号走，服务器照扣
- 退订路径：Play → 付款和订阅 → 订阅 → 取消；或网页版订阅管理页
- 出现异常下单记录时，先查 Play 的「预算与开支」页看是否有「已退款」标记

---

## 7. 最短可行路径

1. 账号确认：目录里有 `g1.30gb`（美区 + 已绑卡 + 无活跃订阅）
2. 环境确认：`adb root` 通过、frida 16.x 双向一致、设备出网正常
3. 只读查询：能列出全部 offer，才继续
4. 第一步：`30GB + Add-on`，付款后回查 `library.db` 得到 token
5. 第二步：保留基础项，把 Add-on 用 `WITHOUT_PRORATION` 换成目标项
6. 第三步：移除基础项（可能要重试；成功后方案才切换）
7. 三处验证 + 记录下次付款金额与日期

---

## 8. 已知风险

- Play 的服务端策略随时可能变，本文所有行为都是**某一时刻的实测**
- 短时间多次换购容易触发风控复核，极端情况下权益被撤销并退款
- 上述流程只适用于自己的账号与合规支付方式
