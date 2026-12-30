<#
guard-filedo-mcp-lease.ps1 - PreToolUse hook (Claude Code mcp__filedo__* and Antigravity call_mcp_tool via agy-hook.cjs).

Checks mutating remote FileDO MCP tool calls against <portfolio root>\stage.json -> leaseKey ->
<portfolio root>\devices\<leaseKey>.json (read-only check using _device-lease.ps1 helpers; no sweep, no heartbeat
writes, no fleet hostnames hardcoded).

Mutating tools and checked host fields:
  - write_text, replace_text, delete, undo (with run-id > 0), android_packages (with install): host
  - copy, copy_batch: host, to-host (from-host is read-only)
  - move, move_batch: host, to-host, from-host (source is removed)
  - power: host, every action except status and wake (wake changes the computer named by mac, which has no lease
    mapping here)
  - run_program, run_chain: host (they reach this guard through guard-filedo-mcp-program.ps1, CANONR-1508)
Refused without a lease question: power without a host (this PC) for shutdown, restart, sleep, hibernate and
screen-off. An MCP call has no place for the owner's word, so the refusal names the shell form that has one
(guard-host-gui.ps1, OWN_PROGRAMS_FIRST.md section 8).
Skipped without loading the lease library:
  - read-only tools, local calls (missing/empty/'local'), dry-run: true,
    undo without positive run-id, android_packages without install.

Host-to-lease mapping:
  - First matches name, ssh, or leaseKey (case-insensitive) in SZA_STAGE_CONFIG or <portfolio root>\stage.json.
  - Otherwise, if host starts with 'adb:', checks the serial suffix directly when it is a valid lease id.
  - Unknown remote hosts pass (not in fleet catalog).

Verdicts:
  - owner-hold: refused (naming owner-hold and reason).
  - self lease with matching holder: allowed.
  - self lease with a different holder label: refused.
  - foreign-stale, past TicketCeilingMinutes, or dead owner past DeviceDeadOwnerGraceMinutes: allowed.
  - foreign-live or undetermined: refused (naming holder and device-lease.ps1).

Escape hatch: SZA_HOOKS_OFF=1. Fails open on any parse, path, IO or resolver error.

Exit codes (DEVELOPMENT.md section 15):
  0  allow (or Antigravity JSON decision deny on stdout)
  2  refuse for Claude Code (reason on stderr)
#>

$script:isAgy = $false

function Allow {
    if ($script:isAgy) { [Console]::Out.WriteLine('{"decision":"allow"}') }
    exit 0
}

function Deny([string]$Message) {
    if ($script:isAgy) {
        [Console]::Out.WriteLine((@{ decision = 'deny'; reason = $Message } | ConvertTo-Json -Compress))
        exit 0
    }
    [Console]::Error.WriteLine($Message)
    exit 2
}

if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { Allow }

function Get-ObjProp($Obj, [string]$Name) {
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $null
    }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $null
}

function Get-RemoteMutatedHosts([string]$ToolName, $ToolArgs) {
    $hostFields = switch -CaseSensitive ($ToolName) {
        { $_ -in @('write_text', 'replace_text', 'delete', 'undo', 'android_packages', 'power', 'run_program', 'run_chain') } { @('host'); break }
        { $_ -in @('copy', 'copy_batch') } { @('host', 'to-host'); break }
        { $_ -in @('move', 'move_batch') } { @('host', 'to-host', 'from-host'); break }
        default { return @() }
    }
    if ($null -eq $ToolArgs) { return @() }

    $dryRun = Get-ObjProp $ToolArgs 'dry-run'
    if ($dryRun -is [bool] -and $dryRun) { return @() }

    if ($ToolName -ceq 'android_packages') {
        $install = Get-ObjProp $ToolArgs 'install'
        if ([string]::IsNullOrWhiteSpace([string]$install)) { return @() }
    }
    if ($ToolName -ceq 'power' -and ([string](Get-ObjProp $ToolArgs 'action')).Trim() -in @('status', 'wake')) { return @() }
    if ($ToolName -ceq 'undo') {
        $runId = Get-ObjProp $ToolArgs 'run-id'
        if ($null -eq $runId -or [string]::IsNullOrWhiteSpace([string]$runId)) { return @() }
        $parsedId = 0L
        if (-not [long]::TryParse([string]$runId, [ref]$parsedId) -or $parsedId -le 0) { return @() }
    }

    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $targets = [Collections.Generic.List[string]]::new()
    foreach ($field in $hostFields) {
        $val = Get-ObjProp $ToolArgs $field
        if ($null -eq $val) { continue }
        $trimmed = ([string]$val).Trim()
        if (-not $trimmed -or $trimmed -ieq 'local') { continue }
        if ($seen.Add($trimmed)) { $targets.Add($trimmed) }
    }
    return @($targets)
}

function Read-HookJsonFile([string]$Path) {
    # native-guard: hook hot path, the wrapper costs about 21 ms per call
    if (-not [IO.File]::Exists($Path)) { return $null }
    $raw = [IO.File]::ReadAllText($Path)
    if ($raw.Length -gt 0 -and $raw[0] -eq [char]0xFEFF) { $raw = $raw.Substring(1) }
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return ($raw | ConvertFrom-Json -ErrorAction Stop)
}

function Get-StageCatalogEntries {
    $stagePath = if (-not [string]::IsNullOrWhiteSpace($env:SZA_STAGE_CONFIG)) {
        $env:SZA_STAGE_CONFIG.Trim()
    }
    else {
        Join-Path (Get-PqRoot) 'stage.json'
    }
    $doc = Read-HookJsonFile $stagePath
    if ($null -eq $doc) { return @() }

    $items = [Collections.Generic.List[object]]::new()
    if ($doc -is [array]) {
        foreach ($x in $doc) { if ($null -ne $x) { $items.Add($x) } }
    }
    else {
        $stages = Get-ObjProp $doc 'stages'
        if ($null -ne $stages) { foreach ($x in @($stages)) { if ($null -ne $x) { $items.Add($x) } } }
        elseif (Get-ObjProp $doc 'ssh') { $items.Add($doc) }
        $hosts = Get-ObjProp $doc 'hosts'
        if ($null -ne $hosts) { foreach ($x in @($hosts)) { if ($null -ne $x) { $items.Add($x) } } }
    }

    $entries = [Collections.Generic.List[object]]::new()
    foreach ($item in $items) {
        $ssh = [string](Get-ObjProp $item 'ssh')
        $key = [string](Get-ObjProp $item 'leaseKey')
        $name = [string](Get-ObjProp $item 'name')
        if (-not $name) { $name = $ssh }
        if ($key) {
            $entries.Add([pscustomobject]@{ name = $name; ssh = $ssh; leaseKey = $key })
        }
    }
    return @($entries)
}

try {
    $rawInput = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($rawInput)) { Allow }
    $payload = $rawInput | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $payload) { Allow }

    $mcpTool = ''
    $toolArgs = $null
    if ($null -ne (Get-ObjProp $payload 'toolCall')) {
        $script:isAgy = $true
        $tc = $payload.toolCall
        if ([string](Get-ObjProp $tc 'name') -cne 'call_mcp_tool') { Allow }
        $callArgs = Get-ObjProp $tc 'args'
        if ($null -eq $callArgs) { Allow }
        $server = ([string](Get-ObjProp $callArgs 'ServerName')).Trim()
        if ($server -ine 'filedo') { Allow }
        $mcpTool = ([string](Get-ObjProp $callArgs 'ToolName')).Trim()
        $rawArgs = Get-ObjProp $callArgs 'Arguments'
        if ($rawArgs -is [string]) {
            if ([string]::IsNullOrWhiteSpace($rawArgs)) { Allow }
            $toolArgs = $rawArgs | ConvertFrom-Json -ErrorAction Stop
        }
        else {
            $toolArgs = $rawArgs
        }
    }
    elseif ($null -ne (Get-ObjProp $payload 'tool_name')) {
        $toolName = [string](Get-ObjProp $payload 'tool_name')
        if ($toolName -cnotmatch '^mcp__filedo__(.+)$') { Allow }
        $mcpTool = $Matches[1]
        $toolArgs = Get-ObjProp $payload 'tool_input'
    }
    else {
        Allow
    }

    $targets = @(Get-RemoteMutatedHosts -ToolName $mcpTool -ToolArgs $toolArgs)
    if ($mcpTool -ceq 'power' -and $targets.Count -eq 0) {
        $action = ([string](Get-ObjProp $toolArgs 'action')).Trim().ToLowerInvariant()
        if ($action -in @('shutdown', 'restart', 'sleep', 'hibernate', 'screen-off')) {
            Deny "REFUSED (sza host power, OWN_PROGRAMS_FIRST.md section 8): power $action without 'host' changes the owner's PC, which needs the owner's word. If the owner asked for it in this session, run it in the shell with their words: filedo power $action --yes --json # owner-word: <what the owner wrote>. For another computer pass host."
        }
    }
    if ($targets.Count -eq 0) { Allow }

    if (-not (Get-Command Get-DeviceLeasePath -CommandType Function -ErrorAction SilentlyContinue)) {
        $leaseLib = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools/harness/devices/_device-lease.ps1'
        # native-guard: hook hot path, probes for the library before it is loaded
        if (-not [IO.File]::Exists($leaseLib)) { Allow }
        $WarningPreference = 'SilentlyContinue'
        . $leaseLib
    }

    $leaseDir = Get-DeviceLeaseDir
    # native-guard: hook hot path, the wrapper costs about 21 ms per call
    if (-not [IO.Directory]::Exists($leaseDir)) { Allow }

    $catalog = @(Get-StageCatalogEntries)
    $blocks = [Collections.Generic.List[string]]::new()
    $firstLeaseKey = ''
    $timings = $null
    $callerHolder = Resolve-DeviceLeaseHolder ''
    $callerSessionId = Get-AgentSessionId

    foreach ($target in $targets) {
        $entry = $null
        foreach ($cand in $catalog) {
            if ($cand.name -ieq $target -or $cand.ssh -ieq $target -or $cand.leaseKey -ieq $target) {
                $entry = $cand
                break
            }
        }
        $leaseKey = if ($null -ne $entry) {
            [string]$entry.leaseKey
        }
        elseif ($target -match '^adb:(.+)$') {
            [string]$Matches[1]
        }
        else {
            ''
        }
        if (-not $leaseKey -or -not (Test-DeviceLeaseId $leaseKey)) { continue }

        $leasePath = Get-DeviceLeasePath $leaseKey
        $lease = Read-HookJsonFile $leasePath
        if ($null -eq $lease) { continue }

        if ([string](Get-ObjProp $lease 'sessionId') -eq 'owner-hold') {
            if (-not $firstLeaseKey) { $firstLeaseKey = $leaseKey }
            $blocks.Add("'$target' ($leaseKey), held by owner-hold (reason '$([string](Get-ObjProp $lease 'reason'))')")
            continue
        }

        if ($null -eq $timings) { $timings = Get-AgentLockTimings -Name Device }
        $liveness = Get-DeviceLeaseLiveness -Lease $lease -StaleMinutes $timings.SessionStaleMinutes
        if ($liveness -eq 'self') {
            if (Test-DeviceLeaseOwner -Lease $lease -SessionId $callerSessionId -Holder $callerHolder) { continue }
            if (-not $firstLeaseKey) { $firstLeaseKey = $leaseKey }
            $blocks.Add("'$target' ($leaseKey), held by $(Format-DeviceLeaseHolder $lease $callerSessionId)")
            continue
        }
        if ($liveness -eq 'foreign-stale') { continue }
        if ((Get-DeviceLeaseAgeMinutes $lease) -gt $timings.TicketCeilingMinutes) { continue }

        if ($liveness -eq 'foreign-live') {
            $deadExpired = $false
            if (Test-DeviceLeaseOwnerProcessGone $lease) {
                $quiet = Get-AgentOwnerQuietMinutes -SessionId ([string](Get-ObjProp $lease 'sessionId')) `
                    -TranscriptPath ([string](Get-ObjProp $lease 'transcriptPath')) -LastSeenAt (Get-ObjProp $lease 'lastSeenAt')
                if ($null -ne $quiet -and $quiet -gt $script:DeviceDeadOwnerGraceMinutes) { $deadExpired = $true }
            }
            if (-not $deadExpired) {
                if (-not $firstLeaseKey) { $firstLeaseKey = $leaseKey }
                $blocks.Add("'$target' ($leaseKey), held by $(Format-DeviceLeaseHolder $lease $callerSessionId)")
            }
            continue
        }

        # undetermined: caller identity could not be verified, so fail closed on an existing lease file.
        if (-not $firstLeaseKey) { $firstLeaseKey = $leaseKey }
        $blocks.Add("'$target' ($leaseKey), held by an unverified session '$([string](Get-ObjProp $lease 'sessionId'))' (reason '$([string](Get-ObjProp $lease 'reason'))')")
    }

    if ($blocks.Count -gt 0) {
        $msg = "REFUSED (sza filedo mcp lease): $mcpTool would mutate $($blocks -join '; '). Check with: pwsh -NoProfile -File tools/harness/devices/device-lease.ps1 -Verb Status -Id $firstLeaseKey (wait for the holder or release via device-lease.ps1 -Verb Release -Id $firstLeaseKey; never override an owner-hold)."
        Deny $msg
    }
    Allow
}
catch {
    Allow
}
exit 0
