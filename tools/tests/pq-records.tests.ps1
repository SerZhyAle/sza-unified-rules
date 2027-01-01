#requires -Version 7.0
<# Fast cases of the queue records that decide (CANONR-0208, TASK-FLOW 0.51 section 27). Exit 0 on success, 1 on a
failed assertion.

Cases:
  1. outcome spelling: an unmoved run is journalled no-progress, an observed claim loss keeps its own outcome, a new
     portfolio row says no-progress for an old journal row, and the idle hold counts both spellings
  2. recovery of a dead worker: the row ends at the last pass.beat of its pass, records detectedAfterMinutes and carries
     run, pass, model and statusBefore; with no beat it ends at the repository lock's write time; a state written by an
     older worker still gives a row
  3. the pass facts of a worker state survive a refresh of its seen stamp; pass.beat is due once per five minutes
  4. the retry walk: three offers without net advance hold, progress and neutral outcomes do not
  5. the rank: the fourth offer is held, an edit of the spec lifts it, rows older than 24 h expire, a named start passes
  6. an unchanged blocker result is said once, across readers, and its release once
  7. old day files are zipped, readers see them, a file a writer holds and the newest 14 days stay plain
  8. findings: PQ-RACE01 points at the rows; the findings over reserved events and the live-log paths are gone
Touches: portfolio/lib (events, loop, offer-limit, rank, analysis, paths, ledger-watch), batch/_idle-runs.ps1,
Resolve-RunOutcome of batch/run-spec-queue.ps1 (read through the parser; the runner is not run), and a throwaway
directory under the system temp directory (SZA_PORTFOLIO_ROOT and SZA_PROJECT_ROOT for the duration of the script),
removed at the end. Starts no child process. Writes nothing else. #>
# As pq.ps1 runs these libraries.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$pqLib = Join-Path $harness 'portfolio/lib'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-records-' + [guid]::NewGuid().ToString('N'))
$portfolio = Join-Path $scratch 'portfolio'
$repo = Join-Path $scratch 'demo-repo'
foreach ($d in @($portfolio, (Join-Path $repo 'PLAN'), (Join-Path $repo 'temp/spec-queue'))) { $null = [IO.Directory]::CreateDirectory($d) }
$utf8 = [Text.UTF8Encoding]::new($false)
$priorRoot = $env:SZA_PORTFOLIO_ROOT
$priorProject = $env:SZA_PROJECT_ROOT
$env:SZA_PORTFOLIO_ROOT = $portfolio
$env:SZA_PROJECT_ROOT = $repo
# The profile names the old spelling alone: the idle hold must still count a row of the new one.
[IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), '{"runner":{"idleOutcomes":["ok","no-progress-or-claim-lost"]}}', $utf8)

. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'picker.ps1')
. (Join-Path $pqLib 'rank.ps1')
. (Join-Path $pqLib 'xrepo.ps1')
. (Join-Path $pqLib 'waiting.ps1')
. (Join-Path $pqLib 'analysis.ps1')
. (Join-Path $harness 'batch/_idle-runs.ps1')

$script:failed = 0
$script:passed = 0
function Assert-Equal($Actual, $Expected, [string] $Case) {
    if ("$Actual" -cne "$Expected") { $script:failed++; Write-Host "FAIL $Case - expected [$Expected], got [$Actual]" -ForegroundColor Red }
    else { $script:passed++; Write-Host "PASS $Case" }
}
function Read-Rows([string] $Path) { return @([IO.File]::ReadAllLines($Path) | Where-Object { $_.Trim() } | ForEach-Object { ConvertFrom-Json $_ -DateKind String }) }
$clockFormat = "yyyy-MM-dd'T'HH:mm:ss"

try {
    # ---- 1. outcome spelling ----
    $tokens = $null; $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $harness 'batch/run-spec-queue.ps1'), [ref]$tokens, [ref]$errors)
    $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Resolve-RunOutcome' }, $true)
    . ([scriptblock]::Create($fn.Extent.Text))
    $quick = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Draft' -StatusAfter 'Draft' -ElapsedSeconds 30
    Assert-Equal $quick.Outcome 'no-progress' 'outcome: a quick unmoved run is no-progress'
    $lost = Resolve-RunOutcome -Outcome 'claim-lost' -ExitCode 0 -StatusBefore 'Draft' -StatusAfter 'Approved' -ElapsedSeconds 30
    Assert-Equal "$($lost.Outcome)/$($lost.Moved)" 'claim-lost/False' 'outcome: an observed claim loss keeps its own outcome'
    function Get-PqTicketRecord { param($RepoPath, $Id, $HarnessRoot) return [pscustomobject]@{ id = $Id; status = 'Draft' } }
    [IO.File]::WriteAllText((Join-Path $repo 'temp/spec-queue/runs-pq9.jsonl'), '{"id":"S0009","outcome":"no-progress-or-claim-lost","finishedAt":"2026-11-12T09:00:00","exitCode":0,"costUsd":0.1,"priceAsOf":"2026-11-12","usage":{"model":"m","input":1,"output":1,"cacheRead":0,"cacheWrite":0,"requests":1,"complete":true}}' + "`n", $utf8)
    $po = Read-PqPassOutcome -RepoPath $repo -Instance 'pq9' -TicketId 'S0009' -StatusBefore 'Draft' -ChildExitCode 0
    Assert-Equal "$($po.outcome)/$($po.costUsd)/$($po.Contains('priceAsOf'))" 'no-progress/0.1/False' 'outcome: a new row says no-progress and carries no price date'
    Assert-Equal "$(ConvertTo-PqPassEndOutcome 'no-progress')/$(ConvertTo-PqPassEndOutcome 'no-progress-or-claim-lost')" 'noProgress/noProgress' 'outcome: both spellings are noProgress in the event'
    Assert-Equal (($script:IdleRunDefaultOutcomes -contains 'no-progress') -and ($script:IdleRunDefaultOutcomes -contains 'no-progress-or-claim-lost')) $true 'idle: the default set names both spellings'
    [IO.File]::WriteAllText((Join-Path $repo 'temp/spec-queue/runs-a.jsonl'), (@(
        '{"id":"T1","statusBefore":"Draft","statusAfter":"Draft","moved":false,"outcome":"no-progress-or-claim-lost","finishedAt":"2026-11-12T10:00:00"}'
        '{"id":"T1","statusBefore":"Draft","statusAfter":"Draft","moved":false,"outcome":"no-progress","finishedAt":"2026-11-12T11:00:00"}'
    ) -join "`n") + "`n", $utf8)
    Assert-Equal "$((Get-IdleRunSeries -Id 'T1' -Refresh).Count)/$(Test-IdleRunHeld -Id 'T1')" '2/True' 'idle: a profile naming the old spelling counts old and new rows'

    # ---- 2. recovery of a dead worker ----
    $null = Initialize-PqRoot
    $runDir = Join-Path $portfolio 'run'
    $null = [IO.Directory]::CreateDirectory($runDir)
    $runsFile = Join-Path $portfolio 'runs.jsonl'
    $now = [DateTimeOffset]::UtcNow
    $start = $now.AddMinutes(-120)
    $beatTime = $now.AddMinutes(-100)
    Set-PqClock -Now { $beatTime }
    $beatLog = Open-PqLog -Writer 'w2' -Run 'R-dead'
    $null = Write-PqEvent -Log $beatLog -Ev 'pass.beat' -Run 'R-dead' -Repo 'demo' -Id 'S0001' -Pass 'R-dead.1' -Worker 2 -D @{ elapsed = 60 }
    $null = Write-PqEvent -Log $beatLog -Ev 'pass.beat' -Run 'R-dead' -Repo 'demo' -Id 'S0002' -Pass 'R-dead.0' -Worker 2 -D @{ elapsed = 60 }
    Close-PqLog -Log $beatLog
    Reset-PqClock
    $iso = "yyyy-MM-dd'T'HH:mm:ss.fff'Z'"
    $dead = [pscustomobject]@{ pid = 99999999; repository = 'demo'; ticket = 'S0001'; agent = 'claude'; since = $start.AddMinutes(-1).UtcDateTime.ToString($iso)
        run = 'R-dead'; pass = 'R-dead.1'; passSince = $start.UtcDateTime.ToString($iso); statusBefore = 'Approved'; model = 'sonnet' }
    Reclaim-PqDeadWorker -WorkerState $dead -Slot 2 -Root $portfolio 6>$null
    $row = (Read-Rows $runsFile)[-1]
    Assert-Equal $row.finishedAt $beatTime.LocalDateTime.ToString($clockFormat) 'reclaim: the row ends at the last beat of the pass'
    Assert-Equal "$($row.minutes)/$($row.outcome)" '20/orphaned' 'reclaim: the minutes count from the start to that beat'
    Assert-Equal ([Math]::Abs([double]$row.detectedAfterMinutes - 100) -lt 1) $true 'reclaim: the detection lag is recorded apart'
    Assert-Equal "$($row.run)/$($row.pass)/$($row.model)/$($row.statusBefore)" 'R-dead/R-dead.1/sonnet/Approved' 'reclaim: run, pass, model and statusBefore come from the worker state'
    $end = @((Read-PqWindowEvents -Root $portfolio).events | Where-Object { $_.ev -ceq 'pass.end' })[-1]
    Assert-Equal "$($end.pass)/$($end.d.elapsed)/$($end.d.outcome)" 'R-dead.1/1200/orphaned' 'reclaim: pass.end carries the same elapsed time'

    $lockFile = Join-Path $runDir 'repo-demo.lock'
    [IO.File]::WriteAllText($lockFile, '{"pid":99999999}', $utf8)
    $lockTime = $now.AddMinutes(-90).UtcDateTime
    [IO.File]::SetLastWriteTimeUtc($lockFile, $lockTime)
    $noBeat = [pscustomobject]@{ pid = 99999999; repository = 'demo'; ticket = 'S0003'; agent = 'codex'; since = $start.UtcDateTime.ToString($iso)
        run = 'R-lock'; pass = 'R-lock.1'; passSince = $start.UtcDateTime.ToString($iso); statusBefore = 'Draft'; model = '' }
    Reclaim-PqDeadWorker -WorkerState $noBeat -Slot 3 -Root $portfolio 6>$null
    $row = (Read-Rows $runsFile)[-1]
    Assert-Equal "$($row.finishedAt)/$($row.minutes)" "$($lockTime.ToLocalTime().ToString($clockFormat))/30" 'reclaim: with no beat the row ends at the repository lock time'

    [IO.File]::Delete($lockFile)
    $old = [pscustomobject]@{ pid = 99999999; repository = 'demo'; ticket = 'S0004'; agent = 'claude'; since = $start.UtcDateTime.ToString($iso) }
    Reclaim-PqDeadWorker -WorkerState $old -Slot 4 -Root $portfolio 6>$null
    $row = (Read-Rows $runsFile)[-1]
    Assert-Equal "$($row.run)/$($row.pass)/$($row.minutes)/$($row.finishedAt)" "R-orphaned/P-orphaned-w4/0/$($start.LocalDateTime.ToString($clockFormat))" 'reclaim: a state of an older worker ends where it started'

    # ---- 3. the worker state and the beat ----
    Set-PqWorkerState -Slot 5 -Repo 'demo' -Ticket 'S0001' -Agent 'claude'
    Set-PqWorkerPass -Slot 5 -Run 'R-live' -Pass 'R-live.1' -StatusBefore 'Draft' -Model 'opus'
    Update-PqWorkerSeen -Slot 5
    $state = Read-PqState (Join-Path $runDir 'worker-5.json')
    Assert-Equal "$($state.pass)/$($state.statusBefore)/$($state.model)/$($state.ticket)/$([bool]$state.passSince)" 'R-live.1/Draft/opus/S0001/True' 'worker: the pass facts survive a seen refresh'
    $beats = @{}
    $due = @(1..11 | ForEach-Object { 60 * $_ } | Where-Object { Test-PqBeatDue $beats $_ })
    Assert-Equal ($due -join ',') '60,360,660' 'beat: one pass.beat per five minutes'

    # ---- 4. the retry walk ----
    $t0 = [datetime]::Now.AddHours(-5)
    $script:n = 0
    function New-Offer([string] $Before, [string] $After, [string] $Outcome = 'ok') {
        $script:n++
        return [pscustomobject]@{ repo = 'demo'; id = 'S0001'; statusBefore = $Before; statusAfter = $After; outcome = $Outcome; finishedAt = $t0.AddMinutes($script:n).ToString($clockFormat) }
    }
    function Test-Stuck($Rows) { return ($null -ne (Get-PqStuckOffers -Rows $Rows)) }
    Assert-Equal (Test-Stuck @((New-Offer 'Draft' 'Draft'), (New-Offer 'Draft' 'Draft'))) $false 'walk: two offers never hold'
    Assert-Equal (Test-Stuck @((New-Offer 'Draft' 'Draft'), (New-Offer 'Draft' 'Draft'), (New-Offer 'Draft' 'Draft'))) $true 'walk: three unmoved offers hold'
    Assert-Equal (Test-Stuck @((New-Offer 'Draft' 'Approved'), (New-Offer 'Approved' 'Tactical'), (New-Offer 'Tactical' 'Implemented'))) $false 'walk: a ticket that advances is not held'
    Assert-Equal (Test-Stuck @((New-Offer 'In Progress' 'Partial'), (New-Offer 'Partial' 'In Progress'), (New-Offer 'In Progress' 'Partial'), (New-Offer 'Partial' 'In Progress'))) $true 'walk: moving there and back is no advance'
    Assert-Equal (Test-Stuck @((New-Offer 'Draft' 'Tactical'), (New-Offer 'Tactical' 'Tactical'), (New-Offer 'Tactical' 'Tactical'), (New-Offer 'Tactical' 'Tactical'))) $true 'walk: an advance followed by three standstills holds'
    Assert-Equal (Test-Stuck @((New-Offer 'Draft' 'Draft'), (New-Offer 'Draft' 'Draft'), (New-Offer 'Draft' 'Approved'))) $false 'walk: an advance of the newest offer frees the ticket'
    Assert-Equal (Test-Stuck @((New-Offer 'Draft' 'Draft' 'limit-hit'), (New-Offer 'Draft' 'Draft' 'launch-failed'), (New-Offer 'Draft' 'Draft' 'halted'), (New-Offer 'Draft' 'Draft'), (New-Offer 'Draft' 'Draft'))) $false 'walk: a limit, a failed launch and a halt are no offers'
    Assert-Equal (Test-Stuck @((New-Offer 'Draft' '' 'orphaned'), (New-Offer '' '' 'orphaned'), (New-Offer 'Draft' 'Draft'), (New-Offer 'Draft' 'Draft'))) $true 'walk: a recovered row counts by its starting status'

    # ---- 5. the rank ----
    $spec = Join-Path $repo 'PLAN/S0001_task.md'
    [IO.File]::WriteAllText($spec, "# S0001`n", $utf8)
    [IO.File]::SetLastWriteTime($spec, [datetime]::Now.AddHours(-10))
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN/spec-catalog.jsonl'), '{"id":"S0001","status":"Draft","file":"PLAN/S0001_task.md","updated":"2026-11-11 10:00"}' + "`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN/spec-catalog-archive.jsonl'), '', $utf8)
    $reg = [ordered]@{ maxWorkers = 1; fill = 'depth'; repos = @(@{ key = 'demo'; path = $repo; enabled = $true }) }
    function Write-Offers([datetime] $From, [int] $Count) {
        $lines = @(1..$Count | ForEach-Object { @{ repo = 'demo'; id = 'S0001'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ok'; finishedAt = $From.AddMinutes($_).ToString($clockFormat) } | ConvertTo-Json -Compress })
        [IO.File]::WriteAllText($runsFile, (($lines -join "`n") + "`n"), $utf8)
    }
    function Get-PqKnownKeys($Registry) { return [string[]]@('demo') }
    function Read-PqQueueFile { param($Path, $KnownRepos, $TicketLookup) return @{ rows = @(); held = @(); bad = @() } }
    function Get-PqQueuePath($Registry) { return (Join-Path $portfolio 'PORTFOLIO_QUEUE.md') }
    function Get-PqOccupiedRepos { param($Registry, [switch]$ReadOnly) return [string[]]@() }
    function Get-PqStoppedRepos($Registry) { return [string[]]@() }
    function Get-PqIntakeCapped($Registry) { return [string[]]@() }
    function Get-PqPickerHead {
        param($RepoPath, $HarnessRoot, $Cache, $Exclude, $ForceId)
        $id = if ($ForceId) { $ForceId } elseif (@($Exclude) -ccontains 'S0001') { 'S0002' } else { 'S0001' }
        return @{ ok = $true; head = @{ id = $id; status = 'Draft'; name = $id; priority = 50 }; payload = $null }
    }
    Write-Offers ([datetime]::Now.AddHours(-3)) 2
    Assert-Equal (Get-PqNextRank -Registry $reg -Slots 1 -StopAfter 1).candidates[0].id 'S0001' 'rank: the third offer is made'
    Write-Offers ([datetime]::Now.AddHours(-3)) 3
    $rank = Get-PqNextRank -Registry $reg -Slots 1 -StopAfter 1
    Assert-Equal "$($rank.candidates[0].id)/$(@($rank.thrashHeld)[0].key)/$(@($rank.thrashHeld)[0].passes)" 'S0002/demo:S0001/3' 'rank: the fourth offer is held and named'
    Assert-Equal (Get-PqNextRank -Registry $reg -Slots 1 -StopAfter 1 -NamedTicket 'demo:S0001').candidates[0].id 'S0001' 'rank: a named start passes the bound'
    [IO.File]::SetLastWriteTime($spec, [datetime]::Now.AddHours(-1))
    Assert-Equal (Get-PqNextRank -Registry $reg -Slots 1 -StopAfter 1).candidates[0].id 'S0001' 'rank: an edit of the spec lifts the hold'
    [IO.File]::SetLastWriteTime($spec, [datetime]::Now.AddHours(-40))
    Write-Offers ([datetime]::Now.AddHours(-26)) 3
    Assert-Equal @(Get-PqThrashHeld $reg).Count 0 'rank: offers older than 24 hours expire'
    Assert-Equal (Get-PqWaitReasons -Rank @{ skipped = @(); autoSkipReasons = $null } -Thrash 2)['thrash'] 2 'rank: a waiting worker counts the held tickets'

    # ---- 6. an unchanged blocker result ----
    $xd = [ordered]@{ blocked = 'demo:S0005'; blocker = 'other:S0001'; state = 'open'; blockerStatus = 'Draft'; root = 'other:S0002'; rootStatus = 'Draft'; lift = 'offered' }
    $sig = Get-PqXrepoSignature $xd
    Assert-Equal "$(Request-PqSay 'xrepo-said' 'demo:S0005' $sig)/$(Request-PqSay 'xrepo-said' 'demo:S0005' $sig)" 'True/False' 'xrepo: the same result is said once'
    Assert-Equal (Request-PqSay 'xrepo-said' 'demo:S0005' (Get-PqXrepoSignature $xd -Head) -Prefix) $false 'xrepo: a look without the chain adds nothing'
    $xd.blockerStatus = 'Approved'
    Assert-Equal (Request-PqSay 'xrepo-said' 'demo:S0005' (Get-PqXrepoSignature $xd)) $true 'xrepo: a changed blocker is news'
    $sayLog = Open-PqLog -Writer 'w6' -Run 'R-say'
    $first = Write-PqUnblocked -Log $sayLog -Run 'R-say' -Repo 'demo' -Id 'S0005' -Worker 6
    $second = Write-PqUnblocked -Log $sayLog -Run 'R-say' -Repo 'demo' -Id 'S0005' -Worker 6
    Close-PqLog -Log $sayLog
    $said = @((Read-PqWindowEvents -Root $portfolio).events | Where-Object { $_.wr -ceq 'w6' })
    Assert-Equal "$first/$second/$(($said | ForEach-Object { $_.ev }) -join ',')/$($said[-1].d.blocker)" 'True/False/xrepo.resolve,ticket.unblocked/other:S0001' 'xrepo: the release is written once'

    # ---- 7. the archive ----
    $logDir = Join-Path $portfolio 'log'
    $oldDay = [DateTime]::UtcNow.AddDays(-20)
    $edgeDay = [DateTime]::UtcNow.AddDays(-14).ToString('yyyy-MM-dd')
    $mk = { param($Seq, $Writer, $Id) @{ v = 1; ts = $oldDay.ToString('yyyy-MM-dd') + 'T10:00:00.000Z'; seq = $Seq; wr = $Writer; run = 'r'; ev = 'ticket.created'; repo = 'demo'; id = $Id; pass = $null; worker = $null; agent = $null; model = $null; cx = $null; d = @{} } | ConvertTo-Json -Compress }
    $oldA = Join-Path $logDir "events-$($oldDay.ToString('yyyy-MM-dd')).w1.jsonl"
    $oldB = Join-Path $logDir "events-$($oldDay.ToString('yyyy-MM-dd')).w3.jsonl"
    $edge = Join-Path $logDir "events-$edgeDay.w1.jsonl"
    [IO.File]::WriteAllText($oldA, (& $mk 1 'w1' 'S0007') + "`n", $utf8)
    [IO.File]::WriteAllText($oldB, (& $mk 1 'w3' 'S0007') + "`n", $utf8)
    [IO.File]::WriteAllText($edge, '', $utf8)
    $writer = [IO.FileStream]::new($oldB, 'Open', 'Write', 'Read')
    try { $moved = Invoke-PqLogArchive -Root $portfolio }
    finally { $writer.Dispose() }
    Assert-Equal "$($moved.days)/$($moved.files)/$([IO.File]::Exists($oldA))/$([IO.File]::Exists($oldB))/$([IO.File]::Exists($edge))" '1/1/False/True/True' 'archive: an old closed file is zipped; a held one and day 14 stay'
    Assert-Equal @(Get-PqTrace -Root $portfolio -Repo 'demo' -Id 'S0007').Count 2 'archive: a trace reads the zipped and the plain file'
    [IO.File]::AppendAllText($oldB, ((& $mk 2 'w3' 'S0008').Replace('ticket.created', 'ticket.\u0063reated')) + "`n", $utf8)
    $filtered = @(Read-PqDayFiles -Root $portfolio -Date $oldDay.ToString('yyyy-MM-dd') -EventName 'ticket.created' |
        ForEach-Object { $_.day.events })
    $otherEvent = @(Read-PqDayFiles -Root $portfolio -Date $oldDay.ToString('yyyy-MM-dd') -EventName 'build.delivered' |
        ForEach-Object { $_.day.events })
    Assert-Equal "$(($filtered | ForEach-Object id) -join ',')/$($otherEvent.Count)" 'S0007,S0007,S0008/0' 'archive: a filtered read keeps events from plain and zipped files including escaped names'
    $moved = Invoke-PqLogArchive -Root $portfolio
    $day = Merge-PqDay -Root $portfolio -Date $oldDay.ToString('yyyy-MM-dd')
    Assert-Equal "$($moved.files)/$([IO.File]::Exists($oldB))/$($day.events.Count)/$($day.bad)/$($day.files.Count)" '1/False/3/0/2' 'archive: the next run adds to the day archive'
    Assert-Equal (Invoke-PqLogArchive -Root $portfolio).files 0 'archive: nothing left to move'

    # ---- 8. findings and paths ----
    $runs = @([pscustomobject]@{ repo = 'demo'; id = 'S0001'; pass = 'R.1'; outcome = 'claim-lost' })
    $events = @([pscustomobject]@{ ev = 'tripwire.trip'; seq = 1; wr = 'w1'; d = @{} }, [pscustomobject]@{ ev = 'pass.stall'; seq = 2; wr = 'w1'; d = @{} })
    $found = @(Get-PqFindings -Runs $runs -Events $events -Gaps @())
    Assert-Equal "$(($found | ForEach-Object { $_.fid }) -join ',')|$($found[0].evidence -join ',')" 'PQ-RACE01|run demo:S0001 R.1' 'findings: the race points at its rows; no finding over reserved events'
    $gone = @('live', 'livePass' | Where-Object { $kind = $_; try { $null = Get-PqPath -Kind $kind; $false } catch { $true } })
    Assert-Equal ($gone -join ',') 'live,livePass' 'paths: the live pass log has no path'
    # ---- 9. persistent quarantine, robot self-writes, adaptive 7-day window, explicit release (TASK-FLOW 0.59) ----
    # Reset state for clean section 9 assertions.
    $qFile = Join-Path $portfolio 'run/quarantine.json'
    if ([IO.File]::Exists($qFile)) { [IO.File]::Delete($qFile) }
    $null = Clear-PqSaid 'thrash-said' 'demo:S0001'
    $null = Clear-PqSaid 'thrash-said' 'demo:S0006'
    $null = Clear-PqSaid 'thrash-said' 'demo:S0007'
    $null = Clear-PqSaid 'thrash-said' 'demo:S0008'

    $spec1Text = "# S0001`n`n**Status:** Draft`n`nOwner body line.`n"
    [IO.File]::WriteAllText($spec, $spec1Text, $utf8)
    $spec1Hash = Get-PqSpecOwnerHash -SpecPath $spec
    $nowQ = [datetime]::Now

    # 9.1: 2nd non-overlapping thrash episode within 7 days triggers persistent quarantine (no auto-expiry even after 10 days).
    $epRows = @(
        @{ repo = 'demo'; id = 'S0001'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ok'; minutes = 5; specHash = $spec1Hash; finishedAt = $nowQ.AddDays(-5).ToString($clockFormat) }
        @{ repo = 'demo'; id = 'S0001'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ok'; minutes = 5; specHash = $spec1Hash; finishedAt = $nowQ.AddDays(-5).AddMinutes(10).ToString($clockFormat) }
        @{ repo = 'demo'; id = 'S0001'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ok'; minutes = 5; specHash = $spec1Hash; finishedAt = $nowQ.AddDays(-5).AddMinutes(20).ToString($clockFormat) }
        @{ repo = 'demo'; id = 'S0001'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ok'; minutes = 5; specHash = $spec1Hash; finishedAt = $nowQ.AddDays(-2).ToString($clockFormat) }
        @{ repo = 'demo'; id = 'S0001'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ok'; minutes = 5; specHash = $spec1Hash; finishedAt = $nowQ.AddDays(-2).AddMinutes(10).ToString($clockFormat) }
        @{ repo = 'demo'; id = 'S0001'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ok'; minutes = 5; specHash = $spec1Hash; finishedAt = $nowQ.AddDays(-2).AddMinutes(20).ToString($clockFormat) }
    )
    [IO.File]::SetLastWriteTime($spec, $nowQ.AddDays(-6))
    [IO.File]::WriteAllText($runsFile, ((@($epRows | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n"), $utf8)
    $qh1 = @(Get-PqThrashHeld -Registry $reg -Now $nowQ -Root $portfolio | Where-Object { $_.key -ceq 'demo:S0001' })
    Assert-Equal "$($qh1.Count)/$($qh1[0].quarantined)/$($qh1[0].reason)/$($qh1[0].thrashCount)" '1/True/repeat-thrash/2' 'quarantine: 2nd thrash in 7 days enters persistent quarantine'
    $qh1Later = @(Get-PqThrashHeld -Registry $reg -Now ($nowQ.AddDays(10)) -Root $portfolio | Where-Object { $_.key -ceq 'demo:S0001' })
    Assert-Equal "$($qh1Later.Count)/$($qh1Later[0].quarantined)" '1/True' 'quarantine: persisted quarantine does not auto-expire after 10 days'

    # 9.2: Robot self-write (mtime bump with only robot-managed header lines changed) does NOT lift quarantine; real owner edit DOES lift.
    [IO.File]::WriteAllText($spec, "# S0001`n`n**Status:** Draft`n**Status note:** note by robot`n**Updated:** 2026-12-07 02:00`n**Complexity:** 5 - rated by m (low): x`n- Blocks: CANONR-0360 | was: Draft | since: 2026-12-07`n`nOwner body line.`n", $utf8)
    [IO.File]::SetLastWriteTime($spec, $nowQ.AddHours(2))
    $qhRobot = @(Get-PqThrashHeld -Registry $reg -Now ($nowQ.AddHours(3)) -Root $portfolio | Where-Object { $_.key -ceq 'demo:S0001' })
    Assert-Equal "$($qhRobot.Count)/$($qhRobot[0].quarantined)" '1/True' 'quarantine: robot-only header edit with newer mtime must not lift quarantine'

    [IO.File]::WriteAllText($spec, "# S0001`n`n**Status:** Draft`n`nOwner body line edited.`n", $utf8)
    [IO.File]::SetLastWriteTime($spec, $nowQ.AddHours(4))
    $qhOwner = @(Get-PqThrashHeld -Registry $reg -Now ($nowQ.AddHours(5)) -Root $portfolio | Where-Object { $_.key -ceq 'demo:S0001' })
    Assert-Equal $qhOwner.Count 0 'quarantine: substantive owner edit lifts quarantine and sets release cutoff'

    # 9.3: 3 consecutive unmoved no-progress passes (including legacy spelling and neutral limit-hit in between) quarantine; moved pass resets streak.
    $spec6 = Join-Path $repo 'PLAN/S0006_task.md'
    [IO.File]::WriteAllText($spec6, "# S0006`n`n**Status:** Draft`n", $utf8)
    [IO.File]::SetLastWriteTime($spec6, $nowQ.AddDays(-6))
    $catLines = [Collections.Generic.List[string]]::new([string[]][IO.File]::ReadAllLines((Join-Path $repo 'PLAN/spec-catalog.jsonl')))
    $catLines.Add('{"id":"S0006","status":"Draft","file":"PLAN/S0006_task.md","updated":"2026-11-11 10:00"}')
    $catLines.Add('{"id":"S0007","status":"Draft","file":"PLAN/S0007_task.md","updated":"2026-11-11 10:00"}')
    $spec7 = Join-Path $repo 'PLAN/S0007_task.md'
    [IO.File]::WriteAllText($spec7, "# S0007`n`n**Status:** Draft`n", $utf8)
    [IO.File]::SetLastWriteTime($spec7, $nowQ.AddDays(-6))
    [IO.File]::WriteAllLines((Join-Path $repo 'PLAN/spec-catalog.jsonl'), $catLines, $utf8)

    $npRows = @(
        @{ repo = 'demo'; id = 'S0006'; statusBefore = 'Draft'; statusAfter = 'Approved'; outcome = 'ok'; minutes = 5; finishedAt = $nowQ.AddDays(-3).ToString($clockFormat) }
        @{ repo = 'demo'; id = 'S0006'; statusBefore = 'Approved'; statusAfter = 'Approved'; outcome = 'no-progress'; minutes = 3; finishedAt = $nowQ.AddDays(-2).ToString($clockFormat) }
        @{ repo = 'demo'; id = 'S0006'; statusBefore = 'Approved'; statusAfter = 'Approved'; outcome = 'limit-hit'; minutes = 2; finishedAt = $nowQ.AddDays(-2).AddMinutes(5).ToString($clockFormat) }
        @{ repo = 'demo'; id = 'S0006'; statusBefore = 'Approved'; statusAfter = 'Approved'; outcome = 'no-progress-or-claim-lost'; minutes = 3; finishedAt = $nowQ.AddDays(-1).ToString($clockFormat) }
        @{ repo = 'demo'; id = 'S0006'; statusBefore = 'Approved'; statusAfter = 'Approved'; outcome = 'no-progress'; minutes = 3; finishedAt = $nowQ.AddHours(-2).ToString($clockFormat) }
    )
    [IO.File]::WriteAllText($runsFile, ((@($npRows | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n"), $utf8)
    $qhNp = @(Get-PqThrashHeld -Registry $reg -Now $nowQ -Root $portfolio | Where-Object { $_.key -ceq 'demo:S0006' })
    Assert-Equal "$($qhNp.Count)/$($qhNp[0].quarantined)/$($qhNp[0].reason)/$($qhNp[0].noProgressStreak)" '1/True/consecutive-no-progress/3' 'quarantine: 3 consecutive unmoved no-progress passes quarantine'

    # 9.4: Cumulative unmoved minutes: 90 min does not quarantine, 91 min does; explicit Clear-PqQuarantine lifts and cuts off prior rows.
    $min90Rows = @(
        @{ repo = 'demo'; id = 'S0007'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ceiling-hit'; minutes = 45; finishedAt = $nowQ.AddDays(-3).ToString($clockFormat) }
        @{ repo = 'demo'; id = 'S0007'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ceiling-hit'; minutes = 45; finishedAt = $nowQ.AddDays(-2).ToString($clockFormat) }
    )
    [IO.File]::WriteAllText($runsFile, ((@($min90Rows | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n"), $utf8)
    $qh90 = @(Get-PqThrashHeld -Registry $reg -Now $nowQ -Root $portfolio | Where-Object { $_.key -ceq 'demo:S0007' })
    Assert-Equal $qh90.Count 0 'quarantine: exactly 90 cumulative unmoved minutes does not quarantine'

    $min91Rows = $min90Rows + @(@{ repo = 'demo'; id = 'S0007'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ok'; minutes = 1; finishedAt = $nowQ.AddHours(-1).ToString($clockFormat) })
    [IO.File]::WriteAllText($runsFile, ((@($min91Rows | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n"), $utf8)
    $qh91 = @(Get-PqThrashHeld -Registry $reg -Now $nowQ -Root $portfolio | Where-Object { $_.key -ceq 'demo:S0007' })
    Assert-Equal "$($qh91.Count)/$($qh91[0].quarantined)/$($qh91[0].reason)/$($qh91[0].unmovedMinutes)" '1/True/unmoved-minutes/91' 'quarantine: >90 cumulative unmoved minutes enters quarantine'

    $rel7 = Clear-PqQuarantine -Key 'demo:S0007' -Root $portfolio -Now $nowQ -Registry $reg
    $qhAfterRel = @(Get-PqThrashHeld -Registry $reg -Now ($nowQ.AddMinutes(1)) -Root $portfolio | Where-Object { $_.key -ceq 'demo:S0007' })
    Assert-Equal "$($rel7.changed)/$($rel7.wasQuarantined)/$($qhAfterRel.Count)" 'True/True/0' 'quarantine: explicit release lifts and cuts off prior 7d rows'

    # 9.4b: Legacy rows without specHash keep mtime-only lift semantics when preventing quarantine entry.
    if ([IO.File]::Exists($qFile)) { [IO.File]::Delete($qFile) }
    [IO.File]::SetLastWriteTime($spec7, $nowQ.AddMinutes(10))
    $qhLegacyMtime = @(Get-PqThrashHeld -Registry $reg -Now ($nowQ.AddMinutes(11)) -Root $portfolio | Where-Object { $_.key -ceq 'demo:S0007' })
    Assert-Equal $qhLegacyMtime.Count 0 'quarantine: legacy rows without specHash lift on newer spec mtime'

    # 9.5: Adaptive window reading: Read-PqRecentRuns expands beyond PqOfferTailBytes to cover every row in the 7-day window.
    $savedTail = $script:PqOfferTailBytes
    try {
        $script:PqOfferTailBytes = 2048
        $bigLines = [Collections.Generic.List[string]]::new()
        $bigLines.Add((@{ repo = 'demo'; id = 'S0099'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ok'; minutes = 1; finishedAt = $nowQ.AddDays(-9).ToString($clockFormat); pad = ('z' * 200) } | ConvertTo-Json -Compress))
        $bigLines.Add((@{ repo = 'demo'; id = 'S0008'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ok'; minutes = 1; finishedAt = $nowQ.AddDays(-6).ToString($clockFormat); pad = ('a' * 200) } | ConvertTo-Json -Compress))
        for ($bi = 1; $bi -le 45; $bi++) {
            $bigLines.Add((@{ repo = 'demo'; id = 'S0088'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'ok'; minutes = 1; finishedAt = $nowQ.AddHours(-1).AddSeconds($bi).ToString($clockFormat); pad = ('b' * 200) } | ConvertTo-Json -Compress))
        }
        [IO.File]::WriteAllText($runsFile, (($bigLines -join "`n") + "`n"), $utf8)
        $read7d = @(Read-PqRecentRuns -Path $runsFile -Since ($nowQ.AddDays(-7)) -Until $nowQ)
        $hasEarly = @($read7d | Where-Object { $_.id -ceq 'S0008' }).Count
        $hasTooOld = @($read7d | Where-Object { $_.id -ceq 'S0099' }).Count
        Assert-Equal "$hasEarly/$hasTooOld/$($read7d.Count)" '1/0/46' 'window: Read-PqRecentRuns expands past tail cap to read every 7-day row'
    }
    finally {
        $script:PqOfferTailBytes = $savedTail
    }

    # ---- 10. a named pass reaches its outcome (CANONR-0533) ----
    # The named-pass block of the loop took .LocalDateTime from a plain [DateTime] ($passBegan = [DateTime]::Now). The property
    # exists on [DateTimeOffset] only, so under strict mode the turn threw before Read-PqPassOutcome and the ticket was dropped.
    # The loop is not run here: its syntax tree is read, and the call the loop makes is made with a plain [DateTime].
    $loopAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $pqLib 'loop.ps1'), [ref]$tokens, [ref]$errors)
    Assert-Equal @($errors).Count 0 'named pass: loop.ps1 parses'
    $plainDate = '^(\[(?:System\.)?DateTime\]::(?:Now|Today|UtcNow)\b|Get-Date\b)'
    $misuse = [Collections.Generic.List[string]]::new()
    foreach ($m in $loopAst.FindAll({ param($n) $n -is [Management.Automation.Language.MemberExpressionAst] -and $n.Member -is [Management.Automation.Language.StringConstantExpressionAst] -and $n.Member.Value -ceq 'LocalDateTime' -and $n.Expression -is [Management.Automation.Language.VariableExpressionAst] }, $true)) {
        $scope = $m.Parent
        while ($null -ne $scope -and $scope -isnot [Management.Automation.Language.FunctionDefinitionAst]) { $scope = $scope.Parent }
        if ($null -eq $scope) { $scope = $loopAst }
        $name = $m.Expression.VariablePath.UserPath
        $plain = @($scope.FindAll({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left -is [Management.Automation.Language.VariableExpressionAst] -and $n.Left.VariablePath.UserPath -ceq $name -and $n.Right.Extent.Text -match $plainDate }, $true))
        if ($plain.Count -gt 0) { $misuse.Add("`$$name.LocalDateTime at line $($m.Extent.StartLineNumber)") }
    }
    Assert-Equal ($misuse -join '; ') '' 'named pass: loop.ps1 takes no LocalDateTime from a variable holding a plain [DateTime]'
    $passBegan = [DateTime]::Now
    $namedClear = Clear-PqQuarantine -Key 'demo:S0033' -Root $portfolio -Now $passBegan -Force
    Assert-Equal ($null -ne $namedClear) $true 'named pass: Clear-PqQuarantine takes the pass start as the plain [DateTime] the loop holds'

    # ---- 11. a progressed pass reads as moved (CANONR-0571, TASK-FLOW 0.71 section 47 item E) ----
    # The ticket stays Draft; only the repository journal says whether plan steps were ticked.
    function Get-PqTicketRecord { param($RepoPath, $Id, $HarnessRoot) return [pscustomobject]@{ id = $Id; status = 'Draft' } }
    function Read-Pass([string] $Instance, [object[]] $Launches, [string] $Before = 'Draft', [int] $ChildExit = 0) {
        $journal = Join-Path $repo "temp/spec-queue/runs-$Instance.jsonl"
        [IO.File]::WriteAllText($journal, ((@($Launches | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n"), $utf8)
        return Read-PqPassOutcome -RepoPath $repo -Instance $Instance -TicketId 'S0041' -StatusBefore $Before -ChildExitCode $ChildExit
    }
    function Get-Reading($Pass) { return "$($Pass.outcome)/$($Pass.moved)/$($Pass.progressed)" }
    $ticked = @{ id = 'S0041'; outcome = 'ok'; exitCode = 0; progressed = $true }
    $handoff = @{ id = 'S0041'; outcome = 'context-handoff'; exitCode = 0; progressed = $true }
    $idle = @{ id = 'S0041'; outcome = 'no-progress'; exitCode = 0 }
    $broke = @{ id = 'S0041'; outcome = 'child-failed'; exitCode = 1 }
    Assert-Equal (Get-Reading (Read-Pass 'p1' @($ticked))) 'ok/False/True' 'progressed: a ticked pass is ok, not moved, progressed'
    Assert-Equal (Get-Reading (Read-Pass 'p2' @($handoff, $idle))) 'ok/False/True' 'progressed: an earlier launch of a chain ticked'
    Assert-Equal (Get-Reading (Read-Pass 'p3' @($handoff, $broke))) 'child-failed/False/False' 'progressed: a chain that ends failed did not progress'
    Assert-Equal (Get-Reading (Read-Pass 'p4' @($ticked) 'Approved')) 'ok/True/False' 'progressed: a status move is moved only'
    Assert-Equal (Get-Reading (Read-Pass 'p5' @($idle))) 'no-progress/False/False' 'progressed: a row without the key is judged as before'
    Assert-Equal (Get-Reading (Read-Pass 'p6' @($ticked) 'Draft' 1)) 'child-failed/False/False' 'progressed: a failed runner did not progress'

    $graded = [pscustomobject]@{ numeric = $true; pinned = $false; score = 40 }
    $ok = (Read-Pass 'p7' @($ticked)).outcome
    Assert-Equal "$(Get-PqEscalatedScore -Info $graded -Outcome $ok -StatusAfter 'Draft' -By 20 -Moved $true)/$(Get-PqEscalatedScore -Info $graded -Outcome 'no-progress' -StatusAfter 'Draft' -By 20)" '-1/60' 'progressed: no escalation after a progressed pass; an unmoved one still raises'

    function New-Ticked([double] $HoursAgo, [bool] $Progressed, [double] $Minutes = 5, [string] $Outcome = 'ok') {
        $row = [ordered]@{ repo = 'demo'; id = 'S0041'; statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = $Outcome; minutes = $Minutes; finishedAt = [datetime]::Now.AddHours(-$HoursAgo).ToString($clockFormat) }
        if ($Progressed) { $row.progressed = $true }
        return [pscustomobject]$row
    }
    Assert-Equal (Test-Stuck @((New-Ticked 3 $false), (New-Ticked 2 $false), (New-Ticked 1 $true))) $false 'progressed walk: a progressed newest offer frees the ticket'
    Assert-Equal (Test-Stuck @((New-Ticked 4 $false), (New-Ticked 3 $false), (New-Ticked 2 $true), (New-Ticked 1 $false))) $false 'progressed walk: a run that holds progress is an advance'
    Assert-Equal (Test-Stuck @((New-Ticked 4 $true), (New-Ticked 3 $false), (New-Ticked 2 $false), (New-Ticked 1 $false))) $true 'progressed walk: three standstills after progress still hold'
    Assert-Equal (Test-Stuck @((New-Ticked 3 $true), (New-Ticked 2 $true), (New-Ticked 1 $true))) $false 'progressed walk: three progressed offers never hold'

    function Get-Eval($Rows) { $e = Get-PqQuarantineEval -Rows $Rows; return "$($e.quarantined)/$($e.reason)/$($e.unmovedMinutes)" }
    $twoEpisodes = @(
        (New-Ticked 120 $true), (New-Ticked 119 $true), (New-Ticked 118 $true)
        (New-Ticked 48 $true), (New-Ticked 47 $true), (New-Ticked 46 $true)
    )
    Assert-Equal (Get-Eval $twoEpisodes) 'False//0' 'progressed quarantine: two days of progressed passes are no thrash'
    Assert-Equal (Get-Eval @((New-Ticked 3 $true 60), (New-Ticked 1 $true 60))) 'False//0' 'progressed quarantine: progressed minutes are not unmoved minutes'
    Assert-Equal (Get-Eval @((New-Ticked 3 $false 60), (New-Ticked 1 $false 60))) 'True/unmoved-minutes/120' 'progressed quarantine: the same minutes without progress hold'
    Assert-Equal (Get-Eval @((New-Ticked 5 $false 50 'ceiling-hit'), (New-Ticked 3 $false 50 'ceiling-hit'), (New-Ticked 1 $true 5))) 'False//100' 'progressed quarantine: a progressed newest offer is a fresh advance'
    Assert-Equal (Get-Eval @((New-Ticked 3 $false 1 'no-progress'), (New-Ticked 2 $false 1 'no-progress'), (New-Ticked 1 $true 1))) 'False//2' 'progressed quarantine: progress ends the no-progress streak'

    # The loop is not run here: the places that ask whether a pass advanced are read as text.
    $loopText = [IO.File]::ReadAllText((Join-Path $pqLib 'loop.ps1'))
    foreach ($site in @('$runRow.progressed = $true', '-Moved $advanced', '(-not $advanced -or', 'Test-PqDrainCarry $sNow $advanced')) {
        Assert-Equal $loopText.Contains($site) $true "progressed loop: $site"
    }

    # The counted steps themselves, in both plan layouts (CANONR-1525): the runner's own function, read through the parser.
    $runnerAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $harness 'batch/run-spec-queue.ps1'), [ref]$null, [ref]$null)
    $countAst = $runnerAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Get-TicketStepMarkCount' }, $true)
    . ([scriptblock]::Create($countAst.Extent.Text))
    function Get-TicketRecord { param([string] $Id) return [pscustomobject]@{ id = $Id; file = "PLAN/$Id.md" } }
    function Get-Marks([string] $Id) { $n = Get-TicketStepMarkCount -Id $Id; if ($null -eq $n) { return 'none' }; return "$n" }
    $RepoRoot = $repo
    $compactPlan = "**Status:** In Progress`n`n## Tactical Plan`n`n- [x] **Step 1: one**`n- [X] **Step 1.2: two**`n- [~] **Step 3: begun**`n- [ ] **Step 4: open**`n- [x] a criterion, not a step`n"
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN/S0051.md'), $compactPlan, $utf8)
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN/S0052.md'), $compactPlan, $utf8)
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN/S0053.md'), "**Status:** In Progress`n", $utf8)
    foreach ($d in @('S0052/attachments', 'S0053')) { $null = [IO.Directory]::CreateDirectory((Join-Path $repo "PLAN/$d")) }
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN/S0052/report.md'), "a report, no plan`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN/S0053/PHASE_01__a.md'), "### Step 01.1 - a`n**Status:** ``[x]`` done`n### Step 01.2 - b`n**Status:** ``[ ]`` not done`n", $utf8)
    Assert-Equal (Get-Marks 'S0051') '2' 'counted steps: the bullets of a compact plan, no other checkbox'
    Assert-Equal (Get-Marks 'S0052') '2' 'counted steps: a compact plan beside a folder without a plan'
    Assert-Equal (Get-Marks 'S0053') '1' 'counted steps: the Status lines of a phase file'
    Assert-Equal (Get-Marks 'S0054') 'none' 'counted steps: no spec file, no count'
}
catch {
    $script:failed++
    Write-Host "FAIL unexpected: $($_.Exception.Message) at $($_.InvocationInfo.ScriptName):$($_.InvocationInfo.ScriptLineNumber)" -ForegroundColor Red
}
finally {
    Reset-PqClock
    $env:SZA_PORTFOLIO_ROOT = $priorRoot
    $env:SZA_PROJECT_ROOT = $priorProject
    if ([IO.Directory]::Exists($scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Host "pq-records: $($script:passed) passed, $($script:failed) failed"
if ($script:failed -gt 0) { exit 1 }
exit 0
