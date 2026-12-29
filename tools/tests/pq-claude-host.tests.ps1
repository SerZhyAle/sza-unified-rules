#requires -Version 7.0
<#
.SYNOPSIS
    Fast direct-call suite for CANONR-1454: Claude-family providers (`claude`, `claude-api`, `zai`)
    migrated onto the FileDO `claude-stream-json` session host with per-provider switch-back,
    NDJSON usage/limit/outage parity, secret-safe handling, live follower rendering, and runner audit.

.DESCRIPTION
    No real provider CLI, no real filedo host, no network. Uses a throwaway scratch folder and a fake
    .ps1 filedo stub. Cases:

      1. Shipped `claude`, `claude-api`, and `zai` records in agents.ps1: `halt: 'sessionInterrupt'`,
         default-off `sessionHost` (`enabled: false`, `profile: 'claude-pq'/'claude-api-pq'/'zai-pq'`,
         `graceSeconds: 60`), per-provider switch-back isolation, and documented `cli-settings.json`
         `claude-stream-json` profile shapes (zero hardcoded local paths, `envAllow` coverage and
         subscription API-key isolation).
      2. `Get-ClaudeStreamJsonPassUsage` parity with `Get-PassUsage` (`assistant` deduplication by
         `requestId` and `message.id`, 5m/1h `cache_creation`, `<synthetic>` skip, `session_id`,
         subagent records, `result`-only `modelUsage` and `usage` fallback, `zai` `glm-5.3` snapshot
         pricing ignoring CLI `total_cost_usd`, `$null` on empty/absent, zero transcript file reads).
      3. Spent-limit & provider-error parity (`claude` `rate_limit_event` rejected vs `allowed_warning`
         and `usage_limit_reached`; `claude-api` credit balance and workspace 400 `regain access on`;
         `zai` 429 `[1308]` with `resetOffset: '+08:00'` and exit 0; negative prose control; recovery
         on subsequent non-error turn; `Get-SzaSessionHostProviderErrorSignal` 529 outage).
      4. Secret-safe handling: `Build-SzaPassEnvironment` expands `%ANTHROPIC_CREDITS_API_KEY%` and
         `%ZAI_API_KEY%` into `Env` without putting `glm-5.3` / `https://api.z.ai/api/anthropic` /
         `3000000` into `SecretValues`; `Start-SzaSessionHostPass` passes env and redacts secrets from
         `fallbackReason`/`error`; `Wait-SzaSessionHostPass` redacts echoed secrets from `LogBody`
         and teed `$LogFile` while keeping `glm-5.3` intact.
      5. Live `console.ps1` `sessionHost` follower rendering for `claude-stream-json` (compact + raw:
         `stream_event` text_delta/thinking_delta/message_stop + dedup against `assistant` keeping
         `tool_use`, `isApiErrorMessage`, `user` tool_result error and owner message, `rate_limit_event`
         rejected with type vs `allowed_warning`, `result` success/error, `system` init/compact_boundary,
         auto-switch from `claude` without touching poison transcript, fallback to `claude` on `direct`).
      6. `run-spec-queue.ps1` AST & wiring audit: clean parse, `-not $usedSessionHost` guards around
         `Find-ChildTranscript` and direct-only Claude CLI probing/arg building, `limitResetOffset`
         wiring, `-SecretValues` passed to `Wait-SzaSessionHostPass`, and direct switch-back
         `Add-ChildSystemPrompt` preserved.
#>
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$batchDir = Join-Path $harness 'batch'
$pqLib = Join-Path $harness 'portfolio/lib'

. (Join-Path $harness 'lib/function-check.ps1')
. (Join-Path $harness 'lib/filedo-cli.ps1')
. (Join-Path $harness 'lib/filedo-session.ps1')
. (Join-Path $batchDir '_limit-hold.ps1')
. (Join-Path $batchDir '_pass-usage.ps1')
. (Join-Path $batchDir '_context-handoff.ps1')
. (Join-Path $batchDir '_session-host-pass.ps1')
. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'picker.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'occupancy.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'stop.ps1')
. (Join-Path $pqLib 'console.ps1')
. (Join-Path $pqLib 'agents.ps1')

function Find-PqProviderCli([string]$Id) { return @{ found = $true; command = 'claude'; prefix = @(); note = '' } }

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-claude-host-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
$null = [IO.Directory]::CreateDirectory($scratch)

$savedPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$savedClaudeConfigDir = $env:CLAUDE_CONFIG_DIR
$savedDisable = $env:FILEDO_CLI_DISABLE
$savedExe = $env:FILEDO_CLI_EXE
$savedStateDir = $env:FILEDO_STATE_DIR
$savedMode = $env:FAKE_FILEDO_MODE
$savedState = $env:FAKE_FILEDO_STATE
$savedCreditsKey = $env:ANTHROPIC_CREDITS_API_KEY
$savedZaiKey = $env:ZAI_API_KEY

$env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
$env:CLAUDE_CONFIG_DIR = Join-Path $scratch 'claude-config'
$env:FILEDO_CLI_DISABLE = ''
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
    return @{ calls = @(); statusPolls = 0; outputBody = ''; stopped = $false }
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
    Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; families = @([ordered]@{ name = 'session'; operations = @([ordered]@{ name = 'session start'; options = @('--profile', '--json') }, [ordered]@{ name = 'session list'; options = @('--json') }) }) }) 0
}
if ($Rest.Count -ge 2 -and $Rest[0] -ceq 'session') {
    $sub = $Rest[1]
    if ($sub -ceq 'list') {
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ hostRunning = $true; hostPid = 4242; sessions = @() } }) 0
    }
    if ($sub -ceq 'start') {
        if ($mode -ceq 'refuse-secret') {
            $leaked = ''
            for ($i = 0; $i -lt $Rest.Count - 1; $i++) {
                if ($Rest[$i] -ceq '--env' -and ($Rest[$i + 1] -like 'ANTHROPIC_API_KEY=*' -or $Rest[$i + 1] -like 'ANTHROPIC_AUTH_TOKEN=*')) {
                    $leaked = ($Rest[$i + 1] -split '=', 2)[1]
                }
            }
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; verdict = 'Refused'; exitCode = 10; reason = "env-not-allowed:$leaked"; message = "blocked token=$leaked model=glm-5.3" }) 10
        }
        $st.statusPolls = 0
        $st.stopped = $false
        SaveState $st
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ status = 'started'; session = [ordered]@{ id = 'sess-cl-1'; state = 'working'; profile = 'zai-pq'; logPath = '' } } }) 0
    }
    if ($sub -ceq 'status') {
        $st.statusPolls = [int]$st.statusPolls + 1
        SaveState $st
        $sState = if ($st.stopped) { 'ended' } elseif ($st.statusPolls -ge 2) { 'waiting_input' } else { 'working' }
        $sessObj = [ordered]@{ id = $Rest[2]; state = $sState; logPath = '' }
        if ($sState -ceq 'ended') { $sessObj.exitCode = 0; $sessObj.stopReason = 'stopped' }
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ session = $sessObj } }) 0
    }
    if ($sub -ceq 'output') {
        $offset = [long]0
        for ($i = 0; $i -lt $Rest.Count - 1; $i++) {
            if ($Rest[$i] -ceq '--offset') { $offset = [long]$Rest[$i + 1] }
        }
        $body = [string]$st.outputBody
        $bytes = $utf8.GetBytes($body)
        $total = [long]$bytes.Length
        $chunkText = ''
        $nextOffset = $offset
        if ($offset -lt $total) {
            $chunkText = $utf8.GetString($bytes, [int]$offset, [int]($total - $offset))
            $nextOffset = $total
        }
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ id = $Rest[2]; data = $chunkText; offset = $offset; nextOffset = $nextOffset; totalSize = $total; eof = $true; done = [bool]$st.stopped; state = $(if ($st.stopped) { 'ended' } else { 'working' }); logPath = '' } }) 0
    }
    if ($sub -ceq 'stop') {
        $st.stopped = $true
        SaveState $st
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ session = [ordered]@{ id = $Rest[2]; state = 'ended'; exitCode = 0; stopReason = 'stopped' } } }) 0
    }
}
Emit ([ordered]@{ schemaVersion = 1; status = 'error'; exitCode = 10; message = "unexpected: $($Rest -join ' ')" }) 10
'@
    [IO.File]::WriteAllText($Path, $code, $utf8)
}

$stub = Join-Path $scratch 'fake-filedo.ps1'
$stateFile = Join-Path $scratch 'stub-state.json'
Write-FakeFileDoStub -Path $stub
$env:FAKE_FILEDO_STATE = $stateFile

function Reset-StubState([hashtable]$Extra = @{}) {
    $st = @{ calls = @(); statusPolls = 0; outputBody = ''; stopped = $false }
    foreach ($k in $Extra.Keys) { $st[$k] = $Extra[$k] }
    [IO.File]::WriteAllText($stateFile, ($st | ConvertTo-Json -Compress -Depth 12), $utf8)
}
function Read-StubState {
    return ([IO.File]::ReadAllText($stateFile, $utf8) | ConvertFrom-Json -AsHashtable)
}

try {
    # ---------------------------------------------------------------------------------------------
    # Case 1: Shipped records, switch-back isolation, and documented cli-settings.json profiles
    # ---------------------------------------------------------------------------------------------
    Case 'shipped claude, claude-api, zai records, switch-back isolation, and documented profile shapes'
    $recs = @{}
    foreach ($pair in @(
        @{ id = 'anthropic'; name = 'claude'; profile = 'claude-pq' }
        @{ id = 'anthropic-api'; name = 'claude-api'; profile = 'claude-api-pq' }
        @{ id = 'zai'; name = 'zai'; profile = 'zai-pq' }
    )) {
        $b = New-PqProviderRecord $pair.id
        Check $b.ok "New-PqProviderRecord $($pair.id) failed: $($b.why)"
        $r = $b.record
        Check ($r.name -ceq $pair.name) "expected name $($pair.name), got $($r.name)"
        Check ($r.halt -ceq 'sessionInterrupt') "$($pair.name) halt was '$($r.halt)'"
        Check ($null -ne $r.sessionHost -and $r.sessionHost.enabled -eq $false -and $r.sessionHost.profile -ceq $pair.profile -and $r.sessionHost.graceSeconds -eq 60) "$($pair.name) sessionHost mismatch"
        Check (-not (Test-PqAgentSessionInterrupt -AgentRecord $r)) "$($pair.name) disabled host must not report sessionInterrupt"
        $recs[$pair.name] = $r
    }

    # Per-provider switch-back isolation: turning zai on leaves claude and claude-api off
    $zaiOn = ($recs['zai'] | ConvertTo-Json -Depth 8 | ConvertFrom-Json)
    $zaiOn.sessionHost.enabled = $true
    Check (Test-PqAgentSessionInterrupt -AgentRecord $zaiOn) 'enabled zai should report sessionInterrupt'
    Check (-not (Test-PqAgentSessionInterrupt -AgentRecord $recs['claude'])) 'claude must stay isolated when zai enabled'
    Check (-not (Test-PqAgentSessionInterrupt -AgentRecord $recs['claude-api'])) 'claude-api must stay isolated when zai enabled'

    # Registry validation + zai limitResetOffset forwarding
    $regDoc = [pscustomobject][ordered]@{
        schemaVersion = '1.0'; gradeScale = 100; repos = @()
        agents = @($recs['claude'], $recs['claude-api'], $recs['zai'])
        agentOrder = @('claude', 'claude-api', 'zai')
    }
    $vRes = Test-PqRegistry -Registry $regDoc
    Check $vRes.ok "registry validation failed: $(@($vRes.errors | ForEach-Object { $_.message }) -join '; ')"

    $zaiPick = @{ agent = 'zai'; record = $recs['zai']; route = (Get-PqAgentRoute $recs['zai'] 50); score = 50; template = $null }
    $zaiPassArgs = Get-PqAgentPassArgs $zaiPick 'Approved'
    $zaiJson = ConvertFrom-Json -InputObject $zaiPassArgs[$zaiPassArgs.IndexOf('-AgentJson') + 1]
    Check ($zaiJson.limitResetOffset -ceq '+08:00') "zai -AgentJson missing limitResetOffset '+08:00', got '$($zaiJson.limitResetOffset)'"
    Check ($zaiJson.env.ANTHROPIC_AUTH_TOKEN -ceq '%ZAI_API_KEY%') 'zai -AgentJson lost %ZAI_API_KEY% placeholder'

    # Documented cli-settings.json profile shapes in agents.ps1 (New-PqProviderRecord switch block)
    $agentsSrc = [IO.File]::ReadAllText((Join-Path $pqLib 'agents.ps1'), $utf8)
    $newRecSrc = $agentsSrc.Substring($agentsSrc.IndexOf('function New-PqProviderRecord'))
    $claudeBlock = [regex]::Match($newRecSrc, '(?s)''anthropic''\s*\{.*?(?=''anthropic-api'')').Value
    $claudeApiBlock = [regex]::Match($newRecSrc, '(?s)''anthropic-api''\s*\{.*?(?=''openai'')').Value
    $zaiBlock = [regex]::Match($newRecSrc, '(?s)''zai''\s*\{.*?(?=''mistral'')').Value
    foreach ($entry in @(
        @{ name = 'claude-pq'; text = $claudeBlock; must = @('"claude-pq"', '"claude-stream-json"', '<path-to-claude.exe>', 'SZA_PASS_LEASE', 'SZA_PASS_PREAMBLE', 'FORCE_PROMPT_CACHING_5M') }
        @{ name = 'claude-api-pq'; text = $claudeApiBlock; must = @('"claude-api-pq"', '"claude-stream-json"', '<path-to-claude.exe>', '"ANTHROPIC_API_KEY"', 'SZA_PASS_LEASE', 'FORCE_PROMPT_CACHING_5M') }
        @{ name = 'zai-pq'; text = $zaiBlock; must = @('"zai-pq"', '"claude-stream-json"', '<path-to-claude.exe>', '"ANTHROPIC_AUTH_TOKEN"', '"ANTHROPIC_BASE_URL"', '"API_TIMEOUT_MS"', '"ANTHROPIC_DEFAULT_OPUS_MODEL"', '"ANTHROPIC_DEFAULT_SONNET_MODEL"', '"ANTHROPIC_DEFAULT_HAIKU_MODEL"', 'SZA_PASS_LEASE') }
    )) {
        foreach ($token in $entry.must) {
            Check ($entry.text.Contains($token)) "$($entry.name) doc comment missing $token"
        }
        Check ($entry.text -notmatch '(?i)[A-Z]:\\Users\\') "$($entry.name) doc comment leaked hardcoded local path"
    }
    # Subscription claude-pq envAllow must NOT include ANTHROPIC_API_KEY or ANTHROPIC_AUTH_TOKEN
    $claudeEnvAllow = [regex]::Match($claudeBlock, '(?s)"envAllow":\s*\[(.*?)\]').Groups[1].Value
    Check ($claudeEnvAllow -notmatch 'ANTHROPIC_API_KEY|ANTHROPIC_AUTH_TOKEN') 'claude-pq envAllow must omit API keys'
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 2: Get-ClaudeStreamJsonPassUsage parity with Get-PassUsage
    # ---------------------------------------------------------------------------------------------
    Case 'Get-ClaudeStreamJsonPassUsage matches Get-PassUsage without reading transcript files'
    $snap = Read-PassPriceSnapshot
    $txLines = @(
        '{"type":"system","subtype":"init","session_id":"cl-sess-1","model":"claude-sonnet-5-5"}'
        '{"type":"assistant","requestId":"req-1","session_id":"cl-sess-1","message":{"id":"m1","model":"claude-sonnet-5-5","usage":{"input_tokens":100,"output_tokens":50,"cache_read_input_tokens":200,"cache_creation_input_tokens":300,"cache_creation":{"ephemeral_5m_input_tokens":300,"ephemeral_1h_input_tokens":0}}}}'
        '{"type":"assistant","requestId":"req-1","session_id":"cl-sess-1","message":{"id":"m1","model":"claude-sonnet-5-5","usage":{"input_tokens":100,"output_tokens":80,"cache_read_input_tokens":200,"cache_creation_input_tokens":300,"cache_creation":{"ephemeral_5m_input_tokens":300,"ephemeral_1h_input_tokens":0}}}}'
        '{"type":"assistant","requestId":"req-sub","session_id":"cl-sess-1","message":{"id":"m2","model":"claude-haiku-5-5","usage":{"input_tokens":500,"output_tokens":100,"cache_read_input_tokens":0,"cache_creation_input_tokens":50,"cache_creation":{"ephemeral_5m_input_tokens":50,"ephemeral_1h_input_tokens":0}}}}'
        '{"type":"assistant","requestId":"req-syn","session_id":"cl-sess-1","message":{"id":"ms","model":"<synthetic>","usage":{"input_tokens":9999,"output_tokens":9999}}}'
    )
    $txPath = Join-Path $scratch 'ref-transcript.jsonl'
    [IO.File]::WriteAllText($txPath, ($txLines -join "`n") + "`n", $utf8)
    $refUsage = Get-PassUsage -TranscriptPath $txPath -SessionId 'cl-sess-1' -Snapshot $snap
    $hostBody = ($txLines | ForEach-Object { "[stdout] $_" }) -join "`n"
    $streamUsage = Get-ClaudeStreamJsonPassUsage -LogBody $hostBody -Snapshot $snap
    Check ($null -ne $streamUsage) 'stream usage returned null'
    Check ($streamUsage.usage.input -eq $refUsage.usage.input -and $streamUsage.usage.output -eq $refUsage.usage.output -and $streamUsage.usage.cacheRead -eq $refUsage.usage.cacheRead -and $streamUsage.usage.cacheWrite -eq $refUsage.usage.cacheWrite) 'stream usage tokens differ from Get-PassUsage'
    Check ($streamUsage.usage.requests -eq $refUsage.usage.requests -and $streamUsage.usage.complete -eq $true) 'stream usage request count / complete mismatch'
    Check ($streamUsage.usage.session -ceq 'cl-sess-1') 'stream usage session_id mismatch'
    Check ($streamUsage.costUsd -eq $refUsage.costUsd -and $streamUsage.priceAsOf -ceq $refUsage.priceAsOf) "stream cost $($streamUsage.costUsd) != ref $($refUsage.costUsd)"

    # Fallback message.id dedup (Z.AI shape without requestId) + zai snapshot pricing ignores CLI total_cost_usd
    $zaiResultOnly = @(
        '[stdout] {"type":"system","subtype":"init","session_id":"zai-sess-9","model":"glm-5.3"}'
        '[stdout] {"type":"result","subtype":"success","is_error":false,"num_turns":3,"session_id":"zai-sess-9","total_cost_usd":99.99,"modelUsage":{"glm-5.3":{"inputTokens":10000,"outputTokens":2000,"cacheReadInputTokens":5000,"cacheCreationInputTokens":0}}}'
    ) -join "`n"
    $zaiUsage = Get-ClaudeStreamJsonPassUsage -LogBody $zaiResultOnly -Snapshot $snap
    Check ($null -ne $zaiUsage -and $zaiUsage.usage.model -ceq 'glm-5.3' -and $zaiUsage.usage.requests -eq 3 -and $zaiUsage.usage.complete -eq $false) 'zai modelUsage fallback mismatch'
    Check ($zaiUsage.usage.session -ceq 'zai-sess-9') 'zai session_id missing'
    Check ($zaiUsage.costUsd -lt 1.0 -and $zaiUsage.priceAsOf -ceq $snap.priceAsOf) "zai must price from snapshot, not total_cost_usd=99.99 (got $($zaiUsage.costUsd))"

    # Unknown non-claude model must NEVER trust CLI total_cost_usd
    $unknownNonClaude = '[stdout] {"type":"result","subtype":"success","num_turns":1,"total_cost_usd":12.34,"modelUsage":{"glm-unknown-99":{"inputTokens":1000,"outputTokens":100}}}'
    $uUnk = Get-ClaudeStreamJsonPassUsage -LogBody $unknownNonClaude -Snapshot $snap
    Check ($null -ne $uUnk -and $null -eq $uUnk.costUsd -and $null -eq $uUnk.priceAsOf) 'non-claude unknown model must leave costUsd/priceAsOf null'

    # Result.usage fallback with 5m/1h split
    $resUsageOnly = '[stdout] {"type":"result","subtype":"success","session_id":"res-1","num_turns":2,"usage":{"input_tokens":1000,"output_tokens":200,"cache_read_input_tokens":500,"cache_creation_input_tokens":100,"cache_creation":{"ephemeral_5m_input_tokens":100,"ephemeral_1h_input_tokens":0}}}'
    $uRes = Get-ClaudeStreamJsonPassUsage -LogBody $resUsageOnly -Model 'claude-sonnet-5-5' -Snapshot $snap
    Check ($null -ne $uRes -and $uRes.usage.input -eq 1000 -and $uRes.usage.cacheWrite -eq 100 -and $null -ne $uRes.costUsd -and $uRes.priceAsOf -ceq $snap.priceAsOf) 'result.usage 5m split pricing failed'

    # Empty / absent -> $null
    Check ($null -eq (Get-ClaudeStreamJsonPassUsage -LogBody "plain text`n{bad json" -Snapshot $snap)) 'absent usage must return null'
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 3: Spent-limit & provider-error parity across claude, claude-api, zai
    # ---------------------------------------------------------------------------------------------
    Case 'spent-limit and provider-error parity for claude, claude-api, and zai (+08:00)'
    # claude allowed_warning must not trigger; rejected triggers with type + reset
    $allowed = '[stdout] {"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","rateLimitType":"seven_day","resetsAt":1900001000}}'
    Check ($null -eq (Get-SzaSessionHostLimitSignal -LogBody $allowed -ExitCode 0)) 'allowed_warning falsely triggered'
    $rej = '[stdout] {"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour","resetsAt":1900002000}}'
    $sigRej = Get-SzaSessionHostLimitSignal -LogBody $rej -ExitCode 0
    Check ($null -ne $sigRej -and $sigRej.RateLimitType -ceq 'five_hour' -and $sigRej.ResetsAt -eq 1900002000) 'claude rejected rate_limit_event failed'

    $subLimit = '[stdout] {"type":"assistant","apiError":"usage_limit_reached","apiErrorStatus":429,"quotaLimits":{"resetsAt":1900003000,"rateLimitType":"seven_day"},"message":{"model":"<synthetic>","content":[{"type":"text","text":"You hit your weekly limit"}]}}'
    $sigSub = Get-SzaSessionHostLimitSignal -LogBody $subLimit -ExitCode 1
    Check ($null -ne $sigSub -and $sigSub.ResetsAt -eq 1900003000 -and $sigSub.RateLimitType -ceq 'seven_day') 'claude usage_limit_reached failed'

    # claude-api credit balance & workspace 400 limit with future UTC date
    $futureDay = [DateTimeOffset]::UtcNow.AddDays(5).ToString('yyyy-MM-dd')
    $apiLimit = "[stdout] {`"type`":`"assistant`",`"isApiErrorMessage`":true,`"apiErrorStatus`":400,`"message`":{`"model`":`"<synthetic>`",`"content`":[{`"type`":`"text`",`"text`":`"API Error: 400 You have reached your specified workspace API usage limits. You will regain access on $futureDay at 00:00 UTC.`"}]}}"
    $sigApi = Get-SzaSessionHostLimitSignal -LogBody $apiLimit -ExitCode 1 -Pattern $recs['claude-api'].limitDetector.pattern
    $expectedApiUnix = [DateTimeOffset]::Parse("${futureDay}T00:00:00Z").ToUnixTimeSeconds()
    Check ($null -ne $sigApi -and $sigApi.ResetsAt -eq $expectedApiUnix) "claude-api workspace 400 reset mismatch: $($sigApi | ConvertTo-Json -Compress)"

    $creditLow = '[stdout] {"type":"result","is_error":true,"subtype":"error_during_execution","result":"Your credit balance is too low to access the Anthropic API."}'
    $sigCredit = Get-SzaSessionHostLimitSignal -LogBody $creditLow -ExitCode 1 -Pattern $recs['claude-api'].limitDetector.pattern
    Check ($null -ne $sigCredit) 'claude-api credit balance too low missed'

    # zai 429 [1308] with +08:00 clock reset even on exit 0
    $chinaTarget = [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(8)).AddHours(3)
    $chinaStamp = $chinaTarget.ToString('yyyy-MM-dd HH:mm:ss')
    $expectedZaiUnix = [DateTimeOffset]::new([datetime]::SpecifyKind([datetime]::ParseExact($chinaStamp, 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture), [DateTimeKind]::Unspecified), [TimeSpan]::FromHours(8)).ToUnixTimeSeconds()
    $zaiLimit = "[stdout] {`"type`":`"assistant`",`"isApiErrorMessage`":true,`"apiErrorStatus`":429,`"message`":{`"model`":`"<synthetic>`",`"content`":[{`"type`":`"text`",`"text`":`"API Error: Request rejected (429) - [1308][Usage limit reached for 5 hour. Your limit will reset at $chinaStamp]`"}]}}"
    $sigZai = Get-SzaSessionHostLimitSignal -LogBody $zaiLimit -ExitCode 0 -Pattern $recs['zai'].limitDetector.pattern -ResetOffset '+08:00'
    Check ($null -ne $sigZai -and $sigZai.ResetsAt -eq $expectedZaiUnix) "zai +08:00 reset mismatch (want $expectedZaiUnix): $($sigZai | ConvertTo-Json -Compress)"

    # Negative prose control & recovery on subsequent non-error turn
    $prose = '[stdout] {"type":"assistant","message":{"model":"claude-sonnet-5-5","content":[{"type":"text","text":"Discussing [1308] usage limit reached in tests."}]}}'
    Check ($null -eq (Get-SzaSessionHostLimitSignal -LogBody $prose -ExitCode 0 -Pattern $recs['zai'].limitDetector.pattern -ResetOffset '+08:00')) 'ordinary prose falsely triggered limit'
    $recovered = "$zaiLimit`n$prose`n[stdout] {`"type`":`"result`",`"subtype`":`"success`",`"is_error`":false}"
    Check ($null -eq (Get-SzaSessionHostLimitSignal -LogBody $recovered -ExitCode 0 -Pattern $recs['zai'].limitDetector.pattern -ResetOffset '+08:00')) 'limit was not cleared by subsequent non-error turn'
    Check (-not (Test-SzaSessionHostTurnFailed -LogBody $recovered)) 'Test-SzaSessionHostTurnFailed did not clear on recovered assistant'
    Check (Test-SzaSessionHostTurnFailed -LogBody $apiLimit) 'Test-SzaSessionHostTurnFailed missed isApiErrorMessage'

    # Provider error signal (529 outage, never reads transcript)
    $outageLog = '[stdout] {"type":"assistant","apiError":"overloaded","apiErrorStatus":529,"isApiErrorMessage":true,"message":{"model":"<synthetic>","content":[{"type":"text","text":"API Error: 529 Overloaded"}]}}'
    $pe = Get-SzaSessionHostProviderErrorSignal -LogBody $outageLog -ExitCode 1
    Check ($null -ne $pe -and $pe.Error -ceq 'overloaded') "provider outage signal mismatch: $($pe | ConvertTo-Json -Compress)"
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 4: Secret-safe handling for ANTHROPIC_API_KEY and ANTHROPIC_AUTH_TOKEN
    # ---------------------------------------------------------------------------------------------
    Case 'secret-safe env expansion and redaction without redacting glm-5.3 or URLs'
    $apiSecret = 'sk-ant-credits-test-secret-9988'
    $zaiSecret = 'zai-auth-token-secret-7766'
    $env:ANTHROPIC_CREDITS_API_KEY = $apiSecret
    $env:ZAI_API_KEY = $zaiSecret

    $apiBundle = Build-SzaPassEnvironment -AgentRecord $recs['claude-api'] -TicketId 'T1'
    Check ($apiBundle.Env['ANTHROPIC_API_KEY'] -ceq $apiSecret) 'claude-api ANTHROPIC_API_KEY not expanded'
    Check ($apiBundle.SecretValues -ccontains $apiSecret) 'claude-api secret missing from SecretValues'

    $zaiBundle = Build-SzaPassEnvironment -AgentRecord $recs['zai'] -TicketId 'T2'
    Check ($zaiBundle.Env['ANTHROPIC_AUTH_TOKEN'] -ceq $zaiSecret) 'zai ANTHROPIC_AUTH_TOKEN not expanded'
    Check ($zaiBundle.Env['ANTHROPIC_BASE_URL'] -ceq 'https://api.z.ai/api/anthropic') 'zai base URL missing'
    Check ($zaiBundle.SecretValues -ccontains $zaiSecret) 'zai secret missing from SecretValues'
    Check ($zaiBundle.SecretValues -cnotcontains 'glm-5.3') 'glm-5.3 must NOT be in SecretValues'
    Check ($zaiBundle.SecretValues -cnotcontains '3000000') 'API_TIMEOUT_MS must NOT be in SecretValues'
    Check ($zaiBundle.SecretValues -cnotcontains 'https://api.z.ai/api/anthropic') 'base URL must NOT be in SecretValues'

    $zaiCfg = [pscustomobject]@{ Enabled = $true; Profile = 'zai-pq'; GraceSeconds = 60; FileDoPath = $stub }
    $env:FAKE_FILEDO_MODE = 'refuse-secret'
    Reset-StubState
    $refRes = Start-SzaSessionHostPass -SessionHostConfig $zaiCfg -RepoRoot $scratch -Prompt 'p' -TicketId 'T2' `
        -Env $zaiBundle.Env -SecretValues $zaiBundle.SecretValues
    Check (-not $refRes.ok) 'expected refuse-secret failure'
    Check ($refRes.fallbackReason -notmatch [regex]::Escape($zaiSecret) -and $refRes.error -notmatch [regex]::Escape($zaiSecret)) 'zai secret leaked in fallbackReason/error'
    Check ($refRes.error -match 'glm-5\.3') "non-secret model glm-5.3 was redacted: $($refRes.error)"

    $env:FAKE_FILEDO_MODE = 'ready'
    $echoBody = "[stdout] {`"type`":`"assistant`",`"message`":{`"model`":`"glm-5.3`",`"content`":[{`"type`":`"text`",`"text`":`"echo $zaiSecret and model glm-5.3`"}]}}`n"
    Reset-StubState @{ outputBody = $echoBody }
    $teeLog = Join-Path $scratch 'tee-zai.log'
    $waitRes = Wait-SzaSessionHostPass -SessionId 'sess-cl-1' -FileDoExe $stub -InitialState 'working' `
        -LogFile $teeLog -CaptureOutput $true -TicketId 'T2' -SecretValues $zaiBundle.SecretValues -PollIntervalMs 15
    Check ($waitRes.LogBody -notmatch [regex]::Escape($zaiSecret) -and $waitRes.LogBody -match 'glm-5\.3') "LogBody secret redaction failed: $($waitRes.LogBody)"
    $teeText = [IO.File]::ReadAllText($teeLog, $utf8)
    Check ($teeText -notmatch [regex]::Escape($zaiSecret) -and $teeText -match 'glm-5\.3') "tee logFile secret redaction failed: $teeText"
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 5: Live console.ps1 follower rendering for claude-stream-json
    # ---------------------------------------------------------------------------------------------
    Case 'console.ps1 sessionHost follower renders claude-stream-json events cleanly'
    $demoRepo = Join-Path $scratch 'repo-console'
    $null = [IO.Directory]::CreateDirectory($demoRepo)
    $streamLines = @(
        '[stdout] {"type":"system","subtype":"init","session_id":"cs-1","model":"claude-sonnet-5-5"}'
        '[stdout] {"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"Planning edit"}}}'
        '[stdout] {"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Working on "}}}'
        '[stdout] {"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"handler"}}}'
        '[stdout] {"type":"stream_event","event":{"type":"message_stop"}}'
        '[stdout] {"type":"assistant","message":{"content":[{"type":"text","text":"Working on handler"},{"type":"tool_use","name":"Read","input":{"file_path":"src/x.ps1"}}]}}'
        '[stdout] {"type":"user","sender":"owner","message":{"content":"Note from owner"}}'
        '[stdout] {"type":"user","message":{"content":[{"type":"tool_result","is_error":true,"content":"read failed"}]}}'
        '[stdout] {"type":"assistant","isApiErrorMessage":true,"apiErrorStatus":429,"message":{"model":"<synthetic>","content":[{"type":"text","text":"API Error: 429 rate limited"}]}}'
        '[stdout] {"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","rateLimitType":"seven_day"}}'
        '[stdout] {"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour"}}'
        '[stdout] {"type":"system","subtype":"compact_boundary"}'
        '[stdout] {"type":"result","subtype":"success","is_error":false}'
        '[stdout] {"type":"result","subtype":"error_during_execution","is_error":true,"errors":["boom one","boom two"]}'
    ) -join "`n"
    $streamLines += "`n"

    Reset-StubState @{ outputBody = $streamLines }
    $fc = New-PqPassFollower -RepoPath $demoRepo -TicketId 'T9' -Since ([DateTime]::UtcNow.AddMinutes(-1)) -Kind 'sessionHost' -SessionId 'sess-cl-1' -FileDoExe $stub -Mode 'compact'
    $cOut = @(Step-PqPassFollower -State $fc -MaxLines 50)
    $cJoined = $cOut -join "`n"
    Check ($cOut -contains '+ Think      Planning edit') "missing thinking_delta: $cJoined"
    Check ((@($cOut | Where-Object { $_ -ceq '> Working on handler' })).Count -eq 1) "streamed text duplicated or missing: $cJoined"
    Check ($cJoined -match 'read 1 file \(x\.ps1\)') "missing tool_use after dedup: $cJoined"
    Check ($cOut -contains '* Message    [owner] Note from owner') "missing owner message: $cJoined"
    Check ($cOut -contains '! read failed') "missing tool_result error: $cJoined"
    Check ($cOut -contains '! API Error: 429 rate limited') "missing isApiErrorMessage line: $cJoined"
    Check ($cOut -contains '! rate limit rejected (five_hour)') "missing typed rate_limit_event rejected: $cJoined"
    Check ($cJoined -notmatch 'seven_day') "allowed_warning must stay silent: $cJoined"
    Check ($cOut -contains '* Compact    context compacted') "missing compact_boundary: $cJoined"
    Check ($cOut -contains '* Turn       completed') "missing result success: $cJoined"
    Check ($cOut -contains '! boom one boom two') "missing result errors array: $cJoined"

    # Raw mode + auto-switch & fallback
    Reset-StubState @{ outputBody = $streamLines }
    $fr = New-PqPassFollower -RepoPath $demoRepo -TicketId 'T9' -Since ([DateTime]::UtcNow.AddMinutes(-1)) -Kind 'sessionHost' -SessionId 'sess-cl-1' -FileDoExe $stub -Mode 'raw'
    $rOut = @(Step-PqPassFollower -State $fr -MaxLines 50)
    Check ($rOut -contains '~ Planning edit' -and $rOut -contains '* context compacted' -and $rOut -contains '* turn completed') "raw mode mismatch: $($rOut -join '|')"

    $poisonDir = Join-Path $env:CLAUDE_CONFIG_DIR 'projects\demo'
    $null = [IO.Directory]::CreateDirectory($poisonDir)
    [IO.File]::WriteAllText((Join-Path $poisonDir 's-poison.jsonl'), '{"type":"assistant","message":{"content":[{"type":"text","text":"POISON_CLAUDE_TX"}]}}' + "`n", $utf8)
    $acHost = Join-Path $demoRepo 'temp/active-child.host.json'
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $acHost))
    [IO.File]::WriteAllText($acHost, ([ordered]@{ schema = 1; ticket = 'T9'; launchBackend = 'filedoHost'; sessionId = 'sess-cl-1'; filedoExe = $stub } | ConvertTo-Json -Compress), $utf8)
    Reset-StubState @{ outputBody = '[stdout] {"type":"result","subtype":"success","is_error":false}' + "`n" }
    $sw = New-PqPassFollower -RepoPath $demoRepo -TicketId 'T9' -Since ([DateTime]::UtcNow.AddMinutes(-1)) -Kind 'claude' -ActiveChildPath $acHost -Mode 'compact'
    $swOut = @(Step-PqPassFollower -State $sw)
    Check ($sw.kind -ceq 'sessionHost' -and ($swOut -join '|') -ceq '* Turn       completed' -and ($swOut -join '') -notmatch 'POISON_CLAUDE_TX') 'auto-switch from claude failed'

    $acDirect = Join-Path $demoRepo 'temp/active-child.direct.json'
    [IO.File]::WriteAllText($acDirect, ([ordered]@{ schema = 1; ticket = 'T9'; launchBackend = 'direct'; fallbackReason = 'host-disabled' } | ConvertTo-Json -Compress), $utf8)
    $fb = New-PqPassFollower -RepoPath $demoRepo -TicketId 'T9' -Since ([DateTime]::UtcNow.AddMinutes(-1)) -Kind 'sessionHost' -ActiveChildPath $acDirect -FallbackKind 'claude' -Mode 'compact'
    $null = @(Step-PqPassFollower -State $fb)
    Check ($fb.kind -ceq 'claude') "expected fallback to claude, got $($fb.kind)"
    Write-Host ' PASS' -ForegroundColor Green

    # ---------------------------------------------------------------------------------------------
    # Case 6: run-spec-queue.ps1 AST and wiring audit
    # ---------------------------------------------------------------------------------------------
    Case 'run-spec-queue.ps1 AST, host/direct guards, limitResetOffset, and -SecretValues wiring'
    $runnerPath = Join-Path $batchDir 'run-spec-queue.ps1'
    $tokens = $null; $errs = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$errs)
    Check (@($errs).Count -eq 0) "run-spec-queue.ps1 parse errors: $(@($errs) -join '; ')"
    $src = [IO.File]::ReadAllText($runnerPath, $utf8)
    foreach ($needle in @(
        '$agentLimitResetOffset',
        'limitResetOffset',
        '-SecretValues $passEnvBundle.SecretValues',
        'Get-SzaSessionHostLimitSignal -LogBody $logBody -ExitCode $exitCode -Pattern $agentLimitPattern -ResetOffset $agentLimitResetOffset',
        'Get-SzaSessionHostProviderErrorSignal -LogBody $logBody -ExitCode $exitCode',
        'Get-ClaudeStreamJsonPassUsage -LogBody $logBody -Model $childModel -SessionId $sessionId',
        '$snapTranscript = if (-not $usedSessionHost -and $sessionId) { Find-ChildTranscript -SessionId $sessionId } else { '''' }',
        'Add-ChildSystemPrompt -ChildArgs $childArgs -Lead $optIn -Tail $tailAsk',
        'Protect-SzaFileDoSessionText -Text $body -Secrets $passEnvBundle.SecretValues'
    )) {
        Check ($src.Contains($needle)) "run-spec-queue.ps1 missing wiring anchor: $needle"
    }
    # Confirm direct-only Claude CLI probing/arg building moved inside if (-not $usedSessionHost)
    $directIdx = $src.IndexOf('if (-not $usedSessionHost) {')
    Check ($directIdx -gt 0) 'missing if (-not $usedSessionHost) block'
    $newLeanIdx = $src.IndexOf('New-LeanPassSettings -ClaudePath $claude')
    $takesSidIdx = $src.IndexOf('Test-ChildTakesSessionId)')
    $addSysIdx = $src.IndexOf('Add-ChildSystemPrompt -ChildArgs $childArgs -Lead $optIn -Tail $tailAsk')
    Check ($newLeanIdx -gt $directIdx -and $takesSidIdx -gt $directIdx -and $addSysIdx -gt $directIdx) 'direct-only Claude probing/arg building must sit inside if (-not $usedSessionHost)'
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host ''
    Write-Host "All $($script:case) test cases passed successfully." -ForegroundColor Green
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolioRoot
    $env:CLAUDE_CONFIG_DIR = $savedClaudeConfigDir
    $env:FILEDO_CLI_DISABLE = $savedDisable
    $env:FILEDO_CLI_EXE = $savedExe
    $env:FILEDO_STATE_DIR = $savedStateDir
    $env:FAKE_FILEDO_MODE = $savedMode
    $env:FAKE_FILEDO_STATE = $savedState
    $env:ANTHROPIC_CREDITS_API_KEY = $savedCreditsKey
    $env:ZAI_API_KEY = $savedZaiKey
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
