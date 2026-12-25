param(
    [string]$ConfigPath = "",
    [switch]$Apply,
    [switch]$Rollback,
    [switch]$SkipVerify
)

. (Join-Path $PSScriptRoot "common.ps1")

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
    Write-Warn "提示：模式 2 会对所有读取环境变量的软件生效；关闭 FlClash 时，不在 NO_PROXY 中的软件会报 ECONNREFUSED 127.0.0.1:$($config.proxy.port)。"
    Write-Info "默认已在 NO_PROXY 中放行常见国内 AI 服务域名（WorkBuddy / CodeBuddy / DeepSeek / Kimi / 豆包 / 通义 / 智谱 / 腾讯云等）。"
    Write-Info "若希望国内软件 100% 零干扰且无需常驻开启 FlClash，建议改选模式 1（独立代理启动器）。"
    $ans = Read-Host "即将写入 5 个 User 级全局代理环境变量（指向 $proxyUrl），确认继续？(y/N)"
    if ($ans -notmatch "^[yY]$") {
        Write-Info "已取消。"
        return
    }
}

foreach ($key in $script:ProxyEnvKeys) {
    $desired = switch ($key) {
        NO_PROXY { $noProxy }
        NODE_USE_ENV_PROXY { '1' }
        default { $proxyUrl }
    }
    Invoke-KitChange User $key { Set-ManagedValue User $key $desired }
}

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
