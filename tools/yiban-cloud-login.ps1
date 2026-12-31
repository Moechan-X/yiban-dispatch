param(
    [string]$Account = $env:YIBAN_ACCOUNT,
    [string]$Password = $env:YIBAN_PASSWORD
)
# yiban-cloud-login.ps1 — 在 GitHub Actions runner（PowerShell 7 / Linux）里用账号密码登录易班网页端，
# 刷新 build\cookie_web.txt / cookie_ymm.txt / token_web.txt。
#
# 背景：yiban_user_token 约 24 小时过期（2026-12-25 实测：12-24 23:22 登录，12-25 22:34 仍有效，
#       23:31 起 m.yiban.cn / ymm 均返回 106；同一份 YB_SSID 的 getLogin 仍 isLogin=True）。
#       所以每天 06:30 的任务在 token 预检失败后必须自动重新登录。
# 免短信：2026-12-31 实测，仅携带 build\cookie_web.txt 里的 yiban_trust_device* cookie 时，
#       doLoginAjax 返回 code=200（不触发 717），并重新签发有效期约 180 天的受信设备 cookie。
#       因此 workflow 会自动把登录后的 cookie_web.txt / cookie_ymm.txt / token_web.txt 回写 Secrets。
#
# 前置：YIBAN_ACCOUNT / YIBAN_PASSWORD 通过环境变量传入；YIBAN_PROXY 已 export
#       （登录页等 PowerShell 请求走 YIBAN_PROXY；数美图像题的 Chrome 默认直连，
#        仅显式设置 YIBAN_CAPTCHA_BROWSER_PROXY 时 Chrome 才走代理）。
# 退出码：0=登录成功；10=账号或密码错误；11=717 需要短信二次验证；12=验证码/网络/其他失败；13=缺少凭据。
# 注意：绝不打印密码与 token。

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
    Write-Output 'LOGIN_ERR missing_credentials: set YIBAN_ACCOUNT and YIBAN_PASSWORD secrets'
    exit 13
}

. (Join-Path $here 'yiban-session.ps1')

# 复用 build\cookie_web.txt 里的受信设备 cookie：runner 每次都是全新会话，但带上
# 之前 is_trust=1 登录签发的 yiban_trust_device* 后，账号密码+图形验证码登录可直接通过，不再触发 717 短信。
$cookieFile = Join-Path $script:YbBuildDir 'cookie_web.txt'
$session = New-YbTrustDeviceSession -CookieFile $cookieFile
$trustCount = @($session.Cookies.GetCookies([Uri]$script:YbWebBase) | Where-Object { $_.Name -like 'yiban_trust_device*' }).Count
Write-Output ("LOGIN_TRUST_COOKIES count=" + $trustCount)
$res = $null
try {
    $res = Invoke-AccountLogin -account $Account -password $Password -session $session
} catch {
    Write-Output ('LOGIN_ERR exception: ' + $_.Exception.Message)
    exit 12
}

if (-not $res.ok) {
    $code = [string]$res.code
    $msg = [string]$res.message
    switch ($code) {
        '717'  { Write-Output ("LOGIN_717_SMS_REQUIRED message=" + $msg); exit 11 }
        '0000' { Write-Output ("LOGIN_BAD_CREDENTIALS code=0000 message=" + $msg); exit 10 }
        '0001' { Write-Output ("LOGIN_BAD_CREDENTIALS code=0001 message=" + $msg); exit 10 }
        default { Write-Output ("LOGIN_ERR code=" + $code + " message=" + $msg); exit 12 }
    }
}

# 登录成功后检查网页登录态并保存 cookie（yiban_user_token 在 Set-Cookie 里）
$isLogin = $false
$loginToken = ''
try {
    $r = Invoke-WebRequest -Uri "$($script:YbWebBase)/ajax/my/getLogin" -Headers @{ 'User-Agent' = $script:YbUA; 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = "$($script:YbWebBase)/" } -WebSession $session -UseBasicParsing -TimeoutSec 15
    $j = $r.Content | ConvertFrom-Json
    $isLogin = ($j.data.isLogin -eq $true)
    if ($j.data.user) { $loginToken = [string]$j.data.user.token }
} catch {
    Write-Output ('LOGIN_WARN getLogin: ' + $_.Exception.Message)
}

Save-SessionCookies -session $session -loginToken $loginToken

$cookieFile = Join-Path $script:YbBuildDir 'cookie_web.txt'
$cookieText = ''
try { $cookieText = (Get-Content -LiteralPath $cookieFile -Raw -Encoding UTF8).Trim() } catch { }
$m = [regex]::Match($cookieText, 'yiban_user_token=([^;]+)')
if ($m.Success -and $m.Groups[1].Value.Trim() -ne '') {
    Write-Output ("LOGIN_OK isLogin=" + $isLogin + " cookieToken=True")
    exit 0
}
Write-Output 'LOGIN_ERR no_yiban_user_token_cookie_after_login'
exit 12
