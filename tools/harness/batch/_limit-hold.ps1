# The usage limit as the queue runner sees it (S4265): the signal a child leaves behind, and the
# one shared hold every instance waits on.
#
# Dot-sourced, never invoked. Defines functions and two process-scope variables, nothing else.
#
# WHY THE SIGNAL IS A TRANSCRIPT RECORD AND NOT TEXT. When the account's usage limit is reached the
# CLI ends the child with a synthetic assistant record in the session transcript: apiError
# `usage_limit_reached`, error `rate_limit`, apiErrorStatus 429, and quotaLimits.resetsAt in unix
# seconds beside the limit's rateLimitType. The console text carries the same fact in prose ("You've
# hit your weekly limit - resets 2pm"), but a runner without -Quiet never holds that text, and prose
# is a worse thing to match than three named fields. The runner passes `--session-id <guid>` to every
# child, so the transcript is found by name and never by guessing the project directory.
#
# WHY THE HOLD IS A FILE. Parallel instances and the watchdog's restarts all hit the same account
# limit, and a restarted runner has no memory of the one that fell. One file under the run directory,
# read before every launch, is the only state they can all see. It needs no cleanup: it expires by
# its own timestamp, and it only ever moves forward.
#
# Compatible with PowerShell 7+, and safe to load under Set-StrictMode Latest.

. (Join-Path $PSScriptRoot '..\_profile.ps1')
. (Join-Path $PSScriptRoot '_limit-tail.ps1')
. (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoText)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

$script:LimitHoldFileName = 'limit-hold.json'

# The newest hold this process knows that the file could not carry (a write that failed). Without
# it a runner that cannot write the file would also forget the limit, and launch straight into it.
$script:LimitHoldLocal = $null

# The largest value DateTimeOffset.FromUnixTimeSeconds accepts. A reset time past it is garbage and
# is dropped rather than thrown on, because a throw here would stop the wait that protects the queue.
$script:LimitMaxUnixSeconds = 253402300799

function Get-LimitPolicy {
    <#
    .SYNOPSIS
        The project's limit policy: the margin past the reset time, and the poll wait used when the
        limit carried no reset time. Both come from the profile, whose defaults the harness declares.
    #>
    # No fallback literals: the defaults are declared in _profile.ps1, and a key that is somehow
    # absent should say so (Get-SzaProfileValue throws) rather than be quietly replaced here.
    $margin = [int](Get-SzaProfileValue 'runner.limitResumeMarginSeconds')
    $poll = [int](Get-SzaProfileValue 'runner.limitPollMinutes')
    if ($margin -lt 0) { $margin = 0 }
    if ($poll -lt 1) { $poll = 1 }
    return [pscustomobject]@{ MarginSeconds = $margin; PollMinutes = $poll }
}

function Get-LimitHoldPath {
    <#
    .SYNOPSIS
        Where the hold lives: the run directory the journals are in, one file. Taking the repository
        root as an argument keeps the runner and the monitor on the same path whatever the process
        was started from.
    #>
    param([Parameter(Mandatory)][string] $RepoRoot, [string] $Agent = '')
    $runDir = Join-Path $RepoRoot (Get-SzaPath 'queueRunsDir' -Relative)
    # One account, one limit: the file is the claude agent's. Another provider's pass (the portfolio's -AgentJson) has a
    # limit of its own, so it keeps its own file and never waits on, or sets, claude's wall (and the reverse).
    $name = if ([string]::IsNullOrWhiteSpace($Agent) -or $Agent -ceq 'claude') { $script:LimitHoldFileName } else { 'limit-hold.{0}.json' -f $Agent }
    return (Join-Path $runDir $name)
}

function ConvertTo-LimitOffset {
    # A timestamp in whatever shape ConvertFrom-Json left it: a DateTime for an ISO string, or the
    # string itself. $null for anything unreadable.
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [DateTimeOffset]) { return $Value }
    if ($Value -is [datetime]) {
        return [DateTimeOffset]::new($Value.ToUniversalTime(), [TimeSpan]::Zero)
    }
    $parsed = [DateTimeOffset]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal
    if ([DateTimeOffset]::TryParse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
        return $parsed
    }
    return $null
}

function ConvertTo-LimitUnixSeconds {
    <#
    .SYNOPSIS
        A reset time as unix SECONDS, or $null. A value in milliseconds is brought down to seconds,
        and anything not positive, not numeric or past the representable range is no value at all:
        the wait has no cap, so a garbage number must never reach it.
    #>
    param($Value)
    if ($null -eq $Value) { return $null }
    $number = [int64]0
    if (-not [int64]::TryParse([string]$Value, [ref]$number)) { return $null }
    if ($number -gt 100000000000) { $number = [int64][Math]::Floor($number / 1000) }
    if ($number -le 0 -or $number -gt $script:LimitMaxUnixSeconds) { return $null }
    return $number
}

function Get-LimitJsonProperty {
    # One property of a parsed JSON object, $null when the object or the property is absent. Written
    # as a function so every reader below is safe under Set-StrictMode Latest.
    param($Object, [Parameter(Mandatory)][string] $Name)
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

# ---------------------------------------------------------------------------------------------
# The signal
# ---------------------------------------------------------------------------------------------

function Find-ChildTranscript {
    <#
    .SYNOPSIS
        The transcript a child wrote under the session id it was launched with, or $null.
    .DESCRIPTION
        The CLI keeps transcripts at <config>/projects/<slug>/<session-id>.jsonl, where the slug is
        derived from the child's working directory by the CLI's own rule. That rule is not repeated
        here: every project directory is probed for the one file name the runner chose, which is
        exact and survives a change of the rule.
    #>
    param([Parameter(Mandatory)][string] $SessionId)
    $configDir = $env:CLAUDE_CONFIG_DIR
    if ([string]::IsNullOrWhiteSpace($configDir)) {
        $homeDir = if ($env:USERPROFILE) { $env:USERPROFILE } else { $env:HOME }
        if ([string]::IsNullOrWhiteSpace($homeDir)) { return $null }
        $configDir = Join-Path $homeDir '.claude'
    }
    $projects = Join-Path $configDir 'projects'
    if (-not (Test-SzaFileDoPath -Path $projects -PathType Container)) { return $null }
    $candidates = @(foreach ($dir in @(Get-SzaFileDoChildDirectories -Path $projects)) {
            Join-Path $dir ("{0}.jsonl" -f $SessionId)
        })
    if ($candidates.Count -eq 0) { return $null }
    $found = @(Test-SzaFileDoPaths -Path $candidates -PathType Leaf)
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        if ($found[$i]) { return $candidates[$i] }
    }
    return $null
}

function Read-TranscriptLastAssistant {
    <#
    .SYNOPSIS
        The last assistant record of a transcript, read from the tail of the file.
    .DESCRIPTION
        The file of a long run is tens of megabytes, so only a window at its end is read, and the
        window grows by a factor of four until a record is found or the whole file is covered.

        Two things are NOT assistant work and are skipped: records of a sidechain (a subagent's
        turns), and every non-assistant record (the transcript ends with `last-prompt` and
        `cost-state` lines, so "the last line" is never the answer).

        An assistant-looking line that does not parse is a record this reader cannot judge, and it
        returns $null rather than reaching past it to an older record: stepping over a half-written
        last record could resurrect a limit record the child had already moved on from.
    #>
    param([Parameter(Mandatory)][string] $Path)

    $stream = $null
    try {
        $stream = [System.IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
        $length = $stream.Length
        $window = [int64]262144
        while ($true) {
            $start = [Math]::Max([int64]0, $length - $window)
            $text = Read-SzaFileDoTailText -Path $Path -Start $start -Length $length
            if ($null -eq $text) {
                [void]$stream.Seek($start, [System.IO.SeekOrigin]::Begin)
                $size = [int]($length - $start)
                $buffer = New-Object byte[] $size
                $read = 0
                while ($read -lt $size) {
                    $n = $stream.Read($buffer, $read, $size - $read)
                    if ($n -le 0) { break }
                    $read += $n
                }
                $text = [System.Text.Encoding]::UTF8.GetString($buffer, 0, $read)
            }
            $lines = @($text -split "`r?`n")
            # A window that starts mid-file starts mid-line; that first line is never trusted.
            if ($start -gt 0 -and $lines.Count -gt 0) { $lines = @($lines | Select-Object -Skip 1) }

            for ($i = $lines.Count - 1; $i -ge 0; $i--) {
                $line = $lines[$i]
                if ($line -notmatch '"type"\s*:\s*"assistant"') { continue }
                $record = $null
                try { $record = $line | ConvertFrom-Json -ErrorAction Stop } catch { return $null }
                if ($null -eq $record) { return $null }
                if ([string](Get-LimitJsonProperty $record 'type') -ne 'assistant') { continue }
                if ([bool](Get-LimitJsonProperty $record 'isSidechain')) { continue }
                return $record
            }
            if ($start -eq 0) { return $null }
            $window = $window * 4
            # A record that does not fit in half a gigabyte is not one this reader will chase.
            if ($window -gt 536870912) { return $null }
        }
    } catch {
        return $null
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

function ConvertFrom-LimitRetryText {
    <#
    .SYNOPSIS
        The reset time a CLI names as a duration - "try again in 3 days 2 hours 5 minutes", "retry in 45 min" - as unix
        seconds, or $null when the text carries none or one past a month (garbage must not become a long wait).
    #>
    param([string] $Text)
    if ($Text -notmatch '(?i)(?:try again|retry|resets?|available again)\s+in\s+(?<span>(?:\d+\s*[a-z]+(?:\s*,\s*|\s+and\s+|\s+)?)+)') { return $null }
    $total = [int64]0
    foreach ($m in [regex]::Matches($Matches['span'], '(?i)(\d+)\s*(d|h|m|s)')) {
        $n = [int64]$m.Groups[1].Value
        switch ($m.Groups[2].Value.ToLowerInvariant()) {
            'd' { $total += $n * 86400 }
            'h' { $total += $n * 3600 }
            'm' { $total += $n * 60 }
            's' { $total += $n }
        }
    }
    if ($total -le 0 -or $total -gt 31 * 86400) { return $null }
    return ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + $total)
}

function ConvertFrom-LimitAbsoluteText {
    <#
    .SYNOPSIS
        The reset time a message names as a clock time in UTC - "You will regain access on 2026-12-01 at 00:00 UTC"
        (a workspace's monthly spend limit) - as unix seconds, or $null when the text carries none or names a time
        already past. The last match counts: a log quotes older messages above the real one.
    #>
    param([string] $Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $all = [regex]::Matches($Text, '(?i)regain access on\s+(\d{4}-\d{2}-\d{2})\s+at\s+(\d{1,2}:\d{2})(?::\d{2})?\s*UTC')
    if ($all.Count -eq 0) { return $null }
    $m = $all[$all.Count - 1]
    $parsed = [datetime]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    if (-not [datetime]::TryParse(('{0}T{1}' -f $m.Groups[1].Value, $m.Groups[2].Value), [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) { return $null }
    $unix = [DateTimeOffset]::new([datetime]::SpecifyKind($parsed, [DateTimeKind]::Utc)).ToUnixTimeSeconds()
    if ($unix -le [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) { return $null }
    return (ConvertTo-LimitUnixSeconds $unix)
}

function Get-LimitRecordText {
    # The text of an assistant record's content blocks, '' when it has none.
    param($Record)
    $message = Get-LimitJsonProperty $Record 'message'
    $parts = foreach ($block in @(Get-LimitJsonProperty $message 'content')) {
        if ($block -is [string]) { $block } elseif ([string](Get-LimitJsonProperty $block 'type') -eq 'text') { [string](Get-LimitJsonProperty $block 'text') }
    }
    return (@($parts) -join "`n")
}

# CANONR-1598: a provider whose server is reachable over a local port (the `local` llama.cpp router) ends a pass with a
# refused connection when that server is not running. The record's limit pattern matches it so the ticket moves on, but it
# is no spent quota: the kind `server-down` lets every message say so. Plain text in, $true when it names a refused connection.
function Test-LimitServerDownText {
    param([string] $Text = '')
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    return [bool]($Text -match '(?i)connection[ ]refused|ECONNREFUSED|unable[ ]to[ ]connect')
}

# The words for a limit kind in a sentence that names what is in force: `usage limit` for the plain kind (the kind text
# `usage` is not said twice), `<kind> usage limit` for a named one (`five_hour`), and the server outage in its own words.
function Format-LimitKind {
    param([string] $Type = '')
    if ([string]::IsNullOrWhiteSpace($Type) -or $Type -ceq 'usage') { return 'usage limit' }
    if ($Type -ceq 'server-down') { return 'server outage (the provider''s server does not answer)' }
    return "$Type usage limit"
}

function Get-LimitSignal {
    <#
    .SYNOPSIS
        The limit a finished child ended on, or $null when it did not end on one.
    .DESCRIPTION
        With a transcript, the transcript decides and the log is never consulted: the last assistant
        record is a limit hit when its apiError is `usage_limit_reached`, or its error is
        `rate_limit` with apiErrorStatus 429. A limit record FOLLOWED by ordinary assistant work is a
        past event the child survived, so only the last record counts.

        A provider's own limit may not look like either: a workspace that spent its monthly limit answers HTTP 400
        and the record carries error `unknown`, apiErrorStatus 400 and isApiErrorMessage true, with the message
        ("API Error: 400 You have reached your specified workspace API usage limits. You will regain access on
        2026-12-01 at 00:00 UTC.") as its only text. With -Pattern (the agent record's limitDetector.pattern) such
        a last record - an API error message whose text matches - is a limit hit too, and the reset time is read
        from that text (seen live on 2026-11-23, the claude-api provider).

        Without a transcript, only the last 40 lines of the captured log are matched (Get-LimitLogTail),
        and only for a child that exited with a non-zero code (TASK-FLOW 0.50): `hit your .{1,40} limit`
        for Claude's own prose, else -Pattern. The tail and the exit code are what keep a child that
        merely wrote ABOUT limits (this very mechanism's tickets) from being read as one: a match
        before the tail, and any match of a child that exited 0 or whose exit code was not read, is no
        limit.

        With neither, $null: the run stays whatever it was.
    .OUTPUTS
        Source ('transcript' or 'log'), ResetsAt (unix seconds or $null), RateLimitType, Pattern.
    #>
    param(
        [string] $TranscriptPath = '',
        [string] $LogBody = '',
        $ExitCode = $null,
        # The limit text of a provider other than claude (its agent record's limitDetector.pattern); empty = claude's own prose.
        [string] $Pattern = ''
    )

    if (-not [string]::IsNullOrWhiteSpace($TranscriptPath) -and (Test-SzaFileDoPath -Path $TranscriptPath -PathType Leaf)) {
        $record = Read-TranscriptLastAssistant -Path $TranscriptPath
        if ($null -eq $record) { return $null }

        $apiError = [string](Get-LimitJsonProperty $record 'apiError')
        $error_ = [string](Get-LimitJsonProperty $record 'error')
        $status = [string](Get-LimitJsonProperty $record 'apiErrorStatus')
        $isLimit = ($apiError -eq 'usage_limit_reached') -or ($error_ -eq 'rate_limit' -and $status -eq '429')
        $patternText = ''
        if (-not $isLimit -and -not [string]::IsNullOrWhiteSpace($Pattern) -and [bool](Get-LimitJsonProperty $record 'isApiErrorMessage')) {
            $patternText = Get-LimitRecordText $record
            if ($patternText -match $Pattern) { $isLimit = $true }
        }
        if (-not $isLimit) { return $null }

        # The same facts repeat under apiErrorParams.rate_limit_info, so either spelling is enough.
        $quota = Get-LimitJsonProperty $record 'quotaLimits'
        $info = Get-LimitJsonProperty (Get-LimitJsonProperty $record 'apiErrorParams') 'rate_limit_info'
        $resetsAt = ConvertTo-LimitUnixSeconds (Get-LimitJsonProperty $quota 'resetsAt')
        if ($null -eq $resetsAt) { $resetsAt = ConvertTo-LimitUnixSeconds (Get-LimitJsonProperty $info 'resetsAt') }
        $type = [string](Get-LimitJsonProperty $quota 'rateLimitType')
        if ([string]::IsNullOrWhiteSpace($type)) { $type = [string](Get-LimitJsonProperty $info 'rateLimitType') }
        if ([string]::IsNullOrWhiteSpace($type)) { $type = 'unknown' }
        if ($patternText) {
            # The provider's own message: its text names the reset time, as a clock time in UTC or as a span.
            if ($null -eq $resetsAt) { $resetsAt = ConvertFrom-LimitAbsoluteText $patternText }
            if ($null -eq $resetsAt) { $resetsAt = ConvertFrom-LimitRetryText $patternText }
            $patternKind = if (Test-LimitServerDownText $patternText) { 'server-down' } else { 'usage' }
            return [pscustomobject]@{ Source = 'transcript'; ResetsAt = $resetsAt; RateLimitType = $patternKind; Pattern = $Pattern }
        }
        return [pscustomobject]@{ Source = 'transcript'; ResetsAt = $resetsAt; RateLimitType = $type; Pattern = $null }
    }

    if (-not [string]::IsNullOrWhiteSpace($LogBody) -and $null -ne $ExitCode -and [int64]$ExitCode -ne 0) {
        $tail = Get-LimitLogTail $LogBody
        if ([string]::IsNullOrWhiteSpace($Pattern)) {
            if ($tail -match 'hit your (.{1,40}?) limit') {
                return [pscustomobject]@{ Source = 'log'; ResetsAt = $null; RateLimitType = $Matches[1].Trim(); Pattern = 'hit your (.{1,40}?) limit' }
            }
        }
        elseif ($tail -match $Pattern) {
            $type = if ($Matches.Count -gt 1) { ([string]$Matches[1]).Trim() } else { '' }
            if ([string]::IsNullOrWhiteSpace($type)) { $type = if (Test-LimitServerDownText $tail) { 'server-down' } else { 'usage' } }
            $logReset = ConvertFrom-LimitRetryText $tail
            if ($null -eq $logReset) { $logReset = ConvertFrom-LimitAbsoluteText $tail }
            return [pscustomobject]@{ Source = 'log'; ResetsAt = $logReset; RateLimitType = $type; Pattern = $Pattern }
        }
    }
    return $null
}

function Get-ProviderErrorSignal {
    <#
    .SYNOPSIS
        The API error or infrastructure outage a finished child ended on, or $null.
    .DESCRIPTION
        With a transcript, the last assistant record is checked: if apiError or error indicates
        an outage, server error, or connection failure rather than a rate limit (which Get-LimitSignal
        handles).
        Without a transcript (or where the transcript record has no error), and only for a child
        that did not exit 0, the tail of the log is inspected for API error messages
        ("API Error: Can't reach the API server", "ENOTFOUND", "ECONNRESET", "ETIMEDOUT", "529 Overloaded",
        or "API Error").
    #>
    param(
        [string] $TranscriptPath = '',
        [string] $LogBody = '',
        $ExitCode = $null
    )

    if (-not [string]::IsNullOrWhiteSpace($TranscriptPath) -and (Test-SzaFileDoPath -Path $TranscriptPath -PathType Leaf)) {
        $record = Read-TranscriptLastAssistant -Path $TranscriptPath
        if ($null -ne $record) {
            $apiError = [string](Get-LimitJsonProperty $record 'apiError')
            $error_ = [string](Get-LimitJsonProperty $record 'error')
            $status = [string](Get-LimitJsonProperty $record 'apiErrorStatus')

            $isLimit = ($apiError -eq 'usage_limit_reached') -or ($error_ -eq 'rate_limit' -and $status -eq '429')
            if (-not $isLimit) {
                if ($apiError -match '(?i)server_error|overloaded|api_req_failed|ENOTFOUND|ECONNRESET|ETIMEDOUT' -or
                    $error_ -match '(?i)api_error|server_error|overloaded' -or
                    $status -match '^(500|502|503|504|529)$') {
                    $detail = if ($apiError) { $apiError } elseif ($error_) { $error_ } else { "HTTP $status" }
                    return [pscustomobject]@{ Source = 'transcript'; Error = $detail }
                }
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($LogBody) -and ($null -eq $ExitCode -or [int64]$ExitCode -ne 0)) {
        $tail = if ($LogBody.Length -gt 4000) { $LogBody.Substring($LogBody.Length - 4000) } else { $LogBody }
        if ($tail -match '(?i)(?:API Error:\s*(?:Can''t reach the API server|Overloaded|[^\r\n]+)|ENOTFOUND|ECONNRESET|ETIMEDOUT|529\s+Overloaded)') {
            return [pscustomobject]@{ Source = 'log'; Error = $Matches[0].Trim() }
        }
    }
    return $null
}

# ---------------------------------------------------------------------------------------------
# The hold
# ---------------------------------------------------------------------------------------------

function Read-LimitHold {
    <#
    .SYNOPSIS
        The hold record in the file, or $null when there is none or it cannot be read.
    .DESCRIPTION
        An unreadable file is no hold: a wait that could not be read must not become a wait that
        cannot end. The file is replaced atomically by its writer, so a reader sees the old record
        or the new one and never half of one.
    #>
    param([Parameter(Mandatory)][string] $Path)
    if (-not (Test-SzaFileDoPath -Path $Path -PathType Leaf)) { return $null }
    $data = $null
    try { $data = Get-SzaFileDoText -Path $Path | ConvertFrom-Json -ErrorAction Stop } catch { return $null }
    if ($null -eq $data) { return $null }

    $resetsAt = ConvertTo-LimitUnixSeconds (Get-LimitJsonProperty $data 'resetsAt')
    if ($null -eq $resetsAt) {
        # A hold written by hand may carry only the ISO form.
        $iso = ConvertTo-LimitOffset (Get-LimitJsonProperty $data 'resetsAtIso')
        if ($null -ne $iso) { $resetsAt = ConvertTo-LimitUnixSeconds $iso.ToUnixTimeSeconds() }
    }
    return [pscustomobject]@{
        ResetsAt      = $resetsAt
        RateLimitType = [string](Get-LimitJsonProperty $data 'rateLimitType')
        WrittenAt     = ConvertTo-LimitOffset (Get-LimitJsonProperty $data 'writtenAt')
        Instance      = [string](Get-LimitJsonProperty $data 'instance')
        Ticket        = [string](Get-LimitJsonProperty $data 'ticket')
    }
}

function Get-LimitHoldUntil {
    <#
    .SYNOPSIS
        The moment a hold stops holding, as a DateTimeOffset, or $null for a hold that names no time.
    .DESCRIPTION
        Known reset: that time plus the margin. No reset: the moment it was written plus the poll
        wait, after which one child is launched as the probe.
    #>
    param($Hold, [Parameter(Mandatory)] $Policy)
    if ($null -eq $Hold) { return $null }
    if ($null -ne $Hold.ResetsAt) {
        return [DateTimeOffset]::FromUnixTimeSeconds([int64]$Hold.ResetsAt).AddSeconds($Policy.MarginSeconds)
    }
    if ($null -ne $Hold.WrittenAt) { return $Hold.WrittenAt.AddMinutes($Policy.PollMinutes) }
    return $null
}

function Get-LimitHoldState {
    <#
    .SYNOPSIS
        What the runner has to know before a launch: whether a hold is active, until when, and why.
    .DESCRIPTION
        Reads only. The file and this process's own memory of a hold it failed to write are both
        consulted and the one that holds longer wins, so a runner whose disk is unwritable still
        stops launching into a limit it has just seen.
    #>
    param([Parameter(Mandatory)][string] $Path)

    $policy = Get-LimitPolicy
    $hold = Read-LimitHold -Path $Path
    $local = $script:LimitHoldLocal
    if ($null -ne $local) {
        $fileUntil = Get-LimitHoldUntil -Hold $hold -Policy $policy
        $localUntil = Get-LimitHoldUntil -Hold $local -Policy $policy
        if ($null -eq $fileUntil -or ($null -ne $localUntil -and $localUntil -gt $fileUntil)) { $hold = $local }
    }

    $until = Get-LimitHoldUntil -Hold $hold -Policy $policy
    $now = [DateTimeOffset]::UtcNow
    $active = ($null -ne $until -and $until -gt $now)
    return [pscustomobject]@{
        Active        = $active
        Until         = $until
        Mode          = if ($null -eq $hold) { 'none' } elseif ($null -ne $hold.ResetsAt) { 'resetsAt' } else { 'poll' }
        ResetsAt      = if ($null -eq $hold) { $null } else { $hold.ResetsAt }
        RateLimitType = if ($null -eq $hold) { '' } else { $hold.RateLimitType }
        WrittenAt     = if ($null -eq $hold) { $null } else { $hold.WrittenAt }
        Instance      = if ($null -eq $hold) { '' } else { $hold.Instance }
        Ticket        = if ($null -eq $hold) { '' } else { $hold.Ticket }
    }
}

function Write-LimitHold {
    <#
    .SYNOPSIS
        Record a limit hit in the shared hold, raising the reset time and never lowering it.
    .DESCRIPTION
        The rules, in the order they are applied to what is already on disk:

          - A reset time not greater than the one on disk is not written. The same limit seen by
            three instances writes once, and a stale reading cannot pull a wait back in. This holds
            whether or not the record on disk has expired.
          - A hit with no reset time never replaces a hold that is still running.
          - A known reset time replaces a hold that was only a poll wait: information beats a guess.
          - Otherwise the record is written.

        The read-compare-write runs under a named mutex, because three children failing within
        seconds of each other is the case this exists for, and an unguarded compare lets a smaller
        value written second overwrite a larger one written first. The replace itself is a move of
        a finished temp file, so a reader never meets a partial record.

        Returns the hold state as it stands after the call.
    #>
    param(
        [Parameter(Mandatory)][string] $Path,
        $ResetsAt = $null,
        [string] $RateLimitType = '',
        [string] $Instance = '',
        [string] $Ticket = ''
    )

    $policy = Get-LimitPolicy
    $resets = ConvertTo-LimitUnixSeconds $ResetsAt
    $now = [DateTimeOffset]::UtcNow

    $mutex = $null
    $owned = $false
    try {
        $sha = [System.Security.Cryptography.SHA1]::Create()
        $key = ([System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Path.ToLowerInvariant())))).Replace('-', '')
        $mutex = [System.Threading.Mutex]::new($false, "Global\sza-limit-hold-$key")
        try { $owned = $mutex.WaitOne(5000) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
    } catch {
        $mutex = $null
        $owned = $false
    }

    try {
        $existing = Read-LimitHold -Path $Path
        $existingUntil = Get-LimitHoldUntil -Hold $existing -Policy $policy
        $live = ($null -ne $existingUntil -and $existingUntil -gt $now)

        $write = $true
        if ($null -ne $existing -and $null -ne $existing.ResetsAt -and $null -ne $resets -and $resets -le $existing.ResetsAt) {
            $write = $false
        } elseif ($null -eq $resets -and $live) {
            $write = $false
        }

        if ($write) {
            $record = [ordered]@{
                resetsAt      = $resets
                resetsAtIso   = if ($null -ne $resets) { [DateTimeOffset]::FromUnixTimeSeconds($resets).UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'") } else { $null }
                rateLimitType = $RateLimitType
                writtenAt     = $now.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
                instance      = $Instance
                ticket        = $Ticket
            }
            $written = $false
            $temp = $null
            try {
                $dir = Split-Path -Parent $Path
                if (-not (Test-SzaFileDoPath -Path $dir -PathType Container)) { New-SzaFileDoDirectory -Path $dir -Permanent }
                $temp = "{0}.{1}.tmp" -f $Path, $PID
                Set-SzaFileDoText -Path $temp -Content ($record | ConvertTo-Json -Compress) -Replace
                Move-SzaFileDoReplace -Source $temp -Destination $Path
                $written = $true
            } catch {
                if ($null -ne $temp) { Remove-SzaFileDoItem -Path $temp -Permanent -NoUndo -IgnoreErrors }
            }
            if (-not $written) {
                $script:LimitHoldLocal = [pscustomobject]@{
                    ResetsAt = $resets; RateLimitType = $RateLimitType; WrittenAt = $now
                    Instance = $Instance; Ticket = $Ticket
                }
            }
        }
    } finally {
        if ($owned) { try { $mutex.ReleaseMutex() } catch { } }
        if ($null -ne $mutex) { $mutex.Dispose() }
    }
    return (Get-LimitHoldState -Path $Path)
}

function Wait-LimitHold {
    <#
    .SYNOPSIS
        Block while a hold is active. $true when the caller may launch, $false when a stop file
        appeared first.
    .DESCRIPTION
        Sleeps in slices of at most -SliceSeconds (15 by default) and re-reads the hold and the
        stop files on every slice: the operator's stop still
        works during a wait of days, a hold another instance raised is followed, and a hold the
        operator deleted ends the wait within one slice.

        One line when the wait starts and one when it ends, none per slice. There is no cap: a
        weekly limit is a wait of days and a sleeping runner costs nothing.
    #>
    param(
        [Parameter(Mandatory)][string] $Path,
        [string[]] $StopFile = @(),
        [string] $Instance = '',
        [int] $SliceSeconds = 15
    )

    if ($SliceSeconds -lt 1) { $SliceSeconds = 1 }
    $announced = $false
    while ($true) {
        $state = Get-LimitHoldState -Path $Path
        if (-not $state.Active) {
            if ($announced) {
                Write-Host ("run-spec-queue: instance '{0}' - the limit wait is over, resuming." -f $Instance) -ForegroundColor Cyan
            }
            return $true
        }
        $stops = @($StopFile | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($stops.Count -gt 0) {
            $stopHits = @(Test-SzaFileDoPaths -Path $stops)
            if ($stopHits -contains $true) { return $false }
        }
        if (-not $announced) {
            $announced = $true
            $kind = if ([string]::IsNullOrWhiteSpace($state.RateLimitType)) { 'usage' } else { $state.RateLimitType }
            $how = if ($state.Mode -eq 'resetsAt') { 'reported reset plus margin' } else { 'no reset time reported, polling' }
            Write-Host ("run-spec-queue: instance '{0}' is waiting for the {1} limit - no child starts until {2} ({3}); a stop file ends the wait." -f `
                    $Instance, $kind, $state.Until.LocalDateTime.ToString('yyyy-MM-dd HH:mm:ss'), $how) -ForegroundColor Yellow
        }
        $remaining = [Math]::Ceiling(($state.Until - [DateTimeOffset]::UtcNow).TotalSeconds)
        $sleep = [int][Math]::Max(1, [Math]::Min($SliceSeconds, $remaining))
        Wait-SzaFileDoDuration -Duration "${sleep}s"
    }
}
