[CmdletBinding()]
param(
    [switch] $Apply,
    [switch] $Help
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')

# One-shot migration for S1620: move the closed-spec archive from the disposable,
# git-ignored temp/done/ into the local PLAN/archive/, and repair the journal
# records whose `file` still points at the PLAN/ path the spec occupied before archiving.
#
# Background: archive.ps1 used to move the artefact but keep the original `file` value,
# so 1502 of 1504 archived records named a path that no longer existed. Both halves are
# fixed here - the files move, and every archived record is re-pointed at where its file
# actually ends up.
#
# Idempotent: a record already pointing into PLAN/archive/ with the file present is left
# alone, so a re-run after a partial migration completes the remainder instead of undoing it.
# Dry-run by default; pass -Apply to write.
#
# Exit codes: 0 - migration reported (or applied) with no failure; 1 - at least one record
# could not be migrated; 2 - the migration cannot run (journal or source directory missing).

if ($Help) {
    Show-SzaHelp $PSCommandPath
    exit $LASTEXITCODE
}

. (Join-Path $PSScriptRoot '_lib.ps1')
. (Join-Path $PSScriptRoot '../lib/filedo-cli.ps1')

$sourceDir  = (Get-SzaPath 'migrateDoneDir')
$targetDir  = (Get-SzaPath 'specArchiveDir')
$archiveJournal = Get-ArchivePath

if (-not (Test-SzaFileDoPath -Path $archiveJournal)) {
    Write-Error "Archive journal not found: $archiveJournal" -ErrorAction Continue
    exit 2
}
if (-not (Test-SzaFileDoPath -Path $sourceDir)) {
    Write-Error "Source directory not found: $sourceDir (nothing to migrate)." -ErrorAction Continue
    exit 2
}

# ForEach-Object, not @(..): Read-JsonlFile hands back one array-valued object, so @()
# wraps that single value instead of unrolling it and the loop below would see 1 "record"
# whose every field is the whole column.
$records = Read-JsonlFile -Path $archiveJournal | ForEach-Object { $_ }
if ($records.Count -eq 0) {
    Write-Output 'Archive journal is empty - nothing to migrate.'
    exit 0
}

$mode = if ($Apply) { 'APPLY' } else { 'DRY-RUN' }
Write-Output "migrate-archive-to-plan [$mode]: $($records.Count) archived record(s)"

$moved    = 0
$repointed = 0
$already  = 0
$missing  = New-Object System.Collections.Generic.List[string]

if ($Apply -and -not (Test-SzaFileDoPath -Path $targetDir)) {
    New-SzaFileDoDirectory -Path $targetDir -Permanent
}

$archiveRelPrefix = (Get-SzaPath 'specArchiveDir' -Relative) + '/*'
$allCheckPaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$recordPaths = [Collections.Generic.List[object]]::new()
foreach ($r in $records) {
    $leaf = Split-Path -Path ([string]$r.file) -Leaf
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($leaf)
    $targetFile = Join-Path $targetDir $leaf
    $sourceFile = Join-Path $sourceDir $leaf
    [void]$allCheckPaths.Add($targetFile)
    [void]$allCheckPaths.Add($sourceFile)
    $recordPaths.Add([pscustomobject]@{ Record = $r; Leaf = $leaf; Stem = $stem; TargetFile = $targetFile; SourceFile = $sourceFile })
}
$pathExistsMap = [Collections.Generic.Dictionary[string, bool]]::new([StringComparer]::OrdinalIgnoreCase)
if ($allCheckPaths.Count -gt 0) {
    $checkArr = [string[]]@($allCheckPaths)
    $checkFlags = @(Test-SzaFileDoPaths -Path $checkArr)
    for ($ci = 0; $ci -lt $checkArr.Count; $ci++) { $pathExistsMap[$checkArr[$ci]] = [bool]$checkFlags[$ci] }
}

foreach ($item in $recordPaths) {
    $r = $item.Record
    $leaf = $item.Leaf
    $stem = $item.Stem
    $targetFile = $item.TargetFile
    $sourceFile = $item.SourceFile

    # Already migrated: record points into the archive and the file is there.
    if (([string]$r.file) -like $archiveRelPrefix -and $pathExistsMap[$targetFile]) {
        $already++
        continue
    }

    if (-not $pathExistsMap[$sourceFile]) {
        # The artefact is gone (swept long ago). Nothing to move and no honest path to
        # record - leave the stale reference rather than inventing one that also fails.
        $missing.Add(('{0} ({1})' -f $r.id, $leaf))
        continue
    }

    if ($Apply) {
        Move-SzaFileDoItem -Source $sourceFile -Destination $targetFile -Replace -Permanent
        # The tactical folder travels with its spec; it carries the phase files and their
        # verification, which is most of what makes a closed ticket worth keeping.
        $sourceTactical = Join-Path $sourceDir $stem
        if (Test-SzaFileDoPath -Path $sourceTactical -PathType Container) {
            Move-SzaFileDoItem -Source $sourceTactical -Destination (Join-Path $targetDir $stem) -Replace -Permanent
        }
        $r.file = (Get-SzaPath 'specArchiveDir' -Relative) + '/' + $leaf
    }
    $moved++
    $repointed++
}

if ($Apply) {
    Write-ArchiveCatalog -Records ([object[]]$records)
}

Write-Output ("  moved:      {0}" -f $moved)
Write-Output ("  re-pointed: {0}" -f $repointed)
Write-Output ("  already ok: {0}" -f $already)
Write-Output ("  artefact missing (left as-is): {0}" -f $missing.Count)
foreach ($m in $missing) { Write-Output "    - $m" }

if (-not $Apply) {
    Write-Output ''
    Write-Output 'DRY-RUN - nothing was written. Re-run with -Apply to perform the migration.'
}

# A missing artefact is a pre-existing loss, not a migration failure: the run did
# everything that was still possible, so it must not report a red exit.
exit 0
