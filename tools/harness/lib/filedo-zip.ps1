<#
.SYNOPSIS
    Zip archive creation, entry inspection, extraction, and map-packing helpers (lazy-loaded by filedo-cli.ps1).
#>

function New-SzaFileDoZip {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [switch]$IncludeRoot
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
        if (Test-Path -LiteralPath $dstFull) {
            Remove-SzaFileDoItem -Path $dstFull -Permanent
        }

        # `filedo backup <dir> to <zip>` packs the folder's contents at the archive root; `--include-root` keeps
        # `<dir>/` as the top entry, and a build without it leaves -IncludeRoot to ZipFile.
        if (Test-SzaFileDoCliOperation 'backup') {
            if (-not $IncludeRoot -or (Test-SzaFileDoCliOption -Operation 'backup' -Option '--include-root')) {
                $way = 'filedo'
                $argsList = @('backup', $srcFull, 'to', $dstFull, 'y')
                if ($IncludeRoot) { $argsList += '--include-root' }
                $res = Invoke-SzaFileDoJson -Operation 'backup' -Arguments $argsList -NoStat
                $exitCode = $res.ExitCode
                if ($res.Ok -and (Test-Path -LiteralPath $dstFull -PathType Leaf)) {
                    return
                }
                throw "filedo backup failed '$Source' -> '$Destination' (exit $($res.ExitCode)): $($res.Friction)"
            }
            $reason = 'option-missing'
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::CreateFromDirectory(
            $srcFull,
            $dstFull,
            [System.IO.Compression.CompressionLevel]::Optimal,
            [bool]$IncludeRoot
        )
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'zip' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'backup'
    }
}

function Get-SzaFileDoZipEntry {
    <#
    .SYNOPSIS
        Every entry of a zip-format file (.zip, .msix, .aab, .apk): Name as stored (a folder keeps its
        trailing slash) and uncompressed Length. Throws when the file cannot be read as an archive.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        if (Test-SzaFileDoCliOperation 'archive list') {
            $way = 'filedo'
            $res = Invoke-SzaFileDoJson -Operation 'archive list' -Arguments @('archive', 'list', $full) -AllowExitCodes @(0, 11) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok -or $res.ExitCode -ne 0) {
                $why = if ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { [string]$res.Friction }
                throw "filedo archive list failed for '$Path' (exit $($res.ExitCode)): $why"
            }
            foreach ($e in @($res.Json.data.entries)) {
                if ($e) { [pscustomobject]@{ Name = [string]$e.path; Length = [long]$e.uncompressedSize } }
            }
            return
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($full)
        try {
            foreach ($e in $zip.Entries) { [pscustomobject]@{ Name = $e.FullName; Length = [long]$e.Length } }
        } finally {
            $zip.Dispose()
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'archive-list' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'archive list'
    }
}

function Get-SzaFileDoZipEntryText {
    <#
    .SYNOPSIS
        The text of one entry of a zip-format file (UTF-8, BOM honoured), or $null when there is no such
        entry. The name is matched exactly unless -IgnoreCase. A caller that already holds the
        Get-SzaFileDoZipEntry answer passes it as -Listed and saves a second listing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Entry,
        [switch]$IgnoreCase,
        [object[]]$Listed
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $matching = { param($name) if ($IgnoreCase) { $name -ieq $Entry } else { $name -ceq $Entry } }
        if ((Test-SzaFileDoCliOperation 'archive list') -and (Test-SzaFileDoCliOperation 'archive extract')) {
            $way = 'filedo'
            # Listed first: `archive extract` answers a missing entry and a wrong command line with the same exit 10.
            if (-not $PSBoundParameters.ContainsKey('Listed')) { $Listed = @(Get-SzaFileDoZipEntry -Path $full) }
            $matched = @($Listed | Where-Object { & $matching $_.Name }) | Select-Object -First 1
            if ($null -eq $matched) { return $null }
            $stored = [string]$matched.Name
            if (Test-SzaFileDoCliOption -Operation 'archive extract' -Option '--base64') {
                $argsList = @('archive', 'extract', $full, '--entry', $stored, '--base64')
                if ($matched.PSObject.Properties['Length'] -and [long]$matched.Length -gt 1048576 -and
                    (Test-SzaFileDoCliOption -Operation 'archive extract' -Option '--max-bytes')) {
                    $argsList += @('--max-bytes', ([long]$matched.Length + 4096).ToString([Globalization.CultureInfo]::InvariantCulture))
                }
                $res = Invoke-SzaFileDoJson -Operation 'archive extract' -Arguments $argsList -NoStat
                $exitCode = $res.ExitCode
                $fileRow = $null
                if ($res.Ok -and $null -ne $res.Json -and $res.Json.PSObject.Properties['data'] -and
                    $null -ne $res.Json.data -and $res.Json.data.PSObject.Properties['files']) {
                    $fileRow = @($res.Json.data.files) | Select-Object -First 1
                }
                if (-not $res.Ok -or $null -eq $fileRow -or -not $fileRow.PSObject.Properties['base64'] -or $null -eq $fileRow.base64) {
                    throw "filedo archive extract --base64 failed for '$Entry' in '$Path' (exit $($res.ExitCode)): $($res.Friction)"
                }
                $bytes = [Convert]::FromBase64String([string]$fileRow.base64)
                $ms = [IO.MemoryStream]::new($bytes)
                try {
                    $reader = [IO.StreamReader]::new($ms, [Text.Encoding]::UTF8, $true)
                    try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
                } finally {
                    $ms.Dispose()
                }
            }
            $tmp = Join-Path ([IO.Path]::GetTempPath()) ('sza-zip-entry-' + [guid]::NewGuid().ToString('N'))
            try {
                $argsList = @('archive', 'extract', $full, '--entry', $stored, '--out', $tmp)
                if (Test-SzaFileDoCliOption -Operation 'archive extract' -Option '--permanent') {
                    $argsList += '--permanent'
                }
                $res = Invoke-SzaFileDoJson -Operation 'archive extract' -Arguments $argsList -NoStat
                $exitCode = $res.ExitCode
                if (-not $res.Ok) {
                    throw "filedo archive extract failed for '$Entry' in '$Path' (exit $($res.ExitCode)): $($res.Friction)"
                }
                return [IO.File]::ReadAllText($tmp)
            } finally {
                if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
            }
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($full)
        try {
            $found = @($zip.Entries | Where-Object { & $matching $_.FullName }) | Select-Object -First 1
            if (-not $found) { return $null }
            $reader = [IO.StreamReader]::new($found.Open(), [Text.Encoding]::UTF8, $true)
            try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
        } finally {
            $zip.Dispose()
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'archive-text' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'archive extract'
    }
}

function Expand-SzaFileDoZip {
    <#
    .SYNOPSIS
        Extracts all entries of a zip archive into -Destination using `filedo archive extract`,
        falling back to [IO.Compression.ZipFile]::ExtractToDirectory when FileDO is disabled or unavailable.
    .DESCRIPTION
        With -Replace, existing files at destination are overwritten (`--replace`), and `--no-undo` is
        passed when advertised so overwritten files skip Recycle Bin undo. Compatible with PowerShell 5.1 and 7.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Destination,
        [switch]$Replace
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $srcFull = ConvertTo-SzaFileDoFullPath $Path
        $dstFull = ConvertTo-SzaFileDoFullPath $Destination
        if (-not [IO.Directory]::Exists($dstFull)) {
            [void][IO.Directory]::CreateDirectory($dstFull)
        }
        if (Test-SzaFileDoCliOperation 'archive extract') {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('archive')
            [void]$argsList.Add('extract')
            [void]$argsList.Add($srcFull)
            [void]$argsList.Add('to')
            [void]$argsList.Add($dstFull)
            if ($Replace) { [void]$argsList.Add('--replace') }
            if ($Replace -and (Test-SzaFileDoCliOption -Operation 'archive extract' -Option '--no-undo')) {
                [void]$argsList.Add('--no-undo')
            }
            $res = Invoke-SzaFileDoJson -Operation 'archive extract' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo archive extract failed '$Path' -> '$Destination' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        if ($PSVersionTable.PSVersion.Major -ge 7) {
            [IO.Compression.ZipFile]::ExtractToDirectory($srcFull, $dstFull, [bool]$Replace)
        } else {
            $zip = [IO.Compression.ZipFile]::OpenRead($srcFull)
            try {
                $prefix = $dstFull.TrimEnd('\', '/') + '\'
                foreach ($entry in $zip.Entries) {
                    $target = [IO.Path]::GetFullPath((Join-Path $dstFull $entry.FullName))
                    if (-not $target.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -and $target -ine $dstFull.TrimEnd('\', '/')) {
                        throw "zip entry escapes destination: $($entry.FullName)"
                    }
                    if ($entry.FullName.EndsWith('/') -or $entry.FullName.EndsWith('\')) {
                        [void][IO.Directory]::CreateDirectory($target)
                        continue
                    }
                    $parent = Split-Path -Parent $target
                    if ($parent -and -not [IO.Directory]::Exists($parent)) {
                        [void][IO.Directory]::CreateDirectory($parent)
                    }
                    if ($Replace -or -not [IO.File]::Exists($target)) {
                        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, [bool]$Replace)
                    }
                }
            } finally {
                $zip.Dispose()
            }
        }
        $exitCode = 0
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'archive-extract' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'archive extract'
    }
}

function Add-SzaFileDoZipEntries {
    <#
    .SYNOPSIS
        Adds one or more files into a zip archive via `filedo archive add [--create] [--name-in-archive] [--replace]`,
        falling back to [IO.Compression.ZipFile].
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ArchivePath,
        [Parameter(Mandatory)][string[]]$Path,
        [string]$NameInArchive = '',
        [switch]$Create,
        [switch]$Replace
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $arcFull = ConvertTo-SzaFileDoFullPath $ArchivePath
        $arcParent = Split-Path -Parent $arcFull
        if ($arcParent -and -not [IO.Directory]::Exists($arcParent)) {
            [void][IO.Directory]::CreateDirectory($arcParent)
        }
        $fullPaths = @($Path | ForEach-Object { ConvertTo-SzaFileDoFullPath $_ })
        $useRename = (-not [string]::IsNullOrWhiteSpace($NameInArchive) -and $fullPaths.Count -eq 1)
        $hasOp = Test-SzaFileDoCliOperation 'archive add'
        $canCreate = (-not $Create -or (Test-SzaFileDoCliOption -Operation 'archive add' -Option '--create'))
        $canRename = (-not $useRename -or (Test-SzaFileDoCliOption -Operation 'archive add' -Option '--name-in-archive'))
        $canReplace = (-not $Replace -or (Test-SzaFileDoCliOption -Operation 'archive add' -Option '--replace'))
        if ($hasOp -and $canCreate -and $canRename -and $canReplace) {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('archive')
            [void]$argsList.Add('add')
            [void]$argsList.Add($arcFull)
            foreach ($fp in $fullPaths) { [void]$argsList.Add($fp) }
            if ($Create) { [void]$argsList.Add('--create') }
            if ($useRename) {
                [void]$argsList.Add('--name-in-archive')
                [void]$argsList.Add(($NameInArchive -replace '\\', '/'))
            }
            if ($Replace) { [void]$argsList.Add('--replace') }
            $res = Invoke-SzaFileDoJson -Operation 'archive add' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo archive add failed for '$ArchivePath' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return
        }
        $reason = if ($hasOp) { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $mode = if ([IO.File]::Exists($arcFull)) { [IO.Compression.ZipArchiveMode]::Update } elseif ($Create) { [IO.Compression.ZipArchiveMode]::Create } else { throw [IO.FileNotFoundException]::new("Archive not found: '$ArchivePath'", $arcFull) }
        $zip = [IO.Compression.ZipFile]::Open($arcFull, $mode)
        try {
            foreach ($fp in $fullPaths) {
                $entryName = if ($useRename) { $NameInArchive -replace '\\', '/' } else { [IO.Path]::GetFileName($fp) }
                if ($Replace -and $mode -eq [IO.Compression.ZipArchiveMode]::Update) {
                    $existing = $zip.GetEntry($entryName)
                    if ($null -ne $existing) { $existing.Delete() }
                }
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $fp, $entryName, [IO.Compression.CompressionLevel]::Optimal)
            }
        } finally {
            $zip.Dispose()
        }
        $exitCode = 0
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'archive-add' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'archive add'
    }
}

function New-SzaFileDoZipFromMap {
    <#
    .SYNOPSIS
        Creates a zip archive from an entry-name -> source-file map via `filedo archive add --create --names-from`,
        falling back to [IO.Compression.ZipFile].
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Entries,
        [switch]$Replace
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $dstFull = ConvertTo-SzaFileDoFullPath $Destination
        $dstParent = Split-Path -Parent $dstFull
        if ($dstParent -and -not [IO.Directory]::Exists($dstParent)) {
            [void][IO.Directory]::CreateDirectory($dstParent)
        }
        if ($Replace -and [IO.File]::Exists($dstFull)) {
            Remove-SzaFileDoItem -Path $dstFull -Permanent -NoUndo
        }
        $pairs = [System.Collections.Generic.List[object]]::new()
        $hasUnsafeDelim = $false
        foreach ($entryKey in $Entries.Keys) {
            $entryNorm = ([string]$entryKey) -replace '\\', '/'
            $srcFull = ConvertTo-SzaFileDoFullPath ([string]$Entries[$entryKey])
            if ("$srcFull$entryNorm" -match "[\|\r\n]") { $hasUnsafeDelim = $true }
            [void]$pairs.Add(@{ Entry = $entryNorm; Source = $srcFull })
        }
        $canUseFileDo = ($pairs.Count -gt 0 -and -not $hasUnsafeDelim -and
            (Test-SzaFileDoCliOperation 'archive add') -and
            (Test-SzaFileDoCliOption -Operation 'archive add' -Option '--create') -and
            (Test-SzaFileDoCliOption -Operation 'archive add' -Option '--names-from'))
        if ($canUseFileDo) {
            $way = 'filedo'
            $mapFile = [IO.Path]::GetTempFileName()
            try {
                $lines = @($pairs | ForEach-Object { "$($_.Source)|$($_.Entry)" })
                [IO.File]::WriteAllLines($mapFile, $lines, [Text.UTF8Encoding]::new($false))
                $res = Invoke-SzaFileDoJson -Operation 'archive add' -Arguments @('archive', 'add', $dstFull, '--create', '--names-from', $mapFile) -AllowExitCodes @(0) -NoStat
                $exitCode = $res.ExitCode
                if (-not $res.Ok) {
                    throw "filedo archive add --names-from failed for '$Destination' (exit $($res.ExitCode)): $($res.Friction)"
                }
                return
            } finally {
                if ([IO.File]::Exists($mapFile)) { [IO.File]::Delete($mapFile) }
            }
        }
        $reason = if ($pairs.Count -eq 0) { 'empty-map' } elseif ($hasUnsafeDelim) { 'delimiter-fallback' } elseif (Test-SzaFileDoCliOperation 'archive add') { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::Open($dstFull, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($p in $pairs) {
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $p.Source, $p.Entry, [IO.Compression.CompressionLevel]::Optimal)
            }
        } finally {
            $zip.Dispose()
        }
        $exitCode = 0
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'archive-add-map' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'archive add'
    }
}

$szaFileDoExports = @(
    'New-SzaFileDoZip',
    'Get-SzaFileDoZipEntry',
    'Get-SzaFileDoZipEntryText',
    'Expand-SzaFileDoZip',
    'Add-SzaFileDoZipEntries',
    'New-SzaFileDoZipFromMap'
)
