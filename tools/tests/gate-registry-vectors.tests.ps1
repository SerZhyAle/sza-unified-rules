#requires -Version 7.0
<#
.SYNOPSIS
    The gate registry names each row of the ticket gate vectors exactly once (CANONR-1575).

.DESCRIPTION
    Holds scheme/gates.registry.json of the contracts catalog (SZA_CONTRACTS_ROOT, else P:\Contracts) against the
    `check` numbers of tools/tests/fixtures/ticket-gate-vectors/, and every gate and requirement against the check ids.
    A copy with one row removed, built in memory, must fail. Nothing is written. Without a catalog the run is skipped.
#>
Set-StrictMode -Off
$ErrorActionPreference = 'Stop'

$catalog = if ($env:SZA_CONTRACTS_ROOT) { $env:SZA_CONTRACTS_ROOT } else { 'P:\Contracts' }
$path = Join-Path $catalog 'task-flow/scheme/gates.registry.json'
if (-not [IO.File]::Exists($path)) { "gate-registry-vectors.tests: skipped, no $path"; exit 0 }

$rows = @([IO.Directory]::GetFiles((Join-Path $PSScriptRoot 'fixtures/ticket-gate-vectors'), 'row-*.json') |
        ForEach-Object { [int]([IO.File]::ReadAllText($_) | ConvertFrom-Json).check })

function Get-RegistryDefect($Registry) {
    $named = @($Registry.checks | Where-Object { $null -ne $_.row } | ForEach-Object { [int]$_.row })
    foreach ($row in $rows) {
        $times = @($named | Where-Object { $_ -eq $row }).Count
        if ($times -ne 1) { "row $row is named $times times" }
    }
    foreach ($row in $named) { if ($row -notin $rows) { "row $row has no vector file" } }
    $ids = @($Registry.checks | ForEach-Object id)
    foreach ($g in @($ids | Group-Object | Where-Object Count -GT 1)) { "duplicate check id '$($g.Name)'" }
    foreach ($entry in @($Registry.gates) + @($Registry.requirements)) {
        $label = if ($entry.id) { "gate '$($entry.id)'" } else { "requirement '$($entry.kind)'" }
        if (-not $entry.checks) { "$label names no check" }
        foreach ($id in @($entry.checks | Where-Object { $_ })) { if ($id -cnotin $ids) { "$label names unknown check '$id'" } }
    }
}

$failed = 0
$defects = @(Get-RegistryDefect ([IO.File]::ReadAllText($path) | ConvertFrom-Json))
if ($rows.Count -eq 0) { $defects += 'no vector file found' }
if ($defects) { $failed++; $defects | ForEach-Object { "FAIL: $_" } }

$short = [IO.File]::ReadAllText($path) | ConvertFrom-Json
$short.checks = @($short.checks | Where-Object { $_.row -ne 17 })
if (-not (@(Get-RegistryDefect $short) -contains 'row 17 is named 0 times')) { $failed++; 'FAIL: a registry with a row removed passes' }

if ($failed) { "gate-registry-vectors.tests: FAILED"; exit 1 }
"gate-registry-vectors.tests: $($rows.Count) rows, each named once; a removed row is refused"
exit 0
