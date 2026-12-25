#requires -Version 7.0
<#
.SYNOPSIS
    Static Gson TypeToken R8 keep-rule release check (CANONR-0391).

.DESCRIPTION
    Gson below 2.11 ships no consumer ProGuard rules, so R8 full mode strips the generic
    signature of com.google.gson.reflect.TypeToken subclasses and the release build breaks
    while debug builds work (StreamsPlayer, 2026-12-08). A module FAILS when all three hold:
      1. a Gson dependency below 2.11 is declared (version catalog or the module's Gradle file),
      2. the module's non-test sources use TypeToken,
      3. no ProGuard/R8 rules file of the module or of an application module keeps
         com.google.gson.reflect.TypeToken (a -keep* rule naming it, subclasses included).

    Usage:
      pwsh -NoProfile -File tools/check-gson-keep.ps1 -Root <android repo>

    Exit codes:
      0 = PASS (any of the three conditions is false)
      1 = FAIL (names each failing module)
      2 = bad invocation (PowerShell < 7, missing -Root, unreadable root)
#>
[CmdletBinding()]
param(
    [string]$Root = ''
)

if ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Error "check-gson-keep: needs PowerShell 7+" -ErrorAction Continue
    exit 2
}
if ([string]::IsNullOrWhiteSpace($Root) -or -not (Test-Path -LiteralPath $Root -PathType Container)) { # native-guard: runs before the library is loaded
    Write-Error "check-gson-keep: -Root must name an existing directory" -ErrorAction Continue
    exit 2
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

$Root = (Resolve-SzaFileDoRealPath -Path $Root)
$excluded = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@('.git', '.gradle', '.idea', '.kotlin', 'build', 'buildSrc', 'build-logic', 'temp', 'PLAN',
        'node_modules', 'docs', 'site', '.claude', '.vscode', 'out', 'dist'),
    [System.StringComparer]::OrdinalIgnoreCase)

function Test-OldGson {
    param([string]$Version)
    $m = [regex]::Match($Version, '^\s*(\d+)\.(\d+)')
    if (-not $m.Success) { return $false }
    $major = [int]$m.Groups[1].Value; $minor = [int]$m.Groups[2].Value
    return ($major -lt 2) -or ($major -eq 2 -and $minor -lt 11)
}

function Get-StrippedText {
    param([string]$Path, [string]$Style)
    $t = Get-SzaFileDoText -Path $Path -PreserveEol
    if ($Style -eq 'pro') { return [regex]::Replace($t, '(?m)#.*$', '') }
    if ($Style -eq 'toml') { return [regex]::Replace($t, '(?m)^\s*#.*$', '') }
    return [regex]::Replace($t, '/\*[\s\S]*?\*/|(?m)//.*$', '')
}

function Find-Files {
    param([string]$Dir, [string[]]$Patterns, [int]$Depth = 0)
    foreach ($p in $Patterns) {
        foreach ($f in @(Get-SzaFileDoChildFiles -Path $Dir -Filter $p -IncludeHidden)) { $f.FullName }
    }
    foreach ($sub in @(Get-SzaFileDoChildDirectories -Path $Dir -IncludeHidden)) {
        if ($excluded.Contains([IO.Path]::GetFileName($sub))) { continue }
        Find-Files -Dir $sub -Patterns $Patterns -Depth ($Depth + 1)
    }
}

# Version catalog: does it declare Gson below 2.11?
$catalogOld = $false
foreach ($toml in @(Find-SzaFileDoFile -Root $Root -Name '*.toml' |
        Where-Object { $_ -notmatch '[\\/](\.git|build|\.gradle|node_modules)[\\/]' })) {
    $text = Get-StrippedText $toml 'toml'
    $versions = @{}
    $vm = [regex]::Match($text, '(?ms)^\[versions\]\s*(.*?)(?=^\[|\z)')
    if ($vm.Success) {
        foreach ($l in [regex]::Matches($vm.Groups[1].Value, '(?m)^\s*([A-Za-z0-9_.-]+)\s*=\s*"([^"]+)"')) {
            $versions[$l.Groups[1].Value] = $l.Groups[2].Value
        }
    }
    foreach ($l in ($text -split "\r?\n")) {
        if ($l -notmatch 'com\.google\.code\.gson') { continue }
        $v = [regex]::Match($l, 'com\.google\.code\.gson:gson:([^"'']+)')
        if ($v.Success -and (Test-OldGson $v.Groups[1].Value)) { $catalogOld = $true }
        $v = [regex]::Match($l, 'version\s*=\s*"([^"]+)"')
        if ($v.Success -and (Test-OldGson $v.Groups[1].Value)) { $catalogOld = $true }
        $r = [regex]::Match($l, 'version\.ref\s*=\s*"([^"]+)"')
        if ($r.Success -and $versions.ContainsKey($r.Groups[1].Value) -and (Test-OldGson $versions[$r.Groups[1].Value])) { $catalogOld = $true }
    }
}

# Modules: directories that hold src/ and a Gradle file.
$modules = [System.Collections.Generic.List[string]]::new()
function Find-Modules {
    param([string]$Dir, [int]$Depth)
    if ((Test-SzaFileDoPath -Path (Join-Path $Dir 'src') -PathType Container) -and
        ((Test-SzaFileDoPath -Path (Join-Path $Dir 'build.gradle.kts')) -or (Test-SzaFileDoPath -Path (Join-Path $Dir 'build.gradle')))) {
        $modules.Add($Dir); return
    }
    if ($Depth -ge 3) { return }
    foreach ($sub in @(Get-SzaFileDoChildDirectories -Path $Dir -IncludeHidden)) {
        if ($excluded.Contains([IO.Path]::GetFileName($sub))) { continue }
        Find-Modules -Dir $sub -Depth ($Depth + 1)
    }
}
Find-Modules -Dir $Root -Depth 0

function Get-GradleText {
    param([string]$Dir)
    $gradleFiles = @(foreach ($n in 'build.gradle.kts', 'build.gradle') { Join-Path $Dir $n })
    $gradleIsFile = @(Test-SzaFileDoPaths -Path $gradleFiles -PathType Leaf)
    for ($i = 0; $i -lt $gradleFiles.Count; $i++) {
        if ($gradleIsFile[$i]) { return Get-StrippedText $gradleFiles[$i] 'gradle' }
    }
    return ''
}

function Get-KeepsTypeToken {
    param([string]$Dir)
    foreach ($f in @(Find-Files -Dir $Dir -Patterns @('*.pro', 'proguard*.txt', '*proguard*.cfg'))) {
        $text = Get-StrippedText $f 'pro'
        if ($text -match '(?m)^\s*-keep[a-z]*\b[^\r\n]*\bcom\.google\.gson\.reflect\.TypeToken\b') { return $true }
    }
    return $false
}

$appKeeps = $false
foreach ($m in $modules) {
    if ((Get-GradleText $m) -match 'com\.android\.application|android\.application') {
        if (Get-KeepsTypeToken $m) { $appKeeps = $true }
    }
}
$rootKeeps = $false
foreach ($f in @(Get-SzaFileDoChildFiles -Path $Root -Filter '*.pro' -IncludeHidden)) {
    if ((Get-StrippedText $f.FullName 'pro') -match '(?m)^\s*-keep[a-z]*\b[^\r\n]*\bcom\.google\.gson\.reflect\.TypeToken\b') { $rootKeeps = $true }
}

$failures = [System.Collections.Generic.List[string]]::new()
foreach ($m in $modules) {
    $gradle = Get-GradleText $m
    $oldHere = $catalogOld
    foreach ($d in [regex]::Matches($gradle, 'com\.google\.code\.gson:gson:([0-9][^"''\s)]*)')) {
        if (Test-OldGson $d.Groups[1].Value) { $oldHere = $true }
    }
    if (-not $oldHere) { continue }
    $usesTypeToken = $false
    $srcDir = Join-Path $m 'src'
    foreach ($ss in @(Get-SzaFileDoChildDirectories -Path $srcDir -IncludeHidden)) {
        if ([IO.Path]::GetFileName($ss) -match '^(?:test|androidTest)(?:$|[A-Z])') { continue }
        foreach ($f in @(Find-Files -Dir $ss -Patterns @('*.kt', '*.java'))) {
            if ((Get-StrippedText $f 'gradle') -match '\bTypeToken\b') { $usesTypeToken = $true; break }
        }
        if ($usesTypeToken) { break }
    }
    if (-not $usesTypeToken) { continue }
    if ($appKeeps -or $rootKeeps -or (Get-KeepsTypeToken $m)) { continue }
    $failures.Add(([IO.Path]::GetRelativePath($Root, $m) -replace '\\', '/'))
}

if ($failures.Count -gt 0) {
    foreach ($f in $failures) {
        Write-Host "FAIL: module '$f' uses Gson < 2.11 with TypeToken but no rules file keeps com.google.gson.reflect.TypeToken (add: -keep class * extends com.google.gson.reflect.TypeToken)"
    }
    exit 1
}
Write-Host 'PASS: no module combines Gson < 2.11, TypeToken use and a missing TypeToken keep rule'
exit 0
