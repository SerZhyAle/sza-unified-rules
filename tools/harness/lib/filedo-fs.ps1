<#
.SYNOPSIS
    Filesystem hash, copy, move, delete, list, file info, directory, real-path, write-time, find, and URL status helpers (lazy-loaded by filedo-cli.ps1).
#>

function Get-SzaFileDoSha256 {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Upper
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $res = Invoke-SzaFileDoJson -Operation 'hash' -Arguments @('hash', $full) -NoStat
        if ($res.Available) {
            $way = 'filedo'
            $exitCode = $res.ExitCode
            if (-not $res.Ok -or -not $res.Json.data -or -not $res.Json.data.hash) {
                throw "filedo hash failed for '$Path' (exit $($res.ExitCode)): $($res.Friction)"
            }
            $hex = [string]$res.Json.data.hash
            if ($Upper) { return $hex.ToUpperInvariant() }
            return $hex.ToLowerInvariant()
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        $hex = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash
        if ($Upper) { return $hex.ToUpperInvariant() }
        return $hex.ToLowerInvariant()
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'hash' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'hash'
    }
}

function Get-SzaFileDoDirSha256Map {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Upper
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $map = @{}
        $res = Invoke-SzaFileDoJson -Operation 'hash' -Arguments @('hash', $full) -NoStat
        if ($res.Available) {
            $way = 'filedo'
            $exitCode = $res.ExitCode
            if (-not $res.Ok -or -not $res.Json.data) {
                throw "filedo hash failed for folder '$Path' (exit $($res.ExitCode)): $($res.Friction)"
            }
            # .NET calls only: a cmdlet per entry costs more than the hashing answer itself (CANONR-0916).
            $sep = [IO.Path]::DirectorySeparatorChar
            foreach ($entry in @($res.Json.data.files)) {
                if (-not $entry -or -not $entry.path -or -not $entry.hash) { continue }
                $rel = ([string]$entry.path).Replace([char]'\', [char]'/')
                $hex = [string]$entry.hash
                $hex = if ($Upper) { $hex.ToUpperInvariant() } else { $hex.ToLowerInvariant() }
                $map[$rel] = $hex
                $map[[IO.Path]::GetFullPath([IO.Path]::Combine($full, $rel.Replace([char]'/', $sep)))] = $hex
            }
            return $map
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        if (Test-Path -LiteralPath $full -PathType Container) {
            $basePrefix = $full.TrimEnd('\', '/') + '\'
            foreach ($f in (Get-ChildItem -LiteralPath $full -Recurse -File)) {
                $rel = if ($f.FullName.StartsWith($basePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $f.FullName.Substring($basePrefix.Length) -replace '\\', '/'
                } else {
                    $f.Name
                }
                $hex = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash
                $hex = if ($Upper) { $hex.ToUpperInvariant() } else { $hex.ToLowerInvariant() }
                $map[$rel] = $hex
                $map[$f.FullName] = $hex
            }
        }
        return $map
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'hash-dir' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'hash'
    }
}

function Copy-SzaFileDoItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [switch]$Replace,
        [switch]$Permanent
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $srcFull = ConvertTo-SzaFileDoFullPath $Source
        $dstFull = ConvertTo-SzaFileDoFullPath $Destination

        if (Test-SzaFileDoCliOperation 'copy') {
            $way = 'filedo'
            $srcIsDir = Test-Path -LiteralPath $srcFull -PathType Container
            if ($srcIsDir) {
                if (-not (Test-Path -LiteralPath $dstFull -PathType Container)) {
                    [void][IO.Directory]::CreateDirectory($dstFull)
                }
            } else {
                $dstParent = if (Test-Path -LiteralPath $dstFull -PathType Container) { $dstFull } else { Split-Path -Parent $dstFull }
                if ($dstParent -and -not (Test-Path -LiteralPath $dstParent -PathType Container)) {
                    [void][IO.Directory]::CreateDirectory($dstParent)
                }
            }

            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('copy')
            [void]$argsList.Add($srcFull)
            [void]$argsList.Add($dstFull)
            if ($Replace) { [void]$argsList.Add('replace') }
            if ($Permanent) { [void]$argsList.Add('--permanent') }
            $allow = if ($Replace) { @(0) } else { @(0, 2) }
            $res = Invoke-SzaFileDoJson -Operation 'copy' -Arguments $argsList.ToArray() -AllowExitCodes $allow -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo copy failed '$Source' -> '$Destination' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        if (Test-Path -LiteralPath $srcFull -PathType Container) {
            if (-not (Test-Path -LiteralPath $dstFull -PathType Container)) {
                [void][IO.Directory]::CreateDirectory($dstFull)
            }
            foreach ($child in @(Get-ChildItem -LiteralPath $srcFull -Force)) {
                Copy-Item -LiteralPath $child.FullName -Destination $dstFull -Recurse -Force:$Replace
            }
        } else {
            $dstParent = if (Test-Path -LiteralPath $dstFull -PathType Container) { $dstFull } else { Split-Path -Parent $dstFull }
            if ($dstParent -and -not (Test-Path -LiteralPath $dstParent -PathType Container)) {
                [void][IO.Directory]::CreateDirectory($dstParent)
            }
            Copy-Item -LiteralPath $srcFull -Destination $dstFull -Force:$Replace
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'copy' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'copy'
    }
}

function Move-SzaFileDoItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [switch]$Replace,
        [switch]$Permanent,
        [switch]$NoUndo
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $srcFull = ConvertTo-SzaFileDoFullPath $Source
        $dstFull = ConvertTo-SzaFileDoFullPath $Destination

        $dstParent = Split-Path -Parent $dstFull
        if ($dstParent -and -not (Test-Path -LiteralPath $dstParent -PathType Container)) {
            [void][IO.Directory]::CreateDirectory($dstParent)
        }

        if (Test-SzaFileDoCliOperation 'move') {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('move')
            [void]$argsList.Add($srcFull)
            [void]$argsList.Add($dstFull)
            [void]$argsList.Add('--yes')
            if ($Replace) { [void]$argsList.Add('--replace') }
            if ($Permanent) { [void]$argsList.Add('--permanent') }
            if ($NoUndo -and (Test-SzaFileDoCliOption -Operation 'move' -Option '--no-undo')) { [void]$argsList.Add('--no-undo') }
            $res = Invoke-SzaFileDoJson -Operation 'move' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo move failed '$Source' -> '$Destination' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        Move-Item -LiteralPath $srcFull -Destination $dstFull -Force:$Replace
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'move' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'move'
    }
}

function Remove-SzaFileDoItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Permanent,
        [switch]$NoUndo,
        [switch]$IgnoreErrors
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (-not (Test-Path -LiteralPath $full)) {
        return
    }

    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        if (Test-SzaFileDoCliOperation 'delete') {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('delete')
            [void]$argsList.Add($full)
            [void]$argsList.Add('--yes')
            if ($Permanent) { [void]$argsList.Add('--permanent') }
            if ($NoUndo -and (Test-SzaFileDoCliOption -Operation 'delete' -Option '--no-undo')) { [void]$argsList.Add('--no-undo') }
            $res = Invoke-SzaFileDoJson -Operation 'delete' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 11) -NoStat
            $exitCode = $res.ExitCode
            if ($res.Ok -and -not (Test-Path -LiteralPath $full)) {
                return
            }
            if ($res.ExitCode -eq 11 -and -not (Test-Path -LiteralPath $full)) {
                return
            }
            if ($IgnoreErrors) {
                $way = 'fallback'
                $reason = 'filedo-failed'
                Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue
                return
            }
            throw "filedo delete failed for '$Path' (exit $($res.ExitCode)): $($res.Friction)"
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        if ($IgnoreErrors) {
            Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue
        } else {
            Remove-Item -LiteralPath $full -Recurse -Force
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'delete' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'delete'
    }
}

function Test-SzaFileDoListCanWalkWithoutService {
    # FileDO builds advertising both `--exclude-hidden` and `--links` on `list` also fix FILEDO-1094/FILEDO-1106
    # direct-walk parity, so stopped `filedoserv` no longer forces a native bypass.
    return (Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden') -and
        (Test-SzaFileDoCliOption -Operation 'list' -Option '--links')
}

function Find-SzaFileDoFile {
    <#
    .SYNOPSIS
        Full paths of the files under -Root whose name matches -Name (`*.ext` or a literal name): the answer of
        `Get-ChildItem -LiteralPath <root> -Recurse -File -Filter <name>`, taken from `filedo list`.
    .DESCRIPTION
        Passes `--exclude-hidden` when advertised (FILEDO-1132). Older builds without `--exclude-hidden`/`--links`
        still bypass `filedo list` when `filedoserv` is stopped (reason `no-service`, FILEDO-1094/FILEDO-1108).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Name
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Root
        try {
            $svcRunning = Test-SzaFileDoService
            $canWalk = Test-SzaFileDoListCanWalkWithoutService
            if (-not $svcRunning -and -not $canWalk) {
                $reason = 'no-service'
            } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
                $reason = Get-SzaFileDoFallbackReason 'op-missing'
            } else {
                $hasExcludeHidden = Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden'
                $listArgs = @('list', $full)
                if ($env:FILEDO_CLI_NO_SERVICE -eq '1' -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--full-walk')) {
                    $listArgs += '--full-walk'
                }
                $listArgs += @('--name', $Name, '--type', 'file')
                if ($hasExcludeHidden) { $listArgs += '--exclude-hidden' }
                $res = Invoke-SzaFileDoJson -Operation 'list' -Arguments $listArgs -NoStat
                # A partial answer (cut, incomplete or with unreadable entries) is not used.
                if ($res.Ok -and -not $res.Json.data.truncated -and -not $res.Json.data.incomplete -and [int]$res.Json.numbers.unreadableEntries -eq 0) {
                    $way = 'filedo'
                    $exitCode = $res.ExitCode
                    if ($hasExcludeHidden) {
                        return @(foreach ($entry in @($res.Json.data.files)) {
                                [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                            })
                    }
                    # Older FileDO builds list hidden entries; Get-ChildItem without -Force skips them.
                    $rootLength = $full.TrimEnd('\', '/').Length
                    $hidden = @{}
                    $found = foreach ($entry in @($res.Json.data.files)) {
                        $path = [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                        if (-not (Test-SzaFileDoHiddenUnderRoot -Path $path -RootLength $rootLength -Cache $hidden)) { $path }
                    }
                    return $found
                }
                $reason = if ($res.Ok) { 'partial-result' } else { 'filedo-failed' }
            }
        } catch {
            $reason = 'error'
            Write-Warning "[filedo-cli] list of '$Root' fell back to the native walk: $($_.Exception.Message)"
        }
        $way = 'fallback'
        $exitCode = 0
        Get-ChildItem -LiteralPath $full -Recurse -File -Filter $Name -ErrorAction SilentlyContinue | ForEach-Object FullName
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'find-file' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'list'
    }
}

function Test-SzaFileDoHiddenUnderRoot {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][int]$RootLength,
        [Parameter(Mandatory)][hashtable]$Cache
    )
    $at = $Path
    while ($at -and $at.TrimEnd('\', '/').Length -gt $RootLength) {
        if (-not $Cache.ContainsKey($at)) {
            # An entry gone since it was listed is skipped as well.
            try { $Cache[$at] = ([IO.File]::GetAttributes($at) -band [IO.FileAttributes]::Hidden) -ne 0 } catch { $Cache[$at] = $true }
        }
        if ($Cache[$at]) { return $true }
        $at = [IO.Path]::GetDirectoryName($at)
    }
    return $false
}

function ConvertTo-SzaFileDoInfos {
    # Listed entries as [IO.FileInfo] (and [IO.DirectoryInfo] with -MarkContainer, which also sets PSIsContainer);
    # one gone since it was listed is skipped. The per-entry pass runs compiled where it can: interpreted, it costs
    # more than the listing itself (CANONR-0916).
    param(
        [Parameter(Mandatory)][string]$Root,
        [AllowNull()]$Entries,
        [switch]$SkipHidden,
        [switch]$MarkContainer
    )
    $paths = [string[]]@(foreach ($entry in @($Entries)) { if ($entry -and $entry.path) { $entry.path } })
    $fast = Get-SzaFileDoFast
    $infos = if ($null -ne $fast) {
        $fast::Infos($Root, $paths, [bool]$MarkContainer, [bool]$SkipHidden)
    } else {
        $rootLength = $Root.TrimEnd('\', '/').Length
        $hidden = @{}
        foreach ($path in $paths) {
            $itemPath = [IO.Path]::GetFullPath([IO.Path]::Combine($Root, $path))
            if ($SkipHidden -and (Test-SzaFileDoHiddenUnderRoot -Path $itemPath -RootLength $rootLength -Cache $hidden)) { continue }
            try {
                $info = [IO.FileInfo]::new($itemPath)
                if ($MarkContainer -and -not $info.Exists) { $info = [IO.DirectoryInfo]::new($itemPath) }
                if ($info.Exists) { $info }
            } catch { }
        }
    }
    if (-not $MarkContainer) { return $infos }
    foreach ($info in $infos) {
        $info.PSObject.Properties.Add([psnoteproperty]::new('PSIsContainer', $info -is [IO.DirectoryInfo]))
        $info
    }
}

function ConvertFrom-SzaFileDoIsoUtc {
    param($Value)
    if ($null -eq $Value -or "$Value" -eq '') { return $null }
    try {
        if ($Value -is [datetime]) { return ([datetime]$Value).ToUniversalTime() }
        return [DateTimeOffset]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).UtcDateTime
    } catch {
        return $null
    }
}

function Invoke-SzaFileDoList {
    param(
        [Parameter(Mandatory)][string]$FullPath,
        [int]$Depth = 0,
        [string]$Filter = '',
        [Parameter(Mandatory)][string]$Type,
        [switch]$ExcludeHidden,
        [switch]$IncludeLinks,
        [switch]$FullWalk
    )
    $hasLinks = $IncludeLinks -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--links')
    if (-not $FullWalk -and (Test-SzaFileDoMcpReady)) {
        $res = Invoke-SzaFileDoMcpList -FullPath $FullPath -Depth $Depth -Filter $Filter -Type $Type -ExcludeHidden:$ExcludeHidden -IncludeLinks:$IncludeLinks
        if ($null -ne $res) {
            $needsLinkRetry = $false
            $mcpSentLinks = [bool]($res.PSObject.Properties['Links'] -and $res.Links)
            if ($hasLinks -and -not $mcpSentLinks -and $res.Ok -and $res.ExitCode -eq 0) {
                $nums = if ($res.Json -and $res.Json.PSObject.Properties['numbers']) { $res.Json.numbers } else { $null }
                if ($null -eq $nums -or -not $nums.PSObject.Properties['skippedLinks'] -or [int]$nums.skippedLinks -gt 0) {
                    $needsLinkRetry = $true
                }
            }
            if (-not $needsLinkRetry) { return $res }
        }
    }
    $argsList = @('list', $FullPath)
    if ($FullWalk -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--full-walk')) { $argsList += '--full-walk' }
    if ($Depth -gt 0) { $argsList += @('--depth', "$Depth") }
    if ($Filter -and $Filter -ne '*') { $argsList += @('--name', $Filter) }
    $argsList += @('--type', $Type)
    if ($ExcludeHidden -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden')) { $argsList += '--exclude-hidden' }
    if ($hasLinks) { $argsList += '--links' }
    return Invoke-SzaFileDoJson -Operation 'list' -Arguments $argsList -AllowExitCodes @(0, 11) -NoStat
}

function Get-SzaFileDoChildFiles {
    <#
    .SYNOPSIS
        Files in -Path matching -Filter (optionally recursive) as [IO.FileInfo], using `filedo list`
        and falling back to Get-ChildItem when FileDO is unavailable or an older build lacks direct-walk flags.
    .DESCRIPTION
        Reads [IO.FileInfo] for the returned paths so callers keep sub-second LastWriteTime/Length
        parity with Get-ChildItem (filedo:FILEDO-1106). Passes `--exclude-hidden` on CLI when advertised
        (FILEDO-1132) and filters hidden entries client-side on MCP or older builds. Older builds without
        `--exclude-hidden`/`--links` still fall back to Get-ChildItem with reason `no-service`.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Filter = '*',
        [switch]$Recurse,
        [switch]$IncludeHidden
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (-not [IO.Directory]::Exists($full)) { return @() }
    $statStep = if ($Recurse) { 'list-files-recurse' } else { 'list-files' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $svcRunning = Test-SzaFileDoService
        $canWalk = Test-SzaFileDoListCanWalkWithoutService
        if (-not $svcRunning -and -not $canWalk) {
            $reason = 'no-service'
        } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        } else {
            try {
                $depth = if ($Recurse) { 0 } else { 1 }
                $hasExcludeHidden = (-not $IncludeHidden) -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden')
                $forceWalk = ($env:FILEDO_CLI_NO_SERVICE -eq '1')
                $res = Invoke-SzaFileDoList -FullPath $full -Depth $depth -Filter $Filter -Type 'file' -ExcludeHidden:(-not $IncludeHidden) -FullWalk:$forceWalk
                if ($res.Available -and $res.ExitCode -eq 11) {
                    $way = 'filedo'
                    $exitCode = 11
                    return @()
                }
                if ($res.Ok -and $res.ExitCode -eq 0 -and -not $res.Json.data.truncated -and -not $res.Json.data.incomplete -and [int]$res.Json.numbers.unreadableEntries -eq 0) {
                    $way = 'filedo'
                    $exitCode = 0
                    $resVia = if ($res.PSObject.Properties['Via']) { [string]$res.Via } else { '' }
                    $usedMcp = ($resVia -eq 'engine' -or $resVia -eq 'mcp')
                    if ($usedMcp) { $reason = $resVia }
                    $usedMcpExcludeHidden = $usedMcp -and [bool]($res.PSObject.Properties['ExcludeHidden'] -and $res.ExcludeHidden)
                    $needHiddenCheck = (-not $IncludeHidden) -and $(if ($usedMcp) { -not $usedMcpExcludeHidden } else { -not $hasExcludeHidden })
                    return @(ConvertTo-SzaFileDoInfos -Root $full -Entries $res.Json.data.files -SkipHidden:$needHiddenCheck)
                }
                $reason = if ($res.Ok) { 'partial-result' } else { 'filedo-failed' }
            } catch {
                $reason = 'error'
                Write-Warning "[filedo-cli] list of '$Path' fell back to native: $($_.Exception.Message)"
            }
        }
        $way = 'fallback'
        $exitCode = 0
        if ($Recurse) {
            return @(Get-ChildItem -LiteralPath $full -Filter $Filter -Recurse -File -Force:$IncludeHidden -ErrorAction SilentlyContinue)
        }
        return @(Get-ChildItem -LiteralPath $full -Filter $Filter -File -Force:$IncludeHidden -ErrorAction SilentlyContinue)
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step $statStep -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'list'
    }
}

function Get-SzaFileDoChildDirectories {
    <#
    .SYNOPSIS
        Immediate child directory full paths of -Path (including junctions, matching Get-ChildItem)
        using `filedo list --depth 1 --type dir`, and native [IO.Directory]::EnumerateDirectories otherwise.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Filter = '',
        [switch]$IncludeHidden
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (-not [IO.Directory]::Exists($full)) { return @() }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $svcRunning = Test-SzaFileDoService
        $canWalk = Test-SzaFileDoListCanWalkWithoutService
        if (-not $svcRunning -and -not $canWalk) {
            $reason = 'no-service'
        } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        } else {
            try {
                $hasExcludeHidden = (-not $IncludeHidden) -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden')
                $forceWalk = ($env:FILEDO_CLI_NO_SERVICE -eq '1')
                $res = Invoke-SzaFileDoList -FullPath $full -Depth 1 -Filter $Filter -Type 'dir' -ExcludeHidden:(-not $IncludeHidden) -IncludeLinks -FullWalk:$forceWalk
                if ($res.Available -and $res.ExitCode -eq 11) {
                    $way = 'filedo'
                    $exitCode = 11
                    return @()
                }
                if ($res.Ok -and $res.ExitCode -eq 0 -and -not $res.Json.data.truncated -and -not $res.Json.data.incomplete -and [int]$res.Json.numbers.unreadableEntries -eq 0) {
                    $way = 'filedo'
                    $exitCode = 0
                    $resVia = if ($res.PSObject.Properties['Via']) { [string]$res.Via } else { '' }
                    $usedMcp = ($resVia -eq 'engine' -or $resVia -eq 'mcp')
                    if ($usedMcp) { $reason = $resVia }
                    $usedMcpExcludeHidden = $usedMcp -and [bool]($res.PSObject.Properties['ExcludeHidden'] -and $res.ExcludeHidden)
                    $needHiddenCheck = (-not $IncludeHidden) -and $(if ($usedMcp) { -not $usedMcpExcludeHidden } else { -not $hasExcludeHidden })
                    $rootLength = $full.TrimEnd('\', '/').Length
                    $hidden = @{}
                    $found = [System.Collections.Generic.List[string]]::new()
                    foreach ($entry in @($res.Json.data.entries)) {
                        if (-not $entry -or -not $entry.path) { continue }
                        $dirPath = [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                        if ($needHiddenCheck -and (Test-SzaFileDoHiddenUnderRoot -Path $dirPath -RootLength $rootLength -Cache $hidden)) { continue }
                        [void]$found.Add($dirPath)
                    }
                    return $found.ToArray()
                }
                $reason = if ($res.Ok) { 'partial-result' } else { 'filedo-failed' }
            } catch {
                $reason = 'error'
                Write-Warning "[filedo-cli] dir list of '$Path' fell back to native: $($_.Exception.Message)"
            }
        }
        $way = 'fallback'
        $exitCode = 0
        $pattern = if ($Filter) { $Filter } else { '*' }
        $out = [System.Collections.Generic.List[string]]::new()
        foreach ($dirPath in [IO.Directory]::EnumerateDirectories($full, $pattern)) {
            if (-not $IncludeHidden) {
                try {
                    if (([IO.File]::GetAttributes($dirPath) -band [IO.FileAttributes]::Hidden) -ne 0) { continue }
                } catch { continue }
            }
            [void]$out.Add($dirPath)
        }
        return $out.ToArray()
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'list-dirs' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'list'
    }
}

function New-SzaFileDoDirectory {
    <#
    .SYNOPSIS
        Ensures directory -Path exists via `filedo mkdir [--permanent] --json`, falling back to
        [IO.Directory]::CreateDirectory when FileDO is unavailable or disabled.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Permanent
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if ([IO.Directory]::Exists($full)) { return }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        if (Test-SzaFileDoCliOperation 'mkdir') {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('mkdir')
            [void]$argsList.Add($full)
            if ($Permanent) { [void]$argsList.Add('--permanent') }
            $res = Invoke-SzaFileDoJson -Operation 'mkdir' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo mkdir failed for '$Path' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        [void][IO.Directory]::CreateDirectory($full)
        $exitCode = 0
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'mkdir' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'mkdir'
    }
}

function Get-SzaFileDoFileInfo {
    <#
    .SYNOPSIS
        Returns size and modification time for one path via `filedo <path> info --json` (or $null
        when absent), falling back to [IO.FileInfo].
    .DESCRIPTION
        FileDO `info` emits `modTime` truncated to whole seconds (filedo:FILEDO-1106), so callers
        requiring sub-second timestamps must keep native [IO.File]::GetLastWriteTimeUtc.
        `SizeBytes` is exact.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        if (Test-SzaFileDoCliOperation 'info') {
            $way = 'filedo'
            $res = Invoke-SzaFileDoJson -Operation 'info' -Arguments @($full, 'info') -AllowExitCodes @(0, 11) -NoStat
            $exitCode = $res.ExitCode
            if ($res.ExitCode -eq 11) { return $null }
            if (-not $res.Ok -or -not $res.Json -or -not $res.Json.data) {
                throw "filedo info failed for '$Path' (exit $($res.ExitCode)): $($res.Friction)"
            }
            $d = $res.Json.data
            $sz = if ($d.PSObject.Properties['sizeBytes'] -and $null -ne $d.sizeBytes) { [long]$d.sizeBytes } else { 0L }
            $mt = if ($d.PSObject.Properties['modTime']) { ConvertFrom-SzaFileDoIsoUtc $d.modTime } else { $null }
            $prodVerText = $null
            $fileVerText = $null
            if ($d.PSObject.Properties['binary'] -and $null -ne $d.binary) {
                $bp = $d.binary.PSObject.Properties
                if ($bp['productVersionText']) { $prodVerText = [string]$d.binary.productVersionText }
                if ($bp['fileVersionText']) { $fileVerText = [string]$d.binary.fileVersionText }
            }
            return [pscustomobject]@{
                Path               = $full
                SizeBytes          = $sz
                ModTimeUtc         = $mt
                ExactTime          = $false
                ProductVersionText = $prodVerText
                FileVersionText    = $fileVerText
            }
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        if (-not [IO.File]::Exists($full) -and -not [IO.Directory]::Exists($full)) {
            $exitCode = 11
            return $null
        }
        $fi = [IO.FileInfo]::new($full)
        $sz = if ($fi.Exists) { [long]$fi.Length } else { 0L }
        $mt = if ($fi.Exists) { $fi.LastWriteTimeUtc } else { [IO.Directory]::GetLastWriteTimeUtc($full) }
        $prodVerText = $null
        $fileVerText = $null
        if ($fi.Exists -and $fi.Extension -iin @('.exe', '.dll', '.sys', '.ocx')) {
            try {
                $vi = [Diagnostics.FileVersionInfo]::GetVersionInfo($full)
                $prodVerText = $vi.ProductVersion
                $fileVerText = $vi.FileVersion
            } catch { }
        }
        $exitCode = 0
        return [pscustomobject]@{
            Path               = $full
            SizeBytes          = $sz
            ModTimeUtc         = $mt
            ExactTime          = $true
            ProductVersionText = $prodVerText
            FileVersionText    = $fileVerText
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'info' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'info'
    }
}

function Get-SzaFileDoChildItems {
    <#
    .SYNOPSIS
        Immediate child files and directories of -Path matching -Filter (including junctions, matching
        Get-ChildItem) as [IO.FileInfo]/[IO.DirectoryInfo], using `filedo list --depth 1 --type all`
        and falling back to Get-ChildItem when FileDO is unavailable or an older build lacks direct-walk flags.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Filter = '*',
        [switch]$IncludeHidden
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (-not [IO.Directory]::Exists($full)) { return @() }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $svcRunning = Test-SzaFileDoService
        $canWalk = Test-SzaFileDoListCanWalkWithoutService
        if (-not $svcRunning -and -not $canWalk) {
            $reason = 'no-service'
        } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        } else {
            try {
                $hasExcludeHidden = (-not $IncludeHidden) -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden')
                $forceWalk = ($env:FILEDO_CLI_NO_SERVICE -eq '1')
                $res = Invoke-SzaFileDoList -FullPath $full -Depth 1 -Filter $Filter -Type 'all' -ExcludeHidden:(-not $IncludeHidden) -IncludeLinks -FullWalk:$forceWalk
                if ($res.Available -and $res.ExitCode -eq 11) {
                    $way = 'filedo'
                    $exitCode = 11
                    return @()
                }
                if ($res.Ok -and $res.ExitCode -eq 0 -and -not $res.Json.data.truncated -and -not $res.Json.data.incomplete -and [int]$res.Json.numbers.unreadableEntries -eq 0) {
                    $way = 'filedo'
                    $exitCode = 0
                    $resVia = if ($res.PSObject.Properties['Via']) { [string]$res.Via } else { '' }
                    $usedMcp = ($resVia -eq 'engine' -or $resVia -eq 'mcp')
                    if ($usedMcp) { $reason = $resVia }
                    $usedMcpExcludeHidden = $usedMcp -and [bool]($res.PSObject.Properties['ExcludeHidden'] -and $res.ExcludeHidden)
                    $needHiddenCheck = (-not $IncludeHidden) -and $(if ($usedMcp) { -not $usedMcpExcludeHidden } else { -not $hasExcludeHidden })
                    return @(ConvertTo-SzaFileDoInfos -Root $full -Entries $res.Json.data.entries -SkipHidden:$needHiddenCheck -MarkContainer)
                }
                $reason = if ($res.Ok) { 'partial-result' } else { 'filedo-failed' }
            } catch {
                $reason = 'error'
                Write-Warning "[filedo-cli] mixed list of '$Path' fell back to native: $($_.Exception.Message)"
            }
        }
        $way = 'fallback'
        $exitCode = 0
        return @(Get-ChildItem -LiteralPath $full -Filter $Filter -Force:$IncludeHidden -ErrorAction SilentlyContinue)
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'list-items' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'list'
    }
}

function Get-SzaFileDoListingSet {
    <#
    .SYNOPSIS
        Several listings at once. Each query is @{ Path; Filter; Type = 'file' (default) | 'dir'; Recurse; IncludeHidden };
        element N of the answer is what Get-SzaFileDoChildFiles or Get-SzaFileDoChildDirectories returns for query N.
    .DESCRIPTION
        One `filedo chain --with-data` answers up to 20 queries for one process start (CANONR-0808, FILEDO-1196).
        A query it does not answer in full is asked by itself, as is everything where FileDO cannot do this:
        no service, a build without `--with-data`, a brace in a path or filter, a cut answer. -Recurse applies to
        files only. Assign the result: `$found = Get-SzaFileDoListingSet -Query $queries`.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][hashtable[]]$Query)
    $answers = [object[]]::new($Query.Count)
    if ($Query.Count -gt 1 -and (Test-SzaFileDoService) -and (Test-SzaFileDoCliOption 'chain' '--with-data')) {
        # A brace would be read as a reference to an earlier step; a missing folder is answered without FileDO.
        $asked = @(for ($i = 0; $i -lt $Query.Count; $i++) {
                if ("$($Query[$i]['Path'])$($Query[$i]['Filter'])" -match '[{}]') { continue }
                if ([IO.Directory]::Exists((ConvertTo-SzaFileDoFullPath $Query[$i]['Path']))) { $i } else { $answers[$i] = @() }
            })
        for ($from = 0; $from -lt $asked.Count; $from += 20) {
            $part = @($asked[$from..([Math]::Min($from + 20, $asked.Count) - 1)])
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $steps = @(foreach ($i in $part) {
                    $q = $Query[$i]
                    $line = @('list', (ConvertTo-SzaFileDoFullPath $q['Path']))
                    if ($q['Type'] -eq 'dir' -or -not $q['Recurse']) { $line += @('--depth', '1') }
                    if ($q['Filter'] -and $q['Filter'] -ne '*') { $line += @('--name', [string]$q['Filter']) }
                    $line += @('--type', $(if ($q['Type'] -eq 'dir') { 'dir' } else { 'file' }), 'nohist')
                    @{ args = $line }
                })
            $file = [IO.Path]::GetTempFileName()
            try {
                [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $steps -Depth 4), [Text.UTF8Encoding]::new($false))
                # A step that matches nothing (11) makes the chain itself exit non-zero; the steps are read one by one.
                $res = Invoke-SzaFileDoJson -Operation 'chain' -Arguments @('chain', '--file', $file, '--continue-on-error', '--with-data') -AllowExitCodes @(0, 1, 11) -NoStat
            } catch {
                Write-Warning "[filedo-cli] listing set fell back to single calls: $($_.Exception.Message)"
                break
            } finally {
                [IO.File]::Delete($file)
            }
            if (-not $res.Ok -or -not $res.Json.PSObject.Properties['data'] -or -not $res.Json.data.PSObject.Properties['steps']) { break }
            foreach ($step in @($res.Json.data.steps)) {
                $i = $part[$step.step - 1]
                if ($step.exitCode -eq 11) { $answers[$i] = @(); continue }
                if ($step.exitCode -ne 0 -or -not $step.PSObject.Properties['data']) { continue }
                $data = $step.data
                if ($data.PSObject.Properties['dataCut'] -or ($data.PSObject.Properties['truncated'] -and $data.truncated) -or ($data.PSObject.Properties['incomplete'] -and $data.incomplete)) { continue }
                $q = $Query[$i]
                $isDir = $q['Type'] -eq 'dir'
                $full = ConvertTo-SzaFileDoFullPath $q['Path']
                if (-not $isDir) {
                    $answers[$i] = @(ConvertTo-SzaFileDoInfos -Root $full -Entries $data.files -SkipHidden:(-not $q['IncludeHidden']))
                    continue
                }
                $rootLength = $full.TrimEnd('\', '/').Length
                $hidden = @{}
                $answers[$i] = @(foreach ($entry in @($data.entries)) {
                        if (-not $entry -or -not $entry.path) { continue }
                        $itemPath = [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                        if (-not $q['IncludeHidden'] -and (Test-SzaFileDoHiddenUnderRoot -Path $itemPath -RootLength $rootLength -Cache $hidden)) { continue }
                        $itemPath
                    })
            }
            Write-SzaFileDoStatRecord -Step 'list-set' -Way 'filedo' -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $res.ExitCode -Operation 'chain'
        }
    }
    for ($i = 0; $i -lt $Query.Count; $i++) {
        if ($null -ne $answers[$i]) { continue }
        $q = $Query[$i]
        $single = @{ Path = $q['Path']; IncludeHidden = [bool]$q['IncludeHidden'] }
        if ($q['Filter']) { $single['Filter'] = $q['Filter'] }
        $answers[$i] = @(if ($q['Type'] -eq 'dir') { Get-SzaFileDoChildDirectories @single } else { Get-SzaFileDoChildFiles @single -Recurse:([bool]$q['Recurse']) })
    }
    return , $answers
}

function Set-SzaFileDoFileTime {
    <#
    .SYNOPSIS
        Sets LastWriteTimeUtc of -Path via `filedo touch --date`, falling back to [IO.File]::SetLastWriteTimeUtc.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][datetime]$LastWriteTimeUtc,
        [switch]$Permanent,
        [switch]$NoUndo
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $utc = $LastWriteTimeUtc.ToUniversalTime()
        if (Test-SzaFileDoCliOperation 'touch') {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('touch')
            [void]$argsList.Add($full)
            [void]$argsList.Add('--date')
            [void]$argsList.Add($utc.ToString('o', [Globalization.CultureInfo]::InvariantCulture))
            if ($Permanent -and (Test-SzaFileDoCliOption -Operation 'touch' -Option '--permanent')) { [void]$argsList.Add('--permanent') }
            if ($NoUndo -and (Test-SzaFileDoCliOption -Operation 'touch' -Option '--no-undo')) { [void]$argsList.Add('--no-undo') }
            $res = Invoke-SzaFileDoJson -Operation 'touch' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo touch failed for '$Path' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        [IO.File]::SetLastWriteTimeUtc($full, $utc)
        $exitCode = 0
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'touch' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'touch'
    }
}

function Get-SzaFileDoWriteTimeMap {
    # Full path -> LastWriteTimeUtc of each existing file or folder in -Path, one listing call per parent folder.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowEmptyCollection()][string[]]$Path = @())
    $map = @{}
    $full = @(foreach ($p in $Path) { if ($p) { ConvertTo-SzaFileDoFullPath $p } })
    if (-not $full.Count) { return $map }
    $parents = @($full | ForEach-Object { [IO.Path]::GetDirectoryName($_) } | Where-Object { $_ } | Sort-Object -Unique)
    $listed = @{}
    $queries = [hashtable[]]@(foreach ($dir in $parents) { @{ Path = $dir; IncludeHidden = $true } })
    if ($queries.Count) {
        $found = Get-SzaFileDoListingSet -Query $queries
        foreach ($set in $found) { foreach ($info in @($set)) { if ($info) { $listed[$info.FullName] = $info.LastWriteTimeUtc } } }
    }
    foreach ($f in $full) {
        if ($listed.ContainsKey($f)) { $map[$f] = $listed[$f] }
        elseif ([IO.File]::Exists($f) -or [IO.Directory]::Exists($f)) { $map[$f] = Get-SzaFileDoLastWriteTimeUtc $f }
    }
    return $map
}

function Get-SzaFileDoLastWriteTimeUtc {
    <#
    .SYNOPSIS
        [IO.File]::GetLastWriteTimeUtc through `filedo list` of the parent (`info` truncates to seconds). A missing
        file answers 1601-01-01 UTC, as the native call does.
    #>
    [CmdletBinding()]
    [OutputType([datetime])]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $leaf = [IO.Path]::GetFileName($full)
        $parent = [IO.Path]::GetDirectoryName($full)
        # --name is a mask: a leaf holding mask characters would match other names.
        if (-not $leaf -or -not $parent -or $leaf.IndexOfAny([char[]]'*?[]') -ge 0) {
            $reason = 'unsupported-path'
        } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        } else {
            $argv = @('list', $parent, '--name', $leaf, '--depth', '1', '--type', 'all')
            # The disk itself, not the service index, which can lag a write made just now.
            if (Test-SzaFileDoCliOption -Operation 'list' -Option '--full-walk') { $argv += '--full-walk' }
            $res = Invoke-SzaFileDoJson -Operation 'list' -Arguments $argv -AllowExitCodes @(0, 11) -NoStat
            $exitCode = $res.ExitCode
            if ($res.Ok -and $exitCode -eq 0) {
                $data = $res.Json.data
                $rows = @()
                foreach ($name in 'entries', 'files') {
                    if ($data.PSObject.Properties[$name]) { $rows += @($data.$name) }
                }
                foreach ($row in $rows) {
                    if ($null -eq $row) { continue }
                    $rowName = if ($row.PSObject.Properties['name']) { [string]$row.name } else { [string]$row.path }
                    if ($rowName -ine $leaf) { continue }
                    $time = ConvertFrom-SzaFileDoIsoUtc $row.modTime
                    if ($null -ne $time) { $way = 'filedo'; return $time }
                }
            }
            # Absent, skipped (a link) or refused: the native call gives the answer and the exception.
            $reason = 'not-listed'
        }
        return [IO.File]::GetLastWriteTimeUtc($full)
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'mtime' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'list'
    }
}

function Remove-SzaFileDoEmptyDirectory {
    # Removes a folder only while it is empty; returns $false when it was kept. Exit 10 'conflict' is that expected
    # answer, not friction.
    param([Parameter(Mandatory)][string]$Path)
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (Test-SzaFileDoCliOption -Operation 'delete' -Option '--empty-only') {
        $res = Invoke-SzaFileDoJson -Operation 'delete' -Step 'delete-empty-dir' -AllowExitCodes @(0, 10) `
            -Arguments @('delete', $full, '--empty-only', '--permanent', '--no-undo', '--yes')
        if ($res.Ok -and $res.ExitCode -eq 0) { return $true }
        if ($res.Ok -and $res.Json.reason -eq 'conflict') { return $false }
    }
    try { [IO.Directory]::Delete($full, $false); return $true } catch { return $false }
}

function Resolve-SzaFileDoRealPath {
    # (Resolve-Path -LiteralPath).Path by way of `exists --resolve`, which also follows junctions and takes the
    # on-disk letter case. A missing path, or an answer on another root (subst, mapped drive), takes Resolve-Path.
    param([Parameter(Mandatory)][string]$Path)
    if (Test-SzaFileDoCliOption -Operation 'exists' -Option '--resolve') {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $res = Invoke-SzaFileDoJson -Operation 'exists' -Step 'real-path' -AllowExitCodes @(0, 11) `
            -Arguments @('exists', $full, '--resolve')
        if ($res.Ok -and $res.ExitCode -eq 0) {
            $entry = @($res.Json.data.paths)[0]
            if ($entry.exists -and $entry.PSObject.Properties['finalPath'] -and $entry.finalPath -and
                [string]::Equals([IO.Path]::GetPathRoot([string]$entry.finalPath), [IO.Path]::GetPathRoot($full), [StringComparison]::OrdinalIgnoreCase)) {
                return [string]$entry.finalPath
            }
        }
    }
    return (Resolve-Path -LiteralPath $Path).Path
}

function Get-SzaFileDoUrlStatus {
    <#
    .SYNOPSIS
        Checks an HTTP(S) URL status code via `filedo fetch check`, falling back to Invoke-WebRequest HEAD->GET
        when FileDO is absent, disabled, or lacks `fetch check`. Returns 0 on network, TLS, or timeout failure.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Url,
        [int]$TimeoutSec = 20,
        [int]$MaxRedirects = 10
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        if (Test-SzaFileDoCliOperation 'fetch check') {
            $res = Invoke-SzaFileDoJson -Operation 'fetch check' -Step 'fetch-check' -AllowExitCodes @(0, 1, 2, 15) -NoStat `
                -Arguments @('fetch', 'check', $Url, '--timeout', "${TimeoutSec}s", '--max-redirects', "$MaxRedirects")
            if ($res.Available) {
                $way = 'filedo'
                $exitCode = $res.ExitCode
                if ($res.ExitCode -eq 0 -and $res.Json -and $res.Json.data -and $res.Json.data.PSObject.Properties['statusCode']) {
                    return [int]$res.Json.data.statusCode
                }
                if ($res.ExitCode -in @(1, 2, 15)) {
                    if ($res.Json -and $res.Json.PSObject.Properties['reason'] -and $res.Json.reason) { $reason = [string]$res.Json.reason }
                    return 0
                }
                $way = 'fallback'
                $reason = if ($res.Json -and $res.Json.PSObject.Properties['reason'] -and $res.Json.reason) { [string]$res.Json.reason } else { "exit-$($res.ExitCode)" }
            } else {
                $reason = Get-SzaFileDoFallbackReason 'op-missing'
            }
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }
        $exitCode = 0
        foreach ($method in 'Head', 'Get') {
            try {
                $response = Invoke-WebRequest -Uri $Url -Method $method -MaximumRedirection $MaxRedirects -TimeoutSec $TimeoutSec `
                    -SkipHttpErrorCheck -ErrorAction Stop
                $code = [int]$response.StatusCode
                if ($method -eq 'Head' -and $code -in 403, 405, 501) { continue }
                return $code
            } catch {
                return 0
            }
        }
        return 0
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'fetch-check' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'fetch check'
    }
}

$szaFileDoExports = @(
    'Get-SzaFileDoSha256',
    'Get-SzaFileDoDirSha256Map',
    'Copy-SzaFileDoItem',
    'Move-SzaFileDoItem',
    'Remove-SzaFileDoItem',
    'Test-SzaFileDoListCanWalkWithoutService',
    'Find-SzaFileDoFile',
    'Test-SzaFileDoHiddenUnderRoot',
    'ConvertTo-SzaFileDoInfos',
    'ConvertFrom-SzaFileDoIsoUtc',
    'Invoke-SzaFileDoList',
    'Get-SzaFileDoChildFiles',
    'Get-SzaFileDoChildDirectories',
    'New-SzaFileDoDirectory',
    'Get-SzaFileDoFileInfo',
    'Get-SzaFileDoChildItems',
    'Get-SzaFileDoListingSet',
    'Set-SzaFileDoFileTime',
    'Get-SzaFileDoWriteTimeMap',
    'Get-SzaFileDoLastWriteTimeUtc',
    'Remove-SzaFileDoEmptyDirectory',
    'Resolve-SzaFileDoRealPath',
    'Get-SzaFileDoUrlStatus'
)
