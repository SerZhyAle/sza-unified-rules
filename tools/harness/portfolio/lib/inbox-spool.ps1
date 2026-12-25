#requires -Version 7.0
# The phone-ticket inbox spool (S0046): the new/processing/done/failed layout under the inbox root, the atomic
# claim, the crash-recovery re-queue and the processed marking of INBOX-PACKET.md sections 1 and 5.
#
# Dot-source this file; it sets $script:InboxClaimStaleMinutes, $script:InboxRetryCeiling,
# $script:InboxRetryBackoffSeconds, $script:InboxSpoolAgeThresholdSeconds, $script:InboxIncompleteMaxAgeSeconds,
# $script:InboxSyncGraceSeconds and $script:InboxStages; it sets no preference and prints nothing. The packet
# itself is validated by lib/inbox-packet.ps1, which this file loads; the claim waits for a complete manifest.json
# and declared safe files[] payloads (up to the sync grace window), the full validation is the ingest's first step
# and a refusal lands the packet in failed/ without ingesting a byte.
#
# Named folders and files the moment a packet spends in the spool:
#
#   new\<packetId>\                  waiting (the phone writes only folders here)
#   new\<packetId>.attempts.json     a PC-side retry record (a re-queued packet: attempts, nextRetryAtEpochMs, lastError)
#   processing\<packetId>\           claimed by the rename below
#   processing\<packetId>.claim.json  the heartbeat of the claim: pid, host, startedAt, updatedAt, attempts
#   processing\<packetId>.attempts.json   the attempts record travels with the folder
#   done\<packetId>\                 processed; result.json beside the manifest (INBOX-PACKET section 5)
#   failed\<packetId>\               refused; reason.json beside the manifest
#
# claim.json and the attempts record live NEXT TO the packet folder, never inside it: a packet folder that holds a
# file files[] does not list is refused as UnexpectedFile (INBOX-PACKET section 4), so the spool's own bookkeeping
# must stay out of the phone's packet. result.json and reason.json ARE inside the folder, but only ever beside the
# manifest in done/ or failed/, where the reader tolerates them (section 4).
#
#   Resolve-InboxSpoolRoot [-Root <path>]  the inbox root: -Root, else SZA_INBOX_ROOT, else C:\GD\SZA\ticket-inbox
#                                         (INBOX-PACKET section 1). Absolute; a relative value throws
#                                         'InboxRootInvalid: <value>'; it creates nothing.
#   Initialize-InboxSpool -Root <path>     the four stage folders, idempotent; returns the root.
#   Get-InboxStagePath -Root -Stage <name> one stage folder; an unknown stage throws 'InboxStageUnknown: <stage>'.
#   Get-InboxClaimPath / Get-InboxAttemptsPath -StageDir -PacketId
#                                         the sidecar names of the claim and the attempts record.
#   Get-InboxNewPackets -Root             the packet folders in new/: @{ packetId; stage; path; manifestReady;
#                                         attempts; lastError; retryReady; ageSeconds; age }, oldest first.
#                                         A missing manifest or unsynced declared payload waits (up to the sync
#                                         grace window for payloads, or until Remove-InboxIncompletePackets collects
#                                         manifest-less folders); an invalid manifest is claimed after one minute.
#   Get-InboxResidentWaitSeconds -Packets -PollSeconds [-IncompletePollSeconds] [-FreshSeconds]
#                                         resident wait timeout (CANONR-0407): 2 s while a fresh (< 60 s)
#                                         incomplete packet sits in new/, else PollSeconds (60 s Drive guarantee).
#   Remove-InboxIncompletePackets -Root [-MaxAgeSeconds] -> @{ removed; failed }
#                                         S0085, once per watcher pass: removes a new\ folder with no manifest.json
#                                         that nothing in it has written to for 7 days, with its attempts sidecar.
#                                         A folder with a manifest.json is never touched; never throws.
#   Read-InboxAttempts / Write-InboxAttempts -Path [-Attempts]
#                                         the sidecar record: @{ attempts; nextRetryAtEpochMs; lastError }.
#                                         Unreadable is $null; a failed write throws so a retry cannot lose its count.
#   Claim-InboxPacket -Root -PacketId [-Attempts] -> @{ ok; path; claim; error; message }
#                                         the atomic claim: rename new\<id> to processing\<id>, then the claim
#                                         sidecar beside it. The rename is the claim: two claimants cannot both
#                                         win it (a rename that finds the target taken is a lost claim, not an
#                                         error). Never claimed: ManifestIncomplete, ClaimLost, ClaimMoveFailed.
#   Read-InboxClaim -Root -PacketId ->    the claim record, $null when none reads.
#   Release-InboxClaimOwner -Root -PacketId  the claiming process gave up on the packet (a retry that could not
#                                         move the folder back): pid 0 and a fresh heartbeat, so only the stale
#                                         window - not the watcher's own lifetime - keeps the claim live. Best-effort.
#   Update-InboxClaim -Root -PacketId    the heartbeat: claim.json's updatedAt refreshed; best-effort, never thrown.
#   Test-InboxClaimLiveness -Claim [-StaleMinutes] -> live|stale
#                                         the lease rule already used for tickets (locks/agent-lock.ps1
#                                         SpecTicket): a claim of a process that still runs on this host is live,
#                                         and any other claim is live while its updatedAt falls inside the stale
#                                         window (45 minutes, the shared SessionStaleMinutes); older is stale.
#                                         $null (no claim.json read) is stale.
#   Invoke-InboxRecovery -Root [-StaleMinutes] -> @{ completed; requeued; deduped; dedupedDetails; left }
#                                         the start-of-listener re-scan of processing/: a claim whose result.json
#                                         exists is finished (moved to done/ - the crash fell between the result
#                                         write and the move, or dropped if an identical copy already exists in
#                                         done/); a live claim is left alone (its process may still be working); a
#                                         stale claim is re-queued to new/ (claim sidecar removed, attempts kept),
#                                         or dropped if an identical copy already sits in done/ or failed/.
#   Test-InboxPacketFoldersIdentical -Left -Right [-IgnoreRightDecisionFiles] -> [bool]
#                                         strict recursive subdir, file-set and SHA-256 byte equality between two
#                                         packet folders (fail-safe $false on any missing dir, empty set or I/O
#                                         error); -IgnoreRightDecisionFiles ignores top-level result.json /
#                                         reason.json in Right only when absent in Left.
#   Test-InboxProcessedPacket -Root -PacketId -> $true when done\<id> or failed\<id> exists: the idempotency line
#                                         no packet ever crosses twice.
#   Complete-InboxPacket -Root -PacketId -Result  writes result.json beside the manifest (2-space JSON, LF, a final
#                                         newline, UTF-8 no BOM) and moves processing\<id> to done\<id>.
#                                         -> @{ ok; path; error; message }
#   Fail-InboxPacket -Root -PacketId -Error -Detail writes reason.json ({ error, detail }) and moves to failed\<id>.
#                                         -> @{ ok; path; error; message }
#   Requeue-InboxPacket -Root -PacketId -LastError [-RetryCeiling] [-BackoffSeconds <int[]>]
#                                         a retryable capture failure: attempts+1 with the backoff (1, 5, 15 min),
#                                         -> @{ outcome = requeued|ceiling|error; attempts; nextRetryAtEpochMs };
#                                         requeued is back in new/ with the wait, ceiling leaves the packet in
#                                         processing/ for the caller to Fail-InboxPacket.
#   Get-InboxSpoolAge -Root [-ThresholdSeconds] -> @{ present; waiting; processing; stale; oldestPacketId;
#                                         oldestAgeSeconds; oldestAge; oldestStage; packets; duplicates;
#                                         unprocessedWaiting; unprocessedProcessing; unprocessedStale;
#                                         unprocessedOldestPacketId; unprocessedOldestAgeSeconds;
#                                         unprocessedOldestAge; unprocessedOldestStage } - what pq status/problems
#                                         surface (S0025's precedent): packets sitting in new/ or processing/ past
#                                         the threshold, separating processing/ duplicates from unprocessed packets.
#                                         present is $false when the root does not exist (nothing prints).
#   Format-InboxSpoolStatusLines / Format-InboxSpoolProblemLines -Spool [-ThresholdSeconds]
#                                         format status and problem lines for unprocessed packets and duplicates.

. (Join-Path $PSScriptRoot 'inbox-packet.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

# The name of the single-instance lock of a watcher: one machine, one watcher PER INBOX ROOT (a scratch root
# under test is not the same inbox as the real one). The name is opaque on purpose - a mutex of a path with
# drive letters and separators is fragile, a hash is not.
function Get-InboxWatcherLockName {
    param([Parameter(Mandatory)][string]$Root)
    $hash = [BitConverter]::ToString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Root.ToUpperInvariant()))).Replace('-', '').Substring(0, 16)
    return "Global\SZA-inbox-watcher-$hash"
}

# The stale window of a claim: the shared ticket-lease liveness (locks/agent-lock.ps1 SpecTicket
# SessionStaleMinutes, 45) - the plan names it "the liveness rule already used for leases".
$script:InboxClaimStaleMinutes = 45
# The default retry ceiling and backoff of an ingest (plan 3.2 open question 5): three tries, 1, 5, 15 minutes.
$script:InboxRetryCeiling = 3
$script:InboxRetryBackoffSeconds = [int[]]@(60, 300, 900)
# How long an unprocessed packet may sit in new/ or processing/ before pq status/problems names it.
$script:InboxSpoolAgeThresholdSeconds = 900
# How long a packet folder with no manifest.json may sit idle in new/ before the PC removes it (S0085; INBOX-PACKET
# section 2.3, DEVICE-EXCHANGE item FD): 7 days.
$script:InboxIncompleteMaxAgeSeconds = 604800
# How long a packet whose manifest.json parses waits in new/ for Drive for desktop to finish mirroring its
# declared files[] payload entries before being claimed (CANONR-0301): 5 minutes since the newest write/creation.
$script:InboxSyncGraceSeconds = 300
$script:InboxStages = [string[]]@('new', 'processing', 'done', 'failed')

function Resolve-InboxSpoolRoot {
    param([string]$Root)
    $value = $Root
    if ([string]::IsNullOrWhiteSpace($value)) { $value = $env:SZA_INBOX_ROOT }
    if ([string]::IsNullOrWhiteSpace($value)) { $value = 'C:\GD\SZA\ticket-inbox' }
    if (-not [IO.Path]::IsPathFullyQualified($value)) { throw "InboxRootInvalid: $value" }
    return [IO.Path]::GetFullPath($value).TrimEnd('\', '/')
}

function Initialize-InboxSpool {
    param([Parameter(Mandatory)][string]$Root)
    foreach ($stage in $script:InboxStages) {
        $dir = Join-Path $Root $stage
        if (-not [IO.Directory]::Exists($dir)) { New-SzaFileDoDirectory -Path $dir -Permanent } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
    }
    return $Root
}

function Get-InboxStagePath {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Stage
    )
    if ($Stage -cnotin $script:InboxStages) { throw "InboxStageUnknown: $Stage" }
    return (Join-Path $Root $Stage)
}

function Get-InboxClaimPath {
    param([Parameter(Mandatory)][string]$StageDir, [Parameter(Mandatory)][string]$PacketId)
    return (Join-Path $StageDir "$PacketId.claim.json")
}

function Get-InboxAttemptsPath {
    param([Parameter(Mandatory)][string]$StageDir, [Parameter(Mandatory)][string]$PacketId)
    return (Join-Path $StageDir "$PacketId.attempts.json")
}

function Read-InboxAttempts {
    param([Parameter(Mandatory)][string]$Path)
    if (-not [IO.File]::Exists($Path)) { return $null } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
    try { return (ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $Path) -DateKind String -NoEnumerate) }
    catch { return $null }
}

function Write-InboxAttempts {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Attempts
    )
    $doc = [ordered]@{
        attempts           = [int]$Attempts.attempts
        nextRetryAtEpochMs = [long]$Attempts.nextRetryAtEpochMs
        lastError          = [string]$Attempts.lastError
    }
    $json = (ConvertTo-Json -InputObject $doc -Depth 4).Replace("`r`n", "`n") + "`n"
    try {
        Set-SzaFileDoText -Path "$Path.tmp" -Content $json -Replace
        Move-SzaFileDoReplace -Source "$Path.tmp" -Destination $Path
    }
    catch {
        if (Test-SzaFileDoPath -Path "$Path.tmp" -PathType Leaf -DotNet) { try { Remove-SzaFileDoItem -Path "$Path.tmp" -Permanent -NoUndo -IgnoreErrors } catch { } }
        throw
    }
}

# How old a packet folder is: the folder's own write time (Drive sync sets it as the packet arrives).
function Get-InboxFolderAgeSeconds([string]$Path) {
    if (-not [IO.Directory]::Exists($Path)) { return $null } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
    return [long][Math]::Max(0, [Math]::Floor(([DateTimeOffset]::Now - [IO.DirectoryInfo]::new($Path).LastWriteTime).TotalSeconds))
}

function ConvertTo-InboxAgeText($Seconds) {
    if ($null -eq $Seconds) { return 'unknown' }
    if ($Seconds -ge 86400) { return '{0}d' -f [Math]::Floor($Seconds / 86400) }
    if ($Seconds -ge 3600) { return '{0}h' -f [Math]::Floor($Seconds / 3600) }
    return '{0}m' -f [Math]::Floor($Seconds / 60)
}

# The packets waiting in new/, complete or not, oldest first. manifestReady: a manifest.json that parses as one
# JSON object and whose declared safe files[] payloads match on disk (or whose sync grace window has elapsed).
function Get-InboxNewPackets {
    param([Parameter(Mandatory)][string]$Root)
    $newDir = Join-Path $Root 'new'
    $packets = [Collections.Generic.List[object]]::new()
    if (-not (Test-SzaFileDoPath -Path $newDir -PathType Container -DotNet)) { return @() }
    foreach ($dir in @(Get-SzaFileDoChildDirectories -Path $newDir -IncludeHidden)) {
        $packetId = Split-Path -Leaf $dir
        $attempts = Read-InboxAttempts -Path (Get-InboxAttemptsPath -StageDir $newDir -PacketId $packetId)
        $nextRetry = $null
        if ($null -ne $attempts -and $null -ne $attempts.nextRetryAtEpochMs) { $nextRetry = [long]$attempts.nextRetryAtEpochMs }
        $retryReady = ($null -eq $nextRetry) -or ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -ge $nextRetry)
        $ageSeconds = Get-InboxFolderAgeSeconds $dir
        $packets.Add([pscustomobject]@{
            packetId      = $packetId
            stage         = 'new'
            path          = $dir
            manifestReady = (Test-InboxPacketManifestReady $dir)
            attempts      = $(if ($null -ne $attempts) { [int]$attempts.attempts } else { 0 })
            lastError     = $(if ($null -ne $attempts) { [string]$attempts.lastError } else { '' })
            retryReady    = $retryReady
            ageSeconds    = $ageSeconds
            age           = (ConvertTo-InboxAgeText $ageSeconds)
        })
    }
    return @($packets | Sort-Object -Property @{ Expression = { $_.ageSeconds ?? [long]::MaxValue } }, packetId)
}

# The newest moment anything in a packet folder was written or created: the folder itself and every entry beneath
# it, creation time included (a file synced with its source's old write time is still new on this disk). A slow
# upload changes file bytes without touching the folder's own time, so the folder's time alone under-reads it.
# Throws on an I/O error: the caller treats a folder it cannot measure as not old.
function Get-InboxPacketNewestWriteUtc([string]$Path) {
    $info = [IO.DirectoryInfo]::new($Path)
    $newest = [DateTime]::MinValue
    foreach ($t in @($info.LastWriteTimeUtc, $info.CreationTimeUtc)) { if ($t -gt $newest) { $newest = $t } }
    foreach ($entry in $info.EnumerateFileSystemInfos('*', [IO.SearchOption]::AllDirectories)) {
        foreach ($t in @($entry.LastWriteTimeUtc, $entry.CreationTimeUtc)) { if ($t -gt $newest) { $newest = $t } }
    }
    return $newest
}

# Next resident wait timeout (CANONR-0407): returns $PollSeconds (60 s Drive guarantee) when idle or when
# remaining incomplete folders are older than $FreshSeconds (so an abandoned 7-day folder never busy-polls),
# and min($IncompletePollSeconds, $PollSeconds) (2 s) while a fresh manifest-less or partial-payload folder
# is actively landing in new/.
function Get-InboxResidentWaitSeconds {
    param(
        [AllowEmptyCollection()]$Packets = @(),
        [int]$PollSeconds = 60,
        [int]$IncompletePollSeconds = 2,
        [int]$FreshSeconds = 60
    )
    if ($PollSeconds -lt 1) { $PollSeconds = 1 }
    if ($IncompletePollSeconds -lt 1) { $IncompletePollSeconds = 1 }
    $shortWait = [Math]::Min($IncompletePollSeconds, $PollSeconds)
    $incomplete = @($Packets | Where-Object { $null -ne $_ -and -not $_.manifestReady })
    if ($incomplete.Count -eq 0) { return $PollSeconds }
    $nowUtc = [DateTime]::UtcNow
    foreach ($p in $incomplete) {
        $dir = [string]$p.path
        if ([string]::IsNullOrWhiteSpace($dir) -or -not [IO.Directory]::Exists($dir)) { continue } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
        try {
            $newestUtc = Get-InboxPacketNewestWriteUtc $dir
            if (($nowUtc - $newestUtc).TotalSeconds -lt $FreshSeconds) { return $shortWait }
        }
        catch {
            return $shortWait
        }
    }
    return $PollSeconds
}

# INBOX-PACKET section 2.3 / DEVICE-EXCHANGE item FD: a packet folder in new/ with no manifest.json that nothing has
# written to for MaxAgeSeconds (7 days) is an upload that never finished; the PC removes it together with its
# <packetId>.attempts.json sidecar. The deletion is one-way, so every doubt keeps the folder:
#   - a folder that holds a manifest.json is never touched, parsable or not (expiry of a packet WITH a manifest is
#     another question; once the manifest is there the packet is the reader's to refuse or ingest);
#   - the age is the newest write or creation time of the folder and of everything in it, not the folder's own time;
#   - a folder that cannot be measured, or whose removal fails, is reported in failed and left (a partial removal
#     refreshes the folder's own time, so a stuck folder waits another full window before the next try);
#   - the manifest is looked for again right before the delete.
# Only new/ is read; processing/, done/ and failed/ are never touched. Never throws: it runs once per watcher pass and
# the watcher must not end over a folder. -> @{ removed = @(@{ packetId; ageSeconds; age }); failed = @(@{ packetId; message }) }
function Remove-InboxIncompletePackets {
    param(
        [Parameter(Mandatory)][string]$Root,
        [long]$MaxAgeSeconds = $script:InboxIncompleteMaxAgeSeconds
    )
    $result = @{ removed = @(); failed = @() }
    $removed = [Collections.Generic.List[object]]::new()
    $failed = [Collections.Generic.List[object]]::new()
    $newDir = Join-Path $Root 'new'
    try {
        if (-not (Test-SzaFileDoPath -Path $newDir -PathType Container -DotNet)) { return $result }
        $manifestName = $script:InboxManifestName
        foreach ($dir in @(Get-SzaFileDoChildDirectories -Path $newDir -IncludeHidden)) {
            $packetId = Split-Path -Leaf $dir
            try {
                $manifest = Join-Path $dir $manifestName
                if ([IO.File]::Exists($manifest) -or [IO.Directory]::Exists($manifest)) { continue } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
                $ageSeconds = [long][Math]::Floor(([DateTime]::UtcNow - (Get-InboxPacketNewestWriteUtc $dir)).TotalSeconds)
                if ($ageSeconds -le $MaxAgeSeconds) { continue }
                if ([IO.File]::Exists($manifest) -or [IO.Directory]::Exists($manifest)) { continue } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
                Remove-SzaFileDoItem -Path $dir -Permanent -NoUndo
                $removed.Add([pscustomobject]@{ packetId = $packetId; ageSeconds = $ageSeconds; age = (ConvertTo-InboxAgeText $ageSeconds) })
                $sidecar = Get-InboxAttemptsPath -StageDir $newDir -PacketId $packetId
                if ([IO.File]::Exists($sidecar)) { # native-guard: loop or per-item read, FileDO costs about 21 ms a call
                    try { Remove-SzaFileDoItem -Path $sidecar -Permanent -NoUndo }
                    catch { $failed.Add([pscustomobject]@{ packetId = $packetId; message = "the folder was removed but $packetId.attempts.json was not: $($_.Exception.Message)" }) }
                }
            }
            catch { $failed.Add([pscustomobject]@{ packetId = $packetId; message = $_.Exception.Message }) }
        }
    }
    catch { $failed.Add([pscustomobject]@{ packetId = ''; message = $_.Exception.Message }) }
    $result.removed = @($removed)
    $result.failed = @($failed)
    return $result
}

function Read-InboxClaim {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$PacketId
    )
    $path = Get-InboxClaimPath -StageDir (Join-Path $Root 'processing') -PacketId $PacketId
    if (-not [IO.File]::Exists($path)) { return $null } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
    try { return (ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $path) -DateKind String -NoEnumerate) }
    catch { return $null }
}

function Write-InboxClaimFile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Claim
    )
    $doc = [ordered]@{
        packetId         = [string]$Claim.packetId
        pid              = [int]$Claim.pid
        host             = [string]$Claim.host
        startedAtEpochMs = [long]$Claim.startedAtEpochMs
        updatedAtEpochMs = [long]$Claim.updatedAtEpochMs
        attempts         = [int]$Claim.attempts
    }
    $json = (ConvertTo-Json -InputObject $doc -Depth 4).Replace("`r`n", "`n") + "`n"
    Set-SzaFileDoText -Path $Path -Content $json -Replace
}

function Update-InboxClaim {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$PacketId
    )
    $claim = Read-InboxClaim -Root $Root -PacketId $PacketId
    if ($null -eq $claim) { return }
    try {
        $claim.updatedAtEpochMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        Write-InboxClaimFile -Path (Get-InboxClaimPath -StageDir (Join-Path $Root 'processing') -PacketId $PacketId) -Claim $claim
    }
    catch { }
}

# A process that gave up on a packet it claimed (a retry that could not move the folder back to new/) lets go of
# the claim's owner: pid 0 is never read as a running process, so only the heartbeat window judges the claim and
# the next recovery pass re-queues it once the window is spent - a resident watcher's own pid would otherwise keep
# the claim live for as long as the watcher runs. Best-effort; $true when the record was rewritten.
function Release-InboxClaimOwner {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$PacketId
    )
    $claim = Read-InboxClaim -Root $Root -PacketId $PacketId
    if ($null -eq $claim) { return $false }
    try {
        $claim.pid = 0
        $claim.updatedAtEpochMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        Write-InboxClaimFile -Path (Get-InboxClaimPath -StageDir (Join-Path $Root 'processing') -PacketId $PacketId) -Claim $claim
        return $true
    }
    catch { return $false }
}

# The claim's liveness: live when its process runs on this host, else live while updatedAt falls inside the stale
# window - the ticket-lease rule (a claim's pid IS the claiming process, unlike a lease's writer pid, so a live
# pid is direct evidence and the window only covers the gap after a crash).
function Test-InboxClaimLiveness {
    param(
        $Claim,
        [int]$StaleMinutes = $script:InboxClaimStaleMinutes
    )
    if ($null -eq $Claim) { return 'stale' }
    $hostName = if ([string]$Claim.host) { [string]$Claim.host } else { $env:COMPUTERNAME }
    if (($hostName -ceq $env:COMPUTERNAME) -and $Claim.pid -is [int] -and $Claim.pid -gt 0) {
        $alive = $false
        try { $alive = (@(Get-SzaFileDoProcesses -ProcessId $Claim.pid).Count -gt 0) } catch { }
        if ($alive) { return 'live' }
    }
    $updatedAt = [long]($Claim.updatedAtEpochMs ?? $Claim.startedAtEpochMs ?? 0)
    $ageMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - $updatedAt
    if ($ageMs -le ([long]$StaleMinutes * 60 * 1000)) { return 'live' }
    return 'stale'
}

# The atomic claim: the rename is the claiming act, the sidecar after it only records who. An attempt count is
# carried onto the claim (the ceiling is judged against it).
function Claim-InboxPacket {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$PacketId,
        [int]$Attempts = 0
    )
    $newDir = Join-Path $Root 'new'
    $processingDir = Join-Path $Root 'processing'
    $source = Join-Path $newDir $PacketId
    if (-not (Test-SzaFileDoPath -Path $source -PathType Container -DotNet)) { return @{ ok = $false; path = $null; claim = $null; error = 'ClaimLost'; message = "no packet '$PacketId' in new/" } }
    if (-not (Test-InboxPacketManifestReady $source)) {
        return @{ ok = $false; path = $null; claim = $null; error = 'ManifestIncomplete'; message = "packet '$PacketId' manifest or declared payload files are not ready" }
    }
    $dest = Join-Path $processingDir $PacketId
    try { [IO.Directory]::Move($source, $dest) } # native-guard: directory claim must fail on an existing folder (filedo:FILEDO-1476)
    catch { return @{ ok = $false; path = $null; claim = $null; error = 'ClaimMoveFailed'; message = $_.Exception.Message } }
    $epoch = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $claim = [pscustomobject]@{
        packetId         = $PacketId
        pid              = $PID
        host             = $env:COMPUTERNAME
        startedAtEpochMs = $epoch
        updatedAtEpochMs = $epoch
        attempts         = $Attempts
    }
    $claimPath = Get-InboxClaimPath -StageDir $processingDir -PacketId $PacketId
    try {
        Write-InboxClaimFile -Path $claimPath -Claim $claim
    }
    catch {
        try { [IO.Directory]::Move($dest, $source) } catch { } # native-guard: claim revert, same nesting trap (filedo:FILEDO-1476)
        return @{ ok = $false; path = $null; claim = $null; error = 'ClaimWriteFailed'; message = $_.Exception.Message }
    }
    $attemptsPath = Get-InboxAttemptsPath -StageDir $newDir -PacketId $PacketId
    if (Test-SzaFileDoPath -Path $attemptsPath -PathType Leaf -DotNet) {
        try { Move-SzaFileDoReplace -Source $attemptsPath -Destination (Get-InboxAttemptsPath -StageDir $processingDir -PacketId $PacketId) }
        catch { }
    }
    return @{ ok = $true; path = $dest; claim = $claim; error = $null; message = $null }
}

# A parsable manifest is ready once every declared safe files[] entry exists on disk with its declared size,
# or after the sync grace window (300 s since the newest write/creation in the folder) has elapsed so Drive for
# desktop can finish mirroring payload files before Claim-InboxPacket moves the folder out of new/.
# Malformed/unsafe manifests are not delayed (Test-InboxPacketFolder refuses them immediately); an unparsable
# manifest keeps its 60 s grace window.
function Test-InboxPacketManifestReady {
    param(
        [Parameter(Mandatory)][string]$PacketPath,
        [int]$SyncGraceSeconds = $script:InboxSyncGraceSeconds
    )
    $path = Join-Path $PacketPath $script:InboxManifestName
    if (-not [IO.File]::Exists($path)) { return $false } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
    $read = Read-InboxPacketManifest -Path $path
    if (-not $read.ok) {
        # Allow a sync in progress one polling interval before refusing a malformed commit marker.
        return ([DateTime]::UtcNow - (Get-SzaFileDoLastWriteTimeUtc -Path $path)).TotalSeconds -ge 60
    }
    $filesNode = Get-InboxMember $read.document 'files'
    if (-not $filesNode.has -or $null -eq $filesNode.value) { return $true }
    $entries = @($filesNode.value)
    if ($entries.Count -eq 0) { return $true }
    $allPresent = $true
    foreach ($entry in $entries) {
        if ($null -eq $entry -or ($entry -isnot [Management.Automation.PSCustomObject] -and $entry -isnot [Collections.IDictionary])) {
            return $true
        }
        $nameNode = Get-InboxMember $entry 'name'
        $sizeNode = Get-InboxMember $entry 'size'
        if ($nameNode.value -isnot [string] -or [string]::IsNullOrEmpty($nameNode.value)) { return $true }
        $safe = Test-InboxPacketFileName $nameNode.value
        if (-not $safe.ok) { return $true }
        if (($sizeNode.value -isnot [long]) -and ($sizeNode.value -isnot [int]) -or [long]$sizeNode.value -lt 0) { return $true }
        if (-not $allPresent) { continue }
        $filePath = Join-Path $PacketPath $nameNode.value
        if (-not [IO.File]::Exists($filePath)) { # native-guard: loop or per-item read, FileDO costs about 21 ms a call
            $allPresent = $false
            continue
        }
        try {
            $info = Get-SzaFileDoFileInfo -Path $filePath
            if ($null -eq $info) {
                $allPresent = $false
                continue
            }
            $length = [long]$info.SizeBytes
        }
        catch {
            $allPresent = $false
            continue
        }
        if ($length -ne [long]$sizeNode.value) {
            $allPresent = $false
        }
    }
    if ($allPresent) { return $true }
    try {
        $newest = Get-InboxPacketNewestWriteUtc $PacketPath
    }
    catch {
        return $false
    }
    return ([DateTime]::UtcNow - $newest).TotalSeconds -ge $SyncGraceSeconds
}

function Get-InboxFolderTree {
    param(
        [Parameter(Mandatory)][string]$Root,
        [string[]]$IgnoreTopLevelFiles = @()
    )
    $dirs = [Collections.Generic.List[string]]::new()
    $files = [Collections.Generic.Dictionary[string, IO.FileInfo]]::new([StringComparer]::OrdinalIgnoreCase)
    $ignoreSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $IgnoreTopLevelFiles) { $null = $ignoreSet.Add($name) }
    $rootInfo = [IO.DirectoryInfo]::new($Root)
    foreach ($entry in $rootInfo.EnumerateFileSystemInfos('*', [IO.SearchOption]::AllDirectories)) {
        $rel = [IO.Path]::GetRelativePath($Root, $entry.FullName).Replace('\', '/')
        if ($entry -is [IO.DirectoryInfo]) {
            $dirs.Add($rel)
        }
        elseif ($entry -is [IO.FileInfo]) {
            if ($ignoreSet.Contains($rel)) { continue }
            $files[$rel] = $entry
        }
    }
    $dirArray = $dirs.ToArray()
    [Array]::Sort($dirArray, [StringComparer]::OrdinalIgnoreCase)
    return @{ dirs = $dirArray; files = $files }
}

function Test-InboxPacketFoldersIdentical {
    param(
        [Parameter(Mandatory)][string]$Left,
        [Parameter(Mandatory)][string]$Right,
        [switch]$IgnoreRightDecisionFiles
    )
    if (-not [IO.Directory]::Exists($Left) -or -not [IO.Directory]::Exists($Right)) { return $false } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
    try {
        if ((Test-SzaFileDoCliOperation 'hash') -and (Test-SzaFileDoCliOperation 'list')) {
            $leftFull = ConvertTo-SzaFileDoFullPath $Left
            $rightFull = ConvertTo-SzaFileDoFullPath $Right
            $getFileDoTree = {
                param([string]$RootFull, [string[]]$IgnoreTopLevel)
                $dRes = Invoke-SzaFileDoJson -Operation 'list' -Arguments @('list', $RootFull, '--type', 'dir', '--full-walk') -AllowExitCodes @(0, 11) -Step 'list-dirs-recurse'
                if (-not $dRes.Ok -or $dRes.ExitCode -ne 0 -or -not $dRes.Json -or -not $dRes.Json.data) {
                    throw 'filedo dir list failed'
                }
                if (($dRes.Json.data.PSObject.Properties['truncated'] -and $dRes.Json.data.truncated) -or
                    ($dRes.Json.data.PSObject.Properties['incomplete'] -and $dRes.Json.data.incomplete) -or
                    ($dRes.Json.PSObject.Properties['numbers'] -and $dRes.Json.numbers.PSObject.Properties['unreadableEntries'] -and [int]$dRes.Json.numbers.unreadableEntries -gt 0)) {
                    throw 'filedo dir list incomplete'
                }
                $dirs = [Collections.Generic.List[string]]::new()
                if ($dRes.Json.data.PSObject.Properties['entries']) {
                    foreach ($entry in @($dRes.Json.data.entries)) {
                        if (-not $entry -or -not $entry.path) { continue }
                        $dirs.Add(([string]$entry.path).Replace('\', '/'))
                    }
                }
                $dirArr = $dirs.ToArray()
                [Array]::Sort($dirArr, [StringComparer]::OrdinalIgnoreCase)

                $hRes = Invoke-SzaFileDoJson -Operation 'hash' -Arguments @('hash', $RootFull) -AllowExitCodes @(0) -Step 'hash-dir'
                if (-not $hRes.Ok -or -not $hRes.Json -or -not $hRes.Json.data) {
                    throw 'filedo hash failed'
                }
                if (($hRes.Json.data.PSObject.Properties['incomplete'] -and $hRes.Json.data.incomplete) -or
                    ($hRes.Json.PSObject.Properties['numbers'] -and $hRes.Json.numbers.PSObject.Properties['unreadableEntries'] -and [int]$hRes.Json.numbers.unreadableEntries -gt 0)) {
                    throw 'filedo hash incomplete'
                }
                $ignoreSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                foreach ($name in $IgnoreTopLevel) { $null = $ignoreSet.Add($name) }
                $files = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
                if ($hRes.Json.data.PSObject.Properties['files']) {
                    foreach ($entry in @($hRes.Json.data.files)) {
                        if (-not $entry -or -not $entry.path -or -not $entry.hash) { continue }
                        $rel = ([string]$entry.path).Replace('\', '/')
                        if ($ignoreSet.Contains($rel)) { continue }
                        $files[$rel] = @{ size = [long]$entry.sizeBytes; hash = ([string]$entry.hash).ToLowerInvariant() }
                    }
                }
                return @{ dirs = $dirArr; files = $files }
            }
            $leftTree = & $getFileDoTree $leftFull @()
            $ignoreRight = @()
            if ($IgnoreRightDecisionFiles) {
                foreach ($decisionFile in @('result.json', 'reason.json')) {
                    if (-not $leftTree.files.ContainsKey($decisionFile)) { $ignoreRight += $decisionFile }
                }
            }
            $rightTree = & $getFileDoTree $rightFull $ignoreRight
            if ($leftTree.dirs.Count -ne $rightTree.dirs.Count) { return $false }
            for ($i = 0; $i -lt $leftTree.dirs.Count; $i++) {
                if ($leftTree.dirs[$i] -cne $rightTree.dirs[$i]) { return $false }
            }
            if ($leftTree.files.Count -eq 0 -or $leftTree.files.Count -ne $rightTree.files.Count) { return $false }
            foreach ($rel in $leftTree.files.Keys) {
                if (-not $rightTree.files.ContainsKey($rel)) { return $false }
                if ($leftTree.files[$rel].size -ne $rightTree.files[$rel].size) { return $false }
                if ($leftTree.files[$rel].hash -cne $rightTree.files[$rel].hash) { return $false }
            }
            return $true
        }
        $leftTree = Get-InboxFolderTree -Root $Left
        $ignoreRight = @()
        if ($IgnoreRightDecisionFiles) {
            foreach ($decisionFile in @('result.json', 'reason.json')) {
                if (-not $leftTree.files.ContainsKey($decisionFile)) { $ignoreRight += $decisionFile }
            }
        }
        $rightTree = Get-InboxFolderTree -Root $Right -IgnoreTopLevelFiles $ignoreRight
        if ($leftTree.dirs.Count -ne $rightTree.dirs.Count) { return $false }
        for ($i = 0; $i -lt $leftTree.dirs.Count; $i++) {
            if ($leftTree.dirs[$i] -cne $rightTree.dirs[$i]) { return $false }
        }
        if ($leftTree.files.Count -eq 0 -or $leftTree.files.Count -ne $rightTree.files.Count) { return $false }
        $leftNames = [string[]]$leftTree.files.Keys
        [Array]::Sort($leftNames, [StringComparer]::OrdinalIgnoreCase)
        # One hash call per tree instead of one stream pair per file.
        $leftHashes = Get-SzaFileDoDirSha256Map -Path $Left
        $rightHashes = Get-SzaFileDoDirSha256Map -Path $Right
        foreach ($rel in $leftNames) {
            if (-not $rightTree.files.ContainsKey($rel)) { return $false }
            $lInfo = $leftTree.files[$rel]
            $rInfo = $rightTree.files[$rel]
            if ($lInfo.Length -ne $rInfo.Length) { return $false }
            $lHash = $leftHashes[$lInfo.FullName]
            if ($null -eq $lHash -or $lHash -cne $rightHashes[$rInfo.FullName]) { return $false }
        }
        return $true
    }
    catch {
        return $false
    }
}

# The startup re-scan of processing/. One action per packet folder: a packet holding result.json/reason.json is
# finished (moved to done/ or failed/, or dropped if an identical copy already exists there); a live claim is
# left alone (the single-instance lock is per listener - a claim of a running process is never second-guessed);
# a stale claim with an identical final copy in done/ or failed/ is dropped, a differing pair is left and
# reported, and otherwise the stale claim goes back to new/ (claim sidecar removed, attempts kept). A packet
# without a claim sidecar counts as stale: the crash fell between the rename and the claim write.
function Invoke-InboxRecovery {
    param(
        [Parameter(Mandatory)][string]$Root,
        [int]$StaleMinutes = $script:InboxClaimStaleMinutes
    )
    $result = @{ completed = @(); requeued = @(); deduped = @(); dedupedDetails = @(); left = @() }
    $processingDir = Join-Path $Root 'processing'
    $newDir = Join-Path $Root 'new'
    if (-not (Test-SzaFileDoPath -Path $processingDir -PathType Container -DotNet)) { return $result }
    foreach ($dir in @(Get-SzaFileDoChildDirectories -Path $processingDir -IncludeHidden)) {
        $packetId = Split-Path -Leaf $dir
        $finalStage = if ([IO.File]::Exists((Join-Path $dir 'result.json'))) { 'done' } elseif ([IO.File]::Exists((Join-Path $dir 'reason.json'))) { 'failed' } else { '' } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
        $existingDone = Join-Path (Join-Path $Root 'done') $packetId
        $existingFailed = Join-Path (Join-Path $Root 'failed') $packetId
        $existingFinalStage = if ([IO.Directory]::Exists($existingDone)) { 'done' } elseif ([IO.Directory]::Exists($existingFailed)) { 'failed' } else { '' } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
        if ($finalStage) {
            $donePath = Join-Path (Join-Path $Root $finalStage) $packetId
            try {
                if ($existingFinalStage) {
                    $existingPath = if ($existingFinalStage -ceq 'done') { $existingDone } else { $existingFailed }
                    if (($existingFinalStage -ceq $finalStage) -and (Test-InboxPacketFoldersIdentical -Left $dir -Right $existingPath)) {
                        Remove-SzaFileDoItem -Path $dir -Permanent -NoUndo
                        foreach ($side in @((Get-InboxClaimPath -StageDir $processingDir -PacketId $packetId), (Get-InboxAttemptsPath -StageDir $processingDir -PacketId $packetId))) {
                            if ([IO.File]::Exists($side)) { try { Remove-SzaFileDoItem -Path $side -Permanent -NoUndo -IgnoreErrors } catch { } } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
                        }
                        $result.deduped += $packetId
                        $result.dedupedDetails += [pscustomobject]@{ packetId = $packetId; stage = $existingFinalStage; duplicatePath = $existingPath }
                    }
                    else {
                        $result.left += "$packetId ($existingFinalStage/ already exists and differs; inspect $dir and $existingPath)"
                    }
                }
                else {
                    [IO.Directory]::Move($dir, $donePath) # native-guard: a folder move must fail on an existing target (filedo:FILEDO-1476)
                    foreach ($side in @((Get-InboxClaimPath -StageDir $processingDir -PacketId $packetId), (Get-InboxAttemptsPath -StageDir $processingDir -PacketId $packetId))) {
                        if ([IO.File]::Exists($side)) { try { Remove-SzaFileDoItem -Path $side -Permanent -NoUndo -IgnoreErrors } catch { } } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
                    }
                    $result.completed += $packetId
                }
            }
            catch { $result.left += "$packetId (decision exists but the move failed: $($_.Exception.Message))" }
            continue
        }
        $claim = Read-InboxClaim -Root $Root -PacketId $packetId
        if ((Test-InboxClaimLiveness -Claim $claim -StaleMinutes $StaleMinutes) -ceq 'live') {
            $result.left += "$packetId (claim live)"
            continue
        }
        if ($existingFinalStage) {
            $existingPath = if ($existingFinalStage -ceq 'done') { $existingDone } else { $existingFailed }
            try {
                if (Test-InboxPacketFoldersIdentical -Left $dir -Right $existingPath -IgnoreRightDecisionFiles) {
                    Remove-SzaFileDoItem -Path $dir -Permanent -NoUndo
                    foreach ($side in @((Get-InboxClaimPath -StageDir $processingDir -PacketId $packetId), (Get-InboxAttemptsPath -StageDir $processingDir -PacketId $packetId))) {
                        if ([IO.File]::Exists($side)) { try { Remove-SzaFileDoItem -Path $side -Permanent -NoUndo -IgnoreErrors } catch { } } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
                    }
                    $result.deduped += $packetId
                    $result.dedupedDetails += [pscustomobject]@{ packetId = $packetId; stage = $existingFinalStage; duplicatePath = $existingPath }
                }
                else {
                    $result.left += "$packetId ($existingFinalStage/ already exists and differs; inspect $dir and $existingPath)"
                }
            }
            catch { $result.left += "$packetId (duplicate recovery failed: $($_.Exception.Message))" }
            continue
        }
        $claimPath = Get-InboxClaimPath -StageDir $processingDir -PacketId $packetId
        $newPath = Join-Path $newDir $packetId
        if ([IO.Directory]::Exists($newPath)) { # native-guard: loop or per-item read, FileDO costs about 21 ms a call
            $result.left += "$packetId (already back in new/)"
            continue
        }
        try {
            [IO.Directory]::Move($dir, $newPath) # native-guard: a folder move must fail on an existing target (filedo:FILEDO-1476)
            if ([IO.File]::Exists($claimPath)) { try { Remove-SzaFileDoItem -Path $claimPath -Permanent -NoUndo -IgnoreErrors } catch { } } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
            $attemptsPath = Get-InboxAttemptsPath -StageDir $processingDir -PacketId $packetId
            if ([IO.File]::Exists($attemptsPath)) { # native-guard: loop or per-item read, FileDO costs about 21 ms a call
                try {
                    $newAttemptsPath = Get-InboxAttemptsPath -StageDir $newDir -PacketId $packetId
                    $oldAttempts = Read-InboxAttempts $attemptsPath
                    $newAttempts = Read-InboxAttempts $newAttemptsPath
                    if ($null -ne $newAttempts -and ($null -eq $oldAttempts -or [int]$newAttempts.attempts -ge [int]$oldAttempts.attempts)) {
                        Remove-SzaFileDoItem -Path $attemptsPath -Permanent -NoUndo -IgnoreErrors
                    }
                    else { Move-SzaFileDoReplace -Source $attemptsPath -Destination $newAttemptsPath }
                } catch { }
            }
            $result.requeued += $packetId
        }
        catch { $result.left += "$packetId (re-queue failed: $($_.Exception.Message))" }
    }
    return $result
}

function Test-InboxProcessedPacket {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$PacketId
    )
    return ([IO.Directory]::Exists((Join-Path (Join-Path $Root 'done') $PacketId)) -or # native-guard: loop or per-item read, FileDO costs about 21 ms a call
        [IO.Directory]::Exists((Join-Path (Join-Path $Root 'failed') $PacketId))) # native-guard: loop or per-item read, FileDO costs about 21 ms a call
}

function Write-InboxSpoolJson {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Document
    )
    $json = (ConvertTo-Json -InputObject $Document -Depth 12).Replace("`r`n", "`n") + "`n"
    $packetDir = Split-Path -Parent $Path
    $tmp = Join-Path (Split-Path -Parent $packetDir) ((Split-Path -Leaf $packetDir) + '.' + (Split-Path -Leaf $Path) + ".$PID.tmp")
    try {
        Set-SzaFileDoText -Path $tmp -Content $json -Replace
        Move-SzaFileDoReplace -Source $tmp -Destination $Path
    }
    finally { if (Test-SzaFileDoPath -Path $tmp -PathType Leaf -DotNet) { Remove-SzaFileDoItem -Path $tmp -Permanent -NoUndo -IgnoreErrors } }
}

# Move processing\<id> to a final stage (done/ or failed/), both sidecars removed with it (result.json/reason.json
# hold what the decision was; the done copy is the audit).
function Move-InboxPacketToStage {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$PacketId,
        [Parameter(Mandatory)][string]$Stage
    )
    $processingDir = Join-Path $Root 'processing'
    $source = Join-Path $processingDir $PacketId
    $dest = Join-Path (Join-Path $Root $Stage) $PacketId
    if (-not (Test-SzaFileDoPath -Path $source -PathType Container -DotNet)) { return @{ ok = $false; error = 'NotClaimed'; message = "no packet '$PacketId' in processing/" } }
    if (Test-SzaFileDoPath -Path $dest -PathType Container -DotNet) { return @{ ok = $false; error = 'MoveFailed'; message = "$Stage\$PacketId already exists" } }
    try { [IO.Directory]::Move($source, $dest) } # native-guard: a folder move must fail on an existing target (filedo:FILEDO-1476)
    catch { return @{ ok = $false; error = 'MoveFailed'; message = $_.Exception.Message } }
    foreach ($side in @((Get-InboxClaimPath -StageDir $processingDir -PacketId $PacketId), (Get-InboxAttemptsPath -StageDir $processingDir -PacketId $PacketId))) {
        if ([IO.File]::Exists($side)) { try { Remove-SzaFileDoItem -Path $side -Permanent -NoUndo -IgnoreErrors } catch { } } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
    }
    return @{ ok = $true; path = $dest; error = $null; message = $null }
}

# INBOX-PACKET section 5: result.json beside the manifest, then the move to done/.
function Complete-InboxPacket {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$PacketId,
        [Parameter(Mandatory)]$Result
    )
    $source = Join-Path (Join-Path $Root 'processing') $PacketId
    if (-not (Test-SzaFileDoPath -Path $source -PathType Container -DotNet)) { return @{ ok = $false; error = 'NotClaimed'; message = "no packet '$PacketId' in processing/" } }
    try {
        Write-InboxSpoolJson -Path (Join-Path $source 'result.json') -Document $Result
    }
    catch { return @{ ok = $false; error = 'ResultWriteFailed'; message = $_.Exception.Message } }
    return (Move-InboxPacketToStage -Root $Root -PacketId $PacketId -Stage 'done')
}

# INBOX-PACKET section 5: reason.json with the refusal's reason name, then the move to failed/.
function Fail-InboxPacket {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$PacketId,
        [Parameter(Mandatory)][string]$Error,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Detail
    )
    $source = Join-Path (Join-Path $Root 'processing') $PacketId
    if (-not (Test-SzaFileDoPath -Path $source -PathType Container -DotNet)) { return @{ ok = $false; error = 'NotClaimed'; message = "no packet '$PacketId' in processing/" } }
    try {
        Write-InboxSpoolJson -Path (Join-Path $source 'reason.json') -Document ([ordered]@{ error = $Error; detail = $Detail })
    }
    catch { return @{ ok = $false; error = 'ReasonWriteFailed'; message = $_.Exception.Message } }
    return (Move-InboxPacketToStage -Root $Root -PacketId $PacketId -Stage 'failed')
}

# A claim this process made of a packet whose result already sits in done/ or failed/ is a duplicate claim - the
# crash fell between another process's decision and this claim's in-between state, and both folders hold the
# same packetId, byte for byte. The decided copy is the audit trail; the claimed copy is removed, its sidecars
# with it. Only ever called on a packet THIS process claimed (the claim is proof of the duplicate), never on a
# foreign claim.
function Remove-InboxDuplicateClaim {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$PacketId
    )
    if (-not (Test-InboxProcessedPacket -Root $Root -PacketId $PacketId)) { return $false }
    $processingDir = Join-Path $Root 'processing'
    $dir = Join-Path $processingDir $PacketId
    if (-not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) { return $false }
    try { Remove-SzaFileDoItem -Path $dir -Permanent -NoUndo }
    catch { return $false }
    foreach ($side in @((Get-InboxClaimPath -StageDir $processingDir -PacketId $PacketId), (Get-InboxAttemptsPath -StageDir $processingDir -PacketId $PacketId))) {
        if ([IO.File]::Exists($side)) { try { Remove-SzaFileDoItem -Path $side -Permanent -NoUndo -IgnoreErrors } catch { } } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
    }
    return $true
}

# A retryable failure: back to new/ with an attempts record and a not-before time (1, 5, 15 min), or - at the
# ceiling - left in processing/ for the caller to Fail-InboxPacket (the ceiling never re-queues: "never retried
# automatically more than the configured ceiling", plan 3.2 open question 5). The claim sidecar is removed: a
# folder in new/ with a claim still beside it would be invisible to nobody and confusing to everyone.
function Requeue-InboxPacket {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$PacketId,
        [Parameter(Mandatory)][AllowEmptyString()][string]$LastError,
        [int]$RetryCeiling = $script:InboxRetryCeiling,
        [int[]]$BackoffSeconds = $script:InboxRetryBackoffSeconds
    )
    $processingDir = Join-Path $Root 'processing'
    $newDir = Join-Path $Root 'new'
    $packetPath = Join-Path $processingDir $PacketId
    if (-not (Test-SzaFileDoPath -Path $packetPath -PathType Container -DotNet)) { return @{ outcome = 'error'; error = 'NotClaimed'; attempts = 0; nextRetryAtEpochMs = $null } }
    $attempts = Read-InboxAttempts -Path (Get-InboxAttemptsPath -StageDir $processingDir -PacketId $PacketId)
    $count = if ($null -ne $attempts) { [int]$attempts.attempts } else { 0 }
    $count++
    if ($count -gt $RetryCeiling -or $count -gt $BackoffSeconds.Count + 1) {
        return @{ outcome = 'ceiling'; attempts = $count; nextRetryAtEpochMs = $null }
    }
    $backoff = [int]$BackoffSeconds[[Math]::Min($count - 1, $BackoffSeconds.Count - 1)]
    $record = [pscustomobject]@{
        attempts           = $count
        nextRetryAtEpochMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + [long]$backoff * 1000
        lastError          = $LastError
    }
    $claimPath = Get-InboxClaimPath -StageDir $processingDir -PacketId $PacketId
    $newPath = Join-Path $newDir $PacketId
    if (Test-SzaFileDoPath -Path $newPath -PathType Container -DotNet) {
        return @{ outcome = 'error'; error = 'MoveFailed'; attempts = $count; nextRetryAtEpochMs = $null }
    }
    try {
        Write-InboxAttempts -Path (Get-InboxAttemptsPath -StageDir $newDir -PacketId $PacketId) -Attempts $record
        [IO.Directory]::Move($packetPath, $newPath) # native-guard: a folder move must fail on an existing target (filedo:FILEDO-1476)
        if (Test-SzaFileDoPath -Path $claimPath -PathType Leaf -DotNet) { try { Remove-SzaFileDoItem -Path $claimPath -Permanent -NoUndo -IgnoreErrors } catch { } }
        $staleAttempts = Get-InboxAttemptsPath -StageDir $processingDir -PacketId $PacketId
        if (Test-SzaFileDoPath -Path $staleAttempts -PathType Leaf -DotNet) { try { Remove-SzaFileDoItem -Path $staleAttempts -Permanent -NoUndo -IgnoreErrors } catch { } }
    }
    catch { return @{ outcome = 'error'; error = 'MoveFailed'; attempts = $count; nextRetryAtEpochMs = $null } }
    return @{ outcome = 'requeued'; attempts = $count; nextRetryAtEpochMs = $record.nextRetryAtEpochMs }
}

# What pq status and pq problems surface: unprocessed packets and their age. present is $false when the inbox
# root does not exist - the owner has not set the channel up, and neither verb prints anything about it.
function Get-InboxSpoolAge {
    param(
        [Parameter(Mandatory)][string]$Root,
        [int]$ThresholdSeconds = $script:InboxSpoolAgeThresholdSeconds
    )
    $result = @{
        present                    = (Test-SzaFileDoPath -Path $Root -PathType Container -DotNet)
        waiting                    = 0
        processing                 = 0
        stale                      = 0
        oldestPacketId             = $null
        oldestAgeSeconds           = $null
        oldestAge                  = 'none'
        oldestStage                = $null
        packets                    = @()
        duplicates                 = @()
        unprocessedWaiting         = 0
        unprocessedProcessing      = 0
        unprocessedStale           = 0
        unprocessedOldestPacketId  = $null
        unprocessedOldestAgeSeconds = $null
        unprocessedOldestAge       = 'none'
        unprocessedOldestStage     = $null
    }
    if (-not $result.present) { return $result }
    $packets = [Collections.Generic.List[object]]::new()
    $duplicates = [Collections.Generic.List[object]]::new()
    $doneDir = Join-Path $Root 'done'
    $failedDir = Join-Path $Root 'failed'
    foreach ($stage in @('new', 'processing')) {
        $dir = Join-Path $Root $stage
        if (-not [IO.Directory]::Exists($dir)) { continue } # native-guard: loop or per-item read, FileDO costs about 21 ms a call
        foreach ($p in @(Get-SzaFileDoChildDirectories -Path $dir -IncludeHidden)) {
            $packetId = Split-Path -Leaf $p
            if ($stage -ceq 'new') { $result.waiting++ } else { $result.processing++ }
            $ageSeconds = Get-InboxFolderAgeSeconds $p
            $ageText = ConvertTo-InboxAgeText $ageSeconds
            $stale = ($null -ne $ageSeconds -and $ageSeconds -gt $ThresholdSeconds)
            if ($stale) { $result.stale++ }
            if ($null -eq $result.oldestAgeSeconds -or ($null -ne $ageSeconds -and $ageSeconds -gt $result.oldestAgeSeconds)) {
                $result.oldestAgeSeconds = $ageSeconds
                $result.oldestAge = $ageText
                $result.oldestPacketId = $packetId
                $result.oldestStage = $stage
            }
            $duplicateStage = $null
            $duplicatePath = $null
            if ($stage -ceq 'processing') {
                $doneCopy = Join-Path $doneDir $packetId
                $failedCopy = Join-Path $failedDir $packetId
                if ([IO.Directory]::Exists($doneCopy)) { # native-guard: loop or per-item read, FileDO costs about 21 ms a call
                    $duplicateStage = 'done'
                    $duplicatePath = $doneCopy
                }
                elseif ([IO.Directory]::Exists($failedCopy)) { # native-guard: loop or per-item read, FileDO costs about 21 ms a call
                    $duplicateStage = 'failed'
                    $duplicatePath = $failedCopy
                }
            }
            if ($null -ne $duplicateStage) {
                $duplicates.Add([pscustomobject]@{
                    packetId       = $packetId
                    stage          = $stage
                    path           = $p
                    duplicateStage = $duplicateStage
                    duplicatePath  = $duplicatePath
                    ageSeconds     = $ageSeconds
                    age            = $ageText
                    stale          = $stale
                })
            }
            else {
                if ($stage -ceq 'new') { $result.unprocessedWaiting++ } else { $result.unprocessedProcessing++ }
                if ($stale) { $result.unprocessedStale++ }
                if ($null -eq $result.unprocessedOldestAgeSeconds -or ($null -ne $ageSeconds -and $ageSeconds -gt $result.unprocessedOldestAgeSeconds)) {
                    $result.unprocessedOldestAgeSeconds = $ageSeconds
                    $result.unprocessedOldestAge = $ageText
                    $result.unprocessedOldestPacketId = $packetId
                    $result.unprocessedOldestStage = $stage
                }
            }
            $packets.Add([pscustomobject]@{
                packetId       = $packetId
                stage          = $stage
                path           = $p
                duplicateStage = $duplicateStage
                duplicatePath  = $duplicatePath
                ageSeconds     = $ageSeconds
                age            = $ageText
                stale          = $stale
            })
        }
    }
    $result.packets = @($packets | Sort-Object -Property @{ Expression = { -($_.ageSeconds ?? [long]::MaxValue) } }, packetId)
    $result.duplicates = @($duplicates | Sort-Object -Property @{ Expression = { -($_.ageSeconds ?? [long]::MaxValue) } }, packetId)
    return $result
}

function Format-InboxSpoolStatusLines {
    param(
        $Spool,
        [int]$ThresholdSeconds = $script:InboxSpoolAgeThresholdSeconds
    )
    if ($null -eq $Spool -or -not $Spool.present) { return @() }
    $lines = [Collections.Generic.List[string]]::new()
    $total = [int]$Spool.unprocessedWaiting + [int]$Spool.unprocessedProcessing
    if ($total -gt 0) {
        $spoolNote = ''
        if ([int]$Spool.unprocessedStale -gt 0) {
            $spoolNote = " - $($Spool.unprocessedStale) past the $($ThresholdSeconds / 60)m mark, is the watcher running?"
        }
        $lines.Add("phone inbox: $total unprocessed packet(s) (new $($Spool.unprocessedWaiting), processing $($Spool.unprocessedProcessing), oldest $($Spool.unprocessedOldestAge) in $($Spool.unprocessedOldestStage)/)$spoolNote")
    }
    foreach ($d in @($Spool.duplicates)) {
        $lines.Add("phone inbox: duplicate packet $($d.packetId) in processing/ also exists in $($d.duplicateStage)/ (age $($d.age)) - inspect $($d.path) and $($d.duplicatePath)")
    }
    return @($lines)
}

function Format-InboxSpoolProblemLines {
    param(
        $Spool,
        [int]$ThresholdSeconds = $script:InboxSpoolAgeThresholdSeconds
    )
    if ($null -eq $Spool -or -not $Spool.present) { return @() }
    $lines = [Collections.Generic.List[string]]::new()
    if ([int]$Spool.unprocessedStale -gt 0) {
        $total = [int]$Spool.unprocessedWaiting + [int]$Spool.unprocessedProcessing
        $lines.Add("phone inbox: $total packet(s) unprocessed past the $($ThresholdSeconds / 60)m mark (oldest $($Spool.unprocessedOldestPacketId) $($Spool.unprocessedOldestAge) in $($Spool.unprocessedOldestStage)/) - run install-inbox-watcher.ps1 or start watch-inbox.ps1 by hand")
    }
    foreach ($d in @($Spool.duplicates)) {
        $lines.Add("phone inbox: duplicate packet $($d.packetId) in processing/ also exists in $($d.duplicateStage)/ (age $($d.age)) - inspect $($d.path) and $($d.duplicatePath)")
    }
    return @($lines)
}
