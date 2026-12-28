#requires -Version 7.0
<#
.SYNOPSIS
    Read-only portfolio version-lag report for shared libraries (NuGet Sza.* and Maven com.sza.*).

.DESCRIPTION
    Compares each program's pinned shared-library version from the dependency ledger (catalog.json,
    contract DEPENDENCY-LIBRARY schema "1") against the newest published release of that library.
    Provides evidence for the "no shipped caller" condition of rules/SHARED_LIBRARIES.md section 6.

    Published releases are discovered from -PublishedIndex (JSON array, { "packages": [...] }, or
    JSONL with { libraryId, version, sha256? } records) and/or -PublishedDir (recursively scanning
    .nupkg, .jar, and .aar archives; reads sza-library.json (.nupkg root), per-module
    META-INF/sza-library/<group>_<artifact>.json (.jar/.aar, verifying single manifest and
    libraryId filename parity), or legacy META-INF/sza-library.json per LIBRARY-PACKAGE 0.2,
    falling back to root *.nuspec for pre-manifest .nupkg archives). Pre-manifest
    .jar/.aar archives without a groupId are reported as warnings instead of guessed.

    When no explicit published source carries a library, the report falls back to the highest
    comparable version observed in the ledger and labels latestSource as "ledger-max" so it is
    never confused with an authoritative published release list.

    Versions are compared numerically segment by segment (so NuGet's leading-zero stripping such
    as 26.1227.0942 -> 26.1227.942 matches, and date-time YY.MMDD.HHmm sorts above legacy 0.x).

.PARAMETER LibraryRoot
    Dependency-library folder holding catalog.json (and optional projects/*.json). Defaults to
    dependency-library under SZA_CONTRACTS_ROOT, else the shared catalog root via _lib.ps1.

.PARAMETER PublishedIndex
    One or more JSON/JSONL files holding published { libraryId, version, sha256? } records.

.PARAMETER PublishedDir
    One or more directories holding published .nupkg, .jar, or .aar archives.

.PARAMETER Library
    Filter to libraries whose componentId or libraryId matches (case-insensitive exact or substring).

.PARAMETER Project
    Filter consumer rows to one projectKey (case-insensitive exact match).

.PARAMETER OlderThan
    Optional target version for "no shipped caller" checks. Marks comparable usages strictly older
    than this version and counts runtime vs non-runtime callers below it.

.PARAMETER NugetPrefix
    NuGet package id prefix selecting shared libraries (case-insensitive). Default: "Sza.".

.PARAMETER MavenPrefix
    Maven coordinate prefix selecting shared libraries (case-sensitive; when ending in ".", also
    matches "<base>:"). Default: "com.sza.".

.PARAMETER LagOnly
    Show only consumer rows whose status is not "current" (and libraries carrying such rows).

.PARAMETER Json
    Emit a single JSON object to stdout instead of plain-text tables.

.PARAMETER Help
    Print this help text and exit 0.

Exit codes:
  0  report ran cleanly (lagging rows and zero matches are valid outcomes)
  2  bad arguments or missing/unreadable catalog or published source
#>
[CmdletBinding()]
param(
    [string]$LibraryRoot = '',
    [string[]]$PublishedIndex = @(),
    [string[]]$PublishedDir = @(),
    [string]$Library = '',
    [string]$Project = '',
    [string]$OlderThan = '',
    [string]$NugetPrefix = 'Sza.',
    [string]$MavenPrefix = 'com.sza.',
    [switch]$LagOnly,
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
. (Join-Path $PSScriptRoot '../dependencies/_lib.ps1')

function Write-LagError([string]$Message) {
    if ($Json) {
        [ordered]@{ verdict = 'error'; error = $Message } | ConvertTo-Json -Depth 5 | Write-Output
    } else {
        Write-Host "version-lag: COULD NOT RUN - $Message" -ForegroundColor Red
    }
    exit 2
}

function Get-FullPath([string]$Path) {
    if ([IO.Path]::IsPathRooted($Path)) { return [IO.Path]::GetFullPath($Path) }
    return [IO.Path]::GetFullPath((Join-Path $PWD.ProviderPath $Path))
}

function Test-IsJsonArray($Value) {
    if ($null -eq $Value) { return $false }
    if ($Value -is [string] -or $Value -is [Collections.IDictionary]) { return $false }
    $base = $Value.PSObject.BaseObject
    if ($base -is [System.Array]) { return $true }
    return ($base -is [Collections.IEnumerable]) -and ($base -isnot [Management.Automation.PSCustomObject])
}

function ConvertFrom-LibVersion([string]$Version) {
    $raw = if ($null -eq $Version) { '' } else { $Version.Trim() }
    if (-not $raw) {
        return [pscustomobject]@{ Kind = 'empty'; Raw = ''; Key = ''; Core = @(); Pre = @() }
    }
    $m = [regex]::Match($raw, '^(?<core>\d+(?:\.\d+)*)(?:-(?<pre>[0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$')
    if (-not $m.Success) {
        return [pscustomobject]@{ Kind = 'uncomparable'; Raw = $raw; Key = ''; Core = @(); Pre = @() }
    }
    $coreList = [Collections.Generic.List[bigint]]::new()
    foreach ($seg in $m.Groups['core'].Value.Split('.')) {
        $coreList.Add([bigint]::Parse($seg, [Globalization.CultureInfo]::InvariantCulture))
    }
    $normCore = @($coreList | ForEach-Object { $_.ToString([Globalization.CultureInfo]::InvariantCulture) })
    $trimEnd = $normCore.Count
    while ($trimEnd -gt 1 -and $normCore[$trimEnd - 1] -eq '0') { $trimEnd-- }
    $coreKey = ($normCore[0..($trimEnd - 1)] -join '.')
    $preParts = @()
    $preKey = ''
    if ($m.Groups['pre'].Success) {
        $preParts = @($m.Groups['pre'].Value.Split('.'))
        $normPre = @($preParts | ForEach-Object {
            if ($_ -cmatch '^\d+$') { [bigint]::Parse($_, [Globalization.CultureInfo]::InvariantCulture).ToString([Globalization.CultureInfo]::InvariantCulture) }
            else { $_ }
        })
        $preKey = '-' + ($normPre -join '.')
    }
    return [pscustomobject]@{
        Kind = 'ok'
        Raw  = $raw
        Key  = $coreKey + $preKey
        Core = $coreList.ToArray()
        Pre  = $preParts
    }
}

function Compare-LibVersion($Left, $Right) {
    $max = [Math]::Max($Left.Core.Count, $Right.Core.Count)
    for ($i = 0; $i -lt $max; $i++) {
        $a = if ($i -lt $Left.Core.Count) { $Left.Core[$i] } else { [bigint]::Zero }
        $b = if ($i -lt $Right.Core.Count) { $Right.Core[$i] } else { [bigint]::Zero }
        $cmp = $a.CompareTo($b)
        if ($cmp -ne 0) { return $cmp }
    }
    $lHasPre = $Left.Pre.Count -gt 0
    $rHasPre = $Right.Pre.Count -gt 0
    if (-not $lHasPre -and -not $rHasPre) { return 0 }
    if ($lHasPre -and -not $rHasPre) { return -1 }
    if (-not $lHasPre -and $rHasPre) { return 1 }
    $pMax = [Math]::Max($Left.Pre.Count, $Right.Pre.Count)
    for ($i = 0; $i -lt $pMax; $i++) {
        if ($i -ge $Left.Pre.Count) { return -1 }
        if ($i -ge $Right.Pre.Count) { return 1 }
        $lp = [string]$Left.Pre[$i]
        $rp = [string]$Right.Pre[$i]
        $lNum = $lp -cmatch '^\d+$'
        $rNum = $rp -cmatch '^\d+$'
        if ($lNum -and $rNum) {
            $cmp = ([bigint]::Parse($lp, [Globalization.CultureInfo]::InvariantCulture)).CompareTo([bigint]::Parse($rp, [Globalization.CultureInfo]::InvariantCulture))
            if ($cmp -ne 0) { return $cmp }
        } elseif ($lNum) {
            return -1
        } elseif ($rNum) {
            return 1
        } else {
            $cmp = [string]::CompareOrdinal($lp, $rp)
            if ($cmp -ne 0) { return $cmp }
        }
    }
    return 0
}

function Test-SharedLibraryMatch([string]$Ecosystem, [string]$LibraryId) {
    if (-not $Ecosystem -or -not $LibraryId) { return $false }
    if ($Ecosystem -ceq 'nuget') {
        return $NugetPrefix -and $LibraryId.StartsWith($NugetPrefix, [StringComparison]::OrdinalIgnoreCase)
    }
    if ($Ecosystem -ceq 'gradle') {
        if (-not $MavenPrefix) { return $false }
        if ($LibraryId.StartsWith($MavenPrefix, [StringComparison]::Ordinal)) { return $true }
        if ($MavenPrefix.EndsWith('.')) {
            $colonPrefix = $MavenPrefix.TrimEnd('.') + ':'
            return $LibraryId.StartsWith($colonPrefix, [StringComparison]::Ordinal)
        }
    }
    return $false
}

function Get-LibraryMergeKey([string]$Ecosystem, [string]$LibraryId) {
    if ($Ecosystem -ceq 'nuget') { return "nuget:$($LibraryId.ToLowerInvariant())" }
    return "$Ecosystem`:$LibraryId"
}

function Get-OrCreateLibraryRecord {
    param(
        [hashtable]$Map,
        [string]$Ecosystem,
        [string]$LibraryId
    )
    $key = Get-LibraryMergeKey -Ecosystem $Ecosystem -LibraryId $LibraryId
    if (-not $Map.ContainsKey($key)) {
        $Map[$key] = [ordered]@{
            componentId    = "$Ecosystem`:$LibraryId"
            ecosystem      = $Ecosystem
            libraryId      = $LibraryId
            unused         = $false
            verdict        = ''
            usages         = [Collections.Generic.List[object]]::new()
            pubVersions    = @{}
            pubFromIndex   = $false
            pubFromDir     = $false
        }
    }
    return $Map[$key]
}

function Add-PublishedVersion {
    param(
        [hashtable]$Map,
        [string]$LibraryId,
        [string]$Version,
        [string]$Source,
        [Collections.Generic.List[string]]$Warnings
    )
    $eco = if ($LibraryId.Contains(':')) { 'gradle' } else { 'nuget' }
    if (-not (Test-SharedLibraryMatch -Ecosystem $eco -LibraryId $LibraryId)) { return }
    $parsed = ConvertFrom-LibVersion -Version $Version
    if ($parsed.Kind -ne 'ok') {
        $Warnings.Add("Published version '$Version' for '$LibraryId' ($Source) is not comparable and was skipped")
        return
    }
    $rec = Get-OrCreateLibraryRecord -Map $Map -Ecosystem $eco -LibraryId $LibraryId
    if ($Source -eq 'index') { $rec.pubFromIndex = $true }
    elseif ($Source -eq 'dir') { $rec.pubFromDir = $true }
    if (-not $rec.pubVersions.ContainsKey($parsed.Key)) {
        $rec.pubVersions[$parsed.Key] = $parsed
    } elseif ($parsed.Raw.Length -gt $rec.pubVersions[$parsed.Key].Raw.Length) {
        # Prefer the zero-padded spelling (26.1227.0942 over NuGet's 26.1227.942) for display.
        $rec.pubVersions[$parsed.Key] = $parsed
    }
}

function Read-PublishedIndexFile([string]$Path) {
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
            if ($item -isnot [pscustomobject]) { throw "line $lineNo must be a JSON object" }
            $records.Add($item)
        }
    } else {
        $doc = ConvertFrom-Json -InputObject $raw -Depth 10 -DateKind String -NoEnumerate
        if (Test-IsJsonArray $doc) {
            foreach ($item in $doc) { $records.Add($item) }
        } elseif ($doc -is [pscustomobject] -and (Test-DlHas $doc 'packages') -and (Test-IsJsonArray $doc.packages)) {
            foreach ($item in $doc.packages) { $records.Add($item) }
        } else {
            throw 'must be a JSON array, { "packages": [...] }, or a .jsonl file'
        }
    }
    $out = [Collections.Generic.List[object]]::new()
    $i = 0
    foreach ($rec in $records) {
        if ($rec -isnot [pscustomobject]) { throw "entry[$i] must be an object" }
        foreach ($req in 'libraryId', 'version') {
            if (-not (Test-DlHas $rec $req) -or $rec.$req -isnot [string] -or [string]::IsNullOrWhiteSpace($rec.$req)) {
                throw "entry[$i] missing non-empty string '$req'"
            }
        }
        $out.Add([pscustomobject]@{
            libraryId = ([string]$rec.libraryId).Trim()
            version   = ([string]$rec.version).Trim()
        })
        $i++
    }
    return $out.ToArray()
}

function Read-ArchivePackageIdentity([string]$ArchivePath) {
    $ext = [IO.Path]::GetExtension($ArchivePath).ToLowerInvariant()
    $entries = @(Get-SzaFileDoZipEntry -Path $ArchivePath)
    if ($ext -eq '.nupkg') {
        $mfHits = @($entries | Where-Object { ([string]$_.Name).Replace('\', '/') -ceq 'sza-library.json' })
        if ($mfHits.Count -eq 1) {
            $text = Get-SzaFileDoZipEntryText -Path $ArchivePath -Entry $mfHits[0].Name -Listed $entries
            if ($null -ne $text) {
                $obj = $text | ConvertFrom-Json -Depth 10 -DateKind String
                if ($obj -is [pscustomobject] -and (Test-DlHas $obj 'libraryId') -and (Test-DlHas $obj 'version') -and
                    $obj.libraryId -is [string] -and $obj.version -is [string] -and
                    -not [string]::IsNullOrWhiteSpace($obj.libraryId) -and -not [string]::IsNullOrWhiteSpace($obj.version)) {
                    return [pscustomobject]@{ Ok = $true; LibraryId = ([string]$obj.libraryId).Trim(); Version = ([string]$obj.version).Trim(); Reason = '' }
                }
            }
        }
        $nuspecs = @($entries | Where-Object { ([string]$_.Name).Replace('\', '/') -match '^[^/]+\.nuspec$' })
        if ($nuspecs.Count -eq 1) {
            $xmlText = Get-SzaFileDoZipEntryText -Path $ArchivePath -Entry $nuspecs[0].Name -Listed $entries
            if ($null -ne $xmlText) {
                [xml]$doc = $xmlText
                $idNode = $doc.SelectSingleNode("/*[local-name()='package']/*[local-name()='metadata']/*[local-name()='id']")
                $verNode = $doc.SelectSingleNode("/*[local-name()='package']/*[local-name()='metadata']/*[local-name()='version']")
                $nsId = if ($idNode) { $idNode.InnerText.Trim() } else { '' }
                $nsVer = if ($verNode) { $verNode.InnerText.Trim() } else { '' }
                if ($nsId -and $nsVer) {
                    return [pscustomobject]@{ Ok = $true; LibraryId = $nsId; Version = $nsVer; Reason = '' }
                }
            }
        }
        return [pscustomobject]@{ Ok = $false; LibraryId = ''; Version = ''; Reason = 'missing sza-library.json and usable .nuspec' }
    }

    $perModuleHits = @($entries | Where-Object { ([string]$_.Name).Replace('\', '/') -cmatch '^META-INF/sza-library/[^/]+\.json$' })
    $legacyHits = @($entries | Where-Object { ([string]$_.Name).Replace('\', '/') -ceq 'META-INF/sza-library.json' })
    if (($perModuleHits.Count + $legacyHits.Count) -gt 1) {
        return [pscustomobject]@{ Ok = $false; LibraryId = ''; Version = ''; Reason = 'multiple library manifests in archive (ambiguous identity)' }
    }
    if ($perModuleHits.Count -eq 1) {
        $normPath = ([string]$perModuleHits[0].Name).Replace('\', '/')
        $text = Get-SzaFileDoZipEntryText -Path $ArchivePath -Entry $perModuleHits[0].Name -Listed $entries
        if ($null -eq $text) {
            return [pscustomobject]@{ Ok = $false; LibraryId = ''; Version = ''; Reason = "could not read manifest '$normPath'" }
        }
        $obj = $text | ConvertFrom-Json -Depth 10 -DateKind String
        if (-not ($obj -is [pscustomobject] -and (Test-DlHas $obj 'libraryId') -and (Test-DlHas $obj 'version') -and
            $obj.libraryId -is [string] -and $obj.version -is [string] -and
            -not [string]::IsNullOrWhiteSpace($obj.libraryId) -and -not [string]::IsNullOrWhiteSpace($obj.version))) {
            return [pscustomobject]@{ Ok = $false; LibraryId = ''; Version = ''; Reason = "invalid manifest '$normPath'" }
        }
        $libId = ([string]$obj.libraryId).Trim()
        $ver = ([string]$obj.version).Trim()
        if ($libId -cnotmatch '^([^/\\:\s]+):([^/\\:\s]+)$' -or $Matches[1] -in '.', '..' -or $Matches[2] -in '.', '..') {
            return [pscustomobject]@{ Ok = $false; LibraryId = ''; Version = ''; Reason = "invalid Maven libraryId '$libId' in '$normPath'" }
        }
        $expectedPath = "META-INF/sza-library/$($Matches[1])_$($Matches[2]).json"
        if ($normPath -cne $expectedPath) {
            return [pscustomobject]@{ Ok = $false; LibraryId = ''; Version = ''; Reason = "manifest path '$normPath' does not match libraryId '$libId' (expected '$expectedPath')" }
        }
        return [pscustomobject]@{ Ok = $true; LibraryId = $libId; Version = $ver; Reason = '' }
    }
    if ($legacyHits.Count -eq 1) {
        $text = Get-SzaFileDoZipEntryText -Path $ArchivePath -Entry $legacyHits[0].Name -Listed $entries
        if ($null -ne $text) {
            $obj = $text | ConvertFrom-Json -Depth 10 -DateKind String
            if ($obj -is [pscustomobject] -and (Test-DlHas $obj 'libraryId') -and (Test-DlHas $obj 'version') -and
                $obj.libraryId -is [string] -and $obj.version -is [string] -and
                -not [string]::IsNullOrWhiteSpace($obj.libraryId) -and -not [string]::IsNullOrWhiteSpace($obj.version)) {
                return [pscustomobject]@{ Ok = $true; LibraryId = ([string]$obj.libraryId).Trim(); Version = ([string]$obj.version).Trim(); Reason = '' }
            }
        }
    }
    return [pscustomobject]@{ Ok = $false; LibraryId = ''; Version = ''; Reason = 'missing META-INF/sza-library/<group>_<artifact>.json or legacy META-INF/sza-library.json (groupId unknown)' }
}

function Read-ProjectDirectMap {
    param(
        [string]$LibRoot,
        [string]$ProjectKey,
        [hashtable]$Cache,
        [Collections.Generic.List[string]]$Warnings
    )
    if ($Cache.ContainsKey($ProjectKey)) { return $Cache[$ProjectKey] }
    $map = @{}
    $projPath = Join-Path (Join-Path $LibRoot 'projects') "$ProjectKey.json"
    if (Test-SzaFileDoPath -Path $projPath -PathType Leaf) {
        try {
            $projObj = Read-DlJson $projPath
            if (Test-DlHas $projObj 'usages') {
                foreach ($u in @($projObj.usages)) {
                    if (-not (Test-DlHas $u 'componentId') -or -not (Test-DlHas $u 'directOrTransitive')) { continue }
                    $uVer = if (Test-DlHas $u 'version') { [string]$u.version } else { '' }
                    $uScope = if (Test-DlHas $u 'scope') { [string]$u.scope } else { '' }
                    $k = "$([string]$u.componentId)|$uVer|$uScope"
                    if (-not $map.ContainsKey($k)) {
                        $map[$k] = [Collections.Generic.List[string]]::new()
                    }
                    $dot = [string]$u.directOrTransitive
                    if ($dot -and -not $map[$k].Contains($dot)) { $map[$k].Add($dot) }
                }
            }
        } catch {
            $Warnings.Add("Could not read project inventory '$ProjectKey.json' for directOrTransitive: $($_.Exception.Message)")
        }
    }
    $Cache[$ProjectKey] = $map
    return $map
}

function Test-LibraryFilter([string]$ComponentId, [string]$LibraryId) {
    if (-not $Library) { return $true }
    $q = $Library.Trim()
    if (-not $q) { return $true }
    return ($ComponentId -ieq $q) -or ($LibraryId -ieq $q) -or
        ($ComponentId.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0) -or
        ($LibraryId.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0)
}

# --- Validate arguments and load catalog ---
$LibraryRoot = Resolve-DlLibraryRoot $LibraryRoot
$catalogPath = Join-Path $LibraryRoot 'catalog.json'
if (-not (Test-SzaFileDoPath -Path $catalogPath -PathType Leaf)) {
    Write-LagError "catalog.json not found in $LibraryRoot (run merge-library.ps1)"
}
try {
    $catalog = Read-DlJson $catalogPath
} catch {
    Write-LagError "catalog.json unreadable: $($_.Exception.Message)"
}
if ($catalog -isnot [pscustomobject] -or -not (Test-DlHas $catalog 'schema') -or ([string]$catalog.schema -cne '1')) {
    Write-LagError "unsupported catalog schema (expected '1') in $catalogPath"
}
if (-not (Test-DlHas $catalog 'components')) {
    Write-LagError "catalog.json missing 'components' array in $catalogPath"
}

$targetParsed = $null
if ($OlderThan) {
    $targetParsed = ConvertFrom-LibVersion -Version $OlderThan
    if ($targetParsed.Kind -ne 'ok') {
        Write-LagError "-OlderThan '$OlderThan' is not a comparable version"
    }
}

$indexPaths = [Collections.Generic.List[string]]::new()
foreach ($p in @($PublishedIndex)) {
    if (-not $p) { continue }
    if (-not (Test-SzaFileDoPath -Path $p -PathType Leaf)) {
        Write-LagError "published index not found: $p"
    }
    $indexPaths.Add((Get-FullPath $p))
}
$dirPaths = [Collections.Generic.List[string]]::new()
foreach ($d in @($PublishedDir)) {
    if (-not $d) { continue }
    if (-not (Test-SzaFileDoPath -Path $d -PathType Container)) {
        Write-LagError "published directory not found: $d"
    }
    $dirPaths.Add((Get-FullPath $d))
}

$warnings = [Collections.Generic.List[string]]::new()
$libMap = @{}
$projectCache = @{}

# --- 1. Load ledger components ---
foreach ($c in @($catalog.components)) {
    if (-not (Test-DlHas $c 'componentId') -or $c.componentId -isnot [string]) { continue }
    $cid = [string]$c.componentId
    $colonIdx = $cid.IndexOf(':')
    if ($colonIdx -le 0) { continue }
    $eco = $cid.Substring(0, $colonIdx)
    $libId = $cid.Substring($colonIdx + 1)
    if (-not (Test-SharedLibraryMatch -Ecosystem $eco -LibraryId $libId)) { continue }

    $rec = Get-OrCreateLibraryRecord -Map $libMap -Ecosystem $eco -LibraryId $libId
    if ((Test-DlHas $c 'unused') -and $c.unused -eq $true) { $rec.unused = $true }
    if ((Test-DlHas $c 'research') -and (Test-DlHas $c.research 'research') -and (Test-DlHas $c.research.research 'verdict')) {
        $rec.verdict = [string]$c.research.research.verdict
    }
    if (Test-DlHas $c 'usedBy') {
        foreach ($ub in @($c.usedBy)) {
            if (-not (Test-DlHas $ub 'projectKey')) { continue }
            $pk = [string]$ub.projectKey
            $ver = if (Test-DlHas $ub 'version') { [string]$ub.version } else { '' }
            $scope = if (Test-DlHas $ub 'scope') { [string]$ub.scope } else { '' }
            $coupling = if (Test-DlHas $ub 'couplingLevel') { [string]$ub.couplingLevel } else { '' }
            $dMap = Read-ProjectDirectMap -LibRoot $LibraryRoot -ProjectKey $pk -Cache $projectCache -Warnings $warnings
            $dotKey = "$cid|$ver|$scope"
            $dotVal = if ($dMap.ContainsKey($dotKey)) { ($dMap[$dotKey] -join ',') } else { '' }
            $rec.usages.Add([pscustomobject]@{
                projectKey         = $pk
                pinnedVersion      = $ver
                scope              = $scope
                directOrTransitive = $dotVal
                couplingLevel      = $coupling
            })
        }
    }
}

# --- 2. Load published releases ---
foreach ($ip in $indexPaths) {
    try {
        $rows = @(Read-PublishedIndexFile -Path $ip)
    } catch {
        Write-LagError "invalid published index '$ip': $($_.Exception.Message)"
    }
    foreach ($row in $rows) {
        Add-PublishedVersion -Map $libMap -LibraryId $row.libraryId -Version $row.version -Source 'index' -Warnings $warnings
    }
}
foreach ($dp in $dirPaths) {
    $files = @(Get-SzaFileDoChildFiles -Path $dp -Filter '*' -Recurse |
        Where-Object { [IO.Path]::GetExtension($_.FullName).ToLowerInvariant() -in '.nupkg', '.jar', '.aar' } |
        Sort-Object { $_.FullName })
    foreach ($f in $files) {
        $leaf = [IO.Path]::GetFileName($f.FullName)
        try {
            $ident = Read-ArchivePackageIdentity -ArchivePath $f.FullName
        } catch {
            $warnings.Add("Skipped unreadable archive '$leaf': $($_.Exception.Message)")
            continue
        }
        if (-not $ident.Ok) {
            $warnings.Add("Skipped archive '$leaf': $($ident.Reason)")
            continue
        }
        Add-PublishedVersion -Map $libMap -LibraryId $ident.LibraryId -Version $ident.Version -Source 'dir' -Warnings $warnings
    }
}

# --- 3. Compute lag per library and usage ---
$libraryResults = [Collections.Generic.List[object]]::new()
$totalUsages = 0
$totalBehind = 0
$totalAhead = 0
$totalCurrent = 0
$totalUnknown = 0
$totalUncomparable = 0
$totalNoCallers = 0
$totalLedgerMax = 0
$totalShippedBelow = 0
$totalOtherBelow = 0

foreach ($key in ($libMap.Keys | Sort-Object -CaseSensitive)) {
    $rec = $libMap[$key]
    if (-not (Test-LibraryFilter -ComponentId $rec.componentId -LibraryId $rec.libraryId)) { continue }

    $pubSorted = @($rec.pubVersions.Values | Sort-Object { $_.Key })
    # Proper numeric sort for published versions (ascending).
    if ($pubSorted.Count -gt 1) {
        $arr = [object[]]$pubSorted
        [Array]::Sort($arr, [Comparison[object]]{ param($a, $b) Compare-LibVersion $a $b })
        $pubSorted = $arr
    }

    $latestParsed = $null
    $latestSource = 'none'
    if ($pubSorted.Count -gt 0) {
        $latestParsed = $pubSorted[$pubSorted.Count - 1]
        if ($rec.pubFromIndex -and $rec.pubFromDir) { $latestSource = 'published-both' }
        elseif ($rec.pubFromIndex) { $latestSource = 'published-index' }
        else { $latestSource = 'published-dir' }
    } else {
        # Fallback: highest comparable version observed across ALL usages of this library in the ledger.
        foreach ($u in $rec.usages) {
            $vp = ConvertFrom-LibVersion -Version $u.pinnedVersion
            if ($vp.Kind -ne 'ok') { continue }
            if ($null -eq $latestParsed -or (Compare-LibVersion $vp $latestParsed) -gt 0) {
                $latestParsed = $vp
            }
        }
        if ($null -ne $latestParsed) { $latestSource = 'ledger-max' }
    }

    $hasAuthoritativeLatest = $latestSource -in 'published-index', 'published-dir', 'published-both'
    $allConsumerKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $allShippedKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $usageRows = [Collections.Generic.List[object]]::new()
    $libBehind = 0
    $libUnknown = 0
    $libShippedBelow = 0
    $libOtherBelow = 0

    $sortedUsages = @($rec.usages | Sort-Object { $_.projectKey }, { $_.scope }, { $_.pinnedVersion })
    foreach ($u in $sortedUsages) {
        if ($Project -and -not $u.projectKey.Equals($Project, [StringComparison]::OrdinalIgnoreCase)) { continue }
        [void]$allConsumerKeys.Add($u.projectKey)
        if ($u.scope -ceq 'runtime') { [void]$allShippedKeys.Add($u.projectKey) }

        $pinnedParsed = ConvertFrom-LibVersion -Version $u.pinnedVersion
        $status = ''
        $releasesBehind = $null
        if ($pinnedParsed.Kind -eq 'empty') {
            $status = 'unknown-pinned'
        } elseif ($pinnedParsed.Kind -eq 'uncomparable') {
            $status = 'uncomparable'
        } elseif ($null -eq $latestParsed) {
            $status = 'unknown-latest'
        } else {
            $cmp = Compare-LibVersion $pinnedParsed $latestParsed
            if ($cmp -lt 0) { $status = 'behind' }
            elseif ($cmp -gt 0) { $status = 'ahead' }
            else { $status = 'current' }
            if ($hasAuthoritativeLatest) {
                $newer = 0
                foreach ($pv in $pubSorted) {
                    if ((Compare-LibVersion $pv $pinnedParsed) -gt 0) { $newer++ }
                }
                $releasesBehind = $newer
            }
        }

        $olderThanTarget = $null
        if ($null -ne $targetParsed -and $pinnedParsed.Kind -eq 'ok') {
            $olderThanTarget = ((Compare-LibVersion $pinnedParsed $targetParsed) -lt 0)
            if ($olderThanTarget) {
                if ($u.scope -ceq 'runtime') { $libShippedBelow++ }
                else { $libOtherBelow++ }
            }
        }

        if ($LagOnly -and $status -eq 'current') { continue }

        switch ($status) {
            'behind'         { $libBehind++; $totalBehind++ }
            'ahead'          { $totalAhead++ }
            'current'        { $totalCurrent++ }
            'uncomparable'   { $libUnknown++; $totalUncomparable++ }
            default          { $libUnknown++; $totalUnknown++ }
        }
        $totalUsages++
        $usageRows.Add([ordered]@{
            projectKey         = $u.projectKey
            pinnedVersion      = $u.pinnedVersion
            latestVersion      = if ($null -ne $latestParsed) { $latestParsed.Raw } else { '' }
            latestSource       = $latestSource
            status             = $status
            releasesBehind     = $releasesBehind
            scope              = $u.scope
            directOrTransitive = $u.directOrTransitive
            couplingLevel      = $u.couplingLevel
            olderThanTarget    = $olderThanTarget
        })
    }

    if ($Project -and $usageRows.Count -eq 0) { continue }
    if ($LagOnly -and $usageRows.Count -eq 0) { continue }
    if ($allConsumerKeys.Count -eq 0) { $totalNoCallers++ }
    if ($latestSource -eq 'ledger-max') { $totalLedgerMax++ }
    $totalShippedBelow += $libShippedBelow
    $totalOtherBelow += $libOtherBelow

    $libraryResults.Add([ordered]@{
        componentId        = $rec.componentId
        ecosystem          = $rec.ecosystem
        libraryId          = $rec.libraryId
        latestVersion      = if ($null -ne $latestParsed) { $latestParsed.Raw } else { '' }
        latestSource       = $latestSource
        publishedVersions  = @($pubSorted | ForEach-Object { $_.Raw })
        publishedCount     = $pubSorted.Count
        consumerCount      = $allConsumerKeys.Count
        shippedCallerCount = $allShippedKeys.Count
        behindCount        = $libBehind
        unknownCount       = $libUnknown
        shippedBelowTarget = $libShippedBelow
        otherBelowTarget   = $libOtherBelow
        unused             = $rec.unused
        verdict            = $rec.verdict
        usages             = $usageRows.ToArray()
    })
}

$output = [ordered]@{
    schema      = '1'
    libraryRoot = $LibraryRoot
    olderThan   = if ($null -ne $targetParsed) { $targetParsed.Raw } else { $null }
    summary     = [ordered]@{
        libraries          = $libraryResults.Count
        usages             = $totalUsages
        behind             = $totalBehind
        ahead              = $totalAhead
        current            = $totalCurrent
        unknown            = $totalUnknown
        uncomparable       = $totalUncomparable
        noCallers          = $totalNoCallers
        usedLedgerMax      = $totalLedgerMax
        shippedBelowTarget = $totalShippedBelow
        otherBelowTarget   = $totalOtherBelow
    }
    libraries   = $libraryResults.ToArray()
    warnings    = $warnings.ToArray()
}

if ($Json) {
    $output | ConvertTo-Json -Depth 15 | Write-Output
    exit 0
}

if ($libraryResults.Count -eq 0) {
    Write-Output 'version-lag: 0 matching shared libraries'
    foreach ($w in $warnings) { Write-Host "WARN  $w" -ForegroundColor Yellow }
    exit 0
}

foreach ($lib in $libraryResults) {
    $latestLabel = if ($lib.latestVersion) { "$($lib.latestVersion) ($($lib.latestSource))" } else { 'unknown (none)' }
    $flagParts = [Collections.Generic.List[string]]::new()
    if ($lib.consumerCount -eq 0) { $flagParts.Add('no-callers') }
    elseif ($lib.shippedCallerCount -eq 0) { $flagParts.Add('no-shipped-callers') }
    if ($null -ne $targetParsed) {
        $flagParts.Add("shipped<$($targetParsed.Raw)=$($lib.shippedBelowTarget)")
        if ($lib.otherBelowTarget -gt 0) { $flagParts.Add("other<$($targetParsed.Raw)=$($lib.otherBelowTarget)") }
    }
    $extra = if ($flagParts.Count -gt 0) { " [$($flagParts -join ', ')]" } else { '' }
    Write-Output "$($lib.componentId)  latest=$latestLabel  consumers=$($lib.consumerCount)  shipped=$($lib.shippedCallerCount)  behind=$($lib.behindCount)$extra"
    foreach ($u in $lib.usages) {
        $pin = if ($u.pinnedVersion) { $u.pinnedVersion } else { '-' }
        $kind = if ($u.directOrTransitive) { "$($u.scope)/$($u.directOrTransitive)" } else { $u.scope }
        $rel = if ($null -ne $u.releasesBehind) { " relBehind=$($u.releasesBehind)" } else { '' }
        $old = if ($null -ne $u.olderThanTarget -and $u.olderThanTarget) { " (<$($targetParsed.Raw))" } else { '' }
        Write-Output ("  {0,-18} {1,-14} {2,-14} {3}{4}{5}" -f $u.projectKey, $pin, $u.status, $kind, $rel, $old)
    }
}

if ($totalLedgerMax -gt 0) {
    Write-Host "NOTE  $totalLedgerMax library/libraries used ledger-max (no published index/dir release found); pass -PublishedIndex or -PublishedDir for authoritative release lag." -ForegroundColor Yellow
}
foreach ($w in $warnings) {
    Write-Host "WARN  $w" -ForegroundColor Yellow
}
Write-Host ("version-lag: {0} librar(ies), {1} usage(s) (behind={2}, current={3}, ahead={4}, unknown={5}, uncomparable={6}, noCallers={7})" -f `
    $output.summary.libraries, $output.summary.usages, $output.summary.behind, $output.summary.current, `
    $output.summary.ahead, $output.summary.unknown, $output.summary.uncomparable, $output.summary.noCallers)
exit 0
