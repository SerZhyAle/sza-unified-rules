#requires -Version 7.0
<#
.SYNOPSIS
    New tickets through the resident ticket program: insert.ps1, capture-draft.ps1 and spec-draft.ps1 (CANONR-1547).
.DESCRIPTION
    Parity (default): each case is made the present way and through the program on two copies of a fixture project, and
    every file, the output and the exit code are compared (tools/tests/lib/ticket-write-parity.ps1). The portfolio
    projection is off for the comparison: a plain insert.ps1 rewrites the portfolio queue before it returns, the program
    only asks for it.

    Projection: through the program, with the projection wanted, one request lands in the dirty spool per call and
    nothing is projected before the answer. A stand-in live worker keeps the run from starting a flusher.

    Cases:
      capture - one ticket, one with an attachment named relative to the caller's folder, a batch of five from a
                relative file, -AwaitApproval, a hotfix- slug, a dedup hit on a closed ticket (exit 3), the robot
                filing throttle (exit 4), a project template without {{TEXT}} (exit 2), a preview that stays local
      insert  - a row, the BlockQuestions note rule, a name clash
      draft   - spec-draft.ps1 of a hotfix- ticket
    -Race:  50 captures by the script in one process and 50 through the program in another, at the same time.
    -Speed: 20 captures and 20 inserts asked of the program on a ledger of -Rows rows with a release plan.
    Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $Speed, [switch] $SkipParity, [switch] $Race, [int] $Rows = 800)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\ticket-write-parity.ps1')
$script:failed = 0
$script:cases = 0
$script:projected = @{ SZA_SYNC_MODE = 'async'; SZA_PQ_NO_PROJECTION = ''; SZA_PQ_IN_SYNC = '' }

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

function New-TicketFixture([string]$Root, [int]$Extra = 0) {
    Write-SzaParityText "$Root/.sza-profile.json" '{"paths":{"specArchiveDir":"PLAN"},"probes":{"enabled":false}}'
    $rows = [Collections.Generic.List[string]]::new()
    $today = Get-Date -Format 'yyyy-MM-dd'
    $add = {
        param([string]$Id, [string]$Status, [hashtable]$More = @{}, [string]$Name = '')
        $row = [ordered]@{ id = $Id; name = ($Name ? $Name : "t-$Id"); status = $Status; priority = 50; file = "PLAN/${Id}_t.md"; created = '2026-11-01'; updated = '2026-11-01 10:00' }
        foreach ($k in $More.Keys | Sort-Object) { $row[$k] = $More[$k] }
        $rows.Add(($row | ConvertTo-Json -Compress -Depth 5))
        Write-SzaParityText "$Root/PLAN/${Id}_t.md" "# ${Id}_t`n`n**Status:** $Status`n"
    }
    & $add 'S0001' 'Draft'
    & $add 'S0002' 'Verified' @{} 'closed-symptom'
    # Two tickets a robot pass filed today: one more of that pass is over every per-pass cap.
    & $add 'S0003' 'Draft' @{ created = $today; source = 'robot'; origin = 'S0001'; kind = 'finding' }
    & $add 'S0004' 'Draft' @{ created = $today; source = 'robot'; origin = 'S0001'; kind = 'finding' }
    for ($i = 1; $i -le $Extra; $i++) {
        & $add ('S{0:d4}' -f (1000 + $i)) 'Verified' @{ package = '1'; packageOrder = $i; packageChanged = '26-11-02 10:00'
            title = 'A finished ticket of an older package, with a name as long as a real one has'
            statusNote = 'kept as a filler of the size a real row has, two hundred bytes and more of plain text for it' }
    }
    Write-SzaParityText "$Root/PLAN/spec-catalog.jsonl" (($rows -join "`n") + "`n")
    Write-SzaParityText "$Root/PLAN/spec-catalog-archive.jsonl" "{`"id`":`"S0009`",`"name`":`"old-one`",`"status`":`"Archived`",`"priority`":50,`"file`":`"PLAN/S0009_t.md`",`"created`":`"2026-11-01`",`"updated`":`"2026-11-01 10:00`",`"statusNote`":`"not needed`"}`n"
    Write-SzaParityText "$Root/PLAN/RELEASE_QUEUE.md" (@('# Release Queue', 'current-next-release: 2', '', '1', 'S0001_t   26-11-01 10:00  Draft',
            '2', 'S0003_t   26-11-01 10:00  Draft', 'S0004_t   26-11-01 10:00  Draft', '') -join "`r`n")
    Write-SzaParityText "$Root/in/shot one.txt" "attached bytes`r`n"
    Write-SzaParityText "$Root/in/words.txt" "First line with `"quotes`", a `$dollar and {{ID}}.`r`nВторая строка из файла.`r`n"
    $batch = @(1..5 | ForEach-Object { @{ slug = "batch-$_"; text = "batch item $_`nwith two lines"; priority = 40 + $_; complexity = "$($_)5 - item $_" } })
    Write-SzaParityText "$Root/in/batch.json" (ConvertTo-Json -InputObject $batch -Depth 4)
}

function Set-StandInWorker($State) {
    $started = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
    Write-SzaParityText (Join-Path $State.Portfolio 'run\worker-standin.json') (@{ dirtySpool = $true; pid = $PID; startedAt = $started } | ConvertTo-Json -Compress)
}

function Get-ProgramRows($State) {
    return @([IO.File]::ReadAllLines("$($State.Program)/PLAN/spec-catalog.jsonl") | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json -DateKind String })
}

function Test-New($State, [string]$Name, [string]$Script, [string[]]$Arguments, [int]$Code = 0, [int]$Added = 1,
    [string]$Folder = '', [hashtable]$Variables = @{}, [string]$Way = 'program') {
    $all = @{ SZA_SYNC_MODE = 'async'; SZA_PQ_NO_PROJECTION = '1'; SZA_PQ_IN_SYNC = '' }
    foreach ($key in $Variables.Keys) { $all[$key] = $Variables[$key] }
    $before = @([IO.File]::ReadAllLines("$($State.Template)/PLAN/spec-catalog.jsonl") | Where-Object { $_ }).Count
    $r = Compare-SzaTicketWrite -State $State -Script $Script -Arguments $Arguments -Variables $all -Folder $Folder
    Assert-That ($r.Differences.Count -eq 0) "$Name - parity: $($r.Differences -join '; ')"
    Assert-That ($r.Way -ceq $Way) "$Name - expected the way '$Way', got '$($r.Way)'"
    Assert-That ($r.Code -eq $Code) "$Name - expected exit $Code, got $($r.Code): $($r.Output)"
    $added = @(Get-ProgramRows $State).Count - $before
    Assert-That ($added -eq $Added) "$Name - expected $Added new rows, got $added"
    if ($Added -eq 0) { Assert-That ($r.Untouched) "$Name - a refusal changed a file" }
    return $r
}

# One call through the program with the projection wanted: a request in the spool, nothing projected before the answer.
function Test-Projection($State, [string]$Name, [string]$Script, [string[]]$Arguments) {
    $r = Compare-SzaTicketWrite -State $State -Script $Script -Arguments $Arguments -Variables $script:projected
    Assert-That ($r.Way -ceq 'program' -and $r.Code -eq 0) "$Name - way '$($r.Way)', exit $($r.Code): $($r.Output)"
    Assert-That ($r.Spool.Contains('"needsPortfolio":true')) "$Name - no projection request: '$($r.Spool)'"
    Assert-That (-not $r.Output.Contains('portfolio queue')) "$Name - projected before the answer: $($r.Output)"
}

function Test-Parity($State) {
    $capture = 'spec_catalog/capture-draft.ps1'
    $insert = 'spec_catalog/insert.ps1'

    $r = Test-New $State 'one capture' $capture '-Slug', 'one-ticket', '-Text', "Owner words: `"quoted`", `$x, {{DATE}}.`nВторая строка - ещё слова.", '-Complexity', '4 - small'
    Assert-That ($r.Output -cmatch '(?m)^capture-draft: PLAN/S0010_one-ticket\.md$' -and $r.Output -cmatch '(?m)^S0010$') "one capture - the printed lines: $($r.Output)"
    Test-New $State 'a text file' $capture '-Slug', 'from-file', '-TextFile', 'words.txt' -Folder 'in' | Out-Null
    Test-New $State 'an attachment' $capture '-Slug', 'with-file', '-Text', 'see the file', '-Attach', 'shot one.txt' -Folder 'in' | Out-Null
    Assert-That ([IO.File]::Exists("$($State.Program)/PLAN/S0010_with-file/attachments/01__shot one.txt")) 'the attachment is not copied'
    $r = Test-New $State 'a batch of five' $capture '-BatchFile', 'in/batch.json' -Added 5
    $ids = @(Get-ProgramRows $State | Where-Object { $_.name -like 'batch-*' } | ForEach-Object id) -join ','
    Assert-That ($ids -ceq 'S0010,S0011,S0012,S0013,S0014') "the batch ids are $ids"
    Test-New $State 'await approval' $capture '-Slug', 'to-approve', '-Text', 'a product change', '-AwaitApproval', '-ApprovalSummary', 'Add the thing' | Out-Null
    Test-New $State 'hotfix slug' $capture '-Slug', 'hotfix-crash', '-Text', 'it crashes', '-Priority', '95' | Out-Null
    Test-New $State 'dedup open hit' $capture '-Slug', 'another', '-Text', 'words', '-DedupQuery', 't-S0001' | Out-Null
    Test-New $State 'dedup closed hit' $capture '-Slug', 'again', '-Text', 'words', '-DedupQuery', 'closed-symptom' -Code 3 -Added 0 | Out-Null
    Test-New $State 'robot throttle' $capture '-Slug', 'one-more', '-Text', 'words' -Code 4 -Added 0 -Variables @{ SZA_TICKET_SOURCE = 'robot'; SZA_PASS_TICKET = 'S0001' } | Out-Null
    Test-New $State 'robot batch throttle' $capture '-BatchFile', 'in/batch.json' -Code 4 -Added 0 -Variables @{ SZA_TICKET_SOURCE = 'robot'; SZA_PASS_TICKET = 'S0001' } | Out-Null
    Test-New $State 'preview' $capture '-Slug', 'shown', '-Text', 'words', '-WhatIf' -Added 0 -Way '' | Out-Null

    Test-New $State 'insert' $insert '-Name', 'bare-row', '-Slug', 'bare-row', '-Priority', '30' | Out-Null
    Test-New $State 'insert robot critical' $insert '-Name', 'critical', '-Slug', 'critical', '-CriticalDefect', 'build-break' -Variables @{ SZA_TICKET_SOURCE = 'robot'; SZA_PASS_TICKET = 'S0001' } | Out-Null
    Test-New $State 'insert without a note' $insert '-Name', 'ask', '-Slug', 'ask', '-Status', 'BlockQuestions' -Code 1 -Added 0 | Out-Null
    Test-New $State 'insert name clash' $insert '-Name', 't-S0001', '-Slug', 'clash' -Code 1 -Added 0 | Out-Null

    $r = Test-New $State 'spec-draft hotfix' 'portfolio/spec-draft.ps1' '-Project', '.', '-Slug', 'hotfix-draft', '-TextFile', 'in/words.txt', '-NoPin'
    Assert-That (@(Get-ProgramRows $State | Where-Object { $_.name -ceq 'hotfix-draft' -and $_.priority -eq 95 }).Count -eq 1) "spec-draft hotfix - no row with priority 95: $($r.Output)"

    Test-Projection $State 'projection of a capture' $capture '-Slug', 'asked', '-Text', 'words'
    Test-Projection $State 'projection of a batch' $capture '-BatchFile', 'in/batch.json'
    Test-Projection $State 'projection of an insert' $insert '-Name', 'asked-row', '-Slug', 'asked-row'

    [IO.Directory]::Delete($State.Template, $true)
    New-TicketFixture $State.Template
    Write-SzaParityText "$($State.Template)/PLAN/TICKET_TEMPLATE.md" "# {{ID}}_{{SLUG}}`n`n**Status:** Draft`n"
    Test-New $State 'a template without TEXT' $capture '-Slug', 'lost', '-Text', 'words' -Code 2 -Added 0 | Out-Null
}

function Test-Race($State) {
    Copy-SzaParityTree $State.Template $State.Program
    $runner = Join-Path $State.Work 'race.ps1'
    Write-SzaParityText $runner @'
param($Capture, $Prefix, $Go)
while (-not [IO.File]::Exists($Go)) { Start-Sleep -Milliseconds 20 }
foreach ($i in 1..50) {
    $out = @(& $Capture -Slug "$Prefix-$i" -Text "race $Prefix $i" *>&1)
    [Console]::WriteLine("$LASTEXITCODE $([datetime]::UtcNow.Ticks) $($out[-1])")
}
'@
    # The warm process is started before the race, so both sides run from the first capture.
    $warm = Invoke-SzaParityRun $State $State.Program 'spec_catalog/capture-draft.ps1' @('-Slug', 'warm-up', '-Text', 'x') @{}
    Assert-That ($warm.Code -eq 0) "race - the first capture failed: $($warm.Out) $($warm.Err)"
    $go = Join-Path $State.Work 'go'
    $trace = Join-Path $State.Work 'race-trace.txt'
    $runs = foreach ($side in 'script', 'program') {
        $info = [Diagnostics.ProcessStartInfo]::new('pwsh')
        foreach ($a in '-NoProfile', '-NonInteractive', '-File', $runner, (Join-Path $script:SzaParityHarness 'spec_catalog\capture-draft.ps1'), "race-$side", $go) { $info.ArgumentList.Add($a) }
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.WorkingDirectory = $State.Program
        $info.Environment['SZA_PROJECT_ROOT'] = $State.Program
        if ($side -eq 'script') { $info.Environment['SZA_TICKET_ENGINE'] = 'off' }
        else { $info.Environment['SZA_TICKET_PROGRAM_TRACE'] = $trace }
        $process = [Diagnostics.Process]::Start($info)
        @{ Process = $process; Out = $process.StandardOutput.ReadToEndAsync() }
    }
    Start-Sleep -Milliseconds 1500
    Write-SzaParityText $go 'go'
    $spans = foreach ($run in $runs) {
        Assert-That ($run.Process.WaitForExit(600000)) 'race - a side did not end in 10 minutes'
        $lines = @($run.Out.Result -split "`r?`n" | Where-Object { $_ })
        Assert-That ($lines.Count -eq 50 -and @($lines | Where-Object { $_ -notmatch '^0 ' }).Count -eq 0) "race - a side lost captures: $($lines.Count) lines, $(@($lines | Where-Object { $_ -notmatch '^0 ' }) -join ' | ')"
        $ticks = @($lines | ForEach-Object { [long]($_ -split ' ')[1] })
        , @($ticks[0], $ticks[-1])
    }
    Assert-That ($spans[0][0] -lt $spans[1][1] -and $spans[1][0] -lt $spans[0][1]) 'race - the two sides did not overlap'
    $asked = @([IO.File]::ReadAllLines($trace) | Where-Object { $_ -ceq 'program' }).Count
    Assert-That ($asked -eq 50) "race - $asked of 50 captures went through the program"
    $rows = @(Get-ProgramRows $State | Where-Object { $_.name -like 'race-*' })
    $distinct = @($rows | ForEach-Object id | Sort-Object -Unique).Count
    Assert-That ($rows.Count -eq 100 -and $distinct -eq 100) "race - $($rows.Count) rows with $distinct different ids"
    $files = @($rows | Where-Object { [IO.File]::Exists("$($State.Program)/$($_.file)") }).Count
    Assert-That ($files -eq 100) "race - $files of 100 ticket files exist"
    Write-Host "race: $($rows.Count) rows, $distinct different ids, $asked through the program"
}

function Test-Speed($State) {
    Copy-SzaParityTree $State.Template $State.Program
    [IO.Directory]::Delete($State.Template, $true)
    New-TicketFixture $State.Template $Rows
    Copy-SzaParityTree $State.Template $State.Program
    $variables = @{}
    foreach ($entry in [Environment]::GetEnvironmentVariables().GetEnumerator()) { $variables[[string]$entry.Key] = [string]$entry.Value }
    foreach ($name in $script:projected.Keys) { $variables[$name] = $script:projected[$name] }
    $ask = {
        param([string]$Action, [hashtable]$Change)
        Invoke-SzaTicketEngine -Action $Action -TimeoutMs 120000 -Arguments @{
            project = 'alpha'; root = $State.Program; harness = $script:SzaParityHarness; params = $Change; env = $variables
            cwd = $State.Program; processCwd = $State.Program
        }
    }
    $median = { param($Values) $s = @($Values | Sort-Object); [int](($s[[int][Math]::Floor(($s.Count - 1) / 2)] + $s[[int][Math]::Ceiling(($s.Count - 1) / 2)]) / 2) }
    # The first call starts the warm process; it is reported apart.
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $first = & $ask 'capture' @{ Slug = 'first-call'; Text = 'x' }
    $cold = $clock.ElapsedMilliseconds
    Assert-That ($first.supported -and $first.exit -eq 0) "speed - the first capture: $($first | ConvertTo-Json -Depth 5 -Compress)"
    foreach ($action in 'capture', 'insert') {
        $times = foreach ($i in 1..20) {
            $change = $action -eq 'capture' ? @{ Slug = "speed-$i"; Text = "speed $i"; DedupQuery = "no-such-$i" } : @{ Name = "row-$i"; Slug = "row-$i" }
            $clock.Restart()
            $answer = & $ask $action $change
            $clock.ElapsedMilliseconds
            if (-not $answer.supported -or $answer.exit -ne 0) { throw "speed $action $i not made: $($answer | ConvertTo-Json -Depth 5 -Compress)" }
        }
        $m = & $median $times
        Write-Host ("speed: {0}, ledger of {1} rows - median {2} ms over 20 requests (min {3}, max {4}); first call {5} ms" -f `
                $action, ($Rows + 4), $m, ($times | Measure-Object -Minimum).Minimum, ($times | Measure-Object -Maximum).Maximum, $cold)
        Assert-That ($m -lt 1000) "median of $action $m ms is not under 1000 ms"
    }
    Close-SzaTicketEngine
    # What a caller sees: the script itself, asking the program, from a running PowerShell.
    $saved = @{}
    foreach ($name in $script:projected.Keys) { $saved[$name] = [Environment]::GetEnvironmentVariable($name); [Environment]::SetEnvironmentVariable($name, $script:projected[$name]) }
    $env:SZA_PROJECT_ROOT = $State.Program
    try {
        $times = foreach ($i in 1..20) {
            $clock.Restart()
            $null = @(& (Join-Path $script:SzaParityHarness 'spec_catalog\capture-draft.ps1') -Slug "caller-$i" -Text "caller $i" *>&1)
            $clock.ElapsedMilliseconds
            if ($LASTEXITCODE -ne 0) { throw "caller capture $i failed with $LASTEXITCODE" }
        }
    }
    finally {
        foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        $env:SZA_PROJECT_ROOT = $null
    }
    $m = & $median $times
    Write-Host ("speed: capture-draft.ps1 called from a running PowerShell - median {0} ms over 20 calls (min {1}, max {2})" -f `
            $m, ($times | Measure-Object -Minimum).Minimum, ($times | Measure-Object -Maximum).Maximum)
    Assert-That ($m -lt 1000) "median of a call of capture-draft.ps1 $m ms is not under 1000 ms"
    . (Join-Path $script:SzaParityHarness 'spec_catalog\_sync-dirty.ps1')
    for ($i = 0; $i -lt 600 -and (Test-SzaFlusherMutexHeld -PortfolioRoot $State.Portfolio); $i++) { Start-Sleep -Milliseconds 100 }
}

# A robot pass that runs this suite has these set; the cases set their own.
$inherited = @{}
foreach ($name in 'SZA_PASS_TICKET', 'SZA_ROBOT_THROTTLE_GUARD', 'SZA_PQ_SCRIPT', 'SZA_TICKET_LANES') {
    $inherited[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $null)
}
$template = Join-Path ([IO.Path]::GetTempPath()) ('ticket-new-template-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$state = $null
try {
    New-TicketFixture $template
    $state = Start-SzaParity -Template $template
    Set-StandInWorker $state
    if (-not $SkipParity) { Test-Parity $state }
    if ($Race) {
        [IO.Directory]::Delete($state.Template, $true)
        New-TicketFixture $state.Template
        Test-Race $state
    }
    if ($Speed) { Test-Speed $state }
}
finally {
    if ($state) { Stop-SzaParity $state }
    foreach ($name in $inherited.Keys) { [Environment]::SetEnvironmentVariable($name, $inherited[$name]) }
    if ([IO.Directory]::Exists($template)) { [IO.Directory]::Delete($template, $true) }
}
Write-Host "pqtickets-write-new: $($script:cases - $script:failed) / $($script:cases) passed"
exit ([int]($script:failed -gt 0))
