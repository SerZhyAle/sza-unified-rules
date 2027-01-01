#requires -Version 7.0
<#
.SYNOPSIS
    delete.ps1 and plan-tick.ps1 through the resident ticket program (CANONR-1567): parity with their own runs.
.DESCRIPTION
    Each case is made the present way and through the program on two copies of a fixture project, and every file, the
    output, the exit code and the timing rows are compared (tools/tests/lib/ticket-write-parity.ps1).
    Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\ticket-write-parity.ps1')
$script:failed = 0
$script:cases = 0
$env:SZA_TICKET_LANES = $null
$script:SzaParityNoErrorFrame = $true

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

function New-TickFixture([string]$Root) {
    Write-SzaParityText "$Root/.sza-profile.json" '{"paths":{"specArchiveDir":"PLAN/DONE"},"probes":{"enabled":false}}'
    $rows = foreach ($id in 'S0001', 'S0002') {
        [ordered]@{ id = $id; name = "t-$id"; status = 'In Progress'; priority = 50; file = "PLAN/${id}_t.md"; created = '2026-11-01'; updated = '2026-11-01 10:00' } | ConvertTo-Json -Compress
    }
    Write-SzaParityText "$Root/PLAN/spec-catalog.jsonl" (($rows -join "`n") + "`n")
    Write-SzaParityText "$Root/PLAN/spec-catalog-archive.jsonl" ''

    # The ticket-file form.
    $plan = @(
        '# S0001_t', '', '**Status:** In Progress', '', '## Tactical Plan', ''
        '- [ ] **Step 1: passes**', '  **Check:** `exit 0`'
        '- [ ] **Step 2: fails**', '  **Check:** `Write-Output broken; exit 3`'
        '- [ ] **Step 3: too slow**', '  **Check:** `Start-Sleep -Seconds 8`'
        '- [ ] plain gate', ''
    ) -join "`n"
    Write-SzaParityText "$Root/PLAN/S0001_t.md" $plan

    # The phase-file form, with its counter in INDEX.md.
    Write-SzaParityText "$Root/PLAN/S0002_t.md" "# S0002_t`n`n**Status:** In Progress`n"
    $phase = @(
        '# Phase 01', '', '**Status:** ⬜ Not started', '**Steps done:** 0 / 3', '**Started:** -', '**Completed:** -', ''
        '### Step 01.1 - passes', '', '**Status:** `[ ]` not done', '**Check:** `exit 0`', ''
        '### Step 01.2 - fails', '', '**Status:** `[ ]` not done', '**Check:** `exit 3`', ''
        '### Step 01.3 - too slow', '', '**Status:** `[ ]` not done', '**Check:** `Start-Sleep -Seconds 8`', ''
    ) -join "`n"
    Write-SzaParityText "$Root/PLAN/S0002_t/PHASE_01__first.md" $phase
    $index = @(
        '# S0002', '', '**Phases:** 0 / 1 done', '**Last updated:** 2026-11-01', ''
        '| # | Phase | File | Status | Steps | Notes |', '|---|---|---|---|---|---|'
        '| 1 | first | PHASE_01__first.md | ⬜ Not started | 0/3 | - |', ''
    ) -join "`n"
    Write-SzaParityText "$Root/PLAN/S0002_t/INDEX.md" $index
}

function Test-Change([string]$Name, [string]$Script, [string[]]$Arguments, [int]$Code = 0, [switch]$Untouched) {
    $r = Compare-SzaTicketWrite -State $state -Script "spec_catalog/$Script" -Arguments $Arguments
    Assert-That ($r.Differences.Count -eq 0) "$Name - parity: $($r.Differences -join '; ')"
    Assert-That ($r.Way -ceq 'program') "$Name - expected the way 'program', got '$($r.Way)'"
    Assert-That ($r.Code -eq $Code) "$Name - expected exit $Code, got $($r.Code): $($r.Output)"
    if ($Untouched) { Assert-That $r.Untouched "$Name - a file changed" }
}

$template = Join-Path ([IO.Path]::GetTempPath()) ('ticket-tick-template-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$state = $null
try {
    New-TickFixture $template
    $state = Start-SzaParity -Template $template

    Test-Change 'delete preview' 'delete.ps1' '-Id', 'S0001' -Code 1 -Untouched
    Test-Change 'delete confirmed' 'delete.ps1' '-Id', 'S0001', '-Confirm', '-Reason', 'not needed: fixture'

    $file = '-Id', 'S0001'
    Test-Change 'ticket file, passing check' 'plan-tick.ps1' ($file + @('-Steps', '1', '-State', 'Done'))
    Test-Change 'ticket file, failing check' 'plan-tick.ps1' ($file + @('-Steps', '2', '-State', 'Done')) -Code 1 -Untouched
    Test-Change 'ticket file, check past 5 s' 'plan-tick.ps1' ($file + @('-Steps', '3', '-State', 'Done')) -Code 1 -Untouched
    Test-Change 'ticket file, checkbox as JSON' 'plan-tick.ps1' ($file + @('-Checkbox', 'plain gate', '-State', 'Done', '-Json'))

    $phase = '-Id', 'S0002', '-Phase', '01'
    Test-Change 'phase file, passing check' 'plan-tick.ps1' ($phase + @('-Steps', '1', '-State', 'Done', '-Log', 'first step'))
    Test-Change 'phase file, failing check' 'plan-tick.ps1' ($phase + @('-Steps', '2', '-State', 'Done')) -Code 1 -Untouched
    Test-Change 'phase file, check past 5 s' 'plan-tick.ps1' ($phase + @('-Steps', '3', '-State', 'Done')) -Code 1 -Untouched
}
finally {
    if ($state) { Stop-SzaParity $state }
    if ([IO.Directory]::Exists($template)) { [IO.Directory]::Delete($template, $true) }
}
Write-Host "pqtickets-write-delete-tick: $($script:cases - $script:failed) / $($script:cases) passed"
exit ([int]($script:failed -gt 0))
