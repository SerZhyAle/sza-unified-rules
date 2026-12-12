<#  Fast cases for CANONR-0414: spec_catalog/check-capability-recorded.ps1 recognises a ticket's formerIds
    when matching docs/ALL_FEATURES.jsonl rows. Runs in a throwaway repository under the system temp directory.
    Exit 0 when every case passed, 1 on any failure.
    Run:  pwsh -NoProfile -File tools/tests/capability-recorded-former-ids.tests.ps1 [-KeepScratch] #>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Harness = Join-Path ([IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))) 'tools\harness'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

$run = 0; $passed = 0; $failed = 0
function Assert-True([bool] $Condition, [string] $What) { if (-not $Condition) { throw $What } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
$utf8 = [Text.UTF8Encoding]::new($false)
function Write-Text([string] $Path, [string] $Text) {
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('cap-former-ids-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$repo = Join-Path $scratch 'repo'
$profileText = '{"projectName":"t","paths":{"specsDir":"PLAN","specArchiveDir":"PLAN/DONE","allFeatures":"docs/ALL_FEATURES.jsonl"},"grammar":{"ticketIdPattern":"^(?:FMSAND-\\d{4}|S\\d{4})$","specFilePattern":"^PLAN/(DONE/)?(?:FMSAND-|S)\\d{4}_"}}'
Write-Text (Join-Path $repo '.sza-profile.json') $profileText

$rows = @(
    '{"id":"FMSAND-0531","formerIds":["S0531"],"name":"renamed-recorded","status":"In Progress","priority":50,"file":"PLAN/FMSAND-0531_renamed-recorded.md","created":"2026-12-12","updated":"2026-12-12 10:00"}'
    '{"id":"FMSAND-0532","formerIds":["S0532"],"name":"renamed-missing","status":"In Progress","priority":50,"file":"PLAN/FMSAND-0532_renamed-missing.md","created":"2026-12-12","updated":"2026-12-12 10:00"}'
    '{"id":"FMSAND-0533","name":"current-recorded","status":"In Progress","priority":50,"file":"PLAN/FMSAND-0533_current-recorded.md","created":"2026-12-12","updated":"2026-12-12 10:00"}'
    '{"id":"FMSAND-0534","formerIds":["S0534"],"name":"mention-not-spec","status":"In Progress","priority":50,"file":"PLAN/FMSAND-0534_mention-not-spec.md","created":"2026-12-12","updated":"2026-12-12 10:00"}'
)
Write-Text (Join-Path $repo 'PLAN\spec-catalog.jsonl') (($rows -join "`n") + "`n")

foreach ($pair in @(
    @('FMSAND-0531_renamed-recorded.md', '# FMSAND-0531_renamed-recorded'),
    @('FMSAND-0532_renamed-missing.md', '# FMSAND-0532_renamed-missing'),
    @('FMSAND-0533_current-recorded.md', '# FMSAND-0533_current-recorded'),
    @('FMSAND-0534_mention-not-spec.md', '# FMSAND-0534_mention-not-spec')
)) {
    $specBody = "$($pair[1])`n`n**Status:** In Progress`n`n## 8. User impact`n`nVisible change in settings screen for all users.`n"
    Write-Text (Join-Path $repo "PLAN\$($pair[0])") $specBody
}

$features = @(
    '{"spec":"S0531","op":"ADD","area":"ui","name":"old-id-feature"}'
    '{"spec":"FMSAND-0533","op":"ADD","area":"ui","name":"current-id-feature"}'
    '{"op":"NOTE","desc":"mentions S0534 without spec property"}'
    '{"spec":"FMSAND-0999","op":"FIX","desc":"mentions S0534 in desc only"}'
)
Write-Text (Join-Path $repo 'docs\ALL_FEATURES.jsonl') (($features -join "`n") + "`n")

function Invoke-CapCheck([string] $TicketId) {
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in @('-NoProfile', '-File', (Join-Path $Harness 'spec_catalog\check-capability-recorded.ps1'), '-Id', $TicketId)) {
        $psi.ArgumentList.Add($a)
    }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $repo
    $psi.Environment['SZA_PROJECT_ROOT'] = $repo
    foreach ($n in 'SZA_PROFILE_PATH', 'SZA_SPEC_CATALOG_DIR', 'SZA_HARNESS_ROOT') { [void]$psi.Environment.Remove($n) }
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync()
    $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(30000)) { try { $p.Kill($true) } catch { }; throw "check-capability-recorded timed out" }
    $p.WaitForExit()
    return @{ code = $p.ExitCode; out = ([string]$o.Result + [string]$e.Result) }
}

try {
    Run-Case 'renamed ticket with formerId row in ALL_FEATURES prints no reminder' {
        $r = Invoke-CapCheck 'FMSAND-0531'
        Assert-True ($r.code -eq 0) "expected exit 0, got $($r.code): $($r.out)"
        Assert-True ($r.out -notmatch 'reminder:') "expected no reminder, got: $($r.out)"
    }
    Run-Case 'querying by former id resolves and prints no reminder' {
        $r = Invoke-CapCheck 'S0531'
        Assert-True ($r.code -eq 0) "expected exit 0, got $($r.code): $($r.out)"
        Assert-True ($r.out -notmatch 'reminder:') "expected no reminder, got: $($r.out)"
    }
    Run-Case 'renamed ticket with no matching row prints reminder for current id' {
        $r = Invoke-CapCheck 'FMSAND-0532'
        Assert-True ($r.code -eq 0) "expected exit 0, got $($r.code): $($r.out)"
        Assert-True ($r.out -match 'reminder:\s*FMSAND-0532 declares user-visible impact') "expected reminder for FMSAND-0532, got: $($r.out)"
    }
    Run-Case 'ticket without formerIds matching current id prints no reminder' {
        $r = Invoke-CapCheck 'FMSAND-0533'
        Assert-True ($r.code -eq 0) "expected exit 0, got $($r.code): $($r.out)"
        Assert-True ($r.out -notmatch 'reminder:') "expected no reminder, got: $($r.out)"
    }
    Run-Case 'mention of formerId outside spec property does not suppress reminder' {
        $r = Invoke-CapCheck 'FMSAND-0534'
        Assert-True ($r.code -eq 0) "expected exit 0, got $($r.code): $($r.out)"
        Assert-True ($r.out -match 'reminder:\s*FMSAND-0534 declares user-visible impact') "expected reminder for FMSAND-0534, got: $($r.out)"
    }
}
finally {
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "Scratch kept: $scratch" }
}

Write-Host ("`n{0}/{1} passed" -f $passed, $run)
if ($failed -gt 0) { exit 1 }
exit 0
