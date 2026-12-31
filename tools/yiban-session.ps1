# 易班网页会话与登录辅助库（供主程序及后台 runspace dot-source 使用）
#
# 账号密码登录流程（2026-12-22 实测）：
#   1. GET  /login                    取 RSA 公钥 data-keys 与 data-keys-time
#   2. POST /login/getCapthaKeyAjax   查询登录页图像测试题类型（type=0 数美 / type=1 易盾）；
#                                     循环查询直到返回 type=0 后，用 tools\image-test-service.ps1 求解得到 rid / yt
#   3. POST /login/doLoginAjax        表单：account、password(RSA)、keysTime、captcha、is_rember、
#                                     captcha_type=0、rid、yt
#        返回 code：200 登录成功；717 需要短信二次验证（message 为脱敏手机号）；0000/0001 账号或密码错误
#   4. 若返回 717：POST /login/sendVcodeAjax {account, captcha_type, rid, yt} 发送短信验证码
#                  POST /login/checkVcodeAjax {account, vcode} 校验验证码
#                  POST /login/doLoginAjax（同一组 account/password/keysTime/captcha 数据 + is_trust=1）完成登录

$script:YbWebBase = 'https://www.yiban.cn'
$script:YbUA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.7977.130 Safari/537.36'
$script:YbRoot = Split-Path $PSScriptRoot -Parent
$script:YbBuildDir = Join-Path $script:YbRoot 'build'

. (Join-Path $PSScriptRoot 'image-test-service.ps1')

function Save-SessionCookies {
    param($session, $loginToken)
    $pairs = New-Object System.Collections.ArrayList
    foreach ($c in $session.Cookies.GetCookies([Uri]$script:YbWebBase)) {
        [void]$pairs.Add($c.Name + '=' + $c.Value)
    }
    $cookieHeader = ($pairs -join '; ')
    [IO.File]::WriteAllText((Join-Path $script:YbBuildDir 'cookie_web.txt'), $cookieHeader, (New-Object Text.UTF8Encoding($false)))

    # token_web.txt 必须保存 Cookie 里的 yiban_user_token（App 接口 /api/v4/* 只认这个；
    # getLogin 返回的 token 不适用于 App 接口，带它请求会返回 106）
    $cookieToken = ''
    $tm = [regex]::Match($cookieHeader, 'yiban_user_token=([^;]+)')
    if ($tm.Success) { $cookieToken = $tm.Groups[1].Value.Trim() }
    $writeTok = if ($cookieToken) { $cookieToken } else { $loginToken }

    # 易瞄瞄会话：同一套 cookie（含 yiban_user_token；smdid 由 .thumbcache_* 计算）
    $ymmPairs = New-Object System.Collections.ArrayList
    foreach ($p in $pairs) { [void]$ymmPairs.Add($p) }
    if ($writeTok -and -not ($cookieHeader -match 'yiban_user_token=')) {
        [void]$ymmPairs.Add('yiban_user_token=' + $writeTok)
    }
    # 保留旧 cookie_ymm.txt 中的设备/会话类 cookie（登录接口不会重新下发 .thumbcache_*、PHPSESSID、smidV2）
    $oldYmmFile = Join-Path $script:YbBuildDir 'cookie_ymm.txt'
    if (Test-Path -LiteralPath $oldYmmFile) {
        try {
            $oldCk = (Get-Content -LiteralPath $oldYmmFile -Raw -Encoding UTF8).Trim()
            foreach ($pair in ($oldCk -split ';\s*')) {
                $kv = $pair -split '=', 2
                if ($kv.Count -ne 2 -or $kv[0].Trim() -eq '') { continue }
                $name = $kv[0].Trim()
                if ($name -like '.thumbcache_*' -or $name -eq 'PHPSESSID' -or $name -eq 'smidV2') {
                    $has = $false
                    foreach ($q in $ymmPairs) { if (($q -split '=', 2)[0].Trim() -eq $name) { $has = $true; break } }
                    if (-not $has) { [void]$ymmPairs.Add($name + '=' + $kv[1].Trim()) }
                }
            }
        } catch { }
    }
    # 新登录不会下发 .thumbcache_*（数美设备 ID）：缺失时生成一个稳定的设备标识，供 ymm 接口计算 smdid 请求头
    $hasThumb = $false
    foreach ($q in $ymmPairs) { if (($q -split '=', 2)[0].Trim() -like '.thumbcache_*') { $hasThumb = $true; break } }
    if (-not $hasThumb) {
        $rnd = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
        [void]$ymmPairs.Add('.thumbcache_' + $rnd.Substring(0, 12) + '=' + [Uri]::EscapeDataString($rnd))
    }
    [IO.File]::WriteAllText((Join-Path $script:YbBuildDir 'cookie_ymm.txt'), ($ymmPairs -join '; '), (New-Object Text.UTF8Encoding($false)))
    if ($writeTok) {
        [IO.File]::WriteAllText((Join-Path $script:YbBuildDir 'token_web.txt'), $writeTok, (New-Object Text.UTF8Encoding($false)))
    } else {
        $m = [regex]::Match($cookieHeader, 'yiban_user_token=([0-9a-fA-F]+)')
        if ($m.Success) { [IO.File]::WriteAllText((Join-Path $script:YbBuildDir 'token_web.txt'), $m.Groups[1].Value, (New-Object Text.UTF8Encoding($false))) }
    }
}

function Test-WebSession {
    param($session)
    try {
        $r = Invoke-WebRequest -Uri "$script:YbWebBase/ajax/my/getLogin" -Headers @{ 'User-Agent' = $script:YbUA; 'X-Requested-With' = 'XMLHttpRequest' } -WebSession $session -UseBasicParsing -TimeoutSec 15
        $j = $r.Content | ConvertFrom-Json
        if ($j.data -and $j.data.isLogin -eq $true) {
            return @{ ok = $true; nick = [string]$j.data.user.nick; id = [string]$j.data.user.id; token = [string]$j.data.user.token }
        }
        return @{ ok = $false }
    } catch { return @{ ok = $false } }
}

function New-YbLoginHeaders {
    return @{
        'User-Agent'       = $script:YbUA
        'X-Requested-With' = 'XMLHttpRequest'
        'Referer'          = "$script:YbWebBase/login"
        'Origin'           = $script:YbWebBase
        'Content-Type'     = 'application/x-www-form-urlencoded; charset=UTF-8'
    }
}

function Invoke-YbLoginPost {
    param($session, [string]$Path, [string[]]$Pairs)
    $body = ($Pairs -join '&')
    $resp = Invoke-WebRequest -Uri ($script:YbWebBase + $Path) -Method Post -Body ([Text.Encoding]::UTF8.GetBytes($body)) -Headers (New-YbLoginHeaders) -WebSession $session -UseBasicParsing -TimeoutSec 25
    return ($resp.Content | ConvertFrom-Json)
}

function Get-ShumeiLoginCaptcha {
    # 查询登录页图像测试题类型，type=0（数美）时自动求解并返回 rid/yt
    param($session)
    $h = @{ 'User-Agent' = $script:YbUA; 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = "$script:YbWebBase/login"; 'Origin' = $script:YbWebBase }
    for ($i = 0; $i -lt 40; $i++) {
        try {
            $r = Invoke-WebRequest -Uri "$script:YbWebBase/login/getCapthaKeyAjax" -Method Post -Headers $h -WebSession $session -UseBasicParsing -TimeoutSec 20
            $j = $r.Content | ConvertFrom-Json
            if ("$($j.code)" -eq '200' -and $j.data -and "$($j.data.type)" -eq '0') {
                $solve = Invoke-YibanCaptchaAutoSolve -Mode 'spatial_select' -MaxAttempts 3 -TimeoutSec 45
                if ($solve.ok -and $solve.ticket) {
                    return @{ ok = $true; rid = [string]$solve.ticket.rid; yt = [string]$solve.ticket.yt }
                }
                return @{ ok = $false; error = '图像测试题求解失败: ' + [string]$solve.error }
            }
        } catch { }
        Start-Sleep -Milliseconds 200
    }
    return @{ ok = $false; error = '未能获取到可处理的图像测试题类型' }
}

function ConvertTo-YibanRsaPassword {
    param([string]$PublicKey, [string]$Password)
    # 解析登录页 data-keys 的 RSA 公钥（SubjectPublicKeyInfo），按 PKCS#1 v1.5 加密密码并返回 base64。
    # 用 RSA.Create() 而不是 RSACryptoServiceProvider：后者在 Linux / .NET Core（GitHub runner）不可用，
    # RSA.Create() 在 Windows PowerShell 5.1 与 PowerShell 7 均可用。
    $b64 = ($PublicKey -replace '-----[^-]+-----', '' -replace '\s', '')
    $der = [Convert]::FromBase64String($b64)
    $mo = -1
    for ($i = 0; $i -lt $der.Length - 4; $i++) {
        if ($der[$i] -eq 2 -and $der[$i + 1] -eq 0x81 -and $der[$i + 2] -eq 0x81 -and $der[$i + 3] -eq 0) { $mo = $i + 4; break }
    }
    if ($mo -lt 0 -or ($mo + 128) -gt $der.Length) { throw '无法解析登录页 RSA 公钥' }
    $mod = New-Object byte[] 128
    [Array]::Copy($der, $mo, $mod, 0, 128)
    $pars = New-Object System.Security.Cryptography.RSAParameters
    $pars.Modulus = $mod
    $pars.Exponent = [byte[]](1, 0, 1)
    $rsa = [System.Security.Cryptography.RSA]::Create()
    try {
        $rsa.ImportParameters($pars)
        return [Convert]::ToBase64String($rsa.Encrypt([Text.Encoding]::UTF8.GetBytes($Password), [System.Security.Cryptography.RSAEncryptionPadding]::Pkcs1))
    } finally {
        $rsa.Dispose()
    }
}

function Invoke-AccountLogin {
    param([string]$account, [string]$password, $session)
    # 1) 打开登录页取公钥与 keysTime（只取一次；求解后不能再刷新登录页，否则页面令牌失效返回 712）
    $page = Invoke-WebRequest -Uri "$script:YbWebBase/login" -UserAgent $script:YbUA -WebSession $session -UseBasicParsing -TimeoutSec 20
    $html = $page.Content
    $keyMatch = [regex]::Match($html, "data-keys='([^']+)'")
    if (-not $keyMatch.Success) { $keyMatch = [regex]::Match($html, 'data-keys="([^"]+)"') }
    $timeMatch = [regex]::Match($html, 'data-keys-time=.([0-9\.]+)')
    if (-not $keyMatch.Success -or -not $timeMatch.Success) { return @{ ok = $false; code = 'noform'; message = '登录页未找到公钥' } }
    $pubKey = $keyMatch.Groups[1].Value
    $keysTime = $timeMatch.Groups[1].Value

    try {
        $encPwd = ConvertTo-YibanRsaPassword -PublicKey $pubKey -Password $password
    } catch {
        return @{ ok = $false; code = 'rsa'; message = ('密码加密失败: ' + $_.Exception.Message) }
    }

    # 2) 查询图像测试题类型（type=0 数美）并求解得到 rid / yt
    $cap = Get-ShumeiLoginCaptcha -session $session
    if (-not $cap.ok) { return @{ ok = $false; code = 'captcha'; message = [string]$cap.error } }

    $loginData = @{ account = $account; password = $encPwd; keysTime = $keysTime; captcha = ''; is_rember = '1'; captcha_type = '0'; rid = [string]$cap.rid; yt = [string]$cap.yt }
    try {
        $j = Invoke-YbLoginPost -session $session -Path '/login/doLoginAjax' -Pairs @(
            ('account=' + [Uri]::EscapeDataString($account)),
            ('password=' + [Uri]::EscapeDataString($encPwd)),
            ('keysTime=' + [Uri]::EscapeDataString($keysTime)),
            'captcha=',
            'is_rember=1',
            'captcha_type=0',
            ('rid=' + [Uri]::EscapeDataString([string]$cap.rid)),
            ('yt=' + [Uri]::EscapeDataString([string]$cap.yt))
        )
    } catch { return @{ ok = $false; code = 'error'; message = $_.Exception.Message } }
    $code = [string]$j.code
    if ($code -eq '200') { return @{ ok = $true; code = $code; message = [string]$j.message; data = $j.data } }
    if ($code -eq '717') { return @{ ok = $false; code = $code; message = [string]$j.message; phone = [string]$j.message; loginData = $loginData } }
    return @{ ok = $false; code = $code; message = [string]$j.message }
}

function Send-LoginSmsCode {
    param($session, $loginData)
    # 优先复用登录步骤已通过校验的凭据（实测 sendVcodeAjax 接受同一 rid/yt，无需重新求解）
    if ($loginData -and [string]$loginData.rid -ne '' -and [string]$loginData.yt -ne '') {
        try {
            $j0 = Invoke-YbLoginPost -session $session -Path '/login/sendVcodeAjax' -Pairs @(
                ('account=' + [Uri]::EscapeDataString([string]$loginData.account)),
                'captcha_type=0',
                ('rid=' + [Uri]::EscapeDataString([string]$loginData.rid)),
                ('yt=' + [Uri]::EscapeDataString([string]$loginData.yt))
            )
            if ("$($j0.code)" -eq '200') { return @{ ok = $true; code = '200'; message = [string]$j0.message } }
        } catch { }
    }
    # 复用失败时重新获取凭据再发送
    $cap = Get-ShumeiLoginCaptcha -session $session
    if (-not $cap.ok) { return @{ ok = $false; message = [string]$cap.error } }
    if ($loginData -is [hashtable]) {
        $loginData.captcha_type = '0'; $loginData.rid = [string]$cap.rid; $loginData.yt = [string]$cap.yt
    }
    try {
        $j = Invoke-YbLoginPost -session $session -Path '/login/sendVcodeAjax' -Pairs @(
            ('account=' + [Uri]::EscapeDataString([string]$loginData.account)),
            'captcha_type=0',
            ('rid=' + [Uri]::EscapeDataString([string]$cap.rid)),
            ('yt=' + [Uri]::EscapeDataString([string]$cap.yt))
        )
    } catch { return @{ ok = $false; message = $_.Exception.Message } }
    $code = [string]$j.code
    return @{ ok = ($code -eq '200'); code = $code; message = [string]$j.message }
}

function Confirm-LoginSmsCode {
    param($session, $loginData, [string]$vcode, [bool]$trust = $true)
    try {
        $c = Invoke-YbLoginPost -session $session -Path '/login/checkVcodeAjax' -Pairs @(
            ('account=' + [Uri]::EscapeDataString([string]$loginData.account)),
            ('vcode=' + [Uri]::EscapeDataString($vcode))
        )
    } catch { return @{ ok = $false; code = 'error'; message = $_.Exception.Message } }
    if ("$($c.code)" -ne '200') { return @{ ok = $false; code = [string]$c.code; message = [string]$c.message } }
    $trustVal = if ($trust) { '1' } else { '0' }
    try {
        $j = Invoke-YbLoginPost -session $session -Path '/login/doLoginAjax' -Pairs @(
            ('account=' + [Uri]::EscapeDataString([string]$loginData.account)),
            ('password=' + [Uri]::EscapeDataString([string]$loginData.password)),
            ('keysTime=' + [Uri]::EscapeDataString([string]$loginData.keysTime)),
            'captcha=',
            'is_rember=1',
            ('is_trust=' + $trustVal),
            'captcha_type=0',
            ('rid=' + [Uri]::EscapeDataString([string]$loginData.rid)),
            ('yt=' + [Uri]::EscapeDataString([string]$loginData.yt))
        )
    } catch { return @{ ok = $false; code = 'error'; message = $_.Exception.Message } }
    $code = [string]$j.code
    return @{ ok = ($code -eq '200'); code = $code; message = [string]$j.message; data = $j.data }
}

function Get-CookieSession {
    param([string]$CookieFile, [string]$CookieHost = 'www.yiban.cn')
    if (-not (Test-Path $CookieFile)) { return $null }
    try {
        $s = New-Object Microsoft.PowerShell.Commands.WebRequestSession
        $ck = (Get-Content $CookieFile -Raw -Encoding UTF8).Trim()
        foreach ($pair in ($ck -split ';\s*')) {
            $kv = $pair -split '=', 2
            if ($kv.Count -ne 2) { continue }
            try { $s.Cookies.Add((New-Object System.Net.Cookie($kv[0].Trim(), $kv[1].Trim(), '/', $CookieHost))) } catch { }
        }
        return $s
    } catch { return $null }
}

function New-YbTrustDeviceSession {
    # 用 is_trust=1 登录时服务端下发的受信设备 cookie（yiban_trust_device / yiban_trust_device_<hash>）建立登录会话。
    # 只带这两个 cookie、不带旧的 yiban_user_token / YB_SSID：
    # - GET /login 不会因为已登录而跳转首页，仍能取到 RSA 公钥与 keysTime；
    # - doLoginAjax 能识别受信设备，直接返回 code=200 并重新签发受信设备 cookie，跳过 717 短信二次验证。
    # cookie 文件缺失或没有受信 cookie 时返回空会话（此时登录会走 717 短信流程）。
    param([string]$CookieFile, [string]$CookieHost = 'www.yiban.cn')
    $s = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    if (-not (Test-Path -LiteralPath $CookieFile)) { return $s }
    try {
        $ck = (Get-Content -LiteralPath $CookieFile -Raw -Encoding UTF8).Trim()
        foreach ($pair in ($ck -split ';\s*')) {
            $kv = $pair -split '=', 2
            if ($kv.Count -ne 2) { continue }
            $name = $kv[0].Trim()
            if ($name -notlike 'yiban_trust_device*') { continue }
            try { $s.Cookies.Add((New-Object System.Net.Cookie($name, $kv[1].Trim(), '/', $CookieHost))) } catch { }
        }
    } catch { }
    return $s
}

function Get-QrLoginInfo {
    param($session)
    try {
        $r = Invoke-WebRequest -Uri "$script:YbWebBase/user/loginscan/qrcode" -UserAgent $script:YbUA -Headers @{ 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = "$script:YbWebBase/login" } -WebSession $session -UseBasicParsing -TimeoutSec 20
        $j = $r.Content | ConvertFrom-Json
        if ("$($j.code)" -ne '200' -or -not $j.data) { return @{ ok = $false; error = ('获取二维码失败: ' + $j.message) } }
        $imgResp = Invoke-WebRequest -Uri ([string]$j.data.qrcode) -UserAgent $script:YbUA -UseBasicParsing -TimeoutSec 20
        return @{ ok = $true; uuid = [string]$j.data.uuid; imageBytes = [byte[]]$imgResp.Content }
    } catch { return @{ ok = $false; error = $_.Exception.Message } }
}

function Invoke-QrCheck {
    param($session, [string]$uuid)
    try {
        $c = Invoke-WebRequest -Uri ("$script:YbWebBase/user/loginscan/check?uuid=" + [Uri]::EscapeDataString($uuid)) -UserAgent $script:YbUA -WebSession $session -Headers @{ 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = "$script:YbWebBase/login" } -UseBasicParsing -TimeoutSec 15
        $cj = $c.Content | ConvertFrom-Json
        if ("$($cj.code)" -ne '200' -or -not $cj.data) { return @{ ok = $false; status = '' } }
        return @{ ok = $true; status = [string]$cj.data.status }
    } catch { return @{ ok = $false; status = '' } }
}
