<#
muse-tool-call.ps1 - the one PreToolUse hook of the Muse Code package (.muse-plugin/plugin.json).

Muse Code takes no `matcher`, so a PreToolUse hook there fires on every tool call, and it names its tools and
their fields its own way. This script turns a Muse call into the payload the canon guards already read and
runs the guard that applies, in this same process, so one tool call costs one interpreter start.

  edit_file  {path, find, replace}  -> Edit  {file_path, old_string, new_string}  -> guard-rules-budget.ps1
  write_file {path, content}        -> Write {file_path, content}                 -> guard-rules-budget.ps1
  powershell {command}              -> Bash  {command}                            -> guard-host-gui.ps1, nudge-own-programs.ps1

A guard is not wired here when Muse leaves it nothing to judge: its `read_file` windows a read to 500 lines
itself (guard-uncapped-read), and it has no Git Bash tool and no backgrounded command on Windows (guard-bash,
guard-fire-and-forget).

The guard's stdout and exit code are this hook's own. Every other tool, and every parse or path error, is
allowed untouched. Escape hatch: SZA_HOOKS_OFF=1. Claude Code never runs this file.

Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract): 0 = allow, with or without a notice;
2 = the guard refused, its reason on stderr.
#>

if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { exit 0 }

try {
    $payload = [Console]::In.ReadToEnd() | ConvertFrom-Json
    $tool = [string]$payload.tool_name
    $call = $payload.tool_input
    $cwd = [string]$payload.cwd

    # Muse passes a path relative to the workspace; the guards test the file beside it, so it is made absolute.
    $path = if ($tool -in @('edit_file', 'write_file')) { [string]$call.path } else { '' }
    if ($path -and $cwd -and -not [IO.Path]::IsPathRooted($path)) { $path = [IO.Path]::GetFullPath($path, $cwd) }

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
        default { exit 0 }
    }

    $json = @{ hook_event_name = 'PreToolUse'; tool_name = $name; cwd = $cwd; tool_input = $shaped } |
        ConvertTo-Json -Depth 6 -Compress
    foreach ($guard in $guards) {
        [Console]::SetIn([IO.StringReader]::new($json))
        $global:LASTEXITCODE = 0
        & (Join-Path $PSScriptRoot $guard)
        if ($global:LASTEXITCODE -ne 0) { exit $global:LASTEXITCODE }
    }
    exit 0
}
catch {
    exit 0
}
