#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for tools/count-own-programs.py across synthetic transcripts of multiple agent providers.

.DESCRIPTION
    Builds a throwaway home directory with synthetic transcripts for Claude Code, Codex, Gemini/Antigravity,
    Vibe and Copilot; verifies classification by step kind and by agent, date-window filtering, JSON output,
    empty-home report and bad-argument exit code 2. Never reads the live $HOME.

    Exit codes: 0 all passed; 1 assertion failed.
#>
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$counter = Join-Path $repoRoot 'tools/count-own-programs.py'
$utf8 = [System.Text.UTF8Encoding]::new($false)

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-count-own-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $scratch -Force
$script:passed = 0
$script:failed = 0

function Write-Utf8([string]$Path, [string]$Text) {
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function Assert([bool]$Cond, [string]$Msg) {
    if (-not $Cond) { throw $Msg }
}

function Test-Case([string]$Name, [scriptblock]$Body) {
    try {
        & $Body
        $script:passed++
        Write-Host "PASS  $Name"
    }
    catch {
        $script:failed++
        Write-Host "FAIL  $Name - $_" -ForegroundColor Red
    }
}

try {
    $fakeHome = Join-Path $scratch 'home'
    $null = New-Item -ItemType Directory -Path $fakeHome -Force

    # 1. Claude Code: 1 own copy, 1 bypass copy, 1 old bypass copy outside window
    $claudeLines = @(
        '{"timestamp":"2026-12-13T10:00:00Z","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"filedo copy a b"}}]}}'
        '{"timestamp":"2026-12-13T10:01:00Z","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"cp -r src dst"}}]}}'
        '{"timestamp":"2026-12-01T10:00:00Z","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"cp old1 old2"}}]}}'
    ) -join "`n"
    Write-Utf8 (Join-Path $fakeHome '.claude/projects/demo/s1.jsonl') ($claudeLines + "`n")

    # 2. Codex: 1 own compare, 1 bypass hash
    $codexLines = @(
        '{"timestamp":"2026-12-13T11:00:00Z","type":"response_item","payload":{"type":"function_call","name":"exec_command","arguments":"{\"cmd\":\"filedo compare a b --strict --by-hash\"}"}}'
        '{"timestamp":"2026-12-13T11:05:00Z","type":"response_item","payload":{"type":"custom_tool_call","name":"exec","input":"text(await tools.exec_command({cmd:\"sha256sum app.zip\"}))"}}'
    ) -join "`n"
    Write-Utf8 (Join-Path $fakeHome '.codex/sessions/2026/12/13/r1.jsonl') ($codexLines + "`n")

    # 3. Gemini/AGY: 1 own screenshot, 1 ordinary git status (unclassified)
    $agyLines = @(
        '{"created_at":"2026-12-13T12:00:00Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"CyrFlip.exe screenshot window --out shot.png\""}}]}'
        '{"created_at":"2026-12-13T12:01:00Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"git status\""}}]}'
    ) -join "`n"
    Write-Utf8 (Join-Path $fakeHome '.gemini/antigravity-cli/brain/conv1/.system_generated/logs/transcript.jsonl') ($agyLines + "`n")

    # 4. Vibe: 1 bypass tar
    $vibeLines = '{"timestamp":"2026-12-13T13:00:00Z","tool_calls":[{"function":{"name":"bash","arguments":"{\"command\":\"tar -czf out.tar.gz dir\"}"}}]}'
    Write-Utf8 (Join-Path $fakeHome '.vibe/logs/session/sess1/messages.jsonl') ($vibeLines + "`n")

    # 5. Copilot: 1 own exchange command
    $copilotLines = '{"timestamp":"2026-12-13T14:00:00Z","type":"tool.execution_start","data":{"toolName":"powershell","arguments":{"command":"FastMediaSorterCompanion.exe exchange status --json | Out-String"}}}'
    Write-Utf8 (Join-Path $fakeHome '.copilot/session-state/cp1/events.jsonl') ($copilotLines + "`n")

    Test-Case '1. multi-agent JSON counts by kind and by agent with date window' {
        $out = (& python $counter --home $fakeHome --since 2026-12-10 --until 2026-12-13 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE : $out"
        $j = $out | ConvertFrom-Json
        Assert ($j.totalShellCalls -eq 8) "expected 8 shell calls in window, got $($j.totalShellCalls)"
        Assert ($j.totals.own -eq 4 -and $j.totals.bypass -eq 3) "expected own=4 bypass=3, got own=$($j.totals.own) bypass=$($j.totals.bypass)"
        Assert ($j.byKind.copy.own -eq 1 -and $j.byKind.copy.bypass -eq 1) "copy counts wrong"
        Assert ($j.byKind.compare_hash.own -eq 1 -and $j.byKind.compare_hash.bypass -eq 1) "compare_hash counts wrong"
        Assert ($j.byKind.archive_backup.own -eq 0 -and $j.byKind.archive_backup.bypass -eq 1) "archive_backup counts wrong"
        Assert ($j.byKind.screen_picture.own -eq 1 -and $j.byKind.exchange_schedule.own -eq 1) "screen_picture/exchange counts wrong"
        Assert ($j.byAgent.claude.own -eq 1 -and $j.byAgent.claude.bypass -eq 1) "claude agent counts wrong"
        Assert ($j.byAgent.codex.own -eq 1 -and $j.byAgent.codex.bypass -eq 1) "codex agent counts wrong"
        Assert ($j.byAgent.gemini.own -eq 1 -and $j.byAgent.gemini.shellCalls -eq 2) "gemini agent counts wrong"
        Assert ($j.byAgent.vibe.bypass -eq 1) "vibe agent counts wrong"
        Assert ($j.byAgent.copilot.own -eq 1) "copilot agent counts wrong"
    }

    Test-Case '2. readable text output includes kind table, agent table and summary line' {
        $out = (& python $counter --home $fakeHome --since 2026-12-10 --until 2026-12-13 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE : $out"
        Assert ($out -match 'By step kind:' -and $out -match 'By agent:') "missing section headers"
        Assert ($out -match 'count-own-programs: own=4 bypass=3 share=57\.1% across 8 shell call\(s\)') "unexpected summary line: $out"
    }

    Test-Case '3. empty home exits 0 with zero counts; bad date or missing home exits 2' {
        $emptyHome = Join-Path $scratch 'empty'
        $null = New-Item -ItemType Directory -Path $emptyHome -Force
        $outEmpty = (& python $counter --home $emptyHome --since 2026-12-10 --until 2026-12-13 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "empty home exit $LASTEXITCODE : $outEmpty"
        $je = $outEmpty | ConvertFrom-Json
        Assert ($je.totalShellCalls -eq 0 -and $je.totals.own -eq 0 -and $je.totals.bypass -eq 0) "empty home non-zero"

        $null = & python $counter --home $emptyHome --since bad-date 2>&1
        Assert ($LASTEXITCODE -eq 2) "expected exit 2 on bad date, got $LASTEXITCODE"

        $null = & python $counter --home (Join-Path $scratch 'does-not-exist') 2>&1
        Assert ($LASTEXITCODE -eq 2) "expected exit 2 on missing home, got $LASTEXITCODE"
    }

    Test-Case '4. FileDO 1.1 step kinds (list_size, delete_move, text_ops, wait_poll, sys_query, hash) and git/echo exclusions' {
        $v11Home = Join-Path $scratch 'v11-home'
        $cmds = @(
            'filedo hash app.zip --json'
            'filedo list src --json'
            'filedo sizes src --json'
            'filedo delete tmp.txt --yes --json'
            'filedo move a.txt b.txt --yes --json'
            'filedo undo list --json'
            'filedo replace-text a.txt --old-file o.txt --new-file n.txt --json'
            'filedo text-info a.txt --json'
            'filedo wait out.log --exists --timeout 5s --json'
            'filedo query system --json'
            'filedo query git -- README.md'
            'du -sh .'
            'pwsh -Command "Get-ChildItem src"'
            'pwsh -Command "Remove-Item tmp"'
            'mv a b'
            "sed -i 's/a/b/' f.txt"
            'pwsh -Command "Start-Sleep -Seconds 2"'
            'tasklist'
            'pwsh -Command "Get-CimInstance Win32_OperatingSystem"'
            'git rm foo.txt'
            'git mv a b'
            'echo "rm -rf /"'
        )
        $lines = foreach ($c in $cmds) {
            @{ timestamp = '2026-12-14T10:00:00Z'; message = @{ content = @(@{ type = 'tool_use'; name = 'Bash'; input = @{ command = $c } }) } } | ConvertTo-Json -Compress -Depth 6
        }
        Write-Utf8 (Join-Path $v11Home '.claude/projects/demo/v11.jsonl') (($lines -join "`n") + "`n")

        $out = (& python $counter --home $v11Home --since 2026-12-14 --until 2026-12-14 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "v11 exit $LASTEXITCODE : $out"
        $j = $out | ConvertFrom-Json
        Assert ($j.totalShellCalls -eq 22) "expected 22 calls, got $($j.totalShellCalls)"
        Assert ($j.totals.own -eq 11 -and $j.totals.bypass -eq 8) "expected own=11 bypass=8, got own=$($j.totals.own) bypass=$($j.totals.bypass)"
        Assert ($j.byKind.compare_hash.own -eq 1 -and $j.byKind.compare_hash.bypass -eq 0) "compare_hash counts wrong"
        Assert ($j.byKind.list_size.own -eq 2 -and $j.byKind.list_size.bypass -eq 2) "list_size counts wrong"
        Assert ($j.byKind.delete_move.own -eq 3 -and $j.byKind.delete_move.bypass -eq 2) "delete_move counts wrong"
        Assert ($j.byKind.text_ops.own -eq 2 -and $j.byKind.text_ops.bypass -eq 1) "text_ops counts wrong"
        Assert ($j.byKind.wait_poll.own -eq 1 -and $j.byKind.wait_poll.bypass -eq 1) "wait_poll counts wrong"
        Assert ($j.byKind.sys_query.own -eq 2 -and $j.byKind.sys_query.bypass -eq 2) "sys_query counts wrong"
    }

    Test-Case '5. CyrFlip UI and settings families (own CyrFlip.exe verbs beside native patterns)' {
        $uiHome = Join-Path $scratch 'ui-home'
        $cmds = @(
            'CyrFlip.exe window list --json'
            'CyrFlip.exe window wait --title Demo --json'
            'CyrFlip.exe window read --window-pid 1234 --json'
            'CyrFlip.exe window focus --window-pid 1234 --json'
            'CyrFlip.exe screenshot window --window-pid 1234 --out a.png'
            'CyrFlip.exe layout current --json'
            'CyrFlip.exe text convert --json'
            'CyrFlip.exe record window --out a.mp4'
            'CyrFlip.exe image crop --in a.png --out b.png'
            'pwsh -Command "$p.MainWindowHandle"'
            'pwsh -Command "[System.Windows.Automation.AutomationElement]::RootElement"'
            'pwsh -Command "[Win32]::SetForegroundWindow($h)"'
            'pwsh -Command "$g.CopyFromScreen(0,0,0,0,$sz)"'
            'pwsh -Command "[System.Windows.Forms.SendKeys]::SendWait(''a'')"'
            'ffmpeg -f gdigrab -i desktop out.mp4'
            'python -c "from PIL import Image; Image.open(''a.png'')"'
            'CyrFlip.exe device volume-set --level 20'
            'pwsh -Command "Set-ItemProperty -Path $p -Name AppsUseLightTheme -Value 0"'
        )
        $lines = foreach ($c in $cmds) {
            @{ timestamp = '2026-12-15T10:00:00Z'; message = @{ content = @(@{ type = 'tool_use'; name = 'Bash'; input = @{ command = $c } }) } } | ConvertTo-Json -Compress -Depth 6
        }
        Write-Utf8 (Join-Path $uiHome '.claude/projects/demo/ui.jsonl') (($lines -join "`n") + "`n")

        $out = (& python $counter --home $uiHome --since 2026-12-15 --until 2026-12-15 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "ui exit $LASTEXITCODE : $out"
        $j = $out | ConvertFrom-Json
        Assert ($j.totalShellCalls -eq 18) "expected 18 UI calls, got $($j.totalShellCalls)"
        Assert ($j.totals.own -eq 10 -and $j.totals.bypass -eq 8) "expected own=10 bypass=8, got own=$($j.totals.own) bypass=$($j.totals.bypass)"
        Assert ($j.byKind.os_settings.own -eq 1 -and $j.byKind.os_settings.bypass -eq 1) "os_settings counts wrong"
        Assert ($j.byKind.window_find_wait.own -eq 2 -and $j.byKind.window_find_wait.bypass -eq 1) "window_find_wait counts wrong"
        Assert ($j.byKind.window_read.own -eq 1 -and $j.byKind.window_read.bypass -eq 1) "window_read counts wrong"
        Assert ($j.byKind.window_action.own -eq 1 -and $j.byKind.window_action.bypass -eq 1) "window_action counts wrong"
        Assert ($j.byKind.screen_picture.own -eq 1 -and $j.byKind.screen_picture.bypass -eq 1) "screen_picture counts wrong"
        Assert ($j.byKind.ui_input.own -eq 2 -and $j.byKind.ui_input.bypass -eq 1) "ui_input counts wrong"
        Assert ($j.byKind.screen_recording.own -eq 1 -and $j.byKind.screen_recording.bypass -eq 1) "screen_recording counts wrong"
        Assert ($j.byKind.picture_ops.own -eq 1 -and $j.byKind.picture_ops.bypass -eq 1) "picture_ops counts wrong"
    }

    Test-Case '6. per-project split, id deduplication, subagent tier, is_error verdict separation and median/p90 ms' {
        $mHome = Join-Path $scratch 'metrics-home'
        # Project Alpha (FileDo): 2 own (1 exit 2 verdict, 1 exit 0) + 1 duplicate + 1 subagent bypass (is_error exit 5)
        $alphaMain = @(
            '{"type":"assistant","timestamp":"2026-12-15T10:00:00.000Z","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"filedo compare a b --strict --by-hash"}}]}}'
            '{"type":"user","timestamp":"2026-12-15T10:00:00.120Z","message":{"content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":"Exit code 1\nDIFF"}]}}'
            '{"type":"assistant","timestamp":"2026-12-15T10:00:00.200Z","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"filedo compare a b --strict --by-hash"}}]}}'
            '{"type":"assistant","timestamp":"2026-12-15T10:01:00.000Z","message":{"content":[{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"filedo copy a b"}}]}}'
            '{"type":"user","timestamp":"2026-12-15T10:01:00.300Z","message":{"content":[{"type":"tool_result","tool_use_id":"t2","is_error":false,"content":"OK"}]}}'
            '{"type":"assistant","timestamp":"2026-12-15T10:02:00.000Z","message":{"content":[{"type":"tool_use","id":"t3","name":"Bash","input":{"command":"filedo query invalid"}}]}}'
            '{"type":"user","timestamp":"2026-12-15T10:02:00.500Z","message":{"content":[{"type":"tool_result","tool_use_id":"t3","is_error":true,"content":"Exit code 10\nbad option"}]}}'
        ) -join "`n"
        Write-Utf8 (Join-Path $mHome '.claude/projects/P--WINDOWS-FileDo/s1.jsonl') ($alphaMain + "`n")

        $alphaSub = @(
            '{"type":"assistant","timestamp":"2026-12-15T10:03:00.000Z","message":{"content":[{"type":"tool_use","id":"t4","name":"Bash","input":{"command":"cp x y"}}]}}'
            '{"type":"user","timestamp":"2026-12-15T10:03:00.400Z","message":{"content":[{"type":"tool_result","tool_use_id":"t4","is_error":true,"content":"Exit code 1\nmissing"}]}}'
        ) -join "`n"
        Write-Utf8 (Join-Path $mHome '.claude/projects/P--WINDOWS-FileDo/subagents/sub1.jsonl') ($alphaSub + "`n")

        # Project Beta (CyrFlip): 0 own, 1 bypass
        $betaMain = '{"type":"assistant","timestamp":"2026-12-15T11:00:00.000Z","message":{"content":[{"type":"tool_use","id":"t5","name":"Bash","input":{"command":"sha256sum app.zip"}}]}}'
        Write-Utf8 (Join-Path $mHome '.claude/projects/P--WINDOWS-CyrFlip/s2.jsonl') ($betaMain + "`n")

        $out = (& python $counter --home $mHome --agents claude --since 2026-12-15 --until 2026-12-15 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "metrics exit $LASTEXITCODE : $out"
        $j = $out | ConvertFrom-Json
        Assert ($j.duplicateCallsDropped -eq 1) "expected 1 duplicate dropped, got $($j.duplicateCallsDropped)"
        Assert ($j.tiers.main -eq 4 -and $j.tiers.subagent -eq 1) "tiers mismatch: main=$($j.tiers.main) sub=$($j.tiers.subagent)"
        Assert ($j.totals.ways.own.calls -eq 3 -and $j.totals.ways.own.fail -eq 2 -and $j.totals.ways.own.failWithoutVerdict -eq 1) "own fail/verdict mismatch"
        Assert ($j.totals.ways.own.medianMs -eq 300.0 -and $j.totals.ways.own.p90Ms -eq 500.0) "own timing mismatch: med=$($j.totals.ways.own.medianMs) p90=$($j.totals.ways.own.p90Ms)"
        Assert ($j.totals.ways.bypass.calls -eq 2 -and $j.totals.ways.bypass.fail -eq 1 -and $j.totals.ways.bypass.medianMs -eq 400.0) "bypass stats mismatch"
        Assert ($j.byProject.FileDo.own -eq 3 -and $j.byProject.FileDo.bypass -eq 1 -and $j.byProject.FileDo.sharePct -eq 75.0) "FileDo project counts wrong"
        Assert ($j.byProject.CyrFlip.own -eq 0 -and $j.byProject.CyrFlip.bypass -eq 1 -and $j.byProject.CyrFlip.sharePct -eq 0.0) "CyrFlip project counts wrong"
    }

    Test-Case '7. throwaway scripts total and text-edit-only subset, ignoring src scripts' {
        $twHome = Join-Path $scratch 'tw-home'
        $lines = @(
            @{ type = 'assistant'; timestamp = '2026-12-15T10:00:00Z'; message = @{ content = @(@{ type = 'tool_use'; id = 'w1'; name = 'Write'; input = @{ file_path = 'P:/WEB/demo/temp/fix.ps1'; content = '(Get-Content a.txt) -replace "x","y" | Set-Content a.txt' } }) } } | ConvertTo-Json -Compress -Depth 6
            @{ type = 'assistant'; timestamp = '2026-12-15T10:01:00Z'; message = @{ content = @(@{ type = 'tool_use'; id = 'w2'; name = 'Write'; input = @{ file_path = 'P:/WEB/demo/scratchpad/probe.py'; content = 'print(1 + 2)' } }) } } | ConvertTo-Json -Compress -Depth 6
            @{ type = 'assistant'; timestamp = '2026-12-15T10:02:00Z'; message = @{ content = @(@{ type = 'tool_use'; id = 'w3'; name = 'Write'; input = @{ file_path = 'P:/WEB/demo/src/app.py'; content = 'x.replace("a","b"); open("f").write(x)' } }) } } | ConvertTo-Json -Compress -Depth 6
        ) -join "`n"
        Write-Utf8 (Join-Path $twHome '.claude/projects/P--WEB-demo/tw.jsonl') ($lines + "`n")
        $out = (& python $counter --home $twHome --agents claude --since 2026-12-15 --until 2026-12-15 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "throwaway exit $LASTEXITCODE : $out"
        $j = $out | ConvertFrom-Json
        Assert ($j.totals.throwawayScripts.total -eq 2 -and $j.totals.throwawayScripts.textEditOnly -eq 1) "throwaway totals wrong: $($j.totals.throwawayScripts | ConvertTo-Json -Compress)"
        Assert ($j.byProject.demo.throwawayScripts.total -eq 2 -and $j.byProject.demo.throwawayScripts.textEditOnly -eq 1) "project throwaway counts wrong"
    }

    Test-Case '8. fallback-reason compliance (same-msg, pre-turn, post-call, missing, and unrelated prose)' {
        $fbHome = Join-Path $scratch 'fb-home'
        $lines = @(
            # 1) Same assistant message states fallback reason
            @{ type = 'assistant'; timestamp = '2026-12-15T10:00:00Z'; message = @{ content = @(
                @{ type = 'text'; text = 'Fallback to robocopy: FileDO lacks no matching command for this UNC flag.' }
                @{ type = 'tool_use'; id = 'fb1'; name = 'Bash'; input = @{ command = 'robocopy src dst' } }
            ) } } | ConvertTo-Json -Compress -Depth 6
            # 2) Preceding assistant text in same turn states reason
            @{ type = 'assistant'; timestamp = '2026-12-15T10:01:00Z'; message = @{ content = @(@{ type = 'text'; text = 'CyrFlip exit 12 switch-off, falling back to native screenshot.' }) } } | ConvertTo-Json -Compress -Depth 6
            @{ type = 'assistant'; timestamp = '2026-12-15T10:01:05Z'; message = @{ content = @(@{ type = 'tool_use'; id = 'fb2'; name = 'Bash'; input = @{ command = 'pwsh -Command "$g.CopyFromScreen(0,0,0,0,$s)"' } }) } } | ConvertTo-Json -Compress -Depth 6
            # 3) New user prompt resets turn, call has no reason before, then post-call assistant message supplies reason
            @{ type = 'user'; timestamp = '2026-12-15T10:02:00Z'; message = @{ content = 'next step' } } | ConvertTo-Json -Compress -Depth 6
            @{ type = 'assistant'; timestamp = '2026-12-15T10:02:10Z'; message = @{ content = @(@{ type = 'tool_use'; id = 'fb3'; name = 'Bash'; input = @{ command = 'tasklist' } }) } } | ConvertTo-Json -Compress -Depth 6
            @{ type = 'assistant'; timestamp = '2026-12-15T10:02:20Z'; message = @{ content = @(@{ type = 'text'; text = 'Used tasklist because FileDO is not running on this runner.' }) } } | ConvertTo-Json -Compress -Depth 6
            # 4) Missing reason (bare call after user prompt)
            @{ type = 'user'; timestamp = '2026-12-15T10:03:00Z'; message = @{ content = 'do copy' } } | ConvertTo-Json -Compress -Depth 6
            @{ type = 'assistant'; timestamp = '2026-12-15T10:03:10Z'; message = @{ content = @(@{ type = 'tool_use'; id = 'fb4'; name = 'Bash'; input = @{ command = 'cp a b' } }) } } | ConvertTo-Json -Compress -Depth 6
            # 5) Unrelated "not found" prose without own-program anchor must count as missing
            @{ type = 'user'; timestamp = '2026-12-15T10:04:00Z'; message = @{ content = 'check hash' } } | ConvertTo-Json -Compress -Depth 6
            @{ type = 'assistant'; timestamp = '2026-12-15T10:04:10Z'; message = @{ content = @(
                @{ type = 'text'; text = 'The config file was not found, checking hash.' }
                @{ type = 'tool_use'; id = 'fb5'; name = 'Bash'; input = @{ command = 'sha256sum a.zip' } }
            ) } } | ConvertTo-Json -Compress -Depth 6
        ) -join "`n"
        Write-Utf8 (Join-Path $fbHome '.claude/projects/demo/fb.jsonl') ($lines + "`n")
        $out = (& python $counter --home $fbHome --agents claude --since 2026-12-15 --until 2026-12-15 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "fb exit $LASTEXITCODE : $out"
        $j = $out | ConvertFrom-Json
        Assert ($j.totals.bypass -eq 5) "expected 5 bypass calls, got $($j.totals.bypass)"
        Assert ($j.totals.fallbackReason.present -eq 3 -and $j.totals.fallbackReason.missing -eq 2) "fallback reason counts wrong: $($j.totals.fallbackReason | ConvertTo-Json -Compress)"
    }

    Test-Case '8b. fallback marker calls are counted, with a reason or bare' {
        $mkHome = Join-Path $scratch 'mk-home'
        $commands = @(
            'du -sh . # filedo: refused exit 12'
            'SZA_OWN_PROGRAMS_FALLBACK=no-command du -sh .'
            'SZA_OWN_PROGRAMS_FALLBACK=1 du -sh .'
            'du -sh . # filedo:'
            'echo "# filedo: refused"'
        )
        $n = 0
        $lines = @(foreach ($c in $commands) {
            $n++
            @{ type = 'assistant'; timestamp = '2026-12-15T10:00:00Z'; message = @{ content = @(@{ type = 'tool_use'; id = "mk$n"; name = 'Bash'; input = @{ command = $c } }) } } | ConvertTo-Json -Compress -Depth 6
        }) -join "`n"
        Write-Utf8 (Join-Path $mkHome '.claude/projects/demo/mk.jsonl') ($lines + "`n")
        $out = (& python $counter --home $mkHome --agents claude --since 2026-12-15 --until 2026-12-15 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "mk exit $LASTEXITCODE : $out"
        $m = ($out | ConvertFrom-Json).totals.fallbackMarker
        Assert ($m.calls -eq 4 -and $m.withReason -eq 2 -and $m.bare -eq 2) "marker counts wrong: $($m | ConvertTo-Json -Compress)"
    }

    Test-Case '9. placebo split, --baseline comparison and privacy invariant' {
        $plHome = Join-Path $scratch 'pl-home'
        $baseLines = @(
            '{"type":"assistant","timestamp":"2026-12-01T10:00:00Z","message":{"content":[{"type":"tool_use","id":"p1","name":"Bash","input":{"command":"cp a b # SECRET_MARKER_XYZ"}}]}}'
            '{"type":"assistant","timestamp":"2026-12-05T10:00:00Z","message":{"content":[{"type":"tool_use","id":"p2","name":"Bash","input":{"command":"filedo copy a b"}}]}}'
        ) -join "`n"
        Write-Utf8 (Join-Path $plHome '.claude/projects/demo/base.jsonl') ($baseLines + "`n")
        $baseJson = Join-Path $scratch 'baseline.json'
        $outB = (& python $counter --home $plHome --agents claude --since 2026-12-01 --until 2026-12-07 --placebo-split 2026-12-04T00:00 --out $baseJson --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "baseline run failed: $outB"
        Assert ($outB -notmatch 'SECRET_MARKER_XYZ') "privacy leak in baseline JSON"
        $jb = $outB | ConvertFrom-Json
        Assert ($jb.placebo.half1.sharePct -eq 0.0 -and $jb.placebo.half2.sharePct -eq 100.0 -and $jb.placebo.driftPoints -eq 100.0) "placebo mismatch"

        $curLines = '{"type":"assistant","timestamp":"2026-12-15T10:00:00Z","message":{"content":[{"type":"tool_use","id":"c1","name":"Bash","input":{"command":"filedo copy x y"}}]}}'
        Write-Utf8 (Join-Path $plHome '.claude/projects/demo/cur.jsonl') ($curLines + "`n")
        $outC = (& python $counter --home $plHome --agents claude --since 2026-12-15 --until 2026-12-15 --baseline $baseJson --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "compare run failed: $outC"
        $jc = $outC | ConvertFrom-Json
        Assert ($jc.baselineComparison.deltaSharePoints -eq 50.0 -and -not $jc.baselineComparison.exceedsPlacebo -and $jc.baselineComparison.isPartialWindow -and $jc.baselineComparison.verdict -eq 'indistinguishable-from-drift') "baselineComparison wrong: $($jc.baselineComparison | ConvertTo-Json -Compress)"
    }

    Test-Case '10. --families override changes classification and bad inputs exit 2' {
        $famHome = Join-Path $scratch 'fam-home'
        $line = '{"type":"assistant","timestamp":"2026-12-15T10:00:00Z","message":{"content":[{"type":"tool_use","id":"x1","name":"Bash","input":{"command":"custom-bypass foo"}}]}}'
        Write-Utf8 (Join-Path $famHome '.claude/projects/demo/x.jsonl') ($line + "`n")
        $customFam = Join-Path $scratch 'custom-families.json'
        $famJson = '{"schema":1,"families":[{"id":"custom_step","program":"filedo","ownPattern":"(?i)\\bfiledo\\s+custom\\b","bypassHeads":["custom-bypass"]}]}'
        Write-Utf8 $customFam $famJson

        $out = (& python $counter --home $famHome --agents claude --since 2026-12-15 --until 2026-12-15 --families $customFam --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "custom families exit $LASTEXITCODE : $out"
        $j = $out | ConvertFrom-Json
        Assert ($j.byKind.custom_step.bypass -eq 1 -and $j.totals.bypass -eq 1) "custom family override did not classify"

        $null = & python $counter --home $famHome --families (Join-Path $scratch 'missing-fam.json') 2>&1
        Assert ($LASTEXITCODE -eq 2) "expected exit 2 on missing --families"
        $null = & python $counter --home $famHome --baseline (Join-Path $scratch 'missing-base.json') 2>&1
        Assert ($LASTEXITCODE -eq 2) "expected exit 2 on missing --baseline"
    }

    Test-Case '11. --write-portfolio feeds pq status and pq brief without scanning transcripts (zero-adoption first)' {
        $pqRoot = Join-Path $scratch 'pq-root'
        $repoA = Join-Path $scratch 'repos/RepoAlpha'
        $repoB = Join-Path $scratch 'repos/RepoBeta'
        $null = New-Item -ItemType Directory -Path $pqRoot, $repoA, $repoB -Force
        Write-Utf8 (Join-Path $repoA '.sza-profile.json') '{}'
        Write-Utf8 (Join-Path $repoB '.sza-profile.json') '{}'
        $regObj = @{
            schema = 1
            maxWorkers = 1
            repos = @(
                @{ key = 'alpha'; path = $repoA; enabled = $true; rank = 10; hold = $false; maxWorkers = 1; permissionMode = 'dontAsk' },
                @{ key = 'beta';  path = $repoB; enabled = $true; rank = 20; hold = $false; maxWorkers = 1; permissionMode = 'dontAsk' }
            )
            agents = @()
        } | ConvertTo-Json -Depth 6
        Write-Utf8 (Join-Path $pqRoot 'repos.json') $regObj

        $pHome = Join-Path $scratch 'pq-home'
        $aLines = '{"type":"assistant","timestamp":"2026-12-15T10:00:00Z","message":{"content":[{"type":"tool_use","id":"a1","name":"Bash","input":{"command":"filedo copy a b"}}]}}'
        $bLines = '{"type":"assistant","timestamp":"2026-12-15T10:00:00Z","message":{"content":[{"type":"tool_use","id":"b1","name":"Bash","input":{"command":"cp a b"}}]}}'
        Write-Utf8 (Join-Path $pHome '.claude/projects/P--WINDOWS-RepoAlpha/s.jsonl') ($aLines + "`n")
        Write-Utf8 (Join-Path $pHome '.claude/projects/P--WINDOWS-RepoBeta/s.jsonl') ($bLines + "`n")

        $savedPqRoot = $env:SZA_PORTFOLIO_ROOT
        try {
            $env:SZA_PORTFOLIO_ROOT = $pqRoot
            $pqScript = Join-Path $repoRoot 'tools/harness/portfolio/pq.ps1'

            # Absent snapshot -> fail open, no extra lines, JSON present=false
            $stAbsent = (& pwsh -NoProfile -File $pqScript status -Json 2>&1) -join "`n"
            Assert ($LASTEXITCODE -eq 0) "pq status absent snapshot exit $LASTEXITCODE : $stAbsent"
            $jAbsent = $stAbsent | ConvertFrom-Json
            Assert ($jAbsent.ownPrograms.present -eq $false) "absent snapshot should report present=false"

            # Write snapshot via counter
            $wOut = (& python $counter --home $pHome --agents claude --since 2026-12-15 --until 2026-12-15 --write-portfolio --json 2>&1) -join "`n"
            Assert ($LASTEXITCODE -eq 0) "write-portfolio exit $LASTEXITCODE : $wOut"
            Assert (Test-Path -LiteralPath (Join-Path $pqRoot 'own-programs-adoption.json')) "snapshot file not written"

            $stText = (& pwsh -NoProfile -File $pqScript status 2>&1) -join "`n"
            Assert ($LASTEXITCODE -eq 0) "pq status text exit $LASTEXITCODE : $stText"
            Assert ($stText -match 'Own-programs adoption \(\d{4}-\d{2}-\d{2}, 2026-12-15\.\.2026-12-15\): 50\.0% \(1/2, missing reason 1\)') "pq status missing adoption headline: $stText"
            Assert ($stText -match 'by project: beta 0(\.0)?% \(0/1\), alpha 100(\.0)?% \(1/1\)') "pq status should list zero-adoption beta first: $stText"
            Assert ($stText -match '(?m)^waiting for you:.*-> pq inbox\s*$') "pq status must still end with waiting line: $stText"

            $brText = (& pwsh -NoProfile -File $pqScript brief 2>&1) -join "`n"
            Assert ($LASTEXITCODE -eq 0) "pq brief exit $LASTEXITCODE : $brText"
            Assert ($brText -match 'Own-programs adoption \(.*50\.0% \(1/2, missing reason 1\)') "pq brief missing adoption headline: $brText"

            # Corrupt snapshot fails open
            Write-Utf8 (Join-Path $pqRoot 'own-programs-adoption.json') '{not valid json'
            $stCorrupt = (& pwsh -NoProfile -File $pqScript status -Json 2>&1) -join "`n"
            Assert ($LASTEXITCODE -eq 0) "pq status corrupt snapshot exit $LASTEXITCODE : $stCorrupt"
            Assert (($stCorrupt | ConvertFrom-Json).ownPrograms.present -eq $false) "corrupt snapshot should fail open"
        }
        finally {
            if ($null -eq $savedPqRoot) { Remove-Item Env:SZA_PORTFOLIO_ROOT -ErrorAction SilentlyContinue }
            else { $env:SZA_PORTFOLIO_ROOT = $savedPqRoot }
        }
    }
    Test-Case '12. CANONR-0761 recursive name search and admin query bypasses stay valid in families table' {
        $gHome = Join-Path $scratch 'guard-fam-home'
        $cmds = @(
            'find . -name "*.cs"'
            'find src -iname "*.md"'
            'Get-WinEvent -LogName Application -MaxEvents 5'
            'Get-EventLog -LogName System -Newest 5'
            'wevtutil qe System /c:5'
            'filedo query events --log Application --json'
        )
        $lines = foreach ($c in $cmds) {
            @{ timestamp = '2026-12-23T10:00:00Z'; message = @{ content = @(@{ type = 'tool_use'; name = 'Bash'; input = @{ command = $c } }) } } | ConvertTo-Json -Compress -Depth 6
        }
        Write-Utf8 (Join-Path $gHome '.claude/projects/demo/g.jsonl') (($lines -join "`n") + "`n")
        $out = (& python $counter --home $gHome --agents claude --since 2026-12-23 --until 2026-12-23 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "guard families exit $LASTEXITCODE : $out"
        $j = $out | ConvertFrom-Json
        Assert ($j.byKind.list_size.bypass -eq 2) "expected list_size bypass=2, got $($j.byKind.list_size.bypass)"
        Assert ($j.byKind.sys_query.bypass -eq 3 -and $j.byKind.sys_query.own -eq 1) "expected sys_query bypass=3 own=1, got $($j.byKind.sys_query | ConvertTo-Json -Compress)"
    }
    Test-Case '13. CANONR-0831 FILEDO-0946 batch families (own vs bypass and exclusions)' {
        $bHome = Join-Path $scratch 'batch0946-home'
        $cmds = @(
            'filedo run --timeout 30s --json -- make test'
            'Start-Job { 1 }'
            'Start-Process pwsh -Verb RunAs -Wait'
            'filedo process stop --pid 1234 --json'
            'taskkill /pid 1234 /f'
            'filedo data get a.json version --json'
            "jq '.version' a.json"
            'filedo holders app.log --json'
            'handle.exe app.log'
            'filedo prune logs --older 7d --json'
            'Unblock-File app.zip'
            'filedo query ports --listen --json'
            'netstat -ano'
            'curl https://example.com/api'
            'filedo tail app.log --json'
            'tail -f app.log'
            'filedo can run --json'
            'filedo query env --json'
            'where.exe git'
            'reg query HKLM\SAM'
        )
        $lines = foreach ($c in $cmds) {
            @{ timestamp = '2026-12-24T10:00:00Z'; message = @{ content = @(@{ type = 'tool_use'; name = 'Bash'; input = @{ command = $c } }) } } | ConvertTo-Json -Compress -Depth 6
        }
        Write-Utf8 (Join-Path $bHome '.claude/projects/demo/b0946.jsonl') (($lines -join "`n") + "`n")
        $out = (& python $counter --home $bHome --agents claude --since 2026-12-24 --until 2026-12-24 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "batch0946 exit $LASTEXITCODE : $out"
        $j = $out | ConvertFrom-Json
        Assert ($j.byKind.proc_run.own -eq 1 -and $j.byKind.proc_run.bypass -eq 1) "proc_run mismatch: $($j.byKind.proc_run | ConvertTo-Json -Compress)"
        Assert ($j.byKind.proc_manage.own -eq 1 -and $j.byKind.proc_manage.bypass -eq 1) "proc_manage mismatch: $($j.byKind.proc_manage | ConvertTo-Json -Compress)"
        Assert ($j.byKind.data_ops.own -eq 1 -and $j.byKind.data_ops.bypass -eq 1) "data_ops mismatch: $($j.byKind.data_ops | ConvertTo-Json -Compress)"
        Assert ($j.byKind.file_holders.own -eq 1 -and $j.byKind.file_holders.bypass -eq 1) "file_holders mismatch: $($j.byKind.file_holders | ConvertTo-Json -Compress)"
        Assert ($j.byKind.fs_meta.own -eq 1 -and $j.byKind.fs_meta.bypass -eq 1) "fs_meta mismatch: $($j.byKind.fs_meta | ConvertTo-Json -Compress)"
        Assert ($j.byKind.net_fetch.own -eq 1 -and $j.byKind.net_fetch.bypass -eq 1) "net_fetch mismatch: $($j.byKind.net_fetch | ConvertTo-Json -Compress)"
        Assert ($j.byKind.lock_watch.own -eq 1 -and $j.byKind.lock_watch.bypass -eq 1) "lock_watch mismatch: $($j.byKind.lock_watch | ConvertTo-Json -Compress)"
        Assert ($j.byKind.file_ops.own -eq 1) "file_ops can mismatch: $($j.byKind.file_ops | ConvertTo-Json -Compress)"
        Assert ($j.byKind.sys_query.own -eq 1 -and $j.byKind.sys_query.bypass -eq 1) "sys_query mismatch: $($j.byKind.sys_query | ConvertTo-Json -Compress)"
        Assert ($j.totals.own -eq 9 -and $j.totals.bypass -eq 8) "totals mismatch: own=$($j.totals.own) bypass=$($j.totals.bypass)"
    }
    Test-Case '14. CANONR-0856 interactive vs robot session separation and --session-kind filtering' {
        $skHome = Join-Path $scratch 'sk-home'
        # Claude robot (entrypoint sdk-cli) + Claude interactive (entrypoint cli)
        $cRobot = @(
            '{"type":"user","entrypoint":"sdk-cli","timestamp":"2026-12-24T10:00:00Z","message":{"content":"<command-name>/sza:spec-to-audit</command-name>"}}'
            '{"type":"assistant","timestamp":"2026-12-24T10:00:01Z","message":{"content":[{"type":"tool_use","id":"cr1","name":"Bash","input":{"command":"cp a b"}}]}}'
        ) -join "`n"
        $cChat = @(
            '{"type":"user","entrypoint":"cli","timestamp":"2026-12-24T10:01:00Z","message":{"content":"please copy this file"}}'
            '{"type":"assistant","timestamp":"2026-12-24T10:01:01Z","message":{"content":[{"type":"tool_use","id":"cc1","name":"Bash","input":{"command":"filedo copy a b"}}]}}'
        ) -join "`n"
        Write-Utf8 (Join-Path $skHome '.claude/projects/P--WEB-demo/robot.jsonl') ($cRobot + "`n")
        Write-Utf8 (Join-Path $skHome '.claude/projects/P--WEB-demo/chat.jsonl') ($cChat + "`n")

        # Gemini/AGY robot (USER_INPUT with lease prompt) + AGY interactive (USER_INPUT chat with JSON-escaped CommandLine)
        $gRobot = @(
            '{"type":"USER_INPUT","created_at":"2026-12-24T10:02:00Z","content":"<USER_REQUEST>\nYou have no slash commands. Your ticket lease for DEMO-1 is already reserved under id abc.\n</USER_REQUEST>"}'
            '{"type":"PLANNER_RESPONSE","created_at":"2026-12-24T10:02:01Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"du -sh .\""}}]}'
        ) -join "`n"
        $gChat = @(
            '{"type":"USER_INPUT","created_at":"2026-12-24T10:03:00Z","content":"<USER_REQUEST>\nCheck folder sizes.\n</USER_REQUEST>"}'
            '{"type":"PLANNER_RESPONSE","created_at":"2026-12-24T10:03:01Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"filedo sizes \\\"P:\\\\demo\\\" --json\""}}]}'
        ) -join "`n"
        Write-Utf8 (Join-Path $skHome '.gemini/antigravity-cli/brain/g-rob/.system_generated/logs/transcript.jsonl') ($gRobot + "`n")
        Write-Utf8 (Join-Path $skHome '.gemini/antigravity-cli/brain/g-chat/.system_generated/logs/transcript.jsonl') ($gChat + "`n")

        $outAll = (& python $counter --home $skHome --agents claude,gemini --since 2026-12-24 --until 2026-12-24 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "sk all exit $LASTEXITCODE : $outAll"
        $ja = $outAll | ConvertFrom-Json
        Assert ($ja.sessionKindFilter -eq 'all') "expected filter=all"
        Assert ($ja.bySessionKind.interactive.sessions -eq 2 -and $ja.bySessionKind.interactive.own -eq 2 -and $ja.bySessionKind.interactive.bypass -eq 0 -and $ja.bySessionKind.interactive.sharePct -eq 100.0) "interactive breakdown wrong: $($ja.bySessionKind.interactive | ConvertTo-Json -Compress)"
        Assert ($ja.bySessionKind.robot.sessions -eq 2 -and $ja.bySessionKind.robot.own -eq 0 -and $ja.bySessionKind.robot.bypass -eq 2 -and $ja.bySessionKind.robot.sharePct -eq 0.0) "robot breakdown wrong: $($ja.bySessionKind.robot | ConvertTo-Json -Compress)"
        Assert ($ja.bySessionKind.interactive.byAgent.claude.own -eq 1 -and $ja.bySessionKind.interactive.byAgent.gemini.own -eq 1) "per-agent interactive wrong"

        $outInt = (& python $counter --home $skHome --agents claude,gemini --since 2026-12-24 --until 2026-12-24 --session-kind interactive --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "sk interactive exit $LASTEXITCODE : $outInt"
        $ji = $outInt | ConvertFrom-Json
        Assert ($ji.sessionKindFilter -eq 'interactive' -and $ji.totalShellCalls -eq 2 -and $ji.totals.own -eq 2 -and $ji.totals.bypass -eq 0) "filtered interactive wrong"

        $outRob = (& python $counter --home $skHome --agents claude,gemini --since 2026-12-24 --until 2026-12-24 --session-kind robot --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "sk robot exit $LASTEXITCODE : $outRob"
        $jr = $outRob | ConvertFrom-Json
        Assert ($jr.sessionKindFilter -eq 'robot' -and $jr.totalShellCalls -eq 2 -and $jr.totals.own -eq 0 -and $jr.totals.bypass -eq 2) "filtered robot wrong"
    }
    Test-Case '15. CANONR-1110 Claude Code mcp__filedo__* mapping, dedup, error/timing resolution, and non-filedo exclusion' {
        $mcpHome = Join-Path $scratch 'claude-mcp-home'
        $mcpTools = @(
            'copy', 'checksum', 'compare', 'list', 'sizes',
            'delete', 'move', 'undo', 'find_text', 'read_text',
            'replace_text', 'wait', 'processes', 'past', 'file_info', 'exists'
        )
        $lines = [Collections.Generic.List[string]]::new()
        $idx = 0
        foreach ($t in $mcpTools) {
            $idx++
            $id = "mc$idx"
            $ts = ('2026-12-25T10:00:{0:D2}.000Z' -f $idx)
            $lines.Add((@{ type = 'assistant'; timestamp = $ts; message = @{ content = @(@{ type = 'tool_use'; id = $id; name = "mcp__filedo__$t"; input = @{} }) } } | ConvertTo-Json -Compress -Depth 6))
            if ($t -eq 'copy') {
                $lines.Add((@{ type = 'user'; timestamp = '2026-12-25T10:00:01.250Z'; message = @{ content = @(@{ type = 'tool_result'; tool_use_id = $id; is_error = $true; content = 'Exit code 10' }) } } | ConvertTo-Json -Compress -Depth 6))
            }
            if ($t -eq 'list') {
                $lines.Add((@{ type = 'user'; timestamp = '2026-12-25T10:00:04.150Z'; message = @{ content = @(@{ type = 'tool_result'; tool_use_id = $id; is_error = $false; content = 'ok' }) } } | ConvertTo-Json -Compress -Depth 6))
                # Duplicate tool_use id must be dropped
                $lines.Add((@{ type = 'assistant'; timestamp = '2026-12-25T10:00:04.200Z'; message = @{ content = @(@{ type = 'tool_use'; id = $id; name = "mcp__filedo__$t"; input = @{} }) } } | ConvertTo-Json -Compress -Depth 6))
            }
        }
        # Non-filedo MCP tool must be ignored
        $lines.Add((@{ type = 'assistant'; timestamp = '2026-12-25T10:00:30.000Z'; message = @{ content = @(@{ type = 'tool_use'; id = 'gh1'; name = 'mcp__github__list_issues'; input = @{} }) } } | ConvertTo-Json -Compress -Depth 6))
        Write-Utf8 (Join-Path $mcpHome '.claude/projects/P--WEB-demo/mcp.jsonl') (($lines -join "`n") + "`n")

        $out = (& python $counter --home $mcpHome --agents claude --since 2026-12-25 --until 2026-12-25 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "claude mcp exit $LASTEXITCODE : $out"
        $j = $out | ConvertFrom-Json
        Assert ($j.totalShellCalls -eq 0 -and $j.totalMcpCalls -eq 16 -and $j.duplicateCallsDropped -eq 1) "totals/dedup wrong: shell=$($j.totalShellCalls) mcp=$($j.totalMcpCalls) dup=$($j.duplicateCallsDropped)"
        Assert ($j.totals.own -eq 16 -and $j.totals.cliOwn -eq 0 -and $j.totals.mcpCalls -eq 16 -and $j.totals.mcpSharePct -eq 100.0 -and $j.totals.bypass -eq 0) "totals mcp breakdown wrong: $($j.totals | ConvertTo-Json -Compress)"
        Assert ($j.byAgent.claude.shellCalls -eq 0 -and $j.byAgent.claude.mcpCalls -eq 16 -and $j.byAgent.claude.mcpSharePct -eq 100.0) "claude agent mcp breakdown wrong: $($j.byAgent.claude | ConvertTo-Json -Compress)"
        $expected = @{ copy = 1; compare_hash = 2; list_size = 2; delete_move = 3; text_ops = 3; wait_poll = 1; sys_query = 2; file_ops = 2 }
        foreach ($k in $expected.Keys) {
            $row = $j.byKind.$k
            Assert ($row.own -eq $expected[$k] -and $row.mcpCalls -eq $expected[$k] -and $row.mcpSharePct -eq 100.0) "byKind.$k mismatch: $($row | ConvertTo-Json -Compress)"
        }
        Assert ($j.totals.ways.own.calls -eq 16 -and $j.totals.ways.own.fail -eq 1 -and $j.totals.ways.own.failWithoutVerdict -eq 1 -and $j.totals.ways.own.timed -eq 2 -and $j.totals.ways.own.medianMs -eq 150.0 -and $j.totals.ways.own.p90Ms -eq 250.0) "mcp result/timing mismatch: $($j.totals.ways.own | ConvertTo-Json -Compress)"
    }
    Test-Case '16. CANONR-1110 Antigravity CLI and GUI call_mcp_tool parsing (quoted, escaped, truncated) and non-filedo exclusion' {
        $agHome = Join-Path $scratch 'agy-mcp-home'
        $cliLines = @(
            # 1) Dict args with JSON-quoted ServerName and ToolName (live transcript shape)
            '{"created_at":"2026-12-25T11:00:00Z","type":"PLANNER_RESPONSE","tool_calls":[{"id":"a1","name":"call_mcp_tool","args":{"ServerName":"\"filedo\"","ToolName":"\"list\"","Arguments":"{\"path\":\"P:\\\\demo\"}"}}]}'
            # 2) Escaped JSON string args with escaped quotes inside Arguments
            (@{ created_at = '2026-12-25T11:00:01Z'; type = 'PLANNER_RESPONSE'; tool_calls = @(@{ id = 'a2'; name = 'call_mcp_tool'; args = '{"ServerName":"filedo","ToolName":"find_text","Arguments":"{\"pattern\":\"hello \\\"world\\\"\"}"}' }) } | ConvertTo-Json -Compress -Depth 6)
            # 3) Dict args where inner Arguments JSON is truncated/invalid (must still count)
            '{"created_at":"2026-12-25T11:00:02Z","type":"PLANNER_RESPONSE","tool_calls":[{"id":"a3","name":"call_mcp_tool","args":{"ServerName":"\"filedo\"","ToolName":"\"list\"","Arguments":"{\"path\":\"P:\\\\truncated"}}]}'
            # 4) Raw string args truncated mid-Arguments (fallback regex extracts ServerName/ToolName)
            (@{ created_at = '2026-12-25T11:00:03Z'; type = 'PLANNER_RESPONSE'; tool_calls = @(@{ id = 'a4'; name = 'call_mcp_tool'; args = '{"ServerName":"filedo","ToolName":"replace_text","Arguments":"{\"old\":\"abc' }) } | ConvertTo-Json -Compress -Depth 6)
            # 5) Non-filedo MCP server (must be ignored)
            '{"created_at":"2026-12-25T11:00:04Z","type":"PLANNER_RESPONSE","tool_calls":[{"id":"a5","name":"call_mcp_tool","args":{"ServerName":"\"github\"","ToolName":"\"get_issue\"","Arguments":"{}"}}]}'
        ) -join "`n"
        $guiLines = @(
            '{"created_at":"2026-12-25T12:00:00Z","type":"PLANNER_RESPONSE","tool_calls":[{"id":"g1","name":"call_mcp_tool","args":{"ServerName":"\"filedo\"","ToolName":"\"processes\"","Arguments":"{}"}}]}'
            '{"created_at":"2026-12-25T12:00:01Z","type":"PLANNER_RESPONSE","tool_calls":[{"id":"g2","name":"call_mcp_tool","args":{"ServerName":"\"filedo\"","ToolName":"\"past\"","Arguments":"{}"}}]}'
        ) -join "`n"
        Write-Utf8 (Join-Path $agHome '.gemini/antigravity-cli/brain/conv-cli/.system_generated/logs/transcript.jsonl') ($cliLines + "`n")
        Write-Utf8 (Join-Path $agHome '.gemini/antigravity/brain/conv-gui/.system_generated/logs/transcript.jsonl') ($guiLines + "`n")

        $out = (& python $counter --home $agHome --agents gemini --since 2026-12-25 --until 2026-12-25 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "agy mcp exit $LASTEXITCODE : $out"
        $j = $out | ConvertFrom-Json
        Assert ($j.totalShellCalls -eq 0 -and $j.totalMcpCalls -eq 6) "agy totals wrong: shell=$($j.totalShellCalls) mcp=$($j.totalMcpCalls)"
        Assert ($j.byAgent.gemini.shellCalls -eq 0 -and $j.byAgent.gemini.mcpCalls -eq 6 -and $j.byAgent.gemini.own -eq 6 -and $j.byAgent.gemini.mcpSharePct -eq 100.0) "gemini agent mcp wrong: $($j.byAgent.gemini | ConvertTo-Json -Compress)"
        Assert ($j.byKind.list_size.mcpCalls -eq 2 -and $j.byKind.text_ops.mcpCalls -eq 2 -and $j.byKind.sys_query.mcpCalls -eq 2) "agy byKind mismatch: list=$($j.byKind.list_size.mcpCalls) text=$($j.byKind.text_ops.mcpCalls) sys=$($j.byKind.sys_query.mcpCalls)"
    }
    Test-Case '17. CANONR-1110 non-double-counting and backward-compatible baseline / portfolio output' {
        $mixHome = Join-Path $scratch 'mix-mcp-home'
        $cLines = @(
            '{"type":"assistant","timestamp":"2026-12-25T10:00:00Z","message":{"content":[{"type":"tool_use","id":"m1","name":"Bash","input":{"command":"filedo copy a b"}}]}}'
            '{"type":"assistant","timestamp":"2026-12-25T10:00:01Z","message":{"content":[{"type":"tool_use","id":"m2","name":"Bash","input":{"command":"cp a b"}}]}}'
            '{"type":"assistant","timestamp":"2026-12-25T10:00:02Z","message":{"content":[{"type":"tool_use","id":"m3","name":"Bash","input":{"command":"rg \"mcp__filedo__list\" tools/"}}]}}'
            '{"type":"assistant","timestamp":"2026-12-25T10:00:03Z","message":{"content":[{"type":"tool_use","id":"m4","name":"Bash","input":{"command":"rg \"call_mcp_tool\" tools/"}}]}}'
            '{"type":"assistant","timestamp":"2026-12-25T10:00:04Z","message":{"content":[{"type":"tool_use","id":"m5","name":"mcp__filedo__copy","input":{}}]}}'
        ) -join "`n"
        $gLines = @(
            '{"created_at":"2026-12-25T10:01:00Z","type":"PLANNER_RESPONSE","tool_calls":[{"id":"gm1","name":"run_command","args":{"CommandLine":"\"filedo sizes .\""}}]}'
            '{"created_at":"2026-12-25T10:01:01Z","type":"PLANNER_RESPONSE","tool_calls":[{"id":"gm2","name":"call_mcp_tool","args":{"ServerName":"\"filedo\"","ToolName":"\"sizes\"","Arguments":"{}"}}]}'
        ) -join "`n"
        Write-Utf8 (Join-Path $mixHome '.claude/projects/P--WEB-demo/mix.jsonl') ($cLines + "`n")
        Write-Utf8 (Join-Path $mixHome '.gemini/antigravity-cli/brain/mix-cli/.system_generated/logs/transcript.jsonl') ($gLines + "`n")

        # Older baseline JSON without MCP fields must remain compatible
        $oldBase = Join-Path $scratch 'old-schema2-baseline.json'
        Write-Utf8 $oldBase '{"schema":2,"period":{"since":"2026-12-10","until":"2026-12-16","days":7},"totals":{"own":1,"bypass":1,"sharePct":50.0},"placebo":{"driftPoints":5.0}}'

        $pqRoot2 = Join-Path $scratch 'pq-root-mcp'
        $repoDemo = Join-Path $scratch 'repos-mcp/demo'
        $null = New-Item -ItemType Directory -Path $pqRoot2, $repoDemo -Force
        Write-Utf8 (Join-Path $repoDemo '.sza-profile.json') '{}'
        Write-Utf8 (Join-Path $pqRoot2 'repos.json') (@{
            schema = 1
            maxWorkers = 1
            repos = @(@{ key = 'demo'; path = $repoDemo; enabled = $true; rank = 10; hold = $false; maxWorkers = 1; permissionMode = 'dontAsk' })
            agents = @()
        } | ConvertTo-Json -Depth 6)

        $savedPqRoot = $env:SZA_PORTFOLIO_ROOT
        try {
            $env:SZA_PORTFOLIO_ROOT = $pqRoot2
            $outJson = (& python $counter --home $mixHome --agents claude,gemini --since 2026-12-25 --until 2026-12-25 --baseline $oldBase --write-portfolio --json 2>&1) -join "`n"
            Assert ($LASTEXITCODE -eq 0) "mix json exit $LASTEXITCODE : $outJson"
            $j = $outJson | ConvertFrom-Json
            Assert ($j.totalShellCalls -eq 5 -and $j.totalMcpCalls -eq 2) "shell/mcp separation wrong: shell=$($j.totalShellCalls) mcp=$($j.totalMcpCalls)"
            Assert ($j.totals.own -eq 4 -and $j.totals.cliOwn -eq 2 -and $j.totals.mcpCalls -eq 2 -and $j.totals.mcpSharePct -eq 50.0 -and $j.totals.bypass -eq 1 -and $j.totals.sharePct -eq 80.0) "mix totals wrong: $($j.totals | ConvertTo-Json -Compress)"
            Assert ($j.byProject.demo.shellCalls -eq 4 -and $j.byProject.demo.mcpCalls -eq 1 -and $j.byProject.demo.own -eq 2 -and $j.byProject.demo.bypass -eq 1) "demo project wrong: $($j.byProject.demo | ConvertTo-Json -Compress)"
            Assert ($j.baselineComparison.deltaSharePoints -eq 30.0) "baseline comparison wrong: $($j.baselineComparison | ConvertTo-Json -Compress)"

            $outText = (& python $counter --home $mixHome --agents claude,gemini --since 2026-12-25 --until 2026-12-25 2>&1) -join "`n"
            Assert ($LASTEXITCODE -eq 0) "mix text exit $LASTEXITCODE : $outText"
            Assert ($outText -match 'count-own-programs: own=4 bypass=1 share=80\.0% across 5 shell call\(s\), 2 MCP call\(s\) \(MCP share 50\.0%\)') "unexpected mix summary: $outText"

            $pqScript = Join-Path $repoRoot 'tools/harness/portfolio/pq.ps1'
            $stOut = (& pwsh -NoProfile -File $pqScript status -Json 2>&1) -join "`n"
            Assert ($LASTEXITCODE -eq 0) "pq status exit $LASTEXITCODE : $stOut"
            Assert (($stOut | ConvertFrom-Json).ownPrograms.present -eq $true) "pq status failed to read snapshot with MCP fields"
            $brOut = (& pwsh -NoProfile -File $pqScript brief 2>&1) -join "`n"
            Assert ($LASTEXITCODE -eq 0) "pq brief exit $LASTEXITCODE : $brOut"
        }
        finally {
            if ($null -eq $savedPqRoot) { Remove-Item Env:SZA_PORTFOLIO_ROOT -ErrorAction SilentlyContinue }
            else { $env:SZA_PORTFOLIO_ROOT = $savedPqRoot }
        }
    }
    Test-Case '18. CANONR-1411 proc_run recognizes filedo run --detach, run wait, run --log, and job run --place queue' {
        $bgHome = Join-Path $scratch 'bg-proc-home'
        $cmds = @(
            'filedo run --detach --json -- make build'
            'filedo run wait 42 --json'
            'filedo run --log build.log --timeout 5m --json -- make test'
            'filedo job run --place queue --queue state --json -- data append state.jsonl'
            'Start-Job { make build }'
            'Start-Process make -Wait'
        )
        $lines = foreach ($c in $cmds) {
            @{ timestamp = '2026-12-28T10:00:00Z'; message = @{ content = @(@{ type = 'tool_use'; name = 'Bash'; input = @{ command = $c } }) } } | ConvertTo-Json -Compress -Depth 6
        }
        Write-Utf8 (Join-Path $bgHome '.claude/projects/demo/bg.jsonl') (($lines -join "`n") + "`n")
        $out = (& python $counter --home $bgHome --agents claude --since 2026-12-28 --until 2026-12-28 --json 2>&1) -join "`n"
        Assert ($LASTEXITCODE -eq 0) "bg proc_run exit $LASTEXITCODE : $out"
        $j = $out | ConvertFrom-Json
        Assert ($j.byKind.proc_run.own -eq 4 -and $j.byKind.proc_run.bypass -eq 2) "proc_run bg mismatch: $($j.byKind.proc_run | ConvertTo-Json -Compress)"
    }
}
finally {
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($script:failed -gt 0) {
    Write-Host "count-own-programs.tests: FAILED ($($script:failed) failed, $($script:passed) passed)" -ForegroundColor Red
    exit 1
}
Write-Host "count-own-programs.tests: OK ($($script:passed) cases)" -ForegroundColor Green
exit 0
