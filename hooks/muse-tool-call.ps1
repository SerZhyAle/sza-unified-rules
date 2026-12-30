<#
muse-tool-call.ps1 - the one PreToolUse hook of the Muse Code package (.muse-plugin/plugin.json).

Muse Code takes no `matcher`, so a PreToolUse hook there fires on every tool call, and it names its tools and
their fields its own way. This script runs AGENT-MESSAGES 0.1 delivery (hooks/lib/agent-messages.ps1) in-process
before tool-specific guards across edit_file, write_file, powershell, and mcp__filedo__*, then turns a Muse
call into the payload the canon guards already read and runs the guard that applies, in this same process, so
one tool call costs one interpreter start.

  edit_file  {path, find, replace}  -> Edit  {file_path, old_string, new_string}  -> guard-rules-budget.ps1
  write_file {path, content}        -> Write {file_path, content}                 -> guard-rules-budget.ps1
  powershell {command}              -> Bash  {command}                            -> guard-host-gui.ps1, nudge-own-programs.ps1
  mcp__filedo__run_script           -> the same call                              -> guard-filedo-mcp-script.ps1
  mcp__filedo__run_program,
  run_chain, task                   -> the same call                              -> guard-filedo-mcp-program.ps1

A guard is not wired here when Muse leaves it nothing to judge: its `read_file` windows a read to 500 lines
itself (guard-uncapped-read), and it has no Git Bash tool and no backgrounded command on Windows (guard-bash,
guard-fire-and-forget).

The guard's stdout and exit code are this hook's own; when an AGENT-MESSAGES notice accompanies an allowed
tool-specific guard output, both additionalContext strings merge into one JSON object. Every other tool, and
every parse or path error, is allowed untouched. Escape hatches: SZA_HOOKS_OFF=1, SZA_NO_AGENT_MESSAGES_HOOK=1.
Claude Code never runs this file.

Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract): 0 = allow, with or without a notice;
2 = refused by a guard or active stop/pause message, its reason on stderr.
#>

if (-not [string]::IsNullOrWhiteSpace($env:SZA_HOOKS_OFF) -and ($env:SZA_HOOKS_OFF.Trim().ToLowerInvariant() -in @('1', 'true', 'on', 'yes'))) { exit 0 }

try {
    $payload = [Console]::In.ReadToEnd() | ConvertFrom-Json
    $tool = [string]$payload.tool_name
    $call = $payload.tool_input
    $cwd = [string]$payload.cwd

    # Run AGENT-MESSAGES 0.1 delivery in-process first (zero extra interpreter spawn).
    $msgOff = -not [string]::IsNullOrWhiteSpace($env:SZA_NO_AGENT_MESSAGES_HOOK) -and ($env:SZA_NO_AGENT_MESSAGES_HOOK.Trim().ToLowerInvariant() -in @('1', 'true', 'on', 'yes'))
    $msgNotice = ''
    if (-not $msgOff) {
        $msgLib = Join-Path (Join-Path $PSScriptRoot 'lib') 'agent-messages.ps1'
        if ([IO.File]::Exists($msgLib)) {
            if (-not (Test-Path -LiteralPath 'function:Invoke-SzaAgentMessagesPreTool')) {
                . $msgLib
            }
            $msgVerdict = Invoke-SzaAgentMessagesPreTool -Payload $payload
            if ($null -ne $msgVerdict) {
                if ($msgVerdict.Action -ceq 'refuse') {
                    [Console]::Error.WriteLine($msgVerdict.Message)
                    exit 2
                }
                if ($msgVerdict.Action -ceq 'notice' -and -not [string]::IsNullOrWhiteSpace($msgVerdict.Message)) {
                    $msgNotice = $msgVerdict.Message
                }
            }
        }
    }

    # Muse passes a path relative to the workspace; the guards test the file beside it, so it is made absolute.
    $path = if ($tool -in @('edit_file', 'write_file')) { [string]$call.path } else { '' }
    if ($path -and $cwd -and -not [IO.Path]::IsPathRooted($path)) { $path = [IO.Path]::GetFullPath($path, $cwd) }

    $guards = @()
    switch -CaseSensitive ($tool) {
        'edit_file' {
            $guards = @('guard-rules-budget.ps1')
            $name = 'Edit'
            $shaped = @{ file_path = $path; old_string = [string]$call.find; new_string = [string]$call.replace }
        }
        'write_file' {
            $guards = @('guard-rules-budget.ps1')
            $name = 'Write'
            $shaped = @{ file_path = $path; content = [string]$call.content }
        }
        'powershell' {
            $guards = @('guard-host-gui.ps1', 'nudge-own-programs.ps1')
            $name = 'Bash'
            $shaped = @{ command = [string]$call.command }
        }
        'mcp__filedo__run_script' {
            $guards = @('guard-filedo-mcp-script.ps1')
            $name = $tool
            $shaped = $call
        }
        { $_ -cin @('mcp__filedo__run_program', 'mcp__filedo__run_chain', 'mcp__filedo__task') } {
            $guards = @('guard-filedo-mcp-program.ps1')
            $name = $tool
            $shaped = $call
        }
        default {
            $guards = @()
        }
    }

    if ($guards.Count -eq 0) {
        if ($msgNotice) {
            [Console]::Out.WriteLine((@{
                hookSpecificOutput = @{
                    hookEventName     = 'PreToolUse'
                    additionalContext = $msgNotice
                }
            } | ConvertTo-Json -Compress -Depth 4))
        }
        exit 0
    }

    $json = @{ hook_event_name = 'PreToolUse'; tool_name = $name; cwd = $cwd; tool_input = $shaped } |
        ConvertTo-Json -Depth 6 -Compress

    if (-not $msgNotice) {
        foreach ($guard in $guards) {
            [Console]::SetIn([IO.StringReader]::new($json))
            $global:LASTEXITCODE = 0
            & (Join-Path $PSScriptRoot $guard)
            if ($global:LASTEXITCODE -ne 0) { exit $global:LASTEXITCODE }
        }
        exit 0
    }

    $oldOut = [Console]::Out
    $guardCtxParts = [System.Collections.Generic.List[string]]::new()
    try {
        foreach ($guard in $guards) {
            $buf = [IO.StringWriter]::new()
            [Console]::SetOut($buf)
            [Console]::SetIn([IO.StringReader]::new($json))
            $global:LASTEXITCODE = 0
            $piped = @(& (Join-Path $PSScriptRoot $guard)) -join "`n"
            $code = [int]$global:LASTEXITCODE
            [Console]::SetOut($oldOut)
            if ($code -ne 0) {
                [Console]::Error.WriteLine($msgNotice)
                exit $code
            }
            $outText = @($piped, $buf.ToString() | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) -join "`n"
            $outText = $outText.Trim()
            if ($outText) {
                try {
                    $parsed = $outText | ConvertFrom-Json -ErrorAction Stop
                    $ctx = [string]$parsed.hookSpecificOutput.additionalContext
                    if (-not [string]::IsNullOrWhiteSpace($ctx)) {
                        $guardCtxParts.Add($ctx)
                    }
                    else {
                        $guardCtxParts.Add($outText)
                    }
                }
                catch {
                    $guardCtxParts.Add($outText)
                }
            }
        }
    }
    finally {
        [Console]::SetOut($oldOut)
    }

    $combined = if ($guardCtxParts.Count -gt 0) { "$msgNotice`n$($guardCtxParts -join "`n")" } else { $msgNotice }
    [Console]::Out.WriteLine((@{
        hookSpecificOutput = @{
            hookEventName     = 'PreToolUse'
            additionalContext = $combined
        }
    } | ConvertTo-Json -Compress -Depth 4))
    exit 0
}
catch {
    exit 0
}
