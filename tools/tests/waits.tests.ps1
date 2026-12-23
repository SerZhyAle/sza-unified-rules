#requires -Version 7.0
<#
    Fast cases of TASK-FLOW 0.78 section 54 (CANONR-0677): the `stage` resource level, the lane line, the agent
    passed over after its own yield, the capture-time Verify line and the DO: advice. Uses a throwaway portfolio root;
    no external CLI beyond one pwsh child for the advice. Exit 0 on success, 1 on any failure.
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('waits-' + [guid]::NewGuid().ToString('N'))
$utf8 = [Text.UTF8Encoding]::new($false)
$priorRoot = $env:SZA_PORTFOLIO_ROOT
$priorStage = $env:SZA_STAGE_CONFIG
$env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'root'
$env:SZA_STAGE_CONFIG = Join-Path $scratch 'stage.json'
$null = [IO.Directory]::CreateDirectory($env:SZA_PORTFOLIO_ROOT)

. (Join-Path $harness 'batch/_pass-bookkeeping.ps1')
. (Join-Path $harness 'portfolio/lib/paths.ps1')
. (Join-Path $harness 'portfolio/lib/registry.ps1')
. (Join-Path $harness 'portfolio/lib/picker.ps1')
. (Join-Path $harness 'portfolio/lib/ledger-watch.ps1')
. (Join-Path $harness 'portfolio/lib/loop.ps1')
. (Join-Path $harness 'portfolio/lib/agents.ps1')
. (Join-Path $harness 'portfolio/lib/resources.ps1')

$script:failed = 0
function Assert-True([bool]$Condition, [string]$Case) {
    if (-not $Condition) { $script:failed++; Write-Host "FAIL $Case" -ForegroundColor Red }
    else { Write-Host "PASS $Case" }
}

try {
    # --- stage level ---
    [IO.File]::WriteAllText($env:SZA_STAGE_CONFIG, '{"stages":[{"leaseKey":"node:a"},{"leaseKey":"node:b"}]}', $utf8)
    Assert-True ((Get-PqVerifyTokens 'stage') -join ',' -ceq 'stage') 'stage takes the stage token only'
    Assert-True (@(Get-PqStageKeys).Count -eq 2) 'two stages configured'
    $script:leases = @(@{ id = 'node:a' }, @{ id = 'node:b' }, @{ id = 'node:other' })
    function Get-PqDeviceLeases { param([switch]$EmulatorOnly) return @{ ok = $true; why = $null; leases = $script:leases } }
    $reg = [pscustomobject]@{ resources = [pscustomobject]@{} }
    $r = Request-PqResources -Registry $reg -RepoKey 'demo' -TicketId 'T1' -Verify 'stage' -PassId 'p.1'
    Assert-True (-not $r.ok -and $r.resource -ceq 'stage' -and $r.heldCount -eq 2 -and $r.cap -eq 2) 'not offered while every stage is leased'
    $script:leases = @(@{ id = 'node:a' }, @{ id = 'node:other' })
    $r = Request-PqResources -Registry $reg -RepoKey 'demo' -TicketId 'T1' -Verify 'stage' -PassId 'p.1'
    Assert-True ($r.ok -and @($r.held) -join ',' -ceq 'stage') 'offered when one stage is free'
    Assert-True (@(Remove-PqResources -RepoKey 'demo' -TicketId 'T1') -join ',' -ceq 'stage') 'the token is released'

    # --- lane line ---
    $line = Get-PassLaneLine -Provider 'gemini-claude' -Model 'claude-sonnet-4-6-20260514' -RouteMax 69 -TicketGrade 50
    Assert-True ($line.Length -le 320) "lane line <= 320 (got $($line.Length))"
    Assert-True ($line -notmatch 'unprovable' -and $line -match 'RELEASE, not a yield') 'lane line: no unprovable trigger'

    # --- the pass after a yield ---
    $rows = '{"repo":"demo","ticket":"T1","agent":"codex","outcome":"self-yield"}', '{"repo":"demo","ticket":"T2","agent":"codex","outcome":"self-yield"}', '{"repo":"demo","ticket":"T2","agent":"claude","outcome":"ok"}'
    [IO.File]::WriteAllLines((Join-Path $env:SZA_PORTFOLIO_ROOT 'runs.jsonl'), [string[]]$rows, $utf8)
    Assert-True ((Get-PqYieldedAgent $env:SZA_PORTFOLIO_ROOT 'demo' 'T1') -ceq 'codex') 'last row self-yield names the agent'
    Assert-True ((Get-PqYieldedAgent $env:SZA_PORTFOLIO_ROOT 'demo' 'T2') -ceq '') 'a later row clears it'
    $two = [pscustomobject]@{ agentOrder = @('codex', 'claude'); agents = @([pscustomobject]@{ name = 'codex' }, [pscustomobject]@{ name = 'claude' }) }
    $one = [pscustomobject]@{ agentOrder = @('codex'); agents = @([pscustomobject]@{ name = 'codex' }) }
    Assert-True (Test-PqOtherAgentCanTake $two 'codex' 'medium' 50) 'another agent can take it'
    Assert-True (-not (Test-PqOtherAgentCanTake $one 'codex' 'medium' 50)) 'the only agent is not barred'

    # --- Verify line at capture ---
    . (Join-Path $harness 'lib/filedo-cli.ps1')
    $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $harness 'portfolio/spec-draft.ps1'), [ref]$null, [ref]$null)
    $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Add-DraftVerifyLine' }, $true)
    . ([scriptblock]::Create($fn.Extent.Text))
    $spec = Join-Path $scratch 'T1.md'
    [IO.File]::WriteAllText($spec, "# T1`n`n**Status:** Draft`n**Complexity:** 20 - x`n`n## 0`n", $utf8)
    Add-DraftVerifyLine $spec 'stage'
    Assert-True ([IO.File]::ReadAllText($spec).Contains("**Complexity:** 20 - x`n**Verify:** stage - set at capture`n")) 'the Verify line follows Complexity'

    # --- DO: advice ---
    $check = Join-Path $harness 'spec_catalog/check-block-note.ps1'
    $src = [IO.File]::ReadAllText($check)
    $m = [regex]::Match($src, "(?s)if \(\`$NewStatus -eq 'BlockQuestions' -and \`$note -cmatch .*?\r?\n\}")
    Assert-True $m.Success 'the advice block is present'
    $advise = [scriptblock]::Create('param($NewStatus, $note, $Id) ' + $m.Value)
    Assert-True (@(& $advise 'BlockQuestions' 'DO: run the release rebuild and capture' 'T1').Count -eq 1) 'a build DO: is advised against'
    Assert-True (@(& $advise 'BlockQuestions' 'DO: sign in to the console' 'T1').Count -eq 0) 'an account DO: is silent'
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $priorRoot
    $env:SZA_STAGE_CONFIG = $priorStage
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failed) { Write-Host "$($script:failed) failed" -ForegroundColor Red; exit 1 }
Write-Host 'all passed'
exit 0
