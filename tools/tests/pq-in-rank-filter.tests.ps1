#requires -Version 7.0
<# Fast unit suite for CANONR-1184: opt-in in-rank availability filter in rank.ps1 and loop.ps1,
cross-repository lift ordering, per-turn snapshot reuse, deduplicated resource.wait/dispatch.skip,
slot-wait busyAgents propagation, accurate wait.enter reasons, and phantom dispatch.pick fix.
Exit 0 on success, 1 on any failed assertion.

Cases:
  1. Get-PqRank opt-in AvailabilityFilter skips refused ticket and unlisted head rows in one walk, populates
     availabilityRefused with the 9 contract keys, leaves rank.result.d and the 8 excluded counts unchanged,
     and keeps default behavior without -AvailabilityFilter.
  2. Execution order: static exclusions (-Exclude / leased) run before AvailabilityFilter; -HeadFilter and
     -HeadLift run BEFORE AvailabilityFilter so a free root behind a resource-blocked ticket is lifted and
     offered; an availability-refused lifted root is excluded, recorded in availabilityRefused and lifts, and
     the walk continues.
  3. -NamedTicket completely bypasses AvailabilityFilter in Get-PqRank.
  4. Get-PqNextRank forwards -AvailabilityFilter to Get-PqRank (and bypasses it for -NamedTicket).
  5. Start-PqLoop end-to-end in-rank resource skip: snapshots captured once per turn, emulator-blocked ticket
     skipped in-rank while free edit ticket launches in 1 walk, deduplicated resource.wait and dispatch.skip
     (resource) emitted once across identical held/cap turns, zero phantom dispatch.pick for skipped ticket.
  6. Start-PqLoop phantom dispatch.pick fix on Request-PqResources rejection and Lock-PqRepo race loss.
  7. Start-PqLoop empty candidates from availabilityRefused: resource wait.enter why (resource, never none);
     provider maxParallel/spilloverRefused wait.enter why (noAgent, never none), Set-PqWorkerWait, Format-PqSlotWaitLine,
     and wait-loop wakeup when live count drops below maxParallel.
  8. Bypass parity: -NamedTicket in Start-PqLoop bypasses in-rank AvailabilityFilter, and static check confirms
     cross-audit and carryOn branches do not pass -AvailabilityFilter.

Touches: portfolio/lib (paths, events, registry, queue-file, picker, rank, ledger-watch, xrepo, inbox, loop, agents,
stop, occupancy, resources, waiting, slot-wait, releases) and a throwaway directory under the system temp directory. #>

[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$pqLib = Join-Path $harness 'portfolio/lib'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-in-rank-filter-' + [guid]::NewGuid().ToString('N'))
$portfolio = Join-Path $scratch 'portfolio'
$demoRepo = Join-Path $scratch 'demo-repo'
foreach ($d in @($portfolio, (Join-Path $portfolio 'run'), (Join-Path $portfolio 'log'), (Join-Path $demoRepo 'PLAN'), (Join-Path $demoRepo 'temp/spec-queue'))) {
    $null = [IO.Directory]::CreateDirectory($d)
}
$utf8 = [Text.UTF8Encoding]::new($false)
$priorRoot = $env:SZA_PORTFOLIO_ROOT
$priorProject = $env:SZA_PROJECT_ROOT
$env:SZA_PORTFOLIO_ROOT = $portfolio
$env:SZA_PROJECT_ROOT = $demoRepo

foreach ($f in @('paths', 'events', 'registry', 'queue-file', 'picker', 'rank', 'ledger-watch', 'xrepo', 'loop', 'agents', 'stop', 'occupancy', 'resources', 'waiting')) {
    . (Join-Path $pqLib "$f.ps1")
}

$script:passed = 0
$script:failed = 0
function Assert-That([bool]$Cond, [string]$Msg) {
    if (-not $Cond) { throw $Msg }
}
function Assert-Eq($Actual, $Expected, [string]$Msg) {
    if ("$Actual" -cne "$Expected") { throw "$Msg - expected '$Expected', got '$Actual'" }
}
function Test-Case([string]$Name, [scriptblock]$Body) {
    try {
        & $Body
        $script:passed++
        Write-Host "PASS $Name" -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red
    }
}

function New-StubRegistry([string[]]$Keys = @('a', 'b', 'c')) {
    $n = 0
    $repos = foreach ($k in $Keys) {
        $n++
        [pscustomobject]@{ key = $k; path = "C:\none\$k"; enabled = $true; hold = $false; rank = (10 * $n); concurrent = $false; maxWorkers = 1 }
    }
    return [pscustomobject]@{ repos = @($repos); maxWorkers = 5; fill = 'depth'; queueOrder = 'rank' }
}
function New-StubQueue([string[]]$Rows) {
    $n = 0
    $list = foreach ($r in $Rows) {
        $n++
        $k, $i = $r -split ':', 2
        [pscustomobject]@{ repo = $k; kind = 'ticket'; id = $i; line = $n; package = $null; text = $r }
    }
    return [pscustomobject]@{ rows = @($list); held = @(); bad = @() }
}
function New-StubProvider([hashtable]$HeadOrder = @{}, [hashtable]$NotOffered = @{}) {
    return {
        param($Repo, $Ex, $ForceId)
        $k = [string]$Repo.key
        if ($ForceId) {
            if ($NotOffered.ContainsKey("$k`:$ForceId")) {
                return @{ ok = $true; head = $null; payload = $null; why = [string]$NotOffered["$k`:$ForceId"] }
            }
            return @{ ok = $true; head = @{ id = $ForceId; status = 'Approved'; priority = 50; title = "t $ForceId" }; payload = $null; why = $null }
        }
        if ($HeadOrder.ContainsKey($k)) {
            $exSet = @($Ex)
            foreach ($candId in @($HeadOrder[$k])) {
                if ($exSet -ccontains $candId) { continue }
                return @{ ok = $true; head = @{ id = $candId; status = 'Approved'; priority = 50; title = "t $candId" }; payload = $null; why = $null }
            }
        }
        return @{ ok = $true; head = $null; payload = @{ selected_none_reason = 'queue-exhausted' }; why = 'none' }
    }.GetNewClosure()
}

try {
    Test-Case '1. Get-PqRank opt-in AvailabilityFilter skips tickets and heads without changing rank.result.d or excluded counts' {
        $reg = New-StubRegistry @('a', 'b')
        $q = New-StubQueue @('a:A1', 'a:A2')
        $prov = New-StubProvider -HeadOrder @{ b = @('B1', 'B2') }

        # Without -AvailabilityFilter: picks a:A1 and availabilityRefused is empty
        $r0 = Get-PqRank -Registry $reg -Queue $q -HeadProvider $prov -Slots 1 -StopAfter 1
        Assert-Eq "$($r0.candidates[0].repo):$($r0.candidates[0].id)" 'a:A1' 'without filter picks a:A1'
        Assert-Eq (@($r0.availabilityRefused).Count) 0 'without filter availabilityRefused empty'

        # With -AvailabilityFilter: refuse a:A1 (resource emulator) and b:B1 (provider maxParallel)
        $avFilter = {
            param($rk, $id, $head)
            if ("$rk`:$id" -ceq 'a:A1') {
                return @{ kind = 'resource'; resource = 'emulator'; held = 1; cap = 1; verify = 'emulator'; busyAgents = @(); why = 'resource' }
            }
            if ("$rk`:$id" -ceq 'b:B1') {
                return @{ kind = 'provider'; resource = $null; held = 0; cap = 0; verify = ''; busyAgents = @('gemini'); why = 'maxParallel' }
            }
            return $null
        }
        $r1 = Get-PqRank -Registry $reg -Queue $q -HeadProvider $prov -Slots 2 -AvailabilityFilter $avFilter
        $candIds = @($r1.candidates | ForEach-Object { "$($_.repo):$($_.id)" }) -join ','
        Assert-Eq $candIds 'a:A2,b:B2' 'skips refused ticket and unlisted head in one walk'

        $avList = @($r1.availabilityRefused)
        Assert-Eq $avList.Count 2 'two refused entries recorded'
        $expectedAvKeys = 'busyAgents,cap,held,id,kind,repo,resource,verify,why'
        $actualAvKeys = (@($avList[0].Keys | Sort-Object) -join ',')
        Assert-Eq $actualAvKeys $expectedAvKeys 'availabilityRefused has exact 9 keys'
        Assert-Eq "$($avList[0].repo):$($avList[0].id)/$($avList[0].kind)/$($avList[0].resource)/$($avList[0].held)/$($avList[0].cap)/$($avList[0].verify)/$($avList[0].why)" 'a:A1/resource/emulator/1/1/emulator/resource' 'resource refusal fields'
        Assert-Eq "$($avList[1].repo):$($avList[1].id)/$($avList[1].kind)/$(@($avList[1].busyAgents) -join ';')/$($avList[1].why)" 'b:B1/provider/gemini/maxParallel' 'provider refusal fields'

        $rankEv = @($r1.events | Where-Object { $_.ev -ceq 'rank.result' })[0]
        $evKeys = (@($rankEv.d.Keys | Sort-Object) -join ',')
        Assert-Eq $evKeys 'autoSkipReasons,excluded,fill,heads,ms,queueBad,queueRows' 'rank.result.d keys preserved'
        $exKeys = (@($rankEv.d.excluded.Keys | Sort-Object) -join ',')
        Assert-Eq $exKeys 'blocked,gated,held,idleHold,leased,malformed,occupied,xrepo' '8 excluded keys preserved'
        $exSum = 0; foreach ($ev in $rankEv.d.excluded.Values) { $exSum += [int]$ev }
        Assert-Eq $exSum 0 'availability refusals do not increment excluded counts'
    }

    Test-Case '2. Execution order: static exclusions, HeadFilter and HeadLift run before AvailabilityFilter' {
        $reg = New-StubRegistry @('a', 'b', 'c')
        $q = New-StubQueue @('a:A1', 'a:A2', 'a:A3')
        $prov = New-StubProvider
        $seenByAv = [Collections.Generic.List[string]]::new()
        $headFilter = {
            param($rk, $id)
            if ("$rk`:$id" -ceq 'a:A2') { return @{ blocker = 'b:B9'; state = 'open'; status = 'Draft'; why = 'b:B9 open' } }
            if ("$rk`:$id" -ceq 'a:A3') { return @{ blocker = 'c:C7'; state = 'open'; status = 'Draft'; why = 'c:C7 open' } }
            return $null
        }
        $headLift = {
            param($rk, $id, $ref)
            if ([string]$ref.blocker -ceq 'b:B9') { return @{ repo = 'b'; id = 'B9'; status = 'Approved'; why = '' } }
            if ([string]$ref.blocker -ceq 'c:C7') { return @{ repo = 'c'; id = 'C7'; status = 'Approved'; why = '' } }
            return $null
        }
        $avFilter = {
            param($rk, $id, $head)
            $seenByAv.Add("$rk`:$id")
            if ("$rk`:$id" -ceq 'c:C7') {
                return @{ kind = 'resource'; resource = 'emulator'; held = 1; cap = 1; verify = 'emulator'; busyAgents = @(); why = 'resource' }
            }
            return $null
        }
        $r = Get-PqRank -Registry $reg -Queue $q -HeadProvider $prov -Exclude @('a:A1') -Slots 2 `
            -HeadFilter $headFilter -HeadLift $headLift -AvailabilityFilter $avFilter
        Assert-That ($seenByAv -notcontains 'a:A1') 'static -Exclude bypassed AvailabilityFilter'
        Assert-That ($seenByAv -notcontains 'a:A2') 'HeadFilter-refused a:A2 bypassed AvailabilityFilter'
        Assert-That ($seenByAv -notcontains 'a:A3') 'HeadFilter-refused a:A3 bypassed AvailabilityFilter'
        Assert-Eq (@($r.candidates | ForEach-Object { "$($_.repo):$($_.id)" }) -join ',') 'b:B9' 'free lifted root b:B9 offered'
        Assert-Eq $r.candidates[0].rule 'blockerLift' 'lifted root rule is blockerLift'
        $liftC = @($r.lifts | Where-Object { $_.blocked -ceq 'a:A3' })[0]
        Assert-Eq "$($liftC.offered)/$($liftC.why)" 'False/resource' 'availability-refused lifted root recorded on lifts'
        Assert-Eq (@($r.availabilityRefused | ForEach-Object { "$($_.repo):$($_.id)" }) -join ',') 'c:C7' 'availability-refused lifted root recorded in availabilityRefused'
    }

    Test-Case '3. -NamedTicket bypasses AvailabilityFilter completely in Get-PqRank' {
        $reg = New-StubRegistry @('a')
        $q = New-StubQueue @('a:A1')
        $prov = New-StubProvider
        $calls = 0
        $avFilter = {
            param($rk, $id, $head)
            $script:namedBypassCalls++
            return @{ kind = 'resource'; resource = 'emulator'; held = 1; cap = 1; verify = 'emulator'; busyAgents = @(); why = 'resource' }
        }
        $script:namedBypassCalls = 0
        $r = Get-PqRank -Registry $reg -Queue $q -HeadProvider $prov -NamedTicket 'a:A1' -Slots 1 -StopAfter 1 -AvailabilityFilter $avFilter
        Assert-Eq $script:namedBypassCalls 0 'AvailabilityFilter never invoked for -NamedTicket'
        Assert-Eq (@($r.candidates).Count) 1 'named ticket still offered'
        Assert-Eq $r.named.offered $true 'result.named.offered is true'
        Assert-Eq (@($r.availabilityRefused).Count) 0 'availabilityRefused empty for named ticket'
    }

    Test-Case '4. Get-PqNextRank forwards -AvailabilityFilter to Get-PqRank and bypasses for -NamedTicket' {
        $demoLedger = Join-Path $demoRepo 'PLAN\spec-catalog.jsonl'
        [IO.File]::WriteAllText($demoLedger, (
            '{"id":"DEMO-0001","status":"Approved","priority":50,"created":"2026-12-26","updated":"2026-12-26 10:00","file":"PLAN/DEMO-0001_one.md"}' + "`n" +
            '{"id":"DEMO-0002","status":"Approved","priority":50,"created":"2026-12-26","updated":"2026-12-26 10:00","file":"PLAN/DEMO-0002_two.md"}' + "`n"
        ), $utf8)
        [IO.File]::WriteAllText((Join-Path $demoRepo 'PLAN\DEMO-0001_one.md'), "# DEMO-0001`n`n**Status:** Approved`n**Complexity:** 20`n**Verify:** emulator - test`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $demoRepo 'PLAN\DEMO-0002_two.md'), "# DEMO-0002`n`n**Status:** Approved`n**Complexity:** 20`n**Verify:** edit - test`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $portfolio 'PORTFOLIO_QUEUE.md'), "# Queue`n`n## 1`ndemo:DEMO-0001`ndemo:DEMO-0002`n", $utf8)
        $regObj = [pscustomobject]@{
            schemaVersion = '1.0'
            maxWorkers = 2
            pollSeconds = 1
            fill = 'depth'
            queueOrder = 'rank'
            resources = [pscustomobject]@{ build = 3; emulator = 1 }
            repos = @([pscustomobject]@{ key = 'demo'; path = $demoRepo; enabled = $true; hold = $false; rank = 10; concurrent = $false; maxWorkers = 1; permissionMode = 'bypassPermissions' })
            agents = @([pscustomobject]@{ name = 'gemini'; command = 'agy'; model = 'neon'; effort = 'default'; maxParallel = 1 })
            agentOrder = @('gemini')
        }
        [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'), ($regObj | ConvertTo-Json -Depth 10), $utf8)

        $realGetPickerHead = (Get-Item Function:Get-PqPickerHead).ScriptBlock
        $realGetPreflight = if (Test-Path 'Function:\Get-PqPreflightModule') { (Get-Item Function:Get-PqPreflightModule).ScriptBlock } else { $null }
        $realGetStopped = if (Test-Path 'Function:\Get-PqStoppedRepos') { (Get-Item Function:Get-PqStoppedRepos).ScriptBlock } else { $null }
        $realGetOccupied = if (Test-Path 'Function:\Get-PqOccupiedRepos') { (Get-Item Function:Get-PqOccupiedRepos).ScriptBlock } else { $null }
        $realGetQueueOrder = if (Test-Path 'Function:\Get-PqQueueOrder') { (Get-Item Function:Get-PqQueueOrder).ScriptBlock } else { $null }
        function Get-PqPreflightModule { param($HarnessRoot, $InitRepoPath) return $null }
        function Get-PqStoppedRepos { param($Registry) return [string[]]@() }
        function Get-PqOccupiedRepos { param($Registry, [switch]$ReadOnly) return [string[]]@() }
        function Get-PqQueueOrder { param($Registry) return 'rank' }
        function Open-PqLog { param($Writer, $Run) return @{ Path = ''; Written = 0; Errors = 0 } }
        function Close-PqLog { param($Log) return $null }
        function Write-PqEvent {
            param($Log, [string]$Ev, [string]$Run, [string]$Repo, [string]$Id, [string]$Pass, [int]$Worker, [string]$Agent, $Model, $Cx, $D)
            if ($null -ne $Log) { $Log.Written++ }
            $script:capturedEvents.Add([pscustomobject]@{ ev = $Ev; run = $Run; repo = $Repo; id = $Id; pass = $Pass; worker = $Worker; agent = $Agent; model = $Model; cx = $Cx; d = $D })
            return $true
        }
        function Read-PqQueueFile {
            param([string]$Path, [string[]]$KnownRepos, [scriptblock]$TicketLookup)
            return [pscustomobject]@{
                rows = @(
                    [pscustomobject]@{ repo = 'demo'; kind = 'ticket'; id = 'DEMO-0001'; line = 4; package = 1; text = 'demo:DEMO-0001'; pinned = $false }
                    [pscustomobject]@{ repo = 'demo'; kind = 'ticket'; id = 'DEMO-0002'; line = 5; package = 1; text = 'demo:DEMO-0002'; pinned = $false }
                )
                held = @(); bad = @(); hash = 'q1'; bom = $false; eol = "`n"; present = $true
            }
        }
        function Get-PqPickerHead {
            param($RepoPath, $HarnessRoot, $Cache, [switch]$RankProjection, [string[]]$Exclude, [string]$ForceId, [switch]$AllowStageHeld)
            $ex = @($Exclude)
            if ($ForceId) {
                if ($ex -ccontains $ForceId) { return @{ ok = $true; head = $null; payload = $null; why = 'excluded' } }
                return @{ ok = $true; head = @{ id = $ForceId; status = 'Approved'; priority = 50; title = "t $ForceId" }; payload = $null; why = $null }
            }
            foreach ($cid in @('DEMO-0001', 'DEMO-0002')) {
                if ($ex -cnotcontains $cid) {
                    return @{ ok = $true; head = @{ id = $cid; status = 'Approved'; priority = 50; title = "t $cid" }; payload = $null; why = $null }
                }
            }
            return @{ ok = $true; head = $null; payload = @{ selected_none_reason = 'queue-exhausted' }; why = 'none' }
        }
        try {
            $script:fwdCalls = 0
            $fwdFilter = {
                param($rk, $id, $head)
                $script:fwdCalls++
                if ($id -ceq 'DEMO-0001') {
                    return @{ kind = 'resource'; resource = 'emulator'; held = 1; cap = 1; verify = 'emulator'; busyAgents = @(); why = 'resource' }
                }
                return $null
            }
            $nr = Get-PqNextRank -Registry $regObj -HarnessRoot $harness -Slots 1 -StopAfter 1 -AvailabilityFilter $fwdFilter
            Assert-That ($script:fwdCalls -ge 2) "Get-PqNextRank forwarded filter (calls=$($script:fwdCalls))"
            Assert-Eq $nr.candidates[0].id 'DEMO-0002' 'Get-PqNextRank skipped refused DEMO-0001'
            Assert-Eq (@($nr.availabilityRefused | ForEach-Object { $_.id }) -join ',') 'DEMO-0001' 'availabilityRefused returned from Get-PqNextRank'

            $script:fwdCalls = 0
            $nrNamed = Get-PqNextRank -Registry $regObj -HarnessRoot $harness -Slots 1 -StopAfter 1 -NamedTicket 'demo:DEMO-0001' -AvailabilityFilter $fwdFilter
            Assert-Eq $script:fwdCalls 0 'Get-PqNextRank bypassed filter for -NamedTicket'
            Assert-Eq $nrNamed.candidates[0].id 'DEMO-0001' 'named ticket returned'
        }
        finally {
            Set-Item Function:Get-PqPickerHead -Value $realGetPickerHead
            if ($null -ne $realGetPreflight) { Set-Item Function:Get-PqPreflightModule -Value $realGetPreflight }
            if ($null -ne $realGetStopped) { Set-Item Function:Get-PqStoppedRepos -Value $realGetStopped }
            if ($null -ne $realGetOccupied) { Set-Item Function:Get-PqOccupiedRepos -Value $realGetOccupied }
            if ($null -ne $realGetQueueOrder) { Set-Item Function:Get-PqQueueOrder -Value $realGetQueueOrder }
        }
    }

    # Shared mocks for Start-PqLoop end-to-end tests (cases 5-8)
    $loopReg = (Read-PqRegistry).registry
    $savedFunctions = @{}
    foreach ($fnName in @(
        'Read-PqRegistry', 'Get-PqQueuePath', 'Get-PqCodeMaxWriteTime', 'Sync-PqRegisteredQueues',
        'Invoke-PqDiscovery', 'Invoke-PqLedgerWatch', 'Get-PqTranscriptOccupiedRepos', 'Write-PqOwnerAction',
        'Get-PqPickerHead', 'Get-PqXrepoBlock', 'Get-PqRepoOccupancy', 'Get-PqTicketRecord',
        'Get-PqTicketLevelInfo', 'Get-PqTicketVerify', 'Get-PqLiveResourceSnapshot', 'Get-PqLiveProviderSnapshot',
        'Test-PqProviderAvailableForCandidate', 'Request-PqResources', 'Lock-PqRepo', 'Invoke-PqPassChild',
        'Select-PqAgent', 'Get-PqPrimaryResetWait', 'Get-PqDropMark', 'Get-PqAgentLiveCount',
        'Get-PqYieldedAgent', 'Get-PqInfoGrade', 'Test-PqRaterDue', 'Get-PqThrashHeld', 'Get-PqIntakeCapped',
        'Get-PqTicketIds', 'Get-PqRobotLook', 'Read-PqPassOutcome', 'Invoke-PqPostPassCrossAudit',
        'Get-PqPreflightModule', 'Update-PqClaudeMode', 'Invoke-PqUsageFlush', 'Invoke-PqLogArchive',
        'Get-PqHostInfo', 'Select-PqPendingCrossAuditCandidate', 'Close-SzaFileDoMcpClient',
        'Get-PqStoppedRepos', 'Get-PqBreakerState', 'Invoke-PqTicketEscalation',
        'Get-PqLedgerStatuses', 'Get-PqFingerprint', 'Compare-PqFingerprint',
        'Get-PqStopFiles', 'Test-PqPaused', 'Get-PqOccupiedRepos', 'Get-PqWorkerFiles',
        'Get-PqAgentHold', 'Remove-PqAgentHoldAfterPass', 'Get-PqSpecOwnerHash', 'Get-PqQueueOrder',
        'Open-PqLog', 'Close-PqLog', 'Write-PqEvent', 'Read-PqQueueFile', 'Unlock-PqRepo'
    )) {
        if (Test-Path "Function:\$fnName") {
            $savedFunctions[$fnName] = (Get-Item "Function:\$fnName").ScriptBlock
        }
    }

    $script:capturedEvents = [Collections.Generic.List[object]]::new()
    function Clear-LoopLogs {
        $script:capturedEvents.Clear()
        $runsFile = Join-Path $portfolio 'runs.jsonl'
        if ([IO.File]::Exists($runsFile)) { [IO.File]::Delete($runsFile) }
        $stopFile = Join-Path $portfolio 'STOP'
        if ([IO.File]::Exists($stopFile)) { [IO.File]::Delete($stopFile) }
    }
    function Read-LoopEvents {
        return @($script:capturedEvents)
    }

    try {
        function Read-PqRegistry { return @{ ok = $true; hash = 'h1'; registry = $loopReg } }
        function Get-PqQueuePath($Registry) { return (Join-Path $portfolio 'PORTFOLIO_QUEUE.md') }
        function Get-PqCodeMaxWriteTime { return [datetime]::MinValue }
        function Sync-PqRegisteredQueues { param($Path, $Registry, $Key, [switch]$Log) return $null }
        function Invoke-PqDiscovery { param($Registry, $Seen, $HarnessRoot, $Log, $Run, $Worker) return $null }
        function Invoke-PqLedgerWatch { param($Registry, $Log, $Run, $Worker, $Repos, $LivePasses, $PathsCache) return $null }
        function Get-PqTranscriptOccupiedRepos { param($Registry, $HarnessRoot) return @{} }
        function Write-PqOwnerAction { param($Verb) return $null }
        function Get-PqXrepoBlock { param($Registry, $RepoKey, $TicketId, $Snapshots) return $null }
        function Get-PqRepoOccupancy { param($Repo, $Registry, $HarnessRoot, [switch]$SkipTranscript, $TicketId) return @{ occupied = $false } }
        function Get-PqTicketRecord { param($RepoPath, $Id, $HarnessRoot) return [pscustomobject]@{ id = $Id; name = $Id; title = "t $Id"; status = 'Approved'; updated = '2026-12-26 10:00'; file = $(if ($Id -ceq 'DEMO-0001') { 'PLAN/DEMO-0001_one.md' } else { 'PLAN/DEMO-0002_two.md' }) } }
        function Get-PqTicketLevelInfo { param($RepoPath, $TicketId, $Snapshot) $fn = if ($TicketId -ceq 'DEMO-0001') { 'DEMO-0001_one.md' } else { 'DEMO-0002_two.md' }; return [pscustomobject]@{ id = $TicketId; level = 'medium'; why = 'declared'; captureDefault = $false; grade = 20; numeric = $true; pinned = $false; spec = (Join-Path $demoRepo "PLAN\$fn"); parallel = $false } }
        function Get-PqPrimaryResetWait { param($Registry, $TicketStatus, $PickedAgent) return $null }
        function Get-PqDropMark { param($RepoPath, $TicketId, $Snapshot) $fn = if ($TicketId -ceq 'DEMO-0001') { 'DEMO-0001_one.md' } else { 'DEMO-0002_two.md' }; return @{ status = 'Approved'; updated = '2026-12-26 10:00'; specMtime = '2026-12-26T10:00:00.0000000Z'; specFile = (Join-Path $demoRepo "PLAN\$fn") } }
        function Get-PqYieldedAgent { param([string]$Root, [string]$RepoKey, [string]$TicketId) return '' }
        function Test-PqRaterDue { param($Registry, $Info, [string]$Key, $Tried) return $false }
        function Get-PqThrashHeld { param($Registry, $Snapshots) return @() }
        function Get-PqIntakeCapped { param($Registry, [string]$Day) return @() }
        function Get-PqTicketIds { param($RepoPath) return @('DEMO-0001', 'DEMO-0002') }
        function Get-PqRobotLook { param($Repos, $Days, $Cap) return @{ rows = @{} } }
        function Read-PqPassOutcome {
            param($RepoPath, $Instance, $TicketId, $StatusBefore, $ChildExitCode, $HarnessRoot, $JournalOffset)
            return @{
                model = 'neon'; complexity = 'medium'; statusAfter = 'Implemented'; moved = $true; progressed = $false
                outcome = 'ok'; exitCode = 0; launches = 1; limits = 0; usage = $null; costUsd = $null
                finalSummary = ''; finalChecks = ''; finalNext = ''; finalLines = @(); changedFiles = 0; logFile = ''
            }
        }
        function Invoke-PqPostPassCrossAudit {
            param($Registry, $Log, $RunId, $Slot, $RepoKey, $RepoPath, $TicketId, $PassId, $AgentName, $Model, $RouteMax, $StatusBefore, $StatusAfter, $Outcome, [switch]$IsCrossAudit, $CrossAuditEntry, $HarnessRoot)
            return @{ action = 'none' }
        }
        function Get-PqPreflightModule { param($HarnessRoot, $InitRepoPath) return $null }
        function Update-PqClaudeMode { param($Registry) return $null }
        function Invoke-PqUsageFlush { param($Root, [switch]$OncePerUtcDay) return @{ ran = $false; ok = $true; reason = '' } }
        function Invoke-PqLogArchive { param($Root) return @{ files = 0; days = 0 } }
        function Get-PqHostInfo { return [ordered]@{ cpu = 4; ramGb = 16; os = 'win' } }
        function Select-PqPendingCrossAuditCandidate { return $null }
        function Close-SzaFileDoMcpClient { return $null }
        function Get-PqStoppedRepos { param($Registry) return [string[]]@() }
        function Get-PqBreakerState { param($Registry, $Root, $Now) return @{} }
        function Invoke-PqTicketEscalation { return $null }
        function Get-PqLedgerStatuses { param($RepoPath, $HarnessRoot, $TimeoutSeconds, $RankSnapshots, $RepoKey, [switch]$SkipArchive) return @{ 'DEMO-0001' = 'Approved'; 'DEMO-0002' = 'Approved' } }
        function Get-PqFingerprint { param($Registry, $PathsCache, $Extra) return [ordered]@{ k = '1' } }
        function Compare-PqFingerprint { param($Old, $New) return @{ changed = $false; files = @(); repos = @() } }
        function Get-PqStopFiles {
            $sp = Join-Path $portfolio 'STOP'
            if ([IO.File]::Exists($sp)) { return @([pscustomobject]@{ kind = 'all'; target = $null; level = 'pass'; file = $sp }) }
            return @()
        }
        function Test-PqPaused { return $false }
        function Get-PqOccupiedRepos { param($Registry, [switch]$ReadOnly) return [string[]]@() }
        function Get-PqWorkerFiles { return @() }
        function Get-PqAgentHold { param([string]$Name) return $null }
        function Remove-PqAgentHoldAfterPass { return $null }
        function Get-PqSpecOwnerHash { param([string]$SpecPath) return '' }
        function Get-PqQueueOrder { param($Registry) return 'rank' }
        function Open-PqLog { param($Writer, $Run) return @{ Path = ''; Written = 0; Errors = 0 } }
        function Close-PqLog { param($Log) return $null }
        function Write-PqEvent {
            param($Log, [string]$Ev, [string]$Run, [string]$Repo, [string]$Id, [string]$Pass, [int]$Worker, [string]$Agent, $Model, $Cx, $D)
            if ($null -ne $Log) { $Log.Written++ }
            $script:capturedEvents.Add([pscustomobject]@{ ev = $Ev; run = $Run; repo = $Repo; id = $Id; pass = $Pass; worker = $Worker; agent = $Agent; model = $Model; cx = $Cx; d = $D })
            return $true
        }
        function Read-PqQueueFile {
            param([string]$Path, [string[]]$KnownRepos, [scriptblock]$TicketLookup)
            return [pscustomobject]@{
                rows = @(
                    [pscustomobject]@{ repo = 'demo'; kind = 'ticket'; id = 'DEMO-0001'; line = 4; package = 1; text = 'demo:DEMO-0001'; pinned = $false }
                    [pscustomobject]@{ repo = 'demo'; kind = 'ticket'; id = 'DEMO-0002'; line = 5; package = 1; text = 'demo:DEMO-0002'; pinned = $false }
                )
                held = @(); bad = @(); hash = 'q1'; bom = $false; eol = "`n"; present = $true
            }
        }
        function Get-PqPickerHead {
            param($RepoPath, $HarnessRoot, $Cache, [switch]$RankProjection, [string[]]$Exclude, [string]$ForceId, [switch]$AllowStageHeld)
            $ex = @($Exclude)
            if ($ForceId) {
                if ($ex -ccontains $ForceId) { return @{ ok = $true; head = $null; payload = $null; why = 'excluded' } }
                return @{ ok = $true; head = @{ id = $ForceId; status = 'Approved'; priority = 50; title = "t $ForceId" }; payload = $null; why = $null }
            }
            foreach ($cid in @('DEMO-0001', 'DEMO-0002')) {
                if ($ex -cnotcontains $cid) {
                    return @{ ok = $true; head = @{ id = $cid; status = 'Approved'; priority = 50; title = "t $cid" }; payload = $null; why = $null }
                }
            }
            return @{ ok = $true; head = $null; payload = @{ selected_none_reason = 'queue-exhausted' }; why = 'none' }
        }
        function Select-PqAgent {
            param($Registry, $RepoPath, $Level, $Skip, $Score, $Avoid)
            $routeObj = [pscustomobject]@{ ok = $true; min = 0; max = 100; model = 'neon'; effort = '' }
            return @{
                agent = 'gemini'; template = ''; score = 20; fallbacks = @(); route = $routeObj
                record = [pscustomobject]@{ name = 'gemini'; command = 'agy'; argsTemplate = @('--print', '{prompt}'); maxParallel = 1; promptForm = 'file'; routes = @($routeObj) }
            }
        }
        function Get-PqTicketVerify {
            param($RepoPath, $TicketId, $Snapshots, $RepoKey)
            if ($TicketId -ceq 'DEMO-0001') { return 'stage' }
            return 'edit'
        }

        Test-Case '5. Start-PqLoop in-rank resource skip captures snapshots once per turn and deduplicates resource.wait' {
            Clear-LoopLogs
            $script:resSnapCalls = 0
            $script:provSnapCalls = 0
            $script:launchIds = [Collections.Generic.List[string]]::new()
            function Get-PqLiveResourceSnapshot {
                param($Registry)
                $script:resSnapCalls++
                return @{
                    at = [DateTimeOffset]::UtcNow
                    tokens = [ordered]@{
                        build = @{ held = 0; cap = 3 }
                        emulator = @{ held = 0; cap = 1 }
                        stage = @{ held = 1; cap = 1 }
                    }
                    stageKeys = @('stage-1'); emulatorLeases = @(); stageLeases = @('stage-1'); leasesOk = $true; leasesWhy = $null
                }
            }
            function Get-PqLiveProviderSnapshot {
                param($Registry, $Skip)
                $script:provSnapCalls++
                return @{ at = [DateTimeOffset]::UtcNow; agentOrder = @('gemini'); skip = @(); liveCounts = @{}; breaker = @{}; agents = @{}; promptCache = @{} }
            }
            function Test-PqProviderAvailableForCandidate {
                param($Snapshot, $Registry, $RepoPath, $Level, $Score, $Avoid, [switch]$RaterDue)
                return @{ ok = $true; agent = 'gemini'; passOver = $false; busyAgents = [string[]]@(); why = $null; fallbacks = @() }
            }
            function Request-PqResources {
                param($Registry, $RepoKey, $TicketId, $Verify, $PassId)
                return @{ ok = $true; held = @(); stale = @(); why = $null; resource = $null; heldCount = 0; cap = 0 }
            }
            function Lock-PqRepo { param([string]$RepoKey) return (Join-Path $portfolio 'run\repo-demo.lock') }
            function Unlock-PqRepo { param($LockFile) return $null }
            function Invoke-PqPassChild {
                param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $Agent)
                $script:launchIds.Add($TicketId)
                if ($script:launchIds.Count -ge 2) {
                    [IO.File]::WriteAllText((Join-Path $portfolio 'STOP'), '{"level":"pass","by":"test"}', $utf8)
                }
                return @{ code = 0; pid = 12345; killed = $false; halted = $false; failed = $false; error = '' }
            }
            $null = Start-PqLoop -Registry $loopReg -MaxTickets 2 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
            $evs = @(Read-LoopEvents)
            Assert-Eq $script:resSnapCalls 2 "one resource snapshot per turn ($($script:resSnapCalls))"
            Assert-Eq $script:provSnapCalls 2 "one provider snapshot per turn ($($script:provSnapCalls))"
            Assert-Eq ($script:launchIds -join ',') 'DEMO-0002,DEMO-0002' 'DEMO-0001 skipped in-rank, DEMO-0002 launched both turns'
            $resWaits = @($evs | Where-Object { $_.ev -ceq 'resource.wait' -and $_.id -ceq 'DEMO-0001' })
            $resSkips = @($evs | Where-Object { $_.ev -ceq 'dispatch.skip' -and $_.id -ceq 'DEMO-0001' -and $_.d.why -ceq 'resource' })
            $phantomPicks = @($evs | Where-Object { $_.ev -ceq 'dispatch.pick' -and $_.id -ceq 'DEMO-0001' })
            $realPicks = @($evs | Where-Object { $_.ev -ceq 'dispatch.pick' -and $_.id -ceq 'DEMO-0002' })
            Assert-Eq "$($resWaits.Count)/$($resSkips.Count)" '1/1' 'deduplicated resource.wait and dispatch.skip across 2 turns'
            Assert-Eq $phantomPicks.Count 0 'zero phantom dispatch.pick for skipped DEMO-0001'
            Assert-Eq $realPicks.Count 2 'real dispatch.pick emitted for launched DEMO-0002'
        }

        Test-Case '5b. Start-PqLoop launches an emulator ticket with no token while the emulator is leased, and frees a left build token' {
            Clear-LoopLogs
            $script:launchIds = [Collections.Generic.List[string]]::new()
            $script:tokensAtLaunch = -1
            $script:permit = ''
            function Get-PqTicketVerify { param($RepoPath, $TicketId, $Snapshots, $RepoKey) return 'emulator' }
            function Get-PqLiveResourceSnapshot {
                param($Registry)
                return @{
                    at = [DateTimeOffset]::UtcNow
                    tokens = [ordered]@{ build = @{ held = 3; cap = 3 }; emulator = @{ held = 1; cap = 1 }; stage = @{ held = 0; cap = 0 } }
                    stageKeys = @(); emulatorLeases = @('avd:test'); stageLeases = @(); leasesOk = $true; leasesWhy = $null
                }
            }
            function Get-PqLiveProviderSnapshot { param($Registry, $Skip) return $null }
            function Lock-PqRepo { param([string]$RepoKey) return (Join-Path $portfolio 'run\repo-demo.lock') }
            function Unlock-PqRepo { param($LockFile) return $null }
            $buildToken = Get-PqPath -Kind resourceToken -Token 'build' -Repo 'demo' -Id 'DEMO-0001'
            $emuToken = Get-PqPath -Kind resourceToken -Token 'emulator' -Repo 'demo' -Id 'DEMO-0001'
            function Invoke-PqPassChild {
                param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $Agent, $PermitRepo, $PermitPass)
                $script:launchIds.Add($TicketId)
                $script:permit = "$PermitRepo|$([bool]$PermitPass)"
                $script:tokensAtLaunch = @(@($buildToken, $emuToken) | Where-Object { [IO.File]::Exists($_) }).Count
                # What a killed pass leaves behind: the permit wrapper's token, owned by the dispatcher.
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $buildToken))
                $start = (Get-SzaFileDoProcessStart -ProcessId $PID).Utc.ToString('o')
                [IO.File]::WriteAllText($buildToken, (@{ token = 'build'; repo = 'demo'; id = $TicketId; pid = $PID; procStart = $start; pass = $PermitPass } | ConvertTo-Json -Compress), $utf8)
                [IO.File]::WriteAllText((Join-Path $portfolio 'STOP'), '{"level":"pass","by":"test"}', $utf8)
                return @{ code = 0; pid = 12345; killed = $false; halted = $false; failed = $false; error = '' }
            }
            $null = Start-PqLoop -Registry $loopReg -MaxTickets 1 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
            Assert-Eq ($script:launchIds -join ',') 'DEMO-0001' 'the emulator ticket is launched'
            Assert-Eq $script:tokensAtLaunch 0 'no build or emulator token file at launch'
            Assert-Eq $script:permit 'demo|True' 'the permit identity reaches the pass'
            Assert-Eq ([IO.File]::Exists($buildToken)) $false 'the left build token is removed when the pass ends'
        }

        Test-Case '6. Start-PqLoop emits zero dispatch.pick when Request-PqResources rejects or Lock-PqRepo loses race' {
            Clear-LoopLogs
            function Get-PqLiveResourceSnapshot { param($Registry) return $null }
            function Get-PqLiveProviderSnapshot { param($Registry, $Skip) return $null }
            $script:resRejectCount = 0
            $savedRecheck = $script:PqResourceWaitRecheckSeconds
            $script:PqResourceWaitRecheckSeconds = 0
            function Request-PqResources {
                param($Registry, $RepoKey, $TicketId, $Verify, $PassId)
                $script:resRejectCount++
                if ($script:resRejectCount -eq 1) {
                    return @{ ok = $false; held = @(); stale = @(); why = 'resource'; resource = 'build'; heldCount = 3; cap = 3 }
                }
                return @{ ok = $true; held = @('build'); stale = @(); why = $null; resource = 'build'; heldCount = 1; cap = 3; counts = @{ build = @{ held = 1; cap = 3 } } }
            }
            function Lock-PqRepo {
                param([string]$RepoKey)
                [IO.File]::WriteAllText((Join-Path $portfolio 'STOP'), '{"level":"pass","by":"test"}', $utf8)
                return $null
            }
            try {
                $null = Start-PqLoop -Registry $loopReg -PollSeconds 1 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
            }
            finally {
                $script:PqResourceWaitRecheckSeconds = $savedRecheck
            }
            $evs = @(Read-LoopEvents)
            $picks = @($evs | Where-Object { $_.ev -ceq 'dispatch.pick' })
            Assert-Eq $picks.Count 0 'zero dispatch.pick on resource rejection and lock race loss'
            $resWaits = @($evs | Where-Object { $_.ev -ceq 'resource.wait' })
            Assert-Eq $resWaits.Count 1 'resource.wait still emitted on Request-PqResources rejection'
        }

        Test-Case '7. Start-PqLoop empty candidates from availabilityRefused populates wait.enter why and slot-wait loop' {
            function Invoke-PqPassChild {
                param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $Agent)
                throw "Invoke-PqPassChild should not be called in Case 7 (ticket=$TicketId)"
            }
            Clear-LoopLogs
            $script:case7Phase = 1
            $script:liveCalls = 0
            $script:observedWaitAgent = ''
            $script:observedWaitSince = ''
            function Get-PqLiveResourceSnapshot {
                param($Registry)
                if ($script:case7Phase -eq 1) {
                    return @{
                        at = [DateTimeOffset]::UtcNow
                        tokens = [ordered]@{
                            build = @{ held = 0; cap = 3 }
                            emulator = @{ held = 0; cap = 1 }
                            stage = @{ held = 1; cap = 1 }
                        }
                        stageKeys = @('stage-1'); emulatorLeases = @(); stageLeases = @('stage-1'); leasesOk = $true; leasesWhy = $null
                    }
                }
                return $null
            }
            function Get-PqTicketVerify { param($RepoPath, $TicketId, $Snapshots, $RepoKey) return 'stage' }
            function Get-PqLiveProviderSnapshot {
                param($Registry, $Skip)
                if ($script:case7Phase -eq 2) {
                    return @{ at = [DateTimeOffset]::UtcNow; agentOrder = @('gemini'); skip = @(); liveCounts = @{ gemini = 1 }; breaker = @{}; agents = @{}; promptCache = @{} }
                }
                return $null
            }
            function Test-PqProviderAvailableForCandidate {
                param($Snapshot, $Registry, $RepoPath, $Level, $Score, $Avoid, [switch]$RaterDue)
                return @{ ok = $false; agent = $null; passOver = $false; busyAgents = [string[]]@('gemini'); why = 'maxParallel'; fallbacks = @() }
            }
            function Get-PqAgentLiveCount([string]$Name) {
                $script:liveCalls++
                $wf = Join-Path $portfolio 'run\worker-1.json'
                if ([IO.File]::Exists($wf)) {
                    $st = Read-PqState $wf
                    if ($st.PSObject.Properties['waitAgent'] -and $st.waitAgent) { $script:observedWaitAgent = [string]$st.waitAgent }
                    if ($st.PSObject.Properties['waitSince'] -and $st.waitSince) { $script:observedWaitSince = [string]$st.waitSince }
                }
                [IO.File]::WriteAllText((Join-Path $portfolio 'STOP'), '{"level":"pass","by":"test"}', $utf8)
                return 0
            }
            $script:case7Fps = 0
            $realGetFp = (Get-Item Function:Get-PqFingerprint).ScriptBlock
            $realCmpFp = (Get-Item Function:Compare-PqFingerprint).ScriptBlock
            function Get-PqFingerprint { param($Registry, $PathsCache, $Extra) $script:case7Fps++; return [ordered]@{ k = [string]$script:case7Fps } }
            function Compare-PqFingerprint {
                param($Old, $New)
                if ($script:case7Phase -eq 1) {
                    $script:case7Phase = 2
                    return @{ changed = $true; files = @('resources'); repos = @() }
                }
                return @{ changed = $false; files = @(); repos = @() }
            }
            $savedWaitMs = $script:PqWaitPollMsOverride
            $savedSlotWaitMs = $script:PqSlotWaitPollMsOverride
            $script:PqWaitPollMsOverride = 10
            $script:PqSlotWaitPollMsOverride = 10
            $out7 = @()
            try {
                $out7 = @(Start-PqLoop -Registry $loopReg -PollSeconds 30 -Until ([DateTime]::Now.AddSeconds(15)) 6>&1)
            }
            finally {
                $script:PqWaitPollMsOverride = $savedWaitMs
                $script:PqSlotWaitPollMsOverride = $savedSlotWaitMs
                Set-Item Function:Get-PqFingerprint -Value $realGetFp
                Set-Item Function:Compare-PqFingerprint -Value $realCmpFp
            }
            $console7 = (@($out7 | Where-Object { $_ -isnot [int] }) | Out-String)
            $evs7 = @(Read-LoopEvents)
            $waitEnters = @($evs7 | Where-Object { $_.ev -ceq 'wait.enter' })
            $weRes = @($waitEnters | Where-Object { $w = $_.d.why; if ($w -is [Collections.IDictionary]) { $w.Contains('resource') } else { $null -ne $w.PSObject.Properties['resource'] } }) | Select-Object -First 1
            $weProv = @($waitEnters | Where-Object { $w = $_.d.why; if ($w -is [Collections.IDictionary]) { $w.Contains('noAgent') } else { $null -ne $w.PSObject.Properties['noAgent'] } }) | Select-Object -First 1
            Assert-That ($null -ne $weRes) 'wait.enter emitted for resource-blocked queue'
            $resHasNone = if ($weRes.d.why -is [Collections.IDictionary]) { $weRes.d.why.Contains('none') } else { $null -ne $weRes.d.why.PSObject.Properties['none'] }
            Assert-Eq ([int]$weRes.d.why['resource']) 2 'wait.enter why.resource counts both skipped tickets'
            Assert-That (-not $resHasNone) 'wait.enter why never reports none (resource)'
            Assert-That ($null -ne $weProv) 'wait.enter emitted for maxParallel-blocked queue'
            $provHasNone = if ($weProv.d.why -is [Collections.IDictionary]) { $weProv.d.why.Contains('none') } else { $null -ne $weProv.d.why.PSObject.Properties['none'] }
            Assert-Eq ([int]$weProv.d.why['noAgent']) 2 'wait.enter why.noAgent counts skipped tickets'
            Assert-That (-not $provHasNone) 'wait.enter why never reports none (provider)'
            Assert-Eq $script:observedWaitAgent 'gemini' 'Set-PqWorkerWait recorded busy gemini'
            Assert-That (-not [string]::IsNullOrEmpty($script:observedWaitSince)) 'Set-PqWorkerWait recorded waitSince'
            Assert-That ($script:liveCalls -ge 1) 'wait loop checked Get-PqAgentLiveCount for busy provider'
            Assert-That ($console7 -match 'waiting for a gemini slot, first in line \(checking every 5 s\)') "console used Format-PqSlotWaitLine (got: $console7)"
        }

        Test-Case '8. Bypass parity: -NamedTicket bypasses in-rank filter; cross-audit and carryOn skip AvailabilityFilter' {
            Clear-LoopLogs
            $script:namedResSnap = 0
            $script:namedProvSnap = 0
            $script:namedLaunched = 0
            function Get-PqLiveResourceSnapshot { param($Registry) $script:namedResSnap++; return $null }
            function Get-PqLiveProviderSnapshot { param($Registry, $Skip) $script:namedProvSnap++; return $null }
            function Get-PqTicketVerify { param($RepoPath, $TicketId, $Snapshots, $RepoKey) return 'edit' }
            function Request-PqResources { param($Registry, $RepoKey, $TicketId, $Verify, $PassId) return @{ ok = $true; held = @(); stale = @(); why = $null; resource = $null; heldCount = 0; cap = 0 } }
            function Lock-PqRepo { param([string]$RepoKey) return (Join-Path $portfolio 'run\repo-demo.lock') }
            function Unlock-PqRepo { param($LockFile) return $null }
            function Invoke-PqPassChild {
                param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $Agent)
                $script:namedLaunched++
                return @{ code = 0; pid = 12345; killed = $false; halted = $false; failed = $false; error = '' }
            }
            $null = Start-PqLoop -Registry $loopReg -OnlyTicket 'demo:DEMO-0001' -MaxTickets 1 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
            Assert-Eq $script:namedResSnap 0 '-NamedTicket did not capture resource snapshot'
            Assert-Eq $script:namedProvSnap 0 '-NamedTicket did not capture provider snapshot'
            Assert-Eq $script:namedLaunched 1 '-NamedTicket still launched'

            $loopText = [IO.File]::ReadAllText((Join-Path $pqLib 'loop.ps1'))
            $namedLine = ([regex]::Match($loopText, '(?m)^.*Get-PqNextRank.*-NamedTicket.*$')).Value
            Assert-That ($namedLine -and $namedLine -notmatch 'AvailabilityFilter') 'NamedTicket Get-PqNextRank call omits -AvailabilityFilter'
            $carryBlock = ([regex]::Match($loopText, '(?s)elseif \(\$carryOn\) \{.*?continue\s*\}')).Value
            Assert-That ($carryBlock -and $carryBlock -notmatch 'AvailabilityFilter|Get-PqLiveResourceSnapshot|Get-PqLiveProviderSnapshot') 'carryOn branch omits AvailabilityFilter'
            $caBlock = ([regex]::Match($loopText, '(?s)if \(\$isCrossAuditPass\) \{\s*\}')).Value
            Assert-That ($caBlock -and $caBlock -notmatch 'AvailabilityFilter') 'cross-audit branch omits AvailabilityFilter'
        }
    }
    finally {
        foreach ($fnName in $savedFunctions.Keys) {
            Set-Item "Function:\$fnName" -Value $savedFunctions[$fnName]
        }
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $priorRoot
    $env:SZA_PROJECT_ROOT = $priorProject
    if (-not $KeepScratch) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($script:failed -gt 0) {
    Write-Host "pq-in-rank-filter: FAIL ($($script:failed) failed, $($script:passed) passed)" -ForegroundColor Red
    exit 1
}
Write-Host "pq-in-rank-filter: PASS ($($script:passed) cases)" -ForegroundColor Green
exit 0
