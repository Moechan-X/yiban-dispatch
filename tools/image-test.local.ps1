# 图像测试题（110）自动处理器实现：被 tools\image-test-hook.ps1 加载。
#
# Resolve-YibanImageTest 的约定：
#   入参：Action（'comment' | 'post' | 'like'）、Path、RequestBody、ResponseJson（110 响应原文）
#   返回：放入请求头 ybticket 的凭据 JSON 字符串；无法处理时返回 $null（调用方不重发）。
#
# 注意：本函数只能通过 return 输出凭据，进度日志一律用 Write-Host，避免污染返回值。

. (Join-Path $PSScriptRoot 'image-test-service.ps1')

function Resolve-YibanImageTest {
    param(
        [string]$Action,
        [string]$Path,
        [string]$RequestBody,
        [string]$ResponseJson
    )
    try {
        $resp = $null
        if ($ResponseJson) {
            try { $resp = $ResponseJson | ConvertFrom-Json } catch { $resp = $null }
        }
        if ($resp -and ("$($resp.code)" -ne '110')) {
            return $null
        }
        $vendor = ''
        $mode = ''
        if ($resp -and $resp.data) {
            if ($resp.data.vendor) { $vendor = [string]$resp.data.vendor }
            if ($resp.data.mode) { $mode = [string]$resp.data.mode }
        }
        if ($vendor -ne '' -and $vendor -ne 'shumei') {
            Write-Host ("图像测试题: 暂不支持的厂商 vendor=" + $vendor)
            return $null
        }
        if ($mode -eq '') { $mode = 'spatial_select' }
        if ($mode -ne 'spatial_select') {
            Write-Host ("图像测试题: 暂不支持的模式 mode=" + $mode)
            return $null
        }
        Write-Host ("图像测试题: 命中 110（vendor=" + $vendor + " mode=" + $mode + " action=" + $Action + " path=" + $Path + "），开始自动求解")
        $r = Invoke-YibanCaptchaAutoSolve -Mode $mode -MaxAttempts 3
        if ($r -and $r.ok -and $r.ticketJson) {
            Write-Host ("图像测试题: 校验通过 rid=" + $r.ticket.rid + "，已生成 ybticket")
            return [string]$r.ticketJson
        }
        $msg = '未知错误'
        if ($r -and $r.error) { $msg = [string]$r.error }
        Write-Host ("图像测试题: 自动求解未通过: " + $msg)
        return $null
    } catch {
        Write-Host ("图像测试题: 处理器异常: " + $_.Exception.Message)
        return $null
    }
}
