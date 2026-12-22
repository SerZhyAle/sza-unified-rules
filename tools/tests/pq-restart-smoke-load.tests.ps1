#requires -Version 7.0
# Tests for CANONR-0696: pq worker restart smoke-load gate and tools/harness/lib coverage.
# Cases:
#   1. Get-PqCodeFiles and Get-PqCodeMaxWriteTime include pq.ps1, portfolio/lib/*.ps1, and tools/harness/lib/*.ps1.
#   2. Test-PqCodeReloadReady refuses a syntax error in tools/harness/lib before spawning a child.
#   3. Test-PqCodeReloadReady refuses a clean-parsing runtime load failure (missing function, CANONR-0674 shape)
#      and recovers once the missing dot-source is added.
#   4. Test-PqCodeSmokeLoad passes on the real tools/harness/portfolio/pq.ps1.
#   5. Start-PqLoop keeps running on loaded code when smoke-load fails, logs smokeLoadFailed, and exits 75 once
#      the code is fixed and retried.
# Touches only a throwaway temp folder; pass -KeepScratch to leave it for inspection.
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$harnessRoot = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$lib = Join-Path $harnessRoot 'portfolio/lib'
. (Join-Path $lib 'paths.ps1')
. (Join-Path $lib 'events.ps1')
. (Join-Path $lib 'registry.ps1')
. (Join-Path $lib 'queue-file.ps1')
. (Join-Path $lib 'ledger-watch.ps1')
. (Join-Path $lib 'picker.ps1')
. (Join-Path $lib 'rank.ps1')
. (Join-Path $lib 'xrepo.ps1')
. (Join-Path $lib 'loop.ps1')
. (Join-Path $lib 'agents.ps1')
. (Join-Path $lib 'stop.ps1')
. (Join-Path $lib 'occupancy.ps1')
. (Join-Path $lib 'resources.ps1')
. (Join-Path $lib 'waiting.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-smoke-load-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)
$origEnv = $env:SZA_PORTFOLIO_ROOT

try {
    $utf8 = [Text.UTF8Encoding]::new($false)

    # ---- Case 1: Get-PqCodeFiles & Get-PqCodeMaxWriteTime cover tools/harness/lib ----
    Write-Host 'Case 1: Get-PqCodeFiles and Get-PqCodeMaxWriteTime cover tools/harness/lib...' -NoNewline
    $realFiles = @(Get-PqCodeFiles)
    if (@($realFiles | Where-Object { $_ -like '*\tools\harness\lib\function-check.ps1' -or $_ -like '*/tools/harness/lib/function-check.ps1' }).Count -ne 1) {
        throw "Get-PqCodeFiles did not include tools/harness/lib/function-check.ps1 (got $($realFiles.Count) files)"
    }
    $fakeHarness = Join-Path $scratch 'fake-harness'
    $fakePortfolio = Join-Path $fakeHarness 'portfolio'
    $fakePortfolioLib = Join-Path $fakePortfolio 'lib'
    $fakeHarnessLib = Join-Path $fakeHarness 'lib'
    $null = [IO.Directory]::CreateDirectory($fakePortfolioLib)
    $null = [IO.Directory]::CreateDirectory($fakeHarnessLib)

    $fakePq = Join-Path $fakePortfolio 'pq.ps1'
    $fakeReg = Join-Path $fakePortfolioLib 'registry.ps1'
    $fakeFnCheck = Join-Path $fakeHarnessLib 'function-check.ps1'
    [IO.File]::WriteAllText($fakePq, "param([switch]`$Help)`nSet-StrictMode -Version Latest`n`$ErrorActionPreference = 'Stop'`n. (Join-Path `$PSScriptRoot 'lib\registry.ps1')`nif (`$Help) { exit 0 }`n", $utf8)
    [IO.File]::WriteAllText($fakeReg, "function Get-FakeReg { return 1 }`n", $utf8)
    [IO.File]::WriteAllText($fakeFnCheck, "function Test-FakeSzaFunction([string]`$Name) { return `$false }`n", $utf8)

    $tBase = [DateTime]::UtcNow.AddMinutes(-10)
    [IO.File]::SetLastWriteTimeUtc($fakePq, $tBase)
    [IO.File]::SetLastWriteTimeUtc($fakeReg, $tBase)
    [IO.File]::SetLastWriteTimeUtc($fakeFnCheck, $tBase)
    $tBefore = Get-PqCodeMaxWriteTime -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib
    $tNewer = $tBase.AddMinutes(5)
    [IO.File]::SetLastWriteTimeUtc($fakeFnCheck, $tNewer)
    $tAfter = Get-PqCodeMaxWriteTime -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib
    if ($tAfter -le $tBefore) {
        throw "Get-PqCodeMaxWriteTime did not advance when harness/lib file changed: before=$tBefore after=$tAfter"
    }
    Write-Host ' PASS' -ForegroundColor Green

    # ---- Case 2: Parse error in tools/harness/lib stops at stage=parse ----
    Write-Host 'Case 2: Test-PqCodeReloadReady catches parse error in tools/harness/lib...' -NoNewline
    [IO.File]::WriteAllText($fakeFnCheck, "function Test-FakeSzaFunction { if (`$true { }`n", $utf8)
    $resParse = Test-PqCodeReloadReady -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib
    if ($resParse.ok -or $resParse.stage -cne 'parse' -or @($resParse.parseErrors).Count -lt 1) {
        throw "Expected parse failure in harness/lib, got: $($resParse | ConvertTo-Json -Compress)"
    }
    Write-Host ' PASS' -ForegroundColor Green

    # ---- Case 3: Clean-parsing runtime load failure caught by smoke-load, then recovers ----
    Write-Host 'Case 3: Test-PqCodeReloadReady catches missing-function load failure and recovers...' -NoNewline
    [IO.File]::WriteAllText($fakeFnCheck, "function Test-FakeSzaFunction([string]`$Name) { return `$false }`n", $utf8)
    # Reproduce the CANONR-0674 failure: registry.ps1 calls Test-FakeSzaFunction before dot-sourcing function-check.ps1.
    [IO.File]::WriteAllText($fakeReg, "if (-not (Test-FakeSzaFunction 'Get-FakeReg')) { function Get-FakeReg { return 1 } }`n", $utf8)
    $resBroken = Test-PqCodeReloadReady -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib
    if ($resBroken.ok -or $resBroken.stage -cne 'smokeLoad' -or $resBroken.exitCode -eq 0) {
        throw "Expected smokeLoad failure, got: $($resBroken | ConvertTo-Json -Compress)"
    }
    if ($resBroken.error -notmatch 'Test-FakeSzaFunction') {
        throw "Expected smokeLoad error to name missing function Test-FakeSzaFunction, got: $($resBroken.error)"
    }
    # Fix the second half of the multi-file edit: add the dot-source of function-check.ps1.
    [IO.File]::WriteAllText($fakeReg, ". (Join-Path `$PSScriptRoot '..\..\lib\function-check.ps1')`nif (-not (Test-FakeSzaFunction 'Get-FakeReg')) { function Get-FakeReg { return 1 } }`n", $utf8)
    $resFixed = Test-PqCodeReloadReady -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib
    if (-not $resFixed.ok -or $resFixed.stage -cne 'ok' -or $resFixed.exitCode -ne 0) {
        throw "Expected smokeLoad recovery after fix, got: $($resFixed | ConvertTo-Json -Compress)"
    }
    Write-Host ' PASS' -ForegroundColor Green

    # ---- Case 4: Real pq.ps1 smoke-loads cleanly ----
    Write-Host 'Case 4: Test-PqCodeSmokeLoad passes on real tools/harness/portfolio/pq.ps1...' -NoNewline
    $realSmoke = Test-PqCodeSmokeLoad
    if (-not $realSmoke.ok -or $realSmoke.exitCode -ne 0) {
        throw "Real pq.ps1 smoke-load failed: $($realSmoke | ConvertTo-Json -Compress)"
    }
    Write-Host ' PASS' -ForegroundColor Green

    # ---- Case 5: Start-PqLoop keeps running on smoke-load failure, logs it, and retries to exit 75 ----
    Write-Host 'Case 5: Start-PqLoop keeps running on smoke-load failure and exits 75 after fix...' -NoNewline
    $portfolio = Join-Path $scratch 'portfolio'
    $demoRepo = Join-Path $scratch 'demo-repo'
    $null = [IO.Directory]::CreateDirectory($portfolio)
    $null = [IO.Directory]::CreateDirectory($demoRepo)
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $regObj = [ordered]@{
        schema = 1
        pollSeconds = 1
        maxWorkers = 1
        permissionMode = 'bypassPermissions'
        agentOrder = @('claude')
        repos = @(
            [ordered]@{
                key = 'demo'
                path = $demoRepo
                enabled = $true
                hold = $false
                rank = 10
                concurrent = $false
                maxWorkers = 1
                permissionMode = 'bypassPermissions'
            }
        )
    }
    [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'), ($regObj | ConvertTo-Json -Depth 10), $utf8)
    [IO.File]::WriteAllText((Join-Path $portfolio 'PORTFOLIO_QUEUE.md'), "# Queue`n`n## 1`n- demo:DEMO-0001`n", $utf8)

    $script:PqWaitPollMsOverride = 10
    $script:PqCodeRetryCooldownSeconds = 0
    $script:mockCodeTime = [DateTime]::UtcNow.AddMinutes(-5)
    $script:reloadCalls = 0
    $script:rankCalls = 0

    function Read-PqRegistry { return @{ ok = $true; hash = 'h1'; registry = (ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $portfolio 'repos.json'))) -DateKind String) } }
    function Get-PqQueuePath($Registry) { return (Join-Path $portfolio 'PORTFOLIO_QUEUE.md') }
    function Get-PqCodeMaxWriteTime { return $script:mockCodeTime }
    function Test-PqCodeReloadReady {
        $script:reloadCalls++
        if ($script:reloadCalls -eq 1) {
            return @{ ok = $false; stage = 'smokeLoad'; files = 40; parseErrors = @(); exitCode = 1; error = "The term 'Test-SzaFunction' is not recognized" }
        }
        return @{ ok = $true; stage = 'ok'; files = 40; parseErrors = @(); exitCode = 0; error = '' }
    }
    function Sync-PqRegisteredQueues { param($Path, $Registry, $Key, [switch]$Log) return $null }
    function Invoke-PqDiscovery { param($Registry, $Seen, $HarnessRoot, $Log, $Run, $Worker) return $null }
    function Invoke-PqLedgerWatch { param($Registry, $Log, $Run, $Worker, $Repos, $LivePasses, $PathsCache) return $null }
    function Get-PqTranscriptOccupiedRepos { param($Registry, $HarnessRoot) return @{} }
    function Write-PqOwnerAction { param($Verb) return $null }
    function Get-PqNextRank {
        param($Registry, $HarnessRoot, $Exclude, $Occupied, $Slots, $StopAfter, $NamedTicket, $OnlyRepo, [switch]$FirstHead, [switch]$CheckXrepo, $HeadFilter, $HeadLift, $PickerCache, $RankSnapshots)
        $script:rankCalls++
        if ($script:rankCalls -eq 1) {
            # Simulate a half-done edit landing during turn 1 (next iteration will hit reloadCalls=1 -> smokeLoad fail).
            $script:mockCodeTime = $script:mockCodeTime.AddMinutes(1)
        }
        elseif ($script:rankCalls -eq 2) {
            # Turn 2 still ran on the loaded code after smokeLoad failed! Now the second half of the edit lands.
            $script:mockCodeTime = $script:mockCodeTime.AddMinutes(1)
        }
        return @{ candidates = @(); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); ms = 1 }
    }

    $script:fpTick = 0
    function Compare-PqFingerprint($Old, $New) {
        $script:fpTick++
        if (($script:fpTick % 2) -eq 1) { return @{ changed = $true; files = @('queue'); repos = @('demo') } }
        return @{ changed = $false; files = @(); repos = @() }
    }

    $reg = (Read-PqRegistry).registry
    $loopOut = @(Start-PqLoop -Registry $reg -PollSeconds 1 -Until ([DateTime]::Now.AddSeconds(10)) 6>&1)
    $rc = [int]$loopOut[-1]
    $consoleText = (@($loopOut | Where-Object { $_ -isnot [int] }) | Out-String)
    if ($rc -ne 75) {
        throw "Expected Start-PqLoop to exit 75 after retry succeeded, got $rc (output: $consoleText)"
    }
    if ($script:rankCalls -lt 2) {
        throw "Expected Start-PqLoop to keep running on loaded code after smoke-load failure (rankCalls=$($script:rankCalls))"
    }
    if ($script:reloadCalls -ne 2) {
        throw "Expected 2 reload checks (1 failure + 1 retry), got $($script:reloadCalls)"
    }
    if ($consoleText -notmatch 'smoke-load failed \(exit 1\) - continuing on loaded code') {
        throw "Expected console warning on smoke-load failure, got: $consoleText"
    }
    if ($consoleText -notmatch 'smoke-loaded cleanly - ending run for automatic restart \(exit 75\)') {
        throw "Expected console restart notice after recovery, got: $consoleText"
    }
    $events = [Collections.Generic.List[object]]::new()
    foreach ($ef in [IO.Directory]::GetFiles((Join-Path $portfolio 'log'), 'events-*.jsonl')) {
        foreach ($line in [IO.File]::ReadAllLines($ef)) {
            if ($line.Trim()) { $events.Add((ConvertFrom-Json -InputObject $line -DateKind String)) }
        }
    }
    $codeEvs = @($events | Where-Object { $_.ev -ceq 'run.codeChanged' })
    $failedEv = @($codeEvs | Where-Object { $_.d.action -ceq 'smokeLoadFailed' })
    $restartEv = @($codeEvs | Where-Object { $_.d.action -ceq 'restart' })
    if ($failedEv.Count -ne 1 -or $restartEv.Count -ne 1) {
        throw "Expected 1 smokeLoadFailed and 1 restart run.codeChanged event, got failed=$($failedEv.Count) restart=$($restartEv.Count)"
    }
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host "`nAll 5 restart smoke-load test cases PASSED cleanly." -ForegroundColor Green
    exit 0
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $origEnv
    if (-not $KeepScratch) {
        try { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}
