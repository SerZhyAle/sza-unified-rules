#requires -Version 7.0

<#
.SYNOPSIS
    The one daily list of acts that wait for a person, split into what an agent may do itself and what only the
    owner can do - the mechanical half of `/spec-quiz --do`.

.DESCRIPTION
    Reads the ledgers of every registered project (or -Project) and collects the acts of the waiting tickets: the
    `DO:` actions of BlockQuestions, the `**Device check:**` lines of BlockNeedUserTest and the `DO:` actions of
    BlockExternal. Tickets that only ask a question (`Q:`, `APPROVE:`) are counted and left to the ordinary quiz.

    The script runs nothing. Each act gets a class:
      agent   reversible work an agent does without asking: a stage machine, an emulator, a test device, a local
              build or check, a capture - and nothing on the owner list below
      owner   everything else. A release or publication, money, an account or secret, a permission, a switch and a
              physical act are ALWAYS the owner's, whatever else the text says; so is an act that is not recognised
    An AGENT row is one act (the same words in several tickets are one row). An OWNER row is one sitting: all tickets
    whose acts are of one kind and are done in one place - start the approved releases, sign in, hands and own
    devices, and so on. The kinds are a fixed set of nine (lib/owner-act-class.ps1), so the list stays under ten rows;
    the last line still counts every ticket and act behind them. A ticket is in one sitting only.

    A row frees the tickets whose remaining acts are all in it, and every BlockByOtherTask ticket whose open blockers
    are all freed by it; rows are sorted by that number. A release ticket that waits on the row is named with what
    still holds it afterwards. Of each sitting the five tickets that free most are printed; -Detail <row> prints all
    of them with the full text. An act that says 'on or after <date>' is not offered before that date.

    -Defer <key,..> records "later" for a whole sitting (its name in brackets) or for single tickets (<repo>:<id>). A
    deferred ticket is not listed again until its status, note, acts or what it frees changes; a new ticket of the
    same sitting is offered. The record is owner-acts-later.json in the portfolio root; nothing else is written.

    Exit codes: 0 listed (an empty list is 0) or deferred; 2 bad invocation, an unknown project, row or ticket.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string] $Project = '',
    [string[]] $Defer = @(),
    [string] $Detail = '',
    [switch] $Json,
    [switch] $Help
)

if ($Help) {
    Get-Help -Name $PSCommandPath -Detailed | Out-String -Width 120 | Write-Host
    exit 0
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib/inbox.ps1')
. (Join-Path $PSScriptRoot '../spec_catalog/_quiz-questions.ps1')
. (Join-Path $PSScriptRoot '../spec_catalog/_blocker-links.ps1')
. (Join-Path $PSScriptRoot '../spec_catalog/lib/device-check.ps1')
. (Join-Path $PSScriptRoot 'lib/owner-act-class.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }

function Stop-Acts([string] $Message) {
    [Console]::Error.WriteLine("owner-acts: $Message")
    exit 2
}

function Get-ShortHash([string] $Text) {
    $bytes = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))
    return [Convert]::ToHexString($bytes).Substring(0, 8).ToLowerInvariant()
}

$read = Read-PqRegistry
if (-not $read.ok) { Stop-Acts 'the portfolio registry cannot be read' }
$repos = @(Get-PqRepoOrder $read.registry | ForEach-Object {
        $key = [string]$_.key
        @($read.registry.repos) | Where-Object { [string]$_.key -ceq $key } | Select-Object -First 1
    })
if ($Project -and -not @($repos | Where-Object { [string]$_.key -ieq $Project }).Count) { Stop-Acts "unknown project '$Project'" }

# ---- every ticket of every project: blockers may cross projects ----
$tickets = [ordered]@{}   # '<key>:<id>' -> ticket
$repoExists = if ($repos.Count -gt 0) {
    @(Test-SzaFileDoPaths -Path ([object[]]@($repos | ForEach-Object { [string]$_.path })) -PathType Container)
} else { @() }
for ($ri = 0; $ri -lt $repos.Count; $ri++) {
    $r = $repos[$ri]
    $key = [string]$r.key
    if (-not $repoExists[$ri]) { continue }
    try { $rows = @(Read-PqLedgerRows ([string]$r.path)) } catch { [Console]::Error.WriteLine("owner-acts: $key skipped - $($_.Exception.Message)"); continue }
    foreach ($row in $rows) {
        $tickets["${key}:$($row.Id)"] = [pscustomobject]@{
            ref = "${key}:$($row.Id)"; repo = $key; id = $row.Id; name = $row.Name; status = $row.Status; note = $row.Note
            updated = $row.Updated; file = $(if ($row.File) { Join-Path $row.Root $row.File } else { '' })
        }
    }
}
$finished = @('Implemented', 'Verified', 'Archived')
$prefixes = @($tickets.Values | ForEach-Object { if ($_.id -match '^(.*?[^\d])\d+$') { $Matches[1] } } | Sort-Object -Unique)

$specExists = @{}
$specBatch = @($tickets.Values | ForEach-Object {
        if ($_.file -and @('BlockByOtherTask', 'BlockQuestions', 'BlockExternal', 'BlockNeedUserTest') -ccontains $_.status) { $_.file }
    } | Sort-Object -Unique)
if ($specBatch.Count -gt 0) {
    $specFlags = @(Test-SzaFileDoPaths -Path $specBatch -PathType Leaf)
    for ($si = 0; $si -lt $specBatch.Count; $si++) { $specExists[$specBatch[$si]] = [bool]$specFlags[$si] }
}

function Read-SpecLines([string] $Path) {
    if (-not $Path) { return @() }
    $exists = if ($specExists.ContainsKey($Path)) { $specExists[$Path] } else { Test-SzaFileDoPath -Path $Path -PathType Leaf }
    if ($exists) { try { return (Get-SzaFileDoTextLines -Path $Path) } catch { } }
    return @()
}

# The specs both walks below open, read with one call (CANONR-0818).
if (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache') {
    Add-SzaFileDoTextCache -Path @($specBatch | Where-Object { $specExists[$_] })
}

# Open blockers of every BlockByOtherTask ticket.
$blockedBy = @{}
foreach ($t in $tickets.Values) {
    if ($t.status -cne 'BlockByOtherTask') { continue }
    $text = @(Read-SpecLines $t.file) -join "`n"
    $refs = @(Get-BlockerLinks -SpecText $text -StatusNote $t.note -SelfId $t.id -TicketIdFragment '[A-Za-z][A-Za-z_-]*\d+' | ForEach-Object { "$($t.repo):$_" })
    $refs += @(Get-QualifiedBlockerLinks -SpecText $text -StatusNote $t.note)
    $blockedBy[$t.ref] = @($refs | Where-Object { $_ -and $_ -ne $t.ref -and $tickets.Contains($_) -and $finished -cnotcontains $tickets[$_].status } | Sort-Object -Unique)
}

# ---- the acts ----
$acts = [ordered]@{}   # share key -> @{ text; kind; members }
$questionsOnly = 0; $outside = 0
foreach ($t in $tickets.Values) {
    if ($Project -and $t.repo -ine $Project) { continue }
    $found = @()
    if ($t.status -ceq 'BlockQuestions' -or $t.status -ceq 'BlockExternal') {
        $lines = @(Read-SpecLines $t.file)
        $found = @(Get-OpenQuizItems -Note $t.note -Updated $t.updated -Lines $lines -IncludeCurrentBlock |
            ForEach-Object { if ($_ -cmatch '^DO: (.+?)(?: \((?:requires a current done or dropped mark in Owner inputs|deferred to a later attended run[^)]*)\))?$') { @{ kind = 'do'; text = $Matches[1] } } })
        if (-not $found.Count) { if ($t.status -ceq 'BlockExternal') { $outside++ } else { $questionsOnly++ } }
    }
    elseif ($t.status -ceq 'BlockNeedUserTest') {
        $checks = @()
        $hasSpec = if ($t.file) { if ($specExists.ContainsKey($t.file)) { $specExists[$t.file] } else { Test-SzaFileDoPath -Path $t.file -PathType Leaf } } else { $false }
        if ($hasSpec) { $checks = @(Get-SpecDeviceCheck -Path $t.file) }
        if (-not $checks.Count) { $checks = @("no device check recorded ($($t.ref))") }
        $found = @($checks | ForEach-Object { @{ kind = 'check'; text = $_ } })
    }
    foreach ($item in $found) {
        $text = ConvertTo-QuizFlatText $item.text
        $share = '{0}|{1}' -f $item.kind, (Get-QuizShareKey $text $prefixes)
        if (-not $acts.Contains($share)) { $acts[$share] = @{ text = $text; kind = $item.kind; members = [ordered]@{} } }
        $acts[$share].members[$t.ref] = $t
    }
}

function Get-Freed([string[]] $Members) {
    $freed = [Collections.Generic.HashSet[string]]::new([string[]]$Members)
    do {
        $grew = $false
        foreach ($ref in $blockedBy.Keys) {
            if ($freed.Contains($ref) -or -not $blockedBy[$ref].Count) { continue }
            if (-not @($blockedBy[$ref] | Where-Object { -not $freed.Contains($_) }).Count) { $null = $freed.Add($ref); $grew = $true }
        }
    } while ($grew)
    return @($freed | Sort-Object)
}

function Get-ReleaseHolds([string[]] $Members, [string[]] $Freed) {
    $reached = [Collections.Generic.HashSet[string]]::new([string[]]$Members)
    do {
        $grew = $false
        foreach ($ref in $blockedBy.Keys) {
            if (-not $reached.Contains($ref) -and @($blockedBy[$ref] | Where-Object { $reached.Contains($_) }).Count) { $null = $reached.Add($ref); $grew = $true }
        }
    } while ($grew)
    foreach ($ref in @($reached | Sort-Object)) {
        if ($tickets[$ref].name -notmatch '(?i)\brelease\b|(?<![a-z])release(?=[-_])') { continue }
        $rest = @(if ($blockedBy.ContainsKey($ref)) { $blockedBy[$ref] | Where-Object { @($Freed) -cnotcontains $_ } })
        if (@($Members) -ccontains $ref) { continue }
        [pscustomobject]@{ release = $ref; stillNeeds = $rest }
    }
}

# ---- agent rows: one per act; owner acts: gathered per ticket ----
$today = Get-Date -Format 'yyyy-MM-dd'
$agentRows = [Collections.Generic.List[object]]::new()
$ownerActs = [ordered]@{}   # ticket ref -> act texts
$agentRefs = [Collections.Generic.HashSet[string]]::new()
foreach ($share in $acts.Keys) {
    $a = $acts[$share]
    $class = Get-OwnerActClass $a.text
    if ($class.class -cne 'agent') {
        foreach ($ref in $a.members.Keys) { if (-not $ownerActs.Contains($ref)) { $ownerActs[$ref] = @() }; $ownerActs[$ref] += $a.text }
        continue
    }
    foreach ($ref in $a.members.Keys) { $null = $agentRefs.Add($ref) }
    $agentRows.Add([pscustomobject][ordered]@{ key = Get-ShortHash $share; act = $a.text; why = $class.why; kind = $a.kind; tickets = @($a.members.Keys); frees = @(); releases = @() })
}

$notDue = @(); $dueOwner = [ordered]@{}
foreach ($ref in $ownerActs.Keys) {
    # Two notes of one ticket may name two dates; the later one is the newer decision.
    $day = @($ownerActs[$ref] | ForEach-Object { Get-OwnerActNotBefore $_ } | Where-Object { $_ } | Sort-Object | Select-Object -Last 1)
    $open = @($ownerActs[$ref] | Where-Object { -not ($day.Count -and [string]$day[0] -gt $today -and (Get-OwnerActNotBefore $_)) })
    if ($open.Count -lt $ownerActs[$ref].Count) { $notDue += $ref }
    if ($open.Count) { $dueOwner[$ref] = $open }
}

foreach ($row in $agentRows) {
    # An act frees a ticket only when that ticket waits for nothing else.
    $whole = @($row.tickets | Where-Object { $ref = $_; -not $ownerActs.Contains($ref) -and @($agentRows | Where-Object { $_.tickets -ccontains $ref }).Count -eq 1 })
    $row.frees = @(if ($whole.Count) { Get-Freed $whole })
    $row.releases = @(Get-ReleaseHolds $row.tickets $row.frees)
}
$agentRows = @($agentRows | Sort-Object -Property @{ Expression = { $_.frees.Count }; Descending = $true }, @{ Expression = { $_.tickets[0] } }, key)

$items = @(foreach ($ref in $dueOwner.Keys) {
        $whole = -not $agentRefs.Contains($ref) -and $notDue -cnotcontains $ref
        $freed = @(if ($whole) { Get-Freed @($ref) })
        [pscustomobject][ordered]@{
            ticket = $ref; sitting = Get-OwnerActSitting ($dueOwner[$ref] -join "`n"); acts = @($dueOwner[$ref]); whole = $whole; frees = $freed
            fingerprint = Get-ShortHash ((@($tickets[$ref].status, $tickets[$ref].note) + @($dueOwner[$ref]) + $freed) -join "`n")
        }
    })

# ---- "later" ----
$laterPath = Join-Path (Get-PqRoot) 'owner-acts-later.json'
$later = @{}
if (Test-SzaFileDoPath -Path $laterPath) {
    try { $later = Get-SzaFileDoText -Path $laterPath | ConvertFrom-Json -AsHashtable } catch { [Console]::Error.WriteLine("owner-acts: $laterPath cannot be read, every ticket is offered") }
    if ($null -eq $later) { $later = @{} }
}
$Defer = @($Defer -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($Defer.Count) {
    foreach ($k in $Defer) {
        $hit = @($items | Where-Object { $_.ticket -ieq $k -or $_.sitting -ieq $k })
        if (-not $hit.Count) { Stop-Acts "no owner row or ticket '$k' in the current list" }
        foreach ($item in $hit) { $later[$item.ticket] = $item.fingerprint }
    }
    $null = Initialize-PqRoot
    Set-SzaFileDoText -Path $laterPath -Content (($later | ConvertTo-Json) + "`n") -Replace
    Write-Host ("owner-acts: deferred {0}" -f ($Defer -join ', '))
    exit 0
}
$deferred = @($items | Where-Object { $later[$_.ticket] -ceq $_.fingerprint })
$items = @($items | Where-Object { $later[$_.ticket] -cne $_.fingerprint } |
        Sort-Object -Property @{ Expression = { $_.frees.Count }; Descending = $true }, ticket)

$ownerRows = @($items | Group-Object sitting | ForEach-Object {
        $members = @($_.Group.ticket)
        $whole = @($_.Group | Where-Object { $_.whole } | ForEach-Object { $_.ticket })
        $freed = @(if ($whole.Count) { Get-Freed $whole })
        $sitting = $script:OwnerSittings[$_.Name]
        [pscustomobject][ordered]@{
            key = $_.Name; act = $sitting.title; why = $sitting.why; tickets = $members; frees = $freed
            releases = @(Get-ReleaseHolds $members $freed); items = @($_.Group | Select-Object ticket, acts, frees)
        }
    } | Sort-Object -Property @{ Expression = { $_.frees.Count }; Descending = $true }, key)

if ($Detail) {
    $row = @($ownerRows | Where-Object { $_.key -ieq $Detail }) | Select-Object -First 1
    if (-not $row) { Stop-Acts "no owner row '$Detail' in the current list" }
    $ownerRows = @($row); $agentRows = @()
}
if ($Json) {
    [pscustomobject][ordered]@{ agent = $agentRows; owner = $ownerRows; deferred = $deferred.Count; notDue = $notDue; questionsOnly = $questionsOnly; outsideWaits = $outside } | ConvertTo-Json -Depth 6
    exit 0
}

function Format-Act([string] $Text) {
    if ($Detail -or $Text.Length -le 160) { return $Text }
    return $Text.Substring(0, 157) + '..'
}
function Write-Holds($Row) {
    foreach ($h in $Row.releases) {
        $rest = if (@($h.stillNeeds).Count) { "still needs $(@($h.stillNeeds) -join ', ')" } else { 'nothing else holds it' }
        Write-Host ("    release {0}: {1}" -f $h.release, $rest)
    }
}
foreach ($row in $agentRows) {
    Write-Host ("AGENT [{0}] frees {1}: {2}" -f $row.key, $row.frees.Count, $row.act)
    Write-Host ("    why: {0}" -f $row.why)
    Write-Host ("    tickets: {0}" -f ($row.tickets -join ', '))
    Write-Holds $row
}
$n = 0
foreach ($row in $ownerRows) {
    $n++
    Write-Host ("OWNER {0}. [{1}] {2} - {3} ticket(s), frees {4}" -f $n, $row.key, $row.act, $row.tickets.Count, $row.frees.Count)
    Write-Host ("    why: {0}" -f $row.why)
    $shown = @(if ($Detail) { $row.items } else { $row.items | Select-Object -First 5 })
    foreach ($item in $shown) {
        $also = @($item.frees | Where-Object { $_ -cne $item.ticket })
        Write-Host ("    {0}{1}: {2}" -f $item.ticket, $(if ($also.Count) { " (then $($also -join ', '))" } else { '' }), (Format-Act $item.acts[0]))
        $rest = @($item.acts | Select-Object -Skip 1)
        if ($Detail) { foreach ($act in $rest) { Write-Host "        also: $act" } }
        elseif ($rest.Count) { Write-Host ("        +{0} more act(s) of this ticket" -f $rest.Count) }
    }
    if ($row.items.Count -gt $shown.Count) { Write-Host ("    +{0} more: {1}" -f ($row.items.Count - $shown.Count), (@($row.items | Select-Object -Skip $shown.Count | ForEach-Object { $_.ticket }) -join ', ')) }
    Write-Holds $row
}
$actCount = 0; foreach ($item in $items) { $actCount += $item.acts.Count }
Write-Host ("owner-acts: {0} agent row(s), {1} owner row(s) over {2} ticket(s) and {3} act(s); {4} ticket(s) deferred, {5} not due yet; {6} with questions only, {7} outside wait(s)" -f $agentRows.Count, $ownerRows.Count, $items.Count, $actCount, $deferred.Count, $notDue.Count, $questionsOnly, $outside)
exit 0
