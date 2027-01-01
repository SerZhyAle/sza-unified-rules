#requires -Version 7.0
<#
.SYNOPSIS
    One ticket's whole life in write mode `program` (CANONR-1569): no step falls back to the scripts' own writing.
.DESCRIPTION
    A scratch project served by `pqtickets serve`: new, questions, plan steps, a wait and its release, closed,
    archived, reopened. Every write must go the way `program` (SZA_TICKET_PROGRAM_TRACE), and `pqtickets evidence`
    must list no fall-back.
    Exit 0 when every check passed, 1 on any failure.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\ticket-write-parity.ps1')
$script:failed = 0
$script:cases = 0
$env:SZA_TICKET_LANES = $null

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

function New-LifeFixture([string]$Root) {
    Write-SzaParityText "$Root/.sza-profile.json" '{"paths":{"specArchiveDir":"PLAN/DONE"},"probes":{"enabled":false}}'
    $row = [ordered]@{ id = 'S0001'; name = 'the-blocker'; status = 'In Progress'; priority = 50; file = 'PLAN/S0001_the-blocker.md'; created = '2026-11-01'; updated = '2026-11-01 10:00' }
    Write-SzaParityText "$Root/PLAN/spec-catalog.jsonl" (($row | ConvertTo-Json -Compress) + "`n")
    Write-SzaParityText "$Root/PLAN/spec-catalog-archive.jsonl" ''
    Write-SzaParityText "$Root/PLAN/S0001_the-blocker.md" ("# S0001_the-blocker`n`n**Status:** In Progress`n**Complexity:** 10 - fixture`n`n" +
        "## Last Audit`n`n- ``pwsh -NoProfile -File check.ps1`` - exit 0`n")
}

# One command on the program's copy. It must exit 0 and every change it asks for must be made by the program.
function Invoke-Step([string]$Name, [string]$Script, [string[]]$Arguments) {
    $trace = Join-Path $state.Work 'trace.txt'
    if ([IO.File]::Exists($trace)) { [IO.File]::Delete($trace) }
    $run = Invoke-SzaParityRun $state $state.Program "spec_catalog/$Script" $Arguments @{ SZA_TICKET_PROGRAM_TRACE = $trace; SZA_SYNC_MODE = 'async' }
    Assert-That ($run.Code -eq 0) "$Name - exit $($run.Code): $($run.Out)$($run.Err)"
    $ways = if ([IO.File]::Exists($trace)) { @([IO.File]::ReadAllLines($trace) | Where-Object { $_ }) } else { @() }
    Assert-That ($ways.Count -gt 0 -and @($ways | Where-Object { $_ -cne 'program' }).Count -eq 0) "$Name - expected the way 'program', got '$($ways -join '; ')'"
}

# The ledger row of one id, from the active or the archive ledger.
function Get-LifeRow([string]$Id) {
    foreach ($file in 'spec-catalog.jsonl', 'spec-catalog-archive.jsonl') {
        foreach ($line in [IO.File]::ReadAllLines("$($state.Program)/PLAN/$file")) {
            if ($line) { $row = $line | ConvertFrom-Json; if ($row.id -ceq $Id) { return $row } }
        }
    }
    return $null
}

function Assert-Status([string]$Id, [string]$Status, [string]$Name) {
    $row = Get-LifeRow $Id
    Assert-That ($null -ne $row -and $row.status -ceq $Status) "$Name - $Id is '$($row.status)', expected '$Status'"
}

# The author's own text, which no harness script writes.
function Add-LifeText([string]$Id, [string]$Text) {
    [IO.File]::AppendAllText((Join-Path $state.Program (Get-LifeRow $Id).file), $Text, [Text.UTF8Encoding]::new($false))
}

$template = Join-Path ([IO.Path]::GetTempPath()) ('ticket-life-template-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$state = $null
try {
    New-LifeFixture $template
    $state = Start-SzaParity -Template $template

    Invoke-Step 'new' 'capture-draft.ps1' '-Slug', 'whole-life', '-Text', 'Owner words.', '-Complexity', '20 - fixture'
    $id = 'S0002'
    Assert-Status $id 'Draft' 'new'

    Invoke-Step 'questions' 'update.ps1' '-Id', $id, '-Status', 'BlockQuestions', '-StatusNote', 'Q: which colour?'
    Assert-Status $id 'BlockQuestions' 'questions'
    $today = Get-Date -Format 'yyyy-MM-dd'
    Add-LifeText $id "`n### Questions (v1, $today) - answered $today`n`n- Q: which colour?`n"
    Invoke-Step 'answered' 'update.ps1' '-Id', $id, '-Status', 'Approved'
    Assert-Status $id 'Approved' 'answered'

    Add-LifeText $id "`n## Tactical Plan`n`n**Domains:** fixture`n`n- [ ] **Step 1: passes**`n  **Check:** ``exit 0```n"
    Invoke-Step 'planned' 'update.ps1' '-Id', $id, '-Status', 'Tactical'
    Invoke-Step 'started' 'update.ps1' '-Id', $id, '-Status', 'In Progress'
    Invoke-Step 'plan step' 'plan-tick.ps1' '-Id', $id, '-Steps', '1', '-State', 'Done'

    Invoke-Step 'wait' 'update.ps1' '-Id', $id, '-Status', 'BlockByOtherTask', '-StatusNote', 'Blocker: S0001'
    Assert-Status $id 'BlockByOtherTask' 'wait'
    Invoke-Step 'blocker closed' 'close.ps1' '-Id', 'S0001', '-Status', 'Verified'
    $held = (Get-LifeRow $id).status
    Assert-That ($held -cne 'BlockByOtherTask') "release - $id is still '$held'"

    Add-LifeText $id "`n## Last Audit`n`n- ``pwsh -NoProfile -File check.ps1`` - exit 0`n"
    Invoke-Step 'closed' 'close.ps1' '-Id', $id, '-Status', 'Verified'
    Assert-Status $id 'Verified' 'closed'
    Invoke-Step 'archived' 'archive.ps1' '-Id', $id, '-Reason', 'not needed: fixture'
    Assert-Status $id 'Archived' 'archived'
    Invoke-Step 'reopened' 'update.ps1' '-Id', $id, '-Status', 'In Progress'
    Assert-Status $id 'In Progress' 'reopened'

    $evidence = & dotnet $state.Dll evidence | Out-String
    Assert-That ($evidence -cmatch '(?m)^fall-backs to the files: none recorded\s*$') "evidence - $evidence"
}
finally {
    if ($state) { Stop-SzaParity $state }
    if ([IO.Directory]::Exists($template)) { [IO.Directory]::Delete($template, $true) }
}
Write-Host "pqtickets-whole-life: $($script:cases - $script:failed) / $($script:cases) passed"
exit ([int]($script:failed -gt 0))
