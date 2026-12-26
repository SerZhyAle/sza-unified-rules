#requires -Version 7.0
# CANONR-1186: the dispatchChurn block of Get-PqReport.
$ErrorActionPreference = 'Stop'
$lib = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness/portfolio/lib'
. (Join-Path $lib 'paths.ps1')
. (Join-Path $lib 'events.ps1')
. (Join-Path $lib 'registry.ps1')
. (Join-Path $lib 'analysis.ps1')

function Assert-Equal($Actual, $Expected, [string]$What) {
    if ($Actual -ne $Expected) { throw "$What`: expected '$Expected', got '$Actual'" }
}
function New-Ev([string]$Name, [int]$Worker, $D = @{}) { [pscustomobject]@{ ev = $Name; worker = $Worker; d = [pscustomobject]$D } }

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-churn-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory((Join-Path $scratch 'run'))
$origEnv = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = $scratch
try {
    # 1: zero launches - no division, empty ratios
    $c = Get-PqDispatchChurn -Events @() -Root $scratch
    Assert-Equal $c.launches 0 'empty launches'
    Assert-Equal $c.ranksPerLaunch $null 'empty ranksPerLaunch'
    Assert-Equal $c.picksPerLaunch $null 'empty picksPerLaunch'
    Assert-Equal $c.rankMsAvg $null 'empty rankMsAvg'
    Assert-Equal $c.Contains('rankCache') $false 'no cache file'

    # 2: silent picks per worker, interleaved; a resource or a launch clears the pick
    $events = @(
        New-Ev 'dispatch.pick' 1
        New-Ev 'dispatch.pick' 2
        New-Ev 'pass.launch' 2
        New-Ev 'rank.result' 2 @{ ms = 10 }      # worker 2 launched: not silent
        New-Ev 'rank.result' 1 @{ ms = 30 }      # worker 1: silent
        New-Ev 'rank.result' 1 @{ ms = 20 }      # counted once
        New-Ev 'dispatch.pick' 3
        New-Ev 'resource.acquire' 3
        New-Ev 'rank.result' 3
        New-Ev 'dispatch.pick' 3
        New-Ev 'rank.result' 1
        New-Ev 'rank.result' 3                   # silent
    )
    $c = Get-PqDispatchChurn -Events $events
    Assert-Equal $c.silentPickReranks 2 'silentPickReranks'
    Assert-Equal $c.ranks 6 'ranks'
    Assert-Equal $c.picks 4 'picks'
    Assert-Equal $c.launches 1 'launches'
    Assert-Equal $c.ranksPerLaunch 6 'ranksPerLaunch'
    Assert-Equal $c.picksPerLaunch 4 'picksPerLaunch'
    Assert-Equal $c.rankMsTotal 60 'rankMsTotal'
    Assert-Equal $c.rankMsAvg 20 'rankMsAvg'

    # 3: collision skips and resource waits
    $c = Get-PqDispatchChurn -Events @(
        New-Ev 'dispatch.skip' 1 @{ why = 'maxWorkers' }
        New-Ev 'dispatch.skip' 2 @{ why = 'leased' }
        New-Ev 'dispatch.skip' 2 @{ why = 'resource' }
        New-Ev 'resource.wait' 2
    )
    Assert-Equal $c.collisionSkips 2 'collisionSkips'
    Assert-Equal $c.resourceWaits 1 'resourceWaits'

    # 4: the report carries the block, read from a real log, with the optional cache stats
    $log = Open-PqLog -Writer 'w1' -Run 'R-churn'
    $null = Write-PqEvent -Log $log -Ev 'rank.result' -Run 'R-churn' -Worker 1 -D ([ordered]@{ ms = 7 })
    $null = Write-PqEvent -Log $log -Ev 'dispatch.pick' -Run 'R-churn' -Worker 1 -D ([ordered]@{})
    $null = Write-PqEvent -Log $log -Ev 'rank.result' -Run 'R-churn' -Worker 1 -D ([ordered]@{ ms = 9 })
    Close-PqLog -Log $log
    $cacheFile = Join-Path $scratch 'run\rank-cache.json'
    [IO.File]::WriteAllText($cacheFile, '{"schemaVersion":1,"stats":{"hits":3,"misses":2,"staleInvalidations":1,"reservations":4}}')
    $c = (Get-PqReport -Root $scratch -Days 1).dispatchChurn
    Assert-Equal $c.silentPickReranks 1 'report silentPickReranks'
    Assert-Equal $c.rankMsTotal 16 'report rankMsTotal'
    Assert-Equal $c.rankCache.hits 3 'cache hits'
    Assert-Equal $c.rankCache.misses 2 'cache misses'
    Assert-Equal $c.rankCache.staleInvalidations 1 'cache staleInvalidations'
    Assert-Equal $c.rankCache.reservations 4 'cache reservations'
    [IO.File]::WriteAllText($cacheFile, '{ torn')
    Assert-Equal (Get-PqDispatchChurn -Events @() -Root $scratch).Contains('rankCache') $false 'torn cache file'

    Write-Host 'pq-dispatch-churn: 4 cases PASS'
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $origEnv
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
exit 0
