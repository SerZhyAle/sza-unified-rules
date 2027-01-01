#requires -Version 7.0
<#
.SYNOPSIS
    Register (or remove) the logon task that runs the resident ticket store, `pqtickets serve`.

.DESCRIPTION
    The task starts the delivered pqtickets.exe without a window at the current user's logon, without elevation and
    without a time limit, and starts it once now. The program refuses a second instance and replaces itself when a
    newer build is delivered. `pqtickets stop` ends it until the next logon.

    It also writes the `relay` object (contract LOCAL-RELAY) into cli-settings.json of FileDO, so every agent session
    with the FileDO MCP server has the function `tickets`: help, search, get, chain, now, draft, status. Every other
    setting is kept. The relay of another program is not replaced. A computer without FileDO gets the task only.

.PARAMETER Remove
    Remove the task, stop a running program and take the relay setting of this program out.

.PARAMETER RelayOnly
    Write (or with -Remove take out) the relay setting only; the task and the program are not touched.

.PARAMETER DryRun
    Print what would run; change nothing.

.EXAMPLE
    pwsh -NoProfile -File install-ticket-engine.ps1
    pwsh -NoProfile -File install-ticket-engine.ps1 -RelayOnly
    pwsh -NoProfile -File install-ticket-engine.ps1 -Remove

.Exit codes
    0 done, or -DryRun printed the plan
    1 the registration, the start or the relay setting failed, or FileDO already relays to another program
    2 the program is not delivered, or the task to remove was not found
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$TaskName = 'SZA PQ Ticket Store',
    [switch]$Remove,
    [switch]$RelayOnly,
    [switch]$DryRun,
    [switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib/paths.ps1')
. (Join-Path $PSScriptRoot 'lib/delivery.ps1')
. (Join-Path $PSScriptRoot '../lib/ticket-engine.ps1')
$exe = Join-Path (Get-PqDeliveryRoot) 'pqtickets.exe'
$relayName = 'tickets'

# The relay object an agent's function comes from. No path of this folder stands in it: it outlives this copy.
function New-TicketRelay {
    return [ordered]@{
        name           = $relayName
        title          = 'Ticket store'
        description    = 'Tickets of every project, instead of a shell: search {words, project, status}, get, now and chain {id as <key>:<id>}, draft {project, slug, text, dedup} - a new ticket with the words kept unchanged, status {id, status, note}. help lists every argument.'
        pipe           = Get-SzaTicketPipeName
        notRunning     = "The ticket program is not running. Use the scripts of the harness: portfolio/spec-draft.ps1 for a new ticket, spec_catalog/update.ps1 for a status. Start the program: pqtickets serve, or the task '$TaskName'."
        connectMs      = 2000
        timeoutSeconds = 180
    }
}

# Writes the relay setting, or takes it out. $true when it is as wanted.
function Set-TicketRelay([switch]$Out) {
    $folder = if ($env:FILEDO_STATE_DIR) { $env:FILEDO_STATE_DIR } else { Join-Path $env:LOCALAPPDATA 'FileDO\state' }
    $path = Join-Path $folder 'cli-settings.json'
    if (-not [IO.Directory]::Exists($folder)) {
        Write-Host "install-ticket-engine: no relay setting - FileDO has no folder $folder on this computer"
        return $true
    }
    $root = [Text.Json.Nodes.JsonObject]::new()
    if ([IO.File]::Exists($path)) {
        try { $root = [Text.Json.Nodes.JsonNode]::Parse([IO.File]::ReadAllText($path)) -as [Text.Json.Nodes.JsonObject] }
        catch { $root = $null }
        if ($null -eq $root) {
            [Console]::Error.WriteLine("install-ticket-engine: $path is not a JSON object - left as it is")
            return $false
        }
    }
    $now = $root['relay']
    $wanted = [Text.Json.Nodes.JsonNode]::Parse((New-TicketRelay | ConvertTo-Json))
    if ($null -ne $now -and "$($now['pipe'])" -notlike 'pqtickets-*') {
        if ($Out) { return $true }
        [Console]::Error.WriteLine("install-ticket-engine: FileDO already relays to '$($now['name'])' ($path) and it has one relay only - left as it is")
        return $false
    }
    $same = if ($Out) { $null -eq $now } else { [Text.Json.Nodes.JsonNode]::DeepEquals($now, $wanted) }
    if ($same) { Write-Host "install-ticket-engine: relay setting unchanged in $path"; return $true }
    $what = if ($Out) { "relay '$relayName' taken out of" } else { "relay '$relayName' written into" }
    if ($DryRun) { Write-Host "install-ticket-engine: -DryRun - $what $path"; return $true }
    if ($Out) { $null = $root.Remove('relay') } else { $root['relay'] = $wanted }
    # FileDO refuses to write inside its own data folder, so the file is replaced here, whole.
    $part = Join-Path $folder ".cli-settings-$([guid]::NewGuid().ToString('N')).tmp"
    try {
        $options = [Text.Json.JsonSerializerOptions]::new()
        $options.WriteIndented = $true
        $options.Encoder = [Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
        [IO.File]::WriteAllText($part, $root.ToJsonString($options) + "`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::Move($part, $path, $true)
    }
    finally { if ([IO.File]::Exists($part)) { [IO.File]::Delete($part) } }
    Write-Host "install-ticket-engine: $what $path"
    return $true
}

if ($RelayOnly) {
    if (Set-TicketRelay -Out:$Remove) { exit 0 }
    exit 1
}

if ($Remove) {
    if ($DryRun) {
        Write-Host "install-ticket-engine: -DryRun - would unregister '$TaskName' and stop the program"
        $null = Set-TicketRelay -Out
        exit 0
    }
    $relayDone = Set-TicketRelay -Out
    if (-not (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)) {
        [Console]::Error.WriteLine("install-ticket-engine: the task '$TaskName' does not exist")
        exit 2
    }
    if ([IO.File]::Exists($exe)) { & $exe stop | Out-Host }
    $null = Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "install-ticket-engine: task '$TaskName' removed"
    if (-not $relayDone) { exit 1 }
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
    $null = Set-TicketRelay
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
    if (-not (Set-TicketRelay)) { exit 1 }
    exit 0
}
catch {
    [Console]::Error.WriteLine("install-ticket-engine: registering '$TaskName' failed: $($_.Exception.Message)")
    exit 1
}
