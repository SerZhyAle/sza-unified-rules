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
    # Rows in the shape loop.ps1 writes them: `repo` and `id` (CANONR-1466).
    function New-RunRow([string]$Id, [string]$Agent, [string]$Outcome, [string]$IdField = 'id') {
        $row = [ordered]@{ run = 'R-1'; pass = "P-$Id-$Agent"; repo = 'demo'; $IdField = $Id; agent = $Agent; model = 'm'; outcome = $Outcome; finishedAt = '2026-12-29T10:00:00' }
        return ($row | ConvertTo-Json -Compress)
    }
    $runsFile = Join-Path $env:SZA_PORTFOLIO_ROOT 'runs.jsonl'
    function Get-Yielded([string]$Id) { return Get-PqYieldedAgent $env:SZA_PORTFOLIO_ROOT 'demo' $Id }
    $rows = @((New-RunRow 'T1' 'codex' 'self-yield'), (New-RunRow 'T2' 'codex' 'self-yield'), (New-RunRow 'T2' 'claude' 'ok'), (New-RunRow 'T3' 'codex' 'self-yield' 'ticket'))
    [IO.File]::WriteAllText($runsFile, ($rows -join "`n") + "`n", $utf8)
    Assert-True ((Get-Yielded 'T1') -ceq 'codex') 'last row self-yield names the agent'
    Assert-True ((Get-Yielded 'T2') -ceq '') 'a later row clears it'
    Assert-True ((Get-Yielded 'T3') -ceq 'codex') 'an old row with `ticket` is read'

    $readTo = $script:PqRunsCache.offset
    [IO.File]::AppendAllText($runsFile, (New-RunRow 'T1' 'claude' 'ok') + "`n", $utf8)
    Assert-True ((Get-Yielded 'T1') -ceq '') 'an appended row is seen'
    Assert-True ($script:PqRunsCache.offset -gt $readTo -and $script:PqRunsCache.lines.Count -eq 5) 'the appended row is added to what was read'
    [IO.File]::AppendAllText($runsFile, (New-RunRow 'T1' 'gemini' 'self-yield'), $utf8)
    Assert-True ((Get-Yielded 'T1') -ceq 'gemini') 'a row without its line break counts'
    [IO.File]::AppendAllText($runsFile, "`n" + '{"run":"R-1","repo":"demo","id":"T1","agent":"cla', $utf8)
    Assert-True ((Get-Yielded 'T1') -ceq 'gemini') 'a half-written row is not read'
    [IO.File]::AppendAllText($runsFile, 'ude","outcome":"ok"}' + "`n", $utf8)
    Assert-True ((Get-Yielded 'T1') -ceq '') 'the row is read once its line ends'

    $rewritten = @(1..12 | ForEach-Object { New-RunRow 'T4' 'codex' 'self-yield' })
    [IO.File]::WriteAllText($runsFile, ($rewritten -join "`n") + "`n", $utf8)
    Assert-True ((Get-Yielded 'T4') -ceq 'codex' -and (Get-Yielded 'T2') -ceq '' -and $script:PqRunsCache.lines.Count -eq 12) 'a longer rewrite is read from the start'
    [IO.File]::WriteAllText($runsFile, (New-RunRow 'T5' 'claude' 'self-yield') + "`n", $utf8)
    Assert-True ((Get-Yielded 'T5') -ceq 'claude' -and (Get-Yielded 'T4') -ceq '') 'a shortened file is read from the start'

    # The breaker reads the same rows: an old one and one that is no JSON are left out.
    $old = (New-RunRow 'T6' 'codex' 'ok').Replace('2026-12-29', '2026-12-01')
    [IO.File]::WriteAllText($runsFile, ((@($old, (New-RunRow 'T7' 'codex' 'ok'), (New-RunRow 'T8' 'claude' 'ok'))) -join "`n") + "`n", $utf8)
    Assert-True (@(Read-PqBreakerRows $env:SZA_PORTFOLIO_ROOT ([datetime]'2026-12-20') | ForEach-Object { $_.id }) -join ',' -ceq 'T7,T8') 'breaker rows: old ones dropped, file order kept'
    [IO.File]::AppendAllText($runsFile, "not json`n" + (New-RunRow 'T9' 'codex' 'ok') + "`n", $utf8)
    Assert-True (@(Read-PqBreakerRows $env:SZA_PORTFOLIO_ROOT | ForEach-Object { $_.id }) -join ',' -ceq 'T6,T7,T8,T9') 'breaker rows: a bad line is skipped'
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
