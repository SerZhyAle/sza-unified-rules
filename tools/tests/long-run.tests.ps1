#requires -Version 7.0
<#
.SYNOPSIS
    batch/long-run.ps1 (CANONR-1290): a run that outlives the call that started it.

.DESCRIPTION
    Cases: a short run ends with the command's exit code and output; a run longer than -WaitSec exits 75, its
    starter does not hold the caller's pipes, and a later call with -Name only gets the verdict; a run past
    -TimeoutMinutes is killed with 124; -Name with nothing started exits 2.
    Works in a throwaway folder under the system TEMP; -KeepScratch leaves it.
#>
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script = Join-Path $PSScriptRoot '..\harness\batch\long-run.ps1'
$scratch = Join-Path ([IO.Path]::GetTempPath()) "long-run-tests-$PID"
[void][IO.Directory]::CreateDirectory($scratch)
$child = Join-Path $scratch 'child.ps1'
[IO.File]::WriteAllText($child, 'param($Seconds, $Code, $Word) Start-Sleep -Seconds $Seconds; "said $Word"; exit $Code')
$failed = 0

function Invoke-LongRun([string[]]$Arguments) {
    # Captured output: the call returns only when nothing holds the pipe any more.
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $text = (& pwsh -NoProfile -File $script -Dir $scratch @Arguments 2>&1 | Out-String)
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = $text; Seconds = $watch.Elapsed.TotalSeconds }
}

function Assert-Case([string]$Label, [bool]$Ok, $Got) {
    if ($Ok) { Write-Host "PASS $Label"; return }
    $script:failed++
    Write-Host "FAIL $Label - exit $($Got.Code): $($Got.Text)"
}

try {
    $r = Invoke-LongRun @('-Name', 'short', '-WaitSec', '30', '--', $child, '0', '7', 'two words')
    Assert-Case 'a finished run gives its exit code and output' ($r.Code -eq 7 -and $r.Text -match 'said two words' -and $r.Text -match 'DONE') $r

    $r = Invoke-LongRun @('-Name', 'slow', '-WaitSec', '0', '--', $child, '3', '0', 'late')
    Assert-Case 'a run longer than the wait exits 75 and frees the caller' ($r.Code -eq 75 -and $r.Seconds -lt 3) $r

    $r = Invoke-LongRun @('-Name', 'slow', '-WaitSec', '30')
    Assert-Case 'a later call gets the verdict' ($r.Code -eq 0 -and $r.Text -match 'said late') $r

    $r = Invoke-LongRun @('-Name', 'hung', '-WaitSec', '30', '-TimeoutMinutes', '0.01', '--', $child, '60', '0', 'never')
    Assert-Case 'a run past its limit is killed' ($r.Code -eq 124 -and $r.Text -notmatch 'said never') $r

    $r = Invoke-LongRun @('-Name', 'absent')
    Assert-Case 'waiting for a run that was never started is refused' ($r.Code -eq 2) $r
} finally {
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction Ignore }
}

exit $(if ($failed) { 1 } else { 0 })
