#requires -Version 7.0
<#
    CANONR-1382: waiting-worker and pass-monitor idle CPU reductions.
    Cases:
      1. Get-PqStopFiles parity: STOP, STOP-worker__, STOP-repo__, STOP-agent__, STOP-ticket__, junk skipped, bad level -> pass, absent root -> empty.
      2. Get-PqStopFiles with no STOP* files after Close-SzaFileDoMcpClient makes zero FileDO calls and never reopens filedo engine serve.
      3. loop.ps1 static invariants: main idle wait, slot-wait, noAgent wait, memory-floor wait, and pause wait check stops once per tick, use $script:PqIdleWaitSliceMs (5000 ms), pause wait closes MCP client, and case 6d routing stays intact.
      4. Idle wait slice executes one stop check per tick, keeps MCP client closed, and wakes promptly when STOP appears mid-wait.
      5. Find-PqAgyTranscript caches directory scans by brain folder mtime and line-1 metadata across appends; new folder invalidates cache.
      6. Step-PqPassFollower -Kind agy backs off on misses, wakes immediately on brain folder mtime change, and performs zero steady-state rescans once matched.
      7. Step-PqPassMilestoneMonitor with a plan folder makes zero FileDO list-files calls and still emits PLAN updates on phase edits.
    Touches only a temporary scratch directory under TEMP (removed unless -KeepScratch is passed).
    Exit codes: 0 all cases passed; 1 any assertion failed.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$harness = Join-Path $repo 'tools\harness'
$pqLib = Join-Path $harness 'portfolio\lib'

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-idle-cpu-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$stateDir = Join-Path $scratch 'fd-state'
$statsLog = Join-Path $scratch 'stats.jsonl'
$portfolio = Join-Path $scratch 'portfolio'
[void][IO.Directory]::CreateDirectory($stateDir)
[void][IO.Directory]::CreateDirectory($portfolio)

$savedRoot = $env:SZA_PORTFOLIO_ROOT
$savedStateDir = $env:FILEDO_STATE_DIR
$savedStatsLog = $env:FILEDO_CLI_STATS_LOG
$savedMcpAfter = $env:FILEDO_CLI_MCP_AFTER

$env:SZA_PORTFOLIO_ROOT = $portfolio
$env:FILEDO_STATE_DIR = $stateDir
$env:FILEDO_CLI_STATS_LOG = $statsLog
$env:FILEDO_CLI_MCP_AFTER = '1'

$script:passed = 0
$script:failed = 0

function Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Case([string]$Name, [scriptblock]$Body) {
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

function Read-StatsRows([string]$Path) {
    if (-not [IO.File]::Exists($Path)) { return @() }
    return @([IO.File]::ReadAllLines($Path) | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

try {
    . (Join-Path $pqLib 'paths.ps1')
    . (Join-Path $pqLib 'events.ps1')
    . (Join-Path $pqLib 'registry.ps1')
    . (Join-Path $pqLib 'queue-file.ps1')
    . (Join-Path $pqLib 'ledger-watch.ps1')
    . (Join-Path $pqLib 'occupancy.ps1')
    . (Join-Path $pqLib 'loop.ps1')
    . (Join-Path $pqLib 'stop.ps1')
    . (Join-Path $pqLib 'console.ps1')

    Case '1. Get-PqStopFiles parity across all stop shapes, junk, bad level, and absent root' {
        $missingRoot = Join-Path $scratch 'no-such-root'
        $env:SZA_PORTFOLIO_ROOT = $missingRoot
        Check (@(Get-PqStopFiles).Count -eq 0) 'absent portfolio root should return empty array'

        $env:SZA_PORTFOLIO_ROOT = $portfolio
        $w = { param($name, $obj) [IO.File]::WriteAllText((Join-Path $portfolio $name), ($obj | ConvertTo-Json -Compress), [Text.Encoding]::UTF8) }
        & $w 'STOP' @{ level = 'kill'; by = 'owner'; at = '2026-12-28T00:00:00Z'; reason = 'all-stop' }
        & $w 'STOP-worker__2' @{ level = 'bogus'; by = 'cli'; at = '2026-12-28T00:00:01Z'; reason = 'slot' }
        & $w 'STOP-repo__demo' @{ level = 'halt' }
        & $w 'STOP-agent__gemini' @{ level = 'drain' }
        & $w 'STOP-ticket__demo__CANONR-0001' @{ level = 'pass' }
        & $w 'STOP-junk' @{}

        $stops = @(Get-PqStopFiles)
        Check ($stops.Count -eq 5) "expected 5 valid stops, got $($stops.Count)"
        $byKind = @{}
        foreach ($s in $stops) { $byKind[$s.kind] = $s }
        Check ($byKind['all'].level -ceq 'kill' -and $byKind['all'].reason -ceq 'all-stop') 'all stop fields mismatch'
        Check ($byKind['worker'].target -ceq '2' -and $byKind['worker'].level -ceq 'pass') 'invalid level must fall back to pass'
        Check ($byKind['repo'].target -ceq 'demo' -and $byKind['repo'].level -ceq 'halt') 'repo stop mismatch'
        Check ($byKind['agent'].target -ceq 'gemini' -and $byKind['agent'].level -ceq 'drain') 'agent stop mismatch'
        Check ($byKind['ticket'].target -ceq 'demo:CANONR-0001' -and $byKind['ticket'].level -ceq 'pass') 'ticket stop mismatch'
        foreach ($f in @([IO.Directory]::EnumerateFiles($portfolio, 'STOP*'))) { [IO.File]::Delete($f) }
    }

    Case '2. Absent stop files after Close-SzaFileDoMcpClient trigger zero FileDO calls and never reopen engine serve' {
        if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient }
        if ([IO.File]::Exists($statsLog)) { [IO.File]::Delete($statsLog) }
        for ($i = 0; $i -lt 15; $i++) {
            $got = @(Get-PqStopFiles)
            Check ($got.Count -eq 0) "iteration $i expected 0 stops"
        }
        $rows = @(Read-StatsRows $statsLog)
        $mcpAlive = $null -ne $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
        Check ($rows.Count -eq 0) "expected 0 FileDO stats rows, got $($rows.Count): $(($rows | ForEach-Object step) -join ',')"
        Check (-not $mcpAlive) 'filedo resident client must stay closed during absent STOP polling'
    }

    Case '3. loop.ps1 wait loops check stops once per tick, use 5 s slices, and preserve case 6d routing' {
        $loopText = [IO.File]::ReadAllText((Join-Path $pqLib 'loop.ps1'))
        $errs = $null
        $ast = [Management.Automation.Language.Parser]::ParseInput($loopText, [ref]$null, [ref]$errs)
        Check (@($errs).Count -eq 0) "loop.ps1 parse errors: $(@($errs) -join '; ')"
        Check ($script:PqIdleWaitSliceMs -eq 5000) "expected default PqIdleWaitSliceMs=5000, got $script:PqIdleWaitSliceMs"

        $startFn = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Start-PqLoop' }, $true))[0]
        $whileLoops = @($startFn.FindAll({ param($n) $n -is [Management.Automation.Language.WhileStatementAst] -and $n.Body.FindAll({ param($c) $c -is [Management.Automation.Language.WhileStatementAst] }, $true).Count -eq 0 }, $true))
        $checkedCount = 0
        foreach ($wl in $whileLoops) {
            if ($wl.Extent.Text -match 'Get-PqStopFiles' -and $wl.Extent.Text -match 'sliceWaitMs') {
                $checkedCount++
                $stopHits = ([regex]::Matches($wl.Extent.Text, 'Get-PqStopFiles')).Count
                Check ($stopHits -eq 1) "wait loop must call Get-PqStopFiles once per tick, found $stopHits"
                Check ($wl.Extent.Text -match 'PqIdleWaitSliceMs') 'wait loop must cap slice using PqIdleWaitSliceMs'
                Check ($wl.Extent.Text -match 'sliceWaitMs -ge 1000\) \{ Wait-SzaFileDoDuration') 'wait loop must keep case 6d routing'
            }
        }
        Check ($checkedCount -eq 4) "expected 4 slice wait loops (idle, slot-wait, noAgent, memory-floor), found $checkedCount"

        $pauseIf = @($startFn.FindAll({ param($n) $n -is [Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text.Trim() -ceq 'Test-PqPaused' }, $true))
        Check ($pauseIf.Count -eq 1) "expected 1 Test-PqPaused block, found $($pauseIf.Count)"
        $pauseBody = $pauseIf[0].Clauses[0].Item2.Extent.Text
        Check ($pauseBody -match 'Close-SzaFileDoMcpClient') 'pause wait must close resident FileDO client'
        Check ($pauseBody -match 'PqIdleWaitSliceMs') 'pause wait must use PqIdleWaitSliceMs'
        Check ($pauseBody -notmatch "Duration '1s'") 'pause wait must not hard-code 1s sleep'
    }

    Case '4. Idle wait inner loop runs one stop check per tick, keeps MCP closed, and wakes promptly on STOP' {
        $loopText = [IO.File]::ReadAllText((Join-Path $pqLib 'loop.ps1'))
        $ast = [Management.Automation.Language.Parser]::ParseInput($loopText, [ref]$null, [ref]$null)
        $startFn = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Start-PqLoop' }, $true))[0]
        $idleWhile = @($startFn.FindAll({ param($n) $n -is [Management.Automation.Language.WhileStatementAst] -and $n.Body.FindAll({ param($c) $c -is [Management.Automation.Language.WhileStatementAst] }, $true).Count -eq 0 -and $n.Extent.Text -match 'Invoke-PqLoopDirtyDrain' -and $n.Extent.Text -match 'sliceWaitMs' }, $true))
        Check ($idleWhile.Count -eq 1) "expected 1 main idle wait inner while, found $($idleWhile.Count)"

        if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient }
        if ([IO.File]::Exists($statsLog)) { [IO.File]::Delete($statsLog) }

        # Drive the extracted idle wait loop directly: 3 ticks of 60 ms with no STOP -> exactly 3 stop checks, 0 FileDO rows.
        $script:stopCheckCalls = 0
        $realGetStop = ${function:Get-PqStopFiles}
        function Get-PqStopFiles { $script:stopCheckCalls++; return (& $realGetStop) }
        function Invoke-PqLoopDirtyDrain { param($Registry, $HarnessRoot, $DebounceMs, $MaxWaitMs, [switch]$Log) return $null }
        try {
            $stopPath = Join-Path $portfolio 'STOP'
            $slot = 1
            $Until = $null
            $Registry = @{}
            $harness = $harness
            $savedSlice = $script:PqIdleWaitSliceMs
            $script:PqIdleWaitSliceMs = 60
            $trigger = 'none'
            $interrupted = $false
            $waitSw = [Diagnostics.Stopwatch]::StartNew()
            $sliceEnd = 160
            . ([scriptblock]::Create($idleWhile[0].Extent.Text))
            Check (-not $interrupted -and $trigger -ceq 'none') "expected uninterrupted completion, got interrupted=$interrupted trigger=$trigger"
            Check ($script:stopCheckCalls -ge 1 -and $script:stopCheckCalls -le 4) "expected 1 stop check per tick (<=4), got $($script:stopCheckCalls)"
            Check (@(Read-StatsRows $statsLog).Count -eq 0) 'expected 0 FileDO rows during sub-1s idle wait'
            Check ($null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')) 'MCP client must stay closed'

            # Write STOP before entering -> wakes immediately with trigger='owner' and 0 sleeps.
            [IO.File]::WriteAllText($stopPath, '{"level":"pass"}', [Text.Encoding]::UTF8)
            $script:stopCheckCalls = 0
            $trigger = 'none'; $interrupted = $false
            $waitSw = [Diagnostics.Stopwatch]::StartNew()
            $sliceEnd = 5000
            . ([scriptblock]::Create($idleWhile[0].Extent.Text))
            Check ($interrupted -and $trigger -ceq 'owner' -and $waitSw.ElapsedMilliseconds -lt 500) "STOP did not wake immediately: trigger=$trigger elapsed=$($waitSw.ElapsedMilliseconds)ms"
            [IO.File]::Delete($stopPath)
        }
        finally {
            $script:PqIdleWaitSliceMs = $savedSlice
            Set-Item -Path 'Function:\Get-PqStopFiles' -Value $realGetStop
        }
    }

    Case '5. Find-PqAgyTranscript caches brain listing by mtime and line-1 metadata across appends' {
        $fakeRepo = Join-Path $scratch 'repo-agy'
        $brain = Join-Path $scratch 'agy-brain'
        $c1Logs = Join-Path $brain 'conv-1\.system_generated\logs'
        [void][IO.Directory]::CreateDirectory($fakeRepo)
        [void][IO.Directory]::CreateDirectory($c1Logs)
        $nowUtc = [DateTime]::UtcNow
        $tx1 = Join-Path $c1Logs 'transcript_full.jsonl'
        $otherLine = (@{ type = 'USER_INPUT'; created_at = $nowUtc.ToString('o'); content = "Repo $fakeRepo ticket OTHER-0001" } | ConvertTo-Json -Compress)
        [IO.File]::WriteAllText($tx1, "$otherLine`n", [Text.Encoding]::UTF8)

        $script:PqAgyBrainCache.Clear()
        $script:dirCalls = 0
        $script:lineReads = 0
        $realDirs = ${function:Get-SzaFileDoChildDirectories}
        $realLines = ${function:Get-SzaFileDoTextLines}
        function Get-SzaFileDoChildDirectories { param([Parameter(Mandatory)][string]$Path, [string]$Filter = '', [switch]$IncludeHidden) $script:dirCalls++; return (& $realDirs @PSBoundParameters) }
        function Get-SzaFileDoTextLines { param([Parameter(Mandatory)][string]$Path, [int]$Head = 0, [int]$Tail = 0) $script:lineReads++; return (& $realLines @PSBoundParameters) }
        try {
            $r0 = Find-PqAgyTranscript -RepoPath $fakeRepo -TicketId 'CANONR-1382' -Since $nowUtc -BrainRoot $brain
            Check ($null -eq $r0 -and $script:dirCalls -eq 1 -and $script:lineReads -eq 1) "initial scan mismatch: r=$r0 dirs=$($script:dirCalls) lines=$($script:lineReads)"

            # Repeated scans + appending to non-matching transcript reuse both dir and line-1 cache.
            for ($i = 0; $i -lt 4; $i++) {
                $r = Find-PqAgyTranscript -RepoPath $fakeRepo -TicketId 'CANONR-1382' -Since $nowUtc -BrainRoot $brain
                Check ($null -eq $r) 'non-matching transcript must stay null'
            }
            [IO.File]::AppendAllText($tx1, '{"type":"PLANNER_RESPONSE","content":"more"}' + "`n", [Text.Encoding]::UTF8)
            $rApp = Find-PqAgyTranscript -RepoPath $fakeRepo -TicketId 'CANONR-1382' -Since $nowUtc -BrainRoot $brain
            Check ($null -eq $rApp -and $script:dirCalls -eq 1 -and $script:lineReads -eq 1) "cached scan re-read unnecessarily: dirs=$($script:dirCalls) lines=$($script:lineReads)"

            # Creating a new conversation directory updates brain mtime and invalidates dir cache only.
            Start-Sleep -Milliseconds 25
            $c2Logs = Join-Path $brain 'conv-2\.system_generated\logs'
            [void][IO.Directory]::CreateDirectory($c2Logs)
            $tx2 = Join-Path $c2Logs 'transcript_full.jsonl'
            $matchLine = (@{ type = 'USER_INPUT'; created_at = $nowUtc.ToString('o'); content = "Repo $fakeRepo ticket CANONR-1382" } | ConvertTo-Json -Compress)
            [IO.File]::WriteAllText($tx2, "$matchLine`n", [Text.Encoding]::UTF8)
            $rHit = Find-PqAgyTranscript -RepoPath $fakeRepo -TicketId 'CANONR-1382' -Since $nowUtc -BrainRoot $brain
            Check ($rHit -ceq $tx2 -and $script:dirCalls -eq 2 -and $script:lineReads -eq 2) "expected invalidated hit on conv-2: hit='$rHit' dirs=$($script:dirCalls) lines=$($script:lineReads)"
        }
        finally {
            Set-Item -Path 'Function:\Get-SzaFileDoChildDirectories' -Value $realDirs
            Set-Item -Path 'Function:\Get-SzaFileDoTextLines' -Value $realLines
        }
    }

    Case '6. Step-PqPassFollower -Kind agy backs off on misses, wakes on mtime change, and stops rescanning once matched' {
        $fakeRepo = Join-Path $scratch 'repo-follow'
        $brain = Join-Path $scratch 'agy-follow-brain'
        [void][IO.Directory]::CreateDirectory($fakeRepo)
        [void][IO.Directory]::CreateDirectory($brain)
        $nowUtc = [DateTime]::UtcNow

        $script:findCalls = 0
        $realFind = ${function:Find-PqAgyTranscript}
        function Find-PqAgyTranscript {
            param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId, [Parameter(Mandatory)][datetime]$Since, [string]$BrainRoot = '')
            $script:findCalls++
            return (& $realFind @PSBoundParameters)
        }
        try {
            $follower = New-PqPassFollower -RepoPath $fakeRepo -TicketId 'CANONR-1382' -Since $nowUtc -Kind 'agy' -BrainRoot $brain
            for ($i = 0; $i -lt 5; $i++) {
                $null = Step-PqPassFollower -State $follower
            }
            Check ($script:findCalls -eq 1) "expected 1 scan across 5 immediate misses (backoff), got $($script:findCalls)"

            Start-Sleep -Milliseconds 25
            $cLogs = Join-Path $brain 'conv-hit\.system_generated\logs'
            [void][IO.Directory]::CreateDirectory($cLogs)
            $tx = Join-Path $cLogs 'transcript_full.jsonl'
            $uLine = (@{ type = 'USER_INPUT'; created_at = $nowUtc.ToString('o'); content = "Repo $fakeRepo ticket CANONR-1382" } | ConvertTo-Json -Compress)
            $pLine = (@{ type = 'PLANNER_RESPONSE'; content = 'hello agy' } | ConvertTo-Json -Compress)
            [IO.File]::WriteAllText($tx, "$uLine`n$pLine`n", [Text.Encoding]::UTF8)

            $lines = @(Step-PqPassFollower -State $follower)
            Check ($script:findCalls -eq 2 -and $lines.Count -eq 1 -and $lines[0] -ceq '> hello agy') "mtime change should wake scan: calls=$($script:findCalls) lines=$($lines -join '|')"

            for ($i = 0; $i -lt 12; $i++) {
                $null = Step-PqPassFollower -State $follower
            }
            Check ($script:findCalls -eq 2) "expected 0 steady-state rescans after match, got $($script:findCalls)"
        }
        finally {
            Set-Item -Path 'Function:\Find-PqAgyTranscript' -Value $realFind
        }
    }

    Case '7. Step-PqPassMilestoneMonitor polls planDir with zero FileDO list-files calls and still detects edits' {
        $demoRepo = Join-Path $scratch 'repo-mon'
        $planRoot = Join-Path $demoRepo 'PLAN'
        $specPath = Join-Path $planRoot 'CANONR-1382_sample.md'
        $planDir = Join-Path $planRoot 'CANONR-1382_sample'
        $ledger = Join-Path $planRoot 'spec-catalog.jsonl'
        $phase1 = Join-Path $planDir 'PHASE_01__a.md'
        [void][IO.Directory]::CreateDirectory($planDir)
        [IO.File]::WriteAllText($ledger, '{"id":"CANONR-1382","status":"In Progress","file":"PLAN/CANONR-1382_sample.md"}' + "`n", [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText($specPath, "# CANONR-1382`n**Complexity:** 35 - test`n", [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText($phase1, "- [ ] step 1`n- [ ] step 2`n", [Text.Encoding]::UTF8)

        if ([IO.File]::Exists($statsLog)) { [IO.File]::Delete($statsLog) }
        $mon = New-PqPassMilestoneMonitor -RepoPath $demoRepo -TicketId 'CANONR-1382' -StatusBefore 'In Progress' -GradeBefore '35'
        $mon.specPath = $specPath
        for ($i = 0; $i -lt 4; $i++) {
            $r = Step-PqPassMilestoneMonitor -State $mon
            Check (@($r.lines).Count -eq 0) "unexpected milestone on unchanged poll $i"
        }
        Start-Sleep -Milliseconds 25
        [IO.File]::WriteAllText($phase1, "- [x] step 1`n- [ ] step 2`n", [Text.Encoding]::UTF8)
        $rChanged = Step-PqPassMilestoneMonitor -State $mon
        Check ($rChanged.changed -and ($rChanged.lines -contains '* PLAN       Phase 01: 1/2 done')) "expected PLAN update, got: $($rChanged.lines -join '|')"

        $listRows = @(Read-StatsRows $statsLog | Where-Object { $_.step -like 'list-*' })
        Check ($listRows.Count -eq 0) "expected 0 FileDO list-* rows from milestone monitor, got $($listRows.Count)"
    }
}
finally {
    if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient }
    if ($null -ne $savedRoot) { $env:SZA_PORTFOLIO_ROOT = $savedRoot } else { Remove-Item Env:SZA_PORTFOLIO_ROOT -ErrorAction SilentlyContinue }
    if ($null -ne $savedStateDir) { $env:FILEDO_STATE_DIR = $savedStateDir } else { Remove-Item Env:FILEDO_STATE_DIR -ErrorAction SilentlyContinue }
    if ($null -ne $savedStatsLog) { $env:FILEDO_CLI_STATS_LOG = $savedStatsLog } else { Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction SilentlyContinue }
    if ($null -ne $savedMcpAfter) { $env:FILEDO_CLI_MCP_AFTER = $savedMcpAfter } else { Remove-Item Env:FILEDO_CLI_MCP_AFTER -ErrorAction SilentlyContinue }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        try { [IO.Directory]::Delete($scratch, $true) } catch { }
    }
}

Write-Host ''
Write-Host ("pq-idle-cpu: {0} case(s), {1} passed, {2} failed" -f ($script:passed + $script:failed), $script:passed, $script:failed)
if ($script:failed -gt 0) { exit 1 }
exit 0
