# The qualified blocker of the portfolio (TASK-FLOW rule 52; S0016 R28; S0042): `Blocker: <repoKey>:<id>` in a spec or
# in the ledger's statusNote names a ticket of another registered repository that holds this one back.
#
# Dot-source this file after registry.ps1 and ledger-watch.ps1; it defines functions only, sets no preference and prints
# nothing. It keeps no state: the loop holds the tickets it found blocked and asks again on every turn.
#
#   Get-PqXrepoBlockers -SpecText <text> [-StatusNote <text>]
#       the distinct `repoKey:id` pairs of every `Blocker:` / `Блокер:` token in qualified form, in file order (then
#       statusNote). A local token (`Blocker: S0012`) is not one and is left to the repository's own picker.
#   Get-PqXrepoBlock -Registry <registry> -RepoKey <key> -TicketId <id>
#       $null when the ticket names no qualified blocker or every one is released; else @{ blocker; state; status; why }
#       for the first that holds it. state is open, unreadable, unknownKey or cycle (EVENTS.md xrepo.resolve); only a
#       released blocker lets the ticket go, so a typo in a key or an unreadable ledger keeps the ticket out and says why.
#
# Released means what the repository's own picker means for a local blocker (`Test-BlockerReleased` of
# spec_catalog/_status-sets.ps1): Archived, or Implemented / Verified / BlockNeedUserTest with its tactical plan finished
# when the plan carries a `**Phases:** N / M done` counter. The waiting ticket adds nothing (TASK-FLOW 0.54). That file is loaded in a module of its own, because it pulls in
# _profile.ps1, which caches one project root, and the dispatcher serves many repositories.
# Both the spec file and the ledger's statusNote are read (S0042): a ticket parked in BlockByOtherTask on a qualified
# cross-repo blocker may record `Blocker: <repoKey>:<id>` in either channel (rule 52).

$script:PqStatusSets = New-Module -ArgumentList (Join-Path $PSScriptRoot '..\..\spec_catalog\_status-sets.ps1') -ScriptBlock {
    param($StatusSets)
    . $StatusSets
    Export-ModuleMember -Function Test-BlockerReleased, Get-SpecWaitFor, Test-RowPublished
}

# The token reader is the closing gate's (spec_catalog/_blocker-links.ps1), so the dispatcher and the gate read the
# same tokens and the same id lists (rules 9 and 52, S0082, CANONR-0525).
. (Join-Path $PSScriptRoot '..\..\spec_catalog\_blocker-links.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

function Get-PqXrepoBlockers([string]$SpecText, [string]$StatusNote = '') {
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $pairs = [Collections.Generic.List[string]]::new()
    foreach ($src in @($SpecText, $StatusNote)) {
        if (-not $src) { continue }
        if ($src.IndexOf('blocker', [StringComparison]::OrdinalIgnoreCase) -lt 0 -and
            $src.IndexOf('блокер', [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        foreach ($item in @(Get-BlockerTokenItems $src)) {
            if (-not $item.Key) { continue }
            $pair = $item.Key + ':' + $item.Id
            if ($seen.Add($pair)) { $pairs.Add($pair) }
        }
    }
    return [string[]]@($pairs)
}

function Get-PqXrepoStatusNote([string]$Root, [string]$Id, [hashtable]$Cache = $null) {
    if (-not $Root -or -not $Id) { return '' }
    try {
        # ReadAllLines, never a foreach over [IO.File]::ReadLines left by return or break: PowerShell does not dispose
        # that enumerator, and the handle left open in this long-lived process refused the robot's status write into
        # this very ledger. The lines are kept in the walk's snapshot cache, so one walk reads each ledger once.
        $ck = "lines|$Root"
        if ($null -ne $Cache -and $Cache.ContainsKey($ck)) {
            $lines = $Cache[$ck]
        }
        else {
            $ledger = [string](Get-PqRepoPaths -RepoPath $Root).Ledger
            $lines = @(if ([IO.File]::Exists($ledger)) { Get-SzaFileDoTextLines -Path $ledger }) # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
            if ($null -ne $Cache) { $Cache[$ck] = $lines }
        }
        $needle = '"id":"' + $Id + '"'
        foreach ($line in $lines) {
            if ($line.IndexOf($needle, [StringComparison]::Ordinal) -lt 0) { continue }
            if ($line.IndexOf('"statusNote"', [StringComparison]::Ordinal) -lt 0) { return '' }
            $row = ConvertFrom-Json -InputObject $line -DateKind String -NoEnumerate
            return [string]$row.statusNote
        }
    } catch { }
    return ''
}

# Whether the active ledger row records a shipment; an archived blocker releases without it.
function Test-PqXrepoPublished([string]$Root, [string]$Id, [hashtable]$Cache = $null) {
    if (-not $Root -or -not $Id) { return $false }
    try {
        $ck = "lines|$Root"
        if ($null -ne $Cache -and $Cache.ContainsKey($ck)) { $lines = $Cache[$ck] }
        else {
            $ledger = [string](Get-PqRepoPaths -RepoPath $Root).Ledger
            $lines = @(if ([IO.File]::Exists($ledger)) { Get-SzaFileDoTextLines -Path $ledger }) # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
            if ($null -ne $Cache) { $Cache[$ck] = $lines }
        }
        $needle = '"id":"' + $Id + '"'
        foreach ($line in $lines) {
            if ($line.IndexOf($needle, [StringComparison]::Ordinal) -lt 0) { continue }
            $row = ConvertFrom-Json -InputObject $line -DateKind String -NoEnumerate
            return [bool](& $script:PqStatusSets { param($r) Test-RowPublished -Row $r } $row)
        }
    } catch { }
    return $false
}

# The ledger record and the absolute spec path of one ticket, or $null.
# The spec files of one ledger snapshot, read with one FileDO call before the walk opens them one by one (CANONR-0818).
function Add-PqSnapshotSpecCache($Snapshot) {
    if ($null -eq $Snapshot -or -not $Snapshot.complete -or -not (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache')) { return }
    $files = @(foreach ($t in $Snapshot.tickets.Values) {
            # A closed ticket is rarely opened by the walk, and an archive holds thousands of them.
            if ($t.file -and [string]$t.status -cnotin @('Verified', 'Archived')) {
                try { Resolve-PqRepoPathValue $Snapshot.root ([string]$t.file) } catch { }
            }
        })
    Add-SzaFileDoTextCache -Path $files
}

function Get-PqXrepoTicket($Repo, [string]$Id, [hashtable]$Snapshots) {
    $key = [string]$Repo.key
    $archiveKey = "archive|$key"
    if (-not $Snapshots.ContainsKey($key)) {
        try {
            $paths = Get-PqRepoPaths -RepoPath ([string]$Repo.path)
            $Snapshots[$key] = Get-PqLedgerSnapshot -Paths $paths -SkipArchive
            $Snapshots[$archiveKey] = $paths.Archive
        }
        catch { $Snapshots[$key] = $null }
        Add-PqSnapshotSpecCache $Snapshots[$key]
    }
    $snap = $Snapshots[$key]
    if ($null -eq $snap -or -not $snap.complete) { return $null }
    # Most blockers are active. Read the archive only on a miss, at most once in this walk.
    if (-not $snap.tickets.Contains($Id) -and $Snapshots.ContainsKey($archiveKey)) {
        Read-PqLedgerFile $snap $Snapshots[$archiveKey] $true
        $Snapshots.Remove($archiveKey)
        if (-not $snap.complete) { return $null }
    }
    # TASK-FLOW 0.37: a former id resolves to the ticket the prefix migration renamed.
    if (-not $snap.tickets.Contains($Id) -and $snap.PSObject.Properties['aliases'] -and $snap.aliases.ContainsKey($Id)) { $Id = $snap.aliases[$Id] }
    if (-not $snap.tickets.Contains($Id)) { return $null }
    $t = $snap.tickets[$Id]
    $file = if ($t.file) { Resolve-PqRepoPathValue $snap.root ([string]$t.file) } else { $null }
    $snProp = $snap.PSObject.Properties['statusNotes']
    $note = if ($null -ne $snProp -and $snProp.Value -is [Collections.IDictionary]) {
        if (([Collections.IDictionary]$snProp.Value).Contains($Id)) { [string]$snProp.Value[$Id] } else { '' }
    }
    else {
        Get-PqXrepoStatusNote $snap.root $Id $Snapshots
    }
    return @{ status = [string]$t.status; file = $file; statusNote = $note; root = $snap.root; id = $Id }
}

function Read-PqSpecText([string]$File) {
    if (-not $File -or -not [IO.File]::Exists($File)) { return '' } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    try { return (Get-SzaFileDoText -Path $File -PreserveEol) } catch { return '' }
}

function Get-PqXrepoSpecText([string]$File, [hashtable]$Cache = $null) {
    if (-not $File) { return '' }
    if ($null -ne $Cache) {
        $ck = "spec|$File"
        if ($Cache.ContainsKey($ck)) { return $Cache[$ck] }
        $txt = Read-PqSpecText $File
        $Cache[$ck] = $txt
        return $txt
    }
    return (Read-PqSpecText $File)
}

function Get-PqXrepoBlock {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][string]$RepoKey, [Parameter(Mandatory)][string]$TicketId,
        # Ledger snapshots shared across calls of ONE rank walk (the head filter asks once per queue row); omitted, each
        # call reads the ledgers afresh, as before.
        [hashtable]$Snapshots = $null)
    $snaps = if ($null -ne $Snapshots) { $Snapshots } else { @{} }
    $byKey = $null
    if ($null -ne $Snapshots) {
        $bkKey = "__byKey|$([Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($Registry))"
        $cachedBk = $Snapshots[$bkKey]
        if ($null -ne $cachedBk -and [object]::ReferenceEquals($cachedBk.reg, $Registry)) {
            $byKey = $cachedBk.map
        }
        else {
            $byKey = @{}
            foreach ($r in @($Registry.repos)) { $byKey[[string]$r.key] = $r }
            $Snapshots[$bkKey] = @{ reg = $Registry; map = $byKey }
        }
    }
    else {
        $byKey = @{}
        foreach ($r in @($Registry.repos)) { $byKey[[string]$r.key] = $r }
    }
    if (-not $byKey.ContainsKey($RepoKey)) { return $null }
    $self = Get-PqXrepoTicket $byKey[$RepoKey] $TicketId $snaps
    if ($null -eq $self) { return $null }
    $spec = Get-PqXrepoSpecText $self.file $snaps
    foreach ($pair in @(Get-PqXrepoBlockers $spec $self.statusNote)) {
        $bKey, $bId = $pair -split ':', 2
        if ($bKey -ceq $RepoKey -and $bId -ceq $TicketId) { continue }
        if (-not $byKey.ContainsKey($bKey)) { return @{ blocker = $pair; state = 'unknownKey'; status = $null; why = "no registered repository '$bKey'" } }
        $b = Get-PqXrepoTicket $byKey[$bKey] $bId $snaps
        if ($null -eq $b) { return @{ blocker = $pair; state = 'unreadable'; status = $null; why = "$pair is not in its ledger or archive, or the ledger cannot be read" } }
        $waitFor = & $script:PqStatusSets { param($x) Get-SpecWaitFor -SpecText $x } $spec
        $published = if ($waitFor -ceq 'published') { Test-PqXrepoPublished $b.root $b.id $snaps } else { $false }
        $released = & $script:PqStatusSets { param($s, $i, $f, $w, $p) Test-BlockerReleased -Status $s -Id $i -File $f -WaitFor $w -Published $p } $b.status $bId $b.file $waitFor $published
        if ($released) { continue }
        # A cycle never releases either way; it is named so the owner sees why. Followed through qualified tokens only,
        # at most ten hops.
        $start = "$RepoKey`:$TicketId"
        $at = $pair
        $file = $b.file
        $note = $b.statusNote
        $visited = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        for ($hop = 0; $hop -lt 10 -and $at; $hop++) {
            if (-not $visited.Add($at)) { break }
            $next = $null
            foreach ($p in @(Get-PqXrepoBlockers (Get-PqXrepoSpecText $file $snaps) $note)) {
                if ($p -ceq $start) { return @{ blocker = $pair; state = 'cycle'; status = $b.status; why = "$start and $pair block each other" } }
                $nKey, $nId = $p -split ':', 2
                if ($byKey.ContainsKey($nKey)) {
                    $n = Get-PqXrepoTicket $byKey[$nKey] $nId $snaps
                    if ($null -ne $n) { $next = $p; $file = $n.file; $note = $n.statusNote; break }
                }
            }
            $at = $next
        }
        $planNote = if ($b.status -cnotin @('Implemented', 'Verified', 'BlockNeedUserTest')) { '' }
        elseif ($waitFor) { ", the ticket waits until it is $waitFor" }
        else { ', its plan is not finished' }
        return @{ blocker = $pair; state = 'open'; status = $b.status; why = "$pair is $($b.status)$planNote" }
    }
    return $null
}

# Read-only preview of the dispatcher's blocker check. Re-rank with each blocked ticket excluded so the next
# eligible ticket can occupy its place, including tickets that appear only in the multi-slot plan.
function Get-PqXrepoFilteredRank {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][scriptblock]$Ranker, [hashtable]$Snapshots = @{})
    $blocked = [ordered]@{}
    while ($true) {
        $rank = & $Ranker ([string[]]@($blocked.Keys))
        $added = $false
        # A ranker that carries the head filter (Get-PqNextRank -CheckXrepo does) refuses blocked heads inside its walk and
        # lifts the root of their chain (TASK-FLOW 0.38 section 16); those refusals are listed here as well, without a
        # re-rank, because the rank already left them out.
        foreach ($hr in @($rank.headRefused)) {
            if ($null -eq $hr) { continue }
            $hk = "$($hr.repo):$($hr.id)"
            if (-not $blocked.Contains($hk)) { $blocked[$hk] = $hr.refusal }
        }
        foreach ($candidate in @($rank.candidates) + @($rank.plan)) {
            $key = "$($candidate.repo):$($candidate.id)"
            if ($blocked.Contains($key)) { continue }
            $reason = Get-PqXrepoBlock -Registry $Registry -RepoKey ([string]$candidate.repo) -TicketId ([string]$candidate.id) -Snapshots $Snapshots
            if ($null -ne $reason) { $blocked[$key] = $reason; $added = $true }
        }
        if (-not $added) { break }
    }
    $rank.excluded.xrepo = $blocked.Count
    $extra = @($blocked.Keys | ForEach-Object {
        $key = $_
        $repo, $id = $key -split ':', 2
        [ordered]@{ repo = $repo; why = "xrepo $id - $($blocked[$key].why)" }
    })
    $rank.skipped = @($rank.skipped) + $extra
    return $rank
}
