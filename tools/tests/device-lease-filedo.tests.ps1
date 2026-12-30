#requires -Version 7.0
<#
.SYNOPSIS
    Cases for the device lease over the store it shares with FileDO (DEVICE-LEASE 0.1, CANONR-1462):
    tools/harness/devices/_device-lease.ps1 and _device-lease-filedo.ps1.
.DESCRIPTION
    Everything runs against a scratch folder under the system temp directory: the portfolio root, the user profile and
    FileDO's own state folder with its settings. No device, adb server, git or agent is touched. Cases: 1 one scenario of
    claims, releases and sweeps gives the same exit codes, texts and data through FileDO and on the local path, and each
    run used the path it names; 2 a lease of either tool is respected and released by the other; 3 a robot emulator claim
    is refused at the registry cap before FileDO is asked, and a CLI release shuts the emulator down; 4 FileDO is left out
    when it is disabled, missing, too old, set to another store or not set, and for a key it would rewrite, always on the
    same store; 5 an owner hold survives claim, release, forced release and sweep on both paths, and one without `schema`
    keeps FileDO out; 6 the local sweep judges the owner process FileDO wrote; 7 the store lock file keeps the local path
    out and nothing is written; 8 the local reader takes seconds and RFC 3339 times, keeps an unknown schema and refuses a
    key whose file name another key took.
    The cases 1 to 3 and the first half of 5 need a filedo build with `devices claim`: SZA_TEST_FILEDO_EXE, else the
    installed one. Without it they are printed as SKIP.
#>
[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$run = 0; $passed = 0; $failed = 0; $skipped = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body, [switch] $NeedsFileDo) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    if ($NeedsFileDo -and -not $fileDoExe) { $script:skipped++; Write-Host 'SKIP (no filedo build with devices claim)' -ForegroundColor Yellow; return }
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))" -ForegroundColor DarkRed }
}
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('device-lease-filedo-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $scratch 'portfolio'
$store = Join-Path $portfolio 'devices'
$state = Join-Path $scratch 'state'
$project = Join-Path $scratch 'proj-a'
foreach ($dir in $store, $state, $project, (Join-Path $scratch 'home\.claude\projects\p')) { [void][IO.Directory]::CreateDirectory($dir) }
$utf8 = [Text.UTF8Encoding]::new($false)
$saved = @{}
foreach ($name in 'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'SZA_AGENT_ID', 'USERPROFILE', 'SZA_DEVICE_HOLDER', 'SZA_TICKET_SOURCE', 'SZA_ANDROID_ADB', 'SZA_DEVICE_FREE_MEMORY_GB', 'FILEDO_STATE_DIR', 'FILEDO_CLI_EXE', 'FILEDO_CLI_DISABLE', 'FILEDO_CLI_STATS_LOG', 'FILEDO_DEVICE_HOLDER') { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }

function Get-LeaseFile([string] $Key) { return (Join-Path $store (($Key -replace ':', '_') + '.json')) }
function Test-LeaseFile([string] $Key) { return [IO.File]::Exists((Get-LeaseFile $Key)) }
function Clear-Store { foreach ($file in [IO.Directory]::GetFiles($store, '*.json')) { [IO.File]::Delete($file) } }
function Get-Ms([double] $MinutesAgo) { return [DateTimeOffset]::UtcNow.AddMinutes(-$MinutesAgo).ToUnixTimeMilliseconds() }
function Seed-Lease([string] $Key, [string] $Session, [double] $MinutesAgo, [hashtable] $More = @{}) {
    $record = [ordered]@{ schema = 1; id = $Key; sessionId = $Session; project = 'seeded'; host = 'TESTHOST'; pid = $PID; reason = 'seeded'; claimedAt = (Get-Ms $MinutesAgo); lastSeenAt = (Get-Ms $MinutesAgo); transcriptPath = $null }
    foreach ($name in $More.Keys) { if ($null -eq $More[$name]) { $record.Remove($name) } else { $record[$name] = $More[$name] } }
    $file = Get-LeaseFile $Key
    [IO.File]::WriteAllText($file, ($record | ConvertTo-Json -Compress), $utf8)
    [IO.File]::SetLastWriteTime($file, (Get-Date).AddMinutes(-$MinutesAgo))
}
# -WithHost only where a case needs a configured host: FileDO's resource reading would call on it.
function Set-LeasesDir([string] $Dir, [switch] $WithHost) {
    $devices = if ($Dir) { @{ leasesDir = $Dir } } else { @{} }
    [IO.File]::WriteAllText((Join-Path $state 'cli-settings.json'), (@{ hosts = @(if ($WithHost) { @{ name = 'BOX1'; ssh = 'box1'; kind = 'windows' } }); devices = $devices } | ConvertTo-Json -Depth 5), $utf8)
}
function Use-Path([ValidateSet('filedo', 'local')][string] $Name) {
    $env:FILEDO_CLI_DISABLE = $(if ($Name -eq 'local') { '1' } else { $null })
    Reset-SzaFileDoCliCache
}
# FileDO's own process writes its leases; the local path writes them from this one.
function Test-WrittenByFileDo([string] $Key) { return ([int](Read-DeviceLease (Get-LeaseFile $Key)).pid -ne $PID) }

try {
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:SZA_PROJECT_ROOT = $project
    $env:USERPROFILE = Join-Path $scratch 'home'
    $env:SZA_AGENT_ID = 'sess-A'
    $env:SZA_DEVICE_HOLDER = $null
    $env:SZA_TICKET_SOURCE = $null
    # An agent's claim is under the emulator slot cap (TASK-FLOW 0.99 section 74): the suite runs as the owner's console.
    foreach ($name in @([Environment]::GetEnvironmentVariables().Keys)) {
        if ($name -match '^(?:CLAUDECODE|CLAUDE_CODE_SESSION_ID|CODEX_(?!HOME$)|ANTIGRAVITY_|COPILOT_|MUSE_PLUGIN_ROOT|GEMINI_CLI|SZA_AGENT_RUNTIME)') {
            [Environment]::SetEnvironmentVariable($name, $null)
        }
    }
    $env:SZA_AGENT_HOST_WALK = '0'
    $env:FILEDO_STATE_DIR = $state
    $env:FILEDO_CLI_STATS_LOG = 'off'
    $env:FILEDO_CLI_DISABLE = $null
    # A label FileDO would read by itself must never reach a lease of an unlabeled caller.
    $env:FILEDO_DEVICE_HOLDER = 'stray-label'
    if ($env:SZA_TEST_FILEDO_EXE) { $env:FILEDO_CLI_EXE = $env:SZA_TEST_FILEDO_EXE }
    . (Join-Path $harness 'devices\_device-lease.ps1')
    Set-LeasesDir $store
    $installed = Resolve-SzaFileDoCli
    $fileDoExe = if ($null -ne $installed -and (Test-SzaFileDoCliOperation 'devices claim')) { [string]$installed.Exe } else { '' }

    function Invoke-Scenario([string] $Path) {
        Use-Path $Path
        Clear-Store
        $log = [Collections.Generic.List[string]]::new()
        $step = {
            param($Session, [hashtable] $Call)
            $env:SZA_AGENT_ID = $Session
            $r = Invoke-DeviceLease @Call
            $text = $r.Text -replace 'seen -?[\d.,]+ min ago', 'seen'
            $log.Add("$($r.Exit) $($r.Outcome) | $text | $($r.Data | ConvertTo-Json -Depth 5 -Compress)")
        }
        & $step 'sess-A' @{ Verb = 'Claim'; Id = 'avd:One,node:W1'; Reason = 'say "hi" there' }
        $log.Add("reason: $((Read-DeviceLease (Get-LeaseFile 'avd:One')).reason); label: '$((Read-DeviceLease (Get-LeaseFile 'avd:One')).holder)'")
        $script:writer = Test-WrittenByFileDo 'avd:One'
        & $step 'sess-A' @{ Verb = 'Claim'; Id = 'avd:One' }
        & $step 'sess-B' @{ Verb = 'Claim'; Id = 'FREE1,avd:One,node:W1' }
        $log.Add("rolled back: $(-not (Test-LeaseFile 'FREE1'))")
        & $step 'sess-B' @{ Verb = 'Claim'; Id = 'avd:One,FREE2,FREE3'; Any = $true }
        & $step 'sess-B' @{ Verb = 'Claim'; Id = 'avd:One,node:W1'; Any = $true }
        & $step 'sess-A' @{ Verb = 'Claim'; Id = 'avd:One'; Holder = 'agent-b' }
        & $step 'sess-A' @{ Verb = 'Release'; Id = 'avd:One'; Holder = 'agent-b' }
        # Own, foreign live, stale and absent in one call: what may go goes, the rest is refused.
        Seed-Lease 'STALE1' 'sess-gone' 60 @{ pid = 0 }
        & $step 'sess-A' @{ Verb = 'Release'; Id = 'node:W1,FREE2,NOBODY,STALE1' }
        $log.Add("left: $((@([IO.Directory]::GetFiles($store, '*.json') | ForEach-Object { [IO.Path]::GetFileName($_) }) | Sort-Object) -join ',')")
        Seed-Lease 'STALE2' 'sess-gone' 60 @{ pid = 0 }
        & $step 'sess-A' @{ Verb = 'Sweep' }
        & $step 'sess-A' @{ Verb = 'Sweep' }
        & $step 'sess-A' @{ Verb = 'List' }
        & $step 'sess-A' @{ Verb = 'Release'; All = $true; OwnerSessionId = 'sess-B' }
        & $step 'sess-A' @{ Verb = 'Release'; All = $true }
        & $step 'sess-A' @{ Verb = 'Release'; All = $true }
        return $log.ToArray()
    }

    Run-Case '1. one scenario answers the same through FileDO and on the local path' -NeedsFileDo {
        $viaFileDo = @(Invoke-Scenario 'filedo')
        Assert-That $script:writer 'the first run must go through FileDO'
        $local = @(Invoke-Scenario 'local')
        Assert-That (-not $script:writer) 'the second run must be the local path'
        for ($i = 0; $i -lt [Math]::Max($viaFileDo.Count, $local.Count); $i++) {
            Assert-That ($viaFileDo[$i] -ceq $local[$i]) "answer $($i):`n      filedo $($viaFileDo[$i])`n      local  $($local[$i])"
        }
        $codes = ($local | Where-Object { $_ -match '^\d ' } | ForEach-Object { $_.Substring(0, 1) }) -join ''
        Assert-That ($codes -ceq '00303344000000' -or $codes -ceq '0030334400000') "exit codes: $codes"
    }
    Run-Case '2. a lease of either tool is respected and released by the other' -NeedsFileDo {
        Clear-Store
        Use-Path 'filedo'
        $null = & $fileDoExe devices claim browser:lab --session=sess-X --holder=h1 --reason=direct --owner-pid=$PID --json nohist
        foreach ($path in 'filedo', 'local') {
            Use-Path $path
            $env:SZA_AGENT_ID = 'sess-A'
            $r = Invoke-DeviceLease -Verb Claim -Id 'browser:lab'
            Assert-That ($r.Exit -eq 3 -and $r.Data.heldBy -ceq 'sess-X' -and $r.Data.heldByHolder -ceq 'h1' -and $r.Text -like "*'direct'*") "$path must see FileDO's lease: $($r.Exit) $($r.Text)"
            Assert-That (@((Invoke-DeviceLease -Verb List).Data) -contains 'browser:lab') "$path must list FileDO's lease"
            Assert-That ((Invoke-DeviceLease -Verb Release -Id 'browser:lab').Exit -eq 4) "$path must refuse to release it"
        }
        $env:SZA_AGENT_ID = 'sess-X'
        Assert-That ((Invoke-DeviceLease -Verb Claim -Id 'browser:lab' -Holder 'H1').Outcome -ceq 'already-mine') 'its owner re-claims it on the local path'
        $before = (Read-DeviceLease (Get-LeaseFile 'browser:lab'))
        Assert-That ([int]$before.ownerPid -eq $PID -and [long]$before.ownerPidStartTicks -gt 0) 'the local heartbeat must keep the owner process'
        Assert-That ((Invoke-DeviceLease -Verb Release -Id 'browser:lab' -Holder 'h1').Outcome -ceq 'released') 'and releases it there'
        $env:SZA_AGENT_ID = 'sess-A'
        Assert-That ((Invoke-DeviceLease -Verb Claim -Id 'PHONE9' -Reason 'local claim').Outcome -ceq 'claimed') 'local claim'
        $env:FILEDO_CLI_DISABLE = $null
        $env:FILEDO_DEVICE_HOLDER = $null
        $busy = (& $fileDoExe devices claim PHONE9 --session=sess-X --json nohist | Select-Object -Last 1) | ConvertFrom-Json
        Assert-That ($busy.data.outcome -ceq 'busy' -and $busy.data.busy[0].sessionId -ceq 'sess-A') 'FileDO must see the local lease'
        $done = (& $fileDoExe devices release PHONE9 --session=sess-A --json nohist | Select-Object -Last 1) | ConvertFrom-Json
        Assert-That ($done.data.outcome -ceq 'released' -and -not (Test-LeaseFile 'PHONE9')) 'FileDO must release the local lease for its owner'
    }
    Run-Case '3. the emulator cap and rest stay in front of FileDO' -NeedsFileDo {
        Clear-Store
        Use-Path 'filedo'
        $global:SzaLeaseRestLog = [Collections.Generic.List[string]]::new()
        function global:Invoke-LeaseStubAdb {
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'devices') { 'List of devices attached'; if ($global:SzaLeaseRestLog.Count -eq 0) { "emulator-5554`tdevice" }; return }
            if ("$args" -match 'emu avd name$') { 'Cap_B'; 'OK'; return }
            if ("$args" -match '^-s (\S+) emu kill$') { $global:SzaLeaseRestLog.Add($Matches[1]) }
        }
        try {
            [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'), '{"resources":{"emulator":1}}', $utf8)
            Seed-Lease 'avd:Cap_A' 'sess-other' 1
            $env:SZA_AGENT_ID = 'sess-robot'
            $env:SZA_TICKET_SOURCE = 'robot'
            $r = Invoke-DeviceLease -Verb Claim -Id 'avd:Cap_B'
            Assert-That ($r.Exit -eq 3 -and $r.Outcome -ceq 'emulator-slot' -and @($r.Data.slotHolders) -contains 'avd:Cap_A' -and -not (Test-LeaseFile 'avd:Cap_B')) "cap: $($r.Exit) $($r.Outcome) $($r.Text)"
            $r = Invoke-DeviceLease -Verb Claim -Id 'avd:Cap_B,PHONE3' -Any
            Assert-That ($r.Exit -eq 0 -and $r.Data.id -ceq 'PHONE3' -and (Test-WrittenByFileDo 'PHONE3')) "-Any must pass the blocked emulator: $($r.Exit) $($r.Text)"
            $env:SZA_TICKET_SOURCE = $null
            $env:SZA_ANDROID_ADB = 'function:Invoke-LeaseStubAdb'
            $cli = Join-Path $harness 'devices\device-lease.ps1'
            $claim = (@(& $cli -Verb Claim -Id 'emulator-5554' -Json) -join '') | ConvertFrom-Json
            Assert-That ($claim.id -ceq 'avd:Cap_B' -and (Test-WrittenByFileDo 'avd:Cap_B')) "a running serial must be leased as its AVD: $($claim.id)"
            $null = & $cli -Verb Release -Id 'avd:Cap_B'
            Assert-That ($LASTEXITCODE -eq 0 -and ($global:SzaLeaseRestLog -join ',') -ceq 'emulator-5554' -and -not (Test-LeaseFile 'avd:Cap_B')) "rest: $LASTEXITCODE $($global:SzaLeaseRestLog -join ',')"
        }
        finally {
            $env:SZA_TICKET_SOURCE = $null
            $env:SZA_ANDROID_ADB = $null
            Remove-Item function:global:Invoke-LeaseStubAdb
            Remove-Variable -Scope Global -Name SzaLeaseRestLog
        }
    }
    Run-Case '4. FileDO is left out when it may not serve this store, and the store stays the same' {
        Clear-Store
        $env:SZA_AGENT_ID = 'sess-A'
        $priorExe = $env:FILEDO_CLI_EXE
        # A build without the lease commands: a script that answers no operation.
        $old = Join-Path $scratch 'old-filedo.ps1'
        [IO.File]::WriteAllText($old, 'exit 10', $utf8)
        try {
            foreach ($case in 'disabled', 'too-old', 'other-store', 'not-set', 'no-settings') {
                Use-Path 'filedo'
                Set-LeasesDir $store
                switch ($case) {
                    'disabled' { Use-Path 'local' }
                    'too-old' { $env:FILEDO_CLI_EXE = $old; Reset-SzaFileDoCliCache }
                    'other-store' { Set-LeasesDir (Join-Path $scratch 'other') }
                    'not-set' { Set-LeasesDir '' }
                    'no-settings' { [IO.File]::Delete((Join-Path $state 'cli-settings.json')) }
                }
                Assert-That ($null -eq (Get-DeviceLeaseFileDo)) "$case must keep FileDO out"
                $r = Invoke-DeviceLease -Verb Claim -Id "KEY-$case"
                Assert-That ($r.Outcome -ceq 'claimed' -and -not (Test-WrittenByFileDo "KEY-$case")) "$case must claim locally: $($r.Exit) $($r.Text)"
                $env:FILEDO_CLI_EXE = $priorExe
            }
            Assert-That (-not [IO.Directory]::Exists((Join-Path $scratch 'other'))) 'no second store may appear'
            Assert-That ([IO.File]::Exists((Join-Path $store '.lease.lock'))) 'the local path must take the shared lock file'
            Use-Path 'filedo'
            Set-LeasesDir $store -WithHost
            if ($fileDoExe) {
                Assert-That ($null -ne (Get-DeviceLeaseFileDo 'node:BOX1')) 'a plain lease key goes to FileDO'
                foreach ($key in 'BOX1', 'adb:SER1') { Assert-That ($null -eq (Get-DeviceLeaseFileDo $key)) "'$key' would be rewritten by FileDO" }
            }
        }
        finally { $env:FILEDO_CLI_EXE = $priorExe; Set-LeasesDir $store }
    }
    Run-Case '5. an owner hold survives every verb on both paths' {
        $paths = if ($fileDoExe) { 'filedo', 'filedo-bare', 'local' } else { @('local') }
        foreach ($path in $paths) {
            Clear-Store
            Use-Path $(if ($path -eq 'local') { 'local' } else { 'filedo' })
            # The holds of earlier versions carry no schema; they are 300 minutes old, past every clock.
            Seed-Lease 'node:H1' 'owner-hold' 300 $(if ($path -eq 'filedo-bare') { @{ schema = $null; pid = $null } } else { @{ pid = $null } })
            $before = [IO.File]::ReadAllText((Get-LeaseFile 'node:H1'))
            Assert-That (($null -ne (Get-DeviceLeaseFileDo)) -eq ($path -eq 'filedo')) "$path must choose its path"
            $env:SZA_AGENT_ID = 'sess-A'
            $r = Invoke-DeviceLease -Verb Sweep
            Assert-That (@($r.Data.removed).Count -eq 0) "$path sweep: $($r.Text)"
            $r = Invoke-DeviceLease -Verb Claim -Id 'node:H1'
            Assert-That ($r.Exit -eq 3 -and $r.Data.heldBy -ceq 'owner-hold') "$path claim: $($r.Exit) $($r.Text)"
            $r = Invoke-DeviceLease -Verb Release -Id 'node:H1'
            Assert-That ($r.Exit -eq 4) "$path release: $($r.Exit) $($r.Text)"
            foreach ($session in 'sess-A', 'owner-hold') {
                $env:SZA_AGENT_ID = $session
                $null = Invoke-DeviceLease -Verb Release -All
                $r = Invoke-DeviceLease -Verb Release -All -OwnerSessionId 'owner-hold'
                Assert-That ($r.Exit -eq 4 -and $r.Outcome -ceq 'release-refused') "$path forced release: $($r.Exit) $($r.Outcome)"
            }
            Assert-That ((Test-LeaseFile 'node:H1') -and [IO.File]::ReadAllText((Get-LeaseFile 'node:H1')) -ceq $before) "$path must leave the hold as it was"
        }
    }
    Run-Case '6. the local sweep judges the owner process FileDO wrote' {
        Clear-Store
        Use-Path 'local'
        $env:SZA_AGENT_ID = 'sess-A'
        $ticks = [Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime().ToFileTimeUtc()
        Seed-Lease 'alive-quiet' 'sess-P1' 100 @{ ownerPid = $PID; ownerPidStartTicks = $ticks }
        Seed-Lease 'alive-old' 'sess-P2' 130 @{ ownerPid = $PID; ownerPidStartTicks = $ticks }
        Seed-Lease 'reused' 'sess-P3' 1 @{ ownerPid = $PID; ownerPidStartTicks = ($ticks - 10) }
        Seed-Lease 'dead' 'sess-P4' 1 @{ ownerPid = 2147483000 }
        # Started long after the claim, with no ticks to compare: the id was reused.
        Seed-Lease 'started-later' 'sess-P5' 100 @{ ownerPid = $PID }
        $r = Invoke-DeviceLease -Verb Sweep
        Assert-That (((@($r.Data.removed) | Sort-Object) -join ',') -ceq 'alive-old,dead,reused,started-later') "swept: $(@($r.Data.removed) -join ',')"
        Assert-That ((Invoke-DeviceLease -Verb Claim -Id 'alive-quiet').Exit -eq 3) 'a lease whose owner process runs is respected while quiet'
    }
    Run-Case '7. the store lock of another writer keeps the local path out' {
        Clear-Store
        Use-Path 'local'
        $env:SZA_AGENT_ID = 'sess-A'
        $other = [IO.FileStream]::new((Join-Path $store '.lease.lock'), 'OpenOrCreate', 'ReadWrite', 'ReadWrite,Delete')
        try {
            $other.Lock(0, 1)
            $message = ''
            try { $null = Invoke-DeviceLeaseClaimMutex -TimeoutMs 100 -ScriptBlock { [IO.File]::WriteAllText((Get-LeaseFile 'NEVER'), '{}') } } catch { $message = $_.Exception.Message }
            Assert-That ($message -like '*store stayed locked*' -and -not (Test-LeaseFile 'NEVER')) "a held lock must refuse: '$message'"
            $other.Unlock(0, 1)
            Assert-That ((Invoke-DeviceLeaseClaimMutex { Invoke-DeviceLeaseClaimMutex { 'nested' } }) -ceq 'nested') 'a nested call must not wait for itself'
            $other.Lock(0, 1)
            $other.Unlock(0, 1)
        }
        finally { $other.Dispose() }
    }
    Run-Case '8. the local reader follows the shared format' {
        Clear-Store
        Use-Path 'local'
        $env:SZA_AGENT_ID = 'sess-A'
        $recent = [DateTimeOffset]::UtcNow.AddMinutes(-2)
        Seed-Lease 'seconds' 'sess-T1' 2 @{ claimedAt = $recent.ToUnixTimeSeconds(); lastSeenAt = $recent.ToString('yyyy-MM-ddTHH:mm:ssZ'); project = $null; host = $null; pid = $null; reason = $null; transcriptPath = $null }
        Seed-Lease 'later-format' 'sess-T2' 300 @{ schema = 2 }
        Seed-Lease 'a:b' 'sess-A' 1
        $rows = @((Invoke-DeviceLease -Verb Status).Data)
        $row = $rows | Where-Object { $_.id -ceq 'seconds' }
        Assert-That ($null -ne $row -and $row.ageMinutes -ge 1.9 -and $row.ageMinutes -lt 3) "a time in seconds and RFC 3339 must read: $($row | ConvertTo-Json -Compress)"
        Assert-That ((Invoke-DeviceLease -Verb Claim -Id 'seconds').Exit -eq 3) 'a lease without the optional fields is respected'
        Assert-That (Test-LeaseFile 'later-format') 'an unknown schema is never swept'
        Assert-That ((Invoke-DeviceLease -Verb Release -Id 'later-format').Exit -eq 4) 'nor released'
        Assert-That ((Invoke-DeviceLease -Verb Claim -Id 'a_b').Exit -eq 3) 'a file name another key took is occupied, also for its owner'
        Assert-That ((Invoke-DeviceLease -Verb Release -Id 'a_b').Exit -eq 4 -and (Test-LeaseFile 'a:b')) 'and is not released under the wrong key'
        Assert-That ((Invoke-DeviceLease -Verb Release -Id 'a:b').Outcome -ceq 'released') 'its own key releases it'
    }
}
finally {
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if ($KeepScratch) { Write-Host "scratch kept: $scratch" }
    elseif ([IO.Directory]::Exists($scratch)) { try { [IO.Directory]::Delete($scratch, $true) } catch { Write-Host "scratch left: $scratch" } }
}
Write-Host ("{0} cases, {1} passed, {2} failed, {3} skipped, {4:N1} s" -f $run, $passed, $failed, $skipped, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0) { exit 1 }
exit 0
