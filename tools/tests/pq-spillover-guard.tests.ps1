#requires -Version 7.0
# Tests for canon ticket CANONR-0362 (TASK-FLOW 0.57): an agent whose spillover flag is false is passed over while an
# agent before it in agentOrder is at its maxParallel and would otherwise take the ticket, and the ticket then waits for
# that agent. Fast: no agent is launched - the live count and the pipeline-form test are replaced by stubs after the
# libraries load. Touches only a throwaway portfolio root under the system temp directory (SZA_PORTFOLIO_ROOT points
# there while it runs), where the limit hold of case 4 is written.
#
# Cases:
#   1  registry: costTier and spilloverFromMaxParallel refused when malformed, accepted when valid
#   2  the flag: explicit true or false wins, metered defaults to false, any other tier or none to true
#   3  the guard: a busy gemini refuses claude for a grade only claude reaches; a lower grade goes to gemini-claude
#   4  a limit hands on: a held gemini lets claude take the ticket
#   5  an owner stop hands on: a stopped gemini lets claude take the ticket
#   6  a busy agent that could not take the ticket refuses nothing: above its ceiling, or with no pipeline form
#   7  metered by default: claude-api without a flag is refused behind a busy agent, taken behind a held one
#   8  the wait: a refused ticket waits in place; with an agent free for other work it is passed over
#   9  the records: the summary line names the busy agent, the ranking writes spilloverRefused once per ranking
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

# Stubs: the live passes of each agent and the agents with no pipeline form in the repository.
$script:live = @{}
$script:noForm = @()
function Get-PqAgentLiveCount([Parameter(Mandatory)][string]$Name) { return [int]$script:live[$Name] }
function Get-PqAgentPrompt {
    param([Parameter(Mandatory)]$Agent, [Parameter(Mandatory)][string]$RepoPath)
    if ($script:noForm -ccontains [string]$Agent.name) { return @{ ok = $false; template = $null; why = 'noPipelineForm' } }
    return @{ ok = $true; template = $null; why = $null }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-spill-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)
$origEnv = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = $scratch
$failed = 0
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:live = @{}
    $script:noForm = @()
    try { & $Body; Write-Host "PASS $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red }
    finally { foreach ($n in @('gemini', 'claude', 'claude-api')) { $null = Remove-PqAgentHold -Name $n } }
}
function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Get-Why($Pick, [string]$From) { return (@($Pick.fallbacks | Where-Object { $_.from -ceq $From }) | ForEach-Object { $_.why }) -join ',' }

$zai = [pscustomobject]@{ name = 'zai'; command = 'claude'; model = 'glm'; effort = 'default'; maxParallel = 2; routes = @([pscustomobject]@{ max = 4 }) }
$gemini = [pscustomobject]@{ name = 'gemini'; command = 'agy'; model = 'neon'; effort = 'default'; maxParallel = 3 }
$gemCl = [pscustomobject]@{ name = 'gemini-claude'; command = 'agy'; model = 'sonnet'; effort = 'default'; maxParallel = 2; routes = @([pscustomobject]@{ max = 7 }) }
$claude = [pscustomobject]@{ name = 'claude'; command = 'claude'; maxParallel = 5; spilloverFromMaxParallel = $false
    modelByComplexity = [pscustomobject]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' } }
$api = [pscustomobject]@{ name = 'claude-api'; command = 'claude'; model = 'sonnet'; effort = 'high'; maxParallel = 2; costTier = 'metered' }
$reg = [pscustomobject]@{ agents = @($zai, $gemini, $gemCl, $claude, $api); agentOrder = @('zai', 'gemini', 'gemini-claude', 'claude') }

try {
    Test-Case '1 registry' {
        $base = [ordered]@{ schemaVersion = '1.0'; repos = @(); agentOrder = @('gemini', 'claude-api'); agents = @($gemini, $api) }
        $ok = Test-PqRegistry -Registry ([pscustomobject]$base)
        $codes = (@($ok.errors) | ForEach-Object { $_.name }) -join ' '
        if ($codes -match 'AgentCostTierInvalid|AgentSpilloverInvalid') { throw "valid keys refused: $codes" }
        $badTier = [pscustomobject]@{ name = 'x'; command = 'c'; model = 'm'; effort = 'e'; costTier = 'cheap' }
        $badFlag = [pscustomobject]@{ name = 'y'; command = 'c'; model = 'm'; effort = 'e'; spilloverFromMaxParallel = 'no' }
        $badCase = [pscustomobject]@{ name = 'z'; command = 'c'; model = 'm'; effort = 'e'; costTier = 'Metered'; spilloverFromMaxParallel = 0 }
        $res = Test-PqRegistry -Registry ([pscustomobject][ordered]@{ schemaVersion = '1.0'; repos = @(); agentOrder = @('x'); agents = @($badTier, $badFlag, $badCase) })
        $all = (@($res.errors) | ForEach-Object { "$($_.name)@$($_.where)" }) -join ' '
        foreach ($need in @('AgentCostTierInvalid@agents[0].costTier', 'AgentSpilloverInvalid@agents[1].spilloverFromMaxParallel', 'AgentCostTierInvalid@agents[2].costTier', 'AgentSpilloverInvalid@agents[2].spilloverFromMaxParallel')) {
            if (-not $all.Contains($need)) { throw "missing $need in $all" }
        }
        $fromJson = '{"name":"j","command":"c","model":"m","effort":"e","costTier":"flat","spilloverFromMaxParallel":false}' | ConvertFrom-Json
        $res = Test-PqRegistry -Registry ([pscustomobject][ordered]@{ schemaVersion = '1.0'; repos = @(); agentOrder = @('j'); agents = @($fromJson) })
        if ((@($res.errors) | ForEach-Object { $_.name }) -join ' ' -match 'AgentCostTierInvalid|AgentSpilloverInvalid') { throw 'a JSON boolean and a known tier were refused' }
    }

    Test-Case '2 the flag' {
        Assert-Eq (Get-PqAgentSpillover $gemini) $true 'no tier, no flag'
        Assert-Eq (Get-PqAgentSpillover $claude) $false 'explicit false'
        Assert-Eq (Get-PqAgentSpillover $api) $false 'metered default'
        Assert-Eq (Get-PqAgentSpillover ([pscustomobject]@{ name = 'a'; costTier = 'metered'; spilloverFromMaxParallel = $true })) $true 'explicit true beats metered'
        Assert-Eq (Get-PqAgentSpillover ([pscustomobject]@{ name = 'b'; costTier = 'subscription' })) $true 'subscription default'
        Assert-Eq (Get-PqAgentSpillover ([pscustomobject]@{ name = 'c'; costTier = 'flat' })) $true 'flat default'
    }

    Test-Case '3 the guard' {
        $script:live = @{ gemini = 3 }
        $p = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'hard' -Score 8
        Assert-Eq $p.agent $null 'grade 8 with gemini full takes no agent'
        Assert-Eq (Get-Why $p 'gemini') 'maxParallel' 'gemini'
        Assert-Eq (Get-Why $p 'gemini-claude') 'aboveCeiling' 'gemini-claude'
        Assert-Eq (Get-Why $p 'claude') 'spilloverRefused' 'claude'
        Assert-Eq (@(($p.fallbacks | Where-Object { $_.from -ceq 'claude' }).behind) -join ',') 'gemini' 'behind'
        $p = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'hard' -Score 7
        Assert-Eq $p.agent 'gemini-claude' 'grade 7 goes to gemini-claude, which carries no flag'
        $script:live = @{ gemini = 2 }
        $p = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'hard' -Score 8
        Assert-Eq $p.agent 'gemini' 'a free slot of gemini takes it'
        $script:live = @{}
        $p = Select-PqAgent -Registry ([pscustomobject]@{ agents = @($claude); agentOrder = @('claude') }) -RepoPath $scratch -Level 'hard' -Score 8
        Assert-Eq $p.agent 'claude' 'claude alone in the order is never refused'
    }

    Test-Case '4 a limit hands on' {
        $until = [DateTimeOffset]::UtcNow.AddHours(2).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        Set-PqAgentHold -Name 'gemini' -Source 'log' -Detector 'proven' -Until $until
        $p = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'hard' -Score 8
        Assert-Eq $p.agent 'claude' 'held gemini'
        Assert-Eq (Get-Why $p 'gemini') 'limit' 'gemini why'
    }

    Test-Case '4a a busy agent before a held one still refuses' {
        $until = [DateTimeOffset]::UtcNow.AddHours(2).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        Set-PqAgentHold -Name 'gemini' -Source 'log' -Detector 'proven' -Until $until
        $script:live = @{ zai = 2 }
        $p = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 2
        # zai is full and would take grade 2; gemini is spent; gemini-claude takes it before claude is asked.
        Assert-Eq $p.agent 'gemini-claude' 'gemini-claude has no flag'
        $script:live = @{ zai = 2; 'gemini-claude' = 2 }
        $p = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'light' -Score 2
        Assert-Eq $p.agent $null 'zai busy for grade 2 refuses claude'
        Assert-Eq (@(($p.fallbacks | Where-Object { $_.from -ceq 'claude' }).behind) -join ',') 'zai,gemini-claude' 'both busy agents named'
    }

    Test-Case '5 an owner stop hands on' {
        $p = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'hard' -Score 8 -Skip @('gemini')
        Assert-Eq $p.agent 'claude' 'stopped gemini'
        Assert-Eq (Get-Why $p 'gemini') 'stopped' 'gemini why'
    }

    Test-Case '6 a busy agent that could not take the ticket refuses nothing' {
        $script:live = @{ zai = 2 }
        $p = Select-PqAgent -Registry ([pscustomobject]@{ agents = @($zai, $claude); agentOrder = @('zai', 'claude') }) -RepoPath $scratch -Level 'hard' -Score 8
        Assert-Eq $p.agent 'claude' 'zai full but above its ceiling'
        Assert-Eq (Get-Why $p 'zai') 'aboveCeiling' 'zai why'
        $script:live = @{ gemini = 3 }
        $script:noForm = @('gemini')
        $p = Select-PqAgent -Registry ([pscustomobject]@{ agents = @($gemini, $claude); agentOrder = @('gemini', 'claude') }) -RepoPath $scratch -Level 'hard' -Score 8
        Assert-Eq $p.agent 'claude' 'gemini full with no pipeline form'
        Assert-Eq (Get-Why $p 'gemini') 'noPipelineForm' 'recorded by its form, never maxParallel'
    }

    Test-Case '7 metered by default' {
        $order = [pscustomobject]@{ agents = @($gemini, $api); agentOrder = @('gemini', 'claude-api') }
        $script:live = @{ gemini = 3 }
        $p = Select-PqAgent -Registry $order -RepoPath $scratch -Level 'medium' -Score 5
        Assert-Eq $p.agent $null 'metered claude-api behind a full gemini'
        Assert-Eq (Get-Why $p 'claude-api') 'spilloverRefused' 'claude-api why'
        $script:live = @{}
        $until = [DateTimeOffset]::UtcNow.AddHours(2).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        Set-PqAgentHold -Name 'gemini' -Source 'log' -Detector 'proven' -Until $until
        $p = Select-PqAgent -Registry $order -RepoPath $scratch -Level 'medium' -Score 5
        Assert-Eq $p.agent 'claude-api' 'metered claude-api behind a spent gemini'
    }

    Test-Case '8 the wait' {
        $script:live = @{ gemini = 3 }
        $order = [pscustomobject]@{ agents = @($gemini, $claude); agentOrder = @('gemini', 'claude') }
        $p = Select-PqAgent -Registry $order -RepoPath $scratch -Level 'hard' -Score 8
        $now = [DateTimeOffset]::UtcNow
        $h = Get-PqNoAgentHold -Pick $p -Registry $order -Now $now
        Assert-Eq $h.passOver $false 'refused ticket waits in place'
        $p = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'hard' -Score 8
        $h = Get-PqNoAgentHold -Pick $p -Registry $reg -Now $now
        Assert-Eq $h.passOver $true 'zai and gemini-claude are free for other work, so the ticket is passed over'
        if ($h.until -lt $now.UtcDateTime.AddSeconds(59) -or $h.until -gt $now.UtcDateTime.AddSeconds(61)) { throw "short wait expected 60 s, got $($h.until)" }
    }

    Test-Case '9 the records' {
        $script:live = @{ gemini = 3 }
        $p = Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'hard' -Score 8
        $line = Get-PqNoAgentSummary -Pick $p -Registry $reg
        if (-not $line.Contains('claude: no spillover while gemini at maxParallel')) { throw "summary: $line" }
        Assert-Eq (Test-PqFallbackWhy 'spilloverRefused') $true 'vocabulary'
        Assert-Eq ((@(Get-PqRankingFallbacks $p) | ForEach-Object { $_.why }) -join ',') 'aboveCeiling,maxParallel,aboveCeiling,spilloverRefused' 'per-ranking events'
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
