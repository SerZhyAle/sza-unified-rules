#requires -Version 7.0
<#
.SYNOPSIS
    Batch writes through the resident ticket program (CANONR-1566): parity of bulk-update.ps1 in its three forms and of
    archive.ps1 with their own runs.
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

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

function New-BulkFixture([string]$Root) {
    Write-SzaParityText "$Root/.sza-profile.json" '{"paths":{"specArchiveDir":"PLAN/DONE"},"probes":{"enabled":false}}'
    $rows = [Collections.Generic.List[string]]::new()
    foreach ($id in 'S0001', 'S0002', 'S0003') {
        $row = [ordered]@{ id = $id; name = "t-$id"; status = 'In Progress'; priority = 50; file = "PLAN/${id}_t.md"; created = '2026-11-01'; updated = '2026-11-01 10:00' }
        $rows.Add(($row | ConvertTo-Json -Compress))
        $text = "# ${id}_t`n`n**Status:** In Progress`n**Complexity:** 10 - fixture`n`n## 3. Approach`n`n### 3.3 Owner inputs (Approval gate)`n`n- **Related tickets:** none`n"
        Write-SzaParityText "$Root/PLAN/${id}_t.md" $text
    }
    # S0001 has a folder of its own beside its file: an archive moves both.
    Write-SzaParityText "$Root/PLAN/S0001_t/PHASE_01__a.md" "# phase`n"
    Write-SzaParityText "$Root/PLAN/spec-catalog.jsonl" (($rows -join "`n") + "`n")
    Write-SzaParityText "$Root/PLAN/spec-catalog-archive.jsonl" ''
    Write-SzaParityText "$Root/work/batch.json" '[{"id":"S0001","status":"Partial"},{"id":"S0002","priority":70}]'
}

function Test-Change([string]$Name, [string]$Script, [string[]]$Arguments, [int]$Code = 0, [string]$Folder = '', [switch]$Untouched) {
    $r = Compare-SzaTicketWrite -State $state -Script "spec_catalog/$Script" -Arguments $Arguments -Folder $Folder
    Assert-That ($r.Differences.Count -eq 0) "$Name - parity: $($r.Differences -join '; ')"
    Assert-That ($r.Way -ceq 'program') "$Name - expected the way 'program', got '$($r.Way)'"
    Assert-That ($r.Code -eq $Code) "$Name - expected exit $Code, got $($r.Code): $($r.Output)"
    if ($Untouched) { Assert-That $r.Untouched "$Name - a file changed" }
}

$template = Join-Path ([IO.Path]::GetTempPath()) ('ticket-bulk-template-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$state = $null
try {
    New-BulkFixture $template
    $state = Start-SzaParity -Template $template

    Test-Change 'bulk uniform' 'bulk-update.ps1' '-Id', 'S0001,S0002,S0003', '-Status', 'Partial'
    Test-Change 'bulk uniform unknown id' 'bulk-update.ps1' '-Id', 'S0001,S0099', '-Status', 'Partial' -Code 1 -Untouched
    Test-Change 'bulk file' 'bulk-update.ps1' '-BatchFile', 'batch.json' -Folder 'work'
    Test-Change 'bulk json' 'bulk-update.ps1' '-BatchJson', '[{"id":"S0001","status":"Partial"},{"id":"S0003","title":"A new fixture title"}]'
    Test-Change 'bulk json unknown id' 'bulk-update.ps1' '-BatchJson', '[{"id":"S0001","status":"Partial"},{"id":"S0099","priority":70}]' -Code 1 -Untouched

    Test-Change 'archive two ids' 'archive.ps1' '-Id', 'S0001,S0002', '-Reason', 'not needed: fixture'
    Test-Change 'archive without reason' 'archive.ps1' '-Id', 'S0001,S0002' -Code 1 -Untouched
    # archive.ps1 reports an unknown id and goes on with the others (its own contract); only unknown ids write nothing.
    Test-Change 'archive with one unknown id' 'archive.ps1' '-Id', 'S0001,S0099', '-Reason', 'not needed: fixture' -Code 1
    Test-Change 'archive only unknown ids' 'archive.ps1' '-Id', 'S0098,S0099', '-Reason', 'not needed: fixture' -Code 1 -Untouched
}
finally {
    if ($state) { Stop-SzaParity $state }
    if ([IO.Directory]::Exists($template)) { [IO.Directory]::Delete($template, $true) }
}
Write-Host "pqtickets-write-bulk: $($script:cases - $script:failed) / $($script:cases) passed"
exit ([int]($script:failed -gt 0))
