<#
.SYNOPSIS
CLI entrypoint for idempotent outreach registry storage and summaries.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$StorePath,

    [Parameter(Mandatory = $false)]
    [string]$InputPath = '',

    [Parameter(Mandatory = $false)]
    [string]$SourcesPath = '',

    [Parameter(Mandatory = $false)]
    [switch]$Summary,

    [Parameter(Mandatory = $false)]
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '_storage.ps1')

$sources = $null
if (-not [string]::IsNullOrWhiteSpace($SourcesPath)) {
    if (-not (Test-Path -LiteralPath $SourcesPath)) {
        Write-Error "Sources file not found: $SourcesPath"
        exit 1
    }
    $sourcesRaw = Get-Content -LiteralPath $SourcesPath -Raw -Encoding UTF8 | ConvertFrom-Json -Depth 16
    if ($sourcesRaw -is [System.Array]) {
        $sources = @($sourcesRaw)
    }
    elseif ($null -ne (Get-OutreachPropertyValue -Object $sourcesRaw -Name 'sources')) {
        $sources = @(Get-OutreachPropertyValue -Object $sourcesRaw -Name 'sources')
    }
    else {
        $sources = @($sourcesRaw)
    }
}

$store = Read-OutreachStore -Path $StorePath
$results = @()
$hasErrors = $false

if (-not [string]::IsNullOrWhiteSpace($InputPath)) {
    if (-not (Test-Path -LiteralPath $InputPath)) {
        Write-Error "Input file not found: $InputPath"
        exit 1
    }
    $parsed = Get-Content -LiteralPath $InputPath -Raw -Encoding UTF8 | ConvertFrom-Json -Depth 16
    $records = @()
    if ($parsed -is [System.Array]) {
        $records = @($parsed)
    }
    else {
        $propRecords = Get-OutreachPropertyValue -Object $parsed -Name 'records'
        if ($null -ne $propRecords) {
            $records = @($propRecords)
        }
        else {
            $records = @($parsed)
        }
    }

    foreach ($rec in $records) {
        $res = Merge-OutreachRegistryRecord -Store $store -Record $rec -Sources $sources
        $results += $res
        if (-not $res.ok) {
            $hasErrors = $true
        }
    }

    Write-OutreachStore -Store $store -Path $StorePath
}

$summaryObj = if ($Summary) { Get-OutreachStoreSummary -Store $store } else { $null }

if ($Json -or $Summary) {
    $out = [ordered]@{
        ok      = (-not $hasErrors)
        results = $results
    }
    if ($null -ne $summaryObj) {
        $out['summary'] = $summaryObj
    }
    $out | ConvertTo-Json -Depth 16
}
else {
    foreach ($r in $results) {
        if ($r.ok) {
            Write-Output "PASS [$($r.action)] $($r.sourceKey)"
        }
        else {
            Write-Output "FAIL [$($r.action)] $($r.errors -join '; ')"
        }
    }
}

if ($hasErrors) {
    exit 1
}
exit 0
