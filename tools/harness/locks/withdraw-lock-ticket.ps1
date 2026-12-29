<#
.SYNOPSIS
    Withdraw this session's own place in a lock queue, in one domain or across a whole type.

.DESCRIPTION
    S2098. The queue had operations for taking a place, waiting for it and evicting a ticket whose
    owner is judged gone - but none for "my intent is cancelled". A session that drops a queued
    request (the operator switched it to another ticket, the wait was interrupted, the phase
    collapsed) leaves a ticket that no sweep will ever take: the ticket is not stale, because the
    owning session is alive and its heartbeat keeps refreshing. It is the INTENT that was dropped,
    not the session. Observed 2026-08-27: one such ticket sat at the head of the Code queue with two
    other sessions waiting behind it, and the only way out was deleting the file by hand.

    Boundaries, all three deliberate:
      - Only tickets owned by the CALLING session are removed. Another session's place is never
        touched - clearing someone else's queue position is what clear-agent-lock.ps1 -Force does,
        and that also drops a lock which may belong to a third, actively working session.
        CANONR-1471: subagents of one session share its id, so a place is owned by (session, reason):
        -Reason withdraws that one, and a call without it is refused while the session's tickets name
        two or more reasons.
      - The lock FILE is never read or written. Withdrawing is safe while another session works
        under the lock; releasing a lock is a different event with a different script
        (exit-code-lock.ps1).
      - No session identity in the environment is a refusal, not a quiet zero. Without an identity
        "my ticket" is indistinguishable from anyone else's, and a 0-removed report would read as
        "nothing of mine was queued" when the truth is "nothing could be judged".

.PARAMETER Name
    Which queue to withdraw from: a concrete domain (Build.Phone, Build.Wear, Code.Phone,
    Code.Wear, Code.Scripts) or a bare Build/Code, which withdraws across every domain of that
    type. S2109: a set-level waiter holds one ticket per domain, so withdrawing an abandoned
    multi-domain intent needs the bare name; withdrawing one domain leaves the rest standing.

.EXAMPLE
    pwsh -NoProfile -File scripts/utils/withdraw-lock-ticket.ps1 -Name Code.Scripts

.EXAMPLE
    .\a.ps1 uqc

.NOTES
    Exit codes:
      0 - withdrawal judged: this session's tickets, if any, are gone. Zero removed is a normal
          outcome and still exits 0.
      2 - the name is not an accepted queue.
      3 - no -Reason while the session's tickets name several reasons; nothing was withdrawn.

    There is no ownership-failure code any more (S2408): identity comes from Get-AgentSessionId,
    which ends in the ancestor host process and then in pid-<PID>, so it cannot come back empty.
#>
param(
    [Parameter(Mandatory)][string]$Name,
    [string]$Reason = ''
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\agent-lock.ps1"

# S2109: withdraw only inside the named domains. A bare name withdraws across the whole set,
# which is what a set-level waiter took; a concrete domain leaves this session's places in every
# other domain standing, because abandoning one intent is not abandoning the rest.
try {
    $domains = @(Resolve-AgentLockDomains -Name $Name)
}
catch {
    Write-Error "withdraw-lock-ticket: $($_.Exception.Message)" -ErrorAction Continue
    exit 2
}

# S2408: the shared accessor is never empty - it ends in the ancestor host process and, failing
# that, in pid-<PID> - so the former "no identity in the environment" refusal and its exit 2 are
# now unreachable and were removed rather than left as a lie. What the accessor CANNOT do is make
# a hookless runtime's earlier ticket findable when that ticket was stamped under a different
# identity shape; such a ticket is left to the queue's own staleness sweep.
$sessionId = Get-AgentSessionId

if (-not $Reason) {
    $reasons = @($domains | ForEach-Object { Get-AgentLockQueue -Name $_ } |
        Where-Object { [string]$_.sessionId -eq $sessionId } |
        ForEach-Object { [string]$_.reason } | Sort-Object -Unique)
    if ($reasons.Count -gt 1) {
        Write-Host "withdraw-lock-ticket: this session is queued under $($reasons.Count) reasons - nothing withdrawn (CANONR-1471). Withdraw yours by its reason:" -ForegroundColor Yellow
        foreach ($one in $reasons) {
            Write-Host "    $(Get-SzaInvocation 'locks/withdraw-lock-ticket.ps1') -Name $Name -Reason '$($one -replace "'", "''")'" -ForegroundColor Gray
        }
        exit 3
    }
}

$totalRemoved = 0
foreach ($domain in $domains) {
    $removed = Remove-AgentSessionTickets -Name $domain -SessionId $sessionId -Reason $Reason
    $totalRemoved += $removed
    $remaining = @(Get-AgentLockQueue -Name $domain)

    if ($removed -gt 0) {
        Write-Host "$domain queue: $removed ticket(s) withdrawn for session $sessionId; $($remaining.Count) still waiting." -ForegroundColor Green
    }
    else {
        Write-Host "$domain queue: nothing to withdraw - session $sessionId held no ticket; $($remaining.Count) still waiting." -ForegroundColor Gray
    }

    # Name the next session in line: the point of withdrawing is that someone else moves up, and
    # saying who makes the effect checkable without a second call to the queue inspector.
    if ($removed -gt 0 -and $remaining.Count -gt 0) {
        $head = $remaining[0]
        Write-Host "  Head of the $domain queue is now #$($head.seq) session $($head.sessionId) (reason: '$($head.reason)')." -ForegroundColor Gray
    }
}

exit 0
