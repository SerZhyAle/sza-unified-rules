#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for CANONR-0389: quiz attended DO guard, pq brief DO deduplication, pq report transitions, and pq doctor streaming/parallelism.

.DESCRIPTION
    Runs over throwaway repositories and a throwaway portfolio root in temp; the real registry and ledgers are never read or written.

      1. Quiz attended DO guard: BlockQuestions restore is refused when newest Quiz decisions defers a DO to an
         attended run and Owner inputs lacks done/dropped with a result; accepts restore once marked with a result;
         ignores stale pre-entry blocks and Q: entries.
      2. Write-PqBriefQuestions: splits status-note DO items on `; DO:`, leads with them, deduplicates via
         Get-QuizShareKey, and folds distinct older open spec DO lines into `(+N older open DO lines in the spec)`.
      3. Get-PqStatusFigures: computes entered/left per gate from `ticket.transition` events split by `d.actor`, and
         falls back to run rows when no `ticket.transition` events are present.
      4. pq doctor streaming and bounded parallelism: missing-directory repo fast-fails, fast repos emit before a
         slow repo finishes, peak active children respects -MaxParallel, summary and exit code match, and
         Start-PqRepoChild / Complete-PqRepoChild handle a real child process.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$HarnessRoot = Join-Path $SourceRoot 'tools\harness'
$PortfolioLib = Join-Path $HarnessRoot 'portfolio\lib'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string] $Label) {
    if ($Actual -cne $Expected) { throw "$Label`: expected '$Expected', got '$Actual'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

function Write-Utf8([string] $Path, [string] $Text) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-canonr0389-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($scratch)

$savedPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$savedInSync = $env:SZA_PQ_IN_SYNC
$savedClaudeConfig = $env:SZA_CLAUDE_CONFIG
$savedDeliveryRoot = $env:SZA_DELIVERY_ROOT
$savedProjectRoot = $env:SZA_PROJECT_ROOT
$savedProfilePath = $env:SZA_PROFILE_PATH

# Load shared harness libraries once in this process.
. (Join-Path $HarnessRoot 'spec_catalog\_quiz-questions.ps1')
. (Join-Path $PortfolioLib 'paths.ps1')
. (Join-Path $PortfolioLib 'events.ps1')
. (Join-Path $PortfolioLib 'delivery.ps1')
. (Join-Path $PortfolioLib 'registry.ps1')
. (Join-Path $PortfolioLib 'queue-file.ps1')
. (Join-Path $PortfolioLib 'health.ps1')
. (Join-Path $PortfolioLib 'picker.ps1')
. (Join-Path $PortfolioLib 'agents.ps1')
. (Join-Path $PortfolioLib 'ledger-watch.ps1')
. (Join-Path $PortfolioLib 'brief.ps1')
. (Join-Path $PortfolioLib 'analysis.ps1')
. (Join-Path $PortfolioLib 'doctor.ps1')

try {
    $env:SZA_PROJECT_ROOT = $null
    $env:SZA_PROFILE_PATH = $null
    Run-Case '1 quiz attended DO guard refuses deferred unmarked/result-less DO and accepts done with result' {
        $repo = Join-Path $scratch 'quiz-guard'
        Write-Utf8 (Join-Path $repo '.sza-profile.json') '{}'
        $ledger = Join-Path $repo 'PLAN/spec-catalog.jsonl'
        $specPath = Join-Path $repo 'PLAN/S0001_guard.md'
        $row = [ordered]@{
            id = 'S0001'; name = 'guard'; status = 'BlockQuestions'; priority = 50
            file = 'PLAN/S0001_guard.md'; created = '2026-12-10'; updated = '2026-12-11 09:00'
            statusNote = 'DO: Verify Play Console setting'
        }
        Write-Utf8 $ledger ((ConvertTo-Json -InputObject $row -Compress) + "`n")
        $baseSpec = @"
# S0001_guard

**Status:** BlockQuestions
**Status note:** DO: Verify Play Console setting
<!-- BlockQuestions entered: 2026-12-11 -->

### 3.3 Owner inputs (Approval gate)
- **DO:** Verify Play Console setting

### Quiz decisions (2026-12-11, /sq --all)
- DO: Verify Play Console setting -> "Agent does it" (the agent will do it in the same attended run)
"@
        Write-Utf8 $specPath $baseSpec
        $updater = Join-Path $HarnessRoot 'spec_catalog\update.ps1'
        $env:SZA_PQ_IN_SYNC = '1'
        Push-Location $repo
        try {
            $out1 = @(& $pwshExe -NoProfile -File $updater -Id S0001 -Status 'In Progress' 2>&1)
            $code1 = $LASTEXITCODE
            Assert-Equal $code1 1 'deferred unmarked DO exit code'
            Assert-That (($out1 -join "`n") -match 'deferred to a later attended run') "expected deferral refusal, got: $($out1 -join ' | ')"

            # Mark done without ': <result>' -> still refused by the deferred-DO guard.
            Write-Utf8 $specPath ($baseSpec.Replace('- **DO:** Verify Play Console setting', '- **DO:** Verify Play Console setting - done 2026-12-11'))
            $out2 = @(& $pwshExe -NoProfile -File $updater -Id S0001 -Status 'In Progress' 2>&1)
            $code2 = $LASTEXITCODE
            Assert-Equal $code2 1 'deferred DO marked done without result exit code'
            Assert-That (($out2 -join "`n") -match 'deferred to a later attended run') "expected deferral refusal without result, got: $($out2 -join ' | ')"

            # Mark done with observed result -> restore accepted.
            Write-Utf8 $specPath ($baseSpec.Replace('- **DO:** Verify Play Console setting', '- **DO:** Verify Play Console setting - done 2026-12-11: verified in Play Console'))
            $out3 = @(& $pwshExe -NoProfile -File $updater -Id S0001 -Status 'In Progress' 2>&1)
            $code3 = $LASTEXITCODE
            Assert-Equal $code3 0 "restore with result failed: $($out3 -join ' | ')"
            $updatedRow = [IO.File]::ReadAllText($ledger).Trim() | ConvertFrom-Json
            Assert-Equal $updatedRow.status 'In Progress' 'restored ledger status'
        }
        finally {
            Pop-Location
        }

        # Direct helper checks: phrasing variants, dropped with reason, stale pre-entry block, Q: entry.
        $linesSitting = @(
            '<!-- BlockQuestions entered: 2026-12-11 -->',
            '### 3.3 Owner inputs',
            '- **DO:** Capture watch screenshot - done 2026-12-10: old run',
            '### Quiz decisions (2026-12-10)',
            '- DO: Old item -> next attended sitting',
            '### Quiz decisions (2026-12-11)',
            '- DO: Capture watch screenshot -> next attended sitting',
            '- Q: Use attended mode? -> yes, in an attended session'
        )
        $open1 = @(Get-OpenQuizItems -Note 'Q: Use attended mode?' -Updated '2026-12-11 10:00' -Lines $linesSitting)
        Assert-That (@($open1 | Where-Object { $_ -like '*Capture watch screenshot*deferred*' }).Count -eq 1) "sitting deferral missed: $($open1 -join '; ')"
        Assert-That (@($open1 | Where-Object { $_ -like '*Old item*' }).Count -eq 0) 'stale pre-entry decision block must be ignored'
        Assert-That (@($open1 | Where-Object { $_ -like '*Use attended mode*' -and $_ -like '*deferred*' }).Count -eq 0) 'Q: entry must not trigger DO deferral'

        $linesDropped = @(
            '<!-- BlockQuestions entered: 2026-12-11 -->',
            '### 3.3 Owner inputs',
            '- **DO:** Capture watch screenshot - dropped 2026-12-11: not needed anymore',
            '### Quiz decisions (2026-12-11)',
            '- DO: Capture watch screenshot -> in an attended session'
        )
        $open2 = @(Get-OpenQuizItems -Note '' -Updated '2026-12-11 10:00' -Lines $linesDropped)
        Assert-Equal $open2.Count 0 "dropped with reason should clear deferral: $($open2 -join '; ')"
    }

    Run-Case '2 pq brief deduplicates DO lines and folds older open spec DO lines' {
        $briefRoot = Join-Path $scratch 'brief-repo'
        Write-Utf8 (Join-Path $briefRoot 'PLAN/STRMOB-0048_test.md') @"
# STRMOB-0048
<!-- BlockQuestions entered: 2026-12-10 -->
### 3.3 Owner inputs (Approval gate)
- **DO:** Publish the 7 pending already-implemented sites for G3 verification
- **DO:** Build or install Windows Share Manager carrying fms-lite:FMSWIN-0681 and run one broadcast

### Questions (v1, 2026-12-10)
- DO: Publish the 7 pending already-implemented sites for G3 verification
- DO: Build or install Windows Share Manager carrying fms-lite:FMSWIN-0681 and run one broadcast
"@
        Write-Utf8 (Join-Path $briefRoot 'PLAN/ALPHAX-0001_norm.md') @"
# ALPHAX-0001
<!-- BlockQuestions entered: 2026-12-10 -->
### 3.3 Owner inputs (Approval gate)
- **DO:** Sign in to console for ``ALPHAX-0001``
"@
        Write-Utf8 (Join-Path $briefRoot 'PLAN/ALPHAX-0002_qonly.md') @"
# ALPHAX-0002
<!-- BlockQuestions entered: 2026-12-10 -->
### 3.3 Owner inputs (Approval gate)
- **DO:** Pair the watch over ADB
### Questions (v1, 2026-12-10)
- Q: Ship both flavors together?
- DO: Pair the watch over ADB
"@
        $reg = [pscustomobject]@{
            repos = @(
                [pscustomobject]@{ key = 'streams-mob'; path = $briefRoot },
                [pscustomobject]@{ key = 'alpha'; path = $briefRoot }
            )
        }
        $questions = [pscustomobject]@{
            count = 3
            tickets = @(
                [pscustomobject]@{
                    repo = 'streams-mob'; id = 'STRMOB-0048'; updated = '2026-12-10 09:00'
                    file = 'PLAN/STRMOB-0048_test.md'
                    note = 'DO: Publish the 5 remaining G3 sites; DO: Build Share Manager carrying fms-lite:FMSWIN-0681 and run broadcast'
                },
                [pscustomobject]@{
                    repo = 'alpha'; id = 'ALPHAX-0001'; updated = '2026-12-10 09:00'
                    file = 'PLAN/ALPHAX-0001_norm.md'
                    note = 'DO: Sign in to console for alpha:ALPHAX-0001.'
                },
                [pscustomobject]@{
                    repo = 'alpha'; id = 'ALPHAX-0002'; updated = '2026-12-10 09:00'
                    file = 'PLAN/ALPHAX-0002_qonly.md'
                    note = 'Q: Ship both flavors together?'
                }
            )
        }
        $lines = @(Write-PqBriefQuestions $questions $reg)
        $joined = $lines -join "`n"
        Assert-That ($lines[0] -eq 'Owner questions and actions: 3 ticket(s)') "header: $($lines[0])"
        Assert-That ($joined.Contains('  streams-mob:STRMOB-0048 | DO: Publish the 5 remaining G3 sites')) "first split note DO missing:`n$joined"
        Assert-That ($joined.Contains('    DO: Build Share Manager carrying fms-lite:FMSWIN-0681 and run broadcast')) "second split note DO missing:`n$joined"
        Assert-That ($joined.Contains('    (+2 older open DO lines in the spec)')) "folded count missing:`n$joined"
        Assert-That (-not $joined.Contains('Publish the 7 pending')) "older open owner wording should be folded:`n$joined"
        Assert-Equal ([regex]::Matches($joined, [regex]::Escape('Sign in to console for')).Count) 1 "normalized DO duplicate:`n$joined"
        Assert-That (-not ($joined -match 'ALPHAX-0001[^\n]*\n\s+\(\+\d+ older')) "normalized duplicate should not emit folded count:`n$joined"
        Assert-Equal ([regex]::Matches($joined, [regex]::Escape('Ship both flavors together?')).Count) 1 "Q dedup:`n$joined"
        Assert-Equal ([regex]::Matches($joined, [regex]::Escape('Pair the watch over ADB')).Count) 1 "Q-only DO dedup:`n$joined"
    }

    Run-Case '3 pq report computes entered/left from ticket.transition with runs fallback' {
        $runs = @(
            [pscustomobject]@{ agent = 'codex'; statusBefore = 'In Progress'; statusAfter = 'BlockQuestions' },
            [pscustomobject]@{ agent = 'gemini'; statusBefore = 'In Progress'; statusAfter = 'Implemented' }
        )
        $events = @(
            [pscustomobject]@{ ev = 'pass.end'; d = [pscustomobject]@{ outcome = 'ok' } },
            [pscustomobject]@{ ev = 'ticket.transition'; d = [pscustomobject]@{ from = 'In Progress'; to = 'BlockQuestions'; actor = 'robot' } },
            [pscustomobject]@{ ev = 'ticket.transition'; d = [pscustomobject]@{ from = 'BlockQuestions'; to = 'In Progress'; actor = 'manual' } },
            [pscustomobject]@{ ev = 'ticket.transition'; d = [pscustomobject]@{ from = 'In Progress'; to = 'Implemented'; actor = 'repo-runner' } },
            [pscustomobject]@{ ev = 'ticket.transition'; d = [pscustomobject]@{ from = 'Implemented'; to = 'Verified'; actor = 'manual' } },
            [pscustomobject]@{ ev = 'ticket.transition'; d = [pscustomobject]@{ from = 'BlockNeedUserTest'; to = 'Verified'; actor = 'manual' } },
            [pscustomobject]@{ ev = 'ticket.transition'; d = [pscustomobject]@{ from = 'Draft'; to = 'Draft'; actor = 'manual' } },
            [pscustomobject]@{ ev = 'ticket.transition'; d = [pscustomobject]@{ from = ''; to = 'BlockQuestions'; actor = 'robot' } }
        )
        $fig = Get-PqStatusFigures -Runs $runs -Events $events
        Assert-Equal $fig.gatesSource 'events' 'gatesSource with transitions'
        Assert-Equal $fig.ended['BlockQuestions'] 1 'ended BlockQuestions from runs'
        Assert-Equal $fig.ended['Implemented'] 1 'ended Implemented from runs'
        Assert-Equal $fig.gates['BlockQuestions'].entered 1 'BlockQuestions entered'
        Assert-Equal $fig.gates['BlockQuestions'].left 1 'BlockQuestions left'
        Assert-Equal $fig.gates['BlockQuestions'].byActor['robot'].entered 1 'BlockQuestions robot entered'
        Assert-Equal $fig.gates['BlockQuestions'].byActor['manual'].left 1 'BlockQuestions manual left'
        Assert-Equal $fig.gates['Implemented'].entered 1 'Implemented entered'
        Assert-Equal $fig.gates['Implemented'].left 1 'Implemented left'
        Assert-Equal $fig.gates['Implemented'].byActor['repo-runner'].entered 1 'Implemented repo-runner entered'
        Assert-Equal $fig.gates['Implemented'].byActor['manual'].left 1 'Implemented manual left'
        Assert-Equal $fig.gates['BlockNeedUserTest'].left 1 'BlockNeedUserTest left'

        $fallback = Get-PqStatusFigures -Runs $runs -Events @([pscustomobject]@{ ev = 'pass.end'; d = @{} })
        Assert-Equal $fallback.gatesSource 'runs' 'gatesSource without transition events'
        Assert-Equal $fallback.gates['BlockQuestions'].entered 1 'fallback entered'
        Assert-Equal $fallback.gates['BlockQuestions'].left 0 'fallback left'
    }

    Run-Case '4 pq doctor streams completion-order results with bounded parallelism' {
        $port = Join-Path $scratch 'doctor-portfolio'
        [void][IO.Directory]::CreateDirectory($port)
        $env:SZA_PORTFOLIO_ROOT = $port
        $env:SZA_CLAUDE_CONFIG = Join-Path $scratch 'missing-claude.json'
        $env:SZA_DELIVERY_ROOT = Join-Path $scratch 'missing-delivery'

        $reposDir = Join-Path $scratch 'doctor-repos'
        $repoObjs = [Collections.Generic.List[object]]::new()
        $missingPath = Join-Path $reposDir 'ra-missing'
        $repoObjs.Add([ordered]@{ key = 'ra-missing'; path = $missingPath; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 10 })

        $canonDigestInfo = Get-PqCanonDigestInfo $SourceRoot
        $stampJson = ConvertTo-Json -InputObject ([ordered]@{
            schemaVersion = '1.0'
            canon = [ordered]@{ version = '2026.12.11.1'; coreDigest = $canonDigestInfo.digest; model = 'reference' }
            overlay = 'A'
            ledgerShape = 'jsonl'
        }) -Depth 4
        $keys = @('rb-slow', 'rc-fast', 'rd-fast', 're-fast', 'rf-fast')
        for ($idx = 0; $idx -lt $keys.Count; $idx++) {
            $key = $keys[$idx]
            $rp = Join-Path $reposDir $key
            Write-Utf8 (Join-Path $rp '.sza-canon.json') $stampJson
            Write-Utf8 (Join-Path $rp '.sza-profile.json') '{"version":"1"}'
            Write-Utf8 (Join-Path $rp 'r0.ps1') '# stub'
            Write-Utf8 (Join-Path $rp 'PLAN/spec-catalog.jsonl') ''
            $repoObjs.Add([ordered]@{ key = $key; path = $rp; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = (20 + $idx * 10) })
        }
        Write-Utf8 (Join-Path $port 'repos.json') (ConvertTo-Json -InputObject ([ordered]@{ schemaVersion = '1.0'; repos = @($repoObjs) }) -Depth 5)
        Write-Utf8 (Join-Path $port 'PORTFOLIO_QUEUE.md') "## 1`n"

        $state = @{ active = 0; peak = 0; started = [Collections.Generic.List[string]]::new() }
        $startStub = {
            param($Repo)
            $st = $state
            $st.started.Add([string]$Repo.key)
            $st.active++
            if ($st.active -gt $st.peak) { $st.peak = $st.active }
            $delayMs = if ($Repo.key -ceq 'rb-slow') { 220 } else { 30 }
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $done = $false
            return [pscustomobject]@{
                poll = {
                    if (-not $done -and $sw.ElapsedMilliseconds -ge $delayMs) {
                        $done = $true
                        $st.active--
                        return @{ code = 0; stdout = ''; stderr = ''; timedOut = $false; ms = [int]$sw.ElapsedMilliseconds }
                    }
                    return $null
                }.GetNewClosure()
                kill = { if (-not $done) { $done = $true; $st.active-- } }.GetNewClosure()
            }
        }

        $ec = -1
        $emitted = [Collections.Generic.List[object]]::new()
        $swAll = [Diagnostics.Stopwatch]::StartNew()
        Invoke-PqDoctor -MaxParallel 2 -StartValidate $startStub -ExitCode ([ref]$ec) | ForEach-Object {
            $emitted.Add([pscustomobject]@{ ms = $swAll.ElapsedMilliseconds; line = [string]$_ })
        }
        $lines = @($emitted | ForEach-Object line)
        Assert-Equal $ec 1 "doctor exit code with missing dir: $($lines -join ' | ')"
        Assert-Equal $state.peak 2 'max parallel bounded at 2'
        Assert-That ($state.started -notcontains 'ra-missing') 'missing repo must not spawn validate'
        Assert-That ($lines[-1] -cmatch '^pq doctor: 6 repositories, 1 FAIL, 0 WARN$') "summary line: $($lines[-1])"

        $fastDoneIdx = -1
        $slowDoneIdx = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($fastDoneIdx -lt 0 -and $lines[$i] -cmatch '^PASS rc-fast ledger') { $fastDoneIdx = $i }
            if ($slowDoneIdx -lt 0 -and $lines[$i] -cmatch '^PASS rb-slow ledger') { $slowDoneIdx = $i }
        }
        Assert-That ($fastDoneIdx -ge 0 -and $slowDoneIdx -ge 0 -and $fastDoneIdx -lt $slowDoneIdx) "fast repo must stream before slow repo (fast=$fastDoneIdx, slow=$slowDoneIdx)"

        # Also prove exit code 0 on an all-pass subset and Start-PqRepoChild / Complete-PqRepoChild with a real child.
        $passPort = Join-Path $scratch 'doctor-pass-portfolio'
        Write-Utf8 (Join-Path $passPort 'repos.json') (ConvertTo-Json -InputObject ([ordered]@{ schemaVersion = '1.0'; repos = @($repoObjs[2]) }) -Depth 5)
        Write-Utf8 (Join-Path $passPort 'PORTFOLIO_QUEUE.md') "## 1`n"
        $env:SZA_PORTFOLIO_ROOT = $passPort
        $ecPass = -1
        $passLines = @(Invoke-PqDoctor -MaxParallel 2 -StartValidate $startStub -ExitCode ([ref]$ecPass))
        Assert-Equal $ecPass 0 "all-pass doctor exit code: $($passLines -join ' | ')"
        Assert-That ($passLines[-1] -cmatch '^pq doctor: 1 repositories, 0 FAIL, 0 WARN$') "all-pass summary: $($passLines[-1])"

        $childScript = Join-Path $scratch 'child-ok.ps1'
        Write-Utf8 $childScript "Write-Output 'ok'`nexit 0`n"
        $h = Start-PqRepoChild -RepoPath (Join-Path $reposDir 'rc-fast') -Script $childScript
        $res = $null
        for ($k = 0; $k -lt 200; $k++) {
            $res = Complete-PqRepoChild -Handle $h
            if ($null -ne $res) { break }
            Start-Sleep -Milliseconds 25
        }
        Assert-That ($null -ne $res -and $res.code -eq 0 -and $res.stdout.Trim() -eq 'ok') 'Start-PqRepoChild / Complete-PqRepoChild'
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolioRoot
    $env:SZA_PQ_IN_SYNC = $savedInSync
    $env:SZA_CLAUDE_CONFIG = $savedClaudeConfig
    $env:SZA_DELIVERY_ROOT = $savedDeliveryRoot
    $env:SZA_PROJECT_ROOT = $savedProjectRoot
    $env:SZA_PROFILE_PATH = $savedProfilePath
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}

Write-Host ("pq-quiz-brief-report-doctor tests: {0} run, {1} passed, {2} failed" -f $run, $passed, $failed)
exit $(if ($failed -eq 0) { 0 } else { 1 })
