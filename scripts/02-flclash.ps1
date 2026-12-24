param(
    [string]$ConfigPath = "",
    [switch]$DryRun,
    [switch]$NoClipboard,
    [switch]$SkipIfConfigured
)

. (Join-Path $PSScriptRoot "common.ps1")
$root = Get-KitRoot

if ($SkipIfConfigured -and -not $DryRun -and (Test-FlClashConfigured)) {
    Write-Ok "检测到本机已存在 FlClash 配置（$env:APPDATA\com.follow\clash），跳过重复配置；如需覆盖更新请选菜单 [5]。"
    return
}

$config = Get-KitConfig -ConfigPath $ConfigPath -AllowExample:$DryRun

$tplPath = Join-Path $root "templates\flclash-override.js.tpl"
if (-not (Test-Path $tplPath)) {
    throw "未找到模板文件：$tplPath"
}

$enabledProxies = @($config.residentialProxies | Where-Object { (Get-PropOrDefault $_ "enabled" $true) -ne $false })
if ($enabledProxies.Count -eq 0) {
    throw "config 中没有启用的 residentialProxies 节点。"
}

$proxyBlocks = New-Object System.Collections.Generic.List[string]
$proxyNames = New-Object System.Collections.Generic.List[string]

foreach ($p in $enabledProxies) {
    $nameJson = ConvertTo-JsString ([string]$p.name)
    $typeJson = ConvertTo-JsString ([string]$p.type)
    $serverJson = ConvertTo-JsString ([string]$p.server)
    $userJson = ConvertTo-JsString ([string]$p.username)
    $passJson = ConvertTo-JsString ([string]$p.password)
    $udpStr = if ((Get-PropOrDefault $p "udp" $true) -eq $false) { "false" } else { "true" }
    $portNum = [int]$p.port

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

$candidates = @($config.flclash.airportGroupCandidates | Where-Object { $_ })
if (-not $candidates.Count) { throw '缺少候选代理组' }
$airportCandidatesJson = ConvertTo-Json -InputObject $candidates -Compress
$fallback = Get-PropOrDefault $config.flclash 'fallbackPolicy' 'direct'
if ($fallback -cnotin @('direct','subscription','residential','reject')) { throw '不支持的 fallbackPolicy' }
$proxyNamesArray = "[" + ($proxyNames -join ", ") + "]"
$proxiesBlockStr = ($proxyBlocks -join "`r`n")

$tpl = [System.IO.File]::ReadAllText($tplPath, [System.Text.Encoding]::UTF8)
$tpl = $tpl.Replace("{{FALLBACK_JSON}}", (ConvertTo-JsString $fallback))
$rendered = $tpl.Replace("{{AIRPORT_GROUPS_JSON}}", $airportCandidatesJson)
$rendered = $rendered.Replace("{{PROXY_NAMES_ARRAY}}", $proxyNamesArray)
$rendered = $rendered.Replace("{{PROXIES_BLOCK}}", $proxiesBlockStr)

# 通过标准输入校验，避免在命令行或错误日志中输出凭据。
if (Get-Command node -ErrorAction SilentlyContinue) {
    $OutputEncoding = [Text.UTF8Encoding]::new($false)
    $rendered | & node --check - 2>$null
    if ($LASTEXITCODE -ne 0) { throw 'JS 语法校验失败' }
} else { Write-Warn '未安装 Node，未进行语法校验' }
if ($DryRun) { Write-Info '[DryRun] 已渲染，未写入文件或剪贴板'; return }

$outPath = Join-Path $root 'output\flclash-override.js.dpapi'
$cipher = Protect-KitText $rendered
Invoke-KitChange File $outPath { Write-Utf8NoBom -Path $outPath -Content $cipher }
Write-Ok "已保存当前用户加密副本：$outPath"
if (-not $NoClipboard -and (Read-Host '脚本含密码，剪贴板历史和同步可能保留内容。确认复制？(y/N)') -eq 'y') {
    Set-Clipboard -Value $rendered -ErrorAction Stop
    Write-Warn '粘贴后请清理剪贴板及历史记录。'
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
        if ($t -and $t -notmatch '^[\w.*:\[\]/-]+$') { throw "不支持的 winInetBypassExtra 域名格式：$t" }
        if ($t -and -not $items.Contains($t)) {
            $items.Add($t)
            $added += $t
        }
    }
    if ($added.Count -gt 0) {
        Invoke-KitChange Registry ProxyOverride { Set-ManagedValue Registry ProxyOverride ($items -join ';') }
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
            if ($urlStr -notmatch '^https?://') {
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
Write-Host "  1. 打开 FlClash → 工具 → 脚本 → 代理配置 → 确认复制后再粘贴 → 保存"
Write-Host "  2. 仪表盘确认：出站模式「规则」、系统代理「开启」、虚拟网卡「关闭」"
Write-Host "  3. 在 FlClash 设置「排除域名」中确保包含：$($extras -join ', ')"
Write-Host "  4. 仪表盘点一次「暂停 → 启动」生效"
