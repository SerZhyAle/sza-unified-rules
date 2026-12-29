#requires -Version 7.0
<#
.SYNOPSIS
    Fast fixture tests for tools/harness/temp/clean-temp.ps1 (REPO-LAYOUT 0.13 rule 11, HARNESS-PROFILE 0.28).

.DESCRIPTION
    Builds throwaway project directories in the system temp folder and exercises clean-temp.ps1
    with a deterministic -Now clock. Covers:
      1. Missing temp/ exits 0 cleanly with empty report.
      2. -DryRun reports planned archives/compressions/deletions without mutating disk.
      3. Live tickets (In Progress, Approved, formerIds) stay; Verified, Archived, and unknown
         ticket directories move to archive/<stamp>/tickets/.
      4. Harness runtime dirs/files, lock-domain files/queues, watchdog subpaths, and profile
         temp.protected* entries stay; stale loose items and investigations/build/scratch entries
         (>7d) archive while bucket roots and fresh (<7d) entries stay.
      5. Stage 2 (>30d archive dir -> verified .zip + folder removed; <=30d untouched) and
         Stage 3 (>90d .zip deleted; <=90d .zip kept).
      6. Profile custom thresholds (temp.archiveAfterDays/compressAfterDays/deleteAfterDays) and
         -Json output structure.

    Exit codes: 0 all cases passed; 1 assertion failed.
#>
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$cleaner = Join-Path $repoRoot 'tools/harness/temp/clean-temp.ps1'
$utf8 = [System.Text.UTF8Encoding]::new($false)

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-temp-clean-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $scratch -Force
$script:passed = 0
$script:failed = 0

function Write-Utf8([string]$Path, [string]$Text, [Nullable[datetime]]$MTime = $null) {
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
    [IO.File]::WriteAllText($Path, $Text, $utf8)
    if ($null -ne $MTime) { [IO.File]::SetLastWriteTime($Path, [datetime]$MTime) }
}

function New-Zip([string]$Path, [hashtable]$Entries) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force
    $zip = [IO.Compression.ZipFile]::Open($Path, 'Create')
    try {
        foreach ($name in $Entries.Keys) {
            $writer = [IO.StreamWriter]::new($zip.CreateEntry($name).Open())
            try { $writer.Write($Entries[$name]) } finally { $writer.Dispose() }
        }
    } finally { $zip.Dispose() }
}

function Set-DirMTime([string]$Path, [datetime]$MTime) {
    [IO.Directory]::SetLastWriteTime($Path, $MTime)
}

function Assert([bool]$Cond, [string]$Msg) {
    if (-not $Cond) { throw $Msg }
}

function Test-Case([string]$Name, [scriptblock]$Body) {
    try {
        & $Body
        $script:passed++
        Write-Host "PASS  $Name"
    } catch {
        $script:failed++
        Write-Host "FAIL  $Name - $_" -ForegroundColor Red
    }
}

$now = [datetime]::new(2026, 12, 14, 12, 0, 0)
$old8d = $now.AddDays(-8)
$fresh2d = $now.AddDays(-2)

try {
    Test-Case '1. missing temp/ exits 0 cleanly' {
        $r = Join-Path $scratch 'c1'
        Write-Utf8 (Join-Path $r '.sza-profile.json') '{"version":"1"}'
        $raw = (& $cleaner -RepoRoot $r -Now $now -Json | Out-String)
        Assert ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        $res = $raw | ConvertFrom-Json
        Assert ($res.archived.Count -eq 0 -and $res.compressed.Count -eq 0 -and $res.deleted.Count -eq 0) "expected empty counts"
    }

    Test-Case '2. -DryRun reports planned moves without touching disk' {
        $r = Join-Path $scratch 'c2'
        Write-Utf8 (Join-Path $r '.sza-profile.json') '{"version":"1"}'
        Write-Utf8 (Join-Path $r 'temp/stale.log') 'old' $old8d
        $raw = (& $cleaner -RepoRoot $r -Now $now -Stamp '20261214_120000' -DryRun -Json | Out-String)
        Assert ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        $res = $raw | ConvertFrom-Json
        Assert ($res.dryRun -eq $true -and $res.archived.Count -eq 1) "expected 1 planned archive in dry run"
        Assert (Test-Path -LiteralPath (Join-Path $r 'temp/stale.log')) "DryRun must not move file"
        Assert (-not (Test-Path -LiteralPath (Join-Path $r 'temp/archive'))) "DryRun must not create archive/"
    }

    Test-Case '3. live tickets and formerIds stay while Verified, Archived and unknown tickets archive' {
        $r = Join-Path $scratch 'c3'
        Write-Utf8 (Join-Path $r '.sza-profile.json') '{"version":"1","grammar":{"ticketIdPattern":"^DEMO-\\d{4}$","legacyTicketIdPatterns":["^S\\d{4}$"]}}'
        $journal = @(
            '{"id":"DEMO-0001","status":"In Progress","formerIds":["S0010"]}',
            '{"id":"DEMO-0002","status":"Approved"}',
            '{"id":"DEMO-0003","status":"Verified"}',
            '{"id":"DEMO-0004","status":"Archived"}'
        ) -join "`n"
        Write-Utf8 (Join-Path $r 'PLAN/spec-catalog.jsonl') $journal
        foreach ($d in @('DEMO-0001', 'S0010', 'DEMO-0002_work', 'DEMO-0003', 'DEMO-0004', 'DEMO-9999')) {
            Write-Utf8 (Join-Path $r "temp/$d/notes.txt") 'x' $old8d
        }

        $raw = (& $cleaner -RepoRoot $r -Now $now -Stamp '20261214_120000' -Json | Out-String)
        Assert ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        $res = $raw | ConvertFrom-Json
        Assert ($res.archived.Count -eq 3) "expected 3 archived ticket dirs, got $($res.archived.Count)"
        Assert (Test-Path -LiteralPath (Join-Path $r 'temp/DEMO-0001')) "In Progress ticket must stay"
        Assert (Test-Path -LiteralPath (Join-Path $r 'temp/S0010')) "formerIds live ticket must stay"
        Assert (Test-Path -LiteralPath (Join-Path $r 'temp/DEMO-0002_work')) "Approved ticket must stay"
        foreach ($closed in @('DEMO-0003', 'DEMO-0004', 'DEMO-9999')) {
            Assert (-not (Test-Path -LiteralPath (Join-Path $r "temp/$closed"))) "$closed should have moved"
            Assert (Test-Path -LiteralPath (Join-Path $r "temp/archive/20261214_120000/tickets/$closed/notes.txt")) "$closed missing from archive"
        }
    }

    Test-Case '4. protected harness/profile items stay; stale loose and bucket children archive' {
        $r = Join-Path $scratch 'c4'
        $prof = '{"version":"1","temp":{"protectedDirs":["keep-dir"],"protectedFiles":["keep.txt"],"protectedFilePatterns":["keep_*.log"]}}'
        Write-Utf8 (Join-Path $r '.sza-profile.json') $prof
        Write-Utf8 (Join-Path $r 'temp/SPEC-TICKET.LEASES/a.lock') 'lock' $old8d
        Write-Utf8 (Join-Path $r 'temp/CODE.MAIN.QUEUE/q.txt') 'q' $old8d
        Write-Utf8 (Join-Path $r 'temp/CODE.MAIN.LOCK') 'lock' $old8d
        Write-Utf8 (Join-Path $r 'temp/CODE.MAIN.TURN-1.json') '{}' $old8d
        Write-Utf8 (Join-Path $r 'temp/keep-dir/f.txt') 'keep' $old8d
        Write-Utf8 (Join-Path $r 'temp/keep.txt') 'keep' $old8d
        Write-Utf8 (Join-Path $r 'temp/keep_123.log') 'keep' $old8d
        Write-Utf8 (Join-Path $r 'temp/scratch/watchdog/watchdog.log') 'wd' $old8d
        Write-Utf8 (Join-Path $r 'temp/scratch/old-scratch.txt') 'old' $old8d
        Write-Utf8 (Join-Path $r 'temp/scratch/fresh-scratch.txt') 'fresh' $fresh2d
        Write-Utf8 (Join-Path $r 'temp/investigations/26-12-01_bug/trace.log') 'trace' $old8d
        Set-DirMTime (Join-Path $r 'temp/investigations/26-12-01_bug') $old8d
        Write-Utf8 (Join-Path $r 'temp/build/old-build.log') 'bld' $old8d
        Write-Utf8 (Join-Path $r 'temp/loose-old.txt') 'loose' $old8d
        Write-Utf8 (Join-Path $r 'temp/loose-fresh.txt') 'fresh' $fresh2d

        $raw = (& $cleaner -RepoRoot $r -Now $now -Stamp '20261214_120000' -Json | Out-String)
        Assert ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        $res = $raw | ConvertFrom-Json
        Assert ($res.archived.Count -eq 4) "expected 4 archived entries, got $($res.archived.Count)"
        foreach ($keep in @('temp/SPEC-TICKET.LEASES/a.lock', 'temp/CODE.MAIN.QUEUE/q.txt', 'temp/CODE.MAIN.LOCK', 'temp/CODE.MAIN.TURN-1.json', 'temp/keep-dir/f.txt', 'temp/keep.txt', 'temp/keep_123.log', 'temp/scratch/watchdog/watchdog.log', 'temp/scratch/fresh-scratch.txt', 'temp/loose-fresh.txt')) {
            Assert (Test-Path -LiteralPath (Join-Path $r $keep)) "protected/fresh item missing: $keep"
        }
        foreach ($gone in @('temp/scratch/old-scratch.txt', 'temp/investigations/26-12-01_bug', 'temp/build/old-build.log', 'temp/loose-old.txt')) {
            Assert (-not (Test-Path -LiteralPath (Join-Path $r $gone))) "stale item should have moved: $gone"
        }
        Assert (Test-Path -LiteralPath (Join-Path $r 'temp/archive/20261214_120000/scratch/old-scratch.txt')) "scratch archive missing"
        Assert (Test-Path -LiteralPath (Join-Path $r 'temp/archive/20261214_120000/investigations/26-12-01_bug/trace.log')) "investigations archive missing"
        Assert (Test-Path -LiteralPath (Join-Path $r 'temp/archive/20261214_120000/build/old-build.log')) "build archive missing"
        Assert (Test-Path -LiteralPath (Join-Path $r 'temp/archive/20261214_120000/loose/loose-old.txt')) "loose archive missing"
    }

    Test-Case '5. Stage 2 (>30d compress to verified zip) and Stage 3 (>90d delete zip)' {
        $r = Join-Path $scratch 'c5'
        Write-Utf8 (Join-Path $r '.sza-profile.json') '{"version":"1"}'
        $stamp35 = $now.AddDays(-35).ToString('yyyyMMdd_HHmmss')
        $stamp10 = $now.AddDays(-10).ToString('yyyyMMdd_HHmmss')
        $stamp95 = $now.AddDays(-95).ToString('yyyyMMdd_HHmmss')
        $stamp45 = $now.AddDays(-45).ToString('yyyyMMdd_HHmmss')

        Write-Utf8 (Join-Path $r "temp/archive/$stamp35/loose/old.txt") 'payload'
        Write-Utf8 (Join-Path $r "temp/archive/$stamp10/loose/recent.txt") 'recent'
        New-Zip (Join-Path $r "temp/archive/$stamp95.zip") @{ 'loose/a.txt' = 'old' }
        Write-Utf8 (Join-Path $r "temp/archive/$stamp45.zip") 'keepzip'

        $raw = (& $cleaner -RepoRoot $r -Now $now -Stamp '20261214_120000' -Json | Out-String)
        Assert ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        $res = $raw | ConvertFrom-Json
        Assert ($res.compressed.Count -eq 1 -and $res.compressed[0].folder -eq $stamp35) "expected $stamp35 compressed"
        Assert ($res.deleted.Count -eq 1 -and $res.deleted[0].zip -eq "$stamp95.zip") "expected $stamp95.zip deleted"
        Assert (-not (Test-Path -LiteralPath (Join-Path $r "temp/archive/$stamp35"))) "compressed folder should be removed"
        Assert (Test-Path -LiteralPath (Join-Path $r "temp/archive/$stamp35.zip")) "zip should exist"
        Assert (Test-Path -LiteralPath (Join-Path $r "temp/archive/$stamp10/loose/recent.txt")) "10d archive folder must stay uncompressed"
        Assert (-not (Test-Path -LiteralPath (Join-Path $r "temp/archive/$stamp95.zip"))) "95d zip must be deleted"
        Assert (Test-Path -LiteralPath (Join-Path $r "temp/archive/$stamp45.zip")) "45d zip must stay"

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zr = [System.IO.Compression.ZipFile]::OpenRead((Join-Path $r "temp/archive/$stamp35.zip"))
        try { Assert ($zr.Entries.Count -ge 1) "zip must contain archived entry" } finally { $zr.Dispose() }
    }

    Test-Case '6. profile custom retention thresholds override defaults' {
        $r = Join-Path $scratch 'c6'
        Write-Utf8 (Join-Path $r '.sza-profile.json') '{"version":"1","temp":{"archiveAfterDays":2,"compressAfterDays":5,"deleteAfterDays":10}}'
        Write-Utf8 (Join-Path $r 'temp/three-days.log') 'x' ($now.AddDays(-3))
        $stamp6 = $now.AddDays(-6).ToString('yyyyMMdd_HHmmss')
        $stamp12 = $now.AddDays(-12).ToString('yyyyMMdd_HHmmss')
        Write-Utf8 (Join-Path $r "temp/archive/$stamp6/a.txt") 'a'
        New-Zip (Join-Path $r "temp/archive/$stamp12.zip") @{ 'a.txt' = 'z' }

        $raw = (& $cleaner -RepoRoot $r -Now $now -Stamp '20261214_120000' -Json | Out-String)
        Assert ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        $res = $raw | ConvertFrom-Json
        Assert ($res.thresholds.archiveAfterDays -eq 2 -and $res.thresholds.compressAfterDays -eq 5 -and $res.thresholds.deleteAfterDays -eq 10) "custom thresholds mismatch"
        Assert ($res.archived.Count -eq 1 -and $res.compressed.Count -eq 1 -and $res.deleted.Count -eq 1) "expected 1/1/1 actions with custom thresholds"
    }
}
finally {
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($script:failed -gt 0) {
    Write-Host "temp-clean.tests: FAILED ($($script:failed) failed, $($script:passed) passed)" -ForegroundColor Red
    exit 1
}
Write-Host "temp-clean.tests: OK ($($script:passed) cases)" -ForegroundColor Green
exit 0
