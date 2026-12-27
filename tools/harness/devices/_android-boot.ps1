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
    $res = Invoke-AndroidAdb -AdbPath $AdbPath -Arguments @('devices')
    if ($res.ExitCode -ne 0) { throw "adb devices returned exit $($res.ExitCode)" }
    return @($res.Lines | ForEach-Object { if ($_ -match '^(emulator-\d+)\t') { $Matches[1] } })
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
function Request-AndroidEmulatorPort {
    param([Parameter(Mandatory)][string]$Avd, [string[]]$OnlineSerials = @())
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
        if ($map.ContainsKey($Avd) -and (& $free ([int]$map[$Avd]))) { return [int]$map[$Avd] }
        $taken = @($map.Keys | Where-Object { $_ -ine $Avd } | ForEach-Object { [int]$map[$_] })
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

# Starts the emulator detached and returns its process ($null for a test function). No stream is redirected, so the
# emulator inherits no handle of the caller's output pipe.
function Start-AndroidEmulator {
    param([Parameter(Mandatory)][string]$EmulatorPath, [Parameter(Mandatory)][string]$Avd, [Parameter(Mandatory)][int]$Port)
    $emuArgs = @('-avd', $Avd, '-port', "$Port", '-no-window', '-no-boot-anim')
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
