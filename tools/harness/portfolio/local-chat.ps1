#requires -Version 7.0
<#
.SYNOPSIS
    The owner's window to the local models (CANONR-1524): an interactive Claude Code session in a project folder, with
    the environment of the registry's `local` record.

.DESCRIPTION
    The model reads freely; every file edit and every command asks for consent in the window, whatever the owner's own
    settings allow. While the window is open the robots do not take the provider and go to the next one; a pass that
    already runs on it finishes first, and the window waits for it. A server that does not answer is started through
    %USERPROFILE%\.sza\local-llm\local-llm.ps1 and is left running when the window closes.

.PARAMETER Path
    The project folder the session works in.

.PARAMETER Model
    One of the record's models. Asked in the window when omitted and the record serves more than one.

.PARAMETER Agent
    The agent record of the registry.

.PARAMETER DryRun
    Print the launch plan as JSON and change nothing: no marker, no server, no session.

.PARAMETER SettleMs
    The pause between the two looks that find no robot pass on the provider.

.EXAMPLE
    pwsh -NoProfile -File tools/harness/portfolio/local-chat.ps1 -Path D:\Projects\app
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [string]$Model = '',
    [string]$Agent = 'local',
    [switch]$DryRun,
    [int]$SettleMs = 3000
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$lib = Join-Path $PSScriptRoot 'lib'
. (Join-Path $lib 'paths.ps1')
. (Join-Path $lib 'registry.ps1')
. (Join-Path $lib 'state-read.ps1')
. (Join-Path $lib 'agents.ps1')

# The window was opened by a button: a refusal stays on screen until the owner has read it.
function Stop-LocalChat([string]$Message, [int]$Code) {
    Write-Host $Message -ForegroundColor Yellow
    if (-not $DryRun -and -not [Console]::IsInputRedirected) { $null = Read-Host 'Press Enter to close' }
    exit $Code
}

function Test-LocalServer([string]$Url) {
    try { $null = Invoke-WebRequest -Uri "$Url/health" -TimeoutSec 3; return $true }
    catch { return $false }
}

$project = ConvertTo-PqFullPath $Path
if (-not [IO.Directory]::Exists($project)) { Stop-LocalChat "No such project folder: $project" 2 } # native-guard: one look per window

$loaded = Read-PqRegistry -Path (Get-PqPath -Kind registry)
if (-not $loaded.ok) { Stop-LocalChat "The portfolio registry is not readable: $(@($loaded.errors | ForEach-Object { $_.message }) -join '; ')" 2 }
$record = @($loaded.registry.agents | Where-Object { [string](Get-PqValue $_ 'name' '') -ceq $Agent }) | Select-Object -First 1
if ($null -eq $record) { Stop-LocalChat "The registry has no agent '$Agent'. Add the provider: pq agents -Order $Agent,<the rest of the order>" 2 }

$routes = @(Get-PqValue $record 'routes' @())
$models = @(@(@([string](Get-PqValue $record 'model' '')) + @($routes | ForEach-Object { [string](Get-PqValue $_ 'model' '') })) | Where-Object { $_ } | Select-Object -Unique)
if ($models.Count -eq 0) { Stop-LocalChat "The record of '$Agent' names no model." 2 }
if ($Model -and $models -cnotcontains $Model) { Stop-LocalChat "'$Model' is not a model of '$Agent': $($models -join ', ')" 2 }

$settingsFile = Join-Path (Get-PqRoot) 'run' 'local-chat-settings.json'
$marker = $null
try {
    # The marker goes first: from here on no robot takes the provider.
    if (-not $DryRun) {
        $marker = Open-PqOwnerWindow -Agent $Agent -Project $project
        try { $Host.UI.RawUI.WindowTitle = "$Agent chat - $(Split-Path $project -Leaf)" } catch { }
    }
    if (-not $Model) {
        $Model = $models[0]
        if (-not $DryRun -and $models.Count -gt 1 -and -not [Console]::IsInputRedirected) {
            for ($i = 0; $i -lt $models.Count; $i++) { Write-Host "  $($i + 1). $($models[$i])" }
            $answer = (Read-Host "Model (Enter = $Model)").Trim()
            $n = 0
            if ([int]::TryParse($answer, [ref]$n) -and $n -ge 1 -and $n -le $models.Count) { $Model = $models[$n - 1] }
        }
    }
    $route = @($routes | Where-Object { [string](Get-PqValue $_ 'model' '') -ceq $Model }) | Select-Object -First 1
    $effort = [string](Get-PqValue $route 'effort' (Get-PqValue $record 'effort' ''))

    $envPlan = [ordered]@{}
    $recordEnv = Get-PqValue $record 'env'
    if ($recordEnv -is [Collections.IDictionary]) { foreach ($k in $recordEnv.Keys) { $envPlan[[string]$k] = [string]$recordEnv[$k] } }
    elseif ($null -ne $recordEnv) { foreach ($p in $recordEnv.PSObject.Properties) { $envPlan[$p.Name] = [string]$p.Value } }
    # A subagent asks for a Claude alias; naming the chosen model keeps the server from swapping models under it.
    foreach ($alias in 'ANTHROPIC_DEFAULT_OPUS_MODEL', 'ANTHROPIC_DEFAULT_SONNET_MODEL', 'ANTHROPIC_DEFAULT_HAIKU_MODEL') { $envPlan[$alias] = $Model }
    # Neither a real key nor a model set for Claude goes to the local server.
    $unset = @('ANTHROPIC_API_KEY', 'ANTHROPIC_MODEL')

    # An `ask` rule wins over every `allow` rule of the owner's and the project's settings.
    $reads = @('read_text', 'find_text', 'list', 'sizes', 'exists', 'file_info', 'read_archive', 'compare', 'checksum')
    $acts = @('write_text', 'replace_text', 'copy', 'copy_batch', 'move', 'move_batch', 'delete', 'undo', 'archive', 'data', 'desktop',
        'file_tools', 'network', 'process_control', 'task', 'vm', 'power', 'session', 'agents', 'devices', 'android_log',
        'android_packages', 'background_run', 'run_program', 'run_chain', 'run_script')
    $settings = [ordered]@{
        permissions = [ordered]@{
            defaultMode                  = 'default'
            disableBypassPermissionsMode = 'disable'
            disableAutoMode              = 'disable'
            ask                          = @('Edit', 'Write', 'NotebookEdit', 'Bash', 'PowerShell', 'Monitor', 'mcp__claude-in-chrome__*') + @($acts | ForEach-Object { "mcp__filedo__$_" })
            allow                        = @($reads | ForEach-Object { "mcp__filedo__$_" })
        }
    }

    $command = [string](Get-PqValue $record 'command' 'claude')
    $launchArgs = @('--permission-mode', 'default', '--model', $Model)
    if ($effort) { $launchArgs += @('--effort', $effort) }
    $launchArgs += @('--settings', $settingsFile)

    if ($DryRun) {
        [ordered]@{ path = $project; agent = $Agent; model = $Model; command = $command; arguments = $launchArgs; env = $envPlan; unset = $unset; settings = $settings } |
            ConvertTo-Json -Depth 6
        exit 0
    }
    if ($null -eq (Get-Command $command -ErrorAction Ignore)) { Stop-LocalChat "'$command' is not on PATH." 2 }

    $url = [string]$envPlan['ANTHROPIC_BASE_URL']
    if ($url -and -not (Test-LocalServer $url)) {
        $starter = Join-Path $HOME '.sza' 'local-llm' 'local-llm.ps1'
        if ([IO.File]::Exists($starter)) { # native-guard: one look per window
            Write-Host 'Starting the local server..'
            & pwsh -NoProfile -File $starter start | Out-Host
            for ($i = 0; $i -lt 30 -and -not (Test-LocalServer $url); $i++) { Start-Sleep -Seconds 2 }
        }
        if (-not (Test-LocalServer $url)) { Stop-LocalChat "No answer at $url. The server waits for free memory: close something and open the window again." 3 }
    }

    Wait-PqOwnerTurn -Agent $Agent -Record $record -SettleMs $SettleMs

    Set-SzaFileDoText -Path $settingsFile -Content ($settings | ConvertTo-Json -Depth 6) -Replace
    $saved = @{}
    foreach ($name in @($envPlan.Keys) + $unset) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
    Push-Location -LiteralPath $project
    try {
        foreach ($name in $envPlan.Keys) { [Environment]::SetEnvironmentVariable($name, $envPlan[$name]) }
        foreach ($name in $unset) { [Environment]::SetEnvironmentVariable($name, $null) }
        Write-Host "$Model in $project - it reads freely and asks before every edit and command. The robots leave '$Agent' to you."
        & $command @launchArgs
    }
    finally {
        foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        Pop-Location
    }
}
finally {
    Close-PqOwnerWindow $marker
}
