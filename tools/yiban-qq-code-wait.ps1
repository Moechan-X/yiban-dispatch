param(
    [int]$TimeoutSec = 420,
    [string]$OutFile = '',
    [switch]$SendReadyNotice
)
# yiban-qq-code-wait.ps1 — 连 QQ 机器人网关（WebSocket），等待目标单聊/群里回复的 4-8 位短信验证码。
# 由 yiban-sms-login.yml 的 send 模式在发码成功后调用：用户直接把验证码回复给机器人即可。
# 只打印长度/状态，绝不打印验证码；验证码写入 -OutFile（默认 <repo>/build/sms_code.txt）。
# 退出码：0 收到验证码；20 超时/未收到；21 配置/连接错误。
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'qq-bot-lib.ps1')
if (-not $OutFile) { $OutFile = Join-Path (Split-Path -Parent $here) 'build/sms_code.txt' }
try { Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue } catch { }

$cfg = $null
try { $cfg = Get-QqBotConfig } catch { }
if (-not $cfg -or -not $cfg.ok) { Write-Output ('QQWAIT_ERR config ' + [string]$cfg.error); exit 21 }
$token = ''
try { $token = Get-QqBotToken -Config $cfg } catch { Write-Output ('QQWAIT_ERR token ' + ($_.Exception.Message -replace '\s+', ' ')); exit 21 }

$url = ''
try {
    $hdr = @{ Authorization = ('QQBot ' + $token); 'User-Agent' = 'yiban-qqbot-wait/1.0' }
    $gw = Invoke-RestMethod -Uri ($cfg.base + '/gateway') -Headers $hdr -TimeoutSec 20
    $url = [string]$gw.url
} catch {
    Write-Output ('QQWAIT_ERR gateway ' + ($_.Exception.Message -replace '\s+', ' '))
    exit 21
}
if (-not $url) { Write-Output 'QQWAIT_ERR gateway url empty'; exit 21 }
Write-Output ('QQWAIT_GATEWAY host=' + ([Uri]$url).Host + ' target=' + $cfg.targetType + ' timeout=' + $TimeoutSec)

$deadlineAt = [DateTime]::UtcNow.AddSeconds($TimeoutSec)

$ws = New-Object System.Net.WebSockets.ClientWebSocket
$ct = [System.Threading.CancellationToken]::None
try {
    $ctask = $ws.ConnectAsync([Uri]$url, $ct)
    if (-not $ctask.Wait(20000)) { Write-Output 'QQWAIT_ERR connect timeout'; exit 21 }
} catch {
    Write-Output ('QQWAIT_ERR connect ' + ($_.Exception.Message -replace '\s+', ' '))
    exit 21
}
Write-Output 'QQWAIT_CONNECTED'

$buf = New-Object byte[] 65536
$script:pending = $null
function Start-Recv {
    $seg = New-Object 'System.ArraySegment[byte]' -ArgumentList (,$buf)
    $script:pending = $ws.ReceiveAsync($seg, $ct)
}
function Send-Json($obj) {
    $bytes = [Text.Encoding]::UTF8.GetBytes(($obj | ConvertTo-Json -Compress -Depth 10))
    $seg = New-Object 'System.ArraySegment[byte]' -ArgumentList (,$bytes)
    $null = $ws.SendAsync($seg, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, $ct).GetAwaiter().GetResult()
}
function Get-Msg([int]$timeoutMs) {
    $sb = New-Object System.Text.StringBuilder
    $dl = [DateTime]::UtcNow.AddMilliseconds($timeoutMs)
    while ($true) {
        if (-not $script:pending) { Start-Recv }
        $remain = [int]($dl - [DateTime]::UtcNow).TotalMilliseconds
        if ($remain -lt 0) { $remain = 0 }
        if (-not $script:pending.Wait($remain)) { return $null }
        try { $r = $script:pending.Result } catch { return '__CLOSE__' }
        $script:pending = $null
        if ($r.MessageType -eq [System.Net.WebSockets.WebSocketMessageType]::Close) { return '__CLOSE__' }
        [void]$sb.Append([Text.Encoding]::UTF8.GetString($buf, 0, $r.Count))
        if ($r.EndOfMessage) { return $sb.ToString() }
        $dl = [DateTime]::UtcNow.AddSeconds(10)
    }
}

$helloRaw = Get-Msg 15000
if (-not $helloRaw -or $helloRaw -eq '__CLOSE__') { Write-Output 'QQWAIT_ERR no hello'; exit 21 }
$hello = $helloRaw | ConvertFrom-Json
$interval = [int]$hello.d.heartbeat_interval
if ($interval -le 0) { $interval = 41250 }
Write-Output ("QQWAIT_HELLO op=$($hello.op) interval=$interval")

Send-Json @{
    op = 2
    d = @{
        token = ('QQBot ' + $token)
        intents = 33554432
        shard = @(0, 1)
        properties = @{ '$os' = 'linux'; '$browser' = 'yiban-qq-code-wait'; '$device' = 'yiban-qq-code-wait' }
    }
}

$lastSeq = $null
$nextBeat = [DateTime]::UtcNow.AddMilliseconds($interval)
$got = $false
$codeVal = ''

while ([DateTime]::UtcNow -lt $deadlineAt) {
    if ($ws.State -ne [System.Net.WebSockets.WebSocketState]::Open) { Write-Output ('QQWAIT_CLOSED ' + $ws.State); break }
    $raw = Get-Msg 1000
    if ($raw -eq '__CLOSE__') { Write-Output 'QQWAIT_CLOSED_BY_SERVER'; break }
    if ($raw) {
        $msg = $raw | ConvertFrom-Json
        if ($null -ne $msg.s) { $lastSeq = $msg.s }
        if ($msg.op -eq 0) {
            $t = [string]$msg.t
            if ($t -eq 'READY') {
                $uname = ''
                try { $uname = [string]$msg.d.user.username } catch { }
                Write-Output ('QQWAIT_READY user=' + $uname)
                if ($SendReadyNotice) {
                    try {
                        $note = "📡 验证码监听已就绪：请直接把短信里的 6 位验证码回复给本机器人（超天醬BOT）即可，剩下的登录会自动完成。"
                        [void](Send-QqText -Config $cfg -Token $token -Text $note)
                        Write-Output 'QQWAIT_NOTICE_SENT'
                    } catch {
                        Write-Output ('QQWAIT_NOTICE_FAIL ' + ($_.Exception.Message -replace '\s+', ' '))
                    }
                }
            } elseif ($t -eq 'C2C_MESSAGE_CREATE' -or $t -eq 'GROUP_AT_MESSAGE_CREATE' -or $t -eq 'GROUP_MESSAGE_CREATE') {
                $matchTarget = $false
                if ($t -eq 'C2C_MESSAGE_CREATE') {
                    $oid = ''
                    if ($msg.d.author) {
                        $oid = [string]$msg.d.author.user_openid
                        if (-not $oid) { $oid = [string]$msg.d.author.openid }
                    }
                    if ($cfg.targetType -eq 'user' -and $oid -eq $cfg.openid) { $matchTarget = $true }
                    elseif ($cfg.targetType -eq 'user') { Write-Output 'QQWAIT_IGNORED other_user' }
                } else {
                    $gid = [string]$msg.d.group_openid
                    if ($cfg.targetType -eq 'group' -and $gid -eq $cfg.openid) { $matchTarget = $true }
                }
                if ($matchTarget) {
                    $content = ([string]$msg.d.content).Trim()
                    $m = [regex]::Match($content, '(?<!\d)(\d{4,8})(?!\d)')
                    if ($m.Success) {
                        $codeVal = $m.Groups[1].Value
                        $got = $true
                        break
                    }
                    Write-Output ('QQWAIT_IGNORED text len=' + $content.Length)
                }
            } else {
                Write-Output ('QQWAIT_EVENT t=' + $t)
            }
        } elseif ($msg.op -eq 1) {
            Send-Json @{ op = 1; d = $lastSeq }
        } elseif ($msg.op -eq 11) {
            # heartbeat ack
        } elseif ($msg.op -eq 7 -or $msg.op -eq 9) {
            Write-Output ('QQWAIT_OP op=' + [int]$msg.op)
            break
        }
    }
    if ([DateTime]::UtcNow -ge $nextBeat) {
        Send-Json @{ op = 1; d = $lastSeq }
        $nextBeat = [DateTime]::UtcNow.AddMilliseconds($interval)
    }
}

try { [void]$ws.CloseAsync([System.Net.WebSockets.WebSocketCloseStatus]::NormalClosure, 'bye', $ct).Wait(3000) } catch { }

if (-not $got) { Write-Output 'QQWAIT_TIMEOUT'; exit 20 }
[IO.File]::WriteAllText($OutFile, $codeVal, (New-Object Text.UTF8Encoding($false)))
Write-Output ('QQWAIT_CODE_RECEIVED len=' + $codeVal.Length)
exit 0
