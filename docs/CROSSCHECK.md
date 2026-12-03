# 手册 vs 工具实际行为 · 交叉核对

> 对照 `docs/AI_RUNBOOK.md` / `docs/PITFALLS.md` 的说法，逐条核对工具本体
> （`Google_AI_Ultra` 包里的 `multiline_ultra.py`、`plan_a_device.py`）。
> 行号对应该包的解压副本，用于判断「手册说的坑，工具到底有没有」。
> MIT 允许改；核对的目的是知道**哪一步必须人工兜底**。

## 结论速览

| 手册的说法 | 工具实际实现 | 判定 |
|---|---|---|
| PITFALLS 1.4：`ensure_network()` 会清代理 | `plan_a_device.py:186` `settings put global http_proxy :0` + force-stop clash | ✅ 属实，NAT 模式必断网 |
| PITFALLS 3.3：单商品订阅 `productIds=null` 会被过滤 | `multiline_ultra.py:488` `products = data.get("productIds") or []; if not products: return None` | ❌ **工具确实有这 bug** |
| PITFALLS 4.2：deferred 分支把「集合没变」当成功 | `multiline_ultra.py:474 select_deferred_strip_purchase()` 接受 `purchaseState==1` + token 不变 + products 仍是 {BASE, ULTRA} | ✅ 属实，是假成功来源 |
| RUNBOOK §6.2：只认 library.db，不用 queryPurchasesAsync | `multiline_ultra.py:508` 直接从 `library.db` 的 ownership 表读 | ✅ 一致 |
| RUNBOOK §6.1：最后一步必须人工点 | `multiline_ultra.py:758` `input("确认回查？[y/N]")` | ✅ 一致，确认在**买完回查前** |
| RUNBOOK §4 G2：`sqlite3` 查 `g1.*` | Windows 无 sqlite3 CLI | ⚠️ 用 `scripts/dbquery.py` 替代 |

## 关键发现：工具回查查不出「只剩 Ultra」

工具的 SQL 只取一列：

```sql
-- multiline_ultra.py:523
select inapp_purchase_data from ownership where doc_id like '%g1.%'
```

没有取 `doc_id`，于是下面这个函数没有任何反推路径：

```python
# multiline_ultra.py:488
products = data.get("productIds") or []
if not token or not products:
    return None          # 单商品订阅 productIds=null -> 直接丢弃
```

后果链条：

1. 第三步的真实目标是「只剩 `g1.ai.pro`」，而在 Play 的 `library.db` 里这就是
   **单商品订阅**，`productIds` 为 `null`（PITFALLS 3.3 自己写了这条）。
2. 该行被 `return None` 丢掉 → `select_stage_purchase(purchases, {ULTRA_SKU}, ...)` 永远拿不到。
3. 于是流程掉进 `select_deferred_strip_purchase()` 的**兜底分支**：
   token 不变 + 商品集合仍是 `{g1.30gb, g1.ai.pro}` → 也算「成功」。
4. 状态文件被写成 `last_stage=strip-base, products=[g1.ai.pro]`，而**实际账号里 30GB 还在**。
   这就是 PITFALLS 4.3「第三步成功但方案仍是 Lite」的机械成因。

也就是说：**工具自报的"三步全通过"不可信，必须自己按 §6 校验。** 这正是
`scripts/dbquery.py --expect` 存在的原因 —— 它从 `doc_id` 反推 sku，并且用集合相等做严格判定：

```powershell
# 第三步之后：只认这一种结果
D:\g1-research\.venv\Scripts\python.exe scripts\dbquery.py D:\g1-research\l.db --expect "g1.ai.pro"
# EXPECT_OK        -> 真的只剩 Ultra
# EXPECT_MISMATCH  -> 30GB 还在，继续重试第三步
```

## 顺带核对到的两处实现细节

1. **确认时机**：`input("确认回查？[y/N]")` 在 `launchBillingFlow` 之后、回查之前
   （`multiline_ultra.py:583` 附近）。输 `y` 不触发购买，购买是你在收银台点的；
   `y` 只是允许它去读 `library.db`。所以「输 y = 买单」是误解。
2. **`can_advance(launched, purchase)`** 同时看收银台 `code` 和回查结果，
   但 `code=0` 仅代表弹窗成功（PITFALLS 3.1）；真正闸门是 `purchase` 非空。
   由于上面的 bug，`purchase` 在第三步可能来自 deferred 分支 —— 所以仍要人工复核。
