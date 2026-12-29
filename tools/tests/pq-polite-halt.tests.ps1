#requires -Version 7.0
<#
.SYNOPSIS
    Fast test suite for CANONR-1443: polite sessionInterrupt halt with wrap-up message,
    bounded grace period, own-tree stop, lease/device/resource cleanup, immediate kill,
    unchanged halt: none behavior, halt-marker coordination, and pq stop -Level halt copy.

.DESCRIPTION
    Uses a throwaway scratch portfolio root, throwaway repository, stub runner script, and fake
    .ps1 filedo stub (no real filedo host, no network, no real provider CLI). Cases:

      1. Test-PqAgentSessionInterrupt, Get-PqAgentSessionHostGraceSeconds, Get-PqStopHaltLine,
         and pq.ps1 stop -Level halt copy for sessionInterrupt vs halt: none agents.
      2. Polite halt settling inside grace via Invoke-PqPassChild (interrupt -> wrap-up message
         -> status -> stop --grace 5s, degradedToKill = $false, ticket lease & device lease &
         resource tokens freed, Invoke-PqStopCleanup validate = 0 / dead locks / changed files).
      3. Grace timeout escalation (short -HaltGraceSeconds 0.4, session stays working ->
         interrupt -> message -> stop --grace 5s, degradedToKill = $true, leases & resources free).
      4. Immediate kill level on host-backed pass (stop --grace 1s, zero interrupt/message,
         killed = $true, halted = $false, leases free).
      5. Unchanged halt: none behavior (direct pass and host-backed pass with explicit halt: none
         -> immediate kill, zero interrupt/message, signal = 'none', grace = 0, degradedToKill = $true).
      6. Wait-SzaSessionHostPass -HaltMarkerPath coordination (interrupting holds waiting_input;
         wrapping stops cleanly on working -> waiting_input with Outcome = 'halted') and loop.ps1
         wiring checks for -AgentRecord $pick.record and pass.halt fields.
#>
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$pqLib = Join-Path $harness 'portfolio/lib'
$pqScript = Join-Path $harness 'portfolio/pq.ps1'

. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'queue-file.ps1')
. (Join-Path $pqLib 'picker.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'stop.ps1')
. (Join-Path $pqLib 'resources.ps1')
. (Join-Path $harness 'lib/filedo-session.ps1')
. (Join-Path $harness 'batch/_limit-hold.ps1')
. (Join-Path $harness 'batch/_pass-usage.ps1')
. (Join-Path $harness 'batch/_context-handoff.ps1')
. (Join-Path $harness 'batch/_session-host-pass.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-polite-halt-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
$null = [IO.Directory]::CreateDirectory($scratch)

$savedPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$savedProjectRoot = $env:SZA_PROJECT_ROOT
$savedProfilePath = $env:SZA_PROFILE_PATH
$savedFakeMode = $env:FAKE_FILEDO_MODE
$savedFakeState = $env:FAKE_FILEDO_STATE
$savedPollMs = $env:SZA_SESSION_HOST_POLL_MS
$savedAgentId = $env:SZA_AGENT_ID
$savedHarnessRoot = $env:SZA_HARNESS_ROOT

$utf8 = [Text.UTF8Encoding]::new($false)
$script:case = 0
function Check([bool]$Cond, [string]$What) { if (-not $Cond) { throw "case $($script:case): $What" } }
$script:caseSw = [Diagnostics.Stopwatch]::StartNew()
function Case([string]$Name) { $script:case++; $script:caseSw.Restart(); Write-Host "Case $($script:case): $Name..." -NoNewline }
function PassCase { Write-Host (" PASS ({0:F2}s)" -f $script:caseSw.Elapsed.TotalSeconds) -ForegroundColor Green }

function Write-FakeFileDoStub {
    param([Parameter(Mandatory)][string]$Path)
    $code = @'
param([Parameter(ValueFromRemainingArguments)][string[]]$Rest)
$mode = if ($env:FAKE_FILEDO_MODE) { $env:FAKE_FILEDO_MODE } else { 'polite-settle' }
$statePath = $env:FAKE_FILEDO_STATE
$utf8 = [Text.UTF8Encoding]::new($false)
function Emit($obj, [int]$code = 0) {
    Write-Output ($obj | ConvertTo-Json -Compress -Depth 10)
    exit $code
}
function LoadState {
    if ($statePath -and [IO.File]::Exists($statePath)) {
        try { return ([IO.File]::ReadAllText($statePath, $utf8) | ConvertFrom-Json -AsHashtable) } catch { }
    }
    return @{ calls = @(); statusPolls = 0; outputPolls = 0; interrupted = $false; messaged = $false; stopped = $false; state = 'working' }
}
function SaveState($st) {
    if ($statePath) {
        [IO.File]::WriteAllText($statePath, ($st | ConvertTo-Json -Compress -Depth 10), $utf8)
    }
}
$st = LoadState
$calls = [Collections.Generic.List[object]]::new()
if ($st.calls) { foreach ($c in $st.calls) { $calls.Add($c) } }
$calls.Add(@{ args = @($Rest); at = [DateTimeOffset]::UtcNow.ToString('o') })
$st.calls = @($calls)

if ($Rest.Count -ge 2 -and $Rest[0] -ceq 'session') {
    $sub = $Rest[1]
    if ($sub -ceq 'interrupt') {
        $sid = if ($Rest.Count -ge 3) { $Rest[2] } else { 'sess-1' }
        $st.interrupted = $true
        $st.state = 'waiting_input'
        SaveState $st
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ id = $sid; supported = $true; state = 'waiting_input' } }) 0
    }
    if ($sub -ceq 'message') {
        $sid = if ($Rest.Count -ge 3) { $Rest[2] } else { 'sess-1' }
        $st.messaged = $true
        $st.statusPolls = 0
        $st.state = 'working'
        SaveState $st
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ id = $sid; state = 'working'; record = [ordered]@{ id = 'msg-1' } } }) 0
    }
    if ($sub -ceq 'status') {
        $sid = if ($Rest.Count -ge 3) { $Rest[2] } else { 'sess-1' }
        $st.statusPolls = [int]$st.statusPolls + 1
        if ($mode -ceq 'polite-settle') {
            if ($st.messaged -and $st.statusPolls -ge 1) {
                $st.state = 'waiting_input'
            }
        }
        elseif ($mode -ceq 'stay-working') {
            $st.state = 'working'
        }
        elseif ($mode -ceq 'marker-hold') {
            if ($st.statusPolls -le 2) { $st.state = 'waiting_input' }
            elseif ($st.statusPolls -eq 3) {
                $st.state = 'working'
                if ($env:FAKE_HALT_MARKER) {
                    $hmNew = [ordered]@{ schema = 1; sessionId = $sid; ticket = 'T0001'; instance = 'pq1'; phase = 'wrapping'; graceSeconds = 30; requestedAt = [DateTimeOffset]::UtcNow.ToString('o') }
                    [IO.File]::WriteAllText($env:FAKE_HALT_MARKER, ($hmNew | ConvertTo-Json -Compress), $utf8)
                }
            }
            else { $st.state = 'waiting_input' }
        }
        SaveState $st
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ session = [ordered]@{ id = $sid; state = $st.state; exitCode = 0; logPath = '' } } }) 0
    }
    if ($sub -ceq 'output') {
        $sid = if ($Rest.Count -ge 3) { $Rest[2] } else { 'sess-1' }
        $st.outputPolls = [int]$st.outputPolls + 1
        SaveState $st
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ id = $sid; data = ''; offset = 0; nextOffset = 0; totalSize = 0; eof = $true; done = ($st.state -ceq 'ended'); state = $st.state; logPath = '' } }) 0
    }
    if ($sub -ceq 'stop') {
        $sid = if ($Rest.Count -ge 3) { $Rest[2] } else { 'sess-1' }
        $st.stopped = $true
        $st.state = 'ended'
        SaveState $st
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ session = [ordered]@{ id = $sid; state = 'ended'; exitCode = 0; stopReason = 'terminated' } } }) 0
    }
}
SaveState $st
Emit ([ordered]@{ schemaVersion = 1; status = 'error'; exitCode = 2; error = "unexpected args: $($Rest -join ' ')" }) 2
'@
    [IO.File]::WriteAllText($Path, $code, $utf8)
}

function Write-StubRunner {
    param([Parameter(Mandatory)][string]$Path)
    $code = @'
param(
    [string]$RepoRoot,
    [string]$Ids,
    [int]$MaxTickets = 1,
    [string]$Instance = 'pq1',
    [string]$ModelPolicy = '',
    [string]$PermissionMode = ''
)
Start-Sleep -Seconds 30
'@
    [IO.File]::WriteAllText($Path, $code, $utf8)
}

function New-FakeRepo {
    param([Parameter(Mandatory)][string]$Name)
    $dir = Join-Path $scratch $Name
    $null = [IO.Directory]::CreateDirectory((Join-Path $dir 'PLAN'))
    $null = [IO.Directory]::CreateDirectory((Join-Path $dir 'temp/spec-queue-runs'))
    $null = [IO.Directory]::CreateDirectory((Join-Path $dir 'temp/locks/leases'))
    $profile = [ordered]@{
        schemaVersion = 1
        envPrefix     = 'SZA'
        paths         = [ordered]@{
            specsDir     = 'PLAN'
            journal      = 'PLAN/ledger.jsonl'
            leasesDir    = 'temp/locks/leases'
            tempDir      = 'temp'
            queueRunsDir = 'temp/spec-queue-runs'
        }
    }
    [IO.File]::WriteAllText((Join-Path $dir '.sza-profile.json'), ($profile | ConvertTo-Json -Depth 6), $utf8)
    $ledgerRow = [ordered]@{ id = 'T0001'; status = 'In Progress'; priority = 50; file = 'PLAN/T0001_demo.md'; created = '2026-12-29'; updated = '2026-12-29' }
    [IO.File]::WriteAllText((Join-Path $dir 'PLAN/ledger.jsonl'), (($ledgerRow | ConvertTo-Json -Compress) + "`n"), $utf8)
    [IO.File]::WriteAllText((Join-Path $dir 'PLAN/T0001_demo.md'), "# T0001_demo`n`n**Status:** In Progress`n", $utf8)
    return $dir
}

function Seed-PassState {
    param(
        [Parameter(Mandatory)][string]$RepoDir,
        [Parameter(Mandatory)][string]$Instance,
        [Parameter(Mandatory)][string]$TicketId,
        [Parameter(Mandatory)][AllowEmptyString()][string]$SessionId,
        [Parameter(Mandatory)][string]$AgentSessionId,
        [Parameter(Mandatory)][string]$FileDoStub,
        [bool]$WriteHostChild = $true
    )
    $leasePath = Join-Path $RepoDir "temp/locks/leases/$TicketId.json"
    $leaseObj = [ordered]@{
        id        = $TicketId
        sessionId = $AgentSessionId
        reason    = "run-spec-queue $Instance"
        pid       = $PID
        createdAt = [DateTimeOffset]::UtcNow.ToString('o')
    }
    [IO.File]::WriteAllText($leasePath, ($leaseObj | ConvertTo-Json -Compress), $utf8)

    $devDir = Join-Path $env:SZA_PORTFOLIO_ROOT 'devices'
    $null = [IO.Directory]::CreateDirectory($devDir)
    $devLeasePath = Join-Path $devDir 'phone-test.json'
    $devObj = [ordered]@{
        id        = 'phone-test'
        sessionId = $AgentSessionId
        holder    = ''
        project   = 'demo'
        reason    = "test $TicketId"
        pid       = $PID
        createdAt = [DateTimeOffset]::UtcNow.ToString('o')
        lastSeen  = [DateTimeOffset]::UtcNow.ToString('o')
    }
    [IO.File]::WriteAllText($devLeasePath, ($devObj | ConvertTo-Json -Compress), $utf8)

    $runChild = Join-Path $RepoDir "temp/spec-queue-runs/child-$Instance.json"
    $tempChild = Join-Path $RepoDir "temp/active-child.$Instance.json"
    if ($WriteHostChild) {
        $childObj = [ordered]@{
            schema         = 1
            pid            = 0
            startTicks     = 0
            instance       = $Instance
            ticket         = $TicketId
            runnerPid      = $PID
            startedAt      = (Get-Date).ToString('s')
            launchBackend  = 'filedoHost'
            sessionId      = $SessionId
            sessionLogPath = ''
            filedoExe      = $FileDoStub
        }
        $json = $childObj | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($runChild, $json, $utf8)
        [IO.File]::WriteAllText($tempChild, $json, $utf8)
    }
    else {
        foreach ($p in @($runChild, $tempChild)) {
            if ([IO.File]::Exists($p)) { [IO.File]::Delete($p) }
        }
    }

    return [pscustomobject]@{
        LeasePath       = $leasePath
        DeviceLeasePath = $devLeasePath
        RunChildPath    = $runChild
        TempChildPath   = $tempChild
        HaltMarkerPath  = (Join-Path $RepoDir "temp/spec-queue-runs/halt-$Instance.json")
    }
}

function Read-StubCalls {
    param([string]$StateFile)
    if (-not [IO.File]::Exists($StateFile)) { return @() }
    $st = [IO.File]::ReadAllText($StateFile, $utf8) | ConvertFrom-Json -AsHashtable
    return @($st.calls)
}

function Reset-StubState {
    param([string]$StateFile)
    if ([IO.File]::Exists($StateFile)) { [IO.File]::Delete($StateFile) }
}

function Wait-StopAfterDelay {
    param([string]$Level)
    return [scriptblock]::Create("
        `$script:swCalls = if (`$null -eq `$script:swCalls) { 1 } else { `$script:swCalls + 1 }
        if (`$script:swCalls -ge 1) { return [pscustomobject]@{ kind = 'all'; level = '$Level' } }
        return `$null
    ")
}

try {
    $portfolioRoot = Join-Path $scratch 'portfolio'
    $null = [IO.Directory]::CreateDirectory((Join-Path $portfolioRoot 'run'))
    $env:SZA_PORTFOLIO_ROOT = $portfolioRoot
    $env:SZA_HARNESS_ROOT = $harness
    $env:SZA_SESSION_HOST_POLL_MS = '15'

    $stub = Join-Path $scratch 'fake-filedo.ps1'
    Write-FakeFileDoStub -Path $stub
    $runnerStub = Join-Path $scratch 'stub-runner.ps1'
    Write-StubRunner -Path $runnerStub
    $stateFile = Join-Path $scratch 'fake-state.json'
    $env:FAKE_FILEDO_STATE = $stateFile

    $demoRepo = New-FakeRepo -Name 'demo-repo'
    $env:SZA_PROJECT_ROOT = $demoRepo
    [Environment]::SetEnvironmentVariable('SZA_PROFILE_PATH', $null)

    # ---------------------------------------------------------------------------------------------
    # Case 1: Helpers and pq stop -Level halt copy for sessionInterrupt vs halt: none
    # ---------------------------------------------------------------------------------------------
    Case 'helpers and pq stop -Level halt copy distinguish sessionInterrupt from halt: none'
    $hostRec = [pscustomobject]@{
        name        = 'codex'
        halt        = 'sessionInterrupt'
        sessionHost = [pscustomobject]@{ enabled = $true; profile = 'codex-pq'; graceSeconds = 45 }
    }
    $hostDefaultRec = [pscustomobject]@{
        name        = 'codex-default'
        sessionHost = [pscustomobject]@{ enabled = $true; profile = 'codex-pq' }
    }
    $hostDisabledRec = [pscustomobject]@{
        name        = 'codex-off'
        halt        = 'sessionInterrupt'
        sessionHost = [pscustomobject]@{ enabled = $false; profile = 'codex-pq' }
    }
    $noneRec = [pscustomobject]@{ name = 'legacy'; halt = 'none' }
    $noneHostRec = [pscustomobject]@{
        name        = 'host-none'
        halt        = 'none'
        sessionHost = [pscustomobject]@{ enabled = $true; profile = 'codex-pq' }
    }

    Check (Test-PqAgentSessionInterrupt -AgentRecord $hostRec) 'explicit sessionInterrupt + enabled should be true'
    Check (Test-PqAgentSessionInterrupt -AgentRecord $hostDefaultRec) 'empty halt + enabled sessionHost should be true'
    Check (-not (Test-PqAgentSessionInterrupt -AgentRecord $hostDisabledRec)) 'disabled sessionHost should be false'
    Check (-not (Test-PqAgentSessionInterrupt -AgentRecord $noneRec)) 'halt: none should be false'
    Check (-not (Test-PqAgentSessionInterrupt -AgentRecord $noneHostRec)) 'explicit halt: none with sessionHost should be false'
    Check ((Get-PqAgentSessionHostGraceSeconds -AgentRecord $hostRec) -eq 45) 'graceSeconds should read 45'
    Check ((Get-PqAgentSessionHostGraceSeconds -AgentRecord $hostDefaultRec) -eq 60) 'default graceSeconds should be 60'

    $politeLine = Get-PqStopHaltLine -PassKey 'demo:T0001' -AgentRecord $hostRec
    $legacyLine = Get-PqStopHaltLine -PassKey 'demo:T0002' -AgentRecord $noneRec
    Check ($politeLine -match 'sessionInterrupt' -and $politeLine -match '45s' -and $politeLine -notmatch 'no polite interrupt') "unexpected polite line: $politeLine"
    Check ($legacyLine -match 'no polite interrupt exists') "unexpected legacy line: $legacyLine"

    $regObj = [ordered]@{
        schemaVersion = '1.0'
        repos         = @([ordered]@{ key = 'demo'; path = $demoRepo; enabled = $true })
        agents        = @(
            [ordered]@{ name = 'codex'; command = 'codex'; model = 'gpt-6.2-sol'; effort = 'high'; halt = 'sessionInterrupt'; sessionHost = [ordered]@{ enabled = $true; profile = 'codex-pq'; graceSeconds = 45 } },
            [ordered]@{ name = 'legacy'; command = 'claude'; model = 'sonnet'; effort = 'medium'; halt = 'none' }
        )
        agentOrder    = @('codex', 'legacy')
    }
    $regPath = Get-PqPath -Kind registry
    [IO.File]::WriteAllText($regPath, ($regObj | ConvertTo-Json -Depth 8), $utf8)
    $regReadCheck = Read-PqRegistry -Path $regPath
    Check $regReadCheck.ok "test registry invalid: $(@($regReadCheck.errors | ForEach-Object { $_.name + '@' + $_.where + ':' + $_.message }) -join '; ')"
    $selfProc = Get-Process -Id $PID
    $selfTicks = [string]$selfProc.StartTime.ToUniversalTime().Ticks
    [IO.File]::WriteAllText((Join-Path $portfolioRoot 'run/worker-1.json'), ([ordered]@{ pid = $PID; procStart = $selfTicks; repository = 'demo'; ticket = 'T0001'; agent = 'codex'; since = (Get-Date).ToString('o') } | ConvertTo-Json -Compress), $utf8)
    [IO.File]::WriteAllText((Join-Path $portfolioRoot 'run/worker-2.json'), ([ordered]@{ pid = $PID; procStart = $selfTicks; repository = 'demo'; ticket = 'T0002'; agent = 'legacy'; since = (Get-Date).ToString('o') } | ConvertTo-Json -Compress), $utf8)

    $pqAst = [Management.Automation.Language.Parser]::ParseFile($pqScript, [ref]$null, [ref]$null)
    $invokeStopAst = $pqAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Invoke-PqStop' }, $false)
    Check ($null -ne $invokeStopAst) 'Invoke-PqStop function not found in pq.ps1'
    . ([scriptblock]::Create($invokeStopAst.Extent.Text))
    $Cancel = $false; $Level = 'halt'; $Kill = $false; $Worker = 0; $Repo = ''; $Agent = ''; $Ticket = ''
    function Read-PqRegistryIfAny { return (Read-PqRegistry -Path (Get-PqPath -Kind registry)).registry }
    function Write-PqOwnerAction { param([string]$Action) }
    $pqOut = @(Invoke-PqStop)
    $pqText = ($pqOut -join "`n")
    Check ($pqText -match 'demo:T0001.*polite sessionInterrupt with 45s grace') "missing polite stop line for T0001: $pqText"
    Check ($pqText -match 'demo:T0002.*no polite interrupt exists') "missing legacy stop line for T0002: $pqText"
    $stopFile = Join-Path $portfolioRoot 'STOP'
    if ([IO.File]::Exists($stopFile)) { [IO.File]::Delete($stopFile) }
    Remove-Item -LiteralPath (Join-Path $portfolioRoot 'run/worker-1.json'), (Join-Path $portfolioRoot 'run/worker-2.json') -ErrorAction SilentlyContinue
    PassCase

    # Mock Invoke-PqRepoChild to keep the suite fast (<= 5 s) while asserting exact script names and args
    # passed by Remove-PqKilledPassLease to ticket-lease.ps1 and device-lease.ps1.
    $script:mockedReleases = [Collections.Generic.List[object]]::new()
    function Invoke-PqRepoChild {
        param([string]$RepoPath, [string]$Script, [string[]]$Arguments, [int]$TimeoutSeconds = 300, [hashtable]$ExtraEnv = $null)
        $script:mockedReleases.Add([pscustomobject]@{ script = [IO.Path]::GetFileName($Script); args = @($Arguments) })
        if ([IO.Path]::GetFileName($Script) -ceq 'ticket-lease.ps1' -and ($Arguments -contains 'Release')) {
            $idIdx = [array]::IndexOf($Arguments, '-Id')
            if ($idIdx -ge 0 -and ($idIdx + 1) -lt $Arguments.Count) {
                $lp = Join-Path $RepoPath "temp/locks/leases/$($Arguments[$idIdx + 1]).json"
                if ([IO.File]::Exists($lp)) { [IO.File]::Delete($lp) }
            }
        }
        elseif ([IO.Path]::GetFileName($Script) -ceq 'device-lease.ps1' -and ($Arguments -contains 'Release')) {
            $sidIdx = [array]::IndexOf($Arguments, '-OwnerSessionId')
            if ($sidIdx -ge 0 -and ($sidIdx + 1) -lt $Arguments.Count) {
                $targetSid = [string]$Arguments[$sidIdx + 1]
                $dd = Join-Path $env:SZA_PORTFOLIO_ROOT 'devices'
                if ([IO.Directory]::Exists($dd)) {
                    foreach ($f in [IO.Directory]::EnumerateFiles($dd, '*.json')) {
                        $dObj = [IO.File]::ReadAllText($f, $utf8) | ConvertFrom-Json
                        if ([string]$dObj.sessionId -ceq $targetSid) { [IO.File]::Delete($f) }
                    }
                }
            }
        }
        return @{ code = 0; stdout = ''; stderr = ''; timedOut = $false; ms = 1 }
    }

    # ---------------------------------------------------------------------------------------------
    # Case 2: Polite halt settles cleanly inside grace (degradedToKill = $false)
    # ---------------------------------------------------------------------------------------------
    Case 'polite halt interrupts, sends wrap-up, settles in grace, stops --grace 5s, frees lease/device/resources'
    $script:mockedReleases.Clear()
    Reset-StubState -StateFile $stateFile
    $env:FAKE_FILEDO_MODE = 'polite-settle'
    $seeded = Seed-PassState -RepoDir $demoRepo -Instance 'pq1' -TicketId 'T0001' -SessionId 'sess-polite' -AgentSessionId 'agent-sess-polite' -FileDoStub $stub
    $fakeReg = [pscustomobject]@{ resources = [pscustomobject]@{ build = 2; emulator = 1 } }
    $tok = Request-PqResources -Registry $fakeReg -RepoKey 'demo' -TicketId 'T0001' -Verify 'build' -PassId 'pass-1'
    Check $tok.ok 'could not acquire build resource token for test'

    $script:swCalls = 0
    $swPolite = {
        $script:swCalls++
        if ($script:swCalls -ge 1) { return [pscustomobject]@{ kind = 'all'; level = 'halt' } }
        return $null
    }
    $resPolite = Invoke-PqPassChild -Script $runnerStub -RepoPath $demoRepo -TicketId 'T0001' -Instance 'pq1' `
        -PermissionMode 'bypassPermissions' -StopWatcher $swPolite -AgentRecord $hostRec -HaltGraceSeconds 5 -HaltRunnerExitWaitMs 50
    $releasedTokens = @(Remove-PqResources -RepoKey 'demo' -TicketId 'T0001')
    $cleanup = Invoke-PqStopCleanup -RepoPath $demoRepo -HarnessRoot $harness -Since ([DateTime]::Now.AddMinutes(-5)) `
        -Invoker { param($rp, $sc, $a) @{ code = 0; timedOut = $false; stdout = ''; stderr = '' } }

    Check ($resPolite.killed -eq $true -and $resPolite.halted -eq $true) "expected killed+halted: $($resPolite | ConvertTo-Json -Compress)"
    Check ($resPolite.haltSignal -ceq 'sessionInterrupt') "expected sessionInterrupt, got '$($resPolite.haltSignal)'"
    Check ($resPolite.degradedToKill -eq $false) "expected degradedToKill = false, got $($resPolite.degradedToKill)"
    $calls = Read-StubCalls -StateFile $stateFile
    $verbs = @($calls | ForEach-Object { if ($_.args.Count -ge 2) { "$($_.args[0]) $($_.args[1])" } else { '' } })
    Check ($verbs -contains 'session interrupt' -and $verbs -contains 'session message' -and $verbs -contains 'session stop') "missing expected calls: $($verbs -join ', ')"
    $idxInt = [array]::IndexOf($verbs, 'session interrupt')
    $idxMsg = [array]::IndexOf($verbs, 'session message')
    $idxStop = [array]::IndexOf($verbs, 'session stop')
    Check ($idxInt -lt $idxMsg -and $idxMsg -lt $idxStop) "wrong call order: $($verbs -join ' -> ')"
    $msgArgs = @($calls[$idxMsg].args)
    $textIdx = [array]::IndexOf($msgArgs, '--text')
    $msgText = if ($textIdx -ge 0 -and ($textIdx + 1) -lt $msgArgs.Count) { [string]$msgArgs[$textIdx + 1] } else { '' }
    Check ($msgText -match 'Stop all new edits' -and $msgText -match 'locks' -and $msgText -match 'update\.ps1') "wrap-up message missing instructions: $msgText"
    $stopArgs = @($calls[$idxStop].args)
    Check (($stopArgs -join ' ') -match '--grace 5s') "expected --grace 5s on polite stop, got: $($stopArgs -join ' ')"
    Check (-not [IO.File]::Exists($seeded.LeasePath)) 'ticket lease was not released'
    Check (-not [IO.File]::Exists($seeded.DeviceLeasePath)) 'device lease was not released'
    $tlCall = @($script:mockedReleases | Where-Object { $_.script -ceq 'ticket-lease.ps1' })
    $dlCall = @($script:mockedReleases | Where-Object { $_.script -ceq 'device-lease.ps1' })
    Check ($tlCall.Count -eq 1 -and (($tlCall[0].args -join ' ') -ceq '-Verb Release -Id T0001 -Force')) "unexpected ticket-lease call: $($tlCall | ConvertTo-Json -Compress)"
    $dlArgLines = @($dlCall | ForEach-Object { $_.args -join ' ' })
    Check ($dlCall.Count -eq 2 -and ($dlArgLines -ccontains '-Verb Release -All -OwnerSessionId agent-sess-polite -Reason pq-stop T0001') -and ($dlArgLines -ccontains '-Verb Release -All -OwnerSessionId sess-polite -Reason pq-stop T0001')) "unexpected device-lease call: $($dlCall | ConvertTo-Json -Compress)"
    Check (-not [IO.File]::Exists($seeded.RunChildPath) -and -not [IO.File]::Exists($seeded.TempChildPath)) 'active-child files leaked'
    Check (-not [IO.File]::Exists($seeded.HaltMarkerPath)) 'halt marker leaked'
    Check ($releasedTokens -contains 'build') 'resource token was not released'
    Check ($cleanup.validate -eq 0 -and $cleanup.locks.Build -eq 0 -and $cleanup.locks.Code -eq 0) "unexpected cleanup result: $($cleanup | ConvertTo-Json -Compress)"
    PassCase

    # ---------------------------------------------------------------------------------------------
    # Case 3: Grace timeout escalation (degradedToKill = $true)
    # ---------------------------------------------------------------------------------------------
    Case 'grace timeout escalates to stop --grace 5s with degradedToKill = true and frees leases/resources'
    $script:mockedReleases.Clear()
    Reset-StubState -StateFile $stateFile
    $env:FAKE_FILEDO_MODE = 'stay-working'
    $seeded3 = Seed-PassState -RepoDir $demoRepo -Instance 'pq2' -TicketId 'T0001' -SessionId 'sess-timeout' -AgentSessionId 'agent-sess-timeout' -FileDoStub $stub
    $tok3 = Request-PqResources -Registry $fakeReg -RepoKey 'demo' -TicketId 'T0001' -Verify 'build' -PassId 'pass-3'
    Check $tok3.ok 'could not acquire build token for case 3'

    $script:swCalls = 0
    $swTimeout = {
        $script:swCalls++
        if ($script:swCalls -ge 1) { return [pscustomobject]@{ kind = 'all'; level = 'halt' } }
        return $null
    }
    $resTimeout = Invoke-PqPassChild -Script $runnerStub -RepoPath $demoRepo -TicketId 'T0001' -Instance 'pq2' `
        -PermissionMode 'bypassPermissions' -StopWatcher $swTimeout -AgentRecord $hostRec -HaltGraceSeconds 0.15 -HaltRunnerExitWaitMs 50
    $released3 = @(Remove-PqResources -RepoKey 'demo' -TicketId 'T0001')

    Check ($resTimeout.killed -eq $true -and $resTimeout.halted -eq $true) "expected killed+halted: $($resTimeout | ConvertTo-Json -Compress)"
    Check ($resTimeout.haltSignal -ceq 'sessionInterrupt') "expected sessionInterrupt, got '$($resTimeout.haltSignal)'"
    Check ($resTimeout.degradedToKill -eq $true) "expected degradedToKill = true on grace expiry"
    $calls3 = Read-StubCalls -StateFile $stateFile
    $stopCall3 = @($calls3 | Where-Object { $_.args.Count -ge 2 -and $_.args[0] -ceq 'session' -and $_.args[1] -ceq 'stop' })
    Check ($stopCall3.Count -eq 1 -and (($stopCall3[0].args -join ' ') -match '--grace 5s')) 'expected 1 session stop --grace 5s after grace timeout'
    Check (-not [IO.File]::Exists($seeded3.LeasePath)) 'ticket lease leaked on timeout escalation'
    Check (-not [IO.File]::Exists($seeded3.DeviceLeasePath)) 'device lease leaked on timeout escalation'
    Check ($released3 -contains 'build') 'resource token leaked on timeout escalation'
    PassCase

    # ---------------------------------------------------------------------------------------------
    # Case 4: Immediate kill uses stop --grace 1s with zero interrupt/message
    # ---------------------------------------------------------------------------------------------
    Case 'kill level stops host session immediately with --grace 1s and zero interrupt/message'
    Reset-StubState -StateFile $stateFile
    $env:FAKE_FILEDO_MODE = 'stay-working'
    $seeded4 = Seed-PassState -RepoDir $demoRepo -Instance 'pq3' -TicketId 'T0001' -SessionId 'sess-kill' -AgentSessionId 'agent-sess-kill' -FileDoStub $stub

    $script:swCalls = 0
    $swKill = {
        $script:swCalls++
        if ($script:swCalls -ge 1) { return [pscustomobject]@{ kind = 'all'; level = 'kill' } }
        return $null
    }
    $resKill = Invoke-PqPassChild -Script $runnerStub -RepoPath $demoRepo -TicketId 'T0001' -Instance 'pq3' `
        -PermissionMode 'bypassPermissions' -StopWatcher $swKill -AgentRecord $hostRec -HaltGraceSeconds 5

    Check ($resKill.killed -eq $true -and $resKill.halted -eq $false) "expected killed=true halted=false: $($resKill | ConvertTo-Json -Compress)"
    $calls4 = Read-StubCalls -StateFile $stateFile
    $verbs4 = @($calls4 | ForEach-Object { if ($_.args.Count -ge 2) { "$($_.args[0]) $($_.args[1])" } else { '' } })
    Check ($verbs4 -notcontains 'session interrupt' -and $verbs4 -notcontains 'session message') "kill must not interrupt or message: $($verbs4 -join ', ')"
    $stopCall4 = @($calls4 | Where-Object { $_.args.Count -ge 2 -and $_.args[0] -ceq 'session' -and $_.args[1] -ceq 'stop' })
    Check ($stopCall4.Count -eq 1 -and (($stopCall4[0].args -join ' ') -match '--grace 1s')) 'expected session stop --grace 1s on kill'
    Check (-not [IO.File]::Exists($seeded4.LeasePath)) 'ticket lease leaked on kill'
    Check (-not [IO.File]::Exists($seeded4.DeviceLeasePath)) 'device lease leaked on kill'
    PassCase

    # ---------------------------------------------------------------------------------------------
    # Case 5: Unchanged halt: none behavior (direct and host-backed with explicit halt: none)
    # ---------------------------------------------------------------------------------------------
    Case 'halt: none preserves immediate kill with signal=none, grace=0, degradedToKill=true'
    Reset-StubState -StateFile $stateFile
    $seeded5a = Seed-PassState -RepoDir $demoRepo -Instance 'pq4' -TicketId 'T0001' -SessionId '' -AgentSessionId 'agent-sess-none-direct' -FileDoStub $stub -WriteHostChild $false
    $script:swCalls = 0
    $swNoneA = {
        $script:swCalls++
        if ($script:swCalls -ge 1) { return [pscustomobject]@{ kind = 'all'; level = 'halt' } }
        return $null
    }
    $resNoneA = Invoke-PqPassChild -Script $runnerStub -RepoPath $demoRepo -TicketId 'T0001' -Instance 'pq4' `
        -PermissionMode 'bypassPermissions' -StopWatcher $swNoneA -AgentRecord $noneRec
    Check ($resNoneA.killed -eq $true -and $resNoneA.halted -eq $true -and $resNoneA.haltSignal -ceq 'none' -and $resNoneA.haltGrace -eq 0 -and $resNoneA.degradedToKill -eq $true) "unexpected direct halt:none result: $($resNoneA | ConvertTo-Json -Compress)"
    Check (-not [IO.File]::Exists($seeded5a.LeasePath)) 'direct halt:none lease leaked'
    Check (@(Read-StubCalls -StateFile $stateFile).Count -eq 0) 'direct halt:none must not call filedo stub'

    Reset-StubState -StateFile $stateFile
    $seeded5b = Seed-PassState -RepoDir $demoRepo -Instance 'pq5' -TicketId 'T0001' -SessionId 'sess-host-none' -AgentSessionId 'agent-sess-host-none' -FileDoStub $stub -WriteHostChild $true
    $script:swCalls = 0
    $swNoneB = {
        $script:swCalls++
        if ($script:swCalls -ge 1) { return [pscustomobject]@{ kind = 'all'; level = 'halt' } }
        return $null
    }
    $resNoneB = Invoke-PqPassChild -Script $runnerStub -RepoPath $demoRepo -TicketId 'T0001' -Instance 'pq5' `
        -PermissionMode 'bypassPermissions' -StopWatcher $swNoneB -AgentRecord $noneHostRec
    Check ($resNoneB.killed -eq $true -and $resNoneB.halted -eq $true -and $resNoneB.haltSignal -ceq 'none' -and $resNoneB.haltGrace -eq 0 -and $resNoneB.degradedToKill -eq $true) "unexpected host halt:none result: $($resNoneB | ConvertTo-Json -Compress)"
    $calls5b = Read-StubCalls -StateFile $stateFile
    $verbs5b = @($calls5b | ForEach-Object { if ($_.args.Count -ge 2) { "$($_.args[0]) $($_.args[1])" } else { '' } })
    Check ($verbs5b -notcontains 'session interrupt' -and $verbs5b -notcontains 'session message') "host halt:none must not interrupt or message"
    Check ((@($calls5b | Where-Object { $_.args.Count -ge 2 -and $_.args[1] -ceq 'stop' })[0].args -join ' ') -match '--grace 1s') 'host halt:none must stop with --grace 1s'
    Check (-not [IO.File]::Exists($seeded5b.LeasePath)) 'host halt:none lease leaked'
    PassCase

    # ---------------------------------------------------------------------------------------------
    # Case 6: Wait-SzaSessionHostPass halt-marker coordination + loop.ps1 wiring checks
    # ---------------------------------------------------------------------------------------------
    Case 'Wait-SzaSessionHostPass honors halt marker phases and loop.ps1 passes AgentRecord and pass.halt fields'
    Reset-StubState -StateFile $stateFile
    $env:FAKE_FILEDO_MODE = 'marker-hold'
    $hmPath = Join-Path $scratch 'halt-marker.json'
    $env:FAKE_HALT_MARKER = $hmPath
    [IO.File]::WriteAllText($hmPath, ([ordered]@{ schema = 1; sessionId = 'sess-hm'; ticket = 'T0001'; instance = 'pq1'; phase = 'interrupting'; graceSeconds = 30; requestedAt = [DateTimeOffset]::UtcNow.ToString('o') } | ConvertTo-Json -Compress), $utf8)
    $script:hmStatusChecks = 0
    $waitHm = Wait-SzaSessionHostPass -SessionId 'sess-hm' -FileDoExe $stub -InitialState 'working' -CaptureOutput $false `
        -TicketId 'T0001' -StatusBefore 'In Progress' -TimeoutMinutes 1 -StatusGraceMinutes 0.001 -PollIntervalMs 15 `
        -HaltMarkerPath $hmPath `
        -GetTicketStatusCallback {
            param($tid)
            $script:hmStatusChecks++
            return 'Implemented'
        }
    [Environment]::SetEnvironmentVariable('FAKE_HALT_MARKER', $null)
    Check ($waitHm.Outcome -ceq 'halted' -and $waitHm.Halted -eq $true -and $waitHm.SessionStopped -eq $true) "expected halted wait result: $($waitHm | ConvertTo-Json -Compress)"
    Check ($script:hmStatusChecks -eq 0) "StatusGraceMinutes callback must be suppressed while halt is active (got $($script:hmStatusChecks))"
    $hmCalls = Read-StubCalls -StateFile $stateFile
    $hmStatusCalls = @($hmCalls | Where-Object { $_.args.Count -ge 2 -and $_.args[0] -ceq 'session' -and $_.args[1] -ceq 'status' })
    Check ($hmStatusCalls.Count -ge 4) "expected interrupting phase to hold waiting_input and wrapping phase to wait for working->waiting_input (status polls=$($hmStatusCalls.Count))"

    $loopText = [IO.File]::ReadAllText((Join-Path $pqLib 'loop.ps1'), $utf8)
    Check ($loopText.Contains('-AgentRecord $pick.record')) 'Start-PqLoop must pass -AgentRecord $pick.record to Invoke-PqPassChild'
    Check ($loopText.Contains("Get-PqValue `$childRes 'haltSignal' 'none'")) 'pass.halt must read haltSignal'
    Check ($loopText.Contains("Get-PqValue `$childRes 'haltGrace' 0")) 'pass.halt must read haltGrace'
    Check ($loopText.Contains("Get-PqValue `$childRes 'degradedToKill' `$true")) 'pass.halt must read degradedToKill'
    Check ($loopText.Contains("signal = `$hSig; grace = `$hGrace; degradedToKill = `$hDegraded")) 'pass.halt must emit signal, grace, degradedToKill'

    $runnerText = [IO.File]::ReadAllText((Join-Path $harness 'batch/run-spec-queue.ps1'), $utf8)
    Check ($runnerText.Contains('-HaltMarkerPath $haltMarkerFile')) 'run-spec-queue.ps1 must pass -HaltMarkerPath'
    Check ($runnerText.Contains("-Grace '1s'")) 'run-spec-queue.ps1 -Stop -Kill must use --grace 1s'
    PassCase

    Write-Host "`nAll 6 test cases passed successfully." -ForegroundColor Green
}
finally {
    [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $savedPortfolioRoot)
    [Environment]::SetEnvironmentVariable('SZA_PROJECT_ROOT', $savedProjectRoot)
    [Environment]::SetEnvironmentVariable('SZA_PROFILE_PATH', $savedProfilePath)
    [Environment]::SetEnvironmentVariable('FAKE_FILEDO_MODE', $savedFakeMode)
    [Environment]::SetEnvironmentVariable('FAKE_FILEDO_STATE', $savedFakeState)
    [Environment]::SetEnvironmentVariable('SZA_SESSION_HOST_POLL_MS', $savedPollMs)
    [Environment]::SetEnvironmentVariable('SZA_AGENT_ID', $savedAgentId)
    [Environment]::SetEnvironmentVariable('SZA_HARNESS_ROOT', $savedHarnessRoot)
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
