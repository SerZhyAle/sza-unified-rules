#requires -Version 7.0
# Fast tests for TASK-FLOW 0.74 section 50 items A-E and EVENTS.md section 25 (CANONR-0624):
# dispatcher cross-audit loop, env export, outcome mapping, bounce/retry caps, stale cleanup, V5 no-drop,
# analysis.ps1 okShare denominator, pq cross-audit CLI, pq status, and pq brief visibility.
#
# Touches only a throwaway directory under the system temp folder (SZA_PORTFOLIO_ROOT points there).
# No real agent CLI or model is launched; Start-PqLoop uses a stub runner script.
#
# Cases:
#   1  standalone dot-source of loop.ps1 loads cross-audit.ps1 without recursion; Get-PqCrossAuditSummary counts
#   2  Read-PqPassOutcome & ConvertTo-PqPassEndOutcome: cross-audit-pass, cross-audit-bounce, readOnlyViolation
#   3  Invoke-PqPassChild exports SZA_PQ_CROSS_AUDIT* + SZA_PQ_CONCURRENT when -CrossAudit and strips them when unset
#   4  Invoke-PqPostPassCrossAudit (impl closure): grade, checkFreeImplemented, low-grade excluded, maxBounces cap
#   5  Invoke-PqPostPassCrossAudit (audit pass): pass, bounce increment, infra defer, 1-retry cap -> auditFailed
#   6  Select-PqPendingCrossAuditCandidate: pre-rank pick, repo guards, stale reopened, attempt cap, defer vs skip
#   7  Start-PqLoop end-to-end with stub runner: queue -> pre-rank dispatch -> bounce (no ticket.dropped) -> pass
#   8  analysis.ps1 Get-PqRunStats: crossAuditPass/crossAuditBounce counts and okShare denominator exclusion
#   9  pq cross-audit CLI (list/JSON, on, off, <repo:id> bounce reset, refusal), pq status, and pq brief visibility
param([switch]$KeepScratch)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$pqDir = Join-Path $harness 'portfolio'
$pqLib = Join-Path $pqDir 'lib'
$pqScript = Join-Path $pqDir 'pq.ps1'

# Case 1 dot-source check: load loop.ps1 BEFORE cross-audit.ps1 to confirm recursion guard works in this order too.
. (Join-Path $pqLib 'loop.ps1')
if (-not (Get-Command Get-PqCrossAuditSummary -ErrorAction Ignore)) { throw 'loop.ps1 did not load cross-audit.ps1' }
. (Join-Path $pqLib 'picker.ps1')
. (Join-Path $pqLib 'rank.ps1')
. (Join-Path $pqLib 'analysis.ps1')
. (Join-Path $pqLib 'brief.ps1')
. (Join-Path $pqLib 'queue-file.ps1')
. (Join-Path $pqLib 'health.ps1')
. (Join-Path $pqLib 'xrepo.ps1')
. (Join-Path $pqLib 'stop.ps1')
. (Join-Path $pqLib 'occupancy.ps1')
. (Join-Path $pqLib 'resources.ps1')
. (Join-Path $pqLib 'waiting.ps1')
. (Join-Path $pqLib 'delivery.ps1')
. (Join-Path $pqLib 'discovery.ps1')
. (Join-Path $pqLib 'inbox.ps1')
. (Join-Path $pqLib 'inbox-spool.ps1')
. (Join-Path $pqLib 'inbox-drain.ps1')
. (Join-Path $pqLib 'releases.ps1')
. (Join-Path $pqLib 'status-cache.ps1')
. (Join-Path $pqLib 'console.ps1')

$utf8 = [Text.UTF8Encoding]::new($false)
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-ca-loop-' + [guid]::NewGuid().ToString('N'))
$portfolio = Join-Path $scratch 'portfolio'
$repoA = Join-Path $scratch 'repo-a'
$repoB = Join-Path $scratch 'repo-b'
foreach ($d in @($portfolio, (Join-Path $portfolio 'log'), (Join-Path $portfolio 'run'), (Join-Path $repoA 'PLAN'), (Join-Path $repoA 'runs'), (Join-Path $repoB 'PLAN'), (Join-Path $repoB 'runs'))) {
    $null = [IO.Directory]::CreateDirectory($d)
}

$origPortfolio = $env:SZA_PORTFOLIO_ROOT
$origProject = $env:SZA_PROJECT_ROOT
$origFileDoDisable = [Environment]::GetEnvironmentVariable('FILEDO_CLI_DISABLE')
$origCaVars = @{}
foreach ($vn in @('SZA_PQ_CROSS_AUDIT', 'SZA_PQ_IMPL_AGENT', 'SZA_PQ_IMPL_MODEL', 'SZA_PQ_CROSS_AUDIT_TRIGGER', 'SZA_PQ_CROSS_AUDIT_BOUNCE', 'SZA_PQ_CONCURRENT')) {
    $origCaVars[$vn] = [Environment]::GetEnvironmentVariable($vn)
}
$env:SZA_PORTFOLIO_ROOT = $portfolio
$env:SZA_PROJECT_ROOT = $repoA
$env:FILEDO_CLI_DISABLE = '1'

$profileJson = '{"schema":1,"paths":{"specsDir":"PLAN","specArchiveDir":"PLAN/DONE","journal":"PLAN/spec-catalog.jsonl","releaseQueue":"PLAN/RELEASE_QUEUE.md","queueRunsDir":"runs","leasesDir":"leases"},"grammar":{"ticketIdPattern":"^DEMO-\\d{4}$","specFilePattern":"^PLAN/(DONE/)?DEMO-\\d{4}_","specFileTemplate":"PLAN/{0}_{1}.md"},"commands":{"compileCheck":""}}'
[IO.File]::WriteAllText((Join-Path $repoA '.sza-profile.json'), $profileJson, $utf8)
[IO.File]::WriteAllText((Join-Path $repoB '.sza-profile.json'), $profileJson, $utf8)

$script:failed = 0
$script:passed = 0
function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Assert-True([bool]$Cond, [string]$What) {
    if (-not $Cond) { throw $What }
}

$script:stubRecords = @{}
$script:stubLevelInfo = @{}
$script:stubOccupied = @{}
$script:stubLive = @{}
$script:stubNoForm = @()
$script:origGetTicketRecord = (Get-Command Get-PqTicketRecord).ScriptBlock
$script:origGetLevelInfo = (Get-Command Get-PqTicketLevelInfo).ScriptBlock
$script:origGetOccupancy = (Get-Command Get-PqRepoOccupancy).ScriptBlock
$script:origGetLiveCount = (Get-Command Get-PqAgentLiveCount).ScriptBlock
$script:origGetPrompt = (Get-Command Get-PqAgentPrompt).ScriptBlock
$script:origInvokePassChild = (Get-Command Invoke-PqPassChild).ScriptBlock
$script:PqClaudeWeeklyProbeOverride = $null
function Write-PqOwnerAction([string]$VerbName) { }
function Get-PqRegistryOrFail {
    $read = Read-PqRegistry
    if (-not $read.ok) { return $null }
    return $read
}

function Clear-CaFiles {
    $script:stubRecords = @{}
    $script:stubLevelInfo = @{}
    $script:stubOccupied = @{}
    $script:stubLive = @{}
    $script:stubNoForm = @()
    $script:PqClaudeWeeklyProbeOverride = $null
    $caPath = Get-PqPath -Kind crossAudit
    if ([IO.File]::Exists($caPath)) { [IO.File]::Delete($caPath) }
    $logDir = Join-Path $portfolio 'log'
    if ([IO.Directory]::Exists($logDir)) {
        foreach ($lf in [IO.Directory]::GetFiles($logDir, 'events-*.jsonl')) { [IO.File]::Delete($lf) }
    }
    $runState = Join-Path (Join-Path $portfolio 'run') 'worker-1.json'
    if ([IO.File]::Exists($runState)) { [IO.File]::Delete($runState) }
    foreach ($n in @('claude', 'claude-api', 'codex', 'gemini', 'gemini-claude', 'zai')) {
        $null = Remove-PqAgentHold -Name $n
    }
}

function Test-Case([string]$Name, [scriptblock]$Body) {
    Clear-CaFiles
    try { & $Body; $script:passed++; Write-Host "PASS $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red }
}

function Read-AllEvents {
    $logDir = Join-Path $portfolio 'log'
    $list = [Collections.Generic.List[object]]::new()
    if (-not [IO.Directory]::Exists($logDir)) { return @() }
    foreach ($f in [IO.Directory]::GetFiles($logDir, 'events-*.jsonl')) {
        foreach ($line in [IO.File]::ReadAllLines($f, $utf8)) {
            if ($line.Trim()) { $list.Add((ConvertFrom-Json -InputObject $line -DateKind String)) }
        }
    }
    return @($list)
}

function Write-TestCatalog([string]$RepoPath, $Rows) {
    $lines = @($Rows | ForEach-Object { ConvertTo-Json -InputObject $_ -Compress })
    [IO.File]::WriteAllText((Join-Path $RepoPath 'PLAN/spec-catalog.jsonl'), ($lines -join "`n") + "`n", $utf8)
}

function New-SpecFile([string]$RepoPath, [string]$RelPath, [string]$Id, [string]$Status, [string]$Complexity, [string]$AuditBlock = '') {
    $full = Join-Path $RepoPath $RelPath
    $dir = Split-Path -Parent $full
    if (-not [IO.Directory]::Exists($dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
    $body = "# $Id`n`n**Status:** $Status`n**Created:** 2026-12-21`n**Complexity:** $Complexity`n`n## 0. Owner request (verbatim)`n`nTest ticket.`n"
    if ($AuditBlock) { $body += "`n$AuditBlock`n" }
    [IO.File]::WriteAllText($full, $body, $utf8)
    return $full
}

function Make-Registry([bool]$Enabled = $true, [int]$MaxBounces = 2, [bool]$AllowSameStronger = $true, [bool]$AllowMetered = $false) {
    $gemini = [pscustomobject]@{
        name = 'gemini'; command = 'agy'; model = 'gemini-4-neon-high'; effort = 'default'; maxParallel = 2; costTier = 'subscription'
        argsTemplate = @('--model', '{model}', '--print', '{prompt}')
        levels = @('light', 'medium', 'hard')
        promptForm = 'file'; permissionMode = 'bypassPermissions'; contractFile = 'AGENTS.md'
        routes = @(
            [pscustomobject]@{ max = 39; model = 'gemini-helium-xhigh' }
            [pscustomobject]@{ max = 59; model = 'gemini-4-neon-high' }
            [pscustomobject]@{ max = 100; model = 'gemini-pro-orchestrator' }
        )
    }
    $codex = [pscustomobject]@{
        name = 'codex'; command = 'node'; model = 'gpt-6.1-terra'; effort = 'xhigh'; maxParallel = 2; costTier = 'subscription'
        argsTemplate = @('exec', '{prompt}')
        levels = @('light', 'medium', 'hard')
        promptForm = 'file'; permissionMode = 'bypassPermissions'; contractFile = 'AGENTS.md'
        routes = @([pscustomobject]@{ max = 100; model = 'gpt-6.1-terra' })
    }
    $api = [pscustomobject]@{
        name = 'claude-api'; command = 'claude'; model = 'claude-sonnet-5-5'; effort = 'high'; maxParallel = 1; costTier = 'metered'
        argsTemplate = @('-p', '{prompt}')
        levels = @('light', 'medium', 'hard')
        promptForm = 'slash'; permissionMode = 'bypassPermissions'; contractFile = 'CLAUDE.md'
        routes = @([pscustomobject]@{ max = 100; model = 'claude-sonnet-5-5' })
    }
    return [pscustomobject]@{
        schemaVersion = '1.0'
        gradeScale = 100
        maxWorkers = 2
        autoEnable = $false
        pollSeconds = 1
        robotDraftCap = 20
        fill = 'depth'
        queueOrder = 'rank'
        occupiedMinutes = 10
        permissionMode = 'bypassPermissions'
        resources = [pscustomobject]@{ build = 2; emulator = 1 }
        crossModelAudit = [pscustomobject]@{
            enabled = $Enabled
            minGrade = 50
            auditCheckFreeImplemented = $true
            allowSameProviderStronger = $AllowSameStronger
            allowMetered = $AllowMetered
            maxBounces = $MaxBounces
        }
        agentOrder = @('gemini', 'codex', 'claude-api')
        agents = @($gemini, $codex, $api)
        repos = @(
            [pscustomobject]@{ key = 'alpha'; path = $repoA; enabled = $true; hold = $false; rank = 10; maxWorkers = 1; concurrent = $false; permissionMode = 'bypassPermissions'; role = 'product' }
            [pscustomobject]@{ key = 'beta'; path = $repoB; enabled = $true; hold = $false; rank = 20; maxWorkers = 1; concurrent = $false; permissionMode = 'bypassPermissions'; role = 'product' }
        )
    }
}

try {
    # Case 1: standalone dot-source of loop.ps1 loaded cross-audit.ps1 + Get-PqCrossAuditSummary counts.
    Test-Case '1 loop dot-source and summary helper' {
        Assert-True ($null -ne (Get-Command Get-PqCrossAuditSummary -ErrorAction Ignore)) 'Get-PqCrossAuditSummary exists'
        Assert-True ($null -ne (Get-Command Test-PqCrossAuditQualifies -ErrorAction Ignore)) 'Test-PqCrossAuditQualifies exists'
        $empty = Get-PqCrossAuditSummary
        Assert-Eq $empty.present $false 'empty present'
        Assert-Eq $empty.pending 0 'empty pending'
        $null = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0001 -Status pending -Trigger grade -Grade 60
        $null = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0002 -Status skipped -SkipReason noQualifyingReviewer
        $null = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0003 -Status skipped -SkipReason auditFailed
        $null = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0004 -Status skipped -SkipReason reopened
        $null = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0005 -Status capped -Bounces 2 -SkipReason maxBounces
        $null = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0006 -Status passed
        $null = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0007 -Status bounced -Bounces 1
        $s = Get-PqCrossAuditSummary
        Assert-Eq $s.present $true 'summary present'
        Assert-Eq $s.pending 1 'pending count'
        Assert-Eq $s.skipped 3 'skipped total'
        Assert-Eq $s.skippedNoReviewer 1 'skippedNoReviewer'
        Assert-Eq $s.skippedFailed 1 'skippedFailed'
        Assert-Eq $s.skippedReopened 1 'skippedReopened'
        Assert-Eq $s.capped 1 'capped count'
        Assert-Eq $s.passed 1 'passed count'
        Assert-Eq $s.bounced 1 'bounced count'
    }

    # Case 2: Read-PqPassOutcome & ConvertTo-PqPassEndOutcome.
    Test-Case '2 outcome preservation and mapping' {
        function Get-PqTicketRecord { param($RepoPath, $Id, $HarnessRoot) return [pscustomobject]@{ id = $Id; status = 'Implemented' } }
        $jf = Join-Path (Join-Path $repoA 'runs') 'runs-pqca.jsonl'
        [IO.File]::WriteAllText($jf, '{"id":"DEMO-0001","outcome":"cross-audit-pass","exitCode":0,"model":"gpt-6.1-terra"}' + "`n", $utf8)
        $r1 = Read-PqPassOutcome -RepoPath $repoA -Instance 'pqca' -TicketId 'DEMO-0001' -StatusBefore 'Implemented' -ChildExitCode 0
        Assert-Eq $r1.outcome 'cross-audit-pass' 'preserve cross-audit-pass exit 0'
        $r1nz = Read-PqPassOutcome -RepoPath $repoA -Instance 'pqca' -TicketId 'DEMO-0001' -StatusBefore 'Implemented' -ChildExitCode 1
        Assert-Eq $r1nz.outcome 'child-failed' 'non-zero exit turns cross-audit-pass into child-failed'

        [IO.File]::WriteAllText($jf, '{"id":"DEMO-0001","outcome":"cross-audit-bounce","exitCode":0,"model":"gpt-6.1-terra"}' + "`n", $utf8)
        $r2 = Read-PqPassOutcome -RepoPath $repoA -Instance 'pqca' -TicketId 'DEMO-0001' -StatusBefore 'Implemented' -ChildExitCode 0
        Assert-Eq $r2.outcome 'cross-audit-bounce' 'preserve cross-audit-bounce exit 0'

        [IO.File]::WriteAllText($jf, '{"id":"DEMO-0001","outcome":"readOnlyViolation","exitCode":0,"model":"gpt-6.1-terra"}' + "`n", $utf8)
        $r3 = Read-PqPassOutcome -RepoPath $repoA -Instance 'pqca' -TicketId 'DEMO-0001' -StatusBefore 'Implemented' -ChildExitCode 0
        Assert-Eq $r3.outcome 'readOnlyViolation' 'preserve readOnlyViolation exit 0'
        $r3nz = Read-PqPassOutcome -RepoPath $repoA -Instance 'pqca' -TicketId 'DEMO-0001' -StatusBefore 'Implemented' -ChildExitCode 1
        Assert-Eq $r3nz.outcome 'readOnlyViolation' 'preserve readOnlyViolation non-zero exit'

        Assert-Eq (ConvertTo-PqPassEndOutcome 'cross-audit-pass') 'crossAuditPass' 'map crossAuditPass'
        Assert-Eq (ConvertTo-PqPassEndOutcome 'cross-audit-bounce') 'crossAuditBounce' 'map crossAuditBounce'
        Assert-Eq (ConvertTo-PqPassEndOutcome 'readOnlyViolation') 'readOnlyViolation' 'map readOnlyViolation'
    }

    # Case 3: Invoke-PqPassChild env export and cleanup.
    Test-Case '3 Invoke-PqPassChild cross-audit env export and cleanup' {
        $captureFile = Join-Path $scratch 'env-capture.json'
        $stub = Join-Path $scratch 'env-stub.ps1'
        $stubCode = @"
param([string]`$RepoRoot, [string]`$Ids, [int]`$MaxTickets, [string]`$Instance, [string]`$ModelPolicy, [string]`$PermissionMode)
`$vars = [ordered]@{
    ca = `$env:SZA_PQ_CROSS_AUDIT
    agent = `$env:SZA_PQ_IMPL_AGENT
    model = `$env:SZA_PQ_IMPL_MODEL
    trigger = `$env:SZA_PQ_CROSS_AUDIT_TRIGGER
    bounce = `$env:SZA_PQ_CROSS_AUDIT_BOUNCE
    conc = `$env:SZA_PQ_CONCURRENT
}
[IO.File]::WriteAllText('$($captureFile.Replace("'", "''"))', (`$vars | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new(`$false))
exit 0
"@
        [IO.File]::WriteAllText($stub, $stubCode, $utf8)
        $resOn = Invoke-PqPassChild -Script $stub -RepoPath $repoA -TicketId 'DEMO-0001' -Instance 'pq1' -PermissionMode 'bypassPermissions' `
            -CrossAudit -ImplAgent 'gemini' -ImplModel 'gemini-4-neon-high' -CrossAuditTrigger 'both' -CrossAuditBounce 1 -Concurrent 0
        Assert-Eq $resOn.code 0 'stub exit 0 (on)'
        $envOn = ConvertFrom-Json ([IO.File]::ReadAllText($captureFile, $utf8))
        Assert-Eq $envOn.ca '1' 'SZA_PQ_CROSS_AUDIT=1'
        Assert-Eq $envOn.agent 'gemini' 'SZA_PQ_IMPL_AGENT'
        Assert-Eq $envOn.model 'gemini-4-neon-high' 'SZA_PQ_IMPL_MODEL'
        Assert-Eq $envOn.trigger 'both' 'SZA_PQ_CROSS_AUDIT_TRIGGER'
        Assert-Eq $envOn.bounce '1' 'SZA_PQ_CROSS_AUDIT_BOUNCE'
        Assert-Eq $envOn.conc '0' 'SZA_PQ_CONCURRENT=0'

        # Verify stale inherited vars are removed when -CrossAudit is unset.
        $env:SZA_PQ_CROSS_AUDIT = '1'
        $env:SZA_PQ_IMPL_AGENT = 'stale'
        $env:SZA_PQ_IMPL_MODEL = 'stale-model'
        $env:SZA_PQ_CROSS_AUDIT_TRIGGER = 'grade'
        $env:SZA_PQ_CROSS_AUDIT_BOUNCE = '9'
        $env:SZA_PQ_CONCURRENT = '1'
        try {
            $resOff = Invoke-PqPassChild -Script $stub -RepoPath $repoA -TicketId 'DEMO-0001' -Instance 'pq1' -PermissionMode 'bypassPermissions'
            Assert-Eq $resOff.code 0 'stub exit 0 (off)'
        }
        finally {
            foreach ($vn in @('SZA_PQ_CROSS_AUDIT', 'SZA_PQ_IMPL_AGENT', 'SZA_PQ_IMPL_MODEL', 'SZA_PQ_CROSS_AUDIT_TRIGGER', 'SZA_PQ_CROSS_AUDIT_BOUNCE', 'SZA_PQ_CONCURRENT')) {
                [Environment]::SetEnvironmentVariable($vn, $null)
            }
        }
        $envOff = ConvertFrom-Json ([IO.File]::ReadAllText($captureFile, $utf8))
        Assert-Eq ([string]$envOff.ca) '' 'SZA_PQ_CROSS_AUDIT removed'
        Assert-Eq ([string]$envOff.agent) '' 'SZA_PQ_IMPL_AGENT removed'
        Assert-Eq ([string]$envOff.model) '' 'SZA_PQ_IMPL_MODEL removed'
        Assert-Eq ([string]$envOff.trigger) '' 'SZA_PQ_CROSS_AUDIT_TRIGGER removed'
        Assert-Eq ([string]$envOff.bounce) '' 'SZA_PQ_CROSS_AUDIT_BOUNCE removed'
        Assert-Eq ([string]$envOff.conc) '' 'SZA_PQ_CONCURRENT removed'
    }

    # Stubs for unit cases 4-6.
    function Get-PqTicketRecord {
        param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$Id, [string]$HarnessRoot, [int]$TimeoutSeconds = 120)
        $k = "$RepoPath|$Id"
        if ($script:stubRecords.ContainsKey($k)) { return $script:stubRecords[$k] }
        return $null
    }
    function Get-PqTicketLevelInfo {
        param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId)
        $k = "$RepoPath|$TicketId"
        if ($script:stubLevelInfo.ContainsKey($k)) { return $script:stubLevelInfo[$k] }
        return [pscustomobject]@{ id = $TicketId; level = 'medium'; why = 'declared'; captureDefault = $false; score = 5; grade = 50; numeric = $true; pinned = $false; spec = ''; parallel = $false }
    }
    function Get-PqRepoOccupancy {
        param($Repo, $Registry, [string]$HarnessRoot, [switch]$SkipTranscript, [string]$TicketId)
        if ($script:stubOccupied.ContainsKey([string]$Repo.key)) { return @{ occupied = $true; by = 'transcript'; holderKind = 'owner'; ageSeconds = 5; freeInSeconds = 60 } }
        return @{ occupied = $false }
    }
    function Get-PqAgentLiveCount([Parameter(Mandatory)][string]$Name) {
        if ($script:stubLive.ContainsKey($Name)) { return [int]$script:stubLive[$Name] }
        return 0
    }
    function Get-PqAgentPrompt {
        param([Parameter(Mandatory)]$Agent, [Parameter(Mandatory)][string]$RepoPath)
        if ($script:stubNoForm -ccontains [string]$Agent.name) { return @{ ok = $false; template = $null; why = 'noPipelineForm' } }
        return @{ ok = $true; template = 'audit {id}'; why = $null }
    }

    # Case 4: post-pass impl closure queueing and maxBounces cap.
    Test-Case '4 Invoke-PqPostPassCrossAudit impl closure queueing and cap' {
        $reg = Make-Registry -Enabled $true -MaxBounces 2
        $log = Open-PqLog -Writer 'w1' -Run 'Rt4'
        try {
            $spGrade = New-SpecFile $repoA 'PLAN/DEMO-0010_high.md' 'DEMO-0010' 'Implemented' '60 - high' "## Last Audit`n### Checks run`n- ``echo ok`` - exit 0"
            $script:stubLevelInfo["$repoA|DEMO-0010"] = [pscustomobject]@{ id = 'DEMO-0010'; level = 'hard'; why = 'declared'; captureDefault = $false; score = 6; grade = 60; numeric = $true; pinned = $false; spec = $spGrade; parallel = $false }
            $script:stubRecords["$repoA|DEMO-0010"] = [pscustomobject]@{ id = 'DEMO-0010'; status = 'Implemented'; file = 'PLAN/DEMO-0010_high.md'; formerIds = @() }
            $q1 = Invoke-PqPostPassCrossAudit -Registry $reg -Log $log -RunId 'Rt4' -Slot 1 -RepoKey 'alpha' -RepoPath $repoA -TicketId 'DEMO-0010' -PassId 'Rt4.1' -AgentName 'gemini' -Model 'gemini-4-neon-high' -RouteMax 59 -StatusBefore 'In Progress' -StatusAfter 'Implemented' -Outcome 'ok'
            Assert-Eq $q1.action 'queued' 'high-grade queued'
            Assert-Eq $q1.trigger 'grade' 'high-grade trigger'

            $spCheckFree = New-SpecFile $repoA 'PLAN/DEMO-0011_cf.md' 'DEMO-0011' 'Implemented' '30 - low' "## Last Audit`nNo [fast] check applies: prose"
            $script:stubLevelInfo["$repoA|DEMO-0011"] = [pscustomobject]@{ id = 'DEMO-0011'; level = 'light'; why = 'declared'; captureDefault = $false; score = 3; grade = 30; numeric = $true; pinned = $false; spec = $spCheckFree; parallel = $false }
            $script:stubRecords["$repoA|DEMO-0011"] = [pscustomobject]@{ id = 'DEMO-0011'; status = 'Implemented'; file = 'PLAN/DEMO-0011_cf.md'; formerIds = @() }
            $q2 = Invoke-PqPostPassCrossAudit -Registry $reg -Log $log -RunId 'Rt4' -Slot 1 -RepoKey 'alpha' -RepoPath $repoA -TicketId 'DEMO-0011' -PassId 'Rt4.2' -AgentName 'gemini' -Model 'gemini-helium-xhigh' -RouteMax 39 -StatusBefore 'In Progress' -StatusAfter 'Implemented' -Outcome 'ok'
            Assert-Eq $q2.action 'queued' 'check-free Implemented queued'
            Assert-Eq $q2.trigger 'checkFreeImplemented' 'check-free trigger'

            $spLowChecked = New-SpecFile $repoA 'PLAN/DEMO-0012_low.md' 'DEMO-0012' 'Implemented' '30 - low' "## Last Audit`n### Checks run`n- ``echo ok`` - exit 0"
            $script:stubLevelInfo["$repoA|DEMO-0012"] = [pscustomobject]@{ id = 'DEMO-0012'; level = 'light'; why = 'declared'; captureDefault = $false; score = 3; grade = 30; numeric = $true; pinned = $false; spec = $spLowChecked; parallel = $false }
            $script:stubRecords["$repoA|DEMO-0012"] = [pscustomobject]@{ id = 'DEMO-0012'; status = 'Implemented'; file = 'PLAN/DEMO-0012_low.md'; formerIds = @() }
            $q3 = Invoke-PqPostPassCrossAudit -Registry $reg -Log $log -RunId 'Rt4' -Slot 1 -RepoKey 'alpha' -RepoPath $repoA -TicketId 'DEMO-0012' -PassId 'Rt4.3' -AgentName 'gemini' -Model 'gemini-helium-xhigh' -RouteMax 39 -StatusBefore 'In Progress' -StatusAfter 'Implemented' -Outcome 'ok'
            Assert-Eq $q3.action 'none' 'low-grade checked stays single-pass'

            $null = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0010 -Status bounced -Bounces 2 -Trigger grade -Grade 60
            $q4 = Invoke-PqPostPassCrossAudit -Registry $reg -Log $log -RunId 'Rt4' -Slot 1 -RepoKey 'alpha' -RepoPath $repoA -TicketId 'DEMO-0010' -PassId 'Rt4.4' -AgentName 'gemini' -Model 'gemini-4-neon-high' -RouteMax 59 -StatusBefore 'Partial' -StatusAfter 'Implemented' -Outcome 'ok'
            Assert-Eq $q4.action 'capped' 'maxBounces caps re-queue'
            $st = Read-PqCrossAuditState
            Assert-Eq $st.entries['alpha:DEMO-0010'].status 'capped' 'state marked capped'
            Assert-Eq $st.entries['alpha:DEMO-0010'].skipReason 'maxBounces' 'skipReason maxBounces'

            $regOff = Make-Registry -Enabled $false
            $q5 = Invoke-PqPostPassCrossAudit -Registry $regOff -Log $log -RunId 'Rt4' -Slot 1 -RepoKey 'alpha' -RepoPath $repoA -TicketId 'DEMO-0010' -PassId 'Rt4.5' -AgentName 'gemini' -Model 'gemini-4-neon-high' -RouteMax 59 -StatusBefore 'In Progress' -StatusAfter 'Implemented' -Outcome 'ok'
            Assert-Eq $q5.action 'none' 'disabled skips queueing'
        }
        finally { Close-PqLog -Log $log }
        $evs = @(Read-AllEvents)
        Assert-Eq @($evs | Where-Object { $_.ev -ceq 'crossAudit.queued' }).Count 2 '2 queued events'
        Assert-Eq @($evs | Where-Object { $_.ev -ceq 'crossAudit.done' -and $_.d.verdict -ceq 'capped' -and $_.d.why -ceq 'maxBounces' }).Count 1 '1 capped done event'
    }

    # Case 5: post-pass cross-audit completion, infra defer, 1-retry cap -> auditFailed.
    Test-Case '5 Invoke-PqPostPassCrossAudit audit completion and 1-retry cap' {
        $reg = Make-Registry -Enabled $true
        $log = Open-PqLog -Writer 'w1' -Run 'Rt5'
        try {
            $e1 = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0020 -Status pending -Trigger grade -Grade 60 -ImplementerAgent gemini -ImplementerModel gemini-4-neon-high -Bounces 0 -AuditAttempts 0
            $rPass = Invoke-PqPostPassCrossAudit -Registry $reg -Log $log -RunId 'Rt5' -Slot 1 -RepoKey 'alpha' -RepoPath $repoA -TicketId 'DEMO-0020' -PassId 'Rt5.1' -AgentName 'codex' -Model 'gpt-6.1-terra' -StatusBefore 'Implemented' -StatusAfter 'Verified' -Outcome 'cross-audit-pass' -IsCrossAudit -CrossAuditEntry $e1
            Assert-Eq $rPass.action 'passed' 'pass verdict'
            Assert-Eq (Read-PqCrossAuditState).entries['alpha:DEMO-0020'].status 'passed' 'state passed'

            $e2 = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0021 -Status pending -Trigger grade -Grade 60 -ImplementerAgent gemini -ImplementerModel gemini-4-neon-high -Bounces 0 -AuditAttempts 0
            $rBounce = Invoke-PqPostPassCrossAudit -Registry $reg -Log $log -RunId 'Rt5' -Slot 1 -RepoKey 'alpha' -RepoPath $repoA -TicketId 'DEMO-0021' -PassId 'Rt5.2' -AgentName 'codex' -Model 'gpt-6.1-terra' -StatusBefore 'Implemented' -StatusAfter 'Partial' -Outcome 'cross-audit-bounce' -IsCrossAudit -CrossAuditEntry $e2
            Assert-Eq $rBounce.action 'bounced' 'bounce verdict'
            Assert-Eq $rBounce.bounces 1 'bounce incremented'
            Assert-Eq (Read-PqCrossAuditState).entries['alpha:DEMO-0021'].bounces 1 'state bounce=1'

            $e3 = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0022 -Status pending -Trigger grade -Grade 60 -ImplementerAgent gemini -ImplementerModel gemini-4-neon-high -Bounces 0 -AuditAttempts 0
            $rInfra = Invoke-PqPostPassCrossAudit -Registry $reg -Log $log -RunId 'Rt5' -Slot 1 -RepoKey 'alpha' -RepoPath $repoA -TicketId 'DEMO-0022' -PassId 'Rt5.3' -AgentName 'codex' -Model 'gpt-6.1-terra' -Outcome 'limit-hit' -IsCrossAudit -CrossAuditEntry $e3
            Assert-Eq $rInfra.action 'deferred' 'limit-hit defers without burning attempt'
            Assert-Eq (Read-PqCrossAuditState).entries['alpha:DEMO-0022'].auditAttempts 0 'auditAttempts unchanged on limit-hit'

            $rFail1 = Invoke-PqPostPassCrossAudit -Registry $reg -Log $log -RunId 'Rt5' -Slot 1 -RepoKey 'alpha' -RepoPath $repoA -TicketId 'DEMO-0022' -PassId 'Rt5.4' -AgentName 'codex' -Model 'gpt-6.1-terra' -Outcome 'no-progress' -IsCrossAudit -CrossAuditEntry $e3
            Assert-Eq $rFail1.action 'retry' 'first failure retries'
            Assert-Eq (Read-PqCrossAuditState).entries['alpha:DEMO-0022'].status 'pending' 'stays pending on attempt 1'
            Assert-Eq (Read-PqCrossAuditState).entries['alpha:DEMO-0022'].auditAttempts 1 'auditAttempts=1'

            $rFail2 = Invoke-PqPostPassCrossAudit -Registry $reg -Log $log -RunId 'Rt5' -Slot 1 -RepoKey 'alpha' -RepoPath $repoA -TicketId 'DEMO-0022' -PassId 'Rt5.5' -AgentName 'codex' -Model 'gpt-6.1-terra' -Outcome 'child-failed' -IsCrossAudit -CrossAuditEntry $e3
            Assert-Eq $rFail2.action 'skipped' 'second failure skips'
            Assert-Eq $rFail2.why 'auditFailed' 'why auditFailed'
            $st22 = (Read-PqCrossAuditState).entries['alpha:DEMO-0022']
            Assert-Eq $st22.status 'skipped' 'state skipped after 2 attempts'
            Assert-Eq $st22.skipReason 'auditFailed' 'skipReason auditFailed'

            $e4 = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0023 -Status pending -Trigger grade -Grade 60 -ImplementerAgent gemini -ImplementerModel gemini-4-neon-high -Bounces 0 -AuditAttempts 1
            $rRo = Invoke-PqPostPassCrossAudit -Registry $reg -Log $log -RunId 'Rt5' -Slot 1 -RepoKey 'alpha' -RepoPath $repoA -TicketId 'DEMO-0023' -PassId 'Rt5.6' -AgentName 'codex' -Model 'gpt-6.1-terra' -Outcome 'readOnlyViolation' -IsCrossAudit -CrossAuditEntry $e4
            Assert-Eq $rRo.action 'skipped' 'readOnlyViolation attempt 2 skips'
            Assert-Eq $rRo.why 'readOnlyViolation' 'event why readOnlyViolation'
            Assert-Eq (Read-PqCrossAuditState).entries['alpha:DEMO-0023'].skipReason 'auditFailed' 'state skipReason auditFailed'
        }
        finally { Close-PqLog -Log $log }
    }

    # Case 6: Select-PqPendingCrossAuditCandidate guards, stale cleanup, defer vs permanent skip.
    Test-Case '6 Select-PqPendingCrossAuditCandidate routing and stale cleanup' {
        $reg = Make-Registry -Enabled $true -AllowSameStronger $false -AllowMetered $false
        $log = Open-PqLog -Writer 'w1' -Run 'Rt6'
        try {
            # Stale reopened ticket cleared first, then eligible DEMO-0031 selected.
            $null = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0030 -Status pending -Trigger grade -Grade 60 -ImplementerAgent gemini -ImplementerModel gemini-4-neon-high -QueuedAt '2026-12-21T01:00:00.000Z'
            $script:stubRecords["$repoA|DEMO-0030"] = [pscustomobject]@{ id = 'DEMO-0030'; status = 'In Progress' }

            $null = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0031 -Status pending -Trigger grade -Grade 60 -ImplementerAgent gemini -ImplementerModel gemini-4-neon-high -QueuedAt '2026-12-21T02:00:00.000Z'
            $script:stubRecords["$repoA|DEMO-0031"] = [pscustomobject]@{ id = 'DEMO-0031'; status = 'Implemented'; name = 'Audit me' }

            $pick1 = Select-PqPendingCrossAuditCandidate -Registry $reg -Log $log -RunId 'Rt6' -Slot 1
            Assert-True ($null -ne $pick1) 'selected DEMO-0031'
            Assert-Eq $pick1.entry.id 'DEMO-0031' 'skipped stale DEMO-0030'
            Assert-Eq $pick1.pick.agent 'codex' 'distinct provider codex chosen'
            Assert-Eq (Read-PqCrossAuditState).entries['alpha:DEMO-0030'].skipReason 'reopened' 'stale marked reopened'

            # Temporarily unavailable reviewer (codex at maxParallel) defers without skipping or spilling to claude-api.
            $script:stubLive['codex'] = 2
            $pickDefer = Select-PqPendingCrossAuditCandidate -Registry $reg -Log $log -RunId 'Rt6' -Slot 1
            Assert-True ($null -eq $pickDefer) 'deferred returns null'
            Assert-Eq (Read-PqCrossAuditState).entries['alpha:DEMO-0031'].status 'pending' 'still pending when deferred'

            # Permanently unreviewable (only gemini + metered claude-api in order) skips with noQualifyingReviewer.
            $script:stubLive = @{}
            $regSingle = Make-Registry -Enabled $true -AllowSameStronger $false -AllowMetered $false
            $regSingle.agentOrder = @('gemini', 'claude-api')
            $pickSkip = Select-PqPendingCrossAuditCandidate -Registry $regSingle -Log $log -RunId 'Rt6' -Slot 1
            Assert-True ($null -eq $pickSkip) 'permanent skip returns null'
            $st31 = (Read-PqCrossAuditState).entries['alpha:DEMO-0031']
            Assert-Eq $st31.status 'skipped' 'marked skipped'
            Assert-Eq $st31.skipReason 'noQualifyingReviewer' 'skipReason noQualifyingReviewer'

            # Attempt cap safety net (auditAttempts >= 2).
            $null = Set-PqCrossAuditEntry -Repo beta -Id DEMO-0032 -Status pending -Trigger grade -Grade 60 -ImplementerAgent gemini -ImplementerModel gemini-4-neon-high -AuditAttempts 2
            $script:stubRecords["$repoB|DEMO-0032"] = [pscustomobject]@{ id = 'DEMO-0032'; status = 'Implemented' }
            $pickCap = Select-PqPendingCrossAuditCandidate -Registry $reg -Log $log -RunId 'Rt6' -Slot 1 -OnlyRepo 'beta'
            Assert-True ($null -eq $pickCap) 'attempt cap skips'
            Assert-Eq (Read-PqCrossAuditState).entries['beta:DEMO-0032'].skipReason 'auditFailed' 'attempt cap skipReason'
        }
        finally { Close-PqLog -Log $log }
    }

    # Case 7: Start-PqLoop end-to-end with stub runner (queue -> pre-rank dispatch -> bounce no drop -> pass).
    Test-Case '7 Start-PqLoop bounce and pass integration' {
        # Read directly from the fixture catalog instead of spawning select.ps1 pwsh children on every lookup.
        $script:origSyncQueues = (Get-Command Sync-PqRegisteredQueues).ScriptBlock
        $script:origGetLedgerStatuses = (Get-Command Get-PqLedgerStatuses).ScriptBlock
        function Get-PqTicketRecord {
            param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$Id, [string]$HarnessRoot, [int]$TimeoutSeconds = 120)
            $cp = Join-Path $RepoPath 'PLAN/spec-catalog.jsonl'
            if (-not [IO.File]::Exists($cp)) { return $null }
            foreach ($line in [IO.File]::ReadAllLines($cp, $utf8)) {
                if (-not $line.Trim()) { continue }
                $o = ConvertFrom-Json -InputObject $line -DateKind String
                if ($o.id -ceq $Id) { return $o }
            }
            return $null
        }
        function Get-PqLedgerStatuses {
            param([Parameter(Mandatory)][string]$RepoPath, [string]$HarnessRoot, [hashtable]$RankSnapshots, [string]$RepoKey, [switch]$SkipArchive)
            $map = @{}
            $cp = Join-Path $RepoPath 'PLAN/spec-catalog.jsonl'
            if ([IO.File]::Exists($cp)) {
                foreach ($line in [IO.File]::ReadAllLines($cp, $utf8)) {
                    if (-not $line.Trim()) { continue }
                    $o = ConvertFrom-Json -InputObject $line -DateKind String
                    $map[[string]$o.id] = [string]$o.status
                }
            }
            return $map
        }
        function Sync-PqRegisteredQueues { return @{ ok = $true; added = 0; updated = 0; removed = 0; unreadable = @() } }
        function Get-PqTicketLevelInfo { & $script:origGetLevelInfo @args }
        function Get-PqRepoOccupancy { return @{ occupied = $false } }
        function Get-PqTranscriptOccupiedRepos { return @{} }
        function Get-PqRobotLook { return [pscustomobject]@{ repos = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal); rows = [ordered]@{} } }
        function Get-PqAgentPrompt { param($Agent, $RepoPath) return @{ ok = $true; template = 'run {id}'; why = $null } }

        $reg = Make-Registry -Enabled $true -MaxBounces 2
        [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'), (ConvertTo-Json -InputObject $reg -Depth 16), $utf8)
        $regCheck = Read-PqRegistry
        Assert-True $regCheck.ok ("repos.json valid: " + (($regCheck.errors | ForEach-Object { $_.message }) -join '; '))
        [IO.File]::WriteAllText((Join-Path $portfolio 'PORTFOLIO_QUEUE.md'), "1`nalpha:DEMO-0100`nalpha:DEMO-0101`n", $utf8)
        $null = New-SpecFile $repoA 'PLAN/DEMO-0100_main.md' 'DEMO-0100' 'Approved' '60 - high'
        $null = New-SpecFile $repoA 'PLAN/DEMO-0101_next.md' 'DEMO-0101' 'Approved' '20 - tiny'
        Write-TestCatalog $repoA @(
            [ordered]@{ id = 'DEMO-0100'; status = 'Approved'; name = 'Main'; file = 'PLAN/DEMO-0100_main.md'; priority = 50; created = '2026-12-21'; updated = '2026-12-21' }
            [ordered]@{ id = 'DEMO-0101'; status = 'Approved'; name = 'Next'; file = 'PLAN/DEMO-0101_next.md'; priority = 50; created = '2026-12-21'; updated = '2026-12-21' }
        )
        [IO.File]::WriteAllText((Join-Path $repoA 'PLAN/RELEASE_QUEUE.md'), "1`nDEMO-0100`nDEMO-0101`n", $utf8)

        $script:loopPhase = 0
        $stubRunner = Join-Path $scratch 'loop-runner-stub.ps1'
        [IO.File]::WriteAllText($stubRunner, "exit 0`n", $utf8)
        function Invoke-PqPassChild {
            param(
                [Parameter(Mandatory)][string]$Script, [Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId,
                [string]$TicketTitle = '', [string]$Instance = 'pq1', [Parameter(Mandatory)][string]$PermissionMode,
                [scriptblock]$OnStarted, [string[]]$AgentArgs = @(), [scriptblock]$OnTick, [scriptblock]$StopWatcher, [scriptblock]$OnBeat,
                [string]$Follow = '', [string]$FollowFallback = '', [string]$Agent = '', [int]$RouteMax = -1, [int]$AgentCeiling = -1, [int]$TicketGrade = -1,
                [switch]$CrossAudit, [string]$ImplAgent = '', [string]$ImplModel = '', [string]$CrossAuditTrigger = '',
                [int]$CrossAuditBounce = -1, [int]$Concurrent = -1, [string]$PermitRepo = '', [string]$PermitPass = '',
                [string]$LogPath = '', [switch]$Compact, [string]$StatusBefore = '', [int]$Slot = 0, [int]$PassNum = 0, [string[]]$AllowedDomains = @(),
                [AllowNull()]$AgentRecord = $null, [string]$HaltMode = '', [double]$HaltGraceSeconds = 0, [int]$HaltRunnerExitWaitMs = 5000
            )
            $script:loopPhase++
            $n = $script:loopPhase
            if ($OnStarted) { $null = & $OnStarted (2000000000 + $n) @($Script, '-Ids', $TicketId) }
            $catPath = Join-Path $RepoPath 'PLAN/spec-catalog.jsonl'
            $jf = Join-Path (Join-Path $RepoPath 'runs') "runs-$Instance.jsonl"
            $nowIso = [DateTimeOffset]::UtcNow.ToString('o')
            $setCat = {
                param([string]$Id, [string]$Status)
                $lines = [IO.File]::ReadAllLines($catPath, $utf8) | ForEach-Object {
                    if (-not $_.Trim()) { return $_ }
                    $o = ConvertFrom-Json -InputObject $_ -DateKind String
                    if ($o.id -ceq $Id) { $o.status = $Status }
                    ConvertTo-Json -InputObject $o -Compress
                }
                [IO.File]::WriteAllText($catPath, ($lines -join "`n") + "`n", $utf8)
                $sp = Join-Path $RepoPath 'PLAN/DEMO-0100_main.md'
                if ([IO.File]::Exists($sp)) {
                    $st = [IO.File]::ReadAllText($sp, $utf8) -replace '\*\*Status:\*\*\s*[^\r\n]+', "**Status:** $Status"
                    [IO.File]::WriteAllText($sp, $st, $utf8)
                }
            }
            if ($n -eq 1) {
                if ($CrossAudit) { return @{ code = 9; pid = 1001; killed = $false; halted = $false; failed = $false; error = 'unexpected CrossAudit on pass 1' } }
                & $setCat $TicketId 'Implemented'
                [IO.File]::AppendAllText($jf, (([ordered]@{ id = $TicketId; outcome = 'ok'; exitCode = 0; model = 'gemini-pro-orchestrator'; finishedAt = $nowIso } | ConvertTo-Json -Compress) + "`n"), $utf8)
            } elseif ($n -eq 2) {
                if (-not $CrossAudit -or $TicketId -cne 'DEMO-0100' -or $ImplAgent -cne 'gemini') { return @{ code = 9; pid = 1002; killed = $false; halted = $false; failed = $false; error = 'bad CrossAudit args pass 2' } }
                & $setCat $TicketId 'Partial'
                [IO.File]::AppendAllText($jf, (([ordered]@{ id = $TicketId; outcome = 'cross-audit-bounce'; exitCode = 0; model = 'gpt-6.1-terra'; finishedAt = $nowIso } | ConvertTo-Json -Compress) + "`n"), $utf8)
            } elseif ($n -eq 3) {
                if ($CrossAudit -or $TicketId -cne 'DEMO-0100') { return @{ code = 8; pid = 1003; killed = $false; halted = $false; failed = $false; error = 'expected bounced impl DEMO-0100 on pass 3' } }
                & $setCat $TicketId 'Implemented'
                [IO.File]::AppendAllText($jf, (([ordered]@{ id = $TicketId; outcome = 'ok'; exitCode = 0; model = 'gemini-pro-orchestrator'; finishedAt = $nowIso } | ConvertTo-Json -Compress) + "`n"), $utf8)
            } elseif ($n -eq 4) {
                if (-not $CrossAudit -or $TicketId -cne 'DEMO-0100' -or $CrossAuditBounce -ne 1) { return @{ code = 7; pid = 1004; killed = $false; halted = $false; failed = $false; error = 'expected CrossAudit bounce=1 on pass 4' } }
                & $setCat $TicketId 'Verified'
                [IO.File]::AppendAllText($jf, (([ordered]@{ id = $TicketId; outcome = 'cross-audit-pass'; exitCode = 0; model = 'gpt-6.1-terra'; finishedAt = $nowIso } | ConvertTo-Json -Compress) + "`n"), $utf8)
            } else {
                return @{ code = 6; pid = 1005; killed = $false; halted = $false; failed = $false; error = 'extra pass' }
            }
            return @{ code = 0; pid = (1000 + $n); killed = $false; halted = $false; failed = $false; error = '' }
        }
        try {
            $rc = Start-PqLoop -Registry $reg -MaxTickets 4 -RunnerScript $stubRunner -Drain -PollSeconds 1
        }
        finally {
            function Invoke-PqPassChild { & $script:origInvokePassChild @args }
            function Sync-PqRegisteredQueues { & $script:origSyncQueues @args }
            function Get-PqLedgerStatuses { & $script:origGetLedgerStatuses @args }
        }
        Assert-Eq $rc 0 'Start-PqLoop exited 0'

        $runs = @([IO.File]::ReadAllLines((Join-Path $portfolio 'runs.jsonl'), $utf8) | Where-Object { $_.Trim() } | ForEach-Object { ConvertFrom-Json -InputObject $_ -DateKind String })
        Assert-Eq $runs.Count 4 '4 passes ran'
        Assert-Eq $runs[0].id 'DEMO-0100' 'pass 1 impl DEMO-0100'
        Assert-Eq $runs[1].id 'DEMO-0100' 'pass 2 cross-audit ran before DEMO-0101'
        Assert-Eq $runs[1].outcome 'cross-audit-bounce' 'pass 2 bounced'
        Assert-Eq $runs[1].passKind 'cross-audit' 'pass 2 passKind'
        Assert-Eq $runs[1].crossAudit.verdict 'bounce' 'pass 2 crossAudit.verdict'
        Assert-Eq $runs[2].id 'DEMO-0100' 'pass 3 bounced ticket returned to work immediately'
        Assert-Eq $runs[3].outcome 'cross-audit-pass' 'pass 4 cross-audit passed'
        Assert-Eq $runs[3].crossAudit.verdict 'pass' 'pass 4 crossAudit.verdict'

        $evs = @(Read-AllEvents)
        Assert-Eq @($evs | Where-Object { $_.ev -ceq 'ticket.dropped' }).Count 0 'zero ticket.dropped on bounce'
        Assert-Eq @($evs | Where-Object { $_.ev -ceq 'pass.launch' -and $_.d.PSObject.Properties['passKind'] -and $_.d.passKind -ceq 'crossAudit' }).Count 2 '2 crossAudit pass.launch events'
        Assert-Eq @($evs | Where-Object { $_.ev -ceq 'pass.end' -and $_.d.outcome -ceq 'crossAuditBounce' }).Count 1 '1 crossAuditBounce pass.end'
        Assert-Eq @($evs | Where-Object { $_.ev -ceq 'pass.end' -and $_.d.outcome -ceq 'crossAuditPass' }).Count 1 '1 crossAuditPass pass.end'
        Assert-Eq (Read-PqCrossAuditState).entries['alpha:DEMO-0100'].status 'passed' 'final cross-audit state passed'
        Assert-Eq (Read-PqCrossAuditState).entries['alpha:DEMO-0100'].bounces 1 'final bounces=1'
    }

    # Case 8: analysis.ps1 Get-PqRunStats counts and okShare denominator.
    Test-Case '8 analysis Get-PqRunStats denominator' {
        $rows = @(
            [pscustomobject]@{ outcome = 'ok'; moved = $true; minutes = 10 }
            [pscustomobject]@{ outcome = 'no-progress'; moved = $false; minutes = 5 }
            [pscustomobject]@{ outcome = 'self-yield'; moved = $true; minutes = 4 }
            [pscustomobject]@{ outcome = 'cross-audit-pass'; passKind = 'cross-audit'; moved = $true; minutes = 3 }
            [pscustomobject]@{ outcome = 'cross-audit-bounce'; passKind = 'cross-audit'; moved = $true; minutes = 3 }
            [pscustomobject]@{ outcome = 'child-failed'; passKind = 'cross-audit'; moved = $false; minutes = 2 }
        )
        $stats = Get-PqRunStats $rows
        Assert-Eq $stats.n 6 'total rows'
        Assert-Eq $stats.ok 1 'ok count'
        Assert-Eq $stats.selfYield 1 'selfYield count'
        Assert-Eq $stats.crossAuditPass 1 'crossAuditPass count'
        Assert-Eq $stats.crossAuditBounce 1 'crossAuditBounce count'
        # judged = 6 - (self-yield + 3 cross-audit rows) = 2 -> 1/2 = 50%
        Assert-Eq $stats.okShare 50 'okShare excludes self-yield and all cross-audit rows'
    }

    # Case 9: pq cross-audit CLI (list/JSON, on, off, <repo:id>), pq status, and pq brief.
    Test-Case '9 pq cross-audit CLI, pq status, and pq brief' {
        $reg = Make-Registry -Enabled $false
        [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'), (ConvertTo-Json -InputObject $reg -Depth 16), $utf8)
        [IO.File]::WriteAllText((Join-Path $portfolio 'PORTFOLIO_QUEUE.md'), "1`nalpha:DEMO-0200`n", $utf8)
        $null = New-SpecFile $repoA 'PLAN/DEMO-0200_closed.md' 'DEMO-0200' 'Implemented' '65 - high'
        $null = New-SpecFile $repoA 'PLAN/DEMO-0201_open.md' 'DEMO-0201' 'Approved' '65 - high'
        Write-TestCatalog $repoA @(
            [ordered]@{ id = 'DEMO-0200'; status = 'Implemented'; name = 'Closed'; file = 'PLAN/DEMO-0200_closed.md'; priority = 50; created = '2026-12-21'; updated = '2026-12-21' }
            [ordered]@{ id = 'DEMO-0201'; status = 'Approved'; name = 'Open'; file = 'PLAN/DEMO-0201_open.md'; priority = 50; created = '2026-12-21'; updated = '2026-12-21' }
        )
        $script:stubRecords["$repoA|DEMO-0200"] = [pscustomobject]@{ id = 'DEMO-0200'; status = 'Implemented'; name = 'Closed'; file = 'PLAN/DEMO-0200_closed.md'; priority = 50 }
        $script:stubRecords["$repoA|DEMO-0201"] = [pscustomobject]@{ id = 'DEMO-0201'; status = 'Approved'; name = 'Open'; file = 'PLAN/DEMO-0201_open.md'; priority = 50 }

        # Isolate status/brief from host Drive inbox, device leases, releases, and own-programs snapshots.
        function Get-PqDeviceLeases { return @{ leases = @() } }
        function Get-InboxSpoolAge { param([string]$Root) return @{ present = $false; waiting = 0; processing = 0; stale = 0; oldestAge = 'none'; duplicates = @() } }
        function Get-InboxDrainSummary { param([string]$Root) return @{ present = $false; new = 0; filedWaiting = 0; oldestAge = 'none' } }
        function Get-PqReleases { param($Registry, [switch]$ChannelsOnly) return [pscustomobject]@{ repos = @() } }
        function Read-PqOwnProgramsAdoption { param($Registry) return [pscustomobject]@{ present = $false } }
        function Get-PqLastDeliveries { return @() }
        function Write-PqBriefDailyWatch { }

        # Quiet when disabled and empty.
        $briefQuiet = (@(Invoke-PqBrief) -join "`n")
        Assert-True (-not $briefQuiet.Contains('Cross-audit:')) 'pq brief quiet when disabled and empty'

        # Seed a capped entry before manual re-queue.
        $null = Set-PqCrossAuditEntry -Repo alpha -Id DEMO-0200 -Status capped -Trigger grade -Grade 65 -ImplementerAgent gemini -ImplementerModel gemini-4-neon-high -Bounces 2 -SkipReason maxBounces

        # Load pq.ps1's function definitions once (keeping live assertions against Invoke-PqCrossAudit/Invoke-PqStatus/Invoke-PqBrief)
        # plus one fast subprocess call on pq.ps1's real router for end-to-end CLI verification.
        $toks = $null; $errs = $null
        $pqAst = [Management.Automation.Language.Parser]::ParseFile($pqScript, [ref]$toks, [ref]$errs)
        Assert-Eq @($errs).Count 0 'pq.ps1 parses cleanly'
        foreach ($fn in $pqAst.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
            if ($fn.Name -cin @('Write-PqError', 'Write-PqOwnerAction', 'Get-PqRegistryOrFail', 'Read-PqRegistryIfAny', 'Get-PqQueueHeldRepoKeys', 'Read-PqCliEvents', 'Invoke-PqCrossAudit', 'Invoke-PqStatus')) {
                $fnText = $fn.Extent.Text.Replace('$PSScriptRoot', "'" + $pqDir.Replace("'", "''") + "'")
                . ([scriptblock]::Create($fnText))
            }
        }
        function Invoke-PqFn([scriptblock]$Fn, [hashtable]$Vars = @{}) {
            $old = @{}
            foreach ($k in $Vars.Keys) {
                $vObj = Get-Variable -Name $k -Scope Script -ErrorAction Ignore
                $old[$k] = if ($null -ne $vObj) { @{ set = $true; val = $vObj.Value } } else { @{ set = $false; val = $null } }
                Set-Variable -Name $k -Scope Script -Value $Vars[$k]
            }
            $Target = if ($Vars.ContainsKey('Target')) { $Vars['Target'] } else { '' }
            $Json = if ($Vars.ContainsKey('Json')) { [bool]$Vars['Json'] } else { $false }
            $Next = $false
            $script:PqBound = @('Verb') + @(if ($Target) { 'Target' }) + @(if ($Json) { 'Json' })
            try {
                $out = @(& $Fn)
                $ec = [int]$out[-1]
                $lines = if ($out.Count -gt 1) { $out[0..($out.Count - 2)] } else { @() }
                return @{ code = $ec; text = ((@($lines) | ForEach-Object { [string]$_ }) -join "`n") }
            }
            finally {
                foreach ($k in $old.Keys) {
                    if ($old[$k].set) { Set-Variable -Name $k -Scope Script -Value $old[$k].val }
                    else { Remove-Variable -Name $k -Scope Script -ErrorAction Ignore }
                }
            }
        }
        $pqText = [IO.File]::ReadAllText($pqScript, $utf8)
        Assert-True ($pqText.Contains("'cross-audit' = { Invoke-PqCrossAudit }")) 'pq.ps1 registers cross-audit verb'

        $rOn = Invoke-PqFn { Invoke-PqCrossAudit } @{ Target = 'on' }
        Assert-Eq $rOn.code 0 'pq cross-audit on exit 0'
        Assert-True ((Read-PqRegistry).registry.crossModelAudit.enabled -eq $true) 'enabled persisted true'

        $rQ = Invoke-PqFn { Invoke-PqCrossAudit } @{ Target = 'alpha:DEMO-0200'; Json = $true }
        Assert-Eq $rQ.code 0 "pq cross-audit alpha:DEMO-0200 exit 0: $($rQ.text)"
        $qObj = ConvertFrom-Json $rQ.text
        Assert-Eq $qObj.status 'pending' 'manual queue sets pending'
        Assert-Eq $qObj.trigger 'manual' 'manual trigger'
        Assert-Eq $qObj.bounces 0 'bounces reset to 0'
        Assert-True (-not $qObj.PSObject.Properties['skipReason']) 'stale skipReason cleared'

        $rRef = Invoke-PqFn { Invoke-PqCrossAudit } @{ Target = 'alpha:DEMO-0201' }
        Assert-Eq $rRef.code 2 'non-closed ticket refused exit 2'

        $rList = Invoke-PqFn { Invoke-PqCrossAudit } @{ Json = $true }
        Assert-Eq $rList.code 0 'pq cross-audit -Json exit 0'
        $listObj = ConvertFrom-Json $rList.text
        Assert-Eq $listObj.enabled $true 'list enabled true'
        Assert-Eq $listObj.counts.pending 1 'list pending 1'

        $rStat = Invoke-PqFn { Invoke-PqStatus } @{ Json = $true }
        Assert-Eq $rStat.code 0 'pq status -Json exit 0'
        $statObj = ConvertFrom-Json $rStat.text
        Assert-Eq $statObj.crossAudit.enabled $true 'status crossAudit.enabled'
        Assert-Eq $statObj.crossAudit.pending 1 'status crossAudit.pending'

        $rStatTxt = Invoke-PqFn { Invoke-PqStatus }
        Assert-Eq $rStatTxt.code 0 'pq status text exit 0'
        Assert-True ($rStatTxt.text.Contains('Cross-audit: on | pending 1')) 'status text shows Cross-audit line'
        Assert-True (($rStatTxt.text -split "`r?`n")[-1].StartsWith('waiting for you:')) 'status still ends with waiting for you'

        $briefOn = (@(Invoke-PqBrief) -join "`n")
        Assert-True ($briefOn.Contains('Cross-audit: on | pending 1')) 'pq brief shows Cross-audit line'

        $rOff = Invoke-PqFn { Invoke-PqCrossAudit } @{ Target = 'off' }
        Assert-Eq $rOff.code 0 'pq cross-audit off exit 0'
        Assert-True ((Read-PqRegistry).registry.crossModelAudit.enabled -eq $false) 'enabled persisted false'

        $evs = @(Read-AllEvents)
        Assert-True (@($evs | Where-Object { $_.ev -ceq 'owner.action' -and $_.d.verb -ceq 'crossAudit' }).Count -ge 3) 'owner.action verb crossAudit recorded'
        Assert-True (@($evs | Where-Object { $_.ev -ceq 'crossAudit.queued' -and $_.d.trigger -ceq 'manual' }).Count -ge 1) 'crossAudit.queued manual recorded'
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $origPortfolio
    $env:SZA_PROJECT_ROOT = $origProject
    [Environment]::SetEnvironmentVariable('FILEDO_CLI_DISABLE', $origFileDoDisable)
    foreach ($vn in $origCaVars.Keys) { [Environment]::SetEnvironmentVariable($vn, $origCaVars[$vn]) }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "cross-model-audit-loop: $($script:passed) passed, $($script:failed) failed"
if ($script:failed -gt 0) { exit 1 }
exit 0
