# CANONR-1331 / CANONR-1273: below diskGuard.stopBuildFreeGb a pass that builds is held, by the worker's gate and by with-build-permit.
# Cases: hold with drive/GB/threshold and its two events, above the threshold, a non-build pass, a cross-audit, the
# permit's exit 3 and pass-through, the loop's two call sites, and an end-to-end Start-PqLoop in-rank skip of a build
# pass while a non-build pass runs. Writes only under TEMP.
$ErrorActionPreference = 'Stop'
$lib = Join-Path $PSScriptRoot '..\harness\portfolio\lib'
foreach ($n in 'paths', 'events', 'registry', 'queue-file', 'picker', 'rank', 'ledger-watch', 'xrepo', 'loop', 'agents', 'stop', 'occupancy', 'resources', 'waiting', 'safety-net') { . (Join-Path $lib "$n.ps1") }
$fails = 0; $cases = 0
function Check([string]$Name, [bool]$Ok) { $script:cases++; if ($Ok) { Write-Host "PASS $Name" } else { $script:fails++; Write-Host "FAIL $Name" } }

$box = Join-Path ([IO.Path]::GetTempPath()) "sza-disk-gate-$PID"
$saved = @{}
foreach ($v in 'SZA_PORTFOLIO_ROOT', 'SZA_PQ_DISK_FREE_GB', 'SZA_PQ_PERMIT_OWNER_PID') { $saved[$v] = [Environment]::GetEnvironmentVariable($v) }
try {
    $plain = Join-Path $box 'plain'; $compiled = Join-Path $box 'compiled'
    $port = Join-Path $box 'portfolio'
    $null = New-Item -ItemType Directory -Force -Path $plain, $compiled, (Join-Path $port 'run'), (Join-Path $port 'log'), (Join-Path $plain 'PLAN'), (Join-Path $compiled 'PLAN')
    Set-Content (Join-Path $compiled '.sza-profile.json') '{ "commands": { "compileCheck": "build" } }'
    $env:SZA_PORTFOLIO_ROOT = $port
    $env:SZA_PQ_PERMIT_OWNER_PID = $null

    $env:SZA_PQ_DISK_FREE_GB = '4'
    Check 'edit on a repo without compileCheck is not a build pass' (-not (Test-PqBuildPass -Verify edit -RepoPath $plain))
    Check 'compileCheck, build and emulator are build passes' ((Test-PqBuildPass -Verify edit -RepoPath $compiled) -and (Test-PqBuildPass -Verify build -RepoPath $plain) -and (Test-PqBuildPass -Verify emulator -RepoPath $plain))
    Check 'a cross-audit is not a build pass' (-not (Test-PqBuildPass -Verify build -RepoPath $compiled -CrossAudit))
    $hold = Get-PqDiskBuildHold $compiled @{}
    Check 'low drive holds' ($null -ne $hold)

    $script:events = @()
    function Write-PqEvent { param($Log, $Ev, $Run, $Repo, $Id, $Worker, $D) $script:events += [pscustomobject]@{ ev = $Ev; repo = $Repo; id = $Id; d = $D } }
    $state = @{}
    $said = @(1..2 | ForEach-Object { Send-PqDiskHold -State $state -RunId r -Slot 1 -RepoKey mine -TicketId T-1 -Verify build -Hold $hold 6>&1 }) -join "`n"
    Check 'message names ticket, drive, free GB and threshold, once' ($said -cmatch '^ticket mine:T-1 waits - low disk space on \S+ - 4\.0 GB free, below stopBuildFreeGb 10 GB - the next ticket is taken$')
    Check 'dispatch.skip disk-low and resource.wait disk, once' (($script:events.ev -join ',') -ceq 'dispatch.skip,resource.wait' -and $script:events[0].d.why -ceq 'disk-low' -and $script:events[1].d.resource -ceq 'disk')

    $env:SZA_PQ_DISK_FREE_GB = '50'
    Check 'above the threshold the pass is allowed' ($null -eq (Get-PqDiskBuildHold $compiled @{}))
    Check 'stopBuildFreeGb is read' ($null -ne (Get-PqDiskBuildHold $compiled @{ diskGuard = @{ stopBuildFreeGb = 60 } }))

    $permit = Join-Path $PSScriptRoot '..\harness\portfolio\with-build-permit.ps1'
    $env:SZA_PQ_DISK_FREE_GB = '4'
    $out = @(& pwsh -NoProfile -File $permit pwsh -NoProfile -Command 'exit 7' 2>&1) -join "`n"
    Check 'permit exits 3 with the reason' ($LASTEXITCODE -eq 3 -and $out -cmatch '4\.0 GB free, below stopBuildFreeGb 10 GB')
    $env:SZA_PQ_DISK_FREE_GB = '50'
    & pwsh -NoProfile -File $permit pwsh -NoProfile -Command 'exit 7'
    Check 'permit runs the command above the threshold' ($LASTEXITCODE -eq 7)

    $loopText = Get-Content -Raw (Join-Path $lib 'loop.ps1')
    Check 'the loop filter and launch check both call the gate, pq loads it' ([regex]::Matches($loopText, 'Get-PqDiskBuildHold \$\w+ ').Count -eq 2 -and (Get-Content -Raw (Join-Path $lib '..\pq.ps1')) -match "Join-Path \`$lib 'safety-net\.ps1'")

    # End-to-end Start-PqLoop in-rank disk-hold check: compiled:B-1 (compileCheck) is held in-rank without throwing,
    # emits disk-low skip + disk resource.wait + console reason, and plain:E-1 (edit, no compileCheck) launches.
    $loopReg = [pscustomobject]@{
        repos = @(
            [pscustomobject]@{ key = 'compiled'; path = $compiled; enabled = $true; hold = $false; rank = 10; concurrent = $false; maxWorkers = 1; permissionMode = 'bypassPermissions' }
            [pscustomobject]@{ key = 'plain'; path = $plain; enabled = $true; hold = $false; rank = 20; concurrent = $false; maxWorkers = 1; permissionMode = 'bypassPermissions' }
        )
        maxWorkers = 1; pollSeconds = 1; fill = 'depth'; queueOrder = 'rank'; yieldToOwner = $false
        agents = @([pscustomobject]@{ name = 'gemini'; command = 'agy'; argsTemplate = @('--print', '{prompt}'); maxParallel = 1; promptForm = 'file'; routes = @([pscustomobject]@{ min = 0; max = 100; model = 'neon'; effort = '' }) })
        agentOrder = @('gemini')
    }
    Set-Content (Join-Path $port 'repos.json') ($loopReg | ConvertTo-Json -Depth 10)
    $script:events = @()
    $script:launched = @()
    $env:SZA_PQ_DISK_FREE_GB = '4'
    function Read-PqRegistry { return @{ ok = $true; hash = 'h1'; registry = $loopReg } }
    function Get-PqQueuePath($Registry) { return (Join-Path $port 'PORTFOLIO_QUEUE.md') }
    function Get-PqCodeMaxWriteTime { return [datetime]::MinValue }
    function Sync-PqRegisteredQueues { param($Path, $Registry, $Key, [switch]$Log) return $null }
    function Invoke-PqDiscovery { param($Registry, $Seen, $HarnessRoot, $Log, $Run, $Worker) return $null }
    function Invoke-PqLedgerWatch { param($Registry, $Log, $Run, $Worker, $Repos, $LivePasses, $PathsCache) return $null }
    function Get-PqTranscriptOccupiedRepos { param($Registry, $HarnessRoot) return @{} }
    function Write-PqOwnerAction { param($Verb) return $null }
    function Get-PqXrepoBlock { param($Registry, $RepoKey, $TicketId, $Snapshots) return $null }
    function Get-PqRepoOccupancy { param($Repo, $Registry, $HarnessRoot, [switch]$SkipTranscript, $TicketId) return @{ occupied = $false } }
    function Get-PqTicketRecord { param($RepoPath, $Id, $HarnessRoot) return [pscustomobject]@{ id = $Id; name = $Id; title = "t $Id"; status = 'Approved'; updated = '2026-12-27 10:00'; file = "PLAN/$Id.md" } }
    function Get-PqTicketLevelInfo { param($RepoPath, $TicketId, $Snapshot) return [pscustomobject]@{ id = $TicketId; level = 'medium'; why = 'declared'; captureDefault = $false; grade = 20; numeric = $true; pinned = $false; spec = (Join-Path $RepoPath "PLAN\$TicketId.md"); parallel = $false } }
    function Get-PqTicketVerify { param($RepoPath, $TicketId, $Snapshots, $RepoKey) return 'edit' }
    function Get-PqLiveResourceSnapshot { param($Registry) return @{ at = [DateTimeOffset]::UtcNow; tokens = [ordered]@{ build = @{ held = 0; cap = 3 }; emulator = @{ held = 0; cap = 1 }; stage = @{ held = 0; cap = 1 } }; stageKeys = @(); emulatorLeases = @(); stageLeases = @(); leasesOk = $true; leasesWhy = $null } }
    function Get-PqLiveProviderSnapshot { param($Registry, $Skip) return @{ at = [DateTimeOffset]::UtcNow; agentOrder = @('gemini'); skip = @(); liveCounts = @{}; breaker = @{}; agents = @{}; promptCache = @{} } }
    function Test-PqProviderAvailableForCandidate { param($Snapshot, $Registry, $RepoPath, $Level, $Score, $Avoid, [switch]$RaterDue) return @{ ok = $true; agent = 'gemini'; passOver = $false; busyAgents = [string[]]@(); why = $null; fallbacks = @() } }
    function Request-PqResources { param($Registry, $RepoKey, $TicketId, $Verify, $PassId) return @{ ok = $true; held = @(); stale = @(); why = $null; resource = $null; heldCount = 0; cap = 0 } }
    function Lock-PqRepo { param([string]$RepoKey) return (Join-Path $port "run\repo-$RepoKey.lock") }
    function Unlock-PqRepo { param($LockFile) return $null }
    function Select-PqAgent { param($Registry, $RepoPath, $Level, $Skip, $Score, $Avoid) $r = [pscustomobject]@{ ok = $true; min = 0; max = 100; model = 'neon'; effort = '' }; return @{ agent = 'gemini'; template = ''; score = 20; fallbacks = @(); route = $r; record = $loopReg.agents[0] } }
    function Get-PqPrimaryResetWait { param($Registry, $TicketStatus, $PickedAgent) return $null }
    function Get-PqDropMark { param($RepoPath, $TicketId, $Snapshot) return @{ status = 'Approved'; updated = '2026-12-27 10:00'; specMtime = '2026-12-27T10:00:00.0000000Z'; specFile = (Join-Path $RepoPath "PLAN\$TicketId.md") } }
    function Get-PqYieldedAgent { param([string]$Root, [string]$RepoKey, [string]$TicketId) return '' }
    function Test-PqRaterDue { param($Registry, $Info, [string]$Key, $Tried) return $false }
    function Get-PqThrashHeld { param($Registry, $Snapshots) return @() }
    function Get-PqIntakeCapped { param($Registry, [string]$Day) return @() }
    function Get-PqTicketIds { param($RepoPath) return @('B-1', 'E-1') }
    function Get-PqRobotLook { param($Repos, $Days, $Cap) return @{ rows = @{} } }
    function Read-PqPassOutcome { param($RepoPath, $Instance, $TicketId, $StatusBefore, $ChildExitCode, $HarnessRoot, $JournalOffset) return @{ model = 'neon'; complexity = 'medium'; statusAfter = 'Implemented'; moved = $true; progressed = $false; outcome = 'ok'; exitCode = 0; launches = 1; limits = 0; usage = $null; costUsd = $null; finalSummary = ''; finalChecks = ''; finalNext = ''; finalLines = @(); changedFiles = 0; logFile = '' } }
    function Invoke-PqPostPassCrossAudit { param($Registry, $Log, $RunId, $Slot, $RepoKey, $RepoPath, $TicketId, $PassId, $AgentName, $Model, $RouteMax, $StatusBefore, $StatusAfter, $Outcome, [switch]$IsCrossAudit, $CrossAuditEntry, $HarnessRoot) return @{ action = 'none' } }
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
    function Get-PqLedgerStatuses { param($RepoPath, $HarnessRoot, $TimeoutSeconds, $RankSnapshots, $RepoKey, [switch]$SkipArchive) return @{ 'B-1' = 'Approved'; 'E-1' = 'Approved' } }
    function Get-PqFingerprint { param($Registry, $PathsCache, $Extra) return [ordered]@{ k = '1' } }
    function Compare-PqFingerprint { param($Old, $New) return @{ changed = $false; files = @(); repos = @() } }
    function Get-PqStopFiles { return @() }
    function Test-PqPaused { return $false }
    function Get-PqOccupiedRepos { param($Registry, [switch]$ReadOnly) return [string[]]@() }
    function Get-PqWorkerFiles { return @() }
    function Get-PqAgentHold { param([string]$Name) return $null }
    function Remove-PqAgentHoldAfterPass { return $null }
    function Get-PqSpecOwnerHash { param([string]$SpecPath) return '' }
    function Get-PqQueueOrder { param($Registry) return 'rank' }
    function Open-PqLog { param($Writer, $Run) return @{ Path = ''; Written = 0; Errors = 0 } }
    function Close-PqLog { param($Log) return $null }
    function Read-PqQueueFile {
        param([string]$Path, [string[]]$KnownRepos, [scriptblock]$TicketLookup)
        return [pscustomobject]@{
            rows = @(
                [pscustomobject]@{ repo = 'compiled'; kind = 'ticket'; id = 'B-1'; line = 1; package = 1; text = 'compiled:B-1'; pinned = $false }
                [pscustomobject]@{ repo = 'plain'; kind = 'ticket'; id = 'E-1'; line = 2; package = 1; text = 'plain:E-1'; pinned = $false }
            )
            held = @(); bad = @(); hash = 'q1'; bom = $false; eol = "`n"; present = $true
        }
    }
    function Get-PqPickerHead {
        param($RepoPath, $HarnessRoot, $Cache, [switch]$RankProjection, [string[]]$Exclude, [string]$ForceId, [switch]$AllowStageHeld)
        $id = if ($ForceId) { $ForceId } elseif ($RepoPath -eq $compiled) { 'B-1' } else { 'E-1' }
        if (@($Exclude) -ccontains $id) { return @{ ok = $true; head = $null; payload = @{ selected_none_reason = 'queue-exhausted' }; why = 'none' } }
        return @{ ok = $true; head = @{ id = $id; status = 'Approved'; priority = 50; title = "t $id" }; payload = $null; why = $null }
    }
    function Invoke-PqPassChild {
        param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $Agent)
        $script:launched += "$(Split-Path $RepoPath -Leaf):$TicketId"
        return @{ code = 0; pid = 12345; killed = $false; halted = $false; failed = $false; error = '' }
    }
    $loopErr = ''
    $loopSaid = ''
    try {
        $loopSaid = @(Start-PqLoop -Registry $loopReg -MaxTickets 1 -Until ([DateTime]::Now.AddSeconds(10)) 6>&1) -join "`n"
    }
    catch { $loopErr = $_.Exception.Message }
    $diskSkip = @($script:events | Where-Object { $_.ev -ceq 'dispatch.skip' -and $_.repo -ceq 'compiled' -and $_.id -ceq 'B-1' -and $_.d.why -ceq 'disk-low' })
    $diskWait = @($script:events | Where-Object { $_.ev -ceq 'resource.wait' -and $_.repo -ceq 'compiled' -and $_.id -ceq 'B-1' -and $_.d.resource -ceq 'disk' -and $_.d.held -eq 4 -and $_.d.cap -eq 10 })
    $runErrs = @($script:events | Where-Object { $_.ev -ceq 'run.error' })
    Check 'Start-PqLoop holds build pass in-rank without error and runs non-build pass' (-not $loopErr -and $runErrs.Count -eq 0 -and ($script:launched -join ',') -ceq 'plain:E-1' -and $diskSkip.Count -eq 1 -and $diskWait.Count -eq 1 -and $loopSaid -cmatch 'ticket compiled:B-1 waits - low disk space on \S+ - 4\.0 GB free, below stopBuildFreeGb 10 GB')
}
finally {
    foreach ($v in $saved.Keys) { [Environment]::SetEnvironmentVariable($v, $saved[$v]) }
    if (Test-Path $box) { Remove-Item -Recurse -Force $box }
}
"pq-disk-gate: $($cases - $fails)/$cases passed"
exit $(if ($fails) { 1 } else { 0 })
