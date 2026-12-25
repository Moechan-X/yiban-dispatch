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

function T-Probe([string]$label, [string]$proxy) {
    $p = @{ TimeoutSec = 20; UseBasicParsing = $true }
    if ($proxy) { $p['Proxy'] = $proxy }
    $sweb = New-Session $webCookie 'www.yiban.cn'
    $symm = New-Session $ymmCookie 'ymm.yiban.cn'
    try {
        $r = Invoke-WebRequest @p -Uri 'https://www.yiban.cn/ajax/my/getLogin' -Headers @{ 'User-Agent' = $UAweb; 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = 'https://www.yiban.cn/' } -WebSession $sweb
        $j = $r.Content | ConvertFrom-Json
        $keys = ($j.data.PSObject.Properties.Name -join ',')
        $ukeys = @()
        if ($j.data.user) { $ukeys = ($j.data.user.PSObject.Properties.Name -join ',') }
        Write-Output ("[$label] www.getLogin http=$($r.StatusCode) isLogin=$($j.data.isLogin) dataKeys=$keys userKeys=$ukeys")
    } catch { Write-Output ("[$label] www.getLogin ERR: $($_.Exception.Message)") }
    $smdid = Get-Thumb $ymmCookie
    try {
        $r = Invoke-WebRequest @p -Uri 'https://ymm.yiban.cn/mm/index/index?offset=0&count=20' -Headers @{ 'User-Agent' = $UAweb; 'platform' = 'yiban_web'; 'Accept' = 'application/json, text/plain, */*'; 'Referer' = 'https://ymm.yiban.cn/'; 'smdid' = $smdid } -WebSession $symm
        $j = $r.Content | ConvertFrom-Json
        Write-Output ("[$label] ymm.feed http=$($r.StatusCode) status=$($j.status) code=$($j.code) msg=$($j.message) listCount=$(@($j.data.list).Count) smdidLen=$($smdid.Length)")
    } catch { Write-Output ("[$label] ymm.feed ERR: $($_.Exception.Message)") }
    try {
        $r = Invoke-WebRequest @p -Uri ('https://m.yiban.cn/api/v4/checkin/question?access_token=' + $tok) -Headers @{ 'User-Agent' = $UAapp; 'clientType' = '1'; 'appVersion' = '5.2.4'; 'platform' = 'android'; 'Accept' = 'application/json' }
        $j = $r.Content | ConvertFrom-Json
        Write-Output ("[$label] m.checkin http=$($r.StatusCode) status=$($j.status) code=$($j.code) msg=$($j.message)")
    } catch { Write-Output ("[$label] m.checkin ERR: $($_.Exception.Message)") }
}

$goodFile = Join-Path $root 'build/proxy/good.txt'
$good = @()
if (Test-Path $goodFile) { $good = @(Get-Content $goodFile -Encoding UTF8 | Where-Object { $_.Trim() -ne '' }) }
Write-Output ("good proxies=" + $good.Count)
$i = 0
foreach ($px in $good) {
    if ($i -ge 3) { break }
    $i++
    T-Probe ("proxy$i") ('http://' + $px.Trim())
}
T-Probe 'direct' $null
