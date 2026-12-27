#requires -Version 7.0
<#
.SYNOPSIS
    Fast hermetic contract suite for tools/harness/devices/android-device.ps1 (CANONR-0428, HARNESS-PROFILE rule 20).

.DESCRIPTION
    Exercises profile defaults/overrides, physical-before-emulator ordering, integrated device leasing,
    step-instead-of-pause settling + combined screen/shot/error response, never-resting FixedPauseMs and
    FLAG_SECURE handling, full state-begin/state-check restoration + safe pushed-file cleanup, and
    protected-device / safety guards over a throwaway directory and an in-process adb stub function.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
$devicesDir = Join-Path $repoRoot 'tools/harness/devices'
$cliPath = Join-Path $devicesDir 'android-device.ps1'

$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('android-device-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolioRoot = Join-Path $scratch 'portfolio'
$profileHome = Join-Path $scratch 'home'
$projDir = Join-Path $scratch 'proj'
$stubDir = Join-Path $scratch 'stub'
$stubStateDir = Join-Path $scratch 'adb-state'
$stateRoot = Join-Path $scratch 'device-state'
New-Item -ItemType Directory -Path $portfolioRoot, $profileHome, $projDir, $stubDir, $stubStateDir, $stateRoot | Out-Null

$savedEnv = @{}
foreach ($k in 'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_AGENT_ID', 'SZA_PASS_LEASE', 'SZA_TICKET_SOURCE','SZA_ANDROID_ADB', 'SZA_ANDROID_EMULATOR', 'SZA_ANDROID_CLI', 'SZA_ANDROID_SKIP_START_SERVER', 'SZA_DEVICE_STATE_ROOT', 'SZA_PROTECTED_DEVICE_SERIALS', 'SZA_STUB_ADB_STATE', 'SZA_STUB_PNG', 'SZA_ANDROID_ADB_TIMEOUT_MS', 'USERPROFILE') {
    $savedEnv[$k] = [Environment]::GetEnvironmentVariable($k)
}

$sharedRs = $null
$run = 0; $passed = 0; $failed = 0
try {
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $pngBase64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC'
    $pngPath = Join-Path $stubDir 'sample.png'
    [System.IO.File]::WriteAllBytes($pngPath, [Convert]::FromBase64String($pngBase64))

    $profileObj = @{
        version = '1'; projectName = 'SampleAndroid'; envPrefix = 'SZA'
        android = @{
            packageId = 'com.example.app'; defaultModule = 'mobile'; defaultFlavor = 'standard'
            modules = @{
                mobile = @{ formFactor = 'phone'; mainActivity = 'com.example.app.MainActivity'; flavors = @('standard'); apkDirTemplate = 'mobile/build/{flavor}' }
                watchmod = @{ formFactor = 'watch'; mainActivity = 'com.example.app.watch.MainActivity'; flavors = @('standard'); apkDirTemplate = 'watchmod/build/{flavor}' }
            }
            screens = @{
                settings = @{ activity = 'com.example.app.SettingsActivity'; noIdle = $false; secure = $true }
                player = @{ activity = 'com.example.app.PlayerActivity'; noIdle = $true; fixedPauseMs = 60 }
            }
            state = @{ dataStoreFiles = @('prefs.pb') }
            log = @{ extraPatterns = @('SampleTag') }
            protectedSerials = @('PHONESER1')
        }
    }
    [System.IO.File]::WriteAllText((Join-Path $projDir '.sza-profile.json'), ($profileObj | ConvertTo-Json -Depth 8), $utf8)

    $env:SZA_PORTFOLIO_ROOT = $portfolioRoot
    $env:SZA_PROJECT_ROOT = $projDir
    $env:SZA_PROFILE_PATH = $null
    $env:USERPROFILE = $profileHome
    $env:SZA_ANDROID_ADB = 'function:Invoke-StubAdb'
    $env:SZA_ANDROID_CLI = 'off'
    $env:SZA_ANDROID_EMULATOR = 'function:Invoke-StubEmulator'
    $env:SZA_ANDROID_SKIP_START_SERVER = '1'
    $env:SZA_DEVICE_STATE_ROOT = $stateRoot
    $env:SZA_STUB_ADB_STATE = $stubStateDir
    $env:SZA_STUB_PNG = $pngPath
    $env:SZA_AGENT_ID = 'sess-runner'
    $env:SZA_PASS_LEASE = $null
    $env:SZA_TICKET_SOURCE = $null

    $sharedIss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $sharedRs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($sharedIss)
    $sharedRs.Open()

    $stubFuncDef = @'
function global:Invoke-StubAdb {
    param([Parameter(ValueFromRemainingArguments)][string[]]$AdbArgs)
    $stateDir = $env:SZA_STUB_ADB_STATE
    $pngFixture = $env:SZA_STUB_PNG
    $argsList = @($AdbArgs)
    $global:LASTEXITCODE = 0

    if ($argsList.Count -gt 0 -and $argsList[0] -eq 'start-server') { return }
    if ($argsList.Count -gt 0 -and $argsList[0] -eq 'devices') {
        Write-Output 'List of devices attached'
        Write-Output "PHONESER1`tdevice"
        Write-Output "emulator-5554`tdevice"
        $booted = Join-Path $stateDir 'booted.txt'
        if ([IO.File]::Exists($booted)) { foreach ($s in [IO.File]::ReadAllLines($booted)) { Write-Output "$s`tdevice" } }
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
        characteristics = 'default'; model = 'Pixel_Real'; release = '15'; sdk = '35'; hwSerial = 'PHONESER1'
        avdName = 'Pixel_9_API35'; packages = 'com.example.app.debug'; versionName = '1.2.3'
        density = '420'; overrideDensity = ''; size = '1080x2340'; overrideSize = ''
        fontScale = '1.0'; autoRot = '0'; userRot = '0'; sysLocales = 'en-US'; nightMode = 'no'; appLocale = ''
        secureWindow = 'false'; imeVisible = 'false'; idleRefusal = 'false'; screenMode = 'home'
        dumpPollCount = '0'; remoteFiles = '/sdcard/preexisting.jpg'
        logLines = '12-13 10:00:00.100  1234  1234 I AppTag  : startup ok|12-13 10:00:00.200  1234  1234 E AppTag  : old error before step'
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
    if ($rest.Count -ge 1 -and $rest[0] -eq 'logcat') {
        if ($rest -contains '-c') { $st['logLines'] = ''; & $save; return }
        foreach ($l in ($st['logLines'] -split '\|')) { if ($l) { Write-Output $l } }
        return
    }
    if ($rest.Count -ge 3 -and $rest[0] -eq 'pull') {
        $dest = $rest[2]
        $parent = Split-Path -Parent $dest
        if ($parent -and -not [IO.Directory]::Exists($parent)) { [IO.Directory]::CreateDirectory($parent) | Out-Null }
        if ($rest[1].EndsWith('.png', [StringComparison]::OrdinalIgnoreCase) -and [IO.File]::Exists($pngFixture)) {
            [IO.File]::Copy($pngFixture, $dest, $true)
        } else {
            [IO.File]::WriteAllText($dest, '<hierarchy rotation="0"><node text="Pulled" resource-id="com.example.app.debug:id/lblPulled" bounds="[10,10][200,60]"/></hierarchy>')
        }
        return
    }
    if ($rest.Count -ge 3 -and $rest[0] -eq 'exec-out' -and $rest[1] -eq 'uiautomator') {
        if ($st['idleRefusal'] -eq 'true') { Write-Output 'ERROR: could not get idle state.'; $global:LASTEXITCODE = 1; return }
        $cnt = [int]$st['dumpPollCount'] + 1
        $st['dumpPollCount'] = "$cnt"; & $save
        $mode = $st['screenMode']
        if ($mode -eq 'home') {
            Write-Output '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><hierarchy rotation="0"><node index="0" text="Settings" resource-id="com.example.app.debug:id/btnSettings" class="android.widget.Button" content-desc="" clickable="true" enabled="true" focused="false" bounds="[100,200][500,300]" /><node index="1" text="Sliver" resource-id="com.example.app.debug:id/btnSliver" class="android.widget.Button" content-desc="" clickable="true" enabled="true" focused="false" bounds="[100,2338][500,2340]" /></hierarchy>'
        } elseif ($mode -eq 'settings_transition' -and $cnt -eq 1) {
            Write-Output '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><hierarchy rotation="0"><node index="0" text="Loading" resource-id="com.example.app.debug:id/lblLoading" class="android.widget.TextView" content-desc="" clickable="false" enabled="true" focused="false" bounds="[100,200][500,300]" /></hierarchy>'
        } else {
            Write-Output '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><hierarchy rotation="0"><node index="0" text="Settings Title" resource-id="com.example.app.debug:id/lblSettings" class="android.widget.TextView" content-desc="" clickable="false" enabled="true" focused="false" bounds="[40,80][400,150]" /><node index="1" text="Dark mode" resource-id="com.example.app.debug:id/swDark" class="android.widget.Switch" content-desc="" checkable="true" checked="true" clickable="true" enabled="true" focused="false" bounds="[40,180][500,260]" /></hierarchy>'
        }
        return
    }
    if ($rest.Count -ge 2 -and $rest[0] -eq 'shell') {
        $cmd = ($rest | Select-Object -Skip 1) -join ' '
        if ($cmd -eq 'getprop sys.boot_completed') { Write-Output $st['bootCompleted']; return }
        if ($cmd -eq 'getprop ro.build.characteristics') { Write-Output $st['characteristics']; return }
        if ($cmd -eq 'getprop ro.serialno' -or $cmd -eq 'getprop ro.boot.serialno') { Write-Output $st['hwSerial']; return }
        if ($cmd -like 'pm list packages*') { foreach ($p in ($st['packages'] -split ',')) { Write-Output ("package:" + $p.Trim()) }; return }
        if ($cmd -like 'dumpsys package *') { Write-Output ("versionName=" + $st['versionName']); Write-Output 'versionCode=12'; return }
        if ($cmd -like 'dumpsys window*') {
            $fl = if ($st['secureWindow'] -eq 'true') { 'fl=81812000' } else { 'fl=81810000' }
            $win = if ($st['screenMode'] -eq 'home') { 'com.example.app.debug/MainActivity' } else { 'com.example.app.debug/SettingsActivity' }
            Write-Output "mCurrentFocus=Window{abc123 u0 $win}"
            Write-Output "  Window #1 Window{abc123 u0 ${win}:"
            Write-Output "    $fl"
            return
        }
        if ($cmd -eq 'dumpsys activity top') {
            Write-Output '  View Hierarchy:'
            Write-Output '    DecorView{11111111 V.E...... R....... 0,0-1080,2340}'
            Write-Output '      TextView{22222222 V.ED..... ........ 40,80-400,150 #7f01 com.example.app.debug:id/lblTicking}'
            return
        }
        if ($cmd -eq 'wm density') {
            Write-Output ("Physical density: " + $st['density'])
            if ($st['overrideDensity']) { Write-Output ("Override density: " + $st['overrideDensity']) }
            return
        }
        if ($cmd -match '^wm density (\S+)') { $st['overrideDensity'] = if ($Matches[1] -eq 'reset') { '' } else { $Matches[1] }; & $save; return }
        if ($cmd -eq 'wm size') { Write-Output ("Physical size: " + $st['size']); return }
        if ($cmd -match '^settings get (system|secure|global) (\S+)') {
            switch ($Matches[2]) {
                'font_scale' { Write-Output $st['fontScale'] }
                'accelerometer_rotation' { Write-Output $st['autoRot'] }
                'user_rotation' { Write-Output $st['userRot'] }
                'system_locales' { Write-Output $st['sysLocales'] }
                default { Write-Output 'null' }
            }
            return
        }
        if ($cmd -match '^settings put (system|secure|global) (\S+) (\S+)') {
            switch ($Matches[2]) {
                'font_scale' { $st['fontScale'] = $Matches[3] }
                'accelerometer_rotation' { $st['autoRot'] = $Matches[3] }
                'user_rotation' { $st['userRot'] = $Matches[3] }
                'system_locales' { $st['sysLocales'] = $Matches[3] }
            }
            & $save; return
        }
        if ($cmd -eq 'cmd uimode night') { Write-Output ("Night mode: " + $st['nightMode']); return }
        if ($cmd -match '^cmd uimode night (\S+)') { $st['nightMode'] = $Matches[1]; & $save; return }
        if ($cmd -match '^cmd locale get-app-locales (\S+)') { Write-Output ("Locales for $($Matches[1]) for user 0 are [" + $st['appLocale'] + ']'); return }
        if ($cmd -match '^cmd locale set-app-locales \S+ --locales\s*(.*)$') { $st['appLocale'] = $Matches[1].Trim(); & $save; return }
        if ($cmd -eq 'input tap 300 250') {
            $st['screenMode'] = 'settings_transition'; $st['dumpPollCount'] = '0'
            $st['logLines'] = $st['logLines'] + '|12-13 10:00:01.050  1234  1234 E AppTag  : settings warning after tap'
            & $save; return
        }
        if ($cmd -match "^stat -c '%F' '([^']+)'") {
            $p = $Matches[1] -replace '/+', '/'
            $files = @($st['remoteFiles'] -split ';' | Where-Object { $_ })
            Write-Output $(if ($files -contains $p) { 'regular file' } else { 'stat: No such file or directory' })
            return
        }
        if ($cmd -like "stat -c '%s'*") { Write-Output '1024'; return }
        if ($cmd -match "^rm -rf '([^']+)'") {
            $p = $Matches[1] -replace '/+', '/'
            $files = @($st['remoteFiles'] -split ';' | Where-Object { $_ -and $_ -ne $p })
            $st['remoteFiles'] = $files -join ';'
            & $save; return
        }
        if ($cmd -like 'pidof *') { Write-Output '1234'; return }
        if ($cmd -like 'ps -A *') { Write-Output '1234 com.example.app.debug'; return }
    }
}
function global:Invoke-StubEmulator {
    param([Parameter(ValueFromRemainingArguments)][string[]]$EmuArgs)
    $stateDir = $env:SZA_STUB_ADB_STATE
    $avd = $EmuArgs[[Array]::IndexOf($EmuArgs, '-avd') + 1]
    $serial = 'emulator-' + $EmuArgs[[Array]::IndexOf($EmuArgs, '-port') + 1]
    $held = @(Get-DeviceLeases | Where-Object { $_.id -eq "avd:$avd" -and $_.mine }).Count
    [IO.File]::AppendAllText((Join-Path $stateDir 'emulator.log'), "$avd $serial leases=$held`n")
    $done = if ($avd -like 'Hang*') { '0' } else { '1' }
    [IO.File]::WriteAllLines((Join-Path $stateDir "dev_$serial.kv"), [string[]]@("avdName=$avd", "bootCompleted=$done"))
    [IO.File]::AppendAllText((Join-Path $stateDir 'booted.txt'), "$serial`n")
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

    # Libraries already preloaded at top-level of $sharedRs above.

    Run-Case '1. HARNESS-PROFILE 0.27 defaults and project android override merge' {
        $res = Invoke-InSharedRs {
            Reset-SzaProfileCache
            $cfg = Resolve-AndroidProjectConfig
            return [pscustomobject]@{ pkg = $cfg.packageId; dbg = $cfg.debugPackageId; hasMod = ($cfg.modules.Contains('mobile') -and $cfg.modules.Contains('watchmod')); prot = ($cfg.protectedSerials -contains 'PHONESER1'); defEmpty = ($Script:SzaProfileDefaults.android.packageId -eq '') }
        }
        $v = $res[-1]
        Assert-That ($v.pkg -eq 'com.example.app' -and $v.dbg -eq 'com.example.app.debug' -and $v.hasMod -and $v.prot -and $v.defEmpty) 'profile android defaults/override mismatch'
    }

    Run-Case '2. Real-phone-before-emulator ordering, module resolution, and ready -Json' {
        $r = (Invoke-InSharedRs $cliRunner @($cliPath, @('ready', '-DeviceId', 'PHONESER1', '-ExpectedVersion', '1.2.3', '-Json')))[-1]
        $j = $r.Output | ConvertFrom-Json
        Assert-That ($r.Exit -eq 0 -and $j.ready -and $j.selectedDevice -eq 'PHONESER1' -and $j.versionMatch) "ready failed: $($r.Output)"
        $chk = (Invoke-InSharedRs {
            $ordered = @(Get-AndroidDevicePreferenceOrder -Serials @('emulator-5554', 'PHONESER1', 'emulator-5556'))
            $modWatch = Resolve-AndroidModuleForDevice -AndroidConfig (Resolve-AndroidProjectConfig) -ModuleName 'mobile' -ModuleWasNamed $true -FormFactor 'watch'
            return [pscustomobject]@{ first = $ordered[0]; second = $ordered[1]; refused = (-not $modWatch.ok) }
        })[-1]
        Assert-That ($chk.first -eq 'PHONESER1' -and $chk.second -eq 'emulator-5554' -and $chk.refused) 'ordering/module guard failed'
    }

    Run-Case '3. Integrated device lease blocks foreign mutating call (exit 3) while read-only succeeds' {
        $null = Invoke-InSharedRs { $env:SZA_AGENT_ID = 'sess-holder'; [void](Invoke-DeviceLease -Verb Claim -Id 'PHONESER1' -Reason 'foreign-walk'); $env:SZA_AGENT_ID = 'sess-caller' }
        try {
            $rMut = (Invoke-InSharedRs $cliRunner @($cliPath, @('tap-id', '-DeviceId', 'PHONESER1', '-ResourceId', 'btnSettings', '-Json')))[-1]
            Assert-That ($rMut.Exit -eq 3 -and $rMut.Output -match 'foreign-walk') "expected exit 3 naming holder reason, got $($rMut.Exit): $($rMut.Output)"
            $onlineRes = (Invoke-InSharedRs { [pscustomobject]@{ devs = @(Get-AndroidOnlineDevices -AdbPath 'Invoke-StubAdb') } })[-1]
            Assert-That ($onlineRes.devs -contains 'PHONESER1') 'read-only online list must succeed while leased'
        }
        finally {
            $null = Invoke-InSharedRs { $env:SZA_AGENT_ID = 'sess-holder'; [void](Invoke-DeviceLease -Verb Release -All); $env:SZA_AGENT_ID = 'sess-caller' }
        }
    }

    Run-Case '4. Step-instead-of-pause settles, attaches shot and errors since cursor, rejects IME/sliver' {
        $null = Invoke-InSharedRs {
            param($sr)
            Write-AndroidStepCursor -Path (Join-Path $sr 'PHONESER1.cursor.json') -RunStart '12-13 10:00:00.200' -LastStep '12-13 10:00:00.200'
        } @($stateRoot)
        $r = (Invoke-InSharedRs $cliRunner @($cliPath, @('tap-id', '-DeviceId', 'PHONESER1', '-ResourceId', 'btnSettings', '-SettlePollMs', '5', '-Shot', '-Json')))[-1]
        Assert-That ($r.Exit -eq 0) "tap-id failed: $($r.Output)"
        $j = $r.Output | ConvertFrom-Json
        Assert-That ($j.ok -and $j.data.settled -and $j.data.changed -and $j.data.screen.window -match 'SettingsActivity') 'tap-id settle/window failed'
        Assert-That ((Test-Path -LiteralPath $j.data.shot.file)) 'shot PNG must exist'
        Assert-That ($j.data.errors.count -eq 1 -and $j.data.errors.lines[0] -match 'settings warning after tap') "expected 1 step error, got $($j.data.errors.count)"

        $extra = (Invoke-InSharedRs {
            param($sr, $kvLines)
            $cursor2 = Read-AndroidStepCursor -Path (Join-Path $sr 'PHONESER1.cursor.json')
            $afterCursor = @(Select-AndroidLogLinesAfter -Lines $kvLines -Cursor $cursor2.lastStep)
            $sliverNode = @{ x1 = 100; y1 = 2338; x2 = 500; y2 = 2340 }
            $ime = Get-AndroidImeTouchRegion "mCurrentFocus=Window{abc u0 A}`n  Window #1 Window{def u0 InputMethod}:`n    isVisible=true`n    package=ime`n    touchable region=SkRegion((0,1800,1080,2340))`n  Window #2 Window{abc u0 A}:"
            return [pscustomobject]@{ afterCount = $afterCursor.Count; sliverTappable = (Test-AndroidUiNodeTappable $sliverNode); imeHit = (Test-AndroidPointUnderImeRegion -X 300 -Y 1950 -Region $ime) }
        } @($stateRoot, ((Read-DevKv 'PHONESER1')['logLines'] -split '\|')))[-1]
        Assert-That ($extra.afterCount -eq 0 -and -not $extra.sliverTappable -and $extra.imeHit) 'cursor/sliver/IME checks failed'
    }

    Run-Case '5. FixedPauseMs + NoIdle dumpsys fallback and FLAG_SECURE companion tree' {
        Write-DevKv 'emulator-5554' @{
            characteristics = 'default'; model = 'Emu'; release = '15'; sdk = '35'; hwSerial = 'EMULATOR1'
            avdName = 'Pixel_9_API35'; packages = 'com.example.app.debug'; versionName = '1.2.3'
            density = '420'; overrideDensity = ''; size = '1080x2340'; overrideSize = ''
            fontScale = '1.0'; autoRot = '0'; userRot = '0'; sysLocales = 'en-US'; nightMode = 'no'; appLocale = ''
            secureWindow = 'true'; imeVisible = 'false'; idleRefusal = 'true'; screenMode = 'home'
            dumpPollCount = '0'; remoteFiles = ''; logLines = ''
        }
        $treeOut = Join-Path $scratch 'emu_tree.xml'
        $chk = (Invoke-InSharedRs {
            param($dest)
            $settled = Wait-AndroidScreenSettle -AdbPath 'Invoke-StubAdb' -Id 'emulator-5554' -Destination $dest -FixedPauseMs 10 -NoIdle -Package 'com.example.app.debug'
            $winDump = "mCurrentFocus=Window{abc123 u0 com.example.app.debug/MainActivity}`n  Window #1 Window{abc123 u0 com.example.app.debug/MainActivity}:`n    fl=81812000"
            return [pscustomobject]@{ ok = $settled.ok; src = $settled.source; sec = (Test-AndroidSecureWindowFromDump $winDump) }
        } @($treeOut))[-1]
        Assert-That ($chk.ok -and $chk.src -eq 'dumpsys-top' -and $chk.sec) 'expected dumpsys-top fallback and FLAG_SECURE'
    }

    Run-Case '6. Full state-begin -> mutate settings & track file -> state-check restores all & cleans pushed file' {
        Write-DevKv 'PHONESER1' @{
            characteristics = 'default'; model = 'Pixel_Real'; release = '15'; sdk = '35'; hwSerial = 'PHONESER1'
            avdName = 'Pixel_9_API35'; packages = 'com.example.app.debug'; versionName = '1.2.3'
            density = '420'; overrideDensity = ''; size = '1080x2340'; overrideSize = ''
            fontScale = '1.0'; autoRot = '0'; userRot = '0'; sysLocales = 'en-US'; nightMode = 'no'; appLocale = ''
            secureWindow = 'false'; imeVisible = 'false'; idleRefusal = 'false'; screenMode = 'home'
            dumpPollCount = '0'; remoteFiles = '/sdcard/preexisting.jpg;/sdcard/test_fixture.txt'; logLines = ''
        }
        $rBegin = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'PHONESER1', '-Json')))[-1]
        Assert-That ($rBegin.Exit -eq 0) "state-begin failed: $($rBegin.Output)"
        $jBegin = $rBegin.Output | ConvertFrom-Json
        $tracked = (Invoke-InSharedRs {
            param($jp)
            $jo = Read-AndroidStateJournal -Path $jp
            $ok = Add-AndroidTrackedRemoteFile -Journal $jo -RemotePath '/sdcard/test_fixture.txt'
            Write-AndroidStateJournal -Path $jp -Journal $jo
            return $ok
        } @($jBegin.data.journal))[-1]
        Assert-That $tracked 'safe cleanup path must be tracked'

        $cur = Read-DevKv 'PHONESER1'
        $cur['overrideDensity'] = '500'; $cur['fontScale'] = '1.3'; $cur['nightMode'] = 'yes'; $cur['appLocale'] = 'uk'; $cur['userRot'] = '1'
        Write-DevKv 'PHONESER1' $cur

        $rRestore = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-check', '-DeviceId', 'PHONESER1', '-Json')))[-1]
        Assert-That ($rRestore.Exit -eq 0) "state-check restore failed: $($rRestore.Output)"
        $after = Read-DevKv 'PHONESER1'
        Assert-That ($after['overrideDensity'] -eq '' -and $after['nightMode'] -eq 'no' -and $after['appLocale'] -eq '' -and $after['fontScale'] -eq '1.0' -and $after['userRot'] -eq '0') 'scalar state must be restored'
        $rFiles = @($after['remoteFiles'] -split ';')
        Assert-That (($rFiles -contains '/sdcard/preexisting.jpg') -and -not ($rFiles -contains '/sdcard/test_fixture.txt')) 'only pushed test file must be removed'
        $leftRes = (Invoke-InSharedRs { [pscustomobject]@{ count = @(Get-DeviceLeases | Where-Object { $_.id -eq 'PHONESER1' }).Count } })[-1]
        Assert-That ($leftRes.count -eq 0) 'run-owned lease must be released after state-check'
    }

    Run-Case '7. Safety guards: protected device wipe/uninstall, clear, rotary on phone, swipe & clip-check' {
        $rProtWipe = (Invoke-InSharedRs $cliRunner @($cliPath, @('wipe-data', '-DeviceId', 'PHONESER1', '-Yes', '-Json')))[-1]
        Assert-That ($rProtWipe.Exit -eq 5 -and $rProtWipe.Output -match 'protected') "protected wipe-data -Yes must exit 5, got $($rProtWipe.Exit): $($rProtWipe.Output)"
        $chk = (Invoke-InSharedRs {
            $prot = Test-AndroidProtectedDevice -Serial 'PHONESER1' -HardwareSerial 'PHONESER1' -ProtectedSerials @('PHONESER1')
            $sw = Get-AndroidSwipeCoordinates -Direction 'up' -Width 1080 -Height 2340
            $shape = @{ width = 480; height = 480; radius = 240 }
            $vOff = Get-AndroidClipVerdict @{ x1 = 10; y1 = 10; x2 = 120; y2 = 60; scrollAncestor = $false } $shape
            $bad1 = Test-AndroidSafeCleanupPath '/system/build.prop'
            $bad2 = Test-AndroidSafeCleanupPath '/sdcard/'
            $good = Test-AndroidSafeCleanupPath '/sdcard/test_file.txt'
            return [pscustomobject]@{ ok = ($prot -and $sw.y1 -gt $sw.y2 -and $sw.x1 -eq 540 -and $vOff.kind -eq 'OFF-GLASS' -and -not $bad1 -and -not $bad2 -and $good) }
        })[-1]
        Assert-That $chk.ok 'safety guard checks failed'
    }

    Run-Case '9. boot: lease before start, own port per AVD, running AVD reused, held AVD exit 3, hung boot ends by limit' {
        $boot = { param($name, $limit) (Invoke-InSharedRs $cliRunner @($cliPath, @('boot', '-Avd', $name, '-BootTimeoutSec', $limit, '-Json')))[-1] }
        $a = & $boot 'Boot_A' 10
        $b = & $boot 'Boot_B' 10
        $again = & $boot 'Boot_A' 10
        Assert-That ($a.Exit -eq 0 -and $b.Exit -eq 0 -and $again.Exit -eq 0) "boot failed: $($a.Output) $($b.Output) $($again.Output)"
        $ja = ($a.Output | ConvertFrom-Json).data; $jb = ($b.Output | ConvertFrom-Json).data; $jr = ($again.Output | ConvertFrom-Json).data
        Assert-That ($ja.serial -ne $jb.serial -and $ja.serial -ne 'emulator-5554' -and $jb.serial -ne 'emulator-5554') 'AVDs must get different, free ports'
        Assert-That ($jr.serial -eq $ja.serial -and -not $jr.started) 'a running AVD must be returned, not started again'
        $log = @([IO.File]::ReadAllLines((Join-Path $stubStateDir 'emulator.log')))
        Assert-That ($log.Count -eq 2 -and @($log | Where-Object { $_ -match 'emulator-\d+ leases=1$' }).Count -eq 2) "lease must precede the start and -port be passed: $($log -join '; ')"

        $begin = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', $ja.serial, '-Json')))[-1]
        Assert-That ($begin.Exit -eq 0) "state-begin after boot failed: $($begin.Output)"
        $journal = Get-Content -Raw -LiteralPath ($begin.Output | ConvertFrom-Json).data.journal | ConvertFrom-Json
        Assert-That (@($journal.leaseKeysOwned) -contains 'avd:Boot_A') 'the lease boot took must belong to the state run'

        $null = Invoke-InSharedRs { $env:SZA_AGENT_ID = 'sess-holder'; [void](Invoke-DeviceLease -Verb Claim -Id 'avd:Boot_C' -Reason 'foreign-walk'); $env:SZA_AGENT_ID = 'sess-runner' }
        $c = & $boot 'Boot_C' 10
        Assert-That ($c.Exit -eq 3 -and $c.Output -match 'foreign-walk') "held AVD must exit 3: $($c.Output)"

        $h = & $boot 'Hang_D' 1
        Assert-That ($h.Exit -eq 7 -and $h.Output -match 'did not complete') "hung boot must name the limit: $($h.Output)"
        $keys = @((Invoke-InSharedRs { Get-DeviceLeases | ForEach-Object id }))
        Assert-That ($keys -contains 'avd:Boot_A' -and $keys -notcontains 'avd:Hang_D') "lease held after boot, given back after a failure: $($keys -join ', ')"
    }

    Run-Case '8. A hung adb executable ends the verb within its limit: exit 7 naming command and limit' {
        $hung = Join-Path $stubDir 'hung-adb.cmd'
        [System.IO.File]::WriteAllText($hung, "@echo off`r`nif `"%1`"==`"devices`" (`r`necho List of devices attached`r`necho emulator-5554`tdevice`r`nexit /b 0`r`n)`r`nping -n 4 127.0.0.1 >nul`r`n", $utf8)
        $env:SZA_ANDROID_ADB = $hung
        $env:SZA_ANDROID_ADB_TIMEOUT_MS = '1000'
        try {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $r = (Invoke-InSharedRs $cliRunner @($cliPath, @('props', '-DeviceId', 'emulator-5554', '-Json')))[-1]
            $sw.Stop()
            $j = $r.Output | ConvertFrom-Json
            Assert-That ($r.Exit -eq 7 -and $j.exitCode -eq 7) "expected exit 7, got $($r.Exit): $($r.Output)"
            Assert-That ($j.reason -eq 'adb -s emulator-5554 shell getprop ro.product.model timed out after 1000 ms') "reason: $($j.reason)"
            Assert-That ($sw.ElapsedMilliseconds -lt 5000) "took $($sw.ElapsedMilliseconds) ms"
        }
        finally {
            $env:SZA_ANDROID_ADB = 'function:Invoke-StubAdb'
            $env:SZA_ANDROID_ADB_TIMEOUT_MS = $null
        }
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
