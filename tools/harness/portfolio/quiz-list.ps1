#requires -Version 7.0

<#
.SYNOPSIS
    Read-only list of the tickets that wait for the owner's answers (status BlockQuestions) - the mechanical half of
    the spec-quiz skill.

.DESCRIPTION
    A quiz clears a ticket that left the queue because it needs the owner's call (spec-to-audit, Quiz mode). Ticket
    ids are only unique inside one project (S0021 exists in several registered projects at once), so the owner's
    "quiz S0021" is resolved here, from the ledgers, never from a filename or from memory.

    Scopes:
      (none)         the project holding the current folder
      -Project k     a registered key, or a folder
      -All           every project in the portfolio registry (repos.json), held or not: a held project still has
                     questions the owner may answer. Listed in registry rank order (rank, then array order - the
                     dispatcher's Get-PqRepoOrder), then priority; the current folder's project is not put first
      -Id X          one ticket: its state in the project of the current folder (or -Project), and every OTHER
                     registered project whose ticket with that id is in a listed status. A bare number matches the
                     trailing digits of an id (21 -> S0021, SP-0021).
      -Status <name[,name]>
                     the ledger statuses to list (default BlockQuestions), comma-separated; any status name works

    Reads the ledger journals directly and the registry; reads each listed ticket's spec file to report its
    question block (TASK-FLOW rule 7, S0026); writes nothing, locks nothing, launches nothing.

    Text output, one block per ticket (the prefix is BQ for BlockQuestions, else the ticket's status):
        BQ  <key>:<id>  p<priority>  <updated>  <name>
            file: <spec path, absolute>
            note: <the ledger's statusNote, one line>
            approval: <open APPROVE: summary line, if any>
            block: see below
    The `block:` line is the state of the ticket's newest question block - the `### Questions (v1, <date>)`
    section a pass entering BlockQuestions writes into the spec file (TASK-FLOW rule 7):
        block: current v1 <date>, <n> question(s)   the quiz asks from it, no re-research
        block: stale - <why>                          the quiz researches again, the block stays as it is
        block: answered <date>                        an answered block is never current (researches again)
        block: none - <why>                           no block, another version, or one that does not parse
    It is printed for every BlockQuestions ticket; for another listed status only when a block exists.
    then one line per open question or owner action that two or more listed BlockQuestions tickets carry in the
    same words once ticket ids are normalized (Get-QuizShareKey) - the quiz settles it once (`APPROVE:` items
    are never merged into `shared:` across tickets or projects, TASK-FLOW 0.64):
        shared: <Q|DO>  <text>  [<key>:<id>, <key>:<id>]
    then, for a BlockQuestions ticket with a damaged-file `DO:` whose named files already appear whole
    on disk (offline read-only probe, never a compile), one advisory line - the re-check
    (`spec_catalog/check-damaged-file-blocks.ps1`) clears it, nothing here writes:
        disk-check: whole on disk (<evidence>) - run check-damaged-file-blocks.ps1 -Id <id>
    then the result line:
        quiz-list: <n> in <statuses> across <m> project(s)
    With -Id the result line is instead:
        quiz-list: id <X> here=<key>:<id>=<status|absent> blockquestions=<key:id,..|none>
        (waiting=... instead of blockquestions= when -Status lists more than BlockQuestions)
    -Json prints the same records as one JSON array (full notes, the block's state, open approvals, each record's
    shared items as {kind, text, tickets}, and a diskCheck advisory when a damaged-file DO: names files already
    whole on disk) and no result line.

    Exit codes: 0 listed (an empty list is still 0 - a report, not a gate); 2 bad invocation, an unknown project, or
    no project at or above the current folder without -All.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string] $Project = '',
    [switch] $All,
    [string] $Id = '',
    [string[]] $Status = @('BlockQuestions'),
    [switch] $Json,
    [switch] $Help
)

if ($Help) {
    Get-Help -Name $PSCommandPath -Detailed | Out-String -Width 120 | Write-Host
    exit 0
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The ledger reader is shared with pq inbox (lib/inbox.ps1), which also loads registry.ps1 and ledger-watch.ps1.
. (Join-Path $PSScriptRoot 'lib/inbox.ps1')
. (Join-Path $PSScriptRoot '../spec_catalog/_quiz-questions.ps1')
. (Join-Path $PSScriptRoot '../spec_catalog/_damaged-file-blocks.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }

function Stop-Quiz([int] $Code, [string] $Message) {
    [Console]::Error.WriteLine("quiz-list: $Message")
    exit $Code
}

# The statuses to list, parsed from -Status <name[,name]>; the default is BlockQuestions alone.
$statusList = @($Status -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($statusList.Count -eq 0) { Stop-Quiz 2 "-Status '$Status' names no status" }
$defaultOnly = ($statusList.Count -eq 1 -and $statusList[0] -ceq 'BlockQuestions')

function Test-IdMatch([string] $RowId, [string] $Wanted) {
    if ($RowId -ieq $Wanted) { return $true }
    $number = $Wanted
    if ($Wanted -match '^-(\d{1,9})$') { $number = $Matches[1] }
    if ($number -match '^\d+$') {
        $m = [regex]::Match($RowId, '(\d+)$')
        return $m.Success -and [int64]$m.Groups[1].Value -eq [int64]$number
    }
    return $false
}

# ---- the question block (TASK-FLOW 0.23 rule 7, canon ticket S0026) ----
# A pass entering BlockQuestions writes '### Questions (v1, <date>)' into the ticket's spec file; the quiz asks
# from a current block instead of researching the ticket again. This reader decides current-ness exactly as
# rule 7 states it: the newest block that does not carry ' - answered <date>' on its heading is current while
# (a) its date is not earlier than the ticket's latest entry into BlockQuestions (the ledger's `updated`
# day is the fallback for older specs) and (b) every 'Q:' text of the statusNote appears in it as a
# question line, compared after trimming and collapsing runs of white space. Everything else (no block, no spec
# file, another version, a block that does not parse, only answered blocks) reads as "ask the pre-0.23 way":
# research, then ask. The comparison never rewrites a line; the block is the writer's record to keep.
function Get-QuizQuestionBlock([string] $SpecPath, [string] $Note, [string] $Updated, [hashtable] $ExistsMap = $null) {
    $res = [ordered]@{ state = 'none'; version = ''; date = ''; answered = $false; questions = @(); reason = 'no question block' }
    $hasSpec = if ([string]::IsNullOrWhiteSpace($SpecPath)) { $false }
    elseif ($null -ne $ExistsMap -and $ExistsMap.ContainsKey($SpecPath)) { [bool]$ExistsMap[$SpecPath] }
    else { Test-SzaFileDoPath -Path $SpecPath -PathType Leaf }
    if (-not $hasSpec) {
        $res.reason = 'no spec file'; return [pscustomobject]$res
    }
    $lines = @()
    try { $lines = Get-SzaFileDoTextLines -Path $SpecPath } catch { $res.reason = 'the spec file cannot be read'; return [pscustomobject]$res }
    $blocks = @(Get-QuizQuestionBlocks -Lines $lines)
    if ($blocks.Count -eq 0) { return [pscustomobject]$res }
    $freshest = Get-QuizNewestOpenBlock $blocks
    if (-not $freshest) {
        $last = @($blocks | Sort-Object -Property date) | Select-Object -Last 1
        $res.state = 'answered'; $res.version = $last.version; $res.date = $last.date; $res.answered = $true
        return [pscustomobject]$res
    }
    if ($freshest.version -cne 'v1') {
        $res.reason = ("version {0} is not v1" -f $freshest.version); return [pscustomobject]$res
    }
    $reason = Get-QuizBlockStaleReason $freshest $Note (Get-QuizEntryDay $Updated $lines)
    if ($reason) {
        $res.state = 'stale'; $res.version = $freshest.version; $res.date = $freshest.date
        $res.reason = $reason
        return [pscustomobject]$res
    }
    $res.state = 'current'; $res.version = $freshest.version; $res.date = $freshest.date
    $res.questions = @($freshest.questions)
    return [pscustomobject]$res
}

# ---- the registry (it may be missing: the current project is still answerable) ----
$repos = @()
$rankOf = @{}   # registry key -> position in Get-PqRepoOrder (rank, then array order)
try {
    $read = Read-PqRegistry
    if ($read.ok) {
        $repos = @($read.registry.repos)
        $pos = 0
        foreach ($o in @(Get-PqRepoOrder $read.registry)) { $rankOf[[string]$o.key] = $pos; $pos++ }
    }
}
catch { $repos = @() }
$keys = if ($repos.Count) { (@($repos | ForEach-Object { [string]$_.key }) -join ', ') } else { 'none registered' }

function Get-KeyForRoot([string] $Root) {
    $k = ConvertTo-PqPathKey $Root
    $hit = @($repos | Where-Object { (ConvertTo-PqPathKey ([string]$_.path)) -ceq $k }) | Select-Object -First 1
    if ($hit) { return [string]$hit.key }
    return (Split-Path -Leaf $Root)
}

# ---- the current / named project ----
$hereRoot = $null
if ($Project) {
    $rec = @($repos | Where-Object { [string]$_.key -ieq $Project }) | Select-Object -First 1
    if ($rec) { $hereRoot = [string]$rec.path }
    elseif (Test-SzaFileDoPath -Path $Project -PathType Container) { $hereRoot = (Resolve-SzaFileDoRealPath -Path $Project) }
    else { Stop-Quiz 2 "unknown project '$Project' - neither a registered key nor a folder (registered: $keys)" }
}
elseif (-not $All -or $Id) {
    $dir = (Get-Location).Path
    $ancestors = [Collections.Generic.List[string]]::new()
    $markerPaths = [Collections.Generic.List[string]]::new()
    while ($dir) {
        $ancestors.Add($dir)
        $markerPaths.Add((Join-Path $dir '.sza-profile.json'))
        $markerPaths.Add((Join-Path $dir '.sza-canon.json'))
        $parent = Split-Path -Parent $dir
        if (-not $parent -or $parent -eq $dir) { break }
        $dir = $parent
    }
    if ($markerPaths.Count -gt 0) {
        $markerExists = @(Test-SzaFileDoPaths -Path $markerPaths.ToArray() -PathType Leaf)
        for ($i = 0; $i -lt $ancestors.Count; $i++) {
            if ($markerExists[2 * $i] -or $markerExists[2 * $i + 1]) { $hereRoot = $ancestors[$i]; break }
        }
    }
    if (-not $hereRoot -and -not $All) { Stop-Quiz 2 "no project here - no .sza-profile.json or .sza-canon.json at or above $((Get-Location).Path). Pass -Project <key|path> or -All (registered: $keys)" }
}
$hereKey = if ($hereRoot) { Get-KeyForRoot $hereRoot } else { $null }

# ---- gather ----
$scope = [Collections.Generic.List[object]]::new()   # @{ key; root }
if ($All -or $Id) {
    foreach ($r in $repos) { $scope.Add(@{ key = [string]$r.key; root = [string]$r.path }) }
}
if ($hereRoot -and -not @($scope | Where-Object { (ConvertTo-PqPathKey $_.root) -ceq (ConvertTo-PqPathKey $hereRoot) }).Count) {
    $scope.Insert(0, @{ key = $hereKey; root = $hereRoot })
}
if (-not ($All -or $Id)) {
    $scope.Clear()
    $scope.Add(@{ key = $hereKey; root = $hereRoot })
}

$rootOf = @{}
foreach ($x in $scope) { $rootOf[[string]$x.key] = [string]$x.root }
$found = [Collections.Generic.List[object]]::new()
$hereState = 'absent'
$hereTicket = $null
$projectsWith = [Collections.Generic.HashSet[string]]::new()
$idPrefixes = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$candidates = [Collections.Generic.List[object]]::new()
$scopeExists = if ($scope.Count -gt 0) {
    @(Test-SzaFileDoPaths -Path ([object[]]@($scope | ForEach-Object { [string]$_.root })) -PathType Container)
} else { @() }
for ($si = 0; $si -lt $scope.Count; $si++) {
    $s = $scope[$si]
    if (-not $scopeExists[$si]) { continue }
    try { $rows = Read-PqLedgerRows $s.root } catch { [Console]::Error.WriteLine("quiz-list: $($s.key) skipped - $($_.Exception.Message)"); continue }
    foreach ($row in $rows) {
        if ([string]$row.Id -match '^(.*?[^\d])\d+$') { $null = $idPrefixes.Add($Matches[1]) }
    }
    $isHere = $hereRoot -and ((ConvertTo-PqPathKey $s.root) -ceq (ConvertTo-PqPathKey $hereRoot))
    if ($Id -and $isHere) {
        $mine = @($rows | Where-Object { Test-IdMatch $_.Id $Id }) | Select-Object -First 1
        if ($mine) { $hereState = $mine.Status; $hereTicket = $mine }
    }
    foreach ($row in $rows) {
        if ($statusList -notcontains $row.Status) { continue }
        if ($Id -and -not (Test-IdMatch $row.Id $Id)) { continue }
        $candidates.Add([pscustomobject]@{ scope = $s; row = $row; isHere = [bool]$isHere; specFile = (Join-Path $row.Root $row.File) })
        $null = $projectsWith.Add($s.key)
    }
}
$specExists = @{}
$specBatch = @($candidates | ForEach-Object { $_.specFile } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
if ($specBatch.Count -gt 0) {
    $specFlags = @(Test-SzaFileDoPaths -Path $specBatch -PathType Leaf)
    for ($fi = 0; $fi -lt $specBatch.Count; $fi++) { $specExists[$specBatch[$fi]] = [bool]$specFlags[$fi] }
}
foreach ($c in $candidates) {
    $s = $c.scope; $row = $c.row; $specFile = $c.specFile
    $found.Add([pscustomobject][ordered]@{
        repo = $s.key; rank = $(if ($rankOf.ContainsKey($s.key)) { $rankOf[$s.key] } else { $rankOf.Count }); id = $row.Id; status = $row.Status; priority = $row.Priority; updated = $row.Updated
        name = $row.Name; file = $specFile; note = $row.Note; here = $c.isHere
        block = (Get-QuizQuestionBlock $specFile $row.Note $row.Updated $specExists)
        approvals = @()
        shared = @()
        diskCheck = $null
    })
}

# -All is one portfolio sitting: projects in registry rank (an unregistered current project last), then priority.
# Every other scope keeps the current project first.
$sortKeys = if ($All -and -not $Id) { @('rank', 'repo', @{ Expression = 'priority'; Descending = $true }, 'id') }
else { @(@{ Expression = { -not $_.here } }, @{ Expression = 'priority'; Descending = $true }, 'repo', 'id') }
$sorted = @($found | Sort-Object -Property $sortKeys)

# ---- shared items: an open question or owner action that several waiting tickets carry in the same words ----
# The open items are the status writer's own (Get-OpenQuizItems: the note's unanswered Q:, the unmarked DO: owner
# inputs, the note's DO:) plus the questions of a current block. APPROVE: proposals stay strictly per-ticket and
# are never merged into `shared:` across tickets or repositories (TASK-FLOW 0.64).
$groups = [ordered]@{}
foreach ($t in $sorted) {
    if ($t.status -cne 'BlockQuestions') { continue }
    $lines = @()
    $hasSpec = if ($specExists.ContainsKey($t.file)) { $specExists[$t.file] } else { Test-SzaFileDoPath -Path $t.file -PathType Leaf }
    if ($hasSpec) { try { $lines = Get-SzaFileDoTextLines -Path $t.file } catch { $lines = @() } }
    $src = Get-OpenQuizItemSources -Note $t.note -Updated $t.updated -Lines $lines -IncludeCurrentBlock
    $seenApprovals = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $ticketApprovals = [Collections.Generic.List[string]]::new()
    foreach ($ap in (@($src.noteApprovals) + @($src.ownerApprovals) + @($src.blockApprovals))) {
        $flatAp = ConvertTo-QuizFlatText $ap
        if ($flatAp -and $seenApprovals.Add((Get-QuizShareKey $flatAp @($idPrefixes)))) {
            $ticketApprovals.Add($flatAp)
        }
    }
    $t.approvals = @($ticketApprovals)

    # CANONR-1403: read-only advisory - a damaged-file DO whose named files already appear
    # whole on disk. Never writes; the re-check (check-damaged-file-blocks.ps1) clears it.
    $doDamaged = @($src.noteActions + $src.ownerActions + $src.blockActions | Where-Object {
        Test-DamagedFileDoAction $_
    } | Select-Object -Unique)
    if ($doDamaged.Count -gt 0 -and $rootOf.ContainsKey($t.repo)) {
        $doPaths = @(Get-DamagedFileDoPaths -RepoRoot $rootOf[$t.repo] -Texts $doDamaged)
        $doNeedsCompile = $false
        foreach ($doAction in $doDamaged) {
            if (!@(Get-DamagedFileDoPaths -RepoRoot $rootOf[$t.repo] -Texts $doAction).Count) { $doNeedsCompile = $true }
        }
        $doDisk = Test-DamagedFileDiskState -RepoRoot $rootOf[$t.repo] -Paths $doPaths -CompileCommand '' -NoCompile -RequireCompile:$doNeedsCompile
        if ($doDisk.state -eq 'whole') {
            $t.diskCheck = "whole on disk ($($doDisk.evidence)) - run check-damaged-file-blocks.ps1 -Id $($t.id)"
        }
    }

    $items = @(Get-OpenQuizItems -Note $t.note -Updated $t.updated -Lines $lines)
    if ($t.block.state -ceq 'current') { $items += @($t.block.questions | ForEach-Object { "Q: $_" }) }
    foreach ($item in $items) {
        if ($item -cnotmatch '^(Q|DO): (.+?)(?: \((?:requires a current done or dropped mark in Owner inputs|deferred to a later attended run[^)]*)\))?$') { continue }
        $kind = $Matches[1]; $text = ConvertTo-QuizFlatText $Matches[2]
        $key = '{0}|{1}' -f $kind, (Get-QuizShareKey $text @($idPrefixes))
        if (-not $groups.Contains($key)) { $groups[$key] = @{ kind = $kind; text = $text; rows = [ordered]@{} } }
        $groups[$key].rows['{0}:{1}' -f $t.repo, $t.id] = $t
    }
}
$shared = @(foreach ($g in $groups.Values) {
        if ($g.rows.Count -lt 2) { continue }
        $item = [pscustomobject][ordered]@{ kind = $g.kind; text = $g.text; tickets = @($g.rows.Keys) }
        foreach ($t in $g.rows.Values) { $t.shared = @($t.shared) + $item }
        $item
    })

if ($Json) {
    # Depth 6: the records hold the block object with its questions array inside.
    if ($sorted.Count -eq 0) { Write-Output '[]' } else { ConvertTo-Json -InputObject $sorted -Depth 6 }
    exit 0
}

foreach ($t in $sorted) {
    $prefix = if ($defaultOnly) { 'BQ' } else { $t.status }
    Write-Host ("{0}  {1}:{2}  p{3}  {4}  {5}" -f $prefix, $t.repo, $t.id, $t.priority, $t.updated, $t.name)
    Write-Host ("    file: {0}" -f $t.file)
    if ($t.note) { Write-Host ("    note: {0}" -f $t.note) }
    foreach ($ap in @($t.approvals)) { Write-Host ("    approval: {0}" -f $ap) }
    $blk = $t.block
    if ($t.status -ceq 'BlockQuestions' -or $blk.state -cne 'none') {
        $line = switch ($blk.state) {
            'current' { "current {0} {1}, {2} question(s)" -f $blk.version, $blk.date, $blk.questions.Count }
            'stale'   { "stale - {0}" -f $blk.reason }
            'answered' { "answered {0}" -f $blk.date }
            default  { "none - {0}" -f $blk.reason }
        }
        Write-Host ("    block: {0}" -f $line)
    }
    if ($t.diskCheck) { Write-Host ("    disk-check: {0}" -f $t.diskCheck) }
}
foreach ($item in $shared) { Write-Host ("shared: {0}  {1}  [{2}]" -f $item.kind, $item.text, ($item.tickets -join ', ')) }
if ($Id) {
    $hereText = if ($hereKey) { '{0}:{1}={2}' -f $hereKey, $(if ($hereTicket) { $hereTicket.Id } else { $Id }), $hereState } else { 'no-current-project' }
    $waiting = if ($sorted.Count) { (@($sorted | ForEach-Object { '{0}:{1}' -f $_.repo, $_.id }) -join ',') } else { 'none' }
    $waitingLabel = if ($defaultOnly) { 'blockquestions' } else { 'waiting' }
    Write-Host ("quiz-list: id {0} here={1} {2}={3}" -f $Id, $hereText, $waitingLabel, $waiting)
}
else {
    Write-Host ("quiz-list: {0} in {1} across {2} project(s)" -f $sorted.Count, ($statusList -join ','), $projectsWith.Count)
}
exit 0
