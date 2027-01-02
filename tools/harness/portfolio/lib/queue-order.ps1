# The dependency order of the portfolio queue file (TASK-FLOW 0.68 section 44 item D; canon ticket CANONR-0521).
#
# Dot-source this file after queue-file.ps1, xrepo.ps1 and inbox.ps1 (pq.ps1 does); it defines functions only, sets no
# preference and prints nothing. State: the reuse store only.
#
#   Test-PqReleaseSlug -Slug <text>
#       $true when the slug names release, publish or publication and none of gate, walk, check, verify, test, audit.
#   Test-PqPinnedRowText -Text <line>
#       $true when the line carries the comment '# pin' that pq pin writes (item F).
#   Get-PqQueueDependencies -Registry -Keys <"repo:id"[]> [-Snapshots <hashtable>] [-NoFinishing]
#       @{ edges = @{ "repo:id" (waiting) -> string[] "repo:id" (blockers) }; unreadable = string[]; blocked = string[] }.
#       An edge counts only when the blocker is one of -Keys and not released by the picker's release test; tokens are the
#       qualified and local `Blocker:` tokens and the `**Depends on:**` line of the spec file and the statusNote (rules 9
#       and 52). A former id resolves to its row through the ticket's spec file. blocked: the keys with any unreleased
#       blocker (a row or not) and those in BlockQuestions or BlockExternal. finishing: the release preparation context
#       (rule 57), or $null with -NoFinishing - a caller that reads only the edges must not pay for it. What a row waits on
#       is stored per repository (rank-projection-cache.ps1) and reused while that repository and every repository of
#       its blockers are unchanged (CANONR-1336); an unreadable row is never stored.
#   Get-PqDependencyOrder -Rows <@{ key; repo; kind; pinned; release; [repoOrder]; [blocked] }[] in reader order> -Edges
#       pure (a pin passes to the pinned row's blockers, 0.84): @{ order = int[] (indexes into -Rows); bands = int[] (per order place); weights = @{ key -> n };
#       cycles = string[]; violations = n }. Item D, one list across projects: band 0 pinned rows in their order; band 1
#       blockers that wait on nothing, the heavier first, then by project (repoOrder); band 2 ready rows by project,
#       inside one the release rows (after the project's ready rows) and then the head rows last; band 3 waiting rows by
#       project. Never a row above one it waits on; ties keep the current order, so the order is a fixed point. Edges
#       inside a cycle are ignored. weights count real waits only.
#   Sort-PqQueueByDependency -Path -Edges [-RepoOrder <key -> n>] [-Blocked <keys>] [-Log] [-BeforeRename]
#       rewrites the active part as one package '1' in that order, a blank line between two bands, then the comment-only
#       and unparsable lines; the hold part is not touched. @{ ok; changed; moved; cycles; violations; error; message;
#       hash }.
#   Invoke-PqDependencyArrange -Path -Registry [-Log]
#       reads the file, the graph of its ticket rows and the project order (registry rank, then registry order) and
#       writes the order: Sort-PqQueueByDependency's result plus unreadable and edges (counts).

$script:PqReleaseWords = [Collections.Generic.HashSet[string]]::new([string[]]@('release', 'releases', 'publish', 'publication'), [StringComparer]::OrdinalIgnoreCase)
$script:PqNotReleaseWords = [Collections.Generic.HashSet[string]]::new([string[]]@('gate', 'gates', 'walk', 'walks', 'check', 'checks', 'verify', 'verification', 'test', 'tests', 'audit', 'audits'), [StringComparer]::OrdinalIgnoreCase)
$script:PqPinComment = [regex]::new('(?:^|\s)#\s*pin\b', [Text.RegularExpressions.RegexOptions]::CultureInvariant)
if (-not (Test-Path -LiteralPath 'Function:\Test-SzaFileDoPath')) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')
}
if (-not (Test-Path -LiteralPath 'Function:\Read-ReleasePrepState')) {
    $rpLibPath = Join-Path $PSScriptRoot '..\..\spec_catalog\_release-prep.ps1'
    if (Test-SzaFileDoPath -Path $rpLibPath -PathType Leaf) { . $rpLibPath }
}
if (-not (Test-Path -LiteralPath 'Function:\Get-PqRepoTicketIdFragment')) {
    $inboxLibPath = Join-Path $PSScriptRoot 'inbox.ps1'
    if (Test-SzaFileDoPath -Path $inboxLibPath -PathType Leaf) { . $inboxLibPath }
}

function Test-PqReleaseSlug([string]$Slug) {
    if (-not $Slug) { return $false }
    $words = @($Slug -split '[-_\s]+' | Where-Object { $_ })
    $named = $false
    foreach ($w in $words) {
        if ($script:PqNotReleaseWords.Contains($w)) { return $false }
        if ($script:PqReleaseWords.Contains($w)) { $named = $true }
    }
    return $named
}

function Test-PqPinnedRowText([string]$Text) {
    if (-not $Text) { return $false }
    return $script:PqPinComment.IsMatch($Text)
}

# The slug of a queue row's first token ('repo:ID_slug' -> 'slug'), or ''.
function Get-PqQueueRowSlug([string]$Line) {
    $body = $Line.Trim()
    if (-not $body) { return '' }
    $token = ($body -split '\s+', 2)[0]
    $colon = $token.IndexOf(':')
    if ($colon -lt 0) { return '' }
    $rest = $token.Substring($colon + 1)
    $u = $rest.IndexOf('_')
    if ($u -lt 0) { return '' }
    return $rest.Substring($u + 1)
}

function Get-PqFinishingContext {
    param(
        [Parameter(Mandatory)]$Registry,
        [AllowNull()][hashtable]$Edges = @{},
        [AllowNull()][hashtable]$Snapshots = $null
    )
    $repos = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $buckets = @{}
    $chainByRepo = @{}
    $newEpicsByRepo = @{}
    if (-not (Test-Path -LiteralPath 'Function:\Read-ReleasePrepState') -or -not (Test-Path -LiteralPath 'Function:\Get-ReleasePrepFinishingMap')) {
        return @{ repos = $repos; buckets = $buckets; chainByRepo = $chainByRepo; newEpicsByRepo = $newEpicsByRepo }
    }
    $snaps = if ($null -ne $Snapshots) { $Snapshots } else { @{} }
    foreach ($r in @($Registry.repos)) {
        $rk = [string](Get-PqValue $r 'key' '')
        $rp = [string](Get-PqValue $r 'path' '')
        if (-not $rk -or -not $rp) { continue }
        $paths = $null
        try { $paths = Get-PqRepoPaths -RepoPath $rp } catch { continue }
        $state = Read-ReleasePrepState -SpecsDir $paths.SpecsDir
        if (-not $state.open) { continue }
        $null = $repos.Add($rk)
        $extIds = [Collections.Generic.List[string]]::new()
        $extraEdges = @{}
        if ($null -ne $Edges) {
            foreach ($wk in @($Edges.Keys)) {
                $wRepo, $wId = ([string]$wk) -split ':', 2
                foreach ($bk in @($Edges[$wk])) {
                    $bRepo, $bId = ([string]$bk) -split ':', 2
                    if ($bRepo -cne $rk -or -not $bId) { continue }
                    if ($wRepo -cne $rk) {
                        if (-not $extIds.Contains($bId)) { $extIds.Add($bId) }
                    }
                    elseif ($wId) {
                        if (-not $extraEdges.ContainsKey($wId)) { $extraEdges[$wId] = [Collections.Generic.List[string]]::new() }
                        if (-not $extraEdges[$wId].Contains($bId)) { $extraEdges[$wId].Add($bId) }
                    }
                }
            }
        }
        if (Test-Path -LiteralPath 'Function:\Get-ReleasePrepExternalBlockerIds') {
            $pqRootForExt = if (Test-Path -LiteralPath 'Function:\Get-PqRoot') { Get-PqRoot } else { '' }
            foreach ($eid in @(Get-ReleasePrepExternalBlockerIds -ProjectRoot $rp -PortfolioRoot $pqRootForExt -Repos @($Registry.repos))) {
                if ($eid -and -not $extIds.Contains($eid)) { $extIds.Add($eid) }
            }
        }
        # CANONR-1299: the map of an unchanged repository is taken from the store. What the caller passes in is part of
        # the question; what is read from the repository is covered by its stamp, taken before the reads here.
        $slot = $null
        if ((Test-Path -LiteralPath 'Function:\Get-PqRankReuseSlot') -and (Test-Path -LiteralPath 'Function:\Get-PqHarnessRoot')) {
            $asked = ConvertTo-Json -Compress -Depth 6 -InputObject @(
                'finishing', $state,
                @($extIds | Sort-Object),
                @($extraEdges.Keys | Sort-Object | ForEach-Object { "$_=$(@($extraEdges[$_] | Sort-Object) -join ',')" })
            )
            $slot = Get-PqRankReuseSlot -RepoPath $rp -HarnessRoot (Get-PqHarnessRoot) -Question $asked
        }
        # The snapshot is loaded on a stored answer too: the rank reads ticket titles from it.
        if (-not $snaps.ContainsKey($rk)) {
            try {
                $snaps[$rk] = Get-PqLedgerSnapshot -Paths $paths -SkipArchive
                $snaps["archive|$rk"] = $paths.Archive
            }
            catch { continue }
        }
        $snap = $snaps[$rk]
        if ($null -eq $snap -or -not $snap.complete) { continue }
        $fm = if ($null -ne $slot) { Read-PqRankReuseValue -Slot $slot } else { $null }
        if ($null -eq $fm) {
            $notesMap = $null
            $snProp = $snap.PSObject.Properties['statusNotes']
            if ($null -ne $snProp -and $snProp.Value -is [Collections.IDictionary]) { $notesMap = [Collections.IDictionary]$snProp.Value }
            $records = [Collections.Generic.List[object]]::new()
            # CANONR-1187: the finishing map reads only rows of these statuses; a record for every closed ticket cost
            # seconds. No @() here: -ValueOnly hands the array over as one object.
            $eligibleStatuses = Get-Variable -Name ReleasePrepEligibleStatuses -Scope Script -ValueOnly -ErrorAction Ignore
            foreach ($id in @($snap.tickets.Keys)) {
                $t = $snap.tickets[$id]
                if ($null -ne $eligibleStatuses -and $eligibleStatuses -cnotcontains [string]$t.status) { continue }
                $note = if ($null -ne $notesMap -and $notesMap.ContainsKey($id)) { [string]$notesMap[$id] } else { '' }
                $records.Add([pscustomobject]@{
                    id         = [string]$t.id
                    name       = [string](Get-PqValue $t 'name' '')
                    status     = [string]$t.status
                    file       = [string](Get-PqValue $t 'file' '')
                    type       = [string](Get-PqValue $t 'type' '')
                    tags       = @(Get-PqValue $t 'tags' @())
                    source     = [string](Get-PqValue $t 'source' '')
                    kind       = [string](Get-PqValue $t 'kind' '')
                    statusNote = $note
                })
            }
            # CANONR-1302: read local blocker tokens with each repository's own ticket-id fragment, never the caller's.
            $fragment = if (Test-Path -LiteralPath 'Function:\Get-PqRepoTicketIdFragment') { [string](Get-PqRepoTicketIdFragment $r $snaps) } else { '' }
            $map = Get-ReleasePrepFinishingMap -Records $records.ToArray() -ProjectRoot $rp -State $state -ExternalBlockerIds $extIds.ToArray() -ExtraEdges $extraEdges -TicketIdFragment $fragment
            $byId = [ordered]@{}
            foreach ($id in @($map.buckets.Keys)) { $byId[[string]$id] = [int]$map.buckets[$id] }
            $fm = [pscustomobject]@{ buckets = [pscustomobject]$byId; chainIds = [string[]]@($map.chainIds); newEpicIds = [string[]]@($map.newEpicIds) }
            if (Test-PqSnapshotStorable $slot $snap) { Save-PqRankReuseValue -Slot $slot -Value $fm }
        }
        foreach ($row in $fm.buckets.PSObject.Properties) {
            $buckets["$rk`:$($row.Name)"] = [int]$row.Value
        }
        $chainByRepo[$rk] = [string[]]@($fm.chainIds | Sort-Object)
        $newEpicsByRepo[$rk] = [string[]]@($fm.newEpicIds | Sort-Object)
    }
    return @{ repos = $repos; buckets = $buckets; chainByRepo = $chainByRepo; newEpicsByRepo = $newEpicsByRepo }
}

# CANONR-1336: what one row waits on is read from its own repository and from its blockers' repositories only, so it is
# stored per repository with the stamp of every repository it was read from, and reused while all of them are equal.
# A repository's slot is taken once per call, before the first of its files is read here.
function Get-PqDependencySlot([hashtable]$Slots, $Repo, [string]$Question) {
    $key = [string]$Repo.key
    if (-not $Slots.ContainsKey($key)) {
        $slot = $null
        if ((Test-Path -LiteralPath 'Function:\Get-PqRankReuseSlot') -and (Test-Path -LiteralPath 'Function:\Get-PqHarnessRoot')) {
            $slot = Get-PqRankReuseSlot -RepoPath ([string]$Repo.path) -HarnessRoot (Get-PqHarnessRoot) -Question $Question
        }
        $Slots[$key] = $slot
    }
    return $Slots[$key]
}

# A ledger snapshot can be older than the slot (the caller read it earlier in the walk): what was read from it is stored
# only when no file of the repository was written since the snapshot was taken, with the quiet time of the store.
function Test-PqSnapshotStorable($Slot, $Snapshot) {
    if ($null -eq $Slot -or $null -eq $Snapshot -or -not $Snapshot.complete) { return $false }
    $at = $Snapshot.PSObject.Properties['at']
    if ($null -eq $at) { return $false }
    return (([DateTimeOffset]$at.Value).UtcTicks - $Slot.newest) -ge [TimeSpan]::FromSeconds(2).Ticks
}

function Get-PqQueueDependencies {
    param([Parameter(Mandatory)]$Registry, [AllowEmptyCollection()][string[]]$Keys = @(), [hashtable]$Snapshots = $null, [switch]$NoFinishing)
    $snaps = if ($null -ne $Snapshots) { $Snapshots } else { @{} }
    if (Test-Path -LiteralPath 'Function:\Add-PqRepoStateCache') { Add-PqRepoStateCache $Registry }
    $edges = @{}
    $unreadable = [Collections.Generic.List[string]]::new()
    $byKey = @{}
    foreach ($r in @($Registry.repos)) { $byKey[[string]$r.key] = $r }
    $rowSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($k in $Keys) { if ($k) { $null = $rowSet.Add($k) } }

    # The registered keys and folders decide which token names a blocker at all.
    $question = ConvertTo-Json -Compress -InputObject @('dependencies', @(foreach ($r in @($Registry.repos)) { "$($r.key)|$($r.path)" }))
    $slots = @{}
    $held = @{}   # repo key -> ticket id -> the stored or newly read facts of that row
    $facts = @{}  # row key -> @{ file; waits; refs = repo key -> stamp; open = unreleased blockers @{ pair; file } }
    $todo = [ordered]@{}
    foreach ($k in $rowSet) {
        $rk, $ri = $k -split ':', 2
        if (-not $byKey.ContainsKey($rk)) { $unreadable.Add($k); continue }
        $slot = Get-PqDependencySlot $slots $byKey[$rk] $question
        if (-not $held.ContainsKey($rk)) {
            $held[$rk] = @{}
            $stored = if ($null -ne $slot) { Read-PqRankReuseValue -Slot $slot } else { $null }
            if ($null -ne $stored) { foreach ($p in $stored.rows.PSObject.Properties) { $held[$rk][$p.Name] = $p.Value } }
        }
        $row = if ($held[$rk].ContainsKey($ri)) { $held[$rk][$ri] } else { $null }
        if ($null -ne $row) {
            foreach ($ref in $row.refs.PSObject.Properties) {
                $other = if ($byKey.ContainsKey($ref.Name)) { Get-PqDependencySlot $slots $byKey[$ref.Name] $question } else { $null }
                if ($null -eq $other -or $other.key -cne [string]$ref.Value) { $row = $null; $held[$rk].Remove($ri); break }
            }
        }
        if ($null -ne $row) { $facts[$k] = $row; continue }
        $t = $null
        try { $t = Get-PqXrepoTicket $byKey[$rk] $ri $snaps } catch { $t = $null }
        if ($null -eq $t) { $unreadable.Add($k); continue }
        $todo[$k] = $t
    }
    # CANONR-1298: the specs opened below, in one set read. Only the rows' files: a pre-read of every open spec of every
    # visited ledger cost far more than the few further blocker specs that are read one by one.
    if (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache') {
        Add-SzaFileDoTextCache -Path @(foreach ($t in $todo.Values) { if ($t.file) { [string]$t.file } })
    }
    $fresh = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($k in $todo.Keys) {
        $t = $todo[$k]
        $rk, $ri = $k -split ':', 2
        $refs = @{}
        $open = [Collections.Generic.List[object]]::new()
        $whole = $true  # $false when something could not be read for certain: such a row is not stored
        $spec = [string](Read-PqSpecText $t.file)
        $note = [string]$t.statusNote
        $named = [Collections.Generic.List[string]]::new()
        if ($spec.Trim() -or $note.Trim()) {
            foreach ($pair in @(Get-PqXrepoBlockers -SpecText $spec -StatusNote $note)) { $named.Add([string]$pair) }
            $fragment = Get-PqRepoTicketIdFragment $byKey[$rk] $snaps
            if ($fragment) {
                foreach ($lid in @(Get-BlockerLinks -SpecText $spec -StatusNote $note -SelfId $ri -TicketIdFragment $fragment)) {
                    if ($lid -and $lid -cne $ri) { $named.Add("$rk`:$lid") }
                }
            }
        }
        foreach ($pair in $named) {
            $bk, $bi = $pair -split ':', 2
            if (-not $bi -or -not $byKey.ContainsKey($bk)) { continue }
            $other = Get-PqDependencySlot $slots $byKey[$bk] $question
            if ($bk -cne $rk -and $null -ne $other) { $refs[$bk] = $other.key }
            $bt = $null
            try { $bt = Get-PqXrepoTicket $byKey[$bk] $bi $snaps } catch { $bt = $null }
            if (-not (Test-PqSnapshotStorable $other $snaps[$bk])) { $whole = $false }
            if ($null -eq $bt) { continue }
            $released = $false
            try {
                $waitFor = & $script:PqStatusSets { param($x) Get-SpecWaitFor -SpecText $x } $spec
                # The shipment is read from the walk's cached ledger lines, whose age no snapshot names.
                if ($waitFor -ceq 'published') { $whole = $false }
                $published = if ($waitFor -ceq 'published') { Test-PqXrepoPublished $bt.root $bt.id $snaps } else { $false }
                $released = [bool](& $script:PqStatusSets { param($s, $i, $f, $w, $p) Test-BlockerReleased -Status $s -Id $i -File $f -WaitFor $w -Published $p } $bt.status $bi $bt.file $waitFor $published)
            } catch { $released = $false; $whole = $false }
            if (-not $released) { $open.Add([pscustomobject]@{ pair = $pair; file = [string]$bt.file }) }
        }
        # A ticket that waits on the owner's answer or on an outside party waits, whatever its blockers.
        $fact = [pscustomobject]@{
            file  = [string]$t.file
            waits = (@('BlockQuestions', 'BlockExternal') -ccontains [string]$t.status)
            refs  = [pscustomobject]$refs
            open  = $open.ToArray()
        }
        $facts[$k] = $fact
        if ($whole -and (Test-PqSnapshotStorable $slots[$rk] $snaps[$rk])) { $held[$rk][$ri] = $fact; $null = $fresh.Add($rk) }
    }
    foreach ($rk in $fresh) { Save-PqRankReuseValue -Slot $slots[$rk] -Value ([pscustomobject]@{ rows = [pscustomobject]$held[$rk] }) }

    # The spec file of every row, so a blocker named by a former id (TASK-FLOW 0.37) still finds its row.
    $byFile = @{}
    foreach ($k in $rowSet) {
        if ($facts.ContainsKey($k) -and $facts[$k].file) { $byFile[([IO.Path]::GetFullPath([string]$facts[$k].file)).ToLowerInvariant()] = $k }
    }
    $blocked = [Collections.Generic.List[string]]::new()
    foreach ($k in $rowSet) {
        if (-not $facts.ContainsKey($k)) { continue }
        $open = @($facts[$k].open)
        # An unreleased blocker makes the row wait, also when the blocker is no row of the file.
        if ($facts[$k].waits -or $open.Count -gt 0) { $blocked.Add($k) }
        $blockers = [Collections.Generic.List[string]]::new()
        foreach ($o in $open) {
            $target = $null
            if ($o.file) {
                $fk = ([IO.Path]::GetFullPath([string]$o.file)).ToLowerInvariant()
                if ($byFile.ContainsKey($fk)) { $target = $byFile[$fk] }
            }
            if ($null -eq $target -and $rowSet.Contains([string]$o.pair)) { $target = [string]$o.pair }
            if ($null -eq $target -or $target -ceq $k -or $blockers.Contains($target)) { continue }
            $blockers.Add($target)
        }
        if ($blockers.Count -gt 0) { $edges[$k] = [string[]]$blockers.ToArray() }
    }
    $finishing = if ($NoFinishing) { $null } else { Get-PqFinishingContext -Registry $Registry -Edges $edges -Snapshots $snaps }
    return @{ edges = $edges; unreadable = [string[]]$unreadable.ToArray(); blocked = [string[]]$blocked.ToArray(); finishing = $finishing }
}

# Tarjan's strongly connected components over node indexes 0..n-1; -> int[] component id per node.
function Get-PqSccIds([int]$Count, $Next) {
    $index = 0
    $ids = [int[]]::new($Count)
    $low = [int[]]::new($Count)
    $order = [int[]]::new($Count)
    $onStack = [bool[]]::new($Count)
    $comp = [int[]]::new($Count)
    for ($i = 0; $i -lt $Count; $i++) { $order[$i] = -1; $comp[$i] = -1 }
    $stack = [Collections.Generic.Stack[int]]::new()
    $nComp = 0
    for ($root = 0; $root -lt $Count; $root++) {
        if ($order[$root] -ge 0) { continue }
        # Iterative DFS: frames of (node, next child position).
        $frames = [Collections.Generic.Stack[int[]]]::new()
        $frames.Push([int[]]@($root, 0))
        $order[$root] = $index; $low[$root] = $index; $index++
        $stack.Push($root); $onStack[$root] = $true
        while ($frames.Count -gt 0) {
            $f = $frames.Peek()
            $v = $f[0]
            $children = $Next[$v]
            if ($f[1] -lt $children.Count) {
                $w = [int]$children[$f[1]]
                $f[1]++
                if ($order[$w] -lt 0) {
                    $order[$w] = $index; $low[$w] = $index; $index++
                    $stack.Push($w); $onStack[$w] = $true
                    $frames.Push([int[]]@($w, 0))
                }
                elseif ($onStack[$w]) { $low[$v] = [Math]::Min($low[$v], $order[$w]) }
                continue
            }
            $null = $frames.Pop()
            if ($frames.Count -gt 0) { $p = $frames.Peek()[0]; $low[$p] = [Math]::Min($low[$p], $low[$v]) }
            if ($low[$v] -eq $order[$v]) {
                do {
                    $w = $stack.Pop(); $onStack[$w] = $false; $comp[$w] = $nComp
                } while ($w -ne $v)
                $nComp++
            }
        }
    }
    return , $comp
}

# For every node, how many nodes it reaches through $Holds (lists of int): the rows it holds back, directly or through others.
function Get-PqReachCounts([int]$N, [object[]]$Holds) {
    $counts = [int[]]::new($N)
    for ($i = 0; $i -lt $N; $i++) {
        if ($Holds[$i].Count -eq 0) { continue }
        $seen = [Collections.Generic.HashSet[int]]::new()
        $todo = [Collections.Generic.Queue[int]]::new()
        foreach ($x in $Holds[$i]) { if ($seen.Add($x)) { $todo.Enqueue($x) } }
        while ($todo.Count -gt 0) {
            $x = $todo.Dequeue()
            foreach ($y in $Holds[$x]) { if ($y -ne $i -and $seen.Add($y)) { $todo.Enqueue($y) } }
        }
        $counts[$i] = $seen.Count
    }
    return , $counts
}

function Get-PqDependencyOrder {
    param([AllowEmptyCollection()][object[]]$Rows = @(), [hashtable]$Edges = @{}, [AllowEmptyCollection()][string[]]$NightPriority = @())
    $n = @($Rows).Count
    $nightSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($nk in @($NightPriority)) { if (-not [string]::IsNullOrWhiteSpace([string]$nk)) { $null = $nightSet.Add([string]$nk) } }
    $keyAt = @{}
    for ($i = 0; $i -lt $n; $i++) {
        $r = $Rows[$i]
        if ([string]$r.kind -ceq 'ticket' -and -not $keyAt.ContainsKey([string]$r.key)) { $keyAt[[string]$r.key] = $i }
    }
    # Graph: blockersOf[w] = blockers of w; holdsOf[b] = rows b holds back. Edges inside one cycle are dropped.
    $rawBlockers = [object[]]::new($n)
    $rawHolds = [object[]]::new($n)
    for ($i = 0; $i -lt $n; $i++) { $rawBlockers[$i] = [Collections.Generic.List[int]]::new(); $rawHolds[$i] = [Collections.Generic.List[int]]::new() }
    foreach ($wk in @($Edges.Keys)) {
        if (-not $keyAt.ContainsKey([string]$wk)) { continue }
        $w = $keyAt[[string]$wk]
        foreach ($bk in @($Edges[$wk])) {
            if (-not $keyAt.ContainsKey([string]$bk)) { continue }
            $b = $keyAt[[string]$bk]
            if ($b -eq $w -or $rawBlockers[$w].Contains($b)) { continue }
            $rawBlockers[$w].Add($b); $rawHolds[$b].Add($w)
        }
    }
    $comp = Get-PqSccIds $n $rawHolds
    $compSize = @{}
    foreach ($c in $comp) { if ($compSize.ContainsKey($c)) { $compSize[$c]++ } else { $compSize[$c] = 1 } }
    $cycles = [Collections.Generic.List[string]]::new()
    $blockersOf = [object[]]::new($n)
    $holdsOf = [object[]]::new($n)
    for ($i = 0; $i -lt $n; $i++) { $blockersOf[$i] = [Collections.Generic.List[int]]::new(); $holdsOf[$i] = [Collections.Generic.List[int]]::new() }
    for ($w = 0; $w -lt $n; $w++) {
        if ($compSize[$comp[$w]] -gt 1) { $cycles.Add([string]$Rows[$w].key) }
        foreach ($b in $rawBlockers[$w]) {
            if ($comp[$b] -eq $comp[$w]) { continue }
            $blockersOf[$w].Add($b); $holdsOf[$b].Add($w)
        }
    }
    # Weight: how many rows a row holds back, directly or through others (the result's weights, the rows a row frees).
    $weight = Get-PqReachCounts $n $holdsOf

    # TASK-FLOW 0.84 section 59 item B: a pin passes to every row a pinned row waits on, directly or through others.
    $isPinned = [bool[]]::new($n)
    $todo = [Collections.Generic.Queue[int]]::new()
    for ($i = 0; $i -lt $n; $i++) {
        if ([string]$Rows[$i].kind -ceq 'ticket' -and [bool](Get-PqOrderRowField $Rows[$i] 'pinned' $false)) { $isPinned[$i] = $true; $todo.Enqueue($i) }
    }
    $pinRoots = [int[]]$todo.ToArray()
    while ($todo.Count -gt 0) {
        foreach ($b in $blockersOf[$todo.Dequeue()]) { if (-not $isPinned[$b]) { $isPinned[$b] = $true; $todo.Enqueue($b) } }
    }

    # Which rows hold back a row of a DIFFERENT repository (keeps cross-repo blockers unstarved in finishing mode).
    $holdsOtherRepo = [bool[]]::new($n)
    for ($b = 0; $b -lt $n; $b++) {
        $bRepo = [string]$Rows[$b].repo
        foreach ($h in $holdsOf[$b]) {
            if ([string]$Rows[$h].repo -cne $bRepo) { $holdsOtherRepo[$b] = $true; break }
        }
    }

    # Item D: the band of each row - 0 pinned, 1 a blocker that waits on nothing, 2 a row ready to work, 3 a waiting row
    # (an unreleased blocker among the rows, or one the caller names in `blocked`: a blocker that is no row,
    # BlockQuestions, BlockExternal) - and its key inside the band: blockers the heavier first, then by project; ready
    # and waiting rows by project, inside one project the release rows last and the head rows after them; ties in the
    # current order. TASK-FLOW 0.87 section 62: a finishing repository orders release chain (bucket 0) in band 1,
    # cross-repo blockers in band 1, defects/owner/rest (buckets 1-3) in band 2, and new epics (bucket 4) in band 3.
    $band = [int[]]::new($n)
    # A slug is only a hint. A real blocker keeps its weight and its place among ties.
    $deferRelease = [bool[]]::new($n)
    $isNightPriority = [bool[]]::new($n)
    $keyOf = [object[]]::new($n)
    for ($i = 0; $i -lt $n; $i++) {
        $row = $Rows[$i]
        $isTicket = ([string]$row.kind -ceq 'ticket')
        $repoOrd = [long](Get-PqOrderRowField $row 'repoOrder' 0)
        $isFin = [bool](Get-PqOrderRowField $row 'finishing' $false)
        $finBucket = [int](Get-PqOrderRowField $row 'finishBucket' 3)
        $waits = ($isTicket -and ($blockersOf[$i].Count -gt 0 -or [bool](Get-PqOrderRowField $row 'blocked' $false)))
        $isNightPriority[$i] = $isTicket -and (-not $isPinned[$i]) -and (-not $waits) -and $nightSet.Contains([string]$row.key)
        $deferRelease[$i] = $isTicket -and (-not $isNightPriority[$i]) -and $weight[$i] -eq 0 -and [bool](Get-PqOrderRowField $row 'release' $false)
        $sub = if (-not $isTicket) { 2 } elseif ($deferRelease[$i]) { 1 } else { 0 }
        if ($isPinned[$i]) {
            $band[$i] = 0
            $keyOf[$i] = [long[]]@(0, 0, 0, 0, $i)
        }
        elseif ($waits) {
            $band[$i] = 3
            $keyOf[$i] = [long[]]@(3, $repoOrd, $(if ($isFin) { $finBucket } else { $sub }), 0, $i)
        }
        elseif ($isFin -and $isTicket) {
            if ($finBucket -eq 0) {
                $band[$i] = 1
                $keyOf[$i] = [long[]]@(1, (-1 * $weight[$i]), $repoOrd, 0, $i)
            }
            elseif ($finBucket -eq 4) {
                $band[$i] = 3
                $keyOf[$i] = [long[]]@(3, $repoOrd, 4, 0, $i)
            }
            elseif ($holdsOtherRepo[$i]) {
                $band[$i] = 1
                $keyOf[$i] = [long[]]@(1, (-1 * $weight[$i]), $repoOrd, $finBucket, $i)
            }
            else {
                $band[$i] = 2
                $keyOf[$i] = [long[]]@(2, $repoOrd, $finBucket, (-1 * $weight[$i]), $i)
            }
        }
        else {
            $band[$i] = if ($isTicket -and $weight[$i] -gt 0) { 1 } else { 2 }
            $keyOf[$i] = switch ($band[$i]) {
                1 { [long[]]@(1, (-1 * $weight[$i]), $repoOrd, $sub, $i) }
                default { [long[]]@($band[$i], $repoOrd, $sub, 0, $i) }
            }
        }
    }
    # TASK-FLOW 0.94 section 69 A: an active, non-pinned, non-waiting red night-check fix ticket sits first in its
    # project - promoted to band 1 directly ahead of its repository's heaviest non-pinned band 1 row when one exists,
    # else band 2 with sub-key -1, without jumping ahead of band 0 pins or heavier/higher-ranked other projects.
    if ($nightSet.Count -gt 0) {
        $maxRepoBand1Weight = @{}
        for ($i = 0; $i -lt $n; $i++) {
            if ($isPinned[$i] -or $band[$i] -ne 1) { continue }
            $rKey = [string]$Rows[$i].repo
            if (-not $maxRepoBand1Weight.ContainsKey($rKey) -or $weight[$i] -gt $maxRepoBand1Weight[$rKey]) {
                $maxRepoBand1Weight[$rKey] = $weight[$i]
            }
        }
        for ($i = 0; $i -lt $n; $i++) {
            if (-not $isNightPriority[$i]) { continue }
            $rKey = [string]$Rows[$i].repo
            $repoOrd = [long](Get-PqOrderRowField $Rows[$i] 'repoOrder' 0)
            if ($maxRepoBand1Weight.ContainsKey($rKey)) {
                $band[$i] = 1
                $keyOf[$i] = [long[]]@(1, (-1 * [long]$maxRepoBand1Weight[$rKey]), $repoOrd, -1, $i)
            }
            else {
                $band[$i] = 2
                $keyOf[$i] = [long[]]@(2, $repoOrd, -1, 0, $i)
            }
        }
    }
    # The order graph: the real waits plus "a release row comes after the ready rows of its repository" (the owner's order
    # of 2026-12-16), for rows that are not pinned. Finishing repositories (TASK-FLOW 0.87) skip this synthetic edge so
    # their release rows stand first. Such a ready row waits on nothing, so no cycle can pass through it.
    $ordBlockers = [object[]]::new($n)
    $ordHolds = [object[]]::new($n)
    for ($i = 0; $i -lt $n; $i++) {
        $ordBlockers[$i] = [Collections.Generic.List[int]]::new(); $ordBlockers[$i].AddRange($blockersOf[$i])
        $ordHolds[$i] = [Collections.Generic.List[int]]::new(); $ordHolds[$i].AddRange($holdsOf[$i])
    }
    $byRepo = @{}
    for ($i = 0; $i -lt $n; $i++) {
        if ([string]$Rows[$i].kind -cne 'ticket' -or $isPinned[$i] -or [bool](Get-PqOrderRowField $Rows[$i] 'finishing' $false)) { continue }
        $repo = [string]$Rows[$i].repo
        if (-not $byRepo.ContainsKey($repo)) { $byRepo[$repo] = [Collections.Generic.List[int]]::new() }
        $byRepo[$repo].Add($i)
    }
    foreach ($repo in @($byRepo.Keys)) {
        $releases = @($byRepo[$repo] | Where-Object { $deferRelease[$_] })
        if ($releases.Count -eq 0) { continue }
        foreach ($x in $byRepo[$repo]) {
            if ($band[$x] -eq 3 -or $deferRelease[$x]) { continue }
            foreach ($rr in $releases) { if (-not $ordBlockers[$rr].Contains($x)) { $ordBlockers[$rr].Add($x); $ordHolds[$x].Add($rr) } }
        }
    }
    # Synthetic edges for non-pinned, non-waiting night-priority rows: place them ahead of every other non-pinned row
    # of the same repository. Because $isNightPriority rows have zero incoming edges (not waiting, not deferred as
    # release, and skipped as targets here), no cycle can pass through them and repeated arranges stay fixed points.
    if ($nightSet.Count -gt 0) {
        for ($i = 0; $i -lt $n; $i++) {
            if (-not $isNightPriority[$i]) { continue }
            $nRepo = [string]$Rows[$i].repo
            for ($x = 0; $x -lt $n; $x++) {
                if ($x -eq $i -or $isPinned[$x] -or $isNightPriority[$x]) { continue }
                if ([string]$Rows[$x].repo -cne $nRepo) { continue }
                if (-not $ordBlockers[$x].Contains($i)) {
                    $ordBlockers[$x].Add($i)
                    $ordHolds[$i].Add($x)
                }
            }
        }
    }

    # Kahn: pinned rows first, each directly after what it waits on and otherwise in their order; then always the least key among the rows whose blockers are placed. The
    # current order breaks ties, so a placed order is its own result: arranging an arranged file changes nothing.
    $left = [int[]]::new($n)
    for ($i = 0; $i -lt $n; $i++) {
        if ($isPinned[$i]) { continue }
        foreach ($b in $ordBlockers[$i]) { if (-not $isPinned[$b]) { $left[$i]++ } }
    }
    $placed = [bool[]]::new($n)
    $seq = [Collections.Generic.List[int]]::new()
    # The pinned band, depth first from the pinned rows in their order: a row's blockers go right before it. Edges inside
    # a cycle are gone, so the walk ends; an arranged band is already in this order and comes back unchanged.
    $walk = [Collections.Generic.Stack[int]]::new()
    foreach ($root in $pinRoots) {
        $walk.Push($root)
        while ($walk.Count -gt 0) {
            $v = $walk.Peek()
            if ($placed[$v]) { $null = $walk.Pop(); continue }
            $open = @($blockersOf[$v] | Where-Object { -not $placed[$_] } | Sort-Object -Descending)
            if ($open.Count -eq 0) { $null = $walk.Pop(); $placed[$v] = $true; $seq.Add($v); continue }
            foreach ($b in $open) { $walk.Push($b) }
        }
    }
    while ($seq.Count -lt $n) {
        $pick = -1; $loose = -1
        for ($i = 0; $i -lt $n; $i++) {
            if ($placed[$i]) { continue }
            if ($loose -lt 0 -or (Test-PqOrderKeyLess $keyOf[$i] $keyOf[$loose])) { $loose = $i }
            if ($left[$i] -eq 0 -and ($pick -lt 0 -or (Test-PqOrderKeyLess $keyOf[$i] $keyOf[$pick]))) { $pick = $i }
        }
        if ($pick -lt 0) { $pick = $loose }
        $placed[$pick] = $true; $seq.Add($pick)
        foreach ($h in $ordHolds[$pick]) { if (-not $isPinned[$h]) { $left[$h]-- } }
    }

    $finalPos = @{}
    for ($k = 0; $k -lt $seq.Count; $k++) { $finalPos[$seq[$k]] = $k }
    $violations = 0
    for ($w = 0; $w -lt $n; $w++) { foreach ($b in $blockersOf[$w]) { if ($finalPos[$b] -gt $finalPos[$w]) { $violations++ } } }
    $weights = @{}
    for ($i = 0; $i -lt $n; $i++) { if ([string]$Rows[$i].kind -ceq 'ticket') { $weights[[string]$Rows[$i].key] = $weight[$i] } }
    $bands = [int[]]@(foreach ($i in $seq) { $band[$i] })
    return @{ order = [int[]]$seq.ToArray(); bands = $bands; weights = $weights; cycles = [string[]]$cycles.ToArray(); violations = $violations }
}

# A field of a row object, or the default when the row has none (rows from older callers carry fewer fields).
function Get-PqOrderRowField($Row, [string]$Name, $Default) {
    if ($Row -is [Collections.IDictionary]) { if ($Row.Contains($Name)) { return $Row[$Name] } else { return $Default } }
    $p = $Row.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    return $p.Value
}

# Lexicographic "less than" over two keys of equal length.
function Test-PqOrderKeyLess([long[]]$A, [long[]]$B) {
    for ($k = 0; $k -lt $A.Length; $k++) {
        if ($A[$k] -lt $B[$k]) { return $true }
        if ($A[$k] -gt $B[$k]) { return $false }
    }
    return $false
}

function Sort-PqQueueByDependency {
    param([Parameter(Mandatory)][string]$Path, [hashtable]$Edges = @{}, [hashtable]$RepoOrder = @{}, [AllowEmptyCollection()][string[]]$Blocked = @(),
        [hashtable]$Finishing = $null, [AllowEmptyCollection()][string[]]$NightPriority = @(), [switch]$Log, [scriptblock]$BeforeRename)
    $script:PqDependencyArrange = @{ moved = 0; movedTickets = 0; movedProjects = 0; projectRows = 0; cycles = @(); violations = 0 }
    $blockedSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($b in @($Blocked)) { if ($b) { $null = $blockedSet.Add($b) } }
    $finRepos = if ($null -ne $Finishing -and $Finishing.ContainsKey('repos')) { $Finishing.repos } else { $null }
    $finBuckets = if ($null -ne $Finishing -and $Finishing.ContainsKey('buckets')) { $Finishing.buckets } else { $null }
    $arrangeEdit = {
        param($lines)
        # The active part: from the first heading or row to the hold heading (or the end), as Sort-PqQueueByRank reads it.
        $start = -1; $end = $lines.Count
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $p = Get-PqQueueLine $lines[$i]
            if ($p.type -eq 'hold') { $end = $i; break }
            if ($start -lt 0 -and ($p.type -eq 'heading' -or $p.type -eq 'row')) { $start = $i }
        }
        if ($start -lt 0) { return $false }
        $rows = [Collections.Generic.List[object]]::new()
        $others = [Collections.Generic.List[string]]::new()
        $package = [long]-1
        $projectRows = 0
        for ($i = $start; $i -lt $end; $i++) {
            $p = Get-PqQueueLine $lines[$i]
            if ($p.type -eq 'heading') { $package = $p.package; continue }
            if ($p.type -eq 'row') {
                $key = if ($null -eq $p.id) { $p.repo } else { "$($p.repo):$($p.id)" }
                $ro = if ($RepoOrder.ContainsKey([string]$p.repo)) { [long]$RepoOrder[[string]$p.repo] } else { [long]$RepoOrder.Count }
                if ($p.kind -ceq 'head') { $projectRows++ }
                $isFinRow = ($null -ne $finRepos -and $finRepos.Contains([string]$p.repo))
                $finBucketVal = if ($isFinRow -and $null -ne $finBuckets -and $finBuckets.ContainsKey($key)) { [int]$finBuckets[$key] } else { 3 }
                $rows.Add([pscustomobject]@{ text = $lines[$i]; repo = $p.repo; kind = $p.kind; key = $key; package = $package; pos = $rows.Count
                        pinned = (Test-PqPinnedRowText $lines[$i]); release = (Test-PqReleaseSlug (Get-PqQueueRowSlug $lines[$i]))
                        repoOrder = $ro; blocked = $blockedSet.Contains($key); finishing = $isFinRow; finishBucket = $finBucketVal })
                continue
            }
            if ($lines[$i].Trim().Length -gt 0) { $others.Add($lines[$i]) }
        }
        # The reader's order (rule 44): package, then line.
        $reader = @($rows | Sort-Object -Stable -Property package, pos)
        $res = Get-PqDependencyOrder -Rows $reader -Edges $Edges -NightPriority $NightPriority
        $body = [Collections.Generic.List[string]]::new()
        $body.Add('1')
        $prev = -1
        $moved = 0
        $movedTickets = 0
        $movedProjects = 0
        for ($k = 0; $k -lt $res.order.Count; $k++) {
            $row = $reader[$res.order[$k]]
            # A blank line between two bands: pinned, blockers, ready, waiting.
            if ($prev -ge 0 -and $res.bands[$k] -ne $prev) { $body.Add('') }
            $body.Add($row.text)
            $prev = $res.bands[$k]
            if ($row.pos -ne $k) {
                $moved++
                if ($row.kind -ceq 'head') { $movedProjects++ } else { $movedTickets++ }
            }
        }
        if ($others.Count -gt 0) { $body.Add(''); $body.AddRange($others) }
        if ($end -lt $lines.Count) { $body.Add('') }
        $script:PqDependencyArrange = @{ moved = $moved; movedTickets = $movedTickets; movedProjects = $movedProjects; projectRows = $projectRows; cycles = $res.cycles; violations = $res.violations }
        $old = $lines.GetRange($start, $end - $start)
        if (($old -join "`n") -ceq ($body -join "`n")) { return $false }
        $lines.RemoveRange($start, $end - $start)
        $lines.InsertRange($start, [string[]]$body.ToArray())
        return $true
    }
    # The edit depends only on the lines it is given, so a file saved meanwhile (the owner's editor) is read again.
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        $r = Write-PqQueueText -Path $Path -Log:$Log -BeforeRename $BeforeRename -Edit $arrangeEdit
        if ($r.ok -or $r.error -cne 'QueueChangedOnDisk') { break }
    }
    $r.moved = if ($r.changed) { $script:PqDependencyArrange.moved } else { 0 }
    $r.movedTickets = if ($r.changed) { $script:PqDependencyArrange.movedTickets } else { 0 }
    $r.movedProjects = if ($r.changed) { $script:PqDependencyArrange.movedProjects } else { 0 }
    $r.projectRows = $script:PqDependencyArrange.projectRows
    $r.cycles = $script:PqDependencyArrange.cycles
    $r.violations = $script:PqDependencyArrange.violations
    return $r
}

function Invoke-PqDependencyArrange {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Registry, [AllowEmptyCollection()][string[]]$NightPriority = $null, [switch]$Log)
    if (-not (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { return @{ ok = $false; changed = $false; moved = 0; error = 'QueueFileMissing'; message = "no queue file at $Path; run 'pq queue -Init'"; hash = $null } }
    $q = Read-PqQueueFile -Path $Path
    $keys = [string[]]@(@($q.rows) | Where-Object { $_.kind -ceq 'ticket' } | ForEach-Object { "$($_.repo):$($_.id)" })
    $deps = Get-PqQueueDependencies -Registry $Registry -Keys $keys
    # The project order of rule 63: registry rank, then the registry's own order.
    $repoOrder = @{}
    $i = 0
    $ranked = @(foreach ($rr in @($Registry.repos)) { [pscustomobject]@{ key = [string](Get-PqValue $rr 'key' ''); rank = [long](Get-PqValue $rr 'rank' 100); index = $i }; $i++ })
    $k = 0
    foreach ($x in @($ranked | Sort-Object -Stable -Property rank, index)) { if ($x.key -and -not $repoOrder.ContainsKey($x.key)) { $repoOrder[$x.key] = $k; $k++ } }
    $nightKeys = [string[]]@()
    if ($PSBoundParameters.ContainsKey('NightPriority') -and $null -ne $NightPriority) {
        $nightKeys = [string[]]$NightPriority
    }
    else {
        try {
            if (-not (Test-Path -LiteralPath 'Function:\Get-PqNightPriorityTickets')) {
                $nightLibPath = Join-Path $PSScriptRoot 'night.ps1'
                if (Test-SzaFileDoPath -Path $nightLibPath -PathType Leaf) { . $nightLibPath }
            }
            if (Test-Path -LiteralPath 'Function:\Get-PqNightPriorityTickets') {
                $nightKeys = [string[]](Get-PqNightPriorityTickets).keys
            }
        } catch { $nightKeys = [string[]]@() }
    }
    $r = Sort-PqQueueByDependency -Path $Path -Edges $deps.edges -RepoOrder $repoOrder -Blocked $deps.blocked -Finishing $deps.finishing -NightPriority $nightKeys -Log:$Log
    $r.unreadable = @($deps.unreadable).Count
    $r.edges = @($deps.edges.Keys).Count
    $laneCounts = [ordered]@{}
    $laneTotal = 0
    $repoPathByKey = @{}
    foreach ($rr in @($Registry.repos)) {
        $rk = [string](Get-PqValue $rr 'key' '')
        if ($rk) { $repoPathByKey[$rk] = [string](Get-PqValue $rr 'path' '') }
    }
    $hasLevelInfo = Test-Path -LiteralPath 'Function:\Get-PqTicketLevelInfo'
    foreach ($row in @($q.rows)) {
        if ($row.kind -cne 'ticket') { continue }
        $lanes = [string[]]@(Get-PqValue $row 'agentLane' @())
        if (@($lanes).Count -eq 0 -and $hasLevelInfo -and $repoPathByKey.ContainsKey([string]$row.repo)) {
            try {
                $li = Get-PqTicketLevelInfo -RepoPath $repoPathByKey[[string]$row.repo] -TicketId ([string]$row.id)
                $lanes = [string[]]@(Get-PqValue $li 'agentLane' @())
            } catch { $lanes = [string[]]@() }
        }
        if (@($lanes).Count -gt 0) {
            $lk = $lanes -join ','
            if ($laneCounts.Contains($lk)) { $laneCounts[$lk] = [int]$laneCounts[$lk] + 1 } else { $laneCounts[$lk] = 1 }
            $laneTotal++
        }
    }
    $r.agentLaneWaiting = $laneTotal
    $r.agentLaneCounts = $laneCounts
    return $r
}
