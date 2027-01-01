#requires -Version 7.0
<#
.SYNOPSIS
    Register (or remove) the logon task that runs the resident ticket store, `pqtickets serve`.

.DESCRIPTION
    The task starts the delivered pqtickets.exe without a window at the current user's logon, without elevation and
    without a time limit, and starts it once now. The program refuses a second instance and replaces itself when a
    newer build is delivered. `pqtickets stop` ends it until the next logon.

.PARAMETER Remove
    Remove the task and stop a running program.

.PARAMETER DryRun
    Print what would run; change nothing.

.EXAMPLE
    pwsh -NoProfile -File install-ticket-engine.ps1
    pwsh -NoProfile -File install-ticket-engine.ps1 -Remove

.Exit codes
    0 done, or -DryRun printed the plan
    1 the registration or the start failed
    2 the program is not delivered, or the task to remove was not found
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$TaskName = 'SZA PQ Ticket Store',
    [switch]$Remove,
    [switch]$DryRun,
    [switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib/paths.ps1')
. (Join-Path $PSScriptRoot 'lib/delivery.ps1')
$exe = Join-Path (Get-PqDeliveryRoot) 'pqtickets.exe'

if ($Remove) {
    if ($DryRun) { Write-Host "install-ticket-engine: -DryRun - would unregister '$TaskName' and stop the program"; exit 0 }
    if (-not (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)) {
        [Console]::Error.WriteLine("install-ticket-engine: the task '$TaskName' does not exist")
        exit 2
    }
    if ([IO.File]::Exists($exe)) { & $exe stop | Out-Host }
    $null = Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "install-ticket-engine: task '$TaskName' removed"
    exit 0
}

if (-not [IO.File]::Exists($exe)) {
    [Console]::Error.WriteLine("install-ticket-engine: $exe is not delivered - run gui/tickets/build.ps1 publish -Configuration Release")
    exit 2
}

# conhost --headless: the program must not show a console window.
$conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
$argument = "--headless `"$exe`" serve"
if ($DryRun) {
    Write-Host "install-ticket-engine: -DryRun - would register '$TaskName' at logon: $conhost $argument"
    exit 0
}
try {
    $action = New-ScheduledTaskAction -Execute $conhost -Argument $argument
    $atLogon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    # Priority 5 is the normal class; the default of 7 starts a program below normal.
    $settings = New-ScheduledTaskSettingsSet -Priority 5 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)
    $null = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $atLogon -Settings $settings -Force -Description 'Keeps the ticket store of PQShell loaded and answering on a local pipe.'
    Start-ScheduledTask -TaskName $TaskName
    Write-Host "install-ticket-engine: task '$TaskName' registered at logon and started"
    exit 0
}
catch {
    [Console]::Error.WriteLine("install-ticket-engine: registering '$TaskName' failed: $($_.Exception.Message)")
    exit 1
}
