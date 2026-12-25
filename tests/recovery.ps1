# Runs inside regression.ps1 after replacing Windows adapters and redirecting all paths.
if (-not $fake -or $env:LOCALAPPDATA -ne $tmpRoot -or $script:KitRoot -ne $tmpRoot) {
    throw 'Requires the isolated regression harness'
}

function Assert-Blocked([scriptblock]$Action, $Label) {
    $caught = $false
    try { & $Action | Out-Null } catch { $caught = $true }
    Assert-Check $caught $Label
}

# A second process uses the same state path but another copy of the entry point.
$other = Join-Path $tmpRoot 'other'
[void][IO.Directory]::CreateDirectory($other)
Copy-Item "$dir\*.ps1" $other
$lock = Enter-KitLock
try {
    $checkCmd = "try { & '$other\02-flclash.ps1' -DryRun; exit 8 } catch { if (" + '$_.Exception.Message' + " -match '正在运行') { exit 29 }; exit 9 }"
    $probePath = Join-Path $tmpRoot 'mutex-test.ps1'
    Set-Content -LiteralPath $probePath -Value $checkCmd -Encoding UTF8
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $probePath
    Assert-Check ($LASTEXITCODE -eq 29) 'second PowerShell process blocked across repository copies'
} finally { $lock.ReleaseMutex(); $lock.Dispose() }

$probePath = Join-Path $tmpRoot 'mutex-released.ps1'
$cmdProbe = "`$ErrorActionPreference = 'Stop'; . '$dir\common.ps1'; " + '$m = Enter-KitLock; $m.ReleaseMutex(); $m.Dispose(); exit 0'
Set-Content -LiteralPath $probePath -Value $cmdProbe -Encoding UTF8
& powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $probePath
Assert-Check ($LASTEXITCODE -eq 0) 'second process can start after lock release'

$fake['failOnce'] = 'ALL_PROXY'
Assert-Blocked { & "$dir\03-mode-global-env.ps1" -ConfigPath $configFile -Apply -SkipVerify } 'third environment write fails'
Assert-Check (-not $fake.ContainsKey('failOnce') -and $fake.ProxyOverride -ceq 'internal' -and $fake.HTTP_PROXY -ceq 'original' -and $null -eq $fake.HTTPS_PROXY -and $null -eq $fake['ALL_PROXY']) 'registry and previous user variables rolled back together'
Assert-Check ([IO.Directory]::GetFiles($script:StateDir, '*.dat').Count -eq 0) 'aborted global batch leaves no extra snapshots'

# Simulate access denied during mutex construction without elevating either process.
& {
    $body = (Get-Command Enter-KitLock).Definition -replace '(?m)^ *\$mutex = \[Threading.Mutex\]::new.*$', 'throw [UnauthorizedAccessException]::new()'
    $notice = ''
    try { & ([scriptblock]::Create($body)) } catch { $notice = $_.Exception.Message }
    Assert-Check ($notice -match '代理工具正在运行') 'access-denied mutex shows friendly message'
}
$deskNames = @('Grok Bot (代理启动).lnk','Grok Build (代理启动).lnk','Claude (代理启动).lnk','Antigravity-Clash.cmd')
foreach ($name in $deskNames) {
    $link = Join-Path $tmpRoot $name
    Invoke-KitBatch @((New-KitTextItem $link 'first'))
    [IO.File]::Delete($link)
    Invoke-KitBatch @((New-KitTextItem $link 'recreated'))
    Assert-Check ([IO.File]::ReadAllText($link) -ceq 'recreated') "desktop regeneration: $name"
}
Restore-KitChanges
$link = Join-Path $tmpRoot $deskNames[0]
Write-Utf8NoBom $link 'user'
Invoke-KitBatch @((New-KitTextItem $link 'managed'))
[IO.File]::Delete($link)
Assert-Blocked { New-KitTextItem $link 'overwrite' } 'pre-existing deleted desktop shortcut protected'
Write-Utf8NoBom $link 'user'
Restore-KitChanges
[IO.File]::Delete($link)
$badPath = Join-Path $tmpRoot 'occupied'
[void][IO.Directory]::CreateDirectory($badPath)
Assert-Blocked { Save-KitRecord @{x=1} $badPath } 'record destination unavailable'
Assert-Check (-not [IO.File]::Exists("$badPath.tmp")) 'temporary record removed on move failure'

$owned = Join-Path $tmpRoot 'user-settings.json'
Invoke-KitChange File $owned { Write-Utf8NoBom $owned 'first' }
[IO.File]::Delete($owned)
Assert-Blocked { Invoke-KitChange File $owned { Write-Utf8NoBom $owned 'second' } } 'deleted user setting is not a ZIP output'
foreach ($pair in @(@('User','HTTP_PROXY'),@('Registry','ProxyOverride'))) {
    $k = $pair[1]
    $old = $fake[$k]
    Invoke-KitChange $pair[0] $k { $fake[$k]='managed' }
    $fake[$k] = $old
    Assert-Blocked { Invoke-KitChange $pair[0] $k { $fake[$k]='changed' } } "manual restore protected for $k"
    Assert-Check ($fake[$k] -ceq $old) "preserved original $k"
}
Restore-KitChanges

$retryPath = Join-Path $tmpRoot 'retry.txt'
Invoke-KitChange File $retryPath { Write-Utf8NoBom $retryPath 'one' }
Assert-Blocked { Invoke-KitChange File $retryPath { throw 'simulated no-write failure' } } 'write error propagated'
Invoke-KitChange File $retryPath { Write-Utf8NoBom $retryPath 'two' }
Assert-Check ([IO.File]::ReadAllText($retryPath) -ceq 'two') 'retry succeeds after no-write failure'
try { Invoke-KitChange File $retryPath { throw 'no-write' } } catch {}
$badRecord = Join-Path $script:StateDir 'broken.dat'
[IO.File]::WriteAllText($badRecord,'bad')
$summaryText = Restore-KitChanges *>&1 | Out-String
Assert-Check ($summaryText -match '损坏 1 项' -and [IO.File]::Exists($badRecord) -and -not [IO.File]::Exists($retryPath)) 'bad record isolated while safe pending item rolls back'
[IO.File]::Delete($badRecord)

# Simulate the second target being locked after preflight.
$a = Join-Path $tmpRoot 'first.txt'
$b = Join-Path $tmpRoot 'second.txt'
Write-Utf8NoBom $a 'original'
Write-Utf8NoBom $b 'prior'
Invoke-KitBatch @((New-KitTextItem $a 'v1'))
$batchPlan = @((New-KitTextItem $a 'v2'),(New-KitTextItem $b 'other'))
$busy = [IO.File]::Open($b,'Open','Read','Read')
try { Assert-Blocked { Invoke-KitBatch $batchPlan } 'locked second item fails batch' }
finally { $busy.Dispose() }
Assert-Check ([IO.File]::ReadAllText($a) -ceq 'v1' -and [IO.File]::ReadAllText($b) -ceq 'prior') 'batch restores previous version'
$journal = Join-Path $script:StateDir 'batch.txn'
Assert-Check (-not [IO.File]::Exists($journal)) 'failed batch cleaned after verified undo'
Save-KitRecord @{items=$batchPlan} $journal
Set-KitRecordState $batchPlan[0] $true $batchPlan[0].before
Write-Utf8NoBom $a 'v2'
Undo-KitBatch
Assert-Check ([IO.File]::ReadAllText($a) -ceq 'v1') 'interrupted batch recovers pre-write data'
Restore-KitChanges
Assert-Check ([IO.File]::ReadAllText($a) -ceq 'original') 'prior rollback baseline survives batch failure'

# Simulate the first write triggering an unrelated edit to the next target.
foreach ($withPrior in @($false, $true)) {
    if ($withPrior) { Invoke-KitBatch @((New-KitTextItem $b 'tracked')) }
    & {
        $originalSetter = (Get-Command Set-ManagedValue).ScriptBlock
        function Set-ManagedValue($Kind,$Target,$Value) {
            & $originalSetter $Kind $Target $Value
            if ($Target -eq $a -and [IO.File]::ReadAllText($a) -ceq 'trigger') {
                Write-Utf8NoBom $b 'external'
            }
        }
        $race = @((New-KitTextItem $a 'trigger'),(New-KitTextItem $b 'desired'))
        $reason = ''
        try { Invoke-KitBatch $race } catch { $reason = $_.Exception.Message }
        Assert-Check ($reason -match '写入前目标已变化') "concurrent edit detected, previous snapshot=$withPrior"
    }
    Assert-Check (-not [IO.File]::Exists($journal) -and [IO.File]::ReadAllText($a) -ceq 'original' -and [IO.File]::ReadAllText($b) -ceq 'external') "untouched external edit preserved and journal released, previous snapshot=$withPrior"
    Invoke-KitBatch @((New-KitTextItem $a 'retry'))
    Restore-KitChanges
    Assert-Check ([IO.File]::ReadAllText($a) -ceq 'original') 'future batch and rollback can run'
}
Write-Utf8NoBom $b 'external'
Restore-KitChanges
$recoveryPlan = @((New-KitTextItem $a 'intended'))
Save-KitRecord @{items=$recoveryPlan} $journal
Set-KitRecordState $recoveryPlan[0] $true $recoveryPlan[0].before
Write-Utf8NoBom $a 'external'
Assert-Blocked { Undo-KitBatch } 'external edit to touched target still blocks automatic undo'
Assert-Check ([IO.File]::Exists($journal) -and [IO.File]::ReadAllText($a) -ceq 'external') 'touched target preserved for review'
Write-Utf8NoBom $a 'original'
Undo-KitBatch

$renderArgs = @{ConfigPath=$configFile; IpMode='subscription';NoClipboard=$true;NonInteractive=$true;SkipVerify=$true}
& "$dir\02-flclash.ps1" @renderArgs
$pacFile = "$tmpRoot\output\ai-only.pac"
$plain = "$tmpRoot\output\flclash-override.js"
$prevJs = [IO.File]::ReadAllText($plain)
$prevPac = [IO.File]::ReadAllText($pacFile)
$directFile = Join-Path $tmpRoot 'check-direct.json'
$cfg.flclash.ipMode = 'subscription'
$cfg | ConvertTo-Json -Depth 10 | Set-Content $directFile -Encoding UTF8
$cfg.flclash.ipMode = 'auto'
$oldPath = $env:PATH
try {
    $env:PATH = $tmpRoot
    $renderLog = & "$dir\02-flclash.ps1" -NonInteractive -NoClipboard -ConfigPath $directFile *>&1 | Out-String
    Assert-Check ($renderLog -match '跳过 JS 和 PAC' -and $renderLog -notmatch '校验未通过|语法校验通过') 'post-render check without Node warns only'
    $allLog = & "$dir\05-doctor.ps1" -Scope all -ConfigPath $directFile *>&1 | Out-String
    Assert-Check ($allLog -match '未启用模式 1' -and $allLog -match '跳过 JS 和 PAC' -and $allLog -notmatch '校验未通过|语法校验通过') 'all without launchers and Node does not report failure'
    $strictLog = & "$dir\05-doctor.ps1" -Scope launchers -ConfigPath $directFile *>&1 | Out-String
    Assert-Check ($strictLog -match '缺少 Codex CLI 启动器') 'launcher scope always requires Codex command'
    $marker = Join-Path $tmpRoot 'GrokBotLauncher\claude-proxy.cmd'
    Write-Utf8NoBom $marker 'mode1'
    $markedLog = & "$dir\05-doctor.ps1" -Scope all -ConfigPath $directFile *>&1 | Out-String
    Assert-Check ($markedLog -match '缺少 Codex CLI 启动器') 'partial launcher installation still detected'
    [IO.File]::Delete($marker)
    $cfg.flclash.ipMode = 'follow'
    $cfg | ConvertTo-Json -Depth 10 | Set-Content $directFile -Encoding UTF8
    $cfg.flclash.ipMode = 'auto'
    $mismatch = & "$dir\05-doctor.ps1" -Scope all -ConfigPath $directFile *>&1 | Out-String
    Assert-Check ($mismatch -match '覆写内容与当前配置' -and $mismatch -match '临时选择了其他出口') 'no Node still checks template and explains interactive mode mismatch'
} finally { $env:PATH = $oldPath }
[IO.File]::AppendAllText($pacFile,'// manual edit')
$renderArgs.IpMode = 'follow'
Assert-Blocked { & "$dir\02-flclash.ps1" @renderArgs } 'PAC conflict blocks JS update'
Assert-Check ([IO.File]::ReadAllText($plain) -ceq $prevJs) 'no partial JS during preflight failure'
function Check-Render($Mode) {
    & "$dir\05-doctor.ps1" -Scope flclash -EffectiveIpMode $Mode -ConfigPath $configFile *>&1 | Out-String
}
Assert-Check ((Check-Render 'subscription') -match 'PAC 内容与当前配置') 'changed PAC rejected'
[IO.File]::Delete($pacFile)
Assert-Check ((Check-Render 'subscription') -match 'PAC 缺失') 'missing PAC rejected'
Write-Utf8NoBom $pacFile $prevPac
$pacTemplate = "$tmpRoot\templates\ai-only.pac.tpl"
$beforeTemplate = [IO.File]::ReadAllText($pacTemplate)
try {
    [IO.File]::AppendAllText($pacTemplate,'(')
    [IO.File]::AppendAllText($pacFile,'(')
    Assert-Check ((Check-Render 'subscription') -match '校验未通过') 'syntax error caught even when PAC matches template'
} finally {
    Write-Utf8NoBom $pacTemplate $beforeTemplate
    Write-Utf8NoBom $pacFile $prevPac
}
Assert-Check ((Check-Render 'static') -match '覆写文件缺失') 'static cannot pass with stale plain JS'
Assert-Check ((Check-Render 'follow') -match '覆写内容与当前') 'wrong mode rejected'
$renderArgs.IpMode = 'static'
& "$dir\02-flclash.ps1" @renderArgs
Assert-Check ((Check-Render 'static') -match '模式、配置、PAC 及语法校验通过') 'encrypted output verified in memory'
$sealed = "$plain.dpapi"
$cipherText = [IO.File]::ReadAllText($sealed)
Write-Utf8NoBom $sealed 'broken'
Assert-Check ((Check-Render 'static') -match '无法解密') 'bad DPAPI content rejected'
Write-Utf8NoBom $sealed $cipherText
Restore-KitChanges

$cmdFile = "$tmpRoot\GrokBotLauncher\codex-proxy.cmd"
function Check-Launcher {
    & "$dir\05-doctor.ps1" -Scope launchers -ConfigPath $configFile *>&1 | Out-String
}
[void][IO.Directory]::CreateDirectory((Split-Path $cmdFile))
[IO.File]::WriteAllText($cmdFile,'')
Assert-Check ((Check-Launcher) -match 'Codex CLI 启动器为空') 'empty Codex command rejected'
Write-Utf8NoBom $cmdFile (Get-CodexCommand 'http://127.0.0.1:1' 'bad')
Assert-Check ((Check-Launcher) -match '代理配置已过期') 'wrong Codex proxy rejected'
Write-Utf8NoBom $cmdFile (Get-CodexCommand (Get-ProxyUrl $cfg) (Get-NoProxyString $cfg))
$oldPath = $env:PATH
try {
    $env:PATH = $tmpRoot
    Assert-Check ((Check-Launcher) -match '未找到可用 CLI') 'missing CLI detected'
    Write-Utf8NoBom "$tmpRoot\npm\codex.cmd" '@echo dummy'
    Assert-Check ((Check-Launcher) -match '已找到 npm 备用命令') 'Codex npm fallback checked without execution'
    [IO.File]::Delete("$tmpRoot\npm\codex.cmd")
} finally { $env:PATH = $oldPath }
[IO.File]::Delete($cmdFile)

# WinHTTP binary settings parser tests (direct, FlClash residue, scheme-prefixed, malformed)
$whDirect = [byte[]]@(0x28,0,0,0, 0,0,0,0, 0x01,0,0,0, 0,0,0,0, 0,0,0,0)
Assert-Check ((Get-WinHttpProxyString -Bytes $whDirect) -eq '') 'WinHTTP direct settings parsed as empty'
$whStr = [Text.Encoding]::ASCII.GetBytes('127.0.0.1:7890')
$whSet = [byte[]](@(0x28,0,0,0, 0,0,0,0, 0x03,0,0,0) + [BitConverter]::GetBytes([int]$whStr.Length) + $whStr)
Assert-Check ((Get-WinHttpProxyString -Bytes $whSet) -ceq '127.0.0.1:7890') 'WinHTTP FlClash residue detected'
$whMultiStr = [Text.Encoding]::ASCII.GetBytes('http=127.0.0.1:7890;https=127.0.0.1:7890')
$whMulti = [byte[]](@(0x28,0,0,0, 0,0,0,0, 0x02,0,0,0) + [BitConverter]::GetBytes([int]$whMultiStr.Length) + $whMultiStr)
Assert-Check ((Get-WinHttpProxyString -Bytes $whMulti) -ceq 'http=127.0.0.1:7890;https=127.0.0.1:7890') 'WinHTTP scheme-prefixed proxy detected'
Assert-Check ((Get-WinHttpProxyString -Bytes $null) -eq '' -and (Get-WinHttpProxyString -Bytes ([byte[]]@(1,2,3))) -eq '') 'WinHTTP null or short bytes handled safely'
