#requires -Version 7.0
<#
.SYNOPSIS
    Device state journal, safe test-file cleanup, logcat filtering, and step error cursor helpers.

.DESCRIPTION
    Dot-sourced library. Pure functions over journal dictionaries, adb output text, and logcat lines
    so contract tests run without a connected device. Contains no product-specific literals.
#>

if (-not (Test-Path -LiteralPath 'Function:\Resolve-SzaFileDoCli')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

function ConvertFrom-AndroidWmOverrideOutput {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $m = [regex]::Match($Text, '(?m)^\s*Override\s+(?:density|size)\s*:\s*(\S+)\s*$')
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

function ConvertFrom-AndroidSettingsValue {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if ($null -eq $Text) { return $null }
    $v = $Text.Trim()
    if ($v -eq '' -or $v -eq 'null') { return $null }
    return $v
}

function ConvertFrom-AndroidNightModeOutput {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $m = [regex]::Match($Text, '(?i)Night mode:\s*(yes|no|auto)\b')
    if ($m.Success) { return $m.Groups[1].Value.ToLowerInvariant() }
    return $null
}

function ConvertFrom-AndroidAppLocalesOutput {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $m = [regex]::Match($Text, '\[(.*?)\]')
    if (-not $m.Success) { return $null }
    return ($m.Groups[1].Value -replace '\s+', '')
}

function ConvertFrom-AndroidShellMutation {
    param([Parameter(Mandatory)][string]$Command)
    $c = $Command.Trim()
    if ($c -match '^wm\s+density\s+\S+') { return [pscustomobject]@{ Key = 'wm.density' } }
    if ($c -match '^wm\s+size\s+\S+') { return [pscustomobject]@{ Key = 'wm.size' } }
    $m = [regex]::Match($c, '^settings\s+(?:put|delete)\s+(system|secure|global)\s+(\S+)')
    if ($m.Success) {
        return [pscustomobject]@{ Key = "settings.$($m.Groups[1].Value).$($m.Groups[2].Value)" }
    }
    if ($c -match '^cmd\s+uimode\s+night\s+\S+') { return [pscustomobject]@{ Key = 'uimode.night' } }
    $loc = [regex]::Match($c, '^cmd\s+locale\s+set-app-locales\s+(\S+)')
    if ($loc.Success) { return [pscustomobject]@{ Key = "applocale.$($loc.Groups[1].Value)" } }
    return $null
}

function Get-AndroidStateReadCommand {
    param([Parameter(Mandatory)][string]$Key)
    switch -Regex ($Key) {
        '^wm\.density$' { return , @('shell', 'wm', 'density') }
        '^wm\.size$' { return , @('shell', 'wm', 'size') }
        '^settings\.(system|secure|global)\.(.+)$' { return , @('shell', 'settings', 'get', $Matches[1], $Matches[2]) }
        '^uimode\.night$' { return , @('shell', 'cmd', 'uimode', 'night') }
        '^applocale\.(.+)$' { return , @('shell', 'cmd', 'locale', 'get-app-locales', $Matches[1]) }
    }
    throw "android-state: no read command for key '$Key'"
}

function ConvertFrom-AndroidStateReading {
    param(
        [Parameter(Mandatory)][string]$Key,
        [AllowEmptyString()][AllowNull()][string]$Text
    )
    if ($Key -like 'wm.*') { return (ConvertFrom-AndroidWmOverrideOutput -Text $Text) }
    if ($Key -eq 'uimode.night') { return (ConvertFrom-AndroidNightModeOutput -Text $Text) }
    if ($Key -like 'applocale.*') { return (ConvertFrom-AndroidAppLocalesOutput -Text $Text) }
    return (ConvertFrom-AndroidSettingsValue -Text $Text)
}

function Get-AndroidStateRestoreCommand {
    param(
        [Parameter(Mandatory)][string]$Key,
        [AllowNull()]$Original
    )
    switch -Regex ($Key) {
        '^wm\.(density|size)$' {
            $what = $Matches[1]
            if ($null -eq $Original) { return , @('shell', 'wm', $what, 'reset') }
            return , @('shell', 'wm', $what, "$Original")
        }
        '^settings\.(system|secure|global)\.(.+)$' {
            if ($null -eq $Original) { return , @('shell', 'settings', 'delete', $Matches[1], $Matches[2]) }
            return , @('shell', 'settings', 'put', $Matches[1], $Matches[2], "$Original")
        }
        '^uimode\.night$' {
            $val = if ($Original -in 'yes', 'no', 'auto') { "$Original" } else { 'no' }
            return , @('shell', 'cmd', 'uimode', 'night', $val)
        }
        '^applocale\.(.+)$' {
            $pkg = $Matches[1]
            if ([string]::IsNullOrWhiteSpace("$Original")) {
                return , @('shell', 'cmd', 'locale', 'set-app-locales', $pkg, '--locales', '')
            }
            return , @('shell', 'cmd', 'locale', 'set-app-locales', $pkg, '--locales', "$Original")
        }
    }
    throw "android-state: no restore command for key '$Key'"
}

function New-AndroidStateJournal {
    param([Parameter(Mandatory)][string]$Serial)
    return [ordered]@{
        serial         = $Serial
        created        = (Get-Date).ToString('o')
        entries        = [ordered]@{}
        pushedFiles    = @()
        leaseKeysOwned = @()
    }
}

function Read-AndroidStateJournal {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-SzaFileDoPath -Path $Path)) { return $null }
    $raw = Get-SzaFileDoText -Path $Path
    $doc = $raw | ConvertFrom-Json -AsHashtable
    if (-not $doc.Contains('entries')) { $doc['entries'] = [ordered]@{} }
    if (-not $doc.Contains('pushedFiles')) { $doc['pushedFiles'] = @() }
    if (-not $doc.Contains('leaseKeysOwned')) { $doc['leaseKeysOwned'] = @() }
    return $doc
}

function Write-AndroidStateJournal {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Journal
    )
    $dir = Split-Path -Parent $Path
    if ($dir) { New-SzaFileDoDirectory -Path $dir -Permanent }
    Set-SzaFileDoText -Path $Path -Content (($Journal | ConvertTo-Json -Depth 8) + [Environment]::NewLine) -Replace
}

function Add-AndroidStateOriginal {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Journal,
        [Parameter(Mandatory)][string]$Key,
        [AllowNull()]$Original
    )
    if ($Journal.entries.Contains($Key)) { return $false }
    $Journal.entries[$Key] = [ordered]@{ original = $Original; recorded = (Get-Date).ToString('o') }
    return $true
}

function Compare-AndroidStateScalar {
    param(
        [AllowNull()]$Original,
        [AllowNull()]$Current
    )
    if ($null -eq $Original -and $null -eq $Current) { return $false }
    if ($null -eq $Original -or $null -eq $Current) { return $true }
    return ("$Original" -cne "$Current")
}

function Compare-AndroidStateFiles {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Recorded,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Current
    )
    $drift = [System.Collections.Generic.List[object]]::new()
    foreach ($name in @($Recorded.Keys | Sort-Object)) {
        if (-not $Current.Contains($name) -or $Current[$name] -ne $Recorded[$name]) {
            $drift.Add([pscustomobject]@{ Name = $name; Action = 'restore' })
        }
    }
    foreach ($name in @($Current.Keys | Sort-Object)) {
        if (-not $Recorded.Contains($name)) {
            $drift.Add([pscustomobject]@{ Name = $name; Action = 'remove' })
        }
    }
    return $drift.ToArray()
}

function Get-AndroidSha256Hex {
    param([Parameter(Mandatory)][byte[]]$Bytes)
    return ([System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Bytes))).ToLowerInvariant()
}

function Test-AndroidSafeCleanupPath {
    <#
    .SYNOPSIS
        True only for non-traversal paths strictly inside /sdcard/, /storage/emulated/0/, or /data/local/tmp/.
    #>
    param([AllowEmptyString()][string]$RemotePath)
    if ([string]::IsNullOrWhiteSpace($RemotePath)) { return $false }
    $norm = ($RemotePath.Trim() -replace '/+', '/')
    if ($norm -match '(^|/)\.\.(/|$)') { return $false }
    return ($norm -match '^(/sdcard|/storage/emulated/0|/data/local/tmp)/[^/\s].*$')
}

function Add-AndroidTrackedRemoteFile {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Journal,
        [Parameter(Mandatory)][string]$RemotePath
    )
    if (-not (Test-AndroidSafeCleanupPath $RemotePath)) { return $false }
    $norm = ($RemotePath.Trim() -replace '/+', '/')
    $list = @($Journal.pushedFiles)
    if ($list -contains $norm) { return $false }
    $Journal.pushedFiles = @($list + $norm)
    return $true
}

# ---------- logcat filtering & step cursor ----------

$script:AndroidLogThreadtimePattern =
    '^\s*(?<ts>\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2}\.\d+)\s+(?<pid>\d+)\s+\d+\s+(?<lvl>[VDIWEF])\s'

function Get-AndroidLogLineTimestamp {
    param([AllowEmptyString()][string]$Line)
    if ($Line -match $script:AndroidLogThreadtimePattern) {
        return $Matches['ts']
    }
    return $null
}

function Select-AndroidLogLinesAfter {
    param(
        [AllowEmptyCollection()][string[]]$Lines = @(),
        [AllowEmptyString()][string]$Cursor = ''
    )
    if ([string]::IsNullOrWhiteSpace($Cursor)) { return @($Lines) }
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $Lines) {
        $ts = Get-AndroidLogLineTimestamp $line
        if ($null -ne $ts -and [string]::CompareOrdinal($ts, $Cursor) -gt 0) {
            $out.Add($line)
        }
    }
    return @($out.ToArray())
}

function Get-AndroidAppPidsFromLog {
    param(
        [AllowEmptyCollection()][string[]]$Lines = @(),
        [Parameter(Mandatory)][string]$BasePackage
    )
    $pattern = 'Start proc (?<p>\d+):' + [regex]::Escape($BasePackage)
    $found = [System.Collections.Generic.List[int]]::new()
    foreach ($line in $Lines) {
        if ($line -match $pattern) {
            $val = [int]$Matches['p']
            if (-not $found.Contains($val)) { $found.Add($val) }
        }
    }
    return $found.ToArray()
}

function Select-AndroidAppLogLines {
    param(
        [AllowEmptyCollection()][string[]]$Lines = @(),
        [AllowEmptyCollection()][int[]]$AppPids = @(),
        [AllowEmptyCollection()][string[]]$TextPatterns = @()
    )
    $pidSet = @{}
    foreach ($p in $AppPids) { $pidSet[$p] = $true }
    $kept = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $Lines) {
        $keep = $false
        if ($line -match $script:AndroidLogThreadtimePattern) {
            $keep = $pidSet.ContainsKey([int]$Matches['pid'])
        }
        if (-not $keep) {
            foreach ($pat in $TextPatterns) {
                if ($pat -and ($line -match $pat)) { $keep = $true; break }
            }
        }
        if ($keep) { $kept.Add($line) }
    }
    return $kept.ToArray()
}

function Select-AndroidAppErrorLines {
    param([AllowEmptyCollection()][string[]]$Lines = @())
    $errs = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $Lines) {
        if ($line -match '^\s*\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2}\.\d+\s+\d+\s+\d+\s+[EF]\s' -or
            $line -match 'FATAL EXCEPTION|ANR in |AndroidRuntime:') {
            $errs.Add($line)
        }
    }
    return $errs.ToArray()
}

function Measure-AndroidLogFilterCoverage {
    param(
        [AllowEmptyCollection()][string[]]$RawLines = @(),
        [AllowEmptyCollection()][string[]]$KeptLines = @(),
        [Parameter(Mandatory)][string]$Pattern
    )
    $rawMatched = @($RawLines | Where-Object { $_ -match $Pattern }).Count
    $keptMatched = @($KeptLines | Where-Object { $_ -match $Pattern }).Count
    return [pscustomobject]@{
        rawMatched  = $rawMatched
        keptMatched = $keptMatched
        suppressed  = $rawMatched - $keptMatched
    }
}

function Read-AndroidStepCursor {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-SzaFileDoPath -Path $Path)) { return @{ runStart = ''; lastStep = '' } }
    try {
        $doc = (Get-SzaFileDoText -Path $Path) | ConvertFrom-Json
        return @{
            runStart = [string]$doc.runStart
            lastStep = [string]$doc.lastStep
        }
    }
    catch {
        return @{ runStart = ''; lastStep = '' }
    }
}

function Write-AndroidStepCursor {
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][string]$RunStart = '',
        [AllowEmptyString()][string]$LastStep = ''
    )
    $dir = Split-Path -Parent $Path
    if ($dir) { New-SzaFileDoDirectory -Path $dir -Permanent }
    Set-SzaFileDoText -Path $Path -Content (([ordered]@{ runStart = $RunStart; lastStep = $LastStep; updated = (Get-Date).ToString('o') } | ConvertTo-Json -Compress) + [Environment]::NewLine) -Replace
}
