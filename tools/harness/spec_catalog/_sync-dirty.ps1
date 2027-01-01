#requires -Version 7.0
# Per-repository atomic dirty spool with CAS mutex and sync-mode helper (TASK-FLOW 0.88 section 63).
# Dot-sourced by _lib.ps1 (and safe to dot-source standalone); defines functions only.
# Deliberately sets no Set-StrictMode at top level so callers keep their own strictness,
# while every function body is safe under Set-StrictMode -Version Latest.

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

function Get-SzaSyncMode {
    <#
    .SYNOPSIS
        Returns 'sync' or 'async' based on -Sync and SZA_SYNC_MODE.
        Defaults to 'async' (CANONR-1156); -Sync and SZA_SYNC_MODE=sync are the synchronous escape hatches.
    #>
    param([switch] $Sync)
    if ($Sync) { return 'sync' }
    $raw = [Environment]::GetEnvironmentVariable('SZA_SYNC_MODE')
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        $norm = $raw.Trim().ToLowerInvariant()
        if ($norm -ceq 'async') { return 'async' }
        if ($norm -ceq 'sync') { return 'sync' }
    }
    return 'async'
}

function Import-SzaDirtyPathsLib {
    if (-not (Test-Path -LiteralPath 'Function:\Find-PqRegisteredRepo') -or
        -not (Test-Path -LiteralPath 'Function:\Get-PqPath') -or
        -not (Test-Path -LiteralPath 'Function:\Assert-PqSegment') -or
        -not (Test-Path -LiteralPath 'Function:\Get-PqRoot') -or
        -not (Test-Path -LiteralPath 'Function:\Get-PqValue')) {
        $pathsLib = Join-Path $PSScriptRoot '..\portfolio\lib\paths.ps1'
        if (Test-Path -LiteralPath $pathsLib) {
            . $pathsLib
        }
    }
}

function Get-SzaDirtyMutexName {
    param([Parameter(Mandatory)][string] $Path)
    $norm = [IO.Path]::GetFullPath($Path).ToLowerInvariant()
    $bytes = [Text.Encoding]::UTF8.GetBytes($norm)
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    return "Sza-Dirty-$hash"
}

function Invoke-WithSzaDirtyMutex {
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][scriptblock] $Body,
        [int] $TimeoutMs = 10000
    )
    $mutex = [Threading.Mutex]::new($false, (Get-SzaDirtyMutexName -Path $Path))
    $acquired = $false
    try {
        try {
            $acquired = $mutex.WaitOne($TimeoutMs)
        } catch [Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if (-not $acquired) {
            throw "Dirty spool mutex busy (waited ${TimeoutMs}ms): $Path"
        }
        return (& $Body)
    } finally {
        if ($acquired) {
            try { $mutex.ReleaseMutex() } catch { }
        }
        $mutex.Dispose()
    }
}

function Invoke-SzaDirtyMoveReplace {
    param(
        [Parameter(Mandatory)][string] $Source,
        [Parameter(Mandatory)][string] $Destination,
        [int] $TimeoutMs = 3000
    )
    if (Test-Path -LiteralPath 'Function:\Move-ReplaceFile') {
        Move-ReplaceFile -Source $Source -Destination $Destination -TimeoutMs $TimeoutMs
        return
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $delay = 10
    while ($true) {
        try {
            Move-SzaFileDoReplace -Source $Source -Destination $Destination
            return
        } catch [IO.IOException], [UnauthorizedAccessException] {
            if ($sw.ElapsedMilliseconds -ge $TimeoutMs) { throw }
            Start-Sleep -Milliseconds $delay
            if ($delay -lt 100) { $delay *= 2 }
        }
    }
}

function Resolve-SzaDirtyDir {
    param([string] $PortfolioRoot = '')
    if (-not [string]::IsNullOrWhiteSpace($PortfolioRoot)) {
        $fullRoot = [IO.Path]::GetFullPath($PortfolioRoot)
        return (Join-Path (Join-Path $fullRoot 'run') 'dirty')
    }
    Import-SzaDirtyPathsLib
    return (Get-PqPath -Kind dirtyDir)
}

function Get-SzaDirtyObjectProp {
    param(
        $Object,
        [Parameter(Mandatory)][string] $Name,
        $Default = $null
    )
    if ($null -eq $Object) { return $Default }
    if ($Object -is [Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -ne $p) { return $p.Value }
    return $Default
}

function Test-SzaDirtyObjectHasProp {
    param(
        $Object,
        [Parameter(Mandatory)][string] $Name
    )
    if ($null -eq $Object) { return $false }
    if ($Object -is [Collections.IDictionary]) { return $Object.Contains($Name) }
    return ($null -ne $Object.PSObject.Properties[$Name])
}

function Resolve-SzaPortfolioDirtyPath {
    param(
        [string] $ProjectRoot = '',
        [string] $PortfolioRoot = '',
        [switch] $Detailed
    )
    $altDir = if (Test-Path -LiteralPath 'Function:\Get-SzaEnv') {
        Get-SzaEnv 'SPEC_CATALOG_DIR'
    } else {
        [Environment]::GetEnvironmentVariable('SZA_SPEC_CATALOG_DIR')
    }
    if (-not [string]::IsNullOrWhiteSpace($altDir)) {
        $fallbackPath = Join-Path $altDir '.sza-overview-dirty.json'
        $proj = if (-not [string]::IsNullOrWhiteSpace($ProjectRoot)) {
            $ProjectRoot
        } elseif ($null -ne (Get-Variable -Name RepoRoot -Scope Script -ErrorAction Ignore) -and $script:RepoRoot) {
            [string]$script:RepoRoot
        } else {
            ''
        }
        if ($Detailed) {
            return [pscustomobject]@{
                Path          = $fallbackPath
                Repo          = ''
                RepoRoot      = $proj
                IsSpool       = $false
                PortfolioRoot = ''
            }
        }
        return [string]$fallbackPath
    }

    $scriptRepoRoot = ''
    $rrVar = Get-Variable -Name RepoRoot -Scope Script -ErrorAction Ignore
    if ($null -ne $rrVar -and $rrVar.Value) { $scriptRepoRoot = [string]$rrVar.Value }

    $projRoot = if (-not [string]::IsNullOrWhiteSpace($ProjectRoot)) {
        [IO.Path]::GetFullPath($ProjectRoot)
    } elseif (-not [string]::IsNullOrWhiteSpace($scriptRepoRoot)) {
        [IO.Path]::GetFullPath($scriptRepoRoot)
    } elseif (Test-Path -LiteralPath 'Function:\Get-SzaProjectRoot') {
        [IO.Path]::GetFullPath((Get-SzaProjectRoot))
    } else {
        ''
    }

    if (-not [string]::IsNullOrWhiteSpace($projRoot)) {
        try {
            Import-SzaDirtyPathsLib
            $hasOverride = -not [string]::IsNullOrWhiteSpace($PortfolioRoot)
            $pqRoot = if ($hasOverride) { [IO.Path]::GetFullPath($PortfolioRoot) } else { Get-PqRoot }
            $regPath = Join-Path $pqRoot 'repos.json'
            $cacheKey = "$projRoot|$pqRoot"
            $cache = [AppDomain]::CurrentDomain.GetData('SzaDirtyTargetCache')
            if ($null -eq $cache) {
                $cache = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
                [AppDomain]::CurrentDomain.SetData('SzaDirtyTargetCache', $cache)
            }
            $regFi = [IO.FileInfo]::new($regPath) # native-guard: hot-path repos.json stamp check for dirty spool cache
            $cached = $null
            if ($regFi.Exists -and $cache.TryGetValue($cacheKey, [ref]$cached) -and
                $cached.Ticks -eq $regFi.LastWriteTimeUtc.Ticks -and $cached.Length -eq $regFi.Length) {
                if ($Detailed) { return $cached.Detailed }
                return [string]$cached.Detailed.Path
            }
            $lookup = Find-PqRegisteredRepo -ProjectRoot $projRoot -RegistryPath $regPath
            if ($lookup.ok -and $lookup.found -and $null -ne $lookup.repo) {
                $repoKey = [string](Get-PqValue $lookup.repo 'key')
                if (-not [string]::IsNullOrWhiteSpace($repoKey)) {
                    Assert-PqSegment 'Repo' $repoKey
                    $spoolPath = Join-Path (Join-Path (Join-Path $pqRoot 'run') 'dirty') "$repoKey.json"
                    $detailedObj = [pscustomobject]@{
                        Path          = $spoolPath
                        Repo          = $repoKey
                        RepoRoot      = $projRoot
                        IsSpool       = $true
                        PortfolioRoot = $pqRoot
                    }
                    if ($regFi.Exists) {
                        $cache[$cacheKey] = @{
                            Ticks    = $regFi.LastWriteTimeUtc.Ticks
                            Length   = $regFi.Length
                            Detailed = $detailedObj
                        }
                    }
                    if ($Detailed) {
                        return $detailedObj
                    }
                    return [string]$spoolPath
                }
            }
        } catch {
            # Invalid SZA_PORTFOLIO_ROOT or unreadable registry falls back to single-repo marker.
        }
    }

    $sameAsScriptRoot = (-not [string]::IsNullOrWhiteSpace($projRoot)) -and
        (-not [string]::IsNullOrWhiteSpace($scriptRepoRoot)) -and
        ([string]::Equals($projRoot.TrimEnd('\', '/'), [IO.Path]::GetFullPath($scriptRepoRoot).TrimEnd('\', '/'), [StringComparison]::OrdinalIgnoreCase))

    $fallbackPath = ''
    if (($sameAsScriptRoot -or [string]::IsNullOrWhiteSpace($projRoot)) -and (Test-Path -LiteralPath 'Function:\Get-OverviewDirtyMarkerPath')) {
        $fallbackPath = Get-OverviewDirtyMarkerPath
    } elseif (-not [string]::IsNullOrWhiteSpace($projRoot) -and (Test-Path -LiteralPath 'Function:\Get-SzaPath')) {
        $tempRel = Get-SzaPath 'tempDir' -Relative
        $fallbackPath = Join-Path (Join-Path $projRoot $tempRel) 'sza-overview-dirty.json'
    } else {
        $overviewLib = Join-Path $PSScriptRoot '_overview-dirty.ps1'
        if (-not (Test-Path -LiteralPath 'Function:\Get-OverviewDirtyMarkerPath') -and (Test-Path -LiteralPath $overviewLib)) {
            . $overviewLib
        }
        if (-not [string]::IsNullOrWhiteSpace($projRoot) -and (Test-Path -LiteralPath 'Function:\Get-SzaPath')) {
            $tempRel = Get-SzaPath 'tempDir' -Relative
            $fallbackPath = Join-Path (Join-Path $projRoot $tempRel) 'sza-overview-dirty.json'
        } elseif (Test-Path -LiteralPath 'Function:\Get-OverviewDirtyMarkerPath') {
            $fallbackPath = Get-OverviewDirtyMarkerPath
        }
    }

    if ($Detailed) {
        return [pscustomobject]@{
            Path          = $fallbackPath
            Repo          = ''
            RepoRoot      = $projRoot
            IsSpool       = $false
            PortfolioRoot = ''
        }
    }
    return [string]$fallbackPath
}

function ConvertTo-SzaNormalizedBlockLink {
    param(
        $Item,
        [switch] $Strict
    )
    $id = [string](Get-SzaDirtyObjectProp $Item 'id' '')
    $opRaw = [string](Get-SzaDirtyObjectProp $Item 'op' '')
    $op = $opRaw.Trim().ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($id) -or $op -cnotin @('link', 'release')) {
        if ($Strict) {
            throw "SzaDirtyBlockLinkInvalid: blockLink requires non-empty 'id' and 'op' in ('link','release'); got id='$id' op='$opRaw'"
        }
        return $null
    }
    return [pscustomobject]@{
        id          = $id
        op          = $op
        oldStatus   = [string](Get-SzaDirtyObjectProp $Item 'oldStatus' '')
        newStatus   = [string](Get-SzaDirtyObjectProp $Item 'newStatus' '')
        noteChanged = [bool](Get-SzaDirtyObjectProp $Item 'noteChanged' $false)
    }
}

function Read-SzaDirtySpoolEntry {
    param(
        [Parameter(Mandatory)][string] $Path,
        [switch] $QuarantineCorrupt
    )
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.File]::Exists($Path)) { return $null } # native-guard: hot-path existence check
    $repoHint = [IO.Path]::GetFileNameWithoutExtension($Path)
    $corruptErr = ''
    try {
        $raw = Get-SzaFileDoText -Path $Path -WarningAction SilentlyContinue
        if ([string]::IsNullOrWhiteSpace($raw)) {
            throw 'file is empty'
        }
        $obj = ConvertFrom-Json -InputObject $raw -DateKind String -ErrorAction Stop
        if ($null -eq $obj -or ($obj -isnot [Management.Automation.PSCustomObject] -and $obj -isnot [Collections.IDictionary])) {
            throw 'root JSON value is not an object'
        }
        $schemaVer = 1
        if (Test-SzaDirtyObjectHasProp $obj 'schema') {
            $rawSchema = Get-SzaDirtyObjectProp $obj 'schema'
            $parsedSchema = 0
            if ($null -eq $rawSchema -or $rawSchema -is [bool] -or -not [int]::TryParse([string]$rawSchema, [ref]$parsedSchema)) {
                throw "invalid schema value '$rawSchema'"
            }
            $schemaVer = $parsedSchema
        }
        if ($schemaVer -gt 1) {
            return [pscustomobject]@{
                ok             = $false
                status         = 'unsupported-schema'
                error          = "Unsupported dirty spool schema $schemaVer at $Path (max supported: 1)"
                path           = $Path
                movedTo        = ''
                schema         = $schemaVer
                repo           = $repoHint
                repoRoot       = ''
                seq            = 0
                nonce          = ''
                firstAtUtc     = ''
                updatedAtUtc   = ''
                needsLocal     = $false
                needsPortfolio = $false
                needsArrange   = $false
                blockLinks     = [object[]]@()
                data           = $null
            }
        }
        if ($schemaVer -lt 1) {
            throw "invalid schema version $schemaVer"
        }

        $repoVal = [string](Get-SzaDirtyObjectProp $obj 'repo' '')
        if ([string]::IsNullOrWhiteSpace($repoVal)) { $repoVal = $repoHint }
        $repoRootVal = [string](Get-SzaDirtyObjectProp $obj 'repoRoot' '')
        $seqVal = 0
        $rawSeq = Get-SzaDirtyObjectProp $obj 'seq' 0
        if ($null -ne $rawSeq) { [void][int]::TryParse([string]$rawSeq, [ref]$seqVal) }
        $nonceVal = [string](Get-SzaDirtyObjectProp $obj 'nonce' '')
        $updatedVal = [string](Get-SzaDirtyObjectProp $obj 'updatedAtUtc' '')
        if ([string]::IsNullOrWhiteSpace($updatedVal)) {
            $updatedVal = [string](Get-SzaDirtyObjectProp $obj 'updatedAt' '')
        }
        $firstVal = [string](Get-SzaDirtyObjectProp $obj 'firstAtUtc' '')
        if ([string]::IsNullOrWhiteSpace($firstVal)) { $firstVal = $updatedVal }
        $needsLocal = [bool](Get-SzaDirtyObjectProp $obj 'needsLocal' $false)
        $needsPortfolio = [bool](Get-SzaDirtyObjectProp $obj 'needsPortfolio' $false)
        $needsArrange = [bool](Get-SzaDirtyObjectProp $obj 'needsArrange' $false)

        $linksList = [Collections.Generic.List[object]]::new()
        $rawLinks = Get-SzaDirtyObjectProp $obj 'blockLinks' $null
        if ($null -ne $rawLinks) {
            foreach ($item in @($rawLinks)) {
                $normLink = ConvertTo-SzaNormalizedBlockLink -Item $item
                if ($null -ne $normLink) { $linksList.Add($normLink) }
            }
        }
        $linksArr = [object[]]$linksList.ToArray()

        $dataObj = [pscustomobject][ordered]@{
            schema         = 1
            repo           = $repoVal
            repoRoot       = $repoRootVal
            seq            = $seqVal
            nonce          = $nonceVal
            firstAtUtc     = $firstVal
            updatedAtUtc   = $updatedVal
            needsLocal     = $needsLocal
            needsPortfolio = $needsPortfolio
            needsArrange   = $needsArrange
            blockLinks     = $linksArr
        }

        return [pscustomobject]@{
            ok             = $true
            status         = 'ok'
            error          = ''
            path           = $Path
            movedTo        = ''
            schema         = 1
            repo           = $repoVal
            repoRoot       = $repoRootVal
            seq            = $seqVal
            nonce          = $nonceVal
            firstAtUtc     = $firstVal
            updatedAtUtc   = $updatedVal
            needsLocal     = $needsLocal
            needsPortfolio = $needsPortfolio
            needsArrange   = $needsArrange
            blockLinks     = $linksArr
            data           = $dataObj
        }
    } catch {
        $corruptErr = $_.Exception.Message
    }

    $movedTo = ''
    if ($QuarantineCorrupt) {
        $stamp = [DateTime]::UtcNow.ToString('yyyyMMddHHmmssfff', [Globalization.CultureInfo]::InvariantCulture)
        $corruptTarget = "$Path.corrupt-$stamp-$PID"
        try {
            Invoke-SzaDirtyMoveReplace -Source $Path -Destination $corruptTarget
            $movedTo = $corruptTarget
        } catch {
            # Never silently delete an unreadable dirty spool file.
        }
    }
    return [pscustomobject]@{
        ok             = $false
        status         = 'corrupt'
        error          = "Unreadable dirty spool file at ${Path}: $corruptErr"
        path           = $Path
        movedTo        = $movedTo
        schema         = 0
        repo           = $repoHint
        repoRoot       = ''
        seq            = 0
        nonce          = ''
        firstAtUtc     = ''
        updatedAtUtc   = ''
        needsLocal     = $false
        needsPortfolio = $true
        needsArrange   = $false
        blockLinks     = [object[]]@()
        data           = $null
    }
}

function Write-SzaDirtySpoolEntry {
    param(
        [string] $Path = '',
        [string] $Repo = '',
        [string] $RepoRoot = '',
        [string] $PortfolioRoot = '',
        [bool] $NeedsLocal = $false,
        [bool] $NeedsPortfolio = $false,
        [bool] $NeedsArrange = $false,
        [object[]] $BlockLinks = @(),
        [int] $TimeoutMs = 10000
    )
    $validatedIncoming = [Collections.Generic.List[object]]::new()
    if ($null -ne $BlockLinks) {
        # CANONR-1228: a list wrapped in a list is unrolled, so an empty inner one means "no link".
        $queue = [Collections.Generic.Queue[object]]::new()
        foreach ($item in $BlockLinks) { $queue.Enqueue($item) }
        while ($queue.Count -gt 0) {
            $item = $queue.Dequeue()
            if ($null -eq $item) { continue }
            if ($item -is [array]) {
                foreach ($inner in $item) { $queue.Enqueue($inner) }
                continue
            }
            $validatedIncoming.Add((ConvertTo-SzaNormalizedBlockLink -Item $item -Strict))
        }
    }

    if ([string]::IsNullOrWhiteSpace($Path)) {
        $resolved = Resolve-SzaPortfolioDirtyPath -ProjectRoot $RepoRoot -PortfolioRoot $PortfolioRoot -Detailed
        $Path = [string]$resolved.Path
        if ([string]::IsNullOrWhiteSpace($Repo) -and -not [string]::IsNullOrWhiteSpace([string]$resolved.Repo)) {
            $Repo = [string]$resolved.Repo
        }
        if ([string]::IsNullOrWhiteSpace($RepoRoot) -and -not [string]::IsNullOrWhiteSpace([string]$resolved.RepoRoot)) {
            $RepoRoot = [string]$resolved.RepoRoot
        }
    }
    if ([string]::IsNullOrWhiteSpace($Path)) {
        throw 'SzaDirtyPathMissing: could not resolve dirty spool or fallback marker path'
    }
    if ([string]::IsNullOrWhiteSpace($Repo)) {
        $baseName = [IO.Path]::GetFileNameWithoutExtension($Path)
        if ($baseName -and -not $baseName.StartsWith('sza-overview-dirty', [StringComparison]::OrdinalIgnoreCase) -and
            -not $baseName.StartsWith('.sza-overview-dirty', [StringComparison]::OrdinalIgnoreCase)) {
            $Repo = $baseName
        }
    }
    if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
        $rrVar = Get-Variable -Name RepoRoot -Scope Script -ErrorAction Ignore
        if ($null -ne $rrVar -and $rrVar.Value) { $RepoRoot = [string]$rrVar.Value }
    }

    return (Invoke-WithSzaDirtyMutex -Path $Path -TimeoutMs $TimeoutMs -Body {
        $nowUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
        $existing = $null
        $effPortfolio = $NeedsPortfolio
        if ([IO.File]::Exists($Path)) { # native-guard: mutex-protected check
            $existing = Read-SzaDirtySpoolEntry -Path $Path -QuarantineCorrupt
            if ($null -ne $existing -and -not $existing.ok) {
                if ($existing.status -ceq 'unsupported-schema') {
                    throw $existing.error
                }
                if ($existing.status -ceq 'corrupt') {
                    $effPortfolio = $true
                    $existing = $null
                }
            }
        }

        $seq = if ($null -ne $existing) { [int]$existing.seq + 1 } else { 1 }
        $nonce = [guid]::NewGuid().ToString()
        $firstAtUtc = if ($null -ne $existing -and -not [string]::IsNullOrWhiteSpace([string]$existing.firstAtUtc)) {
            [string]$existing.firstAtUtc
        } else {
            $nowUtc
        }
        $mergedLocal = $NeedsLocal -or ($null -ne $existing -and [bool]$existing.needsLocal)
        $mergedPortfolio = $effPortfolio -or ($null -ne $existing -and [bool]$existing.needsPortfolio)
        $mergedArrange = $NeedsArrange -or ($null -ne $existing -and [bool]$existing.needsArrange)
        $mergedRepo = if (-not [string]::IsNullOrWhiteSpace($Repo)) { $Repo } elseif ($null -ne $existing) { [string]$existing.repo } else { '' }
        $mergedRepoRoot = if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot } elseif ($null -ne $existing) { [string]$existing.repoRoot } else { '' }

        $linkMap = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        if ($null -ne $existing -and $null -ne $existing.blockLinks) {
            foreach ($oldLink in @($existing.blockLinks)) {
                $k = "$($oldLink.id)|$($oldLink.op)"
                $linkMap[$k] = [ordered]@{
                    id          = [string]$oldLink.id
                    op          = [string]$oldLink.op
                    oldStatus   = [string]$oldLink.oldStatus
                    newStatus   = [string]$oldLink.newStatus
                    noteChanged = [bool]$oldLink.noteChanged
                }
            }
        }
        foreach ($newLink in $validatedIncoming) {
            $k = "$($newLink.id)|$($newLink.op)"
            if ($linkMap.Contains($k)) {
                $cur = $linkMap[$k]
                $cur['newStatus'] = [string]$newLink.newStatus
                $cur['noteChanged'] = ([bool]$cur['noteChanged'] -or [bool]$newLink.noteChanged)
            } else {
                $linkMap[$k] = [ordered]@{
                    id          = [string]$newLink.id
                    op          = [string]$newLink.op
                    oldStatus   = [string]$newLink.oldStatus
                    newStatus   = [string]$newLink.newStatus
                    noteChanged = [bool]$newLink.noteChanged
                }
            }
        }
        $mergedLinksList = [Collections.Generic.List[object]]::new()
        foreach ($val in $linkMap.Values) {
            $mergedLinksList.Add($val)
        }
        $mergedLinks = [object[]]$mergedLinksList.ToArray()

        $diskPayload = [ordered]@{
            schema         = 1
            repo           = $mergedRepo
            repoRoot       = $mergedRepoRoot
            seq            = $seq
            nonce          = $nonce
            firstAtUtc     = $firstAtUtc
            updatedAtUtc   = $nowUtc
            needsLocal     = $mergedLocal
            needsPortfolio = $mergedPortfolio
            needsArrange   = $mergedArrange
            blockLinks     = $mergedLinks
        }

        $dir = [IO.Path]::GetDirectoryName($Path)
        if ($dir -and -not [IO.Directory]::Exists($dir)) { # native-guard: mutex-protected directory check
            if (Test-Path -LiteralPath 'Function:\New-SzaFileDoDirectory') {
                New-SzaFileDoDirectory -Path $dir -Permanent
            } else {
                $null = [IO.Directory]::CreateDirectory($dir)
            }
        }
        $json = ConvertTo-Json -InputObject $diskPayload -Compress -Depth 6
        $tmp = "$Path.tmp-$PID-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        try {
            Set-SzaFileDoText -Path $tmp -Content $json -Replace
            Invoke-SzaDirtyMoveReplace -Source $tmp -Destination $Path
        } finally {
            if ([IO.File]::Exists($tmp)) { # native-guard: temp cleanup
                try { [IO.File]::Delete($tmp) } catch { }
            }
        }

        return [pscustomobject]@{
            ok             = $true
            path           = $Path
            schema         = 1
            repo           = $mergedRepo
            repoRoot       = $mergedRepoRoot
            seq            = $seq
            nonce          = $nonce
            firstAtUtc     = $firstAtUtc
            updatedAtUtc   = $nowUtc
            needsLocal     = $mergedLocal
            needsPortfolio = $mergedPortfolio
            needsArrange   = $mergedArrange
            blockLinks     = [object[]]@($mergedLinks | ForEach-Object { [pscustomobject]$_ })
        }
    })
}

function Get-SzaDirtySpoolEntries {
    param(
        [string] $PortfolioRoot = '',
        [switch] $QuarantineCorrupt
    )
    $dirtyDir = Resolve-SzaDirtyDir -PortfolioRoot $PortfolioRoot
    if (-not [IO.Directory]::Exists($dirtyDir)) { return ,([object[]]@()) } # native-guard: < 1 ms TASK-FLOW 0.88 empty-dir check
    $files = [IO.Directory]::GetFiles($dirtyDir, '*.json') # native-guard: < 1 ms TASK-FLOW 0.88 empty-dir check
    if ($null -eq $files -or $files.Length -eq 0) { return ,([object[]]@()) }
    [Array]::Sort($files, [StringComparer]::OrdinalIgnoreCase)
    $list = [Collections.Generic.List[object]]::new($files.Length)
    foreach ($f in $files) {
        $entry = Read-SzaDirtySpoolEntry -Path $f -QuarantineCorrupt:$QuarantineCorrupt
        if ($null -ne $entry) { $list.Add($entry) }
    }
    return ,([object[]]$list.ToArray())
}

function Remove-SzaDirtySpoolEntryIfMatch {
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][int] $Seq,
        [Parameter(Mandatory)][string] $Nonce,
        [int] $TimeoutMs = 10000
    )
    return [bool](Invoke-WithSzaDirtyMutex -Path $Path -TimeoutMs $TimeoutMs -Body {
        if (-not [IO.File]::Exists($Path)) { return $false } # native-guard: mutex-protected check
        $current = Read-SzaDirtySpoolEntry -Path $Path
        if ($null -eq $current -or -not $current.ok) { return $false }
        if ([int]$current.seq -eq $Seq -and [string]$current.nonce -ceq $Nonce) {
            if (Test-Path -LiteralPath 'Function:\Remove-SzaFileDoItem') {
                Remove-SzaFileDoItem -Path $Path -Permanent -NoUndo -IgnoreErrors
            }
            if ([IO.File]::Exists($Path)) { # native-guard: fallback cleanup
                try { [IO.File]::Delete($Path) } catch [IO.FileNotFoundException] { }
            }
            return $true
        }
        return $false
    })
}

function Get-SzaFlusherMutexName {
    param([string] $PortfolioRoot = '')
    if ([string]::IsNullOrWhiteSpace($PortfolioRoot)) {
        Import-SzaDirtyPathsLib
        $PortfolioRoot = Get-PqRoot
    }
    $full = [IO.Path]::GetFullPath($PortfolioRoot)
    $rootPart = [IO.Path]::GetPathRoot($full)
    if ($full.Length -gt $rootPart.Length) {
        $full = $full.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    }
    $norm = $full.ToLowerInvariant()
    $bytes = [Text.Encoding]::UTF8.GetBytes($norm)
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    return "sza-pq-flusher-$hash"
}

function Test-SzaFlusherMutexHeld {
    param([string] $PortfolioRoot = '')
    $name = Get-SzaFlusherMutexName -PortfolioRoot $PortfolioRoot
    [Threading.Mutex]$m = $null
    if (-not [Threading.Mutex]::TryOpenExisting($name, [ref]$m)) {
        return $false
    }
    $acquired = $false
    try {
        try {
            $acquired = $m.WaitOne(0)
        } catch [Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if ($acquired) {
            return $false
        }
        return $true
    } finally {
        if ($acquired) {
            try { $m.ReleaseMutex() } catch { }
        }
        if ($null -ne $m) {
            $m.Dispose()
        }
    }
}

function Test-SzaActivePqWorkerAlive {
    param([string] $PortfolioRoot = '')
    if ([string]::IsNullOrWhiteSpace($PortfolioRoot)) {
        Import-SzaDirtyPathsLib
        $PortfolioRoot = Get-PqRoot
    }
    $runDir = Join-Path ([IO.Path]::GetFullPath($PortfolioRoot)) 'run'
    if (-not [IO.Directory]::Exists($runDir)) { return $false } # native-guard: < 1 ms TASK-FLOW 0.88 worker check
    $workerFiles = [IO.Directory]::GetFiles($runDir, 'worker-*.json') # native-guard: < 1 ms TASK-FLOW 0.88 worker check
    if ($null -eq $workerFiles -or $workerFiles.Length -eq 0) { return $false }
    $hasPqAlive = Test-Path -LiteralPath 'Function:\Test-PqProcessAlive'
    foreach ($wf in $workerFiles) {
        try {
            $raw = Get-SzaFileDoText -Path $wf -WarningAction SilentlyContinue
            if ([string]::IsNullOrWhiteSpace($raw)) { continue }
            $st = ConvertFrom-Json -InputObject $raw -DateKind String -ErrorAction Stop
            # TASK-FLOW 0.88 section 63 item F: pre-0.88 dispatchers do not count as spool drainers.
            if (-not [bool](Get-SzaDirtyObjectProp $st 'dirtySpool' $false)) { continue }
            $wpid = 0
            $rawPid = Get-SzaDirtyObjectProp $st 'pid' 0
            if ($null -eq $rawPid -or -not [int]::TryParse([string]$rawPid, [ref]$wpid) -or $wpid -le 0) { continue }
            $startedAt = [string](Get-SzaDirtyObjectProp $st 'startedAt' '')
            if ($hasPqAlive) {
                if (Test-PqProcessAlive -ProcessId $wpid -StartedAt $startedAt) { return $true }
                continue
            }
            $pRec = @(Get-SzaFileDoProcesses -ProcessId $wpid -Details)
            if ($pRec.Count -eq 0) { continue }
            if ([string]::IsNullOrWhiteSpace($startedAt)) { return $true }
            if ($pRec[0].ExactStartTime) {
                if ($pRec[0].StartedAtUtc.ToString('o') -ceq $startedAt) { return $true }
            } elseif ($null -ne $pRec[0].StartedAtUtc) {
                $expectedUtc = [DateTimeOffset]::Parse($startedAt, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
                if ([Math]::Abs(($pRec[0].StartedAtUtc - $expectedUtc).TotalSeconds) -lt 2) { return $true }
            } else {
                return $true
            }
        } catch {
            continue
        }
    }
    return $false
}

function Start-SzaSyncFlusherIfNeeded {
    <#
    .SYNOPSIS
        Non-blocking ensure-flusher helper: starts one detached sync-flusher.ps1 unless an active
        0.88-aware pq worker is alive or the flusher mutex is already held.
    #>
    param(
        [string] $PortfolioRoot = '',
        [string] $HarnessRoot = '',
        [switch] $Immediate,
        # The caller is a dispatcher inside a pass: no live worker drains the spool now (Step-PqPassDirtyDrain).
        [switch] $DuringPass,
        [int] $DebounceMs = 2500,
        [int] $MaxWaitMs = 10000
    )
    if ([Environment]::GetEnvironmentVariable('SZA_PQ_IN_FLUSH') -ceq '1') {
        return [pscustomobject]@{ spawned = $false; reason = 'in-flush'; pid = 0 }
    }
    $pqRoot = ''
    try {
        if (-not [string]::IsNullOrWhiteSpace($PortfolioRoot)) {
            $pqRoot = [IO.Path]::GetFullPath($PortfolioRoot)
        } else {
            Import-SzaDirtyPathsLib
            $pqRoot = Get-PqRoot
        }
    } catch {
        return [pscustomobject]@{ spawned = $false; reason = 'no-portfolio-root'; pid = 0 }
    }
    if ([string]::IsNullOrWhiteSpace($pqRoot)) {
        return [pscustomobject]@{ spawned = $false; reason = 'no-portfolio-root'; pid = 0 }
    }
    if (-not $DuringPass -and (Test-SzaActivePqWorkerAlive -PortfolioRoot $pqRoot)) {
        return [pscustomobject]@{ spawned = $false; reason = 'worker-alive'; pid = 0 }
    }
    if (Test-SzaFlusherMutexHeld -PortfolioRoot $pqRoot) {
        return [pscustomobject]@{ spawned = $false; reason = 'flusher-running'; pid = 0 }
    }
    $hRoot = if (-not [string]::IsNullOrWhiteSpace($HarnessRoot)) {
        [IO.Path]::GetFullPath($HarnessRoot)
    } else {
        [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    }
    $flusherScript = Join-Path (Join-Path $hRoot 'portfolio') 'sync-flusher.ps1'
    if (-not [IO.File]::Exists($flusherScript)) { # native-guard: fast existence check before spawn
        return [pscustomobject]@{ spawned = $false; reason = 'flusher-missing'; pid = 0 }
    }
    $pwshExe = [Environment]::ProcessPath
    if ([string]::IsNullOrWhiteSpace($pwshExe)) { $pwshExe = 'pwsh' }
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    $psi.ArgumentList.Add('-NoProfile')
    $psi.ArgumentList.Add('-File')
    $psi.ArgumentList.Add($flusherScript)
    if ($Immediate) {
        $psi.ArgumentList.Add('-Immediate')
    }
    if ($DebounceMs -ne 2500) {
        $psi.ArgumentList.Add('-DebounceMs')
        $psi.ArgumentList.Add([string]$DebounceMs)
    }
    if ($MaxWaitMs -ne 10000) {
        $psi.ArgumentList.Add('-MaxWaitMs')
        $psi.ArgumentList.Add([string]$MaxWaitMs)
    }
    # ShellExecute passes no handles down: an inherited stdout pipe would keep the caller waiting.
    $psi.UseShellExecute = $true
    $psi.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    $savedPortfolioRoot = [Environment]::GetEnvironmentVariable('SZA_PORTFOLIO_ROOT')
    $savedHarnessRoot = [Environment]::GetEnvironmentVariable('SZA_HARNESS_ROOT')
    # CANONR-1545: the warm process of pqtickets sets two values for its own run. The flusher outlives the run and gets
    # the caller's: its status writes ask the program as any caller's do, and no project root is pinned on it.
    $savedInProgram = [Environment]::GetEnvironmentVariable('SZA_TICKET_IN_PROGRAM')
    $savedProjectRoot = [Environment]::GetEnvironmentVariable('SZA_PROJECT_ROOT')
    $proc = $null
    try {
        if ($savedInProgram -ceq '1') {
            [Environment]::SetEnvironmentVariable('SZA_TICKET_IN_PROGRAM', $null)
            [Environment]::SetEnvironmentVariable('SZA_PROJECT_ROOT', [AppDomain]::CurrentDomain.GetData('SzaTicketCallerRoot'))
        }
        [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $pqRoot)
        [Environment]::SetEnvironmentVariable('SZA_HARNESS_ROOT', $hRoot)
        $proc = [Diagnostics.Process]::Start($psi)
        $childPid = if ($null -ne $proc) { [int]$proc.Id } else { 0 }
        return [pscustomobject]@{ spawned = ($childPid -gt 0); reason = 'spawned'; pid = $childPid }
    } catch {
        return [pscustomobject]@{ spawned = $false; reason = "spawn-failed: $($_.Exception.Message)"; pid = 0 }
    } finally {
        [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $savedPortfolioRoot)
        [Environment]::SetEnvironmentVariable('SZA_HARNESS_ROOT', $savedHarnessRoot)
        [Environment]::SetEnvironmentVariable('SZA_TICKET_IN_PROGRAM', $savedInProgram)
        [Environment]::SetEnvironmentVariable('SZA_PROJECT_ROOT', $savedProjectRoot)
        if ($null -ne $proc) { $proc.Dispose() }
    }
}
