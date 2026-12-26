#requires -Version 7.0
<#
.SYNOPSIS
    Install (or remove) the weekly scheduled task that refreshes the PQ HTML usage & success charts.

.DESCRIPTION
    Registers a user-level Windows Scheduled Task that runs `pq.ps1 charts -NoOpen` once a week
    at the configured day and local clock time (default Sunday 09:30), with StartWhenAvailable so
    a missed run executes after wake/logon. Runs headless while the user is signed in.

.PARAMETER TaskName
    The name of the scheduled task ('SZA weekly usage charts' by default).

.PARAMETER DayOfWeek
    Day of week for the weekly refresh ('Sunday' by default). Ignored when -Daily is set.

.PARAMETER Daily
    Run daily at -At instead of once per week.

.PARAMETER EveryMinutes
    Run repeatedly every N minutes (5 to 1440) instead of weekly/daily. Overrides -DayOfWeek, -Daily, and -At.

.PARAMETER At
    Local clock time in HH:mm format ('09:30' by default).

.PARAMETER Out
    Optional custom output HTML path passed to `pq charts -Out`.

.PARAMETER Uninstall
    Remove the scheduled task instead of registering it.

.PARAMETER DryRun
    Print what would run; write nothing.

.PARAMETER Help
    Print help text and exit 0.

.EXAMPLE
    pwsh -NoProfile -File install-weekly-charts.ps1                    # install weekly Sunday 09:30
    pwsh -NoProfile -File install-weekly-charts.ps1 -DayOfWeek Monday -At 08:45
    pwsh -NoProfile -File install-weekly-charts.ps1 -Uninstall         # remove

.Exit codes
    0 the task was registered (or removed), or -DryRun printed the plan
    1 the registration failed
    2 invalid arguments or the task to remove was not found
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string] $TaskName = 'SZA weekly usage charts',
    [ValidateSet('Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday')]
    [string] $DayOfWeek = 'Sunday',
    [switch] $Daily,
    [int] $EveryMinutes = 0,
    [string] $At = '09:30',
    [string] $Out = '',
    [switch] $Uninstall,
    [switch] $DryRun,
    [switch] $Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($TaskName) -or $At -notmatch '^(?:[01]\d|2[0-3]):[0-5]\d$') {
    [Console]::Error.WriteLine("install-weekly-charts: invalid TaskName or -At '$At' (expected HH:mm)")
    exit 2
}
if ($EveryMinutes -ne 0 -and ($EveryMinutes -lt 5 -or $EveryMinutes -gt 1440)) {
    [Console]::Error.WriteLine("install-weekly-charts: invalid -EveryMinutes $EveryMinutes (expected 5 to 1440)")
    exit 2
}

$pqScript = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'pq.ps1'))
if (-not $Uninstall -and -not [IO.File]::Exists($pqScript)) { # native-guard: runs before the library is loaded
    [Console]::Error.WriteLine("install-weekly-charts: pq.ps1 not found ($pqScript)")
    exit 1
}

. (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
$pwshExe = Find-SzaFileDoProgram -Name pwsh

if ($Uninstall) {
    if ($DryRun) {
        Write-Host "install-weekly-charts: -DryRun - would unregister '$TaskName'"
        exit 0
    }
    try {
        $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if (-not $existing) {
            [Console]::Error.WriteLine("install-weekly-charts: task '$TaskName' does not exist")
            exit 2
        }
        $null = Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host "install-weekly-charts: task '$TaskName' removed"
        exit 0
    } catch {
        [Console]::Error.WriteLine("install-weekly-charts: removing '$TaskName' failed: $($_.Exception.Message)")
        exit 1
    }
}

# A headless console host shows no window at all; -WindowStyle Hidden alone still flashes one and takes the focus.
$conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
$outArg = if (-not [string]::IsNullOrWhiteSpace($Out)) { " -Out `"$([IO.Path]::GetFullPath($Out))`"" } else { '' }
$argument = "--headless `"$pwshExe`" -NoProfile -File `"$pqScript`" charts -NoOpen$outArg"
$when = if ($EveryMinutes -gt 0) { "every $EveryMinutes min" } elseif ($Daily) { "daily at $At" } else { "weekly on $DayOfWeek at $At" }
. (Join-Path $PSScriptRoot 'lib/paths.ps1')
$workDir = Split-Path -Parent $pqScript
try { $pqRoot = Get-PqRoot; if (Test-SzaFileDoPath -Path $pqRoot -PathType Container -DotNet) { $workDir = $pqRoot } } catch { Write-Verbose 'no portfolio root, the task starts beside pq.ps1' }

if ($DryRun) {
    Write-Host "install-weekly-charts: -DryRun - would register '$TaskName' ${when}: conhost $argument (in $workDir)"
    exit 0
}

try {
    $action = New-ScheduledTaskAction -Execute $conhost -Argument $argument -WorkingDirectory $workDir
    $trigger = if ($EveryMinutes -gt 0) {
        New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $EveryMinutes)
    } elseif ($Daily) {
        New-ScheduledTaskTrigger -Daily -At $At
    } else {
        New-ScheduledTaskTrigger -Weekly -DaysOfWeek $DayOfWeek -At $At
    }
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15)
    $null = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Force -Description `
        "Weekly read-only update of the PQ provider/model/project usage and status-change HTML charts."
    Write-Host "install-weekly-charts: task '$TaskName' registered - $when"
    Write-Host "install-weekly-charts: manual update command:"
    Write-Host "  pwsh -NoProfile -File `"$pqScript`" charts -NoOpen$outArg"
    exit 0
} catch {
    [Console]::Error.WriteLine("install-weekly-charts: registering '$TaskName' failed: $($_.Exception.Message)")
    [Console]::Error.WriteLine("The manual form works without a task: pwsh -NoProfile -File `"$pqScript`" charts -NoOpen$outArg")
    exit 1
}
