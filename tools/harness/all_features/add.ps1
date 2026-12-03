<#
.SYNOPSIS
    Upsert one record into the ALL_FEATURES inventory (docs/ALL_FEATURES.jsonl).

.DESCRIPTION
    Developer-facing feature inventory, EN-only. One JSON object per line.
    Replaces dev/FUNCTIONALITY.log as the source of truth about implemented
    functionality. Records are validated against docs/ALL_FEATURES.schema.json
    rules before write. Upsert by `id`: an existing record with the same id is
    replaced in place; otherwise the record is appended.

    noLegal-only capabilities route to the gitignored docs/ALL_FEATURES_noLegal.jsonl
    via -NoLegal.

.EXAMPLE
    .\scripts\all_features\add.ps1 -Id "video.session_restore" -Area "Video Player" `
        -Name "Session save and restore" -Description "Remembers exact playback coordinates" `
        -Flavors "standard,vr" -Spec S0001

.EXAMPLE
    # List the distinct areas already in use (no exploratory ConvertFrom-Json needed):
    .\scripts\all_features\add.ps1 -ListAreas
#>
[CmdletBinding(DefaultParameterSetName = 'Add')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'Add')] [string]$Id,
    [Parameter(Mandatory = $true, ParameterSetName = 'Add')] [string]$Area,
    [Parameter(Mandatory = $true, ParameterSetName = 'Add')] [string]$Name,
    [Parameter(Mandatory = $true, ParameterSetName = 'Add')] [string]$Description,
    [Parameter(Mandatory = $true, ParameterSetName = 'Add')] [string]$Flavors,
    # S1929: the BuildConfig flag this capability lives behind, if any. Deliberately optional and
    # deliberately without a default: an absent `gate` asserts "behind no flag", so a default would
    # turn that assertion into a guess. When present, validate.ps1 requires `flavors` to equal the
    # flag's row in docs/FLAVOR_MATRIX.md. S1982: flags joined by '+' mean the capability needs all
    # of them at once, and `flavors` must then equal the intersection of their rows.
    [Parameter(Mandatory = $false, ParameterSetName = 'Add')] [string]$Gate = "",
    # S2090: which WEAR-module variants the capability exists in. Optional, and omitting it asserts
    # "every watch build" - so naming both is refused rather than accepted as a synonym. Unrelated to
    # -Flavors, which names phone variants; see docs/ALL_FEATURES.schema.json for why the two are
    # separate axes rather than one field read differently for watch records.
    [Parameter(Mandatory = $false, ParameterSetName = 'Add')] [string]$WearFlavors = "",
    [Parameter(Mandatory = $false, ParameterSetName = 'Add')] [string]$Spec = "",
    [Parameter(Mandatory = $false, ParameterSetName = 'Add')] [ValidateSet("active", "removed")] [string]$Status = "active",
    [Parameter(Mandatory = $true, ParameterSetName = 'List')] [switch]$ListAreas,
    [switch]$NoLegal,
    [switch]$Quiet,
    [switch]$CheckOnly,
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

. (Join-Path $PSScriptRoot '..\_profile.ps1')

$ErrorActionPreference = "Stop"
trap { Write-Error $_; exit 1 }

# S2090: the wear module's own dimension, deliberately a separate list from the phone's. S2402:
# declared by the profile (inventory.secondary), absent in a project with one dimension; read
# below, once _lib.ps1 is loaded.

function Fail([string]$msg) { Write-Error $msg; exit 1 }

function Test-NonAscii([string]$s) {
    foreach ($ch in $s.ToCharArray()) { if ([int][char]$ch -gt 127) { return $true } }
    return $false
}

# Resolve repo root
$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
. (Join-Path $scriptDir '_lib.ps1')
$repoRoot = Resolve-FeatureRepoRoot -ScriptDir $scriptDir
# The matrix header is the live list; the profile's inventory.dimensions is the fallback for a
# checkout where the matrix is missing - a literal here is what went stale when `foss` was
# declared (S2093).
$dimensionName = Get-FeatureDimensionName
$validFlavors = @(Get-FeatureDimensionValues -RepoRoot $repoRoot)
if ($validFlavors.Count -eq 0) { Fail "The profile declares no inventory.dimensions and no readable matrix - nothing to validate -Flavors against." }
$secondary = Get-FeatureSecondaryDimension
$validWearFlavors = if ($secondary) { @($secondary.Values) } else { @() }
$dataFile = Get-FeatureInventoryPath -RepoRoot $repoRoot -NoLegal:$NoLegal
$fileName = Split-Path $dataFile -Leaf

# -ListAreas: print the distinct areas allowed by the schema (or already in the inventory as fallback).
if ($ListAreas) {
    $areas = @(Get-FeatureAllowedAreas -RepoRoot $repoRoot)
    foreach ($a in $areas) { Write-Output $a }
    exit 0
}

# Normalize / validate fields (mirror docs/ALL_FEATURES.schema.json)
$idN = $Id.Trim()
if ($idN -notmatch '^[a-z0-9]+(?:[-_][a-z0-9]+)*\.[a-z0-9]+(?:[-_][a-z0-9]+)*$') {
    Fail "Invalid -Id '$idN'. Expected kebab '<area>.<feature>' (lowercase)."
}
if ($Status -ne 'removed' -and ($idN.Split('.')[0] -match '^s\d{4}$')) {
    Fail "Invalid -Id '$idN'. Use an area slug instead of a spec id."
}
$areaN = $Area.Trim()
$nameN = $Name.Trim()
$descN = ($Description -replace '\s+', ' ').Trim()
if ([string]::IsNullOrWhiteSpace($areaN)) { Fail "-Area is empty." }
$allowedAreas = @(Get-FeatureAllowedAreas -RepoRoot $repoRoot)
if ($allowedAreas.Count -gt 0 -and $allowedAreas -notcontains $areaN) {
    Fail "Invalid -Area '$areaN'. Allowed: $($allowedAreas -join ', ')."
}
if ([string]::IsNullOrWhiteSpace($nameN)) { Fail "-Name is empty." }
if ([string]::IsNullOrWhiteSpace($descN)) { Fail "-Description is empty." }

$flavorList = @($Flavors -split '[,\s]+' | Where-Object { $_ } | ForEach-Object { $_.Trim() })
if ($flavorList.Count -eq 0) { Fail "-Flavors is empty." }
foreach ($f in $flavorList) {
    if ($validFlavors -notcontains $f) {
        Fail "Invalid flavor '$f'. Allowed: $($validFlavors -join ', ')."
    }
}
$flavorList = @($flavorList | Select-Object -Unique)

$wearFlavorList = @()
if (-not [string]::IsNullOrWhiteSpace($WearFlavors)) {
    if (-not $secondary) { Fail "-WearFlavors was given, but the profile declares no second dimension (inventory.secondary)." }
    $wearFlavorList = @($WearFlavors -split '[,\s]+' | Where-Object { $_ } | ForEach-Object { $_.Trim() } | Select-Object -Unique)
    foreach ($f in $wearFlavorList) {
        if ($validWearFlavors -notcontains $f) {
            Fail "Invalid $($secondary.Name) value '$f'. Allowed: $($validWearFlavors -join ', ')."
        }
    }
    if ($wearFlavorList.Count -eq $validWearFlavors.Count) {
        Fail "-WearFlavors names every value of $($secondary.Name). Omit the parameter instead - an absent $($secondary.Name) already means that."
    }
}

$specVal = $null
if (-not [string]::IsNullOrWhiteSpace($Spec)) {
    $specT = $Spec.Trim()
    if (-not (Test-SzaTicketId $specT)) { Fail "Invalid -Spec '$specT'. Expected Sxxxx or empty." }
    $specVal = $specT
}

# S1982: mirror the schema's `gate` shape here, so a mistyped flag fails at authoring time instead
# of surfacing in whatever ticket next runs the closure gate. Semantics stay in validate.ps1, the
# only place that reads docs/FLAVOR_MATRIX.md: whether the flag exists, and whether `flavors` equal
# its row - or, for a conjunction, the intersection of the named rows.
$gateN = $Gate.Trim()
if ($gateN) {
    if ($gateN -cnotmatch '^[A-Z][A-Z0-9_]*(?:\+[A-Z][A-Z0-9_]*)*$') {
        Fail "Invalid -Gate '$gateN'. Expected a BuildConfig flag, or flags joined by '+' when the capability needs all of them at once."
    }
    $gateTerms = @($gateN -split '\+')
    if (@($gateTerms | Sort-Object -Unique).Count -ne $gateTerms.Count) {
        Fail "Invalid -Gate '$gateN'. A repeated flag narrows nothing - the second term is meant to be a different flag."
    }
}

# Judge the proposed record against the same matrix the inventory gate reads.
$matrixRel = [string](Get-SzaProfileValue 'paths.featureMatrix')
if ($matrixRel) {
    $matrixFlags = Get-FlavorMatrixFlags -MatrixPath (Join-Path $repoRoot $matrixRel)
    if ($matrixFlags.Count -eq 0 -or @(Get-FlavorMatrixColumns -RepoRoot $repoRoot).Count -eq 0) {
        Fail "Cannot read the declared feature matrix '$matrixRel'. Regenerate it before recording a capability."
    }
    $actualSet = (@($flavorList | Sort-Object) -join ',')
    if ($gateN) {
        $terms = @($gateN -split '\+')
        foreach ($term in $terms) {
            if (-not $matrixFlags.ContainsKey($term)) { Fail "Unknown gate '$term'. Choose a flag from $matrixRel." }
        }
        $expectedSet = @($matrixFlags[$terms[0]])
        foreach ($term in $terms) { $row = $matrixFlags[$term]; $expectedSet = @($expectedSet | Where-Object { $row -contains $_ }) }
        $expected = (@($expectedSet | Sort-Object) -join ',')
        if ($actualSet -ne $expected) { Fail "Flavors disagree with gate '$gateN'. Use [$expected] from $matrixRel." }
    } elseif ($actualSet -ne (@($validFlavors | Sort-Object) -join ',')) {
        $matches = @($matrixFlags.Keys | Where-Object { (@($matrixFlags[$_] | Sort-Object) -join ',') -eq $actualSet })
        if ($matches.Count -eq 0) { Fail "Flavors are unexplained. Use the full dimension or a flag row from $matrixRel, and supply -Gate when needed." }
        if ($matches.Count -gt 1) { Fail "Flavors match multiple flag rows [$($matches -join ', ')]. Supply -Gate with the actual flag from $matrixRel." }
    }
} elseif ($gateN) {
    Fail "A gate requires a feature matrix. Configure paths.featureMatrix before recording this capability."
}

# EN-only inventory: reject non-ASCII in name/description
if ((Test-NonAscii $nameN) -or (Test-NonAscii $descN)) {
    Fail "ALL_FEATURES is EN-only: non-ASCII found in -Name/-Description."
}

# Build record with stable key order
$record = [ordered]@{
    id          = $idN
    area        = $areaN
    name        = $nameN
    description = $descN
}
# S2402: the dimension field is named by the profile (`flavors` in the reference project).
$record[$dimensionName] = $flavorList
$record['spec'] = $specVal
$record['status'] = $Status
# S1929: omit the key entirely rather than writing an empty one. An absent `gate` is the assertion
# "behind no flag"; a present-but-blank one would read as an unfinished record instead.
if ($gateN) {
    $record.Insert(5, 'gate', $gateN)
}
# S2090: same rule as `gate` above - omit the key rather than write an empty one. An absent
# second-dimension key is the assertion "every such build has it", which a blank array would not say.
if ($wearFlavorList.Count -gt 0) {
    $record.Insert($record.Keys.Count - 2, $secondary.Name, $wearFlavorList)
}
$line = ($record | ConvertTo-Json -Compress -Depth 5)
if ($CheckOnly) { exit 0 }

# S1537: read -> upsert -> write is one critical section. Serializing only the write would
# still lose this record - the other writer's snapshot was taken before it existed. Every
# Fail path above runs before the lock is taken, so no early exit can leave it held.
Enter-FeatureLock -RepoRoot $repoRoot
try {
    $existing = Read-FeatureLines -Path $dataFile

    # Upsert by id
    $found = $false
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($l in $existing) {
        try { $obj = $l | ConvertFrom-Json } catch { $obj = $null }
        if ($obj -and $obj.id -eq $idN) {
            $out.Add($line); $found = $true
        } else {
            $out.Add($l)
        }
    }
    if (-not $found) { $out.Add($line) }

    Write-FeatureLines -Path $dataFile -Lines $out
}
finally { Exit-FeatureLock }

if (-not $Quiet) {
    $verb = if ($found) { "updated" } else { "added" }
    Write-Host "[ALL_FEATURES] $verb '$idN' -> docs/$fileName" -ForegroundColor Green
}
exit 0
