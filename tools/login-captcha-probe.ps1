$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'yiban-session.ps1')
if ($PSVersionTable.PSVersion.Major -ge 6) {
    $PSDefaultParameterValues['Invoke-WebRequest:SkipHeaderValidation'] = $true
    $PSDefaultParameterValues['Invoke-RestMethod:SkipHeaderValidation'] = $true
}

$browser = Find-YibanCaptchaBrowser
$bv = ''
try { $bv = (& $browser --version 2>&1 | Select-Object -First 1) } catch { $bv = 'err ' + $_.Exception.Message }
Write-Output ("browser=$browser version=$bv")

function Q([string]$s) { return "'" + ($s -replace "'", "'\''") + "'" }

# ---------- A. 本地 HTML 的 headless --dump-dom 基本能力 ----------
$tmp = Join-Path $root 'build/image-test/tmp'
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$html = Join-Path $tmp 'basic.html'; $out = Join-Path $tmp 'basic.out'; $err = Join-Path $tmp 'basic.err'
[IO.File]::WriteAllText($html, '<html><body><pre id="ok">hello</pre></body></html>', (New-Object Text.UTF8Encoding($false)))
$prof = Join-Path $tmp ('prof-' + [guid]::NewGuid().ToString('N').Substring(0,8))
$url = 'file://' + ($html -replace '\\', '/')
$cmd = 'exec ' + (Q $browser) + ' --headless=new --no-sandbox --disable-gpu --disable-dev-shm-usage --no-first-run --no-default-browser-check ' + (Q ('--user-data-dir=' + $prof)) + ' --virtual-time-budget=3000 --dump-dom ' + (Q $url) + ' > ' + (Q $out) + ' 2> ' + (Q $err)
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = '/bin/sh'; $psi.ArgumentList.Add('-c'); $psi.ArgumentList.Add($cmd); $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
$p = [System.Diagnostics.Process]::Start($psi)
$exited = $p.WaitForExit(15000)
$sw.Stop()
$rc = 'n/a'
if ($exited) { try { $rc = $p.ExitCode } catch { } } else { try { $p.Kill() } catch { } }
$dom = ''; if (Test-Path $out) { try { $dom = [IO.File]::ReadAllText($out) } catch { } }
$errText = ''; if (Test-Path $err) { try { $errText = [IO.File]::ReadAllText($err) } catch { } }
Write-Output ("A basic-dump exited=$exited rc=$rc ms=$($sw.ElapsedMilliseconds) domLen=$($dom.Length) domHasHtml=$($dom.Contains('</html>'))")
if ($errText) { $e1 = ($errText -replace '\s+', ' '); Write-Output ("A stderr: " + $e1.Substring(0, [Math]::Min(300, $e1.Length))) }
if ($dom) { $d1 = ($dom -replace '\s+', ' '); Write-Output ("A dom: " + $d1.Substring(0, [Math]::Min(200, $d1.Length))) }

# ---------- B. 代理到数美/指纹 JS 主机的可达性 ----------
$goodFile = Join-Path $root 'build/proxy/good.txt'
$good = @()
if (Test-Path $goodFile) { $good = @(Get-Content $goodFile -Encoding UTF8 | Where-Object { $_.Trim() -ne '' }) }
Write-Output ("good proxies=" + $good.Count)
$urls = @(
    'https://castatic.fengkongcloud.cn/pr/v1.0.4/smcp.min.js',
    'https://static.portal101.cn/dist/web/v3.0.0/fp.min.js'
)
$i = 0
foreach ($px in $good) {
    if ($i -ge 2) { break }
    $i++
    $proxy = 'http://' + $px.Trim()
    $env:YIBAN_PROXY = $proxy
    $PSDefaultParameterValues['Invoke-WebRequest:Proxy'] = $proxy
    $PSDefaultParameterValues['Invoke-RestMethod:Proxy'] = $proxy
    Write-Output ("[proxy$i] $px")
    foreach ($u in $urls) {
        try {
            $r = Invoke-WebRequest -Uri $u -UseBasicParsing -TimeoutSec 20 -Headers @{ 'User-Agent' = $script:YbUA }
            Write-Output ("  GET $u => $($r.StatusCode) len=$($r.RawContentLength)")
        } catch {
            Write-Output ("  GET $u ERR: " + $_.Exception.Message)
        }
    }
}

# ---------- C. 直连（不经代理）完整自动求解 ----------
$env:YIBAN_PROXY = ''
$PSDefaultParameterValues.Remove('Invoke-WebRequest:Proxy')
$PSDefaultParameterValues.Remove('Invoke-RestMethod:Proxy')
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$a = Invoke-YibanCaptchaAutoSolve -Mode 'spatial_select' -MaxAttempts 3 -TimeoutSec 45
$sw.Stop()
Write-Output ("C direct autosolve ok=$($a.ok) ms=$($sw.ElapsedMilliseconds) err=$($a.error)")

# ---------- D. 模拟登录前半段：代理取登录页 + RSA 加密 + 代理取题 + 浏览器直连 fverify ----------
$dTry = 0
foreach ($px in $good) {
    if ($dTry -ge 3) { break }
    $dTry++
    $proxy = 'http://' + $px.Trim()
    $env:YIBAN_PROXY = $proxy
    $PSDefaultParameterValues['Invoke-WebRequest:Proxy'] = $proxy
    $PSDefaultParameterValues['Invoke-RestMethod:Proxy'] = $proxy
    try {
        $sess = New-Object Microsoft.PowerShell.Commands.WebRequestSession
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $page = Invoke-WebRequest -Uri 'https://www.yiban.cn/login' -UserAgent $script:YbUA -WebSession $sess -UseBasicParsing -TimeoutSec 20
        $km = [regex]::Match($page.Content, "data-keys='([^']+)'")
        if (-not $km.Success) { $km = [regex]::Match($page.Content, 'data-keys="([^"]+)"') }
        $tm = [regex]::Match($page.Content, 'data-keys-time=.([0-9\.]+)')
        Write-Output ("D[$dTry] $($px.Trim()) login page http=$($page.StatusCode) len=$($page.Content.Length) hasKeys=$($km.Success) hasTime=$($tm.Success)")
        if (-not $km.Success -or -not $tm.Success) { throw 'login page missing data-keys/data-keys-time' }
        $enc = ConvertTo-YibanRsaPassword -PublicKey $km.Groups[1].Value -Password 'probe-only-password'
        Write-Output ("D[$dTry] rsa encrypt ok len=$($enc.Length)")
        $cap = Get-ShumeiLoginCaptcha -session $sess
        $sw.Stop()
        $ytLen = ([string]$cap.yt).Length
        Write-Output ("D[$dTry] Get-ShumeiLoginCaptcha ok=$($cap.ok) rid=$([string]$cap.rid) ytLen=$ytLen ms=$($sw.ElapsedMilliseconds) err=$([string]$cap.error)")
        if ($cap.ok) { break }
    } catch {
        Write-Output ("D[$dTry] ERR: " + $_.Exception.Message)
    }
}
