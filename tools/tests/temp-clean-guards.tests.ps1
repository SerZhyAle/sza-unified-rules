#requires -Version 7.0
<#
.SYNOPSIS
    Fast fixture tests of what tools/harness/temp/clean-temp.ps1 holds back and saves (CANONR-1473).

.DESCRIPTION
    Builds throwaway project directories in the system temp folder and exercises clean-temp.ps1
    with a deterministic -Now clock. Covers:
      1. Held back: .git inside, a link, a running process, a lease, a recent write under -MinIdleHours,
         and every ticket folder while the journal is missing or damaged. DEVICE.STATE stays.
      2. Stage 3 saves mapping.txt before the archive goes; an unreadable archive stays (exit 1).

    Exit codes: 0 all cases passed; 1 assertion failed.
#>
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$cleaner = Join-Path $repoRoot 'tools/harness/temp/clean-temp.ps1'
$utf8 = [System.Text.UTF8Encoding]::new($false)

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-temp-guards-' + [guid]::NewGuid().ToString('N'))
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
    Test-Case '1. git trees, links, processes, leases, recent writes and a damaged journal hold folders back' {
        $r = Join-Path $scratch 'c7'
        Write-Utf8 (Join-Path $r '.sza-profile.json') '{"version":"1","grammar":{"ticketIdPattern":"^DEMO-\\d{4}$"}}'
        $journal = Join-Path $r 'PLAN/spec-catalog.jsonl'
        Write-Utf8 $journal (@(1..6 | ForEach-Object { '{"id":"DEMO-000' + $_ + '","status":"Verified"}' }) -join "`n")
        foreach ($n in 1..6) { Write-Utf8 (Join-Path $r "temp/DEMO-000$n/notes.txt") 'x' $old8d }
        Write-Utf8 (Join-Path $r 'temp/DEMO-0001/tree/.git') 'gitdir: elsewhere' $old8d
        $outside = Join-Path $scratch 'outside'
        Write-Utf8 (Join-Path $outside 'mine.txt') 'mine'
        $null = New-Item -ItemType Junction -Path (Join-Path $r 'temp/DEMO-0002/link') -Target $outside
        Write-Utf8 (Join-Path $r 'temp/SPEC-TICKET.LEASES/DEMO-0003.json') '{}' $old8d
        Write-Utf8 (Join-Path $r 'temp/DEMO-0004/fresh.txt') 'x' $now.AddHours(-3)
        Write-Utf8 (Join-Path $r 'temp/DEVICE.STATE/a.json') '{}' $old8d
        Write-Utf8 (Join-Path $r 'temp/loose/deep/new.txt') 'x' $fresh2d
        foreach ($d in 'DEMO-0001', 'DEMO-0002', 'DEMO-0003', 'DEMO-0004', 'DEMO-0005', 'DEMO-0006', 'DEVICE.STATE', 'loose') { Set-DirMTime (Join-Path $r "temp/$d") $old8d }
        $child = Start-Process pwsh -ArgumentList '-NoProfile', '-Command', "Start-Sleep 60 # $(Join-Path $r 'temp/DEMO-0005')" -WindowStyle Hidden -PassThru
        try { $res = (& $cleaner -RepoRoot $r -Now $now -Stamp 's' -MinIdleHours 48 -Json | Out-String) | ConvertFrom-Json }
        finally { Stop-Process -Id $child.Id -Force }
        $held = @{}; foreach ($h in $res.held) { $held[$h.name] = $h.reason }
        Assert ($held['DEMO-0001'] -eq 'holds a git tree') "git: $($held['DEMO-0001'])"
        Assert ($held['DEMO-0002'] -eq 'holds a link') "link: $($held['DEMO-0002'])"
        Assert ($held['DEMO-0003'] -eq 'ticket is leased') "lease: $($held['DEMO-0003'])"
        Assert ($held['DEMO-0004'] -eq 'written recently') "idle: $($held['DEMO-0004'])"
        Assert ($held['DEMO-0005'] -eq 'used by a running process') "process: $($held['DEMO-0005'])"
        Assert ($held['loose'] -eq 'written recently') "loose: $($held['loose'])"
        Assert (($res.archived.name -join ',') -eq 'DEMO-0006') "archived: $($res.archived.name -join ',')"
        Assert ((Test-Path (Join-Path $outside 'mine.txt')) -and (Test-Path (Join-Path $r 'temp/DEVICE.STATE/a.json'))) 'link target or device state lost'

        foreach ($damage in '{"id":"DEMO-00', $null) {
            if ($damage) { Write-Utf8 $journal $damage } else { Remove-Item -LiteralPath $journal }
            $res = (& $cleaner -RepoRoot $r -Now $now -Stamp 's2' -Json | Out-String) | ConvertFrom-Json
            Assert (@($res.archived | Where-Object category -eq 'tickets').Count -eq 0) 'a damaged or missing journal must hold every ticket folder'
        }
    }

    Test-Case '2. mapping.txt outlives its archive and an unreadable archive stays' {
        $r = Join-Path $scratch 'c8'
        Write-Utf8 (Join-Path $r '.sza-profile.json') '{"version":"1"}'
        New-Zip (Join-Path $r 'temp/archive/20260801_000000.zip') @{ 'tickets/A/out/mapping.txt' = 'a -> b'; 'tickets/A/big.bin' = 'x' }
        Write-Utf8 (Join-Path $r 'temp/archive/20260802_000000.zip') 'not a zip'
        $raw = (& $cleaner -RepoRoot $r -Now $now -Stamp 's' -Json | Out-String)
        Assert ($LASTEXITCODE -eq 1) "expected exit 1, got $LASTEXITCODE"
        $res = $raw | ConvertFrom-Json
        $kept = Join-Path $r 'temp/archive/release-mappings/20260801_000000/tickets/A/out/mapping.txt'
        Assert ((Get-Content -Raw -LiteralPath $kept) -eq 'a -> b') 'mapping.txt was not saved'
        Assert (-not (Test-Path (Join-Path $r 'temp/archive/20260801_000000.zip'))) 'the archive should be gone'
        Assert ((Test-Path (Join-Path $r 'temp/archive/20260802_000000.zip')) -and $res.errors.Count -eq 1) 'an unreadable archive must stay with an error'
        $null = (& $cleaner -RepoRoot $r -Now $now.AddDays(400) -Stamp 's' -Json | Out-String)
        Assert (Test-Path -LiteralPath $kept) 'release-mappings must never be compressed or deleted'
    }
}
finally {
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($script:failed -gt 0) {
    Write-Host "temp-clean-guards.tests: FAILED ($($script:failed) failed, $($script:passed) passed)" -ForegroundColor Red
    exit 1
}
Write-Host "temp-clean-guards.tests: OK ($($script:passed) cases)" -ForegroundColor Green
exit 0
