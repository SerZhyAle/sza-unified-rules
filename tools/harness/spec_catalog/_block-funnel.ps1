# Blockers no robot will ever take, and how much waits behind each blocker (CANONR-0869). Report only: nothing here
# reads a file, moves a status or lifts a hold. Compatible with PowerShell 7+.
#
# Dot-sourced by block-links.ps1 and portfolio/lib/inbox.ps1. The caller gives the graph of unreleased blockers
# (node -> the nodes it waits on; a node is '<repoKey>:<id>'), the registry records and the queue file's held rows.

# The reason no robot takes $Node, or '' when one can: enabled false or hold true in the registry, or a row under
# `hold` in the queue file. -Repos are records with key and, where the registry names them, enabled and hold; a field
# that is absent is not judged. -QueueHeld are the held rows of Read-PqQueueFile.
function Get-BlockNeverOfferedWhy([string] $Node, $Repos, $QueueHeld) {
    $colon = $Node.IndexOf(':')
    if ($colon -le 0) { return '' }
    $key = $Node.Substring(0, $colon)
    $id = $Node.Substring($colon + 1)
    $why = [Collections.Generic.List[string]]::new()
    foreach ($r in @($Repos)) {
        if ($null -eq $r -or [string]$r.key -cne $key) { continue }
        $enabled = $r.PSObject.Properties['enabled']
        $hold = $r.PSObject.Properties['hold']
        if ($null -ne $enabled -and $null -ne $enabled.Value -and $enabled.Value -ne $true) { $why.Add('project disabled') }
        if ($null -ne $hold -and $hold.Value -eq $true) { $why.Add('registry hold') }
        break
    }
    foreach ($h in @($QueueHeld)) {
        if ($null -eq $h -or [string]$h.repo -cne $key) { continue }
        if (-not $h.id) { if (-not $why.Contains('project under queue hold')) { $why.Add('project under queue hold') } }
        elseif ([string]$h.id -ceq $id) { if (-not $why.Contains('queue hold')) { $why.Add('queue hold') } }
    }
    return ($why -join ', ')
}

# The repository key of a node, '' for a bare id: the ids of a repository the registry does not name.
function Get-BlockNodeRepo([string] $Node) {
    $colon = $Node.IndexOf(':')
    if ($colon -le 0) { return '' }
    return $Node.Substring(0, $colon)
}

# blocker -> every node behind it, directly or through others: a map of @{ holds; otherProjects }. otherProjects counts
# the waiting nodes of another repository than the blocker's.
function Get-BlockBehind([Collections.IDictionary] $Edges) {
    $waiters = [Collections.Generic.Dictionary[string, Collections.Generic.List[string]]]::new([StringComparer]::Ordinal)
    foreach ($node in @($Edges.Keys)) {
        foreach ($blocker in @($Edges[$node])) {
            if (-not $blocker) { continue }
            if (-not $waiters.ContainsKey($blocker)) { $waiters[$blocker] = [Collections.Generic.List[string]]::new() }
            $waiters[$blocker].Add($node)
        }
    }
    $out = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($blocker in $waiters.Keys) {
        $behind = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $queue = [Collections.Generic.Queue[string]]::new()
        $queue.Enqueue($blocker)
        while ($queue.Count -gt 0) {
            $node = $queue.Dequeue()
            if (-not $waiters.ContainsKey($node)) { continue }
            # A cycle leads back to the blocker itself, which does not wait behind itself.
            foreach ($w in $waiters[$node]) { if ($w -cne $blocker -and $behind.Add($w)) { $queue.Enqueue($w) } }
        }
        $own = Get-BlockNodeRepo $blocker
        $other = @($behind | Where-Object { (Get-BlockNodeRepo $_) -cne $own }).Count
        $out[$blocker] = [pscustomobject]@{ holds = $behind.Count; otherProjects = $other }
    }
    return , $out
}

# Every blocker of the graph no robot will take, the most held first, then by ref:
# @{ pair; status; why; holds; otherProjects }. -States maps a node to its status; a node it lacks reads 'unknown'.
function Get-BlockHeld([Collections.IDictionary] $Edges, $Repos, $QueueHeld, [Collections.IDictionary] $States) {
    $behind = Get-BlockBehind $Edges
    $found = [Collections.Generic.List[object]]::new()
    foreach ($blocker in $behind.Keys) {
        $why = Get-BlockNeverOfferedWhy $blocker $Repos $QueueHeld
        if (-not $why) { continue }
        # The indexer, not Contains: a generic dictionary hides IDictionary.Contains from PowerShell.
        $status = if ($null -ne $States -and $States[$blocker]) { [string]$States[$blocker] } else { 'unknown' }
        $found.Add([pscustomobject][ordered]@{ pair = $blocker; status = $status; why = $why
                holds = $behind[$blocker].holds; otherProjects = $behind[$blocker].otherProjects })
    }
    $found.Sort([Comparison[object]] {
            param($x, $y)
            if ($x.holds -ne $y.holds) { return $y.holds.CompareTo($x.holds) }
            return [string]::CompareOrdinal($x.pair, $y.pair)
        })
    return $found.ToArray()
}

# The one text of a held blocker, after the caller's own prefix.
function Format-BlockHeld($Held) {
    $other = if ($Held.otherProjects -gt 0) { ", $($Held.otherProjects) in other projects" } else { '' }
    return "$($Held.pair) ($($Held.status), $($Held.why)) holds $($Held.holds)$other"
}
