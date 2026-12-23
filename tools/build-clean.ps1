# TailDesk 完整构建流水线（Windows）
#
# 顺序：
#   1) 加载 MSVC 环境
#   2) cargo build --release --lib --features flutter
#      → 产出 target\release\taildesk.dll
#      → 复制一份 libtaildesk.dll（flutter 的 windows\CMakeLists.txt 安装规则和 Dart 侧都按这个名字找）
#   3) Go 重编 strip 版 tailcat.dll（未 strip 的 38MB 版本加载会报 193）
#   4) flutter clean → pub get → flutter build windows --release
#   5) 补齐并校验 Release 目录（app.so / icudtl.dat / flutter_assets / DLL）
#   6) Inno Setup 打包成单个安装程序
#
# 任何一步失败都会以非零退出码中止，不再"打印 exit 就继续"。
$ErrorActionPreference = 'Stop'

. 'D:\taildesk\tools\msvc-env.ps1' -Quiet

$env:VCPKG_ROOT = 'C:\vcpkg'

# 代理：只有本机 7897 真的在监听才启用，避免 Clash 没开时 pub get / downloads 挂住。
$proxyOpen = $false
try {
    $proxyOpen = Test-NetConnection -ComputerName 127.0.0.1 -Port 7897 -WarningAction SilentlyContinue -InformationLevel Quiet
} catch { $proxyOpen = $false }
if ($proxyOpen) {
    $env:HTTP_PROXY = 'http://127.0.0.1:7897'
    $env:HTTPS_PROXY = 'http://127.0.0.1:7897'
    Write-Output "proxy: 127.0.0.1:7897 (on)"
} else {
    Remove-Item Env:HTTP_PROXY -ErrorAction SilentlyContinue
    Remove-Item Env:HTTPS_PROXY -ErrorAction SilentlyContinue
    Write-Output "proxy: off (7897 不可达)"
}

$env:PUB_HOSTED_URL = 'https://pub.flutter-io.cn'
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn'
$env:TAILCAT_CC = 'D:\mingw64\bin\gcc.exe'
$env:PATH = "C:\Users\Lenovo\.cargo\bin;D:\flutter-3245\bin;D:\mingw64\bin;$env:PATH"
Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue
Remove-Item Env:CC -ErrorAction SilentlyContinue

$flutter = 'D:\flutter-3245\bin\flutter.bat'
$root = 'D:\taildesk\app'
$rel = "$root\flutter\build\windows\x64\runner\Release"
$build = "$root\flutter\build"
$t0 = Get-Date

function Fail($msg) {
    Write-Output "!! BUILD FAILED: $msg"
    exit 1
}

# ---------------------------------------------------------- [1/6] Rust release lib
Write-Output "=== [1/6] cargo build --release --lib --features flutter ==="
Set-Location $root
& cargo +stable-x86_64-pc-windows-msvc build --release --lib --features flutter 2>&1 |
    Tee-Object -FilePath 'D:\taildesk\tools\release.log' | Select-Object -Last 5
if ($LASTEXITCODE -ne 0) { Fail "cargo build (exit $LASTEXITCODE)" }

$rustDll = "$root\target\release\taildesk.dll"
if (-not (Test-Path $rustDll)) { Fail "missing $rustDll" }
Copy-Item $rustDll "$root\target\release\libtaildesk.dll" -Force
Write-Output "libtaildesk.dll prepared ($([math]::Round((Get-Item "$root\target\release\libtaildesk.dll").Length/1MB,1))MB)"

# ---------------------------------------------------------- [2/6] Go strip 版 tailcat
Write-Output "=== [2/6] go build -buildmode=c-shared（strip 版 tailcat.dll）==="
Push-Location "$root\libs\tailcat-ffi"
$env:GOOS = 'windows'; $env:GOARCH = 'amd64'; $env:CGO_ENABLED = '1'
$env:CC = 'D:\mingw64\bin\gcc.exe'
$goOut = "$root\target\release\tailcat-strip.dll"
& go build -buildmode=c-shared -ldflags='-s -w' -trimpath -o $goOut . 2>&1 | Select-Object -Last 3
$goExit = $LASTEXITCODE
Pop-Location
if ($goExit -ne 0) { Fail "go build (exit $goExit)" }
if (-not (Test-Path $goOut)) { Fail "missing $goOut" }
$goSize = [math]::Round((Get-Item $goOut).Length / 1MB, 1)
if ($goSize -gt 30) { Fail "tailcat-strip.dll 太大 (${goSize}MB)，strip 没生效？" }
Write-Output "tailcat strip ok (${goSize}MB)"

# ---------------------------------------------------------- [3/6] flutter clean + pub get
Set-Location "$root\flutter"
Write-Output "=== [3/6] flutter clean + pub get ==="
& $flutter clean 2>&1 | Select-Object -Last 1
if ($LASTEXITCODE -ne 0) { Fail "flutter clean (exit $LASTEXITCODE)" }
& $flutter pub get 2>&1 | Select-Object -Last 1
if ($LASTEXITCODE -ne 0) { Fail "flutter pub get (exit $LASTEXITCODE)" }

# ---------------------------------------------------------- [4/6] flutter build windows
Write-Output "=== [4/6] flutter build windows --release ==="
& $flutter build windows --release 2>&1 |
    Tee-Object -FilePath 'D:\taildesk\tools\flutter.log' | Select-Object -Last 4
$fbExit = $LASTEXITCODE
Write-Output "flutter build exit=$fbExit"
if (-not (Test-Path "$build\windows\app.so")) { Fail "flutter build 没产出 app.so (exit $fbExit)" }

# ---------------------------------------------------------- [5/6] 补齐 + 校验
Write-Output "=== [5/6] 补齐 Release 目录 ==="
New-Item -ItemType Directory -Force -Path "$rel\data" | Out-Null

Copy-Item "$build\windows\app.so" "$rel\data\app.so" -Force
Copy-Item "$root\target\release\taildesk.dll" "$rel\libtaildesk.dll" -Force
Copy-Item $goOut "$rel\tailcat.dll" -Force

if (-not (Test-Path "$rel\data\icudtl.dat")) {
    $icu = "$root\flutter\windows\flutter\ephemeral\icudtl.dat"
    if (Test-Path $icu) { Copy-Item $icu "$rel\data\icudtl.dat" -Force }
}
if (Test-Path "$build\flutter_assets") {
    Remove-Item "$rel\data\flutter_assets" -Recurse -Force -ErrorAction SilentlyContinue
    Copy-Item "$build\flutter_assets" "$rel\data\flutter_assets" -Recurse -Force
}

$need = @('taildesk.exe', 'libtaildesk.dll', 'tailcat.dll', 'data\app.so', 'data\icudtl.dat', 'data\flutter_assets\AssetManifest.bin')
$missing = @()
foreach ($n in $need) {
    if (-not (Test-Path (Join-Path $rel $n))) { $missing += $n }
}
if ($missing.Count -gt 0) { Fail "Release 缺文件: $($missing -join ', ')" }

$tcDll = Join-Path $rel 'tailcat.dll'
$tcSize = [math]::Round((Get-Item $tcDll).Length / 1MB, 1)
if ($tcSize -gt 30) { Fail "Release\tailcat.dll 是未 strip 版本 (${tcSize}MB)" }
Write-Output "Release 校验通过：tailcat=${tcSize}MB"

# ---------------------------------------------------------- [6/6] Inno Setup
Write-Output "=== [6/6] Inno Setup 打包 ==="
$iscc = 'C:\Program Files (x86)\Inno Setup 6\ISCC.exe'
if (-not (Test-Path $iscc)) { Fail "缺少 Inno Setup: $iscc" }
& $iscc 'D:\taildesk\tools\taildesk.iss' 2>&1 | Select-Object -Last 3
if ($LASTEXITCODE -ne 0) { Fail "ISCC (exit $LASTEXITCODE)" }

$setup = Get-ChildItem 'D:\taildesk\dist' -Filter 'TailDesk-*-setup.exe' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $setup) { Fail "dist 里没有生成安装包" }
Write-Output ""
Write-Output "=== 构建完成 ==="
Get-ChildItem $rel -File | Where-Object { $_.Name -match 'taildesk|tailcat|\.exe$' } |
    Select-Object Name, @{n='MB';e={[math]::Round($_.Length/1MB,1)}} | Format-Table -AutoSize
Write-Output "Installer: $($setup.FullName) ($([math]::Round($setup.Length/1MB,1))MB)"
Write-Output "总耗时 $([math]::Round(((Get-Date)-$t0).TotalMinutes,1))min"
