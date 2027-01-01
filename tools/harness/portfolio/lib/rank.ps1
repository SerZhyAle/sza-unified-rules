# The cross-repository rank (TASK-FLOW 0.12 rules 43, 44, 45 and 63; S0015 R59, R62, R66).
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing. State: none.
# Get-PqRank is pure: it reads nothing and writes nothing but what its head provider does, and returns the payloads
# of queue.row and rank.result for its caller to emit. Only heads are compared, never a merged list (rule 21).
#
#   Get-PqRank -Registry <obj> [-Queue <Read-PqQueueFile result>] -HeadProvider <sb param($Repo,$Exclude,$ForceId)>
#              [-Exclude <repo:id[]>] [-SkipRepos <key[]>] [-Slots <int>] [-Busy <hashtable key->int>]
#              [-Occupied <key[]>] [-Stopped <key[]>] [-Fill depth|breadth] [-StopAfter <int>] [-NamedTicket <key:id>]
#              [-OnlyRepo <key>] [-FirstHead] [-HeadFilter <sb>] [-HeadLift <sb>] [-AvailabilityFilter <sb>] [-Order rank|list]
#
#   -NamedTicket key:id (S0027, `pq start -Ticket`): only that repository is active and its single entry is exactly that
#   ticket, whatever its rank; the queue file's rows are ignored and so are its hold lines for that repository (the whole-
#   project hold row, and the hold row of that exact ticket) - the lines themselves stay in the file and keep holding every
#   other ticket. Everything else still applies: the registry's enabled and hold flags, a stop, occupancy, the exclusion
#   lists, and the picker's own gates. The result then also carries named = @{ repo; id; offered; why; detail; lease; heldBypassed }, and
#   rank.result carries 'named' and 'heldBypassed'; without the parameter neither key exists.
#   -OnlyRepo key (`pq start -Repo`): only that repository is ranked, in its own ticket order, every hold kept.
#
#   -StopAfter n > 0: the walk of step 3 ends once n distinct heads are found, so a caller that reads only the first
#   candidate (the dispatcher loop, status) does not pay one picker run per queue row it never looks at. The first n
#   candidates are exactly those of the full walk; the alternatives of the last one, and the counts the walk would
#   have added, cover only what was walked. 0 (the default) walks every entry.
#   -FirstHead: the walk of step 3 stops walking a repository once its first head is found (one candidate per project).
#
#   -HeadLift (TASK-FLOW 0.38 section 16, the amendment of rule 52): asked after every refusal of -HeadFilter, with
#   (repo, id, refusal) of the refused ticket. It returns $null (nothing to lift) or @{ repo; id; status; why } naming the
#   ROOT of that ticket's blocker chain; a non-empty `why` means the root is not worth asking the picker about (its status
#   is one no robot works). The walk then offers the root in the refused ticket's place, once per walk, as a ticket row of
#   the queue file: the root's repository must be active (not disabled, held, stopped, occupied or at its worker cap) and
#   its own picker is asked for exactly that id, so the idle hold, the owner gate, a lease and every other gate of a row
#   apply unchanged. The lifted entry carries rule and source 'blockerLift' and the key liftedFor = 'repo:id' of the ticket
#   it stands in for; the result's `lifts` lists, for every refused ticket that had a root, @{ blocked; blocker; root;
#   status; offered; why }. A named start (-NamedTicket) lifts nothing, and without -HeadLift nothing changes.
#
#   The provider returns what Get-PqPickerHead returns: @{ ok; head; payload; why } ($Repo is the registry record).
#
#   Order (rule 63): the active repositories by registry rank ascending, array position on a tie - the owner's order
#   of projects, which no package of the queue file outranks. Inside a repository, its rows of the queue file in
#   the reader's order (a head row asks for the repository's own head, a ticket row for exactly that ticket); a
#   repository the file does not mention offers its own head at its place. A row whose ticket is not offered is
#   recorded as an alternative 'notOffered:<why>' and the walk goes on.
#   -Order list, or the registry's queueOrder list (TASK-FLOW 0.68 section 44 items B and C): the rows of the file in the
#   reader's order across repositories are the walk - a head row of a repository that has ticket rows at the place of
#   its last ticket row, a repository the file does not name after every row in rank order - and the fill is breadth's
#   round by round, reported 'list'; an alternative in another repository is 'laterRow'. Every gate is the same.
#
#   Returns @{ candidates; plan; skipped; excluded; autoSkipReasons; fill; heads; ms; queueRows; queueBad; events;
#   headRefused; lifts; availabilityRefused; order; walk }:
#     candidates  distinct first picks in global order, @{ repo; id; rule; source; score; package; row; priority;
#                 status; title; alt }, alt the top three rejected picks @{ repo; id; why }
#     plan        @{ slot; repo; id; rule; source; score; priority; status; title } for -Slots under the fill policy
#     skipped     @{ repo; why } (disabled, hold, heldByQueue, stopped, occupied, exhausted, allLeased, noCandidate,
#                 pickerFailed); stopped counts under excluded.held
#     events      @{ ev; d } for every queue.row and the one rank.result
#     order       'list' or 'rank', the walk that ran
#     walk        every entry in walk order, @{ n; repo; kind; id; state; why; source; rule; package; row; slots; title;
#                 status; priority; [liftedFor] }, state planned (slots @{ slot; id }), offered, notOffered (why) or
#                 notWalked; then the queue rows of a repository that offers nothing (state skipped, why the skip's) and
#                 the rows under hold (state held)

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-SzaFunction Get-PqRepoWorkerLimit)) { . (Join-Path $PSScriptRoot 'registry.ps1') }
function Get-PqRankValue($Object, [string]$Name, $Default = $null) {
    if ($null -eq $Object) { return $Default }
    if ($Object -is [Collections.IDictionary]) { if ($Object.Contains($Name)) { return $Object[$Name] } else { return $Default } }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p -or $null -eq $p.Value) { return $Default }
    return $p.Value
}

function Get-PqSkipWord([string]$Why) {
    # The owner's word for one skipped[].why of Get-PqRank - console text only (S0103). held = the registry's
    # hold flag or a hold row of the queue file; frozen = the repository's own stop file (an owner stop or a release
    # freeze, rule 26); disabled = enabled is false in the registry. The why values and every event payload keep
    # their names: excluded.held of rank.result still counts all three, held of wait.enter the first two.
    switch -CaseSensitive ($Why) {
        'hold' { return 'held' }
        'heldByQueue' { return 'held' }
        'stopped' { return 'frozen' }
        default { return $Why }
    }
}

function Get-PqRankTitle($Head) {
    # What a ticket is called on screen and in dispatch.pick: the ledger's optional `title` (TASK-FLOW rule 3) when
    # the head carries a non-blank one, else its `name`. A ticket is always addressed by its id, never by this text.
    $t = ([string](Get-PqRankValue $Head 'title' '')).Trim()
    if ($t) { return $t }
    return [string](Get-PqRankValue $Head 'name' '')
}

function Get-PqRankTicketMeta($Snapshots, [string]$Repo, [string]$Id) {
    if ($null -eq $Snapshots -or -not $Repo -or -not $Id) { return $null }
    if (-not $Snapshots.ContainsKey($Repo)) { return $null }
    $snap = $Snapshots[$Repo]
    $tickets = Get-PqRankValue $snap 'tickets'
    if ($null -eq $tickets) { return $null }
    $key = $Id
    if (-not $tickets.Contains($key)) {
        $aliases = Get-PqRankValue $snap 'aliases'
        if ($aliases -is [Collections.IDictionary] -and ([Collections.IDictionary]$aliases).Contains($key)) {
            $key = [string]$aliases[$key]
        }
    }
    if (-not $tickets.Contains($key)) { return $null }
    return $tickets[$key]
}

function Get-PqRankIds($Items) {
    return @(foreach ($x in @($Items)) {
            if ($null -eq $x) { continue }
            if ($x -is [string]) { $x } else { [string](Get-PqRankValue $x 'id') }
        })
}

# '<key>:<id>' split on the first colon: @{ repo; id }, or $null when it is not that shape (no key, no id, a blank).
function ConvertTo-PqNamedTicket([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return $null }
    $i = $Text.IndexOf(':')
    if ($i -le 0 -or $i -ge $Text.Length - 1) { return $null }
    $key = $Text.Substring(0, $i)
    $id = $Text.Substring($i + 1)
    if ($key -match '\s' -or $id -match '\s') { return $null }
    return @{ repo = $key; id = $id }
}

# The checks of `pq start -Ticket / -Repo` that need no worker slot (S0027): @{ ok; name; message; named }. Pure.
function Test-PqStartTarget {
    param([Parameter(Mandatory)]$Registry, [string]$Ticket = '', [string]$Repo = '', [int]$MaxTickets = 0, [switch]$StrictRepo)
    $keys = @(@($Registry.repos) | ForEach-Object { [string](Get-PqRankValue $_ 'key') })
    $bad = { param($n, $m) @{ ok = $false; name = $n; message = $m; named = $null } }
    if ($Ticket -and $Repo) { return (& $bad 'ArgumentConflict' '-Ticket and -Repo cannot be used together') }
    if ($StrictRepo -and $Ticket) { return (& $bad 'ArgumentConflict' '-StrictRepo cannot be used with -Ticket') }
    if ($StrictRepo -and -not $Repo) { return (& $bad 'ArgumentInvalid' '-StrictRepo requires -Repo <key>') }
    if ($Ticket) {
        $named = ConvertTo-PqNamedTicket $Ticket
        if ($null -eq $named) { return (& $bad 'ArgumentInvalid' "-Ticket '$Ticket' is not <key>:<id>") }
        if ($keys -cnotcontains $named.repo) { return (& $bad 'UnknownRepoKey' "no repository '$($named.repo)' in the registry") }
        if ($MaxTickets -gt 1) { return (& $bad 'ArgumentInvalid' "-MaxTickets $MaxTickets with -Ticket: a named start is one pass (use 0 or 1)") }
        return @{ ok = $true; name = $null; message = $null; named = $named }
    }
    if ($Repo -and $keys -cnotcontains $Repo) { return (& $bad 'UnknownRepoKey' "no repository '$Repo' in the registry") }
    return @{ ok = $true; name = $null; message = $null; named = $null }
}

# One line for `pq: ticket <key>:<id> not run - <reason>`: what the loop itself held back (-Marks: xblocked, transient,
# occupied - the loop's hashtables - and exclude, its list) first, then the named result of the rank.
function Get-PqNamedNotRunReason {
    param($Rank, [Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][string]$Id, [hashtable]$Marks = @{})
    $tk = "$Key`:$Id"
    $xb = Get-PqRankValue $Marks 'xblocked'
    if ($null -ne $xb -and $xb.ContainsKey($tk)) { return "it waits on a blocker in another project ($($xb[$tk].blocker))" }
    $tr = Get-PqRankValue $Marks 'transient'
    if ($null -ne $tr -and $tr.ContainsKey($tk)) {
        if ([string]$tr[$tk].why -ceq 'noAgent') { return 'no provider of the order may take it now' }
        if ([string]$tr[$tk].why -ceq 'domainConflict') { return 'another worker holds the code it would change' }
        if ([string]$tr[$tk].why -ceq 'deviceWait') { return 'no emulator slot is free' }
        return 'it waits for a machine resource (build, emulator) that another pass holds'
    }
    $oc = Get-PqRankValue $Marks 'occupied'
    if ($null -ne $oc -and $oc.ContainsKey($Key)) {
        if ([string]$oc[$Key].why -ceq 'workerCap') { return "the project's worker cap is reached" }
        return 'the project is occupied by a live owner session (the robot yields)'
    }
    if (@(Get-PqRankValue $Marks 'exclude' @()) -ccontains $tk) { return 'the ticket was excluded earlier in this run' }
    $n = Get-PqRankValue $Rank 'named'
    $why = [string](Get-PqRankValue $n 'why' '')
    $detail = ([string](Get-PqRankValue $n 'detail' '')).Trim()
    $lease = Get-PqRankValue $n 'lease' $null
    $countItems = {
        param([string]$Text)
        if ([string]::IsNullOrWhiteSpace($Text)) { return 0 }
        $c = 1; $depth = 0
        foreach ($ch in $Text.ToCharArray()) {
            if ($ch -eq '(') { $depth++ }
            elseif ($ch -eq ')' -and $depth -gt 0) { $depth-- }
            elseif ($ch -eq ',' -and $depth -eq 0) { $c++ }
        }
        return $c
    }
    switch ($why) {
        'unknownRepo' { return 'no such project in the registry' }
        'disabled' { return 'the project is disabled in the registry (enabled is false)' }
        'hold' { return "the project is on hold in the registry (pq release $Key)" }
        'heldByQueue' { return 'the project is under a hold line of the queue file' }
        'stopped' { return 'the project is stopped (its shared stop file exists)' }
        'occupied' { return 'the project is occupied (another worker holds it, or a live owner session)' }
        'skipped' { return 'the project was skipped by the caller' }
        'excluded' { return 'the ticket is excluded in this run (dropped, stopped or waiting on a resource)' }
        'leased' {
            if ($null -ne $lease) {
                $sessionId = ([string](Get-PqRankValue $lease 'sessionId' '')).Trim()
                $hostName = ([string](Get-PqRankValue $lease 'host' '')).Trim()
                $leaseReason = ([string](Get-PqRankValue $lease 'reason' '')).Trim()
                $rawSeen = Get-PqRankValue $lease 'last_seen_minutes' $null
                if ($null -eq $rawSeen) { $rawSeen = Get-PqRankValue $lease 'lastSeenMinutes' $null }
                $minsText = $null
                if ($null -ne $rawSeen -and "$rawSeen" -ne '') {
                    $parsedSeen = 0.0
                    if ([double]::TryParse([string]$rawSeen, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsedSeen)) {
                        $rounded = [Math]::Max(0, [int][Math]::Round($parsedSeen, 0, [MidpointRounding]::AwayFromZero))
                        $minsText = "last seen $rounded min ago"
                    }
                }
                $holder = if ($sessionId -and $hostName) { "$sessionId on $hostName" }
                elseif ($sessionId) { $sessionId }
                elseif ($hostName) { $hostName }
                elseif ($leaseReason) { $leaseReason }
                else { '' }
                if ($holder -and $minsText) { return "leased by $holder, $minsText" }
                if ($holder) { return "leased by $holder, last seen unknown" }
                if ($minsText) { return "leased by another session, $minsText" }
            }
            return 'the ticket holds a live lease (another session or pass is working it)'
        }
        'not-before' {
            if ($detail -match '\b(\d{4}-\d{2}-\d{2})\b') { return "held until $($matches[1]) (Not before)" }
            if ($detail) { return "held until $detail (Not before)" }
            return 'the picker holds it (not-before)'
        }
        'blocker-not-verified' {
            if ($detail -match '^(?i)Depends on\s+(.+)$') {
                $rest = $matches[1].Trim()
                $nBlockers = & $countItems $rest
                $word = if ($nBlockers -eq 1) { 'blocker' } else { 'blockers' }
                return "waits for $nBlockers $word`: $rest"
            }
            if ($detail) { return "waits for blockers: $detail" }
            return 'the picker holds it (blocker-not-verified)'
        }
        'blocker-cross-repo' {
            if ($detail -match '^(?i)Depends on cross-repo\s+(.+)$') {
                $rest = $matches[1].Trim()
                $nBlockers = & $countItems $rest
                $word = if ($nBlockers -eq 1) { 'cross-repo blocker' } else { 'cross-repo blockers' }
                return "waits for $nBlockers $word`: $rest"
            }
            if ($detail) { return "waits for cross-repo blockers: $detail" }
            return 'the picker holds it (blocker-cross-repo)'
        }
        'blocker-unresolvable' {
            if ($detail) { return "blocker link is missing: $detail" }
            return 'the picker holds it (blocker-unresolvable)'
        }
        'notRanked' { return 'the project offers no such ticket (absent, closed, or a status no robot works)' }
        'malformed' { return "the ticket's ledger row is malformed" }
        'notOffered' { return 'the picker does not offer the ticket now' }
        'pickerFailed' { return 'the picker failed' }
        'idle-hold' { return 'the picker holds it (idle-run hold)' }
        'owner-gate' { return 'the picker holds it (owner gate)' }
        '' { return 'it is not offered' }
        default { return "the picker holds it ($why)" }
    }
}

function Get-PqRank {
    param(
        [Parameter(Mandatory)]$Registry,
        $Queue,
        [Parameter(Mandatory)][scriptblock]$HeadProvider,
        [string[]]$Exclude = @(),
        [string[]]$SkipRepos = @(),
        [int]$Slots = -1,
        [hashtable]$Busy = @{},
        [string[]]$Occupied = @(),
        [string[]]$Stopped = @(),
        [ValidateSet('', 'depth', 'breadth')][string]$Fill = '',
        [ValidateRange(0, [int]::MaxValue)][int]$StopAfter = 0,
        [string]$NamedTicket = '',
        [string]$OnlyRepo = '',
        [switch]$FirstHead,
        # Asked of every head the walk of step 3 finds: param($RepoKey, $Id) -> $null when the head may be offered, else
        # an object saying why not (the loop passes Get-PqXrepoBlock, rule 52). A refused head is excluded and the SAME
        # entry is asked again, so one walk goes past every blocked head instead of the caller ranking once per head.
        [scriptblock]$HeadFilter = $null,
        # Asked after every refusal of the filter: param($RepoKey, $Id, $Refusal) -> $null, or @{ repo; id; status; why }
        # naming the root of the refused ticket's blocker chain, which the walk then offers in its place (see the header).
        [scriptblock]$HeadLift = $null,
        # Optional in-rank availability filter: param($RepoKey, $Id, $Head) -> $null (or @{ ok = $true }) when available,
        # else a refusal object (@{ kind; resource; held; cap; verify; busyAgents; why }). Runs AFTER -HeadFilter and
        # -HeadLift (bypassed for -NamedTicket). Refused entries are excluded for this walk and recorded in
        # $result.availabilityRefused without altering rank.result.d or the 8 excluded counts.
        [scriptblock]$AvailabilityFilter = $null,
        # TASK-FLOW 0.68 section 44: rank (rule 63) or list (the file's rows across repositories); '' reads the registry's
        # queueOrder. A named start always walks as under rank.
        [ValidateSet('', 'rank', 'list')][string]$Order = '',
        # Optional repoKey -> ledger snapshot map already loaded by the caller; enriches non-offered, skipped and held
        # ticket rows in `walk` with title/status/priority without adding disk I/O to Get-PqRank.
        [hashtable]$TicketSnapshots = $null,
        # Optional "repo:id" -> finishing bucket (0 release chain, 1 defect, 2 owner, 3 rest, 4 new epic; TASK-FLOW 0.87).
        [hashtable]$FinishingBuckets = $null
    )
    if (Test-Path -LiteralPath 'Function:\Add-PqRepoStateCache') { Add-PqRepoStateCache $Registry }
    $headRefused = [Collections.Generic.List[object]]::new()
    $lifts = [Collections.Generic.List[object]]::new()
    $availabilityRefused = [Collections.Generic.List[object]]::new()
    $avMemo = @{}
    $avRecorded = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $testAvailability = {
        param([string]$RepoKey, [string]$Id, $Head)
        if ($null -eq $AvailabilityFilter -or $namedMode) { return $null }
        $avKey = "$RepoKey`:$Id"
        if ($avMemo.ContainsKey($avKey)) { return $avMemo[$avKey] }
        $avRaw = & $AvailabilityFilter $RepoKey $Id $Head
        if ($null -eq $avRaw) { $avMemo[$avKey] = $null; return $null }
        $okVal = Get-PqRankValue $avRaw 'ok' $null
        if ($null -ne $okVal -and [bool]$okVal) { $avMemo[$avKey] = $null; return $null }
        $rawBusy = Get-PqRankValue $avRaw 'busyAgents' $null
        $busyArr = if ($null -eq $rawBusy) { [string[]]@() } else { [string[]]@(@($rawBusy) | Where-Object { $null -ne $_ -and [string]$_ -ne '' } | ForEach-Object { [string]$_ }) }
        $row = [ordered]@{
            repo       = $RepoKey
            id         = $Id
            kind       = [string](Get-PqRankValue $avRaw 'kind' '')
            resource   = Get-PqRankValue $avRaw 'resource' $null
            held       = [int](Get-PqRankValue $avRaw 'held' 0)
            cap        = [int](Get-PqRankValue $avRaw 'cap' 0)
            verify     = [string](Get-PqRankValue $avRaw 'verify' '')
            busyAgents = $busyArr
            why        = [string](Get-PqRankValue $avRaw 'why' '')
        }
        $avMemo[$avKey] = $row
        return $row
    }
    $recordAvailabilityRefusal = {
        param($RefRow)
        if ($null -eq $RefRow) { return }
        $rk = "$($RefRow.repo):$($RefRow.id)"
        if ($avRecorded.Add($rk)) {
            $availabilityRefused.Add($RefRow)
        }
    }
    $namedMode = $false
    $namedRepo = ''
    $namedId = ''
    if ($NamedTicket) {
        if ($OnlyRepo) { throw 'ArgumentConflict: -NamedTicket and -OnlyRepo are exclusive' }
        $nt = ConvertTo-PqNamedTicket $NamedTicket
        if ($null -eq $nt) { throw "ArgumentInvalid: -NamedTicket '$NamedTicket' is not <key>:<id>" }
        $namedMode = $true
        $namedRepo = $nt.repo
        $namedId = $nt.id
        # TASK-FLOW 0.37: a named start by an old id runs the ticket that carries it (CANONR-0195 G3).
        if (Test-SzaFunction Resolve-PqCurrentTicketId) {
            $namedId = Resolve-PqCurrentTicketId -Registry $Registry -Repo $namedRepo -Id $namedId
        }
    }
    $onlyKey = if ($namedMode) { $namedRepo } else { $OnlyRepo }
    $heldBypassed = $false
    $namedOffered = $false
    $namedWhy = $null
    $namedDetail = $null
    $namedLease = $null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    if (-not $Fill) { $Fill = [string](Get-PqRankValue $Registry 'fill' 'depth') }
    if ($Slots -lt 0) { $Slots = [int](Get-PqRankValue $Registry 'maxWorkers' 8) }
    if (-not $Order) { $Order = if ([string](Get-PqRankValue $Registry 'queueOrder' 'rank') -ceq 'list') { 'list' } else { 'rank' } }
    # Section 44 items B and C: under list the file's rows are the walk and fill is not read (reported 'list').
    $listMode = ($Order -ceq 'list' -and -not $namedMode)
    $fillOut = if ($listMode) { 'list' } else { $Fill }
    # Eight counts (TASK-FLOW, EVENTS.md sections 10 and 11): the five that had no writer are gone, and so is the count
    # of the release wait that rule 67 withdrew in 0.43.
    $excluded = [ordered]@{ blocked = 0; leased = 0; held = 0; gated = 0; malformed = 0; idleHold = 0
        xrepo = 0; occupied = 0 }
    $autoSkip = [ordered]@{}
    $skipped = [Collections.Generic.List[object]]::new()
    $events = [Collections.Generic.List[object]]::new()
    $queueBad = 0

    # 1. Active repositories.
    $repos = [ordered]@{}
    $index = 0
    foreach ($r in @($Registry.repos)) {
        $key = [string](Get-PqRankValue $r 'key')
        $repos[$key] = @{ key = $key; record = $r; index = $index; rank = [long](Get-PqRankValue $r 'rank' 100) }
        $index++
    }
    $queueRows = @()
    $heldRows = @()
    if ($null -ne $Queue) {
        $queueRows = @($Queue.rows)
        $heldRows = @($Queue.held)
        foreach ($b in @($Queue.bad)) {
            $events.Add(@{ ev = 'queue.row'; d = [ordered]@{ kind = $b.kind; line = $b.line; text = $b.text } })
            $queueBad++
        }
    }
    $heldRepos = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $repoExclude = @{}
    foreach ($k in $repos.Keys) { $repoExclude[$k] = [Collections.Generic.List[string]]::new() }
    foreach ($h in $heldRows) {
        # A named ticket passes through the hold lines that name its project or itself; the lines stay in the file.
        if ($namedMode -and $h.repo -ceq $namedRepo -and ($null -eq $h.id -or $h.id -ceq $namedId)) { $heldBypassed = $true; continue }
        if ($null -eq $h.id) { $null = $heldRepos.Add($h.repo) }
        elseif ($repoExclude.ContainsKey($h.repo)) { $repoExclude[$h.repo].Add($h.id); $excluded.held++ }
    }
    foreach ($x in @($Exclude)) {
        $i = $x.IndexOf(':')
        if ($i -le 0) { continue }
        $k = $x.Substring(0, $i)
        if ($repoExclude.ContainsKey($k)) { $repoExclude[$k].Add($x.Substring($i + 1)) }
    }
    $active = [ordered]@{}
    foreach ($k in $repos.Keys) {
        if ($onlyKey -and $k -cne $onlyKey) { continue }
        if (@($SkipRepos) -ccontains $k) { continue }
        $rec = $repos[$k].record
        if ((Get-PqRankValue $rec 'enabled' $false) -ne $true) { $skipped.Add([ordered]@{ repo = $k; why = 'disabled' }); $excluded.held++; continue }
        if ((Get-PqRankValue $rec 'hold' $false) -eq $true) { $skipped.Add([ordered]@{ repo = $k; why = 'hold' }); $excluded.held++; continue }
        if ($heldRepos.Contains($k)) { $skipped.Add([ordered]@{ repo = $k; why = 'heldByQueue' }); $excluded.held++; continue }
        # The repository's own shared stop file (rule 26): the owner's stop or a release freeze holds it like a hold.
        if (@($Stopped) -ccontains $k) { $skipped.Add([ordered]@{ repo = $k; why = 'stopped' }); $excluded.held++; continue }
        if (@($Occupied) -ccontains $k) { $skipped.Add([ordered]@{ repo = $k; why = 'occupied' }); $excluded.occupied++; continue }
        $cap = Get-PqRepoWorkerLimit $rec
        $busyNow = if ($Busy.ContainsKey($k)) { [int]$Busy[$k] } else { 0 }
        $active[$k] = @{ cap = [Math]::Max(0, $cap - $busyNow); used = 0; planned = [Collections.Generic.List[string]]::new()
            counted = $false; failed = $false; none = $null; picks = 0 }
    }

    if ($namedMode -and -not $active.Contains($namedRepo)) {
        $namedWhy = 'skipped'
        if (-not $repos.Contains($namedRepo)) { $namedWhy = 'unknownRepo' }
        else { foreach ($sk in $skipped) { if ($sk.repo -ceq $namedRepo) { $namedWhy = [string]$sk.why; break } } }
    }

    # The provider, memoised per (repo, exclusion, forced id), with the exclusion counts taken once per repository.
    $memo = @{}
    $ask = {
        param([string]$Key, [string[]]$Extra, [string]$ForceId, [bool]$AllowFinishingNewEpic = $false)
        $st = $active[$Key]
        $ids = @(@($repoExclude[$Key]) + @($Extra) | Where-Object { $_ } | Sort-Object -Unique)
        $mk = "$Key|$($ids -join ',')|$ForceId|$(if ($AllowFinishingNewEpic) { '1' } else { '0' })"
        if ($memo.ContainsKey($mk)) { return $memo[$mk] }
        $r = if ($AllowFinishingNewEpic) { & $HeadProvider $repos[$Key].record $ids $ForceId $true }
             else { & $HeadProvider $repos[$Key].record $ids $ForceId }
        if ($null -eq $r) { $r = @{ ok = $false; head = $null; payload = $null; why = 'pickerFailed' } }
        $memo[$mk] = $r
        if (-not $r.ok) { $st.failed = $true; return $r }
        if (-not $st.counted -and $null -ne $r.payload) {
            $st.counted = $true
            $p = $r.payload
            $excluded.leased += @(Get-PqRankIds (Get-PqRankValue $p 'leased_ids' @())).Count
            $excluded.malformed += @(Get-PqRankValue $p 'malformed' @()).Count
            foreach ($s in @(Get-PqRankValue $p 'auto_skipped' @())) {
                if ($null -eq $s) { continue }
                $reason = [string](Get-PqRankValue $s 'reason' 'unknown')
                if ($autoSkip.Contains($reason)) { $autoSkip[$reason]++ } else { $autoSkip[$reason] = 1 }
                switch ($reason) {
                    'idle-hold' { $excluded.idleHold++ }
                    'owner-gate' { $excluded.gated++ }
                    default { $excluded.blocked++ }
                }
            }
        }
        if ($null -eq $ForceId -or $ForceId -eq '') {
            $head = $r.head
            if ($null -eq $head -and $null -eq $st.none) {
                $reason = [string](Get-PqRankValue $r.payload 'selected_none_reason' '')
                $st.none = switch ($reason) { 'queue-exhausted' { 'exhausted' } 'all-leased' { 'allLeased' } default { 'noCandidate' } }
            }
        }
        return $r
    }

    # 2. Entries: the repositories in registry rank order (rule 63); inside one, its rows of the queue file in the reader's
    # order, or its own head when the file does not name it.
    $entries = [Collections.Generic.List[object]]::new()
    $mentioned = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $rowsOf = @{}
    $listRows = [Collections.Generic.List[object]]::new()
    $ordinal = 0
    foreach ($row in $queueRows) {
        $ordinal++
        if (-not $repos.Contains($row.repo)) {
            $events.Add(@{ ev = 'queue.row'; d = [ordered]@{ kind = 'unknownRepo'; line = $row.line; text = $row.text } })
            $queueBad++
            continue
        }
        $null = $mentioned.Add($row.repo)
        if (-not $active.Contains($row.repo)) { continue }
        if (-not $rowsOf.ContainsKey($row.repo)) { $rowsOf[$row.repo] = [Collections.Generic.List[object]]::new() }
        $x = @{ repo = $row.repo; kind = $row.kind; id = $row.id; source = 'queueFile'; rule = 'queueFile'; score = $ordinal
            package = $row.package; row = $row.line; pinned = [bool](Get-PqRankValue $row 'pinned' $false) }
        $rowsOf[$row.repo].Add($x)
        $listRows.Add($x)
    }
    $rankOrder = @($active.Keys | Sort-Object -Stable -Property @{ Expression = { $repos[$_].rank } }, @{ Expression = { $repos[$_].index } })
    if ($listMode) {
        # Section 44 item B: the rows in the reader's order across repositories; a head row of a repository that has ticket
        # rows stands at the place of its last ticket row (0.35), and a repository the file does not name offers its own
        # head after every row, in rank order.
        $ticketRowsLeft = @{}
        foreach ($x in $listRows) {
            if ($x.kind -cne 'ticket') { continue }
            if ($ticketRowsLeft.ContainsKey($x.repo)) { $ticketRowsLeft[$x.repo]++ } else { $ticketRowsLeft[$x.repo] = 1 }
        }
        $waitingHeads = @{}
        foreach ($x in $listRows) {
            if ($x.kind -ceq 'ticket') {
                $entries.Add($x)
                $ticketRowsLeft[$x.repo]--
                if ($ticketRowsLeft[$x.repo] -eq 0 -and $waitingHeads.ContainsKey($x.repo)) {
                    foreach ($h in $waitingHeads[$x.repo]) { $entries.Add($h) }
                    $waitingHeads.Remove($x.repo)
                }
            }
            elseif ($ticketRowsLeft.ContainsKey($x.repo) -and $ticketRowsLeft[$x.repo] -gt 0) {
                if (-not $waitingHeads.ContainsKey($x.repo)) { $waitingHeads[$x.repo] = [Collections.Generic.List[object]]::new() }
                $waitingHeads[$x.repo].Add($x)
            }
            else { $entries.Add($x) }
        }
        foreach ($k in $rankOrder) {
            if ($mentioned.Contains($k)) { continue }
            $entries.Add(@{ repo = $k; kind = 'head'; id = $null; source = 'repoOrder'; rule = 'repoRank'; score = $repos[$k].rank
                    package = $null; row = $null; unlisted = $true })
        }
    }
    foreach ($k in $(if ($listMode) { @() } else { $rankOrder })) {
        if ($namedMode) {
            # One entry: the named ticket itself; the queue file's rows of the repository are not consulted. source and
            # rule carry the existing enum value 'queueFile' (EVENTS.md lists no other for heads[].source and
            # dispatch.pick rule); the 'named' key of rank.result says it was the owner's explicit start.
            $entries.Add(@{ repo = $k; kind = 'ticket'; id = $namedId; source = 'queueFile'; rule = 'queueFile'; score = 0
                    package = $null; row = $null })
        }
        elseif ($rowsOf.ContainsKey($k)) {
            # TASK-FLOW 0.35 rule 44 (CANONR-0196 C-G1): where a repository has <repoKey>:<id> rows, their line order is the
            # one order of its tickets, so a bare row of the same repository (its picker's head, ordered by the plan
            # files) comes after them and decides only among the tickets they do not name.
            $own = $rowsOf[$k]
            $hasTicketRows = @($own | Where-Object { $_.kind -ceq 'ticket' }).Count -gt 0
            if ($hasTicketRows) {
                $tRows = @($own | Where-Object { $_.kind -ceq 'ticket' })
                if ($null -ne $FinishingBuckets -and $FinishingBuckets.Count -gt 0) {
                    $hasFinKey = $false
                    foreach ($tr in $tRows) { if ($FinishingBuckets.ContainsKey("$k`:$($tr.id)")) { $hasFinKey = $true; break } }
                    if ($hasFinKey) {
                        $tRows = @($tRows | Sort-Object -Stable -Property `
                            @{ Expression = { if ($_.pinned) { 0 } else { 1 } }; Descending = $false }, `
                            @{ Expression = { $tk = "$k`:$($_.id)"; if ($FinishingBuckets.ContainsKey($tk)) { [int]$FinishingBuckets[$tk] } else { 3 } }; Descending = $false })
                    }
                }
                foreach ($x in $tRows) { $entries.Add($x) }
                foreach ($x in $own) { if ($x.kind -cne 'ticket') { $entries.Add($x) } }
            }
            else { foreach ($x in $own) { $entries.Add($x) } }
        }
        elseif (-not $mentioned.Contains($k)) {
            $entries.Add(@{ repo = $k; kind = 'head'; id = $null; source = 'repoOrder'; rule = 'repoRank'; score = $repos[$k].rank
                    package = $null; row = $null; unlisted = $true })
        }
    }

    # One pick of an entry, with the ids already planned for its repository excluded. @{ head; why }.
    $pickOne = {
        param($Entry, [bool]$WithPlanned)
        $st = $active[$Entry.repo]
        $extra = if ($WithPlanned) { @($st.planned) } else { @() }
        if ($Entry.kind -eq 'ticket') {
            if (@($repoExclude[$Entry.repo]) -ccontains $Entry.id) { return @{ head = $null; why = 'excluded' } }
            if ($WithPlanned -and @($st.planned) -ccontains $Entry.id) { return @{ head = $null; why = 'planned' } }
            # A queue row names its ticket, so the head filter can refuse it BEFORE the picker runs: the filter reads
            # ledgers in-process in milliseconds, a picker is a child process of one to five seconds. Measured
            # 2026-11-13: 190 picker runs and 168 s for one rank, 23 of the rows held by another project's blocker.
            if ($null -ne $HeadFilter -and -not $namedMode) {
                $refusal = & $HeadFilter $Entry.repo ([string]$Entry.id)
                if ($null -ne $refusal) {
                    $repoExclude[$Entry.repo].Add([string]$Entry.id)
                    $excluded.xrepo++
                    $headRefused.Add([ordered]@{ repo = $Entry.repo; id = [string]$Entry.id; status = ''; refusal = $refusal })
                    & $tryLift $Entry ([string]$Entry.id) $refusal
                    return @{ head = $null; why = 'xrepo' }
                }
            }
            $allowPinFin = [bool](Get-PqRankValue $Entry 'pinned' $false)
            $r = & $ask $Entry.repo $extra $Entry.id $allowPinFin
            if (-not $r.ok) { return @{ head = $null; why = 'pickerFailed'; detail = $null; lease = $null } }
            return @{
                head   = $r.head
                why    = $(if ($null -eq $r.head) { [string]$r.why } else { $null })
                detail = $(if ($null -eq $r.head) { Get-PqRankValue $r 'detail' $null } else { $null })
                lease  = $(if ($null -eq $r.head) { Get-PqRankValue $r 'lease' $null } else { $null })
            }
        }
        $r = & $ask $Entry.repo $extra $null
        if (-not $r.ok) { return @{ head = $null; why = 'pickerFailed' } }
        return @{ head = $r.head; why = $(if ($null -eq $r.head) { 'none' } else { $null }) }
    }

    # 3. Candidates: the first pick of every entry; an entry that offers nothing becomes an alternative of the
    # candidate above it.
    $walk = [Collections.Generic.List[object]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $reposWithHead = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    # A box, not a plain variable: the lift below adds to the walk from inside a script block, whose assignment to a
    # plain counter would land in its own scope.
    $walkFound = @{ n = 0 }
    # The entries step 3 asked, by reference, for the walk of the result (a head entry that offered nothing included).
    $walkedSet = [Collections.Generic.HashSet[object]]::new([Collections.Generic.ReferenceEqualityComparer]::Instance)

    # The lift (TASK-FLOW 0.38 section 16): the root of a refused ticket's blocker chain is offered in the refused ticket's
    # place, through the same pick of a queue row, so every gate of a row applies to it. Called at each refusal of the head
    # filter, during the walk of step 3 only; the root goes into $walk right there, ahead of whatever the refused ticket's
    # repository offers next, and into $liftEntries so that step 4 fills from it too.
    $liftEnabled = $true
    $liftOutcome = @{}
    $liftEntries = [Collections.Generic.List[object]]::new()
    $tryLift = {
        param($Entry, [string]$Id, $Refusal)
        if ($null -eq $HeadLift -or $namedMode -or -not $liftEnabled) { return }
        $target = $null
        try { $target = & $HeadLift ([string]$Entry.repo) $Id $Refusal } catch { $target = $null }
        if ($null -eq $target) { return }
        $rk = "$([string](Get-PqRankValue $target 'repo')):$([string](Get-PqRankValue $target 'id'))"
        $blockedKey = "$($Entry.repo):$Id"
        if ($rk -ceq $blockedKey) { return }
        $row = [ordered]@{ blocked = $blockedKey; blocker = [string](Get-PqRankValue $Refusal 'blocker' ''); root = $rk
            status = [string](Get-PqRankValue $target 'status' ''); offered = $false; why = '' }
        $lifts.Add($row)
        if ($liftOutcome.ContainsKey($rk)) {
            # Another ticket behind the same root already asked: the root is offered once per walk.
            $row.offered = [bool]$liftOutcome[$rk].offered
            $row.why = [string]$liftOutcome[$rk].why
            return
        }
        $tRepo = [string](Get-PqRankValue $target 'repo')
        $why = [string](Get-PqRankValue $target 'why' '')
        if (-not $why) {
            if (-not $repos.Contains($tRepo)) { $why = 'unknownRepo' }
            elseif (-not $active.Contains($tRepo)) {
                $why = 'notActive'
                foreach ($sk in $skipped) { if ($sk.repo -ceq $tRepo) { $why = [string]$sk.why; break } }
            }
            elseif ($active[$tRepo].cap -le 0) { $why = 'workerCap' }
            elseif ($FirstHead -and $reposWithHead.Contains($tRepo)) { $why = 'repoHasHead' }
        }
        if (-not $why) {
            $le = @{ repo = $tRepo; kind = 'ticket'; id = [string](Get-PqRankValue $target 'id'); source = 'blockerLift'; rule = 'blockerLift'
                score = $Entry.score; package = $null; row = $null; liftedFor = $blockedKey }
            $lp = & $pickOne $le $false
            if ($null -eq $lp.head) { $why = [string]$lp.why; if (-not $why) { $why = 'notOffered' } }
            else {
                $lid = [string](Get-PqRankValue $lp.head 'id')
                $avRef = & $testAvailability $tRepo $lid $lp.head
                if ($null -ne $avRef) {
                    $repoExclude[$tRepo].Add($lid)
                    & $recordAvailabilityRefusal $avRef
                    $why = if ($avRef.why) { [string]$avRef.why } elseif ($avRef.kind) { [string]$avRef.kind } else { 'unavailable' }
                }
                elseif (-not $seen.Add("$tRepo`:$lid")) { $why = 'alreadyOffered' }
                else {
                    $null = $reposWithHead.Add($tRepo)
                    $walk.Add(@{ entry = $le; head = $lp.head; why = $null; id = $lid })
                    $liftEntries.Add(@{ before = $Entry; entry = $le })
                    $walkFound.n++
                }
            }
        }
        $row.offered = (-not $why)
        $row.why = $why
        $liftOutcome[$rk] = @{ offered = $row.offered; why = $why }
    }

    foreach ($e in $entries) {
        if ($StopAfter -gt 0 -and $walkFound.n -ge $StopAfter) { break }
        if ($FirstHead -and $reposWithHead.Contains($e.repo)) { continue }
        $p = & $pickOne $e $false
        $null = $walkedSet.Add($e)
        # Measured 2026-11-13: three hub tickets waiting on other projects cost a full walk each (about a minute per walk,
        # the higher-ranked repositories asked again every time) before the robot reached work. Refuse them here, inside
        # the walk; the next ask of the entry carries the grown exclusion, so only this repository's picker runs again.
        if (($null -ne $HeadFilter -or $null -ne $AvailabilityFilter) -and -not $namedMode) {
            $guard = 0
            $refusedLast = $false
            while ($null -ne $p.head -and $guard -lt 50) {
                $guard++
                $refusedLast = $false
                $hid = [string](Get-PqRankValue $p.head 'id')
                if ($null -ne $HeadFilter) {
                    $refusal = & $HeadFilter $e.repo $hid
                    if ($null -ne $refusal) {
                        $repoExclude[$e.repo].Add($hid)
                        $excluded.xrepo++
                        $headRefused.Add([ordered]@{ repo = $e.repo; id = $hid; status = [string](Get-PqRankValue $p.head 'status'); refusal = $refusal })
                        & $tryLift $e $hid $refusal
                        if ($StopAfter -gt 0 -and $walkFound.n -ge $StopAfter) { break }
                        $refusedLast = $true
                        $p = & $pickOne $e $false
                        continue
                    }
                }
                if ($null -ne $AvailabilityFilter) {
                    $avRef = & $testAvailability $e.repo $hid $p.head
                    if ($null -ne $avRef) {
                        $repoExclude[$e.repo].Add($hid)
                        & $recordAvailabilityRefusal $avRef
                        if ($e.kind -eq 'ticket') {
                            $avWhy = if ($avRef.why) { [string]$avRef.why } elseif ($avRef.kind) { [string]$avRef.kind } else { 'unavailable' }
                            $p = @{ head = $null; why = $avWhy }
                            break
                        }
                        $refusedLast = $true
                        $p = & $pickOne $e $false
                        continue
                    }
                }
                break
            }
            if ($refusedLast -and $null -ne $p.head) {
                $p = @{ head = $null; why = 'unavailable' }
            }
        }
        # A lift above may have filled the walk to -StopAfter: the entry's own next head then stays out, so the first n
        # candidates are still exactly n.
        if ($StopAfter -gt 0 -and $walkFound.n -ge $StopAfter) { continue }
        if ($namedMode) {
            $namedOffered = ($null -ne $p.head)
            $namedWhy = if ($namedOffered) { $null } else { [string]$p.why }
            $namedDetail = if ($namedOffered) { $null } else { Get-PqRankValue $p 'detail' $null }
            $namedLease = if ($namedOffered) { $null } else { Get-PqRankValue $p 'lease' $null }
        }
        if ($null -eq $p.head) {
            if ($e.kind -eq 'ticket') { $walk.Add(@{ entry = $e; head = $null; why = "notOffered:$($p.why)"; id = $e.id }) }
            continue
        }
        $id = [string](Get-PqRankValue $p.head 'id')
        if (-not $seen.Add("$($e.repo):$id")) { continue }
        $null = $reposWithHead.Add($e.repo)
        $walk.Add(@{ entry = $e; head = $p.head; why = $null; id = $id })
        $walkFound.n++
    }
    # The lift belongs to the walk of step 3: a refusal met later (step 4 asks heads again) is not lifted from.
    $liftEnabled = $false

    # Entries for step 4: the lifted roots stand directly before the entry they stand in for.
    $fillEntries = [Collections.Generic.List[object]]::new()
    foreach ($e0 in $entries) {
        foreach ($lx in $liftEntries) { if ([object]::ReferenceEquals($lx.before, $e0)) { $fillEntries.Add($lx.entry) } }
        $fillEntries.Add($e0)
    }

    # 4. Fill (R66).
    $plan = [Collections.Generic.List[object]]::new()
    $slotsOf = [Collections.Generic.Dictionary[object, object]]::new([Collections.Generic.ReferenceEqualityComparer]::Instance)
    $addPlan = {
        param($Entry, $Head)
        $id = [string](Get-PqRankValue $Head 'id')
        if (-not $slotsOf.ContainsKey($Entry)) { $slotsOf[$Entry] = [Collections.Generic.List[object]]::new() }
        $slotsOf[$Entry].Add([ordered]@{ slot = $plan.Count + 1; id = $id })
        $active[$Entry.repo].planned.Add($id)
        $active[$Entry.repo].used++
        $active[$Entry.repo].picks++
        $plan.Add([ordered]@{ slot = $plan.Count + 1; repo = $Entry.repo; id = $id; rule = $Entry.rule; source = $Entry.source
                score = $Entry.score
                priority = Get-PqRankValue $Head 'priority'; status = Get-PqRankValue $Head 'status'; title = Get-PqRankTitle $Head })
    }
    # Under list (item C) the round-by-round fill of breadth: the first offerable row whose repository has a free worker.
    $pickFill = {
        param($Entry)
        $p = & $pickOne $Entry $true
        if ($null -ne $AvailabilityFilter -and -not $namedMode) {
            $guard = 0
            $refusedLast = $false
            while ($null -ne $p.head -and $guard -lt 50) {
                $guard++
                $refusedLast = $false
                $hid = [string](Get-PqRankValue $p.head 'id')
                $avRef = & $testAvailability $Entry.repo $hid $p.head
                if ($null -eq $avRef) { break }
                $repoExclude[$Entry.repo].Add($hid)
                & $recordAvailabilityRefusal $avRef
                if ($Entry.kind -eq 'ticket') {
                    $avWhy = if ($avRef.why) { [string]$avRef.why } elseif ($avRef.kind) { [string]$avRef.kind } else { 'unavailable' }
                    return @{ head = $null; why = $avWhy }
                }
                $refusedLast = $true
                $p = & $pickOne $Entry $true
            }
            if ($refusedLast -and $null -ne $p.head) {
                return @{ head = $null; why = 'unavailable' }
            }
        }
        return $p
    }
    if ($Fill -ceq 'depth' -and -not $listMode) {
        foreach ($e in $fillEntries) {
            $st = $active[$e.repo]
            while ($plan.Count -lt $Slots -and $st.used -lt $st.cap) {
                if ($FirstHead -and $st.used -ge 1) { break }
                $p = & $pickFill $e
                if ($null -eq $p.head) { break }
                & $addPlan $e $p.head
                if ($e.kind -eq 'ticket') { break }
            }
        }
    }
    else {
        $round = 1
        $doneTicket = [Collections.Generic.HashSet[int]]::new()
        do {
            $made = $false
            for ($i = 0; $i -lt $fillEntries.Count; $i++) {
                if ($plan.Count -ge $Slots) { break }
                $e = $fillEntries[$i]
                if ($round -gt 1 -and $e.kind -eq 'ticket') { continue }
                if ($doneTicket.Contains($i)) { continue }
                $st = $active[$e.repo]
                if ($st.used -ge $st.cap) { continue }
                if ($FirstHead -and $st.used -ge 1) { continue }
                $p = & $pickFill $e
                if ($null -eq $p.head) { continue }
                & $addPlan $e $p.head
                if ($e.kind -eq 'ticket') { $null = $doneTicket.Add($i) }
                $made = $true
            }
            $round++
        } while ($made -and $plan.Count -lt $Slots)
    }

    # 5. Candidates with their alternatives, and the payloads.
    $planned = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($p in $plan) { $null = $planned.Add("$($p.repo):$($p.id)") }
    $candidates = [Collections.Generic.List[object]]::new()
    for ($i = 0; $i -lt $walk.Count; $i++) {
        $w = $walk[$i]
        if ($null -eq $w.head) { continue }
        $e = $w.entry
        $alt = [Collections.Generic.List[object]]::new()
        for ($j = $i + 1; $j -lt $walk.Count -and $alt.Count -lt 3; $j++) {
            $o = $walk[$j]
            $why = $o.why
            if ($null -eq $why) {
                $oe = $o.entry
                $notPlanned = -not $planned.Contains("$($oe.repo):$($o.id)")
                if ($notPlanned -and $active[$oe.repo].used -ge $active[$oe.repo].cap) { $why = 'fillCap' }
                elseif ($notPlanned -and $plan.Count -ge $Slots) { $why = 'slotsFull' }
                elseif ($e.repo -cne $oe.repo) { $why = if ($listMode) { 'laterRow' } else { 'laterRepoRank' } }
                else { $why = if ($oe.package -ne $e.package) { 'lowerPackage' } else { 'laterRow' } }
            }
            $alt.Add([ordered]@{ repo = $o.entry.repo; id = $o.id; why = $why })
        }
        $cand = [ordered]@{ repo = $e.repo; id = $w.id; rule = $e.rule; source = $e.source; score = $e.score; package = $e.package
            row = $e.row; priority = Get-PqRankValue $w.head 'priority'; status = Get-PqRankValue $w.head 'status'
            title = Get-PqRankTitle $w.head; alt = $alt.ToArray() }
        if ($e.ContainsKey('liftedFor')) { $cand.liftedFor = [string]$e.liftedFor }
        $candidates.Add($cand)
    }
    foreach ($k in $active.Keys) {
        $st = $active[$k]
        $hasCandidate = @($candidates | Where-Object { $_.repo -ceq $k }).Count -gt 0
        if ($hasCandidate -or $st.picks -gt 0) { continue }
        if ($st.failed) { $skipped.Add([ordered]@{ repo = $k; why = 'pickerFailed' }) }
        elseif ($null -ne $st.none) { $skipped.Add([ordered]@{ repo = $k; why = $st.none }) }
        elseif (-not $mentioned.Contains($k) -or $st.cap -le 0) { $skipped.Add([ordered]@{ repo = $k; why = 'noCandidate' }) }
    }

    # 6. The walk as the panel shows it (section 44, criterion 5 of CANONR-0521): every entry in walk order with what became
    # of it - planned (slots), offered, notOffered (why), notWalked (-StopAfter or -FirstHead ended the walk first) - then
    # the queue rows of the repositories that offer nothing (skipped, with the skip's why) and the rows under hold.
    $recOf = [Collections.Generic.Dictionary[object, object]]::new([Collections.Generic.ReferenceEqualityComparer]::Instance)
    foreach ($w in $walk) { if (-not $recOf.ContainsKey($w.entry)) { $recOf[$w.entry] = $w } }
    $walkOut = [Collections.Generic.List[object]]::new()
    foreach ($e in $fillEntries) {
        $rec = $null
        $null = $recOf.TryGetValue($e, [ref]$rec)
        $state = 'notWalked'; $why = ''; $id = $e.id; $head = $null
        $taken = $null
        $null = $slotsOf.TryGetValue($e, [ref]$taken)
        if ($null -ne $rec) {
            $id = $rec.id; $head = $rec.head
            if ($null -ne $head) { $state = 'offered' } else { $state = 'notOffered'; $why = ([string]$rec.why) -replace '^notOffered:', '' }
        }
        elseif ($walkedSet.Contains($e)) { $state = 'notOffered'; $why = 'none' }
        if ($null -ne $taken -and $taken.Count -gt 0) { $state = 'planned' }
        $meta = if ($null -ne $head) { $head } elseif ($id) { Get-PqRankTicketMeta $TicketSnapshots $e.repo $id } else { $null }
        $wr = [ordered]@{ n = $walkOut.Count + 1; repo = $e.repo; kind = $e.kind; id = $id; state = $state; why = $why
            source = $e.source; rule = $e.rule; package = $e.package; row = $e.row
            slots = @(if ($null -ne $taken) { $taken.ToArray() })
            title = $(if ($null -ne $meta) { Get-PqRankTitle $meta } else { '' })
            status = $(if ($null -ne $meta) { [string](Get-PqRankValue $meta 'status' '') } else { '' })
            priority = $(if ($null -ne $meta) { Get-PqRankValue $meta 'priority' } else { $null }) }
        if ($e.ContainsKey('liftedFor')) { $wr.liftedFor = [string]$e.liftedFor }
        $walkOut.Add($wr)
    }
    $skipWhy = @{}
    foreach ($sk in $skipped) { if (-not $skipWhy.ContainsKey([string]$sk.repo)) { $skipWhy[[string]$sk.repo] = [string]$sk.why } }
    $skippedHeldRepos = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($row in $queueRows) {
        if (-not $repos.Contains($row.repo) -or $active.Contains($row.repo)) { continue }
        $why = if ($skipWhy.ContainsKey($row.repo)) { $skipWhy[$row.repo] } else { 'notActive' }
        if ($why -ceq 'heldByQueue') { $null = $skippedHeldRepos.Add([string]$row.repo) }
        $meta = if ($row.kind -ceq 'ticket' -and $row.id) { Get-PqRankTicketMeta $TicketSnapshots $row.repo $row.id } else { $null }
        $walkOut.Add([ordered]@{ n = $walkOut.Count + 1; repo = $row.repo; kind = $row.kind; id = $row.id; state = 'skipped'; why = $why
                source = 'queueFile'; rule = 'queueFile'; package = $row.package; row = $row.line; slots = @()
                title = $(if ($null -ne $meta) { Get-PqRankTitle $meta } else { '' })
                status = $(if ($null -ne $meta) { [string](Get-PqRankValue $meta 'status' '') } else { '' })
                priority = $(if ($null -ne $meta) { Get-PqRankValue $meta 'priority' } else { $null }) })
    }
    foreach ($h in $heldRows) {
        # A project-level hold row whose active ticket rows were already emitted above as skipped/heldByQueue would
        # only add a duplicate blank project row; keep it only when the project has no active rows in the queue file.
        if ($h.kind -ceq 'head' -and $skippedHeldRepos.Contains([string]$h.repo)) { continue }
        $meta = if ($h.kind -ceq 'ticket' -and $h.id) { Get-PqRankTicketMeta $TicketSnapshots $h.repo $h.id } else { $null }
        $walkOut.Add([ordered]@{ n = $walkOut.Count + 1; repo = $h.repo; kind = $h.kind; id = $h.id; state = 'held'; why = 'holdRow'
                source = 'queueFile'; rule = 'queueFile'; package = $null; row = $h.line; slots = @()
                title = $(if ($null -ne $meta) { Get-PqRankTitle $meta } else { '' })
                status = $(if ($null -ne $meta) { [string](Get-PqRankValue $meta 'status' '') } else { '' })
                priority = $(if ($null -ne $meta) { Get-PqRankValue $meta 'priority' } else { $null }) })
    }

    $sw.Stop()
    $heads = @($candidates | ForEach-Object { [ordered]@{ repo = $_.repo; id = $_.id; source = $_.source; score = $_.score } })
    $resultD = [ordered]@{ heads = $heads; excluded = $excluded; autoSkipReasons = $autoSkip; fill = $fillOut
        ms = [int]$sw.ElapsedMilliseconds; queueRows = $queueRows.Count; queueBad = $queueBad }
    if ($namedMode) { $resultD.named = "$namedRepo`:$namedId"; $resultD.heldBypassed = $heldBypassed }
    $events.Add(@{ ev = 'rank.result'; d = $resultD })
    $result = @{
        candidates = $candidates.ToArray(); plan = $plan.ToArray(); skipped = $skipped.ToArray(); excluded = $excluded
        autoSkipReasons = $autoSkip; fill = $fillOut; heads = $heads; ms = [int]$sw.ElapsedMilliseconds
        queueRows = $queueRows.Count; queueBad = $queueBad; events = $events.ToArray()
        headRefused = $headRefused.ToArray(); lifts = $lifts.ToArray(); availabilityRefused = $availabilityRefused.ToArray()
        order = $(if ($listMode) { 'list' } else { 'rank' }); walk = $walkOut.ToArray()
    }
    if ($namedMode) {
        $result.named = @{ repo = $namedRepo; id = $namedId; offered = $namedOffered; why = $namedWhy; detail = $namedDetail; lease = $namedLease; heldBypassed = $heldBypassed }
    }
    return $result
}
