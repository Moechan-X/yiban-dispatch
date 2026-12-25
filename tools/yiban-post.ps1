param(
    [string]$CookieFile = '',
    [string]$Content = '',
    [int]$Count = 1,
    [int]$GapSec = 65,
    [int]$PostLimit = 20,
    [string]$ContentSource = 'hitokoto',
    [string]$ContentFile = '',
    [switch]$DryRun
)
# 易班电脑端发帖脚本：易瞄瞄原生发帖接口（ymm.yiban.cn/mm/index/add）
#
# 关键点（2026-12-21 实测）：
#   - 网页版发帖接口 /mm/index/addPost 会返回 503 学校未授权；但 App 原生发帖路径
#     POST https://ymm.yiban.cn/mm/index/add 可以用网页登录会话（Cookie + smdid）调用！
#   - 请求必须是 form 表单（application/x-www-form-urlencoded），字段 content / hashtags / images；
#     同时带上 App 特征头：User-Agent(android yiban_android/5.2.4)、platform: android、clientType: 1、appVersion: 5.2.4。
#     （用 platform: yiban_web 或 JSON body 会返回 110 / 203 版本太低）
#   - 成功返回 {"status":true,"code":"200"}，帖子出现在 /mm/user/postListForWeb（platform=5，易瞄瞄原生帖）。
#   - 间隔 < 60 秒返回 204 频率过快；连续发帖过多可能触发 110 图像测试题，命中后本脚本停止。
#
# Cookie：build\cookie_ymm.txt（ymm.yiban.cn 网页会话，含 .thumbcache_* 用于计算 smdid）
# 用法：
#   powershell -ExecutionPolicy Bypass -File tools\yiban-post.ps1 -CookieFile build\cookie_ymm.txt -Count 1
#   powershell -ExecutionPolicy Bypass -File tools\yiban-post.ps1 -CookieFile build\cookie_ymm.txt -Content "今天也要加油"

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
. (Join-Path $PSScriptRoot 'yiban-state.ps1')

$uaWeb = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.7977.130 Safari/537.36'
$uaApp = 'Mozilla/5.0 (Linux; Android 14; 22081281AC; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/130.0.6723.86 Mobile Safari/537.36 yiban_android/5.2.4;webank/h5face;webank/2.0'
$BASE = 'https://ymm.yiban.cn'
$COOKIE_HOST = 'ymm.yiban.cn'

if ($CookieFile -eq '') { $CookieFile = Join-Path $PSScriptRoot '../build/cookie_ymm.txt' }
if (-not (Test-Path $CookieFile)) {
    Write-Output ("ERROR: 缺少 Cookie 文件 " + $CookieFile)
    exit 1
}
$Cookie = (Get-Content $CookieFile -Raw -Encoding UTF8).Trim()

$script:Session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$thumb = ''
foreach ($pair in ($Cookie -split ';\s*')) {
    $kv = $pair -split '=', 2
    if ($kv.Count -ne 2 -or $kv[0].Trim() -eq '') { continue }
    $name = $kv[0].Trim(); $val = $kv[1].Trim()
    if ($name -like '.thumbcache_*') { $thumb = $val }
    try { $script:Session.Cookies.Add((New-Object System.Net.Cookie($name, $val, '/', $COOKIE_HOST))) } catch { }
}
$script:Smdid = ''
if ($thumb -ne '') { $script:Smdid = 'B' + [Uri]::UnescapeDataString($thumb) }

# 访问一次首页拿 https_waf_cookie
try {
    Invoke-WebRequest -Uri "$BASE/" -Headers @{ 'User-Agent' = $uaWeb } -WebSession $script:Session -UseBasicParsing -TimeoutSec 20 | Out-Null
} catch { }

function New-AppHeaders([bool]$Write) {
    $h = @{
        'platform'   = 'android'
        'Accept'     = 'application/json, text/plain, */*'
        'User-Agent' = $uaApp
        'clientType' = '1'
        'appVersion' = '5.2.4'
        'Referer'    = "$BASE/"
    }
    if ($script:Smdid -ne '') { $h['smdid'] = $script:Smdid }
    if ($Write) {
        $h['Origin'] = $BASE
        $h['Content-Type'] = 'application/x-www-form-urlencoded'
    }
    return $h
}

# 内容池（未指定 -Content 且外部来源不可用时回退使用）
$pool = @(
    '今天也要好好生活，记录一下此刻的心情。',
    '学习了一下午，虽然有点累，但收获满满，继续加油。',
    '天气不错，出去走了走，整个人都轻松了不少。',
    '分享一句喜欢的话：慢慢来，比较快。',
    '新的一天，从完成计划开始，愿大家都有好心情。'
)

# 从外部获取一条发帖内容
#   -ContentSource hitokoto : 一言（https://hitokoto.cn）随机一句
#   -ContentSource jinrishici: 今日诗词（https://www.jinrishici.com）随机一句
#   -ContentSource pool     : 使用内置内容池
#   -ContentFile <文件>      : 从文本文件逐行读取（每行一条，优先于 -ContentSource）
$script:HitokotoFallback = 0
function Get-ExternalPostText([int]$Index) {
    if ($Content -ne '') { return $Content }
    if (-not [string]::IsNullOrWhiteSpace($ContentFile)) {
        if (Test-Path -LiteralPath $ContentFile) {
            $lines = @(Get-Content -LiteralPath $ContentFile -Encoding UTF8 | Where-Object { $_.Trim() -ne '' })
            if ($lines.Count -gt 0) { return $lines[$Index % $lines.Count].Trim() }
        }
    }
    if ($ContentSource -eq 'hitokoto') {
        try {
            $r = Invoke-WebRequest -Uri 'https://v1.hitokoto.cn/?encode=json&max_length=50' -UseBasicParsing -TimeoutSec 12
            $j = $r.Content | ConvertFrom-Json
            if ($j.hitokoto -and ([string]$j.hitokoto).Trim() -ne '') {
                $t = ([string]$j.hitokoto).Trim()
                if ($j.from) { $t = $t + ' —— ' + [string]$j.from }
                return $t
            }
        } catch {
            if ($script:HitokotoFallback -lt 1) {
                $script:HitokotoFallback = 1
                Write-Output ('  WARN: 一言接口获取失败，改用内置内容池: ' + $_.Exception.Message)
            }
        }
    } elseif ($ContentSource -eq 'jinrishici') {
        try {
            $r = Invoke-WebRequest -Uri 'https://v1.jinrishici.com/all.txt' -UseBasicParsing -TimeoutSec 12
            $t = ([string]$r.Content).Trim()
            if ($t -ne '') { return ('今日诗词：' + $t) }
        } catch {
            if ($script:HitokotoFallback -lt 1) {
                $script:HitokotoFallback = 1
                Write-Output ('  WARN: 今日诗词接口获取失败，改用内置内容池: ' + $_.Exception.Message)
            }
        }
    }
    return $pool[$Index % $pool.Count]
}

Write-Output ("== 易班易瞄瞄发帖 共 {0} 条，间隔 {1} 秒（{2}）" -f $Count, $GapSec, $(if ($DryRun) { 'DryRun' } else { '真实执行' }))
if ($Content -eq '' -and $ContentFile -eq '') { Write-Output ("发帖内容来源: " + $ContentSource) }
elseif ($ContentFile -ne '') { Write-Output ("发帖内容来源: 文件 " + $ContentFile) }
if ($script:Smdid -eq '') { Write-Output 'WARN: Cookie 中没有 .thumbcache_*，无法计算 smdid 请求头' }

# 每日配额：只补剩余额度
$postDone = [int](Get-YibanState).post
$postRemain = Get-YibanRemaining 'post' $PostLimit
$target = [Math]::Min($Count, $postRemain)
Write-Output ("今日配额: 发帖 {0}/{1}（本次 {2}）" -f $postDone, $PostLimit, $target)
if ($target -le 0) {
    Write-Output ("今日发帖已达上限（{0} 条），跳过" -f $PostLimit)
    exit 0
}

if ($DryRun) {
    $preview = Get-ExternalPostText 0
    Write-Output ('DryRun: 将发布 ' + $target + ' 条，首条内容：' + $preview)
    exit 0
}

$done = 0
$failed = 0
# 图像测试题接口：收到 110 时调用 tools\image-test.local.ps1 里的 Resolve-YibanImageTest（若存在）
. (Join-Path $PSScriptRoot 'image-test-hook.ps1')
for ($i = 0; $i -lt $target; $i++) {
    if ($i -gt 0) { Start-Sleep -Seconds $GapSec }
    $text = Get-ExternalPostText $i
    $form = 'content=' + [Uri]::EscapeDataString($text) + '&hashtags=&images='
    try {
        $r = Invoke-WebRequest -Uri "$BASE/mm/index/add" -Method Post -Headers (New-AppHeaders $true) -WebSession $script:Session -Body ([Text.Encoding]::UTF8.GetBytes($form)) -UseBasicParsing -TimeoutSec 20
        $j = $r.Content | ConvertFrom-Json
        for ($try = 0; $try -lt 3; $try++) {
            $needSolve = ("$($j.code)" -eq '110') -or ("$($j.code)" -eq '201' -and ([string]$j.message -match '校验失败'))
            if (-not $needSolve) { break }
            $respForSolve = $r.Content -replace '\s+', ' '
            if ("$($j.code)" -eq '201') { $respForSolve = '{"code":"110","data":{"vendor":"shumei","mode":"spatial_select"}}' }
            $ticket = Resolve-YibanImageTestSafe -Action 'post' -Path '/mm/index/add' -RequestBody $form -ResponseJson $respForSolve
            if (-not $ticket) { break }
            Write-Output ("  自定义图像测试题处理器返回凭据，带 ybticket 重发")
            $h2 = New-AppHeaders $true
            $h2['ybticket'] = $ticket
            $r = Invoke-WebRequest -Uri "$BASE/mm/index/add" -Method Post -Headers $h2 -WebSession $script:Session -Body ([Text.Encoding]::UTF8.GetBytes($form)) -UseBasicParsing -TimeoutSec 20
            $j = $r.Content | ConvertFrom-Json
        }
        if ("$($j.code)" -eq '200' -and $j.status -eq $true) {
            $done++
            $null = Add-YibanCount 'post' 1
            Write-Output ("  发帖成功 ({0}/{1})：{2}" -f $done, $target, $text.Substring(0, [Math]::Min(24, $text.Length)))
        } elseif ("$($j.code)" -eq '204') {
            Write-Output ("  频率过快（204），等待 60 秒后重试")
            Start-Sleep -Seconds 60
            $i--
            $failed++
            if ($failed -gt 3) { break }
        } elseif ("$($j.code)" -eq '110' -or "$($j.code)" -eq '201') {
            Write-Output ("  命中图像测试题（{0}）：{1}，停止发帖" -f $j.code, $j.message)
            break
        } else {
            $failed++
            Write-Output ("  发帖失败 code={0} {1}" -f $j.code, $j.message)
            if ("$($j.code)" -eq '106') { break }
        }
    } catch {
        $failed++
        Write-Output ("  发帖异常 " + $_.Exception.Message)
    }
}
Write-Output ("发帖完成: 成功 {0} / 失败 {1}" -f $done, $failed)
