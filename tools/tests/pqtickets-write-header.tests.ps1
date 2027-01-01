#requires -Version 7.0
<#
.SYNOPSIS
    Header lines of existing tickets through the resident ticket program (CANONR-1568): parity of
    spec_catalog/header-line.ps1 - the writer behind rater.ps1, migrate-grade-scale.ps1 and the after-release removal -
    with its own run.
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

function New-HeaderFixture([string]$Root) {
    Write-SzaParityText "$Root/.sza-profile.json" '{"paths":{"specArchiveDir":"PLAN/DONE"},"probes":{"enabled":false}}'
    $rows = [Collections.Generic.List[string]]::new()
    $heads = @{
        S0001 = "**Complexity:** 10 - fixture`n"
        S0002 = "**Complexity:** 10 pinned - owner`r`n**Stage:** after-release`r`n"
        S0003 = "**Created:** 2026-11-01`n**Stage:** after-release`n"
        S0004 = "**Complexity:** 3 - old scale`n"
    }
    foreach ($id in 'S0001', 'S0002', 'S0003', 'S0004') {
        $rows.Add(([ordered]@{ id = $id; name = "t-$id"; status = 'Draft'; priority = 50; file = "PLAN/${id}_t.md"; created = '2026-11-01'; updated = '2026-11-01 10:00' } | ConvertTo-Json -Compress))
        $nl = if ($heads[$id].Contains("`r")) { "`r`n" } else { "`n" }
        Write-SzaParityText "$Root/PLAN/${id}_t.md" "# ${id}_t$nl$nl$($heads[$id])$nl## 1. Problem$nl${nl}fixture - ёж$nl"
    }
    Write-SzaParityText "$Root/PLAN/spec-catalog.jsonl" (($rows -join "`n") + "`n")
    Write-SzaParityText "$Root/PLAN/spec-catalog-archive.jsonl" ''
}

function Test-Change([string]$Name, [string[]]$Arguments, [string]$Says, [switch]$Untouched) {
    $r = Compare-SzaTicketWrite -State $state -Script 'spec_catalog/header-line.ps1' -Arguments $Arguments
    Assert-That ($r.Differences.Count -eq 0) "$Name - parity: $($r.Differences -join '; ')"
    Assert-That ($r.Way -ceq 'program') "$Name - expected the way 'program', got '$($r.Way)'"
    Assert-That ($r.Code -eq 0) "$Name - expected exit 0, got $($r.Code): $($r.Output)"
    Assert-That ($r.Output -cmatch $Says) "$Name - expected '$Says' in: $($r.Output)"
    Assert-That ($r.Untouched -eq [bool]$Untouched) "$Name - untouched is $($r.Untouched)"
}

$template = Join-Path ([IO.Path]::GetTempPath()) ('ticket-header-template-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$state = $null
try {
    New-HeaderFixture $template
    $state = Start-SzaParity -Template $template

    $line = '**Complexity:** 45 - rated by fixture (high): two files'
    $complexity = '-Kind', 'Complexity', '-Line', $line, '-Path'
    Test-Change 'complexity rewritten' ($complexity + 'PLAN/S0001_t.md') '^True$'
    Test-Change 'complexity inserted' ($complexity + 'PLAN/S0003_t.md') '^True$'
    Test-Change 'complexity pinned kept' ($complexity + 'PLAN/S0002_t.md') '^False$' -Untouched
    Test-Change 'complexity pinned allowed' ($complexity + @('PLAN/S0002_t.md', '-AllowPinned')) '^True$'
    Test-Change 'grade digit' '-Kind', 'GradeDigit', '-Path', 'PLAN/S0004_t.md' '^done$'
    Test-Change 'grade digit none' '-Kind', 'GradeDigit', '-Path', 'PLAN/S0001_t.md' '^none$' -Untouched
    Test-Change 'after-release removed' '-Kind', 'AfterRelease', '-SpecsDir', 'PLAN' 'S0002_t\.md\nPLAN/S0003_t\.md'
}
finally {
    if ($state) { Stop-SzaParity $state }
    if ([IO.Directory]::Exists($template)) { [IO.Directory]::Delete($template, $true) }
}
Write-Host "pqtickets-write-header: $($script:cases - $script:failed) / $($script:cases) passed"
exit ([int]($script:failed -gt 0))
