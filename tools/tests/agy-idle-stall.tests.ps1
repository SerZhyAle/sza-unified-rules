#requires -Version 7.0
<#
.SYNOPSIS
    Tests for CANONR-0456 (TASK-FLOW 0.67): early detection and neutral classification of agy.exe idle background-task stalls.
    Cases:
      1. Pure stall monitor: stderr marker detection, split chunks, grace boundary, duplicate idle lines, non-marker stderr reset.
      2. Pure stall monitor: stdout growth and transcript growth clear active stall; normal silence and disabled grace never trigger.
      3. Find-AgySessionTranscript: matches by session UUID first, falls back to ticket + repo root, ignores foreign/old sessions, honours SZA_AGY_BRAIN_ROOT.
      4. Neutral classification & mapping: Resolve-RunOutcome, _idle-runs, offer-limit (thrash & unmoved-minutes quarantine), rater escalation, loop mapping (ConvertTo-PqPassEndOutcome & Read-PqPassOutcome), probe result, PQShell parity, runner wiring.
      5. Live stream capture + stall kill against a real hanging child emitting the agy stderr marker (terminated early, stderr preserved).
      6. Live stream capture + transcript growth clearing stall against a real child whose transcript advances before grace expiry.
      7. CANONR-1178: transcript write just before / just after the marker keeps it armed; growing and silent task logs; kept pass log.
    Touches only a throwaway scratch directory under %TEMP%.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$batch = Join-Path $harness 'batch/run-spec-queue.ps1'

. (Join-Path $harness 'batch/_idle-stall.ps1')
. (Join-Path $harness 'batch/_idle-runs.ps1')
. (Join-Path $harness 'portfolio/lib/paths.ps1')
. (Join-Path $harness 'portfolio/lib/events.ps1')
. (Join-Path $harness 'portfolio/lib/registry.ps1')
. (Join-Path $harness 'portfolio/lib/ledger-watch.ps1')
. (Join-Path $harness 'portfolio/lib/picker.ps1')
. (Join-Path $harness 'portfolio/lib/agents.ps1')
. (Join-Path $harness 'portfolio/lib/loop.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Reason) { if (-not $Condition) { throw $Reason } }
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

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('agy-idle-stall-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $scratch -Force

$savedProjectRoot = $env:SZA_PROJECT_ROOT
$savedProfilePath = $env:SZA_PROFILE_PATH
$savedBrainRoot = $env:SZA_AGY_BRAIN_ROOT

try {
    # ---------------------------------------------------------------------------------------------
    # CASE 1: Pure stall monitor - marker detection, split chunks, grace boundary, duplicate lines
    # ---------------------------------------------------------------------------------------------
    Test-Case '1. stall monitor detects marker (incl. split chunk), respects grace, ignores duplicate idle lines' {
        $t0 = [datetime]::new(2026, 12, 14, 12, 0, 0, [DateTimeKind]::Utc)
        $m = New-IdleStallMonitor

        $r1 = Update-IdleStallMonitor -State $m -NowUtc $t0 -StderrChars 29 -StderrNewText 'root agent idle; waiting for ' -StderrLastWriteUtc $t0 -GraceMinutes 8
        Assert-That (-not $r1.MarkerActive -and -not $r1.Stalled) 'partial line must not activate marker'

        $r2 = Update-IdleStallMonitor -State $m -NowUtc $t0.AddSeconds(5) -StderrChars 62 -StderrNewText "12 background task(s) to finish`n" -StderrLastWriteUtc $t0.AddSeconds(5) -GraceMinutes 8
        Assert-That ($r2.MarkerActive -and -not $r2.Stalled) 'completed split line must activate marker without firing early'
        Assert-That ($r2.MatchedLine -eq 'root agent idle; waiting for 12 background task(s) to finish') "unexpected matched line: $($r2.MatchedLine)"

        $r3 = Update-IdleStallMonitor -State $m -NowUtc $t0.AddMinutes(4) -StderrChars 62 -GraceMinutes 8
        Assert-That ($r3.MarkerActive -and -not $r3.Stalled) 'must not fire at 4 min for 8 min grace'

        # Duplicate idle-waiting line on stderr must NOT reset quiet timer
        $r4 = Update-IdleStallMonitor -State $m -NowUtc $t0.AddMinutes(6) -StderrChars 124 -StderrNewText "root agent idle; waiting for 12 background task(s) to finish`n" -StderrLastWriteUtc $t0.AddMinutes(6) -GraceMinutes 8
        Assert-That ($r4.MarkerActive -and -not $r4.Stalled) 'duplicate line at 6 min must keep marker active'

        $r5 = Update-IdleStallMonitor -State $m -NowUtc $t0.AddMinutes(8).AddSeconds(5) -StderrChars 124 -GraceMinutes 8
        Assert-That ($r5.Stalled -and $r5.QuietMinutes -ge 8.0) "expected stall at 8m05s, got stalled=$($r5.Stalled) quiet=$($r5.QuietMinutes)"

        # Non-marker stderr line resets the quiet clock
        $m2 = New-IdleStallMonitor
        $null = Update-IdleStallMonitor -State $m2 -NowUtc $t0 -StderrChars 58 -StderrNewText "root agent idle; waiting for 1 background task(s) to finish`n" -StderrLastWriteUtc $t0 -GraceMinutes 8
        $null = Update-IdleStallMonitor -State $m2 -NowUtc $t0.AddMinutes(6) -StderrChars 80 -StderrNewText "still compiling step 2`n" -StderrLastWriteUtc $t0.AddMinutes(6) -GraceMinutes 8
        $rNotYet = Update-IdleStallMonitor -State $m2 -NowUtc $t0.AddMinutes(10) -StderrChars 80 -GraceMinutes 8
        Assert-That ($rNotYet.MarkerActive -and -not $rNotYet.Stalled) 'non-marker stderr at 6m should push stall deadline to 14m'
        $rNow = Update-IdleStallMonitor -State $m2 -NowUtc $t0.AddMinutes(14) -StderrChars 80 -GraceMinutes 8
        Assert-That $rNow.Stalled 'should stall 8m after non-marker stderr stopped'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 2: Activity clears stall; normal silence and disabled grace never trigger
    # ---------------------------------------------------------------------------------------------
    Test-Case '2. stdout or transcript growth clears stall; silence without marker and disabled grace stay clear' {
        $t0 = [datetime]::new(2026, 12, 14, 13, 0, 0, [DateTimeKind]::Utc)

        $mSilent = New-IdleStallMonitor
        $rs = Update-IdleStallMonitor -State $mSilent -NowUtc $t0.AddMinutes(30) -StdoutChars 10 -StderrChars 0 -GraceMinutes 8
        Assert-That (-not $rs.Stalled -and -not $rs.MarkerActive) 'normal silence without idle marker must not stall'

        $mTx = New-IdleStallMonitor
        $null = Update-IdleStallMonitor -State $mTx -NowUtc $t0 -StderrChars 58 -StderrNewText "root agent idle; waiting for 1 background task(s) to finish`n" -StderrLastWriteUtc $t0 -TranscriptLength 1200 -TranscriptLastWriteUtc $t0.AddSeconds(-10) -GraceMinutes 8
        Assert-That $mTx.markerActive 'marker should be active initially'
        $rResumed = Update-IdleStallMonitor -State $mTx -NowUtc $t0.AddMinutes(3) -StderrChars 58 -TranscriptLength 2400 -TranscriptLastWriteUtc $t0.AddMinutes(3) -GraceMinutes 8
        Assert-That (-not $rResumed.MarkerActive -and -not $rResumed.Stalled) 'transcript growth must clear idle-waiting marker'
        $rLater = Update-IdleStallMonitor -State $mTx -NowUtc $t0.AddMinutes(20) -StderrChars 58 -TranscriptLength 2400 -TranscriptLastWriteUtc $t0.AddMinutes(3) -GraceMinutes 8
        Assert-That (-not $rLater.Stalled) 'cleared stall must not re-fire later without a new marker'

        $mOut = New-IdleStallMonitor
        $null = Update-IdleStallMonitor -State $mOut -NowUtc $t0 -StderrChars 58 -StderrNewText "root agent idle; waiting for 1 background task(s) to finish`n" -StderrLastWriteUtc $t0 -GraceMinutes 8
        $rOut = Update-IdleStallMonitor -State $mOut -NowUtc $t0.AddMinutes(2) -StdoutChars 40 -StdoutLastWriteUtc $t0.AddMinutes(2) -StderrChars 58 -GraceMinutes 8
        Assert-That (-not $rOut.MarkerActive -and -not $rOut.Stalled) 'stdout growth must clear idle-waiting marker'

        $mOff = New-IdleStallMonitor
        $null = Update-IdleStallMonitor -State $mOff -NowUtc $t0 -StderrChars 58 -StderrNewText "root agent idle; waiting for 1 background task(s) to finish`n" -StderrLastWriteUtc $t0 -GraceMinutes 0
        $rOff = Update-IdleStallMonitor -State $mOff -NowUtc $t0.AddMinutes(60) -StderrChars 58 -GraceMinutes 0
        Assert-That (-not $rOff.Stalled) 'GraceMinutes <= 0 must disable stall firing'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 3: Find-AgySessionTranscript discovery with isolated brain root
    # ---------------------------------------------------------------------------------------------
    Test-Case '3. Find-AgySessionTranscript matches session UUID first, falls back to ticket+repo, skips foreign/old' {
        $brain = Join-Path $scratch 'brain'
        $repoFake = Join-Path $scratch 'repo-demo'
        $null = New-Item -ItemType Directory -Path $repoFake -Force
        $now = [datetime]::UtcNow
        $sidMine = '11111111-1111-1111-1111-111111111111'
        $sidOther = '22222222-2222-2222-2222-222222222222'

        function Write-FakeTx([string]$ConvId, [datetime]$CreatedUtc, [string]$Content) {
            $dir = Join-Path $brain "$ConvId/.system_generated/logs"
            $null = New-Item -ItemType Directory -Path $dir -Force
            $path = Join-Path $dir 'transcript_full.jsonl'
            $row = (@{ type = 'USER_INPUT'; created_at = $CreatedUtc.ToString('o'); content = $Content } | ConvertTo-Json -Compress)
            [IO.File]::WriteAllText($path, "$row`n", [Text.Encoding]::UTF8)
            return $path
        }

        $pOld = Write-FakeTx 'conv-old' $now.AddHours(-2) "Ticket S0099 in $repoFake reserved under id $sidMine"
        [IO.File]::SetLastWriteTimeUtc($pOld, $now.AddHours(-2))
        $null = Write-FakeTx 'conv-foreign' $now "Ticket S0099 in $repoFake reserved under id $sidOther"
        $pMine = Write-FakeTx 'conv-mine' $now "Ticket S0099 in $repoFake reserved under id $sidMine"

        $env:SZA_AGY_BRAIN_ROOT = $brain
        $found = Find-AgySessionTranscript -TicketId 'S0099' -RepoRoot $repoFake -Since $now.AddSeconds(-5) -SessionId $sidMine
        Assert-That ($found -eq $pMine) "expected session-matched $pMine, got $found"

        $pFallback = Write-FakeTx 'conv-fb' $now "Work ticket S0100 in $repoFake"
        $foundFb = Find-AgySessionTranscript -TicketId 'S0100' -RepoRoot $repoFake -Since $now.AddSeconds(-5) -SessionId '55555555-5555-5555-5555-555555555555' -BrainRoot $brain
        Assert-That ($foundFb -eq $pFallback) "expected fallback $pFallback, got $foundFb"

        $foundNone = Find-AgySessionTranscript -TicketId 'S0099' -RepoRoot $repoFake -Since $now.AddSeconds(-5) -SessionId '33333333-3333-3333-3333-333333333333' -BrainRoot $brain
        Assert-That ($null -eq $foundNone) "foreign session transcript must not match, got $foundNone"
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 4: Neutrality across Resolve-RunOutcome, _idle-runs, offer-limit, rater, loop, agents, PQShell
    # ---------------------------------------------------------------------------------------------
    Test-Case '4. idle-stall is preserved, maps to idleStall, and stays neutral in idle hold, quarantine, and escalation' {
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($batch, [ref]$tokens, [ref]$errors)
        Assert-That ($errors.Count -eq 0) "run-spec-queue.ps1 parse errors: $($errors.Count)"
        $resolveAst = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Resolve-RunOutcome' }, $false)
        . ([scriptblock]::Create($resolveAst.Extent.Text))

        $v1 = Resolve-RunOutcome -Outcome 'idle-stall' -ExitCode 1 -StatusBefore 'Draft' -StatusAfter 'Draft' -ElapsedSeconds 500
        Assert-That ($v1.Outcome -ceq 'idle-stall' -and -not $v1.Moved) "expected idle-stall/False, got $($v1.Outcome)/$($v1.Moved)"
        $v2 = Resolve-RunOutcome -Outcome 'idle-stall' -ExitCode 1 -StatusBefore 'Draft' -StatusAfter 'In Progress' -ElapsedSeconds 500
        Assert-That ($v2.Outcome -ceq 'idle-stall' -and $v2.Moved) "expected idle-stall/True, got $($v2.Outcome)/$($v2.Moved)"
        $vLim = Resolve-RunOutcome -Outcome 'idle-stall' -ExitCode 1 -StatusBefore 'Draft' -StatusAfter 'Draft' -ElapsedSeconds 500 -LimitHit
        Assert-That ($vLim.Outcome -ceq 'limit-hit') "LimitHit must override idle-stall, got $($vLim.Outcome)"
        $vErr = Resolve-RunOutcome -Outcome 'idle-stall' -ExitCode 1 -StatusBefore 'Draft' -StatusAfter 'Draft' -ElapsedSeconds 500 -ProviderErrorHit
        Assert-That ($vErr.Outcome -ceq 'provider-error') "ProviderErrorHit must override idle-stall, got $($vErr.Outcome)"

        # _idle-runs.ps1 + Read-PqPassOutcome over a throwaway repo journal
        $idleRepo = Join-Path $scratch 'idle-repo'
        $runsDir = Join-Path $idleRepo 'temp/spec-queue'
        $planDir = Join-Path $idleRepo 'PLAN'
        $null = New-Item -ItemType Directory -Path $runsDir -Force
        $null = New-Item -ItemType Directory -Path $planDir -Force
        [IO.File]::WriteAllText((Join-Path $idleRepo '.sza-profile.json'), '{"version":"1","projectName":"demo"}', [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText((Join-Path $planDir 'spec-catalog.jsonl'), '{"id":"S0001","name":"demo","status":"Draft","file":"PLAN/S0001_demo.md"}' + "`n", [Text.Encoding]::UTF8)
        $jLines = @(
            '{"id":"S0001","statusBefore":"Draft","statusAfter":"Draft","moved":false,"outcome":"idle-stall","minutes":9,"finishedAt":"2026-12-14T10:00:00"}'
            '{"id":"S0001","statusBefore":"Draft","statusAfter":"Draft","moved":false,"outcome":"idle-stall","minutes":9,"finishedAt":"2026-12-14T10:15:00"}'
            '{"id":"S0001","statusBefore":"Draft","statusAfter":"Draft","moved":false,"outcome":"idle-stall","minutes":9,"finishedAt":"2026-12-14T10:30:00"}'
        )
        [IO.File]::WriteAllLines((Join-Path $runsDir 'runs-a.jsonl'), $jLines, [Text.Encoding]::UTF8)
        $env:SZA_PROJECT_ROOT = $idleRepo
        $env:SZA_PROFILE_PATH = $null
        Reset-SzaProfileCache
        Clear-IdleRunCache
        $series = Get-IdleRunSeries -Id 'S0001' -Refresh
        Assert-That ($series.Count -eq 0 -and -not (Test-IdleRunHeld -Id 'S0001' -Series $series)) "idle-stall must not hold ticket (count=$($series.Count))"
        Assert-That ((Get-PreviousRunOutcome -Id 'S0001') -ceq '') 'Get-PreviousRunOutcome must step over idle-stall'

        # Read-PqPassOutcome preserves idle-stall even on non-zero child exit code (stub ledger subprocess lookup to stay fast)
        function Get-PqTicketRecord { param($RepoPath, $Id, $HarnessRoot) return [pscustomobject]@{ id = $Id; status = 'Draft' } }
        $pqRes = Read-PqPassOutcome -RepoPath $idleRepo -Instance 'a' -TicketId 'S0001' -StatusBefore 'Draft' -ChildExitCode 1 -HarnessRoot $harness -JournalOffset 0
        Assert-That ($pqRes.outcome -ceq 'idle-stall') "Read-PqPassOutcome must preserve idle-stall on non-zero child exit, got $($pqRes.outcome)"

        # offer-limit.ps1: excluded from stuck offers and >90m unmoved-minutes quarantine
        $qRows = @(
            [pscustomobject]@{ statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'idle-stall'; minutes = 50; finishedAt = '2026-12-14T10:00:00' }
            [pscustomobject]@{ statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'idle-stall'; minutes = 50; finishedAt = '2026-12-14T11:00:00' }
            [pscustomobject]@{ statusBefore = 'Draft'; statusAfter = 'Draft'; outcome = 'idle-stall'; minutes = 50; finishedAt = '2026-12-14T12:00:00' }
        )
        Assert-That ($null -eq (Get-PqStuckOffers -Rows $qRows)) 'idle-stall must not count as stuck offers'
        Assert-That ($null -eq (Get-PqQuarantineEval -Rows $qRows)) 'idle-stall must not trigger unmoved-minutes quarantine'

        # rater.ps1: no complexity escalation on idle-stall (even if Broken)
        $info = [pscustomobject]@{ numeric = $true; pinned = $false; score = 4; level = 'medium' }
        Assert-That ((Get-PqEscalatedScore -Info $info -Outcome 'idle-stall' -StatusAfter 'Draft' -By 2 -Moved $false) -eq -1) 'idle-stall must not escalate'
        Assert-That ((Get-PqEscalatedScore -Info $info -Outcome 'idle-stall' -StatusAfter 'Broken' -By 2 -Moved $false) -eq -1) 'idle-stall must not escalate even on Broken'

        # loop.ps1 & agents.ps1
        Assert-That ((ConvertTo-PqPassEndOutcome 'idle-stall') -ceq 'idleStall') 'pass.end outcome mapping must return idleStall'
        Assert-That ((Get-PqProbeResult 0 $false $false 'idle-stall') -ceq 'error') 'probe result for idle-stall must be error'

        # PQShell parity & runner wiring
        $psVb = [IO.File]::ReadAllText((Join-Path $harness 'portfolio/gui/src/PortfolioState.vb'), [Text.Encoding]::UTF8)
        Assert-That ($psVb.Contains('"idle-stall"') -and $psVb.Contains('Case "idle-stall"')) 'PortfolioState.vb must include idle-stall in neutral outcomes and ClassifyPassOutcome'

        $runnerText = [IO.File]::ReadAllText($batch, [Text.Encoding]::UTF8)
        Assert-That ($runnerText.Contains('Start-LiveStreamCapture') -and $runnerText.Contains('Update-IdleStallMonitor') -and $runnerText.Contains('$null -eq $statusMovedAt')) 'runner must wire live capture, stall monitor, and status-grace yield'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 5: Live capture + early kill of real hung child emitting agy stderr waiting line
    # ---------------------------------------------------------------------------------------------
    Test-Case '5. live stream capture detects hung child stderr marker, kills tree early, and preserves stderr' {
        $psi = [Diagnostics.ProcessStartInfo]::new('cmd.exe')
        $psi.ArgumentList.Add('/c')
        $psi.ArgumentList.Add('echo root agent idle; waiting for 1 background task(s) to finish 1>&2 & set /p _=')
        $psi.UseShellExecute = $false
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true

        $proc = [Diagnostics.Process]::Start($psi)
        try {
            $outCap = Start-LiveStreamCapture -Reader $proc.StandardOutput
            $errCap = Start-LiveStreamCapture -Reader $proc.StandardError
            $mon = New-IdleStallMonitor
            $offset = 0
            $killed = $false
            $sw = [Diagnostics.Stopwatch]::StartNew()
            while (-not $proc.WaitForExit(40) -and $sw.Elapsed.TotalSeconds -lt 5) {
                $slice = $errCap.GetSlice($offset)
                $offset += $slice.Length
                $ev = Update-IdleStallMonitor -State $mon -NowUtc ([datetime]::UtcNow) `
                    -StdoutChars ($outCap.GetChars()) -StdoutLastWriteUtc ($outCap.GetLastWriteUtc()) `
                    -StderrChars ([long]$offset) -StderrNewText $slice -StderrLastWriteUtc ($errCap.GetLastWriteUtc()) `
                    -GraceMinutes 0.002
                if ($ev.Stalled) {
                    $proc.Kill($true)
                    $killed = $true
                    break
                }
            }
            Assert-That $killed 'expected live monitor to kill hung child within grace window'
            [void]$proc.WaitForExit(3000)
            [void]$errCap.Completion.Wait(3000)
            Assert-That ($errCap.GetText() -match 'root agent idle; waiting for 1 background task\(s\) to finish') "stderr not preserved: $($errCap.GetText())"
        } finally {
            if (-not $proc.HasExited) { $proc.Kill($true) }
            $proc.Dispose()
        }
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 6: Live capture + transcript growth clears stall without killing child
    # ---------------------------------------------------------------------------------------------
    Test-Case '6. live stream capture clears active stall when agy transcript grows before grace expires' {
        $txDir = Join-Path $scratch 'live-tx-brain/conv-live/.system_generated/logs'
        $null = New-Item -ItemType Directory -Path $txDir -Force
        $txPath = Join-Path $txDir 'transcript_full.jsonl'
        $startedUtc = [datetime]::UtcNow
        $sid = '44444444-4444-4444-4444-444444444444'
        $initRow = (@{ type = 'USER_INPUT'; created_at = $startedUtc.ToString('o'); content = "reserved under id $sid" } | ConvertTo-Json -Compress)
        [IO.File]::WriteAllText($txPath, "$initRow`n", [Text.Encoding]::UTF8)

        $psi = [Diagnostics.ProcessStartInfo]::new('cmd.exe')
        $psi.ArgumentList.Add('/c')
        $psi.ArgumentList.Add('echo root agent idle; waiting for 1 background task(s) to finish 1>&2 & set /p _= & exit /b 0')
        $psi.UseShellExecute = $false
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true

        $proc = [Diagnostics.Process]::Start($psi)
        try {
            $outCap = Start-LiveStreamCapture -Reader $proc.StandardOutput
            $errCap = Start-LiveStreamCapture -Reader $proc.StandardError
            $mon = New-IdleStallMonitor
            $offset = 0
            $sawActive = $false
            $clearedByTx = $false
            $stalled = $false
            $foundTx = Find-AgySessionTranscript -TicketId 'S0001' -RepoRoot $scratch -Since $startedUtc -SessionId $sid -BrainRoot (Join-Path $scratch 'live-tx-brain')
            Assert-That ($foundTx -eq $txPath) "expected live transcript $txPath, got $foundTx"

            $sw = [Diagnostics.Stopwatch]::StartNew()
            while (-not $proc.WaitForExit(40) -and $sw.Elapsed.TotalSeconds -lt 5) {
                $slice = $errCap.GetSlice($offset)
                $offset += $slice.Length
                $st = Get-FileGrowthStamp -Path $foundTx
                $ev = Update-IdleStallMonitor -State $mon -NowUtc ([datetime]::UtcNow) `
                    -StdoutChars ($outCap.GetChars()) -StdoutLastWriteUtc ($outCap.GetLastWriteUtc()) `
                    -StderrChars ([long]$offset) -StderrNewText $slice -StderrLastWriteUtc ($errCap.GetLastWriteUtc()) `
                    -TranscriptLength $st.Length -TranscriptLastWriteUtc $st.LastWriteUtc `
                    -GraceMinutes 0.05 -SettleSeconds 0
                if ($ev.Stalled) { $stalled = $true; break }
                if ($ev.MarkerActive -and -not $sawActive) {
                    $sawActive = $true
                    # Simulate background task finishing and root agent appending to transcript
                    [IO.File]::AppendAllText($txPath, '{"type":"PLANNER_RESPONSE","content":"resumed"}' + "`n", [Text.Encoding]::UTF8)
                } elseif ($sawActive -and -not $ev.MarkerActive) {
                    $clearedByTx = $true
                    $proc.StandardInput.Close()
                }
            }
            Assert-That (-not $stalled) 'resumed child must not be marked stalled'
            Assert-That $sawActive 'expected stderr marker to activate monitor'
            Assert-That $clearedByTx 'expected transcript growth to clear active stall marker'
            [void]$proc.WaitForExit(3000)
            Assert-That ($proc.ExitCode -eq 0) "expected clean child exit 0, got $($proc.ExitCode)"
        } finally {
            if (-not $proc.HasExited) { $proc.Kill($true) }
            $proc.Dispose()
        }
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 7: CANONR-1178 - turn-local transcript write, task logs as activity, kept pass log
    # ---------------------------------------------------------------------------------------------
    Test-Case '7. late same-turn transcript write keeps the marker; task-log growth restarts the clock, silence stalls' {
        $t0 = [datetime]::new(2026, 12, 27, 12, 0, 0, [DateTimeKind]::Utc)
        $line = "root agent idle; waiting for 1 background task(s) to finish`n"

        foreach ($offsetMs in @(-200, 200)) {
            foreach ($samePoll in @($true, $false)) {
                $m = New-IdleStallMonitor
                $null = Update-IdleStallMonitor -State $m -NowUtc $t0.AddSeconds(-30) -TranscriptLength 100 -TranscriptLastWriteUtc $t0.AddSeconds(-40)
                $first = @{ State = $m; NowUtc = $t0.AddSeconds(1); StderrChars = 60; StderrNewText = $line; StderrLastWriteUtc = $t0; TranscriptLength = 100; TranscriptLastWriteUtc = $t0.AddSeconds(-40) }
                if ($samePoll) { $first.TranscriptLength = 200; $first.TranscriptLastWriteUtc = $t0.AddMilliseconds($offsetMs) }
                $null = Update-IdleStallMonitor @first
                $null = Update-IdleStallMonitor -State $m -NowUtc $t0.AddSeconds(30) -StderrChars 60 -StderrLastWriteUtc $t0 -TranscriptLength 200 -TranscriptLastWriteUtc $t0.AddMilliseconds($offsetMs)
                $r = Update-IdleStallMonitor -State $m -NowUtc $t0.AddMinutes(9) -StderrChars 60 -StderrLastWriteUtc $t0 -TranscriptLength 200 -TranscriptLastWriteUtc $t0.AddMilliseconds($offsetMs)
                Assert-That $r.Stalled "write at $offsetMs ms (samePoll=$samePoll) must not lose the marker"
            }
        }

        # A growing task log restarts the quiet clock; once silent, the grace runs out.
        $g = New-IdleStallMonitor
        $null = Update-IdleStallMonitor -State $g -NowUtc $t0 -StderrChars 60 -StderrNewText $line -StderrLastWriteUtc $t0 -TaskLogLength 10 -TaskLogLastWriteUtc $t0
        $r7 = Update-IdleStallMonitor -State $g -NowUtc $t0.AddMinutes(7) -StderrChars 60 -TaskLogLength 500 -TaskLogLastWriteUtc $t0.AddMinutes(7)
        $r12 = Update-IdleStallMonitor -State $g -NowUtc $t0.AddMinutes(12) -StderrChars 60 -TaskLogLength 500 -TaskLogLastWriteUtc $t0.AddMinutes(7)
        Assert-That ($r7.MarkerActive -and -not $r12.Stalled) 'growing task log must keep the pass alive with the marker armed'
        $r15 = Update-IdleStallMonitor -State $g -NowUtc $t0.AddMinutes(15) -StderrChars 60 -TaskLogLength 500 -TaskLogLastWriteUtc $t0.AddMinutes(7)
        Assert-That $r15.Stalled 'silent task log must stall after the grace period'

        # Task logs are found beside the transcript.
        $sys = Join-Path $scratch 'stamp/conv/.system_generated'
        $null = New-Item -ItemType Directory -Path (Join-Path $sys 'logs'), (Join-Path $sys 'tasks') -Force
        $tx = Join-Path $sys 'logs/transcript_full.jsonl'
        Assert-That ((Get-AgyTaskLogStamp -TranscriptPath $tx).Length -eq -1) 'no task logs must read -1'
        [IO.File]::WriteAllText((Join-Path $sys 'tasks/task-1.log'), 'abc')
        [IO.File]::WriteAllText((Join-Path $sys 'tasks/task-2.log'), 'de')
        Assert-That ((Get-AgyTaskLogStamp -TranscriptPath $tx).Length -eq 5) 'task log lengths must be summed'

        # Only idle-stall and ceiling-hit logs are kept.
        $log = Join-Path $scratch 'run/S0001.log'
        Assert-That ($null -eq (Save-IdleStallPassLog -LogFile $log -Outcome 'ok' -Body 'x')) 'ok must not be kept'
        $kept = Save-IdleStallPassLog -LogFile $log -Outcome 'idle-stall' -Body 'evidence'
        Assert-That ($kept -and [IO.File]::ReadAllText($kept).Contains('evidence')) 'idle-stall log must be kept'
    }
} finally {
    $env:SZA_PROJECT_ROOT = $savedProjectRoot
    $env:SZA_PROFILE_PATH = $savedProfilePath
    $env:SZA_AGY_BRAIN_ROOT = $savedBrainRoot
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "agy-idle-stall: $run case(s), $passed passed, $failed failed"
if ($failed -gt 0) { exit 1 } else { exit 0 }
