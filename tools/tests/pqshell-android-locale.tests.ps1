#requires -Version 7.0
<#
.SYNOPSIS
    Fast parity guard for the PQ Control Android string sets (CANONR-1238).
.DESCRIPTION
    English is the default set (res/values), Russian lives in res/values-ru. Runs in-process with
    zero Gradle execution.
    Cases:
      1  both sets parse, have no duplicate key, and hold the same keys
      2  every key has the same format placeholders in both sets
      3  the default set holds no Cyrillic text
      4  provable-failable negative fixtures (missing key, changed placeholder)
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$resRoot = Join-Path $repoRoot 'tools\harness\portfolio\android\app\src\main\res'
$run = 0; $failed = 0

function Read-StringSet([string]$XmlText) {
    $set = @{}
    foreach ($node in @(([xml]$XmlText).resources.string)) {
        $key = [string]$node.name
        if ($set.ContainsKey($key)) { throw "duplicate key: $key" }
        $set[$key] = [string]$node.InnerText
    }
    return $set
}

function Get-Placeholders([string]$Value) {
    # Sorted: a translation may reorder positional arguments.
    return (@([regex]::Matches($Value, '%(\d+\$)?[-#+ 0,(]*\d*(\.\d+)?[a-zA-Z%]') |
        ForEach-Object { $_.Value } | Sort-Object) -join ',')
}

function Compare-StringSets([hashtable]$Base, [hashtable]$Other) {
    foreach ($key in $Base.Keys) {
        if (-not $Other.ContainsKey($key)) { "missing in values-ru: $key"; continue }
        $a = Get-Placeholders $Base[$key]
        $b = Get-Placeholders $Other[$key]
        if ($a -cne $b) { "placeholder mismatch in $key : values [$a], values-ru [$b]" }
    }
    foreach ($key in $Other.Keys) {
        if (-not $Base.ContainsKey($key)) { "missing in values: $key" }
    }
}

function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    try {
        & $Body
        Write-Host "CASE  $Name ... PASS" -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host "CASE  $Name ... FAIL" -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

$en = Read-StringSet (Get-Content -LiteralPath (Join-Path $resRoot 'values\strings.xml') -Raw -Encoding utf8)
$ru = Read-StringSet (Get-Content -LiteralPath (Join-Path $resRoot 'values-ru\strings.xml') -Raw -Encoding utf8)
$problems = @(Compare-StringSets $en $ru)

Run-Case '1. both sets hold the same keys' {
    $missing = @($problems | Where-Object { $_ -like 'missing*' })
    if ($en.Count -eq 0) { throw 'the default set is empty' }
    if ($missing.Count) { throw ($missing -join '; ') }
}

Run-Case '2. format placeholders match per key' {
    $mismatch = @($problems | Where-Object { $_ -like 'placeholder*' })
    if ($mismatch.Count) { throw ($mismatch -join '; ') }
}

Run-Case '3. the default set holds no Cyrillic text' {
    $leaks = @($en.Keys | Where-Object { $en[$_] -match '\p{IsCyrillic}' })
    if ($leaks.Count) { throw "Cyrillic in values: $($leaks -join ', ')" }
}

Run-Case '4. negative fixtures' {
    $base = @{ a = 'A %1$d'; b = 'B' }
    if (@(Compare-StringSets $base @{ a = 'A %1$d' }) -notcontains 'missing in values-ru: b') { throw 'missing key not caught' }
    if (-not (@(Compare-StringSets $base @{ a = 'A %1$s'; b = 'B' }) -like 'placeholder mismatch in a*')) { throw 'changed placeholder not caught' }
}

Write-Host "$($run - $failed)/$run passed"
if ($failed) { exit 1 }
exit 0
