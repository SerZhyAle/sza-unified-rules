<#
guard-filedo-mcp-script.ps1 - PreToolUse hook for the FileDO MCP function run_script (Claude Code
mcp__filedo__run_script, Antigravity call_mcp_tool via agy-hook.cjs), shipped by the sza plugin (CANONR-1429).

run_script {action, args, background} starts one script of a list the owner approved and carries no command text.
This hook reads the entry of the action (HKLM\Software\FileDO\McpScripts\<action>: Project, Script, Args; read only),
rebuilds the command FileDO starts - pwsh -NoProfile -NonInteractive -File "<Project>\<Script>" <Args> <args>, in
<Project> - and gives it to the guards that judge the same command in a shell, in this same process:

  guard-fire-and-forget.ps1   only with background: true
  guard-host-gui.ps1          self-tests and windows on the owner's desktop
  guard-docs.ps1              picture scripts of published documentation

It holds no rule of its own. A switch that is off, an action that is not listed and an incomplete entry pass: FileDO
refuses those itself. Every parse, registry or path error passes too. Escape hatch: SZA_HOOKS_OFF=1.

Exit codes (DEVELOPMENT.md section 15): 0 allow; 2 a guard refused, reason on stderr (agy-hook.cjs turns it into the
Antigravity deny).
#>

if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { exit 0 }

function Get-ApprovedScript([string]$Action) {
    if (-not $Action -or $Action.Contains('\')) { return $null }
    $hive = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
    $list = $hive.OpenSubKey('Software\FileDO\McpScripts')
    if ($null -eq $list -or $list.GetValue('Enabled') -ne 1) { return $null }
    $entry = $list.OpenSubKey($Action)
    if ($null -eq $entry) { return $null }
    $project = [string]$entry.GetValue('Project')
    $script = [string]$entry.GetValue('Script')
    if (-not $project -or -not $script) { return $null }
    return [pscustomobject]@{ project = $project; path = [IO.Path]::Combine($project, $script); fixedArgs = @($entry.GetValue('Args')) }
}

# One argument as a shell command would show it; the guards read quotes, so a text with spaces stays one word.
function Format-Word([string]$Word) {
    if ($Word -match '^[\w./\\:=+,@%-]+$') { return $Word }
    return "'" + $Word.Replace("'", "''") + "'"
}

try {
    $payload = [Console]::In.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop
    if ($null -ne $payload.toolCall) {
        $call = $payload.toolCall.args
        if ($payload.toolCall.name -cne 'call_mcp_tool' -or ([string]$call.ServerName).Trim() -ine 'filedo' -or ([string]$call.ToolName).Trim() -cne 'run_script') { exit 0 }
        $in = $call.Arguments
        if ($in -is [string]) { $in = $in | ConvertFrom-Json -ErrorAction Stop }
    }
    elseif ($payload.tool_name -ceq 'mcp__filedo__run_script') { $in = $payload.tool_input }
    else { exit 0 }

    $approved = Get-ApprovedScript ([string]$in.action)
    if ($null -eq $approved) { exit 0 }

    $words = @($approved.fixedArgs) + @($in.args) | Where-Object { $null -ne $_ } | ForEach-Object { Format-Word ([string]$_) }
    $command = (@("pwsh -NoProfile -NonInteractive -File `"$($approved.path)`"") + @($words)) -join ' '
    $background = $in.background -is [bool] -and $in.background
    $json = @{
        hook_event_name = 'PreToolUse'
        tool_name       = 'PowerShell'
        cwd             = $approved.project
        tool_input      = @{ command = $command; run_in_background = $background }
    } | ConvertTo-Json -Depth 4 -Compress

    $guards = @('guard-host-gui.ps1', 'guard-docs.ps1')
    if ($background) { $guards = @('guard-fire-and-forget.ps1') + $guards }
    foreach ($guard in $guards) {
        [Console]::SetIn([IO.StringReader]::new($json))
        $global:LASTEXITCODE = 0
        & (Join-Path $PSScriptRoot $guard)
        if ($global:LASTEXITCODE -eq 2) {
            [Console]::Error.WriteLine("(run_script action '$($in.action)' starts $($approved.path))")
            exit 2
        }
    }
    exit 0
}
catch {
    exit 0
}
