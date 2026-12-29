#requires -Version 7.0
<#
.SYNOPSIS
    Fast suite for CANONR-1453 (TASK-FLOW 0.98 section 73 item D):
    single-source maxParallel/build/emulator slot counting across host-backed and direct passes,
    FileDO session resources device/lease reads with fallback on "unknown", and immediate slot
    reclamation after killed/stopped passes.

.DESCRIPTION
    Uses a throwaway scratch folder, one helper sleep process for live-worker ownership checks,
    and a stateful fake .ps1 filedo stub (no real filedo host, no adb, no real registry). Cases:

      1. Mixed host-backed and direct maxParallel counting without double-counting (sessionId dedup,
         ended session ignored, startup-window ticket-prefix dedup, unmatched host session counted,
         Select-PqAgent, Get-PqLiveProviderSnapshot, Test-PqShouldYieldSlot, Request-PqWorkerAssignment).
      2. FileDO session resources device/lease reads when devicesStatus='ok' and leasesStatus='ok'
         (including Request-PqResources emulator/stage cap checks), plus fallback to
         device-lease.ps1 Status -Json on devicesStatus='unknown', leasesStatus='unknown',
         use='unknown', and too-old.
      3. Single-source build and emulator cap enforcement without double-counting across
         Request-PqResources, with-build-permit.ps1 (registry cap wins over FileDO limit; passthrough
         and exit 3 busy), and _device-lease.ps1 (merged FileDO + local emulator leases, dedup by id,
         and unknown fallback).
      4. Immediate slot reclamation after killed/stopped host-backed and direct passes
         (Invoke-PqStopCleanup stops session, clears worker state, removes build/emulator/stage tokens,
         releases owned device lease; Reclaim-PqDeadWorker stops orphaned session and removes dead tokens).
#>
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$pqLib = Join-Path $harness 'portfolio/lib'
$devicesDir = Join-Path $harness 'devices'

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-unified-slots-' + [guid]::NewGuid().ToString('N'))
$portfolio = Join-Path $scratch 'portfolio'
$demoRepo = Join-Path $scratch 'demo-repo'
$profileDir = Join-Path $scratch 'home'
$transcripts = Join-Path $profileDir '.claude\projects\p'
foreach ($d in @(
    $portfolio,
    (Join-Path $portfolio 'run'),
    (Join-Path $portfolio 'log'),
    (Join-Path $portfolio 'devices'),
    (Join-Path $demoRepo 'PLAN'),
    (Join-Path $demoRepo 'temp/spec-queue'),
    $transcripts
)) {
    $null = [IO.Directory]::CreateDirectory($d)
}

$utf8 = [Text.UTF8Encoding]::new($false)
$savedEnv = @{}
foreach ($k in @(
    'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'USERPROFILE',
    'FILEDO_CLI_DISABLE', 'FILEDO_CLI_EXE', 'FILEDO_STATE_DIR',
    'FAKE_FILEDO_MODE', 'FAKE_FILEDO_STATE',
    'SZA_TICKET_SOURCE', 'SZA_AGENT_ID',
    'SZA_PQ_PERMIT_OWNER_PID', 'SZA_PQ_PERMIT_REPO', 'SZA_PQ_PERMIT_ID', 'SZA_PQ_PERMIT_PASS',
    'SZA_STAGE_CONFIG', 'SZA_DEVICE_FREE_MEMORY_GB'
)) {
    $savedEnv[$k] = [Environment]::GetEnvironmentVariable($k)
}

$env:SZA_PORTFOLIO_ROOT = $portfolio
$env:SZA_PROJECT_ROOT = $demoRepo
$env:USERPROFILE = $profileDir
$env:FILEDO_CLI_DISABLE = ''
$env:FILEDO_STATE_DIR = Join-Path $scratch 'empty-state'
$env:SZA_STAGE_CONFIG = Join-Path $portfolio 'stage.json'
$env:SZA_DEVICE_FREE_MEMORY_GB = '8'

. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'picker.ps1')
. (Join-Path $pqLib 'occupancy.ps1')
. (Join-Path $pqLib 'agents.ps1')
. (Join-Path $pqLib 'stop.ps1')
. (Join-Path $pqLib 'resources.ps1')
. (Join-Path $devicesDir '_device-lease.ps1')

$stub = Join-Path $scratch 'fake-filedo.ps1'
$stubState = Join-Path $scratch 'stub-state.json'
$env:FILEDO_CLI_EXE = $stub
$env:FAKE_FILEDO_STATE = $stubState

$stubCode = @'
param([Parameter(ValueFromRemainingArguments)][string[]]$Rest)
$mode = if ($env:FAKE_FILEDO_MODE) { $env:FAKE_FILEDO_MODE } else { 'default' }
$stateFile = $env:FAKE_FILEDO_STATE
$utf8 = [Text.UTF8Encoding]::new($false)
function Emit($obj, [int]$code = 0) {
    Write-Output ($obj | ConvertTo-Json -Compress -Depth 12)
    exit $code
}
function Load-StubState {
    if ($stateFile -and [IO.File]::Exists($stateFile)) {
        return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($stateFile, $utf8)) -DateKind String)
    }
    return [pscustomobject]@{ sessions = @(); resources = $null; stoppedIds = @() }
}
function Save-StubState($st) {
    if ($stateFile) {
        [IO.File]::WriteAllText($stateFile, ($st | ConvertTo-Json -Compress -Depth 12), $utf8)
    }
}
if ($Rest.Count -ge 1 -and $Rest[0] -ceq 'commands') {
    if ($mode -ceq 'too-old') {
        Emit ([ordered]@{
            schemaVersion = 1; status = 'done'; exitCode = 0
            families = @([ordered]@{ name = 'session'; operations = @([ordered]@{ name = 'session list'; options = @('--json') }) })
        }) 0
    }
    Emit ([ordered]@{
        schemaVersion = 1; status = 'done'; exitCode = 0
        families = @([ordered]@{
            name = 'session'
            operations = @(
                [ordered]@{ name = 'session start'; options = @('--json') }
                [ordered]@{ name = 'session list'; options = @('--json') }
                [ordered]@{ name = 'session stop'; options = @('--json') }
                [ordered]@{ name = 'session resources'; options = @('--json') }
            )
        })
    }) 0
}
if ($Rest.Count -ge 2 -and $Rest[0] -ceq 'session') {
    $sub = $Rest[1]
    $st = Load-StubState
    if ($sub -ceq 'list') {
        Emit ([ordered]@{
            schemaVersion = 1; status = 'done'; exitCode = 0
            data = [ordered]@{ hostRunning = $true; hostPid = 4242; sessions = @($st.sessions) }
        }) 0
    }
    if ($sub -ceq 'stop') {
        $sid = if ($Rest.Count -ge 3) { [string]$Rest[2] } else { '' }
        $remaining = @($st.sessions | Where-Object { [string]$_.id -cne $sid })
        $stopped = @(@($st.stoppedIds) + @($sid))
        Save-StubState ([pscustomobject]@{ sessions = $remaining; resources = $st.resources; stoppedIds = $stopped })
        Emit ([ordered]@{
            schemaVersion = 1; status = 'done'; exitCode = 0
            data = [ordered]@{ session = [ordered]@{ id = $sid; state = 'ended'; exitCode = 0 } }
        }) 0
    }
    if ($sub -ceq 'resources') {
        if ($mode -ceq 'res-error') {
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; exitCode = 12; reason = 'ipc-error'; message = 'pipe broken' }) 12
        }
        if ($null -ne $st.resources) {
            Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = $st.resources }) 0
        }
        Emit ([ordered]@{
            schemaVersion = 1; status = 'done'; exitCode = 0
            data = [ordered]@{
                hostRunning = $true; hostStatus = 'running'; hostPid = 4242
                memory = [ordered]@{ status = 'ok'; availableMB = 8192; totalMB = 32768; minFreeMemoryMB = 0 }
                cpu = [ordered]@{ status = 'ok'; percent = 15.0; sampleMs = 100 }
                slotsStatus = 'ok'; slots = @()
                devicesStatus = 'ok'; leasesStatus = 'ok'; adbStatus = 'ok'; devices = @()
            }
        }) 0
    }
}
Emit ([ordered]@{ schemaVersion = 1; status = 'error'; exitCode = 10; message = "unexpected args: $($Rest -join ' ')" }) 10
'@
[IO.File]::WriteAllText($stub, $stubCode, $utf8)

$script:lastStubMode = ''
function Set-StubState {
    param($Sessions = @(), $Resources = $null, [string]$Mode = 'default', [switch]$ResetSupportCache)
    $env:FAKE_FILEDO_MODE = $Mode
    if ($ResetSupportCache -or $Mode -cne $script:lastStubMode) {
        $script:PqResourcesSupportCache = $null
        $script:PqSessionResourcesSupportCache = $null
        $script:DeviceFileDoSupportCache = $null
        $script:lastStubMode = $Mode
    }
    [IO.File]::WriteAllText($stubState, ([ordered]@{ sessions = @($Sessions); resources = $Resources; stoppedIds = @() } | ConvertTo-Json -Compress -Depth 12), $utf8)
}

function Get-StubState {
    return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($stubState, $utf8)) -DateKind String)
}

function Clear-PortfolioRunState {
    foreach ($sub in @('run', 'devices', 'resources')) {
        $d = Join-Path $portfolio $sub
        if ([IO.Directory]::Exists($d)) { Remove-Item -LiteralPath $d -Recurse -Force }
        $null = [IO.Directory]::CreateDirectory($d)
    }
}

function Write-WorkerFile {
    param(
        [int]$Slot,
        [int]$OwnerPid,
        [string]$StartedAt,
        [string]$Repo = 'demo',
        [string]$Ticket = '',
        [string]$Agent = '',
        [string]$SessionId = '',
        [string]$LaunchBackend = '',
        [string]$FileDoExe = '',
        [string]$Pass = ''
    )
    $now = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $obj = [ordered]@{
        pid        = $OwnerPid
        startedAt  = $StartedAt
        repository = $Repo
        ticket     = $Ticket
        title      = ''
        agent      = $Agent
        since      = $now
        seen       = $now
    }
    if ($SessionId) { $obj.sessionId = $SessionId }
    if ($LaunchBackend) { $obj.launchBackend = $LaunchBackend }
    if ($FileDoExe) { $obj.filedoExe = $FileDoExe }
    if ($Pass) { $obj.pass = $Pass }
    [IO.File]::WriteAllText((Join-Path $portfolio "run\worker-$Slot.json"), ($obj | ConvertTo-Json -Compress), $utf8)
}

function Write-TokenFile {
    param(
        [string]$Token,
        [string]$Repo,
        [string]$Id,
        [int]$OwnerPid,
        [string]$StartedAt,
        [string]$Pass = '',
        [string]$SessionId = ''
    )
    $dir = Join-Path $portfolio "resources\$Token"
    if (-not [IO.Directory]::Exists($dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
    $obj = [ordered]@{
        token     = $Token
        repo      = $Repo
        id        = $Id
        pid       = $OwnerPid
        procStart = $StartedAt
        pass      = $Pass
        at        = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    }
    if ($SessionId) { $obj.sessionId = $SessionId }
    [IO.File]::WriteAllText((Join-Path $dir "${Repo}__${Id}.json"), ($obj | ConvertTo-Json -Compress), $utf8)
}

function Write-LeaseFile {
    param([string]$Key, [string]$Session, [int]$QuietMinutes = 1, [string]$Project = 'other-project', [int]$OwnerPid = 1)
    $transcript = Join-Path $transcripts "$Session.jsonl"
    [IO.File]::WriteAllText($transcript, "{}`n", $utf8)
    (Get-Item -LiteralPath $transcript).LastWriteTime = (Get-Date).AddMinutes(-$QuietMinutes)
    $then = [DateTimeOffset]::UtcNow.AddMinutes(-$QuietMinutes).ToUnixTimeMilliseconds()
    $rec = [ordered]@{
        schema = 1; id = $Key; sessionId = $Session; project = $Project; host = 'TESTHOST'
        pid = $OwnerPid; reason = 'seeded lease'; claimedAt = $then; lastSeenAt = $then; transcriptPath = $transcript
    }
    [IO.File]::WriteAllText((Join-Path $portfolio "devices\$(($Key -replace ':', '_')).json"), ($rec | ConvertTo-Json -Compress), $utf8)
}

$script:case = 0
function Check([bool]$Cond, [string]$What) { if (-not $Cond) { throw "case $($script:case): $What" } }
function Case([string]$Name) { $script:case++; Write-Host "Case $($script:case): $Name..." -NoNewline }

$helperProc = $null
try {
    # One lightweight sibling live process so worker-*.json entries are not skipped as self ($PID).
    $helperProc = [Diagnostics.Process]::Start([Diagnostics.ProcessStartInfo]::new('cmd.exe', '/c "ping -n 30 127.0.0.1 >nul"'))
    $helperProc.StartInfo.UseShellExecute = $false
    $otherPid = $helperProc.Id
    $otherStart = $helperProc.StartTime.ToUniversalTime().ToString('o')
    $selfStart = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')

    [IO.File]::WriteAllText((Join-Path $portfolio 'stage.json'), '[{"leaseKey":"node:STAGING"}]', $utf8)
    $codexRec = [pscustomobject]@{
        name        = 'codex'
        command     = 'codex'
        model       = 'gpt-6.2-sol'
        effort      = 'high'
        maxParallel = 2
        promptForm  = 'file'
        sessionHost = [pscustomobject]@{ enabled = $true; profile = 'codex-pq'; filedoPath = $stub }
    }
    $claudeRec = [pscustomobject]@{
        name        = 'claude'
        command     = 'claude'
        maxParallel = 2
        promptForm  = 'slash'
    }
    $demoRepoRec = [pscustomobject]@{ key = 'demo'; path = $demoRepo; enabled = $true; concurrent = $true; maxWorkers = 5 }
    $regObj = [pscustomobject]@{
        schemaVersion = '1.0'
        maxWorkers    = 4
        resources     = [pscustomobject]@{ build = 2; emulator = 1 }
        agentOrder    = @('codex', 'claude')
        agents        = @($codexRec, $claudeRec)
        repos         = @($demoRepoRec)
    }
    [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'), ($regObj | ConvertTo-Json -Depth 10), $utf8)

    # -----------------------------------------------------------------------------------------
    # Case 1: Mixed host+direct maxParallel cap without double-counting
    # -----------------------------------------------------------------------------------------
    Case 'mixed host+direct maxParallel deduplicates sessionId and startup window without double-counting'
    Clear-PortfolioRunState
    # 1 host-backed worker (sess-1) + 1 direct worker (no sessionId) + 1 ended session (ignored).
    Write-WorkerFile -Slot 1 -OwnerPid $otherPid -StartedAt $otherStart -Ticket 'DEMO-0001' -Agent 'codex' -SessionId 'sess-1' -LaunchBackend 'filedoHost' -FileDoExe $stub
    Write-WorkerFile -Slot 2 -OwnerPid $otherPid -StartedAt $otherStart -Ticket 'DEMO-0002' -Agent 'codex' -LaunchBackend 'direct'
    Set-StubState -Sessions @(
        [ordered]@{ id = 'sess-1'; profile = 'codex-pq'; state = 'working'; title = 'DEMO-0001 First' }
        [ordered]@{ id = 'sess-ended'; profile = 'codex-pq'; state = 'ended'; title = 'DEMO-9999 Done' }
    )
    $cnt = Get-PqAgentLiveCount -Name 'codex' -AgentRecord $codexRec -Registry $regObj
    Check ($cnt -eq 2) "expected deduplicated count 2 (not 3), got $cnt"
    $snap = Get-PqLiveProviderSnapshot -Registry $regObj
    Check ($snap.agents['codex'].live -eq 2) "snapshot expected 2, got $($snap.agents['codex'].live)"
    $pickFull = Select-PqAgent -Registry $regObj -RepoPath $demoRepo -Level 'medium' -Score 50
    Check ($pickFull.agent -ceq 'claude') "expected spillover to claude when codex at 2/2, got $($pickFull.agent)"

    # Startup-window dedup: worker-3 has no sessionId yet, host sess-3 matches ticket prefix DEMO-0003.
    Clear-PortfolioRunState
    Write-WorkerFile -Slot 3 -OwnerPid $otherPid -StartedAt $otherStart -Ticket 'DEMO-0003' -Agent 'codex'
    Set-StubState -Sessions @(
        [ordered]@{ id = 'sess-3'; profile = 'codex-pq'; state = 'working'; title = 'DEMO-0003 Starting' }
        [ordered]@{ id = 'sess-ext'; profile = 'codex-pq'; state = 'working'; title = 'EXT-0009 External' }
    )
    $cntStartup = Get-PqAgentLiveCount -Name 'codex' -AgentRecord $codexRec -Registry $regObj
    Check ($cntStartup -eq 2) "expected startup-dedup 1 + external 1 = 2, got $cntStartup"

    # Test-PqShouldYieldSlot and Request-PqWorkerAssignment enforce the unified count.
    $hsStartup = @(Get-PqLiveHostSessions -FileDoPath $stub)
    $yieldRes = Test-PqShouldYieldSlot -Agent 'codex' -SelfSlot 4 -AgentMax 2 -AgentRecord $codexRec -Registry $regObj -HostSessions $hsStartup
    Check (-not $yieldRes.yield -and $yieldRes.reason -ceq 'noFreeSlot') "expected noFreeSlot at 2/2, got $($yieldRes.reason)"
    Write-WorkerFile -Slot 4 -OwnerPid $PID -StartedAt $selfStart -Repo '' -Ticket '' -Agent ''
    $assigned = Request-PqWorkerAssignment -Slot 4 -Repo $demoRepoRec -Ticket 'DEMO-0004' -Title 'Fourth' -Agent 'codex' -AgentMax 2 -AgentRecord $codexRec -HostSessions $hsStartup
    Check (-not $assigned -and $script:PqAssignmentWhy -ceq 'maxWorkers') "expected Request-PqWorkerAssignment refusal at 2/2, got $assigned / $($script:PqAssignmentWhy)"
    Write-Host ' PASS' -ForegroundColor Green

    # -----------------------------------------------------------------------------------------
    # Case 2: FileDO session resources device/lease reads + fallback on "unknown" / too-old
    # -----------------------------------------------------------------------------------------
    Case 'FileDO device/lease reads work when ok and fall back to device-lease.ps1 on unknown or too-old'
    Clear-PortfolioRunState
    # No local devices/*.json files; occupancy comes exclusively from FileDO snapshot.
    $okRes = [ordered]@{
        hostRunning = $true; hostStatus = 'running'; hostPid = 4242
        memory = [ordered]@{ status = 'ok'; availableMB = 16384; totalMB = 32768; minFreeMemoryMB = 0 }
        cpu = [ordered]@{ status = 'ok'; percent = 12.0; sampleMs = 100 }
        slotsStatus = 'ok'; slots = @()
        devicesStatus = 'ok'; leasesStatus = 'ok'; adbStatus = 'ok'
        devices = @(
            [ordered]@{ name = 'Pixel_9'; kind = 'android'; avd = 'Pixel_9'; leaseKey = 'avd:Pixel_9'; use = 'in-use'; lease = [ordered]@{ id = 'avd:Pixel_9'; sessionId = 's-emu'; project = 'mob'; reason = 'e2e'; lastActivityAgeSeconds = 30; ownerProcessAlive = 'yes' } }
            [ordered]@{ name = 'STAGING'; kind = 'windows'; leaseKey = 'node:STAGING'; use = 'in-use'; lease = [ordered]@{ id = 'node:STAGING'; sessionId = 's-stg'; project = 'win'; reason = 'ui'; lastActivityAgeSeconds = 20; ownerProcessAlive = 'yes' } }
            [ordered]@{ name = 'FREEPHONE'; kind = 'android'; serial = 'FREE1'; use = 'free' }
        )
    }
    Set-StubState -Resources $okRes
    $fetchedOk = Get-SzaFileDoSessionResources -FileDoPath $stub
    $leasesFd = Get-PqDeviceLeases -ResourcesSnapshot $fetchedOk -FileDoPath $stub
    Check ($leasesFd.ok -and $leasesFd.source -ceq 'filedo' -and @($leasesFd.leases).Count -eq 2) "expected 2 filedo leases, got $($leasesFd | ConvertTo-Json -Compress)"
    $resSnapFd = Get-PqLiveResourceSnapshot -Registry $regObj -ResourcesSnapshot $fetchedOk -FileDoPath $stub
    Check ($resSnapFd.leasesSource -ceq 'filedo' -and $resSnapFd.tokens['emulator'].held -eq 1 -and $resSnapFd.tokens['stage'].held -eq 1) "snapshot mismatch: $($resSnapFd | ConvertTo-Json -Compress)"
    $reqEmuBlocked = Request-PqResources -Registry $regObj -RepoKey 'demo' -TicketId 'T-EMU' -Verify 'emulator' -PassId 'p1' -ResourcesSnapshot $fetchedOk -FileDoPath $stub
    Check (-not $reqEmuBlocked.ok -and $reqEmuBlocked.resource -ceq 'emulator' -and $reqEmuBlocked.heldCount -eq 1 -and $reqEmuBlocked.cap -eq 1) 'Request-PqResources should block emulator from FileDO lease'
    $reqStgBlocked = Request-PqResources -Registry $regObj -RepoKey 'demo' -TicketId 'T-STG' -Verify 'stage' -PassId 'p2' -ResourcesSnapshot $fetchedOk -FileDoPath $stub
    Check (-not $reqStgBlocked.ok -and $reqStgBlocked.resource -ceq 'stage' -and $reqStgBlocked.heldCount -eq 1 -and $reqStgBlocked.cap -eq 1) 'Request-PqResources should block stage from FileDO lease'

    # Fallback: seed local lease and test unknown / too-old modes.
    Write-LeaseFile -Key 'avd:LocalEmu' -Session 'sess-local-1' -QuietMinutes 2 -Project 'local-proj'
    $fbDevUnk = [ordered]@{ hostRunning = $true; hostStatus = 'running'; memory = [ordered]@{ status = 'ok'; availableMB = 16384; totalMB = 32768 }; cpu = [ordered]@{ status = 'ok'; percent = 5 }; slotsStatus = 'ok'; slots = @(); devicesStatus = 'unknown'; leasesStatus = 'ok'; devices = @() }
    $fbLeasesUnk = [ordered]@{ ok = $true; devicesStatus = 'ok'; leasesStatus = 'unknown'; devices = @() }
    $fbUseUnk = [ordered]@{ ok = $true; devicesStatus = 'ok'; leasesStatus = 'ok'; devices = @([ordered]@{ name = 'X'; use = 'unknown' }) }
    # Verify unit fail-closed rejection on leasesStatus=unknown and device use=unknown without spawning extra children.
    $cLeasesUnk = ConvertFrom-PqFileDoResourceLeases -Snapshot ([pscustomobject]$fbLeasesUnk) -EmulatorOnly
    Check (-not $cLeasesUnk.ok -and $cLeasesUnk.why -ceq 'filedo-unknown') 'leasesStatus=unknown must trigger fallback'
    $cUseUnk = ConvertFrom-PqFileDoResourceLeases -Snapshot ([pscustomobject]$fbUseUnk) -EmulatorOnly
    Check (-not $cUseUnk.ok -and $cUseUnk.why -ceq 'device-use-unknown') 'device use=unknown must trigger fallback'
    # Verify end-to-end fallback to device-lease.ps1 Status -Json for devicesStatus=unknown and too-old.
    $origInvokeChild = (Get-Command Invoke-PqRepoChild).ScriptBlock
    $fallbackCalls = 0
    function Invoke-PqRepoChild {
        param([string]$RepoPath, [string]$Script, [string[]]$Arguments = @(), [int]$TimeoutSeconds = 60, [hashtable]$ExtraEnv = @{})
        $script:fallbackCalls++
        $dl = Invoke-DeviceLease -Verb Status
        $jsonOut = ConvertTo-Json -InputObject @($dl.Data) -Compress -Depth 6
        return @{ code = $dl.Exit; timedOut = $false; stdout = $jsonOut; stderr = '' }
    }
    try {
        foreach ($fb in @(
            @{ label = 'devicesStatus=unknown'; mode = 'default'; res = $fbDevUnk }
            @{ label = 'too-old'; mode = 'too-old'; res = $okRes }
        )) {
            Set-StubState -Resources $fb.res -Mode $fb.mode
            $lr = Get-PqDeviceLeases -EmulatorOnly -FileDoPath $stub
            Check ($lr.ok -and $lr.source -ceq 'device-lease' -and @($lr.leases).Count -eq 1 -and @($lr.leases)[0].id -ceq 'avd:LocalEmu') "$($fb.label) should fall back to device-lease.ps1: $($lr | ConvertTo-Json -Compress)"
        }
        Check ($fallbackCalls -eq 2) "expected 2 fallback calls, got $fallbackCalls"
    }
    finally {
        Set-Item -Path Function:\Invoke-PqRepoChild -Value $origInvokeChild
    }
    Write-Host ' PASS' -ForegroundColor Green

    # -----------------------------------------------------------------------------------------
    # Case 3: Single-source build & emulator caps without double-counting
    # -----------------------------------------------------------------------------------------
    Case 'build and emulator caps stay governed solely by pq registry without double-counting'
    Clear-PortfolioRunState
    # Live build token T1 (sessionId=sess-b1) + FileDO holders sess-b1 and sess-b2 (with huge FileDO limit=99).
    Write-TokenFile -Token 'build' -Repo 'demo' -Id 'T1' -OwnerPid $otherPid -StartedAt $otherStart -Pass 'p1' -SessionId 'sess-b1'
    $buildRes = [ordered]@{
        hostRunning = $true; hostStatus = 'running'; hostPid = 4242
        memory = [ordered]@{ status = 'ok'; availableMB = 16384; totalMB = 32768; minFreeMemoryMB = 0 }
        cpu = [ordered]@{ status = 'ok'; percent = 10.0; sampleMs = 100 }
        slotsStatus = 'ok'
        slots = @(
            [ordered]@{ name = 'build'; limit = 99; used = 2; free = 97; holders = @([ordered]@{ sessionId = 'sess-b1' }, [ordered]@{ sessionId = 'sess-b2' }) }
        )
        devicesStatus = 'ok'; leasesStatus = 'ok'; adbStatus = 'ok'; devices = @()
    }
    # Case 2 left stub in too-old; switch back to default cleanly.
    Set-StubState -Resources $buildRes -Mode 'default'
    $fetchedBuild = Get-SzaFileDoSessionResources -FileDoPath $stub
    $bSnap = Get-PqLiveResourceSnapshot -Registry $regObj -ResourcesSnapshot $fetchedBuild -FileDoPath $stub
    Check ($bSnap.tokens['build'].held -eq 2 -and $bSnap.tokens['build'].cap -eq 2) "expected build held=2/cap=2 (not 3 or 99), got $($bSnap.tokens['build'] | ConvertTo-Json -Compress)"
    $bReqRefused = Request-PqResources -Registry $regObj -RepoKey 'demo' -TicketId 'T3' -Verify 'build' -PassId 'p3' -ResourcesSnapshot $fetchedBuild -FileDoPath $stub
    Check (-not $bReqRefused.ok -and $bReqRefused.resource -ceq 'build' -and $bReqRefused.heldCount -eq 2 -and $bReqRefused.cap -eq 2) 'Request-PqResources must enforce registry build cap=2'

    # with-build-permit.ps1 (AST-loaded, same pattern as pq-records.tests.ps1): busy for T3, passthrough for T1.
    $wbpTokens = $null; $wbpErrors = $null
    $wbpAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $harness 'portfolio\with-build-permit.ps1'), [ref]$wbpTokens, [ref]$wbpErrors)
    Check (@($wbpErrors).Count -eq 0) "with-build-permit.ps1 parse errors: $($wbpErrors -join '; ')"
    foreach ($fnName in @('Get-PqBuildPermitCap', 'Request-PqBuildPermitOnce')) {
        $fnAst = $wbpAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $fnName }, $true)
        Check ($null -ne $fnAst) "missing function $fnName in with-build-permit.ps1"
        . ([scriptblock]::Create($fnAst.Extent.Text))
    }
    $wbpCap = Get-PqBuildPermitCap
    Check ($wbpCap -eq 2) "with-build-permit cap must come from pq registry (2), got $wbpCap"
    $wbpBusy = Request-PqBuildPermitOnce -OwnerPid $otherPid -OwnerStartedAt $otherStart -RepoKey 'demo' -TicketId 'T3' -PassId 'p3' -Cap $wbpCap
    Check ($wbpBusy.state -ceq 'busy' -and $wbpBusy.held -eq 2 -and $wbpBusy.cap -eq 2) "with-build-permit T3 expected busy 2/2, got $($wbpBusy | ConvertTo-Json -Compress)"
    $wbpPass = Request-PqBuildPermitOnce -OwnerPid $otherPid -OwnerStartedAt $otherStart -RepoKey 'demo' -TicketId 'T1' -PassId 'p1' -Cap $wbpCap
    Check ($wbpBusy.holders -match 'demo:T1' -and $wbpBusy.holders -match 'sess-b2') "missing build holders: $($wbpBusy.holders)"
    Check ($wbpPass.state -ceq 'passthrough' -and $wbpPass.held -eq 2 -and $wbpPass.cap -eq 2) "with-build-permit T1 expected passthrough 2/2, got $($wbpPass | ConvertTo-Json -Compress)"

    # Another thread owns the real portfolio mutex. A zero budget still gets one immediate try.
    $ready = [Threading.ManualResetEventSlim]::new()
    $release = [Threading.ManualResetEventSlim]::new()
    $worker = [PowerShell]::Create()
    try {
        $null = $worker.AddScript({
            param($lib, $ready, $release)
            . (Join-Path $lib 'paths.ps1')
            . (Join-Path $lib 'loop.ps1')
            Invoke-PqStateLock { $ready.Set(); $null = $release.Wait(4000) }
        }).AddArgument($pqLib).AddArgument($ready).AddArgument($release)
        $job = $worker.BeginInvoke()
        Check ($ready.Wait(1500)) 'state holder failed to start'
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $reason = ''
        try {
            Invoke-PqStateLock -PermitDeadline ([DateTimeOffset]::UtcNow.AddMilliseconds(180)) -Body { throw 'ran under contention' }
        }
        catch [TimeoutException] { $reason = $_.Exception.Message }
        Check ($clock.ElapsedMilliseconds -ge 150 -and $clock.ElapsedMilliseconds -lt 1000) "state wait outside budget: $clock"
        Check ($reason -match 'PortfolioStateBusy') "wrong timeout: $reason"
        if ($IsWindows) { Check ($reason -match "holder: PID $PID\)") "missing state owner: $reason" }
        $release.Set()
        $null = $worker.EndInvoke($job)
        $retry = Request-PqBuildPermitOnce -OwnerPid $otherPid -OwnerStartedAt $otherStart -RepoKey 'demo' -TicketId 'T1' -PassId 'p1' -Cap $wbpCap -PermitDeadline ([DateTimeOffset]::UtcNow)
        Check ($retry.state -ceq 'passthrough') 'free state lock must allow an immediate attempt'
    }
    finally {
        $release.Set()
        $worker.Dispose()
        $release.Dispose()
        $ready.Dispose()
    }

    # _device-lease.ps1: robot emulator claim enforces registry cap=1 using FileDO + local dedup, and falls back on unknown.
    Clear-PortfolioRunState
    $env:SZA_TICKET_SOURCE = 'robot'
    $env:SZA_AGENT_ID = 'sess-robot-claim'
    Write-LeaseFile -Key 'avd:SharedEmu' -Session 'sess-other-emu' -QuietMinutes 1 -Project 'mob'
    $emuRes = [ordered]@{
        hostRunning = $true; hostStatus = 'running'; hostPid = 4242
        memory = [ordered]@{ status = 'ok'; availableMB = 16384; totalMB = 32768; minFreeMemoryMB = 0 }
        cpu = [ordered]@{ status = 'ok'; percent = 10.0; sampleMs = 100 }
        slotsStatus = 'ok'; slots = @()
        devicesStatus = 'ok'; leasesStatus = 'ok'; adbStatus = 'ok'
        devices = @(
            [ordered]@{ name = 'SharedEmu'; kind = 'android'; avd = 'SharedEmu'; leaseKey = 'avd:SharedEmu'; use = 'in-use'; lease = [ordered]@{ id = 'avd:SharedEmu'; sessionId = 'sess-other-emu'; project = 'mob'; reason = 'active'; lastActivityAgeSeconds = 15; ownerProcessAlive = 'yes' } }
        )
    }
    Set-StubState -Resources $emuRes
    $dlBlock = Invoke-DeviceLease -Verb Claim -Id @('avd:NewEmu') -Reason 'test-claim'
    Check ($dlBlock.Exit -eq 3 -and $dlBlock.Outcome -ceq 'emulator-slot' -and $dlBlock.Data.heldCount -eq 1 -and $dlBlock.Data.cap -eq 1) "expected deduped emulator-slot 1/1, got $($dlBlock | ConvertTo-Json -Compress -Depth 5)"

    # Unknown fallback in _device-lease.ps1 still enforces local lease.
    Set-StubState -Resources ([ordered]@{ hostRunning = $true; hostStatus = 'running'; memory = [ordered]@{ status = 'unknown' }; cpu = [ordered]@{ status = 'unknown' }; slotsStatus = 'unknown'; slots = @(); devicesStatus = 'unknown'; leasesStatus = 'unknown'; devices = @() })
    $dlFallback = Invoke-DeviceLease -Verb Claim -Id @('avd:NewEmu2') -Reason 'test-fallback'
    Check ($dlFallback.Exit -eq 3 -and $dlFallback.Outcome -ceq 'emulator-slot' -and $dlFallback.Data.heldCount -eq 1) "fallback emulator-slot failed: $($dlFallback | ConvertTo-Json -Compress -Depth 5)"
    Write-Host ' PASS' -ForegroundColor Green

    # -----------------------------------------------------------------------------------------
    # Case 4: Immediate slot reclamation after killed/stopped pass
    # -----------------------------------------------------------------------------------------
    Case 'killing or stopping a host-backed or direct pass immediately reclaims all slots and leases'
    Clear-PortfolioRunState
    Set-StubState -Sessions @(
        [ordered]@{ id = 'sess-kill'; profile = 'codex-pq'; state = 'working'; title = 'DEMO-0010 Kill me' }
        [ordered]@{ id = 'sess-orphan'; profile = 'codex-pq'; state = 'working'; title = 'DEMO-0011 Orphan' }
    )
    Write-WorkerFile -Slot 1 -OwnerPid $PID -StartedAt $selfStart -Ticket 'DEMO-0010' -Agent 'codex' -SessionId 'sess-kill' -LaunchBackend 'filedoHost' -FileDoExe $stub -Pass 'R1.1'
    Write-TokenFile -Token 'build' -Repo 'demo' -Id 'DEMO-0010' -OwnerPid $PID -StartedAt $selfStart -Pass 'R1.1' -SessionId 'sess-kill'
    Write-TokenFile -Token 'emulator' -Repo 'demo' -Id 'DEMO-0010' -OwnerPid $PID -StartedAt $selfStart -Pass 'R1.1' -SessionId 'sess-kill'
    Write-TokenFile -Token 'stage' -Repo 'demo' -Id 'DEMO-0010' -OwnerPid $PID -StartedAt $selfStart -Pass 'R1.1' -SessionId 'sess-kill'
    Write-LeaseFile -Key 'avd:KillEmu' -Session 'sess-kill' -QuietMinutes 1 -Project 'demo'

    $fastInvoker = {
        param($RepoPath, $ScriptPath, $ArgList)
        if ($ScriptPath -like '*device-lease.ps1') {
            $ownerSid = ''
            for ($i = 0; $i -lt $ArgList.Count - 1; $i++) {
                if ($ArgList[$i] -ceq '-OwnerSessionId') { $ownerSid = [string]$ArgList[$i + 1] }
            }
            $r = Invoke-DeviceLease -Verb Release -All -OwnerSessionId $ownerSid
            return @{ code = $r.Exit; timedOut = $false; stdout = $r.Text }
        }
        return @{ code = 0; timedOut = $false; stdout = '' }
    }
    $clean = Invoke-PqStopCleanup -RepoPath $demoRepo -HarnessRoot $harness -Since (Get-Date).AddMinutes(-5) -Invoker $fastInvoker -SessionId 'sess-kill' -FileDoExe $stub -Slot 1 -RepoKey 'demo' -TicketId 'DEMO-0010' -PassId 'R1.1' -OwnerSessionIds @('sess-kill')
    Check ($clean.sessionStopped -and $clean.workerCleared -and @($clean.releasedResources).Count -eq 3 -and @($clean.releasedLeases) -contains 'sess-kill') "host cleanup incomplete: $($clean | ConvertTo-Json -Compress)"
    $stAfterKill = Get-StubState
    Check (@($stAfterKill.stoppedIds) -contains 'sess-kill') 'fake FileDO did not receive session stop for sess-kill'
    Check (@($stAfterKill.sessions | Where-Object { $_.id -ceq 'sess-kill' }).Count -eq 0) 'sess-kill remained active'
    Check ((Get-PqAgentLiveCount -Name 'codex' -AgentRecord $codexRec -Registry $regObj -HostSessions @($stAfterKill.sessions) -IncludeSelf) -eq 1) 'expected only sess-orphan left (1)'
    Check (-not [IO.File]::Exists((Join-Path $portfolio 'devices\avd_KillEmu.json'))) 'sess-kill device lease was not released'
    foreach ($tk in @('build', 'emulator', 'stage')) {
        Check (-not [IO.File]::Exists((Join-Path $portfolio "resources\$tk\demo__DEMO-0010.json"))) "$tk token was not removed"
    }

    # Direct pass kill (no sessionId).
    Write-WorkerFile -Slot 2 -OwnerPid $PID -StartedAt $selfStart -Ticket 'DEMO-0012' -Agent 'claude' -LaunchBackend 'direct' -Pass 'R1.2'
    Write-TokenFile -Token 'build' -Repo 'demo' -Id 'DEMO-0012' -OwnerPid $PID -StartedAt $selfStart -Pass 'R1.2'
    $cleanDirect = Invoke-PqStopCleanup -RepoPath $demoRepo -HarnessRoot $harness -Since (Get-Date).AddMinutes(-5) -Invoker $fastInvoker -Slot 2 -RepoKey 'demo' -TicketId 'DEMO-0012' -PassId 'R1.2'
    Check ($cleanDirect.workerCleared -and @($cleanDirect.releasedResources) -ccontains 'build') "direct cleanup incomplete: $($cleanDirect | ConvertTo-Json -Compress)"
    $w2 = Read-PqState (Join-Path $portfolio 'run\worker-2.json')
    Check ([string]::IsNullOrEmpty([string](Get-PqValue $w2 'ticket' ''))) 'worker-2 ticket not cleared'

    # Reclaim-PqDeadWorker stops orphaned filedoHost session and releases dead-owner tokens.
    Write-TokenFile -Token 'build' -Repo 'demo' -Id 'DEMO-0011' -OwnerPid 99999999 -StartedAt '2020-01-01T00:00:00.0000000Z' -Pass 'R-dead.1'
    $deadWs = [pscustomobject]@{
        pid = 99999999; repository = 'demo'; ticket = 'DEMO-0011'; agent = 'codex'
        since = [DateTimeOffset]::UtcNow.AddMinutes(-10).ToString('o')
        run = 'R-dead'; pass = 'R-dead.1'; statusBefore = 'In Progress'; model = 'gpt-6.2-sol'
        launchBackend = 'filedoHost'; sessionId = 'sess-orphan'; filedoExe = $stub
    }
    Reclaim-PqDeadWorker -WorkerState $deadWs -Slot 3 -Root $portfolio 6>$null
    $stAfterReclaim = Get-StubState
    Check (@($stAfterReclaim.stoppedIds) -contains 'sess-orphan') 'Reclaim-PqDeadWorker did not stop sess-orphan'
    Check (-not [IO.File]::Exists((Join-Path $portfolio 'resources\build\demo__DEMO-0011.json'))) 'Reclaim-PqDeadWorker did not remove dead-owner build token'
    Check ((Get-PqAgentLiveCount -Name 'codex' -AgentRecord $codexRec -Registry $regObj -HostSessions @($stAfterReclaim.sessions) -IncludeSelf) -eq 0) 'expected codex live count 0 after all cleanups'
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host ''
    Write-Host "All $($script:case) test cases passed successfully." -ForegroundColor Green
}
finally {
    if ($null -ne $helperProc) {
        try { if (-not $helperProc.HasExited) { $helperProc.Kill($true); $null = $helperProc.WaitForExit(2000) } } catch { }
        try { $helperProc.Dispose() } catch { }
    }
    foreach ($k in $savedEnv.Keys) {
        [Environment]::SetEnvironmentVariable($k, $savedEnv[$k])
    }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
    elseif ($KeepScratch) {
        Write-Host "scratch kept: $scratch"
    }
}
exit 0
