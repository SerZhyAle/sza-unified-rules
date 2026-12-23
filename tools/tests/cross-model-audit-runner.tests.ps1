#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for CANONR-0623 (TASK-FLOW 0.74 section 50 items D-E and EVENTS.md section 25): read-only
    cross-model audit prompt injection, stamp verification, read-only guard, Resolve-RunOutcome verdict
    classification, runner wiring, neutrality across idle/thrash/rater, and PQShell PortfolioState.vb parity.
    Cases:
      1. Get-CrossAuditLine and Add-CrossAuditPrompt (single-line contract fields, plain vs slash prompt safety, composition with lane line).
      2. Test-CrossAuditPassStamp (matching author/reviewer, same-provider stronger tier, self-stamp rejection, heading/fence/BOM/CRLF/date guards).
      3. Test-CrossAuditReadOnlyClean and Get-GitDirtyPaths (result.json spec/relocated/ledger/other/traversal/invalid, git net-new delta, prefix boundary, concurrent skip, real git rename).
      4. run-spec-queue.ps1 Resolve-RunOutcome -CrossAudit (pass, Implemented->Verified, bounce, readOnlyViolation refusal, unstamped no-progress, non-zero child-failed, precedence).
      5. run-spec-queue.ps1 AST/wiring and Get-IsConcurrentRepo (5 env vars, system prompt composition preserving lane/split literal, pre-bookkeeping guard, self-yield suppression, $processed exclusion).
      6. Neutrality walks in _idle-runs.ps1, offer-limit.ps1, and rater.ps1 for cross-audit-pass and cross-audit-bounce.
      7. PortfolioState.vb parity (IdleNeutralOutcomes and ClassifyPassOutcome before moved/ok check).
    Touches only a throwaway scratch directory under %TEMP%. Exit 0 on success, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$runnerPath = Join-Path $harness 'batch/run-spec-queue.ps1'
$utf8 = [Text.UTF8Encoding]::new($false)
$utf8Bom = [Text.UTF8Encoding]::new($true)

. (Join-Path $harness 'batch/_pass-bookkeeping.ps1')
. (Join-Path $harness 'batch/_idle-runs.ps1')
. (Join-Path $harness 'portfolio/lib/paths.ps1')
. (Join-Path $harness 'portfolio/lib/events.ps1')
. (Join-Path $harness 'portfolio/lib/registry.ps1')
. (Join-Path $harness 'portfolio/lib/picker.ps1')
. (Join-Path $harness 'portfolio/lib/offer-limit.ps1')
. (Join-Path $harness 'portfolio/lib/rater.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Reason) { if (-not $Condition) { throw $Reason } }
function Assert-Eq($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected [$Expected], got [$Actual]" }
}
function Test-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    } catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('cross-model-audit-runner-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

$savedProjectRoot = $env:SZA_PROJECT_ROOT
$savedProfilePath = $env:SZA_PROFILE_PATH
$savedPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$savedConcurrent = $env:SZA_PQ_CONCURRENT

try {
    # ---------------------------------------------------------------------------------------------
    # CASE 1: Prompt injection helpers
    # ---------------------------------------------------------------------------------------------
    Test-Case '1. Get-CrossAuditLine and Add-CrossAuditPrompt respect prompt-form safety and compose with lane line' {
        $line = Get-CrossAuditLine -TicketId 'T0042' -ImplAgent 'codex' -ImplModel 'gpt-5' -Trigger 'checkFreeImplemented' -Bounce 1
        Assert-That ($line -notmatch '[\r\n]') 'cross-audit line must be single-line'
        Assert-That ($line.Contains('T0042')) 'line names ticket id'
        Assert-That ($line.Contains('author: codex/gpt-5')) 'line names implementing agent/model'
        Assert-That ($line.Contains('trigger: checkFreeImplemented') -and $line.Contains('bounce: 1')) 'line names trigger and bounce counter'
        Assert-That ($line.Contains('edit ONLY the spec file') -and $line.Contains('update.ps1') -and $line.Contains('no source, test, or config edits')) 'line states read-only code rule'
        Assert-That ($line.Contains('**Cross-audit:** PASS | reviewer: <agent>/<model> | author: codex/gpt-5 | date: <yy-MM-dd>')) 'line gives exact PASS stamp format'
        Assert-That ($line.Contains('Implemented -> Verified') -and $line.Contains('RELEASE')) 'line covers Implemented -> Verified rule'
        Assert-That ($line.Contains('never style nitpicks') -and $line.Contains('Partial|Broken') -and $line.Contains('### Cross-model audit (<agent>/<model>, <yy-MM-dd>)')) 'line covers defect bounce-back rules'

        $defLine = Get-CrossAuditLine -Bounce -3
        Assert-That ($defLine.Contains('author: unknown/unknown') -and $defLine.Contains('trigger: grade') -and $defLine.Contains('bounce: 0')) 'defaults and negative bounce clamp'

        $laneLine = Get-PassLaneLine -Provider 'claude' -Model 'opus' -RouteMax 100 -TicketGrade 70
        $plain = 'You have no slash commands. Open skills/spec-to-audit/SKILL.md and follow it for T0042.'
        $composed = Add-CrossAuditPrompt -Prompt (Add-PassLanePrompt -Prompt $plain -Line $laneLine) -Line $line
        Assert-Eq $composed "$plain $laneLine $line" 'plain prompt composes lane line and cross-audit line'

        foreach ($slash in @('/sza:spec-to-audit T0042', '/spec-all T0042', '  /sza:spec-all T0042')) {
            Assert-Eq (Add-CrossAuditPrompt -Prompt $slash -Line $line) $slash "slash prompt untouched [$slash]"
        }
        Assert-Eq (Add-CrossAuditPrompt -Prompt $plain -Line '') $plain 'empty line leaves prompt unchanged'
        Assert-Eq (Add-CrossAuditPrompt -Prompt '' -Line $line) $line 'empty prompt becomes line'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 2: Test-CrossAuditPassStamp
    # ---------------------------------------------------------------------------------------------
    Test-Case '2. Test-CrossAuditPassStamp validates matching stamps inside ## Last Audit and rejects invalid/self/fenced stamps' {
        $validSpec = @(
            '# T0042'
            '## 0. Request'
            'body'
            '## Last Audit'
            '**Date:** 26-12-21 04:00 | **Mode:** static | **Outcome:** Verified'
            '**Cross-audit:** PASS | reviewer: claude/opus | author: codex/gpt-5 | date: 26-12-21'
        )
        Assert-That (Test-CrossAuditPassStamp -SpecLines $validSpec -ImplAgent 'codex' -ImplModel 'gpt-5' -ReviewerAgent 'claude' -ReviewerModel 'opus') 'valid matching stamp'
        Assert-That (Test-CrossAuditPassStamp -SpecLines $validSpec -ImplAgent 'CODEX' -ImplModel 'GPT-5' -ReviewerAgent 'CLAUDE') 'case-insensitive author and reviewer-agent match'
        Assert-That (-not (Test-CrossAuditPassStamp -SpecLines $validSpec -ImplAgent 'gemini' -ImplModel 'gpt-5')) 'mismatched implAgent rejected'
        Assert-That (-not (Test-CrossAuditPassStamp -SpecLines $validSpec -ImplAgent 'codex' -ImplModel 'gpt-4')) 'mismatched implModel rejected'
        Assert-That (-not (Test-CrossAuditPassStamp -SpecLines $validSpec -ImplAgent 'codex' -ImplModel 'gpt-5' -ReviewerAgent 'gemini')) 'mismatched reviewerAgent rejected'
        Assert-That (-not (Test-CrossAuditPassStamp -SpecLines $validSpec -ImplAgent 'codex' -ImplModel 'gpt-5' -ReviewerAgent 'claude' -ReviewerModel 'sonnet')) 'mismatched reviewerModel rejected'

        # Bullet-prefixed inside numbered Last Audit subsection with UTF-8 BOM + CRLF
        $bomSpecPath = Join-Path $scratch 'stamp-bom.md'
        $bomText = "# T0042`r`n## 6. Last Audit`r`n### Cross-model audit (claude/opus, 26-12-21)`r`n- **Cross-audit:** PASS | reviewer: claude/opus | author: claude/sonnet | date: 26-12-21`r`n## 7. Notes`r`nend`r`n"
        [IO.File]::WriteAllText($bomSpecPath, $bomText, $utf8Bom)
        Assert-That (Test-CrossAuditPassStamp -SpecPath $bomSpecPath -ImplAgent 'claude' -ImplModel 'sonnet' -ReviewerAgent 'claude') 'same-provider stronger tier allowed with BOM+CRLF+bullet+numbered heading'

        # Rejected cases
        $selfStamp = @('## Last Audit', '**Cross-audit:** PASS | reviewer: claude/sonnet | author: claude/sonnet | date: 26-12-21')
        Assert-That (-not (Test-CrossAuditPassStamp -SpecLines $selfStamp -ImplAgent 'claude' -ImplModel 'sonnet')) 'exact self-stamp rejected'

        $outside = @('## 0. Request', '**Cross-audit:** PASS | reviewer: claude/opus | author: codex/gpt-5 | date: 26-12-21', '## Last Audit', 'No stamp here.')
        Assert-That (-not (Test-CrossAuditPassStamp -SpecLines $outside -ImplAgent 'codex' -ImplModel 'gpt-5')) 'stamp outside ## Last Audit rejected'

        $fenced = @('## Last Audit', '```markdown', '**Cross-audit:** PASS | reviewer: claude/opus | author: codex/gpt-5 | date: 26-12-21', '```')
        Assert-That (-not (Test-CrossAuditPassStamp -SpecLines $fenced -ImplAgent 'codex' -ImplModel 'gpt-5')) 'fenced stamp rejected'

        $tildeFenced = @('## Last Audit', '~~~', '**Cross-audit:** PASS | reviewer: claude/opus | author: codex/gpt-5 | date: 26-12-21', '~~~')
        Assert-That (-not (Test-CrossAuditPassStamp -SpecLines $tildeFenced -ImplAgent 'codex' -ImplModel 'gpt-5')) 'tilde-fenced stamp rejected'

        $badVerdict = @('## Last Audit', '**Cross-audit:** FAIL | reviewer: claude/opus | author: codex/gpt-5 | date: 26-12-21')
        Assert-That (-not (Test-CrossAuditPassStamp -SpecLines $badVerdict)) 'FAIL verdict rejected'

        $badDate = @('## Last Audit', '**Cross-audit:** PASS | reviewer: claude/opus | author: codex/gpt-5 | date: 2026-12-21')
        Assert-That (-not (Test-CrossAuditPassStamp -SpecLines $badDate)) '4-digit year date rejected'

        Assert-That (-not (Test-CrossAuditPassStamp -SpecPath (Join-Path $scratch 'absent.md'))) 'missing file returns false'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 3: Test-CrossAuditReadOnlyClean and Get-GitDirtyPaths
    # ---------------------------------------------------------------------------------------------
    Test-Case '3. Test-CrossAuditReadOnlyClean checks result.json and net-new git-dirty paths (plus real git rename)' {
        $allowed = @('PLAN/spec-catalog.jsonl', 'PLAN/RELEASE_QUEUE.md')
        $ownSpec = 'PLAN/T0042_demo.md'

        # Clean: empty result, relocated own spec, ledger, pre-existing dirty file
        $rClean = Test-CrossAuditReadOnlyClean -ResultFiles @('PLAN/DONE/T0042_demo.md', 'PLAN/spec-catalog.jsonl') `
            -GitDirtyBefore @('src/preexisting.cs') `
            -GitDirtyAfter @('src/preexisting.cs', 'PLAN/DONE/T0042_demo.md', 'PLAN/archive/T0042_demo.md', 'PLAN/spec-catalog.jsonl') `
            -Concurrent:$false -SpecFile $ownSpec -SpecsDir 'PLAN' -SpecArchiveDir 'PLAN/archive' -AllowedFiles $allowed
        Assert-That $rClean.Clean "expected clean, got: $($rClean.Reason)"

        # result.json non-spec path rejected even when Concurrent = $true
        $rResFail = Test-CrossAuditReadOnlyClean -ResultFiles @('tools/harness/batch/run-spec-queue.ps1') `
            -Concurrent:$true -SpecFile $ownSpec -SpecsDir 'PLAN' -SpecArchiveDir 'PLAN/archive' -AllowedFiles $allowed
        Assert-That (-not $rResFail.Clean -and $rResFail.Reason.Contains('readOnlyViolation') -and $rResFail.Violations -contains 'result.json:tools/harness/batch/run-spec-queue.ps1') 'result.json source path rejected even when concurrent'

        # result.json other ticket spec and traversal rejected
        $rOther = Test-CrossAuditReadOnlyClean -ResultFiles @('PLAN/T0099_other.md', '../escape.md') `
            -Concurrent:$true -SpecFile $ownSpec -SpecsDir 'PLAN' -SpecArchiveDir 'PLAN/archive' -AllowedFiles $allowed
        Assert-That (-not $rOther.Clean -and $rOther.Violations.Count -eq 2) 'other spec and traversal rejected in result.json'

        # Malformed result.json fails closed
        $badResultPath = Join-Path $scratch 'bad-result.json'
        [IO.File]::WriteAllText($badResultPath, '{"summary":"ok","files":"not-an-array"}', $utf8)
        $rBadJson = Test-CrossAuditReadOnlyClean -ResultPath $badResultPath -SpecFile $ownSpec -SpecsDir 'PLAN' -SpecArchiveDir 'PLAN/archive' -AllowedFiles $allowed
        Assert-That (-not $rBadJson.Clean -and $rBadJson.Violations -contains 'result.json:<invalid>') 'malformed result.json fails closed'

        # Valid result.json file with empty files array passes
        $goodResultPath = Join-Path $scratch 'good-result.json'
        [IO.File]::WriteAllText($goodResultPath, '{"summary":"clean audit","files":[]}', $utf8)
        $rGoodJson = Test-CrossAuditReadOnlyClean -ResultPath $goodResultPath -SpecFile $ownSpec -SpecsDir 'PLAN' -SpecArchiveDir 'PLAN/archive' -AllowedFiles $allowed
        Assert-That $rGoodJson.Clean 'valid empty result.json passes'

        # Git net-new dirty path outside specsDir (including prefix trap PLANNING/) rejected when non-concurrent, skipped when concurrent
        $rGitFail = Test-CrossAuditReadOnlyClean -ResultFiles @() `
            -GitDirtyBefore @('src/old.cs') -GitDirtyAfter @('src/old.cs', 'src/new.cs', 'PLANNING/evil.ps1') `
            -Concurrent:$false -SpecFile $ownSpec -SpecsDir 'PLAN' -SpecArchiveDir 'PLAN/archive' -AllowedFiles $allowed
        Assert-That (-not $rGitFail.Clean -and $rGitFail.Violations -contains 'git:src/new.cs' -and $rGitFail.Violations -contains 'git:PLANNING/evil.ps1') 'non-concurrent git delta catches src/new.cs and PLANNING/ prefix trap'

        $rGitSkip = Test-CrossAuditReadOnlyClean -ResultFiles @() `
            -GitDirtyBefore @('src/old.cs') -GitDirtyAfter @('src/old.cs', 'src/new.cs') `
            -Concurrent:$true -SpecFile $ownSpec -SpecsDir 'PLAN' -SpecArchiveDir 'PLAN/archive' -AllowedFiles $allowed
        Assert-That $rGitSkip.Clean 'concurrent skips git delta check'

        # Real git repo rename + untracked + non-git fallback
        $nonGit = Join-Path $scratch 'no-git'
        $null = [IO.Directory]::CreateDirectory($nonGit)
        Assert-Eq @(Get-GitDirtyPaths -RepoRoot $nonGit).Count 0 'non-git directory returns empty'

        $gitDir = Join-Path $scratch 'git-repo'
        $null = [IO.Directory]::CreateDirectory((Join-Path $gitDir 'src'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $gitDir 'PLAN'))
        [IO.File]::WriteAllText((Join-Path $gitDir 'src/move-me.txt'), "hello`n", $utf8)
        & git -C $gitDir init -q
        & git -C $gitDir config user.email 'test@example.invalid'
        & git -C $gitDir config user.name 'test'
        & git -C $gitDir add -A
        & git -C $gitDir commit -q -m 'init'
        & git -C $gitDir mv 'src/move-me.txt' 'PLAN/moved.md'
        [IO.File]::WriteAllText((Join-Path $gitDir 'src/extra.txt'), "new`n", $utf8)
        $dirty = @(Get-GitDirtyPaths -RepoRoot $gitDir)
        Assert-That ($dirty -contains 'PLAN/moved.md' -and $dirty -contains 'src/move-me.txt' -and $dirty -contains 'src/extra.txt') "git dirty paths missing expected entries: $($dirty -join ', ')"
        $rRename = Test-CrossAuditReadOnlyClean -GitDirtyBefore @() -GitDirtyAfter $dirty -Concurrent:$false -SpecsDir 'PLAN' -SpecArchiveDir 'PLAN/archive'
        Assert-That (-not $rRename.Clean -and $rRename.Violations -contains 'git:src/move-me.txt' -and $rRename.Violations -contains 'git:src/extra.txt') 'rename out of src/ into PLAN/ caught as read-only violation'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 4: Resolve-RunOutcome -CrossAudit
    # ---------------------------------------------------------------------------------------------
    $tokens = $null; $errors = $null
    . (Join-Path $harness 'lib/filedo-cli.ps1')
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$errors)
    Assert-That ($errors.Count -eq 0) "run-spec-queue.ps1 parse errors: $($errors.Count)"
    foreach ($fnName in @('Resolve-RunOutcome', 'Get-IsConcurrentRepo')) {
        $fnAst = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName }, $false)
        Assert-That ($null -ne $fnAst) "missing function $fnName in run-spec-queue.ps1"
        . ([scriptblock]::Create($fnAst.Extent.Text))
    }

    Test-Case '4. Resolve-RunOutcome classifies cross-audit-pass, cross-audit-bounce, readOnlyViolation, and precedence' {
        $vPassStamp = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Implemented' -StatusAfter 'Implemented' -ElapsedSeconds 40 -CrossAudit -CrossAuditPass $true
        Assert-That ($vPassStamp.Outcome -ceq 'cross-audit-pass' -and -not $vPassStamp.Moved) 'stamped Implemented -> Implemented'

        $vPassBlock = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'BlockNeedUserTest' -StatusAfter 'BlockNeedUserTest' -ElapsedSeconds 40 -CrossAudit -CrossAuditPass $true
        Assert-That ($vPassBlock.Outcome -ceq 'cross-audit-pass') 'stamped BlockNeedUserTest'

        $vPassMove = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Implemented' -StatusAfter 'Verified' -ElapsedSeconds 40 -CrossAudit
        Assert-That ($vPassMove.Outcome -ceq 'cross-audit-pass' -and $vPassMove.Moved) 'clean Implemented -> Verified without explicit flag'

        $vBounce = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Implemented' -StatusAfter 'Partial' -ElapsedSeconds 40 -CrossAudit -CrossAuditBounce $true
        Assert-That ($vBounce.Outcome -ceq 'cross-audit-bounce' -and $vBounce.Moved) 'Implemented -> Partial bounce'

        $vBounceBroken = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Verified' -StatusAfter 'Broken' -ElapsedSeconds 40 -CrossAudit -CrossAuditBounce $true
        Assert-That ($vBounceBroken.Outcome -ceq 'cross-audit-bounce' -and $vBounceBroken.Moved) 'Verified -> Broken bounce'

        $vUnmovedBounce = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Partial' -StatusAfter 'Partial' -ElapsedSeconds 200 -CrossAudit -CrossAuditBounce $true
        Assert-Eq $vUnmovedBounce.Outcome 'no-progress' 'unmoved Partial cannot classify as cross-audit-bounce'

        # Read-only violation refuses cross-audit-pass and cross-audit-bounce and beats non-zero exit
        $vRoPass = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Implemented' -StatusAfter 'Verified' -ElapsedSeconds 40 -CrossAudit -CrossAuditPass $true -CrossAuditReadOnlyViolation $true
        Assert-Eq $vRoPass.Outcome 'readOnlyViolation' 'RO violation refuses cross-audit-pass'
        $vRoBounce = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Implemented' -StatusAfter 'Partial' -ElapsedSeconds 40 -CrossAudit -CrossAuditBounce $true -CrossAuditReadOnlyViolation $true
        Assert-Eq $vRoBounce.Outcome 'readOnlyViolation' 'RO violation refuses cross-audit-bounce'
        $vRoNz = Resolve-RunOutcome -Outcome 'ok' -ExitCode 1 -StatusBefore 'Implemented' -StatusAfter 'Verified' -ElapsedSeconds 40 -CrossAudit -CrossAuditReadOnlyViolation $true
        Assert-Eq $vRoNz.Outcome 'readOnlyViolation' 'RO violation beats non-zero exit'

        # Unstamped exit 0, non-zero exit, null exit
        $vUnstamped = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Implemented' -StatusAfter 'Implemented' -ElapsedSeconds 300 -CrossAudit
        Assert-Eq $vUnstamped.Outcome 'no-progress' 'unstamped long exit-0 pass becomes no-progress'
        $vNz = Resolve-RunOutcome -Outcome 'ok' -ExitCode 1 -StatusBefore 'Implemented' -StatusAfter 'Verified' -ElapsedSeconds 40 -CrossAudit -CrossAuditPass $true
        Assert-Eq $vNz.Outcome 'child-failed' 'non-zero cross-audit exit becomes child-failed even on Verified'
        $vNull = Resolve-RunOutcome -Outcome 'ok' -ExitCode $null -StatusBefore 'Implemented' -StatusAfter 'Verified' -ElapsedSeconds 40 -CrossAudit -CrossAuditPass $true
        Assert-Eq $vNull.Outcome 'no-progress' 'null exit cannot become cross-audit-pass'

        # Higher-precedence outcomes win
        foreach ($higher in @('timeout', 'ceiling-hit', 'idle-stall', 'claim-lost', 'launch-failed', 'status-drift')) {
            $vh = Resolve-RunOutcome -Outcome $higher -ExitCode 0 -StatusBefore 'Implemented' -StatusAfter 'Verified' -ElapsedSeconds 40 -CrossAudit -CrossAuditPass $true
            Assert-Eq $vh.Outcome $higher "higher-precedence $higher wins"
        }
        Assert-Eq (Resolve-RunOutcome -Outcome 'ok' -ExitCode 1 -StatusBefore 'Implemented' -StatusAfter 'Verified' -ElapsedSeconds 40 -LimitHit -CrossAudit).Outcome 'limit-hit' 'LimitHit wins'
        Assert-Eq (Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Implemented' -StatusAfter 'Verified' -ElapsedSeconds 40 -ProviderErrorHit -CrossAudit).Outcome 'provider-error' 'ProviderErrorHit wins'

        # Non-cross-audit regression guard
        Assert-Eq (Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Implemented' -StatusAfter 'Verified' -ElapsedSeconds 40).Outcome 'ok' 'non-cross-audit Implemented -> Verified stays ok'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 5: Runner wiring and Get-IsConcurrentRepo
    # ---------------------------------------------------------------------------------------------
    Test-Case '5. run-spec-queue.ps1 wires env vars, prompt composition, read-only guard, and Get-IsConcurrentRepo' {
        $runnerText = [IO.File]::ReadAllText($runnerPath, $utf8)
        foreach ($var in @('SZA_PQ_CROSS_AUDIT', 'SZA_PQ_IMPL_AGENT', 'SZA_PQ_IMPL_MODEL', 'SZA_PQ_CROSS_AUDIT_TRIGGER', 'SZA_PQ_CROSS_AUDIT_BOUNCE')) {
            Assert-That ($runnerText.Contains("`$env:$var")) "runner must read $var"
        }
        Assert-That ($runnerText.Contains('Add-CrossAuditPrompt -Prompt $prompt -Line $crossAuditLine')) 'runner must append cross-audit line for plain/file prompts'
        Assert-That ($runnerText.Contains('@($gradeAsk, $splitAsk, $laneAsk, $finalAsk)')) 'runner must keep lane/split tail literal intact'
        Assert-That ($runnerText.Contains('if ($crossAuditAsk) { $tailAsk = @($crossAuditAsk, $tailAsk)')) 'runner must compose $crossAuditAsk into $tailAsk'
        Assert-That ($runnerText.Contains('if (-not $crossAudit -and $null -ne $exitCode')) 'runner must suppress $selfYield during cross-audit'
        Assert-That ($runnerText.Contains("if (`$outcome -ne 'self-yield' -and `$outcome -notin @('cross-audit-pass', 'cross-audit-bounce')")) 'runner must exclude self-yield and cross-audit outcomes from $processed'
        $roPos = $runnerText.IndexOf('Test-CrossAuditReadOnlyClean -ResultPath $caResultPath', [StringComparison]::Ordinal)
        $bookPos = $runnerText.IndexOf('Complete-PassBookkeeping -Id $id', [StringComparison]::Ordinal)
        Assert-That ($roPos -gt 0 -and $bookPos -gt $roPos) 'read-only check must run before Complete-PassBookkeeping / Clear-PassBookkeeping'
        Assert-That ($runnerText.Contains('-and -not $crossAuditRoViolation')) 'Clear-PassBookkeeping must preserve offending result.json on read-only violation'

        $pqScratch = Join-Path $scratch 'pq-reg'
        $repoA = Join-Path $scratch 'repo-a'
        $repoB = Join-Path $scratch 'repo-b'
        $null = [IO.Directory]::CreateDirectory($pqScratch)
        $null = [IO.Directory]::CreateDirectory($repoA)
        $null = [IO.Directory]::CreateDirectory($repoB)
        $regObj = @{ repos = @(@{ key = 'a'; path = $repoA; concurrent = $true }, @{ key = 'b'; path = $repoB; concurrent = $false }) }
        [IO.File]::WriteAllText((Join-Path $pqScratch 'repos.json'), (ConvertTo-Json $regObj -Depth 4), $utf8)
        $env:SZA_PORTFOLIO_ROOT = $pqScratch
        $env:SZA_PQ_CONCURRENT = $null
        Assert-That (Get-IsConcurrentRepo -Root $repoA) 'repos.json concurrent=true detected'
        Assert-That (-not (Get-IsConcurrentRepo -Root $repoB)) 'repos.json concurrent=false detected'
        $env:SZA_PQ_CONCURRENT = '1'
        Assert-That (Get-IsConcurrentRepo -Root $repoB) 'SZA_PQ_CONCURRENT=1 overrides repos.json'
        $env:SZA_PQ_CONCURRENT = '0'
        Assert-That (-not (Get-IsConcurrentRepo -Root $repoA)) 'SZA_PQ_CONCURRENT=0 overrides repos.json'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 6: Neutrality walks across _idle-runs, offer-limit, and rater
    # ---------------------------------------------------------------------------------------------
    Test-Case '6. _idle-runs.ps1, offer-limit.ps1, and rater.ps1 treat cross-audit-pass and cross-audit-bounce as neutral' {
        Assert-That ($script:IdleRunNeutralOutcomes -ccontains 'cross-audit-pass' -and $script:IdleRunNeutralOutcomes -ccontains 'cross-audit-bounce') '_idle-runs neutral list'
        Assert-That ($script:PqNotAnOffer -ccontains 'cross-audit-pass' -and $script:PqNotAnOffer -ccontains 'cross-audit-bounce') 'offer-limit PqNotAnOffer list'
        Assert-That ($script:PqRaterNeutralOutcomes -ccontains 'cross-audit-pass' -and $script:PqRaterNeutralOutcomes -ccontains 'cross-audit-bounce') 'rater PqRaterNeutralOutcomes list'

        $idleRepo = Join-Path $scratch 'idle-repo'
        $runsDir = Join-Path $idleRepo 'temp/spec-queue'
        $null = [IO.Directory]::CreateDirectory($runsDir)
        [IO.File]::WriteAllText((Join-Path $idleRepo '.sza-profile.json'), '{}', $utf8)
        $jLines = @(
            '{"id":"T1","statusBefore":"Partial","statusAfter":"Partial","moved":false,"outcome":"no-progress","minutes":2,"finishedAt":"2026-12-21T01:00:00"}'
            '{"id":"T1","statusBefore":"Implemented","statusAfter":"Implemented","moved":false,"outcome":"cross-audit-pass","minutes":2,"finishedAt":"2026-12-21T01:10:00"}'
            '{"id":"T1","statusBefore":"Implemented","statusAfter":"Partial","moved":false,"outcome":"cross-audit-bounce","minutes":2,"finishedAt":"2026-12-21T01:20:00"}'
            '{"id":"T2","statusBefore":"Partial","statusAfter":"Partial","moved":false,"outcome":"no-progress","minutes":2,"finishedAt":"2026-12-21T01:00:00"}'
            '{"id":"T2","statusBefore":"Implemented","statusAfter":"Implemented","moved":false,"outcome":"cross-audit-pass","minutes":2,"finishedAt":"2026-12-21T01:10:00"}'
            '{"id":"T2","statusBefore":"Partial","statusAfter":"Partial","moved":false,"outcome":"no-progress","minutes":2,"finishedAt":"2026-12-21T01:20:00"}'
        )
        [IO.File]::WriteAllLines((Join-Path $runsDir 'runs-a.jsonl'), $jLines, $utf8)
        $env:SZA_PROJECT_ROOT = $idleRepo
        $env:SZA_PROFILE_PATH = $null
        Reset-SzaProfileCache
        Clear-IdleRunCache
        $s1 = Get-IdleRunSeries -Id 'T1' -Refresh
        Assert-Eq $s1.Count 1 'T1 idle count ignores cross-audit-pass and cross-audit-bounce'
        Assert-Eq $s1.PreviousOutcome 'no-progress' 'PreviousOutcome steps over cross-audit outcomes'
        $s2 = Get-IdleRunSeries -Id 'T2'
        Assert-Eq $s2.Count 2 'T2 idle series bridged across cross-audit-pass'

        $caRows = @(
            [pscustomobject]@{ statusBefore = 'Implemented'; statusAfter = 'Implemented'; outcome = 'cross-audit-pass'; minutes = 40; finishedAt = '2026-12-21T01:00:00' }
            [pscustomobject]@{ statusBefore = 'Implemented'; statusAfter = 'Partial'; outcome = 'cross-audit-bounce'; minutes = 40; finishedAt = '2026-12-21T02:00:00' }
            [pscustomobject]@{ statusBefore = 'Implemented'; statusAfter = 'Implemented'; outcome = 'cross-audit-pass'; minutes = 40; finishedAt = '2026-12-21T03:00:00' }
            [pscustomobject]@{ statusBefore = 'Implemented'; statusAfter = 'Broken'; outcome = 'cross-audit-bounce'; minutes = 40; finishedAt = '2026-12-21T04:00:00' }
        )
        Assert-That ($null -eq (Get-PqStuckOffers -Rows $caRows)) 'cross-audit outcomes must not trigger stuck offers'
        Assert-That ($null -eq (Get-PqQuarantineEval -Rows $caRows)) 'cross-audit outcomes must not trigger quarantine'

        $info = [pscustomobject]@{ numeric = $true; pinned = $false; grade = 55; score = 5; level = 'medium' }
        foreach ($oc in @('cross-audit-pass', 'cross-audit-bounce')) {
            Assert-Eq (Get-PqEscalatedScore -Info $info -Outcome $oc -StatusAfter 'Broken' -By 20 -Moved $false) -1 "$oc unmoved Broken no escalation"
            Assert-Eq (Get-PqEscalatedScore -Info $info -Outcome $oc -StatusAfter 'Broken' -By 20 -Moved $true) -1 "$oc moved Broken no escalation"
        }
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 7: PortfolioState.vb parity
    # ---------------------------------------------------------------------------------------------
    Test-Case '7. PortfolioState.vb includes cross-audit-pass and cross-audit-bounce in IdleNeutralOutcomes and ClassifyPassOutcome' {
        $psVb = [IO.File]::ReadAllText((Join-Path $harness 'portfolio/gui/src/PortfolioState.vb'), $utf8)
        $idleMatch = [regex]::Match($psVb, 'IdleNeutralOutcomes\s+As\s+String\(\)\s*=\s*\{(?<items>[^}]+)\}')
        Assert-That $idleMatch.Success 'IdleNeutralOutcomes declaration missing'
        $items = $idleMatch.Groups['items'].Value
        Assert-That ($items.Contains('"cross-audit-pass"') -and $items.Contains('"cross-audit-bounce"') -and $items.Contains('"self-yield"')) 'IdleNeutralOutcomes missing cross-audit outcomes'

        $fnStart = $psVb.IndexOf('Public Shared Function ClassifyPassOutcome', [StringComparison]::Ordinal)
        Assert-That ($fnStart -ge 0) 'ClassifyPassOutcome missing'
        $fnBody = $psVb.Substring($fnStart, [Math]::Min(700, $psVb.Length - $fnStart))
        $movedPos = $fnBody.IndexOf('If moved OrElse', [StringComparison]::Ordinal)
        foreach ($oc in @('"self-yield"', '"cross-audit-pass"', '"cross-audit-bounce"')) {
            $pos = $fnBody.IndexOf($oc, [StringComparison]::Ordinal)
            Assert-That ($pos -ge 0 -and $movedPos -gt $pos) "ClassifyPassOutcome must classify $oc as neutral before moved/ok check"
        }
        Assert-That ($fnBody.Contains('Then Return "neutral"')) 'ClassifyPassOutcome must return neutral'
    }
} finally {
    $env:SZA_PROJECT_ROOT = $savedProjectRoot
    $env:SZA_PROFILE_PATH = $savedProfilePath
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolioRoot
    $env:SZA_PQ_CONCURRENT = $savedConcurrent
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "cross-model-audit-runner: $run case(s), $passed passed, $failed failed"
if ($failed -gt 0) { exit 1 }
exit 0
