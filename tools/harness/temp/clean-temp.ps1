#requires -Version 7.0
<#
.SYNOPSIS
    Three-stage retention cleaner for the repository temp workspace (REPO-LAYOUT 0.13 rule 11).

.DESCRIPTION
    Implements the canonical archive -> compress -> delete lifecycle over paths.tempDir using
    HARNESS-PROFILE 0.28 rules (defaults: 7d archive, 30d zip, 90d delete):
      1. Archive: moves closed-ticket directories (Verified, Archived, or absent from the ledger)
         and stale items older than ArchiveAfterDays from the temp root and investigations/,
         build/, scratch/ buckets into archive/<stamp>/. Protected harness runtime directories,
         lock/queue files derived from locks.domains, and profile temp.protected* entries stay.
      2. Compress: compresses archive/<stamp>/ directories older than CompressAfterDays into
         verified archive/<stamp>.zip files and removes the source directory after verification.
      3. Delete: removes archive/<stamp>.zip files older than DeleteAfterDays. Every mapping.txt inside goes to
         archive/release-mappings/<stamp>/ first; an archive that cannot be read stays.
    Held back at every stage: a folder with .git or a link inside, a folder a running process names, a ticket with
    a lease file, and every ticket folder while the catalog journal is missing or has an unreadable line.

.PARAMETER ArchiveAfterDays
    Age threshold in days before loose/bucket items move to archive/<stamp>/. Negative uses profile temp.archiveAfterDays (default 7).

.PARAMETER CompressAfterDays
    Age threshold in days before archive/<stamp>/ folders compress to .zip. Negative uses profile temp.compressAfterDays (default 30).

.PARAMETER DeleteAfterDays
    Age threshold in days before archive/<stamp>.zip files are deleted. Negative uses profile temp.deleteAfterDays (default 90).

.PARAMETER MinIdleHours
    Hold back a closed ticket's folder, too, while anything in it was written within this many hours (default 0, off).

.PARAMETER DryRun
    Report planned archive, compress, and delete operations without modifying disk.

.PARAMETER Json
    Emit a machine-readable JSON summary on stdout.

.PARAMETER Stamp
    Override archive/<stamp> folder name (default yyyyMMdd_HHmmss from Now).

.PARAMETER RepoRoot
    Target repository root (defaults to SZA_PROJECT_ROOT / upward .sza-profile.json discovery).

.PARAMETER Now
    Deterministic reference timestamp for age checks (defaults to Get-Date).

.PARAMETER SkipStatsFlush
    Skip flushing portfolio usage statistics before deleting or archiving old workspace files.

.EXAMPLE
    pwsh -NoProfile -File tools/harness/temp/clean-temp.ps1 -DryRun

.NOTES
    Exit codes:
      0 - completed (or temp directory does not exist)
      1 - one or more archive/compress/delete operations failed
      2 - invalid arguments or profile load failure
#>
[CmdletBinding()]
param(
    [int]$ArchiveAfterDays = -1,
    [int]$CompressAfterDays = -1,
    [int]$DeleteAfterDays = -1,
    [ValidateRange(0, 87600)][int]$MinIdleHours = 0,
    [switch]$DryRun,
    [switch]$Json,
    [string]$Stamp = '',
    [string]$RepoRoot = '',
    [Nullable[datetime]]$Now = $null,
    [switch]$SkipStatsFlush
)

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$prevProjectRoot = $env:SZA_PROJECT_ROOT
$restoreProjectRoot = $false
if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
    # native-guard: runs before the FileDO library loads
    if (-not (Test-Path -LiteralPath $RepoRoot -PathType Container)) {
        Write-Error "clean-temp: RepoRoot '$RepoRoot' does not exist." -ErrorAction Continue
        exit 2
    }
    $env:SZA_PROJECT_ROOT = (Resolve-Path -LiteralPath $RepoRoot).Path
    $restoreProjectRoot = $true
}

try {
    . (Join-Path $PSScriptRoot '..\_profile.ps1')
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
    Reset-SzaProfileCache
    $profile = Get-SzaProfile
    $tempDir = Get-SzaPath 'tempDir'
    $tempRel = ((Get-SzaPath 'tempDir' -Relative) -replace '\\', '/').TrimEnd('/')

    $tempCfg = $null
    if (Test-SzaHasProperty -Object $profile -Name 'temp') { $tempCfg = $profile.temp }
    if ($ArchiveAfterDays -lt 0) {
        $ArchiveAfterDays = if ($tempCfg -and (Test-SzaHasProperty -Object $tempCfg -Name 'archiveAfterDays')) { [int]$tempCfg.archiveAfterDays } else { 7 }
    }
    if ($CompressAfterDays -lt 0) {
        $CompressAfterDays = if ($tempCfg -and (Test-SzaHasProperty -Object $tempCfg -Name 'compressAfterDays')) { [int]$tempCfg.compressAfterDays } else { 30 }
    }
    if ($DeleteAfterDays -lt 0) {
        $DeleteAfterDays = if ($tempCfg -and (Test-SzaHasProperty -Object $tempCfg -Name 'deleteAfterDays')) { [int]$tempCfg.deleteAfterDays } else { 90 }
    }

    $nowRef = if ($null -ne $Now) { [datetime]$Now } else { Get-Date }
    if ([string]::IsNullOrWhiteSpace($Stamp)) { $Stamp = $nowRef.ToString('yyyyMMdd_HHmmss') }

    $archivedList = [System.Collections.Generic.List[object]]::new()
    $compressedList = [System.Collections.Generic.List[object]]::new()
    $deletedList = [System.Collections.Generic.List[object]]::new()
    $skippedList = [System.Collections.Generic.List[string]]::new()
    $heldList = [System.Collections.Generic.List[object]]::new()
    $errorList = [System.Collections.Generic.List[string]]::new()

    if (-not (Test-SzaFileDoPath -Path $tempDir -PathType Container)) {
        $emptyResult = [ordered]@{
            repoRoot = Get-SzaProjectRoot
            tempDir  = $tempDir
            dryRun   = [bool]$DryRun
            stamp    = $Stamp
            archived = @()
            compressed = @()
            deleted  = @()
            skipped  = @()
            held     = @()
            errors   = @()
        }
        if ($Json) { $emptyResult | ConvertTo-Json -Depth 5 }
        else { Write-Host "clean-temp: no directory at $tempDir - nothing to do." }
        exit 0
    }

    # Build protected root dirs, root files, patterns, and bucket subpaths from profile + lock domains.
    $protectedDirs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $protectedFiles = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $protectedFilePatterns = [System.Collections.Generic.List[string]]::new()
    $protectedBucketSubpaths = [System.Collections.Generic.List[string]]::new()

    $bucketNames = @('investigations', 'build', 'scratch')
    foreach ($b in @('archive', 'DEVICE.STATE') + $bucketNames) { [void]$protectedDirs.Add($b) }

    $harnessDirKeys = @('leasesDir', 'leaseHandoffDir', 'lockHandoffDir', 'agentChatDir', 'queueRunsDir', 'migrateDoneDir', 'contextSignalDir')
    $harnessFileKeys = @('queueStopFile', 'skipCache')
    $harnessNestedKeys = @('gateMetrics', 'toolFailures', 'watchdogLog')

    $tempPrefix = $tempRel + '/'
    foreach ($k in $harnessDirKeys) {
        $rel = (Get-SzaPath $k -Relative) -replace '\\', '/'
        $rel = $rel.TrimEnd('/')
        if ($rel.StartsWith($tempPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            $sub = $rel.Substring($tempPrefix.Length)
            $first = ($sub -split '/')[0]
            if ($first -and $first -notin $bucketNames -and $first -ne 'archive') { [void]$protectedDirs.Add($first) }
            elseif ($sub -match '/') { $protectedBucketSubpaths.Add($sub) }
        }
    }
    foreach ($k in $harnessFileKeys) {
        $rel = (Get-SzaPath $k -Relative) -replace '\\', '/'
        if ($rel.StartsWith($tempPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            $sub = $rel.Substring($tempPrefix.Length)
            if ($sub -notmatch '/') { [void]$protectedFiles.Add($sub) }
            else { $protectedBucketSubpaths.Add($sub) }
        }
    }
    foreach ($k in $harnessNestedKeys) {
        $rel = (Get-SzaPath $k -Relative) -replace '\\', '/'
        if ($rel.StartsWith($tempPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            $sub = $rel.Substring($tempPrefix.Length)
            $first = ($sub -split '/')[0]
            if ($first -and $first -notin $bucketNames -and $first -ne 'archive') { [void]$protectedDirs.Add($first) }
            elseif ($sub -match '/') { $protectedBucketSubpaths.Add($sub) }
        }
    }

    if ((Test-SzaHasProperty -Object $profile -Name 'locks') -and (Test-SzaHasProperty -Object $profile.locks -Name 'domains')) {
        foreach ($d in @($profile.locks.domains)) {
            if ($null -eq $d -or -not (Test-SzaHasProperty -Object $d -Name 'name')) { continue }
            $upper = ([string]$d.name).ToUpperInvariant()
            if ($upper) {
                [void]$protectedDirs.Add("$upper.QUEUE")
                [void]$protectedFiles.Add("$upper.LOCK")
                $protectedFilePatterns.Add("$upper.TURN-*.json")
            }
        }
    }

    foreach ($wf in @('.gitignore', 'spec-all-queue.lock', 'release-plan-imported.json', 'contracts-writer.lock')) {
        [void]$protectedFiles.Add($wf)
    }

    $protectedFilePatterns.Add('active-child.*')
    $protectedFilePatterns.Add('spec-next-session.*')

    if ($tempCfg) {
        if (Test-SzaHasProperty -Object $tempCfg -Name 'protectedDirs') {
            foreach ($p in @($tempCfg.protectedDirs)) {
                $s = ([string]$p).Trim()
                if ($s) { [void]$protectedDirs.Add($s) }
            }
        }
        if (Test-SzaHasProperty -Object $tempCfg -Name 'protectedFiles') {
            foreach ($p in @($tempCfg.protectedFiles)) {
                $s = ([string]$p).Trim()
                if ($s) { [void]$protectedFiles.Add($s) }
            }
        }
        if (Test-SzaHasProperty -Object $tempCfg -Name 'protectedFilePatterns') {
            foreach ($p in @($tempCfg.protectedFilePatterns)) {
                $s = ([string]$p).Trim()
                if ($s) { $protectedFilePatterns.Add($s) }
            }
        }
    }

    # Build ticket id matcher and live ticket set from the catalog journal.
    $liveIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $journalPath = Get-SzaPath 'journal'
    $journalWhole = $false # a ticket counts as absent only against a journal read whole
    if (Test-SzaFileDoPath -Path $journalPath -PathType Leaf) {
        $journalWhole = $true
        foreach ($line in @(Get-SzaFileDoTextLines -Path $journalPath)) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            try {
                $row = $line | ConvertFrom-Json
                $st = if (Test-SzaHasProperty -Object $row -Name 'status') { [string]$row.status } else { '' }
                if ($st -in @('Verified', 'Archived')) { continue }
                if ((Test-SzaHasProperty -Object $row -Name 'id') -and -not [string]::IsNullOrWhiteSpace([string]$row.id)) {
                    [void]$liveIds.Add(([string]$row.id).ToUpperInvariant())
                }
                if ((Test-SzaHasProperty -Object $row -Name 'formerIds') -and $null -ne $row.formerIds) {
                    foreach ($fid in @($row.formerIds)) {
                        if (-not [string]::IsNullOrWhiteSpace([string]$fid)) {
                            [void]$liveIds.Add(([string]$fid).ToUpperInvariant())
                        }
                    }
                }
            } catch { $journalWhole = $false }
        }
    }

    $idCores = [System.Collections.Generic.List[string]]::new()
    $primaryPat = [string]$profile.grammar.ticketIdPattern
    if (-not [string]::IsNullOrWhiteSpace($primaryPat)) {
        $c = ($primaryPat.Trim() -replace '^\^', '') -replace '\$$', ''
        if ($c) { $idCores.Add($c) }
    }
    if ((Test-SzaHasProperty -Object $profile.grammar -Name 'legacyTicketIdPatterns') -and $null -ne $profile.grammar.legacyTicketIdPatterns) {
        foreach ($lp in @($profile.grammar.legacyTicketIdPatterns)) {
            $c = (([string]$lp).Trim() -replace '^\^', '') -replace '\$$', ''
            if ($c) { $idCores.Add($c) }
        }
    }
    $ticketDirRx = if ($idCores.Count -gt 0) {
        [regex]::new(('^(?<id>(?:' + ($idCores -join '|') + '))(?:$|[_\-.])'), [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    } else { $null }

    $archiveCutoff = $nowRef.AddDays(-$ArchiveAfterDays)
    $compressCutoff = $nowRef.AddDays(-$CompressAfterDays)
    $deleteCutoff = $nowRef.AddDays(-$DeleteAfterDays)

    $archiveRoot = Join-Path $tempDir 'archive'
    $archiveDest = Join-Path $archiveRoot $Stamp

    # Flush portfolio usage statistics before any archive/compress/delete mutates disk (fail-open).
    if (-not $DryRun -and -not $SkipStatsFlush) {
        $pfRoot = ''
        if (-not [string]::IsNullOrWhiteSpace($env:SZA_PORTFOLIO_ROOT)) {
            $pfRoot = $env:SZA_PORTFOLIO_ROOT
        }
        else {
            $projRootFull = [IO.Path]::GetFullPath((Get-SzaProjectRoot))
            $sysTempFull = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
            if (-not $projRootFull.StartsWith($sysTempFull, [System.StringComparison]::OrdinalIgnoreCase)) {
                $pfRoot = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.sza\portfolio'
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($pfRoot) -and (Test-SzaFileDoPath -Path (Join-Path $pfRoot 'runs.jsonl') -PathType Leaf -DotNet)) {
            try {
                if (-not (Test-SzaFunction Invoke-PqUsageFlush)) {
                    $eventsLib = Join-Path $PSScriptRoot '..\portfolio\lib\events.ps1'
                    if (Test-SzaFileDoPath -Path $eventsLib -PathType Leaf -DotNet) { . $eventsLib }
                }
                if ((Test-SzaFunction Invoke-PqUsageFlush)) {
                    $null = Invoke-PqUsageFlush -Root $pfRoot
                }
            }
            catch { }
        }
    }

    $leasesDir = Get-SzaPath 'leasesDir'
    $script:cleanTempProcesses = $null

    # Why a candidate must stay where it is, or $null. Links are not followed. $NewestAllowed: nothing inside may be newer.
    function Get-HoldReason {
        param([string]$Path, [Nullable[datetime]]$NewestAllowed = $null)
        $root = if ([IO.Directory]::Exists($Path)) { [IO.DirectoryInfo]::new($Path) } else { [IO.FileInfo]::new($Path) } # native-guard: looped check
        if ($root.Attributes -band [IO.FileAttributes]::ReparsePoint) { return 'a link' }
        if ($null -ne $NewestAllowed -and $root.LastWriteTime -gt $NewestAllowed) { return 'written recently' }
        if ($root -is [IO.DirectoryInfo]) {
            $pending = [System.Collections.Generic.Stack[IO.DirectoryInfo]]::new()
            $pending.Push($root)
            try {
                while ($pending.Count) {
                    foreach ($child in $pending.Pop().EnumerateFileSystemInfos()) { # native-guard: one walk reads names, times and links
                        if ($child.Name -eq '.git') { return 'holds a git tree' }
                        if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) { return 'holds a link' }
                        if ($child -is [IO.DirectoryInfo]) { $pending.Push($child) }
                        elseif ($null -ne $NewestAllowed -and $child.LastWriteTime -gt $NewestAllowed) { return 'written recently' }
                    }
                }
            }
            catch { return 'cannot be read' }
        }
        if ($null -eq $script:cleanTempProcesses) {
            $script:cleanTempProcesses = try {
                @(Get-SzaFileDoProcesses -Details | ForEach-Object { "$($_.Path) $($_.CommandLine)".Replace('/', '\') })
            } catch { @() }
        }
        if (-not @($script:cleanTempProcesses).Count) { return 'running processes cannot be read' }
        $rx = [regex]::Escape($root.FullName.Replace('/', '\').TrimEnd('\')) + '(?![\w.-])'
        foreach ($line in $script:cleanTempProcesses) { if ($line -match $rx) { return 'used by a running process' } }
        return $null
    }

    # Stage 1: Archive closed tickets and stale loose/bucket items.
    $archivePlan = [System.Collections.Generic.List[object]]::new()
    foreach ($item in @(Get-SzaFileDoChildItems -Path $tempDir -IncludeHidden)) {
        $name = $item.Name
        if ($item.PSIsContainer) {
            if ($protectedDirs.Contains($name)) {
                $skippedList.Add($name)
                continue
            }
            if ($ticketDirRx) {
                $m = $ticketDirRx.Match($name)
                if ($m.Success) {
                    $tid = $m.Groups['id'].Value.ToUpperInvariant()
                    if ($liveIds.Contains($tid)) {
                        $skippedList.Add($name)
                        continue
                    }
                    $hold = if (-not $journalWhole) { 'the ticket journal cannot be read whole' }
                    elseif ([IO.File]::Exists((Join-Path $leasesDir "$tid.json"))) { 'ticket is leased' } # native-guard: looped check
                    if ($hold) {
                        $heldList.Add([ordered]@{ name = $name; reason = $hold })
                        $skippedList.Add($name)
                        continue
                    }
                    $archivePlan.Add([pscustomobject]@{
                        Source   = $item.FullName
                        Name     = $name
                        Category = 'tickets'
                        Reason   = "ticket $tid closed or absent"
                    })
                    continue
                }
            }
            if ($item.LastWriteTime -lt $archiveCutoff) {
                $archivePlan.Add([pscustomobject]@{
                    Source   = $item.FullName
                    Name     = $name
                    Category = 'loose'
                    Reason   = "stale dir (> $ArchiveAfterDays d)"
                })
            } else {
                $skippedList.Add($name)
            }
            continue
        }

        if ($protectedFiles.Contains($name)) {
            $skippedList.Add($name)
            continue
        }
        $patHit = $false
        foreach ($pat in $protectedFilePatterns) {
            if ($name -like $pat) { $patHit = $true; break }
        }
        if ($patHit) {
            $skippedList.Add($name)
            continue
        }
        if ($item.LastWriteTime -lt $archiveCutoff) {
            $archivePlan.Add([pscustomobject]@{
                Source   = $item.FullName
                Name     = $name
                Category = 'loose'
                Reason   = "stale file (> $ArchiveAfterDays d)"
            })
        } else {
            $skippedList.Add($name)
        }
    }

    foreach ($bucket in $bucketNames) {
        $bucketDir = Join-Path $tempDir $bucket
        if (-not (Test-SzaFileDoPath -Path $bucketDir -PathType Container)) { continue }
        foreach ($item in @(Get-SzaFileDoChildItems -Path $bucketDir -IncludeHidden)) {
            $subRel = "$bucket/$($item.Name)"
            $isProtectedSub = $false
            foreach ($ps in $protectedBucketSubpaths) {
                if ($ps.Equals($subRel, [System.StringComparison]::OrdinalIgnoreCase) -or
                    $ps.StartsWith($subRel + '/', [System.StringComparison]::OrdinalIgnoreCase)) {
                    $isProtectedSub = $true
                    break
                }
            }
            if ($isProtectedSub) {
                $skippedList.Add($subRel)
                continue
            }
            if ($item.LastWriteTime -lt $archiveCutoff) {
                $archivePlan.Add([pscustomobject]@{
                    Source   = $item.FullName
                    Name     = $subRel
                    Category = $bucket
                    Reason   = "stale $bucket item (> $ArchiveAfterDays d)"
                })
            } else {
                $skippedList.Add($subRel)
            }
        }
    }

    $idleCutoff = $nowRef.AddHours(-$MinIdleHours)
    foreach ($entry in $archivePlan) {
        $newest = if ($entry.Category -ne 'tickets') { $archiveCutoff } elseif ($MinIdleHours -gt 0) { $idleCutoff } else { $null }
        $hold = Get-HoldReason -Path $entry.Source -NewestAllowed $newest
        if ($hold) {
            $heldList.Add([ordered]@{ name = $entry.Name; reason = $hold })
            $skippedList.Add($entry.Name)
            continue
        }
        $targetDir = Join-Path $archiveDest $entry.Category
        $targetPath = Join-Path $targetDir (Split-Path -Leaf $entry.Source)
        if ($DryRun) {
            $archivedList.Add([ordered]@{ name = $entry.Name; category = $entry.Category; target = $targetPath; reason = $entry.Reason })
            continue
        }
        try {
            if (-not (Test-SzaFileDoPath -Path $targetDir)) {
                New-SzaFileDoDirectory -Path $targetDir -Permanent
            }
            Move-SzaFileDoItem -Source $entry.Source -Destination $targetPath -Replace -Permanent
            $archivedList.Add([ordered]@{ name = $entry.Name; category = $entry.Category; target = $targetPath; reason = $entry.Reason })
        } catch {
            $errorList.Add("archive $($entry.Name): $($_.Exception.Message)")
        }
    }

    function Get-StampDate {
        param([string]$Name, [datetime]$Fallback)
        $parsed = [datetime]::MinValue
        foreach ($fmt in @('yyyyMMdd_HHmmss', 'yyyy-MM-dd', 'yyyyMMdd')) {
            if ([datetime]::TryParseExact($Name, $fmt, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$parsed)) {
                return $parsed
            }
        }
        return $Fallback
    }

    # An R8 mapping.txt may exist nowhere else, so it leaves the archive before the archive goes. Throws when it cannot.
    function Save-ReleaseMapping {
        param([string]$ZipPath, [string]$Folder)
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $reader = [IO.Compression.ZipFile]::OpenRead($ZipPath)
        try {
            $base = [IO.Path]::GetFullPath($Folder) + [IO.Path]::DirectorySeparatorChar
            foreach ($e in $reader.Entries) {
                if (($e.FullName -split '[\\/]')[-1] -ne 'mapping.txt') { continue }
                $target = [IO.Path]::GetFullPath((Join-Path $Folder $e.FullName))
                if (-not $target.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) { throw "entry '$($e.FullName)' points outside the archive" }
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
                [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $target, $true) # native-guard: one entry, exact bytes
                if ([IO.FileInfo]::new($target).Length -ne $e.Length) { throw "'$($e.FullName)' was not extracted whole" }
            }
        }
        finally { $reader.Dispose() }
    }

    # Stage 2 & Stage 3: Compress archive folders > CompressAfterDays; delete archive zips > DeleteAfterDays.
    if (Test-SzaFileDoPath -Path $archiveRoot -PathType Container) {
        foreach ($dir in @(Get-SzaFileDoChildItems -Path $archiveRoot -IncludeHidden | Where-Object { $_.PSIsContainer })) {
            if ($dir.Name -in @($Stamp, 'release-mappings')) { continue }
            $stampDate = Get-StampDate -Name $dir.Name -Fallback $dir.LastWriteTime
            if ($stampDate -ge $compressCutoff) { continue }
            $hold = Get-HoldReason -Path $dir.FullName
            if ($hold) { $heldList.Add([ordered]@{ name = "archive/$($dir.Name)"; reason = $hold }); continue }

            $zipPath = Join-Path $archiveRoot ($dir.Name + '.zip')
            if ($DryRun) {
                $compressedList.Add([ordered]@{ folder = $dir.Name; zip = "$($dir.Name).zip"; stampDate = $stampDate.ToString('s') })
                continue
            }
            try {
                New-SzaFileDoZip -Source $dir.FullName -Destination $zipPath
                # The folder goes only once the archive can be read back whole; an unreadable one throws here.
                $packed = @(Get-SzaFileDoZipEntry -Path $zipPath | Where-Object { $_.Name -notmatch '[\\/]$' }).Count
                $files = @([IO.Directory]::EnumerateFiles($dir.FullName, '*', [IO.SearchOption]::AllDirectories)).Count # native-guard: count only
                if ($packed -lt $files) { throw "the archive holds $packed of $files files; the folder stays" }
                Set-SzaFileDoFileTime -Path $zipPath -LastWriteTimeUtc ([DateTime]::SpecifyKind($stampDate, [DateTimeKind]::Local).ToUniversalTime()) -Permanent -NoUndo
                Remove-SzaFileDoItem -Path $dir.FullName -Permanent
                $compressedList.Add([ordered]@{ folder = $dir.Name; zip = "$($dir.Name).zip"; stampDate = $stampDate.ToString('s') })
            } catch {
                $errorList.Add("compress $($dir.Name): $($_.Exception.Message)")
            }
        }

        foreach ($zip in @(Get-SzaFileDoChildFiles -Path $archiveRoot -Filter '*.zip' -IncludeHidden)) {
            $baseName = [IO.Path]::GetFileNameWithoutExtension($zip.Name)
            $stampDate = Get-StampDate -Name $baseName -Fallback $zip.LastWriteTime
            if ($stampDate -ge $deleteCutoff) { continue }

            if ($DryRun) {
                $deletedList.Add([ordered]@{ zip = $zip.Name; stampDate = $stampDate.ToString('s') })
                continue
            }
            try {
                Save-ReleaseMapping -ZipPath $zip.FullName -Folder (Join-Path $archiveRoot "release-mappings/$baseName")
                Remove-SzaFileDoItem -Path $zip.FullName -Permanent
                $deletedList.Add([ordered]@{ zip = $zip.Name; stampDate = $stampDate.ToString('s') })
            } catch {
                $errorList.Add("delete $($zip.Name): $($_.Exception.Message)")
            }
        }
    }

    $summary = [ordered]@{
        repoRoot   = Get-SzaProjectRoot
        tempDir    = $tempDir
        dryRun     = [bool]$DryRun
        stamp      = $Stamp
        thresholds = [ordered]@{ archiveAfterDays = $ArchiveAfterDays; compressAfterDays = $CompressAfterDays; deleteAfterDays = $DeleteAfterDays }
        archived   = @($archivedList)
        compressed = @($compressedList)
        deleted    = @($deletedList)
        skipped    = @($skippedList)
        held       = @($heldList)
        errors     = @($errorList)
    }

    if ($Json) {
        $summary | ConvertTo-Json -Depth 6
    } else {
        $modeTag = if ($DryRun) { ' [DryRun]' } else { '' }
        Write-Host ("clean-temp{0}: archived={1} compressed={2} deleted={3} skipped={4} held={5} errors={6}" -f $modeTag, $archivedList.Count, $compressedList.Count, $deletedList.Count, $skippedList.Count, $heldList.Count, $errorList.Count)
        foreach ($h in $heldList) { Write-Host "  HELD $($h.name) - $($h.reason)" }
    }

    if ($errorList.Count -gt 0) { exit 1 }
    exit 0
}
finally {
    if ($restoreProjectRoot) {
        $env:SZA_PROJECT_ROOT = $prevProjectRoot
        Reset-SzaProfileCache
    }
}
