# Shared short-lived rank cache with fingerprint invalidation, TTL, and atomic slot reservation (CANONR-1185).
#
# Dot-source this file; it defines functions only, sets no preference, performs zero top-level I/O, and prints nothing.
#
#   Get-PqRankCacheTtlSeconds      effective TTL in seconds (default 10; 0 disables cache completely).
#   Get-PqRankCacheDepth           dynamic walk depth based on live idle workers (1 for mono / single worker, else 2..12).
#   Get-PqRankCacheKey             @{ fingerprintHash; modeKey; key; fingerprint } combining Get-PqFingerprint and extra parts.
#   Try-PqClaimFromRankCache       atomically claims the first eligible unreserved candidate under Invoke-PqStateLock.
#   Write-PqRankCache              atomically writes ranked candidates and optionally claims one for the writer slot; live
#                                  claims of other workers are carried over and never re-claimed.
#   Release-PqRankCacheClaim       clears a worker slot's active reservation(s) under Invoke-PqStateLock.
#   Clear-PqRankCache              removes matching entries (ticket, repo, resource) or invalidates the whole cache.

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-SzaFunction Get-SzaFileDoText)) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')
}

$script:PqRankCacheSchemaVersion = 1
$script:PqRankCacheDefaultTtlSeconds = 10
$script:PqRankCacheClaimExpirySeconds = 15
$script:PqRankCacheSelfProcStart = ''

function Get-PqRankCacheTtlSeconds {
    param($Registry = $null)
    $raw = Get-PqValue $Registry 'rankCacheTtlSeconds' $null
    if ($null -eq $raw) { return [double]$script:PqRankCacheDefaultTtlSeconds }
    if ($raw -is [bool]) { return [double]$script:PqRankCacheDefaultTtlSeconds }
    $val = 0.0
    if (-not [double]::TryParse([string]$raw, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$val)) {
        return [double]$script:PqRankCacheDefaultTtlSeconds
    }
    if ([double]::IsNaN($val) -or [double]::IsInfinity($val)) {
        return [double]$script:PqRankCacheDefaultTtlSeconds
    }
    if ($val -le 0) { return 0.0 }
    return [double]$val
}

function Get-PqRankCacheDepth {
    param(
        [Parameter(Mandatory)]$Registry,
        $WorkerFiles = $null,
        [switch]$Mono
    )
    $maxW = [Math]::Max(1, [int](Get-PqValue $Registry 'maxWorkers' 1))
    if ($Mono -or $maxW -le 1) { return 1 }
    $workers = @(if ($null -ne $WorkerFiles) {
        $WorkerFiles
    }
    elseif (Test-SzaFunction Get-PqWorkerFiles) {
        Get-PqWorkerFiles
    })
    if ($workers.Count -le 1) { return 1 }
    $idleWorkers = 0
    foreach ($w in $workers) {
        if ($null -eq $w) { continue }
        $repo = [string](Get-PqValue $w 'repository' '')
        $ticket = [string](Get-PqValue $w 'ticket' '')
        if (-not $repo -and -not $ticket) { $idleWorkers++ }
    }
    return [Math]::Max(1, [Math]::Min(12, $idleWorkers + 2))
}

function Get-PqRankCacheKey {
    param(
        [Parameter(Mandatory)]$Registry,
        [hashtable]$PathsCache = $null,
        [string]$Order = '',
        [string]$Fill = '',
        [string]$OnlyRepo = '',
        $Extra = $null
    )
    $extraMap = [ordered]@{}
    if (Test-SzaFunction Get-PqRankCacheExtraFingerprint) {
        $baseExtra = Get-PqRankCacheExtraFingerprint -Registry $Registry
        if ($null -ne $baseExtra) {
            foreach ($k in @($baseExtra.Keys)) { $extraMap[[string]$k] = [string]$baseExtra[$k] }
        }
    }
    if ($null -ne $Extra) {
        foreach ($k in @($Extra.Keys)) { $extraMap[[string]$k] = [string]$Extra[$k] }
    }
    $fp = if (Test-SzaFunction Get-PqFingerprint) {
        Get-PqFingerprint -Registry $Registry -PathsCache $PathsCache -Extra $extraMap
    }
    else {
        [ordered]@{}
    }
    $merged = [ordered]@{}
    if ($null -ne $fp) {
        foreach ($k in @($fp.Keys)) { $merged[[string]$k] = [string]$fp[$k] }
    }
    foreach ($k in @($extraMap.Keys)) {
        if (-not $merged.Contains($k)) { $merged[$k] = [string]$extraMap[$k] }
    }
    $sortedKeys = [string[]]@($merged.Keys)
    [Array]::Sort($sortedKeys, [StringComparer]::Ordinal)
    $lines = [Collections.Generic.List[string]]::new($sortedKeys.Length)
    foreach ($k in $sortedKeys) {
        $lines.Add("$k=$($merged[$k])")
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($lines -join "`n"))
    $fpHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    $resolvedOrder = if ($Order) {
        $Order
    }
    elseif (Test-SzaFunction Get-PqQueueOrder) {
        [string](Get-PqQueueOrder $Registry)
    }
    else {
        [string](Get-PqValue $Registry 'queueOrder' 'rank')
    }
    if (-not $resolvedOrder) { $resolvedOrder = 'rank' }
    $resolvedFill = if ($Fill) { $Fill } else { [string](Get-PqValue $Registry 'fill' 'depth') }
    if (-not $resolvedFill) { $resolvedFill = 'depth' }
    $modeKey = "$resolvedOrder|$resolvedFill|$OnlyRepo"
    return [ordered]@{
        fingerprintHash = $fpHash
        modeKey         = $modeKey
        key             = "$modeKey|$fpHash"
        fingerprint     = $merged
    }
}

function Get-PqRankCacheSelfProcStart {
    if ($script:PqRankCacheSelfProcStart) { return $script:PqRankCacheSelfProcStart }
    try {
        if (Test-SzaFunction Get-SzaFileDoProcessStart) {
            $script:PqRankCacheSelfProcStart = (Get-SzaFileDoProcessStart -ProcessId $PID).Utc.ToString('o')
            return $script:PqRankCacheSelfProcStart
        }
    }
    catch { }
    try {
        $script:PqRankCacheSelfProcStart = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
    }
    catch {
        $script:PqRankCacheSelfProcStart = ''
    }
    return $script:PqRankCacheSelfProcStart
}

function New-PqRankCacheStats($Existing = $null) {
    $raw = if ($null -ne $Existing) { Get-PqValue $Existing 'stats' $null } else { $null }
    $getInt = {
        param([string]$Name)
        if ($null -eq $raw) { return 0 }
        $v = Get-PqValue $raw $Name 0
        $n = 0
        if ([int]::TryParse([string]$v, [ref]$n) -and $n -gt 0) { return $n }
        return 0
    }
    return [ordered]@{
        hits               = & $getInt 'hits'
        misses             = & $getInt 'misses'
        staleInvalidations = & $getInt 'staleInvalidations'
        reservations       = & $getInt 'reservations'
    }
}

function ConvertTo-PqRankCacheUtcOffset([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $dto = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse($Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$dto)) {
        return $dto.ToUniversalTime()
    }
    return $null
}

function Test-PqRankCacheClaimAlive {
    param(
        $Entry,
        [Parameter(Mandatory)][DateTimeOffset]$NowUtc,
        [int]$ClaimExpirySeconds = $script:PqRankCacheClaimExpirySeconds
    )
    if ($null -eq $Entry) { return $false }
    $claimedBy = [string](Get-PqValue $Entry 'claimedBy' '')
    if (-not $claimedBy) { return $false }
    $cPid = [int](Get-PqValue $Entry 'claimedPid' 0)
    if ($cPid -le 0) { return $false }
    $cAtRaw = [string](Get-PqValue $Entry 'claimedAtUtc' '')
    $cAt = ConvertTo-PqRankCacheUtcOffset $cAtRaw
    if ($null -eq $cAt) { return $false }
    if (($NowUtc - $cAt).TotalSeconds -ge $ClaimExpirySeconds) { return $false }
    $cStart = [string](Get-PqValue $Entry 'claimedProcStart' '')
    $selfStart = Get-PqRankCacheSelfProcStart
    if ($cPid -eq $PID -and $cStart -and $selfStart -and $cStart -ceq $selfStart) { return $true }
    if (Test-SzaFunction Test-PqProcessAlive) {
        return [bool](Test-PqProcessAlive -ProcessId $cPid -StartedAt $cStart)
    }
    return $true
}

function Clear-PqRankCacheEntryClaim($Entry) {
    if ($null -eq $Entry) { return }
    foreach ($field in @('claimedBy', 'claimedPid', 'claimedProcStart', 'claimedAtUtc')) {
        if ($Entry -is [Collections.IDictionary]) {
            $Entry[$field] = $null
        }
        elseif ($null -ne $Entry.PSObject.Properties[$field]) {
            $Entry.$field = $null
        }
        else {
            $Entry | Add-Member -NotePropertyName $field -NotePropertyValue $null
        }
    }
}

# The entries another worker (another slot or process) holds under a live claim. Two workers that missed the cache together
# each write their own walk, so a write or an invalidation must not drop the other's claim.
function Get-PqRankCacheForeignClaims {
    param($Doc, [int]$Slot, [Parameter(Mandatory)][DateTimeOffset]$NowUtc, [int]$ClaimExpirySeconds = $script:PqRankCacheClaimExpirySeconds)
    $out = [Collections.Generic.List[object]]::new()
    if ($null -ne $Doc) {
        foreach ($c in @(Get-PqValue $Doc 'candidates' @())) {
            if (-not (Test-PqRankCacheClaimAlive -Entry $c -NowUtc $NowUtc -ClaimExpirySeconds $ClaimExpirySeconds)) { continue }
            if ([string](Get-PqValue $c 'claimedBy' '') -ceq "w$Slot" -and [int](Get-PqValue $c 'claimedPid' 0) -eq $PID) { continue }
            $out.Add($c)
        }
    }
    return $out.ToArray()
}

function Set-PqRankCacheEntryClaim($Entry, [int]$Slot, [string]$NowIso) {
    $procStart = Get-PqRankCacheSelfProcStart
    $by = "w$Slot"
    $vals = [ordered]@{
        claimedBy        = $by
        claimedPid       = $PID
        claimedProcStart = $procStart
        claimedAtUtc     = $NowIso
    }
    foreach ($k in $vals.Keys) {
        if ($Entry -is [Collections.IDictionary]) {
            $Entry[$k] = $vals[$k]
        }
        elseif ($null -ne $Entry.PSObject.Properties[$k]) {
            $Entry.$k = $vals[$k]
        }
        else {
            $Entry | Add-Member -NotePropertyName $k -NotePropertyValue $vals[$k]
        }
    }
    return @{
        repo             = [string](Get-PqValue $Entry 'repo' '')
        id               = [string](Get-PqValue $Entry 'id' '')
        key              = "$([string](Get-PqValue $Entry 'repo' '')):$([string](Get-PqValue $Entry 'id' ''))"
        slot             = $Slot
        claimedBy        = $by
        claimedPid       = $PID
        claimedProcStart = $procStart
        claimedAtUtc     = $NowIso
    }
}

function Read-PqRankCacheFile([string]$Path) {
    if (-not [IO.File]::Exists($Path)) { return $null } # native-guard: read inside Invoke-PqStateLock
    try {
        $text = Read-PqTextShared $Path
        if ([string]::IsNullOrWhiteSpace($text)) { return $null }
        return (ConvertFrom-Json -InputObject $text -DateKind String)
    }
    catch { return $null }
}

function Save-PqRankCacheFile([string]$Path, $Doc) {
    $dir = Split-Path -Parent $Path
    if (-not [IO.Directory]::Exists($dir)) { # native-guard: checked inside Invoke-PqStateLock
        New-SzaFileDoDirectory -Path $dir -Permanent
    }
    $tmp = "$Path.$PID.$([guid]::NewGuid().ToString('N').Substring(0, 6)).tmp"
    $json = ConvertTo-Json -InputObject $Doc -Depth 16 -Compress
    Set-SzaFileDoText -Path $tmp -Content $json -Replace
    Move-PqStateFile -TempPath $tmp -TargetPath $Path
}

function Get-PqRankCacheRepoOccupancy {
    param(
        [Parameter(Mandatory)]$Registry,
        $Candidates = @(),
        [Parameter(Mandatory)][DateTimeOffset]$NowUtc,
        [int]$ClaimExpirySeconds = $script:PqRankCacheClaimExpirySeconds
    )
    $byKey = @{}
    $occ = @{}
    $workerPidsByRepo = @{}
    $workerTicketsByRepo = @{}
    foreach ($r in @($Registry.repos)) {
        $k = [string](Get-PqValue $r 'key' '')
        if (-not $k) { continue }
        $byKey[$k] = $r
        $isConc = (Get-PqValue $r 'concurrent' $false) -eq $true
        $limit = if ($isConc) { [Math]::Max(1, [int](Get-PqValue $r 'maxWorkers' 1)) } else { 1 }
        $occ[$k] = @{ count = 0; limit = $limit; concurrent = $isConc }
        $workerPidsByRepo[$k] = [Collections.Generic.HashSet[int]]::new()
        $workerTicketsByRepo[$k] = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    }

    $runDir = Join-Path (Get-PqRoot) 'run'
    if ([IO.Directory]::Exists($runDir)) { # native-guard: read inside Invoke-PqStateLock
        $workerFiles = [Collections.Generic.List[string]]::new()
        $lockFiles = [Collections.Generic.List[string]]::new()
        foreach ($fi in @(Get-SzaFileDoChildFiles -Path $runDir -IncludeHidden)) {
            $name = [string]$fi.Name
            if ($name.StartsWith('worker-', [StringComparison]::OrdinalIgnoreCase) -and $name.EndsWith('.json', [StringComparison]::OrdinalIgnoreCase)) {
                $workerFiles.Add($fi.FullName)
            }
            elseif ($name.StartsWith('repo-', [StringComparison]::OrdinalIgnoreCase) -and $name.EndsWith('.lock', [StringComparison]::OrdinalIgnoreCase)) {
                $lockFiles.Add($fi.FullName)
            }
        }
        foreach ($wf in $workerFiles) {
            $st = Read-PqState $wf
            if ($null -eq $st -or -not (Test-PqStateOwner $st)) { continue }
            $rk = [string](Get-PqValue $st 'repository' '')
            if (-not $rk -or -not $occ.ContainsKey($rk)) { continue }
            $occ[$rk].count++
            $wPid = [int](Get-PqValue $st 'pid' 0)
            if ($wPid -gt 0) { [void]$workerPidsByRepo[$rk].Add($wPid) }
            $wTicket = [string](Get-PqValue $st 'ticket' '')
            if ($wPid -gt 0 -and $wTicket) { [void]$workerTicketsByRepo[$rk].Add("$wPid|$wTicket") }
        }
        foreach ($lf in $lockFiles) {
            $fn = [IO.Path]::GetFileName($lf)
            if ($fn -cnotmatch '^repo-(.+)\.lock$') { continue }
            $rk = $Matches[1]
            if (-not $occ.ContainsKey($rk)) { continue }
            $lst = Read-PqState $lf
            if ($null -eq $lst -or -not (Test-PqStateOwner $lst)) { continue }
            if (-not $occ[$rk].concurrent) {
                if ($occ[$rk].count -lt $occ[$rk].limit) { $occ[$rk].count = $occ[$rk].limit }
            }
            else {
                $lPid = [int](Get-PqValue $lst 'pid' 0)
                if ($lPid -le 0 -or -not $workerPidsByRepo[$rk].Contains($lPid)) {
                    $occ[$rk].count++
                }
            }
        }
    }

    foreach ($c in @($Candidates)) {
        if (-not (Test-PqRankCacheClaimAlive -Entry $c -NowUtc $NowUtc -ClaimExpirySeconds $ClaimExpirySeconds)) { continue }
        $rk = [string](Get-PqValue $c 'repo' '')
        if (-not $rk -or -not $occ.ContainsKey($rk)) { continue }
        $cPid = [int](Get-PqValue $c 'claimedPid' 0)
        $cId = [string](Get-PqValue $c 'id' '')
        if ($cPid -gt 0 -and $cId -and $workerTicketsByRepo[$rk].Contains("$cPid|$cId")) { continue }
        $occ[$rk].count++
    }
    return $occ
}

function ConvertTo-PqRankCacheCandidateObject($Entry) {
    $out = [ordered]@{
        repo     = [string](Get-PqValue $Entry 'repo' '')
        id       = [string](Get-PqValue $Entry 'id' '')
        rule     = [string](Get-PqValue $Entry 'rule' '')
        source   = [string](Get-PqValue $Entry 'source' '')
        score    = Get-PqValue $Entry 'score' $null
        package  = Get-PqValue $Entry 'package' $null
        row      = Get-PqValue $Entry 'row' $null
        priority = Get-PqValue $Entry 'priority' $null
        status   = [string](Get-PqValue $Entry 'status' '')
        title    = [string](Get-PqValue $Entry 'title' '')
        verify   = [string](Get-PqValue $Entry 'verify' 'edit')
    }
    $liftedFor = [string](Get-PqValue $Entry 'liftedFor' '')
    if ($liftedFor) { $out.liftedFor = $liftedFor }
    return $out
}

function Try-PqClaimFromRankCache {
    param(
        [Parameter(Mandatory)]$Registry,
        [Parameter(Mandatory)]$CacheKey,
        [Parameter(Mandatory)][int]$Slot,
        [string[]]$Exclude = @(),
        [string[]]$Occupied = @(),
        $ResourceSnapshot = $null,
        [scriptblock]$ResourceCheck = $null,
        [int]$ClaimExpirySeconds = $script:PqRankCacheClaimExpirySeconds,
        [Nullable[DateTimeOffset]]$NowUtc = $null
    )
    if ((Get-PqRankCacheTtlSeconds -Registry $Registry) -le 0) {
        return @{ hit = $false; reason = 'disabled'; candidate = $null; claim = $null; stats = $null }
    }
    $wantMode = [string](Get-PqValue $CacheKey 'modeKey' '')
    $wantHash = [string](Get-PqValue $CacheKey 'fingerprintHash' '')
    $cachePath = Get-PqPath -Kind rankCache
    return (Invoke-PqStateLock {
        $now = if ($null -ne $NowUtc) { $NowUtc.ToUniversalTime() } else { [DateTimeOffset]::UtcNow }
        $nowIso = $now.ToString('o')
        $doc = Read-PqRankCacheFile $cachePath
        if ($null -eq $doc) {
            return @{ hit = $false; reason = 'missing'; candidate = $null; claim = $null; stats = $null }
        }
        $stats = New-PqRankCacheStats $doc
        $docMode = [string](Get-PqValue $doc 'modeKey' '')
        $docHash = [string](Get-PqValue $doc 'fingerprintHash' '')
        $expAt = ConvertTo-PqRankCacheUtcOffset ([string](Get-PqValue $doc 'expiresAtUtc' ''))
        $missReason = ''
        if ($docMode -cne $wantMode) { $missReason = 'modeMismatch' }
        elseif (-not $wantHash -or $docHash -cne $wantHash) { $missReason = 'fingerprintMismatch' }
        elseif ($null -eq $expAt -or $expAt -le $now) { $missReason = 'expired' }
        if ($missReason) {
            $stats.misses++
            $stats.staleInvalidations++
            $invalidDoc = [ordered]@{
                schemaVersion   = $script:PqRankCacheSchemaVersion
                writtenAtUtc    = [string](Get-PqValue $doc 'writtenAtUtc' $nowIso)
                expiresAtUtc    = $nowIso
                ttlSeconds      = [double](Get-PqValue $doc 'ttlSeconds' $script:PqRankCacheDefaultTtlSeconds)
                modeKey         = $wantMode
                fingerprintHash = ''
                writerSlot      = [int](Get-PqValue $doc 'writerSlot' 0)
                writerPid       = [int](Get-PqValue $doc 'writerPid' 0)
                depth           = [int](Get-PqValue $doc 'depth' 1)
                stats           = $stats
                # Never offered (the empty hash matches no key): kept for the claims the next write carries over.
                candidates      = @(Get-PqRankCacheForeignClaims -Doc $doc -Slot $Slot -NowUtc $now -ClaimExpirySeconds $ClaimExpirySeconds)
            }
            Save-PqRankCacheFile $cachePath $invalidDoc
            return @{ hit = $false; reason = $missReason; candidate = $null; claim = $null; stats = $stats }
        }

        $cands = @(Get-PqValue $doc 'candidates' @())
        $excludeSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($ex in @($Exclude)) { if ($ex) { [void]$excludeSet.Add([string]$ex) } }
        $occupiedSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($oc in @($Occupied)) { if ($oc) { [void]$occupiedSet.Add([string]$oc) } }

        $repoOcc = Get-PqRankCacheRepoOccupancy -Registry $Registry -Candidates $cands -NowUtc $now -ClaimExpirySeconds $ClaimExpirySeconds
        foreach ($c in $cands) {
            if ($null -eq $c) { continue }
            $hadClaim = [bool](Get-PqValue $c 'claimedBy' '')
            if ($hadClaim -and -not (Test-PqRankCacheClaimAlive -Entry $c -NowUtc $now -ClaimExpirySeconds $ClaimExpirySeconds)) {
                Clear-PqRankCacheEntryClaim $c
            }
        }

        foreach ($c in $cands) {
            if ($null -eq $c) { continue }
            if (Test-PqRankCacheClaimAlive -Entry $c -NowUtc $now -ClaimExpirySeconds $ClaimExpirySeconds) { continue }
            $cRepo = [string](Get-PqValue $c 'repo' '')
            $cId = [string](Get-PqValue $c 'id' '')
            if (-not $cRepo -or -not $cId) { continue }
            if ($excludeSet.Contains("$cRepo`:$cId")) { continue }
            if ($occupiedSet.Contains($cRepo)) { continue }
            if ($repoOcc.ContainsKey($cRepo) -and $repoOcc[$cRepo].count -ge $repoOcc[$cRepo].limit) { continue }
            if ($null -ne $ResourceSnapshot -and (Test-SzaFunction Test-PqResourceAvailable)) {
                $cVerify = [string](Get-PqValue $c 'verify' 'edit')
                if (-not $cVerify) { $cVerify = 'edit' }
                $resCheck = Test-PqResourceAvailable -Snapshot $ResourceSnapshot -Verify $cVerify
                if (-not $resCheck.ok) { continue }
            }
            if ($null -ne $ResourceCheck) {
                $resOk = $true
                try { $resOk = [bool](& $ResourceCheck $c $ResourceSnapshot) } catch { $resOk = $false }
                if (-not $resOk) { continue }
            }

            $claim = Set-PqRankCacheEntryClaim -Entry $c -Slot $Slot -NowIso $nowIso
            $stats.hits++
            $stats.reservations++
            if ($doc.PSObject.Properties['stats']) { $doc.stats = $stats }
            else { $doc | Add-Member -NotePropertyName 'stats' -NotePropertyValue $stats -Force }
            Save-PqRankCacheFile $cachePath $doc
            return @{
                hit       = $true
                reason    = 'hit'
                candidate = (ConvertTo-PqRankCacheCandidateObject $c)
                claim     = $claim
                stats     = $stats
            }
        }

        $stats.misses++
        if ($doc.PSObject.Properties['stats']) { $doc.stats = $stats }
        else { $doc | Add-Member -NotePropertyName 'stats' -NotePropertyValue $stats -Force }
        Save-PqRankCacheFile $cachePath $doc
        return @{ hit = $false; reason = 'exhausted'; candidate = $null; claim = $null; stats = $stats }
    })
}

function Write-PqRankCache {
    param(
        [Parameter(Mandatory)]$Registry,
        [Parameter(Mandatory)]$CacheKey,
        [Parameter(Mandatory)]$Rank,
        [int]$WriterSlot = 0,
        [int]$Depth = 1,
        [int]$ClaimSlot = 0,
        [string]$ClaimKey = '',
        [hashtable]$VerifyMap = $null,
        [switch]$FromMiss,
        [Nullable[DateTimeOffset]]$NowUtc = $null
    )
    $ttl = Get-PqRankCacheTtlSeconds -Registry $Registry
    if ($ttl -le 0) {
        return @{ written = $false; reason = 'disabled'; claim = $null; count = 0; stats = $null }
    }
    $rawCands = @(Get-PqValue $Rank 'candidates' @())
    $cachePath = Get-PqPath -Kind rankCache
    $entries = [Collections.Generic.List[object]]::new()
    foreach ($c in $rawCands) {
        if ($null -eq $c) { continue }
        $cRepo = [string](Get-PqValue $c 'repo' '')
        $cId = [string](Get-PqValue $c 'id' '')
        if (-not $cRepo -or -not $cId) { continue }
        $ck = "$cRepo`:$cId"
        $ver = ''
        if ($null -ne $VerifyMap -and $VerifyMap.ContainsKey($ck)) { $ver = [string]$VerifyMap[$ck] }
        if (-not $ver) { $ver = [string](Get-PqValue $c 'verify' '') }
        if (-not $ver) { $ver = 'edit' }
        $entry = [ordered]@{
            repo             = $cRepo
            id               = $cId
            rule             = [string](Get-PqValue $c 'rule' '')
            source           = [string](Get-PqValue $c 'source' '')
            score            = Get-PqValue $c 'score' $null
            package          = Get-PqValue $c 'package' $null
            row              = Get-PqValue $c 'row' $null
            priority         = Get-PqValue $c 'priority' $null
            status           = [string](Get-PqValue $c 'status' '')
            title            = [string](Get-PqValue $c 'title' '')
            verify           = $ver
            claimedBy        = $null
            claimedPid       = $null
            claimedProcStart = $null
            claimedAtUtc     = $null
        }
        $liftedFor = [string](Get-PqValue $c 'liftedFor' '')
        if ($liftedFor) { $entry.liftedFor = $liftedFor }
        $entries.Add($entry)
    }

    if ($entries.Count -eq 0) {
        return @{ written = $false; reason = 'empty'; claim = $null; count = 0; stats = $null }
    }

    $modeKey = [string](Get-PqValue $CacheKey 'modeKey' '')
    $fpHash = [string](Get-PqValue $CacheKey 'fingerprintHash' '')
    return (Invoke-PqStateLock {
        $now = if ($null -ne $NowUtc) { $NowUtc.ToUniversalTime() } else { [DateTimeOffset]::UtcNow }
        $nowIso = $now.ToString('o')
        $existing = Read-PqRankCacheFile $cachePath
        $stats = New-PqRankCacheStats $existing
        if ($FromMiss) { $stats.misses++ }

        $selfSlot = if ($ClaimSlot -gt 0) { $ClaimSlot } else { $WriterSlot }
        $foreign = @(Get-PqRankCacheForeignClaims -Doc $existing -Slot $selfSlot -NowUtc $now)
        $foreignKeys = @{}
        foreach ($fc in $foreign) { $foreignKeys["$([string](Get-PqValue $fc 'repo' '')):$([string](Get-PqValue $fc 'id' ''))"] = $fc }
        foreach ($en in $entries) {
            $fc = $foreignKeys["$($en.repo):$($en.id)"]
            if ($null -eq $fc) { continue }
            foreach ($field in @('claimedBy', 'claimedPid', 'claimedProcStart', 'claimedAtUtc')) { $en[$field] = Get-PqValue $fc $field $null }
        }

        # The first entry nobody else holds, in a repository the live claims leave room in. None left: the writer takes no
        # claim and the locks of the launch decide, as without a cache.
        $claimObj = $null
        if ($ClaimSlot -gt 0) {
            $repoOcc = if ($foreign.Count -gt 0) { Get-PqRankCacheRepoOccupancy -Registry $Registry -Candidates $foreign -NowUtc $now } else { @{} }
            $target = $null
            foreach ($en in $entries) {
                if ($en.claimedBy) { continue }
                if ($repoOcc.ContainsKey($en.repo) -and $repoOcc[$en.repo].count -ge $repoOcc[$en.repo].limit) { continue }
                if ($null -eq $target) { $target = $en }
                if (-not $ClaimKey) { break }
                if ("$($en.repo):$($en.id)" -ceq $ClaimKey) { $target = $en; break }
            }
            if ($null -ne $target) {
                $claimObj = Set-PqRankCacheEntryClaim -Entry $target -Slot $ClaimSlot -NowIso $nowIso
                $stats.reservations++
            }
        }

        $doc = [ordered]@{
            schemaVersion   = $script:PqRankCacheSchemaVersion
            writtenAtUtc    = $nowIso
            expiresAtUtc    = $now.AddSeconds($ttl).ToString('o')
            ttlSeconds      = $ttl
            modeKey         = $modeKey
            fingerprintHash = $fpHash
            writerSlot      = $WriterSlot
            writerPid       = $PID
            depth           = $Depth
            stats           = $stats
            candidates      = @($entries)
        }
        Save-PqRankCacheFile $cachePath $doc
        return @{ written = $true; reason = 'ok'; claim = $claimObj; count = $entries.Count; stats = $stats }
    })
}

function Release-PqRankCacheClaim {
    param(
        [Parameter(Mandatory)][int]$Slot,
        [string]$RepoKey = '',
        [string]$TicketId = '',
        [int]$ProcessId = $PID
    )
    $cachePath = Get-PqPath -Kind rankCache
    $wantBy = "w$Slot"
    return (Invoke-PqStateLock {
        $doc = Read-PqRankCacheFile $cachePath
        if ($null -eq $doc) { return @{ released = $false; count = 0 } }
        $cands = @(Get-PqValue $doc 'candidates' @())
        $cleared = 0
        foreach ($c in $cands) {
            if ($null -eq $c) { continue }
            if ([string](Get-PqValue $c 'claimedBy' '') -cne $wantBy) { continue }
            if ($ProcessId -gt 0 -and [int](Get-PqValue $c 'claimedPid' 0) -ne $ProcessId) { continue }
            if ($RepoKey -and [string](Get-PqValue $c 'repo' '') -cne $RepoKey) { continue }
            if ($TicketId -and [string](Get-PqValue $c 'id' '') -cne $TicketId) { continue }
            Clear-PqRankCacheEntryClaim $c
            $cleared++
        }
        if ($cleared -gt 0) {
            Save-PqRankCacheFile $cachePath $doc
        }
        return @{ released = ($cleared -gt 0); count = $cleared }
    })
}

function Clear-PqRankCache {
    param(
        [string]$RepoKey = '',
        [string]$TicketKey = '',
        [string]$Resource = '',
        [switch]$DeleteFile,
        [Nullable[DateTimeOffset]]$NowUtc = $null
    )
    $cachePath = Get-PqPath -Kind rankCache
    return (Invoke-PqStateLock {
        if ($DeleteFile) {
            if ([IO.File]::Exists($cachePath)) { # native-guard: checked inside Invoke-PqStateLock
                Remove-SzaFileDoItem -Path $cachePath -Permanent -NoUndo -IgnoreErrors
                return @{ cleared = $true; removed = 0; stats = $null }
            }
            return @{ cleared = $false; removed = 0; stats = $null }
        }
        $doc = Read-PqRankCacheFile $cachePath
        if ($null -eq $doc) { return @{ cleared = $false; removed = 0; stats = $null } }
        $now = if ($null -ne $NowUtc) { $NowUtc.ToUniversalTime() } else { [DateTimeOffset]::UtcNow }
        $stats = New-PqRankCacheStats $doc
        $stats.staleInvalidations++
        $cands = @(Get-PqValue $doc 'candidates' @())
        $removed = 0
        if ($TicketKey -or $RepoKey -or $Resource) {
            $kept = [Collections.Generic.List[object]]::new()
            foreach ($c in $cands) {
                if ($null -eq $c) { continue }
                $cRepo = [string](Get-PqValue $c 'repo' '')
                $cId = [string](Get-PqValue $c 'id' '')
                $drop = $false
                if ($TicketKey -and "$cRepo`:$cId" -ceq $TicketKey) { $drop = $true }
                if (-not $drop -and $RepoKey -and $cRepo -ceq $RepoKey) { $drop = $true }
                if (-not $drop -and $Resource) {
                    $cVer = [string](Get-PqValue $c 'verify' 'edit')
                    if (-not $cVer) { $cVer = 'edit' }
                    $tokens = if (Test-SzaFunction Get-PqVerifyTokens) { @(Get-PqVerifyTokens $cVer) } else { @($cVer) }
                    if ($tokens -ccontains $Resource) { $drop = $true }
                }
                if ($drop) { $removed++ } else { $kept.Add($c) }
            }
            $newDoc = [ordered]@{
                schemaVersion   = $script:PqRankCacheSchemaVersion
                writtenAtUtc    = [string](Get-PqValue $doc 'writtenAtUtc' $now.ToString('o'))
                expiresAtUtc    = [string](Get-PqValue $doc 'expiresAtUtc' $now.ToString('o'))
                ttlSeconds      = [double](Get-PqValue $doc 'ttlSeconds' $script:PqRankCacheDefaultTtlSeconds)
                modeKey         = [string](Get-PqValue $doc 'modeKey' '')
                fingerprintHash = [string](Get-PqValue $doc 'fingerprintHash' '')
                writerSlot      = [int](Get-PqValue $doc 'writerSlot' 0)
                writerPid       = [int](Get-PqValue $doc 'writerPid' 0)
                depth           = [int](Get-PqValue $doc 'depth' 1)
                stats           = $stats
                candidates      = @($kept)
            }
        }
        else {
            $removed = $cands.Count
            $newDoc = [ordered]@{
                schemaVersion   = $script:PqRankCacheSchemaVersion
                writtenAtUtc    = [string](Get-PqValue $doc 'writtenAtUtc' $now.ToString('o'))
                expiresAtUtc    = $now.ToString('o')
                ttlSeconds      = [double](Get-PqValue $doc 'ttlSeconds' $script:PqRankCacheDefaultTtlSeconds)
                modeKey         = [string](Get-PqValue $doc 'modeKey' '')
                fingerprintHash = ''
                writerSlot      = [int](Get-PqValue $doc 'writerSlot' 0)
                writerPid       = [int](Get-PqValue $doc 'writerPid' 0)
                depth           = [int](Get-PqValue $doc 'depth' 1)
                stats           = $stats
                candidates      = @()
            }
        }
        Save-PqRankCacheFile $cachePath $newDoc
        return @{ cleared = $true; removed = $removed; stats = $stats }
    })
}
