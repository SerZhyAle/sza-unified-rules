<#
.SYNOPSIS
    The back-link between a blocked ticket and its blockers, and the release of the tickets a blocker holds
    (TASK-FLOW rule 69).

.DESCRIPTION
    A ticket in BlockByOtherTask names its blockers (rule 9 and rule 52). This tool writes the other end of that
    wait into each blocker's spec file, and frees the waiting tickets when their blockers are released, inside one
    repository and across the registered repositories of the portfolio.

    The back-link is one line per waiting ticket under a `## Blocked tickets` heading of the BLOCKER's spec:

        - Blocks: <ref> | was: <status> | since: <yyyy-MM-dd>
        - Blocks: <ref> | was: <status> | since: <yyyy-MM-dd> | released: <yyyy-MM-dd> -> <status>

    <ref> is the waiting ticket's id when both tickets live in one repository, else <repoKey>:<id>. `was` is the
    status the waiting ticket had before it entered the block and is the status it is released to. A blocker at
    Implemented releases like a finished one (TASK-FLOW 0.54); an `at:` field an older line carries is ignored.

    Modes (one per call):

      -Link   -Id <waiting> [-Was <status>]
              Write or refresh the back-link in every blocker the waiting ticket names. update.ps1 and
              bulk-update.ps1 call this after a transition INTO BlockByOtherTask. A blocker that closes a
              dependency cycle gets no back-link, and the call exits 1.
      -Entry  -Id <waiting> -StatusNote <note>
              The entry gate of check-block-note.ps1: would entering BlockByOtherTask with this note close a
              dependency cycle? Prints the cycles through the ticket and writes nothing; exit 1 when there is one.
              SZA_BLOCK_LINKS=0 does not switch it off.
      -Release -Id <blocker>
              Check every ticket the blocker's open lines name; release each one whose blockers are all released,
              close the line of each one that is free or no longer blocked. update.ps1, bulk-update.ps1,
              close.ps1 and archive.ps1 call this after every status move of a ticket whose spec has open lines.
              While the blocker itself releases nothing, no waiting ticket is read: one line gives their number.
              The waiting tickets of another repository are checked by one process per repository.
      -Check  -Id <waiting> [-Was <status>]
              Release one waiting ticket of THIS repository if nothing holds it any more. A session that removed a
              Blocker: token by hand (the dependency ended for a reason no status shows) runs this.
              -Id and -Was also take comma-separated lists, matched by position (-Release uses this).
      -Sweep  [-AllRepos] [-CheckExternal]
              Every BlockByOtherTask ticket of this repository (or of every registered repository): write the
              missing back-links, then -Check it. How tickets blocked before rule 69 join it. With
              -CheckExternal, also run check-external-blocks.ps1 to re-check BlockExternal store/PR waits
              (omitted by default so normal sweeps stay offline).

    -Link and -Sweep also report every dependency cycle of the blocker graph the checked tickets reach, inside one
    repository and across them, as `block-links: CYCLE a -> b -> a` (nodes <repoKey>:<id>, each cycle once). The
    report moves no status; the refusal is -Entry's.

    -Sweep -DryRun also prints the chain roots of that graph, `block-links: ROOT <ref> (<status>) holds <n>`: a
    blocker with waiting tickets and no unreleased blocker of its own, n the distinct tickets waiting on it directly
    or through others; largest first, then by ref. A blocker that cannot be read has the status `unknown`. A root
    with waiting tickets in other repositories adds `, <m> in other projects`.

    -Sweep also prints every unreleased blocker no robot will take, dry or not, as
    `block-links: HELD <ref> (<status>, <why>) holds <n>[, <m> in other projects]`: a ticket or project row under
    `hold` in the portfolio queue file, registry `hold` or `enabled: false`. Report only. Without -AllRepos both
    reports count only what waits in this repository. With -AllRepos one combined list is printed at the end. A child
    of that sweep (SZA_BLOCK_LINKS_GRAPH=1) hands its graph to the parent as `BLOCKLINKS-GRAPH <json>` lines instead.

    -DryRun reports what would be written or moved and changes nothing.

    Set SZA_BLOCK_LINKS=0 to switch the automatic calls from the status tools off (the modes still run when
    called directly).

    Exit codes: 0 = done (including nothing to do); 1 = at least one waiting ticket could not be moved or a file
    could not be written, or (-Link, -Entry, -Sweep) a dependency cycle was found - reported, the rest still processed; 2 = bad invocation or unknown ticket.

    Compatible with PowerShell 7+. Prints plain lines; -Check also prints one machine line
    `BLOCKLINKS-RESULT <json>` per ticket for the parent -Release that launched it in another repository.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [switch] $Link,
    [switch] $Release,
    [switch] $Check,
    [switch] $Sweep,
    [switch] $Entry,
    [Alias('Note')]
    [string] $StatusNote,
    [string] $Id,
    [string] $Was,
    [switch] $AllRepos,
    [switch] $CheckExternal,
    [switch] $DryRun,
    [switch] $Help
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')
if ($Help) { Show-SzaHelp $PSCommandPath; exit 0 }

$modes = @($Link, $Release, $Check, $Sweep, $Entry | Where-Object { $_ })
if ($modes.Count -ne 1) {
    Write-Host 'block-links.ps1: give exactly one of -Link, -Release, -Check, -Sweep, -Entry (see -Help).' -ForegroundColor Red
    exit 2
}
if ($CheckExternal -and -not $Sweep) {
    Write-Host 'block-links.ps1: -CheckExternal is only valid with -Sweep (see -Help).' -ForegroundColor Red
    exit 2
}
if (-not $Sweep -and -not $Id) {
    Write-Host 'block-links.ps1: -Id is required for -Link, -Release, -Check and -Entry.' -ForegroundColor Red
    exit 2
}

. (Join-Path $PSScriptRoot '_lib.ps1')
. (Join-Path $PSScriptRoot '_blocker-links.ps1')
. (Join-Path $PSScriptRoot '_block-cycles.ps1')
. (Join-Path $PSScriptRoot '_block-funnel.ps1')
. (Join-Path $PSScriptRoot '_block-links-hook.ps1')

# Pending dirty markers first, so a standalone run judges current state (a no-op inside the flusher's own drain). The
# warm process of pqtickets runs the links of the write it has just made, so it does not wait for the queue (CANONR-1546).
if (($Check -or $Sweep -or $Link -or $Release) -and -not (Test-SzaTicketWarm)) {
    . (Join-Path $PSScriptRoot '_portfolio-order.ps1')
    Invoke-SzaDirtyAutoFlush
}

$script:ActiveStatuses = @('Draft', 'Approved', 'Tactical', 'In Progress', 'Partial', 'Broken')
$script:Failures = 0
$script:Today = (Get-Date).ToString('yyyy-MM-dd')
$script:PwshExe = [Environment]::ProcessPath
if (-not $script:PwshExe -or -not (Test-SzaFileDoPath -Path $script:PwshExe)) { $script:PwshExe = 'pwsh' }
$script:SelfRoot = [IO.Path]::GetFullPath((Get-SzaProjectRoot))

function Write-BlLine([string] $Text, [string] $Color = 'Gray') { Write-Host "block-links: $Text" -ForegroundColor $Color }

function Get-BlProp($Object, [string] $Name) {
    if ($null -eq $Object) { return $null }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return $null }
    return $p.Value
}

# ---------------------------------------------------------------- the portfolio registry (read-only)

function ConvertTo-BlPathKey([string] $Path) {
    if (-not $Path) { return '' }
    try { $full = [IO.Path]::GetFullPath($Path) } catch { $full = $Path }
    return $full.TrimEnd('\', '/').ToLowerInvariant()
}

$script:Registry = $null
$script:RegistryDoc = $null
function Get-BlRegistry {
    if ($null -ne $script:Registry) { return $script:Registry }
    $root = if ($env:SZA_PORTFOLIO_ROOT) { $env:SZA_PORTFOLIO_ROOT } else { Join-Path $env:USERPROFILE '.sza\portfolio' }
    $file = Join-Path $root 'repos.json'
    $repos = @()
    if (Test-SzaFileDoPath -Path $file -PathType Leaf) {
        try {
            $doc = Get-SzaFileDoText -Path $file | ConvertFrom-Json
            $script:RegistryDoc = $doc
            foreach ($r in @(Get-BlProp $doc 'repos')) {
                $key = [string](Get-BlProp $r 'key'); $path = [string](Get-BlProp $r 'path')
                if ($key -and $path) { $repos += [pscustomobject]@{ key = $key; path = $path; enabled = (Get-BlProp $r 'enabled'); hold = (Get-BlProp $r 'hold') } }
            }
        } catch { Write-BlLine "the portfolio registry $file cannot be read: $($_.Exception.Message)" 'Yellow' }
    }
    $script:Registry = $repos
    return $script:Registry
}

function Get-BlRepoPath([string] $Key) {
    foreach ($r in (Get-BlRegistry)) { if ($r.key -ceq $Key) { return $r.path } }
    return $null
}

function Get-BlKeyForRoot([string] $Root) {
    $want = ConvertTo-BlPathKey $Root
    foreach ($r in (Get-BlRegistry)) { if ((ConvertTo-BlPathKey $r.path) -eq $want) { return $r.key } }
    return $null
}

$script:SelfKey = Get-BlKeyForRoot $script:SelfRoot

# ---------------------------------------------------------------- records of this and of other repositories

# The lines of another repository's ledger, read once until the file changes (a release rewrites it).
$script:LedgerLines = @{}
function Get-BlLedgerLines([string] $File) {
    $info = [IO.FileInfo]::new($File)
    $stamp = "$($info.LastWriteTimeUtc.Ticks):$($info.Length)"
    $hit = $script:LedgerLines[$File]
    if (-not $hit -or $hit.stamp -cne $stamp) {
        $hit = @{ stamp = $stamp; lines = (Get-SzaFileDoTextLines -Path $File) }
        $script:LedgerLines[$File] = $hit
    }
    return , $hit.lines
}

# A record of another repository, read straight from its ledger and archive (rule 11) - never through this
# process's profile cache, which belongs to this repository. -> @{ id; status; statusNote; file (absolute) } or $null.
function Read-BlForeignRecord([string] $Root, [string] $TicketId) {
    # The canon defaults come from _profile.ps1's table, the one place they are written.
    $journal = [string]$Script:SzaProfileDefaults.paths.journal
    $archive = [string]$Script:SzaProfileDefaults.paths.journalArchive
    $profileFile = Join-Path $Root '.sza-profile.json'
    if (Test-SzaFileDoPath -Path $profileFile -PathType Leaf) {
        try {
            $p = Get-SzaFileDoText -Path $profileFile | ConvertFrom-Json
            $paths = Get-BlProp $p 'paths'
            if ($paths) {
                if (Get-BlProp $paths 'journal') { $journal = [string](Get-BlProp $paths 'journal') }
                if (Get-BlProp $paths 'journalArchive') { $archive = [string](Get-BlProp $paths 'journalArchive') }
            }
        } catch { }
    }
    $needle = '"id":"' + $TicketId + '"'
    # TASK-FLOW 0.37: the second walk finds a ticket the prefix migration renamed, by its `formerIds`.
    $alias = '"' + $TicketId + '"'
    $ledgerFiles = [string[]]@(@($journal, $archive) | ForEach-Object { if ([IO.Path]::IsPathRooted($_)) { $_ } else { Join-Path $Root $_ } })
    $ledgerExists = @(Test-SzaFileDoPaths -Path $ledgerFiles -PathType Leaf)
    foreach ($byAlias in @($false, $true)) {
        for ($li = 0; $li -lt $ledgerFiles.Count; $li++) {
            $file = $ledgerFiles[$li]
            if (-not $ledgerExists[$li]) { continue }
            # All lines at once: a foreach over ReadLines left by return keeps the foreign ledger open, and the child update.ps1
            # this process starts in that repository is then refused its write.
            foreach ($line in (Get-BlLedgerLines $file)) {
                if ($line.IndexOf($(if ($byAlias) { $alias } else { $needle }), [StringComparison]::Ordinal) -lt 0) { continue }
                try { $row = $line | ConvertFrom-Json } catch { continue }
                if ($byAlias) {
                    if (@(Get-BlProp $row 'formerIds') -notcontains $TicketId) { continue }
                } elseif ([string](Get-BlProp $row 'id') -cne $TicketId) { continue }
                $f = [string](Get-BlProp $row 'file')
                $abs = if (-not $f) { $null } elseif ([IO.Path]::IsPathRooted($f)) { $f } else { Join-Path $Root ($f -replace '/', '\') }
                return [pscustomobject]@{ id = [string](Get-BlProp $row 'id'); status = [string](Get-BlProp $row 'status'); statusNote = [string](Get-BlProp $row 'statusNote'); file = $abs; published = (Test-RowPublished -Row $row) }
            }
        }
    }
    return $null
}

function Read-BlLocalRecord([string] $TicketId) {
    $r = Find-Record -Id $TicketId
    if (-not $r) { return $null }
    $f = [string](Get-BlProp $r 'file')
    $abs = if ($f) { Resolve-SpecPath -PathRef $f } else { $null }
    return [pscustomobject]@{ id = [string]$r.id; status = [string]$r.status; statusNote = [string](Get-BlProp $r 'statusNote'); file = $abs; published = (Test-RowPublished -Row $r) }
}

function Read-BlText([string] $File) {
    if (-not $File) { return '' }
    $stored = Get-SzaFileDoStoredText (ConvertTo-SzaFileDoFullPath $File)
    if ($null -ne $stored) { return [string]$stored.Text }
    if (-not (Test-SzaFileDoPath -Path $File -PathType Leaf)) { return '' }
    try { return (Get-SzaFileDoText -Path $File) } catch { return '' }
}

# The blockers a waiting ticket names, resolved: @{ ref; key; id; root; record; released; why }.
# -Key/-Root name the repository that holds $Record when it is not this one.
function Get-BlBlockersOf($Record, [string] $Key = $script:SelfKey, [string] $Root = $script:SelfRoot) {
    $spec = Read-BlText $Record.file
    $waitFor = Get-SpecWaitFor -SpecText $spec
    $out = @()
    $foreign = (ConvertTo-BlPathKey $Root) -ne (ConvertTo-BlPathKey $script:SelfRoot)
    $grammar = @{}
    if ($foreign) { $grammar.TicketIdFragment = Get-BlockRepoIdFragment $Root }
    foreach ($b in @(Get-BlockerLinks -SpecText $spec -StatusNote $Record.statusNote -SelfId $Record.id @grammar)) {
        $rec = if ($foreign) { Read-BlForeignRecord $Root $b } else { Read-BlLocalRecord $b }
        $rel = if ($rec) { Test-BlockerReleased -Status $rec.status -Id $b -File $rec.file -WaitFor $waitFor -Published $rec.published } else { $false }
        $why = if ($rec) { "$b is $($rec.status)" } else { "$b is in neither the ledger nor the archive" }
        $out += [pscustomobject]@{ ref = $b; key = $Key; id = $b; root = $Root; record = $rec; released = [bool]$rel; why = $why }
    }
    foreach ($pair in @(Get-QualifiedBlockerLinks -SpecText $spec -StatusNote $Record.statusNote)) {
        $k, $i = $pair -split ':', 2
        if ($Key -and $k -ceq $Key -and $i -ceq $Record.id) { continue }
        if ($script:SelfKey -and $k -ceq $script:SelfKey) {
            $rec = Read-BlLocalRecord $i
            $rel = if ($rec) { Test-BlockerReleased -Status $rec.status -Id $i -File $rec.file -WaitFor $waitFor -Published $rec.published } else { $false }
            $why = if ($rec) { "$i is $($rec.status)" } else { "$i is in neither the ledger nor the archive" }
            $out += [pscustomobject]@{ ref = $pair; key = $k; id = $i; root = $script:SelfRoot; record = $rec; released = [bool]$rel; why = $why }
            continue
        }
        $at = Get-BlRepoPath $k
        if (-not $at) {
            $out += [pscustomobject]@{ ref = $pair; key = $k; id = $i; root = $null; record = $null; released = $false; why = "no registered repository '$k'" }
            continue
        }
        $rec = Read-BlForeignRecord $at $i
        # Test-BlockerReleased resolves a relative plan path against THIS project; the foreign file is absolute.
        $rel = if ($rec) { Test-BlockerReleased -Status $rec.status -Id $i -File $rec.file -WaitFor $waitFor -Published $rec.published } else { $false }
        $why = if ($rec) { "$pair is $($rec.status)" } else { "$pair is in neither its ledger nor its archive" }
        $out += [pscustomobject]@{ ref = $pair; key = $k; id = $i; root = $at; record = $rec; released = [bool]$rel; why = $why }
    }
    return $out
}

# ---------------------------------------------------------------- the section in a blocker's spec

$script:SectionHeading = '## Blocked tickets'
$script:LinePattern = '^(?<indent>[ \t]*)-[ \t]+Blocks:[ \t]*(?<ref>(?:[a-z][a-z0-9-]*:)?[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)(?<rest>[^\r\n]*)$'

function Read-BlFile([string] $Path) {
    $doc = Get-SzaFileDoTextExact -Path $Path
    $nl = if ($doc.LineEndings -eq 'crlf' -or $doc.Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    return [pscustomobject]@{ text = $doc.Text; bom = [bool]$doc.HasBom; nl = $nl }
}

function Write-BlFile([string] $Path, $Doc, [string] $Text) {
    $tmp = "$Path.blocklinks.tmp"
    # A back-link is bookkeeping about ANOTHER ticket, not an edit of this one, so the file keeps its last write
    # time: the readers that take a newer spec file for an edit (the idle hold's lift, TASK-FLOW rule 24; the
    # portfolio drop, rule 43) must not spend a pass on it. Best effort - a time that cannot be read or set
    # leaves the write as it always was.
    $stamp = $null
    try { if (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet) { $stamp = Get-SzaFileDoLastWriteTimeUtc -Path $Path } } catch { $stamp = $null }
    Set-SzaFileDoText -Path $tmp -Content $Text -Replace -Bom:([bool]$Doc.bom)
    Move-ReplaceFile -Source $tmp -Destination $Path
    if ($null -ne $stamp) { try { Set-SzaFileDoFileTime -Path $Path -LastWriteTimeUtc $stamp -Permanent -NoUndo } catch { } }
}

function Invoke-BlFileEdit([string] $File, [scriptblock] $Edit) {
    # Local and qualified dependents can write the same blocker from different catalog processes.
    # Hold the file's mutex across read and replace; never hold it across a status command.
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-BlPathKey $File))
    $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    $mutex = [Threading.Mutex]::new($false, "Sza-BlockLinks-$key")
    $acquired = $false
    try {
        try { $acquired = $mutex.WaitOne([TimeSpan]::FromSeconds(3)) }
        catch [Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) { throw "The back-links in $File are being updated." }
        & $Edit
    }
    finally {
        if ($acquired) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

# The section's line range in a list of lines: @{ start (heading index); end (exclusive) } or $null.
function Get-BlSectionRange([string[]] $Lines) {
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match '^##[ \t]+Blocked tickets[ \t]*$') {
            $end = $Lines.Count
            for ($j = $i + 1; $j -lt $Lines.Count; $j++) { if ($Lines[$j] -match '^#{1,2}[ \t]') { $end = $j; break } }
            return @{ start = $i; end = $end }
        }
    }
    return $null
}

function ConvertFrom-BlLine([string] $Line) {
    $m = [regex]::Match($Line, $script:LinePattern)
    if (-not $m.Success) { return $null }
    $fields = @{}
    foreach ($part in ($m.Groups['rest'].Value -split '\|')) {
        $kv = [regex]::Match($part, '^[ \t]*(?<k>[a-z]+)[ \t]*:[ \t]*(?<v>.*?)[ \t]*$')
        if ($kv.Success) { $fields[$kv.Groups['k'].Value] = $kv.Groups['v'].Value }
    }
    return [pscustomobject]@{ ref = $m.Groups['ref'].Value; was = $fields['was']; since = $fields['since']; released = $fields['released'] }
}

# The open (not released) lines of a blocker's spec.
function Get-BlOpenLines([string] $File) {
    if (-not $File -or -not (Test-SzaFileDoPath -Path $File -PathType Leaf)) { return @() }
    $doc = Read-BlFile $File
    $lines = $doc.text -split '\r?\n'
    $range = Get-BlSectionRange $lines
    if (-not $range) { return @() }
    $out = @()
    for ($i = $range.start + 1; $i -lt $range.end; $i++) {
        $l = ConvertFrom-BlLine $lines[$i]
        if ($l -and -not $l.released) { $out += $l }
    }
    return $out
}

# Add or refresh the open line of $Ref in $File. A known `was` on the old line survives a refresh without one.
function Set-BlBackLink([string] $File, [string] $Ref, [string] $WasStatus) {
    $doc = Read-BlFile $File
    $lines = [Collections.Generic.List[string]]::new([string[]]($doc.text -split '\r?\n'))
    $range = Get-BlSectionRange $lines.ToArray()
    $keepWas = $WasStatus
    $since = $script:Today
    $at = -1
    if ($range) {
        for ($i = $range.start + 1; $i -lt $range.end; $i++) {
            $l = ConvertFrom-BlLine $lines[$i]
            if ($l -and $l.ref -ceq $Ref -and -not $l.released) {
                $at = $i
                if (-not $keepWas -and $l.was) { $keepWas = $l.was }
                if ($l.since) { $since = $l.since }
                break
            }
        }
    }
    $new = "- Blocks: $Ref"
    if ($keepWas) { $new += " | was: $keepWas" }
    $new += " | since: $since"
    if ($at -ge 0) {
        if ($lines[$at] -ceq $new) { return 'unchanged' }
        $lines[$at] = $new
    }
    elseif ($range) {
        # After the last line of the section's list, or after the heading's intro paragraph.
        $insert = $range.end
        while ($insert -gt $range.start + 1 -and -not $lines[$insert - 1].Trim()) { $insert-- }
        $lines.Insert($insert, $new)
    }
    else {
        $block = @(
            $script:SectionHeading,
            '',
            'Tickets waiting on this one (TASK-FLOW rule 69). The status tools write a line when a ticket enters',
            '`BlockByOtherTask` and close it when that ticket is released; a moved status of this ticket triggers the check.',
            '',
            $new,
            ''
        )
        # Before an audit block, which is overwritten at the bottom of the spec; else at the end.
        $audit = -1
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^##[ \t]+(?:\d+\.[ \t]*)?Last Audit\b') { $audit = $i; break } }
        if ($audit -ge 0) {
            $lines.InsertRange($audit, [string[]]$block)
        }
        else {
            while ($lines.Count -gt 0 -and -not $lines[$lines.Count - 1].Trim()) { $lines.RemoveAt($lines.Count - 1) }
            $lines.Add('')
            $lines.AddRange([string[]]$block)
        }
    }
    if ($DryRun) { return 'would-write' }
    Write-BlFile $File $doc ($lines -join $doc.nl)
    return 'written'
}

function Close-BlBackLink([string] $File, [string] $Ref, [string] $Result) {
    $doc = Read-BlFile $File
    $lines = $doc.text -split '\r?\n'
    $range = Get-BlSectionRange $lines
    if (-not $range) { return $false }
    $changed = $false
    for ($i = $range.start + 1; $i -lt $range.end; $i++) {
        $l = ConvertFrom-BlLine $lines[$i]
        if ($l -and $l.ref -ceq $Ref -and -not $l.released) {
            $lines[$i] = $lines[$i].TrimEnd() + " | released: $($script:Today) -> $Result"
            $changed = $true
        }
    }
    if ($changed -and -not $DryRun) { Write-BlFile $File $doc ($lines -join $doc.nl) }
    return $changed
}

# ---------------------------------------------------------------- the modes

function Invoke-BlLink([string] $TicketId, [string] $WasStatus) {
    $rec = Read-BlLocalRecord $TicketId
    if (-not $rec) { Write-BlLine "$TicketId is not in this repository's ledger." 'Red'; return 2 }
    if ($rec.status -ne 'BlockByOtherTask') { return 0 }
    if ($WasStatus -and $script:ActiveStatuses -notcontains $WasStatus) { $WasStatus = '' }
    $blockers = @(Get-BlBlockersOf $rec)
    if ($blockers.Count -eq 0) { Write-BlLine "$TicketId names no blocker; nothing to link."; return 0 }
    $rc = 0
    $closing = Get-BlClosingNodes $rec.id (Get-BlCycles @($TicketId))
    foreach ($b in $blockers) {
        if ($b.record -and $closing.Contains((Get-BlNodeName $b.key $b.record.id))) {
            Write-BlLine "$TicketId -> $($b.ref): closes a dependency cycle; no back-link." 'Yellow'
            $rc = 1
            continue
        }
        if (-not $b.record -or -not $b.record.file) { Write-BlLine "$TicketId -> $($b.ref): no back-link ($($b.why))." 'Yellow'; continue }
        # A spec file that is not where the ledger names it is a state no retry mends. A failure here would keep
        # the repository's whole dirty marker, and every flush would run all its operations again.
        if (-not (Test-SzaFileDoPath -Path $b.record.file -PathType Leaf)) {
            Write-BlLine "$TicketId -> $($b.ref): no back-link (its spec file is missing: $($b.record.file))." 'Yellow'
            continue
        }
        $local =($b.root -and (ConvertTo-BlPathKey $b.root) -eq (ConvertTo-BlPathKey $script:SelfRoot))
        if ($local) { $ref = $TicketId }
        elseif ($script:SelfKey) { $ref = "$($script:SelfKey):$TicketId" }
        else { Write-BlLine "$TicketId -> $($b.ref): this repository is not in the portfolio registry, so the other repository cannot name it; no back-link." 'Yellow'; continue }
        try {
            $r = Invoke-BlFileEdit $b.record.file { Set-BlBackLink $b.record.file $ref $WasStatus }
            Write-BlLine "$($b.ref) <- Blocks: $ref ($r)"
        } catch {
            Write-BlLine "$($b.ref): cannot write the back-link into $($b.record.file): $($_.Exception.Message)" 'Yellow'
            $rc = 1
        }
    }
    return $rc
}

# The status a released ticket returns to when its line carries no `was`: by its tactical plan.
function Get-BlFallbackStatus($Record) {
    $counter = Get-TacticalPhaseCounter -File $Record.file
    if ($counter) {
        $done = [int](($counter -split '/')[0])
        if ($done -gt 0) { return 'In Progress' }
        return 'Tactical'
    }
    if ($Record.file) {
        $folder = $Record.file -replace '\.md$', ''
        if ($folder -ne $Record.file -and (Test-SzaFileDoPath -Path (Join-Path $folder 'INDEX.md'))) { return 'Tactical' }
    }
    return 'Draft'
}

# Release one waiting ticket of THIS repository if nothing holds it. -> @{ state; status; heldBy; message }
#   state: released | held | not-blocked | refused | missing
function Invoke-BlCheck([string] $TicketId, [string] $WasStatus) {
    $rec = Read-BlLocalRecord $TicketId
    if (-not $rec) { return [pscustomobject]@{ state = 'missing'; status = ''; heldBy = @(); message = "$TicketId is not in this repository's ledger or archive" } }
    if ($rec.status -cne 'BlockByOtherTask') { return [pscustomobject]@{ state = 'not-blocked'; status = $rec.status; heldBy = @(); message = "$TicketId is $($rec.status)" } }
    $blockers = @(Get-BlBlockersOf $rec)
    $holding = @($blockers | Where-Object { -not $_.released })
    if ($holding.Count -gt 0) {
        return [pscustomobject]@{ state = 'held'; status = $rec.status; heldBy = @($holding | ForEach-Object { $_.ref })
            message = (($holding | ForEach-Object { $_.why }) -join '; ') }
    }
    $target = if ($WasStatus -and $script:ActiveStatuses -contains $WasStatus) { $WasStatus } else { Get-BlFallbackStatus $rec }
    $freedBy = if ($blockers.Count -gt 0) { (($blockers | ForEach-Object { $_.why }) -join ', ') } else { 'no blocker is named any more' }
    if ($DryRun) { return [pscustomobject]@{ state = 'released'; status = $target; heldBy = @(); message = "would move $TicketId BlockByOtherTask -> $target ($freedBy)" } }
    $note = "Released $($script:Today) by TASK-FLOW rule 69: $freedBy."
    $update = Join-Path $PSScriptRoot 'update.ps1'
    $saved = $env:SZA_PROJECT_ROOT
    $refusal = ''
    # The `was` status first; when its gate refuses (an Approved whose spec lost its Owner inputs section), one
    # level down to Draft, which no gate guards - the ticket must become workable, and Draft is where a pass starts.
    foreach ($try in @($target, 'Draft' | Select-Object -Unique)) {
        try {
            $env:SZA_PROJECT_ROOT = $script:SelfRoot
            $out = if (Test-SzaTicketWarm) {
                Invoke-SzaWarmScript -Script $update -Parameters @{ Id = $TicketId; Status = $try; ExpectedStatus = 'BlockByOtherTask'; StatusNote = $note } | Out-String
            } else {
                & $script:PwshExe -NoProfile -File $update -Id $TicketId -Status $try -ExpectedStatus BlockByOtherTask -StatusNote $note 2>&1 | Out-String
            }
            $code = $LASTEXITCODE
        } finally { $env:SZA_PROJECT_ROOT = $saved }
        if ($code -eq 0) {
            $msg = "$TicketId BlockByOtherTask -> $try ($freedBy)"
            if ($refusal) { $msg += "; $target was refused: $refusal" }
            return [pscustomobject]@{ state = 'released'; status = $try; heldBy = @(); message = $msg }
        }
        $refusal = (($out -split '\r?\n') | Where-Object { $_.Trim() } | Select-Object -Last 1)
    }
    return [pscustomobject]@{ state = 'refused'; status = $rec.status; heldBy = @(); message = "update.ps1 refused $TicketId -> ${target}: $refusal" }
}

function Invoke-BlRelease([string] $TicketId) {
    $rec = Read-BlLocalRecord $TicketId
    if (-not $rec) { Write-BlLine "$TicketId is not in this repository's ledger." 'Red'; return 2 }
    $open = @(Get-BlOpenLines $rec.file)
    if ($open.Count -eq 0) { return 0 }
    # Every waiting ticket names this blocker, so while it releases nothing none of them needs reading.
    if (-not (Test-BlockerReleased -Status $rec.status -Id $rec.id -File $rec.file)) {
        Write-BlLine "$($rec.id) is $($rec.status) and releases nothing; waiting tickets left blocked: $($open.Count)."
        return 0
    }
    $rc = 0
    # The waiting tickets of other repositories, grouped: one process, and one read of each ledger, per repository.
    $foreign = [ordered]@{}
    foreach ($l in $open) {
        if (-not $l.ref.Contains(':')) { continue }
        $k, $i = $l.ref -split ':', 2
        if ($script:SelfKey -and $k -ceq $script:SelfKey) { continue }
        if (-not $foreign.Contains($k)) { $foreign[$k] = [Collections.Generic.List[object]]::new() }
        $foreign[$k].Add([pscustomobject]@{ ref = $l.ref; id = $i; was = [string]$l.was })
    }
    $checked = @{}
    $unchecked = @{}
    foreach ($k in $foreign.Keys) {
        $root = Get-BlRepoPath $k
        if (-not $root) {
            foreach ($w in $foreign[$k]) { $unchecked[$w.ref] = "no registered repository '$k'" }
            continue
        }
        $argv = @('-NoProfile', '-File', $PSCommandPath, '-Check', '-Id', (@($foreign[$k] | ForEach-Object { $_.id }) -join ','))
        $was = @($foreign[$k] | ForEach-Object { $_.was }) -join ','
        if ($was) { $argv += @('-Was', $was) }
        if ($DryRun) { $argv += '-DryRun' }
        $out = $null
        if (Test-SzaTicketWarm) {
            # CANONR-1546: a project whose write mode is `program` checks its own tickets in the program.
            . (Join-Path $PSScriptRoot '..\lib\ticket-write-client.ps1')
            $out = Get-SzaProgramBlockCheck -Harness (Split-Path -Parent $PSScriptRoot) -Root $root `
                -Id (@($foreign[$k] | ForEach-Object { $_.id }) -join ',') -Was $was -DryRun:$DryRun
        }
        if ($null -eq $out) {
            $saved = $env:SZA_PROJECT_ROOT; $savedProfile = $env:SZA_PROFILE_PATH
            try {
                $env:SZA_PROJECT_ROOT = $root; $env:SZA_PROFILE_PATH = $null
                $out = & $script:PwshExe @argv 2>&1 | Out-String
            } finally { $env:SZA_PROJECT_ROOT = $saved; $env:SZA_PROFILE_PATH = $savedProfile }
        }
        $byId = @{}
        foreach ($m in [regex]::Matches($out, 'BLOCKLINKS-RESULT (\{.*\})')) {
            $one = $m.Groups[1].Value | ConvertFrom-Json
            $byId[[string]$one.id] = $one
        }
        foreach ($w in $foreign[$k]) {
            if ($byId.ContainsKey($w.id)) { $checked[$w.ref] = $byId[$w.id] }
            else { $unchecked[$w.ref] = "the check in $root gave no result; $($out.Trim())" }
        }
    }
    foreach ($l in $open) {
        if ($unchecked.ContainsKey($l.ref)) { Write-BlLine "$($l.ref): $($unchecked[$l.ref]); line left open." 'Yellow'; $rc = 1; continue }
        $res = if ($checked.ContainsKey($l.ref)) { $checked[$l.ref] } else { Invoke-BlCheck ($l.ref -replace '^[^:]*:', '') $l.was }
        switch ($res.state) {
            'released' {
                Write-BlLine "$($l.ref) released: $($res.message)" 'Green'
                [void](Invoke-BlFileEdit $rec.file { Close-BlBackLink $rec.file $l.ref $res.status })
            }
            'not-blocked' {
                Write-BlLine "$($l.ref) is no longer blocked ($($res.status)); line closed."
                [void](Invoke-BlFileEdit $rec.file { Close-BlBackLink $rec.file $l.ref $res.status })
            }
            'held' { Write-BlLine "$($l.ref) stays blocked: $($res.message)" }
            'refused' { Write-BlLine "$($l.ref) NOT released: $($res.message)" 'Yellow'; $rc = 1 }
            default { Write-BlLine "$($l.ref): $($res.message); line left open." 'Yellow'; $rc = 1 }
        }
    }
    return $rc
}

function Invoke-BlSweep {
    $rc = 0
    # CANONR-1403: a stale damaged-file BlockQuestions wait holds downstream BlockByOtherTask
    # chains, so re-check it offline (never a compile) before evaluating them. -DryRun is
    # honored; rows are reported only, a failed row never fails the sweep. Under -AllRepos the
    # parent already re-checked every repository, so children guarded by SZA_DAMAGED_SWEEP_DONE skip.
    if ($env:SZA_DAMAGED_SWEEP_DONE -ne '1') {
        $damagedArgs = @{ NoCompile = $true }
        if ($DryRun) { $damagedArgs['DryRun'] = $true }
        try {
            $global:LASTEXITCODE = 0
            & (Join-Path $PSScriptRoot 'check-damaged-file-blocks.ps1') @damagedArgs | ForEach-Object { Write-BlLine "damaged-file: $_" }
        } catch { Write-BlLine "damaged-file re-check failed: $($_.Exception.Message)" 'Yellow' }
    }
    # foreach, not a pipeline: Read-Catalog hands back its array as one object.
    $blocked = @(foreach ($r in (Read-Catalog)) { if ([string]$r.status -ceq 'BlockByOtherTask') { $r } })
    if ($blocked.Count -eq 0) { Write-BlLine "no BlockByOtherTask ticket in $($script:SelfRoot)."; return 0 }
    foreach ($r in $blocked) {
        $id = [string]$r.id
        $lr = Invoke-BlLink $id ''
        if ($lr -ne 0) { $rc = 1 }
        $res = Invoke-BlCheck $id ''
        switch ($res.state) {
            'released' {
                Write-BlLine "$id released: $($res.message)" 'Green'
                # Close the lines this ticket's blockers carry for it.
                $self = if ($script:SelfKey) { "$($script:SelfKey):$id" } else { $id }
                foreach ($b in @(Get-BlBlockersOf (Read-BlLocalRecord $id))) {
                    if (-not $b.record -or -not $b.record.file) { continue }
                    $ref = if ($b.root -and (ConvertTo-BlPathKey $b.root) -eq (ConvertTo-BlPathKey $script:SelfRoot)) { $id } else { $self }
                    try { [void](Invoke-BlFileEdit $b.record.file { Close-BlBackLink $b.record.file $ref $res.status }) } catch { }
                }
            }
            'held' { Write-BlLine "$id stays blocked: $($res.message)" }
            'refused' { Write-BlLine "$id NOT released: $($res.message)" 'Yellow'; $rc = 1 }
            default { Write-BlLine "${id}: $($res.message)" 'Yellow' }
        }
    }
    return $rc
}

# ---------------------------------------------------------------- dependency cycles

# The graph the cycle walk read: node -> its unreleased blockers, and node -> ticket status.
$script:Edges = [Collections.Generic.Dictionary[string, string[]]]::new([StringComparer]::Ordinal)
$script:States = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)

# Print one line per chain root of $script:Edges. Cycle members have a blocker, so they are never a root.
function Write-BlRoots {
    $behind = Get-BlockBehind $script:Edges
    $sorted = [Collections.Generic.List[object]]::new()
    foreach ($root in $behind.Keys) {
        if ($script:Edges.ContainsKey($root) -and $script:Edges[$root].Count -gt 0) { continue }
        $sorted.Add([pscustomobject]@{ ref = $root; holds = $behind[$root].holds; otherProjects = $behind[$root].otherProjects })
    }
    $sorted.Sort([Comparison[object]] {
            param($x, $y)
            if ($x.holds -ne $y.holds) { return $y.holds.CompareTo($x.holds) }
            return [string]::CompareOrdinal($x.ref, $y.ref)
        })
    foreach ($r in $sorted) {
        $status = if ($script:States.ContainsKey($r.ref)) { $script:States[$r.ref] } else { 'unknown' }
        $other = if ($r.otherProjects -gt 0) { ", $($r.otherProjects) in other projects" } else { '' }
        Write-BlLine "ROOT $($r.ref) ($status) holds $($r.holds)$other"
    }
}

# Print one line per unreleased blocker of $script:Edges no robot will take (hold, disabled project).
function Write-BlHeld {
    if ($script:Edges.Count -eq 0) { return }
    $repos = @(Get-BlRegistry)
    $queueHeld = @()
    try {
        . (Join-Path $PSScriptRoot '..\portfolio\lib\queue-file.ps1')
        $queueHeld = @((Read-PqQueueFile -Path (Get-PqQueuePath $script:RegistryDoc)).held)
    } catch { Write-BlLine "the portfolio queue file cannot be read, its hold rows are not judged: $($_.Exception.Message)" 'Yellow' }
    foreach ($h in @(Get-BlockHeld $script:Edges $repos $queueHeld $script:States)) { Write-BlLine "HELD $(Format-BlockHeld $h)" 'Yellow' }
}

function Get-BlNodeName([string] $Key, [string] $TicketId) { if ($Key) { "${Key}:$TicketId" } else { $TicketId } }

# The blockers of ticket $TicketId that lie on one of $Cycles: the node following it on each.
function Get-BlClosingNodes([string] $TicketId, [string[]] $Cycles) {
    $self = Get-BlNodeName $script:SelfKey $TicketId
    $out = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($c in @($Cycles)) {
        $nodes = [string[]]($c -split ' -> ')
        $at = [Array]::IndexOf($nodes, $self)
        if ($at -ge 0) { [void]$out.Add($nodes[$at + 1]) }
    }
    return , $out
}

# Every cycle the named tickets of this repository reach through unreleased blockers. -Note, when given, stands for
# the recorded statusNote of those tickets, and they then count as unreleased whatever their status says now.
function Get-BlCycles([string[]] $TicketIds, [string] $Note) {
    $entering = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $known = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $start = @(foreach ($t in @($TicketIds)) {
        $rec = Read-BlLocalRecord $t
        if (-not $rec) { continue }
        $node = Get-BlNodeName $script:SelfKey $rec.id
        if ($Note) { $rec.statusNote = $Note; [void]$entering.Add($node) }
        $known[$node] = @{ record = $rec; key = $script:SelfKey; root = $script:SelfRoot }
        $node
    })
    $cycles = @(Get-BlockCycles -Start $start -GetBlockers {
        param($Node)
        $from = $known[$Node]
        if (-not $from) { return }
        $script:States[$Node] = [string]$from.record.status
        $blockedBy = @(foreach ($b in @(Get-BlBlockersOf $from.record $from.key $from.root)) {
            $name = if ($b.record) { Get-BlNodeName $b.key $b.record.id } else { Get-BlNodeName $b.key $b.id }
            if ($b.released -and -not $entering.Contains($name)) { continue }
            # An unreadable blocker is a node with no record: no blockers of its own, status unknown.
            if (-not $b.record) { $name; continue }
            # The record's own id, so a ticket named by a former id is still one node.
            if (-not $known.ContainsKey($name)) { $known[$name] = @{ record = $b.record; key = $b.key; root = $b.root } }
            $name
        })
        $script:Edges[$Node] = [string[]]@($blockedBy | Select-Object -Unique)
        $blockedBy
    })
    return $cycles
}

# Print every cycle of Get-BlCycles. -> 1 when one is found.
function Invoke-BlCycleReport([string[]] $TicketIds) {
    $cycles = @(Get-BlCycles $TicketIds)
    foreach ($c in $cycles) { Write-BlLine "CYCLE $c" 'Yellow' }
    if ($cycles.Count -gt 0) { return 1 }
    return 0
}

# ---------------------------------------------------------------- dispatch

if ($Sweep -and $AllRepos) {
    $rc = 0
    # A cross-repository cycle is found from every repository on it; print it once.
    # CANONR-1403: one offline damaged-file re-check across every repository before the
    # per-repository sweeps, so stale BlockQuestions waits unblock first and stop holding
    # downstream chains. Children skip their own run via SZA_DAMAGED_SWEEP_DONE.
    $damagedAllArgs = @{ AllRepos = $true; NoCompile = $true }
    if ($DryRun) { $damagedAllArgs['DryRun'] = $true }
    try {
        $global:LASTEXITCODE = 0
        & (Join-Path $PSScriptRoot 'check-damaged-file-blocks.ps1') @damagedAllArgs | ForEach-Object { Write-BlLine "damaged-file: $_" }
    } catch { Write-BlLine "damaged-file re-check failed: $($_.Exception.Message)" 'Yellow' }
    # A cross-repository cycle is found from every repository on it; print it once.
    $seenCycles = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $blRepos = @(Get-BlRegistry)
    $blPaths = [string[]]@($blRepos | ForEach-Object { [string]$_.path })
    $blExists = if ($blPaths.Count -gt 0) { @(Test-SzaFileDoPaths -Path $blPaths -PathType Container) } else { @() }
    for ($bi = 0; $bi -lt $blRepos.Count; $bi++) {
        $r = $blRepos[$bi]
        if (-not $blExists[$bi]) { Write-BlLine "$($r.key): folder missing, skipped." 'Yellow'; continue }
        Write-BlLine "== $($r.key) ($($r.path))" 'Cyan'
        $argv = @('-NoProfile', '-File', $PSCommandPath, '-Sweep')
        if ($DryRun) { $argv += '-DryRun' }
        $saved = $env:SZA_PROJECT_ROOT; $savedProfile = $env:SZA_PROFILE_PATH; $savedGraph = $env:SZA_BLOCK_LINKS_GRAPH
        $savedDamagedSweep = $env:SZA_DAMAGED_SWEEP_DONE
        try {
            $env:SZA_PROJECT_ROOT = $r.path; $env:SZA_PROFILE_PATH = $null
            $env:SZA_BLOCK_LINKS_GRAPH = '1'
            # The parent already re-checked every repository above: children stay quiet.
            $env:SZA_DAMAGED_SWEEP_DONE = '1'
            & $script:PwshExe @argv | ForEach-Object {
                if ([string]$_ -match '^BLOCKLINKS-GRAPH (\{.*\})$') {
                    $n = $Matches[1] | ConvertFrom-Json
                    $script:States[$n.node] = $n.status
                    $script:Edges[$n.node] = [string[]]@($n.blockers | Where-Object { $_ })
                }
                elseif ([string]$_ -notmatch '^block-links: CYCLE ' -or $seenCycles.Add([string]$_)) { Write-Host $_ }
            }
            if ($LASTEXITCODE -ne 0) { $rc = 1 }
        } finally { $env:SZA_PROJECT_ROOT = $saved; $env:SZA_PROFILE_PATH = $savedProfile; $env:SZA_BLOCK_LINKS_GRAPH = $savedGraph; $env:SZA_DAMAGED_SWEEP_DONE = $savedDamagedSweep }
    }
    if ($DryRun) { Write-BlRoots }
    Write-BlHeld
    if ($CheckExternal) {
        $extTool = Join-Path $PSScriptRoot 'check-external-blocks.ps1'
        $extSplat = @{ AllRepos = $true }
        if ($DryRun) { $extSplat['DryRun'] = $true }
        $global:LASTEXITCODE = 0
        & $extTool @extSplat
        if ($LASTEXITCODE -ne 0) { $rc = 1 }
    }
    exit $rc
}

if ($Entry) {
    $rec = Read-BlLocalRecord $Id
    if (-not $rec) { Write-BlLine "$Id is not in this repository's ledger." 'Red'; exit 2 }
    $self = Get-BlNodeName $script:SelfKey $rec.id
    # A cycle elsewhere in the graph is not this entry's doing.
    $mine = @(Get-BlCycles @($Id) $StatusNote | Where-Object { @($_ -split ' -> ') -ccontains $self })
    foreach ($c in $mine) { Write-BlLine "CYCLE $c" 'Yellow' }
    exit $(if ($mine.Count -gt 0) { 1 } else { 0 })
}
if ($Link) {
    $rc = Invoke-BlLink $Id $Was
    if ($rc -ne 2 -and (Invoke-BlCycleReport @($Id)) -ne 0) { $rc = 1 }
    exit $rc
}
if ($Release) { exit (Invoke-BlRelease $Id) }
if ($Sweep) {
    $rc = Invoke-BlSweep
    $waiting = @(foreach ($r in (Read-Catalog)) { if ([string]$r.status -ceq 'BlockByOtherTask') { [string]$r.id } })
    if ((Invoke-BlCycleReport $waiting) -ne 0) { $rc = 1 }
    if ($env:SZA_BLOCK_LINKS_GRAPH -eq '1') {
        foreach ($node in $script:States.Keys) {
            $blockers = if ($script:Edges.ContainsKey($node)) { @($script:Edges[$node]) } else { @() }
            Write-Output ('BLOCKLINKS-GRAPH ' + (@{ node = $node; status = $script:States[$node]; blockers = $blockers } | ConvertTo-Json -Compress))
        }
    }
    else {
        if ($DryRun) { Write-BlRoots }
        Write-BlHeld
    }
    if ($CheckExternal) {
        $extTool = Join-Path $PSScriptRoot 'check-external-blocks.ps1'
        $extSplat = @{}
        if ($DryRun) { $extSplat['DryRun'] = $true }
        $saved = $env:SZA_PROJECT_ROOT
        try {
            $env:SZA_PROJECT_ROOT = $script:SelfRoot
            $global:LASTEXITCODE = 0
            & $extTool @extSplat
            if ($LASTEXITCODE -ne 0) { $rc = 1 }
        } finally { $env:SZA_PROJECT_ROOT = $saved }
    }
    exit $rc
}
if ($Check) {
    $ids = @($Id -split ',')
    $wasList = @("$Was" -split ',')
    $rc = 0
    for ($n = 0; $n -lt $ids.Count; $n++) {
        $res = Invoke-BlCheck $ids[$n] $(if ($n -lt $wasList.Count) { $wasList[$n] } else { '' })
        $color = switch ($res.state) { 'released' { 'Green' } 'held' { 'Gray' } 'not-blocked' { 'Gray' } default { 'Yellow' } }
        Write-BlLine "$($res.state): $($res.message)" $color
        $res | Add-Member -NotePropertyName id -NotePropertyValue $ids[$n]
        Write-Output ('BLOCKLINKS-RESULT ' + ($res | ConvertTo-Json -Compress -Depth 4))
        if ($res.state -eq 'refused' -and $rc -eq 0) { $rc = 1 }
        if ($res.state -eq 'missing') { $rc = 2 }
    }
    exit $rc
}
