param(
    [string]$Action = "",
    [string]$ConfigPath = ""
)

. (Join-Path $PSScriptRoot "common.ps1")
$kitMutex = Enter-KitLock
try {

function Invoke-RollbackAll {
    if ((Read-Host "按快照恢复本工具修改的文件、用户变量及 ProxyOverride？(y/N)") -ne 'y') { return }
    Restore-KitChanges
    Write-Info "快照检查结束。手动导入的 FlClash 脚本、订阅和 Proxifier 配置需在应用中恢复。"
}

if ($Action) {
    switch ($Action) {
        "doctor" { & (Join-Path $PSScriptRoot "05-doctor.ps1") -ConfigPath $ConfigPath }
        "render-flclash" { & (Join-Path $PSScriptRoot "02-flclash.ps1") -ConfigPath $ConfigPath -DryRun -NoClipboard }
        "render-proxifier" { & (Join-Path $PSScriptRoot "03-mode-proxifier.ps1") -ConfigPath $ConfigPath -DryRun }
        default { Write-Err "未知 Action：$Action" }
    }
    return
}

while ($true) {
    Write-Host ""
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host "   Windows AI 代理环境一键部署与切换工具 v1.0" -ForegroundColor Cyan
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host " 默认方案：[2] 生成并绑定覆写 → [3] 按应用启动。关闭 FlClash 系统代理及 TUN。"
    Write-Host " [1] 环境初始化（装常用软件 + 配 Firefox 防泄露；已有 FlClash 自动跳过）"
    Write-Host " [2] 生成 / 更新 FlClash 覆写脚本（首次配置 / 选出口模式 / 改 IP）"
    Write-Host " [3] 切换方案 -> 模式 1：默认直连，仅指定 AI 使用代理（推荐）"
    Write-Host " [4] 切换方案 -> 模式 2：高级全局环境变量（关闭 FlClash 可能影响国内软件）"
    Write-Host " [5] 切换方案 -> 模式 3：高级 Proxifier 指定应用代理（引导下载 + 生成 .ppx）"
    Write-Host " [6] 一键环境体检（查代理残留 / 进程直连 / 防泄露）"
    Write-Host " [7] 一键回滚（按快照恢复，跳过冲突项）"
    Write-Host " [0] 退出"
    Write-Host ""
    $choice = Read-Host "请输入编号 (0-7)"

    try {
        switch ($choice) {
            "1" {
                & (Join-Path $PSScriptRoot "01-install-apps.ps1") -ConfigPath $ConfigPath
                try {
                    & (Join-Path $PSScriptRoot "02-flclash.ps1") -ConfigPath $ConfigPath -SkipIfConfigured
                } catch {
                    Write-Warn "跳过 FlClash 覆写脚本生成：$($_.Exception.Message)（可稍后选菜单 [2] 单独生成）"
                }
                & (Join-Path $PSScriptRoot "04-firefox-privacy.ps1") -SkipVerify
                & (Join-Path $PSScriptRoot "05-doctor.ps1") -ConfigPath $ConfigPath -Scope init
            }
            "2" { & (Join-Path $PSScriptRoot "02-flclash.ps1") -ConfigPath $ConfigPath }
            "3" { & (Join-Path $PSScriptRoot "03-mode-launchers.ps1") -ConfigPath $ConfigPath }
            "4" { & (Join-Path $PSScriptRoot "03-mode-global-env.ps1") -ConfigPath $ConfigPath }
            "5" { & (Join-Path $PSScriptRoot "03-mode-proxifier.ps1") -ConfigPath $ConfigPath }
            "6" { & (Join-Path $PSScriptRoot "05-doctor.ps1") -ConfigPath $ConfigPath }
            "7" { Invoke-RollbackAll }
            "0" { Write-Info "已退出。"; return }
            default { Write-Warn "无效选项，请输入 0 到 7。" }
        }
    } catch {
        Write-Err $_.Exception.Message
    }
}
} finally {
    $kitMutex.ReleaseMutex()
    $kitMutex.Dispose()
}
