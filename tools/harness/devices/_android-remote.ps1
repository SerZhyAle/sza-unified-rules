#requires -Version 7.0
# Remote emulator host (CANONR-1512): configuration, state file, host probe, emulator start, adb tunnel and one adb
# command on the host, for android-device.ps1.
#
# Dot-source it after _android-core.ps1 and a library that defines Get-PqRoot (_device-lease.ps1 or
# portfolio/lib/paths.ps1); the remote boot also needs _android-boot.ps1. It defines functions only and prints nothing.
# Once it is loaded, Invoke-AndroidAdb and the device listing of _android-core.ps1 include the remote emulators.
#
# The host is the first `hosts` entry of <portfolio root>\stage.json (or SZA_STAGE_CONFIG) with an `emulator` object:
#   {"name":"<id>","ssh":"<alias>","leaseKey":"node:<id>",
#    "emulator":{"sdk":"D:/Android/Sdk","avdHome":"D:/Android/avd","memoryMb":1536,"cap":2,"tunnelPort":15037}}
# No such entry = the feature is off. A running remote emulator is recorded in <portfolio root>\remote-emulators.json
# with the host's ssh alias, SDK folder and tunnel port, so it is still reachable after the configuration changes.
#
# A remote script travels on the ssh stdin to Windows PowerShell on the host: no quoting, no upload, and it works
# whether the host's ssh shell is cmd or PowerShell. SZA_STAGE_SSH names a stub (.ps1 or function) in a test.

# The last state file read and the last tunnel failure of this process.
$global:SzaAndroidRemoteState = $null
$global:SzaAndroidRemoteTunnelFailure = $null

# The optional host entry: @{ Host; Reason }. Host is $null when the feature is off; Reason says why a present
# configuration cannot be used, so the caller can print one line and go on locally.
function Get-AndroidRemoteHost {
    $path = if ($env:SZA_STAGE_CONFIG) { $env:SZA_STAGE_CONFIG } else { Join-Path (Get-PqRoot) 'stage.json' }
    $off = @{ Host = $null; Reason = $null }
    if (-not (Test-SzaFileDoPath -Path $path -PathType Leaf -DotNet)) { return $off }
    try { $raw = (Get-SzaFileDoText -Path $path) | ConvertFrom-Json -ErrorAction Stop }
    catch { return @{ Host = $null; Reason = "$path is not valid JSON" } }
    if ($raw -is [array]) { return $off }
    foreach ($entry in @(Get-AndroidPropSafe $raw 'hosts' @())) {
        $node = Get-AndroidPropSafe $entry 'emulator'
        if ($null -eq $node) { continue }
        $ssh = [string](Get-AndroidPropSafe $entry 'ssh' '')
        $name = [string](Get-AndroidPropSafe $entry 'name' '')
        if (-not $name) { $name = $ssh }
        $bad = [Collections.Generic.List[string]]::new()
        if ($ssh -notmatch '^[A-Za-z0-9][A-Za-z0-9_.@-]*$') { $bad.Add('ssh') }
        $folders = @{}
        foreach ($key in 'sdk', 'avdHome') {
            $value = [string](Get-AndroidPropSafe $node $key '')
            # The value reaches a cmd line on the host: printable ASCII, no quote and no shell character.
            if ($value -notmatch '^[A-Za-z]:[\\/][ -~]*$' -or $value -match '["''`$%&|<>^;*?]') { $bad.Add($key) }
            $folders[$key] = $value.Replace('/', '\').TrimEnd('\')
        }
        $numbers = @{}
        foreach ($rule in @(@('memoryMb', 0, 0, 65536), @('cap', 1, 1, 16), @('tunnelPort', 15037, 1024, 65535))) {
            $key, $default, $min, $max = $rule
            $number = 0
            if (-not [int]::TryParse("$(Get-AndroidPropSafe $node $key $default)", [ref]$number) -or $number -lt $min -or $number -gt $max) { $bad.Add($key) }
            $numbers[$key] = $number
        }
        # 5037 is this computer's own adb server.
        if ($numbers.tunnelPort -eq 5037) { $bad.Add('tunnelPort') }
        if ($bad.Count) { return @{ Host = $null; Reason = "${path}: host '$name' has an unusable $($bad -join ', ')" } }
        return @{
            Host   = [pscustomobject]@{
                name       = $name
                ssh        = $ssh
                leaseKey   = [string](Get-AndroidPropSafe $entry 'leaseKey' '')
                sdk        = $folders.sdk
                avdHome    = $folders.avdHome
                memoryMb   = $numbers.memoryMb
                cap        = $numbers.cap
                tunnelPort = $numbers.tunnelPort
            }
            Reason = $null
        }
    }
    return $off
}

function Get-AndroidRemoteStatePath { return (Join-Path (Get-PqRoot) 'remote-emulators.json') }

# @{ host; avds = <name> -> @{ port; startedAt } }, or $null when no remote emulator is recorded.
function Get-AndroidRemoteState {
    $path = Get-AndroidRemoteStatePath
    # Asked before every adb call: one stat, and the file is read again only after it changed.
    $file = [IO.FileInfo]::new($path) # native-guard: a per-adb-call stat
    if (-not $file.Exists) { return $null }
    $stamp = "$path|$($file.LastWriteTimeUtc.Ticks)|$($file.Length)"
    $cache = $global:SzaAndroidRemoteState
    if ($null -ne $cache -and $cache.Stamp -ceq $stamp) { return $cache.State }
    try { $doc = (Get-SzaFileDoText -Path $path) | ConvertFrom-Json -AsHashtable -ErrorAction Stop }
    catch { return $null }
    if ($doc -isnot [Collections.IDictionary] -or -not $doc['host'] -or -not $doc['avds'] -or $doc['avds'].Count -eq 0) { return $null }
    $state = @{ host = [pscustomobject]$doc['host']; avds = $doc['avds'] }
    $global:SzaAndroidRemoteState = @{ Stamp = $stamp; State = $state }
    return $state
}

# The recorded remote emulator of a serial or an AVD name, or $null: it runs on this computer.
function Get-AndroidRemoteEmulator {
    param([string]$Serial = '', [string]$Avd = '')
    $state = Get-AndroidRemoteState
    if ($null -eq $state) { return $null }
    foreach ($name in $state.avds.Keys) {
        $port = [int]$state.avds[$name]['port']
        if (($Avd -and $name -ieq $Avd) -or ($Serial -and $Serial -eq "emulator-$port")) {
            return [pscustomobject]@{ avd = $name; port = $port; serial = "emulator-$port"; startedAt = $state.avds[$name]['startedAt']; host = $state.host }
        }
    }
    return $null
}

function Invoke-AndroidRemoteStateLock {
    param([Parameter(Mandatory)][scriptblock]$Body)
    $root = Get-PqRoot
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($root.ToLowerInvariant()))).Substring(0, 16)
    $mutex = [Threading.Mutex]::new($false, "Global\sza-remote-emulators-$hash")
    $held = $false
    try {
        try { $held = $mutex.WaitOne(30000) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw 'the remote emulator state stayed locked for 30 s' }
        if (-not (Test-SzaFileDoPath -Path $root -PathType Container -DotNet)) { New-SzaFileDoDirectory -Path $root -Permanent }
        & $Body
    }
    finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

# Records an emulator started on -HostConfig (port 0: placed there, not started yet). One host at a time: a record on another host is refused.
function Add-AndroidRemoteEmulator {
    param(
        [Parameter(Mandatory)]$HostConfig,
        [Parameter(Mandatory)][string]$Avd,
        [Parameter(Mandatory)][int]$Port,
        [datetime]$StartedAt = [datetime]::UtcNow
    )
    Invoke-AndroidRemoteStateLock {
        $state = Get-AndroidRemoteState
        $avds = [ordered]@{}
        if ($null -ne $state) {
            if ($state.host.name -ine $HostConfig.name) { throw "remote emulators are already recorded on '$($state.host.name)'" }
            # The new record replaces an older one of the same AVD or the same port.
            foreach ($name in $state.avds.Keys) {
                if ($name -ine $Avd -and ($Port -eq 0 -or [int]$state.avds[$name]['port'] -ne $Port)) { $avds[$name] = $state.avds[$name] }
            }
        }
        $avds[$Avd] = [ordered]@{ port = $Port; startedAt = $StartedAt.ToUniversalTime().ToString('o') }
        $doc = [ordered]@{
            schema = 1
            host   = [ordered]@{ name = [string]$HostConfig.name; ssh = [string]$HostConfig.ssh; sdk = [string]$HostConfig.sdk; tunnelPort = [int]$HostConfig.tunnelPort }
            avds   = $avds
        }
        Set-SzaFileDoTextAtomic -Path (Get-AndroidRemoteStatePath) -Content ($doc | ConvertTo-Json -Depth 4 -Compress)
    }
}

# Drops an AVD from the record and returns how many remote emulators are left; the last one removes the file.
function Remove-AndroidRemoteEmulator {
    param([Parameter(Mandatory)][string]$Avd)
    Invoke-AndroidRemoteStateLock {
        $state = Get-AndroidRemoteState
        if ($null -eq $state) { return 0 }
        $avds = [ordered]@{}
        foreach ($name in $state.avds.Keys) {
            if ($name -ine $Avd) { $avds[$name] = $state.avds[$name] }
        }
        $path = Get-AndroidRemoteStatePath
        if ($avds.Count -eq 0) { Remove-SzaFileDoItem -Path $path -Permanent -NoUndo }
        else {
            $doc = [ordered]@{ schema = 1; host = $state.host; avds = $avds }
            Set-SzaFileDoTextAtomic -Path $path -Content ($doc | ConvertTo-Json -Depth 4 -Compress)
        }
        return $avds.Count
    }
}

function Get-AndroidRemoteSsh {
    if ($env:SZA_STAGE_SSH) { return $env:SZA_STAGE_SSH }
    return 'ssh'
}

function Get-AndroidRemoteSshOptions { return @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', '-o', 'ServerAliveInterval=15') }

# Runs Windows PowerShell text on the host: @{ ExitCode; Lines; Errors; TimedOut }. Exit 255 is ssh's own failure.
function Invoke-AndroidRemoteScript {
    param(
        [Parameter(Mandatory)]$HostConfig,
        [Parameter(Mandatory)][string]$Text,
        [int]$TimeoutMs = 60000
    )
    $ssh = Get-AndroidRemoteSsh
    $launcher = 'powershell -NoProfile -NonInteractive -Command "& ([scriptblock]::Create([Console]::In.ReadToEnd()))"'
    $argv = @(Get-AndroidRemoteSshOptions) + @([string]$HostConfig.ssh, $launcher)
    $body = "[Console]::OutputEncoding = New-Object Text.UTF8Encoding(`$false)`n`$ProgressPreference = 'SilentlyContinue'`n" + $Text
    if ($ssh -like '*.ps1' -or (Test-SzaFunction $ssh)) {
        $global:LASTEXITCODE = 0
        $lines = @($body | & $ssh @argv | ForEach-Object { "$_" })
        return @{ ExitCode = [int]$global:LASTEXITCODE; Lines = $lines; Errors = @(); TimedOut = $false }
    }
    $psi = [Diagnostics.ProcessStartInfo]::new($ssh)
    foreach ($a in $argv) { $psi.ArgumentList.Add($a) }
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $utf8 = [Text.UTF8Encoding]::new($false)
    $psi.StandardInputEncoding = $utf8
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $proc = [Diagnostics.Process]::Start($psi)
    $stdout = $proc.StandardOutput.ReadToEndAsync()
    $stderr = $proc.StandardError.ReadToEndAsync()
    try {
        $proc.StandardInput.Write($body)
        $proc.StandardInput.Close()
    }
    catch [IO.IOException] { }  # ssh ended before it read the script; its exit code says why.
    if (-not $proc.WaitForExit($TimeoutMs)) {
        try { $proc.Kill() } catch { }
        return @{ ExitCode = -1; Lines = @(); Errors = @(); TimedOut = $true }
    }
    $out = if ($stdout.Wait(2000)) { $stdout.Result } else { '' }
    $err = if ($stderr.Wait(500)) { $stderr.Result } else { '' }
    return @{
        ExitCode = $proc.ExitCode
        Lines    = @($out -split '\r?\n' | Where-Object { $_ })
        Errors   = @($err -split '\r?\n' | Where-Object { $_ })
        TimedOut = $false
    }
}

function ConvertTo-AndroidRemoteLiteral([string]$Value) { return "'" + $Value.Replace("'", "''") + "'" }

# The object a remote script printed after its marker, or $null.
function Read-AndroidRemoteResult($Answer) {
    $marker = 'SZA-REMOTE-RESULT '
    $line = $Answer.Lines | Where-Object { $_.StartsWith($marker) } | Select-Object -Last 1
    if (-not $line) { return $null }
    try { return ($line.Substring($marker.Length) | ConvertFrom-Json -ErrorAction Stop) }
    catch { return $null }
}

# Why a remote script gave no result, in one line.
function Get-AndroidRemoteFailure($HostConfig, $Answer) {
    $tail = (@($Answer.Lines) + @($Answer.Errors) | Select-Object -Last 3) -join ' | '
    if ($Answer.TimedOut) { return "$($HostConfig.name) did not answer in time" }
    if ($Answer.ExitCode -eq 255) { return "$($HostConfig.name) does not answer over ssh: $tail" }
    return "$($HostConfig.name): the remote script gave no result (exit $($Answer.ExitCode)): $tail"
}

# Can -Avd run on the host now: @{ ok; code; reason }. The adb versions must be equal, or a client through the tunnel
# kills the host's server.
function Test-AndroidRemoteHost {
    param(
        [Parameter(Mandatory)]$HostConfig,
        [Parameter(Mandatory)][string]$Avd,
        [Parameter(Mandatory)][string]$AdbPath,
        [int]$TimeoutMs = 30000
    )
    $no = { param([string]$Code, [string]$Reason) @{ ok = $false; code = $Code; reason = $Reason } }
    if ($Avd -notmatch '^[A-Za-z0-9._-]{1,92}$') { return (& $no 'avd-name' "'$Avd' is not an AVD name") }
    $local = @((Invoke-AndroidAdb -AdbPath $AdbPath -Arguments @('version') -NoThrow).Lines) -match '^Version\s+\S+' | Select-Object -First 1
    if (-not $local) { return (& $no 'local-adb' 'the local adb did not tell its version') }
    $local = ($local -split '\s+')[1]
    $text = @'
$sdk = __SDK__
$adb = "$sdk\platform-tools\adb.exe"
$answer = [ordered]@{
    avd = (Test-Path -LiteralPath __INI__)
    emulator = (Test-Path -LiteralPath "$sdk\emulator\emulator.exe")
    adb = (Test-Path -LiteralPath $adb)
    version = ''
    running = @([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | ForEach-Object { $_.Port } | Where-Object { $_ -ge 5554 -and $_ -le 5682 -and $_ % 2 -eq 0 } | Sort-Object -Unique)
}
if ($answer.adb) { $answer.version = [string](& $adb version 2>$null | Where-Object { $_ -like 'Version *' } | Select-Object -First 1) }
'SZA-REMOTE-RESULT ' + (ConvertTo-Json -InputObject $answer -Compress)
'@.Replace('__SDK__', (ConvertTo-AndroidRemoteLiteral $HostConfig.sdk)).Replace('__INI__', (ConvertTo-AndroidRemoteLiteral "$($HostConfig.avdHome)\$Avd.ini"))
    $answer = Invoke-AndroidRemoteScript -HostConfig $HostConfig -Text $text -TimeoutMs $TimeoutMs
    $found = Read-AndroidRemoteResult $answer
    if ($null -eq $found) {
        $code = if ($answer.TimedOut -or $answer.ExitCode -eq 255) { 'unreachable' } else { 'probe-failed' }
        return (& $no $code (Get-AndroidRemoteFailure $HostConfig $answer))
    }
    $where = $HostConfig.name
    if ($found.PSObject.Properties['running']) { Remove-AndroidRemoteStale -HostName $where -Running @($found.running) }
    if (-not $found.avd) { return (& $no 'no-avd' "$where has no AVD '$Avd' in $($HostConfig.avdHome)") }
    if (-not $found.emulator) { return (& $no 'no-emulator' "$where has no emulator in $($HostConfig.sdk)") }
    if (-not $found.adb) { return (& $no 'no-adb' "$where has no platform-tools in $($HostConfig.sdk)") }
    $remote = ([string]$found.version -split '\s+')[-1]
    if ($remote -ne $local) { return (& $no 'adb-version' "adb versions differ: here $local, $where $remote") }
    return @{ ok = $true; code = $null; reason = $null }
}

# The command line Win32_Process.Create runs on the host.
function Get-AndroidRemoteEmulatorCommandLine {
    param(
        [Parameter(Mandatory)]$HostConfig,
        [Parameter(Mandatory)][string]$Avd,
        [Parameter(Mandatory)][ValidateRange(5554, 5682)][int]$Port,
        [string[]]$Flags = @()
    )
    $all = @('-avd', $Avd, '-port', "$Port", '-no-window', '-no-boot-anim') + @($Flags | Where-Object { $_ })
    if ($HostConfig.memoryMb -gt 0 -and '-memory' -notin $all) { $all += @('-memory', "$($HostConfig.memoryMb)") }
    foreach ($a in $all) {
        if ($a -notmatch '^[A-Za-z0-9._:=,/-]+$') { throw "emulator argument '$a' cannot go on a remote command line" }
    }
    $sdk = $HostConfig.sdk
    return "cmd /c set `"ANDROID_SDK_ROOT=$sdk`" && set `"ANDROID_AVD_HOME=$($HostConfig.avdHome)`" && `"$sdk\emulator\emulator.exe`" $($all -join ' ')"
}

# Starts the host's adb server if none listens, then the emulator, both outside the ssh session so they outlive it:
# @{ ok; reason; processId }.
function Start-AndroidRemoteEmulator {
    param(
        [Parameter(Mandatory)]$HostConfig,
        [Parameter(Mandatory)][string]$Avd,
        [Parameter(Mandatory)][int]$Port,
        [string[]]$Flags = @(),
        [int]$TimeoutMs = 60000
    )
    $emulator = Get-AndroidRemoteEmulatorCommandLine -HostConfig $HostConfig -Avd $Avd -Port $Port -Flags $Flags
    $server = "`"$($HostConfig.sdk)\platform-tools\adb.exe`" start-server"
    $text = @'
$ErrorActionPreference = 'Stop'
function Send-Result($Ok, $Reason, $ProcessId) {
    'SZA-REMOTE-RESULT ' + (ConvertTo-Json -InputObject ([ordered]@{ ok = $Ok; reason = $Reason; processId = $ProcessId }) -Compress)
    exit 0
}
function Test-Server { [bool]@([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object { $_.Port -eq 5037 }).Count }
if (-not (Test-Server)) {
    $null = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = __SERVER__ }
    for ($i = 0; $i -lt 40 -and -not (Test-Server); $i++) { Start-Sleep -Milliseconds 250 }
    if (-not (Test-Server)) { Send-Result $false 'the adb server did not start' 0 }
}
$made = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = __EMULATOR__ }
if ($made.ReturnValue -ne 0) { Send-Result $false "the emulator process was not created (code $($made.ReturnValue))" 0 }
Start-Sleep -Milliseconds 1500
if (-not (Get-Process -Id $made.ProcessId -ErrorAction SilentlyContinue)) { Send-Result $false 'the emulator process exited at once' 0 }
Send-Result $true $null $made.ProcessId
'@.Replace('__SERVER__', (ConvertTo-AndroidRemoteLiteral $server)).Replace('__EMULATOR__', (ConvertTo-AndroidRemoteLiteral $emulator))
    $answer = Invoke-AndroidRemoteScript -HostConfig $HostConfig -Text $text -TimeoutMs $TimeoutMs
    $result = Read-AndroidRemoteResult $answer
    if ($null -eq $result) { return @{ ok = $false; reason = (Get-AndroidRemoteFailure $HostConfig $answer); processId = 0 } }
    $reason = if ($result.ok) { $null } else { "$($HostConfig.name): $($result.reason)" }
    return @{ ok = [bool]$result.ok; reason = $reason; processId = [int]$result.processId }
}

function Test-AndroidRemoteTunnelPort([int]$Port) {
    return [bool]@([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object { $_.Port -eq $Port }).Count
}

function Get-AndroidRemoteTunnelArguments {
    param([Parameter(Mandatory)]$HostConfig)
    return @('-N', '-o', 'ExitOnForwardFailure=yes') + @(Get-AndroidRemoteSshOptions) +
        @('-L', "$($HostConfig.tunnelPort):127.0.0.1:5037", [string]$HostConfig.ssh)
}

# The local port that reaches the host's adb server; a port that already listens is reused:
# @{ ok; reason; port; reused; processId }. -Listening and -Launch are the seams of a test.
function Start-AndroidRemoteTunnel {
    param(
        [Parameter(Mandatory)]$HostConfig,
        [int]$TimeoutMs = 10000,
        [scriptblock]$Listening = { param([int]$Port) Test-AndroidRemoteTunnelPort $Port },
        [scriptblock]$Launch = { param([string]$Exe, [string[]]$Argv) Start-Process -FilePath $Exe -ArgumentList $Argv -WindowStyle Hidden -PassThru }
    )
    $port = [int]$HostConfig.tunnelPort
    if (& $Listening $port) { return @{ ok = $true; reason = $null; port = $port; reused = $true; processId = 0 } }
    # Hidden and not redirected, so ssh inherits no handle of the caller's output pipe and outlives this process.
    $proc = & $Launch (Get-AndroidRemoteSsh) (Get-AndroidRemoteTunnelArguments -HostConfig $HostConfig)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $ended = $null -ne $proc -and $proc.HasExited
        if (& $Listening $port) {
            $id = if ($ended -or $null -eq $proc) { 0 } else { $proc.Id }
            return @{ ok = $true; reason = $null; port = $port; reused = $ended; processId = $id }
        }
        if ($ended) { break }
        Start-Sleep -Milliseconds 100
    } while ($clock.ElapsedMilliseconds -lt $TimeoutMs)
    if ($null -ne $proc -and -not $proc.HasExited) { try { $proc.Kill() } catch { } }
    return @{ ok = $false; reason = "the adb tunnel to $($HostConfig.name) did not open on port $port"; port = $port; reused = $false; processId = 0 }
}

# One adb command on the host, for `emu` verbs, which do not cross the tunnel: the shape of Invoke-AndroidAdb.
function Invoke-AndroidRemoteAdb {
    param(
        [Parameter(Mandatory)]$HostConfig,
        [Parameter(Mandatory)][string[]]$Arguments,
        [int]$TimeoutMs = 30000
    )
    # Windows PowerShell 5.1 on the host mangles embedded double quotes; refuse what would not arrive as written.
    foreach ($a in $Arguments) {
        if ($a -notmatch '^[ -~]+$' -or $a.Contains('"')) { throw "adb argument '$a' cannot be sent to the host" }
    }
    $line = @(ConvertTo-AndroidRemoteLiteral "$($HostConfig.sdk)\platform-tools\adb.exe") + @($Arguments | ForEach-Object { ConvertTo-AndroidRemoteLiteral $_ })
    $text = "& $($line -join ' ') 2>&1 | ForEach-Object { `"`$_`" }`nexit `$LASTEXITCODE"
    $answer = Invoke-AndroidRemoteScript -HostConfig $HostConfig -Text $text -TimeoutMs $TimeoutMs
    return @{ ExitCode = $answer.ExitCode; Lines = @($answer.Lines); TimedOut = $answer.TimedOut }
}

# Global options that send a local adb client through the tunnel. `-H` with an address keeps adb from starting a server
# of its own on the tunnel's port when the tunnel is down; `-P` alone would.
function Get-AndroidRemoteAdbPrefix {
    param([Parameter(Mandatory)]$HostConfig)
    return @('-H', '127.0.0.1', '-P', "$($HostConfig.tunnelPort)")
}

# One line for a person: stderr, so the JSON answer on stdout stays whole.
function Write-AndroidRemoteNote([string]$Text) { [Console]::Error.WriteLine("android-remote: $Text") }

# The tunnel for one adb call: Start-AndroidRemoteTunnel, but a failure is told once and not tried again for 15 s, so a
# host that is down costs one connection limit and not one per call.
function Open-AndroidRemoteTunnel {
    param([Parameter(Mandatory)]$HostConfig)
    $failed = $global:SzaAndroidRemoteTunnelFailure
    $key = "$($HostConfig.ssh)|$($HostConfig.tunnelPort)"
    if ($null -ne $failed -and $failed.Key -ceq $key -and $failed.Clock.Elapsed.TotalSeconds -lt 15) { return $failed.Answer }
    try { $answer = Start-AndroidRemoteTunnel -HostConfig $HostConfig }
    catch { $answer = @{ ok = $false; reason = "the adb tunnel to $($HostConfig.name) did not start: $($_.Exception.Message)"; port = [int]$HostConfig.tunnelPort; reused = $false; processId = 0 } }
    if ($answer.ok) { $global:SzaAndroidRemoteTunnelFailure = $null }
    else {
        $global:SzaAndroidRemoteTunnelFailure = @{ Key = $key; Clock = [Diagnostics.Stopwatch]::StartNew(); Answer = $answer }
        Write-AndroidRemoteNote $answer.reason
    }
    return $answer
}

# The `<serial>TAB<state>` lines of the host's adb server; none when it cannot be asked.
function Get-AndroidRemoteDeviceLines {
    param([Parameter(Mandatory)][string]$AdbPath, [Parameter(Mandatory)]$HostConfig)
    if (-not (Open-AndroidRemoteTunnel -HostConfig $HostConfig).ok) { return @() }
    $res = Invoke-AndroidAdb -AdbPath $AdbPath -Arguments (@(Get-AndroidRemoteAdbPrefix -HostConfig $HostConfig) + 'devices') -TimeoutMs 10000 -NoThrow
    if ($res.TimedOut -or $res.ExitCode -ne 0) { return @() }
    return @($res.Lines | Where-Object { $_ -match '^\S[^\t]*\t' })
}

# Where `boot` starts an AVD: @{ Host; Reason }. Host $null = this computer; Reason is the line to print when a
# configured host is not used.
function Resolve-AndroidBootHost {
    param([Parameter(Mandatory)][string]$Avd, [Parameter(Mandatory)][string]$AdbPath, [switch]$LocalOnly)
    if ($LocalOnly -or $env:SZA_EMULATOR_HOST -ieq 'local') { return @{ Host = $null; Reason = $null } }
    $found = Get-AndroidRemoteHost
    if ($null -eq $found.Host) { return $found }
    $state = Get-AndroidRemoteState
    if ($null -ne $state -and $state.host.name -ine $found.Host.name) {
        return @{ Host = $null; Reason = "remote emulators are still recorded on $($state.host.name)" }
    }
    $probe = Test-AndroidRemoteHost -HostConfig $found.Host -Avd $Avd -AdbPath $AdbPath
    if (-not $probe.ok) { return @{ Host = $null; Reason = $probe.reason } }
    return $found
}

# Undoes Start-AndroidRemoteBoot: ends the process tree it started (0 = unknown, then by the console) and drops the record.
function Stop-AndroidRemoteBoot {
    param([Parameter(Mandatory)]$HostConfig, [Parameter(Mandatory)][string]$Avd, [Parameter(Mandatory)][int]$Port, [int]$ProcessId = 0)
    try {
        if ($ProcessId -gt 0) { $null = Invoke-AndroidRemoteScript -HostConfig $HostConfig -Text "taskkill /PID $ProcessId /T /F" -TimeoutMs 20000 }
        else { $null = Invoke-AndroidRemoteAdb -HostConfig $HostConfig -Arguments @('-s', "emulator-$Port", 'emu', 'kill') -TimeoutMs 20000 }
    }
    catch { Write-AndroidRemoteNote "$Avd may still run on $($HostConfig.name): $($_.Exception.Message)" }
    Remove-AndroidRemoteSession -HostConfig $HostConfig -Avd $Avd
}

# Drops the record of a stopped emulator; the last one takes the host's adb server and the tunnel with it. One lock for
# both, so a boot of another session records itself before or after them. -Running: the console ports the host listens
# on now, to drop stale records first.
function Remove-AndroidRemoteSession {
    param([Parameter(Mandatory)]$HostConfig, [Parameter(Mandatory)][string]$Avd, [AllowNull()][int[]]$Running = $null)
    Invoke-AndroidRemoteStateLock {
        $left = Remove-AndroidRemoteEmulator -Avd $Avd
        if ($left -gt 0) {
            if ($null -ne $Running) { Remove-AndroidRemoteStale -HostName $HostConfig.name -Running $Running }
            if ($null -ne (Get-AndroidRemoteState)) { return }
        }
        $null = Invoke-AndroidRemoteAdb -HostConfig $HostConfig -Arguments @('kill-server') -TimeoutMs 20000
        Stop-AndroidRemoteTunnel -HostConfig $HostConfig
    }
}

# Drops the records of emulators that no longer listen on the host: what an unreachable host left behind. A young record
# or one without a port is a boot in progress.
function Remove-AndroidRemoteStale {
    param([Parameter(Mandatory)][string]$HostName, [AllowEmptyCollection()][int[]]$Running = @())
    Invoke-AndroidRemoteStateLock {
        $state = Get-AndroidRemoteState
        if ($null -eq $state -or $state.host.name -ine $HostName) { return }
        $stale = @(foreach ($name in $state.avds.Keys) {
                $port = [int]$state.avds[$name]['port']
                $age = [datetime]::UtcNow - ([datetime]$state.avds[$name]['startedAt']).ToUniversalTime()
                if ($port -gt 0 -and $port -notin $Running -and $age.TotalMinutes -gt 10) { $name }
            })
        foreach ($name in $stale) { $null = Remove-AndroidRemoteEmulator -Avd $name }
    }
}

# Ends the local ssh process that forwards the tunnel port; whoever opened it, its command line names the forward.
function Stop-AndroidRemoteTunnel {
    param([Parameter(Mandatory)]$HostConfig)
    $forward = "(^|[\s`"])$([int]$HostConfig.tunnelPort):127\.0\.0\.1:5037([\s`"]|$)"
    foreach ($proc in @(Get-SzaFileDoProcesses -Name 'ssh.exe' -Details)) {
        if ($proc.CommandLine -notmatch $forward) { continue }
        try { $null = Stop-SzaFileDoProcess -ProcessId $proc.ProcessId -Name 'ssh.exe' -Force }
        catch { Write-AndroidRemoteNote "the adb tunnel process $($proc.ProcessId) was not stopped: $($_.Exception.Message)" }
    }
}

# Shuts a recorded remote emulator down and waits for its qemu-system process (the launcher emulator.exe lingers for
# minutes); the last one takes the host's adb server and the tunnel with it. Returns @{ state; reason }: 'stopped',
# 'closing' (still alive, stays recorded) or 'unreachable' (stays recorded until the host answers again).
function Stop-AndroidRemoteEmulator {
    param([Parameter(Mandatory)]$Emulator, [int]$WaitSec = 20)
    $hostConfig = $Emulator.host
    $text = @'
$adb = __ADB__
$avd = __AVD__
$port = __PORT__
$pattern = '(^|\s|")(-avd"?\s+"?|@)' + [regex]::Escape($avd) + '("|\s|$)'
$ids = @(Get-CimInstance Win32_Process -Filter "Name LIKE 'qemu-system%'" | Where-Object { $_.CommandLine -match $pattern } | ForEach-Object { [int]$_.ProcessId })
if ($ids.Count -and $port) { & $adb -s "emulator-$port" emu kill 2>$null | Out-Null }
$clock = [Diagnostics.Stopwatch]::StartNew()
while ($ids.Count -and (Get-Process -Id $ids -ErrorAction SilentlyContinue) -and $clock.Elapsed.TotalSeconds -lt __WAIT__) { Start-Sleep -Milliseconds 500 }
$alive = @(if ($ids.Count) { Get-Process -Id $ids -ErrorAction SilentlyContinue }).Count
$running = @([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | ForEach-Object { $_.Port } | Where-Object { $_ -ge 5554 -and $_ -le 5682 -and $_ % 2 -eq 0 } | Sort-Object -Unique)
'SZA-REMOTE-RESULT ' + (ConvertTo-Json -InputObject ([ordered]@{ alive = $alive; running = $running }) -Compress)
'@.Replace('__ADB__', (ConvertTo-AndroidRemoteLiteral "$($hostConfig.sdk)\platform-tools\adb.exe")).Replace('__AVD__', (ConvertTo-AndroidRemoteLiteral $Emulator.avd)).Replace('__PORT__', "$([int]$Emulator.port)").Replace('__WAIT__', "$WaitSec")
    $answer = Invoke-AndroidRemoteScript -HostConfig $hostConfig -Text $text -TimeoutMs (($WaitSec + 25) * 1000)
    $found = Read-AndroidRemoteResult $answer
    if ($null -eq $found) { return @{ state = 'unreachable'; reason = (Get-AndroidRemoteFailure $hostConfig $answer) } }
    if ([int]$found.alive -gt 0) { return @{ state = 'closing'; reason = "qemu-system still runs on $($hostConfig.name)" } }
    Remove-AndroidRemoteSession -HostConfig $hostConfig -Avd $Emulator.avd -Running @($found.running)
    return @{ state = 'stopped'; reason = $null }
}

# Starts an AVD on the host that passed the probe: @{ ok; reason; port; processId }. The record is written before the
# start, so an interrupted run leaves no emulator nobody knows of.
function Start-AndroidRemoteBoot {
    param([Parameter(Mandatory)]$HostConfig, [Parameter(Mandatory)][string]$Avd, [Parameter(Mandatory)][string]$AdbPath, [string[]]$Flags = @())
    $no = { param([string]$Reason) @{ ok = $false; reason = $Reason; port = 0; processId = 0 } }
    $tunnel = Open-AndroidRemoteTunnel -HostConfig $HostConfig
    if (-not $tunnel.ok) { return (& $no $tunnel.reason) }
    # Every emulator of the host keeps its port, a recorded one or not.
    $online = @(Get-AndroidEmulatorSerials -AdbPath $AdbPath) +
        @(Get-AndroidRemoteDeviceLines -AdbPath $AdbPath -HostConfig $HostConfig | ForEach-Object { ($_ -split "`t")[0] })
    $port = Request-AndroidEmulatorPort -Avd $Avd -OnlineSerials $online -PreferScanned
    if ($port -eq 0) { return (& $no 'no free emulator port in 5554..5682') }
    Add-AndroidRemoteEmulator -HostConfig $HostConfig -Avd $Avd -Port $port
    $start = Start-AndroidRemoteEmulator -HostConfig $HostConfig -Avd $Avd -Port $port -Flags $Flags
    if (-not $start.ok) {
        Stop-AndroidRemoteBoot -HostConfig $HostConfig -Avd $Avd -Port $port
        return (& $no $start.reason)
    }
    return @{ ok = $true; reason = $null; port = $port; processId = $start.processId }
}
