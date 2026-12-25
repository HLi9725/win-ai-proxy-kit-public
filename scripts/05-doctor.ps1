param(
    [string]$ConfigPath = "",
    [ValidateSet("all", "init", "flclash", "launchers", "global-env", "proxifier", "firefox")][string]$Scope = "all",
    [ValidateSet("", "auto", "follow", "subscription", "static")][string]$EffectiveIpMode = "",
    [string[]]$AiBrowsers = @()
)

. (Join-Path $PSScriptRoot "common.ps1")
$kitMutex = Enter-KitLock
try {
$root = Get-KitRoot

$config = $null
if ($Scope -ne "firefox" -or $ConfigPath) {
    $config = Get-KitConfig -ConfigPath $ConfigPath -AllowExample
}

$proxyHost = if ($config) { [string]$config.proxy.host } else { "127.0.0.1" }
$proxyPort = if ($config) { [int]$config.proxy.port } else { 7890 }
$proxyUrl = if ($config) { Get-ProxyUrl -Config $config } else { "http://127.0.0.1:7890" }
$noProxyExpected = if ($config) { Get-NoProxyString -Config $config } else { "localhost,127.0.0.1,::1" }

$script:CheckOk = 0
$script:CheckWarn = 0
$script:CheckErr = 0
function Report-Ok([string]$Msg)   { $script:CheckOk++;   Write-Ok $Msg }
function Report-Warn([string]$Msg) { $script:CheckWarn++; Write-Warn $Msg }
function Report-Err([string]$Msg)  { $script:CheckErr++;  Write-Err $Msg }

$titleMap = @{
    "all"        = "Windows AI 代理环境一键体检 (全量只读检查)"
    "init"       = "环境初始化结果自动校验"
    "flclash"    = "FlClash 覆写配置自动校验"
    "launchers"  = "模式 1（独立启动器）自动校验"
    "global-env" = "模式 2（全局环境变量）自动校验"
    "proxifier"  = "模式 3（Proxifier 规则）自动校验"
    "firefox"    = "Firefox 防 WebRTC 泄露自动校验"
}

Write-Host "==================================================" -ForegroundColor Cyan
Write-Host "  $($titleMap[$Scope])" -ForegroundColor Cyan
Write-Host "==================================================" -ForegroundColor Cyan

$script:PortOpen = $false
function Test-PortStep {
    param([switch]$Required)
    $script:PortOpen = Test-LocalPortOpen -HostName $proxyHost -Port $proxyPort
    if ($script:PortOpen) {
        Report-Ok "FlClash 本地端口 $proxyHost`:$proxyPort 监听正常"
    } elseif ($Required) {
        Report-Err "FlClash 本地端口 $proxyHost`:$proxyPort 未监听（请先启动 FlClash）"
    } else {
        Report-Warn "FlClash 本地端口 $proxyHost`:$proxyPort 未监听（请启动 FlClash 后再测试出网）"
    }
}

function Test-WinInetStep {
    $inet = Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -ErrorAction SilentlyContinue
    if (-not $inet) {
        Report-Warn "未能读取 Windows 系统代理设置"
        return
    }
    $proxyEnable = Get-PropOrDefault $inet "ProxyEnable" 0
    $proxyServer = [string](Get-PropOrDefault $inet "ProxyServer" "")
    $proxyOverride = [string](Get-PropOrDefault $inet "ProxyOverride" "")
    Write-Info "系统代理状态：ProxyEnable=$proxyEnable | ProxyServer 已设置=$([bool]$proxyServer)"
    $endpoints = @($proxyServer -split ';' | ForEach-Object { ($_.Trim() -replace '^\w+=','' -replace '^https?://','').TrimEnd('/') })
    $pointsToFlClash = $proxyEnable -eq 1 -and $endpoints -contains "$proxyHost`:$proxyPort"
    if (Get-PropOrDefault $inet 'AutoConfigURL' '') {
        Report-Warn "Windows 已配置自动代理脚本，请核对来源，工具不会修改现有 PAC。"
    }
    if ($pointsToFlClash -and -not $script:PortOpen) {
        Report-Warn "FlClash 未运行但 Windows 系统代理仍指向 $proxyHost`:$proxyPort，WorkBuddy 等可能无法联网。请关闭 FlClash 系统代理。"
    } elseif ($pointsToFlClash) {
        Report-Warn "Windows 系统代理仍指向 FlClash，默认直连模式请关闭该开关。"
    } elseif ($proxyEnable -eq 1) {
        Report-Warn "检测到其他系统代理，请核对原有网络策略。"
    } else {
        Report-Ok "Windows 手动系统代理未开启"
    }
    if (-not $pointsToFlClash -and $Scope -ne 'global-env') { return }
    $entries = @($proxyOverride -split ';' | ForEach-Object { $_.Trim() })
    $missingBypass = @()
    foreach ($ex in @(Get-WinInetBypassList -Config $config)) {
        if ($ex -and ($entries -notcontains $ex)) {
            $missingBypass += $ex
        }
    }
    if ($missingBypass.Count -eq 0) {
        Report-Ok "ProxyOverride 已包含内网与内置国内 AI 绕过域名"
    } else {
        Report-Warn "ProxyOverride 缺少以下绕过域名：$($missingBypass -join ', ')（仅高级模式 [4] 写入绕过列表）"
    }
}

function Test-WinHttpStep {
    $conn = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\Connections" -Name WinHttpSettings -ErrorAction SilentlyContinue
    $rawBytes = if ($conn) { [byte[]](Get-PropOrDefault $conn "WinHttpSettings" $null) } else { $null }
    $winHttpProxy = Get-WinHttpProxyString -Bytes $rawBytes
    if (-not $winHttpProxy) {
        Report-Ok "Windows 服务层代理（WinHTTP）为直连，无残留"
        return
    }
    $endpoints = @($winHttpProxy -split ';' | ForEach-Object { ($_.Trim() -replace '^\w+=','' -replace '^https?://','').TrimEnd('/') })
    if ($endpoints -contains "$proxyHost`:$proxyPort") {
        Report-Warn "检测到 Windows 服务层代理（WinHTTP）仍指向 $proxyHost`:$proxyPort，可能导致公司 VPN（如 FortiClient）及系统服务断连或卡死。请以管理员身份运行：netsh winhttp reset proxy"
    } else {
        Report-Warn "检测到 Windows 服务层代理（WinHTTP）已配置其他代理，请核对原有企业网络策略（如需重置可管理员运行 netsh winhttp reset proxy）。"
    }
}

function Test-GlobalEnvSummaryStep {
    $foundEnv = @()
    foreach ($scopeName in @("User", "Machine")) {
        foreach ($k in @("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "NODE_USE_ENV_PROXY")) {
            $v = [Environment]::GetEnvironmentVariable($k, $scopeName)
            if ($v) { $foundEnv += "${scopeName}::${k}=<已设置>" }
        }
    }
    if ($foundEnv.Count -gt 0) {
        Write-Info "已检测到的代理变量（仅显示变量名）"
        foreach ($scopeName in @("User", "Machine")) {
            foreach ($k in @("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY")) {
                $value = [Environment]::GetEnvironmentVariable($k, $scopeName)
                if ($value -and $value.TrimEnd('/') -eq $proxyUrl) {
                    Report-Warn "$scopeName 级 $k 指向 FlClash。关闭后 WorkBuddy 等可能受影响，请检查旧部署或第三方配置。"
                }
            }
        }
        foreach ($line in $foundEnv) { Write-Host "  $line" }
        if (-not $script:PortOpen) {
            $staleEnv = @()
            foreach ($k in @("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY")) {
                $v = [Environment]::GetEnvironmentVariable($k, "User")
                if ($v -ceq $proxyUrl) { $staleEnv += $k }
            }
            if ($staleEnv.Count -gt 0) {
                Report-Warn "FlClash 未运行但存在指向 $proxyUrl 的全局代理环境变量（$($staleEnv -join ', ')），读取代理变量且未绕过的应用可能报 ECONNREFUSED $proxyHost`:$proxyPort（请启动 FlClash 或切回模式 1）"
            }
        }
    } else {
        Write-Info "当前无全局代理环境变量（模式 1 独立启动器 / 模式 3 Proxifier）"
    }
}

function Test-GlobalEnvExactStep {
    $expected = [ordered]@{
        "HTTP_PROXY"         = $proxyUrl
        "HTTPS_PROXY"        = $proxyUrl
        "ALL_PROXY"          = $proxyUrl
        "NO_PROXY"           = $noProxyExpected
        "NODE_USE_ENV_PROXY" = "1"
    }
    $bad = @()
    foreach ($k in $expected.Keys) {
        $actual = [Environment]::GetEnvironmentVariable($k, "User")
        if ($actual -cne $expected[$k]) {
            $bad += $k
        }
    }
    if ($bad.Count -eq 0) {
        Report-Ok "5 个 User 级全局代理环境变量均已按配置写入（请重启已打开的软件和终端生效）"
    } else {
        Report-Err "以下 User 级环境变量未生效或与配置不一致：$($bad -join ', ')"
    }
}

function Test-MutualExclusionNoGlobalEnvStep {
    $stillSet = @()
    foreach ($k in @("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY")) {
        $v = [Environment]::GetEnvironmentVariable($k, "User")
        if ($v) { $stillSet += $k }
    }
    if ($stillSet.Count -eq 0) {
        Report-Ok "互斥检查通过：无残留 User 级全局代理环境变量"
    } else {
        Report-Warn "检测到仍存在 User 级全局代理环境变量：$($stillSet -join ', ')（可能与当前模式叠加）"
    }
}

function Show-RouteCheckHint {
    if (-not $script:PortOpen) { return }
    Write-Info "默认 IP 查询站点走直连，无法据此推断 AI 出口。请在 FlClash 连接页核对指定应用。"
}

function Test-AiProcessLeaksStep {
    Write-Info "检查运行中的 AI 进程是否存在绕过 $proxyPort 的直连外网连接..."
    $aiProcs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -match "^(claude|Grok Bot|GrokBot|Cursor|Antigravity|Muse|ChatGPT|codex)"
    })
    if ($aiProcs.Count -eq 0) {
        Write-Info "当前无运行中的 AI 桌面进程。"
        return
    }
    $pids = @($aiProcs.Id)
    $conns = @(Get-NetTCPConnection -ErrorAction SilentlyContinue | Where-Object {
        $pids -contains $_.OwningProcess -and $_.State -eq "Established"
    })
    $direct = @($conns | Where-Object {
        $_.RemoteAddress -ne "127.0.0.1" -and
        $_.RemoteAddress -ne "::1" -and
        $_.RemoteAddress -notmatch "^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[0-1])\.|fe80:)"
    })
    $proxied = @($conns | Where-Object { $_.RemoteAddress -eq "127.0.0.1" -and $_.RemotePort -eq $proxyPort })
    Write-Info "活跃连接统计：经 FlClash ($proxyPort) = $($proxied.Count) 条 | 疑似直连公网 = $($direct.Count) 条"
    if ($direct.Count -gt 0) {
        Report-Warn "发现 $($direct.Count) 条疑似绕过代理的直连公网连接："
        $direct | ForEach-Object {
            $conn = $_
            $pName = ($aiProcs | Where-Object { $_.Id -eq $conn.OwningProcess } | Select-Object -First 1).ProcessName
            Write-Host "  PID=$($conn.OwningProcess) ($pName) -> $($conn.RemoteAddress):$($conn.RemotePort)" -ForegroundColor Yellow
        }
    } else {
        Report-Ok "未发现运行中 AI 进程直连公网！"
    }
}

function Test-AiBrowserLeaksStep {
    $flclashCfg = Get-PropOrDefault $config "flclash" $null
    $cfgBrowsers = if ($AiBrowsers.Count -gt 0) {
        $AiBrowsers
    } else {
        $hasAiBrowsersProp = ($null -ne $flclashCfg) -and ($null -ne $flclashCfg.PSObject.Properties["aiBrowsers"])
        if ($hasAiBrowsersProp -and (Test-AdvancedRouting $flclashCfg)) { @($flclashCfg.aiBrowsers) } else { @() }
    }
    $browserProcNames = New-Object System.Collections.Generic.List[string]
    foreach ($b in $cfgBrowsers) {
        foreach ($tok in (([string]$b) -split '[,，、;\s]+')) {
            $t = $tok.Trim().ToLowerInvariant()
            if ($t -eq "none") { return }
            switch ($t) {
                "firefox"      { $bn = "firefox" }
                "firefox.exe"  { $bn = "firefox" }
                "chrome"       { $bn = "chrome" }
                "chrome.exe"   { $bn = "chrome" }
                "edge"         { $bn = "msedge" }
                "msedge"       { $bn = "msedge" }
                "msedge.exe"   { $bn = "msedge" }
                "ie"           { $bn = "iexplore" }
                "iexplore"     { $bn = "iexplore" }
                "iexplore.exe" { $bn = "iexplore" }
                default        { $bn = "" }
            }
            if ($bn -and -not $browserProcNames.Contains($bn)) { $browserProcNames.Add($bn) }
        }
    }
    if ($browserProcNames.Count -eq 0) { return }
    $runBrowsers = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $browserProcNames -contains $_.ProcessName })
    if ($runBrowsers.Count -eq 0) { return }
    $bPids = @($runBrowsers.Id)
    $bConns = @(Get-NetTCPConnection -ErrorAction SilentlyContinue | Where-Object {
        $bPids -contains $_.OwningProcess -and $_.State -eq "Established"
    })
    $bDirect = @($bConns | Where-Object {
        $_.RemoteAddress -ne "127.0.0.1" -and
        $_.RemoteAddress -ne "::1" -and
        $_.RemoteAddress -notmatch "^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[0-1])\.|fe80:)"
    })
    $bProxied = @($bConns | Where-Object { $_.RemoteAddress -eq "127.0.0.1" -and $_.RemotePort -eq $proxyPort })
    if ($bDirect.Count -gt 0) {
        $bNames = (($runBrowsers | Select-Object -ExpandProperty ProcessName -Unique) -join ", ")
        Report-Warn "AI 专用浏览器 ($bNames) 存在 $($bDirect.Count) 条疑似直连公网连接，请在 FlClash 连接页核对目标 AI 域名。"
    } elseif ($bProxied.Count -gt 0) {
        Report-Ok "运行中的 AI 专用浏览器连接均经由 FlClash ($proxyPort)（$($bProxied.Count) 条）"
    }
}

function Test-FirefoxWebRtcStep {
    param([switch]$Strict)
    $ffRoot = Join-Path $env:APPDATA "Mozilla\Firefox\Profiles"
    if (-not (Test-Path $ffRoot)) {
        if ($Strict) {
            Report-Warn "未找到 Firefox 配置目录（请先安装并至少启动一次 Firefox）"
        } else {
            Write-Info "未检测到 Firefox 配置目录。"
        }
        return
    }
    $ffProfiles = @(Get-ChildItem -Path $ffRoot -Directory -ErrorAction SilentlyContinue)
    if ($ffProfiles.Count -eq 0) {
        if ($Strict) { Report-Warn "Firefox Profiles 目录为空" }
        return
    }
    $protected = 0
    foreach ($d in $ffProfiles) {
        $ujs = Join-Path $d.FullName "user.js"
        if ((Test-Path $ujs) -and ((Get-WebRtcState ([IO.File]::ReadAllText($ujs))) -eq 'false')) {
            $protected++
        }
    }
    if ($protected -eq $ffProfiles.Count) {
        Report-Ok "Firefox 防 WebRTC 泄露已生效：$protected/$($ffProfiles.Count) 个配置目录已保护"
    } else {
        Report-Warn "Firefox 防 WebRTC 泄露未全覆盖：$protected/$($ffProfiles.Count) 个配置目录已保护"
    }
}

function Test-FlClashOverrideStep {
    try {
        $status = @{}
        $verify = @{ConfigPath=$ConfigPath; VerificationStatus=$status; VerifyExisting=$true; IpMode=$EffectiveIpMode; AiBrowsers=$AiBrowsers}
        & (Join-Path $PSScriptRoot '02-flclash.ps1') @verify
        if ($status.SyntaxChecked) {
            Report-Ok 'FlClash 覆写脚本已生成，模式、配置、PAC 及语法校验通过。'
        } else {
            Report-Warn '覆写文件和 PAC 内容与配置一致。未安装 Node.js，已跳过 JS 和 PAC 语法校验。'
        }
    } catch {
        $message = $_.Exception.Message
        if ($Scope -eq 'all' -and $message -match '覆写内容与当前|覆写文件缺失') {
            $message += '。若上次在菜单 [2] 临时选择了其他出口或浏览器，请同步修改配置或按当前配置重新生成。'
        }
        Report-Err "FlClash 覆写校验未通过：$message"
    }
}

function Test-CodexCommandStep {
    $cmd = Join-Path $env:LOCALAPPDATA 'GrokBotLauncher\codex-proxy.cmd'
    if (-not [IO.File]::Exists($cmd)) {
        if ($Scope -eq 'all') {
            # 卸载或回滚后的空目录不代表已安装模式 1。
            $folder = Split-Path $cmd -Parent
            $desktop = [Environment]::GetFolderPath("Desktop")
            $found = $false
            foreach ($name in $script:KitLauncherFiles) {
                if ([IO.File]::Exists((Join-Path $folder $name))) { $found = $true; break }
            }
            if ($desktop -and -not $found) {
                foreach ($name in $script:KitDesktopEntries) {
                    if ([IO.File]::Exists((Join-Path $desktop $name))) { $found = $true; break }
                }
            }
            if (-not $found) {
                Write-Info '未启用模式 1 启动器，跳过 Codex 启动器校验。'
                return
            }
        }
        Report-Err '缺少 Codex CLI 启动器'
        return
    }
    $expected = Get-CodexCommand $proxyUrl $noProxyExpected
    if (-not [string]::Equals([IO.File]::ReadAllText($cmd), $expected, [StringComparison]::Ordinal)) {
        Report-Err 'Codex CLI 启动器为空、内容损坏或代理配置已过期，请检查菜单 [3]。'
        return
    }
    $cli = Get-Command codex.exe,codex.cmd -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $npmCmd = Join-Path $env:APPDATA 'npm\codex.cmd'
    if ($cli -and [IO.File]::Exists($cli.Source) -and (Get-Item -LiteralPath $cli.Source).Length -gt 0) {
        Report-Ok 'Codex CLI 启动器匹配，已从 PATH 找到命令。'
    } elseif ([IO.File]::Exists($npmCmd) -and (Get-Item -LiteralPath $npmCmd).Length -gt 0) {
        Report-Ok 'Codex CLI 启动器匹配，已找到 npm 备用命令。'
    } else { Report-Warn 'Codex 启动器配置匹配，但 PATH 和 npm 目录未找到可用 CLI。' }
}

function Test-LaunchersStep {
    $settingsPath = Join-Path $env:USERPROFILE ".claude\settings.json"
    if (Test-Path $settingsPath) {
        try {
            $sObj = [IO.File]::ReadAllText($settingsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
            $envNode = Get-PropOrDefault $sObj "env" $null
            $httpVal = [string](Get-PropOrDefault $envNode "HTTP_PROXY" "")
            if ($httpVal -ceq $proxyUrl) {
                Report-Ok "Claude Code 配置已生效：$settingsPath"
            } else {
                Report-Warn "Claude Code 配置中的 HTTP_PROXY 未指向 $proxyUrl"
            }
        } catch {
            Report-Warn "解析 Claude Code 配置失败：$settingsPath"
        }
    } else {
        Report-Warn "未找到 Claude Code 配置文件：$settingsPath"
    }

    $profilePath = $PROFILE
    if ($profilePath -and (Test-Path $profilePath)) {
        $pText = [IO.File]::ReadAllText($profilePath, [Text.Encoding]::UTF8)
        if ($pText -match "win-ai-proxy-kit claude" -or $pText -match "function\s+claude\s*\{") {
            Report-Ok "PowerShell Profile claude 作用域函数已就绪"
        } else {
            Report-Warn "PowerShell Profile 中未检测到 claude 作用域函数"
        }
    } else {
        Report-Warn "未找到 PowerShell Profile：$profilePath"
    }

    $claudeCmd = Join-Path $env:LOCALAPPDATA "GrokBotLauncher\claude-proxy.cmd"
    if (Test-Path $claudeCmd) {
        Report-Ok "CMD 辅助脚本已生成：$claudeCmd"
    } else {
        Report-Err "未找到 CMD 辅助脚本：$claudeCmd"
    }

    Test-CodexCommandStep

    $desktop = [Environment]::GetFolderPath("Desktop")
    if ($desktop -and (Test-Path $desktop)) {
        $shortcuts = @(Get-ChildItem -Path $desktop -File -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -like "*(代理启动).lnk" -or $_.Name -eq "Antigravity-Clash.cmd"
        })
        Write-Info "桌面代理启动器数量：$($shortcuts.Count) 个"
    }
}

function Test-ProxifierStep {
    $ppxPath = Join-Path $root "output\FlClash-AI.ppx"
    if (-not (Test-Path $ppxPath)) {
        Report-Err "未找到 Proxifier 规则文件：$ppxPath"
    } else {
        try {
            [xml]$doc = [IO.File]::ReadAllText($ppxPath, [Text.Encoding]::UTF8)
            $firstRule = $doc.ProxifierProfile.RuleList.Rule | Select-Object -First 1
            if ($firstRule -and [string]$firstRule.Name -eq "FlClash Anti-Loop") {
                Report-Ok "Proxifier 规则文件校验通过（XML 合法且首条为 FlClash Anti-Loop）：$ppxPath"
            } else {
                Report-Warn "Proxifier 规则文件已生成，但首条规则不是 FlClash Anti-Loop，请检查：$ppxPath"
            }
        } catch {
            Report-Err "Proxifier 规则文件 XML 解析失败：$($_.Exception.Message)"
        }
    }

    $proxifierPaths = @(
        "${env:ProgramFiles(x86)}\Proxifier\Proxifier.exe",
        "$env:ProgramFiles\Proxifier\Proxifier.exe"
    )
    $exe = $proxifierPaths | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($exe) {
        $running = $null -ne (Get-Process -Name "Proxifier" -ErrorAction SilentlyContinue | Select-Object -First 1)
        if ($running) {
            Report-Ok "Proxifier 已安装并正在运行"
        } else {
            Report-Warn "Proxifier 已安装但当前未运行（导入 .ppx 后请保持运行）"
        }
    } else {
        Report-Warn "尚未检测到 Proxifier 安装（安装完成后双击 .ppx 导入即可）"
    }
}

function Test-InitStep {
    $hasFlClash = (Test-FlClashConfigured) -or
        (Test-Path "C:\Program Files\FlClash\FlClash.exe") -or
        (Test-Path "$env:LOCALAPPDATA\Programs\FlClash\FlClash.exe") -or
        ($null -ne (Get-Process -Name "FlClash" -ErrorAction SilentlyContinue | Select-Object -First 1))
    if ($hasFlClash) {
        Report-Ok "FlClash 已安装或已有配置"
    } else {
        Report-Warn "未检测到 FlClash 安装或配置"
    }
    $checks = @(
        @{ Name = "Node.js"; Ok = [bool](Get-Command node -ErrorAction SilentlyContinue) },
        @{ Name = "Git"; Ok = [bool](Get-Command git -ErrorAction SilentlyContinue) },
        @{ Name = "Claude CLI"; Ok = [bool](Get-Command claude -ErrorAction SilentlyContinue) }
    )
    foreach ($c in $checks) {
        if ($c.Ok) { Report-Ok "已检测到 $($c.Name)" }
        else { Report-Warn "未检测到 $($c.Name)" }
    }
    Test-FirefoxWebRtcStep -Strict
}

switch ($Scope) {
    "all" {
        Test-FlClashOverrideStep
        Test-CodexCommandStep
        Test-PortStep
        Test-WinInetStep
        Test-WinHttpStep
        Test-GlobalEnvSummaryStep
        Show-RouteCheckHint
        Test-AiProcessLeaksStep
        Test-AiBrowserLeaksStep
        Test-FirefoxWebRtcStep
    }
    "init" {
        Test-InitStep
    }
    "flclash" {
        Test-FlClashOverrideStep
        Test-PortStep
        Test-WinInetStep
        Test-WinHttpStep
        Show-RouteCheckHint
        Test-AiBrowserLeaksStep
    }
    "global-env" {
        Test-GlobalEnvExactStep
        Test-PortStep
        Test-WinInetStep
        Test-WinHttpStep
        Show-RouteCheckHint
        Test-AiProcessLeaksStep
    }
    "launchers" {
        Test-PortStep
        Test-WinInetStep
        Test-WinHttpStep
        Test-GlobalEnvSummaryStep
        Test-MutualExclusionNoGlobalEnvStep
        Test-LaunchersStep
    }
    "proxifier" {
        Test-MutualExclusionNoGlobalEnvStep
        Test-ProxifierStep
        Test-PortStep
        Test-WinInetStep
        Test-WinHttpStep
    }
    "firefox" {
        Test-FirefoxWebRtcStep -Strict
    }
}

Write-Host "--------------------------------------------------" -ForegroundColor Cyan
if ($script:CheckErr -gt 0) {
    Write-Err "校验未通过（错误 $($script:CheckErr) 项，警告 $($script:CheckWarn) 项，通过 $($script:CheckOk) 项）"
} elseif ($script:CheckWarn -gt 0) {
    Write-Warn "校验完成（通过 $($script:CheckOk) 项，警告 $($script:CheckWarn) 项，请按提示确认）"
} else {
    Write-Ok "校验通过（通过 $($script:CheckOk) 项）"
}
Write-Host "==================================================" -ForegroundColor Cyan
} finally {
    $kitMutex.ReleaseMutex()
    $kitMutex.Dispose()
}
