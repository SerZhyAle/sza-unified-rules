<#
guard-filedo-mcp-program.ps1 - PreToolUse hook for the FileDO MCP functions that start a program: run_program,
run_chain and task with action register (Claude Code and Muse Code mcp__filedo__*, Antigravity call_mcp_tool via
agy-hook.cjs), shipped by the sza plugin (CANONR-1507, CANONR-1508, CANONR-1509, CANONR-1510).
Codex runs it with -Codex from templates/codex-hooks.json.

run_program {program, args, cwd, stdin, host, background} starts a program without a shell. This hook spells the call as
a command line of the PowerShell tool and gives it to the guards that judge that command, in this same process:

  guard-fire-and-forget.ps1   only with background: true
  guard-host-gui.ps1          self-tests, windows and the power state of the owner's PC
  guard-docs.ps1              picture scripts of published documentation
  nudge-own-programs.ps1      own programs first
  guard-lock-release.ps1      a subagent's lock and lease calls (the payload keeps agent_id)

A shell started as a program (pwsh, powershell, cmd, bash, sh) has its inner command - an argument, an encoded command
or stdin - judged as well as the outer line. It holds no rule of its own.

run_chain: every program step is judged as a run_program call (cwd: step, chain, payload; a {$ref} argument is written
as <ref>), every filedo step goes to guard-filedo-mcp-lease.ps1 as the function it names, with the chain's host. The
first refusal refuses the whole call.

task register: args.program and args.args are judged as a foreground command in args["start-in"].

A call with a host other than local runs on another computer: the guards of this computer do not run, only
guard-fire-and-forget.ps1 (with background: true), and the call goes to guard-filedo-mcp-lease.ps1.

Every parse or path error passes. Escape hatch: SZA_HOOKS_OFF=1.

Exit codes (DEVELOPMENT.md section 15): 0 allow (an advisory of the guards is one JSON object on stdout); 2 a guard
refused, reason on stderr. With -Codex a refusal is hookSpecificOutput.permissionDecision="deny" JSON and exit 0:
Codex wraps the hook in pwsh -Command on Windows, which collapses exit 2.
#>
[CmdletBinding()]
param([switch]$Codex)

if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { exit 0 }

# One argument as a shell command would show it; the guards read quotes, so a text with spaces stays one word.
function Format-Word([string]$Word) {
    if ($Word -match '^[\w./\\:=+,@%-]+$') { return $Word }
    return "'" + $Word.Replace("'", "''") + "'"
}

# The commands a shell started as a program runs: from its arguments, else from stdin.
function Get-ShellCommand([string]$Shell, [string[]]$ShellArgs, [string]$Stdin) {
    $n = $ShellArgs.Count
    for ($i = 0; $i -lt $n; $i++) {
        $a = $ShellArgs[$i]
        $rest = if ($i + 1 -lt $n) { $ShellArgs[($i + 1)..($n - 1)] -join ' ' } else { '' }
        if ($Shell -in @('pwsh', 'powershell')) {
            if ($a -eq '-') { return $Stdin }
            if ($a -notmatch '^(?:--?|/)(?<name>[A-Za-z]+)$') {
                # Windows PowerShell runs its first bare argument as the command; the value of a switch is not it.
                if ($Shell -eq 'powershell' -and ($i -eq 0 -or $ShellArgs[$i - 1] -notmatch '^[-/](?:ex\w*|ep|w|wi\w*|wo\w*|v|ve\w*|ps\w*|if|i|in\w*|o|of|ou\w*|config\w*)$')) {
                    return $ShellArgs[$i..($n - 1)] -join ' '
                }
                if ($a -match '(?i)\.ps1$') { return '' }
                continue
            }
            $name = $Matches['name'].ToLowerInvariant()
            if ('command'.StartsWith($name)) { if ($rest -eq '-') { return $Stdin }; return $rest }
            if ('file'.StartsWith($name)) { if ($rest -eq '-') { return $Stdin }; return '' }
            if ($name -eq 'ec' -or 'encodedcommand'.StartsWith($name)) {
                if ($i + 1 -ge $n) { return '' }
                return [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($ShellArgs[$i + 1]))
            }
        }
        elseif ($Shell -eq 'cmd') {
            if ($a -match '(?i)^/[ck](?<tail>.*)$') { return ("$($Matches['tail']) $rest").Trim() }
        }
        else {
            if ($a -cmatch '^-[A-Za-z]*c$') { if ($i + 1 -lt $n) { return $ShellArgs[$i + 1] }; return '' }
            if ($a -ceq '-s' -or $a -ceq '-') { return $Stdin }
            if ($a -notmatch '^[-+]') { return '' }
        }
    }
    return $Stdin
}

$notes = [Collections.Generic.List[string]]::new()

# Run one guard on a payload in this process; a refusal ends the hook, an advisory is collected.
function Invoke-Guard([string]$Guard, [string]$Json, [string]$Origin) {
    $realOut = [Console]::Out
    $written = [IO.StringWriter]::new()
    $realErr = [Console]::Error
    $reason = [IO.StringWriter]::new()
    try {
        if ($Codex) { [Console]::SetError($reason) }
        [Console]::SetIn([IO.StringReader]::new($Json))
        [Console]::SetOut($written)
        $global:LASTEXITCODE = 0
        $piped = & (Join-Path $PSScriptRoot $Guard)
        $code = $global:LASTEXITCODE
    }
    finally {
        [Console]::SetOut($realOut)
        if ($Codex) { [Console]::SetError($realErr) }
    }
    if ($code -eq 2) {
        if ($Codex) {
            $text = "$($reason.ToString().Trim())`n($Origin)"
            [Console]::Out.WriteLine((@{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; permissionDecision = 'deny'; permissionDecisionReason = $text } } | ConvertTo-Json -Compress -Depth 4))
            exit 0
        }
        [Console]::Error.WriteLine("($Origin)")
        exit 2
    }
    foreach ($line in @($piped) + @($written.ToString() -split '\r?\n')) {
        if (-not ([string]$line).StartsWith('{')) { continue }
        $note = [string]($line | ConvertFrom-Json).hookSpecificOutput.additionalContext
        if ($note -and -not $notes.Contains($note)) { $notes.Add($note) }
    }
}

function Test-Lease([string]$Tool, $ToolInput, [string]$Origin) {
    $json = @{ hook_event_name = 'PreToolUse'; tool_name = "mcp__filedo__$Tool"; tool_input = $ToolInput } | ConvertTo-Json -Depth 8 -Compress
    Invoke-Guard 'guard-filedo-mcp-lease.ps1' $json $Origin
}

# Judge one program start: spelled as a PowerShell command line, plus the inner command of a shell wrapper.
function Test-Program($Spec, [string]$Cwd, [bool]$Background, [bool]$Remote, [string]$Origin) {
    $program = [string]$Spec.program
    if ([string]::IsNullOrWhiteSpace($program)) { return }
    if ($Remote -and -not $Background) { return }
    $programArgs = @($Spec.args | Where-Object { $null -ne $_ } | ForEach-Object {
            if ($_ -is [Management.Automation.PSCustomObject] -and $_.PSObject.Properties['$ref']) { '<ref>' } else { [string]$_ }
        })

    $leaf = ($program -replace '^.*[\\/]', '') -replace '(?i)\.exe$', ''
    $head = Format-Word $(if ($program -match '(?i)\.exe$') { $leaf } else { $program })
    if ($head.StartsWith("'")) { $head = "& $head" }
    $commands = @((@($head) + @($programArgs | ForEach-Object { Format-Word $_ })) -join ' ')

    $shell = $leaf.ToLowerInvariant()
    if ($shell -in @('pwsh', 'powershell', 'cmd', 'bash', 'sh')) {
        # An unreadable inner command still leaves the outer line to be judged.
        try { $inner = Get-ShellCommand $shell $programArgs ([string]$Spec.stdin) } catch { $inner = '' }
        if (-not [string]::IsNullOrWhiteSpace($inner)) { $commands += $inner }
    }
    # A command encoded for a shell inside another line (cmd /c "pwsh -e ..") is decoded and judged too.
    foreach ($line in @($commands)) {
        foreach ($m in [regex]::Matches($line, '(?i)\b(?:pwsh|powershell)\b[^|;&]*?\s[-/](?<name>e[a-z]*)\s+[''"]?(?<data>[A-Za-z0-9+/]{8,}={0,2})')) {
            $name = $m.Groups['name'].Value.ToLowerInvariant()
            if ($name -ne 'ec' -and -not 'encodedcommand'.StartsWith($name)) { continue }
            try { $decoded = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($m.Groups['data'].Value)) } catch { continue }
            if ($commands -cnotcontains $decoded) { $commands += $decoded }
        }
    }

    $guards = @()
    if (-not $Remote) { $guards = @('guard-host-gui.ps1', 'guard-docs.ps1', 'nudge-own-programs.ps1', 'guard-lock-release.ps1') }
    if ($Background) { $guards = @('guard-fire-and-forget.ps1') + $guards }

    foreach ($command in $commands) {
        $call = @{
            hook_event_name = 'PreToolUse'
            tool_name       = 'PowerShell'
            cwd             = $Cwd
            tool_input      = @{ command = $command; run_in_background = $Background }
        }
        if ($payload.agent_id) { $call.agent_id = [string]$payload.agent_id }
        $json = $call | ConvertTo-Json -Depth 4 -Compress
        foreach ($guard in $guards) { Invoke-Guard $guard $json $Origin }
    }
}

try {
    $payload = [Console]::In.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop
    $agy = $null -ne $payload.toolCall
    if ($agy) {
        $call = $payload.toolCall.args
        if ($payload.toolCall.name -cne 'call_mcp_tool' -or ([string]$call.ServerName).Trim() -ine 'filedo') { exit 0 }
        $function = ([string]$call.ToolName).Trim()
        if ($function -cnotin @('run_program', 'run_chain', 'task')) { exit 0 }
        $in = $call.Arguments
        if ($in -is [string]) { $in = $in | ConvertFrom-Json -ErrorAction Stop }
        if (-not $payload.cwd) { $payload | Add-Member -NotePropertyName cwd -NotePropertyValue ([string]@($payload.workspacePaths)[0]) -Force }
    }
    elseif ($payload.tool_name -cmatch '^mcp__filedo__(run_program|run_chain|task)$') {
        $function = $Matches[1]
        $in = $payload.tool_input
    }
    else { exit 0 }
    $hostName = ([string]$in.host).Trim()
    $remote = [bool]($hostName -and $hostName -ine 'local')
    $background = $in.background -is [bool] -and $in.background

    if ($function -ceq 'task') {
        if ([string]$in.action -cne 'register') { exit 0 }
        $task = $in.args
        $cwd = if ($task.'start-in') { [string]$task.'start-in' } else { [string]$payload.cwd }
        Test-Program $task $cwd $false $false "task register starts $($task.program)"
    }
    else {
        if ($remote) { Test-Lease $function @{ host = $hostName } "$function on $hostName" }
        if ($function -ceq 'run_program') {
            $cwd = if ($in.cwd) { [string]$in.cwd } else { [string]$payload.cwd }
            Test-Program $in $cwd $background $remote "run_program starts $($in.program)"
        }
        else {
            $number = 0
            foreach ($step in @($in.steps)) {
                $number++
                if ([string]$step.kind -ceq 'program') {
                    $cwd = if ($step.cwd) { [string]$step.cwd } elseif ($in.cwd) { [string]$in.cwd } else { [string]$payload.cwd }
                    Test-Program $step $cwd $background $remote "run_chain step $number starts $($step.program)"
                }
                elseif ([string]$step.kind -ceq 'filedo' -and $step.tool) {
                    $stepArgs = @{}
                    if ($step.arguments) { foreach ($p in $step.arguments.PSObject.Properties) { $stepArgs[$p.Name] = $p.Value } }
                    if ($remote -and -not $stepArgs['host']) { $stepArgs['host'] = $hostName }
                    Test-Lease ([string]$step.tool) $stepArgs "run_chain step $number calls $($step.tool)"
                }
            }
        }
    }
    if ($notes.Count -gt 0) {
        $answer = if ($agy) { @{ decision = 'allow'; reason = ($notes -join "`n") } }
        else { @{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; additionalContext = ($notes -join "`n") } } }
        [Console]::Out.WriteLine(($answer | ConvertTo-Json -Compress -Depth 4))
    }
    exit 0
}
catch {
    exit 0
}
