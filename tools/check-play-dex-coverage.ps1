#requires -Version 7.0
<#
.SYNOPSIS
    Google Play code-size and coverage release check (CANONR-0468).

.DESCRIPTION
    Google Play announced on 2026-12-09, for enforcement from 2027-02-15: an uploaded bundle
    with more than 10 MB of compiled code (a game: more than 50 MB) needs at least 25% coverage
    in each of optimization, shrinking and obfuscation. This reads each signed .aab offline:
      - code size = the sum of the uncompressed */dex/*.dex entries (all modules, SI megabytes);
      - coverage  = 100 minus stats.noObfuscationPercentage / noOptimizationPercentage /
                    noShrinkingPercentage of BUNDLE-METADATA/com.android.tools/r8.json.
    One line per bundle. Below the threshold the line says so and the bundle passes. Above it,
    a figure under 25% FAILS, and so does a missing R8 report (shrinking off: all three count as
    0%). Figures that cannot be read are NOT CHECKED. WARN lines never stop the release: code
    within 20% below the threshold, or a figure under 35% on a bundle that is within 20% of the
    threshold or above it.

    The numbers come from the build's own report; Play may count differently, so the first
    release of a product with this check is compared with the bundle's DEX coverage in Play
    Console (see skills/release/SKILL.md).

    Usage:
      pwsh -NoProfile -File tools/check-play-dex-coverage.ps1 -Bundle <signed .aab files or a folder> -Kind app|game

    Exit codes:
      0 = PASS (every bundle passes)
      1 = FAIL (names each failing bundle and figure)
      2 = bad invocation (PowerShell < 7, missing -Bundle or -Kind, a path that does not exist)
      3 = NOT CHECKED (a figure could not be read, no bundle failed); stops the release like 1
#>
[CmdletBinding()]
param(
    [string[]]$Bundle = @(),
    [string]$Kind = '',
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$More = @()
)
if ($More.Count -gt 0) { $Bundle = @($Bundle) + @($More) }

if ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Error 'check-play-dex-coverage: needs PowerShell 7+' -ErrorAction Continue
    exit 2
}
$kindKey = $Kind.Trim().ToLowerInvariant()
if ($kindKey -ne 'app' -and $kindKey -ne 'game') {
    Write-Error 'check-play-dex-coverage: -Kind must be app or game (the product''s Play Console category)' -ErrorAction Continue
    exit 2
}
if ($Bundle.Count -eq 0) {
    Write-Error 'check-play-dex-coverage: -Bundle must name signed .aab files or a folder of them' -ErrorAction Continue
    exit 2
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

$inv = [System.Globalization.CultureInfo]::InvariantCulture
$thresholdBytes = if ($kindKey -eq 'game') { 50000000L } else { 10000000L }
$minCoverage = 25.0
$figureMargin = 35.0

function Format-Mb([double]$Bytes) { return ($Bytes / 1000000.0).ToString('0.0', $inv) }
function Format-Pct([double]$Value) { return ($Value.ToString('0.0', $inv) + '%') }

# Expand -Bundle into files: a file is itself, a folder is its *.aab files (not recursive).
$files = [System.Collections.Generic.List[string]]::new()
# "pwsh -File" hands "a.aab,b.aab" over as one string: a value that is no path itself is split on commas.
$tokens = [System.Collections.Generic.List[string]]::new()
$rawList = @($Bundle | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$rawExists = @(Test-SzaFileDoPaths -Path $rawList)
for ($i = 0; $i -lt $rawList.Count; $i++) {
    $raw = $rawList[$i]
    if ($rawExists[$i] -or $raw -notmatch ',') { $tokens.Add($raw); continue }
    foreach ($piece in ($raw -split ',')) {
        $p = $piece.Trim().Trim('"').Trim("'")
        if ($p) { $tokens.Add($p) }
    }
}
$tokenIsFile = @(Test-SzaFileDoPaths -Path $tokens.ToArray() -PathType Leaf)
$tokenIsDir = @(Test-SzaFileDoPaths -Path $tokens.ToArray() -PathType Container)
for ($i = 0; $i -lt $tokens.Count; $i++) {
    $b = $tokens[$i]
    if ($tokenIsFile[$i]) {
        $files.Add((Resolve-SzaFileDoRealPath -Path $b))
    }
    elseif ($tokenIsDir[$i]) {
        $found = @(Get-SzaFileDoChildFiles -Path (Resolve-SzaFileDoRealPath -Path $b) -Filter '*.aab' -IncludeHidden | ForEach-Object FullName | Sort-Object)
        if ($found.Count -eq 0) {
            Write-Error "check-play-dex-coverage: no .aab file in $b" -ErrorAction Continue
            exit 2
        }
        foreach ($f in $found) { $files.Add($f) }
    }
    else {
        Write-Error "check-play-dex-coverage: not found: $b" -ErrorAction Continue
        exit 2
    }
}
if ($files.Count -eq 0) {
    Write-Error 'check-play-dex-coverage: -Bundle named nothing' -ErrorAction Continue
    exit 2
}

# One bundle: code bytes and the three coverage figures. Report is ok, missing or unreadable.
function Read-Bundle {
    param([string]$Path)
    $r = @{ Ok = $false; Why = ''; Code = 0L; Report = 'missing'; Cov = $null }
    $report = 'BUNDLE-METADATA/com.android.tools/r8.json'
    try {
        $entries = @(Get-SzaFileDoZipEntry -Path $Path)
    }
    catch {
        $r.Why = 'not a readable zip (' + $_.Exception.Message + ')'
        return $r
    }
    try {
        foreach ($e in $entries) {
            if ($e.Name -imatch '^[^/]+/dex/[^/]+\.dex$') { $r.Code += [int64]$e.Length }
        }
        $r.Ok = $true
        if (-not ($entries | Where-Object { $_.Name -ceq $report })) { return $r }
        $r.Report = 'unreadable'
        $json = Get-SzaFileDoZipEntryText -Path $Path -Entry $report -Listed $entries | ConvertFrom-Json
        $stats = $json.PSObject.Properties['stats']
        if ($null -eq $stats -or $null -eq $stats.Value) { return $r }
        $cov = [ordered]@{}
        foreach ($pair in @(@('obfuscation', 'noObfuscationPercentage'), @('optimization', 'noOptimizationPercentage'), @('shrinking', 'noShrinkingPercentage'))) {
            $p = $stats.Value.PSObject.Properties[$pair[1]]
            if ($null -eq $p -or $null -eq $p.Value) { return $r }
            $n = 0.0
            if (-not [double]::TryParse([string]::Format($inv, '{0}', $p.Value), [Globalization.NumberStyles]::Float, $inv, [ref]$n)) { return $r }
            $cov[$pair[0]] = [math]::Round(100.0 - $n, 1)
        }
        $r.Cov = $cov
        $r.Report = 'ok'
    }
    catch {
        $r.Report = 'unreadable'
    }
    return $r
}

$failCount = 0
$unreadCount = 0
$thresholdText = Format-Mb $thresholdBytes
foreach ($f in $files) {
    $name = [IO.Path]::GetFileName($f)
    $read = Read-Bundle -Path $f
    if (-not $read.Ok) {
        Write-Host "play-dex: $name - NOT CHECKED: $($read.Why)"
        $unreadCount++
        continue
    }
    $code = [int64]$read.Code
    $head = "play-dex: $name - code $(Format-Mb $code) MB, $kindKey, threshold $thresholdText MB"
    $figures = ''
    if ($read.Report -eq 'ok') {
        $c = $read.Cov
        $figures = ", obfuscation $(Format-Pct $c.obfuscation), optimization $(Format-Pct $c.optimization), shrinking $(Format-Pct $c.shrinking)"
    }
    $warns = [System.Collections.Generic.List[string]]::new()
    $nearOrAbove = ($code -ge [int64]($thresholdBytes * 0.8))
    if ($code -le $thresholdBytes) {
        Write-Host "$head, below threshold$figures - PASS"
        if ($nearOrAbove -and $code -gt 0) {
            $warns.Add("code $(Format-Mb $code) MB is within 20% of the $thresholdText MB threshold")
        }
    }
    elseif ($read.Report -eq 'missing') {
        Write-Host "$head, obfuscation 0.0%, optimization 0.0%, shrinking 0.0% (no R8 report: shrinking off) - FAIL: every figure is under $minCoverage%"
        $failCount++
    }
    elseif ($read.Report -ne 'ok') {
        Write-Host "$head - NOT CHECKED: BUNDLE-METADATA/com.android.tools/r8.json holds no readable coverage figures"
        $unreadCount++
    }
    else {
        $low = @($read.Cov.GetEnumerator() | Where-Object { $_.Value -lt $minCoverage } | ForEach-Object { "$($_.Key) $(Format-Pct $_.Value)" })
        if ($low.Count -gt 0) {
            Write-Host "$head$figures - FAIL: under $minCoverage%: $($low -join ', ')"
            $failCount++
        }
        else {
            Write-Host "$head$figures - PASS"
        }
    }
    if ($nearOrAbove -and $read.Report -eq 'ok') {
        $close = @($read.Cov.GetEnumerator() | Where-Object { $_.Value -ge $minCoverage -and $_.Value -lt $figureMargin } | ForEach-Object { "$($_.Key) $(Format-Pct $_.Value)" })
        if ($close.Count -gt 0) {
            $warns.Add("within 10 points of $minCoverage%: $($close -join ', ')")
        }
        if ($code -le $thresholdBytes) {
            $under = @($read.Cov.GetEnumerator() | Where-Object { $_.Value -lt $minCoverage } | ForEach-Object { "$($_.Key) $(Format-Pct $_.Value)" })
            if ($under.Count -gt 0) { $warns.Add("under $minCoverage% (not binding below the threshold): $($under -join ', ')") }
        }
    }
    foreach ($w in $warns) { Write-Host "play-dex: WARN $name - $w" }
}

$total = $files.Count
if ($failCount -gt 0) {
    Write-Host "check-play-dex-coverage: FAIL - $failCount of $total bundle(s) under the Play requirement"
    exit 1
}
if ($unreadCount -gt 0) {
    Write-Host "check-play-dex-coverage: NOT CHECKED - $unreadCount of $total bundle(s) could not be read; this stops the release like a failure"
    exit 3
}
Write-Host "check-play-dex-coverage: PASS - $total bundle(s)"
exit 0
