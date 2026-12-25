$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
$root = Split-Path -Parent $PSScriptRoot

$webCookie = (Get-Content (Join-Path $root 'build/cookie_web.txt') -Raw -Encoding UTF8).Trim()
$ymmCookie = (Get-Content (Join-Path $root 'build/cookie_ymm.txt') -Raw -Encoding UTF8).Trim()
$tok = (Get-Content (Join-Path $root 'build/token_web.txt') -Raw -Encoding UTF8).Trim()
$UAweb = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.7997.130 Safari/537.36'
$UAapp = 'Mozilla/5.0 (Linux; Android 14; 22081281AC; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/130.0.6723.86 Mobile Safari/537.36 yiban_android/5.2.4;webank/h5face;webank/2.0'

function New-Session([string]$cookie, [string]$hostName) {
    $s = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    foreach ($pair in ($cookie -split ';\s*')) {
        $kv = $pair -split '=', 2
        if ($kv.Count -ne 2 -or $kv[0].Trim() -eq '') { continue }
        try { $s.Cookies.Add((New-Object System.Net.Cookie($kv[0].Trim(), $kv[1].Trim(), '/', $hostName))) } catch { }
    }
    return $s
}
function Get-Thumb([string]$cookie) {
    foreach ($pair in ($cookie -split ';\s*')) {
        $kv = $pair -split '=', 2
        if ($kv.Count -eq 2 -and $kv[0].Trim() -like '.thumbcache_*') { return ('B' + [Uri]::UnescapeDataString($kv[1].Trim())) }
    }
    return ''
}

function P([string]$label, [string]$proxy) {
    # ---- 1. www getLogin：拿 data.user.token ----
    $tok2 = ''
    try {
        $sp = @{ Uri = 'https://www.yiban.cn/ajax/my/getLogin'; TimeoutSec = 20; UseBasicParsing = $true; WebSession = (New-Session $webCookie 'www.yiban.cn'); Headers = @{ 'User-Agent' = $UAweb; 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = 'https://www.yiban.cn/' } }
        if ($proxy) { $sp['Proxy'] = $proxy }
        $r = Invoke-WebRequest @sp
        $j = $r.Content | ConvertFrom-Json
        $tok2 = [string]$j.data.user.token
        Write-Output ("[$label] getLogin http=$($r.StatusCode) isLogin=$($j.data.isLogin) tok2len=$($tok2.Length) tok2IsHex=$($tok2 -match '^[0-9a-fA-F]+$') sameAsFile=$($tok2 -ceq $tok)")
    } catch { Write-Output ("[$label] getLogin ERR: $($_.Exception.Message)") }

    # ---- 2. ymm feed：用 getLogin 返回的 token 替换 cookie 里的 yiban_user_token ----
    if ($tok2 -ne '') {
        try {
            $ck2 = $ymmCookie -replace 'yiban_user_token=[^;]+', ('yiban_user_token=' + $tok2)
            $sp = @{ Uri = 'https://ymm.yiban.cn/mm/index/index?offset=0&count=20'; TimeoutSec = 20; UseBasicParsing = $true; WebSession = (New-Session $ck2 'ymm.yiban.cn'); Headers = @{ 'User-Agent' = $UAweb; 'platform' = 'yiban_web'; 'Accept' = 'application/json, text/plain, */*'; 'Referer' = 'https://ymm.yiban.cn/'; 'smdid' = (Get-Thumb $ymmCookie) } }
            if ($proxy) { $sp['Proxy'] = $proxy }
            $r = Invoke-WebRequest @sp
            $j = $r.Content | ConvertFrom-Json
            Write-Output ("[$label] ymm.feed(tok2) http=$($r.StatusCode) status=$($j.status) code=$($j.code) msg=$($j.message) listCount=$(@($j.data.list).Count)")
        } catch { Write-Output ("[$label] ymm.feed(tok2) ERR: $($_.Exception.Message)") }
    }

    # ---- 3. m.checkin：用 tok2，三种 UA 写法 ----
    $t = if ($tok2 -ne '') { $tok2 } else { $tok }
    $uri = 'https://m.yiban.cn/api/v4/checkin/question?access_token=' + $t
    $h = @{ 'clientType' = '1'; 'appVersion' = '5.2.4'; 'platform' = 'android'; 'Accept' = 'application/json' }
    # 3a: -Headers 里带 User-Agent（与 yiban-app.ps1 当前写法一致）
    try {
        $sp = @{ Uri = $uri; TimeoutSec = 20; UseBasicParsing = $true; Headers = ($h + @{ 'User-Agent' = $UAapp }) }
        if ($proxy) { $sp['Proxy'] = $proxy }
        $r = Invoke-WebRequest @sp
        $j = $r.Content | ConvertFrom-Json
        Write-Output ("[$label] m.checkin(tok2,headers-UA) http=$($r.StatusCode) response=$($j.response) msg=$($j.message)")
    } catch { Write-Output ("[$label] m.checkin(tok2,headers-UA) ERR: $($_.Exception.Message)") }
    # 3b: -UserAgent 参数
    try {
        $sp = @{ Uri = $uri; TimeoutSec = 20; UseBasicParsing = $true; Headers = $h; UserAgent = $UAapp }
        if ($proxy) { $sp['Proxy'] = $proxy }
        $r = Invoke-WebRequest @sp
        $j = $r.Content | ConvertFrom-Json
        Write-Output ("[$label] m.checkin(tok2,param-UA) http=$($r.StatusCode) response=$($j.response) msg=$($j.message)")
    } catch { Write-Output ("[$label] m.checkin(tok2,param-UA) ERR: $($_.Exception.Message)") }
    # 3c: 用 tolower 风格 UA（去分号）确认不是 token 问题
    try {
        $ua3 = $UAapp -replace ';', ' '
        $sp = @{ Uri = $uri; TimeoutSec = 20; UseBasicParsing = $true; Headers = ($h + @{ 'User-Agent' = $ua3 }) }
        if ($proxy) { $sp['Proxy'] = $proxy }
        $r = Invoke-WebRequest @sp
        $j = $r.Content | ConvertFrom-Json
        Write-Output ("[$label] m.checkin(tok2,plain-UA) http=$($r.StatusCode) response=$($j.response) msg=$($j.message)")
    } catch { Write-Output ("[$label] m.checkin(tok2,plain-UA) ERR: $($_.Exception.Message)") }
}

$goodFile = Join-Path $root 'build/proxy/good.txt'
$good = @()
if (Test-Path $goodFile) { $good = @(Get-Content $goodFile -Encoding UTF8 | Where-Object { $_.Trim() -ne '' }) }
Write-Output ("good proxies=" + $good.Count)
$i = 0
foreach ($px in $good) {
    if ($i -ge 2) { break }
    $i++
    P ("proxy$i") ('http://' + $px.Trim())
}
P 'direct' $null
