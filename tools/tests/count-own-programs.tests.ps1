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
        Assert ($j.byKind.screenshot.own -eq 1 -and $j.byKind.exchange_schedule.own -eq 1) "screenshot/exchange counts wrong"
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
