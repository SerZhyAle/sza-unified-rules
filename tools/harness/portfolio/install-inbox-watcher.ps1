#requires -Version 7.0
<#
.SYNOPSIS
    Install (or remove) the inbox watcher and the periodic inbox drain.

.DESCRIPTION
    The always-on half of the phone-ticket inbox (S0046, CANONR-1109): a scheduled task that
      - starts PQShell.exe --daemon --stay-alive at the owner's logon (hosting both the control daemon and
        the inbox watcher in one process), and
      - repeats the same start every 5 minutes as a backstop: while a live daemon holds the inbox, the
        single-instance lock sends the extra start home with `exit 3`; a daemon that died is replaced.
    When -Standalone is passed or PQShell.exe is not found, the task falls back to the standalone resident
    PowerShell listener (watch-inbox.ps1).
    The task runs as the installing user, only when that user is logged on - the same trust boundary the
    rest of the PQ family uses.

    The inbox root is whatever watch-inbox.ps1 resolves (SZA_INBOX_ROOT, else C:\GD\SZA\ticket-inbox); pass
    -InboxRoot to pin it into the task's command line. The spool folders are created by the watcher itself
    on first start, the same way publish-projects.ps1 creates them.

    The manual form stays supported: pwsh -NoProfile -File watch-inbox.ps1 (a second start exits 3).
    A separate task runs drain-inbox.ps1 every 10 minutes and dispatches filed tickets through PQ.

.PARAMETER TaskName
    The name of the scheduled task ('SZA inbox watcher' by default).

.PARAMETER DrainTaskName
    The name of the periodic drain task ('SZA inbox drain' by default).

.PARAMETER InboxRoot
    Pinned into the task's command line; left out, the watcher uses SZA_INBOX_ROOT or the default root.

.PARAMETER RepeatMinutes
    The backstop interval (5 minutes).

.PARAMETER PqShellExe
    Explicit path to PQShell.exe for the integrated daemon mode (defaults to SZA_PQSHELL_EXE, the delivery
    folder's PQShell.exe, or gui/tmp/publish/PQShell.exe).

.PARAMETER Standalone
    Register the legacy standalone PowerShell listener (watch-inbox.ps1) instead of PQShell.exe --daemon.

.PARAMETER Uninstall
    Remove the task instead of registering it.

.PARAMETER DryRun
    Print what would run; write nothing.

.EXAMPLE
    pwsh -NoProfile -File install-inbox-watcher.ps1                # install (PQShell --daemon if present)
    pwsh -NoProfile -File install-inbox-watcher.ps1 -Standalone    # install standalone watch-inbox.ps1
    pwsh -NoProfile -File install-inbox-watcher.ps1 -Uninstall     # remove

.Exit codes
    0 the task was registered (or removed), or -DryRun printed the plan
    1 the registration failed
    2 the task to remove was not found
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$TaskName = 'SZA inbox watcher',
    [string]$DrainTaskName = 'SZA inbox drain',
    [string]$InboxRoot = '',
    [int]$RepeatMinutes = 5,
    [string]$PqShellExe = '',
    [switch]$Standalone,
    [switch]$Uninstall,
    [switch]$DryRun,
    [switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$watchScript = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'watch-inbox.ps1'))
$drainScript = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'drain-inbox.ps1'))
if ($RepeatMinutes -lt 1 -or $TaskName -eq $DrainTaskName -or -not [IO.File]::Exists($drainScript)) { # native-guard: runs before the library is loaded
    [Console]::Error.WriteLine('install-inbox-watcher: invalid interval or task names, or drain-inbox.ps1 is missing')
    exit 2
}
if (-not [IO.File]::Exists($watchScript)) { # native-guard: runs before the library is loaded
    [Console]::Error.WriteLine("install-inbox-watcher: watch-inbox.ps1 is not beside this script ($watchScript)")
    exit 1
}
. (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
$pwshExe = Find-SzaFileDoProgram -Name pwsh

if ($Uninstall) {
    if ($DryRun) { Write-Host "install-inbox-watcher: -DryRun - would unregister '$TaskName' and '$DrainTaskName'"; exit 0 }
    try {
        $found = @(@($TaskName, $DrainTaskName) | Where-Object { Get-ScheduledTask -TaskName $_ -ErrorAction SilentlyContinue })
        if ($found.Count -eq 0) {
            [Console]::Error.WriteLine('install-inbox-watcher: neither task exists')
            exit 2
        }
        foreach ($name in $found) { $null = Unregister-ScheduledTask -TaskName $name -Confirm:$false; Write-Host "install-inbox-watcher: task '$name' removed" }
        exit 0
    }
    catch {
        [Console]::Error.WriteLine("install-inbox-watcher: removing '$TaskName' failed: $($_.Exception.Message)")
        exit 1
    }
}

# Resolve PQShell.exe for the integrated daemon mode unless -Standalone is requested.
$resolvedPqShell = ''
$fallbackNote = ''
if (-not $Standalone) {
    if (-not [string]::IsNullOrWhiteSpace($PqShellExe)) {
        if (-not [IO.File]::Exists($PqShellExe)) { # native-guard: runs before invoking scheduler registration
            [Console]::Error.WriteLine("install-inbox-watcher: -PqShellExe not found: $PqShellExe")
            exit 2
        }
        $resolvedPqShell = [IO.Path]::GetFullPath($PqShellExe)
    }
    else {
        $deployRoot = if (-not [string]::IsNullOrWhiteSpace($env:SZA_DELIVERY_ROOT)) { [IO.Path]::GetFullPath($env:SZA_DELIVERY_ROOT) } else { 'C:\GD\tc\SZA\_APP' }
        $candidates = @(
            $env:SZA_PQSHELL_EXE,
            (Join-Path $deployRoot 'PQShell.exe'),
            (Join-Path $PSScriptRoot 'gui\tmp\publish\PQShell.exe')
        ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        foreach ($cand in $candidates) {
            if ([IO.File]::Exists($cand)) { $resolvedPqShell = [IO.Path]::GetFullPath($cand); break } # native-guard: candidate probe
        }
        if (-not $resolvedPqShell) {
            $fallbackNote = 'install-inbox-watcher: PQShell.exe not found; falling back to standalone watch-inbox.ps1'
        }
    }
}

$useDaemonMode = (-not $Standalone) -and (-not [string]::IsNullOrWhiteSpace($resolvedPqShell))
if ($useDaemonMode) {
    $taskExe = $resolvedPqShell
    $argument = '--daemon --stay-alive'
    if ($InboxRoot) { $argument += " --inbox-root `"$InboxRoot`"" }
    $display = "at logon, and the same PQShell daemon start every $RepeatMinutes min as the backstop: `"$taskExe`" $argument"
    $taskDescription = "S0046 / CANONR-1109: runs the PQShell control daemon (--daemon --stay-alive) which hosts the phone-ticket inbox watcher inside the single PQShell service. Resident at logon; the repeating trigger re-arms it every $RepeatMinutes minutes."
    $manual = "& `"$taskExe`" $argument"
}
else {
    # Standalone fallback: the watcher, hidden, its window never stealing focus at logon.
    $taskExe = $pwshExe
    $argument = "-NoProfile -WindowStyle Hidden -File `"$watchScript`""
    if ($InboxRoot) { $argument += " -InboxRoot `"$InboxRoot`"" }
    $display = "at logon, and the same resident start every $RepeatMinutes min as the backstop: pwsh $argument"
    $taskDescription = "S0046: watches the phone-ticket inbox and files each packet as a Draft ticket through spec-draft. Resident at logon; the repeating trigger re-arms it every $RepeatMinutes minutes."
    $manual = "pwsh -NoProfile -File `"$watchScript`""
    if ($InboxRoot) { $manual += " -InboxRoot `"$InboxRoot`"" }
}
$drainArgument = "-NoProfile -WindowStyle Hidden -File `"$drainScript`""
if ($InboxRoot) { $drainArgument += " -InboxRoot `"$InboxRoot`"" }

if ($DryRun) {
    if ($fallbackNote) { Write-Host $fallbackNote }
    Write-Host "install-inbox-watcher: -DryRun - would register the task '$TaskName', $display"
    Write-Host "install-inbox-watcher: -DryRun - would register '$DrainTaskName' every 10 min: pwsh $drainArgument"
    exit 0
}

$action = New-ScheduledTaskAction -Execute $taskExe -Argument $argument
$atLogon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
# The repetition duration must be bounded: [TimeSpan]::MaxValue writes P99999999D.., which the task schema
# rejects ("out of range"). Ten years of backstops, renewed by the next run of this installer.
$backstop = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $RepeatMinutes) -RepetitionDuration (New-TimeSpan -Days 3650)
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew
# No execution time limit: the resident instance IS the listener (a default 3-day limit would end it; the
# task holds ONE action, the resident start; the repeating trigger serves as the backstop through the
# single-instance lock - a redundant start exits 3, a dead watcher is replaced in full).
try { $settings.ExecutionTimeLimit = 'PT0S' } catch { }

try {
    if ($fallbackNote) { Write-Host $fallbackNote }
    $null = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger @($atLogon, $backstop) -Settings $settings -Description $taskDescription
    # conhost --headless: a run every 10 minutes must not flash a console window.
    $drainAction = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\conhost.exe') -Argument "--headless `"$pwshExe`" $drainArgument"
    $drainTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 10) -RepetitionDuration (New-TimeSpan -Days 3650)
    $null = Register-ScheduledTask -TaskName $DrainTaskName -Action $drainAction -Trigger $drainTrigger -Settings $settings -Description 'S0047: ingests and dispatches incoming tickets through named PQ starts every 10 minutes.'
    Write-Host "install-inbox-watcher: task '$DrainTaskName' registered - every 10 min"
    Write-Host "install-inbox-watcher: task '$TaskName' registered - $display"
    Write-Host "install-inbox-watcher: the listener starts at the next logon; start it now with:"
    Write-Host "  $manual"
    exit 0
}
catch {
    [Console]::Error.WriteLine("install-inbox-watcher: registering '$TaskName' failed: $($_.Exception.Message)")
    [Console]::Error.WriteLine("The manual form works without a task: pwsh -NoProfile -File `"$watchScript`"")
    exit 1
}
