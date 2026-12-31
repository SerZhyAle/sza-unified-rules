#requires -Version 7.0
<#
.SYNOPSIS
    Cases for the `boot` placement and the adb routing of a remote emulator host (android-device.ps1, _android-remote.ps1).
.DESCRIPTION
    No network, no ssh, no adb, no emulator: a stub adb keeps two servers (this computer's, and the host's behind `-H -P`),
    a stub ssh answers the probe and starts emulators on the second one, and a real listener stands for the open tunnel.
    The portfolio root is a scratch folder.
    Cases: 1 without the configuration boot is local and says so; 2 boot on the host: answer, record, lease, a second boot
    returns the same emulator; 3 routing per serial, `emu` over ssh, the AVD name from the state file; 4 one listing of both
    servers; 5 FileDO and the android CLI are skipped for a remote serial; 6 the tunnel is reopened, a failure is told once;
    7 fallback to this computer with one line, forced local without a probe; 8 a remote boot that does not complete is undone;
    9 the port of a remote emulator; 10 a stale record does not capture a local emulator.
#>
[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$cli = Join-Path $harness 'devices\android-device.ps1'
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('android-remote-boot-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $scratch 'portfolio'
$project = Join-Path $scratch 'proj'
foreach ($folder in $portfolio, $project) { $null = [IO.Directory]::CreateDirectory($folder) }
$config = Join-Path $portfolio 'stage.json'
$portMap = Join-Path $portfolio 'emulator-ports.json'
$stateFile = Join-Path $portfolio 'remote-emulators.json'
$utf8 = [Text.UTF8Encoding]::new($false)
[IO.File]::WriteAllText((Join-Path $project '.sza-profile.json'), '{"version":"1","projectName":"Sample","android":{"packageId":"com.example.app"}}', $utf8)

$names = 'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_STAGE_CONFIG', 'SZA_STAGE_SSH', 'SZA_ANDROID_ADB', 'SZA_ANDROID_EMULATOR',
    'SZA_ANDROID_CLI', 'SZA_ANDROID_SKIP_START_SERVER', 'SZA_EMULATOR_HOST', 'SZA_AGENT_ID', 'SZA_PASS_LEASE', 'SZA_TICKET_SOURCE', 'SZA_AGENT_HOST_WALK',
    'SZA_DEVICE_HOLDER', 'ANDROID_ADB_SERVER_PORT', 'FILEDO_CLI_DISABLE', 'FILEDO_CLI_STATS_LOG'
# The suite runs as the owner's console: an agent's claim is under the emulator slot cap.
$names += @([Environment]::GetEnvironmentVariables().Keys | Where-Object {
        $_ -match '^(?:CLAUDECODE|CLAUDE_CODE_SESSION_ID|CODEX_(?!HOME$)|ANTIGRAVITY_|COPILOT_|MUSE_PLUGIN_ROOT|GEMINI_CLI|SZA_AGENT_RUNTIME)' })
$saved = @{}
foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }

# --- the two adb servers, the host behind ssh, and the local emulator
$global:Fake = @{ Local = [ordered]@{}; Remote = [ordered]@{}; Hang = @(); Adb = [Collections.Generic.List[string]]::new(); Ssh = [Collections.Generic.List[string]]::new(); Started = [Collections.Generic.List[string]]::new(); HasAvd = $true; StartOk = $true; SshDown = $false }
function global:Invoke-StubAdb {
    $a = @($args)
    $global:Fake.Adb.Add($a -join ' ')
    $global:LASTEXITCODE = 0
    $server = $global:Fake.Local
    if ($a[0] -eq '-H') { $server = $global:Fake.Remote; $a = @($a | Select-Object -Skip 4) }
    if ($a[0] -eq 'version') { return 'Android Debug Bridge version 1.0.41', 'Version 37.0.1-1' }
    if ($a[0] -eq 'devices') { return @('List of devices attached') + @($server.Keys | ForEach-Object { "$_`tdevice" }) }
    if ($a[0] -ne '-s' -or -not $server.Contains($a[1])) { $global:LASTEXITCODE = 1; return "error: device '$($a[1])' not found" }
    $avd = $server[$a[1]]
    switch (($a | Select-Object -Skip 2) -join ' ') {
        'emu avd name' { return $avd, 'OK' }
        'shell getprop sys.boot_completed' { return $(if ($avd -in $global:Fake.Hang) { '0' } else { '1' }) }
        default { return '' }
    }
}
function global:Invoke-StubSsh {
    $text = @($input) -join "`n"
    $global:Fake.Ssh.Add($text)
    $global:LASTEXITCODE = 0
    if ($global:Fake.SshDown) { $global:LASTEXITCODE = 255; return 'connection timed out' }
    if ($text -match 'Win32_Process') {
        if (-not $global:Fake.StartOk) { return 'SZA-REMOTE-RESULT {"ok":false,"reason":"the emulator process exited at once","processId":0}' }
        $null = $text -match '-avd (\S+) -port (\d+)'
        $global:Fake.Remote["emulator-$($Matches[2])"] = $Matches[1]
        return 'SZA-REMOTE-RESULT {"ok":true,"reason":null,"processId":4321}'
    }
    if ($text -match "\.ini'") {
        return 'SZA-REMOTE-RESULT ' + (@{ avd = $global:Fake.HasAvd; emulator = $true; adb = $true; version = 'Version 37.0.1-1' } | ConvertTo-Json -Compress)
    }
    'OK'
}
function global:Invoke-StubEmulator {
    $a = @($args)
    $serial = 'emulator-' + $a[[Array]::IndexOf($a, '-port') + 1]
    $avd = $a[[Array]::IndexOf($a, '-avd') + 1]
    $global:Fake.Local[$serial] = $avd
    $global:Fake.Started.Add($avd)
}

# One verb of the real CLI in this process: @{ Exit; Json; Err }.
function Invoke-Verb([string[]] $Positional, [hashtable] $Named) {
    Set-StrictMode -Off
    $err = [IO.StringWriter]::new()
    $console = [Console]::Error
    [Console]::SetError($err)
    $encoding = [Console]::OutputEncoding
    try { $out = & $cli @Positional @Named -Json }
    finally { [Console]::SetError($console); [Console]::OutputEncoding = $encoding }
    $json = try { ($out -join "`n") | ConvertFrom-Json } catch { $null }
    return @{ Exit = $LASTEXITCODE; Json = $json; Err = @("$err" -split '\r?\n' | Where-Object { $_ }); Raw = "$out" }
}
function Reset-Fake {
    foreach ($key in 'Local', 'Remote', 'Adb', 'Ssh', 'Started') { $global:Fake[$key].Clear() }
    $global:Fake.Hang = @(); $global:Fake.HasAvd = $true; $global:Fake.StartOk = $true; $global:Fake.SshDown = $false
    if ([IO.File]::Exists($stateFile)) { [IO.File]::Delete($stateFile) }
    $global:SzaAndroidRemoteTunnelFailure = $null
}

$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
try {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $null) }
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:SZA_PROJECT_ROOT = $project
    $env:SZA_STAGE_SSH = 'Invoke-StubSsh'
    $env:SZA_ANDROID_ADB = 'function:Invoke-StubAdb'
    $env:SZA_ANDROID_EMULATOR = 'function:Invoke-StubEmulator'
    $env:SZA_ANDROID_CLI = 'off'
    $env:SZA_ANDROID_SKIP_START_SERVER = '1'
    $env:SZA_AGENT_ID = 'sess-runner'
    $env:SZA_AGENT_HOST_WALK = '0'
    $env:FILEDO_CLI_DISABLE = '1'
    $env:FILEDO_CLI_STATS_LOG = '0'
    $listener.Start()
    $tunnel = $listener.LocalEndpoint.Port
    . (Join-Path $harness '_profile.ps1')
    foreach ($lib in '_device-lease.ps1', '_android-core.ps1', '_android-ui.ps1', '_android-boot.ps1', '_android-remote.ps1') { . (Join-Path $harness "devices\$lib") }
    $adb = Find-AndroidAdb
    $prefix = "-H 127.0.0.1 -P $tunnel"

    Run-Case '1. without the configuration boot is local' {
        $r = Invoke-Verb 'boot' @{ Avd = 'Plain' }
        Assert-That ($r.Exit -eq 0 -and $r.Json.data.host -ceq 'local' -and $r.Json.data.adbServerPort -eq 5037 -and $r.Json.data.started) "answer: $($r.Raw)"
        Assert-That ($global:Fake.Ssh.Count -eq 0 -and $r.Err.Count -eq 0 -and $global:Fake.Started.Count -eq 1) "no ssh and no note: $($r.Err)"
        Assert-That (-not @($global:Fake.Adb | Where-Object { $_ -like '-H*' }).Count) 'no call to another server'
    }

    [IO.File]::WriteAllText($config, "{`"hosts`":[{`"name`":`"box`",`"ssh`":`"box`",`"emulator`":{`"sdk`":`"D:/Sdk`",`"avdHome`":`"D:/avd`",`"memoryMb`":1536,`"tunnelPort`":$tunnel}}]}", $utf8)
    $box = (Get-AndroidRemoteHost).Host

    Run-Case '2. boot on the host, and again' {
        Reset-Fake
        $r = Invoke-Verb 'boot' @{ Avd = 'Phone_1'; NoAudio = $true }
        $d = $r.Json.data
        Assert-That ($r.Exit -eq 0 -and $d.host -ceq 'box' -and $d.adbServerPort -eq $tunnel -and $d.started -and $d.leaseKey -ceq 'avd:Phone_1') "answer: $($r.Raw) $($r.Err)"
        Assert-That ($global:Fake.Started.Count -eq 0 -and $global:Fake.Remote[$d.serial] -ceq 'Phone_1') 'no emulator process here'
        Assert-That ((Get-AndroidRemoteEmulator -Avd 'Phone_1').serial -ceq $d.serial) 'the state file must name it'
        Assert-That ([int]$d.serial.Substring(9) -le 5584) "a scanned port: $($d.serial)"
        Assert-That ([bool]($global:Fake.Ssh -match '-no-boot-anim -no-audio -memory 1536')) 'the flags reach the host'
        Assert-That (@(Get-DeviceLeases | Where-Object { $_.id -eq 'avd:Phone_1' -and $_.mine }).Count -eq 1) 'the lease stays held'
        $again = Invoke-Verb 'boot' @{ Avd = 'Phone_1'; LocalOnly = $true }
        Assert-That ($again.Json.data.serial -ceq $d.serial -and -not $again.Json.data.started -and $again.Json.data.host -ceq 'box') "again: $($again.Raw)"
        Assert-That ($again.Err.Count -eq 1 -and $again.Err[0] -like '*already runs on box*') "the note: $($again.Err)"
    }

    $remoteSerial = (Get-AndroidRemoteEmulator -Avd 'Phone_1').serial

    Run-Case '3. routing per serial' {
        $global:Fake.Local['emulator-5600'] = 'Here'
        $global:Fake.Adb.Clear(); $global:Fake.Ssh.Clear()
        $null = Invoke-AndroidAdb -AdbPath $adb -Arguments @('-s', $remoteSerial, 'shell', 'id')
        $null = Invoke-AndroidAdb -AdbPath $adb -Arguments @('-s', 'emulator-5600', 'shell', 'id')
        $null = Invoke-AndroidAdb -AdbPath $adb -Arguments @('-s', 'PHONESER1', 'shell', 'id')
        Assert-That (($global:Fake.Adb -join '|') -ceq "$prefix -s $remoteSerial shell id|-s emulator-5600 shell id|-s PHONESER1 shell id") "calls: $($global:Fake.Adb -join '|')"
        $global:Fake.Adb.Clear()
        Assert-That ((Get-AndroidAvdName -AdbPath $adb -Serial $remoteSerial) -ceq 'Phone_1') 'the AVD name'
        Assert-That ($global:Fake.Adb.Count -eq 0 -and $global:Fake.Ssh.Count -eq 0) 'the name needs no call'
        $r = Invoke-AndroidAdb -AdbPath $adb -Arguments @('-s', $remoteSerial, 'emu', 'kill')
        Assert-That ($r.ExitCode -eq 0 -and $global:Fake.Adb.Count -eq 0 -and $global:Fake.Ssh[0].Contains("'-s' '$remoteSerial' 'emu' 'kill'")) "emu: $($global:Fake.Ssh)"
    }

    Run-Case '4. one listing of both servers' {
        $global:Fake.Local[$remoteSerial] = 'Impostor'
        $global:Fake.Remote['emulator-5602'] = 'Unrecorded'
        $r = Invoke-Verb 'devices' @{}
        $ids = @($r.Json.data | ForEach-Object id) | Sort-Object
        Assert-That (($ids -join ',') -ceq ((@('emulator-5600', $remoteSerial) | Sort-Object) -join ',')) "listed: $($ids -join ',')"
        $r = Invoke-Verb 'current' @{ DeviceId = $remoteSerial }
        Assert-That ($r.Exit -eq 0 -and $r.Json.device -ceq $remoteSerial) "selected: $($r.Raw)"
        $global:Fake.Local.Remove($remoteSerial)
    }

    Run-Case '5. FileDO and the android CLI are skipped' {
        $r = Invoke-Verb 'log' @{ DeviceId = $remoteSerial; Package = 'com.example.app' }
        Assert-That ([bool]($r.Err -like "*log fell back to adb (no matching command: filedo reaches the local adb server only, $remoteSerial runs on box)")) "note: $($r.Err)"
        $global:Fake.Adb.Clear()
        $env:SZA_ANDROID_CLI = $cli
        try { Assert-That ($null -eq (Read-AndroidUiTreeViaCli -AdbPath $adb -Id $remoteSerial) -and $global:Fake.Adb.Count -eq 0) 'the CLI must not be started' }
        finally { $env:SZA_ANDROID_CLI = 'off' }
    }

    Run-Case '6. the tunnel is reopened; a failure is told once' {
        $real = ${function:Start-AndroidRemoteTunnel}
        $console = [Console]::Error
        try {
            $global:TunnelAsked = 0
            ${function:Start-AndroidRemoteTunnel} = { param($HostConfig) $global:TunnelAsked++; @{ ok = $true; reason = $null; port = $HostConfig.tunnelPort; reused = $false; processId = 7 } }
            Assert-That ((Get-AndroidOnlineDevices -AdbPath $adb) -contains $remoteSerial -and $global:TunnelAsked -ge 1) 'a listing opens it'
            ${function:Start-AndroidRemoteTunnel} = { param($HostConfig) $global:TunnelAsked++; @{ ok = $false; reason = 'the tunnel did not open'; port = 0; reused = $false; processId = 0 } }
            $global:TunnelAsked = 0; $global:Fake.Adb.Clear()
            $err = [IO.StringWriter]::new(); [Console]::SetError($err)
            $listed = @(Get-AndroidOnlineDevices -AdbPath $adb)
            $r = Invoke-AndroidAdb -AdbPath $adb -Arguments @('-s', $remoteSerial, 'shell', 'id') -IncludeStderr
            [Console]::SetError($console)
            Assert-That (($listed -join ',') -ceq 'emulator-5600' -and $r.ExitCode -eq 1 -and $r.Lines[0] -ceq 'the tunnel did not open') "down: $($listed -join ',') $($r.Lines)"
            Assert-That ($global:TunnelAsked -eq 1 -and @("$err" -split '\r?\n' | Where-Object { $_ }).Count -eq 1) "tried $global:TunnelAsked times, said: $err"
            Assert-That (-not @($global:Fake.Adb | Where-Object { $_ -like '-H*' }).Count) 'no adb call without the tunnel'
        }
        finally { [Console]::SetError($console); ${function:Start-AndroidRemoteTunnel} = $real; $global:SzaAndroidRemoteTunnelFailure = $null }
    }

    Run-Case '7. fallback with one line, and forced local' {
        # The probe passes and the start fails: the longest way back to this computer. Case 10 is the probe's refusal.
        Reset-Fake
        $global:Fake.StartOk = $false
        $r = Invoke-Verb 'boot' @{ Avd = 'Fall_1' }
        Assert-That ($r.Exit -eq 0 -and $r.Json.data.host -ceq 'local' -and $global:Fake.Started[0] -ceq 'Fall_1') "start: $($r.Raw)"
        Assert-That ($r.Err.Count -eq 1 -and $r.Err[0] -like '*boot starts Fall_1 on this computer (box: *exited at once)') "note: $($r.Err -join ' / ')"
        Assert-That (-not [IO.File]::Exists($stateFile)) 'nothing may stay recorded'
        $global:Fake.SshDown = $true
        $p = Resolve-AndroidBootHost -Avd 'Fall_2' -AdbPath $adb
        Assert-That ($null -eq $p.Host -and $p.Reason -like '*does not answer over ssh*') "down: $($p.Reason)"
        Reset-Fake
        $r = Invoke-Verb 'boot' @{ Avd = 'Forced_1'; LocalOnly = $true }
        $env:SZA_EMULATOR_HOST = 'local'
        try { $p = Resolve-AndroidBootHost -Avd 'Forced_2' -AdbPath $adb } finally { $env:SZA_EMULATOR_HOST = $null }
        Assert-That ($r.Json.data.host -ceq 'local' -and $r.Err.Count -eq 0 -and $null -eq $p.Host -and $null -eq $p.Reason -and $global:Fake.Ssh.Count -eq 0) "forced: $($r.Raw) $($p.Reason)"
    }

    Run-Case '8. a remote boot that does not complete is undone' {
        Reset-Fake
        $global:Fake.Hang = @('Hang_1')
        $r = Invoke-Verb 'boot' @{ Avd = 'Hang_1'; BootTimeoutSec = 0 }
        Assert-That ($r.Exit -eq 7 -and $r.Json.reason -like '*did not complete*') "answer: $($r.Raw)"
        Assert-That ([bool]($global:Fake.Ssh -match 'taskkill /PID 4321 /T /F') -and -not [IO.File]::Exists($stateFile)) 'stopped on the host and not recorded'
        Assert-That ($global:Fake.Started.Count -eq 0 -and -not @(Get-DeviceLeases | Where-Object id -eq 'avd:Hang_1').Count) 'no second start here, the lease is given back'
        Assert-That ([bool]($global:Fake.Ssh -match "'kill-server'")) 'the last one takes the adb server of the host with it'
        Reset-Fake
        Add-AndroidRemoteEmulator -HostConfig $box -Avd 'Other' -Port 5556
        Add-AndroidRemoteEmulator -HostConfig $box -Avd 'Hang_2' -Port 5558
        Stop-AndroidRemoteBoot -HostConfig $box -Avd 'Hang_2' -Port 5558 -ProcessId 4321
        Assert-That (-not ($global:Fake.Ssh -match "'kill-server'") -and (Get-AndroidRemoteEmulator -Avd 'Other')) 'another emulator keeps the server'
    }

    Run-Case '9. the port of a remote emulator' {
        $map = @{ New_1 = 5650 }
        for ($p = 5554; $p -le 5584; $p += 2) { $map["Own_$p"] = $p }
        [IO.File]::WriteAllText($portMap, ($map | ConvertTo-Json -Compress), $utf8)
        Assert-That ((Request-AndroidEmulatorPort -Avd 'New_1') -eq 5650) 'a local emulator keeps its own port'
        $first = Request-AndroidEmulatorPort -Avd 'New_1' -PreferScanned
        Assert-That ($first -le 5584) "got $first"
        $now = [IO.File]::ReadAllText($portMap) | ConvertFrom-Json -AsHashtable
        Assert-That ($now['New_1'] -eq $first -and $now["Own_$first"] -eq 5650 -and @($now.Values | Sort-Object -Unique).Count -eq $now.Count) 'the two AVDs swap ports'
        Assert-That ((Request-AndroidEmulatorPort -Avd 'New_1' -PreferScanned) -eq $first) 'and it is kept'
        $null = Invoke-DeviceLease -Verb Claim -Id 'avd:Leased' -Reason 'case 9'
        [IO.File]::WriteAllText($portMap, '{"Leased":5584}', $utf8)
        $online = for ($p = 5554; $p -le 5582; $p += 2) { "emulator-$p" }
        $high = Request-AndroidEmulatorPort -Avd 'New_2' -OnlineSerials $online -PreferScanned
        Assert-That ($high -gt 5584) "a leased AVD keeps its port, got $high"
        $null = Invoke-DeviceLease -Verb Release -Id 'avd:Leased'
    }

    Run-Case '10. a stale record does not capture a local emulator' {
        Reset-Fake
        $global:Fake.HasAvd = $false
        Add-AndroidRemoteEmulator -HostConfig $box -Avd 'Stale_1' -Port 5574
        $r = Invoke-Verb 'boot' @{ Avd = 'Stale_1' }
        Assert-That ($r.Exit -eq 0 -and $r.Json.data.host -ceq 'local' -and $null -eq (Get-AndroidRemoteEmulator -Avd 'Stale_1')) "answer: $($r.Raw) $($r.Err)"
        Assert-That ($r.Err.Count -eq 1 -and $r.Err[0] -like "*on this computer (box has no AVD 'Stale_1'*") "note: $($r.Err -join ' / ')"
    }
}
finally {
    $listener.Stop()
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if ($KeepScratch) { Write-Host "scratch: $scratch" }
    elseif ([IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}

Write-Host ("android-remote-boot: {0}/{1} passed, {2} failed, {3:N1} s" -f $passed, $run, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0 -or $run -eq 0) { exit 1 }
exit 0
