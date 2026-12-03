# Windows 版环境自检（对应 docs/AI_RUNBOOK.md §2.1 与 scripts/selfcheck.sh）
# 占位符已填：GOOGLE_ONE_PKG / PLAY_PKG / frida-server 路径
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\selfcheck.ps1
#   powershell ... -File scripts\selfcheck.ps1 -Serial 127.0.0.1:16384

param(
    [string]$Serial = "",
    [string]$AdbPath = "",
    [string]$VenvPython = ""
)

$ErrorActionPreference = "Continue"

$GoogleOnePkg = "com.google.android.apps.subscriptions.red"   # Google One
$PlayPkg      = "com.android.vending"                        # Play 商店

$RepoRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)

function Find-Adb {
    param([string]$Hint)
    if ($Hint -and (Test-Path $Hint)) { return $Hint }
    if (Get-Command adb.exe -ErrorAction SilentlyContinue) { return (Get-Command adb.exe).Source }
    $candidates = @(
        "C:\Program Files\adb\platform-tools\adb.exe",
        "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe",
        "D:\ruanjian\adb\platform-tools\adb.exe"
    )
    foreach ($c in $candidates) { if (Test-Path $c) { return $c } }
    return $null
}

function Find-Python {
    param([string]$Hint)
    if ($Hint -and (Test-Path $Hint)) { return $Hint }
    $venv = Join-Path (Split-Path -Parent $RepoRoot) ".venv\Scripts\python.exe"
    if (Test-Path $venv) { return $venv }
    $local = Join-Path $RepoRoot ".venv\Scripts\python.exe"
    if (Test-Path $local) { return $local }
    if (Get-Command python.exe -ErrorAction SilentlyContinue) { return (Get-Command python.exe).Source }
    return $null
}

function Ok    { param($m) Write-Host ("  [OK]   " + $m) -ForegroundColor Green }
function Bad   { param($m) Write-Host ("  [X]    " + $m) -ForegroundColor Red }
function Warn2 { param($m) Write-Host ("  [!]    " + $m) -ForegroundColor Yellow }
function Sec   { param($m) Write-Host ""; Write-Host ("== " + $m + " ==") -ForegroundColor Cyan }

$fail = 0

# ---------------- 1. adb ----------------
Sec "1. adb"
$adb = Find-Adb $AdbPath
if (-not $adb) {
    Bad "未找到 adb.exe；把 adb 放进 PATH 或传 -AdbPath"
    $fail++
} else {
    Ok ("adb: " + $adb)
    & $adb version 2>&1 | Select-Object -First 1 | ForEach-Object { Write-Host ("        " + $_) }
}

if (-not $adb) {
    Write-Host ""
    Write-Host "adb 缺失，后续全部跳过。" -ForegroundColor Red
    exit 2
}

$AIF = @()
if ($Serial) { $AIF = @("-s", $Serial) }

# ---------------- 2. 设备 ----------------
Sec "2. 设备"
$devices = & $adb $AIF devices -l 2>&1
$devices | ForEach-Object { Write-Host ("        " + $_) }
$online = @($devices | Where-Object { $_ -match "\sdevice\s" })
if ($online.Count -eq 0) {
    Bad "没有在线设备。打开模拟器（或连真机）并开启 USB/ADB 调试，或先 adb connect <IP:PORT>"
    $fail++
} else {
    Ok ("在线设备 " + $online.Count + " 台")
    $uid = (& $adb $AIF shell id 2>&1) -join ""
    if ($uid -match "uid=0") { Ok ("root: " + $uid) } else { Bad ("未 root: " + $uid + "  → 先 adb root 并确认 uid=0") ; $fail++ }

    $abi = (& $adb $AIF shell getprop ro.product.cpu.abi 2>&1) -join ""
    $rel = (& $adb $AIF shell getprop ro.build.version.release 2>&1) -join ""
    Ok ("ABI=" + $abi.Trim() + "  Android=" + $rel.Trim())

    # ---------------- 3. 应用 ----------------
    Sec "3. 应用"
    $p1 = (& $adb $AIF shell pm path $GoogleOnePkg 2>&1) -join ""
    if ($p1 -match "package:") { Ok ("Google One: " + $p1.Trim()) } else { Bad "Google One 未安装 ($GoogleOnePkg)" ; $fail++ }
    $pid2 = (& $adb $AIF shell pidof $PlayPkg 2>&1) -join ""
    if ($pid2.Trim()) { Ok ("Play 商店进程 pid=" + $pid2.Trim()) } else { Warn2 "Play 商店未运行；需要时手动打开一次" }

    # ---------------- 4. 注入层 ----------------
    Sec "4. 注入层"
    $fs = (& $adb $AIF shell "ls -l /data/local/tmp/frida-server-* 2>/dev/null" 2>&1) -join "`n"
    if ($fs -match "frida-server") {
        Ok "设备端 frida-server:"
        $fs -split "`n" | ForEach-Object { if ($_.Trim()) { Write-Host ("        " + $_.Trim()) } }
    } else {
        Warn2 "设备端没有 /data/local/tmp/frida-server-*，需按 RUNBOOK §3 推送"
    }
    $fw = (& $adb $AIF forward --list 2>&1) -join "`n"
    if ($fw -match "27042") { Ok ("forward: " + ($fw -split "`n")[0]) } else { Warn2 "没有 27042 端口转发" }

    # ---------------- 5. 出网 ----------------
    Sec "5. 出网"
    $proxy = (& $adb $AIF shell settings get global http_proxy 2>&1) -join ""
    Ok ("http_proxy = " + $proxy.Trim())
    if ($proxy.Trim() -in @(":0", "null", "")) {
        Warn2 "设备无代理；若为 NAT 模式且需要代理出网，Play 会一直「请重试」"
    }
    $ping = (& $adb $AIF shell "ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1 && echo NET_OK || echo NET_FAIL" 2>&1) -join ""
    if ($ping -match "NET_OK") { Ok "设备网络可达 8.8.8.8" } else { Warn2 "设备 ping 不通 8.8.8.8（可能被禁 ICMP，需浏览器实测 Google）" }

    # ---------------- 6. 订阅现状（G2 闸门） ----------------
    Sec "6. 订阅现状（G2 闸门）"
    & $adb $AIF shell "cp /data/data/$PlayPkg/databases/library.db /data/local/tmp/l.db; chmod 666 /data/local/tmp/l.db" 2>&1 | Out-Null
    $tmpDb = Join-Path $env:TEMP "g1_library.db"
    & $adb $AIF pull /data/local/tmp/l.db $tmpDb 2>&1 | Out-Null
    if (Test-Path $tmpDb) {
        Ok ("library.db 已拉取: " + $tmpDb + " (" + [math]::Round((Get-Item $tmpDb).Length/1KB,1) + " KB)")
        $py = Find-Python $VenvPython
        if ($py) {
            $code = @'
import sqlite3,sys,json
p=sys.argv[1]
try:
    c=sqlite3.connect(p)
    rows=list(c.execute("select account,inapp_purchase_data from ownership where doc_id like '%g1.%'"))
except Exception as e:
    print("READ_FAIL",e); sys.exit(3)
if not rows:
    print("CLEAN")
else:
    print("SUBBED %d"%len(rows))
    for a,d in rows:
        try:
            j=json.loads(d) if d else {}
            print("   ",a,j.get("productIds"),"autoRenewing=",j.get("autoRenewing"))
        except Exception:
            print("   ",a,"(unparsable)")
'@
            $code | & $py - $tmpDb
        } else {
            Warn2 "没有可用 python 解析 library.db"
        }
    } else {
        Bad "拉取 library.db 失败 → 确认 adb root（G2 闸门无法判定）"
        $fail++
    }
}

# ---------------- 7. 主机侧 frida ----------------
Sec "7. 主机侧 frida"
$py = Find-Python $VenvPython
if (-not $py) {
    Bad "未找到 python"
    $fail++
} else {
    Ok ("python: " + $py)
    $rv = (& $py -c "import frida,sys;sys.stdout.write(frida.__version__)" 2>&1) -join ""
    if ($rv -match "^16\.") { Ok ("frida " + $rv + "（16.x 符合要求）") }
    elseif ($rv -match "No module named") { Bad '该 python 未装 frida → .venv\Scripts\python.exe -m pip install "frida>=16,<17"' ; $fail++ }
    else { Bad ("frida 版本 " + $rv + "，必须是 16.x") ; $fail++ }
}

Write-Host ""
if ($fail -eq 0) { Write-Host "环境就绪：可以进入 RUNBOOK §4 资格闸门" -ForegroundColor Green; exit 0 }
else { Write-Host ("有 " + $fail + " 项不通过，按上面 [X] 处理后再跑") -ForegroundColor Red; exit 1 }
