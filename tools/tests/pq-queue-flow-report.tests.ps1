#requires -Version 7.5
# TASK-FLOW section 71: registry bounds, unique ledger rows and both report formats in a disposable portfolio.
[CmdletBinding()]
param([string]$SourceRoot = (Resolve-Path "$PSScriptRoot/../..").Path)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$portfolio = Join-Path $SourceRoot 'tools/harness/portfolio'
. "$portfolio/lib/registry.ps1"
. "$portfolio/lib/events.ps1"
. "$portfolio/lib/ledger-watch.ps1"
. "$portfolio/../spec_catalog/_queue-flow.ps1"

function Assert-Flow($Condition, $Name) {
    if (-not $Condition) { throw "FAIL $Name" }
    "PASS $Name"
}

$priorRoot = $env:SZA_PORTFOLIO_ROOT
$root = Join-Path ([IO.Path]::GetTempPath()) "pq-flow-$([guid]::NewGuid())"
try {
    $env:SZA_PORTFOLIO_ROOT = $root
    $repo = Join-Path $root 'demo'
    $null = New-Item -ItemType Directory -Force -Path "$repo/PLAN"
    $reg = @{ schemaVersion = '1.0'; repos = @(@{ key = 'demo'; path = $repo; enabled = $true }) }
    $defaults = Get-PqRegistryWithDefaults $reg
    $cfg = $defaults.robotFiling
    Assert-Flow ($defaults.robotDraftCap -eq 20 -and $cfg.windowDays -eq 3 -and $cfg.growthThresholdPerDay -eq 0 -and
        $cfg.growingMaxPerPass -eq 0 -and $cfg.shrinkingMaxPerPass -eq 2 -and $cfg.growingDailyCap -eq 0 -and
        $cfg.shrinkingDailyCap -eq 10 -and $cfg.maxSplitChildrenPerPass -eq 6) 'filing defaults and legacy cap'
    foreach ($bad in @($null, 'bad', 1, @(), @{windowDays=0}, @{windowDays=1.5}, @{growingMaxPerPass=-1},
        @{shrinkingMaxPerPass=$true}, @{growingDailyCap='1'}, @{shrinkingDailyCap=1.1}, @{maxSplitChildrenPerPass=-1},
        @{growthThresholdPerDay=[double]::NaN}, @{growthThresholdPerDay=[double]::PositiveInfinity}, @{growthThresholdPerDay='2'})) {
        $reg.robotFiling = $bad
        $result = Test-PqRegistry $reg -ProfileReader { 1 }
        Assert-Flow ('RobotFilingInvalid' -in @($result.errors | ForEach-Object name)) "invalid filing value $bad"
    }
    $reg.robotFiling = @{ growthThresholdPerDay = 0.25 }
    $valid = Test-PqRegistry $reg -ProfileReader { 1 }
    Assert-Flow ($valid.ok -and (Get-PqRobotFilingConfig $reg).shrinkingDailyCap -eq 10) "partial settings $($valid.errors | ConvertTo-Json -Compress)"
    Assert-Flow ('intake.robotThrottle' -cin (Get-PqEventNames)) 'event registered'
    $reg | ConvertTo-Json -Depth 6 | Set-Content "$root/repos.json"
    $paths = Get-PqRepoPaths $repo
    $now = Get-Date
    $today = $now.ToString('yyyy-MM-dd')
    $first = $now.AddDays(-2).ToString('yyyy-MM-dd')
    $old = $now.AddDays(-3).ToString('yyyy-MM-dd')
    @(
        @{id='a';source='robot';created=$today;status='Verified';updated="$today 01:00"}
        @{id='b';source='owner';created=$first;status='Draft';updated=$today}
        @{id='c';source='robot';created=$today;status='Implemented';updated=$today}
        @{id='d';created=$today;status='Draft'}
    ) | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content $paths.Ledger
    @(
        @{id='b';source='robot';created=$today;status='Archived';updated=$today}
        @{id='e';created=$old;status='Archived';updated=$first}
    ) | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content $paths.Archive
    $flow = Get-PqProjectQueueFlow -Paths $paths -Days 3 -Now $now
    Assert-Flow ($flow.created -eq 4 -and $flow.robotCreated -eq 2 -and $flow.finished -eq 3 -and
        $flow.net -eq 1 -and $flow.netPerDay -eq 0.33 -and $flow.state -eq 'growing') 'local boundary, overlap, reopened and same-day tickets'
    $equal = Get-PqProjectQueueFlow -RepoPath $repo -Now $now -Days 3 -GrowthThresholdPerDay (1/3)
    Assert-Flow ($equal.state -eq 'shrinking') 'threshold equality'
    $one = Get-PqProjectQueueFlow -RepoPath $repo -Now $now -Days 1
    Assert-Flow ($one.net -eq 1 -and $one.finished -eq 2) 'one local day'
    $second = Join-Path $root 'second'
    $null = New-Item -ItemType Directory -Force -Path "$second/PLAN"
    @{id='a';created=$old;status='Verified';updated=$today} | ConvertTo-Json -Compress | Set-Content "$second/PLAN/spec-catalog.jsonl"
    $two = @{ repos = $reg.repos + @(@{key='second';path=$second}) }
    $both = Get-PqPortfolioQueueFlow -Registry $two -Days 3 -Now $now
    Assert-Flow ($both.projects.Count -eq 2 -and $both.projects[1].net -eq -1 -and $both.total.created -eq 4 -and
        $both.total.finished -eq 4 -and $both.total.state -eq 'shrinking') 'ids scoped to projects and balanced total'
    $log = Open-PqLog -Writer 'cli' -Run 'flow' -Strict
    try {
        $null = Write-PqEvent -Log $log -Ev 'intake.robotDraft' -D @{capped=$true}
        foreach ($action in 'throttled','exempt','throttled') {
            $null = Write-PqEvent -Log $log -Ev 'intake.robotThrottle' -D @{action=$action}
        }
    }
    finally { Close-PqLog $log }
    $data = (& "$portfolio/pq.ps1" report -Days 3 -Json | Out-String) | ConvertFrom-Json
    Assert-Flow ($data.intake.robotFiled -eq 1 -and $data.intake.capped -eq 1 -and $data.intake.throttled -eq 2 -and
        $data.intake.criticalExempt -eq 1) 'intake actions in JSON'
    Assert-Flow ($data.queueFlow.projects[0].repo -eq 'demo' -and $data.queueFlow.total.netPerDay -eq 0.33 -and
        $data.queueFlow.total.state -eq 'growing') 'project and total in JSON'
    $report = & "$portfolio/pq.ps1" report -Days 3 | Out-String
    Assert-Flow ($report.Contains('robot-filed tickets: 1 (capped 1) throttled 2, critical exempt 1') -and
        $report.Contains('queue flow (created vs finished, last 3 day(s)):') -and
        $report -match 'demo +created +4 +robot +2 +finished +3 +net +\+1 +net/day +\+0.33 +\[growing\]' -and
        $report -match 'total +created +4') 'text intake and queue flow'
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $priorRoot
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
'PASS queue flow and report'
