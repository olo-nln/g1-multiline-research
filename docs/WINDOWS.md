# Windows 落地手册（把 AI_RUNBOOK.md 的命令换成这台机器能跑的形式）

> 对应 `docs/AI_RUNBOOK.md`。原文是 Linux 写法（`.venv/bin/python`、`sqlite3`），
> 在 Windows 上会直接报错。本文件是等价替换，并写死了本机已确认的路径。

## 0. 本机现状（2026-12-03 实测）

| 项 | 状态 | 说明 |
|---|---|---|
| adb | ✅ | `C:\Program Files\adb\platform-tools\adb.exe`，1.0.41 (36.0.0) |
| Python | ✅ | 托管 3.13.14 |
| venv + frida 16.x | ✅ | `D:\g1-research\.venv`（**不在仓库内**，见下方说明） |
| 模拟器 | ❌ | 未安装，也没有任何在线设备 |
| Google One / Play | ❌ | 依赖设备，设备不存在则无从检查 |
| C 盘 | ⚠️ | 477G 已用满，仅剩 42MB |

**因此从 §2 之后全部阻塞在「没有 Android 设备」这一步。**

## 1. 为什么 venv 放在 `D:\g1-research\.venv` 而不是仓库内

原 runbook 写 `python -m venv .venv`（在仓库里）。本机 C 盘 100% 满，
`sentencepiece`/`frida` 的 33.8MB wheel 解压即刻 `Errno 28 No space left on device`。
所以仓库整体搬到 `D:\g1-research\g1-multiline-research`，venv 建在 `D:\g1-research\.venv`。

```powershell
# 已执行，重建时照抄
cd D:\g1-research
$env:TMPDIR = "D:\g1-research\tmp"
C:\Users\ming5\.workbuddy\binaries\python\versions\3.13.12\python.exe -m venv .venv
.\.venv\Scripts\python.exe -m pip install "frida>=16,<17"
.\.venv\Scripts\python.exe -c "import frida;print(frida.__version__)"
```

`TMPDIR` 必须指到 D 盘，否则 pip 仍然往 C 盘的 `%TEMP%` 解压，照样失败。

## 2. 命令替换表

| runbook 原文 | Windows 等价 |
|---|---|
| `.venv/bin/python` | `D:\g1-research\.venv\Scripts\python.exe` |
| `python -m venv .venv` | 同上，但 `TMPDIR` 先指到 D 盘 |
| `adb root && sleep 5` | `adb root; Start-Sleep 5` |
| `adb shell "/data/local/tmp/frida-server-x -l 0.0.0.0:27042 &"` | `adb shell "nohup /data/local/tmp/frida-server-x -l 0.0.0.0:27042 >/dev/null 2>&1 &"` |
| `sqlite3 l.db "select ..."` | 本机没有 sqlite3 CLI，用 `scripts\dbquery.py`（见下） |
| `scripts/selfcheck.sh` | `scripts\selfcheck.ps1`（本仓库新增） |

## 3. 自检

```powershell
cd D:\g1-research\g1-multiline-research
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\selfcheck.ps1
# 指定设备序列号：
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\selfcheck.ps1 -Serial 127.0.0.1:16384
```

它按 runbook §2.1 的顺序查：adb → 设备/root/ABI → Google One/Play → frida-server/端口转发
→ 设备出网 → **G2 闸门（library.db 有无 g1.\* 记录）** → 主机 frida 版本。

## 4. frida-server 推送（有设备后执行）

**已经预取好了**，不需要再下（`D:\g1-research\frida-prefetch\`）：

```
frida-server-16.7.19-android-x86_64.xz   32.8 MB  -> 解压 109.0 MB   （模拟器用）
frida-server-16.7.19-android-arm64.xz               -> 解压         （真机用）
```

设备 ABI 用 `adb shell getprop ro.product.cpu.abi` 确认：`x86_64` = 模拟器，
`arm64-v8a` = 真机。解压后用 `adb push` 推到 `/data/local/tmp/`，`chmod 755` 再启动。

下面是没预取时的完整下载路径，留作版本不符时重取：

```powershell
adb shell getprop ro.product.cpu.abi
```

x86_64 模拟器取 `frida-server-16.7.19-android-x86_64.xz`，真机 arm64 取 `-android-arm64.xz`。
版本号必须与 `.venv` 里的 frida **完全一致**（本机是 16.7.19）。

```powershell
$ver = "16.7.19"
$arch = "x86_64"      # 或 arm64
$url = "https://github.com/frida/frida/releases/download/$ver/frida-server-$ver-android-$arch.xz"
Invoke-WebRequest $url -OutFile "D:\g1-research\frida-server-$ver.xz"
```

解压 `.xz` 用 7z 或 python：

```powershell
D:\g1-research\.venv\Scripts\python.exe -c "import lzma,shutil;shutil.copyfileobj(lzma.open(r'D:\g1-research\frida-server-16.7.19.xz'),open(r'D:\g1-research\frida-server-16.7.19','wb'))"
adb push D:\g1-research\frida-server-16.7.19 /data/local/tmp/frida-server-16.7.19
adb shell chmod 755 /data/local/tmp/frida-server-16.7.19
adb shell "nohup /data/local/tmp/frida-server-16.7.19 -l 0.0.0.0:27042 >/dev/null 2>&1 &"
adb forward tcp:27042 tcp:27042
D:\g1-research\.venv\Scripts\python.exe -c "import frida;d=frida.get_device_manager().add_remote_device('127.0.0.1:27042');print(len(d.enumerate_processes()))"
```

**通过标准**：进程数 ≥ 20（少于 20 通常等于没 root）。

## 5. G2 闸门（回查订阅）在 Windows 上怎么做

原文明令：「不要用 `queryPurchasesAsync` 做判据」，只认 `library.db`。

```powershell
adb shell "cp /data/data/com.android.vending/databases/library.db /data/local/tmp/l.db; chmod 666 /data/local/tmp/l.db"
adb pull /data/local/tmp/l.db D:\g1-research\l.db
D:\g1-research\.venv\Scripts\python.exe scripts\dbquery.py D:\g1-research\l.db
```

`scripts\dbquery.py` 会打印三件事：
- `CLEAN` = 无 `g1.*` 记录，G2 通过
- 有记录则列出账号、`productIds`、`autoRenewing`（`False` 时按 PITFALLS 4.4 先恢复续订）
- 同时按 PITFALLS 3.3 处理单商品订阅 `productIds == null` 的情况，从 `doc_id` 反推

每步做完后的校验（RUNBOOK §6，严格判定，替代工具自报的"成功"）：

```powershell
# 第一步之后
python scripts\dbquery.py l.db --expect "g1.30gb,g1.workspace_addon"
# 第二步之后
python scripts\dbquery.py l.db --expect "g1.30gb,g1.ai.pro"
# 第三步之后（唯一算通过的结果）
python scripts\dbquery.py l.db --expect "g1.ai.pro"
```

返回 `EXPECT_OK` 才算这一步真的落地，`EXPECT_MISMATCH` 就继续重试当前步。
为什么要绕开工具自报的结果，见 `docs/CROSSCHECK.md`。

## 6. 代理：NAT 模式下的坑（PITFALLS 1.4）

工具原版 `ensure_network()` 会 `settings put global http_proxy :0`。若模拟器是 NAT 出网，
这一步等于当场断网，收银台拉不起来。两种处理：

1. 不用工具那套 device 层逻辑，手工 `adb shell settings put global http_proxy <网关>:<端口>`
2. 拿到工具后把 `ensure_network()` 里清代理的两行注释掉（本仓库不含工具本体，工具在
   `Google_AI_Ultra` 那个包里）

## 7. 卡点清单：要跑起来还缺什么

按 runbook §2 环境矩阵，本机缺的全部是**设备侧**，Host 侧已齐：

- [ ] Android 10+ 模拟器（MuMu 12 / LDPlayer 9）或真机，**已 root**
- [ ] 该设备能装并运行 **Google Play 服务 + Play 商店 + Google One**
      （MuMu 需装 Google 安装器；这是最容易卡住的一步）
- [ ] 设备内能访问 Google（NAT 借用宿主机代理，或设备自带可用代理）
- [ ] 一个 **计费国家为美区**、**已绑对应国家付款方式**、**当前无 Google One 活跃订阅** 的 Google 账号
      （G1/G2/G3 三个闸门的全部内容）

前三条是装环境，第四条不是技术活：`g1.30gb` 只在美区目录出现，没有美区付款方式时
目录会回落到设备商店国家，第一步直接组不出来（PITFALLS 2.1 / 2.2）。
