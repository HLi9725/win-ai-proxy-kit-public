# Run only as a separate process: powershell.exe -NoProfile -File tests/regression.ps1
$ErrorActionPreference = 'Stop'
function Assert-Check($ok,$label) { if (-not $ok) { throw $label }; Write-Host "PASS $label" }
$src = Split-Path $PSScriptRoot
$tmpRoot = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))).FullName
try {
Copy-Item "$src\scripts","$src\templates" $tmpRoot -Recurse
$dir = "$tmpRoot\scripts"
foreach ($file in Get-ChildItem "$dir\*.ps1") {
    $errorsFound = $null
    [void][Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$null,[ref]$errorsFound)
    if ($errorsFound.Count) { throw "$file $errorsFound" }
}
$env:LOCALAPPDATA = $tmpRoot
$env:APPDATA = $tmpRoot
$env:USERPROFILE = $tmpRoot
$PROFILE = "$tmpRoot\profile.ps1"
$fake = @{HTTP_PROXY='original';ProxyOverride='internal'}
function Set-Clipboard { throw 'unexpected clipboard' }
function Start-Process { throw 'unexpected launch' }
function Get-ItemProperty { [pscustomobject]@{ProxyOverride=$fake.ProxyOverride;ProxyServer='private-marker'} }
function Get-Process { }
# Replace Windows adapters in the test copy before invoking any mode.
$state = [IO.File]::ReadAllText("$dir\state.ps1")
$state = $state -replace "(?s)        User \{ return .*?        default", '        User { return $fake[$Target] }
        Registry { return $fake[$Target] }
        default'
$state = $state -replace '(?s)        User \{ \[Environment\].*?\r?\n    \}', '        User { $fake[$Target]=$Value }
        Registry { $fake[$Target]=$Value }
    }'
Assert-Check ($state -notmatch 'EnvironmentVariable|ItemProperty|Get-Item ') 'Windows adapters isolated'
Set-Content "$dir\state.ps1" $state -Encoding UTF8
$launch = [IO.File]::ReadAllText("$dir\03-mode-launchers.ps1").Replace('[Environment]::GetFolderPath("Desktop")','$env:LOCALAPPDATA')
Set-Content "$dir\03-mode-launchers.ps1" $launch -Encoding UTF8
. "$dir\common.ps1"
$configFile = "$tmpRoot\config.local.json"
$cfg = Get-Content "$src\config.example.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$cfg.flclash.subscriptionUrls = @()
$cfg.flclash.airportGroupCandidates = @('test')
$cfg.residentialProxies[0].password = 'private-marker'
$cfg | ConvertTo-Json -Depth 10 | Set-Content $configFile -Encoding UTF8
& "$dir\02-flclash.ps1" -DryRun
& "$dir\03-mode-proxifier.ps1" -DryRun
Assert-Check (!(Test-Path "$tmpRoot\output")) 'dry run no output'
& "$dir\03-mode-global-env.ps1" -Apply
& "$dir\03-mode-global-env.ps1" -Apply
Assert-Check ($fake.HTTP_PROXY -eq 'http://127.0.0.1:7890') 'global mode'
$settings = "$tmpRoot\.claude\settings.json"
$original = '{"env":{"KEEP":"demo","HTTP_PROXY":"original"},"theme":"dark"}'
Write-Utf8NoBom $settings $original
& "$dir\03-mode-launchers.ps1"
& "$dir\03-mode-launchers.ps1"
Assert-Check ($fake.HTTP_PROXY -eq 'original' -and $null -eq $fake.ALL_PROXY) 'mode switch restores original'
$obj = Get-Content $settings -Raw | ConvertFrom-Json
Assert-Check ($obj.env.KEEP -eq 'demo' -and $obj.theme -eq 'dark' -and $obj.env.HTTP_PROXY -eq 'http://127.0.0.1:7890') 'Claude merge'
[void][scriptblock]::Create([IO.File]::ReadAllText($PROFILE))
$fakeCli = "$tmpRoot\.local\bin\claude.cmd"
Write-Utf8NoBom $fakeCli '@echo fake-%1'
& {
    $oldPath = $env:PATH
    $env:PATH = Split-Path $fakeCli
    . $PROFILE
    Assert-Check ((claude probe) -eq 'fake-probe') 'CLI from isolated PATH'
    $env:PATH = $oldPath
}
$ff = "$tmpRoot\Mozilla\Firefox\Profiles\fake\user.js"
$pref = 'user_pref("media.peerconnection.enabled", false);'
$initial = "$pref`nuser_pref(`"media.peerconnection.enabled`", true);`n// $pref"
Write-Utf8NoBom $ff $initial
& "$dir\04-firefox-privacy.ps1"
$updated = [IO.File]::ReadAllText($ff)
& "$dir\04-firefox-privacy.ps1"
Assert-Check ((Get-WebRtcState $updated) -eq 'false' -and $updated -ceq [IO.File]::ReadAllText($ff)) 'Firefox precedence and idempotence'
foreach ($policy in 'direct','subscription','reject','residential') {
    $cfg.flclash.fallbackPolicy = $policy
    $cfg | ConvertTo-Json -Depth 10 | Set-Content $configFile -Encoding UTF8
    & "$dir\02-flclash.ps1" -NoClipboard -IpMode static -NonInteractive
    $encrypted = [IO.File]::ReadAllText("$tmpRoot\output\flclash-override.js.dpapi")
    $js = Unprotect-KitText $encrypted
    Assert-Check ($encrypted -notmatch 'private-marker' -and $js -match 'private-marker') 'encrypted output'
    $OutputEncoding = [Text.UTF8Encoding]::new($false)
    ($js + "`n" + @"
const assert=require('assert');
assert.throws(()=>main({}));
const c=main({'proxy-groups':[{name:'test'}],rules:['DOMAIN,internal,DIRECT','MATCH,DIRECT']});
const expected={direct:'MATCH,DIRECT',subscription:'MATCH,DIRECT',reject:'MATCH,REJECT',residential:'MATCH,美国住宅出口'};
if ('$policy' === 'direct') {
  assert(!c.rules.includes('DOMAIN,internal,DIRECT'));
} else {
  assert(c.rules.includes('DOMAIN,internal,DIRECT'));
}
assert.equal(c.rules.filter(r=>r.startsWith('MATCH,')).length,1);
assert.equal(c.rules.find(r=>r.startsWith('MATCH,')),expected['$policy']);
assert(c.rules.some(r=>r.includes('Claude.exe,美国住宅出口')));
"@) | node -
    Assert-Check ($LASTEXITCODE -eq 0) "routing $policy"
}
Assert-Check ($fake.ProxyOverride -ne 'internal') 'registry append'
[IO.File]::AppendAllText($PROFILE, '# user change')
Restore-KitChanges
Assert-Check ($fake.ProxyOverride -eq 'internal' -and [IO.File]::ReadAllText($settings) -ceq $original -and [IO.File]::ReadAllText($ff) -ceq $initial) 'restore original files and registry'
Assert-Check ((Test-Path $PROFILE) -and !(Test-Path "$tmpRoot\GrokBotLauncher\claude-proxy.cmd")) 'preserve conflict and remove generated file'
$doctor = [IO.File]::ReadAllText("$dir\05-doctor.ps1")
$doctor = $doctor.Replace('[Environment]::GetEnvironmentVariable($k, $scope)',"'private-marker'") -replace '(?m)^\$portOpen = .*', '$portOpen = $false'
Set-Content "$dir\05-doctor.ps1" $doctor -Encoding UTF8
$log = & "$dir\05-doctor.ps1" *>&1 | Out-String
Assert-Check ($log -match 'HTTP_PROXY' -and $log -notmatch 'private-marker') 'doctor redaction'
$empty = "$tmpRoot\empty.txt"
[IO.File]::WriteAllText($empty,'')
Invoke-KitChange File $empty { Write-Utf8NoBom $empty 'changed' }
Restore-KitChanges
Assert-Check ((Test-Path $empty) -and (Get-Item $empty).Length -eq 0) 'restore empty file'
$crashFile = "$tmpRoot\crash.txt"
[IO.File]::WriteAllText($crashFile,'orig')
$threw = $false
try { Invoke-KitChange File $crashFile { Write-Utf8NoBom $crashFile 'partial'; throw 'boom' } } catch { $threw = $true }
Assert-Check $threw 'pending guard propagated error'
$blocked = $false
try { Invoke-KitChange File $crashFile { Write-Utf8NoBom $crashFile 'overwrite' } } catch { $blocked = $true }
Assert-Check ($blocked -and [IO.File]::ReadAllText($crashFile) -ceq 'partial') 'pending guard blocks overwrite'
$largeFile = "$tmpRoot\large.bin"
$largeOrig = New-Object byte[] 102400
for ($i = 0; $i -lt $largeOrig.Length; $i++) { $largeOrig[$i] = [byte]($i % 251) }
[IO.File]::WriteAllBytes($largeFile, $largeOrig)
Invoke-KitChange File $largeFile { [IO.File]::WriteAllBytes($largeFile, [byte[]]@(1,2,3,4)) }
Restore-KitChanges
$largeAfter = [IO.File]::ReadAllBytes($largeFile)
Assert-Check ($largeAfter.Length -eq 102400 -and $largeAfter[1000] -eq $largeOrig[1000]) 'DPAPI >100KB snapshot and restore'
$skipClashScript = "$tmpRoot\com.follow\clash\scripts\existing.js"
Write-Utf8NoBom $skipClashScript 'const main = (c) => c;'
Remove-Item $configFile -Force -ErrorAction SilentlyContinue
Remove-Item "$tmpRoot\output\flclash-override.js.dpapi" -Force -ErrorAction SilentlyContinue
& "$dir\02-flclash.ps1" -SkipIfConfigured
Assert-Check (!(Test-Path "$tmpRoot\output\flclash-override.js.dpapi")) 'SkipIfConfigured skips existing FlClash without config.local.json'
# Test subscription (no static IP) mode even when residential credentials exist in config
$subCfgFile = "$tmpRoot\sub-config.json"
$subCfg = Get-Content "$src\config.example.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$subCfg.flclash.airportGroupCandidates = @('test')
$subCfg.flclash.ipMode = 'auto'
$subCfg.flclash.fallbackPolicy = 'direct'
$subCfg.residentialProxies[0].password = 'private-marker'
$subCfg | ConvertTo-Json -Depth 10 | Set-Content $subCfgFile -Encoding UTF8
& "$dir\02-flclash.ps1" -ConfigPath $subCfgFile -IpMode subscription -NoClipboard -NonInteractive
$subOut = "$tmpRoot\output\flclash-override.js"
$subJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
Assert-Check ($subJs -notmatch 'private-marker') 'subscription mode never leaks residential credentials'
$OutputEncoding = [Text.UTF8Encoding]::new($false)
($subJs + "`n" + @'
const assert=require('assert');
const origProxies=[{name:'HK-01',type:'ss'},{name:'US-01',type:'ss'}];
const c=main({'proxy-groups':[{name:'test'},{name:'US-Auto'}],proxies:origProxies.slice(),rules:['DOMAIN,internal,DIRECT','MATCH,DIRECT']});
assert.equal(c.proxies.length, 2);
assert.equal(c['proxy-groups'][0].name, 'AI专属出口');
assert.deepEqual(c['proxy-groups'][0].proxies, ['test','US-Auto','HK-01','US-01']);
assert(c.rules.some(r=>r.includes('Claude.exe,AI专属出口')));
assert(c.rules.some(r=>r.includes('firefox.exe,AI专属出口')));
assert.equal(c.rules[c.rules.length-1], 'MATCH,DIRECT');
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'subscription mode routing and group selection'
# Test auto mode falls back to subscription when residentialProxies is empty
Restore-KitChanges
Assert-Check (!(Test-Path $subOut)) 'Restore-KitChanges removes plain override'
$subCfg.residentialProxies = @()
$subCfg | ConvertTo-Json -Depth 10 | Set-Content $subCfgFile -Encoding UTF8
& "$dir\02-flclash.ps1" -ConfigPath $subCfgFile -NoClipboard -NonInteractive
Assert-Check (Test-Path $subOut) 'auto mode with empty residentialProxies generates plain override'
Restore-KitChanges
Assert-Check (!(Test-Path $subOut)) 'Restore-KitChanges cleans up auto-mode plain override'
# Test invalid residential proxy port is rejected in static mode
$badPortCfg = Get-Content "$src\config.example.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$badPortCfg.flclash.airportGroupCandidates = @('test')
$badPortCfg.residentialProxies[0].port = 99999
$badPortFile = "$tmpRoot\bad-port.json"
$badPortCfg | ConvertTo-Json -Depth 10 | Set-Content $badPortFile -Encoding UTF8
$badPortRejected = $false
try { & "$dir\02-flclash.ps1" -ConfigPath $badPortFile -IpMode static -DryRun -NoClipboard -NonInteractive } catch { $badPortRejected = $true }
Assert-Check $badPortRejected 'invalid residential port rejected'
} finally {
    if ($tmpRoot -and (Test-Path $tmpRoot)) { Remove-Item $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
