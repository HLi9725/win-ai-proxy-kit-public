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
function Get-NetTCPConnection { }
# Replace Windows adapters in the test copy before invoking any mode.
$state = [IO.File]::ReadAllText("$dir\state.ps1")
$state = $state -replace "(?s)        User \{ return .*?        default", '        User { return $fake[$Target] }
        Registry { return $fake[$Target] }
        default'
$state = $state -replace '(?s)        User \{ \[Environment\].*?\r?\n    \}', '        User {
            if ($fake["failOnce"] -eq $Target) { $fake.Remove("failOnce"); throw "simulated write failure" }
            $fake[$Target]=$Value
        }
        Registry { $fake[$Target]=$Value }
    }'
Assert-Check ($state -notmatch 'EnvironmentVariable|ItemProperty|Get-Item ') 'Windows adapters isolated'
$state = $state.Replace('[Environment]::GetFolderPath("Desktop")','$env:LOCALAPPDATA')
Set-Content "$dir\state.ps1" $state -Encoding UTF8
$launch = [IO.File]::ReadAllText("$dir\03-mode-launchers.ps1").Replace('[Environment]::GetFolderPath("Desktop")','$env:LOCALAPPDATA')
Set-Content "$dir\03-mode-launchers.ps1" $launch -Encoding UTF8
$doctorSrc = [IO.File]::ReadAllText("$dir\05-doctor.ps1")
$doctorSrc = $doctorSrc.Replace('[Environment]::GetEnvironmentVariable($k, $scopeName)', '$(if ($fake.ContainsKey($k)) { $fake[$k] } else { $null })')
$doctorSrc = $doctorSrc.Replace('[Environment]::GetEnvironmentVariable($k, "User")', '$(if ($fake.ContainsKey($k)) { $fake[$k] } else { $null })')
$doctorSrc = $doctorSrc.Replace('[Environment]::GetFolderPath("Desktop")', '$env:LOCALAPPDATA')
$doctorSrc = $doctorSrc -replace '(?m)^\s*\$script:PortOpen = Test-LocalPortOpen .*', '    $script:PortOpen = $false'
Set-Content "$dir\05-doctor.ps1" $doctorSrc -Encoding UTF8
. "$dir\common.ps1"
$configFile = "$tmpRoot\config.local.json"
$cfg = Get-Content "$src\config.example.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$cfg.flclash.advancedRouting = $true
$cfg.flclash.subscriptionUrls = @()
$cfg.flclash.airportGroupCandidates = @('test')
$cfg.residentialProxies[0].server = '198.18.0.10'
$cfg.residentialProxies[0].username = 'demo-user'
$cfg.residentialProxies[0].password = 'private-marker'
$cfg.residentialProxies[0].enabled = $true
if ($cfg.residentialProxies.Count -gt 1) { $cfg.residentialProxies[1].enabled = $false }
$cfg | ConvertTo-Json -Depth 10 | Set-Content $configFile -Encoding UTF8
& "$dir\02-flclash.ps1" -DryRun
& "$dir\03-mode-proxifier.ps1" -DryRun
Assert-Check (!(Test-Path "$tmpRoot\output")) 'dry run no output'
. "$PSScriptRoot\recovery.ps1"
# First simulate a clean machine upgrading from global mode. All Windows adapters
# are fake, and the Node probe intercepts socket creation before DNS or TCP.
$fake.Remove('HTTP_PROXY')
& "$dir\03-mode-global-env.ps1" -Apply -SkipVerify
& "$dir\03-mode-launchers.ps1" -SkipVerify
foreach ($key in $script:ProxyEnvKeys) {
    if ($null -ne $fake[$key]) { throw "global setting survived: $key" }
}
$probeEnv = $fake | ConvertTo-Json -Compress
$probe = @'
const assert = require("assert");
const http = require("http");
const net = require("net");
const seen = [];
net.Socket.prototype.connect = function (...args) {
  const options = Array.isArray(args[0]) ? args[0][0] : args[0];
  seen.push([options.host, Number(options.port)]);
  process.nextTick(() => this.destroy(new Error("OFFLINE")));
  return this;
};
const agent = new http.Agent({proxyEnv: simulatedEnv});
for (const host of ["workbuddy.cn", "api.deepseek.com", "new-login.unknown.test"]) {
  http.get("http://" + host, {agent}).on("error", () => {});
  assert.deepStrictEqual(seen.at(-1), [host, 80]);
}
'@
("const simulatedEnv = $probeEnv;" + $probe) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'closed FlClash after migration: WorkBuddy, DeepSeek and unknown login host bypass proxy'
$codexText = [IO.File]::ReadAllText("$tmpRoot\GrokBotLauncher\codex-proxy.cmd")
Assert-Check ($codexText -match 'setlocal' -and $codexText -match 'HTTPS_PROXY=http://127.0.0.1:7890' -and $codexText -match 'codex.exe %\*' -and $codexText -notmatch 'claude') 'Codex command uses local proxy environment only'
Restore-KitChanges
$fake.HTTP_PROXY = 'original'
$globalLog = & "$dir\03-mode-global-env.ps1" -Apply *>&1 | Out-String
Assert-Check ($fake.ProxyOverride -match 'workbuddy.cn') 'global mode appends bypass'
Assert-Check ($globalLog -match '5 个 User 级全局代理环境变量均已按配置写入') 'global-env auto-verify passes'
& "$dir\03-mode-global-env.ps1" -Apply
Assert-Check ($fake.HTTP_PROXY -eq 'http://127.0.0.1:7890') 'global mode'
$settings = "$tmpRoot\.claude\settings.json"
$original = '{"env":{"KEEP":"demo","HTTP_PROXY":"original"},"theme":"dark"}'
Write-Utf8NoBom $settings $original
$launchLog = & "$dir\03-mode-launchers.ps1" *>&1 | Out-String
Assert-Check (($launchLog -match 'Claude Code 配置已生效') -and ($launchLog -match 'CMD 辅助脚本已生成')) 'launchers auto-verify passes'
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
$ffLog = & "$dir\04-firefox-privacy.ps1" *>&1 | Out-String
Assert-Check ($ffLog -match '1/1 个配置目录已保护') 'firefox auto-verify passes'
$updated = [IO.File]::ReadAllText($ff)
& "$dir\04-firefox-privacy.ps1" -SkipVerify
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
Assert-Check ($fake.ProxyOverride -eq 'internal') 'default mode restores registry and rendering leaves it unchanged'
[IO.File]::AppendAllText($PROFILE, '# user change')
Restore-KitChanges
Assert-Check ($fake.ProxyOverride -eq 'internal' -and [IO.File]::ReadAllText($settings) -ceq $original -and [IO.File]::ReadAllText($ff) -ceq $initial) 'restore original files and registry'
Assert-Check ((Test-Path $PROFILE) -and !(Test-Path "$tmpRoot\GrokBotLauncher\claude-proxy.cmd")) 'preserve conflict and remove generated file'
$prevHttp = $fake['HTTP_PROXY']
$fake['HTTP_PROXY'] = 'private-marker'
$log = & "$dir\05-doctor.ps1" *>&1 | Out-String
if ($null -eq $prevHttp) { $fake.Remove('HTTP_PROXY') } else { $fake['HTTP_PROXY'] = $prevHttp }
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

# Test subscription (no static IP) mode even when valid residential credentials exist in config
$subCfgFile = "$tmpRoot\sub-config.json"
$subCfg = Get-Content "$src\config.example.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$subCfg.flclash.airportGroupCandidates = @('test')
$subCfg.flclash.advancedRouting = $true
$subCfg.flclash.aiBrowsers = @('firefox')
$subCfg.flclash.ipMode = 'auto'
$subCfg.flclash.fallbackPolicy = 'direct'
$subCfg.residentialProxies[0].server = '198.18.0.10'
$subCfg.residentialProxies[0].username = 'demo-user'
$subCfg.residentialProxies[0].password = 'private-marker'
$subCfg.residentialProxies[0].enabled = $true
$subCfg | ConvertTo-Json -Depth 10 | Set-Content $subCfgFile -Encoding UTF8
& "$dir\02-flclash.ps1" -ConfigPath $subCfgFile -IpMode subscription -NoClipboard -NonInteractive
$subOut = "$tmpRoot\output\flclash-override.js"
$subJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
Assert-Check ($subJs -notmatch 'private-marker') 'subscription mode never leaks residential credentials'
$OutputEncoding = [Text.UTF8Encoding]::new($false)
($subJs + "`n" + @'
const assert=require('assert');
// Standard matching group
const origProxies=[{name:'HK-01',type:'ss'},{name:'US-01',type:'ss'}];
const c=main({'proxy-groups':[{name:'test',type:'select'},{name:'US-Auto',type:'url-test'}],proxies:origProxies.slice(),rules:['DOMAIN,internal,DIRECT','MATCH,DIRECT']});
assert.equal(c.proxies.length, 2);
assert.equal(c['proxy-groups'][0].name, 'AI专属出口');
assert.deepEqual(c['proxy-groups'][0].proxies, ['test','US-Auto','HK-01','US-01']);
assert(c.rules.some(r=>r.includes('Claude.exe,AI专属出口')));
assert(c.rules.some(r=>r.includes('firefox.exe,AI专属出口')));
assert.equal(c.rules[c.rules.length-1], 'MATCH,DIRECT');

// (a) Unlisted custom group "My VPN" auto-detected
const c2=main({'proxy-groups':[{name:'AutoFast',type:'url-test'},{name:'My VPN',type:'select',proxies:['US-01']}],proxies:[{name:'US-01',type:'ss'}]});
assert.equal(c2['proxy-groups'][0].name, 'AI专属出口');
assert.equal(c2['proxy-groups'][0].proxies[0], 'My VPN');
assert(!c2.rules.some(r=>r.includes('github.com,')));

// (b) Zero proxy-groups + standalone nodes + info nodes filtered
const c3=main({proxies:[{name:'剩余流量：100GB'},{name:'套餐到期：2027-01-01'},{name:'Website: example.com'},{name:'HK-01'},{name:'US-01'}]});
assert.equal(c3['proxy-groups'][0].name, 'AI专属出口');
assert.equal(c3['proxy-groups'][1].name, '默认代理');
assert.deepEqual(c3['proxy-groups'][1].proxies, ['HK-01','US-01']);
assert.deepEqual(c3['proxy-groups'][0].proxies, ['默认代理','HK-01','US-01']);

// (c) proxy-providers-only subscription
const c4=main({'proxy-providers':{myprov:{type:'http',url:'https://example.com/sub'}}});
assert.equal(c4['proxy-groups'][0].name, 'AI专属出口');
assert.deepEqual(c4['proxy-groups'][0].use, ['myprov']);
assert.equal(c4['proxy-groups'][1].name, '默认代理');
assert.deepEqual(c4['proxy-groups'][1].use, ['myprov']);

// (g) Circular reference removed + emptied group receives safe fallback
const c5=main({'proxy-groups':[{name:'AI专属出口',type:'select',proxies:['My VPN']},{name:'My VPN',type:'select',proxies:['AI专属出口','HK-01']},{name:'LoopOnly',type:'select',proxies:['AI专属出口','美国住宅出口']}],proxies:[{name:'HK-01'}]});
const myVpn=c5['proxy-groups'].find(g=>g.name==='My VPN');
const loopOnly=c5['proxy-groups'].find(g=>g.name==='LoopOnly');
assert.deepEqual(myVpn.proxies, ['HK-01']);
assert.deepEqual(loopOnly.proxies, ['HK-01']);
assert.equal(c5['proxy-groups'].filter(g=>g.name==='AI专属出口').length, 1);
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'subscription mode auto-detect, info filter, providers, circular-ref guard'

# (d) Test follow mode routes directly to detected group without creating extra AI group
Restore-KitChanges
Assert-Check (!(Test-Path $subOut)) 'Restore-KitChanges removes plain override'
& "$dir\02-flclash.ps1" -ConfigPath $subCfgFile -IpMode follow -NoClipboard -NonInteractive
$followJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
Assert-Check ($followJs -notmatch 'private-marker') 'follow mode never leaks residential credentials'
$OutputEncoding = [Text.UTF8Encoding]::new($false)
($followJs + "`n" + @'
const assert=require('assert');
const c=main({'proxy-groups':[{name:'My VPN',type:'select',proxies:['HK-01']}],proxies:[{name:'HK-01'}]});
assert(!c['proxy-groups'].some(g=>g.name==='AI专属出口' || g.name==='美国住宅出口'));
assert(c.rules.some(r=>r.includes('Claude.exe,My VPN')));
assert(c.rules.some(r=>r.includes('firefox.exe,My VPN')));
assert(!c.rules.some(r=>r.includes('github.com,')));
assert.equal(c.rules[c.rules.length-1], 'MATCH,DIRECT');
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'follow mode routing without extra group'

# (e) Test config with residentialProxies completely deleted works under StrictMode
Restore-KitChanges
$noResCfg = [ordered]@{
    proxy = [ordered]@{ host='127.0.0.1'; port=7890; bypassDomains=@('localhost') }
    flclash = [ordered]@{ ipMode='auto'; fallbackPolicy='direct' }
}
$noResFile = "$tmpRoot\no-res.json"
$noResCfg | ConvertTo-Json -Depth 5 | Set-Content $noResFile -Encoding UTF8
& "$dir\02-flclash.ps1" -ConfigPath $noResFile -NoClipboard -NonInteractive
Assert-Check (Test-Path $subOut) 'deleted residentialProxies and optional fields work under StrictMode'
Restore-KitChanges
Assert-Check (!(Test-Path $subOut)) 'Restore-KitChanges cleans up no-res plain override'

# (f) Test placeholder residential proxy: auto falls back to subscription, explicit static rejects
$phCfg = Get-Content "$src\config.example.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$phCfg.flclash.ipMode = 'auto'
$phCfg.residentialProxies[0].server = '203.0.113.10'
$phCfg.residentialProxies[0].username = 'YOUR_PRIMARY_PROXY_USER'
$phCfg.residentialProxies[0].password = 'YOUR_PRIMARY_PROXY_PASS'
$phCfg.residentialProxies[0].enabled = $true
if ($phCfg.residentialProxies.Count -gt 1) { $phCfg.residentialProxies[1].enabled = $false }
$phFile = "$tmpRoot\placeholder.json"
$phCfg | ConvertTo-Json -Depth 10 | Set-Content $phFile -Encoding UTF8
& "$dir\02-flclash.ps1" -ConfigPath $phFile -NoClipboard -NonInteractive
$phOut = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
Assert-Check ((Test-Path $subOut) -and ($phOut -notmatch 'YOUR_PRIMARY_PROXY_USER')) 'auto mode falls back to subscription on placeholder proxy'
Restore-KitChanges
$phStaticRejected = $false
try { & "$dir\02-flclash.ps1" -ConfigPath $phFile -IpMode static -NoClipboard -NonInteractive } catch { $phStaticRejected = $true }
Assert-Check $phStaticRejected 'explicit static mode rejects placeholder residential proxy'

# Test invalid residential proxy port is rejected in static mode
$badPortCfg = Get-Content "$src\config.example.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$badPortCfg.flclash.airportGroupCandidates = @('test')
$badPortCfg.residentialProxies[0].server = '198.18.0.10'
$badPortCfg.residentialProxies[0].username = 'demo-user'
$badPortCfg.residentialProxies[0].password = 'demo-pass'
$badPortCfg.residentialProxies[0].enabled = $true
$badPortCfg.residentialProxies[0].port = 99999
$badPortFile = "$tmpRoot\bad-port.json"
$badPortCfg | ConvertTo-Json -Depth 10 | Set-Content $badPortFile -Encoding UTF8
$badPortRejected = $false
try { & "$dir\02-flclash.ps1" -ConfigPath $badPortFile -IpMode static -DryRun -NoClipboard -NonInteractive } catch { $badPortRejected = $true }
Assert-Check $badPortRejected 'invalid residential port rejected'

# (h) Test 05-doctor.ps1 with missing expectedExitIps under StrictMode
$docLog = & "$dir\05-doctor.ps1" -ConfigPath $noResFile *>&1 | Out-String
Assert-Check ($docLog -match 'Windows AI') 'doctor handles missing optional config fields'

# (i) Non-interactive auto mode without config.local.json falls back cleanly to config.example.json -> subscription
Remove-Item $configFile -Force -ErrorAction SilentlyContinue
Copy-Item "$src\config.example.json" "$tmpRoot\config.example.json" -Force
& "$dir\02-flclash.ps1" -NoClipboard -NonInteractive
Assert-Check (Test-Path $subOut) 'non-interactive auto mode works without config.local.json'
Restore-KitChanges

# (j) Non-interactive mode skips subscriptionUrls Read-Host prompt without calling Start-Process
$subUrlCfg = [ordered]@{
    proxy = [ordered]@{ host='127.0.0.1'; port=7890; bypassDomains=@('localhost') }
    flclash = [ordered]@{ ipMode='subscription'; fallbackPolicy='direct'; subscriptionUrls=@('https://example.com/sub') }
}
$subUrlFile = "$tmpRoot\sub-url.json"
$subUrlCfg | ConvertTo-Json -Depth 5 | Set-Content $subUrlFile -Encoding UTF8
& "$dir\02-flclash.ps1" -ConfigPath $subUrlFile -NoClipboard -NonInteractive
Assert-Check (Test-Path $subOut) 'non-interactive mode skips subscriptionUrls prompt cleanly'
Restore-KitChanges

# (k) Placeholder domain proxy.example.com is rejected as residential proxy
$domPhCfg = Get-Content "$src\config.example.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$domPhCfg.flclash.ipMode = 'auto'
$domPhCfg.residentialProxies[0].server = 'proxy.example.com'
$domPhCfg.residentialProxies[0].username = 'real-looking-user'
$domPhCfg.residentialProxies[0].password = 'real-looking-pass'
$domPhCfg.residentialProxies[0].enabled = $true
if ($domPhCfg.residentialProxies.Count -gt 1) { $domPhCfg.residentialProxies[1].enabled = $false }
$domPhFile = "$tmpRoot\domain-placeholder.json"
$domPhCfg | ConvertTo-Json -Depth 10 | Set-Content $domPhFile -Encoding UTF8
& "$dir\02-flclash.ps1" -ConfigPath $domPhFile -NoClipboard -NonInteractive
$domPhOut = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
Assert-Check ((Test-Path $subOut) -and ($domPhOut -notmatch 'real-looking-pass')) 'auto mode falls back to subscription on example.com placeholder host'
Restore-KitChanges
$domStaticRejected = $false
try { & "$dir\02-flclash.ps1" -ConfigPath $domPhFile -IpMode static -NoClipboard -NonInteractive } catch { $domStaticRejected = $true }
Assert-Check $domStaticRejected 'explicit static mode rejects example.com placeholder host'

# (l) Default policy only routes named AI clients and domains
$defCfg = [ordered]@{
    proxy = [ordered]@{ host='127.0.0.1'; port=7890; bypassDomains=@('localhost') }
    flclash = [ordered]@{ ipMode='subscription' }
}
$defFile = "$tmpRoot\default-sub-browser.json"
$defCfg | ConvertTo-Json -Depth 5 | Set-Content $defFile -Encoding UTF8
& "$dir\02-flclash.ps1" -ConfigPath $defFile -NoClipboard -NonInteractive
$defJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
$OutputEncoding = [Text.UTF8Encoding]::new($false)
($defJs + "`n" + @'
const assert=require('assert');
const c1=main({'proxy-groups':[{name:'My VPN',type:'select',proxies:['HK-01']}],proxies:[{name:'HK-01'}],rules:['DOMAIN-SUFFIX,youtube.com,My VPN','MATCH,DIRECT']});
assert(!c1.rules.includes('DOMAIN-SUFFIX,youtube.com,My VPN'));
assert(!c1.rules.includes('DOMAIN-SUFFIX,ping0.cc,AI专属出口'));
assert(!c1.rules.includes('PROCESS-NAME,firefox.exe,AI专属出口'));
assert(!c1.rules.some(r=>r.includes('chrome.exe') || r.includes('msedge.exe')));
assert.equal(c1.rules[c1.rules.length-1], 'MATCH,DIRECT');

// No MATCH in original subscription -> direct
const c2=main({'proxy-groups':[{name:'My VPN',type:'select',proxies:['HK-01']}],proxies:[{name:'HK-01'}],rules:['DOMAIN-SUFFIX,youtube.com,My VPN']});
assert.equal(c2.rules[c2.rules.length-1], 'MATCH,DIRECT');
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'default direct ignores inherited routes, test sites and Firefox'
Restore-KitChanges

# (m) Static mode + fallbackPolicy=subscription with NO MATCH rule -> MATCH,<proxy> (never leaks to residential)
$stNoMatchCfg = Get-Content "$src\config.example.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$stNoMatchCfg.flclash.advancedRouting = $true
$stNoMatchCfg.flclash.fallbackPolicy = 'subscription'
$stNoMatchCfg.flclash.airportGroupCandidates = @('My VPN')
$stNoMatchCfg.residentialProxies[0].server = '198.18.0.10'
$stNoMatchCfg.residentialProxies[0].username = 'demo-user'
$stNoMatchCfg.residentialProxies[0].password = 'private-marker'
$stNoMatchCfg.residentialProxies[0].enabled = $true
if ($stNoMatchCfg.residentialProxies.Count -gt 1) { $stNoMatchCfg.residentialProxies[1].enabled = $false }
$stNoMatchFile = "$tmpRoot\static-nomatch.json"
$stNoMatchCfg | ConvertTo-Json -Depth 10 | Set-Content $stNoMatchFile -Encoding UTF8
& "$dir\02-flclash.ps1" -ConfigPath $stNoMatchFile -IpMode static -NoClipboard -NonInteractive
$stNoMatchJs = Unprotect-KitText ([IO.File]::ReadAllText("$tmpRoot\output\flclash-override.js.dpapi"))
($stNoMatchJs + "`n" + @'
const assert=require('assert');
const c=main({'proxy-groups':[{name:'My VPN',type:'select',proxies:['HK-01']}],proxies:[{name:'HK-01'}],rules:['DOMAIN-SUFFIX,youtube.com,My VPN']});
assert.equal(c.rules[c.rules.length-1], 'MATCH,My VPN');
assert(!c.rules.includes('DOMAIN-SUFFIX,ping0.cc,美国住宅出口'));
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'static mode subscription fallback with no MATCH uses base proxy group'
Restore-KitChanges

# (n) -AiBrowsers chrome,edge adds chrome.exe and msedge.exe and excludes firefox.exe
& "$dir\02-flclash.ps1" -ConfigPath $defFile -AiBrowsers 'chrome,edge' -NoClipboard -NonInteractive
$ceJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
($ceJs + "`n" + @'
const assert=require('assert');
const c=main({'proxy-groups':[{name:'My VPN',type:'select',proxies:['HK-01']}],proxies:[{name:'HK-01'}]});
assert(c.rules.includes('PROCESS-NAME,chrome.exe,AI专属出口'));
assert(c.rules.includes('PROCESS-NAME,msedge.exe,AI专属出口'));
assert(!c.rules.some(r=>r.includes('PROCESS-NAME,firefox.exe')));
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'AiBrowsers chrome,edge selects Chrome and Edge without Firefox'
Restore-KitChanges

# (o) -AiBrowsers none outputs zero browser PROCESS-NAME rules
& "$dir\02-flclash.ps1" -ConfigPath $defFile -AiBrowsers 'none' -NoClipboard -NonInteractive
$noneJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
($noneJs + "`n" + @'
const assert=require('assert');
const c=main({'proxy-groups':[{name:'My VPN',type:'select',proxies:['HK-01']}],proxies:[{name:'HK-01'}]});
assert(!c.rules.some(r=>/PROCESS-NAME,(firefox|chrome|msedge|iexplore)\.exe/.test(r)));
assert(!c.rules.includes('DOMAIN-SUFFIX,ping0.cc,AI专属出口'));
assert(c.rules.includes('DOMAIN-SUFFIX,claude.ai,AI专属出口'));
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'AiBrowsers none emits zero browser process rules'
Restore-KitChanges

# (p) Explicit empty array aiBrowsers: [] in config emits zero browser PROCESS-NAME rules
$emptyBrCfg = [ordered]@{
    proxy = [ordered]@{ host='127.0.0.1'; port=7890; bypassDomains=@('localhost') }
    flclash = [ordered]@{ ipMode='subscription'; aiBrowsers=@() }
}
$emptyBrFile = "$tmpRoot\empty-browser.json"
$emptyBrCfg | ConvertTo-Json -Depth 5 | Set-Content $emptyBrFile -Encoding UTF8
& "$dir\02-flclash.ps1" -ConfigPath $emptyBrFile -NoClipboard -NonInteractive
$emptyBrJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
($emptyBrJs + "`n" + @'
const assert=require('assert');
const c=main({'proxy-groups':[{name:'My VPN',type:'select',proxies:['HK-01']}],proxies:[{name:'HK-01'}]});
assert(!c.rules.some(r=>/PROCESS-NAME,(firefox|chrome|msedge|iexplore)\.exe/.test(r)));
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'explicit empty aiBrowsers array respected'
Restore-KitChanges

# (q) Invalid -AiBrowsers opera throws error
$badBrowserRejected = $false
try { & "$dir\02-flclash.ps1" -ConfigPath $defFile -AiBrowsers 'opera' -DryRun -NoClipboard -NonInteractive } catch { $badBrowserRejected = $true }
Assert-Check $badBrowserRejected 'invalid AiBrowsers option rejected'

# (r) Chinese full-width comma / ideographic comma separators + RFC 1918 LAN rules before browser PROCESS-NAME
& "$dir\02-flclash.ps1" -ConfigPath $defFile -AiBrowsers 'chrome，edge' -NoClipboard -NonInteractive
$zhCommaJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
($zhCommaJs + "`n" + @'
const assert=require('assert');
const c=main({'proxy-groups':[{name:'My VPN',type:'select',proxies:['HK-01']}],proxies:[{name:'HK-01'}]});
const lanIdx=c.rules.indexOf('IP-CIDR,192.168.0.0/16,DIRECT,no-resolve');
const chromeIdx=c.rules.indexOf('PROCESS-NAME,chrome.exe,AI专属出口');
assert(lanIdx >= 0 && chromeIdx > lanIdx);
assert(c.rules.includes('IP-CIDR,10.0.0.0/8,DIRECT,no-resolve'));
assert(c.rules.includes('IP-CIDR,172.16.0.0/12,DIRECT,no-resolve'));
assert(c.rules.includes('PROCESS-NAME,msedge.exe,AI专属出口'));
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'full-width comma AiBrowsers and LAN direct precedence'
Restore-KitChanges
& "$dir\02-flclash.ps1" -ConfigPath $defFile -AiBrowsers 'firefox、chrome' -NoClipboard -NonInteractive
$zhEnumJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
($zhEnumJs + "`n" + @'
const assert=require('assert');
const c=main({'proxy-groups':[{name:'My VPN',type:'select',proxies:['HK-01']}],proxies:[{name:'HK-01'}]});
assert(c.rules.includes('PROCESS-NAME,firefox.exe,AI专属出口'));
assert(c.rules.includes('PROCESS-NAME,chrome.exe,AI专属出口'));
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'ideographic comma AiBrowsers parsed cleanly'
Restore-KitChanges

# (BUG-01) Never select Ads / REJECT / DIRECT groups as primary proxy group
& "$dir\02-flclash.ps1" -ConfigPath $defFile -IpMode follow -NoClipboard -NonInteractive
$bug01FollowJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
($bug01FollowJs + "`n" + @'
const assert=require('assert');
const adsSub={
  'proxy-groups':[
    {name:'Ads',type:'select',proxies:['REJECT']},
    {name:'Main',type:'select',proxies:['US-01']},
    {name:'Netflix',type:'select',proxies:['JP-01']}
  ],
  proxies:[{name:'US-01'},{name:'JP-01'}],
  rules:['MATCH,Main']
};
const c=main(adsSub);
assert(c.rules.includes('DOMAIN-SUFFIX,openai.com,Main'));
assert(!c.rules.some(r=>r.endsWith(',Ads')));

// Ads-only group with no MATCH and standalone node -> creates 默认代理, never picks Ads
const adsOnly=main({
  'proxy-groups':[{name:'Ads',type:'select',proxies:['REJECT']}],
  proxies:[{name:'US-01'}]
});
assert(adsOnly['proxy-groups'].some(g=>g.name==='默认代理'));
assert(adsOnly.rules.includes('DOMAIN-SUFFIX,openai.com,默认代理'));
assert(!adsOnly.rules.some(r=>r.endsWith(',Ads')));

// Bandwagon (contains 'ban') is a valid proxy group, NOT an ad/block group
const bw=main({
  'proxy-groups':[{name:'Bandwagon',type:'select',proxies:['US-01','美国原生住宅IP']}],
  proxies:[{name:'US-01'}]
});
assert(bw.rules.includes('DOMAIN-SUFFIX,openai.com,Bandwagon'));
assert.deepEqual(bw['proxy-groups'].find(g=>g.name==='Bandwagon').proxies, ['US-01']);
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'BUG-01 avoids Ads/REJECT groups and prefers MATCH target'
Restore-KitChanges

# (BUG-02) Stripping old AI group must not create new Proxy <-> Main cycle, and indirect cycles are broken
& "$dir\02-flclash.ps1" -ConfigPath $defFile -IpMode subscription -NoClipboard -NonInteractive
$bug02Js = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
($bug02Js + "`n" + @'
const assert=require('assert');
const cyc1=main({
  'proxy-groups':[
    {name:'Proxy',type:'select',proxies:['Main']},
    {name:'Main',type:'select',proxies:['AI专属出口']},
    {name:'AI专属出口',type:'select',proxies:['US-01']}
  ],
  proxies:[{name:'US-01'}]
});
const mainG=cyc1['proxy-groups'].find(g=>g.name==='Main');
assert.deepEqual(mainG.proxies, ['US-01']);

// Pre-existing indirect cycle A -> B -> A must be broken cleanly
const cyc2=main({
  'proxy-groups':[
    {name:'A',type:'select',proxies:['B']},
    {name:'B',type:'select',proxies:['A']}
  ],
  proxies:[{name:'US-01'}]
});
const gA=cyc2['proxy-groups'].find(g=>g.name==='A');
const gB=cyc2['proxy-groups'].find(g=>g.name==='B');
assert(!(gA.proxies.includes('B') && gB.proxies.includes('A')));
assert(gA.proxies.includes('US-01') || gB.proxies.includes('US-01'));
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'BUG-02 prevents new cycles and breaks indirect cycles'
Restore-KitChanges

# (BUG-03) Switching static -> subscription on same config object leaves zero stale nodes/rules/duplicates
& "$dir\02-flclash.ps1" -ConfigPath $stNoMatchFile -IpMode static -NoClipboard -NonInteractive
$bug03StaticJs = Unprotect-KitText ([IO.File]::ReadAllText("$tmpRoot\output\flclash-override.js.dpapi"))
Restore-KitChanges
& "$dir\02-flclash.ps1" -ConfigPath $defFile -IpMode subscription -NoClipboard -NonInteractive
$bug03SubJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
Restore-KitChanges
& "$dir\02-flclash.ps1" -ConfigPath $defFile -IpMode follow -NoClipboard -NonInteractive
$bug03FollowJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
Restore-KitChanges
$bug03Harness = @"
const assert=require('assert');
const runStatic=(cfg)=>((function(){$bug03StaticJs; return main(cfg);})());
const runSub=(cfg)=>((function(){$bug03SubJs; return main(cfg);})());
const runFollow=(cfg)=>((function(){$bug03FollowJs; return main(cfg);})());
const cfg={'proxy-groups':[{name:'My VPN',type:'select',proxies:['HK-01']}],proxies:[{name:'HK-01',type:'ss'}],rules:['DOMAIN-SUFFIX,youtube.com,My VPN','MATCH,My VPN']};
runStatic(cfg);
assert(cfg['proxy-groups'].some(g=>g.name==='美国住宅出口'));
assert(cfg.proxies.some(p=>p['dialer-proxy']==='My VPN'));
runSub(cfg);
assert(!cfg['proxy-groups'].some(g=>g.name==='美国住宅出口'));
assert(!cfg.proxies.some(p=>p['dialer-proxy']));
assert(!cfg.rules.some(r=>r.includes('美国住宅出口')));
assert.equal(cfg.rules.filter(r=>r.startsWith('DOMAIN-SUFFIX,openai.com,')).length, 1);
const r1=runFollow(cfg).rules.slice();
const r2=runFollow(cfg).rules.slice();
assert.deepEqual(r1, r2);
assert(!cfg['proxy-groups'].some(g=>g.name==='AI专属出口' || g.name==='美国住宅出口'));
assert(!cfg.rules.some(r=>r.includes('AI专属出口') || r.includes('美国住宅出口')));
"@
$bug03Harness | node -
Assert-Check ($LASTEXITCODE -eq 0) 'BUG-03 static -> subscription -> follow idempotent with zero residue'

# (BUG-04) Mixed valid + placeholder residential proxies: auto skips invalid, explicit static rejects
$mixCfg = Get-Content "$src\config.example.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$mixCfg.flclash.ipMode = 'auto'
$mixCfg.flclash.airportGroupCandidates = @('My VPN')
$mixCfg.residentialProxies[0].name = 'ValidNode'
$mixCfg.residentialProxies[0].server = '198.18.0.10'
$mixCfg.residentialProxies[0].username = 'valid-user'
$mixCfg.residentialProxies[0].password = 'valid-pass-marker'
$mixCfg.residentialProxies[0].enabled = $true
if ($mixCfg.residentialProxies.Count -lt 2) {
    $mixCfg.residentialProxies += [pscustomobject]@{
        name='BadNode'; type='socks5'; server='203.0.113.20'; port=1080
        username='YOUR_BACKUP_PROXY_USER'; password='YOUR_BACKUP_PROXY_PASS'; udp=$true; enabled=$true
    }
} else {
    $mixCfg.residentialProxies[1].name = 'BadNode'
    $mixCfg.residentialProxies[1].server = '203.0.113.20'
    $mixCfg.residentialProxies[1].username = 'YOUR_BACKUP_PROXY_USER'
    $mixCfg.residentialProxies[1].password = 'YOUR_BACKUP_PROXY_PASS'
    $mixCfg.residentialProxies[1].enabled = $true
}
$mixFile = "$tmpRoot\mixed-res.json"
$mixCfg | ConvertTo-Json -Depth 10 | Set-Content $mixFile -Encoding UTF8
& "$dir\02-flclash.ps1" -ConfigPath $mixFile -NoClipboard -NonInteractive
$mixPlain = Unprotect-KitText ([IO.File]::ReadAllText("$tmpRoot\output\flclash-override.js.dpapi"))
Assert-Check (($mixPlain -match 'ValidNode') -and ($mixPlain -notmatch 'YOUR_BACKUP_PROXY_USER')) 'BUG-04 auto uses only valid residential proxy and skips placeholder'
Restore-KitChanges
$mixStaticRejected = $false
try { & "$dir\02-flclash.ps1" -ConfigPath $mixFile -IpMode static -NoClipboard -NonInteractive } catch { $mixStaticRejected = $true }
Assert-Check $mixStaticRejected 'BUG-04 explicit static rejects mixed invalid residential proxy'

# (BUG-05) Disabled Windows proxy is expected in isolated mode
$docSysProxyLog = & "$dir\05-doctor.ps1" -ConfigPath $defFile *>&1 | Out-String
Assert-Check ($docSysProxyLog -match 'Windows 手动系统代理未开启') 'doctor accepts disabled system proxy in isolated mode'

# (BUG-06) Mutually exclusive 'chrome,none' throws conflict error
$conflictRejected = $false
try { & "$dir\02-flclash.ps1" -ConfigPath $defFile -AiBrowsers 'chrome,none' -DryRun -NoClipboard -NonInteractive } catch { $conflictRejected = $true }
Assert-Check $conflictRejected 'BUG-06 mutually exclusive chrome,none rejected'

# (Auto-Verify) Scoped checks: flclash (missing vs present), proxifier XML, init
$docFcMissing = & "$dir\05-doctor.ps1" -ConfigPath $defFile -Scope flclash *>&1 | Out-String
Assert-Check ($docFcMissing -match '未检测到生成的覆写脚本') 'doctor Scope=flclash flags missing override file'
& "$dir\02-flclash.ps1" -ConfigPath $defFile -NoClipboard -NonInteractive -SkipVerify
$docFcOk = & "$dir\05-doctor.ps1" -ConfigPath $defFile -Scope flclash *>&1 | Out-String
Assert-Check ($docFcOk -match 'FlClash 覆写脚本已生成') 'doctor Scope=flclash confirms generated override file'
Restore-KitChanges
& "$dir\03-mode-proxifier.ps1" -ConfigPath $defFile -RenderOnly
[xml]$ppxDoc = [IO.File]::ReadAllText("$tmpRoot\output\FlClash-AI.ppx")
$rules = @($ppxDoc.ProxifierProfile.RuleList.Rule)
$apps = @($rules[-2].Applications -split ';\s*')
Assert-Check ($apps -contains 'Claude.exe' -and $apps -notcontains 'node.exe' -and $apps -notcontains 'language_server.exe' -and $rules[-1].Action.type -eq 'Direct' -and $rules[1].Applications -match 'WorkBuddy' -and $rules[1].Action.type -eq 'Direct') 'Proxifier defaults direct and excludes shared runtimes'
$docPpx = & "$dir\05-doctor.ps1" -ConfigPath $defFile -Scope proxifier *>&1 | Out-String
Assert-Check ($docPpx -match '首条为 FlClash Anti-Loop') 'doctor Scope=proxifier validates XML and anti-loop rule'
Restore-KitChanges
$docInit = & "$dir\05-doctor.ps1" -ConfigPath $defFile -Scope init *>&1 | Out-String
Assert-Check ($docInit -match '环境初始化结果自动校验') 'doctor Scope=init runs cleanly under StrictMode'

# (Domestic vs Overseas AI) Unified single-source-of-truth: root + wildcard, WinINET, Proxifier, FlClash, Node 24
$exCfg = Get-Content "$src\config.example.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$noProxyVal = Get-NoProxyString -Config $exCfg
$winInetList = @(Get-WinInetBypassList -Config $exCfg)
Assert-Check (($noProxyVal -match '(^|,)workbuddy\.cn(,|$)') -and ($noProxyVal -match '(^|,)\*\.workbuddy\.cn(,|$)') -and ($noProxyVal -match '(^|,)deepseek\.com(,|$)') -and ($noProxyVal -match '(^|,)\*\.deepseek\.com(,|$)')) 'NO_PROXY includes both root and wildcard domestic AI domains'
Assert-Check (($noProxyVal -notmatch 'tencent\.com') -and ($noProxyVal -notmatch 'myqcloud\.com')) 'NO_PROXY avoids overly broad tencent.com/myqcloud.com'
Assert-Check (($winInetList -contains 'workbuddy.cn') -and ($winInetList -contains '*.workbuddy.cn') -and ($winInetList -contains 'deepseek.com') -and ($winInetList -contains '*.deepseek.com')) 'WinINET ProxyOverride includes root and wildcard domestic AI domains'

# Real offline Node.js 24 NODE_USE_ENV_PROXY=1 bypass matching test (zero external traffic)
$envPrevUse = $env:NODE_USE_ENV_PROXY
$envPrevHttp = $env:HTTP_PROXY
$envPrevHttps = $env:HTTPS_PROXY
$envPrevNo = $env:NO_PROXY
try {
    $env:NODE_USE_ENV_PROXY = '1'
    $env:HTTP_PROXY = 'http://127.0.0.1:7890'
    $env:HTTPS_PROXY = 'http://127.0.0.1:7890'
    $env:NO_PROXY = $noProxyVal
    $nodeProxyTest = @'
const assert = require('assert');
const net = require('net');
const http = require('http');
const seen = [];
net.Socket.prototype.connect = function (...args) {
  const first = Array.isArray(args[0]) ? args[0][0] : args[0];
  const opts = typeof first === 'object' && first !== null ? first : { port: args[0], host: args[1] };
  seen.push({ host: opts.host || opts.hostname || '', port: opts.port });
  process.nextTick(() => this.destroy(new Error('INTERCEPTED_OFFLINE')));
  return this;
};
async function probe(url) {
  seen.length = 0;
  try {
    await new Promise((resolve, reject) => {
      const req = http.get(url, (res) => { res.resume(); resolve(); });
      req.on('error', reject);
    });
  } catch (_) {}
  return seen.some((s) => (s.host === '127.0.0.1' || s.host === 'localhost') && Number(s.port) === 7890);
}
(async () => {
  assert.equal(await probe('http://workbuddy.cn/'), false, 'workbuddy.cn must bypass proxy');
  assert.equal(await probe('http://api.workbuddy.cn/'), false, 'api.workbuddy.cn must bypass proxy');
  assert.equal(await probe('http://deepseek.com/'), false, 'deepseek.com must bypass proxy');
  assert.equal(await probe('http://api.deepseek.com/'), false, 'api.deepseek.com must bypass proxy');
  assert.equal(await probe('http://api.openai.com/'), true, 'api.openai.com must use proxy');
})();
'@
    $nodeProxyTest | node -
    Assert-Check ($LASTEXITCODE -eq 0) 'Node.js 24 offline NODE_USE_ENV_PROXY bypass matches root & wildcard'
} finally {
    $env:NODE_USE_ENV_PROXY = $envPrevUse
    $env:HTTP_PROXY = $envPrevHttp
    $env:HTTPS_PROXY = $envPrevHttps
    $env:NO_PROXY = $envPrevNo
}

# Legacy config.local.json (minimal bypassDomains, no winInetBypassExtra, no bypassDomesticAi)
$legacyCfg = [ordered]@{
    proxy = [ordered]@{ host='127.0.0.1'; port=7890; bypassDomains=@('localhost') }
    flclash = [ordered]@{ ipMode='subscription' }
}
$legacyFile = "$tmpRoot\legacy-config.json"
$legacyCfg | ConvertTo-Json -Depth 5 | Set-Content $legacyFile -Encoding UTF8
$legacyObj = Get-Content $legacyFile -Raw -Encoding UTF8 | ConvertFrom-Json
$legacyNp = Get-NoProxyString -Config $legacyObj
$legacyWi = @(Get-WinInetBypassList -Config $legacyObj)
Assert-Check (($legacyNp -match 'workbuddy\.cn') -and ($legacyNp -match '\*\.workbuddy\.cn') -and ($legacyWi -contains 'workbuddy.cn') -and ($legacyWi -contains '*.workbuddy.cn')) 'legacy config.local.json auto-merges domestic AI domains'

& "$dir\02-flclash.ps1" -ConfigPath $defFile -NoClipboard -NonInteractive -SkipVerify
$aiSepJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
($aiSepJs + "`n" + @'
const assert=require('assert');
const c=main({'proxy-groups':[{name:'My VPN',type:'select',proxies:['HK-01']}],proxies:[{name:'HK-01'}]});
const wbIdx=c.rules.indexOf('PROCESS-NAME,WorkBuddy.exe,DIRECT');
const nodeIdx=c.rules.findIndex(r=>r.startsWith('PROCESS-NAME,node.exe,'));
const oaiIdx=c.rules.findIndex(r=>r.startsWith('DOMAIN-SUFFIX,openai.com,'));
assert(wbIdx >= 0 && nodeIdx === -1 && wbIdx < oaiIdx);
for (const r of [
  'PROCESS-NAME,CodeBuddy.exe,DIRECT',
  'DOMAIN-SUFFIX,workbuddy.cn,DIRECT',
  'DOMAIN-SUFFIX,deepseek.com,DIRECT',
  'DOMAIN-SUFFIX,moonshot.cn,DIRECT',
  'DOMAIN-SUFFIX,tencentcloudapi.com,DIRECT'
]) assert(c.rules.includes(r), 'missing ' + r);
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'domestic AI clients and domains routed DIRECT before overseas AI rules'
Restore-KitChanges

# Opt-out: bypassDomesticAi = false
$optOutCfg = [ordered]@{
    proxy = [ordered]@{ host='127.0.0.1'; port=7890; bypassDomesticAi=$false; bypassDomains=@('localhost') }
    flclash = [ordered]@{ ipMode='subscription' }
}
$optOutFile = "$tmpRoot\optout-domestic.json"
$optOutCfg | ConvertTo-Json -Depth 5 | Set-Content $optOutFile -Encoding UTF8
$optOutObj = Get-Content $optOutFile -Raw -Encoding UTF8 | ConvertFrom-Json
Assert-Check ((Get-NoProxyString -Config $optOutObj) -eq 'localhost') 'bypassDomesticAi=false disables builtin domestic AI bypass'
& "$dir\02-flclash.ps1" -ConfigPath $optOutFile -NoClipboard -NonInteractive -SkipVerify
$optOutJs = [IO.File]::ReadAllText($subOut, [Text.Encoding]::UTF8)
($optOutJs + "`n" + @'
const assert=require('assert');
const c=main({'proxy-groups':[{name:'My VPN',type:'select',proxies:['HK-01']}],proxies:[{name:'HK-01'}]});
assert(!c.rules.includes('DOMAIN-SUFFIX,workbuddy.cn,DIRECT'));
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'bypassDomesticAi=false omits domestic AI DOMAIN-SUFFIX rules'
Restore-KitChanges

# (Auto-Verify boundary fixes) Missing bypassDomains + EffectiveIpMode + AiBrowsers
$minCfg = [ordered]@{
    proxy = [ordered]@{ host='127.0.0.1'; port=7890 }
    flclash = [ordered]@{ ipMode='subscription' }
}
$minFile = "$tmpRoot\minimal-nobypass.json"
$minCfg | ConvertTo-Json -Depth 5 | Set-Content $minFile -Encoding UTF8
$minDoc = & "$dir\05-doctor.ps1" -ConfigPath $minFile -Scope flclash -EffectiveIpMode subscription -AiBrowsers 'chrome' *>&1 | Out-String
Assert-Check ($minDoc -match 'FlClash 覆写配置自动校验') 'doctor handles omitted bypassDomains with EffectiveIpMode and AiBrowsers under StrictMode'

# (Stale proxy while FlClash closed) Doctor warns for both WinINET ProxyEnable=1 and User HTTP_PROXY=7890
$prevFakeHttp = $fake['HTTP_PROXY']
$fake['HTTP_PROXY'] = 'http://127.0.0.1:7890'
function Get-ItemProperty { [pscustomobject]@{ProxyEnable=1;ProxyOverride=$fake.ProxyOverride;ProxyServer='127.0.0.1:7890'} }
$staleLog = & "$dir\05-doctor.ps1" -ConfigPath $defFile *>&1 | Out-String
function Get-ItemProperty { [pscustomobject]@{ProxyOverride=$fake.ProxyOverride;ProxyServer='private-marker'} }
if ($null -eq $prevFakeHttp) { $fake.Remove('HTTP_PROXY') } else { $fake['HTTP_PROXY'] = $prevFakeHttp }
Assert-Check (($staleLog -match 'FlClash 未运行但 Windows 系统代理仍指向') -and ($staleLog -match 'FlClash 未运行但存在指向 http://127.0.0.1:7890 的全局代理环境变量')) 'doctor warns on stale system proxy and global env while FlClash is closed'

# Simulate an old installation whose subscription proxies everything.
$oldCfg = [ordered]@{proxy=@{host='127.0.0.1';port=7890};flclash=@{ipMode='subscription';fallbackPolicy='subscription';aiBrowsers=@('firefox')}}
$legacyPath = Join-Path $tmpRoot 'legacy-routing.json'
$oldCfg | ConvertTo-Json -Depth 6 | Set-Content $legacyPath -Encoding UTF8
& "$dir\02-flclash.ps1" -ConfigPath $legacyPath -NoClipboard -NonInteractive -SkipVerify
$pacText = [IO.File]::ReadAllText("$tmpRoot\output\ai-only.pac")
$scriptText = [IO.File]::ReadAllText($subOut)
($pacText + "`n" + $scriptText + "`n" + @'
const assert = require('assert');
const c=main({proxies:[{name:'US'}],rules:['DOMAIN-SUFFIX,cn,US','MATCH,US']});
assert.equal(c.rules.at(-1),'MATCH,DIRECT');
assert(!c.rules.some(r=>/,(node\.exe|firefox\.exe|git\.exe|google\.com|facebook\.com|github\.com|cn),/.test(r)));
assert(c.rules.includes('PROCESS-NAME,WorkBuddy.exe,DIRECT'));
assert(c.rules.includes('DOMAIN-SUFFIX,openai.com,AI专属出口'));
for (const host of ['workbuddy.cn','auth.workbuddy.cn','unknown-login.test','api.deepseek.com','openai.com.evil.test','notopenai.com','github.com','google.com'])
  assert.equal(FindProxyForURL('',host),'DIRECT');
for (const host of ['OPENAI.COM.','api.openai.com','claude.ai','gemini.google.com'])
  assert.equal(FindProxyForURL('',host),'PROXY 127.0.0.1:7890');
'@) | node -
Assert-Check ($LASTEXITCODE -eq 0) 'legacy config defaults to direct and PAC matches only AI domain boundaries'
Assert-Check ($fake.ProxyOverride -eq 'internal') 'ordinary rendering does not change system bypass'
$fake.ProxyOverride = '*.workbuddy.cn.other.test'
function Get-ItemProperty { [pscustomobject]@{ProxyEnable=1;ProxyOverride=$fake.ProxyOverride;ProxyServer='127.0.0.1:7890'} }
$check = & "$dir\05-doctor.ps1" -Scope launchers -ConfigPath $legacyPath *>&1 | Out-String
Assert-Check ($check -match '缺少以下绕过域名.*workbuddy\.cn' -and $check -match 'FlClash 未运行但 Windows 系统代理仍指向') 'offline stale proxy and exact bypass detection'
Restore-KitChanges

# (ZIP re-extract / deleted output recovery vs real external modification guard)
& "$dir\02-flclash.ps1" -ConfigPath $legacyPath -NoClipboard -NonInteractive -SkipVerify
Remove-Item "$tmpRoot\output\flclash-override.js" -Force
Remove-Item "$tmpRoot\output\ai-only.pac" -Force
& "$dir\02-flclash.ps1" -ConfigPath $legacyPath -NoClipboard -NonInteractive -SkipVerify
Assert-Check ((Test-Path "$tmpRoot\output\flclash-override.js") -and (Test-Path "$tmpRoot\output\ai-only.pac")) 'deleted generated files regenerate cleanly without false conflict'
[IO.File]::AppendAllText("$tmpRoot\output\flclash-override.js", "`r`n// user edit")
$extEditBlocked = $false
try { & "$dir\02-flclash.ps1" -ConfigPath $legacyPath -NoClipboard -NonInteractive -SkipVerify } catch { $extEditBlocked = $true }
Assert-Check ($extEditBlocked -and ([IO.File]::ReadAllText("$tmpRoot\output\flclash-override.js") -match 'user edit')) 'external modification still blocked and preserved'
Restore-KitChanges
} finally {
    if ($tmpRoot -and (Test-Path $tmpRoot)) { Remove-Item $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
