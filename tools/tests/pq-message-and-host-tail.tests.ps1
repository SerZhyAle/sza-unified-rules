#requires -Version 7.0
<#
.SYNOPSIS
    Fast test suite for CANONR-1444: worker/status session metadata propagation, pq message verb,
    and FileDO sessionHost live output follower (compact + raw, auto-switch, sessionLogPath fallback).

.DESCRIPTION
    Uses a throwaway scratch folder and a fake .ps1 filedo stub (no real filedo host, no network,
    no real provider CLI). Cases:

      1. Worker metadata propagation: Read-PqActiveChildInfo (incl. ticket mismatch guard),
         Set-PqWorkerPass preserving run/pass/passSince/model, Get-PqWorkerFiles, Format-PqLaunchBackendLine,
         and Invoke-PqStatus (-Json and text).
      2. pq message CLI delivery (real subprocess against scratch portfolio + fake filedo stub):
         verifies exact `session message <sid> --text <msg> --json` args, delivery mode & sender
         attribution output, and pass.message event logged without leaking raw message text.
      3. pq message refusals & JSON delivery: missing -Text (exit 2), no live pass (exit 3),
         direct-launched worker without filedoHost sessionId (exit 3, NotSessionHost), and
         host failure (exit 2); plus -Json and -Sender attribution.
      4. Step-PqPassFollower -Kind sessionHost (compact + raw): streams incremental byte offsets,
         formats Codex JSON-RPC (turn/started, userMessage dedup, coalesced item/agentMessage/delta,
         item/completed dedup, commandExecution + non-zero exit, fileChange, turn/completed),
         Claude stream-json (assistant text/tool_use, user message, tool_result error), ACP
         session/update (agent_message_chunk, tool_call, failed tool_call_update), and raw/stdin
         user message lines without touching CLI-private rollout files.
      5. Live auto-switch and sessionLogPath fallback: follower started as codex switches to
         sessionHost when active-child reports filedoHost + sessionId; follower started as
         sessionHost with -FallbackKind codex switches to codex when active-child reports direct;
         and output IPC error seamlessly reads sessionLogPath from the current byte offset.
      6. AST and wiring parity: Invoke-PqPassChild -Follow ValidateSet covers every
         New-PqPassFollower -Kind value (incl. sessionHost), edited scripts parse cleanly, and
         Read-PqPassOutcome reads launchBackend and fallbackReason from runs journal.
#>
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$pqLib = Join-Path $harness 'portfolio/lib'
$pqScript = Join-Path $harness 'portfolio/pq.ps1'

. (Join-Path $harness 'lib/function-check.ps1')
. (Join-Path $harness 'lib/filedo-cli.ps1')
. (Join-Path $harness 'lib/filedo-session.ps1')
. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'picker.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'occupancy.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'stop.ps1')
. (Join-Path $pqLib 'console.ps1')
. (Join-Path $pqLib 'rank.ps1')
. (Join-Path $pqLib 'xrepo.ps1')
. (Join-Path $pqLib 'inbox.ps1')
. (Join-Path $pqLib 'inbox-spool.ps1')
. (Join-Path $pqLib 'inbox-drain.ps1')
. (Join-Path $pqLib 'releases.ps1')
. (Join-Path $pqLib 'queue-file.ps1')
. (Join-Path $pqLib 'health.ps1')
. (Join-Path $pqLib 'breaker.ps1')
. (Join-Path $pqLib 'night.ps1')
. (Join-Path $pqLib 'agents.ps1')
. (Join-Path $harness 'spec_catalog/_release-prep.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-msg-host-tail-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
$null = [IO.Directory]::CreateDirectory($scratch)

$savedPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$savedCodexHome = $env:CODEX_HOME
$savedMode = $env:FAKE_FILEDO_MODE
$savedState = $env:FAKE_FILEDO_STATE
$savedDisable = $env:FILEDO_CLI_DISABLE
$savedExe = $env:FILEDO_CLI_EXE
$savedStateDir = $env:FILEDO_STATE_DIR

$env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
$env:CODEX_HOME = Join-Path $scratch 'codex-home'
$env:FILEDO_CLI_DISABLE = '1'
$env:FILEDO_CLI_EXE = ''
$env:FILEDO_STATE_DIR = Join-Path $scratch 'filedo-state'

$utf8 = [Text.UTF8Encoding]::new($false)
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
    return @{ calls = @(); outputBody = ''; sessionLogPath = '' }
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

if ($Rest.Count -ge 2 -and $Rest[0] -ceq 'session') {
    $sub = $Rest[1]
    if ($sub -ceq 'message') {
        if ($mode -ceq 'msg-fail') {
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; verdict = 'Refused'; exitCode = 10; reason = 'session-ended'; message = 'session is not running' }) 10
        }
        $sender = 'owner'
        for ($i = 0; $i -lt $Rest.Count - 1; $i++) {
            if ($Rest[$i] -ceq '--sender') { $sender = $Rest[$i + 1] }
        }
        $role = if ($sender -ceq 'owner') { 'owner' } else { 'agent' }
        Emit ([ordered]@{
            schemaVersion = 1
            status = 'done'
            exitCode = 0
            data = [ordered]@{
                id = $Rest[2]
                state = 'working'
                record = [ordered]@{
                    deliveryMode = 'steer'
                    sender = $sender
                    senderRole = $role
                }
            }
        }) 0
    }
    if ($sub -ceq 'output') {
        if ($mode -ceq 'output-error') {
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; verdict = 'Refused'; exitCode = 12; reason = 'ipc-error'; message = 'pipe closed' }) 12
        }
        $offset = [long]0
        for ($i = 0; $i -lt $Rest.Count - 1; $i++) {
            if ($Rest[$i] -ceq '--offset') { $offset = [long]$Rest[$i + 1] }
        }
        $body = if ($st.ContainsKey('outputBody') -and $st.outputBody) { [string]$st.outputBody } else { '' }
        $bytes = $utf8.GetBytes($body)
        $total = [long]$bytes.Length
        $chunkText = ''
        $nextOffset = $offset
        $eof = $true
        if ($offset -lt $total) {
            $take = [int]($total - $offset)
            if ($st.ContainsKey('chunkSize') -and [int]$st.chunkSize -gt 0 -and $take -gt [int]$st.chunkSize) {
                $take = [int]$st.chunkSize
            }
            $chunkText = $utf8.GetString($bytes, [int]$offset, $take)
            $nextOffset = $offset + [long]$take
            $eof = ($nextOffset -ge $total)
        }
        $logPath = if ($st.ContainsKey('sessionLogPath') -and $st.sessionLogPath) { [string]$st.sessionLogPath } else { '' }
        Emit ([ordered]@{
            schemaVersion = 1
            status = 'done'
            exitCode = 0
            data = [ordered]@{
                id = $Rest[2]
                data = $chunkText
                offset = $offset
                nextOffset = $nextOffset
                totalSize = $total
                eof = $eof
                done = $false
                state = 'working'
                logPath = $logPath
            }
        }) 0
    }
}
Emit ([ordered]@{ schemaVersion = 1; status = 'error'; exitCode = 10; message = "unexpected args: $($Rest -join ' ')" }) 10
'@
    [IO.File]::WriteAllText($Path, $code, $utf8)
}

function Reset-StubState([hashtable]$Extra = @{}) {
    $st = @{ calls = @(); outputBody = ''; sessionLogPath = ''; chunkSize = 0 }
    foreach ($k in $Extra.Keys) { $st[$k] = $Extra[$k] }
    [IO.File]::WriteAllText($stateFile, ($st | ConvertTo-Json -Compress -Depth 12), $utf8)
}
function Read-StubState {
    return ([IO.File]::ReadAllText($stateFile, $utf8) | ConvertFrom-Json -AsHashtable)
}

$stub = Join-Path $scratch 'fake-filedo.ps1'
$stateFile = Join-Path $scratch 'stub-state.json'
Write-FakeFileDoStub -Path $stub
$env:FAKE_FILEDO_STATE = $stateFile
$env:FAKE_FILEDO_MODE = 'ready'

$demoRepo = Join-Path $scratch 'demo-repo'
$null = [IO.Directory]::CreateDirectory((Join-Path $demoRepo 'temp/spec-queue'))
$null = [IO.Directory]::CreateDirectory((Join-Path $demoRepo 'PLAN'))
[IO.File]::WriteAllText((Join-Path $demoRepo '.sza-profile.json'), '{"paths":{"specsDir":"PLAN","tempDir":"temp","queueRunsDir":"temp/spec-queue"}}', $utf8)

$pRoot = Initialize-PqRoot
$regPath = Get-PqPath -Kind registry
$regDoc = [ordered]@{
    schemaVersion = '1.0'
    repos = @([ordered]@{ key = 'demo'; path = $demoRepo; enabled = $true; permissionMode = 'acceptEdits' })
    agents = @([ordered]@{
        name = 'codex'
        command = 'codex'
        model = 'gpt-6.2-sol'
        effort = 'high'
        sessionHost = [ordered]@{ enabled = $true; profile = 'codex-pq'; filedoPath = $stub }
    })
    agentOrder = @('codex')
}
[IO.File]::WriteAllText($regPath, ($regDoc | ConvertTo-Json -Depth 10), $utf8)

# Parse pq.ps1 once for fast AST-based in-process checks
$pqTokens = $null
$pqErrors = $null
$pqAst = [System.Management.Automation.Language.Parser]::ParseFile($pqScript, [ref]$pqTokens, [ref]$pqErrors)

try {
    # ---------------------------------------------------------------------------------------------
    # Case 1: Worker metadata propagation + Get-PqWorkerFiles + Invoke-PqStatus (-Json and text)
    # ---------------------------------------------------------------------------------------------
    Case 'worker metadata propagation, Get-PqWorkerFiles, Format-PqLaunchBackendLine, and Invoke-PqStatus'
    $acPath = Join-Path $demoRepo 'temp/active-child.pq1.json'
    [IO.File]::WriteAllText($acPath, ([ordered]@{
        schema = 1
        instance = 'pq1'
        ticket = 'DEMO-0001'
        launchBackend = 'filedoHost'
        sessionId = 'sess-444'
        sessionLogPath = (Join-Path $scratch 'host-444.log')
        filedoExe = $stub
    } | ConvertTo-Json -Compress), $utf8)

    $acOk = Read-PqActiveChildInfo -RepoPath $demoRepo -Instance 'pq1' -TicketId 'DEMO-0001'
    Check ($null -ne $acOk -and $acOk.launchBackend -ceq 'filedoHost' -and $acOk.sessionId -ceq 'sess-444' -and $acOk.filedoExe -ceq $stub) 'Read-PqActiveChildInfo failed to read host metadata'
    $acMismatch = Read-PqActiveChildInfo -RepoPath $demoRepo -Instance 'pq1' -TicketId 'DEMO-9999'
    Check ($null -eq $acMismatch) 'Read-PqActiveChildInfo should ignore mismatched ticket'

    Set-PqWorkerState -Slot 1 -Repo 'demo' -Ticket 'DEMO-0001' -Title 'Test pass' -Agent 'codex'
    Set-PqWorkerPass -Slot 1 -Run 'run-1' -Pass 'run-1.1' -StatusBefore 'Approved' -Model 'gpt-6.2-sol'
    $wfPath = Join-Path (Join-Path $pRoot 'run') 'worker-1.json'
    $before = Read-PqState $wfPath
    Set-PqWorkerPass -Slot 1 -SessionId 'sess-444' -SessionLogPath (Join-Path $scratch 'host-444.log') -LaunchBackend 'filedoHost' -FileDoExe $stub
    $after = Read-PqState $wfPath
    Check ($after.run -ceq 'run-1' -and $after.pass -ceq 'run-1.1' -and $after.passSince -ceq $before.passSince -and $after.model -ceq 'gpt-6.2-sol') 'Set-PqWorkerPass clobbered existing pass fields'
    Check ($after.sessionId -ceq 'sess-444' -and $after.launchBackend -ceq 'filedoHost' -and $after.filedoExe -ceq $stub) 'Set-PqWorkerPass did not write session metadata'

    $workers = @(Get-PqWorkerFiles)
    Check ($workers.Count -eq 1) "expected 1 worker, got $($workers.Count)"
    $w1 = $workers[0]
    Check ($w1.sessionId -ceq 'sess-444' -and $w1.launchBackend -ceq 'filedoHost' -and $w1.filedoExe -ceq $stub -and $w1.run -ceq 'run-1' -and $w1.pass -ceq 'run-1.1') 'Get-PqWorkerFiles missing session/pass fields'

    Check ((Format-PqLaunchBackendLine -LaunchBackend 'filedoHost' -SessionId 'sess-444') -ceq 'launch backend: filedoHost (session=sess-444)') 'filedoHost backend line mismatch'
    Check ((Format-PqLaunchBackendLine -LaunchBackend 'direct' -FallbackReason 'host-disabled') -ceq 'launch backend: direct (fallback: host-disabled)') 'direct fallback line mismatch'

    # Extract Invoke-PqStatus to check -Json and text output cleanly without spawning extra pwsh processes
    $statusAst = $pqAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Invoke-PqStatus' }, $false)
    Check ($null -ne $statusAst) 'Invoke-PqStatus not found'
    $script:PqBound = @()
    function Read-PqCliEvents { param([switch]$Today, [string]$EventName) return @() }
    function Read-PqRegistryIfAny { return (Read-PqRegistry).registry }
    function Get-PqQueueHeldRepoKeys { param($Registry) return @() }
    function Get-PqQueuePath { param($Registry) return (Join-Path $pRoot 'PORTFOLIO_QUEUE.md') }
    function Get-PqLastDeliveries { return @() }
    function Get-PqDeliveryRoot { return $scratch }
    function Get-PqClaudeModeVerdict { param($Record) return @{ blocked = $false; version = ''; why = '' } }
    function Get-PqDeviceLeases { return @{ leases = @() } }
    $statusText = $statusAst.Extent.Text -replace '\.\s*\(Join-Path\s+\$PSScriptRoot\s+''lib''\s+''night\.ps1''\)', ''
    . ([scriptblock]::Create($statusText))
    $Next = $false
    $Json = $true
    $stJsonOut = @(& Invoke-PqStatus)
    Check ($stJsonOut[-1] -eq 0) 'Invoke-PqStatus -Json exit code != 0'
    $stObj = ConvertFrom-Json -InputObject ($stJsonOut[0..($stJsonOut.Count - 2)] -join "`n")
    Check ($stObj.workers.Count -eq 1 -and $stObj.workers[0].sessionId -ceq 'sess-444' -and $stObj.workers[0].launchBackend -ceq 'filedoHost' -and $stObj.workers[0].filedoExe -ceq $stub) 'pq status -Json missing session metadata'

    $Json = $false
    $stTextOut = @(& Invoke-PqStatus)
    $stText = ($stTextOut[0..($stTextOut.Count - 2)] -join "`n")
    Check ($stText -match 'backend=filedoHost\(session=sess-444\)') "pq status text missing backend tag: $stText"
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 2: pq message in-process delivery + real pass.message event log + pq.ps1 wiring AST
    # ---------------------------------------------------------------------------------------------
    Case 'pq message delivers to live filedoHost pass, prints attribution, logs secret-safe pass.message, and wires CLI'
    $resolveAst = $pqAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Resolve-PqWorkerSessionInfo' }, $false)
    $msgAst = $pqAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Invoke-PqMessage' }, $false)
    Check ($null -ne $resolveAst -and $null -ne $msgAst) 'Resolve-PqWorkerSessionInfo or Invoke-PqMessage not found'
    $script:lastErr = ''
    function Write-PqError([string]$Name, [string]$Message) { $script:lastErr = "${Name}: $Message" }
    function Write-PqOwnerAction([string]$VerbName) { }
    . ([scriptblock]::Create($resolveAst.Extent.Text))
    . ([scriptblock]::Create($msgAst.Extent.Text))

    # AST assertions for CLI parameter surface, verb router registration, and Invoke-PqTail sessionHost route
    $pqSrc = [IO.File]::ReadAllText($pqScript, $utf8)
    Check ($pqSrc.Contains('[string]$Text') -and $pqSrc.Contains('[string]$Sender')) 'pq.ps1 missing -Text or -Sender param'
    Check ($pqSrc.Contains('message = { Invoke-PqMessage }')) 'pq.ps1 $verbs missing message handler'
    Check ($pqSrc.Contains("if (`$hostInfo.launchBackend -ceq 'filedoHost' -and `$hostInfo.sessionId) { 'sessionHost' }")) 'Invoke-PqTail missing sessionHost routing'

    Reset-StubState
    $env:FAKE_FILEDO_MODE = 'ready'
    $script:PqDefaultLog = $null
    $secretMsg = 'Please stop after this step secret-token-1444'
    $Target = 'demo:DEMO-0001'; $Worker = 0; $Text = $secretMsg; $Sender = ''; $Json = $false
    $cliOut = @(& Invoke-PqMessage)
    $cliCode = $cliOut[-1]
    $cliText = ($cliOut[0..($cliOut.Count - 2)] -join "`n")
    Check ($cliCode -eq 0) "Invoke-PqMessage exited $cliCode`: $cliText / $script:lastErr"
    Check ($cliText -match 'delivery=steer' -and $cliText -match 'sender=owner' -and $cliText -match 'sess-444') "pq message output missing attribution: $cliText"

    $calls = @((Read-StubState).calls)
    Check ($calls.Count -eq 1) "expected 1 stub call, got $($calls.Count)"
    Check ((@($calls[0].args) -join '|') -ceq "session|message|sess-444|--text|$secretMsg|--json") "unexpected stub args: $(@($calls[0].args) -join '|')"

    $logDir = Join-Path $pRoot 'log'
    $evFiles = @(Get-ChildItem -LiteralPath $logDir -Filter 'events-*.cli-*.jsonl')
    Check ($evFiles.Count -ge 1) 'no cli event file written'
    $evRaw = (@($evFiles | ForEach-Object { [IO.File]::ReadAllText($_.FullName, $utf8) }) -join "`n")
    Check ($evRaw -notmatch 'secret-token-1444') 'raw message text leaked into event log'
    $msgEvents = @($evRaw -split "`r?`n" | Where-Object { $_.Trim() } | ForEach-Object { ConvertFrom-Json -InputObject $_ } | Where-Object { $_.ev -ceq 'pass.message' })
    Check ($msgEvents.Count -eq 1) "expected 1 pass.message event, got $($msgEvents.Count)"
    $ev = $msgEvents[0]
    Check ($ev.repo -ceq 'demo' -and $ev.id -ceq 'DEMO-0001' -and $ev.pass -ceq 'run-1.1' -and $ev.d.sessionId -ceq 'sess-444' -and $ev.d.delivery -ceq 'steer' -and $ev.d.sender -ceq 'owner' -and $ev.d.senderRole -ceq 'owner' -and $ev.d.textLength -eq $secretMsg.Length) "pass.message payload mismatch: $($ev | ConvertTo-Json -Compress)"
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 3: pq message refusals and -Json / -Sender support
    # ---------------------------------------------------------------------------------------------
    Case 'pq message refuses missing -Text, missing pass, direct pass, and host error; supports -Json/-Sender'

    # 3a. missing -Text -> exit 2
    $Target = 'demo:DEMO-0001'; $Worker = 0; $Text = '   '; $Sender = ''; $Json = $false
    $r = @(& Invoke-PqMessage)
    Check ($r[-1] -eq 2 -and $script:lastErr -like 'ArgumentMissing:*') "missing -Text failed: code=$($r[-1]) err=$script:lastErr"

    # 3b. no matching live pass -> exit 3
    $Target = 'demo:DEMO-9999'; $Worker = 0; $Text = 'hi'; $Sender = ''; $Json = $false
    $r = @(& Invoke-PqMessage)
    Check ($r[-1] -eq 3 -and $script:lastErr -like 'NoRunningPass:*') "missing pass failed: code=$($r[-1]) err=$script:lastErr"

    # 3c. direct worker without sessionId -> exit 3 (NotSessionHost)
    Set-PqWorkerState -Slot 2 -Repo 'demo' -Ticket 'DEMO-0002' -Title 'Direct pass' -Agent 'claude'
    Set-PqWorkerPass -Slot 2 -Run 'run-2' -Pass 'run-2.1' -StatusBefore 'Approved' -Model 'sonnet' -LaunchBackend 'direct' -FallbackReason 'host-disabled'
    $Target = ''; $Worker = 2; $Text = 'hi'; $Sender = ''; $Json = $false
    $r = @(& Invoke-PqMessage)
    Check ($r[-1] -eq 3 -and $script:lastErr -like 'NotSessionHost:*') "direct pass refusal failed: code=$($r[-1]) err=$script:lastErr"
    Remove-PqWorkerState -Slot 2

    # 3d. stub failure -> exit 2
    Reset-StubState
    $env:FAKE_FILEDO_MODE = 'msg-fail'
    $Target = 'demo:DEMO-0001'; $Worker = 0; $Text = 'hi'; $Sender = ''; $Json = $false
    $r = @(& Invoke-PqMessage)
    Check ($r[-1] -eq 2 -and $script:lastErr -like 'SessionMessageFailed:*') "stub failure failed: code=$($r[-1]) err=$script:lastErr"

    # 3e. -Worker + -Sender + -Json success
    Reset-StubState
    $env:FAKE_FILEDO_MODE = 'ready'
    $Target = ''; $Worker = 1; $Text = 'Wrap up soon'; $Sender = 'pq-agent-2'; $Json = $true
    $r = @(& Invoke-PqMessage)
    Check ($r[-1] -eq 0) "Invoke-PqMessage -Json failed: code=$($r[-1]) err=$script:lastErr"
    $jObj = ConvertFrom-Json -InputObject ($r[0..($r.Count - 2)] -join "`n")
    Check ($jObj.ok -and $jObj.sessionId -ceq 'sess-444' -and $jObj.delivery -ceq 'steer' -and $jObj.sender -ceq 'pq-agent-2' -and $jObj.senderRole -ceq 'agent' -and $jObj.textLength -eq 12) "JSON result mismatch: $($jObj | ConvertTo-Json -Compress)"
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 4: Step-PqPassFollower -Kind sessionHost (compact + raw) never reads rollout file
    # ---------------------------------------------------------------------------------------------
    Case 'Step-PqPassFollower streams host JSON-RPC/Claude/ACP/user lines without touching rollout files'
    $poisonDir = Join-Path $env:CODEX_HOME ('sessions\' + [DateTime]::UtcNow.ToString('yyyy\\MM\\dd'))
    $null = [IO.Directory]::CreateDirectory($poisonDir)
    $poisonFile = Join-Path $poisonDir 'rollout-poison.jsonl'
    $pMeta = (@{ type = 'session_meta'; payload = @{ originator = 'codex_exec'; cwd = $demoRepo } } | ConvertTo-Json -Compress)
    $pMsg = (@{ type = 'response_item'; payload = @{ type = 'message'; role = 'assistant'; content = @(@{ type = 'text'; text = 'DEMO-0001 POISON_ROLLOUT_LINE_1444' }) } } | ConvertTo-Json -Compress -Depth 6)
    [IO.File]::WriteAllText($poisonFile, "$pMeta`n$pMsg`n", $utf8)

    $hostStream = @(
        '[stdout] {"jsonrpc":"2.0","method":"turn/started","params":{"turn":{"id":"t1"}}}'
        '[stdout] {"jsonrpc":"2.0","method":"item/started","params":{"item":{"id":"u1","type":"userMessage","sender":"owner","content":[{"type":"text","text":"Keep edit small"}]}}}'
        '[stdout] {"jsonrpc":"2.0","method":"item/completed","params":{"item":{"id":"u1","type":"userMessage","sender":"owner","content":[{"type":"text","text":"Keep edit small"}]}}}'
        '[stdout] {"jsonrpc":"2.0","method":"item/agentMessage/delta","params":{"itemId":"a1","delta":"Hel"}}'
        '[stdout] {"jsonrpc":"2.0","method":"item/agentMessage/delta","params":{"itemId":"a1","delta":"lo world"}}'
        '[stdout] {"jsonrpc":"2.0","method":"item/completed","params":{"item":{"id":"a1","type":"agentMessage","text":"Hello world"}}}'
        '[stdout] {"jsonrpc":"2.0","method":"item/started","params":{"item":{"id":"c1","type":"commandExecution","command":"git status"}}}'
        '[stdout] {"jsonrpc":"2.0","method":"item/completed","params":{"item":{"id":"c1","type":"commandExecution","exitCode":2}}}'
        ('[stdout] {"jsonrpc":"2.0","method":"item/completed","params":{"item":{"id":"f1","type":"fileChange","changes":[{"path":"' + (Join-Path $demoRepo 'src/a.ps1').Replace('\', '/') + '"}]}}}')
        '[stdout] {"jsonrpc":"2.0","method":"thread/tokenUsage/updated","params":{"tokenUsage":{"total":{"inputTokens":10,"outputTokens":2}}}}'
        '[stdout] {"jsonrpc":"2.0","method":"turn/completed","params":{"turn":{"id":"t1","status":"completed"}}}'
        '[stdout] {"type":"assistant","message":{"content":[{"type":"text","text":"Claude line"},{"type":"tool_use","name":"Read","input":{"file_path":"src/b.ps1"}}]}}'
        '[stdout] {"type":"user","sender":"owner","message":{"content":"Injected claude note"}}'
        '[stdout] {"type":"user","message":{"content":[{"type":"tool_result","is_error":true,"content":"boom tool"}]}}'
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"text":"ACP chunk"}}}}'
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"tool_call","title":"Read src/c.ps1","kind":"read"}}}'
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"tool_call_update","title":"Edit failed","status":"failed"}}}'
        '[stdin] Direct stdin user ping'
    ) -join "`n"
    $hostStream += "`n"

    Reset-StubState @{ outputBody = $hostStream; chunkSize = 1200 }
    $fc = New-PqPassFollower -RepoPath $demoRepo -TicketId 'DEMO-0001' -Since ([DateTime]::UtcNow.AddMinutes(-1)) -Kind 'sessionHost' -SessionId 'sess-444' -FileDoExe $stub -Mode 'compact'
    $allCompact = [Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt 5; $i++) {
        foreach ($ln in @(Step-PqPassFollower -State $fc -MaxLines 50)) { $allCompact.Add($ln) }
    }
    $cText = $allCompact -join "`n"
    Check ($cText -notmatch 'POISON_ROLLOUT_LINE_1444') 'sessionHost follower read poison rollout file'
    Check ($allCompact -contains '+ Turn       started') "missing turn started: $cText"
    Check ((@($allCompact | Where-Object { $_ -ceq '* Message    [owner] Keep edit small' })).Count -eq 1) "userMessage missing or duplicated: $cText"
    Check ((@($allCompact | Where-Object { $_ -ceq '> Hello world' })).Count -eq 1) "coalesced delta missing or duplicated on item/completed: $cText"
    Check ($allCompact -contains '. cmd git status') "missing commandExecution start: $cText"
    Check ($allCompact -contains '! exit code 2') "missing commandExecution exit code: $cText"
    Check ($allCompact -contains '  edit  src/a.ps1') "missing shortened fileChange edit: $cText"
    Check ($allCompact -contains '* Turn       completed') "missing turn completed: $cText"
    Check ($allCompact -contains '> Claude line') "missing claude assistant text: $cText"
    Check ($allCompact -contains '* Message    [owner] Injected claude note') "missing claude injected user message: $cText"
    Check ($allCompact -contains '! boom tool') "missing claude tool_result error: $cText"
    Check ($allCompact -contains '> ACP chunk') "missing ACP message chunk: $cText"
    Check ($allCompact -contains '! Edit failed') "missing ACP failed tool_call_update: $cText"
    Check ($allCompact -contains '* Message    Direct stdin user ping') "missing raw stdin user message: $cText"
    Check ($cText -notmatch 'tokenUsage') 'housekeeping tokenUsage should be ignored'

    Reset-StubState @{ outputBody = $hostStream }
    $fr = New-PqPassFollower -RepoPath $demoRepo -TicketId 'DEMO-0001' -Since ([DateTime]::UtcNow.AddMinutes(-1)) -Kind 'sessionHost' -SessionId 'sess-444' -FileDoExe $stub -Mode 'raw'
    $allRaw = @(Step-PqPassFollower -State $fr -MaxLines 50)
    $rText = $allRaw -join "`n"
    Check ($rText -notmatch 'POISON_ROLLOUT_LINE_1444') 'raw sessionHost follower read poison rollout file'
    Check ($allRaw -contains '* turn started' -and $allRaw -contains '* user: [owner] Keep edit small' -and $allRaw -contains '> Hello world' -and $allRaw -contains '* user: Direct stdin user ping') "raw output mismatch: $rText"
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 5: Live auto-switch + fallback to direct + sessionLogPath read fallback
    # ---------------------------------------------------------------------------------------------
    Case 'live auto-switch to sessionHost, fallback to codex, and sessionLogPath file fallback'
    Reset-StubState @{ outputBody = "[stdout] {`"jsonrpc`":`"2.0`",`"method`":`"turn/started`",`"params`":{}}`n" }
    $swFollow = New-PqPassFollower -RepoPath $demoRepo -TicketId 'DEMO-0001' -Since ([DateTime]::UtcNow.AddMinutes(-1)) -Kind 'codex' -ActiveChildPath $acPath -Mode 'compact'
    $swLines = @(Step-PqPassFollower -State $swFollow)
    Check ($swFollow.kind -ceq 'sessionHost' -and $swFollow.sessionId -ceq 'sess-444') "expected auto-switch to sessionHost, got $($swFollow.kind)"
    Check (($swLines -join '|') -ceq '+ Turn       started') "unexpected auto-switch lines: $($swLines -join '|')"
    Check (($swLines -join "`n") -notmatch 'POISON_ROLLOUT_LINE_1444') 'auto-switch touched poison rollout file'

    $directAc = Join-Path $demoRepo 'temp/active-child.direct.json'
    [IO.File]::WriteAllText($directAc, ([ordered]@{ schema = 1; ticket = 'DEMO-0001'; launchBackend = 'direct'; fallbackReason = 'host-disabled' } | ConvertTo-Json -Compress), $utf8)
    $fbFollow = New-PqPassFollower -RepoPath $demoRepo -TicketId 'DEMO-0001' -Since ([DateTime]::UtcNow.AddMinutes(-1)) -Kind 'sessionHost' -ActiveChildPath $directAc -FallbackKind 'codex' -Mode 'raw'
    $fbLines = @(Step-PqPassFollower -State $fbFollow)
    Check ($fbFollow.kind -ceq 'codex') "expected fallback switch to codex, got $($fbFollow.kind)"
    Check (($fbLines -join "`n") -match 'POISON_ROLLOUT_LINE_1444') "fallback codex follower did not read rollout: $($fbLines -join '|')"

    # sessionLogPath fallback when filedo session output returns ipc-error
    $diskLog = Join-Path $scratch 'host-disk-fallback.log'
    [IO.File]::WriteAllText($diskLog, "[stdout] {`"jsonrpc`":`"2.0`",`"method`":`"turn/started`",`"params`":{}}`n", $utf8)
    $env:FAKE_FILEDO_MODE = 'output-error'
    Reset-StubState
    $dfFollow = New-PqPassFollower -RepoPath $demoRepo -TicketId 'DEMO-0001' -Since ([DateTime]::UtcNow.AddMinutes(-1)) -Kind 'sessionHost' -SessionId 'sess-444' -SessionLogPath $diskLog -FileDoExe $stub -Mode 'compact'
    $d1 = @(Step-PqPassFollower -State $dfFollow)
    Check (($d1 -join '|') -ceq '+ Turn       started') "disk fallback chunk 1 mismatch: $($d1 -join '|')"
    [IO.File]::AppendAllText($diskLog, "[stdin] Disk fallback message`n", $utf8)
    $d2 = @(Step-PqPassFollower -State $dfFollow)
    Check (($d2 -join '|') -ceq '* Message    Disk fallback message') "disk fallback chunk 2 mismatch: $($d2 -join '|')"
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 6: AST, ValidateSet parity, and Read-PqPassOutcome launchBackend/fallbackReason
    # ---------------------------------------------------------------------------------------------
    Case 'ValidateSet parity, clean parses, and Read-PqPassOutcome reads launchBackend/fallbackReason'
    foreach ($f in @($pqScript, (Join-Path $pqLib 'loop.ps1'), (Join-Path $pqLib 'stop.ps1'), (Join-Path $pqLib 'console.ps1'))) {
        $toks = $null; $errs = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$toks, [ref]$errs)
        Check (@($errs).Count -eq 0) "parse error in $f`: $(@($errs) -join '; ')"
    }
    $followSet = @((Get-Command Invoke-PqPassChild).Parameters['Follow'].Attributes | Where-Object { $_ -is [Management.Automation.ValidateSetAttribute] } | Select-Object -First 1).ValidValues
    $kindSet = @((Get-Command New-PqPassFollower).Parameters['Kind'].Attributes | Where-Object { $_ -is [Management.Automation.ValidateSetAttribute] } | Select-Object -First 1).ValidValues
    Check ($kindSet -contains 'sessionHost') 'New-PqPassFollower -Kind missing sessionHost'
    foreach ($k in $kindSet) {
        Check ($followSet -contains $k) "Invoke-PqPassChild -Follow missing '$k'"
    }

    $runsJsonl = Join-Path $demoRepo 'temp/spec-queue/runs-pq1.jsonl'
    [IO.File]::WriteAllText($runsJsonl, (([ordered]@{
        id = 'DEMO-0001'
        outcome = 'ok'
        model = 'gpt-6.2-sol'
        launchBackend = 'direct'
        fallbackReason = 'host-disabled'
        exitCode = 0
    } | ConvertTo-Json -Compress) + "`n"), $utf8)
    $oc = Read-PqPassOutcome -RepoPath $demoRepo -Instance 'pq1' -TicketId 'DEMO-0001' -StatusBefore 'Draft' -ChildExitCode 0
    Check ($oc.launchBackend -ceq 'direct' -and $oc.fallbackReason -ceq 'host-disabled') "Read-PqPassOutcome lost backend fields: $($oc | ConvertTo-Json -Compress)"
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host ''
    Write-Host "All $($script:case) test cases passed successfully." -ForegroundColor Green
}
finally {
    try { foreach ($h in @($script:PqLogs.Values)) { $null = Close-PqLog -Log $h } } catch { }
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolioRoot
    $env:CODEX_HOME = $savedCodexHome
    $env:FAKE_FILEDO_MODE = $savedMode
    $env:FAKE_FILEDO_STATE = $savedState
    $env:FILEDO_CLI_DISABLE = $savedDisable
    $env:FILEDO_CLI_EXE = $savedExe
    $env:FILEDO_STATE_DIR = $savedStateDir
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
