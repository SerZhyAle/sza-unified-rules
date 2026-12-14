#requires -Version 7.0
# Tests for canon ticket CANONR-0441 (TASK-FLOW 0.65): longest-waiter-first provider slot queue.
# Fast: uses simulated worker state files under a throwaway SZA_PORTFOLIO_ROOT and fast yield-wait overrides.
#
# Cases:
#   1  nobody waiting: Test-PqShouldYieldSlot returns yield=$false (noSeniorWaiter)
#   2  longest waiter goes first: earliest waitSince wins; equal waitSince tie-breaks by lower slot
#   3  bounded one-shot give-way: AlreadyYielded=$true stops second yield; 15s/5s defaults; early taken & timeout exit
#   4  invalid/inactive waiters ignored: dead pid, assigned ticket, STOP-worker, STOP-agent, STOP, PAUSE, bad waitSince
#   5  multiple free slots vs senior waiters: yields only when seniorCount >= freeSlots
#   6  wait note lifecycle & formatting: overlapping agents preserve waitSince; disjoint resets; assignment clears; ordinals
#   7  CANONR-0362 spillover guard intact: Select-PqAgent spilloverRefused + Get-PqBusyFallbackAgents returns busy agent
param([switch]$KeepScratch)
$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$pqLib = Join-Path $harness 'portfolio/lib'
. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'agents.ps1')
. (Join-Path $pqLib 'stop.ps1')

$script:live = @{}
function Get-PqAgentLiveCount([Parameter(Mandatory)][string]$Name) {
    if ($script:live.ContainsKey($Name)) { return [int]$script:live[$Name] }
    return 0
}
function Get-PqAgentPrompt {
    param([Parameter(Mandatory)]$Agent, [Parameter(Mandatory)][string]$RepoPath)
    return @{ ok = $true; template = $null; why = $null }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-slot-queue-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)
$origEnv = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = $scratch
$failed = 0

function Reset-RunState {
    $runDir = Join-Path $scratch 'run'
    if ([IO.Directory]::Exists($runDir)) { Remove-Item -LiteralPath $runDir -Recurse -Force -ErrorAction SilentlyContinue }
    $null = [IO.Directory]::CreateDirectory($runDir)
    foreach ($f in @([IO.Directory]::GetFiles($scratch, 'STOP*'))) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
    $pause = Join-Path $scratch 'PAUSE'
    if ([IO.File]::Exists($pause)) { Remove-Item -LiteralPath $pause -Force -ErrorAction SilentlyContinue }
}

function Write-FakeWorkerFile {
    param(
        [int]$Slot,
        [int]$ProcId = $PID,
        [string]$StartedAt = '',
        [string]$Repo = '',
        [string]$Ticket = '',
        [string]$Agent = '',
        [string]$WaitAgent = '',
        [string[]]$WaitAgents = @(),
        [string]$WaitSince = ''
    )
    $runDir = Join-Path $scratch 'run'
    if (-not [IO.Directory]::Exists($runDir)) { $null = [IO.Directory]::CreateDirectory($runDir) }
    $sa = if ($StartedAt) { $StartedAt } else { (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o') }
    $now = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $obj = [ordered]@{
        pid = $ProcId
        startedAt = $sa
        repository = $Repo
        ticket = $Ticket
        title = ''
        agent = $Agent
        since = $now
        seen = $now
    }
    if ($WaitAgent -or @($WaitAgents).Count -gt 0) {
        if ($WaitAgent) { $obj.waitAgent = $WaitAgent }
        if (@($WaitAgents).Count -gt 0) { $obj.waitAgents = [string[]]@($WaitAgents) }
        elseif ($WaitAgent) { $obj.waitAgents = [string[]]@($WaitAgent) }
        $obj.waitSince = $WaitSince
    }
    $wf = Join-Path $runDir "worker-$Slot.json"
    [IO.File]::WriteAllText($wf, ($obj | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
}

function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}

function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:live = @{}
    $script:PqSlotYieldMaxMsOverride = 0
    $script:PqSlotYieldStepMsOverride = 0
    Reset-RunState
    try { & $Body; Write-Host "PASS $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red }
}

try {
    Test-Case '1 nobody waiting' {
        $script:live = @{ gemini = 2 }
        $r = Test-PqShouldYieldSlot -Agent 'gemini' -SelfSlot 1 -AgentMax 3
        Assert-Eq $r.yield $false 'yield'
        Assert-Eq $r.reason 'noSeniorWaiter' 'reason'
        Assert-Eq $r.freeSlots 1 'freeSlots'
        Assert-Eq $r.seniorCount 0 'seniorCount'
    }

    Test-Case '2 longest waiter goes first' {
        $t0 = '2026-12-14T01:00:00.000Z'
        $t1 = '2026-12-14T01:00:30.000Z'
        Write-FakeWorkerFile -Slot 2 -WaitAgent 'gemini' -WaitSince $t0
        Write-FakeWorkerFile -Slot 3 -WaitAgent 'gemini' -WaitSince $t1
        Write-FakeWorkerFile -Slot 1
        $script:live = @{ gemini = 2 }

        $waiters = @(Get-PqProviderWaiters -Agent 'gemini')
        Assert-Eq $waiters.Count 2 'waiters count'
        Assert-Eq $waiters[0].slot 2 'first waiter'
        Assert-Eq $waiters[1].slot 3 'second waiter'

        # Worker 1 just finished a pass (no wait note): yields to slot 2
        $y1 = Test-PqShouldYieldSlot -Agent 'gemini' -SelfSlot 1 -AgentMax 3 -SelfWaitSince ''
        Assert-Eq $y1.yield $true 'slot 1 yields'
        Assert-Eq $y1.senior.slot 2 'slot 1 yields to slot 2'

        # Worker 3 waited shorter than slot 2: yields to slot 2
        $y3 = Test-PqShouldYieldSlot -Agent 'gemini' -SelfSlot 3 -AgentMax 3 -SelfWaitSince $t1
        Assert-Eq $y3.yield $true 'slot 3 yields'
        Assert-Eq $y3.senior.slot 2 'slot 3 yields to slot 2'

        # Worker 2 waited longest: does NOT yield
        $y2 = Test-PqShouldYieldSlot -Agent 'gemini' -SelfSlot 2 -AgentMax 3 -SelfWaitSince $t0
        Assert-Eq $y2.yield $false 'slot 2 claims'
        Assert-Eq $y2.reason 'noSeniorWaiter' 'slot 2 reason'

        # Tie-breaker: equal waitSince favors lower slot
        Write-FakeWorkerFile -Slot 4 -WaitAgent 'gemini' -WaitSince $t0
        $y4 = Test-PqShouldYieldSlot -Agent 'gemini' -SelfSlot 4 -AgentMax 3 -SelfWaitSince $t0
        Assert-Eq $y4.yield $true 'slot 4 yields on equal timestamp to slot 2'
        Assert-Eq $y4.senior.slot 2 'tie-breaker senior slot'
        $y2Tie = Test-PqShouldYieldSlot -Agent 'gemini' -SelfSlot 2 -AgentMax 3 -SelfWaitSince $t0
        Assert-Eq $y2Tie.yield $false 'lower slot wins tie'
    }

    Test-Case '3 bounded one-shot give-way' {
        Assert-Eq $script:PqSlotYieldMaxSeconds 15 'default max yield seconds'
        Assert-Eq $script:PqSlotWaitPollSeconds 5 'default wait poll seconds'

        $t0 = '2026-12-14T01:00:00.000Z'
        Write-FakeWorkerFile -Slot 2 -WaitAgent 'gemini' -WaitSince $t0
        $script:live = @{ gemini = 2 }

        $y2nd = Test-PqShouldYieldSlot -Agent 'gemini' -SelfSlot 1 -AgentMax 3 -AlreadyYielded $true
        Assert-Eq $y2nd.yield $false 'AlreadyYielded prevents second yield'
        Assert-Eq $y2nd.reason 'alreadyYielded' 'AlreadyYielded reason'

        # Early exit when senior leaves or takes slot
        $script:PqSlotYieldMaxMsOverride = 400
        $script:PqSlotYieldStepMsOverride = 20
        $script:checks = 0
        $resTaken = Invoke-PqSlotYieldWait -Agent 'gemini' -SelfSlot 1 -SeniorSlot 2 -AgentMax 3 -WaiterCheck {
            $script:checks++
            return ($script:checks -lt 2)
        }
        Assert-Eq $resTaken.ended 'taken' 'early exit when senior takes slot'

        # Timeout exit when senior stays wedged
        $script:PqSlotYieldMaxMsOverride = 90
        $script:PqSlotYieldStepMsOverride = 20
        $resTimeout = Invoke-PqSlotYieldWait -Agent 'gemini' -SelfSlot 1 -SeniorSlot 2 -AgentMax 3 -WaiterCheck { $true }
        Assert-Eq $resTimeout.ended 'timeout' 'timeout when senior stays wedged'

        # Early exit on stop signal
        $script:PqSlotYieldMaxMsOverride = 400
        $resStop = Invoke-PqSlotYieldWait -Agent 'gemini' -SelfSlot 1 -SeniorSlot 2 -AgentMax 3 -StopCheck { $true }
        Assert-Eq $resStop.ended 'stop' 'stop check aborts yield wait'
    }

    Test-Case '4 invalid and inactive waiters ignored' {
        $t0 = '2026-12-14T01:00:00.000Z'
        $t1 = '2026-12-14T01:00:10.000Z'
        $t2 = '2026-12-14T01:00:20.000Z'
        # Dead PID
        Write-FakeWorkerFile -Slot 1 -ProcId 999999 -StartedAt '2020-01-01T00:00:00.0000000Z' -WaitAgent 'gemini' -WaitSince $t0
        # Working on a ticket
        Write-FakeWorkerFile -Slot 2 -Repo 'demo' -Ticket 'DEMO-0001' -Agent 'gemini' -WaitAgent 'gemini' -WaitSince $t0
        # Malformed waitSince
        Write-FakeWorkerFile -Slot 3 -WaitAgent 'gemini' -WaitSince 'not-a-timestamp'
        # Valid live waiters
        Write-FakeWorkerFile -Slot 4 -WaitAgent 'gemini' -WaitSince $t1
        Write-FakeWorkerFile -Slot 5 -WaitAgent 'gemini' -WaitSince $t2

        $w = @(Get-PqProviderWaiters -Agent 'gemini')
        Assert-Eq ((@($w | ForEach-Object { $_.slot })) -join ',') '4,5' 'only live unassigned valid waiters kept'

        # STOP-worker__4 excludes slot 4
        $stopW4 = Join-Path $scratch 'STOP-worker__4'
        [IO.File]::WriteAllText($stopW4, '{"level":"pass"}', [Text.UTF8Encoding]::new($false))
        $wAfterWorkerStop = @(Get-PqProviderWaiters -Agent 'gemini')
        Assert-Eq ((@($wAfterWorkerStop | ForEach-Object { $_.slot })) -join ',') '5' 'STOP-worker excludes slot 4'
        Remove-Item -LiteralPath $stopW4 -Force

        # STOP-agent__gemini excludes all waiters for gemini
        $stopAgent = Join-Path $scratch 'STOP-agent__gemini'
        [IO.File]::WriteAllText($stopAgent, '{"level":"pass"}', [Text.UTF8Encoding]::new($false))
        Assert-Eq (@(Get-PqProviderWaiters -Agent 'gemini').Count) 0 'STOP-agent ignores all'
        Remove-Item -LiteralPath $stopAgent -Force

        # STOP excludes all
        $stopAll = Join-Path $scratch 'STOP'
        [IO.File]::WriteAllText($stopAll, '{"level":"pass"}', [Text.UTF8Encoding]::new($false))
        Assert-Eq (@(Get-PqProviderWaiters -Agent 'gemini').Count) 0 'STOP ignores all'
        Remove-Item -LiteralPath $stopAll -Force

        # PAUSE excludes all
        $pause = Join-Path $scratch 'PAUSE'
        [IO.File]::WriteAllText($pause, '{"by":"cli"}', [Text.UTF8Encoding]::new($false))
        Assert-Eq (@(Get-PqProviderWaiters -Agent 'gemini').Count) 0 'PAUSE ignores all'
        Remove-Item -LiteralPath $pause -Force
    }

    Test-Case '5 multiple free slots vs senior waiters' {
        $t0 = '2026-12-14T01:00:00.000Z'
        $t1 = '2026-12-14T01:00:10.000Z'
        Write-FakeWorkerFile -Slot 2 -WaitAgent 'gemini' -WaitSince $t0
        $script:live = @{ gemini = 1 } # AgentMax=3 => 2 free slots

        $oneSenior = Test-PqShouldYieldSlot -Agent 'gemini' -SelfSlot 1 -AgentMax 3
        Assert-Eq $oneSenior.yield $false '1 senior < 2 free slots: no yield'
        Assert-Eq $oneSenior.seniorCount 1 'seniorCount 1'
        Assert-Eq $oneSenior.freeSlots 2 'freeSlots 2'

        Write-FakeWorkerFile -Slot 3 -WaitAgent 'gemini' -WaitSince $t1
        $twoSeniors = Test-PqShouldYieldSlot -Agent 'gemini' -SelfSlot 1 -AgentMax 3
        Assert-Eq $twoSeniors.yield $true '2 seniors >= 2 free slots: yields'
        Assert-Eq $twoSeniors.senior.slot 2 'yields to earliest senior'
    }

    Test-Case '6 wait note lifecycle and formatting' {
        Set-PqWorkerState -Slot 1
        $s1 = Set-PqWorkerWait -Slot 1 -Agents @('gemini', 'codex') -Since '2026-12-14T01:00:00.000Z'
        Assert-Eq $s1 '2026-12-14T01:00:00.000Z' 'explicit since stored'

        # Overlapping agent preserves waitSince without passing -Since
        $s2 = Set-PqWorkerWait -Slot 1 -Agents @('codex')
        Assert-Eq $s2 '2026-12-14T01:00:00.000Z' 'overlapping provider preserves waitSince'

        # Disjoint provider resets waitSince
        $s3 = Set-PqWorkerWait -Slot 1 -Agents @('zai')
        if ($s3 -ceq '2026-12-14T01:00:00.000Z' -or -not $s3) { throw "disjoint provider should reset waitSince, got '$s3'" }

        # Clear-PqWorkerWait clears note
        Clear-PqWorkerWait -Slot 1
        $stCleared = Read-PqState (Join-Path (Join-Path $scratch 'run') 'worker-1.json')
        Assert-Eq (Get-PqValue $stCleared 'waitAgent' '') '' 'Clear-PqWorkerWait removes waitAgent'
        Assert-Eq (Get-PqValue $stCleared 'waitSince' '') '' 'Clear-PqWorkerWait removes waitSince'

        # Assignment clears wait fields
        $null = Set-PqWorkerWait -Slot 1 -Agents @('gemini') -Since '2026-12-14T01:00:00.000Z'
        Set-PqWorkerState -Slot 1 -Repo 'demo' -Ticket 'DEMO-0001' -Agent 'gemini'
        $stAssigned = Read-PqState (Join-Path (Join-Path $scratch 'run') 'worker-1.json')
        Assert-Eq (Get-PqValue $stAssigned 'waitAgent' '') '' 'assignment clears waitAgent'
        Assert-Eq (Get-PqValue $stAssigned 'ticket' '') 'DEMO-0001' 'assignment sets ticket'

        # Formatting & positions
        Assert-Eq (Format-PqSlotWaitLine -Agent 'gemini' -Position 1) 'waiting for a gemini slot, first in line (checking every 5 s)' 'pos 1'
        Assert-Eq (Format-PqSlotWaitLine -Agent 'gemini' -Position 2) 'waiting for a gemini slot, second in line (checking every 5 s)' 'pos 2'
        Assert-Eq (Format-PqSlotWaitLine -Agent 'gemini' -Position 3) 'waiting for a gemini slot, third in line (checking every 5 s)' 'pos 3'
        Assert-Eq (Format-PqSlotWaitLine -RepoKey 'canon' -TicketId 'CANONR-0441' -Agent 'gemini' -Position 4) 'ticket canon:CANONR-0441 - waiting for a gemini slot, 4th in line (checking every 5 s)' 'pos 4 with ticket'
        Assert-Eq (Format-PqWaitOrdinal 11) '11th' '11th'
        Assert-Eq (Format-PqWaitOrdinal 21) '21st' '21st'

        # Get-PqWorkerFiles exposes additive waitAgent and waitSince
        $null = Set-PqWorkerWait -Slot 2 -Agents @('gemini') -Since '2026-12-14T01:05:00.000Z'
        $wf2 = @(Get-PqWorkerFiles | Where-Object { $_.slot -eq 2 })[0]
        Assert-Eq $wf2.waitAgent 'gemini' 'Get-PqWorkerFiles waitAgent'
        Assert-Eq $wf2.waitSince '2026-12-14T01:05:00.000Z' 'Get-PqWorkerFiles waitSince'
    }

    Test-Case '7 CANONR-0362 spillover guard intact' {
        $gemini = [pscustomobject]@{ name = 'gemini'; command = 'agy'; model = 'neon'; effort = 'default'; maxParallel = 3 }
        $claude = [pscustomobject]@{ name = 'claude'; command = 'claude'; maxParallel = 5; spilloverFromMaxParallel = $false; modelByComplexity = [pscustomobject]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' } }
        $reg = [pscustomobject]@{ agents = @($gemini, $claude); agentOrder = @('gemini', 'claude') }
        $script:live = @{ gemini = 3 }
        $pick = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'hard' -Score 8
        Assert-Eq $pick.agent $null 'claude still refused behind full gemini'
        Assert-Eq ((Get-PqBusyFallbackAgents $pick) -join ',') 'gemini' 'Get-PqBusyFallbackAgents extracts busy gemini'
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $origEnv
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}
if ($failed -gt 0) { Write-Host "$failed case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'all cases passed' -ForegroundColor Green
exit 0
