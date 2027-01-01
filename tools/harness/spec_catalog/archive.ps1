<#
.SYNOPSIS
    Archive one or more specs: move their files to PLAN/archive/ and flip the records to Archived.
.DESCRIPTION
    S2400: a list of ids is archived in ONE process under ONE catalog lock, with one archive-journal
    write and one active-journal write (hence one release-queue reconcile). The release step 12c used
    to call this once per id - 187 interpreter starts, 187 rewrites of the 2279-row archive journal
    and 187 reconciles for one identical end state, all of it waited for in the foreground.

    Every id is resolved BEFORE the first write (bulk-update.ps1's shape): an invalid or unknown id is
    reported and skipped, never allowed to abort the ids after it. Per-id failures inside the critical
    section are collected the same way. The summary line `ARCHIVED: n of N [| FAILED: ..]` is printed
    only for a multi-id call; a single-id call keeps its historical one-line output.

    `-Id` accepts an array or one comma-joined string: `pwsh -File` binds `-Id a,b` as ONE element
    and refuses separate elements as positional, so every caller crossing a process boundary sends
    the CSV form (S1184).

    S2617: an id whose strategic artefact is absent is REFUSED, not archived behind a warning. The
    archive record is the only durable account of why a closed decision was made, so a row whose
    `file` names a path that does not exist is a lie the catalog then carries forever - and the
    moment of archiving is the only one at which the loss is fresh enough to be recoverable. The
    refusal names both probed paths and all three ways forward, because a refusal with no exit
    would strand the record in the active journal and back into PLAN/RELEASE_READY.md on every
    release. `-AllowMissingArtefact` is the third of those exits.

    TASK-FLOW 0.52: an entry into Archived carries one line, kept in `statusNote` - `-Reason` (`duplicate of <id>`,
    `not needed: <why>` or `done in <id>`; one reason for every id of the call), or `-FromShipment`, which writes
    `shipped in v<version> (release <N>)` from each row's own newest shipment and refuses a row that records none.
    A row already `Archived` keeps what it holds.

    Exit codes:
      0  every id archived (including any archived under -AllowMissingArtefact, which is behaviour
         the caller asked for, not a failure).
      1  at least one id failed (invalid, not found, already archived with nothing left to move, a
         missing strategic artefact without -AllowMissingArtefact, or a move/journal error) - the
         failed ids are named in the output.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]] $Id,

    # Archive an id whose strategic artefact is gone anyway. The record keeps its original `file`
    # path - no fabricated one is invented - and the id is named after `NO ARTEFACT:` on the summary
    # line. The durable registry of a known loss stays scripts/quality/archive-artefacts-baseline.txt
    # in the consuming repo; this switch is per-call, so it cannot silently become a second one.
    [switch] $AllowMissingArtefact,

    # The archive reason of every id in this call (TASK-FLOW 0.52).
    [Alias('StatusNote','Note')]
    [string] $Reason,

    # The release sweep's form: each id takes the reason its recorded shipment proves.
    [switch] $FromShipment,

    [switch] $Sync
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')

# CANONR-1566: while the write mode of this project is `program`, the resident ticket program archives (this same
# script, in its warm process). A change it does not cover, no answer or any error: the code below runs as before.
$programAnswer = $null
try {
    . (Join-Path $PSScriptRoot '..\lib\ticket-write-client.ps1')
    $programAnswer = Get-SzaProgramScript -Harness (Split-Path -Parent $PSScriptRoot) -Name 'archive' -Bound $PSBoundParameters
} catch { $programAnswer = $null }
if ($null -ne $programAnswer) {
    Write-SzaProgramAnswer $programAnswer
    exit ([int]$programAnswer.exit)
}

# Under _lib.ps1's $ErrorActionPreference = 'Stop', Write-Error/throw raise
# terminating errors that abort the script before reaching `exit 1`. The trap
# below converts any such terminating error into a proper exit-1 contract,
# so callers can rely on $LASTEXITCODE.
$cmdTimer = $null
trap {
    if ($null -ne $cmdTimer) { Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 1 }
    Write-Host $_ -ForegroundColor Red
    exit 1
}

. (Join-Path $PSScriptRoot '_lib.ps1')
$script:SzaWriteSync = [bool]$Sync
$cmdTimer = Start-SzaCommandTiming -Command 'archive'
Repair-PendingOverviewRefresh

$ids = @($Id | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
if ($ids.Count -eq 0) { throw "No id given (-Id must carry at least one S#### id)." }

$repoRoot = (Get-SzaProjectRoot)
# The archive keeps the reasoning behind closed decisions in the local specification workspace.
# Both the workspace and its archive are ignored by Git; a separate backup may preserve them.
# The folder sits beside the archive JOURNAL, so an alternate-catalog run (FMS_SPEC_CATALOG_DIR,
# S1534) moves fixture files into its own sandbox instead of the production PLAN/archive/.
#
# S0076 / TASK-FLOW rule 70: the destination is the directory the row will name, paths.specArchiveDir. It used to
# be "<journal folder>/archive" whatever the profile said, so a repository that declares another archive
# directory (the canon's own is PLAN/DONE) had its files sent to one folder and its rows pointing at the other.
# An alternate-catalog run keeps the sandbox rule above.
$doneDir = if (Get-SzaEnv 'SPEC_CATALOG_DIR') {
    Join-Path (Split-Path -Parent (Get-ArchivePath)) 'archive'
} else {
    [System.IO.Path]::GetFullPath((Get-SzaPath 'specArchiveDir')).TrimEnd('\', '/')
}
if (-not (Test-SzaFileDoPath -Path $doneDir)) {
    New-SzaFileDoDirectory -Path $doneDir -Permanent
}
$doneLabel = if ($doneDir.StartsWith($repoRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
    ($doneDir.Substring($repoRoot.Length).TrimStart('\', '/') -replace '\\', '/') + '/'
} else {
    ($doneDir -replace '\\', '/') + '/'
}
# Since rule 70 a ticket usually reaches archive.ps1 with its file already in the archive directory; moving a
# file onto itself is a failure under -Force, so a path that is already its destination is left alone.
function Test-SamePath([string] $A, [string] $B) {
    return ([System.IO.Path]::GetFullPath($A).TrimEnd('\', '/') -ieq [System.IO.Path]::GetFullPath($B).TrimEnd('\', '/'))
}

$planDir = [System.IO.Path]::GetFullPath((Get-SzaPath 'specsDir')).TrimEnd('\', '/')
$specsRelLabel = ([string](Get-SzaPath 'specsDir' -Relative) -replace '\\', '/').TrimEnd('/')
$lines      = [System.Collections.Generic.List[string]]::new()
$failed     = [System.Collections.Generic.List[string]]::new()
$plans      = [System.Collections.Generic.List[object]]::new()
# S2617: ids archived with no strategic artefact found. A lone Write-Warning is unreadable in the
# release sweep's stream - step 12c archived 187 ids in one process - so the fact has to reach the
# one line an operator actually reads, the summary.
$noArtefact = [System.Collections.Generic.List[string]]::new()

if ($FromShipment -and $PSBoundParameters.ContainsKey('Reason')) { throw 'Give -Reason or -FromShipment, not both.' }
# A shipment recorded only in the file an older tool wrote is put on its row first, so it can prove the reason.
if ($FromShipment) { Save-LegacyPlanImport }

# Phase 1: resolve every id and locate its artefacts before anything is touched.
foreach ($oneId in $ids) {
    if (-not (Test-SzaTicketId $oneId)) {
        $failed.Add($oneId); $lines.Add("${oneId}: invalid id (must match $(Get-SzaTicketIdDisplay))."); continue
    }
    $record = Find-Record -Id $oneId
    if (-not $record) {
        $failed.Add($oneId); $lines.Add("${oneId}: record not found."); continue
    }

    $slug = $record.name
    # Prefer the catalog path because some specs were renamed after ticket creation.
    $recordFileRelative = if ($record.PSObject.Properties.Name -contains 'file' -and "$($record.file)" -ne '') {
        [string]$record.file
    } else {
        [string](Get-SzaProfileValue 'grammar.specFileTemplate') -f $oneId, $slug
    }
    $recordFilePath   = Join-Path $repoRoot ($recordFileRelative -replace '/', '\')
    $fallbackSpecFile = Join-Path $planDir "${oneId}_${slug}.md"

    $doneRecordSpecFile = Join-Path $doneDir ([System.IO.Path]::GetFileName($recordFilePath))
    $doneFallbackSpecFile = Join-Path $doneDir "${oneId}_${slug}.md"

    $specFile = $null
    $candidates = [string[]]@(@($recordFilePath, $fallbackSpecFile, $doneRecordSpecFile, $doneFallbackSpecFile) | Select-Object -Unique)
    $candidateExists = @(Test-SzaFileDoPaths -Path $candidates -PathType Leaf)
    for ($ci = 0; $ci -lt $candidates.Count; $ci++) {
        if ($candidateExists[$ci]) { $specFile = $candidates[$ci]; break }
    }

    $searchDirs = @(([System.IO.Path]::GetDirectoryName($recordFilePath)), $planDir) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique
    $tacticalSeen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $tacticalDirs = [System.Collections.Generic.List[string]]::new()
    $doneNorm = $doneDir.TrimEnd('\', '/')
    $dirSep = [System.IO.Path]::DirectorySeparatorChar
    foreach ($sd in $searchDirs) {
        foreach ($fd in (Find-SpecFolders -Record $record -Directory $sd -ExcludeDir $doneDir -FileAbs $recordFilePath)) {
            $fdNorm = $fd.TrimEnd('\', '/')
            if ($fdNorm -ieq $doneNorm -or $fdNorm.StartsWith($doneNorm + $dirSep, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            if ($tacticalSeen.Add($fdNorm)) { $tacticalDirs.Add($fd) }
        }
    }

    $expectedArchiveRel = if ($null -ne $specFile) {
        ((Get-SzaPath 'specArchiveDir' -Relative) -replace '\\', '/').TrimEnd('/') + '/' + (Split-Path -Path $specFile -Leaf)
    } else { '' }
    $specNeedsMove = ($null -ne $specFile) -and (-not (Test-SamePath ([System.IO.Path]::GetDirectoryName($specFile)) $doneDir))
    $rowNeedsRelink = ($null -ne $specFile) -and ($recordFileRelative -ine $expectedArchiveRel)

    if ($record.status -eq 'Archived' -and -not $specNeedsMove -and $tacticalDirs.Count -eq 0 -and -not $rowNeedsRelink) {
        $failed.Add($oneId); $lines.Add("${oneId}: already Archived."); continue
    }
    if ($record.status -eq 'Archived') {
        Write-Warning "$oneId is already Archived in the catalog; continuing to repair/move remaining artefacts from $specsRelLabel/."
    }

    # S2617: refuse here, in phase 1, so a refused id never enters $plans and nothing is moved for
    # it - that separation is the whole reason phase 1 exists. An already-Archived record is
    # exempt: its archive row was written by an earlier call, this one only carries the leftovers
    # of a partial move across, and refusing would make those leftovers unmovable forever.
    if ($null -eq $specFile -and -not $AllowMissingArtefact -and $record.status -ne 'Archived') {
        $failed.Add($oneId)
        # Deduplicated for the same reason the candidate loop above is: the record path and the
        # fallback are the SAME string for every id that was never renamed, which is most of them,
        # and "looked in 'X' and 'X'" reads as a bug in the message rather than a missing file.
        $fallbackRel = ($fallbackSpecFile.Substring($repoRoot.Length).TrimStart('\', '/') -replace '\\', '/')
        $probed = @($recordFileRelative, $fallbackRel) | Select-Object -Unique
        $probedStr = ($probed | ForEach-Object { "'$_'" }) -join ' and '
        $lines.Add(("{0}: strategic artefact not found - looked in {1}. The archive record would name a path that does not exist. Three ways on: the text is elsewhere -> fix the path with update.ps1 and re-run; the record never had a text (an orphan) -> delete.ps1, there is nothing to archive; the text existed and is lost -> re-run with -AllowMissingArtefact." -f $oneId, $probedStr))
        continue
    }

    $oneReason = $null
    if ($record.status -ne 'Archived') {
        $oneReason = if ($FromShipment) { Get-ShippedArchiveReason -Record $record } else { $Reason }
        $problem = if ($FromShipment -and $null -eq $oneReason) { 'the ledger records no shipment of this ticket with a release version' }
                   else { Test-ArchiveReason -Record $record -Reason $oneReason }
        if ($null -ne $problem) {
            $failed.Add($oneId); $lines.Add("${oneId}: not archived - $problem."); continue
        }
    }

    $plans.Add([pscustomobject]@{
        Id           = $oneId
        Reason       = $oneReason
        Record       = $record
        SpecFile     = $specFile
        SpecFileRel  = $recordFileRelative
        TacticalDirs = $tacticalDirs
    })
}

# S4270 - a record still in BlockNeedUserTest leaves its probes behind only if nothing removes them,
# and archive.ps1 is the path that would otherwise archive them unremoved. With probes.removeOnExit
# true, each such record gets the same remover and the same checker as an exit through update.ps1,
# BEFORE the catalog critical section below is entered: the remover takes a code-domain lock, and
# taking it inside the catalog lock would order the two the other way round from every source edit.
# A refused id is dropped from $plans, so nothing is moved or written for it. Records in any other
# status are not touched. With the key false this block does not run and archive.ps1 touches no probe.
#
# S0056 - all such records go through ONE Invoke-ProbeRemovalBatch call: one scan of the tree, one
# code lock over the union of the files that carry their probes, one absence check afterwards. The
# per-record loop that stood here entered and released the lock and re-read the tree for every id -
# 63 ids, 27 minutes. A refusal is still per id: the batch returns one verdict per record, and a
# thrown error (nothing was judged) refuses every id of the batch rather than archiving any of them.
if ([bool](Get-SzaProfileValue 'probes.removeOnExit')) {
    $leavingIds = @($plans | Where-Object { [string]$_.Record.status -eq 'BlockNeedUserTest' } | ForEach-Object { $_.Id })
    if ($leavingIds.Count -gt 0) {
        $probeVerdict = @{}
        try {
            $probeVerdict = Invoke-ProbeRemovalBatch -Id $leavingIds -NewStatus 'Archived'
        }
        catch {
            foreach ($leavingId in $leavingIds) { $probeVerdict[$leavingId] = $_.Exception.Message }
        }
        $kept = [System.Collections.Generic.List[object]]::new()
        foreach ($plan in $plans) {
            $refusal = if ($leavingIds -contains $plan.Id) { $probeVerdict[$plan.Id] } else { $null }
            if ($null -eq $refusal) { $kept.Add($plan); continue }
            $failed.Add($plan.Id)
            $lines.Add("$($plan.Id): $refusal")
        }
        $plans = $kept
    }
}

# Phase 2: one critical section for the whole list. S1437: read -> mutate -> write is one critical
# section; two processes holding the same snapshot lose one change entirely. Both journals are read
# once and written once - the per-id Add-ArchiveRecord path re-read and rewrote the whole archive
# journal for every id, which is what made the release sweep scale with the archive's size.
$archivedIds = [System.Collections.Generic.HashSet[string]]::new()
$headers = [System.Collections.Generic.List[hashtable]]::new()
if ($plans.Count -gt 0) {
    Enter-CatalogLock
    try {
        $allRecords = [System.Collections.Generic.List[object]]::new()
        foreach ($r in (Read-Catalog)) { $allRecords.Add($r) }
        $activeById = @{}
        foreach ($r in $allRecords) { $activeById[[string]$r.id] = $r }

        # Keyed by id so re-archiving replaces the row instead of duplicating it (idempotent, as before).
        $archiveById = [ordered]@{}
        foreach ($r in (Read-JsonlFile -Path (Get-ArchivePath))) { $archiveById[[string]$r.id] = $r }

        foreach ($plan in $plans) {
            $oneId = $plan.Id
            try {
                $moved = [System.Collections.Generic.List[string]]::new()
                if ($null -ne $plan.SpecFile) {
                    $specFileName = Split-Path -Path $plan.SpecFile -Leaf
                    $dstSpec = Join-Path $doneDir $specFileName
                    if (-not (Test-SamePath $plan.SpecFile $dstSpec)) {
                        if (Test-SzaFileDoPath -Path $dstSpec) {
                            throw "not moved: $doneLabel$specFileName already exists"
                        }
                        Move-PathWithRetry -Source $plan.SpecFile -Destination $dstSpec
                        $moved.Add($specFileName)
                    } else {
                        $moved.Add("$specFileName (already there)")
                    }
                } else {
                    $noArtefact.Add($oneId)
                    Write-Warning "Strategic file not found in $specsRelLabel for '$($plan.SpecFileRel)' - skipping file move."
                }
                foreach ($tacticalDir in $plan.TacticalDirs) {
                    $tacticalDirName = Split-Path -Path $tacticalDir -Leaf
                    $dstTactical = Join-Path $doneDir $tacticalDirName
                    if (-not (Test-SamePath $tacticalDir $dstTactical)) {
                        if (Test-SzaFileDoPath -Path $dstTactical) {
                            throw "not moved: $doneLabel$tacticalDirName/ already exists"
                        }
                        Move-PathWithRetry -Source $tacticalDir -Destination $dstTactical -Directory
                        $moved.Add("${tacticalDirName}/")
                    } else {
                        $moved.Add("${tacticalDirName}/ (already there)")
                    }
                }

                # When the id is no longer in the active journal (already moved to archive),
                # fall back to the record resolved earlier via Find-Record's archive fallback.
                $old = if ($activeById.ContainsKey($oneId)) { $activeById[$oneId] } else { $plan.Record }

                # S1620: record where the file actually IS, not where it used to be. Only rewrite when a
                # file was really moved: a record whose artefact was never found keeps its original path
                # rather than gaining a fabricated one.
                $archivedFileRef = [string]$old.file
                if ($null -ne $plan.SpecFile) {
                    $archivedFileRef = (Get-SzaPath 'specArchiveDir' -Relative) + '/' + (Split-Path -Path $plan.SpecFile -Leaf)
                }

                $archived = [pscustomobject]@{
                    id       = [string]$old.id
                    name     = [string]$old.name
                    status   = 'Archived'
                    priority = 0
                    file     = $archivedFileRef
                    created  = [string]$old.created
                    updated  = (Get-Now)
                }
                if ($old.PSObject.Properties.Name -contains 'tier' -and $null -ne $old.tier -and "$($old.tier)" -ne '') {
                    $archived | Add-Member -NotePropertyName 'tier' -NotePropertyValue ([int]$old.tier)
                }
                # The old 'statusNote' is not carried over: it describes what a Block* status is waiting
                # for, and Archived waits for nothing. Archiving straight from BlockQuestions used to freeze
                # a stale "owner decision needed" note into the archive journal forever (S1186). The note an
                # archived row keeps is its archive reason; a row archived earlier keeps its own.
                $keptNote = if ($null -ne $plan.Reason) { $plan.Reason }
                            elseif ($old.status -eq 'Archived' -and $old.PSObject.Properties.Name -contains 'statusNote') { [string]$old.statusNote }
                if ($keptNote) { $archived | Add-Member -NotePropertyName 'statusNote' -NotePropertyValue $keptNote }
                $fixedKeys = @('id','name','status','priority','tier','file','created','updated','statusNote')
                foreach ($prop in $old.PSObject.Properties) {
                    if ($fixedKeys -notcontains $prop.Name -and -not ($archived.PSObject.Properties.Name -contains $prop.Name)) {
                        $archived | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value
                    }
                }
                Assert-Record -Record $archived

                $archiveById[$oneId] = $archived
                [void]$archivedIds.Add($oneId)
                if ($null -ne $plan.SpecFile) {
                    $headers.Add(@{ Path = (Join-Path $doneDir $specFileName); Note = $keptNote })
                }
                $movedStr = if ($moved.Count -gt 0) { $moved -join ', ' } else { '(no files found)' }
                $lines.Add("$oneId archived [priority -> 0]. Moved: $movedStr -> $doneLabel")
            }
            catch {
                $failed.Add($oneId)
                $lines.Add("${oneId}: $($_.Exception.Message)")
            }
        }

        if ($archivedIds.Count -gt 0) {
            Write-ArchiveCatalog -Records ([object[]]@($archiveById.Values))
            $remaining = @($allRecords | Where-Object { -not $archivedIds.Contains([string]$_.id) })
            Write-Catalog -Records ([object[]]$remaining)
        }
        # The header follows the ledger: written after the journals, with the reason the row now carries.
        foreach ($header in $headers) {
            [void](Sync-SpecHeaderStatus -PathRef $header.Path -Status 'Archived' -StatusNote $header.Note)
        }
    }
    finally {
        Exit-CatalogLock
    }
}

foreach ($line in $lines) { Write-Output $line }
# TASK-FLOW rule 69: an archived ticket releases the tickets it held (Archived releases unconditionally).
$archivedVar = Get-Variable -Name archivedIds -Scope Script -ErrorAction Ignore
if ($null -ne $archivedVar -and $null -ne $archivedVar.Value) {
    . (Join-Path $PSScriptRoot '_block-links-hook.ps1')
    foreach ($archivedId in @($archivedVar.Value)) {
        Invoke-BlockLinksHook -Id ([string]$archivedId) -OldStatus '' -NewStatus 'Archived'
    }
}
if ($ids.Count -gt 1) {
    $tail = ''
    if ($noArtefact.Count -gt 0) { $tail += ' | NO ARTEFACT: ' + ($noArtefact -join ', ') }
    if ($failed.Count -gt 0) { $tail += ' | FAILED: ' + ($failed -join ', ') }
    Write-Output ("ARCHIVED: $($archivedIds.Count) of $($ids.Count)$tail")
}
$finalCode = if ($failed.Count -gt 0) { 1 } else { 0 }
Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode $finalCode
exit $finalCode
