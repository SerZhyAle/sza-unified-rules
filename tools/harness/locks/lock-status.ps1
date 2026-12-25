<#
.SYNOPSIS
    Fast, read-only check of one coordination domain - existence, age, holder. A bare Build or
    Code reports every domain of that type, one section each, every line naming its own domain.

.DESCRIPTION
    Never mutates the lock file (staleness is only ever reclaimed inside Enter-AgentLock, at
    the moment a caller actually wants the lock). Use this before starting a gradle-backed
    command or a multi-file code edit, to see whether another agent session currently holds
    the lock and how stale it looks.

    This is a STATUS QUERY (S1338 phase 09). "Held" is a normal answer to it, not a failure
    of the query, so the verdict travels in the payload (`status` = held | stale | free) and
    the process exits 0 either way. Non-zero is reserved for "could not determine".
    Pass -StrictExit for the legacy contract where held exits 1.

    -Wait blocks until the lock is free (or reclaimable) instead of reporting once. It exists
    because 793 polls and 48 hand-rolled `until .. sleep` loops were written against the
    single-shot form (S1338). Staleness is re-judged every poll, so a holder that dies is
    reported free immediately rather than waited out.

    -Queue also answers the question the raw listing could not (S1448): each ticket carries
    `heldByLockHolder`, and the JSON payload carries `headOwnedByHolder`. True means the queue
    head is the current lock holder's own leftover ticket - the holder owns both the lock and the
    turn, so nobody behind it can advance no matter how long they wait. In text mode such a row
    is suffixed `<- holds the lock`.

    -Queue also carries the stalled-holder verdict (S2413, S2582): held, a queue behind it, and a
    holder that is not progressing - by owner silence past the domain's StallMinutes on a code
    domain (`quiet-owner`), by no CPU in the holder tree and none in the build engine on a build
    domain (`no-cpu`). Text mode prints a red STALLED line naming the rule after the listing,
    `-Json` a `stall` property that is null when the domain is not stalled. It changes no exit code
    - a stalled holder is a status this query reports, not a failure of the query.

    Exit code: 0 = status determined and reported (free, stale, or held).
               2 = could not determine (lock file unreadable), or -Wait ran out of time.
               1 = held, ONLY under -StrictExit.

.EXAMPLE
    pwsh -NoProfile -File scripts/utils/lock-status.ps1 -Name Build.Wear
    pwsh -NoProfile -File scripts/utils/lock-status.ps1 -Name Code -Json
    pwsh -NoProfile -File scripts/utils/lock-status.ps1 -Name Build -Wait -WaitTimeoutSeconds 300
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Position = 0, Mandatory, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Help')][string]$Name,
    [switch]$Json,
    [switch]$StrictExit,
    # S1432: also report the queue behind the lock - who is waiting and in what order.
    [switch]$Queue,
    [switch]$Wait,
    [Parameter(Position = 1)][int]$WaitTimeoutSeconds = 900,
    [Parameter(Position = 2)][int]$PollSeconds = 2,
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

. (Join-Path $PSScriptRoot '..\_profile.ps1')

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\agent-lock.ps1"

# S2109: a bare Build or Code reports one section per domain of its set. Every line names the
# domain it belongs to, because a verdict about one domain read as a verdict about its neighbour
# is exactly the mistake already made twice on the two modules' fast checks.
try {
    $domains = @(Resolve-AgentLockDomains -Name $Name)
}
catch {
    Write-Error "lock-status: $($_.Exception.Message)" -ErrorAction Continue
    exit 2
}

if ($domains.Count -gt 1) {
    $anyHeld = $false
    $sections = @()
    foreach ($domain in $domains) {
        $argumentList = @('-NoProfile', '-File', $PSCommandPath, '-Name', $domain)
        if ($Json) { $argumentList += '-Json' }
        if ($Queue) { $argumentList += '-Queue' }
        $output = & pwsh @argumentList
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        if ($Json) { $sections += ($output | ConvertFrom-Json) }
        else { $output | ForEach-Object { Write-Host $_ } }
        if ("$output" -match 'HELD') { $anyHeld = $true }
    }
    if ($Json) {
        [pscustomobject]@{ name = $Name; domains = $domains; sections = $sections } |
            ConvertTo-Json -Compress -Depth 6
    }
    if ($anyHeld -and $StrictExit) {
        Write-Host "$Name : at least one domain is held - exiting 1 as requested by -StrictExit." -ForegroundColor Red
        exit 1
    }
    exit 0
}

try {
    $status = Get-AgentLockStatus -Name $Name
} catch {
    Write-Error "lock-status: cannot read $Name.LOCK - $($_.Exception.Message)" -ErrorAction Continue
    exit 2
}

if ($Wait) {
    $deadline = (Get-Date).AddSeconds($WaitTimeoutSeconds)
    while ($status.Exists -and -not $status.Stale) {
        if ((Get-Date) -ge $deadline) {
            $msg = "lock-status: {0}.LOCK still held after {1}s (holder pid {2}) - cannot verify it will free." -f
                $Name, $WaitTimeoutSeconds, $status.Pid
            Write-Error $msg -ErrorAction Continue
            exit 2
        }
        Wait-SzaFileDoDuration -Duration "${PollSeconds}s"
        try { $status = Get-AgentLockStatus -Name $Name }
        catch {
            Write-Error "lock-status: cannot read $Name.LOCK - $($_.Exception.Message)" -ErrorAction Continue
            exit 2
        }
    }
}

$held = ($status.Exists -and -not $status.Stale)
# The verdict is part of the payload so a caller never has to infer it from an exit code.
$state = if (-not $status.Exists) { 'free' } elseif ($status.Stale) { 'stale' } else { 'held' }

$queueTickets = @()
if ($Queue) {
    # S2408: compare against the identity the tickets carry, not the raw variable - a hookless
    # runtime's own ticket would otherwise never be marked as its own in this listing.
    $mySessionId = Get-AgentSessionId
    $position = 0
    $index = 0
    # S1448: a ticket owned by the CURRENT lock holder is the starvation shape - the holder's own
    # abandoned ticket parked on the head, so nobody behind it can ever advance. It used to be
    # visible only by matching session guids by eye.
    $holderSessionId = [string]$status.SessionId
    foreach ($ticket in @(Get-AgentLockQueue -Name $Name)) {
        $index++
        $heldByLockHolder = $held -and -not [string]::IsNullOrWhiteSpace($holderSessionId) -and
            ([string]$ticket.sessionId -eq $holderSessionId)
        $ticket | Add-Member -NotePropertyName 'position' -NotePropertyValue $index -Force
        $ticket | Add-Member -NotePropertyName 'mine' -NotePropertyValue ([string]$ticket.sessionId -eq $mySessionId) -Force
        $ticket | Add-Member -NotePropertyName 'heldByLockHolder' -NotePropertyValue $heldByLockHolder -Force
        if ($ticket.mine -and $position -eq 0) { $position = $index }
        $queueTickets += $ticket
    }
}

# S2413: the two halves of the stalled-holder predicate are both already on this page - the holder
# and the queue - and only the conclusion was missing. Read-only, and a status rather than a
# failure: the exit contract above is unchanged, because "the holder went quiet" is an answer to
# this query, not a fault of it.
#
# S2582: a build lock reaches the predicate too, and it is passed the holder PID instead of a
# session id - that type stamps a session but is judged by its process, and the line printed for it
# so far (processAlive: True) is exactly what made a 51-minute hang read as a healthy build.
$stall = $null
$holderIdentified = if ($Name -like 'Build*') { [int]$status.Pid -gt 0 }
                    else { -not [string]::IsNullOrWhiteSpace([string]$status.SessionId) }
if ($Queue -and $held -and $holderIdentified) {
    try {
        $stall = Get-AgentLockStall -Name $Name -HolderSessionId ([string]$status.SessionId) `
            -HolderTranscriptPath ([string]$status.TranscriptPath) `
            -HolderPid ([int]$status.Pid) `
            -HeldMinutes ([math]::Round(([double]$status.AgeSeconds) / 60.0, 1)) -Queue $queueTickets
    }
    catch { $stall = $null }
}

if ($Json) {
    $status | Add-Member -NotePropertyName 'status' -NotePropertyValue $state -Force
    $status | Add-Member -NotePropertyName 'held' -NotePropertyValue $held -Force
    if ($Queue) {
        $headOwnedByHolder = ($queueTickets.Count -gt 0) -and [bool]$queueTickets[0].heldByLockHolder
        $status | Add-Member -NotePropertyName 'queue' -NotePropertyValue $queueTickets -Force
        $status | Add-Member -NotePropertyName 'myPosition' -NotePropertyValue $position -Force
        $status | Add-Member -NotePropertyName 'headOwnedByHolder' -NotePropertyValue $headOwnedByHolder -Force
        $status | Add-Member -NotePropertyName 'stall' -NotePropertyValue $stall -Force
    }
    $status | ConvertTo-Json -Compress -Depth 4
}
else {
    if (-not $status.Exists) {
        Write-Host "$Name.LOCK: absent (free)" -ForegroundColor Green
    }
    else {
        $label = if ($status.Stale) { "STALE (reclaimable)" } else { "HELD" }
        $color = if ($status.Stale) { "Yellow" } else { "Red" }
        Write-Host "$Name.LOCK: $label" -ForegroundColor $color
        Write-Host "  path:       $($status.Path)"
        # S2623: on a code domain the recorded pid is dead by construction - enter-code-lock.ps1
        # acquires and exits 0 in the same breath, and a later exit-code-lock.ps1 process releases -
        # so it was measured dead milliseconds after a valid acquire. Printing it bare, above no
        # sessionId at all, is what made a correctly HELD lock read as a leak while its owner was
        # still working: the one prominent number meant nothing and the deciding one was absent.
        if ($Name -like 'Build*') {
            Write-Host "  pid:        $($status.Pid)"
            Write-Host "  processAlive: $($status.ProcessAlive)"
        }
        else {
            Write-Host "  pid:        $($status.Pid)  (acquiring process - exits at acquire, not the holder)"
            $ownerId = [string]$status.SessionId
            if ([string]::IsNullOrWhiteSpace($ownerId)) {
                # schema 1 stamped no session, so the wall clock really is all there is. Say that,
                # rather than printing an empty owner the reader would take for a lost one.
                Write-Host "  owner:      none stamped (schema 1) - judged by age against LockStaleMinutes"
            }
            else {
                $livenessNote = if ($status.OwnerLiveness) { $status.OwnerLiveness } else { 'unknown' }
                Write-Host "  owner:      $ownerId  ($livenessNote) - this is what decides the lock"
            }
        }
        Write-Host "  age:        $([int]$status.AgeSeconds)s"
        Write-Host "  acquiredAt: $($status.AcquiredAtIso)"
        Write-Host "  reason:     $($status.Reason)"
        Write-Host "  host:       $($status.Host)"
    }

    if ($Queue) {
        if ($queueTickets.Count -eq 0) {
            Write-Host "$Name queue: empty" -ForegroundColor Green
        }
        else {
            Write-Host "$Name queue: $($queueTickets.Count) waiting" -ForegroundColor Yellow
            foreach ($ticket in $queueTickets) {
                $marker = if ($ticket.mine) { '>' } else { ' ' }
                $waitedMinutes = [int](([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - [int64]$ticket.enqueuedAt) / 60000)
                $suffix = if ($ticket.heldByLockHolder) { '  <- holds the lock' } else { '' }
                Write-Host ("  {0} #{1} pos {2}  session {3}  waited {4}m  reason '{5}'{6}" -f
                    $marker, $ticket.seq, $ticket.position, $ticket.sessionId, $waitedMinutes, $ticket.reason, $suffix)
            }
        }
        if ($stall) {
            $processNote = if ($stall.holderProcessAlive) {
                'its process is still running - hung rather than gone'
            }
            else {
                'no process of its own is observable'
            }
            if ($stall.rule -eq 'no-cpu') {
                # The build rule's evidence is CPU, so its line quotes CPU. Printing the code rule's
                # sentence here would say "quiet" about a holder whose owner may be writing chat
                # lines all along, and the reader would then discount the whole verdict.
                Write-Host ("$Name STALLED ({0}): holding {1}m (threshold {2}m), no CPU - the holder tree burned {3}s and the build engine {4}s over {5}s, while {6} session(s) wait, the longest {7}m." -f
                    $stall.rule, $stall.heldMinutes, $stall.thresholdMinutes, $stall.treeCpuSeconds,
                    $stall.engineCpuSeconds, $stall.sampleSeconds, $stall.queueDepth, $stall.longestWaitMinutes) -ForegroundColor Red
                Write-Host ("  holder pid $($stall.holderPid), session $($stall.sessionId); $processNote. Owner quiet $($stall.quietMinutes)m - reported, not judged: a session waiting on its own build writes nothing.") -ForegroundColor Red
            }
            else {
                Write-Host ("$Name STALLED ({0}): the holder has been quiet {1}m (threshold {2}m) while {3} session(s) wait, the longest {4}m." -f
                    $stall.rule, $stall.quietMinutes, $stall.thresholdMinutes, $stall.queueDepth, $stall.longestWaitMinutes) -ForegroundColor Red
                Write-Host ("  holder session $($stall.sessionId), holding $($stall.heldMinutes)m; $processNote.") -ForegroundColor Red
            }
        }
    }
}

if ($held -and $StrictExit) {
    Write-Host "$Name.LOCK: held - exiting 1 as requested by -StrictExit." -ForegroundColor Red
    exit 1
}
exit 0
