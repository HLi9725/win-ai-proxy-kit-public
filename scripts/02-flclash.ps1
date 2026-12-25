param(
    [string]$ConfigPath = "",
    [switch]$DryRun,
    [switch]$NoClipboard,
    [switch]$SkipIfConfigured,
    [ValidateSet("", "auto", "static", "subscription")][string]$IpMode = "",
    [switch]$NonInteractive
)

. (Join-Path $PSScriptRoot "common.ps1")
$root = Get-KitRoot

if ($SkipIfConfigured -and -not $DryRun -and (Test-FlClashConfigured)) {
    Write-Ok "检测到本机已存在 FlClash 配置（$env:APPDATA\com.follow\clash），跳过重复配置；如需覆盖更新请选菜单 [5]。"
    return
}

$tplPath = Join-Path $root "templates\flclash-override.js.tpl"
if (-not (Test-Path $tplPath)) {
    throw "未找到模板文件：$tplPath"
}

# 允许无静态 IP 模式下在没有 config.local.json 时回退到 config.example.json
$allowExample = [bool]$DryRun -or ($IpMode -eq "subscription")
if (-not $allowExample -and -not $ConfigPath -and -not (Test-Path (Join-Path $root "config.local.json"))) {
    if (-not $NonInteractive -and -not [Console]::IsInputRedirected) {
        $allowExample = $true
    }
}
$config = Get-KitConfig -ConfigPath $ConfigPath -AllowExample:$allowExample

$enabledProxies = @($config.residentialProxies | Where-Object { (Get-PropOrDefault $_ "enabled" $true) -ne $false })
$configIpMode = [string](Get-PropOrDefault $config.flclash "ipMode" "auto")
if ($configIpMode -cnotin @("auto", "static", "subscription")) {
    throw "不支持的 flclash.ipMode：$configIpMode（仅支持 auto / static / subscription）"
}

$chosenMode = $IpMode
if (-not $chosenMode) {
    if (-not $DryRun -and -not $NonInteractive -and -not $NoClipboard -and -not [Console]::IsInputRedirected) {
        Write-Host ""
        Write-Host "请选择 FlClash 出口模式：" -ForegroundColor Cyan
        Write-Host "  [1] 无静态 IP（纯机场 / 单跳 VPS，在 FlClash 中自由选择任意节点）"
        Write-Host "  [2] 有静态住宅 IP（机场中转 + 静态住宅 IP 链式落地）"
        $pick = Read-Host "请输入 1 / 2（直接回车则按配置 ipMode=$configIpMode 自动决定）"
        switch ($pick.Trim()) {
            "1" { $chosenMode = "subscription" }
            "2" { $chosenMode = "static" }
            default { $chosenMode = $configIpMode }
        }
    } else {
        $chosenMode = $configIpMode
    }
}

$usingExample = (-not $ConfigPath) -and (-not (Test-Path (Join-Path $root "config.local.json")))
$effectiveMode = if ($chosenMode -eq "auto") {
    if ($usingExample -and -not $DryRun) { "subscription" }
    elseif ($enabledProxies.Count -gt 0) { "static" }
    else { "subscription" }
} else {
    $chosenMode
}

$hasResidential = ($effectiveMode -eq "static")
$proxyBlocks = New-Object System.Collections.Generic.List[string]
$proxyNames = New-Object System.Collections.Generic.List[string]

if ($hasResidential) {
    if ($enabledProxies.Count -eq 0) {
        throw "当前选择了「有静态住宅 IP」模式，但 config 中没有启用的 residentialProxies 节点。请先填入节点或改用 -IpMode subscription。"
    }
    if (-not $DryRun -and -not $ConfigPath -and -not (Test-Path (Join-Path $root "config.local.json"))) {
        throw "「有静态住宅 IP」模式需要私有配置 config.local.json，请先复制 config.example.json 为 config.local.json 并填入真实账号密码。"
    }
    foreach ($p in $enabledProxies) {
        $nameJson = ConvertTo-JsString ([string]$p.name)
        $typeJson = ConvertTo-JsString ([string]$p.type)
        $serverJson = ConvertTo-JsString ([string]$p.server)
        $userJson = ConvertTo-JsString ([string]$p.username)
        $passJson = ConvertTo-JsString ([string]$p.password)
        $udpStr = if ((Get-PropOrDefault $p "udp" $true) -eq $false) { "false" } else { "true" }
        $portNum = [int]$p.port
        if ($portNum -lt 1 -or $portNum -gt 65535) {
            throw "静态住宅节点 $($p.name) 端口无效：$portNum"
        }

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
    Write-Info "FlClash 生成模式：有静态住宅 IP（链式节点数：$($enabledProxies.Count)，策略组：美国住宅出口）"
} else {
    Write-Info "FlClash 生成模式：无静态 IP（纯机场 / 单跳 VPS，不注入 SOCKS5 节点，策略组：AI专属出口）"
}

$candidates = @($config.flclash.airportGroupCandidates | Where-Object { $_ })
if (-not $candidates.Count) { throw "缺少候选代理组" }
$airportCandidatesJson = ConvertTo-Json -InputObject $candidates -Compress
$fallback = Get-PropOrDefault $config.flclash "fallbackPolicy" "direct"
if ($fallback -cnotin @("direct", "subscription", "residential", "reject")) { throw "不支持的 fallbackPolicy" }
$proxyNamesArray = "[" + ($proxyNames -join ", ") + "]"
$proxiesBlockStr = ($proxyBlocks -join "`r`n")
$hasResBool = if ($hasResidential) { "true" } else { "false" }

$tpl = [System.IO.File]::ReadAllText($tplPath, [System.Text.Encoding]::UTF8)
$tpl = $tpl.Replace("{{HAS_RESIDENTIAL_BOOL}}", $hasResBool)
$tpl = $tpl.Replace("{{FALLBACK_JSON}}", (ConvertTo-JsString $fallback))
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
    if (-not $NoClipboard -and (Read-Host "脚本含密码，剪贴板历史和同步可能保留内容。确认复制？(y/N)") -eq "y") {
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

# 安全追加 Windows WinINET ProxyOverride 内网排除域名
$extras = @($config.proxy.winInetBypassExtra | Where-Object { $_ })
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
$subs = @($config.flclash.subscriptionUrls | Where-Object { $_ })
if ($subs.Count -gt 0) {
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
Write-Host "  1. 打开 FlClash → 工具 → 脚本 → 代理配置 → 粘贴保存"
if (-not $hasResidential) {
    Write-Host "  2. 在 FlClash「代理」页的「AI专属出口」组里，自由选择一个稳定节点（如美国/日本/单跳 VPS）"
} else {
    Write-Host "  2. 在 FlClash「代理」页的「美国住宅出口」组里，确认已选中你的主力静态住宅 IP"
}
Write-Host "  3. 仪表盘确认：出站模式「规则」、系统代理「开启」、虚拟网卡「关闭」"
Write-Host "  4. 在 FlClash 设置「排除域名」中确保包含：$($extras -join ', ')"
Write-Host "  5. 仪表盘点一次「暂停 → 启动」生效"
