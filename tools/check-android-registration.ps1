#requires -Version 7.0
<#
.SYNOPSIS
    Android developer verification check for APKs offered outside Google Play (CANONR-0440).

.DESCRIPTION
    Google registers an app as a pair: package name AND signing key. A package that reads "Registered" in Play Console
    covers only the keys listed on its page, and Google Play adds only the app signing key by itself. This check reads
    both halves from each APK and requires the pair in the product's Play record, where a person or an agent wrote it
    after reading the console page (Manage account > Android developer verification). It never asks Google.

    A pair is recorded when ONE line of a record file holds all three: the package name, the full SHA-256 fingerprint of
    the certificate (with or without colons), and the word Verified. A shortened fingerprint does not count.

    Every signer certificate of an APK must be recorded; the source stamp certificate is not a signer.

    Usage:
      pwsh -NoProfile -File tools/check-android-registration.ps1 -Apk <file or folder>[,<..>] -Record <file>[,<..>]

    The SDK tools come from -BuildTools, else from the newest build-tools folder under ANDROID_HOME, ANDROID_SDK_ROOT or
    the default SDK place of the user.

    Exit codes:
      0 = PASS (every pair is recorded as Verified)
      1 = FAIL (a pair is not recorded, or an APK does not verify; each one is named with the row to add)
      2 = could not judge (bad invocation, no APK, unreadable record, SDK tools not found)
#>
[CmdletBinding()]
param(
    [string[]]$Apk = @(),
    [string[]]$Record = @(),
    [string]$BuildTools = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

function Stop-Unjudged {
    param([string]$Message)
    Write-Host "check-android-registration: COULD NOT JUDGE - $Message"
    exit 2
}

# "pwsh -File" passes "a,b" as one string.
$apkArgs = @($Apk | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$recordArgs = @($Record | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($apkArgs.Count -eq 0) { Stop-Unjudged '-Apk names no file or folder' }
if ($recordArgs.Count -eq 0) { Stop-Unjudged '-Record names no file' }

$apks = [System.Collections.Generic.List[string]]::new()
$apkIsDir = @(Test-SzaFileDoPaths -Path @($apkArgs) -PathType Container)
$apkIsFile = @(Test-SzaFileDoPaths -Path @($apkArgs) -PathType Leaf)
for ($i = 0; $i -lt @($apkArgs).Count; $i++) {
    $a = @($apkArgs)[$i]
    if ($apkIsDir[$i]) {
        $found = @(Get-SzaFileDoChildFiles -Path $a -Filter '*.apk' | Sort-Object Name)
        if ($found.Count -eq 0) { Stop-Unjudged "no .apk file in folder $a" }
        foreach ($f in $found) { $apks.Add($f.FullName) }
    }
    elseif ($apkIsFile[$i]) { $apks.Add((Resolve-SzaFileDoRealPath -Path $a)) }
    else { Stop-Unjudged "no such file or folder: $a" }
}

$recordLines = [System.Collections.Generic.List[string]]::new()
$recordIsFile = @(Test-SzaFileDoPaths -Path @($recordArgs) -PathType Leaf)
for ($i = 0; $i -lt @($recordArgs).Count; $i++) {
    $r = @($recordArgs)[$i]
    if (-not $recordIsFile[$i]) { Stop-Unjudged "no such record file: $r" }
    foreach ($l in @(Get-SzaFileDoTextLines -Path (Resolve-SzaFileDoRealPath -Path $r))) { $recordLines.Add($l) }
}

function Find-SdkTool {
    param([string]$Dir, [string[]]$Names)
    $candidates = @(foreach ($n in $Names) { Join-Path $Dir $n })
    $isFile = @(Test-SzaFileDoPaths -Path $candidates -PathType Leaf)
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        if ($isFile[$i]) { return $candidates[$i] }
    }
    return $null
}

$aapt2Names = @('aapt2.exe', 'aapt2.cmd', 'aapt2')
$signerNames = @('apksigner.bat', 'apksigner.cmd', 'apksigner')
$toolDirs = @()
if ($BuildTools) { $toolDirs = @($BuildTools) }
else {
    $sdks = @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT)
    if ($env:LOCALAPPDATA) { $sdks += (Join-Path $env:LOCALAPPDATA 'Android/Sdk') }
    $sdks += @((Join-Path $HOME 'Android/Sdk'), (Join-Path $HOME 'Library/Android/sdk'))
    $btDirs = @(foreach ($s in $sdks) { if ($s) { Join-Path $s 'build-tools' } })
    $btExists = @(Test-SzaFileDoPaths -Path $btDirs -PathType Container)
    for ($i = 0; $i -lt $btDirs.Count; $i++) {
        $bt = $btDirs[$i]
        if (-not $btExists[$i]) { continue }
        $toolDirs += @(Get-SzaFileDoChildDirectories -Path $bt |
                Sort-Object { $n = [IO.Path]::GetFileName($_); $v = $null; if ([version]::TryParse(($n -replace '-.*$', ''), [ref]$v)) { $v } else { [version]'0.0' } } -Descending)
    }
}
$aapt2 = $null; $apksigner = $null
foreach ($d in $toolDirs) {
    $a2 = Find-SdkTool $d $aapt2Names; $as = Find-SdkTool $d $signerNames
    if ($a2 -and $as) { $aapt2 = $a2; $apksigner = $as; break }
}
if (-not $aapt2) { Stop-Unjudged 'aapt2 and apksigner not found; pass -BuildTools <sdk>/build-tools/<version>' }

function Test-Recorded {
    param([string]$Package, [string]$Sha256)
    $pkg = '(?<![A-Za-z0-9_.])' + [regex]::Escape($Package) + '(?![A-Za-z0-9_]|\.[A-Za-z0-9_])'
    $hex = '(?i)(?<![0-9a-f:])' + ((($Sha256 -split '(..)') | Where-Object { $_ }) -join ':?') + '(?![0-9a-f:])'
    foreach ($l in $recordLines) {
        if ($l -notmatch $pkg -or $l -notmatch $hex) { continue }
        if ($l -cmatch '\bVerified\b' -and $l -notmatch '(?i)\bnot\s+verified\b') { return $true }
    }
    return $false
}

$failed = 0
$hinted = [System.Collections.Generic.HashSet[string]]::new()
foreach ($file in $apks) {
    $name = [IO.Path]::GetFileName($file)
    $out = @(& $aapt2 dump packagename $file 2>&1 | ForEach-Object { "$_" })
    if ($LASTEXITCODE -ne 0) { Stop-Unjudged "aapt2 could not read $name`: $($out -join ' ')" }
    $package = @($out | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$' }) | Select-Object -First 1
    if (-not $package) { Stop-Unjudged "aapt2 printed no package name for $name" }

    $out = @(& $apksigner verify --print-certs $file 2>&1 | ForEach-Object { "$_" })
    if ($LASTEXITCODE -ne 0) {
        Write-Host "FAIL: $name ($package) does not verify: $($out -join ' ')"
        $failed++
        continue
    }
    $certs = @($out | Where-Object { $_ -notmatch '(?i)source stamp' } |
            ForEach-Object { if ($_ -match '(?i)certificate SHA-256 digest:\s*([0-9a-f]{64})\b') { $Matches[1].ToLowerInvariant() } } |
            Select-Object -Unique)
    if ($certs.Count -eq 0) { Stop-Unjudged "apksigner printed no signer certificate for $name" }

    foreach ($c in $certs) {
        $shown = ((($c.ToUpperInvariant() -split '(..)') | Where-Object { $_ }) -join ':')
        if (Test-Recorded $package $c) { Write-Host "PASS: $name  $package  $shown"; continue }
        $failed++
        Write-Host "FAIL: $name  $package  $shown is not recorded as Verified"
        if (-not $hinted.Add("$package $c")) { continue }
        Write-Host "      Read Play Console > Manage account > Android developer verification > $package. When the key is missing there,"
        Write-Host "      add it (Add key > SHA-256 fingerprint). When the page shows it Verified, add this row to the Play record:"
        Write-Host "      | ``$package`` | ``$shown`` | Verified | <date read> |"
    }
}

if ($failed -gt 0) {
    Write-Host "check-android-registration: FAIL - $failed finding(s) in $($apks.Count) APK file(s); do not offer them outside Google Play"
    exit 1
}
Write-Host "check-android-registration: PASS - $($apks.Count) APK file(s), every package and signing key is recorded as Verified"
exit 0
