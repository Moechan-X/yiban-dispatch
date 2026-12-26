param(
    [int]$WaitSec = 0,
    [int]$PollMs = 0
)
# yiban-cloud-qr.ps1 — 易班网页扫码登录（GitHub Actions runner 用）
# 流程：GET 登录二维码 → 通过 QQ 机器人把二维码图片发到 QQ → 每 2 秒轮询扫码状态
#       （二维码实测约 60 秒过期：过期后自动换新码并重发，直到总等待时间用完）
#       → confirmed 后保存 cookie_web.txt / cookie_ymm.txt / token_web.txt。
# 环境：YIBAN_PROXY（可选，网页请求走该代理）
#       YIBAN_QR_WAIT_SEC（总等待秒，默认 600）、YIBAN_QR_POLL_MS（默认 2000）
#       QQ_BOT_APPID / QQ_BOT_SECRET / QQ_USER_OPENID 或 QQ_GROUP_OPENID / QQ_TARGET_TYPE
# 退出码：0=扫码登录成功；13=QQ 配置缺失；20=等待超时；12=其他失败。
# 结果写 build/qr_result.json。绝不打印 token / secret / 二维码 uuid。

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
if ($env:YIBAN_PROXY) { $PSDefaultParameterValues['Invoke-WebRequest:Proxy'] = $env:YIBAN_PROXY }
if ($PSVersionTable.PSVersion.Major -ge 6) { $PSDefaultParameterValues['Invoke-WebRequest:SkipHeaderValidation'] = $true }

. (Join-Path $here 'yiban-session.ps1')
. (Join-Path $here 'qq-bot-lib.ps1')

$buildDir = $script:YbBuildDir
if (-not (Test-Path -LiteralPath $buildDir)) { [void](New-Item -ItemType Directory -Path $buildDir -Force) }
$resultFile = Join-Path $buildDir 'qr_result.json'

if ($WaitSec -le 0) {
    $WaitSec = 600
    $tmp = 0
    $e = [string]$env:YIBAN_QR_WAIT_SEC
    if ($e -and [int]::TryParse($e, [ref]$tmp) -and $tmp -gt 0) { $WaitSec = $tmp }
}
if ($PollMs -le 0) {
    $PollMs = 2000
    $tmp = 0
    $e = [string]$env:YIBAN_QR_POLL_MS
    if ($e -and [int]::TryParse($e, [ref]$tmp) -and $tmp -ge 500) { $PollMs = $tmp }
}

function Write-QrResult {
    param([bool]$Ok, [string]$Status, [int]$Codes, [int]$ElapsedSec, [string]$ErrorText = '')
    try {
        $o = [ordered]@{
            ok         = $Ok
            status     = $Status
            codes      = $Codes
            elapsedSec = $ElapsedSec
            error      = $ErrorText
            at         = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        }
        [IO.File]::WriteAllText($resultFile, ($o | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($false)))
    } catch { }
}

$cfg = Get-QqBotConfig
if (-not $cfg.ok) {
    Write-Output ('QR_ERR qq_config: ' + $cfg.error)
    Write-QrResult $false 'error' 0 0 ('qq_config: ' + $cfg.error)
    exit 13
}
try { $token = Get-QqBotToken -Config $cfg } catch {
    Write-Output ('QR_ERR token: ' + $_.Exception.Message)
    Write-QrResult $false 'error' 0 0 ('qq_token: ' + $_.Exception.Message)
    exit 12
}

$t0 = Get-Date
$codes = 0
$welcomeSent = $false
$imgFails = 0
$qrImage = Join-Path $buildDir 'qr_login.png'
Write-Output ("QR_START wait_sec=$WaitSec poll_ms=$PollMs target=$($cfg.targetType)")

while ($true) {
    $elapsed = [int]((Get-Date) - $t0).TotalSeconds
    if ($elapsed -ge $WaitSec) { break }

    $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $q = $null
    try { $q = Get-QrLoginInfo -session $session } catch { $q = @{ ok = $false; error = $_.Exception.Message } }
    if (-not $q.ok) {
        Write-Output ('QR_ERR qrcode: ' + [string]$q.error)
        Start-Sleep -Seconds 2
        if (([int]((Get-Date) - $t0).TotalSeconds) -gt 0 -and $codes -eq 0 -and ((Get-Date) - $t0).TotalSeconds -gt 40) {
            Write-QrResult $false 'error' 0 ([int]((Get-Date) - $t0).TotalSeconds) ('qrcode: ' + [string]$q.error)
            exit 12
        }
        continue
    }

    $codes++
    $uuid = [string]$q.uuid
    [IO.File]::WriteAllBytes($qrImage, [byte[]]$q.imageBytes)
    $sentAt = (Get-Date).ToString('HH:mm:ss')
    Write-Output ("QR_CODE #$codes sent_at=$sentAt bytes=$($q.imageBytes.Length)")

    if (-not $welcomeSent) {
        $mins = [int][math]::Round($WaitSec / 60.0)
        $welcome = "易班登录需要扫码：请用易班 App 扫描随后发送的二维码（每个约 1 分钟有效，过期会自动重发新码，最长等 $mins 分钟）。"
        try { [void](Send-QqText -Config $cfg -Token $token -Text $welcome); $welcomeSent = $true } catch { Write-Output ('QQ_WARN welcome: ' + $_.Exception.Message) }
    }
    try {
        [void](Send-QqImage -Config $cfg -Token $token -ImagePath $qrImage -FileName 'yiban_qr.png')
        Write-Output ('QQ_IMG_SENT #' + $codes)
    } catch {
        $imgFails++
        Write-Output ('QQ_ERR image: ' + $_.Exception.Message)
        if ($imgFails -ge 3) {
            Write-QrResult $false 'error' $codes ([int]((Get-Date) - $t0).TotalSeconds) ('qq_image: ' + $_.Exception.Message)
            exit 12
        }
    }

    $codeStart = Get-Date
    $pollFails = 0
    $scannedLogged = $false
    while ($true) {
        Start-Sleep -Milliseconds $PollMs
        if (((Get-Date) - $t0).TotalSeconds -ge $WaitSec) { break }
        $c = Invoke-QrCheck -session $session -uuid $uuid
        if (-not $c.ok) {
            $pollFails++
            if ($pollFails -ge 15) {
                Write-Output 'QR_ERR check_failing (proxy?)'
                Write-QrResult $false 'error' $codes ([int]((Get-Date) - $t0).TotalSeconds) 'qr_check_failing'
                exit 12
            }
            continue
        }
        $pollFails = 0
        $st = [string]$c.status
        if ($st -eq 'scanned' -and -not $scannedLogged) {
            $scannedLogged = $true
            Write-Output 'QR_STATUS scanned（已扫码，等待确认）'
        }
        if ($st -eq 'confirmed') {
            $info = $null
            try { $info = Test-WebSession -session $session } catch { $info = @{ ok = $false } }
            if ($info.ok) {
                Save-SessionCookies -session $session -loginToken ([string]$info.token)
                $el = [int]((Get-Date) - $t0).TotalSeconds
                Write-Output ("QR_CONFIRMED nick=$([string]$info.nick) elapsed=${el}s codes=$codes")
                Write-QrResult $true 'confirmed' $codes $el ''
                exit 0
            }
            Write-Output 'QR_WARN confirmed_but_not_logged_in'
            break
        }
        if ($st -eq 'expired' -or $st -eq 'invalid_client') {
            Write-Output ("QR_STATUS $st after $([int]((Get-Date) - $codeStart).TotalSeconds)s")
            break
        }
    }
    Start-Sleep -Milliseconds 300
}

$el = [int]((Get-Date) - $t0).TotalSeconds
Write-Output ("QR_TIMEOUT codes=$codes elapsed=${el}s")
Write-QrResult $false 'timeout' $codes $el ''
exit 20
