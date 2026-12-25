param(
    [string]$ConfigPath = "",
    [switch]$DryRun,
    [switch]$SkipVerify
)

. (Join-Path $PSScriptRoot "common.ps1")
$root = Get-KitRoot
$config = Get-KitConfig -ConfigPath $ConfigPath -AllowExample

$proxyUrl = Get-ProxyUrl -Config $config
$noProxy = Get-NoProxyString -Config $config
$desktop = [Environment]::GetFolderPath("Desktop")
$launcherDir = "$env:LOCALAPPDATA\GrokBotLauncher"

if ($DryRun) {
    Write-Info "[DryRun] 模式 1 将恢复本工具修改的用户代理变量，并为已安装的 Grok Bot / Cursor / Claude / Antigravity 生成代理启动器（目标：$proxyUrl）。"
    return
}

# 互斥清理：避免与模式 2（全局环境变量）叠加冲突
Restore-ProxyEnv

New-Item -ItemType Directory -Path $launcherDir -Force | Out-Null

function New-VbsLauncherShortcut {
    param(
        [string]$AppName,
        [string]$VbsName,
        [string]$ShortcutName,
        [string]$TargetExeExpression,
        [string]$TargetArgs = "",
        [string]$IconSource = "",
        [string]$WorkingDir = ""
    )
    $vbsPath = Join-Path $launcherDir $VbsName
    $lnkPath = Join-Path $desktop $ShortcutName
    $argPart = if ($TargetArgs) { " $TargetArgs" } else { "" }

    $vbsContent = @"
Set sh = CreateObject("WScript.Shell")
Set env = sh.Environment("Process")
env("HTTP_PROXY") = "$proxyUrl"
env("HTTPS_PROXY") = "$proxyUrl"
env("ALL_PROXY") = "$proxyUrl"
env("NO_PROXY") = "$noProxy"
env("NODE_USE_ENV_PROXY") = "1"
sh.Run """" & sh.ExpandEnvironmentStrings("$TargetExeExpression") & """$argPart", 1, False
"@
    Invoke-KitChange File $vbsPath { [System.IO.File]::WriteAllText($vbsPath, $vbsContent, [System.Text.Encoding]::Default) }

    $wsh = New-Object -ComObject WScript.Shell
    $sc = $wsh.CreateShortcut($lnkPath)
    $sc.TargetPath = "$env:SystemRoot\System32\wscript.exe"
    $sc.Arguments = "`"$vbsPath`""
    $sc.WorkingDirectory = if ($WorkingDir) { $WorkingDir } else { $launcherDir }
    if ($IconSource) { $sc.IconLocation = $IconSource }
    $sc.Description = "Launch $AppName via FlClash $proxyUrl"
    Invoke-KitChange File $lnkPath { $sc.Save() }
    Write-Ok "已创建 $AppName 启动器：$lnkPath"
}

# 1. Grok Bot
$grokExe = "$env:LOCALAPPDATA\Programs\Grok Bot\Grok Bot.exe"
if (Test-Path $grokExe) {
    New-VbsLauncherShortcut -AppName "Grok Bot" `
        -VbsName "launch-grok-bot-proxy.vbs" `
        -ShortcutName "Grok Bot (代理启动).lnk" `
        -TargetExeExpression "%LOCALAPPDATA%\Programs\Grok Bot\Grok Bot.exe" `
        -TargetArgs "--proxy-server=$proxyUrl" `
        -IconSource "$grokExe,0" `
        -WorkingDir (Split-Path $grokExe)
} else {
    Write-Info "未检测到 Grok Bot，跳过。"
}

# 2. Grok Build (Cursor)
$cursorExe = "$env:LOCALAPPDATA\Programs\cursor\Cursor.exe"
if (Test-Path $cursorExe) {
    New-VbsLauncherShortcut -AppName "Grok Build (Cursor)" `
        -VbsName "launch-grok-build-proxy.vbs" `
        -ShortcutName "Grok Build (代理启动).lnk" `
        -TargetExeExpression "%LOCALAPPDATA%\Programs\cursor\Cursor.exe" `
        -TargetArgs "--proxy-server=$proxyUrl" `
        -IconSource "$cursorExe,0" `
        -WorkingDir (Split-Path $cursorExe)
} else {
    Write-Info "未检测到 Cursor (Grok Build)，跳过。"
}

# 3. Claude Desktop (MSIX AppExecutionAlias)
$claudeAlias = "$env:LOCALAPPDATA\Microsoft\WindowsApps\claude-desktop.exe"
if (Test-Path $claudeAlias) {
    $icoPath = Join-Path $launcherDir "claude.ico"
    $pkg = Get-AppxPackage -Name "*Claude*" -ErrorAction SilentlyContinue | Sort-Object Version -Descending | Select-Object -First 1
    if ($pkg) {
        $exePath = Join-Path $pkg.InstallLocation "app\Claude.exe"
        try {
            Invoke-KitChange File $icoPath {
                Add-Type -AssemblyName System.Drawing
                $ico = $null
                $fs = $null
                try {
                    $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($exePath)
                    if ($ico) {
                        $fs = [IO.File]::Create($icoPath)
                        $ico.Save($fs)
                    }
                } catch {
                    if ((Test-Path $icoPath) -and ((Get-Item $icoPath).Length -eq 0)) {
                        Remove-Item $icoPath -Force -ErrorAction SilentlyContinue
                    }
                } finally {
                    if ($null -ne $fs) { $fs.Dispose() }
                    if ($null -ne $ico) { $ico.Dispose() }
                }
                if (-not (Test-Path $icoPath) -or ((Get-Item $icoPath).Length -eq 0)) {
                    $fallbackIco = Join-Path $pkg.InstallLocation "app\resources\Tray-Win32.ico"
                    if (Test-Path $fallbackIco) { Copy-Item $fallbackIco $icoPath -Force }
                }
            }
        } catch {
            Write-Warn "提取 Claude 图标失败，将使用默认图标：$($_.Exception.Message)"
        }
    }
    $iconSpec = if ((Test-Path $icoPath) -and ((Get-Item $icoPath).Length -gt 0)) { "$icoPath,0" } else { "" }
    New-VbsLauncherShortcut -AppName "Claude Desktop" `
        -VbsName "launch-claude-proxy.vbs" `
        -ShortcutName "Claude (代理启动).lnk" `
        -TargetExeExpression "%LOCALAPPDATA%\Microsoft\WindowsApps\claude-desktop.exe" `
        -TargetArgs "--proxy-server=$proxyUrl" `
        -IconSource $iconSpec `
        -WorkingDir $launcherDir
} else {
    Write-Info "未检测到 Claude 桌面端（MSIX 别名），跳过。"
}

# 4. Antigravity
$agExe = "$env:LOCALAPPDATA\Programs\antigravity\Antigravity.exe"
if (Test-Path $agExe) {
    $bypassSemi = (($noProxy -split ",") | ForEach-Object { if ($_ -eq "::1") { "[::1]" } else { $_ } }) -join ";"
    $agCmdPath = Join-Path $desktop "Antigravity-Clash.cmd"
    $agCmd = @"
@echo off
setlocal

set "HTTP_PROXY=$proxyUrl"
set "HTTPS_PROXY=$proxyUrl"
set "ALL_PROXY=$proxyUrl"
set "NO_PROXY=$noProxy"
set "NODE_USE_ENV_PROXY=1"

start "" "%LOCALAPPDATA%\Programs\antigravity\Antigravity.exe" --proxy-server=$proxyUrl --proxy-bypass-list="$bypassSemi" --disable-quic

endlocal
"@
    Invoke-KitChange File $agCmdPath { [System.IO.File]::WriteAllText($agCmdPath, $agCmd, [System.Text.Encoding]::ASCII) }
    Write-Ok "已创建 Antigravity 启动脚本：$agCmdPath"
} else {
    Write-Info "未检测到 Antigravity，跳过。"
}

# 5. Claude Code CLI 作用域配置（~/.claude/settings.json + PowerShell Profile + claude-proxy.cmd）
$claudeDir = Join-Path $env:USERPROFILE ".claude"
$settingsPath = Join-Path $claudeDir "settings.json"
if (-not (Test-Path $claudeDir)) { New-Item -ItemType Directory -Path $claudeDir -Force | Out-Null }

$tplSettings = Join-Path $root "templates\claude-settings.json.tpl"
$envObj = [ordered]@{
    HTTP_PROXY         = $proxyUrl
    HTTPS_PROXY        = $proxyUrl
    ALL_PROXY          = $proxyUrl
    NO_PROXY           = $noProxy
    NODE_USE_ENV_PROXY = "1"
}

if (Test-Path $settingsPath) {
    $existing = [System.IO.File]::ReadAllText($settingsPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
    $ht = [ordered]@{}
    foreach ($prop in $existing.PSObject.Properties) {
        $ht[$prop.Name] = $prop.Value
    }
    if ($existing -isnot [pscustomobject]) { throw 'Claude 设置必须为 JSON 对象' }
    if ($null -ne $ht['env']) {
        if ($ht['env'] -isnot [pscustomobject]) { throw 'Claude env 必须为 JSON 对象' }
        foreach ($entry in $ht['env'].PSObject.Properties) {
            if (-not $envObj.Contains($entry.Name)) { $envObj[$entry.Name] = $entry.Value }
        }
    }
    $ht["env"] = $envObj
    Invoke-KitChange File $settingsPath { Write-Utf8NoBom -Path $settingsPath -Content ($ht | ConvertTo-Json -Depth 100) }
} elseif (Test-Path $tplSettings) {
    $rawTpl = [System.IO.File]::ReadAllText($tplSettings, [System.Text.Encoding]::UTF8)
    $rawTpl = $rawTpl.Replace("{{PROXY_URL}}", $proxyUrl).Replace("{{NO_PROXY}}", $noProxy)
    Invoke-KitChange File $settingsPath { Write-Utf8NoBom -Path $settingsPath -Content $rawTpl }
}
Write-Ok "已更新 Claude Code 配置文件：$settingsPath"

# 更新 PowerShell Profile 中的 claude 作用域函数（带标记，幂等替换）
$profilePath = $PROFILE
$profileDir = Split-Path -Parent $profilePath
if (-not (Test-Path $profileDir)) { New-Item -ItemType Directory -Path $profileDir -Force | Out-Null }

$startMarker = "# >>> win-ai-proxy-kit claude >>>"
$endMarker = "# <<< win-ai-proxy-kit claude <<<"
$block = @"
$startMarker
function claude {
    `$keys = @("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "NODE_USE_ENV_PROXY")
    `$backup = @{}
    foreach (`$k in `$keys) {
        `$backup[`$k] = [Environment]::GetEnvironmentVariable(`$k, "Process")
    }
    try {
        `$env:HTTP_PROXY = "$proxyUrl"
        `$env:HTTPS_PROXY = "$proxyUrl"
        `$env:ALL_PROXY = "$proxyUrl"
        `$env:NO_PROXY = "$noProxy"
        `$env:NODE_USE_ENV_PROXY = "1"
        `$cli = Get-Command claude.exe,claude.ps1,claude.cmd -CommandType Application,ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
        if (`$cli) { & `$cli.Source @args }
        elseif (Test-Path "`$env:USERPROFILE\.local\bin\claude.exe") { & "`$env:USERPROFILE\.local\bin\claude.exe" @args }
        elseif (Test-Path "`$env:APPDATA\npm\claude.cmd") { & "`$env:APPDATA\npm\claude.cmd" @args }
        else { throw "未找到 Claude CLI，请检查 PATH" }
    } finally {
        foreach (`$k in `$keys) {
            [Environment]::SetEnvironmentVariable(`$k, `$backup[`$k], "Process")
        }
    }
}
$endMarker
"@

$existingProfile = if (Test-Path $profilePath) {
    [System.IO.File]::ReadAllText($profilePath, [System.Text.Encoding]::UTF8)
} else { "" }

$pattern = "(?s)" + [regex]::Escape($startMarker) + ".*?" + [regex]::Escape($endMarker)
if ($existingProfile -match $pattern) {
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $block }
    $newProfile = [regex]::Replace($existingProfile, $pattern, $evaluator)
} elseif ($existingProfile -match "function\s+claude\s*\{") {
    Write-Warn "检测到 $profilePath 中已存在自定义 function claude，为避免覆盖已跳过修改。"
    $newProfile = $existingProfile
} else {
    $newProfile = if ($existingProfile) { $existingProfile.TrimEnd() + "`r`n`r`n" + $block + "`r`n" } else { $block + "`r`n" }
}
if ($newProfile -ne $existingProfile) {
    Invoke-KitChange File $profilePath { Write-Utf8Bom -Path $profilePath -Content $newProfile }
    Write-Ok "已更新 PowerShell Profile 作用域函数：$profilePath"
}

$claudeCmdPath = Join-Path $launcherDir "claude-proxy.cmd"
$cmdEnv = @"
@echo off
setlocal
set "HTTP_PROXY=$proxyUrl"
set "HTTPS_PROXY=$proxyUrl"
set "ALL_PROXY=$proxyUrl"
set "NO_PROXY=$noProxy"
set "NODE_USE_ENV_PROXY=1"
"@
$claudeCmd = $cmdEnv + "`r`n" + @"
where.exe `$PATH:claude.exe >nul 2>&1
if not errorlevel 1 goto :run_path_exe
where.exe `$PATH:claude.cmd >nul 2>&1
if not errorlevel 1 goto :run_path_cmd
if exist "%USERPROFILE%\.local\bin\claude.exe" goto :run_local_exe
if exist "%APPDATA%\npm\claude.cmd" goto :run_npm_cmd
echo Claude CLI not found 1>&2
exit /b 1

:run_path_exe
claude.exe %*
exit /b %ERRORLEVEL%

:run_path_cmd
call claude.cmd %*
exit /b %ERRORLEVEL%

:run_local_exe
"%USERPROFILE%\.local\bin\claude.exe" %*
exit /b %ERRORLEVEL%

:run_npm_cmd
call "%APPDATA%\npm\claude.cmd" %*
exit /b %ERRORLEVEL%
"@
Invoke-KitChange File $claudeCmdPath { [System.IO.File]::WriteAllText($claudeCmdPath, $claudeCmd, [System.Text.Encoding]::ASCII) }
Write-Ok "已生成 CMD 辅助脚本：$claudeCmdPath"

# Codex 和 Claude 复用 setlocal 前缀，代理变量仅传给各自的子进程。
$codexPath = Join-Path $launcherDir 'codex-proxy.cmd'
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
Invoke-KitChange File $codexPath { [IO.File]::WriteAllText($codexPath, $codexCmd, [Text.Encoding]::ASCII) }
Write-Info "Codex CLI 专用启动器：$codexPath"
Write-Info "请关闭 FlClash 的系统代理与 TUN，停用旧的全局接管规则。升级后退出并重新打开 WorkBuddy 和终端。"
Write-Ok "模式 1 启动器已生成。"

if (-not $SkipVerify) {
    $docParams = @{ Scope = "launchers" }
    if ($ConfigPath) { $docParams["ConfigPath"] = $ConfigPath }
    & (Join-Path $PSScriptRoot "05-doctor.ps1") @docParams
}
