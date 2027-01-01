#requires -Version 7.0
<#
.SYNOPSIS
    The waits of the runner and of an idle worker over `pqtickets serve`, and their way back (CANONR-1539).
.DESCRIPTION
    Takes the program built by pqtickets-serve.tests.ps1 (compiled into temp/pqtickets-suite) and serves a scratch
    portfolio, so a live program is not touched.
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$build = Join-Path $repo 'temp/pqtickets-suite'
$work = Join-Path $build "wait-$PID"
$script:failed = 0
$script:cases = 0
. (Join-Path $repo 'tools/harness/lib/ticket-engine.ps1')

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

function Write-Text([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function Start-Hidden([string]$File, [string[]]$Arguments) {
    $info = [Diagnostics.ProcessStartInfo]::new($File)
    foreach ($a in $Arguments) { $info.ArgumentList.Add($a) }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    return [Diagnostics.Process]::Start($info)
}

# Waits out the changes a write made, so the next case starts from a quiet program.
function Skip-Changes {
    do { $more = Wait-SzaTicketMove -Milliseconds 200 } while ($more)
}

$dll = if ([IO.Directory]::Exists($build)) {
    [IO.Directory]::GetFiles($build, 'pqtickets.dll', 'AllDirectories') | Sort-Object { [IO.File]::GetLastWriteTimeUtc($_) } | Select-Object -Last 1
}
if (-not $dll) { Write-Host 'pqtickets-wait: no built program; run tools/tests/pqtickets-serve.tests.ps1 first' -ForegroundColor Red; exit 2 }

$saved = $env:SZA_PORTFOLIO_ROOT
$savedEngine = $env:SZA_TICKET_ENGINE
$server = $null
$child = $null
$writer = $null
try {
    $portfolio = Join-Path $work 'portfolio'
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:SZA_TICKET_ENGINE = $null
    $alpha = Join-Path $work 'alpha'
    Write-Text "$portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $alpha }) } | ConvertTo-Json -Depth 4)
    $row = '{"id":"S0001","name":"first","status":"In Progress","file":"PLAN/S0001_first.md"}'
    $journal = "$alpha/PLAN/spec-catalog.jsonl"
    $spec = "$alpha/PLAN/S0001_first.md"
    $plan = "# first`n`n- [ ] **Step 1: a**`n"
    Write-Text $journal "$row`n"
    Write-Text $spec $plan
    Assert-That ((Get-SzaTicketProjectKey "$alpha\") -ceq 'alpha' -and (Get-SzaTicketProjectKey "$work/other") -ceq '') 'project key by path'

    # Without the program: $null at once, then no new try for 15 s, and twice as long after each further failure.
    [void][IO.Directory]::CreateDirectory("$portfolio/tickets")
    $since = $null
    Assert-That ($null -eq (Wait-SzaTicketMove -Milliseconds 2000) -and $script:SzaTicketWay -ceq 'files') 'no program: the caller sleeps'
    $left = ($script:SzaTicketRetryAt - [datetime]::UtcNow).TotalSeconds
    Assert-That ($left -gt 10 -and $left -le 15) "the next try is 15 s later: $left"
    Assert-That ([IO.File]::ReadAllText("$portfolio/tickets/fallback.jsonl") -match 'does not answer: no connection in 100 ms') 'the fall-back names its cause'
    for ($i = 0; $i -lt 6; $i++) { $script:SzaTicketRetryAt = [datetime]::MinValue; $null = Wait-SzaTicketMove -Milliseconds 0 }
    $left = ($script:SzaTicketRetryAt - [datetime]::UtcNow).TotalSeconds
    Assert-That ($left -gt 290 -and $left -le 300) "after further failures at most five minutes: $left"

    $server = Start-Hidden 'dotnet' @($dll, 'serve')
    Assert-That ($null -eq (Get-SzaTicketLook -Project alpha -Id S0001)) 'no try before that time'
    for ($i = 0; $i -lt 50 -and $null -eq (Invoke-SzaTicketEngine -Action info); $i++) { Start-Sleep -Milliseconds 100 }
    $script:SzaTicketRetryAt = [datetime]::MinValue

    $look = Get-SzaTicketLook -Project alpha -Id S0001 -Since ([ref]$since)
    Assert-That ($look.status -ceq 'In Progress' -and $look.steps -eq 0 -and $script:SzaTicketWay -ceq 'program' -and $script:SzaTicketRetrySeconds -eq 15) "first look: $($look | ConvertTo-Json -Compress)"

    # A ticked step ends the wait of a pass, in both plan layouts.
    $child = Start-Hidden 'ping.exe' @('-n', '30', '127.0.0.1')
    Write-Text $spec $plan.Replace('[ ]', '[x]')
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $look = Wait-SzaTicketPass -Project alpha -Id S0001 -Process $child -SliceMs 5000 -Since ([ref]$since)
    Assert-That ($look.steps -eq 1 -and $watch.ElapsedMilliseconds -lt 2000) "compact plan step: $($look.steps), $($watch.ElapsedMilliseconds) ms"
    Write-Text "$alpha/PLAN/S0001_first/PHASE_01__a.md" "### Step 01.1 - x`n**Status:** ``[x]`` done`n"
    $look = Wait-SzaTicketPass -Project alpha -Id S0001 -Process $child -SliceMs 5000 -Since ([ref]$since)
    Assert-That ($look.steps -eq 2) "phase file step: $($look.steps)"

    # The slice bounds the wait: the caller's next check (stop file, limit) is never later.
    Start-Sleep -Milliseconds 300
    $null = Get-SzaTicketLook -Project alpha -Id S0001 -TimeoutMs 200 -Since ([ref]$since)
    $watch.Restart()
    $look = Wait-SzaTicketPass -Project alpha -Id S0001 -Process $child -SliceMs 400 -Since ([ref]$since)
    Assert-That ($look -and $watch.ElapsedMilliseconds -ge 350 -and $watch.ElapsedMilliseconds -lt 1500) "slice end: $($watch.ElapsedMilliseconds) ms"

    # A text edit and a move to Draft leave a worker asleep; a move to Verified wakes it.
    Skip-Changes
    Write-Text $spec "# first, being typed`n"
    Assert-That ((Wait-SzaTicketMove -Milliseconds 400) -eq $false) 'text edit does not wake'
    Write-Text $journal ($row.Replace('In Progress', 'Draft') + "`n")
    Assert-That ((Wait-SzaTicketMove -Milliseconds 400) -eq $false) 'move to Draft does not wake'
    $writer = Start-ThreadJob -ArgumentList $journal, $row.Replace('In Progress', 'Verified') {
        param($path, $text)
        Start-Sleep -Milliseconds 300
        [IO.File]::WriteAllText($path, "$text`n")
        [DateTime]::UtcNow.Ticks
    }
    $woke = Wait-SzaTicketMove -Milliseconds 8000
    $at = [DateTime]::UtcNow.Ticks
    $moved = [long]($writer | Receive-Job -Wait)
    Assert-That ($woke -eq $true -and ($at - $moved) / 1e7 -lt 5) "status move wakes: $(($at - $moved) / 1e7) s"

    # Killed in the middle of a pass: the slice is finished on the process, no error.
    $since = $null
    $null = Get-SzaTicketLook -Project alpha -Id S0001 -Since ([ref]$since)
    $server.Kill()
    $null = $server.WaitForExit(3000)
    $watch.Restart()
    $look = Wait-SzaTicketPass -Project alpha -Id S0001 -Process $child -SliceMs 500 -Since ([ref]$since)
    Assert-That ($null -eq $look -and $script:SzaTicketWay -ceq 'files' -and $watch.ElapsedMilliseconds -ge 450) "killed: $($watch.ElapsedMilliseconds) ms"

    $env:SZA_TICKET_ENGINE = 'off'
    $script:SzaTicketRetryAt = [datetime]::MinValue
    Assert-That ($null -eq (Wait-SzaTicketMove -Milliseconds 100) -and $script:SzaTicketWay -ceq 'off') 'off: the caller sleeps'
}
finally {
    Close-SzaTicketEngine
    if ($writer) { $writer | Remove-Job -Force }
    foreach ($p in $child, $server) { if ($p -and -not $p.HasExited) { $p.Kill(); $null = $p.WaitForExit(3000) } }
    $env:SZA_PORTFOLIO_ROOT = $saved
    $env:SZA_TICKET_ENGINE = $savedEngine
    if ([IO.Directory]::Exists($work)) { [IO.Directory]::Delete($work, $true) }
}

if ($script:failed) { Write-Host "pqtickets-wait: $($script:failed) of $($script:cases) cases FAILED" -ForegroundColor Red; exit 1 }
Write-Host "pqtickets-wait: $($script:cases) cases passed" -ForegroundColor Green
exit 0
