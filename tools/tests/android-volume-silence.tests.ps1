#requires -Version 7.0
<#
.SYNOPSIS
    Fast hermetic contract suite for stream-3 media volume silence in android-device.ps1 and _android-state.ps1.

.DESCRIPTION
    Covers:
      1. ConvertFrom-AndroidMediaVolumeOutput and state read/reading/restore commands for volume.music.
      2. Read-AndroidMediaVolume and Set-AndroidMediaVolume fallback chain (no settings put, stream 3 only).
      3. Test-AndroidVolumeKey classification (24/VOLUME_UP, 164/VOLUME_MUTE, 25/VOLUME_DOWN, non-volume).
      4. Test-AndroidVolumeShellCommand and ConvertFrom-AndroidShellMutation classification and chaining.
      5. Physical state-begin snapshots original stream-3 volume, mutes to 0, verifies readback, leaves ring/alarm untouched, fails closed on failed mute.
      6. Claim-DeviceLeaseForTarget best-effort mutes newly claimed physical devices and skips emulators.
      7. key/shell refuse volume-raising commands on physical devices (exit 5 with guidance) and allow/journal on emulators.
      8. state-check/restore enforces mute on physical devices, keeps -NoRestore read-only, and exits 13 if volume stays > 0 or unreadable.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
$devicesDir = Join-Path $repoRoot 'tools/harness/devices'
$cliPath = Join-Path $devicesDir 'android-device.ps1'

$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('android-vol-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolioRoot = Join-Path $scratch 'portfolio'
$profileHome = Join-Path $scratch 'home'
$projDir = Join-Path $scratch 'proj'
$stubStateDir = Join-Path $scratch 'adb-state'
$stateRoot = Join-Path $scratch 'device-state'
New-Item -ItemType Directory -Path $portfolioRoot, $profileHome, $projDir, $stubStateDir, $stateRoot | Out-Null

$savedEnv = @{}
foreach ($k in 'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_AGENT_ID', 'SZA_PASS_LEASE', 'SZA_TICKET_SOURCE', 'SZA_ANDROID_ADB', 'SZA_ANDROID_CLI', 'SZA_ANDROID_SKIP_START_SERVER', 'SZA_DEVICE_STATE_ROOT', 'SZA_STUB_ADB_STATE', 'SZA_STUB_ADB_LOG', 'FILEDO_CLI_DISABLE', 'FILEDO_CLI_EXE', 'USERPROFILE') {
    $savedEnv[$k] = [Environment]::GetEnvironmentVariable($k)
}

$sharedRs = $null
$run = 0; $passed = 0; $failed = 0
try {
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $profileObj = @{
        version = '1'; projectName = 'SampleVol'; envPrefix = 'SZA'
        android = @{
            packageId = 'com.example.vol'; defaultModule = 'mobile'; defaultFlavor = 'standard'
            modules = @{
                mobile = @{ formFactor = 'phone'; mainActivity = 'com.example.vol.MainActivity'; flavors = @('standard'); apkDirTemplate = 'mobile/build/{flavor}' }
            }
            screens = @{}
            state = @{ dataStoreFiles = @() }
            log = @{ extraPatterns = @() }
            protectedSerials = @()
        }
    }
    [System.IO.File]::WriteAllText((Join-Path $projDir '.sza-profile.json'), ($profileObj | ConvertTo-Json -Depth 8), $utf8)

    $env:SZA_PORTFOLIO_ROOT = $portfolioRoot
    $env:SZA_PROJECT_ROOT = $projDir
    $env:SZA_PROFILE_PATH = $null
    $env:USERPROFILE = $profileHome
    $env:SZA_ANDROID_ADB = 'function:Invoke-VolStubAdb'
    $env:SZA_ANDROID_CLI = 'off'
    $env:SZA_ANDROID_SKIP_START_SERVER = '1'
    $env:SZA_DEVICE_STATE_ROOT = $stateRoot
    $env:SZA_STUB_ADB_STATE = $stubStateDir
    $env:SZA_STUB_ADB_LOG = $null
    $env:FILEDO_CLI_DISABLE = '1'
    $env:FILEDO_CLI_EXE = $null
    $env:SZA_AGENT_ID = 'sess-vol-runner'
    $env:SZA_PASS_LEASE = $null
    $env:SZA_TICKET_SOURCE = $null

    $sharedIss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $sharedRs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($sharedIss)
    $sharedRs.Open()

    $stubFuncDef = @'
function global:Invoke-VolStubAdb {
    param([Parameter(ValueFromRemainingArguments)][string[]]$AdbArgs)
    $stateDir = $env:SZA_STUB_ADB_STATE
    $argsList = @($AdbArgs)
    $global:LASTEXITCODE = 0
    if ($env:SZA_STUB_ADB_LOG) {
        [IO.File]::AppendAllText($env:SZA_STUB_ADB_LOG, ($argsList -join ' ') + "`n")
    }
    if ($argsList.Count -gt 0 -and $argsList[0] -eq 'start-server') { return }
    if ($argsList.Count -gt 0 -and $argsList[0] -eq 'devices') {
        Write-Output 'List of devices attached'
        Write-Output "PHYS1`tdevice"
        Write-Output "emulator-5554`tdevice"
        return
    }
    $serial = ''
    $rest = $argsList
    if ($argsList.Count -ge 2 -and $argsList[0] -eq '-s') {
        $serial = $argsList[1]
        $rest = @($argsList | Select-Object -Skip 2)
    }
    $safe = $serial -replace '[^A-Za-z0-9._-]', '_'
    $sp = Join-Path $stateDir "dev_$safe.kv"
    $st = @{
        characteristics = 'default'; model = 'VolPhone'; hwSerial = $serial; avdName = 'VolEmu'
        packages = 'com.example.vol.debug'; density = '420'; overrideDensity = ''
        size = '1080x2340'; overrideSize = ''; fontScale = '1.0'; autoRot = '0'; userRot = '0'
        sysLocales = 'en-US'; nightMode = 'no'; appLocale = ''; mediaVolume = '9'; ringVolume = '5'; alarmVolume = '6'
        mediaVolumeMode = 'normal'; audioDump = ''; logLines = ''
    }
    if ([IO.File]::Exists($sp)) {
        foreach ($line in [IO.File]::ReadAllLines($sp)) {
            $idx = $line.IndexOf('=')
            if ($idx -gt 0) { $st[$line.Substring(0, $idx)] = $line.Substring($idx + 1) }
        }
    }
    $save = {
        $lines = foreach ($k in $st.Keys) { "$k=$($st[$k])" }
        [IO.File]::WriteAllLines($sp, $lines)
    }
    if ($rest.Count -ge 3 -and $rest[0] -eq 'emu' -and $rest[1] -eq 'avd' -and $rest[2] -eq 'name') {
        Write-Output $st['avdName']; Write-Output 'OK'; return
    }
    if ($rest.Count -ge 1 -and $rest[0] -eq 'logcat') { return }
    if ($rest.Count -ge 2 -and $rest[0] -eq 'shell') {
        $cmd = ($rest | Select-Object -Skip 1) -join ' '
        if ($cmd -eq 'getprop ro.build.characteristics') { Write-Output $st['characteristics']; return }
        if ($cmd -eq 'getprop ro.serialno' -or $cmd -eq 'getprop ro.boot.serialno') { Write-Output $st['hwSerial']; return }
        if ($cmd -like 'pm list packages*') { foreach ($p in ($st['packages'] -split ',')) { Write-Output ("package:" + $p.Trim()) }; return }
        if ($cmd -eq 'wm density') { Write-Output ("Physical density: " + $st['density']); if ($st['overrideDensity']) { Write-Output ("Override density: " + $st['overrideDensity']) }; return }
        if ($cmd -eq 'wm size') { Write-Output ("Physical size: " + $st['size']); return }
        if ($cmd -eq 'cmd uimode night') { Write-Output ("Night mode: " + $st['nightMode']); return }
        if ($cmd -match '^cmd locale get-app-locales (\S+)') { Write-Output ("Locales for $($Matches[1]) for user 0 are [" + $st['appLocale'] + ']'); return }
        if ($cmd -match '^settings get system (\S+)') {
            switch ($Matches[1]) {
                'font_scale' { Write-Output $st['fontScale'] }
                'accelerometer_rotation' { Write-Output $st['autoRot'] }
                'user_rotation' { Write-Output $st['userRot'] }
                'system_locales' { Write-Output $st['sysLocales'] }
                'volume_music_speaker' {
                    if ($st['mediaVolumeMode'] -eq 'unreadable') { Write-Output 'null' } else { Write-Output $st['mediaVolume'] }
                }
                default { Write-Output 'null' }
            }
            return
        }
        if ($cmd -eq 'cmd media_session volume --stream 3 --get' -or $cmd -eq 'media volume --stream 3 --get') {
            if ($st['mediaVolumeMode'] -eq 'unreadable') {
                Write-Output "Error: Can't find service: media_session"
                $global:LASTEXITCODE = 1
                return
            }
            if ($st['mediaVolumeMode'] -eq 'fallback-media' -and $cmd -like 'cmd media_session*') {
                Write-Output "Can't find service: media_session"
                $global:LASTEXITCODE = 1
                return
            }
            Write-Output '[v] will control stream=3 (STREAM_MUSIC)'
            Write-Output ("[v] volume is " + $st['mediaVolume'] + ' in range [0..15]')
            return
        }
        if ($cmd -match '^(?:cmd media_session volume|media volume) --stream 3 --set (\d+)$') {
            $val = $Matches[1]
            if ($st['mediaVolumeMode'] -eq 'stuck') {
                Write-Output ("[v] will set volume to $val")
                return
            }
            if ($st['mediaVolumeMode'] -eq 'unreadable') {
                Write-Output "Error: Can't find service: media_session"
                $global:LASTEXITCODE = 1
                return
            }
            if ($st['mediaVolumeMode'] -eq 'fallback-media' -and $cmd -like 'cmd media_session*') {
                Write-Output "Can't find service: media_session"
                $global:LASTEXITCODE = 1
                return
            }
            $st['mediaVolume'] = $val; & $save
            Write-Output ("[v] will set volume to $val")
            return
        }
        if ($cmd -eq 'dumpsys audio') {
            if ($st['audioDump']) { foreach ($l in ($st['audioDump'] -split '\|')) { Write-Output $l } }
            return
        }
        if ($cmd -like 'am force-stop *' -or $cmd -eq 'input keyevent KEYCODE_SLEEP' -or $cmd -like 'input keyevent *') {
            return
        }
        if ($cmd -eq 'echo ok') { Write-Output 'ok'; return }
    }
}
'@

    $preloadScript = @"
. '$($repoRoot.Replace("'", "''"))/tools/harness/_profile.ps1'
. '$($devicesDir.Replace("'", "''"))/_device-lease.ps1'
. '$($devicesDir.Replace("'", "''"))/_android-core.ps1'
. '$($devicesDir.Replace("'", "''"))/_android-ui.ps1'
. '$($devicesDir.Replace("'", "''"))/_android-state.ps1'
. '$($devicesDir.Replace("'", "''"))/_android-boot.ps1'
"@
    $initPs = [PowerShell]::Create()
    $initPs.Runspace = $sharedRs
    $null = $initPs.AddScript($stubFuncDef).Invoke()
    $initPs.Commands.Clear()
    $null = $initPs.AddScript($preloadScript).Invoke()
    $initPs.Dispose()

    function Assert-That([bool]$Condition, [string]$Message) {
        if (-not $Condition) { throw $Message }
    }

    function Invoke-InSharedRs([scriptblock]$Body, [object[]]$ArgList = @()) {
        $ps = [PowerShell]::Create()
        $ps.Runspace = $sharedRs
        $null = $ps.AddScript($Body)
        foreach ($a in $ArgList) { $null = $ps.AddArgument($a) }
        try {
            $res = @($ps.Invoke())
            if ($ps.Streams.Error.Count -gt 0) {
                throw (($ps.Streams.Error | ForEach-Object { $_.ToString() }) -join '; ')
            }
            return , $res
        }
        finally { $ps.Dispose() }
    }

    function Run-Case([string]$Name, [scriptblock]$Body) {
        $script:run++
        Write-Host -NoNewline "CASE  $Name ... "
        try {
            & $Body
            $script:passed++
            Write-Host 'PASS' -ForegroundColor Green
        }
        catch {
            $script:failed++
            Write-Host 'FAIL' -ForegroundColor Red
            Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
        }
    }

    $cliRunner = {
        param($ScriptPath, $ArgList)
        $pos = [System.Collections.Generic.List[string]]::new()
        $named = @{}
        $knownSwitches = @('Release', 'LongPress', 'Latest', 'Exact', 'NoIdle', 'NoWait', 'Shot', 'Picture', 'NoErrors', 'Ids', 'Json', 'Strict', 'StrictExit', 'Claim', 'ClaimFree', 'Yes', 'KeepRotation', 'NoRestore', 'KeepLease', 'Help')
        for ($i = 0; $i -lt $ArgList.Count; $i++) {
            $tok = [string]$ArgList[$i]
            if ($tok.StartsWith('-')) {
                $pName = $tok.Substring(1)
                if ($knownSwitches -contains $pName) { $named[$pName] = $true }
                elseif (($i + 1) -lt $ArgList.Count) { $named[$pName] = $ArgList[++$i] }
                else { $named[$pName] = $true }
            } else { $pos.Add($tok) }
        }
        $out = & $ScriptPath @pos @named
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Output = ($out -join "`n") }
    }

    function Write-DevKv([string]$Serial, [hashtable]$Pairs) {
        $p = Join-Path $stubStateDir ("dev_{0}.kv" -f ($Serial -replace '[^A-Za-z0-9._-]', '_'))
        $lines = foreach ($k in $Pairs.Keys) { "$k=$($Pairs[$k])" }
        [System.IO.File]::WriteAllLines($p, $lines, $utf8)
    }
    function Read-DevKv([string]$Serial) {
        $p = Join-Path $stubStateDir ("dev_{0}.kv" -f ($Serial -replace '[^A-Za-z0-9._-]', '_'))
        $d = @{}
        if (Test-Path -LiteralPath $p) {
            foreach ($line in [System.IO.File]::ReadAllLines($p, $utf8)) {
                $idx = $line.IndexOf('=')
                if ($idx -gt 0) { $d[$line.Substring(0, $idx)] = $line.Substring($idx + 1) }
            }
        }
        return $d
    }

    Run-Case '1. ConvertFrom-AndroidMediaVolumeOutput and volume.music state commands' {
        $v = (Invoke-InSharedRs {
            $p1 = ConvertFrom-AndroidMediaVolumeOutput "[v] will control stream=3 (STREAM_MUSIC)`n[v] volume is 9 in range [0..15]"
            $p2 = ConvertFrom-AndroidMediaVolumeOutput 'volume is 0 in range [0..25]'
            $p3 = ConvertFrom-AndroidMediaVolumeOutput '  7  '
            $p4 = ConvertFrom-AndroidMediaVolumeOutput 'null'
            $p5 = ConvertFrom-AndroidMediaVolumeOutput 'Error: unavailable'
            $rd = (Get-AndroidStateReadCommand -Key 'volume.music') -join ' '
            $rr = ConvertFrom-AndroidStateReading -Key 'volume.music' -Text 'volume is 11 in range [0..15]'
            $rs = (Get-AndroidStateRestoreCommand -Key 'volume.music' -Original 4) -join ' '
            $rsNull = (Get-AndroidStateRestoreCommand -Key 'volume.music' -Original $null) -join ' '
            return [pscustomobject]@{ p1 = $p1; p2 = $p2; p3 = $p3; p4 = $p4; p5 = $p5; rd = $rd; rr = $rr; rs = $rs; rsNull = $rsNull }
        })[-1]
        Assert-That ($v.p1 -eq 9 -and $v.p2 -eq 0 -and $v.p3 -eq 7 -and $null -eq $v.p4 -and $null -eq $v.p5) "parse mismatch: $($v | ConvertTo-Json -Compress)"
        Assert-That ($v.rd -ceq 'shell cmd media_session volume --stream 3 --get') "read cmd: $($v.rd)"
        Assert-That ($v.rr -eq 11) "state reading: $($v.rr)"
        Assert-That ($v.rs -ceq 'shell cmd media_session volume --stream 3 --set 4') "restore cmd: $($v.rs)"
        Assert-That ($v.rsNull -ceq 'shell cmd media_session volume --stream 3 --set 0') "null restore cmd: $($v.rsNull)"
    }

    Run-Case '2. Read-AndroidMediaVolume and Set-AndroidMediaVolume fallback chain (no settings put, stream 3 only)' {
        $v = (Invoke-InSharedRs {
            $calls1 = [Collections.Generic.List[string]]::new()
            $inv1 = {
                param($AdbArgs)
                $cmd = $AdbArgs -join ' '
                $calls1.Add($cmd)
                if ($cmd -eq 'shell cmd media_session volume --stream 3 --get') { return @{ ok = $false; output = "Can't find service" } }
                if ($cmd -eq 'shell media volume --stream 3 --get') { return @{ ok = $false; output = 'not found' } }
                if ($cmd -eq 'shell settings get system volume_music_speaker') { return @{ ok = $true; output = '6' } }
                return @{ ok = $false; output = 'unexpected' }
            }
            $rFallback = Read-AndroidMediaVolume -InvokeAdbCommand $inv1

            $calls2 = [Collections.Generic.List[string]]::new()
            $stateVol = 8
            $inv2 = {
                param($AdbArgs)
                $cmd = $AdbArgs -join ' '
                $calls2.Add($cmd)
                if ($cmd -eq 'shell cmd media_session volume --stream 3 --set 0') { return @{ ok = $true; output = "Can't find service: media_session" } }
                if ($cmd -eq 'shell media volume --stream 3 --set 0') { $script:stateVol = 0; return @{ ok = $true; output = '[v] will set volume to 0' } }
                if ($cmd -eq 'shell cmd media_session volume --stream 3 --get') { return @{ ok = $false; output = "Can't find service" } }
                if ($cmd -eq 'shell media volume --stream 3 --get') { return @{ ok = $true; output = "volume is $script:stateVol in range [0..15]" } }
                return @{ ok = $false; output = 'unexpected' }
            }
            $script:stateVol = 8
            $sFallback = Set-AndroidMediaVolume -Volume 0 -InvokeAdbCommand $inv2
            $hasSettingsPut = (@($calls2 | Where-Object { $_ -match 'settings\s+put' }).Count -gt 0)
            $hasOtherStream = (@(($calls1 + $calls2) | Where-Object { $_ -match '--stream\s+[245]\b' }).Count -gt 0)
            return [pscustomobject]@{
                rOk = $rFallback.ok; rVol = $rFallback.volume; rSrc = $rFallback.source
                sOk = $sFallback.ok; sVol = $sFallback.volume; sSrc = $sFallback.source
                hasSettingsPut = $hasSettingsPut; hasOtherStream = $hasOtherStream
            }
        })[-1]
        Assert-That ($v.rOk -and $v.rVol -eq 6 -and $v.rSrc -eq 'settings-system') "read fallback mismatch: $($v | ConvertTo-Json -Compress)"
        Assert-That ($v.sOk -and $v.sVol -eq 0 -and $v.sSrc -eq 'media-volume') "set fallback mismatch: $($v | ConvertTo-Json -Compress)"
        Assert-That (-not $v.hasSettingsPut -and -not $v.hasOtherStream) 'must never use settings put or touch streams 2/4/5'
    }

    Run-Case '3. Test-AndroidVolumeKey classifies up/mute as raising, down as safe, others non-volume' {
        $v = (Invoke-InSharedRs {
            $cases = @(
                @{ k = '24'; iv = $true; r = $true }
                @{ k = 'KEYCODE_VOLUME_UP'; iv = $true; r = $true }
                @{ k = 'VOLUME_UP'; iv = $true; r = $true }
                @{ k = '164'; iv = $true; r = $true }
                @{ k = 'KEYCODE_VOLUME_MUTE'; iv = $true; r = $true }
                @{ k = 'volume_mute'; iv = $true; r = $true }
                @{ k = '25'; iv = $true; r = $false }
                @{ k = 'KEYCODE_VOLUME_DOWN'; iv = $true; r = $false }
                @{ k = 'VOLUME_DOWN'; iv = $true; r = $false }
                @{ k = 'KEYCODE_BACK'; iv = $false; r = $false }
                @{ k = '4'; iv = $false; r = $false }
            )
            $bad = @()
            foreach ($c in $cases) {
                $res = Test-AndroidVolumeKey -Key $c.k
                if ($res.isVolume -ne $c.iv -or $res.raises -ne $c.r) {
                    $bad += "$($c.k): got isVolume=$($res.isVolume) raises=$($res.raises)"
                }
            }
            return ($bad -join '; ')
        })[-1]
        Assert-That ([string]::IsNullOrEmpty($v)) "key classification failures: $v"
    }

    Run-Case '4. Test-AndroidVolumeShellCommand and ConvertFrom-AndroidShellMutation' {
        $v = (Invoke-InSharedRs {
            $cases = @(
                @{ cmd = 'cmd media_session volume --stream 3 --get'; iv = $true; m = $false; r = $false; mk = $null }
                @{ cmd = 'media volume --stream 3 --get'; iv = $true; m = $false; r = $false; mk = $null }
                @{ cmd = 'settings get system volume_music_speaker'; iv = $true; m = $false; r = $false; mk = $null }
                @{ cmd = 'cmd media_session volume --stream 3 --set 0'; iv = $true; m = $true; r = $false; mk = 'volume.music' }
                @{ cmd = 'media volume --stream 3 --adj lower'; iv = $true; m = $true; r = $false; mk = 'volume.music' }
                @{ cmd = 'input keyevent 25'; iv = $true; m = $true; r = $false; mk = 'volume.music' }
                @{ cmd = 'input keyboard keyevent VOLUME_DOWN'; iv = $true; m = $true; r = $false; mk = 'volume.music' }
                @{ cmd = 'settings put system volume_music_speaker 0'; iv = $true; m = $true; r = $false; mk = 'volume.music' }
                @{ cmd = 'cmd media_session volume --stream 3 --set 5'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = 'cmd media_session volume --set 1'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = 'media volume --stream 3 --adj raise'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = 'input keyevent 24'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = 'input keyevent --longpress 164'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = 'cmd media_session volume --stream 2 --set 0'; iv = $true; m = $true; r = $true; mk = $null }
                @{ cmd = 'cmd media_session volume --stream 4 --set 3'; iv = $true; m = $true; r = $true; mk = $null }
                @{ cmd = 'settings put system volume_ring 0'; iv = $true; m = $true; r = $true; mk = $null }
                @{ cmd = 'settings put system volume_alarm 2'; iv = $true; m = $true; r = $true; mk = $null }
                @{ cmd = 'settings put system volume_notification 0'; iv = $true; m = $true; r = $true; mk = $null }
                @{ cmd = 'settings delete system volume_music_speaker'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = 'cmd media_session volume --stream 3 --get && input keyevent 24'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = 'sh -c "cmd media_session volume --stream 3 --set 2"'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = '/system/bin/input keyevent 24'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = '/system/bin/cmd media_session volume --stream 3 --set 7'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = 'su 0 input keyevent 24'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = '/system/bin/sh -c "/system/bin/media volume --set 7"'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = 'su root /system/bin/settings put system volume_music 7'; iv = $true; m = $true; r = $true; mk = 'volume.music' }
                @{ cmd = '/system/bin/input keyevent 25'; iv = $true; m = $true; r = $false; mk = 'volume.music' }
                @{ cmd = 'dumpsys audio'; iv = $false; m = $false; r = $false; mk = $null }
                @{ cmd = 'settings put system font_scale 1.2'; iv = $false; m = $false; r = $false; mk = 'settings.system.font_scale' }
            )
            $bad = @()
            foreach ($c in $cases) {
                $res = Test-AndroidVolumeShellCommand -Command $c.cmd
                $mut = ConvertFrom-AndroidShellMutation -Command $c.cmd
                $gotKey = if ($null -ne $mut) { $mut.Key } else { $null }
                if ($res.isVolume -ne $c.iv -or $res.mutates -ne $c.m -or $res.raises -ne $c.r -or $gotKey -ne $c.mk) {
                    $bad += "[$($c.cmd)] got iv=$($res.isVolume) m=$($res.mutates) r=$($res.raises) key=$gotKey"
                }
            }
            return ($bad -join '; ')
        })[-1]
        Assert-That ([string]::IsNullOrEmpty($v)) "shell classification failures: $v"
    }

    Run-Case '5. Physical state-begin snapshots original volume, mutes stream 3 to 0, fails closed if mute fails' {
        $adbLog = Join-Path $stubStateDir 'state-begin.log'
        $savedLog = $env:SZA_STUB_ADB_LOG
        try {
            $env:SZA_STUB_ADB_LOG = $adbLog
            if (Test-Path -LiteralPath $adbLog) { Remove-Item -LiteralPath $adbLog -Force }
            Write-DevKv 'PHYS1' @{
                characteristics = 'default'; model = 'VolPhone'; hwSerial = 'PHYS1'; packages = 'com.example.vol.debug'
                density = '420'; size = '1080x2340'; fontScale = '1.0'; autoRot = '0'; userRot = '0'; sysLocales = 'en-US'
                nightMode = 'no'; appLocale = ''; mediaVolume = '9'; ringVolume = '5'; alarmVolume = '6'; mediaVolumeMode = 'normal'
            }
            $r = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'PHYS1', '-Json')))[-1]
            Assert-That ($r.Exit -eq 0) "state-begin failed: $($r.Output)"
            $j = $r.Output | ConvertFrom-Json
            Assert-That ($j.data.mediaVolume.original -eq 9 -and $j.data.mediaVolume.current -eq 0 -and $j.data.mediaVolume.muted -and $j.data.mediaVolume.policy -eq 'mute') "mediaVolume JSON mismatch: $($r.Output)"
            $jo = Get-Content -Raw -LiteralPath $j.data.journal | ConvertFrom-Json
            Assert-That ($jo.entries.'volume.music'.original -eq 9 -and $jo.entries.'volume.music'.policy -eq 'mute') 'journal must record original=9 and policy=mute'
            $after = Read-DevKv 'PHYS1'
            Assert-That ($after['mediaVolume'] -eq '0' -and $after['ringVolume'] -eq '5' -and $after['alarmVolume'] -eq '6') 'only stream 3 must be muted'
            $calls = @([IO.File]::ReadAllLines($adbLog))
            Assert-That (@($calls | Where-Object { $_ -match '--stream\s+[245]\b' }).Count -eq 0) 'must never touch ring/alarm/notification streams'
            $null = Invoke-InSharedRs { [void](Invoke-DeviceLease -Verb Release -Id 'PHYS1') }

            # Failed readback on state-begin exits 7 and releases lease.
            Write-DevKv 'PHYS1' @{
                characteristics = 'default'; model = 'VolPhone'; hwSerial = 'PHYS1'; packages = 'com.example.vol.debug'
                density = '420'; size = '1080x2340'; fontScale = '1.0'; autoRot = '0'; userRot = '0'; sysLocales = 'en-US'
                nightMode = 'no'; appLocale = ''; mediaVolume = '9'; ringVolume = '5'; alarmVolume = '6'; mediaVolumeMode = 'stuck'
            }
            $rFail = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'PHYS1', '-Json')))[-1]
            Assert-That ($rFail.Exit -eq 7 -and $rFail.Output -match 'failed to mute') "stuck mute must exit 7: $($rFail.Exit) $($rFail.Output)"
            $leasesLeft = (Invoke-InSharedRs { @(Get-DeviceLeases | Where-Object { $_.id -eq 'PHYS1' }).Count })[-1]
            Assert-That ($leasesLeft -eq 0) 'failed state-begin must release lease'
        }
        finally { $env:SZA_STUB_ADB_LOG = $savedLog }
    }

    Run-Case '6. Auto-claim mutes newly claimed physical device and skips emulator' {
        Write-DevKv 'PHYS1' @{
            characteristics = 'default'; model = 'VolPhone'; hwSerial = 'PHYS1'; packages = 'com.example.vol.debug'
            mediaVolume = '8'; mediaVolumeMode = 'normal'
        }
        Write-DevKv 'emulator-5554' @{
            characteristics = 'default'; model = 'VolEmu'; hwSerial = 'EMULATOR1'; avdName = 'VolEmu'; packages = 'com.example.vol.debug'
            mediaVolume = '8'; mediaVolumeMode = 'normal'
        }
        $rPhys = (Invoke-InSharedRs $cliRunner @($cliPath, @('shell', '-DeviceId', 'PHYS1', '-Cmd', 'echo ok', '-Json')))[-1]
        Assert-That ($rPhys.Exit -eq 0) "physical shell failed: $($rPhys.Output)"
        Assert-That ((Read-DevKv 'PHYS1')['mediaVolume'] -eq '0') 'newly claimed physical device must be muted to 0'

        $rEmu = (Invoke-InSharedRs $cliRunner @($cliPath, @('shell', '-DeviceId', 'emulator-5554', '-Cmd', 'echo ok', '-Json')))[-1]
        Assert-That ($rEmu.Exit -eq 0) "emulator shell failed: $($rEmu.Output)"
        Assert-That ((Read-DevKv 'emulator-5554')['mediaVolume'] -eq '8') 'emulator must not be auto-muted on claim'
    }

    Run-Case '7. key and shell refuse raises on physical device (exit 5) and allow/journal on emulator' {
        $adbLog = Join-Path $stubStateDir 'refuse.log'
        $savedLog = $env:SZA_STUB_ADB_LOG
        try {
            $env:SZA_STUB_ADB_LOG = $adbLog
            Write-DevKv 'PHYS1' @{
                characteristics = 'default'; model = 'VolPhone'; hwSerial = 'PHYS1'; packages = 'com.example.vol.debug'
                density = '420'; size = '1080x2340'; fontScale = '1.0'; autoRot = '0'; userRot = '0'; sysLocales = 'en-US'
                nightMode = 'no'; appLocale = ''; mediaVolume = '0'; mediaVolumeMode = 'normal'
            }
            if (Test-Path -LiteralPath $adbLog) { Remove-Item -LiteralPath $adbLog -Force }
            foreach ($rk in @('24', 'KEYCODE_VOLUME_UP', '164', 'VOLUME_MUTE')) {
                $r = (Invoke-InSharedRs $cliRunner @($cliPath, @('key', '-DeviceId', 'PHYS1', '-Key', $rk, '-NoWait', '-Json')))[-1]
                Assert-That ($r.Exit -eq 5 -and $r.Output -match 'dumpsys audio' -and $r.Output -match 'state:started' -and $r.Output -match 'dumpsys media_session') "key '$rk' must exit 5 with guidance: $($r.Exit) $($r.Output)"
            }
            foreach ($rc in @('cmd media_session volume --stream 3 --set 5', 'media volume --stream 3 --adj raise', 'input keyevent 24', 'input keyevent 164', 'settings put system volume_ring 0')) {
                $r = (Invoke-InSharedRs $cliRunner @($cliPath, @('shell', '-DeviceId', 'PHYS1', '-Cmd', $rc, '-Json')))[-1]
                Assert-That ($r.Exit -eq 5 -and $r.Output -match 'dumpsys audio' -and $r.Output -match 'dumpsys media_session') "shell '$rc' must exit 5 with guidance: $($r.Exit) $($r.Output)"
            }
            $calls = @([IO.File]::ReadAllLines($adbLog))
            $badExec = @($calls | Where-Object { $_ -match 'input keyevent (24|164|KEYCODE_VOLUME_UP|VOLUME_MUTE)|--set 5|--adj raise|volume_ring' })
            Assert-That ($badExec.Count -eq 0) "refused commands must never reach adb: $($badExec -join '; ')"

            # Safe key/shell on physical device allowed.
            $rSafeKey = (Invoke-InSharedRs $cliRunner @($cliPath, @('key', '-DeviceId', 'PHYS1', '-Key', '25', '-NoWait', '-Json')))[-1]
            $rSafeSh = (Invoke-InSharedRs $cliRunner @($cliPath, @('shell', '-DeviceId', 'PHYS1', '-Cmd', 'cmd media_session volume --stream 3 --get', '-Json')))[-1]
            Assert-That ($rSafeKey.Exit -eq 0 -and $rSafeSh.Exit -eq 0) 'safe volume down and --get must pass on physical device'

            # Emulator allows raising and journals volume.music.
            Write-DevKv 'emulator-5554' @{
                characteristics = 'default'; model = 'VolEmu'; hwSerial = 'EMULATOR1'; avdName = 'VolEmu'; packages = 'com.example.vol.debug'
                density = '420'; size = '1080x2340'; fontScale = '1.0'; autoRot = '0'; userRot = '0'; sysLocales = 'en-US'
                nightMode = 'no'; appLocale = ''; mediaVolume = '5'; mediaVolumeMode = 'normal'
            }
            $emuJournalPath = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'emulator-5554', '-Json')))[-1].Output | ConvertFrom-Json
            $rEmuSh = (Invoke-InSharedRs $cliRunner @($cliPath, @('shell', '-DeviceId', 'emulator-5554', '-Cmd', 'cmd media_session volume --stream 3 --set 10', '-Json')))[-1]
            Assert-That ($rEmuSh.Exit -eq 0 -and (Read-DevKv 'emulator-5554')['mediaVolume'] -eq '10') "emulator raise failed: $($rEmuSh.Output)"
            $emuJo = Get-Content -Raw -LiteralPath $emuJournalPath.data.journal | ConvertFrom-Json
            Assert-That ($emuJo.entries.'volume.music'.original -eq 5) 'emulator shell must journal original volume.music=5'
            $rEmuCheck = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-check', '-DeviceId', 'emulator-5554', '-KeepLease', '-Json')))[-1]
            Assert-That ($rEmuCheck.Exit -eq 0 -and (Read-DevKv 'emulator-5554')['mediaVolume'] -eq '5') "emulator state-check must restore original 5: $($rEmuCheck.Output)"
            $null = Invoke-InSharedRs { [void](Invoke-DeviceLease -Verb Release -Id 'avd:VolEmu') }
        }
        finally { $env:SZA_STUB_ADB_LOG = $savedLog }
    }

    Run-Case '8. Physical state-check leaves muted, -NoRestore stays read-only, stuck/unreadable exits 13' {
        $adbLog = Join-Path $stubStateDir 'restore.log'
        $savedLog = $env:SZA_STUB_ADB_LOG
        try {
            $env:SZA_STUB_ADB_LOG = $adbLog
            Write-DevKv 'PHYS1' @{
                characteristics = 'default'; model = 'VolPhone'; hwSerial = 'PHYS1'; packages = 'com.example.vol.debug'
                density = '420'; size = '1080x2340'; fontScale = '1.0'; autoRot = '0'; userRot = '0'; sysLocales = 'en-US'
                nightMode = 'no'; appLocale = ''; mediaVolume = '9'; ringVolume = '5'; alarmVolume = '6'; mediaVolumeMode = 'normal'
            }
            $rBegin = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'PHYS1', '-Json')))[-1]
            Assert-That ($rBegin.Exit -eq 0) 'state-begin failed'

            # Simulate drift (> 0) and check -NoRestore is read-only and exits 13.
            $d = Read-DevKv 'PHYS1'; $d['mediaVolume'] = '4'; Write-DevKv 'PHYS1' $d
            if (Test-Path -LiteralPath $adbLog) { Remove-Item -LiteralPath $adbLog -Force }
            $rNoRest = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-check', '-DeviceId', 'PHYS1', '-NoRestore', '-Json')))[-1]
            Assert-That ($rNoRest.Exit -eq 13 -and $rNoRest.Output -match 'volume\.music') "-NoRestore must exit 13 on drift: $($rNoRest.Exit) $($rNoRest.Output)"
            $roCalls = @([IO.File]::ReadAllLines($adbLog))
            Assert-That (@($roCalls | Where-Object { $_ -match '--set|force-stop|KEYCODE_SLEEP' }).Count -eq 0) '-NoRestore must stay strictly read-only'

            # Normal restore re-mutes drift to 0 (NEVER restores original 9).
            $rRest = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-check', '-DeviceId', 'PHYS1', '-Json')))[-1]
            Assert-That ($rRest.Exit -eq 0 -and (Read-DevKv 'PHYS1')['mediaVolume'] -eq '0') "restore must re-mute to 0, not 9: $($rRest.Output)"

            # Stuck > 0 after restore fails exit 13 and releases lease.
            Write-DevKv 'PHYS1' @{
                characteristics = 'default'; model = 'VolPhone'; hwSerial = 'PHYS1'; packages = 'com.example.vol.debug'
                density = '420'; size = '1080x2340'; fontScale = '1.0'; autoRot = '0'; userRot = '0'; sysLocales = 'en-US'
                nightMode = 'no'; appLocale = ''; mediaVolume = '3'; mediaVolumeMode = 'normal'
            }
            $null = Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'PHYS1', '-Json'))
            $d2 = Read-DevKv 'PHYS1'; $d2['mediaVolume'] = '3'; $d2['mediaVolumeMode'] = 'stuck'; Write-DevKv 'PHYS1' $d2
            $rStuck = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-check', '-DeviceId', 'PHYS1', '-Json')))[-1]
            Assert-That ($rStuck.Exit -eq 13) "stuck volume must exit 13: $($rStuck.Exit) $($rStuck.Output)"
            $leasesLeft = (Invoke-InSharedRs { @(Get-DeviceLeases | Where-Object { $_.id -eq 'PHYS1' }).Count })[-1]
            Assert-That ($leasesLeft -eq 0) 'stuck exit 13 must release lease'

            # Unreadable volume on -NoRestore exits 13 cleanly.
            Write-DevKv 'PHYS1' @{
                characteristics = 'default'; model = 'VolPhone'; hwSerial = 'PHYS1'; packages = 'com.example.vol.debug'
                density = '420'; size = '1080x2340'; fontScale = '1.0'; autoRot = '0'; userRot = '0'; sysLocales = 'en-US'
                nightMode = 'no'; appLocale = ''; mediaVolume = '0'; mediaVolumeMode = 'normal'
            }
            $null = Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'PHYS1', '-Json'))
            $d3 = Read-DevKv 'PHYS1'; $d3['mediaVolumeMode'] = 'unreadable'; Write-DevKv 'PHYS1' $d3
            $rUnread = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-check', '-DeviceId', 'PHYS1', '-NoRestore', '-Json')))[-1]
            Assert-That ($rUnread.Exit -eq 13) "unreadable volume -NoRestore must exit 13: $($rUnread.Exit) $($rUnread.Output)"
            $null = Invoke-InSharedRs { [void](Invoke-DeviceLease -Verb Release -Id 'PHYS1') }
        }
        finally { $env:SZA_STUB_ADB_LOG = $savedLog }
    }
}
finally {
    if ($sharedRs) { $sharedRs.Dispose() }
    foreach ($k in $savedEnv.Keys) {
        [Environment]::SetEnvironmentVariable($k, $savedEnv[$k])
    }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ("`nCases: {0} | Passed: {1} | Failed: {2}" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
