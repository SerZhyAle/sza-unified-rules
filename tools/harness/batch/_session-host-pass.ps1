#requires -Version 7.0
<#
.SYNOPSIS
    Batch runner backend for FileDO managed sessions (TASK-FLOW 0.97 section 72).

.DESCRIPTION
    Dot-sourced by run-spec-queue.ps1 and fast tests; defines functions only, sets no preference,
    and prints nothing on load. Provides session-host config reading, %NAME%-expanded pass env
    building, dual active-child tracking, readiness-probed launch with secret-safe fallback reason,
    incremental output polling with live log teeing, persistent-server turn-completion teardown,
    JSON-RPC turn-failure and rate-limit detection, status grace, step-mark extensions, passCeiling,
    and lease heartbeat handling. Carries zero hardcoded product literals.
#>

if (-not (Test-Path -LiteralPath 'Function:\Test-SzaFileDoSessionHostReady')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-session.ps1')
}
if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoText')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}
if (-not (Test-Path -LiteralPath 'Function:\Get-LimitSignal')) {
    . (Join-Path $PSScriptRoot '_limit-hold.ps1')
}
if (-not (Test-Path -LiteralPath 'Function:\Update-LongRunAllowance')) {
    . (Join-Path $PSScriptRoot '_long-run-allowance.ps1')
}

function Get-SzaSessionHostConfig {
    <#
        Reads the optional `sessionHost` object from an agent record. Returns Disabled when absent,
        malformed, explicitly disabled, or missing a profile name.
    #>
    param([AllowNull()]$AgentRecord)
    $disabled = [pscustomobject]@{
        Enabled      = $false
        Profile      = ''
        GraceSeconds = 60
        FileDoPath   = ''
        Reason       = ''
    }
    if ($null -eq $AgentRecord) { return $disabled }
    $sh = Get-SzaSessionProp -Object $AgentRecord -Name 'sessionHost'
    if ($null -eq $sh) { return $disabled }
    if ($sh -is [string] -or $sh -is [ValueType] -or $sh -is [array]) { return $disabled }

    $enabledVal = Get-SzaSessionProp -Object $sh -Name 'enabled' $false
    $profile = ([string](Get-SzaSessionProp -Object $sh -Name 'profile' '')).Trim()
    $reason = ([string](Get-SzaSessionProp -Object $sh -Name 'reason' '')).Trim()
    $graceRaw = Get-SzaSessionProp -Object $sh -Name 'graceSeconds' $null
    $grace = 60
    if ($null -ne $graceRaw) {
        $parsedGrace = 0
        if ([int]::TryParse([string]$graceRaw, [ref]$parsedGrace) -and $parsedGrace -ge 5 -and $parsedGrace -le 300) {
            $grace = $parsedGrace
        }
    }
    $filedoPath = ([string](Get-SzaSessionProp -Object $sh -Name 'filedoPath' '')).Trim()
    $isEnabled = ($enabledVal -eq $true) -and (-not [string]::IsNullOrWhiteSpace($profile))
    return [pscustomobject]@{
        Enabled      = $isEnabled
        Profile      = $profile
        GraceSeconds = $grace
        FileDoPath   = $filedoPath
        Reason       = $reason
    }
}

function Expand-SzaAgentEnvValue {
    <#
        Expands %NAME% placeholders using Process env first, then User, then Machine.
    #>
    param([AllowNull()][AllowEmptyString()][string]$Value = '')
    if ([string]::IsNullOrEmpty($Value)) { return '' }
    return [regex]::Replace($Value, '%([A-Za-z0-9_]+)%', {
        param($m)
        $n = $m.Groups[1].Value
        $v = [Environment]::GetEnvironmentVariable($n)
        if (-not $v) { $v = [Environment]::GetEnvironmentVariable($n, 'User') }
        if (-not $v) { $v = [Environment]::GetEnvironmentVariable($n, 'Machine') }
        [string]$v
    })
}

function Build-SzaPassEnvironment {
    <#
        Builds the per-pass environment dictionary and collects secret values expanded from
        $AgentRecord.env so callers can pass them to either direct ProcessStartInfo or FileDO
        session start without ever logging secret values.
    #>
    param(
        [AllowNull()]$AgentRecord = $null,
        [string]$SessionId = '',
        [string]$AgentIdVar = '',
        [string]$RuntimeVar = '',
        [string]$ModelVar = '',
        [string]$InstanceVar = '',
        [string]$ChildRuntime = '',
        [string]$ChildModel = '',
        [string]$Instance = '',
        [string]$TicketId = '',
        [AllowNull()]$Reservation = $null,
        [string]$CompileLockName = '',
        [AllowNull()]$Pass = $null,
        [bool]$EnablePromptCaching5m = $false,
        [string]$PassTemp = ''
    )
    $envMap = [ordered]@{}
    $secrets = [Collections.Generic.List[string]]::new()

    if ($null -ne $AgentRecord) {
        $recEnv = Get-SzaSessionProp -Object $AgentRecord -Name 'env'
        if ($null -ne $recEnv) {
            if ($recEnv -is [Collections.IDictionary]) {
                foreach ($k in $recEnv.Keys) {
                    $name = [string]$k
                    $rawVal = [string]$recEnv[$k]
                    $expanded = Expand-SzaAgentEnvValue -Value $rawVal
                    $envMap[$name] = $expanded
                    if (-not [string]::IsNullOrEmpty($expanded) -and ($name -match '(?i)(token|secret|key|passwd|password|auth|cookie|credential)' -or $rawVal -match '%[A-Za-z0-9_]+%')) {
                        [void]$secrets.Add($expanded)
                    }
                }
            }
            else {
                foreach ($pair in $recEnv.PSObject.Properties) {
                    $name = [string]$pair.Name
                    $rawVal = [string]$pair.Value
                    $expanded = Expand-SzaAgentEnvValue -Value $rawVal
                    $envMap[$name] = $expanded
                    if (-not [string]::IsNullOrEmpty($expanded) -and ($name -match '(?i)(token|secret|key|passwd|password|auth|cookie|credential)' -or $rawVal -match '%[A-Za-z0-9_]+%')) {
                        [void]$secrets.Add($expanded)
                    }
                }
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($SessionId)) {
        if (-not [string]::IsNullOrWhiteSpace($AgentIdVar)) { $envMap[$AgentIdVar] = $SessionId }
        if ($AgentIdVar -cne 'SZA_AGENT_ID') { $envMap['SZA_AGENT_ID'] = $SessionId }
    }
    if (-not [string]::IsNullOrWhiteSpace($ChildRuntime)) {
        if (-not [string]::IsNullOrWhiteSpace($RuntimeVar)) { $envMap[$RuntimeVar] = $ChildRuntime }
        $envMap['SZA_AGENT_RUNTIME'] = $ChildRuntime
    }
    if (-not [string]::IsNullOrWhiteSpace($ChildModel)) {
        if (-not [string]::IsNullOrWhiteSpace($ModelVar)) { $envMap[$ModelVar] = $ChildModel }
        $envMap['SZA_AGENT_MODEL'] = $ChildModel
    }
    if (-not [string]::IsNullOrWhiteSpace($Instance)) {
        if (-not [string]::IsNullOrWhiteSpace($InstanceVar)) { $envMap[$InstanceVar] = $Instance }
        $envMap['SZA_QUEUE_INSTANCE'] = $Instance
    }

    $envMap['SZA_TICKET_SOURCE'] = 'robot'
    if (-not [string]::IsNullOrWhiteSpace($TicketId)) {
        $envMap['SZA_PASS_TICKET'] = $TicketId
    }
    $resSession = if ($null -ne $Reservation) { [string](Get-SzaSessionProp -Object $Reservation -Name 'session_id' '') } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($TicketId) -and -not [string]::IsNullOrWhiteSpace($resSession)) {
        $envMap['SZA_PASS_LEASE'] = "${TicketId}:$resSession"
    }
    if (-not [string]::IsNullOrWhiteSpace($CompileLockName)) {
        $envMap['SZA_PASS_COMPILE_LOCK'] = $CompileLockName
    }
    if ($null -ne $Pass) {
        $preamble = [string](Get-SzaSessionProp -Object $Pass -Name 'preamble' '')
        $result = [string](Get-SzaSessionProp -Object $Pass -Name 'result' '')
        if (-not [string]::IsNullOrWhiteSpace($preamble)) { $envMap['SZA_PASS_PREAMBLE'] = $preamble }
        if (-not [string]::IsNullOrWhiteSpace($result)) { $envMap['SZA_PASS_RESULT'] = $result }
    }
    if ($EnablePromptCaching5m) {
        $envMap['FORCE_PROMPT_CACHING_5M'] = '1'
    }
    if (-not [string]::IsNullOrWhiteSpace($PassTemp)) {
        $envMap['SZA_PASS_TEMP'] = $PassTemp
        $envMap['TEMP'] = $PassTemp
        $envMap['TMP'] = $PassTemp
    }

    $inheritedVars = @(
        'SZA_HARNESS_ROOT',
        'SZA_PROJECT_ROOT',
        'SZA_PROJECT_KEY',
        'SZA_PORTFOLIO_ROOT',
        'SZA_PASS_ALLOWED_DOMAINS',
        'SZA_PASS_DOMAIN_MODE',
        'SZA_PQ_PERMIT_OWNER_PID',
        'SZA_PQ_PERMIT_REPO',
        'SZA_PQ_PERMIT_ID',
        'SZA_PQ_PERMIT_PASS',
        'SZA_PQ_CROSS_AUDIT',
        'SZA_PQ_IMPL_AGENT',
        'SZA_PQ_IMPL_MODEL',
        'SZA_PQ_CROSS_AUDIT_TRIGGER',
        'SZA_PQ_CROSS_AUDIT_BOUNCE',
        'SZA_PQ_CONCURRENT',
        'SZA_PQ_AGENT',
        'SZA_PQ_ROUTE_MAX',
        'SZA_PQ_AGENT_CEILING',
        'SZA_PQ_TICKET_GRADE'
    )
    foreach ($varName in $inheritedVars) {
        if ($envMap.Contains($varName)) { continue }
        $val = [Environment]::GetEnvironmentVariable($varName)
        if (-not [string]::IsNullOrEmpty($val)) {
            $envMap[$varName] = $val
        }
    }

    return [pscustomobject]@{
        Env          = $envMap
        SecretValues = [string[]]@($secrets | Sort-Object -Property Length -Descending -Unique)
    }
}

function Write-SzaActiveChildRecord {
    <#
        Writes the active child tracking JSON to both queueRunsDir/child-<instance>.json and
        tempDir/active-child.<instance>.json, creating missing parent directories.
    #>
    param(
        [string]$RunChildPath = '',
        [string]$TempChildPath = '',
        [Parameter(Mandatory)]$Record
    )
    $json = $Record | ConvertTo-Json -Compress -Depth 6
    foreach ($path in @($RunChildPath, $TempChildPath)) {
        if ([string]::IsNullOrWhiteSpace($path)) { continue }
        $parent = Split-Path -Parent $path
        if ($parent -and -not (Test-SzaFileDoPath -Path $parent -PathType Container)) {
            New-SzaFileDoDirectory -Path $parent -Permanent
        }
        Set-SzaFileDoText -Path $path -Content $json -Replace -Bom
    }
}

function Remove-SzaActiveChildRecord {
    <#
        Removes both active-child tracking files (ignoring errors and missing files).
    #>
    param(
        [string]$RunChildPath = '',
        [string]$TempChildPath = ''
    )
    foreach ($path in @($RunChildPath, $TempChildPath)) {
        if ([string]::IsNullOrWhiteSpace($path)) { continue }
        if (Test-SzaFileDoPath -Path $path) {
            Remove-SzaFileDoItem -Path $path -Permanent -NoUndo -IgnoreErrors
        }
    }
}

function Start-SzaSessionHostPass {
    <#
        Probes FileDO session host readiness and starts a managed session for one pass.
        Never throws on unavailability or refusal; returns secret-redacted fallbackReason.
    #>
    param(
        [Parameter(Mandatory)]$SessionHostConfig,
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$Prompt,
        [Parameter(Mandatory)][string]$TicketId,
        [string]$TicketTitle = '',
        [string]$Model = '',
        [Collections.IDictionary]$Env = $null,
        [string[]]$SecretValues = @(),
        [string]$Sender = '',
        [string]$SettingsPath = ''
    )
    $secrets = [Collections.Generic.List[string]]::new()
    if ($SecretValues) {
        foreach ($s in $SecretValues) {
            if (-not [string]::IsNullOrEmpty($s) -and $s.Length -ge 4) { [void]$secrets.Add($s) }
        }
    }
    if ($null -ne $Env) {
        foreach ($k in $Env.Keys) {
            $kStr = [string]$k
            $v = [string]$Env[$k]
            if ($v.Length -ge 4 -and $kStr -notmatch '^(?i)SZA_(PASS_|PQ_)' -and $kStr -match '(?i)(token|secret|key|passwd|password|auth|cookie|credential)') {
                [void]$secrets.Add($v)
            }
        }
    }
    $secretArr = [string[]]@($secrets | Sort-Object -Property Length -Descending -Unique)

    $rawTitle = if ([string]::IsNullOrWhiteSpace($TicketTitle)) { $TicketId } else { "$TicketId $TicketTitle" }
    $title = ($rawTitle -replace '[\x00-\x1f\x7f]+', ' ').Trim()
    if ($title.Length -gt 200) { $title = $title.Substring(0, 200).Trim() }

    $ready = Test-SzaFileDoSessionHostReady -FileDoPath $SessionHostConfig.FileDoPath -Profile $SessionHostConfig.Profile -SettingsPath $SettingsPath
    if (-not $ready.ok) {
        $rawReason = if (-not [string]::IsNullOrWhiteSpace($ready.reason)) { [string]$ready.reason } else { 'host-unavailable' }
        return [pscustomobject]@{
            ok             = $false
            fallbackReason = (Protect-SzaFileDoSessionText -Text $rawReason -Secrets $secretArr)
            error          = (Protect-SzaFileDoSessionText -Text ([string]$ready.error) -Secrets $secretArr)
            exe            = [string]$ready.exe
            sessionId      = ''
            sessionLogPath = ''
            state          = ''
            profile        = $SessionHostConfig.Profile
            session        = $null
            memoryFloor    = $null
        }
    }

    $startRes = Start-SzaFileDoSession `
        -Profile $SessionHostConfig.Profile `
        -Cwd $RepoRoot `
        -Prompt $Prompt `
        -Title $title `
        -Model $Model `
        -Env $Env `
        -Sender $Sender `
        -FileDoPath $ready.exe

    $sid = if ($null -ne $startRes.session) { [string](Get-SzaSessionProp -Object $startRes.session -Name 'id' '') } else { '' }
    if (-not $startRes.ok -or [string]::IsNullOrWhiteSpace($sid)) {
        $mfObj = Get-SzaSessionProp -Object $startRes -Name 'memoryFloor'
        $isMemFloor = ($startRes.reason -ceq 'memory-floor') -or ($null -ne $mfObj)
        if ($isMemFloor) {
            $mfSafe = if ($null -ne $mfObj) {
                [pscustomobject]@{
                    status          = [string](Get-SzaSessionProp -Object $mfObj -Name 'status' 'unknown')
                    availableMb     = (Get-SzaSessionProp -Object $mfObj -Name 'availableMb')
                    totalMb         = (Get-SzaSessionProp -Object $mfObj -Name 'totalMb')
                    minFreeMemoryMb = [long](Get-SzaSessionProp -Object $mfObj -Name 'minFreeMemoryMb' 0L)
                    reason          = (Protect-SzaFileDoSessionText -Text ([string](Get-SzaSessionProp -Object $mfObj -Name 'reason' $startRes.error)) -Secrets $secretArr)
                }
            }
            else {
                ConvertFrom-SzaMemoryFloorDetail -Detail $null -FallbackError ([string]$startRes.error) -Secrets $secretArr
            }
            return [pscustomobject]@{
                ok             = $false
                fallbackReason = 'memory-floor'
                error          = $mfSafe.reason
                exe            = [string]$ready.exe
                sessionId      = ''
                sessionLogPath = ''
                state          = ''
                profile        = $SessionHostConfig.Profile
                session        = $null
                memoryFloor    = $mfSafe
            }
        }
        $rawReason = if (-not [string]::IsNullOrWhiteSpace($startRes.reason)) { [string]$startRes.reason }
                     elseif (-not [string]::IsNullOrWhiteSpace($startRes.status) -and $startRes.status -cne 'started') { [string]$startRes.status }
                     else { 'start-refused' }
        $rawErr = if (-not [string]::IsNullOrWhiteSpace($startRes.error)) { [string]$startRes.error } else { 'session start returned no session id' }
        return [pscustomobject]@{
            ok             = $false
            fallbackReason = (Protect-SzaFileDoSessionText -Text $rawReason -Secrets $secretArr)
            error          = (Protect-SzaFileDoSessionText -Text $rawErr -Secrets $secretArr)
            exe            = [string]$ready.exe
            sessionId      = ''
            sessionLogPath = ''
            state          = ''
            profile        = $SessionHostConfig.Profile
            session        = $null
            memoryFloor    = $null
        }
    }

    return [pscustomobject]@{
        ok             = $true
        fallbackReason = ''
        error          = ''
        exe            = [string]$ready.exe
        sessionId      = $sid
        sessionLogPath = [string](Get-SzaSessionProp -Object $startRes.session -Name 'logPath' '')
        state          = [string](Get-SzaSessionProp -Object $startRes.session -Name 'state' 'working')
        profile        = $SessionHostConfig.Profile
        session        = $startRes.session
        memoryFloor    = $null
    }
}

function Test-SzaSessionHostTurnFailed {
    <#
        Inspects a FileDO session host JSON-RPC / NDJSON log to detect whether the final turn ended
        in failure or a non-retryable error without a later completed turn.
    #>
    param([string]$LogBody = '')
    if ([string]::IsNullOrWhiteSpace($LogBody)) { return $false }
    $lastTurnStatus = ''
    $pendingError = $false
    foreach ($rawLine in ($LogBody -split "`r?`n")) {
        $line = ($rawLine -replace '^\[(stdout|stderr)\]\s*', '').Trim()
        if (-not $line -or -not $line.StartsWith('{')) { continue }
        $rec = $null
        try { $rec = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
        if ($null -eq $rec) { continue }
        $method = [string](Get-SzaSessionProp -Object $rec -Name 'method' '')
        $type = [string](Get-SzaSessionProp -Object $rec -Name 'type' '')
        $params = Get-SzaSessionProp -Object $rec -Name 'params'

        if ($method -ceq 'turn/completed' -and $null -ne $params) {
            $turnObj = Get-SzaSessionProp -Object $params -Name 'turn'
            $status = [string](Get-SzaSessionProp -Object $turnObj -Name 'status' '')
            if (-not $status) { $status = [string](Get-SzaSessionProp -Object $params -Name 'status' '') }
            if ($status) {
                $lastTurnStatus = $status
                if ($status -ceq 'failed') { $pendingError = $true }
                elseif ($status -ceq 'completed') { $pendingError = $false }
            }
            continue
        }

        if ($type -ceq 'assistant') {
            $isApiErr = (Get-SzaSessionProp -Object $rec -Name 'isApiErrorMessage' $false) -eq $true
            $apiErr = [string](Get-SzaSessionProp -Object $rec -Name 'apiError' '')
            $errStr = [string](Get-SzaSessionProp -Object $rec -Name 'error' '')
            $msgObj = Get-SzaSessionProp -Object $rec -Name 'message'
            $msgModel = [string](Get-SzaSessionProp -Object $msgObj -Name 'model' '')
            if ($isApiErr -or -not [string]::IsNullOrWhiteSpace($apiErr) -or -not [string]::IsNullOrWhiteSpace($errStr)) {
                $pendingError = $true
            }
            elseif ($msgModel -cne '<synthetic>') {
                $pendingError = $false
            }
            continue
        }

        if ($type -ceq 'result') {
            $isErr = (Get-SzaSessionProp -Object $rec -Name 'is_error' $false) -eq $true
            $subtype = [string](Get-SzaSessionProp -Object $rec -Name 'subtype' '')
            if ($isErr -or $subtype -match '^error') {
                $lastTurnStatus = 'failed'
                $pendingError = $true
            }
            elseif ($subtype -ceq 'success') {
                $lastTurnStatus = 'completed'
                $pendingError = $false
            }
            continue
        }

        if ($method -ceq 'error' -and $null -ne $params) {
            $willRetry = (Get-SzaSessionProp -Object $params -Name 'willRetry' $false) -eq $true
            if (-not $willRetry) { $pendingError = $true }
            continue
        }

        if (-not $method -and -not $type -and (Test-SzaSessionProp -Object $rec -Name 'result')) {
            $resObj = Get-SzaSessionProp -Object $rec -Name 'result'
            $stopReason = ([string](Get-SzaSessionProp -Object $resObj -Name 'stopReason' '')).Trim().ToLowerInvariant()
            if ($stopReason -ceq 'end_turn') {
                $lastTurnStatus = 'completed'
                $pendingError = $false
                continue
            }
            if ($stopReason -cin @('refusal', 'error', 'failed')) {
                $lastTurnStatus = 'failed'
                $pendingError = $true
                continue
            }
            if ($stopReason -cin @('cancelled', 'canceled')) {
                $lastTurnStatus = 'cancelled'
                continue
            }
        }

        if (-not $method -and -not $type -and (Test-SzaSessionProp -Object $rec -Name 'error')) {
            $errVal = Get-SzaSessionProp -Object $rec -Name 'error'
            if ($null -ne $errVal) {
                $lastTurnStatus = 'failed'
                $pendingError = $true
            }
        }
    }
    return ($lastTurnStatus -ceq 'failed' -or $pendingError)
}

function ConvertFrom-SzaLimitClockText {
    <#
        Parses a dated clock reset time ("reset at 2026-11-11 00:34:51", optionally carrying Z/UTC or +-HH:MM)
        into future unix seconds. Uses -ResetOffset (e.g. '+08:00') when the text names no zone, else local zone.
    #>
    param(
        [string]$Text = '',
        [string]$ResetOffset = ''
    )
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $all = [regex]::Matches($Text, '(?i)reset(?:s)?\s+(?:at|on)\s+(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2}(?::\d{2})?)(?:(?:\.\d+)?(Z\b|\s?UTC\b|[+-]\d{2}:?\d{2}\b))?')
    if ($all.Count -eq 0) { return $null }
    $m = $all[$all.Count - 1]
    $stamp = '{0}T{1}' -f $m.Groups[1].Value, $m.Groups[2].Value
    $parsed = [datetime]::MinValue
    if (-not [datetime]::TryParse($stamp, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsed)) { return $null }

    $parseOffset = {
        param([string]$OffStr)
        $clean = ($OffStr -replace '\s+', '').Trim()
        if (-not $clean) { return $null }
        if ($clean -match '^(?i)(Z|UTC)$') { return [TimeSpan]::Zero }
        if ($clean -match '^([+-])(\d{2}):?(\d{2})$') {
            $sign = if ($Matches[1] -ceq '-') { -1 } else { 1 }
            $hh = [int]$Matches[2]
            $mm = [int]$Matches[3]
            if ($hh -gt 14 -or $mm -gt 59) { return $null }
            return [TimeSpan]::FromMinutes($sign * ($hh * 60 + $mm))
        }
        return $null
    }

    $zone = & $parseOffset $m.Groups[3].Value
    if ($null -eq $zone -and -not [string]::IsNullOrWhiteSpace($ResetOffset)) {
        $zone = & $parseOffset $ResetOffset
    }
    $dto = if ($null -ne $zone) {
        [DateTimeOffset]::new([datetime]::SpecifyKind($parsed, [DateTimeKind]::Unspecified), $zone)
    }
    else {
        [DateTimeOffset]::new([datetime]::SpecifyKind($parsed, [DateTimeKind]::Local))
    }
    $unix = $dto.ToUnixTimeSeconds()
    if ($unix -le [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) { return $null }
    return (ConvertTo-LimitUnixSeconds $unix)
}

function Get-SzaSessionHostLimitSignal {
    <#
        Extracts a spent-limit signal from a FileDO session host JSON-RPC / NDJSON log.
        Never triggers on healthy rate-limit snapshots, ordinary prose, or `allowed_warning` events.
        Falls back to Get-LimitSignal when no structured JSON-RPC / stream-json limit signal stands.
    #>
    param(
        [string]$LogBody = '',
        $ExitCode = $null,
        [string]$Pattern = '',
        [string]$ResetOffset = ''
    )
    if (-not [string]::IsNullOrWhiteSpace($LogBody)) {
        $limitSignal = $null
        $fromExhaustedAccount = $false
        $lastAssistantWasLimit = $false
        $lastRateLimitResetsAt = $null
        $lastRateLimitType = ''
        $sawJsonRpcError = $false
        $stderrLimitSignal = $null

        $resolveResetFromText = {
            param([string]$Text)
            if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
            $r = ConvertFrom-LimitRetryText $Text
            if ($null -eq $r) { $r = ConvertFrom-LimitAbsoluteText $Text }
            if ($null -eq $r) { $r = ConvertFrom-SzaLimitClockText -Text $Text -ResetOffset $ResetOffset }
            if ($null -eq $r) {
                $utcAll = [regex]::Matches($Text, '(?i)reset(?:s)?\s+(?:(?:at|on)\s+)?(\d{4}-\d{2}-\d{2})[ T](\d{1,2}:\d{2}(?::\d{2})?)(?:\.\d+)?\s*(?:UTC|Z)\b')
                if ($utcAll.Count -gt 0) {
                    $um = $utcAll[$utcAll.Count - 1]
                    $tStr = $um.Groups[2].Value
                    if ($tStr -match '^\d:') { $tStr = '0' + $tStr }
                    $parsed = [datetime]::MinValue
                    $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
                    if ([datetime]::TryParse(('{0}T{1}' -f $um.Groups[1].Value, $tStr), [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
                        $unix = [DateTimeOffset]::new([datetime]::SpecifyKind($parsed, [DateTimeKind]::Utc)).ToUnixTimeSeconds()
                        if ($unix -gt [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) {
                            $r = ConvertTo-LimitUnixSeconds $unix
                        }
                    }
                }
            }
            return $r
        }

        $matchLimitError = {
            param([string]$CodeInfo, [string]$Message)
            if ($CodeInfo -match '(?i)usageLimit|usage_limit_reached|rateLimit|rate_limit|quota|resource_exhausted|billing_vibe_budget_exhausted|billing_.*exhausted|model_billing_denied|payment_required|\b(?:402|429)\b') { return $true }
            if (-not [string]::IsNullOrWhiteSpace($Pattern) -and -not [string]::IsNullOrWhiteSpace($Message) -and ($Message -match $Pattern)) { return $true }
            if (-not [string]::IsNullOrWhiteSpace($Message) -and ($Message -match '(?i)usage limit|rate limit|billing_vibe_budget_exhausted|billing_.*exhausted|model_billing_denied|budget exhausted|monthly included .{0,30}usage is used up|payment required|RESOURCE_EXHAUSTED|quota reached|quota|credits? (?:are )?(?:exhausted|exceeded)|hit your .{1,40}? limit|usage_limit_reached|credit balance (is )?too low|insufficient (credit|balance)|reached your specified workspace API usage limits?|\[1308\]|\b(?:http|status|error|code)\s*[:=]?\s*(?:402|429)\b|\b402\b.{0,40}(?:payment|billing|budget|vibe|quota)|\b429\b.{0,40}(?:rate|limit|quota|too many|resource_exhausted)')) { return $true }
            return $false
        }

        foreach ($rawLine in ($LogBody -split "`r?`n")) {
            $isStderr = ($rawLine -match '^\[stderr\]\s*')
            $line = ($rawLine -replace '^\[(stdout|stderr)\]\s*', '').Trim()
            if (-not $line) { continue }
            if (-not $line.StartsWith('{')) {
                if ($isStderr -and (& $matchLimitError '' $line)) {
                    $stderrLimitSignal = [pscustomobject]@{
                        Source        = 'log'
                        ResetsAt      = (& $resolveResetFromText $line)
                        RateLimitType = 'usage'
                        Pattern       = $(if ($Pattern) { $Pattern } else { 'jsonrpc:rate-limit' })
                    }
                }
                continue
            }
            $rec = $null
            try { $rec = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
            if ($null -eq $rec) { continue }
            $method = [string](Get-SzaSessionProp -Object $rec -Name 'method' '')
            $type = [string](Get-SzaSessionProp -Object $rec -Name 'type' '')
            $params = Get-SzaSessionProp -Object $rec -Name 'params'

            if ($method -ceq 'account/rateLimits/updated' -and $null -ne $params) {
                $rl = Get-SzaSessionProp -Object $params -Name 'rateLimits'
                if ($null -eq $rl) { $rl = $params }
                $ordinaryAllowed = Get-SzaSessionProp -Object $rl -Name 'ordinaryUsageAllowed' $true
                $primary = Get-SzaSessionProp -Object $rl -Name 'primary'
                $secondary = Get-SzaSessionProp -Object $rl -Name 'secondary'
                $pPct = [double](Get-SzaSessionProp -Object $primary -Name 'usedPercent' 0)
                $sPct = [double](Get-SzaSessionProp -Object $secondary -Name 'usedPercent' 0)
                $pReset = ConvertTo-LimitUnixSeconds (Get-SzaSessionProp -Object $primary -Name 'resetsAt')
                $sReset = ConvertTo-LimitUnixSeconds (Get-SzaSessionProp -Object $secondary -Name 'resetsAt')
                $rlReset = ConvertTo-LimitUnixSeconds (Get-SzaSessionProp -Object $rl -Name 'resetsAt')

                if ($null -ne $pReset) { $lastRateLimitResetsAt = $pReset; $lastRateLimitType = 'five_hour' }
                elseif ($null -ne $sReset) { $lastRateLimitResetsAt = $sReset; $lastRateLimitType = 'seven_day' }
                elseif ($null -ne $rlReset) { $lastRateLimitResetsAt = $rlReset; $lastRateLimitType = 'usage' }

                if ($ordinaryAllowed -eq $false -or $pPct -ge 100 -or $sPct -ge 100) {
                    $chosenReset = $null
                    $chosenType = 'usage'
                    if ($sPct -ge 100) {
                        $chosenReset = if ($null -ne $sReset) { $sReset } else { $rlReset }
                        $chosenType = 'seven_day'
                    }
                    elseif ($pPct -ge 100) {
                        $chosenReset = if ($null -ne $pReset) { $pReset } else { $rlReset }
                        $chosenType = 'five_hour'
                    }
                    else {
                        $chosenReset = if ($null -ne $pReset) { $pReset } elseif ($null -ne $sReset) { $sReset } else { $rlReset }
                        $chosenType = if ($lastRateLimitType) { $lastRateLimitType } else { 'usage' }
                    }
                    $limitSignal = [pscustomobject]@{
                        Source        = 'log'
                        ResetsAt      = $chosenReset
                        RateLimitType = $chosenType
                        Pattern       = $(if ($Pattern) { $Pattern } else { 'jsonrpc:rate-limit' })
                    }
                    $fromExhaustedAccount = ($ordinaryAllowed -eq $false)
                }
                continue
            }

            if ($method -ceq 'turn/completed' -and $null -ne $params) {
                $turnObj = Get-SzaSessionProp -Object $params -Name 'turn'
                $status = [string](Get-SzaSessionProp -Object $turnObj -Name 'status' '')
                if (-not $status) { $status = [string](Get-SzaSessionProp -Object $params -Name 'status' '') }
                if ($status -ceq 'failed') {
                    $errObj = Get-SzaSessionProp -Object $turnObj -Name 'error'
                    if ($null -eq $errObj) { $errObj = Get-SzaSessionProp -Object $params -Name 'error' }
                    $codeInfo = [string](Get-SzaSessionProp -Object $errObj -Name 'codexErrorInfo' '')
                    $msg = [string](Get-SzaSessionProp -Object $errObj -Name 'message' '')
                    if (& $matchLimitError $codeInfo $msg) {
                        $resetsAt = & $resolveResetFromText $msg
                        if ($null -eq $resetsAt) { $resetsAt = ConvertTo-LimitUnixSeconds (Get-SzaSessionProp -Object $errObj -Name 'resetsAt') }
                        if ($null -eq $resetsAt) { $resetsAt = $lastRateLimitResetsAt }
                        $rlType = if ($lastRateLimitType) { $lastRateLimitType } else { 'usage' }
                        $limitSignal = [pscustomobject]@{
                            Source        = 'log'
                            ResetsAt      = $resetsAt
                            RateLimitType = $rlType
                            Pattern       = $(if ($Pattern) { $Pattern } else { 'jsonrpc:rate-limit' })
                        }
                        $fromExhaustedAccount = $false
                    }
                }
                elseif ($status -ceq 'completed') {
                    if (-not ($fromExhaustedAccount -and $null -ne $ExitCode -and [int64]$ExitCode -ne 0)) {
                        $limitSignal = $null
                    }
                }
                continue
            }

            if ($method -ceq 'error' -and $null -ne $params) {
                $willRetry = (Get-SzaSessionProp -Object $params -Name 'willRetry' $false) -eq $true
                if ($willRetry) { continue }
                $errObj = Get-SzaSessionProp -Object $params -Name 'error'
                if ($null -eq $errObj) { $errObj = $params }
                $codeInfo = [string](Get-SzaSessionProp -Object $errObj -Name 'codexErrorInfo' '')
                $msg = [string](Get-SzaSessionProp -Object $errObj -Name 'message' '')
                if (& $matchLimitError $codeInfo $msg) {
                    $resetsAt = & $resolveResetFromText $msg
                    if ($null -eq $resetsAt) { $resetsAt = ConvertTo-LimitUnixSeconds (Get-SzaSessionProp -Object $errObj -Name 'resetsAt') }
                    if ($null -eq $resetsAt) { $resetsAt = $lastRateLimitResetsAt }
                    $rlType = if ($lastRateLimitType) { $lastRateLimitType } else { 'usage' }
                    $limitSignal = [pscustomobject]@{
                        Source        = 'log'
                        ResetsAt      = $resetsAt
                        RateLimitType = $rlType
                        Pattern       = $(if ($Pattern) { $Pattern } else { 'jsonrpc:rate-limit' })
                    }
                    $fromExhaustedAccount = $false
                }
                continue
            }

            if ($type -ceq 'assistant') {
                $apiErr = [string](Get-SzaSessionProp -Object $rec -Name 'apiError' '')
                $errVal = Get-SzaSessionProp -Object $rec -Name 'error' $null
                $errStr = if ($errVal -is [string]) { $errVal } elseif ($null -ne $errVal) { [string](Get-SzaSessionProp -Object $errVal -Name 'message' '') } else { '' }
                $apiStatus = [string](Get-SzaSessionProp -Object $rec -Name 'apiErrorStatus' '')
                $isApiErr = (Get-SzaSessionProp -Object $rec -Name 'isApiErrorMessage' $false) -eq $true
                $msgObj = Get-SzaSessionProp -Object $rec -Name 'message'
                $msgModel = [string](Get-SzaSessionProp -Object $msgObj -Name 'model' '')
                $msgContent = Get-SzaSessionProp -Object $msgObj -Name 'content'
                $msgParts = [Collections.Generic.List[string]]::new()
                if ($msgContent -is [string]) {
                    if ($msgContent) { [void]$msgParts.Add($msgContent) }
                }
                elseif ($null -ne $msgContent) {
                    foreach ($blk in @($msgContent)) {
                        if ($blk -is [string]) {
                            if ($blk) { [void]$msgParts.Add($blk) }
                        }
                        elseif ([string](Get-SzaSessionProp -Object $blk -Name 'type' '') -ceq 'text') {
                            $bt = [string](Get-SzaSessionProp -Object $blk -Name 'text' '')
                            if ($bt) { [void]$msgParts.Add($bt) }
                        }
                    }
                }
                $msgText = $msgParts -join "`n"
                $isSubLimit = ($apiErr -ceq 'usage_limit_reached') -or ($errStr -ceq 'rate_limit' -and ($apiStatus -ceq '429' -or [string]::IsNullOrWhiteSpace($apiStatus)))
                $hasErrMarker = ($isApiErr -or $apiStatus -cin @('400', '402', '429') -or -not [string]::IsNullOrWhiteSpace($apiErr) -or -not [string]::IsNullOrWhiteSpace($errStr) -or $msgModel -ceq '<synthetic>')
                if ($isSubLimit -or ($hasErrMarker -and (& $matchLimitError ($apiErr + ' ' + $errStr) $msgText))) {
                    $quota = Get-SzaSessionProp -Object $rec -Name 'quotaLimits'
                    $apiParams = Get-SzaSessionProp -Object $rec -Name 'apiErrorParams'
                    $rlInfo = Get-SzaSessionProp -Object $apiParams -Name 'rate_limit_info'
                    $resetsAt = ConvertTo-LimitUnixSeconds (Get-SzaSessionProp -Object $quota -Name 'resetsAt')
                    if ($null -eq $resetsAt) { $resetsAt = ConvertTo-LimitUnixSeconds (Get-SzaSessionProp -Object $rlInfo -Name 'resetsAt') }
                    if ($null -eq $resetsAt) { $resetsAt = & $resolveResetFromText $msgText }
                    if ($null -eq $resetsAt) { $resetsAt = $lastRateLimitResetsAt }
                    $rlType = [string](Get-SzaSessionProp -Object $quota -Name 'rateLimitType' '')
                    if ([string]::IsNullOrWhiteSpace($rlType)) { $rlType = [string](Get-SzaSessionProp -Object $rlInfo -Name 'rateLimitType' '') }
                    if ([string]::IsNullOrWhiteSpace($rlType)) { $rlType = if ($lastRateLimitType) { $lastRateLimitType } else { 'usage' } }
                    $limitSignal = [pscustomobject]@{
                        Source        = 'log'
                        ResetsAt      = $resetsAt
                        RateLimitType = $rlType
                        Pattern       = $(if ($Pattern) { $Pattern } else { 'stream-json:limit' })
                    }
                    $fromExhaustedAccount = $false
                    $lastAssistantWasLimit = $true
                }
                elseif ($msgModel -cne '<synthetic>' -and -not $isApiErr -and [string]::IsNullOrWhiteSpace($apiErr) -and [string]::IsNullOrWhiteSpace($errStr)) {
                    $lastAssistantWasLimit = $false
                    if (-not $fromExhaustedAccount) { $limitSignal = $null }
                }
                continue
            }

            if ($type -ceq 'result') {
                $isErr = (Get-SzaSessionProp -Object $rec -Name 'is_error' $false) -eq $true
                $subtype = [string](Get-SzaSessionProp -Object $rec -Name 'subtype' '')
                $resParts = [Collections.Generic.List[string]]::new()
                $rv = Get-SzaSessionProp -Object $rec -Name 'result'
                if ($rv -is [string] -and $rv) { [void]$resParts.Add($rv) }
                $ev = Get-SzaSessionProp -Object $rec -Name 'error'
                if ($ev -is [string] -and $ev) { [void]$resParts.Add($ev) }
                elseif ($null -ne $ev) {
                    $em = [string](Get-SzaSessionProp -Object $ev -Name 'message' '')
                    if ($em) { [void]$resParts.Add($em) }
                }
                $errsArr = Get-SzaSessionProp -Object $rec -Name 'errors'
                if ($null -ne $errsArr) {
                    foreach ($eItem in @($errsArr)) {
                        if ($eItem -is [string] -and $eItem) { [void]$resParts.Add($eItem) }
                        elseif ($null -ne $eItem) {
                            $em2 = [string](Get-SzaSessionProp -Object $eItem -Name 'message' '')
                            if ($em2) { [void]$resParts.Add($em2) }
                        }
                    }
                }
                $rm = Get-SzaSessionProp -Object $rec -Name 'message'
                if ($rm -is [string] -and $rm) { [void]$resParts.Add($rm) }
                $resText = $resParts -join ' '

                if ($isErr -or $subtype -match '^error') {
                    if (& $matchLimitError $subtype $resText) {
                        $resetsAt = & $resolveResetFromText $resText
                        if ($null -eq $resetsAt) { $resetsAt = ConvertTo-LimitUnixSeconds (Get-SzaSessionProp -Object $rec -Name 'resetsAt') }
                        if ($null -eq $resetsAt) { $resetsAt = $lastRateLimitResetsAt }
                        if ($null -eq $limitSignal) {
                            $rlType = if ($lastRateLimitType) { $lastRateLimitType } else { 'usage' }
                            $limitSignal = [pscustomobject]@{
                                Source        = 'log'
                                ResetsAt      = $resetsAt
                                RateLimitType = $rlType
                                Pattern       = $(if ($Pattern) { $Pattern } else { 'stream-json:result-limit' })
                            }
                        }
                        elseif ($null -eq $limitSignal.ResetsAt -and $null -ne $resetsAt) {
                            $limitSignal.ResetsAt = $resetsAt
                        }
                        $fromExhaustedAccount = $false
                    }
                }
                elseif ($subtype -ceq 'success') {
                    if (-not $lastAssistantWasLimit -and -not ($fromExhaustedAccount -and $null -ne $ExitCode -and [int64]$ExitCode -ne 0)) {
                        $limitSignal = $null
                    }
                }
                continue
            }

            if ($type -ceq 'rate_limit_event') {
                $info = Get-SzaSessionProp -Object $rec -Name 'rate_limit_info'
                if ($null -eq $info) { $info = $rec }
                $rlStatus = [string](Get-SzaSessionProp -Object $info -Name 'status' '')
                if ($rlStatus -ceq 'rejected') {
                    $resetsAt = ConvertTo-LimitUnixSeconds (Get-SzaSessionProp -Object $info -Name 'resetsAt')
                    $rlType = [string](Get-SzaSessionProp -Object $info -Name 'rateLimitType' 'usage')
                    if ([string]::IsNullOrWhiteSpace($rlType)) { $rlType = 'usage' }
                    $limitSignal = [pscustomobject]@{
                        Source        = 'log'
                        ResetsAt      = $resetsAt
                        RateLimitType = $rlType
                        Pattern       = $(if ($Pattern) { $Pattern } else { 'jsonrpc:rate-limit' })
                    }
                    $fromExhaustedAccount = $false
                }
                continue
            }

            if (-not $method -and -not $type -and (Test-SzaSessionProp -Object $rec -Name 'result')) {
                $resObj = Get-SzaSessionProp -Object $rec -Name 'result'
                $stopReason = ([string](Get-SzaSessionProp -Object $resObj -Name 'stopReason' '')).Trim().ToLowerInvariant()
                if ($stopReason -ceq 'end_turn') {
                    $sawJsonRpcError = $false
                    $stderrLimitSignal = $null
                    if (-not ($fromExhaustedAccount -and $null -ne $ExitCode -and [int64]$ExitCode -ne 0)) {
                        $limitSignal = $null
                    }
                }
                continue
            }

            if (-not $method -and -not $type -and (Test-SzaSessionProp -Object $rec -Name 'error')) {
                $errObj = Get-SzaSessionProp -Object $rec -Name 'error'
                if ($null -eq $errObj) { continue }
                $sawJsonRpcError = $true
                $msg = ''
                $codeInfo = ''
                if ($errObj -is [string]) {
                    $msg = $errObj
                }
                else {
                    $msg = [string](Get-SzaSessionProp -Object $errObj -Name 'message' '')
                    $dataVal = Get-SzaSessionProp -Object $errObj -Name 'data'
                    $dataStr = ''
                    if ($null -ne $dataVal) {
                        $dataStr = if ($dataVal -is [string]) { $dataVal } else { ($dataVal | ConvertTo-Json -Compress -Depth 6) }
                    }
                    if ($dataStr) {
                        $msg = if ($msg) { "$msg $dataStr" } else { $dataStr }
                    }
                    $codeParts = [Collections.Generic.List[string]]::new()
                    foreach ($ck in @('code', 'type', 'status', 'reason', 'codexErrorInfo')) {
                        $cv = Get-SzaSessionProp -Object $errObj -Name $ck
                        if ($null -ne $cv -and -not [string]::IsNullOrWhiteSpace([string]$cv)) {
                            $codeParts.Add([string]$cv)
                        }
                    }
                    $codeInfo = ($codeParts -join ' ')
                }
                if (& $matchLimitError $codeInfo $msg) {
                    $resetsAt = & $resolveResetFromText $msg
                    if ($null -eq $resetsAt -and $errObj -isnot [string]) {
                        $resetsAt = ConvertTo-LimitUnixSeconds (Get-SzaSessionProp -Object $errObj -Name 'resetsAt')
                    }
                    if ($null -eq $resetsAt) { $resetsAt = $lastRateLimitResetsAt }
                    $rlType = if ($lastRateLimitType) { $lastRateLimitType } else { 'usage' }
                    $limitSignal = [pscustomobject]@{
                        Source        = 'log'
                        ResetsAt      = $resetsAt
                        RateLimitType = $rlType
                        Pattern       = $(if ($Pattern) { $Pattern } else { 'jsonrpc:rate-limit' })
                    }
                    $fromExhaustedAccount = $false
                }
            }
        }

        if ($null -ne $limitSignal) { return $limitSignal }
        if ($null -ne $stderrLimitSignal -and ($sawJsonRpcError -or ($null -ne $ExitCode -and [int64]$ExitCode -ne 0))) {
            return $stderrLimitSignal
        }
    }

    $fb = Get-LimitSignal -LogBody $LogBody -ExitCode $ExitCode -Pattern $Pattern
    if ($null -ne $fb -and $null -eq $fb.ResetsAt -and -not [string]::IsNullOrWhiteSpace($ResetOffset)) {
        $clockReset = ConvertFrom-SzaLimitClockText -Text (Get-LimitLogTail $LogBody) -ResetOffset $ResetOffset
        if ($null -ne $clockReset) { $fb.ResetsAt = $clockReset }
    }
    return $fb
}

function Get-SzaSessionHostProviderErrorSignal {
    <#
        Extracts a transient provider/API outage signal from a FileDO session host claude-stream-json log
        without reading CLI-private transcript files. Falls back to tail log scanning via Get-ProviderErrorSignal.
    #>
    param(
        [string]$LogBody = '',
        $ExitCode = $null
    )
    if (-not [string]::IsNullOrWhiteSpace($LogBody)) {
        $providerSignal = $null
        foreach ($rawLine in ($LogBody -split "`r?`n")) {
            $line = ($rawLine -replace '^\[(stdout|stderr)\]\s*', '').Trim()
            if (-not $line -or -not $line.StartsWith('{')) { continue }
            $rec = $null
            try { $rec = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
            if ($null -eq $rec) { continue }
            $type = [string](Get-SzaSessionProp -Object $rec -Name 'type' '')
            if ($type -ceq 'assistant') {
                $apiErr = [string](Get-SzaSessionProp -Object $rec -Name 'apiError' '')
                $errVal = Get-SzaSessionProp -Object $rec -Name 'error' $null
                $errStr = if ($errVal -is [string]) { $errVal } elseif ($null -ne $errVal) { [string](Get-SzaSessionProp -Object $errVal -Name 'message' '') } else { '' }
                $apiStatus = [string](Get-SzaSessionProp -Object $rec -Name 'apiErrorStatus' '')
                $isApiErr = (Get-SzaSessionProp -Object $rec -Name 'isApiErrorMessage' $false) -eq $true
                $msgObj = Get-SzaSessionProp -Object $rec -Name 'message'
                $msgModel = [string](Get-SzaSessionProp -Object $msgObj -Name 'model' '')
                $isLimit = ($apiErr -ceq 'usage_limit_reached') -or ($errStr -ceq 'rate_limit' -and $apiStatus -ceq '429')
                if (-not $isLimit) {
                    if ($apiErr -match '(?i)server_error|overloaded|api_req_failed|ENOTFOUND|ECONNRESET|ETIMEDOUT' -or
                        $errStr -match '(?i)api_error|server_error|overloaded' -or
                        $apiStatus -match '^(500|502|503|504|529)$') {
                        $detail = if ($apiErr) { $apiErr } elseif ($errStr) { $errStr } else { "HTTP $apiStatus" }
                        $providerSignal = [pscustomobject]@{ Source = 'log'; Error = $detail }
                    }
                    elseif ($msgModel -cne '<synthetic>' -and -not $isApiErr -and [string]::IsNullOrWhiteSpace($apiErr) -and [string]::IsNullOrWhiteSpace($errStr)) {
                        $providerSignal = $null
                    }
                }
                continue
            }
            if ($type -ceq 'result') {
                $isErr = (Get-SzaSessionProp -Object $rec -Name 'is_error' $false) -eq $true
                $subtype = [string](Get-SzaSessionProp -Object $rec -Name 'subtype' '')
                if ($isErr -or $subtype -match '^error') {
                    $rv = [string](Get-SzaSessionProp -Object $rec -Name 'result' (Get-SzaSessionProp -Object $rec -Name 'error' ''))
                    if ($rv -match '(?i)(?:API Error:\s*(?:Can''t reach the API server|Overloaded|[^\r\n]+)|ENOTFOUND|ECONNRESET|ETIMEDOUT|529\s+Overloaded|\b(?:500|502|503|504|529)\b)') {
                        $providerSignal = [pscustomobject]@{ Source = 'log'; Error = $Matches[0].Trim() }
                    }
                }
                elseif ($subtype -ceq 'success') {
                    $providerSignal = $null
                }
            }
        }
        if ($null -ne $providerSignal) { return $providerSignal }
    }
    return (Get-ProviderErrorSignal -TranscriptPath '' -LogBody $LogBody -ExitCode $ExitCode)
}

function Read-SzaSessionDiskTailFallback {
    param([string]$Path, [long]$Offset)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.File]::Exists($Path)) {
        return [pscustomobject]@{ text = ''; nextOffset = $Offset }
    }
    $fs = $null
    try {
        $fs = [IO.FileStream]::new($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        if ($fs.Length -le $Offset) {
            return [pscustomobject]@{ text = ''; nextOffset = $Offset }
        }
        $null = $fs.Seek($Offset, [IO.SeekOrigin]::Begin)
        $remaining = [int][Math]::Min([long](1024 * 1024), $fs.Length - $Offset)
        $buf = [byte[]]::new($remaining)
        $read = 0
        while ($read -lt $remaining) {
            $n = $fs.Read($buf, $read, $remaining - $read)
            if ($n -le 0) { break }
            $read += $n
        }
        return [pscustomobject]@{
            text       = [Text.Encoding]::UTF8.GetString($buf, 0, $read)
            nextOffset = $Offset + [long]$read
        }
    }
    catch {
        return [pscustomobject]@{ text = ''; nextOffset = $Offset }
    }
    finally {
        if ($null -ne $fs) { $fs.Dispose() }
    }
}

function Read-SzaSessionHaltMarker {
    <#
        Reads the dispatcher's polite-halt coordination marker if present and matching $SessionId.
        Returns the parsed object or $null. Never throws.
    #>
    param([string]$Path = '', [string]$SessionId = '')
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.File]::Exists($Path)) { return $null } # native-guard: polled by wait loops
    $fs = $null
    $sr = $null
    try {
        $fs = [IO.FileStream]::new($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        $sr = [IO.StreamReader]::new($fs, [Text.Encoding]::UTF8, $true)
        $text = $sr.ReadToEnd()
        if ([string]::IsNullOrWhiteSpace($text)) { return $null }
        $rec = ConvertFrom-Json -InputObject $text -DateKind String
        if ($null -eq $rec) { return $null }
        $mSid = [string](Get-SzaSessionProp -Object $rec -Name 'sessionId' '')
        if ($mSid -and $SessionId -and $mSid -cne $SessionId) { return $null }
        return $rec
    }
    catch {
        return $null
    }
    finally {
        if ($null -ne $sr) { $sr.Dispose() }
        elseif ($null -ne $fs) { $fs.Dispose() }
    }
}

function Wait-SzaSessionHostPass {
    <#
        Polls a running FileDO session host pass, tees incremental output live to $LogFile (or console),
        enforces timeout, StatusGraceMinutes, passCeiling, step-mark extensions, and lease heartbeat,
        and cleanly stops persistent servers (working -> waiting_input) via `session stop --grace 5s`.
    #>
    param(
        [Parameter(Mandatory)][string]$SessionId,
        [Parameter(Mandatory)][string]$FileDoExe,
        [string]$InitialState = 'working',
        [string]$SessionLogPath = '',
        [string]$LogFile = '',
        [bool]$CaptureOutput = $true,
        [bool]$CompactMode = $false,
        [string]$TicketId = '',
        [string]$TitleSuffix = '',
        [string]$StatusBefore = '',
        [datetime]$Started = (Get-Date),
        [double]$TimeoutMinutes = 90,
        [double]$StatusGraceMinutes = 5.0,
        [AllowNull()]$LaunchCeiling = $null,
        [AllowNull()]$ChainSpent = $null,
        [AllowNull()]$LongRun = $null,
        [AllowNull()]$Reservation = $null,
        [string]$LeaseScript = '',
        [string]$LeaseDir = '',
        [int]$PollIntervalMs = 0,
        [string]$HaltMarkerPath = '',
        [string[]]$SecretValues = @(),
        [scriptblock]$GetTicketStatusCallback = $null,
        [scriptblock]$GetStepMarkCountCallback = $null,
        [scriptblock]$UpdateLeaseHeartbeatCallback = $null,
        [scriptblock]$OnLogPathChanged = $null
    )
    if ($PollIntervalMs -le 0) {
        $envPoll = 0
        if ($env:SZA_SESSION_HOST_POLL_MS -and [int]::TryParse($env:SZA_SESSION_HOST_POLL_MS, [ref]$envPoll) -and $envPoll -ge 10) {
            $PollIntervalMs = $envPoll
        }
        else {
            $PollIntervalMs = 500
        }
    }

    $utf8NoBom = [Text.UTF8Encoding]::new($false)
    if ($CaptureOutput -and -not [string]::IsNullOrWhiteSpace($LogFile)) {
        try {
            $logDir = Split-Path -Parent $LogFile
            if ($logDir -and -not (Test-SzaFileDoPath -Path $logDir -PathType Container)) {
                New-SzaFileDoDirectory -Path $logDir -Permanent
            }
            $fsInit = [IO.FileStream]::new($LogFile, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
            $fsInit.Dispose()
        }
        catch {
            Write-Host ("  run-spec-queue: could not initialize {0} - {1}" -f $LogFile, $_.Exception.Message) -ForegroundColor DarkYellow
        }
    }

    $logBuf = [Text.StringBuilder]::new()
    $streamState = @{
        outputOffset   = [long]0
        currentLogPath = $SessionLogPath
    }

    $appendChunk = {
        param([string]$Text)
        if ([string]::IsNullOrEmpty($Text)) { return }
        $safeText = if ($SecretValues -and $SecretValues.Count -gt 0) {
            Protect-SzaFileDoSessionText -Text $Text -Secrets $SecretValues
        } else { $Text }
        [void]$logBuf.Append($safeText)
        if ($CaptureOutput -and -not [string]::IsNullOrWhiteSpace($LogFile)) {
            $fs = $null
            try {
                $fs = [IO.FileStream]::new($LogFile, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
                $bytes = $utf8NoBom.GetBytes($safeText)
                $fs.Write($bytes, 0, $bytes.Length)
                $fs.Flush()
            }
            catch { }
            finally {
                if ($null -ne $fs) { $fs.Dispose() }
            }
        }
        elseif (-not $CaptureOutput) {
            Write-Host -NoNewline $safeText
        }
    }

    $drainOutput = {
        param([switch]$AllowDiskFallback)
        $chunks = 0
        $sawHostError = $false
        while ($chunks -lt 16) {
            $chunks++
            $out = Get-SzaFileDoSessionOutput -SessionId $SessionId -Offset $streamState.outputOffset -MaxBytes 65536 -FileDoPath $FileDoExe
            if (-not $out.ok) {
                $sawHostError = $true
                break
            }
            if (-not [string]::IsNullOrWhiteSpace($out.logPath) -and $out.logPath -cne $streamState.currentLogPath) {
                $streamState.currentLogPath = $out.logPath
                if ($null -ne $OnLogPathChanged) {
                    & $OnLogPathChanged $streamState.currentLogPath
                }
            }
            if (-not [string]::IsNullOrEmpty($out.text)) {
                & $appendChunk $out.text
            }
            if ($out.nextOffset -gt $streamState.outputOffset) {
                $streamState.outputOffset = [long]$out.nextOffset
                if ($out.eof) { break }
            }
            else {
                break
            }
        }
        if ($AllowDiskFallback -and $sawHostError -and -not [string]::IsNullOrWhiteSpace($streamState.currentLogPath)) {
            $fb = Read-SzaSessionDiskTailFallback -Path $streamState.currentLogPath -Offset $streamState.outputOffset
            if (-not [string]::IsNullOrEmpty($fb.text)) {
                & $appendChunk $fb.text
                $streamState.outputOffset = [long]$fb.nextOffset
            }
        }
    }

    $stopAndDrain = {
        $stopRes = Stop-SzaFileDoSession -SessionId $SessionId -Grace '5s' -FileDoPath $FileDoExe
        $stopped = ($stopRes.ok -or $stopRes.reason -cin @('not-found', 'ended'))
        & $drainOutput -AllowDiskFallback
        return [pscustomobject]@{
            Res     = $stopRes
            Stopped = $stopped
        }
    }

    $deadline = $started.AddMinutes($TimeoutMinutes)
    $stepMarks = if ($null -ne $GetStepMarkCountCallback) { & $GetStepMarkCountCallback $TicketId } else { $null }
    $stepMarksAtStart = $stepMarks
    $extensions = 0
    $timedOut = $false
    $stoppedAfterStatus = $false
    $ceilingBoundary = $null
    $statusMovedAt = $null
    $leaseBeatAt = $started.AddMinutes(15)
    $metadataIntervalMs = [Math]::Min(15000, [Math]::Max(200, [int]([TimeSpan]::FromMinutes($StatusGraceMinutes).TotalMilliseconds / 2)))
    $nextMetaCheckAt = $started.AddMilliseconds($metadataIntervalMs)
    $sawWorking = ($InitialState -ceq 'working')
    $statusPolls = 0
    $statusErrors = 0
    $outcome = 'ok'
    $exitCode = 0
    $sessionStopped = $false
    $haltActive = $false
    $haltPhase = ''
    $haltSawWrapWorking = $false
    $haltWrapPolls = 0
    $haltRequestedAt = $null
    $haltGraceSec = 60.0

    while ($true) {
        $hm = Read-SzaSessionHaltMarker -Path $HaltMarkerPath -SessionId $SessionId
        if ($null -ne $hm) {
            $haltActive = $true
            $newPhase = [string](Get-SzaSessionProp -Object $hm -Name 'phase' 'interrupting')
            if ([string]::IsNullOrWhiteSpace($newPhase)) { $newPhase = 'interrupting' }
            if ($newPhase -cne $haltPhase) {
                $haltPhase = $newPhase
                if ($haltPhase -ceq 'wrapping') { $haltWrapPolls = 0 }
            }
            $hmGrace = 0.0
            $hmGraceRaw = Get-SzaSessionProp -Object $hm -Name 'graceSeconds' $null
            if ($null -ne $hmGraceRaw -and [double]::TryParse([string]$hmGraceRaw, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$hmGrace) -and $hmGrace -gt 0) {
                $haltGraceSec = $hmGrace
            }
            $hmReqRaw = [string](Get-SzaSessionProp -Object $hm -Name 'requestedAt' '')
            if ($hmReqRaw) {
                $parsedReq = [DateTimeOffset]::MinValue
                if ([DateTimeOffset]::TryParse($hmReqRaw, [ref]$parsedReq)) { $haltRequestedAt = $parsedReq }
            }
        }

        & $drainOutput

        $statusRes = Get-SzaFileDoSessionStatus -SessionId $SessionId -FileDoPath $FileDoExe
        if (-not $statusRes.ok) {
            $statusErrors++
            if ($statusErrors -ge 5) {
                & $drainOutput -AllowDiskFallback
                $outcome = 'child-failed'
                $exitCode = 1
                break
            }
        }
        else {
            $statusErrors = 0
            $statusPolls++
            $sess = $statusRes.session
            $state = [string](Get-SzaSessionProp -Object $sess -Name 'state' '')
            $logPathFromStatus = [string](Get-SzaSessionProp -Object $sess -Name 'logPath' '')
            if (-not [string]::IsNullOrWhiteSpace($logPathFromStatus) -and $logPathFromStatus -cne $streamState.currentLogPath) {
                $streamState.currentLogPath = $logPathFromStatus
                if ($null -ne $OnLogPathChanged) {
                    & $OnLogPathChanged $streamState.currentLogPath
                }
            }

            if ($state -ceq 'working') {
                $sawWorking = $true
                if ($haltActive -and $haltPhase -ceq 'wrapping') { $haltSawWrapWorking = $true }
            }
            elseif ($state -ceq 'ended' -or $state -ceq 'failed') {
                & $drainOutput -AllowDiskFallback
                $rawCode = Get-SzaSessionProp -Object $sess -Name 'exitCode' $null
                $sessionStopped = $true
                if ($haltActive) {
                    $outcome = 'halted'
                    $exitCode = if ($null -ne $rawCode) { [int]$rawCode } else { 0 }
                }
                else {
                    $exitCode = if ($null -ne $rawCode) { [int]$rawCode } elseif ($state -ceq 'failed') { 1 } else { 0 }
                }
                break
            }
            elseif ($state -ceq 'waiting_input') {
                if ($haltActive -and $haltPhase -ceq 'interrupting') {
                    # Dispatcher interrupted the active turn and is delivering the wrap-up message; hold off stopping.
                    if ($null -ne $haltRequestedAt -and ([DateTimeOffset]::UtcNow - $haltRequestedAt).TotalSeconds -ge ($haltGraceSec + 15)) {
                        & $drainOutput
                        $stopInfo = & $stopAndDrain
                        $sessionStopped = $stopInfo.Stopped
                        $outcome = 'halted'
                        $exitCode = 0
                        break
                    }
                }
                elseif ($haltActive -and $haltPhase -ceq 'wrapping') {
                    $haltWrapPolls++
                    if ($haltSawWrapWorking -or $haltWrapPolls -ge 2) {
                        & $drainOutput
                        $stopInfo = & $stopAndDrain
                        $sessionStopped = $stopInfo.Stopped
                        $outcome = 'halted'
                        $exitCode = 0
                        break
                    }
                }
                elseif ($haltActive -and $haltPhase -ceq 'stopping') {
                    & $drainOutput
                    $stopInfo = & $stopAndDrain
                    $sessionStopped = $stopInfo.Stopped
                    $outcome = 'halted'
                    $exitCode = 0
                    break
                }
                elseif (-not $haltActive -and ($sawWorking -or $statusPolls -ge 1)) {
                    & $drainOutput
                    $stopInfo = & $stopAndDrain
                    $sessionStopped = $stopInfo.Stopped
                    $stopSess = $stopInfo.Res.session
                    $stopCode = Get-SzaSessionProp -Object $stopSess -Name 'exitCode' $null
                    $stopReason = [string](Get-SzaSessionProp -Object $stopSess -Name 'stopReason' '')
                    $bodySoFar = $logBuf.ToString()
                    if (Test-SzaSessionHostTurnFailed -LogBody $bodySoFar) {
                        $exitCode = if ($null -ne $stopCode -and [int]$stopCode -ne 0) { [int]$stopCode } else { 1 }
                    }
                    elseif ($stopReason -ceq 'terminated') {
                        $exitCode = 0
                    }
                    else {
                        $exitCode = if ($null -ne $stopCode) { [int]$stopCode } else { 0 }
                    }
                    break
                }
            }
        }

        $observedAt = Get-Date
        $longRunMinutes = 0.0
        if ($null -ne $LongRun) {
            # TASK-FLOW 0.101 section 76: the wait for the ticket's own long run is not the pass's time.
            $deadline = $deadline.AddMinutes((Update-LongRunAllowance -State $LongRun -Now $observedAt))
            $longRunMinutes = $LongRun.minutes
        }
        if ($observedAt -ge $deadline) {
            $timedOut = $true
            $outcome = 'timeout'
            $stopInfo = & $stopAndDrain
            $sessionStopped = $stopInfo.Stopped
            break
        }

        if ($null -ne $LaunchCeiling) {
            $launchMinutes = ($observedAt - $started).TotalMinutes - $longRunMinutes
            $chainNow = Get-PassCeilingSpend -Spent $ChainSpent -Minutes $launchMinutes -Usd $null
            $reached = Test-PassCeiling -Minutes $chainNow.minutes -Usd $chainNow.usd -Ceiling $LaunchCeiling
            if ($reached) {
                $ceilingBoundary = '{0} ceiling reached at {1:0.00} minutes, USD unknown over the pass{2}' -f $reached, $chainNow.minutes, (Get-LongRunAllowanceText $LongRun)
                Write-Host ("  {0}: {1}. Stopping session {2}." -f $TicketId, $ceilingBoundary, $SessionId)
                $stopInfo = & $stopAndDrain
                $sessionStopped = $stopInfo.Stopped
                $outcome = 'ceiling-hit'
                $stopCode = Get-SzaSessionProp -Object $stopInfo.Res.session -Name 'exitCode' $null
                $exitCode = if ($null -ne $stopCode) { [int]$stopCode } else { 1 }
                break
            }
        }

        if ($null -ne $Reservation -and $observedAt -ge $leaseBeatAt) {
            $leaseBeatAt = $observedAt.AddMinutes(15)
            if ($null -ne $UpdateLeaseHeartbeatCallback) {
                & $UpdateLeaseHeartbeatCallback $TicketId $LeaseScript $LeaseDir $Reservation
            }
        }

        if ($observedAt -ge $nextMetaCheckAt) {
            $nextMetaCheckAt = $observedAt.AddMilliseconds($metadataIntervalMs)
            if (-not $haltActive -and $null -ne $GetTicketStatusCallback) {
                $currentStatus = & $GetTicketStatusCallback $TicketId
                if ($currentStatus -and $currentStatus -ne $StatusBefore) {
                    $isTerminalOrBlocked = ($currentStatus -like 'Block*') -or ($currentStatus -eq 'Implemented') -or ($currentStatus -eq 'Verified')
                    if ($isTerminalOrBlocked) {
                        if ($null -eq $statusMovedAt) {
                            $statusMovedAt = $observedAt
                        }
                        elseif (($observedAt - $statusMovedAt).TotalMinutes -ge $StatusGraceMinutes) {
                            Write-Host ''
                            Write-Host ("  run-spec-queue: {0}{2} moved to {1} and remained running for {3} min - stopping session host pass (recorded ok)." -f $TicketId, $currentStatus, $TitleSuffix, $StatusGraceMinutes) -ForegroundColor DarkCyan
                            $stopInfo = & $stopAndDrain
                            $sessionStopped = $stopInfo.Stopped
                            $stoppedAfterStatus = $true
                            $outcome = 'ok'
                            $exitCode = 0
                            break
                        }
                    }
                    else {
                        $statusMovedAt = $null
                    }
                }
                else {
                    $statusMovedAt = $null
                }
            }

            if ($null -ne $stepMarks -and $null -ne $GetStepMarkCountCallback) {
                $nowMarks = & $GetStepMarkCountCallback $TicketId
                if ($null -ne $nowMarks -and $nowMarks -gt $stepMarks) {
                    $stepMarks = $nowMarks
                    $deadline = $observedAt.AddMinutes($TimeoutMinutes)
                    $extensions++
                    if (-not $CompactMode) {
                        Write-Host ("  {0}{3}: step {1} of its plan ticked - deadline moved to {2}." -f $TicketId, $nowMarks, $deadline.ToString('HH:mm:ss'), $TitleSuffix) -ForegroundColor DarkGray
                    }
                }
            }
        }

        Start-Sleep -Milliseconds $PollIntervalMs
    }

    return [pscustomobject]@{
        Outcome            = $outcome
        ExitCode           = $exitCode
        LogBody            = $logBuf.ToString()
        SessionLogPath     = $streamState.currentLogPath
        SessionStopped     = $sessionStopped
        Halted             = ($outcome -ceq 'halted')
        TimedOut           = $timedOut
        StoppedAfterStatus = $stoppedAfterStatus
        CeilingBoundary    = $ceilingBoundary
        StepMarks          = $stepMarks
        StepMarksAtStart   = $stepMarksAtStart
        Extensions         = $extensions
    }
}
