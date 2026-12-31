#requires -Version 7.0
<#
.SYNOPSIS
    Cases for tools/harness/devices/_android-remote.ps1: the remote emulator host library.
.DESCRIPTION
    No network, no ssh, no adb: SZA_STAGE_SSH names a stub function that records each call and answers it, and
    SZA_ANDROID_ADB a stub adb. The portfolio root is a scratch folder. The remote scripts the library sends are parsed,
    and the probe script is really run against a scratch SDK folder.
    Cases: 1 the library prints nothing at load and the feature is off without an `emulator` object; 2 the host entry is
    read with its defaults, and an unusable value or file reads as off with a reason; 3 the state file is written, read,
    replaced and removed, and a second host is refused; 4 the probe's failure reasons and its ssh call; 5 the probe
    script itself; 6 the emulator command line; 7 the start script and its answers; 8 the tunnel is reused, opened or
    reported; 9 one adb command on the host.
#>
[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('android-remote-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $scratch 'portfolio'
$null = [IO.Directory]::CreateDirectory($portfolio)
$config = Join-Path $portfolio 'stage.json'
$utf8 = [Text.UTF8Encoding]::new($false)
$names = 'SZA_PORTFOLIO_ROOT', 'SZA_STAGE_CONFIG', 'SZA_STAGE_SSH', 'SZA_ANDROID_ADB', 'FILEDO_CLI_DISABLE', 'FILEDO_CLI_STATS_LOG'
$saved = @{}
foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }

$script:SshCalls = [Collections.Generic.List[object]]::new()
$script:SshReply = $null
function Invoke-StubSsh {
    $text = @($input) -join "`n"
    $script:SshCalls.Add(@{ Args = @($args); Script = $text })
    $global:LASTEXITCODE = 0
    & $script:SshReply
}
$script:AdbVersion = '37.0.1-15733141'
function Invoke-StubAdb { $global:LASTEXITCODE = 0; 'Android Debug Bridge version 1.0.41'; "Version $script:AdbVersion" }

function Set-Reply([hashtable]$Result) {
    $line = 'SZA-REMOTE-RESULT ' + ($Result | ConvertTo-Json -Compress)
    $script:SshReply = { $line }.GetNewClosure()
}
function Assert-Parses([string]$Text) {
    $errors = $null
    $null = [Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$errors)
    Assert-That (@($errors).Count -eq 0) "the remote script does not parse: $(@($errors) -join '; ')"
}
function Write-Config([string]$Json) { [IO.File]::WriteAllText($config, $Json, $utf8) }

try {
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:SZA_STAGE_CONFIG = $null
    $env:SZA_STAGE_SSH = 'Invoke-StubSsh'
    $env:SZA_ANDROID_ADB = 'function:Invoke-StubAdb'
    $env:FILEDO_CLI_DISABLE = '1'
    $env:FILEDO_CLI_STATS_LOG = '0'
    . (Join-Path $harness 'devices\_android-core.ps1')
    . (Join-Path $harness 'portfolio\lib\paths.ps1')
    $loadOutput = @(. (Join-Path $harness 'devices\_android-remote.ps1'))
    $adb = Find-AndroidAdb

    Run-Case '1. silent load, off without an emulator object' {
        Assert-That ($loadOutput.Count -eq 0) "load printed: $loadOutput"
        foreach ($json in $null, '[{"name":"s","ssh":"s"}]', '{"hosts":[{"name":"box","ssh":"box","leaseKey":"node:box"}]}', '{"stages":[]}') {
            if ($json) { Write-Config $json }
            $r = Get-AndroidRemoteHost
            Assert-That ($null -eq $r.Host -and $null -eq $r.Reason) "not off for ${json}: $($r.Reason)"
        }
    }

    Run-Case '2. the host entry, its defaults and its refusals' {
        Write-Config '{"hosts":[{"name":"plain","ssh":"plain"},{"name":"box","ssh":"box","leaseKey":"node:box","emulator":{"sdk":"D:/Android/Sdk/","avdHome":"D:/Android/avd"}}]}'
        $h = (Get-AndroidRemoteHost).Host
        Assert-That ($h.name -eq 'box' -and $h.sdk -eq 'D:\Android\Sdk' -and $h.avdHome -eq 'D:\Android\avd') "paths: $h"
        Assert-That ($h.cap -eq 1 -and $h.tunnelPort -eq 15037 -and $h.memoryMb -eq 0 -and $h.leaseKey -eq 'node:box') "defaults: $h"
        Write-Config '{"hosts":[{"ssh":"box","emulator":{"sdk":"D:/S","avdHome":"D:/A","memoryMb":1536,"cap":2,"tunnelPort":16000}}]}'
        $h = (Get-AndroidRemoteHost).Host
        Assert-That ($h.name -eq 'box' -and $h.cap -eq 2 -and $h.tunnelPort -eq 16000 -and $h.memoryMb -eq 1536) "explicit: $h"
        foreach ($case in @(
                @('"ssh":"a b"', '"sdk":"D:/S","avdHome":"D:/A"', 'ssh'),
                @('"ssh":"box"', '"sdk":"Android/Sdk","avdHome":"D:/A"', 'sdk'),
                @('"ssh":"box"', '"sdk":"D:/S","avdHome":"D:/A\" & calc"', 'avdHome'),
                @('"ssh":"box"', '"sdk":"D:/S","avdHome":"D:/A","tunnelPort":5037', 'tunnelPort'),
                @('"ssh":"box"', '"sdk":"D:/S","avdHome":"D:/A","cap":0', 'cap'))) {
            Write-Config "{`"hosts`":[{$($case[0]),`"emulator`":{$($case[1])}}]}"
            $r = Get-AndroidRemoteHost
            Assert-That ($null -eq $r.Host -and $r.Reason -like "*unusable*$($case[2])*") "$($case[2]): $($r.Reason)"
        }
        Write-Config '{not json'
        $r = Get-AndroidRemoteHost
        Assert-That ($null -eq $r.Host -and $r.Reason -like '*not valid JSON*') "json: $($r.Reason)"
    }

    Write-Config '{"hosts":[{"name":"box","ssh":"box","leaseKey":"node:box","emulator":{"sdk":"D:/Android/Sdk","avdHome":"D:/Android/avd","memoryMb":1536,"cap":2}}]}'
    $box = (Get-AndroidRemoteHost).Host

    Run-Case '3. state file: add, read, replace, remove' {
        $file = Join-Path $portfolio 'remote-emulators.json'
        Assert-That ($null -eq (Get-AndroidRemoteState) -and $null -eq (Get-AndroidRemoteEmulator -Serial 'emulator-5554')) 'must start empty'
        Add-AndroidRemoteEmulator -HostConfig $box -Avd 'Phone_1' -Port 5554 -StartedAt ([datetime]'2026-01-02T03:04:05Z')
        Add-AndroidRemoteEmulator -HostConfig $box -Avd 'Watch_1' -Port 5556
        $e = Get-AndroidRemoteEmulator -Serial 'emulator-5554'
        Assert-That ($e.avd -eq 'Phone_1' -and $e.host.name -eq 'box' -and $e.host.ssh -eq 'box' -and $e.host.tunnelPort -eq 15037 -and $e.host.sdk -eq 'D:\Android\Sdk') "by serial: $e"
        Assert-That (([datetime]$e.startedAt).ToUniversalTime().Year -eq 2026) "start time: $($e.startedAt)"
        Assert-That ((Get-AndroidRemoteEmulator -Avd 'watch_1').serial -eq 'emulator-5556') 'by AVD, case-insensitive'
        Add-AndroidRemoteEmulator -HostConfig $box -Avd 'phone_1' -Port 5558
        Assert-That ((Get-AndroidRemoteState).avds.Count -eq 2 -and $null -eq (Get-AndroidRemoteEmulator -Serial 'emulator-5554')) 'a new start replaces the old record'
        $refused = $false
        try { Add-AndroidRemoteEmulator -HostConfig ([pscustomobject]@{ name = 'other'; ssh = 'o'; sdk = 'D:\S'; tunnelPort = 15037 }) -Avd 'X' -Port 5560 } catch { $refused = $true }
        Assert-That $refused 'a second host must be refused'
        Assert-That ((Remove-AndroidRemoteEmulator -Avd 'PHONE_1') -eq 1) 'one must be left'
        Assert-That ((Get-AndroidRemoteEmulator -Avd 'Watch_1').host.ssh -eq 'box') 'the host survives a rewrite'
        Assert-That ((Remove-AndroidRemoteEmulator -Avd 'Watch_1') -eq 0 -and -not [IO.File]::Exists($file)) 'the last removes the file'
        [IO.File]::WriteAllText($file, '{half', $utf8)
        Assert-That ($null -eq (Get-AndroidRemoteState)) 'a broken file reads as empty'
        Add-AndroidRemoteEmulator -HostConfig $box -Avd 'Phone_1' -Port 5554
        Assert-That ((Get-AndroidRemoteState).avds.Count -eq 1) 'and is written over'
        $null = Remove-AndroidRemoteEmulator -Avd 'Phone_1'
    }

    Run-Case '4. probe: ok, every failure reason, and the ssh call' {
        $good = @{ avd = $true; emulator = $true; adb = $true; version = "Version $script:AdbVersion" }
        Set-Reply $good
        $script:SshCalls.Clear()
        $r = Test-AndroidRemoteHost -HostConfig $box -Avd 'Phone_1' -AdbPath $adb
        Assert-That ($r.ok -and $null -eq $r.code) "ok: $($r.code) $($r.reason)"
        $call = $script:SshCalls[0]
        Assert-That (($call.Args -join ' ') -eq '-o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 box powershell -NoProfile -NonInteractive -Command "& ([scriptblock]::Create([Console]::In.ReadToEnd()))"') "ssh: $($call.Args -join ' ')"
        Assert-That ($call.Script.Contains("'D:\Android\avd\Phone_1.ini'")) 'the ini path'
        foreach ($case in @(@('avd', 'no-avd'), @('emulator', 'no-emulator'), @('adb', 'no-adb'))) {
            $bad = $good.Clone(); $bad[$case[0]] = $false
            Set-Reply $bad
            $r = Test-AndroidRemoteHost -HostConfig $box -Avd 'Phone_1' -AdbPath $adb
            Assert-That (-not $r.ok -and $r.code -eq $case[1] -and $r.reason -like '*box*') "$($case[1]): $($r.code) $($r.reason)"
        }
        $bad = $good.Clone(); $bad.version = 'Version 36.0.0-1'
        Set-Reply $bad
        $r = Test-AndroidRemoteHost -HostConfig $box -Avd 'Phone_1' -AdbPath $adb
        Assert-That ($r.code -eq 'adb-version' -and $r.reason -like "*$script:AdbVersion*36.0.0-1*") "version: $($r.reason)"
        $script:SshReply = { $global:LASTEXITCODE = 255; 'ssh: connect to host box: Connection timed out' }
        $r = Test-AndroidRemoteHost -HostConfig $box -Avd 'Phone_1' -AdbPath $adb
        Assert-That ($r.code -eq 'unreachable' -and $r.reason -like '*does not answer over ssh*timed out*') "down: $($r.code) $($r.reason)"
        $script:SshReply = { $global:LASTEXITCODE = 1; 'boom' }
        Assert-That ((Test-AndroidRemoteHost -HostConfig $box -Avd 'Phone_1' -AdbPath $adb).code -eq 'probe-failed') 'a broken script'
        Assert-That ((Test-AndroidRemoteHost -HostConfig $box -Avd "a'; x" -AdbPath $adb).code -eq 'avd-name') 'a bad AVD name'
    }

    Run-Case '5. the probe script finds the files it names' {
        $sdk = Join-Path $scratch 'sdk'
        $avdHome = Join-Path $scratch 'avd'
        $null = [IO.Directory]::CreateDirectory((Join-Path $sdk 'emulator'))
        $null = [IO.Directory]::CreateDirectory($avdHome)
        [IO.File]::WriteAllText((Join-Path $sdk 'emulator\emulator.exe'), '', $utf8)
        [IO.File]::WriteAllText((Join-Path $avdHome 'Phone_1.ini'), '', $utf8)
        $here = [pscustomobject]@{ name = 'here'; ssh = 'here'; sdk = $sdk; avdHome = $avdHome }
        $script:SshReply = { $text = $script:SshCalls[$script:SshCalls.Count - 1].Script; & ([scriptblock]::Create($text)) }
        $encoding = [Console]::OutputEncoding
        try { $r = Test-AndroidRemoteHost -HostConfig $here -Avd 'Phone_1' -AdbPath $adb } finally { [Console]::OutputEncoding = $encoding }
        Assert-That ($r.code -eq 'no-adb') "expected the AVD and the emulator found, adb not: $($r.code) $($r.reason)"
    }

    Run-Case '6. the emulator command line' {
        $line = Get-AndroidRemoteEmulatorCommandLine -HostConfig $box -Avd 'Phone_1' -Port 5554 -Flags @('-no-audio', '')
        Assert-That ($line -ceq 'cmd /c set "ANDROID_SDK_ROOT=D:\Android\Sdk" && set "ANDROID_AVD_HOME=D:\Android\avd" && "D:\Android\Sdk\emulator\emulator.exe" -avd Phone_1 -port 5554 -no-window -no-boot-anim -no-audio -memory 1536') $line
        $line = Get-AndroidRemoteEmulatorCommandLine -HostConfig $box -Avd 'Phone_1' -Port 5554 -Flags @('-memory', '2048')
        Assert-That ($line -like '*-memory 2048' -and $line -notlike '*1536*') "the caller's memory wins: $line"
        foreach ($bad in '-x&calc', 'a b') {
            $refused = $false
            try { $null = Get-AndroidRemoteEmulatorCommandLine -HostConfig $box -Avd 'Phone_1' -Port 5554 -Flags @($bad) } catch { $refused = $true }
            Assert-That $refused "'$bad' must be refused"
        }
    }

    Run-Case '7. start: the script and its answers' {
        Set-Reply @{ ok = $true; reason = $null; processId = 4321 }
        $script:SshCalls.Clear()
        $r = Start-AndroidRemoteEmulator -HostConfig $box -Avd 'Phone_1' -Port 5554 -Flags @('-no-snapshot')
        Assert-That ($r.ok -and $r.processId -eq 4321) "start: $($r.reason)"
        $text = $script:SshCalls[0].Script
        Assert-Parses $text
        Assert-That ($text.Contains('''"D:\Android\Sdk\platform-tools\adb.exe" start-server''')) 'the server command line'
        Assert-That ($text.Contains("-port 5554 -no-window -no-boot-anim -no-snapshot -memory 1536'")) 'the emulator command line'
        Assert-That (([regex]::Matches($text, 'Win32_Process -MethodName Create')).Count -eq 2) 'both start outside the session'
        Set-Reply @{ ok = $false; reason = 'the emulator process exited at once'; processId = 0 }
        $r = Start-AndroidRemoteEmulator -HostConfig $box -Avd 'Phone_1' -Port 5554
        Assert-That (-not $r.ok -and $r.reason -eq 'box: the emulator process exited at once') "failed: $($r.reason)"
        $script:SshReply = { $global:LASTEXITCODE = 255 }
        $r = Start-AndroidRemoteEmulator -HostConfig $box -Avd 'Phone_1' -Port 5554
        Assert-That (-not $r.ok -and $r.reason -like '*does not answer over ssh*') "down: $($r.reason)"
    }

    Run-Case '8. tunnel: reused, opened, not opened' {
        $script:launched = $null
        $launch = { param([string]$Exe, [string[]]$Argv) $script:launched = @{ Exe = $Exe; Argv = $Argv }; $null }
        $r = Start-AndroidRemoteTunnel -HostConfig $box -Listening { $true } -Launch $launch
        Assert-That ($r.ok -and $r.reused -and $r.port -eq 15037 -and $null -eq $script:launched) 'a listening port is reused'
        $script:asked = 0
        $r = Start-AndroidRemoteTunnel -HostConfig $box -Listening { $script:asked++; $script:asked -gt 1 } -Launch $launch
        Assert-That ($r.ok -and -not $r.reused) "opened: $($r.reason)"
        Assert-That ($script:launched.Exe -eq 'Invoke-StubSsh' -and ($script:launched.Argv -join ' ') -eq '-N -o ExitOnForwardFailure=yes -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 -L 15037:127.0.0.1:5037 box') "argv: $($script:launched.Argv -join ' ')"
        $r = Start-AndroidRemoteTunnel -HostConfig $box -Listening { $false } -Launch $launch -TimeoutMs 150
        Assert-That (-not $r.ok -and $r.reason -like '*box*15037*') "not opened: $($r.reason)"
        Assert-That (-not (Test-AndroidRemoteTunnelPort 1)) 'the real port test answers'
    }

    Run-Case '9. one adb command on the host' {
        $script:SshReply = { $global:LASTEXITCODE = 0; 'Phone_1'; 'OK' }
        $script:SshCalls.Clear()
        $r = Invoke-AndroidRemoteAdb -HostConfig $box -Arguments @('-s', 'emulator-5554', 'emu', 'avd', 'name')
        Assert-That ($r.ExitCode -eq 0 -and ($r.Lines -join ',') -eq 'Phone_1,OK' -and -not $r.TimedOut) "answer: $($r.Lines)"
        $text = $script:SshCalls[0].Script
        Assert-Parses $text
        Assert-That ($text.Contains("& 'D:\Android\Sdk\platform-tools\adb.exe' '-s' 'emulator-5554' 'emu' 'avd' 'name' 2>&1")) $text
        $null = Invoke-AndroidRemoteAdb -HostConfig $box -Arguments @('shell', "it's")
        Assert-That ($script:SshCalls[1].Script.Contains("'it''s'")) 'a single quote is doubled'
        $script:SshReply = { $global:LASTEXITCODE = 1; 'error: device not found' }
        Assert-That ((Invoke-AndroidRemoteAdb -HostConfig $box -Arguments @('emu', 'kill')).ExitCode -eq 1) 'the exit code is passed on'
        $refused = $false
        try { $null = Invoke-AndroidRemoteAdb -HostConfig $box -Arguments @('shell', 'echo "x"') } catch { $refused = $true }
        Assert-That $refused 'a double quote must be refused'
    }
}
finally {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if ($KeepScratch) { Write-Host "scratch: $scratch" }
    elseif ([IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}

Write-Host ("android-remote: {0}/{1} passed, {2} failed, {3:N1} s" -f $passed, $run, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0 -or $run -eq 0) { exit 1 }
exit 0
