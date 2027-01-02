#requires -Version 7.0
<#
.SYNOPSIS
    The owner's window to the local models (CANONR-1524, CANONR-1599): a VS Code window with the Claude Code panel in a
    project folder, with the environment of the registry's `local` record.

.DESCRIPTION
    By default a separate VS Code instance (its own user data folder, `local-vscode` of the portfolio root) opens on the
    project. Its Claude Code panel talks to the local server only, with the owner's normal settings, rights and MCP
    servers; the owner's other VS Code windows are untouched. `-Terminal` gives the console session instead: there the
    model reads freely and every file edit and command asks for consent.

    While the window is open the robots do not take the provider and go to the next one; a pass that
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
    [int]$SettleMs = 3000,
    [switch]$Terminal,
    [string]$EditorPath = '',
    # Internal: the hidden process that keeps the robots off the provider while the editor instance lives.
    [switch]$Keep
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
$dataDir = Join-Path (Get-PqRoot) 'local-vscode'

function Test-LocalEditorAlive {
    return @(Get-Process -Name 'Code*' -ErrorAction Ignore | Where-Object { "$($_.CommandLine)".Contains($dataDir, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0 # native-guard: the keeper's own poll
}

function Start-LocalServer([string]$Url) {
    if (-not $Url -or (Test-LocalServer $Url)) { return }
    $starter = Join-Path $HOME '.sza' 'local-llm' 'local-llm.ps1'
    if ([IO.File]::Exists($starter)) { # native-guard: one look per window
        Write-Host 'Starting the local server..'
        & pwsh -NoProfile -File $starter start | Out-Host
        for ($i = 0; $i -lt 30 -and -not (Test-LocalServer $Url); $i++) { Start-Sleep -Seconds 2 }
    }
    if (-not (Test-LocalServer $Url)) { Stop-LocalChat "No answer at $Url. The server waits for free memory: close something and open the window again." 3 }
}

if ($Keep) {
    $marker = Open-PqOwnerWindow -Agent $Agent -Project $project
    try {
        for ($i = 0; $i -lt 30 -and -not (Test-LocalEditorAlive); $i++) { Start-Sleep -Seconds 2 }
        while (Test-LocalEditorAlive) { Start-Sleep -Seconds 10 }
    }
    finally { Close-PqOwnerWindow $marker }
    exit 0
}

if (-not $Terminal) {
    if (-not $Model) { $Model = $models[0] }
    $vars = [ordered]@{}
    $recordEnv = Get-PqValue $record 'env'
    if ($recordEnv -is [Collections.IDictionary]) { foreach ($k in $recordEnv.Keys) { $vars[[string]$k] = [string]$recordEnv[$k] } }
    elseif ($null -ne $recordEnv) { foreach ($p in $recordEnv.PSObject.Properties) { $vars[$p.Name] = [string]$p.Value } }
    foreach ($alias in 'ANTHROPIC_MODEL', 'ANTHROPIC_DEFAULT_OPUS_MODEL', 'ANTHROPIC_DEFAULT_SONNET_MODEL', 'ANTHROPIC_DEFAULT_HAIKU_MODEL') { $vars[$alias] = $Model }
    # Without the local address the panel would talk to Claude on the owner's subscription.
    if (-not $vars['ANTHROPIC_BASE_URL']) { Stop-LocalChat "The record of '$Agent' names no ANTHROPIC_BASE_URL." 2 }

    $editor = $EditorPath
    if (-not $editor) {
        $editor = @('Microsoft VS Code Insiders\Code - Insiders.exe', 'Microsoft VS Code\Code.exe') |
            ForEach-Object { Join-Path $env:LOCALAPPDATA 'Programs' $_ } | Where-Object { [IO.File]::Exists($_) } | Select-Object -First 1 # native-guard: one look per window
    }
    if (-not $editor) { Stop-LocalChat 'VS Code was not found.' 2 }
    $launchArgs = @('--user-data-dir', "`"$dataDir`"", '--new-window', "`"$project`"")
    # Other vendors' chat panels in this window would not talk to the local model, and the owner could not tell them apart.
    foreach ($other in 'mistralai.mistral-vibe-code', 'openai.chatgpt') { $launchArgs += @('--disable-extension', $other) }
    $own = [ordered]@{
        'claudeCode.environmentVariables' = @($vars.Keys | ForEach-Object { [ordered]@{ name = $_; value = $vars[$_] } })
        'claudeCode.disableLoginPrompt'   = $true
        'window.title'                    = "LOCAL $Model - `${rootName}`${separator}`${activeEditorShort}"
        'workbench.colorCustomizations'   = [ordered]@{ 'titleBar.activeBackground' = '#6b1f3a'; 'titleBar.inactiveBackground' = '#4a1528'; 'statusBar.background' = '#6b1f3a' }
        'update.mode'                     = 'none'
        'extensions.autoUpdate'           = $false
    }
    if ($DryRun) {
        [ordered]@{ mode = 'editor'; path = $project; agent = $Agent; model = $Model; command = $editor; arguments = $launchArgs; env = $vars; settings = $own } |
            ConvertTo-Json -Depth 6
        exit 0
    }
    Start-LocalServer ([string]$vars['ANTHROPIC_BASE_URL'])

    # The instance starts from a copy of the owner's editor settings, then keeps its own.
    $userSettings = Join-Path $dataDir 'User' 'settings.json'
    $flavor = if ($editor -like '*Insiders*') { 'Code - Insiders' } else { 'Code' }
    $source = if ([IO.File]::Exists($userSettings)) { $userSettings } else { Join-Path $env:APPDATA $flavor 'User' 'settings.json' } # native-guard: one look per window
    $merged = [ordered]@{}
    if ([IO.File]::Exists($source)) { # native-guard: one look per window
        $old = [IO.File]::ReadAllText($source) | ConvertFrom-Json -AsHashtable
        if ($old) { foreach ($k in $old.Keys) { $merged[$k] = $old[$k] } }
    }
    foreach ($k in $own.Keys) { $merged[$k] = $own[$k] }
    New-SzaFileDoDirectory -Path (Split-Path $userSettings) -Permanent
    Set-SzaFileDoText -Path $userSettings -Content ($merged | ConvertTo-Json -Depth 12) -Replace

    # A caller that is itself an agent must not hand its session or its keys to the new window.
    $keepNames = @([Environment]::GetEnvironmentVariables('User').Keys) + @([Environment]::GetEnvironmentVariables('Machine').Keys)
    foreach ($name in @([Environment]::GetEnvironmentVariables().Keys)) {
        if ($name -match '^(CLAUDE|ANTHROPIC|VSCODE_|ELECTRON_)' -and $keepNames -notcontains $name) { [Environment]::SetEnvironmentVariable($name, $null) }
    }
    [Environment]::SetEnvironmentVariable('ANTHROPIC_API_KEY', $null)
    foreach ($name in $vars.Keys) { [Environment]::SetEnvironmentVariable($name, $vars[$name]) }

    $held = Test-PqOwnerWindow $Agent
    Start-Process -FilePath $editor -ArgumentList $launchArgs
    if (-not $held) {
        Start-Process pwsh -WindowStyle Hidden -ArgumentList '-NoProfile', '-File', "`"$PSCommandPath`"", '-Path', "`"$project`"", '-Agent', $Agent, '-Keep'
    }
    Write-Host "$Model in $project - open the Claude Code panel in the window titled 'LOCAL $Model'. The robots leave '$Agent' to you until that window closes."
    exit 0
}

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
    Start-LocalServer $url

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
