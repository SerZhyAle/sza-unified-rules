#requires -Version 7.0
<# Fast unit suite for CANONR-0387 (TASK-FLOW 0.62): pq worker state replace retry, shared readers, idle seen refresh,
dead worker cleanup & status summary, launch-failed diagnostics/metadata/retry, and resource.wait deduplication.
Exit 0 on success, 1 on a failed assertion.

Cases:
  1. held reader (FileShare.Read): Set-PqWorkerState, Update-PqWorkerSeen and Set-PqWorkerPass succeed when reader
     releases within retry budget, and fail naming the target file when held past budget; Read-PqTextShared does not block.
  2. idle seen refresh: Start-PqLoop wait loop advances worker seen during a poll slice; pq status prints 0/1 min ago.
  3. dead slot files: Remove-PqStaleWorkerFiles and Get-PqWorkerSlot remove dead slots above maxWorkers or older than
     the stale window while never touching live workers; pq status folds remaining dead slots into one dead slots line.
  4. launch-failed: Invoke-PqPassChild returns error on start failure; Start-PqLoop records pass.end d.error (cut to 300),
     populates runs.jsonl model/complexity from pick, retries 2 times with backoff (default 30s/120s), then drops on 3rd.
  5. resource.wait deduplication: emits one resource.wait and one dispatch.skip when wait starts, suppresses repeats on
     unchanged held/cap re-ranks, and emits again only when held or cap changes.

Touches: portfolio/lib (paths, events, registry, ledger-watch, loop, picker, rank, xrepo, waiting, resources, agents, stop, releases),
portfolio/pq.ps1 (status text formatting), and a throwaway directory under the system temp directory. Writes nothing else. #>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$pqLib = Join-Path $harness 'portfolio/lib'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-worker-rel-' + [guid]::NewGuid().ToString('N'))
$portfolio = Join-Path $scratch 'portfolio'
$demoRepo = Join-Path $scratch 'demo-repo'
foreach ($d in @($portfolio, (Join-Path $portfolio 'run'), (Join-Path $portfolio 'log'), (Join-Path $demoRepo 'PLAN'), (Join-Path $demoRepo 'temp/spec-queue'))) {
    $null = [IO.Directory]::CreateDirectory($d)
}
$utf8 = [Text.UTF8Encoding]::new($false)
$priorRoot = $env:SZA_PORTFOLIO_ROOT
$priorProject = $env:SZA_PROJECT_ROOT
$env:SZA_PORTFOLIO_ROOT = $portfolio
$env:SZA_PROJECT_ROOT = $demoRepo

. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'queue-file.ps1')
. (Join-Path $pqLib 'picker.ps1')
. (Join-Path $pqLib 'rank.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'xrepo.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'agents.ps1')
. (Join-Path $pqLib 'stop.ps1')
. (Join-Path $pqLib 'occupancy.ps1')
. (Join-Path $pqLib 'resources.ps1')
. (Join-Path $pqLib 'waiting.ps1')
. (Join-Path $pqLib 'releases.ps1')

$script:failed = 0
$script:passed = 0
function Assert-True([bool]$Cond, [string]$Case) {
    if ($Cond) { $script:passed++; Write-Output "PASS $Case" }
    else { $script:failed++; Write-Output "FAIL $Case" }
}
function Assert-Equal($Actual, $Expected, [string]$Case) {
    if ("$Actual" -cne "$Expected") { $script:failed++; Write-Output "FAIL $Case - expected [$Expected], got [$Actual]" }
    else { $script:passed++; Write-Output "PASS $Case" }
}

$script:delayRunspace = [RunspaceFactory]::CreateRunspace([Management.Automation.Runspaces.InitialSessionState]::CreateDefault2())
$script:delayRunspace.Open()
function Release-AfterMs([IO.FileStream]$Stream, [int]$DelayMs) {
    $ps = [PowerShell]::Create()
    $ps.Runspace = $script:delayRunspace
    $null = $ps.AddScript({
        param($s, $ms)
        [Threading.Thread]::Sleep($ms)
        try { $s.Dispose() } catch { }
    }).AddArgument($Stream).AddArgument($DelayMs)
    $iar = $ps.BeginInvoke()
    return @{ ps = $ps; iar = $iar }
}
function Close-DelayedRelease($Handle) {
    if ($null -eq $Handle) { return }
    try { $null = $Handle.ps.EndInvoke($Handle.iar) } catch { }
    try { $Handle.ps.Dispose() } catch { }
}

try {
    # ---- 1. Held reader (Slice A) ----
    Set-PqWorkerState -Slot 1 -Repo 'demo' -Ticket 'DEMO-0001' -Title 'Initial' -Agent 'gemini'
    $wf1 = Join-Path $portfolio 'run\worker-1.json'

    # Read-PqTextShared reads cleanly alongside another shared reader (FileShare.ReadWrite|Delete) without blocking.
    $sharedFs = [IO.FileStream]::new($wf1, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        $sharedText = Read-PqTextShared $wf1
        Assert-True ($sharedText -match 'DEMO-0001') 'slice A: Read-PqTextShared reads with ReadWrite|Delete sharing'
    }
    finally { $sharedFs.Dispose() }

    # Held FileShare.Read reader released within retry budget -> Set-PqWorkerState, Update-PqWorkerSeen, Set-PqWorkerPass succeed.
    $fs1 = [IO.FileStream]::new($wf1, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $t1 = Release-AfterMs -Stream $fs1 -DelayMs 35
    try {
        Set-PqWorkerState -Slot 1 -Repo 'demo' -Ticket 'DEMO-0003' -Title 'AfterRetry' -Agent 'gemini'
        Assert-Equal (Read-PqState $wf1).ticket 'DEMO-0003' 'slice A: Set-PqWorkerState retries past transient FileShare.Read reader'
    }
    finally { Close-DelayedRelease $t1; try { $fs1.Dispose() } catch { } }

    $oldSeen = (Read-PqState $wf1).seen
    Start-Sleep -Milliseconds 15
    $fs2 = [IO.FileStream]::new($wf1, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $t2 = Release-AfterMs -Stream $fs2 -DelayMs 35
    try {
        Update-PqWorkerSeen -Slot 1
        Assert-True ((Read-PqState $wf1).seen -cne $oldSeen) 'slice A: Update-PqWorkerSeen retries past transient FileShare.Read reader'
    }
    finally { Close-DelayedRelease $t2; try { $fs2.Dispose() } catch { } }

    $fs3 = [IO.FileStream]::new($wf1, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $t3 = Release-AfterMs -Stream $fs3 -DelayMs 35
    try {
        Set-PqWorkerPass -Slot 1 -Run 'R1' -Pass 'R1.1' -StatusBefore 'Approved' -Model 'gemini-4-neon-high'
        $st3 = Read-PqState $wf1
        Assert-Equal "$($st3.run)/$($st3.pass)/$($st3.model)" 'R1/R1.1/gemini-4-neon-high' 'slice A: Set-PqWorkerPass retries past transient FileShare.Read reader'
    }
    finally { Close-DelayedRelease $t3; try { $fs3.Dispose() } catch { } }

    # Reader held past retry budget -> fails naming the file and cleans up tmp.
    $savedDelays = $script:PqMoveRetryDelaysMs
    $script:PqMoveRetryDelaysMs = @(15, 15, 15)
    $fsHold = [IO.FileStream]::new($wf1, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $threwMsg = ''
    try {
        Set-PqWorkerState -Slot 1 -Repo 'demo' -Ticket 'DEMO-0004'
    }
    catch { $threwMsg = $_.Exception.Message }
    finally {
        $fsHold.Dispose()
        $script:PqMoveRetryDelaysMs = $savedDelays
    }
    Assert-True ($threwMsg -match 'worker-1\.json' -and -not [IO.File]::Exists("$wf1.$PID.tmp")) "slice A: held reader past budget throws naming file and cleans tmp (got: $threwMsg)"

    # ---- 3. Dead slot files & pq status summary (Slice B part 2) ----
    $liveStarted = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
    $nowIso = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $recentIso = [DateTimeOffset]::UtcNow.AddMinutes(-5).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $staleIso = [DateTimeOffset]::UtcNow.AddHours(-48).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $ancientIso = [DateTimeOffset]::UtcNow.AddHours(-200).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')

    [IO.File]::WriteAllText((Join-Path $portfolio 'run\worker-1.json'), (@{ pid = $PID; startedAt = $liveStarted; repository = $null; ticket = $null; since = $nowIso; seen = $nowIso } | ConvertTo-Json -Compress), $utf8)
    [IO.File]::WriteAllText((Join-Path $portfolio 'run\worker-2.json'), (@{ pid = 999991; startedAt = $recentIso; repository = $null; ticket = $null; since = $recentIso; seen = $recentIso } | ConvertTo-Json -Compress), $utf8)
    [IO.File]::WriteAllText((Join-Path $portfolio 'run\worker-3.json'), (@{ pid = 999992; startedAt = $staleIso; repository = $null; ticket = $null; since = $staleIso; seen = $staleIso } | ConvertTo-Json -Compress), $utf8)
    [IO.File]::WriteAllText((Join-Path $portfolio 'run\worker-4.json'), (@{ pid = 999993; startedAt = $ancientIso; repository = $null; ticket = $null; since = $ancientIso; seen = $ancientIso } | ConvertTo-Json -Compress), $utf8)

    $regStale = [pscustomobject]@{ maxWorkers = 3; repos = @() }
    $removedSlots = @(Invoke-PqStateLock { Remove-PqStaleWorkerFiles -Registry $regStale -StaleHours 24 })
    Assert-True ([IO.File]::Exists((Join-Path $portfolio 'run\worker-1.json'))) 'slice B: live worker file is never touched by stale cleanup'
    Assert-True ([IO.File]::Exists((Join-Path $portfolio 'run\worker-2.json'))) 'slice B: recent dead worker within maxWorkers is kept for normal slot reclaim'
    Assert-True (-not [IO.File]::Exists((Join-Path $portfolio 'run\worker-3.json')) -and -not [IO.File]::Exists((Join-Path $portfolio 'run\worker-4.json'))) 'slice B: stale (>24h) and above-maxWorkers dead worker files are removed'
    Assert-Equal ((@($removedSlots | Sort-Object) -join ',')) '3,4' 'slice B: Remove-PqStaleWorkerFiles reports removed slot numbers'

    # Test pq status formatting directly (Invoke-PqStatus extracted from pq.ps1 via AST) with 1 live idle worker + 2 dead workers.
    [IO.File]::WriteAllText((Join-Path $portfolio 'run\worker-4.json'), (@{ pid = 999994; startedAt = $ancientIso; repository = $null; ticket = $null; since = $ancientIso; seen = $ancientIso } | ConvertTo-Json -Compress), $utf8)
    [IO.File]::WriteAllText((Join-Path $portfolio 'run\worker-5.json'), (@{ pid = 999995; startedAt = $staleIso; repository = $null; ticket = $null; since = $staleIso; seen = $staleIso } | ConvertTo-Json -Compress), $utf8)
    $pqTokens = $null; $pqErrors = $null
    $pqAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $harness 'portfolio/pq.ps1'), [ref]$pqTokens, [ref]$pqErrors)
    Assert-Equal $pqErrors.Count 0 'pq.ps1 parses with zero syntax errors'
    $statusFn = $pqAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Invoke-PqStatus' }, $true)
    . (Join-Path $harness 'portfolio/lib/status-cache.ps1')
    . ([scriptblock]::Create($statusFn.Extent.Text))
    $Json = $false
    $Next = $false
    function Read-PqRegistryIfAny { return $null }
    function Read-PqCliEvents { param([switch]$Today, [string]$EventName) return @() }
    function Get-PqDeviceLeases { return @{ leases = @() } }
    function Resolve-InboxSpoolRoot { param($x) return '' }
    function Get-InboxSpoolAge { param($Root) return $null }
    function Get-InboxDrainSummary { param($Root, $Spool = $null) return $null }
    function Get-PqLastDeliveries { return @() }
    function Format-InboxSpoolStatusLines { param($Spool) return @() }
    $statusOut = @(Invoke-PqStatus | Where-Object { $_ -is [string] })
    $liveLines = @($statusOut | Where-Object { $_ -match '^\s+slot 1\b' })
    $deadLines = @($statusOut | Where-Object { $_ -match '^\s+dead slots:' })
    $separateDead = @($statusOut | Where-Object { $_ -match '^\s+slot [245]\b' })
    Assert-True ($liveLines.Count -eq 1 -and $liveLines[0] -match 'last seen [01] min ago') "slice B: pq status prints idle live worker with last seen 0/1 min ago ($($liveLines -join ' | '))"
    Assert-True ($deadLines.Count -eq 1 -and $deadLines[0] -match 'slot 2' -and $deadLines[0] -match 'slot 4' -and $deadLines[0] -match 'slot 5' -and $separateDead.Count -eq 0) "slice B: pq status folds all dead workers onto one dead slots line ($($deadLines -join ' | '))"

    # Clean worker files before loop tests.
    foreach ($f in [IO.Directory]::GetFiles((Join-Path $portfolio 'run'), 'worker-*.json')) { [IO.File]::Delete($f) }

    # ---- Shared minimal demo repository + registry for loop tests (Slices B, E, F) ----
    [IO.File]::WriteAllText((Join-Path $demoRepo '.sza-profile.json'), '{"version":"1"}', $utf8)
    [IO.File]::WriteAllText((Join-Path $demoRepo 'PLAN\DEMO-0001_test.md'), "# DEMO-0001_test`n`n**Status:** Approved`n**Complexity:** 5 - medium`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $demoRepo 'PLAN\spec-catalog.jsonl'), '{"id":"DEMO-0001","name":"test","status":"Approved","priority":50,"file":"PLAN/DEMO-0001_test.md","created":"2026-12-11","updated":"2026-12-11 10:00"}' + "`n", $utf8)
    $regObj = [ordered]@{
        schemaVersion = 1
        maxWorkers = 2
        pollSeconds = 1
        fill = 'depth'
        permissionMode = 'bypassPermissions'
        agentOrder = @('gemini')
        agents = [ordered]@{
            gemini = [ordered]@{
                command = 'agy'
                maxParallel = 1
                routes = @([ordered]@{ min = 0; max = 9; model = 'gemini-4-neon-high' })
            }
        }
        repos = @(
            [ordered]@{
                key = 'demo'
                path = $demoRepo
                enabled = $true
                concurrent = $false
                maxWorkers = 1
                permissionMode = 'bypassPermissions'
            }
        )
    }
    [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'), ($regObj | ConvertTo-Json -Depth 10), $utf8)
    [IO.File]::WriteAllText((Join-Path $portfolio 'PORTFOLIO_QUEUE.md'), "# Queue`n`n## 1`n- demo:DEMO-0001`n", $utf8)

    # ---- 2. Idle seen refresh in Start-PqLoop wait loop (Slice B part 1) ----
    $script:idleSeenObserved = [Collections.Generic.List[string]]::new()
    $script:idleBackdated = $false
    $realUpdateSeen = (Get-Item Function:Update-PqWorkerSeen).ScriptBlock
    function Read-PqRegistry { return @{ ok = $true; hash = 'h1'; registry = (ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $portfolio 'repos.json'))) -DateKind String) } }
    function Get-PqQueuePath($Registry) { return (Join-Path $portfolio 'PORTFOLIO_QUEUE.md') }
    function Get-PqCodeMaxWriteTime { return [datetime]::MinValue }
    function Sync-PqRegisteredQueues { param($Path, $Registry, $Key, [switch]$Log) return $null }
    function Invoke-PqDiscovery { param($Registry, $Seen, $HarnessRoot, $Log, $Run, $Worker) return $null }
    function Invoke-PqLedgerWatch { param($Registry, $Log, $Run, $Worker, $Repos, $LivePasses, $PathsCache) return $null }
    function Get-PqTranscriptOccupiedRepos { param($Registry, $HarnessRoot) return @{} }
    function Write-PqOwnerAction { param($Verb) return $null }
    function Get-PqNextRank {
        param($Registry, $HarnessRoot, $Exclude, $Occupied, $Slots, $StopAfter, $NamedTicket, $OnlyRepo, [switch]$FirstHead, [switch]$CheckXrepo, $HeadFilter, $HeadLift, $PickerCache, $RankSnapshots)
        return @{ candidates = @(); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); ms = 1 }
    }
    function Update-PqWorkerSeen([int]$Slot) {
        $wf = Join-Path $portfolio "run\worker-$Slot.json"
        if (-not $script:idleBackdated -and [IO.File]::Exists($wf)) {
            $st = Read-PqState $wf
            $st.seen = [DateTimeOffset]::UtcNow.AddMinutes(-76).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
            [IO.File]::WriteAllText($wf, ($st | ConvertTo-Json -Compress), $utf8)
            $script:idleBackdated = $true
        }
        $before = (Read-PqState $wf).seen
        & $realUpdateSeen $Slot
        $after = (Read-PqState $wf).seen
        if ($after -cne $before) {
            $script:idleSeenObserved.Add($after)
            [IO.File]::WriteAllText((Join-Path $portfolio 'STOP'), '{"level":"pass","by":"test"}', $utf8)
        }
    }
    $regLoaded = (Read-PqRegistry).registry
    $savedWaitMs = $script:PqWaitPollMsOverride
    $script:PqWaitPollMsOverride = 100
    try {
        $null = Start-PqLoop -Registry $regLoaded -PollSeconds 1 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
    }
    finally {
        $script:PqWaitPollMsOverride = $savedWaitMs
        Remove-Item -LiteralPath (Join-Path $portfolio 'STOP') -Force -ErrorAction SilentlyContinue
    }
    Assert-True ($script:idleSeenObserved.Count -ge 1) "slice B: Start-PqLoop wait loop refreshes worker seen during idle poll (refreshes=$($script:idleSeenObserved.Count))"
    # Restore real Update-PqWorkerSeen
    Set-Item Function:Update-PqWorkerSeen -Value $realUpdateSeen

    # ---- 4. Launch failure (Slice E) ----
    # Direct Invoke-PqPassChild start failure
    $badChild = Invoke-PqPassChild -Script (Join-Path $harness 'batch/run-spec-queue.ps1') -RepoPath (Join-Path $scratch 'does-not-exist-dir') -TicketId 'DEMO-0001' -PermissionMode 'bypassPermissions'
    Assert-True ($badChild.failed -eq $true -and $badChild.code -eq 2 -and -not [string]::IsNullOrWhiteSpace([string]$badChild.error)) "slice E: Invoke-PqPassChild captures exception text on start failure ($($badChild.error))"

    # Default retry schedule check (30 s, 120 s -> drop on 3rd)
    Assert-Equal ($script:PqLaunchFailBackoffSeconds -join ',') '30,120' 'slice E: default launch-failed backoff schedule is 30,120'
    $r1 = Get-PqLaunchFailRetry -AttemptIndex 1
    $r2 = Get-PqLaunchFailRetry -AttemptIndex 2
    $r3 = Get-PqLaunchFailRetry -AttemptIndex 3
    Assert-Equal "$($r1.retry)/$($r1.backoffSeconds)|$($r2.retry)/$($r2.backoffSeconds)|$($r3.retry)" 'True/30|True/120|False' 'slice E: Get-PqLaunchFailRetry retries twice (30s, 120s) then drops'

    # End-to-end Start-PqLoop with throwing runner start -> 3 attempts, pass.end error cut to 300, runs.jsonl model/cx populated, ticket.dropped on 3rd.
    $logDir = Join-Path $portfolio 'log'
    foreach ($lf in [IO.Directory]::GetFiles($logDir, '*.jsonl')) { [IO.File]::Delete($lf) }
    $runsFile = Join-Path $portfolio 'runs.jsonl'
    if ([IO.File]::Exists($runsFile)) { [IO.File]::Delete($runsFile) }

    $script:launchCalls = 0
    $longErr = 'Win32StartFailure: ' + ('X' * 360)
    $savedBackoff = $script:PqLaunchFailBackoffSeconds
    $script:PqLaunchFailBackoffSeconds = @(0, 0)
    function Get-PqNextRank {
        param($Registry, $HarnessRoot, $Exclude, $Occupied, $Slots, $StopAfter, $NamedTicket, $OnlyRepo, [switch]$FirstHead, [switch]$CheckXrepo, $HeadFilter, $HeadLift, $PickerCache, $RankSnapshots)
        if (@($Exclude) -ccontains 'demo:DEMO-0001') {
            return @{ candidates = @(); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); ms = 1 }
        }
        $cand = [pscustomobject]@{ repo = 'demo'; id = 'DEMO-0001'; status = 'Approved'; title = 'Test ticket'; priority = 50; source = 'queueFile'; score = 100 }
        return @{ candidates = @($cand); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @($cand); thrashHeld = @(); headRefused = @(); lifts = @(); ms = 1 }
    }
    function Get-PqXrepoBlock { param($Registry, $RepoKey, $TicketId, $Snapshots) return $null }
    function Get-PqRepoOccupancy { param($Repo, $Registry, $HarnessRoot, [switch]$SkipTranscript, $TicketId) return @{ occupied = $false } }
    function Get-PqTicketRecord { param($RepoPath, $Id, $HarnessRoot) return [pscustomobject]@{ id = $Id; name = 'test'; title = 'Test ticket'; status = 'Approved'; updated = '2026-12-11 10:00'; file = 'PLAN/DEMO-0001_test.md' } }
    function Get-PqTicketLevelInfo { param($RepoPath, $TicketId) return [pscustomobject]@{ level = 'medium'; score = 5; declared = $true; numeric = $true; parallel = $false; file = (Join-Path $demoRepo 'PLAN\DEMO-0001_test.md') } }
    function Select-PqAgent {
        param($Registry, $RepoPath, $Level, $Skip, $Score)
        $routeObj = [pscustomobject]@{ ok = $true; min = 0; max = 9; model = 'gemini-4-neon-high'; effort = '' }
        return @{
            agent = 'gemini'
            template = '/spec-all {id}'
            score = 5
            fallbacks = @()
            route = $routeObj
            record = [pscustomobject]@{
                name = 'gemini'
                command = 'agy'
                argsTemplate = @('--print', '{prompt}')
                maxParallel = 1
                promptForm = 'file'
                routes = @($routeObj)
            }
        }
    }
    function Get-PqPrimaryResetWait { param($Registry, $TicketStatus, $PickedAgent) return $null }
    function Get-PqTicketVerify { param($RepoPath, $TicketId) return 'edit' }
    function Get-PqTicketIds { param($RepoPath) return @('DEMO-0001') }
    function Get-PqRobotLook { param($Repos, $Days, $Cap) return @{ rows = @{} } }
    function Get-PqDropMark { param($RepoPath, $TicketId, $Snapshot) return @{ status = 'Approved'; updated = '2026-12-11 10:00'; specMtime = '2026-12-11T10:00:00.0000000Z'; specFile = (Join-Path $demoRepo 'PLAN\DEMO-0001_test.md') } }
    function Request-PqResources { param($Registry, $RepoKey, $TicketId, $Verify, $PassId) return @{ ok = $true; held = @(); stale = @(); why = ''; resource = ''; heldCount = 0; cap = 1 } }
    function Invoke-PqPassChild {
        param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $Agent)
        $script:launchCalls++
        return @{ code = 2; pid = $null; killed = $false; halted = $false; failed = $true; error = $longErr }
    }
    try {
        $null = Start-PqLoop -Registry $regLoaded -Drain -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
    }
    finally {
        $script:PqLaunchFailBackoffSeconds = $savedBackoff
    }
    Assert-Equal $script:launchCalls 3 'slice E: launch-failed retries 2 times (3 total offers) before dropping'
    $runRows = @([IO.File]::ReadAllLines($runsFile) | Where-Object { $_.Trim() } | ForEach-Object { ConvertFrom-Json $_ -DateKind String })
    Assert-Equal $runRows.Count 3 'slice E: runs.jsonl records all 3 launch-failed attempts'
    Assert-True ($runRows[0].model -ceq 'gemini-4-neon-high' -and $runRows[0].complexity -ceq 'medium' -and $runRows[0].outcome -ceq 'launch-failed') "slice E: runs.jsonl populates model and complexity from pick (got $($runRows[0].model)/$($runRows[0].complexity))"
    $evFiles = @([IO.Directory]::GetFiles($logDir, 'events-*.jsonl'))
    $allEvs = @(foreach ($ef in $evFiles) { foreach ($ln in [IO.File]::ReadAllLines($ef)) { if ($ln.Trim()) { ConvertFrom-Json $ln -DateKind String } } })
    $passEnds = @($allEvs | Where-Object { $_.ev -ceq 'pass.end' })
    $drops = @($allEvs | Where-Object { $_.ev -ceq 'ticket.dropped' })
    Assert-Equal $passEnds.Count 3 'slice E: 3 pass.end events written'
    Assert-True ($passEnds[0].d.outcome -ceq 'launchFailed' -and $passEnds[0].d.error.StartsWith('Win32StartFailure:') -and $passEnds[0].d.error.Length -eq 300) "slice E: pass.end carries error cut to 300 chars (len=$($passEnds[0].d.error.Length))"
    Assert-Equal $drops.Count 1 'slice E: ticket.dropped fires once after retries exhaust'

    # ---- 5. Resource wait deduplication (Slice F) ----
    $rwState = @{}
    Assert-True (Test-PqResourceWaitEventDue -State $rwState -TicketKey 'demo:DEMO-0001' -Why 'resource' -Resource 'emulator' -Verify 'emulator' -Held 1 -Cap 1) 'slice F: first resource wait emits'
    Assert-True (-not (Test-PqResourceWaitEventDue -State $rwState -TicketKey 'demo:DEMO-0001' -Why 'resource' -Resource 'emulator' -Verify 'emulator' -Held 1 -Cap 1)) 'slice F: unchanged held/cap suppresses repeat'
    Assert-True (Test-PqResourceWaitEventDue -State $rwState -TicketKey 'demo:DEMO-0001' -Why 'resource' -Resource 'emulator' -Verify 'emulator' -Held 2 -Cap 1) 'slice F: changed held emits again'
    Assert-True (-not (Test-PqResourceWaitEventDue -State $rwState -TicketKey 'demo:DEMO-0001' -Why 'resource' -Resource 'emulator' -Verify 'emulator' -Held 2 -Cap 1)) 'slice F: repeated new held suppresses'
    Assert-True (Test-PqResourceWaitEventDue -State $rwState -TicketKey 'demo:DEMO-0001' -Why 'resource' -Resource 'emulator' -Verify 'emulator' -Held 2 -Cap 2) 'slice F: changed cap emits again'
    $rwState.Remove('demo:DEMO-0001')
    Assert-True (Test-PqResourceWaitEventDue -State $rwState -TicketKey 'demo:DEMO-0001' -Why 'resource' -Resource 'emulator' -Verify 'emulator' -Held 1 -Cap 1) 'slice F: new episode after release emits again'

    $skips = @(
        @{ repo = 'demo'; id = 'DEMO-0001'; why = 'domainConflict'; resource = 'DEMO-0009'; held = 0; cap = 0; news = $true }
        @{ repo = 'demo'; id = 'DEMO-0002'; why = 'domainConflict'; resource = 'DEMO-0009'; held = 0; cap = 0; news = $false }
        @{ repo = 'demo'; id = 'DEMO-0003'; why = 'resource'; resource = 'emulator'; held = 1; cap = 1; news = $true }
        @{ repo = 'other'; id = 'OTH-0001'; why = 'resource'; resource = 'build'; held = 1; cap = 1; news = $false }
    )
    Assert-Equal (@(Get-PqWaitSkipLines -Refused $skips) -join "`n") ("2 tickets of demo wait for the code DEMO-0009 works on - skipped`n" + 'ticket demo:DEMO-0003 waits for the emulator resource (1 of 1 held) - the next ticket is taken') 'slice F: one line per cause, a cause with no news stays silent'
    Assert-Equal @(Get-PqWaitSkipLines).Count 0 'slice F: nothing refused says nothing'

    # End-to-end Start-PqLoop over 5 resource-blocked re-ranks (3 at 1/1, 2 at 2/1) -> only 2 resource.wait & 2 dispatch.skip.
    foreach ($lf in [IO.Directory]::GetFiles($logDir, '*.jsonl')) { [IO.File]::Delete($lf) }
    $script:resCalls = 0
    $savedRecheck = $script:PqResourceWaitRecheckSeconds
    $script:PqResourceWaitRecheckSeconds = 0
    function Get-PqTicketVerify { param($RepoPath, $TicketId) return 'emulator' }
    function Request-PqResources {
        param($Registry, $RepoKey, $TicketId, $Verify, $PassId)
        $script:resCalls++
        if ($script:resCalls -ge 5) {
            [IO.File]::WriteAllText((Join-Path $portfolio 'STOP'), '{"level":"pass","by":"test"}', $utf8)
        }
        $heldN = if ($script:resCalls -le 3) { 1 } else { 2 }
        return @{ ok = $false; held = @(); stale = @(); why = 'resource'; resource = 'emulator'; heldCount = $heldN; cap = 1 }
    }
    try {
        $null = Start-PqLoop -Registry $regLoaded -PollSeconds 1 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
    }
    finally {
        $script:PqResourceWaitRecheckSeconds = $savedRecheck
        Remove-Item -LiteralPath (Join-Path $portfolio 'STOP') -Force -ErrorAction SilentlyContinue
    }
    $evFiles2 = @([IO.Directory]::GetFiles($logDir, 'events-*.jsonl'))
    $allEvs2 = @(foreach ($ef in $evFiles2) { foreach ($ln in [IO.File]::ReadAllLines($ef)) { if ($ln.Trim()) { ConvertFrom-Json $ln -DateKind String } } })
    $resWaits = @($allEvs2 | Where-Object { $_.ev -ceq 'resource.wait' })
    $resSkips = @($allEvs2 | Where-Object { $_.ev -ceq 'dispatch.skip' -and $_.d.why -ceq 'resource' })
    Assert-Equal $script:resCalls 5 'slice F: loop executed 5 resource-blocked re-ranks'
    Assert-Equal "$($resWaits.Count)/$($resSkips.Count)" '2/2' 'slice F: emitted 2 resource.wait and 2 dispatch.skip across 5 re-ranks (1 at start, 1 on held change)'
}
finally {
    try { $script:delayRunspace.Close(); $script:delayRunspace.Dispose() } catch { }
    $env:SZA_PORTFOLIO_ROOT = $priorRoot
    $env:SZA_PROJECT_ROOT = $priorProject
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failed -gt 0) { Write-Output "pq-worker-reliability: FAIL ($($script:failed) failed, $($script:passed) passed)"; exit 1 }
Write-Output "pq-worker-reliability: PASS ($($script:passed) assertions)"
exit 0
