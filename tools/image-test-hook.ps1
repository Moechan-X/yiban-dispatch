# 图像测试题接口
#
# 收到服务端返回 code=110 时调用。已由 tools\image-test.local.ps1 实现：
#   解析 110 响应（vendor=shumei / mode=spatial_select）→ 自动生成并求解图像测试题 → 返回 ybticket 凭据。
# 若需自定义处理器，仍可改写 tools\image-test.local.ps1 中的 Resolve-YibanImageTest。
#
#   function Resolve-YibanImageTest {
#       param(
#           [string]$Action,        # 触发 110 的操作：'comment' | 'post' | 'like'
#           [string]$Path,          # 接口路径，如 /mm/index/comment
#           [string]$RequestBody,   # 本次请求体 JSON 原文
#           [string]$ResponseJson   # 服务端 110 响应原文（含 message / data.vendor / data.mode 等）
#       )
#       # 返回：放进请求头 ybticket 的凭据字符串；返回 $null 或空串表示不重发
#   }
#
# 返回非空字符串 → 带请求头 ybticket=<返回值> 原样重发一次该请求（重发仍 110 则停止）
# 返回 $null / 空串 / 未定义函数 → 不重发
# 注意：本函数只应通过 return 输出凭据，日志一律 Write-Host，避免污染调用方捕获的返回值。

$script:ImageTestSolverLoaded = $false

function Resolve-YibanImageTestSafe {
    param([string]$Action, [string]$Path, [string]$RequestBody, [string]$ResponseJson)

    # 在函数自身作用域 dot-source，函数定义才对本函数的后续调用可见
    $p = Join-Path $PSScriptRoot 'image-test.local.ps1'
    if (Test-Path $p) {
        try {
            . $p
            if (-not $script:ImageTestSolverLoaded) {
                $script:ImageTestSolverLoaded = $true
                if (Get-Command Resolve-YibanImageTest -CommandType Function -ErrorAction SilentlyContinue) {
                    Write-Host ("已加载图像测试题处理器: " + $p)
                }
            }
        } catch {
            Write-Host ("加载图像测试题处理器失败: " + $_.Exception.Message)
            return $null
        }
    }
    if (-not (Get-Command Resolve-YibanImageTest -CommandType Function -ErrorAction SilentlyContinue)) {
        return $null
    }
    try {
        $ticket = Resolve-YibanImageTest -Action $Action -Path $Path -RequestBody $RequestBody -ResponseJson $ResponseJson
        if ($null -eq $ticket) { return $null }
        $ticket = ([string]$ticket).Trim()
        if ($ticket -eq '') { return $null }
        return $ticket
    } catch {
        Write-Host ("图像测试题处理器异常: " + $_.Exception.Message)
        return $null
    }
}
