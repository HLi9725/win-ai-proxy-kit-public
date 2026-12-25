param(
    [string]$ConfigPath = ""
)

. (Join-Path $PSScriptRoot "common.ps1")
$config = Get-KitConfig -ConfigPath $ConfigPath -AllowExample

$proxyHost = [string]$config.proxy.host
$proxyPort = [int]$config.proxy.port
$proxyUrl = Get-ProxyUrl -Config $config

Write-Host "==================================================" -ForegroundColor Cyan
Write-Host "  Windows AI 代理环境一键体检 (只读检查)" -ForegroundColor Cyan
Write-Host "==================================================" -ForegroundColor Cyan

# 1. 本地代理端口
$portOpen = Test-LocalPortOpen -HostName $proxyHost -Port $proxyPort
if ($portOpen) {
    Write-Ok "FlClash 本地端口 $proxyHost`:$proxyPort 监听正常"
} else {
    Write-Err "FlClash 本地端口 $proxyHost`:$proxyPort 未监听（请先启动 FlClash）"
}

# 2. WinINET 系统代理
$inet = Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -ErrorAction SilentlyContinue
if ($inet) {
    $proxyEnable = Get-PropOrDefault $inet "ProxyEnable" 0
    $proxyServer = [string](Get-PropOrDefault $inet "ProxyServer" "")
    $proxyOverride = [string](Get-PropOrDefault $inet "ProxyOverride" "")
    Write-Info "系统代理状态：ProxyEnable=$proxyEnable | ProxyServer 已设置=$([bool]$proxyServer)"
    $pointsToFlClash = ($proxyEnable -eq 1) -and ($proxyServer -match "(?::|=)$proxyPort(\D|$)")
    if (-not $pointsToFlClash) {
        Write-Warn "Windows 系统代理未启用或未指向 $proxyHost`:$proxyPort，依赖系统代理的浏览器流量可能不会进入 FlClash（请开启 FlClash 系统代理）"
    } else {
        Write-Ok "Windows 系统代理已指向 $proxyHost`:$proxyPort"
    }
    $missingBypass = @()
    foreach ($ex in @(Get-PropOrDefault $config.proxy "winInetBypassExtra" @())) {
        if ($ex -and ($proxyOverride -notlike "*$ex*")) {
            $missingBypass += $ex
        }
    }
    if ($missingBypass.Count -eq 0) {
        Write-Ok "ProxyOverride 已包含配置的内网绕过域名"
    } else {
        Write-Warn "ProxyOverride 缺少以下内网绕过域名：$($missingBypass -join ', ')"
    }
}

# 3. User / Machine 全局代理环境变量
$foundEnv = @()
foreach ($scope in @("User", "Machine")) {
    foreach ($k in @("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "NODE_USE_ENV_PROXY")) {
        $v = [Environment]::GetEnvironmentVariable($k, $scope)
        if ($v) { $foundEnv += "${scope}::${k}=<已设置>" }
    }
}
if ($foundEnv.Count -gt 0) {
    Write-Info "当前全局代理环境变量（模式 2）："
    foreach ($line in $foundEnv) { Write-Host "  $line" }
} else {
    Write-Info "当前无全局代理环境变量（模式 1 独立启动器 / 模式 3 Proxifier）"
}

# 4. 出口 IP 校验
if ($portOpen -and (Get-Command curl.exe -ErrorAction SilentlyContinue)) {
    try {
        $resp = & curl.exe -s -x $proxyUrl --max-time 8 "https://ipinfo.io/json"
        if ($resp) {
            $info = $resp | ConvertFrom-Json
            $ip = [string]$info.ip
            $expectedList = @(Get-PropOrDefault $config "expectedExitIps" @() | Where-Object { $_ })
            if ($expectedList.Count -eq 0) {
                Write-Ok "动态出口 IP 连通正常：$ip ($($info.country) $($info.region) | $($info.org))（未限定固定 IP）"
            } elseif ($expectedList -contains $ip) {
                Write-Ok "静态固定出口 IP 符合预期：$ip ($($info.country) $($info.region) | $($info.org))"
            } else {
                Write-Warn "代理出口 IP ($ip) 不在预期列表 ($($expectedList -join ', ')) 中"
            }
        } else {
            Write-Warn "出口 IP 查询返回为空（请检查机场节点或网络）"
        }
    } catch {
        Write-Warn "出口 IP 查询失败：$($_.Exception.Message)"
    }
}

# 5. 运行中的 AI 进程 TCP 直连检查
Write-Info "检查运行中的 AI 进程是否存在绕过 $proxyPort 的直连外网连接..."
$aiProcs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessName -match "^(claude|Grok Bot|GrokBot|Cursor|Antigravity|Muse|ChatGPT|codex)"
})
if ($aiProcs.Count -eq 0) {
    Write-Info "当前无运行中的 AI 桌面进程。"
} else {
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
        Write-Warn "发现疑似绕过代理的直连公网连接："
        $direct | ForEach-Object {
            $conn = $_
            $pName = ($aiProcs | Where-Object { $_.Id -eq $conn.OwningProcess } | Select-Object -First 1).ProcessName
            Write-Host "  PID=$($conn.OwningProcess) ($pName) -> $($conn.RemoteAddress):$($conn.RemotePort)" -ForegroundColor Yellow
        }
    } else {
        Write-Ok "未发现运行中 AI 进程直连公网！"
    }
}

# 5b. 已配置的 AI 专用浏览器代理接管状态检查
$flclashCfg = Get-PropOrDefault $config "flclash" $null
$hasAiBrowsersProp = ($null -ne $flclashCfg) -and ($null -ne $flclashCfg.PSObject.Properties["aiBrowsers"])
$cfgBrowsers = if ($hasAiBrowsersProp) { @($flclashCfg.aiBrowsers) } else { @("firefox") }
$browserProcNames = New-Object System.Collections.Generic.List[string]
foreach ($b in $cfgBrowsers) {
    foreach ($tok in (([string]$b) -split '[,，、;\s]+')) {
        $t = $tok.Trim().ToLowerInvariant()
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
if ($browserProcNames.Count -gt 0) {
    $runBrowsers = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $browserProcNames -contains $_.ProcessName })
    if ($runBrowsers.Count -gt 0) {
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
            Write-Warn "AI 专用浏览器 ($bNames) 存在 $($bDirect.Count) 条疑似直连公网连接，请检查 FlClash 系统代理及浏览器「使用系统代理设置」，并在该浏览器打开 https://ipinfo.io/json 或 https://ping0.cc 验证实际出口 IP。"
        } elseif ($bProxied.Count -gt 0) {
            Write-Ok "运行中的 AI 专用浏览器连接均经由 FlClash ($proxyPort)（$($bProxied.Count) 条）"
        }
    }
}

# 6. Firefox WebRTC 防泄露状态
$ffRoot = Join-Path $env:APPDATA "Mozilla\Firefox\Profiles"
if (Test-Path $ffRoot) {
    $ffProfiles = @(Get-ChildItem -Path $ffRoot -Directory -ErrorAction SilentlyContinue)
    $protected = 0
    foreach ($d in $ffProfiles) {
        $ujs = Join-Path $d.FullName "user.js"
        if ((Test-Path $ujs) -and ((Get-WebRtcState ([IO.File]::ReadAllText($ujs))) -eq 'false')) {
            $protected++
        }
    }
    Write-Info "Firefox 配置目录：$($ffProfiles.Count) 个，已写入 user.js 防泄露：$protected 个"
}

Write-Host "==================================================" -ForegroundColor Cyan
