param(
    [string]$Cookie = '',
    [string]$CookieFile = '',
    [int]$SigninLimit = 1,
    [switch]$StatusOnly
)
# 易班网页端签到脚本（Windows PowerShell 5.1，电脑端运行）
#
# 接口（来自 www.yiban.cn 页面 JS，yiban.js 的 yiban.url.signin / yiban.url.answer）：
#   POST /ajax/checkin/checkin   开始签到；返回 data.has_survey=1 时带签到问卷 HTML（data.survey）
#   POST /ajax/checkin/answer    提交问卷 {optionid:[...], input:""}（form 形式：optionid[]=...&input=）
#   返回 code 200 成功；444 频繁（一分钟后再试）；110 未登录
#
# Cookie：www.yiban.cn 网页登录会话（浏览器 document.cookie，含 yiban_user_token），保存到 build\cookie_web.txt
# 用法：
#   powershell -ExecutionPolicy Bypass -File tools\yiban-checkin.ps1 -CookieFile build\cookie_web.txt
#   powershell -ExecutionPolicy Bypass -File tools\yiban-checkin.ps1 -CookieFile build\cookie_web.txt -StatusOnly

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
. (Join-Path $PSScriptRoot 'yiban-state.ps1')

$UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.7977.130 Safari/537.36'
$BASE = 'https://www.yiban.cn'
$COOKIE_HOST = 'www.yiban.cn'

if ($Cookie -eq '' -and $CookieFile -ne '') {
    $Cookie = (Get-Content $CookieFile -Raw -Encoding UTF8).Trim()
}
if ($Cookie -eq '') {
    Write-Output 'ERROR: 缺少 Cookie（-Cookie 或 -CookieFile）'
    exit 1
}

$script:Session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
foreach ($pair in ($Cookie -split ';\s*')) {
    $kv = $pair -split '=', 2
    if ($kv.Count -ne 2 -or $kv[0].Trim() -eq '') { continue }
    try {
        $script:Session.Cookies.Add((New-Object System.Net.Cookie($kv[0].Trim(), $kv[1].Trim(), '/', $COOKIE_HOST)))
    } catch { }
}

function Get-Headers([bool]$Write) {
    $h = @{
        'User-Agent'       = $UA
        'X-Requested-With' = 'XMLHttpRequest'
        'Referer'          = "$BASE/"
        'Accept'           = 'application/json, text/plain, */*'
    }
    if ($Write) {
        $h['Origin'] = $BASE
        $h['Content-Type'] = 'application/x-www-form-urlencoded; charset=UTF-8'
    }
    return $h
}

function Invoke-Web([string]$Method, [string]$Path, [string]$FormBody) {
    $uri = $BASE + $Path
    $hdrs = Get-Headers ($Method -eq 'POST')
    if ($Method -eq 'POST') {
        return Invoke-WebRequest -Uri $uri -Method Post -Headers $hdrs -WebSession $script:Session -Body ([Text.Encoding]::UTF8.GetBytes($FormBody)) -UseBasicParsing -TimeoutSec 20
    }
    return Invoke-WebRequest -Uri $uri -Method Get -Headers $hdrs -WebSession $script:Session -UseBasicParsing -TimeoutSec 20
}

Write-Output '== 易班网页端签到'

# 0. 登录态检查
try {
    $lg = (Invoke-Web 'GET' '/ajax/my/getLogin' '').Content | ConvertFrom-Json
} catch {
    Write-Output ('ERROR: 登录态检查失败 ' + $_.Exception.Message)
    exit 1
}
if (-not $lg.data -or $lg.data.isLogin -ne $true) {
    Write-Output ('ERROR: 未登录或 Cookie 已过期（' + $lg.message + '），请重新登录网页后导出 Cookie')
    exit 1
}
Write-Output ("登录态: " + $lg.data.user.nick + " (id=" + $lg.data.user.id + ")")

if ($StatusOnly) { exit 0 }

# 每日配额：签到每天 1 次
$signDone = [int](Get-YibanState).signin
if ($signDone -ge $SigninLimit) {
    Write-Output ("今日已签到（本地记录 {0}/{1}），跳过" -f $signDone, $SigninLimit)
    exit 0
}

# 1. 发起签到
try {
    $ci = (Invoke-Web 'POST' '/ajax/checkin/checkin' '').Content | ConvertFrom-Json
} catch {
    Write-Output ('ERROR: 签到请求失败 ' + $_.Exception.Message)
    exit 1
}
Write-Output ("签到返回: code={0} message={1}" -f $ci.code, $ci.message)
if ("$($ci.code)" -eq '444') {
    Write-Output '被限频（一分钟内重复提交），稍后再试'
    exit 2
}
if ("$($ci.code)" -eq '202' -and ([string]$ci.message -match '已签到')) {
    Write-Output '今日已签到，跳过'
    $null = Add-YibanCount 'signin' 1
    exit 0
}
if ("$($ci.code)" -ne '200') {
    if ("$($ci.code)" -eq '110') { Write-Output '未登录/登录过期' }
    exit 3
}

$surveyHtml = $ci.data.survey
$hasSurvey = $ci.data.has_survey

if (-not $hasSurvey -or -not $surveyHtml) {
    Write-Output '签到成功（无问卷）'
    $null = Add-YibanCount 'signin' 1
    exit 0
}

# 2. 解析问卷 HTML 中的选项 data-value
$vals = @()
foreach ($m in [regex]::Matches([string]$surveyHtml, 'data-value="(\d+)"')) {
    if ($vals -notcontains $m.Groups[1].Value) { $vals += $m.Groups[1].Value }
}
Write-Output ("签到问卷选项: " + ($vals -join ', '))

# 先提交解析出的第一个选项；若服务端回 202「请选择选项」（实测该问卷需空选项提交），再以空 optionid 重试一次
$bodies = @()
if ($vals.Count -gt 0) { $bodies += ('optionid%5B%5D=' + $vals[0] + '&input=') }
$bodies += 'optionid%5B%5D=&input='

$ans = $null
foreach ($form in $bodies) {
    try {
        $ans = (Invoke-Web 'POST' '/ajax/checkin/answer' $form).Content | ConvertFrom-Json
    } catch {
        Write-Output ('ERROR: 提交签到答案失败 ' + $_.Exception.Message)
        exit 1
    }
    Write-Output ("签到答案返回: code={0} message={1}" -f $ans.code, $ans.message)
    if ("$($ans.code)" -eq '200') { break }
    if ("$($ans.code)" -eq '444') { break }
    if (-not ([string]$ans.message -match '请选择选项')) { break }
}
if ($ans -and "$($ans.code)" -eq '200') {
    $sub = $ans.data.subMessage
    if (-not $sub) { $sub = $ans.data.message }
    $null = Add-YibanCount 'signin' 1
    Write-Output ("签到成功" + $(if ($sub) { "：$sub" } else { '' }))
} else {
    if ($ans -and "$($ans.code)" -eq '444') {
        Write-Output '被限频（一分钟内重复提交），稍后再试'
        exit 2
    }
    exit 4
}
