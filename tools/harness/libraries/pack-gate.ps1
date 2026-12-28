#requires -Version 7.0
<#
.SYNOPSIS
    Pre-pack and release gate for shared library packages (contract LIBRARY-PACKAGE 0.2).

.DESCRIPTION
    Validates a candidate library archive (.nupkg, .jar, or .aar) against the three checks of
    the shared-library operating model:
      1. Package manifest (L1): requires a single UTF-8 JSON manifest inside the archive -
         sza-library.json at the root of a .nupkg, or per-module
         META-INF/sza-library/<group>_<artifact>.json (exact case, matching Maven group:artifact
         libraryId; AAR root zip entry, never inside classes.jar) in a .jar/.aar, while still
         accepting legacy META-INF/sza-library.json on existing archives when no per-module
         manifest is present -
         carrying schemaVersion 1, libraryId, date-time version (YY.MMDD.HHmm), full commit SHA
         sourceCommit, and a contracts array (empty allowed). Unknown members are ignored.
         For .nupkg, a root *.nuspec (when present) must agree on id and version. Versions are
         compared numerically everywhere (NuGet drops leading zeros in the nuspec and file name). Optional
         -ExpectedLibraryId, -ExpectedVersion, and -ExpectedSourceCommit cross-check the manifest.
      2. Version immutability (L2): requires -PublishedDir and/or -PublishedIndex. Refuses the
         package when the same (libraryId, version) is already published with a different SHA-256;
         an identical hash passes.
      3. Catalog contract vectors (L3): when contracts is non-empty, reads _meta/REGISTRY.md and
         each contract's header block under -CatalogRoot (default: SZA_CONTRACTS_ROOT). Fails on
         unknown contract ids, version mismatches against the catalog copy, or any vector-publishing
         contract without a passing run in -VectorResults. A contract publishes vectors when its
         artifacts name a file in a vectors/ or conformance/ folder, or elsewhere a JSON file that is
         called (*-)vectors.json or carries "contract": <its id> and "check". Contracts that publish no vectors are
         reported (NO_VECTORS) and are not counted as passed. Any failed or skipped entry in
         -VectorResults fails the gate.

    -VectorResults expects UTF-8 JSON:
      { "schemaVersion": 1, "results": [ { "id": "CONTRACT-ID", "version": "1.0", "ran": 10, "failed": 0, "skipped": 0 } ] }
    where skipped is optional and defaults to 0.

    -PublishedIndex expects UTF-8 JSON (an array or { "packages": [...] }) or JSONL (one object
    per non-empty line) with { "libraryId", "version", "sha256" } records.

.PARAMETER PackagePath
    Path to the candidate .nupkg, .jar, or .aar package file.

.PARAMETER PublishedDir
    Folder holding previously published package archives and/or *.sha256 sidecars.

.PARAMETER PublishedIndex
    JSON or JSONL file holding previously published { libraryId, version, sha256 } records.

.PARAMETER VectorResults
    JSON report emitted by the library's catalog vector test run.

.PARAMETER CatalogRoot
    Contracts catalog root. Default: environment variable SZA_CONTRACTS_ROOT.

.PARAMETER ExpectedLibraryId
    Optional library id the manifest must match.

.PARAMETER ExpectedVersion
    Optional version string the manifest must match.

.PARAMETER ExpectedSourceCommit
    Optional full commit SHA the manifest must match.

.PARAMETER Json
    Emit a single JSON object to stdout instead of plain text lines.

.PARAMETER Help
    Print this help text and exit 0.

Exit codes:
  0  all gate checks passed
  1  at least one gate rule failed
  2  bad arguments or unreadable input/catalog
#>
[CmdletBinding()]
param(
    [string]$PackagePath = '',
    [string]$PublishedDir = '',
    [string]$PublishedIndex = '',
    [string]$VectorResults = '',
    [string]$CatalogRoot = '',
    [string]$ExpectedLibraryId = '',
    [string]$ExpectedVersion = '',
    [string]$ExpectedSourceCommit = '',
    [switch]$Json,
    [switch]$Help
)

if ($Help) {
    . (Join-Path $PSScriptRoot '../_help.ps1')
    Show-SzaHelp $PSCommandPath
    exit 0
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) {
    . (Join-Path $PSScriptRoot '../lib/filedo-cli.ps1')
}

$script:IsWindowsHost = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
$script:PathCmp = if ($script:IsWindowsHost) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
$script:PathComparer = if ($script:IsWindowsHost) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }

function Write-GateError([string]$Message) {
    if ($Json) {
        [ordered]@{ verdict = 'error'; error = $Message } | ConvertTo-Json -Depth 5 | Write-Output
    } else {
        Write-Host "pack-gate: COULD NOT RUN - $Message" -ForegroundColor Red
    }
    exit 2
}

function Test-HasProp($Obj, [string]$Name) {
    return ($null -ne $Obj) -and ($Obj -is [pscustomobject]) -and ($Obj.PSObject.Properties.Name -contains $Name)
}

function Test-IsJsonArray($Value) {
    if ($null -eq $Value) { return $false }
    if ($Value -is [string] -or $Value -is [Collections.IDictionary]) { return $false }
    $base = $Value.PSObject.BaseObject
    if ($base -is [System.Array]) { return $true }
    return ($base -is [Collections.IEnumerable]) -and ($base -isnot [Management.Automation.PSCustomObject])
}

function Test-IsJsonInt($Value) {
    return ($Value -is [int]) -or ($Value -is [long])
}

function Test-DateTimeVersion([string]$Version) {
    if ($Version -cnotmatch '^(\d{2})\.(\d{2})(\d{2})\.(\d{2})(\d{2})$') { return $false }
    $stamp = "20$($Matches[1])$($Matches[2])$($Matches[3])$($Matches[4])$($Matches[5])"
    $parsed = [datetime]::MinValue
    return [datetime]::TryParseExact(
        $stamp,
        'yyyyMMddHHmm',
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::None,
        [ref]$parsed
    )
}

# NuGet drops leading zeros (26.1227.0942 -> 26.1227.942), so versions are compared segment by segment as numbers.
function Get-VersionKey([string]$Version) {
    if ($Version -cnotmatch '^[0-9]+(?:\.[0-9]+)*$') { return $Version }
    return (@($Version.Split('.') | ForEach-Object { $n = $_.TrimStart('0'); if ($n) { $n } else { '0' } }) -join '.')
}

function Test-SameVersion([string]$Left, [string]$Right) {
    return (Get-VersionKey $Left) -ceq (Get-VersionKey $Right)
}

function Get-VersionPattern([string]$Version) {
    return (@((Get-VersionKey $Version).Split('.') | ForEach-Object { '0*' + [regex]::Escape($_) }) -join '\.')
}

function Get-FullPath([string]$Path) {
    if ([IO.Path]::IsPathRooted($Path)) { return [IO.Path]::GetFullPath($Path) }
    return [IO.Path]::GetFullPath((Join-Path $PWD.ProviderPath $Path))
}

function Get-ExpectedPerModuleManifestPath([string]$LibraryId) {
    if ($LibraryId -cnotmatch '^([^/\\:\s]+):([^/\\:\s]+)$') { return $null }
    $group = $Matches[1]
    $artifact = $Matches[2]
    if ($group -ceq '.' -or $group -ceq '..' -or $artifact -ceq '.' -or $artifact -ceq '..') { return $null }
    return "META-INF/sza-library/${group}_${artifact}.json"
}

function Get-NormalizedEntryName([string]$Name) {
    return $Name.Replace('\', '/')
}

function Get-NestedZipEntries {
    param(
        [string]$ArchivePath,
        [string]$EntryName
    )
    if (Test-SzaFileDoCliOperation 'archive extract') {
        $tmp = Join-Path ([IO.Path]::GetTempPath()) ('sza-nested-jar-' + [guid]::NewGuid().ToString('N') + '.jar')
        try {
            $argsList = @('archive', 'extract', $ArchivePath, '--entry', $EntryName, '--out', $tmp)
            if (Test-SzaFileDoCliOption -Operation 'archive extract' -Option '--permanent') {
                $argsList += '--permanent'
            }
            $res = Invoke-SzaFileDoJson -Operation 'archive extract' -Arguments $argsList -NoStat
            if (-not $res.Ok) {
                throw "filedo archive extract failed for '$EntryName' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return @(Get-SzaFileDoZipEntry -Path $tmp)
        } finally {
            if (Test-Path -LiteralPath $tmp -PathType Leaf) {
                Remove-SzaFileDoItem -Path $tmp -Permanent -NoUndo -IgnoreErrors
            }
        }
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $outer = [IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try {
        $found = @($outer.Entries | Where-Object { $_.FullName -ceq $EntryName }) | Select-Object -First 1
        if ($null -eq $found) { return @() }
        $stream = $found.Open()
        try {
            $inner = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Read)
            try {
                return @($inner.Entries | ForEach-Object { [pscustomobject]@{ Name = $_.FullName; Length = [long]$_.Length } })
            } finally {
                $inner.Dispose()
            }
        } finally {
            $stream.Dispose()
        }
    } finally {
        $outer.Dispose()
    }
}

function Test-AarClassesJarClean {
    param(
        [string]$ArchivePath,
        [object[]]$Entries,
        [Collections.Generic.List[string]]$Failures
    )
    $classJars = @($Entries | Where-Object { (Get-NormalizedEntryName $_.Name) -ieq 'classes.jar' })
    foreach ($cj in $classJars) {
        try {
            $nested = @(Get-NestedZipEntries -ArchivePath $ArchivePath -EntryName $cj.Name)
        } catch {
            $Failures.Add("MANIFEST: could not inspect '$($cj.Name)' in AAR: $($_.Exception.Message)")
            continue
        }
        foreach ($ne in $nested) {
            $nName = Get-NormalizedEntryName ([string]$ne.Name)
            if ($nName -imatch '^META-INF/sza-library(?:\.json|/.+\.json)$') {
                $Failures.Add("MANIFEST: AAR must keep sza-library manifest at the AAR root zip entry, never inside classes.jar (found '$nName')")
            }
        }
    }
}

function Read-ManifestFromArchive {
    param(
        [string]$ArchivePath,
        [string]$Extension,
        [object[]]$Entries
    )
    $ext = $Extension.ToLowerInvariant()
    if ($ext -eq '.nupkg') {
        $expected = 'sza-library.json'
        $hits = @($Entries | Where-Object { (Get-NormalizedEntryName $_.Name) -ieq $expected })
        if ($hits.Count -eq 0) {
            return [pscustomobject]@{ Ok = $false; Error = "missing required manifest '$expected'"; Object = $null; EntryPath = ''; Format = '' }
        }
        if ($hits.Count -gt 1) {
            return [pscustomobject]@{ Ok = $false; Error = "duplicate manifest entries for '$expected' ($($hits.Count) found)"; Object = $null; EntryPath = ''; Format = '' }
        }
        $normName = Get-NormalizedEntryName $hits[0].Name
        if ($normName -cne $expected) {
            return [pscustomobject]@{ Ok = $false; Error = "manifest entry '$normName' must be cased '$expected'"; Object = $null; EntryPath = ''; Format = '' }
        }
        $format = 'root'
        $targetEntry = $hits[0].Name
        $entryPath = $normName
    } elseif ($ext -in '.jar', '.aar') {
        $perModuleAll = @($Entries | Where-Object { (Get-NormalizedEntryName $_.Name) -imatch '^META-INF/sza-library/.+\.json$' })
        $legacyHits = @($Entries | Where-Object { (Get-NormalizedEntryName $_.Name) -ieq 'META-INF/sza-library.json' })
        if ($perModuleAll.Count -eq 0 -and $legacyHits.Count -eq 0) {
            return [pscustomobject]@{ Ok = $false; Error = "missing required manifest 'META-INF/sza-library/<group>_<artifact>.json' (or legacy 'META-INF/sza-library.json')"; Object = $null; EntryPath = ''; Format = '' }
        }
        if ($perModuleAll.Count -gt 0 -and $legacyHits.Count -gt 0) {
            return [pscustomobject]@{ Ok = $false; Error = "multiple library manifests found (both per-module under 'META-INF/sza-library/' and legacy 'META-INF/sza-library.json')"; Object = $null; EntryPath = ''; Format = '' }
        }
        if ($perModuleAll.Count -gt 1) {
            $names = ($perModuleAll | ForEach-Object { Get-NormalizedEntryName $_.Name }) -join ', '
            return [pscustomobject]@{ Ok = $false; Error = "duplicate/multiple manifest entries under 'META-INF/sza-library/' ($($perModuleAll.Count) found: $names)"; Object = $null; EntryPath = ''; Format = '' }
        }
        if ($legacyHits.Count -gt 1) {
            return [pscustomobject]@{ Ok = $false; Error = "duplicate manifest entries for 'META-INF/sza-library.json' ($($legacyHits.Count) found)"; Object = $null; EntryPath = ''; Format = '' }
        }
        if ($perModuleAll.Count -eq 1) {
            $normName = Get-NormalizedEntryName $perModuleAll[0].Name
            if ($normName -inotmatch '^META-INF/sza-library/[^/]+\.json$') {
                return [pscustomobject]@{ Ok = $false; Error = "misplaced manifest entry '$normName' (expected 'META-INF/sza-library/<group>_<artifact>.json')"; Object = $null; EntryPath = ''; Format = '' }
            }
            if ($normName -cnotmatch '^META-INF/sza-library/[^/]+\.json$') {
                return [pscustomobject]@{ Ok = $false; Error = "manifest entry '$normName' must use exact casing 'META-INF/sza-library/<group>_<artifact>.json'"; Object = $null; EntryPath = ''; Format = '' }
            }
            $format = 'per-module'
            $targetEntry = $perModuleAll[0].Name
            $entryPath = $normName
        } else {
            $normName = Get-NormalizedEntryName $legacyHits[0].Name
            if ($normName -cne 'META-INF/sza-library.json') {
                return [pscustomobject]@{ Ok = $false; Error = "manifest entry '$normName' must be cased 'META-INF/sza-library.json'"; Object = $null; EntryPath = ''; Format = '' }
            }
            $format = 'legacy'
            $targetEntry = $legacyHits[0].Name
            $entryPath = $normName
        }
    } else {
        return [pscustomobject]@{ Ok = $false; Error = "unsupported archive extension '$Extension'"; Object = $null; EntryPath = ''; Format = '' }
    }
    $text = Get-SzaFileDoZipEntryText -Path $ArchivePath -Entry $targetEntry -Listed $Entries
    if ($null -eq $text) {
        return [pscustomobject]@{ Ok = $false; Error = "could not extract manifest '$entryPath'"; Object = $null; EntryPath = ''; Format = '' }
    }
    try {
        $obj = $text | ConvertFrom-Json -Depth 20 -DateKind String
    } catch {
        return [pscustomobject]@{ Ok = $false; Error = "invalid JSON in '$entryPath': $($_.Exception.Message)"; Object = $null; EntryPath = ''; Format = '' }
    }
    return [pscustomobject]@{ Ok = $true; Error = ''; Object = $obj; EntryPath = $entryPath; Format = $format }
}

function Test-LibraryManifest {
    param(
        $Obj,
        [string]$Extension,
        [string]$ExpLibId,
        [string]$ExpVersion,
        [string]$ExpCommit,
        [Collections.Generic.List[string]]$Failures
    )
    if ($Obj -isnot [pscustomobject]) {
        $Failures.Add('MANIFEST: top-level JSON value must be an object')
        return $null
    }
    foreach ($req in 'schemaVersion', 'libraryId', 'version', 'sourceCommit', 'contracts') {
        if (-not (Test-HasProp $Obj $req)) {
            $Failures.Add("MANIFEST: missing required member '$req'")
        }
    }

    $schemaOk = $false
    if (Test-HasProp $Obj 'schemaVersion') {
        $sv = $Obj.schemaVersion
        if ((Test-IsJsonInt $sv) -and ([long]$sv -eq 1L)) {
            $schemaOk = $true
        } else {
            $Failures.Add("MANIFEST: 'schemaVersion' must be integer 1 (got '$sv')")
        }
    }

    $libId = ''
    if (Test-HasProp $Obj 'libraryId') {
        if ($Obj.libraryId -is [string] -and $Obj.libraryId -cmatch '^\S+$') {
            $libId = [string]$Obj.libraryId
        } else {
            $Failures.Add("MANIFEST: 'libraryId' must be a non-empty string with no whitespace")
        }
    }

    $ver = ''
    if (Test-HasProp $Obj 'version') {
        if ($Obj.version -is [string] -and (Test-DateTimeVersion ([string]$Obj.version))) {
            $ver = [string]$Obj.version
        } else {
            $Failures.Add("MANIFEST: 'version' must be a valid YY.MMDD.HHmm date-time string (got '$($Obj.version)')")
        }
    }

    $commit = ''
    if (Test-HasProp $Obj 'sourceCommit') {
        if ($Obj.sourceCommit -is [string] -and ([string]$Obj.sourceCommit) -cmatch '^[0-9a-fA-F]{40}(?:[0-9a-fA-F]{24})?$') {
            $commit = ([string]$Obj.sourceCommit).ToLowerInvariant()
        } else {
            $Failures.Add("MANIFEST: 'sourceCommit' must be a full 40- or 64-character hex commit SHA")
        }
    }

    $contracts = [Collections.Generic.List[object]]::new()
    if (Test-HasProp $Obj 'contracts') {
        if (-not (Test-IsJsonArray $Obj.contracts)) {
            $Failures.Add("MANIFEST: 'contracts' must be a JSON array")
        } else {
            $seenIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            $idx = 0
            foreach ($entry in $Obj.contracts) {
                if ($entry -isnot [pscustomobject]) {
                    $Failures.Add("MANIFEST: contracts[$idx] must be an object")
                    $idx++
                    continue
                }
                $cid = if ((Test-HasProp $entry 'id') -and $entry.id -is [string]) { [string]$entry.id } else { '' }
                $cver = if ((Test-HasProp $entry 'version') -and $entry.version -is [string]) { [string]$entry.version } else { '' }
                if ($cid -cnotmatch '^[A-Z][A-Z0-9-]*$') {
                    $Failures.Add("MANIFEST: contracts[$idx].id '$cid' must match ^[A-Z][A-Z0-9-]*$")
                } elseif (-not $seenIds.Add($cid)) {
                    $Failures.Add("MANIFEST: duplicate contract id '$cid' in contracts")
                }
                if ($cver -cnotmatch '^\d+\.\d+$') {
                    $Failures.Add("MANIFEST: contracts[$idx].version '$cver' must match MAJOR.MINOR")
                }
                if ($cid -and $cver) {
                    $contracts.Add([pscustomobject]@{ id = $cid; version = $cver })
                }
                $idx++
            }
        }
    }

    $isNuget = $Extension.Equals('.nupkg', [StringComparison]::OrdinalIgnoreCase)
    if ($ExpLibId -and $libId) {
        $matchId = if ($isNuget) { $libId -ieq $ExpLibId } else { $libId -ceq $ExpLibId }
        if (-not $matchId) {
            $Failures.Add("MANIFEST: libraryId '$libId' does not match expected '$ExpLibId'")
        }
    }
    if ($ExpVersion -and $ver -and (-not (Test-SameVersion $ver $ExpVersion))) {
        $Failures.Add("MANIFEST: version '$ver' does not match expected '$ExpVersion'")
    }
    if ($ExpCommit -and $commit -and ($commit -ine $ExpCommit)) {
        $Failures.Add("MANIFEST: sourceCommit '$commit' does not match expected '$ExpCommit'")
    }

    return [pscustomobject]@{
        schemaOk     = $schemaOk
        libraryId    = $libId
        version      = $ver
        sourceCommit = $commit
        contracts    = $contracts.ToArray()
    }
}

function Test-NuspecParity {
    param(
        [string]$ArchivePath,
        [object[]]$Entries,
        [string]$LibraryId,
        [string]$Version,
        [Collections.Generic.List[string]]$Failures
    )
    $nuspecs = @($Entries | Where-Object { (Get-NormalizedEntryName $_.Name) -match '^[^/]+\.nuspec$' })
    if ($nuspecs.Count -eq 0) { return }
    if ($nuspecs.Count -gt 1) {
        $Failures.Add("NUSPEC: multiple root .nuspec entries found ($($nuspecs.Count))")
        return
    }
    $xmlText = Get-SzaFileDoZipEntryText -Path $ArchivePath -Entry $nuspecs[0].Name -Listed $Entries
    if ($null -eq $xmlText) {
        $Failures.Add("NUSPEC: could not read '$($nuspecs[0].Name)'")
        return
    }
    try {
        [xml]$doc = $xmlText
    } catch {
        $Failures.Add("NUSPEC: invalid XML in '$($nuspecs[0].Name)': $($_.Exception.Message)")
        return
    }
    $idNode = $doc.SelectSingleNode("/*[local-name()='package']/*[local-name()='metadata']/*[local-name()='id']")
    $verNode = $doc.SelectSingleNode("/*[local-name()='package']/*[local-name()='metadata']/*[local-name()='version']")
    $nsId = if ($idNode) { $idNode.InnerText.Trim() } else { '' }
    $nsVer = if ($verNode) { $verNode.InnerText.Trim() } else { '' }
    if ($LibraryId -and $nsId -ine $LibraryId) {
        $Failures.Add("NUSPEC: id '$nsId' does not match manifest libraryId '$LibraryId'")
    }
    if ($Version -and -not (Test-SameVersion $nsVer $Version)) {
        $Failures.Add("NUSPEC: version '$nsVer' does not match manifest version '$Version'")
    }
}

function Read-Sha256Sidecar([string]$Path) {
    $raw = Get-SzaFileDoText -Path $Path -PreserveEol
    $lines = @($raw -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($lines.Count -ne 1) {
        return [pscustomobject]@{ Ok = $false; Hash = ''; Error = "expected exactly 1 hash line, found $($lines.Count)" }
    }
    if ($lines[0] -cmatch '^([0-9a-fA-F]{64})(?:[ \t]+[* ]?(.+))?$') {
        return [pscustomobject]@{ Ok = $true; Hash = $Matches[1].ToLowerInvariant(); Error = '' }
    }
    return [pscustomobject]@{ Ok = $false; Hash = ''; Error = "unrecognized .sha256 content '$($lines[0])'" }
}

function Test-ArtifactNameMatch {
    param(
        [string]$FileName,
        [string]$LibraryId,
        [string]$Version,
        [string]$Extension
    )
    $extNoDot = $Extension.TrimStart('.')
    $escVer = Get-VersionPattern $Version
    $escExt = [regex]::Escape($extNoDot)
    if ($Extension.Equals('.nupkg', [StringComparison]::OrdinalIgnoreCase)) {
        $escId = [regex]::Escape($LibraryId)
        return ($FileName -imatch "^$escId\.$escVer\.$escExt$")
    }
    $artifact = if ($LibraryId.Contains(':')) { $LibraryId.Split(':')[-1] } else { $LibraryId }
    $escArt = [regex]::Escape($artifact)
    return ($FileName -imatch "^$escArt-$escVer\.$escExt$")
}

function Read-PublishedIndex([string]$Path) {
    $raw = Get-SzaFileDoText -Path $Path -PreserveEol
    $records = [Collections.Generic.List[object]]::new()
    $isJsonl = [IO.Path]::GetExtension($Path).Equals('.jsonl', [StringComparison]::OrdinalIgnoreCase)
    if ($isJsonl) {
        $lineNo = 0
        foreach ($line in ($raw -split "`r?`n")) {
            $lineNo++
            $trimmed = $line.Trim()
            if (-not $trimmed) { continue }
            $item = $trimmed | ConvertFrom-Json -Depth 10 -DateKind String
            if ($item -isnot [pscustomobject]) {
                throw "published index line $lineNo must be a JSON object"
            }
            $records.Add($item)
        }
    } else {
        $doc = ConvertFrom-Json -InputObject $raw -Depth 10 -DateKind String -NoEnumerate
        if (Test-IsJsonArray $doc) {
            foreach ($item in $doc) { $records.Add($item) }
        } elseif ($doc -is [pscustomobject] -and (Test-HasProp $doc 'packages') -and (Test-IsJsonArray $doc.packages)) {
            foreach ($item in $doc.packages) { $records.Add($item) }
        } else {
            throw 'published index must be a JSON array, { "packages": [...] }, or a .jsonl file'
        }
    }
    $out = [Collections.Generic.List[object]]::new()
    $i = 0
    foreach ($rec in $records) {
        if ($rec -isnot [pscustomobject]) { throw "published index entry[$i] must be an object" }
        foreach ($req in 'libraryId', 'version', 'sha256') {
            if (-not (Test-HasProp $rec $req) -or $rec.$req -isnot [string] -or [string]::IsNullOrWhiteSpace($rec.$req)) {
                throw "published index entry[$i] missing non-empty string '$req'"
            }
        }
        $hash = ([string]$rec.sha256).Trim().ToLowerInvariant()
        if ($hash -cnotmatch '^[0-9a-f]{64}$') {
            throw "published index entry[$i] has invalid sha256 '$($rec.sha256)'"
        }
        $out.Add([pscustomobject]@{
            libraryId = [string]$rec.libraryId
            version   = [string]$rec.version
            sha256    = $hash
        })
        $i++
    }
    return $out.ToArray()
}

function Test-VersionImmutability {
    param(
        [string]$PkgFullPath,
        [string]$PkgSha256,
        [string]$Extension,
        [string]$LibraryId,
        [string]$Version,
        [string]$PubDir,
        [string]$PubIndex,
        [Collections.Generic.List[string]]$Failures
    )
    $isNuget = $Extension.Equals('.nupkg', [StringComparison]::OrdinalIgnoreCase)
    $matched = 0
    $conflicts = 0

    if ($PubDir) {
        $dirFiles = @(Get-SzaFileDoChildFiles -Path $PubDir -Filter '*' -Recurse)
        foreach ($file in $dirFiles) {
            $full = [IO.Path]::GetFullPath($file.FullName)
            $leaf = [IO.Path]::GetFileName($full)

            if ($leaf.EndsWith('.sha256', [StringComparison]::OrdinalIgnoreCase)) {
                $targetName = $leaf.Substring(0, $leaf.Length - 7)
                $targetFull = $full.Substring(0, $full.Length - 7)
                $isSameTarget = [string]::Equals($targetFull, $PkgFullPath, $script:PathCmp)
                $isNameMatch = Test-ArtifactNameMatch -FileName $targetName -LibraryId $LibraryId -Version $Version -Extension $Extension
                if (-not $isSameTarget -and -not $isNameMatch) { continue }
                $matched++
                $sc = Read-Sha256Sidecar -Path $full
                if (-not $sc.Ok) {
                    $conflicts++
                    $Failures.Add("IMMUTABLE: invalid sidecar '$full': $($sc.Error)")
                } elseif ($sc.Hash -cne $PkgSha256) {
                    $conflicts++
                    $Failures.Add("IMMUTABLE: $LibraryId $Version already published with sha256 $($sc.Hash) (sidecar '$leaf'), candidate is $PkgSha256")
                }
                continue
            }

            if ([string]::Equals($full, $PkgFullPath, $script:PathCmp)) { continue }
            $fExt = [IO.Path]::GetExtension($leaf)
            if ($fExt -notin '.nupkg', '.jar', '.aar') { continue }

            $isMatch = $false
            if (Test-ArtifactNameMatch -FileName $leaf -LibraryId $LibraryId -Version $Version -Extension $Extension) {
                $isMatch = $true
            } elseif ($leaf -match "(?<![0-9])$(Get-VersionPattern $Version)(?![0-9])") {
                try {
                    $otherEntries = @(Get-SzaFileDoZipEntry -Path $full)
                    $otherMf = Read-ManifestFromArchive -ArchivePath $full -Extension $fExt -Entries $otherEntries
                    if ($otherMf.Ok -and $otherMf.Object -is [pscustomobject] -and
                        (Test-HasProp $otherMf.Object 'libraryId') -and (Test-HasProp $otherMf.Object 'version') -and
                        ($otherMf.Object.libraryId -is [string]) -and ($otherMf.Object.version -is [string])) {
                        $idEq = if ($isNuget) { $otherMf.Object.libraryId -ieq $LibraryId } else { $otherMf.Object.libraryId -ceq $LibraryId }
                        if ($idEq -and (Test-SameVersion $otherMf.Object.version $Version)) { $isMatch = $true }
                    }
                } catch {
                    # Ignore unrelated archives that cannot be inspected as a library package.
                }
            }
            if (-not $isMatch) { continue }
            $matched++
            $existingHash = Get-SzaFileDoSha256 -Path $full
            if ($existingHash -cne $PkgSha256) {
                $conflicts++
                $Failures.Add("IMMUTABLE: $LibraryId $Version already published with sha256 $existingHash (archive '$leaf'), candidate is $PkgSha256")
            }
        }
    }

    if ($PubIndex) {
        $rows = @(Read-PublishedIndex -Path $PubIndex)
        foreach ($row in $rows) {
            $idEq = if ($isNuget) { $row.libraryId -ieq $LibraryId } else { $row.libraryId -ceq $LibraryId }
            if (-not ($idEq -and (Test-SameVersion $row.version $Version))) { continue }
            $matched++
            if ($row.sha256 -cne $PkgSha256) {
                $conflicts++
                $Failures.Add("IMMUTABLE: $LibraryId $Version already published with sha256 $($row.sha256) (published index), candidate is $PkgSha256")
            }
        }
    }

    if ($conflicts -gt 0) { return 'conflict' }
    if ($matched -gt 0) { return 'same-hash' }
    return 'new-version'
}

function Read-RegistryContracts([string]$RegistryPath) {
    $map = @{}
    $section = ''
    $headers = @()
    $raw = Get-SzaFileDoText -Path $RegistryPath -PreserveEol
    foreach ($line in ($raw -split "`r?`n")) {
        if ($line -match '^##\s+(?:\d+\.\s*)?(.+)$') {
            $section = $Matches[1].Trim()
            $headers = @()
            continue
        }
        if ($section -notmatch '^Contracts') { continue }
        if ($line -notmatch '^\s*\|') { continue }
        $cells = @($line.Trim().Trim('|') -split '(?<!\\)\|' | ForEach-Object { $_.Trim() })
        if ($cells.Count -gt 0 -and $cells[0] -match '^:?-{3,}:?$') { continue }
        if ($headers.Count -eq 0 -or ($cells -contains 'Id' -and $cells -contains 'Folder')) {
            $headers = @($cells | ForEach-Object { ($_ -replace '[*`]', '').Trim() })
            continue
        }
        $values = @{}
        for ($i = 0; $i -lt $headers.Count; $i++) {
            $values[$headers[$i]] = if ($i -lt $cells.Count) { $cells[$i] } else { '' }
        }
        $id = if ($values.ContainsKey('Id')) { ([string]$values['Id']).Trim('`', ' ') } else { '' }
        if ($id -notmatch '^[A-Z][A-Z0-9-]*$') { continue }
        $folderCell = if ($values.ContainsKey('Folder')) { [string]$values['Folder'] } else { '' }
        $folderTarget = if ($folderCell -match '\]\(([^)#]+)(?:#[^)]*)?\)') { $Matches[1] } else { $folderCell.Trim('`', ' ') }
        $artifactsCell = if ($values.ContainsKey('Conformance artifacts')) { [string]$values['Conformance artifacts'] } else { '' }
        $versionCell = if ($values.ContainsKey('Version')) { ([string]$values['Version']).Trim() } else { '' }
        $map[$id] = [pscustomobject]@{
            id            = $id
            docTarget     = $folderTarget
            version       = $versionCell
            artifactsCell = $artifactsCell
        }
    }
    return $map
}

# Outside a vectors/conformance folder a file counts only when it says it is a vector file: by its name, or by
# naming this contract and stating a pass rule. A file that names another contract never counts.
function Test-SelfDescribedVector([string]$Path, [string]$ContractId) {
    $leaf = [IO.Path]::GetFileName($Path)
    if ([IO.Path]::GetExtension($leaf) -ine '.json') { return $false }
    $doc = $null
    try { $doc = Get-SzaFileDoText -Path $Path -PreserveEol | ConvertFrom-Json -Depth 100 -DateKind String } catch { $doc = $null }
    $named = if ((Test-HasProp $doc 'contract') -and $doc.contract -is [string]) { [string]$doc.contract } else { '' }
    if ($named -and $named -cne $ContractId) { return $false }
    if ($leaf -imatch '^(?:.+-)?vectors\.json$') { return $true }
    return ($named -ne '') -and (Test-HasProp $doc 'check')
}

function Get-CatalogVectorPaths {
    param(
        [string]$ContractId,
        [string]$MetaDir,
        [string]$DomainDir,
        [string]$ArtifactsField,
        [string]$ArtifactsCell
    )
    $candidates = [Collections.Generic.List[string]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new($script:PathComparer)

    $addCandidate = {
        param([string]$BaseDir, [string]$RelPath)
        $clean = $RelPath.Trim().Trim('`', '"', "'").TrimEnd(',', ';', '.')
        if (-not $clean) { return }
        if ($clean -match '^https?://') { return }
        if ($clean -match '(?:^|/)proposed-vectors(?:/|$)') { return }
        $inVectorFolder = $clean -match '(?:^|/)(vectors|conformance)(?:/|$)'
        # The field is prose: outside a vector folder only a path-shaped token is looked at.
        if (-not $inVectorFolder -and ($clean -notmatch '/|\.json$' -or $clean -notmatch '[A-Za-z0-9]' -or $clean -match '[*?<>|"]')) { return }
        try {
            $full = [IO.Path]::GetFullPath((Join-Path $BaseDir ($clean.Replace('/', [IO.Path]::DirectorySeparatorChar))))
        } catch { return }
        if (-not $seen.Add($full)) { return }
        if (-not $inVectorFolder) {
            if (Test-SzaFileDoPath -Path $full -PathType Leaf) {
                if (Test-SelfDescribedVector $full $ContractId) { $candidates.Add($full) }
            } elseif (Test-SzaFileDoPath -Path $full -PathType Container) {
                foreach ($file in @(Get-SzaFileDoChildFiles -Path $full -Filter '*.json' -Recurse)) {
                    $rel = $file.FullName.Substring($full.Length).Replace('\', '/').TrimStart('/')
                    if ($rel -match '(?:^|/)proposed-vectors/') { continue }
                    if ($rel -match '(?:^|/)(vectors|conformance)/' -or (Test-SelfDescribedVector $file.FullName $ContractId)) {
                        $candidates.Add($full)
                        break
                    }
                }
            }
        } elseif ($clean.EndsWith('/')) {
            if (Test-SzaFileDoPath -Path $full -PathType Container) {
                $files = @(Get-SzaFileDoChildFiles -Path $full -Filter '*' -Recurse |
                    Where-Object { [IO.Path]::GetFileName($_.FullName) -notin 'PROVENANCE.txt', 'README.md' })
                if ($files.Count -gt 0) { $candidates.Add($full) }
            }
        } elseif (Test-SzaFileDoPath -Path $full -PathType Leaf) {
            $bn = [IO.Path]::GetFileName($full)
            if ($bn -notin 'PROVENANCE.txt', 'README.md') {
                $candidates.Add($full)
            }
        } elseif (Test-SzaFileDoPath -Path $full -PathType Container) {
            $files = @(Get-SzaFileDoChildFiles -Path $full -Filter '*' -Recurse |
                Where-Object { [IO.Path]::GetFileName($_.FullName) -notin 'PROVENANCE.txt', 'README.md' })
            if ($files.Count -gt 0) {
                $candidates.Add($full)
            }
        }
    }

    if ($ArtifactsField -and $ArtifactsField -notmatch '^none\b') {
        foreach ($tok in [regex]::Split($ArtifactsField, '[,;\s]+')) {
            if ($tok) { & $addCandidate $DomainDir $tok }
        }
    }
    if ($ArtifactsCell) {
        foreach ($m in [regex]::Matches($ArtifactsCell, '\]\(([^)#]+)(?:#[^)]*)?\)')) {
            & $addCandidate $MetaDir $m.Groups[1].Value
        }
        foreach ($m in [regex]::Matches($ArtifactsCell, '`([^`]+)`')) {
            & $addCandidate $DomainDir $m.Groups[1].Value
        }
    }
    return $candidates.ToArray()
}

function Read-ContractHeaderBlock([string]$DocPath, [string]$ContractId) {
    if (-not (Test-SzaFileDoPath -Path $DocPath -PathType Leaf)) { return $null }
    $text = Get-SzaFileDoText -Path $DocPath -PreserveEol
    foreach ($block in [regex]::Matches($text, '(?ms)^```contract\r?\n(.*?)^```')) {
        $kv = @{}
        foreach ($row in ($block.Groups[1].Value -split "`r?`n")) {
            if ($row -match '^\s*([a-z]+)\s*:\s*(.+?)\s*$') { $kv[$Matches[1]] = $Matches[2] }
        }
        if ($kv.ContainsKey('id') -and $kv['id'] -ceq $ContractId) {
            return [pscustomobject]@{
                version   = if ($kv.ContainsKey('version')) { [string]$kv['version'] } else { '' }
                artifacts = if ($kv.ContainsKey('artifacts')) { [string]$kv['artifacts'] } else { '' }
            }
        }
    }
    return $null
}

function Read-VectorResults([string]$Path) {
    $raw = Get-SzaFileDoText -Path $Path -PreserveEol
    $doc = $raw | ConvertFrom-Json -Depth 10 -DateKind String
    if ($doc -isnot [pscustomobject]) { throw 'vector results must be a JSON object' }
    if (-not (Test-HasProp $doc 'schemaVersion') -or -not (Test-IsJsonInt $doc.schemaVersion) -or ([long]$doc.schemaVersion -ne 1L)) {
        throw "vector results 'schemaVersion' must be integer 1"
    }
    if (-not (Test-HasProp $doc 'results') -or -not (Test-IsJsonArray $doc.results)) {
        throw "vector results 'results' must be a JSON array"
    }
    $out = [Collections.Generic.List[object]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $i = 0
    foreach ($r in $doc.results) {
        if ($r -isnot [pscustomobject]) { throw "vector results[$i] must be an object" }
        foreach ($req in 'id', 'version') {
            if (-not (Test-HasProp $r $req) -or $r.$req -isnot [string] -or [string]::IsNullOrWhiteSpace($r.$req)) {
                throw "vector results[$i] missing non-empty string '$req'"
            }
        }
        foreach ($reqInt in 'ran', 'failed') {
            if (-not (Test-HasProp $r $reqInt) -or -not (Test-IsJsonInt $r.$reqInt) -or ([long]$r.$reqInt -lt 0L)) {
                throw "vector results[$i].$reqInt must be a non-negative integer"
            }
        }
        $skipped = 0L
        if ((Test-HasProp $r 'skipped') -and $null -ne $r.skipped) {
            if (-not (Test-IsJsonInt $r.skipped) -or ([long]$r.skipped -lt 0L)) {
                throw "vector results[$i].skipped must be a non-negative integer"
            }
            $skipped = [long]$r.skipped
        }
        $key = "$($r.id)@$($r.version)"
        if (-not $seen.Add($key)) {
            throw "duplicate vector result entry for '$key'"
        }
        $out.Add([pscustomobject]@{
            id      = [string]$r.id
            version = [string]$r.version
            ran     = [long]$r.ran
            failed  = [long]$r.failed
            skipped = $skipped
        })
        $i++
    }
    return $out.ToArray()
}

# --- Argument validation ---
if (-not $PackagePath) { Write-GateError 'missing required parameter -PackagePath' }
if (-not (Test-SzaFileDoPath -Path $PackagePath -PathType Leaf)) { Write-GateError "package file not found: $PackagePath" }
$pkgFull = Get-FullPath $PackagePath
$pkgExt = [IO.Path]::GetExtension($pkgFull)
if ($pkgExt.ToLowerInvariant() -notin '.nupkg', '.jar', '.aar') {
    Write-GateError "unsupported package extension '$pkgExt' (expected .nupkg, .jar, or .aar)"
}

if (-not $PublishedDir -and -not $PublishedIndex) {
    Write-GateError 'pass -PublishedDir <dir> and/or -PublishedIndex <file> to check version immutability'
}
$pubDirFull = ''
if ($PublishedDir) {
    if (-not (Test-SzaFileDoPath -Path $PublishedDir -PathType Container)) { Write-GateError "published directory not found: $PublishedDir" }
    $pubDirFull = Get-FullPath $PublishedDir
}
$pubIndexFull = ''
if ($PublishedIndex) {
    if (-not (Test-SzaFileDoPath -Path $PublishedIndex -PathType Leaf)) { Write-GateError "published index not found: $PublishedIndex" }
    $pubIndexFull = Get-FullPath $PublishedIndex
}
$vectorResultsPath = ''
$vectorRows = @()
if ($VectorResults) {
    if (-not (Test-SzaFileDoPath -Path $VectorResults -PathType Leaf)) { Write-GateError "vector results file not found: $VectorResults" }
    $vectorResultsPath = Get-FullPath $VectorResults
    try {
        $vectorRows = @(Read-VectorResults -Path $vectorResultsPath)
    } catch {
        Write-GateError "invalid vector results '$VectorResults': $($_.Exception.Message)"
    }
}

$failures = [Collections.Generic.List[string]]::new()
$noVectors = [Collections.Generic.List[object]]::new()
$vectorsPassed = [Collections.Generic.List[object]]::new()
$pkgSha256 = ''
$immutability = 'not-checked'
$manifest = $null

# --- 1. Package manifest (L1) ---
try {
    $archiveEntries = @(Get-SzaFileDoZipEntry -Path $pkgFull)
} catch {
    Write-GateError "cannot open package archive '$PackagePath': $($_.Exception.Message)"
}

$mfRead = Read-ManifestFromArchive -ArchivePath $pkgFull -Extension $pkgExt -Entries $archiveEntries
if (-not $mfRead.Ok) {
    $failures.Add("MANIFEST: $($mfRead.Error)")
} else {
    $manifest = Test-LibraryManifest -Obj $mfRead.Object -Extension $pkgExt `
        -ExpLibId $ExpectedLibraryId -ExpVersion $ExpectedVersion -ExpCommit $ExpectedSourceCommit `
        -Failures $failures
    if ($mfRead.Format -eq 'per-module' -and $manifest -and $manifest.libraryId) {
        $expectedPerMod = Get-ExpectedPerModuleManifestPath $manifest.libraryId
        if ($null -eq $expectedPerMod) {
            $failures.Add("MANIFEST: per-module manifest requires Maven 'group:artifact' libraryId (got '$($manifest.libraryId)')")
        } elseif ($mfRead.EntryPath -cne $expectedPerMod) {
            $failures.Add("MANIFEST: per-module manifest path '$($mfRead.EntryPath)' does not match libraryId '$($manifest.libraryId)' (expected '$expectedPerMod')")
        }
    }
    if ($manifest -and $pkgExt.Equals('.nupkg', [StringComparison]::OrdinalIgnoreCase)) {
        Test-NuspecParity -ArchivePath $pkgFull -Entries $archiveEntries `
            -LibraryId $manifest.libraryId -Version $manifest.version -Failures $failures
    }
}
if ($pkgExt.Equals('.aar', [StringComparison]::OrdinalIgnoreCase)) {
    Test-AarClassesJarClean -ArchivePath $pkgFull -Entries $archiveEntries -Failures $failures
}

# --- 2. Version immutability (L2) ---
if ($manifest -and $manifest.libraryId -and $manifest.version) {
    $pkgSha256 = Get-SzaFileDoSha256 -Path $pkgFull
    try {
        $immutability = Test-VersionImmutability -PkgFullPath $pkgFull -PkgSha256 $pkgSha256 `
            -Extension $pkgExt -LibraryId $manifest.libraryId -Version $manifest.version `
            -PubDir $pubDirFull -PubIndex $pubIndexFull -Failures $failures
    } catch {
        Write-GateError "immutability check failed: $($_.Exception.Message)"
    }
}

# --- 3. Catalog contract vectors (L3) ---
foreach ($vr in $vectorRows) {
    if ($vr.failed -gt 0) {
        $failures.Add("VECTORS: $($vr.id) $($vr.version) reported $($vr.failed) failed vector(s)")
    }
    if ($vr.skipped -gt 0) {
        $failures.Add("VECTORS: $($vr.id) $($vr.version) reported $($vr.skipped) skipped vector(s)")
    }
}

$declaredContracts = @(if ($manifest) { $manifest.contracts })
if ($declaredContracts.Count -gt 0) {
    $catRaw = if ($CatalogRoot) { $CatalogRoot } else { [string]$env:SZA_CONTRACTS_ROOT }
    if (-not $catRaw) {
        Write-GateError 'contracts list is non-empty; set SZA_CONTRACTS_ROOT or pass -CatalogRoot'
    }
    if (-not (Test-SzaFileDoPath -Path $catRaw -PathType Container)) {
        Write-GateError "catalog root not found: $catRaw"
    }
    $catFull = Get-FullPath $catRaw
    $metaDir = Join-Path $catFull '_meta'
    $regPath = Join-Path $metaDir 'REGISTRY.md'
    if (-not (Test-SzaFileDoPath -Path $regPath -PathType Leaf)) {
        Write-GateError "catalog registry not found: $regPath"
    }
    $regContracts = Read-RegistryContracts -RegistryPath $regPath

    $vectorMap = @{}
    $vectorById = @{}
    foreach ($vr in $vectorRows) {
        $vectorMap["$($vr.id)@$($vr.version)"] = $vr
        if (-not $vectorById.ContainsKey($vr.id)) { $vectorById[$vr.id] = [Collections.Generic.List[string]]::new() }
        $vectorById[$vr.id].Add($vr.version)
    }

    foreach ($c in $declaredContracts) {
        if (-not $regContracts.ContainsKey($c.id)) {
            $failures.Add("CONTRACT: unknown contract '$($c.id)' in catalog")
            continue
        }
        $regRow = $regContracts[$c.id]
        $docRel = $regRow.docTarget.Replace('/', [IO.Path]::DirectorySeparatorChar)
        $docPath = [IO.Path]::GetFullPath((Join-Path $metaDir $docRel))
        if (Test-SzaFileDoPath -Path $docPath -PathType Container) {
            $domainDir = $docPath
            $docPath = Join-Path $domainDir 'README.md'
        } else {
            $domainDir = Split-Path -Parent $docPath
        }
        $header = Read-ContractHeaderBlock -DocPath $docPath -ContractId $c.id
        $catVersion = if ($header -and $header.version) { $header.version } else { $regRow.version }
        if ($catVersion -and ($c.version -cne $catVersion)) {
            $failures.Add("CONTRACT: $($c.id) declared version '$($c.version)' does not match catalog version '$catVersion'")
            continue
        }
        $artField = if ($header) { $header.artifacts } else { '' }
        $vecPaths = @(Get-CatalogVectorPaths -ContractId $c.id -MetaDir $metaDir -DomainDir $domainDir -ArtifactsField $artField -ArtifactsCell $regRow.artifactsCell)
        if ($vecPaths.Count -eq 0) {
            $noVectors.Add([pscustomobject]@{ id = $c.id; version = $c.version; reason = 'no published catalog vectors' })
            continue
        }
        $vKey = "$($c.id)@$($c.version)"
        if (-not $vectorMap.ContainsKey($vKey)) {
            if ($vectorById.ContainsKey($c.id)) {
                $others = $vectorById[$c.id] -join ', '
                $failures.Add("VECTORS: no vector run for $($c.id) $($c.version) (results contain version(s): $others)")
            } else {
                $failures.Add("VECTORS: catalog vectors exist for $($c.id) $($c.version), but no vector run was reported")
            }
            continue
        }
        $vr = $vectorMap[$vKey]
        if ($vr.ran -lt 1) {
            $failures.Add("VECTORS: $($c.id) $($c.version) reported 0 vectors run")
            continue
        }
        if ($vr.failed -eq 0 -and $vr.skipped -eq 0) {
            $vectorsPassed.Add([pscustomobject]@{ id = $c.id; version = $c.version; ran = $vr.ran })
        }
    }
}

$verdict = if ($failures.Count -eq 0) { 'pass' } else { 'fail' }
$report = [ordered]@{
    verdict          = $verdict
    libraryId        = if ($manifest) { $manifest.libraryId } else { '' }
    version          = if ($manifest) { $manifest.version } else { '' }
    sourceCommit     = if ($manifest) { $manifest.sourceCommit } else { '' }
    packagePath      = $pkgFull
    packageSha256    = $pkgSha256
    manifestPath     = if ($mfRead.Ok) { $mfRead.EntryPath } else { '' }
    manifestFormat   = if ($mfRead.Ok) { $mfRead.Format } else { '' }
    immutability     = $immutability
    contractsChecked = $declaredContracts.Count
    vectorsPassed    = $vectorsPassed.ToArray()
    noVectors        = $noVectors.ToArray()
    failures         = $failures.ToArray()
}

if ($Json) {
    $report | ConvertTo-Json -Depth 10 | Write-Output
} else {
    if ($mfRead.Ok -and $mfRead.Format -eq 'legacy') {
        Write-Host "LEGACY      manifest '$($mfRead.EntryPath)' uses LIBRARY-PACKAGE 0.1 shared path (prefer META-INF/sza-library/<group>_<artifact>.json)" -ForegroundColor Yellow
    }
    foreach ($vp in $vectorsPassed) {
        Write-Host "OK          VECTORS $($vp.id) $($vp.version) ($($vp.ran) ran, 0 failed)"
    }
    foreach ($nv in $noVectors) {
        Write-Host "NO_VECTORS  $($nv.id) $($nv.version) - $($nv.reason) (not counted as passed)" -ForegroundColor Yellow
    }
    foreach ($f in $failures) {
        Write-Host "FAIL        $f" -ForegroundColor Red
    }
    if ($declaredContracts.Count -eq 0 -and $failures.Count -eq 0) {
        Write-Host 'OK          CONTRACTS none declared (library carries its own vectors)'
    }
    if ($verdict -eq 'pass') {
        Write-Host "pack-gate: PASS - $($report.libraryId) $($report.version) ($immutability, contracts=$($declaredContracts.Count), vectorsPassed=$($vectorsPassed.Count), noVectors=$($noVectors.Count))" -ForegroundColor Green
    } else {
        Write-Host "pack-gate: FAIL - $($failures.Count) failure(s)" -ForegroundColor Red
    }
}

if ($verdict -eq 'pass') { exit 0 }
exit 1
