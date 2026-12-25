param(
    [string]$ConfigPath = "",
    [switch]$DryRun,
    [switch]$NoClipboard,
    [switch]$SkipIfConfigured,
    [ValidateSet("", "auto", "follow", "subscription", "static")][string]$IpMode = "",
    [string[]]$AiBrowsers = @(),
    [switch]$NonInteractive,
    [switch]$SkipVerify
)

. (Join-Path $PSScriptRoot "common.ps1")
$root = Get-KitRoot

function Test-ValidResidentialProxy {
    param($ProxyItem)
    if ($null -eq $ProxyItem) { return $false }
    $server = ([string](Get-PropOrDefault $ProxyItem "server" "")).Trim()
    $username = ([string](Get-PropOrDefault $ProxyItem "username" "")).Trim()
    $password = ([string](Get-PropOrDefault $ProxyItem "password" "")).Trim()
    if (-not $server -or -not $username -or -not $password) { return $false }
    # RFC 5737 文档测试网段及示例占位域名视为无效地址
    if ($server -match '^(203\.0\.113|198\.51\.100|192\.0\.2)\.') { return $false }
    if ($server -match '^(YOUR_|这里填)' -or $server -match '(^|\.)example\.(com|org|net)$') { return $false }
    if ($username -match '^(YOUR_|这里填)' -or $password -match '^(YOUR_|这里填)') { return $false }
    $portRaw = Get-PropOrDefault $ProxyItem "port" 0
    if ("$portRaw" -notmatch '^\d+$') { return $false }
    $portNum = [int]$portRaw
    if ($portNum -lt 1 -or $portNum -gt 65535) { return $false }
    return $true
}

function Resolve-AiBrowserProcesses {
    param([object[]]$Items)
    $list = New-Object System.Collections.Generic.List[string]
    $hasNone = $false
    foreach ($item in @($Items)) {
        if ($null -eq $item) { continue }
        $parts = ([string]$item) -split '[,，、;\s]+'
        foreach ($part in $parts) {
            $token = $part.Trim().ToLowerInvariant()
            if (-not $token) { continue }
            switch ($token) {
                "none"         { $hasNone = $true; continue }
                "firefox"      { $proc = "firefox.exe" }
                "firefox.exe"  { $proc = "firefox.exe" }
                "chrome"       { $proc = "chrome.exe" }
                "chrome.exe"   { $proc = "chrome.exe" }
                "edge"         { $proc = "msedge.exe" }
                "msedge"       { $proc = "msedge.exe" }
                "msedge.exe"   { $proc = "msedge.exe" }
                "ie"           { $proc = "iexplore.exe" }
                "iexplore"     { $proc = "iexplore.exe" }
                "iexplore.exe" { $proc = "iexplore.exe" }
                default        { throw "不支持的 aiBrowsers 选项：$token（仅支持 firefox / chrome / edge / ie / none）" }
            }
            if ($token -ne "none" -and -not $list.Contains($proc)) {
                $list.Add($proc)
            }
        }
    }
    if ($hasNone -and $list.Count -gt 0) {
        throw "aiBrowsers 选项冲突：不能同时选择 none（不指定）与其他浏览器（$($list -join ', ')）"
    }
    if ($hasNone) { return @() }
    return [string[]]$list.ToArray()
}

if ($SkipIfConfigured -and -not $DryRun -and (Test-FlClashConfigured)) {
    Write-Ok "检测到本机已存在 FlClash 配置（$env:APPDATA\com.follow\clash），跳过重复配置；如需生成或更新覆写脚本请选菜单 [2]。"
    return
}

$tplPath = Join-Path $root "templates\flclash-override.js.tpl"
if (-not (Test-Path $tplPath)) {
    throw "未找到模板文件：$tplPath"
}

# 除显式 static 模式外，均允许在无 config.local.json 时回退到 config.example.json（进入 static 分支后仍会严格校验）
$allowExample = [bool]$DryRun -or ($IpMode -ne "static")
$config = Get-KitConfig -ConfigPath $ConfigPath -AllowExample:$allowExample

$flclashCfg = Get-PropOrDefault $config "flclash" $null
$proxyCfg = Get-PropOrDefault $config "proxy" $null
$rawResidential = Get-PropOrDefault $config "residentialProxies" @()
$enabledProxies = @($rawResidential | Where-Object { $_ -and ((Get-PropOrDefault $_ "enabled" $true) -ne $false) })
$validEnabledProxies = @($enabledProxies | Where-Object { Test-ValidResidentialProxy $_ })

$configIpMode = [string](Get-PropOrDefault $flclashCfg "ipMode" "auto")
if ($configIpMode -cnotin @("auto", "follow", "subscription", "static")) {
    throw "不支持的 flclash.ipMode：$configIpMode（仅支持 auto / follow / subscription / static）"
}

$chosenMode = $IpMode
if (-not $chosenMode) {
    if (-not $DryRun -and -not $NonInteractive -and -not $NoClipboard -and -not [Console]::IsInputRedirected) {
        Write-Host ""
        Write-Host "请选择 FlClash 出口模式：" -ForegroundColor Cyan
        Write-Host "  [1] 跟随当前机场节点（follow：使用 FlClash 当前选择的节点，无需额外配置）"
        Write-Host "  [2] AI 独立选择节点（subscription，推荐：在「AI专属出口」组自选节点）"
        Write-Host "  [3] 静态住宅 IP（static：机场中转 + 住宅代理链式落地，需住宅代理账密）"
        $pick = Read-Host "请输入 1 / 2 / 3（直接回车则按配置 ipMode=$configIpMode 决定）"
        switch ($pick.Trim()) {
            "1" { $chosenMode = "follow" }
            "2" { $chosenMode = "subscription" }
            "3" { $chosenMode = "static" }
            default { $chosenMode = $configIpMode }
        }
    } else {
        $chosenMode = $configIpMode
    }
}

$usingExample = (-not $ConfigPath) -and (-not (Test-Path (Join-Path $root "config.local.json")))
$effectiveMode = if ($chosenMode -eq "auto") {
    if (-not $usingExample -and $validEnabledProxies.Count -gt 0) { "static" }
    else { "subscription" }
} else {
    $chosenMode
}

$hasResidential = ($effectiveMode -eq "static")
$proxyBlocks = New-Object System.Collections.Generic.List[string]
$proxyNames = New-Object System.Collections.Generic.List[string]

if ($hasResidential) {
    $proxiesToInject = @(if ($chosenMode -eq "auto") { $validEnabledProxies } else { $enabledProxies })
    if ($chosenMode -eq "auto" -and $enabledProxies.Count -gt $validEnabledProxies.Count) {
        $skippedNames = @(
            $enabledProxies |
                Where-Object { -not (Test-ValidResidentialProxy $_) } |
                ForEach-Object { [string](Get-PropOrDefault $_ "name" "<未命名>") }
        )
        Write-Warn "auto 模式已跳过无效或占位静态住宅节点：$($skippedNames -join ', ')，仅使用 $($validEnabledProxies.Count) 个有效节点。"
    }
    if ($proxiesToInject.Count -eq 0) {
        throw "当前选择了「静态住宅 IP」模式，但 config 中没有启用的 residentialProxies 节点。请先填入节点或改用 -IpMode subscription / follow。"
    }
    if (-not $DryRun -and $usingExample) {
        throw "「静态住宅 IP」模式需要私有配置 config.local.json，请先复制 config.example.json 为 config.local.json 并填入真实账号密码。"
    }
    foreach ($p in $proxiesToInject) {
        $portRaw = Get-PropOrDefault $p "port" 0
        if ("$portRaw" -notmatch '^\d+$') {
            throw "静态住宅节点 $(Get-PropOrDefault $p 'name' '<未命名>') 端口无效：$portRaw"
        }
        $portNum = [int]$portRaw
        if ($portNum -lt 1 -or $portNum -gt 65535) {
            throw "静态住宅节点 $(Get-PropOrDefault $p 'name' '<未命名>') 端口无效：$portNum"
        }
        if (-not $DryRun -and -not (Test-ValidResidentialProxy $p)) {
            throw "静态住宅节点 $(Get-PropOrDefault $p 'name' '<未命名>') 包含占位地址或无效凭据，请填入真实服务器 IP/域名、账号和密码后再启用 static 模式。"
        }

        $nameJson = ConvertTo-JsString ([string](Get-PropOrDefault $p "name" "静态住宅节点"))
        $typeJson = ConvertTo-JsString ([string](Get-PropOrDefault $p "type" "socks5"))
        $serverJson = ConvertTo-JsString ([string](Get-PropOrDefault $p "server" ""))
        $userJson = ConvertTo-JsString ([string](Get-PropOrDefault $p "username" ""))
        $passJson = ConvertTo-JsString ([string](Get-PropOrDefault $p "password" ""))
        $udpStr = if ((Get-PropOrDefault $p "udp" $true) -eq $false) { "false" } else { "true" }

        $proxyNames.Add($nameJson)
        $block = @"
    {
      name: $nameJson,
      type: $typeJson,
      server: $serverJson,
      port: $portNum,
      username: $userJson,
      password: $passJson,
      udp: $udpStr,
      "dialer-proxy": proxy,
    },
"@
        $proxyBlocks.Add($block)
    }
    Write-Info "FlClash 生成模式：静态住宅 IP（链式节点数：$($proxiesToInject.Count)，策略组：美国住宅出口）"
} elseif ($effectiveMode -eq "follow") {
    Write-Info "FlClash 生成模式：跟随当前机场节点（不注入 SOCKS5 节点，不新建额外策略组）"
} else {
    Write-Info "FlClash 生成模式：AI 独立选择节点（不注入 SOCKS5 节点，策略组：AI专属出口）"
}

$hasAiBrowsersProp = ($null -ne $flclashCfg) -and ($null -ne $flclashCfg.PSObject.Properties["aiBrowsers"])
$configBrowsersRaw = if ($hasAiBrowsersProp) { @($flclashCfg.aiBrowsers) } else { @("firefox") }
$aiBrowserProcesses = @()
if ($AiBrowsers.Count -gt 0) {
    $aiBrowserProcesses = @(Resolve-AiBrowserProcesses -Items $AiBrowsers)
} elseif (-not $DryRun -and -not $NonInteractive -and -not $NoClipboard -and -not [Console]::IsInputRedirected) {
    while ($true) {
        Write-Host ""
        Write-Host "请选择全流量走 AI 出口的专用浏览器（可多选，逗号分隔，如 1,2）：" -ForegroundColor Cyan
        Write-Host "  [1] Firefox (firefox.exe)（默认，初始化自动防 WebRTC 泄露）"
        Write-Host "  [2] Chrome (chrome.exe)"
        Write-Host "  [3] Edge (msedge.exe)"
        Write-Host "  [4] 不指定专用浏览器（所有浏览器按域名分流 + 保留机场规则）"
        $bPick = Read-Host "请输入编号（直接回车则按配置默认）"
        $candidateInputs = if ($bPick.Trim()) {
            $mapped = @()
            foreach ($tok in ($bPick -split '[,，、;\s]+')) {
                $t = $tok.Trim()
                if (-not $t) { continue }
                switch ($t) {
                    "1" { $mapped += "firefox" }
                    "2" { $mapped += "chrome" }
                    "3" { $mapped += "edge" }
                    "4" { $mapped += "none" }
                    default { $mapped += $t }
                }
            }
            $mapped
        } else {
            $configBrowsersRaw
        }
        try {
            $aiBrowserProcesses = @(Resolve-AiBrowserProcesses -Items $candidateInputs)
            break
        } catch {
            Write-Warn "$($_.Exception.Message)，请重新输入。"
        }
    }
} else {
    $aiBrowserProcesses = @(Resolve-AiBrowserProcesses -Items $configBrowsersRaw)
}
if ($aiBrowserProcesses.Count -gt 0) {
    Write-Info "AI 专用浏览器（全流量走 AI 出口）：$($aiBrowserProcesses -join ', ')"
    if (($aiBrowserProcesses -contains "chrome.exe") -or ($aiBrowserProcesses -contains "msedge.exe")) {
        Write-Info "提示：Chrome / Edge 如需防 WebRTC 泄露，建议安装 WebRTC Control 等扩展。"
    }
} else {
    Write-Info "未指定 AI 专用浏览器（所有浏览器均按域名分流，其他流量走 fallbackPolicy）。"
}

$defaultCandidates = @("Proxy", "手动选择", "节点选择", "Select")
$candidates = @(Get-PropOrDefault $flclashCfg "airportGroupCandidates" $defaultCandidates | Where-Object { $_ })
if ($candidates.Count -eq 0) { $candidates = $defaultCandidates }
$airportCandidatesJson = ConvertTo-Json -InputObject $candidates -Compress

$fallback = [string](Get-PropOrDefault $flclashCfg "fallbackPolicy" "subscription")
if ($fallback -cnotin @("direct", "subscription", "residential", "reject")) { throw "不支持的 fallbackPolicy：$fallback" }

$aiBrowserProcessesJson = if ($aiBrowserProcesses.Count -eq 0) {
    "[]"
} elseif ($aiBrowserProcesses.Count -eq 1) {
    "[" + (ConvertTo-JsString $aiBrowserProcesses[0]) + "]"
} else {
    ConvertTo-Json -InputObject $aiBrowserProcesses -Compress
}

$domesticAiDomains = @(Get-DomesticAiDomains -Config $config)
$domesticAiDomainsJson = if ($domesticAiDomains.Count -eq 0) {
    "[]"
} elseif ($domesticAiDomains.Count -eq 1) {
    "[" + (ConvertTo-JsString $domesticAiDomains[0]) + "]"
} else {
    ConvertTo-Json -InputObject $domesticAiDomains -Compress
}

$proxyNamesArray = "[" + ($proxyNames -join ", ") + "]"
$proxiesBlockStr = ($proxyBlocks -join "`r`n")

$tpl = [System.IO.File]::ReadAllText($tplPath, [System.Text.Encoding]::UTF8)
$tpl = $tpl.Replace("{{IP_MODE_JSON}}", (ConvertTo-JsString $effectiveMode))
$tpl = $tpl.Replace("{{FALLBACK_JSON}}", (ConvertTo-JsString $fallback))
$tpl = $tpl.Replace("{{AI_BROWSER_PROCESSES_JSON}}", $aiBrowserProcessesJson)
$tpl = $tpl.Replace("{{DOMESTIC_AI_DOMAINS_JSON}}", $domesticAiDomainsJson)
$rendered = $tpl.Replace("{{AIRPORT_GROUPS_JSON}}", $airportCandidatesJson)
$rendered = $rendered.Replace("{{PROXY_NAMES_ARRAY}}", $proxyNamesArray)
$rendered = $rendered.Replace("{{PROXIES_BLOCK}}", $proxiesBlockStr)

# 通过标准输入校验，避免在命令行或错误日志中输出凭据。
if (Get-Command node -ErrorAction SilentlyContinue) {
    $OutputEncoding = [Text.UTF8Encoding]::new($false)
    $rendered | & node --check - 2>$null
    if ($LASTEXITCODE -ne 0) { throw "JS 语法校验失败" }
} else { Write-Warn "未安装 Node，未进行语法校验" }
if ($DryRun) { Write-Info "[DryRun] 已渲染（mode=$effectiveMode），未写入文件或剪贴板"; return }

if ($hasResidential) {
    $outPath = Join-Path $root "output\flclash-override.js.dpapi"
    $cipher = Protect-KitText $rendered
    Invoke-KitChange File $outPath { Write-Utf8NoBom -Path $outPath -Content $cipher }
    Write-Ok "已保存当前用户加密副本：$outPath"
    if (-not $NoClipboard -and -not $NonInteractive -and -not [Console]::IsInputRedirected -and (Read-Host "脚本含密码，剪贴板历史和同步可能保留内容。确认复制？(y/N)") -eq "y") {
        Set-Clipboard -Value $rendered -ErrorAction Stop
        Write-Warn "粘贴后请清理剪贴板及历史记录。"
    }
} else {
    $outPath = Join-Path $root "output\flclash-override.js"
    Invoke-KitChange File $outPath { Write-Utf8NoBom -Path $outPath -Content $rendered }
    Write-Ok "已保存无凭据覆写脚本：$outPath"
    if (-not $NoClipboard) {
        try {
            Set-Clipboard -Value $rendered -ErrorAction Stop
            Write-Ok "已复制到剪贴板（无静态 IP 账密，可直接粘贴到 FlClash）。"
        } catch {
            Write-Warn "复制到剪贴板失败：$($_.Exception.Message)"
        }
    }
}

# 安全追加 Windows WinINET ProxyOverride（合并自定义内网域名 + 内置国内 AI 根域名及子域名）
$userExtras = @(Get-PropOrDefault $proxyCfg "winInetBypassExtra" @() | Where-Object { $_ })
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
        Invoke-KitChange Registry ProxyOverride { Set-ManagedValue Registry ProxyOverride ($items -join ";") }
        Write-Ok "已向 Windows ProxyOverride 追加内网绕过：$($added -join ', ')"
    } else {
        Write-Info "Windows ProxyOverride 已包含所有内网排除域名，无需重复添加。"
    }
}

# 可选：通过 flclash:// 协议导入订阅
$subs = @(Get-PropOrDefault $flclashCfg "subscriptionUrls" @() | Where-Object { $_ })
if ($subs.Count -gt 0 -and -not $NonInteractive -and -not [Console]::IsInputRedirected) {
    $ans = Read-Host "检测到 $($subs.Count) 条订阅链接，是否唤起 FlClash 导入？(y/N)"
    if ($ans -match "^[yY]$") {
        foreach ($url in $subs) {
            $urlStr = ([string]$url).Trim()
            if ($urlStr -notmatch "^https?://") {
                Write-Warn "已跳过非法订阅 URL（仅支持 http/https）：$urlStr"
                continue
            }
            $encoded = [System.Uri]::EscapeDataString($urlStr)
            Start-Process "flclash://install-config?url=$encoded"
            Start-Sleep -Milliseconds 500
        }
        Write-Ok "已发送订阅导入指令至 FlClash。"
    }
}

Write-Host ""
Write-Host "下一步（只需 10 秒手动确认）：" -ForegroundColor Yellow
Write-Host "  1. 打开 FlClash → 工具 → 进阶配置 → 脚本 → 点击右上角「添加」（或编辑已有脚本）→ 粘贴保存"
Write-Host "  2. 切到 FlClash「配置」页 → 点当前订阅菜单 → 更多 → 覆写 → 勾选绑定刚保存的脚本"
if ($effectiveMode -eq "static") {
    Write-Host "  3. 在 FlClash「代理」页的「美国住宅出口」组里，确认已选中你的主力静态住宅 IP"
} elseif ($effectiveMode -eq "follow") {
    Write-Host "  3. 直接在 FlClash 当前机场策略组里选择节点，AI 与已选专用浏览器会自动跟随"
} else {
    Write-Host "  3. 在 FlClash「代理」页的「AI专属出口」组里，自由选择一个稳定节点（如美国/日本/单跳 VPS）"
}
Write-Host "  4. 仪表盘确认：出站模式「规则」、系统代理「开启」、虚拟网卡「关闭」"
if ($userExtras.Count -gt 0) {
    Write-Host "  5. 在 FlClash 设置「排除域名」中确保包含：$($userExtras -join ', ')"
} else {
    Write-Host "  5. 如需排除公司内网域名，可在 FlClash 设置「排除域名」中按需添加（内置国内 AI 域名已自动加入直连与系统绕过）"
}
Write-Host "  6. 仪表盘点一次「暂停 → 启动」生效"

if (-not $SkipVerify) {
    $runVerify = $true
    if (-not $NonInteractive -and -not [Console]::IsInputRedirected) {
        Write-Host ""
        $vAns = Read-Host "粘贴并「暂停 → 启动」FlClash 后，按回车立即自动校验是否生效（输入 n 跳过）"
        if ($vAns -match "^[nN]$") { $runVerify = $false }
    }
    if ($runVerify) {
        $docParams = @{
            Scope           = "flclash"
            EffectiveIpMode = $effectiveMode
            AiBrowsers      = if ($aiBrowserProcesses.Count -gt 0) { $aiBrowserProcesses } else { @("none") }
        }
        if ($ConfigPath) { $docParams["ConfigPath"] = $ConfigPath }
        & (Join-Path $PSScriptRoot "05-doctor.ps1") @docParams
    }
}
