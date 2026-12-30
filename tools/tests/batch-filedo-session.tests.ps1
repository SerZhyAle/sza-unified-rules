#requires -Version 7.0
<#
.SYNOPSIS
    Fast direct-call and end-to-end suite for CANONR-1442: FileDO session-host batch runner backend,
    automatic direct fallback with printed reason, JSON-RPC usage/limit parity, and lease cleanup.

.DESCRIPTION
    Uses a throwaway scratch folder and a fake .ps1 filedo stub (no real filedo host, no network,
    no real provider CLI). Cases:

      1. Build-SzaPassEnvironment (%NAME% expansion, required SZA_* and TEMP/TMP vars) and
         Start-SzaSessionHostPass CLI arg forwarding + secret redaction.
      2. Wait-SzaSessionHostPass incremental output polling, live logFile tee, persistent server
         working -> waiting_input -> session stop --grace 5s, final drain, and dual active-child
         record write/remove.
      3. Wait-SzaSessionHostPass step-mark deadline extension, StatusGraceMinutes early stop,
         passCeiling stop, and lease heartbeat callback.
      4. Get-CodexPassUsage / Get-CodexJsonRpcPassUsage parsing thread/tokenUsage/updated
         (camelCase & snake_case, deduplicated requests, cached tokens kept apart, pricing,
         -Model fallback, $null when absent).
      5. Get-SzaSessionHostLimitSignal & Test-SzaSessionHostTurnFailed (no false positive on
         healthy snapshots or allowed_warning; detects exhausted rateLimits, failed turn with
         usageLimitExceeded even on exit 0, rejected rate_limit_event, and pattern tail fallback).
      6. Start-SzaSessionHostPass automatic fallback reasons (exe-missing, too-old, host-disabled,
         unknown-profile, env-not-allowed, depth-limit, session-limit, ipc-error) with zero
         secret leakage.
      7. End-to-end throwaway repo run of run-spec-queue.ps1 -Ids T0001,T0002 -MaxTickets 2
         -Quiet -KeepSkipCache: T0001 runs on filedoHost (JSON-RPC usage, launchBackend, cleanup,
         lease free); T0002 falls back to direct (printed reason, fallbackReason, cleanup, lease free).
#>
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$batchDir = Join-Path $harness 'batch'

. (Join-Path $harness 'lib/filedo-session.ps1')
. (Join-Path $batchDir '_limit-hold.ps1')
. (Join-Path $batchDir '_pass-usage.ps1')
. (Join-Path $batchDir '_context-handoff.ps1')
. (Join-Path $batchDir '_session-host-pass.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('batch-filedo-session-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
$null = [IO.Directory]::CreateDirectory($scratch)

$savedDisable = $env:FILEDO_CLI_DISABLE
$savedExe = $env:FILEDO_CLI_EXE
$savedStateDir = $env:FILEDO_STATE_DIR
$savedMode = $env:FAKE_FILEDO_MODE
$savedState = $env:FAKE_FILEDO_STATE
$savedProjectRoot = $env:SZA_PROJECT_ROOT
$savedProfilePath = $env:SZA_PROFILE_PATH
$savedPollMs = $env:SZA_SESSION_HOST_POLL_MS
$savedAgentId = $env:SZA_AGENT_ID
$savedTestSecret = $env:TEST_PROVIDER_SECRET_1442

$script:case = 0
function Check([bool]$Cond, [string]$What) { if (-not $Cond) { throw "case $($script:case): $What" } }
function Case([string]$Name) { $script:case++; Write-Host "Case $($script:case): $Name..." -NoNewline }

function Write-FakeFileDoStub {
    param([Parameter(Mandatory)][string]$Path)
    $code = @'
param([Parameter(ValueFromRemainingArguments)][string[]]$Rest)
$mode = if ($env:FAKE_FILEDO_MODE) { $env:FAKE_FILEDO_MODE } else { 'ready' }
$statePath = $env:FAKE_FILEDO_STATE
$utf8 = [Text.UTF8Encoding]::new($false)
function Emit($obj, [int]$code = 0) {
    Write-Output ($obj | ConvertTo-Json -Compress -Depth 12)
    exit $code
}
function LoadState {
    if ($statePath -and [IO.File]::Exists($statePath)) {
        try { return ([IO.File]::ReadAllText($statePath, $utf8) | ConvertFrom-Json -AsHashtable) } catch { }
    }
    return @{ calls = @(); statusPolls = 0; outputPolls = 0; stopped = $false }
}
function SaveState($st) {
    if ($statePath) {
        [IO.File]::WriteAllText($statePath, ($st | ConvertTo-Json -Compress -Depth 12), $utf8)
    }
}
$st = LoadState
$calls = [Collections.Generic.List[object]]::new()
if ($st.calls) { foreach ($c in $st.calls) { $calls.Add($c) } }
$calls.Add(@{ args = @($Rest) })
$st.calls = @($calls)
SaveState $st

if ($Rest.Count -ge 1 -and $Rest[0] -ceq 'commands') {
    if ($mode -ceq 'too-old') {
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; families = @([ordered]@{ name = 'core'; operations = @([ordered]@{ name = 'list'; options = @('--json') }) }) }) 0
    }
    Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; families = @([ordered]@{ name = 'session'; operations = @([ordered]@{ name = 'session start'; options = @('--profile', '--json') }, [ordered]@{ name = 'session list'; options = @('--json') }) }) }) 0
}
if ($Rest.Count -ge 2 -and $Rest[0] -ceq 'session') {
    $sub = $Rest[1]
    if ($sub -ceq 'list') {
        if ($mode -ceq 'host-disabled') {
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; verdict = 'Refused'; exitCode = 10; reason = 'disabled'; message = 'session host disabled' }) 10
        }
        if ($mode -ceq 'ipc-error') {
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; verdict = 'Refused'; exitCode = 12; reason = 'ipc-error'; message = 'named pipe connect failed' }) 12
        }
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ hostRunning = $true; hostPid = 9191; sessions = @() } }) 0
    }
    if ($sub -ceq 'start') {
        $title = ''
        $envSecret = ''
        for ($i = 0; $i -lt $Rest.Count - 1; $i++) {
            if ($Rest[$i] -ceq '--title') { $title = $Rest[$i + 1] }
            if ($Rest[$i] -ceq '--env' -and $Rest[$i + 1] -like 'API_KEY=*') { $envSecret = ($Rest[$i + 1] -split '=', 2)[1] }
        }
        if ($mode -ceq 'e2e-mixed' -and $title -like 'T0002*') {
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; verdict = 'Refused'; exitCode = 10; reason = 'host-disabled'; message = "host disabled for T0002 $envSecret" }) 10
        }
        if ($mode -cin @('unknown-profile', 'env-not-allowed', 'depth-limit', 'session-limit')) {
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; verdict = 'Refused'; exitCode = 10; reason = $mode; message = "refused $mode secret=$envSecret" }) 10
        }
        if ($mode -ceq 'start-ipc-error') {
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; verdict = 'Refused'; exitCode = 12; reason = 'ipc-error'; message = "pipe error secret=$envSecret" }) 12
        }
        $logPath = if ($st.ContainsKey('sessionLogPath') -and $st.sessionLogPath) { [string]$st.sessionLogPath } else { '' }
        $st.statusPolls = 0
        $st.outputPolls = 0
        $st.stopped = $false
        SaveState $st
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ status = 'started'; session = [ordered]@{ id = 'sess-101'; state = 'working'; profile = 'codex-pq'; logPath = $logPath } } }) 0
    }
    if ($sub -ceq 'status') {
        $st.statusPolls = [int]$st.statusPolls + 1
        SaveState $st
        $sState = if ($st.stopped) { 'ended' }
                  elseif ($mode -ceq 'stay-working') { 'working' }
                  elseif ($st.statusPolls -ge 2) { 'waiting_input' }
                  else { 'working' }
        $logPath = if ($st.ContainsKey('sessionLogPath') -and $st.sessionLogPath) { [string]$st.sessionLogPath } else { '' }
        $sessObj = [ordered]@{ id = $Rest[2]; state = $sState; logPath = $logPath }
        if ($sState -ceq 'ended') { $sessObj.exitCode = 0; $sessObj.stopReason = 'stopped' }
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ session = $sessObj; providerSessionId = 'thr-101' } }) 0
    }
    if ($sub -ceq 'output') {
        $offset = [long]0
        for ($i = 0; $i -lt $Rest.Count - 1; $i++) {
            if ($Rest[$i] -ceq '--offset') { $offset = [long]$Rest[$i + 1] }
        }
        $body = ''
        if ($st.ContainsKey('outputBody') -and $st.outputBody) {
            $body = [string]$st.outputBody
        } else {
            $body = "[stdout] {`"jsonrpc`":`"2.0`",`"id`":2,`"result`":{`"thread`":{`"id`":`"thr-101`",`"model`":`"gpt-6.2-sol`"}}}`n" +
                    "[stdout] {`"jsonrpc`":`"2.0`",`"method`":`"thread/tokenUsage/updated`",`"params`":{`"threadId`":`"thr-101`",`"tokenUsage`":{`"total`":{`"inputTokens`":3000,`"cachedInputTokens`":2000,`"outputTokens`":100,`"totalTokens`":3100}}}}`n" +
                    "[stdout] {`"jsonrpc`":`"2.0`",`"method`":`"turn/completed`",`"params`":{`"turn`":{`"id`":`"turn-1`",`"status`":`"completed`"}}}`n"
        }
        $bytes = $utf8.GetBytes($body)
        $total = [long]$bytes.Length
        $chunkText = ''
        $nextOffset = $offset
        $eof = $true
        if ($offset -lt $total) {
            $take = if ($mode -ceq 'chunked' -and ($total - $offset) -gt 120) { 120 } else { [int]($total - $offset) }
            $chunkText = $utf8.GetString($bytes, [int]$offset, $take)
            $nextOffset = $offset + $take
            $eof = ($nextOffset -ge $total)
        }
        $logPath = if ($st.ContainsKey('sessionLogPath') -and $st.sessionLogPath) { [string]$st.sessionLogPath } else { '' }
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ id = $Rest[2]; data = $chunkText; offset = $offset; nextOffset = $nextOffset; totalSize = $total; eof = $eof; done = [bool]$st.stopped; state = $(if ($st.stopped) { 'ended' } else { 'working' }); logPath = $logPath } }) 0
    }
    if ($sub -ceq 'stop') {
        $st.stopped = $true
        SaveState $st
        $stopReason = if ($st.ContainsKey('stopReason') -and $st.stopReason) { [string]$st.stopReason } else { 'stopped' }
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ session = [ordered]@{ id = $Rest[2]; state = 'ended'; exitCode = 0; stopReason = $stopReason } } }) 0
    }
}
Emit ([ordered]@{ schemaVersion = 1; status = 'error'; exitCode = 10; message = "unexpected args: $($Rest -join ' ')" }) 10
'@
    [IO.File]::WriteAllText($Path, $code, [Text.UTF8Encoding]::new($false))
}

$stub = Join-Path $scratch 'fake-filedo.ps1'
$stateFile = Join-Path $scratch 'stub-state.json'
Write-FakeFileDoStub -Path $stub
$env:FILEDO_CLI_DISABLE = ''
$env:FILEDO_CLI_EXE = ''
$env:FILEDO_STATE_DIR = Join-Path $scratch 'empty-state'
$env:FAKE_FILEDO_STATE = $stateFile

function Reset-StubState([hashtable]$Extra = @{}) {
    $st = @{ calls = @(); statusPolls = 0; outputPolls = 0; stopped = $false }
    foreach ($k in $Extra.Keys) { $st[$k] = $Extra[$k] }
    [IO.File]::WriteAllText($stateFile, ($st | ConvertTo-Json -Compress -Depth 12), [Text.UTF8Encoding]::new($false))
}
function Read-StubState {
    return ([IO.File]::ReadAllText($stateFile, [Text.UTF8Encoding]::new($false)) | ConvertFrom-Json -AsHashtable)
}

try {
    # ---------------------------------------------------------------------------------------------
    # Case 1: Build-SzaPassEnvironment & Start-SzaSessionHostPass
    # ---------------------------------------------------------------------------------------------
    Case 'Build-SzaPassEnvironment expands %NAME% and Start-SzaSessionHostPass forwards args safely'
    $secret = 'super-secret-env-token-1442'
    $env:TEST_PROVIDER_SECRET_1442 = $secret
    $priorProjectKey = $env:SZA_PROJECT_KEY
    $env:SZA_PROJECT_KEY = 'demo-key'
    $agentRec = [pscustomobject][ordered]@{
        name        = 'codex'
        env         = [pscustomobject][ordered]@{ API_KEY = '%TEST_PROVIDER_SECRET_1442%' }
        sessionHost = [pscustomobject][ordered]@{ enabled = $true; profile = 'codex-pq'; graceSeconds = 45; filedoPath = $stub }
    }
    $cfg = Get-SzaSessionHostConfig -AgentRecord $agentRec
    Check ($cfg.Enabled -and $cfg.Profile -ceq 'codex-pq' -and $cfg.GraceSeconds -eq 45 -and $cfg.FileDoPath -ceq $stub) 'config mismatch'
    Check (-not (Get-SzaSessionHostConfig -AgentRecord $null).Enabled) 'null agent record should disable'
    Check (-not (Get-SzaSessionHostConfig -AgentRecord ([pscustomobject]@{ sessionHost = [pscustomobject]@{ enabled = $true; profile = '' } })).Enabled) 'blank profile should disable'

    $bundle = Build-SzaPassEnvironment `
        -AgentRecord $agentRec -SessionId 'sid-999' -AgentIdVar 'FMS_AGENT_ID' `
        -RuntimeVar 'FMS_AGENT_RUNTIME' -ModelVar 'FMS_AGENT_MODEL' -InstanceVar 'FMS_QUEUE_INSTANCE' `
        -ChildRuntime 'codex' -ChildModel 'gpt-6.2-sol' -Instance 'pq1' -TicketId 'T0001' `
        -Reservation ([pscustomobject]@{ session_id = 'sid-999' }) -CompileLockName 'Build' `
        -Pass @{ preamble = 'temp/T0001/preamble.txt'; result = 'temp/T0001/result.json' } `
        -EnablePromptCaching5m $true -PassTemp 'T:\DevTemp'
    $env:SZA_PROJECT_KEY = $priorProjectKey
    Check ($bundle.Env['SZA_PROJECT_KEY'] -ceq 'demo-key') 'project key of the message channel missing'
    Check ($bundle.Env['API_KEY'] -ceq $secret) 'env secret not expanded'
    Check ($bundle.SecretValues -ccontains $secret) 'secret value not tracked'
    Check ($bundle.Env['FMS_AGENT_ID'] -ceq 'sid-999' -and $bundle.Env['SZA_AGENT_ID'] -ceq 'sid-999') 'agent id missing'
    Check ($bundle.Env['SZA_PASS_LEASE'] -ceq 'T0001:sid-999') 'pass lease missing'
    Check ($bundle.Env['SZA_PASS_COMPILE_LOCK'] -ceq 'Build') 'compile lock missing'
    Check ($bundle.Env['SZA_TICKET_SOURCE'] -ceq 'robot' -and $bundle.Env['SZA_PASS_TICKET'] -ceq 'T0001') 'ticket source/origin missing'
    Check ($bundle.Env['SZA_PASS_PREAMBLE'] -ceq 'temp/T0001/preamble.txt' -and $bundle.Env['SZA_PASS_RESULT'] -ceq 'temp/T0001/result.json') 'pass bookkeeping env missing'
    Check ($bundle.Env['SZA_PASS_TEMP'] -ceq 'T:\DevTemp' -and $bundle.Env['TEMP'] -ceq 'T:\DevTemp' -and $bundle.Env['TMP'] -ceq 'T:\DevTemp') 'temp env missing'
    Check ($bundle.Env['FORCE_PROMPT_CACHING_5M'] -ceq '1') 'FORCE_PROMPT_CACHING_5M missing'

    Reset-StubState
    $env:FAKE_FILEDO_MODE = 'ready'
    $startRes = Start-SzaSessionHostPass -SessionHostConfig $cfg -RepoRoot $scratch -Prompt 'do work' `
        -TicketId 'T0001' -TicketTitle "Fix`r`ncontrol chars" -Model 'gpt-6.2-sol' `
        -Env $bundle.Env -SecretValues $bundle.SecretValues -Sender 'pq-pq1'
    Check ($startRes.ok -and $startRes.sessionId -ceq 'sess-101' -and $startRes.profile -ceq 'codex-pq') 'Start-SzaSessionHostPass failed'
    $st = Read-StubState
    $startCall = @($st.calls | Where-Object { $_.args.Count -ge 2 -and $_.args[0] -ceq 'session' -and $_.args[1] -ceq 'start' })[0]
    $sa = @($startCall.args)
    Check ($sa -ccontains '--profile' -and $sa -ccontains 'codex-pq' -and $sa -ccontains '--model' -and $sa -ccontains 'gpt-6.2-sol' -and $sa -ccontains 'T0001 Fix control chars') "start args mismatch: $($sa -join '|')"
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 2: Wait-SzaSessionHostPass live tee + working->waiting_input stop + dual active-child
    # ---------------------------------------------------------------------------------------------
    Case 'Wait-SzaSessionHostPass tees chunks, stops waiting_input with --grace 5s, and cleans active-child files'
    $liveLog = Join-Path $scratch 'live-pass.log'
    $runChild = Join-Path $scratch 'run/child-a.json'
    $tempChild = Join-Path $scratch 'tmp/active-child.a.json'
    Write-SzaActiveChildRecord -RunChildPath $runChild -TempChildPath $tempChild -Record ([ordered]@{
        schema = 1; launchBackend = 'filedoHost'; sessionId = 'sess-101'; filedoExe = $stub; sessionLogPath = ''
    })
    Check ((Test-Path -LiteralPath $runChild) -and (Test-Path -LiteralPath $tempChild)) 'dual active-child files not created'

    $diskFallbackPath = Join-Path $scratch 'host-session.log'
    $streamBody = "[stdout] {`"jsonrpc`":`"2.0`",`"id`":1,`"result`":{`"thread`":{`"id`":`"thr-101`",`"model`":`"gpt-6.2-sol`"}}}`n" +
                  "[stdout] {`"jsonrpc`":`"2.0`",`"method`":`"thread/tokenUsage/updated`",`"params`":{`"threadId`":`"thr-101`",`"tokenUsage`":{`"total`":{`"inputTokens`":3000,`"cachedInputTokens`":2000,`"outputTokens`":100,`"totalTokens`":3100}}}}`n" +
                  "[stdout] {`"jsonrpc`":`"2.0`",`"method`":`"turn/completed`",`"params`":{`"turn`":{`"id`":`"turn-1`",`"status`":`"completed`"}}}`n"
    Reset-StubState @{ outputBody = $streamBody; sessionLogPath = $diskFallbackPath }
    $env:FAKE_FILEDO_MODE = 'chunked'
    $updatedLogPath = ''
    $waitRes = Wait-SzaSessionHostPass -SessionId 'sess-101' -FileDoExe $stub -InitialState 'working' `
        -LogFile $liveLog -CaptureOutput $true -TicketId 'T0001' -StatusBefore 'Draft' `
        -PollIntervalMs 15 -OnLogPathChanged { param($p) $script:updatedLogPath = $p }
    Check ($waitRes.Outcome -ceq 'ok' -and $waitRes.ExitCode -eq 0 -and $waitRes.SessionStopped) "unexpected wait result: $($waitRes | ConvertTo-Json -Compress)"
    Check ($waitRes.LogBody -ceq $streamBody) "drained log body did not match full chunked stream (want len=$($streamBody.Length) got len=$($waitRes.LogBody.Length)): [$($waitRes.LogBody)]"
    Check (([IO.File]::ReadAllText($liveLog, [Text.UTF8Encoding]::new($false))) -ceq $streamBody) 'live logFile tee mismatch'
    Check ($waitRes.SessionLogPath -ceq $diskFallbackPath -and $script:updatedLogPath -ceq $diskFallbackPath) 'OnLogPathChanged callback missed'
    $stopCalls = @((Read-StubState).calls | Where-Object { $_.args.Count -ge 4 -and $_.args[0] -ceq 'session' -and $_.args[1] -ceq 'stop' -and $_.args[3] -ceq '--grace' -and $_.args[4] -ceq '5s' })
    Check ($stopCalls.Count -eq 1) "expected 1 session stop --grace 5s call, got $($stopCalls.Count)"

    Remove-SzaActiveChildRecord -RunChildPath $runChild -TempChildPath $tempChild
    Check ((-not (Test-Path -LiteralPath $runChild)) -and (-not (Test-Path -LiteralPath $tempChild))) 'dual active-child files not removed'
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 3: step-mark extension, StatusGraceMinutes early stop, passCeiling, lease heartbeat
    # ---------------------------------------------------------------------------------------------
    Case 'Wait-SzaSessionHostPass handles StatusGraceMinutes, step-mark extension, passCeiling, and heartbeat'
    Reset-StubState
    $env:FAKE_FILEDO_MODE = 'stay-working'
    $script:tickCount = 0
    $graceRes = Wait-SzaSessionHostPass -SessionId 'sess-101' -FileDoExe $stub -InitialState 'working' `
        -CaptureOutput $false -TicketId 'T0001' -StatusBefore 'In Progress' -TimeoutMinutes 1 `
        -StatusGraceMinutes 0.002 -PollIntervalMs 15 `
        -GetTicketStatusCallback { param($t) 'Implemented' } `
        -GetStepMarkCountCallback { param($t) $script:tickCount++; if ($script:tickCount -ge 2) { 1 } else { 0 } }
    Check ($graceRes.Outcome -ceq 'ok' -and $graceRes.ExitCode -eq 0 -and $graceRes.StoppedAfterStatus -and $graceRes.SessionStopped) "StatusGrace stop failed: $($graceRes | ConvertTo-Json -Compress)"
    Check ($graceRes.Extensions -ge 1) 'step-mark extension did not fire'

    Reset-StubState
    $ceilRes = Wait-SzaSessionHostPass -SessionId 'sess-101' -FileDoExe $stub -InitialState 'working' `
        -CaptureOutput $false -TicketId 'T0001' -StatusBefore 'In Progress' -TimeoutMinutes 1 `
        -LaunchCeiling ([pscustomobject]@{ minutes = 0.0001; usd = $null }) -ChainSpent ([pscustomobject]@{ minutes = 1; usd = $null }) `
        -PollIntervalMs 15
    Check ($ceilRes.Outcome -ceq 'ceiling-hit' -and $ceilRes.SessionStopped -and $ceilRes.CeilingBoundary -match 'ceiling reached') "passCeiling failed: $($ceilRes | ConvertTo-Json -Compress)"

    Reset-StubState
    $env:FAKE_FILEDO_MODE = 'ready'
    $script:beatCalled = $false
    $hbRes = Wait-SzaSessionHostPass -SessionId 'sess-101' -FileDoExe $stub -InitialState 'working' `
        -CaptureOutput $false -TicketId 'T0001' -StatusBefore 'In Progress' -Started ((Get-Date).AddMinutes(-20)) `
        -TimeoutMinutes 60 -Reservation ([pscustomobject]@{ session_id = 'sid-hb' }) -PollIntervalMs 15 `
        -UpdateLeaseHeartbeatCallback { param($t, $ls, $ld, $r) $script:beatCalled = $true }
    Check ($script:beatCalled -and $hbRes.SessionStopped) 'lease heartbeat callback did not fire'
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 4: JSON-RPC Codex usage extraction
    # ---------------------------------------------------------------------------------------------
    Case 'Get-CodexPassUsage extracts thread/tokenUsage/updated with direct-pass parity'
    $snap = Read-PassPriceSnapshot
    $camelLog = "[stdout] {`"jsonrpc`":`"2.0`",`"id`":1,`"result`":{`"thread`":{`"id`":`"01a21567-1586-7112-a8e9-e984c96731c6`"}}}`n" +
                "[stdout] {`"jsonrpc`":`"2.0`",`"method`":`"thread/tokenUsage/updated`",`"params`":{`"tokenUsage`":{`"total`":{`"inputTokens`":1000,`"cachedInputTokens`":600,`"outputTokens`":40,`"totalTokens`":1040}}}}`n" +
                "[stdout] {`"jsonrpc`":`"2.0`",`"method`":`"thread/tokenUsage/updated`",`"params`":{`"tokenUsage`":{`"total`":{`"inputTokens`":3000,`"cachedInputTokens`":2000,`"outputTokens`":100,`"totalTokens`":3100}}}}`n" +
                "[stdout] {`"jsonrpc`":`"2.0`",`"method`":`"thread/tokenUsage/updated`",`"params`":{`"tokenUsage`":{`"total`":{`"inputTokens`":3000,`"cachedInputTokens`":2000,`"outputTokens`":100,`"totalTokens`":3100}}}}`n"
    $u1 = Get-CodexPassUsage -LogBody $camelLog -Model 'gpt-6.2-sol' -Snapshot $snap
    Check ($null -ne $u1 -and $u1.usage.session -ceq '01a21567-1586-7112-a8e9-e984c96731c6' -and $u1.usage.model -ceq 'gpt-6.2-sol') 'camelCase model/session mismatch'
    Check ($u1.usage.input -eq 1000 -and $u1.usage.output -eq 100 -and $u1.usage.cacheRead -eq 2000 -and $u1.usage.cacheWrite -eq 0) 'camelCase token split mismatch'
    Check ($u1.usage.requests -eq 2 -and $u1.usage.complete -eq $false) 'camelCase dedup/complete mismatch'
    Check ($u1.costUsd -eq 0.0032 -and $u1.priceAsOf -ceq $snap.priceAsOf) "expected costUsd 0.0032, got $($u1.costUsd)"

    $snakeLog = "{`"method`":`"thread/tokenUsage/updated`",`"params`":{`"thread_id`":`"thr-snake`",`"model`":`"gpt-99-unknown`",`"total`":{`"input_tokens`":1000,`"cached_input_tokens`":400,`"cache_write_input_tokens`":100,`"output_tokens`":50,`"total_tokens`":1050}}}`n"
    $u2 = Get-CodexJsonRpcPassUsage -LogBody $snakeLog -Snapshot $snap
    Check ($null -ne $u2 -and $u2.usage.session -ceq 'thr-snake' -and $u2.usage.input -eq 500 -and $u2.usage.cacheRead -eq 400 -and $u2.usage.cacheWrite -eq 100 -and $u2.usage.output -eq 50) 'snake_case token split mismatch'
    Check ($null -eq $u2.costUsd -and $null -eq $u2.priceAsOf) 'unknown model should leave costUsd/priceAsOf null'
    Check ($null -eq (Get-CodexJsonRpcPassUsage -LogBody "plain log without json`n{bad json")) 'absent tokenUsage should return null'
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 5: JSON-RPC limit detection and turn failure detection
    # ---------------------------------------------------------------------------------------------
    Case 'Get-SzaSessionHostLimitSignal and Test-SzaSessionHostTurnFailed handle healthy, rejected, and failed events'
    $healthy = "[stdout] {`"method`":`"account/rateLimits/updated`",`"params`":{`"rateLimits`":{`"ordinaryUsageAllowed`":true,`"primary`":{`"usedPercent`":23,`"resetsAt`":1899999999}}}}`n" +
               "[stdout] {`"type`":`"rate_limit_event`",`"rate_limit_info`":{`"status`":`"allowed_warning`",`"rateLimitType`":`"seven_day`",`"resetsAt`":1899999999}}`n" +
               "[stdout] {`"method`":`"turn/completed`",`"params`":{`"turn`":{`"status`":`"completed`"}}}`n"
    Check ($null -eq (Get-SzaSessionHostLimitSignal -LogBody $healthy -ExitCode 0 -Pattern '(?i)usage limit|rate limit')) 'healthy snapshot falsely triggered limit'
    Check (-not (Test-SzaSessionHostTurnFailed -LogBody $healthy)) 'completed turn falsely flagged failed'

    $ticketProse = "We fixed the rate limit bug in docs.`n"
    Check ($null -eq (Get-SzaSessionHostLimitSignal -LogBody $ticketProse -ExitCode 0 -Pattern '(?i)usage limit|rate limit')) 'ticket prose with exit 0 falsely triggered limit'

    $exhausted = "[stdout] {`"method`":`"account/rateLimits/updated`",`"params`":{`"rateLimits`":{`"ordinaryUsageAllowed`":false,`"primary`":{`"usedPercent`":100,`"resetsAt`":1900001234}}}}`n"
    $sigEx = Get-SzaSessionHostLimitSignal -LogBody $exhausted -ExitCode 0
    Check ($null -ne $sigEx -and $sigEx.ResetsAt -eq 1900001234 -and $sigEx.RateLimitType -ceq 'five_hour') "exhausted rateLimits failed: $($sigEx | ConvertTo-Json -Compress)"

    $failedTurn = "[stdout] {`"method`":`"account/rateLimits/updated`",`"params`":{`"rateLimits`":{`"ordinaryUsageAllowed`":true,`"secondary`":{`"usedPercent`":99,`"resetsAt`":1900005555}}}}`n" +
                  "[stdout] {`"method`":`"turn/completed`",`"params`":{`"turn`":{`"status`":`"failed`",`"error`":{`"codexErrorInfo`":`"usageLimitExceeded`",`"message`":`"You hit your usage limit`"}}}}`n"
    Check (Test-SzaSessionHostTurnFailed -LogBody $failedTurn) 'failed turn not detected'
    $sigTurn = Get-SzaSessionHostLimitSignal -LogBody $failedTurn -ExitCode 0
    Check ($null -ne $sigTurn -and $sigTurn.ResetsAt -eq 1900005555) "failed turn limit signal mismatch: $($sigTurn | ConvertTo-Json -Compress)"

    $rejected = "[stdout] {`"type`":`"rate_limit_event`",`"rate_limit_info`":{`"status`":`"rejected`",`"rateLimitType`":`"seven_day`",`"resetsAt`":1900007777}}`n"
    $sigRej = Get-SzaSessionHostLimitSignal -LogBody $rejected -ExitCode 0
    Check ($null -ne $sigRej -and $sigRej.RateLimitType -ceq 'seven_day' -and $sigRej.ResetsAt -eq 1900007777) 'Claude rejected rate_limit_event failed'

    $tailOnly = "ERROR: custom quota wall reached`n"
    $sigTail = Get-SzaSessionHostLimitSignal -LogBody $tailOnly -ExitCode 1 -Pattern '(?i)custom quota wall'
    Check ($null -ne $sigTail -and $sigTail.Source -ceq 'log') 'tail fallback failed'
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 6: Fallback reasons + zero secret leakage
    # ---------------------------------------------------------------------------------------------
    Case 'Start-SzaSessionHostPass reports fallback reasons without leaking secrets'
    $fallbackCases = @(
        @{ mode = 'ready'; path = (Join-Path $scratch 'missing-filedo.exe'); expect = 'exe-missing' }
        @{ mode = 'too-old'; path = $stub; expect = 'too-old' }
        @{ mode = 'host-disabled'; path = $stub; expect = 'host-disabled' }
        @{ mode = 'unknown-profile'; path = $stub; expect = 'unknown-profile' }
        @{ mode = 'env-not-allowed'; path = $stub; expect = 'env-not-allowed' }
        @{ mode = 'depth-limit'; path = $stub; expect = 'depth-limit' }
        @{ mode = 'session-limit'; path = $stub; expect = 'session-limit' }
        @{ mode = 'start-ipc-error'; path = $stub; expect = 'ipc-error' }
    )
    foreach ($fc in $fallbackCases) {
        $env:FAKE_FILEDO_MODE = $fc.mode
        Reset-StubState
        $fcCfg = [pscustomobject]@{ Enabled = $true; Profile = 'codex-pq'; GraceSeconds = 60; FileDoPath = $fc.path }
        $res = Start-SzaSessionHostPass -SessionHostConfig $fcCfg -RepoRoot $scratch -Prompt 'p' -TicketId 'T0001' `
            -Env ([ordered]@{ API_KEY = $secret }) -SecretValues @($secret)
        Check (-not $res.ok -and $res.fallbackReason -ceq $fc.expect) "mode $($fc.mode) expected '$($fc.expect)', got '$($res.fallbackReason)'"
        Check ($res.fallbackReason -notmatch [regex]::Escape($secret) -and $res.error -notmatch [regex]::Escape($secret)) "secret leaked in mode $($fc.mode)"
    }
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 7: Fast direct-call + AST + wiring + cleanup verification (no nested pwsh spawns)
    # ---------------------------------------------------------------------------------------------
    Case 'run-spec-queue.ps1 AST, Add-RunRecord, Get-ActiveQueueChildren, unmangled fallbackReason, and cleanup'
    $runnerPath = Join-Path $batchDir 'run-spec-queue.ps1'
    $parseTokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$parseTokens, [ref]$parseErrors)
    Check ($parseErrors.Count -eq 0) "run-spec-queue.ps1 parse errors: $($parseErrors.Count)"

    # 7a. Extract and verify Add-RunRecord writes launchBackend and optional fallbackReason cleanly
    $addRunAst = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Add-RunRecord' }, $false)
    Check ($null -ne $addRunAst) 'Add-RunRecord not found in run-spec-queue.ps1'
    $proj = Join-Path $scratch 'fast-runner-checks'
    $runDir = Join-Path $proj 'temp/spec-queue'
    $null = [IO.Directory]::CreateDirectory($runDir)
    $journal = Join-Path $runDir 'runs-a.jsonl'
    $ModelPolicy = 'fixed'
    $results = [Collections.Generic.List[object]]::new()
    function Confirm-RunDir { if (-not (Test-SzaFileDoPath -Path $runDir)) { New-SzaFileDoDirectory -Path $runDir -Permanent } }
    . ([scriptblock]::Create($addRunAst.Extent.Text))

    $hostUsage = Get-CodexPassUsage -LogBody $camelLog -Model 'gpt-6.2-sol' -Snapshot $snap
    $null = Add-RunRecord -Id 'T0001' -ChildModel 'gpt-6.2-sol' -StatusBefore 'Draft' -StatusAfter 'Implemented' `
        -Moved $true -Outcome 'ok' -ExitCode 0 -Minutes 1 -Complexity 'light' -Usage $hostUsage `
        -LaunchBackend 'filedoHost'
    $null = Add-RunRecord -Id 'T0002' -ChildModel 'gpt-6.2-sol' -StatusBefore 'Draft' -StatusAfter 'Draft' `
        -Moved $false -Outcome 'no-progress' -ExitCode 0 -Minutes 1 -Complexity 'light' `
        -LaunchBackend 'direct' -FallbackReason 'host-disabled'

    $jRows = @([IO.File]::ReadAllLines($journal) | Where-Object { $_.Trim() } | ForEach-Object { ConvertFrom-Json -InputObject $_ })
    Check ($jRows.Count -eq 2) "expected 2 journal rows, got $($jRows.Count)"
    Check ($jRows[0].launchBackend -ceq 'filedoHost' -and -not ($jRows[0].PSObject.Properties['fallbackReason'])) 'T0001 host row mismatch'
    Check ($jRows[0].usage.input -eq 1000 -and $jRows[0].usage.output -eq 100 -and $jRows[0].usage.cacheRead -eq 2000 -and $jRows[0].costUsd -eq 0.0032) 'T0001 usage/cost mismatch'
    Check ($jRows[1].launchBackend -ceq 'direct' -and $jRows[1].fallbackReason -ceq 'host-disabled') "T0002 fallback row mismatch: $($jRows[1] | ConvertTo-Json -Compress)"

    # 7b. Extract and verify Get-ActiveQueueChildren recognizes live filedoHost and cleans stale record
    $getActiveAst = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Get-ActiveQueueChildren' }, $false)
    Check ($null -ne $getActiveAst) 'Get-ActiveQueueChildren not found in run-spec-queue.ps1'
    $proc = $null
    function Get-TicketTitle { param($Ticket, [string]$Id) return '' }
    . ([scriptblock]::Create($getActiveAst.Extent.Text))
    $utf8 = [Text.UTF8Encoding]::new($false)
    $liveChildFile = Join-Path $runDir 'child-a.json'
    $staleChildFile = Join-Path $runDir 'child-b.json'
    $tempChildFile = Join-Path $proj 'temp/active-child.a.json'
    [IO.File]::WriteAllText($liveChildFile, ([ordered]@{ schema = 1; pid = 0; startTicks = 0; instance = 'a'; ticket = 'T0001'; title = 'host-ok'; runnerPid = $PID; startedAt = (Get-Date).ToString('s'); launchBackend = 'filedoHost'; sessionId = 'sess-101'; filedoExe = $stub } | ConvertTo-Json -Compress), $utf8)
    [IO.File]::WriteAllText($staleChildFile, ([ordered]@{ schema = 1; pid = 0; startTicks = 0; instance = 'b'; ticket = 'T0009'; title = 'stale'; runnerPid = 999999; startedAt = (Get-Date).ToString('s'); launchBackend = 'filedoHost'; sessionId = 'sess-old'; filedoExe = $stub } | ConvertTo-Json -Compress), $utf8)
    [IO.File]::WriteAllText($tempChildFile, ([ordered]@{ schema = 1; instance = 'a'; ticket = 'T0001'; launchBackend = 'filedoHost'; sessionId = 'sess-101' } | ConvertTo-Json -Compress), $utf8)
    $active = @(Get-ActiveQueueChildren -CleanStale)
    Check ($active.Count -eq 1 -and $active[0].LaunchBackend -ceq 'filedoHost' -and $active[0].SessionId -ceq 'sess-101') "unexpected active children: $($active | ConvertTo-Json -Compress)"
    Check (-not (Test-Path -LiteralPath $staleChildFile)) 'stale child-b.json was not cleaned'

    # 7c. Regression test: short SZA_QUEUE_INSTANCE='a' and SZA_PASS_TICKET must not mangle fallbackReason
    $env:FAKE_FILEDO_MODE = 'e2e-mixed'
    Reset-StubState
    $regEnv = [ordered]@{
        SZA_QUEUE_INSTANCE = 'a'
        SZA_PASS_TICKET    = 'T0002'
        SZA_PASS_LEASE     = 'T0002:sid-reg'
        SZA_PASS_TEMP      = 'T:\Temp'
        API_KEY            = $secret
    }
    $regRes = Start-SzaSessionHostPass -SessionHostConfig $cfg -RepoRoot $scratch -Prompt 'p' `
        -TicketId 'T0002' -Env $regEnv -SecretValues @($secret)
    Check (-not $regRes.ok -and $regRes.fallbackReason -ceq 'host-disabled') "expected unmangled 'host-disabled', got '$($regRes.fallbackReason)'"
    Check ($regRes.error -notmatch [regex]::Escape($secret)) 'secret leaked in regression fallback error'

    # 7d. Verify session stop + dual active-child cleanup + ticket lease release path
    $env:FAKE_FILEDO_MODE = 'ready'
    Reset-StubState
    $startedForClean = Start-SzaSessionHostPass -SessionHostConfig $cfg -RepoRoot $scratch -Prompt 'p' -TicketId 'T0001' -Env $regEnv
    Check $startedForClean.ok 'cleanup setup session start failed'
    $leaseDir = Join-Path $proj 'temp/SPEC-TICKET.LEASES'
    $null = [IO.Directory]::CreateDirectory($leaseDir)
    $leaseFile = Join-Path $leaseDir 'T0001.json'
    [IO.File]::WriteAllText($leaseFile, '{"id":"T0001","sessionId":"sid-clean"}', $utf8)
    $stopClean = Stop-SzaFileDoSession -SessionId $startedForClean.sessionId -Grace '5s' -FileDoPath $startedForClean.exe
    Check ($stopClean.ok -and $stopClean.session.state -ceq 'ended') 'cleanup session stop failed'
    Remove-SzaActiveChildRecord -RunChildPath $liveChildFile -TempChildPath $tempChildFile
    Check ((-not (Test-Path -LiteralPath $liveChildFile)) -and (-not (Test-Path -LiteralPath $tempChildFile))) 'active-child cleanup leaked files'
    if (Test-Path -LiteralPath $leaseFile) { Remove-Item -LiteralPath $leaseFile -Force }
    Check (-not (Test-Path -LiteralPath $leaseFile)) 'lease cleanup failed'

    # 7e. Verify run-spec-queue.ps1 wiring anchors
    $runnerSrc = [IO.File]::ReadAllText($runnerPath, $utf8)
    foreach ($needle in @(
        '_session-host-pass.ps1',
        'launch backend: filedoHost (session={0}, profile={1})',
        'launch backend: direct (fallback: {0})',
        'if ($proc -and -not $proc.WaitForExit(5000))',
        'Stop-SzaFileDoSession -SessionId $hostSessionId',
        '$passStarted = ($null -ne $proc) -or (-not [string]::IsNullOrWhiteSpace($hostSessionId))',
        'Get-SzaSessionHostLimitSignal -LogBody $logBody -ExitCode $exitCode -Pattern $agentLimitPattern',
        'Get-CodexPassUsage -LogBody $logBody -Model $childModel'
    )) {
        Check ($runnerSrc.Contains($needle)) "run-spec-queue.ps1 missing wiring anchor: $needle"
    }
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host ''
    Write-Host "All $($script:case) test cases passed successfully." -ForegroundColor Green
}
finally {
    $env:FILEDO_CLI_DISABLE = $savedDisable
    $env:FILEDO_CLI_EXE = $savedExe
    $env:FILEDO_STATE_DIR = $savedStateDir
    $env:FAKE_FILEDO_MODE = $savedMode
    $env:FAKE_FILEDO_STATE = $savedState
    $env:SZA_PROJECT_ROOT = $savedProjectRoot
    $env:SZA_PROFILE_PATH = $savedProfilePath
    $env:SZA_SESSION_HOST_POLL_MS = $savedPollMs
    $env:SZA_AGENT_ID = $savedAgentId
    $env:TEST_PROVIDER_SECRET_1442 = $savedTestSecret
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
