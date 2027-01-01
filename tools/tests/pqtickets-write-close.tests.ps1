#requires -Version 7.0
<#
.SYNOPSIS
    Closing a ticket through the resident ticket program (CANONR-1565): parity of close.ps1, complete.ps1 and
    close-and-log.ps1 with their own runs.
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

function New-CloseFixture([string]$Root) {
    Write-SzaParityText "$Root/.sza-profile.json" '{"paths":{"specArchiveDir":"PLAN/DONE"},"probes":{"enabled":false}}'
    $rows = [Collections.Generic.List[string]]::new()
    foreach ($t in @(
            @{ Id = 'S0001'; Status = 'Implemented'; Note = '' }
            @{ Id = 'S0002'; Status = 'In Progress'; Note = '' }
            @{ Id = 'S0003'; Status = 'BlockExternal'; Note = 'the vendor has not released 2.0' }
        )) {
        $id = $t.Id
        $row = [ordered]@{ id = $id; name = "t-$id"; status = $t.Status; priority = 50; file = "PLAN/${id}_t.md"; created = '2026-11-01'; updated = '2026-11-01 10:00' }
        if ($t.Note) { $row.statusNote = $t.Note }
        $rows.Add(($row | ConvertTo-Json -Compress))
        $text = "# ${id}_t`n`n**Status:** $($t.Status)`n"
        if ($t.Note) { $text += "**Status note:** $($t.Note)`n" }
        $text += "**Complexity:** 10 - fixture`n`n## 3. Approach`n`n### 3.3 Owner inputs (Approval gate)`n`n- **Related tickets:** none`n"
        $text += "`n## Last Audit`n`n- ``pwsh -NoProfile -File check.ps1`` - exit 0`n- RELEASE: none`n"
        Write-SzaParityText "$Root/PLAN/${id}_t.md" $text
    }
    Write-SzaParityText "$Root/PLAN/spec-catalog.jsonl" (($rows -join "`n") + "`n")
    Write-SzaParityText "$Root/PLAN/spec-catalog-archive.jsonl" ''
}

function Test-Change([string]$Name, [string]$Script, [string[]]$Arguments, [int]$Code = 0, [string]$Way = 'program', [switch]$Untouched) {
    $r = Compare-SzaTicketWrite -State $state -Script "spec_catalog/$Script" -Arguments $Arguments
    Assert-That ($r.Differences.Count -eq 0) "$Name - parity: $($r.Differences -join '; ')"
    Assert-That ($r.Way -ceq $Way) "$Name - expected the way '$Way', got '$($r.Way)'"
    Assert-That ($r.Code -eq $Code) "$Name - expected exit $Code, got $($r.Code): $($r.Output)"
    if ($Untouched) { Assert-That $r.Untouched "$Name - a file changed" }
}

$template = Join-Path ([IO.Path]::GetTempPath()) ('ticket-close-template-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$state = $null
try {
    New-CloseFixture $template
    $state = Start-SzaParity -Template $template

    Test-Change 'close Verified' 'close.ps1' '-Id', 'S0001', '-Status', 'Verified'
    Test-Change 'close Archived with reason' 'close.ps1' '-Id', 'S0002', '-Status', 'Archived', '-Reason', 'not needed: fixture'
    Test-Change 'close Archived without reason' 'close.ps1' '-Id', 'S0002', '-Status', 'Archived' -Code 1 -Untouched
    Test-Change 'close a Block status refused' 'close.ps1' '-Id', 'S0003', '-Status', 'Verified' -Code 1 -Untouched
    Test-Change 'complete Verified' 'complete.ps1' '-Id', 'S0001', '-SkipValidate'

    $skip = '-SkipCatalogSync', '-SkipFuncLog'
    Test-Change 'close-and-log Verified' 'close-and-log.ps1' (@('-Id', 'S0001', '-Status', 'Verified') + $skip)
    Test-Change 'close-and-log Archived' 'close-and-log.ps1' (@('-Id', 'S0002', '-Status', 'Archived', '-StatusNote', 'not needed: fixture') + $skip)
    Test-Change 'close-and-log Block refused' 'close-and-log.ps1' (@('-Id', 'S0003', '-Status', 'Verified') + $skip) -Code 1 -Untouched
    Test-Change 'close-and-log update path' 'close-and-log.ps1' (@('-Id', 'S0002', '-Status', 'Partial', '-StatusNote', 'half is done') + $skip)
}
finally {
    if ($state) { Stop-SzaParity $state }
    if ([IO.Directory]::Exists($template)) { [IO.Directory]::Delete($template, $true) }
}
Write-Host "pqtickets-write-close: $($script:cases - $script:failed) / $($script:cases) passed"
exit ([int]($script:failed -gt 0))
