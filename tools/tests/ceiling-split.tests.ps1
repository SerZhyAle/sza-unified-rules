#requires -Version 7.0
<#
    Fast cases of the split-after-ceiling-hit prompt line (CANONR-0390, rule of CANONR-0368). Pure functions of
    batch/_pass-bookkeeping.ps1 (Get-CeilingSplitLine, Add-CeilingSplitPrompt, Test-CeilingSplitInPrompt),
    Get-PreviousRunOutcome of batch/_idle-runs.ps1 against a throwaway run journal, and the runner read as text.
    Cases: the line exists only after a ceiling-hit; a plain prompt carries it, a slash prompt does not (it goes to
    the system prompt); the previous outcome is read whether or not that pass moved the ticket, steps over neutral
    rows, and is empty for a ticket the journals never mention; the runner wires the line. SZA_PROJECT_ROOT points
    at a scratch directory for the whole script. No runner, no child process. Exit 0 on success, 1 on a failure.
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('ceiling-split-' + [guid]::NewGuid().ToString('N'))
$repo = Join-Path $scratch 'demo-repo'
foreach ($d in @((Join-Path $repo 'PLAN'), (Join-Path $repo 'temp/spec-queue'))) { $null = [IO.Directory]::CreateDirectory($d) }
$utf8 = [Text.UTF8Encoding]::new($false)
$priorProject = $env:SZA_PROJECT_ROOT
$env:SZA_PROJECT_ROOT = $repo
[IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), '{}', $utf8)

. (Join-Path $harness 'batch/_idle-runs.ps1')
. (Join-Path $harness 'batch/_pass-bookkeeping.ps1')

$script:failed = 0
function Assert-Equal($Actual, $Expected, [string] $Case) {
    if ("$Actual" -cne "$Expected") { $script:failed++; Write-Host "FAIL $Case - expected [$Expected], got [$Actual]" -ForegroundColor Red }
    else { Write-Host "PASS $Case" }
}

try {
    # --- the line -----------------------------------------------------------------------------------------------
    $line = Get-CeilingSplitLine -TicketId 'S0042' -PreviousOutcome 'ceiling-hit'
    Assert-Equal ($line.Contains('S0042') -and $line.Contains('Do not retry the whole ticket') -and $line.Contains('Draft') -and $line.Contains('BlockByOtherTask')) $true 'a ceiling-hit gives the split line'
    foreach ($other in @('', 'ok', 'timeout', 'no-progress', 'limit-hit', 'context-handoff', 'Ceiling-Hit')) {
        Assert-Equal (Get-CeilingSplitLine -TicketId 'S0042' -PreviousOutcome $other) '' "no line after [$other]"
    }

    # --- the prompt ---------------------------------------------------------------------------------------------
    Assert-Equal (Add-CeilingSplitPrompt -Prompt 'Run S0042 to done.' -Line $line) "Run S0042 to done. $line" 'a plain prompt carries the line'
    Assert-Equal (Test-CeilingSplitInPrompt 'Run S0042 to done.') $true 'a plain prompt takes text'
    Assert-Equal (Add-CeilingSplitPrompt -Prompt '/spec-all S0042' -Line $line) '/spec-all S0042' 'a slash prompt stays untouched'
    Assert-Equal (Add-CeilingSplitPrompt -Prompt '  /sza:spec-all S0042' -Line $line) '  /sza:spec-all S0042' 'an indented slash prompt stays untouched'
    Assert-Equal (Test-CeilingSplitInPrompt '/spec-all S0042') $false 'a slash prompt takes the system prompt'
    Assert-Equal (Add-CeilingSplitPrompt -Prompt 'Run S0042 to done.' -Line '') 'Run S0042 to done.' 'no line, no change'
    Assert-Equal (Add-CeilingSplitPrompt -Prompt '' -Line $line) $line 'an empty prompt becomes the line'

    # --- the journal --------------------------------------------------------------------------------------------
    function New-Row($Id, $Outcome, $At, $Moved = $false, $Before = 'In Progress', $After = 'In Progress') {
        return (@{ id = $Id; outcome = $Outcome; finishedAt = $At; moved = $Moved; statusBefore = $Before; statusAfter = $After } | ConvertTo-Json -Compress)
    }
    $rows = @(
        (New-Row 'S0001' 'ceiling-hit' '2026-12-10T10:00:00'),
        (New-Row 'S0002' 'ceiling-hit' '2026-12-10T10:00:00' $true 'Approved' 'In Progress'),
        (New-Row 'S0003' 'ceiling-hit' '2026-12-10T10:00:00'),
        (New-Row 'S0003' 'limit-hit' '2026-12-10T11:00:00'),
        (New-Row 'S0003' 'claim-lost-before-launch' '2026-12-10T12:00:00'),
        (New-Row 'S0004' 'ceiling-hit' '2026-12-10T10:00:00'),
        (New-Row 'S0004' 'ok' '2026-12-10T11:00:00' $true 'In Progress' 'BlockByOtherTask'),
        (New-Row 'S0005' 'ok' '2026-12-10T10:00:00' $true 'Approved' 'Implemented'),
        (New-Row 'S0006' 'ok' '2026-12-10T10:00:00'),
        (New-Row 'S0006' 'ceiling-hit' '2026-12-10T11:00:00')
    )
    [IO.File]::WriteAllText((Join-Path $repo 'temp/spec-queue/runs-a.jsonl'), (($rows -join "`n") + "`n"), $utf8)
    Clear-IdleRunCache
    Assert-Equal (Get-PreviousRunOutcome -Id 'S0001') 'ceiling-hit' 'journal: an unmoved ceiling-hit'
    Assert-Equal (Get-PreviousRunOutcome -Id 'S0002') 'ceiling-hit' 'journal: a ceiling-hit that moved the ticket first'
    Assert-Equal (Get-PreviousRunOutcome -Id 'S0003') 'ceiling-hit' 'journal: neutral rows after it are stepped over'
    Assert-Equal (Get-PreviousRunOutcome -Id 'S0004') 'ok' 'journal: the pass after a ceiling-hit ends the line'
    Assert-Equal (Get-PreviousRunOutcome -Id 'S0005') 'ok' 'journal: a ticket that never hit the ceiling'
    Assert-Equal (Get-PreviousRunOutcome -Id 'S0006') 'ceiling-hit' 'journal: the newest row decides, not the oldest'
    Assert-Equal (Get-PreviousRunOutcome -Id 'S0099') '' 'journal: a ticket the journals never mention'
    Assert-Equal ((Get-CeilingSplitLine -TicketId 'S0005' -PreviousOutcome (Get-PreviousRunOutcome -Id 'S0005')) -eq '') $true 'end to end: no history, no line'
    Assert-Equal ((Get-CeilingSplitLine -TicketId 'S0002' -PreviousOutcome (Get-PreviousRunOutcome -Id 'S0002')) -ne '') $true 'end to end: ceiling history, a line'

    # --- the runner's wiring, read as text ----------------------------------------------------------------------
    $text = Get-Content -LiteralPath (Join-Path $harness 'batch/run-spec-queue.ps1') -Raw
    Assert-Equal ($text.Contains('Get-CeilingSplitLine -TicketId $id -PreviousOutcome (Get-PreviousRunOutcome -Id $id)')) $true 'runner reads the previous outcome of the ticket'
    Assert-Equal ($text.Contains('Add-CeilingSplitPrompt -Prompt $prompt -Line $splitLine')) $true 'runner adds the line to a plain prompt'
    Assert-Equal ($text.Contains('@($gradeAsk, $splitAsk, $laneAsk, $finalAsk)')) $true 'runner sends the line to the system prompt of a slash pass'
}
finally {
    $env:SZA_PROJECT_ROOT = $priorProject
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed -gt 0) { Write-Host "$($script:failed) case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All cases passed'
exit 0
