<#
on-stop-agent-messages.ps1 - Stop hook delivering unread AGENT-MESSAGES 0.1 signals before turn end.

Follows hooks/README.md Stop contract:
  - Always exits 0 (a session must never fail to end because a hook errored).
  - Silence means allow.
  - When unread active messages wait, emits stdout JSON {"decision":"block","reason":"..."}
    and records idempotent delivered acks so a repeated Stop does not bounce-loop.
  - Escape hatches: SZA_HOOKS_OFF=1, SZA_NO_AGENT_MESSAGES_HOOK=1.
  - Fails open on every fault.
#>

foreach ($sw in @('SZA_HOOKS_OFF', 'SZA_NO_AGENT_MESSAGES_HOOK')) {
    $val = [Environment]::GetEnvironmentVariable($sw)
    if (-not [string]::IsNullOrWhiteSpace($val) -and $val.Trim().ToLowerInvariant() -in @('1', 'true', 'on', 'yes')) {
        exit 0
    }
}

try {
    $rawInput = [Console]::In.ReadToEnd()
    $payload = $null
    if (-not [string]::IsNullOrWhiteSpace($rawInput)) {
        $payload = $rawInput | ConvertFrom-Json -ErrorAction Stop
    }

    $libPath = Join-Path (Join-Path $PSScriptRoot 'lib') 'agent-messages.ps1'
    if (-not [System.IO.File]::Exists($libPath)) { exit 0 }
    . $libPath

    $verdict = Invoke-SzaAgentMessagesStop -Payload $payload
    if ($verdict.Decision -ceq 'block' -and -not [string]::IsNullOrWhiteSpace($verdict.Reason)) {
        [Console]::Out.WriteLine((@{
            decision = 'block'
            reason   = $verdict.Reason
        } | ConvertTo-Json -Compress -Depth 4))
    }
}
catch {
    exit 0
}
exit 0
