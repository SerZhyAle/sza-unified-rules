#requires -Version 7.0
<#
.SYNOPSIS
    The home move and the block links through the resident ticket program (CANONR-1546): parity with update.ps1 on two
    fixture projects, and the time of a release.
.DESCRIPTION
    Parity (default): each case is made the present way and through the program on two copies of a fixture portfolio of
    two projects (alpha in `one`, gamma in `two`), and every file, the output, the exit code and the timing rows are
    compared.
    -Speed: a blocker that holds one ticket in each project is closed through the program 10 times. From the blocker's
    release to both waiting tickets freed (the `blockLinks` phase of its timing row) must be under 1 s at the median;
    the time of the whole request is printed beside it.
    Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $Speed, [switch] $SkipParity)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\ticket-write-parity.ps1')
$script:failed = 0
$script:cases = 0
$env:SZA_TICKET_LANES = $null

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

function Add-FixtureTicket($Rows, [string]$Root, [string]$Id, [string]$Status, [string]$Note = '', [string]$Extra = '') {
    $row = [ordered]@{ id = $Id; name = "t-$Id"; status = $Status; priority = 50; file = "PLAN/${Id}_t.md"; created = '2026-11-01'; updated = '2026-11-01 10:00' }
    if ($Note) { $row.statusNote = $Note }
    $Rows.Add(($row | ConvertTo-Json -Compress))
    $text = "# ${Id}_t`n`n**Status:** $Status`n"
    if ($Note) { $text += "**Status note:** $Note`n" }
    $text += "**Complexity:** 10 - fixture`n`n## 3. Approach`n`n### 3.3 Owner inputs (Approval gate)`n`n- **Related tickets:** none`n"
    if ($Extra) { $text += "`n$Extra`n" }
    $text += "`n## Last Audit`n`n- ``pwsh -NoProfile -File check.ps1`` - exit 0`n- RELEASE: none`n"
    Write-SzaParityText "$Root/PLAN/${Id}_t.md" $text
}

function Save-FixtureLedger($Rows, [string]$Root) {
    Write-SzaParityText "$Root/.sza-profile.json" '{"probes":{"enabled":false}}'
    Write-SzaParityText "$Root/PLAN/spec-catalog.jsonl" (($Rows -join "`n") + "`n")
    Write-SzaParityText "$Root/PLAN/spec-catalog-archive.jsonl" ''
}

function New-LinkFixture([string]$Template) {
    $one = "$Template/one"; $two = "$Template/two"
    $rows = [Collections.Generic.List[string]]::new()
    Add-FixtureTicket $rows $one 'S0001' 'In Progress' -Extra "## Blocked tickets`n`n- Blocks: S0002 | was: Approved | since: 2026-11-01`n- Blocks: gamma:S0101 | was: Draft | since: 2026-11-01"
    Add-FixtureTicket $rows $one 'S0002' 'BlockByOtherTask' 'Blocker: S0001'
    Add-FixtureTicket $rows $one 'S0003' 'In Progress' -Extra ("The proof is PLAN/S0003_t/attachments/proof.txt.`n`n" +
        "[proof](S0003_t/attachments/proof.txt), [other](S0004_t.md)")
    Write-SzaParityText "$one/PLAN/S0003_t/attachments/proof.txt" "proof`n"
    Write-SzaParityText "$one/PLAN/S0003_t/notes.md" "[up](../S0004_t.md) and PLAN/S0003_t.md`n"
    Add-FixtureTicket $rows $one 'S0004' 'Approved' -Extra '[moved](S0003_t.md)'
    Add-FixtureTicket $rows $one 'S0005' 'In Progress'
    Add-FixtureTicket $rows $one 'S0006' 'BlockByOtherTask' 'Blocker: S0007'
    Add-FixtureTicket $rows $one 'S0007' 'In Progress'
    # S0008 lost its Owner inputs section, so its `was` status Approved is refused and it returns to Draft.
    Add-FixtureTicket $rows $one 'S0008' 'BlockByOtherTask' 'Blocker: S0009'
    $bare = [IO.File]::ReadAllText("$one/PLAN/S0008_t.md") -replace '### 3\.3 Owner inputs \(Approval gate\)\n\n- \*\*Related tickets:\*\* none\n', ''
    Write-SzaParityText "$one/PLAN/S0008_t.md" $bare
    Add-FixtureTicket $rows $one 'S0009' 'In Progress' -Extra "## Blocked tickets`n`n- Blocks: S0008 | was: Approved | since: 2026-11-01"
    Save-FixtureLedger $rows $one
    $rows = [Collections.Generic.List[string]]::new()
    Add-FixtureTicket $rows $two 'S0101' 'BlockByOtherTask' 'Blocker: alpha:S0001'
    Add-FixtureTicket $rows $two 'S0102' 'Draft'
    Save-FixtureLedger $rows $two
}

# The two copies are two portfolios with the same project keys: the present way's on `files`, the program's on `program`.
function Set-LinkRegistry([string]$Portfolio, [string]$Root) {
    Write-SzaParityText "$Portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = (Join-Path $Root 'one') }, @{ key = 'gamma'; path = (Join-Path $Root 'two') }) } | ConvertTo-Json -Depth 4)
}

function Set-LinkMode($State, [string]$Mode, [string]$Key) {
    $null = & dotnet $State.Dll mode --write $Mode --project $Key
    if ($LASTEXITCODE -ne 0) { throw 'pqtickets mode failed' }
}

function Get-LedgerStatus([string]$Root, [string]$Id) {
    foreach ($line in [IO.File]::ReadAllLines("$Root/PLAN/spec-catalog.jsonl")) {
        if ($line) { $row = $line | ConvertFrom-Json; if ($row.id -ceq $Id) { return [string]$row.status } }
    }
    return ''
}

# The changes of -Steps (update.ps1 argument lists, run in project `one`) made both ways on fresh copies.
function Compare-LinkWrite($State, [object[]]$Steps, [hashtable]$Variables = @{}) {
    Copy-SzaParityTree $State.Template $State.Present
    Copy-SzaParityTree $State.Template $State.Program
    $roots = @($State.Present, $State.Program)
    $trace = Join-Path $State.Work 'trace.txt'
    $timings = @((Join-Path $State.Work 'a.timings.jsonl'), (Join-Path $State.Work 'b.timings.jsonl'))
    foreach ($f in @($trace) + $timings) { if ([IO.File]::Exists($f)) { [IO.File]::Delete($f) } }
    $differences = [Collections.Generic.List[string]]::new()
    $code = 0
    $output = ''
    foreach ($step in $Steps) {
        $present = Invoke-SzaParityRun $State (Join-Path $State.Present 'one') 'spec_catalog/update.ps1' $step ($Variables + @{
                SZA_TICKET_ENGINE = 'off'; SZA_PORTFOLIO_ROOT = $State.PresentPortfolio; SZA_CMD_TIMINGS_PATH = $timings[0] })
        $program = Invoke-SzaParityRun $State (Join-Path $State.Program 'one') 'spec_catalog/update.ps1' $step ($Variables + @{
                SZA_TICKET_PROGRAM_TRACE = $trace; SZA_CMD_TIMINGS_PATH = $timings[1] })
        if ($present.Code -ne $program.Code) { $differences.Add("exit code $($present.Code) / $($program.Code)") }
        $outA = ConvertTo-SzaParityOutput $present $roots
        $output = ConvertTo-SzaParityOutput $program $roots
        if ($outA -cne $output) { $differences.Add("output:`n$outA`n--- through the program:`n$output") }
        $code = $program.Code
    }
    foreach ($project in 'one', 'two') {
        $a = Get-SzaParityTree (Join-Path $State.Present $project) $roots
        $b = Get-SzaParityTree (Join-Path $State.Program $project) $roots
        foreach ($name in @($a.Keys) + @($b.Keys) | Sort-Object -Unique) {
            if (-not $a.ContainsKey($name)) { $differences.Add("only through the program: $project/$name") }
            elseif (-not $b.ContainsKey($name)) { $differences.Add("only the present way: $project/$name") }
            elseif ($a[$name] -cne $b[$name]) {
                $differences.Add("bytes differ: $project/$name")
                if ($env:SZA_PARITY_SHOW) { $differences.Add("A=$($a[$name])`nB=$($b[$name])") }
            }
        }
    }
    if ((Get-SzaParityTimings $timings[0]) -cne (Get-SzaParityTimings $timings[1])) {
        $differences.Add("timing rows: '$(Get-SzaParityTimings $timings[0])' / '$(Get-SzaParityTimings $timings[1])'")
    }
    $way = if ([IO.File]::Exists($trace)) { [IO.File]::ReadAllText($trace).Trim() } else { '' }
    return @{ Differences = @($differences); Way = $way; Code = $code; Output = $output }
}

function Assert-Parity($Result, [string]$Name, [string]$Way = 'program', [int]$Code = 0) {
    Assert-That ($Result.Differences.Count -eq 0) "$Name - parity: $($Result.Differences -join '; ')"
    Assert-That ($Result.Way -ceq $Way) "$Name - expected the way '$Way', got '$($Result.Way)'"
    Assert-That ($Result.Code -eq $Code) "$Name - expected exit $Code, got $($Result.Code): $($Result.Output)"
}

function Test-Parity($State) {
    $one = Join-Path $State.Program 'one'; $two = Join-Path $State.Program 'two'

    $there = , @('-Id', 'S0003', '-Status', 'Implemented')
    $r = Compare-LinkWrite $State $there
    Assert-Parity $r 'move to the archive'
    Assert-That ([IO.File]::Exists("$one/PLAN/archive/S0003_t/attachments/proof.txt")) 'move to the archive - the attachments folder moved'
    $r = Compare-LinkWrite $State @(@('-Id', 'S0003', '-Status', 'Implemented'), @('-Id', 'S0003', '-Status', 'In Progress'))
    Assert-Parity $r 'move to the archive and back' "program`nprogram"
    Assert-That ([IO.File]::Exists("$one/PLAN/S0003_t/attachments/proof.txt")) 'move back - the attachments folder returned'

    $r = Compare-LinkWrite $State (, @('-Id', 'S0005', '-Status', 'BlockByOtherTask', '-StatusNote', 'Blocker: S0004, gamma:S0102'))
    Assert-Parity $r 'block entry into two projects'
    Assert-That ([IO.File]::ReadAllText("$one/PLAN/S0004_t.md") -match '(?m)^- Blocks: S0005 \| was: In Progress') 'block entry - the line in the own project'
    Assert-That ([IO.File]::ReadAllText("$two/PLAN/S0102_t.md") -match '(?m)^- Blocks: alpha:S0005 \| was: In Progress') 'block entry - the line in the second project'

    $close = , @('-Id', 'S0001', '-Status', 'Implemented')
    $r = Compare-LinkWrite $State $close
    Assert-Parity $r 'release of two tickets' "program`nprogram"
    Assert-That ((Get-LedgerStatus $one 'S0002') -ceq 'Approved') "release - the own ticket is free: $($r.Output)"
    Assert-That ((Get-LedgerStatus $two 'S0101') -ceq 'Draft') "release - the ticket of the second project is free: $($r.Output)"

    $r = Compare-LinkWrite $State (, @('-Id', 'S0009', '-Status', 'Implemented'))
    Assert-Parity $r 'release with a refused was status'
    Assert-That ((Get-LedgerStatus $one 'S0008') -ceq 'Draft' -and $r.Output -match 'was refused') "refused was status - Draft: $($r.Output)"

    $r = Compare-LinkWrite $State (, @('-Id', 'S0007', '-Status', 'BlockByOtherTask', '-StatusNote', 'Blocker: S0006'))
    Assert-Parity $r 'cycle refused' -Code 1
    Assert-That ($r.Output -match 'CYCLE') "cycle refused - the present text: $($r.Output)"
    Assert-That ((Get-LedgerStatus $one 'S0007') -ceq 'In Progress') 'cycle refused - nothing changed'

    # A project the program does not serve is reached the present way.
    Set-LinkMode $State 'files' 'gamma'
    $r = Compare-LinkWrite $State $close
    Assert-Parity $r 'release into a project on files'
    Assert-That ((Get-LedgerStatus $two 'S0101') -ceq 'Draft') "release into files - freed: $($r.Output)"
    Set-LinkMode $State 'program' 'gamma'

    # In async mode the present way leaves the links to the flusher; the program frees the tickets before it answers.
    Copy-SzaParityTree $State.Template $State.Program
    $run = Invoke-SzaParityRun $State $one 'spec_catalog/update.ps1' @('-Id', 'S0001', '-Status', 'Implemented') @{ SZA_SYNC_MODE = 'async' }
    Assert-That ($run.Code -eq 0 -and (Get-LedgerStatus $one 'S0002') -ceq 'Approved' -and (Get-LedgerStatus $two 'S0101') -ceq 'Draft') "async - both freed at once: $($run.Out)$($run.Err)"
}

function Test-Speed($State) {
    $variables = @{}
    foreach ($entry in [Environment]::GetEnvironmentVariables().GetEnumerator()) { $variables[[string]$entry.Key] = [string]$entry.Value }
    $variables['SZA_SYNC_MODE'] = 'async'
    $timings = Join-Path $State.Work 'speed.timings.jsonl'
    $variables['SZA_CMD_TIMINGS_PATH'] = $timings
    $one = Join-Path $State.Program 'one'; $two = Join-Path $State.Program 'two'
    $releases = [Collections.Generic.List[int]]::new()
    $times = foreach ($i in 0..10) {
        Copy-SzaParityTree $State.Template $State.Program
        if ([IO.File]::Exists($timings)) { [IO.File]::Delete($timings) }
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $answer = Invoke-SzaTicketEngine -Action update -TimeoutMs 120000 -Arguments @{
            project = 'alpha'; root = $one; harness = $script:SzaParityHarness; params = @{ Id = 'S0001'; Status = 'Implemented' }; env = $variables
        }
        $ms = $clock.ElapsedMilliseconds
        if (-not $answer.supported -or $answer.exit -ne 0) { throw "speed change not made: $($answer | ConvertTo-Json -Depth 5 -Compress)" }
        if ((Get-LedgerStatus $one 'S0002') -cne 'Approved' -or (Get-LedgerStatus $two 'S0101') -cne 'Draft') {
            throw "speed change freed nothing: $($answer | ConvertTo-Json -Depth 5 -Compress)"
        }
        # The blocker's own row is the last one of project `one`; the released tickets' rows stand before it.
        $own = @([IO.File]::ReadAllLines($timings) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.repo -ceq 'one' })[-1]
        $releases.Add([int]$own.phases.blockLinks)
        $ms
    }
    Close-SzaTicketEngine
    # The first call starts the two warm processes and is reported apart.
    $sorted = @($times | Select-Object -Skip 1 | Sort-Object)
    $median = [int](($sorted[4] + $sorted[5]) / 2)
    $freed = @($releases | Select-Object -Skip 1 | Sort-Object)
    $release = [int](($freed[4] + $freed[5]) / 2)
    Write-Host ("speed: blocker released -> both tickets freed - median {0} ms over 10 (min {1}, max {2}); first call {3} ms" -f $release, $freed[0], $freed[-1], $releases[0])
    Write-Host ("speed: whole request, close and two releases - median {0} ms (min {1}, max {2}); first call {3} ms" -f $median, $sorted[0], $sorted[-1], $times[0])
    Assert-That ($release -lt 1000) "median $release ms from release to freed is not under 1000 ms"
}

$template = Join-Path ([IO.Path]::GetTempPath()) ('ticket-links-template-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$state = $null
try {
    New-LinkFixture $template
    $state = Start-SzaParity -Template $template
    Stop-SzaParityServer $state
    $state.PresentPortfolio = Join-Path $state.Work 'portfolio-present'
    Set-LinkRegistry $state.PresentPortfolio $state.Present
    Set-LinkRegistry $state.Portfolio $state.Program
    Set-LinkMode $state 'program' 'gamma'
    $state.Server = Start-SzaParityServer $state
    if (-not $SkipParity) { Test-Parity $state }
    if ($Speed) { Test-Speed $state }
}
finally {
    if ($state) { Stop-SzaParity $state }
    if ([IO.Directory]::Exists($template)) { [IO.Directory]::Delete($template, $true) }
}
Write-Host "pqtickets-write-links: $($script:cases - $script:failed) / $($script:cases) passed"
exit ([int]($script:failed -gt 0))
