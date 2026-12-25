<#
.SYNOPSIS
Validates outreach registry records against OUTREACH-REGISTRY 0.1 (schema "1").

.PARAMETER Path
Path to a JSON file containing a single record or an object with a "records" array.

.PARAMETER SourcesPath
Optional path to a JSON file containing product source declarations (array or object with "sources").

.PARAMETER Json
Output structured JSON diagnostics.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Path,

    [Parameter(Mandatory = $false)]
    [string]$SourcesPath = '',

    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '_schema.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) {
    . (Join-Path $PSScriptRoot '../lib/filedo-cli.ps1')
}

if (-not (Test-SzaFileDoPath -Path $Path)) {
    Write-Error "Input file not found: $Path"
    exit 1
}

$allowedSources = $null
if (-not [string]::IsNullOrWhiteSpace($SourcesPath)) {
    if (-not (Test-SzaFileDoPath -Path $SourcesPath)) {
        Write-Error "Sources file not found: $SourcesPath"
        exit 1
    }
    $rawSources = Get-SzaFileDoText -Path $SourcesPath | ConvertFrom-Json
    $sourcesList = if ($null -ne $rawSources.PSObject.Properties['sources']) {
        @($rawSources.sources)
    } else {
        @($rawSources)
    }
    $declCheck = Test-OutreachSourceDeclaration -Declarations $sourcesList
    if (-not $declCheck.Valid) {
        if ($Json) {
            [pscustomobject]@{
                valid  = $false
                errors = $declCheck.Errors
            } | ConvertTo-Json -Depth 6
        } else {
            foreach ($err in $declCheck.Errors) {
                Write-Host "FAIL: $err" -ForegroundColor Red
            }
        }
        exit 1
    }
    $allowedSources = $sourcesList
}

$rawInput = Get-SzaFileDoText -Path $Path | ConvertFrom-Json
$records = if ($null -ne $rawInput.PSObject.Properties['records']) {
    @($rawInput.records)
} else {
    @($rawInput)
}

$results = [System.Collections.Generic.List[object]]::new()
$allValid = $true
$index = 0

foreach ($rec in $records) {
    $res = Test-OutreachRegistryRecord -Record $rec -AllowedSources $allowedSources
    if (-not $res.Valid) {
        $allValid = $false
    }
    $results.Add([pscustomobject]@{
        index             = $index
        valid             = $res.Valid
        canonicalSourceId = $res.CanonicalSourceId
        errors            = $res.Errors
    })
    $index++
}

if ($Json) {
    [pscustomobject]@{
        valid   = $allValid
        count   = $results.Count
        results = @($results)
    } | ConvertTo-Json -Depth 8
} else {
    foreach ($r in $results) {
        if ($r.valid) {
            Write-Host "PASS [$($r.index)] $($r.canonicalSourceId)"
        } else {
            Write-Host "FAIL [$($r.index)] $($r.canonicalSourceId): $($r.errors -join '; ')" -ForegroundColor Red
        }
    }
}

if (-not $allValid) {
    exit 1
}
exit 0
