param(
    [string]$Mode = $env:YIBAN_SMS_MODE,
    [string]$Code = $env:YIBAN_SMS_CODE,
    [string]$Account = $env:YIBAN_ACCOUNT,
    [string]$Password = $env:YIBAN_PASSWORD
)
# yiban-cloud-sms.ps1 — 处理登录 717 短信二次验证（GitHub Actions runner 用）
#   Mode=send   : 登录页 → RSA → 数美图像题 → doLoginAjax(717) → sendVcodeAjax 发送短信验证码
#   Mode=verify : 登录页 → RSA → 数美图像题 → doLoginAjax(717) → checkVcodeAjax(Code)
#                 → doLoginAjax(is_trust=1) → 保存 cookie / token
# 退出码：0=成功（send=已发码；verify=登录成功）；10=账号密码错；12=其他失败；13=缺凭据/缺验证码。
# 注意：绝不打印密码、token、验证码。
# 前置：YIBAN_ACCOUNT / YIBAN_PASSWORD / YIBAN_SMS_CODE 通过环境变量传入；YIBAN_PROXY 已 export。

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$buildDir = Join-Path (Split-Path -Parent $here) 'build'
if (-not (Test-Path -LiteralPath $buildDir)) { try { [void](New-Item -ItemType Directory -Path $buildDir -Force) } catch { } }
function Write-SmsResult {
    param([bool]$Ok, [string]$Stage, [string]$ResCode = '', [string]$Phone = '', [string]$Message = '', [string]$ErrorText = '')
    try {
        $o = [ordered]@{
            mode    = $Mode
            ok      = $Ok
            stage   = $Stage
            code    = $ResCode
            phone   = $Phone
            message = $Message
            error   = $ErrorText
            at      = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        }
        [IO.File]::WriteAllText((Join-Path $buildDir 'sms_result.json'), ($o | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false)))
    } catch { }
}
if ($env:YIBAN_PROXY) {
    $PSDefaultParameterValues['Invoke-WebRequest:Proxy'] = $env:YIBAN_PROXY
    $PSDefaultParameterValues['Invoke-RestMethod:Proxy'] = $env:YIBAN_PROXY
}
if ($PSVersionTable.PSVersion.Major -ge 6) {
    $PSDefaultParameterValues['Invoke-WebRequest:SkipHeaderValidation'] = $true
    $PSDefaultParameterValues['Invoke-RestMethod:SkipHeaderValidation'] = $true
}

$Mode = ([string]$Mode).Trim().ToLowerInvariant()
if ($Mode -ne 'send' -and $Mode -ne 'verify') {
    Write-Output ('SMS_ERR invalid_mode=' + $Mode)
    Write-SmsResult $false 'validate' 'invalid_mode' '' '' ('invalid_mode=' + $Mode)
    exit 12
}
if ([string]::IsNullOrWhiteSpace($Account) -or [string]::IsNullOrWhiteSpace($Password)) {
    Write-Output 'SMS_ERR missing_credentials'
    Write-SmsResult $false 'validate' 'missing_credentials'
    exit 13
}
if ($Mode -eq 'verify' -and [string]::IsNullOrWhiteSpace($Code)) {
    Write-Output 'SMS_ERR missing_code'
    Write-SmsResult $false 'validate' 'missing_code'
    exit 13
}

. (Join-Path $here 'yiban-session.ps1')

$session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$res = $null
try {
    $res = Invoke-AccountLogin -account $Account -password $Password -session $session
} catch {
    Write-Output ('SMS_ERR exception: ' + $_.Exception.Message)
    Write-SmsResult $false 'login' 'exception' '' '' $_.Exception.Message
    exit 12
}

$codeStr = [string]$res.code
$phone = ''
if ($res.ok) {
    # 账号本次没有触发 717，直接进入下面的成功收尾
    Write-Output 'SMS_NOTE 717_not_required'
} elseif ($codeStr -eq '717') {
    $phone = ([string]$res.message).Trim()
    if ($Mode -eq 'send') {
        $s = Send-LoginSmsCode -session $session -loginData $res.loginData
        if ($s.ok) {
            Write-Output ('SMS_SENT to=' + $phone)
            Write-SmsResult $true 'send' '' $phone ''
            exit 0
        }
        Write-Output ('SMS_SEND_FAIL code=' + [string]$s.code + ' message=' + [string]$s.message)
        Write-SmsResult $false 'send' ([string]$s.code) $phone ([string]$s.message)
        exit 12
    }
    $c = Confirm-LoginSmsCode -session $session -loginData $res.loginData -vcode $Code -trust $true
    if (-not $c.ok) {
        Write-Output ('SMS_VERIFY_FAIL code=' + [string]$c.code + ' message=' + [string]$c.message)
        Write-SmsResult $false 'verify' ([string]$c.code) $phone ([string]$c.message)
        exit 12
    }
} elseif ($codeStr -eq '0000' -or $codeStr -eq '0001') {
    Write-Output ('SMS_BAD_CREDENTIALS code=' + $codeStr + ' message=' + [string]$res.message)
    Write-SmsResult $false 'login' $codeStr '' ([string]$res.message)
    exit 10
} else {
    Write-Output ('SMS_ERR code=' + $codeStr + ' message=' + [string]$res.message)
    Write-SmsResult $false 'login' $codeStr '' ([string]$res.message)
    exit 12
}

# 登录成功收尾：检查网页登录态 + 保存 cookie/token（与 yiban-cloud-login.ps1 一致）
$isLogin = $false
$loginToken = ''
try {
    $r = Invoke-WebRequest -Uri "$($script:YbWebBase)/ajax/my/getLogin" -Headers @{ 'User-Agent' = $script:YbUA; 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = "$($script:YbWebBase)/" } -WebSession $session -UseBasicParsing -TimeoutSec 15
    $j = $r.Content | ConvertFrom-Json
    $isLogin = ($j.data.isLogin -eq $true)
    if ($j.data.user) { $loginToken = [string]$j.data.user.token }
} catch {
    Write-Output ('SMS_WARN getLogin: ' + $_.Exception.Message)
}

Save-SessionCookies -session $session -loginToken $loginToken

$cookieFile = Join-Path $script:YbBuildDir 'cookie_web.txt'
$cookieText = ''
try { $cookieText = (Get-Content -LiteralPath $cookieFile -Raw -Encoding UTF8).Trim() } catch { }
$m = [regex]::Match($cookieText, 'yiban_user_token=([^;]+)')
if ($m.Success -and $m.Groups[1].Value.Trim() -ne '') {
    Write-Output ('LOGIN_OK isLogin=' + $isLogin + ' cookieToken=True')
    $stage = if ($codeStr -eq '717') { 'verify' } else { 'login' }
    Write-SmsResult $true $stage '' $phone ''
    exit 0
}
Write-Output 'LOGIN_ERR no_yiban_user_token_cookie_after_login'
Write-SmsResult $false 'verify' 'no_cookie' $phone 'no yiban_user_token cookie after login'
exit 12
