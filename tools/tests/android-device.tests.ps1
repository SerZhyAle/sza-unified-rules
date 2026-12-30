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
foreach ($k in 'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_AGENT_ID', 'SZA_PASS_LEASE', 'SZA_TICKET_SOURCE','SZA_ANDROID_ADB', 'SZA_ANDROID_EMULATOR', 'SZA_ANDROID_CLI', 'SZA_ANDROID_SKIP_START_SERVER', 'SZA_DEVICE_STATE_ROOT', 'SZA_PROTECTED_DEVICE_SERIALS', 'SZA_STUB_ADB_STATE', 'SZA_STUB_ADB_LOG', 'SZA_STUB_PNG', 'SZA_ANDROID_ADB_TIMEOUT_MS', 'FILEDO_CLI_DISABLE', 'FILEDO_CLI_EXE', 'FILEDO_CLI_FAST', 'USERPROFILE') {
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
    $env:SZA_STUB_ADB_LOG = $null
    $env:SZA_STUB_PNG = $pngPath
    $env:FILEDO_CLI_DISABLE = '1'
    $env:FILEDO_CLI_EXE = $null
    $env:SZA_AGENT_ID = 'sess-runner'
    $env:SZA_PASS_LEASE = $null
    $env:SZA_TICKET_SOURCE = $null
    # An agent's claim is under the emulator slot cap (TASK-FLOW 0.99 section 74): the suite runs as the owner's console.
    foreach ($name in @([Environment]::GetEnvironmentVariables().Keys)) {
        if ($name -match '^(?:CLAUDECODE|CLAUDE_CODE_SESSION_ID|CODEX_(?!HOME$)|ANTIGRAVITY_|COPILOT_|MUSE_PLUGIN_ROOT|GEMINI_CLI|SZA_AGENT_RUNTIME)') {
            [Environment]::SetEnvironmentVariable($name, $null)
        }
    }
    $env:SZA_AGENT_HOST_WALK = '0'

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
    if ($env:SZA_STUB_ADB_LOG) {
        [IO.File]::AppendAllText($env:SZA_STUB_ADB_LOG, ($argsList -join ' ') + "`n")
    }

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
        dumpPollCount = '0'; remoteFiles = '/sdcard/preexisting.jpg'; audioDump = ''; failRestoreSetting = 'false'; mediaVolume = '7'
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
            if ($st['failRestoreSetting'] -eq 'true') {
                Write-Output 'Error: settings write refused by stub'
                $global:LASTEXITCODE = 1
                return
            }
            switch ($Matches[2]) {
                'font_scale' { $st['fontScale'] = $Matches[3] }
                'accelerometer_rotation' { $st['autoRot'] = $Matches[3] }
                'user_rotation' { $st['userRot'] = $Matches[3] }
                'system_locales' { $st['sysLocales'] = $Matches[3] }
            }
            & $save; return
        }
        if ($cmd -eq 'dumpsys audio') {
            if ($st['audioDump']) {
                foreach ($l in ($st['audioDump'] -split '\|')) { Write-Output $l }
            }
            return
        }
        if ($cmd -like 'am force-stop *' -or $cmd -eq 'input keyevent KEYCODE_SLEEP' -or $cmd -like 'pm clear *') {
            return
        }
        if ($cmd -eq 'cmd uimode night') { Write-Output ("Night mode: " + $st['nightMode']); return }
        if ($cmd -match '^cmd uimode night (\S+)') { $st['nightMode'] = $Matches[1]; & $save; return }
        if ($cmd -eq 'cmd media_session volume --stream 3 --get') {
            Write-Output '[v] will control stream=3 (STREAM_MUSIC)'
            Write-Output ("[v] volume is " + $st['mediaVolume'] + ' in range [0..15]')
            return
        }
        if ($cmd -match '^cmd media_session volume --stream 3 --set (\d+)$') {
            $st['mediaVolume'] = $Matches[1]; & $save
            Write-Output ("[v] will set volume to " + $Matches[1])
            return
        }
        if ($cmd -match '^cmd locale get-app-locales (\S+)') { Write-Output ("Locales for $($Matches[1]) for user 0 are [" + $st['appLocale'] + ']'); return }
        if ($cmd -match '^cmd locale set-app-locales \S+ --locales\s*(.*)$') { $st['appLocale'] = $Matches[1].Trim(); & $save; return }
        if ($cmd -eq 'input tap 300 250') {
            $st['screenMode'] = 'settings_transition'; $st['dumpPollCount'] = '0'
            $st['logLines'] = $st['logLines'] + '|12-13 10:00:01.050  1234  1234 E AppTag  : settings warning after tap'
            & $save; return
        }
        if ($cmd -like 'input text *') {
            $st['lastInputText'] = $cmd.Substring('input text '.Length)
            & $save; return
        }
        if ($cmd -match "^stat -c '%F\|%s' '([^']+)'") {
            $p = $Matches[1] -replace '/+', '/'
            $files = @($st['remoteFiles'] -split ';' | Where-Object { $_ })
            Write-Output $(if ($files -contains $p) { 'regular file|16' } else { 'stat: No such file or directory' })
            return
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

    Run-Case '10. Plain type and text single-quote input text against shell splitting' {
        $link = 'app://v1?host=1.2.3.4&lan=5.6.7.8&port=8080;echo'
        $rText = (Invoke-InSharedRs $cliRunner @($cliPath, @('text', '-DeviceId', 'PHONESER1', '-Text', $link, '-Json')))[-1]
        Assert-That ($rText.Exit -eq 0) "text failed: $($rText.Output)"
        $afterText = Read-DevKv 'PHONESER1'
        Assert-That ($afterText['lastInputText'] -ceq "'$link'") "expected single-quoted URI, got $($afterText['lastInputText'])"

        $mixed = "it's a&b;c test"
        $rType = (Invoke-InSharedRs $cliRunner @($cliPath, @('type', '-DeviceId', 'PHONESER1', '-Text', $mixed, '-NoWait', '-Json')))[-1]
        Assert-That ($rType.Exit -eq 0) "type failed: $($rType.Output)"
        $afterType = Read-DevKv 'PHONESER1'
        Assert-That ($afterType['lastInputText'] -ceq "'it'\''s%sa&b;c%stest'") "expected escaped single-quoted text, got $($afterType['lastInputText'])"
    }

    Run-Case '11. Robot boot wait floor and emulator wait events (resource.wait, resource.acquire, waitedSec)' {
        $marker = Join-Path $scratch 'wait-marker/device-wait.json'
        $r = (Invoke-InSharedRs {
            param($markerPath, $pRoot)
            $floor0 = Resolve-AndroidBootWaitSec -IsRobot $true -WaitSecPassed $true -WaitSec 0
            $floor10 = Resolve-AndroidBootWaitSec -IsRobot $true -WaitSecPassed $true -WaitSec 10
            $floor30 = Resolve-AndroidBootWaitSec -IsRobot $true -WaitSecPassed $true -WaitSec 30
            $keep900 = Resolve-AndroidBootWaitSec -IsRobot $true -WaitSecPassed $true -WaitSec 900
            $defRobot = Resolve-AndroidBootWaitSec -IsRobot $true -WaitSecPassed $false -WaitSec 0
            $nonRobot0 = Resolve-AndroidBootWaitSec -IsRobot $false -WaitSecPassed $false -WaitSec 0
            $nonRobot15 = Resolve-AndroidBootWaitSec -IsRobot $false -WaitSecPassed $true -WaitSec 15

            $events = [Collections.Generic.List[object]]::new()
            $calls = 0
            $sink = { param($ev, $d) $events.Add([pscustomobject]@{ ev = $ev; resource = $d.resource; held = $d.held; cap = $d.cap; waited = $d.waited }) }
            $claimWaitThenOk = {
                $script:calls++
                if ($script:calls -le 2) {
                    return [pscustomobject]@{ Exit = 3; Outcome = 'emulator-slot'; Text = 'full'; Data = [pscustomobject]@{ heldCount = 1; cap = 1 } }
                }
                return [pscustomobject]@{ Exit = 0; Outcome = 'claimed'; Text = 'ok'; Data = [pscustomobject]@{ outcome = 'claimed' } }
            }
            $script:calls = 0
            $resOk = Wait-AndroidEmulatorSlot -AvdKey 'avd:Wait_A' -WaitSec 10 -IsRobot $true -PassTicket 'T1' -RepoKey 'demo' -PassId 'R1.1' -Claim $claimWaitThenOk -Sleep { param($ms) } -GetHeldCount { 1 } -EventSink $sink
            $evNames = @($events | ForEach-Object ev)
            $acq = @($events | Where-Object ev -eq 'resource.acquire')

            $env:SZA_PORTFOLIO_ROOT = $pRoot
            $script:calls = 0
            $resLog = Wait-AndroidEmulatorSlot -AvdKey 'avd:Wait_L' -WaitSec 10 -IsRobot $true -PassTicket 'T2' -RepoKey 'demo' -PassId 'R2.1' -Claim $claimWaitThenOk -Sleep { param($ms) } -GetHeldCount { 1 }
            $logFiles = @(Get-ChildItem -LiteralPath (Join-Path $pRoot 'log') -Filter 'events-*.cli-*.jsonl' -ErrorAction SilentlyContinue)
            $logLines = @()
            if ($logFiles.Count -gt 0) { $logLines = @(Get-Content -LiteralPath $logFiles[0].FullName | Where-Object { $_ }) }

            $alwaysFull = { [pscustomobject]@{ Exit = 3; Outcome = 'emulator-slot'; Text = 'full'; Data = [pscustomobject]@{ heldCount = 2; cap = 2 } } }
            $timeoutEvents = [Collections.Generic.List[object]]::new()
            $timeoutSink = { param($ev, $d) $timeoutEvents.Add($ev) }
            $resTo = Wait-AndroidEmulatorSlot -AvdKey 'avd:Wait_T' -WaitSec 0 -IsRobot $true -PassTicket 'T3' -RepoKey 'demo' -PassId 'R3.1' -WaitMarkerPath $markerPath -Claim $alwaysFull -Sleep { param($ms) } -EventSink $timeoutSink
            $markerJson = Get-Content -Raw -LiteralPath $markerPath | ConvertFrom-Json

            return [pscustomobject]@{
                floors = @($floor0, $floor10, $floor30, $keep900, $defRobot, $nonRobot0, $nonRobot15)
                okExit = $resOk.Lease.Exit; waited = $resOk.Waited; evNames = $evNames; acqHasWaited = ($acq.Count -eq 1 -and $null -ne $acq[0].waited)
                logCount = $logLines.Count; logHasWait = (@($logLines | Where-Object { $_ -match '"ev":"resource\.wait"' -and $_ -match '"resource":"emulator"' }).Count -ge 1)
                logHasAcq = (@($logLines | Where-Object { $_ -match '"ev":"resource\.acquire"' -and $_ -match '"waited":' }).Count -ge 1)
                timedOut = $resTo.TimedOut; timeoutEvCount = $timeoutEvents.Count
                markerOk = ($markerJson.id -ceq 'T3' -and $markerJson.repo -ceq 'demo' -and $markerJson.held -eq 2 -and $markerJson.cap -eq 2 -and $null -ne $markerJson.waitedSec)
            }
        } @($marker, $portfolioRoot))[-1]

        Assert-That (($r.floors -join ',') -ceq '600,600,600,900,600,0,15') "wait floor mismatch: $($r.floors -join ',')"
        Assert-That ($r.okExit -eq 0 -and $r.waited -and ($r.evNames -join ',') -ceq 'resource.wait,resource.acquire' -and $r.acqHasWaited) "wait->acquire events mismatch: $($r.evNames -join ',')"
        Assert-That ($r.logCount -ge 2 -and $r.logHasWait -and $r.logHasAcq) "cli pq event log missing emulator wait/acquire rows: count=$($r.logCount)"
        Assert-That ($r.timedOut -and $r.timeoutEvCount -eq 1 -and $r.markerOk) "timeout marker/event mismatch: timedOut=$($r.timedOut) ev=$($r.timeoutEvCount) marker=$($r.markerOk)"
    }

    Run-Case '12. FileDO-backed pull, push, log, and install skip adb transfers and preserve JSON and state tracking' {
        $fdLog = Join-Path $stubStateDir 'filedo-calls.log'
        $adbLog = Join-Path $stubStateDir 'adb-fd-calls.log'
        $localPush = Join-Path $stubDir 'push-src.txt'
        $localPull = Join-Path $stubDir 'pull-dst.txt'
        $dummyApk = Join-Path $stubDir 'app-debug.apk'
        [IO.File]::WriteAllText($localPush, 'hello-filedo', $utf8)
        [IO.File]::WriteAllText($dummyApk, 'apk-bytes', $utf8)
        if (Test-Path -LiteralPath $fdLog) { Remove-Item -LiteralPath $fdLog -Force }
        if (Test-Path -LiteralPath $adbLog) { Remove-Item -LiteralPath $adbLog -Force }
        if (Test-Path -LiteralPath $localPull) { Remove-Item -LiteralPath $localPull -Force }

        Write-DevKv 'PHONESER1' @{
            characteristics = 'default'; model = 'Pixel_Real'; release = '15'; sdk = '35'; hwSerial = 'PHONESER1'
            avdName = 'Pixel_9_API35'; packages = 'com.example.app.debug'; versionName = '1.2.3'
            density = '420'; overrideDensity = ''; size = '1080x2340'; overrideSize = ''
            fontScale = '1.0'; autoRot = '0'; userRot = '0'; sysLocales = 'en-US'; nightMode = 'no'; appLocale = ''
            secureWindow = 'false'; imeVisible = 'false'; idleRefusal = 'false'; screenMode = 'home'
            dumpPollCount = '0'; remoteFiles = '/sdcard/preexisting.jpg'; logLines = ''
        }

        $savedDisable = $env:FILEDO_CLI_DISABLE
        $savedExe = $env:FILEDO_CLI_EXE
        $savedFast = $env:FILEDO_CLI_FAST
        $savedAdbLog = $env:SZA_STUB_ADB_LOG
        try {
            $env:FILEDO_CLI_DISABLE = $null
            $env:FILEDO_CLI_EXE = 'stub-filedo'
            $env:FILEDO_CLI_FAST = '0'
            $env:SZA_STUB_ADB_LOG = $adbLog

            $null = Invoke-InSharedRs {
                param($logPath, $pullTarget)
                Reset-SzaFileDoCliCache
                $global:SzaTestOrigResolve = (Get-Item 'Function:\Resolve-SzaFileDoCli').ScriptBlock
                $global:SzaTestOrigOp = (Get-Item 'Function:\Test-SzaFileDoCliOperation').ScriptBlock
                $global:SzaTestOrigJson = (Get-Item 'Function:\Invoke-SzaFileDoJson').ScriptBlock
                $ops = [Collections.Generic.HashSet[string]]::new([string[]]@('copy', 'android log', 'android packages'), [StringComparer]::OrdinalIgnoreCase)
                $global:SzaTestFdLog = $logPath
                $global:SzaTestFdPull = $pullTarget
                $global:SzaTestFdOps = $ops
                function global:Resolve-SzaFileDoCli { @{ Exe = 'stub-filedo'; Ops = $global:SzaTestFdOps; NoHistOps = $global:SzaTestFdOps; Options = @{} } }
                function global:Test-SzaFileDoCliOperation { param([string]$Name) $global:SzaTestFdOps.Contains($Name) }
                function global:Invoke-SzaFileDoJson {
                    param([string]$Operation, [string[]]$Arguments, [int[]]$AllowExitCodes = @(0), [string]$Step = '', [switch]$NoStat, [switch]$SkipNoHist, $Prior = $null)
                    [IO.File]::AppendAllText($global:SzaTestFdLog, "$Operation|$($Arguments -join ' ')`n")
                    if ($Operation -eq 'copy' -and $Arguments.Count -ge 5 -and $Arguments[4] -eq $global:SzaTestFdPull) {
                        [IO.File]::WriteAllText($global:SzaTestFdPull, 'pulled-by-filedo')
                        $j = @{ schemaVersion = 1; status = 'done'; exitCode = 0; data = @{ files = @(@{ status = 'copied' }) } } | ConvertTo-Json -Depth 5
                        return [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 0; Json = ($j | ConvertFrom-Json); Raw = $j }
                    }
                    if ($Operation -eq 'android log') {
                        $lines = @('12-13 10:00:05.000  1234  1234 I AppTag  : hello from filedo', '12-13 10:00:06.000  1234  1234 E AppTag  : filedo error')
                        $j = @{ schemaVersion = 1; status = 'done'; exitCode = 0; data = @{ lines = $lines; timedOut = $false } } | ConvertTo-Json -Depth 5
                        return [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 0; Json = ($j | ConvertFrom-Json); Raw = $j }
                    }
                    $j = @{ schemaVersion = 1; status = 'done'; exitCode = 0; data = @{ installed = $true } } | ConvertTo-Json -Depth 5
                    return [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 0; Json = ($j | ConvertFrom-Json); Raw = $j }
                }
            } @($fdLog, $localPull)

            $rBegin = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'PHONESER1', '-Json')))[-1]
            Assert-That ($rBegin.Exit -eq 0) "state-begin failed: $($rBegin.Output)"
            $rPull = (Invoke-InSharedRs $cliRunner @($cliPath, @('pull', '-DeviceId', 'PHONESER1', '-Remote', '/sdcard/preexisting.jpg', '-Local', $localPull, '-Json')))[-1]
            $rPush = (Invoke-InSharedRs $cliRunner @($cliPath, @('push', '-DeviceId', 'PHONESER1', '-Local', $localPush, '-Remote', '/sdcard/new_filedo.txt', '-Json')))[-1]
            $rLog = (Invoke-InSharedRs $cliRunner @($cliPath, @('log', '-DeviceId', 'PHONESER1', '-Tail', '50', '-Json')))[-1]
            $rInst = (Invoke-InSharedRs $cliRunner @($cliPath, @('install', '-DeviceId', 'PHONESER1', '-Apk', $dummyApk, '-Json')))[-1]

            Assert-That ($rPull.Exit -eq 0 -and ($rPull.Output | ConvertFrom-Json).data.size -eq 16 -and (Get-Content -Raw -LiteralPath $localPull) -eq 'pulled-by-filedo') "filedo pull failed: $($rPull.Output)"
            $jPush = $rPush.Output | ConvertFrom-Json
            Assert-That ($rPush.Exit -eq 0 -and $jPush.data.trackedForCleanup -eq $true) "filedo push failed/tracking lost: $($rPush.Output)"
            $jLog = $rLog.Output | ConvertFrom-Json
            Assert-That ($rLog.Exit -eq 0 -and $jLog.data.matched -eq 2 -and $jLog.data.errorCount -eq 1) "filedo log failed: $($rLog.Output)"
            Assert-That ($rInst.Exit -eq 0 -and ($rInst.Output | ConvertFrom-Json).data.apk -eq $dummyApk) "filedo install failed: $($rInst.Output)"

            $fdCalls = @([IO.File]::ReadAllLines($fdLog))
            Assert-That (@($fdCalls | Where-Object { $_ -like 'copy|copy --host adb:PHONESER1 /sdcard/preexisting.jpg * replace' }).Count -eq 1) "missing filedo pull call: $($fdCalls -join '; ')"
            Assert-That (@($fdCalls | Where-Object { $_ -like 'copy|copy --host adb:PHONESER1 * /sdcard/new_filedo.txt replace' }).Count -eq 1) "missing filedo push call: $($fdCalls -join '; ')"
            Assert-That (@($fdCalls | Where-Object { $_ -like 'android log|android log --host adb:PHONESER1 --limit 50 --timeout 15s' }).Count -eq 1) "missing filedo log call: $($fdCalls -join '; ')"
            Assert-That (@($fdCalls | Where-Object { $_ -like 'android packages|android packages --host adb:PHONESER1 --install *' }).Count -eq 1) "missing filedo install call: $($fdCalls -join '; ')"

            $adbCalls = @([IO.File]::ReadAllLines($adbLog))
            $badAdb = @($adbCalls | Where-Object { $_ -match '^(-s \S+ )?(pull|push|install)\b' })
            Assert-That ($badAdb.Count -eq 0) "expected no adb pull/push/install when FileDO succeeded, got: $($badAdb -join '; ')"
        }
        finally {
            $null = Invoke-InSharedRs {
                if ($global:SzaTestOrigResolve) {
                    Set-Item 'Function:\Resolve-SzaFileDoCli' -Value $global:SzaTestOrigResolve
                    Set-Item 'Function:\Test-SzaFileDoCliOperation' -Value $global:SzaTestOrigOp
                    Set-Item 'Function:\Invoke-SzaFileDoJson' -Value $global:SzaTestOrigJson
                    $global:SzaTestOrigResolve = $null; $global:SzaTestOrigOp = $null; $global:SzaTestOrigJson = $null
                }
                [void](Invoke-DeviceLease -Verb Release -Id 'PHONESER1')
                Reset-SzaFileDoCliCache
            }
            $env:FILEDO_CLI_DISABLE = $savedDisable
            $env:FILEDO_CLI_EXE = $savedExe
            $env:FILEDO_CLI_FAST = $savedFast
            $env:SZA_STUB_ADB_LOG = $savedAdbLog
        }
    }

    Run-Case '13. adb fallbacks emit one-line stderr reason without breaking JSON, and push/install fail closed on read-only/unknown' {
        $adbLog = Join-Path $stubStateDir 'adb-fb-calls.log'
        $localPush = Join-Path $stubDir 'fb-push.txt'
        $localPull = Join-Path $stubDir 'fb-pull.txt'
        $dummyApk = Join-Path $stubDir 'fb-app.apk'
        [IO.File]::WriteAllText($localPush, 'hello-fb', $utf8)
        [IO.File]::WriteAllText($dummyApk, 'apk-bytes', $utf8)
        if (Test-Path -LiteralPath $adbLog) { Remove-Item -LiteralPath $adbLog -Force }

        $stderrRunner = {
            param($ScriptPath, $ArgList)
            $sw = [IO.StringWriter]::new()
            $oldErr = [Console]::Error
            [Console]::SetError($sw)
            try {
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
                return [pscustomobject]@{ Exit = $LASTEXITCODE; Output = ($out -join "`n"); Stderr = $sw.ToString() }
            }
            finally { [Console]::SetError($oldErr) }
        }

        $savedDisable = $env:FILEDO_CLI_DISABLE
        $savedExe = $env:FILEDO_CLI_EXE
        $savedFast = $env:FILEDO_CLI_FAST
        $savedAdbLog = $env:SZA_STUB_ADB_LOG
        try {
            $env:SZA_STUB_ADB_LOG = $adbLog
            $env:FILEDO_CLI_DISABLE = '1'
            $env:FILEDO_CLI_FAST = '0'
            $rDisPull = (Invoke-InSharedRs $stderrRunner @($cliPath, @('pull', '-DeviceId', 'PHONESER1', '-Remote', '/sdcard/preexisting.jpg', '-Local', $localPull, '-Json')))[-1]
            $rDisPush = (Invoke-InSharedRs $stderrRunner @($cliPath, @('push', '-DeviceId', 'PHONESER1', '-Local', $localPush, '-Remote', '/sdcard/fb.txt', '-Json')))[-1]
            $rDisLog = (Invoke-InSharedRs $stderrRunner @($cliPath, @('log', '-DeviceId', 'PHONESER1', '-Tail', '20', '-Json')))[-1]
            $rDisInst = (Invoke-InSharedRs $stderrRunner @($cliPath, @('install', '-DeviceId', 'PHONESER1', '-Apk', $dummyApk, '-Json')))[-1]
            foreach ($pair in @(@('pull', $rDisPull), @('push', $rDisPush), @('log', $rDisLog), @('install', $rDisInst))) {
                $res = $pair[1]
                $null = $res.Output | ConvertFrom-Json
                Assert-That ($res.Exit -eq 0 -and $res.Stderr -match 'not running: FILEDO_CLI_DISABLE=1') "disabled $($pair[0]) mismatch: exit=$($res.Exit) err=$($res.Stderr)"
            }

            $env:FILEDO_CLI_DISABLE = $null
            $env:FILEDO_CLI_EXE = 'stub-filedo'
            $null = Invoke-InSharedRs {
                Reset-SzaFileDoCliCache
                $global:SzaTestOrigResolve = (Get-Item 'Function:\Resolve-SzaFileDoCli').ScriptBlock
                $global:SzaTestOrigOp = (Get-Item 'Function:\Test-SzaFileDoCliOperation').ScriptBlock
                $global:SzaTestOrigJson = (Get-Item 'Function:\Invoke-SzaFileDoJson').ScriptBlock
                $ops = [Collections.Generic.HashSet[string]]::new([string[]]@('copy', 'android log', 'android packages'), [StringComparer]::OrdinalIgnoreCase)
                $global:SzaTestFdOps2 = $ops
                $global:SzaTestFdMode = 'normal'
                function global:Resolve-SzaFileDoCli {
                    if ($global:SzaTestFdMode -eq 'missing') { return $null }
                    @{ Exe = 'stub-filedo'; Ops = $global:SzaTestFdOps2; NoHistOps = $global:SzaTestFdOps2; Options = @{} }
                }
                function global:Test-SzaFileDoCliOperation { param([string]$Name) $global:SzaTestFdOps2.Contains($Name) }
                function global:Invoke-SzaFileDoJson {
                    param([string]$Operation, [string[]]$Arguments, [int[]]$AllowExitCodes = @(0), [string]$Step = '', [switch]$NoStat, [switch]$SkipNoHist, $Prior = $null)
                    if ($Operation -eq 'android packages' -and $global:SzaTestFdMode -eq 'install-drop') {
                        $j = @{ status = 'unknown'; exitCode = 15; reason = 'connection-lost'; message = 'connection lost; did not retry' } | ConvertTo-Json -Depth 5
                        return [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 15; Json = ($j | ConvertFrom-Json); Raw = $j }
                    }
                    if ($Operation -eq 'android packages') {
                        $j = @{ status = 'failed'; exitCode = 1; reason = 'version-downgrade'; message = 'downgrade refused'; data = @{ errorCode = 'INSTALL_FAILED_VERSION_DOWNGRADE' } } | ConvertTo-Json -Depth 5
                        return [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 1; Json = ($j | ConvertFrom-Json); Raw = $j }
                    }
                    if ($Operation -eq 'android log') {
                        $j = @{ status = 'done'; exitCode = 0; data = @{ lines = @(); timedOut = $true } } | ConvertTo-Json -Depth 5
                        return [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 0; Json = ($j | ConvertFrom-Json); Raw = $j }
                    }
                    if ($Operation -eq 'copy' -and $Arguments -contains '/sdcard/ro.txt') {
                        $j = @{ status = 'not-proven'; exitCode = 10; reason = 'read-only'; message = 'folder is read-only' } | ConvertTo-Json -Depth 5
                        return [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 10; Json = ($j | ConvertFrom-Json); Raw = $j }
                    }
                    if ($Operation -eq 'copy' -and $Arguments -contains '/sdcard/drop.txt') {
                        $j = @{ status = 'unknown'; exitCode = 15; reason = 'connection-lost'; message = 'connection lost; did not retry' } | ConvertTo-Json -Depth 5
                        return [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 15; Json = ($j | ConvertFrom-Json); Raw = $j }
                    }
                    throw "unexpected FileDO call: $Operation $($Arguments -join ' ')"
                }
            }

            $rDown = (Invoke-InSharedRs $stderrRunner @($cliPath, @('install', '-DeviceId', 'PHONESER1', '-Apk', $dummyApk, '-Json')))[-1]
            Assert-That ($rDown.Exit -eq 0 -and $rDown.Stderr -match 'no matching command:.*downgrade') "downgrade fallback failed: exit=$($rDown.Exit) err=$($rDown.Stderr)"
            $rTmp = (Invoke-InSharedRs $stderrRunner @($cliPath, @('push', '-DeviceId', 'PHONESER1', '-Local', $localPush, '-Remote', '/data/local/tmp/x.txt', '-Json')))[-1]
            Assert-That ($rTmp.Exit -eq 0 -and $rTmp.Stderr -match 'refused:.*shared storage') "non-shared-storage push fallback failed: exit=$($rTmp.Exit) err=$($rTmp.Stderr)"
            $rBigTail = (Invoke-InSharedRs $stderrRunner @($cliPath, @('log', '-DeviceId', 'PHONESER1', '-Tail', '5001', '-Json')))[-1]
            Assert-That ($rBigTail.Exit -eq 0 -and $rBigTail.Stderr -match 'no matching command:.*5001') "tail>5000 log fallback failed: exit=$($rBigTail.Exit) err=$($rBigTail.Stderr)"
            $rLogTo = (Invoke-InSharedRs $stderrRunner @($cliPath, @('log', '-DeviceId', 'PHONESER1', '-Tail', '20', '-Json')))[-1]
            Assert-That ($rLogTo.Exit -eq 0 -and $rLogTo.Stderr -match 'refused:') "timed-out log fallback failed: exit=$($rLogTo.Exit) err=$($rLogTo.Stderr)"
            $rRo = (Invoke-InSharedRs $stderrRunner @($cliPath, @('push', '-DeviceId', 'PHONESER1', '-Local', $localPush, '-Remote', '/sdcard/ro.txt', '-Json')))[-1]
            Assert-That ($rRo.Exit -eq 7 -and $rRo.Output -match 'read-only') "read-only push must fail closed with exit 7: exit=$($rRo.Exit) out=$($rRo.Output)"
            $rDrop = (Invoke-InSharedRs $stderrRunner @($cliPath, @('push', '-DeviceId', 'PHONESER1', '-Local', $localPush, '-Remote', '/sdcard/drop.txt', '-Json')))[-1]
            Assert-That ($rDrop.Exit -eq 7 -and $rDrop.Output -match 'unknown') "unknown drop push must fail closed with exit 7: exit=$($rDrop.Exit) out=$($rDrop.Output)"

            $null = Invoke-InSharedRs { $global:SzaTestFdMode = 'install-drop' }
            $rInstDrop = (Invoke-InSharedRs $stderrRunner @($cliPath, @('install', '-DeviceId', 'PHONESER1', '-Apk', $dummyApk, '-Json')))[-1]
            Assert-That ($rInstDrop.Exit -eq 7 -and $rInstDrop.Output -match 'unknown') "unknown drop install must fail closed with exit 7: exit=$($rInstDrop.Exit) out=$($rInstDrop.Output)"

            $null = Invoke-InSharedRs { $global:SzaTestFdMode = 'missing' }
            $rMissing = (Invoke-InSharedRs $stderrRunner @($cliPath, @('pull', '-DeviceId', 'PHONESER1', '-Remote', '/sdcard/preexisting.jpg', '-Local', $localPull, '-Json')))[-1]
            Assert-That ($rMissing.Exit -eq 0 -and $rMissing.Stderr -match 'not running:') "missing filedo pull fallback failed: exit=$($rMissing.Exit) err=$($rMissing.Stderr)"

            $null = Invoke-InSharedRs { $global:SzaTestFdMode = 'normal'; $global:SzaTestFdOps2 = [Collections.Generic.HashSet[string]]::new([string[]]@('copy'), [StringComparer]::OrdinalIgnoreCase) }
            $rOld = (Invoke-InSharedRs $stderrRunner @($cliPath, @('pull', '-DeviceId', 'PHONESER1', '-Remote', '/sdcard/preexisting.jpg', '-Local', $localPull, '-Json')))[-1]
            Assert-That ($rOld.Exit -eq 0 -and $rOld.Stderr -match 'no matching command:.*Android --host') "older filedo pull fallback failed: exit=$($rOld.Exit) err=$($rOld.Stderr)"

            $adbCalls = @([IO.File]::ReadAllLines($adbLog))
            Assert-That (@($adbCalls | Where-Object { $_ -like '* /sdcard/ro.txt' -or $_ -like '* /sdcard/drop.txt' }).Count -eq 0) "read-only or unknown-drop push must never retry via adb: $($adbCalls -join '; ')"
            Assert-That (@($adbCalls | Where-Object { $_ -like '*install -r -d*' }).Count -eq 2) "expected 2 adb install fallbacks (disabled + downgrade), got: $($adbCalls -join '; ')"
        }
        finally {
            $null = Invoke-InSharedRs {
                if ($global:SzaTestOrigResolve) {
                    Set-Item 'Function:\Resolve-SzaFileDoCli' -Value $global:SzaTestOrigResolve
                    Set-Item 'Function:\Test-SzaFileDoCliOperation' -Value $global:SzaTestOrigOp
                    Set-Item 'Function:\Invoke-SzaFileDoJson' -Value $global:SzaTestOrigJson
                    $global:SzaTestOrigResolve = $null; $global:SzaTestOrigOp = $null; $global:SzaTestOrigJson = $null
                }
                [void](Invoke-DeviceLease -Verb Release -Id 'PHONESER1')
                Reset-SzaFileDoCliCache
            }
            $env:FILEDO_CLI_DISABLE = $savedDisable
            $env:FILEDO_CLI_EXE = $savedExe
            $env:FILEDO_CLI_FAST = $savedFast
            $env:SZA_STUB_ADB_LOG = $savedAdbLog
        }
    }

    Run-Case '14. state-check quiets app audio and sleeps screen on pass and failure paths while -NoRestore stays read-only' {
        $adbLog = Join-Path $stubStateDir 'adb-quiet-calls.log'
        $savedAdbLog = $env:SZA_STUB_ADB_LOG
        $resetPhone = {
            param($audioDump, $failRestore, $fontScale)
            Write-DevKv 'PHONESER1' @{
                characteristics = 'default'; model = 'Pixel_Real'; release = '15'; sdk = '35'; hwSerial = 'PHONESER1'
                avdName = 'Pixel_9_API35'; packages = 'com.example.app.debug'; versionName = '1.2.3'
                density = '420'; overrideDensity = ''; size = '1080x2340'; overrideSize = ''
                fontScale = $fontScale; autoRot = '0'; userRot = '0'; sysLocales = 'en-US'; nightMode = 'no'; appLocale = ''
                secureWindow = 'false'; imeVisible = 'false'; idleRefusal = 'false'; screenMode = 'home'
                dumpPollCount = '0'; remoteFiles = '/sdcard/preexisting.jpg'; audioDump = $audioDump
                failRestoreSetting = $failRestore; logLines = ''
            }
        }
        try {
            $env:SZA_STUB_ADB_LOG = $adbLog

            # Success path: force-stop, dumpsys audio clear, KEYCODE_SLEEP, zero pm clear.
            & $resetPhone "PlaybackActivityMonitor:|  AudioPlaybackConfiguration piid:1 type:android.media.AudioTrack state:stopped" 'false' '1.0'
            if (Test-Path -LiteralPath $adbLog) { Remove-Item -LiteralPath $adbLog -Force }
            $rBegin = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'PHONESER1', '-Json')))[-1]
            Assert-That ($rBegin.Exit -eq 0) "state-begin failed: $($rBegin.Output)"
            $rCheck = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-check', '-DeviceId', 'PHONESER1', '-Json')))[-1]
            Assert-That ($rCheck.Exit -eq 0) "state-check pass failed: $($rCheck.Output)"
            $jCheck = $rCheck.Output | ConvertFrom-Json
            Assert-That ($jCheck.data.quiet.ok -and $jCheck.data.quiet.audioClear -and $jCheck.data.quiet.screenOff) "quiet payload mismatch: $($rCheck.Output)"
            $calls = @([IO.File]::ReadAllLines($adbLog))
            Assert-That (@($calls | Where-Object { $_ -like '*am force-stop com.example.app.debug*' }).Count -eq 1) 'must force-stop app on state-check'
            Assert-That (@($calls | Where-Object { $_ -like '*dumpsys audio*' }).Count -eq 1) 'must verify dumpsys audio on state-check'
            Assert-That (@($calls | Where-Object { $_ -like '*input keyevent KEYCODE_SLEEP*' }).Count -eq 1) 'must send KEYCODE_SLEEP on state-check'
            Assert-That (@($calls | Where-Object { $_ -like '*pm clear*' -or $_ -like '*uninstall*' }).Count -eq 0) 'must never clear data'

            # Active audio player remaining -> exit 13, still sleeps screen and releases lease.
            & $resetPhone "PlaybackActivityMonitor:|  AudioPlaybackConfiguration piid:19 type:android.media.AudioTrack u/pid:10111/2222 state:started pkg:com.example.app.debug" 'false' '1.0'
            $null = Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'PHONESER1', '-Json'))
            if (Test-Path -LiteralPath $adbLog) { Remove-Item -LiteralPath $adbLog -Force }
            $rAudio = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-check', '-DeviceId', 'PHONESER1', '-Json')))[-1]
            Assert-That ($rAudio.Exit -eq 13 -and $rAudio.Output -match 'quiet verification failed') "active player must exit 13: $($rAudio.Exit) $($rAudio.Output)"
            $calls = @([IO.File]::ReadAllLines($adbLog))
            Assert-That (@($calls | Where-Object { $_ -like '*input keyevent KEYCODE_SLEEP*' }).Count -eq 1) 'must sleep screen even when player stays active'
            $leasesLeft = (Invoke-InSharedRs { @(Get-DeviceLeases | Where-Object { $_.id -eq 'PHONESER1' }).Count })[-1]
            Assert-That ($leasesLeft -eq 0) 'lease must be released after active-audio exit 13'

            # Active recording remaining -> exit 13, still sleeps screen and releases lease.
            & $resetPhone "RecordActivityMonitor:|  riid 7; active ? true|    pack:com.example.app.debug src:MIC" 'false' '1.0'
            $null = Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'PHONESER1', '-Json'))
            if (Test-Path -LiteralPath $adbLog) { Remove-Item -LiteralPath $adbLog -Force }
            $rRec = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-check', '-DeviceId', 'PHONESER1', '-Json')))[-1]
            Assert-That ($rRec.Exit -eq 13 -and $rRec.Output -match 'quiet verification failed') "active recording must exit 13: $($rRec.Exit) $($rRec.Output)"
            $calls = @([IO.File]::ReadAllLines($adbLog))
            Assert-That (@($calls | Where-Object { $_ -like '*input keyevent KEYCODE_SLEEP*' }).Count -eq 1) 'must sleep screen even when recording stays active'
            $leasesLeft = (Invoke-InSharedRs { @(Get-DeviceLeases | Where-Object { $_.id -eq 'PHONESER1' }).Count })[-1]
            Assert-That ($leasesLeft -eq 0) 'lease must be released after active-recording exit 13'

            # Failure path: mid-restore adb error (exit 7) still quiets app, checks audio, sleeps screen, releases lease.
            & $resetPhone '' 'false' '1.0'
            $null = Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'PHONESER1', '-Json'))
            & $resetPhone '' 'true' '1.4'
            if (Test-Path -LiteralPath $adbLog) { Remove-Item -LiteralPath $adbLog -Force }
            $rFail = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-check', '-DeviceId', 'PHONESER1', '-Json')))[-1]
            Assert-That ($rFail.Exit -eq 7) "expected exit 7 on mid-restore failure, got $($rFail.Exit): $($rFail.Output)"
            $calls = @([IO.File]::ReadAllLines($adbLog))
            Assert-That (@($calls | Where-Object { $_ -like '*am force-stop com.example.app.debug*' }).Count -eq 1) 'failure path must still force-stop'
            Assert-That (@($calls | Where-Object { $_ -like '*dumpsys audio*' }).Count -eq 1) 'failure path must still check audio'
            Assert-That (@($calls | Where-Object { $_ -like '*input keyevent KEYCODE_SLEEP*' }).Count -eq 1) 'failure path must still sleep screen'
            Assert-That (@($calls | Where-Object { $_ -like '*pm clear*' }).Count -eq 0) 'failure path must never clear data'
            $leasesLeft = (Invoke-InSharedRs { @(Get-DeviceLeases | Where-Object { $_.id -eq 'PHONESER1' }).Count })[-1]
            Assert-That ($leasesLeft -eq 0) 'failure path must release run-owned lease'

            # -NoRestore stays strictly read-only: no force-stop and no KEYCODE_SLEEP.
            & $resetPhone '' 'false' '1.0'
            $null = Invoke-InSharedRs $cliRunner @($cliPath, @('state-begin', '-DeviceId', 'PHONESER1', '-Json'))
            if (Test-Path -LiteralPath $adbLog) { Remove-Item -LiteralPath $adbLog -Force }
            $rRo = (Invoke-InSharedRs $cliRunner @($cliPath, @('state-check', '-DeviceId', 'PHONESER1', '-NoRestore', '-Json')))[-1]
            Assert-That ($rRo.Exit -eq 0) "-NoRestore failed: $($rRo.Output)"
            $calls = @([IO.File]::ReadAllLines($adbLog))
            Assert-That (@($calls | Where-Object { $_ -like '*force-stop*' -or $_ -like '*KEYCODE_SLEEP*' }).Count -eq 0) '-NoRestore must stay read-only'
            $null = Invoke-InSharedRs { [void](Invoke-DeviceLease -Verb Release -Id 'PHONESER1') }
        }
        finally {
            $env:SZA_STUB_ADB_LOG = $savedAdbLog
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
