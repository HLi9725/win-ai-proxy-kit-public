param(
    [string]$ConfigPath = "",
    [switch]$DryRun
)

. (Join-Path $PSScriptRoot "common.ps1")
$kitMutex = Enter-KitLock
try {
$root = Get-KitRoot
$config = Get-KitConfig -ConfigPath $ConfigPath -AllowExample

function Install-FlClash {
    param($Config, [string]$Root, [switch]$DryRun)

    $installed = Get-ItemProperty "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*", "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*" -ErrorAction SilentlyContinue |
        Where-Object { [string](Get-PropOrDefault $_ "DisplayName" "") -match "FlClash" } | Select-Object -First 1
    $hasExe = (Test-Path "C:\Program Files\FlClash\FlClash.exe") -or (Test-Path "$env:LOCALAPPDATA\Programs\FlClash\FlClash.exe")
    $isRunning = $null -ne (Get-Process -Name "FlClash" -ErrorAction SilentlyContinue | Select-Object -First 1)
    if ($installed -or $hasExe -or $isRunning) {
        Write-Ok "检测到已安装 FlClash，跳过安装。"
        return
    }

    $installersDir = Join-Path $Root "installers"
    if (-not (Test-Path $installersDir)) {
        New-Item -ItemType Directory -Path $installersDir -Force | Out-Null
    }

    # 第一级：优先使用本地 installers\ 离线安装包
    $offline = Get-ChildItem -Path $installersDir -Filter "FlClash*windows*.exe" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($offline) {
        Write-Ok "找到离线安装包：$($offline.FullName)"
        if ($DryRun) {
            Write-Info "[DryRun] 将启动离线安装包。"
            return
        }
        Start-Process -FilePath $offline.FullName -Wait
        Write-Ok "已启动 FlClash 离线安装器。"
        return
    }

    # 第二级：动态查询 GitHub Releases API 最新版（不写死版本号链接）
    $repo = $Config.flclash.repo
    $mirror = [string]$Config.flclash.githubMirror
    $apiUrl = "https://api.github.com/repos/$repo/releases/latest"
    $releasesPage = "https://github.com/$repo/releases"
    Write-Info "未找到离线包，尝试从 GitHub API 获取 $repo 最新 Windows 安装包..."

    if ($DryRun) {
        Write-Info "[DryRun] 将查询 $apiUrl"
        return
    }

    $proxyParams = @{}
    if (Test-LocalPortOpen -HostName $Config.proxy.host -Port ([int]$Config.proxy.port)) {
        $proxyParams["Proxy"] = Get-ProxyUrl -Config $Config
        Write-Info "检测到本地代理已开启，使用 $($proxyParams['Proxy']) 拉取安装包。"
    }

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $release = Invoke-RestMethod -Uri $apiUrl -Headers @{ "User-Agent" = "win-ai-proxy-kit" } -TimeoutSec 15 @proxyParams
        $asset = $release.assets | Where-Object { $_.name -match "windows-amd64-setup\.exe$" } | Select-Object -First 1
        if (-not $asset) {
            $asset = $release.assets | Where-Object { $_.name -match "windows-amd64\.exe$" } | Select-Object -First 1
        }
        if (-not $asset) {
            throw "最新 Release ($($release.tag_name)) 中未找到 windows-amd64 安装包。"
        }

        $downloadUrl = $asset.browser_download_url
        if ($mirror) {
            $prefix = $mirror.TrimEnd("/") + "/"
            $downloadUrl = $prefix + $downloadUrl
        }
        $targetFile = Join-Path $installersDir $asset.name
        $partFile = "$targetFile.part"
        if (Test-Path $partFile) { Remove-Item $partFile -Force -ErrorAction SilentlyContinue }
        Write-Info "正在下载：$($asset.name) ($downloadUrl)"
        try {
            Invoke-WebRequest -Uri $downloadUrl -OutFile $partFile -TimeoutSec 120 @proxyParams
            $digest = [string](Get-PropOrDefault $asset "digest" "")
            if ($digest -match '^sha256:([0-9a-fA-F]{64})$') {
                $expectedHash = $Matches[1]
                $actualHash = (Get-FileHash -Path $partFile -Algorithm SHA256).Hash
                if ($actualHash -ine $expectedHash) {
                    throw "SHA256 校验失败（期望 $expectedHash，实际 $actualHash）"
                }
                Write-Ok "SHA256 校验通过。"
            } else {
                Write-Warn "该 Release 未提供 SHA256 摘要，请自行确认下载源可信。"
            }
            Move-Item -Path $partFile -Destination $targetFile -Force
        } catch {
            if (Test-Path $partFile) { Remove-Item $partFile -Force -ErrorAction SilentlyContinue }
            throw
        }
        Write-Ok "下载完成：$targetFile"
        Start-Process -FilePath $targetFile -Wait
        return
    } catch {
        Write-Warn "自动下载 FlClash 失败：$($_.Exception.Message)"
    }

    # 第三级：兜底打开官方 Releases 页面引导手动下载
    Write-Host ""
    Write-Warn "当前环境无法直连 GitHub，已为你打开官方下载页。"
    Write-Host "请手动下载 *windows-amd64-setup.exe 后直接安装（或放入 installers\ 目录再重试）。" -ForegroundColor Yellow
    Start-Process $releasesPage
}

function Install-WingetPackage {
    param(
        [string]$DisplayName,
        [string]$PackageId,
        [string]$DetectCmd = "",
        [string[]]$DetectPaths = @(),
        [switch]$DryRun
    )
    $found = $false
    if ($DetectCmd -and (Get-Command $DetectCmd -ErrorAction SilentlyContinue)) {
        $found = $true
    }
    foreach ($p in $DetectPaths) {
        if ($p -and (Test-Path $p)) { $found = $true }
    }
    if ($found) {
        Write-Ok "检测到已安装 $DisplayName，跳过。"
        return
    }

    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Write-Warn "系统未检测到 winget，请手动安装 $DisplayName ($PackageId)。"
        return
    }

    if ($DryRun) {
        Write-Info "[DryRun] 将执行：winget install --id $PackageId -e"
        return
    }

    Write-Info "正在通过 winget 安装 $DisplayName ($PackageId)..."
    winget install --id $PackageId -e --accept-package-agreements --accept-source-agreements
}

Write-Host "=== 软件检测与安装 ===" -ForegroundColor Cyan

if ($config.apps.flclash) {
    Install-FlClash -Config $config -Root $root -DryRun:$DryRun
}
if ($config.apps.firefox) {
    Install-WingetPackage -DisplayName "Firefox" -PackageId "Mozilla.Firefox" -DetectPaths @(
        "$env:ProgramFiles\Mozilla Firefox\firefox.exe",
        "${env:ProgramFiles(x86)}\Mozilla Firefox\firefox.exe"
    ) -DryRun:$DryRun
}
if ($config.apps.cursor) {
    Install-WingetPackage -DisplayName "Cursor (Grok Build)" -PackageId "Anysphere.Cursor" -DetectPaths @(
        "$env:LOCALAPPDATA\Programs\cursor\Cursor.exe"
    ) -DryRun:$DryRun
}
if ($config.apps.nodejs) {
    Install-WingetPackage -DisplayName "Node.js LTS" -PackageId "OpenJS.NodeJS.LTS" -DetectCmd "node" -DryRun:$DryRun
}
if ($config.apps.git) {
    Install-WingetPackage -DisplayName "Git" -PackageId "Git.Git" -DetectCmd "git" -DryRun:$DryRun
}
if ($config.apps.claudeCode) {
    if (Get-Command claude -ErrorAction SilentlyContinue) {
        Write-Ok "检测到已安装 Claude Code CLI，跳过。"
    } elseif (Get-Command npm -ErrorAction SilentlyContinue) {
        if ($DryRun) {
            Write-Info "[DryRun] 将执行：npm install -g @anthropic-ai/claude-code"
        } else {
            Write-Info "正在安装 Claude Code CLI (@anthropic-ai/claude-code)..."
            npm install -g @anthropic-ai/claude-code
        }
    } else {
        Write-Warn "未检测到 npm，安装完 Node.js 后请重启终端再安装 Claude Code CLI。"
    }
}

Write-Ok "软件检测与安装流程结束。"
} finally {
    $kitMutex.ReleaseMutex()
    $kitMutex.Dispose()
}
