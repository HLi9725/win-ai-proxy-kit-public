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
                [IO.File]::WriteAllBytes($Target, [Convert]::FromBase64String($Value))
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
    $json = $Record | ConvertTo-Json -Compress
    $cipher = Protect-KitText $json
    $tmp = "$Path.tmp"
    [IO.File]::WriteAllText($tmp, $cipher)
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, "$Path.old"); [IO.File]::Delete("$Path.old") }
    else { [IO.File]::Move($tmp, $Path) }
}

function Read-KitRecord($Path) {
    $json = Unprotect-KitText ([IO.File]::ReadAllText($Path))
    return ($json | ConvertFrom-Json -ErrorAction Stop)
}

function Invoke-KitChange($Kind, $Target, [scriptblock]$Change) {
    $ErrorActionPreference = 'Stop'
    [void][IO.Directory]::CreateDirectory($script:StateDir)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $id = [Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("$Kind|$Target".ToLowerInvariant()))).Replace('/','_') }
    finally { $sha.Dispose() }
    $path = Join-Path $script:StateDir "$id.dat"
    $before = Get-ManagedValue $Kind $Target
    if ([IO.File]::Exists($path)) {
        $record = Read-KitRecord $path
        $returnedToOriginal = (-not $record.pending) -and ($record.original -ceq $before)
        if ($record.pending -or ((-not $returnedToOriginal) -and ($record.after -cne $before))) {
            throw "检测到外部修改或未完成写入，已保留：$Target"
        }
    } else {
        $record = [pscustomobject]@{ kind=$Kind; target=$Target; original=$before; after=$before; pending=$false }
    }
    $record.pending = $true
    Save-KitRecord $record $path
    & $Change
    $record.after = Get-ManagedValue $Kind $Target
    $record.pending = $false
    Save-KitRecord $record $path
}

function Restore-KitChanges([string[]]$Kinds = @('User','File','Registry')) {
    if (-not [IO.Directory]::Exists($script:StateDir)) { return }
    foreach ($path in [IO.Directory]::GetFiles($script:StateDir, '*.dat')) {
        $record = Read-KitRecord $path
        if ($Kinds -notcontains $record.kind) { continue }
        $current = Get-ManagedValue $record.kind $record.target
        if ($current -cne $record.original) {
            if ($record.pending -or $current -cne $record.after) {
                Write-Warn "存在后续更改或中断，跳过并保留快照：$($record.target)"
                continue
            }
            Set-ManagedValue $record.kind $record.target $record.original
            if ((Get-ManagedValue $record.kind $record.target) -cne $record.original) { throw "恢复失败：$($record.target)" }
            Write-Ok "已恢复：$($record.target)"
        }
        [IO.File]::Delete($path)
    }
}
