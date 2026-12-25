$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'yiban-session.ps1')
if ($PSVersionTable.PSVersion.Major -ge 6) {
    $PSDefaultParameterValues['Invoke-WebRequest:SkipHeaderValidation'] = $true
    $PSDefaultParameterValues['Invoke-RestMethod:SkipHeaderValidation'] = $true
}

$oldTok = ''
try { $oldTok = (Get-Content (Join-Path $root 'build/token_web.txt') -Raw -Encoding UTF8).Trim() } catch { }
$webCookie = ''
try { $webCookie = (Get-Content (Join-Path $root 'build/cookie_web.txt') -Raw -Encoding UTF8).Trim() } catch { }
$UAapp = 'Mozilla/5.0 (Linux; Android 14; 22081281AC) AppleWebKit/537.36 yiban_android/5.2.4;webank/h5face;webank/2.0'
$UAweb = $script:YbUA

function Get-SessionToken($s) {
    $c = $s.Cookies.GetCookies([Uri]'https://www.yiban.cn/') | Where-Object { $_.Name -eq 'yiban_user_token' } | Select-Object -First 1
    if ($c) { return [string]$c.Value }
    return ''
}
function Show-Tok([string]$label, [string]$t) {
    if ([string]::IsNullOrEmpty($t)) { Write-Output ("[$label] token=none"); return }
    $same = [string]::Equals($t, $oldTok, [StringComparison]::Ordinal)
    Write-Output ("[$label] tokenLen=" + $t.Length + " sameAsFile=" + $same)
}
function CookieNames($s) {
    $names = $s.Cookies.GetCookies([Uri]'https://www.yiban.cn/') | ForEach-Object { $_.Name } | Sort-Object -Unique
    return (($names | Select-Object -First 12) -join ',')
}

$goodFile = Join-Path $root 'build/proxy/good.txt'
$good = @()
if (Test-Path $goodFile) { $good = @(Get-Content $goodFile -Encoding UTF8 | Where-Object { $_.Trim() -ne '' }) }
Write-Output ("good proxies=" + $good.Count + " oldTokLen=" + $oldTok.Length)

$i = 0
foreach ($px in $good) {
    if ($i -ge 2) { break }
    $i++
    $proxy = 'http://' + $px.Trim()
    $env:YIBAN_PROXY = $proxy
    $PSDefaultParameterValues['Invoke-WebRequest:Proxy'] = $proxy
    $PSDefaultParameterValues['Invoke-RestMethod:Proxy'] = $proxy
    Write-Output ("===== proxy$i $($px.Trim()) =====")
    $s = Get-CookieSession -CookieFile (Join-Path $root 'build/cookie_web.txt')
    if (-not $s) { Write-Output 'no session'; continue }
    $tok0 = Get-SessionToken $s
    Show-Tok 'initial-cookie' $tok0

    # 1) 首页：观察会话 cookie 是否被续期/重发
    try {
        $r = Invoke-WebRequest -Uri 'https://www.yiban.cn/' -UserAgent $UAweb -WebSession $s -UseBasicParsing -TimeoutSec 20
        $sc = [string]$r.Headers['Set-Cookie']
        $tok1 = Get-SessionToken $s
        Write-Output ("home http=$($r.StatusCode) len=$($r.Content.Length) setCookieHasToken=$($sc -match 'yiban_user_token=') tokChanged=$(-not [string]::Equals($tok1,$tok0,[StringComparison]::Ordinal))")
        Show-Tok 'home-after' $tok1
        Write-Output ("home cookies: " + (CookieNames $s))
    } catch { Write-Output ("home ERR: " + $_.Exception.Message) }

    # 2) getLogin：确认会话是否有效，观察 cookie 是否变化
    try {
        $h = @{ 'User-Agent' = $UAweb; 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = 'https://www.yiban.cn/' }
        $r = Invoke-WebRequest -Uri 'https://www.yiban.cn/ajax/my/getLogin' -Headers $h -WebSession $s -UseBasicParsing -TimeoutSec 15
        $j = $r.Content | ConvertFrom-Json
        $sc = [string]$r.Headers['Set-Cookie']
        $tok2 = Get-SessionToken $s
        $ut = ''
        if ($j.data -and $j.data.user) { $ut = [string]$j.data.user.token }
        Write-Output ("getLogin http=$($r.StatusCode) isLogin=$($j.data.isLogin) dataTokenLen=$($ut.Length) setCookieHasToken=$($sc -match 'yiban_user_token=') tokChanged=$(-not [string]::Equals($tok2,$tok0,[StringComparison]::Ordinal))")
        Show-Tok 'getLogin-after' $tok2
    } catch { Write-Output ("getLogin ERR: " + $_.Exception.Message) }

    # 3) 登录页：若会话有效，可能被重定向到首页；观察是否仍含 data-keys 以及是否下发 token
    try {
        $r = Invoke-WebRequest -Uri 'https://www.yiban.cn/login' -UserAgent $UAweb -WebSession $s -UseBasicParsing -TimeoutSec 20
        $sc = [string]$r.Headers['Set-Cookie']
        $tok3 = Get-SessionToken $s
        Write-Output ("loginPage http=$($r.StatusCode) len=$($r.Content.Length) hasKeys=$($r.Content -match 'data-keys=') setCookieHasToken=$($sc -match 'yiban_user_token=') tokChanged=$(-not [string]::Equals($tok3,$tok0,[StringComparison]::Ordinal))")
        Show-Tok 'loginPage-after' $tok3
    } catch { Write-Output ("loginPage ERR: " + $_.Exception.Message) }

    # 4) 用当前会话里的 yiban_user_token 调 m.yiban.cn，看是否已经被续成有效 token
    $nowTok = Get-SessionToken $s
    if ($nowTok) {
        try {
            $h = @{
                'User-Agent' = $UAapp; 'clientType' = '1'; 'appVersion' = '5.2.4'; 'platform' = 'android'; 'Accept' = 'application/json'
            }
            $r = Invoke-WebRequest -Uri ('https://m.yiban.cn/api/v4/checkin/question?access_token=' + $nowTok) -Headers $h -UseBasicParsing -TimeoutSec 20
            $j = $r.Content | ConvertFrom-Json
            Write-Output ("m.checkin http=$($r.StatusCode) response=$($j.response) message=$([string]$j.message)")
        } catch { Write-Output ("m.checkin ERR: " + $_.Exception.Message) }
    }
}
