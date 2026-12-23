#requires -Version 7
# 给 Windows 安装包做代码签名（拿到正规的代码签名证书后用）。
#
# 用法：
#   $env:CERT_PFX = 'D:\taildesk\secrets\codesign.pfx'
#   $env:CERT_PASSWORD = '...'
#   pwsh -File D:\taildesk\tools\sign-windows-setup.ps1 -Setup 'D:\taildesk\dist\TailDesk-1.0.0-beta.1-setup.exe'
# 或者用证书存储里的指纹：
#   pwsh -File ... -Thumbprint ABCD... -Setup ...
#
# 说明：
#   - 使用 SHA-256 + RFC3161 时间戳（http://timestamp.digicert.com），签完可以用
#     Get-AuthenticodeSignature 看是否 Valid。
#   - 签名后必须重新上传 R2 并更新官网哈希（setup 字节变了）。
param(
    [Parameter(Mandatory = $true)][string]$Setup,
    [string]$Thumbprint = $env:CERT_THUMBPRINT,
    [string]$PfxPath = $env:CERT_PFX,
    [string]$PfxPassword = $env:CERT_PASSWORD
)
$ErrorActionPreference = 'Stop'

$signtool = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Recurse -Filter 'signtool.exe' -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '\\x64\\' } | Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
if (-not $signtool) { throw 'signtool.exe 未找到（需要 Windows SDK）' }
if (-not (Test-Path $Setup)) { throw "找不到安装包: $Setup" }

if ($PfxPath) {
    if (-not $PfxPassword) { throw '用 PFX 签名需要设置 CERT_PASSWORD 环境变量' }
    & $signtool sign /fd sha256 /f $PfxPath /p $PfxPassword /tr http://timestamp.digicert.com /td sha256 $Setup
} elseif ($Thumbprint) {
    & $signtool sign /fd sha256 /sha1 $Thumbprint /tr http://timestamp.digicert.com /td sha256 $Setup
} else {
    throw '没有证书：请设置 CERT_PFX + CERT_PASSWORD，或 CERT_THUMBPRINT（证书存储里的代码签名证书指纹）'
}
if ($LASTEXITCODE -ne 0) { throw "signtool exit $LASTEXITCODE" }

$sig = Get-AuthenticodeSignature $Setup
Write-Host "签名状态: $($sig.Status)  $($sig.StatusMessage)"
Write-Host "签名者: $($sig.SignerCertificate.Subject)"
Write-Host "SHA-256: $((Get-FileHash $Setup -Algorithm SHA256).Hash.ToLower())"
Write-Host ''
Write-Host '提醒：签名会改变文件字节，请重新上传 R2 并更新官网哈希（python tools/update_site_hashes.py）。'
