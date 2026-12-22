<#
.SYNOPSIS
    Install (or remove) the timer that snapshots every registered repository (snapshot-repos.ps1, CANONR-0682).
.DESCRIPTION
    A user-level Windows Scheduled Task with no window. Registering an existing name replaces its action.
    The task runs the script beside this one, so install it from the checkout the robots run.
#>
param(
    [int]$EveryMinutes = 15,
    [string]$TaskName = 'SZA git autosnapshot',
    [switch]$Uninstall
)
$ErrorActionPreference = 'Stop'
if ($Uninstall) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false; "removed '$TaskName'"; exit 0 }
$pwsh = (Get-Command pwsh).Source
$script = Join-Path $PSScriptRoot 'snapshot-repos.ps1'
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" -Argument "--headless `"$pwsh`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`""
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $EveryMinutes)
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -MultipleInstances IgnoreNew -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
$null = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Force
"installed '$TaskName': every $EveryMinutes min, $script"
