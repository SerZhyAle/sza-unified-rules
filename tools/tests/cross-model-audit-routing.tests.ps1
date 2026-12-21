#requires -Version 7.0
# Fast tests for TASK-FLOW 0.74 section 50 items A, B, and C (EVENTS.md section 25):
# crossModelAudit registry validation/defaults, crossAudit path/events, qualification triggers and bounce cap,
# tiered independent reviewer selection, cheap-audit cap bypass, and atomic state store pruning.
#
# Touches only a throwaway directory under the system temp folder (SZA_PORTFOLIO_ROOT points there).
# No external CLI or model is launched; live count, pipeline form, and weekly probe are stubbed.
#
# Cases:
#   1  standalone dot-source of cross-audit.ps1 under strict mode
#   2  registry: crossModelAudit defaults (document unmutated), Get-PqCrossAuditConfig, CrossModelAuditInvalid
#   3  paths and events: crossAudit -> run\cross-audit.json, crossAudit.queued and crossAudit.done sorted and unique
#   4  Last Audit section extraction: plain/numbered headings, fenced code skipped, missing file
#   5  Test-PqCrossAuditQualifies: grade >= 50, check-free Implemented, both, low-grade with checks excluded,
#      non-active/non-closing/non-ok/isCrossAudit/disabled, bare existence ignored, bounce cap
#   6  cheap-audit cap bypass: -CrossAudit lifts PqAgyAuditMaxScore and Claude PqClaudeShapeStatuses downgrades
#   7  Select-PqCrossAuditAgent: distinct provider preference, sameAgent/sameModel exclusion, same-provider
#      stronger tier fallback, noOpus/allowSameProviderStronger, metered exclusion/opt-in, defer vs permanent skip
#   8  state store: atomic write (UTF-8 no BOM, LF), merge semantics, skipReason clear on re-queue, pending order,
#      terminal pruning to newest 500 while retaining all pending entries
param([switch]$KeepScratch)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$crossAuditLib = Join-Path $harness 'portfolio/lib/cross-audit.ps1'

# Dot-source cross-audit.ps1 alone to verify its own load guards pull in every dependency.
. $crossAuditLib

# Stubs: no agent is launched, no live worker exists, pipeline form succeeds unless listed, weekly probe is controlled.
$script:live = @{}
$script:noForm = @()
$script:PqClaudeWeeklyProbeOverride = $null
function Get-PqAgentLiveCount([Parameter(Mandatory)][string]$Name) {
    if ($script:live.ContainsKey($Name)) { return [int]$script:live[$Name] }
    return 0
}
function Get-PqAgentPrompt {
    param([Parameter(Mandatory)]$Agent, [Parameter(Mandatory)][string]$RepoPath)
    if ($script:noForm -ccontains [string]$Agent.name) { return @{ ok = $false; template = $null; why = 'noPipelineForm' } }
    return @{ ok = $true; template = 'audit {id}'; why = $null }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-cross-audit-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)
$origEnv = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = $scratch
$weeklyCache = Join-Path (Join-Path $scratch 'run') 'claude-weekly.json'
$failed = 0

function Clear-TestState {
    $script:live = @{}
    $script:noForm = @()
    $script:PqClaudeWeeklyProbeOverride = $null
    Reset-PqClock
    if ([IO.File]::Exists($weeklyCache)) { [IO.File]::Delete($weeklyCache) }
    $caFile = Get-PqPath -Kind crossAudit
    if ([IO.File]::Exists($caFile)) { [IO.File]::Delete($caFile) }
    foreach ($n in @('claude', 'claude-api', 'codex', 'gemini', 'gemini-claude', 'zai', 'other')) {
        $null = Remove-PqAgentHold -Name $n
    }
}
function Test-Case([string]$Name, [scriptblock]$Body) {
    Clear-TestState
    try { & $Body; Write-Host "PASS $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red }
}
function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Assert-True([bool]$Cond, [string]$What) {
    if (-not $Cond) { throw $What }
}
function Get-Why($Pick, [string]$From) {
    return (@($Pick.fallbacks | Where-Object { $_.from -ceq $From }) | ForEach-Object { $_.why }) -join ','
}

$gemini = [pscustomobject]@{
    name = 'gemini'; command = 'agy'; model = 'gemini-4-neon-high'; effort = 'default'; maxParallel = 2; costTier = 'subscription'
    argsTemplate = @('--model', '{model}', '--dangerously-skip-permissions', '--print', '{prompt}')
    routes = @(
        [pscustomobject]@{ max = 29; model = 'gemini-helium-high' }
        [pscustomobject]@{ max = 49; model = 'gemini-4-neon-medium' }
        [pscustomobject]@{ max = 59; model = 'gemini-4-neon-high' }
        [pscustomobject]@{ max = 89; model = 'gemini-pro-orchestrator-neon' }
        [pscustomobject]@{ max = 100; model = 'gemini-pro-orchestrator' }
    )
}
$gemClaude = [pscustomobject]@{
    name = 'gemini-claude'; command = 'agy'; model = 'claude-sonnet-5-5-high'; effort = 'default'; maxParallel = 2; costTier = 'subscription'
    argsTemplate = @('--model', '{model}', '--dangerously-skip-permissions', '--print', '{prompt}')
    routes = @(
        [pscustomobject]@{ max = 49; model = 'claude-sonnet-5-5-medium' }
        [pscustomobject]@{ max = 59; model = 'claude-sonnet-5-5-high' }
        [pscustomobject]@{ max = 100; model = 'claude-opus-5-5-high' }
    )
}
$codex = [pscustomobject]@{
    name = 'codex'; command = 'node'; model = 'gpt-6.1-terra'; effort = 'xhigh'; maxParallel = 2; costTier = 'subscription'
}
$claude = [pscustomobject]@{
    name = 'claude'; command = 'claude'; maxParallel = 5; costTier = 'subscription'
    modelByComplexity = [pscustomobject]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' }
    routes = @(
        [pscustomobject]@{ max = 29; model = 'haiku' }
        [pscustomobject]@{ max = 59; model = 'sonnet'; effort = 'high' }
        [pscustomobject]@{ max = 100; model = 'opus'; effort = 'max' }
    )
}
$api = [pscustomobject]@{
    name = 'claude-api'; command = 'claude'; model = 'sonnet'; effort = 'high'; maxParallel = 2; costTier = 'metered'
}

try {
    Test-Case '1 standalone dot-source' {
        foreach ($fn in @('Read-PqCrossAuditState', 'Write-PqCrossAuditState', 'Set-PqCrossAuditEntry', 'Get-PqPendingCrossAudits', 'Test-PqCrossAuditQualifies', 'Select-PqCrossAuditAgent', 'Get-PqCrossAuditConfig')) {
            Assert-True ($null -ne (Get-Command $fn -ErrorAction SilentlyContinue)) "missing function $fn"
        }
    }

    Test-Case '2 registry validation and defaults' {
        $regFile = Join-Path $scratch 'repos.json'
        $baseDoc = [ordered]@{ schemaVersion = '1.0'; gradeScale = 100; repos = @(); agents = @($codex); agentOrder = @('codex') }
        [IO.File]::WriteAllText($regFile, ($baseDoc | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
        $read = Read-PqRegistry -Path $regFile
        Assert-True $read.ok "base registry should validate: $(@($read.errors | ForEach-Object { $_.message }) -join '; ')"
        Assert-True (-not (Test-PqHasKey $read.document 'crossModelAudit')) 'Read-PqRegistry must not mutate document'
        $d = $read.registry.crossModelAudit
        Assert-Eq "$($d.enabled)/$($d.minGrade)/$($d.auditCheckFreeImplemented)/$($d.allowSameProviderStronger)/$($d.allowMetered)/$($d.maxBounces)" 'False/50/True/True/False/2' 'applied defaults'

        $nullCfg = Get-PqCrossAuditConfig -Registry $null
        Assert-Eq "$($nullCfg.enabled)/$($nullCfg.minGrade)/$($nullCfg.maxBounces)" 'False/50/2' 'null registry defaults'

        $partialDoc = [pscustomobject][ordered]@{
            schemaVersion = '1.0'; gradeScale = 100; repos = @()
            crossModelAudit = [pscustomobject][ordered]@{ enabled = $true; minGrade = 60; extraKey = 'kept' }
        }
        $chkPartial = Test-PqRegistry -Registry $partialDoc
        Assert-True $chkPartial.ok "partial crossModelAudit should validate: $(@($chkPartial.errors | ForEach-Object { $_.message }) -join '; ')"
        $pCfg = Get-PqCrossAuditConfig -Registry $partialDoc
        Assert-Eq "$($pCfg.enabled)/$($pCfg.minGrade)/$($pCfg.auditCheckFreeImplemented)/$($pCfg.allowSameProviderStronger)/$($pCfg.allowMetered)/$($pCfg.maxBounces)" 'True/60/True/True/False/2' 'partial config merged with defaults'

        $nonObj = Test-PqRegistry -Registry ([pscustomobject][ordered]@{ schemaVersion = '1.0'; repos = @(); crossModelAudit = 'yes' })
        Assert-True (-not $nonObj.ok -and @($nonObj.errors | Where-Object { $_.name -ceq 'CrossModelAuditInvalid' }).Count -eq 1) 'non-object crossModelAudit must fail'
        [IO.File]::WriteAllText($regFile, '{"schemaVersion":"1.0","repos":[],"crossModelAudit":[]}', [Text.UTF8Encoding]::new($false))
        $readBad = Read-PqRegistry -Path $regFile
        Assert-True (-not $readBad.ok -and @($readBad.errors | Where-Object { $_.name -ceq 'CrossModelAuditInvalid' }).Count -eq 1) 'array crossModelAudit must fail without throwing'

        $badCases = @(
            @{ enabled = 'true' }
            @{ auditCheckFreeImplemented = 1 }
            @{ allowSameProviderStronger = 'no' }
            @{ allowMetered = 0 }
            @{ minGrade = -1 }
            @{ minGrade = 101 }
            @{ minGrade = 50.5 }
            @{ minGrade = '50' }
            @{ minGrade = $true }
            @{ maxBounces = 0 }
            @{ maxBounces = 6 }
            @{ maxBounces = 2.5 }
            @{ maxBounces = '2' }
            @{ maxBounces = $false }
        )
        foreach ($bc in $badCases) {
            $doc = [pscustomobject][ordered]@{ schemaVersion = '1.0'; repos = @(); crossModelAudit = ([pscustomobject]$bc) }
            $chk = Test-PqRegistry -Registry $doc
            $label = ($bc | ConvertTo-Json -Compress)
            Assert-True (-not $chk.ok -and @($chk.errors | Where-Object { $_.name -ceq 'CrossModelAuditInvalid' }).Count -eq 1) "malformed $label must fail with CrossModelAuditInvalid"
        }
    }

    Test-Case '3 path and events' {
        $expected = Join-Path (Join-Path $scratch 'run') 'cross-audit.json'
        Assert-Eq (Get-PqPath -Kind crossAudit) $expected 'crossAudit path'
        $names = @(Get-PqEventNames)
        Assert-True ($names -ccontains 'crossAudit.queued') 'missing crossAudit.queued'
        Assert-True ($names -ccontains 'crossAudit.done') 'missing crossAudit.done'
        Assert-True (Test-PqEventName 'crossAudit.queued') 'Test-PqEventName queued'
        Assert-True (Test-PqEventName 'crossAudit.done') 'Test-PqEventName done'
        $distinct = @($names | Select-Object -Unique)
        Assert-Eq $distinct.Count $names.Count 'event names must be unique'
        $sorted = [string[]]@($names)
        [Array]::Sort($sorted, [StringComparer]::Ordinal)
        Assert-Eq ($sorted -join ',') ($names -join ',') 'event names must be ordinally sorted'
    }

    Test-Case '4 Last Audit section extraction' {
        $lines = @(
            '# SPEC',
            '```markdown',
            '## Last Audit',
            'fenced decoy',
            '```',
            '## 6. Last Audit',
            '**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 0 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0',
            '### Checks run',
            '- `pwsh -NoProfile -File tools/check-rules.ps1` - exit 0',
            '## 7. Next',
            '- `pwsh -NoProfile -File tools/never.ps1` - exit 0'
        )
        $got = @(Get-PqLastAuditSectionLines -SpecLines $lines)
        Assert-Eq $got.Count 3 'should extract 3 lines between ## 6. Last Audit and ## 7. Next'
        Assert-True (($got -join "`n") -notmatch 'decoy|never') 'fenced decoy or next section leaked'
        $missing = @(Get-PqLastAuditSectionLines -SpecPath (Join-Path $scratch 'does-not-exist.md'))
        Assert-Eq $missing.Count 0 'missing spec file returns empty array'
    }

    Test-Case '5 qualification triggers and bounce cap' {
        $regOff = [pscustomobject]@{ crossModelAudit = [pscustomobject]@{ enabled = $false } }
        $qOff = Test-PqCrossAuditQualifies -Registry $regOff -StatusBefore 'In Progress' -StatusAfter 'Implemented' -Outcome 'ok' -Grade 80
        Assert-Eq "$($qOff.qualifies)/$($qOff.why)" 'False/disabled' 'disabled'

        $regOn = [pscustomobject]@{ crossModelAudit = [pscustomobject]@{ enabled = $true; minGrade = 50; auditCheckFreeImplemented = $true; maxBounces = 2 } }
        Assert-Eq (Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'In Progress' -StatusAfter 'Implemented' -Outcome 'ok' -Grade 80 -IsCrossAudit).why 'isCrossAudit' 'cross-audit pass skipped'
        Assert-Eq (Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'In Progress' -StatusAfter 'Implemented' -Outcome 'no-progress' -Grade 80).why 'outcomeNotOk' 'non-ok skipped'
        Assert-Eq (Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'Implemented' -StatusAfter 'Verified' -Outcome 'ok' -Grade 80).why 'statusBeforeNotActive' 'non-active skipped'
        Assert-Eq (Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'In Progress' -StatusAfter 'Partial' -Outcome 'ok' -Grade 80).why 'statusAfterNotClosing' 'non-closing skipped'

        $withCheck = @('**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 0 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0', '- `pwsh -NoProfile -File tools/check-rules.ps1` - exit 0')
        $noCheck = @('**Counts:** PASS 0 | WARN 0 | FAIL 0 | MANUAL 0 | UNCHECKABLE 0 | EXEMPT 1 | RELEASE 0', 'No fast check applies: prose-only documentation update with no runtime script')
        $bareOnly = @('**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 0 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0', '- `Test-Path tools/a.ps1` - exit 0')

        $q50 = Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'In Progress' -StatusAfter 'Implemented' -Outcome 'ok' -Grade 50 -AuditLines $withCheck
        Assert-Eq "$($q50.qualifies)/$($q50.trigger)/$($q50.executed)" 'True/grade/1' 'grade 50 with check'

        $qUndecl = Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'Draft' -StatusAfter 'Verified' -Outcome 'ok' -Grade -1
        Assert-Eq "$($qUndecl.qualifies)/$($qUndecl.trigger)/$($qUndecl.grade)" 'True/grade/50' 'undeclared grade defaults to 50'

        $qBoth = Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'Partial' -StatusAfter 'Implemented' -Outcome 'ok' -Grade 70 -AuditLines $noCheck
        Assert-Eq "$($qBoth.qualifies)/$($qBoth.trigger)/$($qBoth.executed)" 'True/both/0' 'high grade and check-free Implemented'

        $qCf = Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'In Progress' -StatusAfter 'Implemented' -Outcome 'ok' -Grade 30 -AuditLines $noCheck
        Assert-Eq "$($qCf.qualifies)/$($qCf.trigger)/$($qCf.executed)" 'True/checkFreeImplemented/0' 'low-grade check-free Implemented'

        $specFile = Join-Path $scratch 'T0001_cf.md'
        [IO.File]::WriteAllText($specFile, "# T0001`n`n## Last Audit`n`nNo fast check applies: documentation wording only without executable behavior`n", [Text.UTF8Encoding]::new($false))
        $qCfFile = Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'Approved' -StatusAfter 'Implemented' -Outcome 'ok' -Grade 20 -SpecPath $specFile
        Assert-Eq "$($qCfFile.qualifies)/$($qCfFile.trigger)/$($qCfFile.executed)" 'True/checkFreeImplemented/0' 'check-free read from SpecPath'

        $qBare = Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'In Progress' -StatusAfter 'Implemented' -Outcome 'ok' -Grade 25 -AuditLines $bareOnly
        Assert-Eq "$($qBare.qualifies)/$($qBare.trigger)/$($qBare.executed)" 'True/checkFreeImplemented/0' 'bare Test-Path ignored so Executed==0'

        $qLowWithCheck = Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'In Progress' -StatusAfter 'Implemented' -Outcome 'ok' -Grade 30 -AuditLines $withCheck
        Assert-Eq "$($qLowWithCheck.qualifies)/$($qLowWithCheck.why)/$($qLowWithCheck.executed)" 'False/belowThreshold/1' 'low-grade with executed check stays single-pass'

        $qLowVerified = Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'In Progress' -StatusAfter 'Verified' -Outcome 'ok' -Grade 30 -AuditLines @()
        Assert-Eq "$($qLowVerified.qualifies)/$($qLowVerified.why)" 'False/belowThreshold' 'check-free trigger applies to Implemented only'

        $regNoCf = [pscustomobject]@{ crossModelAudit = [pscustomobject]@{ enabled = $true; minGrade = 50; auditCheckFreeImplemented = $false; maxBounces = 2 } }
        $qDisabledCf = Test-PqCrossAuditQualifies -Registry $regNoCf -StatusBefore 'In Progress' -StatusAfter 'Implemented' -Outcome 'ok' -Grade 30 -AuditLines $noCheck
        Assert-Eq "$($qDisabledCf.qualifies)/$($qDisabledCf.why)" 'False/belowThreshold' 'auditCheckFreeImplemented false'

        $qBounce1 = Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'Broken' -StatusAfter 'BlockNeedUserTest' -Outcome 'ok' -Grade 60 -Bounces 1
        Assert-Eq "$($qBounce1.qualifies)/$($qBounce1.capped)" 'True/False' 'bounce 1 below cap 2'
        $qBounce2 = Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'Broken' -StatusAfter 'BlockNeedUserTest' -Outcome 'ok' -Grade 60 -Bounces 2
        Assert-Eq "$($qBounce2.qualifies)/$($qBounce2.capped)/$($qBounce2.why)/$($qBounce2.trigger)" 'False/True/maxBounces/grade' 'bounce 2 hits cap 2'
        $qBounce3 = Test-PqCrossAuditQualifies -Registry $regOn -StatusBefore 'Partial' -StatusAfter 'Implemented' -Outcome 'ok' -Grade 30 -Bounces 3 -AuditLines $noCheck
        Assert-Eq "$($qBounce3.qualifies)/$($qBounce3.capped)/$($qBounce3.trigger)" 'False/True/checkFreeImplemented' 'bounce 3 stays capped'
    }

    Test-Case '6 cheap-audit cap bypass' {
        $gPick = @{ agent = 'gemini'; record = $gemini; route = (Get-PqAgentRoute $gemini 95); score = 95; template = $null }
        Assert-Eq (Get-PqPickLaunch $gPick 'Implemented').model 'gemini-4-neon-medium' 'normal Implemented agy cap'
        Assert-Eq (Get-PqPickLaunch $gPick 'Implemented' -CrossAudit).model 'gemini-pro-orchestrator' 'CrossAudit bypasses agy Implemented cap'
        Assert-Eq (Get-PqPickLaunch $gPick 'BlockNeedUserTest' -CrossAudit).model 'gemini-pro-orchestrator' 'CrossAudit bypasses agy BlockNeedUserTest cap'
        $gArgsCap = Get-PqAgentPassArgs $gPick 'Implemented'
        $gArgsFull = Get-PqAgentPassArgs $gPick 'Implemented' -CrossAudit
        Assert-Eq $gArgsCap[$gArgsCap.IndexOf('-Model') + 1] 'gemini-4-neon-medium' 'normal passArgs agy cap'
        Assert-Eq $gArgsFull[$gArgsFull.IndexOf('-Model') + 1] 'gemini-pro-orchestrator' 'CrossAudit passArgs full agy model'

        $cPick = @{ agent = 'claude'; record = $claude; route = (Get-PqAgentRoute $claude 80); score = 80; template = $null }
        Assert-Eq (Get-PqPickLaunch $cPick 'Implemented').model '' 'normal Implemented claude shape cap'
        Assert-Eq (@(Get-PqClaudePassArgs $cPick 'Implemented').Count) 0 'normal Implemented claude passArgs empty'
        $cFull = Get-PqPickLaunch $cPick 'Implemented' -CrossAudit
        Assert-Eq "$($cFull.model)/$($cFull.effort)/$($cFull.routeMax)" 'opus/max/100' 'CrossAudit bypasses claude shape cap'
        $cArgsFull = @(Get-PqClaudePassArgs $cPick 'Implemented' $false -CrossAudit)
        Assert-True (($cArgsFull -join ' ') -match '-ModelPolicy fixed -Model opus' -and ($cArgsFull -join ' ') -match '"effort":"max"') "CrossAudit claude passArgs: $($cArgsFull -join ' ')"
    }

    Test-Case '7 tiered reviewer selection' {
        $regMulti = [pscustomobject]@{
            gradeScale = 100
            crossModelAudit = [pscustomobject]@{ enabled = $true; minGrade = 50; allowSameProviderStronger = $true; allowMetered = $false }
            agents = @($gemini, $codex, $claude, $api)
            agentOrder = @('gemini', 'codex', 'claude', 'claude-api')
        }
        # Distinct provider preferred over same-provider stronger tier.
        $p1 = Select-PqCrossAuditAgent -Registry $regMulti -RepoPath $scratch -Level 'medium' -Score 45 -ImplementerAgent 'gemini' -ImplementerModel 'gemini-4-neon-medium' -ImplementerRouteMax 49
        Assert-Eq "$($p1.agent)/$($p1.tier)/$($p1.model)/$($p1.defer)" 'codex/distinctProvider/gpt-6.1-terra/False' 'distinct provider picked'
        Assert-Eq (Get-Why $p1 'gemini') 'sameAgent' 'implementer excluded in tier 1'

        # Distinct provider gets un-capped full route model on Implemented.
        $pFull = Select-PqCrossAuditAgent -Registry $regMulti -RepoPath $scratch -Level 'hard' -Score 95 -ImplementerAgent 'codex' -ImplementerModel 'gpt-6.1-terra' -ImplementerRouteMax 100 -Status 'Implemented'
        Assert-Eq "$($pFull.agent)/$($pFull.tier)/$($pFull.model)" 'gemini/distinctProvider/gemini-pro-orchestrator' 'distinct gemini bypasses audit cap'

        # sameModel exclusion across distinct agents.
        $cloneCodex = [pscustomobject]@{ name = 'other'; command = 'node'; model = 'gpt-6.1-terra'; effort = 'high'; maxParallel = 2 }
        $regSameModel = [pscustomobject]@{
            gradeScale = 100
            crossModelAudit = [pscustomobject]@{ enabled = $true; allowSameProviderStronger = $false; allowMetered = $false }
            agents = @($codex, $cloneCodex)
            agentOrder = @('codex', 'other')
        }
        $pSm = Select-PqCrossAuditAgent -Registry $regSameModel -RepoPath $scratch -Level 'hard' -Score 80 -ImplementerAgent 'codex' -ImplementerModel 'gpt-6.1-terra' -ImplementerRouteMax 100
        Assert-Eq "$($pSm.agent)/$($pSm.defer)/$($pSm.skipReason)" '/False/noQualifyingReviewer' 'same model excluded permanently'
        Assert-Eq (Get-Why $pSm 'other') 'sameModel' 'sameModel recorded'

        # Unrouted claude resolves modelByComplexity so matching model is not treated as empty/distinct.
        $bareClaude = [pscustomobject]@{ name = 'claude'; command = 'claude'; maxParallel = 5; modelByComplexity = [pscustomobject]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' } }
        $regBareCl = [pscustomobject]@{
            gradeScale = 100
            crossModelAudit = [pscustomobject]@{ enabled = $true; allowSameProviderStronger = $false; allowMetered = $false }
            agents = @($codex, $bareClaude)
            agentOrder = @('codex', 'claude')
        }
        $pClSm = Select-PqCrossAuditAgent -Registry $regBareCl -RepoPath $scratch -Level 'hard' -Score 80 -ImplementerAgent 'codex' -ImplementerModel 'opus' -ImplementerRouteMax 100
        Assert-Eq "$($pClSm.skipReason)/$(Get-Why $pClSm 'claude')" 'noQualifyingReviewer/sameModel' 'unrouted claude resolves modelByComplexity'

        # Same-provider stronger tier fires when distinct non-metered providers are held on limit.
        $until = [DateTimeOffset]::UtcNow.AddHours(2).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        Set-PqAgentHold -Name 'codex' -Source 'log' -Detector 'proven' -Until $until
        Set-PqAgentHold -Name 'claude' -Source 'log' -Detector 'proven' -Until $until
        $pStrong = Select-PqCrossAuditAgent -Registry $regMulti -RepoPath $scratch -Level 'medium' -Score 45 -ImplementerAgent 'gemini' -ImplementerModel 'gemini-4-neon-medium' -ImplementerRouteMax 49
        Assert-Eq "$($pStrong.agent)/$($pStrong.tier)/$($pStrong.model)/$($pStrong.routeMax)" 'gemini/sameProviderStronger/gemini-4-neon-high/59' 'same-provider stronger tier'
        Assert-Eq (Get-Why $pStrong 'claude-api') 'meteredExcluded' 'metered skipped before stronger tier'

        # allowSameProviderStronger false -> defers because codex/claude are temporarily held.
        $regNoStrong = [pscustomobject]@{
            gradeScale = 100
            crossModelAudit = [pscustomobject]@{ enabled = $true; allowSameProviderStronger = $false; allowMetered = $false }
            agents = @($gemini, $codex, $claude, $api)
            agentOrder = @('gemini', 'codex', 'claude', 'claude-api')
        }
        $pDefer = Select-PqCrossAuditAgent -Registry $regNoStrong -RepoPath $scratch -Level 'medium' -Score 45 -ImplementerAgent 'gemini' -ImplementerModel 'gemini-4-neon-medium' -ImplementerRouteMax 49
        Assert-Eq "$($pDefer.agent)/$($pDefer.defer)/$($pDefer.skipReason)" '/True/' 'temporary limit hold defers'

        # allowMetered true allows claude-api as distinct provider.
        $regMetered = [pscustomobject]@{
            gradeScale = 100
            crossModelAudit = [pscustomobject]@{ enabled = $true; allowSameProviderStronger = $true; allowMetered = $true }
            agents = @($gemini, $api)
            agentOrder = @('gemini', 'claude-api')
        }
        $pMet = Select-PqCrossAuditAgent -Registry $regMetered -RepoPath $scratch -Level 'medium' -Score 50 -ImplementerAgent 'gemini' -ImplementerModel 'gemini-4-neon-high' -ImplementerRouteMax 59
        Assert-Eq "$($pMet.agent)/$($pMet.tier)/$($pMet.model)" 'claude-api/distinctProvider/sonnet' 'allowMetered permits claude-api'

        # Permanent skip when only other provider is metered and allowMetered is false, and implementer is already at top tier.
        $regPerm = [pscustomobject]@{
            gradeScale = 100
            crossModelAudit = [pscustomobject]@{ enabled = $true; allowSameProviderStronger = $true; allowMetered = $false }
            agents = @($gemini, $api)
            agentOrder = @('gemini', 'claude-api')
        }
        $pPerm = Select-PqCrossAuditAgent -Registry $regPerm -RepoPath $scratch -Level 'hard' -Score 95 -ImplementerAgent 'gemini' -ImplementerModel 'gemini-pro-orchestrator' -ImplementerRouteMax 100
        Assert-Eq "$($pPerm.agent)/$($pPerm.defer)/$($pPerm.skipReason)" '/False/noQualifyingReviewer' 'permanent noQualifyingReviewer'

        # noOpus blocks same-provider fallback to opus on claude.
        $claudeNoOpus = [pscustomobject]@{
            name = 'claude'; command = 'claude'; maxParallel = 5; noOpus = $true
            modelByComplexity = [pscustomobject]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' }
            routes = @([pscustomobject]@{ max = 59; model = 'sonnet' }, [pscustomobject]@{ max = 100; model = 'opus' })
        }
        $regNoOpus = [pscustomobject]@{
            gradeScale = 100
            crossModelAudit = [pscustomobject]@{ enabled = $true; allowSameProviderStronger = $true; allowMetered = $false }
            agents = @($claudeNoOpus)
            agentOrder = @('claude')
        }
        $pNoOpus = Select-PqCrossAuditAgent -Registry $regNoOpus -RepoPath $scratch -Level 'medium' -Score 50 -ImplementerAgent 'claude' -ImplementerModel 'sonnet' -ImplementerRouteMax 59
        Assert-Eq "$($pNoOpus.defer)/$($pNoOpus.skipReason)/$(Get-Why $pNoOpus 'claude')" 'False/noQualifyingReviewer/sameAgent,noStrongerTier' 'noOpus prevents opus fallback'

        # Temporary weekly reserve and maxParallel defer instead of permanent skip.
        Clear-TestState
        $future = [DateTimeOffset]::UtcNow.AddDays(2)
        $script:PqClaudeWeeklyProbeOverride = { return @{ ok = $true; used = [double]90; resetsAt = $future; why = '' } }
        $claudeRes = [pscustomobject]@{
            name = 'claude'; command = 'claude'; maxParallel = 5; weeklyReservePercent = 20
            modelByComplexity = [pscustomobject]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' }
            routes = @([pscustomobject]@{ max = 100; model = 'opus' })
        }
        $regRes = [pscustomobject]@{
            gradeScale = 100
            crossModelAudit = [pscustomobject]@{ enabled = $true; allowSameProviderStronger = $false; allowMetered = $false }
            agents = @($codex, $claudeRes)
            agentOrder = @('codex', 'claude')
        }
        $pWr = Select-PqCrossAuditAgent -Registry $regRes -RepoPath $scratch -Level 'hard' -Score 80 -ImplementerAgent 'codex' -ImplementerModel 'gpt-6.1-terra' -ImplementerRouteMax 100
        Assert-Eq "$($pWr.defer)/$($pWr.skipReason)/$(Get-Why $pWr 'claude')" 'True//weeklyReserve' 'weeklyReserve defers'

        Clear-TestState
        $script:live = @{ codex = 2 }
        $regBusy = [pscustomobject]@{
            gradeScale = 100
            crossModelAudit = [pscustomobject]@{ enabled = $true; allowSameProviderStronger = $false; allowMetered = $false }
            agents = @($gemini, $codex)
            agentOrder = @('gemini', 'codex')
        }
        $pBusy = Select-PqCrossAuditAgent -Registry $regBusy -RepoPath $scratch -Level 'hard' -Score 80 -ImplementerAgent 'gemini' -ImplementerModel 'gemini-pro-orchestrator-neon' -ImplementerRouteMax 89
        Assert-Eq "$($pBusy.defer)/$($pBusy.skipReason)/$(Get-Why $pBusy 'codex')" 'True//maxParallel' 'maxParallel defers'

        # Implementer removed from agentOrder is never used by Preference 2.
        $regOut = [pscustomobject]@{
            gradeScale = 100
            crossModelAudit = [pscustomobject]@{ enabled = $true; allowSameProviderStronger = $true; allowMetered = $false }
            agents = @($gemini)
            agentOrder = @()
        }
        $pOut = Select-PqCrossAuditAgent -Registry $regOut -RepoPath $scratch -Level 'medium' -Score 45 -ImplementerAgent 'gemini' -ImplementerModel 'gemini-4-neon-medium' -ImplementerRouteMax 49
        Assert-Eq "$($pOut.defer)/$($pOut.skipReason)" 'False/noQualifyingReviewer' 'removed implementer excluded from Preference 2'

        # Same-provider stronger tier must have a model distinct from implementerModel (effort-only rows skipped).
        $effortOnly = [pscustomobject]@{
            name = 'codex'; command = 'node'; model = 'gpt-6.1-terra'; effort = 'high'; maxParallel = 2
            routes = @([pscustomobject]@{ max = 49; effort = 'medium' }, [pscustomobject]@{ max = 100; effort = 'xhigh' })
        }
        $regEo = [pscustomobject]@{
            gradeScale = 100
            crossModelAudit = [pscustomobject]@{ enabled = $true; allowSameProviderStronger = $true; allowMetered = $false }
            agents = @($effortOnly)
            agentOrder = @('codex')
        }
        $pEo = Select-PqCrossAuditAgent -Registry $regEo -RepoPath $scratch -Level 'medium' -Score 45 -ImplementerAgent 'codex' -ImplementerModel 'gpt-6.1-terra' -ImplementerRouteMax 49
        Assert-Eq "$($pEo.defer)/$($pEo.skipReason)" 'False/noQualifyingReviewer' 'effort-only stronger row with same model skipped'

        # Stopped distinct provider defers; noPipelineForm permanently skips.
        $pStop = Select-PqCrossAuditAgent -Registry $regBusy -RepoPath $scratch -Level 'hard' -Score 80 -ImplementerAgent 'gemini' -ImplementerModel 'gemini-pro-orchestrator-neon' -ImplementerRouteMax 89 -Skip @('codex')
        Assert-Eq "$($pStop.defer)/$(Get-Why $pStop 'codex')" 'True/stopped' 'stopped distinct provider defers'
        $script:noForm = @('codex')
        $pNf = Select-PqCrossAuditAgent -Registry $regBusy -RepoPath $scratch -Level 'hard' -Score 80 -ImplementerAgent 'gemini' -ImplementerModel 'gemini-pro-orchestrator-neon' -ImplementerRouteMax 89
        Assert-Eq "$($pNf.defer)/$($pNf.skipReason)/$(Get-Why $pNf 'codex')" 'False/noQualifyingReviewer/noPipelineForm' 'noPipelineForm skips permanently'
    }

    Test-Case '8 atomic state store and pruning' {
        $caPath = Get-PqPath -Kind crossAudit
        $empty = Read-PqCrossAuditState
        Assert-Eq $empty.entries.Count 0 'absent file reads empty'
        Assert-True (-not [IO.File]::Exists($caPath)) 'read must not create file'

        $t0 = [DateTimeOffset]::Parse('2026-12-21T00:00:00Z')
        Set-PqClock { $t0 }
        $e1 = Set-PqCrossAuditEntry -Repo 'alpha' -Id 'A-0001' -Status 'pending' -Trigger 'grade' -Grade 65 -StatusAtClose 'Implemented' -ImplementerAgent 'codex' -ImplementerModel 'gpt-6.1-terra' -ImplementerRouteMax 100 -ImplementerPass 'p1' -Bounces 0
        Set-PqClock { $t0.AddMinutes(5) }
        $e2 = Set-PqCrossAuditEntry -Repo 'beta' -Id 'B-0002' -Status 'pending' -Trigger 'checkFreeImplemented' -Grade 30 -StatusAtClose 'Implemented' -ImplementerAgent 'gemini' -ImplementerModel 'gemini-helium-high' -ImplementerRouteMax 29 -ImplementerPass 'p2' -Bounces 0
        Assert-Eq "$($e1.repo):$($e1.id)/$($e2.trigger)" 'alpha:A-0001/checkFreeImplemented' 'entries written'

        $rawBytes = [IO.File]::ReadAllBytes($caPath)
        Assert-True (-not ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF)) 'must be UTF-8 without BOM'
        Assert-True (-not ($rawBytes -contains [byte]13)) 'must use LF line endings'
        Assert-Eq $rawBytes[-1] 10 'must end with LF'

        $pending = @(Get-PqPendingCrossAudits)
        Assert-Eq ((@($pending | ForEach-Object { "$($_.repo):$($_.id)" })) -join ',') 'alpha:A-0001,beta:B-0002' 'pending ordered by queuedAt asc'
        Assert-Eq (@(Get-PqPendingCrossAudits -Repo 'beta').Count) 1 'repo filter'

        # Update preserves untouched fields; re-queueing to pending clears stale skipReason.
        Set-PqClock { $t0.AddMinutes(10) }
        $skipped = Set-PqCrossAuditEntry -Repo 'alpha' -Id 'A-0001' -Status 'skipped' -SkipReason 'noQualifyingReviewer'
        Assert-Eq "$($skipped.grade)/$($skipped.implementerAgent)/$($skipped.skipReason)" '65/codex/noQualifyingReviewer' 'merge kept untouched fields'
        Set-PqClock { $t0.AddMinutes(15) }
        $requeued = Set-PqCrossAuditEntry -Repo 'alpha' -Id 'A-0001' -Status 'pending' -Trigger 'manual' -Bounces 0
        Assert-True (-not (Test-PqHasKey $requeued 'skipReason')) 're-queue clears stale skipReason'
        Assert-Eq $requeued.queuedAt $e1.queuedAt 're-queue preserves original queuedAt'

        # Pruning: 2 pending + 505 terminal -> keep both pending and newest 500 terminal (drop 0..4).
        $bigEntries = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $bigEntries['alpha:A-0001'] = [ordered]@{ repo = 'alpha'; id = 'A-0001'; status = 'pending'; trigger = 'manual'; queuedAt = $t0.ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); updatedAt = $t0.ToString('yyyy-MM-ddTHH:mm:ss.fffZ') }
        $bigEntries['beta:B-0002'] = [ordered]@{ repo = 'beta'; id = 'B-0002'; status = 'pending'; trigger = 'grade'; queuedAt = $t0.AddMinutes(1).ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); updatedAt = $t0.AddMinutes(1).ToString('yyyy-MM-ddTHH:mm:ss.fffZ') }
        for ($i = 0; $i -lt 505; $i++) {
            $ts = $t0.AddSeconds($i).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
            $id = ('T-{0:D4}' -f $i)
            $bigEntries["r:$id"] = [ordered]@{ repo = 'r'; id = $id; status = 'passed'; trigger = 'grade'; queuedAt = $ts; updatedAt = $ts }
        }
        Write-PqCrossAuditState -State ([ordered]@{ schemaVersion = '1.0'; entries = $bigEntries })
        $loaded = Read-PqCrossAuditState
        Assert-Eq $loaded.entries.Count 502 '2 pending + 500 newest terminal kept'
        Assert-True ($loaded.entries.Contains('alpha:A-0001') -and $loaded.entries.Contains('beta:B-0002')) 'all pending retained'
        Assert-True (-not $loaded.entries.Contains('r:T-0000') -and -not $loaded.entries.Contains('r:T-0004')) 'oldest 5 terminal pruned'
        Assert-True ($loaded.entries.Contains('r:T-0005') -and $loaded.entries.Contains('r:T-0504')) 'newest 500 terminal kept'
    }
}
finally {
    $script:PqClaudeWeeklyProbeOverride = $null
    Reset-PqClock
    $env:SZA_PORTFOLIO_ROOT = $origEnv
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}
if ($failed -gt 0) { Write-Host "$failed case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'all cases passed' -ForegroundColor Green
exit 0
