#requires -Version 7.0
<#
.SYNOPSIS
    Walks a fixed set of test tickets through their lives in two test projects and proves the result (CANONR-1550).

.DESCRIPTION
    With the present commands it files tickets and walks them: new, question and answer, a wait on a ticket of the
    other project and its release, plan steps, closed, archived, reopened, and one refused change for each group of
    checks. Every ticket it filed is archived at the end. Then it runs `pqtickets compare`, `pqtickets next --compare`,
    each project's `validate.ps1` and `pqtickets evidence`.

    Before the walk it copies both projects. The same walk then runs on the copies with the program off, and the exit
    codes, the outputs and the two trees are compared, the time stamps of tools/tests/lib/ticket-write-parity.ps1 aside.

    It writes real tickets: name test projects only. It changes no mode - set them before (`pqtickets mode`).

.PARAMETER Project
    Registry key of the first test project.

.PARAMETER Other
    Registry key of the second test project, which holds the blocker of the split.

.PARAMETER Work
    Folder for the copies and the report (default: a new folder in the user's TEMP). It is kept.

.PARAMETER Exe
    pqtickets.exe, or a pqtickets.dll run by dotnet. Default: the delivered program.

.Exit codes
    0 every step ended as expected, no difference, no fall-back, every check exit 0
    1 something of that did not hold; the report names it
    2 wrong arguments
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$Project,
    [string]$Other,
    [string]$Work,
    [string]$Exe,
    [switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

Set-StrictMode -Off
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib/paths.ps1')
. (Join-Path $PSScriptRoot '../../tests/lib/ticket-write-parity.ps1')
# A Write-Error frame names the calling line, which through the program is the line that replays it (CANONR-1567).
$script:SzaParityNoErrorFrame = $true

if (-not $Project -or -not $Other -or $Project -eq $Other) {
    [Console]::Error.WriteLine('ticket-proof-run: give -Project <key> and -Other <key>, two different test projects')
    exit 2
}
$registry = Get-Content -LiteralPath (Get-PqPath -Kind registry) -Raw | ConvertFrom-Json
$real = @{}
foreach ($key in $Project, $Other) {
    $row = @($registry.repos | Where-Object key -ceq $key)
    if ($row.Count -ne 1) { [Console]::Error.WriteLine("ticket-proof-run: '$key' is not a registry key"); exit 2 }
    $real[$key] = [IO.Path]::GetFullPath([string]$row[0].path)
}
if (-not $Exe) {
    . (Join-Path $PSScriptRoot 'lib/delivery.ps1')
    $Exe = Join-Path (Get-PqDeliveryRoot) 'pqtickets.exe'
}
if (-not $Work) { $Work = Join-Path ([IO.Path]::GetTempPath()) ('ticket-proof-' + (Get-Date -Format 'yyMMdd-HHmmss')) }
$null = [IO.Directory]::CreateDirectory($Work)

# The copies, taken before the walk touches the real projects, and a scratch registry with the same keys.
$copy = @{}
foreach ($key in $Project, $Other) {
    $copy[$key] = Join-Path $Work "files/$key"
    Copy-SzaParityTree $real[$key] $copy[$key]
}
$scratch = Join-Path $Work 'portfolio'
Write-SzaParityText (Join-Path $scratch 'repos.json') (@{ repos = @($Project, $Other | ForEach-Object { @{ key = $_; path = $copy[$_] } }) } | ConvertTo-Json -Depth 4)
# Longest first: one project's path may start another's.
$roots = @(@($real.Values) + @($copy.Values) | Sort-Object Length -Descending)

function Invoke-Harness($Side, [string]$Key, [string]$Script, [string[]]$Arguments) {
    $trace = Join-Path $Work "$($Side.Name).trace.txt"
    if ([IO.File]::Exists($trace)) { [IO.File]::Delete($trace) }
    $info = [Diagnostics.ProcessStartInfo]::new('pwsh')
    foreach ($a in @('-NoProfile', '-NonInteractive', '-File', (Join-Path $PSScriptRoot "../spec_catalog/$Script")) + $Arguments) { $info.ArgumentList.Add($a) }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.WorkingDirectory = $Side.Roots[$Key]
    # A caller's pass or robot identity must not reach the walk: it would change refusals and the filing throttle.
    foreach ($name in @($info.Environment.Keys)) {
        if ($name -match '^SZA_(PQ_|PASS_|TICKET_|SPEC_|AGENT_)') { $null = $info.Environment.Remove($name) }
    }
    $info.Environment['SZA_PROJECT_ROOT'] = $Side.Roots[$Key]
    $info.Environment['SZA_AGENT_ID'] = 'proof'
    $info.Environment['SZA_AGENT_HOST_WALK'] = '0'
    $info.Environment['SZA_SYNC_MODE'] = 'sync'
    $info.Environment['SZA_PQ_NO_PROJECTION'] = '1'
    $info.Environment['SZA_TICKET_PROGRAM_TRACE'] = $trace
    foreach ($name in $Side.Variables.Keys) { $info.Environment[$name] = [string]$Side.Variables[$name] }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $process = [Diagnostics.Process]::Start($info)
    $errors = $process.StandardError.ReadToEndAsync()
    $output = $process.StandardOutput.ReadToEnd()
    $process.WaitForExit()
    return @{
        Code = $process.ExitCode; Out = $output; Err = $errors.Result; Seconds = $watch.Elapsed.TotalSeconds
        Way = if ([IO.File]::Exists($trace)) { ([IO.File]::ReadAllText($trace).Trim() -replace '\r?\n', '; ') } else { '' }
    }
}

function Invoke-Step($Side, [string]$Name, [string]$Key, [string]$Script, [string[]]$Arguments, [switch]$Refused) {
    $run = Invoke-Harness $Side $Key $Script $Arguments
    $ok = if ($Refused) { $run.Code -ne 0 } else { $run.Code -eq 0 }
    $Side.Steps.Add([pscustomobject]@{
            Name = $Name; Script = $Script; Code = $run.Code; Ok = $ok; Seconds = $run.Seconds; Way = $run.Way
            Text = ConvertTo-SzaParityOutput $run $roots
        })
    return $run
}

function Get-Row($Side, [string]$Key, [string]$Id) {
    # The ledgers wherever the project's profile puts them; burned ids carry no row to find.
    $temp = Join-Path $Side.Roots[$Key] 'temp'
    foreach ($path in [IO.Directory]::GetFiles($Side.Roots[$Key], 'spec-catalog*.jsonl', 'AllDirectories')) {
        if ($path.StartsWith($temp, [StringComparison]::OrdinalIgnoreCase)) { continue }
        foreach ($line in [IO.File]::ReadAllLines($path)) {
            if ($line) { $row = $line | ConvertFrom-Json; if ($row.id -ceq $Id) { return $row } }
        }
    }
    return $null
}

function Add-Text($Side, [string]$Key, [string]$Id, [string]$Text) {
    [IO.File]::AppendAllText((Join-Path $Side.Roots[$Key] (Get-Row $Side $Key $Id).file), $Text, [Text.UTF8Encoding]::new($false))
}

function New-ProofTicket($Side, [string]$Name, [string]$Key, [string]$Slug, [string]$Complexity = '20 - proof') {
    # A run's own suffix: a ticket an earlier, broken run left open holds its name.
    $run = Invoke-Step $Side $Name $Key 'capture-draft.ps1' @('-Slug', "$Slug-$stamp", '-Text', 'Test ticket of the proof run.', '-Complexity', $Complexity)
    $id = @($run.Out -split '\r?\n' | Where-Object { $_.Trim() })[-1].Trim()
    if ($run.Code -ne 0 -or -not (Get-Row $Side $Key $id)) { throw "proof: no ticket from '$Name' (exit $($run.Code)): $($run.Out)$($run.Err)" }
    return $id
}

function Assert-State($Side, [string]$Name, [string]$Key, [string]$Id, [string]$Pattern) {
    $status = [string](Get-Row $Side $Key $Id).status
    $Side.Steps.Add([pscustomobject]@{ Name = $Name; Script = ''; Code = 0; Ok = ($status -cmatch $Pattern); Seconds = 0; Way = ''; Text = $status })
}

function Invoke-Walk($Side) {
    $today = Get-Date -Format 'yyyy-MM-dd'
    $audit = "`n## Last Audit`n`n- ``pwsh -NoProfile -File check.ps1`` - exit 0`n"
    $P = $Project
    $O = $Other

    $life = New-ProofTicket $Side 'new' $P 'proof-life'
    $null = Invoke-Step $Side 'question' $P 'update.ps1' @('-Id', $life, '-Status', 'BlockQuestions', '-StatusNote', 'Q: which colour?')
    Add-Text $Side $P $life "`n### Questions (v1, $today) - answered $today`n`n- Q: which colour?`n"
    $null = Invoke-Step $Side 'answer' $P 'update.ps1' @('-Id', $life, '-Status', 'Approved')

    $parent = New-ProofTicket $Side 'split parent' $P 'proof-split-parent'
    $child = New-ProofTicket $Side 'split child' $O 'proof-split-child'
    $null = Invoke-Step $Side 'wait' $P 'update.ps1' @('-Id', $parent, '-Status', 'BlockByOtherTask', '-StatusNote', "Blocker: $($O):$child")
    Assert-State $Side 'the parent waits' $P $parent '^BlockByOtherTask$'
    Add-Text $Side $O $child $audit
    $null = Invoke-Step $Side 'blocker closed' $O 'close.ps1' @('-Id', $child, '-Status', 'Verified')
    Assert-State $Side 'released across projects' $P $parent '^(?!BlockByOtherTask$)'

    Add-Text $Side $P $life "`n## Tactical Plan`n`n**Domains:** proof`n`n- [ ] **Step 1: passes**`n  **Check:** ``exit 0```n- [ ] **Step 2: fails**`n  **Check:** ``exit 1```n"
    $null = Invoke-Step $Side 'planned' $P 'update.ps1' @('-Id', $life, '-Status', 'Tactical')
    $null = Invoke-Step $Side 'started' $P 'update.ps1' @('-Id', $life, '-Status', 'In Progress')
    $null = Invoke-Step $Side 'plan step' $P 'plan-tick.ps1' @('-Id', $life, '-Steps', '1', '-State', 'Done')

    # One refused change for each group of checks.
    $null = Invoke-Step $Side 'refused: plan step with a red check' $P 'plan-tick.ps1' @('-Id', $life, '-Steps', '2', '-State', 'Done') -Refused
    $null = Invoke-Step $Side 'refused: unknown status word' $P 'update.ps1' @('-Id', $life, '-Status', 'Finished') -Refused
    $null = Invoke-Step $Side 'refused: unknown id' $P 'update.ps1' @('-Id', 'NOSUCH-9999', '-Status', 'Approved') -Refused
    $null = Invoke-Step $Side 'refused: title too long' $P 'update.ps1' @('-Id', $life, '-Title', ('long ' * 20)) -Refused
    $null = Invoke-Step $Side 'refused: expected status' $P 'update.ps1' @('-Id', $life, '-Status', 'Partial', '-ExpectedStatus', 'Draft') -Refused
    $null = Invoke-Step $Side 'refused: wait without a blocker' $P 'update.ps1' @('-Id', $life, '-Status', 'BlockByOtherTask', '-StatusNote', 'later') -Refused
    $null = Invoke-Step $Side 'refused: question without Q' $P 'update.ps1' @('-Id', $life, '-Status', 'BlockQuestions', '-StatusNote', 'later') -Refused
    $bare = New-ProofTicket $Side 'new without proof' $P 'proof-bare' '55 - proof'
    $null = Invoke-Step $Side 'refused: closing without a check line' $P 'update.ps1' @('-Id', $bare, '-Status', 'Implemented') -Refused
    $null = Invoke-Step $Side 'refused: bad complexity' $P 'capture-draft.ps1' @('-Slug', 'proof-bad', '-Text', 'x', '-Complexity', 'huge - proof') -Refused

    Add-Text $Side $P $life $audit
    $null = Invoke-Step $Side 'closed' $P 'close.ps1' @('-Id', $life, '-Status', 'Verified')
    $null = Invoke-Step $Side 'archived' $P 'archive.ps1' @('-Id', $life, '-Reason', 'not needed: proof run')
    $null = Invoke-Step $Side 'reopened' $P 'update.ps1' @('-Id', $life, '-Status', 'In Progress')
    Assert-State $Side 'reopened state' $P $life '^In Progress$'

    # Nothing of the walk stays open for a worker to pick.
    foreach ($own in @(@($P, $life), @($P, $parent), @($P, $bare), @($O, $child))) {
        $null = Invoke-Step $Side "cleanup $($own[1])" $own[0] 'archive.ps1' @('-Id', $own[1], '-Reason', 'not needed: proof run')
    }
}

$program = @{ Name = 'program'; Roots = $real; Variables = @{}; Steps = [Collections.Generic.List[object]]::new() }
$files = @{
    Name = 'files'; Roots = $copy; Steps = [Collections.Generic.List[object]]::new()
    Variables = @{ SZA_PORTFOLIO_ROOT = $scratch; SZA_TICKET_ENGINE = 'off'; SZA_CMD_TIMINGS_PATH = (Join-Path $Work 'files.timings.jsonl') }
}
$problems = [Collections.Generic.List[string]]::new()
$stamp = Get-Date -Format 'HHmmss'
Invoke-Walk $program
Invoke-Walk $files

foreach ($side in $program, $files) {
    foreach ($s in $side.Steps | Where-Object { -not $_.Ok }) { $problems.Add("$($side.Name): '$($s.Name)' ended with exit $($s.Code): $($s.Text)") }
}
# One command may ask twice (a close and the release it causes): every way of it must be the program.
foreach ($s in $program.Steps | Where-Object { @($_.Way -split '; ' | Where-Object { $_ -and $_ -cne 'program' }).Count }) { $problems.Add("fall-back at '$($s.Name)': $($s.Way)") }
for ($i = 0; $i -lt $program.Steps.Count; $i++) {
    $a = $program.Steps[$i]
    $b = $files.Steps[$i]
    if ($a.Code -ne $b.Code) { $problems.Add("exit code of '$($a.Name)': $($a.Code) through the program, $($b.Code) with the files") }
    if ($a.Text -cne $b.Text) { $problems.Add("output of '$($a.Name)' differs:`n--- program`n$($a.Text)`n--- files`n$($b.Text)") }
}
$differences = 0
foreach ($key in $Project, $Other) {
    $a = Get-SzaParityTree $real[$key] $roots
    $b = Get-SzaParityTree $copy[$key] $roots
    foreach ($name in @($a.Keys) + @($b.Keys) | Sort-Object -Unique) {
        $what = if (-not $a.ContainsKey($name)) { 'only with the files' } elseif (-not $b.ContainsKey($name)) { 'only through the program' }
        elseif ($a[$name] -cne $b[$name]) { 'bytes differ' }
        if ($what) { $differences++; $problems.Add("tree $($key): $what - $name") }
    }
}

function Invoke-Check([string]$Name, [scriptblock]$Command) {
    $lines = @(& $Command 2>&1 | ForEach-Object { [string]$_ })
    $code = $LASTEXITCODE
    Write-Host "== $Name (exit $code)"
    $lines | Select-Object -Last 14 | ForEach-Object { Write-Host "  $_" }
    if ($code -ne 0) { $problems.Add("$Name exited $code") }
}
function Invoke-Program([string[]]$Arguments) { if ($Exe -like '*.dll') { & dotnet $Exe @Arguments } else { & $Exe @Arguments } }

foreach ($key in $Project, $Other) {
    Invoke-Check "pqtickets compare $key" { Invoke-Program compare, --project, $key }
    Invoke-Check "pqtickets next --compare $key" { Invoke-Program next, --compare, --project, $key }
    Invoke-Check "validate $key" {
        $old = $env:SZA_PROJECT_ROOT
        $env:SZA_PROJECT_ROOT = $real[$key]
        try { pwsh -NoProfile -File (Join-Path $PSScriptRoot '../spec_catalog/validate.ps1') } finally { $env:SZA_PROJECT_ROOT = $old }
    }
}
# Evidence judges every project over a day: it is printed here and judged by whoever switches.
Write-Host '== pqtickets evidence'
Invoke-Program evidence 2>&1 | ForEach-Object { Write-Host "  $_" }
Write-Host "  (exit $LASTEXITCODE)"

Write-Host '== steps (seconds: program / files)'
for ($i = 0; $i -lt $program.Steps.Count; $i++) {
    $a = $program.Steps[$i]
    if ($a.Script) { Write-Host ('  {0,6:n2} / {1,6:n2}  exit {2}  {3}  {4}' -f $a.Seconds, $files.Steps[$i].Seconds, $a.Code, $a.Name, $a.Way) }
}
foreach ($kind in @{ Name = 'status change'; Script = 'update.ps1' }, @{ Name = 'new ticket'; Script = 'capture-draft.ps1' }) {
    $medians = foreach ($side in $program, $files) {
        $t = @($side.Steps | Where-Object { $_.Script -eq $kind.Script -and $_.Code -eq 0 } | ForEach-Object Seconds | Sort-Object)
        if ($t.Count) { '{0:n2}' -f $t[[int][Math]::Floor(($t.Count - 1) / 2)] } else { '-' }
    }
    Write-Host "median $($kind.Name), whole command: program $($medians[0]) s, files $($medians[1]) s"
}
Write-Host "trees: $differences differences; work folder $Work"
$problems | ForEach-Object { Write-Host "PROBLEM: $_" }
Write-Host "ticket-proof-run: $($problems.Count) problems"
exit ([int]($problems.Count -gt 0))
