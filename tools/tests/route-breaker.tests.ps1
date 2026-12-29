#requires -Version 7.0
# Tests for canon ticket CANONR-0672 (TASK-FLOW 0.75 section 51): the route breaker of one agent and model. Fast: no
# model is called. Touches only a throwaway folder under the system temp directory (SZA_PORTFOLIO_ROOT points there
# while it runs).
#
# Cases: 1 trip by no-progress; 2 trip by self-yield; 3 no trip on limit, ceiling and resource outcomes; 4 the probe
# reopens a route, a bad probe holds it again, -NoProbe; 5 settings; 6 Select-PqAgent skips a held route, hands out one
# probe, and waits as before; 7 no grade raise inside a tripped window, one trip row; 8 a score that differs from the
# spec header is refused and the old score field is gone; 9 a state continued with appended rows equals a replay of the
# whole file (CANONR-1470); 10 the routes saved between processes equal the same replay (CANONR-1479).
$ErrorActionPreference = 'Stop'
$pqLib = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness/portfolio/lib'
foreach ($lib in @('paths', 'events', 'registry', 'loop', 'ledger-watch', 'agents')) { . (Join-Path $pqLib "$lib.ps1") }

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-breaker-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)
$origEnv = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = $scratch
$failed = 0
function Test-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; Write-Host "PASS $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red }
}
function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}

# Run rows of one route, one a minute, the last one finishing at $End.
function New-Rows([string[]]$Outcomes, [datetime]$End, [string]$Agent = 'codex', [string]$Model = 'luna') {
    $i = 0
    foreach ($o in $Outcomes) {
        $i++
        [pscustomobject]@{ agent = $Agent; model = $Model; outcome = $o; seconds = 30; minutes = 0.5
            finishedAt = $End.AddMinutes($i - $Outcomes.Count).ToString('yyyy-MM-ddTHH:mm:ss') }
    }
}
$t0 = [datetime]'2026-12-20T10:00:00'
$s = Get-PqBreakerSettings $null

try {
    Test-Case '1 trip by no-progress' {
        $r = Invoke-PqBreakerReplay -Rows (New-Rows (@('ok') * 13 + @('no-progress') * 7) $t0) -Settings $s
        Assert-Eq $r.trips.Count 1 'trips'
        Assert-Eq $r.trips[0].why 'no-progress 7 of 20' 'why'
        Assert-Eq $r.trips[0].until $t0.AddHours(6) 'until'
        $r = Invoke-PqBreakerReplay -Rows (New-Rows (@('ok') * 14 + @('no-progress') * 6) $t0) -Settings $s
        Assert-Eq $r.trips.Count 0 '6 of 20'
        $r = Invoke-PqBreakerReplay -Rows (New-Rows (@('no-progress') * 19) $t0) -Settings $s
        Assert-Eq $r.trips.Count 0 'a window not full'
    }

    Test-Case '2 trip by self-yield' {
        $r = Invoke-PqBreakerReplay -Rows (New-Rows (@('ok') * 10 + @('self-yield') * 10) $t0) -Settings $s
        Assert-Eq $r.trips[0].why 'self-yield 10 of 20' 'why'
        $r = Invoke-PqBreakerReplay -Rows (New-Rows (@('ok') * 11 + @('self-yield') * 9) $t0) -Settings $s
        Assert-Eq $r.trips.Count 0 '9 of 20'
    }

    Test-Case '3 limit hits are not judged' {
        $rows = New-Rows (@('limit-hit', 'ceiling-hit', 'provider-error', 'killed', 'timeout', 'orphaned') * 10) $t0
        Assert-Eq (Invoke-PqBreakerReplay -Rows $rows -Settings $s).trips.Count 0 'trips'
    }

    Test-Case '4 probe reopens' {
        $trip = @(New-Rows (@('no-progress') * 20) $t0)
        $good = $trip + @(New-Rows @('ok') $t0.AddHours(7)) + @(New-Rows (@('no-progress') * 6) $t0.AddHours(8))
        $r = Invoke-PqBreakerReplay -Rows $good -Settings $s
        Assert-Eq $r.trips.Count 1 'a good probe opens with an empty window'
        Assert-Eq $r.routes['codex|luna'].probing $false 'probing'
        $bad = $trip + @(New-Rows @('no-progress') $t0.AddHours(7))
        $r = Invoke-PqBreakerReplay -Rows $bad -Settings $s
        Assert-Eq $r.trips[-1].why 'probe no-progress' 'a bad probe'
        Assert-Eq $r.trips[-1].until $t0.AddHours(13) 'held again'
        Assert-Eq (Invoke-PqBreakerReplay -Rows $bad -Settings $s -NoProbe).trips.Count 1 '-NoProbe'
        $r = Invoke-PqBreakerReplay -Rows ($trip + @(New-Rows @('ok', 'ok') $t0.AddHours(1))) -Settings $s
        Assert-Eq "$($r.held)/$($r.heldMinutes)" '2/1' 'passes held back'
    }

    Test-Case '5 settings' {
        $c = Get-PqBreakerSettings ([pscustomobject]@{ routeBreaker = [pscustomobject]@{ window = 4; noProgressShare = 0.5; holdHours = 1; selfYieldShare = 7 } })
        Assert-Eq "$($c.window)/$($c.noProgressShare)/$($c.holdHours)/$($c.selfYieldShare)" '4/0.5/1/0.5' 'read, a bad value kept default'
        Assert-Eq (Invoke-PqBreakerReplay -Rows (New-Rows @('ok', 'ok', 'no-progress', 'no-progress') $t0) -Settings $c).trips.Count 1 'window 4'
    }

    Test-Case '5b reversed input replays in time order' {
        $c = Get-PqBreakerSettings ([pscustomobject]@{ routeBreaker = [pscustomobject]@{ window = 4; noProgressShare = 0.5; selfYieldShare = 0.5; holdHours = 1.0 } })
        $row = { param($o, $at) [pscustomobject]@{ agent = 'codex'; model = 'luna'; outcome = $o; seconds = 30; minutes = 0.5; finishedAt = $at.ToString('yyyy-MM-ddTHH:mm:ss') } }
        $rows = @(
            (& $row 'ok' $t0.AddHours(2)), (& $row 'ok' $t0.AddMinutes(40)), (& $row 'no-progress' $t0.AddMinutes(10)),
            (& $row 'no-progress' $t0.AddMinutes(9)), (& $row 'ok' $t0.AddMinutes(8)), (& $row 'ok' $t0.AddMinutes(7)))
        $r = Invoke-PqBreakerReplay -Rows $rows -Settings $c
        Assert-Eq $r.trips.Count 1 'trips'
        Assert-Eq $r.trips[0].at $t0.AddMinutes(10) 'tripped at the chronological 10:10 row'
        Assert-Eq $r.held 1 'the 12:00 row is held'
    }

    $codex = [pscustomobject]@{ name = 'codex'; command = 'codex'; model = 'terra'; maxParallel = 2; routes = @([pscustomobject]@{ max = 100; model = 'luna' }) }
    $zai = [pscustomobject]@{ name = 'zai'; command = 'claude'; model = 'glm'; maxParallel = 2 }
    $reg = [pscustomobject]@{ agents = @($codex, $zai); agentOrder = @('codex', 'zai') }
    $runs = Join-Path $scratch 'runs.jsonl'
    function Set-Runs($Rows) { [IO.File]::WriteAllText($runs, ((@($Rows) | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n") }

    Test-Case '6 Select-PqAgent' {
        Set-Runs (New-Rows (@('no-progress') * 20) (Get-Date))
        $p = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 10
        Assert-Eq $p.agent 'zai' 'a held route is skipped'
        Assert-Eq $p.fallbacks[0].why 'routeBreaker' 'why'
        $only = [pscustomobject]@{ agents = @($codex); agentOrder = @('codex') }
        $p = Select-PqAgent -Registry $only -RepoPath $scratch -Level 'light' -Score 10
        Assert-Eq $p.agent '' 'every route tripped'
        Assert-Eq (Get-PqNoAgentHold -Pick $p -Registry $only).passOver $false 'the worker waits'
        if ((Get-PqNoAgentSummary -Pick $p -Registry $only) -notmatch 'route luna tripped, back at') { throw 'summary' }
        Set-Runs (New-Rows (@('no-progress') * 20) (Get-Date).AddHours(-7))
        $p = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 10
        Assert-Eq "$($p.agent)/$($p.routeProbe)" 'codex/True' 'the probe'
        Assert-Eq (Get-PqPassAgentMax $p) 1 'one probe at a time'
    }

    Test-Case '7 grade not raised, one trip row' {
        $now = (Get-Date).Date.AddHours(12)
        $rows = @(New-Rows (@('no-progress') * 20) $now)
        Set-Runs $rows
        $route = (Get-PqBreakerState -Registry $reg -Root $scratch -Now $now)['codex|luna']
        Assert-Eq (Test-PqRouteFault $route 'no-progress') $true 'inside the window'
        Assert-Eq (Test-PqRouteFault $route 'child-failed') $false 'another failure'
        Assert-Eq (Test-PqRouteFault $null 'no-progress') $false 'an open route'
        Assert-Eq (Test-PqTripRow $route $rows[-1]) $true 'the tripping row'
        Assert-Eq (Test-PqTripRow $route $rows[-2]) $false 'an earlier row'
        $loop = [IO.File]::ReadAllText((Join-Path $pqLib 'loop.ps1'))
        if ($loop -notmatch 'if \(\$routeFault\) \{ throw') { throw 'the loop does not gate the escalation' }
    }

    Test-Case '9 appended rows continue the state' {
        $now = (Get-Date).Date.AddHours(12)
        function Add-Runs($Rows) { [IO.File]::AppendAllText($runs, ((@($Rows) | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n") }
        function Get-Text($State) { (@($State.GetEnumerator() | Sort-Object Key | ForEach-Object { $v = $_.Value; "$($_.Key) $($v.why) $($v.until.ToString('s')) $($v.tripAt.ToString('s')) $($v.held)/$($v.probe)" })) -join ';' }
        function Assert-AsFull([string]$What, [bool]$Continued) {
            $routes = $script:PqBreakerCache.routes
            $live = Get-Text (Get-PqBreakerState -Registry $reg -Root $scratch -Now $now)
            Assert-Eq ([object]::ReferenceEquals($routes, $script:PqBreakerCache.routes)) $Continued "$What - continued"
            $kept = $script:PqBreakerCache
            $script:PqBreakerCache = $null
            Assert-Eq $live (Get-Text (Get-PqBreakerState -Registry $reg -Root $scratch -Now $now)) $What
            $script:PqBreakerCache = $kept
        }
        Set-Runs (New-Rows (@('no-progress') * 19) $now.AddHours(-2))
        $script:PqBreakerCache = $null
        Assert-Eq (Get-PqBreakerState -Registry $reg -Root $scratch -Now $now).Count 0 'a window not full'
        Add-Runs (New-Rows @('no-progress') $now.AddHours(-1))
        Assert-AsFull 'the appended row trips' $true
        Add-Runs (New-Rows @('ok') $now.AddMinutes(-90) 'zai' 'glm')
        Assert-AsFull 'an older row of another route' $true
        $now = $now.AddMinutes(-10)
        Add-Runs (New-Rows @('ok') $now.AddMinutes(-20) 'zai' 'glm')
        Assert-AsFull 'a -Now taken a little earlier' $true
        Add-Runs (New-Rows @('ok') $now.AddHours(-3))
        Assert-AsFull 'an older row of the same route' $false
        [IO.File]::AppendAllText($runs, (@(New-Rows @('ok') $now)[0] | ConvertTo-Json -Compress))
        Assert-AsFull 'a row without its line break' $false
        [IO.File]::AppendAllText($runs, "`n")
        Assert-AsFull 'the line break arrives' $false
        $now = $now.AddHours(2)
        Add-Runs (New-Rows @('ok') $now)
        Assert-AsFull 'the kept rows lag the lookback' $false
    }

    Test-Case '10 routes saved between processes' {
        $now = (Get-Date).Date.AddHours(12)
        function Add-Runs($Rows) { [IO.File]::AppendAllText($runs, ((@($Rows) | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n") }
        function Get-Text($State) { (@($State.GetEnumerator() | Sort-Object Key | ForEach-Object { $v = $_.Value; "$($_.Key) $($v.why) $($v.until.ToString('s')) $($v.tripAt.ToString('s')) $($v.held)/$($v.probe)" })) -join ';' }
        # A new process each call: no kept state in memory. $FromDisk says whether the saved routes were continued.
        function Assert-Saved([string]$What, [bool]$FromDisk) {
            $script:PqBreakerCache = $null
            $saved = Get-Text (Get-PqBreakerState -Registry $reg -Root $scratch -Now $now -Persist)
            Assert-Eq ($null -eq $script:PqBreakerCache.runs) $FromDisk "$What - from disk"
            $script:PqBreakerCache = $null
            Assert-Eq $saved (Get-Text (Get-PqBreakerState -Registry $reg -Root $scratch -Now $now)) $What
        }
        Set-Runs (New-Rows (@('no-progress') * 19) $now.AddHours(-2))
        Assert-Saved 'the first call replays the file' $false
        Assert-Saved 'an unchanged file' $true
        Add-Runs (New-Rows @('no-progress') $now.AddHours(-1))
        Assert-Saved 'the appended row trips' $true
        Assert-Saved 'the saved trip' $true
        Add-Runs (New-Rows @('ok') $now.AddHours(-3))
        Assert-Saved 'an older row of the same route' $false
        Set-Runs (New-Rows (@('ok') * 25) $now)
        Assert-Saved 'a rewritten file' $false
        $now = $now.AddHours(2)
        Assert-Saved 'the saved rows lag the lookback' $false
    }

    Test-Case '8 score against the header' {
        Assert-Eq (Test-PqPickScore @{ grade = 45 } @{ score = 4 }) $false 'old scale'
        Assert-Eq (Test-PqPickScore @{ grade = 45 } @{ score = 45 }) $true 'equal'
        Assert-Eq (Test-PqPickScore @{ grade = -1 } @{ score = 50 }) $true 'no grade'
        $plan = Join-Path $scratch 'PLAN'
        $null = [IO.Directory]::CreateDirectory($plan)
        $info = Get-PqTicketLevelInfo -RepoPath $scratch -TicketId 'NONE-0001'
        if ($null -ne $info.PSObject.Properties['score']) { throw 'the old score field is still filled' }
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $origEnv
    Remove-Item -LiteralPath (Get-PqBreakerDiskPath $scratch) -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failed) { Write-Host "$failed case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'all cases passed'
exit 0
