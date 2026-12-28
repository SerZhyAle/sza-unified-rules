# TASK-FLOW section 71. A filing request and a report use the same local calendar and state.
function New-PqQueueFlowRow {
    param([int]$Created, [int]$RobotCreated, [int]$Finished, [int]$Days, [double]$GrowthThresholdPerDay)
    $net = $Created - $Finished
    $rate = $net / $Days
    [ordered]@{
        created = $Created
        robotCreated = $RobotCreated
        finished = $Finished
        net = $net
        netPerDay = [Math]::Round($rate, 2)
        state = if ($rate -gt $GrowthThresholdPerDay) { 'growing' } else { 'shrinking' }
    }
}

function Get-PqProjectQueueFlow {
    param(
        [string]$RepoPath,
        [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$Days,
        [datetime]$Now = (Get-Date),
        [double]$GrowthThresholdPerDay = 0,
        $Paths = $null
    )
    if (-not (Get-Command Get-PqRepoPaths -ErrorAction Ignore)) {
        . (Join-Path $PSScriptRoot '../portfolio/lib/ledger-watch.ps1')
    }
    if ($null -eq $Paths) { $Paths = Get-PqRepoPaths -RepoPath $RepoPath }
    # Standalone callers can supply just the two catalog paths.
    $snapshot = Get-PqLedgerSnapshot -Paths @{ Root = $RepoPath; Ledger = $Paths.Ledger; Archive = $Paths.Archive }
    if (-not $snapshot.complete) { throw ($snapshot.errors -join ', ') }
    $offsetDays = [Math]::Min($Days - 1, [int]($Now.Date.Ticks / [TimeSpan]::TicksPerDay))
    $first = $Now.Date.AddDays(-$offsetDays).ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
    $created = $robot = $finished = 0
    foreach ($row in $snapshot.tickets.Values) {
        if ($row.created -match '^\d{4}-\d{2}-\d{2}' -and $Matches[0] -ge $first) {
            $created++
            if ($row.source -ceq 'robot') { $robot++ }
        }
        if ($row.status -cin 'Implemented', 'Verified', 'Archived' -and
            $row.updated -match '^\d{4}-\d{2}-\d{2}' -and $Matches[0] -ge $first) {
            $finished++
        }
    }
    New-PqQueueFlowRow $created $robot $finished $Days $GrowthThresholdPerDay
}

function Get-PqPortfolioQueueFlow {
    param($Registry, [ValidateRange(1, [int]::MaxValue)][int]$Days = 7, [datetime]$Now = (Get-Date))
    if (-not (Get-Command Get-PqRobotFilingConfig -ErrorAction Ignore)) {
        . (Join-Path $PSScriptRoot '../portfolio/lib/registry.ps1')
    }
    $threshold = (Get-PqRobotFilingConfig $Registry).growthThresholdPerDay
    $projects = [Collections.Generic.List[object]]::new()
    $skipped = [Collections.Generic.List[object]]::new()
    $created = $robot = $finished = 0
    foreach ($repo in (Get-PqValue $Registry 'repos' @())) {
        try {
            $flow = Get-PqProjectQueueFlow -RepoPath $repo.path -Days $Days -Now $Now -GrowthThresholdPerDay $threshold
        }
        catch {
            $skipped.Add(@{ repo = $repo.key; why = $_.Exception.Message })
            continue
        }
        $flow.repo = $repo.key
        $projects.Add($flow)
        $created += $flow.created
        $robot += $flow.robotCreated
        $finished += $flow.finished
    }
    [ordered]@{
        days = $Days
        projects = $projects.ToArray()
        total = New-PqQueueFlowRow $created $robot $finished $Days $threshold
        skipped = $skipped.ToArray()
    }
}
