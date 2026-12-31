#requires -Version 7.0
<#
.SYNOPSIS
    Shared portfolio CLI for testing an Android app on a phone, watch, or emulator.

.DESCRIPTION
    One common entry point across every Android repository in the portfolio. Reads project-specific
    settings (package ids, modules, screens, DataStore files, extra log patterns, protected serials)
    from `.sza-profile.json` (`android` block, HARNESS-PROFILE rule 20).

    Core capabilities:
      - Step instead of pause: action verbs (`start`, `tap`, `tap-id`, `tap-label`, `type`, `set-text`,
        `swipe`, `key`, `rotary`) wait until the screen changes and settles, then return the updated
        screen tree, optional screenshot (`-Shot` / `-Picture`), and app error lines since the last step.
      - Integrated machine-wide device leasing via `_device-lease.ps1`: mutating verbs claim the target
        and refuse with exit 3 (naming the live holder) when another session holds it; real physical
        devices are preferred over emulators on automatic selection.
      - `boot -Avd <name>`: claims the `avd:<name>` lease, starts the emulator detached on the AVD's own port, waits
        for boot completed and returns the serial; an AVD already running is returned with its real serial. The lease
        stays held. Use it instead of `emulator.exe`. With an emulator host in `stage.json` that has the AVD, it starts
        there; the serial works with every verb, and the answer names `host` and `adbServerPort` (for your own adb).
      - Full state restoration: `state-begin` snapshots display density/size, font scale, rotation lock,
        system/app locales, night mode, stream-3 media volume (muting physical devices to 0), and
        declared DataStore files; `push` tracks newly added test files; `state-check` / `restore` puts
        every drifted setting back (leaving physical stream-3 media volume muted at 0), removes tracked
        test files, force-stops the app under test (never clearing app data), verifies `dumpsys audio`
        has no active playback or recording, sends `KEYCODE_SLEEP` on pass and failure paths, and shuts
        down the emulator whose lease the run took (`-KeepLease` keeps the lease; `-NoRestore` stays
        read-only).
      - Physical silence guard: `key` and `shell` refuse volume-raising or mute-toggle commands on
        physical devices with exit 5; prove playback via `dumpsys audio` and `dumpsys media_session`.
      - Protected-phone guard: `wipe-data` and `uninstall` refuse with exit 5 on protected serials even
        when `-Yes` is passed.

    Verbs:
      help, boot, devices, ready, props, current, install, uninstall, start (launch), stop,
      tap, tap-id, tap-label, type (set-text), text, swipe, key, rotary,
      screen (uidump), picture (shot), clip-check, log, logcat-clear (log-clear),
      pull, push, prefs, shell, font-scale, animations-off, state-begin, state-check (restore),
      wipe-data, clear

.PARAMETER Verb
    Operation to execute (default: help).

.PARAMETER DeviceId
    Explicit adb serial. Required when multiple unleased targets are online unless -Module narrows to one.

.PARAMETER Avd
    For `boot`: AVD name to start (or to find when it already runs).

.PARAMETER BootTimeoutSec
    For `boot`: limit of the wait for boot completed (default: 300).

.PARAMETER WaitSec
    For `boot`: limit in seconds to wait for a busy emulator slot (robot passes enforce a 600 s floor; 0 otherwise).

.PARAMETER ReadOnly
    For `boot`: start with `-read-only` (the AVD's disk images stay unchanged).

.PARAMETER NoAudio
    For `boot`: start with `-no-audio`.

.PARAMETER NoSnapshot
    For `boot`: start with `-no-snapshot` (no snapshot is loaded or saved).

.PARAMETER NoSnapshotSave
    For `boot`: start with `-no-snapshot-save`.

.PARAMETER MemoryMb
    For `boot`: guest RAM in MB (`-memory`, 512..16384); without it the AVD's own setting.

.PARAMETER LocalOnly
    For `boot`: start on this computer even when an emulator host is configured (as SZA_EMULATOR_HOST=local).

.PARAMETER Package
    Override Android applicationId (bypasses `.sza-profile.json` `android.packageId`).

.PARAMETER Release
    Prefer base release packageId instead of debug packageId.

.PARAMETER Module
    Module key from `.sza-profile.json` `android.modules`. Auto-detected from device form factor if omitted.

.PARAMETER Flavor
    Build flavor used by `install` when resolving APKs from `apkDirTemplate`.

.PARAMETER Screen
    Logical screen key from `.sza-profile.json` `android.screens` (provides activity and settle hints).

.PARAMETER Apk
    Explicit APK path for `install`.

.PARAMETER X
    Tap coordinate X, or swipe start X.

.PARAMETER Y
    Tap coordinate Y, or swipe start Y.

.PARAMETER X2
    Swipe end X.

.PARAMETER Y2
    Swipe end Y.

.PARAMETER Direction
    Swipe direction (`up`, `down`, `left`, `right`) computed from display size.

.PARAMETER Duration
    Swipe duration in milliseconds (default: 300).

.PARAMETER Text
    Text value for `type` / `set-text` / `text`.

.PARAMETER Key
    Key name or keycode for `key` (e.g. BACK, KEYCODE_HOME, 4).

.PARAMETER LongPress
    Send an 800 ms stationary swipe for `tap*` or `--longpress` for `key`.

.PARAMETER Cmd
    Device shell command for `shell`.

.PARAMETER Remote
    Remote device path for `pull` / `push`.

.PARAMETER Local
    Local host path for `pull` / `push`.

.PARAMETER Latest
    For `pull`: treat `-Remote` as directory/glob and pull the newest matching file.

.PARAMETER Label
    Text or content-desc substring for `tap-label` or `tap -Label`.

.PARAMETER Exact
    Exact match for `-Label` or `-ResourceId`.

.PARAMETER ResourceId
    Resource id (short or full) for `tap-id`, `tap -ResourceId`, `type`, or `set-text`.

.PARAMETER Near
    Pick the `tap-id` match closest to a node matching this label.

.PARAMETER NoIdle
    Use `android layout --no-idle` / `dumpsys activity top` instead of waiting for uiautomator idle.

.PARAMETER NoWait
    Skip post-action settle/tree/error readout on action verbs.

.PARAMETER SettleTimeoutMs
    Maximum wait in ms for post-action screen settling (default: 3500).

.PARAMETER SettlePollMs
    Polling interval in ms while waiting for screen settle (default: 200).

.PARAMETER FixedPauseMs
    Explicit fixed pause in ms instead of change-and-settle polling (for never-resting screens).

.PARAMETER Shot
    Also capture a screenshot (alias: `-Picture`) in the post-action combined response.

.PARAMETER NoErrors
    Skip reading app logcat errors in the post-action combined response.

.PARAMETER Ids
    Include unlabelled nodes carrying a resource-id in `screen` / `uidump` output.

.PARAMETER Index
    1-based match index when multiple nodes match `-ResourceId` or `-Label` (default: 1).

.PARAMETER Tail
    Number of logcat lines to read (default: 200).

.PARAMETER Grep
    Regex filter for `screen` / `uidump` or `log`.

.PARAMETER SinceStart
    Filter `log` output to lines recorded after `state-begin` / `logcat-clear`.

.PARAMETER SinceLastStep
    Filter `log` output to lines recorded since the previous step cursor.

.PARAMETER ErrorsOnly
    Filter `log` output to error/fatal/crash/ANR lines only.

.PARAMETER OutDir
    Destination directory for captured trees, shots, and logs (defaults to `<tempDir>/scratch`).

.PARAMETER Json
    Emit one compact JSON object on stdout and suppress human text.

.PARAMETER Strict
    For `clip-check`: fail with exit 10 when any node is `CLIPPED` in the current frame.

.PARAMETER StrictExit
    For `ready`: exit with the non-zero status code when the target is not ready.

.PARAMETER Claim
    For `ready`: claim the resolved target lease.

.PARAMETER ClaimFree
    For `ready`: select and claim the first free online device.

.PARAMETER ExpectedVersion
    For `ready`: require installed package `versionName` to equal this value.

.PARAMETER Scale
    System `font_scale` multiplier for `font-scale`.

.PARAMETER Axis
    Rotary encoder scroll axis delta for `rotary` (watch only).

.PARAMETER Repeat
    Repetition count for `key` or `rotary` (default: 1).

.PARAMETER Yes
    Explicit confirmation for destructive or system-mutating verbs (`wipe-data`, `uninstall`, `font-scale`, `animations-off`).

.PARAMETER KeepRotation
    For `state-begin`: keep existing rotation lock entries across run reset.

.PARAMETER NoRestore
    For `state-check`: report drifted values without restoring them (exit 13 on drift).

.PARAMETER KeepLease
    Keep the auto-acquired device lease after the command exits.

.PARAMETER Holder
    Optional label inside the session (see device-lease.ps1), default SZA_DEVICE_HOLDER.

.PARAMETER Help
    Display comment-based help and exit 0.

.EXAMPLE
    pwsh -NoProfile -File tools/harness.ps1 devices/android-device ready -Json

.EXAMPLE
    pwsh -NoProfile -File tools/harness.ps1 devices/android-device start -Shot -Json

.EXAMPLE
    pwsh -NoProfile -File tools/harness.ps1 devices/android-device tap-id -ResourceId btnSettings -Shot -Json

.NOTES
    Exit codes:
      0  - OK
      1  - adb not found, bad arguments, or module/device mismatch
      2  - no online device (or requested DeviceId offline)
      3  - device held by another session's lease or ambiguous multi-device selection
      4  - target package not installed
      5  - destructive verb refused (`clear`, missing `-Yes`, protected device serial, or physical volume raise/unmute)
      6  - `pull`: remote path does not exist
      7  - underlying adb failure, adb call over its time limit, uiautomator refusal, or `boot` that did not complete
      8  - `tap-id` / `tap-label` / `set-text`: node absent, sliver, or under soft keyboard
      9  - `clip-check`: OFF-GLASS defect
     10  - `clip-check -Strict`: CLIPPED defect in current frame
     11  - `font-scale` / `animations-off`: physical device mutation refused without `-Yes`
     12  - `rotary`: target is not a watch
     13  - `state-check` / `restore`: drift remains or `-NoRestore` found drift
     14  - `type` / `set-text`: readback verification mismatch
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Position = 0, ParameterSetName = 'Run')][string]$Verb = 'help',
    [string]$DeviceId = '',
    [string]$Avd = '',
    [int]$BootTimeoutSec = 300,
    [int]$WaitSec = 0,
    [switch]$ReadOnly,
    [switch]$NoAudio,
    [switch]$NoSnapshot,
    [switch]$NoSnapshotSave,
    [int]$MemoryMb = 0,
    [switch]$LocalOnly,
    [string]$Package = '',
    [switch]$Release,
    [string]$Module = '',
    [string]$Flavor = '',
    [string]$Screen = '',
    [string]$Apk = '',
    [int]$X,
    [int]$Y,
    [int]$X2,
    [int]$Y2,
    [ValidateSet('', 'up', 'down', 'left', 'right')][string]$Direction = '',
    [int]$Duration = 300,
    [string]$Text = '',
    [string]$Key = '',
    [switch]$LongPress,
    [string]$Cmd = '',
    [string]$Remote = '',
    [string]$Local = '',
    [switch]$Latest,
    [string]$Label = '',
    [switch]$Exact,
    [string]$ResourceId = '',
    [string]$Near = '',
    [switch]$NoIdle,
    [switch]$NoWait,
    [int]$SettleTimeoutMs = 3500,
    [int]$SettlePollMs = 200,
    [int]$FixedPauseMs = 0,
    [Alias('Picture')][switch]$Shot,
    [switch]$NoErrors,
    [switch]$Ids,
    [int]$Index = 1,
    [int]$Tail = 200,
    [string]$Grep = '',
    [switch]$SinceStart,
    [switch]$SinceLastStep,
    [switch]$ErrorsOnly,
    [string]$OutDir = '',
    [switch]$Json,
    [switch]$Strict,
    [switch]$StrictExit,
    [switch]$Claim,
    [switch]$ClaimFree,
    [string]$ExpectedVersion = '',
    [double]$Scale,
    [double]$Axis,
    [int]$Repeat = 1,
    [switch]$Yes,
    [switch]$KeepRotation,
    [switch]$NoRestore,
    [switch]$KeepLease,
    [string]$Holder = '',
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) {
    . (Join-Path $PSScriptRoot '..\_help.ps1')
    Show-SzaHelp $PSCommandPath
    exit 0
}

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

. (Join-Path $PSScriptRoot '_device-lease.ps1')
. (Join-Path $PSScriptRoot '_device-rest.ps1')
. (Join-Path $PSScriptRoot '_android-ui.ps1')
. (Join-Path $PSScriptRoot '_android-state.ps1')
. (Join-Path $PSScriptRoot '_android-boot.ps1')
. (Join-Path $PSScriptRoot '_android-remote.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Resolve-SzaFileDoCli')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

$script:ModuleWasNamed = $PSBoundParameters.ContainsKey('Module')
$script:FlavorWasNamed = $PSBoundParameters.ContainsKey('Flavor')
$script:Config = Resolve-AndroidProjectConfig
$script:ProtectedSerials = @(Get-AndroidProtectedSerials -AndroidConfig $script:Config)
$script:autoLeaseKeys = @()
$script:keepAutoLeaseOnExit = [bool]$KeepLease
$script:endOfRunCleanupTarget = $null

$script:result = [ordered]@{
    ok       = $false
    exitCode = 0
    verb     = $Verb
    device   = $DeviceId
    package  = $null
    data     = $null
    reason   = $null
}

function Write-InfoLine {
    param([string]$Text, [string]$Color = 'White')
    if (-not $Json) { Write-Host $Text -ForegroundColor $Color }
}

function Emit-Ok {
    param($Data)
    $script:result.ok = $true
    $script:result.exitCode = 0
    $script:result.data = $Data
    if ($Json) { Write-Output ($script:result | ConvertTo-Json -Compress -Depth 8) }
    Release-RunOwnedLeases
    exit 0
}

function Fail {
    param([int]$Code, [string]$Reason)
    $script:result.ok = $false
    $script:result.exitCode = $Code
    $script:result.reason = $Reason
    if ($Json) {
        Write-Output ($script:result | ConvertTo-Json -Compress -Depth 8)
    }
    else {
        Write-Host "FAIL ($Code) - $Reason" -ForegroundColor Red
    }
    Release-RunOwnedLeases
    exit $Code
}

function Get-RunTargetPackages {
    param([string]$Id, $Journal = $null)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $out = [Collections.Generic.List[string]]::new()
    $add = {
        param([string]$Candidate)
        $c = if ($null -ne $Candidate) { $Candidate.Trim() } else { '' }
        if ($c -and $c -cmatch '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$' -and $seen.Add($c)) {
            $out.Add($c)
        }
    }
    if ($Package) { & $add $Package }
    if ($null -ne $Journal -and $Journal.Contains('packages')) {
        foreach ($jp in @($Journal.packages)) { & $add ([string]$jp) }
    }
    try {
        $installed = Find-InstalledPackageOnDevice $Id
        if ($installed) { & $add $installed }
    }
    catch { }
    foreach ($cfgPkg in @($script:Config.debugPackageId, $script:Config.packageId)) {
        if ($cfgPkg) { & $add ([string]$cfgPkg) }
    }
    return @($out.ToArray())
}

function Invoke-EndOfRunCleanup {
    $target = $script:endOfRunCleanupTarget
    if ($null -eq $target -or $target.Done) {
        return [pscustomobject]@{ quiet = $null; rested = @() }
    }
    $target.Done = $true
    if (-not $target.KeepLease -and @($target.OwnedLeases).Count -gt 0) {
        $script:autoLeaseKeys = @($script:autoLeaseKeys + @($target.OwnedLeases) | Select-Object -Unique)
    }
    $willKillEmulator = ($target.Id -match '^emulator-\d+$') -and (-not $target.KeepLease) -and
        (@($target.OwnedLeases | Where-Object { $_ -match '^(avd:|emulator-\d+$)' }).Count -gt 0)
    $quiet = $null
    if (-not $willKillEmulator) {
        try {
            $quiet = Invoke-AndroidDeviceQuiet -AdbPath (Require-Adb) -Serial $target.Id -Packages @($target.Packages)
        }
        catch {
            $quiet = [pscustomobject]@{
                serial           = $target.Id
                stoppedPackages  = @()
                stopErrors       = @($_.Exception.Message)
                audioChecked     = $false
                audioClear       = $false
                activePlayers    = @()
                activeRecordings = @()
                screenOff        = $false
                detail           = "cleanup error: $($_.Exception.Message)"
                ok               = $false
            }
        }
    }
    $rested = @()
    if (-not $target.KeepLease -and @($target.OwnedLeases).Count -gt 0) {
        try {
            $rested = @(Invoke-DeviceRest -Id @($target.OwnedLeases) -Package @($target.Packages) -SkipAndroidSerials @($target.Id))
        }
        catch {
            $rested = @("device-rest: cleanup error: $($_.Exception.Message)")
        }
    }
    return [pscustomobject]@{ quiet = $quiet; rested = $rested }
}

function Release-RunOwnedLeases {
    [void](Invoke-EndOfRunCleanup)
    if ($script:keepAutoLeaseOnExit) { return }
    if ($script:autoLeaseKeys.Count -eq 0) { return }
    try {
        [void](Invoke-DeviceLease -Verb Release -Id $script:autoLeaseKeys -Holder $script:DeviceHolder)
    }
    catch { }
    $script:autoLeaseKeys = @()
}

$script:DeviceHolder = Resolve-DeviceLeaseHolder $Holder
if (-not (Test-DeviceLeaseHolder $script:DeviceHolder)) {
    Fail 1 "device-lease: holder '$($script:DeviceHolder)' is not a plain label (letters, digits and . _ : -, at most 64)."
}

$script:adb = $null
function Require-Adb {
    if ($script:adb) { return $script:adb }
    $script:adb = Find-AndroidAdb
    if (-not $script:adb) {
        Fail 1 'adb.exe not found (checked SZA_ANDROID_ADB, ANDROID_HOME, ANDROID_SDK_ROOT, PATH, SDK default)'
    }
    return $script:adb
}

function Invoke-Adb {
    param([string]$Id, [string[]]$AdbArgs, [switch]$AllowFail)
    $adbBin = Require-Adb
    $res = Invoke-AndroidAdb -AdbPath $adbBin -Arguments (@('-s', $Id) + $AdbArgs) -IncludeStderr
    $out = $res.Lines
    if ($res.ExitCode -ne 0 -and -not $AllowFail) {
        Fail 7 "adb $($AdbArgs -join ' ') failed (exit $($res.ExitCode)): $($out -join ' ')"
    }
    return $out
}

function Write-AndroidFileDoFallback {
    param([string]$Op, [string]$Reason)
    $line = "android-device: $Op fell back to adb ($Reason)"
    if ($Json) {
        [Console]::Error.WriteLine($line)
    }
    else {
        Write-Host $line -ForegroundColor Yellow
    }
}

function Test-AndroidSharedStoragePath {
    param([AllowEmptyString()][string]$RemotePath)
    if ([string]::IsNullOrWhiteSpace($RemotePath)) { return $false }
    if ($RemotePath -match '[\x00-\x1F]') { return $false }
    $norm = ($RemotePath.Trim() -replace '/+', '/')
    if ($norm -match '(^|/)\.\.(/|$)') { return $false }
    return ($norm -match '^(/sdcard|/storage/self/primary|/storage/emulated/\d+|/storage/(?!emulated(?:/|$)|self(?:/|$))[^/\s]+)/[^/]+')
}

function Test-AndroidFileDoReady {
    param([Parameter(Mandatory)][string]$Operation, [string]$Id = '', [switch]$RequireAndroidHost)
    if ($Id -and $null -ne ($onHost = Get-AndroidRemoteEmulator -Serial $Id)) {
        return @{ ok = $false; reason = "no matching command: filedo reaches the local adb server only, $Id runs on $($onHost.host.name)" }
    }
    if ($env:FILEDO_CLI_DISABLE -eq '1') {
        return @{ ok = $false; reason = 'not running: FILEDO_CLI_DISABLE=1' }
    }
    if (-not [string]::IsNullOrWhiteSpace($env:SZA_ANDROID_ADB) -and [string]::IsNullOrWhiteSpace($env:FILEDO_CLI_EXE)) {
        return @{ ok = $false; reason = 'refused: SZA_ANDROID_ADB override is active' }
    }
    $cli = Resolve-SzaFileDoCli
    if ($null -eq $cli) {
        $probeReason = Get-SzaFileDoFallbackReason 'filedo not found'
        return @{ ok = $false; reason = "not running: $probeReason" }
    }
    if (-not (Test-SzaFileDoCliOperation $Operation)) {
        return @{ ok = $false; reason = "no matching command: filedo lacks '$Operation'" }
    }
    if ($RequireAndroidHost -and -not (Test-SzaFileDoCliOperation 'android log')) {
        return @{ ok = $false; reason = 'no matching command: filedo build lacks Android --host support' }
    }
    return @{ ok = $true; reason = '' }
}

function Get-AndroidFileDoErrorText {
    param($Response)
    if ($null -ne $Response -and $null -ne $Response.Json) {
        if ($Response.Json.PSObject.Properties['message'] -and $Response.Json.message) {
            return [string]$Response.Json.message
        }
        if ($Response.Json.PSObject.Properties['reason'] -and $Response.Json.reason) {
            return [string]$Response.Json.reason
        }
    }
    if ($null -ne $Response -and $Response.Raw) { return [string]$Response.Raw }
    return 'no JSON response'
}

function Get-AndroidLogcatLines {
    param([Parameter(Mandatory)][string]$Id, [int]$TailLines = 200)
    $fallbackReason = ''
    if ($TailLines -lt 1 -or $TailLines -gt 5000) {
        $fallbackReason = "no matching command: tail $TailLines is outside FileDO android log limit 1..5000"
    }
    else {
        $ready = Test-AndroidFileDoReady -Operation 'android log' -Id $Id
        if (-not $ready.ok) {
            $fallbackReason = $ready.reason
        }
        else {
            $res = Invoke-SzaFileDoJson -Operation 'android log' `
                -Arguments @('android', 'log', '--host', "adb:$Id", '--limit', "$TailLines", '--timeout', '15s') `
                -AllowExitCodes @(0, 2, 10, 11, 12, 14, 15, 16) -Step 'android-log'
            if ($res.Available -and $res.Ok -and $res.ExitCode -eq 0 -and $null -ne $res.Json -and
                $res.Json.PSObject.Properties['data'] -and $null -ne $res.Json.data -and
                -not [bool](Get-AndroidPropSafe $res.Json.data 'timedOut' $false) -and
                $res.Json.data.PSObject.Properties['lines'] -and $null -ne $res.Json.data.lines) {
                return @($res.Json.data.lines | ForEach-Object { [string]$_ })
            }
            $msg = Get-AndroidFileDoErrorText $res
            if (-not $res.Available) {
                $fallbackReason = "no matching command: filedo lacks 'android log'"
            }
            elseif ($res.ExitCode -eq 10) {
                $fallbackReason = "no matching command: $msg"
            }
            elseif ($res.ExitCode -eq 15 -or ($res.ExitCode -eq 11 -and $msg -match '(?i)\badb(\.exe)?\s+(is\s+)?(not found|missing|executable not found)|cannot find.*\badb(\.exe)?\b')) {
                $fallbackReason = "not running: $msg"
            }
            else {
                $fallbackReason = "refused: $msg"
            }
        }
    }
    Write-AndroidFileDoFallback -Op 'log' -Reason $fallbackReason
    $raw = Invoke-Adb $Id @('logcat', '-d', '-v', 'threadtime', '-t', "$TailLines") -AllowFail
    return @($raw -split "`r?`n")
}

function Invoke-AndroidPullTransfer {
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$RemotePath, [Parameter(Mandatory)][string]$LocalPath)
    $fallbackReason = ''
    if ($RemotePath.StartsWith('run-as:', [System.StringComparison]::OrdinalIgnoreCase)) {
        $fallbackReason = 'refused: run-as path handled via adb'
    }
    elseif (-not $RemotePath.StartsWith('/')) {
        $fallbackReason = 'refused: non-absolute remote path'
    }
    else {
        $ready = Test-AndroidFileDoReady -Operation 'copy' -Id $Id -RequireAndroidHost
        if (-not $ready.ok) {
            $fallbackReason = $ready.reason
        }
        else {
            $localFull = [System.IO.Path]::GetFullPath($LocalPath, (Get-Location).ProviderPath)
            $res = Invoke-SzaFileDoJson -Operation 'copy' `
                -Arguments @('copy', '--host', "adb:$Id", $RemotePath, $localFull, 'replace') `
                -AllowExitCodes @(0, 1, 2, 10, 11, 12, 13, 14, 15, 16) -Step 'android-pull'
            if ($res.Available -and $res.Ok -and $res.ExitCode -eq 0) { return }
            $msg = Get-AndroidFileDoErrorText $res
            if (-not $res.Available) {
                $fallbackReason = "no matching command: filedo lacks 'copy'"
            }
            elseif ($res.ExitCode -eq 10 -and $msg -match '(?i)unknown option|not supported|not found') {
                $fallbackReason = "no matching command: $msg"
            }
            elseif ($res.ExitCode -eq 15 -or ($res.ExitCode -eq 11 -and $msg -match '(?i)\badb(\.exe)?\s+(is\s+)?(not found|missing|executable not found)|cannot find.*\badb(\.exe)?\b')) {
                $fallbackReason = "not running: $msg"
            }
            else {
                $fallbackReason = "refused: $msg"
            }
        }
    }
    Write-AndroidFileDoFallback -Op 'pull' -Reason $fallbackReason
    Invoke-Adb $Id @('pull', $RemotePath, $LocalPath) | Out-Null
}

function Invoke-AndroidPushTransfer {
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$LocalPath, [Parameter(Mandatory)][string]$RemotePath)
    $fallbackReason = ''
    if (-not (Test-AndroidSharedStoragePath $RemotePath)) {
        $fallbackReason = "refused: '$RemotePath' is outside FileDO Android shared storage"
    }
    else {
        $ready = Test-AndroidFileDoReady -Operation 'copy' -Id $Id -RequireAndroidHost
        if (-not $ready.ok) {
            $fallbackReason = $ready.reason
        }
        else {
            $localFull = [System.IO.Path]::GetFullPath($LocalPath, (Get-Location).ProviderPath)
            $res = Invoke-SzaFileDoJson -Operation 'copy' `
                -Arguments @('copy', '--host', "adb:$Id", $localFull, $RemotePath, 'replace') `
                -AllowExitCodes @(0, 1, 2, 10, 11, 12, 13, 14, 15, 16) -Step 'android-push'
            if ($res.Available -and $res.Ok -and $res.ExitCode -eq 0) { return }
            $status = if ($null -ne $res.Json) { [string](Get-AndroidPropSafe $res.Json 'status' '') } else { '' }
            $reason = if ($null -ne $res.Json) { [string](Get-AndroidPropSafe $res.Json 'reason' '') } else { '' }
            $msg = Get-AndroidFileDoErrorText $res
            if ($status -eq 'unknown' -or $msg -match '(?i)state is unknown|did not retry') {
                Fail 7 "filedo push state is unknown on $Id ($msg); inspect device before retrying"
            }
            if ($reason -eq 'read-only') {
                Fail 7 "filedo push refused by read-only folder on $Id ($msg)"
            }
            if (-not $res.Available) {
                $fallbackReason = "no matching command: filedo lacks 'copy'"
            }
            elseif ($res.ExitCode -eq 10 -and $msg -match '(?i)unknown option|not supported|not found') {
                $fallbackReason = "no matching command: $msg"
            }
            elseif ($res.ExitCode -eq 15 -or ($res.ExitCode -eq 11 -and $msg -match '(?i)\badb(\.exe)?\s+(is\s+)?(not found|missing|executable not found)|cannot find.*\badb(\.exe)?\b')) {
                $fallbackReason = "not running: $msg"
            }
            else {
                $fallbackReason = "refused: $msg"
            }
        }
    }
    Write-AndroidFileDoFallback -Op 'push' -Reason $fallbackReason
    Invoke-Adb $Id @('push', $LocalPath, $RemotePath) | Out-Null
}

function Invoke-AndroidApkInstall {
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$ApkPath)
    $fallbackReason = ''
    $ready = Test-AndroidFileDoReady -Operation 'android packages' -Id $Id
    if (-not $ready.ok) {
        $fallbackReason = $ready.reason
    }
    else {
        $apkFull = [System.IO.Path]::GetFullPath($ApkPath, (Get-Location).ProviderPath)
        $res = Invoke-SzaFileDoJson -Operation 'android packages' `
            -Arguments @('android', 'packages', '--host', "adb:$Id", '--install', $apkFull) `
            -AllowExitCodes @(0, 1, 2, 10, 11, 12, 13, 14, 15, 16) -Step 'android-install'
        if ($res.Available -and $res.Ok -and $res.ExitCode -eq 0) { return }
        $status = if ($null -ne $res.Json) { [string](Get-AndroidPropSafe $res.Json 'status' '') } else { '' }
        $reason = if ($null -ne $res.Json) { [string](Get-AndroidPropSafe $res.Json 'reason' '') } else { '' }
        $errCode = if ($null -ne $res.Json -and $res.Json.PSObject.Properties['data'] -and $null -ne $res.Json.data) {
            [string](Get-AndroidPropSafe $res.Json.data 'errorCode' '')
        } else { '' }
        $msg = Get-AndroidFileDoErrorText $res
        if ($status -eq 'unknown' -or $msg -match '(?i)state is unknown|did not retry') {
            Fail 7 "filedo install state is unknown on $Id ($msg); inspect device before retrying"
        }
        if ($res.ExitCode -eq 1 -and ($reason -eq 'version-downgrade' -or $errCode -eq 'INSTALL_FAILED_VERSION_DOWNGRADE')) {
            $fallbackReason = 'no matching command: filedo android packages --install does not pass -d for version downgrade'
        }
        elseif (-not $res.Available) {
            $fallbackReason = "no matching command: filedo lacks 'android packages'"
        }
        elseif ($res.ExitCode -eq 10 -and $msg -match '(?i)unknown option|not supported|not found') {
            $fallbackReason = "no matching command: $msg"
        }
        elseif ($res.ExitCode -eq 15 -or ($res.ExitCode -eq 11 -and $msg -match '(?i)\badb(\.exe)?\s+(is\s+)?(not found|missing|executable not found)|cannot find.*\badb(\.exe)?\b')) {
            $fallbackReason = "not running: $msg"
        }
        elseif ($null -eq $res.Json) {
            $fallbackReason = "not running: $msg"
        }
        else {
            Fail 7 "filedo install failed on $Id (exit $($res.ExitCode)): $msg"
        }
    }
    Write-AndroidFileDoFallback -Op 'install' -Reason $fallbackReason
    Invoke-Adb $Id @('install', '-r', '-d', $ApkPath) | Out-Null
}

function Get-ScratchDir {
    if ($OutDir) {
        $dir = if ([System.IO.Path]::IsPathRooted($OutDir)) { $OutDir } else { Join-Path $script:Config.repoRoot $OutDir }
    }
    else {
        $dir = Join-Path $script:Config.tempDir 'scratch'
    }
    New-SzaFileDoDirectory -Path $dir -Permanent
    return (Resolve-SzaFileDoRealPath -Path $dir)
}

function Get-DeviceStamp { (Get-Date).ToString('yyyyMMdd_HHmmss') }

function Get-StateKeyForDevice {
    param([string]$Id)
    $serial = ((Invoke-Adb $Id @('shell', 'getprop', 'ro.serialno') -AllowFail) -join '').Trim()
    if ($Id -match '^emulator-\d+$' -or $serial -match '^EMULATOR') {
        $avd = Get-AndroidAvdName -AdbPath (Require-Adb) -Serial $Id
        if ($avd) { return 'avd-' + ($avd -replace '[^\w.\-]', '_') }
        return $Id
    }
    if ([string]::IsNullOrWhiteSpace($serial) -or $serial -match '\s') { return $Id }
    return $serial
}

function Get-DeviceStateRootDir {
    if ($env:SZA_DEVICE_STATE_ROOT) { return $env:SZA_DEVICE_STATE_ROOT }
    return (Join-Path $script:Config.tempDir 'DEVICE.STATE')
}

function Get-StateJournalPath {
    param([string]$Id)
    $key = Get-StateKeyForDevice $Id
    $safe = $key -replace '[^A-Za-z0-9._-]', '_'
    return (Join-Path (Get-DeviceStateRootDir) "$safe.json")
}

function Get-StepCursorPath {
    param([string]$Id)
    $key = Get-StateKeyForDevice $Id
    $safe = $key -replace '[^A-Za-z0-9._-]', '_'
    return (Join-Path (Get-DeviceStateRootDir) "$safe.cursor.json")
}

function Get-StateDataStoreDir {
    param([string]$JournalPath, [string]$Pkg)
    return (Join-Path ([System.IO.Path]::ChangeExtension($JournalPath, '.datastore')) $Pkg)
}

function Test-IsPhysicalAndroidDevice {
    param([string]$Id)
    return ([bool]$Id -and $Id -notmatch '^emulator-\d+$')
}

function Claim-DeviceLeaseForTarget {
    param(
        [string]$Serial,
        [string[]]$OnlineSerials,
        [string]$Reason
    )
    $adbBin = Require-Adb
    $keys = @(Get-AndroidDeviceLeaseKeys -AdbPath $adbBin -Serial $Serial -OnlineSerials $OnlineSerials)
    if ($keys.Count -eq 0) { $keys = @($Serial) }
    $claim = Invoke-DeviceLease -Verb Claim -Id $keys -Reason $Reason -Holder $script:DeviceHolder
    if ($claim.Exit -eq 3) { Fail 3 $claim.Text }
    if ($claim.Exit -ne 0) { Fail 1 $claim.Text }
    if ($claim.Outcome -eq 'claimed') {
        $script:autoLeaseKeys = @($script:autoLeaseKeys + $keys | Select-Object -Unique)
        $verbLower = $Verb.ToLowerInvariant()
        if ((Test-IsPhysicalAndroidDevice $Serial) -and ($verbLower -notin @('state-begin', 'state-check', 'restore'))) {
            try { [void](Set-AndroidMediaVolume -AdbPath $adbBin -Serial $Serial -Volume 0) } catch { }
        }
    }
    return $keys
}

function Select-TargetDevice {
    param([switch]$RequireLease)
    $adbBin = Require-Adb
    Start-AndroidAdbServerDetached -AdbPath $adbBin
    try {
        $online = @(Get-AndroidOnlineDevices -AdbPath $adbBin)
    }
    catch [System.TimeoutException] { throw }
    catch {
        Fail 1 $_.Exception.Message
    }
    if ($online.Count -eq 0) {
        Fail 2 'no online device (connect a phone or boot an emulator, then re-run)'
    }

    if ($DeviceId) {
        if ($online -notcontains $DeviceId) {
            Fail 2 "device '$DeviceId' is not online (online: $($online -join ', '))"
        }
        if ($RequireLease) {
            [void](Claim-DeviceLeaseForTarget -Serial $DeviceId -OnlineSerials $online -Reason "android-device $Verb")
        }
        return $DeviceId
    }

    $ordered = @(Get-AndroidDevicePreferenceOrder -Serials $online)
    $candidates = $ordered
    if ($RequireLease) {
        $allLeases = @(Get-DeviceLeases -Holder $script:DeviceHolder | Where-Object { $_.liveness -ne 'foreign-stale' })
        $foreignKeys = @($allLeases | Where-Object { -not $_.mine } | ForEach-Object { $_.id })
        $free = [System.Collections.Generic.List[string]]::new()
        $heldHolders = [System.Collections.Generic.List[string]]::new()
        foreach ($ser in $ordered) {
            $keys = @(Get-AndroidDeviceLeaseKeys -AdbPath $adbBin -Serial $ser -OnlineSerials $online)
            $matchingForeign = @($keys | Where-Object { $_ -in $foreignKeys })
            if ($matchingForeign.Count -eq 0) {
                $free.Add($ser)
            }
            else {
                $holder = $allLeases | Where-Object { $_.id -in $matchingForeign } | Select-Object -First 1
                if ($holder) {
                    $heldHolders.Add("$ser held by $($holder.sessionId) ($($holder.project), '$($holder.reason)')")
                }
            }
        }
        if ($free.Count -eq 0) {
            $detail = if ($heldHolders.Count -gt 0) { ': ' + ($heldHolders -join '; ') } else { '' }
            Fail 3 "every online device is leased by another session$detail"
        }
        $candidates = @($free.ToArray())
    }

    if ($candidates.Count -gt 1 -and $script:ModuleWasNamed) {
        $matchedMod = @()
        foreach ($ser in $candidates) {
            $ff = Get-AndroidDeviceFormFactor -AdbPath $adbBin -Serial $ser
            $modCheck = Resolve-AndroidModuleForDevice -AndroidConfig $script:Config -ModuleName $Module -ModuleWasNamed $true -FormFactor $ff
            if ($modCheck.ok) { $matchedMod += $ser }
        }
        if ($matchedMod.Count -eq 1) {
            if ($RequireLease) {
                [void](Claim-DeviceLeaseForTarget -Serial $matchedMod[0] -OnlineSerials $online -Reason "android-device $Verb")
            }
            return $matchedMod[0]
        }
        if ($matchedMod.Count -gt 1) {
            $candidates = $matchedMod
        }
    }

    if ($candidates.Count -gt 1) {
        # Collapse USB + wireless aliases of a single physical device before declaring ambiguity.
        $byHw = @{}
        foreach ($ser in $candidates) {
            if ($ser -match '^emulator-\d+$') {
                $byHw["emu:$ser"] = @($ser)
                continue
            }
            $hw = Get-AndroidHardwareSerial -AdbPath $adbBin -Serial $ser
            $hwKey = if ($hw) { "hw:$hw" } else { "raw:$ser" }
            if (-not $byHw.ContainsKey($hwKey)) { $byHw[$hwKey] = @() }
            $byHw[$hwKey] += $ser
        }
        if ($byHw.Keys.Count -eq 1) {
            $aliases = @($byHw.Values | Select-Object -First 1)
            $preferred = $aliases | Where-Object { $_ -notmatch '[:.]' -and $_ -notlike 'adb-*' } | Select-Object -First 1
            $chosen = if ($preferred) { $preferred } else { $aliases[0] }
            if ($RequireLease) {
                [void](Claim-DeviceLeaseForTarget -Serial $chosen -OnlineSerials $online -Reason "android-device $Verb")
            }
            return $chosen
        }
        Fail 3 "multiple online devices ($($candidates -join ', ')); pass -DeviceId"
    }

    if ($RequireLease) {
        [void](Claim-DeviceLeaseForTarget -Serial $candidates[0] -OnlineSerials $online -Reason "android-device $Verb")
    }
    return $candidates[0]
}

function Find-InstalledPackageOnDevice {
    param([string]$Id)
    if ($Package) { return $Package }
    $base = $script:Config.packageId
    $dbg = $script:Config.debugPackageId
    if (-not $base -and -not $dbg) { return $null }
    $primary = if ($Release) { $base } else { $dbg }
    $fallback = if ($Release) { $dbg } else { $base }
    $adbBin = Require-Adb
    foreach ($cand in @($primary, $fallback)) {
        if (-not $cand) { continue }
        $pmRes = Invoke-AndroidAdb -AdbPath $adbBin -Arguments @('-s', $Id, 'shell', 'pm', 'list', 'packages', $cand)
        foreach ($line in $pmRes.Lines) {
            if ($line.Trim() -eq "package:$cand") { return $cand }
        }
    }
    return $null
}

function Resolve-TargetPackage {
    param([string]$Id)
    $found = Find-InstalledPackageOnDevice $Id
    if ($found) { return $found }
    if ($Package) { Fail 4 "package '$Package' is not installed on $Id" }
    $base = $script:Config.packageId
    $dbg = $script:Config.debugPackageId
    if (-not $base -and -not $dbg) {
        Fail 4 "no packageId configured in .sza-profile.json android block and -Package was not given"
    }
    Fail 4 "neither '$dbg' nor '$base' is installed on $Id (install first)"
}

function Get-AppLogFilterPatterns {
    param([string]$ResolvedPkg)
    $list = [System.Collections.Generic.List[string]]::new()
    foreach ($item in @($ResolvedPkg, $script:Config.debugPackageId, $script:Config.packageId)) {
        if ($item) { $list.Add([regex]::Escape($item)) }
    }
    foreach ($extra in @($script:Config.logExtraPatterns)) {
        if ($extra) { $list.Add($extra) }
    }
    return @($list | Select-Object -Unique)
}

function Read-AppErrorsSinceCursor {
    param(
        [string]$Id,
        [string]$ResolvedPkg,
        [string]$Cursor,
        [int]$TailLines = 300
    )
    $rawLines = @(Get-AndroidLogcatLines -Id $Id -TailLines $TailLines)
    $windowLines = Select-AndroidLogLinesAfter -Lines $rawLines -Cursor $Cursor

    $basePkg = if ($script:Config.packageId) { $script:Config.packageId } else { $ResolvedPkg }
    $appPids = @()
    if ($ResolvedPkg) {
        $pidofOut = (Invoke-Adb $Id @('shell', 'pidof', $ResolvedPkg) -AllowFail) -join ' '
        $appPids += @($pidofOut -split '\s+' | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
        $psOut = (Invoke-Adb $Id @('shell', 'ps', '-A', '-o', 'PID,NAME') -AllowFail) -join "`n"
        foreach ($row in ($psOut -split "`r?`n")) {
            if ($row -match '^\s*(?<p>\d+)\s+(?<n>\S+)\s*$') {
                $nm = $Matches['n']
                if ($nm -eq $ResolvedPkg -or $nm.StartsWith("${ResolvedPkg}:")) { $appPids += [int]$Matches['p'] }
            }
        }
    }
    if ($basePkg) { $appPids += Get-AndroidAppPidsFromLog -Lines $rawLines -BasePackage $basePkg }
    $appPids = @($appPids | Sort-Object -Unique)

    $patterns = Get-AppLogFilterPatterns -ResolvedPkg $ResolvedPkg
    $appLines = @(Select-AndroidAppLogLines -Lines $windowLines -AppPids $appPids -TextPatterns $patterns)
    $errLines = @(Select-AndroidAppErrorLines -Lines $appLines)

    $newestTs = $Cursor
    for ($i = $rawLines.Count - 1; $i -ge 0; $i--) {
        $ts = Get-AndroidLogLineTimestamp $rawLines[$i]
        if ($ts) { $newestTs = $ts; break }
    }

    return [ordered]@{
        rawLines = $rawLines
        appLines = $appLines
        errLines = $errLines
        newestTs = $newestTs
    }
}

function Capture-DeviceScreenshot {
    param([string]$Id, [string]$OutBaseName)
    $scratch = Get-ScratchDir
    $local = Join-Path $scratch "${OutBaseName}.png"
    $remote = '/sdcard/_sza_shot.png'
    Invoke-Adb $Id @('shell', 'screencap', '-p', $remote) -AllowFail | Out-Null
    $remoteSize = (Invoke-Adb $Id @('shell', 'stat', '-c', '%s', $remote) -AllowFail) -join ''
    if ($remoteSize.Trim() -notmatch '^[1-9][0-9]*$') {
        $displayRaw = (Invoke-Adb $Id @('shell', 'dumpsys', 'SurfaceFlinger', '--display-id') -AllowFail) -join "`n"
        if ($displayRaw -match 'Display\s+(\d+)') {
            Invoke-Adb $Id @('shell', 'screencap', '-p', '-d', $Matches[1], $remote) | Out-Null
        }
    }
    Invoke-Adb $Id @('pull', $remote, $local) | Out-Null
    Invoke-Adb $Id @('shell', 'rm', '-f', $remote) -AllowFail | Out-Null
    if (-not (Test-SzaFileDoPath -Path $local -PathType Leaf)) { Fail 7 'screenshot pull produced no file' }

    $winDump = (Invoke-Adb $Id @('shell', 'dumpsys', 'window') -AllowFail) -join "`n"
    $window = Get-AndroidFocusedWindowName $winDump
    $secure = Test-AndroidSecureWindowFromDump $winDump
    $skipReason = Get-AndroidFrameSkipReason -Path $local
    $treeFile = $null
    $treeNodes = 0
    if ($secure) {
        $treeLocal = Join-Path $scratch "${OutBaseName}_tree.xml"
        $treeRead = Read-AndroidUiTreeOnce -AdbPath (Require-Adb) -Id $Id -NoIdle:$NoIdle
        if ($treeRead.ok) {
            Set-SzaFileDoText -Path $treeLocal -Content ([string]$treeRead.xml) -Replace
            $treeFile = $treeLocal
            $treeNodes = ([regex]'<node\b').Matches($treeRead.xml).Count
        }
    }
    return [ordered]@{
        file         = $local
        window       = $window
        secureWindow = $secure
        frameSkip    = $skipReason
        treeFile     = $treeFile
        treeNodes    = $treeNodes
    }
}

function Invoke-AndroidStepAftermath {
    <#
    .SYNOPSIS
        Unified step response: waits until screen changes and settles (or FixedPauseMs), reads screen + optional shot + errors since last step.
    #>
    param(
        [string]$Id,
        [string]$ResolvedPkg,
        [string]$BeforeStateHash = '',
        [string]$ActionLine = '',
        [object]$ActionData = @{}
    )
    $screenHint = Resolve-AndroidScreenHint -AndroidConfig $script:Config -ScreenName $Screen
    $useNoIdle = [bool]$NoIdle
    $pauseMs = $FixedPauseMs
    if ($null -ne $screenHint) {
        if (-not $PSBoundParameters.ContainsKey('NoIdle') -and (Get-AndroidPropSafe $screenHint 'noIdle' $false)) {
            $useNoIdle = $true
        }
        if ($pauseMs -le 0) {
            $hintPause = [int](Get-AndroidPropSafe $screenHint 'fixedPauseMs' 0)
            if ($hintPause -gt 0) { $pauseMs = $hintPause }
        }
    }

    $scratch = Get-ScratchDir
    $stamp = Get-DeviceStamp
    $safeDev = $Id -replace '[^A-Za-z0-9_.-]', '_'
    $treeFile = Join-Path $scratch "uitree_${safeDev}_${stamp}.xml"
    $adbBin = Require-Adb

    $graceMs = [Math]::Min(700, [Math]::Max(20, $SettlePollMs * 4))
    $settled = Wait-AndroidScreenSettle -AdbPath $adbBin -Id $Id -Destination $treeFile `
        -BeforeStateHash $BeforeStateHash -TimeoutMs $SettleTimeoutMs -PollMs $SettlePollMs -NoChangeGraceMs $graceMs `
        -FixedPauseMs $pauseMs -NoIdle:$useNoIdle -Package $ResolvedPkg
    if (-not $settled.ok) {
        Fail 7 "screen read failed after action ($($settled.raw))"
    }

    $shotObj = $null
    if ($Shot) {
        $shotObj = Capture-DeviceScreenshot -Id $Id -OutBaseName "${safeDev}_${stamp}"
    }

    $errorsObj = $null
    if (-not $NoErrors) {
        $cursorPath = Get-StepCursorPath $Id
        $cursor = Read-AndroidStepCursor -Path $cursorPath
        $logRead = Read-AppErrorsSinceCursor -Id $Id -ResolvedPkg $ResolvedPkg -Cursor $cursor.lastStep
        Write-AndroidStepCursor -Path $cursorPath -RunStart $cursor.runStart -LastStep $logRead.newestTs
        $errorsObj = [ordered]@{
            count = $logRead.errLines.Count
            since = $cursor.lastStep
            lines = @($logRead.errLines | Select-Object -First 30)
        }
    }

    $visibleNodes = if ($Ids) { @($settled.nodes) } else { @($settled.nodes | Where-Object { $_.labelled }) }
    $payload = [ordered]@{}
    foreach ($k in $ActionData.Keys) { $payload[$k] = $ActionData[$k] }
    $payload['settled'] = $settled.settled
    $payload['changed'] = $settled.changed
    $payload['settleMs'] = $settled.settleMs
    $payload['screen'] = [ordered]@{
        window    = $settled.window
        layout    = $settled.layout
        stateHash = $settled.stateHash
        source    = $settled.source
        file      = $treeFile
        count     = $visibleNodes.Count
        nodes     = $visibleNodes
    }
    $payload['shot'] = $shotObj
    $payload['errors'] = $errorsObj

    if ($Json) { Emit-Ok $payload }

    if ($ActionLine) { Write-InfoLine $ActionLine 'Green' }
    Write-Output ("SETTLED={0} changed={1} ({2} ms, {3}) WINDOW={4} LAYOUT={5}" -f `
        $settled.settled, $settled.changed, $settled.settleMs, $settled.source, $settled.window, $settled.layout)
    foreach ($n in ($visibleNodes | Select-Object -First 30)) {
        $st = "$(if ($n.focused) { ' [focused]' })$(if ($n.checked) { ' [checked]' })"
        Write-Output ("  {0,-36} {1,-4} {2,-24} tap {3},{4}{5}" -f `
            $n.label.Replace("`n", ' '), $n.source, $n.resIdShort, $n.tapX, $n.tapY, $st)
    }
    if ($shotObj) {
        Write-InfoLine "SHOT $($shotObj.file)" 'Green'
        if ($shotObj.secureWindow) {
            Write-InfoLine "NOTE FLAG_SECURE active on $($shotObj.window); tree=$($shotObj.treeFile)" 'Yellow'
        }
    }
    if ($errorsObj) {
        $errColor = if ($errorsObj.count -gt 0) { 'Red' } else { 'Cyan' }
        Write-InfoLine "ERRORS $($errorsObj.count) (since '$($errorsObj.since)')" $errColor
        foreach ($el in $errorsObj.lines) { Write-Output "  ERR: $el" }
    }
    Release-RunOwnedLeases
    exit 0
}

function Read-StateScalar {
    param([string]$Id, [string]$Key)
    if ($Key -eq 'volume.music') {
        return (Read-AndroidMediaVolume -AdbPath (Require-Adb) -Serial $Id).volume
    }
    $raw = (Invoke-Adb $Id (Get-AndroidStateReadCommand -Key $Key) -AllowFail) -join "`n"
    return (ConvertFrom-AndroidStateReading -Key $Key -Text $raw)
}

function Save-StateOriginal {
    param([string]$Id, [string]$Key)
    $path = Get-StateJournalPath $Id
    $journal = Read-AndroidStateJournal -Path $path
    if ($null -eq $journal) { $journal = New-AndroidStateJournal -Serial (Get-StateKeyForDevice $Id) }
    if ($journal.entries.Contains($Key)) { return }
    $policy = if ($Key -eq 'volume.music' -and (Test-IsPhysicalAndroidDevice $Id)) { 'mute' } else { '' }
    Add-AndroidStateOriginal -Journal $journal -Key $Key -Original (Read-StateScalar $Id $Key) -Policy $policy | Out-Null
    Write-AndroidStateJournal -Path $path -Journal $journal
}

function Get-DataStoreSnapshot {
    param([string]$Id, [string]$Pkg)
    $files = [ordered]@{}
    $bytesByName = @{}
    $allowed = @($script:Config.dataStoreFiles)
    if ($allowed.Count -eq 0) { return @{ Files = $files; Bytes = $bytesByName } }
    $listing = (Invoke-Adb $Id @('shell', "run-as $Pkg ls files/datastore") -AllowFail) -join "`n"
    foreach ($line in ($listing -split "`r?`n")) {
        $name = $line.Trim()
        if ($name -cnotin $allowed) { continue }
        $encoded = (Invoke-Adb $Id @('shell', "run-as $Pkg base64 files/datastore/$name") -AllowFail) -join ''
        if ($encoded -notmatch '^[A-Za-z0-9+/=\s]+$') { continue }
        $bytes = [Convert]::FromBase64String(($encoded -replace '\s', ''))
        $files[$name] = Get-AndroidSha256Hex -Bytes $bytes
        $bytesByName[$name] = $bytes
    }
    return @{ Files = $files; Bytes = $bytesByName }
}

function Invoke-StateRestoreAll {
    param([string]$Id, [string]$Path, [switch]$ReportOnly)
    $drift = [System.Collections.Generic.List[object]]::new()
    $journal = Read-AndroidStateJournal -Path $Path
    if ($null -eq $journal) { return $drift.ToArray() }

    foreach ($key in @($journal.entries.Keys)) {
        $entry = $journal.entries[$key]
        $original = $entry.original
        if ($key -eq 'volume.music') {
            $policy = if ($entry -is [System.Collections.IDictionary] -and $entry.Contains('policy')) { [string]$entry['policy'] } else { '' }
            $enforceMute = (Test-IsPhysicalAndroidDevice $Id) -or ($policy -eq 'mute')
            $readNow = Read-AndroidMediaVolume -AdbPath (Require-Adb) -Serial $Id
            if ($enforceMute) {
                if ($readNow.ok -and $readNow.volume -eq 0) { continue }
                if (-not $ReportOnly) {
                    [void](Set-AndroidMediaVolume -AdbPath (Require-Adb) -Serial $Id -Volume 0)
                }
                $drift.Add([pscustomobject]@{
                        key      = $key
                        current  = $(if ($readNow.ok) { $readNow.volume } else { $null })
                        original = $original
                        target   = 0
                        action   = 'mute'
                    })
                continue
            }
            $now = if ($readNow.ok) { $readNow.volume } else { $null }
            if (-not (Compare-AndroidStateScalar -Original $original -Current $now)) { continue }
            if (-not $ReportOnly) {
                $targetVol = 0
                $parsed = 0
                if ($null -ne $original -and [int]::TryParse("$original", [ref]$parsed) -and $parsed -ge 0) {
                    $targetVol = $parsed
                }
                [void](Set-AndroidMediaVolume -AdbPath (Require-Adb) -Serial $Id -Volume $targetVol)
            }
            $drift.Add([pscustomobject]@{ key = $key; current = $now; original = $original; action = 'restore' })
            continue
        }
        if ($key -like 'datastore.*') {
            $pkg = $key.Substring('datastore.'.Length)
            $pmList = (Invoke-Adb $Id @('shell', 'pm', 'list', 'packages', $pkg) -AllowFail) -join "`n"
            if ($pmList -notmatch "package:$([regex]::Escape($pkg))\b") { continue }
            $recorded = [ordered]@{}
            foreach ($name in $original.files.Keys) {
                if ($name -cin @($script:Config.dataStoreFiles)) { $recorded[$name] = $original.files[$name] }
            }
            $current = (Get-DataStoreSnapshot $Id $pkg).Files
            $fileDrift = @(Compare-AndroidStateFiles -Recorded $recorded -Current $current)
            if ($fileDrift.Count -eq 0) { continue }
            if (-not $ReportOnly) {
                Invoke-Adb $Id @('shell', 'am', 'force-stop', $pkg) -AllowFail | Out-Null
                $saved = Get-StateDataStoreDir -JournalPath $Path -Pkg $pkg
                foreach ($d in $fileDrift) {
                    if ($d.Action -eq 'remove') {
                        Invoke-Adb $Id @('shell', "run-as $pkg rm -f files/datastore/$($d.Name)") -AllowFail | Out-Null
                        continue
                    }
                    $tmp = "/data/local/tmp/sza_state_$($d.Name)"
                    Invoke-Adb $Id @('push', (Join-Path $saved $d.Name), $tmp) -AllowFail | Out-Null
                    Invoke-Adb $Id @('shell', "chmod 644 $tmp") -AllowFail | Out-Null
                    Invoke-Adb $Id @('shell', "run-as $pkg cp $tmp files/datastore/$($d.Name)") -AllowFail | Out-Null
                    Invoke-Adb $Id @('shell', "rm -f $tmp") -AllowFail | Out-Null
                }
            }
            foreach ($d in $fileDrift) {
                $drift.Add([pscustomobject]@{ key = "$key/$($d.Name)"; current = $current[$d.Name]; original = $recorded[$d.Name]; action = $d.Action })
            }
            continue
        }
        $now = Read-StateScalar $Id $key
        if (-not (Compare-AndroidStateScalar -Original $original -Current $now)) { continue }
        if (-not $ReportOnly) {
            Invoke-Adb $Id (Get-AndroidStateRestoreCommand -Key $key -Original $original) | Out-Null
        }
        $drift.Add([pscustomobject]@{ key = $key; current = $now; original = $original; action = 'restore' })
    }

    foreach ($remotePath in @($journal.pushedFiles)) {
        if (-not (Test-AndroidSafeCleanupPath $remotePath)) { continue }
        $quoted = "'" + ($remotePath -replace "'", "'\''") + "'"
        $exists = ((Invoke-Adb $Id @('shell', "stat -c '%F' $quoted") -AllowFail) -join '').Trim()
        if (-not $exists -or $exists -match 'No such file') { continue }
        if (-not $ReportOnly) {
            Invoke-Adb $Id @('shell', "rm -rf $quoted") -AllowFail | Out-Null
        }
        $drift.Add([pscustomobject]@{ key = "file:$remotePath"; current = 'present'; original = 'absent'; action = 'remove' })
    }

    return $drift.ToArray()
}

function Remove-StateJournalFiles {
    param([string]$Path)
    Remove-SzaFileDoItem -Path $Path -Permanent -NoUndo
    Remove-SzaFileDoItem -Path ([System.IO.Path]::ChangeExtension($Path, '.datastore')) -Permanent -NoUndo
}

function Assert-DeviceNotProtected {
    param([string]$Id, [string]$ActionName)
    $hw = Get-AndroidHardwareSerial -AdbPath (Require-Adb) -Serial $Id
    if (Test-AndroidProtectedDevice -Serial $Id -HardwareSerial $hw -ProtectedSerials $script:ProtectedSerials) {
        Fail 5 "$ActionName refused: device '$Id' (hw='$hw') is in the protected device list and must never be wiped or uninstalled, even with -Yes"
    }
}

try {
switch ($Verb.ToLowerInvariant()) {

    'help' {
        $verbs = 'help,boot,devices,ready,props,current,install,uninstall,start,launch,stop,tap,tap-id,tap-label,type,set-text,text,swipe,key,rotary,screen,uidump,picture,shot,clip-check,log,logcat-clear,log-clear,pull,push,prefs,shell,font-scale,animations-off,state-begin,state-check,restore,wipe-data,clear'
        if ($Json) { Emit-Ok @{ verbs = $verbs } }
        Write-InfoLine 'android-device.ps1 - shared Android testing CLI (HARNESS-PROFILE rule 20)' 'Cyan'
        Write-InfoLine 'Usage: pwsh -NoProfile -File tools/harness.ps1 devices/android-device <verb> [options]' 'Gray'
        Write-InfoLine "Verbs: $verbs" 'White'
        exit 0
    }

    'boot' {
        if ($Avd -cnotmatch '^[A-Za-z0-9._-]{1,92}$') { Fail 1 "boot needs -Avd <name> (got '$Avd')" }
        if ($MemoryMb -ne 0 -and ($MemoryMb -lt 512 -or $MemoryMb -gt 16384)) { Fail 1 "-MemoryMb must be 512..16384 (got $MemoryMb)" }
        $bootFlags = @(Get-AndroidEmulatorBootFlags -ReadOnly:$ReadOnly -NoAudio:$NoAudio -NoSnapshot:$NoSnapshot -NoSnapshotSave:$NoSnapshotSave -MemoryMb $MemoryMb)
        $avdKey = "avd:$Avd"
        $isRobot = ([string]$env:SZA_TICKET_SOURCE -ieq 'robot')
        $effectiveWaitSec = Resolve-AndroidBootWaitSec -IsRobot $isRobot -WaitSecPassed ($PSBoundParameters.ContainsKey('WaitSec')) -WaitSec $WaitSec
        $passTicket = if ($env:SZA_PQ_PERMIT_ID) { [string]$env:SZA_PQ_PERMIT_ID } else { [string]$env:SZA_PASS_TICKET }
        $repoKey = if ($env:SZA_PQ_PERMIT_REPO) { [string]$env:SZA_PQ_PERMIT_REPO } else { Split-Path -Leaf (Get-SzaProjectRoot) }
        $passId = [string]$env:SZA_PQ_PERMIT_PASS
        $waitMarkerPath = if ($env:SZA_PASS_TICKET) { Join-Path (Join-Path (Get-SzaPath 'tempDir') $env:SZA_PASS_TICKET) 'device-wait.json' } else { '' }
        # Placement comes before the claim: the slot cap is counted per host (CANONR-1520). An AVD that already runs
        # keeps its host, which the remote record says.
        $adbBin = Require-Adb
        Start-AndroidAdbServerDetached -AdbPath $adbBin
        $serial = Find-AndroidAvdSerial -AdbPath $adbBin -Avd $Avd
        $place = @{ Host = $null; Reason = $null }
        $side = ''
        if (-not $serial) {
            $place = Resolve-AndroidBootHost -Avd $Avd -AdbPath $adbBin -LocalOnly:$LocalOnly
            $side = if ($null -ne $place.Host) { 'remote' } else { 'local' }
        }
        $claimSlot = {
            $slotWait = Wait-AndroidEmulatorSlot `
                -AvdKey $avdKey `
                -WaitSec $effectiveWaitSec `
                -IsRobot $isRobot `
                -PassTicket $passTicket `
                -RepoKey $repoKey `
                -PassId $passId `
                -WaitMarkerPath $waitMarkerPath `
                -Claim { Invoke-DeviceLease -Verb Claim -Id $avdKey -Reason 'android-device boot' -Holder $script:DeviceHolder -EmulatorSide $side }
            $leaseAnswer = $slotWait.Lease
            if ($leaseAnswer.Exit -ne 0) {
                if ($leaseAnswer.Exit -ne 3) { Fail 1 $leaseAnswer.Text }
                Fail 3 $leaseAnswer.Text
            }
            if ($leaseAnswer.Outcome -eq 'claimed') { $script:autoLeaseKeys = @($avdKey) }
        }
        . $claimSlot
        # A slot was obtained after all: an earlier marker of this pass no longer speaks for it.
        if ($waitMarkerPath -and [IO.File]::Exists($waitMarkerPath)) { [IO.File]::Delete($waitMarkerPath) }

        $proc = $null
        $remoteBoot = $null
        $started = $false
        if (-not $serial) {
            $localReason = $place.Reason
            if ($null -ne $place.Host) {
                # Marked before the start, so that other claims count this lease on the host.
                Add-AndroidRemoteEmulator -HostConfig $place.Host -Avd $Avd -Port 0
                $remoteBoot = Start-AndroidRemoteBoot -HostConfig $place.Host -Avd $Avd -AdbPath $adbBin -Flags $bootFlags
                if ($remoteBoot.ok) {
                    $serial = "emulator-$($remoteBoot.port)"
                    $started = $true
                }
                else {
                    # The slot was the host's: a local start needs a local one.
                    $localReason = $remoteBoot.reason
                    $remoteBoot = $null
                    $null = Remove-AndroidRemoteEmulator -Avd $Avd
                    $side = 'local'
                    if ($script:autoLeaseKeys -contains $avdKey) {
                        $null = Invoke-DeviceLease -Verb Release -Id $avdKey -Holder $script:DeviceHolder
                        $script:autoLeaseKeys = @()
                    }
                    . $claimSlot
                }
            }
            if ($localReason) { [Console]::Error.WriteLine("android-device: boot starts $Avd on this computer ($localReason)") }
        }
        if (-not $serial) {
            # This session holds the AVD's lease and the host does not list it: the record is stale, and would send the
            # local emulator's calls to the host.
            if ($null -ne (Get-AndroidRemoteEmulator -Avd $Avd)) { $null = Remove-AndroidRemoteEmulator -Avd $Avd }
            $emulatorBin = Find-AndroidEmulator -AdbPath $adbBin
            if (-not $emulatorBin) { Fail 1 'emulator.exe not found (checked SZA_ANDROID_EMULATOR, ANDROID_HOME, ANDROID_SDK_ROOT, the adb SDK folder, SDK default)' }
            $port = Request-AndroidEmulatorPort -Avd $Avd -OnlineSerials @(Get-AndroidEmulatorSerials -AdbPath $adbBin)
            if ($port -eq 0) { Fail 7 'no free emulator port in 5554..5682' }
            $proc = Start-AndroidEmulator -EmulatorPath $emulatorBin -Avd $Avd -Port $port -Flags $bootFlags
            $serial = "emulator-$port"
            $started = $true
        }
        $wait = Wait-AndroidBootCompleted -AdbPath $adbBin -Serial $serial -TimeoutSec $BootTimeoutSec -Process $proc
        $failure = $wait.reason
        if ($wait.ok) {
            $real = Get-AndroidAvdName -AdbPath $adbBin -Serial $serial
            if ($real -ine $Avd) { $failure = "$serial answers as AVD '$real', not '$Avd'" }
        }
        if ($failure) {
            # Only an emulator this run started is stopped.
            if ($null -ne $proc -and -not $proc.HasExited) { try { $proc.Kill($true) } catch { } }
            if ($null -ne $remoteBoot) { Stop-AndroidRemoteBoot -HostConfig $place.Host -Avd $Avd -Port $remoteBoot.port -ProcessId $remoteBoot.processId }
            Fail 7 "boot of '$Avd' failed: $failure"
        }
        $script:result.device = $serial
        $script:keepAutoLeaseOnExit = $true
        # An AVD that already runs keeps the flags it was started with.
        $appliedFlags = if ($started) { $bootFlags } else { @() }
        # Not $remote: that is the -Remote text parameter.
        $onHost = Get-AndroidRemoteEmulator -Serial $serial
        $hostName = if ($null -ne $onHost) { [string]$onHost.host.name } else { 'local' }
        $serverPort = if ($null -ne $onHost) { [int]$onHost.host.tunnelPort } elseif ($env:ANDROID_ADB_SERVER_PORT -match '^\d+$') { [int]$env:ANDROID_ADB_SERVER_PORT } else { 5037 }
        if ($null -ne $onHost -and -not $started -and ($LocalOnly -or $env:SZA_EMULATOR_HOST -ieq 'local')) {
            [Console]::Error.WriteLine("android-device: $Avd already runs on $hostName; the local start was not applied")
        }
        if ($Json) { Emit-Ok @{ serial = $serial; avd = $Avd; started = $started; leaseKey = $avdKey; flags = @($appliedFlags); host = $hostName; adbServerPort = $serverPort } }
        if (-not $started -and $bootFlags.Count -gt 0) { Write-InfoLine "$Avd already runs; not applied: $($bootFlags -join ' ')" 'Yellow' }
        $where = if ($null -ne $onHost) { " on $hostName, adb server port $serverPort" } else { '' }
        Write-InfoLine "BOOTED $Avd on $serial$where (lease $avdKey held)" 'Green'
        exit 0
    }

    'devices' {
        $adbBin = Require-Adb
        Start-AndroidAdbServerDetached -AdbPath $adbBin
        $devs = @(Get-AndroidOnlineDevices -AdbPath $adbBin)
        if ($devs.Count -eq 0) { Fail 2 'no online device' }
        $ordered = @(Get-AndroidDevicePreferenceOrder -Serials $devs)
        $leases = @(Get-DeviceLeases -Holder $script:DeviceHolder | Where-Object { $_.liveness -ne 'foreign-stale' })
        $rows = foreach ($id in $ordered) {
            $res = Invoke-AndroidAdbBounded -AdbPath $adbBin -Id $id -TimeoutMs 10000 -AdbArgs @('shell',
                'getprop ro.product.model; getprop ro.build.version.release; getprop ro.build.version.sdk; getprop ro.build.characteristics')
            $keys = @(Get-AndroidDeviceLeaseKeys -AdbPath $adbBin -Serial $id -OnlineSerials $devs)
            $lease = $leases | Where-Object { $_.id -in $keys } | Select-Object -First 1
            if (-not $res.Ok) {
                [pscustomobject]@{ id = $id; state = 'unresponsive'; physical = ($id -notmatch '^emulator-\d+$'); formFactor = 'unknown'; leasedBy = $(if ($lease) { $lease.sessionId } else { $null }) }
                continue
            }
            $parts = @($res.Output -split "`r?`n") + @('', '', '', '')
            $ff = if ($parts[3] -match '(^|,)\s*watch\s*($|,)') { 'watch' } else { 'phone' }
            [pscustomobject]@{
                id = $id; state = 'ok'; physical = ($id -notmatch '^emulator-\d+$'); formFactor = $ff
                model = $parts[0].Trim(); android = $parts[1].Trim(); sdk = $parts[2].Trim()
                leasedBy = $(if ($lease) { $lease.sessionId } else { $null })
                leaseProject = $(if ($lease) { $lease.project } else { $null })
            }
        }
        if ($Json) { Emit-Ok @($rows) }
        foreach ($r in $rows) {
            $leaseNote = if ($r.leasedBy) { " [leased: $($r.leaseProject)]" } else { '' }
            Write-Output ("  {0,-20} {1,-6} {2} Android {3}{4}" -f $r.id, $r.formFactor, $r.model, $r.android, $leaseNote)
        }
        exit 0
    }

    'ready' {
        $stopReady = {
            param([int]$Code, [string]$State, [string]$Reason, $Data)
            $Data['ready'] = $false
            $Data['state'] = $State
            $Data['statusCode'] = $Code
            $Data['reason'] = $Reason
            if ($Json) { Write-Output ($Data | ConvertTo-Json -Compress -Depth 6) }
            else { Write-InfoLine "NOT READY ($State) - $Reason" 'Yellow' }
            Release-RunOwnedLeases
            if ($StrictExit) { exit $Code }
            exit 0
        }
        $adbBin = Find-AndroidAdb
        $readyData = [ordered]@{
            ready = $false; state = 'unknown'; statusCode = 0; adbPath = $adbBin
            devices = @(); selectedDevice = $null; formFactor = $null; module = $null
            package = $null; installed = $null; versionName = $null; expectedVersion = $ExpectedVersion
            versionMatch = $null; leaseKeys = @(); reason = $null
        }
        if (-not $adbBin) { & $stopReady 1 'no-adb' 'adb.exe not found' $readyData }
        $script:adb = $adbBin
        Start-AndroidAdbServerDetached -AdbPath $adbBin
        $online = @(Get-AndroidOnlineDevices -AdbPath $adbBin)
        $ordered = @(Get-AndroidDevicePreferenceOrder -Serials $online)
        $readyData.devices = $ordered
        if ($ordered.Count -eq 0) { & $stopReady 2 'no-device' 'no online device' $readyData }

        $selected = $null
        if ($DeviceId) {
            if ($ordered -notcontains $DeviceId) { & $stopReady 2 'no-device' "device '$DeviceId' not online" $readyData }
            $selected = $DeviceId
        }
        elseif ($ClaimFree) {
            $leases = @(Get-DeviceLeases -Holder $script:DeviceHolder | Where-Object { $_.liveness -ne 'foreign-stale' })
            $foreign = @($leases | Where-Object { -not $_.mine } | ForEach-Object { $_.id })
            foreach ($cand in $ordered) {
                if ($script:ModuleWasNamed) {
                    $ff0 = Get-AndroidDeviceFormFactor -AdbPath $adbBin -Serial $cand
                    $mc0 = Resolve-AndroidModuleForDevice -AndroidConfig $script:Config -ModuleName $Module -ModuleWasNamed $true -FormFactor $ff0
                    if (-not $mc0.ok) { continue }
                }
                $keys = @(Get-AndroidDeviceLeaseKeys -AdbPath $adbBin -Serial $cand -OnlineSerials $ordered)
                if (@($keys | Where-Object { $_ -in $foreign }).Count -eq 0) {
                    $selected = $cand; break
                }
            }
            if (-not $selected) { & $stopReady 7 'all-devices-leased' 'every eligible online device is leased by another session' $readyData }
        }
        elseif ($ordered.Count -eq 1) {
            $selected = $ordered[0]
        }
        else {
            if ($script:ModuleWasNamed) {
                $matched = @($ordered | Where-Object {
                    $ff0 = Get-AndroidDeviceFormFactor -AdbPath $adbBin -Serial $_
                    (Resolve-AndroidModuleForDevice -AndroidConfig $script:Config -ModuleName $Module -ModuleWasNamed $true -FormFactor $ff0).ok
                })
                if ($matched.Count -eq 1) { $selected = $matched[0] }
            }
            if (-not $selected) { & $stopReady 3 'multiple-devices' "multiple online devices ($($ordered -join ', '))" $readyData }
        }

        $readyData.selectedDevice = $selected
        $ff = Get-AndroidDeviceFormFactor -AdbPath $adbBin -Serial $selected
        $readyData.formFactor = $ff
        $modRes = Resolve-AndroidModuleForDevice -AndroidConfig $script:Config -ModuleName $Module -ModuleWasNamed $script:ModuleWasNamed -FormFactor $ff
        if (-not $modRes.ok) { & $stopReady 8 'form-factor-mismatch' $modRes.error $readyData }
        $readyData.module = $modRes.name

        if ($Claim -or $ClaimFree) {
            $keys = @(Get-AndroidDeviceLeaseKeys -AdbPath $adbBin -Serial $selected -OnlineSerials $ordered)
            $cl = Invoke-DeviceLease -Verb Claim -Id $keys -Reason 'android-device ready' -Holder $script:DeviceHolder
            if ($cl.Exit -eq 3) { & $stopReady 7 'device-leased' $cl.Text $readyData }
            if ($cl.Exit -ne 0) { & $stopReady 7 'lease-error' $cl.Text $readyData }
            $readyData.leaseKeys = $keys
            if ($cl.Outcome -eq 'claimed' -and $KeepLease) {
                $script:keepAutoLeaseOnExit = $true
            }
            elseif ($cl.Outcome -eq 'claimed') {
                $script:autoLeaseKeys = @($script:autoLeaseKeys + $keys | Select-Object -Unique)
            }
            if ($cl.Outcome -eq 'claimed' -and (Test-IsPhysicalAndroidDevice $selected)) {
                try { [void](Set-AndroidMediaVolume -AdbPath $adbBin -Serial $selected -Volume 0) } catch { }
            }
        }

        $pkgToCheck = if ($Package) { $Package } elseif ($Release) { $script:Config.packageId } else { $script:Config.debugPackageId }
        if ($pkgToCheck) {
            $readyData.package = $pkgToCheck
            $foundPkg = Find-InstalledPackageOnDevice $selected
            if (-not $foundPkg) {
                $readyData.installed = $false
                & $stopReady 4 'package-not-installed' "package '$pkgToCheck' is not installed on $selected" $readyData
            }
            $readyData.package = $foundPkg
            $readyData.installed = $true
            $dump = (Invoke-Adb $selected @('shell', 'dumpsys', 'package', $foundPkg) -AllowFail) -join "`n"
            if ($dump -match 'versionName=([^\s]+)') { $readyData.versionName = $Matches[1] }
            if ($ExpectedVersion) {
                $readyData.versionMatch = ($readyData.versionName -ceq $ExpectedVersion)
                if (-not $readyData.versionMatch) {
                    & $stopReady 5 'version-mismatch' "installed '$($readyData.versionName)' != expected '$ExpectedVersion'" $readyData
                }
            }
        }

        $readyData.ready = $true
        $readyData.state = 'ready'
        if ($Json) { Write-Output ($readyData | ConvertTo-Json -Compress -Depth 6) }
        else { Write-InfoLine "READY $selected ($ff, module=$($readyData.module), pkg=$($readyData.package))" 'Green' }
        Release-RunOwnedLeases
        exit 0
    }

    'props' {
        $id = Select-TargetDevice
        $script:result.device = $id
        $model = (Invoke-Adb $id @('shell', 'getprop', 'ro.product.model') | Out-String).Trim()
        $rel = (Invoke-Adb $id @('shell', 'getprop', 'ro.build.version.release') | Out-String).Trim()
        $sdk = (Invoke-Adb $id @('shell', 'getprop', 'ro.build.version.sdk') | Out-String).Trim()
        $density = (Invoke-Adb $id @('shell', 'wm', 'density') | Out-String).Trim()
        $size = (Invoke-Adb $id @('shell', 'wm', 'size') | Out-String).Trim()
        $ff = Get-AndroidDeviceFormFactor -AdbPath (Require-Adb) -Serial $id
        $data = [ordered]@{ id = $id; formFactor = $ff; model = $model; android = $rel; sdk = $sdk; density = $density; size = $size }
        if ($Json) { Emit-Ok $data }
        Write-Output "device : $id ($ff)`nmodel  : $model`nandroid: $rel (SDK $sdk)`n$density`n$size"
        exit 0
    }

    'current' {
        $id = Select-TargetDevice
        $script:result.device = $id
        $dump = Invoke-Adb $id @('shell', 'dumpsys', 'activity', 'activities') -AllowFail
        $line = ($dump -split "`r?`n" | Where-Object { $_ -match 'ResumedActivity' } | Select-Object -First 1)
        if (-not $line) {
            $win = Invoke-Adb $id @('shell', 'dumpsys', 'window', 'windows') -AllowFail
            $line = ($win -split "`r?`n" | Where-Object { $_ -match 'mCurrentFocus' } | Select-Object -First 1)
        }
        $line = if ($line) { $line.Trim() } else { '(unknown)' }
        if ($Json) { Emit-Ok @{ id = $id; current = $line } }
        Write-Output $line
        exit 0
    }

    'install' {
        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        $ff = Get-AndroidDeviceFormFactor -AdbPath (Require-Adb) -Serial $id
        $modRes = Resolve-AndroidModuleForDevice -AndroidConfig $script:Config -ModuleName $Module -ModuleWasNamed $script:ModuleWasNamed -FormFactor $ff
        if (-not $modRes.ok) { Fail 1 $modRes.error }
        $effFlavor = if ($script:FlavorWasNamed) { $Flavor } else { $script:Config.defaultFlavor }
        $abiRaw = ((Invoke-Adb $id @('shell', 'getprop', 'ro.product.cpu.abilist') -AllowFail) -join '').Trim()
        $abis = @($abiRaw -split ',' | Where-Object { $_ } | ForEach-Object { $_.Trim() })
        $apkRes = Resolve-AndroidApkPath -RepoRoot $script:Config.repoRoot -ModuleEntry $modRes.entry -Flavor $effFlavor -DeviceAbis $abis -ExplicitApk $Apk
        if (-not $apkRes.ok) { Fail 1 $apkRes.error }
        Invoke-AndroidApkInstall -Id $id -ApkPath $apkRes.path
        if ($Json) { Emit-Ok @{ id = $id; module = $modRes.name; flavor = $effFlavor; apk = $apkRes.path } }
        Write-InfoLine "INSTALLED $($apkRes.path) on $id" 'Green'
        Release-RunOwnedLeases
        exit 0
    }

    'uninstall' {
        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        Assert-DeviceNotProtected -Id $id -ActionName 'uninstall'
        $pkg = Resolve-TargetPackage $id
        $script:result.package = $pkg
        if (-not $Yes) { Fail 5 "uninstall refused: removes $pkg from $id. Re-run with -Yes to confirm." }
        Invoke-Adb $id @('uninstall', $pkg) | Out-Null
        if ($Json) { Emit-Ok @{ id = $id; package = $pkg } }
        Write-InfoLine "UNINSTALLED $pkg from $id" 'Green'
        Release-RunOwnedLeases
        exit 0
    }

    'wipe-data' {
        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        Assert-DeviceNotProtected -Id $id -ActionName 'wipe-data'
        $pkg = Resolve-TargetPackage $id
        $script:result.package = $pkg
        if (-not $Yes) {
            Fail 5 "wipe-data refused: erases $pkg data and grants on $id. Re-run with -Yes, or use logcat-clear to clear logs."
        }
        $out = Invoke-Adb $id @('shell', 'pm', 'clear', $pkg) -AllowFail
        if (($out -join '') -notmatch 'Success') { Fail 7 "pm clear did not report Success: $($out -join ' ')" }
        if ($Json) { Emit-Ok @{ id = $id; package = $pkg } }
        Write-InfoLine "WIPED data for $pkg on $id" 'Green'
        Release-RunOwnedLeases
        exit 0
    }

    'clear' {
        Fail 5 "the 'clear' verb was removed because it is ambiguous: use 'logcat-clear' to clear logs or 'wipe-data -Yes' to erase app data."
    }

    { $_ -in 'start', 'launch' } {
        $id = Select-TargetDevice -RequireLease
        $pkg = Resolve-TargetPackage $id
        $script:result.device = $id; $script:result.package = $pkg
        $ff = Get-AndroidDeviceFormFactor -AdbPath (Require-Adb) -Serial $id
        $modRes = Resolve-AndroidModuleForDevice -AndroidConfig $script:Config -ModuleName $Module -ModuleWasNamed $script:ModuleWasNamed -FormFactor $ff
        if (-not $modRes.ok) { Fail 1 $modRes.error }
        $screenHint = Resolve-AndroidScreenHint -AndroidConfig $script:Config -ScreenName $Screen
        $activity = if ($screenHint) { [string](Get-AndroidPropSafe $screenHint 'activity' '') } else { '' }
        if (-not $activity -and $null -ne $modRes.entry) {
            $activity = [string](Get-AndroidPropSafe $modRes.entry 'mainActivity' '')
        }
        $beforeHash = ''
        if (-not $NoWait) {
            $pre = Read-AndroidUiTreeOnce -AdbPath (Require-Adb) -Id $id -NoIdle:$NoIdle -Package $pkg
            if ($pre.ok) {
                $preWin = Get-AndroidFocusedWindowName ((Invoke-Adb $id @('shell', 'dumpsys', 'window') -AllowFail) -join "`n")
                $beforeHash = Get-AndroidScreenStateHash -Window $preWin -Nodes @(Get-AndroidUiNodes ([xml]$pre.xml))
            }
        }
        if ($activity) {
            Invoke-Adb $id @('shell', 'am', 'start', '-a', 'android.intent.action.MAIN', '-c', 'android.intent.category.LAUNCHER', '-n', "$pkg/$activity") | Out-Null
        }
        else {
            Invoke-Adb $id @('shell', 'monkey', '-p', $pkg, '-c', 'android.intent.category.LAUNCHER', '1') | Out-Null
        }
        try {
            $jp = Get-StateJournalPath $id
            $activeJournal = Read-AndroidStateJournal -Path $jp
            if ($null -ne $activeJournal -and (Add-AndroidTrackedPackage -Journal $activeJournal -PackageName $pkg)) {
                Write-AndroidStateJournal -Path $jp -Journal $activeJournal
            }
        }
        catch { }
        if ($NoWait) {
            if ($Json) { Emit-Ok @{ id = $id; package = $pkg; activity = $activity } }
            Write-InfoLine "STARTED $pkg/$activity on $id" 'Green'
            Release-RunOwnedLeases
            exit 0
        }
        Invoke-AndroidStepAftermath -Id $id -ResolvedPkg $pkg -BeforeStateHash $beforeHash `
            -ActionLine "STARTED $pkg/$activity on $id" -ActionData @{ id = $id; package = $pkg; activity = $activity }
    }

    'stop' {
        $id = Select-TargetDevice -RequireLease
        $pkg = Resolve-TargetPackage $id
        $script:result.device = $id; $script:result.package = $pkg
        Invoke-Adb $id @('shell', 'am', 'force-stop', $pkg) | Out-Null
        if ($Json) { Emit-Ok @{ id = $id; package = $pkg } }
        Write-InfoLine "STOPPED $pkg on $id" 'Green'
        Release-RunOwnedLeases
        exit 0
    }

    { $_ -in 'logcat-clear', 'log-clear' } {
        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        Invoke-Adb $id @('logcat', '-c') | Out-Null
        Write-AndroidStepCursor -Path (Get-StepCursorPath $id) -RunStart '' -LastStep ''
        if ($Json) { Emit-Ok @{ id = $id } }
        Write-InfoLine "LOGCAT CLEARED on $id" 'Green'
        Release-RunOwnedLeases
        exit 0
    }

    { $_ -in 'screen', 'uidump' } {
        $id = Select-TargetDevice
        $script:result.device = $id
        $pkg = Find-InstalledPackageOnDevice $id
        $file = Join-Path (Get-ScratchDir) ("uitree_$($id -replace '[^A-Za-z0-9_.-]', '_')_$(Get-DeviceStamp).xml")
        $graceMs = [Math]::Min(700, [Math]::Max(20, $SettlePollMs * 4))
        $res = Wait-AndroidScreenSettle -AdbPath (Require-Adb) -Id $id -Destination $file -TimeoutMs 2500 -PollMs $SettlePollMs -NoChangeGraceMs $graceMs -NoIdle:$NoIdle -Package $pkg
        if (-not $res.ok) { Fail 7 "could not read UI tree: $($res.raw)" }
        $nodes = if ($Ids) { @($res.nodes) } else { @($res.nodes | Where-Object { $_.labelled }) }
        if ($Grep) { $nodes = @($nodes | Where-Object { $_.label -match $Grep -or $_.resId -match $Grep }) }
        $focused = @($res.nodes | Where-Object { $_.focused } | ForEach-Object {
            [ordered]@{ resId = $_.resId; resIdShort = $_.resIdShort; label = $_.label; bounds = "$($_.x1),$($_.y1)..$($_.x2),$($_.y2)" }
        })
        if ($Json) {
            Emit-Ok @{ id = $id; file = $file; window = $res.window; layout = $res.layout; stateHash = $res.stateHash; source = $res.source; count = $nodes.Count; nodes = $nodes; focused = $focused }
        }
        Write-InfoLine "TREE $file ($($res.source))" 'Green'
        Write-Output "WINDOW $($res.window)"
        Write-Output "LAYOUT $($res.layout)"
        foreach ($n in $nodes) {
            $st = "$(if ($n.focused) { ' [focused]' })$(if ($n.checked) { ' [checked]' })"
            Write-Output ("{0,-40} {1,-4} {2,-28} tap {3},{4}   bounds {5},{6}..{7},{8}{9}" -f `
                $n.label.Replace("`n", ' '), $n.source, $n.resIdShort, $n.tapX, $n.tapY, $n.x1, $n.y1, $n.x2, $n.y2, $st)
        }
        exit 0
    }

    { $_ -in 'picture', 'shot' } {
        $id = Select-TargetDevice
        $script:result.device = $id
        $safeDev = $id -replace '[^A-Za-z0-9_.-]', '_'
        $shotObj = Capture-DeviceScreenshot -Id $id -OutBaseName "${safeDev}_$(Get-DeviceStamp)"
        if ($Json) { Emit-Ok @{ id = $id; file = $shotObj.file; window = $shotObj.window; secureWindow = $shotObj.secureWindow; frameSkip = $shotObj.frameSkip; treeFile = $shotObj.treeFile; treeNodes = $shotObj.treeNodes } }
        Write-InfoLine "SHOT $($shotObj.file)" 'Green'
        Write-Output "WINDOW $($shotObj.window)"
        if ($shotObj.secureWindow) { Write-InfoLine "NOTE FLAG_SECURE active; tree=$($shotObj.treeFile)" 'Yellow' }
        exit 0
    }

    { $_ -in 'tap', 'tap-id', 'tap-label' } {
        $mode = $_
        if ($mode -eq 'tap-id' -and -not $ResourceId) { Fail 1 'tap-id needs -ResourceId <name>' }
        if ($mode -eq 'tap-label' -and -not $Label) { Fail 1 'tap-label needs -Label <text>' }
        if ($mode -eq 'tap' -and $ResourceId) { $mode = 'tap-id' }
        elseif ($mode -eq 'tap' -and $Label) { $mode = 'tap-label' }
        if ($mode -eq 'tap' -and (-not $PSBoundParameters.ContainsKey('X') -or -not $PSBoundParameters.ContainsKey('Y'))) {
            Fail 1 'tap needs -X <x> -Y <y>, -ResourceId <id>, or -Label <text>'
        }

        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        $pkg = Find-InstalledPackageOnDevice $id
        $script:result.package = $pkg

        $tapX = $X; $tapY = $Y
        $beforeHash = ''
        $actionMsg = "TAP ($tapX,$tapY) on $id"
        $actionData = [ordered]@{ id = $id; x = $tapX; y = $tapY; longPress = [bool]$LongPress }

        if ($mode -in 'tap-id', 'tap-label') {
            $preFile = Join-Path (Get-ScratchDir) ("uitree_$($id -replace '[^A-Za-z0-9_.-]', '_')_$(Get-DeviceStamp)_pre.xml")
            $graceMs = [Math]::Min(700, [Math]::Max(20, $SettlePollMs * 4))
            $pre = Wait-AndroidScreenSettle -AdbPath (Require-Adb) -Id $id -Destination $preFile -TimeoutMs 2500 -PollMs $SettlePollMs -NoChangeGraceMs $graceMs -NoIdle:$NoIdle -Package $pkg
            if (-not $pre.ok) { Fail 7 "could not read UI tree before tap: $($pre.raw)" }
            $beforeHash = $pre.stateHash

            $hits = if ($mode -eq 'tap-id') {
                @(Select-AndroidUiNodesById $pre.nodes $ResourceId -Exact:$Exact)
            }
            else {
                @(Select-AndroidUiNodesByLabel $pre.nodes $Label -Exact:$Exact)
            }
            $slivers = @($hits | Where-Object { -not (Test-AndroidUiNodeTappable $_) })
            $hits = @($hits | Where-Object { Test-AndroidUiNodeTappable $_ })
            if ($hits.Count -eq 0 -and $slivers.Count -gt 0) {
                Fail 8 "target shows only a sliver at the display edge ($($slivers[0].x1),$($slivers[0].y1)..$($slivers[0].x2),$($slivers[0].y2)) - nothing tapped"
            }
            if ($hits.Count -eq 0) {
                Fail 8 "no visible node matches target - nothing tapped (tree at $preFile)"
            }
            if ($mode -eq 'tap-id' -and $Near) {
                $nearHit = Select-AndroidUiNodeNearLabel -Nodes $pre.nodes -Hits $hits -Near $Near -Exact:$Exact
                if ($null -eq $nearHit) { Fail 8 "no visible '$ResourceId' near '$Near' - nothing tapped" }
                $hits = @($nearHit)
            }
            if ($Index -lt 1 -or $Index -gt $hits.Count) {
                Fail 1 "-Index $Index is out of range ($($hits.Count) match(es))"
            }
            $hit = $hits[$Index - 1]
            $ime = Get-AndroidImeTouchRegion ((Invoke-Adb $id @('shell', 'dumpsys', 'window', 'windows') -AllowFail) -join "`n")
            if (Test-AndroidPointUnderImeRegion -X $hit.tapX -Y $hit.tapY -Region $ime) {
                Fail 8 "target centre ($($hit.tapX),$($hit.tapY)) lies under the soft keyboard ($($ime.package)) - nothing tapped"
            }
            $tapX = $hit.tapX; $tapY = $hit.tapY
            $actionMsg = "TAP $($mode.ToUpperInvariant()) '$($hit.resId)$($hit.label)' at $tapX,$tapY on $id"
            $actionData = [ordered]@{ id = $id; resourceId = $hit.resId; label = $hit.label; x = $tapX; y = $tapY; matches = $hits.Count; longPress = [bool]$LongPress }
        }
        elseif (-not $NoWait) {
            $pre = Read-AndroidUiTreeOnce -AdbPath (Require-Adb) -Id $id -NoIdle:$NoIdle -Package $pkg
            if ($pre.ok) {
                $preWin = Get-AndroidFocusedWindowName ((Invoke-Adb $id @('shell', 'dumpsys', 'window') -AllowFail) -join "`n")
                $beforeHash = Get-AndroidScreenStateHash -Window $preWin -Nodes @(Get-AndroidUiNodes ([xml]$pre.xml))
            }
        }

        if ($LongPress) {
            Invoke-Adb $id @('shell', 'input', 'swipe', "$tapX", "$tapY", "$tapX", "$tapY", '800') | Out-Null
        }
        else {
            Invoke-Adb $id @('shell', 'input', 'tap', "$tapX", "$tapY") | Out-Null
        }

        if ($NoWait) {
            if ($Json) { Emit-Ok $actionData }
            Write-InfoLine $actionMsg 'Green'
            Release-RunOwnedLeases
            exit 0
        }
        Invoke-AndroidStepAftermath -Id $id -ResolvedPkg $pkg -BeforeStateHash $beforeHash -ActionLine $actionMsg -ActionData $actionData
    }

    { $_ -in 'type', 'set-text', 'text' } {
        $verbName = $_
        if (-not $Text) { Fail 1 "$verbName needs -Text <value>" }
        if ($Text -match '[^\x20-\x7E]') {
            Fail 1 "$verbName types printable ASCII only - 'input text' cannot inject '$Text'"
        }
        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        $pkg = Find-InstalledPackageOnDevice $id
        $script:result.package = $pkg

        if ($verbName -eq 'set-text' -and -not $ResourceId) {
            Fail 1 'set-text needs -ResourceId <name>'
        }

        $beforeHash = ''
        if ($ResourceId) {
            $preFile = Join-Path (Get-ScratchDir) ("uitree_$($id -replace '[^A-Za-z0-9_.-]', '_')_$(Get-DeviceStamp)_pre.xml")
            $graceMs = [Math]::Min(700, [Math]::Max(20, $SettlePollMs * 4))
            $pre = Wait-AndroidScreenSettle -AdbPath (Require-Adb) -Id $id -Destination $preFile -TimeoutMs 2500 -PollMs $SettlePollMs -NoChangeGraceMs $graceMs -NoIdle:$NoIdle -Package $pkg
            if (-not $pre.ok) { Fail 7 "could not read UI tree before typing: $($pre.raw)" }
            $beforeHash = $pre.stateHash
            $hits = @(Select-AndroidUiNodesById $pre.nodes $ResourceId -Exact:$Exact | Where-Object { Test-AndroidUiNodeTappable $_ })
            if ($hits.Count -eq 0) { Fail 8 "no visible node carries resource-id '$ResourceId' - nothing typed" }
            if ($Index -lt 1 -or $Index -gt $hits.Count) { Fail 1 "-Index $Index is out of range ($($hits.Count) match(es))" }
            $hit = $hits[$Index - 1]

            Invoke-Adb $id @('shell', 'input', 'tap', "$($hit.tapX)", "$($hit.tapY)") | Out-Null
            Start-Sleep -Milliseconds 200
            Invoke-Adb $id @('shell', 'input', 'text', '0') | Out-Null
            Start-Sleep -Milliseconds 150
            $probeRead = Read-AndroidUiTreeOnce -AdbPath (Require-Adb) -Id $id -NoIdle:$NoIdle -Package $pkg
            if (-not $probeRead.ok) { Fail 14 "could not re-read tree after probe character on '$($hit.resId)'" }
            $probed = @(Select-AndroidUiNodesById @(Get-AndroidUiNodes ([xml]$probeRead.xml)) $ResourceId -Exact:$Exact)
            if ($probed.Count -lt $Index) { Fail 14 "node '$($hit.resId)' vanished after probe character" }
            $held = [string]$probed[$Index - 1].text
            if ($held -ceq [string]$hit.text -and $held) {
                Fail 14 "'$($hit.resId)' still reads '$held' after probe char - target may be a container"
            }
            if ($held) {
                $eraseArgs = @('shell', 'input', 'keyevent', '123') + @(1..$held.Length | ForEach-Object { '67' })
                Invoke-Adb $id $eraseArgs | Out-Null
            }
            $quoted = "'" + (($Text -replace ' ', '%s') -replace "'", "'\''") + "'"
            Invoke-Adb $id @('shell', 'input', 'text', $quoted) | Out-Null
            Start-Sleep -Milliseconds 150
            $afterRead = Read-AndroidUiTreeOnce -AdbPath (Require-Adb) -Id $id -NoIdle:$NoIdle -Package $pkg
            if (-not $afterRead.ok) { Fail 14 "could not re-read tree after typing into '$($hit.resId)'" }
            $after = @(Select-AndroidUiNodesById @(Get-AndroidUiNodes ([xml]$afterRead.xml)) $ResourceId -Exact:$Exact)
            if ($after.Count -lt $Index) { Fail 14 "node '$($hit.resId)' vanished after typing '$Text'" }
            $readBack = [string]$after[$Index - 1].text
            if ($readBack -cne $Text) { Fail 14 "typed '$Text' into '$($hit.resId)', but read back '$readBack'" }
            $actionData = [ordered]@{ id = $id; resourceId = $hit.resId; text = $Text; readBack = $readBack }
            $actionLine = "SET-TEXT '$($hit.resId)' = '$readBack' on $id"
        }
        else {
            $quoted = "'" + (($Text -replace ' ', '%s') -replace "'", "'\''") + "'"
            Invoke-Adb $id @('shell', 'input', 'text', $quoted) | Out-Null
            $actionData = [ordered]@{ id = $id; text = $Text }
            $actionLine = "TEXT typed on $id"
        }

        if ($NoWait -or $verbName -eq 'text') {
            if ($Json) { Emit-Ok $actionData }
            Write-InfoLine $actionLine 'Green'
            Release-RunOwnedLeases
            exit 0
        }
        Invoke-AndroidStepAftermath -Id $id -ResolvedPkg $pkg -BeforeStateHash $beforeHash -ActionLine $actionLine -ActionData $actionData
    }

    'swipe' {
        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        $pkg = Find-InstalledPackageOnDevice $id
        $script:result.package = $pkg
        $sx1 = $X; $sy1 = $Y; $sx2 = $X2; $sy2 = $Y2
        if ($Direction) {
            $sizeRaw = (Invoke-Adb $id @('shell', 'wm', 'size') -AllowFail) -join "`n"
            $w = 1080; $h = 2340
            if ($sizeRaw -match 'Override size:\s*(\d+)x(\d+)' -or $sizeRaw -match 'Physical size:\s*(\d+)x(\d+)') {
                $w = [int]$Matches[1]; $h = [int]$Matches[2]
            }
            $coords = Get-AndroidSwipeCoordinates -Direction $Direction -Width $w -Height $h
            $sx1 = $coords.x1; $sy1 = $coords.y1; $sx2 = $coords.x2; $sy2 = $coords.y2
        }
        else {
            foreach ($p in @('X', 'Y', 'X2', 'Y2')) {
                if (-not $PSBoundParameters.ContainsKey($p)) { Fail 1 'swipe needs -Direction <up|down|left|right> or -X -Y -X2 -Y2' }
            }
        }
        $beforeHash = ''
        if (-not $NoWait) {
            $pre = Read-AndroidUiTreeOnce -AdbPath (Require-Adb) -Id $id -NoIdle:$NoIdle -Package $pkg
            if ($pre.ok) {
                $preWin = Get-AndroidFocusedWindowName ((Invoke-Adb $id @('shell', 'dumpsys', 'window') -AllowFail) -join "`n")
                $beforeHash = Get-AndroidScreenStateHash -Window $preWin -Nodes @(Get-AndroidUiNodes ([xml]$pre.xml))
            }
        }
        Invoke-Adb $id @('shell', 'input', 'swipe', "$sx1", "$sy1", "$sx2", "$sy2", "$Duration") | Out-Null
        $actionData = [ordered]@{ id = $id; from = @($sx1, $sy1); to = @($sx2, $sy2); durationMs = $Duration; direction = $Direction }
        if ($NoWait) {
            if ($Json) { Emit-Ok $actionData }
            Write-InfoLine "SWIPE ($sx1,$sy1) -> ($sx2,$sy2) on $id" 'Green'
            Release-RunOwnedLeases
            exit 0
        }
        Invoke-AndroidStepAftermath -Id $id -ResolvedPkg $pkg -BeforeStateHash $beforeHash `
            -ActionLine "SWIPE ($sx1,$sy1) -> ($sx2,$sy2) on $id" -ActionData $actionData
    }

    'key' {
        if (-not $Key) { Fail 1 'key needs -Key <name-or-code>' }
        if ($Repeat -lt 1) { Fail 1 'key needs -Repeat >= 1' }
        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        $volKey = Test-AndroidVolumeKey -Key $Key
        if ($volKey.isVolume) {
            if ($volKey.raises -and (Test-IsPhysicalAndroidDevice $id)) {
                Fail 5 "refused volume key '$Key' on physical device ${id}: $($volKey.reason). Keep test devices silent (media volume 0); prove playback via 'dumpsys audio' (state:started) and 'dumpsys media_session'."
            }
            Save-StateOriginal $id 'volume.music'
        }
        $pkg = Find-InstalledPackageOnDevice $id
        $script:result.package = $pkg
        $beforeHash = ''
        if (-not $NoWait) {
            $pre = Read-AndroidUiTreeOnce -AdbPath (Require-Adb) -Id $id -NoIdle:$NoIdle -Package $pkg
            if ($pre.ok) {
                $preWin = Get-AndroidFocusedWindowName ((Invoke-Adb $id @('shell', 'dumpsys', 'window') -AllowFail) -join "`n")
                $beforeHash = Get-AndroidScreenStateHash -Window $preWin -Nodes @(Get-AndroidUiNodes ([xml]$pre.xml))
            }
        }
        $keyArgs = @('shell', 'input', 'keyevent')
        if ($LongPress) { $keyArgs += '--longpress' }
        $keyArgs += @(1..$Repeat | ForEach-Object { $Key })
        Invoke-Adb $id $keyArgs | Out-Null
        $actionData = [ordered]@{ id = $id; key = $Key; longPress = [bool]$LongPress; repeat = $Repeat }
        if ($NoWait) {
            if ($Json) { Emit-Ok $actionData }
            Write-InfoLine "KEY $Key on $id" 'Green'
            Release-RunOwnedLeases
            exit 0
        }
        Invoke-AndroidStepAftermath -Id $id -ResolvedPkg $pkg -BeforeStateHash $beforeHash `
            -ActionLine "KEY $Key on $id" -ActionData $actionData
    }

    'rotary' {
        if (-not $PSBoundParameters.ContainsKey('Axis')) { Fail 1 'rotary needs -Axis <double>' }
        if ($Repeat -lt 1) { Fail 1 'rotary needs -Repeat >= 1' }
        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        if ((Get-AndroidDeviceFormFactor -AdbPath (Require-Adb) -Serial $id) -ne 'watch') {
            Fail 12 "refusing rotary on ${id}: device does not report watch characteristics"
        }
        $pkg = Find-InstalledPackageOnDevice $id
        $written = $Axis.ToString([System.Globalization.CultureInfo]::InvariantCulture)
        $beforeHash = ''
        if (-not $NoWait) {
            $pre = Read-AndroidUiTreeOnce -AdbPath (Require-Adb) -Id $id -NoIdle:$NoIdle -Package $pkg
            if ($pre.ok) {
                $preWin = Get-AndroidFocusedWindowName ((Invoke-Adb $id @('shell', 'dumpsys', 'window') -AllowFail) -join "`n")
                $beforeHash = Get-AndroidScreenStateHash -Window $preWin -Nodes @(Get-AndroidUiNodes ([xml]$pre.xml))
            }
        }
        for ($t = 0; $t -lt $Repeat; $t++) {
            Invoke-Adb $id @('shell', 'input', 'rotaryencoder', 'scroll', '--axis', "SCROLL,$written") | Out-Null
        }
        $actionData = [ordered]@{ id = $id; axis = $Axis; repeat = $Repeat }
        if ($NoWait) {
            if ($Json) { Emit-Ok $actionData }
            Write-InfoLine "ROTARY $written x$Repeat on $id" 'Green'
            Release-RunOwnedLeases
            exit 0
        }
        Invoke-AndroidStepAftermath -Id $id -ResolvedPkg $pkg -BeforeStateHash $beforeHash `
            -ActionLine "ROTARY $written x$Repeat on $id" -ActionData $actionData
    }

    'clip-check' {
        $id = Select-TargetDevice
        $script:result.device = $id
        $sizeRaw = (Invoke-Adb $id @('shell', 'wm', 'size') -AllowFail) -join "`n"
        $m = [regex]::Match($sizeRaw, 'Override size:\s*(\d+)x(\d+)')
        if (-not $m.Success) { $m = [regex]::Match($sizeRaw, 'Physical size:\s*(\d+)x(\d+)') }
        if (-not $m.Success) { Fail 7 "could not read display size from wm size: $sizeRaw" }
        $w = [int]$m.Groups[1].Value; $h = [int]$m.Groups[2].Value
        $winRaw = (Invoke-Adb $id @('shell', 'dumpsys', 'window', 'displays') -AllowFail) -join "`n"
        $radii = @()
        $blk = [regex]::Match($winRaw, 'mRoundedCorners=RoundedCorners\{\[(.*?)\]\}')
        if ($blk.Success) { $radii = @([regex]::Matches($blk.Groups[1].Value, 'radius=(\d+)') | ForEach-Object { [int]$_.Groups[1].Value }) }
        $isRoundWatch = ($w -eq $h) -and ((Get-AndroidDeviceFormFactor -AdbPath (Require-Adb) -Serial $id) -eq 'watch')
        $resolved = Resolve-AndroidDisplayRadius -Width $w -Height $h -Radii $radii -IsRoundWatch $isRoundWatch
        $shape = [ordered]@{ width = $w; height = $h; radius = [int]$resolved.radius; round = ($resolved.radius * 2 -eq $w -and $resolved.radius * 2 -eq $h); source = $resolved.source; trusted = [bool]$resolved.trusted; note = [string]$resolved.reason }
        if (-not $shape.trusted) { Fail 7 "display shape untrusted: $($shape.note)" }
        $file = Join-Path (Get-ScratchDir) ("uitree_$($id -replace '[^A-Za-z0-9_.-]', '_')_$(Get-DeviceStamp).xml")
        $tree = Wait-AndroidScreenSettle -AdbPath (Require-Adb) -Id $id -Destination $file -TimeoutMs 2500 -NoIdle:$NoIdle
        if (-not $tree.ok) { Fail 7 "could not read UI tree: $($tree.raw)" }
        $judged = @($tree.nodes | Where-Object { $_.leaf -and $_.labelled })
        $findings = [System.Collections.Generic.List[object]]::new()
        foreach ($n in $judged) {
            $v = Get-AndroidClipVerdict $n $shape
            if ($null -eq $v) { continue }
            $findings.Add([ordered]@{ kind = $v.kind; label = $n.label.Replace("`n", ' '); overflow = [math]::Round($v.overflow, 1); x1 = $n.x1; y1 = $n.y1; x2 = $n.x2; y2 = $n.y2 })
        }
        $offGlass = @($findings | Where-Object { $_.kind -eq 'OFF-GLASS' })
        $frameCut = @($findings | Where-Object { $_.kind -eq 'CLIPPED' })
        if ($offGlass.Count -gt 0) {
            if ($Json) {
                $script:result.data = [ordered]@{ id = $id; file = $file; shape = $shape; checked = $judged.Count; findings = $findings.ToArray(); offGlass = $offGlass.Count; frameCut = $frameCut.Count }
                Fail 9 "$($offGlass.Count) node(s) off-glass"
            }
            Fail 9 "$($offGlass.Count) node(s) off-glass (tree: $file)"
        }
        if ($Strict -and $frameCut.Count -gt 0) {
            if ($Json) {
                $script:result.data = [ordered]@{ id = $id; file = $file; shape = $shape; checked = $judged.Count; findings = $findings.ToArray(); offGlass = 0; frameCut = $frameCut.Count }
                Fail 10 "$($frameCut.Count) node(s) clipped in this frame"
            }
            Fail 10 "$($frameCut.Count) node(s) clipped in this frame (tree: $file)"
        }
        if ($Json) { Emit-Ok @{ id = $id; file = $file; shape = $shape; checked = $judged.Count; findings = $findings.ToArray(); offGlass = 0; frameCut = $frameCut.Count } }
        Write-InfoLine "CLEAN clip-check ($($judged.Count) leaf nodes checked)" 'Cyan'
        exit 0
    }

    'log' {
        $id = Select-TargetDevice
        $pkg = Find-InstalledPackageOnDevice $id
        $script:result.device = $id; $script:result.package = $pkg
        $cursorPath = Get-StepCursorPath $id
        $cursor = Read-AndroidStepCursor -Path $cursorPath
        $since = if ($SinceLastStep) { $cursor.lastStep } elseif ($SinceStart) { $cursor.runStart } else { '' }
        $logRead = Read-AppErrorsSinceCursor -Id $id -ResolvedPkg $pkg -Cursor $since -TailLines $Tail
        $lines = @($logRead.appLines)
        if ($ErrorsOnly) { $lines = @(Select-AndroidAppErrorLines -Lines $lines) }
        $coverage = if ($Grep) { Measure-AndroidLogFilterCoverage -RawLines $logRead.rawLines -KeptLines $lines -Pattern $Grep } else { $null }
        if ($Grep) { $lines = @($lines | Where-Object { $_ -match $Grep }) }
        $logFile = Join-Path (Get-ScratchDir) "adb_log_$(Get-DeviceStamp).log"
        Set-SzaFileDoText -Path $logFile -Content (($logRead.rawLines -join "`n") + [Environment]::NewLine) -Replace
        if ($Json) {
            Emit-Ok @{
                id = $id; package = $pkg; since = $since; matched = $lines.Count; file = $logFile
                lines = $lines; errorCount = $logRead.errLines.Count
                suppressed = if ($coverage) { $coverage.suppressed } else { 0 }
            }
        }
        foreach ($l in $lines) { Write-Output $l }
        Write-InfoLine "OK $($lines.Count) line(s); full capture: $logFile" 'Cyan'
        exit 0
    }

    'pull' {
        $id = Select-TargetDevice
        $script:result.device = $id
        if (-not $Remote) { Fail 1 'pull needs -Remote <device path>' }
        $remotePath = $Remote
        if ($Latest) {
            $listing = @((Invoke-Adb $id @('shell', "ls -1pt $Remote") -AllowFail) -split "`r?`n" |
                Where-Object { $_ -and $_ -notmatch 'No such file|Permission denied' -and $_ -notmatch '/\s*$' })
            if ($listing.Count -eq 0) { Fail 6 "no file on $id matches '$Remote'" }
            $remotePath = $listing[0].Trim()
            if ($remotePath -notmatch '^/') {
                $parent = if ($Remote -match '[*?\[]') { $Remote -replace '/[^/]*$', '' } else { $Remote.TrimEnd('/') }
                $remotePath = "$parent/$remotePath"
            }
        }
        $quoted = "'" + ($remotePath -replace "'", "'\''") + "'"
        $statRaw = ((Invoke-Adb $id @('shell', "stat -c '%F|%s' $quoted") -AllowFail) -join '').Trim()
        if ($statRaw -notmatch '^(?<kind>[^|]+)\|(?<size>\d+)$') { Fail 6 "'$remotePath' does not exist on $id" }
        $isDir = $Matches['kind'] -like '*directory*'
        $localPath = if ($Local) { $Local } else { Join-Path (Get-ScratchDir) (Split-Path -Path $remotePath -Leaf) }
        Invoke-AndroidPullTransfer -Id $id -RemotePath $remotePath -LocalPath $localPath
        if (-not (Test-SzaFileDoPath -Path $localPath)) { Fail 7 "pull of '$remotePath' produced no local file" }
        $localInfo = if ($isDir) { $null } else { Get-SzaFileDoFileInfo -Path $localPath }
        $bytes = if ($isDir -or $null -eq $localInfo) { 0 } else { $localInfo.SizeBytes }
        if ($Json) { Emit-Ok @{ id = $id; remote = $remotePath; file = $localPath; size = $bytes } }
        Write-InfoLine "PULLED $localPath ($bytes bytes)" 'Green'
        exit 0
    }

    'push' {
        if (-not $Local -or -not $Remote) { Fail 1 'push needs -Local <local> -Remote <remote>' }
        if (-not (Test-SzaFileDoPath -Path $Local)) { Fail 1 "local path '$Local' does not exist" }
        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        $journalPath = Get-StateJournalPath $id
        $journal = Read-AndroidStateJournal -Path $journalPath
        $trackTarget = $null
        if ($null -ne $journal -and (Test-AndroidSafeCleanupPath $Remote)) {
            $quoted = "'" + ($Remote -replace "'", "'\''") + "'"
            $preStat = ((Invoke-Adb $id @('shell', "stat -c '%F' $quoted") -AllowFail) -join '').Trim()
            if (-not $preStat -or $preStat -match 'No such file') { $trackTarget = $Remote }
        }
        Invoke-AndroidPushTransfer -Id $id -LocalPath $Local -RemotePath $Remote
        if ($trackTarget) {
            if (Add-AndroidTrackedRemoteFile -Journal $journal -RemotePath $trackTarget) {
                Write-AndroidStateJournal -Path $journalPath -Journal $journal
            }
        }
        if ($Json) { Emit-Ok @{ id = $id; local = $Local; remote = $Remote; trackedForCleanup = [bool]$trackTarget } }
        Write-InfoLine "PUSHED $Local -> $Remote on $id" 'Green'
        Release-RunOwnedLeases
        exit 0
    }

    'prefs' {
        $id = Select-TargetDevice
        $pkg = Resolve-TargetPackage $id
        $script:result.device = $id; $script:result.package = $pkg
        $local = Join-Path (Get-ScratchDir) "settings_$(Get-DeviceStamp).preferences.pb"
        $encoded = Invoke-Adb $id @('shell', "run-as $pkg base64 files/datastore/settings.preferences_pb") -AllowFail
        if (-not $encoded) { Fail 7 'could not read settings.preferences_pb' }
        try { $bytes = [Convert]::FromBase64String(($encoded -join '')) }
        catch { Fail 7 "could not decode settings.preferences_pb from $pkg" }
        Set-SzaFileDoBytes -Path $local -Bytes $bytes
        if ($Json) { Emit-Ok @{ id = $id; package = $pkg; file = $local } }
        Write-InfoLine "PREFS $local" 'Green'
        exit 0
    }

    'shell' {
        if (-not $Cmd) { Fail 1 'shell needs -Cmd "<command>"' }
        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        $volCmd = Test-AndroidVolumeShellCommand -Command $Cmd
        if ($volCmd.raises -and (Test-IsPhysicalAndroidDevice $id)) {
            Fail 5 "refused volume shell command on physical device ${id}: $($volCmd.reason). Keep test devices silent (media volume 0); prove playback via 'dumpsys audio' (state:started) and 'dumpsys media_session'."
        }
        $mut = ConvertFrom-AndroidShellMutation -Command $Cmd
        if ($mut) { Save-StateOriginal $id $mut.Key }
        $adbBin = Require-Adb
        $res = Invoke-AndroidAdb -AdbPath $adbBin -Arguments @('-s', $id, 'shell', $Cmd) -IncludeStderr
        $out = $res.Lines
        $code = $res.ExitCode
        if ($Json) {
            if ($code -ne 0) {
                $script:result.data = @{ id = $id; cmd = $Cmd; exit = $code; out = ($out -join "`n") }
                Fail 7 "shell command exit $code"
            }
            Emit-Ok @{ id = $id; cmd = $Cmd; exit = 0; out = ($out -join "`n") }
        }
        foreach ($l in $out) { Write-Output $l }
        if ($code -ne 0) { Fail 7 "shell command exit $code" }
        Release-RunOwnedLeases
        exit 0
    }

    'font-scale' {
        $id = Select-TargetDevice -RequireLease:($PSBoundParameters.ContainsKey('Scale'))
        $script:result.device = $id
        $readScale = {
            $raw = ((Invoke-Adb $id @('shell', 'settings', 'get', 'system', 'font_scale') -AllowFail) -join '').Trim()
            if ([string]::IsNullOrWhiteSpace($raw) -or $raw -eq 'null') { '1.0' } else { $raw }
        }
        $current = & $readScale
        if (-not $PSBoundParameters.ContainsKey('Scale')) {
            if ($Json) { Emit-Ok @{ id = $id; scale = [double]$current } }
            Write-InfoLine "FONT SCALE $current on $id" 'Green'
            exit 0
        }
        if ($id -notlike 'emulator-*' -and -not $Yes) {
            Fail 11 "refusing to change font scale on physical device $id without -Yes"
        }
        $written = $Scale.ToString([System.Globalization.CultureInfo]::InvariantCulture)
        Save-StateOriginal $id 'settings.system.font_scale'
        Invoke-Adb $id @('shell', 'settings', 'put', 'system', 'font_scale', $written) | Out-Null
        $now = & $readScale
        if ($Json) { Emit-Ok @{ id = $id; scale = [double]$now; previous = [double]$current; written = [double]$written } }
        Write-InfoLine "FONT SCALE $current -> $now on $id" 'Green'
        Release-RunOwnedLeases
        exit 0
    }

    'animations-off' {
        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        if ($id -notlike 'emulator-*' -and -not $Yes) {
            Fail 11 "refusing to change animation scales on physical device $id without -Yes"
        }
        $previous = [ordered]@{}
        $current = [ordered]@{}
        foreach ($scaleKey in @('window_animation_scale', 'transition_animation_scale', 'animator_duration_scale')) {
            $stateKey = "settings.global.$scaleKey"
            $previous[$scaleKey] = Read-StateScalar $id $stateKey
            Save-StateOriginal $id $stateKey
            Invoke-Adb $id @('shell', 'settings', 'put', 'global', $scaleKey, '0') | Out-Null
            $now = Read-StateScalar $id $stateKey
            if ($now -notin '0', '0.0') { Fail 7 "$scaleKey reads back as '$now' after writing 0 on $id" }
            $current[$scaleKey] = $now
        }
        if ($Json) { Emit-Ok @{ id = $id; previous = $previous; current = $current } }
        Write-InfoLine "ANIMATIONS OFF on $id" 'Green'
        Release-RunOwnedLeases
        exit 0
    }

    'state-begin' {
        $id = Select-TargetDevice -RequireLease
        $script:result.device = $id
        $script:keepAutoLeaseOnExit = $true
        $path = Get-StateJournalPath $id
        $preservedRotation = [ordered]@{}
        # A lease that `boot` took belongs to this run too, so state-check shuts that emulator down.
        $stateKey = Get-StateKeyForDevice $id
        $bootKeys = @(Get-DeviceLeases -Holder $script:DeviceHolder | Where-Object { $_.mine -and $_.reason -eq 'android-device boot' -and ($_.id -replace '^avd:', 'avd-') -ieq $stateKey } | ForEach-Object id)
        $preservedLeaseKeys = @(@($script:autoLeaseKeys) + $bootKeys | Select-Object -Unique)
        $existing = Read-AndroidStateJournal -Path $path
        if ($null -ne $existing) {
            if (@($existing.leaseKeysOwned).Count -gt 0) {
                $preservedLeaseKeys = @(@($existing.leaseKeysOwned) + $preservedLeaseKeys | Select-Object -Unique)
            }
            if ($KeepRotation -and $existing.entries) {
                $rotChanged = $false
                foreach ($rk in @('settings.system.accelerometer_rotation', 'settings.system.user_rotation')) {
                    if ($existing.entries.Contains($rk)) {
                        $preservedRotation[$rk] = $existing.entries[$rk].original
                        $existing.entries.Remove($rk)
                        $rotChanged = $true
                    }
                }
                if ($rotChanged) { Write-AndroidStateJournal -Path $path -Journal $existing }
            }
        }
        $leftover = @(Invoke-StateRestoreAll -Id $id -Path $path)
        Remove-StateJournalFiles -Path $path
        $journal = New-AndroidStateJournal -Serial (Get-StateKeyForDevice $id)
        $journal.leaseKeysOwned = @($preservedLeaseKeys)
        foreach ($rk in $preservedRotation.Keys) {
            Add-AndroidStateOriginal -Journal $journal -Key $rk -Original $preservedRotation[$rk] | Out-Null
        }
        $baseKeys = @(
            'wm.density', 'wm.size',
            'settings.system.font_scale',
            'settings.system.accelerometer_rotation', 'settings.system.user_rotation',
            'settings.system.system_locales',
            'uimode.night'
        )
        foreach ($k in $baseKeys) {
            Add-AndroidStateOriginal -Journal $journal -Key $k -Original (Read-StateScalar $id $k) | Out-Null
        }
        $mediaVolumeInfo = $null
        if (Test-IsPhysicalAndroidDevice $id) {
            $origRead = Read-AndroidMediaVolume -AdbPath (Require-Adb) -Serial $id
            $origVol = if ($origRead.ok) { $origRead.volume } else { $null }
            Add-AndroidStateOriginal -Journal $journal -Key 'volume.music' -Original $origVol -Policy 'mute' | Out-Null
            $muteRes = Set-AndroidMediaVolume -AdbPath (Require-Adb) -Serial $id -Volume 0
            if (-not $muteRes.ok) {
                $script:keepAutoLeaseOnExit = $false
                Remove-StateJournalFiles -Path $path
                Fail 7 "failed to mute stream-3 media volume to 0 on physical device $id (readback: $($muteRes.volume))"
            }
            $mediaVolumeInfo = [ordered]@{
                original = $origVol
                current  = $muteRes.volume
                muted    = $true
                policy   = 'mute'
                source   = $muteRes.source
            }
        }
        $pkg = Find-InstalledPackageOnDevice $id
        $script:result.package = $pkg
        $dsCount = 0
        if ($pkg) {
            Add-AndroidTrackedPackage -Journal $journal -PackageName $pkg | Out-Null
            Add-AndroidStateOriginal -Journal $journal -Key "applocale.$pkg" -Original (Read-StateScalar $id "applocale.$pkg") | Out-Null
            if ($script:Config.dataStoreFiles.Count -gt 0) {
                $snap = Get-DataStoreSnapshot $id $pkg
                $saved = Get-StateDataStoreDir -JournalPath $path -Pkg $pkg
                New-SzaFileDoDirectory -Path $saved -Permanent
                foreach ($name in $snap.Bytes.Keys) {
                    Set-SzaFileDoBytes -Path (Join-Path $saved $name) -Bytes $snap.Bytes[$name]
                }
                Add-AndroidStateOriginal -Journal $journal -Key "datastore.$pkg" -Original ([ordered]@{ files = $snap.Files }) | Out-Null
                $dsCount = $snap.Files.Count
            }
        }
        Write-AndroidStateJournal -Path $path -Journal $journal

        # Record log cursor start timestamp
        $tailLines = @((Invoke-Adb $id @('logcat', '-d', '-v', 'threadtime', '-t', '20') -AllowFail) -split "`r?`n")
        $startTs = ''
        for ($i = $tailLines.Count - 1; $i -ge 0; $i--) {
            $ts = Get-AndroidLogLineTimestamp $tailLines[$i]
            if ($ts) { $startTs = $ts; break }
        }
        Write-AndroidStepCursor -Path (Get-StepCursorPath $id) -RunStart $startTs -LastStep $startTs

        if ($Json) {
            Emit-Ok @{ id = $id; journal = $path; keys = @($journal.entries.Keys); dataStoreFiles = $dsCount; restoredLeftovers = $leftover; runStart = $startTs; mediaVolume = $mediaVolumeInfo }
        }
        Write-InfoLine "STATE BEGIN $($journal.entries.Count) key(s), $dsCount DataStore file(s) on $id" 'Green'
        exit 0
    }

    { $_ -in 'state-check', 'restore' } {
        $id = Select-TargetDevice -RequireLease:(-not $NoRestore)
        $script:result.device = $id
        $path = Get-StateJournalPath $id
        $hadJournal = (Test-SzaFileDoPath -Path $path)
        $journal = Read-AndroidStateJournal -Path $path
        $ownedLeases = if ($null -ne $journal) { @($journal.leaseKeysOwned) } else { @() }
        if (-not $NoRestore) {
            $script:endOfRunCleanupTarget = @{
                Id          = $id
                Packages    = @(Get-RunTargetPackages -Id $id -Journal $journal)
                OwnedLeases = $ownedLeases
                KeepLease   = [bool]$KeepLease
                Done        = $false
            }
        }
        $drift = @(Invoke-StateRestoreAll -Id $id -Path $path -ReportOnly:$NoRestore)
        if ($NoRestore) {
            if ($drift.Count -gt 0) {
                $script:result.data = @{ id = $id; journal = $path; hadJournal = $hadJournal; drift = $drift }
                Fail 13 "$($drift.Count) value(s) differ from journal (-NoRestore)"
            }
            if ($Json) { Emit-Ok @{ id = $id; journal = $path; hadJournal = $hadJournal; restored = @() } }
            Write-InfoLine "STATE CLEAN on $id" 'Green'
            exit 0
        }
        $remaining = @(Invoke-StateRestoreAll -Id $id -Path $path -ReportOnly)
        if ($remaining.Count -gt 0) {
            $cleanup = Invoke-EndOfRunCleanup
            $script:result.data = @{ id = $id; journal = $path; remaining = $remaining; quiet = $cleanup.quiet; rested = $cleanup.rested }
            Fail 13 "$($remaining.Count) value(s) still differ after restore"
        }
        Remove-StateJournalFiles -Path $path
        # The run is over: quiet physical target (force-stop + audio check + sleep) and rest emulator while lease is held.
        $cleanup = Invoke-EndOfRunCleanup
        if ($null -ne $cleanup.quiet -and (-not $cleanup.quiet.audioChecked -or -not $cleanup.quiet.audioClear)) {
            $script:result.data = @{ id = $id; journal = $path; hadJournal = $hadJournal; restored = $drift; quiet = $cleanup.quiet; rested = $cleanup.rested }
            Fail 13 "device quiet verification failed on ${id}: $($cleanup.quiet.detail)"
        }
        if ($Json) { Emit-Ok @{ id = $id; journal = $path; hadJournal = $hadJournal; restored = $drift; quiet = $cleanup.quiet; rested = $cleanup.rested } }
        if ($null -ne $cleanup.quiet) {
            $qColor = if ($cleanup.quiet.ok) { 'Green' } else { 'Yellow' }
            Write-InfoLine "QUIET $id ($($cleanup.quiet.detail))" $qColor
        }
        foreach ($line in $cleanup.rested) { Write-InfoLine $line 'Green' }
        Write-InfoLine "STATE RESTORED ($($drift.Count) change(s)) on $id" 'Green'
        Release-RunOwnedLeases
        exit 0
    }

    default {
        Fail 1 "unknown verb '$Verb' (run with 'help' for the list)"
    }
}
}
catch [System.TimeoutException] {
    # The library throws so it needs no CLI function; the verb's failure shape is applied here.
    Fail 7 $_.Exception.Message
}
finally {
    Release-RunOwnedLeases
}
