#requires -Version 7.0
<#
.SYNOPSIS
    Install (or remove) the daily scheduled watch task for store reviews/crashes, forum threads, and release probes.

.DESCRIPTION
    Registers a user-level Windows Scheduled Task that runs the daily portfolio watch routine once per day
    at the configured local time (default 09:00), with StartWhenAvailable so a missed run executes after
    wake/logon. Runs as the current user while they are signed in, without a window.

    When the script has an -OncePerDay switch, the task starts again every hour for -RepeatHours hours: such a start ends at
    once when the day is already read, and reads only what was missing otherwise (the browser was closed at 09:00).

.PARAMETER TaskName
    The name of the scheduled task ('SZA daily watch' by default).

.PARAMETER At
    Daily local clock time in HH:mm format ('09:00' by default).

.PARAMETER ScriptPath
    Optional path to the daily routine script to execute. Defaults to `tools/daily-watch.ps1`.

.PARAMETER RepeatHours
    For how many hours after -At the task starts again each hour (default 6, 0 for a single start, at most 23).

.PARAMETER Uninstall
    Remove the scheduled task instead of registering it.

.PARAMETER DryRun
    Print what would run; write nothing.

.PARAMETER Help
    Print help text and exit 0.

.EXAMPLE
    pwsh -NoProfile -File install-daily-routine.ps1                # install daily at 09:00
    pwsh -NoProfile -File install-daily-routine.ps1 -At 10:30      # install daily at 10:30
    pwsh -NoProfile -File install-daily-routine.ps1 -Uninstall     # remove

.Exit codes
    0 the task was registered (or removed), or -DryRun printed the plan
    1 the registration failed
    2 invalid arguments or the task to remove was not found
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string] $TaskName = 'SZA daily watch',
    [string] $At = '09:00',
    [string] $ScriptPath = '',
    [int] $RepeatHours = 6,
    [switch] $Uninstall,
    [switch] $DryRun,
    [switch] $Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($TaskName) -or $At -notmatch '^(?:[01]\d|2[0-3]):[0-5]\d$') {
    [Console]::Error.WriteLine("install-daily-routine: invalid TaskName or -At '$At' (expected HH:mm)")
    exit 2
}
if ($RepeatHours -lt 0 -or $RepeatHours -gt 23) {
    [Console]::Error.WriteLine("install-daily-routine: invalid -RepeatHours $RepeatHours (expected 0 to 23)")
    exit 2
}

$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
if ([string]::IsNullOrWhiteSpace($ScriptPath)) {
    $ScriptPath = Join-Path $repoRoot 'tools/daily-watch.ps1'
}
$targetScript = [IO.Path]::GetFullPath($ScriptPath)
if (-not $Uninstall -and -not [IO.File]::Exists($targetScript)) { # native-guard: runs before the library is loaded
    [Console]::Error.WriteLine("install-daily-routine: target script not found ($targetScript)")
    exit 1
}

. (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
$pwshExe = Find-SzaFileDoProgram -Name pwsh

if ($Uninstall) {
    if ($DryRun) {
        Write-Host "install-daily-routine: -DryRun - would unregister '$TaskName'"
        exit 0
    }
    try {
        $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if (-not $existing) {
            [Console]::Error.WriteLine("install-daily-routine: task '$TaskName' does not exist")
            exit 2
        }
        $null = Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host "install-daily-routine: task '$TaskName' removed"
        exit 0
    } catch {
        [Console]::Error.WriteLine("install-daily-routine: removing '$TaskName' failed: $($_.Exception.Message)")
        exit 1
    }
}

$once = (Get-Command -Name $targetScript).Parameters.ContainsKey('OncePerDay')
if (-not $once) { $RepeatHours = 0 }
# A headless console host shows no window at all; -WindowStyle Hidden alone still flashes one and takes the focus.
$conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
$argument = "--headless `"$pwshExe`" -NoProfile -File `"$targetScript`" -Quiet$(if ($once) { ' -OncePerDay' })"
$when = "daily at $At$(if ($RepeatHours) { ", again each hour for $RepeatHours h until the day is read" })"
. (Join-Path $PSScriptRoot 'lib/paths.ps1')
$workDir = Split-Path -Parent $targetScript
try { $pqRoot = Get-PqRoot; if (Test-SzaFileDoPath -Path $pqRoot -PathType Container -DotNet) { $workDir = $pqRoot } } catch { Write-Verbose 'no portfolio root, the task starts beside its script' }
if ($DryRun) {
    Write-Host "install-daily-routine: -DryRun - would register '$TaskName' ${when}: conhost $argument (in $workDir)"
    exit 0
}

try {
    $action = New-ScheduledTaskAction -Execute $conhost -Argument $argument -WorkingDirectory $workDir
    $trigger = New-ScheduledTaskTrigger -Daily -At $At
    if ($RepeatHours) {
        # A daily trigger takes no repetition parameter, so the pattern comes from a one-time trigger.
        $trigger.Repetition = (New-ScheduledTaskTrigger -Once -At $At -RepetitionInterval (New-TimeSpan -Hours 1) -RepetitionDuration (New-TimeSpan -Hours $RepeatHours)).Repetition
    }
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 2)
    $description = if ($PSBoundParameters.ContainsKey('ScriptPath')) { "Daily run of $(Split-Path -Leaf $targetScript)." }
    else { 'Daily read-only watch: store consoles, reviews, ratings, crashes, forum threads, release probes and external waits (CANONR-0409, CANONR-0425).' }
    $null = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Force -Description $description
    Write-Host "install-daily-routine: task '$TaskName' registered - $when"
    Write-Host "install-daily-routine: manual test run:"
    Write-Host "  pwsh -NoProfile -File `"$targetScript`""
    exit 0
} catch {
    [Console]::Error.WriteLine("install-daily-routine: registering '$TaskName' failed: $($_.Exception.Message)")
    [Console]::Error.WriteLine("The manual form works without a task: pwsh -NoProfile -File `"$targetScript`"")
    exit 1
}
