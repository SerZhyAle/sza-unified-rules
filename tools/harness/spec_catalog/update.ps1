<#
update.ps1 - change one ticket of the ledger and its spec file together (TASK-FLOW ledger writer).

  pwsh -NoProfile -File <harness>/spec_catalog/update.ps1 -Id <id> -Status <word> [-StatusNote <text>]

Only the fields passed are written. -Title is the short display name (80 characters at most, '' removes it).
-StatusNote: non-empty sets it, '' clears it, omitted preserves it - except that a move to a non-Block*
status clears it. -Note is an alias of -StatusNote. A refused status lists every refusing gate at once;
entering BlockQuestions appends the note's missing '- Q:' lines to the open question block. -ExpectedStatus refuses the write when the ticket has moved meanwhile.
-Check with -Status runs every gate of that transition, lists all failures and writes nothing (exit 0: it would pass).
Exit 0: written, or help printed. Exit 1: refused or failed.
#>
# PositionalBinding = $false (S1504): a stray unnamed token is never intentional here, and the
# first free positional slot is $Name - so it renamed the ticket instead of failing. Backslash is
# not an escape character in PowerShell, so a note written `.. tagged \"S1474:\" ..` closes its
# string early and the remainder reaches the parameter binder as separate arguments. With
# positional binding off they die at bind time instead of overwriting a field.
[CmdletBinding(PositionalBinding = $false)]
param(
    # Not [Parameter(Mandatory)]: a mandatory parameter makes the host prompt before the
    # body runs, so -Help could never print. Absence is reported explicitly below instead.
    [string] $Id,
    [string] $Status,              # a word of the profile's grammar.statusVocabulary
    [string] $Name,
    [string] $File,
    [int]    $Tier = -1,
    [int]    $Priority = -1,
    [string] $Title,               # the optional `title` of the row (TASK-FLOW rule 3): a short display name, 80 characters at most; '' removes it; omitted: preserved
    [Alias('Note')]
    [string] $StatusNote = $null,  # non-empty: set note; empty '': clear note; $null/omit: preserve - except that a status change to a non-Block* status clears it (S2796)
    [string] $ExpectedStatus,     # optional guard for callers acting on a prior catalog snapshot
    [switch] $Sync,               # finish the portfolio projection and block links before returning
    [switch] $Check,              # judge the gates of -Status only; write nothing
    [switch] $Help
)

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')

. (Join-Path $PSScriptRoot '..\_profile.ps1')

if ($PSBoundParameters.ContainsKey('Status')) {
    $refusal = Get-SzaStatusRefusal $Status
    if ($refusal) { Write-Error $refusal -ErrorAction Continue; exit 1 }
}

if ($Help) {
    Show-SzaHelp $PSCommandPath
    exit 0
}
if (-not $Id) {
    Write-Error 'update.ps1 requires -Id <Sxxxx>. Run with -Help for the parameter list.' -ErrorAction Continue
    exit 1
}

# CANONR-1544: while the write mode of this project is `program`, the resident ticket program makes the change (this
# same script, in its warm process). A change it does not cover, no answer or any error: the code below runs as before.
$programAnswer = $null
try {
    . (Join-Path $PSScriptRoot '..\lib\ticket-write-client.ps1')
    $programAnswer = Get-SzaProgramUpdate -Harness (Split-Path -Parent $PSScriptRoot) -Bound $PSBoundParameters
} catch { $programAnswer = $null }
if ($null -ne $programAnswer) {
    Write-SzaProgramAnswer $programAnswer
    exit ([int]$programAnswer.exit)
}

# Convert terminating errors (Write-Error, throw, provider errors) into
# the documented `exit 1` so callers can rely on $LASTEXITCODE.
$cmdTimer = $null
trap {
    if ($null -ne $cmdTimer) { Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 1 }
    Write-Host $_ -ForegroundColor Red
    exit 1
}

. (Join-Path $PSScriptRoot '_lib.ps1')
$script:SzaWriteSync = [bool]$Sync
if ($Check -and -not $PSBoundParameters.ContainsKey('Status')) { throw '-Check needs -Status <s>: it judges the gates of that transition.' }
# A -Check run is timed apart, so its failures are not counted as refused status changes.
$cmdTimer = Start-SzaCommandTiming -Command $(if ($Check) { 'update-check' } else { 'update' })
if (-not $Check) { Repair-PendingOverviewRefresh }

if (-not (Test-SzaTicketId $Id)) { throw "Invalid -Id '$Id' (must match $(Get-SzaTicketIdDisplay))." }
# TASK-FLOW 0.37: resolve former ids inside Enter-CatalogLock from the parsed journal so we do not read
# spec-catalog.jsonl twice; only the rare acceptance-probe branch below needs the id before the lock.
$hasProbeNote = ($PSBoundParameters.ContainsKey('StatusNote') -and $StatusNote -ne '' -and
    $StatusNote -match '(?im)^\s*Probe\s+(literal|template|none)\s*:')
if ($hasProbeNote) {
    $resolvedId = Resolve-CatalogId -Id $Id
    if ($resolvedId -cne $Id) { Write-Host "update: $Id is a former id of $resolvedId" -ForegroundColor DarkGray; $Id = $resolvedId }
}
if ($PSBoundParameters.ContainsKey('Priority')) {
    if ($Priority -lt 0 -or $Priority -gt 100) {
        throw "Invalid -Priority '$Priority' (must be 0..100)."
    }
}

if ($PSBoundParameters.ContainsKey('Title')) {
    if ($Title -match '[\x00-\x1f]') { throw 'Invalid -Title - it is one line, with no tab or other control character.' }
    if ($Title.Trim().Length -gt 80) { throw "Invalid -Title - $($Title.Trim().Length) characters, 80 at most." }
}

# S1582: explicit acceptance-probe contracts are source-backed at write time.
# Unmarked prose remains free-form, so historic status notes are not reinterpreted.
if ($PSBoundParameters.ContainsKey('StatusNote') -and $StatusNote -ne '' -and
    $StatusNote -match '(?im)^\s*Probe\s+(literal|template|none)\s*:') {
    $repoRoot = (Get-SzaProjectRoot)
    $helperPath = (Get-SzaHarnessScript 'spec_catalog/lib/ticket-acceptance-probes.ps1')
    $sourceRoots = @((Get-SzaProfileValue 'probes.sourceRoots') | ForEach-Object { Join-Path $repoRoot ([string]$_) })
    $probeCheckPaths = [string[]]@(@($helperPath) + @($sourceRoots))
    $probeCheckExists = @(Test-SzaFileDoPaths -Path $probeCheckPaths)
    if (@($probeCheckExists | Where-Object { -not $_ }).Count -gt 0) {
        throw 'Cannot validate acceptance-probe contract: helper or source roots are unavailable.'
    }
    . $helperPath
    $probeResults = @(Test-TicketAcceptanceProbeNote -Ticket $Id -StatusNote $StatusNote -SourceRoots $sourceRoots)
    $invalidProbe = @($probeResults | Where-Object { $_.Outcome -ne 'pass' })
    if ($invalidProbe.Count -gt 0) {
        $reasons = ($invalidProbe | ForEach-Object { $_.Outcome }) -join ', '
        throw "Invalid acceptance-probe contract for ${Id}: $reasons."
    }
}

# Resolve from the active journal first, then the archive journal (so updating
# or reviving an Archived ticket still works under the split).
$records = [System.Collections.Generic.List[object]]::new()
# S1437: read -> mutate -> write is one critical section. Two processes holding the same
# snapshot lose one change entirely - the later write replaces the whole journal.
Enter-CatalogLock
foreach ($r in (Read-Catalog)) { $records.Add($r) }

$idx = -1
for ($i = 0; $i -lt $records.Count; $i++) {
    if ($records[$i].id -eq $Id) { $idx = $i; break }
}
if ($idx -lt 0) {
    for ($i = 0; $i -lt $records.Count; $i++) {
        if (Test-RecordFormerId -Record $records[$i] -Id $Id) {
            $resolvedId = [string]$records[$i].id
            Write-Host "update: $Id is a former id of $resolvedId" -ForegroundColor DarkGray
            $Id = $resolvedId
            $idx = $i
            break
        }
    }
}

$fromArchive = $false
$old = $null
if ($idx -ge 0) {
    $old = $records[$idx]
} else {
    $archRecords = Read-JsonlFile -Path (Get-ArchivePath)
    foreach ($r in $archRecords) {
        if ($r.id -eq $Id) { $old = $r; $fromArchive = $true; break }
    }
    if ($null -eq $old) {
        foreach ($r in $archRecords) {
            if (Test-RecordFormerId -Record $r -Id $Id) {
                $resolvedId = [string]$r.id
                Write-Host "update: $Id is a former id of $resolvedId" -ForegroundColor DarkGray
                $Id = $resolvedId
                $old = $r
                $fromArchive = $true
                break
            }
        }
    }
}
if ($null -eq $old) { throw "Record '$Id' not found." }

$oldStatus = $old.status
if ($PSBoundParameters.ContainsKey('ExpectedStatus') -and $oldStatus -ne $ExpectedStatus) {
    Exit-CatalogLock
    throw "Cannot update '$Id': expected status '$ExpectedStatus', found '$oldStatus'."
}

# Build mutable copy preserving all current fields.
$updated = [pscustomobject]@{
    id       = [string]$old.id
    name     = [string]$old.name
    status   = [string]$old.status
    priority = [int]$old.priority
    file     = [string]$old.file
    created  = [string]$old.created
    updated  = [string]$old.updated
}
if ($old.PSObject.Properties.Name -contains 'tier' -and $null -ne $old.tier -and "$($old.tier)" -ne '') {
    $updated | Add-Member -NotePropertyName 'tier' -NotePropertyValue ([int]$old.tier)
}
$fixedKeys = @('id','name','status','priority','tier','file','created','updated')
foreach ($prop in $old.PSObject.Properties) {
    if ($fixedKeys -notcontains $prop.Name -and -not ($updated.PSObject.Properties.Name -contains $prop.Name)) {
        $updated | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value
    }
}

if ($PSBoundParameters.ContainsKey('Status'))   { $updated.status   = $Status }
if ($PSBoundParameters.ContainsKey('Name'))     { $updated.name     = $Name }
if ($PSBoundParameters.ContainsKey('File'))     { $updated.file     = ($File -replace '\\','/') }
if ($PSBoundParameters.ContainsKey('Priority')) { $updated.priority = $Priority }
if ($PSBoundParameters.ContainsKey('Title')) {
    $cleanTitle = $Title.Trim()
    if ($cleanTitle -eq '') {
        if ($updated.PSObject.Properties.Name -contains 'title') { $updated.PSObject.Properties.Remove('title') }
    }
    elseif ($updated.PSObject.Properties.Name -contains 'title') { $updated.title = $cleanTitle }
    else { $updated | Add-Member -NotePropertyName 'title' -NotePropertyValue $cleanTitle }
}

# StatusNote: explicit non-null value updates the record; auto-clear on a status change that lands on a
# non-Block* status without a new note. S2796: this used to fire only on the way OUT of a Block* status,
# but Partial, Broken and In Progress write a note too, and Partial -> Verified left the audit failure
# in the journal and in the spec header of a ticket that now claimed to be closed. A re-run of the SAME
# status (a header repair, S2512) and a move between Block* statuses keep the note as before - a Block*
# entry carries its own reason (TASK-FLOW rule 7).
$resolvedNote = $null   # $null = don't touch header note; '' = clear; non-empty = set
if ($PSBoundParameters.ContainsKey('StatusNote')) {
    $resolvedNote = $StatusNote   # caller's explicit intent (may be '' to clear)
    if ($StatusNote -ne '') {
        if ($updated.PSObject.Properties.Name -contains 'statusNote') { $updated.statusNote = $StatusNote }
        else { $updated | Add-Member -NotePropertyName 'statusNote' -NotePropertyValue $StatusNote }
    } else {
        # Explicit clear: remove field from record
        if ($updated.PSObject.Properties.Name -contains 'statusNote') {
            $updated.PSObject.Properties.Remove('statusNote')
        }
    }
} elseif ($PSBoundParameters.ContainsKey('Status') -and $oldStatus -ne $updated.status -and $updated.status -notlike 'Block*') {
    # Changing to a non-Block* status without a new note: auto-clear so stale notes don't linger.
    $resolvedNote = ''
    if ($updated.PSObject.Properties.Name -contains 'statusNote') {
        $updated.PSObject.Properties.Remove('statusNote')
    }
}
if ($Tier -ge 0) {
    if ($updated.PSObject.Properties.Name -contains 'tier') { $updated.tier = $Tier }
    else { $updated | Add-Member -NotePropertyName 'tier' -NotePropertyValue $Tier }
}

# Closing gates: any transition INTO a closed status runs the durable-evidence contract
# (S1606) and the carried-open-item contract (S1607). Both live in Assert-ClosingGates so
# this path and close.ps1 enforce the same set - a second copy here is what let close.ps1
# drift into enforcing nothing at all.
$gatesWatch = [Diagnostics.Stopwatch]::StartNew()
if ($PSBoundParameters.ContainsKey('Status')) {
    # S2581 - the note travels with the transition. The gate judges what is being WRITTEN, and
    # the journal below still holds the previous note, so a checker reading the record would
    # validate the text being replaced rather than the text replacing it.
    Assert-ClosingGates -Id $Id -OldStatus $oldStatus -NewStatus $Status `
        -StatusNote ([string]$StatusNote) -NoteSupplied ($PSBoundParameters.ContainsKey('StatusNote')) `
        -DeferProbeExit -CheckOnly:$Check
}
elseif ($PSBoundParameters.ContainsKey('StatusNote') -and $oldStatus -eq 'Archived') {
    # TASK-FLOW 0.52: a note rewritten on an archived row is its archive reason.
    Assert-ArchiveReason -Id $Id -OldStatus 'Archived' -Reason $StatusNote -Supplied $true
}

# Owner-Inputs gate: any transition INTO Approved requires the spec file's
# "Owner inputs (Approval gate)" subsection (found by heading text) to be present and every bullet
# inside it to carry a concrete value. The set of bullets is decided by /spec
# at draft time based on the spec's detected character (relevance-driven; not
# a hardcoded list). Universally required: 'Related tickets'.
# The gate runs only on the specific transition $oldStatus -> Approved.
if ($PSBoundParameters.ContainsKey('Status') -and $Status -eq 'Approved' -and $oldStatus -ne 'Approved') {
    $checker = Join-Path $PSScriptRoot 'check-owner-inputs.ps1'
    if ([IO.File]::Exists($checker)) { # native-guard: own harness sibling script check
        $global:LASTEXITCODE = 0
        $checkerOutput = Invoke-WithSpecCatalogReuse { & $checker -Id $Id 2>&1 }
        if ($LASTEXITCODE -ne 0) {
            Write-Host ""
            Write-Host "Owner-Inputs gate blocked promotion of $Id -> Approved:" -ForegroundColor Yellow
            $checkerOutput | ForEach-Object { Write-Host $_ }
            Write-Host ""
            throw ("Cannot promote '{0}' to Approved: the Owner inputs section is incomplete. Fill every bullet present in it with a concrete value (placeholders in square brackets are rejected), ensure 'Related tickets' is present, then re-run update.ps1." -f $Id)
        }
    }
}

if ($Check) {
    Exit-CatalogLock
    Write-Output ("CHECK PASS {0} {1} -> {2}: no gate refuses; nothing was written." -f $Id, $oldStatus, $Status)
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 0
    exit 0
}

$updated.updated = Get-Now

Assert-Record -Record $updated

# CANONR-0236 - the BlockNeedUserTest exit step (probe removal, then check-probe-absent.ps1) runs only
# now, after every read-only gate above passed, so a refused transition never leaves a ticket without its probes.
if ($PSBoundParameters.ContainsKey('Status')) {
    Invoke-ProbeExitStep -Id $Id -OldStatus $oldStatus -NewStatus $Status
}
Add-SzaPhaseSince 'gates' $gatesWatch

# TASK-FLOW rule 70 (S0076): a ticket entering Implemented, Verified or BlockNeedUserTest takes its spec file (and
# folder) into paths.specArchiveDir, and one leaving them for an open status brings them back. After every gate above
# (they read the file where the row still names it), under the lock, before the write so the row carries the new
# `file`. Best effort: a refusal is a printed reason, never a failed status change.
if ($PSBoundParameters.ContainsKey('Status')) {
    $homeMove = Move-SpecToStatusHome -Record $updated -OldStatus ([string]$oldStatus) -NewStatus ([string]$updated.status)
    if ($homeMove.moved) { $updated.file = $homeMove.file }
    if ($homeMove.note) { Write-Host ("  spec file {0}" -f $homeMove.note) -ForegroundColor DarkGray }
}

# Route the write to the journal that matches the NEW status, handling all four
# transitions (active<->active, active->archive, archive->active, archive->archive).
$newIsArchived = ($updated.status -eq 'Archived')
if ($newIsArchived) {
    Add-ArchiveRecord -Record $updated                       # upsert into archive
    if (-not $fromArchive) {                                 # was active: drop it there
        $remaining = @($records | Where-Object { $_.id -ne $Id })
        Write-Catalog -Records ([object[]]$remaining)
    }
} else {
    if ($fromArchive) {                                      # revive: archive -> active
        $archKeep = @((Read-JsonlFile -Path (Get-ArchivePath)) | Where-Object { $_.id -ne $Id })
        Write-ArchiveCatalog -Records ([object[]]$archKeep)
        $records.Add($updated)
        Write-Catalog -Records $records.ToArray()
    } else {                                                 # in-place active update
        $records[$idx] = $updated
        if ($PSBoundParameters.ContainsKey('Status') -and $updated.status -ceq 'BlockByOtherTask') {
            . (Join-Path $PSScriptRoot '_ticket-source.ps1')    # TASK-FLOW 0.79 item C
            Set-TicketSplitKind -Records $records -Id $Id -Note ([string]$updated.statusNote)
            . (Join-Path $PSScriptRoot '_release-prep.ps1')
            $unheld = @(Get-ReleasePrepUnheldSplitChildren -ProjectRoot (Get-SzaProjectRoot) -Records $records.ToArray() `
                    -State (Read-ReleasePrepState -SpecsDir (Get-SzaPath 'specsDir')) -Id $Id)
            if ($unheld.Count) {
                Write-Warning "$Id is in docsAllowed, but its split children do not inherit the owner's allowance: $($unheld -join ', '). Give each documentation-only child '**Stage:** release-prep-docs', or the owner runs release-prep.ps1 allow for it."
            }
        }
        Write-Catalog -Records $records.ToArray()
    }
}

# Mirror the new status into the spec file's human-readable **Status:** header so
# it never drifts from the journal (the owner reads that header directly). Shared
# fail-soft helper in _lib.ps1; only the first header line is touched, deeper
# ADR / Proposal **Status:** lines are left alone. The journal write above is the
# source of truth and is never rolled back by a header problem.
$statusChanged = $PSBoundParameters.ContainsKey('Status') -and $oldStatus -ne $updated.status
$noteExplicit  = $PSBoundParameters.ContainsKey('StatusNote')
# S2512: the sync is keyed to "-Status was asked for", NOT to "the journal moved". Keyed to the
# move, a re-run of the SAME status was a no-op for the header, so a journal/header divergence had
# no CLI repair at all - the only remaining cure was hand-editing the spec file, which the rules
# otherwise forbid. Measured on the diverged fixture: `S9002 Tactical -> Tactical`, exit 0, header
# left reading Approved. Syncing unconditionally costs one read, because Sync-SpecHeaderStatus
# skips the write outright when the text would not change, and it makes any ordinary transition
# repair a drifted header on the way past.
$headerWrote = $false
$syncedSpecText = $null
if ($PSBoundParameters.ContainsKey('Status') -or $noteExplicit) {
    $quizEntryDay = if ($statusChanged -and $updated.status -eq 'BlockQuestions') { Get-QuizEntryDay $updated.updated }
    $headerOk = Sync-SpecHeaderStatus -PathRef $updated.file -Status $updated.status `
        -StatusNote $resolvedNote -QuizEntryDay $quizEntryDay -Wrote ([ref]$headerWrote) -TextOut ([ref]$syncedSpecText) -PreserveMtime:(-not $statusChanged)
    if ($headerOk -and $headerWrote) {
        $noteHint = if ($null -ne $resolvedNote -and $resolvedNote -ne '') { ' + note' } elseif ($resolvedNote -eq '') { ' (note cleared)' } else { '' }
        Write-Host ("  header synced -> {0}{1}" -f $updated.status, $noteHint) -ForegroundColor DarkGray
    }
}

# CANONR-1546: the warm process of pqtickets does not spool block links; the hook below runs them at once.
if ($script:ProjectionPending -and (Test-SzaWriteAsync) -and $env:SZA_BLOCK_LINKS -ne '0' -and $PSBoundParameters.ContainsKey('Status') -and
    -not [AppDomain]::CurrentDomain.GetData('SzaTicketWarm')) {
    if (-not (Test-SzaFunction Get-SzaPendingBlockLinks)) { . (Join-Path $PSScriptRoot '_block-links-hook.ps1') }
    $script:PendingDeferredBlockLinks = @(Get-SzaPendingBlockLinks -Id $Id -OldStatus $oldStatus -NewStatus $updated.status -NoteChanged:$noteExplicit -FileRef ([string]$updated.file) -SpecText $syncedSpecText)
}

Exit-CatalogLock

Write-Output ("{0} {1} -> {2}" -f $Id, $oldStatus, $updated.status)

# TASK-FLOW rule 69: the back-link on entry into BlockByOtherTask, and the release of the tickets this one holds
# after any status move. After the lock, best effort, never changes the exit code.
if ($PSBoundParameters.ContainsKey('Status')) {
    if (-not (Test-SzaFunction Invoke-BlockLinksHook)) { . (Join-Path $PSScriptRoot '_block-links-hook.ps1') }
    Invoke-BlockLinksHook -Id $Id -OldStatus $oldStatus -NewStatus $updated.status -NoteChanged:$noteExplicit -FileRef ([string]$updated.file) -SpecText $syncedSpecText
}

# S2372: a status transition is a moment sibling sessions want to see. Posted in-process
# so the catalog mutator avoids spawning another pwsh, and best effort so a chat failure
# cannot change the transition that already happened.
if ($statusChanged) {
    try {
        # The chat store and the lock table it reads its windows from, not the whole lock library (CANONR-1207).
        Invoke-WithSpecCatalogReuse {
            Set-StrictMode -Off
            if (-not (Test-SzaFunction New-AgentChatMessage)) {
                . (Get-SzaHarnessScript 'locks/agent-lock-base.ps1')
                . (Get-SzaHarnessScript 'chat/agent-chat-store.ps1')
            }
            $null = New-AgentChatMessage -Kind status -Ticket $Id -Note ("{0} -> {1}" -f $oldStatus, $updated.status) -NoSweep -Quiet
        } *> $null
    } catch { }
}
Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 0
exit 0
