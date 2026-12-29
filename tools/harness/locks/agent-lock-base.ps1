# What the agent chat store needs of the lock library, without its 2,600 lines (CANONR-1207): the timings table and the
# session id of the calling agent. Dot-sourced by agent-lock.ps1, and alone by spec_catalog/update.ps1 before
# chat/agent-chat-store.ps1. Sets $Script:AgentLockTimings and may set $env:CLAUDE_CODE_SESSION_ID; defines nothing else.

# Codex exposes the same stable turn identity under a different environment name. Normalise it
# once for existing lock and spec scripts, whose child processes inherit this environment.
if ([string]::IsNullOrWhiteSpace($env:CLAUDE_CODE_SESSION_ID) -and
    -not [string]::IsNullOrWhiteSpace($env:CODEX_SESSION_ID)) {
    $env:CLAUDE_CODE_SESSION_ID = $env:CODEX_SESSION_ID
}

# Per-resource timings (S1432). Build keeps the pre-existing ceilings: a real build legitimately
# runs 10-25+ minutes, and a session waiting on one writes nothing to its transcript meanwhile.
# Code is deliberately shorter - an edit is a short burst of writes, not a long-running process,
# so a code ticket that has sat for 20 minutes is far more likely abandoned than working.
#
# S2098: TicketCeilingMinutes is declared for Build and Code below but read by NO queue consumer -
# only ticket-lease.ps1 and device-lease.ps1 apply the field. Queue eviction
# (Remove-StaleAgentLockTickets) judges the OWNER, never the ticket's age. That is deliberate, not
# an oversight: a legitimate wait behind one long build, or behind several queued builds, outlasts
# both numbers, so applying them would evict a session waiting exactly as the contract demands.
# The remedy for a ticket whose owner is alive but whose intent was dropped is therefore explicit,
# not a timer - scripts/utils/withdraw-lock-ticket.ps1. Do not wire these two values into the
# queue sweep without redoing that reasoning; an unannounced non-application reads as a working
# safety net, which is how the 2026-08-27 stall went unlooked-for.
#
# S2109: each concrete domain carries its own record, inheriting the values of its bare type
# unchanged - strategic section 5.1 pillar A makes ownership, eviction and head-of-queue
# reservation properties of the mechanism, not of the domain, and every one of those rules is
# read out of this table alone. A domain with different numbers would be a second policy.
#
# S2582: StallMinutes is the age at which a HELD lock with a queue behind it becomes worth a
# warning, and it is a separate number from LockStaleMinutes because the two answer different
# questions. For a code domain they coincide at 10 - one below its SessionStaleMinutes of 15, so
# the warning arrives before the lock is even reclaimable, which is S2413's whole point and stays
# bit-identical here. For a build domain LockStaleMinutes is an hour of wall clock, the outer
# bound on a legitimately long build, and warning at that age arrives after the damage: measured
# 2026-09-05, thirteen sessions had queued behind one hung holder by minute 51. The 25 is the
# threshold the external reaper already runs on, raised there from 12 because engine startup plus
# a cold configuration phase routinely exceeds 12 and the signal must not fire on those.
# Lease-shaped records keep 0 alongside their LockStaleMinutes: no lock file, no queue, nothing
# to stall.
#
# CANONR-0516: EditDrainSeconds (Build only) bounds how long a starting build waits for another
# session's edit over what it compiles (Wait-AgentBuildEditDrain). 120 s sits above the measured
# 95 s median edit hold; <prefix>_BUILD_EDIT_DRAIN_SECONDS overrides it, 0 = warn only.
$Script:AgentLockTimings = @{
    Build = [pscustomobject]@{
        LockStaleMinutes    = 60
        TicketCeilingMinutes = 60
        ReservationMinutes   = 5
        SessionStaleMinutes  = 45
        StallMinutes         = 25
        EditDrainSeconds     = 120
    }
    'Build.Phone' = [pscustomobject]@{
        LockStaleMinutes    = 60
        TicketCeilingMinutes = 60
        ReservationMinutes   = 5
        SessionStaleMinutes  = 45
        StallMinutes         = 25
        EditDrainSeconds     = 120
    }
    'Build.Wear' = [pscustomobject]@{
        LockStaleMinutes    = 60
        TicketCeilingMinutes = 60
        ReservationMinutes   = 5
        SessionStaleMinutes  = 45
        StallMinutes         = 25
        EditDrainSeconds     = 120
    }
    Code  = [pscustomobject]@{
        LockStaleMinutes    = 10
        TicketCeilingMinutes = 20
        ReservationMinutes   = 1
        SessionStaleMinutes  = 15
        StallMinutes         = 10
    }
    'Code.Phone' = [pscustomobject]@{
        LockStaleMinutes    = 10
        TicketCeilingMinutes = 20
        ReservationMinutes   = 1
        SessionStaleMinutes  = 15
        StallMinutes         = 10
    }
    'Code.Wear' = [pscustomobject]@{
        LockStaleMinutes    = 10
        TicketCeilingMinutes = 20
        ReservationMinutes   = 1
        SessionStaleMinutes  = 15
        StallMinutes         = 10
    }
    'Code.Scripts' = [pscustomobject]@{
        LockStaleMinutes    = 10
        TicketCeilingMinutes = 20
        ReservationMinutes   = 1
        SessionStaleMinutes  = 15
        StallMinutes         = 10
    }
    # S1437: a spec-ticket lease has no lock file and no queue, so LockStaleMinutes and
    # ReservationMinutes do not apply and stay 0. SessionStaleMinutes matches the round-state
    # window rather than Code's, because a lease spans a whole ticket - research, spec, edits,
    # a release-scale build - and a session waiting on one writes nothing for tens of minutes.
    # Expiring it on Code's 15 would hand a working session's ticket to a sibling mid-edit.
    SpecTicket = [pscustomobject]@{
        LockStaleMinutes    = 0
        TicketCeilingMinutes = 480
        ReservationMinutes   = 0
        SessionStaleMinutes  = 45
        StallMinutes         = 0
    }
    # S1926: a device lease has the same shape as a spec-ticket lease - no lock file, no queue -
    # so LockStaleMinutes and ReservationMinutes stay 0 for the same reason.
    #
    # SessionStaleMinutes matches SpecTicket rather than Code: a session driving a device scenario
    # spends long stretches building and installing an APK without writing anything, and Code's
    # 15-minute window would evict it mid-install and hand its device to a sibling.
    #
    # TicketCeilingMinutes is far shorter than SpecTicket's 480 because the resource is held for a
    # scenario, not for a ticket's whole life - research, spec writing and gates need no device, so
    # a lease still standing after two hours is an abandoned one, not a slow one.
    Device = [pscustomobject]@{
        LockStaleMinutes    = 0
        TicketCeilingMinutes = 120
        ReservationMinutes   = 0
        SessionStaleMinutes  = 45
        StallMinutes         = 0
    }
}

# Lightweight fallback for callers that dot-source agent-lock-base.ps1 without the full lock library.
# agent-lock.ps1 overrides this with its profile-domain table lookup when loaded.
if (-not (Test-Path -LiteralPath 'Function:\Get-AgentLockTimings')) {
    function Get-AgentLockTimings {
        param([Parameter(Mandatory)][string]$Name)
        if ($Script:AgentLockTimings.ContainsKey($Name)) { return $Script:AgentLockTimings[$Name] }
        throw "Unknown coordination resource name '$Name'."
    }
}
