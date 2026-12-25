param(
    [string]$WebCookieFile = '',
    [string]$YmmCookieFile = '',
    [int]$LikeCount = 30,
    [int]$LikeGapSec = 4,
    [int]$CommentCount = 0,
    [int]$CommentGapSec = 65,
    [int]$PostCount = 0,
    [int]$PostGapSec = 65,
    [switch]$DryRun
)
# 易班电脑端每日脚本：所有任务并行执行（签到 / 点赞 / 评论 / 当前网薪 / 发帖）
#
# 需要两个 Cookie 文件（都来自浏览器登录 www.yiban.cn 后的 document.cookie）：
#   - build\cookie_web.txt   www.yiban.cn 会话（yiban_user_token 等）→ 签到
#   - build\cookie_ymm.txt   易瞄瞄 ymm.yiban.cn 会话（含 .thumbcache_*、PHPSESSID、yiban_user_token）→ 点赞/评论/发帖
# 各任务由独立子进程并行执行，输出直接写入当前控制台（GUI 中实时可见），完成后汇总退出码。
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File tools\yiban-daily.ps1 -DryRun
#   powershell -ExecutionPolicy Bypass -File tools\yiban-daily.ps1 -LikeCount 30 -CommentCount 30 -PostCount 20

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$here = Split-Path -Parent $MyInvocation.MyCommand.Path

if ($WebCookieFile -eq '') { $WebCookieFile = Join-Path $here '../build/cookie_web.txt' }
if ($YmmCookieFile -eq '') { $YmmCookieFile = Join-Path $here '../build/cookie_ymm.txt' }

$procs = New-Object System.Collections.ArrayList

function Start-Stage([string]$Title, [string]$ScriptPath, [string[]]$ScriptArgs) {
    if (-not (Test-Path $ScriptPath)) {
        Write-Output ("跳过：" + $Title + "（缺少脚本 " + $ScriptPath + "）")
        return
    }
    $isWin = ($env:OS -eq 'Windows_NT')
    $argList = @('-NoProfile')
    if ($isWin) { $argList += @('-ExecutionPolicy', 'Bypass') }
    $argList += @('-File', $ScriptPath) + $ScriptArgs
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $hostExe = $null
    try { $hostExe = (Get-Process -Id $PID).Path } catch { }
    if (-not $hostExe) { $hostExe = if ($isWin) { 'powershell.exe' } else { 'pwsh' } }
    $psi.FileName = $hostExe
    if ($isWin) {
        $psi.Arguments = ($argList | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    } else {
        foreach ($a in $argList) { $psi.ArgumentList.Add([string]$a) }
    }
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    try {
        $p = [System.Diagnostics.Process]::Start($psi)
        $outTask = $p.StandardOutput.ReadLineAsync()
        $errTask = $p.StandardError.ReadLineAsync()
        [void]$procs.Add(@{ title = $Title; proc = $p; outTask = $outTask; errTask = $errTask })
        Write-Output ("启动任务: " + $Title)
    } catch {
        Write-Output ("启动失败: " + $Title + " - " + $_.Exception.Message)
    }
}

Write-Output ('########## 并行执行今日任务 ' + (Get-Date -Format 'HH:mm:ss') + ' ##########')

# 1. 每日签到（网页端）
if (Test-Path $WebCookieFile) {
    Start-Stage '每日签到' (Join-Path $here 'yiban-checkin.ps1') @('-CookieFile', $WebCookieFile)
} else {
    Write-Output ("跳过：每日签到（缺少 " + $WebCookieFile + "）")
}

# 2. 点赞（独立进程）
if (Test-Path $YmmCookieFile) {
    if ($LikeCount -gt 0) {
        $a = @('-CookieFile', $YmmCookieFile, '-LikeCount', [string]$LikeCount, '-LikeGapSec', [string]$LikeGapSec, '-CommentCount', '0')
        if ($DryRun) { $a += '-DryRun' }
        Start-Stage '点赞' (Join-Path $here 'yiban-wage.ps1') $a
    }

    # 3. 评论（独立进程，与点赞 / 发帖 / 签到同时进行）
    if ($CommentCount -gt 0) {
        $b = @('-CookieFile', $YmmCookieFile, '-LikeCount', '0', '-CommentCount', [string]$CommentCount, '-CommentGapSec', [string]$CommentGapSec)
        if ($DryRun) { $b += '-DryRun' }
        Start-Stage '评论' (Join-Path $here 'yiban-wage.ps1') $b
    }

    # 4. 发帖（独立进程）
    if ($PostCount -gt 0) {
        $c = @('-CookieFile', $YmmCookieFile, '-Count', [string]$PostCount, '-GapSec', [string]$PostGapSec)
        if ($DryRun) { $c += '-DryRun' }
        Start-Stage '发帖' (Join-Path $here 'yiban-post.ps1') $c
    }
} else {
    Write-Output ("跳过：点赞/评论/发帖（缺少 " + $YmmCookieFile + "）")
}

# 5. App 接口：签到状态 + 当前网薪
$tokenFile = Join-Path $here '../build/token_web.txt'
if (Test-Path $tokenFile) {
    Start-Stage '当前网薪' (Join-Path $here 'yiban-app.ps1') @('-TokenFile', $tokenFile)
} else {
    Write-Output ("跳过：当前网薪（缺少 " + $tokenFile + "）")
}

# 实时转发所有子任务输出，直到全部完成
function Read-StageLine($x, [string]$stream) {
    $key = if ($stream -eq 'out') { 'outTask' } else { 'errTask' }
    $task = $x[$key]
    if ($null -eq $task) { return }
    if (-not $task.IsCompleted) { return }
    $line = $null
    try { $line = $task.Result } catch { }
    if ($null -ne $line) {
        if ($stream -eq 'err') { Write-Output ('[' + $x.title + ' stderr] ' + $line) }
        else { Write-Output ('[' + $x.title + '] ' + $line) }
    }
    $exited = $false
    try { $exited = $x.proc.HasExited } catch { $exited = $true }
    if ($exited -and $null -eq $line) {
        $x[$key] = $null
        return
    }
    if (-not $exited -or $null -ne $line) {
        try {
            if ($stream -eq 'out') { $x[$key] = $x.proc.StandardOutput.ReadLineAsync() }
            else { $x[$key] = $x.proc.StandardError.ReadLineAsync() }
        } catch { $x[$key] = $null }
    }
}

$allDone = $false
while (-not $allDone) {
    foreach ($x in $procs) {
        Read-StageLine $x 'out'
        Read-StageLine $x 'err'
    }
    $allDone = $true
    foreach ($x in $procs) {
        $exited = $false
        try { $exited = $x.proc.HasExited } catch { $exited = $true }
        if (-not $exited) { $allDone = $false; break }
    }
    if (-not $allDone) { Start-Sleep -Milliseconds 100 }
}
# 退出后把剩余输出读完
foreach ($x in $procs) {
    for ($guard = 0; $guard -lt 200; $guard++) {
        $pending = $false
        if ($x.outTask -or $x.errTask) {
            foreach ($k in @('out', 'err')) {
                $task = if ($k -eq 'out') { $x.outTask } else { $x.errTask }
                if ($task -and $task.IsCompleted) { Read-StageLine $x $k } else { $pending = $true }
            }
        }
        if (-not $pending) { break }
        Start-Sleep -Milliseconds 50
    }
}
Write-Output ('########## 今日任务全部完成 ' + (Get-Date -Format 'HH:mm:ss') + ' ##########')
foreach ($x in $procs) {
    $code = -1
    try { $code = $x.proc.ExitCode } catch { }
    Write-Output ("" + $x.title + " 退出码: " + $code)
    try { $x.proc.Dispose() } catch { }
}
