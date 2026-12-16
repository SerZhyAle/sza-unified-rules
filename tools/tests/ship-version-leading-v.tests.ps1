#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-0500: ship-package.ps1 and release-queue.ps1 -Ship normalize a single leading "v" in -Version, refuse
  unparsable versions before writing, and note when shipping without a version.
.DESCRIPTION
  Runs in-process against a throwaway repository under the system temp directory.

  Cases:
    leading-v-ship-package    - ship-package -Version v2612161400 writes "v2612161400" (not "vv"), records
                                version "2612161400", and archives a Verified ticket
    bare-version-ship-package - ship-package -Version 2612161500 writes "v2612161500", records version
                                "2612161500", and archives a Verified ticket
    leading-v-release-queue   - release-queue -Ship -Version v2612161600 writes "v2612161600" and records
                                version "2612161600"
    unparsable-refused        - -Version vv2612161400 (ship-package) and -Version abc (release-queue -Ship)
                                exit 1 before writing anything
    no-version-note           - release-queue -Ship without -Version prints a note that no version is recorded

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

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('ship-version-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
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

    $repo = Join-Path $scratch 'repo-version'
    Write-Utf8 (Join-Path $repo '.sza-profile.json') '{}'
    $rows = [System.Collections.Generic.List[string]]::new()
    Add-Ticket $rows $repo 'S0101' 'leading-v' 'Verified' '1'
    Add-Ticket $rows $repo 'S0102' 'bare-ver' 'Verified' '2'
    Add-Ticket $rows $repo 'S0103' 'direct-v' 'Implemented' '3'
    Add-Ticket $rows $repo 'S0104' 'bad-and-empty' 'Implemented' '4'
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') (($rows -join "`n") + "`n")
    $queuePath = Join-Path $repo 'PLAN\RELEASE_QUEUE.md'
    Write-Utf8 $queuePath "# Release Queue`ncurrent-next-release: 1`n`n1`n"

    Run-Case 'leading-v-ship-package: strips single leading v and archives Verified row' {
        $res = Invoke-Catalog $repo 'ship-package.ps1' @{ Version = 'v2612161400' }
        Assert-Equal $res.code 0 "ship-package with leading v failed: $($res.out)"
        Assert-That ($res.out -match 'archived 1 Verified ticket') "expected 1 archived Verified ticket: $($res.out)"
        $done = (Invoke-Catalog $repo 'release-queue.ps1' @{ Show = 'Done' }).out
        Assert-That ($done -match '## release 1 - v2612161400 - ') "expected single-v title: $done"
        Assert-That ($done -notmatch 'vv2612161400') "must not write double v: $done"
        $archPath = Join-Path $repo 'PLAN\spec-catalog-archive.jsonl'
        Assert-That (Test-Path -LiteralPath $archPath) 'archive ledger should exist'
        $archText = [IO.File]::ReadAllText($archPath)
        Assert-That ($archText -match '"id":"S0101"' -and $archText -match '"version":"2612161400"') "archived row must carry parsed version: $archText"
    }

    Run-Case 'bare-version-ship-package: bare version works identically and archives Verified row' {
        $res = Invoke-Catalog $repo 'ship-package.ps1' @{ Version = '2612161500' }
        Assert-Equal $res.code 0 "ship-package with bare version failed: $($res.out)"
        Assert-That ($res.out -match 'archived 1 Verified ticket') "expected 1 archived Verified ticket: $($res.out)"
        $done = (Invoke-Catalog $repo 'release-queue.ps1' @{ Show = 'Done' }).out
        Assert-That ($done -match '## release 2 - v2612161500 - ') "expected v2612161500 title: $done"
        $archText = [IO.File]::ReadAllText((Join-Path $repo 'PLAN\spec-catalog-archive.jsonl'))
        Assert-That ($archText -match '"id":"S0102"' -and $archText -match '"version":"2612161500"') "archived row must carry parsed version: $archText"
    }

    Run-Case 'leading-v-release-queue: direct release-queue -Ship strips single leading v' {
        $res = Invoke-Catalog $repo 'release-queue.ps1' @{ Ship = $true; Release = '3'; Version = 'v2612161600' }
        Assert-Equal $res.code 0 "release-queue -Ship with leading v failed: $($res.out)"
        $row3 = (@([IO.File]::ReadAllLines((Join-Path $repo 'PLAN\spec-catalog.jsonl')) | Where-Object { $_ -match '"id":"S0103"' }) -join '')
        Assert-That ($row3 -match '"version":"2612161600"' -and $row3 -notmatch 'vv2612161600') "row S0103 must carry parsed version: $row3"
    }

    Run-Case 'unparsable-refused: double-v and non-numeric versions exit 1 before writing' {
        $bad1 = Invoke-Catalog $repo 'ship-package.ps1' @{ Version = 'vv2612161400'; DryRun = $true }
        Assert-Equal $bad1.code 1 "ship-package must refuse double-v: $($bad1.out)"
        Assert-That ($bad1.out -match 'not a parsable release version') "unexpected message: $($bad1.out)"

        $bad2 = Invoke-Catalog $repo 'release-queue.ps1' @{ Ship = $true; Release = '4'; Version = 'abc' }
        Assert-Equal $bad2.code 1 "release-queue -Ship must refuse non-numeric version: $($bad2.out)"
        Assert-That ($bad2.out -match 'not a parsable release version') "unexpected message: $($bad2.out)"
        Assert-That (([IO.File]::ReadAllText($queuePath)) -match '(?m)^current-next-release:\s*4\r?$') 'marker must stay at 4 after refusal'
        $row4 = (@([IO.File]::ReadAllLines((Join-Path $repo 'PLAN\spec-catalog.jsonl')) | Where-Object { $_ -match '"id":"S0104"' }) -join '')
        Assert-That ($row4 -notmatch '"shipments"') "refused ship must record no shipment: $row4"
    }

    Run-Case 'no-version-note: shipping without -Version prints an explicit note' {
        $res = Invoke-Catalog $repo 'release-queue.ps1' @{ Ship = $true; Release = '4' }
        Assert-Equal $res.code 0 "release-queue -Ship without -Version failed: $($res.out)"
        Assert-That ($res.out -match 'shipped without -Version') "expected no-version note: $($res.out)"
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
