#requires -Version 7.0
# Tests for canon ticket CANONR-1607 (TASK-FLOW 0.108): ticket `**Agent:**` header parsing, strict provider-lane
# filtering without spillover, pass-over / slot-wait coordination, and pass.launch / runs.jsonl agentLane telemetry.
# Fast: no agent is launched - live counts and prompt checks are stubbed. Touches only a throwaway folder under the
# system temp directory (SZA_PORTFOLIO_ROOT points there while it runs).
#
# Cases:
#   1  Get-SzaAgentLane: single, list, whitespace, dedup, reason suffix, empty/any/none, outside 40-line window
#   2  Windows PowerShell 5.1 loads complexity-grade.ps1 under Set-StrictMode Latest and runs Get-SzaAgentLane
#   3  Get-PqTicketLevelInfo.agentLane: reads lane with or without Complexity, empty when absent or any
#   4  Select-PqAgent: single/multi-lane preserving agentOrder; no spillover on maxParallel, limit, stopped, aboveCeiling, unknown agent
#   5  Test-PqOtherAgentCanTake with -Avoid: sole allowed lane is not blocked; multi-lane yields to other allowed lane
#   6  Test-PqProviderAvailableForCandidate: normal and -RaterDue respect AllowedAgents
#   7  Get-PqNoAgentHold: passOver when non-lane provider is free; wait in place when no other provider is free
#   8  loop.ps1 wiring for AllowedAgents, transient persistence, and pass.launch / runs.jsonl agentLane telemetry
#   9  A declared lane suppresses post-pass score changes and spec writes
#  10  Cross-audit needs a distinct in-lane provider, including when a stronger local route exists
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

$script:live = @{}
function Get-PqAgentLiveCount([Parameter(Mandatory)][string]$Name) { return [int]$script:live[$Name] }
function Get-PqUnifiedAgentLiveCounts {
    param([Parameter(Mandatory)]$Registry, [AllowNull()]$HostSessions = $null)
    $m = @{}
    foreach ($k in @($script:live.Keys)) { $m[$k] = [int]$script:live[$k] }
    return $m
}
function Get-PqAgentPrompt {
    param([Parameter(Mandatory)]$Agent, [Parameter(Mandatory)][string]$RepoPath)
    return @{ ok = $true; template = $null; why = $null }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-lane-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)
$origEnv = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = $scratch
$origCommitReader = Get-Variable -Name PqCommitReader -Scope Global -ValueOnly -ErrorAction Ignore
$global:PqCommitReader = { @{ ok = $true; commitGb = 10.0; limitGb = 96.0; availableGb = 86.0 } }
$failed = 0

function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:live = @{}
    try { & $Body; Write-Host "PASS $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red }
    finally { foreach ($n in @('zai', 'gemini', 'claude')) { $null = Remove-PqAgentHold -Name $n } }
}
function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Get-Why($Pick, [string]$From) {
    return (@($Pick.fallbacks | Where-Object { $_.from -ceq $From }) | ForEach-Object { $_.why }) -join ','
}

$zai = [pscustomobject]@{ name = 'zai'; command = 'claude'; model = 'glm'; effort = 'default'; maxParallel = 2; routes = @([pscustomobject]@{ max = 40 }) }
$gemini = [pscustomobject]@{ name = 'gemini'; command = 'agy'; model = 'neon'; effort = 'default'; maxParallel = 2; routes = @([pscustomobject]@{ max = 70 }) }
$claude = [pscustomobject]@{ name = 'claude'; command = 'claude'; model = 'sonnet'; effort = 'default'; maxParallel = 2; routes = @([pscustomobject]@{ max = 100 }) }
$reg = [pscustomobject]@{ agents = @($zai, $gemini, $claude); agentOrder = @('zai', 'gemini', 'claude') }

try {
    Test-Case '1 Get-SzaAgentLane parser' {
        Assert-Eq ((Get-SzaAgentLane @('# T', '**Agent:** gemini')) -join ',') 'gemini' 'single'
        Assert-Eq ((Get-SzaAgentLane @('# T', '**Agent:** claude, zai , gemini')) -join ',') 'claude,zai,gemini' 'list with whitespace'
        Assert-Eq ((Get-SzaAgentLane @('# T', '**Agent:** gemini, claude, gemini - pin to two')) -join ',') 'gemini,claude' 'dedup and reason suffix'
        Assert-Eq ((Get-SzaAgentLane @('# T', '**Agent:** gemini-plan, claude-api - hyphenated names')) -join ',') 'gemini-plan,claude-api' 'hyphenated names'
        Assert-Eq @(Get-SzaAgentLane @('# T', '**Agent:**')).Count 0 'empty'
        Assert-Eq @(Get-SzaAgentLane @('# T', '**Agent:** any')).Count 0 'any'
        Assert-Eq @(Get-SzaAgentLane @('# T', '**Agent:** NONE - default')).Count 0 'none with reason'
        $padded = @('# T') + (1..42 | ForEach-Object { "line $_" }) + @('**Agent:** claude')
        Assert-Eq @(Get-SzaAgentLane $padded).Count 0 'outside 40-line window'
        Assert-Eq @(Get-SzaAgentLane @('# T', '**Status:** Draft')).Count 0 'no Agent line'
    }

    Test-Case '2 Windows PowerShell 5.1 loads complexity-grade.ps1' {
        $ps5 = (Get-Command powershell.exe -ErrorAction SilentlyContinue)
        if ($null -eq $ps5) { return }
        $cgPath = Join-Path $harness 'spec_catalog/lib/complexity-grade.ps1'
        $cmd = "Set-StrictMode -Version Latest; . '$cgPath'; `$a = Get-SzaAgentLane @('# T', '**Agent:** gemini-plan, claude - reason'); `$b = @(Get-SzaAgentLane @('# T', '**Agent:** any')); Write-Output ((`$a -join ',') + '|' + `$b.Count)"
        $out = & $ps5.Source -NoProfile -NonInteractive -Command $cmd
        Assert-Eq ($LASTEXITCODE) 0 'ps5 exit code'
        Assert-Eq (($out | Select-Object -Last 1).Trim()) 'gemini-plan,claude|0' 'ps5 output'
    }

    Test-Case '3 Get-PqTicketLevelInfo.agentLane' {
        $repo = Join-Path $scratch 'repo-info'
        $planDir = Join-Path $repo 'PLAN'
        $null = [IO.Directory]::CreateDirectory($planDir)
        $spec1 = Join-Path $planDir 'T-0001_lane.md'
        [IO.File]::WriteAllText($spec1, "# T-0001`n**Status:** Draft`n**Complexity:** 35 - small`n**Agent:** claude, gemini - pin`n")
        $spec2 = Join-Path $planDir 'T-0002_nolane.md'
        [IO.File]::WriteAllText($spec2, "# T-0002`n**Status:** Draft`n**Agent:** any`n")
        $snap = [pscustomobject]@{
            root = $repo
            tickets = @{
                'T-0001' = [pscustomobject]@{ id = 'T-0001'; file = 'PLAN/T-0001_lane.md'; formerIds = @() }
                'T-0002' = [pscustomobject]@{ id = 'T-0002'; file = 'PLAN/T-0002_nolane.md'; formerIds = @() }
            }
        }
        $i1 = Get-PqTicketLevelInfo -RepoPath $repo -TicketId 'T-0001' -Snapshot $snap
        Assert-Eq ($i1.agentLane -join ',') 'claude,gemini' 'lane read'
        Assert-Eq $i1.grade 35 'grade preserved'
        $i2 = Get-PqTicketLevelInfo -RepoPath $repo -TicketId 'T-0002' -Snapshot $snap
        Assert-Eq $i2.agentLane.Count 0 'any yields empty lane'
    }

    Test-Case '4 Select-PqAgent strict lane filtering' {
        $p0 = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 30
        Assert-Eq $p0.agent 'zai' 'unchanged default pick'

        $p1 = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 30 -AllowedAgents @('claude')
        Assert-Eq $p1.agent 'claude' 'single lane pick'
        Assert-Eq $p1.fallbacks.Count 0 'no non-lane fallbacks'

        $p2 = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 30 -AllowedAgents @('claude', 'gemini')
        Assert-Eq $p2.agent 'gemini' 'multi-lane preserves agentOrder'

        $script:live['gemini'] = 2
        $pBusy = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 30 -AllowedAgents @('gemini')
        Assert-Eq $pBusy.agent '' 'no spillover on maxParallel'
        Assert-Eq (Get-Why $pBusy 'gemini') 'maxParallel' 'gemini maxParallel'
        $script:live['gemini'] = 0

        $null = Set-PqAgentHold -Name 'gemini' -Pass 'p1' -Source 'test' -Detector 'test' -Until ([DateTimeOffset]::UtcNow.AddMinutes(30))
        $pLim = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 30 -AllowedAgents @('gemini')
        Assert-Eq $pLim.agent '' 'no spillover on limit'
        Assert-Eq (Get-Why $pLim 'gemini') 'limit' 'gemini limit'
        $null = Remove-PqAgentHold -Name 'gemini'

        $pStop = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 30 -Skip @('gemini') -AllowedAgents @('gemini')
        Assert-Eq $pStop.agent '' 'no spillover on stopped'
        Assert-Eq (Get-Why $pStop 'gemini') 'stopped' 'gemini stopped'

        $pCeil = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'hard' -Score 85 -AllowedAgents @('zai')
        Assert-Eq $pCeil.agent '' 'no spillover on aboveCeiling'
        Assert-Eq (Get-Why $pCeil 'zai') 'aboveCeiling' 'zai aboveCeiling'

        $pUnk = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 30 -AllowedAgents @('missing-agent')
        Assert-Eq $pUnk.agent '' 'unknown lane returns null'
        Assert-Eq (Get-Why $pUnk 'missing-agent') 'agentNotInOrder' 'unknown lane why'
        Assert-Eq (@(Get-PqRankingFallbacks $pUnk)).Count 0 'agentNotInOrder excluded from agent.fallback'
        $sum = Get-PqNoAgentSummary -Pick $pUnk -Registry $reg
        if ($sum -notmatch 'missing-agent: not in agentOrder') { throw "summary missing agentNotInOrder: $sum" }
    }

    Test-Case '5 Test-PqOtherAgentCanTake with -Avoid' {
        Assert-Eq (Test-PqOtherAgentCanTake $reg 'gemini' 'light' 30 @('gemini')) $false 'sole lane cannot yield'
        Assert-Eq (Test-PqOtherAgentCanTake $reg 'gemini' 'light' 30 @('gemini', 'claude')) $true 'multi-lane can yield'
        $pAvoid1 = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 30 -Avoid 'gemini' -AllowedAgents @('gemini')
        Assert-Eq $pAvoid1.agent 'gemini' 'sole lane not blocked by Avoid'
        $pAvoid2 = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 30 -Avoid 'gemini' -AllowedAgents @('gemini', 'claude')
        Assert-Eq $pAvoid2.agent 'claude' 'multi-lane yields to other allowed lane'
    }

    Test-Case '6 Test-PqProviderAvailableForCandidate normal and -RaterDue' {
        $script:live['gemini'] = 2
        $snap = Get-PqLiveProviderSnapshot -Registry $reg
        $c1 = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $reg -RepoPath $scratch -Level 'light' -Score 30 -AllowedAgents @('gemini')
        Assert-Eq $c1.ok $false 'busy lane unavailable'
        Assert-Eq $c1.passOver $true 'passOver true when non-lane providers free'

        $cRater = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $reg -RepoPath $scratch -Level 'light' -Score 30 -RaterDue -AllowedAgents @('gemini')
        Assert-Eq $cRater.ok $false 'RaterDue does not spill outside lane'

        $cUnk = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $reg -RepoPath $scratch -Level 'light' -Score 30 -AllowedAgents @('ghost')
        Assert-Eq $cUnk.ok $false 'unknown lane unavailable'
        Assert-Eq $cUnk.why 'agentNotInOrder' 'unknown lane why'
        Assert-Eq $cUnk.passOver $true 'unknown lane passes over when other providers free'
    }

    Test-Case '7 Get-PqNoAgentHold passOver vs wait' {
        $script:live['gemini'] = 2
        $pBusy = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 30 -AllowedAgents @('gemini')
        $h1 = Get-PqNoAgentHold -Pick $pBusy -Registry $reg -AllowedAgents @('gemini')
        Assert-Eq $h1.passOver $true 'passOver when other provider is free'

        $script:live['zai'] = 2
        $script:live['claude'] = 2
        $h2 = Get-PqNoAgentHold -Pick $pBusy -Registry $reg -AllowedAgents @('gemini')
        Assert-Eq $h2.passOver $false 'wait in place when no other provider is free'

        $script:live['zai'] = 0
        $script:live['claude'] = 0
        $h3 = Get-PqNoAgentHold -Pick $pBusy -Registry $reg -AllowedAgents @('gemini') -Skip @('zai', 'claude')
        Assert-Eq $h3.passOver $false 'wait in place when other providers are stopped'
    }

    Test-Case '8 loop.ps1 wiring and agentLane telemetry shape' {
        $loopText = [IO.File]::ReadAllText((Join-Path $pqLib 'loop.ps1'))
        foreach ($needle in @(
            '-AllowedAgents $tAllowed',
            '-AllowedAgents $allowedAgents',
            '-AllowedAgents $trAllowed',
            'Select-PqCrossAuditAgent -Registry $Registry',
            '-AllowedAgents $caAllowed',
            '$allowedAgents -cnotcontains $pick.agent',
            'allowedAgents = $allowedAgents',
            'Get-PqNoAgentHold -Pick $pick -Registry $Registry -AllowedAgents $allowedAgents',
            '$launchD.agentLane = [string[]]@($allowedAgents)',
            '$runRow.agentLane = [string[]]@($allowedAgents)'
        )) {
            if (-not $loopText.Contains($needle)) { throw "loop.ps1 missing expected wiring: $needle" }
        }
        $dWith = [ordered]@{ score = 35 }
        $lane = [string[]]@('gemini', 'claude')
        if ($lane.Count -gt 0) { $dWith.agentLane = [string[]]@($lane) }
        $jWith = $dWith | ConvertTo-Json -Compress
        if ($jWith -notmatch '"agentLane":\["gemini","claude"\]') { throw "unexpected JSON with lane: $jWith" }
        $dWithout = [ordered]@{ score = 35 }
        $emptyLane = [string[]]@()
        if ($emptyLane.Count -gt 0) { $dWithout.agentLane = [string[]]@($emptyLane) }
        $jWithout = $dWithout | ConvertTo-Json -Compress
        if ($jWithout -match 'agentLane') { throw "unexpected agentLane in empty JSON: $jWithout" }
    }

    Test-Case '9 lane prevents automatic escalation' {
        $spec = Join-Path $scratch 'local.md'
        $header = "**Complexity:** 25 - small`n**Agent:** local`n"
        [IO.File]::WriteAllText($spec, $header)
        $info = [pscustomobject]@{ numeric = $true; pinned = $false; grade = 25; spec = $spec; agentLane = @(Get-SzaAgentLane ($header -split "`n")) }
        foreach ($outcome in @('child-failed', 'no-progress', 'ok')) {
            $status = if ($outcome -eq 'ok') { 'Broken' } else { 'Draft' }
            Assert-Eq (Get-PqEscalatedScore $info $outcome $status 20) -1 "skip $outcome / $status"
            Assert-Eq (Invoke-PqTicketEscalation -Registry $reg -Info $info -Outcome $outcome -StatusAfter $status) -1 'skip write'
        }
        Assert-Eq ([IO.File]::ReadAllText($spec)) $header 'header intact'
        $info.agentLane = @()
        Assert-Eq (Get-PqEscalatedScore $info 'no-progress' 'Draft' 20) 45 'ordinary escalation'
    }

    Test-Case '10 cross-audit stays inside the lane' {
        $local = [pscustomobject]@{ name = 'local'; command = 'claude'; model = 'small'; maxParallel = 2
            routes = @([pscustomobject]@{ max = 40; model = 'small' }, [pscustomobject]@{ max = 100; model = 'large' }) }
        $auditReg = @{ agents = @($local, $zai, $gemini); agentOrder = @('zai', 'local', 'gemini')
            crossModelAudit = @{ enabled = $true; allowSameProviderStronger = $true } }
        $argsCa = @{ Registry = $auditReg; RepoPath = $scratch; Score = 25; ImplementerAgent = 'local'
            ImplementerModel = 'small'; ImplementerRouteMax = 40 }
        Assert-Eq (Select-PqCrossAuditAgent @argsCa).agent 'zai' 'unrestricted order'
        $single = Select-PqCrossAuditAgent @argsCa -AllowedAgents @('local')
        Assert-Eq $single.agent $null 'no distinct reviewer'
        Assert-Eq $single.skipReason 'noQualifyingReviewer' 'single lane skips'
        $pair = @('local', 'gemini')
        Assert-Eq (Select-PqCrossAuditAgent @argsCa -AllowedAgents $pair).agent 'gemini' 'only allowed peer'
        $script:live['gemini'] = 2
        $busy = Select-PqCrossAuditAgent @argsCa -AllowedAgents $pair
        Assert-Eq $busy.agent $null 'busy peer cannot spill'
        Assert-Eq $busy.defer $true 'busy peer defers'
        $auditReg.agentOrder = @('local')
        Assert-Eq (Select-PqCrossAuditAgent @argsCa).model 'large' 'unrestricted stronger route'
    }
}
finally {
    $global:PqCommitReader = $origCommitReader
    $env:SZA_PORTFOLIO_ROOT = $origEnv
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
if ($failed -gt 0) { exit 1 }
exit 0
