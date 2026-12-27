#requires -Version 7.0
<#
    CANONR-0877: Wave 3 FileDO adoption for host-side process stops, process queries, and >= 1 s sleeps.
    Cases:
      1. Get-SzaFileDoProcesses -ProcessId $PID -Details returns WorkingSetBytes > 0 via FileDO and fallback.
      2. Stop-SzaFileDoProcess treats exit 12 and exit 1 identity-mismatch/refusal as Refused=$true and falls
         through to native fallback when Available=$false.
      3. Stop-PqRepoChildTree / Complete-PqRepoChild -Kill stops a child via FileDO and via FILEDO_CLI_DISABLE=1
         fallback, and never bypasses a Stop-SzaFileDoProcess refusal with taskkill.
      4. Get-SzaPassProcessFigure reads WorkingSetBytes and CPU through FileDO; Stop-SzaPassMember honours
         Refused=$true without killing the process.
      5. Get-SzaAgentProcesses gates on query processes before Get-CimInstance and returns an array cleanly.
      6. Static checks confirm all 6 host-side taskkill scripts call Stop-SzaFileDoProcess, _pass-processes.ps1
         and run-spec-queue.ps1 carry no native Get-Process, pq.ps1 carries no Start-Sleep, and >= 1 s sleep
         sites route through Wait-SzaFileDoDuration.
    Exit codes: 0 all cases passed; 1 any assertion failed.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$harness = Join-Path $repo 'tools/harness'
$scratch = Join-Path ([IO.Path]::GetFullPath((Join-Path $repo 'temp/CANONR-0877'))) ('t-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($scratch)

$savedDisable = $env:FILEDO_CLI_DISABLE
$savedStats = $env:FILEDO_CLI_STATS_LOG
$savedMcp = $env:FILEDO_CLI_MCP
$savedMcpAfter = $env:FILEDO_CLI_MCP_AFTER
$savedEngineServe = $env:FILEDO_CLI_ENGINE_SERVE
$savedStateDir = $env:FILEDO_STATE_DIR
$stateDir = Join-Path $scratch 'fd-state'
[void][IO.Directory]::CreateDirectory($stateDir)
$env:FILEDO_STATE_DIR = $stateDir
$env:FILEDO_CLI_STATS_LOG = Join-Path $scratch 'stats.jsonl'
Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue

$script:pass = 0
$script:fail = 0
$started = [Collections.Generic.List[Diagnostics.Process]]::new()

function Check([string]$Name, [bool]$Condition, [string]$Detail = '') {
    if ($Condition) {
        $script:pass++
        Write-Host "PASS $Name"
    } else {
        $script:fail++
        $msg = if ($Detail) { "FAIL $Name ($Detail)" } else { "FAIL $Name" }
        Write-Host $msg -ForegroundColor Red
    }
}

function Start-Sleeper {
    $pwsh = (Get-Process -Id $PID).Path
    $psi = [Diagnostics.ProcessStartInfo]::new($pwsh)
    foreach ($a in @('-NoProfile', '-NonInteractive', '-Command', 'Start-Sleep -Seconds 30')) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    $started.Add($p)
    return $p
}

try {
    . (Join-Path $harness 'lib/filedo-cli.ps1')
    . (Join-Path $harness 'portfolio/lib/picker.ps1')
    . (Join-Path $harness 'batch/_pass-processes.ps1')
    . (Join-Path $harness '_profile.ps1')
    Reset-SzaFileDoCliCache

    # 1. WorkingSetBytes via FileDO and fallback
    $fdSelf = @(Get-SzaFileDoProcesses -ProcessId $PID -Details)
    Check '1a. FileDO Get-SzaFileDoProcesses exposes WorkingSetBytes' ($fdSelf.Count -eq 1 -and [long]$fdSelf[0].WorkingSetBytes -gt 0 -and $null -ne $fdSelf[0].CPU) "count=$($fdSelf.Count)"

    $env:FILEDO_CLI_DISABLE = '1'
    Reset-SzaFileDoCliCache
    $fbSelf = @(Get-SzaFileDoProcesses -ProcessId $PID -Details)
    Check '1b. Fallback Get-SzaFileDoProcesses exposes WorkingSetBytes' ($fbSelf.Count -eq 1 -and [long]$fbSelf[0].WorkingSetBytes -gt 0) "count=$($fbSelf.Count)"
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
    Reset-SzaFileDoCliCache

    # 2. Stop-SzaFileDoProcess refusal on exit 12 and exit 1 mismatch + Available=$false fallthrough
    & {
        $script:stubCase = 'exit12'
        function Test-SzaFileDoCliOperation { param([string]$Name) return $true }
        function Test-SzaFileDoCliOption { param([string]$Operation, [string]$Option) return $true }
        function Invoke-SzaFileDoJson {
            param($Operation, $Arguments, $AllowExitCodes, $Step, [switch]$NoStat)
            if ($script:stubCase -eq 'exit12') {
                return [pscustomobject]@{ Available = $true; Ok = $false; ExitCode = 12; Json = ('{"exitCode":12,"reason":"refused","data":{"refused":[{"pid":42}]}}' | ConvertFrom-Json) }
            }
            if ($script:stubCase -eq 'exit1') {
                return [pscustomobject]@{ Available = $true; Ok = $false; ExitCode = 1; Json = ('{"exitCode":1,"message":"defect found: procstop: process identity mismatch","data":{"refused":[]}}' | ConvertFrom-Json) }
            }
            return [pscustomobject]@{ Available = $false; Ok = $false; ExitCode = -1; Json = $null }
        }
        $r12 = Stop-SzaFileDoProcess -ProcessId 42 -Name 'pwsh.exe' -Tree -Force
        Check '2a. Stop-SzaFileDoProcess exit 12 sets Refused=$true' (-not $r12.Ok -and $r12.Refused -and $r12.ExitCode -eq 12) "exit=$($r12.ExitCode) refused=$($r12.Refused)"
        $script:stubCase = 'exit1'
        $r1 = Stop-SzaFileDoProcess -ProcessId 42 -Name 'wrong.exe' -Tree -Force
        Check '2b. Stop-SzaFileDoProcess exit 1 identity mismatch sets Refused=$true' (-not $r1.Ok -and $r1.Refused -and $r1.ExitCode -eq 1) "exit=$($r1.ExitCode) refused=$($r1.Refused)"
        $script:stubCase = 'unavail'
        $rUnavail = Stop-SzaFileDoProcess -ProcessId 999999 -Name 'pwsh.exe' -Tree -Force
        Check '2c. Stop-SzaFileDoProcess Available=$false falls through to native fallback' ($rUnavail.Ok -and $rUnavail.AlreadyGone -and $rUnavail.ExitCode -eq 11) "ok=$($rUnavail.Ok) exit=$($rUnavail.ExitCode)"
        $script:stubCase = 'exit1_reason'
        function Invoke-SzaFileDoJson {
            param($Operation, $Arguments, $AllowExitCodes, $Step, [switch]$NoStat)
            if ($script:stubCase -eq 'exit1_reason') {
                return [pscustomobject]@{ Available = $true; Ok = $false; ExitCode = 1; Json = ('{"exitCode":1,"status":"refused","reason":"name-mismatch","data":{"refused":[]}}' | ConvertFrom-Json) }
            }
            return [pscustomobject]@{ Available = $true; Ok = $false; ExitCode = 12; Json = ('{"exitCode":12,"status":"refused","reason":"start-time-mismatch","data":{"refused":[]}}' | ConvertFrom-Json) }
        }
        $r1Reason = Stop-SzaFileDoProcess -ProcessId 42 -Name 'wrong.exe' -Force
        Check '2d. Stop-SzaFileDoProcess exit 1 status=refused/reason=name-mismatch sets Refused=$true' (-not $r1Reason.Ok -and $r1Reason.Refused -and $r1Reason.ExitCode -eq 1) "exit=$($r1Reason.ExitCode) refused=$($r1Reason.Refused)"
        $pGuard = Start-Sleeper
        $script:stubCase = 'exit12_live'
        $r12Live = Stop-SzaFileDoProcess -ProcessId $pGuard.Id -Name 'pwsh.exe' -Force
        Check '2e. Stop-SzaFileDoProcess exit 12 start-time-mismatch never falls back to Stop-Process' (-not $r12Live.Ok -and $r12Live.Refused -and $r12Live.ExitCode -eq 12 -and -not $pGuard.HasExited) "exit=$($r12Live.ExitCode) exited=$($pGuard.HasExited)"
        try { $pGuard.Kill($true); $null = $pGuard.WaitForExit(5000) } catch { }
    }

    # 2f-2h. Native fallback (FILEDO_CLI_DISABLE=1) checks -Name and -Started before stopping
    $env:FILEDO_CLI_DISABLE = '1'
    Reset-SzaFileDoCliCache
    $pFbGuard = Start-Sleeper
    try {
        $fbWrongName = Stop-SzaFileDoProcess -ProcessId $pFbGuard.Id -Name 'wrong.exe' -Force
        Check '2f. Fallback Stop-SzaFileDoProcess wrong -Name refuses without killing' (-not $fbWrongName.Ok -and $fbWrongName.Refused -and $fbWrongName.ExitCode -eq 12 -and -not $pFbGuard.HasExited) "exit=$($fbWrongName.ExitCode) exited=$($pFbGuard.HasExited)"
        $fbWrongStart = Stop-SzaFileDoProcess -ProcessId $pFbGuard.Id -Started '2000-01-01T00:00:00Z' -Force
        Check '2g. Fallback Stop-SzaFileDoProcess wrong -Started (no -Name) refuses without killing' (-not $fbWrongStart.Ok -and $fbWrongStart.Refused -and $fbWrongStart.ExitCode -eq 12 -and -not $pFbGuard.HasExited) "exit=$($fbWrongStart.ExitCode) exited=$($pFbGuard.HasExited)"
        $matchStarted = $pFbGuard.StartTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        $fbMatchDry = Stop-SzaFileDoProcess -ProcessId $pFbGuard.Id -Name 'pwsh.exe' -Started $matchStarted -DryRun
        Check '2h. Fallback Stop-SzaFileDoProcess matching -Name and -Started passes dry-run' ($fbMatchDry.Ok -and -not $fbMatchDry.Refused -and $fbMatchDry.ExitCode -eq 0 -and -not $pFbGuard.HasExited) "exit=$($fbMatchDry.ExitCode) ok=$($fbMatchDry.Ok)"
    } finally {
        try { if (-not $pFbGuard.HasExited) { $pFbGuard.Kill($true); $null = $pFbGuard.WaitForExit(5000) } } catch { }
        Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
        Reset-SzaFileDoCliCache
    }

    # 3. Complete-PqRepoChild / Stop-PqRepoChildTree live stop, fallback stop, and refusal non-bypass
    $pLive = Start-Sleeper
    $livePid = $pLive.Id
    $hLive = [pscustomobject]@{ proc = $pLive; outTask = $null; errTask = $null; sw = [Diagnostics.Stopwatch]::StartNew(); timeoutMs = 60000 }
    $null = Complete-PqRepoChild -Handle $hLive -Kill
    Check '3a. Complete-PqRepoChild -Kill stops child via FileDO' ($null -eq (Get-Process -Id $livePid -ErrorAction SilentlyContinue))

    $env:FILEDO_CLI_DISABLE = '1'
    Reset-SzaFileDoCliCache
    $pFb = Start-Sleeper
    $fbPid = $pFb.Id
    $hFb = [pscustomobject]@{ proc = $pFb; outTask = $null; errTask = $null; sw = [Diagnostics.Stopwatch]::StartNew(); timeoutMs = 60000 }
    $null = Complete-PqRepoChild -Handle $hFb -Kill
    Check '3b. Complete-PqRepoChild -Kill stops child via no-FileDO fallback' ($null -eq (Get-Process -Id $fbPid -ErrorAction SilentlyContinue))
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
    Reset-SzaFileDoCliCache

    $pRefuse = Start-Sleeper
    & {
        function Stop-SzaFileDoProcess {
            param([int]$ProcessId, [string]$Name, [string]$Started, [switch]$Tree, [switch]$Force, [string]$Wait, [switch]$DryRun)
            return [pscustomobject]@{ Ok = $false; AlreadyGone = $false; Refused = $true; ExitCode = 12; Data = $null }
        }
        Stop-PqRepoChildTree -Proc $pRefuse
    }
    Check '3c. Stop-PqRepoChildTree never bypasses a FileDO refusal with taskkill' (-not $pRefuse.HasExited)
    try { $pRefuse.Kill($true); $null = $pRefuse.WaitForExit(5000) } catch { }

    # 4. _pass-processes.ps1 Get-SzaPassProcessFigure and Stop-SzaPassMember refusal handling
    $fig = Get-SzaPassProcessFigure -ProcessId $PID
    Check '4a. Get-SzaPassProcessFigure returns WorkingSetBytes and CPU via FileDO' ($fig.Bytes -gt 0 -and $fig.Seconds -ge 0.0) "bytes=$($fig.Bytes) sec=$($fig.Seconds)"

    $pMem = Start-Sleeper
    $memResult = & {
        function Stop-SzaFileDoProcess {
            param([int]$ProcessId, [string]$Name, [string]$Started, [switch]$Tree, [switch]$Force, [string]$Wait, [switch]$DryRun)
            return [pscustomobject]@{ Ok = $false; AlreadyGone = $false; Refused = $true; ExitCode = 12; Data = $null }
        }
        Stop-SzaPassMember -Member ([pscustomobject]@{ ProcessId = $pMem.Id; Name = 'pwsh.exe' })
    }
    Check '4b. Stop-SzaPassMember returns failed on refusal without killing' ($memResult -eq 'failed' -and -not $pMem.HasExited) "result=$memResult"
    try { $pMem.Kill($true); $null = $pMem.WaitForExit(5000) } catch { }

    # 5. Get-SzaAgentProcesses in _profile.ps1
    $profSrc = Get-Content -LiteralPath (Join-Path $harness '_profile.ps1') -Raw
    Check '5a. _profile.ps1 gates Get-SzaAgentProcesses on query processes before Get-CimInstance' ($profSrc -match "Test-SzaFileDoCliOperation 'query processes'")
    $agentProcs = @(Get-SzaAgentProcesses)
    Check '5b. Get-SzaAgentProcesses executes cleanly' ($null -ne $agentProcs)

    # 6. Static checks across migrated scripts
    $sixTaskkillFiles = @(
        'batch/_lean-plugins.ps1',
        'batch/_pass-bookkeeping.ps1',
        'batch/run-spec-queue.ps1',
        'portfolio/lib/picker.ps1',
        'portfolio/lib/rater.ps1',
        'portfolio/spec-draft.ps1'
    )
    $allCallStop = $true
    foreach ($rel in $sixTaskkillFiles) {
        $text = Get-Content -LiteralPath (Join-Path $harness $rel) -Raw
        if ($text -notmatch 'Stop-SzaFileDoProcess') { $allCallStop = $false }
    }
    Check '6a. All six named host-side taskkill files call Stop-SzaFileDoProcess' $allCallStop

    $passProcSrc = Get-Content -LiteralPath (Join-Path $harness 'batch/_pass-processes.ps1') -Raw
    $rsqSrc = Get-Content -LiteralPath (Join-Path $harness 'batch/run-spec-queue.ps1') -Raw
    $pqSrc = Get-Content -LiteralPath (Join-Path $harness 'portfolio/pq.ps1') -Raw
    $loopSrc = Get-Content -LiteralPath (Join-Path $harness 'portfolio/lib/loop.ps1') -Raw
    $slotSrc = Get-Content -LiteralPath (Join-Path $harness 'portfolio/lib/slot-wait.ps1') -Raw
    $outreachSrc = Get-Content -LiteralPath (Join-Path $harness 'outreach/_storage.ps1') -Raw

    Check '6b. _pass-processes.ps1 and run-spec-queue.ps1 have no native Get-Process' (($passProcSrc -notmatch '\bGet-Process\b') -and ($rsqSrc -notmatch '\bGet-Process\b'))
    Check '6c. pq.ps1 has no native Start-Sleep and uses Wait-SzaFileDoDuration' (($pqSrc -notmatch '\bStart-Sleep\b') -and ($pqSrc -match 'Wait-SzaFileDoDuration'))
    Check '6d. >= 1 s sleep sites in _pass-processes, loop, slot-wait, outreach route to Wait-SzaFileDoDuration' (
        ($passProcSrc -match 'Wait-SzaFileDoDuration') -and
        ($loopSrc -match 'sliceWaitMs -ge 1000\) \{ Wait-SzaFileDoDuration') -and
        ($slotSrc -match 'slotSleepMs -ge 1000\) \{ Wait-SzaFileDoDuration') -and
        ($outreachSrc -match 'DelayMs -ge 1000\) \{ Wait-SzaFileDoDuration')
    )

    # 7. CANONR-1111 / CANONR-1210: query processes routes through resident `engine serve` (or `filedo mcp`) when declared
    if ((Test-SzaFileDoCliOperation 'engine serve') -or (Test-SzaFileDoCliOperation 'mcp')) {
        Remove-Item Env:FILEDO_CLI_ENGINE_SERVE -ErrorAction SilentlyContinue
        $wantRes = if (Test-SzaFileDoCliOperation 'engine serve') { 'engine' } else { 'mcp' }
        $env:FILEDO_CLI_MCP = '0'
        Reset-SzaFileDoCliCache
        $cliSelf = @(Get-SzaFileDoProcesses -ProcessId $PID -Details)
        $cliAbsent = @(Get-SzaFileDoProcesses -ProcessId 999999)
        $cliPwshRun = Test-SzaFileDoProcessRunning -Name 'pwsh'
        $cliNoRun = Test-SzaFileDoProcessRunning -Name 'no_such_proc_xyz_1111'

        Remove-Item Env:FILEDO_CLI_MCP -ErrorAction SilentlyContinue
        $procLog = Join-Path $scratch 'proc-mcp-stats.jsonl'
        $env:FILEDO_CLI_STATS_LOG = $procLog
        $env:FILEDO_CLI_MCP_AFTER = '1'
        Reset-SzaFileDoCliCache
        $mcpSelf = @(Get-SzaFileDoProcesses -ProcessId $PID -Details)
        $mcpAbsent = @(Get-SzaFileDoProcesses -ProcessId 999999)
        $mcpPwshRun = Test-SzaFileDoProcessRunning -Name 'pwsh'
        $mcpNoRun = Test-SzaFileDoProcessRunning -Name 'no_such_proc_xyz_1111'
        $mcpWild = @(Get-SzaFileDoProcesses -Name 'pwsh*')
        $procClient = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
        $procListed = $null -ne $procClient -and (Test-SzaFileDoMcpToolListed -Client $procClient -Name 'processes')

        Check '7a. Resident Get-SzaFileDoProcesses self matches CLI baseline' (
            $mcpSelf.Count -eq 1 -and $cliSelf.Count -eq 1 -and
            $mcpSelf[0].ProcessId -eq $cliSelf[0].ProcessId -and
            $mcpSelf[0].Name -ceq $cliSelf[0].Name -and
            $mcpSelf[0].Path -ceq $cliSelf[0].Path -and
            $mcpSelf[0].ExactStartTime -eq $cliSelf[0].ExactStartTime -and
            $mcpSelf[0].StartTicks -eq $cliSelf[0].StartTicks -and
            [long]$mcpSelf[0].WorkingSetBytes -gt 0
        ) "cli=$($cliSelf.Count) res=$($mcpSelf.Count)"
        Check '7b. Resident absent PID, running/absent flags, and wildcard pwsh* match CLI' (
            $cliAbsent.Count -eq 0 -and $mcpAbsent.Count -eq 0 -and
            $cliPwshRun -eq $true -and $mcpPwshRun -eq $true -and
            $cliNoRun -eq $false -and $mcpNoRun -eq $false -and
            $mcpWild.Count -ge 1 -and (@($mcpWild | Where-Object { $_.Name -notlike 'pwsh*' }).Count -eq 0)
        ) "cliAbs=$($cliAbsent.Count) resAbs=$($mcpAbsent.Count) wild=$($mcpWild.Count)"

        $procRows = if ([IO.File]::Exists($procLog)) {
            @([IO.File]::ReadAllLines($procLog) | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.operation -eq 'query processes' })
        } else { @() }
        if ($procListed) {
            $procResRows = @($procRows | Where-Object { $_.way -eq 'filedo' -and $_.reason -eq $wantRes })
            Check "7c. All 5 query processes calls logged with way=filedo reason=$wantRes and client stays alive" (
                $procRows.Count -eq 5 -and $procResRows.Count -eq 5 -and
                $null -ne $procClient -and -not $procClient.Process.HasExited
            ) "total=$($procRows.Count) res=$($procResRows.Count) want=$wantRes"
        } else {
            Check '7c. No resident rows when server omits processes' ((@($procRows | Where-Object { $_.reason -in @('engine', 'mcp') }).Count) -eq 0)
        }

        $procOffLog = Join-Path $scratch 'proc-off-stats.jsonl'
        $env:FILEDO_CLI_STATS_LOG = $procOffLog
        $env:FILEDO_CLI_MCP = '0'
        $offSelf = @(Get-SzaFileDoProcesses -ProcessId $PID -Details)
        $offRows = if ([IO.File]::Exists($procOffLog)) {
            @([IO.File]::ReadAllLines($procOffLog) | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.operation -eq 'query processes' })
        } else { @() }
        Check '7d. FILEDO_CLI_MCP=0 closes client and logs empty reason for query processes' (
            $null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient') -and
            $offSelf.Count -eq 1 -and $offSelf[0].ProcessId -eq $PID -and
            $offRows.Count -eq 1 -and $offRows[0].way -eq 'filedo' -and $offRows[0].reason -eq ''
        ) "rows=$($offRows.Count)"
        Remove-Item Env:FILEDO_CLI_MCP -ErrorAction SilentlyContinue
        Remove-Item Env:FILEDO_CLI_MCP_AFTER -ErrorAction SilentlyContinue
        Write-Host "filedo-wave3-process: resident route=$wantRes processes listed=$procListed"
    }
} finally {
    foreach ($p in $started) {
        try { if (-not $p.HasExited) { $p.Kill($true); $null = $p.WaitForExit(3000) } } catch { }
        try { $p.Dispose() } catch { }
    }
    if ($null -ne $savedDisable) { $env:FILEDO_CLI_DISABLE = $savedDisable } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
    if ($null -ne $savedStats) { $env:FILEDO_CLI_STATS_LOG = $savedStats } else { Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction SilentlyContinue }
    if ($null -ne $savedMcp) { $env:FILEDO_CLI_MCP = $savedMcp } else { Remove-Item Env:FILEDO_CLI_MCP -ErrorAction SilentlyContinue }
    if ($null -ne $savedMcpAfter) { $env:FILEDO_CLI_MCP_AFTER = $savedMcpAfter } else { Remove-Item Env:FILEDO_CLI_MCP_AFTER -ErrorAction SilentlyContinue }
    if ($null -ne $savedEngineServe) { $env:FILEDO_CLI_ENGINE_SERVE = $savedEngineServe } else { Remove-Item Env:FILEDO_CLI_ENGINE_SERVE -ErrorAction SilentlyContinue }
    if ($null -ne $savedStateDir) { $env:FILEDO_STATE_DIR = $savedStateDir } else { Remove-Item Env:FILEDO_STATE_DIR -ErrorAction SilentlyContinue }
    Reset-SzaFileDoCliCache
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($script:fail -gt 0) {
    Write-Host "filedo-wave3-process.tests: FAILED ($($script:fail) failed, $($script:pass) passed)" -ForegroundColor Red
    exit 1
}
Write-Host "filedo-wave3-process.tests: OK ($($script:pass) cases)" -ForegroundColor Green
exit 0
