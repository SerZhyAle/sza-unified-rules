<#
guard-agent-messages.ps1 - PreToolUse hook delivering AGENT-MESSAGES 0.1 signals.

Checks <messagesDir>/messages via hooks/lib/agent-messages.ps1:
  - info / attention: delivered once per receiver with sender and non-authority notice; action proceeds.
  - stop / pause: refuses ordinary actions (exit 2 for Claude/Muse; deny JSON for Antigravity;
    hookSpecificOutput.permissionDecision="deny" JSON with exit 0 under -Codex because Codex wraps
    Windows hook commands in pwsh -NoProfile -Command, which collapses exit 2) while allowing
    clean-stop actions (read/confirm messages, release locks/leases, update ticket status, edit
    active ticket spec).
  - Escape hatches: SZA_HOOKS_OFF=1, SZA_NO_AGENT_MESSAGES_HOOK=1.
  - Fails open on every fault (missing config, missing/unreadable store, corrupt JSON, IO error).

Exit codes (DEVELOPMENT.md section 15):
  0  allow (with or without notice; or Antigravity / -Codex JSON decision deny on stdout)
  2  refuse for Claude Code / Muse Code (reason on stderr)
#>
[CmdletBinding()]
param(
    [switch] $Codex
)

$script:isAgy = $false

function Allow {
    if ($script:isAgy) { [Console]::Out.WriteLine('{"decision":"allow"}') }
    exit 0
}

foreach ($sw in @('SZA_HOOKS_OFF', 'SZA_NO_AGENT_MESSAGES_HOOK')) {
    $val = [Environment]::GetEnvironmentVariable($sw)
    if (-not [string]::IsNullOrWhiteSpace($val) -and $val.Trim().ToLowerInvariant() -in @('1', 'true', 'on', 'yes')) {
        exit 0
    }
}

try {
    $rawInput = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($rawInput)) { exit 0 }
    $payload = $rawInput | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $payload) { exit 0 }

    $script:isAgy = ($null -ne $payload.PSObject.Properties['toolCall']) -and ($null -ne $payload.toolCall)

    $libPath = Join-Path (Join-Path $PSScriptRoot 'lib') 'agent-messages.ps1'
    if (-not [System.IO.File]::Exists($libPath)) { Allow }
    . $libPath

    $verdict = Invoke-SzaAgentMessagesPreTool -Payload $payload
    if ($verdict.Action -ceq 'refuse') {
        if ($script:isAgy) {
            [Console]::Out.WriteLine((@{ decision = 'deny'; reason = $verdict.Message } | ConvertTo-Json -Compress -Depth 4))
            exit 0
        }
        elseif ($Codex) {
            [Console]::Out.WriteLine((@{
                hookSpecificOutput = @{
                    hookEventName            = 'PreToolUse'
                    permissionDecision       = 'deny'
                    permissionDecisionReason = $verdict.Message
                }
            } | ConvertTo-Json -Compress -Depth 4))
            exit 0
        }
        [Console]::Error.WriteLine($verdict.Message)
        exit 2
    }
    if ($verdict.Action -ceq 'notice' -and -not [string]::IsNullOrWhiteSpace($verdict.Message)) {
        if ($script:isAgy) {
            [Console]::Out.WriteLine((@{ decision = 'allow'; reason = $verdict.Message } | ConvertTo-Json -Compress -Depth 4))
        }
        else {
            [Console]::Out.WriteLine((@{
                hookSpecificOutput = @{
                    hookEventName     = 'PreToolUse'
                    additionalContext = $verdict.Message
                }
            } | ConvertTo-Json -Compress -Depth 4))
        }
        exit 0
    }
    Allow
}
catch {
    Allow
}
exit 0
