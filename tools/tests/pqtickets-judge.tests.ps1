#requires -Version 7.0
<#
.SYNOPSIS
    The ticket program judges a move by the active scheme (CANONR-1577).
.DESCRIPTION
    A sandbox project carries its own copy of the published scheme with one status and a few rules added as data, and
    its profile vocabulary holds the status. Every change is made by update.ps1 through the program, with no build of
    the harness between the data and the answer. Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\ticket-write-parity.ps1')
$script:failed = 0
$script:cases = 0

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

$catalog = if ($env:SZA_CONTRACTS_ROOT) { $env:SZA_CONTRACTS_ROOT } else { 'P:\Contracts' }
$published = Join-Path $catalog 'task-flow\scheme'
$template = Join-Path ([IO.Path]::GetTempPath()) ('judge-template-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$scheme = [IO.File]::ReadAllText("$published\canon-ticket.scheme.json") | ConvertFrom-Json -AsHashtable
$scheme.statuses += @{ id = 'Review'; category = 'in-work'; queued = $true; home = 'specs' }
# One move in and one move out, as data; then a requirement a script carries, one none does, and a conditional refusal.
$scheme.transitions += @(
    @{ id = 'review-only-from-work'; from = '!In Progress,!Review'; to = 'Review'; refuse = 'Only In Progress goes to Review.' }
    @{ id = 'review-only-to-plan'; from = 'Review'; to = '!Tactical,!Review'; refuse = 'Review only goes back to Tactical.' }
    @{ id = 'inputs-first'; from = 'Approved'; to = 'Tactical'; requires = @(@{ kind = 'gate'; gate = 'owner-inputs' }) }
    @{ id = 'nobody-checks'; from = 'Partial'; to = 'Tactical'; requires = @(@{ kind = 'attr'; field = 'deviceCheck' }) }
    @{ id = 'too-big'; from = 'Tactical'; to = 'Broken'; when = @{ field = 'grade'; op = '>='; value = 40 }; refuse = 'Too big to break.' }
)
$folder = "$template\docs\contracts\task-flow\scheme"
Write-SzaParityText "$folder\canon-ticket.scheme.json" ($scheme | ConvertTo-Json -Depth 12)
foreach ($name in 'fields.registry.json', 'links.registry.json', 'gates.registry.json') {
    Write-SzaParityText "$folder\$name" ([IO.File]::ReadAllText("$published\$name"))
}
$words = @($scheme.statuses | ForEach-Object { $_.id })
Write-SzaParityText "$template\.sza-profile.json" (@{ paths = @{ specArchiveDir = 'PLAN' }; probes = @{ enabled = $false }
        grammar = @{ statusVocabulary = $words } } | ConvertTo-Json -Depth 5)
$tickets = @(@('S0001', 'In Progress', 10), @('S0002', 'Draft', 10), @('S0003', 'Review', 10), @('S0004', 'Approved', 10),
    @('S0005', 'Partial', 10), @('S0006', 'Tactical', 60), @('S0007', 'Tactical', 10))
$rows = foreach ($t in $tickets) {
    $id, $status, $grade = $t
    Write-SzaParityText "$template\PLAN\${id}_t.md" "# ${id}_t`n`n**Status:** $status`n**Complexity:** $grade - fixture`n"
    [ordered]@{ id = $id; name = "t-$id"; status = $status; priority = 50; file = "PLAN/${id}_t.md"; created = '2026-11-01'; updated = '2026-11-01 10:00' } | ConvertTo-Json -Compress
}
Write-SzaParityText "$template\PLAN\spec-catalog.jsonl" (($rows -join "`n") + "`n")
Write-SzaParityText "$template\PLAN\spec-catalog-archive.jsonl" ''

$state = $null
try {
    $state = Start-SzaParity $template

    function Test-Move([string]$Id, [string]$To, [int]$Code, [string]$Says = '', [switch]$ScriptWay, [switch]$Sync) {
        Copy-SzaParityTree $template $state.Program
        $trace = Join-Path $state.Work 'trace.txt'
        if ([IO.File]::Exists($trace)) { [IO.File]::Delete($trace) }
        $variables = if ($ScriptWay) { @{ SZA_TICKET_ENGINE = 'off' } } else { @{ SZA_TICKET_PROGRAM_TRACE = $trace } }
        $arguments = @('-Id', $Id, '-Status', $To) + @(if ($Sync) { '-Sync' })
        $run = Invoke-SzaParityRun $state $state.Program 'spec_catalog/update.ps1' $arguments $variables
        $output = ($run.Out + $run.Err) -replace "`e\[[0-9;]*m", ''
        $plain = $output -replace '\s*\r?\n\s*(\|\s*)?', ' '
        $name = "$Id -> $To$(if ($ScriptWay) { ' (script way)' })"
        Assert-That ($run.Code -eq $Code) "$name - expected exit $Code, got $($run.Code): $output"
        if ($Says) { Assert-That ($plain.Contains($Says)) "$name - expected '$Says' in: $output" }
        if (-not $ScriptWay) {
            Assert-That ([IO.File]::Exists($trace) -and [IO.File]::ReadAllText($trace).Trim() -ceq 'program') "$name - not judged by the program"
        }
        $row = [IO.File]::ReadAllLines("$($state.Program)\PLAN\spec-catalog.jsonl") | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object id -EQ $Id
        $header = [IO.File]::ReadAllText("$($state.Program)\PLAN\${Id}_t.md")
        if ($Code -eq 0) {
            Assert-That ($row.status -ceq $To -and $header.Contains("**Status:** $To")) "$name - ledger '$($row.status)' or header not written"
        }
        else {
            $before = ($tickets | Where-Object { $_[0] -eq $Id })[1]
            Assert-That ($row.status -ceq $before -and $header.Contains("**Status:** $before")) "$name - a refused move changed a file"
        }
    }

    Test-Move 'S0001' 'Review' 0
    Test-Move 'S0003' 'Tactical' 0
    Test-Move 'S0002' 'Review' 1 'Only In Progress goes to Review.'
    Test-Move 'S0003' 'Draft' 1 'Review only goes back to Tactical.'
    Test-Move 'S0002' 'Review' 0 -ScriptWay
    Test-Move 'S0004' 'Tactical' 1 'check-owner-inputs.ps1'
    Test-Move 'S0004' 'Tactical' 0 -ScriptWay
    Test-Move 'S0005' 'Tactical' 1 'asks attr on this move, and no script checks it there.'
    Test-Move 'S0006' 'Broken' 1 'Too big to break.'
    Test-Move 'S0007' 'Broken' 0
    # -Sync is left to the caller's own run: the program still answers for what that run would not check.
    Test-Move 'S0004' 'Tactical' 1 'check-owner-inputs.ps1' -Sync
    Test-Move 'S0006' 'Broken' 1 'Too big to break.' -Sync
}
finally {
    if ($state) { Stop-SzaParity $state }
    if ([IO.Directory]::Exists($template)) { [IO.Directory]::Delete($template, $true) }
}

Write-Host "pqtickets-judge: $script:cases checks, $script:failed failed"
if ($script:failed) { exit 1 }
exit 0
