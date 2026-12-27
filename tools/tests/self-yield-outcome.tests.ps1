#requires -Version 7.0
<#
.SYNOPSIS
    Tests for CANONR-0620 (TASK-FLOW 0.73 section 49 item C and EVENTS.md section 24): self-yield outcome
    classification, neutrality across idle/thrash/rater/PQShell, dispatcher re-routing, and analytics denominator.
    Cases:
      1. run-spec-queue.ps1 Resolve-RunOutcome -SelfYield precedence, Partial/Broken status gate, exit-0 gate, and fast unmoved self-yield.
      2. run-spec-queue.ps1 Get-TicketComplexityInfo, Test-TicketLastAuditNonEmpty, Test-SelfYieldEligible (>= +20, to-100, < +20, lowered, pinned, word, empty/hr/heading-only audit, wrong status, exit non-zero) and $processed/summary wiring.
      3. _idle-runs.ps1 treats self-yield as neutral (steps over without growing or breaking idle series; Get-PreviousRunOutcome skips it).
      4. offer-limit.ps1 excludes self-yield from 24h stuck-offers thrash and 7-day persistent quarantine (repeat-thrash, consecutive-no-progress, unmoved-minutes).
      5. rater.ps1 treats self-yield as neutral (Get-PqEscalatedScore returns -1 even on Broken).
      6. loop.ps1 preserves self-yield in Read-PqPassOutcome (incl. already Partial/Broken, non-zero exit becomes child-failed), maps self-yield -> selfYield in ConvertTo-PqPassEndOutcome, exempts self-yield from V5 ticket.dropped, and emits ticket.complexity by='selfYield' even within the same band while keeping 3-arg calls backward-compatible.
      7. analysis.ps1 Get-PqRunStats reports selfYield and excludes it from okShare denominator (judged = n - selfYield, $null when judged = 0); PQ-ADOPT01 and Compare-PqRuns do not coerce $null okShare to 0.
      8. PortfolioState.vb parity: self-yield in IdleNeutralOutcomes and ClassifyPassOutcome returns neutral (before moved/ok check).
    Touches only a throwaway scratch directory under %TEMP%.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$batch = Join-Path $harness 'batch/run-spec-queue.ps1'

. (Join-Path $harness 'spec_catalog/lib/complexity-grade.ps1')
. (Join-Path $harness 'batch/_idle-runs.ps1')
. (Join-Path $harness 'portfolio/lib/paths.ps1')
. (Join-Path $harness 'portfolio/lib/events.ps1')
. (Join-Path $harness 'portfolio/lib/registry.ps1')
. (Join-Path $harness 'portfolio/lib/ledger-watch.ps1')
. (Join-Path $harness 'portfolio/lib/picker.ps1')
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

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('self-yield-outcome-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $scratch -Force

$savedProjectRoot = $env:SZA_PROJECT_ROOT
$savedProfilePath = $env:SZA_PROFILE_PATH

try {
    # Parse run-spec-queue.ps1 once and dot-source the target helpers.
    . (Join-Path $harness 'lib/filedo-cli.ps1')
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($batch, [ref]$tokens, [ref]$errors)
    Assert-That ($errors.Count -eq 0) "run-spec-queue.ps1 parse errors: $($errors.Count)"
    foreach ($fnName in @('Get-TicketComplexityInfo', 'Test-TicketLastAuditNonEmpty', 'Test-SelfYieldEligible', 'Resolve-RunOutcome')) {
        $fnAst = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName }, $false)
        Assert-That ($null -ne $fnAst) "missing function $fnName in run-spec-queue.ps1"
        . ([scriptblock]::Create($fnAst.Extent.Text))
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 1: Resolve-RunOutcome -SelfYield precedence and status/exit gates
    # ---------------------------------------------------------------------------------------------
    Test-Case '1. Resolve-RunOutcome -SelfYield precedence, status gate, exit gate, and fast unmoved yield' {
        $vPartialMoved = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'In Progress' -StatusAfter 'Partial' -ElapsedSeconds 180 -SelfYield
        Assert-That ($vPartialMoved.Outcome -ceq 'self-yield' -and $vPartialMoved.Moved) 'In Progress -> Partial must be self-yield/Moved'

        $vPartialSameFast = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Partial' -StatusAfter 'Partial' -ElapsedSeconds 45 -SelfYield
        Assert-That ($vPartialSameFast.Outcome -ceq 'self-yield' -and -not $vPartialSameFast.Moved) 'fast Partial -> Partial must be self-yield, not no-progress'

        $vBrokenSame = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Broken' -StatusAfter 'Broken' -ElapsedSeconds 30 -SelfYield
        Assert-That ($vBrokenSame.Outcome -ceq 'self-yield' -and -not $vBrokenSame.Moved) 'fast Broken -> Broken must be self-yield'

        # Wrong status must not classify as self-yield
        foreach ($badStatus in @('Draft', 'In Progress', 'Implemented', 'Verified', 'BlockQuestions', '')) {
            $vBad = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'In Progress' -StatusAfter $badStatus -ElapsedSeconds 180 -SelfYield
            Assert-That ($vBad.Outcome -cne 'self-yield') "status '$badStatus' must not become self-yield"
        }

        # Non-zero or missing exit code must not classify as self-yield
        $vNz = Resolve-RunOutcome -Outcome 'ok' -ExitCode 1 -StatusBefore 'In Progress' -StatusAfter 'Partial' -ElapsedSeconds 180 -SelfYield
        Assert-Eq $vNz.Outcome 'child-failed' 'non-zero exit with -SelfYield'
        $vNull = Resolve-RunOutcome -Outcome 'ok' -ExitCode $null -StatusBefore 'In Progress' -StatusAfter 'Partial' -ElapsedSeconds 180 -SelfYield
        Assert-Eq $vNull.Outcome 'ok' 'null exit with -SelfYield must not become self-yield'

        # Higher-precedence outcomes always beat -SelfYield
        foreach ($higher in @('timeout', 'ceiling-hit', 'idle-stall', 'claim-lost', 'claim-lost-before-launch', 'context-handoff', 'status-drift', 'launch-failed')) {
            $vh = Resolve-RunOutcome -Outcome $higher -ExitCode 0 -StatusBefore 'Partial' -StatusAfter 'Partial' -ElapsedSeconds 180 -SelfYield
            Assert-Eq $vh.Outcome $higher "higher-precedence '$higher' must beat -SelfYield"
        }
        $vLim = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Partial' -StatusAfter 'Partial' -ElapsedSeconds 180 -LimitHit -SelfYield
        Assert-Eq $vLim.Outcome 'limit-hit' 'LimitHit must beat -SelfYield'
        $vErr = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Partial' -StatusAfter 'Partial' -ElapsedSeconds 180 -ProviderErrorHit -SelfYield
        Assert-Eq $vErr.Outcome 'provider-error' 'ProviderErrorHit must beat -SelfYield'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 2: Grade eligibility, Last Audit detection, and runner wiring
    # ---------------------------------------------------------------------------------------------
    Test-Case '2. grade raise rules, Last Audit non-emptiness, and runner $processed/summary wiring' {
        $script:RepoRoot = Join-Path $scratch 'runner-repo'
        $planDir = Join-Path $script:RepoRoot 'PLAN'
        $null = New-Item -ItemType Directory -Path $planDir -Force

        function New-Spec([string]$Name, [string]$Body) {
            $rel = "PLAN/$Name"
            [IO.File]::WriteAllText((Join-Path $script:RepoRoot $rel), $Body, [Text.Encoding]::UTF8)
            return [pscustomobject]@{ id = 'S0001'; file = $rel }
        }

        $g35 = Get-TicketComplexityInfo -Ticket (New-Spec 'g35.md' "# S0001`n**Complexity:** 35 - initial`n")
        $g54 = Get-TicketComplexityInfo -Ticket (New-Spec 'g54.md' "# S0001`n**Complexity:** 54 - short raise`n")
        $g55 = Get-TicketComplexityInfo -Ticket (New-Spec 'g55.md' "# S0001`n**Complexity:** 55 - valid raise`n")
        $g15 = Get-TicketComplexityInfo -Ticket (New-Spec 'g15.md' "# S0001`n**Complexity:** 15 - lowered`n")
        $g85 = Get-TicketComplexityInfo -Ticket (New-Spec 'g85.md' "# S0001`n**Complexity:** 85 - high`n")
        $g100 = Get-TicketComplexityInfo -Ticket (New-Spec 'g100.md' "# S0001`n**Complexity:** 100 - max`n")
        $gPin = Get-TicketComplexityInfo -Ticket (New-Spec 'gpin.md' "# S0001`n**Complexity:** 60 pinned - owner`n")
        $gWord = Get-TicketComplexityInfo -Ticket (New-Spec 'gword.md' "# S0001`n**Complexity:** hard - word`n")

        Assert-That ($g35.UnpinnedNumeric -and $g35.Grade -eq 35) '35 must be unpinned numeric'
        Assert-That (-not $gPin.UnpinnedNumeric -and $gPin.Pinned) 'pinned must not be unpinned numeric'
        Assert-That (-not $gWord.UnpinnedNumeric -and -not $gWord.Numeric) 'word must not be unpinned numeric'

        # Valid >= +20 and capped to-100 raises
        Assert-That (Test-SelfYieldEligible -ExitCode 0 -StatusAfter 'Partial' -GradeBefore $g35 -GradeAfter $g55 -LastAuditPresent $true) '35 -> 55 must qualify'
        Assert-That (Test-SelfYieldEligible -ExitCode 0 -StatusAfter 'Broken' -GradeBefore $g85 -GradeAfter $g100 -LastAuditPresent $true) '85 -> 100 must qualify'

        # Rejected raises
        Assert-That (-not (Test-SelfYieldEligible -ExitCode 0 -StatusAfter 'Partial' -GradeBefore $g35 -GradeAfter $g54 -LastAuditPresent $true)) '35 -> 54 (< +20) must be rejected'
        Assert-That (-not (Test-SelfYieldEligible -ExitCode 0 -StatusAfter 'Partial' -GradeBefore $g35 -GradeAfter $g15 -LastAuditPresent $true)) '35 -> 15 (lowered) must be rejected'
        Assert-That (-not (Test-SelfYieldEligible -ExitCode 0 -StatusAfter 'Partial' -GradeBefore $g100 -GradeAfter $g100 -LastAuditPresent $true)) '100 -> 100 must be rejected'
        Assert-That (-not (Test-SelfYieldEligible -ExitCode 0 -StatusAfter 'Partial' -GradeBefore $gPin -GradeAfter $g100 -LastAuditPresent $true)) 'pinned before must be rejected'
        Assert-That (-not (Test-SelfYieldEligible -ExitCode 0 -StatusAfter 'Partial' -GradeBefore $g35 -GradeAfter $gPin -LastAuditPresent $true)) 'pinned after must be rejected'
        Assert-That (-not (Test-SelfYieldEligible -ExitCode 0 -StatusAfter 'Partial' -GradeBefore $gWord -GradeAfter $g100 -LastAuditPresent $true)) 'word before must be rejected'
        Assert-That (-not (Test-SelfYieldEligible -ExitCode 0 -StatusAfter 'Partial' -GradeBefore $g35 -GradeAfter $g55 -LastAuditPresent $false)) 'missing/empty audit must be rejected'
        Assert-That (-not (Test-SelfYieldEligible -ExitCode 0 -StatusAfter 'Implemented' -GradeBefore $g35 -GradeAfter $g55 -LastAuditPresent $true)) 'Implemented must be rejected'
        Assert-That (-not (Test-SelfYieldEligible -ExitCode 1 -StatusAfter 'Partial' -GradeBefore $g35 -GradeAfter $g55 -LastAuditPresent $true)) 'non-zero exit must be rejected'

        # Test-TicketLastAuditNonEmpty variants
        Assert-That (-not (Test-TicketLastAuditNonEmpty -Ticket (New-Spec 'audit-none.md' "# S0001`nBody only`n"))) 'no Last Audit heading'
        Assert-That (-not (Test-TicketLastAuditNonEmpty -Ticket (New-Spec 'audit-empty.md' "# S0001`n## Last Audit`n`n---`n## Next`nContent`n"))) 'empty/hr-only Last Audit'
        Assert-That (-not (Test-TicketLastAuditNonEmpty -Ticket (New-Spec 'audit-subonly.md' "# S0001`n## Last Audit`n### Action items`n`n## Next`nContent`n"))) 'subheading-only Last Audit'
        Assert-That (Test-TicketLastAuditNonEmpty -Ticket (New-Spec 'audit-ok.md' "# S0001`n## 6. Last Audit`nEscalation: scope exceeds lane ceiling`n")) 'numbered non-empty Last Audit'

        # Runner wiring checks
        $runnerText = [IO.File]::ReadAllText($batch, [Text.Encoding]::UTF8)
        Assert-That ($runnerText.Contains('$gradeInfoBefore = Get-TicketComplexityInfo -Ticket $ticket')) 'runner must read grade before launch'
        Assert-That ($runnerText.Contains('-SelfYield:$selfYield')) 'runner must pass -SelfYield to Resolve-RunOutcome'
        Assert-That ($runnerText.Contains("if (`$outcome -ne 'self-yield' -and")) 'runner must keep self-yield out of $processed'
        Assert-That ($runnerText.Contains("elseif (`$outcome -eq 'self-yield')")) 'runner must print self-yield summary line'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 3: _idle-runs.ps1 neutrality
    # ---------------------------------------------------------------------------------------------
    Test-Case '3. _idle-runs.ps1 steps over self-yield without growing or breaking idle series' {
        $idleRepo = Join-Path $scratch 'idle-repo'
        $runsDir = Join-Path $idleRepo 'temp/spec-queue'
        $null = New-Item -ItemType Directory -Path $runsDir -Force
        [IO.File]::WriteAllText((Join-Path $idleRepo '.sza-profile.json'), '{"version":"1","projectName":"demo"}', [Text.Encoding]::UTF8)
        $jLines = @(
            '{"id":"S0001","statusBefore":"Partial","statusAfter":"Partial","moved":false,"outcome":"no-progress","minutes":2,"finishedAt":"2026-12-21T01:00:00"}'
            '{"id":"S0001","statusBefore":"Partial","statusAfter":"Partial","moved":false,"outcome":"self-yield","minutes":2,"finishedAt":"2026-12-21T01:10:00"}'
            '{"id":"S0001","statusBefore":"Partial","statusAfter":"Partial","moved":false,"outcome":"self-yield","minutes":2,"finishedAt":"2026-12-21T01:20:00"}'
            '{"id":"S0002","statusBefore":"Partial","statusAfter":"Partial","moved":false,"outcome":"no-progress","minutes":2,"finishedAt":"2026-12-21T01:00:00"}'
            '{"id":"S0002","statusBefore":"Partial","statusAfter":"Partial","moved":false,"outcome":"self-yield","minutes":2,"finishedAt":"2026-12-21T01:10:00"}'
            '{"id":"S0002","statusBefore":"Partial","statusAfter":"Partial","moved":false,"outcome":"no-progress","minutes":2,"finishedAt":"2026-12-21T01:20:00"}'
            '{"id":"S0003","statusBefore":"Partial","statusAfter":"Partial","moved":false,"outcome":"self-yield","minutes":2,"finishedAt":"2026-12-21T01:00:00"}'
            '{"id":"S0003","statusBefore":"Partial","statusAfter":"Partial","moved":false,"outcome":"self-yield","minutes":2,"finishedAt":"2026-12-21T01:10:00"}'
        )
        [IO.File]::WriteAllLines((Join-Path $runsDir 'runs-a.jsonl'), $jLines, [Text.Encoding]::UTF8)

        $env:SZA_PROJECT_ROOT = $idleRepo
        $env:SZA_PROFILE_PATH = $null
        Reset-SzaProfileCache
        Clear-IdleRunCache

        # S0001: 1 no-progress + 2 self-yield -> count remains 1 (self-yield does not grow series)
        $s1 = Get-IdleRunSeries -Id 'S0001' -Refresh
        Assert-Eq $s1.Count 1 'S0001 idle count'
        Assert-Eq $s1.PreviousOutcome 'no-progress' 'Get-PreviousRunOutcome steps over self-yield'
        # S0002: no-progress, self-yield, no-progress -> count is 2 (self-yield does not break series)
        $s2 = Get-IdleRunSeries -Id 'S0002'
        Assert-Eq $s2.Count 2 'S0002 idle count bridged across self-yield'
        # S0003: only self-yield -> count 0, not held, previous outcome ''
        $s3 = Get-IdleRunSeries -Id 'S0003'
        Assert-That ($s3.Count -eq 0 -and -not (Test-IdleRunHeld -Id 'S0003' -Series $s3)) 'S0003 self-yield-only must not hold'
        Assert-Eq (Get-PreviousRunOutcome -Id 'S0003') '' 'S0003 PreviousOutcome skips self-yield'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 4: offer-limit.ps1 neutrality
    # ---------------------------------------------------------------------------------------------
    Test-Case '4. offer-limit.ps1 excludes self-yield from stuck-offers thrash and persistent quarantine' {
        Assert-That ($script:PqNotAnOffer -ccontains 'self-yield') 'PqNotAnOffer must contain self-yield'
        $syRows = @(
            [pscustomobject]@{ statusBefore = 'Partial'; statusAfter = 'Partial'; outcome = 'self-yield'; minutes = 40; finishedAt = '2026-12-21T01:00:00' }
            [pscustomobject]@{ statusBefore = 'Partial'; statusAfter = 'Partial'; outcome = 'self-yield'; minutes = 40; finishedAt = '2026-12-21T02:00:00' }
            [pscustomobject]@{ statusBefore = 'Partial'; statusAfter = 'Partial'; outcome = 'self-yield'; minutes = 40; finishedAt = '2026-12-21T03:00:00' }
            [pscustomobject]@{ statusBefore = 'Partial'; statusAfter = 'Partial'; outcome = 'self-yield'; minutes = 40; finishedAt = '2026-12-21T04:00:00' }
        )
        Assert-That ($null -eq (Get-PqStuckOffers -Rows $syRows)) 'self-yield must not trigger stuck offers'
        Assert-That ($null -eq (Get-PqQuarantineEval -Rows $syRows)) 'self-yield must not trigger quarantine'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 5: rater.ps1 neutrality
    # ---------------------------------------------------------------------------------------------
    Test-Case '5. rater.ps1 does not double-escalate on self-yield' {
        Assert-That ($script:PqRaterNeutralOutcomes -ccontains 'self-yield') 'PqRaterNeutralOutcomes must contain self-yield'
        $info = [pscustomobject]@{ numeric = $true; pinned = $false; grade = 55; score = 5; level = 'medium' }
        Assert-Eq (Get-PqEscalatedScore -Info $info -Outcome 'self-yield' -StatusAfter 'Partial' -By 20 -Moved $false) -1 'self-yield Partial'
        Assert-Eq (Get-PqEscalatedScore -Info $info -Outcome 'self-yield' -StatusAfter 'Broken' -By 20 -Moved $false) -1 'self-yield Broken'
        Assert-Eq (Get-PqEscalatedScore -Info $info -Outcome 'self-yield' -StatusAfter 'Broken' -By 20 -Moved $true) -1 'self-yield Broken moved'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 6: loop.ps1 Read-PqPassOutcome, ConvertTo-PqPassEndOutcome, V5 exemption, ticket.complexity
    # ---------------------------------------------------------------------------------------------
    Test-Case '6. loop.ps1 preserves self-yield, maps selfYield, exempts ticket.dropped, and emits same-band ticket.complexity' {
        $pqRepo = Join-Path $scratch 'pq-repo'
        $pqRuns = Join-Path $pqRepo 'temp/spec-queue'
        $null = New-Item -ItemType Directory -Path $pqRuns -Force
        [IO.File]::WriteAllText((Join-Path $pqRepo '.sza-profile.json'), '{"version":"1","projectName":"demo"}', [Text.Encoding]::UTF8)

        # Already Partial -> Partial (unmoved) with self-yield row and exit 0
        $rowSame = '{"id":"S0001","statusBefore":"Partial","statusAfter":"Partial","moved":false,"outcome":"self-yield","exitCode":0,"minutes":1,"finishedAt":"2026-12-21T02:00:00"}'
        [IO.File]::WriteAllText((Join-Path $pqRuns 'runs-p1.jsonl'), "$rowSame`n", [Text.Encoding]::UTF8)
        function Get-PqTicketRecord { param($RepoPath, $Id, $HarnessRoot) return [pscustomobject]@{ id = $Id; status = 'Partial' } }
        $outSame = Read-PqPassOutcome -RepoPath $pqRepo -Instance 'p1' -TicketId 'S0001' -StatusBefore 'Partial' -ChildExitCode 0 -HarnessRoot $harness -JournalOffset 0
        Assert-Eq $outSame.outcome 'self-yield' 'Read-PqPassOutcome must preserve self-yield when already Partial'
        Assert-That (-not $outSame.moved) 'Partial -> Partial moved must be false'

        # Non-zero runner exit must not stay self-yield
        $outNz = Read-PqPassOutcome -RepoPath $pqRepo -Instance 'p1' -TicketId 'S0001' -StatusBefore 'Partial' -ChildExitCode 1 -HarnessRoot $harness -JournalOffset 0
        Assert-Eq $outNz.outcome 'child-failed' 'Read-PqPassOutcome must convert non-zero child exit to child-failed'

        # Mapping
        Assert-Eq (ConvertTo-PqPassEndOutcome 'self-yield') 'selfYield' 'ConvertTo-PqPassEndOutcome self-yield'

        # Get-PqComplexityChange: same-band self-yield raises across all three bands + cross-band + backward compat
        $sameLight = Get-PqComplexityChange 'light' 'light' 'Partial' -Outcome 'self-yield' -FromScore 10 -ToScore 30
        Assert-That ($null -ne $sameLight -and $sameLight.by -ceq 'selfYield' -and $sameLight.direction -ceq 'raise' -and $sameLight.from -ceq 'light' -and $sameLight.to -ceq 'light' -and $sameLight.fromScore -eq 10 -and $sameLight.score -eq 30 -and $sameLight.scale -eq 100) 'same-band light self-yield event'
        $sameMed = Get-PqComplexityChange 'medium' 'medium' 'Broken' -Outcome 'self-yield' -FromScore 45 -ToScore 65
        Assert-That ($null -ne $sameMed -and $sameMed.by -ceq 'selfYield' -and $sameMed.score -eq 65 -and $sameMed.fromScore -eq 45 -and $sameMed.scale -eq 100) 'same-band medium self-yield event'
        $sameHard = Get-PqComplexityChange 'hard' 'hard' 'Partial' -Outcome 'self-yield' -FromScore 75 -ToScore 100
        Assert-That ($null -ne $sameHard -and $sameHard.by -ceq 'selfYield' -and $sameHard.score -eq 100 -and $sameHard.fromScore -eq 75 -and $sameHard.scale -eq 100) 'same-band hard self-yield event'
        $cross = Get-PqComplexityChange 'light' 'medium' 'In Progress' -Outcome 'self-yield' -FromScore 35 -ToScore 55
        Assert-That ($null -ne $cross -and $cross.by -ceq 'selfYield' -and $cross.from -ceq 'light' -and $cross.to -ceq 'medium' -and $cross.score -eq 55 -and $cross.fromScore -eq 35) 'cross-band self-yield event'

        # Non-self-yield and 3-arg backward compat
        Assert-That ($null -eq (Get-PqComplexityChange 'light' 'light' 'Partial')) '3-arg same band stays null'
        $compat = Get-PqComplexityChange 'light' 'medium' 'In Progress'
        Assert-That ($null -ne $compat -and $compat.by -ceq 'planPass' -and $compat.direction -ceq 'raise') '3-arg cross-band stays planPass'
        Assert-That ($null -eq (Get-PqComplexityChange 'light' 'light' 'Partial' -Outcome 'self-yield' -FromScore 35 -ToScore 35)) 'unraised self-yield returns null'

        # V5 exemption and Start-PqLoop wiring
        $loopText = [IO.File]::ReadAllText((Join-Path $harness 'portfolio/lib/loop.ps1'), [Text.Encoding]::UTF8)
        Assert-That ($loopText.Contains("@('limit-hit', 'provider-error', 'self-yield')")) 'V5 must exempt self-yield from exclude / ticket.dropped'
        Assert-That ($loopText.Contains('-Outcome ([string]$outcomeRes.outcome) -FromScore $ticketScore -ToScore (Get-PqInfoGrade $afterInfo)')) 'Start-PqLoop must pass self-yield grade fields to Get-PqComplexityChange'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 7: analysis.ps1 Get-PqRunStats, PQ-ADOPT01, and Compare-PqRuns
    # ---------------------------------------------------------------------------------------------
    Test-Case '7. analysis.ps1 excludes self-yield from okShare denominator and avoids null->0 coercion' {
        $rows = @(
            [pscustomobject]@{ outcome = 'ok'; moved = $true; minutes = 4 }
            [pscustomobject]@{ outcome = 'child-failed'; moved = $false; minutes = 3 }
            [pscustomobject]@{ outcome = 'self-yield'; moved = $false; minutes = 2 }
            [pscustomobject]@{ outcome = 'self-yield'; moved = $true; minutes = 5 }
        )
        $st = Get-PqRunStats $rows
        Assert-Eq $st.n 4 'n'
        Assert-Eq $st.ok 1 'ok'
        Assert-Eq $st.selfYield 2 'selfYield'
        Assert-Eq $st.okShare 50 'okShare = 1 / (4 - 2) * 100'
        Assert-Eq $st.movedShare 50 'movedShare = 2 / 4 * 100'

        $onlySy = @(
            [pscustomobject]@{ outcome = 'self-yield'; moved = $false; minutes = 2 }
            [pscustomobject]@{ outcome = 'self-yield'; moved = $false; minutes = 3 }
        )
        $stOnly = Get-PqRunStats $onlySy
        Assert-Eq $stOnly.selfYield 2 'all-self-yield count'
        Assert-That ($null -eq $stOnly.okShare) 'okShare must be $null when judged == 0'

        # PQ-ADOPT01 must not flag a 20-row repo with 20 self-yield rows as 0% okShare
        $adoptRuns = @(
            for ($i = 0; $i -lt 20; $i++) { [pscustomobject]@{ repo = 'alpha'; id = "A$i"; outcome = 'ok'; moved = $true; minutes = 1; finishedAt = '2026-12-21T01:00:00' } }
            for ($i = 0; $i -lt 20; $i++) { [pscustomobject]@{ repo = 'beta'; id = "B$i"; outcome = 'self-yield'; moved = $false; minutes = 1; finishedAt = '2026-12-21T01:00:00' } }
        )
        $findings = @(Get-PqFindings -Runs $adoptRuns -Events @() -Gaps @() -Bad 0)
        Assert-That (@($findings | Where-Object { $_.fid -ceq 'PQ-ADOPT01' }).Count -eq 0) 'all-self-yield repo must not trigger PQ-ADOPT01'

        # Compare-PqRuns must return no evidence when one group has null okShare
        $cmpRuns = @(
            for ($i = 0; $i -lt 5; $i++) { [pscustomobject]@{ model = 'm1'; outcome = 'ok'; moved = $true; minutes = 1 } }
            for ($i = 0; $i -lt 5; $i++) { [pscustomobject]@{ model = 'm2'; outcome = 'self-yield'; moved = $false; minutes = 1 } }
        )
        $cmp = Compare-PqRuns -Runs $cmpRuns -By 'model'
        Assert-Eq $cmp.verdict 'no evidence' 'Compare-PqRuns must not coerce null okShare to 0'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 8: PortfolioState.vb parity
    # ---------------------------------------------------------------------------------------------
    Test-Case '8. PortfolioState.vb includes self-yield in IdleNeutralOutcomes and returns neutral in ClassifyPassOutcome' {
        $psVb = [IO.File]::ReadAllText((Join-Path $harness 'portfolio/gui/src/PortfolioState.vb'), [Text.Encoding]::UTF8)
        $idleMatch = [regex]::Match($psVb, 'IdleNeutralOutcomes\s+As\s+String\(\)\s*=\s*\{[^}]*"self-yield"[^}]*\}')
        Assert-That $idleMatch.Success 'IdleNeutralOutcomes must include "self-yield"'
        $fnStart = $psVb.IndexOf('Public Shared Function ClassifyPassOutcome', [StringComparison]::Ordinal)
        Assert-That ($fnStart -ge 0) 'ClassifyPassOutcome not found'
        $fnEnd = $psVb.IndexOf('End Function', $fnStart, [StringComparison]::Ordinal)
        Assert-That ($fnEnd -gt $fnStart) 'ClassifyPassOutcome End Function not found'
        $fnBody = $psVb.Substring($fnStart, $fnEnd - $fnStart)
        $syPos = $fnBody.IndexOf('"self-yield"', [StringComparison]::Ordinal)
        $movedPos = $fnBody.IndexOf('If moved OrElse', [StringComparison]::Ordinal)
        Assert-That ($syPos -ge 0 -and $movedPos -gt $syPos -and $fnBody.Contains('Return "neutral"')) 'ClassifyPassOutcome must return "neutral" for "self-yield" before moved/ok check'
    }
} finally {
    $env:SZA_PROJECT_ROOT = $savedProjectRoot
    $env:SZA_PROFILE_PATH = $savedProfilePath
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "self-yield-outcome: $run case(s), $passed passed, $failed failed"
if ($failed -gt 0) { exit 1 } else { exit 0 }
