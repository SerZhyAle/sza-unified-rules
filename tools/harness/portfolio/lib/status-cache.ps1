# Persistent exact-stamped cache for `pq status` (CANONR-1479).
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing.
# Stored outside the portfolio root under %LOCALAPPDATA%\sza\cache\pq-status-<hash>.json (same pattern as
# pq-breaker-<hash>.json and pq-deliveries-<hash>.json). Every cached entry is validated against exact
# (Length:LastWriteTimeUtc.Ticks) file stamps; any missing, corrupt, version-mismatched or unwritable cache
# fails open cleanly to recomputing live.

$script:PqStatusCacheVersion = 2

$script:PqStatusClosedStatuses = [Collections.Generic.HashSet[string]]::new(
    [string[]]@('Implemented', 'Verified', 'Archived', 'Rejected', 'Cancelled', 'Canceled', 'Superseded', 'Duplicate', 'Done'),
    [StringComparer]::OrdinalIgnoreCase
)

function Get-PqStatusSpecAgentLane([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.File]::Exists($Path)) { return [string[]]@() } # native-guard: status cache open-spec header check
    if (-not (Test-Path -LiteralPath 'Function:\Get-SzaAgentLane')) {
        $cg = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'spec_catalog\lib\complexity-grade.ps1'
        if ([IO.File]::Exists($cg)) { . $cg } # native-guard: lazy-load guard
    }
    if (-not (Test-Path -LiteralPath 'Function:\Get-SzaAgentLane')) { return [string[]]@() }
    try {
        $lines = if (Test-Path -LiteralPath 'Function:\Get-SzaFileDoTextLines') {
            @(Get-SzaFileDoTextLines -Path $Path -Head 40)
        } else {
            @([System.Linq.Enumerable]::Take([IO.File]::ReadLines($Path), 40))
        }
        return [string[]]@(Get-SzaAgentLane -Lines $lines)
    }
    catch { return [string[]]@() }
}

function Get-PqStatusCachePath([string]$Root) {
    $bytes = [Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($Root).ToLowerInvariant())
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).Substring(0, 16)
    $base = [Environment]::GetFolderPath('LocalApplicationData')
    if ([string]::IsNullOrWhiteSpace($base)) { $base = [IO.Path]::GetTempPath() }
    return [IO.Path]::Combine($base, 'sza', 'cache', "pq-status-$hash.json")
}

function New-PqStatusCache {
    return @{
        version      = $script:PqStatusCacheVersion
        repos        = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
        heldBlockers = $null
        passesToday  = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
        dirty        = $false
    }
}

function ConvertTo-PqStatusDict($Obj, [StringComparer]$Comparer = [StringComparer]::Ordinal) {
    $dict = [Collections.Generic.Dictionary[string, object]]::new($Comparer)
    if ($null -eq $Obj) { return $dict }
    if ($Obj -is [Collections.IDictionary]) {
        foreach ($k in $Obj.Keys) { $dict[[string]$k] = $Obj[$k] }
    }
    elseif ($Obj -is [Management.Automation.PSCustomObject]) {
        foreach ($p in $Obj.PSObject.Properties) { $dict[[string]$p.Name] = $p.Value }
    }
    return $dict
}

function ConvertTo-PqStatusStringMap($Obj, [StringComparer]$Comparer = [StringComparer]::Ordinal) {
    $dict = [Collections.Generic.Dictionary[string, object]]::new($Comparer)
    if ($null -eq $Obj) { return $dict }
    if ($Obj -is [Collections.IDictionary]) {
        foreach ($k in $Obj.Keys) {
            $v = $Obj[$k]
            $dict[[string]$k] = if ($null -eq $v) { $null } else { [string]$v }
        }
    }
    elseif ($Obj -is [Management.Automation.PSCustomObject]) {
        foreach ($p in $Obj.PSObject.Properties) {
            $v = $p.Value
            $dict[[string]$p.Name] = if ($null -eq $v) { $null } else { [string]$v }
        }
    }
    return $dict
}

function Read-PqStatusCache([string]$Root) {
    $fresh = New-PqStatusCache
    try {
        $path = Get-PqStatusCachePath $Root
        if (-not [IO.File]::Exists($path)) { return $fresh } # native-guard: one small cache file on the status path
        $raw = [IO.File]::ReadAllText($path) # native-guard: one small cache file on the status path
        if ([string]::IsNullOrWhiteSpace($raw)) { return $fresh }
        $doc = ConvertFrom-Json -InputObject $raw -DateKind String -NoEnumerate
        if ($null -eq $doc -or (Get-PqValue $doc 'version') -ne $script:PqStatusCacheVersion) { return $fresh }
        $fresh.repos = ConvertTo-PqStatusDict (Get-PqValue $doc 'repos') ([StringComparer]::Ordinal)
        $fresh.heldBlockers = Get-PqValue $doc 'heldBlockers'
        $fresh.passesToday = ConvertTo-PqStatusDict (Get-PqValue $doc 'passesToday') ([StringComparer]::OrdinalIgnoreCase)
        return $fresh
    }
    catch {
        return $fresh
    }
}

function Save-PqStatusCache([string]$Root, $Cache) {
    if ($null -eq $Cache) { return }
    try {
        $path = Get-PqStatusCachePath $Root
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path)) # native-guard: one small cache file on the status path
        $reposOut = [ordered]@{}
        foreach ($kv in $Cache.repos.GetEnumerator()) { $reposOut[$kv.Key] = $kv.Value }
        $passesOut = [ordered]@{}
        foreach ($kv in $Cache.passesToday.GetEnumerator()) { $passesOut[$kv.Key] = $kv.Value }
        $payload = [ordered]@{
            version      = $script:PqStatusCacheVersion
            repos        = $reposOut
            heldBlockers = $Cache.heldBlockers
            passesToday  = $passesOut
        }
        $json = ConvertTo-Json -InputObject $payload -Depth 16 -Compress
        $part = "$path.$PID.part"
        [IO.File]::WriteAllText($part, $json, [Text.UTF8Encoding]::new($false)) # native-guard: one small cache file on the status path
        [IO.File]::Move($part, $path, $true) # native-guard: one small cache file on the status path
    }
    catch { Write-Verbose "PqStatusCache: $($_.Exception.Message)" }
}

function Get-PqFileStamp([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    try {
        $fi = [IO.FileInfo]::new($Path) # native-guard: exact stamp check on status cache
        if (-not $fi.Exists) { return $null }
        return "$($fi.Length):$($fi.LastWriteTimeUtc.Ticks)"
    }
    catch { return $null }
}

function Test-PqFileStampsMatch($Stamps) {
    if ($null -eq $Stamps) { return $true }
    if ($Stamps -is [Collections.IDictionary]) {
        foreach ($k in $Stamps.Keys) {
            $want = $Stamps[$k]
            $got = Get-PqFileStamp ([string]$k)
            if ($null -eq $want) { if ($null -ne $got) { return $false } }
            elseif ($got -cne [string]$want) { return $false }
        }
        return $true
    }
    if ($Stamps -is [Management.Automation.PSCustomObject]) {
        foreach ($p in $Stamps.PSObject.Properties) {
            $want = $p.Value
            $got = Get-PqFileStamp ([string]$p.Name)
            if ($null -eq $want) { if ($null -ne $got) { return $false } }
            elseif ($got -cne [string]$want) { return $false }
        }
        return $true
    }
    return $false
}

function Add-PqStampEntry($Map, [string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return }
    $full = try { [IO.Path]::GetFullPath($Path) } catch { $Path }
    if (-not $Map.Contains($full)) {
        $Map[$full] = Get-PqFileStamp $full
    }
}

function Get-PqStatusRepoBundle {
    param(
        [Parameter(Mandatory)]$Registry,
        [Parameter(Mandatory)]$Cache,
        [Parameter(Mandatory)][hashtable]$LedgerSnaps
    )
    $repoList = @($Registry.repos)
    $activeKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $dirtyRepos = [Collections.Generic.List[object]]::new()
    $dirtyDirExists = [Collections.Generic.List[bool]]::new()

    foreach ($r in $repoList) {
        $key = [string]$r.key
        [void]$activeKeys.Add($key)
        $rPath = [string]$r.path
        $dirExists = $false
        try { $dirExists = (-not [string]::IsNullOrWhiteSpace($rPath)) -and [IO.Directory]::Exists($rPath) } catch { $dirExists = $false } # native-guard: exact stamp check on status cache
        $entry = $null
        $hit = $false
        if ($Cache.repos.TryGetValue($key, [ref]$entry) -and $null -ne $entry) {
            $ePath = [string](Get-PqValue $entry 'path' '')
            $eExists = [bool](Get-PqValue $entry 'dirExists' $false)
            if ($ePath -ceq $rPath -and $eExists -eq $dirExists) {
                if (-not $dirExists) { $hit = $true }
                elseif (Test-PqFileStampsMatch (Get-PqValue $entry 'stamps')) { $hit = $true }
            }
        }
        if (-not $hit) {
            $dirtyRepos.Add($r)
            $dirtyDirExists.Add($dirExists)
        }
    }

    # Prune removed repositories from cache.
    $staleKeys = @($Cache.repos.Keys | Where-Object { -not $activeKeys.Contains($_) })
    foreach ($sk in $staleKeys) {
        [void]$Cache.repos.Remove($sk)
        $Cache.dirty = $true
    }

    if ($dirtyRepos.Count -gt 0) {
        $dirtyExisting = [Collections.Generic.List[object]]::new()
        for ($i = 0; $i -lt $dirtyRepos.Count; $i++) {
            if ($dirtyDirExists[$i]) { $dirtyExisting.Add($dirtyRepos[$i]) }
        }
        $dirtyRegObj = [pscustomobject]@{ repos = $dirtyExisting.ToArray() }
        if ($dirtyExisting.Count -gt 0) {
            try { Add-PqRepoStateCache $dirtyRegObj } catch { }
        }

        $waitingStatuses = [Collections.Generic.HashSet[string]]::new([string[]]@($script:PqInboxKinds.Values | ForEach-Object { $_.status }), [StringComparer]::Ordinal)
        $dirtyRowsByKey = @{}
        $allDirtyRows = [Collections.Generic.List[object]]::new()
        $allDirtySkipped = [Collections.Generic.List[string]]::new()
        $dirtyPathsByKey = @{}
        $dirtySnapOk = @{}

        foreach ($r in $dirtyExisting) {
            $key = [string]$r.key
            $rRows = [Collections.Generic.List[object]]::new()
            $dirtyRowsByKey[$key] = $rRows
            $dirtySnapOk[$key] = $false
            try {
                $rpPaths = Get-PqRepoPaths -RepoPath ([string]$r.path)
                $dirtyPathsByKey[$key] = $rpPaths
                Add-PqSnapshotInboxRows -Repo $r -Snapshots $LedgerSnaps -Wanted $waitingStatuses -Rows $rRows
                foreach ($row in $rRows) { $allDirtyRows.Add($row) }
                $dirtySnapOk[$key] = $true
            }
            catch {
                $allDirtySkipped.Add("$key - $($_.Exception.Message)")
            }
        }

        # Batch-read all open specs (for **Agent:** lane detection, BlockQuestions, and release-prep) across dirty repos in one FileDO call.
        $specPaths = [Collections.Generic.List[string]]::new()
        foreach ($r in $dirtyExisting) {
            $key = [string]$r.key
            if (-not $dirtySnapOk[$key]) { continue }
            $snap = $LedgerSnaps[$key]
            if ($null -eq $snap) { continue }
            foreach ($rec in $snap.tickets.Values) {
                if ($rec.file -and (-not $script:PqStatusClosedStatuses.Contains([string]$rec.status) -or $rec.status -ceq 'BlockQuestions' -or $script:ReleasePrepEligibleStatuses -ccontains $rec.status)) {
                    $specPaths.Add([IO.Path]::Combine([string]$snap.root, [string]$rec.file))
                }
            }
        }
        if ($specPaths.Count -gt 0 -and (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache')) {
            try { Add-SzaFileDoTextCache -Path ([string[]]$specPaths.ToArray()) } catch { }
        }

        # Compute unbuilt backlog once for dirty repos that meet the Implemented threshold.
        $dirtyUnbuilt = [ordered]@{}
        if ($dirtyExisting.Count -gt 0) {
            try {
                $dirtyUnbuilt = Get-PqUnbuiltBacklog -Registry $dirtyRegObj -Rows $allDirtyRows.ToArray() -Skipped $allDirtySkipped.ToArray()
            }
            catch { $dirtyUnbuilt = [ordered]@{} }
        }

        for ($i = 0; $i -lt $dirtyRepos.Count; $i++) {
            $r = $dirtyRepos[$i]
            $key = [string]$r.key
            $rPath = [string]$r.path
            $dirExists = $dirtyDirExists[$i]
            $stamps = [ordered]@{}

            if (-not $dirExists) {
                $Cache.repos[$key] = [ordered]@{
                    path             = $rPath
                    dirExists        = $false
                    stamps           = $stamps
                    counts           = [ordered]@{ questions = 0; tests = 0; outside = 0; chain = 0; unbuilt = 0; approvals = 0 }
                    unbuilt          = $null
                    releasePrep      = $null
                    blockByOtherTask = @()
                    agentLaneTickets = @()
                }
                $Cache.dirty = $true
                continue
            }

            $rpPaths = $dirtyPathsByKey[$key]
            $rootPath = if ($null -ne $rpPaths) { [string]$rpPaths.Root } else { $rPath }
            Add-PqStampEntry $stamps ([IO.Path]::Combine($rootPath, '.sza-profile.json'))
            if ($null -ne $rpPaths) {
                Add-PqStampEntry $stamps ([string]$rpPaths.Ledger)
                Add-PqStampEntry $stamps (Get-ReleasePrepStatePath -SpecsDir ([string]$rpPaths.SpecsDir))
            }
            try {
                $rlDir = Resolve-RlDirForRepo $rootPath
                $rlFiles = Get-RlFiles $rlDir
                Add-PqStampEntry $stamps ([string]$rlFiles.Builds)
            }
            catch { }

            $counts = [ordered]@{ questions = 0; tests = 0; outside = 0; chain = 0; unbuilt = 0; approvals = 0 }
            $unbuiltEntry = $null
            $rpEntry = $null
            $btList = [Collections.Generic.List[string]]::new()
            $laneList = [Collections.Generic.List[object]]::new()

            if ($dirtySnapOk[$key]) {
                $repoRows = @($dirtyRowsByKey[$key])
                $c = Get-PqInboxCounts -Rows $repoRows
                foreach ($ck in @('questions', 'tests', 'outside', 'chain', 'unbuilt', 'approvals')) {
                    $counts[$ck] = [int]$c[$ck]
                }

                if ($dirtyUnbuilt.Contains($key)) {
                    $ub = $dirtyUnbuilt[$key]
                    if ($null -ne $ub) {
                        $unbuiltEntry = [ordered]@{
                            available   = [bool]$ub.available
                            why         = [string]$ub.why
                            lastBuiltAt = [string]$ub.lastBuiltAt
                            lastKind    = [string]$ub.lastKind
                            implemented = $ub.implemented
                            sinceBuild  = $ub.sinceBuild
                        }
                    }
                }

                $snap = $LedgerSnaps[$key]
                if ($null -ne $snap) {
                    $notes = $snap.statusNotes
                    foreach ($rec in $snap.tickets.Values) {
                        $isOpenTicket = -not $script:PqStatusClosedStatuses.Contains([string]$rec.status)
                        if ($rec.file -and ($isOpenTicket -or $rec.status -ceq 'BlockQuestions' -or $script:ReleasePrepEligibleStatuses -ccontains $rec.status)) {
                            $specFull = [IO.Path]::Combine([string]$snap.root, [string]$rec.file)
                            Add-PqStampEntry $stamps $specFull
                            if ($isOpenTicket) {
                                $lanes = Get-PqStatusSpecAgentLane $specFull
                                if (@($lanes).Count -gt 0) {
                                    $laneList.Add([ordered]@{
                                        id        = [string]$rec.id
                                        status    = [string]$rec.status
                                        agentLane = [string[]]$lanes
                                    })
                                }
                            }
                        }
                        if ([string]$rec.status -ceq 'BlockByOtherTask') {
                            $rid = [string]$rec.id
                            $rn = ''
                            if ($null -ne $notes -and $notes.TryGetValue($rid, [ref]$rn)) {
                                $rn = [regex]::Replace($rn, '\s*[\r\n]+\s*', ' ')
                            }
                            else { $rn = '' }
                            $btList.Add("$rid|$([string]$rec.file)|$rn")
                        }
                    }
                }

                try {
                    $rpState = Read-ReleasePrepState -SpecsDir $rpPaths.SpecsDir
                    $rpRecords = @(if ($snap.complete -and $snap.ledgerRead) {
                            foreach ($rec in $snap.tickets.Values) { if ($script:ReleasePrepEligibleStatuses -ccontains $rec.status) { $rec } }
                        })
                    if ($rpState.open) {
                        $notes = $snap.statusNotes
                        $rpRecords = @(foreach ($rec in $rpRecords) {
                            $rid = [string]$rec.id
                            $rn = if ($notes.ContainsKey($rid)) { [string]$notes[$rid] } else { '' }
                            [pscustomobject]@{
                                id = $rid; name = [string]$rec.name; status = [string]$rec.status
                                file = [string]$rec.file; type = [string]$rec.type
                                tags = @(if ($null -ne $rec.tags) { $rec.tags }); source = [string]$rec.source
                                kind = [string]$rec.kind; statusNote = $rn
                            }
                        })
                    }
                    $rpHeld = Get-ReleasePrepHeldCounts -SpecsDir $rpPaths.SpecsDir -ProjectRoot $rPath -Records $rpRecords -State $rpState
                    if ($rpState.open -or $rpState.warning -or $rpHeld.total -gt 0) {
                        $rpEntry = [ordered]@{
                            repo              = $key
                            open              = [bool]$rpState.open
                            finishing         = [bool]$rpState.open
                            phase             = $rpState.phase
                            freezeActive      = [bool]$rpState.freezeActive
                            heldReleasePrep   = [int]$rpHeld.releasePrep
                            heldAfterRelease  = [int]$rpHeld.afterRelease
                            heldNewEpics      = [int]$rpHeld.finishingNewEpic
                            releaseChainCount = [int]$rpHeld.releaseChainCount
                            releaseChainIds   = [string[]]@($rpHeld.releaseChainIds)
                            heldTotal         = [int]$rpHeld.total
                            warning           = $rpState.warning
                        }
                    }
                }
                catch { }
            }

            $btArr = $btList.ToArray()
            [Array]::Sort($btArr, [StringComparer]::Ordinal)

            $Cache.repos[$key] = [ordered]@{
                path             = $rPath
                dirExists        = $true
                stamps           = $stamps
                counts           = $counts
                unbuilt          = $unbuiltEntry
                releasePrep      = $rpEntry
                blockByOtherTask = $btArr
                agentLaneTickets = $laneList.ToArray()
            }
            $Cache.dirty = $true
        }
    }

    # Aggregate in registry order, normalizing deserialized JSON shapes to match live output exactly.
    $waiting = [ordered]@{ questions = 0; tests = 0; outside = 0; chain = 0; unbuilt = 0; approvals = 0 }
    $closedUnbuilt = [ordered]@{}
    $releasePrepList = [Collections.Generic.List[object]]::new()
    $btSigParts = [Collections.Generic.List[string]]::new()
    $agentLaneTicketsList = [Collections.Generic.List[object]]::new()

    foreach ($r in $repoList) {
        $key = [string]$r.key
        $entry = $null
        if (-not $Cache.repos.TryGetValue($key, [ref]$entry) -or $null -eq $entry) { continue }
        $c = Get-PqValue $entry 'counts'
        if ($null -ne $c) {
            foreach ($ck in @('questions', 'tests', 'outside', 'chain', 'unbuilt', 'approvals')) {
                $waiting[$ck] += [int](Get-PqValue $c $ck 0)
            }
        }
        $ub = Get-PqValue $entry 'unbuilt'
        if ($null -ne $ub) {
            $closedUnbuilt[$key] = [ordered]@{
                available   = [bool](Get-PqValue $ub 'available' $false)
                why         = [string](Get-PqValue $ub 'why' '')
                lastBuiltAt = [string](Get-PqValue $ub 'lastBuiltAt' '')
                lastKind    = [string](Get-PqValue $ub 'lastKind' '')
                implemented = (Get-PqValue $ub 'implemented' $null)
                sinceBuild  = (Get-PqValue $ub 'sinceBuild' $null)
            }
        }
        $rp = Get-PqValue $entry 'releasePrep'
        if ($null -ne $rp) {
            $chainRaw = Get-PqValue $rp 'releaseChainIds' @()
            $chainIds = [string[]]@(foreach ($cid in @($chainRaw)) { if ($null -ne $cid) { [string]$cid } })
            $releasePrepList.Add([ordered]@{
                repo              = [string](Get-PqValue $rp 'repo' $key)
                open              = [bool](Get-PqValue $rp 'open' $false)
                finishing         = [bool](Get-PqValue $rp 'finishing' $false)
                phase             = (Get-PqValue $rp 'phase' $null)
                freezeActive      = [bool](Get-PqValue $rp 'freezeActive' $false)
                heldReleasePrep   = [int](Get-PqValue $rp 'heldReleasePrep' 0)
                heldAfterRelease  = [int](Get-PqValue $rp 'heldAfterRelease' 0)
                heldNewEpics      = [int](Get-PqValue $rp 'heldNewEpics' 0)
                releaseChainCount = [int](Get-PqValue $rp 'releaseChainCount' 0)
                releaseChainIds   = $chainIds
                heldTotal         = [int](Get-PqValue $rp 'heldTotal' 0)
                warning           = (Get-PqValue $rp 'warning' $null)
            })
        }
        $btItems = @(foreach ($b in @(Get-PqValue $entry 'blockByOtherTask' @())) { if ($null -ne $b) { [string]$b } })
        $btSigParts.Add("$key`:$($btItems -join "`n")")
        foreach ($lt in @(Get-PqValue $entry 'agentLaneTickets' @())) {
            if ($null -eq $lt) { continue }
            $ltLanes = [string[]]@(foreach ($ln in @(Get-PqValue $lt 'agentLane' @())) { if ($null -ne $ln -and [string]$ln) { [string]$ln } })
            if (@($ltLanes).Count -gt 0) {
                $agentLaneTicketsList.Add([ordered]@{
                    repo      = $key
                    id        = [string](Get-PqValue $lt 'id' '')
                    status    = [string](Get-PqValue $lt 'status' '')
                    agentLane = $ltLanes
                })
            }
        }
    }

    return @{
        waiting          = $waiting
        closedUnbuilt    = $closedUnbuilt
        releasePrep      = $releasePrepList
        btSig            = ($btSigParts -join "`n---`n")
        agentLaneTickets = $agentLaneTicketsList
    }
}

function Normalize-PqHeldBlockerEntry($Entry) {
    return [pscustomobject]@{
        pair          = [string](Get-PqValue $Entry 'pair' '')
        status        = [string](Get-PqValue $Entry 'status' '')
        why           = [string](Get-PqValue $Entry 'why' '')
        holds         = [int](Get-PqValue $Entry 'holds' 0)
        otherProjects = [int](Get-PqValue $Entry 'otherProjects' 0)
    }
}

function Get-PqStatusHeldBlockersCached {
    param(
        [Parameter(Mandatory)]$Registry,
        [Parameter(Mandatory)]$Cache,
        [Parameter(Mandatory)][hashtable]$LedgerSnaps,
        [Parameter(Mandatory)][AllowEmptyString()][string]$BtSig
    )
    $repoList = @($Registry.repos)
    $repoFlags = (@($repoList | ForEach-Object { "$($_.key)|$($_.path)|$($_.enabled -eq $true)|$($_.hold -eq $true)" }) -join "`n")
    $qpHeld = Get-PqQueuePath $Registry
    $queueStamp = Get-PqFileStamp $qpHeld

    $hb = $Cache.heldBlockers
    if ($null -ne $hb) {
        $sameFlags = ([string](Get-PqValue $hb 'repoFlags' '') -ceq $repoFlags)
        $sameBt = ([string](Get-PqValue $hb 'btSig' '') -ceq $BtSig)
        $cachedQ = Get-PqValue $hb 'queueStamp'
        $sameQ = if ($null -eq $cachedQ) { $null -eq $queueStamp } else { $queueStamp -ceq [string]$cachedQ }
        if ($sameFlags -and $sameBt -and $sameQ -and (Test-PqFileStampsMatch (Get-PqValue $hb 'staticStamps'))) {
            $hasWaitUntil = [bool](Get-PqValue $hb 'hasWaitUntil' $false)
            $ledgerStamps = ConvertTo-PqStatusStringMap (Get-PqValue $hb 'ledgerStamps')
            $nodeMeta = ConvertTo-PqStatusDict (Get-PqValue $hb 'nodeMeta')
            $allNodesValid = $true
            foreach ($nRepo in $nodeMeta.Keys) {
                $wantStamp = $null
                [void]$ledgerStamps.TryGetValue($nRepo, [ref]$wantStamp)
                $curStamp = $null
                $rRec = $repoList | Where-Object { [string]$_.key -ceq $nRepo } | Select-Object -First 1
                if ($null -ne $rRec) {
                    try { $curStamp = Get-PqFileStamp (Get-PqRepoPaths -RepoPath ([string]$rRec.path)).Ledger } catch { $allNodesValid = $false; break }
                }
                $stampOk = if ($null -eq $wantStamp) { $null -eq $curStamp } else { $curStamp -ceq [string]$wantStamp }
                if ($stampOk) { continue }
                if ($hasWaitUntil -or -not $LedgerSnaps.ContainsKey($nRepo)) {
                    $allNodesValid = $false
                    break
                }
                $snap = $LedgerSnaps[$nRepo]
                if ($null -eq $snap -or -not $snap.complete) { $allNodesValid = $false; break }
                $notes = $snap.statusNotes
                $idMap = ConvertTo-PqStatusStringMap $nodeMeta[$nRepo]
                foreach ($tid in $idMap.Keys) {
                    $wantMeta = [string]$idMap[$tid]
                    $curMeta = '__MISSING__'
                    if ($snap.tickets.Contains($tid)) {
                        $tRec = $snap.tickets[$tid]
                        $rn = ''
                        if ($null -ne $notes -and $notes.TryGetValue($tid, [ref]$rn)) { $rn = [regex]::Replace($rn, '\s*[\r\n]+\s*', ' ') }
                        else { $rn = '' }
                        $curMeta = "$([string]$tRec.status)|$([string]$tRec.file)|$rn"
                    }
                    if ($curMeta -cne $wantMeta) { $allNodesValid = $false; break }
                }
                if (-not $allNodesValid) { break }
            }
            if ($allNodesValid) {
                return @(foreach ($item in @(Get-PqValue $hb 'result' @())) {
                        if ($null -ne $item) { Normalize-PqHeldBlockerEntry $item }
                    })
            }
        }
    }

    # Cache miss: compute held blockers using the shared $LedgerSnaps.
    $byKey = @{}
    foreach ($r in $repoList) { $byKey[[string]$r.key] = $r }
    $btRows = [Collections.Generic.List[object]]::new()
    foreach ($r in $repoList) {
        $key = [string]$r.key
        $entry = $null
        if (-not $Cache.repos.TryGetValue($key, [ref]$entry) -or $null -eq $entry) { continue }
        foreach ($line in @(Get-PqValue $entry 'blockByOtherTask' @())) {
            if ($null -eq $line) { continue }
            $parts = ([string]$line).Split('|', 3)
            if ($parts.Length -ge 1 -and $parts[0]) {
                $btRows.Add([pscustomobject]@{ repo = $key; id = $parts[0]; status = 'BlockByOtherTask' })
            }
        }
    }

    $queueHeldRows = @(if ([IO.File]::Exists($qpHeld)) { (Read-PqQueueFile -Path $qpHeld).held }) # native-guard: repeated by the status watch loop

    if ($null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaRankMemo')) { $global:SzaRankMemo = @{} }
    $preMemoKeys = [Collections.Generic.HashSet[string]]::new([string[]]@($global:SzaRankMemo.Keys), [StringComparer]::Ordinal)
    $preSnapKeys = [Collections.Generic.HashSet[string]]::new([string[]]@($LedgerSnaps.Keys), [StringComparer]::Ordinal)

    $graph = Get-PqBlockGraph $byKey $LedgerSnaps $btRows.ToArray()
    $rawHeld = @(Get-BlockHeld $graph.edges $repoList $queueHeldRows $graph.states)

    $staticStamps = [ordered]@{}
    $ledgerStampsOut = [ordered]@{}
    $nodeMetaOut = [ordered]@{}
    $hasWaitUntil = $false
    $touchedRepos = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)

    # Record specs read during the walk and check for Wait until: directives.
    foreach ($sk in @($LedgerSnaps.Keys)) {
        if ($sk -isnot [string]) { continue }
        if ($sk.StartsWith('spec|', [StringComparison]::Ordinal) -and -not $preSnapKeys.Contains($sk)) {
            $sp = $sk.Substring(5)
            Add-PqStampEntry $staticStamps $sp
            $stxt = [string]$LedgerSnaps[$sk]
            if ($stxt.IndexOf('Wait until:', [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $hasWaitUntil = $true
            }
        }
    }
    # Record INDEX.md phase files checked during the walk.
    foreach ($mk in @($global:SzaRankMemo.Keys)) {
        if ($mk -isnot [string]) { continue }
        if ($mk.StartsWith('phases|', [StringComparison]::Ordinal) -and -not $preMemoKeys.Contains($mk)) {
            Add-PqStampEntry $staticStamps ($mk.Substring(7))
        }
    }
    # Record node metadata and touched repositories (both sources and targets of edges).
    $allNodes = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($kv in $graph.edges.GetEnumerator()) {
        [void]$allNodes.Add([string]$kv.Key)
        foreach ($tgt in @($kv.Value)) { if ($tgt) { [void]$allNodes.Add([string]$tgt) } }
    }
    foreach ($node in $allNodes) {
        $nRepo, $nId = $node -split ':', 2
        if (-not $nRepo -or -not $nId -or -not $byKey.ContainsKey($nRepo)) { continue }
        [void]$touchedRepos.Add($nRepo)
        if (-not $nodeMetaOut.Contains($nRepo)) { $nodeMetaOut[$nRepo] = [ordered]@{} }
        $snap = $LedgerSnaps[$nRepo]
        if ($null -ne $snap -and $snap.complete -and $snap.tickets.Contains($nId)) {
            $tRec = $snap.tickets[$nId]
            $rn = ''
            $notes = $snap.statusNotes
            if ($null -ne $notes -and $notes.TryGetValue($nId, [ref]$rn)) { $rn = [regex]::Replace($rn, '\s*[\r\n]+\s*', ' ') }
            else { $rn = '' }
            $nodeMetaOut[$nRepo][$nId] = "$([string]$tRec.status)|$([string]$tRec.file)|$rn"
        }
        else {
            $nodeMetaOut[$nRepo][$nId] = '__MISSING__'
        }
    }
    foreach ($tr in $touchedRepos) {
        try {
            $tp = Get-PqRepoPaths -RepoPath ([string]$byKey[$tr].path)
            $ledgerStampsOut[$tr] = Get-PqFileStamp ([string]$tp.Ledger)
            Add-PqStampEntry $staticStamps ([IO.Path]::Combine([string]$tp.Root, '.sza-profile.json'))
            if (-not $LedgerSnaps.ContainsKey("archive|$tr")) {
                Add-PqStampEntry $staticStamps ([string]$tp.Archive)
            }
        }
        catch { }
    }

    $storedResult = @(foreach ($item in $rawHeld) {
            [ordered]@{
                pair          = [string]$item.pair
                status        = [string]$item.status
                why           = [string]$item.why
                holds         = [int]$item.holds
                otherProjects = [int]$item.otherProjects
            }
        })

    $Cache.heldBlockers = [ordered]@{
        repoFlags    = $repoFlags
        queueStamp   = $queueStamp
        btSig        = $BtSig
        hasWaitUntil = $hasWaitUntil
        staticStamps = $staticStamps
        ledgerStamps = $ledgerStampsOut
        nodeMeta     = $nodeMetaOut
        result       = $storedResult
    }
    $Cache.dirty = $true

    return @(foreach ($item in $rawHeld) { Normalize-PqHeldBlockerEntry $item })
}

function Get-PqStatusPassesTodayCached {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)]$Cache
    )
    $passesToday = [ordered]@{}
    $logDir = Join-Path $Root 'log'
    if (-not [IO.Directory]::Exists($logDir)) { # native-guard: hot status scan over event log
        if ($Cache.passesToday.Count -gt 0) { $Cache.passesToday.Clear(); $Cache.dirty = $true }
        return $passesToday
    }

    $now = [DateTimeOffset]::Now
    $localToday = $now.LocalDateTime.Date
    $localDayStr = $localToday.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    $since = $localToday.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture)
    $dates = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($d in -1, 0, 1) { $null = $dates.Add($now.AddDays($d).UtcDateTime.ToString('yyyy-MM-dd')) }

    $seenFiles = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $markCap = 256

    foreach ($date in $dates) {
        $files = try { [IO.Directory]::EnumerateFiles($logDir, "events-$date.*.jsonl") } catch { @() } # native-guard: hot status scan over event log
        foreach ($f in $files) {
            if ($f -cmatch '\.(cli|imp|an)-[0-9]+\.jsonl$') { continue }
            [void]$seenFiles.Add($f)
            $fi = $null
            try { $fi = [IO.FileInfo]::new($f) } catch { continue } # native-guard: exact stamp check on status cache
            if (-not $fi.Exists) { continue }
            $len = $fi.Length
            $ticks = $fi.LastWriteTimeUtc.Ticks

            $entry = $null
            if ($Cache.passesToday.TryGetValue($f, [ref]$entry) -and $null -ne $entry) {
                $eDay = [string](Get-PqValue $entry 'localDate' '')
                $eLen = [long](Get-PqValue $entry 'len' -1)
                $eTicks = [long](Get-PqValue $entry 'ticks' -1)
                if ($eDay -ceq $localDayStr -and $eLen -eq $len -and $eTicks -eq $ticks) {
                    continue
                }
            }

            $counts = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
            $firstTs = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
            $didAppend = $false
            $newOffset = [long]0
            $newMarkLen = 0
            $newMark = ''

            if ($null -ne $entry -and [string](Get-PqValue $entry 'localDate' '') -ceq $localDayStr) {
                $eOffset = [long](Get-PqValue $entry 'offset' 0)
                $eMarkLen = [int](Get-PqValue $entry 'markLen' 0)
                $eMark = [string](Get-PqValue $entry 'mark' '')
                if ($eMarkLen -gt 0 -and $eOffset -ge $eMarkLen -and $len -gt $eOffset) {
                    try {
                        $fs = [IO.FileStream]::new($f, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)) # native-guard: append-only event log delta read
                        try {
                            $start = $eOffset - $eMarkLen
                            $null = $fs.Seek($start, [IO.SeekOrigin]::Begin)
                            $bytes = Read-PqStreamBytes $fs
                        }
                        finally { $fs.Dispose() }
                        if ($bytes.Length -ge $eMarkLen -and [Convert]::ToBase64String($bytes, 0, $eMarkLen) -ceq $eMark) {
                            $didAppend = $true
                            $oldCounts = ConvertTo-PqStatusDict (Get-PqValue $entry 'counts')
                            foreach ($ck in $oldCounts.Keys) { $counts[$ck] = [int]$oldCounts[$ck] }
                            $oldFirst = ConvertTo-PqStatusDict (Get-PqValue $entry 'firstTs')
                            foreach ($fk in $oldFirst.Keys) { $firstTs[$fk] = [string]$oldFirst[$fk] }

                            $lastLf = [Array]::LastIndexOf($bytes, [byte]10)
                            if ($lastLf -ge $eMarkLen) {
                                $sliceLen = $lastLf - $eMarkLen + 1
                                $slice = [byte[]]::new($sliceLen)
                                [Array]::Copy($bytes, $eMarkLen, $slice, 0, $sliceLen)
                                $parsed = ConvertFrom-PqDayBytes -Bytes $slice -Name ([IO.Path]::GetFileName($f)) -EventName 'pass.end' -Since $since
                                foreach ($e in $parsed.events) {
                                    $ts = [DateTimeOffset]::MinValue
                                    $tsStr = [string]$e.ts
                                    if ([DateTimeOffset]::TryParse($tsStr, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$ts) -and $ts.LocalDateTime.Date -eq $localToday) {
                                        $oc = [string]$e.d.outcome
                                        if ($counts.ContainsKey($oc)) { $counts[$oc] = $counts[$oc] + 1 } else { $counts[$oc] = 1 }
                                        if (-not $firstTs.ContainsKey($oc) -or [string]::CompareOrdinal($tsStr, $firstTs[$oc]) -lt 0) { $firstTs[$oc] = $tsStr }
                                    }
                                }
                                $newOffset = $start + $lastLf + 1
                                $newMarkLen = [int][Math]::Min($lastLf + 1, $markCap)
                                $newMark = [Convert]::ToBase64String($bytes, $lastLf + 1 - $newMarkLen, $newMarkLen)
                            }
                            else {
                                $newOffset = $eOffset
                                $newMarkLen = $eMarkLen
                                $newMark = $eMark
                            }
                        }
                    }
                    catch { $didAppend = $false }
                }
            }

            if (-not $didAppend) {
                $counts.Clear()
                $firstTs.Clear()
                try {
                    $fs = [IO.FileStream]::new($f, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)) # native-guard: event log read for status cache
                    try { $bytes = Read-PqStreamBytes $fs }
                    finally { $fs.Dispose() }
                    $lastLf = [Array]::LastIndexOf($bytes, [byte]10)
                    if ($lastLf -ge 0) {
                        $sliceLen = $lastLf + 1
                        $slice = [byte[]]::new($sliceLen)
                        [Array]::Copy($bytes, 0, $slice, 0, $sliceLen)
                        $parsed = ConvertFrom-PqDayBytes -Bytes $slice -Name ([IO.Path]::GetFileName($f)) -EventName 'pass.end' -Since $since
                        foreach ($e in $parsed.events) {
                            $ts = [DateTimeOffset]::MinValue
                            $tsStr = [string]$e.ts
                            if ([DateTimeOffset]::TryParse($tsStr, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$ts) -and $ts.LocalDateTime.Date -eq $localToday) {
                                $oc = [string]$e.d.outcome
                                if ($counts.ContainsKey($oc)) { $counts[$oc] = $counts[$oc] + 1 } else { $counts[$oc] = 1 }
                                if (-not $firstTs.ContainsKey($oc) -or [string]::CompareOrdinal($tsStr, $firstTs[$oc]) -lt 0) { $firstTs[$oc] = $tsStr }
                            }
                        }
                        $newOffset = [long]$sliceLen
                        $newMarkLen = [int][Math]::Min($sliceLen, $markCap)
                        $newMark = [Convert]::ToBase64String($bytes, $sliceLen - $newMarkLen, $newMarkLen)
                    }
                }
                catch { continue }
            }

            $countsObj = [ordered]@{}
            foreach ($kv in $counts.GetEnumerator()) { $countsObj[$kv.Key] = [int]$kv.Value }
            $firstObj = [ordered]@{}
            foreach ($kv in $firstTs.GetEnumerator()) { $firstObj[$kv.Key] = [string]$kv.Value }
            $Cache.passesToday[$f] = [ordered]@{
                localDate = $localDayStr
                len       = $len
                ticks     = $ticks
                offset    = $newOffset
                markLen   = $newMarkLen
                mark      = $newMark
                counts    = $countsObj
                firstTs   = $firstObj
            }
            $Cache.dirty = $true
        }
    }

    # Prune stale day or deleted files.
    $stalePaths = @($Cache.passesToday.Keys | Where-Object {
            -not $seenFiles.Contains($_) -or [string](Get-PqValue $Cache.passesToday[$_] 'localDate' '') -cne $localDayStr
        })
    foreach ($sp in $stalePaths) {
        [void]$Cache.passesToday.Remove($sp)
        $Cache.dirty = $true
    }

    $totalCounts = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
    $minFirstTs = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($kv in $Cache.passesToday.GetEnumerator()) {
        $entry = $kv.Value
        $cMap = ConvertTo-PqStatusDict (Get-PqValue $entry 'counts')
        foreach ($ck in $cMap.Keys) {
            if ($totalCounts.ContainsKey($ck)) { $totalCounts[$ck] = $totalCounts[$ck] + [int]$cMap[$ck] }
            else { $totalCounts[$ck] = [int]$cMap[$ck] }
        }
        $fMap = ConvertTo-PqStatusDict (Get-PqValue $entry 'firstTs')
        foreach ($fk in $fMap.Keys) {
            $tsVal = [string]$fMap[$fk]
            if (-not $minFirstTs.ContainsKey($fk) -or [string]::CompareOrdinal($tsVal, $minFirstTs[$fk]) -lt 0) {
                $minFirstTs[$fk] = $tsVal
            }
        }
    }

    $orderedOutcomes = @($totalCounts.Keys | Sort-Object -Property @{ Expression = { $minFirstTs[$_] } }, @{ Expression = { $_ } })
    foreach ($oc in $orderedOutcomes) { $passesToday[$oc] = [int]$totalCounts[$oc] }
    return $passesToday
}
