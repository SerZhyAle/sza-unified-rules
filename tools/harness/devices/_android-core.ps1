#requires -Version 7.0
<#
.SYNOPSIS
    Core Android adb, device selection, lease-key, protection, and profile helpers for android-device.ps1.

.DESCRIPTION
    Dot-sourced library. Defines functions only, sets no $ErrorActionPreference or StrictMode, and prints
    nothing at load time. Reads project configuration from `.sza-profile.json` (`android` block,
    HARNESS-PROFILE rule 20) via `_profile.ps1` so no product coordinate or module name lives here.
#>

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
# A caller that already has it keeps its own copy and that copy's state.
if (-not (Test-SzaFunction Stop-SzaFileDoProcess)) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }
function Find-AndroidAdb {
    <#
    .SYNOPSIS
        Locates adb.exe via SZA_ANDROID_ADB, ANDROID_HOME/ANDROID_SDK_ROOT, PATH, and the standard SDK path.
    #>
    $override = $env:SZA_ANDROID_ADB
    if (-not [string]::IsNullOrWhiteSpace($override)) {
        if ($override.StartsWith('function:', [System.StringComparison]::OrdinalIgnoreCase)) {
            $fnName = $override.Substring(9)
            if (Test-SzaFunction $fnName) { return $fnName }
            return $null
        }
        if (Test-SzaFileDoPath -Path $override -PathType Leaf) { return $override }
        return $null
    }
    $candidates = @(@($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT) | Where-Object { $_ } | ForEach-Object { Join-Path $_ 'platform-tools\adb.exe' })
    $found = @(if ($candidates.Count) { Test-SzaFileDoPaths -Path $candidates -PathType Leaf })
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        if ($found[$i]) { return $candidates[$i] }
    }
    $onPath = Find-SzaFileDoProgram -Name 'adb'
    if ($onPath) { return $onPath }

    if ($env:LOCALAPPDATA) {
        $known = Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'
        if (Test-SzaFileDoPath -Path $known -PathType Leaf) { return $known }
    }
    return $null
}

function Start-AndroidAdbServerDetached {
    <#
    .SYNOPSIS
        Starts the adb server with redirected file handles so a forked daemon never holds the caller's stdout pipe.
    #>
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [int]$TimeoutMs = 20000
    )
    if ($env:SZA_ANDROID_SKIP_START_SERVER -eq '1') { return }
    $outFile = [System.IO.Path]::GetTempFileName()
    $errFile = [System.IO.Path]::GetTempFileName()
    try {
        $proc = Start-Process -FilePath $AdbPath -ArgumentList 'start-server' -NoNewWindow -PassThru `
            -RedirectStandardOutput $outFile -RedirectStandardError $errFile
        if (-not (Wait-SzaFileDoPid -ProcessId $proc.Id -Timeout "${TimeoutMs}ms")) {
            try { $proc.Kill() } catch { }
        }
    }
    catch {
        # Best-effort safeguard; subsequent adb calls report connection errors cleanly.
    }
    finally {
        Remove-SzaFileDoItem -Path $outFile -Permanent -NoUndo -IgnoreErrors
        Remove-SzaFileDoItem -Path $errFile -Permanent -NoUndo -IgnoreErrors
    }
}

function Get-AndroidAdbTimeoutMs {
    <#
    .SYNOPSIS
        Default limit of one adb call; install, pull, push and logcat get the longer transfer limit.
    #>
    param([string[]]$Arguments)
    $at = if ($Arguments.Count -gt 2 -and $Arguments[0] -eq '-s') { 2 } else { 0 }
    $long = $Arguments[$at] -in 'install', 'pull', 'push', 'logcat'
    $override = if ($long) { $env:SZA_ANDROID_ADB_LONG_TIMEOUT_MS } else { $env:SZA_ANDROID_ADB_TIMEOUT_MS }
    $ms = 0
    if ([int]::TryParse($override, [ref]$ms) -and $ms -gt 0) { return $ms }
    if ($long) { return 300000 }
    return 60000
}

function Invoke-AndroidAdb {
    <#
    .SYNOPSIS
        The one way these scripts run adb: a time limit on every call, output as lines.
    .DESCRIPTION
        A call over its limit throws System.TimeoutException naming the command and the limit (-NoThrow returns
        TimedOut instead). Only the client process is killed: a tree kill would take down an adb server it forked.
        With _android-remote.ps1 loaded, a serial its state file marks remote goes to the emulator host's adb server;
        `emu` verbs do not cross the tunnel and run on the host.
    #>
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [Parameter(Mandatory)][AllowEmptyString()][string[]]$Arguments,
        [int]$TimeoutMs = 0,
        [switch]$IncludeStderr,
        [switch]$NoThrow
    )
    if ($Arguments.Count -gt 2 -and $Arguments[0] -eq '-s' -and $Arguments[1] -match '^emulator-\d+$' -and
        (Test-SzaFunction Get-AndroidRemoteEmulator) -and $null -ne ($remote = Get-AndroidRemoteEmulator -Serial $Arguments[1])) {
        if ($TimeoutMs -le 0) { $TimeoutMs = Get-AndroidAdbTimeoutMs -Arguments $Arguments }
        if ($Arguments[2] -eq 'emu') {
            $answer = Invoke-AndroidRemoteAdb -HostConfig $remote.host -Arguments $Arguments -TimeoutMs $TimeoutMs
            if ($answer.TimedOut -and -not $NoThrow) {
                throw [System.TimeoutException]::new("adb $($Arguments -join ' ') on $($remote.host.name) timed out after $TimeoutMs ms")
            }
            return $answer
        }
        $tunnel = Open-AndroidRemoteTunnel -HostConfig $remote.host
        if (-not $tunnel.ok) {
            return @{ ExitCode = 1; Lines = @(if ($IncludeStderr) { $tunnel.reason }); TimedOut = $false }
        }
        $Arguments = @(Get-AndroidRemoteAdbPrefix -HostConfig $remote.host) + $Arguments
    }
    if (Test-SzaFunction $AdbPath) {
        $raw = if ($IncludeStderr) { @(& $AdbPath @Arguments 2>&1) } else { @(& $AdbPath @Arguments 2>$null) }
        $code = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
        return @{ ExitCode = $code; Lines = @($raw | ForEach-Object { "$_" }); TimedOut = $false }
    }
    if ($TimeoutMs -le 0) { $TimeoutMs = Get-AndroidAdbTimeoutMs -Arguments $Arguments }
    $psi = [System.Diagnostics.ProcessStartInfo]::new($AdbPath)
    foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdout = $proc.StandardOutput.ReadToEndAsync()
    $stderr = $proc.StandardError.ReadToEndAsync()
    if (-not $proc.WaitForExit($TimeoutMs)) {
        try { $proc.Kill() } catch { }
        if ($NoThrow) { return @{ ExitCode = -1; Lines = @(); TimedOut = $true } }
        throw [System.TimeoutException]::new("adb $($Arguments -join ' ') timed out after $TimeoutMs ms")
    }
    $text = if ($stdout.Wait(2000)) { $stdout.Result } else { '' }
    if ($IncludeStderr -and $stderr.Wait(500) -and $stderr.Result) {
        if ($text -and -not $text.EndsWith("`n")) { $text += "`n" }
        $text += $stderr.Result
    }
    $text = $text -replace '\r?\n\z', ''
    $lines = if ($text) { @($text -split '\r?\n') } else { @() }
    return @{ ExitCode = $proc.ExitCode; Lines = $lines; TimedOut = $false }
}

function Invoke-AndroidAdbBounded {
    <#
    .SYNOPSIS
        Runs `adb -s <id> <args>` for a caller that handles a timeout itself.
    #>
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][AllowEmptyString()][string[]]$AdbArgs,
        [int]$TimeoutMs = 10000,
        [switch]$IncludeStderr
    )
    $res = Invoke-AndroidAdb -AdbPath $AdbPath -Arguments (@('-s', $Id) + $AdbArgs) -TimeoutMs $TimeoutMs -IncludeStderr:$IncludeStderr -NoThrow
    return @{ Ok = (-not $res.TimedOut -and $res.ExitCode -eq 0); ExitCode = $res.ExitCode; Output = ($res.Lines -join "`n"); TimedOut = $res.TimedOut }
}

function Get-AndroidDeviceLines {
    <#
    .SYNOPSIS
        The `<serial>TAB<state>` lines of `adb devices`, with the emulators the state file marks remote.
    #>
    param([Parameter(Mandatory)][string]$AdbPath)
    $res = Invoke-AndroidAdb -AdbPath $AdbPath -Arguments @('devices')
    if ($res.ExitCode -ne 0) { throw "adb devices returned exit $($res.ExitCode)" }
    $lines = @($res.Lines | Where-Object { $_ -match '^\S[^\t]*\t' })
    $state = if (Test-SzaFunction Get-AndroidRemoteState) { Get-AndroidRemoteState } else { $null }
    if ($null -eq $state) { return $lines }
    # A recorded serial names the remote emulator only, as in Invoke-AndroidAdb.
    $recorded = @($state.avds.Values | ForEach-Object { "emulator-$($_['port'])" })
    $there = @(Get-AndroidRemoteDeviceLines -AdbPath $AdbPath -HostConfig $state.host)
    return @($lines | Where-Object { ($_ -split "`t")[0] -notin $recorded }) + @($there | Where-Object { ($_ -split "`t")[0] -in $recorded })
}

function Get-AndroidOnlineDevices {
    <#
    .SYNOPSIS
        Returns serials of all online adb targets (`device` state), splitting strictly on TAB.
    #>
    param([Parameter(Mandatory)][string]$AdbPath)
    $devs = foreach ($line in @(Get-AndroidDeviceLines -AdbPath $AdbPath)) {
        $parts = ($line -split "`t", 2) | Where-Object { $_ }
        if ($parts.Count -ge 2 -and $parts[1].Trim() -eq 'device') { $parts[0].Trim() }
    }
    return @($devs)
}

function Get-AndroidDeviceFormFactor {
    <#
    .SYNOPSIS
        Returns 'watch' or 'phone' from ro.build.characteristics.
    #>
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [Parameter(Mandatory)][string]$Serial
    )
    $chars = ''
    try {
        $chars = (Invoke-AndroidAdb -AdbPath $AdbPath -Arguments @('-s', $Serial, 'shell', 'getprop', 'ro.build.characteristics')).Lines -join ''
    }
    catch [System.TimeoutException] { throw }
    catch {
        $chars = ''
    }
    if ($chars -match '(^|,)\s*watch\s*($|,)') { return 'watch' }
    return 'phone'
}

function Get-AndroidHardwareSerial {
    <#
    .SYNOPSIS
        Reads ro.serialno (falling back to ro.boot.serialno) for physical devices.
    #>
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [Parameter(Mandatory)][string]$Serial
    )
    foreach ($prop in @('ro.serialno', 'ro.boot.serialno')) {
        $res = Invoke-AndroidAdb -AdbPath $AdbPath -Arguments @('-s', $Serial, 'shell', 'getprop', $prop)
        $val = ($res.Lines -join '').Trim()
        if ($res.ExitCode -eq 0 -and $val -cmatch '^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$' -and $val -ne 'unknown') {
            return $val
        }
    }
    return $null
}

function Get-AndroidAvdName {
    <#
    .SYNOPSIS
        Returns the AVD name of a running emulator serial, or $null.
    #>
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [Parameter(Mandatory)][string]$Serial
    )
    if ((Test-SzaFunction Get-AndroidRemoteEmulator) -and $null -ne ($remote = Get-AndroidRemoteEmulator -Serial $Serial)) { return $remote.avd }
    $res = Invoke-AndroidAdb -AdbPath $AdbPath -Arguments @('-s', $Serial, 'emu', 'avd', 'name')
    if ($res.ExitCode -ne 0) { return $null }
    $first = ($res.Lines | ForEach-Object { "$_".Trim() } | Where-Object { $_ -and $_ -ne 'OK' } | Select-Object -First 1)
    if ($first -cmatch '^[A-Za-z0-9._-]{1,92}$') { return $first }
    return $null
}

function Get-AndroidDeviceLeaseKeys {
    <#
    .SYNOPSIS
        Resolves machine-wide device-lease keys (avd:<name> for emulators; serial + aliases for physical hardware).
    #>
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [Parameter(Mandatory)][string]$Serial,
        [string[]]$OnlineSerials = @()
    )
    if ($Serial -match '^emulator-\d+$') {
        $avd = Get-AndroidAvdName -AdbPath $AdbPath -Serial $Serial
        if ($avd) { return @("avd:$avd") }
        return @($Serial)
    }

    $keys = [System.Collections.Generic.List[string]]::new()
    if ($Serial -cmatch '^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$') { $keys.Add($Serial) }
    $hw = if ($Serial -notmatch '[:.]' -and $Serial -notlike 'adb-*') {
        $Serial
    } else {
        Get-AndroidHardwareSerial -AdbPath $AdbPath -Serial $Serial
    }
    if ($hw) {
        if (-not $keys.Contains($hw)) { $keys.Add($hw) }
        foreach ($alias in $OnlineSerials) {
            if ($keys.Contains($alias) -or $alias -match '^emulator-\d+$') { continue }
            if ((Get-AndroidHardwareSerial -AdbPath $AdbPath -Serial $alias) -eq $hw) {
                if ($alias -cmatch '^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$') { $keys.Add($alias) }
            }
        }
    }
    return @($keys | Select-Object -Unique)
}

function Get-AndroidDevicePreferenceOrder {
    <#
    .SYNOPSIS
        Orders connected physical devices before emulators while preserving relative order in each group.
    #>
    param([AllowEmptyCollection()][string[]]$Serials = @())
    $physical = @($Serials | Where-Object { $_ -and $_ -notmatch '^emulator-\d+$' })
    $emulators = @($Serials | Where-Object { $_ -and $_ -match '^emulator-\d+$' })
    return @($physical + $emulators)
}

function Get-AndroidPropSafe {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function Resolve-AndroidProjectConfig {
    <#
    .SYNOPSIS
        Reads `.sza-profile.json` `android` settings and normalizes defaults for the current repository.
    #>
    $repoRoot = $null
    $profile = $null
    try {
        $repoRoot = Get-SzaProjectRoot
        $profile = Get-SzaProfile
    }
    catch {
        $repoRoot = (Get-Location).Path
        $profile = $null
    }

    $tempRel = 'temp'
    if ($null -ne $profile) {
        $paths = Get-AndroidPropSafe $profile 'paths'
        $td = [string](Get-AndroidPropSafe $paths 'tempDir' '')
        if ($td) { $tempRel = $td }
    }
    $tempRoot = if ([System.IO.Path]::IsPathRooted($tempRel)) { $tempRel } else { Join-Path $repoRoot $tempRel }

    $androidNode = Get-AndroidPropSafe $profile 'android'
    $pkgId = [string](Get-AndroidPropSafe $androidNode 'packageId' '')
    $debugPkgId = [string](Get-AndroidPropSafe $androidNode 'debugPackageId' '')
    if (-not $debugPkgId -and $pkgId) { $debugPkgId = "$pkgId.debug" }

    $defaultModule = [string](Get-AndroidPropSafe $androidNode 'defaultModule' '')
    if (-not $defaultModule -and $null -ne $profile) {
        $mods = Get-AndroidPropSafe $profile 'modules'
        $defaultModule = [string](Get-AndroidPropSafe $mods 'default' '')
    }
    $defaultFlavor = [string](Get-AndroidPropSafe $androidNode 'defaultFlavor' '')

    $modulesMap = [ordered]@{}
    $rawModules = Get-AndroidPropSafe $androidNode 'modules'
    if ($rawModules -is [System.Collections.IDictionary]) {
        foreach ($k in $rawModules.Keys) { $modulesMap[[string]$k] = $rawModules[$k] }
    } elseif ($null -ne $rawModules) {
        foreach ($p in $rawModules.PSObject.Properties) { $modulesMap[$p.Name] = $p.Value }
    }

    $screensMap = [ordered]@{}
    $rawScreens = Get-AndroidPropSafe $androidNode 'screens'
    if ($rawScreens -is [System.Collections.IDictionary]) {
        foreach ($k in $rawScreens.Keys) { $screensMap[[string]$k] = $rawScreens[$k] }
    } elseif ($null -ne $rawScreens) {
        foreach ($p in $rawScreens.PSObject.Properties) { $screensMap[$p.Name] = $p.Value }
    }

    $stateNode = Get-AndroidPropSafe $androidNode 'state'
    $dsFiles = @((Get-AndroidPropSafe $stateNode 'dataStoreFiles' @()) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { [string]$_ })

    $logNode = Get-AndroidPropSafe $androidNode 'log'
    $extraPatterns = @((Get-AndroidPropSafe $logNode 'extraPatterns' @()) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { [string]$_ })

    $protSerials = @((Get-AndroidPropSafe $androidNode 'protectedSerials' @()) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { [string]$_ })

    return [ordered]@{
        repoRoot         = $repoRoot
        tempDir          = $tempRoot
        projectName      = if ($null -ne $profile) { [string](Get-AndroidPropSafe $profile 'projectName' '') } else { '' }
        packageId        = $pkgId
        debugPackageId   = $debugPkgId
        defaultModule    = $defaultModule
        defaultFlavor    = $defaultFlavor
        modules          = $modulesMap
        screens          = $screensMap
        dataStoreFiles   = $dsFiles
        logExtraPatterns = $extraPatterns
        protectedSerials = $protSerials
    }
}

function Get-AndroidProtectedSerials {
    <#
    .SYNOPSIS
        Combines protected device serials from profile config, SZA_PROTECTED_DEVICE_SERIALS, and <pqRoot>/protected-devices.json.
    #>
    param($AndroidConfig)
    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($s in @($AndroidConfig.protectedSerials)) {
        if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$set.Add($s.Trim()) }
    }
    if (-not [string]::IsNullOrWhiteSpace($env:SZA_PROTECTED_DEVICE_SERIALS)) {
        foreach ($part in ($env:SZA_PROTECTED_DEVICE_SERIALS -split '[,;]')) {
            $t = $part.Trim()
            if ($t) { [void]$set.Add($t) }
        }
    }
    if (Test-SzaFunction Get-PqRoot) {
        try {
            $protFile = Join-Path (Get-PqRoot) 'protected-devices.json'
            if (Test-SzaFileDoPath -Path $protFile -PathType Leaf) {
                $doc = (Get-SzaFileDoText -Path $protFile) | ConvertFrom-Json
                foreach ($s in @($doc.serials)) {
                    $t = [string]$s
                    if (-not [string]::IsNullOrWhiteSpace($t)) { [void]$set.Add($t.Trim()) }
                }
            }
        }
        catch { }
    }
    return @($set)
}

function Test-AndroidProtectedDevice {
    <#
    .SYNOPSIS
        True when either the adb serial or hardware ro.serialno is in the protected serial list.
    #>
    param(
        [Parameter(Mandatory)][string]$Serial,
        [AllowNull()][string]$HardwareSerial,
        [AllowEmptyCollection()][string[]]$ProtectedSerials = @()
    )
    foreach ($p in $ProtectedSerials) {
        if ($p -ieq $Serial) { return $true }
        if ($HardwareSerial -and $p -ieq $HardwareSerial) { return $true }
    }
    return $false
}

function Resolve-AndroidModuleForDevice {
    <#
    .SYNOPSIS
        Selects and validates the project module entry matching an explicit -Module or the target device's form factor.
    #>
    param(
        [Parameter(Mandatory)]$AndroidConfig,
        [string]$ModuleName = '',
        [bool]$ModuleWasNamed = $false,
        [Parameter(Mandatory)][string]$FormFactor
    )
    $modules = $AndroidConfig.modules
    $hasConfiguredModules = ($modules -is [System.Collections.IDictionary] -and $modules.Count -gt 0)

    if ($ModuleWasNamed) {
        if ($hasConfiguredModules) {
            $matchedKey = $null
            foreach ($k in $modules.Keys) {
                if ($k -ieq $ModuleName) { $matchedKey = $k; break }
            }
            if (-not $matchedKey) {
                return @{ ok = $false; error = "unknown module '$ModuleName' (declared: $($modules.Keys -join ', '))"; name = $null; entry = $null }
            }
            $entry = $modules[$matchedKey]
            $expectedFf = [string](Get-AndroidPropSafe $entry 'formFactor' '')
            if ($expectedFf -and $expectedFf -ine $FormFactor) {
                return @{ ok = $false; error = "device form factor is '$FormFactor' but -Module '$matchedKey' targets '$expectedFf'"; name = $matchedKey; entry = $entry }
            }
            return @{ ok = $true; error = $null; name = $matchedKey; entry = $entry }
        }
        return @{ ok = $true; error = $null; name = $ModuleName; entry = $null }
    }

    if ($hasConfiguredModules) {
        foreach ($k in $modules.Keys) {
            $entry = $modules[$k]
            $ff = [string](Get-AndroidPropSafe $entry 'formFactor' '')
            if ($ff -ieq $FormFactor) {
                return @{ ok = $true; error = $null; name = $k; entry = $entry }
            }
        }
        if ($AndroidConfig.defaultModule -and $modules.Contains($AndroidConfig.defaultModule)) {
            $dk = $AndroidConfig.defaultModule
            return @{ ok = $true; error = $null; name = $dk; entry = $modules[$dk] }
        }
        $firstKey = @($modules.Keys)[0]
        return @{ ok = $true; error = $null; name = $firstKey; entry = $modules[$firstKey] }
    }
    return @{ ok = $true; error = $null; name = $AndroidConfig.defaultModule; entry = $null }
}

function Resolve-AndroidScreenHint {
    <#
    .SYNOPSIS
        Looks up a logical screen configuration from `android.screens` by name (case-insensitive).
    #>
    param(
        [Parameter(Mandatory)]$AndroidConfig,
        [AllowEmptyString()][string]$ScreenName = ''
    )
    if ([string]::IsNullOrWhiteSpace($ScreenName)) { return $null }
    foreach ($k in $AndroidConfig.screens.Keys) {
        if ($k -ieq $ScreenName) { return $AndroidConfig.screens[$k] }
    }
    return $null
}

function Resolve-AndroidApkPath {
    <#
    .SYNOPSIS
        Finds the APK matching -ExplicitApk or the module's apkDirTemplate + flavor + device ABI priority.
    #>
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        $ModuleEntry,
        [AllowEmptyString()][string]$Flavor = '',
        [AllowEmptyCollection()][string[]]$DeviceAbis = @(),
        [AllowEmptyString()][string]$ExplicitApk = ''
    )
    if (-not [string]::IsNullOrWhiteSpace($ExplicitApk)) {
        $resolved = if ([System.IO.Path]::IsPathRooted($ExplicitApk)) { $ExplicitApk } else { Join-Path $RepoRoot $ExplicitApk }
        if (-not (Test-SzaFileDoPath -Path $resolved -PathType Leaf)) {
            return @{ ok = $false; path = $null; error = "APK not found at '$resolved'" }
        }
        return @{ ok = $true; path = (Resolve-SzaFileDoRealPath -Path $resolved); error = $null }
    }
    if ($null -eq $ModuleEntry) {
        return @{ ok = $false; path = $null; error = 'no APK directory configured in .sza-profile.json android.modules; pass -Apk <path>' }
    }
    $allowedFlavors = @((Get-AndroidPropSafe $ModuleEntry 'flavors' @()) | ForEach-Object { [string]$_ } | Where-Object { $_ })
    if ($allowedFlavors.Count -gt 0 -and $Flavor -and ($allowedFlavors -notcontains $Flavor)) {
        return @{ ok = $false; path = $null; error = "flavor '$Flavor' is not declared for this module (allowed: $($allowedFlavors -join ', '))" }
    }
    $tpl = [string](Get-AndroidPropSafe $ModuleEntry 'apkDirTemplate' '')
    if (-not $tpl) {
        return @{ ok = $false; path = $null; error = 'apkDirTemplate is not configured for this module; pass -Apk <path>' }
    }
    $relDir = $tpl.Replace('{flavor}', $Flavor).TrimStart('\', '/')
    $fullDir = Join-Path $RepoRoot $relDir
    if (-not (Test-SzaFileDoPath -Path $fullDir -PathType Container)) {
        return @{ ok = $false; path = $null; error = "APK output directory not found: $fullDir (build first or pass -Apk <path>)" }
    }
    $apks = @(Get-SzaFileDoChildFiles -Path $fullDir -Filter '*.apk')
    if ($apks.Count -eq 0) {
        return @{ ok = $false; path = $null; error = "no *.apk found in $fullDir (build first or pass -Apk <path>)" }
    }
    foreach ($abi in $DeviceAbis) {
        $hit = $apks | Where-Object { $_.Name -match ([regex]::Escape($abi)) } | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
        if ($hit) { return @{ ok = $true; path = $hit.FullName; error = $null } }
    }
    $universal = $apks | Where-Object { $_.Name -match 'universal' } | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    if ($universal) { return @{ ok = $true; path = $universal.FullName; error = $null } }
    $newest = $apks | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    return @{ ok = $true; path = $newest.FullName; error = $null }
}
