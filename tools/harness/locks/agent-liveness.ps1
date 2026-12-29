# Whether the owner of a lock, a queue ticket or a lease is still at work: the one rule, without the 2,600 lines of the
# lock library (CANONR-1207). Dot-sourced by agent-lock.ps1, and by spec_catalog/_lib.ps1 for the occupancy markers of
# the queue file, both times after agent-lock-base.ps1 and chat/agent-chat-store.ps1 (which loads agent-identity.ps1).
# Defines functions only.

function Get-AgentSessionId {
    <#
    .SYNOPSIS
        Identity of the calling agent session, never empty.
    .DESCRIPTION
        No session id in the environment - a plain shell, a cron run, a nested tool - falls back
        to a process-scoped identity so the caller is still distinguishable. Liveness for such an
        identity degrades to its wall-clock ceiling, which is why this returns the fallback rather
        than $null: a caller that must name someone is better served by "pid-1234" than by blank.

        Added by S1596 as the shared accessor for an idiom that had been inlined four times.
        Existing call sites are left as they are - converting them is a separate change.
    #>
    # S2372: the chain itself lives in agent-identity.ps1 (FMS_AGENT_ID, then the session id, then
    # pid-<PID>), so the lock, the lease, the queue and the chat name one agent the same way.
    return Get-AgentIdentityId
}

function Get-AgentLivenessChatLastSeen {
    param([Parameter(Mandatory)][string]$AgentId)
    if (Test-Path -LiteralPath 'Function:\Get-AgentChatLastSeen') {
        return (Get-AgentChatLastSeen -AgentId $AgentId)
    }
    $chatDir = ''
    try {
        $override = Get-SzaEnv 'AGENT_CHAT_ROOT'
        $chatDir = if (-not [string]::IsNullOrWhiteSpace($override)) { $override } else { Get-SzaPath 'agentChatDir' }
    }
    catch { return $null }
    # native-guard: skip loading chat store when chat folder does not exist
    if ([string]::IsNullOrWhiteSpace($chatDir) -or -not [IO.Directory]::Exists($chatDir)) { return $null }
    $storeLib = Get-SzaHarnessScript 'chat/agent-chat-store.ps1'
    # native-guard: lazy load chat store
    if (-not [IO.File]::Exists($storeLib)) { return $null }
    . $storeLib
    if (Test-Path -LiteralPath 'Function:\Get-AgentChatLastSeen') {
        return (Get-AgentChatLastSeen -AgentId $AgentId)
    }
    return $null
}

function Get-AgentSessionTranscriptPath {
    <#
    .SYNOPSIS
        Full path of an agent session's transcript file, or $null when it cannot be located.
    .DESCRIPTION
        Resolved ONCE, at enqueue time, and stored in the ticket. A queue poll runs every few
        seconds and must read small files only (S1432 strategic 3.2) - rescanning the whole
        ~/.claude/projects tree on each poll would break that.
    #>
    param([string]$SessionId)

    if ([string]::IsNullOrWhiteSpace($SessionId)) { return $null }
    $projectsRoot = Join-Path $env:USERPROFILE '.claude\projects'
    # native-guard: per-session transcript lookup
    if (-not [IO.Directory]::Exists($projectsRoot)) { return $null }
    $fileName = "$SessionId.jsonl"
    try {
        # native-guard: per-session transcript lookup
        foreach ($dir in [IO.Directory]::EnumerateDirectories($projectsRoot)) {
            $candidate = [System.IO.Path]::Combine($dir, $fileName)
            # native-guard: per-project transcript scan loop (~20 ms/call vs <0.01 ms native)
            if ([System.IO.File]::Exists($candidate)) { return $candidate }
        }
    } catch { }
    return $null
}

function Get-AgentOwnerQuietMinutes {
    <#
    .SYNOPSIS
        Minutes since the freshest sign of life from a session, or $null when no mark is readable.
    .DESCRIPTION
        S2413. The marks are exactly the ones Get-AgentTicketLiveness already judges by - the
        transcript write counting the subagent subtree, the record's own heartbeat, the newest chat
        line - so a signal built on this number and the eviction built on that verdict can never
        disagree about the same owner (S1621). No fourth source is added here.

        It reports a number and judges nothing: no threshold is read, because a threshold belongs to
        the resource and every caller already takes its own from $Script:AgentLockTimings.

        The transcript path is resolved only when the caller has none - resolving it walks the whole
        projects tree, while every record that matters stored the path at enqueue time.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$SessionId,
        [string]$TranscriptPath,
        # Epoch milliseconds, as a ticket or a lease stores its heartbeat.
        [object]$LastSeenAt
    )

    if ([string]::IsNullOrWhiteSpace($SessionId)) { return $null }

    if ([string]::IsNullOrWhiteSpace($TranscriptPath)) {
        try { $TranscriptPath = Get-AgentSessionTranscriptPath -SessionId $SessionId } catch { $TranscriptPath = $null }
    }

    $marks = @()
    if (-not [string]::IsNullOrWhiteSpace($TranscriptPath)) {
        try {
            $write = Get-AgentSessionTranscriptLastWrite -TranscriptPath $TranscriptPath
            if ($null -ne $write) { $marks += $write }
        }
        catch { }
    }
    if ($null -ne $LastSeenAt -and "$LastSeenAt" -ne '') {
        try { $marks += [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$LastSeenAt).LocalDateTime } catch { }
    }
    try {
        $chatSeen = Get-AgentLivenessChatLastSeen -AgentId $SessionId
        if ($null -ne $chatSeen) { $marks += $chatSeen.ToLocalTime() }
    }
    catch { }

    if ($marks.Count -eq 0) { return $null }
    $freshest = @($marks | Sort-Object -Descending)[0]
    return [math]::Round(((Get-Date) - $freshest).TotalMinutes, 1)
}

function Get-AgentSessionTranscriptLastWrite {
    <#
    .SYNOPSIS
        Newest write time of a session's transcript, counting its subagents' transcripts too.
        $null when neither exists.
    .DESCRIPTION
        S2408 decision 7. A session that hands its work to a subagent writes nothing to
        <session>.jsonl for the whole run, while <session>/subagents/*.jsonl is written
        continuously - measured 2026-09-03, a six-minute gap between the two on a session that was
        editing the whole time, and on 2026-09-02 an eleven-minute one that lost its Code.Scripts
        lock to the ten-minute staleness window while its owner was mid-edit.

        Both the lock library's liveness and the lease's quiet-time reading call THIS function, so
        the two cannot judge different sets of files and disagree about one agent (S1621).

        Only the one session's own directory is enumerated, never the whole projects tree: this is
        called from the queue poll, which must read small (S1432 strategic 3.2). Measured warm at
        1.7 ms against a live session directory.
    #>
    param([string]$TranscriptPath)

    if ([string]::IsNullOrWhiteSpace($TranscriptPath)) { return $null }
    $marks = @()
    # Plain .NET reads: every queue-file write asks this per lease, and a FileDO listing starts a process, 100-230 ms
    # each (CANONR-1207).
    try {
        $file = [System.IO.FileInfo]::new($TranscriptPath)
        if ($file.Exists) { $marks += $file.LastWriteTime }
    } catch { }
    $dir = Split-Path -Parent $TranscriptPath
    $base = [System.IO.Path]::GetFileNameWithoutExtension($TranscriptPath)
    if (-not [string]::IsNullOrWhiteSpace($dir) -and -not [string]::IsNullOrWhiteSpace($base)) {
        $subagentDir = [System.IO.Path]::Combine([System.IO.Path]::Combine($dir, $base), 'subagents')
        if ([System.IO.Directory]::Exists($subagentDir)) {
            try {
                $newest = [datetime]::MinValue
                foreach ($sub in [System.IO.DirectoryInfo]::new($subagentDir).EnumerateFiles('*.jsonl', [System.IO.SearchOption]::AllDirectories)) {
                    if ($sub.LastWriteTime -gt $newest) { $newest = $sub.LastWriteTime }
                }
                if ($newest -gt [datetime]::MinValue) { $marks += $newest }
            }
            catch { }
        }
    }
    if ($marks.Count -eq 0) { return $null }
    return ($marks | Sort-Object -Descending | Select-Object -First 1)
}

function Get-AgentTicketLiveness {
    <#
    .SYNOPSIS
        Verdict on a ticket's owner: self | foreign-live | foreign-stale | undetermined.
    .DESCRIPTION
        Same vocabulary as scripts/spec_catalog/spec-next-session.ps1, and for the same reason:
        the owner is a session, not a process, so the closest thing to a heartbeat is the write
        time of that session's transcript. Falls back to the ticket's own enqueue time when the
        transcript is unreachable (different machine, pruned history).

        'undetermined' means WE have no session id, so "mine" and "theirs" are indistinguishable -
        it must never be treated as grounds for eviction.

        S1448 - liveness signal precedence, strongest first, with S2408 adding the first entry:
          0. the owner's own process, when the id names one (host- or pid-). One-directional:
             it may only answer 'foreign-live', never 'foreign-stale';
          1. the newer of the ticket's own lastSeenAt heartbeat, written by the polling waiter
             that owns it, and the owning session's transcript write time, counting the
             subagent subtree - either one alone may keep the owner live;
          2. the owner's newest chat line, when neither of those is readable;
          3. the ticket's enqueuedAt, when none of the above is readable.
        The heartbeat leads the clock-based signals because a session that waits by the contract -
        background waiter plus lock-free work - produces no transcript writes, and was therefore
        being evicted for obeying the rules. The process check leads all of them because it is the
        only signal that observes the owner rather than a trace it left.
    #>
    param(
        [Parameter(Mandatory)]$Ticket,
        # Mandatory on purpose: the threshold belongs to the resource, and every caller reads it
        # from $Script:AgentLockTimings - a default here would be a second source of truth.
        [Parameter(Mandatory)][int]$StaleMinutes
    )

    $owner = if ($Ticket) { [string]$Ticket.sessionId } else { $null }
    if ([string]::IsNullOrWhiteSpace($owner)) { return 'foreign-stale' }

    # S2371: the caller identity goes through the same accessor the writers use, so a
    # pid-fallback caller recognises its own lock and tickets as 'self'. The raw env read
    # collapsed every unnamed caller to 'undetermined' before the self comparison, which both
    # hid a caller's own hold from it (judged stale by wall clock while alive) and let dead
    # pid-owned tickets survive every liveness sweep.
    $sessionId = Get-AgentSessionId
    if ([string]::IsNullOrWhiteSpace($sessionId)) { return 'undetermined' }
    if ($owner -eq $sessionId) { return 'self' }

    # S2408 ADR-3: the owner's own process, when the id names one, is the strongest signal and the
    # only one-directional one - it can turn this verdict LIVE but never stale, so it adds no
    # eviction that did not exist before. A host- id carries the start ticks; a pid- id carries
    # nothing, so the record's own write time bounds it against a recycled pid.
    $writtenAt = [datetime]::MinValue
    if ($Ticket.PSObject.Properties.Name -contains 'enqueuedAt' -and $Ticket.enqueuedAt) {
        $writtenAt = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$Ticket.enqueuedAt).LocalDateTime
    }
    if (Test-AgentIdentityProcessAlive -Id $owner -NotStartedAfter $writtenAt) { return 'foreign-live' }

    $lastSeen = $null
    if ($Ticket.PSObject.Properties.Name -contains 'lastSeenAt' -and $Ticket.lastSeenAt) {
        $lastSeen = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$Ticket.lastSeenAt).LocalDateTime
    }
    $transcript = [string]$Ticket.transcriptPath
    # S2408: the subagent subtree counts as the session writing. See
    # Get-AgentSessionTranscriptLastWrite.
    # The NEWER of heartbeat and transcript wins, never the heartbeat alone. A lease writes
    # lastSeenAt at claim and refreshes it only when its owner runs a lease verb again, so a
    # heartbeat-first reading made every lease look dead 45 minutes after its last touch while
    # the transcript was seconds old. Measured 2026-09-26: a sibling runner's sweep dropped a
    # headless /spec-all's lease on S3741 with its transcript written 49 s earlier, and a second
    # child then worked the same ticket in parallel. Clean already took the newest mark
    # (Get-LeaseQuietMinutes), so Claim/Status/Release and Clean disagreed about one lease.
    if (-not [string]::IsNullOrWhiteSpace($transcript)) {
        $transcriptSeen = Get-AgentSessionTranscriptLastWrite -TranscriptPath $transcript
        if ($null -ne $transcriptSeen -and ($null -eq $lastSeen -or $transcriptSeen -gt $lastSeen)) {
            $lastSeen = $transcriptSeen
        }
    }
    # S2372 ADR-7: the owner's newest chat message is the fourth signal - after the heartbeat and
    # the transcript, before the enqueue time - so a runtime with no transcript is judged by what
    # it said rather than by the clock alone. It can only extend a life, never shorten one.
    if ($null -eq $lastSeen) {
        $chatSeen = $null
        try { $chatSeen = Get-AgentLivenessChatLastSeen -AgentId $owner } catch { $chatSeen = $null }
        if ($null -ne $chatSeen) { $lastSeen = $chatSeen.ToLocalTime() }
    }
    if ($null -eq $lastSeen -and $Ticket.enqueuedAt) {
        $lastSeen = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$Ticket.enqueuedAt).LocalDateTime
    }
    if ($null -eq $lastSeen) { return 'foreign-stale' }

    $ageMinutes = ((Get-Date) - $lastSeen).TotalMinutes
    if ($ageMinutes -le $StaleMinutes) { return 'foreign-live' }
    return 'foreign-stale'
}
