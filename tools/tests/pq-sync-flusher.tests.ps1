#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-1191: unit tests for singleton debounced sync-flusher, Invoke-PqDirtyFlush, and loop.ps1 drain hooks.
.DESCRIPTION
  Cases:
    1. Empty-dir < 1 ms fast path (missing and empty) and Get-SzaFlusherMutexName SHA-256 shape
    2. Coalesced multi-repo flush (1 Sync-PqRegisteredQueues -Fast, 1 Invoke-PqDependencyArrange) and no-arrange path
    3. Debounce window (quiet extension, -NoWait debouncing/due) and MaxWait cap forcing flush
    4. CAS-delete race protection preserving newer concurrent dirty write via -BeforeCasDelete
    5. Bounded 5-round blockLinks cascade under SZA_PQ_IN_FLUSH=1 (2-round settle and 6-round cap hit)
    6. Start-SzaSyncFlusherIfNeeded guards (in-flush, pre-0.88 worker, dead PID, 0.88 worker, held mutex) + live detached spawn
    7. loop.ps1 dirty drain hooks (static checks + live Invoke-PqLoopDirtyDrain and Get-PqNextRank immediate flush)
  Uses an isolated scratch directory under the system temp folder and restores environment variables.
  Exit 0 when every case passes, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$Harness = Join-Path $SourceRoot 'tools\harness'
$PqLib = Join-Path $Harness 'portfolio\lib'
$FlusherScript = Join-Path $Harness 'portfolio\sync-flusher.ps1'
$SyncDirtyLib = Join-Path $Harness 'spec_catalog\_sync-dirty.ps1'
$LoopLib = Join-Path $PqLib 'loop.ps1'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    $csw = [Diagnostics.Stopwatch]::StartNew()
    try { & $Body; $script:passed++; $csw.Stop(); Write-Host "PASS ($($csw.ElapsedMilliseconds) ms)" -ForegroundColor Green }
    catch { $script:failed++; $csw.Stop(); Write-Host "FAIL ($($csw.ElapsedMilliseconds) ms)" -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir -and -not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
function Set-SpoolTimestamps([string] $Path, [datetimeoffset] $FirstUtc, [datetimeoffset] $UpdatedUtc) {
    $obj = [IO.File]::ReadAllText($Path) | ConvertFrom-Json -DateKind String
    $obj.firstAtUtc = $FirstUtc.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
    $obj.updatedAtUtc = $UpdatedUtc.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
    Write-Utf8 $Path ($obj | ConvertTo-Json -Compress -Depth 6)
}
function Clear-SpoolDir([string] $DirtyDir) {
    if ([IO.Directory]::Exists($DirtyDir)) {
        foreach ($f in [IO.Directory]::GetFiles($DirtyDir)) {
            [IO.File]::Delete($f)
        }
    }
}
function Write-RepoFixture([string] $RepoDir, [string] $Key, [object[]] $Tickets) {
    Write-Utf8 (Join-Path $RepoDir '.sza-profile.json') (@{
        version     = '1'
        projectName = $Key
        envPrefix   = 'SZA'
        paths       = @{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/DONE' }
        grammar     = @{ specFilePattern = '^PLAN/(DONE/)?S\d{4}_(?!spec_)'; ticketIdPattern = '^S\d{4}$' }
        probes      = @{ enabled = $false; sourceRoots = @() }
    } | ConvertTo-Json -Depth 5)
    $lines = [Collections.Generic.List[string]]::new()
    foreach ($t in $Tickets) {
        $rel = "PLAN/$($t.id)_$($t.name).md"
        $body = "# $($t.id)_$($t.name)`n`n**Status:** $($t.status)`n**Created:** 2026-12-26`n**Complexity:** 20 - test`n`n## 0. Owner request (verbatim)`n`ntest`n"
        if ($t.ContainsKey('blocker') -and $t.blocker) {
            $body += "`n## 10. Blockers`n`nBlocker: $($t.blocker)`n"
        }
        Write-Utf8 (Join-Path $RepoDir ($rel -replace '/', '\')) $body
        $row = [ordered]@{
            id = $t.id; name = $t.name; status = $t.status; priority = 50
            file = $rel; created = '2026-12-26'; updated = '2026-12-26 10:00'
        }
        if ($t.ContainsKey('statusNote') -and $t.statusNote) { $row.statusNote = $t.statusNote }
        $lines.Add(($row | ConvertTo-Json -Compress))
    }
    Write-Utf8 (Join-Path $RepoDir 'PLAN\spec-catalog.jsonl') (($lines -join "`n") + "`n")
    Write-Utf8 (Join-Path $RepoDir 'PLAN\spec-catalog-archive.jsonl') ''
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-sync-flusher-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($scratch)

$savedEnv = @{}
$envKeys = @(
    'SZA_PROJECT_ROOT', 'SZA_PORTFOLIO_ROOT', 'SZA_HARNESS_ROOT',
    'SZA_SYNC_MODE', 'SZA_PQ_IN_FLUSH', 'SZA_BLOCK_LINKS', 'SZA_CMD_TIMINGS_PATH'
)
foreach ($ek in $envKeys) { $savedEnv[$ek] = [Environment]::GetEnvironmentVariable($ek) }

try {
    $pqRoot = Join-Path $scratch 'portfolio'
    $runDir = Join-Path $pqRoot 'run'
    $dirtyDir = Join-Path $runDir 'dirty'
    $repoA = Join-Path $scratch 'proj-a'
    $repoB = Join-Path $scratch 'proj-b'
    foreach ($d in @($pqRoot, $runDir, (Join-Path $pqRoot 'log'), $repoA, $repoB)) {
        [void][IO.Directory]::CreateDirectory($d)
    }

    $regObj = [ordered]@{
        schemaVersion = '1.0'
        queueOrder    = 'list'
        maxWorkers    = 2
        repos         = @(
            [ordered]@{ key = 'proj-a'; path = $repoA; enabled = $true; rank = 10; maxWorkers = 1; permissionMode = 'bypassPermissions' }
            [ordered]@{ key = 'proj-b'; path = $repoB; enabled = $true; rank = 20; maxWorkers = 1; permissionMode = 'bypassPermissions' }
        )
    }
    $regPath = Join-Path $pqRoot 'repos.json'
    Write-Utf8 $regPath ($regObj | ConvertTo-Json -Depth 5)
    $qp = Join-Path $pqRoot 'PORTFOLIO_QUEUE.md'
    $baseQueue = "1`r`nproj-a:S0001_alpha  26-12-26 10:00  Draft`r`nproj-b:S0001_beta  26-12-26 10:00  Draft`r`n"
    Write-Utf8 $qp $baseQueue

    Write-RepoFixture -RepoDir $repoA -Key 'proj-a' -Tickets @(
        @{ id = 'S0001'; name = 'alpha'; status = 'Draft' }
        @{ id = 'S0002'; name = 'alpha-new'; status = 'Approved' }
    )
    Write-RepoFixture -RepoDir $repoB -Key 'proj-b' -Tickets @(
        @{ id = 'S0001'; name = 'beta'; status = 'In Progress' }
    )

    [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $pqRoot)
    [Environment]::SetEnvironmentVariable('SZA_PROJECT_ROOT', $repoA)
    [Environment]::SetEnvironmentVariable('SZA_HARNESS_ROOT', $Harness)
    [Environment]::SetEnvironmentVariable('SZA_SYNC_MODE', $null)
    [Environment]::SetEnvironmentVariable('SZA_PQ_IN_FLUSH', $null)
    [Environment]::SetEnvironmentVariable('SZA_BLOCK_LINKS', $null)
    [Environment]::SetEnvironmentVariable('SZA_CMD_TIMINGS_PATH', (Join-Path $pqRoot 'cmd-timings.jsonl'))

    foreach ($f in @('paths', 'events', 'registry', 'queue-file', 'picker', 'rank', 'ledger-watch', 'xrepo', 'queue-order', 'loop')) {
        . (Join-Path $PqLib "$f.ps1")
    }
    . $SyncDirtyLib
    $reg = (Read-PqRegistry -Path $regPath).registry

    # The live detached spawn runs on its own portfolio root while the other cases execute; case 6 checks it.
    $livePq = Join-Path $scratch 'portfolio-live'
    $liveDirty = Join-Path $livePq 'run\dirty'
    [void][IO.Directory]::CreateDirectory($liveDirty)
    [void][IO.Directory]::CreateDirectory((Join-Path $livePq 'log'))
    Write-Utf8 (Join-Path $livePq 'repos.json') ($regObj | ConvertTo-Json -Depth 5)
    $liveQp = Join-Path $livePq 'PORTFOLIO_QUEUE.md'
    Write-Utf8 $liveQp "1`r`nproj-a:S0001_alpha  26-12-26 10:00  Draft`r`nproj-a:S0002_alpha-new  26-12-26 10:00  Approved`r`nproj-b:S0001_beta  26-12-26 10:00  Draft`r`n"
    $liveMarker = Join-Path $liveDirty 'proj-b.json'
    $null = Write-SzaDirtySpoolEntry -Path $liveMarker -Repo 'proj-b' -RepoRoot $repoB -NeedsPortfolio $true -NeedsArrange $false
    $past = [DateTimeOffset]::UtcNow.AddSeconds(-2)
    Set-SpoolTimestamps -Path $liveMarker -FirstUtc $past -UpdatedUtc $past
    $liveSpawn = Start-SzaSyncFlusherIfNeeded -PortfolioRoot $livePq -HarnessRoot $Harness -DebounceMs 100 -MaxWaitMs 500

    Run-Case 'empty-dir < 1 ms fast path and Get-SzaFlusherMutexName shape' {
        $mName = Get-SzaFlusherMutexName -PortfolioRoot $pqRoot
        Assert-That ($mName -match '^sza-pq-flusher-[0-9a-f]{64}$') "mutex name shape: $mName"
        Assert-Equal (Get-SzaFlusherMutexName -PortfolioRoot ($pqRoot + '\')) $mName 'trailing slash normalized'

        $missingPq = Join-Path $scratch 'empty-pq'
        [void][IO.Directory]::CreateDirectory($missingPq)
        $rMissing = Invoke-PqDirtyFlush -PortfolioRoot $missingPq -Immediate
        Assert-That ($rMissing.ok -and $rMissing.skipped -and $rMissing.reason -ceq 'empty') 'missing dirtyDir returns empty'

        $emptyDirty = Join-Path $missingPq 'run\dirty'
        [void][IO.Directory]::CreateDirectory($emptyDirty)
        $null = Invoke-PqDirtyFlush -PortfolioRoot $missingPq -Immediate
        # Best of 50: machine load only adds time to a sample, so the minimum is the path's own cost.
        $bestMs = [double]::MaxValue
        $sw = [Diagnostics.Stopwatch]::new()
        for ($i = 0; $i -lt 50; $i++) {
            $sw.Restart()
            $res = Invoke-PqDirtyFlush -PortfolioRoot $missingPq -Immediate
            $sw.Stop()
            if (-not $res.skipped -or $res.reason -cne 'empty') { throw 'expected empty skip' }
            $bestMs = [Math]::Min($bestMs, $sw.Elapsed.TotalMilliseconds)
        }
        Assert-That ($bestMs -lt 1.0) ("empty-dir fast path best {0:N3} ms >= 1.0 ms" -f $bestMs)
    }

    Run-Case 'coalesced multi-repo flush runs 1 sync and 1 arrange, skips arrange when unnecessary' {
        Clear-SpoolDir $dirtyDir
        Write-Utf8 $qp $baseQueue
        $null = Write-SzaDirtySpoolEntry -Path (Join-Path $dirtyDir 'proj-a.json') -Repo 'proj-a' -RepoRoot $repoA -NeedsPortfolio $true -NeedsArrange $true
        $null = Write-SzaDirtySpoolEntry -Path (Join-Path $dirtyDir 'proj-b.json') -Repo 'proj-b' -RepoRoot $repoB -NeedsPortfolio $true -NeedsArrange $false

        $res = Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Path $qp -Registry $reg -HarnessRoot $Harness -Immediate
        Assert-That $res.ok "flush ok: $($res.error) $($res.message)"
        Assert-Equal $res.syncCount 1 'single Sync-PqRegisteredQueues pass'
        Assert-Equal $res.arrangeCount 1 'single Invoke-PqDependencyArrange pass'
        Assert-That ([bool]$res.arranged) 'arranged flag true'
        Assert-Equal $res.casDeleted 2 'both dirty markers CAS-deleted'
        Assert-Equal $res.casRetained 0 'no marker retained'
        Assert-Equal ([IO.Directory]::GetFiles($dirtyDir, '*.json')).Length 0 'dirty dir empty'

        $qText = [IO.File]::ReadAllText($qp)
        Assert-That ($qText -match 'proj-a:S0002_alpha-new') 'proj-a new ticket projected'
        Assert-That ($qText -match 'proj-b:S0001_beta\s+26-12-26 10:00\s+In Progress') 'proj-b status updated'

        # Second write with no added/parked rows and needsArrange=false must NOT run arrange.
        $null = Write-SzaDirtySpoolEntry -Path (Join-Path $dirtyDir 'proj-b.json') -Repo 'proj-b' -RepoRoot $repoB -NeedsPortfolio $true -NeedsArrange $false
        $res2 = Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Path $qp -Registry $reg -HarnessRoot $Harness -Immediate
        Assert-That $res2.ok 'second flush ok'
        Assert-Equal $res2.syncCount 1 'second flush syncCount=1'
        Assert-Equal $res2.arrangeCount 0 'no arrange when needsArrange=false and added/parked=0'
        Assert-That (-not [bool]$res2.arranged) 'arranged=false'
        Assert-Equal $res2.casDeleted 1 'marker deleted'
    }

    Run-Case 'debounce quiet window (-NoWait) and MaxWait cap force flush' {
        Clear-SpoolDir $dirtyDir
        $spA = Join-Path $dirtyDir 'proj-a.json'
        $now = [DateTimeOffset]::UtcNow
        $null = Write-SzaDirtySpoolEntry -Path $spA -Repo 'proj-a' -RepoRoot $repoA -NeedsPortfolio $true
        Set-SpoolTimestamps -Path $spA -FirstUtc $now -UpdatedUtc $now

        $deb = Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Path $qp -Registry $reg -HarnessRoot $Harness -DebounceMs 2500 -MaxWaitMs 10000 -NoWait
        Assert-That ($deb.ok -and $deb.skipped -and $deb.reason -ceq 'debouncing') 'fresh marker debounces'
        Assert-That ($deb.remainingMs -gt 0) 'remainingMs > 0'
        Assert-That ([IO.File]::Exists($spA)) 'marker kept while debouncing'

        # Quiet window elapsed -> flush fires.
        Set-SpoolTimestamps -Path $spA -FirstUtc ($now.AddMilliseconds(-3000)) -UpdatedUtc ($now.AddMilliseconds(-2700))
        $dueQuiet = Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Path $qp -Registry $reg -HarnessRoot $Harness -DebounceMs 2500 -MaxWaitMs 10000 -NoWait
        Assert-That ($dueQuiet.ok -and $dueQuiet.flushed -and $dueQuiet.casDeleted -eq 1) 'quiet window elapsed flushes'

        # Recent updatedAtUtc extends quiet window, BUT oldest firstAtUtc >= MaxWaitMs forces flush.
        $null = Write-SzaDirtySpoolEntry -Path $spA -Repo 'proj-a' -RepoRoot $repoA -NeedsPortfolio $true
        Set-SpoolTimestamps -Path $spA -FirstUtc ($now.AddMilliseconds(-10500)) -UpdatedUtc $now
        $dueCap = Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Path $qp -Registry $reg -HarnessRoot $Harness -DebounceMs 2500 -MaxWaitMs 10000 -NoWait
        Assert-That ($dueCap.ok -and $dueCap.flushed -and $dueCap.casDeleted -eq 1) 'MaxWait cap forced flush despite recent updatedAtUtc'
    }

    Run-Case 'CAS-delete race protection preserves concurrent write made during flush' {
        Clear-SpoolDir $dirtyDir
        $spA = Join-Path $dirtyDir 'proj-a.json'
        $w1 = Write-SzaDirtySpoolEntry -Path $spA -Repo 'proj-a' -RepoRoot $repoA -NeedsPortfolio $true
        Assert-Equal $w1.seq 1 'initial seq=1'

        $raceTarget = $spA
        $raceRepo = $repoA
        $res = Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Path $qp -Registry $reg -HarnessRoot $Harness -Immediate -BeforeCasDelete {
            $null = Write-SzaDirtySpoolEntry -Path $raceTarget -Repo 'proj-a' -RepoRoot $raceRepo -NeedsArrange $true
        }
        Assert-That $res.ok 'flush ok despite concurrent write'
        Assert-Equal $res.casDeleted 0 'stale snapshot refused CAS delete'
        Assert-Equal $res.casRetained 1 'concurrent marker retained'
        Assert-That ([IO.File]::Exists($spA)) 'dirty file still exists'
        $after = Read-SzaDirtySpoolEntry -Path $spA
        Assert-Equal $after.seq 2 'newer seq=2 preserved'
        Assert-That ([bool]$after.needsArrange) 'newer needsArrange preserved'
        Clear-SpoolDir $dirtyDir
    }

    Run-Case 'bounded 5-round blockLinks cascade under SZA_PQ_IN_FLUSH=1' {
        Clear-SpoolDir $dirtyDir
        $spA = Join-Path $dirtyDir 'proj-a.json'
        $spB = Join-Path $dirtyDir 'proj-b.json'
        $null = Write-SzaDirtySpoolEntry -Path $spA -Repo 'proj-a' -RepoRoot $repoA -NeedsPortfolio $true -BlockLinks @(
            @{ id = 'S0001'; op = 'release'; oldStatus = 'In Progress'; newStatus = 'Verified'; noteChanged = $false }
        )

        $seenInFlush = [Collections.Generic.List[string]]::new()
        $calls = [ref]0
        $runner2 = {
            param($rRoot, $op)
            $calls.Value++
            $seenInFlush.Add([string][Environment]::GetEnvironmentVariable('SZA_PQ_IN_FLUSH'))
            if ($calls.Value -eq 1) {
                $null = Write-SzaDirtySpoolEntry -Path $spB -Repo 'proj-b' -RepoRoot $repoB -NeedsPortfolio $true -NeedsArrange $true -BlockLinks @(
                    @{ id = 'S0001'; op = 'link'; oldStatus = 'Draft'; newStatus = 'BlockByOtherTask'; noteChanged = $true }
                )
            }
            return @{ ok = $true; code = 0; out = '' }
        }
        $res2 = Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Path $qp -Registry $reg -HarnessRoot $Harness -Immediate -MaxCascadeRounds 5 -BlockLinksRunner $runner2
        Assert-That $res2.ok '2-round cascade ok'
        Assert-That (-not $res2.capHit) '2-round cascade did not hit cap'
        Assert-Equal $res2.rounds 2 'settled in 2 rounds'
        Assert-Equal $res2.blockLinksExecuted 2 '2 blockLinks ops executed'
        Assert-Equal $res2.arrangeCount 1 'at most 1 arrange across cascade'
        Assert-Equal $res2.casDeleted 2 'both cascade markers CAS-deleted'
        Assert-That (@($seenInFlush | Where-Object { $_ -cne '1' }).Count -eq 0) 'SZA_PQ_IN_FLUSH=1 set during runner'
        Assert-That ([string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable('SZA_PQ_IN_FLUSH'))) 'SZA_PQ_IN_FLUSH restored after flush'

        # Unbounded cascade stops at 5 rounds, emits warning, and retains marker.
        Clear-SpoolDir $dirtyDir
        $null = Write-SzaDirtySpoolEntry -Path $spA -Repo 'proj-a' -RepoRoot $repoA -NeedsPortfolio $false -BlockLinks @(
            @{ id = 'S0001'; op = 'release'; oldStatus = 'In Progress'; newStatus = 'Verified'; noteChanged = $false }
        )
        $infCalls = [ref]0
        $runnerInf = {
            param($rRoot, $op)
            $infCalls.Value++
            $null = Write-SzaDirtySpoolEntry -Path $spA -Repo 'proj-a' -RepoRoot $repoA -NeedsPortfolio $false -BlockLinks @(
                @{ id = 'S0001'; op = 'release'; oldStatus = 'In Progress'; newStatus = 'Verified'; noteChanged = $false }
            )
            return @{ ok = $true; code = 0; out = '' }
        }
        $resCap = Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Path $qp -Registry $reg -HarnessRoot $Harness -Immediate -MaxCascadeRounds 5 -BlockLinksRunner $runnerInf 3>$null
        Assert-That $resCap.capHit '6+ round cascade hit cap'
        Assert-Equal $resCap.rounds 5 'stopped at MaxCascadeRounds=5'
        Assert-That (@($resCap.warnings | Where-Object { $_ -match 'cascade cap' }).Count -ge 1) 'cap warning recorded'
        Assert-That ([IO.File]::Exists($spA)) 'dirty marker retained when cap hit'
        Clear-SpoolDir $dirtyDir
    }

    Run-Case 'Start-SzaSyncFlusherIfNeeded guards and live detached sync-flusher spawn' {
        Clear-SpoolDir $dirtyDir
        $wf = Join-Path $runDir 'worker-1.json'
        $selfStart = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')

        # SZA_PQ_IN_FLUSH=1 skips spawn.
        [Environment]::SetEnvironmentVariable('SZA_PQ_IN_FLUSH', '1')
        try {
            $rIn = Start-SzaSyncFlusherIfNeeded -PortfolioRoot $pqRoot -HarnessRoot $Harness
            Assert-That (-not $rIn.spawned -and $rIn.reason -ceq 'in-flush') 'in-flush skips spawn'
        } finally {
            [Environment]::SetEnvironmentVariable('SZA_PQ_IN_FLUSH', $null)
        }

        # Pre-0.88 worker (no dirtySpool) does NOT count as alive.
        Write-Utf8 $wf ([ordered]@{ pid = $PID; startedAt = $selfStart } | ConvertTo-Json -Compress)
        Assert-That (-not (Test-SzaActivePqWorkerAlive -PortfolioRoot $pqRoot)) 'pre-0.88 worker ignored'

        # Dead PID worker with dirtySpool=true does NOT count as alive.
        Write-Utf8 $wf ([ordered]@{ pid = 999999; startedAt = $selfStart; dirtySpool = $true } | ConvertTo-Json -Compress)
        Assert-That (-not (Test-SzaActivePqWorkerAlive -PortfolioRoot $pqRoot)) 'dead PID worker ignored'

        # 0.88 alive worker skips spawn.
        Write-Utf8 $wf ([ordered]@{ pid = $PID; startedAt = $selfStart; dirtySpool = $true } | ConvertTo-Json -Compress)
        Assert-That (Test-SzaActivePqWorkerAlive -PortfolioRoot $pqRoot) '0.88 alive worker detected'
        $rWork = Start-SzaSyncFlusherIfNeeded -PortfolioRoot $pqRoot -HarnessRoot $Harness
        Assert-That (-not $rWork.spawned -and $rWork.reason -ceq 'worker-alive') 'worker-alive skips spawn'
        # A dispatcher inside a pass drains nothing, so it passes that guard (stopped here by a missing script).
        $rPass = Start-SzaSyncFlusherIfNeeded -PortfolioRoot $pqRoot -HarnessRoot (Join-Path $scratch 'none') -DuringPass
        Assert-That ($rPass.reason -ceq 'flusher-missing') "-DuringPass passes the worker guard, got $($rPass.reason)"
        [IO.File]::Delete($wf)

        # Held flusher mutex skips spawn and second sync-flusher exits 0 immediately.
        $mName = Get-SzaFlusherMutexName -PortfolioRoot $pqRoot
        $ready = [Threading.ManualResetEventSlim]::new($false)
        $release = [Threading.ManualResetEventSlim]::new($false)
        $holder = [PowerShell]::Create()
        $holder.AddScript({
            param($Name, $ReadyEv, $ReleaseEv)
            $m = [Threading.Mutex]::new($false, $Name)
            $got = $m.WaitOne(5000)
            try {
                $ReadyEv.Set()
                [void]$ReleaseEv.Wait(5000)
            } finally {
                if ($got) { $m.ReleaseMutex() }
                $m.Dispose()
            }
        }).AddArgument($mName).AddArgument($ready).AddArgument($release) | Out-Null
        $hAsync = $holder.BeginInvoke()
        try {
            Assert-That ($ready.Wait(5000)) 'mutex holder acquired mutex'
            Assert-That (Test-SzaFlusherMutexHeld -PortfolioRoot $pqRoot) 'Test-SzaFlusherMutexHeld true'
            $rHeld = Start-SzaSyncFlusherIfNeeded -PortfolioRoot $pqRoot -HarnessRoot $Harness
            Assert-That (-not $rHeld.spawned -and $rHeld.reason -ceq 'flusher-running') 'flusher-running skips spawn'

            # Second sync-flusher invocation on this thread (different from holder thread) exits 0 immediately.
            $global:LASTEXITCODE = 99
            & $FlusherScript -PortfolioRoot $pqRoot -Immediate -Quiet
            Assert-Equal $LASTEXITCODE 0 'duplicate sync-flusher exits 0'
        } finally {
            $release.Set()
            $holder.EndInvoke($hAsync)
            $holder.Dispose()
            $ready.Dispose()
            $release.Dispose()
        }

        # Live detached spawn (started before case 1) drains its spool and updates PORTFOLIO_QUEUE.md.
        Assert-That ($liveSpawn.spawned -and $liveSpawn.pid -gt 0) "detached flusher spawned (reason=$($liveSpawn.reason))"
        $waitSw = [Diagnostics.Stopwatch]::StartNew()
        while ([IO.File]::Exists($liveMarker) -and $waitSw.ElapsedMilliseconds -lt 4000) {
            Start-Sleep -Milliseconds 10
        }
        Assert-That (-not [IO.File]::Exists($liveMarker)) 'detached flusher drained proj-b.json'
        Assert-That ([IO.File]::ReadAllText($liveQp) -match 'proj-b:S0001_beta\s+26-12-26 10:00\s+In Progress') 'detached flusher updated PORTFOLIO_QUEUE.md'
    }

    Run-Case 'loop.ps1 drain hooks (static + live Invoke-PqLoopDirtyDrain and Get-PqNextRank)' {
        $loopText = [IO.File]::ReadAllText($LoopLib)
        Assert-That ($loopText -match 'dirtySpool\s*=\s*\$true') 'Set-PqWorkerState writes dirtySpool = $true'
        Assert-That ($loopText -match 'Invoke-PqLoopDirtyDrain[^\r\n]*-DebounceMs\s+2500[^\r\n]*-MaxWaitMs\s+10000') 'idle/poll drain uses 2500/10000 window'
        Assert-That ($loopText -match 'Invoke-PqLoopDirtyDrain[^\r\n]*-Immediate') 'pre-rank immediate drain hook present'
        Assert-That ($loopText -match 'function Get-PqNextRank[\s\S]{0,6000}Invoke-PqDirtyFlush[^\r\n]*-Immediate') 'Get-PqNextRank flushes immediately'

        # Mid-pass drain (CANONR-1156): slot turns, a running flusher, the back-off, the reset on an empty spool.
        Assert-That ($loopText -match 'WaitForExit\(250\)[\s\S]{0,4000}Step-PqPassDirtyDrain -State \$dirtyState') 'pass wait loop drains the spool'
        Clear-SpoolDir $dirtyDir
        $st = @{}
        $reason = 'spawned'
        $starter = { [pscustomobject]@{ spawned = ($reason -ceq 'spawned'); reason = $reason } }
        Assert-Equal (Step-PqPassDirtyDrain -State $st -Slot 2 -NowMs 0 -Starter $starter) 'empty' 'no marker starts nothing'
        Write-Utf8 (Join-Path $dirtyDir 'proj-b.json') '{}'
        Assert-Equal (Step-PqPassDirtyDrain -State $st -Slot 2 -NowMs 1000 -Starter $starter) 'waiting' 'slot 2 lets slot 1 go first'
        $reason = 'flusher-running'
        Assert-Equal (Step-PqPassDirtyDrain -State $st -Slot 2 -NowMs 2500 -Starter $starter) 'flusher-running' 'a held mutex starts nothing'
        $reason = 'spawned'
        Assert-Equal (Step-PqPassDirtyDrain -State $st -Slot 2 -NowMs 5500 -Starter $starter) 'spawned' 'the next look starts a flusher'
        Assert-Equal (Step-PqPassDirtyDrain -State $st -Slot 2 -NowMs 20000 -Starter $starter) 'waiting' 'back-off holds 15 s'
        Assert-Equal (Step-PqPassDirtyDrain -State $st -Slot 2 -NowMs 20500 -Starter $starter) 'spawned' 'an undrained marker is tried again'
        Assert-Equal (Step-PqPassDirtyDrain -State $st -Slot 2 -NowMs 50000 -Starter $starter) 'waiting' 'the back-off doubles'
        Clear-SpoolDir $dirtyDir
        Assert-Equal (Step-PqPassDirtyDrain -State $st -Slot 2 -NowMs 50001 -Starter $starter) 'empty' 'an empty spool resets'
        Assert-Equal $st.Count 0 'state cleared'

        $qWithS0002 = "1`r`nproj-a:S0001_alpha  26-12-26 10:00  Draft`r`nproj-a:S0002_alpha-new  26-12-26 10:00  Approved`r`nproj-b:S0001_beta  26-12-26 10:00  Draft`r`n"
        Write-Utf8 $qp $qWithS0002
        $spB = Join-Path $dirtyDir 'proj-b.json'
        $now = [DateTimeOffset]::UtcNow
        $null = Write-SzaDirtySpoolEntry -Path $spB -Repo 'proj-b' -RepoRoot $repoB -NeedsPortfolio $true -NeedsArrange $false
        Set-SpoolTimestamps -Path $spB -FirstUtc $now -UpdatedUtc $now

        $idleRes = Invoke-PqLoopDirtyDrain -Registry $reg -HarnessRoot $Harness -DebounceMs 2500 -MaxWaitMs 10000
        Assert-That ($null -ne $idleRes -and $idleRes.skipped -and $idleRes.reason -ceq 'debouncing') 'idle drain respects debounce'
        Assert-That ([IO.File]::Exists($spB)) 'marker stays while debouncing in loop'

        $regNoPick = [pscustomobject]@{
            schemaVersion = $reg.schemaVersion
            queueOrder    = $reg.queueOrder
            maxWorkers    = $reg.maxWorkers
            repos         = @($reg.repos | ForEach-Object {
                [pscustomobject]@{ key = $_.key; path = $_.path; enabled = $false; rank = $_.rank; maxWorkers = $_.maxWorkers; permissionMode = $_.permissionMode }
            })
        }
        $rankRes = Get-PqNextRank -Registry $regNoPick -HarnessRoot $Harness -Slots 1 -StopAfter 1 -NamedTicket 'proj-a:S0001'
        Assert-That ($null -ne $rankRes) 'Get-PqNextRank returned result'
        Assert-That (-not [IO.File]::Exists($spB)) 'Get-PqNextRank flushed dirty marker immediately'
        Assert-That ([IO.File]::ReadAllText($qp) -match 'proj-b:S0001_beta\s+26-12-26 10:00\s+In Progress') 'Get-PqNextRank refreshed PORTFOLIO_QUEUE.md'
    }
} finally {
    foreach ($ek in $envKeys) { [Environment]::SetEnvironmentVariable($ek, $savedEnv[$ek]) }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "SUMMARY: $passed/$run passed"
exit $(if ($failed -eq 0) { 0 } else { 1 })
