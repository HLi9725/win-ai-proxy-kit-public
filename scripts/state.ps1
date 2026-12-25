# Each record is protected for the current Windows user (DPAPI via ProtectedData, no 65K limit).
Add-Type -AssemblyName System.Security
$script:StateDir = Join-Path $env:LOCALAPPDATA 'win-ai-proxy-kit\state'
$script:InternetKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'

function Protect-KitText([string]$Text) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    $protected = [Security.Cryptography.ProtectedData]::Protect($bytes, $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
    return [Convert]::ToBase64String($protected)
}

function Unprotect-KitText([string]$Cipher) {
    $trimmed = $Cipher.Trim()
    try {
        $bytes = [Convert]::FromBase64String($trimmed)
        $plain = [Security.Cryptography.ProtectedData]::Unprotect($bytes, $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
        return [Text.Encoding]::UTF8.GetString($plain)
    } catch {
        $secret = ConvertTo-SecureString $trimmed -ErrorAction Stop
        return [Net.NetworkCredential]::new('', $secret).Password
    }
}

function Get-ManagedValue($Kind, $Target) {
    switch ($Kind) {
        File {
            if ([IO.File]::Exists($Target)) {
                return [Convert]::ToBase64String([IO.File]::ReadAllBytes($Target))
            }
        }
        User { return [Environment]::GetEnvironmentVariable($Target, 'User') }
        Registry {
            $key = Get-Item -LiteralPath $script:InternetKey -ErrorAction Stop
            if ($key.GetValueNames() -contains $Target) {
                if ($key.GetValueKind($Target) -ne 'String') { throw '非字符串注册表项，停止修改' }
                return $key.GetValue($Target)
            }
        }
        default { throw '未知配置类型' }
    }
    return $null
}

function Set-ManagedValue($Kind, $Target, $Value) {
    switch ($Kind) {
        File {
            if ($null -eq $Value) {
                if ([IO.File]::Exists($Target)) { [IO.File]::Delete($Target) }
            } else {
                $parent = Split-Path -Parent $Target
                if ($parent) { [void][IO.Directory]::CreateDirectory($parent) }
                $stage = Join-Path $parent ([IO.Path]::GetRandomFileName())
                try {
                    [IO.File]::WriteAllBytes($stage, [Convert]::FromBase64String($Value))
                    if ([IO.File]::Exists($Target)) {
                        [IO.File]::Replace($stage, $Target, "$stage.bak")
                    } else { [IO.File]::Move($stage, $Target) }
                } finally {
                    if ([IO.File]::Exists($stage)) { [IO.File]::Delete($stage) }
                    if ([IO.File]::Exists("$stage.bak")) { [IO.File]::Delete("$stage.bak") }
                }
            }
        }
        User { [Environment]::SetEnvironmentVariable($Target, $Value, 'User') }
        Registry {
            if ($null -eq $Value) {
                Remove-ItemProperty -LiteralPath $script:InternetKey -Name $Target -ErrorAction Stop
            } else {
                Set-ItemProperty -LiteralPath $script:InternetKey -Name $Target -Value $Value -ErrorAction Stop
            }
        }
    }
}

function Save-KitRecord($Record, $Path) {
    $json = $Record | ConvertTo-Json -Depth 12 -Compress
    $cipher = Protect-KitText $json
    Write-KitCipher $Path $cipher
}

function Write-KitCipher($Path, $Cipher) {
    $tmp = "$Path.tmp"
    try {
        [IO.File]::WriteAllText($tmp, $Cipher)
        if ([IO.File]::Exists($Path)) {
            [IO.File]::Replace($tmp, $Path, "$Path.old")
            [IO.File]::Delete("$Path.old")
        } else { [IO.File]::Move($tmp, $Path) }
    } finally {
        if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
    }
}

function Read-KitRecord($Path) {
    $json = Unprotect-KitText ([IO.File]::ReadAllText($Path))
    $recordData = $json | ConvertFrom-Json -ErrorAction Stop
    if ($Path.EndsWith('.dat')) {
        foreach ($field in 'kind','target','original','after','pending') {
            if ($null -eq $recordData.PSObject.Properties[$field]) { throw '快照结构不完整' }
        }
        if ($recordData.kind -notin @('User','File','Registry') -or $recordData.pending -isnot [bool] -or
            (Get-KitRecordPath $recordData.kind $recordData.target) -ne $Path) { throw '快照标识不匹配' }
    }
    return $recordData
}

# The outer menu and its nested scripts share the same mutex on this thread.
# Both repositories use the same state directory. Test sandboxes use their own.
function Enter-KitLock {
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $key = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($script:StateDir.ToLowerInvariant())))
    } finally { $hash.Dispose() }
    $busyMessage = '代理工具正在运行，请关闭另一实例后重试。'
    $mutex = $null
    try {
        $mutex = [Threading.Mutex]::new($false, "Global\WinAiProxyKit-$key")
        try { $held = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw $busyMessage }
        return $mutex
    } catch [UnauthorizedAccessException] {
        if ($mutex) { $mutex.Dispose() }
        throw $busyMessage
    } catch {
        if ($mutex) { $mutex.Dispose() }
        throw
    }
}

function Get-KitRecordPath($Kind, $Target) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $id = [Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("$Kind|$Target".ToLowerInvariant()))).Replace('/','_') }
    finally { $sha.Dispose() }
    return Join-Path $script:StateDir "$id.dat"
}

$script:KitDesktopEntries = @(
    'Grok Bot (代理启动).lnk', 'Grok Build (代理启动).lnk',
    'Claude (代理启动).lnk', 'Antigravity-Clash.cmd'
)
$script:KitLauncherFiles = @(
    'claude-proxy.cmd','codex-proxy.cmd','launch-grok-bot-proxy.vbs',
    'launch-grok-build-proxy.vbs','launch-claude-proxy.vbs','claude.ico'
)

function Test-KitGeneratedFile($Target) {
    $parent = [IO.Path]::GetDirectoryName($Target)
    $leaf = [IO.Path]::GetFileName($Target)
    if ($parent -eq (Join-Path $script:KitRoot 'output')) {
        return $leaf -in @('flclash-override.js','flclash-override.js.dpapi','ai-only.pac','FlClash-AI.ppx')
    }
    $desktop = [Environment]::GetFolderPath("Desktop")
    if ($desktop -and $parent -eq $desktop) { return $leaf -in $script:KitDesktopEntries }
    return ($parent -eq (Join-Path $env:LOCALAPPDATA 'GrokBotLauncher') -and $leaf -in $script:KitLauncherFiles)
}

function New-KitItem($Kind, $Target, $Value) {
    $path = Get-KitRecordPath $Kind $Target
    $before = Get-ManagedValue $Kind $Target
    $prior = $null
    if ([IO.File]::Exists($path)) {
        $record = Read-KitRecord $path
        $prior = [IO.File]::ReadAllText($path)
        $recreate = $Kind -eq 'File' -and $null -eq $before -and $null -eq $record.original -and (Test-KitGeneratedFile $Target)
        # A failed write is retryable only when the recorded pre-write value is intact.
        if ($record.after -cne $before -and -not $recreate) {
            throw "检测到外部修改或未完成写入，已保留：$Target。请检查后使用菜单 [7] 核对快照。"
        }
    } else {
        $record = [pscustomobject]@{ kind=$Kind; target=$Target; original=$before; after=$before; pending=$false }
    }
    return [pscustomobject]@{ record=$record; before=$before; desired=$Value; prior=$prior }
}

function Set-KitRecordState($Item, [bool]$Pending, $Observed) {
    $r = $Item.record
    $r.pending = $Pending
    $r.after = $Observed
    Save-KitRecord $r (Get-KitRecordPath $r.kind $r.target)
}

function Invoke-KitChange($Kind, $Target, [scriptblock]$Change) {
    $ErrorActionPreference = 'Stop'
    [void][IO.Directory]::CreateDirectory($script:StateDir)
    $unit = New-KitItem $Kind $Target $null
    Set-KitRecordState $unit $true $unit.before
    & $Change
    Set-KitRecordState $unit $false (Get-ManagedValue $Kind $Target)
}

# Keep the pre-batch data and previous encrypted records until every write is verified.
function Undo-KitBatch {
    $journal = Join-Path $script:StateDir 'batch.txn'
    if (-not [IO.File]::Exists($journal)) { return }
    $batch = Read-KitRecord $journal
    if (-not $batch.items -or $batch.items.Count -eq 0) { throw '批次日志不完整，已保留供检查。' }
    $issues = 0
    for ($i = $batch.items.Count - 1; $i -ge 0; $i--) {
        $entry = $batch.items[$i]
        $r = $entry.record
        try {
            # 每次写目标之前先落盘 pending 快照。原密文未变，说明尚未触及该项或已经撤销。
            $path = Get-KitRecordPath $r.kind $r.target
            if ([IO.File]::Exists($path)) {
                if ([IO.File]::ReadAllText($path) -ceq $entry.prior) { continue }
            } elseif ($null -eq $entry.prior) { continue }
            else { throw '原快照丢失，保留当前目标' }
            $current = Get-ManagedValue $r.kind $r.target
            if ($current -cne $entry.before) {
                if ($current -cne $entry.desired) { throw '检测到后续更改' }
                Set-ManagedValue $r.kind $r.target $entry.before
                if ((Get-ManagedValue $r.kind $r.target) -cne $entry.before) { throw '恢复校验失败' }
            }
            if ($null -eq $entry.prior) { [IO.File]::Delete($path) }
            else { Write-KitCipher $path $entry.prior }
        } catch {
            $issues++
            Write-Warn "无法恢复本批次目标，已保留现场：$($r.target)"
        }
    }
    if ($issues) { throw "本批次仍有 $issues 项未恢复，请核对冲突后重试。" }
    [IO.File]::Delete($journal)
    Write-Warn '已撤销未完成批次的改动。'
}

function Invoke-KitBatch([object[]]$Items) {
    $ErrorActionPreference = 'Stop'
    [void][IO.Directory]::CreateDirectory($script:StateDir)
    $journal = Join-Path $script:StateDir 'batch.txn'
    if ([IO.File]::Exists($journal)) { throw '有未完成的批次，请先恢复。' }
    foreach ($entry in $Items) {
        $r = $entry.record
        if ((Get-ManagedValue $r.kind $r.target) -cne $entry.before) { throw "准备写入期间目标已变化：$($r.target)" }
    }
    Save-KitRecord @{items=$Items} $journal
    try {
        foreach ($entry in $Items) {
            $r = $entry.record
            if ((Get-ManagedValue $r.kind $r.target) -cne $entry.before) { throw "写入前目标已变化：$($r.target)" }
            Set-KitRecordState $entry $true $entry.before
            Set-ManagedValue $r.kind $r.target $entry.desired
            if ((Get-ManagedValue $r.kind $r.target) -cne $entry.desired) { throw "写入校验失败：$($r.target)" }
            Set-KitRecordState $entry $false $entry.desired
        }
        [IO.File]::Delete($journal)
    } catch {
        Undo-KitBatch
        throw
    }
}

function Restore-KitChanges([string[]]$Kinds = @('User','File','Registry')) {
    if (-not [IO.Directory]::Exists($script:StateDir)) { return }
    Undo-KitBatch
    $restored = $conflicts = $damaged = $failed = 0
    foreach ($path in [IO.Directory]::GetFiles($script:StateDir, '*.dat')) {
        try {
            $record = Read-KitRecord $path
        } catch {
            $damaged++
            Write-Warn "快照损坏或无法解密，已保留：$path"
            continue
        }
        if ($Kinds -notcontains $record.kind) { continue }
        try {
            $current = Get-ManagedValue $record.kind $record.target
            if ($current -cne $record.original) {
                if ($current -cne $record.after) {
                    $conflicts++
                    Write-Warn "存在后续更改或中断，跳过并保留快照：$($record.target)"
                    continue
                }
                Set-ManagedValue $record.kind $record.target $record.original
                if ((Get-ManagedValue $record.kind $record.target) -cne $record.original) { throw '恢复校验失败' }
            }
            [IO.File]::Delete($path)
            $restored++
        } catch {
            $failed++
            Write-Warn "恢复失败，保留快照：$($record.target)"
        }
    }
    $summary = "恢复或核对 $restored 项，冲突 $conflicts 项，损坏 $damaged 项，失败 $failed 项"
    if ($conflicts + $damaged + $failed) { Write-Warn $summary } else { Write-Ok $summary }
}

function New-KitTextItem($Target, [string]$Text, [Text.Encoding]$Encoding = [Text.UTF8Encoding]::new($false)) {
    $bytes = [byte[]]($Encoding.GetPreamble() + $Encoding.GetBytes($Text))
    return New-KitItem File $Target ([Convert]::ToBase64String($bytes))
}
