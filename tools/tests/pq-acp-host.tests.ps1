#requires -Version 7.0
<#
.SYNOPSIS
    Fast test suite for CANONR-1455: shipped acp-stdio provider records (gemini, gemini-claude, mistral),
    direct-only sessionHost.reason metadata (muse, gemini-plan) with unified slot counting, ACP JSON-RPC
    usage/limit/turn-failure detection, live sessionHost follower rendering, and AST/wiring checks.

.DESCRIPTION
    Uses a throwaway scratch folder and a fake .ps1 filedo stub (no real filedo host, no network,
    no real provider CLI). Cases:

      1. Shipped gemini, gemini-claude, and mistral records carry halt:'sessionInterrupt' and default-off
         sessionHost (enabled:false, profiles gemini-pq/gemini-claude-pq/mistral-pq, graceSeconds:60),
         validate cleanly, toggle Test-PqAgentSessionInterrupt, forward via Get-PqAgentPassArgs; muse and
         gemini-plan carry sessionHost:{enabled:false, reason:'...'} without profile, validate cleanly,
         report disabled with reason preserved, and stay counted in Get-PqUnifiedAgentLiveCounts alongside
         host-backed gemini/mistral sessions.
      2. Get-AcpJsonRpcPassUsage and Get-MistralPassUsage extract agy acp session/prompt result.usage
         (reconciling uncached input and output+thought via totalTokens, stopReason:'end_turn', pricing
         gemini-4-neon-high), Mistral Vibe usage_update _meta + config_option_update (glm-5-3, 0.1004),
         multi-turn prompt summation, and $null when absent.
      3. Get-SzaSessionHostLimitSignal, Test-SzaSessionHostTurnFailed, and ConvertFrom-PqLimitTextSource
         handle gemini/gemini-claude (RESOURCE_EXHAUSTED, quota reached, Resets in 57h10m24s), mistral
         (JSON-RPC -32603 future UTC reset, code 402/429, billing_vibe_budget_exhausted, budget exhausted,
         gated stderr fallback), zero false positives on healthy end_turn with limit prose, and recovery
         after a later end_turn.
      4. Step-PqPassFollower -Kind sessionHost (compact + raw) renders ACP agent_message_chunk coalescing,
         agent_thought_chunk, tool_call (locations/rawInput for read/edit/execute), failed tool_call_update
         (content/rawOutput fallback), silent usage_update/config_option_update, plan active step, stdin
         session/prompt, and result.stopReason (end_turn/cancelled/refusal), without touching a poisoned
         agy brain transcript.
      5. AST parse and wiring checks on run-spec-queue.ps1 (Get-AcpJsonRpcPassUsage before
         Get-GeminiPassUsage, Get-SzaSessionHostLimitSignal) and vibe-acp-pass.ps1 (clean parse, rollback
         retention note, dead $script:limitText removed).
#>
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$pqLib = Join-Path $harness 'portfolio/lib'
$batchDir = Join-Path $harness 'batch'

. (Join-Path $harness 'lib/function-check.ps1')
. (Join-Path $harness 'lib/filedo-cli.ps1')
. (Join-Path $harness 'lib/filedo-session.ps1')
. (Join-Path $batchDir '_limit-hold.ps1')
. (Join-Path $batchDir '_pass-usage.ps1')
. (Join-Path $batchDir '_session-host-pass.ps1')
. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'picker.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'stop.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'occupancy.ps1')
. (Join-Path $pqLib 'console.ps1')
. (Join-Path $pqLib 'agents.ps1')

function Find-PqProviderCli([string]$Id) { return @{ found = $true; command = "$Id-stub.exe"; prefix = @(); note = '' } }

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-acp-host-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
$null = [IO.Directory]::CreateDirectory($scratch)
$runDir = Join-Path $scratch 'run'
$null = [IO.Directory]::CreateDirectory($runDir)
$brainRoot = Join-Path $scratch 'agy-brain'
$demoRepo = Join-Path $scratch 'demo-repo'
$null = [IO.Directory]::CreateDirectory($demoRepo)

$savedPortfolio = $env:SZA_PORTFOLIO_ROOT
$savedState = $env:FAKE_FILEDO_STATE
$savedDisable = $env:FILEDO_CLI_DISABLE
$env:SZA_PORTFOLIO_ROOT = $scratch
$env:FILEDO_CLI_DISABLE = '1'

$utf8 = [Text.UTF8Encoding]::new($false)
$script:case = 0
function Check([bool]$Cond, [string]$What) { if (-not $Cond) { throw "case $($script:case): $What" } }
function Case([string]$Name) { $script:case++; Write-Host "Case $($script:case): $Name..." -NoNewline }

function Write-FakeOutputStub {
    param([Parameter(Mandatory)][string]$Path)
    $code = @'
param([Parameter(ValueFromRemainingArguments)][string[]]$Rest)
$statePath = $env:FAKE_FILEDO_STATE
$utf8 = [Text.UTF8Encoding]::new($false)
function Emit($obj, [int]$code = 0) {
    Write-Output ($obj | ConvertTo-Json -Compress -Depth 12)
    exit $code
}
if ($Rest.Count -ge 2 -and $Rest[0] -ceq 'session' -and $Rest[1] -ceq 'output') {
    $offset = [long]0
    for ($i = 0; $i -lt $Rest.Count - 1; $i++) {
        if ($Rest[$i] -ceq '--offset') { $offset = [long]$Rest[$i + 1] }
    }
    $body = if ($statePath -and [IO.File]::Exists($statePath)) { [IO.File]::ReadAllText($statePath, $utf8) } else { '' }
    $bytes = $utf8.GetBytes($body)
    $total = [long]$bytes.Length
    $chunkText = ''
    $nextOffset = $offset
    if ($offset -lt $total) {
        $chunkText = $utf8.GetString($bytes, [int]$offset, [int]($total - $offset))
        $nextOffset = $total
    }
    Emit ([ordered]@{
        schemaVersion = 1; status = 'done'; exitCode = 0
        data = [ordered]@{ id = $Rest[2]; data = $chunkText; offset = $offset; nextOffset = $nextOffset; totalSize = $total; eof = $true; done = $false; state = 'working'; logPath = '' }
    }) 0
}
Emit ([ordered]@{ schemaVersion = 1; status = 'error'; exitCode = 10; message = "unexpected: $($Rest -join ' ')" }) 10
'@
    [IO.File]::WriteAllText($Path, $code, $utf8)
}

try {
    # ---------------------------------------------------------------------------------------------
    # Case 1: Shipped ACP records, direct-only reasons, registry validation, and unified slot counts
    # ---------------------------------------------------------------------------------------------
    Case 'shipped acp-stdio records, direct-only reasons, and unified slot counting'
    $gemRec = (New-PqProviderRecord 'gemini').record
    $gemClRec = (New-PqProviderRecord 'gemini' 'gemini-claude').record
    $misRec = (New-PqProviderRecord 'mistral').record
    $museRec = (New-PqProviderRecord 'meta').record
    $planRec = (New-PqProviderRecord 'gemini-plan').record

    foreach ($row in @(
        @{ rec = $gemRec; prof = 'gemini-pq' }
        @{ rec = $gemClRec; prof = 'gemini-claude-pq' }
        @{ rec = $misRec; prof = 'mistral-pq' }
    )) {
        $r = $row.rec
        Check ($r.halt -ceq 'sessionInterrupt') "$($r.name) halt is '$($r.halt)'"
        Check ($null -ne $r.sessionHost -and $r.sessionHost.enabled -eq $false -and $r.sessionHost.profile -ceq $row.prof -and $r.sessionHost.graceSeconds -eq 60) "$($r.name) sessionHost mismatch"
        Check (-not (Test-PqAgentSessionInterrupt -AgentRecord $r)) "$($r.name) disabled sessionHost should not report sessionInterrupt active"
        $rOn = ($r | ConvertTo-Json -Depth 8 | ConvertFrom-Json)
        $rOn.sessionHost.enabled = $true
        Check (Test-PqAgentSessionInterrupt -AgentRecord $rOn) "$($r.name) enabled sessionHost should report sessionInterrupt active"
        $pick = @{ agent = [string]$r.name; record = $r; route = (Get-PqAgentRoute $r 35); score = 35; template = $null }
        $passArgs = Get-PqAgentPassArgs $pick 'Approved'
        $ajIdx = $passArgs.IndexOf('-AgentJson')
        Check ($ajIdx -ge 0) "$($r.name) missing -AgentJson"
        $fwd = ConvertFrom-Json -InputObject $passArgs[$ajIdx + 1]
        Check ($null -ne $fwd.sessionHost -and $fwd.sessionHost.profile -ceq $row.prof -and $fwd.sessionHost.enabled -eq $false -and $fwd.sessionHost.graceSeconds -eq 60) "$($r.name) Get-PqAgentPassArgs dropped sessionHost"
    }

    foreach ($dr in @($museRec, $planRec)) {
        Check ($null -ne $dr.sessionHost -and $dr.sessionHost.enabled -eq $false) "$($dr.name) missing disabled sessionHost"
        Check (-not [string]::IsNullOrWhiteSpace([string]$dr.sessionHost.reason)) "$($dr.name) missing sessionHost.reason"
        Check ($null -eq $dr.sessionHost.PSObject.Properties['profile']) "$($dr.name) direct-only record should omit profile"
        $shCfg = Get-SzaSessionHostConfig -AgentRecord $dr
        Check (-not $shCfg.Enabled -and $shCfg.Reason -ceq [string]$dr.sessionHost.reason) "$($dr.name) Get-SzaSessionHostConfig lost reason"
        Check (-not (Test-PqAgentSessionInterrupt -AgentRecord $dr)) "$($dr.name) direct-only record must not report sessionInterrupt active"
    }

    $regDoc = [pscustomobject][ordered]@{
        schemaVersion = '1.0'
        gradeScale    = 100
        repos         = @()
        agents        = @($gemRec, $gemClRec, $misRec, $museRec, $planRec)
        agentOrder    = @('gemini-claude', 'gemini', 'mistral', 'muse', 'gemini-plan')
    }
    $chk = Test-PqRegistry -Registry $regDoc
    Check $chk.ok "registry validation failed: $(@($chk.errors | ForEach-Object { $_.name + ': ' + $_.message }) -join '; ')"

    # Unified slot count: host-backed gemini + direct muse + direct gemini-plan, deduplicated by sessionId.
    $selfStarted = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
    $wGem = [ordered]@{ pid = $PID; startedAt = $selfStarted; agent = 'gemini'; ticket = 'T0001'; sessionId = 'hs-gem-1'; launchBackend = 'filedoHost' }
    $wMuse = [ordered]@{ pid = $PID; startedAt = $selfStarted; agent = 'muse'; ticket = 'T0002'; launchBackend = 'direct' }
    $wPlan = [ordered]@{ pid = $PID; startedAt = $selfStarted; agent = 'gemini-plan'; ticket = 'T0003'; launchBackend = 'direct' }
    [IO.File]::WriteAllText((Join-Path $runDir 'worker-1.json'), ($wGem | ConvertTo-Json -Compress), $utf8)
    [IO.File]::WriteAllText((Join-Path $runDir 'worker-2.json'), ($wMuse | ConvertTo-Json -Compress), $utf8)
    [IO.File]::WriteAllText((Join-Path $runDir 'worker-3.json'), ($wPlan | ConvertTo-Json -Compress), $utf8)
    $hostSess = @(
        [pscustomobject]@{ id = 'hs-gem-1'; profile = 'gemini-pq'; state = 'working'; title = 'T0001 gem' }
        [pscustomobject]@{ id = 'hs-mis-1'; profile = 'mistral-pq'; state = 'working'; title = 'T0004 mis' }
    )
    $counts = Get-PqUnifiedAgentLiveCounts -Registry $regDoc -HostSessions $hostSess -IncludeSelf
    Check ($counts['gemini'] -eq 1 -and $counts['mistral'] -eq 1 -and $counts['muse'] -eq 1 -and $counts['gemini-plan'] -eq 1) "unexpected unified counts: $($counts | ConvertTo-Json -Compress)"
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 2: ACP JSON-RPC usage extraction (agy acp, Vibe _meta, multi-turn sum, null when absent)
    # ---------------------------------------------------------------------------------------------
    Case 'Get-AcpJsonRpcPassUsage and Get-MistralPassUsage parse agy acp and Vibe JSON-RPC usage'
    $snap = Read-PassPriceSnapshot

    $agyLog = @(
        '[stdout] {"jsonrpc":"2.0","id":2,"result":{"sessionId":"de5869d8-eb84-495c-8f51-7d2a726f369f"}}'
        '[stdout] {"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn","usage":{"inputTokens":2470,"outputTokens":47,"cachedReadTokens":25160,"thoughtTokens":41,"totalTokens":27677}}}'
    ) -join "`n"
    $uAgy = Get-AcpJsonRpcPassUsage -LogBody $agyLog -Model 'gemini-4-neon-high' -Snapshot $snap
    Check ($null -ne $uAgy -and $uAgy.stopReason -ceq 'end_turn' -and $uAgy.usage.session -ceq 'de5869d8-eb84-495c-8f51-7d2a726f369f') 'agy session/stopReason mismatch'
    Check ($uAgy.usage.input -eq 2470 -and $uAgy.usage.output -eq 47 -and $uAgy.usage.cacheRead -eq 25160 -and $uAgy.usage.cacheWrite -eq 0 -and $uAgy.usage.requests -eq 1 -and $uAgy.usage.complete -eq $false) "agy token split mismatch: $($uAgy.usage | ConvertTo-Json -Compress)"
    # gemini-4-neon: (2470*3 + 47*15 + 25160*0.15) / 1e6 = 0.011889 -> 0.0119
    Check ($uAgy.costUsd -eq 0.0119 -and $uAgy.priceAsOf -ceq $snap.priceAsOf) "expected agy costUsd 0.0119, got $($uAgy.costUsd)"

    $vibeLog = @(
        '[stdout] {"jsonrpc":"2.0","id":2,"result":{"sessionId":"ebfc9296-d1e9-041c-bc39-9dd258be675a"}}'
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"ebfc9296-d1e9-041c-bc39-9dd258be675a","update":{"sessionUpdate":"config_option_update","configOptions":[{"id":"model","currentValue":"glm-5-3"}]}}}'
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"ebfc9296-d1e9-041c-bc39-9dd258be675a","update":{"sessionUpdate":"usage_update","_meta":{"promptTokens":150000,"completionTokens":1000,"cachedTokens":100000,"steps":4,"totalTokens":151000}}}}'
        '[stdout] {"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
    ) -join "`n"
    $uVibe = Get-MistralPassUsage -LogBody $vibeLog -Snapshot $snap
    Check ($null -ne $uVibe -and $uVibe.usage.model -ceq 'glm-5-3' -and $uVibe.usage.session -ceq 'ebfc9296-d1e9-041c-bc39-9dd258be675a') 'vibe model/session mismatch'
    Check ($uVibe.usage.input -eq 50000 -and $uVibe.usage.output -eq 1000 -and $uVibe.usage.cacheRead -eq 100000 -and $uVibe.usage.requests -eq 4 -and $uVibe.usage.complete -eq $false) 'vibe usage split mismatch'
    Check ($uVibe.costUsd -eq 0.1004) "expected vibe costUsd 0.1004, got $($uVibe.costUsd)"

    $multiTurn = @(
        '[stdout] {"jsonrpc":"2.0","id":10,"result":{"stopReason":"end_turn","usage":{"inputTokens":1000,"outputTokens":20,"cachedReadTokens":500,"totalTokens":1520}}}'
        '[stdout] {"jsonrpc":"2.0","id":11,"result":{"stopReason":"end_turn","usage":{"inputTokens":2000,"outputTokens":30,"cachedReadTokens":1000,"totalTokens":3030}}}'
    ) -join "`n"
    $uMulti = Get-AcpJsonRpcPassUsage -LogBody $multiTurn -Model 'gemini-4-neon' -Snapshot $snap
    Check ($null -ne $uMulti -and $uMulti.usage.input -eq 3000 -and $uMulti.usage.output -eq 50 -and $uMulti.usage.cacheRead -eq 1500 -and $uMulti.usage.requests -eq 2) 'multi-turn summation mismatch'

    Check ($null -eq (Get-AcpJsonRpcPassUsage -LogBody "plain text`n{bad json")) 'absent usage should return null'
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 3: ACP limit detection, turn failure, UTC reset parsing, and zero false positives
    # ---------------------------------------------------------------------------------------------
    Case 'ACP limit detection, turn failure, UTC reset parsing, and false-positive guards'
    $gemErr = '[stdout] {"jsonrpc":"2.0","id":3,"error":{"code":-32000,"message":"RESOURCE_EXHAUSTED: Individual quota reached. Resets in 57h10m24s."}}'
    Check (Test-SzaSessionHostTurnFailed -LogBody $gemErr) 'gemini JSON-RPC error should mark turn failed'
    $gemSig = Get-SzaSessionHostLimitSignal -LogBody $gemErr -ExitCode 0 -Pattern $gemRec.limitDetector.pattern
    Check ($null -ne $gemSig -and $null -ne $gemSig.ResetsAt) 'gemini RESOURCE_EXHAUSTED limit/reset missed'

    $futureUtc = [DateTimeOffset]::UtcNow.AddDays(3).ToString('yyyy-MM-dd')
    $misErr = "[stdout] {`"jsonrpc`":`"2.0`",`"id`":3,`"error`":{`"code`":-32603,`"message`":`"Your plan's monthly included Vibe usage is used up - resets $futureUtc 00:00 UTC. Enable pay-as-you-go to keep going.`",`"data`":{`"type`":`"billing_vibe_budget_exhausted`",`"status`":402}}}"
    $misSig = Get-SzaSessionHostLimitSignal -LogBody $misErr -ExitCode 0 -Pattern $misRec.limitDetector.pattern
    Check ($null -ne $misSig -and $null -ne $misSig.ResetsAt) 'mistral -32603 billing_vibe_budget_exhausted limit/reset missed'
    $parsedVibeReset = ConvertFrom-PqLimitTextSource -Text "monthly included Vibe usage is used up resets $futureUtc 00:00 UTC" -Now ([DateTimeOffset]::UtcNow)
    Check ($null -ne $parsedVibeReset -and $parsedVibeReset.source -ceq 'log') 'ConvertFrom-PqLimitTextSource failed on Vibe UTC reset'

    $mis429 = '[stdout] {"jsonrpc":"2.0","id":4,"error":{"code":429,"message":"Too many requests"}}'
    Check ($null -ne (Get-SzaSessionHostLimitSignal -LogBody $mis429 -ExitCode 0)) 'HTTP 429 JSON-RPC code missed'
    $misBudget = '[stdout] {"jsonrpc":"2.0","id":4,"error":{"code":-32001,"message":"Vibe budget exhausted"}}'
    Check ($null -ne (Get-SzaSessionHostLimitSignal -LogBody $misBudget -ExitCode 0 -Pattern $misRec.limitDetector.pattern)) 'budget exhausted missed'
    Check ('Vibe budget exhausted' -match $misRec.limitDetector.pattern) 'mistral pattern missed budget exhausted'
    Check ('billing_vibe_budget_exhausted' -match $misRec.limitDetector.pattern) 'mistral pattern missed billing_vibe_budget_exhausted'

    # Gated stderr fallback: matches when paired with a JSON-RPC error or non-zero exit, ignored on clean end_turn.
    $stderrWithErr = "[stderr] HTTP 402 billing_vibe_budget_exhausted resets $futureUtc 00:00 UTC`n[stdout] {`"jsonrpc`":`"2.0`",`"id`":3,`"error`":{`"code`":-32603,`"message`":`"Provider error`"}}"
    $stderrSig = Get-SzaSessionHostLimitSignal -LogBody $stderrWithErr -ExitCode 0
    Check ($null -ne $stderrSig -and $null -ne $stderrSig.ResetsAt) 'gated stderr fallback failed on JSON-RPC error'

    $healthyProse = @(
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"text":"Explaining 402 and billing_vibe_budget_exhausted in docs."}}}}'
        '[stdout] {"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
    ) -join "`n"
    Check (-not (Test-SzaSessionHostTurnFailed -LogBody $healthyProse)) 'healthy end_turn marked failed'
    Check ($null -eq (Get-SzaSessionHostLimitSignal -LogBody $healthyProse -ExitCode 0 -Pattern $misRec.limitDetector.pattern)) 'healthy end_turn falsely triggered limit'

    $recovered = "$gemErr`n[stdout] {`"jsonrpc`":`"2.0`",`"id`":4,`"result`":{`"stopReason`":`"end_turn`"}}"
    Check (-not (Test-SzaSessionHostTurnFailed -LogBody $recovered)) 'recovery end_turn should clear failure'
    Check ($null -eq (Get-SzaSessionHostLimitSignal -LogBody $recovered -ExitCode 0 -Pattern $gemRec.limitDetector.pattern)) 'recovery end_turn should clear limit'
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 4: Live sessionHost follower rendering for ACP updates (zero brain transcript reads)
    # ---------------------------------------------------------------------------------------------
    Case 'Step-PqPassFollower renders ACP session/update and result.stopReason without brain reads'
    $poisonDir = Join-Path $brainRoot 'conv-poison\.system_generated\logs'
    $null = [IO.Directory]::CreateDirectory($poisonDir)
    $uPoison = (@{ type = 'USER_INPUT'; created_at = [DateTime]::UtcNow.ToString('o'); content = "Repo $demoRepo ticket CANONR-1455" } | ConvertTo-Json -Compress)
    $pPoison = (@{ type = 'PLANNER_RESPONSE'; content = 'POISON_BRAIN_LINE_1455' } | ConvertTo-Json -Compress)
    [IO.File]::WriteAllText((Join-Path $poisonDir 'transcript_full.jsonl'), "$uPoison`n$pPoison`n", $utf8)

    $stub = Join-Path $scratch 'fake-output.ps1'
    $streamFile = Join-Path $scratch 'acp-stream.txt'
    Write-FakeOutputStub -Path $stub
    $env:FAKE_FILEDO_STATE = $streamFile

    $acpStream = @(
        '[stdin] {"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"s1","prompt":[{"type":"text","text":"Check ACP"}]}}'
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_thought_chunk","content":{"text":"Inspecting files"}}}}'
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"text":"Hel"}}}}'
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"text":"lo ACP"}}}}'
        ('[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"tool_call","kind":"read","title":"Read","locations":[{"path":"' + (Join-Path $demoRepo 'src/read.ps1').Replace('\', '/') + '"}]}}}')
        ('[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"tool_call","kind":"edit","title":"edit_file","rawInput":{"path":"' + (Join-Path $demoRepo 'src/edit.ps1').Replace('\', '/') + '"}}}}')
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"tool_call","kind":"execute","title":"run_command","rawInput":{"command":"git status"}}}}'
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"tool_call_update","toolCallId":"tc-9","status":"failed","rawOutput":{"error":"boom acp"}}}}'
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"plan","entries":[{"content":"Wire ACP","status":"in_progress"}]}}}'
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"usage_update","_meta":{"promptTokens":100,"completionTokens":10}}}}'
        '[stdout] {"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"config_option_update","configOptions":[{"id":"model","currentValue":"glm-5-3"}]}}}'
        '[stdout] {"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
        '[stdout] {"jsonrpc":"2.0","id":4,"result":{"stopReason":"cancelled"}}'
        '[stdout] {"jsonrpc":"2.0","id":5,"result":{"stopReason":"refusal"}}'
    ) -join "`n"
    [IO.File]::WriteAllText($streamFile, "$acpStream`n", $utf8)

    $fc = New-PqPassFollower -RepoPath $demoRepo -TicketId 'CANONR-1455' -Since ([DateTime]::UtcNow.AddMinutes(-1)) -Kind 'sessionHost' -SessionId 's1' -FileDoExe $stub -BrainRoot $brainRoot -Mode 'compact'
    $cLines = @(Step-PqPassFollower -State $fc -MaxLines 50)
    $cText = $cLines -join "`n"
    Check ($cText -notmatch 'POISON_BRAIN_LINE_1455') 'sessionHost follower read poisoned agy brain transcript'
    Check ($cLines -contains '* Message    Check ACP') "missing stdin session/prompt: $cText"
    Check ($cLines -contains '+ Think      Inspecting files') "missing thought chunk: $cText"
    Check ($cLines -contains '> Hello ACP') "missing coalesced agent_message_chunk: $cText"
    Check ($cLines -contains '.. read 1 file (read.ps1)') "missing read tool_call: $cText"
    Check ($cLines -contains '  edit  src/edit.ps1') "missing edit tool_call: $cText"
    Check ($cLines -contains '. cmd git status') "missing execute tool_call: $cText"
    Check ($cLines -contains '! boom acp') "missing failed tool_call_update fallback: $cText"
    Check ($cLines -contains '+ Step       Wire ACP') "missing plan active step: $cText"
    Check ($cText -notmatch 'usage_update|config_option_update') 'metadata updates should stay silent'
    Check ($cLines -contains '* Turn       completed') "missing end_turn: $cText"
    Check ($cLines -contains '* Turn       interrupted') "missing cancelled: $cText"
    Check ($cLines -contains '! turn refusal') "missing refusal: $cText"

    $fr = New-PqPassFollower -RepoPath $demoRepo -TicketId 'CANONR-1455' -Since ([DateTime]::UtcNow.AddMinutes(-1)) -Kind 'sessionHost' -SessionId 's1' -FileDoExe $stub -BrainRoot $brainRoot -Mode 'raw'
    $rLines = @(Step-PqPassFollower -State $fr -MaxLines 50)
    $rText = $rLines -join "`n"
    Check ($rLines -contains '* turn completed' -and $rLines -contains '* turn interrupted' -and $rLines -contains '! turn refusal') "raw stopReason mismatch: $rText"
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 5: AST parse and wiring checks on run-spec-queue.ps1 and vibe-acp-pass.ps1
    # ---------------------------------------------------------------------------------------------
    Case 'run-spec-queue.ps1 and vibe-acp-pass.ps1 AST and wiring checks'
    $runnerPath = Join-Path $batchDir 'run-spec-queue.ps1'
    $vibePath = Join-Path $harness 'portfolio/vibe-acp-pass.ps1'
    foreach ($p in @($runnerPath, $vibePath)) {
        $tok = $null; $err = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$tok, [ref]$err)
        Check ($err.Count -eq 0) "$p parse errors: $($err.Count)"
    }
    $runnerSrc = [IO.File]::ReadAllText($runnerPath, $utf8)
    $acpIdx = $runnerSrc.IndexOf('Get-AcpJsonRpcPassUsage -LogBody $logBody -Model $childModel', [StringComparison]::Ordinal)
    $gemIdx = $runnerSrc.IndexOf('Get-GeminiPassUsage -TicketId $id', [StringComparison]::Ordinal)
    Check ($acpIdx -gt 0 -and $gemIdx -gt $acpIdx) 'Get-AcpJsonRpcPassUsage must run before Get-GeminiPassUsage'
    Check ($runnerSrc.Contains('Get-MistralPassUsage -LogBody $logBody -Model $childModel')) 'Get-MistralPassUsage missing -Model $childModel'
    Check ($runnerSrc.Contains('Get-SzaSessionHostLimitSignal -LogBody $logBody -ExitCode $exitCode -Pattern $agentLimitPattern')) 'missing Get-SzaSessionHostLimitSignal wiring'

    $vibeSrc = [IO.File]::ReadAllText($vibePath, $utf8)
    Check (-not $vibeSrc.Contains('$script:limitText')) 'dead $script:limitText was not removed from vibe-acp-pass.ps1'
    Check ($vibeSrc.Contains('FILEDO-1934') -and $vibeSrc.Contains('rollback')) 'vibe-acp-pass.ps1 missing rollback retention note'
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host ''
    Write-Host "All $($script:case) test cases passed successfully." -ForegroundColor Green
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolio
    $env:FAKE_FILEDO_STATE = $savedState
    $env:FILEDO_CLI_DISABLE = $savedDisable
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
