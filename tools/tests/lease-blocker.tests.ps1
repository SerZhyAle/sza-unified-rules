#requires -Version 7.0
<#
.SYNOPSIS
    TASK-FLOW 0.76: check-block-note refuses a busy device or stage as the reason of BlockByOtherTask.

.DESCRIPTION
    One throwaway repository; the real check-block-note.ps1 of this tree, called in-process. Cases: the lease
    wordings are refused with exit 1; an ordinary dependency note and a note about a lease feature exit 0.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$gate = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness\spec_catalog\check-block-note.ps1'))
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('lease-blocker-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$saved = @{}
foreach ($n in 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
$run = 0; $failed = 0

$cases = @(
    @{ code = 1; note = 'Blocker: S0002 - node:STAGING is leased' }
    @{ code = 1; note = 'Blocker: S0002 - waiting for the device lease' }
    @{ code = 1; note = 'Blocker: S0002 - the emulator is busy' }
    @{ code = 1; note = 'Blocker: S0002 - STAGING2 occupied by another session' }
    @{ code = 1; note = 'Blocker: S0002 - stage lease on node:STAGING held' }
    @{ code = 0; note = 'Blocker: S0002 - needs its parser' }
    @{ code = 0; note = 'Blocker: S0002 - the device-lease script must learn a queue' }
)

try {
    New-Item -ItemType Directory -Path (Join-Path $scratch 'PLAN') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $scratch 'PLAN\S0001_t.md'), "# Spec: S0001`n`n**Status:** Draft`n")
    $row = @{ id = 'S0001'; name = 't'; status = 'Draft'; priority = 50; file = 'PLAN/S0001_t.md' } | ConvertTo-Json -Compress
    [IO.File]::WriteAllText((Join-Path $scratch 'PLAN\spec-catalog.jsonl'), "$row`n")
    $env:SZA_PROJECT_ROOT = $scratch; $env:SZA_PROFILE_PATH = $null

    foreach ($case in $cases) {
        $run++
        $out = & $gate -Id S0001 -NewStatus BlockByOtherTask -StatusNote $case.note -NoteSupplied *>&1 | Out-String
        $code = $LASTEXITCODE
        $ok = $code -eq $case.code -and ($case.code -eq 0 -or $out -match 'busy machine is not a ticket dependency')
        if ($ok) { Write-Host "CASE  exit $code '$($case.note)' ... PASS" -ForegroundColor Green }
        else { $failed++; Write-Host "CASE  '$($case.note)' ... FAIL`n      exit $code, want $($case.code): $out" -ForegroundColor Red }
    }
}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ("{0} cases: {1} passed, {2} failed" -f $run, ($run - $failed), $failed)
exit $(if ($failed -eq 0) { 0 } else { 1 })
