<#
.SYNOPSIS
    Ticket leases for parallel /spec-next and /spec-do sessions (S1437).

.DESCRIPTION
    A lease marks one spec ticket as being worked by one agent session, so a sibling session
    ranking the same queue is offered a different ticket instead of duplicating the work.

    One file per lease under temp/SPEC-TICKET.LEASES/<Sxxxx>.json. A claim is an atomic file
    creation, not a check followed by a write: the gap between those two disk calls is exactly
    how two sessions take one ticket. Losing a claim is therefore a normal outcome (exit 3), not
    an error - the caller re-ranks with that id excluded and takes the next one.

    Ownership is a session, not a process, so liveness is the write time of that session's
    transcript. The rule itself is NOT restated here: Get-AgentTicketLiveness in
    scripts/utils/agent-lock.ps1 owns it, and a third copy of it would drift from the two that
    already exist. Timings likewise come from $Script:AgentLockTimings.SpecTicket.

    A stale lease is swept by whoever reads next - List, Status and Claim all sweep first. There
    is no watchdog process, matching the queue design in S1432.

S2404 - the claim hands its identity forward. In a no-session-id runtime (ZCode, a plain
shell, cron) the identity chain degrades to pid-<PID>, which dies with the claiming process
while the logical session keeps working the ticket; liveness is judged from wall-clock
evidence (lastSeenAt, chat, claimedAt) and never from the process, so the lease read live for
SessionStaleMinutes behind a pid nothing can act as. The claim therefore writes a per-claim
handoff file under temp/LEASE-HANDOFF/ and prints its path; the agent carries that path into
later invocations through -Handoff, the one session-scoped channel two processes of one
logical session share (S2403's conclusion, same pattern as temp/LOCK-HANDOFF). The test seam
FMS_TICKET_LEASE_ROOT overrides the root both directories live under.

S2578 - a host- identity is a WINDOW, not a session, so neither its running process nor a
command run somewhere under it is evidence that any one ticket is being worked. The host walk
picks that process for outliving a session and strategic ADR-2 shares one id across every chat
in the window, so the signal is both unbounded and unattributable. Three consequences, all
confined to this file: the process no longer vouches (Test-LeaseOwnerProcessVouches), a
foreign-live verdict on such an owner is re-judged against the quiet-minutes aggregator
(Get-LeaseLiveness), and the heartbeat refreshes only the lease the invocation names
(Update-LeaseHeartbeat -OnlyId). Test-AgentIdentityProcessAlive is deliberately untouched: its
answer is factually right, and a lock or a queue ticket bounds the same signal with a 20-60
minute ceiling rather than this file's 480.

CANONR-0267 - a queue runner's child speaks as its reservation. SZA_PASS_LEASE
('<id>:<sessionId>') makes Claim and Release of that one ticket answer as the named session while
the lease still names it, whatever agent id the caller resolves to. -Handoff wins over it.
CANONR-0365 - Status (with or without -Id) and Sweep also recognise a lease matching SZA_PASS_LEASE
as this pass's own reservation (mine=true, ownReservation=true, liveness='self' in JSON; tagged in text).

.PARAMETER Verb
    Claim   - take the ticket. Atomic; idempotent for a lease this session already owns.
    Release - give it back. Owner-checked: a live foreign lease is refused.
    List    - ids only, one per line (or a JSON array under -Json). Feeds an exclusion list.
    Status  - human-readable holder map: ticket, session, host, last seen, reason.
    Sweep   - drop stale leases and report how many went.
    Clean   - drop every lease nothing alive still supports, and say why each one went or stayed.
              Clean adds keep-signals Sweep does not have - a headless child naming the ticket,
              a lock naming it - but it judges liveness by the SAME verdict and the SAME window
              as Claim (S2407). It carried a two-minute window of its own until then, which let
              one script answer "held by a live session" (Claim, exit 3) and "litter" (Clean)
              about one lease at one moment; a live interactive session lost a ticket to that.
              Right after the operator killed the runners, the flow is gone and its leases are
              simply litter - that case is -Force, whose contract is exactly a supervisor that
              watched the processes exit.

.PARAMETER Id
    Ticket id, Sxxxx. Required for Claim and Release.

.PARAMETER Reason
    Free text recorded in the lease, shown by Status. Defaults to the calling skill's name.

.PARAMETER Handoff
    Path printed by a successful Claim (S2404). In a runtime with no session id every pwsh
    invocation is its own "session", so the claiming process's identity is unreachable from
    the next invocation of the same logical session. A handoff file names the lease's owning
    sessionId: Claim uses it for the already-mine check and the heartbeat refresh, Release
    treats a handoff matching the lease owner as proof of succession and does not refuse on
    liveness. Invalid, expired or foreign handoffs are ignored and today's semantics apply.

.PARAMETER Json
    Emit machine-readable output instead of console text.

.PARAMETER StaleMinutes
    Liveness window. Defaults to $Script:AgentLockTimings.SpecTicket.SessionStaleMinutes.

.PARAMETER QuietMinutes
    Clean only. The window Clean judges liveness against. Unset (0) means the shared window,
    SpecTicket.SessionStaleMinutes - the one Claim uses, which is the whole point of S2407.

    A value BELOW that window is refused (exit 2) unless -Force is also passed. Narrowing the
    window redefines "dead" for somebody else's lease, and that is not a knob: measured
    2026-09-02, a sibling read a live session's chat, saw it had spoken two minutes earlier,
    passed -QuietMinutes 1 anyway and took its ticket. -Force already declares that leases go
    regardless of liveness, so pairing the two states out loud what narrowing does silently.
    A value at or above the window is accepted bare, because it only makes Clean keep longer.

.PARAMETER Holder
    Optional label inside the session, for subagents that share its id and must not share or
    release each other's ticket lease: a plain name matching ^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$.
    Default: the environment variable SZA_TICKET_HOLDER, else no label. Ownership within one
    session is (sessionId, holder), case-insensitive on holder; missing/null reads as ''.

.EXAMPLE
    pwsh -NoProfile -File scripts/spec_catalog/ticket-lease.ps1 -Verb Claim -Id S1234 -Reason "/spec-next"
    Takes S1234. Exit 0 on success, exit 3 when a live sibling got there first.

.EXAMPLE
    pwsh -NoProfile -File scripts/spec_catalog/ticket-lease.ps1 -Verb Status
    Prints which session holds which ticket and how long ago each was last seen.

.EXAMPLE
    pwsh -NoProfile -File scripts/spec_catalog/ticket-lease.ps1 -Verb Clean
    After killing the queue runners: drops the leases their dead children left behind, keeps the
    ones a live run or a held lock still vouches for. -Force drops the lot unconditionally.

.EXIT CODES
    0 - done: claimed, released, or reported.
    1 - error: unreadable store, bad argument shape, write failure.
    2 - refused to look: Clean was asked to judge liveness by a window narrower than the shared
        one without -Force, so it dropped nothing rather than apply a threshold of its own.
    3 - claim lost: a live foreign session already holds this ticket.
    4 - release refused: a live foreign session owns this lease. Returned under -Force too, when
        the owner is demonstrably there rather than merely looking live - its process still runs
        (S2500), or it holds or awaits a lock naming this ticket (S2608).
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Position = 0, Mandatory = $true, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Help')]
    [ValidateSet('Claim', 'Release', 'List', 'Status', 'Sweep', 'Clean')]
    [string]$Verb,

    [Parameter(Position = 1)][string]$Id,

    [Parameter(Position = 2)][string]$Reason = 'spec-picker',

    [Parameter(Position = 3)][string]$Handoff,

    # Release only the runner's reservation, including after another session has reclaimed the id.
    [Parameter(Position = 4)][string]$ExpectedSessionId,

    [switch]$Json,

    # Release only: drop the lease even though its owner still looks live. Liveness here is the write
    # time of the owner's transcript, which cannot separate "still working" from "exited a minute ago" -
    # the file stops growing either way. A supervisor that spawned the owning process and watched it
    # exit knows what that heuristic cannot reach, and only such a caller may pass this. Never pass it
    # to clear a lease you merely believe is idle: that is what Sweep and the staleness window are for.
    # S2578: a host- owner is the one shape where no caller can ever have watched the process exit,
    # because the process is the IDE. Such a lease is judged by its work signals instead, so -Force
    # regains its meaning there rather than being refused unconditionally.
    # S2608: and it is refused outright, for any owner, while that owner holds or awaits a lock
    # naming this ticket. The supervisor's claim is that the owning process exited; a process that
    # exited holds no lock and stands in no queue, so the two cannot both be true and the direct
    # observation wins over the assertion.
    [switch]$Force,

    [Parameter(Position = 5)][int]$StaleMinutes = 0,

    # Clean only - see .PARAMETER QuietMinutes. 0 means the shared liveness window.
    [Parameter(Position = 6)][int]$QuietMinutes = 0,
    [string]$Holder = '',
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

. (Join-Path $PSScriptRoot '..\_profile.ps1')

$ErrorActionPreference = 'Stop'

. (Get-SzaHarnessScript 'locks/agent-lock.ps1')

$timings = Get-AgentLockTimings -Name SpecTicket
if ($StaleMinutes -le 0) { $StaleMinutes = $timings.SessionStaleMinutes }

# S2407. Refused rather than obeyed: a narrower window is a private redefinition of "dead" applied
# to a lease this session does not own, and the refusal has to name why, because exit 2 means "did
# not look" and the caller must be able to tell that from "looked, found nothing to drop".
if ($Verb -eq 'Clean' -and $QuietMinutes -gt 0 -and $QuietMinutes -lt $timings.SessionStaleMinutes -and -not $Force) {
    # Built above the call so -ErrorAction Continue shares the Write-Error's physical line:
    # assert-exit-contract.ps1 reads that line, and a wrapped call reads as a terminating error
    # with an unreachable exit below it.
    $floorRefusal = "ticket-lease: -QuietMinutes $QuietMinutes is below the shared liveness window of $($timings.SessionStaleMinutes) min, " +
        'and a lease whose owner produced any evidence that recently is alive, not litter. ' +
        'Re-run without -QuietMinutes, or add -Force to state that leases go regardless of liveness.'
    Write-Error $floorRefusal -ErrorAction Continue
    exit 2
}

$script:TicketHolderPattern = '^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$'

function Resolve-TicketLeaseHolder {
    param([string]$Value = '')
    if ($Value) { return $Value }
    return [string]$env:SZA_TICKET_HOLDER
}

function Test-TicketLeaseHolder {
    param([string]$Value = '')
    return ($Value -eq '' -or $Value -cmatch $script:TicketHolderPattern)
}

function Get-TicketLeaseHolderLabel {
    param($Lease)
    if ($null -eq $Lease) { return '' }
    $prop = $Lease.PSObject.Properties['holder']
    if ($null -eq $prop -or $null -eq $prop.Value) { return '' }
    return [string]$prop.Value
}

function Test-TicketLeaseSameHolder {
    param($Lease, [string]$CallerHolder = '')
    return ((Get-TicketLeaseHolderLabel -Lease $Lease) -ieq $CallerHolder)
}

$Holder = Resolve-TicketLeaseHolder -Value $Holder
if (-not (Test-TicketLeaseHolder -Value $Holder)) {
    Write-Error "ticket-lease: holder '$Holder' is not a plain label (letters, digits and . _ : -, at most 64)." -ErrorAction Continue
    exit 1
}

# Test seam (S2404): the hermetic suite points this at a throwaway root so a run never reads
# or writes the repository's real leases. Precedent: FMS_AGENT_CHAT_ROOT (S2372).
# The override replaces the ROOT the profile's directories hang under, so both of them move
# together - resolving the lease directory from the profile alone would ignore the seam and send a
# hermetic run at the repository's real leases, which is what the seam exists to prevent.
$root = (Get-SzaEnv 'TICKET_LEASE_ROOT')
if ([string]::IsNullOrWhiteSpace($root)) {
    $root = (Get-SzaProjectRoot)
}
$leaseDir = Join-Path $root (Get-SzaPath 'leasesDir' -Relative)
# List and Status are reads: a read-only caller (spec-next-preflight.ps1, the portfolio picker) must not create
# the directory; every listing below tolerates its absence.
if ($Verb -notin @('List', 'Status') -and -not (Test-SzaFileDoPath -Path $leaseDir)) {
    New-SzaFileDoDirectory -Path $leaseDir -Permanent
}

function Get-SessionId {
    return Get-AgentSessionId
}

function Get-LeasePath {
    param([Parameter(Mandatory)][string]$TicketId)
    return (Join-Path $leaseDir "$TicketId.json")
}

function Read-Lease {
    param([Parameter(Mandatory)][string]$Path)
    try { return (Get-SzaFileDoText -Path $Path | ConvertFrom-Json) }
    catch { return $null }
}

function Save-TicketLeaseHandoff {
    <#
        S2404. Persist a lease's owning identity to a per-claim handoff file and return the path.
        The name is unique per claim (ticket + stamp + pid) on purpose: the path is the proof, and
        the only channel that carries it is the agent copying the printed output into its next
        command - a stable per-ticket name would make release a guessable path and the owner-check
        decorative. Nothing sweeps the directory; a stale file is inert because Read rejects it by
        age, exactly the LOCK-HANDOFF discipline (S2403).
    #>
    param(
        [Parameter(Mandatory)][string]$TicketId,
        [Parameter(Mandatory)][string]$SessionId,
        [string]$HolderLabel = ''
    )
    # Under the same root as the leases above, so the test seam moves both.
    $dir = Join-Path $root (Get-SzaPath 'leaseHandoffDir' -Relative)
    if (-not (Test-SzaFileDoPath -Path $dir)) {
        New-SzaFileDoDirectory -Path $dir -Permanent
    }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $path = Join-Path $dir ("LEASE-HANDOFF-{0}-{1}-{2}.json" -f $TicketId, $stamp, $PID)
    $body = [ordered]@{
        schema    = 1
        id        = $TicketId
        sessionId = $SessionId
        holder    = $HolderLabel
        createdAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        reason    = $Reason
    } | ConvertTo-Json -Compress
    Set-SzaFileDoTextAtomic -Path $path -Content $body
    return $path
}

function Read-TicketLeaseHandoff {
    <#
        S2404. The sessionId and holder a valid handoff names, or $null. Valid means: the file exists, parses,
        names THIS ticket (a handoff for another ticket proves nothing here), carries a sessionId,
        and is younger than the liveness window - an old handoff names a lease the sweep has long
        reclaimed, and honouring it would let a dead intent release a live successor's lease.
    #>
    param(
        [string]$Path,
        [string]$TicketId
    )
    # Not Mandatory on purpose: the verbs pass their possibly-empty -Id / -Handoff straight
    # through, and an empty value must degrade to "$null, nothing adopted", not fail binding.
    if ([string]::IsNullOrWhiteSpace($Path) -or [string]::IsNullOrWhiteSpace($TicketId)) { return $null }
    if (-not (Test-SzaFileDoPath -Path $Path)) { return $null }
    try { $raw = Get-SzaFileDoText -Path $Path | ConvertFrom-Json -ErrorAction Stop }
    catch { return $null }
    if ($null -eq $raw) { return $null }
    if ([string]$raw.id -ne $TicketId) { return $null }
    if ([string]::IsNullOrWhiteSpace([string]$raw.sessionId) -or -not $raw.createdAt) { return $null }
    $ageMinutes = ((Get-Date) - [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$raw.createdAt).LocalDateTime).TotalMinutes
    if ($ageMinutes -gt $StaleMinutes) { return $null }
    $handoffHolder = if ($raw.PSObject.Properties['holder'] -and $null -ne $raw.holder) { [string]$raw.holder } else { '' }
    return [pscustomobject]@{ sessionId = [string]$raw.sessionId; holder = $handoffHolder }
}

function Read-PassReservation {
    <#
        CANONR-0267. The sessionId of the reservation SZA_PASS_LEASE names for this ticket, or $null.
        A queue runner sets it ('<id>:<sessionId>') in the environment of the child it reserved the
        ticket for. The child may then give itself another agent id - a project rule for a runtime
        without hooks tells it to - and was refused its own pass's lease: it stopped with exit 0 and
        the run was journalled as one that advanced nothing. Valid only while the lease still names
        that session, so a released or re-taken ticket is judged by the caller's own identity. No age
        bound, unlike a handoff: the variable dies with the child's process tree.
    #>
    param(
        [string]$TicketId,
        [string]$CallerHolder = ''
    )
    if ([string]::IsNullOrWhiteSpace($TicketId)) { return $null }
    $parts = @(([string]$env:SZA_PASS_LEASE) -split ':', 2)
    if ($parts.Count -ne 2 -or $parts[0] -ne $TicketId -or [string]::IsNullOrWhiteSpace($parts[1])) { return $null }
    $lease = Read-Lease -Path (Get-LeasePath -TicketId $TicketId)
    if ($null -eq $lease -or [string]$lease.sessionId -ne $parts[1]) { return $null }
    if (-not (Test-TicketLeaseSameHolder -Lease $lease -CallerHolder $CallerHolder)) { return $null }
    return $parts[1]
}

function Test-LeaseIsPassReservation {
    <#
        CANONR-0365 (TASK-FLOW 0.60 rule 29). True when SZA_PASS_LEASE ('<id>:<sessionId>') names
        this exact live lease (same ticket id, holder sessionId and holder label). Lets Status and Sweep
        recognise the runner's reservation as this pass's own even when the child replaced <envPrefix>_AGENT_ID,
        whether or not Status was called with -Id.
    #>
    param(
        [Parameter(Mandatory)]$Lease,
        [string]$CallerHolder = ''
    )
    $raw = [string]$env:SZA_PASS_LEASE
    if ([string]::IsNullOrWhiteSpace($raw)) { return $false }
    $parts = @($raw -split ':', 2)
    if ($parts.Count -ne 2 -or [string]::IsNullOrWhiteSpace($parts[0]) -or [string]::IsNullOrWhiteSpace($parts[1])) { return $false }
    return ([string]$Lease.id -ceq $parts[0] -and [string]$Lease.sessionId -ceq $parts[1] -and
        (Test-TicketLeaseSameHolder -Lease $Lease -CallerHolder $CallerHolder))
}

function Get-LeaseAgeMinutes {
    param([Parameter(Mandatory)]$Lease)
    if (-not $Lease.claimedAt) { return [double]::MaxValue }
    $claimed = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$Lease.claimedAt).LocalDateTime
    return ((Get-Date) - $claimed).TotalMinutes
}

function Test-LeaseOwnerHoldsLock {
    <#
        S1448. A session that holds CODE.LOCK or BUILD.LOCK with a reason naming this ticket id is
        working this ticket right now - that is direct proof, stronger than any inference from a
        transcript timestamp. Observed live: preflight offered S1436 as unleased while the owning
        session held CODE.LOCK with reason '/spec-dev S1436 step 06.2', and a sibling trusting that
        would have written the same ticket concurrently - exactly what the lease exists to stop.
    #>
    param([Parameter(Mandatory)]$Lease)

    $ownerSessionId = [string]$Lease.sessionId
    $ticketId = [string]$Lease.id
    if ([string]::IsNullOrWhiteSpace($ownerSessionId) -or [string]::IsNullOrWhiteSpace($ticketId)) { return $false }

    # S2109: scan every domain, not the two bare names. Research artifact 05 flagged this as one of
    # only two functional consumers of the lock name outside the library: after the split a session
    # holding Code.Wear writes no file under the bare name, so a check that looked only there would
    # find nothing, read a working session's lease as abandoned, and sweep it out from under it.
    $lockNames = @(Resolve-AgentLockDomains -Name 'Code') + @(Resolve-AgentLockDomains -Name 'Build') +
        @('Code', 'Build')
    foreach ($lockName in $lockNames) {
        $lock = Get-AgentLockStatus -Name $lockName
        if (-not $lock.Exists -or $lock.Stale) { continue }
        if ([string]$lock.SessionId -ne $ownerSessionId) { continue }
        if ([string]$lock.Reason -match [regex]::Escape($ticketId)) { return $true }
    }
    return $false
}

function Test-LeaseOwnerQueuedForLock {
    <#
        S2608. The sibling of the test above, for the half of a working session it cannot see: a
        session STANDING IN A LOCK QUEUE with a queue ticket whose reason names this ticket id is
        working it just as surely as one holding the lock, and for a longer stretch - the queue is
        where a session waits out somebody else's build.

        This is not a hypothetical gap. Measured 2026-09-05 on S2583, in this exact order: the
        owner posted 'queued at position 1 for Code.Scripts: /spec-all S2583 phase 01 digests', a
        sibling force-released its lease, and only THEN did the owner acquire the lock. At the
        instant of the release the owner held nothing, so Test-LeaseOwnerHoldsLock was false, every
        process signal S2500 added was false too, and the lease of a demonstrably working session
        went. A third session took the ticket two minutes later and threw the first one's research
        away.

        Get-AgentLockQueue evicts stale tickets before it returns, so a surviving ticket is a live
        waiter by construction and a dead one vouches for nothing - the same self-cleaning property
        that lets Get-AgentLockStatus's Stale flag be trusted above.
    #>
    param([Parameter(Mandatory)]$Lease)

    $ownerSessionId = [string]$Lease.sessionId
    $ticketId = [string]$Lease.id
    if ([string]::IsNullOrWhiteSpace($ownerSessionId) -or [string]::IsNullOrWhiteSpace($ticketId)) { return $false }

    $lockNames = @(Resolve-AgentLockDomains -Name 'Code') + @(Resolve-AgentLockDomains -Name 'Build')
    foreach ($lockName in $lockNames) {
        foreach ($queued in @(Get-AgentLockQueue -Name $lockName)) {
            if ([string]$queued.sessionId -ne $ownerSessionId) { continue }
            if ([string]$queued.reason -match [regex]::Escape($ticketId)) { return $true }
        }
    }
    return $false
}

function Test-LeaseOwnerWorksTicket {
    <#
        S2608. The ONE answer to "is this lease's owner demonstrably working this ticket right now".

        Before this the file answered it twice and differently: Clean kept a lease whose owner held
        a lock naming the ticket, Get-LeaseLiveness promoted such a lease back to foreign-live, and
        Release -Force consulted neither - so one script called the same lease 'live work' and
        'litter' in the same minute, which is S1621's rule broken with a measured price (S2466, then
        S2583 two days later). Every site that needs the question now calls this, so a signal added
        here reaches all of them and none can drift.

        Both signals are DIRECT proof - the owner is queued for, or holds, a serialising resource
        under a reason that names this ticket - as opposed to the inferences (transcript write time,
        heartbeat, chat) that Get-AgentTicketLiveness aggregates. That is why they outrank -Force:
        -Force asserts that a supervisor watched the owning process exit, and a process that exited
        does not hold a lock and is not in a queue.
    #>
    param([Parameter(Mandatory)]$Lease)

    if (Test-LeaseOwnerHoldsLock -Lease $Lease) { return $true }
    return (Test-LeaseOwnerQueuedForLock -Lease $Lease)
}

function Test-LeaseIdentityIsHostWindow {
    <#
        S2578. Is this identity a host- id, i.e. a WINDOW rather than a session?

        Resolve-AgentHostWalk mints one only after climbing deliberately PAST every shell and
        interpreter to reach an ancestor that outlives a session (agent-identity.ps1 step 3), and
        strategic ADR-2 accepts as its price that every chat inside one host process shares the
        resulting id. Both facts matter to a lease and neither is visible from the id's value
        alone, so the test is named rather than spelled inline at the three places that need it.
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Id)
    if ([string]::IsNullOrWhiteSpace($Id)) { return $false }
    return $Id.StartsWith('host-')
}

function Test-LeaseOwnerProcessVouches {
    <#
        S2578. May the owner's running process stand as evidence that THIS ticket is being worked?

        Yes when the identity names the process that did the work: pid-<PID> IS the claiming
        process, so finding it alive is that process still running. No for a host- id, and the
        reason is the host walk's own contract - a process selected for outliving the session
        cannot testify that the work continues, and one host- id covers every chat in the window,
        so the signal does not even name which claimant, if any, is still there.

        Measured 2026-09-05: three leases under one host-language-server id, the oldest held 6.3
        hours, and no path out of any of them - the sweep saw foreign-live, Clean saw a live
        owner, Status printed "last seen 0 min ago", and Release refused even under -Force.

        This narrows S2500's check rather than removing it, and it takes nothing from an ordinary
        session: Test-AgentIdentityProcessAlive already answers false for a session guid, which
        names no process, so transcript, heartbeat and chat were always its only signals. Host
        identities were the single exemption from that discipline, and being exempt is what made
        them immortal.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$SessionId,
        [datetime]$NotStartedAfter = [datetime]::MinValue
    )
    if (Test-LeaseIdentityIsHostWindow -Id $SessionId) { return $false }
    return (Test-AgentIdentityProcessAlive -Id $SessionId -NotStartedAfter $NotStartedAfter)
}

function Get-LeaseLiveness {
    # Get-AgentTicketLiveness falls back to $Ticket.enqueuedAt when the transcript is unreachable.
    # The lease's own field is claimedAt, so shim it across rather than storing the value twice.
    # S1448 adds lastSeenAt as the strongest signal, matching the queue-ticket precedence order.
    # S2407 adds -Window so Clean can be asked to judge against a WIDER window than $StaleMinutes
    # without growing a second copy of the verdict - the duplication that let Claim and Clean
    # disagree about one lease. Narrower is unreachable here: the parameter check at the top of
    # the script refuses it unless -Force was passed, and -Force drops every lease unjudged.
    param(
        [Parameter(Mandatory)]$Lease,
        [int]$Window = 0
    )
    $effectiveWindow = if ($Window -gt 0) { $Window } else { $StaleMinutes }
    $shim = [pscustomobject]@{
        sessionId      = $Lease.sessionId
        transcriptPath = $Lease.transcriptPath
        lastSeenAt     = $Lease.lastSeenAt
        enqueuedAt     = $Lease.claimedAt
    }
    $verdict = Get-AgentTicketLiveness -Ticket $shim -StaleMinutes $effectiveWindow
    if ($verdict -eq 'foreign-stale' -and (Test-LeaseOwnerWorksTicket -Lease $Lease)) { return 'foreign-live' }
    # S2578, the mirror of the line above. Every way out of a lease reads this verdict - the sweep
    # drops on foreign-stale, Clean keeps on foreign-live, Release refuses on it - so a host- owner
    # whose IDE process pinned it at foreign-live (Get-AgentTicketLiveness step 0) jammed all three
    # at once. Re-judge that ONE case against Get-LeaseQuietMinutes, and the re-judgement is
    # conservative by construction rather than by intent: S2407's note in Clean records that the
    # aggregator takes the NEWEST of heartbeat, transcript, chat and process while the shared
    # verdict reaches chat only when the first two are unreadable, so it is strictly the more
    # generous of the two and this can fire only where no signal at all falls inside the window.
    # 'self' and 'undetermined' are unreachable here - both return above the process check - and a
    # lock naming the ticket still wins, being direct proof of work rather than an inference.
    # S2608 widens that exemption from the lock to the lock QUEUE, which is the same proof one step
    # earlier: a host- window whose chat sits in a queue under this ticket id is being worked, and
    # re-judging it stale would sweep the lease out from under the waiter.
    if ($verdict -eq 'foreign-live' -and (Test-LeaseIdentityIsHostWindow -Id ([string]$Lease.sessionId)) -and
        -not (Test-LeaseOwnerWorksTicket -Lease $Lease)) {
        $quiet = Get-LeaseQuietMinutes -Lease $Lease
        if ($null -ne $quiet -and $quiet -gt $effectiveWindow) { return 'foreign-stale' }
    }
    return $verdict
}

function New-LeaseDropRecord {
    <#
        S2407. One record per dropped lease, and the chat line that tells its owner. A lease is the
        only marker saying "someone is on this ticket", so taking one silently left its owner to
        discover the loss by collision: the chat context added by S2372 printed for the session
        that LOST a race, never for the session whose lease was taken. The post is best-effort and
        never alters the drop - Send-AgentChatMessage swallows its own failures by contract.
    #>
    param(
        [Parameter(Mandatory)][string]$TicketId,
        [string]$HolderSessionId = ''
    )
    $known = -not [string]::IsNullOrWhiteSpace($HolderSessionId)
    $mine = $known -and ($HolderSessionId -eq $effectiveSessionId)
    if ($known -and -not $mine) {
        # Fallback first, so a chat store that cannot answer still yields a usable name.
        $who = $HolderSessionId
        try { $who = Get-AgentChatDisplayName -Agent $null -Id $HolderSessionId } catch { }
        [void](Send-AgentChatMessage -Kind ticket -Ticket $TicketId -Note "dropped $TicketId held by $who")
    }
    return [pscustomobject]@{ id = $TicketId; heldBy = $HolderSessionId; mine = $mine }
}

function Write-LeaseDropNotice {
    <#
        S2407. Name the owner of every foreign lease this run dropped and print what it last said,
        through the same helper the refusal uses. Text mode only, and that is not a preference:
        List and Status sweep too, and a Write-Host between the lines of their -Json payload would
        be read as part of it.
    #>
    param([object[]]$Records = @())
    foreach ($record in $Records) {
        if ($record.mine -or [string]::IsNullOrWhiteSpace([string]$record.heldBy)) { continue }
        Write-Host ("ticket-lease: dropped {0}, held by session {1}." -f $record.id, $record.heldBy) -ForegroundColor Yellow
        Write-AgentChatContext -AgentId ([string]$record.heldBy)
    }
}

function Invoke-LeaseSweep {
    <#
        Drops a lease whose owning session has gone quiet, or which passed the absolute ceiling
        regardless of liveness - the case where a transcript keeps being written but the ticket
        itself was abandoned. Never drops on 'undetermined': that means WE have no session id,
        so "mine" and "theirs" are indistinguishable and eviction would be a guess.

        S2407: returns a record per drop (id, heldBy, mine) instead of a bare id, and announces
        each foreign drop in the chat through New-LeaseDropRecord.
    #>
    $removed = @()
    foreach ($file in (Get-SzaFileDoChildFiles -Path $leaseDir -Filter '*.json')) {
        $lease = Read-Lease -Path $file.FullName
        if ($null -eq $lease) {
            # Grace window against catching a file mid-write: the writer renames into place, but a
            # reader that arrives between create and rename would otherwise delete a valid lease.
            $ageSeconds = ((Get-Date) - $file.LastWriteTime).TotalSeconds
            if ($ageSeconds -gt 60) {
                Remove-SzaFileDoItem -Path $file.FullName -Permanent -NoUndo -IgnoreErrors
                $removed += (New-LeaseDropRecord -TicketId $file.BaseName)
            }
            continue
        }
        if (Test-LeaseIsPassReservation -Lease $lease -CallerHolder $effectiveHolder) { continue }
        $liveness = Get-LeaseLiveness -Lease $lease
        if ($liveness -eq 'undetermined') { continue }
        $ageMinutes = Get-LeaseAgeMinutes -Lease $lease
        if ($liveness -eq 'foreign-stale' -or $ageMinutes -gt $timings.TicketCeilingMinutes) {
            Remove-SzaFileDoItem -Path $file.FullName -Permanent -NoUndo -IgnoreErrors
            $removed += (New-LeaseDropRecord -TicketId ([string]$lease.id) -HolderSessionId ([string]$lease.sessionId))
        }
    }
    return $removed
}

function Get-LiveLeases {
    $out = @()
    foreach ($file in (Get-SzaFileDoChildFiles -Path $leaseDir -Filter '*.json')) {
        $lease = Read-Lease -Path $file.FullName
        if ($null -eq $lease) { continue }
        $ownReservation = Test-LeaseIsPassReservation -Lease $lease -CallerHolder $effectiveHolder
        $sameHolder = Test-TicketLeaseSameHolder -Lease $lease -CallerHolder $effectiveHolder
        $adoptedMatch = (-not [string]::IsNullOrWhiteSpace($Id) -and $null -ne $adoptedSessionId -and
            [string]$lease.id -ceq $Id -and [string]$lease.sessionId -ceq $adoptedSessionId -and $sameHolder)
        $liveness = Get-LeaseLiveness -Lease $lease
        if ($ownReservation -or $adoptedMatch) { $liveness = 'self' }
        # S2372: every evidence of life counts - transcript, heartbeat, chat - through the one helper
        # Clean already judges by, so Status and Clean cannot disagree about the same lease.
        $quiet = Get-LeaseQuietMinutes -Lease $lease
        $lastSeenMinutes = if ($null -ne $quiet) { [math]::Round($quiet, 1) } else { $null }
        $out += [pscustomobject]@{
            id              = [string]$lease.id
            sessionId       = [string]$lease.sessionId
            holder          = (Get-TicketLeaseHolderLabel -Lease $lease)
            host            = [string]$lease.host
            pid             = $lease.pid
            reason          = [string]$lease.reason
            claimedAt       = $lease.claimedAt
            ageMinutes      = [math]::Round((Get-LeaseAgeMinutes -Lease $lease), 1)
            lastSeenMinutes = $lastSeenMinutes
            liveness        = $liveness
            mine            = (($liveness -eq 'self' -and $sameHolder) -or $ownReservation)
            ownReservation  = $ownReservation
        }
    }
    return ($out | Sort-Object id)
}

function Get-LiveRunTicketIds {
    <#
        Ticket ids named by the headless children running right now. This is the same evidence the
        queue monitor shows under "running", and it is the one signal that survives a long model
        turn: a child mid-turn writes no transcript line and touches no lock, so without it Clean
        would drop a lease out from under a run that is working perfectly.
    #>
    $ids = @()
    foreach ($proc in @((Get-SzaAgentProcesses))) {
        if (-not $proc.CommandLine) { continue }
        if ($proc.CommandLine -notmatch '\s-p\s') { continue }
        foreach ($m in [regex]::Matches([string]$proc.CommandLine, (Get-SzaTicketIdFragment))) { $ids += $m.Value }
    }
    return @($ids | Sort-Object -Unique)
}

function Get-LeaseQuietMinutes {
    <#
        Minutes since the owning session last produced evidence of itself: its transcript's write
        time (the subagent subtree included, S2408), the lease's own heartbeat, its newest chat
        line, or the fact that its process is still running. $null means none of them exists,
        which is not the same as "quiet forever" - the caller decides what that is worth.
    #>
    param([Parameter(Mandatory)]$Lease)

    $marks = @()
    $transcript = [string]$Lease.transcriptPath
    # S2408: through the shared helper, which counts the owner's subagent transcripts as the owner
    # writing - the lock library reads the same one, so the two cannot disagree about one session.
    if (-not [string]::IsNullOrWhiteSpace($transcript)) {
        $transcriptMark = Get-AgentSessionTranscriptLastWrite -TranscriptPath $transcript
        if ($null -ne $transcriptMark) { $marks += $transcriptMark }
    }
    # S2408 decision 5: a running owner process is being observed right now, so the honest reading
    # is zero quiet minutes. Clean sweeps on quiet minutes rather than on the liveness verdict, so
    # without this the keep-signal would hold in Claim and not in Clean.
    # S2578 routes it through Test-LeaseOwnerProcessVouches: for a host- owner that mark was
    # permanently (Get-Date), which is why Status reported "last seen 0 min ago" against a lease
    # held six hours and why Clean's fallback kept it for ever.
    try {
        $writtenAt = [datetime]::MinValue
        if ($Lease.claimedAt) {
            $writtenAt = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$Lease.claimedAt).LocalDateTime
        }
        if (Test-LeaseOwnerProcessVouches -SessionId ([string]$Lease.sessionId) -NotStartedAfter $writtenAt) {
            $marks += (Get-Date)
        }
    }
    catch { }
    if ($Lease.lastSeenAt) {
        $marks += [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$Lease.lastSeenAt).LocalDateTime
    }
    # S2372 ADR-7: the owner's newest chat message is evidence of life too, read through the same
    # helper the lock library's liveness uses, so the lease and the lock agree on one agent.
    try {
        $chatSeen = Get-AgentChatLastSeen -AgentId ([string]$Lease.sessionId)
        if ($null -ne $chatSeen) { $marks += $chatSeen.ToLocalTime() }
    } catch { }
    if ($marks.Count -eq 0) { return $null }
    $newest = ($marks | Sort-Object -Descending | Select-Object -First 1)
    return ((Get-Date) - $newest).TotalMinutes
}

function Write-LeaseFile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$TicketId,
        [Parameter(Mandatory)][string]$SessionId,
        [string]$HolderLabel = ''
    )
    $payload = [ordered]@{
        schema         = 1
        id             = $TicketId
        sessionId      = $SessionId
        holder         = $HolderLabel
        host           = $env:COMPUTERNAME
        # S2605: identity of the pwsh that WROTE this file, kept for forensics only. That process
        # exits seconds after the claim, so this pid is dead for every lease ever written and proves
        # nothing about whether the owner is still working. Liveness is claimedAt, lastSeenAt, the
        # owner's transcript and its chat - never this.
        pid            = $PID
        reason         = $Reason
        claimedAt      = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        # S1448: refreshed by Update-LeaseHeartbeat on every verb this session runs against its
        # own lease. claimedAt stays frozen so the 480-minute ceiling cannot be extended.
        lastSeenAt     = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        transcriptPath = (Get-AgentSessionTranscriptPath -SessionId $SessionId)
    }
    $text = ($payload | ConvertTo-Json -Depth 4 -Compress)
    # Create-new makes "does it exist" and "create it" one call, so two sessions racing for one
    # ticket cannot both win. The IOException below is the loser, not a fault.
    if (-not (New-SzaFileDoTextFile -Path $Path -Content $text)) {
        throw [System.IO.IOException]::new("The lease file '$Path' already exists.")
    }
}

function Update-LeaseHeartbeat {
    <#
        S1448. Refresh lastSeenAt on every lease this session owns, so a session that is plainly
        active - it just ran a lease verb - is never judged gone. Best-effort and write-then-rename:
        a reader that caught a half-written lease would treat it as unreadable.
    #>
    param(
        [Parameter(Mandatory)][string]$SessionId,
        # S2578. Refresh only this ticket's lease. Set for a host- owner, where the identity is a
        # window and "a command ran under it" cannot say which of the window's chats ran it, so it
        # vouches for none of the window's OTHER tickets. Empty keeps S1448 whole for every other
        # shape, where the identity is one session and refreshing all its leases is honest.
        [string]$OnlyId,
        [string]$HolderLabel = ''
    )

    foreach ($file in (Get-SzaFileDoChildFiles -Path $leaseDir -Filter '*.json')) {
        $lease = Read-Lease -Path $file.FullName
        if ($null -eq $lease -or [string]$lease.sessionId -ne $SessionId) { continue }
        if (-not (Test-TicketLeaseSameHolder -Lease $lease -CallerHolder $HolderLabel)) { continue }
        if (-not [string]::IsNullOrWhiteSpace($OnlyId) -and [string]$lease.id -ne $OnlyId) { continue }
        try {
            $lease | Add-Member -NotePropertyName 'lastSeenAt' -NotePropertyValue ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) -Force
            # A lease claimed on an owner's behalf before the owner started (the queue runner
            # reserving a ticket for the child it launches next, via spec-next-preflight -ClaimAs)
            # is written while that session's transcript does not exist yet, so it records none.
            # Liveness then stands on the heartbeat alone and a sibling's sweep drops the lease of a
            # child that is working but quiet on lease verbs. The owner's first verb fills it in.
            # Only a session guid names a transcript; a host- or pid- identity never will, and the
            # lookup walks the whole projects tree on a miss, so it is not paid for those.
            $hasTranscript = ($lease.PSObject.Properties.Name -contains 'transcriptPath') -and
                -not [string]::IsNullOrWhiteSpace([string]$lease.transcriptPath)
            $parsedGuid = [guid]::Empty
            if (-not $hasTranscript -and [guid]::TryParse($SessionId, [ref]$parsedGuid)) {
                $found = Get-AgentSessionTranscriptPath -SessionId $SessionId
                if ($found) { $lease | Add-Member -NotePropertyName 'transcriptPath' -NotePropertyValue $found -Force }
            }
            Set-SzaFileDoTextAtomic -Path $file.FullName -Content ($lease | ConvertTo-Json -Depth 4 -Compress)
        }
        catch {
            # A missed refresh costs a delay, never a stuck ticket - the next verb retries.
        }
    }
}

function Sync-LeaseQueueVisibility {
    <#
        CANONR-0394: refresh `[taken ...]` occupancy markers in PLAN/RELEASE_QUEUE.md (and its
        PORTFOLIO_QUEUE.md projection when changed) right after a lease mutation so robots and desk
        sessions show up in the owner's lists immediately instead of waiting for a status change.
        Best-effort and silent: never alters the lease verb's exit code or -Json stdout.
    #>
    if (Get-SzaEnv 'SKIP_RELEASE_QUEUE') { return }
    $leaseRootOverride = Get-SzaEnv 'TICKET_LEASE_ROOT'
    if (-not [string]::IsNullOrWhiteSpace($leaseRootOverride)) {
        try {
            $p1 = [System.IO.Path]::GetFullPath($leaseRootOverride).TrimEnd('\', '/')
            $p2 = [System.IO.Path]::GetFullPath((Get-SzaProjectRoot)).TrimEnd('\', '/')
            if ($p1 -ine $p2) { return }
        } catch { return }
    }
    $planFile = Get-SzaPath 'releaseQueue'
    if ([string]::IsNullOrWhiteSpace($planFile) -or -not (Test-SzaFileDoPath -Path $planFile -PathType Leaf -DotNet)) { return }
    $queueScript = Get-SzaHarnessScript 'spec_catalog/release-queue.ps1'
    if ([string]::IsNullOrWhiteSpace($queueScript) -or -not (Test-SzaFileDoPath -Path $queueScript -PathType Leaf -DotNet)) { return }
    try {
        & { Set-StrictMode -Off; & $queueScript -SyncLeases *> $null }
    } catch { }
}

$sessionId = Get-SessionId
# S2404: a valid handoff speaks as the identity that claimed the lease, so the heartbeat this
# invocation refreshes and the "already-mine" comparison below target that identity - this is
# the refresh path a no-session-id runtime was missing. An unusable handoff adopts nothing and
# every verb falls back to the caller's own identity, i.e. today's semantics.
$effectiveHolder = $Holder
$adoptedSessionId = $null
$handoffInfo = Read-TicketLeaseHandoff -Path $Handoff -TicketId $Id
if ($null -ne $handoffInfo) {
    if ([string]::IsNullOrEmpty($Holder)) {
        $adoptedSessionId = $handoffInfo.sessionId
        $effectiveHolder = $handoffInfo.holder
    }
    elseif ($Holder -ieq $handoffInfo.holder) {
        $adoptedSessionId = $handoffInfo.sessionId
    }
}
if (-not $adoptedSessionId) { $adoptedSessionId = Read-PassReservation -TicketId $Id -CallerHolder $effectiveHolder }
$effectiveSessionId = if ($adoptedSessionId) { $adoptedSessionId } else { $sessionId }
# S2578: for a host- owner, scope the refresh to the ticket this invocation names - exactly one
# lease for Claim and Release, and none for List, Status, Sweep and Clean, so reading the store
# stops keeping alive the very leases it reports. Measured 2026-09-05: one active chat in an IDE
# window refreshed the heartbeat of that window's two ABANDONED leases on every command, which is
# how three leases stayed immortal together and why the operator's own -Verb Status could not
# outlast them. Every other identity is one session, so it keeps S1448's whole-store refresh.
$heartbeatOnlyId = if (Test-LeaseIdentityIsHostWindow -Id ([string]$effectiveSessionId)) { $Id } else { '' }
Update-LeaseHeartbeat -SessionId $effectiveSessionId -OnlyId $heartbeatOnlyId -HolderLabel $effectiveHolder

switch ($Verb) {

    'Claim' {
        if ([string]::IsNullOrWhiteSpace($Id)) {
            Write-Error 'ticket-lease: -Id is required for Claim.' -ErrorAction Continue
            exit 1
        }
        # S2407: the sweep that clears the way for this claim may have taken a sibling's lease.
        # Say so here rather than at the outcome - the drop is a fact whether or not the claim
        # below then succeeds, and the operator reading this run is the one who can act on it.
        $sweptForClaim = @(Invoke-LeaseSweep)
        if (-not $Json) { Write-LeaseDropNotice -Records $sweptForClaim }
        $path = Get-LeasePath -TicketId $Id

        if (Test-SzaFileDoPath -Path $path) {
            $existing = Read-Lease -Path $path
            if ($null -ne $existing -and [string]$existing.sessionId -eq $effectiveSessionId -and (Test-TicketLeaseSameHolder -Lease $existing -CallerHolder $effectiveHolder)) {
                # Re-claiming our own lease is a no-op, so a resumed round does not fight itself.
                # The handoff is rewritten on every no-op too: its age bound is the liveness
                # window, so a long ticket must not age out mid-session between phase boundaries.
                $handoffPath = Save-TicketLeaseHandoff -TicketId $Id -SessionId ([string]$existing.sessionId) -HolderLabel $effectiveHolder
                if ($sweptForClaim.Count -gt 0) { Sync-LeaseQueueVisibility }
                if ($Json) { [pscustomobject]@{ outcome = 'already-mine'; id = $Id; sessionId = $effectiveSessionId; holder = $effectiveHolder; handoffPath = $handoffPath } | ConvertTo-Json -Compress }
                else {
                    Write-Host "ticket-lease: $Id already held by this session." -ForegroundColor DarkGray
                    Write-Host "ticket-lease: lease handoff: $handoffPath"
                }
                exit 0
            }
        }

        try {
            Write-LeaseFile -Path $path -TicketId $Id -SessionId $sessionId -HolderLabel $effectiveHolder
        }
        catch [System.IO.IOException] {
            $existingHolder = Read-Lease -Path $path
            $holderId = if ($existingHolder) { [string]$existingHolder.sessionId } else { 'unknown' }
            $holderHost = if ($existingHolder) { [string]$existingHolder.host } else { 'unknown' }
            $holderLabel = if ($existingHolder) { Get-TicketLeaseHolderLabel -Lease $existingHolder } else { '' }
            # S2372: the refusal carries what the holder is doing, so the loser can decide between
            # waiting and other work without asking anyone. Best effort - the verdict stays exit 3.
            $holderChat = @()
            try { $holderChat = @(Get-AgentChatMessages -Stream all -AgentId $holderId -Last 3 | ForEach-Object { Format-AgentChatLine $_ }) } catch { $holderChat = @() }
            if ($sweptForClaim.Count -gt 0) { Sync-LeaseQueueVisibility }
            if ($Json) {
                [pscustomobject]@{ outcome = 'claim-lost'; id = $Id; heldBy = $holderId; heldByHolder = $holderLabel; host = $holderHost; holderChat = $holderChat } | ConvertTo-Json -Compress
            }
            else {
                if ($holderId -eq $effectiveSessionId) {
                    $who = if ($holderLabel) { "holder '$holderLabel' of this session" } else { 'this session (no holder label)' }
                    Write-Host "ticket-lease: $Id already claimed by $who on $holderHost." -ForegroundColor Yellow
                }
                else {
                    $holderSuffix = if ($holderLabel) { " (holder '$holderLabel')" } else { '' }
                    Write-Host "ticket-lease: $Id already claimed by session $holderId$holderSuffix on $holderHost." -ForegroundColor Yellow
                }
                Write-AgentChatContext -AgentId $holderId
                # S2407: the rule belongs where it is already being read. The sibling that took
                # S2406 had exactly this block on screen, saw a chat row two minutes old, and
                # lowered Clean's window anyway - so a command file was the wrong place for it.
                Write-Host "ticket-lease: a chat row younger than $StaleMinutes min means the holder is alive - do not run Clean with a lowered -QuietMinutes to take this ticket." -ForegroundColor DarkGray
                # S2605: the two inferences that talked an agent into deleting a live lease by hand
                # on 2026-09-05. Both are structurally false, so neither can ever be evidence, and
                # this refusal is the only text guaranteed to be on screen at the moment they are
                # made - which is where S2407 put the warning above it for the same reason.
                Write-Host "ticket-lease: the holder's lease.pid is the ephemeral pwsh that wrote the lease and exited seconds later. It is dead for EVERY lease, including the ones held by working sessions, so it measures nothing." -ForegroundColor DarkGray
                Write-Host "ticket-lease: a holder transcript ending in a prompt identical to yours is that holder's own prompt, not a handoff to you - two runs of one queue carry the same command line by construction." -ForegroundColor DarkGray
                Write-Host "ticket-lease: never delete a lease file by hand. Release refuses a lease that is not yours on purpose (exit 4); deleting the file is the same act with the check removed." -ForegroundColor DarkGray
            }
            exit 3
        }

        [void](Send-AgentChatMessage -Kind ticket -Ticket $Id -Note "claimed ${Id}: $Reason")
        $handoffPath = Save-TicketLeaseHandoff -TicketId $Id -SessionId $sessionId -HolderLabel $effectiveHolder
        Sync-LeaseQueueVisibility
        if ($Json) { [pscustomobject]@{ outcome = 'claimed'; id = $Id; sessionId = $sessionId; holder = $effectiveHolder; handoffPath = $handoffPath } | ConvertTo-Json -Compress }
        else {
            Write-Host "ticket-lease: claimed $Id (session $sessionId)." -ForegroundColor Green
            Write-Host "ticket-lease: lease handoff: $handoffPath"
        }
        exit 0
    }

    'Release' {
        if ([string]::IsNullOrWhiteSpace($Id)) {
            Write-Error 'ticket-lease: -Id is required for Release.' -ErrorAction Continue
            exit 1
        }
        $path = Get-LeasePath -TicketId $Id
        if (-not (Test-SzaFileDoPath -Path $path)) {
            if ($Json) { [pscustomobject]@{ outcome = 'absent'; id = $Id } | ConvertTo-Json -Compress }
            else { Write-Host "ticket-lease: $Id holds no lease." -ForegroundColor DarkGray }
            exit 0
        }

        $lease = Read-Lease -Path $path
        if ($ExpectedSessionId -and ($null -eq $lease -or [string]$lease.sessionId -ne $ExpectedSessionId)) {
            Write-Host "ticket-lease: release refused for $Id - reservation owner changed."
            exit 4
        }
        $liveness = if ($null -ne $lease) { Get-LeaseLiveness -Lease $lease } else { 'foreign-stale' }
        # S2404: a handoff naming this lease's owner is proof the caller succeeded the claiming
        # invocation - stronger than the liveness guess and weaker than -Force, which asserts a
        # supervised exit. A handoff naming anyone else proves nothing and the refusal stands.
        $sameHolder = ($null -ne $lease -and (Test-TicketLeaseSameHolder -Lease $lease -CallerHolder $effectiveHolder))
        $handoffProof = ($null -ne $lease -and $null -ne $adoptedSessionId -and [string]$lease.sessionId -eq $adoptedSessionId -and $sameHolder)
        $siblingHeld = ($null -ne $lease -and $liveness -eq 'self' -and -not $sameHolder -and -not $handoffProof)

        if ($siblingHeld) {
            $ownerWorking = Test-LeaseOwnerWorksTicket -Lease $lease
            if (-not $Force -or $ownerWorking) {
                $holderId = [string]$lease.sessionId
                $holderLabel = Get-TicketLeaseHolderLabel -Lease $lease
                if ($Json) { [pscustomobject]@{ outcome = 'release-refused'; id = $Id; heldBy = $holderId; heldByHolder = $holderLabel; processAlive = $false; ownerWorking = $ownerWorking } | ConvertTo-Json -Compress }
                else {
                    $who = if ($holderLabel) { "holder '$holderLabel' of this session owns it" } else { 'this session holds it with no holder label' }
                    Write-Host "ticket-lease: refusing to release $Id - $who." -ForegroundColor Yellow
                }
                exit 4
            }
        }

        # S2500: process check. Is the owner process demonstrably STILL ALIVE on this system?
        $processAlive = $false
        if ($null -ne $lease -and $liveness -eq 'foreign-live' -and -not $handoffProof) {
            $writtenAt = [datetime]::MinValue
            if ($lease.claimedAt) {
                $writtenAt = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$lease.claimedAt).LocalDateTime
            }
            # S2578: through the vouching test, so a host- owner's immortal IDE process no longer
            # overrides -Force. What still protects a host lease that is genuinely being worked is
            # the live-run check below - a headless child naming this ticket - which observes the
            # work rather than the window.
            if (Test-LeaseOwnerProcessVouches -SessionId ([string]$lease.sessionId) -NotStartedAfter $writtenAt) {
                $processAlive = $true
            }
            elseif ($lease.pid -and ([string]$lease.host -eq $env:COMPUTERNAME -or [string]::IsNullOrWhiteSpace([string]$lease.host))) {
                try {
                    $procs = @(Get-SzaFileDoProcesses -ProcessId ([int]$lease.pid))
                    if ($procs.Count -gt 0) {
                        $started = if ($null -ne $procs[0].StartedAtUtc) { $procs[0].StartedAtUtc.ToLocalTime() } else { $null }
                        $unreadable = ($null -eq $started)
                        if ($unreadable -or ($writtenAt -eq [datetime]::MinValue -or $started -le $writtenAt.AddMinutes(1))) {
                            $processAlive = $true
                        }
                    }
                } catch { }
            }
            if (-not $processAlive -and [string]$lease.id) {
                if (@(Get-LiveRunTicketIds) -contains [string]$lease.id) {
                    $processAlive = $true
                }
            }
        }

        # S2608: the work check, which is what S2500's three process signals could not reach. All
        # three are false BY CONSTRUCTION for an ordinary interactive session - the sessionId is a
        # guid naming no process, the recorded pid is the pwsh that wrote the lease and exited
        # immediately, and only a headless child registers a run ticket - so the guard above passes
        # a session that is plainly working and -Force takes its lease. Holding or awaiting a lock
        # under a reason that names this ticket is direct evidence of the work itself, and it is the
        # same evidence Clean and Get-LeaseLiveness already trusted; Release simply never asked.
        $ownerWorking = $false
        if ($null -ne $lease -and $liveness -eq 'foreign-live' -and -not $handoffProof) {
            $ownerWorking = Test-LeaseOwnerWorksTicket -Lease $lease
        }

        if ($liveness -eq 'foreign-live' -and -not $handoffProof -and (-not $Force -or $processAlive -or $ownerWorking)) {
            $holderId = [string]$lease.sessionId
            $holderLabel = Get-TicketLeaseHolderLabel -Lease $lease
            if ($Json) { [pscustomobject]@{ outcome = 'release-refused'; id = $Id; heldBy = $holderId; heldByHolder = $holderLabel; processAlive = $processAlive; ownerWorking = $ownerWorking } | ConvertTo-Json -Compress }
            else {
                # Name the signal that fired. A refusal that only says "live session owns it" leaves
                # the caller to guess whether waiting or re-running would change the answer, and the
                # three cases want opposite reactions: a held lock clears on its own, a queued
                # ticket may be waiting on the caller's own build, and a running process will not.
                $msg = if ($ownerWorking) { "refusing to release $Id - live session $holderId holds or awaits a lock naming this ticket." }
                    elseif ($processAlive) { "refusing to release $Id - live session $holderId process is still running." }
                    else { "refusing to release $Id - live session $holderId owns it." }
                Write-Host "ticket-lease: $msg" -ForegroundColor Yellow
                Write-AgentChatContext -AgentId $holderId
            }
            exit 4
        }

        $forced = (($liveness -eq 'foreign-live') -or $siblingHeld) -and -not $handoffProof
        $viaHandoff = $handoffProof -and ($liveness -eq 'foreign-live')
        Remove-SzaFileDoItem -Path $path -Permanent -NoUndo
        [void](Send-AgentChatMessage -Kind ticket -Ticket $Id -Note "released $Id$(if ($forced) { ' (forced)' })$(if ($viaHandoff) { ' (via handoff)' })")
        Sync-LeaseQueueVisibility
        if ($Json) { [pscustomobject]@{ outcome = 'released'; id = $Id; forced = $forced; viaHandoff = $viaHandoff } | ConvertTo-Json -Compress }
        elseif ($forced) { Write-Host "ticket-lease: force-released $Id (owner looked live; caller says its process exited)." -ForegroundColor Yellow }
        elseif ($viaHandoff) { Write-Host "ticket-lease: released $Id (via handoff from session $adoptedSessionId)." -ForegroundColor Green }
        else { Write-Host "ticket-lease: released $Id." -ForegroundColor Green }
        exit 0
    }

    'List' {
        [void](Invoke-LeaseSweep)
        $ids = @(@(Get-LiveLeases) | ForEach-Object { $_.id })
        if ($Json) { ConvertTo-Json -InputObject $ids -Compress }
        elseif ($ids.Count -eq 0) { Write-Host 'no leases held' }
        else { $ids | ForEach-Object { Write-Output $_ } }
        exit 0
    }

    'Status' {
        [void](Invoke-LeaseSweep)
        $leases = @(Get-LiveLeases)
        if (-not [string]::IsNullOrWhiteSpace($Id)) {
            $leases = @($leases | Where-Object { $_.id -ceq $Id })
        }
        if ($Json) {
            ConvertTo-Json -InputObject @($leases) -Depth 5 -Compress
            exit 0
        }
        if ($leases.Count -eq 0) {
            if (-not [string]::IsNullOrWhiteSpace($Id)) { Write-Host "ticket-lease: $Id holds no lease." }
            else { Write-Host 'no leases held' }
            exit 0
        }
        Write-Host "Ticket leases ($($leases.Count)):" -ForegroundColor Cyan
        foreach ($l in $leases) {
            $marker = if ($l.mine) { '>' } else { ' ' }
            $seen = if ($null -ne $l.lastSeenMinutes) { "last seen $($l.lastSeenMinutes) min ago" } else { 'last seen unknown' }
            $color = if ($l.mine) { 'Green' } else { 'Gray' }
            $holderTag = if ($l.holder) { "  [holder: $($l.holder)]" } else { '' }
            $ownTag = if ($l.ownReservation) { "  [this pass's own reservation]" } else { '' }
            Write-Host ("  {0} {1}  {2} on {3}  ({4}, held {5} min)  {6}{7}{8}" -f `
                    $marker, $l.id, $l.sessionId, $l.host, $seen, $l.ageMinutes, $l.reason, $holderTag, $ownTag) -ForegroundColor $color
        }
        exit 0
    }

    'Clean' {
        # S2407: one window for both verbs. $QuietMinutes can only widen this - a narrower value
        # was refused at the top of the script unless -Force was passed, and -Force drops the lot
        # without consulting any window at all.
        $cleanWindow = if ($QuietMinutes -gt 0) { $QuietMinutes } else { $StaleMinutes }
        $liveTickets = @(Get-LiveRunTicketIds)
        $dropped = @()
        $kept = @()
        foreach ($file in (Get-SzaFileDoChildFiles -Path $leaseDir -Filter '*.json')) {
            $lease = Read-Lease -Path $file.FullName
            $id = if ($null -ne $lease) { [string]$lease.id } else { $file.BaseName }

            $keepReason = $null
            if (-not $Force) {
                if ($null -eq $lease) {
                    # Unreadable can mean mid-write. The 60-second grace matches Invoke-LeaseSweep's,
                    # for the same reason: a reader arriving between create and rename must not delete
                    # a lease that is about to be valid.
                    if (((Get-Date) - $file.LastWriteTime).TotalSeconds -le 60) { $keepReason = 'unreadable but written seconds ago' }
                }
                elseif ($liveTickets -contains $id) { $keepReason = 'a running headless child names this ticket' }
                elseif (Test-LeaseOwnerWorksTicket -Lease $lease) { $keepReason = 'its owner holds or is queued for a lock naming this ticket' }
                else {
                    $keepReason = switch (Get-LeaseLiveness -Lease $lease -Window $cleanWindow) {
                        'self' { 'this session owns it' }
                        'foreign-live' { 'its owner is live by the shared {0} min window' -f $cleanWindow }
                        # Invoke-LeaseSweep's invariant, which Clean did not carry: 'undetermined'
                        # means WE have no session id, so "mine" and "theirs" cannot be told apart
                        # and dropping would be a guess about which one this is.
                        'undetermined' { 'this session has no identity, so ownership cannot be judged' }
                        default { $null }
                    }
                    if ($null -eq $keepReason) {
                        # S2372 ADR-7: a chat message may only extend a life, never shorten one.
                        # Get-AgentTicketLiveness reads chat solely when the heartbeat and the
                        # transcript are both unreachable, while Get-LeaseQuietMinutes takes the
                        # newest of all three - so a lease the shared verdict calls stale is kept
                        # anyway while any single signal still falls inside the window.
                        $quiet = Get-LeaseQuietMinutes -Lease $lease
                        if ($null -ne $quiet -and $quiet -lt $cleanWindow) {
                            $keepReason = 'its owner produced evidence {0:N1} min ago' -f $quiet
                        }
                    }
                }
            }

            if ($keepReason) {
                $kept += [pscustomobject]@{ id = $id; reason = $keepReason }
                continue
            }
            Remove-SzaFileDoItem -Path $file.FullName -Permanent -NoUndo -IgnoreErrors
            $why = if ($Force) { 'forced' }
                elseif ($null -eq $lease) { 'unreadable' }
                else {
                    $quiet = Get-LeaseQuietMinutes -Lease $lease
                    if ($null -eq $quiet) { 'no live run, no transcript' }
                    else { 'no live run, owner quiet {0:N0} min against a {1} min window' -f $quiet, $cleanWindow }
                }
            $holderSessionId = if ($null -ne $lease) { [string]$lease.sessionId } else { '' }
            $record = New-LeaseDropRecord -TicketId $id -HolderSessionId $holderSessionId
            $dropped += [pscustomobject]@{ id = $id; reason = $why; heldBy = $record.heldBy; mine = $record.mine }
        }

        if ($dropped.Count -gt 0) { Sync-LeaseQueueVisibility }
        if ($Json) {
            [pscustomobject]@{ outcome = 'cleaned'; dropped = @($dropped); kept = @($kept) } | ConvertTo-Json -Depth 4 -Compress
            exit 0
        }
        foreach ($k in $kept) { Write-Host ("  kept    {0}  ({1})" -f $k.id, $k.reason) -ForegroundColor DarkGray }
        foreach ($d in $dropped) {
            Write-Host ("  dropped {0}  ({1})" -f $d.id, $d.reason) -ForegroundColor Yellow
            # S2407: the dropped line used to name neither the owner nor what it was doing, so the
            # operator taking a lease could not see whose work was being taken.
            if (-not $d.mine -and -not [string]::IsNullOrWhiteSpace([string]$d.heldBy)) {
                Write-Host ("          held by session {0}" -f $d.heldBy) -ForegroundColor Yellow
                Write-AgentChatContext -AgentId ([string]$d.heldBy) -Prefix '          chat:'
            }
        }
        if ($dropped.Count -eq 0 -and $kept.Count -eq 0) { Write-Host 'ticket-lease: no leases held.' }
        else { Write-Host ("ticket-lease: {0} dropped, {1} kept." -f $dropped.Count, $kept.Count) -ForegroundColor Cyan }
        exit 0
    }

    'Sweep' {
        $removed = @(Invoke-LeaseSweep)
        # S2407: `removed` keeps its shape - a flat id list existing readers already parse - and
        # `dropped` carries the owner beside each id for anyone who needs to name the victim.
        $removedIds = @($removed | ForEach-Object { [string]$_.id })
        if ($removed.Count -gt 0) { Sync-LeaseQueueVisibility }
        if ($Json) { [pscustomobject]@{ outcome = 'swept'; removed = $removedIds; dropped = @($removed) } | ConvertTo-Json -Depth 4 -Compress }
        elseif ($removed.Count -eq 0) { Write-Host 'ticket-lease: nothing stale.' }
        else {
            Write-Host "ticket-lease: swept $($removed.Count) stale lease(s): $($removedIds -join ', ')" -ForegroundColor Yellow
            Write-LeaseDropNotice -Records $removed
        }
        exit 0
    }
}
