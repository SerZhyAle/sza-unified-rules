#requires -Version 7.0
<#
    Fast case of the transcript miner's spawn x model correlation (CANONR-0390, AI_USAGE section 3): a throwaway store
    with one main transcript (project p1) and two subagent transcripts, each with its agent-<id>.meta.json, is mined
    with --by-project. The metrics file must list each spawn type with the models of its own deduplicated requests
    (a repeated requestId counts once), keep the main session apart, and read a missing meta.json as "(no meta)".
    Starts one python process; touches only a scratch directory under the system temp directory.
    Exit 0 on success, 1 on a failed assertion.
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$miner = Join-Path (Split-Path $PSScriptRoot -Parent) 'mine-agent-transcripts.py'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('mine-tx-' + [guid]::NewGuid().ToString('N'))
$utf8 = [Text.UTF8Encoding]::new($false)
$script:failed = 0
function Assert-Equal($Actual, $Expected, [string] $Case) {
    if ("$Actual" -cne "$Expected") { $script:failed++; Write-Host "FAIL $Case - expected [$Expected], got [$Actual]" -ForegroundColor Red }
    else { Write-Host "PASS $Case" }
}
function New-Assistant([string] $RequestId, [string] $Model) {
    return (@{ type = 'assistant'; requestId = $RequestId; timestamp = '2026-12-10T10:00:00Z'
            message = @{ model = $Model; usage = @{ input_tokens = 1; output_tokens = 10; cache_read_input_tokens = 100; cache_creation_input_tokens = 0 }; content = @() } } | ConvertTo-Json -Compress -Depth 6)
}
try {
    $proj = Join-Path $scratch 'store/p1'
    $sub = Join-Path $proj 'sess1/subagents'
    $null = [IO.Directory]::CreateDirectory($sub)
    [IO.File]::WriteAllText((Join-Path $proj 'sess1.jsonl'), ((New-Assistant 'r-main-1' 'claude-opus-5-5') + "`n"), $utf8)
    # general-purpose: three records, two distinct requests (r-a repeated), opus
    [IO.File]::WriteAllText((Join-Path $sub 'agent-a1.jsonl'), (((New-Assistant 'r-a' 'claude-opus-5-5'), (New-Assistant 'r-a' 'claude-opus-5-5'), (New-Assistant 'r-b' 'claude-opus-5-5')) -join "`n") + "`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $sub 'agent-a1.meta.json'), '{"agentType":"general-purpose","modelNotNamed":true}', $utf8)
    # a pinned researcher on sonnet, model named at the call site
    [IO.File]::WriteAllText((Join-Path $sub 'agent-a2.jsonl'), ((New-Assistant 'r-c' 'claude-sonnet-5-5') + "`n"), $utf8)
    [IO.File]::WriteAllText((Join-Path $sub 'agent-a2.meta.json'), '{"agentType":"researcher","modelNotNamed":false}', $utf8)
    # no meta file
    [IO.File]::WriteAllText((Join-Path $sub 'agent-a3.jsonl'), ((New-Assistant 'r-d' 'claude-haiku-5-5') + "`n"), $utf8)

    $out = Join-Path $scratch 'out'
    $null = & python $miner --root (Join-Path $scratch 'store') --by-project --out $out 2>&1
    Assert-Equal $LASTEXITCODE 0 'miner exits 0'
    $metrics = Get-Content -LiteralPath (Join-Path $out 'transcript_metrics.json') -Raw | ConvertFrom-Json
    $rows = @($metrics.spawn_models)
    function Get-Row($Type, $Model) { return @($rows | Where-Object { $_.agentType -ceq $Type -and $_.model -ceq $Model }) }
    $gp = Get-Row 'general-purpose' 'claude-opus-5-5'
    Assert-Equal "$($gp.Count)/$($gp[0].requests)/$($gp[0].project)/$($gp[0].model_named)" '1/2/p1/inherited' 'general-purpose: two distinct requests on opus, inherited, project p1'
    $rs = Get-Row 'researcher' 'claude-sonnet-5-5'
    Assert-Equal "$($rs.Count)/$($rs[0].requests)/$($rs[0].model_named)" '1/1/named' 'researcher: one sonnet request, model named'
    $nm = Get-Row '(no meta)' 'claude-haiku-5-5'
    Assert-Equal "$($nm.Count)/$($nm[0].requests)/$($nm[0].model_named)" '1/1/no-meta' 'no meta file reads as (no meta)'
    $mn = Get-Row '(main session)' 'claude-opus-5-5'
    Assert-Equal "$($mn.Count)/$($mn[0].requests)" '1/1' 'the main session stays apart'
    Assert-Equal $metrics.tiers.nested.files 3 'tier is judged inside the project folder'
    $digest = Get-Content -LiteralPath (Join-Path $out 'transcript_digest.txt') -Raw
    Assert-Equal $digest.Contains('SPAWN TYPE x MODEL') $true 'the digest carries the correlated table'
}
finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed -gt 0) { Write-Host "$($script:failed) case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All cases passed'
exit 0
