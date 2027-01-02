#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-1612: local LLM committed-memory launch guard - verdict, selection, snapshot, status, and cross-audit.

.DESCRIPTION
    Uses a scratch SZA_PORTFOLIO_ROOT and global test overrides ($global:PqCommitReader,
    $global:PqLocalLlmStatePath, $global:PqLocalServerProbe) so it never depends on live host
    memory or ~/.sza/local-llm. Cases:

      1. Non-local records bypass the guard; unreadable host commit fails open.
      2. Cold/unloaded server blocks above 60 GB (memory-high) and allows at <= 60 GB.
      3. Warm server with loaded model allows at 71 GB and blocks at 73 GB (memory-near-stop above 72 GB).
      4. Custom thresholds from state.json override the defaults.
      5. Select-PqAgent falls back cleanly to the next provider even when spillover is refused.
      6. Get-PqLiveProviderSnapshot + Test-PqProviderAvailableForCandidate match Select-PqAgent.
      7. Get-PqNoAgentSummary and Get-PqNoAgentHold handle localMemory (pass-over vs lane-pinned wait).
      8. Get-PqProviderStatus exposes additive localMemoryHold and localMemory on provider and pool rows.
      9. Select-PqCrossAuditAgent skips local when memory-held (Preference 1 and Preference 2).
     10. Agents, status and brief show the same memory decision and recover when pressure clears.
#>
$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$pqLib = Join-Path $harness 'portfolio/lib'

. (Join-Path $harness 'batch/_limit-hold.ps1')
. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'agents.ps1')
. (Join-Path $pqLib 'cross-audit.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-local-memory-' + [guid]::NewGuid().ToString('N'))
$project = Join-Path $scratch 'project'
$null = [IO.Directory]::CreateDirectory($project)
$origPortfolio = $env:SZA_PORTFOLIO_ROOT
$origCommitEnv = $env:SZA_PQ_COMMIT_GB
$origStateEnv = $env:SZA_LOCAL_LLM_STATE
$env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
$null = [IO.Directory]::CreateDirectory((Join-Path $env:SZA_PORTFOLIO_ROOT 'run'))
$env:SZA_PQ_COMMIT_GB = $null
$env:SZA_LOCAL_LLM_STATE = $null

$script:case = 0
function Check([bool]$Cond, [string]$What) { if (-not $Cond) { throw "case $($script:case): $What" } }
function Case([string]$Name) { $script:case++; Write-Host "Case $($script:case): $Name.." -NoNewline }

function Set-TestMemory([bool]$Ok, [double]$CommitGb) {
    $global:PqCommitReader = {
        [ordered]@{ ok = $Ok; commitGb = $CommitGb; limitGb = 96.0; availableGb = [Math]::Max(0.0, 96.0 - $CommitGb) }
    }.GetNewClosure()
}

function Set-TestServer([bool]$Live, [bool]$Loaded) {
    $global:PqLocalServerProbe = {
        param($Doc)
        [ordered]@{ serverLive = $Live; modelLoaded = $Loaded }
    }.GetNewClosure()
}

try {
    $statePath = Join-Path $scratch 'state.json'
    $global:PqLocalLlmStatePath = $statePath

    $local = [ordered]@{
        name = 'local'; command = 'local-stub.exe'; argsTemplate = @('{prompt}'); promptForm = 'slash'
        model = 'qwen4'; effort = 'medium'; maxParallel = 1; costTier = 'subscription'
        routes = @([ordered]@{ max = 20; model = 'qwen4'; effort = 'low' }, [ordered]@{ max = 40; model = 'muse-glimmer'; effort = 'medium' })
    }
    $other = [ordered]@{
        name = 'other'; command = 'other-stub.exe'; argsTemplate = @('{prompt}'); promptForm = 'slash'
        model = 'other-m'; effort = 'medium'; maxParallel = 1; costTier = 'subscription'; spillover = $false
    }
    $regPath = Get-PqPath -Kind registry
    [IO.File]::WriteAllText($regPath, (([ordered]@{
        schemaVersion = '1.0'; gradeScale = 100; repos = @()
        agents = @($local, $other); agentOrder = @('local', 'other')
    }) | ConvertTo-Json -Depth 12))
    $loaded = Read-PqRegistry -Path $regPath
    Check $loaded.ok "scratch registry: $(@($loaded.errors | ForEach-Object { $_.message }) -join '; ')"
    $registry = $loaded.registry

    Case 'non-local records bypass check and unreadable commit fails open'
    Set-TestMemory -Ok $true -CommitGb 95.0
    Set-TestServer -Live $false -Loaded $false
    $vOther = Get-PqLocalMemoryVerdict -Record $other
    Check (-not $vOther.blocked -and $vOther.reason -ceq '' -and $null -eq $vOther.commitGb) 'non-local record should bypass guard'
    Set-TestMemory -Ok $false -CommitGb 95.0
    $vUnread = Get-PqLocalMemoryVerdict -Record $local
    Check (-not $vUnread.blocked -and $vUnread.reason -ceq '') 'unreadable commit should fail open'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'cold server blocks above 60 GB and allows at <= 60 GB'
    if ([IO.File]::Exists($statePath)) { [IO.File]::Delete($statePath) }
    Set-TestServer -Live $false -Loaded $false
    Set-TestMemory -Ok $true -CommitGb 60.0
    $vColdOk = Get-PqLocalMemoryVerdict -Record $local
    Check (-not $vColdOk.blocked -and $vColdOk.mode -ceq 'cold' -and $vColdOk.limitGb -eq 60.0) "expected cold allow at 60 GB, got blocked=$($vColdOk.blocked)"
    Set-TestMemory -Ok $true -CommitGb 61.5
    $vColdBlock = Get-PqLocalMemoryVerdict -Record $local
    Check ($vColdBlock.blocked -and $vColdBlock.reason -ceq 'memory-high' -and $vColdBlock.mode -ceq 'cold' -and $vColdBlock.limitGb -eq 60.0 -and $vColdBlock.detail -like '*61.5 GB*60 GB*') "unexpected cold block: $($vColdBlock | ConvertTo-Json -Compress)"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'warm server with loaded model allows at 71 GB and blocks at 73 GB'
    Set-TestServer -Live $true -Loaded $true
    Set-TestMemory -Ok $true -CommitGb 71.0
    $vWarmOk = Get-PqLocalMemoryVerdict -Record $local
    Check (-not $vWarmOk.blocked -and $vWarmOk.mode -ceq 'warm' -and $vWarmOk.limitGb -eq 72.0) "expected warm allow at 71 GB, got blocked=$($vWarmOk.blocked)"
    Set-TestMemory -Ok $true -CommitGb 73.0
    $vWarmBlock = Get-PqLocalMemoryVerdict -Record $local
    Check ($vWarmBlock.blocked -and $vWarmBlock.reason -ceq 'memory-near-stop' -and $vWarmBlock.mode -ceq 'warm' -and $vWarmBlock.limitGb -eq 72.0 -and $vWarmBlock.detail -like '*73.0 GB*78 GB*72 GB*') "unexpected warm block: $($vWarmBlock | ConvertTo-Json -Compress)"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'custom thresholds read from state.json'
    [IO.File]::WriteAllText($statePath, '{"startBelowGb":50,"stopAboveGb":70,"launchMarginGb":5}')
    Set-TestServer -Live $false -Loaded $false
    Set-TestMemory -Ok $true -CommitGb 51.0
    $vCustCold = Get-PqLocalMemoryVerdict -Record $local
    Check ($vCustCold.blocked -and $vCustCold.limitGb -eq 50.0 -and $vCustCold.stopAboveGb -eq 70.0) "custom cold gate failed"
    Set-TestServer -Live $true -Loaded $true
    Set-TestMemory -Ok $true -CommitGb 64.0
    $vCustWarmOk = Get-PqLocalMemoryVerdict -Record $local
    Check (-not $vCustWarmOk.blocked -and $vCustWarmOk.limitGb -eq 65.0) "custom warm allow failed"
    Set-TestMemory -Ok $true -CommitGb 66.0
    $vCustWarmBlock = Get-PqLocalMemoryVerdict -Record $local
    Check ($vCustWarmBlock.blocked -and $vCustWarmBlock.reason -ceq 'memory-near-stop' -and $vCustWarmBlock.limitGb -eq 65.0) "custom warm block failed"
    $me = Get-Process -Id $PID
    [IO.File]::WriteAllText($statePath, (([ordered]@{ server = $PID; serverTicks = $me.StartTime.Ticks; modelLoaded = $true }) | ConvertTo-Json -Compress))
    $global:PqLocalServerProbe = $null
    $legacyState = Get-PqLocalLlmState
    Check ($legacyState.serverPid -eq $PID -and $legacyState.serverLive -and $legacyState.modelLoaded) "legacy state.json server key should resolve live PID"
    [IO.File]::Delete($statePath)
    Write-Host ' PASS' -ForegroundColor Green

    Case 'Select-PqAgent falls back cleanly to next provider even when spillover is refused'
    Set-TestServer -Live $false -Loaded $false
    Set-TestMemory -Ok $true -CommitGb 65.0
    $pick = Select-PqAgent -Registry $registry -RepoPath $project -Level 'light' -Score 15
    Check ($pick.agent -ceq 'other') "expected fallback to other, got '$($pick.agent)'"
    $lmFb = @($pick.fallbacks | Where-Object { $_.from -ceq 'local' -and $_.why -ceq 'localMemory' })
    Check ($lmFb.Count -eq 1 -and $lmFb[0].reason -ceq 'memory-high' -and $lmFb[0].mode -ceq 'cold') "expected localMemory fallback entry"
    Check (-not (Test-PqFallbackWhy 'localMemory')) 'localMemory must stay out of PqFallbackWhys'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'Get-PqLiveProviderSnapshot and Test-PqProviderAvailableForCandidate parity'
    $snap = Get-PqLiveProviderSnapshot -Registry $registry
    Check ($snap.agents['local'].localMemory.blocked -eq $true) 'snapshot should record localMemory.blocked'
    Check ($snap.agents['other'].localMemory.blocked -eq $false) 'snapshot should not block other'
    $can = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $registry -RepoPath $project -Level 'light' -Score 15
    Check ($can.ok -and $can.agent -ceq 'other' -and @($can.fallbacks | Where-Object { $_.why -ceq 'localMemory' }).Count -eq 1) "snapshot candidate parity failed: $($can | ConvertTo-Json -Compress)"
    $canPinned = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $registry -RepoPath $project -Level 'light' -Score 15 -AllowedAgents @('local')
    Check (-not $canPinned.ok -and $canPinned.passOver -eq $true -and $canPinned.why -ceq 'localMemory') "lane-pinned candidate should passOver when other is free"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'Get-PqNoAgentSummary and Get-PqNoAgentHold handle localMemory'
    $pickPinned = Select-PqAgent -Registry $registry -RepoPath $project -Level 'light' -Score 15 -AllowedAgents @('local')
    Check ($null -eq $pickPinned.agent) 'pinned local pick should be null when memory-blocked'
    $summary = Get-PqNoAgentSummary -Pick $pickPinned -Registry $registry
    Check ($summary -like 'local: held, committed memory 65.0 GB*') "unexpected summary: $summary"
    $holdOtherFree = Get-PqNoAgentHold -Pick $pickPinned -Registry $registry -AllowedAgents @('local')
    Check ($holdOtherFree.passOver -eq $true) 'lane-pinned local should passOver when other is free'
    $holdOtherStopped = Get-PqNoAgentHold -Pick $pickPinned -Registry $registry -AllowedAgents @('local') -Skip @('other')
    Check ($holdOtherStopped.passOver -eq $false) 'lane-pinned local should wait in place when other is stopped'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'Get-PqProviderStatus exposes additive localMemoryHold and localMemory'
    # Keep provider rendering independent of installed CLIs and PATH lookup time.
    function Find-PqProviderCli([string]$Id) { @{ found = $true; note = '' } }
    $statuses = @(Get-PqProviderStatus -Registry $registry)
    $localStatus = @($statuses | Where-Object { $_.agent -ceq 'local' }) | Select-Object -First 1
    Check ($null -ne $localStatus) 'local provider status row missing'
    Check ($localStatus.localMemoryHold -like '*65.0 GB*' -and $localStatus.localMemory.blocked -eq $true) "provider status localMemoryHold missing: $($localStatus | ConvertTo-Json -Depth 6 -Compress)"
    $localPool = @($localStatus.pools | Where-Object { $_.agent -ceq 'local' }) | Select-Object -First 1
    Check ($null -ne $localPool -and $localPool.localMemoryHold -like '*65.0 GB*' -and $localPool.localMemory.blocked -eq $true) 'pool row localMemoryHold missing'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'Select-PqCrossAuditAgent skips local when memory-held'
    $audit1 = Select-PqCrossAuditAgent -Registry $registry -RepoPath $project -Level 'light' -Score 15 -ImplementerAgent 'nobody'
    Check ($audit1.agent -ceq 'other' -and @($audit1.fallbacks | Where-Object { $_.from -ceq 'local' -and $_.why -ceq 'localMemory' }).Count -eq 1) "cross-audit pref 1 should skip local: $($audit1 | ConvertTo-Json -Compress)"
    $audit2 = Select-PqCrossAuditAgent -Registry $registry -RepoPath $project -Level 'light' -Score 15 -ImplementerAgent 'local' -ImplementerModel 'qwen4' -ImplementerRouteMax 20 -Skip @('other')
    Check ($null -eq $audit2.agent -and $audit2.defer -eq $true -and @($audit2.fallbacks | Where-Object { $_.from -ceq 'local' -and $_.why -ceq 'localMemory' }).Count -eq 1) "cross-audit pref 2 should defer when local memory-held"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'agents, status and brief distinguish memory holds from ready lanes'
    . (Join-Path $pqLib 'brief.ps1')
    $pqPath = Join-Path $pqLib '../pq.ps1'
    $tokens = $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($pqPath, [ref]$tokens, [ref]$errors)
    Check ($errors.Count -eq 0) "pq parse errors: $errors"
    foreach ($name in 'Get-PqRegistryOrFail', 'Invoke-PqAgents', 'Get-PqStatusAgentLanes', 'Format-PqStatusAgentLanesLine') {
        $fn = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name }, $true)
        Invoke-Expression $fn.Extent.Text
    }
    $tickets = @(
        @{ repo = 'test'; id = '1'; agentLane = @('local') }
        @{ repo = 'test'; id = '2'; agentLane = @('local', 'other') }
    )
    $Order = $Release = $Settings = $Apply = $null
    foreach ($gb in 65, 60) {
        Set-TestMemory -Ok $true -CommitGb $gb
        $Json = $true
        $output = @(Invoke-PqAgents)
        Check ($output[-1] -eq 0) 'agents JSON failed'
        $row = ($output[0] | ConvertFrom-Json) | Where-Object id -CEQ local
        Check ($row.localMemory.blocked -eq ($gb -gt 60) -and $row.localMemory.commitGb -eq $gb) 'wrong JSON verdict'
        $Json = $false
        $agents = @(Invoke-PqAgents)
        $line = $agents | Where-Object { $_ -match '^\s*1\. local\s' }
        $brief = @(Write-PqBriefProviders $registry) | Where-Object { $_ -like '*1. local:*' }
        $lanes = @(Get-PqStatusAgentLanes -Registry $registry -Tickets $tickets)
        Check ($agents[-1] -eq 0 -and $line -and $brief) "missing local output: $agents / $brief"
        Check ($lanes.Count -eq 2 -and $lanes[1].state -eq 'ready' -and -not $lanes[1].waiting) 'free alternative hidden'
        if ($gb -gt 60) {
            $reason = "held - $($row.localMemoryHold)"
            Check ($reason -like '*65.0 GB*60 GB*' -and $line.EndsWith($reason) -and $brief.EndsWith($reason)) "wrong hold: $line / $brief"
            Check ($lanes[0].waiting -and $lanes[0].state -eq 'memory' -and (Format-PqStatusAgentLanesLine $lanes) -like '*local (1 ticket - memory)*') 'local lane missing memory reason'
        } else {
            Check (-not $row.localMemoryHold -and $line -notlike '*held -*' -and $brief.EndsWith('local: ready')) 'stale hold'
            Check (-not $lanes[0].waiting -and $lanes[0].state -eq 'ready') 'local lane still waiting'
        }
    }
    Write-Host ' PASS' -ForegroundColor Green
}
finally {
    $global:PqCommitReader = $null
    $global:PqLocalLlmStatePath = $null
    $global:PqLocalServerProbe = $null
    $env:SZA_PORTFOLIO_ROOT = $origPortfolio
    $env:SZA_PQ_COMMIT_GB = $origCommitEnv
    $env:SZA_LOCAL_LLM_STATE = $origStateEnv
    if ([IO.Directory]::Exists($scratch)) {
        try { [IO.Directory]::Delete($scratch, $true) } catch { }
    }
}
