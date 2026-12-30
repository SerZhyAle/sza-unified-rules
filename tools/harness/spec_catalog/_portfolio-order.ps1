<# _portfolio-order.ps1 - the order of this repository's tickets in the portfolio queue file (TASK-FLOW rules 18 and 44).
   Dot-source it: two functions; with a clean dirty spool nothing is printed or written and no portfolio library is
   loaded (the picker runs many times per portfolio rank; block-links.ps1 reads the registry the same plain way).
   Get-PortfolioQueueOrder -ProjectRoot <path> [-PortfolioRoot <path>]  ->  @{ key; file; ids }
   ids: the ids of this repository's '<key>:<id>' rows above 'hold', in the reader's order of rule 44 (rows before
   the first heading, numbered packages ascending as integers, then '--'; inside a package, line order; a repeated
   id counts once, at its first line in the file, as Read-PqQueueFile counts it). Empty when the repository is not
   registered, a file is missing or unreadable, or the file names the repository by a bare key only. Nothing is
   excluded from a pick here.
   The row grammar is a copy of portfolio/lib/queue-file.ps1 ($script:PqQueueRowPattern, Get-PqQueueLine), as is
   RowPattern of the panel's PortfolioState.vb: change them together. #>
if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

# Flush pending dirty-spool markers before a reader trusts the queue order or blocker state (TASK-FLOW 0.88 section 63).
# Clean tree: one directory probe. The pq libraries load into a child scope only when a marker exists, and
# SZA_PQ_IN_FLUSH=1 covers the whole flush so no child it spawns flushes again. Fail-open: a stderr line, never a throw.
function Invoke-SzaDirtyAutoFlush {
    param([string] $PortfolioRoot = '')
    if ($env:SZA_PQ_IN_FLUSH -ceq '1') { return }
    $saved = $env:SZA_PQ_IN_FLUSH
    try {
        $root = $PortfolioRoot
        if ([string]::IsNullOrWhiteSpace($root)) { $root = [string]$env:SZA_PORTFOLIO_ROOT }
        if ([string]::IsNullOrWhiteSpace($root)) { $root = Join-Path (Join-Path $env:USERPROFILE '.sza') 'portfolio' }
        $dirty = [IO.Path]::Combine($root, 'run', 'dirty')
        if (-not [IO.Directory]::Exists($dirty)) { return } # native-guard: < 1 ms clean fast path
        if (-not [Linq.Enumerable]::Any([IO.Directory]::EnumerateFiles($dirty, '*.json'))) { return } # native-guard: < 1 ms clean fast path
        $env:SZA_PQ_IN_FLUSH = '1'
        $res = & {
            param($Lib, $Root)
            . (Join-Path $Lib 'paths.ps1')
            . (Join-Path $Lib 'queue-file.ps1')
            Invoke-PqDirtyFlush -PortfolioRoot $Root -Immediate
        } (Join-Path $PSScriptRoot '..\portfolio\lib') $root 3>$null   # stdout stays the caller's: callers parse it
        if ($null -ne $res -and -not $res.ok) { [Console]::Error.WriteLine("dirty auto-flush: $($res.error): $($res.message)") }
    } catch {
        [Console]::Error.WriteLine("dirty auto-flush failed: $($_.Exception.Message)")
    } finally {
        $env:SZA_PQ_IN_FLUSH = $saved
    }
}

function Get-PortfolioQueueOrder {
    param([Parameter(Mandatory)][string] $ProjectRoot, [string] $PortfolioRoot = '')
    $out = @{ key = $null; file = $null; ids = [string[]]@(); pinnedIds = [string[]]@() }
    try {
        $root = $PortfolioRoot
        if ([string]::IsNullOrWhiteSpace($root)) { $root = [string]$env:SZA_PORTFOLIO_ROOT }
        if ([string]::IsNullOrWhiteSpace($root)) { $root = Join-Path (Join-Path $env:USERPROFILE '.sza') 'portfolio' }
        $registryFile = Join-Path $root 'repos.json'
        if (-not (Test-SzaFileDoPath -Path $registryFile -PathType Leaf -DotNet)) { return $out }
        $registry = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $registryFile)
        $reposProp = $registry.PSObject.Properties['repos']
        if ($null -eq $reposProp) { return $out }
        $want = [IO.Path]::GetFullPath($ProjectRoot).TrimEnd('\', '/')
        foreach ($r in @($reposProp.Value)) {
            $k = $r.PSObject.Properties['key']; $p = $r.PSObject.Properties['path']
            if ($null -eq $k -or $null -eq $p -or -not $k.Value -or -not $p.Value) { continue }
            if ([IO.Path]::GetFullPath([string]$p.Value).TrimEnd('\', '/') -ieq $want) { $out.key = [string]$k.Value; break }
        }
        if (-not $out.key) { return $out }
        Invoke-SzaDirtyAutoFlush -PortfolioRoot $root
        $out.file = Join-Path $root 'PORTFOLIO_QUEUE.md'
        $pathsProp = $registry.PSObject.Properties['paths']
        $override = if ($null -ne $pathsProp -and $null -ne $pathsProp.Value) { $pathsProp.Value.PSObject.Properties['portfolioQueue'] } else { $null }
        if ($null -ne $override -and $override.Value) {
            $out.file = if ([IO.Path]::IsPathFullyQualified([string]$override.Value)) { [string]$override.Value } else { Join-Path $root ([string]$override.Value) }
        }
        if (-not (Test-SzaFileDoPath -Path $out.file -PathType Leaf -DotNet)) { return $out }
        # FileDO read-text opens shared so a sync renaming the file is not blocked.
        $text = Get-SzaFileDoText -Path $out.file
        $rows = [Collections.Generic.List[object]]::new()
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $package = [long]-1; $inHold = $false; $lineNo = 0
        foreach ($line in [regex]::Split($text, '\r?\n')) {
            $lineNo++
            $body = ($line -split '#', 2)[0].Trim()
            if ($body.Length -eq 0) { continue }
            if ($body -match '^\d+$') {
                $value = [long]0
                if (-not [long]::TryParse($body, [ref]$value) -or $value -eq [long]::MaxValue) { $value = [long]::MaxValue - 1 }
                $package = $value; $inHold = $false; continue
            }
            if ($body -ceq '--') { $package = [long]::MaxValue; $inHold = $false; continue }
            if ($body -ieq 'hold') { $inHold = $true; continue }
            if ($inHold) { continue }
            $m = [regex]::Match(($body -split '\s+', 2)[0], '^(?<repo>[a-z][a-z0-9-]*):(?<id>[^\s:#_*]+)(?:_[^\s#]*)?$')
            # A repeated id is dropped here, in file order and before the sort: its first line in the file is its place.
            if ($m.Success -and $m.Groups['repo'].Value -ceq $out.key -and $seen.Add($m.Groups['id'].Value)) {
                $isPinned = [regex]::IsMatch($line, '(?:^|\s)#\s*pin\b')
                $rows.Add([pscustomobject]@{ package = $package; line = $lineNo; id = $m.Groups['id'].Value; pinned = $isPinned })
            }
        }
        $sortedRows = @($rows | Sort-Object -Stable -Property package, line)
        $out.ids = [string[]]@($sortedRows | ForEach-Object { [string]$_.id })
        $out.pinnedIds = [string[]]@($sortedRows | Where-Object { $_.pinned } | ForEach-Object { [string]$_.id })
    } catch {
        $out.ids = [string[]]@()   # any doubt reads as "the queue file gives no order": the caller keeps the repository's own plan
        $out.pinnedIds = [string[]]@()
    }
    return $out
}

# Active red night-check fix ticket id for this repository from <portfolioRoot>/nightly.json (TASK-FLOW 0.94 section 69 A).
# Read-only and fail-soft: returns $null when nightly.json is absent/unreadable, the repository is unregistered, or
# the project's row has no active red night check with a ticket id.
function Get-PortfolioNightPriorityId {
    param([Parameter(Mandatory)][string] $ProjectRoot, [string] $PortfolioRoot = '', [string] $RepoKey = '')
    try {
        $root = $PortfolioRoot
        if ([string]::IsNullOrWhiteSpace($root)) { $root = [string]$env:SZA_PORTFOLIO_ROOT }
        if ([string]::IsNullOrWhiteSpace($root)) { $root = Join-Path (Join-Path $env:USERPROFILE '.sza') 'portfolio' }
        $nightlyFile = Join-Path $root 'nightly.json'
        if (-not [IO.File]::Exists($nightlyFile)) { return $null } # native-guard: < 1 ms fast path when nightly.json is absent
        $key = $RepoKey
        if ([string]::IsNullOrWhiteSpace($key)) {
            $registryFile = Join-Path $root 'repos.json'
            if (-not [IO.File]::Exists($registryFile)) { return $null } # native-guard: fast check before reading registry
            $registry = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $registryFile)
            $reposProp = $registry.PSObject.Properties['repos']
            if ($null -eq $reposProp) { return $null }
            $want = [IO.Path]::GetFullPath($ProjectRoot).TrimEnd('\', '/')
            foreach ($r in @($reposProp.Value)) {
                $k = $r.PSObject.Properties['key']; $p = $r.PSObject.Properties['path']
                if ($null -eq $k -or $null -eq $p -or -not $k.Value -or -not $p.Value) { continue }
                if ([IO.Path]::GetFullPath([string]$p.Value).TrimEnd('\', '/') -ieq $want) { $key = [string]$k.Value; break }
            }
        }
        if ([string]::IsNullOrWhiteSpace($key)) { return $null }
        $doc = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $nightlyFile) -AsHashtable -DateKind String
        if ($null -eq $doc -or $doc -isnot [Collections.IDictionary]) { return $null }
        $rows = $doc['rows']
        if ($null -eq $rows -or $rows -isnot [Collections.IDictionary] -or -not $rows.Contains($key)) { return $null }
        $row = $rows[$key]
        if ($null -eq $row -or $row -isnot [Collections.IDictionary]) { return $null }
        $state = if ($null -ne $row['state']) { [string]$row['state'] } else { '' }
        if ($state -ceq 'green') { return $null }
        $redSince = if ($null -ne $row['redSince']) { [string]$row['redSince'] } else { '' }
        if ($state -cne 'red' -and [string]::IsNullOrWhiteSpace($redSince)) { return $null }
        $rawTicket = $row['ticket']
        $ticketId = if ($null -ne $rawTicket) { ([string]$rawTicket).Trim() } else { '' }
        if ([string]::IsNullOrWhiteSpace($ticketId)) { return $null }
        return $ticketId
    } catch {
        return $null
    }
}
