# preview-archived-blocker.tests.ps1 - CANONR-1534: preview.ps1 answers for a ticket whose blocker sits only in the
# archive journal. Before the fix the lazy archive loader lost the journal cache helper and every such lookup
# failed (exit 1, "Get-SzaJsonlCache is not recognized").
#
# Each case runs preview.ps1 as a child process against a scratch repository, so the strict mode and the
# dot-sourced helpers of the script are the ones a real run gets.
#
# Run: pwsh -NoProfile -File tools/tests/preview-archived-blocker.tests.ps1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$Preview = Join-Path $SourceRoot 'tools\harness\spec_catalog\preview.ps1'

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('preview-archived-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$repo = Join-Path $scratch 'repo'
$saved = @{}
$pinned = @{
    SZA_PROJECT_ROOT = $repo; SZA_HARNESS_ROOT = (Join-Path $SourceRoot 'tools\harness'); SZA_PQ_IN_SYNC = '1'
    SZA_BLOCK_LINKS = '0'; SZA_PROFILE_PATH = $null; SZA_SPEC_CATALOG_DIR = $null; SZA_SKIP_RELEASE_QUEUE = $null
}

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
function Invoke-Preview([string] $Id) {
    $global:LASTEXITCODE = 0
    $raw = & pwsh -NoProfile -File $Preview -Id $Id -Format json 2>&1 | Out-String
    $code = $LASTEXITCODE
    $jsonLine = @($raw -split "`r?`n" | Where-Object { $_.TrimStart().StartsWith('{') }) | Select-Object -Last 1
    return @{ code = $code; out = $raw; json = $jsonLine }
}

try {
    foreach ($k in $pinned.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $pinned[$k]) }
    Write-Utf8 (Join-Path $repo '.sza-profile.json') '{}'

    # S0001 waits on S0010; S0010 is in the archive journal only, so the active journal cannot answer for it.
    Write-Utf8 (Join-Path $repo 'PLAN\S0001_waiting.md') "# S0001_waiting`n`n**Status:** BlockByOtherTask`n"
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') (
        '{"id":"S0001","name":"waiting","status":"BlockByOtherTask","priority":50,"file":"PLAN/S0001_waiting.md",' +
        '"created":"2026-11-01","updated":"2026-11-01 10:00","statusNote":"Blocker: S0010"}' + "`n")
    Write-Utf8 (Join-Path $repo 'PLAN\archive\S0010_old.md') "# S0010_old`n`n**Status:** Archived`n"
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog-archive.jsonl') (
        '{"id":"S0010","name":"old","status":"Archived","priority":0,"file":"PLAN/archive/S0010_old.md",' +
        '"created":"2026-01-01","updated":"2026-01-02 10:00","statusNote":"not needed: fixture"}' + "`n")

    Run-Case 'archive-only blocker: preview exits 0 and names the archived blocker with its status' {
        $r = Invoke-Preview 'S0001'
        Assert-That ($r.code -eq 0) "preview exit $($r.code), expected 0: $($r.out)"
        Assert-That ([bool] $r.json) "no JSON payload in: $($r.out)"
        $payload = $r.json | ConvertFrom-Json
        $dep = @($payload.depends_on | Where-Object { $_.id -ceq 'S0010' })
        Assert-That ($dep.Count -eq 1) "S0010 missing from depends_on: $($r.json)"
        Assert-That ($dep[0].status -ceq 'Archived') "S0010 status '$($dep[0].status)', expected 'Archived'"
    }
}
finally {
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host "preview-archived-blocker: $passed of $run passed, $failed failed" -ForegroundColor $(if ($failed) { 'Red' } else { 'Green' })
if ($failed -gt 0) { exit 1 }
exit 0
