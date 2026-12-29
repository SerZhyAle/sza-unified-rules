#requires -Version 7.0
<#
.SYNOPSIS
    Cases for tools/harness/devices/windows-host.ps1: work on the owner's computers over SSH.
.DESCRIPTION
    No network: SZA_STAGE_SSH and SZA_STAGE_SCP name stub scripts that keep the remote home and drives in a scratch folder
    and really run the uploaded script. Portfolio root, user profile and project are scratch folders.
    Cases: 1 list shows both lists and contacts nobody; 2 run carries a multi-line block, quotes and a param() block, and
    reports the exit code; 3 a restart is refused on a host, allowed by -AllowRestart, and free on a stage; 4 push and
    pull copy, a read-only folder and a relative path are refused before any call; 5 a computer another session holds is
    exit 3 with no call, for check too; 6 run gives back the lease it took and keeps one the session had; 7 an
    unreachable computer is exit 2 and leaves no lease; 8 `hosts` never enters the pool of windows-stage.ps1; 9 the
    heartbeat of a parallel call never brings a released lease back; 10 sync-settings creates cli-settings.json from
    stages and hosts, normalizes bare drive roots, omits fleet/lease/restart fields, and contacts nobody; 11 sync-settings
    preserves unrelated settings and hosts, updates changed entries, clears removed readOnly, and is idempotent;
    12 sync-settings refuses invalid JSON, non-object root, non-array hosts, and kind collisions without overwriting;
    13 push and pull route through FileDO copy (--to-host/--from-host) with alias lookup, trailing slash, no ssh/scp call,
    and lease release; 14 push and pull fall back to scp with one-line stderr reasons (disabled, missing flag, unconfigured
    host, exit 10 unknown host, exit 15 unreachable, fail-closed readOnly probe); 15 FileDO read-only refusal stops exit 2
    and status unknown stops exit 1 without falling back to scp; 16 sync-settings sets devices.leasesDir to the harness
    lease store when absent or blank, keeps another folder and refuses a devices field that is not an object.
#>
[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$tool = Join-Path $harness 'devices\windows-host.ps1'
$stageTool = Join-Path $harness 'devices\windows-stage.ps1'
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('windows-host-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $scratch 'portfolio'
$profileDir = Join-Path $scratch 'home'
$project = Join-Path $scratch 'proj'
$fake = Join-Path $scratch 'remote'
New-Item -ItemType Directory -Path $portfolio, $profileDir, $project, $fake | Out-Null
$utf8 = [Text.UTF8Encoding]::new($false)
$calls = Join-Path $scratch 'calls.txt'
$down = Join-Path $scratch 'down'
$names = 'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'SZA_AGENT_ID', 'USERPROFILE', 'SZA_STAGE_SSH', 'SZA_STAGE_SCP',
    'SZA_STAGE_CONFIG', 'SZA_DEVICE_HOLDER', 'HOST_STUB_FAKE', 'HOST_STUB_CALLS', 'HOST_STUB_DOWN', 'FILEDO_CLI_DISABLE',
    'FILEDO_STATE_DIR', 'FILEDO_CLI_EXE', 'FILEDO_CLI_FAST', 'FILEDO_CLI_PROBE_CACHE', 'FILEDO_CLI_STATS_LOG',
    'HOST_STUB_FD_CALLS', 'HOST_STUB_FD_MODE'
$saved = @{}
foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }

$sshStub = @'
Add-Content -LiteralPath $env:HOST_STUB_CALLS -Value ('ssh ' + ($args -join ' '))
if (Test-Path -LiteralPath $env:HOST_STUB_DOWN) { 'ssh: connect to host stub: Connection timed out'; exit 255 }
$at = [array]::IndexOf($args, '-File')
if ($at -ge 0) {
    $file = Join-Path $env:HOST_STUB_FAKE $args[$at + 1]
    # The remote drive C: of the stub is the folder C under the scratch root.
    $text = [IO.File]::ReadAllText($file).Replace("'C:/", "'$($env:HOST_STUB_FAKE.Replace('\', '/'))/C/")
    [IO.File]::WriteAllText($file, $text, [Text.UTF8Encoding]::new($true))
    # In this process, for speed; a real computer starts Windows PowerShell here.
    try { & $file } catch { "$_"; exit 1 }
    exit $LASTEXITCODE
}
exit 0
'@
$scpStub = @'
Add-Content -LiteralPath $env:HOST_STUB_CALLS -Value ('scp ' + ($args -join ' '))
if (Test-Path -LiteralPath $env:HOST_STUB_DOWN) { 'scp: Connection timed out'; exit 255 }
$paths = [Collections.Generic.List[string]]::new()
for ($i = 0; $i -lt $args.Count; $i++) {
    if ($args[$i] -in '-q', '-r') { continue }
    if ($args[$i] -eq '-o') { $i++; continue }
    $p = ([string]$args[$i]) -replace '^[^:]{2,}:C:/', "$env:HOST_STUB_FAKE/C/" -replace '^[^:]{2,}:', "$env:HOST_STUB_FAKE/"
    $paths.Add($p)
}
for ($i = 0; $i -lt $paths.Count - 1; $i++) { Copy-Item -LiteralPath $paths[$i] -Destination $paths[$paths.Count - 1] -Recurse -Force }
exit 0
'@

function Invoke-Tool([string]$Verb, [hashtable]$Arguments = @{}, [string]$Script = $tool) {
    Remove-Item -LiteralPath $calls -ErrorAction SilentlyContinue
    $errors = [IO.StringWriter]::new()
    $original = [Console]::Error
    [Console]::SetError($errors)
    try { $lines = @(& $Script $Verb @Arguments 2>&1 | ForEach-Object { "$_" }) }
    finally { [Console]::SetError($original) }
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($lines -join "`n") + "`n" + $errors.ToString() }
}
function Test-Called { return (Test-Path -LiteralPath $calls) }

try {
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:USERPROFILE = $profileDir
    $env:SZA_PROJECT_ROOT = $project
    $env:SZA_AGENT_ID = 'sess-A'
    $env:SZA_STAGE_CONFIG = $null
    $env:SZA_DEVICE_HOLDER = $null
    $env:FILEDO_CLI_DISABLE = '1'
    $env:FILEDO_CLI_EXE = $null
    $env:FILEDO_CLI_FAST = '0'
    $env:FILEDO_CLI_PROBE_CACHE = '0'
    $env:FILEDO_CLI_STATS_LOG = '0'
    $env:HOST_STUB_FAKE = $fake
    $env:HOST_STUB_CALLS = $calls
    $env:HOST_STUB_DOWN = $down
    $env:SZA_STAGE_SSH = Join-Path $scratch 'ssh-stub.ps1'
    $env:SZA_STAGE_SCP = Join-Path $scratch 'scp-stub.ps1'
    [IO.File]::WriteAllText($env:SZA_STAGE_SSH, $sshStub, $utf8)
    [IO.File]::WriteAllText($env:SZA_STAGE_SCP, $scpStub, $utf8)
    [IO.File]::WriteAllText((Join-Path $portfolio 'stage.json'), '{"root":"C:/SzaStage","stages":[{"name":"stage1","ssh":"stage1","leaseKey":"node:stage1"}],"hosts":[{"name":"live","ssh":"live","leaseKey":"node:live","role":"server in use","readOnly":["C:/Family"]}]}', $utf8)
    . (Join-Path $harness 'devices\_device-lease.ps1')
    $lease = Join-Path $portfolio 'devices\node_live.json'

    Run-Case '1. list shows both lists and contacts nobody' {
        $r = Invoke-Tool 'list'
        Assert-That ($r.Code -eq 0 -and $r.Text -match 'stage1\s+stage' -and $r.Text -match 'live\s+host.*no restart; read only: C:/Family') "$($r.Code) $($r.Text)"
        Assert-That (-not (Test-Called)) 'list must not contact a computer'
    }
    Run-Case '2. run carries blocks, quotes and param(), and reports the exit code' {
        $text = "if (`$true) {`n    `"it's `$(1 + 1)`"`n}`n'after the block'`n'ёж'"
        $r = Invoke-Tool 'run' @{ Name = 'LIVE'; Command = $text }
        Assert-That ($r.Code -eq 0 -and $r.Text -like "*it's 2*after the block*ёж*") "block: $($r.Code) $($r.Text)"
        $file = Join-Path $project 'job.ps1'
        [IO.File]::WriteAllText($file, "param([int]`$Code = 7)`n'from a file'`nexit `$Code", $utf8)
        $r = Invoke-Tool 'run' @{ Name = 'live'; File = $file }
        Assert-That ($r.Code -eq 1 -and $r.Text -like '*from a file*exit 7*') "file: $($r.Code) $($r.Text)"
        $r = Invoke-Tool 'run' @{ Name = 'live'; Command = "throw 'broken'" }
        Assert-That ($r.Code -eq 1 -and $r.Text -like '*broken*') "throw: $($r.Code) $($r.Text)"
        Assert-That (@(Get-ChildItem -LiteralPath $fake -Filter 'sza-host-*').Count -eq 0) 'the uploaded script must be gone'
    }
    Run-Case '3. a restart is refused on a host, not on a stage' {
        foreach ($line in 'Restart-Computer -Force', 'shutdown /r /t 0', 'shutdown.exe -s', 'filedo power restart --yes --json', '& "C:\Tools\filedo.exe" power --delay 1m sleep --yes') {
            $r = Invoke-Tool 'run' @{ Name = 'live'; Command = $line }
            Assert-That ($r.Code -eq 2 -and $r.Text -like '*may not be restarted*' -and -not (Test-Called)) "${line}: $($r.Code) $($r.Text)"
        }
        $quoted = "'would run: Restart-Computer'"
        Assert-That ((Invoke-Tool 'run' @{ Name = 'live'; Command = $quoted; AllowRestart = $true }).Code -eq 0) '-AllowRestart must let it through'
        Assert-That ((Invoke-Tool 'run' @{ Name = 'stage1'; Command = $quoted }).Code -eq 0) 'a stage may be restarted'
        Assert-That ((Invoke-Tool 'run' @{ Name = 'live'; Command = "'shutdown log'" }).Code -eq 0) 'the bare word is no restart'
        Assert-That ((Invoke-Tool 'run' @{ Name = 'live'; Command = "'filedo power status --json'" }).Code -eq 0) 'power status is no restart'
    }
    Run-Case '4. push and pull copy; protected and relative paths are refused' {
        $item = Join-Path $project 'a.txt'
        Set-Content -LiteralPath $item -Value 'hello'
        $r = Invoke-Tool 'push' @{ Name = 'live'; Path = $item; To = 'C:\Work\in' }
        Assert-That ($r.Code -eq 0 -and (Test-Path -LiteralPath (Join-Path $fake 'C/Work/in/a.txt'))) "push: $($r.Code) $($r.Text)"
        $back = Join-Path $project 'back'
        $r = Invoke-Tool 'pull' @{ Name = 'live'; Path = 'C:/Work/in/a.txt'; To = $back }
        Assert-That ($r.Code -eq 0 -and (Get-Content -LiteralPath (Join-Path $back 'a.txt')) -eq 'hello') "pull: $($r.Code) $($r.Text)"
        foreach ($bad in 'C:\family\photos', 'C:/Family', 'Work/in', 'C:/Work/../Family') {
            $r = Invoke-Tool 'push' @{ Name = 'live'; Path = $item; To = $bad }
            Assert-That ($r.Code -eq 2 -and -not (Test-Called)) "push to ${bad}: $($r.Code) $($r.Text)"
        }
        Assert-That ((Invoke-Tool 'push' @{ Name = 'live'; Path = $item; To = 'C:/FamilyTree' }).Code -eq 0) 'a sibling with the same prefix is not protected'
    }
    Run-Case '5. a computer another session holds is left alone' {
        $env:SZA_AGENT_ID = 'sess-B'
        $null = Invoke-DeviceLease -Verb Claim -Id 'node:live' -Reason 'busy'
        $env:SZA_AGENT_ID = 'sess-A'
        foreach ($call in @{ v = 'run'; a = @{ Name = 'live'; Command = '1' } }, @{ v = 'run'; a = @{ Name = 'live'; Command = '1'; NoLease = $true } }, @{ v = 'check'; a = @{ Name = 'live' } }) {
            $r = Invoke-Tool $call.v $call.a
            Assert-That ($r.Code -eq 3 -and -not (Test-Called)) "$($call.v): $($r.Code) $($r.Text)"
        }
        Remove-Item -LiteralPath $lease
    }
    Run-Case '6. run gives back the lease it took and keeps one the session had' {
        $null = Invoke-Tool 'run' @{ Name = 'live'; Command = '1' }
        Assert-That (-not (Test-Path -LiteralPath $lease)) 'a one-shot run must release'
        $null = Invoke-Tool 'run' @{ Name = 'live'; Command = '1'; Hold = $true }
        Assert-That (Test-Path -LiteralPath $lease) '-Hold must keep the lease'
        $null = Invoke-Tool 'run' @{ Name = 'live'; Command = '1' }
        Assert-That (Test-Path -LiteralPath $lease) 'a lease the session already had must stay'
        Remove-Item -LiteralPath $lease
    }
    Run-Case '7. an unreachable computer is exit 2 and leaves no lease' {
        Set-Content -LiteralPath $down -Value '1'
        try {
            foreach ($call in @{ v = 'run'; a = @{ Name = 'live'; Command = '1' } }, @{ v = 'check'; a = @{ Name = 'live' } }) {
                $r = Invoke-Tool $call.v $call.a
                Assert-That ($r.Code -eq 2 -and $r.Text -like '*no SSH answer*') "$($call.v): $($r.Code) $($r.Text)"
            }
            Assert-That (-not (Test-Path -LiteralPath $lease)) 'no lease may be left'
        }
        finally { Remove-Item -LiteralPath $down }
    }
    Run-Case '8. hosts never enter the pool of windows-stage.ps1' {
        $r = Invoke-Tool 'up' @{ Stage = 'live' } $stageTool
        Assert-That ($r.Code -eq 2 -and $r.Text -like '*unknown stage*configured: stage1)*' -and -not (Test-Called)) "$($r.Code) $($r.Text)"
    }
    Run-Case '9. a parallel heartbeat never brings a released lease back' {
        $lib = Join-Path $harness 'devices\_device-lease.ps1'
        $back = 1..4 | ForEach-Object -ThrottleLimit 4 -Parallel {
            . $using:lib
            foreach ($i in 1..15) {
                $null = Invoke-DeviceLease -Verb Claim -Id "node:r$_"
                $null = Invoke-DeviceLease -Verb Release -Id "node:r$_"
                [Threading.Thread]::Sleep(15)
                if ([IO.File]::Exists((Get-DeviceLeasePath "node:r$_"))) { 1 }
            }
        }
        Assert-That (@($back).Count -eq 0) "$(@($back).Count) of 60 released leases came back"
    }
    Run-Case '10. sync-settings creates cli-settings.json and normalizes bare drives' {
        $fdState = Join-Path $scratch 'fd-state-10'
        $env:FILEDO_STATE_DIR = $fdState
        $cfg = Join-Path $scratch 'stage-sync.json'
        $stageJson = '{"root":"C:/SzaStage","stages":[{"name":"stage1","ssh":"stage1","leaseKey":"node:stage1","vm":"STAGING","readOnly":["D:","d:\\","E:/"]}],"hosts":[{"name":"live","ssh":"live","leaseKey":"node:live","role":"server","restart":false,"readOnly":["C:/Family/","G:"],"note":"n"},{"name":"bare","ssh":"bare-ssh","leaseKey":"node:bare"}]}'
        [IO.File]::WriteAllText($cfg, $stageJson, $utf8)
        $r = Invoke-Tool 'sync-settings' @{ Config = $cfg; Json = $true }
        Assert-That ($r.Code -eq 0) "sync exit $($r.Code): $($r.Text)"
        Assert-That (-not (Test-Called)) 'sync-settings must not contact any computer'
        $out = $r.Text.Trim() | ConvertFrom-Json
        Assert-That ($out.changed -eq $true -and $out.added -eq 3 -and $out.updated -eq 0 -and $out.unchanged -eq 0 -and $out.preserved -eq 0 -and $out.normalizedRoots -eq 3) "summary: $($r.Text)"
        $settingsFile = Join-Path $fdState 'cli-settings.json'
        Assert-That (Test-Path -LiteralPath $settingsFile) 'cli-settings.json must be created'
        $doc = (Get-Content -LiteralPath $settingsFile -Raw) | ConvertFrom-Json
        Assert-That (@($doc.hosts).Count -eq 3) "expected 3 hosts, got $(@($doc.hosts).Count)"
        $hStage = $doc.hosts | Where-Object name -eq 'stage1'
        $hLive = $doc.hosts | Where-Object name -eq 'live'
        $hBare = $doc.hosts | Where-Object name -eq 'bare'
        Assert-That ($hStage.ssh -eq 'stage1' -and $hStage.kind -eq 'windows' -and (@($hStage.readOnly) -join ',') -eq 'D:/,E:/') "stage1: $($hStage | ConvertTo-Json -Compress)"
        Assert-That ($hLive.ssh -eq 'live' -and $hLive.kind -eq 'windows' -and (@($hLive.readOnly) -join ',') -eq 'C:/Family,G:/') "live: $($hLive | ConvertTo-Json -Compress)"
        Assert-That ($null -eq $hBare.PSObject.Properties['readOnly']) 'readOnly must be omitted when empty'
        foreach ($h in $doc.hosts) {
            foreach ($forbidden in 'vm', 'leaseKey', 'role', 'restart', 'note', 'serial') {
                Assert-That ($null -eq $h.PSObject.Properties[$forbidden]) "forbidden field '$forbidden' on $($h.name)"
            }
        }
    }
    Run-Case '11. sync-settings preserves unrelated settings, updates changes, and is idempotent' {
        $fdState = Join-Path $scratch 'fd-state-11'
        New-Item -ItemType Directory -Path $fdState -Force | Out-Null
        $env:FILEDO_STATE_DIR = $fdState
        $settingsFile = Join-Path $fdState 'cli-settings.json'
        $seed = '{"adbPath":"C:/sdk/adb.exe","historyLimit":50,"custom":{"keep":true},"hosts":[{"name":"phone1","kind":"android","serial":"SER1","readOnly":["/sdcard/Keep"]},{"name":"manual","ssh":"manual-box"},{"name":"live","ssh":"old-ssh","readOnly":["D:","X:/Old"]}]}'
        [IO.File]::WriteAllText($settingsFile, $seed, $utf8)
        $cfg = Join-Path $scratch 'stage-sync-11.json'
        [IO.File]::WriteAllText($cfg, '{"stages":[],"hosts":[{"name":"live","ssh":"live-ssh","leaseKey":"node:live"}]}', $utf8)
        $r = Invoke-Tool 'sync-settings' @{ Config = $cfg; Json = $true }
        Assert-That ($r.Code -eq 0) "sync exit $($r.Code): $($r.Text)"
        $out = $r.Text.Trim() | ConvertFrom-Json
        Assert-That ($out.changed -eq $true -and $out.added -eq 0 -and $out.updated -eq 1 -and $out.unchanged -eq 0 -and $out.preserved -eq 2 -and $out.total -eq 3) "summary1: $($r.Text)"
        $doc = (Get-Content -LiteralPath $settingsFile -Raw) | ConvertFrom-Json
        Assert-That ($doc.adbPath -eq 'C:/sdk/adb.exe' -and $doc.historyLimit -eq 50 -and $doc.custom.keep -eq $true) 'top-level settings lost'
        $hPhone = $doc.hosts | Where-Object name -eq 'phone1'
        $hManual = $doc.hosts | Where-Object name -eq 'manual'
        $hLive = $doc.hosts | Where-Object name -eq 'live'
        Assert-That ($hPhone.kind -eq 'android' -and $hPhone.serial -eq 'SER1' -and (@($hPhone.readOnly) -join ',') -eq '/sdcard/Keep') 'android entry changed'
        Assert-That ($hManual.ssh -eq 'manual-box') 'manual entry changed'
        Assert-That ($hLive.ssh -eq 'live-ssh' -and $hLive.kind -eq 'windows' -and $null -eq $hLive.PSObject.Properties['readOnly']) "live not updated: $($hLive | ConvertTo-Json -Compress)"
        $oldStamp = (Get-Item -LiteralPath $settingsFile).LastWriteTimeUtc
        [Threading.Thread]::Sleep(30)
        $r2 = Invoke-Tool 'sync-settings' @{ Config = $cfg; Json = $true }
        Assert-That ($r2.Code -eq 0) "sync2 exit $($r2.Code): $($r2.Text)"
        $out2 = $r2.Text.Trim() | ConvertFrom-Json
        Assert-That ($out2.changed -eq $false -and $out2.added -eq 0 -and $out2.updated -eq 0 -and $out2.unchanged -eq 1 -and $out2.preserved -eq 2) "summary2: $($r2.Text)"
        Assert-That ((Get-Item -LiteralPath $settingsFile).LastWriteTimeUtc -eq $oldStamp) 'idempotent sync must not rewrite file'
    }
    Run-Case '12. sync-settings refuses corrupt settings and kind collisions' {
        $fdState = Join-Path $scratch 'fd-state-12'
        New-Item -ItemType Directory -Path $fdState -Force | Out-Null
        $env:FILEDO_STATE_DIR = $fdState
        $settingsFile = Join-Path $fdState 'cli-settings.json'
        $cfg = Join-Path $scratch 'stage-sync-12.json'
        [IO.File]::WriteAllText($cfg, '{"stages":[],"hosts":[{"name":"dup","ssh":"dup-ssh","leaseKey":"node:dup"}]}', $utf8)
        foreach ($bad in '{not json', '[]', '{"hosts":{}}', '{"hosts":[{"name":"dup","kind":"android","serial":"S1"}]}') {
            [IO.File]::WriteAllText($settingsFile, $bad, $utf8)
            $r = Invoke-Tool 'sync-settings' @{ Config = $cfg }
            Assert-That ($r.Code -eq 2 -and -not (Test-Called)) "bad='$bad': $($r.Code) $($r.Text)"
            Assert-That ((Get-Content -LiteralPath $settingsFile -Raw) -eq $bad) "file modified on refusal for bad='$bad'"
        }
    }
    Run-Case '16. sync-settings sets devices.leasesDir only when absent' {
        $fdState = Join-Path $scratch 'fd-state-16'
        New-Item -ItemType Directory -Path $fdState -Force | Out-Null
        $env:FILEDO_STATE_DIR = $fdState
        $settingsFile = Join-Path $fdState 'cli-settings.json'
        $cfg = Join-Path $scratch 'stage-sync-16.json'
        [IO.File]::WriteAllText($cfg, '{"stages":[],"hosts":[{"name":"live","ssh":"live","leaseKey":"node:live"}]}', $utf8)
        $store = Join-Path $portfolio 'devices'
        foreach ($seed in '{}', '{"devices":null}', '{"devices":{"holderEnv":"H"}}', '{"devices":{"leasesDir":"  "}}') {
            [IO.File]::WriteAllText($settingsFile, $seed, $utf8)
            $r = Invoke-Tool 'sync-settings' @{ Config = $cfg; Json = $true }
            Assert-That ($r.Code -eq 0) "seed='$seed': $($r.Code) $($r.Text)"
            $doc = (Get-Content -LiteralPath $settingsFile -Raw) | ConvertFrom-Json
            Assert-That (($r.Text.Trim() | ConvertFrom-Json).leasesDirState -eq 'added' -and $doc.devices.leasesDir -eq $store) "seed='$seed': $($r.Text)"
            if ($seed -like '*holderEnv*') { Assert-That ($doc.devices.holderEnv -eq 'H') 'devices.holderEnv lost' }
        }
        $other = '{"hosts":[{"name":"live","ssh":"live","kind":"windows"}],"devices":{"leasesDir":"X:/Other"}}'
        [IO.File]::WriteAllText($settingsFile, $other, $utf8)
        $r = Invoke-Tool 'sync-settings' @{ Config = $cfg }
        Assert-That ($r.Code -eq 0 -and $r.Text -match 'devices\.leasesDir X:/Other \(another folder') "other folder: $($r.Code) $($r.Text)"
        Assert-That ((Get-Content -LiteralPath $settingsFile -Raw) -eq $other) 'another folder must not be rewritten'
        $bad = '{"devices":[1]}'
        [IO.File]::WriteAllText($settingsFile, $bad, $utf8)
        $r = Invoke-Tool 'sync-settings' @{ Config = $cfg }
        Assert-That ($r.Code -eq 2 -and (Get-Content -LiteralPath $settingsFile -Raw) -eq $bad) "non-object devices: $($r.Code) $($r.Text)"
    }
    $fdStub = @'
$mode = [string]$env:HOST_STUB_FD_MODE
if ($args.Count -ge 2 -and $args[0] -eq 'commands') {
    $ops = if ($mode -eq 'no-copy') { '[]' } else { '[{"name":"copy","options":["replace","--json","nohist"]}]' }
    Write-Output ('{"schemaVersion":1,"families":[{"name":"target-first","operations":' + $ops + '}]}')
    exit 0
}
if ($args.Count -ge 2 -and $args[0] -eq 'copy' -and $args[1] -eq '--help') {
    if ($mode -eq 'no-flag') {
        Write-Output 'FileDO - copy'
        exit 0
    }
    Write-Output "  --from-host          [string; aliases: -from-host]`n  --to-host            [string; aliases: -to-host]"
    exit 0
}
Add-Content -LiteralPath $env:HOST_STUB_FD_CALLS -Value ('filedo ' + ($args -join ' '))
switch ($mode) {
    'unknown-host' { Write-Output '{"command":"copy","status":"error","exitCode":10,"reason":"bad-argument","message":"unknown remote computer"}'; exit 10 }
    'unreachable'  { Write-Output '{"command":"copy","status":"error","exitCode":15,"reason":"network","message":"connection timed out"}'; exit 15 }
    'fail-closed'  { Write-Output '{"command":"copy","status":"error","exitCode":11,"reason":"missing","message":"could not verify read-only folders (not ready); failing closed"}'; exit 11 }
    'read-only'    { Write-Output '{"command":"copy","status":"error","exitCode":10,"reason":"read-only","message":"target hits read-only folder"}'; exit 10 }
    'ambiguous'    { Write-Output '{"command":"copy","status":"unknown","exitCode":15,"reason":"connection-lost","message":"The operation was not retried; remote state is unknown.","data":{"remoteState":"unknown"}}'; exit 15 }
}
$pos = [Collections.Generic.List[string]]::new()
for ($i = 1; $i -lt $args.Count; $i++) {
    if ($args[$i] -in '--to-host', '--from-host') { $i++; continue }
    if ($args[$i] -in 'replace', 'nohist', '--json') { continue }
    $p = ([string]$args[$i]) -replace '^C:/', "$($env:HOST_STUB_FAKE.Replace('\', '/'))/C/"
    $pos.Add($p)
}
$dst = $pos[$pos.Count - 1]
if (-not (Test-Path -LiteralPath $dst)) { [void][IO.Directory]::CreateDirectory($dst) }
for ($i = 0; $i -lt $pos.Count - 1; $i++) { Copy-Item -LiteralPath $pos[$i] -Destination $dst -Recurse -Force }
Write-Output '{"command":"copy","status":"done","verdict":"done","exitCode":0,"message":"copied"}'
exit 0
'@
    $fdStubPath = Join-Path $scratch 'filedo-stub.ps1'
    $fdNoCopyStubPath = Join-Path $scratch 'filedo-nocopy-stub.ps1'
    $fdCalls = Join-Path $scratch 'fd-calls.txt'
    [IO.File]::WriteAllText($fdStubPath, $fdStub, $utf8)
    [IO.File]::WriteAllText($fdNoCopyStubPath, $fdStub, $utf8)
    $env:HOST_STUB_FD_CALLS = $fdCalls

    Run-Case '13. push and pull route through FileDO copy with alias lookup and lease release' {
        $fdState = Join-Path $scratch 'fd-state-13'
        New-Item -ItemType Directory -Path $fdState -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $fdState 'cli-settings.json'), '{"hosts":[{"name":"live-alias","ssh":"live","kind":"windows"}]}', $utf8)
        $src = Join-Path $project 'fd-a.txt'
        Set-Content -LiteralPath $src -Value 'from-filedo'
        $back = Join-Path $project 'fd-back'
        $env:FILEDO_STATE_DIR = $fdState
        $env:FILEDO_CLI_DISABLE = $null
        $env:FILEDO_CLI_EXE = $fdStubPath
        $env:HOST_STUB_FD_MODE = 'ok'
        Remove-Item -LiteralPath $fdCalls -ErrorAction SilentlyContinue
        try {
            $r = Invoke-Tool 'push' @{ Name = 'live'; Path = $src; To = 'C:\FdWork\in' }
            Assert-That ($r.Code -eq 0 -and -not (Test-Called)) "push used ssh/scp or failed: $($r.Code) $($r.Text)"
            Assert-That (Test-Path -LiteralPath (Join-Path $fake 'C/FdWork/in/fd-a.txt')) 'remote file missing after FileDO push'
            Assert-That (-not (Test-Path -LiteralPath $lease)) 'push must release its lease'
            $pushLog = Get-Content -LiteralPath $fdCalls -Raw
            Assert-That ($pushLog -match '--to-host live-alias' -and $pushLog -match 'C:/FdWork/in/' -and $pushLog -match '\breplace\b' -and $pushLog -match '--json') "push args: $pushLog"

            Remove-Item -LiteralPath $fdCalls -ErrorAction SilentlyContinue
            $r2 = Invoke-Tool 'pull' @{ Name = 'live'; Path = 'C:/FdWork/in/fd-a.txt'; To = $back }
            Assert-That ($r2.Code -eq 0 -and -not (Test-Called)) "pull used ssh/scp or failed: $($r2.Code) $($r2.Text)"
            Assert-That ((Get-Content -LiteralPath (Join-Path $back 'fd-a.txt')) -eq 'from-filedo') 'pulled file content mismatch'
            $pullLog = Get-Content -LiteralPath $fdCalls -Raw
            Assert-That ($pullLog -match '--from-host live-alias' -and $pullLog -match '/fd-back/' -and $pullLog -match '\breplace\b' -and $pullLog -match '--json') "pull args: $pullLog"
        }
        finally {
            $env:FILEDO_CLI_DISABLE = '1'
            $env:FILEDO_CLI_EXE = $null
            $env:HOST_STUB_FD_MODE = $null
        }
    }
    Run-Case '14. push and pull fall back to scp with one-line stderr reasons' {
        $fdState = Join-Path $scratch 'fd-state-14'
        New-Item -ItemType Directory -Path $fdState -Force | Out-Null
        $src = Join-Path $project 'fb-a.txt'
        Set-Content -LiteralPath $src -Value 'fallback-ok'
        $back = Join-Path $project 'fb-back'
        $env:FILEDO_STATE_DIR = $fdState
        try {
            $env:FILEDO_CLI_DISABLE = '1'
            $env:FILEDO_CLI_EXE = $null
            $r = Invoke-Tool 'push' @{ Name = 'live'; Path = $src; To = 'C:/FbWork/dis' }
            Assert-That ($r.Code -eq 0 -and (Test-Called) -and $r.Text -match 'fell back to scp \(not running:') "disabled: $($r.Code) $($r.Text)"

            $env:FILEDO_CLI_DISABLE = $null
            $env:FILEDO_CLI_EXE = $fdStubPath
            [IO.File]::WriteAllText((Join-Path $fdState 'cli-settings.json'), '{"hosts":[{"name":"other","ssh":"other","kind":"windows"}]}', $utf8)
            $env:HOST_STUB_FD_MODE = 'ok'
            $r = Invoke-Tool 'push' @{ Name = 'live'; Path = $src; To = 'C:/FbWork/miss' }
            Assert-That ($r.Code -eq 0 -and (Test-Called) -and $r.Text -match 'fell back to scp \(refused:') "missing host: $($r.Code) $($r.Text)"

            [IO.File]::WriteAllText((Join-Path $fdState 'cli-settings.json'), '{"hosts":[{"name":"live","ssh":"live","kind":"windows"}]}', $utf8)
            foreach ($case in @(
                    @{ mode = 'no-copy'; exe = $fdNoCopyStubPath; expect = 'no matching command:' },
                    @{ mode = 'no-flag'; exe = $fdStubPath; expect = 'no matching command:' },
                    @{ mode = 'unknown-host'; exe = $fdStubPath; expect = 'refused:' },
                    @{ mode = 'fail-closed'; exe = $fdStubPath; expect = 'refused:' },
                    @{ mode = 'unreachable'; exe = $fdStubPath; expect = 'not running:' }
                )) {
                $env:FILEDO_CLI_EXE = $case.exe
                $env:HOST_STUB_FD_MODE = $case.mode
                $r = Invoke-Tool 'push' @{ Name = 'live'; Path = $src; To = "C:/FbWork/$($case.mode)" }
                Assert-That ($r.Code -eq 0 -and (Test-Called) -and $r.Text -match "fell back to scp \($($case.expect)") "push $($case.mode): $($r.Code) $($r.Text)"
                Assert-That (Test-Path -LiteralPath (Join-Path $fake "C/FbWork/$($case.mode)/fb-a.txt")) "push $($case.mode) file missing"
            }
            $env:FILEDO_CLI_EXE = $fdStubPath
            $env:HOST_STUB_FD_MODE = 'no-flag'
            $rp = Invoke-Tool 'pull' @{ Name = 'live'; Path = 'C:/FbWork/dis/fb-a.txt'; To = $back }
            Assert-That ($rp.Code -eq 0 -and (Test-Called) -and $rp.Text -match 'fell back to scp \(no matching command:' -and (Get-Content -LiteralPath (Join-Path $back 'fb-a.txt')) -eq 'fallback-ok') "pull no-flag: $($rp.Code) $($rp.Text)"
        }
        finally {
            $env:FILEDO_CLI_DISABLE = '1'
            $env:FILEDO_CLI_EXE = $null
            $env:HOST_STUB_FD_MODE = $null
        }
    }
    Run-Case '15. FileDO read-only refusal and ambiguous commit never fall back to scp' {
        $fdState = Join-Path $scratch 'fd-state-15'
        New-Item -ItemType Directory -Path $fdState -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $fdState 'cli-settings.json'), '{"hosts":[{"name":"live","ssh":"live","kind":"windows"}]}', $utf8)
        $src = Join-Path $project 'nf-a.txt'
        Set-Content -LiteralPath $src -Value 'no-fallback'
        $env:FILEDO_STATE_DIR = $fdState
        $env:FILEDO_CLI_DISABLE = $null
        $env:FILEDO_CLI_EXE = $fdStubPath
        try {
            $env:HOST_STUB_FD_MODE = 'read-only'
            $r = Invoke-Tool 'push' @{ Name = 'live'; Path = $src; To = 'C:/NfWork/ro' }
            Assert-That ($r.Code -eq 2 -and -not (Test-Called) -and $r.Text -match 'read-only') "read-only: $($r.Code) $($r.Text)"

            $env:HOST_STUB_FD_MODE = 'ambiguous'
            $r2 = Invoke-Tool 'push' @{ Name = 'live'; Path = $src; To = 'C:/NfWork/amb' }
            Assert-That ($r2.Code -eq 1 -and -not (Test-Called) -and $r2.Text -match 'state is unknown') "ambiguous: $($r2.Code) $($r2.Text)"
            Assert-That (-not (Test-Path -LiteralPath $lease)) 'lease must be released on refusal'
        }
        finally {
            $env:FILEDO_CLI_DISABLE = '1'
            $env:FILEDO_CLI_EXE = $null
            $env:HOST_STUB_FD_MODE = $null
        }
    }
}
finally {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Host ("windows-host.tests: {0} case(s), {1} passed, {2} failed, {3:n1} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed) { 1 } else { 0 })
