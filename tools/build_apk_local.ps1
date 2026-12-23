#Requires -Version 7
# 构建 Android arm64 APK（本地）。
#
# 与旧版的区别（旧版导致 0.7.0~0.8.0 的包内核其实是 0.5.10）：
#   1. 不再从旧 APK 抽 .so，原生库必须由 flutter/ndk_arm64.sh 从当前源码编译；
#   2. 打包前校验 jniLibs 里的 libtaildesk.so 含当前版本串，不含就中止；
#   3. 每一步都检查退出码，失败立即非 0 退出，不再“失败也报成功”；
#   4. 产物统一复制成 dist\TailDesk-<版本>-android-arm64.apk，并打印 SHA-256。
$ErrorActionPreference = 'Stop'

$app   = 'D:\taildesk\app'
$flut  = Join-Path $app 'flutter'
$tools = 'D:\taildesk\tools'
$py    = 'D:\py\python\python.exe'

function Fail($msg) {
    Write-Host "!! BUILD FAILED: $msg" -ForegroundColor Red
    exit 1
}

# ---------- 版本 ----------
$pubspec = Join-Path $flut 'pubspec.yaml'
$verLine = Select-String -Path $pubspec -Pattern '^version:' | Select-Object -First 1
if (-not $verLine) { Fail 'pubspec.yaml 里没有 version 行' }
$fullVer = ($verLine.Line -split ':', 2)[1].Trim()      # 例如 0.8.1+2046
$ver = ($fullVer -split '\+')[0]
Write-Host "=== 目标版本: $fullVer ===" -ForegroundColor Cyan

# ---------- 环境 ----------
$env:JAVA_HOME = 'C:\Program Files\Microsoft\jdk-17.0.19.10-hotspot'
$env:ANDROID_HOME = 'C:\Android\Sdk'
$env:ANDROID_SDK_ROOT = 'C:\Android\Sdk'
$env:SEALDESK_KEY_PROPERTIES = 'D:\taildesk\secrets\key.properties'
$env:PATH = "D:\flutter-3245\bin;C:\Program Files\Microsoft\jdk-17.0.19.10-hotspot\bin;C:\Users\Lenovo\.cargo\bin;$env:PATH"
Remove-Item Env:HTTP_PROXY  -ErrorAction SilentlyContinue
Remove-Item Env:HTTPS_PROXY -ErrorAction SilentlyContinue

# ---------- 1) 校验原生库是当前版本编的 ----------
Write-Host '=== [1/3] 校验 jniLibs 原生库版本 ===' -ForegroundColor Cyan
& $py (Join-Path $tools 'check_android_libs.py') --version $ver
if ($LASTEXITCODE -ne 0) {
    Fail "jniLibs 原生库不是 $ver 的。先跑：`n  `$env:ANDROID_NDK_HOME='C:\Android\Sdk\ndk\28.2.13676358'; bash flutter/ndk_arm64.sh"
}

# ---------- 2) 构建 APK ----------
Write-Host '=== [2/3] flutter build apk ===' -ForegroundColor Cyan
Set-Location $flut
& 'D:\flutter-3245\bin\flutter.bat' build apk --release --target-platform android-arm64 --split-per-abi --no-pub *> (Join-Path $tools 'build-apk-local.log')
if ($LASTEXITCODE -ne 0) {
    Get-Content (Join-Path $tools 'build-apk-local.log') -Tail 20 | ForEach-Object { $_.Substring(0, [Math]::Min(160, $_.Length)) }
    Fail "flutter build apk 退出码 $LASTEXITCODE"
}

$apkSrc = Join-Path $flut 'build\app\outputs\flutter-apk\app-arm64-v8a-release.apk'
if (-not (Test-Path $apkSrc)) { Fail "找不到 APK 产物: $apkSrc" }

# ---------- 3) 校验并归档 ----------
Write-Host '=== [3/3] 校验产物并归档 ===' -ForegroundColor Cyan
$dist = 'D:\taildesk\dist'
$apkDst = Join-Path $dist "TailDesk-$ver-android-arm64.apk"
Copy-Item $apkSrc $apkDst -Force

$aapt = 'C:\Android\Sdk\build-tools\36.0.0\aapt.exe'
$badging = & $aapt dump badging $apkDst 2>$null
$pkgLine = $badging | Select-String -Pattern '^package:' | Select-Object -First 1
if (-not $pkgLine) { Fail 'aapt 读不出 APK 包信息' }
$pkgInfo = $pkgLine.Line.Trim()
Write-Host $pkgInfo
if ($pkgInfo -notmatch "versionName='$([regex]::Escape($ver))'") {
    Fail "APK 的 versionName 不是 $ver（实际：$pkgInfo）"
}

# APK 内原生库版本抽检：libtaildesk.so 里应出现当前版本串
$apkVerOk = & $py -c @"
import zipfile, sys
apk, want = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(apk) as z:
    d = z.read('lib/arm64-v8a/libtaildesk.so')
print('OK' if want.encode() in d else 'MISMATCH')
"@ $apkDst $ver
if ($apkVerOk -ne 'OK') { Fail "APK 内 libtaildesk.so 版本不符：$apkVerOk" }

$size = (Get-Item $apkDst).Length
$sha = (Get-FileHash $apkDst -Algorithm SHA256).Hash.ToLower()
Write-Host ''
Write-Host "APK: $apkDst" -ForegroundColor Green
Write-Host ("     {0:N0} B  ({1:N1} MB)" -f $size, ($size / 1MB))
Write-Host "     SHA-256: $sha"
Write-Host "     版本: $ver（pubspec $fullVer）"
