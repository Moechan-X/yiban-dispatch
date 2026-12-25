# 电脑端每日运行状态（配额去重）：记录当天已完成次数，重复运行只补剩余额度。
# 状态文件：build\yiban_run_state.json
#   { "date": "2026-12-21", "signin": 1, "like": 5, "comment": 1, "post": 1 }
# 规则：日期不是今天时重置为 0；每次成功才 +1（失败/110/204 不计）。
# 多任务并行时通过文件锁串行读写，避免计数覆盖（Windows / Linux 通用）。

$script:YibanStateFile = Join-Path $PSScriptRoot '../build/yiban_run_state.json'

# 云端执行（GitHub Actions）：统一走 YIBAN_PROXY 指定的 HTTP 代理（本机正常运行时不会设置该环境变量）
if ($env:YIBAN_PROXY) {
    $PSDefaultParameterValues['Invoke-WebRequest:Proxy'] = $env:YIBAN_PROXY
    $PSDefaultParameterValues['Invoke-RestMethod:Proxy'] = $env:YIBAN_PROXY
}
# PowerShell 7（GitHub Actions Linux runner）会严格校验请求头：易班 App 的 Android UA 含分号
# （yiban_android/5.2.4;webank/h5face;webank/2.0）会报 "The format of value ... is invalid"。
# PS7 下跳过请求头校验；PS5.1 无此参数，保持原行为。
if ($PSVersionTable.PSVersion.Major -ge 6) {
    $PSDefaultParameterValues['Invoke-WebRequest:SkipHeaderValidation'] = $true
    $PSDefaultParameterValues['Invoke-RestMethod:SkipHeaderValidation'] = $true
}

function Get-YibanToday {
    return (Get-Date).ToString('yyyy-MM-dd')
}

function Get-YibanState {
    $today = Get-YibanToday
    $st = $null
    if (Test-Path $script:YibanStateFile) {
        try {
            $st = Get-Content $script:YibanStateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch { $st = $null }
    }
    if (-not $st -or ([string]$st.date -ne $today)) {
        $st = [pscustomobject]@{ date = $today; signin = 0; like = 0; comment = 0; post = 0 }
    }
    foreach ($k in @('signin', 'like', 'comment', 'post')) {
        if ($null -eq $st.$k) { $st | Add-Member -NotePropertyName $k -NotePropertyValue 0 -Force }
    }
    return $st
}

function Save-YibanState($st) {
    try {
        $dir = Split-Path -Parent $script:YibanStateFile
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $st | ConvertTo-Json -Compress | Out-File -FilePath $script:YibanStateFile -Encoding ASCII -Force
    } catch { Write-Output ("WARN: 写入运行状态失败 " + $_.Exception.Message) }
}

function Add-YibanCount([string]$Name, [int]$Delta = 1) {
    # 跨平台文件锁：Windows / Linux 均可用（独占打开锁文件，冲突时重试最多 8 秒）
    $lockFile = Join-Path (Split-Path -Parent $script:YibanStateFile) '.yiban_state.lock'
    $lockDir = Split-Path -Parent $lockFile
    if (-not (Test-Path $lockDir)) { New-Item -ItemType Directory -Path $lockDir -Force | Out-Null }
    $fs = $null
    $deadline = (Get-Date).AddSeconds(8)
    while ($true) {
        try {
            $fs = [IO.File]::Open($lockFile, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            break
        } catch {
            if ((Get-Date) -ge $deadline) { break }
            Start-Sleep -Milliseconds 50
        }
    }
    try {
        $st = Get-YibanState
        $cur = [int]$st.$Name
        $st | Add-Member -NotePropertyName $Name -NotePropertyValue ($cur + $Delta) -Force
        Save-YibanState $st
        return ($cur + $Delta)
    } finally {
        if ($fs) { try { $fs.Dispose() } catch { } }
    }
}

function Get-YibanRemaining([string]$Name, [int]$Limit) {
    $st = Get-YibanState
    $done = [int]$st.$Name
    $rem = $Limit - $done
    if ($rem -lt 0) { $rem = 0 }
    return $rem
}

function Show-YibanState {
    $st = Get-YibanState
    Write-Output ("今日已完成: 签到完成={0} 点赞={1} 评论={2} 发帖={3}（日期 {4}）" -f $st.signin, $st.like, $st.comment, $st.post, $st.date)
}

function Get-YibanJitter([int]$Sec, [double]$Ratio = 0.15) {
    # 在 Sec 附近随机波动：±Ratio，至少 ±1 秒
    $span = [Math]::Max(1.0, $Sec * $Ratio)
    $delta = (Get-Random -Minimum (-$span) -Maximum $span)
    $v = [int][Math]::Round($Sec + $delta)
    if ($v -lt 1) { $v = 1 }
    return $v
}
