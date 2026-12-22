#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0667: check-evidence-durable.ps1 keeps section 0 exempt across verbatim `## ` subheadings.

.DESCRIPTION
    One throwaway repository with a minimal profile and spec catalog, invoking
    tools/harness/spec_catalog/check-evidence-durable.ps1 directly.
    Cases:
      1. Section 0 with verbatim `## Defect observed` and `## Expected` subheadings citing temp/<id>/ passes (exit 0).
      2. A temp/<id>/ citation after `## 1. Problem` fails (exit 1) and names that line.
      3. A temp/<id>/ citation after `## Last Audit` (without a numbered section) fails (exit 1) and names that line.

    -KeepScratch leaves the throwaway repository for inspection.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$gate = Join-Path $harness 'spec_catalog\check-evidence-durable.ps1'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('ev-dur-s0-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$repo = Join-Path $scratch 'r'
$saved = @{}
foreach ($n in 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_SPEC_CATALOG_DIR') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }

function Write-CaseSpec([string] $Id, [string] $Body) {
    $planDir = Join-Path $repo 'PLAN'
    New-Item -ItemType Directory -Path $planDir -Force | Out-Null
    $rel = "PLAN/${Id}_t.md"
    [IO.File]::WriteAllText((Join-Path $repo $rel), $Body, (New-Object Text.UTF8Encoding($false)))
    $entry = ([ordered]@{ id = $Id; status = 'In Progress'; priority = 50; file = $rel } | ConvertTo-Json -Compress)
    $catalogPath = Join-Path $planDir 'spec-catalog.jsonl'
    [IO.File]::AppendAllText($catalogPath, $entry + "`n", (New-Object Text.UTF8Encoding($false)))
}

function Invoke-Gate([string] $Id) {
    $out = & pwsh -NoProfile -File $gate -Id $Id 2>&1 | Out-String
    return [pscustomobject]@{ exitCode = $LASTEXITCODE; output = $out }
}

try {
    New-Item -ItemType Directory -Path $repo -Force | Out-Null
    $profile = [ordered]@{
        version = '1'; projectName = 'scratch'; envPrefix = 'SZA'
        paths   = [ordered]@{ specsDir = 'PLAN'; tempDir = 'temp' }
        grammar = [ordered]@{ specFilePattern = '^PLAN/S\d{4}_(?!spec_)' }
        probes  = [ordered]@{ enabled = $false }
    }
    [IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), ($profile | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
    $env:SZA_PROJECT_ROOT = $repo
    $env:SZA_PROFILE_PATH = $null
    $env:SZA_SPEC_CATALOG_DIR = $null

    Run-Case 'verbatim ## subheadings inside section 0 keep temp/ exemption' {
        $body = @"
# S1001_t

**Status:** In Progress

## 0. Owner request (verbatim)

Intro text.

## Defect observed

Found stray file at temp/S1000/output.txt.

## Expected

Fix it and ignore temp/S1000/another.txt.

## 1. Problem

Clean problem description.
"@
        Write-CaseSpec 'S1001' $body
        $res = Invoke-Gate 'S1001'
        Assert-That ($res.exitCode -eq 0) "expected exit 0, got $($res.exitCode): $($res.output)"
        Assert-That ($res.output -match 'PASS S1001') "expected PASS S1001, got: $($res.output)"
    }

    Run-Case 'temp/ citation after ## 1. Problem still fails' {
        $body = @"
# S1002_t

**Status:** In Progress

## 0. Owner request (verbatim)

## Defect observed

Exempt path temp/S1000/ok.txt.

## 1. Problem

Leaked path temp/S1002/bad.txt.
"@
        Write-CaseSpec 'S1002' $body
        $res = Invoke-Gate 'S1002'
        Assert-That ($res.exitCode -eq 1) "expected exit 1, got $($res.exitCode): $($res.output)"
        Assert-That ($res.output -match 'temp/S1002/bad\.txt') "expected bad.txt reported, got: $($res.output)"
        Assert-That ($res.output -notmatch 'temp/S1000/ok\.txt') "exempt path in §0 should not be reported: $($res.output)"
    }

    Run-Case 'temp/ citation after ## Last Audit ends section 0 and fails' {
        $body = @"
# S1003_t

**Status:** In Progress

## 0. Owner request (verbatim)

## Expected

Exempt path temp/S1000/ok.txt.

## Last Audit

Leaked path temp/S1003/audit.txt.
"@
        Write-CaseSpec 'S1003' $body
        $res = Invoke-Gate 'S1003'
        Assert-That ($res.exitCode -eq 1) "expected exit 1, got $($res.exitCode): $($res.output)"
        Assert-That ($res.output -match 'temp/S1003/audit\.txt') "expected audit.txt reported, got: $($res.output)"
        Assert-That ($res.output -notmatch 'temp/S1000/ok\.txt') "exempt path in §0 should not be reported: $($res.output)"
    }
}
finally {
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host ("Total: {0}  PASS: {1}  FAIL: {2}" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
