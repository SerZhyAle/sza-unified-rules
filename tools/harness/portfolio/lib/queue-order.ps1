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
#       @{ edges = @{ "repo:id" (waiting) -> string[] "repo:id" (blockers) }; unreadable = string[] }. A blocker counts only
#       when it is one of -Keys and not released by the picker's release test; tokens are the qualified and local
#       `Blocker:` tokens and the `**Depends on:**` line of the spec file and the statusNote (rules 9 and 52). A former id
#       resolves to its row through the ticket's spec file.
#   Get-PqDependencyOrder -Rows <@{ key; repo; kind; pinned; release }[] in reader order> -Edges <hashtable>
#       pure: @{ order = int[] (indexes into -Rows); weights = @{ key -> n }; cycles = string[]; violations = n }.
#       Item D: pinned rows first, nothing moved above them; each repository's other ticket rows permuted among its own places (heavier blockers
#       first, then the rest, then release rows, a waiting row never above a row of its own repository it waits on,
#       directly or through others); then every blocker that stands below a row it holds moves, with its own blockers
#       below that place and the rows of its repository that (2) put before it, to just above the highest such row,
#       heavier first. A release row waits on the other rows of its repository unless one of them waits on it through
#       others; then it yields. Head rows keep their place among the rows. Edges inside a cycle are ignored. The order
#       is a fixed point: run on its own result it returns that result. weights count real waits only.
#   Sort-PqQueueByDependency -Path -Edges [-Log] [-BeforeRename]
#       rewrites the active part as one package '1' in that order, a blank line between rows of two repositories, then
#       the comment-only and unparsable lines; the hold part is not touched. @{ ok; changed; moved; cycles; error;
#       message; hash }.
#   Invoke-PqDependencyArrange -Path -Registry [-Log]
#       reads the file, the graph of its ticket rows and writes the order: Sort-PqQueueByDependency's result plus
#       unreadable and edges (counts).

$script:PqReleaseWords = [Collections.Generic.HashSet[string]]::new([string[]]@('release', 'releases', 'publish', 'publication'), [StringComparer]::OrdinalIgnoreCase)
$script:PqNotReleaseWords = [Collections.Generic.HashSet[string]]::new([string[]]@('gate', 'gates', 'walk', 'walks', 'check', 'checks', 'verify', 'verification', 'test', 'tests', 'audit', 'audits'), [StringComparer]::OrdinalIgnoreCase)
$script:PqPinComment = [regex]::new('(?:^|\s)#\s*pin\b', [Text.RegularExpressions.RegexOptions]::CultureInvariant)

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

function Get-PqQueueDependencies {
    param([Parameter(Mandatory)]$Registry, [AllowEmptyCollection()][string[]]$Keys = @(), [hashtable]$Snapshots = $null)
    $snaps = if ($null -ne $Snapshots) { $Snapshots } else { @{} }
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
    foreach ($k in $records.Keys) {
        $t = $records[$k]
        $rk, $ri = $k -split ':', 2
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
            try { $released = [bool](& $script:PqStatusSets { param($s, $i, $f) Test-BlockerReleased -Status $s -Id $i -File $f } $bt.status $bi $bt.file) } catch { $released = $false }
            if ($released) { continue }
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
    return @{ edges = $edges; unreadable = [string[]]$unreadable.ToArray() }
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
    # Graph: blockerOf[w] = blockers of w; holds[b] = rows b holds back. Edges inside one cycle are dropped.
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

    $isPinned = [bool[]]::new($n)
    for ($i = 0; $i -lt $n; $i++) { $isPinned[$i] = ([string]$Rows[$i].kind -ceq 'ticket' -and [bool]$Rows[$i].pinned) }
    # The order graph: the real waits plus "a release row waits on every other row of its repository" (item D (2)), for
    # the rows that are not pinned. Where such a wait closes a cycle with real waits - a row of the release's own
    # repository waits on it through others - the release yields and that wait is left out. The order weight counts
    # the rows held back in this graph; every edge of it lowers the weight and no step below raises it, so the order is
    # free of cycles and a fixed point of itself.
    $ordBlockers = [object[]]::new($n)
    $ordHolds = [object[]]::new($n)
    for ($i = 0; $i -lt $n; $i++) {
        $ordBlockers[$i] = [Collections.Generic.List[int]]::new(); $ordBlockers[$i].AddRange($blockersOf[$i])
        $ordHolds[$i] = [Collections.Generic.List[int]]::new(); $ordHolds[$i].AddRange($holdsOf[$i])
    }
    $byRepo = [ordered]@{}
    for ($i = 0; $i -lt $n; $i++) {
        if ([string]$Rows[$i].kind -cne 'ticket' -or $isPinned[$i]) { continue }
        $repo = [string]$Rows[$i].repo
        if (-not $byRepo.Contains($repo)) { $byRepo[$repo] = [Collections.Generic.List[int]]::new() }
        $byRepo[$repo].Add($i)
    }
    $implicit = [Collections.Generic.List[int[]]]::new()
    foreach ($repo in @($byRepo.Keys)) {
        $releases = @($byRepo[$repo] | Where-Object { [bool]$Rows[$_].release })
        if ($releases.Count -eq 0) { continue }
        foreach ($x in $byRepo[$repo]) {
            if ([bool]$Rows[$x].release) { continue }
            foreach ($rr in $releases) { if (-not $ordBlockers[$rr].Contains($x)) { $implicit.Add([int[]]@($x, $rr)) } }
        }
    }
    if ($implicit.Count -gt 0) {
        $allHolds = [object[]]::new($n)
        for ($i = 0; $i -lt $n; $i++) { $allHolds[$i] = [Collections.Generic.List[int]]::new(); $allHolds[$i].AddRange($holdsOf[$i]) }
        foreach ($e in $implicit) { $allHolds[$e[0]].Add($e[1]) }
        $compAll = Get-PqSccIds $n $allHolds
        foreach ($e in $implicit) {
            if ($compAll[$e[0]] -eq $compAll[$e[1]]) { continue }
            $ordBlockers[$e[1]].Add($e[0]); $ordHolds[$e[0]].Add($e[1])
        }
    }
    $orderWeight = Get-PqReachCounts $n $ordHolds

    # (1) Pinned rows first, in their order; (2) every other row in its place, each repository's ticket rows permuted.
    $pinned = [Collections.Generic.List[int]]::new()
    $rest = [Collections.Generic.List[int]]::new()
    for ($i = 0; $i -lt $n; $i++) {
        if ($isPinned[$i]) { $pinned.Add($i) } else { $rest.Add($i) }
    }
    $slotsOf = [ordered]@{}
    for ($p = 0; $p -lt $rest.Count; $p++) {
        $i = $rest[$p]
        if ([string]$Rows[$i].kind -cne 'ticket') { continue }
        $repo = [string]$Rows[$i].repo
        if (-not $slotsOf.Contains($repo)) { $slotsOf[$repo] = [Collections.Generic.List[int]]::new() }
        $slotsOf[$repo].Add($p)
    }
    foreach ($repo in @($slotsOf.Keys)) {
        $slots = $slotsOf[$repo]
        $members = @(foreach ($p in $slots) { $rest[$p] })
        $memberSet = [Collections.Generic.HashSet[int]]::new([int[]]$members)
        # Preference: the heavier first in the order graph - blockers, then the rest, then the release rows that wait on
        # them; ties keep the file's order.
        $pref = @($members | Sort-Object -Stable -Property @{ Expression = { -$orderWeight[$_] } }, @{ Expression = { $_ } })
        # The rows of this repository each row waits on, directly or through rows of other repositories: a waiting row
        # never stands above any of them, so the move of (3) never has to break this order.
        $waitsHere = @{}
        $heldHere = @{}
        foreach ($m in $members) { $heldHere[$m] = [Collections.Generic.List[int]]::new() }
        foreach ($m in $members) {
            $seen = [Collections.Generic.HashSet[int]]::new()
            $todo = [Collections.Generic.Queue[int]]::new()
            foreach ($x in $ordBlockers[$m]) { if ($seen.Add($x)) { $todo.Enqueue($x) } }
            while ($todo.Count -gt 0) {
                $x = $todo.Dequeue()
                foreach ($y in $ordBlockers[$x]) { if ($y -ne $m -and $seen.Add($y)) { $todo.Enqueue($y) } }
            }
            $count = 0
            foreach ($x in $seen) { if ($memberSet.Contains($x)) { $count++; $heldHere[$x].Add($m) } }
            $waitsHere[$m] = $count
        }
        # Kahn over those waits, always taking the most preferred row that waits on no open row here.
        $done = [Collections.Generic.HashSet[int]]::new()
        $placed = [Collections.Generic.List[int]]::new()
        while ($placed.Count -lt $members.Count) {
            $pick = -1
            foreach ($m in $pref) { if (-not $done.Contains($m) -and $waitsHere[$m] -eq 0) { $pick = $m; break } }
            if ($pick -lt 0) { foreach ($m in $pref) { if (-not $done.Contains($m)) { $pick = $m; break } } }
            $null = $done.Add($pick); $placed.Add($pick)
            foreach ($h in $heldHere[$pick]) { $waitsHere[$h]-- }
        }
        for ($k = 0; $k -lt $slots.Count; $k++) { $rest[$slots[$k]] = $placed[$k] }
    }
    $seq = [Collections.Generic.List[int]]::new()
    $seq.AddRange($pinned)
    $seq.AddRange($rest)

    # (3) A blocker below a row it holds moves up, with its own blockers below that place, heavier blockers first. A
    # pinned row stays first (item D (1)): it is never a target, so nothing moves above it; its own wait is the lift's.
    # Each move leaves no new row above its blocker, so the loop ends; the guard only bounds a broken input.
    $guard = 0
    $limit = 4 * $n + 16
    while ($guard -lt $limit) {
        $guard++
        $pos = @{}
        for ($k = 0; $k -lt $seq.Count; $k++) { $pos[$seq[$k]] = $k }
        $best = -1; $bestTarget = -1
        foreach ($b in $seq) {
            $target = -1
            if ($isPinned[$b]) { continue }
            foreach ($w in $ordHolds[$b]) { if (-not $isPinned[$w] -and $pos[$w] -lt $pos[$b] -and ($target -lt 0 -or $pos[$w] -lt $target)) { $target = $pos[$w] } }
            if ($target -lt 0) { continue }
            if ($best -lt 0 -or $orderWeight[$b] -gt $orderWeight[$best]) { $best = $b; $bestTarget = $target }
        }
        if ($best -lt 0) { break }
        # The row, every blocker of it, directly or through others, that stands at or below the target place, and every
        # row of a moved row's own repository between the target and it: (2) put those before it (they are not lighter),
        # so they move with it and the order of (2) holds in the file - arranging an arranged file changes nothing.
        $anchor = $seq[$bestTarget]
        $move = [Collections.Generic.HashSet[int]]::new()
        $todo = [Collections.Generic.Queue[int]]::new()
        $todo.Enqueue($best); $null = $move.Add($best)
        while ($todo.Count -gt 0) {
            $x = $todo.Dequeue()
            foreach ($y in $ordBlockers[$x]) { if ($y -ne $anchor -and $pos[$y] -ge $bestTarget -and $move.Add($y)) { $todo.Enqueue($y) } }
            for ($k = $bestTarget + 1; $k -lt $pos[$x]; $k++) {
                $z = $seq[$k]
                if ([string]$Rows[$z].kind -ceq 'ticket' -and [string]$Rows[$z].repo -ceq [string]$Rows[$x].repo -and $move.Add($z)) { $todo.Enqueue($z) }
            }
        }
        # Inside the moved group: blockers first, a repository's rows in their current order, otherwise the current
        # order. The two never disagree (see the order graph); were they to, the blockers would win.
        $group = @($move | Sort-Object { $pos[$_] })
        $gDone = [Collections.Generic.HashSet[int]]::new()
        $gOrder = [Collections.Generic.List[int]]::new()
        while ($gOrder.Count -lt $group.Count) {
            $pick = -1; $loose = -1
            foreach ($g in $group) {
                if ($gDone.Contains($g)) { continue }
                $ready = $true
                foreach ($b in $ordBlockers[$g]) { if ($move.Contains($b) -and -not $gDone.Contains($b)) { $ready = $false; break } }
                if (-not $ready) { continue }
                if ($loose -lt 0) { $loose = $g }
                $inOrder = $true
                foreach ($h in $group) {
                    if ($pos[$h] -ge $pos[$g]) { break }
                    if (-not $gDone.Contains($h) -and [string]$Rows[$h].repo -ceq [string]$Rows[$g].repo) { $inOrder = $false; break }
                }
                if ($inOrder) { $pick = $g; break }
            }
            if ($pick -lt 0) { $pick = $loose }
            if ($pick -lt 0) { foreach ($g in $group) { if (-not $gDone.Contains($g)) { $pick = $g; break } } }
            $null = $gDone.Add($pick); $gOrder.Add($pick)
        }
        $kept = [Collections.Generic.List[int]]::new()
        foreach ($x in $seq) { if (-not $move.Contains($x)) { $kept.Add($x) } }
        # The target row is not moved (it waits on $best), so its index among the kept rows is where the group goes.
        $at = $kept.IndexOf($anchor)
        if ($at -lt 0) { break }
        $kept.InsertRange($at, $gOrder)
        $seq = $kept
    }

    $finalPos = @{}
    for ($k = 0; $k -lt $seq.Count; $k++) { $finalPos[$seq[$k]] = $k }
    $violations = 0
    for ($w = 0; $w -lt $n; $w++) { foreach ($b in $blockersOf[$w]) { if ($finalPos[$b] -gt $finalPos[$w]) { $violations++ } } }
    $weights = @{}
    for ($i = 0; $i -lt $n; $i++) { if ([string]$Rows[$i].kind -ceq 'ticket') { $weights[[string]$Rows[$i].key] = $weight[$i] } }
    return @{ order = [int[]]$seq.ToArray(); weights = $weights; cycles = [string[]]$cycles.ToArray(); violations = $violations }
}

function Sort-PqQueueByDependency {
    param([Parameter(Mandatory)][string]$Path, [hashtable]$Edges = @{}, [switch]$Log, [scriptblock]$BeforeRename)
    $script:PqDependencyArrange = @{ moved = 0; cycles = @(); violations = 0 }
    $r = Write-PqQueueText -Path $Path -Log:$Log -BeforeRename $BeforeRename -Edit {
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
        for ($i = $start; $i -lt $end; $i++) {
            $p = Get-PqQueueLine $lines[$i]
            if ($p.type -eq 'heading') { $package = $p.package; continue }
            if ($p.type -eq 'row') {
                $key = if ($null -eq $p.id) { $p.repo } else { "$($p.repo):$($p.id)" }
                $rows.Add([pscustomobject]@{ text = $lines[$i]; repo = $p.repo; kind = $p.kind; key = $key; package = $package; pos = $rows.Count
                        pinned = (Test-PqPinnedRowText $lines[$i]); release = (Test-PqReleaseSlug (Get-PqQueueRowSlug $lines[$i])) })
                continue
            }
            if ($lines[$i].Trim().Length -gt 0) { $others.Add($lines[$i]) }
        }
        # The reader's order (rule 44): package, then line.
        $reader = @($rows | Sort-Object -Stable -Property package, pos)
        $res = Get-PqDependencyOrder -Rows $reader -Edges $Edges
        $body = [Collections.Generic.List[string]]::new()
        $body.Add('1')
        $prev = $null
        $moved = 0
        for ($k = 0; $k -lt $res.order.Count; $k++) {
            $row = $reader[$res.order[$k]]
            if ($null -ne $prev -and $row.repo -cne $prev) { $body.Add('') }
            $body.Add($row.text)
            $prev = $row.repo
            if ($row.pos -ne $k) { $moved++ }
        }
        if ($others.Count -gt 0) { $body.Add(''); $body.AddRange($others) }
        if ($end -lt $lines.Count) { $body.Add('') }
        $script:PqDependencyArrange = @{ moved = $moved; cycles = $res.cycles; violations = $res.violations }
        $old = $lines.GetRange($start, $end - $start)
        if (($old -join "`n") -ceq ($body -join "`n")) { return $false }
        $lines.RemoveRange($start, $end - $start)
        $lines.InsertRange($start, [string[]]$body.ToArray())
        return $true
    }
    $r.moved = if ($r.changed) { $script:PqDependencyArrange.moved } else { 0 }
    $r.cycles = $script:PqDependencyArrange.cycles
    $r.violations = $script:PqDependencyArrange.violations
    return $r
}

function Invoke-PqDependencyArrange {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Registry, [switch]$Log)
    if (-not [IO.File]::Exists($Path)) { return @{ ok = $false; changed = $false; moved = 0; error = 'QueueFileMissing'; message = "no queue file at $Path; run 'pq queue -Init'"; hash = $null } }
    $q = Read-PqQueueFile -Path $Path
    $keys = [string[]]@(@($q.rows) | Where-Object { $_.kind -ceq 'ticket' } | ForEach-Object { "$($_.repo):$($_.id)" })
    $deps = Get-PqQueueDependencies -Registry $Registry -Keys $keys
    $r = Sort-PqQueueByDependency -Path $Path -Edges $deps.edges -Log:$Log
    $r.unreadable = @($deps.unreadable).Count
    $r.edges = @($deps.edges.Keys).Count
    return $r
}
