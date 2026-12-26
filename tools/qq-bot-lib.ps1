# qq-bot-lib.ps1 — QQ 官方机器人 HTTP API 小工具（dot-source 使用，执行时不做任何动作）
#
# 环境变量：
#   QQ_BOT_APPID / QQ_BOT_SECRET        机器人 AppID / AppSecret（GitHub Secrets）
#   QQ_USER_OPENID                      单聊目标 user_openid（Secret）
#   QQ_GROUP_OPENID                     群聊目标 group_openid（Secret，可选）
#   QQ_TARGET_TYPE                      user | group（可选；默认：有 QQ_USER_OPENID 用 user，否则 group）
#   QQ_API_BASE                         可选；默认沙箱 https://sandbox.api.sgroup.qq.com（免 IP 白名单）
#                                       可设 https://api.sgroup.qq.com（正式环境，需把出口 IP 加白名单）
#
# 注意：本库不打印 token / secret / appsecret；token 由调用方传入。

function Get-QqBotConfig {
    $appid = ([string]$env:QQ_BOT_APPID).Trim()
    $secret = ([string]$env:QQ_BOT_SECRET).Trim()
    $user = ([string]$env:QQ_USER_OPENID).Trim()
    $group = ([string]$env:QQ_GROUP_OPENID).Trim()
    $tt = ([string]$env:QQ_TARGET_TYPE).Trim().ToLowerInvariant()
    $base = ([string]$env:QQ_API_BASE).Trim()
    if (-not $base) { $base = 'https://sandbox.api.sgroup.qq.com' }
    if (-not $appid -or -not $secret) { return @{ ok = $false; error = 'missing QQ_BOT_APPID/QQ_BOT_SECRET' } }
    if (-not $tt) { if ($user) { $tt = 'user' } elseif ($group) { $tt = 'group' } }
    $openid = ''
    if ($tt -eq 'user' -and $user) { $openid = $user }
    elseif ($tt -eq 'group' -and $group) { $openid = $group }
    if (-not $openid) { return @{ ok = $false; error = 'missing QQ_USER_OPENID/QQ_GROUP_OPENID' } }
    return @{ ok = $true; appId = $appid; secret = $secret; base = $base.TrimEnd('/'); targetType = $tt; openid = $openid }
}

function Get-QqBotToken {
    param($Config)
    $body = @{ appId = $Config.appId; clientSecret = $Config.secret } | ConvertTo-Json -Compress
    try {
        $tk = Invoke-RestMethod -Method Post -Uri 'https://bots.qq.com/app/getAppAccessToken' -ContentType 'application/json' -Body ([Text.Encoding]::UTF8.GetBytes([string]$body)) -TimeoutSec 20
    } catch {
        $m = $_.Exception.Message
        throw ('QQ_TOKEN_ERR ' + ($m -replace '\s+', ' '))
    }
    $t = [string]$tk.access_token
    if (-not $t) { throw 'QQ_TOKEN_ERR empty access_token' }
    return $t
}

function New-QqMsgSeq {
    $ms = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    return [int]($ms % 2000000000)
}

function Invoke-QqBotApi {
    param($Config, [string]$Token, [string]$Method, [string]$Path, $BodyObj = $null, [int]$TimeoutSec = 25)
    $p = @{
        Method      = $Method
        Uri         = ($Config.base + $Path)
        Headers     = @{ Authorization = ('QQBot ' + $Token); 'User-Agent' = 'yiban-qqbot/1.0' }
        TimeoutSec  = $TimeoutSec
        ErrorAction = 'Stop'
    }
    if ($PSVersionTable.PSVersion.Major -ge 6) { $p['NoProxy'] = $true }
    if ($null -ne $BodyObj) {
        $p['ContentType'] = 'application/json; charset=utf-8'
        $p['Body'] = [Text.Encoding]::UTF8.GetBytes([string]($BodyObj | ConvertTo-Json -Compress -Depth 8))
    }
    try {
        return (Invoke-RestMethod @p)
    } catch {
        $detail = $_.Exception.Message
        try { if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $detail = [string]$_.ErrorDetails.Message } } catch { }
        $detail = ($detail -replace '\s+', ' ')
        if ($detail.Length -gt 300) { $detail = $detail.Substring(0, 300) }
        throw ('QQ_API_ERR ' + $Method + ' ' + $Path + ' -> ' + $detail)
    }
}

function Send-QqText {
    param($Config, [string]$Token, [string]$Text)
    $path = if ($Config.targetType -eq 'group') { '/v2/groups/' + $Config.openid + '/messages' } else { '/v2/users/' + $Config.openid + '/messages' }
    $body = @{ content = $Text; msg_type = 0; msg_seq = (New-QqMsgSeq) }
    return (Invoke-QqBotApi -Config $Config -Token $Token -Method 'POST' -Path $path -BodyObj $body)
}

function Send-QqImage {
    param($Config, [string]$Token, [string]$ImagePath, [string]$FileName = 'qrcode.png')
    if (-not (Test-Path -LiteralPath $ImagePath)) { throw ('QQ_IMAGE_ERR missing file ' + $ImagePath) }
    $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($ImagePath))
    $prefix = if ($Config.targetType -eq 'group') { '/v2/groups/' + $Config.openid } else { '/v2/users/' + $Config.openid }
    $up = Invoke-QqBotApi -Config $Config -Token $Token -Method 'POST' -Path ($prefix + '/files') -BodyObj @{
        file_type    = 1
        file_name    = $FileName
        file_data    = $b64
        srv_send_msg = $false
    } -TimeoutSec 40
    $fi = [string]$up.file_info
    if (-not $fi) { throw 'QQ_IMAGE_ERR upload returned no file_info' }
    $body = @{ msg_type = 7; media = @{ file_info = $fi }; msg_seq = (New-QqMsgSeq) }
    return (Invoke-QqBotApi -Config $Config -Token $Token -Method 'POST' -Path ($prefix + '/messages') -BodyObj $body)
}
