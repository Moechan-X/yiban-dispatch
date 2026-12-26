param(
    [string]$Account = $env:YIBAN_ACCOUNT,
    [string]$Password = $env:YIBAN_PASSWORD
)
# yiban-trust-probe.ps1 — 一次性探针
# 目的：验证 717 短信二次验证（doLoginAjax is_trust=1）之后，全新 runner / 全新会话用账号密码登录
#       是否还会返回 717；若返回 200 说明「信任」在服务端按账号生效，以后不需要再短信验证。
# 只做 Invoke-AccountLogin（登录页 → RSA → 数美 → doLoginAjax），不发送短信、不保存 cookie。
# 注意：绝不打印密码、token、cookie 值（只打印 cookie 名与过期时间）。
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
if ($env:YIBAN_PROXY) {
    $PSDefaultParameterValues['Invoke-WebRequest:Proxy'] = $env:YIBAN_PROXY
    $PSDefaultParameterValues['Invoke-RestMethod:Proxy'] = $env:YIBAN_PROXY
}
if ($PSVersionTable.PSVersion.Major -ge 6) {
    $PSDefaultParameterValues['Invoke-WebRequest:SkipHeaderValidation'] = $true
    $PSDefaultParameterValues['Invoke-RestMethod:SkipHeaderValidation'] = $true
}
if ([string]::IsNullOrWhiteSpace($Account) -or [string]::IsNullOrWhiteSpace($Password)) {
    Write-Output 'PROBE_ERR missing_credentials'
    exit 13
}

. (Join-Path $here 'yiban-session.ps1')

$session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$res = $null
try {
    $res = Invoke-AccountLogin -account $Account -password $Password -session $session
} catch {
    Write-Output ('PROBE_ERR exception: ' + $_.Exception.Message)
    exit 12
}

$names = @()
foreach ($c in $session.Cookies.GetCookies([Uri]$script:YbWebBase)) {
    $exp = ''
    try { $exp = $c.Expires.ToString('o') } catch { }
    $names += ($c.Name + '(exp=' + $exp + ')')
}
Write-Output ('PROBE_cookies: ' + ($names -join ', '))

if ($res.ok) {
    Write-Output 'PROBE_TRUST_PERSISTED code=200 (fresh runner login succeeded without SMS)'
    exit 0
}
$code = [string]$res.code
if ($code -eq '717') {
    Write-Output ('PROBE_717_AGAIN message=' + [string]$res.message)
    exit 11
}
if ($code -eq '0000' -or $code -eq '0001') {
    Write-Output ('PROBE_BAD_CREDENTIALS code=' + $code + ' message=' + [string]$res.message)
    exit 10
}
Write-Output ('PROBE_ERR code=' + $code + ' message=' + [string]$res.message)
exit 12
