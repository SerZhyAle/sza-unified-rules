#requires -Version 7.0
<#
.SYNOPSIS
    Keep PQ Control Panel (PQShellModern.exe) running, and install (or remove) the task that does it.

.DESCRIPTION
    The remote bridge the phone connects to lives inside the running panel: it listens only while the panel runs
    (in the notification area or with its window open), and only when External control is switched on. The
    scheduled task starts the panel in the notification area at the owner's logon and repeats the same check every few minutes, so a closed or crashed panel
    comes back. This script never touches the External control switch.

.PARAMETER Ensure
    Start the panel when it is not running (what the task itself calls). Without -Ensure or -Uninstall the
    script registers the task.

.PARAMETER Show
    With -Ensure: restore the panel window and bring it to the front.

.PARAMETER RestartStale
    With -Ensure: close and start again a panel that started before its exe was last written. The panel is asked
    to quit (and, when it does not, its window is closed), never killed; embedded terminal sessions end with it.

.PARAMETER RepeatMinutes
    The backstop interval (2 minutes).

.PARAMETER Uninstall
    Remove the task. A running panel is left alone.

.PARAMETER DryRun
    Print what would run; change nothing.

.EXAMPLE
    pwsh -NoProfile -File install-pqshell-autostart.ps1              # register the task
    pwsh -NoProfile -File install-pqshell-autostart.ps1 -Ensure -Show
    pwsh -NoProfile -File install-pqshell-autostart.ps1 -Uninstall

.Exit codes
    0 done, or -DryRun printed the plan
    1 the registration or the start failed
    2 the panel is not delivered, or the task to remove was not found
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$TaskName = 'SZA PQ Control Panel',
    [int]$RepeatMinutes = 2,
    [switch]$Ensure,
    [switch]$Show,
    [switch]$RestartStale,
    [switch]$Uninstall,
    [switch]$DryRun,
    [switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')

$deployRoot = if (-not [string]::IsNullOrWhiteSpace($env:SZA_DELIVERY_ROOT)) { [IO.Path]::GetFullPath($env:SZA_DELIVERY_ROOT) } else { 'C:\GD\tc\SZA\_APP' }
$panelExe = Join-Path $deployRoot 'PQShellModern.exe'

# The GUI instances only: a CLI verb, a stage verification or the headless server is not the panel.
function Get-PanelProcess {
    foreach ($record in @(Get-SzaFileDoProcesses -Name 'PQShellModern.exe' -Details)) {
        if ([string]$record.CommandLine -match '(?i)\s(--json|--result|--stage-verify|--remote-server)\b') { continue }
        $process = Get-Process -Id $record.ProcessId -ErrorAction SilentlyContinue
        if ($process) { $process }
    }
}

function Show-Panel([Diagnostics.Process]$Process) {
    for ($i = 0; $i -lt 20 -and $Process.MainWindowHandle -eq [IntPtr]::Zero; $i++) {
        Wait-SzaFileDoDuration -Duration '250ms'
        $Process.Refresh()
    }
    # No window: the panel is in the notification area, and a second launch asks it to come out.
    if ($Process.MainWindowHandle -eq [IntPtr]::Zero) { $null = Start-Process -FilePath $panelExe -WorkingDirectory $deployRoot; return }
    Add-Type -Namespace Sza -Name PanelWindow -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool ShowWindowAsync(System.IntPtr window, int command);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr window);
'@
    $null = [Sza.PanelWindow]::ShowWindowAsync($Process.MainWindowHandle, 9)
    $null = [Sza.PanelWindow]::SetForegroundWindow($Process.MainWindowHandle)
}

if ($Uninstall) {
    if ($DryRun) { Write-Host "install-pqshell-autostart: -DryRun - would unregister '$TaskName'"; exit 0 }
    if (-not (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)) {
        [Console]::Error.WriteLine("install-pqshell-autostart: the task '$TaskName' does not exist")
        exit 2
    }
    $null = Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "install-pqshell-autostart: task '$TaskName' removed"
    exit 0
}

if (-not (Test-SzaFileDoPath -Path $panelExe -PathType Leaf)) {
    [Console]::Error.WriteLine("install-pqshell-autostart: $panelExe is not delivered - run gui/modern/build.ps1 publish -Configuration Release")
    exit 2
}

if ($Ensure) {
    $running = @(Get-PanelProcess)
    if ($RestartStale -and $running.Count -gt 0) {
        $written = [IO.File]::GetLastWriteTime($panelExe)
        foreach ($process in @($running | Where-Object { $_.StartTime -lt $written })) {
            if ($DryRun) { Write-Host "install-pqshell-autostart: -DryRun - would restart the panel (pid $($process.Id))"; continue }
            # A panel in the notification area has no window to close; one older than the tray ignores --quit.
            $null = Start-Process -FilePath $panelExe -ArgumentList '--quit' -WorkingDirectory $deployRoot -PassThru -Wait
            $null = $process.WaitForExit(8000)
            $process.Refresh()
            # One close per window: a secondary window may be the current main window.
            for ($i = 0; $i -lt 10 -and -not $process.HasExited; $i++) {
                $null = $process.CloseMainWindow()
                $null = $process.WaitForExit(1500)
                $process.Refresh()
            }
            if (-not $process.HasExited) { Write-Warning "The old panel (pid $($process.Id)) did not close. Close it and run this again." }
        }
        $running = @(Get-PanelProcess)
    }
    if ($running.Count -eq 0) {
        if ($DryRun) { Write-Host "install-pqshell-autostart: -DryRun - would start $panelExe"; exit 0 }
        # A variable, not a switch: a panel built before the tray would read an unknown switch as a CLI verb and exit.
        $env:SZA_PQSHELL_TRAY = if ($Show) { $null } else { '1' }
        $style = if ($Show) { 'Normal' } else { 'Minimized' }
        $started = Start-Process -FilePath $panelExe -WorkingDirectory $deployRoot -WindowStyle $style -PassThru
        Write-Host "install-pqshell-autostart: panel started (pid $($started.Id))"
        if ($Show) { Show-Panel $started }
        exit 0
    }
    if ($Show -and -not $DryRun) { Show-Panel $running[0] }
    exit 0
}

# conhost --headless: the repeating check must not flash a console window.
$conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
$argument = "--headless `"$(Find-SzaFileDoProgram -Name pwsh)`" -NoProfile -NonInteractive -File `"$PSCommandPath`" -Ensure"
if ($DryRun) {
    Write-Host "install-pqshell-autostart: -DryRun - would register '$TaskName' at logon and every $RepeatMinutes min: $conhost $argument"
    exit 0
}
try {
    $action = New-ScheduledTaskAction -Execute $conhost -Argument $argument
    $atLogon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $backstop = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $RepeatMinutes) -RepetitionDuration (New-TimeSpan -Days 3650)
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew
    $null = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger @($atLogon, $backstop) -Settings $settings -Force -Description 'Keeps PQ Control Panel running so the phone can reach this PC.'
    Write-Host "install-pqshell-autostart: task '$TaskName' registered - at logon and every $RepeatMinutes min"
    exit 0
}
catch {
    [Console]::Error.WriteLine("install-pqshell-autostart: registering '$TaskName' failed: $($_.Exception.Message)")
    exit 1
}
