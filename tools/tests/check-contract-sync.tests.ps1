#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for tools/check-contract-sync.ps1: what fails a repository, and what an exception settles.
      1. A repository with every kind of difference: one ROW, PARTIAL, POINTER and VECTOR finding each, a REVIEW
         line that does not count, exit 1.
      2. The same repository after the rows, the pointer and the vector are corrected and the partial row has an open
         exception: PASS, exit 0. A vector copy that differs only in line endings is equal.
      3. The same exception marked closed no longer covers the partial row.
      4. An unregistered folder: exit 2, not a verdict.
      5. A migrated repository with dev/contracts/ (auto-detected without .sza-profile.json): stale pointer fails
         with dev/contracts/ path, updated pointer passes.
      6. A repository declaring paths.contractsDir in .sza-profile.json: stale pointer in the configured directory
         fails with that path, updated pointer passes.
      7. A key that is not in the portfolio registry, passed with -Product: its rows are found by their Product cell, a
         verdict is given and one NOTE line says so; a key that no row carries is exit 2.
    Touches a throwaway catalog, portfolio root and Git repository under the system temp folder; the real catalog is
    never read. Takes -KeepScratch to leave the folder for inspection.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$SourceRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$checkScript = Join-Path $SourceRoot 'tools/check-contract-sync.ps1'
$failed = 0
function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; Write-Host "CASE  $Name ... PASS" }
    catch { $script:failed++; Write-Host "CASE  $Name ... FAIL"; Write-Host "      $($_.Exception.Message)" }
}
function Write-Text([string]$Relative, [string]$Text) {
    $path = Join-Path $scratch $Relative
    $null = New-Item -ItemType Directory -Force -Path (Split-Path $path -Parent)
    [IO.File]::WriteAllText($path, $Text)
}
function Write-Registry([string]$RowA, [string]$RowB, [string]$Until) {
    $exception = if ($Until) { "| ``FIXB`` 0.2 section 1 | one (site) | No captures | Recorded 2026-10-01 | $Until |" } else { '' }
    Write-Text 'catalog/_meta/REGISTRY.md' (@(
        '## 1. Contracts', ''
        '| Id | Folder | Version | Status |', '| --- | --- | --- | --- |'
        '| `FIXA` | [`fixa/`](../fixa/README.md) | 0.3 | draft |'
        '| `FIXB` | [`fixb/`](../fixb/README.md) | 0.2 | draft |', ''
        '## 2. Adoption', ''
        '| Contract | Product | Role | Implements | Reads | Verified | Notes |', '| --- | --- | --- | --- | --- | --- | --- |'
        $RowA, $RowB
        '| `FIXA` | two | C | 0.1 | - | 2026-10-01 | another repository |'
        '| `FIXA` | new-owner (tool) | P | 0.3 | - | 2026-10-05 | not registered yet |', ''
        '## 3. Exceptions', ''
        '| Contract | Product | Deviation | Reason | Until |', '| --- | --- | --- | --- | --- |'
        $exception
    ) -join "`n")
}
function Invoke-Check([string]$Folder = 'repo', [string]$Product = '') {
    $output = & pwsh -NoProfile -File $checkScript -RepoRoot (Join-Path $scratch $Folder) -Product $Product `
        -CatalogRoot (Join-Path $scratch 'catalog') -PortfolioRoot (Join-Path $scratch 'portfolio') 2>&1 | Out-String
    [pscustomobject]@{ code = $LASTEXITCODE; output = $output.Trim() }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('contract-sync-check-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
try {
    Write-Text 'portfolio/repos.json' (@{ repos = @(
        @{ key = 'one'; path = (Join-Path $scratch 'repo') }, @{ key = 'two'; path = (Join-Path $scratch 'elsewhere') }
    ) } | ConvertTo-Json -Depth 4)
    Write-Text 'catalog/fixa/README.md' ("| Date | Version | Kind | What changed |`n| --- | --- | --- | --- |`n" +
        "| 2026-10-02 | 0.3 | additive | Optional field. |`n")
    Write-Text 'catalog/fixb/README.md' 'No document log yet.'
    Write-Text 'catalog/fixa/vectors/fix-vectors.json' "{`n`"user`": 1`n}`n"
    Write-Text 'catalog/fixa/reference/fix.css' "a{}`n"
    Write-Text 'repo/docs/contracts/FIXA.md' "# FIXA`n- Version: 0.1`n"
    Write-Text 'repo/tests/fix-vectors.json' "{`n`"username`": 1`n}`n"
    Write-Text 'repo/site/fix.css' "a{color:red}`n"
    $null = New-Item -ItemType Directory -Force -Path (Join-Path $scratch 'unregistered')
    & git -C (Join-Path $scratch 'repo') init -q
    $partial = '| `FIXB` | one | C | partial 0.2 | - | 2026-10-01 | captures owed |'

    Test-Case 'every kind of difference is named and exits 1' {
        Write-Registry '| `FIXA` | one | C | 0.1 | - | 2026-10-01 | old |' $partial ''
        $r = Invoke-Check
        Assert-That ($r.code -eq 1) "exit $($r.code): $($r.output)"
        foreach ($want in 'ROW FIXA', 'PARTIAL FIXB', 'POINTER FIXA', 'VECTOR tests/fix-vectors.json', 'REVIEW site/fix.css',
            'CONTRACT-SYNC: FAIL - one: 4 finding(s)') {
            Assert-That ($r.output.Contains($want)) "no '$want' in: $($r.output)"
        }
    }
    Test-Case 'a corrected repository with an open exception passes' {
        Write-Registry '| `FIXA` | one | C | 0.3 | - | 2026-10-05 | read |' $partial '9999-12-31'
        Write-Text 'repo/docs/contracts/FIXA.md' "# FIXA`n- Version: 0.3`n"
        Write-Text 'repo/tests/fix-vectors.json' "{`r`n`"user`": 1`r`n}`r`n"
        $r = Invoke-Check
        Assert-That ($r.code -eq 0) "exit $($r.code): $($r.output)"
        Assert-That ($r.output.Contains('CONTRACT-SYNC: PASS - one')) $r.output
        Assert-That (-not $r.output.Contains('NOTE ')) "a registered key got the note: $($r.output)"
    }
    Test-Case 'a closed exception covers nothing' {
        Write-Registry '| `FIXA` | one | C | 0.3 | - | 2026-10-05 | read |' $partial 'closed'
        $r = Invoke-Check
        Assert-That ($r.code -eq 1 -and $r.output.Contains('PARTIAL FIXB')) "exit $($r.code): $($r.output)"
    }
    Test-Case 'an unregistered folder is not a verdict' {
        $r = Invoke-Check 'unregistered'
        Assert-That ($r.code -eq 2 -and $r.output.Contains('could not verify')) "exit $($r.code): $($r.output)"
    }
    Test-Case 'a key that is not registered yet gets a verdict' {
        & git -C (Join-Path $scratch 'unregistered') init -q
        $r = Invoke-Check 'unregistered' 'new-owner'
        Assert-That ($r.code -eq 0 -and $r.output.Contains('CONTRACT-SYNC: PASS - new-owner: 0 findings; 1 row(s)') -and
            $r.output.Contains("NOTE 'new-owner' is not registered")) "exit $($r.code): $($r.output)"
        $r = Invoke-Check 'unregistered' 'nobody'
        Assert-That ($r.code -eq 2 -and $r.output.Contains("no adoption row carries the key 'nobody'")) "exit $($r.code): $($r.output)"
    }
    Test-Case 'dev/contracts is auto-detected and reports its path' {
        Write-Registry '| `FIXA` | one | C | 0.3 | - | 2026-10-05 | read |' $partial '9999-12-31'
        Remove-Item -LiteralPath (Join-Path $scratch 'repo/docs/contracts') -Recurse -Force
        Write-Text 'repo/dev/contracts/FIXA.md' "# FIXA`n- Version: 0.1`n"
        $r = Invoke-Check
        Assert-That ($r.code -eq 1 -and $r.output.Contains('POINTER FIXA: dev/contracts/FIXA.md')) "exit $($r.code): $($r.output)"
        Write-Text 'repo/dev/contracts/FIXA.md' "# FIXA`n- Version: 0.3`n"
        $r = Invoke-Check
        Assert-That ($r.code -eq 0 -and $r.output.Contains('CONTRACT-SYNC: PASS - one')) "exit $($r.code): $($r.output)"
    }
    Test-Case 'paths.contractsDir in .sza-profile.json overrides default pointer dir' {
        Write-Registry '| `FIXA` | one | C | 0.3 | - | 2026-10-05 | read |' $partial '9999-12-31'
        Write-Text 'repo/.sza-profile.json' (@{ paths = @{ contractsDir = 'custom\contracts/' } } | ConvertTo-Json -Depth 4)
        Write-Text 'repo/custom/contracts/FIXA.md' "# FIXA`n- Version: 0.1`n"
        $r = Invoke-Check
        Assert-That ($r.code -eq 1 -and $r.output.Contains('POINTER FIXA: custom/contracts/FIXA.md')) "exit $($r.code): $($r.output)"
        Write-Text 'repo/custom/contracts/FIXA.md' "# FIXA`n- Version: 0.3`n"
        $r = Invoke-Check
        Assert-That ($r.code -eq 0 -and $r.output.Contains('CONTRACT-SYNC: PASS - one')) "exit $($r.code): $($r.output)"
    }
}
finally {
    if ($KeepScratch) { Write-Host "scratch: $scratch" }
    else { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Host "check-contract-sync: $failed failed"
exit $(if ($failed) { 1 } else { 0 })
