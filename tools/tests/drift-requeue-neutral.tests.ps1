#requires -Version 7.0
<#
.SYNOPSIS
    Tests for CANONR-1222 (TASK-FLOW 0.89 section 64 item E and EVENTS.md section 27): every queue
    script reads the run outcome `drift-requeue` as neutral, while breaker.ps1 and Get-PqYieldedAgent
    leave it out (a drift says nothing about the route or the agent).
    Cases:
      1. _idle-runs.ps1 treats drift-requeue as neutral (steps over without growing or breaking idle series; Get-PreviousRunOutcome skips it).
      2. offer-limit.ps1 excludes drift-requeue from 24h stuck-offers thrash and 7-day persistent quarantine.
      3. rater.ps1 treats drift-requeue as neutral (Get-PqEscalatedScore returns -1 even on Broken/moved).
      4. analysis.ps1 Get-PqRunStats reports driftRequeue and excludes it from okShare denominator; PQ-ADOPT01 and Compare-PqRuns do not coerce $null okShare to 0.
      5. loop.ps1 preserves drift-requeue in Read-PqPassOutcome (non-zero exit becomes child-failed), maps drift-requeue -> driftRequeue in ConvertTo-PqPassEndOutcome, exempts it from V5 ticket.dropped, and renders badge DRIFT REQUEUE in Cyan inside $okBadges.
      6. pq-usage-charts.py includes drift-requeue in NEUTRAL_OUTCOMES, classifies unmoved drift-requeue as infra (moved Delivered as delivered), and names drift-requeue in the filter tooltip.
      7. Negative checks: breaker.ps1 excludes drift-requeue from $script:PqBreakerJudged and never trips on it; agents.ps1 Get-PqYieldedAgent returns '' when newest row is drift-requeue (control: self-yield returns agent name).
    Touches only a throwaway scratch directory under %TEMP%.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'

. (Join-Path $harness 'spec_catalog/lib/complexity-grade.ps1')
. (Join-Path $harness 'batch/_idle-runs.ps1')
. (Join-Path $harness 'portfolio/lib/paths.ps1')
. (Join-Path $harness 'portfolio/lib/events.ps1')
. (Join-Path $harness 'portfolio/lib/registry.ps1')
. (Join-Path $harness 'portfolio/lib/ledger-watch.ps1')
. (Join-Path $harness 'portfolio/lib/picker.ps1')
. (Join-Path $harness 'portfolio/lib/breaker.ps1')
. (Join-Path $harness 'portfolio/lib/agents.ps1')
. (Join-Path $harness 'portfolio/lib/loop.ps1')
. (Join-Path $harness 'portfolio/lib/analysis.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Reason) { if (-not $Condition) { throw $Reason } }
function Assert-Eq($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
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

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('drift-requeue-neutral-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $scratch -Force

$savedProjectRoot = $env:SZA_PROJECT_ROOT
$savedProfilePath = $env:SZA_PROFILE_PATH

try {
    # ---------------------------------------------------------------------------------------------
    # CASE 1: _idle-runs.ps1 neutrality
    # ---------------------------------------------------------------------------------------------
    Test-Case '1. _idle-runs.ps1 steps over drift-requeue without growing or breaking idle series' {
        Assert-That ($script:IdleRunNeutralOutcomes -ccontains 'drift-requeue') 'IdleRunNeutralOutcomes must contain drift-requeue'
        $idleRepo = Join-Path $scratch 'idle-repo'
        $runsDir = Join-Path $idleRepo 'temp/spec-queue'
        $null = New-Item -ItemType Directory -Path $runsDir -Force
        [IO.File]::WriteAllText((Join-Path $idleRepo '.sza-profile.json'), '{"version":"1","projectName":"demo"}', [Text.Encoding]::UTF8)
        $jLines = @(
            '{"id":"S0001","statusBefore":"In Progress","statusAfter":"In Progress","moved":false,"outcome":"no-progress","minutes":2,"finishedAt":"2026-12-26T01:00:00"}'
            '{"id":"S0001","statusBefore":"In Progress","statusAfter":"In Progress","moved":false,"outcome":"drift-requeue","minutes":1,"finishedAt":"2026-12-26T01:10:00"}'
            '{"id":"S0001","statusBefore":"In Progress","statusAfter":"In Progress","moved":false,"outcome":"drift-requeue","minutes":1,"finishedAt":"2026-12-26T01:20:00"}'
            '{"id":"S0002","statusBefore":"In Progress","statusAfter":"In Progress","moved":false,"outcome":"no-progress","minutes":2,"finishedAt":"2026-12-26T01:00:00"}'
            '{"id":"S0002","statusBefore":"In Progress","statusAfter":"In Progress","moved":false,"outcome":"drift-requeue","minutes":1,"finishedAt":"2026-12-26T01:10:00"}'
            '{"id":"S0002","statusBefore":"In Progress","statusAfter":"In Progress","moved":false,"outcome":"no-progress","minutes":2,"finishedAt":"2026-12-26T01:20:00"}'
            '{"id":"S0003","statusBefore":"In Progress","statusAfter":"In Progress","moved":false,"outcome":"drift-requeue","minutes":1,"finishedAt":"2026-12-26T01:00:00"}'
            '{"id":"S0003","statusBefore":"In Progress","statusAfter":"In Progress","moved":false,"outcome":"drift-requeue","minutes":1,"finishedAt":"2026-12-26T01:10:00"}'
        )
        [IO.File]::WriteAllLines((Join-Path $runsDir 'runs-a.jsonl'), $jLines, [Text.Encoding]::UTF8)

        $env:SZA_PROJECT_ROOT = $idleRepo
        $env:SZA_PROFILE_PATH = $null
        Reset-SzaProfileCache
        Clear-IdleRunCache

        $s1 = Get-IdleRunSeries -Id 'S0001' -Refresh
        Assert-Eq $s1.Count 1 'S0001 idle count'
        Assert-Eq $s1.PreviousOutcome 'no-progress' 'Get-PreviousRunOutcome steps over drift-requeue'

        $s2 = Get-IdleRunSeries -Id 'S0002'
        Assert-Eq $s2.Count 2 'S0002 idle count bridged across drift-requeue'

        $s3 = Get-IdleRunSeries -Id 'S0003'
        Assert-That ($s3.Count -eq 0 -and -not (Test-IdleRunHeld -Id 'S0003' -Series $s3)) 'S0003 drift-requeue-only must not hold'
        Assert-Eq (Get-PreviousRunOutcome -Id 'S0003') '' 'S0003 PreviousOutcome skips drift-requeue'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 2: offer-limit.ps1 neutrality
    # ---------------------------------------------------------------------------------------------
    Test-Case '2. offer-limit.ps1 excludes drift-requeue from stuck-offers thrash and persistent quarantine' {
        Assert-That ($script:PqNotAnOffer -ccontains 'drift-requeue') 'PqNotAnOffer must contain drift-requeue'
        $drRows = @(
            [pscustomobject]@{ statusBefore = 'In Progress'; statusAfter = 'In Progress'; outcome = 'drift-requeue'; minutes = 40; finishedAt = '2026-12-26T01:00:00' }
            [pscustomobject]@{ statusBefore = 'In Progress'; statusAfter = 'In Progress'; outcome = 'drift-requeue'; minutes = 40; finishedAt = '2026-12-26T02:00:00' }
            [pscustomobject]@{ statusBefore = 'In Progress'; statusAfter = 'In Progress'; outcome = 'drift-requeue'; minutes = 40; finishedAt = '2026-12-26T03:00:00' }
            [pscustomobject]@{ statusBefore = 'In Progress'; statusAfter = 'In Progress'; outcome = 'drift-requeue'; minutes = 40; finishedAt = '2026-12-26T04:00:00' }
        )
        Assert-That ($null -eq (Get-PqStuckOffers -Rows $drRows)) 'drift-requeue must not trigger stuck offers'
        Assert-That ($null -eq (Get-PqQuarantineEval -Rows $drRows)) 'drift-requeue must not trigger quarantine'

        $mixed = @(
            [pscustomobject]@{ statusBefore = 'In Progress'; statusAfter = 'In Progress'; outcome = 'no-progress'; minutes = 5; finishedAt = '2026-12-26T01:00:00' }
            [pscustomobject]@{ statusBefore = 'In Progress'; statusAfter = 'In Progress'; outcome = 'drift-requeue'; minutes = 5; finishedAt = '2026-12-26T02:00:00' }
            [pscustomobject]@{ statusBefore = 'In Progress'; statusAfter = 'In Progress'; outcome = 'no-progress'; minutes = 5; finishedAt = '2026-12-26T03:00:00' }
            [pscustomobject]@{ statusBefore = 'In Progress'; statusAfter = 'In Progress'; outcome = 'drift-requeue'; minutes = 5; finishedAt = '2026-12-26T04:00:00' }
        )
        Assert-That ($null -eq (Get-PqStuckOffers -Rows $mixed)) '2 no-progress + 2 drift-requeue must not trigger stuck offers'
        $qMixed = Get-PqQuarantineEval -Rows $mixed
        Assert-That ($null -ne $qMixed -and -not $qMixed.quarantined -and $qMixed.passes -eq 2) 'drift-requeue rows must not count in quarantine passes'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 3: rater.ps1 neutrality
    # ---------------------------------------------------------------------------------------------
    Test-Case '3. rater.ps1 does not escalate on drift-requeue' {
        Assert-That ($script:PqRaterNeutralOutcomes -ccontains 'drift-requeue') 'PqRaterNeutralOutcomes must contain drift-requeue'
        $info = [pscustomobject]@{ numeric = $true; pinned = $false; grade = 35; score = 3; level = 'medium' }
        Assert-Eq (Get-PqEscalatedScore -Info $info -Outcome 'drift-requeue' -StatusAfter 'Partial' -By 20 -Moved $false) -1 'drift-requeue Partial'
        Assert-Eq (Get-PqEscalatedScore -Info $info -Outcome 'drift-requeue' -StatusAfter 'Broken' -By 20 -Moved $false) -1 'drift-requeue Broken'
        Assert-Eq (Get-PqEscalatedScore -Info $info -Outcome 'drift-requeue' -StatusAfter 'Broken' -By 20 -Moved $true) -1 'drift-requeue Broken moved'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 4: analysis.ps1 Get-PqRunStats, PQ-ADOPT01, and Compare-PqRuns
    # ---------------------------------------------------------------------------------------------
    Test-Case '4. analysis.ps1 counts driftRequeue, excludes drift-requeue from okShare, and avoids null->0 coercion' {
        $rows = @(
            [pscustomobject]@{ outcome = 'ok'; moved = $true; minutes = 4 }
            [pscustomobject]@{ outcome = 'child-failed'; moved = $false; minutes = 3 }
            [pscustomobject]@{ outcome = 'drift-requeue'; moved = $false; minutes = 2 }
            [pscustomobject]@{ outcome = 'drift-requeue'; moved = $true; minutes = 5 }
        )
        $st = Get-PqRunStats $rows
        Assert-Eq $st.n 4 'n'
        Assert-Eq $st.ok 1 'ok'
        Assert-Eq $st.driftRequeue 2 'driftRequeue'
        Assert-Eq $st.okShare 50 'okShare = 1 / (4 - 2) * 100'
        Assert-Eq $st.movedShare 50 'movedShare = 2 / 4 * 100'

        $onlyDr = @(
            [pscustomobject]@{ outcome = 'drift-requeue'; moved = $false; minutes = 2 }
            [pscustomobject]@{ outcome = 'drift-requeue'; moved = $false; minutes = 3 }
        )
        $stOnly = Get-PqRunStats $onlyDr
        Assert-Eq $stOnly.driftRequeue 2 'all-drift-requeue count'
        Assert-That ($null -eq $stOnly.okShare) 'okShare must be $null when judged == 0'

        $adoptRuns = @(
            for ($i = 0; $i -lt 20; $i++) { [pscustomobject]@{ repo = 'alpha'; id = "A$i"; outcome = 'ok'; moved = $true; minutes = 1; finishedAt = '2026-12-26T01:00:00' } }
            for ($i = 0; $i -lt 20; $i++) { [pscustomobject]@{ repo = 'beta'; id = "B$i"; outcome = 'drift-requeue'; moved = $false; minutes = 1; finishedAt = '2026-12-26T01:00:00' } }
        )
        $findings = @(Get-PqFindings -Runs $adoptRuns -Events @() -Gaps @() -Bad 0)
        Assert-That (@($findings | Where-Object { $_.fid -ceq 'PQ-ADOPT01' }).Count -eq 0) 'all-drift-requeue repo must not trigger PQ-ADOPT01'

        $cmpRuns = @(
            for ($i = 0; $i -lt 5; $i++) { [pscustomobject]@{ model = 'm1'; outcome = 'ok'; moved = $true; minutes = 1 } }
            for ($i = 0; $i -lt 5; $i++) { [pscustomobject]@{ model = 'm2'; outcome = 'drift-requeue'; moved = $false; minutes = 1 } }
        )
        $cmp = Compare-PqRuns -Runs $cmpRuns -By 'model'
        Assert-Eq $cmp.verdict 'no evidence' 'Compare-PqRuns must not coerce null okShare to 0'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 5: loop.ps1 Read-PqPassOutcome, ConvertTo-PqPassEndOutcome, V5 exemption, console badge
    # ---------------------------------------------------------------------------------------------
    Test-Case '5. loop.ps1 preserves drift-requeue, maps driftRequeue, exempts ticket.dropped, and configures DRIFT REQUEUE badge' {
        $pqRepo = Join-Path $scratch 'pq-repo'
        $pqRuns = Join-Path $pqRepo 'temp/spec-queue'
        $null = New-Item -ItemType Directory -Path $pqRuns -Force
        [IO.File]::WriteAllText((Join-Path $pqRepo '.sza-profile.json'), '{"version":"1","projectName":"demo"}', [Text.Encoding]::UTF8)

        $rowSame = '{"id":"S0001","statusBefore":"In Progress","statusAfter":"In Progress","moved":false,"outcome":"drift-requeue","exitCode":0,"minutes":1,"finishedAt":"2026-12-26T02:00:00"}'
        [IO.File]::WriteAllText((Join-Path $pqRuns 'runs-p1.jsonl'), "$rowSame`n", [Text.Encoding]::UTF8)
        function Get-PqTicketRecord { param($RepoPath, $Id, $HarnessRoot) return [pscustomobject]@{ id = $Id; status = 'In Progress' } }
        $outSame = Read-PqPassOutcome -RepoPath $pqRepo -Instance 'p1' -TicketId 'S0001' -StatusBefore 'In Progress' -ChildExitCode 0 -HarnessRoot $harness -JournalOffset 0
        Assert-Eq $outSame.outcome 'drift-requeue' 'Read-PqPassOutcome must preserve drift-requeue'
        Assert-That (-not $outSame.moved) 'In Progress -> In Progress moved must be false'

        $outNz = Read-PqPassOutcome -RepoPath $pqRepo -Instance 'p1' -TicketId 'S0001' -StatusBefore 'In Progress' -ChildExitCode 1 -HarnessRoot $harness -JournalOffset 0
        Assert-Eq $outNz.outcome 'child-failed' 'Read-PqPassOutcome must convert non-zero child exit to child-failed'

        Assert-Eq (ConvertTo-PqPassEndOutcome 'drift-requeue') 'driftRequeue' 'ConvertTo-PqPassEndOutcome drift-requeue'

        $loopText = [IO.File]::ReadAllText((Join-Path $harness 'portfolio/lib/loop.ps1'), [Text.Encoding]::UTF8)
        Assert-That ($loopText.Contains("@('cross-audit-pass', 'cross-audit-bounce', 'drift-requeue')")) 'V5 must exempt drift-requeue from exclude / ticket.dropped'
        Assert-That ($loopText -match "'drift-requeue'\s*\{\s*'DRIFT REQUEUE'\s*\}") 'console badge must map drift-requeue to DRIFT REQUEUE'
        Assert-That ($loopText -match "'DRIFT REQUEUE'\s*\{\s*'Cyan'\s*\}") 'DRIFT REQUEUE badge must be Cyan'
        Assert-That ($loopText -match '\$okBadges\s*=\s*@([^)]*''DRIFT REQUEUE''[^)]*)') 'DRIFT REQUEUE must be listed in $okBadges'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 6: pq-usage-charts.py NEUTRAL_OUTCOMES, classify_category, and filter tooltip
    # ---------------------------------------------------------------------------------------------
    Test-Case '6. pq-usage-charts.py treats drift-requeue as neutral and names it in the tooltip' {
        $chartsPath = Join-Path $repoRoot 'tools/pq-usage-charts.py'
        $pyCode = @"
import importlib.util, pathlib, sys
p = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location('pq_usage_charts', p)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
assert 'drift-requeue' in mod.NEUTRAL_OUTCOMES, 'missing drift-requeue in NEUTRAL_OUTCOMES'
assert mod.classify_category('drift-requeue', False, 'In Progress') == 'infra', 'unmoved drift-requeue must be infra'
assert mod.classify_category('drift-requeue', True, 'Implemented') == 'delivered', 'moved Implemented drift-requeue must be delivered'
text = p.read_text(encoding='utf-8')
assert 'self-yield, drift-requeue' in text, 'filter tooltip must mention drift-requeue'
print('OK')
"@
        $pyOut = & python -c $pyCode $chartsPath 2>&1
        Assert-That ($LASTEXITCODE -eq 0 -and "$pyOut".Trim() -eq 'OK') "pq-usage-charts.py check failed (exit $LASTEXITCODE): $pyOut"
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 7: Negative checks - breaker.ps1 and agents.ps1 Get-PqYieldedAgent
    # ---------------------------------------------------------------------------------------------
    Test-Case '7. breaker.ps1 ignores drift-requeue and Get-PqYieldedAgent does not avoid agent on drift-requeue' {
        Assert-That ($script:PqBreakerJudged -cnotcontains 'drift-requeue') 'PqBreakerJudged must NOT contain drift-requeue'
        $settings = Get-PqBreakerSettings $null
        $bRows = @(
            for ($i = 0; $i -lt 25; $i++) {
                $ts = ([datetime]'2026-12-26T00:00:00').AddMinutes($i * 5).ToString('s')
                [pscustomobject]@{ agent = 'gemini'; model = 'm-test'; outcome = 'drift-requeue'; finishedAt = $ts; seconds = 60; minutes = 1 }
            }
        )
        $rep = Invoke-PqBreakerReplay -Rows $bRows -Settings $settings
        Assert-Eq $rep.trips.Count 0 'breaker must not trip on drift-requeue'
        $rk = Get-PqBreakerKey 'gemini' 'm-test'
        Assert-Eq $rep.routes[$rk].window.Count 0 'breaker window must not record drift-requeue'

        # Get-PqYieldedAgent uses fields 'repo', 'id', 'outcome', 'agent', as loop.ps1 writes them.
        $agentRoot = Join-Path $scratch 'agent-root'
        $null = New-Item -ItemType Directory -Path $agentRoot -Force
        $runsFile = Join-Path $agentRoot 'runs.jsonl'
        $syControl = '{"repo":"demo","id":"S0001","outcome":"self-yield","agent":"alpha","finishedAt":"2026-12-26T01:00:00"}'
        $drLatest = '{"repo":"demo","id":"S0001","outcome":"drift-requeue","agent":"beta","finishedAt":"2026-12-26T02:00:00"}'
        [IO.File]::WriteAllLines($runsFile, @($syControl), [Text.Encoding]::UTF8)
        Assert-Eq (Get-PqYieldedAgent -Root $agentRoot -RepoKey 'demo' -TicketId 'S0001') 'alpha' 'control: newest self-yield returns agent'

        [IO.File]::WriteAllLines($runsFile, @($syControl, $drLatest), [Text.Encoding]::UTF8)
        Assert-Eq (Get-PqYieldedAgent -Root $agentRoot -RepoKey 'demo' -TicketId 'S0001') '' 'newest drift-requeue must return empty string'
    }
} finally {
    $env:SZA_PROJECT_ROOT = $savedProjectRoot
    $env:SZA_PROFILE_PATH = $savedProfilePath
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "drift-requeue-neutral: $run case(s), $passed passed, $failed failed"
if ($failed -gt 0) { exit 1 } else { exit 0 }
