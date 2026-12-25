Set-StrictMode -Version Latest

$script:KitRoot = Split-Path -Parent $PSScriptRoot
$script:ProxyEnvKeys = @("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "NODE_USE_ENV_PROXY")
$script:BuiltinDomesticAiDomains = @(
    "workbuddy.cn",
    "codebuddy.cn",
    "deepseek.com",
    "moonshot.cn",
    "doubao.com",
    "volces.com",
    "bigmodel.cn",
    "baidubce.com",
    "aliyuncs.com",
    "tencentcloudapi.com"
)

function Get-KitRoot {
    return $script:KitRoot
}

function Write-Info {
    param([string]$Message)
    Write-Host "[信息] $Message" -ForegroundColor Cyan
}

function Write-Ok {
    param([string]$Message)
    Write-Host "[成功] $Message" -ForegroundColor Green
}

function Write-Warn {
    param([string]$Message)
    Write-Host "[警告] $Message" -ForegroundColor Yellow
}

function Write-Err {
    param([string]$Message)
    Write-Host "[错误] $Message" -ForegroundColor Red
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($Path, $Content, $utf8NoBom)
}

function Write-Utf8Bom {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $utf8Bom = New-Object System.Text.UTF8Encoding $true
    [System.IO.File]::WriteAllText($Path, $Content, $utf8Bom)
}

function Get-PropOrDefault {
    param(
        $Object,
        [Parameter(Mandatory = $true)][string]$Name,
        $Default = $null
    )
    if ($null -eq $Object) { return $Default }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $Default }
    return $prop.Value
}

function Get-KitConfig {
    param(
        [string]$ConfigPath = "",
        [switch]$AllowExample
    )
    $root = Get-KitRoot
    $resolved = ""
    if ($ConfigPath) {
        if ([System.IO.Path]::IsPathRooted($ConfigPath)) {
            $resolved = $ConfigPath
        } else {
            $resolved = Join-Path $root $ConfigPath
        }
    } else {
        $localPath = Join-Path $root "config.local.json"
        $examplePath = Join-Path $root "config.example.json"
        if (Test-Path $localPath) {
            $resolved = $localPath
        } elseif ($AllowExample -and (Test-Path $examplePath)) {
            Write-Warn "未找到 config.local.json，当前临时使用 config.example.json 模板。"
            $resolved = $examplePath
        } else {
            Write-Err "未找到私有配置文件：$localPath"
            Write-Host "请先复制 config.example.json 为 config.local.json，并填入你的住宅 IP 账号密码。" -ForegroundColor Yellow
            throw "缺少 config.local.json"
        }
    }

    if (-not (Test-Path $resolved)) {
        throw "配置文件不存在：$resolved"
    }

    $raw = [System.IO.File]::ReadAllText($resolved, [System.Text.Encoding]::UTF8)
    return ($raw | ConvertFrom-Json)
}

function Get-ProxyUrl {
    param($Config)
    if ($Config.proxy.host -notmatch '^[a-z0-9._:\[\]-]+$' -or
        $Config.proxy.port -notmatch '^\d{1,5}$' -or [int]$Config.proxy.port -lt 1 -or [int]$Config.proxy.port -gt 65535) { throw '代理地址或端口无效' }
    return "http://$($Config.proxy.host):$($Config.proxy.port)"
}

function Get-DomesticAiDomains {
    param($Config)
    $proxyObj = Get-PropOrDefault $Config "proxy" $null
    $enabled = Get-PropOrDefault $proxyObj "bypassDomesticAi" $true
    if ($enabled -eq $false) { return @() }
    return [string[]]$script:BuiltinDomesticAiDomains
}

function Add-UniqueDomain {
    param(
        [System.Collections.Generic.List[string]]$List,
        [System.Collections.Generic.HashSet[string]]$Seen,
        [string]$Entry
    )
    $t = $Entry.Trim()
    if (-not $t) { return }
    if ($t -notmatch '^[\w.*:\[\]/-]+$') { throw "不支持的绕过域名格式：$t" }
    if ($Seen.Add($t.ToLowerInvariant())) {
        $List.Add($t)
    }
}

function Get-NoProxyString {
    param($Config)
    $proxyObj = Get-PropOrDefault $Config "proxy" $null
    $domains = @(Get-PropOrDefault $proxyObj "bypassDomains" @("localhost", "127.0.0.1", "::1") | Where-Object { $_ })
    if ($domains.Count -eq 0) { $domains = @("localhost", "127.0.0.1", "::1") }
    $list = New-Object System.Collections.Generic.List[string]
    $seen = New-Object System.Collections.Generic.HashSet[string]
    foreach ($domain in $domains) {
        Add-UniqueDomain -List $list -Seen $seen -Entry ([string]$domain)
    }
    foreach ($d in @(Get-DomesticAiDomains -Config $Config)) {
        Add-UniqueDomain -List $list -Seen $seen -Entry $d
        Add-UniqueDomain -List $list -Seen $seen -Entry "*.$d"
    }
    return ($list -join ",")
}

function Get-WinInetBypassList {
    param($Config)
    $proxyObj = Get-PropOrDefault $Config "proxy" $null
    $extras = @(Get-PropOrDefault $proxyObj "winInetBypassExtra" @() | Where-Object { $_ })
    $list = New-Object System.Collections.Generic.List[string]
    $seen = New-Object System.Collections.Generic.HashSet[string]
    foreach ($ex in $extras) {
        Add-UniqueDomain -List $list -Seen $seen -Entry ([string]$ex)
    }
    foreach ($d in @(Get-DomesticAiDomains -Config $Config)) {
        Add-UniqueDomain -List $list -Seen $seen -Entry $d
        Add-UniqueDomain -List $list -Seen $seen -Entry "*.$d"
    }
    return [string[]]$list.ToArray()
}

function Test-FlClashConfigured {
    $clashDir = Join-Path $env:APPDATA "com.follow\clash"
    $scriptsDir = Join-Path $clashDir "scripts"
    $hasScript = (Test-Path $scriptsDir) -and (@(Get-ChildItem -Path $scriptsDir -Filter "*.js" -ErrorAction SilentlyContinue).Count -gt 0)
    $hasConfig = Test-Path (Join-Path $clashDir "config.yaml")
    return ($hasScript -or $hasConfig)
}

function Test-LocalPortOpen {
    param(
        [string]$HostName = "127.0.0.1",
        [int]$Port = 7890,
        [int]$TimeoutMs = 800
    )
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect($HostName, $Port, $null, $null)
        $ok = $iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
        if ($ok -and $client.Connected) {
            $client.EndConnect($iar) | Out-Null
            return $true
        }
        return $false
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

. (Join-Path $PSScriptRoot 'state.ps1')

function Restore-ProxyEnv {
    # 恢复本工具登记的用户变量和 ProxyOverride，冲突项由快照模块保留。
    Restore-KitChanges -Kinds @('User','Registry')
}

# Only count active preferences. Ignore comments and quoted text.
function Get-WebRtcState([string]$Text) {
    $pattern = '(?s)/\*.*?\*/|//[^\r\n]*|(?m:^[ \t]*#[^\r\n]*)|\buser_pref\s*\(\s*"media\.peerconnection\.enabled"\s*,\s*(true|false)\s*\)\s*;|"(?:\\.|[^"\\])*"'
    $matchesFound = @([regex]::Matches($Text, $pattern) | Where-Object { $_.Groups[1].Success })
    if ($matchesFound.Count) { return $matchesFound[-1].Groups[1].Value }
    return 'unset'
}

function ConvertTo-JsString {
    param([string]$Value)
    return ($Value | ConvertTo-Json -Compress)
}

function Get-AiTargets {
    $path = Join-Path (Get-KitRoot) 'templates/ai-targets.json'
    $targets = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
    foreach ($name in $targets.processes) {
        if ($name -notmatch '^[a-z0-9 ._-]+\.exe$' -or
            $name -in @('node.exe','language_server.exe','WorkBuddy.exe','CodeBuddy.exe','Doubao.exe','Yuanbao.exe')) {
            throw "不允许代理该共享进程或国内应用：$name"
        }
    }
    foreach ($domain in $targets.domains) {
        if ($domain -notmatch '^[a-z0-9-]+(\.[a-z0-9-]+)+$') { throw "无效 AI 域名：$domain" }
    }
    return $targets
}

function Test-AdvancedRouting($Settings) {
    $flag = Get-PropOrDefault $Settings 'advancedRouting' $false
    if ($flag -isnot [bool]) { throw 'advancedRouting 必须为布尔值' }
    return $flag
}

function Get-CliEnvironment($proxyUrl, $noProxy) {
    $cmdEnv = @"
@echo off
setlocal
set "HTTP_PROXY=$proxyUrl"
set "HTTPS_PROXY=$proxyUrl"
set "ALL_PROXY=$proxyUrl"
set "NO_PROXY=$noProxy"
set "NODE_USE_ENV_PROXY=1"
"@
    return $cmdEnv
}

function Get-CodexCommand($proxyUrl, $noProxy) {
    $cmdEnv = Get-CliEnvironment $proxyUrl $noProxy
    $codexCmd = $cmdEnv + "`r`n" + @'
where.exe $PATH:codex.exe >nul 2>&1
if not errorlevel 1 goto :exe
where.exe $PATH:codex.cmd >nul 2>&1
if not errorlevel 1 goto :cmd
if exist "%APPDATA%\npm\codex.cmd" goto :npm_cmd
echo Codex CLI not found 1>&2
exit /b 1
:exe
codex.exe %*
exit /b %ERRORLEVEL%
:cmd
call codex.cmd %*
exit /b %ERRORLEVEL%
:npm_cmd
call "%APPDATA%\npm\codex.cmd" %*
exit /b %ERRORLEVEL%
'@
    return $codexCmd
}

function Get-WinHttpProxyString {
    param([byte[]]$Bytes)
    if ($null -eq $Bytes -or $Bytes.Length -lt 16) { return "" }
    $flags = [BitConverter]::ToInt32($Bytes, 8)
    if (($flags -band 0x02) -eq 0) { return "" }
    $len = [BitConverter]::ToInt32($Bytes, 12)
    if ($len -le 0 -or (16 + $len) -gt $Bytes.Length) { return "" }
    return [Text.Encoding]::ASCII.GetString($Bytes, 16, $len).Trim()
}
