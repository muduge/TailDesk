# 构建「仅被控便携版」单文件 exe：
#   payload = dist\TailDesk-Host-Portable\（已构建好的绿色目录，含 taildesk_host.exe）
#   用 libs\portable 的打包器压成 data.bin 并编出 taildesk-portable-packer.exe → dist\TailDesk-Host-Portable.exe
$ErrorActionPreference = 'Stop'
. 'D:\taildesk\tools\msvc-env.ps1' -Quiet
$env:RUSTUP_TOOLCHAIN = 'stable-x86_64-pc-windows-msvc'
$env:PATH = 'C:\Users\Lenovo\.cargo\bin;D:\flutter-3245\bin;D:\mingw64\bin;D:\py\python;D:\py\python\Scripts;' + $env:PATH
$portable = 'D:\taildesk\app\libs\portable'
$payload = 'D:\taildesk\dist\TailDesk-Host-Portable'
$exe = Join-Path $payload 'taildesk_host.exe'
if (-not (Test-Path $exe)) { throw "payload exe not found: $exe" }
Set-Location $portable
& 'D:\py\python\python.exe' .\generate.py -f $payload -o . -e $exe *> 'D:\taildesk\tools\build-host-portable-exe.log'
$code = $LASTEXITCODE
"generate exit=$code"
if ($code -ne 0) { Get-Content 'D:\taildesk\tools\build-host-portable-exe.log' -Tail 20; exit 1 }
$packer = Join-Path $portable 'target\release\taildesk-portable-packer.exe'
if (-not (Test-Path $packer)) { $packer = 'D:\taildesk\app\target\release\rustdesk-portable-packer.exe' }
if (-not (Test-Path $packer)) { throw 'packer exe not built' }
Copy-Item $packer 'D:\taildesk\dist\TailDesk-Host-Portable.exe' -Force
$f = Get-Item 'D:\taildesk\dist\TailDesk-Host-Portable.exe'
$h = (Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower()
"single exe: $($f.Length) bytes sha=$h"
