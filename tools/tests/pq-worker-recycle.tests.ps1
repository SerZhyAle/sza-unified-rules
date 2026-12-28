#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for CANONR-1385: bounded between-passes worker recycle (TASK-FLOW 0.95 section 70, EVENTS.md section 31).

.DESCRIPTION
    Cases:
      1. Test-PqWorkerRecycleDue covers defaults, age, memory, both, disabled (0), under-threshold, null memory/registry.
      2. Test-PqRegistry and Get-PqRegistryWithDefaults validate workerRecycle and preserve unknown keys.
      3. Get-PqEventNames includes run.recycle (unique, ordinally sorted, Test-PqEventName true).
      4. Supervised Start-PqLoop emits run.recycle, exits 75, removes worker state, preserves STOP on restart
         with SZA_PQ_RESTARTED=1 (via Invoke-PqSupervised), and Get-PqCarriedDrops keeps drops across recycle.
      5. Non-trigger guards: -MaxTickets, -OnlyTicket, unsupervised, pending STOP, pending STOP-worker__1,
         and active $drainCarry do not trigger run.recycle.

    Touches a throwaway scratch folder in %TEMP% and removes it in finally (unless -KeepScratch is passed).
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$harnessRoot = Join-Path $repoRoot 'tools\harness'
$lib = Join-Path $harnessRoot 'portfolio\lib'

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

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-worker-recycle-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($scratch)
$utf8 = [Text.UTF8Encoding]::new($false)

$origPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$origSupervised = $env:SZA_PQ_SUPERVISED
$origRestarted = $env:SZA_PQ_RESTARTED

$passed = 0
function Assert-True([string]$Label, [bool]$Condition, [string]$Detail = '') {
    if (-not $Condition) { throw "$Label FAILED$(if ($Detail) { ": $Detail" })" }
    $script:passed++
}

function Read-AllEvents([string]$PortfolioDir) {
    $logDir = Join-Path $PortfolioDir 'log'
    $list = [Collections.Generic.List[object]]::new()
    if (-not [IO.Directory]::Exists($logDir)) { return @() }
    foreach ($ef in [IO.Directory]::GetFiles($logDir, 'events-*.jsonl')) {
        foreach ($line in [IO.File]::ReadAllLines($ef)) {
            if ($line.Trim()) { $list.Add((ConvertFrom-Json -InputObject $line -DateKind String)) }
        }
    }
    return $list.ToArray()
}

try {
    $env:SZA_PORTFOLIO_ROOT = $scratch
    Remove-Item Env:SZA_PQ_SUPERVISED -ErrorAction Ignore
    Remove-Item Env:SZA_PQ_RESTARTED -ErrorAction Ignore

    # Case 1: Test-PqWorkerRecycleDue
    Write-Host 'Case 1: Test-PqWorkerRecycleDue...' -NoNewline
    $emptyReg = [pscustomobject]@{}
    $rUnder = Test-PqWorkerRecycleDue -Registry $emptyReg -ElapsedHours 5.999 -PrivateMb 1023.9
    Assert-True 'under-threshold not due' (-not $rUnder.due -and $rUnder.reason -ceq '' -and $rUnder.maxAgeHours -eq 6 -and $rUnder.maxMemoryMb -eq 1024)

    $rAge = Test-PqWorkerRecycleDue -Registry $emptyReg -ElapsedHours 6.0 -PrivateMb 512.34
    Assert-True 'age limit triggers' ($rAge.due -and $rAge.reason -ceq 'age' -and $rAge.ageHours -eq 6 -and $rAge.privateMb -eq 512.3)

    $rMem = Test-PqWorkerRecycleDue -Registry $emptyReg -ElapsedHours 1.25 -PrivateMb 1024.0
    Assert-True 'memory limit triggers' ($rMem.due -and $rMem.reason -ceq 'memory' -and $rMem.ageHours -eq 1.25 -and $rMem.privateMb -eq 1024)

    $rBoth = Test-PqWorkerRecycleDue -Registry $emptyReg -ElapsedHours 6.5 -PrivateMb 1200.26
    Assert-True 'both limits trigger' ($rBoth.due -and $rBoth.reason -ceq 'both' -and $rBoth.privateMb -eq 1200.3)

    $rPartial = Test-PqWorkerRecycleDue -Registry ([pscustomobject]@{ workerRecycle = [pscustomobject]@{ maxAgeHours = 2 } }) -ElapsedHours 2.1 -PrivateMb 100
    Assert-True 'partial config uses default memory limit' ($rPartial.due -and $rPartial.reason -ceq 'age' -and $rPartial.maxAgeHours -eq 2 -and $rPartial.maxMemoryMb -eq 1024)

    $rNoAge = Test-PqWorkerRecycleDue -Registry ([pscustomobject]@{ workerRecycle = [pscustomobject]@{ maxAgeHours = 0; maxMemoryMb = 1024 } }) -ElapsedHours 100 -PrivateMb 500
    Assert-True 'maxAgeHours=0 disables age limit' (-not $rNoAge.due -and $rNoAge.reason -ceq '' -and $rNoAge.maxAgeHours -eq 0)

    $rNoMem = Test-PqWorkerRecycleDue -Registry ([pscustomobject]@{ workerRecycle = [pscustomobject]@{ maxAgeHours = 6; maxMemoryMb = 0 } }) -ElapsedHours 1 -PrivateMb 9999
    Assert-True 'maxMemoryMb=0 disables memory limit' (-not $rNoMem.due -and $rNoMem.reason -ceq '' -and $rNoMem.maxMemoryMb -eq 0)

    $rOff = Test-PqWorkerRecycleDue -Registry ([pscustomobject]@{ workerRecycle = [pscustomobject]@{ maxAgeHours = 0; maxMemoryMb = 0 } }) -ElapsedHours 999 -PrivateMb 99999
    Assert-True 'both 0 disables recycle completely' (-not $rOff.due -and $rOff.reason -ceq '')

    $rNullMemAge = Test-PqWorkerRecycleDue -Registry $emptyReg -ElapsedHours 6.2 -PrivateMb $null
    Assert-True 'null privateMb still triggers on age' ($rNullMemAge.due -and $rNullMemAge.reason -ceq 'age' -and $null -eq $rNullMemAge.privateMb)

    $rNullMemOnly = Test-PqWorkerRecycleDue -Registry ([pscustomobject]@{ workerRecycle = [pscustomobject]@{ maxAgeHours = 0; maxMemoryMb = 10 } }) -ElapsedHours 50 -PrivateMb $null
    Assert-True 'null privateMb does not trigger on memory' (-not $rNullMemOnly.due -and $null -eq $rNullMemOnly.privateMb)

    $rNullReg = Test-PqWorkerRecycleDue -Registry $null -ElapsedHours 7 -PrivateMb 200
    Assert-True 'null registry uses defaults' ($rNullReg.due -and $rNullReg.reason -ceq 'age' -and $rNullReg.maxAgeHours -eq 6 -and $rNullReg.maxMemoryMb -eq 1024)
    Write-Host ' PASS' -ForegroundColor Green

    # Case 2: Registry validation and defaults
    Write-Host 'Case 2: Registry validation and defaults for workerRecycle...' -NoNewline
    $baseDoc = [pscustomobject]@{ schemaVersion = '1.0'; repos = @() }
    $vBase = Test-PqRegistry -Registry $baseDoc
    Assert-True 'absent workerRecycle valid' ($vBase.ok) ($vBase.errors | ConvertTo-Json -Compress)
    $dBase = Get-PqRegistryWithDefaults $baseDoc
    Assert-True 'absent workerRecycle defaults applied' ($dBase.workerRecycle.maxAgeHours -eq 6 -and $dBase.workerRecycle.maxMemoryMb -eq 1024)
    Assert-True 'raw document untouched by defaults' (-not (Test-PqHasKey $baseDoc 'workerRecycle'))

    $partialDoc = [pscustomobject]@{ schemaVersion = '1.0'; workerRecycle = [pscustomobject]@{ maxAgeHours = 0; extra = 'keep' }; repos = @() }
    $vPartial = Test-PqRegistry -Registry $partialDoc
    Assert-True 'partial workerRecycle with 0 and extra valid' ($vPartial.ok) ($vPartial.errors | ConvertTo-Json -Compress)
    $dPartial = Get-PqRegistryWithDefaults $partialDoc
    Assert-True 'partial workerRecycle fills omitted key and keeps extra' ($dPartial.workerRecycle.maxAgeHours -eq 0 -and $dPartial.workerRecycle.maxMemoryMb -eq 1024 -and $dPartial.workerRecycle.extra -ceq 'keep')

    $fracDoc = [pscustomobject]@{ schemaVersion = '1.0'; workerRecycle = [pscustomobject]@{ maxAgeHours = 0.5; maxMemoryMb = 512.5 }; repos = @() }
    Assert-True 'fractional positive workerRecycle valid' (Test-PqRegistry -Registry $fracDoc).ok

    $badCases = @(
        @{ label = 'string object'; val = 'bad'; where = 'workerRecycle' }
        @{ label = 'array object'; val = @(); where = 'workerRecycle' }
        @{ label = 'null object'; val = $null; where = 'workerRecycle' }
        @{ label = 'negative age'; val = [pscustomobject]@{ maxAgeHours = -1 }; where = 'workerRecycle.maxAgeHours' }
        @{ label = 'negative memory'; val = [pscustomobject]@{ maxMemoryMb = -0.1 }; where = 'workerRecycle.maxMemoryMb' }
        @{ label = 'string age'; val = [pscustomobject]@{ maxAgeHours = '6' }; where = 'workerRecycle.maxAgeHours' }
        @{ label = 'bool memory'; val = [pscustomobject]@{ maxMemoryMb = $true }; where = 'workerRecycle.maxMemoryMb' }
        @{ label = 'null age'; val = [pscustomobject]@{ maxAgeHours = $null }; where = 'workerRecycle.maxAgeHours' }
        @{ label = 'NaN age'; val = [pscustomobject]@{ maxAgeHours = [double]::NaN }; where = 'workerRecycle.maxAgeHours' }
        @{ label = 'Inf memory'; val = [pscustomobject]@{ maxMemoryMb = [double]::PositiveInfinity }; where = 'workerRecycle.maxMemoryMb' }
    )
    foreach ($bc in $badCases) {
        $doc = [pscustomobject]@{ schemaVersion = '1.0'; workerRecycle = $bc.val; repos = @() }
        $vr = Test-PqRegistry -Registry $doc
        Assert-True "invalid ($($bc.label)) rejected" (-not $vr.ok -and @($vr.errors | Where-Object { $_.name -ceq 'WorkerRecycleInvalid' -and $_.where -ceq $bc.where }).Count -eq 1) ($vr.errors | ConvertTo-Json -Compress)
    }
    Write-Host ' PASS' -ForegroundColor Green

    # Case 3: Event catalog name
    Write-Host 'Case 3: Get-PqEventNames includes run.recycle...' -NoNewline
    $evNames = @(Get-PqEventNames)
    $sorted = [string[]]$evNames.Clone()
    [Array]::Sort($sorted, [StringComparer]::Ordinal)
    $distinct = @($evNames | Sort-Object -Unique -CaseSensitive)
    Assert-True 'run.recycle present in Get-PqEventNames' ($evNames -ccontains 'run.recycle')
    Assert-True 'Get-PqEventNames unique and ordinally sorted' ($distinct.Count -eq $evNames.Count -and ($sorted -join ',') -ceq ($evNames -join ','))
    Assert-True 'Test-PqEventName accepts run.recycle' (Test-PqEventName 'run.recycle')
    Write-Host ' PASS' -ForegroundColor Green

    # Shared mocks for Start-PqLoop cases
    $demoRepo = Join-Path $scratch 'demo-repo'
    [void][IO.Directory]::CreateDirectory($demoRepo)
    $script:PqWaitPollMsOverride = 10
    $script:mockReg = $null
    $script:stopAfterFirstRank = $false

    $script:mockCodeTime = [DateTime]::UtcNow
    function Get-PqCodeMaxWriteTime { return $script:mockCodeTime }
    function Read-PqRegistry { return @{ ok = $true; hash = 'h1'; registry = $script:mockReg } }
    function Get-PqQueuePath($Registry) { return (Join-Path $env:SZA_PORTFOLIO_ROOT 'PORTFOLIO_QUEUE.md') }
    function Sync-PqRegisteredQueues { param($Path, $Registry, $Key, [switch]$Log) return $null }
    function Invoke-PqDiscovery { param($Registry, $Seen, $HarnessRoot, $Log, $Run, $Worker) return $null }
    function Invoke-PqLedgerWatch { param($Registry, $Log, $Run, $Worker, $Repos, $LivePasses, $PathsCache) return $null }
    function Get-PqTranscriptOccupiedRepos { param($Registry, $HarnessRoot) return @{} }
    function Write-PqOwnerAction { param($Verb) return $null }
    function Get-PqNextRank {
        param($Registry, $HarnessRoot, $Exclude, $Occupied, $Slots, $StopAfter, $NamedTicket, $OnlyRepo, [switch]$FirstHead, [switch]$CheckXrepo, $HeadFilter, $HeadLift, $PickerCache, $RankSnapshots)
        if ($script:stopAfterFirstRank) {
            [IO.File]::WriteAllText((Join-Path $env:SZA_PORTFOLIO_ROOT 'STOP'), '{"level":"pass"}', $utf8)
        }
        return @{ candidates = @(); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); ms = 1 }
    }
    function New-TestPortfolio([string]$Name, [double]$MaxAgeHours, [double]$MaxMemoryMb) {
        $dir = Join-Path $scratch $Name
        [void][IO.Directory]::CreateDirectory($dir)
        $regObj = [pscustomobject]@{
            schemaVersion = '1.0'
            pollSeconds = 1
            maxWorkers = 1
            permissionMode = 'bypassPermissions'
            agentOrder = @('claude')
            workerRecycle = [pscustomobject]@{ maxAgeHours = $MaxAgeHours; maxMemoryMb = $MaxMemoryMb }
            repos = @(
                [pscustomobject]@{
                    key = 'demo'; path = $demoRepo; enabled = $true; hold = $false; rank = 10
                    concurrent = $false; maxWorkers = 1; permissionMode = 'bypassPermissions'
                }
            )
        }
        [IO.File]::WriteAllText((Join-Path $dir 'repos.json'), ($regObj | ConvertTo-Json -Depth 10), $utf8)
        [IO.File]::WriteAllText((Join-Path $dir 'PORTFOLIO_QUEUE.md'), "# Queue`n", $utf8)
        return @{ dir = $dir; reg = $regObj }
    }

    # Case 4: Supervised exit-75 recycle, run.recycle payload, worker cleanup, carried drops, STOP preservation
    Write-Host 'Case 4: Supervised exit-75 recycle, carried drops, and STOP preservation...' -NoNewline
    $p4 = New-TestPortfolio -Name 'p4-recycle' -MaxAgeHours 0 -MaxMemoryMb 1
    $env:SZA_PORTFOLIO_ROOT = $p4.dir
    $env:SZA_PQ_SUPERVISED = '1'
    $script:mockReg = $p4.reg
    $out4 = @(Start-PqLoop -Registry $p4.reg -PollSeconds 1 -Until ([DateTime]::Now.AddSeconds(5)) 6>&1)
    $rc4 = [int]$out4[-1]
    $txt4 = (@($out4 | Where-Object { $_ -isnot [int] }) | Out-String)
    Assert-True 'supervised recycle returns exit 75' ($rc4 -eq 75) "rc=$rc4 out=$txt4"
    Assert-True 'worker state removed on recycle exit' (-not [IO.File]::Exists((Join-Path $p4.dir 'run\worker-1.json')))
    $evs4 = @(Read-AllEvents $p4.dir)
    $recEvs = @($evs4 | Where-Object { $_.ev -ceq 'run.recycle' })
    $endEvs = @($evs4 | Where-Object { $_.ev -ceq 'run.end' })
    Assert-True 'exactly one run.recycle emitted' ($recEvs.Count -eq 1) "count=$($recEvs.Count)"
    $rd = $recEvs[0].d
    Assert-True 'run.recycle payload fields match EVENTS.md 31' (
        $rd.reason -ceq 'memory' -and $null -ne $rd.ageHours -and $null -ne $rd.privateMb -and [double]$rd.privateMb -ge 1 -and
        $rd.maxAgeHours -eq 0 -and $rd.maxMemoryMb -eq 1 -and [int]$rd.passes -eq 0 -and $rd.action -ceq 'restart'
    ) ($rd | ConvertTo-Json -Compress)
    Assert-True 'run.end records exit 75' ($endEvs.Count -eq 1 -and [int]$endEvs[0].d.exit -eq 75) ($endEvs | ConvertTo-Json -Compress)

    # Get-PqCarriedDrops carries ticket.dropped across a run.recycle run ending with exit 75
    $carryLog = Join-Path $scratch 'carry-recycle-log'
    [void][IO.Directory]::CreateDirectory($carryLog)
    $mkEv = {
        param([string]$Run, [string]$Ev, [string]$Id, $D)
        ConvertTo-Json -Compress -InputObject ([ordered]@{ v = 1; ts = '2026-12-28T10:00:00.000Z'; seq = 1; wr = 'w1'; run = $Run; ev = $Ev; repo = $(if ($Id) { 'demo' } else { $null }); id = $(if ($Id) { $Id } else { $null }); pass = $null; worker = 1; agent = $null; model = $null; cx = $null; d = $D })
    }
    $lines = @(
        (& $mkEv 'R1' 'run.start' '' ([ordered]@{ pid = 10 })),
        (& $mkEv 'R1' 'ticket.dropped' 'DEMO-0007' ([ordered]@{ statusAt = 'Draft'; updatedAt = '2026-12-28 09:00'; specMtime = '2026-12-28T08:00:00.0000000Z'; after = 1 })),
        (& $mkEv 'R1' 'run.recycle' '' ([ordered]@{ reason = 'memory'; ageHours = 1.2; privateMb = 1100.5; maxAgeHours = 6; maxMemoryMb = 1024; passes = 3; action = 'restart' })),
        (& $mkEv 'R1' 'run.end' '' ([ordered]@{ exit = 75 })),
        (& $mkEv 'R2' 'run.start' '' ([ordered]@{ pid = 11 }))
    )
    [IO.File]::WriteAllText((Join-Path $carryLog 'events-2026-12-28.w1.jsonl'), (($lines -join "`n") + "`n"), $utf8)
    $carried = Get-PqCarriedDrops -LogDir $carryLog -Writer 'w1' -SkipRun 'R2'
    Assert-True 'Get-PqCarriedDrops keeps drop across run.recycle' ($carried.ContainsKey('demo:DEMO-0007') -and $carried['demo:DEMO-0007'].mark.status -ceq 'Draft')

    # Invoke-PqSupervised restarts on exit 75 with SZA_PQ_RESTARTED=1, preserving STOP and printing unified message
    $stubDir = Join-Path $scratch 'sup-stub'
    [void][IO.Directory]::CreateDirectory($stubDir)
    $stubStop = Join-Path $stubDir 'STOP'
    [IO.File]::WriteAllText($stubStop, '{"level":"pass"}', $utf8)
    $stubScript = Join-Path $stubDir 'stub.ps1'
    [IO.File]::WriteAllText($stubScript, @'
param([string]$Verb)
$dir = Split-Path $PSCommandPath -Parent
$cntFile = Join-Path $dir 'count.txt'
$n = if (Test-Path $cntFile) { [int](Get-Content $cntFile) } else { 0 }
$n++
Set-Content $cntFile $n
Add-Content (Join-Path $dir 'trace.txt') "$n|$env:SZA_PQ_SUPERVISED|$env:SZA_PQ_RESTARTED|$(Test-Path (Join-Path $dir 'STOP'))"
if ($n -eq 1) { exit 75 }
exit 0
'@, $utf8)
    $supOut = @(Invoke-PqSupervised -Script $stubScript -Verb 'start' -ThrottleSeconds 0 6>&1)
    $supRc = [int]$supOut[-1]
    $supText = (@($supOut | Where-Object { $_ -isnot [int] }) | Out-String)
    $trace = @(Get-Content (Join-Path $stubDir 'trace.txt'))
    Assert-True 'Invoke-PqSupervised exits with child 2 code 0' ($supRc -eq 0) "rc=$supRc"
    Assert-True 'Invoke-PqSupervised sets SZA_PQ_RESTARTED=1 and keeps STOP' (($trace -join ' / ') -ceq '1|1||True / 2|1|1|True') ($trace -join ' / ')
    Assert-True 'restart message covers code-change and age/memory recycle' ($supText -match 'code changed' -and $supText -match 'age/memory recycle') "msg=$supText"
    Write-Host ' PASS' -ForegroundColor Green

    # Case 5: Non-trigger guards
    Write-Host 'Case 5: Non-trigger under -MaxTickets, -OnlyTicket, unsupervised, STOP, STOP-worker__1, and drainCarry...' -NoNewline
    $nonTriggers = @(
        @{ name = 'nt-max'; supervised = '1'; maxTickets = 1; onlyTicket = ''; stopFile = ''; stopAfterRank = $true; wantRc = 0 }
        @{ name = 'nt-ticket'; supervised = '1'; maxTickets = 0; onlyTicket = 'demo:DEMO-0001'; stopFile = ''; stopAfterRank = $false; wantRc = 3 }
        @{ name = 'nt-unsup'; supervised = ''; maxTickets = 0; onlyTicket = ''; stopFile = ''; stopAfterRank = $true; wantRc = 0 }
        @{ name = 'nt-stop'; supervised = '1'; maxTickets = 0; onlyTicket = ''; stopFile = 'STOP'; stopAfterRank = $false; wantRc = 0 }
        @{ name = 'nt-stop-w1'; supervised = '1'; maxTickets = 0; onlyTicket = ''; stopFile = 'STOP-worker__1'; stopAfterRank = $false; wantRc = 0 }
    )
    foreach ($nt in $nonTriggers) {
        $pn = New-TestPortfolio -Name $nt.name -MaxAgeHours 0 -MaxMemoryMb 1
        $env:SZA_PORTFOLIO_ROOT = $pn.dir
        $script:stopAfterFirstRank = [bool]$nt.stopAfterRank
        if ($nt.supervised) { $env:SZA_PQ_SUPERVISED = $nt.supervised } else { Remove-Item Env:SZA_PQ_SUPERVISED -ErrorAction Ignore }
        Remove-Item Env:SZA_PQ_RESTARTED -ErrorAction Ignore
        if ($nt.stopFile) {
            [IO.File]::WriteAllText((Join-Path $pn.dir $nt.stopFile), '{"level":"pass"}', $utf8)
            $env:SZA_PQ_RESTARTED = '1'
        }
        $script:mockReg = $pn.reg
        $callArgs = @{ Registry = $pn.reg; PollSeconds = 1; Until = ([DateTime]::Now.AddSeconds(5)) }
        if ($nt.maxTickets -gt 0) { $callArgs.MaxTickets = $nt.maxTickets }
        if ($nt.onlyTicket) { $callArgs.OnlyTicket = $nt.onlyTicket }
        $o = @(Start-PqLoop @callArgs 6>&1)
        $c = [int]$o[-1]
        $re = @(Read-AllEvents $pn.dir | Where-Object { $_.ev -ceq 'run.recycle' })
        Assert-True "$($nt.name): no run.recycle emitted" ($re.Count -eq 0) "recycleCount=$($re.Count) rc=$c"
        Assert-True "$($nt.name): expected exit $($nt.wantRc)" ($c -eq $nt.wantRc) "rc=$c"
    }
    $script:stopAfterFirstRank = $false

    # Verify active $drainCarry blocks recycle by running the exact AST block from Start-PqLoop
    $loopText = [IO.File]::ReadAllText((Join-Path $lib 'loop.ps1'))
    $parseErrs = $null
    $loopAst = [Management.Automation.Language.Parser]::ParseInput($loopText, [ref]$null, [ref]$parseErrs)
    Assert-True 'loop.ps1 parses cleanly' (@($parseErrs).Count -eq 0) (@($parseErrs | ForEach-Object Message) -join '; ')
    $startFn = @($loopAst.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Start-PqLoop' }, $true))[0]
    $recycleIf = @($startFn.FindAll({ param($n) $n -is [Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -match 'SZA_PQ_SUPERVISED' -and $n.Clauses[0].Item2.Extent.Text -match 'run\.recycle' }, $true))
    Assert-True 'Start-PqLoop contains exactly 1 guarded recycle block' ($recycleIf.Count -eq 1) "count=$($recycleIf.Count)"
    $blockCode = $recycleIf[0].Extent.Text
    $dcPortfolio = New-TestPortfolio -Name 'nt-drain' -MaxAgeHours 0 -MaxMemoryMb 1
    $env:SZA_PORTFOLIO_ROOT = $dcPortfolio.dir
    $env:SZA_PQ_SUPERVISED = '1'
    $named = $null; $MaxTickets = 0; $drainCarry = 'demo:DEMO-0001'; $stopPath = (Join-Path $dcPortfolio.dir 'STOP')
    $slot = 1; $Registry = $dcPortfolio.reg; $runSw = [Diagnostics.Stopwatch]::StartNew()
    $log = $null; $runId = 'R-dc'; $passCount = 0; $exitCode = 0
    $wrapped = "while (`$true) { $blockCode; break }"
    & ([scriptblock]::Create($wrapped))
    Assert-True 'active drainCarry blocks recycle' ($exitCode -eq 0) "exitCode=$exitCode"
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host "`npq-worker-recycle: ALL $passed assertions across 5 cases PASSED." -ForegroundColor Green
    exit 0
}
finally {
    if ($null -ne $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')) {
        try { Close-SzaFileDoMcpClient } catch { }
    }
    if ($null -ne $origPortfolioRoot) { $env:SZA_PORTFOLIO_ROOT = $origPortfolioRoot } else { Remove-Item Env:SZA_PORTFOLIO_ROOT -ErrorAction Ignore }
    if ($null -ne $origSupervised) { $env:SZA_PQ_SUPERVISED = $origSupervised } else { Remove-Item Env:SZA_PQ_SUPERVISED -ErrorAction Ignore }
    if ($null -ne $origRestarted) { $env:SZA_PQ_RESTARTED = $origRestarted } else { Remove-Item Env:SZA_PQ_RESTARTED -ErrorAction Ignore }
    if (-not $KeepScratch) {
        try { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}
