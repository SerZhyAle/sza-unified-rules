#requires -Version 7.0
<#
.SYNOPSIS
    Install (or remove) the periodic scheduled task that refreshes portfolio project statistics.

.DESCRIPTION
    Registers a user-level Windows Scheduled Task that runs `project-stats-daily.ps1 -Quiet`
    at a repeating interval (default every 30 minutes), with StartWhenAvailable so a missed run
    executes after wake/logon. Runs headless while the user is signed in.

.PARAMETER TaskName
    The name of the scheduled task ('SZA project stats' by default).

.PARAMETER EveryMinutes
    Repetition interval in minutes (5 to 1440, default 30).

.PARAMETER Uninstall
    Remove the scheduled task instead of registering it.

.PARAMETER DryRun
    Print what would run; write nothing.

.PARAMETER Help
    Print help text and exit 0.

.EXAMPLE
    pwsh -NoProfile -File install-project-stats.ps1                    # install every 30 min
    pwsh -NoProfile -File install-project-stats.ps1 -EveryMinutes 60   # install every 60 min
    pwsh -NoProfile -File install-project-stats.ps1 -Uninstall         # remove

.Exit codes
    0 the task was registered (or removed), or -DryRun printed the plan
    1 the registration failed
    2 invalid arguments or the task to remove was not found
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string] $TaskName = 'SZA project stats',
    [int] $EveryMinutes = 30,
    [switch] $Uninstall,
    [switch] $DryRun,
    [switch] $Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($TaskName) -or $EveryMinutes -lt 5 -or $EveryMinutes -gt 1440) {
    [Console]::Error.WriteLine("install-project-stats: invalid TaskName or -EveryMinutes $EveryMinutes (expected 5 to 1440)")
    exit 2
}

$dailyScript = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'project-stats-daily.ps1'))
if (-not $Uninstall -and -not [IO.File]::Exists($dailyScript)) { # native-guard: runs before the library is loaded
    [Console]::Error.WriteLine("install-project-stats: project-stats-daily.ps1 not found ($dailyScript)")
    exit 1
}

. (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
$pwshExe = Find-SzaFileDoProgram -Name pwsh

if ($Uninstall) {
    if ($DryRun) {
        Write-Host "install-project-stats: -DryRun - would unregister '$TaskName'"
        exit 0
    }
    try {
        $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if (-not $existing) {
            [Console]::Error.WriteLine("install-project-stats: task '$TaskName' does not exist")
            exit 2
        }
        $null = Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host "install-project-stats: task '$TaskName' removed"
        exit 0
    } catch {
        [Console]::Error.WriteLine("install-project-stats: removing '$TaskName' failed: $($_.Exception.Message)")
        exit 1
    }
}

# A headless console host shows no window at all; -WindowStyle Hidden alone still flashes one and takes the focus.
$conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
$argument = "--headless `"$pwshExe`" -NoProfile -File `"$dailyScript`" -Quiet"
. (Join-Path $PSScriptRoot 'lib/paths.ps1')
$workDir = Split-Path -Parent $dailyScript
try { $pqRoot = Get-PqRoot; if (Test-SzaFileDoPath -Path $pqRoot -PathType Container -DotNet) { $workDir = $pqRoot } } catch { Write-Verbose 'no portfolio root, the task starts beside project-stats-daily.ps1' }

if ($DryRun) {
    Write-Host "install-project-stats: -DryRun - would register '$TaskName' every $EveryMinutes min: conhost $argument (in $workDir)"
    exit 0
}

try {
    $action = New-ScheduledTaskAction -Execute $conhost -Argument $argument -WorkingDirectory $workDir
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $EveryMinutes)
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15)
    $null = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Force -Description `
        "Periodic read-only update of portfolio project statistics (project-stats-history.json and project-stats.html)."
    Write-Host "install-project-stats: task '$TaskName' registered - every $EveryMinutes min"
    Write-Host "install-project-stats: manual update command:"
    Write-Host "  pwsh -NoProfile -File `"$dailyScript`""
    exit 0
} catch {
    [Console]::Error.WriteLine("install-project-stats: registering '$TaskName' failed: $($_.Exception.Message)")
    [Console]::Error.WriteLine("The manual form works without a task: pwsh -NoProfile -File `"$dailyScript`"")
    exit 1
}
