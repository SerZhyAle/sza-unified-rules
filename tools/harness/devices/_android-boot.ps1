#requires -Version 7.0
# Emulator start helpers for the `boot` verb of android-device.ps1.
#
# Dot-source it after _android-core.ps1 and _device-lease.ps1 (Get-PqRoot); it defines functions only and prints nothing.
#
# Every AVD keeps one console port of its own in <portfolio root>\emulator-ports.json (machine-wide, outside every
# repository and outside the lease folder). The map is read and written under a named mutex, and a port written for one
# AVD is never given to another, so two boots at once cannot pick the same one.

function Find-AndroidEmulator {
    param([string]$AdbPath = '')
    $override = $env:SZA_ANDROID_EMULATOR
    if (-not [string]::IsNullOrWhiteSpace($override)) {
        if ($override.StartsWith('function:', [System.StringComparison]::OrdinalIgnoreCase)) {
            $fnName = $override.Substring(9)
            if (Test-SzaFunction $fnName) { return $fnName }
            return $null
        }
        if (Test-SzaFileDoPath -Path $override -PathType Leaf) { return $override }
        return $null
    }
    $roots = @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT)
    if ($AdbPath -and -not (Test-SzaFunction $AdbPath)) { $roots += Split-Path (Split-Path $AdbPath -Parent) -Parent }
    if ($env:LOCALAPPDATA) { $roots += Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
    foreach ($root in @($roots | Where-Object { $_ })) {
        $candidate = Join-Path $root 'emulator\emulator.exe'
        if (Test-SzaFileDoPath -Path $candidate -PathType Leaf) { return $candidate }
    }
    return $null
}

# Every emulator serial adb knows, `offline` (still booting) included.
function Get-AndroidEmulatorSerials {
    param([Parameter(Mandatory)][string]$AdbPath)
    return @(Get-AndroidDeviceLines -AdbPath $AdbPath | ForEach-Object { if ($_ -match '^(emulator-\d+)\t') { $Matches[1] } })
}

# The serial that runs this AVD, or $null. A console that does not answer yet is not a match.
function Find-AndroidAvdSerial {
    param([Parameter(Mandatory)][string]$AdbPath, [Parameter(Mandatory)][string]$Avd)
    foreach ($serial in (Get-AndroidEmulatorSerials -AdbPath $AdbPath)) {
        try { if ((Get-AndroidAvdName -AdbPath $AdbPath -Serial $serial) -ieq $Avd) { return $serial } }
        catch [System.TimeoutException] { }
    }
    return $null
}

# The AVD's own console port: the recorded one while it is free, else the first port that no AVD has recorded and
# nothing listens on. The answer is recorded before the lock is given back. Returns 0 when no port is left.
# -PreferScanned (a remote emulator): a port of 5554..5584, the ones an adb server finds again after its restart, if
# need be swapped with an AVD that neither runs nor is leased; a boot holds the lease of its AVD before it asks here.
function Request-AndroidEmulatorPort {
    param([Parameter(Mandatory)][string]$Avd, [string[]]$OnlineSerials = @(), [switch]$PreferScanned)
    $root = Get-PqRoot
    $path = Join-Path $root 'emulator-ports.json'
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($root.ToLowerInvariant()))).Substring(0, 16)
    $mutex = [Threading.Mutex]::new($false, "Global\sza-emulator-ports-$hash")
    $held = $false
    try {
        try { $held = $mutex.WaitOne(30000) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw 'the emulator port map stayed locked for 30 s' }
        if (-not (Test-SzaFileDoPath -Path $root -PathType Container -DotNet)) { New-SzaFileDoDirectory -Path $root -Permanent }
        $map = @{}
        if (Test-SzaFileDoPath -Path $path -PathType Leaf -DotNet) {
            $map = (Get-SzaFileDoText -Path $path) | ConvertFrom-Json -AsHashtable
        }
        $listening = @([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | ForEach-Object Port)
        $free = {
            param([int]$Port)
            "emulator-$Port" -notin $OnlineSerials -and $Port -notin $listening -and ($Port + 1) -notin $listening
        }
        $own = if ($map.ContainsKey($Avd)) { [int]$map[$Avd] } else { 0 }
        $ownFree = $own -ne 0 -and (& $free $own)
        if ($ownFree -and (-not $PreferScanned -or $own -le 5584)) { return $own }
        $taken = @($map.Keys | Where-Object { $_ -ine $Avd } | ForEach-Object { [int]$map[$_] })
        if ($PreferScanned -and -not @(for ($p = 5554; $p -le 5584; $p += 2) { if ($p -notin $taken -and (& $free $p)) { $p } }).Count) {
            $leased = @(Get-DeviceLeases | Where-Object { $_.liveness -ne 'foreign-stale' } | ForEach-Object { [string]$_.id })
            $idle = @($map.Keys | Where-Object { $_ -ine $Avd -and [int]$map[$_] -le 5584 -and "avd:$_" -notin $leased -and (& $free ([int]$map[$_])) } |
                    Sort-Object { [int]$map[$_] } -Descending) | Select-Object -First 1
            if ($idle) {
                $port = [int]$map[$idle]
                if ($own) { $map[$idle] = $own } else { $map.Remove($idle) }
                $map[$Avd] = $port
                Set-SzaFileDoTextAtomic -Path $path -Content ($map | ConvertTo-Json -Compress)
                return $port
            }
            if ($ownFree) { return $own }
        }
        for ($port = 5554; $port -le 5682; $port += 2) {
            if ($port -in $taken -or -not (& $free $port)) { continue }
            $map[$Avd] = $port
            Set-SzaFileDoTextAtomic -Path $path -Content ($map | ConvertTo-Json -Compress)
            return $port
        }
        return 0
    }
    finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

# The optional emulator flags of the `boot` verb, so a run that needs them does not start the emulator by hand.
function Get-AndroidEmulatorBootFlags {
    param([switch]$ReadOnly, [switch]$NoAudio, [switch]$NoSnapshot, [switch]$NoSnapshotSave, [int]$MemoryMb = 0)
    $flags = @()
    if ($ReadOnly) { $flags += '-read-only' }
    if ($NoAudio) { $flags += '-no-audio' }
    if ($NoSnapshot) { $flags += '-no-snapshot' }
    if ($NoSnapshotSave) { $flags += '-no-snapshot-save' }
    if ($MemoryMb -gt 0) { $flags += @('-memory', "$MemoryMb") }
    return $flags
}

# Starts the emulator detached and returns its process ($null for a test function). No stream is redirected, so the
# emulator inherits no handle of the caller's output pipe.
function Start-AndroidEmulator {
    param(
        [Parameter(Mandatory)][string]$EmulatorPath,
        [Parameter(Mandatory)][string]$Avd,
        [Parameter(Mandatory)][int]$Port,
        [string[]]$Flags = @()
    )
    $emuArgs = @('-avd', $Avd, '-port', "$Port", '-no-window', '-no-boot-anim') + @($Flags | Where-Object { $_ })
    if (Test-SzaFunction $EmulatorPath) {
        & $EmulatorPath @emuArgs | Out-Null
        return $null
    }
    return Start-Process -FilePath $EmulatorPath -ArgumentList $emuArgs -WindowStyle Hidden -PassThru
}

# Waits for sys.boot_completed. -Process is the emulator this run started; its exit ends the wait at once.
function Wait-AndroidBootCompleted {
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [Parameter(Mandatory)][string]$Serial,
        [Parameter(Mandatory)][int]$TimeoutSec,
        $Process = $null
    )
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $left = [Math]::Max(500, [Math]::Min(10000, $TimeoutSec * 1000 - [int]$clock.ElapsedMilliseconds))
        $res = Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $Serial -AdbArgs @('shell', 'getprop', 'sys.boot_completed') -TimeoutMs $left
        if ($res.Ok -and $res.Output.Trim() -eq '1') { return @{ ok = $true; reason = $null } }
        if ($null -ne $Process -and $Process.HasExited) {
            return @{ ok = $false; reason = "the emulator process exited (code $($Process.ExitCode)) before boot completed" }
        }
        Start-Sleep -Milliseconds 500
    } while ($clock.Elapsed.TotalSeconds -lt $TimeoutSec)
    return @{ ok = $false; reason = "boot did not complete on $Serial within $TimeoutSec s" }
}

# Effective wait limit for the `boot` verb: robot passes enforce a floor (600 s) so a short agent-supplied -WaitSec
# cannot abort the wait early; values above the floor are kept. Non-robot callers keep their passed value or 0.
function Resolve-AndroidBootWaitSec {
    param(
        [bool]$IsRobot,
        [bool]$WaitSecPassed,
        [int]$WaitSec = 0,
        [int]$FloorSec = 600
    )
    if ($IsRobot) {
        $requested = if ($WaitSecPassed) { [Math]::Max(0, $WaitSec) } else { $FloorSec }
        return [Math]::Max($FloorSec, $requested)
    }
    if ($WaitSecPassed) { return [Math]::Max(0, $WaitSec) }
    return 0
}

function Get-AndroidEmulatorHeldCount {
    try {
        return @(Get-DeviceLeases | Where-Object { $_.liveness -ne 'foreign-stale' -and (Test-DeviceEmulatorLeaseKey ([string]$_.id)) }).Count
    }
    catch { return $null }
}

# Claims the emulator slot, waiting up to -WaitSec when the robot slot cap is full.
# In robot passes, emits fail-open `resource.wait` (deduplicated per held/cap change) and, when a slot is obtained
# after waiting, `resource.acquire` with `waited` seconds via writer `cli` (EVENTS.md section 28). On timeout, writes
# the `device-wait.json` marker carrying waitedSec, held, and cap.
function Wait-AndroidEmulatorSlot {
    param(
        [Parameter(Mandatory)][string]$AvdKey,
        [Parameter(Mandatory)][int]$WaitSec,
        [bool]$IsRobot = $false,
        [string]$PassTicket = '',
        [string]$RepoKey = '',
        [string]$PassId = '',
        [string]$WaitMarkerPath = '',
        [scriptblock]$Claim = { Invoke-DeviceLease -Verb Claim -Id $AvdKey -Reason 'android-device boot' },
        [scriptblock]$Sleep = { param([int]$Ms) Start-Sleep -Milliseconds $Ms },
        [scriptblock]$GetHeldCount = { Get-AndroidEmulatorHeldCount },
        [scriptblock]$EventSink = $null
    )
    $waitClock = [Diagnostics.Stopwatch]::StartNew()
    $pollMs = if ($WaitSec -le 10) { 200 } else { 2000 }
    $runId = if ($PassId -match '^(?<run>.+)\.\d+$') { $Matches['run'] } else { $null }
    $logLoaded = $false
    $logHandle = $null
    $waited = $false
    $lastWaitKey = ''
    $lastHeld = 0
    $lastCap = 1

    try {
        while ($true) {
            $leaseAnswer = & $Claim
            if ($leaseAnswer.Exit -eq 0) {
                $waitedSec = [Math]::Round($waitClock.Elapsed.TotalSeconds, 1)
                if ($waited) {
                    $heldNow = $null
                    try { $heldNow = & $GetHeldCount } catch { $heldNow = $null }
                    if ($null -eq $heldNow) { $heldNow = $lastHeld + 1 }
                    $payload = [ordered]@{
                        resource = 'emulator'
                        verify   = 'emulator'
                        held     = [int]$heldNow
                        cap      = [int]$lastCap
                        waited   = $waitedSec
                    }
                    if ($null -ne $EventSink) {
                        try { & $EventSink 'resource.acquire' $payload } catch { }
                    }
                    elseif ($IsRobot) {
                        try {
                            if (-not $logLoaded) {
                                $eventsLib = Join-Path $PSScriptRoot '..\portfolio\lib\events.ps1'
                                if ([IO.File]::Exists($eventsLib)) { . $eventsLib; $logLoaded = $true }
                            }
                            if ($logLoaded -and $null -eq $logHandle) { $logHandle = Open-PqLog -Writer cli -Run $runId }
                            if ($null -ne $logHandle) {
                                $null = Write-PqEvent -Log $logHandle -Ev 'resource.acquire' -Run $runId -Repo $RepoKey -Id $PassTicket -Pass $PassId -D $payload
                            }
                        }
                        catch { }
                    }
                }
                return @{ Lease = $leaseAnswer; Waited = $waited; WaitedSec = $waitedSec; TimedOut = $false }
            }
            # Waiting cannot free an emulator this session holds itself.
            $ownHold = $null -ne $leaseAnswer.Data -and $leaseAnswer.Data.PSObject.Properties['ownHolds'] -and @($leaseAnswer.Data.ownHolds).Count -gt 0
            if ($leaseAnswer.Exit -ne 3 -or $leaseAnswer.Outcome -cne 'emulator-slot' -or $ownHold) {
                return @{ Lease = $leaseAnswer; Waited = $waited; WaitedSec = [Math]::Round($waitClock.Elapsed.TotalSeconds, 1); TimedOut = $false }
            }
            $held = if ($null -ne $leaseAnswer.Data -and $null -ne $leaseAnswer.Data.heldCount) { [int]$leaseAnswer.Data.heldCount } else { 0 }
            $cap = if ($null -ne $leaseAnswer.Data -and $null -ne $leaseAnswer.Data.cap) { [int]$leaseAnswer.Data.cap } else { 1 }
            $waited = $true
            $lastHeld = $held
            $lastCap = $cap
            $waitKey = "$held/$cap"
            if ($waitKey -cne $lastWaitKey) {
                $lastWaitKey = $waitKey
                $payload = [ordered]@{
                    resource = 'emulator'
                    verify   = 'emulator'
                    held     = $held
                    cap      = $cap
                    waited   = [Math]::Round($waitClock.Elapsed.TotalSeconds, 1)
                }
                if ($null -ne $EventSink) {
                    try { & $EventSink 'resource.wait' $payload } catch { }
                }
                elseif ($IsRobot) {
                    try {
                        if (-not $logLoaded) {
                            $eventsLib = Join-Path $PSScriptRoot '..\portfolio\lib\events.ps1'
                            if ([IO.File]::Exists($eventsLib)) { . $eventsLib; $logLoaded = $true }
                        }
                        if ($logLoaded -and $null -eq $logHandle) { $logHandle = Open-PqLog -Writer cli -Run $runId }
                        if ($null -ne $logHandle) {
                            $null = Write-PqEvent -Log $logHandle -Ev 'resource.wait' -Run $runId -Repo $RepoKey -Id $PassTicket -Pass $PassId -D $payload
                        }
                    }
                    catch { }
                }
            }
            $remainingMs = ($WaitSec * 1000) - [int]$waitClock.ElapsedMilliseconds
            if ($remainingMs -le 0) {
                $waitedSec = [Math]::Round($waitClock.Elapsed.TotalSeconds, 1)
                if ($IsRobot -and $PassTicket -and $WaitMarkerPath) {
                    $waitDir = Split-Path -Parent $WaitMarkerPath
                    if ($waitDir) { $null = [IO.Directory]::CreateDirectory($waitDir) }
                    $waitBody = [ordered]@{
                        id        = $PassTicket
                        repo      = $RepoKey
                        waitedSec = $waitedSec
                        held      = $held
                        cap       = $cap
                    } | ConvertTo-Json -Compress
                    [IO.File]::WriteAllText($WaitMarkerPath, $waitBody)
                }
                return @{ Lease = $leaseAnswer; Waited = $waited; WaitedSec = $waitedSec; TimedOut = $true }
            }
            & $Sleep ([Math]::Min($pollMs, $remainingMs))
        }
    }
    finally {
        if ($null -ne $logHandle) {
            try { Close-PqLog -Log $logHandle } catch { }
        }
    }
}
