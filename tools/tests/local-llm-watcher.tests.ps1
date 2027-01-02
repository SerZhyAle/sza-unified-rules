#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-1614: local-llm memory watcher active-pass stop-guard, state.json compatibility, install, and local-pass-stats.

.DESCRIPTION
    Pure scratch paths; zero live server/process kills. Cases:
      1. Idle stop above 78 GB and start at <= 60 GB.
      2. Deferred stop at 79-83 GB while live local worker runs.
      3. Stale/dead-PID and mismatched-startedAt worker files do NOT defer stop.
      4. Live owner window defers stop.
      5. Critical stop above 84 GB and when availableGb <= 2.
      6. Polite STOP-agent__local halt write for filedoHost vs direct backend.
      7. Enriched state.json is backward-compatible and read cleanly by Get-PqLocalLlmState.
      8. Install-LocalLlmWatcher backs up local-llm.ps1, preserves data files, and flags active pass.
      9. local-pass-stats.ps1 judged-share math on fixture runs.jsonl with -Since and -Limit.
#>
$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$watcherPath = Join-Path $harness 'portfolio/local-llm-watcher.ps1'
$statsPath = Join-Path $harness 'portfolio/local-pass-stats.ps1'
$pqLib = Join-Path $harness 'portfolio/lib'

. $watcherPath -LibraryOnly
. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'local-memory.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('local-llm-watcher-' + [guid]::NewGuid().ToString('N'))
$portfolio = Join-Path $scratch 'portfolio'
$runDir = Join-Path $portfolio 'run'
$null = [IO.Directory]::CreateDirectory($runDir)

$script:case = 0
function Check([bool]$Cond, [string]$What) { if (-not $Cond) { throw "case $($script:case): $What" } }
function Case([string]$Name) { $script:case++; Write-Host "Case $($script:case): $Name.." -NoNewline }

$me = Get-Process -Id $PID
$myStartIso = $me.StartTime.ToUniversalTime().ToString('o')

try {
    Case 'idle stop above 78 GB and start at <= 60 GB'
    $dStart = Get-LocalLlmWatchAction -ServerRunning $false -CommitGb 60.0 -AvailableGb 36.0
    Check ($dStart.action -ceq 'start') "expected start at 60 GB, got $($dStart.action)"
    $dNoStart = Get-LocalLlmWatchAction -ServerRunning $false -CommitGb 61.0 -AvailableGb 35.0
    Check ($dNoStart.action -ceq 'none') "expected none at 61 GB when stopped, got $($dNoStart.action)"
    $dIdleStop = Get-LocalLlmWatchAction -ServerRunning $true -CommitGb 79.0 -AvailableGb 17.0 -ActiveUse (Get-LocalLlmActiveUse -PortfolioRoot $portfolio)
    Check ($dIdleStop.action -ceq 'stop-idle') "expected stop-idle at 79 GB with no active pass, got $($dIdleStop.action)"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'deferred stop at 79-83 GB while live local worker runs'
    $workerFile = Join-Path $runDir 'worker-1.json'
    [IO.File]::WriteAllText($workerFile, (([ordered]@{
        pid           = $PID
        startedAt     = $myStartIso
        repository    = 'sample'
        ticket        = 'T-101'
        agent         = 'local'
        launchBackend = 'direct'
    }) | ConvertTo-Json -Compress))
    $use = Get-LocalLlmActiveUse -PortfolioRoot $portfolio
    Check ($use.active -and $use.workers.Count -eq 1 -and $use.primary.ticket -ceq 'T-101') 'expected live local worker'
    foreach ($gb in 79.0, 81.5, 83.0) {
        $d = Get-LocalLlmWatchAction -ServerRunning $true -CommitGb $gb -AvailableGb 10.0 -ActiveUse $use
        Check ($d.action -ceq 'defer-active-pass' -and $d.activePass.ticket -ceq 'T-101') "expected defer-active-pass at $gb GB, got $($d.action)"
    }
    [IO.File]::Delete($workerFile)
    Write-Host ' PASS' -ForegroundColor Green

    Case 'stale dead-PID and mismatched-startedAt worker files do not defer stop'
    [IO.File]::WriteAllText($workerFile, (([ordered]@{
        pid           = 999999
        startedAt     = $myStartIso
        repository    = 'sample'
        ticket        = 'T-DEAD'
        agent         = 'local'
        launchBackend = 'direct'
    }) | ConvertTo-Json -Compress))
    $useDead = Get-LocalLlmActiveUse -PortfolioRoot $portfolio
    Check (-not $useDead.active) 'dead PID worker should not be active'
    $dDead = Get-LocalLlmWatchAction -ServerRunning $true -CommitGb 80.0 -AvailableGb 12.0 -ActiveUse $useDead
    Check ($dDead.action -ceq 'stop-idle') "dead PID should allow stop-idle, got $($dDead.action)"

    [IO.File]::WriteAllText($workerFile, (([ordered]@{
        pid           = $PID
        startedAt     = '2020-01-01T00:00:00.0000000Z'
        repository    = 'sample'
        ticket        = 'T-STALE'
        agent         = 'local'
        launchBackend = 'direct'
    }) | ConvertTo-Json -Compress))
    $useStale = Get-LocalLlmActiveUse -PortfolioRoot $portfolio
    Check (-not $useStale.active) 'mismatched startedAt worker should not be active'
    [IO.File]::Delete($workerFile)
    Write-Host ' PASS' -ForegroundColor Green

    Case 'live owner window defers stop'
    $owFile = Join-Path $runDir "owner-window__local__$PID.json"
    [IO.File]::WriteAllText($owFile, (([ordered]@{
        agent     = 'local'
        pid       = $PID
        startedAt = $myStartIso
        project   = 'sample-proj'
    }) | ConvertTo-Json -Compress))
    $useOw = Get-LocalLlmActiveUse -PortfolioRoot $portfolio
    Check ($useOw.active -and $useOw.ownerWindows.Count -eq 1) 'expected live owner window'
    $dOw = Get-LocalLlmWatchAction -ServerRunning $true -CommitGb 82.0 -AvailableGb 10.0 -ActiveUse $useOw
    Check ($dOw.action -ceq 'defer-active-pass') "expected defer-active-pass for owner window, got $($dOw.action)"
    [IO.File]::Delete($owFile)
    Write-Host ' PASS' -ForegroundColor Green

    Case 'critical stop above 84 GB and when availableGb <= 2'
    [IO.File]::WriteAllText($workerFile, (([ordered]@{
        pid           = $PID
        startedAt     = $myStartIso
        repository    = 'sample'
        ticket        = 'T-CRIT'
        agent         = 'local'
        launchBackend = 'direct'
    }) | ConvertTo-Json -Compress))
    $useCrit = Get-LocalLlmActiveUse -PortfolioRoot $portfolio
    $dCritCommit = Get-LocalLlmWatchAction -ServerRunning $true -CommitGb 85.0 -AvailableGb 10.0 -ActiveUse $useCrit
    Check ($dCritCommit.action -ceq 'stop-critical' -and -not $dCritCommit.politeHalt) "expected stop-critical at 85 GB, got $($dCritCommit.action)"
    $dCritFree = Get-LocalLlmWatchAction -ServerRunning $true -CommitGb 80.0 -AvailableGb 1.8 -ActiveUse $useCrit
    Check ($dCritFree.action -ceq 'stop-critical' -and $dCritFree.reason -ceq 'critical-free-memory') "expected stop-critical at 1.8 GB free, got $($dCritFree.action)"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'polite STOP-agent__local halt write for filedoHost backend'
    [IO.File]::WriteAllText($workerFile, (([ordered]@{
        pid           = $PID
        startedAt     = $myStartIso
        repository    = 'sample'
        ticket        = 'T-HOST'
        agent         = 'local'
        launchBackend = 'filedoHost'
    }) | ConvertTo-Json -Compress))
    $useHost = Get-LocalLlmActiveUse -PortfolioRoot $portfolio
    $dHost = Get-LocalLlmWatchAction -ServerRunning $true -CommitGb 86.0 -AvailableGb 8.0 -ActiveUse $useHost
    Check ($dHost.action -ceq 'stop-critical' -and $dHost.politeHalt -eq $true) 'expected politeHalt for filedoHost'
    $stopFile = Write-LocalLlmCriticalHalt -PortfolioRoot $portfolio -Reason 'critical-memory'
    Check ([IO.File]::Exists($stopFile)) 'STOP-agent__local should be written'
    $stopDoc = Get-Content -LiteralPath $stopFile -Raw | ConvertFrom-Json
    Check ($stopDoc.kind -ceq 'agent' -and $stopDoc.target -ceq 'local' -and $stopDoc.level -ceq 'halt' -and $stopDoc.by -ceq 'local-llm-watcher' -and $stopDoc.reason -ceq 'critical-memory') "unexpected STOP-agent__local payload: $($stopDoc | ConvertTo-Json -Compress)"
    [IO.File]::Delete($workerFile)
    Write-Host ' PASS' -ForegroundColor Green

    Case 'enriched state.json is backward-compatible and read cleanly by Get-PqLocalLlmState'
    $statePath = Join-Path $scratch 'state.json'
    Save-LocalLlmState -StatePath $statePath -Watcher $me -Server $me -StartBelowGb 55 -StopAboveGb 75 -CriticalAboveGb 82 -CriticalFreeGb 3 -LaunchMarginGb 5 -ModelLoaded $true -StopDeferred $true -ActivePass ([ordered]@{ kind = 'worker'; pid = $PID; repository = 'sample'; ticket = 'T-1'; launchBackend = 'direct' }) -CommitGb 76.4
    $rawDoc = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    Check ($rawDoc.watcher -eq $PID -and $rawDoc.server -eq $PID -and $rawDoc.serverPid -eq $PID -and $rawDoc.stopDeferred -eq $true -and $rawDoc.commitGb -eq 76.4) 'enriched state.json fields missing'
    $global:PqLocalLlmStatePath = $statePath
    $pqState = Get-PqLocalLlmState
    Check ($pqState.exists -and $pqState.startBelowGb -eq 55.0 -and $pqState.stopAboveGb -eq 75.0 -and $pqState.launchMarginGb -eq 5.0 -and $pqState.serverPid -eq $PID -and $pqState.serverLive -eq $true -and $pqState.modelLoaded -eq $true) "Get-PqLocalLlmState mismatch: $($pqState | ConvertTo-Json -Compress)"
    $global:PqLocalLlmStatePath = $null
    Write-Host ' PASS' -ForegroundColor Green

    Case 'Install-LocalLlmWatcher backs up local-llm.ps1, preserves data files, and flags active pass'
    $instDir = Join-Path $scratch 'local-llm'
    $null = [IO.Directory]::CreateDirectory($instDir)
    [IO.File]::WriteAllText((Join-Path $instDir 'local-llm.ps1'), '# old watcher')
    [IO.File]::WriteAllText((Join-Path $instDir 'models.ini'), '[model]')
    [IO.File]::WriteAllText((Join-Path $instDir 'local-llm.log'), 'old log')
    [IO.File]::WriteAllText((Join-Path $instDir 'state.json'), '{"watcher":1}')
    $instRes = Install-LocalLlmWatcher -SourcePath $watcherPath -TargetDir $instDir -PortfolioRoot $portfolio
    Check ($instRes.backedUp -and [IO.File]::Exists($instRes.backupPath) -and -not $instRes.restartPending) 'install should back up and see no active pass'
    Check ((Get-Content -LiteralPath $instRes.backupPath -Raw) -ceq '# old watcher') 'backup content mismatch'
    Check ((Get-Content -LiteralPath (Join-Path $instDir 'models.ini') -Raw) -ceq '[model]') 'models.ini must be preserved'
    Check ((Get-Content -LiteralPath (Join-Path $instDir 'local-llm.log') -Raw) -ceq 'old log') 'local-llm.log must be preserved'
    Check ((Get-Content -LiteralPath (Join-Path $instDir 'state.json') -Raw) -ceq '{"watcher":1}') 'state.json must be preserved'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'local-pass-stats.ps1 judged-share math with -Since and -Limit'
    $runsFile = Join-Path $scratch 'runs.jsonl'
    $rows = @(
        '{"agent":"local","outcome":"ok","finishedAt":"2027-01-01T10:00:00"}'
        '{"agent":"other","outcome":"ok","finishedAt":"2027-01-02T01:00:00"}'
        '{"agent":"local","outcome":"server-down","finishedAt":"2027-01-02T01:05:00"}'
        '{"agent":"local","outcome":"ok","finishedAt":"2027-01-02T01:10:00"}'
        '{"agent":"local","outcome":"failed","finishedAt":"2027-01-02T01:15:00"}'
        '{"agent":"local","outcome":"cross-audit-defer","finishedAt":"2027-01-02T01:20:00"}'
        '{"agent":"local","outcome":"limit-hit","finishedAt":"2027-01-02T01:25:00"}'
        '{"agent":"local","outcome":"ok","finishedAt":"2027-01-02T01:30:00"}'
    )
    [IO.File]::WriteAllLines($runsFile, $rows)
    $jsonOut = & $statsPath -RunsPath $runsFile -Agent 'local' -Since '2027-01-02' -Limit 4 -Json | Out-String
    $stObj = $jsonOut | ConvertFrom-Json
    # Last 4 local rows since 2027-01-02: failed (judged), cross-audit-defer (neutral), limit-hit (neutral), ok (judged)
    Check ($stObj.totalLaunches -eq 4 -and $stObj.judgedCount -eq 2 -and $stObj.neutralCount -eq 2 -and $stObj.judgedSharePct -eq 50.0 -and $stObj.targetReached -eq $true) "unexpected stats: $jsonOut"
    Write-Host ' PASS' -ForegroundColor Green
}
finally {
    $global:PqLocalLlmStatePath = $null
    if ([IO.Directory]::Exists($scratch)) {
        try { [IO.Directory]::Delete($scratch, $true) } catch { }
    }
}
