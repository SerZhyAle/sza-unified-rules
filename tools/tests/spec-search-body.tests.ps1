#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-0778: search.ps1 -Body reads a ticket with a NUL byte and survives a ticket it cannot open,
  against a throwaway repository under the system temp directory. Exit 0 when every case passed, 1 otherwise.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$Search = Join-Path $SourceRoot 'tools\harness\spec_catalog\search.ps1'
$repo = Join-Path ([IO.Path]::GetTempPath()) ('spec-search-body-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$plan = Join-Path $repo 'PLAN'
New-Item -ItemType Directory -Path $plan -Force | Out-Null

$pinned = @{
    SZA_PROJECT_ROOT = $repo; SZA_HARNESS_ROOT = (Join-Path $SourceRoot 'tools\harness'); SZA_PQ_IN_SYNC = '1'
    SZA_PROFILE_PATH = $null; SZA_SPEC_CATALOG_DIR = $null
}
$saved = @{}
$lock = $null
$failed = 0
try {
    foreach ($k in $pinned.Keys) {
        $saved[$k] = [Environment]::GetEnvironmentVariable($k)
        [Environment]::SetEnvironmentVariable($k, $pinned[$k])
    }
    $bodies = [ordered]@{ 'S0001' = "nul `0 byte, needle-text"; 'S0002' = 'locked, needle-text'; 'S0003' = 'plain needle-text' }
    $rows = foreach ($id in $bodies.Keys) {
        [IO.File]::WriteAllText((Join-Path $plan "${id}_case.md"), $bodies[$id])
        @{ id = $id; name = "${id}_case"; title = 'case'; status = 'Draft'; priority = 50; file = "PLAN/${id}_case.md" } |
            ConvertTo-Json -Compress
    }
    [IO.File]::WriteAllLines((Join-Path $plan 'spec-catalog.jsonl'), [string[]]$rows)
    $lock = [IO.File]::Open((Join-Path $plan 'S0002_case.md'), 'Open', 'Read', 'None')

    $errFile = Join-Path $repo 'stderr.txt'
    $out = & pwsh -NoProfile -File $Search 'needle-text' -Body -Format json 2>$errFile
    $code = $LASTEXITCODE
    $err = [IO.File]::ReadAllText($errFile)
    $ids = if ($code -eq 0) { (@(($out -join "`n") | ConvertFrom-Json).id | Sort-Object) -join ',' } else { '' }
    foreach ($case in @(
            @{ Name = 'exit 0'; Ok = $code -eq 0 }
            @{ Name = 'NUL and plain tickets are found'; Ok = $ids -eq 'S0001,S0003' }
            @{ Name = 'unreadable ticket is noted on stderr'; Ok = $err -match 'skipped unreadable ticket file.*S0002_case' }
        )) {
        if ($case.Ok) { Write-Host "CASE  $($case.Name) ... PASS" }
        else { $failed++; Write-Host "CASE  $($case.Name) ... FAIL (exit $code, ids '$ids', stderr '$err')" }
    }
} finally {
    if ($lock) { $lock.Dispose() }
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    Remove-Item -LiteralPath $repo -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failed -gt 0) { exit 1 }
exit 0
