# 加载 MSVC 环境变量到当前 PowerShell 进程。
# 之后在同一个 shell 里跑 cargo / vcpkg，就会用 MSVC 的 cl.exe / link.exe，
# 而不是本机那套过老的 mingw binutils 2.30。
param([switch]$Quiet)

$vc = 'C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvarsall.bat'
if (-not (Test-Path $vc)) { throw "vcvarsall.bat not found: $vc" }

$lines = & cmd.exe /d /c "`"$vc`" amd64 >nul 2>&1 && set"
$loaded = 0
foreach ($line in $lines) {
    $i = $line.IndexOf('=')
    if ($i -gt 0) {
        $name = $line.Substring(0, $i)
        $val = $line.Substring($i + 1)
        if ($name -match '^[A-Za-z_][A-Za-z0-9_]*$') {
            Set-Item -Path "env:$name" -Value $val -ErrorAction SilentlyContinue
            $loaded++
        }
    }
}
if (-not $Quiet) {
    Write-Output "MSVC env loaded: $loaded vars"
    Write-Output "cl.exe  = $(Get-Command cl.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source)"
    Write-Output "link.exe= $(Get-Command link.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source)"
}