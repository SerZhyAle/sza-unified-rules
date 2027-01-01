#requires -Version 7.0
<#
.SYNOPSIS
    A status change through the resident ticket program (CANONR-1544): parity with update.ps1, speed, two writers.
.DESCRIPTION
    Parity (default): each case is made the present way and through the program on two copies of a fixture project, and
    every file, the output and the exit code are compared (tools/tests/lib/ticket-write-parity.ps1).
    -Speed: 20 supported status changes asked of the program, on a small ledger and on one of -Rows rows, once with a
    move that has no checks and once with one into a gated status.
    -Race: 50 changes by the script in one process and 50 through the program at once; none may be lost.
    Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $Speed, [switch] $Race, [switch] $SkipParity, [int] $Rows = 800)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\ticket-write-parity.ps1')
$script:failed = 0
$script:cases = 0

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

# The fixture project: the specs stay where they are when a ticket closes (both folders are one), no probes, no
# release queue - so every effect of the covered change is on the ledger row and the spec header.
function New-WriteFixture([string]$Root, [int]$Extra = 0) {
    Write-SzaParityText "$Root/.sza-profile.json" '{"paths":{"specArchiveDir":"PLAN"},"probes":{"enabled":false}}'
    $spec = {
        param($Id, $Status, $Grade, $Note, $Audit)
        $head = "# ${Id}_t`n`n**Status:** $Status`n"
        if ($Note) { $head += "**Status note:** $Note`n" }
        $body = "**Complexity:** $Grade - fixture`n`n## 3. Approach`n`n### 3.3 Owner inputs (Approval gate)`n`n- **Related tickets:** none`n`n**Device check:** open the program and look.`n"
        if ($Audit) { $body += "`n## Last Audit`n`n- ``pwsh -NoProfile -File check.ps1`` - exit 0`n- RELEASE: none`n" }
        Write-SzaParityText "$Root/PLAN/${Id}_t.md" ($head + $body)
    }
    $rows = [Collections.Generic.List[string]]::new()
    $add = {
        param($Id, $Status, [hashtable]$More = @{}, $Grade = 10, $Audit = $true)
        $row = [ordered]@{ id = $Id; name = "t-$Id"; status = $Status; priority = 50; file = "PLAN/${Id}_t.md"; created = '2026-11-01'; updated = '2026-11-01 10:00' }
        foreach ($k in $More.Keys | Sort-Object) { $row[$k] = $More[$k] }
        $rows.Add(($row | ConvertTo-Json -Compress -Depth 5))
        & $spec $Id $Status $Grade $More['statusNote'] $Audit
    }
    & $add 'S0001' 'Draft'
    & $add 'S0002' 'Approved'
    & $add 'S0003' 'Tactical'
    & $add 'S0004' 'In Progress'
    & $add 'S0005' 'Implemented'
    & $add 'S0006' 'BlockExternal' @{ statusNote = 'the vendor has not released 2.0' }
    & $add 'S0007' 'In Progress' @{ formerIds = @('S0900'); zzz = [ordered]@{ kept = 'yes'; list = @(1, 2) } }
    & $add 'S0008' 'Draft' @{} 60 $false
    for ($i = 1; $i -le $Extra; $i++) { & $add ('S{0:d4}' -f (1000 + $i)) 'Approved' }
    Write-SzaParityText "$Root/PLAN/spec-catalog.jsonl" (($rows -join "`n") + "`n")
    Write-SzaParityText "$Root/PLAN/spec-catalog-archive.jsonl" ''
}

function Test-Parity($State) {
    function Test-Change([string]$Name, [string[]]$Arguments, [string]$Way = 'program', [int]$Code = 0, [switch]$Untouched, [hashtable]$Variables = @{}) {
        $r = Compare-SzaTicketWrite -State $State -Arguments $Arguments -Variables $Variables
        Assert-That ($r.Differences.Count -eq 0) "$Name - parity: $($r.Differences -join '; ')"
        Assert-That ($r.Way -ceq $Way) "$Name - expected the way '$Way', got '$($r.Way)'"
        Assert-That ($r.Code -eq $Code) "$Name - expected exit $Code, got $($r.Code): $($r.Output)"
        if ($Untouched) { Assert-That $r.Untouched "$Name - a file changed" }
    }

    # The thirteen statuses as a target, each from a usual source.
    Test-Change 'Draft' '-Id', 'S0002', '-Status', 'Draft'
    Test-Change 'Approved' '-Id', 'S0001', '-Status', 'Approved'
    Test-Change 'Tactical' '-Id', 'S0002', '-Status', 'Tactical'
    Test-Change 'In Progress' '-Id', 'S0003', '-Status', 'In Progress'
    Test-Change 'Implemented' '-Id', 'S0004', '-Status', 'Implemented'
    Test-Change 'Verified' '-Id', 'S0005', '-Status', 'Verified'
    Test-Change 'Partial' '-Id', 'S0004', '-Status', 'Partial', '-StatusNote', 'half is done'
    Test-Change 'Broken' '-Id', 'S0004', '-Status', 'Broken'
    Test-Change 'BlockByOtherTask' '-Id', 'S0004', '-Status', 'BlockByOtherTask', '-StatusNote', 'Blocker: S0001'
    Test-Change 'BlockNeedUserTest' '-Id', 'S0004', '-Status', 'BlockNeedUserTest', '-StatusNote', 'look at the window'
    Test-Change 'BlockQuestions' '-Id', 'S0004', '-Status', 'BlockQuestions', '-StatusNote', 'Q: which one?'
    Test-Change 'BlockExternal' '-Id', 'S0004', '-Status', 'BlockExternal', '-StatusNote', 'the vendor has not released 2.0'
    Test-Change 'Archived' '-Id', 'S0004', '-Status', 'Archived', '-StatusNote', 'not needed: fixture'

    Test-Change 'refused' '-Id', 'S0008', '-Status', 'Implemented' -Code 1 -Untouched
    Test-Change 'check passes' '-Id', 'S0004', '-Status', 'Implemented', '-Check' -Untouched
    Test-Change 'check refuses' '-Id', 'S0008', '-Status', 'Implemented', '-Check' -Code 1 -Untouched
    Test-Change 'expected status' '-Id', 'S0004', '-Status', 'Partial', '-ExpectedStatus', 'Draft' -Code 1 -Untouched
    Test-Change 'former id' '-Id', 'S0900', '-Status', 'Partial'
    Test-Change 'note cleared' '-Id', 'S0006', '-Status', 'In Progress'
    Test-Change 'unknown field, priority and title' '-Id', 'S0007', '-Priority', '70', '-Title', 'A short name'
    Test-Change 'name' '-Id', 'S0007', '-Name', 'another-name'
    Test-Change 'unknown id' '-Id', 'S0999', '-Status', 'Partial' -Code 1 -Untouched
    Test-Change 'projection' '-Id', 'S0004', '-Status', 'Partial' 'fallback projection' -Variables @{ SZA_PQ_NO_PROJECTION = '' ; SZA_PQ_IN_SYNC = '' ; SZA_SKIP_RELEASE_QUEUE = '' }
}

# CANONR-1525: a request that was taken and never answered. A stand-in on the program's pipe takes one request and
# closes, or answers with an error. A change that cannot be told from a failure on a second run is reported, not repeated.
function Test-LostAnswer($State) {
    function Invoke-Lost([string]$Code, [string]$Script, [string[]]$Arguments) {
        Copy-SzaParityTree $State.Template $State.Program
        $trace = Join-Path $State.Work 'lost.txt'
        [IO.File]::Delete($trace)
        $pipe = [IO.Pipes.NamedPipeServerStream]::new((Get-SzaTicketPipeName), [IO.Pipes.PipeDirection]::InOut, 1, [IO.Pipes.PipeTransmissionMode]::Byte,
            ([IO.Pipes.PipeOptions]::Asynchronous -bor [IO.Pipes.PipeOptions]::CurrentUserOnly))
        $job = Start-ThreadJob {
            $pipe = $using:pipe
            $pipe.WaitForConnection()
            $null = [IO.StreamReader]::new($pipe).ReadLine()
            if ($using:Code) {
                $pipe.Write([Text.Encoding]::UTF8.GetBytes('{"v":1,"id":1,"ok":false,"error":{"code":"' + $using:Code + '","message":"stand-in"}}' + "`n"))
                $pipe.WaitForPipeDrain()
            }
            $pipe.Dispose()
        }
        try { $run = Invoke-SzaParityRun $State $State.Program $Script $Arguments @{ SZA_TICKET_PROGRAM_TRACE = $trace } }
        finally { $pipe.Dispose(); $null = $job | Wait-Job -Timeout 5 | Remove-Job -Force }
        $rows = [IO.File]::ReadAllText("$($State.Program)/PLAN/spec-catalog.jsonl")
        return @{ Code = $run.Code; Text = $run.Out + $run.Err; Rows = $rows; Way = [IO.File]::Exists($trace) ? [IO.File]::ReadAllText($trace).Trim() : '' }
    }
    $log = Join-Path $State.Portfolio 'tickets/fallback.jsonl'
    [IO.File]::Delete($log)
    foreach ($code in '', 'host') {
        $r = Invoke-Lost $code 'spec_catalog/insert.ps1' @('-Name', 'made-once', '-Slug', 'made-once')
        Assert-That ($r.Code -eq 1 -and $r.Way -ceq 'lost answer' -and $r.Text -match 'may be made already' -and $r.Rows -notmatch 'made-once') "a lost answer ('$code') to insert is reported: $($r.Code) '$($r.Way)' $($r.Text)"
    }
    $r = Invoke-Lost '' 'spec_catalog/update.ps1' @('-Id', 'S0004', '-Status', 'Partial', '-ExpectedStatus', 'In Progress')
    Assert-That ($r.Code -eq 1 -and $r.Way -ceq 'lost answer') "a lost answer to a guarded change is reported: $($r.Code) '$($r.Way)'"
    $r = Invoke-Lost '' 'spec_catalog/update.ps1' @('-Id', 'S0004', '-Status', 'Partial')
    Assert-That ($r.Code -eq 0 -and $r.Way -ceq 'fallback no-answer' -and $r.Rows -match '"S0004"[^\n]*"Partial"') "a lost answer to a plain change is made here: $($r.Code) '$($r.Way)' $($r.Text)"
    $r = Invoke-Lost 'host-start' 'spec_catalog/insert.ps1' @('-Name', 'made-here', '-Slug', 'made-here')
    Assert-That ($r.Code -eq 0 -and $r.Way -ceq 'fallback no-answer' -and $r.Rows -match 'made-here') "a warm process that did not start leaves insert to the script: $($r.Code) '$($r.Way)' $($r.Text)"
    Assert-That ([IO.File]::Exists($log) -and @([IO.File]::ReadAllLines($log)).Count -eq 5) 'every lost answer leaves one line in fallback.jsonl'
}

function Test-Fallbacks($State) {
    # The release plan, the archive and the projection request have their own cases in pqtickets-write-plan.tests.ps1,
    # the home move and the block links in pqtickets-write-links.tests.ps1.

    # The program stopped, and a project on `files`: the script runs its own code and nothing is asked.
    $null = & dotnet $State.Dll mode --write files --project alpha
    $r = Compare-SzaTicketWrite -State $State -Arguments '-Id', 'S0004', '-Status', 'Partial'
    Assert-That ($r.Way -ceq '' -and $r.Differences.Count -eq 0) "mode files asks nothing: '$($r.Way)'"
    $null = & dotnet $State.Dll mode --write program --project alpha
    Stop-SzaParityServer $State
    $r = Compare-SzaTicketWrite -State $State -Arguments '-Id', 'S0004', '-Status', 'Partial'
    Assert-That ($r.Way -ceq 'fallback no-answer' -and $r.Differences.Count -eq 0) "a stopped program falls back: '$($r.Way)'"
    Test-LostAnswer $State
    $State.Server = Start-SzaParityServer $State
}

# One change asked of the program directly, with this process as the caller.
function Invoke-ProgramChange($State, [hashtable]$Change) {
    $variables = @{}
    foreach ($entry in [Environment]::GetEnvironmentVariables().GetEnumerator()) { $variables[[string]$entry.Key] = [string]$entry.Value }
    Invoke-SzaTicketEngine -Action update -TimeoutMs 120000 -Arguments @{
        project = 'alpha'; root = $State.Program; harness = $script:SzaParityHarness; params = $Change; env = $variables
    }
}

function Test-Speed($State) {
    $series = @(
        @{ Extra = 0; Id = 'S0002'; There = 'Approved'; Back = 'Tactical' }
        @{ Extra = $Rows; Id = 'S0002'; There = 'Approved'; Back = 'Tactical' }
        @{ Extra = $Rows; Id = 'S0004'; There = 'Implemented'; Back = 'In Progress' }
    )
    foreach ($s in $series) {
        $extra = $s.Extra
        Stop-SzaParityServer $State
        if ([IO.Directory]::Exists($State.Template)) { [IO.Directory]::Delete($State.Template, $true) }
        New-WriteFixture $State.Template $extra
        Copy-SzaParityTree $State.Template $State.Program
        $State.Server = Start-SzaParityServer $State
        $timings = Join-Path $State.Work "speed-$extra.jsonl"
        $env:SZA_CMD_TIMINGS_PATH = $timings
        # The first call starts the warm process; it is reported apart.
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $first = Invoke-ProgramChange $State @{ Id = $s.Id; Status = $s.Back }
        $cold = $clock.ElapsedMilliseconds
        [IO.File]::Delete($timings)
        $times = foreach ($i in 1..20) {
            $clock.Restart()
            $answer = Invoke-ProgramChange $State @{ Id = $s.Id; Status = $(if ($i % 2) { $s.There } else { $s.Back }) }
            $clock.ElapsedMilliseconds
            if (-not $answer.supported -or $answer.exit -ne 0) { throw "speed change $i not made: $($answer | ConvertTo-Json -Depth 5 -Compress)" }
        }
        Close-SzaTicketEngine
        $env:SZA_CMD_TIMINGS_PATH = $null
        $sorted = @($times | Sort-Object)
        $median = [int](($sorted[9] + $sorted[10]) / 2)
        $gates = @([IO.File]::ReadAllLines($timings) | ForEach-Object { [int]($_ | ConvertFrom-Json).phases.gates } | Sort-Object)
        $gate = [int](($gates[9] + $gates[10]) / 2)
        Write-Host ("speed: {0} <-> {1}, ledger of {2} rows - median {3} ms over 20 changes (min {4}, max {5}); checks median {6} ms; first call {7} ms" -f `
            $s.Back, $s.There, (8 + $extra), $median, $sorted[0], $sorted[-1], $gate, $cold)
        Assert-That ($first.supported) 'the first change is supported'
        if ($extra -eq 0) { Assert-That ($median -lt 700) "median $median ms is not under 700 ms" }
    }
}

function Test-Race($State) {
    Stop-SzaParityServer $State
    if ([IO.Directory]::Exists($State.Template)) { [IO.Directory]::Delete($State.Template, $true) }
    New-WriteFixture $State.Template 100
    Copy-SzaParityTree $State.Template $State.Program
    $State.Server = Start-SzaParityServer $State
    $script = Join-Path $State.Work 'writer.ps1'
    Write-SzaParityText $script @'
param($Update, $Go)
$failed = 0
[IO.File]::WriteAllText("$Go.ready", '')
while (-not [IO.File]::Exists($Go)) { Start-Sleep -Milliseconds 20 }
foreach ($i in 1..50) {
    & $Update -Id ('S{0:d4}' -f (1000 + $i)) -Priority 77 | Out-Null
    if ($LASTEXITCODE -ne 0) { $failed++ }
}
exit $failed
'@
    $go = Join-Path $State.Work 'go'
    $info = [Diagnostics.ProcessStartInfo]::new('pwsh')
    foreach ($a in '-NoProfile', '-File', $script, (Join-Path $script:SzaParityHarness 'spec_catalog\update.ps1'), $go) { $info.ArgumentList.Add($a) }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.Environment['SZA_PROJECT_ROOT'] = $State.Program
    $info.Environment['SZA_TICKET_ENGINE'] = 'off'
    $writer = [Diagnostics.Process]::Start($info)
    # One refused change first: the warm process must hold no lock after it.
    $refused = Invoke-ProgramChange $State @{ Id = 'S0008'; Status = 'Implemented' }
    Assert-That ($refused.supported -and $refused.exit -eq 1) 'a refused change is answered with exit 1'
    while (-not [IO.File]::Exists("$go.ready")) { Start-Sleep -Milliseconds 20 }
    [IO.File]::WriteAllText($go, '')
    $lost = 0
    $overlap = 0
    foreach ($i in 51..100) {
        $answer = Invoke-ProgramChange $State @{ Id = ('S{0:d4}' -f (1000 + $i)); Priority = 88 }
        if (-not $answer.supported -or $answer.exit -ne 0) { $lost++ }
        if (-not $writer.HasExited) { $overlap++ }
    }
    Close-SzaTicketEngine
    Assert-That ($writer.WaitForExit(300000)) 'the script writer ends'
    Assert-That ($writer.ExitCode -eq 0) "the script writer had $($writer.ExitCode) failures"
    Assert-That ($lost -eq 0) "$lost changes through the program failed"
    Assert-That ($overlap -gt 0) 'the two writers ran at the same time'
    $byId = @{}
    foreach ($line in [IO.File]::ReadAllLines("$($State.Program)/PLAN/spec-catalog.jsonl")) { if ($line) { $row = $line | ConvertFrom-Json; $byId[$row.id] = $row.priority } }
    $missing = @(1..100 | Where-Object { $byId['S{0:d4}' -f (1000 + $_)] -ne $(if ($_ -le 50) { 77 } else { 88 }) })
    Assert-That ($missing.Count -eq 0) "$($missing.Count) of 100 changes are lost"
    Write-Host "race: 50 + 50 changes, $overlap program changes made while the script writer ran, $($missing.Count) lost"
}

$template = Join-Path ([IO.Path]::GetTempPath()) ('ticket-write-template-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$state = $null
try {
    New-WriteFixture $template
    $state = Start-SzaParity -Template $template
    if (-not $SkipParity) {
        Test-Parity $state
        Test-Fallbacks $state
    }
    if ($Speed) { Test-Speed $state }
    if ($Race) { Test-Race $state }
}
finally {
    if ($state) { Stop-SzaParity $state }
    if ([IO.Directory]::Exists($template)) { [IO.Directory]::Delete($template, $true) }
}
Write-Host "pqtickets-write: $($script:cases - $script:failed) / $($script:cases) passed"
exit ([int]($script:failed -gt 0))
