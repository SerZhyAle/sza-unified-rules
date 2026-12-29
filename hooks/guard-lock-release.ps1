# PreToolUse (Bash, PowerShell): a subagent names its lock reason (CANONR-1471) and lease holder (CANONR-1472).
# Subagents share the session id, so an unnamed code-lock release, ticket-lease claim/release, or device-lease
# claim/release can reuse or free a sibling's lock or lease. Only a payload carrying agent_id is judged; the main
# session, robot passes without agent_id, and closure scripts are not.
# Exit 0 - allowed (also on any error: the guard fails open). Exit 2 - refused, the reason on stderr.
param([string]$PayloadJson = '')
$ErrorActionPreference = 'Stop'
try {
    if ($env:SZA_HOOKS_OFF -eq '1') { exit 0 }
    $raw = if ($PayloadJson) { $PayloadJson } else { [Console]::In.ReadToEnd() }
    $payload = $raw | ConvertFrom-Json
    if (-not $payload.agent_id) { exit 0 }
    $command = [string]$payload.tool_input.command
    # An invocation only - reading or searching the script's own text is not a call.
    $call = '(?i)(?:^\s*|-File\s+|&\s*|;\s*|\|\s*)["'']?[^\s"'';|&]*\b(exit-code-lock|withdraw-lock-ticket)\.ps1["'']?(?<rest>[^;|&\r\n]*)'
    foreach ($match in [regex]::Matches($command, $call, 'Multiline')) {
        if ($match.Groups['rest'].Value -match '(?i)(?:^|\s)-(?:Reason\b|Help\b)') { continue }
        [Console]::Error.WriteLine("REFUSED (sza code lock): a subagent names the lock it releases - pass the -Reason you gave enter-code-lock.ps1 to $($match.Groups[1].Value).ps1. Without it the call can free a sibling's lock (CANONR-1471).")
        exit 2
    }

    $hasTicketHolderEnv = $command -match '(?i)(?:^|[\s;&|])(?:\$env:|export\s+)?SZA_TICKET_HOLDER\s*=\s*["'']?[A-Za-z0-9]'
    $hasDeviceHolderEnv = $command -match '(?i)(?:^|[\s;&|])(?:\$env:|export\s+)?SZA_DEVICE_HOLDER\s*=\s*["'']?[A-Za-z0-9]'
    $androidMutating = @(
        'boot', 'install', 'uninstall', 'start', 'launch', 'stop', 'tap', 'tap-id', 'tap-label',
        'type', 'set-text', 'text', 'swipe', 'key', 'rotary', 'logcat-clear', 'log-clear',
        'push', 'shell', 'font-scale', 'animations-off', 'state-begin', 'state-check', 'restore',
        'wipe-data', 'clear'
    )

    $leaseCall = '(?i)(?:^\s*|-File\s+|&\s*|;\s*|\|\s*)["'']?[^\s"'';|&]*\b(?<script>ticket-lease|spec-preamble|spec-next-preflight|device-lease|windows-stage|windows-host|android-device)\.ps1["'']?(?<rest>[^;|&\r\n]*)'
    foreach ($match in [regex]::Matches($command, $leaseCall, 'Multiline')) {
        $scriptName = $match.Groups['script'].Value.ToLowerInvariant()
        $rest = $match.Groups['rest'].Value
        if ($rest -match '(?i)(?:^|\s)-(?:Help|Holder)\b') { continue }

        if ($scriptName -in 'ticket-lease', 'spec-preamble', 'spec-next-preflight') {
            if ($hasTicketHolderEnv) { continue }
            $needsTicketHolder = switch ($scriptName) {
                'ticket-lease' {
                    ($rest -match '(?i)(?:^|\s)(?:-Verb\s+)?["'']?(Claim|Release)\b["'']?') -and
                    ($rest -notmatch '(?i)(?:^|\s)-ExpectedSessionId\b')
                }
                'spec-preamble' { $rest -notmatch '(?i)(?:^|\s)-NoLease\b' }
                'spec-next-preflight' { $rest -match '(?i)(?:^|\s)-Claim\b' }
            }
            if ($needsTicketHolder) {
                [Console]::Error.WriteLine("REFUSED (sza ticket lease): a subagent names its holder - pass -Holder <label> (or set SZA_TICKET_HOLDER) to $scriptName.ps1 so sibling subagents do not share or release each other's ticket lease (CANONR-1472).")
                exit 2
            }
            continue
        }

        if ($hasDeviceHolderEnv) { continue }
        $needsDeviceHolder = switch ($scriptName) {
            'device-lease' {
                ($rest -match '(?i)(?:^|\s)(?:-Verb\s+)?["'']?(Claim|Release|Rest)\b["'']?') -and
                ($rest -notmatch '(?i)(?:^|\s)-OwnerSessionId\b')
            }
            'windows-stage' {
                $rest -notmatch '(?i)^\s*(?:-Verb\s+)?["'']?(list|status)\b["'']?'
            }
            'windows-host' {
                if ($rest -match '(?i)^\s*(?:-Verb\s+)?["'']?(run|push)\b["'']?') { $true }
                elseif ($rest -match '(?i)^\s*(?:-Verb\s+)?["'']?pull\b["'']?') { $rest -notmatch '(?i)(?:^|\s)-NoLease\b' }
                else { $false }
            }
            'android-device' {
                if ($rest -match '(?i)^\s*(?:-Verb\s+)?["'']?(?<verb>[a-z-]+)\b["'']?') {
                    $verb = $Matches['verb'].ToLowerInvariant()
                    ($verb -in $androidMutating) -or ($verb -eq 'ready' -and $rest -match '(?i)(?:^|\s)-(?:Claim|ClaimFree)\b')
                }
                else { $false }
            }
        }
        if ($needsDeviceHolder) {
            [Console]::Error.WriteLine("REFUSED (sza device lease): a subagent names its holder - pass -Holder <label> (or set SZA_DEVICE_HOLDER) to $scriptName.ps1 so sibling subagents do not share or release each other's device lease (CANONR-1472).")
            exit 2
        }
    }
}
catch { }
exit 0
