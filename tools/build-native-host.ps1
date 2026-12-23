# TailDesk 原生仅被控端单文件 exe 构建脚本（Windows x64）
#
# 产物: D:\taildesk\app\target\release\taildesk_host_native.exe
#       -> 复制为 D:\taildesk\dist\TailDesk-Host-Native.exe
#
# 要点:
#   - 不启用 flutter feature，链接 taildesk rlib + 静态 Go c-archive（TAILCAT_STATIC=1）
#   - Go 的 c-archive 由 mingw gcc 编译（tailcat-ffi 的 cgo 部分），MSVC link.exe 静态链接进 exe
#   - 不修改、不覆盖已有的 Flutter 产物（taildesk.dll / taildesk.exe / 便携版）
#   - 仅改 target\release 下的原生 bin 和 rlib 中间产物；不会触碰 dist 下其它文件
#
# 用法: pwsh -NoProfile -File D:\taildesk\tools\build-native-host.ps1
param(
    [switch]$SkipCopy
)

$ErrorActionPreference = 'Stop'

. 'D:\taildesk\tools\msvc-env.ps1' -Quiet

$env:VCPKG_ROOT = 'C:\vcpkg'
$env:RUSTUP_TOOLCHAIN = 'stable-x86_64-pc-windows-msvc'
$env:TAILCAT_STATIC = '1'
# tailcat-ffi is cgo code: build.rs explicitly passes this compiler to Go.
$env:TAILCAT_CC = 'D:\mingw64\bin\gcc.exe'
$goBin = 'C:\Program Files\Go\bin'
if (-not (Test-Path (Join-Path $goBin 'go.exe'))) { throw "go.exe not found under $goBin" }
$env:PATH = "C:\Users\Lenovo\.cargo\bin;$goBin;D:\mingw64\bin;$env:PATH"
# build-clean.ps1 removes CC so the cc crate uses MSVC from the vcvars env; do the same.
# (build.rs picks TAILCAT_CC for Go, so CC is free to be unset.)
Remove-Item Env:CC -ErrorAction SilentlyContinue
Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue
Remove-Item Env:CARGO_TARGET_DIR -ErrorAction SilentlyContinue

$root = 'D:\taildesk\app'
$outExe = Join-Path $root 'target\release\taildesk_host_native.exe'
$distExe = 'D:\taildesk\dist\TailDesk-Host-Native.exe'
$log = 'D:\taildesk\tools\native-host-build.log'

Set-Location $root
$t0 = Get-Date
Write-Output "=== cargo build --release --bin taildesk_host_native (TAILCAT_STATIC=1) ==="
& cargo +stable-x86_64-pc-windows-msvc build --release --bin taildesk_host_native 2>&1 |
    Tee-Object -FilePath $log | Select-Object -Last 25
$code = $LASTEXITCODE
Write-Output ("cargo exit=$code elapsed={0:n1}s" -f ((Get-Date) - $t0).TotalSeconds)
if ($code -ne 0) { Write-Output "BUILD FAILED (exit $code)"; exit $code }
if (-not (Test-Path $outExe)) { Write-Output "missing $outExe"; exit 1 }

if (-not $SkipCopy) {
    New-Item -ItemType Directory -Force -Path (Split-Path $distExe -Parent) | Out-Null
    Copy-Item -LiteralPath $outExe -Destination $distExe -Force
    $f = Get-Item -LiteralPath $distExe
    $hash = (Get-FileHash -LiteralPath $distExe -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Output "dist: $distExe"
    Write-Output ("size: {0} bytes ({1:n2} MB)" -f $f.Length, ($f.Length / 1MB))
    Write-Output "sha256: $hash"
}
