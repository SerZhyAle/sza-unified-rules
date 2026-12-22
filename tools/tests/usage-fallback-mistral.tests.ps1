#requires -Version 7.0
<#
    Fast fixture for CANONR-0367 (TASK-FLOW 0.61): fallback requestId deduplication (Z.AI message.id and
    timestamp+model+output_tokens), multi-provider model-prices.json lookups, Get-MistralPassUsage footer
    parsing, and vibe-acp-pass.ps1 bounds/usage AST checks. Files only, no live child process.
    Exit 0 on success, 1 on a failed assertion.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $repo 'tools\harness\batch\_pass-usage.ps1')

$script:failed = 0
function Check([bool]$Condition, [string]$Name) {
    if ($Condition) { Write-Output "PASS $Name" } else { Write-Output "FAIL $Name"; $script:failed++ }
}

$work = Join-Path $repo ('temp\CANONR-0367\usage-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $work -Force
try {
    $snap = Read-PassPriceSnapshot
    Check ($null -ne $snap -and $snap.priceAsOf -match '^\d{4}-\d{2}-\d{2}$') "multi-provider snapshot loaded (priceAsOf=$($snap.priceAsOf))"

    # 1. Z.AI transcript without requestId: deduplicates by message.id, keeps max per field, complete=$false, priced.
    $zaiFile = Join-Path $work 'zai-msg.jsonl'
    $zLines = @(
        '{"type":"assistant","timestamp":"2026-12-07T01:33:41Z","message":{"id":"msg_1","model":"glm-5.3-flash","usage":{"input_tokens":100000,"output_tokens":100,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}',
        '{"type":"assistant","timestamp":"2026-12-07T01:33:41Z","message":{"id":"msg_1","model":"glm-5.3-flash","usage":{"input_tokens":100000,"output_tokens":200,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}',
        '{"type":"assistant","timestamp":"2026-12-07T01:33:42Z","message":{"id":"msg_1","model":"glm-5.3-flash","usage":{"input_tokens":100000,"output_tokens":200,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}',
        '{"type":"assistant","timestamp":"2026-12-07T01:33:45Z","message":{"id":"msg_2","model":"glm-5.3-flash","usage":{"input_tokens":0,"output_tokens":1800,"cache_read_input_tokens":100000,"cache_creation_input_tokens":0}}}'
    )
    [IO.File]::WriteAllLines($zaiFile, $zLines)
    $zu = Get-PassUsage -TranscriptPath $zaiFile -SessionId 'zai-1' -Snapshot $snap
    # glm-5.3-flash: 100k*0.15 + 2k*0.50 + 100k*0.03 = 15000 + 1000 + 3000 = 19000 / 1e6 = 0.019
    Check ($zu.usage.requests -eq 2 -and $zu.usage.input -eq 100000 -and $zu.usage.output -eq 2000 -and $zu.usage.cacheRead -eq 100000) 'Z.AI message.id dedup keeps max per field'
    Check ($zu.usage.complete -eq $false -and $zu.costUsd -eq 0.019 -and $zu.priceAsOf -eq $snap.priceAsOf) "Z.AI message.id dedup incomplete but priced (got $($zu.costUsd))"

    # 2. Transcript without requestId and without message.id: deduplicates by (timestamp, model, output_tokens).
    $tsFile = Join-Path $work 'zai-ts.jsonl'
    $tsLines = @(
        '{"type":"assistant","timestamp":"2026-12-07T02:00:00Z","message":{"model":"glm-5.3","usage":{"input_tokens":50000,"output_tokens":1000,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}',
        '{"type":"assistant","timestamp":"2026-12-07T02:00:00Z","message":{"model":"glm-5.3","usage":{"input_tokens":50000,"output_tokens":1000,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
    )
    [IO.File]::WriteAllLines($tsFile, $tsLines)
    $tu = Get-PassUsage -TranscriptPath $tsFile -SessionId 'zai-ts' -Snapshot $snap
    # glm-5.3: 50k*1.40 + 1k*4.40 = 70000 + 4400 = 74400 / 1e6 = 0.0744
    Check ($tu.usage.requests -eq 1 -and $tu.usage.input -eq 50000 -and $tu.usage.output -eq 1000 -and $tu.usage.complete -eq $false) 'timestamp fallback dedup'
    Check ($tu.costUsd -eq 0.0744 -and $tu.priceAsOf -eq $snap.priceAsOf) "timestamp fallback priced (got $($tu.costUsd))"

    # 3. Record missing requestId, message.id, and timestamp: skipped and leaves costUsd/priceAsOf null.
    $dropFile = Join-Path $work 'dropped.jsonl'
    [IO.File]::WriteAllLines($dropFile, @(
        '{"type":"assistant","message":{"id":"msg_ok","model":"glm-5.3","usage":{"input_tokens":1000,"output_tokens":10,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}',
        '{"type":"assistant","message":{"model":"glm-5.3","usage":{"input_tokens":999,"output_tokens":99,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
    ))
    $du = Get-PassUsage -TranscriptPath $dropFile -SessionId 'drop-1' -Snapshot $snap
    Check ($du.usage.requests -eq 1 -and $du.usage.complete -eq $false -and $null -eq $du.costUsd -and $null -eq $du.priceAsOf) 'dropped unattributable record leaves cost absent'

    # 4. Multi-provider model-prices.json lookups.
    Check ((Get-PassModelRates $snap 'claude-opus-5-5-20261101').input -eq 4) 'Claude opus lookup'
    Check ((Get-PassModelRates $snap 'claude-opus-5-6-20261221').input -eq 4 -and (Get-PassModelRates $snap 'claude-opus-5-6-20261221').cacheRead -eq 0.20) 'Claude opus 5.6 lookup'
    Check ((Get-PassModelRates $snap 'claude-sonnet-5-6-20261221').input -eq 2 -and (Get-PassModelRates $snap 'claude-sonnet-5-6-20261221').cacheRead -eq 0.10) 'Claude sonnet 5.6 lookup'
    Check ((Get-PassModelRates $snap 'claude-haiku-5-5').long.input -eq 0.50) 'Claude haiku long-prompt lookup'
    Check ((Get-PassModelRates $snap 'gpt-6.2-sol').output -eq 10) 'Codex gpt-6.2-sol lookup'
    Check ((Get-PassModelRates $snap 'gpt-6.1-terra').cacheRead -eq 0.05) 'Codex gpt-6.1-terra lookup'
    Check ((Get-PassModelRates $snap 'gpt-6-luna').input -eq 0.10) 'Codex gpt-6-luna lookup'
    Check ((Get-PassModelRates $snap 'gemini-4-neon-high').output -eq 15) 'Gemini neon prefix lookup'
    Check ((Get-PassModelRates $snap 'gemini-4-hydrogen-low').input -eq 1.50) 'Gemini hydrogen prefix lookup'
    Check ((Get-PassModelRates $snap 'gemini-helium-high').output -eq 7.50) 'Gemini helium prefix lookup'
    Check ((Get-PassModelRates $snap 'gemini-4-carbon-high').input -eq 4) 'Gemini carbon prefix lookup'
    Check ((Get-PassModelRates $snap 'glm-5.3-flash').input -eq 0.15) 'GLM-5.3-flash longest prefix beats glm-5.3'
    Check ((Get-PassModelRates $snap 'glm-5.3').input -eq 1.40) 'GLM-5.3 lookup'
    Check ((Get-PassModelRates $snap 'glm-5-3').output -eq 4.40) 'Mistral glm-5-3 lookup'
    Check ($null -eq (Get-PassModelRates $snap 'unknown-model-x')) 'unknown model returns null'

    # 5. Get-MistralPassUsage footer parser.
    $mLog = "some output`n[vibe] session ses-42 in P:\x`n[vibe] USAGE {""session"":""ses-42"",""model"":""glm-5-3"",""input"":50000,""output"":1000,""cacheRead"":100000,""cacheWrite"":0,""requests"":4}`n[vibe] stopReason end_turn`n"
    $mu = Get-MistralPassUsage -LogBody $mLog -Snapshot $snap
    # glm-5-3: 50k*1.40 + 1k*4.40 + 100k*0.26 = 70000 + 4400 + 26000 = 100400 / 1e6 = 0.1004
    Check ($null -ne $mu -and $mu.usage.session -eq 'ses-42' -and $mu.usage.model -eq 'glm-5-3' -and $mu.usage.requests -eq 4 -and $mu.usage.complete -eq $false) 'Mistral ACP usage parsed'
    Check ($mu.costUsd -eq 0.1004 -and $mu.priceAsOf -eq $snap.priceAsOf) "Mistral ACP usage priced (got $($mu.costUsd))"
    Check ($null -eq (Get-MistralPassUsage -LogBody 'no footer here' -Snapshot $snap)) 'absent Mistral footer returns null'
    Check ($null -eq (Get-MistralPassUsage -LogBody '[vibe] USAGE {"session":"s","model":"glm-5-3","input":0,"output":0,"cacheRead":0,"cacheWrite":0,"requests":0}' -Snapshot $snap)) 'all-zero Mistral footer returns null'

    # 6. vibe-acp-pass.ps1 AST & contract check.
    $vibePath = Join-Path $repo 'tools\harness\portfolio\vibe-acp-pass.ps1'
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($vibePath, [ref]$tokens, [ref]$errors)
    Check ($errors.Count -eq 0) "vibe-acp-pass.ps1 parses without errors (got $($errors.Count))"
    $params = @{}
    foreach ($p in $ast.ParamBlock.Parameters) {
        if ($null -ne $p.DefaultValue) { $params[$p.Name.VariablePath.UserPath] = $p.DefaultValue.Extent.Text }
    }
    Check ($params['IdleMinutes'] -eq '10') "vibe-acp-pass.ps1 default IdleMinutes=10 (got $($params['IdleMinutes']))"
    Check ($params['MaxMinutes'] -eq '35') "vibe-acp-pass.ps1 default MaxMinutes=35 (got $($params['MaxMinutes']))"
    $vibeText = [IO.File]::ReadAllText($vibePath)
    Check ($vibeText.Contains('usage_update') -and $vibeText.Contains('Write-AcpUsageFooter') -and $vibeText.Contains('[vibe] USAGE ')) 'vibe-acp-pass.ps1 captures ACP usage'
    Check ($vibeText.Contains('OperationCanceledException') -and $vibeText.Contains('$exit = 5')) 'vibe-acp-pass.ps1 enforces MaxMinutes cap with exit 5'
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failed -gt 0) { Write-Output "usage-fallback-mistral: FAIL ($script:failed)"; exit 1 }
Write-Output 'usage-fallback-mistral: PASS'
exit 0
