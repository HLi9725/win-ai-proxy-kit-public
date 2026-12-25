param(
    [string]$ConfigPath = "",
    [switch]$Apply,
    [switch]$Rollback,
    [switch]$SkipVerify
)

. (Join-Path $PSScriptRoot "common.ps1")
$kitMutex = Enter-KitLock
try {

if ($Rollback) {
    Restore-ProxyEnv
    Write-Info "请彻底重启相关 AI 软件与终端窗口以生效。"
    return
}

$config = Get-KitConfig -ConfigPath $ConfigPath -AllowExample
$proxyUrl = Get-ProxyUrl -Config $config
$noProxy = Get-NoProxyString -Config $config

if (-not $Apply) {
    Write-Host ""
    Write-Warn "提示：模式 2 会对所有读取环境变量的软件生效；关闭 FlClash 时，不在 NO_PROXY 中的软件可能报 ECONNREFUSED 127.0.0.1:$($config.proxy.port)。"
    Write-Warn "高级模式会写入用户变量及系统绕过列表，未知域名仍可能依赖 FlClash。建议选菜单 [3] 默认直连。"
    $ans = Read-Host "即将写入 5 个 User 级全局代理环境变量（指向 $proxyUrl），确认继续？(y/N)"
    if ($ans -notmatch "^[yY]$") {
        Write-Info "已取消。"
        return
    }
}

Undo-KitBatch
$plan = @()
$extras = @(Get-WinInetBypassList -Config $config)
if ($extras.Count -gt 0) {
    $regPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
    $inetProps = Get-ItemProperty -Path $regPath -ErrorAction Stop
    $current = [string](Get-PropOrDefault $inetProps "ProxyOverride" "")
    $items = New-Object System.Collections.Generic.List[string]
    if ($current) {
        foreach ($part in ($current -split ";")) {
            $t = $part.Trim()
            if ($t -and -not $items.Contains($t)) {
                $items.Add($t)
            }
        }
    }
    $added = @()
    foreach ($ex in $extras) {
        $t = ([string]$ex).Trim()
        if ($t -and $t -notmatch "^[\w.*:\[\]/-]+$") { throw "不支持的 winInetBypassExtra 域名格式：$t" }
        if ($t -and -not $items.Contains($t)) {
            $items.Add($t)
            $added += $t
        }
    }
    if ($added.Count -gt 0) {
        $plan += New-KitItem Registry ProxyOverride ($items -join ";")
    } else {
        Write-Info "Windows ProxyOverride 已包含所有内网排除域名，无需重复添加。"
    }
}

foreach ($key in $script:ProxyEnvKeys) {
    $desired = switch ($key) {
        NO_PROXY { $noProxy }
        NODE_USE_ENV_PROXY { '1' }
        default { $proxyUrl }
    }
    $plan += New-KitItem User $key $desired
}

Invoke-KitBatch $plan
Write-Ok "已写入 Windows User 级全局代理环境变量："
Write-Host "  HTTP_PROXY         = $proxyUrl"
Write-Host "  HTTPS_PROXY        = $proxyUrl"
Write-Host "  ALL_PROXY          = $proxyUrl"
Write-Host "  NO_PROXY           = $noProxy"
Write-Host "  NODE_USE_ENV_PROXY = 1"
Write-Host ""
Write-Warn "注意事项：请彻底重启相关软件和终端生效；使用此模式需保持 FlClash 常驻开启。"

if (-not $SkipVerify) {
    $docParams = @{ Scope = "global-env" }
    if ($ConfigPath) { $docParams["ConfigPath"] = $ConfigPath }
    & (Join-Path $PSScriptRoot "05-doctor.ps1") @docParams
}
} finally {
    $kitMutex.ReleaseMutex()
    $kitMutex.Dispose()
}
