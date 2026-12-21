#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-0369: complete.ps1 step [2/3] counts changelog hits through @(..), so 0 and 1 matching
  lines no longer throw "The property 'Count' cannot be found" under strict mode; the same bare
  (<pipeline>).Count shape is gone from the other spec_catalog scripts. Harness scripts run in
  this process against a throwaway repository under the system temp directory.
.DESCRIPTION
  Cases:
    zero hits - a changelog without the id: complete.ps1 prints the "No DEVLOG.md entry found"
                warning, exits 0 and still closes the ticket (the reported crash: 0 hits yielded
                $null and .Count threw under Set-StrictMode Latest)
    one hit   - exactly one changelog line naming the id: "1 entry found", exit 0, ticket closed
                (the normal case that used to abort before close.ps1 ran)
    two hits  - two lines naming the id: "2 entries found", exit 0, ticket closed
    no file   - paths.changelog points at a missing file: the check is skipped with a warning,
                exit 0, ticket closed
    static    - the three scripts that carried the bare shape now carry the @(..) wrap:
                complete.ps1 ($hits), validate.ps1 (the OK summary count), drift-check.ps1
                (the unique-file count), and no spec_catalog script keeps an unwrapped
                (Select-String ..).Count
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

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('complete-devlog-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$repo = Join-Path $scratch 'repo'
$saved = @{}
$pinned = @{
    SZA_PROJECT_ROOT = $repo; SZA_HARNESS_ROOT = (Join-Path $SourceRoot 'tools\harness'); SZA_PQ_IN_SYNC = '1'
    SZA_BLOCK_LINKS = '0'; SZA_PROFILE_PATH = $null; SZA_SPEC_CATALOG_DIR = $null; SZA_SKIP_RELEASE_QUEUE = $null
}

function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
function Release-LeakedLock {
    # A refused write ends its script while it holds the catalog mutex; a real run releases it with its process.
    $hash = [BitConverter]::ToString([Security.Cryptography.MD5]::HashData([Text.Encoding]::UTF8.GetBytes($repo.ToLowerInvariant()))).Replace('-', '')
    $mutex = $null
    if (-not [Threading.Mutex]::TryOpenExisting("Global\FMS-SpecCatalog-$hash", [ref] $mutex)) { return }
    while ($true) { try { $mutex.ReleaseMutex() } catch { break } }
    $mutex.Dispose()
}
function Invoke-Script([string] $Name, [hashtable] $Parameters) {
    $global:LASTEXITCODE = 0
    try { $out = & (Join-Path $Catalog $Name) @Parameters *>&1 | Out-String -Width 400; $code = $global:LASTEXITCODE }
    catch { $out = $_.Exception.Message; $code = 1 }
    Release-LeakedLock
    return @{ code = $code; out = $out }
}
function Get-Row([string] $Id) {
    foreach ($file in 'spec-catalog.jsonl', 'spec-catalog-archive.jsonl') {
        foreach ($line in [IO.File]::ReadAllLines((Join-Path $repo "PLAN\$file"))) {
            if ($line) { $row = $line | ConvertFrom-Json; if ($row.id -ceq $Id) { return $row } }
        }
    }
    throw "no row $Id"
}
function Assert-Closed([string] $Id, [string] $Out) {
    Assert-That ($Out -notmatch [regex]::Escape("The property 'Count' cannot be found")) "$Id hit the strict-mode Count error"
    Assert-Equal (Get-Row $Id).status 'Verified' "$Id row status after complete.ps1"
    $row = Get-Row $Id
    $text = [IO.File]::ReadAllText((Join-Path $repo $row.file))
    Assert-That ($text -match "(?m)^\*\*Status:\*\* Verified\r?$") "$Id spec header does not say Verified"
}
function New-FixtureSpec([string] $Id) {
    # Everything the Draft -> Verified closing gates read: unique headings, no open question,
    # no temp citation, and a Last Audit block with one executed check and no RELEASE item.
    Write-Utf8 (Join-Path $repo "PLAN\${Id}_t.md") @"
# ${Id}_t

**Status:** Draft
**Complexity:** 20 - fixture

## 1. Problem

Fixture for the complete.ps1 dev-log count check.

## 2. Done criteria

- complete.ps1 closes this ticket.

## 3. Approach

### 3.1 Scope

The dev-log check runs against the configured changelog.

### 3.2 Open questions

None.

## Last Audit

**Date:** 26-12-07 00:00 | **Mode:** static | **Outcome:** Verified
**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 0 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0

### Checks run
- ``Write-Output devlog-count fixture`` - exit 0 - expected: fixture check | actual: fixture check

RELEASE: none
"@
}

try {
    foreach ($k in $pinned.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $pinned[$k]) }
    Write-Utf8 (Join-Path $repo '.sza-profile.json') '{"paths":{"changelog":"DEVLOG.md"}}'
    $rows = foreach ($n in 1..4) {
        $id = 'S{0:d4}' -f $n
        New-FixtureSpec $id
        $row = [ordered]@{ id = $id; name = "t$n"; status = 'Draft'; priority = 50; file = "PLAN/${id}_t.md"; created = '2026-12-07'; updated = '2026-12-07 00:00' }
        $row | ConvertTo-Json -Compress
    }
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') (($rows -join "`n") + "`n")

    Run-Case 'zero hits: the warning prints, exit 0, the ticket still closes' {
        Write-Utf8 (Join-Path $repo 'DEVLOG.md') "2026-12-07  S0999  unrelated work`nanother row, nothing for this ticket`n"
        $r = Invoke-Script 'complete.ps1' @{ Id = 'S0001'; Status = 'Verified'; SkipValidate = $true }
        Assert-Equal $r.code 0 "complete.ps1 with 0 changelog hits: $($r.out)"
        Assert-That ($r.out -match 'No DEVLOG\.md entry found for S0001') "the no-entry warning is missing: $($r.out)"
        Assert-Closed 'S0001' $r.out
    }

    Run-Case 'one hit: 1 entry found, exit 0, the ticket closes' {
        Write-Utf8 (Join-Path $repo 'DEVLOG.md') "2026-12-07  S0002  added the entry`nanother row`n"
        $r = Invoke-Script 'complete.ps1' @{ Id = 'S0002'; Status = 'Verified'; SkipValidate = $true }
        Assert-Equal $r.code 0 "complete.ps1 with 1 changelog hit: $($r.out)"
        Assert-That ($r.out -match '1 entry found') "the one-entry line is missing: $($r.out)"
        Assert-Closed 'S0002' $r.out
    }

    Run-Case 'two hits: 2 entries found, exit 0, the ticket closes' {
        Write-Utf8 (Join-Path $repo 'DEVLOG.md') "2026-12-07  S0003  first entry`n2026-12-07  S0003  second entry`n"
        $r = Invoke-Script 'complete.ps1' @{ Id = 'S0003'; Status = 'Verified'; SkipValidate = $true }
        Assert-Equal $r.code 0 "complete.ps1 with 2 changelog hits: $($r.out)"
        Assert-That ($r.out -match '2 entries found') "the two-entries line is missing: $($r.out)"
        Assert-Closed 'S0003' $r.out
    }

    Run-Case 'no changelog file: the check is skipped with a warning, exit 0, the ticket closes' {
        Remove-Item -LiteralPath (Join-Path $repo 'DEVLOG.md') -Force
        $r = Invoke-Script 'complete.ps1' @{ Id = 'S0004'; Status = 'Verified'; SkipValidate = $true }
        Assert-Equal $r.code 0 "complete.ps1 with a missing changelog: $($r.out)"
        Assert-That ($r.out -match 'DEVLOG\.md not found - skipping dev-log check') "the skip warning is missing: $($r.out)"
        Assert-Closed 'S0004' $r.out
    }

    Run-Case 'static: the bare (<pipeline>).Count shape is wrapped in the three swept scripts' {
        $wrapped = @{
            'complete.ps1'  = '@(Select-String -LiteralPath $changelogPath -Pattern ([regex]::Escape($Id)) -SimpleMatch).Count'
            'validate.ps1'  = "@(`$results | Where-Object level -eq 'OK').Count"
            'drift-check.ps1' = '@($markers | Select-Object -ExpandProperty file -Unique).Count'
        }
        foreach ($name in $wrapped.Keys) {
            $text = [IO.File]::ReadAllText((Join-Path $Catalog $name))
            Assert-That ($text.Contains($wrapped[$name])) "$name lost its @(..) wrap"
        }
        $unwrapped = foreach ($file in (Get-ChildItem -LiteralPath $Catalog -Filter '*.ps1' -Recurse)) {
            foreach ($line in [IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '(?<!@)\(Select-String[^\)]*\)\s*\.\s*Count') { "$($file.Name): $line" }
            }
        }
        Assert-Equal @($unwrapped).Count 0 "an unwrapped (Select-String).Count remains: $($unwrapped -join '; ')"
    }
}
finally {
    Release-LeakedLock
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}

Write-Host ''
Write-Host ("run={0} passed={1} failed={2}" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
