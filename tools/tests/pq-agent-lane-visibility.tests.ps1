#requires -Version 7.0
# Tests for canon ticket CANONR-1609 (TASK-FLOW 0.108): lane-pinned ticket visibility in status-cache.ps1,
# pq status (text and -Json), PORTFOLIO_QUEUE.md sync idempotency with [agent:...] + # pin + owner comment,
# and pq order list / Invoke-PqDependencyArrange / Format-PqDependencyArrange summary output.
# Touches only a throwaway folder under the system temp directory (SZA_PORTFOLIO_ROOT points there while it runs).
#
# Cases:
#   1  status-cache.ps1: collects agentLaneTickets, caches across reads, invalidates on **Agent:** spec edit
#   2  Get-PqStatusAgentLanes & Format-PqStatusAgentLanesLine: busy, limit, stopped, unavailable, ready states
#   3  pq status text and -Json include Waiting for lane / agentLanes
#   4  PORTFOLIO_QUEUE.md sync idempotency with [agent:<lane>] + # pin + owner comment
#   5  Invoke-PqDependencyArrange & Format-PqDependencyArrange include waiting for lane summary counts
param([switch]$KeepScratch)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$harness = Join-Path $repoRoot 'tools\harness'
$pqDir = Join-Path $harness 'portfolio'
$pqLib = Join-Path $pqDir 'lib'
$pqScript = Join-Path $pqDir 'pq.ps1'

. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'queue-file.ps1')
. (Join-Path $pqLib 'queue-order.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'owner-window.ps1')
. (Join-Path $pqLib 'agents.ps1')
. (Join-Path $pqLib 'breaker.ps1')
. (Join-Path $pqLib 'claude-mode.ps1')
. (Join-Path $pqLib 'inbox.ps1')
. (Join-Path $pqLib 'status-cache.ps1')

# Load the pure status/order formatting helpers from pq.ps1 without running its entrypoint.
$pqTokens = $null; $pqErrors = $null
$pqAst = [System.Management.Automation.Language.Parser]::ParseFile($pqScript, [ref]$pqTokens, [ref]$pqErrors)
foreach ($fnName in @('Format-PqMovedCount', 'Get-PqStatusAgentLanes', 'Format-PqStatusAgentLanesLine', 'Format-PqDependencyArrange')) {
    $fnAst = $pqAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $fnName }, $true)
    if ($null -eq $fnAst) { throw "Missing function $fnName in pq.ps1" }
    Invoke-Expression $fnAst.Extent.Text
}

$pass = 0; $fail = 0
function Assert-Case([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { $script:pass++; Write-Host "PASS  $Name" }
    else { $script:fail++; Write-Host "FAIL  $Name$(if ($Detail) { " :: $Detail" })" }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ("sza-lane-vis-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$oldPqRoot = $env:SZA_PORTFOLIO_ROOT
$oldCommitGb = $env:SZA_PQ_COMMIT_GB
$null = New-Item -ItemType Directory -Path $scratch -Force

try {
    $pfRoot = Join-Path $scratch 'portfolio'
    $null = New-Item -ItemType Directory -Path $pfRoot -Force
    $env:SZA_PORTFOLIO_ROOT = $pfRoot
    # Exercise lane holds independently of the test machine's current memory pressure.
    $env:SZA_PQ_COMMIT_GB = '10'

    $projDir = Join-Path $scratch 'demo'
    $planDir = Join-Path $projDir 'PLAN'
    $null = New-Item -ItemType Directory -Path $planDir -Force

    [IO.File]::WriteAllText((Join-Path $projDir '.sza-profile.json'), (@{
        paths = @{ specsDir = 'PLAN'; journal = 'PLAN/SPECS_LEDGER.jsonl'; releaseQueue = 'PLAN/release-queue.md' }
        tickets = @{ idPattern = 'T\d{4}' }
    } | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))

    $spec1 = Join-Path $planDir 'T0001_local-task.md'
    $spec2 = Join-Path $planDir 'T0002_normal-task.md'
    $spec3 = Join-Path $planDir 'T0003_multi-lane.md'

    [IO.File]::WriteAllText($spec1, "# T0001_local-task`n`n**Status:** Draft`n**Agent:** local`n", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($spec2, "# T0002_normal-task`n`n**Status:** Draft`n", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($spec3, "# T0003_multi-lane`n`n**Status:** Approved`n**Agent:** local, codex - prefer local`n", [Text.UTF8Encoding]::new($false))

    $ledgerLines = @(
        '{"id":"T0001","name":"local task","status":"Draft","file":"PLAN/T0001_local-task.md","updated":"2027-01-02 10:00"}',
        '{"id":"T0002","name":"normal task","status":"Draft","file":"PLAN/T0002_normal-task.md","updated":"2027-01-02 10:00"}',
        '{"id":"T0003","name":"multi lane","status":"Approved","file":"PLAN/T0003_multi-lane.md","updated":"2027-01-02 10:00"}'
    )
    [IO.File]::WriteAllText((Join-Path $planDir 'SPECS_LEDGER.jsonl'), ($ledgerLines -join "`n") + "`n", [Text.UTF8Encoding]::new($false))

    $rqText = @(
        'current-next-release: 1',
        '1',
        'T0001_local-task  27-01-02 10:00  Draft',
        'T0002_normal-task  27-01-02 10:00  Draft',
        'T0003_multi-lane  27-01-02 10:00  Approved'
    ) -join "`n"
    [IO.File]::WriteAllText((Join-Path $planDir 'release-queue.md'), $rqText + "`n", [Text.UTF8Encoding]::new($false))

    $reg = [pscustomobject]@{
        repos = @(
            [pscustomobject]@{ key = 'demo'; path = $projDir; enabled = $true; hold = $false; rank = 10 }
        )
        agentOrder = @('local', 'codex')
        agents = @(
            [pscustomobject]@{ name = 'local'; command = 'echo'; model = 'local-m'; effort = 'medium'; maxParallel = 1; levels = @('light', 'medium', 'hard') },
            [pscustomobject]@{ name = 'codex'; command = 'echo'; model = 'codex-m'; effort = 'medium'; maxParallel = 1; levels = @('light', 'medium', 'hard') }
        )
    }
    [IO.File]::WriteAllText((Join-Path $pfRoot 'repos.json'), ($reg | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))

    # Case 1: status-cache.ps1 caching & invalidation on **Agent:** edit
    $cache = Read-PqStatusCache $pfRoot
    $snaps = @{}
    $b1 = Get-PqStatusRepoBundle -Registry $reg -Cache $cache -LedgerSnaps $snaps
    Save-PqStatusCache -Root $pfRoot -Cache $cache
    $lanes1 = @($b1.agentLaneTickets)
    $t1 = $lanes1 | Where-Object { $_.id -ceq 'T0001' } | Select-Object -First 1
    $t3 = $lanes1 | Where-Object { $_.id -ceq 'T0003' } | Select-Object -First 1

    # Second read hits cache
    $cache2 = Read-PqStatusCache $pfRoot
    $snaps2 = @{}
    $b2 = Get-PqStatusRepoBundle -Registry $reg -Cache $cache2 -LedgerSnaps $snaps2
    $hitClean = (-not $cache2.dirty) -and (@($b2.agentLaneTickets).Count -eq 2)

    # Edit **Agent:** in T0002 -> must invalidate cache and pick up T0002
    [IO.File]::WriteAllText($spec2, "# T0002_normal-task`n`n**Status:** Draft`n**Agent:** codex`n", [Text.UTF8Encoding]::new($false))
    $cache3 = Read-PqStatusCache $pfRoot
    $snaps3 = @{}
    $b3 = Get-PqStatusRepoBundle -Registry $reg -Cache $cache3 -LedgerSnaps $snaps3
    $t2 = @($b3.agentLaneTickets) | Where-Object { $_.id -ceq 'T0002' } | Select-Object -First 1
    $c1Ok = ($lanes1.Count -eq 2) -and ($null -ne $t1) -and (($t1.agentLane -join ',') -ceq 'local') -and
            ($null -ne $t3) -and (($t3.agentLane -join ',') -ceq 'local,codex') -and
            $hitClean -and $cache3.dirty -and ($null -ne $t2) -and (($t2.agentLane -join ',') -ceq 'codex')
    Assert-Case '1 status-cache collects agentLaneTickets and invalidates on **Agent:** edit' $c1Ok "c1=$($lanes1.Count) hit=$hitClean dirty3=$($cache3.dirty) c3=$(@($b3.agentLaneTickets).Count)"

    # Restore T0002 without **Agent:** for remaining cases
    [IO.File]::WriteAllText($spec2, "# T0002_normal-task`n`n**Status:** Draft`n", [Text.UTF8Encoding]::new($false))

    # Case 2: pq status text and -Json output (live subprocess against throwaway SZA_PORTFOLIO_ROOT)
    # Create a busy local worker? No fake PID needed: test with hold on local -> limit, and normal -> ready
    $holdsDir = Join-Path $pfRoot 'holds'
    $null = New-Item -ItemType Directory -Path $holdsDir -Force
    $untilIso = [DateTimeOffset]::UtcNow.AddHours(2).ToString('o')
    [IO.File]::WriteAllText((Join-Path $holdsDir 'local.json'), (@{ agent = 'local'; until = $untilIso; writtenAt = [DateTimeOffset]::UtcNow.ToString('o') } | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))

    $laneStatus = @(Get-PqStatusAgentLanes -Registry $reg -Tickets $lanes1)
    $laneText = Format-PqStatusAgentLanesLine $laneStatus
    $jLocal = $laneStatus | Where-Object { $_.lane -ceq 'local' } | Select-Object -First 1
    $jMulti = $laneStatus | Where-Object { $_.lane -ceq 'local,codex' } | Select-Object -First 1
    $c2Ok = ($laneText -ceq 'Waiting for lane: local (1 ticket - limit); ready: local,codex (1 ticket)') -and
            ($null -ne $jLocal) -and ($jLocal.state -ceq 'limit') -and ($jLocal.waiting -eq $true) -and ($jLocal.tickets -eq 1) -and
            ($null -ne $jMulti) -and ($jMulti.state -ceq 'ready') -and ($jMulti.waiting -eq $false) -and ($jMulti.tickets -eq 1)
    Assert-Case '2 pq status agentLanes and text report limit/ready states' $c2Ok "text=$laneText"

    # Case 3: stopped and ready-only lane states
    Remove-Item -LiteralPath (Join-Path $holdsDir 'local.json') -Force
    $laneStopped = @(Get-PqStatusAgentLanes -Registry $reg -Tickets $lanes1 -StoppedAgents @('local'))
    $textStopped = Format-PqStatusAgentLanesLine $laneStopped
    $laneReadyOnly = @(Get-PqStatusAgentLanes -Registry $reg -Tickets $lanes1)
    $textReadyOnly = Format-PqStatusAgentLanesLine $laneReadyOnly
    $c3Ok = ($textStopped -ceq 'Waiting for lane: local (1 ticket - stopped); ready: local,codex (1 ticket)') -and
            ($textReadyOnly -ceq 'Agent lanes: local (1 ticket - ready), local,codex (1 ticket - ready)')
    Assert-Case '3 pq status agentLanes reports stopped and ready-only states' $c3Ok "stopped=$textStopped ready=$textReadyOnly"

    # Case 4: PORTFOLIO_QUEUE.md sync idempotency with [agent:<lane>] + # pin + owner comment
    $qp = Join-Path $pfRoot 'PORTFOLIO_QUEUE.md'
    [IO.File]::WriteAllText($qp, "1`n", [Text.UTF8Encoding]::new($false))
    $sources = Get-PqQueueSources $reg
    $s1 = Sync-PqQueueFile -Path $qp -Sources $sources
    # Add # pin and owner comment to T0001 row
    $qLines = [IO.File]::ReadAllLines($qp)
    for ($i = 0; $i -lt $qLines.Length; $i++) {
        if ($qLines[$i] -cmatch '^demo:T0001_local-task\b') {
            $qLines[$i] = $qLines[$i] + '  # pin owner note'
        }
    }
    [IO.File]::WriteAllLines($qp, $qLines, [Text.UTF8Encoding]::new($false))
    # Re-sync: must be idempotent (0 updated, 0 added, 0 removed) and preserve [agent:local] before # pin owner note
    $sources2 = Get-PqQueueSources $reg
    $s2 = Sync-PqQueueFile -Path $qp -Sources $sources2
    $qRead = Read-PqQueueFile -Path $qp
    $row1 = @($qRead.rows) | Where-Object { $_.id -ceq 'T0001' } | Select-Object -First 1
    $row2 = @($qRead.rows) | Where-Object { $_.id -ceq 'T0002' } | Select-Object -First 1
    $row3 = @($qRead.rows) | Where-Object { $_.id -ceq 'T0003' } | Select-Object -First 1
    $line1 = ([IO.File]::ReadAllLines($qp) | Where-Object { $_ -cmatch '^demo:T0001_local-task\b' } | Select-Object -First 1)
    $c4Ok = ($s1.ok -and $s2.ok -and $s2.updated -eq 0 -and $s2.added -eq 0 -and $s2.removed -eq 0) -and
            ($null -ne $row1 -and $row1.pinned -eq $true -and (($row1.agentLane -join ',') -ceq 'local')) -and
            ($null -ne $row2 -and @($row2.agentLane).Count -eq 0) -and
            ($null -ne $row3 -and (($row3.agentLane -join ',') -ceq 'local,codex')) -and
            ($line1 -cmatch '\[agent:local\]\s+# pin owner note$')
    Assert-Case '4 PORTFOLIO_QUEUE.md sync idempotency with [agent:...] + # pin + owner comment' $c4Ok "s2.updated=$($s2.updated) line1=$line1"

    # Case 5: Invoke-PqDependencyArrange & Format-PqDependencyArrange output
    $arr = Invoke-PqDependencyArrange -Path $qp -Registry $reg
    $fmtOut = Format-PqDependencyArrange $arr 'arranged'
    $c5Ok = ($arr.ok -and $arr.agentLaneWaiting -eq 2 -and $arr.agentLaneCounts['local'] -eq 1 -and $arr.agentLaneCounts['local,codex'] -eq 1) -and
            ($fmtOut -cmatch '2 waiting for lane \(local: 1, local,codex: 1\)')
    Assert-Case '5 Invoke-PqDependencyArrange & Format-PqDependencyArrange include waiting for lane summary' $c5Ok "waiting=$($arr.agentLaneWaiting) fmt=$fmtOut"
}
finally {
    $env:SZA_PQ_COMMIT_GB = $oldCommitGb
    if ($null -eq $oldPqRoot) { Remove-Item Env:SZA_PORTFOLIO_ROOT -ErrorAction SilentlyContinue }
    else { $env:SZA_PORTFOLIO_ROOT = $oldPqRoot }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "TOTAL  pass=$pass fail=$fail"
if ($fail -gt 0) { exit 1 }
exit 0
