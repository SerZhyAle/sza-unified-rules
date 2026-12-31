#requires -Version 7.0
<#
.SYNOPSIS
    run-spec-queue.ps1 leaves a ticket's live long run out of the pass's minutes (CANONR-1516, TASK-FLOW 0.101 section 76).

.DESCRIPTION
    One run over two tickets of a scaffolded throwaway project, a fake child of 6 seconds, a ceiling of 3 and a timeout of 4.5. Cases:
    the child of S0001 has a live long run and outlives the ceiling and the timeout; the child of S0002 takes the same
    time with no long run and ends as ceiling-hit. -KeepScratch leaves the project.
#>
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$root = Join-Path ([IO.Path]::GetTempPath()) ('long-run-runner-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($root)
$savedRoot = $env:SZA_PROJECT_ROOT
$savedProfile = $env:SZA_PROFILE_PATH
$savedSource = $env:SZA_TICKET_SOURCE
$failed = 0

try {
    $env:SZA_PROJECT_ROOT = $root
    $env:SZA_PROFILE_PATH = $null
    $env:SZA_TICKET_SOURCE = $null   # inside a robot pass the filing throttle would refuse the second ticket
    & pwsh -NoProfile -File (Join-Path $harness 'scaffold/init-task-flow.ps1') -Root $root | Out-Null
    foreach ($slug in 'with-run', 'without-run') {
        & pwsh -NoProfile -File (Join-Path $harness 'spec_catalog/capture-draft.ps1') -Slug $slug -Text 'description' | Out-Null
    }
    $fake = Join-Path $root 'fake-child.ps1'
    [IO.File]::WriteAllText($fake, @'
if ("$args" -match 'S0002') { Start-Sleep -Seconds 6; exit 0 }
$dir = Join-Path $PSScriptRoot 'temp/S0001/long-run/preflight'
[void][IO.Directory]::CreateDirectory($dir)
$ticks = (Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks
[IO.File]::WriteAllText("$dir/job.json", (@{ pid = $PID; startTicks = $ticks } | ConvertTo-Json -Compress))
Start-Sleep -Seconds 6
[IO.File]::WriteAllText("$dir/result.json", '{"exit":0}')
exit 0
'@)
    $profilePath = Join-Path $root '.sza-profile.json'
    $doc = Get-Content -LiteralPath $profilePath -Raw | ConvertFrom-Json -AsHashtable
    $doc.runner = @{
        command        = 'pwsh'
        argsTemplate   = @('-NoProfile', '-File', $fake, '{prompt}')
        promptTemplate = '/sza:spec-to-audit {id}'
        headlessMatch  = [regex]::Escape((Split-Path $root -Leaf))
        passCeiling    = @{ minutes = 0.05; usd = $null }
    }
    $doc.locks = @{ agentProcessNames = @('pwsh.exe', 'pwsh') }
    [IO.File]::WriteAllText($profilePath, ($doc | ConvertTo-Json -Depth 8))

    # The status grace sets the poll of the loop; 0.01 minutes gives its floor of one second.
    $out = & pwsh -NoProfile -File (Join-Path $harness 'batch/run-spec-queue.ps1') -Ids 'S0001,S0002' -TimeoutMinutes 0.075 -StatusGraceMinutes 0.01 -ClaimGraceSeconds 0 -Quiet 2>&1 | Out-String
    $rows = @(Get-ChildItem -LiteralPath (Join-Path $root 'temp/spec-queue') -Filter 'runs-*.jsonl' -ErrorAction Ignore | Get-Content | ConvertFrom-Json)
    foreach ($case in @(
        @{ id = 'S0001'; label = 'a child with a live long run outlives ceiling and timeout'; cut = $false },
        @{ id = 'S0002'; label = 'the same child without a run is ceiling-hit'; cut = $true }
    )) {
        $row = @($rows | Where-Object { $_.id -ceq $case.id }) | Select-Object -First 1
        $outcome = if ($row) { [string]$row.outcome } else { 'no row' }
        $ok = if ($case.cut) { $outcome -ceq 'ceiling-hit' } else { $row -and $outcome -cnotin @('ceiling-hit', 'timeout') }
        if ($ok) { Write-Host "PASS $($case.label) ($outcome)" } else { $failed++; Write-Host "FAIL $($case.label) - got $outcome`n$out" }
    }
} finally {
    $env:SZA_PROJECT_ROOT = $savedRoot
    $env:SZA_PROFILE_PATH = $savedProfile
    $env:SZA_TICKET_SOURCE = $savedSource
    if (-not $KeepScratch) { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction Ignore }
}

exit $(if ($failed) { 1 } else { 0 })
