[CmdletBinding()]
param(
    [switch] $Strict
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')

. (Join-Path $PSScriptRoot '_lib.ps1')
. (Join-Path $PSScriptRoot '_ticket-source.ps1')

Set-StrictMode -Version Latest

$results = New-Object System.Collections.Generic.List[object]
$errCount  = 0
$warnCount = 0

function Add-Result {
    param([string] $Check, [string] $Level, [string] $Message)
    $results.Add([pscustomobject]@{ check = $Check; level = $Level; message = $Message })
    switch ($Level) {
        'FAIL' { $script:errCount++ }
        'WARN' { $script:warnCount++ }
    }
}

# 1. Schema (parse + required fields + enum) - validate the FULL catalog
#    (active + archive) so uniqueness/monotonicity see every id.
try {
    $records = Read-Catalog -IncludeArchived
    foreach ($r in $records) { Assert-Record -Record $r }
    Add-Result 'Schema'         'OK' ('parsed {0} records' -f $records.Count)
} catch {
    Add-Result 'Schema'         'FAIL' $_.Exception.Message
    $records = @()
}

# 2. Uniqueness
$idGroups = $records | Group-Object -Property id | Where-Object { $_.Count -gt 1 }
if ($idGroups) {
    foreach ($g in $idGroups) {
        Add-Result 'Uniqueness' 'FAIL' ('duplicate id {0} ({1} times)' -f $g.Name, $g.Count)
    }
} else {
    Add-Result 'Uniqueness'     'OK' 'all ids unique'
}

# 3. Monotonicity (dense first..max id of the grammar, archived included)
if ($records.Count -gt 0) {
    $nums = @($records | ForEach-Object {
        $n = ConvertTo-SzaTicketNumber ([string]$_.id)
        if ($null -ne $n) { $n }
    } | Sort-Object)
    $expected = 1
    $gaps = New-Object System.Collections.Generic.List[int]
    foreach ($n in $nums) {
        while ($expected -lt $n) { $gaps.Add($expected); $expected++ }
        $expected = $n + 1
    }
    # S1534: a gap whose id sits in the burned registry was removed on purpose and is accounted for.
    # Reporting it would bury a genuinely lost record among 21 known holes, which is the only thing
    # this check is here to catch.
    $burned = @{}
    foreach ($b in (Read-BurnedIds)) { $burned[$b.id] = $true }
    $unexplained = @($gaps | Where-Object { -not $burned.ContainsKey((Format-SzaTicketId $_)) })
    $accounted = $gaps.Count - $unexplained.Count
    $firstId = Format-SzaTicketId 1
    if ($nums.Count -eq 0) {
        Add-Result 'Monotonicity' 'OK' '(no record carries an id of the profile grammar)'
    } elseif ($unexplained.Count -gt 0) {
        Add-Result 'Monotonicity' 'WARN' ('id gaps: {0}' -f (($unexplained | ForEach-Object { Format-SzaTicketId $_ }) -join ', '))
    } elseif ($accounted -gt 0) {
        Add-Result 'Monotonicity' 'OK' ('dense {0}..{1} ({2} burned id(s) accounted for)' -f $firstId, (Format-SzaTicketId $nums[-1]), $accounted)
    } else {
        Add-Result 'Monotonicity' 'OK' ('dense {0}..{1}' -f $firstId, (Format-SzaTicketId $nums[-1]))
    }
} else {
    Add-Result 'Monotonicity'   'OK' '(empty journal)'
}

# 4. Filesystem -> journal: every PLAN/<id>_* file/folder has a record (the id grammar is the profile's: S####, SP-####)
#    An id in the burned registry is accounted for without a record: it was spent and the ledger deliberately does not
#    hold it - a ticket kept by hand before the project had a ledger is adopted that way (TASK-FLOW rule 11).
# The profile's specs directory, not a literal PLAN/: a project whose tickets live in tasks/ or docs/specifications/
# had no PLAN/ at all, and the listing below ended the run.
$repoRoot = (Get-SzaProjectRoot)
$planDir  = Get-SzaPath 'specsDir'
$idFragment = Get-SzaTicketIdFragment
# @(): a pipeline with no match is $null, and under StrictMode $null has no .Count - a repository
# with no <id>_ entry in PLAN/ yet would otherwise end the whole run here.
$prefixed = @(Get-SzaFileDoChildItems -Path $planDir -IncludeHidden | Where-Object { $_.Name -match ('^' + $idFragment + '_') })
$known = @{}
foreach ($r in $records) { $known[$r.id] = $true }
$burnedIds = @{}
foreach ($b in (Read-BurnedIds)) { $burnedIds[[string]$b.id] = $true }
$orphans = New-Object System.Collections.Generic.List[string]
foreach ($item in $prefixed) {
    if ($item.Name -match ('^(' + $idFragment + ')_')) {
        $id = $Matches[1]
        if (-not $known.ContainsKey($id) -and -not $burnedIds.ContainsKey($id)) {
            $orphans.Add($item.Name)
        }
    }
}
if ($orphans.Count -gt 0) {
    Add-Result 'FS->Journal' 'FAIL' ('orphan filesystem entries (no journal record): {0}' -f ($orphans -join ', '))
} else {
    Add-Result 'FS->Journal' 'OK' ('all {0} prefixed entries have a record or a burned id' -f $prefixed.Count)
}

# 5. Journal -> filesystem: every record should point at an existing file.
#    - Archived            : skipped - soft-deleted, file is expected to live under PLAN/archive/.
#    - Verified / Implemented : strategic spec already consumed by /spec-tech & /spec-dev; a
#                            missing .md is recoverable hygiene debt, not a blocker -> WARN.
#    - any other (in-flight) status : the spec is being worked on right now and MUST exist -> FAIL.
$workDoneStatuses = @('Verified', 'Implemented')
$missingActive = New-Object System.Collections.Generic.List[string]   # in-flight -> FAIL
$missingDone   = New-Object System.Collections.Generic.List[string]   # work-done -> WARN
$nonArchived = @($records | Where-Object { $_.status -ne 'Archived' })
$nonArchivedPaths = [string[]]@($nonArchived | ForEach-Object { Join-Path $repoRoot $_.file })
$nonArchivedExists = if ($nonArchivedPaths.Count -gt 0) { @(Test-SzaFileDoPaths -Path $nonArchivedPaths) } else { @() }
for ($ri = 0; $ri -lt $nonArchived.Count; $ri++) {
    $r = $nonArchived[$ri]
    if (-not $nonArchivedExists[$ri]) {
        if ($workDoneStatuses -contains $r.status) {
            $missingDone.Add(('{0} [{1}] ({2})' -f $r.id, $r.status, $r.file))
        } else {
            $missingActive.Add(('{0} [{1}] ({2})' -f $r.id, $r.status, $r.file))
        }
    }
}
if ($missingActive.Count -gt 0) {
    Add-Result 'Journal->FS' 'FAIL' ('missing files for in-flight specs: {0}' -f ($missingActive -join ', '))
}
if ($missingDone.Count -gt 0) {
    Add-Result 'Journal->FS' 'WARN' ('Verified/Implemented specs with missing .md (hygiene debt - restore or archive): {0}' -f ($missingDone -join ', '))
}
if ($missingActive.Count -eq 0 -and $missingDone.Count -eq 0) {
    Add-Result 'Journal->FS' 'OK' 'every non-archived record points at an existing file'
}

# 6. Naming pattern on `file` (no `_spec_` segment after the id prefix)
$bad = New-Object System.Collections.Generic.List[string]
foreach ($r in $records) {
    $fp = ($r.file -replace '\\','/')
    # Reuse the shared pattern rather than restating it: this check carried its own copy
    # and silently disagreed with Assert-Record when PLAN/archive/ was introduced (S1620) -
    # the mutators accepted a path the validator then called invalid.
    if ($fp -notmatch $script:FilePattern -or $fp -match '_spec_') {
        $bad.Add(('{0} -> {1}' -f $r.id, $r.file))
    }
}
if ($bad.Count -gt 0) {
    Add-Result 'Naming' 'FAIL' ('bad file pattern (must match {1}, no _spec_): {0}' -f ($bad -join '; '), $script:FilePattern)
} else {
    Add-Result 'Naming' 'OK' ('every file path matches {0} (no _spec_ segment)' -f $script:FilePattern)
}

# 7. Priority range
$badPri = New-Object System.Collections.Generic.List[string]
foreach ($r in $records) {
    if (-not ($r.PSObject.Properties.Name -contains 'priority')) {
        $badPri.Add(('{0}: missing priority' -f $r.id))
        continue
    }
    $p = [int]$r.priority
    if ($p -lt 0 -or $p -gt 100) {
        $badPri.Add(('{0}: priority={1}' -f $r.id, $p))
    }
}
if ($badPri.Count -gt 0) {
    Add-Result 'Priority' 'FAIL' ('out-of-range priority: {0}' -f ($badPri -join '; '))
} else {
    Add-Result 'Priority' 'OK' 'every record has priority in 0..100'
}

# 8. Stale specs (informational)
$stale = New-Object System.Collections.Generic.List[string]
foreach ($r in $records) {
    $days = Get-DaysSinceUpdated -Updated $r.updated
    $level = Get-StaleLevel -Status $r.status -Days $days
    if ($level -eq 'alert') { $stale.Add(('{0} ({1}d, {2})' -f $r.id, $days, $r.status)) }
}
if ($stale.Count -gt 0) {
    Add-Result 'Staleness' 'WARN' ('specs not updated > 30d: {0}' -f ($stale -join ', '))
} else {
    Add-Result 'Staleness' 'OK' 'no active spec older than 30d'
}

# 9. Archive split invariant: no Archived row in the active journal, no
#    non-Archived row in the archive journal.
try {
    $activeOnly  = Read-JsonlFile -Path (Get-CatalogPath)
    $archiveOnly = Read-JsonlFile -Path (Get-ArchivePath)
    $stray    = @($activeOnly  | Where-Object { $_.status -eq 'Archived' })
    $misfiled = @($archiveOnly | Where-Object { $_.status -ne 'Archived' })
    if ($stray.Count -gt 0) {
        Add-Result 'ArchiveSplit' 'FAIL' ('Archived records in active journal: {0}' -f (($stray | ForEach-Object { $_.id }) -join ', '))
    }
    if ($misfiled.Count -gt 0) {
        Add-Result 'ArchiveSplit' 'FAIL' ('non-Archived records in archive journal: {0}' -f (($misfiled | ForEach-Object { $_.id }) -join ', '))
    }
    if ($stray.Count -eq 0 -and $misfiled.Count -eq 0) {
        Add-Result 'ArchiveSplit' 'OK' ('split clean: {0} active, {1} archived' -f $activeOnly.Count, $archiveOnly.Count)
    }
} catch {
    Add-Result 'ArchiveSplit' 'FAIL' $_.Exception.Message
}

# 10. Complexity (S0015 R7, DEVELOPMENT.md section 8): the spec pass rewrites the capture default, so an
#     Approved ticket whose header still says "not assessed at capture" skipped that checkpoint. Only
#     Approved is judged - the checkpoint immediately precedes it. A spec with no line at all is not marked:
#     a ticket captured before the line existed keeps the runner's old routing. WARN at most, never FAIL:
#     the level steers a model choice, it does not make the ledger wrong. Same window and encoding as the
#     runner's reader (Get-TicketComplexity in batch/run-spec-queue.ps1).
$unassessed = New-Object System.Collections.Generic.List[string]
$approved = @($records | Where-Object { $_.status -eq 'Approved' })
$approvedPaths = [string[]]@($approved | ForEach-Object { Join-Path $repoRoot $_.file })
$approvedExists = if ($approvedPaths.Count -gt 0) { @(Test-SzaFileDoPaths -Path $approvedPaths -PathType Leaf) } else { @() }
for ($ai = 0; $ai -lt $approved.Count; $ai++) {
    if (-not $approvedExists[$ai]) { continue }
    $r = $approved[$ai]
    $specPath = $approvedPaths[$ai]
    foreach ($line in @(Get-SzaFileDoTextLines -Path $specPath -Head 40)) {
        if ($line -match '^\*\*Complexity:\*\*') {
            if ($line -match '^\*\*Complexity:\*\*\s*.*not assessed at capture') { $unassessed.Add($r.id) }
            break
        }
    }
}
if ($unassessed.Count -gt 0) {
    Add-Result 'Complexity' 'WARN' ("Approved tickets still 'not assessed at capture': {0} - rewrite the line at the spec pass (DEVELOPMENT.md section 8)" -f ($unassessed -join ', '))
} else {
    Add-Result 'Complexity' 'OK' 'no Approved ticket is still unassessed'
}

<# 11. Source (TASK-FLOW rule 3): an optional field. A row without it is valid - every row older than the
       field has none. A value outside the list is WARN at most, never FAIL: a reader ignores a value it does not
       know, so the ledger is not wrong, only less informative. #>
$badSource = New-Object System.Collections.Generic.List[string]
foreach ($r in $records) {
    $sourceProp = $r.PSObject.Properties['source']
    if ($null -eq $sourceProp) { continue }
    if (-not (Test-TicketSourceValue ([string]$sourceProp.Value))) { $badSource.Add(('{0}: {1}' -f $r.id, $sourceProp.Value)) }
}
if ($badSource.Count -gt 0) {
    Add-Result 'Source' 'WARN' ('source outside the known list ({0}): {1}' -f (@(Get-TicketSourceValues) -join ', '), ($badSource -join '; '))
} else {
    Add-Result 'Source' 'OK' 'every source is a known value (a row without the field is valid)'
}

<# 12. HeaderStatus (TASK-FLOW 0.52): the spec header is a rendering of the row. WARN at most: the ledger is
       right whatever the file says, and update.ps1 -Status <ledger status> rewrites the line. Archived rows are
       not read - many predate the rule. #>
$vocabulary = @(Get-SzaProfileValue 'grammar.statusVocabulary')
$headerDrift = New-Object System.Collections.Generic.List[string]
if (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache') {
    Add-SzaFileDoTextCache -Path @(foreach ($r in $records) {
            if ($r.status -ne 'Archived' -and $r.file) { Join-Path $repoRoot $r.file }
        })
}
foreach ($r in $records) {
    if ($r.status -eq 'Archived') { continue }
    $headerStatus = Get-SpecHeaderStatus -Path (Join-Path $repoRoot $r.file) -Vocabulary $vocabulary
    if ($null -ne $headerStatus -and $headerStatus -cne [string]$r.status) {
        $headerDrift.Add(('{0}: header {1}, ledger {2}' -f $r.id, $headerStatus, $r.status))
    }
}
if ($headerDrift.Count -gt 0) {
    Add-Result 'HeaderStatus' 'WARN' ('spec header differs from the ledger (rewrite with update.ps1 -Status <ledger status>): {0}' -f ($headerDrift -join '; '))
} else {
    Add-Result 'HeaderStatus' 'OK' 'every readable spec header mirrors its row'
}

<# 13. CriticalDefect (TASK-FLOW section 71): an optional additive field on ledger rows. A row without it is
       valid. Only 'data-loss' and 'build-break' are valid values; any other value is WARN at most, never FAIL. #>
$knownCriticalDefects = @('data-loss', 'build-break')
$badCriticalDefect = New-Object System.Collections.Generic.List[string]
foreach ($r in $records) {
    $defectProp = $r.PSObject.Properties['criticalDefect']
    if ($null -eq $defectProp) { continue }
    $defectValue = [string]$defectProp.Value
    if ($defectValue -cnotin $knownCriticalDefects) {
        $badCriticalDefect.Add(('{0}: {1}' -f $r.id, $defectValue))
    }
}
if ($badCriticalDefect.Count -gt 0) {
    Add-Result 'CriticalDefect' 'WARN' ('criticalDefect outside the known list ({0}): {1}' -f ($knownCriticalDefects -join ', '), ($badCriticalDefect -join '; '))
} else {
    Add-Result 'CriticalDefect' 'OK' 'every criticalDefect is a known value (a row without the field is valid)'
}

# Render report
$results | ForEach-Object {
    $color = switch ($_.level) { 'OK' { 'Green' }; 'WARN' { 'Yellow' }; default { 'Red' } }
    Write-Host ('  [{0}] {1,-14} {2}' -f $_.level, $_.check, $_.message) -ForegroundColor $color
}

Write-Host ''
Write-Host ('Summary: {0} OK, {1} WARN, {2} FAIL' -f
    (@($results | Where-Object level -eq 'OK').Count),   # @(..): 0 or 1 OK row has no .Count under strict mode
    $warnCount,
    $errCount
) -ForegroundColor Cyan

if ($errCount -gt 0) {
    Write-Error ("spec-catalog validate: {0} FAIL check(s) - fix the [FAIL] rows above before mutating the catalog." -f $errCount) -ErrorAction Continue
    exit 2
}
if ($Strict -and $warnCount -gt 0) {
    Write-Error ("spec-catalog validate: -Strict and {0} WARN check(s) - fix the [WARN] rows above or drop -Strict." -f $warnCount) -ErrorAction Continue
    exit 1
}
exit 0
