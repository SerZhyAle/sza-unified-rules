#requires -Version 7.0
<#
.SYNOPSIS
    One writer of the contracts catalog at a time (CANONR-0225).

.DESCRIPTION
    Every canon session - attended or an unattended queue pass - shares this checkout, and only a canon session
    writes the catalog (rules/CONTRACTS.md). Two of them amending one contract at once bumped it to the same
    version number in the same minute. This lock serialises them: take it before the "Before <task>" catalog
    snapshot, read the contract's current version only after it is granted, and release it after the closing
    snapshot.

    The lock file is temp/contracts-writer.lock in this checkout - never inside the catalog, whose snapshot
    commit would record it. Its owner is the agent identity of tools/harness/locks/agent-identity.ps1. Every holder
    (including host- and pid- owners) is bounded by -StaleHours, and a dead host-/pid- process frees the lock
    immediately. When the holder is a host- window identity or acquired the lock while holding a ticket lease,
    ticket-lease evidence is also consulted: a released/superseded lease or a quiet host- ticket lease beyond
    -LeaseStaleMinutes (default 45, matching SpecTicket.SessionStaleMinutes) frees the lock. A session-guid holder
    without hostId or lease record falls back to -StaleHours.

.PARAMETER Acquire
    Take the lock for -Ticket. Re-entrant for the same owner.

.PARAMETER Release
    Give the lock back. Only the owner releases; -Force releases whoever holds it (owner use only).

.PARAMETER Status
    Print "free" or the holder line.

.PARAMETER LeaseStaleMinutes
    Inactivity ceiling in minutes for a host- ticket lease (default 45, matching SpecTicket.SessionStaleMinutes).

.NOTES
    Exit codes:
    0 - acquired, released, or status printed.
    2 - bad arguments, or -Release by a session that does not hold the lock.
    4 - another live session holds the lock; the holder is printed. Wait and run -Acquire again.
#>
[CmdletBinding(DefaultParameterSetName = 'Status')]
param(
    [Parameter(ParameterSetName = 'Acquire', Mandatory)][switch]$Acquire,
    [Parameter(ParameterSetName = 'Acquire', Mandatory)][string]$Ticket,
    [Parameter(ParameterSetName = 'Release', Mandatory)][switch]$Release,
    [Parameter(ParameterSetName = 'Release')][switch]$Force,
    [Parameter(ParameterSetName = 'Status')][switch]$Status,
    [double]$StaleHours = 2,
    [double]$LeaseStaleMinutes = 45,
    [string]$LockPath = (Join-Path $PSScriptRoot '..\temp\contracts-writer.lock')
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'harness\locks\agent-identity.ps1')
. (Join-Path $PSScriptRoot 'harness\lib\filedo-cli.ps1')

$LockPath = [IO.Path]::GetFullPath($LockPath)
$me = Get-AgentIdentity

function Read-Holder {
    if (-not (Test-Path -LiteralPath $LockPath)) { return $null }
    try { return (Get-SzaFileDoText -Path $LockPath -PreserveEol | ConvertFrom-Json) } catch { return $null }
}

function ConvertTo-DateTimeOffset {
    param([object]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [DateTimeOffset]) { return $Value }
    if ($Value -is [datetime]) { return [DateTimeOffset]$Value }
    $dto = [DateTimeOffset]::MinValue
    $text = [string]$Value
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    if ([DateTimeOffset]::TryParse($text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$dto)) {
        return $dto
    }
    if ([DateTimeOffset]::TryParse($text, [ref]$dto)) { return $dto }
    return $null
}

function Get-TicketLeaseDir {
    $leaseRoot = (Get-SzaEnv 'TICKET_LEASE_ROOT')
    if ([string]::IsNullOrWhiteSpace($leaseRoot)) { $leaseRoot = (Get-SzaProjectRoot) }
    return (Join-Path $leaseRoot (Get-SzaPath 'leasesDir' -Relative))
}

function Get-TicketLeaseState([string]$TicketId) {
    if ([string]::IsNullOrWhiteSpace($TicketId) -or $TicketId -match '[\\/:*?"<>|]' -or $TicketId -match '\.\.') {
        return [pscustomobject]@{ State = 'Missing'; Lease = $null }
    }
    $path = Join-Path (Get-TicketLeaseDir) "$TicketId.json"
    if (-not (Test-Path -LiteralPath $path)) {
        return [pscustomobject]@{ State = 'Missing'; Lease = $null }
    }
    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        try {
            $obj = Get-SzaFileDoText -Path $path -PreserveEol -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($null -ne $obj) {
                return [pscustomobject]@{ State = 'Present'; Lease = $obj }
            }
        }
        catch {
            if ($attempt -eq 0) { Wait-SzaFileDoDuration -Duration '20ms' }
        }
    }
    return [pscustomobject]@{ State = 'Unreadable'; Lease = $null }
}

function Get-AcquireTicketLease([string]$TicketId, [string]$OwnerId) {
    $state = Get-TicketLeaseState -TicketId $TicketId
    if ($state.State -ne 'Present') { return $null }
    $lease = $state.Lease
    $leaseSession = [string]$lease.sessionId
    if ([string]::IsNullOrWhiteSpace($leaseSession)) { return $null }
    if ($leaseSession -ceq $OwnerId) { return $lease }
    $parts = @(([string]$env:SZA_PASS_LEASE) -split ':', 2)
    if ($parts.Count -eq 2 -and $parts[0] -ceq $TicketId -and $parts[1] -ceq $leaseSession) {
        return $lease
    }
    return $null
}

function Test-HostLeaseQuiet {
    param(
        [Parameter(Mandatory)][object]$Lease,
        [Parameter(Mandatory)][DateTimeOffset]$SinceDto,
        [Parameter(Mandatory)][DateTimeOffset]$NowUtc
    )
    $markMs = if ($Lease.lastSeenAt) { [int64]$Lease.lastSeenAt } elseif ($Lease.claimedAt) { [int64]$Lease.claimedAt } else { 0L }
    $markDto = if ($markMs -gt 0) { [DateTimeOffset]::FromUnixTimeMilliseconds($markMs) } else { $SinceDto }
    if ($SinceDto -gt $markDto) { $markDto = $SinceDto }
    return (($NowUtc - $markDto).TotalMinutes -gt $LeaseStaleMinutes)
}

function Test-HolderStale([object]$Holder) {
    if ($null -eq $Holder -or [string]::IsNullOrWhiteSpace([string]$Holder.owner)) { return $true }
    $sinceDto = ConvertTo-DateTimeOffset $Holder.since
    if ($null -eq $sinceDto) { return $true }
    $nowUtc = [DateTimeOffset]::UtcNow
    if (($nowUtc - $sinceDto).TotalHours -gt $StaleHours) { return $true }
    $sinceLocal = $sinceDto.LocalDateTime
    $owner = [string]$Holder.owner
    if ($owner -match '^(host|pid)-') {
        if (-not (Test-AgentIdentityProcessAlive -Id $owner -NotStartedAfter $sinceLocal)) { return $true }
    }
    else {
        $hostProp = $Holder.PSObject.Properties['hostId']
        $hostId = if ($null -ne $hostProp) { [string]$hostProp.Value } else { '' }
        if ($hostId -match '^(host|pid)-') {
            if (-not (Test-AgentIdentityProcessAlive -Id $hostId -NotStartedAfter $sinceLocal)) { return $true }
        }
    }

    $ticketProp = $Holder.PSObject.Properties['ticket']
    $ticket = if ($null -ne $ticketProp) { [string]$ticketProp.Value } else { '' }
    $leaseSessionProp = $Holder.PSObject.Properties['leaseSession']
    $recordedSession = if ($null -ne $leaseSessionProp) { [string]$leaseSessionProp.Value } else { '' }
    $leaseClaimedProp = $Holder.PSObject.Properties['leaseClaimedAt']
    $recordedClaimedAt = if ($null -ne $leaseClaimedProp -and $null -ne $leaseClaimedProp.Value) { [int64]$leaseClaimedProp.Value } else { 0L }

    $leaseState = Get-TicketLeaseState -TicketId $ticket
    if (-not [string]::IsNullOrWhiteSpace($recordedSession)) {
        if ($leaseState.State -eq 'Missing') { return $true }
        if ($leaseState.State -eq 'Present') {
            $lease = $leaseState.Lease
            if ([string]$lease.sessionId -cne $recordedSession) { return $true }
            if ($recordedClaimedAt -gt 0 -and $lease.claimedAt -and [int64]$lease.claimedAt -ne $recordedClaimedAt) { return $true }
            if ($recordedSession.StartsWith('host-') -and (Test-HostLeaseQuiet -Lease $lease -SinceDto $sinceDto -NowUtc $nowUtc)) { return $true }
        }
        return $false
    }

    if ($leaseState.State -eq 'Present' -and -not [string]::IsNullOrWhiteSpace([string]$leaseState.Lease.sessionId)) {
        $lease = $leaseState.Lease
        $leaseSession = [string]$lease.sessionId
        if ($leaseSession -cne $owner) {
            $leaseClaimedDto = if ($lease.claimedAt) { [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$lease.claimedAt) } else { [DateTimeOffset]::MinValue }
            if ($leaseClaimedDto -gt $sinceDto) { return $true }
        }
        elseif ($owner.StartsWith('host-')) {
            if (Test-HostLeaseQuiet -Lease $lease -SinceDto $sinceDto -NowUtc $nowUtc) { return $true }
        }
    }
    return $false
}

function Format-Holder([object]$Holder) {
    return "held by $($Holder.name) ($($Holder.owner)) for $($Holder.ticket) since $($Holder.since)"
}

$holder = Read-Holder

if ($PSCmdlet.ParameterSetName -eq 'Status') {
    if ($null -eq $holder) { 'free' }
    elseif (Test-HolderStale $holder) { "free (stale: $(Format-Holder $holder))" }
    else { Format-Holder $holder }
    exit 0
}

if ($Release) {
    if ($null -eq $holder) { 'already free'; exit 0 }
    if (-not $Force -and [string]$holder.owner -cne $me.id) {
        Write-Error "not yours to release: $(Format-Holder $holder)" -ErrorAction Continue
        exit 2
    }
    Remove-SzaFileDoItem -Path $LockPath -Permanent -NoUndo
    "released ($($holder.ticket))"
    exit 0
}

# Acquire
if ($null -ne $holder) {
    if (-not (Test-HolderStale $holder)) {
        if ([string]$holder.owner -ceq $me.id) { "already yours: $(Format-Holder $holder)"; exit 0 }
        "busy: $(Format-Holder $holder)"; exit 4
    }
    Remove-SzaFileDoItem -Path $LockPath -Permanent -NoUndo -IgnoreErrors
}

$record = [ordered]@{
    owner  = $me.id
    name   = $me.name
    ticket = $Ticket
    since  = (Get-Date).ToString('o')
}
# A session guid names no process, so the session's host process is recorded beside it (CANONR-0240).
if ([string]$me.id -notmatch '^(host|pid)-') {
    $hostId = Get-AgentHostIdentityId
    if (-not [string]::IsNullOrWhiteSpace($hostId)) { $record.hostId = $hostId }
}
$acquireLease = Get-AcquireTicketLease -TicketId $Ticket -OwnerId ([string]$me.id)
if ($null -ne $acquireLease) {
    $record.leaseSession = [string]$acquireLease.sessionId
    if ($acquireLease.claimedAt) { $record.leaseClaimedAt = [int64]$acquireLease.claimedAt }
}
$record = $record | ConvertTo-Json -Compress

$dir = Split-Path -Parent $LockPath
if (-not (Test-Path -LiteralPath $dir)) { New-SzaFileDoDirectory -Path $dir -Permanent }
try {
    # CreateNew is the atomic step: of two sessions racing past the check above, exactly one creates the file.
    $stream = [IO.File]::Open($LockPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($record)
        $stream.Write($bytes, 0, $bytes.Length)
    }
    finally { $stream.Dispose() }
}
catch [System.IO.IOException] {
    $other = Read-Holder
    if ($null -ne $other) { "busy: $(Format-Holder $other)" } else { 'busy: another session is taking the lock' }
    exit 4
}
"acquired for $Ticket"
exit 0
