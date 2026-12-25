param(
    [string]$Cookie = '',
    [string]$CookieFile = '',
    [int]$LikeCount = 30,
    [int]$LikeGapSec = 4,
    [int]$CommentCount = 0,
    [int]$CommentGapSec = 65,
    [int]$LikeLimit = 30,
    [int]$CommentLimit = 30,
    [string]$CommentText = '',
    [switch]$DryRun
)
# 易班网薪脚本（电脑端 / Windows PowerShell 5.1）：易瞄瞄 H5 接口（ymm.yiban.cn/mm/*）
#
# 背景：请求特征已从页面 bundle 核对（build\ymm_bundle.js）：
#   - 所有 /mm/* 请求带请求头 platform: yiban_web，以及 axios 默认的 smdid 请求头。
#   - smdid = 数美设备 ID = window.smDeviceId = 'B' + .thumbcache cookie 的值（URL 解码后）。
#     缺这个头接口会返回 106 登录超时。
# 接口：
#   GET  /mm/security/getToken                    取 csrfToken
#   GET  /mm/index/index?offset=0&count=20        动态列表（含 id / isOwn / isUp）
#   POST /mm/index/thumb  {action:"up", postId}   点赞（间隔 >= 3 秒不会 204 限频）
#   POST /mm/index/comment {postId, comment, csrfToken}  评论（命中 110 需完成图像测试题，本脚本遇到就停）
#
# Cookie 从浏览器登录后导出（document.cookie），保存为 build\cookie_ymm.txt，
# 格式：Name=Value; Name=Value...
#   必需：yiban_user_token、PHPSESSID、.thumbcache_*（smdid 由它计算）、smidV2
# 用法：
#   powershell -ExecutionPolicy Bypass -File tools\yiban-wage.ps1 -CookieFile build\cookie_ymm.txt -LikeCount 30
#   powershell -ExecutionPolicy Bypass -File tools\yiban-wage.ps1 -Cookie "PHPSESSID=...; yiban_user_token=..." -LikeCount 10

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
. (Join-Path $PSScriptRoot 'yiban-state.ps1')

$UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.7977.130 Safari/537.36'
$BASE = 'https://ymm.yiban.cn'
$COOKIE_HOST = 'ymm.yiban.cn'

if ($Cookie -eq '' -and $CookieFile -ne '') {
    $Cookie = (Get-Content $CookieFile -Raw -Encoding UTF8).Trim()
}
if ($Cookie -eq '') {
    Write-Output 'ERROR: 缺少 Cookie（-Cookie 或 -CookieFile）'
    exit 1
}

# ---- 构造带 Cookie 的 WebRequestSession（用 CookieContainer 才能正确处理多个同名 Cookie 与服务端 Set-Cookie）----
$script:Session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$thumb = ''
foreach ($pair in ($Cookie -split ';\s*')) {
    $kv = $pair -split '=', 2
    if ($kv.Count -ne 2 -or $kv[0].Trim() -eq '') { continue }
    $name = $kv[0].Trim()
    $val = $kv[1].Trim()
    if ($name -like '.thumbcache_*') { $thumb = $val }
    try {
        $script:Session.Cookies.Add((New-Object System.Net.Cookie($name, $val, '/', $COOKIE_HOST)))
    } catch {
        # 个别 Cookie（如 Hm_lvt_* 含逗号）不合 .NET Cookie 规则，跳过不影响登录态
    }
}

# smdid：与页面 window.smDeviceId 一致 = 'B' + .thumbcache 值（URL 解码后）
$script:Smdid = ''
if ($thumb -ne '') {
    $script:Smdid = 'B' + [Uri]::UnescapeDataString($thumb)
}

function New-Headers([bool]$Write) {
    $h = @{
        'platform'   = 'yiban_web'
        'Accept'     = 'application/json, text/plain, */*'
        'User-Agent' = $UA
        'Referer'    = "$BASE/"
    }
    if ($script:Smdid -ne '') { $h['smdid'] = $script:Smdid }
    if ($Write) {
        $h['Origin'] = $BASE
        $h['Content-Type'] = 'application/json'
    }
    return $h
}

function Invoke-Ymm([string]$Method, [string]$Path, $BodyObj, [string]$Ticket = '') {
    $uri = $BASE + $Path
    $hdrs = New-Headers ($Method -eq 'POST')
    if ($Ticket -ne '') { $hdrs['ybticket'] = $Ticket }
    if ($Method -eq 'POST') {
        $json = $BodyObj | ConvertTo-Json -Compress -Depth 6
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        return Invoke-WebRequest -Uri $uri -Method Post -Headers $hdrs -WebSession $script:Session -Body $bytes -UseBasicParsing -TimeoutSec 20
    }
    return Invoke-WebRequest -Uri $uri -Method Get -Headers $hdrs -WebSession $script:Session -UseBasicParsing -TimeoutSec 20
}

# 图像测试题接口：收到 110 时调用 tools\image-test.local.ps1 里的 Resolve-YibanImageTest（若存在）
. (Join-Path $PSScriptRoot 'image-test-hook.ps1')

function Invoke-YmmWithCaptcha([string]$Action, [string]$Path, $BodyObj) {
    $json = $BodyObj | ConvertTo-Json -Compress -Depth 6
    $res = Get-Json (Invoke-Ymm 'POST' $Path $BodyObj)
    for ($try = 0; $try -lt 3; $try++) {
        $needSolve = ($res.code -eq '110') -or ("$($res.code)" -eq '201' -and ([string]$res.message -match '校验失败'))
        if (-not $needSolve) { break }
        $respForSolve = $res
        if ("$($res.code)" -eq '201') {
            # 201 验证失败也重新求解：把响应转成 110 形态交给处理器
            $respForSolve = [pscustomobject]@{ code = '110'; message = $res.message; data = [pscustomobject]@{ vendor = 'shumei'; mode = 'spatial_select' } }
        }
        $ticket = Resolve-YibanImageTestSafe -Action $Action -Path $Path -RequestBody $json -ResponseJson ($respForSolve | ConvertTo-Json -Compress -Depth 6)
        if (-not $ticket) { break }
        Write-Output ("  自定义图像测试题处理器返回凭据，带 ybticket 重发")
        $res = Get-Json (Invoke-Ymm 'POST' $Path $BodyObj $ticket)
    }
    return $res
}

function Get-Json($resp) {
    return ($resp.Content | ConvertFrom-Json)
}

Write-Output ("== 易班网薪脚本 点赞 {0} 条，间隔 {1} 秒（{2}）" -f $LikeCount, $LikeGapSec, $(if ($DryRun) { 'DryRun' } else { '真实执行' }))
if ($script:Smdid -eq '') {
    Write-Output 'WARN: Cookie 中没有 .thumbcache_*，无法计算 smdid 请求头，接口可能返回 106'
}

# 0. 先访问一次首页，让服务端下发 https_waf_cookie（否则部分请求返回 106）
try {
    Invoke-WebRequest -Uri "$BASE/" -Headers @{ 'User-Agent' = $UA } -WebSession $script:Session -UseBasicParsing -TimeoutSec 20 | Out-Null
} catch { }

# 1. 取 csrfToken（同时可校验登录态）
try {
    $r = Get-Json (Invoke-Ymm 'GET' '/mm/security/getToken' $null)
} catch {
    Write-Output ("ERROR: 请求失败 " + $_.Exception.Message)
    exit 1
}
$csrf = ''
if ($r.status -and $r.data) { $csrf = $r.data.csrfToken }
Write-Output ("登录态检查: status={0} code={1}" -f $r.status, $r.code)
if ($r.code -ne '200') {
    Write-Output ("ERROR: 取 csrfToken 失败 code={0} {1}（Cookie 可能已过期，需重新登录导出）" -f $r.code, $r.message)
    exit 1
}

# 2. 拉动态列表（分页，挑未点赞、非本人的动态）
#    并行启动时偶发首屏返回空列表（登录态/风控 Cookie 尚未就绪），这里最多重试 3 次。
$likeDone = [int](Get-YibanState).like
$likeRemain = Get-YibanRemaining 'like' $LikeLimit
$likeTarget = [Math]::Min($LikeCount, $likeRemain)
$commentDone = [int](Get-YibanState).comment
$commentRemain = Get-YibanRemaining 'comment' $CommentLimit
$commentTarget = [Math]::Min($CommentCount, $commentRemain)
$need = $likeTarget + $commentTarget + 10

$ids = @()
$feedAttempts = 0
$needFeed = ($likeTarget + $commentTarget) -gt 0
while ($true) {
    $feedAttempts++
    $offset = '0'
    $pageList = @()
    for ($page = 0; $page -lt 20; $page++) {
        try {
            $path = '/mm/index/index?offset=' + $offset + '&count=20'
            $listResp = Get-Json (Invoke-Ymm 'GET' $path $null)
        } catch {
            Write-Output ("ERROR: 列表请求失败 " + $_.Exception.Message)
            if ($pageList.Count -eq 0) { exit 1 }
            break
        }
        if (-not $listResp.status -or $listResp.code -ne '200') {
            Write-Output ("ERROR: 列表接口失败 code={0} {1}（Cookie 可能已过期，需重新登录导出）" -f $listResp.code, $listResp.message)
            if ($pageList.Count -eq 0) { exit 1 }
            break
        }
        if (-not $listResp.data -or -not $listResp.data.list) { break }
        foreach ($item in $listResp.data.list) {
            if ($item.isOwn -eq $true) { continue }
            if ($item.isUp -eq $true) { continue }
            if ($item.id -and ($pageList -notcontains $item.id)) { $pageList += $item.id }
        }
        if ($pageList.Count -ge $need) { break }
        if (-not $listResp.data.hasNext) { break }
        $next = [string]$listResp.data.offset
        if ($next -eq '' -or $next -eq $offset) { break }
        $offset = $next
        Start-Sleep -Milliseconds 300
    }
    if ($pageList.Count -gt 0 -or -not $needFeed -or $feedAttempts -ge 3) {
        $ids = $pageList
        break
    }
    Write-Output ("  列表为空，2 秒后重试（第 {0} 次）" -f $feedAttempts)
    Start-Sleep -Seconds 2
    try { Invoke-WebRequest -Uri "$BASE/" -Headers @{ 'User-Agent' = $UA } -WebSession $script:Session -UseBasicParsing -TimeoutSec 20 | Out-Null } catch { }
}
Write-Output ("可点赞动态: {0} 条" -f $ids.Count)

Write-Output ("今日配额: 点赞 {0}/{1}（本次 {2}），评论 {3}/{4}（本次 {5}）" -f $likeDone, $LikeLimit, $likeTarget, $commentDone, $CommentLimit, $commentTarget)

if ($DryRun) {
    Write-Output ('DryRun: 将点赞 ' + [Math]::Min($likeTarget, $ids.Count) + ' 条；评论 ' + [Math]::Min($commentTarget, $ids.Count) + ' 条')
    exit 0
}

if ($LikeCount -gt 0 -and $likeTarget -le 0) {
    Write-Output ("今日点赞已达上限（{0} 条），跳过" -f $LikeLimit)
}

# 3. 点赞（服务端提示「请等待3秒后重试」，间隔取 >= 3 秒；命中 204 等待后重试一次）
$done = 0
$failed = 0
foreach ($id in $ids) {
    if ($done -ge $likeTarget) { break }
    if ($done -gt 0) { Start-Sleep -Seconds $LikeGapSec }
    try {
        $body = @{ action = 'up'; postId = $id }
        $res = Invoke-YmmWithCaptcha 'like' '/mm/index/thumb' $body
        if ($res.code -eq '204') {
            Write-Output ("  {0} 限频，等待 3 秒后重试" -f $id)
            Start-Sleep -Seconds 3
            $res = Get-Json (Invoke-Ymm 'POST' '/mm/index/thumb' $body)
        }
        if ($res.code -eq '200') {
            $done++
            $null = Add-YibanCount 'like' 1
            Write-Output ("  点赞成功 {0} ({1})" -f $id, $done)
        } elseif ($res.code -eq '4010025') {
            Write-Output ("  {0} 已点赞过，跳过" -f $id)
        } elseif ($res.code -eq '110') {
            Write-Output ("  {0} 命中图像测试题（110），停止点赞" -f $id)
            break
        } else {
            $failed++
            Write-Output ("  {0} 失败 code={1} {2}" -f $id, $res.code, $res.message)
        }
    } catch {
        $failed++
        Write-Output ("  {0} 异常 {1}" -f $id, $_.Exception.Message)
    }
}
Write-Output ("点赞完成: 成功 {0} / 失败 {1}" -f $done, $failed)

# 4. 评论（可选：-CommentCount N；每条都命中 110 是常态，命中就停）
$commentPool = @(
    '很有共鸣，感谢分享',
    '写得真好，学习了',
    '深有同感，谢谢分享',
    '内容不错，点赞支持',
    '说得很实在，受用了',
    '看完很有收获，感谢分享',
    '总结得很到位，收藏了',
    '同感，最近也在想这个',
    '这个角度很有意思',
    '记录生活的方式很赞',
    '谢谢分享，学到不少',
    '慢慢来，比较快，共勉',
    '说得太对了，支持一下',
    '看完心情都变好了',
    '生活需要这样的小确幸',
    '保持热爱，奔赴山海',
    '认真生活的人最可爱',
    '这段写得很真诚',
    '留个脚印，下次再来看',
    '愿你每天都有好心情',
    '不错的分享，继续加油',
    '刚好需要，谢谢整理',
    '细节很用心，赞一个',
    '看完默默点了个赞',
    '真实又温暖，很喜欢',
    '有被治愈到，谢谢',
    '期待更多这样的内容',
    '字里行间都是热爱',
    '收藏起来慢慢看',
    '简单但很有力量'
)
if ($commentTarget -le 0 -and $CommentCount -gt 0) {
    Write-Output ("今日评论已达上限（{0} 条），跳过" -f $CommentLimit)
}
if ($commentTarget -gt 0) {
    Write-Output ("== 评论 {0} 条（间隔 {1} 秒）" -f $commentTarget, $CommentGapSec)
    $cDone = 0
    $attempts = 0
    foreach ($id in $ids) {
        if ($cDone -ge $commentTarget) { break }
        if ($attempts -gt 0) { Start-Sleep -Seconds $CommentGapSec }
        $attempts++
        try {
            $text = $CommentText
            if ($text -eq '') {
                # 尽量不与上一条重复
                for ($pick = 0; $pick -lt 4; $pick++) {
                    $cand = $commentPool[(Get-Random -Minimum 0 -Maximum $commentPool.Count)]
                    if ($cand -ne $script:LastCommentText) { break }
                }
                $text = $cand
                $script:LastCommentText = $cand
            }
            $body = @{ postId = $id; comment = $text; csrfToken = $csrf }
            $res = Invoke-YmmWithCaptcha 'comment' '/mm/index/comment' $body
            $waits = 0
            while ($res.code -eq '204' -and $waits -lt 3) {
                $waits++
                Write-Output ("  评论限频（204），等待 60 秒后重试（第 {0} 次）" -f $waits)
                Start-Sleep -Seconds 60
                $res = Invoke-YmmWithCaptcha 'comment' '/mm/index/comment' $body
            }
            if ($res.code -eq '200') {
                $cDone++
                $null = Add-YibanCount 'comment' 1
                Write-Output ("  评论成功 {0} ({1})" -f $id, $cDone)
            } elseif ($res.code -eq '110') {
                Write-Output ("  命中图像测试题（110），按规则停止：{0}" -f $res.message)
                break
            } else {
                Write-Output ("  评论失败 code={0} {1}" -f $res.code, $res.message)
                if ($res.code -eq '106') { break }
                if ("$($res.code)" -eq '201') { break }
            }
        } catch {
            Write-Output ("  评论异常 {0}" -f $_.Exception.Message)
        }
    }
    Write-Output ("评论完成: 成功 {0}" -f $cDone)
}
Write-Output ("今日累计: 点赞 {0} 评论 {1} 发帖 {2} 签到 {3}" -f ([int](Get-YibanState).like), ([int](Get-YibanState).comment), ([int](Get-YibanState).post), ([int](Get-YibanState).signin))
