#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests of the emulator slot rules of devices/_device-lease.ps1 for agent callers.

.DESCRIPTION
    A lease store and AVD folders of its own; no emulator is started and the machine's leases are not touched.
      1. Who the cap binds (TASK-FLOW 0.99 section 74): agents yes, the owner's console no; a claim that shuts a
         target down passes.
      2. One emulator at a time in a session; a phone and a watch together (TASK-FLOW 0.100 section 75).
      3. The `boot` verb does not wait for an emulator its own session holds.
      4. The cap is counted per host: the remote emulator host and this computer (TASK-FLOW 0.101).

    Exit codes: 0 all passed; 1 a case failed.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$run = 0
$failed = 0

function Assert-Case([string]$Name, [bool]$Ok, [string]$Detail) {
    $script:run++
    if ($Ok) { Write-Host "PASS  $Name" }
    else { $script:failed++; Write-Host "FAIL  $Name - $Detail" }
}

# The environment of this run: no agent mark, a store and AVD folders under the scratch folder. All of it is restored.
$marks = '^(?:CLAUDECODE|CLAUDE_CODE_SESSION_ID|CODEX_(?!HOME$)|ANTIGRAVITY_|COPILOT_|MUSE_PLUGIN_ROOT|GEMINI_CLI|SZA_AGENT_RUNTIME|SZA_TICKET_SOURCE|SZA_AGENT_ID|SZA_AGENT_HOST_WALK|SZA_PORTFOLIO_ROOT|SZA_DEVICE_HOLDER|FILEDO_CLI_DISABLE|ANDROID_AVD_HOME|SZA_STAGE_CONFIG)'
$saved = @{}
foreach ($name in @('CLAUDECODE', 'CLAUDE_CODE_SESSION_ID', 'SZA_TICKET_SOURCE', 'SZA_AGENT_ID', 'SZA_AGENT_HOST_WALK', 'SZA_PORTFOLIO_ROOT', 'SZA_DEVICE_HOLDER', 'FILEDO_CLI_DISABLE', 'ANDROID_AVD_HOME', 'SZA_STAGE_CONFIG')) { $saved[$name] = $null }
foreach ($name in @([Environment]::GetEnvironmentVariables().Keys | Where-Object { $_ -match $marks })) {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name); [Environment]::SetEnvironmentVariable($name, $null)
}
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('emu-slot-' + [Guid]::NewGuid().ToString('N'))

try {
    $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
    $env:FILEDO_CLI_DISABLE = '1'
    $env:SZA_AGENT_HOST_WALK = '0'
    $env:SZA_AGENT_ID = 'sess-test'
    . (Join-Path $repoRoot 'tools/harness/lib/function-check.ps1')
    . (Join-Path $repoRoot 'tools/harness/devices/_device-lease.ps1')
    . (Join-Path $repoRoot 'tools/harness/devices/_android-boot.ps1')

    Assert-Case 'cap: the owner console is exempt' (-not (Test-DeviceLeaseAgentCaller)) 'read as an agent'
    $env:CLAUDECODE = '1'
    Assert-Case 'cap: an interactive agent session is bound' (Test-DeviceLeaseAgentCaller) 'read as the owner'
    $env:CLAUDECODE = $null
    $env:SZA_TICKET_SOURCE = 'robot'
    Assert-Case 'cap: a robot pass is bound' (Test-DeviceLeaseAgentCaller) 'read as the owner'
    $env:SZA_TICKET_SOURCE = $null

    # One emulator is held by another session; the registry is absent, so the cap is one.
    $first = Invoke-DeviceLease -Verb Claim -Id 'avd:Held' -Reason 'other session'
    $env:SZA_AGENT_ID = 'sess-other'
    $env:CLAUDECODE = '1'
    $agent = Invoke-DeviceLease -Verb Claim -Id 'avd:New' -Reason 'interactive agent'
    Assert-Case 'cap: a second emulator of an interactive agent is refused' ($first.Exit -eq 0 -and $agent.Exit -eq 3 -and $agent.Outcome -ceq 'emulator-slot') "first=$($first.Exit) agent=$($agent.Exit) $($agent.Outcome) $($agent.Text)"
    $rest = Invoke-DeviceLease -Verb Claim -Id 'avd:New' -Reason 'device-rest' -Uncapped
    Assert-Case 'cap: a claim that shuts a target down passes' ($rest.Exit -eq 0 -and $rest.Outcome -ceq 'claimed') "$($rest.Exit) $($rest.Text)"
    $null = Invoke-DeviceLease -Verb Release -Id 'avd:New'
    $env:CLAUDECODE = $null
    $owner = Invoke-DeviceLease -Verb Claim -Id 'avd:New' -Reason 'owner console'
    Assert-Case 'cap: the owner console claims past it' ($owner.Exit -eq 0) "$($owner.Exit) $($owner.Text)"

    # One session, cap one. The AVD names say nothing: the watch is read from config.ini.
    $env:SZA_AGENT_ID = 'sess-pair'
    $env:CLAUDECODE = '1'
    $env:ANDROID_AVD_HOME = Join-Path $scratch 'avd'
    foreach ($avd in @(@('Alpha', 'default'), @('Beta', 'default'), @('Gamma', 'android-wear'))) {
        $dir = Join-Path $env:ANDROID_AVD_HOME "$($avd[0]).avd"
        $null = [IO.Directory]::CreateDirectory($dir)
        [IO.File]::WriteAllText((Join-Path $dir 'config.ini'), "tag.id=$($avd[1])`n")
    }
    [IO.Directory]::Delete((Join-Path $env:SZA_PORTFOLIO_ROOT 'devices'), $true)
    Assert-Case 'pair: the watch is read from config.ini' ((Test-DeviceEmulatorWatchAvd 'Gamma') -and -not (Test-DeviceEmulatorWatchAvd 'Alpha')) 'wrong form factor'
    $a = Invoke-DeviceLease -Verb Claim -Id 'avd:Alpha'
    $b = Invoke-DeviceLease -Verb Claim -Id 'avd:Beta'
    Assert-Case 'one at a time: a second phone is refused and names the first' ($a.Exit -eq 0 -and $b.Exit -eq 3 -and $b.Text.Contains('one after another') -and @($b.Data.ownHolds) -contains 'avd:Alpha') "a=$($a.Exit) b=$($b.Exit) $($b.Text)"
    $again = Invoke-DeviceLease -Verb Claim -Id 'avd:Alpha'
    Assert-Case 'one at a time: its own lease is claimed again' ($again.Exit -eq 0 -and $again.Outcome -ceq 'already-mine') "$($again.Exit) $($again.Outcome)"
    $w = Invoke-DeviceLease -Verb Claim -Id 'avd:Gamma'
    Assert-Case 'pair: a watch beside the phone passes at cap one' ($w.Exit -eq 0) "$($w.Exit) $($w.Text)"
    $third = Invoke-DeviceLease -Verb Claim -Id 'avd:Beta'
    Assert-Case 'pair: a third is refused' ($third.Exit -eq 3) "$($third.Exit) $($third.Text)"
    $null = Invoke-DeviceLease -Verb Release -All
    $two = Invoke-DeviceLease -Verb Claim -Id 'avd:Alpha,avd:Beta'
    Assert-Case 'one at a time: two phones in one claim are refused' ($two.Exit -eq 3) "$($two.Exit) $($two.Text)"
    $any = Invoke-DeviceLease -Verb Claim -Id 'avd:Alpha,avd:Beta' -Any
    Assert-Case 'one at a time: -Any takes one of two' ($any.Exit -eq 0 -and $any.Data.id -ceq 'avd:Alpha') "$($any.Exit) $($any.Text)"
    $null = Invoke-DeviceLease -Verb Release -All
    $both = Invoke-DeviceLease -Verb Claim -Id 'avd:Alpha,avd:Gamma'
    Assert-Case 'pair: phone and watch in one claim pass' ($both.Exit -eq 0) "$($both.Exit) $($both.Text)"
    $null = Invoke-DeviceLease -Verb Release -All

    $env:SZA_AGENT_ID = 'sess-other'
    $null = Invoke-DeviceLease -Verb Claim -Id 'avd:Alpha'
    $env:SZA_AGENT_ID = 'sess-pair'
    $w = Invoke-DeviceLease -Verb Claim -Id 'avd:Gamma'
    Assert-Case 'pair: no watch beside a slot of another session at cap one' ($w.Exit -eq 3) "$($w.Exit) $($w.Text)"

    $script:claims = 0
    $held = Wait-AndroidEmulatorSlot -AvdKey 'avd:Beta' -WaitSec 30 -Claim {
        $script:claims++
        [pscustomobject]@{ Exit = 3; Outcome = 'emulator-slot'; Text = 'own'; Data = [pscustomobject]@{ heldCount = 1; cap = 1; ownHolds = @('avd:Alpha') } }
    }
    Assert-Case 'boot does not wait for the session''s own emulator' ($script:claims -eq 1 -and -not $held.TimedOut) "claims=$($script:claims)"

    # Per host: the registry cap (absent = one) is this computer's, stage.json's emulator.cap is the host's.
    $null = Invoke-DeviceLease -Verb Release -All
    $env:SZA_AGENT_ID = 'sess-other'
    $null = Invoke-DeviceLease -Verb Release -All
    $root = $env:SZA_PORTFOLIO_ROOT
    $stage = Join-Path $root 'stage.json'
    $record = Join-Path $root 'remote-emulators.json'
    [IO.File]::WriteAllText($stage, '{"hosts":[{"name":"box","ssh":"box","emulator":{"cap":1}}]}')
    [IO.File]::WriteAllText($record, '{"schema":1,"host":{"name":"box"},"avds":{"Far":{"port":5570},"Far2":{"port":5572}}}')
    function Invoke-As([string]$Session, [string]$Key, [string]$Side = '') {
        $env:SZA_AGENT_ID = $Session
        Invoke-DeviceLease -Verb Claim -Id $Key -EmulatorSide $Side
    }
    function Clear-Sessions { foreach ($s in 'sess-a', 'sess-b') { $env:SZA_AGENT_ID = $s; $null = Invoke-DeviceLease -Verb Release -All } }

    $near = Invoke-As 'sess-a' 'avd:Near'
    $far = Invoke-As 'sess-b' 'avd:Far'
    Assert-Case 'hosts: local full, remote free' ($near.Exit -eq 0 -and $far.Exit -eq 0) "near=$($near.Exit) far=$($far.Exit) $($far.Text)"
    Clear-Sessions
    $far = Invoke-As 'sess-a' 'avd:Far'
    $near = Invoke-As 'sess-b' 'avd:Near'
    Assert-Case 'hosts: remote full, local free' ($far.Exit -eq 0 -and $near.Exit -eq 0) "far=$($far.Exit) near=$($near.Exit) $($near.Text)"
    $null = Invoke-DeviceLease -Verb Release -All
    $two = Invoke-As 'sess-b' 'avd:Far2'
    Assert-Case 'hosts: the host cap binds remote leases' ($two.Exit -eq 3 -and $two.Data.cap -eq 1 -and @($two.Data.slotHolders) -contains 'avd:Far') "$($two.Exit) $($two.Text)"
    $placed = Invoke-As 'sess-b' 'avd:Unmarked' 'remote'
    Assert-Case 'hosts: a placement on the host is counted there' ($placed.Exit -eq 3) "$($placed.Exit) $($placed.Text)"
    $own = Invoke-As 'sess-a' 'avd:Near'
    Assert-Case 'hosts: one emulator per session spans both' ($own.Exit -eq 3 -and @($own.Data.ownHolds) -contains 'avd:Far') "$($own.Exit) $($own.Text)"

    $tokens = Join-Path $root 'resources\emulator'
    $null = [IO.Directory]::CreateDirectory($tokens)
    [IO.File]::WriteAllText((Join-Path $tokens 't.json'), "{`"pid`":$PID,`"sessionId`":`"sess-a`"}")
    $near = Invoke-As 'sess-b' 'avd:Near'
    Assert-Case 'hosts: the token of a remote pass takes no local slot' ($near.Exit -eq 0) "$($near.Exit) $($near.Text)"
    Clear-Sessions
    [IO.File]::Delete((Join-Path $tokens 't.json'))

    [IO.File]::Delete($stage)
    [IO.File]::Delete($record)
    $far = Invoke-As 'sess-a' 'avd:Far'
    $near = Invoke-As 'sess-b' 'avd:Near'
    Assert-Case 'hosts: no configuration, one cap for all' ($far.Exit -eq 0 -and $near.Exit -eq 3 -and $near.Data.cap -eq 1) "far=$($far.Exit) near=$($near.Exit) $($near.Text)"
    Clear-Sessions
}
finally {
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if ([IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}

Write-Host "$($run - $failed)/$run passed"
if ($failed -gt 0) { exit 1 }
exit 0
