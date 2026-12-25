param(
    [string]$ConfigPath = "",
    [switch]$DryRun,
    [switch]$RenderOnly,
    [switch]$SkipVerify
)

. (Join-Path $PSScriptRoot "common.ps1")
$kitMutex = Enter-KitLock
try {
$root = Get-KitRoot
$config = Get-KitConfig -ConfigPath $ConfigPath -AllowExample

$tplPath = Join-Path $root "templates\proxifier-profile.ppx.tpl"
if (-not (Test-Path $tplPath)) {
    throw "未找到模板文件：$tplPath"
}

$bypassHosts = ((Get-NoProxyString -Config $config) -split ",") -join "; "
$escHost = [System.Security.SecurityElement]::Escape([string]$config.proxy.host)
$escPort = [System.Security.SecurityElement]::Escape([string]$config.proxy.port)
$escBypass = [System.Security.SecurityElement]::Escape($bypassHosts)

$tpl = [System.IO.File]::ReadAllText($tplPath, [System.Text.Encoding]::UTF8)
$tpl = $tpl.Replace('{{AI_PROCESSES}}', ((Get-AiTargets).processes -join '; '))
$rendered = $tpl.Replace("{{PROXY_HOST}}", $escHost)
$rendered = $rendered.Replace("{{PROXY_PORT}}", $escPort)
$rendered = $rendered.Replace("{{BYPASS_HOSTS}}", $escBypass)

# 验证 XML 格式合法性
[xml]$xmlCheck = $rendered
$outDir = Join-Path $root "output"
$outPath = Join-Path $outDir "FlClash-AI.ppx"
if ($DryRun) { Write-Info "[DryRun] XML 校验通过，未写入文件"; return }
Undo-KitBatch
Invoke-KitBatch @((New-KitTextItem $outPath $rendered))
Write-Ok "已生成并校验 Proxifier 规则文件：$outPath"

if ($RenderOnly) { return }

# 互斥清理：避免模式 2（全局环境变量）与 Proxifier 同时生效
Restore-ProxyEnv

# 检测是否已安装 Proxifier
$proxifierPaths = @(
    "${env:ProgramFiles(x86)}\Proxifier\Proxifier.exe",
    "$env:ProgramFiles\Proxifier\Proxifier.exe"
)
$proxifierExe = $proxifierPaths | Where-Object { Test-Path $_ } | Select-Object -First 1

if (-not $proxifierExe) {
    Write-Warn "未检测到已安装 Proxifier（商业软件，约 `$39.95 买断，提供 31 天免费试用）。"
    Write-Info "正在为你打开 Proxifier 官方下载页，请自行下载安装..."
    Start-Process "https://www.proxifier.com/download/"
    Write-Host "安装完成后，双击下方文件即可一键导入完整规则（含防死循环 + 内网直连 + AI 进程接管）：" -ForegroundColor Yellow
} else {
    Write-Ok "检测到已安装 Proxifier：$proxifierExe"
    Write-Host "双击下方文件即可将完整规则导入 Proxifier（导入后请检查第 1 条 FlClash Anti-Loop 保持在最顶部）：" -ForegroundColor Yellow
}

Write-Host "  $outPath" -ForegroundColor Green
Start-Process "explorer.exe" -ArgumentList "/select,`"$outPath`""

if (-not $SkipVerify) {
    $docParams = @{ Scope = "proxifier" }
    if ($ConfigPath) { $docParams["ConfigPath"] = $ConfigPath }
    & (Join-Path $PSScriptRoot "05-doctor.ps1") @docParams
}
} finally {
    $kitMutex.ReleaseMutex()
    $kitMutex.Dispose()
}
