# The minutes a pass spends waiting for its ticket's own long run (CANONR-1516, TASK-FLOW 0.101 section 76).
#
# Dot-sourced by run-spec-queue.ps1 and _session-host-pass.ps1, never invoked. The runner samples the ticket's
# long-run folder (batch/long-run.ps1: <tempDir>/<id>/long-run/<name>) in its wait loop. While a run there is alive its
# minutes count neither against the minutes of runner.passCeiling nor against the run timeout, up to the cap. The cost
# ceiling is not touched.
#
# Safe under Set-StrictMode Latest.

# The most minutes one launch may leave out. A run that hangs is bounded by this and by its own -TimeoutMinutes.
$script:LongRunAllowanceCapMinutes = 180.0

function New-LongRunAllowance {
    param([string] $Dir, [double] $CapMinutes = $script:LongRunAllowanceCapMinutes)
    return [pscustomobject]@{ dir = $Dir; cap = $CapMinutes; minutes = 0.0; running = $false; observedAt = $null }
}

function Test-LongRunActive {
    <# True while a run under -Dir has written no result and its worker process is alive. An unreadable run is none. #>
    param([string] $Dir)
    # native-guard: sampled in the runner's wait loop (~20 ms/call via filedo vs <0.1 ms native)
    if ([string]::IsNullOrWhiteSpace($Dir) -or -not [IO.Directory]::Exists($Dir)) { return $false }
    try { $runs = [IO.Directory]::GetDirectories($Dir) } catch { return $false }
    foreach ($run in $runs) {
        try {
            if ([IO.File]::Exists([IO.Path]::Combine($run, 'result.json'))) { continue }
            $jobPath = [IO.Path]::Combine($run, 'job.json')
            if (-not [IO.File]::Exists($jobPath)) { continue }
            $job = [IO.File]::ReadAllText($jobPath) | ConvertFrom-Json -ErrorAction Stop
            if ([int]$job.pid -le 0) { continue }
            $worker = Get-Process -Id ([int]$job.pid) -ErrorAction Ignore
            # The start time tells the worker from a later process that was given the same id.
            if ($null -ne $worker -and $worker.StartTime.ToUniversalTime().Ticks -eq [long]$job.startTicks) { return $true }
        } catch { continue }
    }
    return $false
}

function Update-LongRunAllowance {
    <#
        Takes one sample and returns the minutes it added, for the caller to move its deadlines by. The time since the
        previous sample is added when a run was alive at that sample, so a run that is started again under its name
        keeps what the first one was given, and the error at each end of a run is one poll at most.
    #>
    param([Parameter(Mandatory)] $State, [datetime] $Now = (Get-Date))
    $added = 0.0
    if ($State.running -and $null -ne $State.observedAt) {
        $added = [Math]::Max(0.0, [Math]::Min(($Now - [datetime]$State.observedAt).TotalMinutes, $State.cap - $State.minutes))
    }
    $State.minutes += $added
    $State.observedAt = $Now
    $State.running = $State.minutes -lt $State.cap -and (Test-LongRunActive -Dir $State.dir)
    return $added
}

function Get-LongRunAllowanceText {
    <# The tail of a ceiling message; empty when the pass waited for no long run. #>
    param($State)
    if ($null -eq $State -or $State.minutes -le 0) { return '' }
    return ', {0:0.00} minutes of its long run not counted' -f $State.minutes
}
