$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'yiban-session.ps1')
if ($PSVersionTable.PSVersion.Major -ge 6) {
    $PSDefaultParameterValues['Invoke-WebRequest:SkipHeaderValidation'] = $true
    $PSDefaultParameterValues['Invoke-RestMethod:SkipHeaderValidation'] = $true
}

$goodFile = Join-Path $root 'build/proxy/good.txt'
$good = @()
if (Test-Path $goodFile) { $good = @(Get-Content $goodFile -Encoding UTF8 | Where-Object { $_.Trim() -ne '' }) }
Write-Output ("good proxies=" + $good.Count)

$i = 0
foreach ($px in $good) {
    if ($i -ge 2) { break }
    $i++
    $env:YIBAN_PROXY = 'http://' + $px.Trim()
    $PSDefaultParameterValues['Invoke-WebRequest:Proxy'] = $env:YIBAN_PROXY
    $PSDefaultParameterValues['Invoke-RestMethod:Proxy'] = $env:YIBAN_PROXY
    Write-Output ("[proxy$i] $px")

    $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    try {
        $page = Invoke-WebRequest -Uri 'https://www.yiban.cn/login' -UserAgent $script:YbUA -WebSession $session -UseBasicParsing -TimeoutSec 25
        $hasKeys = ($page.Content -match 'data-keys=')
        Write-Output ("[proxy$i] login page http=$($page.StatusCode) len=$($page.Content.Length) hasKeys=$hasKeys")
    } catch {
        Write-Output ("[proxy$i] login page ERR: " + $_.Exception.Message)
        continue
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $cap = Get-ShumeiLoginCaptcha -session $session
    $sw.Stop()
    $ytLen = 0
    if ($cap.ok -and $cap.yt) { $ytLen = ([string]$cap.yt).Length }
    Write-Output ("[proxy$i] captcha ok=$($cap.ok) rid=$([string]$cap.rid) ytLen=$ytLen ms=$($sw.ElapsedMilliseconds) err=$([string]$cap.error)")
    if ($cap.ok) { break }
}
