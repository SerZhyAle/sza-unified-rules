#requires -Version 7.0
<#
.SYNOPSIS
    Move existing finished and owner-test tickets to their configured archive without changing status.
.DESCRIPTION
    A dry run by default. -Apply uses the same move and citation repair as the status writers, holds the
    catalog lock, and writes the changed paths through the catalog writers. Archived rows stay in their
    archive journal; ready rows stay active. A ticket with a lease, a missing file or a destination
    collision is reported and left alone. The operation can be repeated after the obstruction is fixed.

    Exit 0 when every considered file is at home, 1 if any file could not be moved, 2 on a store error.
#>
[CmdletBinding()]
param([switch] $Apply, [switch] $Help)

. (Join-Path $PSScriptRoot '..\_profile.ps1')
if ($Help) { Show-SzaHelp $PSCommandPath; exit $LASTEXITCODE }
. (Join-Path $PSScriptRoot '_lib.ps1')

$problems = 0
$moved = 0
$relinked = 0
$foldersMoved = 0
$already = 0
$missing = 0
$leased = 0
$pending = 0
$mode = if ($Apply) { 'APPLY' } else { 'DRY-RUN' }

try {
    if (Get-SzaEnv 'SPEC_CATALOG_DIR') { throw 'An alternate catalog cannot move the real specification files.' }
    $specs = [IO.Path]::GetFullPath((Get-SzaPath 'specsDir')).TrimEnd('\', '/')
    $archive = [IO.Path]::GetFullPath((Get-SzaPath 'specArchiveDir')).TrimEnd('\', '/')
    $specsRel = ([string](Get-SzaPath 'specsDir' -Relative) -replace '\\', '/').TrimEnd('/')
    $archiveRel = ([string](Get-SzaPath 'specArchiveDir' -Relative) -replace '\\', '/').TrimEnd('/')
    $leaseDir = Get-SzaPath 'leasesDir'
    if ($specs -ieq $archive) { throw 'The specification and archive directories are the same.' }

    Enter-CatalogLock
    $activeRows = Read-Catalog
    $archiveRows = Read-JsonlFile -Path (Get-ArchivePath)
    foreach ($store in @(
        [pscustomobject]@{ Name = 'active'; Rows = $activeRows },
        [pscustomobject]@{ Name = 'archive'; Rows = $archiveRows }
    )) {
        $plans = [Collections.Generic.List[object]]::new()
        $leafCheckSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $anyCheckSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $rowItems = [Collections.Generic.List[object]]::new()
        foreach ($row in $store.Rows) {
            $statusStr = [string]$row.status
            $isArchiveHome = Test-ArchiveHomeStatus -Status $statusStr
            $path = [IO.Path]::GetFullPath((Resolve-SpecPath -PathRef ([string]$row.file)))
            $parent = [IO.Path]::GetDirectoryName($path).TrimEnd('\', '/')
            $name = [IO.Path]::GetFileName($path)
            $leasePath = Join-Path $leaseDir "$($row.id).json"
            [void]$leafCheckSet.Add($path)
            [void]$leafCheckSet.Add($leasePath)
            $otherRel = $null
            $otherDir = $null
            $otherPath = $null
            $strayFolders = @()
            $inArchivePath = $null
            if (-not $isArchiveHome) {
                $otherRel = if ($parent -ieq $archive) { $specsRel } elseif ($parent -ieq $specs) { $archiveRel } else { $null }
                $otherDir = if ($parent -ieq $archive) { $specs } elseif ($parent -ieq $specs) { $archive } else { $null }
                if ($otherDir) {
                    $otherPath = Join-Path $otherDir $name
                    [void]$leafCheckSet.Add($otherPath)
                }
            } else {
                $strayFolders = @(Find-SpecFolders -Record $row -Directory $specs -ExcludeDir $archive -FileAbs (Join-Path $specs $name))
                foreach ($sf in $strayFolders) {
                    [void]$anyCheckSet.Add((Join-Path $archive ([IO.Path]::GetFileName($sf))))
                }
                $inArchivePath = Join-Path $archive $name
                [void]$leafCheckSet.Add($inArchivePath)
                [void]$anyCheckSet.Add($inArchivePath)
            }
            $rowItems.Add([pscustomobject]@{
                Row = $row; StatusStr = $statusStr; IsArchiveHome = $isArchiveHome; Path = $path
                Parent = $parent; Name = $name; LeasePath = $leasePath; OtherRel = $otherRel
                OtherDir = $otherDir; OtherPath = $otherPath; StrayFolders = $strayFolders
                InArchivePath = $inArchivePath
            })
        }
        $leafExistsMap = [Collections.Generic.Dictionary[string, bool]]::new([StringComparer]::OrdinalIgnoreCase)
        if ($leafCheckSet.Count -gt 0) {
            $leafArr = [string[]]@($leafCheckSet)
            $leafFlags = @(Test-SzaFileDoPaths -Path $leafArr -PathType Leaf)
            for ($li = 0; $li -lt $leafArr.Count; $li++) { $leafExistsMap[$leafArr[$li]] = [bool]$leafFlags[$li] }
        }
        $anyExistsMap = [Collections.Generic.Dictionary[string, bool]]::new([StringComparer]::OrdinalIgnoreCase)
        if ($anyCheckSet.Count -gt 0) {
            $anyArr = [string[]]@($anyCheckSet)
            $anyFlags = @(Test-SzaFileDoPaths -Path $anyArr)
            for ($ai = 0; $ai -lt $anyArr.Count; $ai++) { $anyExistsMap[$anyArr[$ai]] = [bool]$anyFlags[$ai] }
        }
        foreach ($item in $rowItems) {
            $row = $item.Row
            $statusStr = $item.StatusStr
            $isArchiveHome = $item.IsArchiveHome
            $path = $item.Path
            $parent = $item.Parent
            $name = $item.Name
            $fileExists = $leafExistsMap[$path]
            $isLeased = $leafExistsMap[$item.LeasePath]

            if (-not $isArchiveHome) {
                if ($fileExists) { continue }
                $otherRel = $item.OtherRel
                $otherDir = $item.OtherDir
                if ($otherDir -and $leafExistsMap[$item.OtherPath] -and ("$otherRel/$name" -match $script:FilePattern)) {
                    if ($isLeased) {
                        Write-Host "SKIP $($row.id): ticket has a lease"
                        $leased++
                        continue
                    }
                    Write-Host "RELINK $($row.id) [$statusStr]: $($row.file) -> $otherRel/$name"
                    $plans.Add([pscustomobject]@{
                        Kind = 'relink'; Row = $row; OldFile = [string]$row.file; NewFile = "$otherRel/$name"
                        IsArchiveHome = $false; FileMissing = $false; Folders = @()
                    })
                } else {
                    Write-Host "MISSING $($row.id): $($row.file)"
                    $missing++
                }
                continue
            }

            $strayFolders = $item.StrayFolders
            $folderCollision = $null
            foreach ($sf in $strayFolders) {
                $fLeaf = [IO.Path]::GetFileName($sf)
                if ($anyExistsMap[(Join-Path $archive $fLeaf)]) { $folderCollision = $fLeaf; break }
            }
            $inArchivePath = $item.InArchivePath

            if (-not $fileExists -and $leafExistsMap[$inArchivePath]) {
                if ("$archiveRel/$name" -notmatch $script:FilePattern) {
                    Write-Host "SKIP $($row.id): the configured file pattern rejects $archiveRel/$name"
                    $problems++
                    continue
                }
                if ($isLeased) {
                    Write-Host "SKIP $($row.id): ticket has a lease"
                    $leased++
                    continue
                }
                if ($folderCollision) {
                    Write-Host "SKIP $($row.id): destination folder $archiveRel/$folderCollision/ already exists"
                    $problems++
                    continue
                }
                $fNote = if ($strayFolders.Count -gt 0) { " (+ folders: $((@($strayFolders | ForEach-Object { (Split-Path -Leaf $_) + '/' }) -join ', ')))" } else { '' }
                Write-Host "RELINK $($row.id) [$statusStr]: $($row.file) -> $archiveRel/$name$fNote"
                $plans.Add([pscustomobject]@{
                    Kind = 'relink'; Row = $row; OldFile = [string]$row.file; NewFile = "$archiveRel/$name"
                    IsArchiveHome = $true; FileMissing = $false; Folders = $strayFolders
                })
                continue
            }

            if (-not $fileExists) {
                Write-Host "MISSING $($row.id): $($row.file)"
                $missing++
                if ($strayFolders.Count -gt 0) {
                    if ($isLeased) {
                        Write-Host "SKIP $($row.id): stray folder(s) left, ticket has a lease"
                        $leased++
                    } elseif ($folderCollision) {
                        Write-Host "SKIP $($row.id): destination folder $archiveRel/$folderCollision/ already exists"
                        $problems++
                    } else {
                        $fNames = (@($strayFolders | ForEach-Object { (Split-Path -Leaf $_) + '/' }) -join ', ')
                        Write-Host "FOLDER $($row.id) [$statusStr]: stray folder(s) in $specsRel -> $archiveRel/: $fNames"
                        $plans.Add([pscustomobject]@{
                            Kind = 'folders'; Row = $row; OldFile = [string]$row.file; NewFile = [string]$row.file
                            IsArchiveHome = $true; FileMissing = $true; Folders = $strayFolders
                        })
                    }
                }
                continue
            }

            if ($parent -ieq $archive) {
                if ($strayFolders.Count -eq 0) { $already++; continue }
                if ($isLeased) {
                    Write-Host "SKIP $($row.id): stray folder(s) left, ticket has a lease"
                    $leased++
                    continue
                }
                if ($folderCollision) {
                    Write-Host "SKIP $($row.id): destination folder $archiveRel/$folderCollision/ already exists"
                    $problems++
                    continue
                }
                $fNames = (@($strayFolders | ForEach-Object { (Split-Path -Leaf $_) + '/' }) -join ', ')
                Write-Host "FOLDER $($row.id) [$statusStr]: stray folder(s) in $specsRel -> $archiveRel/: $fNames"
                $plans.Add([pscustomobject]@{
                    Kind = 'folders'; Row = $row; OldFile = [string]$row.file; NewFile = [string]$row.file
                    IsArchiveHome = $true; FileMissing = $false; Folders = $strayFolders
                })
                continue
            }

            if ($parent -ine $specs) {
                Write-Host "SKIP $($row.id): $($row.file) is outside the configured specification directory"
                $problems++
                continue
            }
            if ($isLeased) {
                Write-Host "SKIP $($row.id): ticket has a lease"
                $leased++
                continue
            }
            if (("$archiveRel/$name" -notmatch $script:FilePattern) -or
                $anyExistsMap[$inArchivePath] -or
                $null -ne $folderCollision) {
                Write-Host "SKIP $($row.id): destination conflicts or the configured file pattern rejects it"
                $problems++
                continue
            }
            $fNote = if ($strayFolders.Count -gt 0) { " (+ folders: $((@($strayFolders | ForEach-Object { (Split-Path -Leaf $_) + '/' }) -join ', ')))" } else { '' }
            Write-Host "MOVE $($row.id) [$statusStr]: $($row.file) -> $archiveRel/$name$fNote"
            $plans.Add([pscustomobject]@{
                Kind = 'move'; Row = $row; OldFile = [string]$row.file; NewFile = "$archiveRel/$name"
                IsArchiveHome = $true; FileMissing = $false; Folders = $strayFolders
            })
        }
        if ($plans.Count -eq 0) { continue }
        # The writer validates every row. Check before any file moves, including the old archived rows.
        if (@($plans | Where-Object { $_.Kind -in @('move', 'relink') }).Count -gt 0) {
            foreach ($row in $store.Rows) { Assert-Record -Record $row }
        }
        $pending += $plans.Count
        if (-not $Apply) { continue }

        $doneJournal = [Collections.Generic.List[object]]::new()
        foreach ($plan in $plans) {
            if ($plan.Kind -eq 'folders') {
                if (-not $plan.FileMissing) {
                    $result = Move-SpecToStatusHome -Record $plan.Row -OldStatus 'In Progress' -NewStatus ([string]$plan.Row.status)
                    if ($result.foldersMoved -le 0) {
                        Write-Host "SKIP $($plan.Row.id): $($result.note)"
                        $problems++
                        continue
                    }
                    $foldersMoved += [int]$result.foldersMoved
                    if ($result.note -match 'not rewritten') { Write-Host "WARN $($plan.Row.id): $($result.note)"; $problems++ }
                } else {
                    foreach ($sf in @($plan.Folders)) {
                        $fLeaf = [IO.Path]::GetFileName($sf)
                        $df = Join-Path $archive $fLeaf
                        if (Test-SzaFileDoPath -Path $df) {
                            Write-Host "SKIP $($plan.Row.id): $archiveRel/$fLeaf/ already exists"
                            $problems++
                            continue
                        }
                        Move-PathWithRetry -Source $sf -Destination $df -Directory
                        $foldersMoved++
                    }
                }
                continue
            }

            if ($plan.Kind -eq 'relink' -and -not $plan.IsArchiveHome) {
                $plan.Row.file = $plan.NewFile
                $doneJournal.Add($plan)
                continue
            }

            $result = Move-SpecToStatusHome -Record $plan.Row -OldStatus 'In Progress' -NewStatus ([string]$plan.Row.status)
            if (-not $result.moved) {
                Write-Host "SKIP $($plan.Row.id): $($result.note)"
                $problems++
                continue
            }
            $plan.Row.file = $result.file
            $doneJournal.Add($plan)
            $foldersMoved += [int]$result.foldersMoved
            if ($result.note -match 'not rewritten') { Write-Host "WARN $($plan.Row.id): $($result.note)"; $problems++ }
        }
        if ($doneJournal.Count -eq 0) { continue }
        try {
            if ($store.Name -eq 'active') { Write-Catalog -Records ([object[]]$store.Rows) }
            else { Write-ArchiveCatalog -Records ([object[]]$store.Rows) }
            foreach ($plan in $doneJournal) {
                if ($plan.Kind -eq 'relink') { $relinked++ } else { $moved++ }
            }
        }
        catch {
            # Do not leave a journal pointing to a file we just moved if its write failed.
            foreach ($plan in $doneJournal) {
                if ($plan.Kind -eq 'move') {
                    $rollback = Move-SpecToStatusHome -Record $plan.Row -OldStatus 'Implemented' -NewStatus 'In Progress'
                    if (-not $rollback.moved) { Write-Host "ROLLBACK FAILED $($plan.Row.id): $($rollback.note)" }
                    else { $plan.Row.file = $plan.OldFile }
                } else {
                    foreach ($sf in @($plan.Folders)) {
                        $fLeaf = [IO.Path]::GetFileName($sf)
                        $df = Join-Path $archive $fLeaf
                        if ((Test-SzaFileDoPath -Path $df -PathType Container) -and -not (Test-SzaFileDoPath -Path $sf)) {
                            try { Move-PathWithRetry -Source $df -Destination $sf -Directory } catch { Write-Host "ROLLBACK FAILED $($plan.Row.id): $($_.Exception.Message)" }
                        }
                    }
                    $plan.Row.file = $plan.OldFile
                }
            }
            throw
        }
    }
}
catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    exit 2
}
finally { Exit-CatalogLock }

Write-Host "reconcile-spec-homes [$mode]: candidates=$pending moved=$moved relinked=$relinked folders=$foldersMoved already=$already missing=$missing leased=$leased other-problems=$problems"
if ($missing -gt 0 -or $leased -gt 0 -or $problems -gt 0) { exit 1 }
exit 0
