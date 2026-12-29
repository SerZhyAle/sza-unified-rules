#requires -Version 7.0
<#
    CANONR-1183: read-only live resource and provider snapshot helpers and snapshot-aware Get-PqTicketVerify.
    Cases, over a throwaway repository and throwaway portfolio root:
      1. Get-PqLiveResourceSnapshot is read-only (never calls Invoke-PqStateLock), skips Get-PqDeviceLeases when
         <root>\devices has no *.json files, counts live tokens, ignores dead-PID tokens without deleting them,
         and resolves dynamic caps from registry.resources and Get-PqStageKeys;
      2. Get-PqLiveResourceSnapshot calls Get-PqDeviceLeases at most once when *.json files exist, uses
         max(tokenCount, leaseCount) for emulator and stage, uses tokenCount for build, and ignores unrelated leases;
      3. Test-PqResourceAvailable returns ok=$true for edit/device, checks build before emulator for emulator verify,
         and handles stage including cap=0;
      4. Get-PqTicketVerify reuses cached ledger snapshots, xrepo spec|<path> full text (never truncating it),
         verifyHead|<path>, and Add-SzaFileDoTextCache even after the spec file is removed from disk, while
         keeping default behavior unchanged when -Snapshots is omitted;
      5. Get-PqLiveProviderSnapshot performs one read-only scan of run/worker-*.json (never calls Invoke-PqStateLock
         or Get-PqAgentLiveCount), skips current $PID and idle workers, and reads holds, claude-mode.json,
         cached claude-weekly.json (without creating claude-weekly.probing), routeBreaker, ceilings, and spillover flags;
      6. Test-PqProviderAvailableForCandidate matches Select-PqAgent precedence (avoid/yielded, stopped, limit,
         expired poll hold with live=0 vs live>0, claudeMode, weeklyReserve, levels/noOpus, routes/aboveCeiling,
         routeBreaker held vs probe-due, spilloverRefused + busyAgents, noPipelineForm before maxParallel,
         maxParallel + busyAgents, and passOver);
      7. Test-PqProviderAvailableForCandidate -RaterDue passes through ungraded tickets when a non-stopped provider
         is globally free, and blocks with busyAgents when every non-stopped provider is globally held/full.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$lib = Join-Path $repoRoot 'tools\harness\portfolio\lib'
. (Join-Path $lib 'paths.ps1')
. (Join-Path $lib 'events.ps1')
. (Join-Path $lib 'registry.ps1')
. (Join-Path $lib 'ledger-watch.ps1')
. (Join-Path $lib 'xrepo.ps1')
. (Join-Path $lib 'loop.ps1')
. (Join-Path $lib 'resources.ps1')
. (Join-Path $lib 'agents.ps1')

$scratchRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$scratch = Join-Path $scratchRoot ('pq-avail-snap-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)
$utf8 = [Text.UTF8Encoding]::new($false)

$origPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$origStageConfig = $env:SZA_STAGE_CONFIG
$env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
$env:SZA_STAGE_CONFIG = Join-Path $scratch 'stage.json'
$null = Initialize-PqRoot

# Controlled stubs (no child processes or locks in snapshot helpers).
$script:leaseCalls = 0
$script:mockLeases = @{ ok = $true; why = $null; leases = @() }
$script:noFormAgents = @()
$script:allowStateOwnerStub = $false
$script:origTestStateOwner = ${function:Test-PqStateOwner}

function Invoke-PqStateLock {
    param([scriptblock]$ScriptBlock)
    throw 'Invoke-PqStateLock must not be called by read-only snapshot helpers'
}
function Test-PqResourcesFileDoSupported {
    param([string]$FileDoPath = '')
    return $false
}
function Get-PqDeviceLeases {
    param([switch]$EmulatorOnly, [int]$TimeoutSeconds = 20)
    $script:leaseCalls++
    return $script:mockLeases
}
function Get-PqAgentLiveCount {
    param([Parameter(Mandatory)][string]$Name)
    throw 'Get-PqAgentLiveCount must not be called by snapshot helpers'
}
function Get-PqAgentPrompt {
    param([Parameter(Mandatory)]$Agent, [Parameter(Mandatory)][string]$RepoPath)
    if ($script:noFormAgents -ccontains [string]$Agent.name) {
        return @{ ok = $false; template = $null; why = 'noPipelineForm' }
    }
    return @{ ok = $true; template = $null; why = $null }
}
function Test-PqStateOwner {
    param($State)
    if ($script:allowStateOwnerStub) {
        return ([string](Get-PqValue $State 'ownerTag' '') -ceq 'alive')
    }
    return (& $script:origTestStateOwner $State)
}

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Write-Utf8([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if (-not [IO.Directory]::Exists($dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Content, $utf8)
}

$failed = 0
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:leaseCalls = 0
    $script:mockLeases = @{ ok = $true; why = $null; leases = @() }
    $script:noFormAgents = @()
    $script:allowStateOwnerStub = $false
    try {
        & $Body
        Write-Host "PASS $Name" -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red
    }
}

try {
    $myStart = (Get-SzaFileDoProcessStart -ProcessId $PID).Utc.ToString('o')
    $pqRoot = $env:SZA_PORTFOLIO_ROOT
    $devicesDir = Join-Path $pqRoot 'devices'
    $runDir = Join-Path $pqRoot 'run'
    $holdsDir = Join-Path $pqRoot 'holds'
    $resDir = Join-Path $pqRoot 'resources'

    Test-Case '1 live resource snapshot read-only + empty devices skip' {
        Write-Utf8 $env:SZA_STAGE_CONFIG '{"stages":[{"leaseKey":"node:stg1"},{"leaseKey":"node:stg2"}]}'
        Write-Utf8 (Join-Path $resDir 'build\repo__B1.json') ((@{ token = 'build'; repo = 'repo'; id = 'B1'; pid = $PID; procStart = $myStart } | ConvertTo-Json -Compress))
        $deadBuild = Join-Path $resDir 'build\repo__DEAD.json'
        Write-Utf8 $deadBuild ((@{ token = 'build'; repo = 'repo'; id = 'DEAD'; pid = 999999; procStart = '2026-01-01T00:00:00.0000000Z' } | ConvertTo-Json -Compress))
        Write-Utf8 (Join-Path $resDir 'emulator\repo__E1.json') ((@{ token = 'emulator'; repo = 'repo'; id = 'E1'; pid = $PID; procStart = $myStart } | ConvertTo-Json -Compress))
        $null = [IO.Directory]::CreateDirectory($devicesDir)

        $reg = [pscustomobject]@{ resources = [pscustomobject]@{ build = 4; emulator = 2 } }
        $snap = Get-PqLiveResourceSnapshot -Registry $reg
        Assert-Eq $script:leaseCalls 0 'Get-PqDeviceLeases skipped when devices dir has no *.json'
        Assert-That ([IO.File]::Exists($deadBuild)) 'dead-PID token file must not be deleted'
        Assert-Eq $snap.tokens.build.held 1 'build live held'
        Assert-Eq $snap.tokens.build.cap 4 'build dynamic cap'
        Assert-Eq $snap.tokens.build.tokenCount 1 'build tokenCount'
        Assert-Eq $snap.tokens.emulator.held 1 'emulator live held'
        Assert-Eq $snap.tokens.emulator.cap 2 'emulator dynamic cap'
        Assert-Eq $snap.tokens.stage.held 0 'stage live held'
        Assert-Eq $snap.tokens.stage.cap 2 'stage dynamic cap from stage.json'
        Assert-That ($snap.leasesOk -eq $true) 'leasesOk true when skipped'
        $noLeaseSnap = [pscustomobject]@{ ok = $true; slotsStatus = 'ok'; slots = @(); devicesStatus = 'ok'; leasesStatus = 'not-configured'; devices = @() }
        $snapNoCfg = Get-PqLiveResourceSnapshot -Registry $reg -ResourcesSnapshot $noLeaseSnap
        Assert-Eq $script:leaseCalls 0 'Get-PqDeviceLeases skipped when ResourcesSnapshot has leasesStatus=not-configured and devices dir has no *.json'
        Assert-That ($snapNoCfg.leasesOk -eq $true) 'leasesOk true when snapshot leases are not-configured'
    }

    Test-Case '2 live resource snapshot single lease call + max(token, lease)' {
        Write-Utf8 $env:SZA_STAGE_CONFIG '{"stages":[{"leaseKey":"node:stg1"},{"leaseKey":"node:stg2"}]}'
        Write-Utf8 (Join-Path $devicesDir 'avd_test.json') '{}'
        $script:mockLeases = @{
            ok = $true; why = $null
            leases = @(
                @{ id = 'avd:a'; liveness = 'live' },
                @{ id = 'emulator-5554'; liveness = 'live' },
                @{ id = 'node:stg1'; liveness = 'live' },
                @{ id = 'node:stg2'; liveness = 'live' },
                @{ id = 'serial:phone1'; liveness = 'live' }
            )
        }
        $reg = [pscustomobject]@{ resources = [pscustomobject]@{ build = 3; emulator = 2 } }
        $snap = Get-PqLiveResourceSnapshot -Registry $reg -TimeoutSeconds 5
        Assert-Eq $script:leaseCalls 1 'exactly one Get-PqDeviceLeases call'
        Assert-Eq $snap.tokens.build.held 1 'build uses tokenCount only'
        Assert-Eq $snap.tokens.build.leaseCount 0 'build leaseCount is 0'
        Assert-Eq $snap.tokens.emulator.tokenCount 1 'emulator tokenCount'
        Assert-Eq $snap.tokens.emulator.leaseCount 2 'emulator leaseCount'
        Assert-Eq $snap.tokens.emulator.held 2 'emulator uses max(tokenCount, leaseCount)'
        Assert-Eq $snap.tokens.stage.tokenCount 0 'stage tokenCount'
        Assert-Eq $snap.tokens.stage.leaseCount 2 'stage leaseCount'
        Assert-Eq $snap.tokens.stage.held 2 'stage uses max(tokenCount, leaseCount)'
        Assert-Eq (@($snap.stageLeases) -join ',') 'node:stg1,node:stg2' 'stageLeases filtered'
    }

    Test-Case '3 Test-PqResourceAvailable verdicts' {
        $snap = @{
            tokens = [ordered]@{
                build    = @{ held = 2; cap = 2 }
                emulator = @{ held = 0; cap = 1 }
                stage    = @{ held = 0; cap = 0 }
            }
        }
        $rEdit = Test-PqResourceAvailable -Snapshot $snap -Verify 'edit'
        Assert-That ($rEdit.ok -eq $true -and $null -eq $rEdit.resource) 'edit always ok'
        $rDev = Test-PqResourceAvailable -Snapshot $snap -Verify 'device'
        Assert-That ($rDev.ok -eq $true -and $null -eq $rDev.resource) 'device always ok'
        $rBuild = Test-PqResourceAvailable -Snapshot $snap -Verify 'build'
        Assert-That ($rBuild.ok -eq $false -and $rBuild.resource -ceq 'build' -and $rBuild.held -eq 2 -and $rBuild.cap -eq 2 -and $rBuild.why -ceq 'resource') 'build saturated'
        $rEmuBuildFirst = Test-PqResourceAvailable -Snapshot $snap -Verify 'emulator'
        Assert-That ($rEmuBuildFirst.ok -eq $false -and $rEmuBuildFirst.resource -ceq 'build' -and $rEmuBuildFirst.verify -ceq 'emulator') 'emulator reports saturated build first'
        $snap.tokens.build.held = 1
        $snap.tokens.emulator.held = 1
        $rEmu = Test-PqResourceAvailable -Snapshot $snap -Verify 'emulator'
        Assert-That ($rEmu.ok -eq $false -and $rEmu.resource -ceq 'emulator' -and $rEmu.held -eq 1 -and $rEmu.cap -eq 1) 'emulator saturated'
        $rStage = Test-PqResourceAvailable -Snapshot $snap -Verify 'stage'
        Assert-That ($rStage.ok -eq $false -and $rStage.resource -ceq 'stage' -and $rStage.held -eq 0 -and $rStage.cap -eq 0) 'stage cap=0 unavailable'
        $snap.tokens.emulator.held = 0
        $snap.tokens.stage.cap = 1
        $rEmuOk = Test-PqResourceAvailable -Snapshot $snap -Verify 'emulator'
        Assert-That ($rEmuOk.ok -eq $true -and $rEmuOk.verify -ceq 'emulator') 'emulator available'
        $rStageOk = Test-PqResourceAvailable -Snapshot $snap -Verify 'stage'
        Assert-That ($rStageOk.ok -eq $true -and $rStageOk.verify -ceq 'stage') 'stage available'
    }

    Test-Case '4 Get-PqTicketVerify with and without -Snapshots' {
        $demoRepo = Join-Path $scratch 'verify-repo'
        $s1 = Join-Path $demoRepo 'PLAN\T1.md'
        $s2 = Join-Path $demoRepo 'PLAN\T2.md'
        $s3 = Join-Path $demoRepo 'PLAN\T3.md'
        $s4 = Join-Path $demoRepo 'PLAN\T4.md'
        Write-Utf8 (Join-Path $demoRepo '.sza-profile.json') '{}'
        Write-Utf8 $s1 "# T1`n`n**Verify:** emulator - emu check`n`n## 10. Blockers`nBlocker: other:X1`n"
        Write-Utf8 $s2 "# T2`n`n**Verify:** stage - ui check`n"
        Write-Utf8 $s3 "# T3`n`n**Verify:** build - compile check`n"
        Write-Utf8 $s4 "# T4`n`n**Status:** Draft`n"
        $rows = @(
            '{"id":"T1","name":"t1","status":"Draft","priority":50,"file":"PLAN/T1.md","created":"2026-12-26","updated":"2026-12-26 01:00"}'
            '{"id":"T2","name":"t2","status":"Draft","priority":50,"file":"PLAN/T2.md","created":"2026-12-26","updated":"2026-12-26 01:00"}'
            '{"id":"T3","name":"t3","status":"Draft","priority":50,"file":"PLAN/T3.md","created":"2026-12-26","updated":"2026-12-26 01:00"}'
            '{"id":"T4","name":"t4","status":"Draft","priority":50,"file":"PLAN/T4.md","created":"2026-12-26","updated":"2026-12-26 01:00"}'
        )
        Write-Utf8 (Join-Path $demoRepo 'PLAN\spec-catalog.jsonl') (($rows -join "`n") + "`n")

        # Default behavior without -Snapshots unchanged.
        Assert-Eq (Get-PqTicketVerify -RepoPath $demoRepo -TicketId 'T1') 'emulator' 'default read T1'
        Assert-Eq (Get-PqTicketVerify -RepoPath $demoRepo -TicketId 'T4') 'edit' 'default read T4'

        $ledgerSnap = Get-PqLedgerSnapshot -RepoPath $demoRepo -Key 'demo'
        Add-SzaFileDoTextCache -Path @($s1, $s2, $s3, $s4)
        $fullT1 = [IO.File]::ReadAllText($s1)
        $cache = @{ demo = $ledgerSnap; "spec|$s1" = $fullT1 }
        # Populate verifyHead cache for T2 via Get-PqTicketVerify, then delete T1/T2 from disk to prove in-memory reuse.
        Assert-Eq (Get-PqTicketVerify -RepoPath $demoRepo -TicketId 'T2' -Snapshots $cache -RepoKey 'demo') 'stage' 'T2 caches verifyHead'
        $null = [IO.File]::Delete($s1)
        $null = [IO.File]::Delete($s2)
        Assert-Eq (Get-PqTicketVerify -RepoPath $demoRepo -TicketId 'T1' -Snapshots $cache -RepoKey 'demo') 'emulator' 'T1 reused from spec| cache after delete'
        Assert-Eq (Get-PqTicketVerify -RepoPath $demoRepo -TicketId 'T2' -Snapshots $cache -RepoKey 'demo') 'stage' 'T2 reused from verifyHead| cache after delete'
        # T3 stays on disk for Add-SzaFileDoTextCache mtime validation; guard Get-SzaFileDoTextLines to prove zero disk re-read.
        $origGetTextLines = ${function:Get-SzaFileDoTextLines}
        $script:t3DiskReads = 0
        function Get-SzaFileDoTextLines {
            param([Parameter(Mandatory)][string]$Path, [int]$Head = 0, [int]$Tail = 0)
            if ($Path -ieq $s3) { $script:t3DiskReads++ }
            return (& $origGetTextLines -Path $Path -Head $Head -Tail $Tail)
        }
        try {
            Assert-Eq (Get-PqTicketVerify -RepoPath $demoRepo -TicketId 'T3' -Snapshots $cache -RepoKey 'demo') 'build' 'T3 resolved via Add-SzaFileDoTextCache'
            Assert-Eq $script:t3DiskReads 0 'T3 did not re-read disk via Get-SzaFileDoTextLines'
        }
        finally {
            ${function:Get-SzaFileDoTextLines} = $origGetTextLines
        }
        Assert-Eq $cache["spec|$s1"] $fullT1 'spec| full text preserved without truncation'
        Assert-That (-not $cache.ContainsKey("spec|$s2")) 'verifyHead cache must never write truncated text into spec|'
    }

    Test-Case '5 Get-PqLiveProviderSnapshot read-only single scan + metadata' {
        $script:allowStateOwnerStub = $true
        $now = [DateTimeOffset]::UtcNow
        Write-Utf8 (Join-Path $runDir 'worker-1.json') ((@{ pid = 1001; agent = 'gemini'; ticket = 'T1'; ownerTag = 'alive' } | ConvertTo-Json -Compress))
        Write-Utf8 (Join-Path $runDir 'worker-2.json') ((@{ pid = 1002; agent = 'gemini'; ticket = 'T2'; ownerTag = 'alive' } | ConvertTo-Json -Compress))
        Write-Utf8 (Join-Path $runDir 'worker-3.json') ((@{ pid = $PID; agent = 'gemini'; ticket = 'T3'; ownerTag = 'alive' } | ConvertTo-Json -Compress))
        Write-Utf8 (Join-Path $runDir 'worker-4.json') ((@{ pid = 1004; agent = 'claude'; ticket = ''; ownerTag = 'alive' } | ConvertTo-Json -Compress))
        Write-Utf8 (Join-Path $runDir 'worker-5.json') ((@{ pid = 1005; agent = 'claude'; ticket = 'T5'; ownerTag = 'dead' } | ConvertTo-Json -Compress))
        Write-Utf8 (Join-Path $holdsDir 'zai.json') ((@{ agent = 'zai'; until = $now.AddHours(1).ToString('o'); writtenAt = $now.ToString('o') } | ConvertTo-Json -Compress))
        Write-Utf8 (Join-Path $runDir 'claude-mode.json') ((@{ version = '2.0.0'; ok = $false; why = 'bare mode'; checkedAtUnix = $now.ToUnixTimeSeconds() } | ConvertTo-Json -Compress))
        Write-Utf8 (Join-Path $runDir 'claude-weekly.json') ((@{ ok = $true; used = 85.0; resetsAtUnix = $now.AddDays(2).ToUnixTimeSeconds(); readAtUnix = $now.ToUnixTimeSeconds() } | ConvertTo-Json -Compress))
        $breakerRows = @(
            for ($i = 0; $i -lt 5; $i++) {
                @{ agent = 'gemini'; model = 'gemini-4-neon-high'; outcome = 'no-progress'; finishedAt = $now.LocalDateTime.AddMinutes(-$i - 1).ToString('yyyy-MM-ddTHH:mm:ss'); seconds = 30 } | ConvertTo-Json -Compress
            }
        )
        Write-Utf8 (Join-Path $pqRoot 'runs.jsonl') (($breakerRows -join "`n") + "`n")

        $claude = [pscustomobject]@{ name = 'claude'; command = 'claude'; maxParallel = 2; weeklyReservePercent = 20; noOpus = $true; spilloverFromMaxParallel = $false }
        $gemini = [pscustomobject]@{ name = 'gemini'; command = 'agy'; model = 'gemini-4-neon-high'; maxParallel = 2; routes = @([pscustomobject]@{ max = 59; model = 'gemini-4-neon-high' }) }
        $zai = [pscustomobject]@{ name = 'zai'; command = 'claude'; model = 'glm-5.3'; maxParallel = 1; costTier = 'metered' }
        $reg = [pscustomobject]@{
            agents = @($claude, $gemini, $zai)
            agentOrder = @('gemini', 'zai', 'claude')
            routeBreaker = [pscustomobject]@{ enabled = $true; window = 5; noProgressShare = 0.5; selfYieldShare = 0.5; holdHours = 6 }
        }

        $snap = Get-PqLiveProviderSnapshot -Registry $reg -Skip @('codex') -Now $now
        Assert-Eq $snap.liveCounts['gemini'] 2 'gemini live count ignores current $PID'
        Assert-That (-not $snap.liveCounts.ContainsKey('claude')) 'claude ignores idle and dead workers'
        Assert-That ($snap.agents['zai'].held -eq $true) 'zai hold read'
        Assert-That ($snap.agents['zai'].spillover -eq $false) 'metered spillover defaults false'
        Assert-That ($snap.agents['claude'].claudeMode.blocked -eq $true) 'claudeMode blocked read'
        Assert-That ($snap.agents['claude'].weeklyReserve.blocked -eq $true) 'weeklyReserve blocked from cached claude-weekly.json'
        Assert-That ($snap.agents['claude'].noOpus -eq $true) 'noOpus read'
        Assert-That ($snap.agents['claude'].levels -cnotcontains 'hard') 'noOpus without routes removes hard'
        Assert-That ($snap.agents['gemini'].ceiling -eq 59) 'gemini ceiling read'
        Assert-That ($snap.breaker.ContainsKey('gemini|gemini-4-neon-high')) 'routeBreaker tripped read'
        Assert-That (-not [IO.File]::Exists((Join-Path $runDir 'claude-weekly.probing'))) 'must never create claude-weekly.probing'
    }

    Test-Case '6 Test-PqProviderAvailableForCandidate precedence parity' {
        $now = [DateTimeOffset]::UtcNow
        $makeSnap = {
            param($Order, $Specs, $Breaker = @{})
            $am = [ordered]@{}
            foreach ($s in $Specs) { $am[$s.name] = $s }
            @{ at = $now; agentOrder = $Order; skip = @(); liveCounts = @{}; breaker = $Breaker; agents = $am; promptCache = @{} }
        }
        $a1 = [pscustomobject]@{ name = 'a1'; command = 'x'; model = 'm1'; maxParallel = 1; routes = @([pscustomobject]@{ max = 40; model = 'm1' }) }
        $a2 = [pscustomobject]@{ name = 'a2'; command = 'x'; model = 'm2'; maxParallel = 1; spilloverFromMaxParallel = $false }
        $a3 = [pscustomobject]@{ name = 'a3'; command = 'x'; model = 'm3'; maxParallel = 1 }
        $reg = [pscustomobject]@{ agents = @($a1, $a2, $a3); agentOrder = @('a1', 'a2', 'a3') }

        $baseInfo = {
            param($Rec, $Live = 0, $Stopped = $false, $Held = $false, $ModeBlocked = $false, $ReserveBlocked = $false, $Levels = @('light', 'medium', 'hard'), $Spillover = $true)
            @{
                name = $Rec.name; record = $Rec; live = $Live; maxParallel = [int]$Rec.maxParallel
                stopped = $Stopped; hold = $null; held = $Held
                claudeMode = @{ blocked = $ModeBlocked; why = 'mode'; version = '1' }
                weeklyReserve = @{ blocked = $ReserveBlocked; until = $now.AddHours(1); used = 90; reserve = 20; mark = 80 }
                levels = $Levels; noOpus = $false; hasRoutes = (Test-PqHasKey $Rec 'routes')
                ceiling = (Get-PqAgentCeiling $Rec); spillover = $Spillover; defaultModel = [string]$Rec.model
            }
        }

        # Avoid/yielded skips a1 when another agent can take the ticket.
        $snap = & $makeSnap @('a1', 'a2', 'a3') @((& $baseInfo $a1), (& $baseInfo $a2 -Spillover $false), (& $baseInfo $a3))
        $r = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $reg -RepoPath $scratch -Level 'light' -Score 20 -Avoid 'a1'
        Assert-That ($r.ok -and $r.agent -ceq 'a2') 'avoided a1 picks a2'

        # Spillover refused behind busy a1 reports busyAgents.
        $snap = & $makeSnap @('a1', 'a2') @((& $baseInfo $a1 -Live 1), (& $baseInfo $a2 -Spillover $false))
        $r = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $reg -RepoPath $scratch -Level 'light' -Score 20
        Assert-That (-not $r.ok -and $r.why -ceq 'spilloverRefused' -and (@($r.busyAgents) -join ',') -ceq 'a1' -and -not $r.passOver) 'spilloverRefused reports busyAgents and waits'

        # noPipelineForm before maxParallel does not refuse spillover (fresh snapshot so promptCache is empty).
        $script:noFormAgents = @('a1')
        $snapNoForm = & $makeSnap @('a1', 'a2') @((& $baseInfo $a1 -Live 1), (& $baseInfo $a2 -Spillover $false))
        $r = Test-PqProviderAvailableForCandidate -Snapshot $snapNoForm -Registry $reg -RepoPath $scratch -Level 'light' -Score 20
        Assert-That ($r.ok -and $r.agent -ceq 'a2') 'noPipelineForm before maxParallel allows a2'
        $script:noFormAgents = @()

        # aboveCeiling on a1 with a1 free sets passOver=true when a2 is held.
        $snap = & $makeSnap @('a1', 'a2') @((& $baseInfo $a1), (& $baseInfo $a2 -Held $true -Spillover $false))
        $r = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $reg -RepoPath $scratch -Level 'hard' -Score 80
        Assert-That (-not $r.ok -and $r.passOver -eq $true -and $r.why -ceq 'aboveCeiling') 'aboveCeiling with free a1 sets passOver=true'

        # routeBreaker held skips a1; probe-due with live=0 allows a1; probe-due with live=1 skips a1.
        $brkHeld = @{ 'a1|m1' = @{ held = $true; until = $now.AddHours(1).LocalDateTime } }
        $snap = & $makeSnap @('a1', 'a3') @((& $baseInfo $a1), (& $baseInfo $a3)) $brkHeld
        $r = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $reg -RepoPath $scratch -Level 'light' -Score 20
        Assert-That ($r.ok -and $r.agent -ceq 'a3') 'held routeBreaker skips a1'

        $brkProbe = @{ 'a1|m1' = @{ held = $false; until = $now.AddHours(-1).LocalDateTime } }
        $snap = & $makeSnap @('a1', 'a3') @((& $baseInfo $a1 -Live 0), (& $baseInfo $a3)) $brkProbe
        $r = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $reg -RepoPath $scratch -Level 'light' -Score 20
        Assert-That ($r.ok -and $r.agent -ceq 'a1') 'probe-due routeBreaker with live=0 allows a1'

        $snap = & $makeSnap @('a1', 'a3') @((& $baseInfo $a1 -Live 1), (& $baseInfo $a3)) $brkProbe
        $r = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $reg -RepoPath $scratch -Level 'light' -Score 20
        Assert-That ($r.ok -and $r.agent -ceq 'a3') 'probe-due routeBreaker with live=1 skips a1'

        # Stopped, claudeMode, weeklyReserve, levelNotAllowed all skipped in order.
        $snap = & $makeSnap @('a1', 'a2', 'a3') @((& $baseInfo $a1 -Stopped $true), (& $baseInfo $a2 -ModeBlocked $true -Spillover $false), (& $baseInfo $a3 -ReserveBlocked $true))
        $r = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $reg -RepoPath $scratch -Level 'light' -Score 20
        Assert-That (-not $r.ok -and $r.why -ceq 'claudeMode' -and -not $r.passOver) 'first non-stopped reason reported'

        # Expired poll hold with live=0 is NOT held; with live=1 IS held.
        $oldPollDir = Join-Path $holdsDir 'polltest.json'
        Write-Utf8 $oldPollDir ((@{ agent = 'polltest'; until = $null; writtenAt = $now.AddHours(-2).ToString('o') } | ConvertTo-Json -Compress))
        $pollRec = [pscustomobject]@{ name = 'polltest'; command = 'x'; model = 'mp'; maxParallel = 2; limitPollMinutes = 30 }
        $pollReg = [pscustomobject]@{ agents = @($pollRec); agentOrder = @('polltest') }
        $script:allowStateOwnerStub = $true
        $wPoll = Join-Path $runDir 'worker-99.json'
        Write-Utf8 $wPoll ((@{ pid = 1099; agent = 'polltest'; ticket = 'T99'; ownerTag = 'alive' } | ConvertTo-Json -Compress))
        $psBusy = Get-PqLiveProviderSnapshot -Registry $pollReg -Now $now
        Assert-That ($psBusy.agents['polltest'].held -eq $true) 'expired poll hold stays held while live worker runs'
        Remove-Item -LiteralPath $wPoll -Force
        $psFree = Get-PqLiveProviderSnapshot -Registry $pollReg -Now $now
        Assert-That ($psFree.agents['polltest'].held -eq $false) 'expired poll hold opens probe when live=0'
    }

    Test-Case '7 Test-PqProviderAvailableForCandidate -RaterDue' {
        $now = [DateTimeOffset]::UtcNow
        $low = [pscustomobject]@{ name = 'low'; command = 'x'; model = 'ml'; maxParallel = 1; routes = @([pscustomobject]@{ max = 30; model = 'ml' }) }
        $high = [pscustomobject]@{ name = 'high'; command = 'x'; model = 'mh'; maxParallel = 1 }
        $reg = [pscustomobject]@{ agents = @($low, $high); agentOrder = @('low', 'high') }
        $makeInfo = {
            param($Rec, $Live = 0, $Stopped = $false, $Held = $false)
            @{
                name = $Rec.name; record = $Rec; live = $Live; maxParallel = [int]$Rec.maxParallel
                stopped = $Stopped; hold = $null; held = $Held
                claudeMode = @{ blocked = $false; why = ''; version = '' }
                weeklyReserve = @{ blocked = $false; until = $null; used = $null; reserve = 0; mark = 100 }
                levels = @('light', 'medium', 'hard'); noOpus = $false; hasRoutes = (Test-PqHasKey $Rec 'routes')
                ceiling = (Get-PqAgentCeiling $Rec); spillover = $true; defaultModel = [string]$Rec.model
            }
        }

        # Ungraded ticket (default score 50): low fails aboveCeiling, high is held, but low is free -> pass through.
        $snapFree = @{ at = $now; agentOrder = @('low', 'high'); skip = @(); liveCounts = @{}; breaker = @{}; agents = @{ low = (& $makeInfo $low -Live 0); high = (& $makeInfo $high -Held $true) }; promptCache = @{} }
        $r1 = Test-PqProviderAvailableForCandidate -Snapshot $snapFree -Registry $reg -RepoPath $scratch -Level 'medium' -Score -1 -RaterDue
        Assert-That ($r1.ok -eq $true -and $r1.why -ceq 'raterDue') 'RaterDue passes through when low-ceiling provider is free'

        # Every non-stopped provider is full/held -> blocked with busyAgents including low.
        $snapFull = @{ at = $now; agentOrder = @('low', 'high'); skip = @(); liveCounts = @{}; breaker = @{}; agents = @{ low = (& $makeInfo $low -Live 1); high = (& $makeInfo $high -Held $true) }; promptCache = @{} }
        $r2 = Test-PqProviderAvailableForCandidate -Snapshot $snapFull -Registry $reg -RepoPath $scratch -Level 'medium' -Score -1 -RaterDue
        Assert-That ($r2.ok -eq $false -and $r2.why -ceq 'maxParallel' -and (@($r2.busyAgents) -join ',') -ceq 'low') 'RaterDue blocks with busyAgents when all non-stopped providers are full/held'

        # All providers stopped or held -> blocked without pass-through.
        $snapHeld = @{ at = $now; agentOrder = @('low', 'high'); skip = @(); liveCounts = @{}; breaker = @{}; agents = @{ low = (& $makeInfo $low -Stopped $true); high = (& $makeInfo $high -Held $true) }; promptCache = @{} }
        $r3 = Test-PqProviderAvailableForCandidate -Snapshot $snapHeld -Registry $reg -RepoPath $scratch -Level 'medium' -Score -1 -RaterDue
        Assert-That ($r3.ok -eq $false -and $r3.why -ceq 'limit') 'RaterDue blocks when remaining provider is held'
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $origPortfolioRoot
    $env:SZA_STAGE_CONFIG = $origStageConfig
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        $resolved = (Resolve-Path -LiteralPath $scratch).Path
        $prefix = $scratchRoot + [IO.Path]::DirectorySeparatorChar
        if ($resolved.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}

if ($failed -gt 0) { Write-Host "$failed case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'all cases passed' -ForegroundColor Green
exit 0
