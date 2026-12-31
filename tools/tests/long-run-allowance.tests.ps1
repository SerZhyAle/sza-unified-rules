#requires -Version 7.0
<#
.SYNOPSIS
    The minutes of a ticket's live long run are not the pass's (CANONR-1516, TASK-FLOW 0.101 section 76).

.DESCRIPTION
    Cases: which run counts as alive; the minutes of a sample, the cap, a run started again; the message tail; the
    FileDO host loop with stubbed session calls, with and without a live run; the wiring of run-spec-queue.ps1, whose
    own loop is run by long-run-allowance-runner.tests.ps1.
    Works in a throwaway folder under the system TEMP; -KeepScratch leaves it.
#>
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
. (Join-Path $harness 'batch/_context-handoff.ps1')
. (Join-Path $harness 'batch/_long-run-allowance.ps1')
. (Join-Path $harness 'batch/_session-host-pass.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('long-run-allowance-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$runs = Join-Path $scratch 'long-run'
$run = Join-Path $runs 'preflight'
[void][IO.Directory]::CreateDirectory($run)
$failed = 0

function Assert-Case([string]$Label, [bool]$Ok, $Got = '') {
    if ($Ok) { Write-Host "PASS $Label"; return }
    $script:failed++
    Write-Host "FAIL $Label - got: $Got"
}

function Set-Job([int]$ProcessId, [long]$Ticks) {
    [IO.File]::Delete((Join-Path $run 'result.json'))
    [IO.File]::WriteAllText((Join-Path $run 'job.json'), (@{ pid = $ProcessId; startTicks = $Ticks } | ConvertTo-Json -Compress))
}

try {
    $ticks = (Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks

    # --- which run is alive ---------------------------------------------------------------------------------------
    Assert-Case 'no folder is no run' (-not (Test-LongRunActive (Join-Path $scratch 'absent')))
    Assert-Case 'a run without job.json is none' (-not (Test-LongRunActive $runs))
    Set-Job $PID $ticks
    Assert-Case 'a live worker is a run' (Test-LongRunActive $runs)
    Set-Job $PID ($ticks - 1)
    Assert-Case 'another process with the same id is none' (-not (Test-LongRunActive $runs))
    Set-Job 0 0
    Assert-Case 'a run not started yet is none' (-not (Test-LongRunActive $runs))
    [IO.File]::WriteAllText((Join-Path $run 'job.json'), '{ broken')
    Assert-Case 'an unreadable run is none' (-not (Test-LongRunActive $runs))
    Set-Job $PID $ticks
    [IO.File]::WriteAllText((Join-Path $run 'result.json'), '{"exit":0}')
    Assert-Case 'a finished run is none' (-not (Test-LongRunActive $runs))

    # --- the minutes ----------------------------------------------------------------------------------------------
    $t = [datetime]'2026-12-31T10:00:00'
    $s = New-LongRunAllowance -Dir $runs
    [void](Update-LongRunAllowance $s $t)
    Assert-Case 'time before a run counts' ((Update-LongRunAllowance $s $t.AddMinutes(10)) -eq 0 -and $s.minutes -eq 0) $s
    Assert-Case 'no long run, no message tail' ((Get-LongRunAllowanceText $s) -ceq '' -and (Get-LongRunAllowanceText $null) -ceq '')
    Set-Job $PID $ticks
    [void](Update-LongRunAllowance $s $t.AddMinutes(11))
    Assert-Case 'a live run gives its minutes' ((Update-LongRunAllowance $s $t.AddMinutes(111)) -eq 100 -and $s.minutes -eq 100) $s
    $ceiling = Resolve-PassCeiling @{ minutes = 45; usd = 10 } 'medium'
    Assert-Case 'a 100 minute run fits a 45 minute ceiling' ($null -eq (Test-PassCeiling (111 - $s.minutes) 1 $ceiling))
    Assert-Case 'the cost ceiling still ends it' ((Test-PassCeiling (111 - $s.minutes) 10 $ceiling) -ceq 'usd')
    [IO.File]::WriteAllText((Join-Path $run 'result.json'), '{"exit":0}')
    [void](Update-LongRunAllowance $s $t.AddMinutes(112))
    Assert-Case 'time after the run counts again' ((Update-LongRunAllowance $s $t.AddMinutes(140)) -eq 0 -and $s.minutes -eq 101) $s
    Set-Job $PID $ticks
    [void](Update-LongRunAllowance $s $t.AddMinutes(141))
    Assert-Case 'a run started again stops at the cap' ((Update-LongRunAllowance $s $t.AddMinutes(400)) -eq 79 -and $s.minutes -eq 180 -and -not $s.running) $s
    Assert-Case 'past the cap every minute counts' ((Update-LongRunAllowance $s $t.AddMinutes(500)) -eq 0) $s
    Assert-Case 'the message names the minutes' ((Get-LongRunAllowanceText $s) -match 'not counted') (Get-LongRunAllowanceText $s)

    # --- the FileDO host loop -------------------------------------------------------------------------------------
    # The session calls are replaced here; the loop, its deadline and its ceiling are the shipped ones.
    function Get-SzaFileDoSessionStatus { return [pscustomobject]@{ ok = $true; reason = ''; session = [pscustomobject]@{ id = 's'; state = 'working' } } }
    function Get-SzaFileDoSessionOutput { return [pscustomobject]@{ ok = $true; reason = ''; text = ''; logPath = ''; nextOffset = 0; eof = $true } }
    function Stop-SzaFileDoSession { return [pscustomobject]@{ ok = $true; reason = ''; session = [pscustomobject]@{ id = 's'; state = 'ended'; exitCode = 1 } } }
    $hostArgs = @{
        SessionId = 's'; FileDoExe = 'none'; CaptureOutput = $false; TicketId = 'T0001'; StatusBefore = 'In Progress'
        LaunchCeiling = [pscustomobject]@{ minutes = 0.005; usd = $null }; PollIntervalMs = 15
    }
    Set-Job $PID $ticks
    $live = New-LongRunAllowance -Dir $runs -CapMinutes 0.012
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $r = Wait-SzaSessionHostPass @hostArgs -TimeoutMinutes 0.008 -LongRun $live
    $liveSeconds = $watch.Elapsed.TotalSeconds
    Assert-Case 'host loop: a live run moves the ceiling and the deadline by the cap' ($r.Outcome -ceq 'ceiling-hit' -and $liveSeconds -ge 0.95) "$($r.Outcome) after $liveSeconds s"
    $watch.Restart()
    $r = Wait-SzaSessionHostPass @hostArgs -TimeoutMinutes 1 -LongRun (New-LongRunAllowance -Dir (Join-Path $scratch 'absent'))
    Assert-Case 'host loop: no run, the ceiling as before' ($r.Outcome -ceq 'ceiling-hit' -and $watch.Elapsed.TotalSeconds -lt $liveSeconds) "$($r.Outcome) after $($watch.Elapsed.TotalSeconds) s"

    # --- the runner, read as text ---------------------------------------------------------------------------------
    $text = [IO.File]::ReadAllText((Join-Path $harness 'batch/run-spec-queue.ps1'))
    foreach ($needle in @(
        "New-LongRunAllowance -Dir (Join-Path (Join-Path `$tempDir `$id) 'long-run')",
        '-LongRun $longRun',
        '$longRunAdded = Update-LongRunAllowance -State $longRun',
        '$deadline = $deadline.AddMinutes($longRunAdded)',
        '($observedAt - $launchStart).TotalMinutes - $longRun.minutes',
        '$elapsedSeconds / 60.0 - $longRun.minutes'
    )) { Assert-Case "runner: $needle" ($text.Contains($needle)) 'absent' }
} finally {
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction Ignore }
}

exit $(if ($failed) { 1 } else { 0 })
