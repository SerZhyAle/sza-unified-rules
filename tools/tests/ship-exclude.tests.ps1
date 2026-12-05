#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-0334: the ship step leaves out named ready rows - they keep their package and ship with the next release.
.DESCRIPTION
  Runs in-process against a throwaway repository under the system temp directory.

  Cases:
    left-out-row  - ship-package -Exclude S0102 ships only S0101 under release 1, advances the marker, and the
                    left-out row keeps package 1 on its ledger row with no shipment; the next ship takes it under
                    release 2 with no re-sorting
    unknown-id    - an -Exclude id that names no ready row of the current or an earlier package refuses the ship
                    with exit 1, a dry run included, so a typo cannot record a ticket as shipped that stayed out

  Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$Catalog = Join-Path $SourceRoot 'tools\harness\spec_catalog'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('ship-exclude-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$saved = @{}
$pinned = @{
    SZA_HARNESS_ROOT = (Join-Path $SourceRoot 'tools\harness'); SZA_PQ_IN_SYNC = '1'
    SZA_BLOCK_LINKS = '0'; SZA_PROFILE_PATH = $null; SZA_SPEC_CATALOG_DIR = $null; SZA_SKIP_RELEASE_QUEUE = $null
}

function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
function Add-Ticket([System.Collections.Generic.List[string]] $To, [string] $Repo, [string] $Id, [string] $Slug, [string] $Status, [string] $Pkg = '') {
    Write-Utf8 (Join-Path $Repo "PLAN\${Id}_$Slug.md") "# ${Id}_$Slug`n`n**Status:** $Status`n"
    $obj = [ordered]@{ id = $Id; name = $Slug; status = $Status; priority = 50; file = "PLAN/${Id}_$Slug.md"; created = '2026-12-01'; updated = '2026-12-01 10:00' }
    if ($Pkg) {
        $obj['package'] = $Pkg
        $obj['packageOrder'] = $To.Count + 1
        $obj['packageChanged'] = '26-12-01 10:00'
    }
    $To.Add(($obj | ConvertTo-Json -Compress))
}
function Invoke-Catalog([string] $Repo, [string] $ScriptName, [hashtable] $Parameters) {
    $prevRoot = $env:SZA_PROJECT_ROOT
    $env:SZA_PROJECT_ROOT = $Repo
    try {
        $global:LASTEXITCODE = 0
        $out = & (Join-Path $Catalog $ScriptName) @Parameters *>&1 | Out-String -Width 400
        return @{ code = $global:LASTEXITCODE; out = $out }
    }
    finally {
        if ($null -eq $prevRoot) { Remove-Item Env:\SZA_PROJECT_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PROJECT_ROOT = $prevRoot }
    }
}

try {
    foreach ($k in $pinned.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $pinned[$k]) }

    # S0102 is the release-50 shape this ticket was filed from: finished after the release was cut, its work not in
    # the tagged commit, so it must stay out of the shipment while its ready row still counts S0101 in.
    $repo = Join-Path $scratch 'repo-exclude'
    Write-Utf8 (Join-Path $repo '.sza-profile.json') '{}'
    $rows = [System.Collections.Generic.List[string]]::new()
    Add-Ticket $rows $repo 'S0101' 'in-cut' 'Implemented' '1'
    Add-Ticket $rows $repo 'S0102' 'late-work' 'BlockNeedUserTest' '1'
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') (($rows -join "`n") + "`n")
    $queuePath = Join-Path $repo 'PLAN\RELEASE_QUEUE.md'
    Write-Utf8 $queuePath "# Release Queue`ncurrent-next-release: 1`n`n1`n"

    Run-Case 'left-out-row: the named id stays out, keeps its package and ships with the next release' {
        $dry = Invoke-Catalog $repo 'ship-package.ps1' @{ Version = '2.0.0'; DryRun = $true; Exclude = 'S0102' }
        Assert-Equal $dry.code 0 "dry run with -Exclude: $($dry.out)"
        Assert-That ($dry.out -match 'left out by -Exclude') "the dry run must name the left-out row: $($dry.out)"
        Assert-That ($dry.out -match 'would ship 1 ready ticket') "the dry run must count 1 ready ticket: $($dry.out)"

        $r1 = Invoke-Catalog $repo 'ship-package.ps1' @{ Version = '2.0.0'; Exclude = 'S0102' }
        Assert-Equal $r1.code 0 "ship with -Exclude: $($r1.out)"
        Assert-That (([IO.File]::ReadAllText($queuePath)) -match '(?m)^current-next-release:\s*2\r?$') 'marker did not advance to 2'
        $done1 = (Invoke-Catalog $repo 'release-queue.ps1' @{ Show = 'Done' }).out
        Assert-That ($done1 -match '## release 1 - v2\.0\.0' -and $done1 -match 'S0101_in-cut') "release 1 must carry S0101: $done1"
        Assert-That ($done1 -notmatch 'S0102_late-work') "S0102 must not be recorded as shipped: $done1"
        $row2 = (@([IO.File]::ReadAllLines((Join-Path $repo 'PLAN\spec-catalog.jsonl')) | Where-Object { $_ -match '"id":"S0102"' }) -join '')
        Assert-That ($row2 -match '"package":"1"' -and $row2 -notmatch '"shipments"') "S0102 must keep package 1 and record no shipment: $row2"

        # The left-out row keeps its package, so the next release takes it without any re-sorting.
        $r2 = Invoke-Catalog $repo 'ship-package.ps1' @{ Version = '2.0.1' }
        Assert-Equal $r2.code 0 "the next ship must take the left-out row: $($r2.out)"
        Assert-That (([IO.File]::ReadAllText($queuePath)) -match '(?m)^current-next-release:\s*3\r?$') 'marker did not advance to 3'
        $done2 = (Invoke-Catalog $repo 'release-queue.ps1' @{ Show = 'Done' }).out
        Assert-That ($done2 -match '## release 2 - v2\.0\.1' -and $done2 -match 'S0102_late-work') "release 2 must carry S0102: $done2"
    }

    Run-Case 'unknown-id: an id that is no ready row of the package refuses the ship, a dry run included' {
        # A fresh ready row, so the ship reaches the queue shipper and its guard: with nothing ready the package
        # shipper never calls it and there is nothing to guard.
        $extra = [System.Collections.Generic.List[string]]::new()
        foreach ($l in [IO.File]::ReadAllLines((Join-Path $repo 'PLAN\spec-catalog.jsonl'))) { if ($l) { $extra.Add($l) } }
        Add-Ticket $extra $repo 'S0103' 'fresh-row' 'Implemented' '3'
        Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') (($extra -join "`n") + "`n")

        $bad = Invoke-Catalog $repo 'ship-package.ps1' @{ Version = '2.0.2'; DryRun = $true; Exclude = 'S9999' }
        Assert-Equal $bad.code 1 "unknown -Exclude id must refuse the ship: $($bad.out)"
        Assert-That ($bad.out -match 'not ready rows with a numeric package') "unexpected refusal message: $($bad.out)"
        Assert-That (([IO.File]::ReadAllText($queuePath)) -match '(?m)^current-next-release:\s*3\r?$') 'the refused ship must not move the marker'
        $row3 = (@([IO.File]::ReadAllLines((Join-Path $repo 'PLAN\spec-catalog.jsonl')) | Where-Object { $_ -match '"id":"S0103"' }) -join '')
        Assert-That ($row3 -notmatch '"shipments"') "the refused ship must record no shipment: $row3"
    }
}
finally {
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}

Write-Host ''
Write-Host ("run={0} passed={1} failed={2}" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
