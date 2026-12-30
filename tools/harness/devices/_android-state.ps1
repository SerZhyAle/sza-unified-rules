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

function ConvertFrom-AndroidMediaVolumeOutput {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $m = [regex]::Match($Text, '(?i)\bvolume\s+is\s+(\d+)\s+in\s+range\s*\[\s*\d+\s*\.\.\s*\d+\s*\]')
    if ($m.Success) { return [int]$m.Groups[1].Value }
    $trimmed = $Text.Trim()
    if ($trimmed -match '^\d+$') { return [int]$trimmed }
    return $null
}

function Get-AndroidMediaVolumeReadCommands {
    return @(
        [pscustomobject]@{ source = 'cmd-media_session'; args = @('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--get') }
        [pscustomobject]@{ source = 'media-volume'; args = @('shell', 'media', 'volume', '--stream', '3', '--get') }
        [pscustomobject]@{ source = 'settings-system'; args = @('shell', 'settings', 'get', 'system', 'volume_music_speaker') }
    )
}

function Get-AndroidMediaVolumeSetCommands {
    param([Parameter(Mandatory)][int]$Volume)
    if ($Volume -lt 0) { throw "android-state: media volume must be non-negative (got $Volume)" }
    return @(
        [pscustomobject]@{ source = 'cmd-media_session'; args = @('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--set', "$Volume") }
        [pscustomobject]@{ source = 'media-volume'; args = @('shell', 'media', 'volume', '--stream', '3', '--set', "$Volume") }
    )
}

function Invoke-AndroidMediaVolumeStep {
    param(
        [Parameter(Mandatory)][string[]]$AdbArgs,
        [scriptblock]$InvokeAdbCommand = $null,
        [string]$AdbPath = '',
        [string]$Serial = '',
        [int]$TimeoutMs = 5000
    )
    if ($null -ne $InvokeAdbCommand) {
        $rawRes = & $InvokeAdbCommand $AdbArgs
        if ($rawRes -is [System.Collections.IDictionary]) {
            $ok = [bool]$rawRes['ok']
            $out = [string]$rawRes['output']
            return @{ ok = $ok; output = $out }
        }
        if ($null -ne $rawRes -and $rawRes.PSObject.Properties['ok']) {
            $outProp = if ($rawRes.PSObject.Properties['output']) { [string]$rawRes.output } else { '' }
            return @{ ok = [bool]$rawRes.ok; output = $outProp }
        }
        $lines = @($rawRes | ForEach-Object { "$_" })
        return @{ ok = $true; output = ($lines -join "`n") }
    }
    if (-not (Test-Path -LiteralPath 'Function:\Invoke-AndroidAdbBounded')) {
        . (Join-Path $PSScriptRoot '_android-core.ps1')
    }
    $r = Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $Serial -AdbArgs $AdbArgs -TimeoutMs $TimeoutMs -IncludeStderr
    return @{ ok = [bool]$r.Ok; output = [string]$r.Output }
}

function Read-AndroidMediaVolume {
    [CmdletBinding(DefaultParameterSetName = 'ByAdb')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'ByInvoker')][scriptblock]$InvokeAdbCommand,
        [Parameter(Mandatory, ParameterSetName = 'ByAdb')][string]$AdbPath,
        [Parameter(Mandatory, ParameterSetName = 'ByAdb')][string]$Serial,
        [Parameter(ParameterSetName = 'ByAdb')][int]$TimeoutMs = 5000
    )
    $lastRaw = ''
    foreach ($step in @(Get-AndroidMediaVolumeReadCommands)) {
        $res = if ($PSCmdlet.ParameterSetName -eq 'ByInvoker') {
            Invoke-AndroidMediaVolumeStep -AdbArgs $step.args -InvokeAdbCommand $InvokeAdbCommand
        }
        else {
            Invoke-AndroidMediaVolumeStep -AdbArgs $step.args -AdbPath $AdbPath -Serial $Serial -TimeoutMs $TimeoutMs
        }
        $text = [string]$res.output
        $lastRaw = $text
        if (-not $res.ok) { continue }
        $val = ConvertFrom-AndroidMediaVolumeOutput -Text $text
        if ($null -ne $val) {
            return [pscustomobject]@{ ok = $true; volume = [int]$val; source = $step.source; raw = $text }
        }
    }
    return [pscustomobject]@{ ok = $false; volume = $null; source = $null; raw = $lastRaw }
}

function Set-AndroidMediaVolume {
    [CmdletBinding(DefaultParameterSetName = 'ByAdb')]
    param(
        [Parameter(Mandatory)][int]$Volume,
        [Parameter(Mandatory, ParameterSetName = 'ByInvoker')][scriptblock]$InvokeAdbCommand,
        [Parameter(Mandatory, ParameterSetName = 'ByAdb')][string]$AdbPath,
        [Parameter(Mandatory, ParameterSetName = 'ByAdb')][string]$Serial,
        [Parameter(ParameterSetName = 'ByAdb')][int]$TimeoutMs = 5000
    )
    if ($Volume -lt 0) { throw "android-state: media volume must be non-negative (got $Volume)" }
    $lastRaw = ''
    $errPattern = "(?i)(?:Can't find service|Unknown command|not found|SecurityException|Exception occurred|Error:)"
    foreach ($step in @(Get-AndroidMediaVolumeSetCommands -Volume $Volume)) {
        $res = if ($PSCmdlet.ParameterSetName -eq 'ByInvoker') {
            Invoke-AndroidMediaVolumeStep -AdbArgs $step.args -InvokeAdbCommand $InvokeAdbCommand
        }
        else {
            Invoke-AndroidMediaVolumeStep -AdbArgs $step.args -AdbPath $AdbPath -Serial $Serial -TimeoutMs $TimeoutMs
        }
        $text = [string]$res.output
        $lastRaw = $text
        if (-not $res.ok -or $text -match $errPattern) { continue }
        $readBack = if ($PSCmdlet.ParameterSetName -eq 'ByInvoker') {
            Read-AndroidMediaVolume -InvokeAdbCommand $InvokeAdbCommand
        }
        else {
            Read-AndroidMediaVolume -AdbPath $AdbPath -Serial $Serial -TimeoutMs $TimeoutMs
        }
        if ($readBack.ok -and $readBack.volume -eq $Volume) {
            return [pscustomobject]@{ ok = $true; volume = [int]$readBack.volume; source = $step.source; readSource = $readBack.source; raw = $text }
        }
    }
    $final = if ($PSCmdlet.ParameterSetName -eq 'ByInvoker') {
        Read-AndroidMediaVolume -InvokeAdbCommand $InvokeAdbCommand
    }
    else {
        Read-AndroidMediaVolume -AdbPath $AdbPath -Serial $Serial -TimeoutMs $TimeoutMs
    }
    return [pscustomobject]@{
        ok         = [bool]($final.ok -and $final.volume -eq $Volume)
        volume     = $final.volume
        source     = $null
        readSource = $final.source
        raw        = $lastRaw
    }
}

function Test-AndroidVolumeKey {
    param([AllowEmptyString()][AllowNull()][string]$Key)
    if ([string]::IsNullOrWhiteSpace($Key)) {
        return [pscustomobject]@{ isVolume = $false; raises = $false; reason = '' }
    }
    $k = $Key.Trim().Trim('"', "'").ToUpperInvariant()
    if ($k -match '^\d+$') {
        $code = [int]$k
        if ($code -eq 24) {
            return [pscustomobject]@{ isVolume = $true; raises = $true; reason = 'volume-up key raises media volume' }
        }
        if ($code -eq 164) {
            return [pscustomobject]@{ isVolume = $true; raises = $true; reason = 'volume-mute key toggles mute and can unmute media audio' }
        }
        if ($code -eq 25) {
            return [pscustomobject]@{ isVolume = $true; raises = $false; reason = 'volume-down key lowers volume' }
        }
        return [pscustomobject]@{ isVolume = $false; raises = $false; reason = '' }
    }
    switch ($k) {
        { $_ -in @('KEYCODE_VOLUME_UP', 'VOLUME_UP') } {
            return [pscustomobject]@{ isVolume = $true; raises = $true; reason = 'volume-up key raises media volume' }
        }
        { $_ -in @('KEYCODE_VOLUME_MUTE', 'VOLUME_MUTE') } {
            return [pscustomobject]@{ isVolume = $true; raises = $true; reason = 'volume-mute key toggles mute and can unmute media audio' }
        }
        { $_ -in @('KEYCODE_VOLUME_DOWN', 'VOLUME_DOWN') } {
            return [pscustomobject]@{ isVolume = $true; raises = $false; reason = 'volume-down key lowers volume' }
        }
    }
    return [pscustomobject]@{ isVolume = $false; raises = $false; reason = '' }
}

function Test-AndroidVolumeShellSegment {
    param([string]$Segment)
    # A device-side path or an su/sh wrapper must not hide the command (same forms as guard-host-gui).
    $binPath = '^/(?:system/)?bin/'
    $s = $Segment.Trim() -replace $binPath, ''
    while ($s -match '^(?:(?:sh|su)(?:\s+(?!-c\b)\S+)*\s+-c|su\s+(?:0|root))\s+(?<inner>.+)$') {
        $inner = $Matches['inner'].Trim()
        if ($inner.Length -ge 2 -and (($inner.StartsWith('"') -and $inner.EndsWith('"')) -or ($inner.StartsWith("'") -and $inner.EndsWith("'")))) {
            $inner = $inner.Substring(1, $inner.Length - 2).Trim()
        }
        $s = $inner -replace $binPath, ''
    }
    if (-not $s) {
        return [pscustomobject]@{ isVolume = $false; mutates = $false; raises = $false; stream = $null; reason = '' }
    }

    # A. cmd media_session volume / media volume
    if ($s -match '^(?:cmd\s+media_session\s+volume|media\s+volume)(?:\s+(?<args>.*))?$') {
        $argsText = if ($Matches['args']) { $Matches['args'] } else { '' }
        $streamToken = '3'
        $sm = [regex]::Match($argsText, '(?i)--stream(?:=|\s+)(\S+)')
        if ($sm.Success) { $streamToken = $sm.Groups[1].Value.Trim('"', "'") }
        $isMusic = ($streamToken -in @('3', 'music', 'stream_music'))
        $streamName = if ($isMusic) { 'music' } else { $streamToken }

        $setMatch = [regex]::Match($argsText, '(?i)--set(?:=|\s+)(\S+)')
        $adjMatch = [regex]::Match($argsText, '(?i)--adj(?:=|\s+)(\S+)')
        if ($setMatch.Success -or $adjMatch.Success) {
            if (-not $isMusic) {
                return [pscustomobject]@{ isVolume = $true; mutates = $true; raises = $true; stream = $streamName; reason = "non-media stream '$streamToken' volume mutation is refused" }
            }
            if ($setMatch.Success) {
                $setVal = $setMatch.Groups[1].Value.Trim('"', "'")
                $parsed = 0
                if (-not [int]::TryParse($setVal, [ref]$parsed) -or $parsed -ne 0) {
                    return [pscustomobject]@{ isVolume = $true; mutates = $true; raises = $true; stream = 'music'; reason = "setting media volume to non-zero value '$setVal' is refused" }
                }
            }
            if ($adjMatch.Success) {
                $adjVal = $adjMatch.Groups[1].Value.Trim('"', "'")
                if ($adjVal -ine 'lower') {
                    return [pscustomobject]@{ isVolume = $true; mutates = $true; raises = $true; stream = 'music'; reason = "adjusting media volume with '--adj $adjVal' is refused" }
                }
            }
            return [pscustomobject]@{ isVolume = $true; mutates = $true; raises = $false; stream = 'music'; reason = 'safe stream-3 mute/lower command' }
        }
        return [pscustomobject]@{ isVolume = $true; mutates = $false; raises = $false; stream = $streamName; reason = 'read-only volume query' }
    }

    # B. settings [--user X] (put|delete|get) system volume_*
    $setg = [regex]::Match($s, '^settings(?:\s+--user\s+\S+)?\s+(put|delete|get)\s+system\s+(volume_\S+)(?:\s+(\S+))?', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($setg.Success) {
        $action = $setg.Groups[1].Value.ToLowerInvariant()
        $key = $setg.Groups[2].Value.Trim('"', "'")
        $val = if ($setg.Groups[3].Success) { $setg.Groups[3].Value.Trim('"', "'") } else { '' }
        $isMusic = ($key -match '(?i)^volume_music(?:_|$)')
        $streamName = if ($isMusic) { 'music' } else { $key }
        if ($action -eq 'get') {
            return [pscustomobject]@{ isVolume = $true; mutates = $false; raises = $false; stream = $streamName; reason = 'read-only volume settings query' }
        }
        if ($action -eq 'delete') {
            return [pscustomobject]@{ isVolume = $true; mutates = $true; raises = $true; stream = $streamName; reason = "deleting system volume setting '$key' can restore non-zero default" }
        }
        if (-not $isMusic) {
            return [pscustomobject]@{ isVolume = $true; mutates = $true; raises = $true; stream = $streamName; reason = "non-media volume setting '$key' mutation is refused" }
        }
        $parsed = 0
        if ([int]::TryParse($val, [ref]$parsed) -and $parsed -eq 0) {
            return [pscustomobject]@{ isVolume = $true; mutates = $true; raises = $false; stream = 'music'; reason = 'safe media volume setting mute' }
        }
        return [pscustomobject]@{ isVolume = $true; mutates = $true; raises = $true; stream = 'music'; reason = "setting '$key' to non-zero value '$val' is refused" }
    }

    # C. input ... keyevent <args>
    $inp = [regex]::Match($s, '^input(?:\s+-d\s+\S+)?(?:\s+(?:keyboard|dpad|gamepad|touchscreen|trackball|stylus|touchpad|touchnavigation|joystick))?\s+keyevent\s+(?<args>.+)$', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($inp.Success) {
        $foundVol = $null
        $tokens = @($inp.Groups['args'].Value -split '\s+' | Where-Object { $_ })
        foreach ($tok in $tokens) {
            $clean = $tok.Trim('"', "'")
            if ($clean -in @('--longpress', '--doubletap', '--async')) { continue }
            $vk = Test-AndroidVolumeKey -Key $clean
            if ($vk.isVolume) {
                if ($vk.raises) {
                    return [pscustomobject]@{ isVolume = $true; mutates = $true; raises = $true; stream = 'music'; reason = $vk.reason }
                }
                if ($null -eq $foundVol) { $foundVol = $vk }
            }
        }
        if ($null -ne $foundVol) {
            return [pscustomobject]@{ isVolume = $true; mutates = $true; raises = $false; stream = 'music'; reason = $foundVol.reason }
        }
    }

    return [pscustomobject]@{ isVolume = $false; mutates = $false; raises = $false; stream = $null; reason = '' }
}

function Test-AndroidVolumeShellCommand {
    param([AllowEmptyString()][AllowNull()][string]$Command)
    if ([string]::IsNullOrWhiteSpace($Command)) {
        return [pscustomobject]@{ isVolume = $false; mutates = $false; raises = $false; stream = $null; reason = '' }
    }
    $segments = @($Command -split '(?:\r?\n|&&|\|\||[;|])' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $bestMutate = $null
    $bestVol = $null
    foreach ($seg in $segments) {
        $res = Test-AndroidVolumeShellSegment -Segment $seg
        if ($res.raises) { return $res }
        if ($res.mutates -and $null -eq $bestMutate) { $bestMutate = $res }
        if ($res.isVolume -and $null -eq $bestVol) { $bestVol = $res }
    }
    if ($null -ne $bestMutate) { return $bestMutate }
    if ($null -ne $bestVol) { return $bestVol }
    return [pscustomobject]@{ isVolume = $false; mutates = $false; raises = $false; stream = $null; reason = '' }
}

function ConvertFrom-AndroidShellMutation {
    param([Parameter(Mandatory)][string]$Command)
    $vol = Test-AndroidVolumeShellCommand -Command $Command
    if ($vol.isVolume) {
        if ($vol.mutates -and $vol.stream -eq 'music') {
            return [pscustomobject]@{ Key = 'volume.music' }
        }
        return $null
    }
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
        '^volume\.music$' { return , @('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--get') }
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
    if ($Key -eq 'volume.music') { return (ConvertFrom-AndroidMediaVolumeOutput -Text $Text) }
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
        '^volume\.music$' {
            $target = 0
            $parsed = 0
            if ($null -ne $Original -and [int]::TryParse("$Original", [ref]$parsed) -and $parsed -ge 0) {
                $target = $parsed
            }
            return , @('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--set', "$target")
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
        packages       = @()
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
    if (-not $doc.Contains('packages')) { $doc['packages'] = @() }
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
        [AllowNull()]$Original,
        [AllowEmptyString()][string]$Policy = ''
    )
    if ($Journal.entries.Contains($Key)) { return $false }
    $entry = [ordered]@{ original = $Original; recorded = (Get-Date).ToString('o') }
    if (-not [string]::IsNullOrWhiteSpace($Policy)) {
        $entry['policy'] = $Policy
    }
    $Journal.entries[$Key] = $entry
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

function Add-AndroidTrackedPackage {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Journal,
        [AllowEmptyString()][string]$PackageName
    )
    if ([string]::IsNullOrWhiteSpace($PackageName)) { return $false }
    $pkg = $PackageName.Trim()
    if ($pkg -cnotmatch '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$') { return $false }
    if (-not $Journal.Contains('packages')) { $Journal['packages'] = @() }
    $list = @($Journal.packages)
    if ($list -ccontains $pkg) { return $false }
    $Journal.packages = @($list + $pkg)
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
