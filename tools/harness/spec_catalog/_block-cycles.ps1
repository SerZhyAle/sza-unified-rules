# Dependency cycles in the blocker graph (TASK-FLOW rule 69). Report only: nothing here moves a status or refuses.
# Compatible with PowerShell 7+.
#
# Dot-sourced by block-links.ps1; the walk itself knows nothing about ledgers, so check-block-note.ps1 can reuse it.
# A node is a string ('<repoKey>:<id>'); the caller's -GetBlockers block returns the nodes one node waits on.
# Needs _profile.ps1 loaded (the canon default ticket id pattern).

if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

# Every distinct elementary cycle reachable from -Start, each as 'a -> b -> a' beginning at its smallest node
# (ordinal), so a cycle reads the same whichever path or repository reached it. No depth cap: the visited set ends
# the walk. The enumeration is Johnson's: a dead end stays blocked, so a diamond is not walked once per path.
function Get-BlockCycles {
    param(
        [string[]] $Start,
        [Parameter(Mandatory)][scriptblock] $GetBlockers
    )
    $edges = [Collections.Generic.Dictionary[string, string[]]]::new([StringComparer]::Ordinal)
    $queue = [Collections.Generic.Queue[string]]::new()
    foreach ($s in @($Start)) { if ($s) { $queue.Enqueue($s) } }
    while ($queue.Count -gt 0) {
        $node = $queue.Dequeue()
        if ($edges.ContainsKey($node)) { continue }
        $next = [string[]]@(& $GetBlockers $node | Where-Object { $_ } | Select-Object -Unique)
        $edges[$node] = $next
        foreach ($n in $next) { if (-not $edges.ContainsKey($n)) { $queue.Enqueue($n) } }
    }

    $nodes = [string[]]@($edges.Keys)
    [Array]::Sort($nodes, [StringComparer]::Ordinal)
    $found = [Collections.Generic.List[string]]::new()
    foreach ($root in $nodes) {
        $state = @{
            root    = $root
            edges   = $edges
            found   = $found
            path    = [Collections.Generic.List[string]]::new()
            blocked = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            waiting = [Collections.Generic.Dictionary[string, Collections.Generic.HashSet[string]]]::new([StringComparer]::Ordinal)
        }
        $null = Find-BlockCycle $state $root
    }
    return $found.ToArray()
}

# The cycles through $State.root that use only nodes not smaller than it. -> $true when one was closed.
function Find-BlockCycle($State, [string] $Node) {
    $closed = $false
    $State.path.Add($Node)
    [void]$State.blocked.Add($Node)
    $next = @($State.edges[$Node] | Where-Object { [string]::CompareOrdinal($_, $State.root) -ge 0 })
    foreach ($n in $next) {
        if ($n -ceq $State.root) {
            $State.found.Add(((@($State.path) + $State.root) -join ' -> '))
            $closed = $true
        }
        elseif (-not $State.blocked.Contains($n)) {
            if (Find-BlockCycle $State $n) { $closed = $true }
        }
    }
    if ($closed) { Clear-BlockCycleNode $State $Node }
    else {
        foreach ($n in $next) {
            if (-not $State.waiting.ContainsKey($n)) { $State.waiting[$n] = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal) }
            [void]$State.waiting[$n].Add($Node)
        }
    }
    $State.path.RemoveAt($State.path.Count - 1)
    return $closed
}

function Clear-BlockCycleNode($State, [string] $Node) {
    [void]$State.blocked.Remove($Node)
    if (-not $State.waiting.ContainsKey($Node)) { return }
    $dependents = @($State.waiting[$Node])
    [void]$State.waiting.Remove($Node)
    foreach ($d in $dependents) { if ($State.blocked.Contains($d)) { Clear-BlockCycleNode $State $d } }
}

# The ticket id fragment (current and legacy patterns, without ^ / $) of the repository at $Root, for
# Get-BlockerLinks -TicketIdFragment on a foreign spec. An unreadable profile falls back to the canon default.
function Get-BlockRepoIdFragment([string] $Root) {
    $patterns = @([string]$Script:SzaProfileDefaults.grammar.ticketIdPattern)
    $file = Join-Path $Root '.sza-profile.json'
    if (Test-SzaFileDoPath -Path $file -PathType Leaf) {
        try {
            $doc = Get-SzaFileDoText -Path $file | ConvertFrom-Json
            $grammar = if ($doc.PSObject.Properties['grammar']) { $doc.grammar } else { $null }
            if ($grammar) {
                if ($grammar.PSObject.Properties['ticketIdPattern'] -and $grammar.ticketIdPattern) { $patterns[0] = [string]$grammar.ticketIdPattern }
                if ($grammar.PSObject.Properties['legacyTicketIdPatterns']) { $patterns += @($grammar.legacyTicketIdPatterns | Where-Object { $_ }) }
            }
        } catch { }
    }
    $cores = @($patterns | ForEach-Object { ([string]$_ -replace '^\^', '') -replace '\$$', '' } | Where-Object { $_ } | Select-Object -Unique)
    return '(?:' + (@($cores | ForEach-Object { "(?:$_)" }) -join '|') + ')'
}
