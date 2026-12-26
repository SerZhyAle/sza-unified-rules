#requires -Version 7.0
<#
.SYNOPSIS
    Watch the phone-ticket inbox and file what arrives (S0046): the always-on listener.

.DESCRIPTION
    The resident half of S0046. Started at logon by install-inbox-watcher.ps1's scheduled task (plus a
    5-minute repeating one-shot backstop), or by hand: pwsh -NoProfile -File watch-inbox.ps1. One instance per
    machine: a named mutex is taken at start, and a second start says so and exits 3 - claimed packets and the
    event log need one writer.

    On start it re-scans processing/ (crash recovery): a packet whose result.json is already there is finished
    into done/, a claim whose process is gone and whose heartbeat (claim.json: pid, host, startedAt, updatedAt)
    is older than the lease window (45 minutes, the ticket-lease liveness rule) is re-queued to new/, and a live
    claim is left alone. Then it watches new/ with a continuously registered FileSystemWatcher event queue (no events
    are lost while a pass runs) and a 60-second polling fallback (Drive for desktop sync raises no event the watcher
    can trust; the interval mirrors the queue poll), repeating after 2 seconds while a fresh incomplete folder is
    actively landing - a folder with
    a complete manifest.json is claimed atomically (renamed into processing/) and ingested: a valid TICKET
    packet becomes a Draft ticket through spec-draft.ps1 in the named project, in each of projects[] cross-linked,
    or in canon; a refusal lands the packet in failed/ with reason.json, a transient failure is retried with the
    backoff (1, 5, 15 min) and at most three tries. Everything the ingest times and decides is printed, one
    line per packet, and written to the portfolio event log as 'ingest.packet' (EVENTS.md 3.9). Once per pass
    (S0085) a folder in new/ with no manifest.json that nothing in it has written to for 7 days - an upload that
    never finished (INBOX-PACKET section 2.3) - is removed with its attempts sidecar; a folder holding a manifest
    is never touched. An error out of the packet check (a payload another process holds open) is a retry of that
    packet by the backoff above, not the end of the watcher.

    The resident loop also keeps the usage charts current (CANONR-0706): when a pass ended or a ticket changed in
    any registered project, it refreshes reports\pq-usage-charts.html, at most once in 10 minutes.

    -Once is the scheduler's form: drain what is claimable, then exit (the 5-minute repeating trigger of the
    scheduled task covers a resident listener that died). The slug of every capture is derived by spec-draft
    from the owner's text; the ticket is a Draft - whether and when pq RUNS it is S0047, not this watcher.

.PARAMETER Once
    One drain pass, then exit 0 (the scheduled-task form).

.PARAMETER InboxRoot
    The inbox root (INBOX-PACKET section 1): -InboxRoot, else SZA_INBOX_ROOT, else C:\GD\SZA\ticket-inbox.

.PARAMETER PollSeconds
    The watcher/poll interval (60 seconds; Drive for desktop has no push - item CQ of DEVICE-EXCHANGE).

.PARAMETER RefreshProjects
    With -Once too: refresh the phone's projects.json from the registry on start, not only in the resident mode.

.PARAMETER HostOwnedLock
    With -Once only: skip acquiring the single-instance watcher mutex because the host process (PQShell --daemon)
    already owns it for this inbox root.

.PARAMETER FlushUsageCharts
    With -Once only: run the best-effort usage-charts refresh (Invoke-PqUsageFlush -IfChanged) after the ingest pass.

.EXAMPLE
    pwsh -NoProfile -File watch-inbox.ps1            # resident (at logon, via the scheduled task)
    pwsh -NoProfile -File watch-inbox.ps1 -Once       # the 5-minute repeating backstop

.Exit codes
    0 -Once finished (resident mode never returns on its own; Ctrl+C ends it)
    1 an unexpected failure of the watcher itself
    2 a bad invocation (a bad inbox root)
    3 another watcher holds this inbox
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [switch]$Once,
    [string]$InboxRoot = '',
    [int]$PollSeconds = 60,
    [int]$StaleMinutes = 0,
    [int]$RetryCeiling = 0,
    [long]$MaxPacketBytes = 0,
    [int]$MaxFiles = 0,
    [string]$SpecDraft = '',
    [switch]$RefreshProjects,
    [switch]$HostOwnedLock,
    [switch]$FlushUsageCharts,
    [switch]$NoRecover,
    [switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib\inbox-ingest.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }

try { $root = Resolve-InboxSpoolRoot $InboxRoot }
catch {
    [Console]::Error.WriteLine("watch-inbox: $($_.Exception.Message)")
    exit 2
}
if ($PollSeconds -lt 5) { $PollSeconds = 5 }
if ($HostOwnedLock -and -not $Once) {
    [Console]::Error.WriteLine('watch-inbox: -HostOwnedLock requires -Once')
    exit 2
}

$sw = [Diagnostics.Stopwatch]::StartNew()
Write-Host "watch-inbox: watching $root$(if ($Once) { ' (one pass)' } else { ' (resident)' }), started $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"

# ---- the single-instance lock: one watcher per machine and inbox root, whatever started it. A mutex abandoned
# by a watcher that died is acquired by this start (the catch below) - the recovery re-scan then repairs what it
# left. The name is derived from the root, so a watcher of a scratch root under test is a different instance.
# With -Once -HostOwnedLock the caller (PQShell --daemon) already holds the same mutex on its dedicated thread.
$watcherLock = $null
$held = $false
if (-not $HostOwnedLock) {
    $watcherLock = [Threading.Mutex]::new($false, (Get-InboxWatcherLockName -Root $root))
    try {
        try { $held = $watcherLock.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $held = $true }
    }
    catch {
        [Console]::Error.WriteLine("watch-inbox: the single-instance lock could not be taken: $($_.Exception.Message)")
        exit 1
    }
    if (-not $held) {
        [Console]::Error.WriteLine('watch-inbox: another watcher holds this inbox; nothing started (exit 3)')
        exit 3
    }
}

# ---- startup: the spool, the log, the crash recovery ----
$null = Initialize-InboxSpool $root
$log = Open-PqLog -Writer imp
try {
    if (-not $NoRecover) {
        $recovery = Invoke-InboxRecovery -Root $root -StaleMinutes $(if ($StaleMinutes -gt 0) { $StaleMinutes } else { 45 })
        foreach ($id in @($recovery.completed)) { Write-Host "watch-inbox: finished $id - result.json was already there (crash between result and move); done/" }
        foreach ($id in @($recovery.requeued)) { Write-Host "watch-inbox: re-queued $id - the claim was stale; new/" }
        foreach ($item in @($recovery.dedupedDetails)) {
            Write-InboxIngestEvent -Log $log -Outcome 'deduped' -PacketId $item.packetId -Reason 'DuplicateProcessingCopy'
            Write-Host "watch-inbox: dropped identical duplicate $($item.packetId) in processing/ (matches $($item.stage)/)"
        }
        foreach ($id in @($recovery.left)) { Write-Host "watch-inbox: left $id in processing/" }
    }
    if (-not $Once -or $RefreshProjects) {
        # projects.json stays current (INBOX-PACKET section 3): a phone with a stale list falls back to free
        # text, which loses the project - a silent funnel to canon. Best effort, never fatal.
        try {
            $publish = Join-Path $PSScriptRoot 'publish-projects.ps1'
            if (Test-SzaFileDoPath -Path $publish -PathType Leaf -DotNet) {
                $selfProc = Get-SzaFileDoProcesses -ProcessId $PID | Select-Object -First 1
                $selfExe = if ($selfProc -and $selfProc.Path) { [string]$selfProc.Path } else { (Get-Process -Id $PID).Path }
                $null = & $selfExe -NoProfile -File $publish -InboxRoot $root 2>&1
            }
        }
        catch { Write-Host "watch-inbox: projects.json refresh failed (the phone falls back to free text): $($_.Exception.Message)" }
    }

    # ---- the ingest pass: claim everything claimable, decide each packet, print and log it ----
    function Invoke-WatchInboxPass {
        $decided = 0
        if (-not $NoRecover) {
            $recovery = Invoke-InboxRecovery -Root $root -StaleMinutes $(if ($StaleMinutes -gt 0) { $StaleMinutes } else { 45 })
            foreach ($id in @($recovery.completed)) { Write-Host "watch-inbox: recovered decision for $id" }
            foreach ($id in @($recovery.requeued)) { Write-Host "watch-inbox: re-queued stale claim $id" }
            foreach ($item in @($recovery.dedupedDetails)) {
                Write-InboxIngestEvent -Log $log -Outcome 'deduped' -PacketId $item.packetId -Reason 'DuplicateProcessingCopy'
                Write-Host "watch-inbox: dropped identical duplicate $($item.packetId) in processing/ (matches $($item.stage)/)"
            }
        }
        # S0085, once per pass: an upload that never finished (no manifest.json, nothing written for 7 days) goes.
        $collected = Remove-InboxIncompletePackets -Root $root
        foreach ($g in @($collected.removed)) { Write-Host "watch-inbox: removed incomplete packet $($g.packetId) - no manifest.json and idle for $($g.age); the upload never finished" }
        foreach ($g in @($collected.failed)) { Write-Host "watch-inbox: could not remove an incomplete packet$(if ($g.packetId) { " $($g.packetId)" }) - $($g.message)" }
        $lastNew = @()
        while ($true) {
            $lastNew = @(Get-InboxNewPackets -Root $root)
            $pending = @($lastNew | Where-Object { $_.manifestReady -and $_.retryReady })
            $claimed = 0
            foreach ($p in $pending) {
                $claim = Claim-InboxPacket -Root $root -PacketId $p.packetId -Attempts $p.attempts
                if (-not $claim.ok) { Write-Host "watch-inbox: the claim of $($p.packetId) was refused - $($claim.error)"; continue }
                Write-Host "watch-inbox: claimed $($p.packetId)$(if ($p.attempts -gt 0) { " (retry $($p.attempts))" } else { '' })"
                Write-InboxIngestEvent -Log $log -Outcome 'accepted' -PacketId $p.packetId
                $claimed++
                $decided++
                Update-InboxClaim -Root $root -PacketId $p.packetId
                $r = Invoke-InboxIngestPacket -Root $root -PacketPath $claim.path -SpecDraft $SpecDraft -Log $log `
                    -MaxPacketBytes $(if ($MaxPacketBytes -gt 0) { $MaxPacketBytes } else { 209715200 }) `
                    -MaxFiles $(if ($MaxFiles -gt 0) { $MaxFiles } else { 50 }) `
                    -RetryCeiling $(if ($RetryCeiling -gt 0) { $RetryCeiling } else { 3 }) `
                    -CaptureTimeoutSeconds 300
                Update-InboxClaim -Root $root -PacketId $p.packetId
                switch ($r.outcome) {
                    'processed' { Write-Host "watch-inbox: ingested $($p.packetId) -> $(@($r.tickets) -join ', ') (verdict $($r.verdict))" }
                    'requeued' { Write-Host "watch-inbox: re-queued $($p.packetId) (attempt $($r.attempts)) - $($r.detail)" }
                    'already' {
                        # Our own claim of a packet already decided (done/ or failed/ holds the same id): the
                        # decided copy is the audit trail, the duplicate claim goes.
                        $null = Remove-InboxDuplicateClaim -Root $root -PacketId $p.packetId
                        Write-Host "watch-inbox: $($p.packetId) is already processed; the duplicate claim was removed"
                    }
                    default { Write-Host "watch-inbox: failed $($p.packetId) - $($r.reason): $($r.detail)" }
                }
            }
            if ($claimed -eq 0) { break }
        }
        return @{ decided = $decided; remaining = $lastNew }
    }

    if ($Once) {
        $null = Invoke-WatchInboxPass
        if ($FlushUsageCharts) {
            try {
                $charts = Invoke-PqUsageFlush -Root (Get-PqRoot) -IfChanged
                if (-not $charts.ok) { Write-Host "watch-inbox: usage charts not refreshed ($($charts.reason))" }
            }
            catch { Write-Host "watch-inbox: usage charts not refreshed ($($_.Exception.Message))" }
        }
        Write-Host ("watch-inbox: one pass done in {0:N0} ms -> {1}" -f $sw.ElapsedMilliseconds, $root)
        exit 0
    }

    # ---- the resident loop: continuous FileSystemWatcher event queue (no lost events during a pass), 2 s
    # recheck while a fresh incomplete folder is landing, and the 60 s fallback poll for Drive ----
    $newDir = Join-Path $root 'new'
    $fsWatcher = [IO.FileSystemWatcher]::new($newDir)
    $fsWatcher.IncludeSubdirectories = $true
    $fsWatcher.InternalBufferSize = 65536
    $fsWatcher.NotifyFilter = [IO.NotifyFilters]::DirectoryName -bor [IO.NotifyFilters]::FileName -bor [IO.NotifyFilters]::LastWrite
    $watchPrefix = "SzaInboxWatch_${PID}_" + [guid]::NewGuid().ToString('N').Substring(0, 8)
    try {
        foreach ($eventName in @('Created', 'Changed', 'Renamed', 'Error')) {
            $null = Register-ObjectEvent -InputObject $fsWatcher -EventName $eventName -SourceIdentifier "$watchPrefix.$eventName"
        }
        $fsWatcher.EnableRaisingEvents = $true
        Write-Host "watch-inbox: listening on $newDir (poll ${PollSeconds}s)"
        $chartsDue = [DateTime]::MinValue
        while ($true) {
            # Barrier before scan: clear already-queued events so only arrivals during or after the pass wake the next wait.
            $null = Get-Event -SourceIdentifier "$watchPrefix.*" -ErrorAction SilentlyContinue | Remove-Event -ErrorAction SilentlyContinue
            $pass = Invoke-WatchInboxPass
            if ([DateTime]::UtcNow -ge $chartsDue) {
                try {
                    $charts = Invoke-PqUsageFlush -Root (Get-PqRoot) -IfChanged
                    if ($charts.ran) { $chartsDue = [DateTime]::UtcNow.AddMinutes(10) }
                    if (-not $charts.ok) { Write-Host "watch-inbox: usage charts not refreshed ($($charts.reason))" }
                }
                catch { Write-Host "watch-inbox: usage charts not refreshed ($($_.Exception.Message))" }
            }
            $waitSeconds = Get-InboxResidentWaitSeconds -Packets $pass.remaining -PollSeconds $PollSeconds
            if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient }
            $ev = Wait-Event -SourceIdentifier "$watchPrefix.*" -Timeout $waitSeconds
            if ($null -ne $ev) {
                $null = Remove-Event -EventIdentifier $ev.EventIdentifier -ErrorAction SilentlyContinue
                Start-Sleep -Milliseconds 150
            }
        }
    }
    finally {
        try { $fsWatcher.EnableRaisingEvents = $false } catch { }
        Get-EventSubscriber | Where-Object { $_.SourceIdentifier -like "$watchPrefix.*" } | Unregister-Event -Force -ErrorAction SilentlyContinue
        Get-Event -SourceIdentifier "$watchPrefix.*" -ErrorAction SilentlyContinue | Remove-Event -ErrorAction SilentlyContinue
        $fsWatcher.Dispose()
    }
}
catch {
    $after = $sw.Elapsed.TotalSeconds.ToString('0.0')
    [Console]::Error.WriteLine("watch-inbox: failed after ${after}s: $($_.Exception.Message)")
    exit 1
}
finally {
    try { if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') { Close-SzaFileDoMcpClient } } catch { }
    try { if ($null -ne $log) { $null = Close-PqLog -Log $log } } catch { }
    if ($null -ne $watcherLock) {
        try { if ($held -and -not $watcherLock.SafeWaitHandle.IsClosed) { $watcherLock.ReleaseMutex() } } catch { }
        $watcherLock.Dispose()
    }
}
