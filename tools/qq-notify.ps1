param(
    [string]$Text = '',
    [string]$TextFile = '',
    [string]$Kind = '',
    [string]$ImagePath = '',
    [string]$ImageName = 'qrcode.png',
    [switch]$DryRun
)
# qq-notify.ps1 — 通过 QQ 官方机器人给固定目标发一条通知（文本，可选附带一张图）。
#   -Kind daily : 按仓库根目录 status.json 生成文案（每日任务结果）
#   -Kind sms   : 按 build/sms_result.json（+ status.json）生成文案（短信登录流程）
#   -Kind qr    : 按 build/qr_result.json（+ status.json）生成文案（扫码登录流程）
#   也可用 -Text / -TextFile 直接给文案；-ImagePath 先发图片再发文案。
# 环境变量：QQ_BOT_APPID / QQ_BOT_SECRET / QQ_USER_OPENID 或 QQ_GROUP_OPENID / QQ_TARGET_TYPE / QQ_API_BASE。
# 成功打印 QQ_NOTIFY_OK；失败打印 QQ_NOTIFY_FAIL（已脱敏）并 exit 1。绝不打印 token / secret。

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $here
. (Join-Path $here 'qq-bot-lib.ps1')

function Read-JsonFile([string]$p) {
    try {
        if (Test-Path -LiteralPath $p) {
            return ((Get-Content -LiteralPath $p -Raw -Encoding UTF8) | ConvertFrom-Json)
        }
    } catch { }
    return $null
}

function Get-CountLine($st) {
    $s = 0; $l = 0; $cm = 0; $p = 0
    if ($st -and $st.counts) {
        $s = [int]$st.counts.signin; $l = [int]$st.counts.like; $cm = [int]$st.counts.comment; $p = [int]$st.counts.post
    }
    return "签到 $s/1 · 点赞 $l/30 · 评论 $cm/30 · 发帖 $p/20"
}

function Format-DailyReport($st) {
    if (-not $st) {
        return ("⚠️ 易班每日任务：未生成 status.json（run " + [string]$env:GITHUB_RUN_ID + "），请到 Actions 查看日志。")
    }
    $date = [string]$st.date
    $cl = Get-CountLine $st
    $mins = [int][math]::Round(([double]$st.elapsedSec) / 60.0)
    $att = [int]$st.attempts
    if ([string]$st.state -eq 'succeeded') {
        $extra = if ($att -eq 0) { '当日配额此前已完成，本次无需重跑' } else { "尝试 $att 次，用时约 $mins 分钟" }
        return ("易班每日任务 $date ✅ 全部完成`n$cl`n$extra")
    }
    $reason = [string]$st.reason
    $detail = ([string]$st.detail).Trim()
    switch ($reason) {
        'login_717_sms_required' {
            $phone = ($detail -replace '^.*message=', '').Trim()
            $ph = if ($phone -and $phone -ne $detail) { "，短信验证码将发到 $phone" } else { '' }
            return ("⚠️ 易班每日任务 $date 未完成：登录已过期，触发短信二次验证$ph`n当前：$cl`n正在自动发送短信验证码：收到后直接把 6 位验证码回复给 QQ 机器人即可自动完成登录（也可发到对话里）；若收不到短信，可回复我「扫码登录」改用二维码。")
        }
        'login_bad_credentials' {
            $d = if ($detail) { "（$detail）" } else { '' }
            return ("❌ 易班登录失败：账号或密码错误$d`n自动重登已停止，请检查仓库 Secrets 的 YIBAN_ACCOUNT / YIBAN_PASSWORD。")
        }
        'login_failed' {
            $d = if ($detail) { "（$detail）" } else { '' }
            return ("❌ 易班自动重登失败$d`n今日：$cl`n可稍后手动触发 yiban-daily，或走扫码/短信登录。")
        }
        'login_missing_credentials' {
            return "❌ 易班缺少 YIBAN_ACCOUNT / YIBAN_PASSWORD，无法自动登录。"
        }
        'token_expired_no_credentials' {
            return "⚠️ 易班 token 已失效，且未配置 YIBAN_ACCOUNT / YIBAN_PASSWORD，无法自动重登。请更新 Secrets。"
        }
        'missing_token_and_credentials' {
            return "⚠️ 易班未配置 token 与账号密码（Secrets），无法执行每日任务。"
        }
        'attempts_exhausted' {
            return ("⚠️ 易班每日任务 $date 未完成（尝试 $att 次后停止，用时约 $mins 分钟）`n当前：$cl`n可能是可用代理耗尽或网络异常，可稍后触发 yiban-daily 重试。")
        }
        default {
            $d = if ($detail) { " $detail" } else { '' }
            return ("⚠️ 易班每日任务 $date 未完成：$reason$d`n当前：$cl")
        }
    }
}

function Format-SmsReport {
    $sr = Read-JsonFile (Join-Path $root 'build/sms_result.json')
    $st = Read-JsonFile (Join-Path $root 'status.json')
    if ($sr) {
        $mode = [string]$sr.mode
        $ok = ($sr.ok -eq $true)
        $stage = [string]$sr.stage
        if ($mode -eq 'send') {
            if ($ok -and $stage -eq 'send') {
                $ph = [string]$sr.phone
                $where = if ($ph) { "至 $ph" } else { '' }
                return "📨 易班短信验证码已发送$where（一般 1 分钟内到，5 分钟内有效）。`n收到后直接把 6 位验证码回复给 QQ 机器人即可自动完成登录；也可把验证码发到对话里手动处理。"
            }
            if ($ok) {
                return "易班登录成功（本次未触发 717），send 模式不执行每日任务；请触发 yiban-daily 完成今日任务。"
            }
            return ("❌ 易班短信验证码发送失败：code=$([string]$sr.code) $([string]$sr.message)`n正在自动改用扫码登录（见后续二维码消息）；也可稍后重试 yiban-sms-login -f mode=send。")
        }
        if ($mode -eq 'verify') {
            if (-not $ok) {
                $hint = ''
                if ([string]$sr.code -eq '0001') { $hint = "`n提示：0001 多为验证码校验异常，可等约 2 分钟用同一验证码重试 verify。" }
                return ("❌ 易班短信验证失败：code=$([string]$sr.code) $([string]$sr.message)$hint")
            }
            return (Format-DailyReport $st)
        }
    }
    return (Format-DailyReport $st)
}

function Format-QrReport {
    $qr = Read-JsonFile (Join-Path $root 'build/qr_result.json')
    $st = Read-JsonFile (Join-Path $root 'status.json')
    if ($qr) {
        $ok = ($qr.ok -eq $true)
        if ($ok) {
            if ($st -and ([string]$st.state -eq 'succeeded')) { return (Format-DailyReport $st) }
            return ("✅ 易班扫码登录成功，但每日任务未全部完成：`n" + (Format-DailyReport $st))
        }
        $stat = [string]$qr.status
        if ($stat -eq 'timeout') {
            $m = [int][math]::Round(([double]$qr.elapsedSec) / 60.0)
            return ("⌛ 易班扫码登录超时：共发送 $([int]$qr.codes) 个二维码（每个约 1 分钟有效），等待约 $m 分钟未扫码。`n可再次触发 yiban-qr-login 获取新二维码，或走短信验证。")
        }
        return ("❌ 易班扫码登录失败：$stat $([string]$qr.error)")
    }
    if ($st) { return (Format-DailyReport $st) }
    return "⚠️ 易班扫码登录异常结束（无 qr_result.json），请到 Actions 查看日志。"
}

$msg = $Text
if (-not $msg -and $TextFile) {
    try { $msg = ([IO.File]::ReadAllText($TextFile, [Text.Encoding]::UTF8)).Trim() } catch { }
}
if (-not $msg -and $Kind) {
    switch ($Kind.ToLowerInvariant()) {
        'daily' { $msg = Format-DailyReport (Read-JsonFile (Join-Path $root 'status.json')) }
        'sms'   { $msg = Format-SmsReport }
        'qr'    { $msg = Format-QrReport }
        default { $msg = '' }
    }
}

if (-not $msg -and -not $ImagePath) { Write-Output 'QQ_NOTIFY_SKIP empty message'; exit 0 }

$preview = ($msg -replace "`r?`n", ' | ')
if ($preview.Length -gt 300) { $preview = $preview.Substring(0, 300) }
Write-Output ('QQ_NOTIFY_TEXT ' + $preview)
if ($DryRun) { exit 0 }

try {
    $cfg = Get-QqBotConfig
    if (-not $cfg.ok) { throw ('QQ_CONFIG_ERR ' + $cfg.error) }
    $token = Get-QqBotToken -Config $cfg
    if ($ImagePath) {
        [void](Send-QqImage -Config $cfg -Token $token -ImagePath $ImagePath -FileName $ImageName)
        Write-Output ('QQ_NOTIFY_IMG_OK target=' + $cfg.targetType)
    }
    if ($msg) {
        $r = Send-QqText -Config $cfg -Token $token -Text $msg
        $id = ''
        try { $id = [string]$r.id } catch { }
        Write-Output ('QQ_NOTIFY_OK target=' + $cfg.targetType + ' id=' + $id)
    }
    exit 0
} catch {
    $em = ($_.Exception.Message -replace '\s+', ' ')
    if ($em.Length -gt 400) { $em = $em.Substring(0, 400) }
    Write-Output ('QQ_NOTIFY_FAIL ' + $em)
    exit 1
}
