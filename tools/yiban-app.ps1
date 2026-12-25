param(
    [string]$Token = '',
    [string]$TokenFile = '',
    [string]$UserId = '95173904',
    [switch]$Json
)
# 易班 App 接口脚本（电脑端 / Windows PowerShell 5.1）：签到 + 当前网薪
#
# 关键发现：App 接口（m.yiban.cn/api/v4/*）接受**网页登录后的 yiban_user_token**，放在 query 参数
# `access_token=` 里即可，不需要 App 签名（yb-sign）：
#   GET  /api/v4/checkin/question?access_token=...   今日签到状态 + 题目（isChecked=1 已签到）
#   POST /api/v4/checkin/answer?access_token=...     form: optionId=<选项id> 提交签到
#   GET  /api/v4/users?access_token=...              当前用户资料：data.profile.growthMoney（当前网薪）、growthExp（成长值）
#
# Token 来源：浏览器登录 www.yiban.cn 后，/ajax/my/getLogin 返回的 data.user.token（32 位），
#            或从 Cookie yiban_user_token=... 取。保存到 build\token_web.txt。
# 用法：
#   powershell -ExecutionPolicy Bypass -File tools\yiban-app.ps1 -TokenFile build\token_web.txt
#   powershell -ExecutionPolicy Bypass -File tools\yiban-app.ps1 -TokenFile build\token_web.txt -Json

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# 云端执行（GitHub Actions）：走 YIBAN_PROXY 指定的 HTTP 代理（本机正常运行时不会设置该环境变量）
if ($env:YIBAN_PROXY) {
    $PSDefaultParameterValues['Invoke-WebRequest:Proxy'] = $env:YIBAN_PROXY
    $PSDefaultParameterValues['Invoke-RestMethod:Proxy'] = $env:YIBAN_PROXY
}
# PS7 会校验 User-Agent 头格式，Android UA 中的分号会被判非法（见 yiban-state.ps1 同名注释）
if ($PSVersionTable.PSVersion.Major -ge 6) {
    $PSDefaultParameterValues['Invoke-WebRequest:SkipHeaderValidation'] = $true
    $PSDefaultParameterValues['Invoke-RestMethod:SkipHeaderValidation'] = $true
}

$UA = 'Mozilla/5.0 (Linux; Android 14; 22081281AC; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/130.0.6723.86 Mobile Safari/537.36 yiban_android/5.2.4;webank/h5face;webank/2.0'
$BASE = 'https://m.yiban.cn'

if ($Token -eq '' -and $TokenFile -ne '') {
    $Token = (Get-Content $TokenFile -Raw -Encoding UTF8).Trim()
}
# App 接口只认 Cookie 里的 yiban_user_token；若同目录 cookie_web.txt 里存在则优先使用
if ($TokenFile -ne '') {
    $ckFile = Join-Path (Split-Path -Parent $TokenFile) 'cookie_web.txt'
    if (Test-Path -LiteralPath $ckFile) {
        try {
            $ck = (Get-Content -LiteralPath $ckFile -Raw -Encoding UTF8).Trim()
            $m = [regex]::Match($ck, 'yiban_user_token=([^;]+)')
            if ($m.Success -and $m.Groups[1].Value.Trim() -ne '') { $Token = $m.Groups[1].Value.Trim() }
        } catch { }
    }
}
if ($Token -eq '') {
    Write-Output 'ERROR: 缺少 Token（-Token 或 -TokenFile）'
    exit 1
}

$H = @{
    'User-Agent' = $UA
    'clientType' = '1'
    'appVersion' = '5.2.4'
    'platform'   = 'android'
    'Accept'     = 'application/json'
}

function Invoke-App([string]$Method, [string]$Path, [string]$FormBody, [hashtable]$ExtraHeaders) {
    $sep = if ($Path.Contains('?')) { '&' } else { '?' }
    $uri = $BASE + $Path + $sep + 'access_token=' + $Token
    $h = @{}
    foreach ($k in $H.Keys) { $h[$k] = $H[$k] }
    if ($ExtraHeaders) { foreach ($k in $ExtraHeaders.Keys) { $h[$k] = $ExtraHeaders[$k] } }
    if ($Method -eq 'POST') {
        $h['Content-Type'] = 'application/x-www-form-urlencoded'
        return Invoke-WebRequest -Uri $uri -Method Post -Headers $h -Body ([Text.Encoding]::UTF8.GetBytes($FormBody)) -UseBasicParsing -TimeoutSec 20
    }
    return Invoke-WebRequest -Uri $uri -Method Get -Headers $h -UseBasicParsing -TimeoutSec 20
}

function Show([string]$label, $resp) {
    $j = $resp.Content | ConvertFrom-Json
    if ($Json) { Write-Output ("[" + $label + "] " + ($resp.Content -replace '\s+', ' ')) }
    return $j
}

# 1. 今日签到状态
try {
    $q = Invoke-App 'GET' '/api/v4/checkin/question' $null $null
} catch {
    Write-Output ('ERROR: 签到状态请求失败 ' + $_.Exception.Message)
    exit 1
}
$qj = $q.Content | ConvertFrom-Json
if ("$($qj.response)" -ne '100') {
    Write-Output ("ERROR: 签到状态异常 response={0} {1}（Token 可能已过期）" -f $qj.response, $qj.message)
    exit 1
}
$isChecked = [int]$qj.data.isChecked
$days = $qj.data.survey.days
Write-Output ("签到状态: isChecked={0} 连续天数={1} has_survey={2}" -f $isChecked, $days, $qj.data.has_survey)

if ($isChecked -eq 1) {
    Write-Output '今日已签到，跳过'
} else {
    $opt = $null
    if ($qj.data.survey -and $qj.data.survey.question -and $qj.data.survey.question.option) {
        $opt = $qj.data.survey.question.option[0].id
    }
    Write-Output ("签到题目选项: " + $opt)
    if (-not $opt) {
        Write-Output 'WARN: 未找到题目选项，跳过提交'
    } else {
        try {
            $a = Invoke-App 'POST' '/api/v4/checkin/answer' ('optionId=' + $opt) $null
            $aj = $a.Content | ConvertFrom-Json
            Write-Output ("签到提交: response={0} message={1} data={2}" -f $aj.response, $aj.message, ($aj.data | ConvertTo-Json -Compress))
            # 复查
            $q2 = (Invoke-App 'GET' '/api/v4/checkin/question' $null $null).Content | ConvertFrom-Json
            Write-Output ("签到复查: isChecked={0} 连续天数={1}" -f $q2.data.isChecked, $q2.data.survey.days)
        } catch {
            Write-Output ('ERROR: 签到提交失败 ' + $_.Exception.Message)
        }
    }
}

# 2. 当前网薪（/api/v4/users → data.profile.growthMoney）
try {
    $u = Invoke-App 'GET' '/api/v4/users' $null $null
    $uj = $u.Content | ConvertFrom-Json
    if ("$($uj.response)" -eq '100' -and $uj.data -and $uj.data.profile) {
        $p = $uj.data.profile
        Write-Output ("当前网薪: {0}（成长值 {1}，用户 {2} / {3}）" -f $p.growthMoney, $p.growthExp, $p.nick, $p.id)
        if ($Json) { Write-Output (($uj.data.profile | ConvertTo-Json -Compress -Depth 5)) }
    } else {
        Write-Output ("ERROR: 网薪查询异常 response={0} {1}" -f $uj.response, $uj.message)
    }
} catch {
    Write-Output ('ERROR: 网薪查询失败 ' + $_.Exception.Message)
}
