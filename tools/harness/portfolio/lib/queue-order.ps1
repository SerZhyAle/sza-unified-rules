# The dependency order of the portfolio queue file (TASK-FLOW 0.68 section 44 item D; canon ticket CANONR-0521).
#
# Dot-source this file after queue-file.ps1, xrepo.ps1 and inbox.ps1 (pq.ps1 does); it defines functions only, sets no
# preference and prints nothing. State: none.
#
#   Test-PqReleaseSlug -Slug <text>
#       $true when the slug names release, publish or publication and none of gate, walk, check, verify, test, audit.
#   Test-PqPinnedRowText -Text <line>
#       $true when the line carries the comment '# pin' that pq pin writes (item F).
#   Get-PqQueueDependencies -Registry -Keys <"repo:id"[]> [-Snapshots <hashtable>]
#       @{ edges = @{ "repo:id" (waiting) -> string[] "repo:id" (blockers) }; unreadable = string[]; blocked = string[] }.
#       An edge counts only when the blocker is one of -Keys and not released by the picker's release test; tokens are the
#       qualified and local `Blocker:` tokens and the `**Depends on:**` line of the spec file and the statusNote (rules 9
#       and 52). A former id resolves to its row through the ticket's spec file. blocked: the keys with any unreleased
#       blocker (a row or not) and those in BlockQuestions or BlockExternal.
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
    $releaseTest = $null
    if ($null -ne (Get-Variable -Name PqStatusSets -Scope Script -ErrorAction Ignore)) {
        $ssMod = $script:PqStatusSets
        $releaseTest = {
            param($s, $i, $f, $w, $p)
            & $ssMod { param($ms, $mi, $mf, $mw, $mp) Test-BlockerReleased -Status $ms -Id $mi -File $mf -WaitFor $mw -Published $mp } $s $i $f $w $p
        }
    }
    foreach ($r in @($Registry.repos)) {
        $rk = [string](Get-PqValue $r 'key' '')
        $rp = [string](Get-PqValue $r 'path' '')
        if (-not $rk -or -not $rp) { continue }
        $paths = $null
        try { $paths = Get-PqRepoPaths -RepoPath $rp } catch { continue }
        $state = Read-ReleasePrepState -SpecsDir $paths.SpecsDir
        if (-not $state.open) { continue }
        $null = $repos.Add($rk)
        if (-not $snaps.ContainsKey($rk)) {
            try {
                $snaps[$rk] = Get-PqLedgerSnapshot -Paths $paths -SkipArchive
                $snaps["archive|$rk"] = $paths.Archive
            }
            catch { continue }
        }
        $snap = $snaps[$rk]
        if ($null -eq $snap -or -not $snap.complete) { continue }
        $notesMap = $null
        $snProp = $snap.PSObject.Properties['statusNotes']
        if ($null -ne $snProp -and $snProp.Value -is [Collections.IDictionary]) { $notesMap = [Collections.IDictionary]$snProp.Value }
        $records = [Collections.Generic.List[object]]::new()
        foreach ($id in @($snap.tickets.Keys)) {
            $t = $snap.tickets[$id]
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
        $fm = Get-ReleasePrepFinishingMap -Records $records.ToArray() -ProjectRoot $rp -State $state -ExternalBlockerIds $extIds.ToArray() -ExtraEdges $extraEdges -ReleaseTest $releaseTest
        foreach ($id in @($fm.buckets.Keys)) {
            $buckets["$rk`:$id"] = [int]$fm.buckets[$id]
        }
        $chainByRepo[$rk] = [string[]]@($fm.chainIds | Sort-Object)
        $newEpicsByRepo[$rk] = [string[]]@($fm.newEpicIds | Sort-Object)
    }
    return @{ repos = $repos; buckets = $buckets; chainByRepo = $chainByRepo; newEpicsByRepo = $newEpicsByRepo }
}

function Get-PqQueueDependencies {
    param([Parameter(Mandatory)]$Registry, [AllowEmptyCollection()][string[]]$Keys = @(), [hashtable]$Snapshots = $null)
    $snaps = if ($null -ne $Snapshots) { $Snapshots } else { @{} }
    if (Test-Path -LiteralPath 'Function:\Add-PqRepoStateCache') { Add-PqRepoStateCache $Registry }
    $edges = @{}
    $unreadable = [Collections.Generic.List[string]]::new()
    $byKey = @{}
    foreach ($r in @($Registry.repos)) { $byKey[[string]$r.key] = $r }
    $rowSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($k in $Keys) { if ($k) { $null = $rowSet.Add($k) } }
    # The spec file of every row, so a blocker named by a former id (TASK-FLOW 0.37) still finds its row.
    $records = @{}
    $byFile = @{}
    foreach ($k in $rowSet) {
        $rk, $ri = $k -split ':', 2
        if (-not $byKey.ContainsKey($rk)) { $unreadable.Add($k); continue }
        $t = $null
        try { $t = Get-PqXrepoTicket $byKey[$rk] $ri $snaps } catch { $t = $null }
        if ($null -eq $t) { $unreadable.Add($k); continue }
        $records[$k] = $t
        if ($t.file) { $byFile[([IO.Path]::GetFullPath([string]$t.file)).ToLowerInvariant()] = $k }
    }
    $blocked = [Collections.Generic.List[string]]::new()
    foreach ($k in $records.Keys) {
        $t = $records[$k]
        $rk, $ri = $k -split ':', 2
        # A ticket that waits on the owner's answer or on an outside party waits, whatever its blockers.
        if (@('BlockQuestions', 'BlockExternal') -ccontains [string]$t.status) { $blocked.Add($k) }
        $spec = [string](Read-PqSpecText $t.file)
        $note = [string]$t.statusNote
        if (-not $spec.Trim() -and -not $note.Trim()) { continue }
        $named = [Collections.Generic.List[string]]::new()
        foreach ($pair in @(Get-PqXrepoBlockers -SpecText $spec -StatusNote $note)) { $named.Add([string]$pair) }
        $fragment = Get-PqRepoTicketIdFragment $byKey[$rk] $snaps
        if ($fragment) {
            foreach ($lid in @(Get-BlockerLinks -SpecText $spec -StatusNote $note -SelfId $ri -TicketIdFragment $fragment)) {
                if ($lid -and $lid -cne $ri) { $named.Add("$rk`:$lid") }
            }
        }
        $blockers = [Collections.Generic.List[string]]::new()
        foreach ($pair in $named) {
            $bk, $bi = $pair -split ':', 2
            if (-not $bi -or -not $byKey.ContainsKey($bk)) { continue }
            $bt = $null
            try { $bt = Get-PqXrepoTicket $byKey[$bk] $bi $snaps } catch { $bt = $null }
            if ($null -eq $bt) { continue }
            $released = $false
            try {
                $waitFor = & $script:PqStatusSets { param($x) Get-SpecWaitFor -SpecText $x } $spec
                $published = if ($waitFor -ceq 'published') { Test-PqXrepoPublished $bt.root $bt.id $snaps } else { $false }
                $released = [bool](& $script:PqStatusSets { param($s, $i, $f, $w, $p) Test-BlockerReleased -Status $s -Id $i -File $f -WaitFor $w -Published $p } $bt.status $bi $bt.file $waitFor $published)
            } catch { $released = $false }
            if ($released) { continue }
            # An unreleased blocker makes the row wait, also when the blocker is no row of the file.
            if (-not $blocked.Contains($k)) { $blocked.Add($k) }
            $target = $null
            if ($bt.file) {
                $fk = ([IO.Path]::GetFullPath([string]$bt.file)).ToLowerInvariant()
                if ($byFile.ContainsKey($fk)) { $target = $byFile[$fk] }
            }
            if ($null -eq $target -and $rowSet.Contains($pair)) { $target = $pair }
            if ($null -eq $target -or $target -ceq $k -or $blockers.Contains($target)) { continue }
            $blockers.Add($target)
        }
        if ($blockers.Count -gt 0) { $edges[$k] = [string[]]$blockers.ToArray() }
    }
    $finishing = Get-PqFinishingContext -Registry $Registry -Edges $edges -Snapshots $snaps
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
    param([AllowEmptyCollection()][object[]]$Rows = @(), [hashtable]$Edges = @{})
    $n = @($Rows).Count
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
    $keyOf = [object[]]::new($n)
    for ($i = 0; $i -lt $n; $i++) {
        $row = $Rows[$i]
        $isTicket = ([string]$row.kind -ceq 'ticket')
        $repoOrd = [long](Get-PqOrderRowField $row 'repoOrder' 0)
        $isFin = [bool](Get-PqOrderRowField $row 'finishing' $false)
        $finBucket = [int](Get-PqOrderRowField $row 'finishBucket' 3)
        $sub = if (-not $isTicket) { 2 } elseif ([bool](Get-PqOrderRowField $row 'release' $false)) { 1 } else { 0 }
        $waits = ($isTicket -and ($blockersOf[$i].Count -gt 0 -or [bool](Get-PqOrderRowField $row 'blocked' $false)))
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
        $releases = @($byRepo[$repo] | Where-Object { [bool](Get-PqOrderRowField $Rows[$_] 'release' $false) })
        if ($releases.Count -eq 0) { continue }
        foreach ($x in $byRepo[$repo]) {
            if ($band[$x] -eq 3 -or [bool](Get-PqOrderRowField $Rows[$x] 'release' $false)) { continue }
            foreach ($rr in $releases) { if (-not $ordBlockers[$rr].Contains($x)) { $ordBlockers[$rr].Add($x); $ordHolds[$x].Add($rr) } }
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
        [hashtable]$Finishing = $null, [switch]$Log, [scriptblock]$BeforeRename)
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
        $res = Get-PqDependencyOrder -Rows $reader -Edges $Edges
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
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Registry, [switch]$Log)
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
    $r = Sort-PqQueueByDependency -Path $Path -Edges $deps.edges -RepoOrder $repoOrder -Blocked $deps.blocked -Finishing $deps.finishing -Log:$Log
    $r.unreadable = @($deps.unreadable).Count
    $r.edges = @($deps.edges.Keys).Count
    return $r
}
