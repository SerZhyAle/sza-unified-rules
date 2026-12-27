#requires -Version 7.0
<#
.SYNOPSIS
    Background pre-rating of the next ungraded tickets (canon ticket CANONR-1261). No model call: the rater is a stub.

.DESCRIPTION
    Cases, over a throwaway portfolio root and repository:
    1. rateAhead: default 5, the queue order and the limit, 0 starts nothing, a wrong value is refused.
    2. every skip reason: held, disabled, stopped, status, live worker, lease, fresh spec, recent failure, graded.
    3. the start: spawned, empty, paused, stopped, provider on a limit hold, a pre-rater already running.
    4. a worker that picks a ticket during its background rating waits and asks no second model.
    5. a changed spec is rated again; an unchanged, pinned, escalated or hand-written one is not.
    6. pre-rater.ps1 rates the list with an empty worker in the event, and a second process exits at once.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-pre-rater-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$priorRoot = $env:SZA_PORTFOLIO_ROOT
$portfolio = Join-Path $scratch 'portfolio'
$repo = Join-Path $scratch 'repo'
$env:SZA_PORTFOLIO_ROOT = $portfolio
$utf8 = [Text.UTF8Encoding]::new($false)
$null = New-Item -ItemType Directory -Force -Path $portfolio, (Join-Path $portfolio 'run'), (Join-Path $repo 'PLAN')

foreach ($f in 'paths', 'events', 'registry', 'queue-file', 'loop', 'ledger-watch', 'agents', 'stop', 'pre-rate') { . (Join-Path $harness "portfolio\lib\$f.ps1") }

$script:failed = 0
function Test-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; Write-Host "PASS  $Name" }
    catch { $script:failed++; Write-Host "FAIL  $Name - $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))" -ForegroundColor Red }
}
function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}

$answer = Join-Path $scratch 'answer.json'
[IO.File]::WriteAllText($answer, '{"score": 25, "reason": "one file", "confidence": "high"}')
$registry = [pscustomobject]@{
    schemaVersion = '1.0'
    raters        = @([pscustomobject]@{ name = 'stub'; command = 'cmd'; model = 'm'; argsTemplate = @('/c', 'type', $answer) })
    agents        = @([pscustomobject]@{ name = 'stubagent'; command = 'cmd' })
    repos         = @([pscustomobject]@{ key = 'r'; path = $repo; enabled = $true })
}
$paths = Get-PqRepoPaths -RepoPath $repo
$old = [DateTime]::UtcNow.AddMinutes(-10)
$rows = [Collections.Generic.List[string]]::new()

function Add-Ticket([string]$Id, [string]$Status = 'Draft', [string]$Line = '**Complexity:** medium - not assessed at capture') {
    $spec = Join-Path $repo "PLAN\$Id.md"
    [IO.File]::WriteAllText($spec, "# $Id`n**Status:** $Status`n$Line`n`nbody`n", $utf8)
    [IO.File]::SetLastWriteTimeUtc($spec, $old)
    $rows.Add((ConvertTo-Json -Compress -InputObject ([ordered]@{ id = $Id; status = $Status; file = "PLAN/$Id.md" })))
    $null = New-Item -ItemType Directory -Force -Path (Split-Path $paths.Ledger)
    [IO.File]::WriteAllText($paths.Ledger, (($rows -join "`n") + "`n"), $utf8)
    return $spec
}
function Set-Queue([string[]]$Lines) { [IO.File]::WriteAllText((Get-PqQueuePath $registry), (($Lines -join "`n") + "`n"), $utf8) }
function Get-Ids { return (@(Get-PqPreRateList $registry | ForEach-Object { $_.id }) -join ',') }
function Get-Why([string]$Id) { return (Test-PqPreRateTicket $registry 'r' $Id (New-PqPreRateContext $registry)).why }

try {
    $s1 = Add-Ticket 'T1'
    $null = Add-Ticket 'T2'
    $null = Add-Ticket 'T3'
    Set-Queue @('r:T2', 'r:T1', 'r:T3')

    Test-Case '1 order, limit, rateAhead' {
        Assert-Eq (Get-PqRateAhead $registry) 5 'default'
        Assert-Eq (Get-Ids) 'T2,T1,T3' 'queue order'
        $registry | Add-Member -NotePropertyName rateAhead -NotePropertyValue 2
        Assert-Eq (Get-Ids) 'T2,T1' 'limit'
        $registry.rateAhead = 0
        Assert-Eq (Start-PqPreRaterIfNeeded -Registry $registry -Starter { throw 'started' }) 'off' 'rateAhead 0'
        $registry.rateAhead = 5
        foreach ($bad in 21, -1, '5') {
            $doc = [pscustomobject]@{ rateAhead = $bad }
            if (@((Test-PqRegistry $doc).errors | Where-Object { $_.name -ceq 'RateAheadInvalid' }).Count -ne 1) { throw "rateAhead $bad accepted" }
        }
    }

    Test-Case '2 skip reasons' {
        $null = Add-Ticket 'B1' 'BlockByOtherTask'
        Assert-Eq (Get-Why 'B1') 'status' 'blocked status'
        $null = Add-Ticket 'G1' 'Draft' '**Complexity:** 30 - by hand'
        Assert-Eq (Get-Why 'G1') 'notDue' 'graded'
        $f = Add-Ticket 'F1'
        [IO.File]::SetLastWriteTimeUtc($f, [DateTime]::UtcNow)
        Assert-Eq (Get-Why 'F1') 'fresh' 'fresh spec'
        Set-Queue @('r:T1', 'hold', 'r:T2')
        Assert-Eq (Get-Why 'T2') 'held' 'held row'
        Set-Queue @('r:T2', 'r:T1', 'r:T3', 'hold', 'r')
        Assert-Eq (Get-Why 'T1') 'held' 'held repository'
        Set-Queue @('r:T2', 'r:T1', 'r:T3')
        $registry.repos[0].enabled = $false
        Assert-Eq (Get-Why 'T1') 'disabled' 'disabled'
        $registry.repos[0].enabled = $true
        $null = New-Item -ItemType Directory -Force -Path (Split-Path $paths.StopFile)
        [IO.File]::WriteAllText($paths.StopFile, 'x')
        Assert-Eq (Get-Why 'T1') 'held' 'stopped repository'
        Remove-Item -LiteralPath $paths.StopFile
        $worker = Join-Path $portfolio 'run\worker-1.json'
        $start = [Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime().ToString('o')
        [IO.File]::WriteAllText($worker, (ConvertTo-Json -InputObject @{ pid = $PID; startedAt = $start; repository = 'r'; ticket = 'T1' }))
        Assert-Eq (Get-Why 'T1') 'worker' 'live worker'
        Remove-Item -LiteralPath $worker
        $null = New-Item -ItemType Directory -Force -Path $paths.LeasesDir
        $lease = Join-Path $paths.LeasesDir 'T1.json'
        [IO.File]::WriteAllText($lease, '{}')
        Assert-Eq (Get-Why 'T1') 'leased' 'lease'
        Remove-Item -LiteralPath $lease
        Set-PqPreRate -Key 'r:T1' -Failed
        Assert-Eq (Get-Why 'T1') 'failed' 'recent failure'
        Set-PqPreRate -Key 'r:T1' -Hash 'x'
        Assert-Eq (Get-Why 'T1') '' 'a rating clears the failure'
    }

    Test-Case '3 start' {
        $never = { throw 'started' }
        Assert-Eq (Start-PqPreRaterIfNeeded -Registry $registry -Starter { }) 'spawned' 'spawned'
        Set-Queue @()
        Assert-Eq (Start-PqPreRaterIfNeeded -Registry $registry -Starter $never) 'empty' 'empty list'
        Set-Queue @('r:T2', 'r:T1', 'r:T3')
        $null = Set-PqPause
        Assert-Eq (Start-PqPreRaterIfNeeded -Registry $registry -Starter $never) 'paused' 'pause'
        $null = Clear-PqPause
        [IO.File]::WriteAllText((Join-Path $portfolio 'STOP'), '{}')
        Assert-Eq (Start-PqPreRaterIfNeeded -Registry $registry -Starter $never) 'stopped' 'stop'
        Remove-Item -LiteralPath (Join-Path $portfolio 'STOP')
        $hold = Get-PqPath -Kind hold -Agent 'stubagent'
        $null = New-Item -ItemType Directory -Force -Path (Split-Path $hold)
        [IO.File]::WriteAllText($hold, (ConvertTo-Json -InputObject @{ until = [DateTimeOffset]::UtcNow.AddHours(1).ToString('o') }))
        Assert-Eq (Start-PqPreRaterIfNeeded -Registry $registry -Starter $never) 'limit' 'limit hold'
        Remove-Item -LiteralPath $hold
    }

    # Holds a named mutex on another thread for the length of -Body.
    function Invoke-WithHeld([string]$Name, [int]$Milliseconds, [scriptblock]$Body) {
        $ready = [Threading.ManualResetEventSlim]::new($false)
        $done = [Threading.ManualResetEventSlim]::new($false)
        $other = [powershell]::Create()
        try {
            $null = $other.AddScript({ param($name, $ready, $done, $ms) $m = [Threading.Mutex]::new($false, $name); $null = $m.WaitOne(); $ready.Set(); $null = $done.Wait($ms); $m.ReleaseMutex(); $m.Dispose() }).AddArgument($Name).AddArgument($ready).AddArgument($done).AddArgument($Milliseconds)
            $job = $other.BeginInvoke()
            if (-not $ready.Wait(2000)) { throw 'the other thread never took the mutex' }
            & $Body
            $done.Set()
            $null = $other.EndInvoke($job)
        }
        finally { $other.Dispose(); $ready.Dispose(); $done.Dispose() }
    }

    Test-Case '4 one model per ticket' {
        Invoke-WithHeld (Get-PqRatingLockName 'r' 'T1') 250 {
            $info = Get-PqTicketLevelInfo -RepoPath $repo -TicketId 'T1'
            Assert-Eq (Invoke-PqTicketRating -Registry $registry -Info $info -RepoKey 'r' -TicketId 'T1' -Worker 1).ok $false 'the one that waited'
        }
        if ([IO.File]::ReadAllText($s1) -notmatch 'not assessed at capture') { throw 'the worker that waited asked a model' }
        Invoke-WithHeld (Get-PqPreRateMutexName 'prerater') 2000 {
            Assert-Eq (Start-PqPreRaterIfNeeded -Registry $registry -Starter { throw 'started' }) 'running' 'a pre-rater runs'
        }
    }

    Test-Case '5 a stale grade' {
        $line = '**Complexity:** 40 - rated by m (high): x'
        $s = Add-Ticket 'S1' 'Draft' $line
        Set-PqPreRate -Key 'r:S1' -Hash (Get-PqSpecOwnerHash -SpecPath $s)
        Assert-Eq (Get-Why 'S1') 'notDue' 'unchanged'
        [IO.File]::AppendAllText($s, "more`n")
        [IO.File]::SetLastWriteTimeUtc($s, $old)
        $check = Test-PqPreRateTicket $registry 'r' 'S1' (New-PqPreRateContext $registry)
        Assert-Eq $check.ok $true 'changed'
        foreach ($other in '**Complexity:** 40 pinned - rated by m (high): x', '**Complexity:** 60 - escalated from 40 after a failed pass (timeout): x', '**Complexity:** 40 - by hand') {
            $text = [IO.File]::ReadAllText($s) -replace '(?m)^\*\*Complexity:\*\*.*$', $other
            [IO.File]::WriteAllText($s, $text, $utf8)
            [IO.File]::SetLastWriteTimeUtc($s, $old)
            Assert-Eq (Get-Why 'S1') 'notDue' $other
        }
        [IO.File]::WriteAllText($s, ([IO.File]::ReadAllText($s) -replace '(?m)^\*\*Complexity:\*\*.*$', $line), $utf8)
        $info = Get-PqTicketLevelInfo -RepoPath $repo -TicketId 'S1'
        Assert-Eq (Invoke-PqTicketRating -Registry $registry -Info $info -RepoKey 'r' -TicketId 'S1' -StaleHash $check.item.stale).score 25 'rated again'
    }

    Test-Case '6 the process' {
        Set-Queue @('r:T2')
        $full = [ordered]@{ schemaVersion = '1.0'; maxWorkers = 1; pollSeconds = 30
            raters = $registry.raters; agents = @(); agentOrder = @()
            repos = @([ordered]@{ key = 'r'; path = $repo; enabled = $true }) }
        [IO.File]::WriteAllText((Get-PqPath -Kind registry), (ConvertTo-Json -InputObject $full -Depth 6), $utf8)
        $script = Join-Path $harness 'portfolio\pre-rater.ps1'
        Invoke-WithHeld (Get-PqPreRateMutexName 'prerater') 5000 {
            $null = & $script
            Assert-Eq $LASTEXITCODE 0 'the second one exits 0'
        }
        $spec = Join-Path $repo 'PLAN\T2.md'
        if ([IO.File]::ReadAllText($spec) -notmatch 'not assessed at capture') { throw 'the second pre-rater rated' }
        $out = & $script
        Assert-Eq $LASTEXITCODE 0 "exit: $out"
        if ([IO.File]::ReadAllText($spec) -notmatch '25 - rated by m') { throw "T2 not rated: $out" }
        $events = @(Get-ChildItem -LiteralPath (Join-Path $portfolio 'log') -Recurse -File | ForEach-Object { (Read-PqTextShared $_.FullName) -split "`n" } | Where-Object { $_ -match '"ticket\.complexity"' -and $_ -match '"T2"' })
        Assert-Eq $events.Count 1 'one event'
        if ($events[0] -match '"worker":\s*[0-9]') { throw "the event carries a worker: $($events[0])" }
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $priorRoot
    if ($KeepScratch) { Write-Host "scratch: $scratch" }
    else { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
if ($script:failed -gt 0) { Write-Host "$($script:failed) case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'all cases passed' -ForegroundColor Green
