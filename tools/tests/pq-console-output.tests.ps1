# CANONR-1151: pq robot terminal console output (compact mode, pickup/start/end helpers,
# semantic live formatter, milestone monitor, live stdout tee, multi-provider log tail,
# and concise result snapshot).
#
# Cases:
#   1. Syntax check of all edited harness scripts (zero parse errors)
#   2. Semantic compact formatter: agy update_focus/update_steps/[STAGE:], claude TodoWrite/Agent, codex reasoning
#   3. Read/search folding, consecutive edit deduplication, path shortening, command classification
#   4. Harness milestone monitor: * STAGE, * PLAN, * GRADE emitted on change, silent when unchanged
#   5. Live stream tee (SzaLiveStreamCapture -LivePath) and log follower (-Kind log) compact vs raw
#   6. Console directive, prompt injection safety (slash untouched, non-slash appended), Get-PassResultSnapshot
#   7. Backward compatibility: raw formatters unchanged and SZA_PQ_VERBOSE opt-out respected
#   8. Refinement regressions: chatter stripping, agent Summary over result.json, Checks compaction, word wrapping, duplicate echo suppression
#   9. Claude PowerShell tool calls: classified like Bash, read target extraction, description fallback, write guard
#
# Touches only a temporary scratch directory (removed unless -KeepScratch is passed).

param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$harnessRoot = Join-Path $repoRoot 'tools\harness'
$portfolioLib = Join-Path $harnessRoot 'portfolio\lib'
$batchDir = Join-Path $harnessRoot 'batch'

$script:passed = 0
$script:failed = 0
$script:caseName = ''

function Case([string]$Name, [scriptblock]$Body) {
    $script:caseName = $Name
    try {
        & $Body
        $script:passed++
        Write-Host "PASS  $Name" -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host "FAIL  $Name - $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-console-output-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

try {
    . (Join-Path $portfolioLib 'paths.ps1')
    . (Join-Path $portfolioLib 'events.ps1')
    . (Join-Path $portfolioLib 'registry.ps1')
    . (Join-Path $portfolioLib 'queue-file.ps1')
    . (Join-Path $portfolioLib 'ledger-watch.ps1')
    . (Join-Path $portfolioLib 'occupancy.ps1')
    . (Join-Path $portfolioLib 'loop.ps1')
    . (Join-Path $portfolioLib 'console.ps1')
    . (Join-Path $batchDir '_idle-stall.ps1')
    . (Join-Path $batchDir '_pass-bookkeeping.ps1')

    $demoRepo = Join-Path $scratch 'demo-repo'
    $null = [IO.Directory]::CreateDirectory((Join-Path $demoRepo 'PLAN'))
    $null = [IO.Directory]::CreateDirectory((Join-Path $demoRepo 'src'))

    Case '1. All edited harness scripts parse with zero syntax errors' {
        $targets = @(
            (Join-Path $batchDir '_idle-stall.ps1'),
            (Join-Path $batchDir '_pass-bookkeeping.ps1'),
            (Join-Path $batchDir 'run-spec-queue.ps1'),
            (Join-Path $portfolioLib 'console.ps1'),
            (Join-Path $portfolioLib 'loop.ps1'),
            (Join-Path $harnessRoot 'portfolio\pq.ps1')
        )
        foreach ($t in $targets) {
            $tokens = $null
            $errs = $null
            $null = [Management.Automation.Language.Parser]::ParseFile($t, [ref]$tokens, [ref]$errs)
            Check (@($errs).Count -eq 0) "parse error in ${t}: $(@($errs) -join '; ')"
        }
    }

    Case '2. Compact formatter extracts intent from agy, claude, codex, and [STAGE:] markers' {
        $stAgy = New-PqPassFollower -RepoPath $demoRepo -TicketId 'DEMO-0001' -Kind agy -Mode compact
        $agyFocus = @{ type = 'PLANNER_RESPONSE'; content = '[STAGE: Research] checking current layout'; tool_calls = @(
            @{ name = 'update_focus'; args = @{ focus = 'Reading config loader' } },
            @{ name = 'update_steps'; args = @{ steps = @(@{ title = 'Wire flag'; status = 'in_progress' }) } }
        ) } | ConvertTo-Json -Compress -Depth 6
        $linesAgy = @(ConvertTo-PqCompactRecords -Kind 'agy' -Line $agyFocus -State $stAgy)
        Check ($linesAgy -contains '+ Research   checking current layout') "missing stage line: $($linesAgy -join '|')"
        Check ($linesAgy -contains '+ Focus      Reading config loader') "missing focus line: $($linesAgy -join '|')"
        Check ($linesAgy -contains '+ Step       Wire flag') "missing step line: $($linesAgy -join '|')"

        $stClaude = New-PqPassFollower -RepoPath $demoRepo -TicketId 'DEMO-0001' -Kind claude -Mode compact
        $clRec = @{ type = 'assistant'; message = @{ content = @(
            @{ type = 'text'; text = 'I will read the files now.' },
            @{ type = 'tool_use'; name = 'TodoWrite'; input = @{ todos = @(@{ status = 'in_progress'; activeForm = 'Patching runner' }) } },
            @{ type = 'tool_use'; name = 'Agent'; input = @{ description = 'Search tests' } }
        ) } } | ConvertTo-Json -Compress -Depth 8
        $linesCl = @(ConvertTo-PqCompactRecords -Kind 'claude' -Line $clRec -State $stClaude)
        Check (@($linesCl | Where-Object { $_ -like '*I will read*' }).Count -eq 0) "filler should be skipped when tool calls follow: $($linesCl -join '|')"
        Check ($linesCl -contains '+ Step       Patching runner') "missing claude TodoWrite line: $($linesCl -join '|')"
        Check ($linesCl -contains '+ Subagent   Search tests') "missing claude Agent line: $($linesCl -join '|')"

        $stCodex = New-PqPassFollower -RepoPath $demoRepo -TicketId 'DEMO-0001' -Kind codex -Mode compact
        $cxRec = @{ type = 'response_item'; payload = @{ type = 'reasoning'; summary = @(@{ text = 'Planning minimal diff' }) } } | ConvertTo-Json -Compress -Depth 6
        $linesCx = @(ConvertTo-PqCompactRecords -Kind 'codex' -Line $cxRec -State $stCodex)
        Check ($linesCx -contains '+ Think      Planning minimal diff') "missing codex reasoning line: $($linesCx -join '|')"
    }

    Case '3. Consecutive reads fold, edits deduplicate, paths shorten, and commands classify' {
        $st = New-PqPassFollower -RepoPath $demoRepo -TicketId 'DEMO-0001' -Kind claude -Mode compact
        $out = [Collections.Generic.List[string]]::new()
        Add-PqCompactLine -State $st -Out $out -Line '__READ__:src/a.ps1'
        Add-PqCompactLine -State $st -Out $out -Line '__READ__:src/b.ps1'
        Add-PqCompactLine -State $st -Out $out -Line '__READ__:src/c.ps1'
        Add-PqCompactLine -State $st -Out $out -Line '__READ__:src/d.ps1'
        Add-PqCompactLine -State $st -Out $out -Line '  edit  src/main.ps1'
        Add-PqCompactLine -State $st -Out $out -Line '  edit  src/main.ps1'
        Add-PqCompactLine -State $st -Out $out -Line '  edit  src/main.ps1'
        Flush-PqReadBatch -State $st -Out $out
        Check ($out.Count -eq 2) "expected 2 folded lines, got $($out.Count): $($out -join '|')"
        Check ($out[0] -ceq '.. read 4 files (a.ps1, b.ps1, c.ps1 +1)') "bad read fold: $($out[0])"
        Check ($out[1] -ceq '  edit  src/main.ps1 (x3)') "bad edit dedupe: $($out[1])"

        Check ((Format-PqShortPath (Join-Path $demoRepo 'src\foo.ps1') $demoRepo) -ceq 'src/foo.ps1') 'repo-relative path'
        Check ((Format-PqCompactCommand "pwsh -NoProfile -File $demoRepo\tools\check-rules.ps1" $demoRepo) -like 'ok Check *check-rules.ps1') 'check classification'
        Check ((Format-PqCompactCommand "pwsh -NoProfile -File tools/harness/spec_catalog/update.ps1 -Id DEMO-0001 -Status Implemented" $demoRepo) -like '* Status *') 'status classification'
        Check ((Format-PqCompactCommand "pwsh -NoProfile -File tools/harness/spec_catalog/plan-tick.ps1 -Id DEMO-0001 -Phase 1 -Steps 1 -State Done" $demoRepo) -like '* Tick *') 'tick classification'
        Check ((Get-PqLiveLineColor '* STAGE      Draft -> Approved') -ceq 'Yellow') 'milestone color'
        Check ((Get-PqLiveLineColor '+ Focus      X') -ceq 'Cyan') 'intent color'
        Check ((Get-PqLiveLineColor 'ok Check x') -ceq 'Green') 'check color'
        Check ((Get-PqLiveLineColor '! boom') -ceq 'Red') 'error color'
        Check ((Get-PqLiveLineColor '.. read 2 files (a, b)') -ceq 'DarkGray') 'fold color'
    }

    Case '4. Milestone monitor emits STAGE, PLAN, and GRADE transitions and stays silent when unchanged' {
        $ledger = Join-Path $demoRepo 'PLAN\spec-catalog.jsonl'
        $spec = Join-Path $demoRepo 'PLAN\DEMO-0001_sample.md'
        $planDir = Join-Path $demoRepo 'PLAN\DEMO-0001_sample'
        $null = [IO.Directory]::CreateDirectory($planDir)
        $phase1 = Join-Path $planDir 'PHASE_01__impl.md'
        [IO.File]::WriteAllText($ledger, '{"id":"DEMO-0001","status":"Draft","file":"PLAN/DEMO-0001_sample.md"}' + "`n", [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText($spec, "# DEMO-0001`n**Complexity:** 25 - initial`n", [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText($phase1, "- [ ] step 1`n- [ ] step 2`n", [Text.Encoding]::UTF8)
        $mon = New-PqPassMilestoneMonitor -RepoPath $demoRepo -TicketId 'DEMO-0001' -StatusBefore 'Draft' -GradeBefore '25'
        $r0 = Step-PqPassMilestoneMonitor -State $mon
        Check (@($r0.lines).Count -eq 0 -and -not $r0.changed) 'first unchanged poll emits nothing'

        Start-Sleep -Milliseconds 20
        [IO.File]::WriteAllText($ledger, '{"id":"DEMO-0001","status":"In Progress","file":"PLAN/DEMO-0001_sample.md"}' + "`n", [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText($spec, "# DEMO-0001`n**Complexity:** 40 - grew`n", [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText($phase1, "- [x] step 1`n- [ ] step 2`n", [Text.Encoding]::UTF8)
        $r1 = Step-PqPassMilestoneMonitor -State $mon
        Check ($r1.changed) 'changed poll flags changed=true'
        Check ($r1.lines -contains '* STAGE      Draft -> In Progress') "missing STAGE: $($r1.lines -join '|')"
        Check ($r1.lines -contains '* GRADE      25 -> 40') "missing GRADE: $($r1.lines -join '|')"
        Check ($r1.lines -contains '* PLAN       Phase 01: 1/2 done') "missing PLAN: $($r1.lines -join '|')"
        Check ($r1.planTag -ceq '1/2') "bad planTag: $($r1.planTag)"

        $r2 = Step-PqPassMilestoneMonitor -State $mon
        Check (@($r2.lines).Count -eq 0 -and -not $r2.changed) 'subsequent unchanged poll emits nothing'
    }

    Case '5. Live stdout tee writes incrementally and log follower parses muse/mistral lines' {
        $liveLog = Join-Path $scratch 'live-tee.log'
        $ms = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes("[muse] usage m: in 10`n[STAGE: Implement] editing core`n. Read src/a.ps1`n. Read src/b.ps1`n. Bash pwsh -NoProfile -File tools/check-rules.ps1`n[tool failed] t1`n"))
        $sr = [IO.StreamReader]::new($ms, [Text.Encoding]::UTF8)
        $cap = Start-LiveStreamCapture -Reader $sr -LivePath $liveLog
        Check ($cap.Completion.Wait(5000)) 'live capture completed'
        Check ([IO.File]::Exists($liveLog)) 'live log created'

        $fc = New-PqPassFollower -RepoPath $demoRepo -TicketId 'DEMO-0001' -Kind log -LogPath $liveLog -Mode compact
        $lc = @(Step-PqPassFollower -State $fc)
        Check (@($lc | Where-Object { $_ -like '*muse*usage*' }).Count -eq 0) "usage noise should be suppressed: $($lc -join '|')"
        Check ($lc -contains '+ Implement  editing core') "stage marker parsed: $($lc -join '|')"
        Check ($lc -contains '.. read 2 files (a.ps1, b.ps1)') "log reads folded: $($lc -join '|')"
        Check (@($lc | Where-Object { $_ -like 'ok Check *check-rules.ps1' }).Count -eq 1) "check highlighted: $($lc -join '|')"
        Check (@($lc | Where-Object { $_ -like '! *tool failed*' }).Count -eq 1) "failure highlighted: $($lc -join '|')"

        $fr = New-PqPassFollower -RepoPath $demoRepo -TicketId 'DEMO-0001' -Kind log -LogPath $liveLog -Mode raw
        $lr = @(Step-PqPassFollower -State $fr)
        Check (@($lr | Where-Object { $_ -like '*muse*usage*' }).Count -eq 1) "raw mode preserves usage line: $($lr -join '|')"
    }

    Case '6. Console directive respects slash safety and Get-PassResultSnapshot cleans & caps output' {
        $dir = Get-PassConsoleDirective
        Check ($dir.Contains('[STAGE:') -and $dir.Length -le 280) "directive shape: $dir"
        Check ((Add-PassConsolePrompt -Prompt '/sza:spec-all DEMO-0001' -Line $dir) -ceq '/sza:spec-all DEMO-0001') 'slash prompt untouched'
        Check ((Add-PassConsolePrompt -Prompt 'Work ticket DEMO-0001.' -Line $dir).Contains($dir)) 'non-slash prompt gets directive'

        $rawMd = "## Done`n- Summary: Implemented compact **banner** in [loop.ps1](file:///p:/x/loop.ps1) with clean fallback.`n- Checks: check-rules:0 | assert-portable:0`n- Next: release suite batch-runner`n````text`nignore me`n````"
        $snap = Get-PassResultSnapshot -LogBody ($rawMd + "`n--- stderr ---`nnoise") -ResultFilesCount 3
        Check ($snap.changedFiles -eq 3) "changedFiles=$($snap.changedFiles)"
        Check (@($snap.lines).Count -le 4) "capped at 4 lines"
        Check ($snap.lines[0] -notmatch 'file://' -and $snap.lines[0] -notmatch '\*\*') "markdown stripped: $($snap.lines[0])"
        Check ($snap.summary -like '*Implemented compact banner in loop.ps1*') "summary extracted: $($snap.summary)"
        Check ($snap.checks -like '*check-rules:0*') "checks extracted: $($snap.checks)"
        Check ($snap.next -like '*batch-runner*') "next extracted: $($snap.next)"
    }

    Case '10. A .cmd launcher receives quotes and pipes of an argument unchanged (CANONR-1266)' {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ("sza cmd {0}" -f [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($dir)
        try {
            [IO.File]::WriteAllText((Join-Path $dir 'echo.ps1'), 'ConvertTo-Json -InputObject @($args) -Compress')
            [IO.File]::WriteAllText((Join-Path $dir 'fake.cmd'), "@pwsh -NoProfile -File `"%~dp0echo.ps1`" %*`r`n")
            $sent = @('-p', '/spec-all DEMO-0001', (Get-PassConsoleDirective), 'a|b&c', 'say "x | y" & z', 'C:\dir\', "two`nlines")
            $psi = [Diagnostics.ProcessStartInfo]::new()
            Set-PassChildCommand -StartInfo $psi -Path (Join-Path $dir 'fake.cmd') -ChildArgs $sent
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $proc = [Diagnostics.Process]::Start($psi)
            $err = $proc.StandardError.ReadToEndAsync()
            $out = $proc.StandardOutput.ReadToEnd()
            $proc.WaitForExit()
            Check ($proc.ExitCode -eq 0) "exit $($proc.ExitCode): $($err.Result)"
            $got = @(ConvertFrom-Json -InputObject $out)
            $want = @($sent | ForEach-Object { $_ -replace "`n", ' ' })
            Check (($got -join [char]1) -ceq ($want -join [char]1)) "args: $out"
        } finally { [IO.Directory]::Delete($dir, $true) }
    }

    Case '7. Backward compatibility: raw formatters keep original signatures and output' {
        Check ((Format-PqTranscriptRecord '{"type":"assistant","message":{"content":"hello world"}}') -join '|' -ceq '> hello world') 'raw claude text'
        $tool = @(Format-PqTranscriptRecord '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"P:/x/y.md"}}]}}')
        Check ($tool[0] -ceq '. Read P:/x/y.md') "raw claude tool: $($tool[0])"
        Check ((Format-PqAgyRecord '{"type":"PLANNER_RESPONSE","content":"hi","tool_calls":[{"name":"read_file","args":{"Path":"P:/x/y.md"}}]}') -join '|' -ceq '> hi|. read_file P:/x/y.md') 'raw agy format'
        Check ((Format-PqElapsed 42) -ceq '42s') 'elapsed seconds'
        Check ((Format-PqElapsed 185) -ceq '3m 05s') 'elapsed minutes'
        Check ((Get-PqLifecyclePathText 'Draft') -ceq 'Draft -> Approved -> Tactical -> In Progress -> Implemented -> Verified') 'lifecycle path'
    }

    Case '8. Refinements: chatter stripped, agent Summary wins, Checks compacted, wrapping & echo suppression' {
        $chatterLog = @"
[STAGE: Implement] updating renderer
Ожидаю завершения прогона быстрых проверок..
Выполняю быстрые проверочные наборы..
Summary: Исправлена карточка конца тикета и добавлено чёткое разделение толстыми линиями между задачами.
Checks: pqshell-modern-shell:0 pass; pqshell-observatory:0 pass; pqshell-layout:0 pass; pqshell-smoke:0 pass; pq-console-output:0 pass; assert-portable:0 pass; check-rules:0 pass; extra-long-suite-name-alpha:0 pass; extra-long-suite-name-beta:0 pass
Next: none
"@
        $snap2 = Get-PassResultSnapshot -LogBody $chatterLog -ResultSummary 'terse result.json line' -ResultFilesCount 4
        Check ($snap2.summary.Contains('Исправлена карточка конца тикета')) "agent summary should beat result.json: $($snap2.summary)"
        Check ($snap2.changedFiles -eq 4) "changedFiles preserved: $($snap2.changedFiles)"
        Check ($snap2.checks -match '\(\+6 more PASS\)$') "long Checks compacted: $($snap2.checks)"
        Check (-not $snap2.next) "trivial Next omitted: $($snap2.next)"
        Check (@($snap2.lines | Where-Object { $_ -match 'Ожидаю|Выполняю' }).Count -eq 0) "wait chatter leaked: $($snap2.lines -join '|')"
        Check ($snap2.lines.Count -eq 2) "no extra fallback lines when explicit Summary/Checks parsed: $($snap2.lines -join '|')"

        $longSummary = 'word ' * 100
        $snapLong = Get-PassResultSnapshot -LogBody "Summary: $longSummary"
        Check ($snapLong.summary.Length -le 420 -and $snapLong.summary -match 'word\.\.$') "word-boundary trim: $($snapLong.summary)"

        $wrapped = @(ConvertTo-PqWrappedLines -Text 'alpha beta gamma delta epsilon zeta eta theta iota kappa' -Width 20 -MaxLines 2)
        Check ($wrapped.Count -eq 2 -and $wrapped[0].Length -le 20 -and $wrapped[1].Length -le 20 -and $wrapped[1].EndsWith('..')) "wrap & cap: $($wrapped -join ' / ')"

        Check (@(Format-PqStageText -Text "Summary: done`nChecks: a:0").Count -eq 0) 'stage text suppresses Summary/Checks block'
        Check (@(Format-PqStageText -Text 'Ожидаю завершения прогона быстрых проверок..').Count -eq 0) 'stage text suppresses ru wait chatter'
        Check (@(Format-PqStageText -Text 'Waiting for tests to finish').Count -eq 0) 'stage text suppresses en wait chatter'
        Check (@(Format-PqLogLine -Line 'Summary: done' -Mode 'compact').Count -eq 0) 'compact log suppresses Summary'
        Check (@(Format-PqLogLine -Line '- **Checks:** a:0' -Mode 'compact').Count -eq 0) 'compact log suppresses markdown Checks'
        Check (@(Format-PqLogLine -Line 'Next: release run' -Mode 'compact').Count -eq 0) 'compact log suppresses Next'
        Check (@(Format-PqLogLine -Line 'Summary: done' -Mode 'raw').Count -eq 1) 'raw log preserves Summary'
    }

    Case '9. Claude PowerShell tool calls are named like Bash ones, never a bare tool name' {
        $st = New-PqPassFollower -RepoPath $demoRepo -TicketId 'DEMO-0001' -Kind claude -Mode compact
        $ps = { param($cmd, $desc)
            $in = @{ command = $cmd }
            if ($desc) { $in.description = $desc }
            $rec = @{ type = 'assistant'; message = @{ content = @(@{ type = 'tool_use'; name = 'PowerShell'; input = $in }) } } | ConvertTo-Json -Compress -Depth 8
            @(ConvertTo-PqCompactRecords -Kind 'claude' -Line $rec -State $st)
        }
        $l = @(& $ps 'Get-Content -Raw "temp/DEMO-0001/pass-1/preamble.txt"; "=====SPEC"; Get-Content -Raw PLAN/DEMO-0001_x.md' '')
        Check ($l[0] -ceq '__READ__:temp/DEMO-0001/pass-1/preamble.txt') "read target keeps hyphens and stops at the first statement: $($l -join '|')"
        $l = @(& $ps "Set-Location $demoRepo; Select-String -Path src/*.ps1 -Pattern 'a|b' | % { `$_.Line }" '')
        Check ($l[0] -ceq '__READ__:src/*.ps1') "search names its -Path after the Set-Location prefix: $($l -join '|')"
        Check ((Format-PqCompactCommand 'grep -rn foo src/lib' $demoRepo) -ceq '__READ__:src/lib') 'positional search names the path, not the pattern'
        Check ((Format-PqCompactCommand "Select-String src/*.ps1 -Pattern '^func (a|b)\(' | % Line" $demoRepo) -ceq '__READ__:src/*.ps1') 'a pipe inside a quoted pattern does not end the statement'
        $rt = @{ type = 'assistant'; message = @{ content = @(@{ type = 'tool_use'; name = 'mcp__filedo__replace_text'; input = @{ paths = @((Join-Path $demoRepo 'src\main.ps1')); pairs = @(@{ old = 'a'; new = 'b' }) } }) } } | ConvertTo-Json -Compress -Depth 8
        Check ((@(ConvertTo-PqCompactRecords -Kind 'claude' -Line $rt -State $st) -join '|') -ceq '  edit  src/main.ps1') 'filedo replace_text names the file from paths'
        $l = @(& $ps '(Get-Content src/a.ps1)[10..40] -join "`n"' '')
        Check ($l[0] -clike '. cmd (Get-Content src/a.ps1)*') "unclassified call shows its command: $($l -join '|')"
        $l = @(& $ps 'git log -3' 'Show the last commits')
        Check ($l[0] -ceq '. cmd Show the last commits') "unclassified call prefers its description: $($l -join '|')"
        $l = @(& $ps "Get-Content src/a.ps1 | Set-Content src/b.ps1" '')
        Check ($l[0] -clike '. cmd Get-Content src/a.ps1*') "a call that also writes is not folded as a read: $($l -join '|')"
        $l = @(& $ps "pwsh -NoProfile -WorkingDirectory `"$demoRepo`" -File tools/check-rules.ps1" '')
        Check ($l[0] -ceq 'ok Check tools/check-rules.ps1') "pwsh -WorkingDirectory wrapper stripped: $($l -join '|')"
        Check (@($l | Where-Object { $_ -ceq '. PowerShell' }).Count -eq 0) 'no bare tool name'
        Check ((@(Format-PqLogLine -Line '. PowerShell pwsh -NoProfile -File tools/check-rules.ps1' -Mode 'compact') -join '|') -ceq 'ok Check tools/check-rules.ps1') 'log follower classifies PowerShell lines'
    }
}
finally {
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        try { [IO.Directory]::Delete($scratch, $true) } catch { }
    }
}

Write-Host ''
Write-Host ("pq-console-output: {0} case(s), {1} passed, {2} failed" -f ($script:passed + $script:failed), $script:passed, $script:failed)
if ($script:failed -gt 0) { exit 1 }
exit 0
