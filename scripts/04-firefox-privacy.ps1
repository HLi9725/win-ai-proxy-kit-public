param(
    [switch]$DryRun,
    [switch]$SkipVerify
)

. (Join-Path $PSScriptRoot "common.ps1")

$profilesRoot = Join-Path $env:APPDATA "Mozilla\Firefox\Profiles"
if (-not (Test-Path $profilesRoot)) {
    Write-Warn "未找到 Firefox 配置目录（请先安装并至少启动一次 Firefox）。"
    return
}

$profiles = @(Get-ChildItem -Path $profilesRoot -Directory -ErrorAction SilentlyContinue)
if ($profiles.Count -eq 0) {
    Write-Warn "Firefox Profiles 目录为空。"
    return
}

$prefLine = 'user_pref("media.peerconnection.enabled", false);'
foreach ($dir in $profiles) {
    $userJs = Join-Path $dir.FullName "user.js"
    $existing = if (Test-Path $userJs) {
        [System.IO.File]::ReadAllText($userJs, [System.Text.Encoding]::UTF8)
    } else { "" }

    if ((Get-WebRtcState $existing) -eq 'false') {
        Write-Ok "已配置防 WebRTC 泄露：$($dir.Name)"
        continue
    }

    if ($DryRun) {
        Write-Info "[DryRun] 将写入 $userJs"
        continue
    }

    $updated = $existing + "`r`n" + $prefLine + "`r`n"
    if ((Get-WebRtcState $updated) -ne 'false') { throw "无法确认 Firefox 配置：$userJs" }
    Invoke-KitChange File $userJs { Write-Utf8NoBom -Path $userJs -Content $updated }
    Write-Ok "已写入防 WebRTC 泄露配置：$userJs"
}

Write-Info "提示：请重启 Firefox 后访问 https://browserleaks.com/webrtc 验证显示 No Leak。"

if (-not $DryRun -and -not $SkipVerify) {
    & (Join-Path $PSScriptRoot "05-doctor.ps1") -Scope firefox
}
