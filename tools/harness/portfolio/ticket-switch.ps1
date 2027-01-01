#requires -Version 7.0
<#
.SYNOPSIS
    The one step of a change-over to the ticket program, and back.

.DESCRIPTION
    Sets the pick and write modes `pqtickets mode` keeps per project. Without -Apply it prints the plan and changes
    nothing. With -Apply a switch to `program` is refused while a worker or a pass is alive and while
    `pqtickets evidence` does not exit 0; no other flag skips these two checks. It then sets the mode, runs one
    comparison and prints the command that turns it back. -Back returns the named projects to `files`; it is not
    held by the two checks, because the files stay the truth and a difference is the reason to turn back.

.PARAMETER Pick
    `program`: "what is next" is asked of the program.

.PARAMETER Write
    `program`: writing goes through the program.

.PARAMETER Project
    One registry key. Give it or -All.

.PARAMETER All
    Every registered project.

.PARAMETER Apply
    Do it; without it only the plan is printed.

.PARAMETER Back
    Return to `files`: both modes, or only those named by -Pick / -Write.

.PARAMETER Since
    Start of the window `pqtickets evidence` judges (default: the last 24 hours).

.PARAMETER Exe
    pqtickets.exe, or a pqtickets.dll run by dotnet. Default: the delivered program.

.EXAMPLE
    pwsh -NoProfile -File ticket-switch.ps1 -Pick program -All
    pwsh -NoProfile -File ticket-switch.ps1 -Pick program -All -Apply
    pwsh -NoProfile -File ticket-switch.ps1 -Back -All -Apply

.Exit codes
    0 done, or the plan was printed
    1 refused, or the mode was set and the comparison then found a difference
    2 wrong arguments, the program is not delivered, or the program refused the change
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [ValidateSet('program')][string]$Pick,
    [ValidateSet('program')][string]$Write,
    [string]$Project,
    [switch]$All,
    [switch]$Apply,
    [switch]$Back,
    [string]$Since,
    [string]$Exe,
    [switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Stop-Switch([string]$Message, [int]$Code) {
    [Console]::Error.WriteLine("ticket-switch: $Message")
    exit $Code
}

if ([bool]$Project -eq [bool]$All) { Stop-Switch 'give -Project <key> or -All' 2 }
if (-not $Back -and -not $Pick -and -not $Write) { Stop-Switch 'give -Pick program, -Write program or -Back' 2 }

. (Join-Path $PSScriptRoot 'lib/paths.ps1')
. (Join-Path $PSScriptRoot 'lib/state-read.ps1')
. (Join-Path $PSScriptRoot 'lib/stop.ps1')
. (Join-Path $PSScriptRoot 'lib/ledger-watch.ps1')

if (-not $Exe) {
    . (Join-Path $PSScriptRoot 'lib/delivery.ps1')
    $Exe = Join-Path (Get-PqDeliveryRoot) 'pqtickets.exe'
}
if (-not [IO.File]::Exists($Exe)) { Stop-Switch "$Exe is not delivered - run gui/tickets/build.ps1 publish -Configuration Release" 2 }

function Invoke-PqTickets([string[]]$Arguments) {
    $lines = if ($Exe -like '*.dll') { & dotnet $Exe @Arguments 2>&1 } else { & $Exe @Arguments 2>&1 }
    return [pscustomobject]@{ code = $LASTEXITCODE; lines = @($lines | ForEach-Object { [string]$_ }) }
}

# A pq worker with a live process, and a child of any repository runner (attended runs included).
function Get-AliveWork {
    $found = [Collections.Generic.List[string]]::new()
    foreach ($w in @(Get-PqWorkerFiles)) { $found.Add("worker $($w.slot) (pid $($w.pid))$(if ($w.key) { " on $($w.key)" })") }
    $registry = Get-Content -LiteralPath (Get-PqPath -Kind registry) -Raw | ConvertFrom-Json
    foreach ($repo in @($registry.repos)) {
        $root = [string]$repo.path
        if (-not [IO.Directory]::Exists($root)) { continue }
        # An unreadable profile refuses the switch: where its runner writes is then not known.
        try { $folder = (Get-PqRepoPaths -RepoPath $root).RunsDir }
        catch { $found.Add("$($repo.key): $($_.Exception.Message)"); continue }
        if (-not [IO.Directory]::Exists($folder)) { continue }
        foreach ($file in [IO.Directory]::GetFiles($folder, 'child-*.json')) {
            try { $record = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable } catch { continue }
            foreach ($name in 'runnerPid', 'pid') {
                $id = [int]($record[$name] ?? 0)
                if ($id -gt 0 -and (Get-Process -Id $id -ErrorAction SilentlyContinue)) {
                    $found.Add("pass of $($repo.key) ($([IO.Path]::GetFileName($file)), pid $id)")
                    break
                }
            }
        }
    }
    return , $found.ToArray()
}

$target = if ($Back) { 'files' } else { 'program' }
$change = [Collections.Generic.List[string]]::new()
if ($Pick -or ($Back -and -not $Write)) { $change.AddRange([string[]]@('--pick', $target)) }
if ($Write -or ($Back -and -not $Pick)) { $change.AddRange([string[]]@('--write', $target)) }
$scope = if ($All) { @('--all') } else { @('--project', $Project) }

$now = Invoke-PqTickets (@('mode') + $scope)
if ($now.code -ne 0) { Stop-Switch ($now.lines -join '; ') 2 }

Write-Host "ticket-switch: $($change -join ' ') for $(if ($All) { "all $($now.lines.Count) projects" } else { $Project })"
Write-Host 'modes now:'
$now.lines | ForEach-Object { Write-Host "  $_" }

if (-not $Apply) {
    Write-Host 'plan (nothing changed; -Apply does it):'
    if (-not $Back) { Write-Host '  1. refuse while a worker or a pass is alive, and while pqtickets evidence does not exit 0' }
    Write-Host "  2. pqtickets mode $($change -join ' ') $($scope -join ' ')"
    Write-Host '  3. pqtickets compare'
    exit 0
}

if (-not $Back) {
    $alive = Get-AliveWork
    if ($alive.Count -gt 0) {
        $alive | ForEach-Object { [Console]::Error.WriteLine("  alive: $_") }
        Stop-Switch 'refused - a worker or a pass is alive. Stop them first: pq stop -Level drain (a hand-started runner: end it in its window)' 1
    }
    $evidence = Invoke-PqTickets (@('evidence') + $(if ($Since) { @('--since', $Since) } else { @() }))
    $evidence.lines | ForEach-Object { Write-Host "  $_" }
    if ($evidence.code -ne 0) { Stop-Switch "refused - evidence exits $($evidence.code): $($evidence.lines | Select-Object -Last 1)" 1 }
}

$set = Invoke-PqTickets (@('mode') + $change.ToArray() + $scope)
$set.lines | ForEach-Object { Write-Host $_ }
if ($set.code -ne 0) { Stop-Switch 'the program refused the change' 2 }

$compare = Invoke-PqTickets @('compare')
Write-Host "comparison: $($compare.lines | Select-Object -Last 1)"

if (-not $Back) {
    $flags = @($(if ($Pick) { '-Pick program' }), $(if ($Write) { '-Write program' })) -join ' '
    $who = if ($All) { '-All' } else { "-Project $Project" }
    Write-Host "turn back: pwsh -NoProfile -File `"$PSCommandPath`" -Back $flags $who -Apply"
}
if ($compare.code -ne 0) { Stop-Switch 'the mode is set and the comparison found a difference' 1 }
exit 0
