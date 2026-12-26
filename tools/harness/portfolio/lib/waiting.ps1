# The waiting dispatcher, in full (TASK-FLOW rules 41, 43, 58; S0016 R29-R34): what a poll looks at, when a change
# counts and why nothing is offerable.
#
# Dot-source this file after ledger-watch.ps1 and loop.ps1; it defines functions only, sets no preference and prints
# nothing.
#
#   Get-PqFingerprint -Registry <registry> [-PathsCache <hashtable>]
#       an ordered map part -> stamp of everything a change in which can make a ticket offerable: per enabled
#       repository its ledger, archive, ticket queue, ready and done files (size and write time), the names of the files
#       in its lease folder (a heartbeat rewrites a lease every few minutes and must not look like a change, a claim or a
#       release is a name), the shared stop file; and the registry, PORTFOLIO_QUEUE.md, the folder of agent holds and the
#       names of the resource tokens. A part is named '<repoKey>/<kind>' or '<kind>'.
#   Compare-PqFingerprint -Old <map> -New <map>
#       @{ changed; files = kinds; repos = keys } - the kinds are ledger, archive, queue, ready, done, leases, stop,
#       registry, portfolioQueue, holds, resources (the names of `poll.change`, rule 58).
#   Get-PqRankCacheExtraFingerprint [-Registry <registry>]
#       an ordered map of extra invalidation parts for run\rank-cache.json: STOP / STOP-* files, PAUSE,
#       devices\*.json names, run\session-hold-*.json and run\session-noyield-*.json names, and route-breaker state stamp.
#   Get-PqWaitReasons -Rank <rank result> -Dropped <n> -Xrepo <n> -Transient <hashtable> [-Thrash <n>]
#       the counts for `wait.enter` `why`: why each repository offered nothing, plus the tickets held back (dropped,
#       waiting on a blocker in another repository, a token, the owner's session, or the retry bound of offer-limit.ps1).

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

function Get-PqFileStamp([string]$Path) {
    try {
        $fi = [IO.FileInfo]::new($Path)
        if (-not $fi.Exists) { return '-' }
        return "$($fi.Length)/$($fi.LastWriteTimeUtc.Ticks)"
    }
    catch { return '?' }
}

function Get-PqDirNamesStamp([string]$Dir, [string]$Filter = '*') {
    try {
        if (-not $Dir -or -not [IO.Directory]::Exists($Dir)) { return '-' } # native-guard: polled by wait loops
        $names = @(Get-SzaFileDoChildFiles -Path $Dir -Filter $Filter -IncludeHidden | ForEach-Object Name)
        [Array]::Sort($names, [StringComparer]::Ordinal)
        return ($names -join ',')
    }
    catch { return '?' }
}

# The spec files of the tickets the loop has dropped (rule 43): the owner's edit of one lifts the drop (its write time), and
# nothing else in a fingerprint would show it. One part per repository, '<repoKey>/spec'.
function Get-PqDropFingerprint($Drops) {
    $byRepo = @{}
    foreach ($dk in @($Drops.Keys)) {
        $d = $Drops[$dk]
        $f = [string](Get-PqValue (Get-PqValue $d 'mark') 'specFile' '')
        if (-not $f) { continue }
        if (-not $byRepo.ContainsKey($d.repo)) { $byRepo[$d.repo] = [Collections.Generic.List[string]]::new() }
        $byRepo[$d.repo].Add("$($d.id)=$(Get-PqFileStamp $f)")
    }
    $out = [ordered]@{}
    foreach ($k in @($byRepo.Keys | Sort-Object)) { $out["$k/spec"] = (@($byRepo[$k] | Sort-Object) -join ';') }
    return $out
}

function Get-PqFingerprint {
    param([Parameter(Mandatory)]$Registry, [hashtable]$PathsCache, $Extra)
    if ($null -eq $PathsCache) { $PathsCache = @{} }
    $parts = [ordered]@{}
    if ($null -ne $Extra) { foreach ($k in @($Extra.Keys)) { $parts[[string]$k] = [string]$Extra[$k] } }
    $parts['registry'] = Get-PqFileStamp (Get-PqPath -Kind registry)
    $parts['portfolioQueue'] = Get-PqFileStamp (Get-PqQueuePath $Registry)
    $parts['holds'] = Get-PqDirNamesStamp (Get-PqPath -Kind holds) '*.json'
    try { $parts['quarantine'] = Get-PqFileStamp (Get-PqPath -Kind quarantine) } catch { }
    $parts['resources'] = (Get-PqDirNamesStamp (Get-PqResourceTokenDir 'build') '*.json') + '|' + (Get-PqDirNamesStamp (Get-PqResourceTokenDir 'emulator') '*.json') + '|' + (Get-PqDirNamesStamp (Get-PqResourceTokenDir 'stage') '*.json')
    foreach ($r in @($Registry.repos)) {
        if ((Get-PqValue $r 'enabled' $false) -ne $true) { continue }
        $k = [string]$r.key
        $rp = $null
        if ($PathsCache.ContainsKey($k)) { $rp = $PathsCache[$k] }
        else {
            try { $rp = Get-PqRepoPaths -RepoPath ([string]$r.path) } catch { $rp = $null }
            $PathsCache[$k] = $rp
        }
        if ($null -eq $rp) { $parts["$k/ledger"] = '?'; continue }
        $parts["$k/ledger"] = Get-PqFileStamp $rp.Ledger
        $parts["$k/archive"] = Get-PqFileStamp $rp.Archive
        $parts["$k/queue"] = Get-PqFileStamp $rp.Queue
        # Opening or moving release preparation changes what is offerable (TASK-FLOW section 57) and touches no other
        # watched file; it counts as a change of the queue, so `poll.change` keeps its names.
        $prep = Get-PqFileStamp (Join-Path (Split-Path -Parent ([string]$rp.Queue)) 'release-prep.json')
        if ($prep -cne '-') { $parts["$k/queue"] += "|$prep" }
        $parts["$k/ready"] = Get-PqFileStamp $rp.Ready
        $parts["$k/done"] = Get-PqFileStamp $rp.Done
        $parts["$k/leases"] = Get-PqDirNamesStamp $rp.LeasesDir '*.json'
        $parts["$k/stop"] = Get-PqFileStamp $rp.StopFile
    }
    return $parts
}

function Compare-PqFingerprint {
    param($Old, $New)
    $files = [Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    $repos = [Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    if ($null -eq $Old) { return @{ changed = $false; files = @(); repos = @() } }
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($n in @($Old.Keys)) { [void]$names.Add([string]$n) }
    foreach ($n in @($New.Keys)) { [void]$names.Add([string]$n) }
    foreach ($n in $names) {
        $a = if ($Old.Contains($n)) { [string]$Old[$n] } else { $null }
        $b = if ($New.Contains($n)) { [string]$New[$n] } else { $null }
        if ($a -ceq $b) { continue }
        $slash = $n.IndexOf('/')
        if ($slash -gt 0) { [void]$repos.Add($n.Substring(0, $slash)); [void]$files.Add($n.Substring($slash + 1)) }
        else { [void]$files.Add($n) }
    }
    return @{ changed = ($files.Count -gt 0); files = [string[]]@($files); repos = [string[]]@($repos) }
}

function Get-PqRankCacheExtraFingerprint {
    param($Registry = $null)
    $parts = [ordered]@{}
    $root = Get-PqRoot
    $runDir = Join-Path $root 'run'
    try {
        if (-not [IO.Directory]::Exists($root)) { # native-guard: polled by rank cache checks
            $parts['stops'] = '-'
        }
        else {
            $stopStamps = [Collections.Generic.List[string]]::new()
            foreach ($fi in @(Get-SzaFileDoChildFiles -Path $root -Filter 'STOP*' -IncludeHidden)) {
                $name = [string]$fi.Name
                if ($name -ceq 'STOP' -or $name.StartsWith('STOP-', [StringComparison]::Ordinal)) {
                    $stopStamps.Add("$name=$($fi.Length)/$($fi.LastWriteTimeUtc.Ticks)")
                }
            }
            if ($stopStamps.Count -eq 0) {
                $parts['stops'] = '-'
            }
            else {
                $arr = $stopStamps.ToArray()
                [Array]::Sort($arr, [StringComparer]::Ordinal)
                $parts['stops'] = ($arr -join ';')
            }
        }
    }
    catch { $parts['stops'] = '?' }
    $parts['pause'] = Get-PqFileStamp (Join-Path $root 'PAUSE')
    $parts['devices'] = Get-PqDirNamesStamp (Join-Path $root 'devices') '*.json'
    try {
        if (-not [IO.Directory]::Exists($runDir)) { # native-guard: polled by rank cache checks
            $parts['sessionHolds'] = '-'
            $parts['sessionNoYield'] = '-'
        }
        else {
            $holdNames = [Collections.Generic.List[string]]::new()
            $noYieldNames = [Collections.Generic.List[string]]::new()
            foreach ($fi in @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'session-*.json' -IncludeHidden)) {
                $name = [string]$fi.Name
                if ($name.StartsWith('session-hold-', [StringComparison]::OrdinalIgnoreCase)) {
                    $holdNames.Add($name)
                }
                elseif ($name.StartsWith('session-noyield-', [StringComparison]::OrdinalIgnoreCase)) {
                    $noYieldNames.Add($name)
                }
            }
            $hArr = $holdNames.ToArray()
            [Array]::Sort($hArr, [StringComparer]::Ordinal)
            $parts['sessionHolds'] = ($hArr -join ',')
            $nyArr = $noYieldNames.ToArray()
            [Array]::Sort($nyArr, [StringComparer]::Ordinal)
            $parts['sessionNoYield'] = ($nyArr -join ',')
        }
    }
    catch {
        $parts['sessionHolds'] = '?'
        $parts['sessionNoYield'] = '?'
    }
    try {
        $rb = Get-PqFileStamp (Get-PqPath -Kind runs)
        $rbState = Get-PqFileStamp (Join-Path $runDir 'route-breaker.json')
        if ($rbState -cne '-') { $rb = "$rb|$rbState" }
        $parts['routeBreaker'] = $rb
    }
    catch { $parts['routeBreaker'] = '?' }
    return $parts
}

function Get-PqWaitReasons {
    param($Rank, [int]$Dropped = 0, [int]$Xrepo = 0, $Transient = $null, [int]$Thrash = 0)
    $why = [ordered]@{}
    $add = { param($name, $n) if ($n -gt 0) { if ($why.Contains($name)) { $why[$name] += $n } else { $why[$name] = $n } } }
    if ($null -ne $Rank) {
        foreach ($s in @($Rank.skipped)) {
            $name = switch ([string]$s.why) { 'hold' { 'held' } 'heldByQueue' { 'held' } 'stopped' { 'held' } 'occupied' { 'occupied' } 'disabled' { $null } default { [string]$s.why } }
            if ($name) { & $add $name 1 }
        }
        $auto = $Rank.autoSkipReasons
        if ($null -ne $auto) {
            if ($auto -is [Collections.IDictionary]) { foreach ($k in $auto.Keys) { & $add ([string]$k) ([int]$auto[$k]) } }
            else { foreach ($p in $auto.PSObject.Properties) { & $add ([string]$p.Name) ([int]$p.Value) } }
        }
    }
    & $add 'dropped' $Dropped
    & $add 'xrepo' $Xrepo
    & $add 'thrash' $Thrash
    if ($null -ne $Transient) {
        foreach ($t in @($Transient.Values)) { & $add ([string]$t.why) 1 }
    }
    if ($why.Count -eq 0) { $why['none'] = 1 }
    return $why
}

function Get-PqWaitWords {
    # The counts of Get-PqWaitReasons in the owner's words, for the console only (S0103) - never for an event:
    # wait.enter keeps the keys of -Why. The event's one 'held' is split into held and frozen (Get-PqSkipWord in
    # rank.ps1), and a disabled repository, which the event does not count, is named; it replaces 'none'.
    param($Rank, $Why)
    $frozen = 0
    $disabled = 0
    if ($null -ne $Rank) {
        foreach ($s in @($Rank.skipped)) {
            if ($null -eq $s) { continue }
            $word = Get-PqSkipWord ([string]$s.why)
            if ($word -ceq 'frozen') { $frozen++ }
            elseif ($word -ceq 'disabled') { $disabled++ }
        }
    }
    $words = [ordered]@{}
    if ($null -ne $Why) {
        foreach ($k in @($Why.Keys)) {
            $name = [string]$k
            $n = [int]$Why[$k]
            if ($name -ceq 'held') {
                if (($n - $frozen) -gt 0) { $words['held'] = $n - $frozen }
                if ($frozen -gt 0) { $words['frozen'] = $frozen }
            }
            elseif ($name -cne 'none' -or $disabled -eq 0) { $words[$name] = $n }
        }
    }
    if ($frozen -gt 0 -and -not $words.Contains('frozen')) { $words['frozen'] = $frozen }
    if ($disabled -gt 0) { $words['disabled'] = $disabled }
    if ($words.Count -eq 0) { $words['none'] = 1 }
    return $words
}

