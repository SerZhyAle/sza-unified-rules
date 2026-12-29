# The owner's inbox of the portfolio (S0025): the tickets that wait for the owner alone, read from the ledgers of
# every registered repository. The row reader is the quiz-list reader - one place reads a ledger for a read-only
# owner-facing list, so quiz-list.ps1 and pq inbox cannot drift apart.
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing. It loads registry.ps1 and
# ledger-watch.ps1 itself. The chain-root walk needs xrepo.ps1 (Get-PqXrepoBlock, the picker's release test); load
# it before calling Get-PqInbox - pq.ps1 does, quiz-list.ps1 never calls that far.
#
#   Read-PqLedgerRows -RepoPath <dir>
#       every row of one project's ledger as it stands: @{ Root; Id; Name; Status; Priority; Updated; File; Note }
#       (note flattened to one line). A line that is not a JSON object is skipped, never thrown.
#   Get-PqInboxRows -Registry [-WaitingOnly] [-Snapshots <hashtable>]
#       @{ rows; skipped } over every registered repository; each row gains `repo` (the registry key). A repository
#       whose folder or ledger cannot be read lands in skipped with its key, never as an error. With -Snapshots the
#       rows come from one ledger snapshot per repository, left in that cache for Get-PqXrepoTicket (xrepo.ps1) and
#       the caller, so one call reads each ledger once; a repeated id then counts once.
#   Get-PqInboxCounts -Rows
#       the five kinds of the inbox as an ordered map label -> count.
#   Get-PqInbox -Registry [-Held <set of "key:id">]
#       the full inbox: @{ total; projects; skipped; counts; kinds } where kinds is an ordered map label ->
#       @{ status; label; clear; count; oldestAge; oldestSeconds; tickets; roots (chain only) }. A ticket is
#       @{ repo; id; status; priority; updated; ageSeconds; age; name; file; note }. A chain root is
#       @{ repo; id; pair; status; note; held; state; why; frees (the "key:id" it holds back); freesCount; age }.
#       BlockByOtherTask tickets are grouped by their chain root: the walk follows the picker's directional blocker
#       channels (**Depends on:**, ## 10., statusNote, and qualified Blocker: tokens, ignoring quoted examples) while
#       the blocker holds, judged by Test-BlockerReleased through xrepo.ps1, at most ten hops.
#       A chain root also carries otherProjects, the tickets behind it that belong to other projects. heldBlockers lists
#       the blockers no robot will take (-QueueHeld: the held rows of the queue file).
#   Get-PqHeldBlockers -Registry -Rows <Get-PqInboxRows rows> [-QueueHeld <held rows>]
#       @{ pair; status; why; holds; otherProjects } per unreleased blocker under `hold`, registry hold or in a disabled
#       project (_block-funnel.ps1), the most held first. Needs xrepo.ps1.
#   Get-PqLiftTarget -Registry -Refusal <Get-PqXrepoBlock result> [-Memo] [-Snapshots]
#       the same walk for the dispatcher's lift (TASK-FLOW 0.38 section 16): @{ repo; id; status; why } of the root behind a
#       refused ticket, or $null; passed to Get-PqRank as -HeadLift.

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }
. (Join-Path $PSScriptRoot 'registry.ps1')
. (Join-Path $PSScriptRoot 'ledger-watch.ps1')
. (Join-Path $PSScriptRoot '..\..\spec_catalog\_blocker-links.ps1')
. (Join-Path $PSScriptRoot '..\..\spec_catalog\_block-funnel.ps1')
if (-not (Test-SzaFunction Get-OpenQuizItemSources)) {
    . (Join-Path $PSScriptRoot '..\..\spec_catalog\_quiz-questions.ps1')
}
if (-not (Test-SzaFunction Read-PqNight)) {
    . (Join-Path $PSScriptRoot 'night.ps1')
}


# The five kinds of what waits for the owner, in the order they print. `clear` is the command that clears the kind.
$script:PqInboxKinds = [ordered]@{
    questions = @{ status = 'BlockQuestions';    clear = '/spec-quiz <key>:<id> (type in assistant chat, not PowerShell)' }
    tests     = @{ status = 'BlockNeedUserTest'; clear = '/spec-to-audit <key>:<id> (type in assistant chat - Sweep mode, run the recorded manual check)' }
    outside   = @{ status = 'BlockExternal';     clear = 'the outside party named in the note (re-check store/PR waits with spec_catalog/check-external-blocks.ps1 -AllRepos)' }
    chain     = @{ status = 'BlockByOtherTask';  clear = 'pq release <root>, or the root''s own status moves' }
    unbuilt   = @{ status = 'Implemented';       clear = '/spec-to-audit <key>:<id> (type in assistant chat - audit to Verified)' }
}

# Null-safe property read: ledger rows leave most keys out, and StrictMode throws on a missing one.
function Get-PqRowProp($Object, [string] $Name, $Default = $null) {
    if ($null -eq $Object) { return $Default }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p -or $null -eq $p.Value) { return $Default }
    return $p.Value
}

# Every row of one project's ledger, as it stands. A line that is not a JSON object is skipped, never thrown: a
# half-written last line must not hide the rest.
function Read-PqLedgerRows([string] $RepoPath, [string[]]$Status) {
    # Thousands of rows: a field is a plain member (absent reads $null only with strict mode off, which holds for this
    # function alone), never a Get-PqRowProp call.
    Set-StrictMode -Off
    $paths = Get-PqRepoPaths -RepoPath $RepoPath
    if (-not [IO.File]::Exists($paths.Ledger)) { return @() } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
    $text = Get-SzaFileDoText -Path $paths.Ledger
    $rows = [Collections.Generic.List[object]]::new()
    $statusPattern = if ($Status) { [regex]::new('"(?:' + (($Status | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')"') }
    foreach ($raw in $text.TrimStart([char]0xFEFF).Split("`n")) {
        if ($statusPattern -and -not ($statusPattern.IsMatch($raw) -or $raw.Contains('\u'))) { continue }
        $line = $raw.Trim()
        if ($line.Length -eq 0) { continue }
        try { $row = ConvertFrom-Json -InputObject $line -DateKind String -NoEnumerate } catch { continue }
        if ($row -isnot [Management.Automation.PSCustomObject]) { continue }
        if ($row.PSObject.Properties['id'] -isnot [Management.Automation.PSPropertyInfo]) { continue }
        $rowStatus = [string]$row.status
        if ($Status -and $Status -cnotcontains $rowStatus) { continue }
        $note = [string]$row.statusNote
        if ($note) { $note = [regex]::Replace($note, '\s*[\r\n]+\s*', ' ') }
        # TASK-FLOW 0.37: the old ids a prefix migration replaced (CANONR-0195 G4).
        $former = [string[]]@()
        if ($null -ne $row.formerIds) { $former = [string[]]@(foreach ($f in @($row.formerIds)) { if ($f) { [string]$f } }) }
        $rows.Add([pscustomobject]@{
            Root     = $paths.Root
            Id       = [string]$row.id
            Name     = [string]$row.name
            Status   = $rowStatus
            Priority = [int]$row.priority
            Updated  = [string]$row.updated
            File     = [string]$row.file
            Note     = $note
            FormerIds = $former
        })
    }
    return $rows.ToArray()
}

# One repository's rows from the shared snapshot (-Snapshots of Get-PqInboxRows), in Get-PqInboxRows' row shape.
function Add-PqSnapshotInboxRows {
    param($Repo, [hashtable] $Snapshots, [Collections.Generic.HashSet[string]] $Wanted, $Rows)
    Set-StrictMode -Off
    $key = [string]$Repo.key
    $paths = Get-PqRepoPaths -RepoPath ([string]$Repo.path)
    $snap = Get-PqLedgerSnapshot -Paths $paths -SkipArchive
    if (-not $snap.complete) { throw ($snap.errors -join '; ') }
    # The keys Get-PqXrepoTicket reads: the snapshot, and the archive it merges on the first miss.
    $Snapshots[$key] = $snap
    $Snapshots["archive|$key"] = $paths.Archive
    $notes = $snap.statusNotes
    $root = $paths.Root
    foreach ($t in $snap.tickets.Values) {
        $status = [string]$t.status
        if ($Wanted -and -not $Wanted.Contains($status)) { continue }
        $id = [string]$t.id
        $note = ''
        if ($notes.TryGetValue($id, [ref]$note)) { $note = [regex]::Replace($note, '\s*[\r\n]+\s*', ' ') } else { $note = '' }
        $Rows.Add([pscustomobject]@{
                repo = $key; id = $id; name = [string]$t.name; status = $status; priority = [int]$t.priority
                updated = [string]$t.updated; file = [string]$t.file; note = $note; root = $root
            })
    }
}

# Every registered repository's rows, read-only. $Registry is the registry with defaults applied.
function Get-PqInboxRows($Registry, [switch]$WaitingOnly, [hashtable]$Snapshots = $null) {
    $rows = [Collections.Generic.List[object]]::new()
    $skipped = [Collections.Generic.List[string]]::new()
    $status = if ($WaitingOnly) { [string[]]@($script:PqInboxKinds.Values | ForEach-Object { $_.status }) }
    # One batched existence check and read of every ledger; Read-PqLedgerRows then answers from the cache.
    $repoList = @($Registry.repos)
    $repoExists = if ($repoList.Count -gt 0) {
        @(Test-SzaFileDoPaths -Path ([object[]]@($repoList | ForEach-Object { [string]$_.path })) -PathType Container)
    } else { @() }
    Add-SzaFileDoTextCache -Path @(for ($i = 0; $i -lt $repoList.Count; $i++) {
            if ($repoExists[$i]) {
                try { $ledger = (Get-PqRepoPaths -RepoPath ([string]$repoList[$i].path)).Ledger } catch { continue }
                if ([IO.File]::Exists($ledger)) { $ledger } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
            }
        })
    for ($i = 0; $i -lt $repoList.Count; $i++) {
        $r = $repoList[$i]
        $key = [string]$r.key
        if (-not $repoExists[$i]) { $skipped.Add("$key - folder missing"); continue }
        try {
            if ($null -ne $Snapshots) {
                $wanted = if ($status) { [Collections.Generic.HashSet[string]]::new([string[]]$status, [StringComparer]::Ordinal) }
                Add-PqSnapshotInboxRows -Repo $r -Snapshots $Snapshots -Wanted $wanted -Rows $rows
                continue
            }
            foreach ($row in @(Read-PqLedgerRows -RepoPath ([string]$r.path) -Status $status)) {
                $rows.Add([pscustomobject]@{
                    repo = $key; id = $row.Id; name = $row.Name; status = $row.Status; priority = $row.Priority
                    updated = $row.Updated; file = $row.File; note = $row.Note; root = $row.Root
                })
            }
        }
        catch { $skipped.Add("$key - $($_.Exception.Message)") }
    }
    return @{ rows = $rows.ToArray(); skipped = $skipped.ToArray() }
}

# Age in whole seconds as Nd / Nh / Nm; $null reads as 'unknown'.
function ConvertTo-PqInboxAgeText($Seconds) {
    if ($null -eq $Seconds) { return 'unknown' }
    if ($Seconds -ge 86400) { return '{0}d' -f [Math]::Floor($Seconds / 86400) }
    if ($Seconds -ge 3600) { return '{0}h' -f [Math]::Floor($Seconds / 3600) }
    return '{0}m' -f [Math]::Floor($Seconds / 60)
}

# Age of a ledger row from its `updated` (a local wall-clock time) to now: @{ seconds; text }.
function Get-PqInboxAge([string] $Updated) {
    $from = ConvertFrom-PqLocalTime $Updated
    $seconds = $null
    if ($null -ne $from) { $seconds = [long][Math]::Max(0, [Math]::Floor(([DateTimeOffset]::Now - $from).TotalSeconds)) }
    return @{ seconds = $seconds; text = (ConvertTo-PqInboxAgeText $seconds) }
}

function ConvertTo-PqInboxTicket($Row) {
    $age = Get-PqInboxAge $Row.updated
    return [pscustomobject][ordered]@{
        repo = $Row.repo; id = $Row.id; status = $Row.status; priority = $Row.priority; updated = $Row.updated
        ageSeconds = $age.seconds; age = $age.text; name = $Row.name; file = $Row.file; note = $Row.note
    }
}

# Whether a BlockQuestions row carries an open APPROVE: item (matching brief.ps1's Pending approvals count).
function Test-PqRowHasOpenApproval($Row) {
    if ($null -eq $Row -or [string]$Row.status -cne 'BlockQuestions') { return $false }
    $note = [string](Get-PqRowProp $Row 'note' '')
    $updated = [string](Get-PqRowProp $Row 'updated' '')
    $lines = @()
    $root = [string](Get-PqRowProp $Row 'root' '')
    $fileRel = [string](Get-PqRowProp $Row 'file' '')
    if ($root -and $fileRel) {
        try {
            $full = Resolve-PqRepoPathValue $root $fileRel
            if ($full -and [IO.File]::Exists($full)) { $lines = @(Get-SzaFileDoTextLines -Path $full) } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
        }
        catch { }
    }
    $src = Get-OpenQuizItemSources -Note $note -Updated $updated -Lines $lines -IncludeCurrentBlock
    return ((@($src.noteApprovals).Count + @($src.ownerApprovals).Count + @($src.blockApprovals).Count) -gt 0)
}

# The five counts, as the status line of pq status prints them, plus approvals (a subset of questions).
function Get-PqInboxCounts($Rows) {
    $counts = [ordered]@{}
    foreach ($label in $script:PqInboxKinds.Keys) { $counts[$label] = 0 }
    $approvals = 0
    # The specs Test-PqRowHasOpenApproval opens, read with one call (CANONR-0818).
    if (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache') {
        Add-SzaFileDoTextCache -Path @(foreach ($row in @($Rows)) {
                if ($null -eq $row -or [string]$row.status -cne 'BlockQuestions') { continue }
                $root = [string](Get-PqRowProp $row 'root' '')
                $fileRel = [string](Get-PqRowProp $row 'file' '')
                if ($root -and $fileRel) { try { Resolve-PqRepoPathValue $root $fileRel } catch { } }
            })
    }
    $labelOf = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($label in $script:PqInboxKinds.Keys) { $labelOf[[string]$script:PqInboxKinds[$label].status] = $label }
    $label = ''
    foreach ($row in @($Rows)) {
        if (-not $labelOf.TryGetValue([string]$row.status, [ref]$label)) { continue }
        $counts[$label]++
        if ($label -ceq 'questions' -and (Test-PqRowHasOpenApproval $row)) { $approvals++ }
    }
    $counts['approvals'] = $approvals
    return $counts
}

# The repository's ticket-id regex fragment (current pattern plus legacyTicketIdPatterns, without ^ / $ anchors),
# cached per walk so .sza-profile.json is read once per repository.
function Get-PqRepoTicketIdFragment($Repo, [hashtable]$Cache = $null) {
    $key = [string]$Repo.key
    $ck = "frag|$key"
    if ($null -ne $Cache -and $Cache.ContainsKey($ck)) { return $Cache[$ck] }
    $pattern = [string]$script:PqRepoDefaults.grammar.ticketIdPattern
    $patterns = [Collections.Generic.List[string]]::new()
    $profileFile = Join-Path ([string]$Repo.path) '.sza-profile.json'
    $valid = $true
    if (Test-SzaFileDoPath -Path $profileFile -PathType Leaf -DotNet) {
        try {
            $profile = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $profileFile) -DateKind String -NoEnumerate
            $grammar = Get-PqLwField $profile 'grammar'
            $configured = Get-PqLwText $grammar 'ticketIdPattern'
            if ($configured) { $pattern = $configured }
            # -NoEnumerate keeps the JSON array as one element: the pipeline unrolls it.
            foreach ($lp in @(Get-PqLwField $grammar 'legacyTicketIdPatterns' | ForEach-Object { $_ })) {
                if ($lp -is [string] -and $lp) { $patterns.Add($lp) }
            }
        } catch { $valid = $false }
    }
    $frag = $null
    if ($valid) {
        $patterns.Insert(0, $pattern)
        $cores = @($patterns | ForEach-Object { (([string]$_ -replace '^\^', '') -replace '\$$', '') } | Where-Object { $_ } | Select-Object -Unique)
        if ($cores.Count -gt 0) {
            $candidate = if ($cores.Count -eq 1) { $cores[0] } else { '(?:' + (@($cores | ForEach-Object { "(?:$_)" }) -join '|') + ')' }
            try {
                $null = [regex]::new($candidate, [Text.RegularExpressions.RegexOptions]::IgnoreCase)
                $frag = $candidate
            } catch { $frag = $null }
        }
    }
    if ($null -ne $Cache) { $Cache[$ck] = $frag }
    return $frag
}

# Whether the ticket $Blocker (Get-PqXrepoTicket's result, named $Id) releases the waiting ticket whose spec is $Spec -
# the picker's release test.
function Test-PqInboxReleased($Blocker, [string] $Id, [string] $Spec, $Snaps) {
    $waitFor = & $script:PqStatusSets { param($x) Get-SpecWaitFor -SpecText $x } $Spec
    $published = if ($waitFor -ceq 'published') { Test-PqXrepoPublished $Blocker.root $Blocker.id $Snaps } else { $false }
    return [bool](& $script:PqStatusSets { param($s, $i, $f, $w, $p) Test-BlockerReleased -Status $s -Id $i -File $f -WaitFor $w -Published $p } $Blocker.status $Id $Blocker.file $waitFor $published)
}

# The unreleased local (same-repository) blockers of a ticket as "key:id" - read through the picker's own
# Get-BlockerLinks (**Depends on:**, ## 10. and statusNote, ignoring quoted examples; CANONR-0243). A blocker that
# cannot be read holds, like xrepo.ps1's 'unreadable'.
function Get-PqInboxLocalBlockers($ByKey, $Snaps, [string] $RepoKey, [string] $Id, $Ticket, [string] $Spec) {
    $note = [string]$Ticket.statusNote
    if (-not $Spec.Trim() -and -not $note.Trim()) { return }
    $fragment = Get-PqRepoTicketIdFragment $ByKey[$RepoKey] $Snaps
    if (-not $fragment) { return }
    foreach ($val in @(Get-BlockerLinks -SpecText $Spec -StatusNote $note -SelfId $Id -TicketIdFragment $fragment)) {
        if (-not $val -or $val -ceq $Id) { continue }
        $b = Get-PqXrepoTicket $ByKey[$RepoKey] $val $Snaps
        # The ticket's own id when it was read, so one named by a former id (TASK-FLOW 0.37) is still one node.
        if ($null -eq $b) { "$RepoKey`:$val" }
        elseif (-not (Test-PqInboxReleased $b $val $Spec $Snaps)) {
            $bid = if ($b -is [Collections.IDictionary]) {
                if ($b.Contains('id') -and $b['id']) { [string]$b['id'] } else { $val }
            } elseif ($b.PSObject.Properties['id'] -and $b.id) { [string]$b.id } else { $val }
            "$RepoKey`:$bid"
        }
    }
}

# The first local blocker of the ticket whose blocker is not released, as "key:id", else $null.
function Get-PqInboxLocalHold($ByKey, $Snaps, [string] $RepoKey, [string] $Id) {
    if ($null -eq (Get-Variable -Name PqStatusSets -Scope Script -ErrorAction Ignore)) { return $null }
    if (-not $ByKey.ContainsKey($RepoKey)) { return $null }
    $t = Get-PqXrepoTicket $ByKey[$RepoKey] $Id $Snaps
    if ($null -eq $t) { return $null }
    return (Get-PqInboxLocalBlockers $ByKey $Snaps $RepoKey $Id $t ([string](Read-PqSpecText $t.file)) | Select-Object -First 1)
}

# The graph of unreleased blockers reached from the BlockByOtherTask rows, local and qualified, every one of a ticket
# and not only the first: @{ edges (node -> blockers); states (node -> status) }.
function Get-PqBlockGraph($ByKey, $Snaps, $Rows) {
    $edges = [Collections.Generic.Dictionary[string, string[]]]::new([StringComparer]::Ordinal)
    $states = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    $queue = [Collections.Generic.Queue[string]]::new()
    foreach ($row in @($Rows)) { if ($row.status -ceq 'BlockByOtherTask') { $queue.Enqueue("$($row.repo):$($row.id)") } }
    while ($queue.Count -gt 0) {
        $node = $queue.Dequeue()
        if ($edges.ContainsKey($node)) { continue }
        $edges[$node] = [string[]]@()
        $k, $i = $node -split ':', 2
        if (-not $ByKey.ContainsKey($k)) { continue }
        $t = Get-PqXrepoTicket $ByKey[$k] $i $Snaps
        if ($null -eq $t) { continue }
        $states[$node] = [string]$t.status
        $spec = [string](Get-PqXrepoSpecText $t.file $Snaps)
        $next = [Collections.Generic.List[string]]::new()
        foreach ($pair in @(Get-PqInboxLocalBlockers $ByKey $Snaps $k $i $t $spec)) { $next.Add($pair) }
        foreach ($pair in @(Get-PqXrepoBlockers $spec $t.statusNote)) {
            if ($pair -ceq $node) { continue }
            $bKey, $bId = $pair -split ':', 2
            $b = if ($ByKey.ContainsKey($bKey)) { Get-PqXrepoTicket $ByKey[$bKey] $bId $Snaps } else { $null }
            if ($null -eq $b) { $next.Add($pair) }
            elseif (-not (Test-PqInboxReleased $b $bId $spec $Snaps)) { $next.Add("$bKey`:$($b.id)") }
        }
        $edges[$node] = [string[]]@($next | Select-Object -Unique)
        foreach ($n in $edges[$node]) { $queue.Enqueue($n) }
    }
    return @{ edges = $edges; states = $states }
}

# The blockers no robot will take, over the rows of every ledger.
function Get-PqHeldBlockers {
    param([Parameter(Mandatory)]$Registry, $Rows, $QueueHeld, [hashtable] $Snapshots = $null)
    $snaps = if ($null -ne $Snapshots) { $Snapshots } else { @{} }
    $byKey = @{}
    foreach ($r in @($Registry.repos)) { $byKey[[string]$r.key] = $r }
    $graph = Get-PqBlockGraph $byKey $snaps $Rows
    return @(Get-BlockHeld $graph.edges @($Registry.repos) $QueueHeld $graph.states)
}

# The chain root of one BlockByOtherTask ticket: follow the spec's Blocker: tokens while the blocker holds (the
# picker's release test via xrepo.ps1), at most ten hops. -> @{ pair; state; why }.
function Get-PqInboxChainRoot($Registry, $ByKey, $Snaps, [string] $RepoKey, [string] $Id) {
    $at = "$RepoKey`:$Id"
    $visited = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $state = 'root'
    $why = $null
    for ($hop = 0; $hop -lt 10; $hop++) {
        if (-not $visited.Add($at)) { return @{ pair = $at; state = 'cycle'; why = 'the blockers form a cycle' } }
        $k, $i = $at -split ':', 2
        if (-not $ByKey.ContainsKey($k)) { return @{ pair = $at; state = 'unknownKey'; why = "no registered repository '$k'" } }
        $block = $null
        try { $block = Get-PqXrepoBlock -Registry $Registry -RepoKey $k -TicketId $i -Snapshots $Snaps } catch { $block = $null }
        $next = $null
        if ($null -ne $block) { $next = [string]$block.blocker; $state = [string]$block.state; $why = [string]$block.why }
        else {
            $local = Get-PqInboxLocalHold $ByKey $Snaps $k $i
            if ($null -ne $local) { $next = $local; $state = 'open'; $why = 'a local Blocker: token holds' }
        }
        if ($null -eq $next) { return @{ pair = $at; state = $state; why = $why } }
        $at = $next
    }
    return @{ pair = $at; state = 'cycle'; why = 'the blocker chain is longer than ten hops' }
}

# The root of the chain behind a ticket the dispatcher refused for an open blocker - the same walk the inbox prints, used
# by the lift of Get-PqRank (-HeadLift; TASK-FLOW 0.38 section 16). -> $null when there is nothing to lift: the refusal is
# not an open blocker, the chain cycles, names an unknown key or ends in a ticket that cannot be read. Else
# @{ repo; id; status; why }, with why 'status' when the root stands in a status no robot works (Block*, Verified,
# Archived: the picker would not offer it, so it is not asked) and '' otherwise. -Memo is shared across one walk and keyed
# by the refusal's blocker, so many tickets behind one blocker cost one chain walk. It never throws: a failed walk is no lift.
function Get-PqLiftTarget {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)]$Refusal, [hashtable] $Memo = $null, [hashtable] $Snapshots = $null)
    if ($null -eq $Refusal -or [string]$Refusal['state'] -cne 'open') { return $null }
    $blocker = [string]$Refusal['blocker']
    if (-not $blocker.Contains(':')) { return $null }
    if ($null -ne $Memo -and $Memo.ContainsKey($blocker)) { return $Memo[$blocker] }
    $snaps = if ($null -ne $Snapshots) { $Snapshots } else { @{} }
    $target = $null
    try {
        $byKey = @{}
        foreach ($r in @($Registry.repos)) { $byKey[[string]$r.key] = $r }
        $bKey, $bId = $blocker -split ':', 2
        $root = Get-PqInboxChainRoot $Registry $byKey $snaps $bKey $bId
        if ([string]$root.state -cnotin @('cycle', 'unknownKey', 'unreadable')) {
            $rKey, $rId = ([string]$root.pair) -split ':', 2
            if ($byKey.ContainsKey($rKey)) {
                $t = Get-PqXrepoTicket $byKey[$rKey] $rId $snaps
                if ($null -ne $t) {
                    $st = [string]$t.status
                    # A root's own blockers are released (the walk stopped there), and rule 18 as amended by 0.42 offers a
                    # BlockByOtherTask ticket once they are; every other Block* status, Verified and Archived stay refused
                    # (CANONR-0196 O2: the later amendment over 0.38 section 16 B).
                    $why = if (($st -like 'Block*' -and $st -cne 'BlockByOtherTask') -or $st -ceq 'Verified' -or $st -ceq 'Archived') { 'status' } else { '' }
                    $target = @{ repo = $rKey; id = $rId; status = $st; why = $why }
                }
            }
        }
    }
    catch { $target = $null }
    if ($null -ne $Memo) { $Memo[$blocker] = $target }
    return $target
}

# -Held: the set of "key:id" rows held in PORTFOLIO_QUEUE.md (may be $null).
# -Compact: keep only owner question tickets and chain roots alongside the counts.
function Get-PqInbox {
    param([Parameter(Mandatory)]$Registry, $Held, [switch]$Compact, $QueueHeld)
    if (Test-Path -LiteralPath 'Function:\Add-PqRepoStateCache') { Add-PqRepoStateCache $Registry }
    $gathered = Get-PqInboxRows $Registry
    $rows = @($gathered.rows)
    $byPair = @{}
    foreach ($row in $rows) { $byPair["$($row.repo):$($row.id)"] = $row }
    $byKey = @{}
    foreach ($r in @($Registry.repos)) { $byKey[[string]$r.key] = $r }

    $redNightPairs = $null
    if (-not $Compact) {
        $redNightPairs = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        try {
            $nightDoc = Read-PqNight
            if ($null -ne $nightDoc -and $null -ne $nightDoc['rows']) {
                foreach ($nk in $nightDoc['rows'].Keys) {
                    $nr = $nightDoc['rows'][$nk]
                    if ($null -eq $nr -or $nr -isnot [Collections.IDictionary]) { continue }
                    $isRed = ([string]$nr['state'] -ceq 'red' -or -not [string]::IsNullOrWhiteSpace([string]$nr['redSince']))
                    $ntid = [string]$nr['ticket']
                    if ($isRed -and -not [string]::IsNullOrWhiteSpace($ntid)) {
                        $null = $redNightPairs.Add("${nk}:${ntid}")
                    }
                }
            }
        }
        catch { }
    }

    $kinds = [ordered]@{}
    $chainRows = @($rows | Where-Object { $_.status -ceq 'BlockByOtherTask' })
    foreach ($label in $script:PqInboxKinds.Keys) {
        if ($Compact -and $label -cnotin @('questions', 'chain')) { continue }
        $status = $script:PqInboxKinds[$label].status
        $mine = @(if ($label -ceq 'chain') {
            if (-not $Compact) { $chainRows }
        }
        else { $rows | Where-Object { $_.status -ceq $status } })
        $tickets = @($mine | ForEach-Object { ConvertTo-PqInboxTicket $_ } | Sort-Object -Property @{ Expression = { -($_.ageSeconds ?? [long]::MaxValue) } }, 'repo', 'id')
        if ($label -ceq 'unbuilt' -and $null -ne $redNightPairs -and $redNightPairs.Count -gt 0) {
            foreach ($t in $tickets) {
                if ($redNightPairs.Contains("$($t.repo):$($t.id)")) {
                    Add-Member -InputObject $t -NotePropertyName 'awaitingNightRun' -NotePropertyValue $true -Force
                }
            }
        }
        $oldest = $null
        foreach ($t in $tickets) { if ($null -ne $t.ageSeconds -and ($null -eq $oldest -or $t.ageSeconds -gt $oldest)) { $oldest = $t.ageSeconds } }
        $kinds[$label] = [ordered]@{
            label = $label; status = $status; clear = $script:PqInboxKinds[$label].clear
            count = $tickets.Count; oldestSeconds = $oldest
            oldestAge = $(if ($null -eq $oldest) { 'none' } else { (ConvertTo-PqInboxAgeText $oldest) })
            tickets = $tickets; roots = @()
        }
    }

    $snaps = @{}
    $heldBlockers = @()
    $behind = $null
    # -Compact (pq brief) prints neither report, so it does not pay for the full graph.
    if ($chainRows.Count -gt 0 -and -not $Compact -and $null -ne (Get-Variable -Name PqStatusSets -Scope Script -ErrorAction Ignore)) {
        $graph = Get-PqBlockGraph $byKey $snaps $chainRows
        $behind = Get-BlockBehind $graph.edges
        $heldBlockers = @(Get-BlockHeld $graph.edges @($Registry.repos) $QueueHeld $graph.states)
    }
    # Chain roots: every BlockByOtherTask ticket walks to its root; the root line says how many it frees.
    if ($chainRows.Count -gt 0) {
        $groups = [ordered]@{}
        $selfRoot = @{}
        foreach ($row in $chainRows) {
            $root = Get-PqInboxChainRoot $Registry $byKey $snaps $row.repo $row.id
            $pair = $root.pair
            if (-not $groups.Contains($pair)) {
                $groups[$pair] = [Collections.Generic.List[object]]::new()
                $selfRoot[$pair] = $root
            }
            $groups[$pair].Add($row)
        }
        $roots = [Collections.Generic.List[object]]::new()
        $loose = [Collections.Generic.List[object]]::new()
        foreach ($pair in $groups.Keys) {
            $members = @($groups[$pair])
            $root = $selfRoot[$pair]
            $rPair = $pair -split ':', 2
            $rRow = if ($byPair.ContainsKey($pair)) { $byPair[$pair] } else { $null }
            $rAge = if ($null -ne $rRow) { Get-PqInboxAge $rRow.updated } else { @{ seconds = $null; text = 'unknown' } }
            $isSelf = ($members.Count -eq 1 -and $root.state -ceq 'root' -and "$($members[0].repo):$($members[0].id)" -ceq $pair)
            if ($isSelf) { $loose.Add($members[0]); continue }
            $note = if ($null -ne $rRow) { $rRow.note } else { '' }
            $roots.Add([pscustomobject][ordered]@{
                pair = $pair; repo = $rPair[0]; id = $rPair[1]
                status = $(if ($null -ne $rRow) { $rRow.status } else { $null })
                note = $note; held = ($null -ne $Held -and $Held.Contains($pair))
                state = $root.state; why = $root.why
                frees = @($members | ForEach-Object { "$($_.repo):$($_.id)" })
                freesCount = $members.Count
                otherProjects = $(if ($null -ne $behind -and $behind.ContainsKey($pair)) { $behind[$pair].otherProjects } else { 0 })
                ageSeconds = $rAge.seconds; age = $rAge.text
            })
        }
        $kinds['chain']['roots'] = @($roots | Sort-Object -Property @{ Expression = { -$_.freesCount } }, 'pair')
        # The BlockByOtherTask tickets whose every blocker is released (or unreadable) wait on nothing foreign: they
        # print as ordinary ticket lines, the note says why they are still blocked.
        if (-not $Compact) {
            $kinds['chain']['tickets'] = @($loose | ForEach-Object { ConvertTo-PqInboxTicket $_ } | Sort-Object -Property @{ Expression = { -($_.ageSeconds ?? [long]::MaxValue) } }, 'repo', 'id')
        }
    }

    $counts = Get-PqInboxCounts $rows
    $kinds['chain']['count'] = $counts.chain
    $kinds['questions']['approvals'] = [int]$counts.approvals
    $total = 0
    foreach ($label in $script:PqInboxKinds.Keys) { $total += [int]$counts[$label] }
    $projects = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($row in $rows) { $null = $projects.Add($row.repo) }
    return [ordered]@{
        total = $total
        projects = $projects.Count
        skipped = $gathered.skipped
        counts = $counts
        kinds = $kinds
        heldBlockers = $heldBlockers
    }
}

# The portfolio queue adds holds on chain roots and idle-run holds on active tickets.
function Get-PqInboxReport($Registry, [string]$QueuePath, [switch]$Compact) {
    $held = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $queueHeld = @()
    try {
        if (Test-SzaFileDoPath -Path $QueuePath -PathType Leaf -DotNet) {
            $keys = @($Registry.repos | ForEach-Object { [string]$_.key })
            $queue = Read-PqQueueFile -Path $QueuePath -KnownRepos $keys
            $queueHeld = @($queue.held)
            foreach ($row in $queueHeld) {
                if ($row.id) { $null = $held.Add("$($row.repo):$($row.id)") }
            }
        }
    }
    catch { }
    $inbox = Get-PqInbox -Registry $Registry -Held $held -Compact:$Compact -QueueHeld $queueHeld
    $idleRows = @()
    try { $idleRows = @(Get-PqQueueIdleRows $QueuePath) } catch { }
    $oldest = $null
    $tickets = @(foreach ($row in $idleRows) {
        $age = $null
        $at = [DateTime]::MinValue
        if ($row.changed -and [DateTime]::TryParseExact([string]$row.changed, 'yy-MM-dd HH:mm',
                [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$at)) {
            $age = [long][Math]::Max(0, [Math]::Floor(([DateTime]::Now - $at).TotalSeconds))
            if ($null -eq $oldest -or $age -gt $oldest) { $oldest = $age }
        }
        [ordered]@{ repo = $row.repo; id = $row.id; idle = $row.idle; outcome = $row.outcome; ageSeconds = $age; age = (ConvertTo-PqInboxAgeText $age) }
    })
    $inbox['stalled'] = [ordered]@{
        label = 'stalled'; count = $tickets.Count; oldestSeconds = $oldest
        oldestAge = $(if ($null -eq $oldest) { 'none' } else { ConvertTo-PqInboxAgeText $oldest })
        clear = '/sa <key>:<id> (type in assistant chat, not PowerShell; pq start -Ticket does not pass the idle-run hold)'
        tickets = $tickets
    }
    return $inbox
}
