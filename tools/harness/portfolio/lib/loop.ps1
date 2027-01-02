# The run loop of the portfolio dispatcher (TASK-FLOW rules 41-47; S0015 V1-V9).
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing.
#
#   Get-PqNextRank              ranks repositories and tickets across the portfolio; -CheckXrepo applies the
#                               dispatcher's cross-repository blocker check to a read-only preview.
#   Get-PqStoppedRepos          keys of enabled repositories whose shared queue stop file exists (rule 26).
#   Get-PqOccupiedRepos         checks run\repo-*.lock; returns keys of non-concurrent repositories held by live PIDs.
#   Get-PqWorkerSlot            reserves the first available worker slot k in 1..maxWorkers.
#   Set-PqWorkerState           updates run\worker-<k>.json with the worker's current repository, ticket, and privateMb.
#   Get-PqWorkerMemoryMb        returns this process's private memory in MB rounded to 1 decimal (or $null).
#   Get-PqWorkerMemorySnapshot  read-only snapshot of live worker memory rows from run\worker-*.json.
#   Test-PqWorkerRecycleDue     pure check for between-passes workerRecycle age/memory limits (TASK-FLOW 0.95).
#   Invoke-PqTurnMemoryTrim     clears turn/text/preflight caches and compacts the GC heap between passes and waits.
#   Remove-PqWorkerState        removes run\worker-<k>.json.
#   Lock-PqRepo                 takes run\repo-<key>.lock for a non-concurrent repository pass.
#   Set-PqRepoLockPass          records the pass's runner process on that lock, so an orphaned pass keeps it held.
#   Unlock-PqRepo               releases run\repo-<key>.lock.
#   Get-PqDropMark              a dropped ticket's status, updated and spec-file time, read from the ledger files.
#   Get-PqDropChange            which of the three differs from the mark taken when the drop was made, or $null.
#   Invoke-PqLedgerWatch        one look at the named repositories' ledgers against the shared run\ledger-<key>.json:
#                               ticket.transition, ticket.created and ingest.ledgerDiff of rule 59 (S0082).
#   Start-PqLoop                the main execution loop of pq start (V1-V9).

# Consecutive provider-error passes per agent name. Declared here, never lazily in the loop: the runner is under strict
# mode, where even `$null -ne $script:PqProviderStreaks` throws "cannot be retrieved because it has not been set" until
# the variable exists, and that turn error dropped a ticket that had just closed Verified (S0035).
. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-SzaFunction Get-SzaFileDoTextLines)) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')
}
if (-not (Test-SzaFunction Read-PqState)) {
    . (Join-Path $PSScriptRoot 'state-read.ps1')
}
if (-not (Test-SzaFunction Invoke-SzaFileDoSessionInterrupt)) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-session.ps1')
}
$script:PqProviderStreaks = @{}
# Transient state-file replace retry schedule (CANONR-0387): 5 attempts with 50..200 ms sleeps (~0.5 s), well under the 10 s state lock.
$script:PqMoveRetryDelaysMs = @(50, 100, 150, 200)
# Launch-failure retry backoff schedule (CANONR-0387): 2 retries (30 s, 120 s) when launches == 0 before ticket.dropped.
$script:PqLaunchFailBackoffSeconds = @(30, 120)
# Recheck window for a ticket waiting on a shared resource token (CANONR-0387).
$script:PqResourceWaitRecheckSeconds = 60
# Test seam: when > 0, overrides the wait-loop poll slice duration in milliseconds (0 = use $poll * 1000).
$script:PqWaitPollMsOverride = 0
# Default idle, slot-wait, noAgent, memory-floor, and pause wait slice duration in milliseconds (5 s reduces FileDO wait spawns 5x).
$script:PqIdleWaitSliceMs = 5000
# Cooldown before retrying a failed code-change reload when watched file write times have not changed (CANONR-0696).
$script:PqCodeRetryCooldownSeconds = 30
# Cached result of probing whether the installed filedo CLI supports `session resources` (TASK-FLOW 0.98).
$script:PqSessionResourcesSupportCache = $null

# The rater and the escalation of rule 71 (TASK-FLOW 0.32, S0139), read by Start-PqLoop; loaded here so every loader of
# this file has them. They call agents.ps1 and events.ps1 at run time only.
. (Join-Path $PSScriptRoot 'rater.ps1')
. (Join-Path $PSScriptRoot '..\..\spec_catalog\lib\complexity-grade.ps1')
# The bound on automatic retries (TASK-FLOW 0.51 item D), asked by every rank.
. (Join-Path $PSScriptRoot 'offer-limit.ps1')
# Shared short-lived rank cache with fingerprint invalidation, TTL, and slot reservations (CANONR-1185).
. (Join-Path $PSScriptRoot 'rank-cache.ps1')
# Domain claims of concurrent workers and their conflicts (TASK-FLOW 0.89 section 64).
. (Join-Path $PSScriptRoot 'domain-admission.ps1')
# The re-pick hold of a device-wait pass (TASK-FLOW 0.91 section 66 item D).
. (Join-Path $PSScriptRoot 'device-wait.ps1')
# Background pre-rating of the next ungraded tickets (CANONR-1261).
. (Join-Path $PSScriptRoot 'pre-rate.ps1')
. (Join-Path $PSScriptRoot '..\..\lib\ticket-engine.ps1')

# Drain pending dirty-spool markers from the dispatcher loop (TASK-FLOW 0.88 section 63 item F).
function Invoke-PqLoopDirtyDrain {
    param(
        [Parameter(Mandatory)] $Registry,
        [string] $HarnessRoot = '',
        [switch] $Immediate,
        [int] $DebounceMs = 2500,
        [int] $MaxWaitMs = 10000,
        [switch] $Log
    )
    if (-not (Test-SzaFunction Invoke-PqDirtyFlush)) { return $null }
    try {
        $qp = Get-PqQueuePath $Registry
        if (-not [IO.File]::Exists($qp)) { return $null } # native-guard: loop/poll fast check
        if ($Immediate) {
            return (Invoke-PqDirtyFlush -Path $qp -Registry $Registry -HarnessRoot $HarnessRoot -Immediate -Log:$Log)
        }
        return (Invoke-PqDirtyFlush -Path $qp -Registry $Registry -HarnessRoot $HarnessRoot -DebounceMs $DebounceMs -MaxWaitMs $MaxWaitMs -NoWait -Log:$Log)
    } catch {
        return $null
    }
}

# While a pass runs its dispatcher does not reach the drain above, and a writer starts no flusher beside a live
# dispatcher, so the marker would wait for the end of the pass. The pass wait loop calls this about every second and
# starts the detached flusher itself (TASK-FLOW 0.88 section 63 item E: 10 s at most). -State is the caller's
# hashtable, kept for the length of one pass. Workers take turns by slot, so the first flusher holds the mutex before
# the next worker looks; a marker that does not drain backs off from 15 s to 5 min. Returns why it did or did not start.
function Step-PqPassDirtyDrain {
    param(
        [Parameter(Mandatory)][hashtable] $State,
        [int] $Slot = 1,
        [string] $HarnessRoot = '',
        [long] $NowMs = [Environment]::TickCount64,
        # Test seam: replaces the start; returns an object with `spawned` and `reason`.
        [scriptblock] $Starter = $null
    )
    try {
        $root = Get-PqRoot
        $dirty = [IO.Path]::Combine($root, 'run', 'dirty')
        if (-not [IO.Directory]::Exists($dirty) -or # native-guard: polled every second of a pass
            -not [Linq.Enumerable]::Any([IO.Directory]::EnumerateFiles($dirty, '*.json'))) { # native-guard: polled every second of a pass
            $State.Clear()
            return 'empty'
        }
        if (-not $State.ContainsKey('dueAt')) {
            $State.dueAt = $NowMs + [Math]::Min(6000, 1500 * [Math]::Max(0, $Slot - 1))
            $State.backoffMs = 15000
        }
        if ($NowMs -lt $State.dueAt) { return 'waiting' }
        if (-not $HarnessRoot) { $HarnessRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..')) }
        $res = if ($null -ne $Starter) { & $Starter } else {
            & {
                param($Lib, $Root, $Harness)
                . $Lib
                Start-SzaSyncFlusherIfNeeded -PortfolioRoot $Root -HarnessRoot $Harness -DuringPass
            } ([IO.Path]::Combine($HarnessRoot, 'spec_catalog', '_sync-dirty.ps1')) $root $HarnessRoot
        }
        if ($res.reason -ceq 'flusher-running') { $State.dueAt = $NowMs + 3000; return 'flusher-running' }
        $State.dueAt = $NowMs + $State.backoffMs
        $State.backoffMs = [Math]::Min(300000, 2 * $State.backoffMs)
        return [string]$res.reason
    } catch {
        $State.dueAt = $NowMs + 60000
        return "error: $($_.Exception.Message)"
    }
}
function Get-PqNextRank {
    param(
        [Parameter(Mandatory)]$Registry,
        [string]$HarnessRoot,
        [string[]]$Exclude = @(),
        [string[]]$Occupied = @(),
        [int]$Slots = -1,
        [int]$StopAfter = 0,
        # S0027: a named ticket 'key:id' (queue-file hold lines for it are bypassed, its repository is the only one ranked)
        # and a repository-only restriction 'key' (every hold kept); see Get-PqRank.
        [string]$NamedTicket = '',
        [string]$OnlyRepo = '',
        [switch]$FirstHead,
        [switch]$CheckXrepo,
        # Passed to Get-PqRank: refuse a head inside the walk (the loop's rule 52 check), see there.
        [scriptblock]$HeadFilter = $null,
        # Passed to Get-PqRank: offer the root of a refused ticket's blocker chain in its place (TASK-FLOW 0.38 section 16).
        [scriptblock]$HeadLift = $null,
        # Passed to Get-PqRank: opt-in in-rank availability filter (bypassed for -NamedTicket).
        [scriptblock]$AvailabilityFilter = $null,
        # Complete-scan picker payloads kept across immediate dispatch.skip retries of the same turn.
        [hashtable]$PickerCache = $null,
        [hashtable]$RankSnapshots = $null
    )
    if (-not $HarnessRoot) { $HarnessRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..')) }
    if (@($Occupied).Count -eq 0) {
        $Occupied = Get-PqOccupiedRepos -Registry $Registry -ReadOnly
    }
    $byKey = @{}
    foreach ($r in @($Registry.repos)) { $byKey[[string]$r.key] = $r }

    # One ledger read per repository for the whole queue; a ledger that cannot be read in bulk is asked ticket by ticket.
    $ledgers = @{}
    $queriedArchives = @{}
    if ($null -eq $RankSnapshots) { $RankSnapshots = @{} }
    $lookup = {
        param($repo, $id)
        if (-not $byKey.ContainsKey($repo)) { return @{ exists = $false; closed = $false } }
        if (-not $ledgers.ContainsKey($repo)) {
            $ledgers[$repo] = Get-PqLedgerStatuses -RepoPath $byKey[$repo].path -HarnessRoot $HarnessRoot -RankSnapshots $RankSnapshots -RepoKey $repo -SkipArchive
        }
        if ($null -ne $ledgers[$repo] -and -not $ledgers[$repo].ContainsKey($id) -and -not $queriedArchives.ContainsKey($repo)) {
            $ledgers[$repo] = Get-PqLedgerStatuses -RepoPath $byKey[$repo].path -HarnessRoot $HarnessRoot -RankSnapshots $RankSnapshots -RepoKey $repo
            $queriedArchives[$repo] = $true
        }
        $ledger = $ledgers[$repo]
        if ($null -ne $ledger) {
            if (-not $ledger.ContainsKey($id)) { return @{ exists = $false; closed = $false } }
            return @{ exists = $true; closed = ([string]$ledger[$id] -cin @('Verified', 'Archived')) }
        }
        $rec = Get-PqTicketRecord -RepoPath $byKey[$repo].path -Id $id -HarnessRoot $HarnessRoot
        if ($null -eq $rec) { return @{ exists = $false; closed = $false } }
        return @{ exists = $true; closed = ([string]$rec.status -cin @('Verified', 'Archived')) }
    }

    $qp = Get-PqQueuePath $Registry
    # TASK-FLOW 0.88 section 63 item F: flush pending dirty markers immediately before every rank (< 1 ms when clean).
    if ((Test-SzaFunction Invoke-PqDirtyFlush) -and [IO.File]::Exists($qp)) { # native-guard: < 1 ms dirty spool check before rank
        try { $null = Invoke-PqDirtyFlush -Path $qp -Registry $Registry -HarnessRoot $HarnessRoot -Immediate } catch { }
    }
    # CANONR-1187: repository paths and blockers' phase counters are read once per rank. Global, because the status
    # readers run inside their own modules; dropped when this rank ends, on an error too.
    $global:SzaRankMemo = @{}
    trap { $global:SzaRankMemo = $null; break }
    # Every repository's ledger and state files in one set read, before the queue read asks for them one by one.
    if (Test-SzaFunction Add-PqRepoStateCache) { Add-PqRepoStateCache $Registry }
    # A named start reads the queue file for its hold lines only and never walks its rows, so the per-row ledger
    # lookup (one child process per repository) is not paid.
    $queueArgs = @{ Path = $qp; KnownRepos = (Get-PqKnownKeys $Registry) }
    if (-not $NamedTicket) { $queueArgs.TicketLookup = $lookup }
    $queue = Read-PqQueueFile @queueArgs
    $pickerCache = if ($null -ne $PickerCache) { $PickerCache } else { @{} }
    $provider = {
        param($Repo, $Ex, $ForceId, [bool]$AllowFinishingNewEpic = $false)
        $a = @{ RepoPath = [string]$Repo.path; HarnessRoot = $HarnessRoot; Cache = $pickerCache; RankProjection = $true }
        if (@($Ex).Count -gt 0) { $a.Exclude = [string[]]@($Ex) }
        if ($ForceId) { $a.ForceId = $ForceId }
        if ($NamedTicket) { $a.AllowStageHeld = $true }
        elseif ($AllowFinishingNewEpic) { $a.AllowFinishingNewEpic = $true }
        Get-PqPickerHead @a
    }

    # Rule 41 (robotDraftCap): the robot-filed Drafts past today's cap are read from the ledgers at every rank, so no
    # worker has to remember them and `pq next` shows what the loop will do. A named ticket is the owner's word and
    # is not held back. Under queueOrder list the cap holds nothing back (TASK-FLOW 0.68 section 44 item G): the owner's
    # file orders every row, so a project never waits for the day to end.
    if (-not $NamedTicket -and (Get-PqQueueOrder $Registry) -cne 'list') { $Exclude = [string[]]@(@($Exclude) + @(Get-PqIntakeCapped $Registry)) }
    # TASK-FLOW 0.51 item D: a ticket whose offers of the last 24 hours advanced nothing, read from runs.jsonl at every
    # rank for the same reason. The rank result names them (thrashHeld).
    $thrashHeld = @()
    if (-not $NamedTicket) {
        $thrashHeld = @(Get-PqThrashHeld -Registry $Registry -Snapshots $RankSnapshots)
        if ($thrashHeld.Count -gt 0) { $Exclude = [string[]]@(@($Exclude) + @($thrashHeld | ForEach-Object { $_.key })) }
    }

    $finishingBuckets = $null
    if (-not $NamedTicket -and (Test-SzaFunction Read-ReleasePrepState) -and (Test-SzaFunction Get-PqQueueDependencies)) {
        $anyFinishing = $false
        foreach ($r in @($Registry.repos)) {
            if ((Get-PqValue $r 'enabled' $false) -ne $true) { continue }
            try {
                $rpPaths = Get-PqRepoPaths -RepoPath ([string]$r.path)
                if ([IO.File]::Exists((Join-Path $rpPaths.SpecsDir 'release-prep.json'))) { # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                    $rpState = Read-ReleasePrepState -SpecsDir $rpPaths.SpecsDir
                    if ($rpState.open) { $anyFinishing = $true; break }
                }
            }
            catch { }
        }
        if ($anyFinishing) {
            try {
                $qKeys = [string[]]@(@($queue.rows) | Where-Object { $_.kind -ceq 'ticket' } | ForEach-Object { "$($_.repo):$($_.id)" })
                $finDeps = Get-PqQueueDependencies -Registry $Registry -Keys $qKeys -Snapshots $RankSnapshots
                if ($null -ne $finDeps.finishing -and $finDeps.finishing.repos.Count -gt 0) {
                    $finishingBuckets = $finDeps.finishing.buckets
                }
            }
            catch { $finishingBuckets = $null }
        }
    }

    $n = if ($Slots -ge 0) { $Slots } else { [int](Get-PqValue $Registry 'maxWorkers' 1) }
    $rankArgs = @{ Registry = $Registry; Queue = $queue; HeadProvider = $provider; Slots = $n; Exclude = $Exclude; Occupied = $Occupied; Stopped = (Get-PqStoppedRepos $Registry); StopAfter = $StopAfter; TicketSnapshots = $RankSnapshots }
    if ($null -ne $finishingBuckets) { $rankArgs.FinishingBuckets = $finishingBuckets }
    if ($NamedTicket) { $rankArgs.NamedTicket = $NamedTicket }
    if ($OnlyRepo) { $rankArgs.OnlyRepo = $OnlyRepo }
    if ($FirstHead) { $rankArgs.FirstHead = $true }
    if ($null -ne $HeadFilter) { $rankArgs.HeadFilter = $HeadFilter }
    if ($null -ne $HeadLift) { $rankArgs.HeadLift = $HeadLift }
    if ($null -ne $AvailabilityFilter) { $rankArgs.AvailabilityFilter = $AvailabilityFilter }
    if ($CheckXrepo -and $null -eq $HeadFilter) {
        # The preview applies rule 52 inside the one walk, as the loop does, so that the lift of the blocker chain's root
        # shows in `pq dry-run` exactly as it will happen; Get-PqXrepoFilteredRank still re-ranks for what the walk's
        # filter cannot see (a second head of a concurrent repository in the fill).
        # Dynamic scoping (no .GetNewClosure()): a dynamic module loses dot-sourced script-scope functions when pq.ps1
        # is invoked via `&` inside `-EncodedCommand` rather than `-File` (CANONR-0647).
        $previewSnaps = $RankSnapshots
        $previewMemo = @{}
        $rankArgs.HeadFilter = { param($k, $i) Get-PqXrepoBlock -Registry $Registry -RepoKey $k -TicketId $i -Snapshots $previewSnaps }
        if ($null -eq $HeadLift -and (Test-SzaFunction Get-PqLiftTarget)) {
            $rankArgs.HeadLift = { param($k, $i, $refusal) Get-PqLiftTarget -Registry $Registry -Refusal $refusal -Memo $previewMemo -Snapshots $previewSnaps }
        }
    }
    if ((Test-SzaFunction Get-PqPreflightModule)) {
        foreach ($r in @($Registry.repos)) {
            $rp = [string](Get-PqValue $r 'path' '')
            if ($rp -and [IO.Directory]::Exists($rp)) { # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                $null = Get-PqPreflightModule -HarnessRoot $HarnessRoot -InitRepoPath $rp
                break
            }
        }
    }
    if ($CheckXrepo) {
        $ranker = {
            param($blockedIds)
            $rankArgs.Exclude = [string[]]@($Exclude + $blockedIds)
            Get-PqRank @rankArgs
        }
        $result = Get-PqXrepoFilteredRank -Registry $Registry -Ranker $ranker -Snapshots $RankSnapshots
    }
    else { $result = Get-PqRank @rankArgs }
    $result['thrashHeld'] = $thrashHeld
    $global:SzaRankMemo = $null
    return $result
}

function Get-PqLocalDay([datetime]$Now = [datetime]::Now) {
    # The local calendar day, yyyy-MM-dd: the day a ledger row's `created` names, which the robot-filed cap counts by.
    return $Now.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-PqIntakeCapped($Registry, [string]$Day = '') {
    # The 'key:id' of every robot-filed Draft past its repository's cap for one local day (TASK-FLOW rule 41,
    # robotDraftCap; Get-PqRobotFiled of ledger-watch.ps1), over the enabled repositories. Read from the ledgers at
    # every rank and never remembered, so a restarted worker, a second worker and `pq next` exclude the same tickets,
    # and the list empties by itself when the day ends. A repository whose ledger cannot be read is left to the picker.
    if (-not $Day) { $Day = Get-PqLocalDay }
    $cap = [int](Get-PqValue $Registry 'robotDraftCap' 20)
    $keys = [Collections.Generic.List[string]]::new()
    foreach ($r in @($Registry.repos)) {
        if ((Get-PqValue $r 'enabled' $false) -ne $true) { continue }
        try {
            foreach ($id in @((Get-PqRobotFiled -RepoPath ([string]$r.path) -Day $Day -Cap $cap).capped)) { $keys.Add("$([string]$r.key):$id") }
        }
        catch { }
    }
    return [string[]]@($keys)
}

function Get-PqRobotLook($Repos, [string[]]$Days, [int]$Cap = 20) {
    # One look at the robot-filed rows of several repositories (TASK-FLOW rule 41; CANONR-0197): a pass in one
    # repository may file a ticket into another (the blocker of rule 52), so a pass stands between two of these looks.
    # repos = the keys whose ledgers were read in full for every day; rows = 'key:id' -> @{ repo; id; day; count;
    # capped }, count the place of the ticket among the robot-filed rows of its repository and day, from 1.
    $read = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $rows = [ordered]@{}
    foreach ($r in @($Repos)) {
        $key = [string](Get-PqValue $r 'key' '')
        if (-not $key -or $read.Contains($key)) { continue }
        try {
            $mine = [ordered]@{}
            $whole = $true
            foreach ($day in @($Days | Select-Object -Unique)) {
                $filed = Get-PqRobotFiled -RepoPath ([string]$r.path) -Day $day -Cap $Cap
                if (-not $filed.ok) { $whole = $false; break }
                for ($i = 0; $i -lt $filed.counted.Length; $i++) {
                    $id = $filed.counted[$i]
                    $mine["$key`:$id"] = [pscustomobject]@{ repo = $key; id = $id; day = $day; count = ($i + 1); capped = ($filed.capped -ccontains $id) }
                }
            }
            if (-not $whole) { continue }
            foreach ($k in @($mine.Keys)) { $rows[$k] = $mine[$k] }
            [void]$read.Add($key)
        }
        catch { }
    }
    return [pscustomobject]@{ repos = $read; rows = $rows }
}

function Get-PqRobotNew($Before, $After) {
    # The rows of the second look that the first did not hold. A repository the first look could not read gives none:
    # every row of it would otherwise look new.
    foreach ($k in @($After.rows.Keys)) {
        $row = $After.rows[$k]
        if ($Before.repos.Contains($row.repo) -and -not $Before.rows.Contains($k)) { $row }
    }
}

function Request-PqIntakeAnnounce([string[]]$Keys) {
    # Which of these 'key:id' no worker has announced yet; from now on they are. Two passes running side by side see the
    # same new row and the ledger does not say which of them filed it, so the first to see it announces it. The record
    # is run/intake-announced.json of the portfolio root, the newest 500. A record that cannot be written gives every
    # key back: a ticket told twice is better than one never told.
    $want = [string[]]@(@($Keys) | Where-Object { $_ } | Select-Object -Unique)
    if ($want.Count -eq 0) { return [string[]]@() }
    try {
        $first = Invoke-PqStateLock {
            $record = Join-Path (Join-Path (Get-PqRoot) 'run') 'intake-announced.json'
            New-SzaFileDoDirectory -Path (Split-Path -Parent $record) -Permanent
            $told = [Collections.Generic.List[string]]::new()
            if ((Test-SzaFileDoPath -Path $record -PathType Leaf -DotNet)) { foreach ($t in @(Read-PqState $record)) { if ($t) { $told.Add([string]$t) } } }
            $unseen = [string[]]@($want | Where-Object { -not $told.Contains($_) })
            if ($unseen.Count -gt 0) {
                $told.AddRange($unseen)
                if ($told.Count -gt 500) { $told.RemoveRange(0, $told.Count - 500) }
                $tmp = "$record.$PID.tmp"
                Set-SzaFileDoText -Path $tmp -Content (ConvertTo-Json -InputObject @($told) -Compress) -Replace
                Move-PqStateFile -TempPath $tmp -TargetPath $record
            }
            $unseen
        }
        return [string[]]@($first | Where-Object { $_ })
    }
    catch { return $want }
}

# Serialize short state-file transactions across terminals; a dead process releases the mutex.
function Invoke-PqStateLock([scriptblock]$Body, [Nullable[DateTimeOffset]]$PermitDeadline) {
    $bytes = [Text.Encoding]::UTF8.GetBytes((Get-PqRoot).ToLowerInvariant())
    $name = 'sza-pq-' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    $mutex = [Threading.Mutex]::new($false, $name)
    $held = $false
    $ownerMap = $null
    try {
        $pauseMs = 50
        do {
            $timeoutMs = 10000
            if ($null -ne $PermitDeadline) {
                $leftMs = ($PermitDeadline - [DateTimeOffset]::UtcNow).TotalMilliseconds
                $timeoutMs = [int][Math]::Clamp([Math]::Ceiling($leftMs), 0.0, [double]$pauseMs)
            }
            try { $held = $mutex.WaitOne($timeoutMs) }
            catch [Threading.AbandonedMutexException] { $held = $true }
            if ($held) { break }
            if ($null -eq $PermitDeadline) { throw 'PortfolioStateBusy: state transaction timed out' }
            $pauseMs = [Math]::Min(1000, $pauseMs * 2)
        } while ([DateTimeOffset]::UtcNow -lt $PermitDeadline)

        # A named mapping lives only while the owner holds it. Older workers publish no PID.
        if ($IsWindows) {
            try {
                $ownerMap = [IO.MemoryMappedFiles.MemoryMappedFile]::CreateOrOpen("$name-owner", 4)
                $view = $ownerMap.CreateViewAccessor()
                try {
                    if ($held) { $view.Write(0, [int]$PID) }
                    else { $holderPid = $view.ReadInt32(0) }
                }
                finally { $view.Dispose() }
            }
            catch { $holderPid = 0 } # Diagnostics must never prevent a transaction.
        }
        if (-not $held) {
            $holder = if ($IsWindows -and $holderPid -gt 0) { "PID $holderPid" } else { 'unknown' }
            throw [TimeoutException]::new("PortfolioStateBusy: state transaction timed out (holder: $holder)")
        }
        & $Body
    }
    finally {
        if ($null -ne $ownerMap) { $ownerMap.Dispose() }
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Test-PqTransientReplaceError($ErrorRecord) {
    $ex = $ErrorRecord.Exception
    while ($ex -is [System.Management.Automation.MethodInvocationException] -and $null -ne $ex.InnerException) { $ex = $ex.InnerException }
    if ($ex -is [UnauthorizedAccessException]) { return $true }
    if ($ex -is [IO.IOException] -and $ex -isnot [IO.FileNotFoundException] -and $ex -isnot [IO.DirectoryNotFoundException]) {
        $code = $ex.HResult -band 0xFFFF
        if ($code -eq 32 -or $code -eq 33 -or $code -eq 5) { return $true }
    }
    return $false
}

function Move-PqStateFile {
    param(
        [Parameter(Mandatory)][string]$TempPath,
        [Parameter(Mandatory)][string]$TargetPath,
        [int[]]$RetryDelaysMs = $script:PqMoveRetryDelaysMs
    )
    $delays = @($RetryDelaysMs)
    $maxAttempts = $delays.Count + 1
    $lastEx = $null
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        try {
            Move-SzaFileDoReplace -Source $TempPath -Destination $TargetPath
            return
        }
        catch {
            $lastEx = $_.Exception
            while ($lastEx -is [System.Management.Automation.MethodInvocationException] -and $null -ne $lastEx.InnerException) { $lastEx = $lastEx.InnerException }
            if (-not (Test-PqTransientReplaceError $_) -or $attempt -ge $maxAttempts) {
                Remove-SzaFileDoItem -Path $TempPath -Permanent -NoUndo -IgnoreErrors
                throw [IO.IOException]::new("StateFileReplaceFailed: could not replace '$TargetPath' after $attempt attempt(s): $($lastEx.Message)", $lastEx)
            }
            $waitMs = [int]$delays[$attempt - 1]
            if ($waitMs -gt 0) { Start-Sleep -Milliseconds $waitMs }
        }
    }
}

function Get-PqLaunchFailRetry {
    param(
        [int]$AttemptIndex,
        [double[]]$BackoffSeconds = $script:PqLaunchFailBackoffSeconds
    )
    $schedule = @($BackoffSeconds)
    if ($AttemptIndex -lt 1 -or $AttemptIndex -gt $schedule.Count) {
        return @{ retry = $false; backoffSeconds = 0.0; attempt = $AttemptIndex; maxRetries = $schedule.Count }
    }
    return @{ retry = $true; backoffSeconds = [double]$schedule[$AttemptIndex - 1]; attempt = $AttemptIndex; maxRetries = $schedule.Count }
}

# Rule 58 (CANONR-0387): emit resource.wait and dispatch.skip (resource) once when a wait episode begins,
# and again only when held or cap (or resource/why) changes; cleared when the ticket acquires its resources.
function Test-PqResourceWaitEventDue {
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][string]$TicketKey,
        [string]$Why,
        [string]$Resource,
        [string]$Verify,
        [int]$Held,
        [int]$Cap
    )
    $sig = "$Why|$Resource|$Verify|$Held|$Cap"
    if ($State.ContainsKey($TicketKey) -and [string]$State[$TicketKey] -ceq $sig) {
        return $false
    }
    $State[$TicketKey] = $sig
    return $true
}

# The console says one line per cause, however many tickets it stops; the events stay one per ticket. -Refused holds
# @{ repo; id; why; resource; held; cap; news } and a cause is said only when one of its tickets has news.
function Get-PqWaitSkipLines {
    param([object[]]$Refused = @())
    $causes = [ordered]@{}
    foreach ($r in @($Refused)) {
        $key = "$($r.repo)|$($r.why)|$($r.resource)|$($r.held)|$($r.cap)"
        if (-not $causes.Contains($key)) { $causes[$key] = [Collections.Generic.List[object]]::new() }
        $causes[$key].Add($r)
    }
    foreach ($rows in $causes.Values) {
        if (@($rows | Where-Object { $_.news }).Count -eq 0) { continue }
        $first = $rows[0]
        $who = if ($rows.Count -eq 1) { "ticket $($first.repo):$($first.id) waits" } else { "$($rows.Count) tickets of $($first.repo) wait" }
        $cause = if ($first.why -ceq 'domainConflict') { "for the code $($first.resource) works on" } else { "for the $($first.resource) resource ($($first.held) of $($first.cap) held)" }
        $next = if ($rows.Count -eq 1) { 'the next ticket is taken' } else { 'skipped' }
        "$who $cause - $next"
    }
}

# CANONR-1331: one dispatch.skip (disk-low), resource.wait (disk) and console line per wait episode. The free GB is not
# part of the episode's signature: it moves while the drive stays full.
function Send-PqDiskHold {
    param([Parameter(Mandatory)][hashtable]$State, $Log, [string]$RunId, [int]$Slot, [string]$RepoKey, [string]$TicketId, [string]$Verify, [Parameter(Mandatory)]$Hold)
    $tk = "$RepoKey`:$TicketId"
    $cap = [int]$Hold.stopGb
    if (-not (Test-PqResourceWaitEventDue -State $State -TicketKey $tk -Why 'disk-low' -Resource 'disk' -Verify $Verify -Held 0 -Cap $cap)) { return }
    $null = Write-PqEvent -Log $Log -Ev 'dispatch.skip' -Run $RunId -Repo $RepoKey -Id $TicketId -Worker $Slot -D ([ordered]@{ why = 'disk-low' })
    $null = Write-PqEvent -Log $Log -Ev 'resource.wait' -Run $RunId -Repo $RepoKey -Id $TicketId -Worker $Slot -D ([ordered]@{ resource = 'disk'; verify = $Verify; held = [int][Math]::Floor($Hold.freeGb); cap = $cap })
    Write-Host "ticket $tk waits - $(Format-PqDiskHold $Hold) - the next ticket is taken"
}

# TASK-FLOW 0.98 section 73 item B: registry free-memory floor (default 0 disables registry floor).
function Get-PqRegistryMinFreeMemoryMb($Registry) {
    if ($null -eq $Registry) { return 0L }
    $res = Get-PqValue $Registry 'resources'
    if ($null -eq $res) { return 0L }
    $raw = Get-PqValue $res 'minFreeMemoryMb' $null
    if ($null -eq $raw) { return 0L }
    $val = ConvertTo-SzaOptionalLong $raw
    if ($null -eq $val -or $val -lt 0) { return 0L }
    return [long]$val
}

# TASK-FLOW 0.98 section 73 item C: cached probe for `filedo session resources` support.
function Test-PqFileDoSessionResourcesSupported {
    param([string]$FileDoPath = '')
    $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
    if (-not $resolved.ok) { return $false }
    $exe = [string]$resolved.exe
    $ticks = 0L
    try { $ticks = [IO.File]::GetLastWriteTimeUtc($exe).Ticks } catch { $ticks = 0L }
    $disableFlag = [string][Environment]::GetEnvironmentVariable('FILEDO_CLI_DISABLE')
    $cacheKey = "$exe|$ticks|$disableFlag"
    if ($null -ne $script:PqSessionResourcesSupportCache -and [string]$script:PqSessionResourcesSupportCache.key -ceq $cacheKey) {
        return [bool]$script:PqSessionResourcesSupportCache.supported
    }
    $probe = Test-SzaFileDoSessionResourcesSupported -FileDoPath $exe
    $supported = [bool]($probe.ok -and $probe.supported)
    $script:PqSessionResourcesSupportCache = [pscustomobject]@{
        key       = $cacheKey
        supported = $supported
    }
    return $supported
}

# TASK-FLOW 0.98 section 73 item C: fail-closed memory-floor check combining registry and snapshot floors.
function Get-PqMemoryFloorHold {
    param(
        $Registry = $null,
        [string]$FileDoPath = '',
        [AllowNull()]$Snapshot = $null,
        [AllowNull()]$Supported = $null
    )
    $regFloor = Get-PqRegistryMinFreeMemoryMb $Registry
    if ($null -eq $Snapshot) {
        $isSup = if ($null -ne $Supported) { [bool]$Supported } else { Test-PqFileDoSessionResourcesSupported -FileDoPath $FileDoPath }
        if (-not $isSup) { return $null }
        $Snapshot = Get-SzaFileDoSessionResources -FileDoPath $FileDoPath
    }
    $mem = Get-SzaSessionProp -Object $Snapshot -Name 'memory'
    $snapFloorRaw = ConvertTo-SzaOptionalLong (Get-SzaSessionPropAny -Object $mem -Names @('minFreeMemoryMb', 'minFreeMemoryMB'))
    $snapFloor = if ($null -ne $snapFloorRaw -and $snapFloorRaw -ge 0) { [long]$snapFloorRaw } else { 0L }
    $effectiveFloor = [Math]::Max($regFloor, $snapFloor)
    if ($effectiveFloor -le 0) { return $null }

    $memStatus = ([string](Get-SzaSessionProp -Object $mem -Name 'status' '')).Trim()
    $availMb = ConvertTo-SzaOptionalLong (Get-SzaSessionPropAny -Object $mem -Names @('availableMb', 'availableMB'))
    $totalMb = ConvertTo-SzaOptionalLong (Get-SzaSessionPropAny -Object $mem -Names @('totalMb', 'totalMB'))
    $memErr = ([string](Get-SzaSessionProp -Object $mem -Name 'error' '')).Trim()
    if (-not $memErr) { $memErr = ([string](Get-SzaSessionProp -Object $Snapshot -Name 'error' '')).Trim() }

    $validNumbers = ($null -ne $availMb -and $null -ne $totalMb -and $availMb -ge 0 -and $totalMb -gt 0 -and $availMb -le $totalMb)
    if ($memStatus -cne 'ok' -or -not $validNumbers) {
        return [pscustomobject]@{
            blocked         = $true
            status          = 'unknown'
            availableMb     = $null
            totalMb         = $null
            floorMb         = $effectiveFloor
            registryFloorMb = $regFloor
            hostFloorMb     = $snapFloor
            error           = $(if ($memErr) { $memErr } else { 'physical memory could not be read' })
        }
    }
    if ([long]$availMb -lt $effectiveFloor) {
        return [pscustomobject]@{
            blocked         = $true
            status          = 'ok'
            availableMb     = [long]$availMb
            totalMb         = [long]$totalMb
            floorMb         = $effectiveFloor
            registryFloorMb = $regFloor
            hostFloorMb     = $snapFloor
            error           = ''
        }
    }
    return $null
}

function Format-PqMemoryFloorHold([Parameter(Mandatory)]$Hold) {
    if ([string]$Hold.status -ceq 'ok' -and $null -ne $Hold.availableMb -and $null -ne $Hold.totalMb) {
        return "free memory $($Hold.availableMb) MB of $($Hold.totalMb) MB is below floor $($Hold.floorMb) MB"
    }
    $errPart = if (-not [string]::IsNullOrWhiteSpace([string]$Hold.error)) { "; $($Hold.error)" } else { '' }
    return "free memory is unknown (floor $($Hold.floorMb) MB$errPart)"
}

# TASK-FLOW 0.98 / EVENTS.md section 34: deduplicated memory-floor wait events and console message.
function Send-PqMemoryFloorWait {
    param(
        [Parameter(Mandatory)][hashtable]$State,
        $Log,
        [string]$RunId = '',
        [int]$Slot = 0,
        [string]$RepoKey = '',
        [string]$TicketId = '',
        [string]$Verify = 'edit',
        [Parameter(Mandatory)]$Hold
    )
    $capInt = [int][Math]::Min([long][int]::MaxValue, [long]$Hold.floorMb)
    if (-not (Test-PqResourceWaitEventDue -State $State -TicketKey '__memoryFloor__' -Why 'memoryFloor' -Resource 'memory' -Verify ([string]$Hold.status) -Held 0 -Cap $capInt)) {
        return $false
    }
    $isOk = ([string]$Hold.status -ceq 'ok' -and $null -ne $Hold.availableMb -and $null -ne $Hold.totalMb)
    $skipD = [ordered]@{
        why          = 'memoryFloor'
        floorMb      = [long]$Hold.floorMb
        memoryStatus = [string]$Hold.status
    }
    $waitD = [ordered]@{
        resource     = 'memory'
        verify       = $(if ($Verify) { $Verify } else { 'edit' })
        held         = $(if ($isOk) { [long]$Hold.availableMb } else { -1L })
        cap          = [long]$Hold.floorMb
        memoryStatus = [string]$Hold.status
    }
    if ($isOk) {
        $skipD.availableMb = [long]$Hold.availableMb
        $skipD.totalMb = [long]$Hold.totalMb
        $waitD.totalMb = [long]$Hold.totalMb
    }
    $null = Write-PqEvent -Log $Log -Ev 'dispatch.skip' -Run $RunId -Repo $RepoKey -Id $TicketId -Worker $Slot -D $skipD
    $null = Write-PqEvent -Log $Log -Ev 'resource.wait' -Run $RunId -Repo $RepoKey -Id $TicketId -Worker $Slot -D $waitD
    $prefix = if ($RepoKey -and $TicketId) { "ticket ${RepoKey}:${TicketId} waits - " } else { 'worker waits - ' }
    Write-Host "${prefix}$(Format-PqMemoryFloorHold $Hold) - no new pass started"
    return $true
}

function Get-PqOccupiedRepos($Registry, [switch]$ReadOnly) {
    Invoke-PqStateLock {
        $root = Get-PqRoot
        $runDir = Join-Path $root 'run'
        if (-not [IO.Directory]::Exists($runDir)) { return [string[]]@() } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
        $byKey = @{}
        foreach ($r in @($Registry.repos)) { $byKey[[string]$r.key] = $r }
        $occupied = [Collections.Generic.List[string]]::new()
        $locks = @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'repo-*.lock' -IncludeHidden | ForEach-Object { $_.FullName })
        foreach ($lf in $locks) {
            $fn = [IO.Path]::GetFileName($lf)
            if ($fn -match '^repo-(.+)\.lock$') {
                $k = $Matches[1]
                $rec = if ($byKey.ContainsKey($k)) { $byKey[$k] } else { $null }
                if ($null -ne $rec -and (Get-PqRepoConcurrencyMode $rec) -cne 'serial') {
                    continue
                }
                $locked = Test-PqStateOwner (Read-PqState $lf)

                if ($locked) {
                    $occupied.Add($k)
                }
                elseif (-not $ReadOnly) {
                    # Clean up stale lock of dead process
                    Remove-SzaFileDoItem -Path $lf -Permanent -NoUndo -IgnoreErrors
                }
            }
        }
        return [string[]]@($occupied)
    }
}

# A UTC instant read from a state file's text, or $null.
function ConvertTo-PqStateTime([string]$Text) {
    $at = [DateTimeOffset]::MinValue
    if ($Text -and [DateTimeOffset]::TryParse($Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$at)) { return $at.ToUniversalTime() }
    return $null
}

# The ts of the last pass.beat the worker of a slot wrote for its pass, or $null. The pass id names the pass; a state
# written by an older worker names none, and then the ticket and the time the worker took it do.
function Get-PqLastBeat {
    param([Parameter(Mandatory)][string]$LogDir, [Parameter(Mandatory)][int]$Slot, [string]$Pass, [string]$Repo, [string]$Ticket, $Since)
    try {
        if (-not [IO.Directory]::Exists($LogDir)) { return $null } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
        $files = [string[]]@(Get-SzaFileDoChildFiles -Path $LogDir -Filter "events-*.w$Slot.jsonl" -IncludeHidden | ForEach-Object { $_.FullName })
        [Array]::Sort($files, [StringComparer]::Ordinal)
        # A day file older than the day before the pass began cannot hold a beat of it.
        $oldest = if ($null -ne $Since) { 'events-' + $Since.UtcDateTime.AddDays(-1).ToString('yyyy-MM-dd') } else { '' }
        for ($fi = $files.Length - 1; $fi -ge 0; $fi--) {
            if ($oldest -and [string]::CompareOrdinal([IO.Path]::GetFileName($files[$fi]), $oldest) -lt 0) { break }
            $events = @((Read-PqDay -Path $files[$fi]).events)
            for ($i = $events.Count - 1; $i -ge 0; $i--) {
                $e = $events[$i]
                if ([string]$e.ev -cne 'pass.beat') { continue }
                $at = ConvertTo-PqStateTime ([string]$e.ts)
                if ($null -eq $at) { continue }
                if ($Pass) { if ([string]$e.pass -ceq $Pass) { return $at } }
                elseif ([string]$e.repo -ceq $Repo -and [string]$e.id -ceq $Ticket -and ($null -eq $Since -or $at -ge $Since)) { return $at }
            }
        }
    }
    catch { }
    return $null
}

# TASK-FLOW 0.51 item C: when the pass of a dead worker was last known to run. Its last pass.beat; else the write time of
# the repository lock that names the worker's process; else the start of the pass. Never before the start, never after
# now. -> @{ start; last }, UTC.
function Get-PqDeadPassTimes {
    param([Parameter(Mandatory)]$WorkerState, [Parameter(Mandatory)][int]$Slot, [Parameter(Mandatory)][string]$Root, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    $repo = [string](Get-PqValue $WorkerState 'repository' '')
    $since = ConvertTo-PqStateTime ([string](Get-PqValue $WorkerState 'passSince' ''))
    if ($null -eq $since) { $since = ConvertTo-PqStateTime ([string](Get-PqValue $WorkerState 'since' '')) }
    $last = Get-PqLastBeat -LogDir (Join-Path $Root 'log') -Slot $Slot -Pass ([string](Get-PqValue $WorkerState 'pass' '')) -Repo $repo -Ticket ([string](Get-PqValue $WorkerState 'ticket' '')) -Since $since
    if ($null -eq $last -and $repo) {
        try {
            $lock = Join-Path (Join-Path $Root 'run') "repo-$repo.lock"
            if ([IO.File]::Exists($lock) -and (Get-PqValue (Read-PqState $lock) 'pid' 0) -eq (Get-PqValue $WorkerState 'pid' -1)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
                $last = [DateTimeOffset]::new((Get-SzaFileDoLastWriteTimeUtc $lock), [TimeSpan]::Zero)
            }
        }
        catch { }
    }
    if ($null -eq $since) { $since = if ($null -ne $last) { $last } else { $Now } }
    if ($null -eq $last -or $last -lt $since) { $last = $since }
    if ($last -gt $Now) { $last = $Now }
    return @{ start = $since; last = $last }
}

function Reclaim-PqDeadWorker($WorkerState, [int]$Slot, [string]$Root) {
    try {
        $repo = [string]$WorkerState.repository
        $ticket = [string]$WorkerState.ticket
        $agent = [string]$WorkerState.agent
        $run = [string](Get-PqValue $WorkerState 'run' '')
        if (-not $run) { $run = 'R-orphaned' }
        $pass = [string](Get-PqValue $WorkerState 'pass' '')
        if (-not $pass) { $pass = "P-orphaned-w$Slot" }
        $model = [string](Get-PqValue $WorkerState 'model' '')
        $now = [DateTimeOffset]::UtcNow
        $times = Get-PqDeadPassTimes -WorkerState $WorkerState -Slot $Slot -Root $Root -Now $now
        $elapsedSec = [Math]::Round(($times.last - $times.start).TotalSeconds, 1)
        $orphanRow = [ordered]@{
            run = $run
            pass = $pass
            repo = $repo
            id = $ticket
            agent = $agent
            model = $model
            complexity = ''
            statusBefore = [string](Get-PqValue $WorkerState 'statusBefore' '')
            statusAfter = ''
            moved = $false
            outcome = 'orphaned'
            exitCode = -1
            minutes = [Math]::Round($elapsedSec / 60, 2)
            seconds = $elapsedSec
            finishedAt = Get-PqRunRowTime $times.last.LocalDateTime
            detectedAfterMinutes = [Math]::Round(($now - $times.last).TotalSeconds / 60, 2)
            canon = ''
            plugin = ''
            registryHash = ''
            profileHash = ''
        }
        $runsJsonl = Join-Path $Root 'runs.jsonl'
        Add-SzaFileDoText -Path $runsJsonl -Content (($orphanRow | ConvertTo-Json -Compress) + "`n")

        try {
            $deadBackend = [string](Get-PqValue $WorkerState 'launchBackend' '')
            $deadSid = ([string](Get-PqValue $WorkerState 'sessionId' '')).Trim()
            if ($deadBackend -ceq 'filedoHost' -and $deadSid -and (Test-SzaFunction Stop-SzaFileDoSession)) {
                $deadExe = ([string](Get-PqValue $WorkerState 'filedoExe' '')).Trim()
                $null = Stop-SzaFileDoSession -SessionId $deadSid -Grace '1s' -FileDoPath $deadExe
            }
        }
        catch { }
        try {
            if ($repo -and $ticket -and (Test-SzaFunction Remove-PqResources)) {
                $null = Remove-PqResources -RepoKey $repo -TicketId $ticket -PassId $pass
            }
        }
        catch { }

        $orphanLog = Open-PqLog -Writer "w$Slot" -Run $run
        try {
            $null = Write-PqEvent -Log $orphanLog -Ev 'pass.end' -Run $run -Repo $repo -Id $ticket -Pass $pass -Worker $Slot -Agent $agent -Model $model -D ([ordered]@{
                exit = -1
                outcome = 'orphaned'
                statusBefore = $orphanRow.statusBefore
                moved = $false
                elapsed = $elapsedSec
            })
        }
        finally {
            Close-PqLog -Log $orphanLog
        }
        Write-Host "reclaimed dead worker $Slot file holding $repo`:$ticket - appended runs.jsonl row and pass.end (orphaned)" -ForegroundColor Yellow
    }
    catch {
        Write-Host "failed to record orphaned pass on dead worker $Slot reclamation: $($_.Exception.Message)" -ForegroundColor Red
    }
}

# Reclaim and remove dead worker-<k>.json files that no live worker will reclaim (slot above maxWorkers, or dead
# longer than StaleHours). Live workers are never touched. Call under Invoke-PqStateLock.
function Remove-PqStaleWorkerFiles {
    param(
        [Parameter(Mandatory)]$Registry,
        [double]$StaleHours = 24
    )
    $removed = [Collections.Generic.List[int]]::new()
    $root = Get-PqRoot
    $runDir = Join-Path $root 'run'
    if (-not [IO.Directory]::Exists($runDir)) { return [int[]]@() } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
    $max = [Math]::Max(1, [int](Get-PqValue $Registry 'maxWorkers' 1))
    $nowUtc = [DateTimeOffset]::UtcNow
    foreach ($wfi in @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'worker-*.json' -IncludeHidden)) {
        $wf = $wfi.FullName
        $fn = [IO.Path]::GetFileNameWithoutExtension($wf)
        if ($fn -cnotmatch '^worker-(\d+)$') { continue }
        $k = [int]$Matches[1]
        $st = Read-PqState $wf
        if (Test-PqStateOwner $st) { continue }
        $isStale = ($k -gt $max)
        if (-not $isStale) {
            $stampRaw = [string](Get-PqValue $st 'seen' '')
            if (-not $stampRaw) { $stampRaw = [string](Get-PqValue $st 'since' '') }
            $stampDt = [DateTimeOffset]::MinValue
            if ($stampRaw -and [DateTimeOffset]::TryParse($stampRaw, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$stampDt)) {
                if (($nowUtc - $stampDt.ToUniversalTime()).TotalHours -ge $StaleHours) { $isStale = $true }
            }
            else {
                try {
                    if (($nowUtc - [DateTimeOffset]($wfi.LastWriteTimeUtc)).TotalHours -ge $StaleHours) { $isStale = $true }
                } catch { }
            }
        }
        if ($isStale) {
            if ($null -ne $st -and $st.ticket) {
                Reclaim-PqDeadWorker -WorkerState $st -Slot $k -Root $root
            }
            Remove-SzaFileDoItem -Path $wf -Permanent -NoUndo -IgnoreErrors
            $removed.Add($k)
        }
    }
    return [int[]]@($removed)
}

function Get-PqWorkerSlot($Registry, [string]$PinnedRepo = '', [switch]$StrictRepo) {
    Invoke-PqStateLock {
        $root = Get-PqRoot
        $runDir = Join-Path $root 'run'
        New-SzaFileDoDirectory -Path $runDir -Permanent
        $null = Remove-PqStaleWorkerFiles -Registry $Registry
        $max = [Math]::Max(1, [int](Get-PqValue $Registry 'maxWorkers' 1))
        for ($k = 1; $k -le $max; $k++) {
            $wf = Join-Path $runDir "worker-$k.json"
            $st = Read-PqState $wf
            if (-not (Test-PqStateOwner $st)) {
                if ($null -ne $st -and $st.ticket) {
                    Reclaim-PqDeadWorker -WorkerState $st -Slot $k -Root $root
                }
                Set-PqWorkerState -Slot $k -PinnedRepo $PinnedRepo -StrictRepo ([bool]$StrictRepo)
                return $k
            }
        }
        return $null
    }
}

function Get-PqWorkerMemoryMb {
    $proc = $null
    try {
        $proc = [Diagnostics.Process]::GetCurrentProcess() # native-guard: self-process telemetry polled on heartbeats; avoids spawning filedo or reopening engine serve
        $proc.Refresh()
        return [Math]::Round([double]$proc.PrivateMemorySize64 / 1MB, 1)
    }
    catch {
        return $null
    }
    finally {
        if ($null -ne $proc) { $proc.Dispose() }
    }
}

function Get-PqWorkerMemorySnapshot {
    param(
        [string]$Root = '',
        [switch]$IncludeLive
    )
    if (-not $Root) { $Root = Get-PqRoot }
    $runDir = Join-Path $Root 'run'
    if (-not [IO.Directory]::Exists($runDir)) { return @() } # native-guard: read-only helper matches Get-PqOccupiedRepos / Remove-PqStaleWorkerFiles
    $nowUtc = [DateTimeOffset]::UtcNow
    $rows = [Collections.Generic.List[object]]::new()
    foreach ($wfi in @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'worker-*.json' -IncludeHidden)) {
        if ($wfi.Name -notmatch '^worker-(\d+)\.json$') { continue }
        $slotNum = [int]$Matches[1]
        $st = Read-PqState $wfi.FullName
        if ($null -eq $st) { continue }
        $wpid = [int](Get-PqValue $st 'pid' 0)
        $startedAt = [string](Get-PqValue $st 'startedAt' '')
        if ($wpid -le 0) { continue }
        $liveRec = $null
        if ($IncludeLive) {
            try {
                $found = @(Get-SzaFileDoProcesses -ProcessId $wpid -Details)
                if ($found.Count -eq 0) { continue }
                $cand = $found[0]
                if ($startedAt) {
                    if ($cand.ExactStartTime -and $cand.StartedAtUtc.ToString('o') -cne $startedAt) { continue }
                    if (-not $cand.ExactStartTime -and $null -ne $cand.StartedAtUtc) {
                        $expectedUtc = [DateTimeOffset]::Parse($startedAt, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
                        if ([Math]::Abs(($cand.StartedAtUtc - $expectedUtc).TotalSeconds) -ge 2) { continue }
                    }
                }
                $liveRec = $cand
            }
            catch { continue }
        }
        elseif (-not (Test-PqProcessAlive $wpid $startedAt)) {
            continue
        }
        $ageMinutes = $null
        $ageBasis = if ($startedAt) { $startedAt } else { [string](Get-PqValue $st 'since' '') }
        if ($ageBasis) {
            $parsedAge = [DateTimeOffset]::MinValue
            if ([DateTimeOffset]::TryParse($ageBasis, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsedAge)) {
                $ageMinutes = [Math]::Round([Math]::Max(0.0, ($nowUtc - $parsedAge.ToUniversalTime()).TotalMinutes), 1)
            }
        }
        $privRaw = Get-PqValue $st 'privateMb' $null
        $privMb = if ($null -ne $privRaw) { [Math]::Round([double]$privRaw, 1) } else { $null }
        $livePrivMb = if ($null -ne $liveRec -and $null -ne $liveRec.PrivateBytes) { [Math]::Round([double]$liveRec.PrivateBytes / 1MB, 1) } else { $null }
        $liveWsMb = if ($null -ne $liveRec -and $null -ne $liveRec.WorkingSetBytes) { [Math]::Round([double]$liveRec.WorkingSetBytes / 1MB, 1) } else { $null }
        $rows.Add([pscustomobject]@{
            slot             = $slotNum
            pid              = $wpid
            repository       = (Get-PqValue $st 'repository' $null)
            ticket           = (Get-PqValue $st 'ticket' $null)
            startedAt        = $startedAt
            since            = [string](Get-PqValue $st 'since' '')
            seen             = [string](Get-PqValue $st 'seen' '')
            ageMinutes       = $ageMinutes
            privateMb        = $privMb
            livePrivateMb    = $livePrivMb
            liveWorkingSetMb = $liveWsMb
        })
    }
    return @($rows | Sort-Object -Property slot)
}

function Invoke-PqTurnMemoryTrim {
    param(
        [hashtable]$PickerCache = $null,
        [hashtable]$RankSnapshots = $null,
        [switch]$NoCollect
    )
    if ($null -ne $PickerCache) { try { $PickerCache.Clear() } catch { } }
    if ($null -ne $RankSnapshots) { try { $RankSnapshots.Clear() } catch { } }
    try {
        if (Test-SzaFunction Clear-SzaFileDoTextCache) { Clear-SzaFileDoTextCache }
        else { $global:SzaFileDoTextStore = $null }
    }
    catch { }
    try {
        if (Test-SzaFunction Reset-PqPreflightCache) { Reset-PqPreflightCache }
        else {
            $jc = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaSpecCatalogJsonlCache')
            if ($null -ne $jc) { $jc.Clear() }
            $global:SzaProfileAppCache = $null
        }
    }
    catch { }
    if (-not $NoCollect) {
        try {
            [Runtime.GCSettings]::LargeObjectHeapCompactionMode = [Runtime.GCLargeObjectHeapCompactionMode]::CompactOnce
            [GC]::Collect(2, [GCCollectionMode]::Aggressive, $true, $true)
        }
        catch { }
    }
}

function Update-PqWorkerSeen([int]$Slot) {
    Invoke-PqStateLock {
        $root = Get-PqRoot
        $runDir = Join-Path $root 'run'
        $wf = Join-Path $runDir "worker-$Slot.json"
        if ([IO.File]::Exists($wf)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
            $state = Read-PqState $wf
            if ($null -ne $state -and (Test-PqStateOwner $state)) {
                $now = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
                if ($state.PSObject.Properties['seen']) {
                    $state.seen = $now
                } else {
                    $state | Add-Member -NotePropertyName 'seen' -NotePropertyValue $now
                }
                $privMb = Get-PqWorkerMemoryMb
                if ($null -ne $privMb) {
                    $state | Add-Member -NotePropertyName 'privateMb' -NotePropertyValue $privMb -Force
                }
                $tmp = "$wf.$PID.tmp"
                Set-SzaFileDoText -Path $tmp -Content ($state | ConvertTo-Json -Compress) -Bom -Replace
                Move-PqStateFile -TempPath $tmp -TargetPath $wf
            }
        }
    }
}

function Set-PqWorkerState([int]$Slot, [string]$Repo = $null, [string]$Ticket = $null, [string]$Title = $null, [string]$Agent = $null, [string]$Carry = $null, [string]$CarryAgent = $null, [string]$WaitAgent = $null, [string[]]$WaitAgents = @(), [string]$WaitSince = $null, [string[]]$Domains = @(), [string[]]$BuildDomains = @(), [string]$DomainMode = '', [string]$PinnedRepo = $null, [Nullable[bool]]$StrictRepo = $null, [string]$WorkMode = $null) {
    $hasPinnedParam = $PSBoundParameters.ContainsKey('PinnedRepo')
    $hasStrictParam = $PSBoundParameters.ContainsKey('StrictRepo')
    Invoke-PqStateLock {
        $root = Get-PqRoot
        $runDir = Join-Path $root 'run'
        New-SzaFileDoDirectory -Path $runDir -Permanent
        $wf = Join-Path $runDir "worker-$Slot.json"
        $effPinned = ''
        $effStrict = $false
        if ($hasPinnedParam) {
            $effPinned = [string]$PinnedRepo
            $effStrict = if ($hasStrictParam -and $null -ne $StrictRepo) { [bool]$StrictRepo } else { $false }
        }
        else {
            $existing = Read-PqState $wf
            if ($null -ne $existing -and [int](Get-PqValue $existing 'pid' 0) -eq $PID -and (Test-PqStateOwner $existing)) {
                $effPinned = [string](Get-PqValue $existing 'pinnedRepo' '')
                $effStrict = if ($hasStrictParam -and $null -ne $StrictRepo) { [bool]$StrictRepo } else { [bool](Get-PqValue $existing 'strictRepo' $false) }
            }
        }
        $now = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        $obj = [ordered]@{
            pid = $PID
            startedAt = (Get-SzaFileDoProcessStart -ProcessId $PID).Utc.ToString('o')
            repository = $Repo
            ticket = $Ticket
            title = $Title
            agent = $Agent
            since = $now
            seen = $now
            dirtySpool = $true
        }
        if ($effPinned) {
            $effMode = if ($WorkMode) {
                $WorkMode
            }
            elseif ($Repo) {
                if ($effStrict -or $Repo -ieq $effPinned) { 'pinned' } else { 'fallback' }
            }
            else {
                'idle'
            }
            $obj.pinnedRepo = $effPinned
            $obj.strictRepo = [bool]$effStrict
            $obj.workMode = $effMode
        }
        $privMb = Get-PqWorkerMemoryMb
        if ($null -ne $privMb) { $obj.privateMb = $privMb }
        # TASK-FLOW 0.89 section 64 item D: the code this pass may change. Without the fields a reader takes all of it as held.
        if ($DomainMode) {
            $obj.domains = [string[]]@($Domains)
            $obj.buildDomains = [string[]]@($BuildDomains)
            $obj.domainMode = $DomainMode
        }
        # Rule 47 drain (S0082): a worker between two passes of a drained ticket says which, so another worker does
        # not honour the stop over it while the carry goes on.
        if ($Carry) { $obj.drainCarry = $Carry; $obj.carryAgent = $CarryAgent }
        $cleanWait = @(@($WaitAgents) | Where-Object { $_ } | Select-Object -Unique)
        $wAgent = if ($WaitAgent) { $WaitAgent } elseif ($cleanWait.Count -gt 0) { [string]$cleanWait[0] } else { '' }
        if ($wAgent) {
            $obj.waitAgent = $wAgent
            $obj.waitAgents = if ($cleanWait.Count -gt 0) { [string[]]$cleanWait } else { [string[]]@($wAgent) }
            $obj.waitSince = if ($WaitSince) { $WaitSince } else { $now }
        }
        $tmp = "$wf.$PID.tmp"
        Set-SzaFileDoText -Path $tmp -Content ($obj | ConvertTo-Json -Compress) -Bom -Replace
        Move-PqStateFile -TempPath $tmp -TargetPath $wf
    }
}

# What the recovery of a dead worker needs of the pass in flight (TASK-FLOW 0.51 item C), added to this process's own
# worker state when the pass starts. Set-PqWorkerState rewrites the whole state, so the next assignment drops it.
# Additive sessionHost metadata (TASK-FLOW 0.97 section 72) can be updated separately from OnTick without clobbering
# run, pass, passSince, statusBefore, or model.
function Set-PqWorkerPass(
    [int]$Slot,
    [string]$Run = '',
    [string]$Pass = '',
    [string]$StatusBefore = '',
    [string]$Model = '',
    [string]$SessionId = '',
    [string]$SessionLogPath = '',
    [string]$LaunchBackend = '',
    [string]$FileDoExe = '',
    [string]$FallbackReason = ''
) {
    $bound = $PSBoundParameters
    Invoke-PqStateLock {
        $wf = Join-Path (Join-Path (Get-PqRoot) 'run') "worker-$Slot.json"
        $state = Read-PqState $wf
        if ($null -eq $state -or (Get-PqValue $state 'pid' 0) -ne $PID) { return }
        $facts = [ordered]@{}
        if ($bound.ContainsKey('Run') -or $bound.ContainsKey('Pass') -or $bound.ContainsKey('StatusBefore') -or $bound.ContainsKey('Model')) {
            $facts.run = $Run
            $facts.pass = $Pass
            $facts.passSince = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
            $facts.statusBefore = $StatusBefore
            $facts.model = $Model
        }
        if ($bound.ContainsKey('SessionId') -and $SessionId) { $facts.sessionId = $SessionId }
        if ($bound.ContainsKey('SessionLogPath') -and $SessionLogPath) { $facts.sessionLogPath = $SessionLogPath }
        if ($bound.ContainsKey('LaunchBackend') -and $LaunchBackend) { $facts.launchBackend = $LaunchBackend }
        if ($bound.ContainsKey('FileDoExe') -and $FileDoExe) { $facts.filedoExe = $FileDoExe }
        if ($bound.ContainsKey('FallbackReason') -and $FallbackReason) { $facts.fallbackReason = $FallbackReason }
        if ($facts.Count -eq 0) { return }
        foreach ($k in $facts.Keys) { $state | Add-Member -NotePropertyName $k -NotePropertyValue $facts[$k] -Force }
        $tmp = "$wf.$PID.tmp"
        Set-SzaFileDoText -Path $tmp -Content ($state | ConvertTo-Json -Compress) -Bom -Replace
        Move-PqStateFile -TempPath $tmp -TargetPath $wf
    }
}

# Reads the running pass's active-child record (<TempDir>/active-child.<instance>.json, else <RunsDir>/child-<instance>.json).
function Read-PqActiveChildInfo {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$Instance,
        [string]$TicketId = '',
        $Paths = $null
    )
    try {
        if ($null -eq $Paths) { $Paths = Get-PqRepoPaths -RepoPath $RepoPath }
        $candidates = @(
            (Join-Path $Paths.TempDir "active-child.$Instance.json"),
            (Join-Path $Paths.RunsDir "child-$Instance.json")
        )
        foreach ($file in $candidates) {
            if (-not $file -or -not [IO.File]::Exists($file)) { continue } # native-guard: polled by OnTick / message
            $rec = Read-PqState $file
            if ($null -eq $rec) { continue }
            $recTicket = [string](Get-PqValue $rec 'ticket' '')
            if ($TicketId -and $recTicket -and $recTicket -cne $TicketId) { continue }
            return [pscustomobject]@{
                launchBackend  = [string](Get-PqValue $rec 'launchBackend' '')
                sessionId      = [string](Get-PqValue $rec 'sessionId' '')
                sessionLogPath = [string](Get-PqValue $rec 'sessionLogPath' '')
                filedoExe      = [string](Get-PqValue $rec 'filedoExe' '')
                fallbackReason = [string](Get-PqValue $rec 'fallbackReason' '')
                ticket         = $recTicket
                runnerPid      = [int](Get-PqValue $rec 'runnerPid' 0)
            }
        }
    }
    catch { }
    return $null
}

function Format-PqLaunchBackendLine {
    param(
        [string]$LaunchBackend = '',
        [string]$SessionId = '',
        [string]$FallbackReason = ''
    )
    if ($LaunchBackend -ceq 'filedoHost') {
        return 'launch backend: filedoHost' + $(if ($SessionId) { " (session=$SessionId)" } else { '' })
    }
    if ($LaunchBackend -ceq 'direct') {
        return 'launch backend: direct' + $(if ($FallbackReason) { " (fallback: $FallbackReason)" } else { '' })
    }
    return ''
}

# Rule 58, TASK-FLOW 0.51 item E: what the log last said under a key, shared by the workers and kept across restarts in
# run\<Record>.json, so an unchanged result is not written again. Request-PqSay is $true when -Signature is news and
# remembers it; with -Prefix a remembered signature that begins with -Signature is not news. Clear-PqSaid forgets the key
# and returns what was remembered, or $null. The newest 500 keys are kept. A record that cannot be read or written says
# every result: one told twice is better than one never told.
function Read-PqSaid([string]$File) {
    $map = [ordered]@{}
    if ([IO.File]::Exists($File)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
        $state = Read-PqState $File
        if ($null -ne $state) { foreach ($p in $state.PSObject.Properties) { $map[$p.Name] = [string]$p.Value } }
    }
    return $map
}
function Write-PqSaid([string]$File, $Map) {
    New-SzaFileDoDirectory -Path (Split-Path -Parent $File) -Permanent
    while ($Map.Count -gt 500) { $Map.RemoveAt(0) }
    $tmp = "$File.$PID.tmp"
    Set-SzaFileDoText -Path $tmp -Content (ConvertTo-Json -InputObject $Map -Compress) -Replace
    Move-PqStateFile -TempPath $tmp -TargetPath $File
}
function Request-PqSay([string]$Record, [string]$Key, [string]$Signature, [switch]$Prefix) {
    try {
        return [bool](Invoke-PqStateLock {
                $file = Join-Path (Join-Path (Get-PqRoot) 'run') "$Record.json"
                $map = Read-PqSaid $file
                if ($map.Contains($Key)) {
                    $old = [string]$map[$Key]
                    if ($old -ceq $Signature -or ($Prefix -and $old.StartsWith($Signature, [StringComparison]::Ordinal))) { return $false }
                    $map.Remove($Key)
                }
                $map[$Key] = $Signature
                Write-PqSaid $file $map
                return $true
            })
    }
    catch { return $true }
}
function Clear-PqSaid([string]$Record, [string]$Key) {
    try {
        return (Invoke-PqStateLock {
                $file = Join-Path (Join-Path (Get-PqRoot) 'run') "$Record.json"
                $map = Read-PqSaid $file
                if (-not $map.Contains($Key)) { return $null }
                $old = [string]$map[$Key]
                $map.Remove($Key)
                Write-PqSaid $file $map
                return $old
            })
    }
    catch { return $null }
}

# The two events that end a blocker's hold on a ticket, written once however many workers saw it: only when the log
# last said the ticket was blocked.
function Write-PqUnblocked {
    param($Log, [string]$Run, [string]$Repo, [string]$Id, [int]$Worker)
    $key = "$Repo`:$Id"
    $said = Clear-PqSaid 'xrepo-said' $key
    if (-not $said) { return $false }
    $blocker = ($said -split '\|')[0]
    $null = Write-PqEvent -Log $Log -Ev 'xrepo.resolve' -Run $Run -Repo $Repo -Id $Id -Worker $Worker -D ([ordered]@{ blocked = $key; blocker = $blocker; state = 'released' })
    $null = Write-PqEvent -Log $Log -Ev 'ticket.unblocked' -Run $Run -Repo $Repo -Id $Id -Worker $Worker -D ([ordered]@{ blocker = $blocker })
    return $true
}

# What makes a blocked ticket's result a new one (rule 58): the blocker, its state and status, and with a chain the
# root, its status and what became of the lift. -Head is the part a look without the chain knows.
function Get-PqXrepoSignature($D, [switch]$Head) {
    $names = @('blocker', 'state', 'blockerStatus')
    if (-not $Head) { $names += @('root', 'rootStatus', 'lift', 'liftWhy') }
    return ((@($names | ForEach-Object { [string](Get-PqValue $D $_ '') }) -join '|') + '|')
}

# pass.beat is written at most once per five minutes of one pass (TASK-FLOW 0.51, EVENTS 3.4); the worker's `seen`
# stamp is still refreshed at every beat of the loop. -State is a hashtable of the pass.
$script:PqBeatSeconds = 300
function Test-PqBeatDue([hashtable]$State, [double]$Elapsed) {
    if ($State.ContainsKey('last') -and ($Elapsed - $State.last) -lt $script:PqBeatSeconds) { return $false }
    $State.last = $Elapsed
    return $true
}

# Reserve the repository and ticket together with the worker state. Ranking is only a snapshot: another
# worker can choose the same candidate before either has published its assignment.
# Rule 61: what the loop remembers of an occupancy it reported, so the `repo.free` that ends it carries the same
# `by` and `holderKind`, the seconds it lasted as `age`, and its start as `since`.
function New-PqOccupancyMark($Occ, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow) {
    return @{ by = [string](Get-PqValue $Occ 'by' 'transcript'); holderKind = [string](Get-PqValue $Occ 'holderKind' 'unknown'); since = $Now }
}
function Get-PqRepoFreeData($Mark, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow) {
    $since = [DateTimeOffset](Get-PqValue $Mark 'since' $Now)
    return [ordered]@{
        by = [string](Get-PqValue $Mark 'by' 'transcript'); holderKind = [string](Get-PqValue $Mark 'holderKind' 'unknown')
        age = [int][Math]::Max(0, [Math]::Floor(($Now - $since).TotalSeconds)); since = $since.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
}

# Why the last Request-PqWorkerAssignment of this process refused (rule 62's `dispatch.skip` reasons): `leased` when
# another worker holds the ticket, `maxWorkers` when the repository's or the provider's cap is full, `domainConflict`
# when a worker of the repository holds the code the ticket would change (section 64, domain mode), '' when the
# worker's own slot was lost (nothing to report: the worker is ending).
$script:PqAssignmentWhy = ''
# The conflict the last request met (Get-PqDomainConflict), $null without one. In log-only mode the request is granted
# all the same and the caller logs it.
$script:PqAssignmentConflict = $null
# A cap refusal is retried every 5 s; its `dispatch.skip` is written at most once a minute per repository, ticket and why.
$script:PqSkipSaid = @{}
function Test-PqSkipDue([string]$Key, [DateTime]$Now = [DateTime]::UtcNow, [int]$Seconds = 60) {
    if ($script:PqSkipSaid.ContainsKey($Key) -and ($Now - $script:PqSkipSaid[$Key]).TotalSeconds -lt $Seconds) { return $false }
    $script:PqSkipSaid[$Key] = $Now
    return $true
}
function Request-PqWorkerAssignment {
    # -Claim is the ticket's Get-PqTicketDomainClaim, resolved before the state lock is taken; without one the request is
    # exclusive. A coding pass of a runtime without the hook guard (no -HookEnforced) cannot be held inside its domains,
    # so it claims all of the code: it starts alone and nothing starts beside it.
    param(
        [int]$Slot,
        $Repo,
        [string]$Ticket,
        [string]$Title,
        [string]$Agent,
        [int]$AgentMax = 1,
        $Claim = $null,
        [switch]$HookEnforced,
        [AllowNull()]$AgentRecord = $null,
        [AllowNull()]$HostSessions = $null
    )
    $script:PqAssignmentWhy = ''
    $script:PqAssignmentConflict = $null
    if ($null -eq $Claim -or ($Claim.domainMode -ceq 'disjoint' -and -not $HookEnforced)) { $Claim = New-PqDomainClaim }
    # Query FileDO host sessions BEFORE entering the state lock (never spawn a child process under the lock).
    $agentProfile = if (Test-SzaFunction Get-PqAgentSessionHostProfile) { Get-PqAgentSessionHostProfile $AgentRecord } else { '' }
    $liveHostSessions = @()
    if ($agentProfile) {
        if ($PSBoundParameters.ContainsKey('HostSessions') -and $null -ne $HostSessions) {
            $liveHostSessions = @(@($HostSessions) | Where-Object { -not (Test-SzaFunction Test-PqHostSessionLive) -or (Test-PqHostSessionLive $_) })
        }
        elseif (Test-SzaFunction Get-PqLiveHostSessions) {
            $agentExe = if (Test-SzaFunction Get-PqAgentSessionHostFileDoPath) { Get-PqAgentSessionHostFileDoPath $AgentRecord } else { '' }
            $liveHostSessions = @(Get-PqLiveHostSessions -FileDoPath $agentExe)
        }
    }
    Invoke-PqStateLock {
        $runDir = Join-Path (Get-PqRoot) 'run'
        $own = Read-PqState (Join-Path $runDir "worker-$Slot.json")
        if ($null -eq $own -or [int](Get-PqValue $own 'pid' 0) -ne $PID -or -not (Test-PqStateOwner $own)) { return $false }
        $key = [string]$Repo.key
        $limit = Get-PqRepoWorkerLimit $Repo
        $active = [Collections.Generic.List[object]]::new()
        $workerSessionIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $agentUnmatchedTickets = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $count = 0
        $agentCount = 0
        foreach ($file in @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'worker-*.json' -IncludeHidden | ForEach-Object { $_.FullName })) {
            $state = Read-PqState $file
            if (-not (Test-PqStateOwner $state)) { continue }
            $wSid = ([string](Get-PqValue $state 'sessionId' '')).Trim()
            if ($wSid) { [void]$workerSessionIds.Add($wSid) }
            $wTk = [string](Get-PqValue $state 'ticket' '')
            if ((Get-PqValue $state 'agent') -ceq $Agent) {
                $agentCount++
                if ($wTk -and -not $wSid) { [void]$agentUnmatchedTickets.Add($wTk) }
            }
            if ((Get-PqValue $state 'repository') -cne $key) { continue }
            if ($wTk -ceq $Ticket) { $script:PqAssignmentWhy = 'leased'; return $false }
            $count++
            $active.Add((ConvertTo-PqActiveDomainClaim $state $(if ([IO.Path]::GetFileNameWithoutExtension($file) -match '^worker-(\d+)$') { [int]$Matches[1] } else { 0 })))
        }
        if ($agentProfile -and $liveHostSessions.Count -gt 0) {
            foreach ($hs in $liveHostSessions) {
                if (([string](Get-PqValue $hs 'profile' '')).Trim() -cne $agentProfile) { continue }
                $hsId = ([string](Get-PqValue $hs 'id' '')).Trim()
                if (-not $hsId -or $workerSessionIds.Contains($hsId)) { continue }
                $matchedTk = ''
                if (Test-SzaFunction Test-PqHostSessionMatchesTicket) {
                    foreach ($utk in @($agentUnmatchedTickets)) {
                        if (Test-PqHostSessionMatchesTicket $hs $utk) { $matchedTk = $utk; break }
                    }
                }
                [void]$workerSessionIds.Add($hsId)
                if ($matchedTk) {
                    [void]$agentUnmatchedTickets.Remove($matchedTk)
                    continue
                }
                $agentCount++
            }
        }
        if ($count -ge $limit -or $agentCount -ge $AgentMax) { $script:PqAssignmentWhy = 'maxWorkers'; return $false }
        $conflict = Get-PqDomainConflict -Claim $Claim -Active $active
        if ($null -ne $conflict) {
            $script:PqAssignmentConflict = $conflict
            if ((Get-PqRepoConcurrencyMode $Repo) -ceq 'domain') { $script:PqAssignmentWhy = 'domainConflict'; return $false }
        }
        Set-PqWorkerState -Slot $Slot -Repo $key -Ticket $Ticket -Title $Title -Agent $Agent -Domains $Claim.domains -BuildDomains $Claim.buildDomains -DomainMode $Claim.domainMode
        return $true
    }
}

function Remove-PqWorkerState([int]$Slot) {
    Invoke-PqStateLock {
        $root = Get-PqRoot
        $wf = Join-Path (Join-Path $root 'run') "worker-$Slot.json"
        if ((Get-PqValue (Read-PqState $wf) 'pid' 0) -eq $PID) {
            Remove-SzaFileDoItem -Path $wf -Permanent -NoUndo -IgnoreErrors
        }
    }
}

function Lock-PqRepo([string]$RepoKey) {
    Invoke-PqStateLock {
        $root = Get-PqRoot
        $runDir = Join-Path $root 'run'
        New-SzaFileDoDirectory -Path $runDir -Permanent
        $lf = Join-Path $runDir "repo-$RepoKey.lock"
        if (Test-PqStateOwner (Read-PqState $lf)) { return $null }
        $obj = [ordered]@{
            pid = $PID
            startedAt = (Get-SzaFileDoProcessStart -ProcessId $PID).Utc.ToString('o')
            since = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        }
        $tmp = "$lf.$PID.tmp"
        Set-SzaFileDoText -Path $tmp -Content ($obj | ConvertTo-Json -Compress) -Bom -Replace
        Move-PqStateFile -TempPath $tmp -TargetPath $lf
        return $lf
    }
}

# Records the runner process of the pass on the repository lock this dispatcher holds.
function Set-PqRepoLockPass([string]$LockFile, [int]$PassPid) {
    Invoke-PqStateLock {
        $state = Read-PqState $LockFile
        if ($null -eq $state -or (Get-PqValue $state 'pid' 0) -ne $PID) { return }
        $p = Get-SzaFileDoProcessStart -ProcessId $PassPid
        # A protected process (a reused PID) exposes no start time.
        if ($null -eq $p -or $null -eq $p.Utc) { return }
        $obj = [ordered]@{
            pid = $state.pid
            startedAt = $state.startedAt
            since = $state.since
            passPid = $PassPid
            passStartedAt = $p.Utc.ToString('o')
        }
        $tmp = "$LockFile.$PID.tmp"
        Set-SzaFileDoText -Path $tmp -Content ($obj | ConvertTo-Json -Compress) -Bom -Replace
        Move-PqStateFile -TempPath $tmp -TargetPath $LockFile
    }
}

function Unlock-PqRepo([string]$LockFile) {
    Invoke-PqStateLock {
        if ($LockFile -and (Get-PqValue (Read-PqState $LockFile) 'pid' 0) -eq $PID) {
            Remove-SzaFileDoItem -Path $LockFile -Permanent -NoUndo -IgnoreErrors
        }
    }
}

# A pass child is stripped of the starting agent's session by Remove-PqAgentSessionEnv (picker.ps1), as every other
# repository child is.

# A pass the dispatcher killed never reaches the runner's own finally block, which releases the lease the runner took
# for its child (run-spec-queue.ps1, "Release the lease the child claimed"). The dispatcher started that runner and
# watched it die, so the release is its to make - and only for a lease this pass itself made, whose reason is
# 'run-spec-queue <instance>'. Left alone, the ticket stays leased for the shared liveness window (45 minutes) and the
# rank skips the very ticket the owner just stopped. Returns $true when a lease was released. Never throws.
function Remove-PqKilledPassLease {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$TicketId,
        [Parameter(Mandatory)][string]$Instance,
        [string]$HarnessRoot,
        [string[]]$SessionIds = @()
    )
    $released = $false
    $resolvedHarness = Get-PqHarnessRoot $HarnessRoot
    $allSessions = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($sid in @($SessionIds)) {
        if (-not [string]::IsNullOrWhiteSpace($sid)) { [void]$allSessions.Add([string]$sid) }
    }
    $paths = $null
    try {
        $paths = Get-PqRepoPaths -RepoPath $RepoPath
        $file = Join-Path $paths.LeasesDir "$TicketId.json"
        if ([IO.File]::Exists($file)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
            $lease = ConvertFrom-Json -InputObject (Read-PqTextShared $file)
            if ([string](Get-PqValue $lease 'reason' '') -ceq "run-spec-queue $Instance") {
                $leaseSid = [string](Get-PqValue $lease 'sessionId' '')
                if (-not [string]::IsNullOrWhiteSpace($leaseSid)) { [void]$allSessions.Add($leaseSid) }
                $script = Join-Path $resolvedHarness 'locks\ticket-lease.ps1'
                $r = Invoke-PqRepoChild -RepoPath $RepoPath -Script $script -Arguments @('-Verb', 'Release', '-Id', $TicketId, '-Force') -TimeoutSeconds 60 -ExtraEnv @{ SZA_AGENT_RUNTIME = 'pq-robot'; SZA_QUEUE_INSTANCE = $Instance }
                $released = (-not $r.timedOut -and $r.code -eq 0)
            }
        }
    }
    catch { $released = $false }
    if ($allSessions.Count -gt 0) {
        try {
            $devicesDir = Join-Path (Get-PqRoot) 'devices'
            $hasDeviceLeases = $false
            if ([IO.Directory]::Exists($devicesDir)) { # native-guard: fast check avoids spawning device-lease.ps1 when empty
                foreach ($df in [IO.Directory]::EnumerateFiles($devicesDir, '*.json')) { $hasDeviceLeases = $true; break } # native-guard: fast check avoids spawning device-lease.ps1 when empty
            }
            if ($hasDeviceLeases) {
                $deviceLeaseScript = Join-Path $resolvedHarness 'devices\device-lease.ps1'
                if ([IO.File]::Exists($deviceLeaseScript)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
                    foreach ($sid in @($allSessions)) {
                        $null = Invoke-PqRepoChild -RepoPath $RepoPath -Script $deviceLeaseScript -Arguments @('-Verb', 'Release', '-All', '-OwnerSessionId', $sid, '-Reason', "pq-stop $TicketId") -TimeoutSeconds 60 -ExtraEnv @{ SZA_AGENT_RUNTIME = 'pq-robot'; SZA_QUEUE_INSTANCE = $Instance }
                    }
                }
            }
        }
        catch { }
    }
    if ($null -ne $paths) {
        foreach ($stale in @(
            (Join-Path $paths.RunsDir "child-$Instance.json"),
            (Join-Path $paths.TempDir "active-child.$Instance.json"),
            (Join-Path $paths.RunsDir "halt-$Instance.json")
        )) {
            try {
                if ([IO.File]::Exists($stale)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
                    Remove-SzaFileDoItem -Path $stale -Permanent -NoUndo -IgnoreErrors
                }
            }
            catch { }
        }
    }
    return $released
}

# Effective domain claim stored in worker state and AllowedDomains exported to a pass child (TASK-FLOW 0.89 section 64 item E).
function Get-PqPassDomainExport {
    param(
        [Parameter(Mandatory)]$Repo,
        $Claim = $null,
        [switch]$HookEnforced,
        [switch]$CrossAudit
    )
    $effective = if ($null -eq $Claim -or ($Claim.domainMode -ceq 'disjoint' -and -not $HookEnforced)) { New-PqDomainClaim } else { $Claim }
    [string[]]$allowed = @()
    if (-not $CrossAudit -and (Get-PqRepoConcurrencyMode $Repo) -ceq 'domain' -and $effective.domainMode -ceq 'disjoint') {
        $allowed = [string[]]@(@($effective.domains) | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
    }
    return @{ claim = $effective; allowedDomains = $allowed }
}

# Build the `d` payload of a `domain.drift` event from a runner journal row's `domainDrift` object (EVENTS.md section 27).
function Get-PqDomainDriftEventData {
    param(
        [Parameter(Mandatory)][string]$RepoKey,
        [Parameter(Mandatory)][string]$TicketId,
        $DomainDrift
    )
    if ($null -eq $DomainDrift) { return $null }
    return [ordered]@{
        repo           = $RepoKey
        id             = $TicketId
        mode           = [string](Get-PqValue $DomainDrift 'mode' '')
        allowedDomains = [string[]]@(@(Get-PqValue $DomainDrift 'allowedDomains' @()) | ForEach-Object { [string]$_ } | Where-Object { $_ })
        touchedDomains = [string[]]@(@(Get-PqValue $DomainDrift 'touchedDomains' @()) | ForEach-Object { [string]$_ } | Where-Object { $_ })
        paths          = [string[]]@(@(Get-PqValue $DomainDrift 'paths' @()) | ForEach-Object { [string]$_ } | Where-Object { $_ })
        requeued       = [bool](Get-PqValue $DomainDrift 'requeued' $false)
    }
}

function Invoke-PqPassChild {
    param(
        [Parameter(Mandatory)][string]$Script,
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$TicketId,
        [string]$TicketTitle = '',
        [string]$Instance = 'pq1',
        [Parameter(Mandatory)][string]$PermissionMode,
        # Called once the child runs, with its pid and its launch line (the runner script and its arguments).
        [scriptblock]$OnStarted,
        # The agent of the pass, when it is not claude (Get-PqAgentPassArgs): it carries its own -ModelPolicy.
        [string[]]$AgentArgs = @(),
        # Called about every three seconds while the pass runs (the loop reads the session the pass runs under from it).
        [scriptblock]$OnTick,
        # Called about every second; returns the stop that applies to this pass (Get-PqApplicableStop) or $null. Without
        # it only the whole-portfolio STOP is read, as before levels existed.
        [scriptblock]$StopWatcher,
        # Called about once a minute on the beat loop; refreshes the worker's seen timestamp and writes pass.beat when due.
        [scriptblock]$OnBeat,
        # Print what the agent does while the pass runs (console.ps1, the built-in `pq tail`): 'claude' reads the session
        # transcript (the z.ai agent is the same CLI), 'codex' the rollout file Codex writes, 'agy' the Antigravity CLI
        # transcript_full.jsonl (gemini, gemini-claude), 'log' tails a live stdout log (muse, mistral), and 'sessionHost'
        # reads live output from the FileDO session host. Empty = no view.
        [ValidateSet('', 'claude', 'codex', 'agy', 'log', 'sessionHost')][string]$Follow = '',
        [ValidateSet('', 'claude', 'codex', 'agy', 'log')][string]$FollowFallback = '',
        [string]$LogPath = '',
        [switch]$Compact,
        [string]$StatusBefore = '',
        [int]$Slot = 0,
        [int]$PassNum = 0,
        # The agent record that took the pass (claude, claude-api, zai, codex, ..). The runner prints it in its banner:
        # a plain claude pass carries no -AgentJson, so without this the runner cannot tell which provider it works for.
        [string]$Agent = '',
        # TASK-FLOW 0.73 section 49 item A: active launch lane context for the runner's brief prompt injection.
        [int]$RouteMax = -1,
        [int]$AgentCeiling = -1,
        [int]$TicketGrade = -1,
        # TASK-FLOW 0.74 section 50 item D: read-only cross-model audit pass metadata.
        [switch]$CrossAudit,
        [string]$ImplAgent = '',
        [string]$ImplModel = '',
        [string]$CrossAuditTrigger = '',
        [int]$CrossAuditBounce = -1,
        [int]$Concurrent = -1,
        # TASK-FLOW 0.89 section 64 item E: concrete allowed code domains for concurrent disjoint passes.
        [string[]]$AllowedDomains = @(),
        # TASK-FLOW 0.91 section 66: the identity under which with-build-permit.ps1 claims a `build` token inside the pass.
        [string]$PermitRepo = '',
        [string]$PermitPass = '',
        # TASK-FLOW 0.97 section 72 item B: optional agent record and polite-halt overrides for sessionInterrupt.
        [AllowNull()]$AgentRecord = $null,
        [string]$HaltMode = '',
        [double]$HaltGraceSeconds = 0,
        [int]$HaltRunnerExitWaitMs = 5000
    )
    # A registry record may spell the drive letter in lower case; the agent CLI would then see an untrusted workspace.
    $RepoPath = ConvertTo-PqFullPath $RepoPath
    $pwsh = Find-SzaFileDoProgram -Name pwsh
    $psi = [Diagnostics.ProcessStartInfo]::new($pwsh)
    $passArgs = @('-NoProfile', '-File', $Script, '-RepoRoot', $RepoPath, '-Ids', $TicketId, '-MaxTickets', '1', '-Instance', $Instance)
    $AgentArgs = @(@($AgentArgs) | Where-Object { $null -ne $_ })
    if ($AgentArgs.Count -gt 0) { $passArgs += $AgentArgs } else { $passArgs += @('-ModelPolicy', 'shape') }
    if ($PermissionMode) { $passArgs += @('-PermissionMode', $PermissionMode) }
    foreach ($a in $passArgs) { $psi.ArgumentList.Add([string]$a) }
    $psi.UseShellExecute = $false
    $psi.WorkingDirectory = $RepoPath
    $psi.Environment['SZA_PROJECT_ROOT'] = $RepoPath
    # A usage limit ends the pass instead of being waited out inside the runner: the worker holds that provider and
    # gives the ticket to the next one of agentOrder (rule 48).
    $psi.Environment['SZA_PQ_EXIT_ON_LIMIT'] = '1'
    # Which provider this pass works for, for the runner's banner only. An environment variable, not a runner parameter, so
    # a runner script that does not know it still starts; one left over from the worker's own environment is dropped.
    if ($Agent) { $psi.Environment['SZA_PQ_AGENT'] = $Agent } else { [void]$psi.Environment.Remove('SZA_PQ_AGENT') }
    if ($RouteMax -ge 0 -and $RouteMax -le 100) { $psi.Environment['SZA_PQ_ROUTE_MAX'] = [string]$RouteMax } else { [void]$psi.Environment.Remove('SZA_PQ_ROUTE_MAX') }
    if ($AgentCeiling -ge 0 -and $AgentCeiling -le 100) { $psi.Environment['SZA_PQ_AGENT_CEILING'] = [string]$AgentCeiling } else { [void]$psi.Environment.Remove('SZA_PQ_AGENT_CEILING') }
    if ($TicketGrade -ge 0 -and $TicketGrade -le 100) { $psi.Environment['SZA_PQ_TICKET_GRADE'] = [string]$TicketGrade } else { [void]$psi.Environment.Remove('SZA_PQ_TICKET_GRADE') }
    if ($CrossAudit) {
        $psi.Environment['SZA_PQ_CROSS_AUDIT'] = '1'
        if ($ImplAgent) { $psi.Environment['SZA_PQ_IMPL_AGENT'] = $ImplAgent } else { [void]$psi.Environment.Remove('SZA_PQ_IMPL_AGENT') }
        if ($ImplModel) { $psi.Environment['SZA_PQ_IMPL_MODEL'] = $ImplModel } else { [void]$psi.Environment.Remove('SZA_PQ_IMPL_MODEL') }
        if ($CrossAuditTrigger) { $psi.Environment['SZA_PQ_CROSS_AUDIT_TRIGGER'] = $CrossAuditTrigger } else { [void]$psi.Environment.Remove('SZA_PQ_CROSS_AUDIT_TRIGGER') }
        if ($CrossAuditBounce -ge 0) { $psi.Environment['SZA_PQ_CROSS_AUDIT_BOUNCE'] = [string]$CrossAuditBounce } else { [void]$psi.Environment.Remove('SZA_PQ_CROSS_AUDIT_BOUNCE') }
    }
    else {
        foreach ($caVar in @('SZA_PQ_CROSS_AUDIT', 'SZA_PQ_IMPL_AGENT', 'SZA_PQ_IMPL_MODEL', 'SZA_PQ_CROSS_AUDIT_TRIGGER', 'SZA_PQ_CROSS_AUDIT_BOUNCE')) {
            [void]$psi.Environment.Remove($caVar)
        }
    }
    if ($Concurrent -eq 1) { $psi.Environment['SZA_PQ_CONCURRENT'] = '1' }
    elseif ($Concurrent -eq 0) { $psi.Environment['SZA_PQ_CONCURRENT'] = '0' }
    else { [void]$psi.Environment.Remove('SZA_PQ_CONCURRENT') }
    [string[]]$cleanAllowedDomains = @(@($AllowedDomains) | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_.Trim() } | Select-Object -Unique)
    if (@($cleanAllowedDomains).Count -gt 0) {
        $psi.Environment['SZA_PASS_ALLOWED_DOMAINS'] = ($cleanAllowedDomains -join ',')
        $psi.Environment['SZA_PASS_DOMAIN_MODE'] = 'disjoint'
    }
    else {
        [void]$psi.Environment.Remove('SZA_PASS_ALLOWED_DOMAINS')
        [void]$psi.Environment.Remove('SZA_PASS_DOMAIN_MODE')
    }
    # One harness copy per pass (S0134): a repository's forwarder reads SZA_HARNESS_ROOT before the plugin cache, so
    # the agent's own ledger and lease calls run the copy this worker and its runner run. Set for the pass child only,
    # never in the user environment: a folder without a profile would then resolve this tree as its project root.
    $psi.Environment['SZA_HARNESS_ROOT'] = (Get-PqHarnessRoot '')
    # The owner is this dispatcher, so its end-of-pass cleanup removes the token of a killed pass. Without a repository
    # key the variables are dropped: an inherited identity must never name another pass.
    if ($PermitRepo) {
        $psi.Environment['SZA_PQ_PERMIT_OWNER_PID'] = [string]$PID
        $psi.Environment['SZA_PQ_PERMIT_REPO'] = $PermitRepo
        # The project key the message hooks and `filedo agents` match a project message against (AGENT-MESSAGES rule 5).
        $psi.Environment['SZA_PROJECT_KEY'] = $PermitRepo
        $psi.Environment['SZA_PQ_PERMIT_ID'] = $TicketId
        $psi.Environment['SZA_PQ_PERMIT_PASS'] = $PermitPass
    }
    else {
        foreach ($permitVar in @('SZA_PQ_PERMIT_OWNER_PID', 'SZA_PQ_PERMIT_REPO', 'SZA_PQ_PERMIT_ID', 'SZA_PQ_PERMIT_PASS', 'SZA_PROJECT_KEY')) { [void]$psi.Environment.Remove($permitVar) }
    }
    if ($Compact) { $psi.Environment['SZA_PQ_COMPACT'] = '1' } else { [void]$psi.Environment.Remove('SZA_PQ_COMPACT') }
    [void]$psi.Environment.Remove('SZA_PROFILE_PATH')
    Remove-PqAgentSessionEnv $psi.Environment
    $proc = $null
    $killed = $false
    $halted = $false
    $haltSignal = ''
    $haltGrace = 0
    $degradedToKill = $false
    $capturedSessionIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $stoppedSessionIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $activeHaltMarkerPath = ''
    try {
        # The pass child shares this console and the agent prints UTF-8 to it. .NET caches the encoding per process: with
        # the OEM one cached here, every FileDO call of the wait loop below (Invoke-SzaFileDoExe saves and restores it)
        # would put the console back to cp866 under the running agent. A process without a console refuses the setting.
        try { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) } catch { }
        $proc = [Diagnostics.Process]::Start($psi)
        if ($OnStarted) { $null = & $OnStarted $proc.Id (@($Script) + $passArgs) }
        # Short waits let PowerShell process Ctrl+C. A cancelled dispatcher must not orphan its runner.
        # The agent CLI prints its answer only when it finishes, so the session transcript is the live source (-Follow);
        # a minute-by-minute line is what stays when nothing was printed from it for a minute.
        $passSw = [Diagnostics.Stopwatch]::StartNew()
        $beatAt = 60
        $stopAt = 0.0
        $tickAt = 0.0
        $followAt = 0.0
        $dirtyAt = 0.0
        $dirtyState = @{}
        $lastLineAt = 0.0
        $follower = $null
        if ($Follow -and (Test-SzaFunction Step-PqPassFollower)) {
            $followMode = if ($Compact) { 'compact' } else { 'raw' }
            try { $follower = New-PqPassFollower -RepoPath $RepoPath -TicketId $TicketId -Since ([DateTime]::Now) -Kind $Follow -LogPath $LogPath -Mode $followMode -Instance $Instance -Slot $Slot -FallbackKind $FollowFallback } catch { $follower = $null }
        }
        $milestoneMon = $null
        if ($Compact -and (Test-SzaFunction New-PqPassMilestoneMonitor)) {
            try { $milestoneMon = New-PqPassMilestoneMonitor -RepoPath $RepoPath -TicketId $TicketId -StatusBefore $StatusBefore } catch { $milestoneMon = $null }
        }
        $titlePart = if ($TicketTitle) { " - $TicketTitle" } else { '' }
        $winPrefix = if ($Slot -gt 0) { "[pq$Slot]" } else { "pass $Instance" }
        $curStage = $StatusBefore
        $curPlanTag = ''
        $setPassTitle = {
            param([string]$St, [string]$Pt)
            $stPart = if ($St) { " ($St$(if ($Pt) { " $Pt" }))" } else { '' }
            try { $host.UI.RawUI.WindowTitle = "$winPrefix $TicketId$stPart$titlePart" } catch { }
        }
        if ($Compact) { & $setPassTitle $curStage $curPlanTag }
        else { try { $host.UI.RawUI.WindowTitle = "pass $Instance $TicketId$titlePart" } catch { } }
        while (-not $proc.WaitForExit(250)) {
            $elapsedNow = $passSw.Elapsed.TotalSeconds
            if ($elapsedNow -ge $followAt) {
                $followAt = $elapsedNow + 2
                if ($null -ne $milestoneMon) {
                    try {
                        $ms = Step-PqPassMilestoneMonitor -State $milestoneMon
                        if ($ms.status) { $curStage = [string]$ms.status }
                        if ($ms.planTag) { $curPlanTag = [string]$ms.planTag }
                        foreach ($ml in @($ms.lines)) {
                            Write-Host ('{0:HH:mm:ss} {1}' -f [DateTime]::Now, $ml) -ForegroundColor Yellow
                            $lastLineAt = $elapsedNow
                        }
                        if ($ms.changed) { & $setPassTitle $curStage $curPlanTag }
                    }
                    catch [Management.Automation.PipelineStoppedException] { throw }
                    catch { $milestoneMon = $null }
                }
                if ($null -ne $follower) {
                    # A view must never fail a pass: whatever goes wrong in it only ends the view.
                    try {
                        foreach ($fl in @(Step-PqPassFollower -State $follower)) {
                            $flColor = if (Test-SzaFunction Get-PqLiveLineColor) { Get-PqLiveLineColor $fl } else { switch ($fl.Substring(0, 1)) { '>' { 'White' } '!' { 'Red' } '(' { 'DarkGray' } default { 'DarkCyan' } } }
                            Write-Host ('{0:HH:mm:ss} {1}' -f [DateTime]::Now, $fl) -ForegroundColor $flColor
                            $lastLineAt = $elapsedNow
                        }
                    }
                    catch [Management.Automation.PipelineStoppedException] { throw }
                    catch { $follower = $null }
                }
            }
            if ($elapsedNow -ge $beatAt) {
                if ($null -eq $follower -or ($elapsedNow - $lastLineAt) -ge 60) {
                    if ($Compact) {
                        $stNote = if ($curStage) { ", stage: $curStage$(if ($curPlanTag) { " $curPlanTag" })" } else { '' }
                        Write-Host ('{0:HH:mm:ss} .. working ({1}{2})' -f [DateTime]::Now, (Format-PqElapsed $elapsedNow), $stNote) -ForegroundColor DarkGray
                    }
                    else {
                        Write-Host ('pass {0} {1}{2} - still running, {3:hh\:mm\:ss} elapsed' -f $Instance, $TicketId, $titlePart, $passSw.Elapsed) -ForegroundColor DarkGray
                    }
                }
                $beatAt += 60
                if ($OnBeat) { try { & $OnBeat ([Math]::Round($elapsedNow, 1)) } catch { } }
            }
            if ($elapsedNow -ge $dirtyAt) {
                $dirtyAt = $elapsedNow + 1
                $null = Step-PqPassDirtyDrain -State $dirtyState -Slot $Slot
                if (Test-SzaFunction Start-PqPreRaterIfNeeded) { $null = Start-PqPreRaterIfNeeded -Throttle }
            }
            if ($OnTick -and $elapsedNow -ge $tickAt) {
                $tickAt = $elapsedNow + 3
                try { $null = & $OnTick } catch { }
            }
            # The stop files are read on a one-second tick (rule 47). Only `halt` and `kill` act on a pass in flight:
            # host-backed passes supporting sessionInterrupt receive a polite turn interrupt and wrap-up message
            # bounded by sessionHost.graceSeconds before stopping the session tree; direct and halt: none passes kill at once.
            if ($elapsedNow -ge $stopAt) {
                $stopAt = $elapsedNow + 1
                $stopLevel = ''
                if ($StopWatcher) { $applicable = & $StopWatcher; if ($null -ne $applicable) { $stopLevel = [string]$applicable.level } }
                else { $stopLevel = [string](Get-PqValue (Read-PqState (Get-PqPath -Kind stop)) 'level' '') }
                if ($stopLevel -cin @('kill', 'halt')) {
                    if (-not (Test-SzaFunction Test-PqAgentSessionInterrupt)) {
                        . (Join-Path $PSScriptRoot 'stop.ps1')
                    }
                    try {
                        $stopPaths = Get-PqRepoPaths -RepoPath $RepoPath
                        $stopLeaseFile = Join-Path $stopPaths.LeasesDir "$TicketId.json"
                        if ([IO.File]::Exists($stopLeaseFile)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
                            $stopLease = ConvertFrom-Json -InputObject (Read-PqTextShared $stopLeaseFile)
                            if ([string](Get-PqValue $stopLease 'reason' '') -ceq "run-spec-queue $Instance") {
                                $stopLeaseSid = [string](Get-PqValue $stopLease 'sessionId' '')
                                if (-not [string]::IsNullOrWhiteSpace($stopLeaseSid)) { [void]$capturedSessionIds.Add($stopLeaseSid) }
                            }
                        }
                    }
                    catch { }
                    $activeSession = Get-PqActiveSessionChild -RepoPath $RepoPath -Instance $Instance -TicketId $TicketId
                    $canSessionInterrupt = if ($HaltMode) { $HaltMode -ceq 'sessionInterrupt' } else { Test-PqAgentSessionInterrupt -AgentRecord $AgentRecord }
                    $graceSec = if ($HaltGraceSeconds -gt 0) { $HaltGraceSeconds } else { [double](Get-PqAgentSessionHostGraceSeconds -AgentRecord $AgentRecord) }
                    if ($stopLevel -ceq 'kill') {
                        if ($null -ne $activeSession) {
                            try { $null = Stop-SzaFileDoSession -SessionId $activeSession.sessionId -Grace '1s' -FileDoPath $activeSession.filedoExe } catch { }
                            [void]$stoppedSessionIds.Add($activeSession.sessionId)
                            [void]$capturedSessionIds.Add($activeSession.sessionId)
                        }
                        $proc.Kill($true)
                        $null = $proc.WaitForExit(10000)
                        $killed = $true
                        $halted = $false
                        $haltSignal = ''
                        $haltGrace = 0
                        $degradedToKill = $true
                        break
                    }
                    elseif ($null -eq $activeSession -or -not $canSessionInterrupt) {
                        # Also covers a stop during runner startup, before its own stop-file reader is ready.
                        if ($null -ne $activeSession) {
                            try { $null = Stop-SzaFileDoSession -SessionId $activeSession.sessionId -Grace '1s' -FileDoPath $activeSession.filedoExe } catch { }
                            [void]$stoppedSessionIds.Add($activeSession.sessionId)
                            [void]$capturedSessionIds.Add($activeSession.sessionId)
                        }
                        $proc.Kill($true)
                        $null = $proc.WaitForExit(10000)
                        $killed = $true
                        $halted = $true
                        $haltSignal = 'none'
                        $haltGrace = 0
                        $degradedToKill = $true
                        break
                    }
                    else {
                        $activeHaltMarkerPath = $activeSession.haltMarkerPath
                        $reqAtStr = [DateTimeOffset]::UtcNow.ToString('o')
                        $writeHaltMarker = {
                            param([string]$Phase, [string]$MessageSentAt = '')
                            try {
                                $hmDir = Split-Path -Parent $activeHaltMarkerPath
                                if ($hmDir -and -not [IO.Directory]::Exists($hmDir)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
                                    New-SzaFileDoDirectory -Path $hmDir -Permanent
                                }
                                $hmObj = [ordered]@{
                                    schema       = 1
                                    sessionId    = $activeSession.sessionId
                                    ticket       = $TicketId
                                    instance     = $Instance
                                    phase        = $Phase
                                    graceSeconds = $graceSec
                                    requestedAt  = $reqAtStr
                                }
                                if ($MessageSentAt) { $hmObj.messageSentAt = $MessageSentAt }
                                Set-SzaFileDoText -Path $activeHaltMarkerPath -Content ($hmObj | ConvertTo-Json -Compress) -Replace
                            }
                            catch { }
                        }
                        & $writeHaltMarker 'interrupting'
                        $intRes = Invoke-SzaFileDoSessionInterrupt -SessionId $activeSession.sessionId -FileDoPath $activeSession.filedoExe
                        $sessionEnded = ($intRes.ok -and $intRes.state -cin @('ended', 'failed')) -or (-not $intRes.ok -and $intRes.reason -cin @('not-found', 'ended'))
                        $interruptFailed = (-not $intRes.ok -and -not $sessionEnded) -or ($intRes.ok -and -not $intRes.supported -and $intRes.state -cnotin @('waiting_input', 'ended', 'failed'))
                        $settled = $false
                        $escalatedToKill = $false
                        $graceSw = $null
                        if ($sessionEnded) {
                            $settled = $true
                            $haltGrace = 0
                        }
                        elseif (-not $interruptFailed) {
                            $wrapMsg = Get-PqPoliteHaltWrapUpMessage -TicketId $TicketId -GraceSeconds $graceSec
                            $msgRes = Send-SzaFileDoSessionMessage -SessionId $activeSession.sessionId -Text $wrapMsg -Sender "pq-halt-$Instance" -FileDoPath $activeSession.filedoExe
                            & $writeHaltMarker 'wrapping' ([DateTimeOffset]::UtcNow.ToString('o'))
                            $graceSw = [Diagnostics.Stopwatch]::StartNew()
                            if (-not $msgRes.ok -and $msgRes.reason -cin @('not-found', 'ended')) {
                                $settled = $true
                                $sessionEnded = $true
                            }
                            else {
                                $wrapStarted = ($msgRes.ok -and $msgRes.state -ceq 'working')
                                $gracePollMs = 250
                                $envPoll = 0
                                if ($env:SZA_SESSION_HOST_POLL_MS -and [int]::TryParse($env:SZA_SESSION_HOST_POLL_MS, [ref]$envPoll) -and $envPoll -ge 10) {
                                    $gracePollMs = [Math]::Min(500, $envPoll)
                                }
                                $statusPolls = 0
                                while ($graceSw.Elapsed.TotalSeconds -lt $graceSec) {
                                    if ($proc.WaitForExit($gracePollMs)) {
                                        $settled = $true
                                        break
                                    }
                                    $recheckLevel = ''
                                    if ($StopWatcher) { $recheck = & $StopWatcher; if ($null -ne $recheck) { $recheckLevel = [string]$recheck.level } }
                                    else { $recheckLevel = [string](Get-PqValue (Read-PqState (Get-PqPath -Kind stop)) 'level' '') }
                                    if ($recheckLevel -ceq 'kill') {
                                        $escalatedToKill = $true
                                        break
                                    }
                                    $stRes = Get-SzaFileDoSessionStatus -SessionId $activeSession.sessionId -FileDoPath $activeSession.filedoExe
                                    $statusPolls++
                                    if ($stRes.ok) {
                                        $st = [string](Get-SzaSessionProp -Object $stRes.session -Name 'state' '')
                                        if ($st -cin @('ended', 'failed')) {
                                            $settled = $true
                                            $sessionEnded = $true
                                            break
                                        }
                                        if ($st -ceq 'working') {
                                            $wrapStarted = $true
                                        }
                                        if ($st -ceq 'waiting_input' -and ($wrapStarted -or $statusPolls -ge 2)) {
                                            $settled = $true
                                            break
                                        }
                                    }
                                    elseif ($stRes.reason -cin @('not-found', 'ended')) {
                                        $settled = $true
                                        $sessionEnded = $true
                                        break
                                    }
                                }
                            }
                        }
                        & $writeHaltMarker 'stopping'
                        if ($escalatedToKill) {
                            try { $null = Stop-SzaFileDoSession -SessionId $activeSession.sessionId -Grace '1s' -FileDoPath $activeSession.filedoExe } catch { }
                            [void]$stoppedSessionIds.Add($activeSession.sessionId)
                            [void]$capturedSessionIds.Add($activeSession.sessionId)
                            if (-not $proc.HasExited) { $proc.Kill($true); $null = $proc.WaitForExit(5000) }
                            $killed = $true
                            $halted = $false
                            $haltSignal = ''
                            $haltGrace = 0
                            $degradedToKill = $true
                        }
                        else {
                            if (-not $sessionEnded) {
                                try { $null = Stop-SzaFileDoSession -SessionId $activeSession.sessionId -Grace '5s' -FileDoPath $activeSession.filedoExe } catch { }
                            }
                            [void]$stoppedSessionIds.Add($activeSession.sessionId)
                            [void]$capturedSessionIds.Add($activeSession.sessionId)
                            if (-not $proc.WaitForExit([Math]::Max(100, $HaltRunnerExitWaitMs))) {
                                if (-not $proc.HasExited) { $proc.Kill($true); $null = $proc.WaitForExit(5000) }
                            }
                            $killed = $true
                            $halted = $true
                            $haltSignal = 'sessionInterrupt'
                            if ($settled) {
                                $degradedToKill = $false
                                $haltGrace = if ($null -ne $graceSw) { [Math]::Round($graceSw.Elapsed.TotalSeconds, 2) } else { 0 }
                            }
                            else {
                                $degradedToKill = $true
                                $haltGrace = if ($null -ne $graceSw) { [Math]::Round($graceSec, 2) } else { 0 }
                            }
                        }
                        break
                    }
                }
            }
        }
        return @{ code = $proc.ExitCode; pid = $proc.Id; killed = $killed; halted = $halted; haltSignal = $haltSignal; haltGrace = $haltGrace; degradedToKill = $degradedToKill; failed = $false; error = '' }
    }
    catch [Management.Automation.PipelineStoppedException] { throw }
    catch {
        $errMsg = Get-PqErrorText $_
        return @{ code = 2; pid = $null; killed = $false; halted = $false; haltSignal = ''; haltGrace = 0; degradedToKill = $false; failed = $true; error = $errMsg }
    }
    finally {
        if ($null -ne $proc) {
            if (-not $proc.HasExited) { $proc.Kill($true); $null = $proc.WaitForExit(10000); $killed = $true }
            $proc.Dispose()
        }
        if ($activeHaltMarkerPath) {
            try {
                if ([IO.File]::Exists($activeHaltMarkerPath)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
                    Remove-SzaFileDoItem -Path $activeHaltMarkerPath -Permanent -NoUndo -IgnoreErrors
                }
            }
            catch { }
        }
        # Covers both ways a pass is cut short: a kill-level stop and an interrupted dispatcher (Ctrl+C).
        if ($killed) {
            try {
                if (-not (Test-SzaFunction Get-PqActiveSessionChild)) {
                    . (Join-Path $PSScriptRoot 'stop.ps1')
                }
                $finTargets = [Collections.Generic.List[object]]::new()
                $finActive = Get-PqActiveSessionChild -RepoPath $RepoPath -Instance $Instance -TicketId $TicketId
                if ($null -ne $finActive -and $finActive.sessionId) {
                    $finTargets.Add(@{ id = [string]$finActive.sessionId; exe = [string]$finActive.filedoExe })
                }
                if ($Slot -gt 0) {
                    $finWf = Join-Path (Join-Path (Get-PqRoot) 'run') "worker-$Slot.json"
                    if ([IO.File]::Exists($finWf)) { # native-guard: cleanup path
                        $finWs = Read-PqState $finWf
                        $finSid = ([string](Get-PqValue $finWs 'sessionId' '')).Trim()
                        $finBackend = [string](Get-PqValue $finWs 'launchBackend' '')
                        if ($finSid -and (-not $finBackend -or $finBackend -ceq 'filedoHost')) {
                            $finTargets.Add(@{ id = $finSid; exe = ([string](Get-PqValue $finWs 'filedoExe' '')).Trim() })
                        }
                    }
                }
                foreach ($ft in $finTargets) {
                    if (-not $stoppedSessionIds.Contains($ft.id)) {
                        try { $null = Stop-SzaFileDoSession -SessionId $ft.id -Grace '1s' -FileDoPath $ft.exe } catch { }
                        [void]$stoppedSessionIds.Add($ft.id)
                    }
                    [void]$capturedSessionIds.Add($ft.id)
                }
            }
            catch { }
            $null = Remove-PqKilledPassLease -RepoPath $RepoPath -TicketId $TicketId -Instance $Instance -SessionIds @($capturedSessionIds)
            if ($PermitRepo -and $TicketId -and (Test-SzaFunction Remove-PqResources)) {
                try { $null = Remove-PqResources -RepoKey $PermitRepo -TicketId $TicketId -PassId $PermitPass } catch { }
            }
        }
    }
}

function Read-PqPassOutcome {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$Instance,
        [Parameter(Mandatory)][string]$TicketId,
        [Parameter(Mandatory)][string]$StatusBefore,
        [Parameter(Mandatory)][int]$ChildExitCode,
        [string]$HarnessRoot,
        [long]$JournalOffset = 0
    )
    $rows = [Collections.Generic.List[object]]::new()
    try {
        $paths = Get-PqRepoPaths -RepoPath $RepoPath
        $jf = Join-Path $paths.RunsDir "runs-$Instance.jsonl"
        if ([IO.File]::Exists($jf)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
            $text = [Text.Encoding]::UTF8.GetString((Read-SzaFileDoBytes -Path $jf -Offset $JournalOffset)).TrimStart([char]0xFEFF)
            foreach ($line in $text -split "`n") {
                if (-not $line.Trim()) { continue }
                try {
                    $parsed = ConvertFrom-Json -InputObject $line.Trim() -DateKind String
                    if ($parsed.id -ceq $TicketId) { $rows.Add($parsed) }
                }
                catch { continue }
            }
        }
    }
    catch { }

    $journalRow = if ($rows.Count) { $rows[$rows.Count - 1] } else { $null }
    $statusAfter = $StatusBefore
    $rec = Get-PqTicketRecord -RepoPath $RepoPath -Id $TicketId -HarnessRoot $HarnessRoot
    if ($null -ne $rec) { $statusAfter = [string]$rec.status }
    $moved = ($statusAfter -cne $StatusBefore)
    $outcome = [string](Get-PqValue $journalRow 'outcome' '')
    $agentExit = if ($null -ne $journalRow -and $null -ne $journalRow.PSObject.Properties['exitCode']) { $journalRow.exitCode } else { $null }
    $limits = @($rows | Where-Object { $_.outcome -ceq 'limit-hit' }).Count
    # TASK-FLOW 0.71 section 47 item E: a pass that ticked plan steps without moving the status progressed. The runner
    # writes one row per launch, and a later launch of a handoff chain need not have ticked one, so any row says so while
    # the last launch must still have ended well.
    $progressed = $false
    if (-not $moved -and $ChildExitCode -eq 0 -and $null -ne $journalRow) {
        $ticked = @($rows | Where-Object { (Get-PqValue $_ 'progressed' $false) -eq $true }).Count -gt 0
        $lastEnded = (Get-PqValue $journalRow 'progressed' $false) -eq $true -or [string]$agentExit -ceq '0'
        $progressed = $ticked -and $lastEnded
    }
    # Exit 5: the runner found the provider's usage limit already in force and launched nothing (-ExitOnLimit).
    if ($ChildExitCode -eq 5) { $outcome = 'limit-hit'; $limits = [Math]::Max(1, $limits) }
    # A runner whose claim was lost to a sibling launched nothing and exits 3 (rule 27); its row says so (rule 46).
    elseif ($ChildExitCode -ne 0 -and $outcome -cnotin @('limit-hit', 'provider-error', 'killed', 'halted', 'timeout', 'ceiling-hit', 'idle-stall', 'launch-failed', 'claim-lost', 'claim-lost-before-launch', 'readOnlyViolation')) {
        $outcome = 'child-failed'
    }
    elseif ($outcome -ceq 'self-yield') { $outcome = 'self-yield' }
    elseif ($outcome -ceq 'drift-requeue') { $outcome = 'drift-requeue' }
    elseif ($outcome -ceq 'device-wait') { $outcome = 'device-wait' }
    elseif ($outcome -ceq 'cross-audit-pass') { $outcome = 'cross-audit-pass' }
    elseif ($outcome -ceq 'cross-audit-bounce') { $outcome = 'cross-audit-bounce' }
    elseif ($outcome -ceq 'readOnlyViolation') { $outcome = 'readOnlyViolation' }
    elseif (-not $outcome -or $outcome -ceq 'ok') { $outcome = if ($moved -or $progressed) { 'ok' } else { 'no-progress' } }
    # A progressed pass is never no-progress. A runner older than TASK-FLOW 0.51 spells an unmoved run the old way; a
    # new portfolio row says no-progress.
    elseif ($outcome -cin @('no-progress', 'no-progress-or-claim-lost')) { $outcome = if ($progressed) { 'ok' } else { 'no-progress' } }
    $fold = Merge-PqPassUsage -Rows $rows
    $finalLines = @()
    if ($null -ne $journalRow -and $null -ne $journalRow.PSObject.Properties['finalLines']) {
        $finalLines = [string[]]@(@($journalRow.finalLines) | ForEach-Object { [string]$_ } | Where-Object { $_ })
    }
    return [ordered]@{
        model = [string](Get-PqValue $journalRow 'model' '')
        complexity = [string](Get-PqValue $journalRow 'complexity' '')
        statusAfter = $statusAfter
        moved = $moved
        progressed = $progressed
        outcome = $outcome
        exitCode = $agentExit
        launches = $rows.Count
        limits = $limits
        usage = $fold.usage
        costUsd = $fold.costUsd
        finalSummary = [string](Get-PqValue $journalRow 'finalSummary' '')
        finalChecks = [string](Get-PqValue $journalRow 'finalChecks' '')
        finalNext = [string](Get-PqValue $journalRow 'finalNext' '')
        finalLines = $finalLines
        changedFiles = [int](Get-PqValue $journalRow 'changedFiles' 0)
        logFile = [string](Get-PqValue $journalRow 'logFile' '')
        domainDrift = Get-PqValue $journalRow 'domainDrift' $null
        launchBackend = [string](Get-PqValue $journalRow 'launchBackend' '')
        fallbackReason = [string](Get-PqValue $journalRow 'fallbackReason' '')
    }
}

# TASK-FLOW 0.20 rule 46 (S0037): rule 23's optional usage / costUsd folded over every launch of a pass (an old row's
# built field, withdrawn in 0.36, is ignored). Usage summed, a launch whose usage.session repeats counted once,
# complete=false when any launch has none; costUsd only when every launch has one. $null = absent. The price date stays on
# the repository's own journal row (0.51).
function Merge-PqPassUsage($Rows) {
    $sum = [ordered]@{ model = ''; input = [int64]0; output = [int64]0; cacheRead = [int64]0; cacheWrite = [int64]0; requests = 0; complete = $true }
    $models = [Collections.Generic.List[string]]::new()
    $sessions = [Collections.Generic.HashSet[string]]::new()
    $any = $false
    $cost = 0.0
    $costKnown = $true
    foreach ($row in @($Rows)) {
        if ($null -eq $row) { continue }
        $u = Get-PqValue $row 'usage' $null
        if ($null -eq $u) { $sum.complete = $false; $costKnown = $false; continue }
        $session = [string](Get-PqValue $u 'session' '')
        if ($session -and -not $sessions.Add($session)) { continue }
        $any = $true
        foreach ($k in @('input', 'output', 'cacheRead', 'cacheWrite')) { $sum[$k] += [int64](Get-PqValue $u $k 0) }
        $sum.requests += [int](Get-PqValue $u 'requests' 0)
        if (-not [bool](Get-PqValue $u 'complete' $false)) { $sum.complete = $false }
        foreach ($m in @(([string](Get-PqValue $u 'model' '')) -split '\+')) { if ($m -and -not $models.Contains($m)) { $models.Add($m) } }
        $c = Get-PqValue $row 'costUsd' $null
        if ($null -eq $c) { $costKnown = $false }
        else { $cost += [double]$c }
    }
    if (-not $any) { return [ordered]@{ usage = $null; costUsd = $null } }
    $sum.model = $models -join '+'
    return [ordered]@{ usage = $sum; costUsd = $(if ($costKnown) { [Math]::Round($cost, 4) } else { $null }) }
}

# The drop of rule 43 (S0016 R31): a ticket that came back unmoved stays out of the rank until its status, its `updated`
# or its spec file's modification time differs from what they were when the pass ended. The mark is taken after the
# pass, so the pass's own writes never lift its own drop. Read from the ledger files directly (no child process), so a
# waiting worker can look once a poll at no cost. $null when the ticket or its ledger cannot be read; a drop whose mark
# is $null stays for the run, as it did before marks existed.
function Get-PqDropMark {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId, $Snapshot)
    try {
        $snap = if ($null -ne $Snapshot) { $Snapshot } else { Get-PqLedgerSnapshot -RepoPath $RepoPath -OnlyId $TicketId }
        if (-not $snap.complete -or -not $snap.tickets.Contains($TicketId)) { return $null }
        $t = $snap.tickets[$TicketId]
        $specMtime = $null
        $specFile = ''
        if ($t.file) {
            $f = Resolve-PqRepoPathValue $snap.root ([string]$t.file)
            if ([IO.File]::Exists($f)) { $specMtime = (Get-SzaFileDoLastWriteTimeUtc $f).ToString('o'); $specFile = $f } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
        }
        # specFile is not part of the comparison (Get-PqDropChange); a waiting poll watches that file (Get-PqDropFingerprint).
        return [ordered]@{ status = [string]$t.status; updated = [string]$t.updated; specMtime = [string]$specMtime; specFile = $specFile }
    }
    catch { return $null }
}

function Get-PqDropChange($Mark, $Current) {
    if ($null -eq $Mark -or $null -eq $Current) { return $null }
    if ($Current.status -cne $Mark.status) { return 'status' }
    if ($Current.updated -cne $Mark.updated) { return 'updated' }
    if ($Current.specMtime -cne $Mark.specMtime) { return 'specMtime' }
    return $null
}

function Get-PqCarriedDrops {
    # The drops a worker inherits when it continues a run that ended for a code change (S0105). Derived, never stored:
    # the writer's own event files are read newest line first. A run whose run.end carries the restart exit code is one
    # link of the chain; the first run that ended any other way, or never ended, closes it. Per ticket the newest
    # ticket.dropped or ticket.dropLifted of the chain decides; a drop written with no mark is not carried (nothing could
    # ever lift it). -> 'repo:id' -> @{ repo; id; mark }, the shape of the loop's $drops, with mark.specFile '' (the
    # caller fills it); empty on a failed read.
    param([Parameter(Mandatory)][string]$LogDir, [Parameter(Mandatory)][string]$Writer, [string]$SkipRun = '')
    $carried = @{}
    try {
        if (-not [IO.Directory]::Exists($LogDir)) { return $carried } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
        $files = [string[]]@(Get-SzaFileDoChildFiles -Path $LogDir -Filter "events-*.$Writer.jsonl" -IncludeHidden | ForEach-Object { $_.FullName })
        [Array]::Sort($files, [StringComparer]::Ordinal)
        $decided = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $restart = [string](Get-PqRestartExitCode)
        $chainRun = ''
        $chainOk = $false
        for ($fi = $files.Length - 1; $fi -ge 0; $fi--) {
            $text = Get-SzaFileDoText -Path $files[$fi] -PreserveEol
            $lines = $text.Split("`n")
            for ($i = $lines.Length - 1; $i -ge 0; $i--) {
                $line = $lines[$i]
                if ($line.IndexOf('"ev":"run.', [StringComparison]::Ordinal) -lt 0 -and $line.IndexOf('"ev":"ticket.drop', [StringComparison]::Ordinal) -lt 0) { continue }
                try { $e = ConvertFrom-Json -InputObject $line -DateKind String -NoEnumerate -ErrorAction Stop } catch { continue }
                $run = [string](Get-PqMember $e 'run')
                if (-not $run -or ($SkipRun -and $run -ceq $SkipRun)) { continue }
                if ($run -cne $chainRun) { $chainRun = $run; $chainOk = $false }
                $ev = [string](Get-PqMember $e 'ev')
                $d = Get-PqMember $e 'd'
                if ($ev -ceq 'run.end') {
                    if ([string](Get-PqMember $d 'exit') -cne $restart) { return $carried }
                    $chainOk = $true
                    continue
                }
                if ($ev -cnotin @('run.start', 'ticket.dropped', 'ticket.dropLifted')) { continue }
                if (-not $chainOk) { return $carried }
                if ($ev -ceq 'run.start') { continue }
                $repo = [string](Get-PqMember $e 'repo')
                $id = [string](Get-PqMember $e 'id')
                if (-not $repo -or -not $id -or -not $decided.Add("$repo`:$id")) { continue }
                if ($ev -ceq 'ticket.dropLifted') { continue }
                $status = Get-PqMember $d 'statusAt'
                if ($null -eq $status) { continue }
                $carried["$repo`:$id"] = @{ repo = $repo; id = $id; mark = [ordered]@{ status = [string]$status; updated = [string](Get-PqMember $d 'updatedAt'); specMtime = [string](Get-PqMember $d 'specMtime'); specFile = '' } }
            }
        }
    }
    catch { }
    return $carried
}

# Every ticket id of a repository's ledger and archive, read from the files; $null when they cannot be read in full. A
# pass is bracketed by two such reads, and an id that is in the second and not in the first is a ticket the pass filed:
# the candidate for the robot-filed count of D5 (S0016 R24), which counts it only when its row says source robot.
function Get-PqTicketIds([string]$RepoPath) {
    try {
        $snap = Get-PqLedgerSnapshot -RepoPath $RepoPath
        if (-not $snap.complete) { return $null }
        $set = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($k in @($snap.tickets.Keys)) { [void]$set.Add([string]$k) }
        return , $set
    }
    catch { return $null }
}

function Get-PqNewTicketIds($Before, $After) {
    if ($null -eq $Before -or $null -eq $After) { return [string[]]@() }
    $new = @(foreach ($id in $After) { if (-not $Before.Contains($id)) { $id } })
    [Array]::Sort($new, [StringComparer]::Ordinal)
    return [string[]]$new
}

# The run row's finishedAt (TASK-FLOW rule 46): local time, yyyy-MM-ddTHH:mm:ss with no zone - the shape of the runner's
# rule-23 row, so the two journals parse alike (S0082).
function Get-PqRunRowTime([datetime]$Now = [datetime]::Now) {
    return $Now.ToString("yyyy-MM-dd'T'HH:mm:ss", [Globalization.CultureInfo]::InvariantCulture)
}

# The run row's optional agentExit (rule 46): the journal row's integer exit code, or $null when there is none to write.
function Get-PqRunRowAgentExit($Value) {
    if ($null -eq $Value) { return $null }
    $n = 0
    if ([int]::TryParse([string]$Value, [Globalization.NumberStyles]::Integer, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { return $n }
    return $null
}

# The complexity a pass is launched at and where it came from (rule 51, EVENTS pass.launch cxSource): a non-Claude agent
# runs its record's fixed model whatever the level (fixedAgent), a declared `**Complexity:**` level is header, and no
# declaration runs at medium (default). @{ cx; cxSource }.
#
# -Rated (TASK-FLOW 0.32, EVENTS section 8): the rater graded the ticket just before this launch, so cxSource is rated.
function Get-PqPassCx([string]$Level, [string]$Agent, [switch]$Rated) {
    $cx = if ($Level) { $Level } else { 'medium' }
    $source = if ($Rated -and $Level) { 'rated' } elseif ($Agent -and $Agent -cne 'claude') { 'fixedAgent' } elseif ($Level) { 'header' } else { 'default' }
    return @{ cx = $cx; cxSource = $source }
}

# The model the dispatcher knows at the pick (EVENTS envelope model): a non-Claude agent's fixed record model; for
# claude the runner chooses by the level at launch, so the pick carries none and pass.end carries the run row's. A route
# that names a model (TASK-FLOW 0.32 item B) is that model, claude included - except on an audit status, which -Status
# names and Get-PqPickLaunch answers.
function Get-PqPickModel($Pick, [string]$Status = '') {
    if ($null -eq $Pick -or -not $Pick.agent) { return $null }
    $m = [string](Get-PqPickLaunch $Pick $Status).model
    if ($m) { return $m }
    return $null
}

# The d of dispatch.pick (rule 58): the rank's first candidate with the top three alternatives the walk rejected, and
# why the agent was the one taken - only (a single agent in the order), fallback (an earlier one passed over) or
# spendOrder (the first of the order took it).
function Get-PqDispatchPickData($Cand, $Pick, $Registry, $Cx, $Model) {
    $order = @(@(Get-PqValue $Registry 'agentOrder' @()) | Where-Object { $_ })
    $agentWhy = if ($order.Count -le 1) { 'only' } elseif (@($Pick.fallbacks).Count -gt 0) { 'fallback' } else { 'spendOrder' }
    $rule = [string](Get-PqValue $Cand 'rule' '')
    if (-not $rule) { $rule = 'queueFile' }
    $alt = @(@(Get-PqValue $Cand 'alt' @()) | Select-Object -First 3 | ForEach-Object { [ordered]@{ repo = [string]$_.repo; id = [string]$_.id; why = [string]$_.why } })
    $d = [ordered]@{
        repo = [string]$Cand.repo; id = [string]$Cand.id; rule = $rule; alt = $alt
        agent = [string]$Pick.agent; agentWhy = $agentWhy; model = $Model; cx = $Cx; statusBefore = [string](Get-PqValue $Cand 'status' '')
    }
    $title = [string](Get-PqValue $Cand 'title' '')
    if ($title) { $d.title = $(if ($title.Length -gt 80) { $title.Substring(0, 80) } else { $title }) }
    return $d
}

# The host of run.start (EVENTS 3.1): logical processors, physical memory in GB to one decimal, the OS version string.
function Get-PqHostInfo {
    $ramGb = $null
    try { $ramGb = [Math]::Round([GC]::GetGCMemoryInfo().TotalAvailableMemoryBytes / 1GB, 1) } catch { }
    return [ordered]@{ cpu = [Environment]::ProcessorCount; ramGb = $ramGb; os = [Environment]::OSVersion.VersionString }
}

# One hash of a pass's launch line (EVENTS pass.launch argvHash): the runner path and its arguments, joined by LF.
function Get-PqArgvHash([string[]]$Argv) {
    return (Get-PqFileHash ([Text.Encoding]::UTF8.GetBytes((@($Argv) | ForEach-Object { [string]$_ }) -join "`n")))
}

# ticket.complexity of a pass (EVENTS 3.5, section 24): the `**Complexity:**` level read before the launch and after
# the pass; $null when it did not change (except on a `self-yield` pass that raised the numeric grade even inside the
# same band, TASK-FLOW 0.73). A pass that started at Tactical or later is the plan pass, an earlier one the spec pass.
function Get-PqComplexityChange([string]$From, [string]$To, [string]$StatusBefore, [string]$Outcome = '', [int]$FromScore = -1, [int]$ToScore = -1) {
    if ($Outcome -ceq 'self-yield' -and $FromScore -ge 0 -and $ToScore -gt $FromScore -and $ToScore -le 100) {
        $fromBand = if ($From) { $From } else { Get-SzaGradeBand $FromScore }
        $toBand = if ($To) { $To } else { Get-SzaGradeBand $ToScore }
        $d = [ordered]@{}
        if ($fromBand) { $d.from = $fromBand }
        $d.to = $toBand
        $d.by = 'selfYield'
        $d.direction = 'raise'
        $d.score = $ToScore
        $d.fromScore = $FromScore
        $d.scale = 100
        return $d
    }
    if (-not $To -or $From -ceq $To) { return $null }
    $rank = @{ light = 0; medium = 1; hard = 2 }
    $direction = if (-not $From) { 'set' } elseif ($rank[$To] -gt $rank[$From]) { 'raise' } else { 'lower' }
    $by = if ($StatusBefore -cin @('Tactical', 'In Progress', 'Implemented', 'Partial', 'Broken', 'BlockNeedUserTest')) { 'planPass' } else { 'specPass' }
    $d = [ordered]@{}
    if ($From) { $d.from = $From }
    $d.to = $To
    $d.by = $by
    $d.direction = $direction
    return $d
}

# ---- the ledger watch wiring (rule 59, S0082 phase 7) ----
# Every pool worker is its own dispatcher, so the previous look at a repository's ledger is shared, not per worker:
# <root>\run\ledger-<key>.json holds the last snapshot (at, ticket rows) and the entry map of Update-PqEnteredAt.
# Whichever worker looks first under the repository's watch mutex writes the interval's events and advances the file;
# a worker that finds the mutex taken skips, because the holder is reading the same files at the same moment. A
# first look with no file writes the baseline and no event (a restart diffs against the file the last run left).

function Get-PqLedgerWatchPath([string]$Key) {
    return (Join-Path (Join-Path (Get-PqRoot) 'run') "ledger-$Key.json")
}

# The saved look as @{ snapshot (the shape of Get-PqLedgerSnapshot, complete); enteredAt (ordinal ordered map) }, or
# $null when the file is absent or unreadable (the next look is then a baseline).
function Read-PqLedgerWatch([string]$Path) {
    try {
        if (-not [IO.File]::Exists($Path)) { return $null } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
        $o = (Read-PqTextShared $Path) | ConvertFrom-Json
        $tickets = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        foreach ($t in @($o.tickets)) {
            if ($null -eq $t -or -not $t.id -or $tickets.Contains([string]$t.id)) { continue }
            $tickets[[string]$t.id] = [pscustomobject][ordered]@{
                id = [string]$t.id; status = [string]$t.status; updated = $t.updated; created = $t.created; priority = $t.priority; file = $t.file
            }
        }
        $entered = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        foreach ($e in @($o.enteredAt)) { if ($null -ne $e -and $e.id) { $entered[[string]$e.id] = $e.at } }
        $snap = [pscustomobject][ordered]@{
            repo = $o.repo; root = $o.root; at = [DateTimeOffset]::Parse([string]$o.at, [Globalization.CultureInfo]::InvariantCulture)
            tickets = $tickets; bad = 0; ledgerRead = $true; archiveRead = $true; complete = $true
            errors = [Collections.Generic.List[string]]::new()
        }
        return @{ snapshot = $snap; enteredAt = $entered }
    }
    catch { return $null }
}

function Save-PqLedgerWatch([string]$Path, $Snapshot, $EnteredAt) {
    $dir = Split-Path -Parent $Path
    New-SzaFileDoDirectory -Path $dir -Permanent
    $obj = [ordered]@{
        repo = $Snapshot.repo
        root = $Snapshot.root
        at = ([DateTimeOffset]$Snapshot.at).ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        tickets = @(foreach ($id in @($Snapshot.tickets.Keys)) { $Snapshot.tickets[$id] })
        enteredAt = @(foreach ($id in @($EnteredAt.Keys)) { [ordered]@{ id = $id; at = $EnteredAt[$id] } })
    }
    $tmp = "$Path.$PID.tmp"
    Set-SzaFileDoText -Path $tmp -Content ($obj | ConvertTo-Json -Compress -Depth 6) -Bom -Replace
    Move-PqStateFile -TempPath $tmp -TargetPath $Path
}

# The repository runner's journal rows (rule 23) with their instance, from runs-<instance>.jsonl in its runs folder:
# the last TailBytes of each file only (an attribution window is minutes, a journal grows for months). A row that is
# not JSON is skipped; a file that cannot be read returns $null (rule 59: the actor is then unknown, and counted).
function Get-PqRepoRunnerRows([string]$RunsDir, [int]$TailBytes = 262144) {
    $rows = [Collections.Generic.List[object]]::new()
    if (-not $RunsDir -or -not [IO.Directory]::Exists($RunsDir)) { return , $rows.ToArray() } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
    try {
        foreach ($f in @(Get-SzaFileDoChildFiles -Path $RunsDir -Filter 'runs-*.jsonl' -IncludeHidden | ForEach-Object { $_.FullName })) {
            $instance = [IO.Path]::GetFileNameWithoutExtension($f).Substring(5)
            $tail = Read-SzaFileDoLastBytesText -Path $f -MaxBytes $TailBytes
            $start = $tail.StartOffset
            $text = $tail.Text
            $lines = $text.Split("`n")
            $first = if ($start -gt 0) { 1 } else { 0 }
            for ($i = $first; $i -lt $lines.Length; $i++) {
                $line = $lines[$i].Trim()
                if (-not $line) { continue }
                try { $r = $line | ConvertFrom-Json } catch { continue }
                if ($r -isnot [Management.Automation.PSCustomObject]) { continue }
                $r | Add-Member -NotePropertyName instance -NotePropertyValue $instance -Force
                $rows.Add($r)
            }
        }
    }
    catch { return $null }
    return , $rows.ToArray()
}

# The passes live now, from the worker state files: @{ repo; id; pass; startedAt; endedAt } as rule 59's reader wants.
# The pass id is not in a worker file; a pass that already ended is found by its runner row (instance pq<k>).
function Get-PqLiveWorkerPasses {
    $out = [Collections.Generic.List[object]]::new()
    foreach ($w in @(Get-PqWorkerFiles)) {
        if (-not $w.repository -or -not $w.ticket) { continue }
        $since = $null
        if ($w.since) { try { $since = [DateTimeOffset]::Parse([string]$w.since, [Globalization.CultureInfo]::InvariantCulture) } catch { $since = $null } }
        if ($null -eq $since) { continue }
        $out.Add(@{ repo = $w.repository; id = $w.ticket; pass = $null; startedAt = $since; endedAt = $null })
    }
    return , $out.ToArray()
}

# Run Body under the repository's watch mutex; $false without running it when another process holds it now.
function Invoke-PqLedgerWatchLock([string]$Key, [scriptblock]$Body) {
    $bytes = [Text.Encoding]::UTF8.GetBytes(((Get-PqRoot) + '|ledger-watch|' + $Key).ToLowerInvariant())
    $name = 'sza-pq-lw-' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    $mutex = [Threading.Mutex]::new($false, $name)
    $held = $false
    try {
        try { $held = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { return $false }
        $null = & $Body
        return $true
    }
    finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

# One look at the ledgers of the named enabled repositories (all enabled ones without -Repos): the interval's
# ticket.transition, ticket.created and ingest.ledgerDiff (rule 59, EVENTS 3.5 and 3.9) written to the log, the shared
# look advanced. -LivePasses adds passes the worker files no longer name (the pass that just ended, with its id).
# ticket.created carries `file`, repository-relative (rule 56). Returns the number of events written; never throws.
function Invoke-PqLedgerWatch {
    param([Parameter(Mandatory)]$Registry, $Log, [string]$Run, [int]$Worker, [string[]]$Repos, $LivePasses, [hashtable]$PathsCache)
    if ($null -eq $PathsCache) { $PathsCache = @{} }
    $box = @{ n = 0 }
    foreach ($r in @($Registry.repos)) {
        if ((Get-PqValue $r 'enabled' $false) -ne $true) { continue }
        $key = [string]$r.key
        if ($PSBoundParameters.ContainsKey('Repos') -and $key -cnotin @($Repos)) { continue }
        try {
            $repoPath = [string]$r.path
            $rp = $null
            if ($PathsCache.ContainsKey($key)) { $rp = $PathsCache[$key] }
            if ($null -eq $rp) { $rp = Get-PqRepoPaths -RepoPath $repoPath; $PathsCache[$key] = $rp }
            $null = Invoke-PqLedgerWatchLock $key {
                $file = Get-PqLedgerWatchPath $key
                $prev = Read-PqLedgerWatch $file
                $cur = Get-PqLedgerSnapshot -RepoPath $repoPath -Key $key -Paths $rp
                if (-not $cur.complete) { return }
                $prevSnap = if ($null -ne $prev) { $prev.snapshot } else { $null }
                $entered = if ($null -ne $prev) { $prev.enteredAt } else { [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal) }
                if ($null -ne $prevSnap) {
                    $live = @(@($LivePasses) + @(Get-PqLiveWorkerPasses) | Where-Object { $null -ne $_ })
                    $rows = Get-PqRepoRunnerRows $rp.RunsDir
                    foreach ($e in @(Get-PqLedgerEvents -Previous $prevSnap -Current $cur -LivePasses $live -RepoRunnerRows $rows -EnteredAt $entered)) {
                        $d = $e.D
                        if ($e.Ev -ceq 'ticket.created' -and $cur.tickets.Contains([string]$e.Id)) {
                            $specFile = $cur.tickets[[string]$e.Id].file
                            if ($specFile) { $d.file = Convert-PqRelativePath -RepoPath $repoPath -Path ([string]$specFile) }
                        }
                        if (Write-PqEvent -Log $Log -Ev $e.Ev -Run $Run -Repo $e.Repo -Id $e.Id -Pass $e.Pass -Worker $Worker -D $d) { $box.n++ }
                    }
                }
                Update-PqEnteredAt -EnteredAt $entered -Previous $prevSnap -Current $cur
                Save-PqLedgerWatch $file $cur $entered
            }
        }
        catch { }
    }
    return $box.n
}

function ConvertTo-PqPassEndOutcome([string]$Outcome) {
    switch ($Outcome) {
        'ok' { 'ok' }
        'no-progress' { 'noProgress' }
        'no-progress-or-claim-lost' { 'noProgress' }
        'child-failed' { 'childFailed' }
        'timeout' { 'timeout' }
        'limit-hit' { 'limitHit' }
        'halted' { 'halted' }
        'killed' { 'killed' }
        'claim-lost' { 'claimLost' }
        'claim-lost-before-launch' { 'claimLost' }
        'launch-failed' { 'launchFailed' }
        'provider-error' { 'providerError' }
        'orphaned' { 'orphaned' }
        'status-drift' { 'statusDrift' }
        'context-handoff' { 'ok' }
        'ceiling-hit' { 'ceilingHit' }
        'idle-stall' { 'idleStall' }
        'self-yield' { 'selfYield' }
        'drift-requeue' { 'driftRequeue' }
        'device-wait' { 'deviceWait' }
        'cross-audit-pass' { 'crossAuditPass' }
        'cross-audit-bounce' { 'crossAuditBounce' }
        'readOnlyViolation' { 'readOnlyViolation' }
        default { if ($Outcome) { $Outcome } else { 'unknown' } }
    }
}

# TASK-FLOW 0.74 section 50 items B-E: select the oldest eligible pending cross-audit entry (clearing stale
# reopened/archived entries, capping auditAttempts >= 2, deferring temporarily unavailable reviewers, and skipping
# permanently unreviewable entries with noQualifyingReviewer).
function Select-PqPendingCrossAuditCandidate {
    param(
        [Parameter(Mandatory)]$Registry,
        [string]$HarnessRoot = '',
        [string[]]$Occupied = @(),
        [string[]]$StoppedRepos = @(),
        [string[]]$QueueHeldRepos = @(),
        [string[]]$StopRepos = @(),
        [string[]]$StopAgents = @(),
        [string[]]$StopTickets = @(),
        [string[]]$CapRepos = @(),
        [string[]]$Exclude = @(),
        [string]$OnlyRepo = '',
        [string]$PinnedRepo = '',
        $Log = $null,
        [string]$RunId = '',
        [int]$Slot = 0,
        [string]$StatePath = '',
        [switch]$SkipOccupancy
    )
    $cfg = Get-PqCrossAuditConfig -Registry $Registry
    if (-not $cfg.enabled) { return $null }
    if (-not $HarnessRoot) { $HarnessRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..')) }
    $byKey = @{}
    foreach ($r in @($Registry.repos)) { $byKey[[string]$r.key] = $r }
    $pending = @(Get-PqPendingCrossAudits -Path $StatePath -Repo $OnlyRepo)
    foreach ($entry in $pending) {
        $rKey = [string](Get-PqValue $entry 'repo' '')
        $tId = [string](Get-PqValue $entry 'id' '')
        if (-not $rKey -or -not $tId) { continue }
        $pair = "${rKey}:$tId"
        if (-not $byKey.ContainsKey($rKey)) { continue }
        $repoRec = $byKey[$rKey]
        if ((Get-PqValue $repoRec 'enabled' $false) -ne $true) { continue }
        if ((Get-PqValue $repoRec 'hold' $false) -eq $true) { continue }
        if ($QueueHeldRepos -ccontains $rKey) { continue }
        if ($StoppedRepos -ccontains $rKey) { continue }
        if ($Occupied -ccontains $rKey) { continue }
        if ($StopRepos -ccontains $rKey) { continue }
        if ($CapRepos -ccontains $rKey) { continue }
        if ($StopTickets -ccontains $pair) { continue }
        if ($Exclude -ccontains $pair) { continue }
        $repoPath = [string]$repoRec.path
        $implAgent = [string](Get-PqValue $entry 'implementerAgent' '')
        $implModel = [string](Get-PqValue $entry 'implementerModel' '')
        $prevBounces = [int](Get-PqValue $entry 'bounces' 0)
        $attempts = [int](Get-PqValue $entry 'auditAttempts' 0)

        $rec = Get-PqTicketRecord -RepoPath $repoPath -Id $tId -HarnessRoot $HarnessRoot
        $curStatus = if ($null -ne $rec) { [string](Get-PqValue $rec 'status' '') } else { '' }
        if ($null -eq $rec -or $curStatus -cnotin @('Implemented', 'Verified', 'BlockNeedUserTest')) {
            $null = Set-PqCrossAuditEntry -Repo $rKey -Id $tId -Status 'skipped' -SkipReason 'reopened' -Path $StatePath
            if ($null -ne $Log) {
                $null = Write-PqEvent -Log $Log -Ev 'crossAudit.done' -Run $RunId -Repo $rKey -Id $tId -Worker $Slot -D ([ordered]@{
                    repo = $rKey; id = $tId; verdict = 'skipped'; implAgent = $implAgent; implModel = $implModel; bounces = $prevBounces; why = 'reopened'
                })
            }
            continue
        }
        if ($attempts -ge 2) {
            $null = Set-PqCrossAuditEntry -Repo $rKey -Id $tId -Status 'skipped' -SkipReason 'auditFailed' -Path $StatePath
            if ($null -ne $Log) {
                $null = Write-PqEvent -Log $Log -Ev 'crossAudit.done' -Run $RunId -Repo $rKey -Id $tId -Worker $Slot -D ([ordered]@{
                    repo = $rKey; id = $tId; verdict = 'skipped'; implAgent = $implAgent; implModel = $implModel; bounces = $prevBounces; why = 'auditFailed'
                })
            }
            continue
        }
        if (-not $SkipOccupancy) {
            $exemptRepo = if ($PinnedRepo) { $PinnedRepo } else { $OnlyRepo }
            $namedRepo = [bool]$exemptRepo -and $rKey -ieq $exemptRepo
            $occ = Get-PqRepoOccupancy -Repo $repoRec -Registry $Registry -HarnessRoot $HarnessRoot -SkipTranscript:$namedRepo -TicketId $tId
            if ($occ.occupied) { continue }
        }
        $caGrade = [int](Get-PqValue $entry 'grade' 50)
        if ($caGrade -lt 0 -or $caGrade -gt 100) { $caGrade = 50 }
        $implRouteMax = [int](Get-PqValue $entry 'implementerRouteMax' 100)
        $caInfo = Get-PqTicketLevelInfo -RepoPath $repoPath -TicketId $tId
        $caAllowed = [string[]]@(Get-PqValue $caInfo 'agentLane' @())
        $caPick = Select-PqCrossAuditAgent -Registry $Registry -RepoPath $repoPath -Score $caGrade -ImplementerAgent $implAgent -ImplementerModel $implModel -ImplementerRouteMax $implRouteMax -Skip $StopAgents -Status $curStatus -AllowedAgents $caAllowed
        if ($null -ne $caPick.agent) {
            return @{ entry = $entry; repo = $repoRec; record = $rec; pick = $caPick }
        }
        if ([bool](Get-PqValue $caPick 'defer' $false)) {
            continue
        }
        $null = Set-PqCrossAuditEntry -Repo $rKey -Id $tId -Status 'skipped' -SkipReason 'noQualifyingReviewer' -Path $StatePath
        if ($null -ne $Log) {
            $null = Write-PqEvent -Log $Log -Ev 'crossAudit.done' -Run $RunId -Repo $rKey -Id $tId -Worker $Slot -D ([ordered]@{
                repo = $rKey; id = $tId; verdict = 'skipped'; implAgent = $implAgent; implModel = $implModel; bounces = $prevBounces; why = 'noQualifyingReviewer'
            })
        }
    }
    return $null
}

# TASK-FLOW 0.74 section 50 items B and E: update run\cross-audit.json and emit crossAudit.queued / crossAudit.done
# after either a cross-audit pass or an implementation pass finishes.
function Invoke-PqPostPassCrossAudit {
    param(
        [Parameter(Mandatory)]$Registry,
        $Log = $null,
        [string]$RunId = '',
        [int]$Slot = 0,
        [Parameter(Mandatory)][string]$RepoKey,
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$TicketId,
        [string]$PassId = '',
        [string]$AgentName = '',
        [string]$Model = '',
        [int]$RouteMax = 100,
        [string]$StatusBefore = '',
        [string]$StatusAfter = '',
        [string]$Outcome = '',
        [switch]$IsCrossAudit,
        $CrossAuditEntry = $null,
        [string]$StatePath = '',
        [string]$HarnessRoot = ''
    )
    if (-not $HarnessRoot) { $HarnessRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..')) }
    $caKey = Get-PqCrossAuditKey -Repo $RepoKey -Id $TicketId
    $state = Read-PqCrossAuditState -Path $StatePath
    $existing = if ($state.entries.Contains($caKey)) { $state.entries[$caKey] } elseif ($null -ne $CrossAuditEntry) { $CrossAuditEntry } else { $null }

    if ($IsCrossAudit) {
        $prevBounces = if ($null -ne $existing) { [int](Get-PqValue $existing 'bounces' 0) } else { 0 }
        $prevAttempts = if ($null -ne $existing) { [int](Get-PqValue $existing 'auditAttempts' 0) } else { 0 }
        $implAgent = if ($null -ne $CrossAuditEntry) { [string](Get-PqValue $CrossAuditEntry 'implementerAgent' '') } elseif ($null -ne $existing) { [string](Get-PqValue $existing 'implementerAgent' '') } else { '' }
        $implModel = if ($null -ne $CrossAuditEntry) { [string](Get-PqValue $CrossAuditEntry 'implementerModel' '') } elseif ($null -ne $existing) { [string](Get-PqValue $existing 'implementerModel' '') } else { '' }

        if ($Outcome -ceq 'cross-audit-pass') {
            $newAttempts = $prevAttempts + 1
            $null = Set-PqCrossAuditEntry -Repo $RepoKey -Id $TicketId -Status 'passed' -ReviewerAgent $AgentName -ReviewerModel $Model -AuditAttempts $newAttempts -SkipReason '' -Path $StatePath
            if ($null -ne $Log) {
                $null = Write-PqEvent -Log $Log -Ev 'crossAudit.done' -Run $RunId -Repo $RepoKey -Id $TicketId -Pass $PassId -Worker $Slot -Agent $AgentName -Model $Model -D ([ordered]@{
                    repo = $RepoKey; id = $TicketId; verdict = 'pass'; implAgent = $implAgent; implModel = $implModel; bounces = $prevBounces; reviewerAgent = $AgentName; reviewerModel = $Model
                })
            }
            return @{ action = 'passed'; verdict = 'pass'; bounces = $prevBounces; auditAttempts = $newAttempts }
        }
        if ($Outcome -ceq 'cross-audit-bounce') {
            $newBounces = $prevBounces + 1
            $newAttempts = $prevAttempts + 1
            $null = Set-PqCrossAuditEntry -Repo $RepoKey -Id $TicketId -Status 'bounced' -ReviewerAgent $AgentName -ReviewerModel $Model -Bounces $newBounces -AuditAttempts $newAttempts -SkipReason '' -Path $StatePath
            if ($null -ne $Log) {
                $null = Write-PqEvent -Log $Log -Ev 'crossAudit.done' -Run $RunId -Repo $RepoKey -Id $TicketId -Pass $PassId -Worker $Slot -Agent $AgentName -Model $Model -D ([ordered]@{
                    repo = $RepoKey; id = $TicketId; verdict = 'bounce'; implAgent = $implAgent; implModel = $implModel; bounces = $newBounces; reviewerAgent = $AgentName; reviewerModel = $Model
                })
            }
            return @{ action = 'bounced'; verdict = 'bounce'; bounces = $newBounces; auditAttempts = $newAttempts }
        }
        if ($Outcome -cin @('limit-hit', 'provider-error', 'killed', 'halted')) {
            return @{ action = 'deferred'; verdict = ''; bounces = $prevBounces; auditAttempts = $prevAttempts }
        }
        $newAttempts = $prevAttempts + 1
        if ($newAttempts -ge 2) {
            $doneWhy = if ($Outcome -ceq 'readOnlyViolation') { 'readOnlyViolation' } else { 'auditFailed' }
            $null = Set-PqCrossAuditEntry -Repo $RepoKey -Id $TicketId -Status 'skipped' -ReviewerAgent $AgentName -ReviewerModel $Model -AuditAttempts $newAttempts -SkipReason 'auditFailed' -Path $StatePath
            if ($null -ne $Log) {
                $null = Write-PqEvent -Log $Log -Ev 'crossAudit.done' -Run $RunId -Repo $RepoKey -Id $TicketId -Pass $PassId -Worker $Slot -Agent $AgentName -Model $Model -D ([ordered]@{
                    repo = $RepoKey; id = $TicketId; verdict = 'skipped'; implAgent = $implAgent; implModel = $implModel; bounces = $prevBounces; reviewerAgent = $AgentName; reviewerModel = $Model; why = $doneWhy
                })
            }
            return @{ action = 'skipped'; verdict = 'skipped'; why = $doneWhy; bounces = $prevBounces; auditAttempts = $newAttempts }
        }
        $null = Set-PqCrossAuditEntry -Repo $RepoKey -Id $TicketId -Status 'pending' -ReviewerAgent $AgentName -ReviewerModel $Model -AuditAttempts $newAttempts -Path $StatePath
        return @{ action = 'retry'; verdict = ''; bounces = $prevBounces; auditAttempts = $newAttempts }
    }

    $cfg = Get-PqCrossAuditConfig -Registry $Registry
    if (-not $cfg.enabled) { return @{ action = 'none'; why = 'disabled' } }
    if ($Outcome -cne 'ok') { return @{ action = 'none'; why = 'outcomeNotOk' } }
    if ($StatusAfter -cnotin @('Implemented', 'Verified', 'BlockNeedUserTest')) { return @{ action = 'none'; why = 'statusAfterNotClosing' } }

    $prevBounces = if ($null -ne $existing) { [int](Get-PqValue $existing 'bounces' 0) } else { 0 }
    $info = Get-PqTicketLevelInfo -RepoPath $RepoPath -TicketId $TicketId
    $grade = Get-PqInfoGrade $info
    if ($grade -lt 0 -or $grade -gt 100) { $grade = 50 }
    $rec = Get-PqTicketRecord -RepoPath $RepoPath -Id $TicketId -HarnessRoot $HarnessRoot
    $specPath = [string](Get-PqValue $info 'spec' '')
    if (-not $specPath -and $null -ne $rec) {
        $relFile = [string](Get-PqValue $rec 'file' '')
        if ($relFile) {
            try { $specPath = Resolve-PqRepoPathValue $RepoPath $relFile } catch { $specPath = '' }
        }
    }
    $formerIds = [string[]]@(if ($null -ne $rec) { @(Get-PqValue $rec 'formerIds' @()) } else { @() })
    $hasCompileCheck = $false
    try {
        $profilePath = Join-Path $RepoPath '.sza-profile.json'
        if ((Test-SzaFileDoPath -Path $profilePath -PathType Leaf -DotNet)) {
            $prof = Read-PqState $profilePath
            $cc = [string](Get-PqValue (Get-PqValue $prof 'commands' $null) 'compileCheck' '')
            $hasCompileCheck = (-not [string]::IsNullOrWhiteSpace($cc))
        }
    }
    catch { $hasCompileCheck = $false }

    $qual = Test-PqCrossAuditQualifies -Registry $Registry -StatusBefore $StatusBefore -StatusAfter $StatusAfter -Outcome $Outcome -Grade $grade -Bounces $prevBounces -SpecPath $specPath -TicketId $TicketId -FormerIds $formerIds -HasCompileCheck:$hasCompileCheck
    if ($qual.qualifies) {
        $null = Set-PqCrossAuditEntry -Repo $RepoKey -Id $TicketId -Status 'pending' -Trigger $qual.trigger -Grade $qual.grade -StatusAtClose $StatusAfter -ImplementerAgent $AgentName -ImplementerModel $Model -ImplementerRouteMax $RouteMax -ImplementerPass $PassId -ReviewerAgent '' -ReviewerModel '' -Bounces $prevBounces -AuditAttempts 0 -Path $StatePath
        if ($null -ne $Log) {
            $null = Write-PqEvent -Log $Log -Ev 'crossAudit.queued' -Run $RunId -Repo $RepoKey -Id $TicketId -Pass $PassId -Worker $Slot -Agent $AgentName -Model $Model -D ([ordered]@{
                repo = $RepoKey; id = $TicketId; trigger = $qual.trigger; grade = $qual.grade; statusAtClose = $StatusAfter; implAgent = $AgentName; implModel = $Model; bounces = $prevBounces
            })
        }
        return @{ action = 'queued'; trigger = $qual.trigger; grade = $qual.grade; bounces = $prevBounces }
    }
    if ($qual.capped) {
        $null = Set-PqCrossAuditEntry -Repo $RepoKey -Id $TicketId -Status 'capped' -Trigger $qual.trigger -Grade $qual.grade -StatusAtClose $StatusAfter -ImplementerAgent $AgentName -ImplementerModel $Model -ImplementerRouteMax $RouteMax -ImplementerPass $PassId -Bounces $prevBounces -SkipReason 'maxBounces' -Path $StatePath
        if ($null -ne $Log) {
            $null = Write-PqEvent -Log $Log -Ev 'crossAudit.done' -Run $RunId -Repo $RepoKey -Id $TicketId -Pass $PassId -Worker $Slot -Agent $AgentName -Model $Model -D ([ordered]@{
                repo = $RepoKey; id = $TicketId; verdict = 'capped'; implAgent = $AgentName; implModel = $Model; bounces = $prevBounces; why = 'maxBounces'
            })
        }
        return @{ action = 'capped'; trigger = $qual.trigger; grade = $qual.grade; bounces = $prevBounces; why = 'maxBounces' }
    }
    return @{ action = 'none'; why = $qual.why }
}

# The exit code of a worker that ends because its own code changed (run.codeChanged) or recycled (run.recycle). It is
# not 0 on purpose: the supervisor below starts the worker again on this code alone, so an owner stop, a reached ceiling
# or an error (all other codes) ends the window instead of starting the worker again. EX_TEMPFAIL of sysexits.h.
function Get-PqRestartExitCode { return 75 }

# Pure helper for bounded between-passes worker recycle (TASK-FLOW 0.95 section 70).
# 0 disables either limit; returns @{ due; reason; ageHours; privateMb; maxAgeHours; maxMemoryMb }.
function Test-PqWorkerRecycleDue {
    param(
        [AllowNull()]$Registry,
        [Parameter(Mandatory)][double]$ElapsedHours,
        [Nullable[double]]$PrivateMb = $null
    )
    $defaults = Get-Variable -Name PqWorkerRecycleDefaults -Scope Script -ValueOnly -ErrorAction Ignore
    $maxAge = if ($null -ne $defaults) { [double]$defaults.maxAgeHours } else { 6.0 }
    $maxMem = if ($null -ne $defaults) { [double]$defaults.maxMemoryMb } else { 1024.0 }
    $wr = Get-PqValue $Registry 'workerRecycle'
    if (Test-PqObjectValue $wr) {
        $rawAge = Get-PqValue $wr 'maxAgeHours' $null
        if ($null -ne $rawAge -and (Test-PqNumberValue $rawAge) -and [double]::IsFinite([double]$rawAge) -and [double]$rawAge -ge 0) {
            $maxAge = [double]$rawAge
        }
        $rawMem = Get-PqValue $wr 'maxMemoryMb' $null
        if ($null -ne $rawMem -and (Test-PqNumberValue $rawMem) -and [double]::IsFinite([double]$rawMem) -and [double]$rawMem -ge 0) {
            $maxMem = [double]$rawMem
        }
    }
    $ageFinite = [double]::IsFinite($ElapsedHours)
    $ageRaw = if ($ageFinite) { [Math]::Max(0.0, $ElapsedHours) } else { 0.0 }
    $memValid = ($null -ne $PrivateMb -and [double]::IsFinite([double]$PrivateMb))
    $memRaw = if ($memValid) { [Math]::Max(0.0, [double]$PrivateMb) } else { $null }
    $ageHit = ($maxAge -gt 0 -and $ageFinite -and $ageRaw -ge $maxAge)
    $memHit = ($maxMem -gt 0 -and $memValid -and $memRaw -ge $maxMem)
    $reason = if ($ageHit -and $memHit) { 'both' } elseif ($ageHit) { 'age' } elseif ($memHit) { 'memory' } else { '' }
    return @{
        due         = ($ageHit -or $memHit)
        reason      = $reason
        ageHours    = [Math]::Round($ageRaw, 3)
        privateMb   = $(if ($null -ne $memRaw) { [Math]::Round($memRaw, 1) } else { $null })
        maxAgeHours = $maxAge
        maxMemoryMb = $maxMem
    }
}

# An open-ended worker (`pq start` with no -Ticket and no -MaxTickets) runs in a child process of the one the owner launched,
# and the child is started again while it ends with the restart code, so it picks up its own new code. The restart lives in
# pq itself on purpose: it holds whatever launched the worker - a shortcut, the panel (an old build included), a terminal.
# Any other exit code of the child is this process's own, so a stop stays a stop. Emits only that code.
# -ThrottleSeconds: the wait before starting again after a child that ran less than 20 s, so a code that never settles
# cannot spin.
function Invoke-PqSupervised {
    param(
        [Parameter(Mandatory)][string]$Script,
        [Parameter(Mandatory)][string]$Verb,
        [string[]]$Arguments = @(),
        [string]$Pwsh = '',
        [int]$ThrottleSeconds = 10
    )
    if (-not $Pwsh) {
        $selfProc = @(Get-SzaFileDoProcesses -ProcessId $PID)
        if ($selfProc.Count -gt 0 -and $selfProc[0].Path) { $Pwsh = [string]$selfProc[0].Path }
        else { $Pwsh = (Get-Process -Id $PID).Path }
    }
    $restarted = $false
    while ($true) {
        $psi = [Diagnostics.ProcessStartInfo]::new($Pwsh)
        foreach ($a in (@('-NoProfile', '-File', $Script, $Verb) + @($Arguments))) { $psi.ArgumentList.Add($a) }
        $psi.UseShellExecute = $false
        $psi.Environment['SZA_PQ_SUPERVISED'] = '1'
        # The child must tell an automatic start from the owner's: only the owner's start clears a stop (CANONR-0803).
        if ($restarted) { $psi.Environment['SZA_PQ_RESTARTED'] = '1' }
        else { $null = $psi.Environment.Remove('SZA_PQ_RESTARTED') }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $child = [Diagnostics.Process]::Start($psi)
        # Ctrl+C reaches the child too; stay until it has finished its own cleanup before this window gets its prompt back.
        try { $child.WaitForExit() }
        finally { if (-not $child.HasExited) { $null = $child.WaitForExit(60000) } }
        $code = $child.ExitCode
        $child.Dispose()
        if ($code -ne (Get-PqRestartExitCode)) { return $code }
        $restarted = $true
        Write-Host 'pq worker restart requested (code changed or age/memory recycle) - starting a fresh worker'
        if ($ThrottleSeconds -gt 0 -and $sw.Elapsed.TotalSeconds -lt 20) { Wait-SzaFileDoDuration -Duration "${ThrottleSeconds}s" }
    }
}

function Get-PqCodeFiles {
    param(
        [string]$PortfolioDir = '',
        [string]$HarnessLibDir = ''
    )
    if (-not $PortfolioDir) { $PortfolioDir = Split-Path $PSScriptRoot -Parent }
    $harnessRoot = [IO.Path]::GetFullPath((Join-Path $PortfolioDir '..'))
    if (-not $HarnessLibDir) { $HarnessLibDir = Join-Path $harnessRoot 'lib' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $files = [Collections.Generic.List[string]]::new()
    $pqFile = Join-Path $PortfolioDir 'pq.ps1'
    if ((Test-SzaFileDoPath -Path $pqFile -PathType Leaf -DotNet)) {
        $full = [IO.Path]::GetFullPath($pqFile)
        if ($seen.Add($full)) { $files.Add($full) }
    }
    $portfolioLib = Join-Path $PortfolioDir 'lib'
    if ((Test-SzaFileDoPath -Path $portfolioLib -PathType Container -DotNet)) {
        foreach ($f in @(Get-SzaFileDoChildFiles -Path $portfolioLib -Filter '*.ps1' -IncludeHidden | ForEach-Object { $_.FullName })) {
            $full = [IO.Path]::GetFullPath($f)
            if ($seen.Add($full)) { $files.Add($full) }
        }
    }
    if ((Test-SzaFileDoPath -Path $HarnessLibDir -PathType Container -DotNet)) {
        foreach ($f in @(Get-SzaFileDoChildFiles -Path $HarnessLibDir -Filter '*.ps1' -IncludeHidden | ForEach-Object { $_.FullName })) {
            $full = [IO.Path]::GetFullPath($f)
            if ($seen.Add($full)) { $files.Add($full) }
        }
    }
    if (Test-SzaFunction Get-PqPreflightCodeFiles) {
        foreach ($f in @(Get-PqPreflightCodeFiles -HarnessRoot $harnessRoot)) {
            $full = [IO.Path]::GetFullPath($f)
            if ($seen.Add($full)) { $files.Add($full) }
        }
    }
    return [string[]]@($files)
}

function Get-PqCodeMaxWriteTime {
    param(
        [string]$PortfolioDir = '',
        [string]$HarnessLibDir = ''
    )
    $maxTime = [DateTime]::MinValue
    $times = Get-SzaFileDoWriteTimeMap -Path @(Get-PqCodeFiles -PortfolioDir $PortfolioDir -HarnessLibDir $HarnessLibDir)
    foreach ($wt in $times.Values) {
        if ($wt -gt $maxTime) { $maxTime = $wt }
    }
    return $maxTime
}

# Smoke-load pq.ps1 in a fresh child pwsh process (-Help executes all top-level dot-sources under strict mode with
# no portfolio state side effects) before exiting 75 for restart (CANONR-0696).
function Test-PqCodeSmokeLoad {
    param(
        [string]$Script = '',
        [string]$Pwsh = '',
        [int]$TimeoutSeconds = 30
    )
    if (-not $Script) { $Script = Join-Path (Split-Path $PSScriptRoot -Parent) 'pq.ps1' }
    if (-not (Test-SzaFileDoPath -Path $Script -PathType Leaf -DotNet)) {
        return @{ ok = $false; exitCode = -1; error = "pq entrypoint missing: $Script" }
    }
    if (-not $Pwsh) {
        $selfProc = @(Get-SzaFileDoProcesses -ProcessId $PID)
        if ($selfProc.Count -gt 0 -and $selfProc[0].Path) { $Pwsh = [string]$selfProc[0].Path }
        else { $Pwsh = (Get-Process -Id $PID).Path }
    }
    $psi = [Diagnostics.ProcessStartInfo]::new($Pwsh)
    foreach ($a in @('-NoProfile', '-NonInteractive', '-File', $Script, '-Help')) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $proc = $null
    try { $proc = [Diagnostics.Process]::Start($psi) }
    catch { return @{ ok = $false; exitCode = -1; error = "smoke-load launch failed: $($_.Exception.Message)" } }
    try {
        $proc.StandardInput.Close()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if (-not (Wait-SzaFileDoPid -ProcessId $proc.Id -Timeout "${TimeoutSeconds}s")) {
            try { $proc.Kill($true) } catch { }
            return @{ ok = $false; exitCode = -1; error = "smoke-load timed out after ${TimeoutSeconds}s" }
        }
        $null = $proc.WaitForExit(2000)
        [void]$errTask.Wait(2000)
        [void]$outTask.Wait(2000)
        $code = [int]$proc.ExitCode
        if ($code -eq 0) {
            return @{ ok = $true; exitCode = 0; error = '' }
        }
        $errText = [string]$errTask.Result
        if (-not $errText.Trim()) { $errText = [string]$outTask.Result }
        $lines = @($errText -split "`r?`n" | ForEach-Object { $_.TrimEnd() } | Where-Object { $_.Trim().Length -gt 0 })
        $summary = if ($lines.Count -gt 0) { (@($lines | Select-Object -First 6) -join "`n") } else { "exit code $code with no output" }
        return @{ ok = $false; exitCode = $code; error = $summary }
    }
    finally { $proc.Dispose() }
}

# Syntax-check every watched code file and then smoke-load pq.ps1 in a child process (CANONR-0696).
function Test-PqCodeReloadReady {
    param(
        [string]$PortfolioDir = '',
        [string]$HarnessLibDir = '',
        [string]$Pwsh = '',
        [int]$SmokeTimeoutSeconds = 30
    )
    if (-not $PortfolioDir) { $PortfolioDir = Split-Path $PSScriptRoot -Parent }
    $filesToCheck = @(Get-PqCodeFiles -PortfolioDir $PortfolioDir -HarnessLibDir $HarnessLibDir)
    $parseErrors = [Collections.Generic.List[string]]::new()
    foreach ($f in $filesToCheck) {
        $tokens = $null
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$tokens, [ref]$errors)
        if ($null -ne $errors -and $errors.Count -gt 0) {
            foreach ($e in $errors) {
                $parseErrors.Add("$([IO.Path]::GetFileName($f)): $($e.Message)")
            }
        }
    }
    if ($parseErrors.Count -gt 0) {
        return @{
            ok          = $false
            stage       = 'parse'
            files       = $filesToCheck.Count
            parseErrors = [string[]]@($parseErrors)
            exitCode    = 0
            error       = ($parseErrors -join '; ')
        }
    }
    $smoke = Test-PqCodeSmokeLoad -Script (Join-Path $PortfolioDir 'pq.ps1') -Pwsh $Pwsh -TimeoutSeconds $SmokeTimeoutSeconds
    if (-not $smoke.ok) {
        return @{
            ok          = $false
            stage       = 'smokeLoad'
            files       = $filesToCheck.Count
            parseErrors = [string[]]@()
            exitCode    = [int]$smoke.exitCode
            error       = [string]$smoke.error
        }
    }
    return @{
        ok          = $true
        stage       = 'ok'
        files       = $filesToCheck.Count
        parseErrors = [string[]]@()
        exitCode    = 0
        error       = ''
    }
}

function Get-PqLifecyclePathText([string]$Status) {
    switch ($Status) {
        'Draft'       { return 'Draft -> Approved -> Tactical -> In Progress -> Implemented -> Verified' }
        'Approved'    { return 'Approved -> Tactical -> In Progress -> Implemented -> Verified' }
        'Tactical'    { return 'Tactical -> In Progress -> Implemented -> Verified' }
        'In Progress' { return 'In Progress -> Implemented -> Verified' }
        'Partial'     { return 'Partial -> In Progress -> Implemented -> Verified' }
        'Broken'      { return 'Broken -> In Progress -> Implemented -> Verified' }
        'Implemented' { return 'Implemented -> Verified' }
        default       { return $Status }
    }
}

function Format-PqElapsed([double]$Seconds) {
    $s = [Math]::Max(0, [int][Math]::Round($Seconds))
    if ($s -lt 60) { return "${s}s" }
    if ($s -lt 3600) {
        $m = [int][Math]::Floor($s / 60)
        $r = $s % 60
        return ('{0}m {1:00}s' -f $m, $r)
    }
    $h = [int][Math]::Floor($s / 3600)
    $m2 = [int][Math]::Floor(($s % 3600) / 60)
    return ('{0}h {1:00}m' -f $h, $m2)
}

function Get-PqRuleWidth {
    $w = 88
    try {
        $raw = [int]$host.UI.RawUI.WindowSize.Width
        if ($raw -gt 0) { $w = $raw - 2 }
    } catch { }
    return [Math]::Min(100, [Math]::Max(72, $w))
}

function ConvertTo-PqWrappedLines {
    param(
        [string]$Text,
        [int]$Width = 78,
        [int]$MaxLines = 4
    )
    $clean = ([string]$Text -replace '\s+', ' ').Trim()
    if (-not $clean) { return [string[]]@() }
    $w = [Math]::Max(16, $Width)
    $maxL = [Math]::Max(1, $MaxLines)
    $words = @($clean -split ' ')
    $lines = [Collections.Generic.List[string]]::new()
    $cur = ''
    $truncated = $false
    foreach ($word in $words) {
        $candidate = if ($cur) { "$cur $word" } else { $word }
        if ($candidate.Length -le $w) {
            $cur = $candidate
            continue
        }
        if ($cur) {
            $lines.Add($cur)
            if ($lines.Count -ge $maxL) { $truncated = $true; $cur = ''; break }
        }
        if ($word.Length -le $w) {
            $cur = $word
        }
        else {
            $rem = $word
            while ($rem.Length -gt $w -and $lines.Count -lt $maxL) {
                $lines.Add($rem.Substring(0, $w))
                $rem = $rem.Substring($w)
                if ($lines.Count -ge $maxL -and $rem) { $truncated = $true; $rem = ''; break }
            }
            $cur = $rem
        }
    }
    if ($cur -and $lines.Count -lt $maxL) { $lines.Add($cur) }
    elseif ($cur) { $truncated = $true }
    if ($truncated -and $lines.Count -gt 0) {
        $last = $lines[$lines.Count - 1].TrimEnd(' ', ',', ';', ':', '-', '.')
        if ($last.Length + 2 -gt $w) {
            $cut = $last.Substring(0, [Math]::Max(1, $w - 2))
            $sp = $cut.LastIndexOf(' ')
            if ($sp -ge [int][Math]::Floor($w * 0.6)) { $cut = $cut.Substring(0, $sp) }
            $last = $cut.TrimEnd(' ', ',', ';', ':', '-', '.')
        }
        $lines[$lines.Count - 1] = $last + '..'
    }
    return [string[]]@($lines)
}

function Write-PqCardField {
    param(
        [Parameter(Mandatory)][string]$Label,
        [string]$Text,
        [string]$LabelColor = 'DarkGray',
        [string]$TextColor = 'Gray',
        [int]$Width = 88,
        [int]$MaxLines = 4
    )
    if ([string]::IsNullOrWhiteSpace($Text)) { return }
    $prefix = '  ' + $Label.PadRight(8)
    $indent = ' ' * $prefix.Length
    $bodyW = [Math]::Max(24, $Width - $prefix.Length)
    $wrapped = @(ConvertTo-PqWrappedLines -Text $Text -Width $bodyW -MaxLines $MaxLines)
    if ($wrapped.Count -eq 0) { return }
    Write-Host $prefix -NoNewline -ForegroundColor $LabelColor
    Write-Host $wrapped[0] -ForegroundColor $TextColor
    for ($i = 1; $i -lt $wrapped.Count; $i++) {
        Write-Host ($indent + $wrapped[$i]) -ForegroundColor $TextColor
    }
}

function Write-PqPickupLine([string]$Tag, [string]$Text, [string]$Color = 'DarkGray') {
    Write-Host ('{0:HH:mm:ss}  {1,-6}  {2}' -f [DateTime]::Now, $Tag, $Text) -ForegroundColor $Color
}

function Start-PqLoop {
    param(
        [Parameter(Mandatory)]$Registry,
        [switch]$Drain,
        [int]$MaxTickets = 0,
        [int]$PollSeconds = 0,
        [string]$RunnerScript = '',
        # A clock time the run ends at (S0016 R56): no new pass after it, a waiting loop ends at once.
        [Nullable[datetime]]$Until = $null,
        # S0027: 'key:id' = exactly one pass on that ticket whatever its rank, then exit (never waits, never another
        # ticket; exit 3 with a reason when it is not run); 'key' = a normal worker that ranks only that project.
        [string]$OnlyTicket = '',
        [string]$OnlyRepo = '',
        [switch]$StrictRepo
    )
    $named = $null
    $namedFail = ''
    $namedPassRan = $false
    if ($OnlyTicket -or $OnlyRepo -or $StrictRepo) {
        $tv = Test-PqStartTarget -Registry $Registry -Ticket $OnlyTicket -Repo $OnlyRepo -MaxTickets $MaxTickets -StrictRepo:$StrictRepo
        if (-not $tv.ok) { Write-PqError $tv.name $tv.message; return 2 }
        $named = $tv.named
    }
    if ($null -ne $named) {
        $MaxTickets = 1
        $Drain = [switch]$true
    }
    # Read once and dropped from the environment, so no pass this worker launches inherits the mark.
    $restarted = ($env:SZA_PQ_RESTARTED -ceq '1')
    Remove-Item -LiteralPath Env:\SZA_PQ_RESTARTED -ErrorAction Ignore
    $root = Initialize-PqRoot
    $stopPath = Join-Path $root 'STOP'
    $slot = Invoke-PqStateLock {
        # An automatic start after a code change clears no stop: the loop reads it and ends (CANONR-0803).
        if (-not $restarted -and [IO.File]::Exists($stopPath)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
            $runDir = Join-Path $root 'run'
            if ([IO.Directory]::Exists($runDir)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
                foreach ($wf in @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'worker-*.json' -IncludeHidden | ForEach-Object { $_.FullName })) {
                    if (Test-PqStateOwner (Read-PqState $wf)) { return -1 }
                }
            }
            Remove-SzaFileDoItem -Path $stopPath -Permanent -NoUndo
            Write-Host 'cleared STOP file'
        }
        Get-PqWorkerSlot -Registry $Registry -PinnedRepo $OnlyRepo -StrictRepo:$StrictRepo
    }
    if ($slot -eq -1) { Write-PqError 'StopInProgress' 'STOP is still draining live workers'; return 3 }
    if ($null -eq $slot) {
        # A valid start that did not run is 3 (rule 66); 2 is an invalid invocation only (S0083).
        Write-PqError 'NoWorkerSlot' "all $([int]$Registry.maxWorkers) worker slots are busy"
        return 3
    }
    # A stop of this worker's slot left by an earlier run would end the new worker before its first pass.
    if (-not $restarted) {
        try { Remove-SzaFileDoItem -Path (Get-PqPath -Kind stopTarget -StopKind worker -Target ([string]$slot)) -Permanent -NoUndo -IgnoreErrors } catch { }
    }

    $runId = 'R' + [DateTimeOffset]::UtcNow.ToString('yyyyMMddTHHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 4)
    $log = Open-PqLog -Writer "w$slot" -Run $runId

    $enabledRepos = @(@($Registry.repos) | Where-Object { $_.enabled -eq $true })
    $startD = [ordered]@{
        mode = 'pool'
        slots = [int]$Registry.maxWorkers
        drain = [bool]$Drain
        repos = $enabledRepos.Count
        # S0037: the provider order in force at start (EVENTS.md `agents`); a later order change writes no new snapshot.
        agents = @(@($Registry.agentOrder) | ForEach-Object { [string]$_ })
        pid = $PID
    }
    # S0082 (EVENTS 3.1): what the run started on. A named start runs one pass and never waits (watch false); a worker
    # whose console output is captured (the panel) is detached. A value that cannot be read is null, never a guess.
    $startD.watch = ($null -eq $named)
    $startD.detached = $(try { [Console]::IsOutputRedirected } catch { $false })
    $startHarness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
    $startD.canon = $(try { (Get-SzaFileDoText -Path (Join-Path $startHarness '..\..\CANON_VERSION')).Trim() } catch { $null })
    $startD.plugin = $(try { [string](ConvertFrom-Json (Get-SzaFileDoText -Path (Join-Path $startHarness '..\..\.claude-plugin\plugin.json'))).version } catch { $null })
    $startD.registryHash = $(try { Get-SzaFileDoSha256 -Path (Get-PqPath -Kind registry) } catch { $null })
    $startD.queueHash = $(try { $qpStart = Get-PqQueuePath $Registry; if ([IO.File]::Exists($qpStart)) { Get-SzaFileDoSha256 -Path $qpStart } else { $null } } catch { $null }) # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
    $startD.host = Get-PqHostInfo
    if ($null -ne $named) { $startD.target = "ticket:$($named.repo):$($named.id)" }
    elseif ($OnlyRepo) {
        $startD.target = "repo:$OnlyRepo"
        $startD.strictRepo = [bool]$StrictRepo
    }
    $null = Write-PqEvent -Log $log -Ev 'run.start' -Run $runId -Worker $slot -D $startD
    Write-PqOwnerAction 'start'
    $compactConsole = ($env:SZA_PQ_VERBOSE -cne '1')
    if ($compactConsole) {
        $ordText = if (Test-SzaFunction Get-PqQueueOrder) { Get-PqQueueOrder $Registry } else { 'rank' }
        $provText = @(@($Registry.agentOrder) | ForEach-Object { [string]$_ }) -join ' > '
        $extras = [Collections.Generic.List[string]]::new()
        if ($OnlyRepo) { $extras.Add($(if ($StrictRepo) { "repo=$OnlyRepo (strict)" } else { "repo=$OnlyRepo" })) }
        if ($OnlyTicket) { $extras.Add("ticket=$OnlyTicket") }
        if ($Drain) { $extras.Add('drain') }
        if ($null -ne $Until) { $extras.Add("until=$($Until.ToString('HH:mm'))") }
        $exText = if ($extras.Count -gt 0) { ' | ' + ($extras -join ' | ') } else { '' }
        Write-Host "[pq$slot] worker started | order=$ordText | providers: $provText$exText" -ForegroundColor Cyan
        try { $host.UI.RawUI.WindowTitle = "[pq$slot] starting" } catch { }
    }
    if ($OnlyRepo) {
        if ($StrictRepo) { Write-PqPickupLine 'pickup' "repo $OnlyRepo pinned (strict: no fallback; own sessions ignored; lease/lock/hold still apply)" 'DarkCyan' }
        else { Write-PqPickupLine 'pickup' "repo $OnlyRepo pinned at start (general fallback when empty; own sessions ignored; lease/lock/hold still apply)" 'DarkCyan' }
    }

    $harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))

    $passCount = 0
    $movedCount = 0
    $exclude = [Collections.Generic.List[string]]::new()
    $drops = @{}
    $xblocked = @{}
    $joinSeen = @{}
    $nextDiscoveryAt = [DateTime]::MinValue
    $currentRepoLock = $null
    $exitCode = 0
    $runSw = [Diagnostics.Stopwatch]::StartNew()
    $waiting = $false
    $noAgentSaid = ''
    $slotWaitSince = ''
    $slotWaitAgents = @()
    $slotYielded = @{}
    $errStreak = 0
    # Waiting (rules 41, 58): what a poll saw last, whether a change is still settling, the hour's poll counters.
    $pathsCache = @{}
    $lastFp = $null
    $ledgerWatched = $false
    $settling = $false
    $settlePolls = 0
    $quietPolls = 0
    $pollStats = New-PqPollStats
    $waitSaid = ''
    # The UTC day the old event files were last looked at (TASK-FLOW 0.51 item F).
    $archivedDay = ''
    # S0105: an open-ended worker the supervisor started again after a code change (run.end exit 75) goes on with the
    # drops of the run it continues (rule 43: a drop stays until the ticket changes), read back from this writer's own
    # ticket.dropped events; the first turn's lift check below offers again every one whose mark changed since.
    if ($null -eq $named -and $MaxTickets -le 0 -and $env:SZA_PQ_SUPERVISED -ceq '1') {
        try {
            $carriedDrops = Get-PqCarriedDrops -LogDir (Join-Path $root 'log') -Writer "w$slot" -SkipRun $runId
            foreach ($ck in @($carriedDrops.Keys | Sort-Object)) {
                $cd = $carriedDrops[$ck]
                $carryRepo = $null
                foreach ($r in @($Registry.repos)) { if ([string]$r.key -ceq [string]$cd.repo) { $carryRepo = $r; break } }
                if ($null -eq $carryRepo) { continue }
                # The spec file a waiting poll watches (Get-PqDropFingerprint); the event does not carry its path.
                $nowMark = Get-PqDropMark -RepoPath ([string]$carryRepo.path) -TicketId ([string]$cd.id)
                if ($null -ne $nowMark) { $cd.mark.specFile = [string]$nowMark.specFile }
                $drops[$ck] = $cd
                $exclude.Add($ck)
            }
            if ($drops.Count -gt 0) { Write-Host "carried $($drops.Count) dropped ticket(s) over the code-change restart: $(@($drops.Keys | Sort-Object) -join ', ')" }
        }
        catch { }
    }
    # Held back for a moment by the loop itself: a repository the owner works in, a ticket that could not get its resource.
    $occupiedMarks = @{}
    $occupancyState = @{}
    $stopNoticeState = @{}
    $transient = @{}
    $transientSaid = @{}
    $caBackoff = @{}
    $resourceWaitState = @{}
    $launchFailRetries = @{}
    # Tickets the raters were asked about in this worker run (TASK-FLOW rule 71): asked once, answered or not.
    $raterTried = @{}
    $heldResources = $null
    $heldResourcesRepo = ''
    $heldResourcesId = ''
    # Stops and the pause (rule 47, R56).
    $paused = $false
    $drainCarry = $null
    $drainCarryAgent = ''
    $codeStartTime = Get-PqCodeMaxWriteTime
    $codeFailWriteTime = [DateTime]::MinValue
    $codeFailNextRetryAt = [DateTime]::MinValue
    $lastRunErrText = ''
    $sameRunErrStreak = 0
    $loggedBadQueueRows = [hashtable]::new([StringComparer]::Ordinal)
    $turnPickerCache = @{}
    $xrepoSnaps = @{}
    $rerankAfterSkip = $false
    $activeCacheClaim = $null

    try {
        while ($true) {
            # Check for changed queue code between passes. Only an open-ended worker ends for a restart: a run with a ceiling
            # (-MaxTickets, and -Ticket which sets it to 1) is one the owner wants to stop by itself, and a restarting
            # terminal would run it again past the ceiling; it keeps the code it loaded.
            $newestCodeTime = if ($null -eq $named -and $MaxTickets -le 0) { Get-PqCodeMaxWriteTime } else { $codeStartTime }
            # A pending STOP or stop of this worker wins over a restart: it is honoured below and the worker ends.
            if ($newestCodeTime -gt $codeStartTime -and -not [IO.File]::Exists($stopPath) -and $null -eq (Get-PqApplicableStop -Stops @(Get-PqStopFiles) -Slot $slot)) { # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                $nowUtc = [DateTime]::UtcNow
                if ($newestCodeTime -ne $codeFailWriteTime -or $nowUtc -ge $codeFailNextRetryAt) {
                    $reload = Test-PqCodeReloadReady
                    if ($reload.ok) {
                        $null = Write-PqEvent -Log $log -Ev 'run.codeChanged' -Run $runId -Worker $slot -D ([ordered]@{
                            files = $reload.files
                            newestWriteTime = $newestCodeTime.ToString('o')
                            action = 'restart'
                        })
                        Write-Host "pq code changed and smoke-loaded cleanly - ending run for automatic restart (exit $(Get-PqRestartExitCode))"
                        $exitCode = Get-PqRestartExitCode
                        break
                    }
                    $codeFailWriteTime = $newestCodeTime
                    $codeFailNextRetryAt = $nowUtc.AddSeconds([double]$script:PqCodeRetryCooldownSeconds)
                    if ($reload.stage -ceq 'parse') {
                        $null = Write-PqEvent -Log $log -Ev 'run.codeChanged' -Run $runId -Worker $slot -D ([ordered]@{
                            files = $reload.files
                            newestWriteTime = $newestCodeTime.ToString('o')
                            action = 'parseError'
                            errors = @($reload.parseErrors).Count
                        })
                        Write-Host "pq code changed but has $(@($reload.parseErrors).Count) parse error(s) - continuing on loaded code (will retry):" -ForegroundColor Yellow
                        foreach ($pe in @($reload.parseErrors)) {
                            Write-Host "  $pe" -ForegroundColor Yellow
                        }
                    } else {
                        $null = Write-PqEvent -Log $log -Ev 'run.codeChanged' -Run $runId -Worker $slot -D ([ordered]@{
                            files = $reload.files
                            newestWriteTime = $newestCodeTime.ToString('o')
                            action = 'smokeLoadFailed'
                            exitCode = $reload.exitCode
                            error = $reload.error
                        })
                        Write-Host "pq code changed but smoke-load failed (exit $($reload.exitCode)) - continuing on loaded code (will retry):" -ForegroundColor Yellow
                        foreach ($line in @($reload.error -split "`r?`n")) {
                            Write-Host "  $line" -ForegroundColor Yellow
                        }
                    }
                }
            }

            # Bounded between-passes worker recycle (TASK-FLOW 0.95 section 70, EVENTS.md section 31).
            # Only open-ended supervised workers recycle; a pending STOP, worker stop, or active drain carry wins.
            if ($null -eq $named -and $MaxTickets -le 0 -and $env:SZA_PQ_SUPERVISED -ceq '1' -and -not $drainCarry -and -not [IO.File]::Exists($stopPath) -and $null -eq (Get-PqApplicableStop -Stops @(Get-PqStopFiles) -Slot $slot)) { # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                $recycleDue = Test-PqWorkerRecycleDue -Registry $Registry -ElapsedHours $runSw.Elapsed.TotalHours -PrivateMb (Get-PqWorkerMemoryMb)
                if ($recycleDue.due -and $recycleDue.reason -in @('memory', 'both')) {
                    Invoke-PqTurnMemoryTrim -PickerCache $turnPickerCache -RankSnapshots $xrepoSnaps
                    $recycleDue = Test-PqWorkerRecycleDue -Registry $Registry -ElapsedHours $runSw.Elapsed.TotalHours -PrivateMb (Get-PqWorkerMemoryMb)
                }
                if ($recycleDue.due) {
                    $null = Write-PqEvent -Log $log -Ev 'run.recycle' -Run $runId -Worker $slot -D ([ordered]@{
                        reason = $recycleDue.reason
                        ageHours = $recycleDue.ageHours
                        privateMb = $recycleDue.privateMb
                        maxAgeHours = $recycleDue.maxAgeHours
                        maxMemoryMb = $recycleDue.maxMemoryMb
                        passes = $passCount
                        action = 'restart'
                    })
                    $memLabel = if ($null -ne $recycleDue.privateMb) { $recycleDue.privateMb } else { 'n/a' }
                    Write-Host "pq worker recycle ($($recycleDue.reason): age=$($recycleDue.ageHours)h/$($recycleDue.maxAgeHours)h, mem=${memLabel}MB/$($recycleDue.maxMemoryMb)MB, passes=$passCount) - ending run for automatic restart (exit $(Get-PqRestartExitCode))"
                    $exitCode = Get-PqRestartExitCode
                    break
                }
            }

            # Event files older than 14 days are zipped at the start and at each new UTC day (TASK-FLOW 0.51 item F).
            $utcDay = [DateTime]::UtcNow.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
            if ($utcDay -cne $archivedDay) {
                $archivedDay = $utcDay
                $flushed = Invoke-PqUsageFlush -Root $root -OncePerUtcDay
                if ($flushed.ran -and -not $flushed.ok) { Write-Host "charts: pre-archive flush failed ($($flushed.reason))" }
                $zipped = Invoke-PqLogArchive -Root $root
                if ($zipped.files -gt 0) { Write-Host "log: archived $($zipped.files) event file(s) of $($zipped.days) day(s) older than 14 days into log\archive" }
            }

            $turnRepo = $null
            $turnId = $null
            $turnPath = $null
            $isCrossAuditPass = $false
            $crossAuditEntry = $null
            $caCand = $null
            try {
                # 1. Stops (rule 47). The whole-portfolio STOP and this worker's own end the loop between passes, honoured
                # here; a stop of a repository, an agent or a ticket with nothing running under it any more is honoured
                # here too (the file goes, a repository's registry hold stays), and while one still has a pass under it
                # the target gets no new work, below.
                $stops = @(Get-PqStopFiles)
                $stopRepos = @()
                $stopAgents = @()
                $stopTickets = @()
                # A drain of a repository, an agent or a ticket (S0082) carries the ticket this worker had in flight:
                # that stop is not honoured while the carry goes on, and its target still takes no other work.
                $carryStop = if ($drainCarry) { Get-PqCarryStop -Stops $stops -Carry $drainCarry -Agent $drainCarryAgent } else { $null }
                if ($stops.Count -gt 0) {
                    $liveWorkers = @(Get-PqWorkerFiles)
                    foreach ($ts in $stops) {
                        if ($ts.kind -cin @('all', 'worker')) { continue }
                        if (($null -ne $carryStop -and $ts.file -ceq $carryStop.file) -or (Test-PqStopTargetBusy $ts $liveWorkers)) {
                            switch ($ts.kind) { 'repo' { $stopRepos += $ts.target } 'agent' { $stopAgents += $ts.target } 'ticket' { $stopTickets += $ts.target } }
                            continue
                        }
                        $null = Write-PqEvent -Log $log -Ev 'run.stop' -Run $runId -Worker $slot -D ([ordered]@{ level = $ts.level; target = "$($ts.kind):$($ts.target)"; reason = 'owner'; passesInFlight = 0 })
                        Complete-PqStop -Stop $ts -Log $log
                        Write-Host "stop of $($ts.kind) $($ts.target) honoured$(if ($ts.kind -ceq 'repo') { ' - the repository stays on hold until pq release' })"
                    }
                }
                $mine = Get-PqApplicableStop -Stops $stops -Slot $slot
                if ($null -ne $mine -and -not ($mine.level -ceq 'drain' -and $drainCarry)) {
                    $null = Write-PqEvent -Log $log -Ev 'run.stop' -Run $runId -Worker $slot -D ([ordered]@{
                        level = $mine.level
                        target = $(if ($mine.kind -ceq 'worker') { "worker:$($mine.target)" } else { 'all' })
                        reason = 'owner'
                        passesInFlight = 0
                    })
                    Complete-PqStop -Stop $mine -Log $log
                    break
                }
                $drainNow = ($null -ne $mine -and $mine.level -ceq 'drain')
                $carryOn = ($null -eq $named -and $drainCarry -and ($drainNow -or $null -ne $carryStop))
                if (-not $carryOn -and $drainCarry) {
                    # The stop over the carry went or turned stricter: the worker state stops naming it, so the stop is honoured.
                    $drainCarry = $null; $drainCarryAgent = ''; $carryStop = $null
                    Set-PqWorkerState -Slot $slot
                }

                # The clock time of the run's end (R56).
                if ($null -ne $Until -and [DateTime]::Now -ge $Until) {
                    $null = Write-PqEvent -Log $log -Ev 'run.stop' -Run $runId -Worker $slot -D ([ordered]@{ level = 'pass'; reason = 'until'; passesInFlight = 0 })
                    Write-Host "reached the end time $($Until.ToString('yyyy-MM-dd HH:mm'))"
                    break
                }

                # 2. Max tickets ceiling
                if ($MaxTickets -gt 0 -and $passCount -ge $MaxTickets) {
                    $null = Write-PqEvent -Log $log -Ev 'run.stop' -Run $runId -Worker $slot -D ([ordered]@{
                        level = 'pass'
                        reason = 'maxTickets'
                        passesInFlight = 0
                    })
                    break
                }

                # The pause (R56): no pass is launched, those running are not touched (there is none in flight between turns);
                # `pq resume` removes the file. A stop or the end time still ends a paused worker, at the top of this turn.
                if (Test-PqPaused) {
                    if ($null -ne $named) { $namedFail = 'the queue is paused (pq resume continues it)'; break }
                    if (-not $paused) {
                        $null = Write-PqEvent -Log $log -Ev 'run.pause' -Run $runId -Worker $slot -D ([ordered]@{ by = 'cli' })
                        Write-Host 'paused - pq resume continues'
                        $paused = $true
                    }
                    $null = Invoke-PqLoopDirtyDrain -Registry $Registry -HarnessRoot $harness -DebounceMs 2500 -MaxWaitMs 10000 -Log
                    if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient }
                    $pauseWaitMs = if ($script:PqWaitPollMsOverride -gt 0) { [int]$script:PqWaitPollMsOverride } else { [int]$script:PqIdleWaitSliceMs }
                    if ($pauseWaitMs -ge 1000) { Wait-SzaFileDoDuration -Duration "${pauseWaitMs}ms" }
                    else { Start-Sleep -Milliseconds $pauseWaitMs }
                    continue
                }
                if ($paused) {
                    $null = Write-PqEvent -Log $log -Ev 'run.resume' -Run $runId -Worker $slot -D ([ordered]@{ by = 'cli' })
                    Write-Host 'resumed'
                    $paused = $false
                }

                # A stamped repository under a discovery root joins by itself (rule 49): at the start, then every ten minutes.
                # A named start and a -Repo worker (S0027) leave other projects alone: no discovery, so no repository joins.
                if ([DateTime]::UtcNow -ge $nextDiscoveryAt -and $null -eq $named -and -not $OnlyRepo) {
                    $nextDiscoveryAt = [DateTime]::UtcNow.AddMinutes(10)
                    try { $null = Invoke-PqDiscovery -Registry $Registry -Seen $joinSeen -HarnessRoot $harness -Log $log -Run $runId -Worker $slot } catch { }
                }

                # 3. Check occupied repositories
                $current = Read-PqRegistry
                if (-not $current.ok) { throw 'RegistryInvalid: cannot reload the registry' }
                $Registry = $current.registry
                $byKey = @{}
                foreach ($r in @($Registry.repos)) { $byKey[[string]$r.key] = $r }
                $occupied = Get-PqOccupiedRepos $Registry

                if (-not $rerankAfterSkip) {
                    # New tickets of every repository join their project's rows of PORTFOLIO_QUEUE.md before the rank reads it. A failed
                    # sync (the owner saving the file at that moment) is retried on the next turn and never stops the loop.
                    try {
                        $qpSync = Get-PqQueuePath $Registry
                        # A named start and a -StrictRepo worker leave other projects alone (-Key); a fallback-enabled -Repo
                        # worker syncs the full queue so general-queue rows are current.
                        $syncKey = if ($null -ne $named) { [string]$named.repo } elseif ($StrictRepo) { [string]$OnlyRepo } else { '' }
                        if ([IO.File]::Exists($qpSync)) { # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                            if ($syncKey) { $null = Sync-PqRegisteredQueues -Path $qpSync -Registry $Registry -Key $syncKey -Log }
                            else { $null = Sync-PqRegisteredQueues -Path $qpSync -Registry $Registry -Log }
                        }
                    }
                    catch { }

                    # A dropped ticket the owner (or anyone) changed since its drop is offered again: one ledger read per
                    # repository that holds a drop.
                    if ($drops.Count -gt 0) {
                        $snaps = @{}
                        foreach ($dk in @($drops.Keys)) {
                            $drop = $drops[$dk]
                            $dropRepo = $byKey[$drop.repo]
                            if ($null -eq $dropRepo) { continue }
                            if (-not $snaps.ContainsKey($drop.repo)) {
                                try { $snaps[$drop.repo] = Get-PqLedgerSnapshot -RepoPath ([string]$dropRepo.path) } catch { $snaps[$drop.repo] = $null }
                            }
                            if ($null -eq $snaps[$drop.repo]) { continue }
                            $changed = Get-PqDropChange $drop.mark (Get-PqDropMark -RepoPath ([string]$dropRepo.path) -TicketId $drop.id -Snapshot $snaps[$drop.repo])
                            if (-not $changed) { continue }
                            $drops.Remove($dk)
                            [void]$exclude.Remove($dk)
                            $null = Write-PqEvent -Log $log -Ev 'ticket.dropLifted' -Run $runId -Repo $drop.repo -Id $drop.id -Worker $slot -D ([ordered]@{ changed = $changed })
                            Write-Host "ticket $dk changed ($changed) - offered again"
                        }
                    }

                    # A ticket held by a blocker in another repository (rule 52) is offered again once that blocker is released.
                    foreach ($bk in @($xblocked.Keys)) {
                        $held = $xblocked[$bk]
                        $still = Get-PqXrepoBlock -Registry $Registry -RepoKey $held.repo -TicketId $held.id
                        if ($null -ne $still) { continue }
                        $xblocked.Remove($bk)
                        [void]$exclude.Remove($bk)
                        $null = Write-PqUnblocked -Log $log -Run $runId -Repo $held.repo -Id $held.id -Worker $slot
                        Write-Host "ticket $bk - blocker $($held.blocker) released, offered again"
                    }

                    # What a poll compares against: taken after this turn's own writes (the queue sync above), so the loop's
                    # own changes never look like the owner's.
                    $lastFp = Get-PqFingerprint -Registry $Registry -PathsCache $pathsCache -Extra (Get-PqDropFingerprint $drops)
                    $settling = $false
                    $settlePolls = 0
                    $quietPolls = 0
                    # Rule 59 (S0082): the first turn looks at every ledger once - a baseline where no look was saved, the
                    # moves made while no robot ran where one was.
                    if (-not $ledgerWatched) {
                        $ledgerWatched = $true
                        $null = Invoke-PqLedgerWatch -Registry $Registry -Log $log -Run $runId -Worker $slot -PathsCache $pathsCache
                    }
                }

                # What the loop itself holds back for a moment lapses on its own: a repository the owner works in, a
                # ticket that could not get its resource, and a ticket no provider could take that now has one.
                $nowUtc = [DateTime]::UtcNow
                foreach ($mk in @($occupiedMarks.Keys)) { if ($occupiedMarks[$mk].until -le $nowUtc) { $occupiedMarks.Remove($mk) } }
                foreach ($mk in @($transient.Keys)) {
                    $tr = $transient[$mk]
                    $due = ($tr.until -le $nowUtc)
                    if (-not $due -and -not $rerankAfterSkip -and [string]$tr.why -ceq 'noAgent' -and $tr.repoPath) {
                        $trAllowed = [string[]]@(Get-PqValue $tr 'allowedAgents' @())
                        $due = ($null -ne (Select-PqAgent -Registry $Registry -RepoPath ([string]$tr.repoPath) -Level ([string]$tr.level) -Skip $stopAgents -Score ([int]$tr.score) -Avoid ([string]$tr.avoid) -AllowedAgents $trAllowed).agent)
                    }
                    if ($due) { $transient.Remove($mk); $transientSaid.Remove($mk) }
                }
                # A device-wait ticket stays out while no emulator slot is free, whichever worker saw the wait.
                $deviceHeld = @(Get-PqDeviceWaitHeld)
                foreach ($mk in @($transient.Keys)) { if ([string]$transient[$mk].why -ceq 'deviceWait' -and $deviceHeld -cnotcontains $mk) { $transient.Remove($mk); $transientSaid.Remove($mk) } }
                foreach ($mk in $deviceHeld) { $transient[$mk] = @{ until = $nowUtc.AddSeconds(60); why = 'deviceWait' } }

                # A repository that is `concurrent` takes at most its maxWorkers workers (rule 60); one that is not is held
                # by the repository lock, above. With fill `breadth` a repository that already has a worker waits for the
                # projects that have none (rule 63).
                $workerFiles = @(Get-PqWorkerFiles)
                $capRepos = [Collections.Generic.List[string]]::new()
                $busyRepos = [Collections.Generic.List[string]]::new()
                foreach ($wr in @($workerFiles | Where-Object { $_.repository } | Group-Object repository)) {
                    $busyRepos.Add([string]$wr.Name)
                    $wrec = $byKey[[string]$wr.Name]
                    if ($null -ne $wrec -and (Get-PqRepoConcurrencyMode $wrec) -cne 'serial' -and $wr.Count -ge (Get-PqRepoWorkerLimit $wrec)) { $capRepos.Add([string]$wr.Name) }
                }

                # The owner's sessions are read for every repository before the rank, from transcripts alone, so a single walk
                # goes past all of them: the rank hands back one head per walk, a walk costs seconds to minutes, and the
                # half-minute mark of the first occupied repository had lapsed before the walk for the second was done, so
                # the robot kept coming back to the same two repositories instead of reaching a free one. A repository stays
                # marked until its window can have run out (a transcript only gets younger), and never less than 30 s.
                # A `pq start -Repo` worker (TASK-FLOW 0.40 section 18) ranks one repository and does not wait for the
                # owner's transcript in it, so it reads no transcript at all: the other repositories are never ranked, and
                # a line about them (one per enabled repository) was noise on the console of a scoped start.
                if (-not $rerankAfterSkip -and $null -eq $named -and -not $StrictRepo) {
                    $ownerIn = if ($OnlyRepo) { Get-PqTranscriptOccupiedRepos -Registry $Registry -HarnessRoot $harness -SkipRepos @($OnlyRepo) } else { Get-PqTranscriptOccupiedRepos -Registry $Registry -HarnessRoot $harness }
                    foreach ($ownerKey in @($ownerIn.Keys)) {
                        if ($OnlyRepo -and $ownerKey -ieq $OnlyRepo) { continue }
                        $ownerOcc = $ownerIn[$ownerKey]
                        $occupiedMarks[$ownerKey] = @{ until = [DateTime]::UtcNow.AddSeconds([Math]::Max(30, [int]$ownerOcc.freeInSeconds)); why = 'occupied' }
                        if (-not $occupancyState.ContainsKey($ownerKey)) {
                            $occupancyState[$ownerKey] = New-PqOccupancyMark $ownerOcc
                            $null = Write-PqEvent -Log $log -Ev 'repo.occupied' -Run $runId -Repo $ownerKey -Worker $slot -D ([ordered]@{ by = $ownerOcc.by; holderKind = $ownerOcc.holderKind; age = $ownerOcc.ageSeconds })
                            Write-Host "repository $ownerKey is occupied ($($ownerOcc.by), $($ownerOcc.ageSeconds) s ago) - the robot waits for the owner"
                        }
                    }
                    # Rule 61: a repository held by the owner's transcript alone is free the walk its transcript goes quiet,
                    # not the next time the rank happens to reach it.
                    foreach ($freeKey in @($occupancyState.Keys)) {
                        if ($ownerIn.Contains($freeKey) -or [string]$occupancyState[$freeKey].by -cne 'transcript') { continue }
                        $null = Write-PqEvent -Log $log -Ev 'repo.free' -Run $runId -Repo $freeKey -Worker $slot -D (Get-PqRepoFreeData $occupancyState[$freeKey])
                        $occupancyState.Remove($freeKey)
                        Write-Host "repository $freeKey is free again"
                    }
                }

                # 4. Pending cross-audit check (TASK-FLOW 0.74 section 50 item C), then normal Rank.
                # Outside -NamedTicket and $carryOn, an eligible pending cross-audit runs before new queue work.
                $wasSkipRerank = $rerankAfterSkip
                $rerankAfterSkip = $false
                $rankExclude = @($exclude) + @($transient.Keys) + @($stopTickets)
                $rankOccupied = @($occupied) + @($occupiedMarks.Keys) + @($stopRepos) + @($capRepos)
                $rank = $null
                $activeCacheClaim = $null
                $turnFileDoResSnap = $null
                foreach ($cbk in @($caBackoff.Keys)) { if ($caBackoff[$cbk] -le $nowUtc) { $caBackoff.Remove($cbk) } }
                if ($null -eq $named -and -not $carryOn) {
                    $queueHeldRepos = @()
                    try {
                        $qpCa = Get-PqQueuePath $Registry
                        if ([IO.File]::Exists($qpCa) -and (Test-SzaFunction Get-PqQueueHeldRepos)) { # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                            $queueHeldRepos = @(Get-PqQueueHeldRepos (Read-PqQueueFile -Path $qpCa))
                        }
                    }
                    catch { $queueHeldRepos = @() }
                    $stoppedCaRepos = @()
                    try { $stoppedCaRepos = @(Get-PqStoppedRepos $Registry) } catch { $stoppedCaRepos = @() }
                    $caExclude = [string[]]@(@($stopTickets) + @($caBackoff.Keys))
                    $caCand = Select-PqPendingCrossAuditCandidate -Registry $Registry -HarnessRoot $harness -Occupied $rankOccupied -StoppedRepos $stoppedCaRepos -QueueHeldRepos $queueHeldRepos -StopRepos $stopRepos -StopAgents $stopAgents -StopTickets $stopTickets -CapRepos $capRepos -Exclude $caExclude -OnlyRepo $OnlyRepo -PinnedRepo $OnlyRepo -Log $log -RunId $runId -Slot $slot
                    if ($null -ne $caCand) {
                        $isCrossAuditPass = $true
                        $crossAuditEntry = $caCand.entry
                        $caTitle = if ($caCand.record.PSObject.Properties['name'] -and $caCand.record.name) { [string]$caCand.record.name } elseif ($caCand.record.PSObject.Properties['title'] -and $caCand.record.title) { [string]$caCand.record.title } else { '' }
                        $rank = @{
                            events = @(); skipped = @(); autoSkipReasons = $null; heads = @(); lifts = @(); thrashHeld = @()
                            candidates = @([ordered]@{
                                repo = [string]$caCand.entry.repo
                                id = [string]$caCand.entry.id
                                status = [string]$caCand.record.status
                                title = $caTitle
                                priority = (Get-PqValue $caCand.record 'priority' 50)
                                rule = 'crossAudit'
                            })
                        }
                    }
                }
                if (-not $compactConsole -and -not $isCrossAuditPass -and -not $waiting -and -not $noAgentSaid -and -not $wasSkipRerank) { Write-Host 'ranking the queue' }
                if ($isCrossAuditPass) { }
                elseif ($null -ne $named) {
                    # A named start asks the rank for that one ticket only: no drain carry, no breadth fill.
                    $null = Invoke-PqLoopDirtyDrain -Registry $Registry -HarnessRoot $harness -Immediate -Log
                    $rank = Get-PqNextRank -Registry $Registry -HarnessRoot $harness -Exclude $rankExclude -Occupied $rankOccupied -Slots 1 -StopAfter 1 -NamedTicket $OnlyTicket
                }
                elseif ($carryOn) {
                    # A drain (rule 47) goes on with the ticket whose pass was in flight when it was read, as long as the
                    # repository still offers it; the rank is not asked. Of a STOP or this worker's stop the worker then
                    # ends; of a repository, agent or ticket stop the stop is honoured and the worker takes other work.
                    $dc = $drainCarry -split ':', 2
                    $drec = $byKey[$dc[0]]
                    # A carried ticket that has come back to where it started three times is not offered either (0.51).
                    $carryHeld = @(Get-PqThrashHeld $Registry | Where-Object { $_.key -ceq $drainCarry }).Count -gt 0
                    $dh = if ($null -ne $drec -and -not $carryHeld) { Get-PqPickerHead -RepoPath ([string]$drec.path) -HarnessRoot $harness -ForceId $dc[1] } else { $null }
                    $drainCarry = $null
                    $drainCarryAgent = ''
                    Set-PqWorkerState -Slot $slot
                    if ($null -ne $dh -and $dh.ok -and $null -ne $dh.head) {
                        $rank = @{ events = @(); skipped = @(); autoSkipReasons = $null; candidates = @([ordered]@{ repo = $dc[0]; id = $dc[1]; status = [string]$dh.head.status; title = (Get-PqRankTitle $dh.head); priority = (Get-PqValue $dh.head 'priority') }) }
                        if ($null -ne $carryStop -and $carryStop.kind -ceq 'agent') { $stopAgents = @($stopAgents | Where-Object { $_ -cne $carryStop.target }) }
                    }
                    elseif ($drainNow) {
                        $drainTarget = if ($mine.kind -ceq 'worker') { "worker:$($mine.target)" } else { 'all' }
                        $null = Write-PqEvent -Log $log -Ev 'run.stop' -Run $runId -Worker $slot -D ([ordered]@{ level = 'drain'; target = $drainTarget; reason = 'owner'; passesInFlight = 0 })
                        Complete-PqStop -Stop $mine -Log $log
                        Write-Host "drain: $($dc[0]):$($dc[1]) is not offered any more - stopping"
                        break
                    }
                    else {
                        $null = Write-PqEvent -Log $log -Ev 'run.stop' -Run $runId -Worker $slot -D ([ordered]@{ level = 'drain'; target = "$($carryStop.kind):$($carryStop.target)"; reason = 'owner'; passesInFlight = 0 })
                        Complete-PqStop -Stop $carryStop -Log $log
                        Write-Host "drain of $($carryStop.kind) $($carryStop.target) honoured - $($dc[0]):$($dc[1]) is not offered any more$(if ($carryStop.kind -ceq 'repo') { '; the repository stays on hold until pq release' })"
                        $carryStop = $null
                        continue
                    }
                }
                else {
                    # Rule 52 inside the walk: a head held by a blocker in another project is refused there and the walk
                    # goes on, instead of one whole rank per such head (step 6 below keeps its check as the backstop).
                    $regForFilter = $Registry
                    $xrepoSnaps = @{}
                    $xrepoFilter = { param($k, $i) Get-PqXrepoBlock -Registry $regForFilter -RepoKey $k -TicketId $i -Snapshots $xrepoSnaps }
                    # TASK-FLOW 0.38 section 16: the root of a refused ticket's blocker chain is offered in its place. One
                    # memo per rank, so many tickets behind one blocker cost one chain walk. Without the inbox library (a
                    # test that loads the loop alone) there is no lift and the walk is the one of 0.37.
                    $xrepoLift = $null
                    if ((Test-SzaFunction Get-PqLiftTarget)) {
                        $liftMemo = @{}
                        $xrepoLift = { param($k, $i, $refusal) Get-PqLiftTarget -Registry $regForFilter -Refusal $refusal -Memo $liftMemo -Snapshots $xrepoSnaps }
                    }
                    # Capture live resource and provider snapshots once per turn for opt-in in-rank availability filtering
                    # and reuse the FileDO resources snapshot for memory-floor wait and resource claims.
                    if ((Test-SzaFunction Test-PqFileDoSessionResourcesSupported) -and (Test-SzaFunction Get-SzaFileDoSessionResources)) {
                        try {
                            if (Test-PqFileDoSessionResourcesSupported) {
                                $turnFileDoResSnap = Get-SzaFileDoSessionResources
                            }
                        }
                        catch { $turnFileDoResSnap = $null }
                    }
                    $availResSnap = $null
                    if (Test-SzaFunction Get-PqLiveResourceSnapshot) {
                        try { $availResSnap = Get-PqLiveResourceSnapshot -Registry $Registry -ResourcesSnapshot $turnFileDoResSnap } catch { $availResSnap = $null }
                    }
                    $availProvSnap = $null
                    if (Test-SzaFunction Get-PqLiveProviderSnapshot) {
                        try { $availProvSnap = Get-PqLiveProviderSnapshot -Registry $Registry -Skip $stopAgents } catch { $availProvSnap = $null }
                    }
                    # Section 64 item D: the code the live workers of a domain-mode repository hold, so the walk and the
                    # cached picks go past a ticket that would collide. The assignment decides again under the state lock.
                    $busyDomains = @{}
                    try { $busyDomains = Get-PqBusyDomains -Registry $Registry -ExceptSlot $slot } catch { $busyDomains = @{} }
                    $domainMemo = @{}
                    $cacheCheck = @{}
                    if ($busyDomains.Count -gt 0) {
                        $byKeyForDomains = $byKey
                        $cacheCheck.ResourceCheck = {
                            param($c)
                            $cKey = [string](Get-PqValue $c 'repo' '')
                            if (-not $byKeyForDomains.ContainsKey($cKey)) { return $true }
                            return ($null -eq (Test-PqDomainAvailable -Repo $byKeyForDomains[$cKey] -TicketId ([string](Get-PqValue $c 'id' '')) -Busy $busyDomains -Snapshots $xrepoSnaps -Memo $domainMemo))
                        }
                    }
                    $diskConfig = $null
                    $diskCache = @{}
                    $diskHolds = @{}
                    if (Test-SzaFunction Get-PqDiskBuildHold) { $diskConfig = Get-PqSafetyNetConfig $root }
                    $availFilter = $null
                    if ($null -ne $diskConfig -or $null -ne $availResSnap -or $null -ne $availProvSnap -or $busyDomains.Count -gt 0) {
                        $byKeyForFilter = $byKey
                        $availRoot = $root
                        $availRaterTried = $raterTried
                        # Dynamic scoping (no .GetNewClosure(), per CANONR-0647).
                        $availFilter = {
                            param($k, $i, $head)
                            $rRec = if ($byKeyForFilter.ContainsKey($k)) { $byKeyForFilter[$k] } else { $null }
                            if ($null -eq $rRec) { return $null }
                            $rPath = [string]$rRec.path
                            $domainRow = Test-PqDomainAvailable -Repo $rRec -TicketId $i -Busy $busyDomains -Snapshots $xrepoSnaps -Memo $domainMemo
                            if ($null -ne $domainRow) { return $domainRow }
                            if ($null -ne $diskConfig) {
                                try {
                                    $diskHold = Get-PqDiskBuildHold $rPath $diskConfig $diskCache
                                    if ($null -ne $diskHold) {
                                        $diskVer = [string](Get-PqTicketVerify -RepoPath $rPath -TicketId $i -Snapshots $xrepoSnaps -RepoKey $k)
                                        if (Test-PqBuildPass -Verify $diskVer -RepoPath $rPath) {
                                            $diskHolds["$k`:$i"] = $diskHold
                                            return @{ kind = 'resource'; resource = 'disk'; held = [int][Math]::Floor($diskHold.freeGb); cap = [int]$diskHold.stopGb; verify = $diskVer; busyAgents = [string[]]@(); why = 'disk-low' }
                                        }
                                    }
                                }
                                catch { }
                            }
                            if ($null -ne $availResSnap -and (Test-SzaFunction Get-PqTicketVerify) -and (Test-SzaFunction Test-PqResourceAvailable)) {
                                try {
                                    $ver = Get-PqTicketVerify -RepoPath $rPath -TicketId $i -Snapshots $xrepoSnaps -RepoKey $k
                                    $resCheck = Test-PqResourceAvailable -Snapshot $availResSnap -Verify (Get-PqLaunchVerify $ver)
                                    if (-not $resCheck.ok) {
                                        return @{
                                            kind       = 'resource'
                                            resource   = $resCheck.resource
                                            held       = [int]$resCheck.held
                                            cap        = [int]$resCheck.cap
                                            verify     = [string]$resCheck.verify
                                            busyAgents = [string[]]@()
                                            why        = [string]$resCheck.why
                                        }
                                    }
                                }
                                catch { }
                            }
                            if ($null -ne $availProvSnap -and (Test-SzaFunction Test-PqProviderAvailableForCandidate)) {
                                try {
                                    $repoSnap = $null
                                    if ($xrepoSnaps.ContainsKey($k)) {
                                        $candSnap = $xrepoSnaps[$k]
                                        if ($null -ne $candSnap -and $candSnap -isnot [string] -and $candSnap -isnot [ValueType] -and $candSnap -isnot [Collections.IDictionary] -and $null -ne $candSnap.PSObject.Properties['tickets']) {
                                            $repoSnap = $candSnap
                                        }
                                    }
                                    $lvlInfo = Get-PqTicketLevelInfo -RepoPath $rPath -TicketId $i -Snapshot $repoSnap
                                    $tLevel = if ($lvlInfo.level) { [string]$lvlInfo.level } else { 'medium' }
                                    $tScore = Get-PqInfoGrade $lvlInfo
                                    $raterDue = Test-PqRaterDue -Registry $regForFilter -Info $lvlInfo -Key "$k`:$i" -Tried $availRaterTried
                                    $avoid = Get-PqYieldedAgent -Root $availRoot -RepoKey $k -TicketId $i
                                    $tAllowed = [string[]]@(Get-PqValue $lvlInfo 'agentLane' @())
                                    $provCheck = Test-PqProviderAvailableForCandidate -Snapshot $availProvSnap -Registry $regForFilter -RepoPath $rPath -Level $tLevel -Score $tScore -Avoid $avoid -RaterDue:$raterDue -AllowedAgents $tAllowed
                                    if (-not $provCheck.ok) {
                                        return @{
                                            kind       = 'provider'
                                            resource   = $null
                                            held       = 0
                                            cap        = 0
                                            verify     = ''
                                            busyAgents = [string[]]@($provCheck.busyAgents)
                                            why        = [string]$provCheck.why
                                        }
                                    }
                                }
                                catch { }
                            }
                            return $null
                        }
                    }
                    $null = Invoke-PqLoopDirtyDrain -Registry $Registry -HarnessRoot $harness -Immediate -Log
                    $cacheTtl = if (Test-SzaFunction Get-PqRankCacheTtlSeconds) { Get-PqRankCacheTtlSeconds -Registry $Registry } else { 0 }
                    $cacheEnabled = ($cacheTtl -gt 0) -and (Test-SzaFunction Get-PqRankCacheKey) -and (Test-SzaFunction Try-PqClaimFromRankCache)
                    $cacheOrder = if (Test-SzaFunction Get-PqQueueOrder) { [string](Get-PqQueueOrder $Registry) } else { [string](Get-PqValue $Registry 'queueOrder' 'rank') }
                    if (-not $cacheOrder) { $cacheOrder = 'rank' }
                    $cacheFill = [string](Get-PqValue $Registry 'fill' 'depth')
                    if (-not $cacheFill) { $cacheFill = 'depth' }
                    # Dynamic-scope helper (no .GetNewClosure(), per CANONR-0647) shared between the pinned scope and general fallback.
                    $invokeScopeRank = {
                        param([string]$ScopeRepo)
                        $scopeRepoOnly = if ($ScopeRepo) { @{ OnlyRepo = $ScopeRepo } } else { @{} }
                        $scopeRank = $null
                        $scopeClaim = $null
                        $cacheKeyObj = $null
                        $claimRes = $null
                        if ($cacheEnabled) {
                            try {
                                $cacheKeyObj = Get-PqRankCacheKey -Registry $Registry -PathsCache $pathsCache -Order $cacheOrder -Fill $cacheFill -OnlyRepo $ScopeRepo
                                if ($cacheFill -ceq 'breadth' -and $busyRepos.Count -gt 0) {
                                    $claimRes = Try-PqClaimFromRankCache -Registry $Registry -CacheKey $cacheKeyObj -Slot $slot -Exclude $rankExclude -Occupied (@($rankOccupied) + @($busyRepos)) -ResourceSnapshot $availResSnap @cacheCheck
                                    if (-not $claimRes.hit -and $claimRes.reason -ceq 'exhausted') {
                                        $claimRes = Try-PqClaimFromRankCache -Registry $Registry -CacheKey $cacheKeyObj -Slot $slot -Exclude $rankExclude -Occupied $rankOccupied -ResourceSnapshot $availResSnap @cacheCheck
                                    }
                                }
                                else {
                                    $claimRes = Try-PqClaimFromRankCache -Registry $Registry -CacheKey $cacheKeyObj -Slot $slot -Exclude $rankExclude -Occupied $rankOccupied -ResourceSnapshot $availResSnap @cacheCheck
                                }
                            }
                            catch {
                                $claimRes = $null
                                $cacheKeyObj = $null
                            }
                            if ($null -ne $claimRes -and $claimRes.hit -and $null -ne $claimRes.candidate) {
                                $scopeClaim = $claimRes.claim
                                $scopeRank = @{
                                    events              = @()
                                    skipped             = @()
                                    autoSkipReasons     = $null
                                    heads               = @()
                                    lifts               = @()
                                    thrashHeld          = @()
                                    headRefused         = @()
                                    availabilityRefused = @()
                                    ms                  = $null
                                    fromCache           = $true
                                    candidates          = @($claimRes.candidate)
                                }
                            }
                        }
                        if ($null -eq $scopeRank) {
                            $cacheDepth = 1
                            if ($cacheEnabled -and (Test-SzaFunction Get-PqRankCacheDepth)) {
                                $isMonoScope = [bool]($ScopeRepo -and $byKey.ContainsKey($ScopeRepo) -and (Get-PqRepoConcurrencyMode $byKey[$ScopeRepo]) -ceq 'serial')
                                $cacheDepth = Get-PqRankCacheDepth -Registry $Registry -WorkerFiles $workerFiles -Mono:$isMonoScope
                            }
                            $firstHeadArg = @{}
                            if ($cacheDepth -gt 1 -and $cacheOrder -cne 'list') {
                                $anyConcEnabled = (@($Registry.repos | Where-Object { (Get-PqValue $_ 'enabled' $false) -eq $true -and (Get-PqRepoConcurrencyMode $_) -cne 'serial' }).Count -gt 0)
                                if (-not $anyConcEnabled) { $firstHeadArg.FirstHead = $true }
                            }
                            if ($cacheFill -ceq 'breadth' -and $busyRepos.Count -gt 0) {
                                $scopeRank = Get-PqNextRank -Registry $Registry -HarnessRoot $harness -Exclude $rankExclude -Occupied (@($rankOccupied) + @($busyRepos)) -Slots $cacheDepth -StopAfter $cacheDepth -HeadFilter $xrepoFilter -HeadLift $xrepoLift -AvailabilityFilter $availFilter -PickerCache $turnPickerCache -RankSnapshots $xrepoSnaps @firstHeadArg @scopeRepoOnly
                                if (@($scopeRank.candidates).Count -eq 0) { $scopeRank = $null }
                            }
                            if ($null -eq $scopeRank) { $scopeRank = Get-PqNextRank -Registry $Registry -HarnessRoot $harness -Exclude $rankExclude -Occupied $rankOccupied -Slots $cacheDepth -StopAfter $cacheDepth -HeadFilter $xrepoFilter -HeadLift $xrepoLift -AvailabilityFilter $availFilter -PickerCache $turnPickerCache -RankSnapshots $xrepoSnaps @firstHeadArg @scopeRepoOnly }
                            if ($cacheEnabled -and $null -ne $cacheKeyObj -and @($scopeRank.candidates).Count -gt 0 -and (Test-SzaFunction Write-PqRankCache)) {
                                try {
                                    $verifyMap = @{}
                                    foreach ($rc in @($scopeRank.candidates)) {
                                        $rcRepo = [string](Get-PqValue $rc 'repo' '')
                                        $rcId = [string](Get-PqValue $rc 'id' '')
                                        if (-not $rcRepo -or -not $rcId) { continue }
                                        $rRec = if ($byKey.ContainsKey($rcRepo)) { $byKey[$rcRepo] } else { $null }
                                        if ($null -eq $rRec) { continue }
                                        $rcVer = 'edit'
                                        try { $rcVer = [string](Get-PqTicketVerify -RepoPath ([string]$rRec.path) -TicketId $rcId -Snapshots $xrepoSnaps -RepoKey $rcRepo) }
                                        catch { try { $rcVer = [string](Get-PqTicketVerify -RepoPath ([string]$rRec.path) -TicketId $rcId) } catch { $rcVer = 'edit' } }
                                        $verifyMap["$rcRepo`:$rcId"] = if ($rcVer) { $rcVer } else { 'edit' }
                                    }
                                    $fromMiss = ($null -ne $claimRes -and $claimRes.reason -ceq 'missing')
                                    $writeRes = Write-PqRankCache -Registry $Registry -CacheKey $cacheKeyObj -Rank $scopeRank -WriterSlot $slot -Depth $cacheDepth -ClaimSlot $slot -VerifyMap $verifyMap -FromMiss:$fromMiss
                                    if ($null -ne $writeRes -and $null -ne $writeRes.claim) {
                                        $scopeClaim = $writeRes.claim
                                        # Another worker that walked at the same moment may hold the head: take the claimed entry.
                                        $claimedKey = [string]$writeRes.claim.key
                                        $scopeRank.candidates = @(@($scopeRank.candidates | Where-Object { "$($_.repo):$($_.id)" -ceq $claimedKey }) + @($scopeRank.candidates | Where-Object { "$($_.repo):$($_.id)" -cne $claimedKey }))
                                    }
                                }
                                catch { }
                            }
                        }
                        return @{ rank = $scopeRank; claim = $scopeClaim }
                    }
                    $scopeRes = & $invokeScopeRank $OnlyRepo
                    $rank = $scopeRes.rank
                    $activeCacheClaim = $scopeRes.claim
                    if ($OnlyRepo -and -not $StrictRepo -and ($null -eq $rank -or @($rank.candidates).Count -eq 0)) {
                        $caCand = Select-PqPendingCrossAuditCandidate -Registry $Registry -HarnessRoot $harness -Occupied $rankOccupied -StoppedRepos $stoppedCaRepos -QueueHeldRepos $queueHeldRepos -StopRepos $stopRepos -StopAgents $stopAgents -StopTickets $stopTickets -CapRepos $capRepos -Exclude $caExclude -OnlyRepo '' -PinnedRepo $OnlyRepo -Log $log -RunId $runId -Slot $slot
                        if ($null -ne $caCand) {
                            $isCrossAuditPass = $true
                            $crossAuditEntry = $caCand.entry
                            $caTitle = if ($caCand.record.PSObject.Properties['name'] -and $caCand.record.name) { [string]$caCand.record.name } elseif ($caCand.record.PSObject.Properties['title'] -and $caCand.record.title) { [string]$caCand.record.title } else { '' }
                            $rank = @{
                                events = @(); skipped = @(); autoSkipReasons = $null; heads = @(); lifts = @(); thrashHeld = @()
                                candidates = @([ordered]@{
                                    repo = [string]$caCand.entry.repo
                                    id = [string]$caCand.entry.id
                                    status = [string]$caCand.record.status
                                    title = $caTitle
                                    priority = (Get-PqValue $caCand.record 'priority' 50)
                                    rule = 'crossAudit'
                                })
                            }
                        }
                        else {
                            $scopeRes = & $invokeScopeRank ''
                            $rank = $scopeRes.rank
                            $activeCacheClaim = $scopeRes.claim
                        }
                    }
                    if (-not $isCrossAuditPass) {
                        $liftRows = @{}
                        foreach ($lf in @(Get-PqValue $rank 'lifts' @())) { $liftRows[[string]$lf.blocked] = $lf }
                        foreach ($hr in @(Get-PqValue $rank 'headRefused' @())) {
                            $xb = $hr.refusal
                            $xbKey = "$($hr.repo):$($hr.id)"
                            $lf = if ($liftRows.ContainsKey($xbKey)) { $liftRows[$xbKey] } else { $null }
                            $rootKey = if ($null -ne $lf) { [string]$lf.root } else { '' }
                            # What became of the root is part of the key (CANONR-0196 C-G11): a root first offered and later
                            # refused by a gate (idle-hold, a status) is reported again with the gate's word (0.38 section 16).
                            $liftKey = if ($null -eq $lf) { '' } elseif ($lf.offered) { 'offered' } else { "notOffered:$([string]$lf.why)" }
                            # Not added to $exclude: keeping the refused ticket in the walk lets -HeadFilter and -HeadLift offer
                            # its chain root on every turn while the blocker holds; $xblocked keeps the notice and event once per
                            # (blocker, root, outcome).
                            if ($xblocked.ContainsKey($xbKey) -and $xblocked[$xbKey].blocker -ceq $xb.blocker -and [string]$xblocked[$xbKey].root -ceq $rootKey -and [string]$xblocked[$xbKey].lift -ceq $liftKey) { continue }
                            $xblocked[$xbKey] = @{ repo = [string]$hr.repo; id = [string]$hr.id; blocker = $xb.blocker; root = $rootKey; lift = $liftKey }
                            # The root of the chain and what became of it (TASK-FLOW 0.38 section 16): optional keys of the event
                            # and a tail of the printed line, so the owner sees what the waiting ticket is really waiting for.
                            $xd = [ordered]@{ blocked = $xbKey; blocker = $xb.blocker; state = $xb.state; blockerStatus = $xb.status }
                            $liftTail = ''
                            if ($null -ne $lf) {
                                $xd.root = [string]$lf.root
                                $xd.rootStatus = [string]$lf.status
                                $xd.lift = $(if ($lf.offered) { 'offered' } else { 'notOffered' })
                                if (-not $lf.offered) { $xd.liftWhy = [string]$lf.why }
                                $liftTail = "; root $($lf.root) ($($lf.status)): " + $(if ($lf.offered) { 'offered first' } else { "not worked ($($lf.why))" })
                            }
                            # Written when the result is news to the log, whichever worker saw it (TASK-FLOW 0.51 item E).
                            if (Request-PqSay 'xrepo-said' $xbKey (Get-PqXrepoSignature $xd)) {
                                $null = Write-PqEvent -Log $log -Ev 'xrepo.resolve' -Run $runId -Repo $hr.repo -Id $hr.id -Worker $slot -D $xd
                                if ($xb.state -ceq 'cycle') { $null = Write-PqEvent -Log $log -Ev 'xrepo.cycle' -Run $runId -Worker $slot -D ([ordered]@{ members = @($xbKey, $xb.blocker) }) }
                                $null = Write-PqEvent -Log $log -Ev 'ticket.blocked' -Run $runId -Repo $hr.repo -Id $hr.id -Worker $slot -D ([ordered]@{ status = [string]$hr.status; why = (ConvertTo-PqCut $xb.why 80); blocker = $xb.blocker })
                            }
                            Write-Host "ticket $xbKey waits on $($xb.blocker) ($($xb.state): $($xb.why))$liftTail"
                        }
                    }
                }
                # TASK-FLOW 0.51 item D / 0.59 section 35: the hold or quarantine of a ticket that advances nothing is written once per newest counted run / quarantine reason.
                foreach ($th in @(Get-PqValue $rank 'thrashHeld' @())) {
                    $isQ = [bool](Get-PqValue $th 'quarantined' $false)
                    $qReason = [string](Get-PqValue $th 'reason' 'stuck-offers')
                    if (-not (Request-PqSay 'thrash-said' $th.key "$($th.newest)|$isQ|$qReason")) { continue }
                    $evD = [ordered]@{ passes = $th.passes; window = $(if ($isQ) { $script:PqQuarantineDays * 1440 } else { $script:PqOfferHours * 60 }); statuses = @($th.statuses) }
                    if ($isQ) {
                        $evD.quarantined = $true
                        $evD.reason = $qReason
                        $evD.unmovedMinutes = [double](Get-PqValue $th 'unmovedMinutes' 0)
                        $evD.noProgressStreak = [int](Get-PqValue $th 'noProgressStreak' 0)
                        $evD.thrashCount = [int](Get-PqValue $th 'thrashCount' 0)
                    }
                    $null = Write-PqEvent -Log $log -Ev 'ticket.thrash' -Run $runId -Repo $th.repo -Id $th.id -Worker $slot -D $evD
                    if ($isQ) {
                        Write-Host "ticket $($th.key) quarantined ($qReason, $($th.passes) offers in $($script:PqQuarantineDays)d) - held until you edit its spec, run 'pq release $($th.key)' or 'pq start -Ticket $($th.key)'"
                    }
                    else {
                        Write-Host "ticket $($th.key) came back to where it started in $($th.passes) offers of the last $($script:PqOfferHours) h - held until they age out or its spec is edited"
                    }
                }

                # Rule 58 (S0082): every rank is one picker call of the hour's poll.summary; a drain carry ranks nothing.
                $rankMs = Get-PqValue $rank 'ms'
                if ($null -ne $rankMs) { Add-PqPickerStat -Stats $pollStats -Log $log -Ms ([double]$rankMs) }
                foreach ($e in @($rank.events)) {
                    if ($e.ev -ceq 'queue.row') {
                        $rowKey = if ($null -ne $e.d.line -and [string]$e.d.line -ne '' -and [string]$e.d.line -ne '0') { [string]$e.d.line } else { "$($e.d.kind):$($e.d.text)" }
                        $rowSig = "$($e.d.kind)|$($e.d.text)"
                        if ($loggedBadQueueRows.ContainsKey($rowKey) -and $loggedBadQueueRows[$rowKey] -ceq $rowSig) {
                            continue
                        }
                        $loggedBadQueueRows[$rowKey] = $rowSig
                    }
                    $null = Write-PqEvent -Log $log -Ev $e.ev -Run $runId -Worker $slot -D $e.d
                }

                # A repository's own shared stop file (rule 26) takes it out of the rank without a word: no event names it, and
                # a freeze that expired while nobody opened the repository leaves its stop in place for good - the freeze is
                # cleared only when something reads it, and a repository the robot skips is never read. Said once per change,
                # on the console like an occupied repository (the event catalog has no value for it), with the file's age.
                $stoppedNow = @{}
                foreach ($sk in @($rank.skipped)) { if ([string](Get-PqValue $sk 'why' '') -ceq 'stopped') { $stoppedNow[[string]$sk.repo] = $true } }
                foreach ($sk in @($stoppedNow.Keys)) {
                    if ($stopNoticeState.ContainsKey($sk)) { continue }
                    $stopNoticeState[$sk] = $true
                    # Its own local name: $stopPath is the portfolio's STOP for the whole run, and this block must not rebind it.
                    $repoStop = ''
                    $stopAge = ''
                    try {
                        $repoStop = [string](Get-PqRepoPaths -RepoPath ([string]$byKey[$sk].path)).StopFile
                        $repoStopInfo = Get-SzaFileDoFileInfo -Path $repoStop
                        if ($null -ne $repoStopInfo -and $null -ne $repoStopInfo.ModTimeUtc) {
                            $stopAge = ' (written {0:N1} h ago)' -f (([DateTime]::UtcNow - $repoStopInfo.ModTimeUtc).TotalHours)
                        }
                    }
                    catch { }
                    Write-Host "repository $sk is stopped - its own stop file $repoStop$stopAge; the robot takes no ticket there until it is gone (a release freeze clears it when read after its expiry: run the repository's release-freeze Status; or delete the file)"
                }
                foreach ($sk in @($stopNoticeState.Keys)) { if (-not $stoppedNow.ContainsKey($sk)) { $stopNoticeState.Remove($sk) } }

                # Emit deduplicated resource.wait and dispatch.skip (resource) for in-rank resource skips (PQ-RES03), and
                # dispatch.skip (domainConflict), told again only when another ticket holds the domains.
                $availRefused = @(Get-PqValue $rank 'availabilityRefused' @())
                $waitSkips = [Collections.Generic.List[object]]::new()
                foreach ($ar in $availRefused) {
                    if ($null -eq $ar -or [string](Get-PqValue $ar 'kind' '') -cnotin @('resource', 'domain')) { continue }
                    $arRepo = [string](Get-PqValue $ar 'repo' '')
                    $arId = [string](Get-PqValue $ar 'id' '')
                    if (-not $arRepo -or -not $arId) { continue }
                    $arTk = "$arRepo`:$arId"
                    $arWhy = [string](Get-PqValue $ar 'why' 'resource')
                    if (-not $arWhy) { $arWhy = 'resource' }
                    $arRes = [string](Get-PqValue $ar 'resource' '')
                    $arVer = [string](Get-PqValue $ar 'verify' '')
                    $arHeld = [int](Get-PqValue $ar 'held' 0)
                    $arCap = [int](Get-PqValue $ar 'cap' 0)
                    if ($arWhy -ceq 'disk-low') {
                        $arHold = if ($diskHolds.ContainsKey($arTk)) { $diskHolds[$arTk] } else { Get-PqValue $ar 'hold' $null }
                        if ($null -ne $arHold) {
                            Send-PqDiskHold -State $resourceWaitState -Log $log -RunId $runId -Slot $slot -RepoKey $arRepo -TicketId $arId -Verify $arVer -Hold $arHold
                        }
                        continue
                    }
                    $emitResWait = Test-PqResourceWaitEventDue -State $resourceWaitState -TicketKey $arTk -Why $arWhy -Resource $arRes -Verify $arVer -Held $arHeld -Cap $arCap
                    if ($emitResWait) {
                        $null = Write-PqEvent -Log $log -Ev 'dispatch.skip' -Run $runId -Repo $arRepo -Id $arId -Worker $slot -D ([ordered]@{ why = $arWhy })
                        if ($arWhy -ceq 'resource') {
                            $null = Write-PqEvent -Log $log -Ev 'resource.wait' -Run $runId -Repo $arRepo -Id $arId -Worker $slot -D ([ordered]@{ resource = $arRes; verify = $arVer; held = $arHeld; cap = $arCap })
                        }
                    }
                    $waitSkips.Add(@{ repo = $arRepo; id = $arId; why = $arWhy; resource = $arRes; held = $arHeld; cap = $arCap; news = $emitResWait })
                }
                foreach ($line in @(Get-PqWaitSkipLines -Refused $waitSkips.ToArray())) { Write-Host $line }

                # 5. Handle empty candidates
                if (@($rank.candidates).Count -eq 0) {
                    $turnPickerCache.Clear()
                    $noAgentSaid = ''
                    if ($null -ne $named) {
                        # Never waits and never takes another ticket: the loop's own mark (a blocker, a resource, the
                        # owner's occupancy, the worker cap) first, then what the rank said about the named ticket.
                        $namedFail = Get-PqNamedNotRunReason -Rank $rank -Key $named.repo -Id $named.id -Marks @{ xblocked = $xblocked; transient = $transient; occupied = $occupiedMarks; exclude = @($exclude) }
                        $null = Write-PqEvent -Log $log -Ev 'run.stop' -Run $runId -Worker $slot -D ([ordered]@{ level = 'drain'; reason = 'owner'; passesInFlight = 0 })
                        break
                    }
                    if ($Drain) {
                        if ($passCount -eq 0) { Write-Host 'nothing to do' }
                        $null = Write-PqEvent -Log $log -Ev 'run.stop' -Run $runId -Worker $slot -D ([ordered]@{
                            level = 'drain'
                            reason = 'owner'
                            passesInFlight = 0
                        })
                        $exitCode = if ($passCount -gt 0) { 0 } else { 3 }
                        break
                    }

                    # Wait (rules 41, 58; R29-R34). The wait costs no agent and no picker: once per poll the files a change in
                    # which could make a ticket offerable are compared with what they were at the last rank (their sizes and
                    # write times, nothing is parsed). A change is not acted on at once but after one more quiet poll
                    # (R32: the owner who just captured a Draft may still be editing it); a rank also runs every tenth
                    # poll with no change, because some eligibility is time-based (an idle hold, an agent's limit, the
                    # owner's occupancy window), and every poll while the loop itself holds something back for a moment.
                    $poll = if ($PollSeconds -gt 0) { $PollSeconds } else { [int]$Registry.pollSeconds }
                    $nowUtc = [DateTime]::UtcNow
                    $whyCounts = Get-PqWaitReasons -Rank $rank -Dropped $drops.Count -Xrepo $xblocked.Count -Transient $transient -Thrash @(Get-PqValue $rank 'thrashHeld' @()).Count
                    if ($occupiedMarks.Count -gt 0 -and -not $whyCounts.Contains('occupied')) { $whyCounts['occupied'] = $occupiedMarks.Count; [void]$whyCounts.Remove('none') }
                    foreach ($ar in $availRefused) {
                        if ($null -eq $ar) { continue }
                        $arKind = [string](Get-PqValue $ar 'kind' '')
                        $arWhy = [string](Get-PqValue $ar 'why' '')
                        $reasonKey = if ($arKind -ceq 'resource') { 'resource' } elseif ($arKind -ceq 'provider') { 'noAgent' } elseif ($arWhy) { $arWhy } else { '' }
                        if ($reasonKey) {
                            if ($whyCounts.Contains($reasonKey)) { $whyCounts[$reasonKey] = [int]$whyCounts[$reasonKey] + 1 }
                            else { $whyCounts[$reasonKey] = 1 }
                            [void]$whyCounts.Remove('none')
                        }
                    }
                    # The console line speaks the owner's words (held, frozen, disabled); the event below keeps $whyCounts.
                    $waitWords = Get-PqWaitWords -Rank $rank -Why $whyCounts
                    $waitSummary = (@($waitWords.Keys | ForEach-Object { "$_ $($waitWords[$_])" }) -join ', ')
                    $transientBusySet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                    $transientBusyList = [Collections.Generic.List[string]]::new()
                    foreach ($trVal in @($transient.Values)) {
                        if ($null -eq $trVal -or [string](Get-PqValue $trVal 'why' '') -cne 'noAgent') { continue }
                        foreach ($ba in @(Get-PqValue $trVal 'busyAgents' @())) {
                            $bas = [string]$ba
                            if ($bas -and $transientBusySet.Add($bas)) { $transientBusyList.Add($bas) }
                        }
                    }
                    foreach ($ar in $availRefused) {
                        if ($null -eq $ar) { continue }
                        $arWhy = [string](Get-PqValue $ar 'why' '')
                        if ($arWhy -cin @('maxParallel', 'spilloverRefused')) {
                            foreach ($ba in @(Get-PqValue $ar 'busyAgents' @())) {
                                $bas = [string]$ba
                                if ($bas -and $transientBusySet.Add($bas)) { $transientBusyList.Add($bas) }
                            }
                        }
                    }
                    $transientBusyAgents = [string[]]@($transientBusyList)
                    if ($transientBusyAgents.Count -gt 0) {
                        foreach ($ba in $transientBusyAgents) { $slotYielded.Remove($ba) }
                        $keepSince = if ($slotWaitSince -and @($slotWaitAgents | Where-Object { $transientBusyAgents -ccontains $_ }).Count -gt 0) { $slotWaitSince } else { '' }
                        $slotWaitSince = Set-PqWorkerWait -Slot $slot -Agents $transientBusyAgents -Since $keepSince
                        $slotWaitAgents = @($transientBusyAgents)
                        $poll = [Math]::Min($poll, $script:PqSlotWaitPollSeconds)
                        $primaryBusy = $transientBusyAgents[0]
                        $waitersNow = @(Get-PqProviderWaiters -Agent $primaryBusy)
                        $posNow = Get-PqWaiterPosition -Waiters $waitersNow -Slot $slot
                        $consoleWaitLine = Format-PqSlotWaitLine -Agent $primaryBusy -Position $posNow -PollSeconds $poll
                    }
                    else {
                        if ($slotWaitSince) {
                            Clear-PqWorkerWait -Slot $slot
                            $slotWaitSince = ''
                            $slotWaitAgents = @()
                        }
                        $consoleWaitLine = "waiting for tickets (poll ${poll}s) - nothing offerable: $waitSummary"
                    }
                    $null = Write-PqEvent -Log $log -Ev 'wait.enter' -Run $runId -Worker $slot -D ([ordered]@{ open = 0; why = $whyCounts })
                    if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient }
                    Invoke-PqTurnMemoryTrim -PickerCache $turnPickerCache -RankSnapshots $xrepoSnaps
                    if (-not $waiting -or $consoleWaitLine -cne $waitSaid) {
                        if ($compactConsole) {
                            Write-PqPickupLine 'wait' $consoleWaitLine 'DarkGray'
                            try { $host.UI.RawUI.WindowTitle = "[pq$slot] waiting (idle)" } catch { }
                        }
                        else { Write-Host $consoleWaitLine }
                        $waiting = $true
                        $waitSaid = $consoleWaitLine
                    }
                    if (Test-SzaFunction Start-PqPreRaterIfNeeded) { $null = Start-PqPreRaterIfNeeded -Registry $Registry -HarnessRoot $harness -Throttle }
                    $waitSw = [Diagnostics.Stopwatch]::StartNew()
                    $trigger = 'heartbeat'
                    while ($true) {
                        $sliceMs = if ($transientBusyAgents.Count -gt 0 -and $script:PqSlotWaitPollMsOverride -gt 0) { [long]$script:PqSlotWaitPollMsOverride } elseif ($script:PqWaitPollMsOverride -gt 0) { [long]$script:PqWaitPollMsOverride } else { [long]$poll * 1000 }
                        $sliceEnd = $waitSw.ElapsedMilliseconds + $sliceMs
                        $interrupted = $false
                        while ($waitSw.ElapsedMilliseconds -lt $sliceEnd) {
                            if ([IO.File]::Exists($stopPath) -or $null -ne (Get-PqApplicableStop -Stops @(Get-PqStopFiles) -Slot $slot)) { $trigger = 'owner'; $interrupted = $true; break } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                            if ($null -ne $Until -and [DateTime]::Now -ge $Until) { $trigger = 'until'; $interrupted = $true; break }
                            $sliceWaitMs = [Math]::Min([int]$script:PqIdleWaitSliceMs, [Math]::Max(50, [int]($sliceEnd - $waitSw.ElapsedMilliseconds)))
                            # CANONR-1539: a status move ends the wait at once; a text edit is left to the poll below.
                            $moved = Wait-SzaTicketMove -Milliseconds $sliceWaitMs
                            if ($null -eq $moved) {
                                if ($sliceWaitMs -ge 1000) { Wait-SzaFileDoDuration -Duration "${sliceWaitMs}ms" }
                                else { Start-Sleep -Milliseconds $sliceWaitMs }
                            }
                            $null = Invoke-PqLoopDirtyDrain -Registry $Registry -HarnessRoot $harness -DebounceMs 2500 -MaxWaitMs 10000 -Log
                            if ($moved) {
                                $trigger = 'change'; $interrupted = $true; $settling = $false; $settlePolls = 0
                                Add-PqPollStat -Stats $pollStats -Log $log -Rerank
                                break
                            }
                        }
                        if ($interrupted) { break }
                        try { Update-PqWorkerSeen -Slot $slot } catch { }
                        $null = Invoke-PqLoopDirtyDrain -Registry $Registry -HarnessRoot $harness -DebounceMs 2500 -MaxWaitMs 10000 -Log
                        $fpNow = Get-PqFingerprint -Registry $Registry -PathsCache $pathsCache -Extra (Get-PqDropFingerprint $drops)
                        $cmp = Compare-PqFingerprint $lastFp $fpNow
                        if ($cmp.changed) {
                            $lastFp = $fpNow
                            $settling = $true
                            Add-PqPollStat -Stats $pollStats -Log $log -Change
                            $null = Write-PqEvent -Log $log -Ev 'poll.change' -Run $runId -Worker $slot -D ([ordered]@{ files = @($cmp.files); repos = @($cmp.repos) })
                            if (@($cmp.files) -contains 'ledger' -or @($cmp.files) -contains 'archive') {
                                $null = Invoke-PqLedgerWatch -Registry $Registry -Log $log -Run $runId -Worker $slot -Repos @($cmp.repos) -PathsCache $pathsCache
                            }
                            # Robots at work write their ledgers every minute, so a quiet poll may never come and a free
                            # worker would wait for ever: after three changing polls in a row it ranks anyway.
                            if (++$settlePolls -lt 3) { continue }
                            $settlePolls = 0
                            $settling = $false
                            $trigger = 'change'
                            Add-PqPollStat -Stats $pollStats -Log $log -Rerank
                            break
                        }
                        $settlePolls = 0
                        if ($settling) {
                            $settling = $false
                            $trigger = 'change'
                            Add-PqPollStat -Stats $pollStats -Log $log -Rerank
                            break
                        }
                        $quietPolls++
                        $pollUtc = [DateTime]::UtcNow
                        $markDue = $false
                        foreach ($mk in @($occupiedMarks.Keys)) { if ($occupiedMarks[$mk].until -le $pollUtc) { $markDue = $true; break } }
                        if (-not $markDue) {
                            foreach ($mk in @($transient.Keys)) {
                                $tr = $transient[$mk]
                                if ($tr.until -le $pollUtc) { $markDue = $true; break }
                                if ([string]$tr.why -ceq 'noAgent' -and $tr.repoPath) {
                                    $trAllowed = [string[]]@(Get-PqValue $tr 'allowedAgents' @())
                                    if ($null -ne (Select-PqAgent -Registry $Registry -RepoPath ([string]$tr.repoPath) -Level ([string]$tr.level) -Skip $stopAgents -Score ([int]$tr.score) -Avoid ([string]$tr.avoid) -AllowedAgents $trAllowed).agent) {
                                        $markDue = $true; break
                                    }
                                }
                            }
                        }
                        if (-not $markDue -and $transientBusyAgents.Count -gt 0 -and (Test-SzaFunction Get-PqAgentLiveCount)) {
                            foreach ($ba in $transientBusyAgents) {
                                $baRec = @($Registry.agents | Where-Object { [string](Get-PqValue $_ 'name' '') -ceq $ba }) | Select-Object -First 1
                                $baCap = if ($null -ne $baRec) { [int](Get-PqValue $baRec 'maxParallel' 1) } else { 1 }
                                if ((Invoke-PqAgentLiveCount -Name $ba -AgentRecord $baRec -Registry $Registry) -lt $baCap) { $markDue = $true; break }
                            }
                        }
                        if ($markDue -or $quietPolls -ge 10) {
                            $quietPolls = 0
                            $trigger = 'heartbeat'
                            Add-PqPollStat -Stats $pollStats -Log $log -Rerank -HeartbeatRerank
                            break
                        }
                        Add-PqPollStat -Stats $pollStats -Log $log -SkippedUnchanged
                    }
                    $waitSw.Stop()
                    $null = Write-PqEvent -Log $log -Ev 'wait.exit' -Run $runId -Worker $slot -D ([ordered]@{
                        waited = [Math]::Round($waitSw.ElapsedMilliseconds / 1000, 1)
                        trigger = $trigger
                    })
                    # A stop or the end time is acted on at the top of the next turn, with its own event.
                    continue
                }

                # 6. We have a candidate
                $cand = $rank.candidates[0]
                # A named start runs the named ticket or nothing: the rank offers that one entry, and this is the guard.
                if ($null -ne $named -and ([string]$cand.repo -cne $named.repo -or [string]$cand.id -cne $named.id)) {
                    $namedFail = "the rank offered $($cand.repo):$($cand.id) instead - not taken"
                    break
                }
                if ($waiting) {
                    if ($compactConsole) { Write-PqPickupLine 'pickup' 'queue resumed' 'DarkCyan' }
                    else { Write-Host 'queue resumed' }
                    $waiting = $false
                }
                $repoKey = [string]$cand.repo
                $ticketId = [string]$cand.id
                $ticketTitle = [string]$cand.title
                $repoRec = $byKey[$repoKey]
                $turnRepo = $repoKey
                $turnId = $ticketId
                $repoPath = [string]$repoRec.path
                $turnPath = $repoPath
                $isConcurrent = (Get-PqRepoConcurrencyMode $repoRec) -cne 'serial'

                # Rule 52: a blocker in another repository that is not released keeps the ticket out; rank again at once.
                if (-not $isCrossAuditPass) {
                    $xb = Get-PqXrepoBlock -Registry $Registry -RepoKey $repoKey -TicketId $ticketId
                    if ($null -ne $xb) {
                        $xbKey = "$repoKey`:$ticketId"
                        if ($null -ne $activeCacheClaim) {
                            try { $null = Clear-PqRankCache -TicketKey $xbKey } catch { }
                            $activeCacheClaim = $null
                        }
                        $exclude.Add($xbKey)
                        $xblocked[$xbKey] = @{ repo = $repoKey; id = $ticketId; blocker = $xb.blocker }
                        $xd = [ordered]@{ blocked = $xbKey; blocker = $xb.blocker; state = $xb.state; blockerStatus = $xb.status }
                        # This look knows no chain root, so a result already said with one is no news.
                        if (Request-PqSay 'xrepo-said' $xbKey (Get-PqXrepoSignature $xd -Head) -Prefix) {
                            $null = Write-PqEvent -Log $log -Ev 'xrepo.resolve' -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -D $xd
                            if ($xb.state -ceq 'cycle') { $null = Write-PqEvent -Log $log -Ev 'xrepo.cycle' -Run $runId -Worker $slot -D ([ordered]@{ members = @($xbKey, $xb.blocker) }) }
                            $null = Write-PqEvent -Log $log -Ev 'ticket.blocked' -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -D ([ordered]@{ status = [string]$cand.status; why = (ConvertTo-PqCut $xb.why 80); blocker = $xb.blocker })
                        }
                        Write-Host "ticket $xbKey waits on $($xb.blocker) ($($xb.state): $($xb.why))"
                        $rerankAfterSkip = $true
                        continue
                    }
                    # A ticket the log last called blocked is offered now: its release is written, whoever held it before.
                    $null = Write-PqUnblocked -Log $log -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot
                }

                # Rule 61: the robot yields to the owner. A live manual session (a transcript written within
                # occupiedMinutes, a live lease no pass holds) means no pass is launched; the repository is looked
                # at again in half a minute, and the next repository of the rank is tried meanwhile.
                $namedRepo = [bool]$OnlyRepo -and $repoKey -ieq $OnlyRepo
                $occ = Get-PqRepoOccupancy -Repo $repoRec -Registry $Registry -HarnessRoot $harness -SkipTranscript:$namedRepo -TicketId $ticketId
                if ($occ.occupied) {
                    if ($null -ne $activeCacheClaim) {
                        try { $null = Clear-PqRankCache -RepoKey $repoKey } catch { }
                        $activeCacheClaim = $null
                    }
                    $occupiedMarks[$repoKey] = @{ until = [DateTime]::UtcNow.AddSeconds([Math]::Max(30, [int](Get-PqValue $occ 'freeInSeconds' 0))); why = 'occupied' }
                    if (-not $occupancyState.ContainsKey($repoKey)) {
                        $occupancyState[$repoKey] = New-PqOccupancyMark $occ
                        $null = Write-PqEvent -Log $log -Ev 'repo.occupied' -Run $runId -Repo $repoKey -Worker $slot -D ([ordered]@{ by = $occ.by; holderKind = $occ.holderKind; age = $occ.ageSeconds })
                        Write-Host "repository $repoKey is occupied ($($occ.by), $($occ.ageSeconds) s ago) - the robot waits for the owner"
                    }
                    $null = Write-PqEvent -Log $log -Ev 'dispatch.skip' -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -D ([ordered]@{ why = 'occupied' })
                    $rerankAfterSkip = $true
                    continue
                }
                if ($occupancyState.ContainsKey($repoKey)) {
                    $null = Write-PqEvent -Log $log -Ev 'repo.free' -Run $runId -Repo $repoKey -Worker $slot -D (Get-PqRepoFreeData $occupancyState[$repoKey])
                    $occupancyState.Remove($repoKey)
                    Write-Host "repository $repoKey is free again"
                }

                $rec = Get-PqTicketRecord -RepoPath $repoPath -Id $ticketId -HarnessRoot $harness
                if (-not $ticketTitle) {
                    if ($rec -and $rec.name) { $ticketTitle = [string]$rec.name }
                    elseif ($rec -and $rec.title) { $ticketTitle = [string]$rec.title }
                }
                $ticketStatus = if ($rec -and $rec.status) { [string]$rec.status } else { '' }
                if (-not $ticketTitle -or -not $ticketStatus) {
                    try {
                        $repoPaths = Get-PqRepoPaths -RepoPath $repoPath
                        $planDir = $repoPaths.SpecsDir
                        if ([IO.Directory]::Exists($planDir)) { # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                            $files = @(Get-SzaFileDoChildFiles -Path $planDir -Filter "$ticketId*.md" -IncludeHidden | ForEach-Object { $_.FullName })
                            if ($files.Length -gt 0) {
                                # FileDO read-text / ReadAllLines closes the handle immediately so the robot's own
                                # write of this ticket's spec is never blocked.
                                foreach ($line in @(Get-SzaFileDoTextLines -Path $files[0])) {
                                    if (-not $ticketTitle -and $line -match '^#\s+(?:' + [regex]::Escape($ticketId) + '\s*[-:]\s*)?(?<title>.+)$') {
                                        $ticketTitle = $Matches['title'].Trim()
                                    }
                                    if (-not $ticketStatus -and $line -match '^\*\*Status:\*\*\s*(.+)$') {
                                        $ticketStatus = $Matches[1].Trim()
                                    }
                                    if ($ticketTitle -and $ticketStatus) { break }
                                }
                            }
                        }
                    } catch { }
                }

                # The agent of this pass (rule 42): the first of agentOrder that is not held, under its maxParallel, admits
                # the ticket's level and can reach the repository's pipeline. No declared level runs at medium (rule 51).
                # TASK-FLOW 0.32 (S0139): the grade decides too - an agent with no route for it is passed over
                # (aboveCeiling), and an ungraded ticket is graded once by the registry's raters first (rule 71).
                # CANONR-0681: a changed CLI version is checked before this pass and before its rating.
                Update-PqClaudeMode -Registry $Registry
                $levelInfo = Get-PqTicketLevelInfo -RepoPath $repoPath -TicketId $ticketId
                $allowedAgents = [string[]]@(Get-PqValue $levelInfo 'agentLane' @())
                $ticketRated = $false
                if ($isCrossAuditPass) {
                    $ticketLevel = [string]$levelInfo.level
                    $ticketScore = [int]$caCand.pick.score
                    $pick = $caCand.pick
                    # The header can change while the candidate waits for admission.
                    if ($allowedAgents.Count -gt 0 -and $allowedAgents -cnotcontains $pick.agent) {
                        $caBackoff["$repoKey`:$ticketId"] = [DateTime]::UtcNow.AddSeconds(60)
                        $rerankAfterSkip = $true
                        continue
                    }
                }
                else {
                    # CANONR-1261: a background grade whose spec the owner changed since is rated again.
                    $staleHash = ''
                    if ((Test-SzaFunction Get-PqStaleRatingHash) -and @(Get-PqRaters $Registry).Count -gt 0 -and -not $levelInfo.pinned -and -not $raterTried.ContainsKey("$repoKey`:$ticketId")) {
                        $staleHash = Get-PqStaleRatingHash -Key "$repoKey`:$ticketId" -SpecPath $levelInfo.spec
                    }
                    if ($staleHash -or (Test-PqRaterDue -Registry $Registry -Info $levelInfo -Key "$repoKey`:$ticketId" -Tried $raterTried)) {
                        if ($compactConsole) { Write-PqPickupLine 'pickup' "rating $repoKey`:$ticketId (ungraded).." 'DarkCyan' }
                        $rateRes = Invoke-PqTicketRating -Registry $Registry -Info $levelInfo -RepoKey $repoKey -TicketId $ticketId -Log $log -Run $runId -Worker $slot -StaleHash $staleHash
                        if ($staleHash -and $rateRes.ok) { Set-PqPreRate -Key "$repoKey`:$ticketId" -Hash (Get-PqSpecOwnerHash -SpecPath $levelInfo.spec) }
                        $raterTried["$repoKey`:$ticketId"] = $true
                        if ($rateRes.ok) { $ticketRated = $true }
                        # Read again whatever the answer: another worker may have graded the ticket meanwhile.
                        $levelInfo = Get-PqTicketLevelInfo -RepoPath $repoPath -TicketId $ticketId
                        if ($compactConsole -and $rateRes.ok) {
                            $ratedScore = Get-PqInfoGrade $levelInfo
                            Write-PqPickupLine 'pickup' "rated $repoKey`:$ticketId -> grade $ratedScore ($($levelInfo.level))" 'DarkCyan'
                        }
                    }
                    $ticketLevel = [string]$levelInfo.level
                    $ticketScore = Get-PqInfoGrade $levelInfo
                    $allowedAgents = [string[]]@(Get-PqValue $levelInfo 'agentLane' @())
                    # TASK-FLOW 0.78 section 54 item D: the pass after a yield goes to another agent, unless the owner named the ticket.
                    $avoidAgent = if ($null -ne $named) { '' } else { Get-PqYieldedAgent -Root $root -RepoKey $repoKey -TicketId $ticketId }
                    $pick = Select-PqAgent -Registry $Registry -RepoPath $repoPath -Level $(if ($ticketLevel) { $ticketLevel } else { 'medium' }) -Skip $stopAgents -Score $ticketScore -Avoid $avoidAgent -AllowedAgents $allowedAgents
                }
                # A pass-over is one event per ranking for every reason but a limit, which is written when its hold starts
                # and ends (TASK-FLOW 0.50).
                foreach ($fb in @(Get-PqRankingFallbacks $pick)) {
                    $null = Write-PqEvent -Log $log -Ev 'agent.fallback' -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -D ([ordered]@{ from = $fb.from; to = $pick.agent; repo = $repoKey; id = $ticketId; why = $fb.why })
                }
                # TASK-FLOW 0.75 section 51 item E: a pick whose score is not the grade in the spec header is never launched.
                if (-not $isCrossAuditPass -and $pick.agent -and -not (Test-PqPickScore $levelInfo $pick)) {
                    if ($null -ne $activeCacheClaim) {
                        try { $null = Release-PqRankCacheClaim -Slot $slot -RepoKey $repoKey -TicketId $ticketId } catch { }
                        $activeCacheClaim = $null
                    }
                    $null = Write-PqEvent -Log $log -Ev 'dispatch.skip' -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -D ([ordered]@{ why = 'scoreMismatch' })
                    $mismatch = "the router was given score $($pick.score), the spec header says grade $($levelInfo.grade)"
                    Write-Host "ticket $repoKey`:$ticketId - not launched: $mismatch" -ForegroundColor Yellow
                    if ($null -ne $named) { $namedFail = $mismatch; break }
                    $transient["$repoKey`:$ticketId"] = @{ until = [DateTime]::UtcNow.AddMinutes(10); why = 'scoreMismatch' }
                    $rerankAfterSkip = $true
                    continue
                }
                if (-not $pick.agent) {
                    if ($null -ne $activeCacheClaim) {
                        try { $null = Release-PqRankCacheClaim -Slot $slot -RepoKey $repoKey -TicketId $ticketId } catch { }
                        $activeCacheClaim = $null
                    }
                    $null = Write-PqEvent -Log $log -Ev 'dispatch.skip' -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -D ([ordered]@{ why = 'noAgent' })
                    # Said once per change, not every half minute: a weekly limit is a wait of days.
                    $noAgentWhy = Get-PqNoAgentSummary -Pick $pick -Registry $Registry
                    if ($null -ne $named) { $namedFail = "no provider of the order may take it now ($noAgentWhy)"; break }
                    $busyAgents = @(Get-PqBusyFallbackAgents -Pick $pick)
                    $noAgentHold = Get-PqNoAgentHold -Pick $pick -Registry $Registry -AllowedAgents $allowedAgents -Skip $stopAgents
                    if ($noAgentHold.passOver) {
                        $tk = "$repoKey`:$ticketId"
                        $transient[$tk] = @{ until = $noAgentHold.until; why = 'noAgent'; repoPath = $repoPath; level = $(if ($ticketLevel) { $ticketLevel } else { 'medium' }); score = $ticketScore; busyAgents = $busyAgents; avoid = $avoidAgent; allowedAgents = $allowedAgents }
                        foreach ($ba in $busyAgents) { $slotYielded.Remove($ba) }
                        if (-not $transientSaid.ContainsKey($tk)) {
                            $transientSaid[$tk] = $true
                            Write-Host "ticket $tk - no provider of the order may take it now ($noAgentWhy) - the next ticket is taken"
                        }
                        $rerankAfterSkip = $true
                        continue
                    }
                    $turnPickerCache.Clear()
                    if ($busyAgents.Count -gt 0) {
                        foreach ($ba in $busyAgents) { $slotYielded.Remove($ba) }
                        $keepSince = if ($slotWaitSince -and @($slotWaitAgents | Where-Object { $busyAgents -ccontains $_ }).Count -gt 0) { $slotWaitSince } else { '' }
                        $slotWaitSince = Set-PqWorkerWait -Slot $slot -Agents $busyAgents -Since $keepSince
                        $slotWaitAgents = @($busyAgents)
                        $busyCaps = @{}
                        foreach ($ra in @($Registry.agents)) {
                            $an = [string](Get-PqValue $ra 'name' '')
                            if ($an) { $busyCaps[$an] = [int](Get-PqValue $ra 'maxParallel' 1) }
                        }
                        $primaryBusy = $busyAgents[0]
                        $pollLook = $script:PqSlotWaitPollSeconds
                        $waitersNow = @(Get-PqProviderWaiters -Agent $primaryBusy)
                        $posNow = Get-PqWaiterPosition -Waiters $waitersNow -Slot $slot
                        $noAgentKey = "$repoKey`:$ticketId|slotWait|$primaryBusy|$posNow"
                        if ($noAgentKey -cne $noAgentSaid) {
                            Write-Host (Format-PqSlotWaitLine -RepoKey $repoKey -TicketId $ticketId -Agent $primaryBusy -Position $posNow -PollSeconds $pollLook)
                            $noAgentSaid = $noAgentKey
                        }
                        try { $host.UI.RawUI.WindowTitle = "pq $slot - waiting ($primaryBusy, $(Format-PqWaitOrdinal $posNow) in line)" } catch { }
                        if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient }
                        $waitSw = [Diagnostics.Stopwatch]::StartNew()
                        $slotFreed = $false
                        while ($waitSw.Elapsed.TotalSeconds -lt 30) {
                            $sliceMs = if ($script:PqSlotWaitPollMsOverride -gt 0) { [long]$script:PqSlotWaitPollMsOverride } else { [long]$pollLook * 1000 }
                            $sliceEnd = $waitSw.ElapsedMilliseconds + $sliceMs
                            $stopFired = $false
                            while ($waitSw.ElapsedMilliseconds -lt $sliceEnd) {
                                if ([IO.File]::Exists($stopPath) -or $null -ne (Get-PqApplicableStop -Stops @(Get-PqStopFiles) -Slot $slot) -or ($null -ne $Until -and [DateTime]::Now -ge $Until)) { # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                                    $stopFired = $true; break
                                }
                                $sliceWaitMs = [Math]::Min([int]$script:PqIdleWaitSliceMs, [Math]::Max(50, [int]($sliceEnd - $waitSw.ElapsedMilliseconds)))
                                if ($sliceWaitMs -ge 1000) { Wait-SzaFileDoDuration -Duration "${sliceWaitMs}ms" }
                                else { Start-Sleep -Milliseconds $sliceWaitMs }
                            }
                            if ($stopFired) { break }
                            foreach ($ba in $busyAgents) {
                                $cap = if ($busyCaps.ContainsKey($ba)) { [int]$busyCaps[$ba] } else { 1 }
                                $baRec = @($Registry.agents | Where-Object { [string](Get-PqValue $_ 'name' '') -ceq $ba }) | Select-Object -First 1
                                if ((Invoke-PqAgentLiveCount -Name $ba -AgentRecord $baRec -Registry $Registry) -lt $cap) { $slotFreed = $true; break }
                            }
                            if ($slotFreed) { break }
                            $posAfter = Get-PqWaiterPosition -Waiters @(Get-PqProviderWaiters -Agent $primaryBusy) -Slot $slot
                            $posKey = "$repoKey`:$ticketId|slotWait|$primaryBusy|$posAfter"
                            if ($posKey -cne $noAgentSaid) {
                                Write-Host (Format-PqSlotWaitLine -RepoKey $repoKey -TicketId $ticketId -Agent $primaryBusy -Position $posAfter -PollSeconds $pollLook)
                                $noAgentSaid = $posKey
                                try { $host.UI.RawUI.WindowTitle = "pq $slot - waiting ($primaryBusy, $(Format-PqWaitOrdinal $posAfter) in line)" } catch { }
                            }
                        }
                        try { Update-PqWorkerSeen -Slot $slot } catch { }
                        continue
                    }
                    if ($slotWaitSince) {
                        Clear-PqWorkerWait -Slot $slot
                        $slotWaitSince = ''
                        $slotWaitAgents = @()
                    }
                    $noAgentKey = "$repoKey`:$ticketId|$noAgentWhy"
                    if ($noAgentKey -cne $noAgentSaid) {
                        Write-Host "ticket $repoKey`:$ticketId - no provider of the order may take it now ($noAgentWhy); checking again every 30 s"
                        $noAgentSaid = $noAgentKey
                    }
                    if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient }
                    $noAgentWaitMs = if ($script:PqWaitPollMsOverride -gt 0) { [long]$script:PqWaitPollMsOverride } else { [long]30000 }
                    $noAgentSw = [Diagnostics.Stopwatch]::StartNew()
                    while ($noAgentSw.ElapsedMilliseconds -lt $noAgentWaitMs) {
                        if ([IO.File]::Exists($stopPath) -or $null -ne (Get-PqApplicableStop -Stops @(Get-PqStopFiles) -Slot $slot) -or ($null -ne $Until -and [DateTime]::Now -ge $Until)) { break } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                        $sliceWaitMs = [Math]::Min([int]$script:PqIdleWaitSliceMs, [Math]::Max(50, [int]($noAgentWaitMs - $noAgentSw.ElapsedMilliseconds)))
                        if ($sliceWaitMs -ge 1000) { Wait-SzaFileDoDuration -Duration "${sliceWaitMs}ms" }
                        else { Start-Sleep -Milliseconds $sliceWaitMs }
                    }
                    try { Update-PqWorkerSeen -Slot $slot } catch { }
                    continue
                }

                # S0035: When the first provider's reset is less than 15 minutes away, wait for it instead of handing
                # a half-done (In Progress) ticket to the next provider.
                $primaryWait = if ($isCrossAuditPass) { $null } else { Get-PqPrimaryResetWait -Registry $Registry -TicketStatus $ticketStatus -PickedAgent $pick.agent }
                if ($null -ne $primaryWait) {
                    if ($null -ne $activeCacheClaim) {
                        try { $null = Release-PqRankCacheClaim -Slot $slot -RepoKey $repoKey -TicketId $ticketId } catch { }
                        $activeCacheClaim = $null
                    }
                    $tk = "$repoKey`:$ticketId"
                    $transient[$tk] = @{ until = $primaryWait.Until; why = 'limitResetNear' }
                    $null = Write-PqEvent -Log $log -Ev 'dispatch.skip' -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -D ([ordered]@{
                        why = 'limitResetNear'
                        agent = $primaryWait.Agent
                        until = $primaryWait.UntilIso
                    })
                    if (-not $transientSaid.ContainsKey($tk)) {
                        $transientSaid[$tk] = $true
                        Write-Host "ticket $tk is In Progress and primary provider '$($primaryWait.Agent)' resets in $([Math]::Round($primaryWait.DiffMinutes, 1)) min - waiting instead of fallback to '$($pick.agent)'"
                    }
                    $rerankAfterSkip = $true
                    continue
                }
                $noAgentSaid = ''
                $agentName = [string]$pick.agent
                $ticketParallelFlag = [bool](Get-PqValue $levelInfo 'parallel' $false)
                $agentArgs = if ($agentName -ceq 'claude') { @(Get-PqClaudePassArgs $pick ([string]$cand.status) $ticketParallelFlag -CrossAudit:$isCrossAuditPass) } else { Get-PqAgentPassArgs $pick ([string]$cand.status) -CrossAudit:$isCrossAuditPass }
                # S0140: the parallel axis this pass launches with ('' for none), for pass.launch.
                $pickParallel = if ($isCrossAuditPass) { '' } elseif ($agentName -ceq 'claude') { Get-PqClaudeParallel $pick ([string]$cand.status) $ticketParallelFlag } else { '' }
                $passCx = Get-PqPassCx $ticketLevel $agentName -Rated:$ticketRated
                # With the status: an audit pass of claude takes no route model or effort, so the log names none; cross-audit bypasses that cap.
                $pickLaunch = Get-PqPickLaunch $pick ([string]$cand.status) -CrossAudit:$isCrossAuditPass
                $pickModel = if ($isCrossAuditPass -and (Get-PqValue $pick 'model' '')) { [string](Get-PqValue $pick 'model' '') } elseif ($isCrossAuditPass -and $pickLaunch.model) { [string]$pickLaunch.model } else { Get-PqPickModel $pick ([string]$cand.status) }
                $pickEffort = [string]$pickLaunch.effort
                $pickRouteMax = [int](Get-PqValue $pickLaunch 'routeMax' 100)
                $pickAgentCeiling = [int](Get-PqAgentCeiling $pick.record)
                $pickScore = [int]$pick.score

                # Rule 48 (S0082): past a poll hold's limitPollMinutes the pass is its probe, and the assignment's agent cap of
                # 1 lets exactly one worker take it; the others see the agent held while it runs.
                $isProbe = Test-PqAgentProbeDue (Get-PqAgentHold $agentName) $pick.record
                $agentMax = Get-PqPassAgentMax $pick
                if ($null -eq $named) {
                    $myWaitForAgent = if ($slotWaitSince -and ($slotWaitAgents -ccontains $agentName)) { $slotWaitSince } else { '' }
                    $alreadyYielded = $slotYielded.ContainsKey($agentName) -and [bool]$slotYielded[$agentName]
                    $yieldCheck = Test-PqShouldYieldSlot -Agent $agentName -SelfSlot $slot -AgentMax $agentMax -SelfWaitSince $myWaitForAgent -AlreadyYielded $alreadyYielded -AgentRecord $pick.record -Registry $Registry
                    if ($yieldCheck.yield) {
                        if ($null -ne $activeCacheClaim) {
                            try { $null = Release-PqRankCacheClaim -Slot $slot -RepoKey $repoKey -TicketId $ticketId } catch { }
                            $activeCacheClaim = $null
                        }
                        $slotYielded[$agentName] = $true
                        $slotWaitSince = Set-PqWorkerWait -Slot $slot -Agents @($agentName) -Since $myWaitForAgent
                        $slotWaitAgents = @($agentName)
                        Write-Host "yielding $agentName slot to worker $($yieldCheck.senior.slot) (waiting since $($yieldCheck.senior.waitSince)) - waiting up to $($script:PqSlotYieldMaxSeconds) s"
                        $null = Invoke-PqSlotYieldWait -Agent $agentName -SelfSlot $slot -SeniorSlot $yieldCheck.senior.slot -AgentMax $agentMax -AgentRecord $pick.record -Registry $Registry -StopCheck {
                            [IO.File]::Exists($stopPath) -or $null -ne (Get-PqApplicableStop -Stops @(Get-PqStopFiles) -Slot $slot) -or ($null -ne $Until -and [DateTime]::Now -ge $Until) # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                        }
                        try { Update-PqWorkerSeen -Slot $slot } catch { }
                        $turnPickerCache.Clear()
                        continue
                    }
                }
                $domainClaim = Get-PqTicketDomainClaim -Repo $repoRec -TicketId $ticketId -SpecPath ([string](Get-PqValue $levelInfo 'spec' '')) -ReadOnly:$isCrossAuditPass
                $hookEnforced = Test-PqAgentHookEnforced $pick.record
                if (-not (Request-PqWorkerAssignment -Slot $slot -Repo $repoRec -Ticket $ticketId -Title $ticketTitle -Agent $agentName -AgentMax $agentMax -Claim $domainClaim -HookEnforced:$hookEnforced -AgentRecord $pick.record)) {
                    if ($null -ne $activeCacheClaim) {
                        try {
                            if ($script:PqAssignmentWhy -ceq 'leased') { $null = Clear-PqRankCache -TicketKey "$repoKey`:$ticketId" }
                            else { $null = Release-PqRankCacheClaim -Slot $slot -RepoKey $repoKey -TicketId $ticketId }
                        }
                        catch { }
                        $activeCacheClaim = $null
                    }
                    if ($script:PqAssignmentWhy -ceq 'domainConflict') {
                        # Only this ticket waits: another one of the repository may touch other code.
                        $transient["$repoKey`:$ticketId"] = @{ until = [DateTime]::UtcNow.AddSeconds(30); why = 'domainConflict' }
                        if ($isCrossAuditPass) { $caBackoff["$repoKey`:$ticketId"] = [DateTime]::UtcNow.AddSeconds(30) }
                    }
                    else { $occupiedMarks[$repoKey] = @{ until = [DateTime]::UtcNow.AddSeconds(5); why = 'workerCap' } }
                    if ($script:PqAssignmentWhy -and (Test-PqSkipDue "$repoKey`:$ticketId`:$($script:PqAssignmentWhy)")) { $null = Write-PqEvent -Log $log -Ev 'dispatch.skip' -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -D ([ordered]@{ why = $script:PqAssignmentWhy }) }
                    $rerankAfterSkip = $true
                    continue
                }
                $slotWaitSince = ''
                $slotWaitAgents = @()
                $slotYielded.Clear()

                $domainAdvice = $script:PqAssignmentConflict
                $domainExport = Get-PqPassDomainExport -Repo $repoRec -Claim $domainClaim -HookEnforced:$hookEnforced -CrossAudit:$isCrossAuditPass
                $effectiveDomainClaim = $domainExport.claim
                [string[]]$passAllowedDomains = @($domainExport.allowedDomains)

                # Rules 62 and 66: only the `stage` token is taken at launch; a stage ticket that cannot get it is passed over
                # for a minute and the next candidate is taken. `build` is held per command (with-build-permit.ps1) and the
                # emulator slot is checked at the device claim, so neither delays a launch.
                $verify = if ($isCrossAuditPass) { 'edit' } else { Get-PqTicketVerify -RepoPath $repoPath -TicketId $ticketId }
                $passIdNext = "$runId.$($passCount + 1)"
                # CANONR-1331: the launch check also covers a candidate taken from the rank cache.
                $diskHold = $null
                if ((Test-SzaFunction Get-PqDiskBuildHold) -and (Test-PqBuildPass -Verify $verify -RepoPath $repoPath -CrossAudit:$isCrossAuditPass)) {
                    try { $diskHold = Get-PqDiskBuildHold $repoPath (Get-PqSafetyNetConfig $root) } catch { $diskHold = $null }
                }
                if ($null -ne $diskHold) {
                    if ($null -ne $activeCacheClaim) {
                        try { $null = Clear-PqRankCache -TicketKey "$repoKey`:$ticketId" } catch { }
                        $activeCacheClaim = $null
                    }
                    Set-PqWorkerState -Slot $slot
                    $transient["$repoKey`:$ticketId"] = @{ until = [DateTime]::UtcNow.AddSeconds([double]$script:PqResourceWaitRecheckSeconds); why = 'resource' }
                    Send-PqDiskHold -State $resourceWaitState -Log $log -RunId $runId -Slot $slot -RepoKey $repoKey -TicketId $ticketId -Verify $verify -Hold $diskHold
                    $rerankAfterSkip = $true
                    continue
                }
                # TASK-FLOW 0.98 section 73 item C: fail-closed memory-floor check before starting a new pass.
                $memHold = if ($null -ne $turnFileDoResSnap) {
                    Get-PqMemoryFloorHold -Registry $Registry -Snapshot $turnFileDoResSnap
                }
                else {
                    Get-PqMemoryFloorHold -Registry $Registry
                }
                if ($null -ne $memHold) {
                    if ($null -ne $activeCacheClaim) {
                        try { $null = Release-PqRankCacheClaim -Slot $slot -RepoKey $repoKey -TicketId $ticketId } catch { }
                        $activeCacheClaim = $null
                    }
                    Set-PqWorkerState -Slot $slot
                    $null = Send-PqMemoryFloorWait -State $resourceWaitState -Log $log -RunId $runId -Slot $slot -RepoKey $repoKey -TicketId $ticketId -Verify $verify -Hold $memHold
                    if ($null -ne $named) {
                        $namedFail = "memory floor wait - $(Format-PqMemoryFloorHold $memHold)"
                        break
                    }
                    $turnPickerCache.Clear()
                    if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient }
                    Invoke-PqTurnMemoryTrim -PickerCache $turnPickerCache -RankSnapshots $xrepoSnaps
                    $memPoll = if ($PollSeconds -gt 0) { $PollSeconds } else { [int]$Registry.pollSeconds }
                    if ($memPoll -le 0) { $memPoll = 10 }
                    $memWaitMs = if ($script:PqWaitPollMsOverride -gt 0) { [long]$script:PqWaitPollMsOverride } else { [long]$memPoll * 1000 }
                    $memSw = [Diagnostics.Stopwatch]::StartNew()
                    while ($memSw.ElapsedMilliseconds -lt $memWaitMs) {
                        if ([IO.File]::Exists($stopPath) -or $null -ne (Get-PqApplicableStop -Stops @(Get-PqStopFiles) -Slot $slot) -or ($null -ne $Until -and [DateTime]::Now -ge $Until)) { break } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                        $sliceWaitMs = [Math]::Min([int]$script:PqIdleWaitSliceMs, [Math]::Max(50, [int]($memWaitMs - $memSw.ElapsedMilliseconds)))
                        if ($sliceWaitMs -ge 1000) { Wait-SzaFileDoDuration -Duration "${sliceWaitMs}ms" }
                        else { Start-Sleep -Milliseconds $sliceWaitMs }
                    }
                    try { Update-PqWorkerSeen -Slot $slot } catch { }
                    continue
                }
                $resourceWaitState.Remove('__memoryFloor__')
                $resReq = if ($null -ne $turnFileDoResSnap) {
                    Request-PqResources -Registry $Registry -RepoKey $repoKey -TicketId $ticketId -Verify (Get-PqLaunchVerify $verify) -PassId $passIdNext -ResourcesSnapshot $turnFileDoResSnap
                }
                else {
                    Request-PqResources -Registry $Registry -RepoKey $repoKey -TicketId $ticketId -Verify (Get-PqLaunchVerify $verify) -PassId $passIdNext
                }
                foreach ($sk in @($resReq.stale)) { $null = Write-PqEvent -Log $log -Ev 'resource.release' -Run $runId -Worker $slot -D (Get-PqResourceEventData $resReq ($sk -split '/')[0] $verify $sk) }
                if (-not $resReq.ok) {
                    if ($null -ne $activeCacheClaim) {
                        try {
                            $resName = [string](Get-PqValue $resReq 'resource' '')
                            if ($resName) { $null = Clear-PqRankCache -TicketKey "$repoKey`:$ticketId" -Resource $resName }
                            else { $null = Clear-PqRankCache -TicketKey "$repoKey`:$ticketId" }
                        }
                        catch { }
                        $activeCacheClaim = $null
                    }
                    Set-PqWorkerState -Slot $slot
                    $tk = "$repoKey`:$ticketId"
                    $recheck = [double]$script:PqResourceWaitRecheckSeconds
                    $transient[$tk] = @{ until = [DateTime]::UtcNow.AddSeconds($recheck); why = 'resource' }
                    $emitResWait = Test-PqResourceWaitEventDue -State $resourceWaitState -TicketKey $tk -Why ([string]$resReq.why) -Resource ([string]$resReq.resource) -Verify ([string]$verify) -Held ([int]$resReq.heldCount) -Cap ([int]$resReq.cap)
                    if ($emitResWait) {
                        $null = Write-PqEvent -Log $log -Ev 'dispatch.skip' -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -D ([ordered]@{ why = $resReq.why })
                        if ($resReq.why -ceq 'resource') {
                            $null = Write-PqEvent -Log $log -Ev 'resource.wait' -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -D ([ordered]@{ resource = $resReq.resource; verify = $verify; held = $resReq.heldCount; cap = $resReq.cap })
                        }
                        Write-Host "ticket $tk waits for the $($resReq.resource) resource ($($resReq.heldCount) of $($resReq.cap) held) - the next ticket is taken"
                    }
                    $rerankAfterSkip = $true
                    continue
                }
                $resourceWaitState.Remove("$repoKey`:$ticketId")
                $turnPickerCache.Clear()
                # Set even when nothing was taken at launch: the cleanup also removes the `build` token a killed pass left.
                $heldResources = @($resReq.held)
                $heldResourcesRepo = $repoKey
                $heldResourcesId = $ticketId
                if (@($resReq.held).Count -gt 0) {
                    foreach ($ht in $heldResources) {
                        $null = Write-PqEvent -Log $log -Ev 'resource.acquire' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passIdNext -Worker $slot -D (Get-PqResourceEventData $resReq $ht $verify)
                    }
                }

                if (-not $isConcurrent) {
                    $currentRepoLock = Lock-PqRepo -RepoKey $repoKey
                    if (-not $currentRepoLock) {
                        if ($null -ne $activeCacheClaim) {
                            try { $null = Clear-PqRankCache -RepoKey $repoKey } catch { }
                            $activeCacheClaim = $null
                        }
                        if ($null -ne $heldResources) { $null = Remove-PqResources -RepoKey $heldResourcesRepo -TicketId $heldResourcesId; $heldResources = $null }
                        Set-PqWorkerState -Slot $slot
                        continue
                    }
                }

                # A stop may arrive while a repository's picker is running.
                if ([IO.File]::Exists($stopPath)) { # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                    if ($null -ne $activeCacheClaim) {
                        try { $null = Release-PqRankCacheClaim -Slot $slot -RepoKey $repoKey -TicketId $ticketId } catch { }
                        $activeCacheClaim = $null
                    }
                    if ($null -ne $heldResources) { $null = Remove-PqResources -RepoKey $heldResourcesRepo -TicketId $heldResourcesId; $heldResources = $null }
                    if ($currentRepoLock) { Unlock-PqRepo -LockFile $currentRepoLock; $currentRepoLock = $null }
                    Set-PqWorkerState -Slot $slot
                    continue
                }

                # Rule 58 (S0082): emit dispatch.pick only after Request-PqResources and Lock-PqRepo succeed so rejections and race losses never emit phantom picks.
                $activeCacheClaim = $null
                $null = Write-PqEvent -Log $log -Ev 'dispatch.pick' -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -Agent $agentName -Model $pickModel -Cx $passCx.cx -D (Get-PqDispatchPickData $cand $pick $Registry $passCx.cx $pickModel)
                # Section 64 item A: in log-only mode a conflict of domains is noted and the pass runs.
                if ($null -ne $domainAdvice) {
                    $null = Write-PqEvent -Log $log -Ev 'domain.drift' -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -D ([ordered]@{
                            repo = $repoKey; id = $ticketId; mode = 'logOnlyConflict'; allowedDomains = [string[]]@($domainClaim.domains); touchedDomains = [string[]]@($domainAdvice.domains); requeued = $false
                        })
                }

                $passNum = $passCount + 1
                $passId = "$runId.$passNum"
                $statusBefore = [string]$cand.status

                $permMode = Get-PqValue $repoRec 'permissionMode'
                if (-not $permMode) { $permMode = Get-PqValue $Registry 'permissionMode' }
                if (-not $permMode) { throw "PermissionModeMissing: set permissionMode for $repoKey before starting unattended work" }

                $headsCount = @(Get-PqValue $rank 'heads' @()).Count
                $onStarted = {
                    param($childPid, [string[]]$childArgv)
                    # S0082 (EVENTS 3.4): argvHash, promptForm, cxSource, profileHash and heads; model and cx in the envelope.
                    # S0139 (EVENTS section 8): the grade the pass was chosen at, and the effort when the route or record names one.
                    $launchD = [ordered]@{
                        instance = "pq$slot"
                        argvHash = Get-PqArgvHash $childArgv
                        promptForm = [string](Get-PqValue $pick.record 'promptForm' 'slash')
                        permission = $permMode
                        statusBefore = $statusBefore
                        cxSource = $passCx.cxSource
                        score = $pickScore
                        scale = 100
                        profileHash = $profileHash
                        pid = $childPid
                        heads = $headsCount
                    }
                    if ($pickEffort) { $launchD.effort = $pickEffort }
                    if ($pickParallel) { $launchD.parallel = $pickParallel }
                    if ($allowedAgents.Count -gt 0) { $launchD.agentLane = [string[]]@($allowedAgents) }
                    $launchDomainMode = [string](Get-PqValue $effectiveDomainClaim 'domainMode' '')
                    if ($launchDomainMode) {
                        $launchD.domainMode = $launchDomainMode
                        $launchD.domains = [string[]]@(@(Get-PqValue $effectiveDomainClaim 'domains' @()) | ForEach-Object { [string]$_ } | Where-Object { $_ })
                        $launchD.buildDomains = [string[]]@(@(Get-PqValue $effectiveDomainClaim 'buildDomains' @()) | ForEach-Object { [string]$_ } | Where-Object { $_ })
                    }
                    if ($isCrossAuditPass -and $null -ne $crossAuditEntry) {
                        $launchD.passKind = 'crossAudit'
                        $launchD.implAgent = [string](Get-PqValue $crossAuditEntry 'implementerAgent' '')
                        $launchD.implModel = [string](Get-PqValue $crossAuditEntry 'implementerModel' '')
                        $launchD.trigger = [string](Get-PqValue $crossAuditEntry 'trigger' '')
                        $launchD.bounce = [int](Get-PqValue $crossAuditEntry 'bounces' 0)
                    }
                    $null = Write-PqEvent -Log $log -Ev 'pass.launch' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -Agent $agentName -Model $pickModel -Cx $passCx.cx -D $launchD
                    if ($currentRepoLock) { Set-PqRepoLockPass -LockFile $currentRepoLock -PassPid $childPid }
                    Set-PqWorkerPass -Slot $slot -Run $runId -Pass $passId -StatusBefore $statusBefore -Model ([string]$pickModel)
                }

                $actualRunner = if ($RunnerScript) { $RunnerScript } elseif ($env:SZA_PQ_RUNNER_SCRIPT) { $env:SZA_PQ_RUNNER_SCRIPT } else { Join-Path $harness 'batch\run-spec-queue.ps1' }
                $paths = Get-PqRepoPaths -RepoPath $repoPath
                $journal = Join-Path $paths.RunsDir "runs-pq$slot.jsonl"
                $journalOffset = if ([IO.File]::Exists($journal)) { $ji = Get-SzaFileDoFileInfo -Path $journal; if ($null -ne $ji) { $ji.SizeBytes } else { 0 } } else { 0 } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                $canonVersion = (Get-SzaFileDoText -Path (Join-Path $harness '..\..\CANON_VERSION')).Trim()
                $pluginVersion = (ConvertFrom-Json (Get-SzaFileDoText -Path (Join-Path $harness '..\..\.claude-plugin\plugin.json'))).version
                $profilePath = Join-Path $repoPath '.sza-profile.json'
                $profileHash = if ([IO.File]::Exists($profilePath)) { Get-SzaFileDoSha256 -Path $profilePath } else { '' } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                $passSw = [Diagnostics.Stopwatch]::StartNew()
                $passBegan = [DateTime]::Now
                $titlePart = if ($ticketTitle) { " - $ticketTitle" } else { '' }
                # Every pass names its provider, claude included - an untagged line left the owner guessing which of the
                # subscription, the API credits or z.ai took the ticket. The route's model and effort follow when it names them
                # (a plain claude pass names none here: the runner picks its model from the ticket, and its banner prints it).
                $agentDetail = if ($pickModel -and $pickEffort) { "$pickModel/$pickEffort" } elseif ($pickModel) { [string]$pickModel } elseif ($pickEffort) { "effort $pickEffort" } else { '' }
                $agentPart = " [$agentName$(if ($agentDetail) { ' ' + $agentDetail })]"

                # The tickets of the repository before the pass: whatever is new after it, the pass filed (D5). The session the
                # pass runs under is read from the lease the runner took for it, so its own transcript is never taken for the
                # owner's (rule 61); the stop files that name this pass are read every second (rule 47).
                $idsBefore = Get-PqTicketIds $repoPath
                # The robot-filed rows of every enabled repository, the pass's own included: a pass may file into another.
                $robotRepos = @(@($Registry.repos) | Where-Object { (Get-PqValue $_ 'enabled' $false) -eq $true }) + @([pscustomobject]@{ key = $repoKey; path = $repoPath })
                $robotDayBefore = Get-PqLocalDay
                $robotBefore = Get-PqRobotLook -Repos $robotRepos -Days $robotDayBefore -Cap ([int](Get-PqValue $Registry 'robotDraftCap' 20))
                $pqPassSessions = [Collections.Generic.HashSet[string]]::new()
                $pqLeaseFile = Join-Path $paths.LeasesDir "$ticketId.json"
                $pqSlot = $slot
                $pqRepo = $repoKey
                $pqAgent = $agentName
                $pqTicket = "$repoKey`:$ticketId"
                $shObj = Get-PqValue $pick.record 'sessionHost'
                $shEnabled = ($null -ne $shObj -and (Get-PqValue $shObj 'enabled' $false) -eq $true -and -not [string]::IsNullOrWhiteSpace([string](Get-PqValue $shObj 'profile' '')))
                $pqChildMeta = @{ sig = ''; printed = $false }
                $onTick = {
                    $l = Read-PqState $pqLeaseFile
                    $sid = [string](Get-PqValue $l 'sessionId' '')
                    if ($sid -and (Test-PqLeaseIsPass $l $null)) { [void]$pqPassSessions.Add($sid) }
                    try {
                        $ac = Read-PqActiveChildInfo -RepoPath $repoPath -Instance "pq$pqSlot" -TicketId $ticketId -Paths $paths
                        if ($null -ne $ac -and ($ac.launchBackend -or $ac.sessionId)) {
                            $sig = "$($ac.launchBackend)|$($ac.sessionId)|$($ac.sessionLogPath)|$($ac.filedoExe)|$($ac.fallbackReason)"
                            if ($sig -cne $pqChildMeta.sig) {
                                Set-PqWorkerPass -Slot $pqSlot -SessionId $ac.sessionId -SessionLogPath $ac.sessionLogPath -LaunchBackend $ac.launchBackend -FileDoExe $ac.filedoExe -FallbackReason $ac.fallbackReason
                                $pqChildMeta.sig = $sig
                            }
                            if (-not $pqChildMeta.printed -and $ac.launchBackend -and ($shEnabled -or $ac.launchBackend -ceq 'filedoHost' -or $ac.fallbackReason)) {
                                $pqChildMeta.printed = $true
                                $bLine = Format-PqLaunchBackendLine -LaunchBackend $ac.launchBackend -SessionId $ac.sessionId -FallbackReason $ac.fallbackReason
                                if ($bLine) {
                                    if ($compactConsole) {
                                        Write-Host ('{0:HH:mm:ss} * BACKEND    {1}' -f [DateTime]::Now, $bLine) -ForegroundColor $(if ($ac.fallbackReason) { 'DarkYellow' } else { 'Cyan' })
                                    }
                                    else {
                                        Write-Host "pass $passNum $repoKey`:$ticketId $bLine"
                                    }
                                }
                            }
                        }
                    }
                    catch { }
                }
                $stopWatcher = { Get-PqApplicableStop -Stops @(Get-PqStopFiles) -Slot $pqSlot -Repo $pqRepo -Agent $pqAgent -Ticket $pqTicket }
                $beatState = @{}
                $onBeat = {
                    param($sec)
                    if (Test-PqBeatDue $beatState $sec) {
                        $null = Write-PqEvent -Log $log -Ev 'pass.beat' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -Agent $agentName -D ([ordered]@{
                            elapsed = $sec
                            liveness = 'working'
                        })
                    }
                    Update-PqWorkerSeen -Slot $slot
                }

                $caBanner = if ($isCrossAuditPass) { ' [cross-audit]' } else { '' }
                if ($compactConsole) {
                    $ruleW = Get-PqRuleWidth
                    $thickRule = [string]::new([char]0x2501, $ruleW)
                    $thinRule = [string]::new([char]0x2500, $ruleW)
                    $tags = [Collections.Generic.List[string]]::new()
                    if ($isCrossAuditPass) { $tags.Add('[cross-audit]') }
                    if ([string](Get-PqValue $cand 'rule' '') -ceq 'lift') { $tags.Add('[lifted]') }
                    $fbs = @(Get-PqRankingFallbacks $pick)
                    if ($fbs.Count -gt 0) { $tags.Add("[fallback: $($fbs[0].from) -> $agentName]") }
                    if ($pickParallel) { $tags.Add("[parallel $pickParallel]") }
                    $tagsSuffix = if ($tags.Count -gt 0) { '  ' + ($tags -join ' ') } else { '' }
                    $modelDisplay = if ($agentDetail) { $agentDetail } else { 'default' }
                    $gradePart = if ($pickScore -ge 0) { "  [grade $pickScore]" } else { '' }
                    Write-Host ''
                    Write-Host ''
                    Write-Host $thickRule -ForegroundColor Cyan
                    Write-Host "  START  [pq$slot #$passNum]  $repoKey`:$ticketId  |  $statusBefore$gradePart" -ForegroundColor Cyan
                    if ($ticketTitle) {
                        Write-Host "  `"$ticketTitle`"" -ForegroundColor White
                    }
                    Write-Host "  agent: $agentName/$modelDisplay  |  started $($passBegan.ToString('HH:mm:ss'))  |  path: $(Get-PqLifecyclePathText $statusBefore)$tagsSuffix" -ForegroundColor DarkGray
                    Write-Host $thinRule -ForegroundColor DarkGray
                }
                else {
                    Write-Host "pass $passNum $repoKey`:$ticketId $statusBefore$titlePart$agentPart$caBanner - started"
                }
                # The live view follows every provider: FileDO session host ('sessionHost') when enabled, Claude-CLI (claude, z.ai),
                # Codex, agy (gemini, gemini-claude), and stdout log tailing ('log') for muse, mistral, and custom script providers.
                # SZA_PQ_FOLLOW=0 turns it off.
                $followCmdName = [IO.Path]::GetFileNameWithoutExtension([string](Get-PqValue $pick.record 'command' ''))
                $directFollowKind = if ($agentName -cmatch '^codex') { 'codex' }
                    elseif ($followCmdName -ieq 'agy') { 'agy' }
                    elseif ($followCmdName -ieq 'claude') { 'claude' }
                    else { 'log' }
                $followKind = if ($env:SZA_PQ_FOLLOW -ceq '0') { '' }
                    elseif ($shEnabled) { 'sessionHost' }
                    else { $directFollowKind }
                $followFallback = if ($env:SZA_PQ_FOLLOW -ceq '0') { '' }
                    elseif ($shEnabled) { $directFollowKind }
                    else { '' }
                $followLogPath = Join-Path $paths.RunsDir $(if ($agentName) { "$ticketId.$agentName.log" } else { "$ticketId.log" })
                $caChildArgs = if ($isCrossAuditPass -and $null -ne $crossAuditEntry) {
                    @{
                        CrossAudit        = $true
                        ImplAgent         = [string](Get-PqValue $crossAuditEntry 'implementerAgent' '')
                        ImplModel         = [string](Get-PqValue $crossAuditEntry 'implementerModel' '')
                        CrossAuditTrigger = [string](Get-PqValue $crossAuditEntry 'trigger' '')
                        CrossAuditBounce  = [int](Get-PqValue $crossAuditEntry 'bounces' 0)
                        Concurrent        = $(if ($isConcurrent) { 1 } else { 0 })
                    }
                } else { @{} }
                if (@($passAllowedDomains).Count -gt 0) { $caChildArgs.AllowedDomains = [string[]]@($passAllowedDomains) }
                $rank = $null
                $availProvSnap = $null
                $availResSnap = $null
                $turnFileDoResSnap = $null
                if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient }
                Invoke-PqTurnMemoryTrim -PickerCache $turnPickerCache -RankSnapshots $xrepoSnaps
                $childRes = Invoke-PqPassChild -Script $actualRunner -RepoPath $repoPath -TicketId $ticketId -TicketTitle $ticketTitle -Instance "pq$slot" -PermissionMode $permMode -OnStarted $onStarted -AgentArgs $agentArgs -OnTick $onTick -StopWatcher $stopWatcher -OnBeat $onBeat -Follow $followKind -FollowFallback $followFallback -LogPath $followLogPath -Compact:$compactConsole -StatusBefore $statusBefore -Slot $slot -PassNum $passNum -Agent $agentName -PermitRepo $repoKey -PermitPass $passId -RouteMax $pickRouteMax -AgentCeiling $pickAgentCeiling -TicketGrade $pickScore -AgentRecord $pick.record @caChildArgs
                $passSw.Stop()
                $elapsedSec = [Math]::Round($passSw.ElapsedMilliseconds / 1000, 1)
                $endedWorkerState = $null
                $killedSessionId = ''
                $killedFileDoExe = ''
                $allEndedSessions = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                foreach ($psid in @($pqPassSessions)) {
                    if (-not [string]::IsNullOrWhiteSpace($psid)) { [void]$allEndedSessions.Add([string]$psid) }
                }
                try {
                    $endedWf = Join-Path (Join-Path $root 'run') "worker-$slot.json"
                    if ([IO.File]::Exists($endedWf)) { # native-guard: once per pass end
                        $endedWorkerState = Read-PqState $endedWf
                        if ($null -ne $endedWorkerState) {
                            $ewSid = ([string](Get-PqValue $endedWorkerState 'sessionId' '')).Trim()
                            $ewBackend = [string](Get-PqValue $endedWorkerState 'launchBackend' '')
                            $ewExe = ([string](Get-PqValue $endedWorkerState 'filedoExe' '')).Trim()
                            if ($ewSid) {
                                [void]$allEndedSessions.Add($ewSid)
                                if (-not $ewBackend -or $ewBackend -ceq 'filedoHost') {
                                    $killedSessionId = $ewSid
                                    $killedFileDoExe = $ewExe
                                }
                            }
                        }
                    }
                }
                catch { }
                Add-PqPassSessions -Ids @($allEndedSessions)
                if ($childRes.killed) {
                    if ($killedSessionId -and (Test-SzaFunction Stop-SzaFileDoSession)) {
                        try { $null = Stop-SzaFileDoSession -SessionId $killedSessionId -Grace '1s' -FileDoPath $killedFileDoExe } catch { }
                    }
                    $relRepo = if ($heldResourcesRepo) { $heldResourcesRepo } else { $repoKey }
                    $relId = if ($heldResourcesId) { $heldResourcesId } else { $ticketId }
                    foreach ($ht in @(Remove-PqResources -RepoKey $relRepo -TicketId $relId -PassId $passId)) {
                        $null = Write-PqEvent -Log $log -Ev 'resource.release' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -D ([ordered]@{ resource = $ht; verify = $verify })
                    }
                    $heldResources = $null
                    try { Set-PqWorkerState -Slot $slot -Repo $null -Ticket $null } catch { }
                }
                elseif ($null -ne $heldResources) {
                    foreach ($ht in @(Remove-PqResources -RepoKey $heldResourcesRepo -TicketId $heldResourcesId -PassId $passId)) {
                        $null = Write-PqEvent -Log $log -Ev 'resource.release' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -D ([ordered]@{ resource = $ht; verify = $verify })
                    }
                    $heldResources = $null
                }

                # Outcome and runs.jsonl row
                $namedPassRan = $true
                if ($null -ne $named) {
                    $null = Clear-PqQuarantine -Key "$repoKey`:$ticketId" -Root $root -Now $passBegan -Force
                }
                $outcomeRes = Read-PqPassOutcome -RepoPath $repoPath -Instance "pq$slot" -TicketId $ticketId -StatusBefore $statusBefore -ChildExitCode $childRes.code -HarnessRoot $harness -JournalOffset $journalOffset
                if ($childRes.killed) { $outcomeRes.outcome = $(if ($childRes.halted) { 'halted' } else { 'killed' }) }
                elseif ($childRes.failed) { $outcomeRes.outcome = 'launch-failed' }
                if ($childRes.killed -or $childRes.failed) { $outcomeRes.progressed = $false }
                # Whether the pass advanced the ticket: the status moved, or plan steps were ticked (TASK-FLOW 0.71
                # section 47 item E). `moved` alone stays "the status changed".
                $advanced = [bool]$outcomeRes.moved -or [bool]$outcomeRes.progressed
                $rowSpecHash = ''
                try {
                    $rowMark = Get-PqDropMark -RepoPath $repoPath -TicketId $ticketId
                    if ($null -ne $rowMark -and $rowMark.specFile) { $rowSpecHash = Get-PqSpecOwnerHash -SpecPath $rowMark.specFile }
                }
                catch { $rowSpecHash = '' }
                $endModel = if ($outcomeRes.model) { $outcomeRes.model } else { $pickModel }
                $endCx = if ($outcomeRes.complexity) { $outcomeRes.complexity } else { $passCx.cx }
                $runRow = [ordered]@{
                    run = $runId
                    pass = $passId
                    repo = $repoKey
                    id = $ticketId
                    agent = $agentName
                    model = $endModel
                    complexity = $endCx
                    statusBefore = $statusBefore
                    statusAfter = $outcomeRes.statusAfter
                    moved = [bool]$outcomeRes.moved
                    outcome = $outcomeRes.outcome
                    exitCode = $childRes.code
                    minutes = [Math]::Round($elapsedSec / 60, 2)
                    seconds = $elapsedSec
                    finishedAt = Get-PqRunRowTime
                    canon = $canonVersion
                    plugin = $pluginVersion
                    registryHash = $current.hash
                    profileHash = $profileHash
                }
                # agentExit is optional (rule 46): written when the repository journal row carries one, absent otherwise.
                $agentExitValue = Get-PqRunRowAgentExit $outcomeRes.exitCode
                if ($null -ne $agentExitValue) { $runRow.agentExit = $agentExitValue }
                if ($null -ne $outcomeRes.usage) { $runRow.usage = $outcomeRes.usage }
                if ($null -ne $outcomeRes.costUsd) { $runRow.costUsd = $outcomeRes.costUsd }
                if ($rowSpecHash) { $runRow.specHash = $rowSpecHash }
                if ($outcomeRes.progressed) { $runRow.progressed = $true }
                $passBackend = [string](Get-PqValue $outcomeRes 'launchBackend' '')
                if ($passBackend) { $runRow.launchBackend = $passBackend }
                $passFallback = [string](Get-PqValue $outcomeRes 'fallbackReason' '')
                if ($passFallback) { $runRow.fallbackReason = $passFallback }
                $passDomainDrift = Get-PqValue $outcomeRes 'domainDrift' $null
                if ($null -ne $passDomainDrift) { $runRow.domainDrift = $passDomainDrift }
                if ($allowedAgents.Count -gt 0) { $runRow.agentLane = [string[]]@($allowedAgents) }
                if ($isCrossAuditPass -and $null -ne $crossAuditEntry) {
                    $runRow.passKind = 'cross-audit'
                    $caVerdict = switch ([string]$outcomeRes.outcome) {
                        'cross-audit-pass' { 'pass' }
                        'cross-audit-bounce' { 'bounce' }
                        default { [string]$outcomeRes.outcome }
                    }
                    $runRow.crossAudit = [ordered]@{
                        verdict = $caVerdict
                        implAgent = [string](Get-PqValue $crossAuditEntry 'implementerAgent' '')
                        implModel = [string](Get-PqValue $crossAuditEntry 'implementerModel' '')
                        trigger = [string](Get-PqValue $crossAuditEntry 'trigger' '')
                    }
                }
                $runsJsonl = Join-Path $root 'runs.jsonl'
                Invoke-PqStateLock {
                    Add-SzaFileDoText -Path $runsJsonl -Content (($runRow | ConvertTo-Json -Compress) + "`n")
                }
                $passCount++

                $mappedOutcome = ConvertTo-PqPassEndOutcome $outcomeRes.outcome
                # S0082: the envelope of pass.end carries the model the runner actually launched and the level it read.
                $endD = [ordered]@{
                    exit = $childRes.code
                    agentExit = $outcomeRes.exitCode
                    outcome = $mappedOutcome
                    launches = $outcomeRes.launches
                    statusBefore = $statusBefore
                    statusAfter = $outcomeRes.statusAfter
                    moved = [bool]$outcomeRes.moved
                    elapsed = $elapsedSec
                }
                if ($isCrossAuditPass) { $endD.passKind = 'crossAudit' }
                $launchErr = [string](Get-PqValue $childRes 'error' '')
                if ($launchErr) { $endD.error = ConvertTo-PqCut $launchErr 300 }
                $null = Write-PqEvent -Log $log -Ev 'pass.end' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -Agent $agentName -Model $endModel -Cx $endCx -D $endD
                $driftD = Get-PqDomainDriftEventData -RepoKey $repoKey -TicketId $ticketId -DomainDrift $passDomainDrift
                if ($null -ne $driftD) {
                    $null = Write-PqEvent -Log $log -Ev 'domain.drift' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -D $driftD
                }
                # Rule 51 (S0082) & TASK-FLOW 0.73 section 49 item C: a pass that rewrote the ticket's `**Complexity:**` line
                # leaves ticket.complexity; on self-yield, emit by 'selfYield' with score/fromScore/scale 100 even in the same band.
                $afterInfo = Get-PqTicketLevelInfo -RepoPath $repoPath -TicketId $ticketId
                $cxChange = Get-PqComplexityChange $ticketLevel ([string]$afterInfo.level) $statusBefore -Outcome ([string]$outcomeRes.outcome) -FromScore $ticketScore -ToScore (Get-PqInfoGrade $afterInfo)
                if ($null -ne $cxChange) {
                    $null = Write-PqEvent -Log $log -Ev 'ticket.complexity' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -Agent $agentName -Cx $cxChange.to -D $cxChange
                }
                # TASK-FLOW 0.75 section 51: the state of this pass's route with its own row counted. The pass that tripped
                # it writes the one route.trip event.
                $routeState = (Get-PqBreakerState -Registry $Registry -Root $root)[(Get-PqBreakerKey $agentName ([string]$runRow.model))]
                if (Test-PqTripRow $routeState $runRow) {
                    $null = Write-PqEvent -Log $log -Ev 'route.trip' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -Agent $agentName -Model $endModel -D ([ordered]@{ agent = $agentName; model = [string]$runRow.model; why = $routeState.why; until = $routeState.until.ToString('o') })
                    Write-Host (Format-PqBreakerLine $routeState) -ForegroundColor Yellow
                }
                # Rule 71 (TASK-FLOW 0.32, S0139; 0.58, CANONR-0363): a failed pass raises a numeric, unpinned grade by
                # escalateBy, so the next launch takes an agent whose route admits it. A pass that changed the grade
                # itself, inside the same band included, is obeyed instead, and a moved child-failed pass (statusAfter
                # not Broken) does not escalate.
                # Section 51 item D: a no-progress pass inside a tripped window is the route's fault and raises no grade.
                $routeFault = Test-PqRouteFault $routeState ([string]$outcomeRes.outcome)
                if (-not (Test-PqGradeRewritten $levelInfo $afterInfo)) {
                    try {
                        if ($routeFault) { throw 'the route is tripped, no escalation' }
                        $null = Invoke-PqTicketEscalation -Registry $Registry -Info $afterInfo -Outcome ([string]$outcomeRes.outcome) -StatusAfter ([string]$outcomeRes.statusAfter) -RepoKey $repoKey -TicketId $ticketId -Log $log -Run $runId -Pass $passId -Worker $slot -Agent $agentName -Moved $advanced
                    } catch { }
                }
                # Rule 59 (S0082): the pass's own moves are written now, with its id as viaPass, not at the next idle poll.
                $endedPass = @{ repo = $repoKey; id = $ticketId; pass = $passId; startedAt = [DateTimeOffset]$passBegan; endedAt = [DateTimeOffset]::UtcNow }
                $null = Invoke-PqLedgerWatch -Registry $Registry -Log $log -Run $runId -Worker $slot -Repos @($repoKey) -LivePasses @($endedPass) -PathsCache $pathsCache
                # TASK-FLOW 0.74 section 50 items B and E: record cross-audit pass outcomes or queue qualifying closures.
                $footerNotes = [Collections.Generic.List[string]]::new()
                if ($compactConsole -and $passFallback) {
                    $footerNotes.Add("backend: direct (fallback: $passFallback)")
                }
                $footerFiled = [Collections.Generic.List[string]]::new()
                $caPost = $null
                try {
                    $caPost = Invoke-PqPostPassCrossAudit -Registry $Registry -Log $log -RunId $runId -Slot $slot -RepoKey $repoKey -RepoPath $repoPath -TicketId $ticketId -PassId $passId -AgentName $agentName -Model $endModel -RouteMax $pickRouteMax -StatusBefore $statusBefore -StatusAfter ([string]$outcomeRes.statusAfter) -Outcome ([string]$outcomeRes.outcome) -IsCrossAudit:$isCrossAuditPass -CrossAuditEntry $crossAuditEntry -HarnessRoot $harness
                    if ($null -ne $caPost -and [string]$caPost.action -ceq 'queued') {
                        if ($compactConsole) { $footerNotes.Add("cross-audit queued (trigger $($caPost.trigger), grade $($caPost.grade))") }
                        else { Write-Host "cross-audit queued for $repoKey`:$ticketId (trigger $($caPost.trigger), grade $($caPost.grade))" }
                    }
                    elseif ($null -ne $caPost -and [string]$caPost.action -ceq 'capped') {
                        if ($compactConsole) { $footerNotes.Add("cross-audit capped (bounces $($caPost.bounces), maxBounces)") }
                        else { Write-Host "cross-audit capped for $repoKey`:$ticketId (bounces $($caPost.bounces), maxBounces)" }
                    }
                }
                catch {
                    if ($compactConsole) { $footerNotes.Add("cross-audit bookkeeping failed: $($_.Exception.Message)") }
                    else { Write-Host "cross-audit bookkeeping failed for $repoKey`:$ticketId`: $($_.Exception.Message)" -ForegroundColor DarkYellow }
                }

                # Rule 47: halt and kill clean up and never decide a status. The lease the pass held is released (done in
                # Invoke-PqPassChild), the resources above; the locks dead processes left are cleared, the ledger is
                # checked, so a half-written row shows at once instead of at the next ticket, and the files the pass
                # changed are named (S0082); pass.halt / pass.kill and console lines tell you.
                if ($childRes.killed) {
                    $cleanup = Invoke-PqStopCleanup -RepoPath $repoPath -HarnessRoot $harness -Since $passBegan -SessionId $killedSessionId -FileDoExe $killedFileDoExe -Slot $slot -RepoKey $repoKey -TicketId $ticketId -PassId $passId -OwnerSessionIds @($allEndedSessions)
                    $validate = $cleanup.validate
                    $cleanD = [ordered]@{ validate = $validate; locks = $cleanup.locks; changedFiles = @($cleanup.changed).Count }
                    if ($childRes.halted) {
                        $hSig = [string](Get-PqValue $childRes 'haltSignal' 'none')
                        if (-not $hSig) { $hSig = 'none' }
                        $hGrace = Get-PqValue $childRes 'haltGrace' 0
                        $hDegraded = [bool](Get-PqValue $childRes 'degradedToKill' $true)
                        $haltD = [ordered]@{ signal = $hSig; grace = $hGrace; degradedToKill = $hDegraded }
                        foreach ($ck in $cleanD.Keys) { $haltD[$ck] = $cleanD[$ck] }
                        $null = Write-PqEvent -Log $log -Ev 'pass.halt' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -Agent $agentName -D $haltD
                    }
                    else {
                        $killD = [ordered]@{ level = 'kill' }
                        foreach ($ck in $cleanD.Keys) { $killD[$ck] = $cleanD[$ck] }
                        $null = Write-PqEvent -Log $log -Ev 'pass.kill' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -Agent $agentName -D $killD
                    }
                    $lockText = (@($cleanup.locks.Keys | ForEach-Object { "$_ $($cleanup.locks[$_])" }) -join ', ')
                    Write-Host "pass $passNum ended by the owner's $(if ($childRes.halted) { 'halt' } else { 'kill' }); lease and resources released, dead locks cleared ($lockText; 1 = a live holder kept), ledger validate: $validate"
                    $changedList = @($cleanup.changed)
                    if ($changedList.Count -eq 0) { Write-Host "  no file of $repoKey changed since the pass began" }
                    else {
                        Write-Host "  $($changedList.Count) file(s) of $repoKey changed since the pass began - check them before the next pass:"
                        foreach ($cf in @($changedList | Select-Object -First 20)) { Write-Host "    $cf" }
                        if ($changedList.Count -gt 20) { Write-Host "    .. and $($changedList.Count - 20) more (git status in $repoPath)" }
                    }
                }

                # D5 (TASK-FLOW rule 41, robotDraftCap): a ticket the pass filed carries `source` robot on its ledger row,
                # and the count is the ledger's own - the robot-filed rows of a repository created on one local day
                # (Get-PqRobotFiled). No worker keeps a count, so it is the same after a restart and for every worker, and
                # a ticket the owner or a desk session filed while the pass ran is never counted. The rows are looked at in
                # every enabled repository, and a row two passes both saw is announced by the first (CANONR-0197). The ones
                # past the cap are kept out of every rank until the day ends under queueOrder rank (Get-PqIntakeCapped in
                # Get-PqNextRank); the owner is told.
                $draftCap = [int](Get-PqValue $Registry 'robotDraftCap' 20)
                $newIds = @(Get-PqNewTicketIds $idsBefore (Get-PqTicketIds $repoPath))
                $robotDayNow = Get-PqLocalDay
                $robotAfter = Get-PqRobotLook -Repos $robotRepos -Days @($robotDayBefore, $robotDayNow) -Cap $draftCap
                $robotNew = @(Get-PqRobotNew $robotBefore $robotAfter)
                $robotFirst = @(Request-PqIntakeAnnounce @($robotNew | ForEach-Object { "$($_.repo)`:$($_.id)" }))
                $robotNew = @($robotNew | Where-Object { $robotFirst -ccontains "$($_.repo)`:$($_.id)" })
                foreach ($filedRow in $robotNew) {
                    $null = Write-PqEvent -Log $log -Ev 'intake.robotDraft' -Run $runId -Repo $filedRow.repo -Id $filedRow.id -Pass $passId -Worker $slot -D ([ordered]@{ count = $filedRow.count; cap = $draftCap; capped = $filedRow.capped })
                    # Under queueOrder list the file is the order of work and a capped row is walked at its place
                    # (TASK-FLOW 0.68 section 44 item G): counted and told, not skipped.
                    if ($filedRow.capped -and (Get-PqQueueOrder $Registry) -cne 'list') {
                        $null = Write-PqEvent -Log $log -Ev 'dispatch.skip' -Run $runId -Repo $filedRow.repo -Id $filedRow.id -Worker $slot -D ([ordered]@{ why = 'intakeCap' })
                    }
                }
                $robotToday = @($robotAfter.rows.Values | Where-Object { $_.day -ceq $robotDayNow })
                if ($newIds.Count -gt 0) {
                    $ownToday = @($robotToday | Where-Object { $_.repo -ceq $repoKey }).Count
                    if ($compactConsole) { $footerFiled.Add("${repoKey}: $($newIds -join ', ') (today $ownToday/$draftCap)") }
                    else { Write-Host "pass $passNum left $($newIds.Count) new ticket(s) in ${repoKey}: $($newIds -join ', ') (robot-filed today: $ownToday of $draftCap)" }
                }
                foreach ($filedIn in @($robotNew | Group-Object -Property repo)) {
                    $repoToday = @($robotToday | Where-Object { $_.repo -ceq $filedIn.Name }).Count
                    if ($filedIn.Name -cne $repoKey) {
                        $otherIds = (@($filedIn.Group | ForEach-Object { $_.id }) -join ', ')
                        if ($compactConsole) { $footerFiled.Add("$($filedIn.Name): $otherIds (today $repoToday/$draftCap)") }
                        else { Write-Host "pass $passNum saw $($filedIn.Count) new robot-filed ticket(s) in $($filedIn.Name): $otherIds (robot-filed today: $repoToday of $draftCap)" }
                    }
                    $beyond = @($filedIn.Group | Where-Object { $_.capped }).Count
                    if ($beyond -gt 0) {
                        if ($compactConsole) { $footerNotes.Add("robot draft cap $draftCap reached in $($filedIn.Name) (+$beyond wait)") }
                        else { Write-Host "the cap of $draftCap robot-filed tickets a day in $($filedIn.Name) is reached - the $beyond beyond it wait for tomorrow or for the owner" }
                    }
                }

                $detectorStatus = [string](Get-PqValue (Get-PqValue $pick.record 'limitDetector') 'status' 'unproven')
                if (-not $detectorStatus) { $detectorStatus = 'unproven' }
                $patternId = [string](Get-PqValue (Get-PqValue $pick.record 'limitDetector') 'pattern' '')
                for ($limit = 0; $limit -lt $outcomeRes.limits; $limit++) {
                    $evD = [ordered]@{
                        agent = $agentName
                        source = 'log'
                        detector = $detectorStatus
                    }
                    if ($patternId) { $evD.matched = $patternId }
                    $null = Write-PqEvent -Log $log -Ev 'pass.limit' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -D $evD
                }

                # Rule 48: the only thing that moves a ticket to the next provider of agentOrder is the provider's usage
                # limit, read from its own output (claude: its transcript; the others: the record's limitDetector
                # pattern in the pass's log). The provider is held machine-wide - until the reset time the runner read,
                # else for limitPollMinutes and then one probe pass - and the ticket is neither dropped nor counted
                # against: a limit is nothing the ticket did. A failure with no limit text in it is an ordinary failed
                # pass and is never taken for a limit. A pass that ends without a limit clears a poll hold: it was the probe.
                $agentHeldNow = $false
                if ($isProbe) {
                    $probeResult = Get-PqProbeResult $outcomeRes.limits ([bool]$childRes.killed) ([bool]$childRes.failed) ([string]$outcomeRes.outcome)
                    $null = Write-PqEvent -Log $log -Ev 'agent.probe' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -Agent $agentName -D ([ordered]@{ agent = $agentName; result = $probeResult })
                }
                if (-not $childRes.killed -and -not $childRes.failed) {
                    if ($outcomeRes.limits -gt 0) {
                        $heldUntil = Get-PqRunnerLimitUntil -RepoPath $repoPath -Agent $agentName
                        # Where the time came from (TASK-FLOW 0.50): the runner's hold file carries a time the runner read itself.
                        $resetSource = if ($heldUntil) { 'log' } else { 'guessed' }
                        # The runner times only a limit it reads from a Claude transcript; another provider's message may still
                        # say when it lifts, in the pass's own log.
                        if (-not $heldUntil -and $agentName -cne 'claude') {
                            $logReset = Get-PqLogLimitReset -RepoPath $repoPath -TicketId $ticketId -Record $pick.record
                            if ($logReset) { $heldUntil = [string](Get-PqValue $logReset 'until'); $resetSource = [string](Get-PqValue $logReset 'resetSource') }
                        }
                        # The hold with its events: agent.hold, and once per hold the start of its agent.fallback (TASK-FLOW 0.50).
                        # CANONR-1598: a refused connection is a server that is not running, not a spent quota. The hold and the
                        # fallback stay; the message says what happened, and the watcher of the local server is asked to start it.
                        $limitKind = if ($agentName -cne 'claude') { Get-PqPassLimitKind -RepoPath $repoPath -TicketId $ticketId -Agent $agentName -Record $pick.record } else { '' }
                        $holdWrite = Set-PqAgentHoldFromPass -Log $log -Name $agentName -Pass $passId -Detector $detectorStatus -Until $heldUntil -ResetSource $resetSource -Record $pick.record `
                            -Run $runId -Repo $repoKey -Id $ticketId -Worker $slot -Reason $limitKind
                        $agentHeldNow = $true
                        $heldUntil = $holdWrite.until
                        $poll = [int](Get-PqValue $pick.record 'limitPollMinutes' 30)
                        $when = if ($heldUntil) { "until $(([DateTimeOffset]::Parse($heldUntil)).LocalDateTime.ToString('yyyy-MM-dd HH:mm'))" } else { "no reset time given, probed again in $poll min" }
                        if ($limitKind -ceq 'server-down') {
                            $startNote = if ($agentName -ceq 'local') { Start-PqLocalServer } else { "the server of $agentName does not answer" }
                            if ($compactConsole) { $footerNotes.Add("server down: $agentName held $when -> next provider; $startNote") }
                            else { Write-Host "provider $agentName is not reachable (connection refused), not a spent usage limit - held $when; the ticket goes to the next provider of the order. $startNote" }
                        }
                        elseif ($compactConsole) { $footerNotes.Add("limit: $agentName held $when -> next provider") }
                        else { Write-Host "provider $agentName has spent its usage limit - held $when; the ticket goes to the next provider of the order" }
                    }
                    else {
                        $oldHold = Get-PqAgentHold $agentName
                        $oldUntil = Get-PqValue $oldHold 'until'
                        $stillFuture = $false
                        if ($oldUntil) { try { $stillFuture = [DateTimeOffset]::Parse([string]$oldUntil) -gt [DateTimeOffset]::UtcNow } catch { } }
                        # The cleared hold with its events: agent.resume and the end of its agent.fallback (TASK-FLOW 0.50).
                        if (-not $stillFuture) {
                            $null = Remove-PqAgentHoldAfterPass -Log $log -Name $agentName -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot
                        }
                        if ($agentName -cne 'claude' -and -not $outcomeRes.moved -and $elapsedSec -lt $script:PqFastFailureSeconds -and $outcomeRes.outcome -cin @('child-failed', 'launch-failed')) {
                            Write-Host "provider $agentName failed fast (${elapsedSec}s, $($outcomeRes.outcome)) and no usage-limit text was found in its output - not taken for a limit, so the order does not move on; if it was one, extend limitDetector.pattern of the '$agentName' record (the pass's output is in the repository's runs folder, $(if ($agentName) { "$ticketId.$agentName.log" } else { "$ticketId.log" }))"
                        }
                    }
                }

                # CANONR-0387: bounded retry on launch-failed (launches == 0) before firing ticket.dropped.
                $passKey = "$repoKey`:$ticketId"
                $retryingLaunchFail = $false
                if ($null -eq $named -and -not $agentHeldNow -and $outcomeRes.outcome -ceq 'launch-failed' -and [int]$outcomeRes.launches -eq 0) {
                    $prevAttempts = if ($launchFailRetries.ContainsKey($passKey)) { [int]$launchFailRetries[$passKey] } else { 0 }
                    $nextAttempt = $prevAttempts + 1
                    $retryPlan = Get-PqLaunchFailRetry -AttemptIndex $nextAttempt
                    if ($retryPlan.retry) {
                        $launchFailRetries[$passKey] = $nextAttempt
                        $transient[$passKey] = @{ until = [DateTime]::UtcNow.AddSeconds($retryPlan.backoffSeconds); why = 'launchFailed' }
                        $retryingLaunchFail = $true
                        Write-Host "ticket $passKey launch failed (attempt $nextAttempt of $($retryPlan.maxRetries + 1)) - retrying in $($retryPlan.backoffSeconds) s$(if ($launchErr) { ": $(ConvertTo-PqCut $launchErr 160)" })" -ForegroundColor DarkYellow
                    }
                    else {
                        $launchFailRetries.Remove($passKey)
                    }
                }
                else {
                    $launchFailRetries.Remove($passKey)
                }

                # V5: A ticket that did not advance (or failed, except on limit-hit, provider-error, self-yield, drift-requeue, cross-audit outcomes, or bounded launch-failed retry)
                if ($isCrossAuditPass -and $null -ne $caPost -and [string]$caPost.action -ceq 'deferred' -and -not $Drain -and -not $agentHeldNow) {
                    $caBackoff["$repoKey`:$ticketId"] = [DateTime]::UtcNow.AddSeconds(60)
                }
                if (-not $isCrossAuditPass -and -not $retryingLaunchFail -and -not $agentHeldNow -and $outcomeRes.outcome -cnotin @('limit-hit', 'provider-error', 'self-yield') -and $outcomeRes.outcome -cnotin @('cross-audit-pass', 'cross-audit-bounce', 'drift-requeue') -and $outcomeRes.outcome -cne 'device-wait' -and (-not $advanced -or $outcomeRes.outcome -cnotin @('ok', 'context-handoff'))) {
                    $exclude.Add("$repoKey`:$ticketId")
                    $mark = Get-PqDropMark -RepoPath $repoPath -TicketId $ticketId
                    if ($null -ne $mark) { $drops["$repoKey`:$ticketId"] = @{ repo = $repoKey; id = $ticketId; mark = $mark } }
                    $null = Write-PqEvent -Log $log -Ev 'ticket.dropped' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -D ([ordered]@{
                        statusAt = Get-PqValue $mark 'status'
                        updatedAt = Get-PqValue $mark 'updated'
                        specMtime = Get-PqValue $mark 'specMtime'
                        after = $passCount + 1
                    })
                }

                if ($outcomeRes.outcome -ceq 'device-wait') {
                    Set-PqDeviceWaitHold -Repo $repoKey -Id $ticketId
                    Write-Host "ticket $repoKey`:$ticketId device-wait: no emulator slot was free - not offered again until one is"
                }

                if ($outcomeRes.outcome -eq 'provider-error') {
                    $pStreak = 1 + [int]$script:PqProviderStreaks[$agentName]
                    $script:PqProviderStreaks[$agentName] = $pStreak
                    $pSleep = [Math]::Min(600, 120 * $pStreak)
                    $null = Write-PqEvent -Log $log -Ev 'pass.providerError' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -Worker $slot -Agent $agentName -D ([ordered]@{
                        agent = $agentName
                        streak = $pStreak
                        sleepSeconds = $pSleep
                        outcome = 'provider-error'
                    })
                    Write-Host "provider error on $agentName (streak $pStreak) - sleeping ${pSleep}s before retrying ticket" -ForegroundColor DarkYellow
                    if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient }
                    Wait-SzaFileDoDuration -Duration "${pSleep}s"
                } else {
                    if ($script:PqProviderStreaks.ContainsKey($agentName)) { $script:PqProviderStreaks[$agentName] = 0 }
                }

                if ($currentRepoLock) {
                    Unlock-PqRepo -LockFile $currentRepoLock
                    $currentRepoLock = $null
                }
                # A drain (rule 47) goes on with the ticket of the pass that was in flight when it was read, while the pass
                # advances it - under a drain of any target (S0082); the worker state names the carry so another worker
                # leaves the stop over it alone.
                $drainCarry = $null
                $drainCarryAgent = ''
                $sNow = Get-PqApplicableStop -Stops @(Get-PqStopFiles) -Slot $slot -Repo $repoKey -Agent $agentName -Ticket "$repoKey`:$ticketId"
                if (-not $isCrossAuditPass -and (Test-PqDrainCarry $sNow $advanced ([bool]$childRes.killed))) { $drainCarry = "$repoKey`:$ticketId"; $drainCarryAgent = [string]$agentName }
                Set-PqWorkerState -Slot $slot -Repo $null -Ticket $null -Carry $drainCarry -CarryAgent $drainCarryAgent
                Invoke-PqTurnMemoryTrim -PickerCache $turnPickerCache -RankSnapshots $xrepoSnaps
                $slotWaitSince = ''
                $slotWaitAgents = @()
                $slotYielded.Clear()

                if ($outcomeRes.moved) { $movedCount++ }
                if ($compactConsole) {
                    $statusAfterNow = [string]$outcomeRes.statusAfter
                    $badge = switch ([string]$outcomeRes.outcome) {
                        'ok'                 { if ($statusAfterNow -in @('Verified', 'Implemented')) { 'DONE' } elseif ($statusAfterNow -like 'Block*') { 'BLOCKED' } elseif ($outcomeRes.moved) { 'MOVED' } elseif ($outcomeRes.progressed) { 'PROGRESSED' } else { 'OK' } }
                        'self-yield'         { 'SELF-YIELD' }
                        'drift-requeue'      { 'DRIFT REQUEUE' }
                        'device-wait'        { 'DEVICE WAIT' }
                        'cross-audit-pass'   { 'AUDIT PASS' }
                        'cross-audit-bounce' { 'AUDIT BOUNCE' }
                        'context-handoff'    { 'HANDOFF' }
                        'limit-hit'          { 'LIMIT' }
                        'timeout'            { 'TIMEOUT' }
                        'ceiling-hit'        { 'CEILING' }
                        'killed'             { 'KILLED' }
                        'halted'             { 'HALTED' }
                        'idle-stall'         { 'STALL' }
                        'no-progress'        { 'NO-PROGRESS' }
                        'provider-error'     { 'PROVIDER ERR' }
                        'readOnlyViolation'  { 'RO VIOLATION' }
                        # Another session took the ticket between the rank and the runner's claim: nothing was launched.
                        'claim-lost-before-launch' { 'BUSY' }
                        default              { 'FAILED' }
                    }
                    $badgeColor = switch ($badge) {
                        'DONE'         { 'Green' }
                        'MOVED'        { 'Green' }
                        'PROGRESSED'   { 'Green' }
                        'OK'           { 'Green' }
                        'SELF-YIELD'   { 'Cyan' }
                        'DRIFT REQUEUE' { 'Cyan' }
                        'DEVICE WAIT'  { 'Cyan' }
                        'AUDIT PASS'   { 'Cyan' }
                        'AUDIT BOUNCE' { 'Cyan' }
                        'HANDOFF'      { 'Cyan' }
                        'BLOCKED'      { 'Yellow' }
                        'BUSY'         { 'Yellow' }
                        'NO-PROGRESS'  { 'DarkYellow' }
                        'LIMIT'        { 'Magenta' }
                        default        { 'Red' }
                    }
                    $ruleW = Get-PqRuleWidth
                    $thickRule = [string]::new([char]0x2501, $ruleW)
                    $thinRule = [string]::new([char]0x2500, $ruleW)
                    $costPart = if ($null -ne $outcomeRes.costUsd) { '  |  $' + ('{0:0.00}' -f [double]$outcomeRes.costUsd) } else { '' }
                    $filesPart = if ([int]$outcomeRes.changedFiles -gt 0) { "  |  $($outcomeRes.changedFiles) files" } else { '' }
                    Write-Host $thinRule -ForegroundColor DarkGray
                    Write-Host "  $($badge.PadRight(6)) [pq$slot #$passNum]  $repoKey`:$ticketId  |  $statusBefore -> $statusAfterNow  |  $(Format-PqElapsed $elapsedSec)$costPart$filesPart" -ForegroundColor $badgeColor

                    $doneText = [string]$outcomeRes.finalSummary
                    $checksText = [string]$outcomeRes.finalChecks
                    $nextParts = [Collections.Generic.List[string]]::new()
                    $nextSeen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                    foreach ($candNote in (@([string]$outcomeRes.finalNext) + @($footerNotes))) {
                        $ct = ([string]$candNote).Trim()
                        if ($ct -and $nextSeen.Add($ct)) { $nextParts.Add($ct) }
                    }
                    # Fallback for older journal rows that only populated finalLines.
                    if (-not $doneText -and -not $checksText -and $nextParts.Count -eq 0 -and @($outcomeRes.finalLines).Count -gt 0) {
                        foreach ($fl in @($outcomeRes.finalLines)) {
                            if ($fl -match '^(?i)Summary\s*:\s*(.+)$') { if (-not $doneText) { $doneText = $Matches[1].Trim() } }
                            elseif ($fl -match '^(?i)Checks?\s*:\s*(.+)$') { if (-not $checksText) { $checksText = $Matches[1].Trim() } }
                            elseif ($fl -match '^(?i)Next\s*:\s*(.+)$') {
                                $nt = $Matches[1].Trim()
                                if ($nt -and $nextSeen.Add($nt)) { $nextParts.Add($nt) }
                            }
                            elseif (-not $doneText) { $doneText = $fl.Trim() }
                        }
                    }
                    $okBadges = @('DONE', 'MOVED', 'PROGRESSED', 'OK', 'SELF-YIELD', 'DRIFT REQUEUE', 'AUDIT PASS', 'AUDIT BOUNCE', 'HANDOFF')
                    if ($doneText) {
                        $lbl = if ($badge -in $okBadges) { 'Done:' } else { 'Result:' }
                        Write-PqCardField -Label $lbl -Text $doneText -LabelColor 'DarkGray' -TextColor 'White' -Width $ruleW -MaxLines 4
                    }
                    elseif ($badge -notin $okBadges) {
                        $endText = if ($badge -ceq 'BUSY') { 'another session holds the ticket - no agent was launched' } else { "ended with $($outcomeRes.outcome) (no summary)" }
                        Write-PqCardField -Label 'Result:' -Text $endText -LabelColor 'DarkGray' -TextColor 'Gray' -Width $ruleW -MaxLines 2
                    }
                    if ($checksText) {
                        Write-PqCardField -Label 'Checks:' -Text $checksText -LabelColor 'DarkGray' -TextColor 'Gray' -Width $ruleW -MaxLines 2
                    }
                    if ($nextParts.Count -gt 0) {
                        Write-PqCardField -Label 'Next:' -Text ($nextParts -join '; ') -LabelColor 'DarkGray' -TextColor 'Yellow' -Width $ruleW -MaxLines 2
                    }
                    if ($footerFiled.Count -gt 0) {
                        Write-PqCardField -Label 'Filed:' -Text ($footerFiled -join '; ') -LabelColor 'DarkGray' -TextColor 'DarkCyan' -Width $ruleW -MaxLines 2
                    }
                    $showLog = $badge -in @('FAILED', 'TIMEOUT', 'NO-PROGRESS', 'LIMIT', 'KILLED', 'HALTED', 'STALL', 'CEILING', 'PROVIDER ERR', 'RO VIOLATION')
                    if ($showLog -and $outcomeRes.logFile) {
                        Write-PqCardField -Label 'Log:' -Text ([string]$outcomeRes.logFile) -LabelColor 'DarkGray' -TextColor 'DarkGray' -Width $ruleW -MaxLines 1
                    }
                    Write-Host $thickRule -ForegroundColor $badgeColor
                    Write-Host ''
                    try { $host.UI.RawUI.WindowTitle = "[pq$slot] idle" } catch { }
                }
                else {
                    Write-Host "pass $passNum $repoKey`:$ticketId $statusBefore -> $($outcomeRes.statusAfter)$titlePart ($($outcomeRes.outcome), ${elapsedSec}s)"
                }
                $errStreak = 0
                $lastRunErrText = ''
                $sameRunErrStreak = 0
            }
            catch {
                # A turn that fails is recorded and skipped, never the end of the run (TASK-FLOW EVENTS 3.1, run.error): an
                # unattended night must not stop on one bad payload. The ticket the turn held is dropped like a pass that
                # did not move, and the loop pauses first, longer each time in a row, so a failure that repeats cannot spin.
                $err = $_
                $turnPickerCache.Clear()
                $rerankAfterSkip = $false
                if ($currentRepoLock) {
                    try { Unlock-PqRepo -LockFile $currentRepoLock } catch { }
                    $currentRepoLock = $null
                }
                if ($null -ne $heldResources) {
                    try { $null = Remove-PqResources -RepoKey $heldResourcesRepo -TicketId $heldResourcesId } catch { }
                    $heldResources = $null
                }
                try { Set-PqWorkerState -Slot $slot -Repo $null -Ticket $null } catch { }
                Invoke-PqTurnMemoryTrim -PickerCache $turnPickerCache -RankSnapshots $xrepoSnaps
                $slotWaitSince = ''
                $slotWaitAgents = @()
                $slotYielded.Clear()
                $errStreak++
                $retryIn = [Math]::Min(600, 60 * $errStreak)
                $turnKey = if ($turnRepo -and $turnId) { "$turnRepo`:$turnId" } else { $null }
                if ($turnKey -and -not $exclude.Contains($turnKey)) {
                    $exclude.Add($turnKey)
                    try {
                        $mark = Get-PqDropMark -RepoPath $turnPath -TicketId $turnId
                        if ($null -ne $mark) { $drops[$turnKey] = @{ repo = $turnRepo; id = $turnId; mark = $mark } }
                    }
                    catch { }
                }
                $where = if ($err.InvocationInfo -and $err.InvocationInfo.ScriptName) { " at $([IO.Path]::GetFileName($err.InvocationInfo.ScriptName)):$($err.InvocationInfo.ScriptLineNumber)" } else { '' }
                $errText = "$($err.Exception.Message)$where"
                if ($errText -and $errText -ceq $lastRunErrText) {
                    $sameRunErrStreak++
                } else {
                    $lastRunErrText = $errText
                    $sameRunErrStreak = 1
                }
                $d = [ordered]@{ err = (ConvertTo-PqCut $errText 300); stage = 'turn' }
                if ($turnKey) { $d.repo = $turnRepo; $d.id = $turnId }
                $d.retryIn = $retryIn
                $null = Write-PqEvent -Log $log -Ev 'run.error' -Run $runId -Worker $slot -D $d
                $dropPart = if ($turnKey) { " ($turnKey dropped)" } else { '' }
                if ($sameRunErrStreak -ge 3) {
                    Write-Host "run ended: 3 consecutive errors with the same text: $errText"
                    $exitCode = 1
                    break
                }
                if ($null -ne $named) {
                    $namedFail = "the turn failed ($errText)"
                    Write-Host "turn failed: $errText$dropPart"
                    break
                }
                Write-Host "turn failed: $errText$dropPart - the loop goes on in $retryIn s"
                $waiting = $false
                if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient }
                for ($w = 0; $w -lt $retryIn -and -not [IO.File]::Exists($stopPath); $w++) { Wait-SzaFileDoDuration -Duration '1s' } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
            }
        }
        # A named start exits 0 only when its pass ran; any other ending (a reason above, STOP, the end time) is 3.
        # A pass whose child ran but whose bookkeeping failed afterwards still ran: exit 0, the failure was printed above.
        if ($null -ne $named -and $passCount -eq 0 -and $exitCode -eq 0 -and -not $namedPassRan) {
            if (-not $namedFail) { $namedFail = 'the run was stopped before the pass (STOP, a stop request or the end time)' }
            Write-Host "pq: ticket $($named.repo):$($named.id) not run - $namedFail"
            $exitCode = 3
        }
    }
    catch {
        $exitCode = 2
        throw
    }
    finally {
        $runSw.Stop()
        $totalElapsed = [Math]::Round($runSw.ElapsedMilliseconds / 1000, 1)
        try {
            $null = Write-PqEvent -Log $log -Ev 'run.end' -Run $runId -Worker $slot -D ([ordered]@{
                exit = $exitCode
                passes = $passCount
                moved = $movedCount
                elapsed = $totalElapsed
                # S0082 (EVENTS 3.1): this line counts itself; logErrors are the write failures the handle met.
                eventsWritten = [long]$log.Written + 1
                logErrors = [int]$log.Errors
            })
        }
        catch { }
        if ($null -ne $activeCacheClaim) {
            try { $null = Release-PqRankCacheClaim -Slot $slot -RepoKey $activeCacheClaim.repo -TicketId $activeCacheClaim.id } catch { }
            $activeCacheClaim = $null
        }
        if ($currentRepoLock) {
            Unlock-PqRepo -LockFile $currentRepoLock
            $currentRepoLock = $null
        }
        if ($null -ne $heldResources) {
            try { $null = Remove-PqResources -RepoKey $heldResourcesRepo -TicketId $heldResourcesId } catch { }
            $heldResources = $null
        }
        try { $null = Write-PqPollSummary -Stats $pollStats -Log $log } catch { }
        Remove-PqWorkerState -Slot $slot
        try { $null = Close-PqLog -Log $log } catch { }
        try { if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient } } catch { }
        if ($compactConsole) {
            try { $host.UI.RawUI.WindowTitle = "[pq$slot] stopped ($passCount passes)" } catch { }
            Write-Host "[pq$slot] stopped | passes=$passCount moved=$movedCount exit=$exitCode" -ForegroundColor Cyan
        }
        else {
            try { $host.UI.RawUI.WindowTitle = "pq - stopped" } catch { }
            Write-Host "pq stopped: passes=$passCount exit=$exitCode"
        }
    }
    return $exitCode
}

# Independent cross-model audit state store, qualification predicate, and reviewer selector (TASK-FLOW 0.74).
# Loaded after Invoke-PqStateLock and $script:PqMoveRetryDelaysMs exist; guard avoids recursion when cross-audit.ps1 loads first.
$pqCaLoadingVar = Get-Variable -Name PqCrossAuditLoading -Scope Script -ErrorAction Ignore
if (-not ($null -ne $pqCaLoadingVar -and [bool]$pqCaLoadingVar.Value) -and (-not (Test-SzaFunction Test-PqCrossAuditQualifies) -or $null -eq (Get-Variable -Name PqCrossAuditTerminalLimit -Scope Script -ErrorAction Ignore))) {
    . (Join-Path $PSScriptRoot 'cross-audit.ps1')
}
