#requires -Version 7.0
<#
.SYNOPSIS
    The release plan and the projection request of a status change through the resident ticket program (CANONR-1545).
.DESCRIPTION
    Parity (default): each case is made the present way and through the program on two copies of a fixture project, in
    async mode with the projection wanted, and every file, the output, the exit code and the dirty spool entry are
    compared (tools/tests/lib/ticket-write-parity.ps1). A stand-in live worker keeps both ways from starting a flusher.

    Cases:
      plan      - a change inside a package, a queued row, entry into and exit from a closing status, a reopened
                  ticket, an archive move and its way back (with and without package fields), entry into
                  BlockByOtherTask with a split part, a pending local repair
      old files - the fixture of release-plan-ledger.tests.ps1: the hand-kept ready and done files are read once
      no plan   - a project without a release plan file, twice over one warm process
      flusher   - with no live worker both ways leave a flusher running, and the one the warm process starts gets the
                  caller's environment, not the two values that process sets for its own run
    -Speed: 20 status changes across the closing boundary on a ledger of -Rows rows with a release plan and the
    projection request, asked of the program, with and without a live worker.
    Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $Speed, [switch] $SkipParity, [int] $Rows = 800)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\ticket-write-parity.ps1')
$script:failed = 0
$script:cases = 0
$script:projected = @{ SZA_SYNC_MODE = 'async'; SZA_PQ_NO_PROJECTION = ''; SZA_PQ_IN_SYNC = '' }

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

function Add-FixtureTicket($Rows, [string]$Root, [string]$Id, [string]$Status, [hashtable]$More = @{}, [string]$Body = '') {
    $name = "${Id}_t"
    $row = [ordered]@{ id = $Id; name = "t-$Id"; status = $Status; priority = 50; file = "PLAN/$name.md"; created = '2026-11-01'; updated = '2026-11-01 10:00' }
    foreach ($k in $More.Keys | Sort-Object) { $row[$k] = $More[$k] }
    $Rows.Add(($row | ConvertTo-Json -Compress -Depth 5))
    $audit = "`n## Last Audit`n`n- ``pwsh -NoProfile -File check.ps1`` - exit 0`n- RELEASE: none`n"
    Write-SzaParityText "$Root/PLAN/$name.md" ("# $name`n`n**Status:** $Status`n**Complexity:** 10 - fixture`n`n**Device check:** open the program and look.`n$Body$audit")
}

function Get-PackageRow([string]$Package, [int]$Order) {
    return @{ package = $Package; packageOrder = $Order; packageChanged = '26-11-02 10:00' }
}

# The specs stay where they are when a ticket closes (both folders are one): the home move is another ticket's.
function New-PlanFixture([string]$Root, [int]$Extra = 0, [switch]$NoQueue) {
    Write-SzaParityText "$Root/.sza-profile.json" '{"paths":{"specArchiveDir":"PLAN"},"probes":{"enabled":false}}'
    $rows = [Collections.Generic.List[string]]::new()
    $archive = [Collections.Generic.List[string]]::new()
    Add-FixtureTicket $rows $Root 'S0001' 'Draft'
    Add-FixtureTicket $rows $Root 'S0002' 'Approved' @{} "`n## Blocked tickets`n`n- Blocks: S0001 | since: 2026-11-01`n"
    Add-FixtureTicket $rows $Root 'S0003' 'Tactical'
    Add-FixtureTicket $rows $Root 'S0004' 'In Progress'
    $first = Get-PackageRow '1' 1
    $first.packageNotes = @('# first wave')
    Add-FixtureTicket $rows $Root 'S0005' 'Implemented' $first
    Add-FixtureTicket $rows $Root 'S0006' 'Verified' (Get-PackageRow '1' 2)
    Add-FixtureTicket $rows $Root 'S0007' 'Implemented' (Get-PackageRow '2' 3)
    Add-FixtureTicket $rows $Root 'S0008' 'Draft' @{ origin = 'S0004'; kind = 'finding' }
    Add-FixtureTicket $archive $Root 'S0009' 'Archived' ((Get-PackageRow '1' 1) + @{ statusNote = 'shipped'; shipments = @([ordered]@{ release = '1'; block = 1; order = 1; title = '## release 1 - v1.0.0 - 2026-10-01'; version = '1.0.0'; date = '2026-10-01'; changed = '26-10-01 09:00'; status = 'Verified' }) })
    Add-FixtureTicket $archive $Root 'S0010' 'Archived' @{ statusNote = 'not needed' }
    # Finished rows of older packages, as long as a real ledger's.
    for ($i = 1; $i -le $Extra; $i++) {
        $more = Get-PackageRow ([string](1 + [Math]::Floor($i / 200))) (3 + $i)
        $more.title = 'A finished ticket of an older package, with a name as long as a real one has'
        $more.statusNote = 'kept as a filler of the size a real row has, two hundred bytes and more of plain text for it'
        Add-FixtureTicket $rows $Root ('S{0:d4}' -f (1000 + $i)) 'Verified' $more
    }
    Write-SzaParityText "$Root/PLAN/spec-catalog.jsonl" (($rows -join "`n") + "`n")
    Write-SzaParityText "$Root/PLAN/spec-catalog-archive.jsonl" (($archive -join "`n") + "`n")
    if (-not $NoQueue) {
        $queue = @('# Release Queue', 'current-next-release: 2', '', '1', '# owner: keep this first', 'S0003_t   26-11-01 10:00  Tactical',
            'S0001_t   26-11-01 10:00  Draft', '2', 'S0004_t   26-11-01 10:00  In Progress', 'S0002_t   26-11-01 10:00  Approved',
            'S0008_t   26-11-01 10:00  Draft', '') -join "`r`n"
        Write-SzaParityText "$Root/PLAN/RELEASE_QUEUE.md" $queue
    }
}

# The fixture of release-plan-ledger.tests.ps1: a ledger without plan fields beside the three hand-kept files.
function New-OldFilesFixture([string]$Root) {
    Write-SzaParityText "$Root/.sza-profile.json" '{"paths":{"specArchiveDir":"PLAN"},"probes":{"enabled":false}}'
    $rows = [Collections.Generic.List[string]]::new()
    $archive = [Collections.Generic.List[string]]::new()
    foreach ($t in 'S0001|Draft', 'S0002|Implemented', 'S0003|Verified', 'S0004|BlockNeedUserTest', 'S0005|Verified') {
        $id, $status = $t.Split('|')
        Add-FixtureTicket $rows $Root $id $status
    }
    Add-FixtureTicket $archive $Root 'S0006' 'Archived'
    Write-SzaParityText "$Root/PLAN/spec-catalog.jsonl" (($rows -join "`n") + "`n")
    Write-SzaParityText "$Root/PLAN/spec-catalog-archive.jsonl" (($archive -join "`n") + "`n")
    Write-SzaParityText "$Root/PLAN/RELEASE_QUEUE.md" "# Release Queue`r`ncurrent-next-release: 2`r`n`r`n2`r`nS0001_t   26-11-01 10:00  Draft`r`n"
    Write-SzaParityText "$Root/PLAN/RELEASE_READY.md" "# Release Content (ready)`r`n`r`n3`r`nS0003_t   26-11-02 10:00  Verified`r`n2`r`n# wear group`r`nS0004_t   26-11-02 11:00  BlockNeedUserTest`r`nS0002_t   26-11-02 12:00  Implemented`r`n"
    Write-SzaParityText "$Root/PLAN/RELEASE_QUEUE_DONE.md" "# Shipped Release Packages`r`n`r`n## release 1 - v1.0.2 - 2026-11-01`r`n`r`nS0005_t   26-11-01 09:00  Verified`r`nS0006_t   26-10-30 09:00  Implemented`r`n"
}

function Set-StandInWorker($State, [bool]$Alive) {
    $path = Join-Path $State.Portfolio 'run\worker-standin.json'
    if (-not $Alive) { if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }; return }
    $started = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
    Write-SzaParityText $path (@{ dirtySpool = $true; pid = $PID; startedAt = $started } | ConvertTo-Json -Compress)
}

function Test-Change($State, [string]$Name, [string[]]$Arguments, [int]$Code = 0, [string]$Request = '"needsPortfolio":true', [hashtable]$Variables = @{}) {
    $all = $script:projected.Clone()
    foreach ($key in $Variables.Keys) { $all[$key] = $Variables[$key] }
    $r = Compare-SzaTicketWrite -State $State -Arguments $Arguments -Variables $all
    Assert-That ($r.Differences.Count -eq 0) "$Name - parity: $($r.Differences -join '; ')"
    Assert-That ($r.Way -ceq 'program') "$Name - expected the way 'program', got '$($r.Way)'"
    Assert-That ($r.Code -eq $Code) "$Name - expected exit $Code, got $($r.Code): $($r.Output)"
    Assert-That ($r.Spool.Contains($Request)) "$Name - the projection request lacks $Request, got '$($r.Spool)'"
}

function Get-ProgramRow($State, [string]$Id, [string]$File = 'spec-catalog.jsonl') {
    foreach ($line in [IO.File]::ReadAllLines("$($State.Program)/PLAN/$File")) {
        if ($line) { $row = $line | ConvertFrom-Json; if ($row.id -ceq $Id) { return $row } }
    }
}

function Reset-Template($State, [scriptblock]$Build) {
    [IO.Directory]::Delete($State.Template, $true)
    & $Build $State.Template
}

function Test-Parity($State) {
    Test-Change $State 'inside a package' '-Id', 'S0005', '-Status', 'Verified'
    Test-Change $State 'queued row' '-Id', 'S0002', '-Priority', '70'
    Test-Change $State 'into a closing status' '-Id', 'S0004', '-Status', 'Implemented'
    Assert-That ((Get-ProgramRow $State 'S0004').package -ceq '2') 'the closed ticket has no package'
    Test-Change $State 'out of a closing status' '-Id', 'S0005', '-Status', 'Partial'
    Assert-That ($null -eq (Get-ProgramRow $State 'S0005').PSObject.Properties['package']) 'the reopened row keeps its plan fields'
    Test-Change $State 'reopened' '-Id', 'S0006', '-Status', 'In Progress'
    # The second write of a reopened row replaces its line alone: every row is still there once.
    $ids = @([IO.File]::ReadAllLines("$($State.Program)/PLAN/spec-catalog.jsonl") | Where-Object { $_ } | ForEach-Object { ($_ | ConvertFrom-Json).id })
    Assert-That (($ids -join ',') -ceq 'S0001,S0002,S0003,S0004,S0005,S0006,S0007,S0008') "the ledger after a reopen holds $($ids -join ',')"
    Assert-That ($null -eq (Get-ProgramRow $State 'S0006').PSObject.Properties['package']) 'the reopened verified row keeps its plan fields'
    Test-Change $State 'archive' '-Id', 'S0003', '-Status', 'Archived', '-StatusNote', 'not needed: fixture'
    Assert-That ($null -eq (Get-ProgramRow $State 'S0003') -and $null -ne (Get-ProgramRow $State 'S0003' 'spec-catalog-archive.jsonl')) 'the archived row is not in the archive ledger alone'
    Test-Change $State 'archive of a finished row' '-Id', 'S0006', '-Status', 'Archived', '-StatusNote', 'not needed: fixture'
    Test-Change $State 'back from the archive' '-Id', 'S0010', '-Status', 'Draft'
    Assert-That ($null -ne (Get-ProgramRow $State 'S0010') -and $null -eq (Get-ProgramRow $State 'S0010' 'spec-catalog-archive.jsonl')) 'the revived row is not in the active ledger alone'
    Test-Change $State 'back from the archive with a package' '-Id', 'S0009', '-Status', 'Draft'
    # The link lines are written by another part of the writer (pqtickets-write-links.tests.ps1); here they are off.
    Test-Change $State 'block entry' '-Id', 'S0004', '-Status', 'BlockByOtherTask', '-StatusNote', 'Blocker: S0008' -Variables @{ SZA_BLOCK_LINKS = '0' }
    Assert-That ((Get-ProgramRow $State 'S0008').kind -ceq 'split') 'the part of the blocked ticket is not marked split'

    # A plan write that an earlier run left undone is repaired on the way.
    Write-SzaParityText "$($State.Template)/temp/sza-overview-dirty.json" '{"schema":1,"reason":"write-catalog","needsLocal":true,"needsPortfolio":false}'
    Test-Change $State 'pending local repair' '-Id', 'S0001', '-Priority', '40'
    [IO.File]::Delete("$($State.Template)/temp/sza-overview-dirty.json")

    Reset-Template $State { param($root) New-OldFilesFixture $root }
    Test-Change $State 'old files, first write' '-Id', 'S0001', '-Status', 'In Progress'
    Test-Change $State 'old files, reopened' '-Id', 'S0002', '-Status', 'In Progress'

    Reset-Template $State { param($root) New-PlanFixture $root -NoQueue }
    foreach ($pass in 1, 2) { Test-Change $State "no release plan file, $pass" '-Id', 'S0004', '-Status', 'Partial' }
}

function Test-Flusher($State) {
    . (Join-Path $script:SzaParityHarness 'spec_catalog\_sync-dirty.ps1')
    Set-StandInWorker $State $false
    Reset-Template $State { param($root) New-PlanFixture $root }
    foreach ($way in 'present', 'program') {
        Copy-SzaParityTree $State.Template $State.$($way -eq 'present' ? 'Present' : 'Program')
        $root = $way -eq 'present' ? $State.Present : $State.Program
        $variables = $script:projected.Clone()
        if ($way -eq 'present') { $variables.SZA_TICKET_ENGINE = 'off' }
        $run = Invoke-SzaParityRun $State $root 'spec_catalog/update.ps1' @('-Id', 'S0004', '-Priority', '61') $variables
        $seen = $false
        for ($i = 0; $i -lt 150 -and -not $seen; $i++) {
            $seen = Test-SzaFlusherMutexHeld -PortfolioRoot $State.Portfolio
            if (-not $seen) { Start-Sleep -Milliseconds 100 }
        }
        Assert-That ($run.Code -eq 0 -and $seen) "no flusher is running after the change made the $way way: exit $($run.Code)"
        for ($i = 0; $i -lt 600 -and (Test-SzaFlusherMutexHeld -PortfolioRoot $State.Portfolio); $i++) { Start-Sleep -Milliseconds 100 }
    }

    # What the flusher of the warm process is started with, read from a stand-in harness.
    $harness = Join-Path $State.Work 'standin-harness'
    $seenFile = Join-Path $State.Work 'flusher-env.txt'
    Write-SzaParityText "$harness/portfolio/sync-flusher.ps1" ("[IO.File]::WriteAllText('$seenFile.part', `"`$env:SZA_TICKET_IN_PROGRAM|`$env:SZA_PROJECT_ROOT`")`n[IO.File]::Move('$seenFile.part', '$seenFile', `$true)")
    $saved = @{ SZA_TICKET_IN_PROGRAM = $env:SZA_TICKET_IN_PROGRAM; SZA_PROJECT_ROOT = $env:SZA_PROJECT_ROOT }
    try {
        foreach ($case in @(@{ Caller = $null; Want = '|' }, @{ Caller = 'X:\caller'; Want = '|X:\caller' })) {
            if ([IO.File]::Exists($seenFile)) { [IO.File]::Delete($seenFile) }
            $env:SZA_TICKET_IN_PROGRAM = '1'
            $env:SZA_PROJECT_ROOT = $State.Program
            [AppDomain]::CurrentDomain.SetData('SzaTicketCallerRoot', $case.Caller)
            $started = Start-SzaSyncFlusherIfNeeded -PortfolioRoot (Join-Path $State.Work 'standin-portfolio') -HarnessRoot $harness
            Assert-That ($started.spawned) "the stand-in flusher was not started: $($started.reason)"
            Assert-That ($env:SZA_TICKET_IN_PROGRAM -eq '1' -and $env:SZA_PROJECT_ROOT -ceq $State.Program) 'the values of the run are not put back'
            for ($i = 0; $i -lt 150 -and -not [IO.File]::Exists($seenFile); $i++) { Start-Sleep -Milliseconds 100 }
            $got = [IO.File]::Exists($seenFile) ? [IO.File]::ReadAllText($seenFile) : 'nothing'
            Assert-That ($got -ceq $case.Want) "the flusher got '$got', wanted '$($case.Want)'"
        }
    }
    finally {
        foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        [AppDomain]::CurrentDomain.SetData('SzaTicketCallerRoot', $null)
    }
}

# One change asked of the program directly, with this process as the caller.
function Invoke-ProgramChange($State, [hashtable]$Change) {
    $variables = @{}
    foreach ($entry in [Environment]::GetEnvironmentVariables().GetEnumerator()) { $variables[[string]$entry.Key] = [string]$entry.Value }
    foreach ($name in $script:projected.Keys) { $variables[$name] = $script:projected[$name] }
    Invoke-SzaTicketEngine -Action update -TimeoutMs 120000 -Arguments @{
        project = 'alpha'; root = $State.Program; harness = $script:SzaParityHarness; params = $Change; env = $variables
    }
}

function Test-Speed($State) {
    . (Join-Path $script:SzaParityHarness 'spec_catalog\_sync-dirty.ps1')
    Stop-SzaParityServer $State
    Reset-Template $State { param($root) New-PlanFixture $root $Rows }
    foreach ($worker in $true, $false) {
        Copy-SzaParityTree $State.Template $State.Program
        Set-StandInWorker $State $worker
        $State.Server = Start-SzaParityServer $State
        $timings = Join-Path $State.Work "speed-$worker.jsonl"
        $env:SZA_CMD_TIMINGS_PATH = $timings
        # The first call starts the warm process; it is reported apart.
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $first = Invoke-ProgramChange $State @{ Id = 'S0004'; Status = 'In Progress' }
        $cold = $clock.ElapsedMilliseconds
        [IO.File]::Delete($timings)
        $times = foreach ($i in 1..20) {
            $clock.Restart()
            $answer = Invoke-ProgramChange $State @{ Id = 'S0004'; Status = $(if ($i % 2) { 'Implemented' } else { 'In Progress' }) }
            $clock.ElapsedMilliseconds
            if (-not $answer.supported -or $answer.exit -ne 0) { throw "speed change $i not made: $($answer | ConvertTo-Json -Depth 5 -Compress)" }
        }
        Close-SzaTicketEngine
        $env:SZA_CMD_TIMINGS_PATH = $null
        $sorted = @($times | Sort-Object)
        $median = [int](($sorted[9] + $sorted[10]) / 2)
        $own = @([IO.File]::ReadAllLines($timings) | ForEach-Object { $_ | ConvertFrom-Json })
        $phases = @($own.phases)
        $script = @($own.ms | Sort-Object)
        $parts = @("script $([int](($script[9] + $script[10]) / 2))")
        $parts += foreach ($name in 'gates', 'plan', 'projection', 'lockWait') {
            $values = @($phases | ForEach-Object { [int]$_.$name } | Sort-Object)
            "$name $([int](($values[9] + $values[10]) / 2))"
        }
        Write-Host ("speed: ledger of {0} rows, {1} - median {2} ms over 20 changes (min {3}, max {4}); phase medians in ms: {5}; first call {6} ms" -f `
            (8 + $Rows), ($worker ? 'live worker' : 'no worker'), $median, $sorted[0], $sorted[-1], ($parts -join ', '), $cold)
        Assert-That ($first.supported) 'the first change is supported'
        Assert-That ($median -lt 700) "median $median ms is not under 700 ms"
        for ($i = 0; $i -lt 600 -and (Test-SzaFlusherMutexHeld -PortfolioRoot $State.Portfolio); $i++) { Start-Sleep -Milliseconds 100 }
        Stop-SzaParityServer $State
    }
}

$template = Join-Path ([IO.Path]::GetTempPath()) ('ticket-plan-template-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$state = $null
try {
    New-PlanFixture $template
    $state = Start-SzaParity -Template $template
    Set-StandInWorker $state $true
    if (-not $SkipParity) {
        Test-Parity $state
        Test-Flusher $state
    }
    if ($Speed) { Test-Speed $state }
}
finally {
    if ($state) { Stop-SzaParity $state }
    if ([IO.Directory]::Exists($template)) { [IO.Directory]::Delete($template, $true) }
}
Write-Host "pqtickets-write-plan: $($script:cases - $script:failed) / $($script:cases) passed"
exit ([int]($script:failed -gt 0))
