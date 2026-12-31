#requires -Version 7.0
# Gives a test target's memory back and leaves physical Android targets quiet when their driver is done
# (owner orders 2026-12-23 and 2026-12-29, canon TESTING_AND_QA section 4).
#
# An emulator is shut down; a stage whose stage.json entry names a Hyper-V `vm` is saved, so its session and programs
# are there again after the next start; a physical Android device has the app under test force-stopped (never clearing
# app data), `dumpsys audio` checked for active playback or recording, and its screen turned off (`KEYCODE_SLEEP`).
# Browser profiles and physical PCs hold no memory of this PC and are left alone. The caller holds the lease while this
# runs, so no sibling can claim a target that is going down.
#
# A remote emulator (remote-emulators.json, _android-remote.ps1) is shut down on its host.
#
# Dot-source it after _device-lease.ps1 (Get-PqRoot); it defines functions only and prints nothing.
#
#   Invoke-StageVm -Vm <name> -Action <start|restart|save>
#       -> 'ok'; 'viewer' (save only: a Hyper-V window shows this machine, so it was left running); else the error text.
#   Get-DeviceRestStages                 the leaseKey/vm pairs of stage.json that have a vm; none when it cannot be read
#   Get-AndroidActiveAudioFromDump -Text <dumpsys audio text>
#       -> @{ active; players; recordings } (ignores historical Playback/Record events sections)
#   Invoke-AndroidDeviceMuteMedia -AdbPath <adb> -Serial <serial> [-TimeoutMs 5000]
#       -> @{ serial; original; current; muted; ok; detail } (stream 3 only; never touches ring/alarm)
#   Invoke-DevicePrepare -Id <lease keys> [-SkipAndroidSerials <serial[]>]
#       -> one `device-prepare:` line per online physical Android target it muted or warned on; never throws
#   Invoke-AndroidDeviceQuiet -AdbPath <adb> -Serial <serial> [-Packages <pkg[]>] [-VerifyRetries 2] [-VerifyDelayMs 250]
#       -> @{ serial; stoppedPackages; stopErrors; audioChecked; audioClear; activePlayers; activeRecordings; mediaMuted; mediaVolume; mediaOriginal; screenOff; detail; ok }
#   Invoke-DeviceRest -Id <lease keys> [-Package <pkg[]>] [-ProjectByKey <hashtable>] [-SkipAndroidSerials <serial[]>]
#       -> one line of text per target it put to rest, quieted, or could not; never throws

. (Join-Path $PSScriptRoot '_android-core.ps1')
. (Join-Path $PSScriptRoot '_android-remote.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Resolve-SzaFileDoCli')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}
if (-not (Test-Path -LiteralPath 'Function:\Read-AndroidMediaVolume')) {
    . (Join-Path $PSScriptRoot '_android-state.ps1')
}

# Hyper-V needs administrator rights, taken here; the elevated script answers through a file.
function Invoke-StageVm {
    param([Parameter(Mandatory)][string]$Vm, [Parameter(Mandatory)][ValidateSet('start', 'restart', 'save')][string]$Action)
    if ($env:SZA_STAGE_HYPERV) {
        $said = "$(& $env:SZA_STAGE_HYPERV $Vm $Action)".Trim()
        return $(if ($said) { $said } else { 'ok' })
    }
    if ($Vm -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') { return "'$Vm' is not a plain Hyper-V machine name" }
    # Unelevated looks first: no elevation when the machine is already where it should be. An elevated viewer can
    # hide its command line here, so the elevated script below checks again.
    $guests = @()
    if ($Action -eq 'save') {
        $pattern = '(^|[\s"])' + [regex]::Escape($Vm) + '([\s"]|$)'
        $viewers = @(Get-SzaFileDoProcesses -Name 'vmconnect.exe' -Details)
        if (@($viewers | Where-Object { $_.CommandLine -match $pattern }).Count -gt 0) { return 'viewer' }
        $hasHiddenViewer = (@($viewers | Where-Object { [string]::IsNullOrWhiteSpace($_.CommandLine) }).Count -gt 0)
    } else {
        $hasHiddenViewer = $false
    }
    if ($Action -ne 'restart') {
        $guests = @(Get-SzaFileDoVms -Name $Vm)
        if ($guests.Count -eq 1) {
            if ($Action -eq 'start' -and $guests[0].State -eq 'Running') { return 'ok' }
            if ($Action -eq 'save' -and $guests[0].State -in 'Off', 'Saved') { return 'ok' }
        }
    }
    # Try FileDO vm verbs first unless a hidden-cmdline vmconnect.exe needs elevated inspection on save.
    # Falls back to elevated Hyper-V when FileDO is absent, older, or returns exit 12 (e.g. switch-off).
    if (-not ($Action -eq 'save' -and $hasHiddenViewer)) {
        $fdAction = if ($Action -eq 'save') { 'save' }
            elseif ($Action -eq 'restart') { 'restart' }
            elseif ($Action -eq 'start' -and $guests.Count -eq 1 -and $guests[0].State -eq 'Paused') { 'resume' }
            else { 'start' }
        $vmRes = Invoke-SzaFileDoVmAction -Name $Vm -Action $fdAction -Force:($Action -eq 'restart')
        if ($vmRes.Handled) {
            if ($vmRes.Ok) { return 'ok' }
            return $(if ($vmRes.Message) { $vmRes.Message } else { "filedo vm $fdAction failed" })
        }
    }
    $base = Join-Path ([IO.Path]::GetTempPath()) "sza-vm-$([guid]::NewGuid().ToString('N'))"
    $quoted = "$base.txt".Replace("'", "''")
    $body = @"
`$ErrorActionPreference = 'Stop'
try {
    `$vm = Get-VM -Name '$Vm'
    `$answer = 'ok'
    if ('$Action' -eq 'save') {
        `$shown = @(Get-CimInstance Win32_Process -Filter "Name='vmconnect.exe'" | Where-Object { `$_.CommandLine -match '(^|[\s"])$([regex]::Escape($Vm))([\s"]|$)' })
        if (`$shown.Count -gt 0) { `$answer = 'viewer' }
        elseif (`$vm.State -in 'Running', 'Paused') { Save-VM -VM `$vm }
    }
    elseif ('$Action' -eq 'restart') { Restart-VM -VM `$vm -Force }
    elseif (`$vm.State -eq 'Paused') { Resume-VM -VM `$vm }
    elseif (`$vm.State -ne 'Running') { Start-VM -VM `$vm }
    Set-Content -LiteralPath '$quoted' -Value `$answer
}
catch { Set-Content -LiteralPath '$quoted' -Value "`$_" }
"@
    try {
        Set-SzaFileDoText -Path "$base.ps1" -Content $body -Replace -Bom
        Start-Process -FilePath pwsh -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile', '-File', "`"$base.ps1`""
        if (Test-SzaFileDoPath -Path "$base.txt") { return (Get-SzaFileDoText -Path "$base.txt").Trim() }
        return 'no answer'
    }
    catch { return "no administrator rights: $($_.Exception.Message)" }
    finally {
        Remove-SzaFileDoItem -Path "$base.ps1" -Permanent -NoUndo -IgnoreErrors
        Remove-SzaFileDoItem -Path "$base.txt" -Permanent -NoUndo -IgnoreErrors
    }
}

function Get-DeviceRestStages {
    $path = if ($env:SZA_STAGE_CONFIG) { $env:SZA_STAGE_CONFIG } else { Join-Path (Get-PqRoot) 'stage.json' }
    if (-not (Test-SzaFileDoPath -Path $path)) { return @() }
    try { $raw = (Get-SzaFileDoText -Path $path) | ConvertFrom-Json } catch { return @() }
    $entries = if ($raw -isnot [array] -and $raw.PSObject.Properties['stages']) { @($raw.stages) } else { @($raw) }
    return @($entries | Where-Object { $_ -and $_.PSObject.Properties['vm'] -and $_.vm -and $_.PSObject.Properties['leaseKey'] } |
            ForEach-Object { [pscustomobject]@{ Key = [string]$_.leaseKey; Vm = [string]$_.vm } })
}

function Stop-LeasedEmulator([string]$Key) {
    # A remote emulator has no local qemu-system process and may not show in the local device list.
    $remote = if ($Key -like 'avd:*') { Get-AndroidRemoteEmulator -Avd $Key.Substring(4) } else { Get-AndroidRemoteEmulator -Serial $Key }
    if ($null -ne $remote) {
        $stop = Stop-AndroidRemoteEmulator -Emulator $remote
        $what = "$Key ($($remote.serial) on $($remote.host.name))"
        if ($stop.state -eq 'stopped') { return "device-rest: $what shut down." }
        if ($stop.state -eq 'closing') { return "device-rest: $what is still closing." }
        return "device-rest: $what left running: $($stop.reason)"
    }
    # adb would start its server only to answer "nothing"; no emulator process means nothing to stop.
    if (-not $env:SZA_ANDROID_ADB -and (@(Get-SzaFileDoProcesses -Name 'qemu-system-*').Count -eq 0)) { return }
    $adb = Find-AndroidAdb
    if (-not $adb) { return "device-rest: $Key left running: adb not found." }
    $serial = @(Get-AndroidOnlineDevices -AdbPath $adb | Where-Object { $_ -match '^emulator-\d+$' } | Where-Object {
            $_ -ieq $Key -or ($Key -like 'avd:*' -and (Get-AndroidAvdName -AdbPath $adb -Serial $_) -ieq $Key.Substring(4))
        }) | Select-Object -First 1
    if (-not $serial) { return }
    $answer = Invoke-AndroidAdbBounded -AdbPath $adb -Id $serial -AdbArgs @('emu', 'kill') -TimeoutMs 10000
    if (-not $answer.Ok) { return "device-rest: $Key ($serial) did not take the shutdown command." }
    # Its lease goes only when the port and the AVD are free for the next session.
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt 20) {
        if (@(Get-AndroidOnlineDevices -AdbPath $adb) -notcontains $serial) { return "device-rest: $Key ($serial) shut down." }
        Wait-SzaFileDoDuration -Duration '500ms'
    }
    return "device-rest: $Key ($serial) is still closing."
}

function Test-AndroidPackageName {
    param([AllowEmptyString()][AllowNull()][string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    return ($Name.Trim() -cmatch '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$')
}

function Get-AndroidActiveAudioFromDump {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    $players = [Collections.Generic.List[object]]::new()
    $recordings = [Collections.Generic.List[object]]::new()
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return [pscustomobject]@{ active = $false; players = @(); recordings = @() }
    }
    $section = 'root'
    $currentRec = $null
    $recIndent = -1
    $skipRecDetails = $false
    foreach ($line in ($Text -split '\r?\n')) {
        $trimmed = $line.Trim()
        if (-not $trimmed) { continue }
        if ($line -match '^\s*PlaybackActivityMonitor\b') {
            $section = 'playback'; $currentRec = $null; $recIndent = -1; $skipRecDetails = $false; continue
        }
        if ($line -match '^\s*Record(?:ing)?ActivityMonitor\b') {
            $section = 'record'; $currentRec = $null; $recIndent = -1; $skipRecDetails = $false; continue
        }
        if ($line -match '^\s*(?:Playback\s+events|Record(?:ing)?\s+events|Events)\s*:') {
            $section = 'events'; $currentRec = $null; $recIndent = -1; $skipRecDetails = $false; continue
        }
        if ($line -match '^\s*(?:AudioFocus|MediaFocusControl|AudioDeviceBroker|AudioService|Stream volumes|Ringer mode|Device states)\b') {
            $section = 'other'; $currentRec = $null; $recIndent = -1; $skipRecDetails = $false; continue
        }
        if ($section -eq 'events' -or $section -eq 'other') { continue }

        $indent = $line.Length - $line.TrimStart().Length
        if ($section -in 'root', 'playback') {
            if ($line -match '(?i)^\s*AudioPlaybackConfiguration\b.*\bstate:started\b') {
                $piid = if ($line -match '(?i)\bpiid:(\d+)') { $Matches[1] } else { '' }
                $type = if ($line -match '(?i)\btype:(.*?)(?=\s+(?:u/pid|uid/pid|state|attr):|$)') { $Matches[1].Trim() } else { '' }
                $uid = ''; $pidVal = ''
                if ($line -match '(?i)\b(?:u/pid|uid/pid):(\d+)/(\d+)') { $uid = $Matches[1]; $pidVal = $Matches[2] }
                $pkg = if ($line -match '(?i)\b(?:pkg|package):([^\s,;]+)') { $Matches[1] } else { '' }
                $players.Add([pscustomobject]@{
                        piid    = $piid
                        type    = $type
                        uid     = $uid
                        pid     = $pidVal
                        package = $pkg
                        line    = $trimmed
                    })
                continue
            }
        }
        if ($section -in 'root', 'record') {
            if ($line -match '(?i)^(\s*)riid\s+(?<riid>\d+)\s*;\s*active\s*\?\s*(?<act>true|false)\b') {
                $recIndent = $Matches[1].Length
                if ($Matches['act'].ToLowerInvariant() -eq 'true') {
                    $currentRec = [ordered]@{
                        riid    = $Matches['riid']
                        package = ''
                        uid     = ''
                        pid     = ''
                        src     = ''
                        line    = $trimmed
                    }
                    $recordings.Add($currentRec)
                    $skipRecDetails = $false
                }
                else {
                    $currentRec = $null
                    $skipRecDetails = $true
                }
                continue
            }
            if ($null -ne $currentRec -and $indent -gt $recIndent) {
                if (-not $currentRec.package -and $line -match '(?i)\b(?:pack|package|clientPackageName)\s*:\s*([^\s,;]+)') { $currentRec.package = $Matches[1] }
                if (-not $currentRec.uid -and $line -match '(?i)\b(?:clientUid|uid)\s*:\s*(\d+)') { $currentRec.uid = $Matches[1] }
                if (-not $currentRec.pid -and $line -match '(?i)\bpid\s*:\s*(\d+)') { $currentRec.pid = $Matches[1] }
                if (-not $currentRec.src -and $line -match '(?i)\bsrc\s*:\s*([^\s,;]+)') { $currentRec.src = $Matches[1] }
                continue
            }
            if ($skipRecDetails -and $indent -gt $recIndent) { continue }
            $currentRec = $null; $recIndent = -1; $skipRecDetails = $false

            $isStandaloneRec = ($line -match '(?i)^\s*AudioRecordingConfiguration\b' -and $line -notmatch '(?i)\bactive\s*[:=?]\s*false\b') -or
                ($line -match '(?i)^\s*rec\b.*\bactive\s*[:=]\s*true\b')
            if ($isStandaloneRec) {
                $riid = if ($line -match '(?i)\briid[:=\s]+(\d+)') { $Matches[1] } else { '' }
                $pkg = if ($line -match '(?i)\b(?:pack|package|clientPackageName)\s*:\s*([^\s,;]+)') { $Matches[1] } else { '' }
                $uid = if ($line -match '(?i)\b(?:clientUid|uid)\s*:\s*(\d+)') { $Matches[1] } else { '' }
                $pidVal = if ($line -match '(?i)\bpid\s*:\s*(\d+)') { $Matches[1] } else { '' }
                $src = if ($line -match '(?i)\bsrc\s*:\s*([^\s,;]+)') { $Matches[1] } else { '' }
                $recordings.Add([ordered]@{
                        riid    = $riid
                        package = $pkg
                        uid     = $uid
                        pid     = $pidVal
                        src     = $src
                        line    = $trimmed
                    })
            }
        }
    }
    $recObjs = @($recordings | ForEach-Object { [pscustomobject]$_ })
    $playerObjs = @($players.ToArray())
    return [pscustomobject]@{
        active     = ($playerObjs.Count -gt 0 -or $recObjs.Count -gt 0)
        players    = $playerObjs
        recordings = $recObjs
    }
}

function Format-AndroidActiveAudioSummary {
    param($Audio)
    if ($null -eq $Audio -or -not $Audio.active) { return 'none' }
    $items = [Collections.Generic.List[string]]::new()
    foreach ($p in @($Audio.players)) {
        $parts = [Collections.Generic.List[string]]::new()
        if ($p.piid) { $parts.Add("piid=$($p.piid)") }
        if ($p.type) { $parts.Add($p.type) }
        if ($p.uid -or $p.pid) { $parts.Add("u/pid=$($p.uid)/$($p.pid)") }
        if ($p.package) { $parts.Add($p.package) }
        $items.Add("player(" + ($(if ($parts.Count -gt 0) { $parts -join ' ' } else { $p.line })) + ")")
    }
    foreach ($r in @($Audio.recordings)) {
        $parts = [Collections.Generic.List[string]]::new()
        if ($r.riid) { $parts.Add("riid=$($r.riid)") }
        if ($r.package) { $parts.Add($r.package) }
        if ($r.src) { $parts.Add("src=$($r.src)") }
        $items.Add("recording(" + ($(if ($parts.Count -gt 0) { $parts -join ' ' } else { $r.line })) + ")")
    }
    $shown = @($items | Select-Object -First 3)
    $extra = $items.Count - $shown.Count
    $text = $shown -join ', '
    if ($extra -gt 0) { $text += " (+$extra more)" }
    return $text
}

function Read-AndroidPackagesFromProfile {
    param([string]$ProfilePath)
    if (-not $ProfilePath -or -not (Test-SzaFileDoPath -Path $ProfilePath -PathType Leaf)) { return @() }
    try {
        $doc = (Get-SzaFileDoText -Path $ProfilePath) | ConvertFrom-Json
        $android = Get-AndroidPropSafe $doc 'android'
        if ($null -eq $android) { return @() }
        $pkg = ([string](Get-AndroidPropSafe $android 'packageId' '')).Trim()
        $dbg = ([string](Get-AndroidPropSafe $android 'debugPackageId' '')).Trim()
        if (-not $dbg -and $pkg) { $dbg = "$pkg.debug" }
        $out = [Collections.Generic.List[string]]::new()
        foreach ($cand in @($dbg, $pkg)) {
            if ((Test-AndroidPackageName $cand) -and -not $out.Contains($cand)) {
                $out.Add($cand)
            }
        }
        return @($out.ToArray())
    }
    catch { return @() }
}

function Resolve-DeviceRestAndroidPackages {
    param(
        [string[]]$ExplicitPackages = @(),
        [string]$LeaseProject = ''
    )
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $out = [Collections.Generic.List[string]]::new()
    $add = {
        param([string]$Candidate)
        $c = if ($null -ne $Candidate) { $Candidate.Trim() } else { '' }
        if ((Test-AndroidPackageName $c) -and $seen.Add($c)) {
            $out.Add($c)
        }
    }
    foreach ($raw in @($ExplicitPackages)) {
        if (-not $raw) { continue }
        foreach ($part in ($raw -split '[,;]')) { & $add $part }
    }
    $foundViaRegistry = $false
    if (-not [string]::IsNullOrWhiteSpace($LeaseProject)) {
        try {
            $regPath = if (Test-SzaFunction Get-PqPath) { Get-PqPath -Kind registry } else { Join-Path (Get-PqRoot) 'repos.json' }
            if ($regPath -and (Test-SzaFileDoPath -Path $regPath -PathType Leaf)) {
                $reg = (Get-SzaFileDoText -Path $regPath) | ConvertFrom-Json
                $repos = if ($reg.PSObject.Properties['repos']) { @($reg.repos) } else { @() }
                foreach ($repo in $repos) {
                    if ($null -eq $repo) { continue }
                    $rKey = [string](Get-AndroidPropSafe $repo 'key' '')
                    $rPath = [string](Get-AndroidPropSafe $repo 'path' '')
                    $rLeaf = if ($rPath) { Split-Path -Leaf ($rPath.TrimEnd('\', '/')) } else { '' }
                    if (($rKey -and $rKey -ieq $LeaseProject) -or ($rLeaf -and $rLeaf -ieq $LeaseProject)) {
                        $foundViaRegistry = $true
                        if ($rPath) {
                            foreach ($p in @(Read-AndroidPackagesFromProfile -ProfilePath (Join-Path $rPath '.sza-profile.json'))) {
                                & $add $p
                            }
                        }
                        break
                    }
                }
            }
        }
        catch { }
    }
    if (-not $foundViaRegistry -and (Test-SzaFunction Resolve-AndroidProjectConfig)) {
        try {
            $cfg = Resolve-AndroidProjectConfig
            $cfgLeaf = if ($cfg.repoRoot) { Split-Path -Leaf ($cfg.repoRoot.TrimEnd('\', '/')) } else { '' }
            $matchesCaller = [string]::IsNullOrWhiteSpace($LeaseProject) -or
                ($cfgLeaf -and $cfgLeaf -ieq $LeaseProject) -or
                ($cfg.projectName -and $cfg.projectName -ieq $LeaseProject)
            if ($matchesCaller) {
                foreach ($cand in @($cfg.debugPackageId, $cfg.packageId)) {
                    & $add ([string]$cand)
                }
            }
        }
        catch { }
    }
    return @($out.ToArray())
}

function Get-DeviceRestAdbOnlineContext {
    $adbPath = $null
    $onlineSerials = @()
    if ($env:SZA_ANDROID_ADB -or @(Get-SzaFileDoProcesses -Name 'adb.exe').Count -gt 0) {
        $adbPath = Find-AndroidAdb
        if ($adbPath) {
            $devRes = Invoke-AndroidAdb -AdbPath $adbPath -Arguments @('devices') -TimeoutMs 5000 -NoThrow
            if (-not $devRes.TimedOut -and $devRes.ExitCode -eq 0) {
                $onlineSerials = @(foreach ($dl in $devRes.Lines) {
                        if (-not $dl -or $dl -match '^\s*List of devices') { continue }
                        $parts = ($dl -split "`t", 2) | Where-Object { $_ }
                        if ($parts.Count -ge 2 -and $parts[1].Trim() -eq 'device') { $parts[0].Trim() }
                    })
            }
        }
    }
    return [pscustomobject]@{ adbPath = $adbPath; onlineSerials = $onlineSerials }
}

function Resolve-AndroidPhysicalSerial {
    param(
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][string]$AdbPath,
        [AllowEmptyCollection()][string[]]$OnlineSerials = @(),
        [Parameter(Mandatory)][hashtable]$HandledSerials
    )
    $serial = $null
    foreach ($s in @($OnlineSerials)) {
        if ($s -and $s -notmatch '^emulator-\d+$' -and $s -ieq $Key) { $serial = $s; break }
    }
    if (-not $serial -and $Key -notmatch '[:.]') {
        foreach ($s in @($OnlineSerials | Where-Object { $_ -and $_ -notmatch '^emulator-\d+$' })) {
            foreach ($prop in @('ro.serialno', 'ro.boot.serialno')) {
                $res = Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $s -AdbArgs @('shell', 'getprop', $prop) -TimeoutMs 3000
                $val = if ($res.Ok) { $res.Output.Trim() } else { '' }
                if ($val -and $val -ne 'unknown' -and $val -ieq $Key) { $serial = $s; break }
            }
            if ($serial) { break }
        }
    }
    if (-not $serial) { return $null }
    $hwSerial = ''
    if ($serial -match '[:.]' -or $serial -like 'adb-*') {
        foreach ($prop in @('ro.serialno', 'ro.boot.serialno')) {
            $res = Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $serial -AdbArgs @('shell', 'getprop', $prop) -TimeoutMs 3000
            $val = if ($res.Ok) { $res.Output.Trim() } else { '' }
            if ($val -and $val -ne 'unknown') { $hwSerial = $val; break }
        }
    }
    else {
        $hwSerial = $serial
    }
    if ($HandledSerials.ContainsKey($serial) -or ($hwSerial -and $HandledSerials.ContainsKey($hwSerial))) { return $null }
    $HandledSerials[$serial] = $true
    if ($hwSerial) { $HandledSerials[$hwSerial] = $true }
    return [pscustomobject]@{ serial = $serial; hwSerial = $hwSerial }
}

function Invoke-AndroidDeviceMuteMedia {
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [Parameter(Mandatory)][string]$Serial,
        [int]$TimeoutMs = 5000
    )
    $readBefore = Read-AndroidMediaVolume -AdbPath $AdbPath -Serial $Serial -TimeoutMs $TimeoutMs
    $orig = if ($readBefore.ok) { [int]$readBefore.volume } else { $null }
    if ($readBefore.ok -and $readBefore.volume -eq 0) {
        return [pscustomobject]@{
            serial   = $Serial
            original = 0
            current  = 0
            muted    = $true
            ok       = $true
            detail   = 'muted media volume (was 0, now 0)'
        }
    }
    $setRes = Set-AndroidMediaVolume -AdbPath $AdbPath -Serial $Serial -Volume 0 -TimeoutMs $TimeoutMs
    $origText = if ($null -ne $orig) { "$orig" } else { 'unknown' }
    if ($setRes.ok) {
        return [pscustomobject]@{
            serial   = $Serial
            original = $orig
            current  = 0
            muted    = $true
            ok       = $true
            detail   = "muted media volume (was $origText, now 0)"
        }
    }
    $currText = if ($null -ne $setRes.volume) { "$($setRes.volume)" } else { 'unreadable' }
    return [pscustomobject]@{
        serial   = $Serial
        original = $orig
        current  = $setRes.volume
        muted    = $false
        ok       = $false
        detail   = "could not mute media volume (current $currText)"
    }
}

function Invoke-DevicePrepare {
    param(
        [Parameter(Position = 0)][string[]]$Id,
        [string[]]$SkipAndroidSerials = @()
    )
    $preparedSerials = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($skip in @($SkipAndroidSerials | Where-Object { $_ })) { $preparedSerials[$skip] = $true }
    $adbCtx = $null

    foreach ($key in @($Id | Where-Object { $_ })) {
        try {
            if ($key -match '^(avd:|emulator-|(?:node|browser|host):)') { continue }
            if ($null -eq $adbCtx) { $adbCtx = Get-DeviceRestAdbOnlineContext }
            if (-not $adbCtx.adbPath -or $adbCtx.onlineSerials.Count -eq 0) { continue }
            $target = Resolve-AndroidPhysicalSerial -Key $key -AdbPath $adbCtx.adbPath -OnlineSerials $adbCtx.onlineSerials -HandledSerials $preparedSerials
            if ($null -eq $target) { continue }
            $m = Invoke-AndroidDeviceMuteMedia -AdbPath $adbCtx.adbPath -Serial $target.serial
            if ($m.ok) {
                $origText = if ($null -ne $m.original) { "$($m.original)" } else { 'unknown' }
                "device-prepare: $key ($($target.serial)) muted media volume (was $origText, now 0)."
            }
            else {
                "device-prepare: $key ($($target.serial)) warning: $($m.detail)."
            }
        }
        catch { "device-prepare: $key warning: $($_.Exception.Message)" }
    }
}

function Invoke-AndroidDeviceQuiet {
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [Parameter(Mandatory)][string]$Serial,
        [string[]]$Packages = @(),
        [int]$VerifyRetries = 2,
        [int]$VerifyDelayMs = 250
    )
    $stopped = [Collections.Generic.List[string]]::new()
    $stopErrors = [Collections.Generic.List[string]]::new()
    foreach ($pkg in @($Packages | Where-Object { Test-AndroidPackageName $_ } | Select-Object -Unique)) {
        $stopRes = Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $Serial -AdbArgs @('shell', 'am', 'force-stop', $pkg) -TimeoutMs 10000 -IncludeStderr
        if ($stopRes.Ok) {
            $stopped.Add($pkg)
        }
        else {
            $reason = if ($stopRes.TimedOut) { 'timeout' } elseif ($stopRes.Output) { ($stopRes.Output -replace '\s+', ' ').Trim() } else { "exit $($stopRes.ExitCode)" }
            $stopErrors.Add("${pkg}: $reason")
        }
    }

    $audioChecked = $false
    $audioClear = $false
    $audio = [pscustomobject]@{ active = $false; players = @(); recordings = @() }
    $audioErr = ''
    $maxAttempts = if ($stopped.Count -gt 0 -and $VerifyRetries -gt 0) { 1 + $VerifyRetries } else { 1 }
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        $dump = Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $Serial -AdbArgs @('shell', 'dumpsys', 'audio') -TimeoutMs 10000
        if (-not $dump.Ok) {
            $audioChecked = $false
            $audioErr = if ($dump.TimedOut) { 'dumpsys audio timeout' } else { "dumpsys audio exit $($dump.ExitCode)" }
            break
        }
        $audioChecked = $true
        $audio = Get-AndroidActiveAudioFromDump -Text $dump.Output
        if (-not $audio.active) {
            $audioClear = $true
            break
        }
        $audioClear = $false
        if ($attempt -lt $maxAttempts -and $VerifyDelayMs -gt 0) {
            Wait-SzaFileDoDuration -Duration "${VerifyDelayMs}ms"
        }
    }

    $isPhysical = ($Serial -notmatch '^emulator-\d+$')
    $mediaMuted = $true
    $mediaVolume = $null
    $mediaOriginal = $null
    $mediaDetail = ''
    if ($isPhysical) {
        $muteRes = Invoke-AndroidDeviceMuteMedia -AdbPath $AdbPath -Serial $Serial
        $mediaMuted = [bool]$muteRes.ok
        $mediaVolume = $muteRes.current
        $mediaOriginal = $muteRes.original
        if ($mediaMuted) {
            $mediaDetail = if ($null -ne $mediaOriginal -and $mediaOriginal -ne 0) {
                "media volume muted (was $mediaOriginal, now 0)"
            }
            else {
                'media volume 0'
            }
        }
        else {
            $mediaDetail = $muteRes.detail
        }
    }

    $sleepRes = Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $Serial -AdbArgs @('shell', 'input', 'keyevent', 'KEYCODE_SLEEP') -TimeoutMs 5000
    $screenOff = [bool]$sleepRes.Ok

    $parts = [Collections.Generic.List[string]]::new()
    if ($stopped.Count -gt 0) { $parts.Add("stopped $($stopped -join ', ')") }
    if ($stopErrors.Count -gt 0) { $parts.Add("stop failed: $($stopErrors -join '; ')") }
    if (-not $audioChecked) { $parts.Add("audio unchecked ($audioErr)") }
    elseif ($audioClear) { $parts.Add('audio clear') }
    else { $parts.Add("audio active: $(Format-AndroidActiveAudioSummary $audio)") }
    if ($isPhysical) { $parts.Add($mediaDetail) }
    if ($screenOff) { $parts.Add('screen off') }
    else { $parts.Add('screen sleep failed') }

    $ok = ($stopErrors.Count -eq 0 -and $audioChecked -and $audioClear -and $mediaMuted -and $screenOff)
    return [pscustomobject]@{
        serial           = $Serial
        stoppedPackages  = @($stopped.ToArray())
        stopErrors       = @($stopErrors.ToArray())
        audioChecked     = $audioChecked
        audioClear       = $audioClear
        activePlayers    = @($audio.players)
        activeRecordings = @($audio.recordings)
        mediaMuted       = $mediaMuted
        mediaVolume      = $mediaVolume
        mediaOriginal    = $mediaOriginal
        screenOff        = $screenOff
        detail           = ($parts -join '; ')
        ok               = $ok
    }
}

function Stop-LeasedAndroidDevice {
    param(
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][string]$AdbPath,
        [AllowEmptyCollection()][string[]]$OnlineSerials = @(),
        [Parameter(Mandatory)][hashtable]$QuietedSerials,
        [string[]]$ExplicitPackages = @(),
        [string]$LeaseProject = ''
    )
    $target = Resolve-AndroidPhysicalSerial -Key $Key -AdbPath $AdbPath -OnlineSerials $OnlineSerials -HandledSerials $QuietedSerials
    if ($null -eq $target) { return $null }
    $serial = $target.serial

    $packages = @(Resolve-DeviceRestAndroidPackages -ExplicitPackages $ExplicitPackages -LeaseProject $LeaseProject)
    $q = Invoke-AndroidDeviceQuiet -AdbPath $AdbPath -Serial $serial -Packages $packages
    if ($q.ok) { return "device-rest: $Key ($serial) quieted ($($q.detail))." }
    return "device-rest: $Key ($serial) left active: $($q.detail)."
}

function Invoke-DeviceRest {
    param(
        [Parameter(Position = 0)][string[]]$Id,
        [string[]]$Package = @(),
        [hashtable]$ProjectByKey = @{},
        [string[]]$SkipAndroidSerials = @()
    )
    $stages = @(Get-DeviceRestStages)
    $quietedSerials = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($skip in @($SkipAndroidSerials | Where-Object { $_ })) { $quietedSerials[$skip] = $true }
    $adbCtx = $null

    foreach ($key in @($Id | Where-Object { $_ })) {
        try {
            if ($key -match '^(avd:|emulator-\d+$)') { Stop-LeasedEmulator $key; continue }
            $matchedStage = @($stages | Where-Object { $_.Key -ieq $key })
            if ($matchedStage.Count -gt 0) {
                foreach ($stage in $matchedStage) {
                    $answer = Invoke-StageVm -Vm $stage.Vm -Action save
                    if ($answer -eq 'ok') { "device-rest: $key asleep (VM $($stage.Vm) saved)." }
                    elseif ($answer -eq 'viewer') { "device-rest: $key left running: a Hyper-V window shows VM $($stage.Vm)." }
                    else { "device-rest: $key left running: $answer" }
                }
                continue
            }
            if ($key -match '^(node|browser|host):') { continue }

            if ($null -eq $adbCtx) { $adbCtx = Get-DeviceRestAdbOnlineContext }
            if (-not $adbCtx.adbPath -or $adbCtx.onlineSerials.Count -eq 0) { continue }
            $leaseProject = ''
            if ($null -ne $ProjectByKey) {
                foreach ($pk in $ProjectByKey.Keys) {
                    if ([string]$pk -ieq $key) { $leaseProject = [string]$ProjectByKey[$pk]; break }
                }
            }
            $line = Stop-LeasedAndroidDevice -Key $key -AdbPath $adbCtx.adbPath -OnlineSerials $adbCtx.onlineSerials -QuietedSerials $quietedSerials -ExplicitPackages $Package -LeaseProject $leaseProject
            if ($line) { $line }
        }
        catch { "device-rest: $key left running: $($_.Exception.Message)" }
    }
}
