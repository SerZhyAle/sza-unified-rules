# Shared read-only rank projection for spec-next-preflight.ps1 and the portfolio picker.
# Dot-source after _profile.ps1, _lib.ps1, _auto-skip.ps1, _idle-runs.ps1 and _portfolio-order.ps1.

if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

function Invoke-SpecNextRankProjection {
    param(
        [string[]]$Exclude = @(),
        [int]$MaxScan = 0,
        [switch]$CompleteScan
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    # Reset per-repository state so a cached module can serve multiple repositories in one process.
    Reset-SzaProfileCache
    Initialize-SpecCatalogContext
    Clear-OwnerGateCache
    Clear-IdleRunCache

    $eligibleStatuses = @(
        'Draft', 'Approved', 'Tactical', 'In Progress',
        'Partial', 'Broken', 'BlockByOtherTask'
    )
    $excludeSet = @{}
    foreach ($e in @($Exclude)) {
        if ($null -eq $e) { continue }
        foreach ($id in ("$e" -split ',')) {
            $trimmed = $id.Trim()
            if ($trimmed) { $excludeSet[$trimmed] = $true }
        }
    }
    $normalizedExcludeIds = New-Object System.Collections.Generic.List[string]
    foreach ($id in ($excludeSet.Keys | Sort-Object)) {
        $normalizedExcludeIds.Add($id)
    }

    # 1. Read active catalog + filter to eligible statuses.
    $all = Read-Catalog
    $eligibleList = New-Object System.Collections.Generic.List[object]
    foreach ($rec in $all) {
        if ($eligibleStatuses -contains $rec.status) {
            $eligibleList.Add($rec)
        }
    }
    $eligible = [object[]]$eligibleList.ToArray()

    $autoSkipCatalog = $null
    $projectRoot = Get-SzaProjectRoot

    # 2. Rank by portfolio queue order (outside PQ picker), then release plan, then priority/updated/id.
    $queueRank = @{}
    $queueRel = @{}
    $queueSide = @{}
    $queueSeq = 0
    $portfolioOrder = @{ key = $null; file = $null; ids = [string[]]@(); pinnedIds = [string[]]@() }
    $portfolioRank = @{}
    $portfolioPinnedSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $ranked = @()

    $releasePrepState = Read-ReleasePrepState -SpecsDir (Get-SzaPath 'specsDir') -EmitWarning
    $finishingMap = $null
    $finishingBuckets = $null

    if ($eligible.Count -gt 0) {
        $autoSkipCatalog = New-AutoSkipCatalog -Active $all -ArchiveLoader { $archived = Read-JsonlFile -Path (Get-ArchivePath); $archived } -LazyActive
        if ($releasePrepState.open) {
            $finishingMap = Get-ReleasePrepFinishingMap -Records $eligible -ProjectRoot $projectRoot -State $releasePrepState
            $finishingBuckets = $finishingMap.buckets
        }
        $releaseLines = Read-ReleaseQueue
        foreach ($line in $releaseLines) {
            if ($line.Kind -ne 'ticket') { continue }
            if ($queueRank.ContainsKey($line.Id)) { continue }
            $queueRank[$line.Id] = $queueSeq++
            $queueRel[$line.Id] = [string]$line.Release
            $queueSide[$line.Id] = 'queue'
        }
        $hasPackage = $false
        foreach ($rec in $eligible) {
            if (Test-HasPackage $rec) { $hasPackage = $true; break }
        }
        $readyLines = if (-not (Test-LegacyPlanImported) -or $hasPackage) {
            Read-ReleaseReady -Records $all
        } else { @() }
        foreach ($line in $readyLines) {
            if ($line.Kind -ne 'ticket') { continue }
            if ($queueSide.ContainsKey($line.Id)) { continue }
            $queueRank[$line.Id] = $queueSeq++
            $queueRel[$line.Id] = [string]$line.Release
            $queueSide[$line.Id] = 'ready'
        }

        $relReadySide = 9000
        $relParked = 9100
        $relOffQueue = 9500
        if ($env:SZA_PQ_PICKER -cne '1') { $portfolioOrder = Get-PortfolioQueueOrder -ProjectRoot $projectRoot }
        foreach ($orderedId in $portfolioOrder.ids) { $portfolioRank[[string]$orderedId] = $portfolioRank.Count }
        foreach ($pinnedId in @($portfolioOrder.pinnedIds)) { if ($pinnedId) { $null = $portfolioPinnedSet.Add([string]$pinnedId) } }
        $nightPriorityId = Get-PortfolioNightPriorityId -ProjectRoot $projectRoot -RepoKey ([string]$portfolioOrder.key)

        if ($eligible.Count -eq 1) {
            $ranked = $eligible
        }
        else {
            $ranked = @($eligible | Sort-Object `
                @{ Expression = { if ($nightPriorityId -and [string]$_.id -ceq $nightPriorityId) { 0 } else { 1 } }; Descending = $false }, `
                @{ Expression = { if ($portfolioPinnedSet.Contains([string]$_.id)) { 0 } else { 1 } }; Descending = $false }, `
                @{ Expression = { if ($null -ne $finishingBuckets -and $finishingBuckets.ContainsKey([string]$_.id)) { [int]$finishingBuckets[[string]$_.id] } else { 0 } }; Descending = $false }, `
                @{ Expression = { if ($portfolioRank.ContainsKey([string]$_.id)) { 0 } else { 1 } }; Descending = $false }, `
                @{ Expression = { if ($portfolioRank.ContainsKey([string]$_.id)) { $portfolioRank[[string]$_.id] } else { 0 } }; Descending = $false }, `
                @{ Expression = {
                        $rid = [string]$_.id
                        if (-not $queueRel.ContainsKey($rid)) { $relOffQueue }
                        elseif ($queueSide[$rid] -eq 'ready') { $relReadySide }
                        elseif ($queueRel[$rid] -match '^\d+$') { [int]$queueRel[$rid] }
                        else { $relParked }
                    }; Descending = $false }, `
                @{ Expression = {
                        $rid = [string]$_.id
                        if ($queueRank.ContainsKey($rid)) { $queueRank[$rid] } else { [int]::MaxValue }
                    }; Descending = $false }, `
                @{ Expression = { [int]$_.priority }; Descending = $true }, `
                @{ Expression = { [string]$_.updated }; Descending = $true }, `
                @{ Expression = { [string]$_.id }; Descending = $false })
        }
    }

    # 3. Load active persistent skip-cache (read-only consume)
    $skipCachePath = Join-Path $PSScriptRoot 'skip-cache.ps1'
    $skipCache = [ordered]@{}
    $skipRaw = $null
    $skipCacheText = $null
    try {
        $skipCacheFile = Get-SzaPath 'skipCache'
        $skipCacheText = if (Test-SzaFileDoPath -Path $skipCacheFile -PathType Leaf -DotNet) { Get-SzaFileDoText -Path $skipCacheFile } else { '' }
    } catch {
        $skipCacheText = $null
    }
    if ($null -eq $skipCacheText -or $skipCacheText.Trim() -notin @('', '{}')) {
        try { $skipRaw = & { Set-StrictMode -Off; & $skipCachePath -Action list } 2>$null }
        catch { $skipRaw = $null }
    }
    if ($skipRaw -and $skipRaw.Trim() -ne '{}') {
        try {
            $parsed = $skipRaw | ConvertFrom-Json
            foreach ($prop in $parsed.PSObject.Properties) {
                $skipCache[$prop.Name] = $prop.Value
            }
        } catch {
            $skipCache = [ordered]@{}
        }
    }

    # 3.5. Load ticket leases held by other live sessions (read-only consume).
    $leaseSet = @{}
    $leasedDetail = New-Object System.Collections.Generic.List[object]
    $leasePath = (Get-SzaHarnessScript 'locks/ticket-lease.ps1')
    $leaseFilesPresent = $true
    try {
        $leaseRoot = Get-SzaEnv 'TICKET_LEASE_ROOT'
        if ([string]::IsNullOrWhiteSpace($leaseRoot)) { $leaseRoot = $projectRoot }
        $leaseDirOnDisk = Join-Path $leaseRoot (Get-SzaPath 'leasesDir' -Relative)
        $leaseFilesPresent = (Test-SzaFileDoPath -Path $leaseDirOnDisk -PathType Container -DotNet) -and (@(Get-SzaFileDoChildFiles -Path $leaseDirOnDisk -Filter '*.json' -IncludeHidden).Count -gt 0)
    } catch {
        $leaseFilesPresent = $true
    }
    if ($eligible.Count -gt 0 -and $leaseFilesPresent -and (Test-SzaFileDoPath -Path $leasePath -PathType Leaf -DotNet)) {
        $leaseRaw = $null
        try { $leaseRaw = & { Set-StrictMode -Off; & $leasePath -Verb Status -Json } 2>$null }
        catch { $leaseRaw = $null }
        if ($leaseRaw) {
            try {
                foreach ($l in @($leaseRaw | ConvertFrom-Json)) {
                    if ($l.mine) { continue }
                    $leaseSet[[string]$l.id] = $l
                }
            } catch {
                $leaseSet = @{}
            }
        }
    }

    # 4. Drop skip-cached + excluded + leased ids from the ranked list
    $skipCachedIds = New-Object System.Collections.Generic.List[string]
    $skipCacheOverriddenIds = New-Object System.Collections.Generic.List[string]
    $rankedLive = New-Object System.Collections.Generic.List[object]
    foreach ($r in $ranked) {
        $rid = [string]$r.id
        if ($skipCache.Contains($rid)) {
            $cachedReason = [string]$skipCache[$rid].reason
            if ($cachedReason -like 'blocker-not-verified*' -or $cachedReason -like 'blocker-cross-repo*' -or $cachedReason -like 'not-before*' -or $cachedReason -like 'stage-*' -or $cachedReason -like 'finishing-*') {
                $skipCacheOverriddenIds.Add($rid)
            } else {
                $skipCachedIds.Add($rid)
                continue
            }
        }
        if ($excludeSet.ContainsKey($rid)) { continue }
        if ($leaseSet.ContainsKey($rid)) {
            $held = $leaseSet[$rid]
            $leasedDetail.Add([PSCustomObject]@{
                id                = $rid
                sessionId         = [string]$held.sessionId
                host              = [string]$held.host
                reason            = [string]$held.reason
                last_seen_minutes = $held.lastSeenMinutes
                last_chat         = $null
            })
            continue
        }
        $rankedLive.Add($r)
    }

    # 5. Walk down the live ranked list.
    $autoSkipped = New-Object System.Collections.Generic.List[object]
    $malformed = New-Object System.Collections.Generic.List[string]
    $selected = $null
    $scan = 0
    $idleMap = if ($rankedLive.Count -gt 0) {
        $liveIds = New-Object System.Collections.Generic.List[string]($rankedLive.Count)
        foreach ($cand in $rankedLive) { $liveIds.Add([string]$cand.id) }
        Get-IdleRunMap -OnlyId $liveIds.ToArray()
    } else { @{} }

    # The candidate specs, read with one call before the walk opens them (CANONR-0818).
    if (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache') {
        Add-SzaFileDoTextCache -Path @(foreach ($cand in $rankedLive) {
                if ($cand.file) { [IO.Path]::Combine([string]$projectRoot, [string]$cand.file) }
            })
    }

    foreach ($cand in $rankedLive) {
        $selecting = ($null -eq $selected) -and ($MaxScan -le 0 -or $scan -lt $MaxScan)
        if (-not $selecting -and -not $CompleteScan) { break }
        $scan++
        $cid = [string]$cand.id

        $idleSeries = $idleMap[$cid]
        $idleSpecPath = ''
        try { $idleSpecPath = Join-Path $projectRoot ([string]$cand.file) } catch { $idleSpecPath = '' }
        if ($null -ne $idleSeries -and (Test-IdleRunHeld -Id $cid -SpecPath $idleSpecPath -Series $idleSeries)) {
            $autoSkipped.Add([PSCustomObject]@{
                id     = $cand.id
                reason = 'idle-hold'
                detail = ("{0} run(s) in a row did not move the status, last outcome '{1}' at {2} - held until the spec file is edited or a run moves the status; an explicit id is never held" -f `
                        $idleSeries.Count, $idleSeries.LastOutcome, $idleSeries.LastFinishedAt)
            })
            continue
        }

        $verdictMalformed = $false
        $verdictReason = $null
        $verdictDetail = $null
        try {
            if (-not (Test-SzaTicketId $cid)) { $verdictMalformed = $true }
            else {
                $specPath = Join-Path $projectRoot ([string]$cand.file)
                if (-not [IO.File]::Exists($specPath)) { $verdictMalformed = $true } # native-guard: loop site, a wrapper call costs about 21 ms per pass
                else {
                    $specText = Read-AutoSkipSpecText -Path $specPath
                    if ($null -eq $specText) { $verdictMalformed = $true }
                    else {
                        $inChain = ($null -ne $finishingMap -and $finishingMap.chainIds.Contains($cid))
                        $isBlocker = ($null -ne $finishingMap -and $finishingMap.blockerIds.Contains($cid))
                        $isPinned = $portfolioPinnedSet.Contains($cid)
                        $v = Get-SpecAutoSkip -Record $cand -SpecText $specText -SelfId $cid -Catalog $autoSkipCatalog -ReleasePrepState $releasePrepState -InReleaseChain $inChain -IsBlocker $isBlocker -IsPinned $isPinned
                        $verdictReason = $v.AutoSkip
                        $verdictDetail = $v.AutoSkipReason
                    }
                }
            }
        } catch {
            $verdictMalformed = $true
        }

        if ($verdictMalformed) { $malformed.Add($cid); continue }
        if ($verdictReason) {
            $autoSkipped.Add([PSCustomObject]@{
                id     = $cand.id
                reason = $verdictReason
                detail = $verdictDetail
            })
            continue
        }
        if (-not $selecting) { continue }
        $selected = [pscustomobject]@{
            id       = $cid
            name     = Get-AutoSkipField $cand 'name'
            title    = Get-AutoSkipField $cand 'title'
            status   = [string]$cand.status
            priority = [int]$cand.priority
            updated  = [string]$cand.updated
        }
        if (-not $CompleteScan) { break }
    }

    # 7. Compose result
    $rankedOut = New-Object System.Collections.Generic.List[object]($rankedLive.Count)
    foreach ($r in $rankedLive) {
        $rid = [string]$r.id
        $rankedOut.Add([PSCustomObject]@{
            id          = $r.id
            name        = $r.name
            title       = (Get-AutoSkipField $r 'title')
            status      = $r.status
            priority    = [int]$r.priority
            updated     = [string]$r.updated
            release     = $(if ($queueRel.ContainsKey($rid)) { $queueRel[$rid] } else { $null })
            side        = $(if ($queueSide.ContainsKey($rid)) { $queueSide[$rid] } else { $null })
            queue_order = $(if ($queueRank.ContainsKey($rid)) { $queueRank[$rid] } else { $null })
        })
    }

    $skipCacheOut = [PSCustomObject]@{}
    foreach ($k in $skipCache.Keys) {
        Add-Member -InputObject $skipCacheOut -MemberType NoteProperty -Name $k -Value $skipCache[$k]
    }

    return [PSCustomObject]@{
        total                     = $all.Count
        eligible_count            = $eligible.Count
        order_source              = ('{0}{1} (release package, then line order); catalog priority is the fallback' -f $(
                if ($portfolioRank.Count -gt 0) { "$($portfolioOrder.file) (the line order of the $($portfolioOrder.key): rows); then " } else { '' }
            ), (Get-SzaPath 'releaseQueue' -Relative))
        current_release           = $null
        release_prep              = [PSCustomObject]@{
            open          = [bool]$releasePrepState.open
            phase         = $releasePrepState.phase
            freeze_active = [bool]$releasePrepState.freezeActive
            warning       = $releasePrepState.warning
        }
        ranked                    = $rankedOut.ToArray()
        skip_cache                = $skipCacheOut
        skip_cached_ids           = $skipCachedIds.ToArray()
        skip_cache_overridden_ids = $skipCacheOverriddenIds.ToArray()
        excluded_ids              = $normalizedExcludeIds.ToArray()
        leased_ids                = $leasedDetail.ToArray()
        auto_skipped              = $autoSkipped.ToArray()
        malformed                 = $malformed.ToArray()
        scan_complete             = [bool]$CompleteScan
        claim_lost                = @()
        claimed                   = $false
        selected                  = $selected
        selected_none_reason      = $(
            if ($selected) { $null }
            elseif ($eligible.Count -eq 0) { 'queue-exhausted' }
            elseif ($rankedLive.Count -eq 0 -and $leasedDetail.Count -gt 0) { 'all-leased' }
            else { 'no-candidate' }
        )
    }
}
