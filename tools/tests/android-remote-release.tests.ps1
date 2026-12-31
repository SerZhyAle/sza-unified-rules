#requires -Version 7.0
<#
.SYNOPSIS
    Cases for the rest and release of an emulator on a remote host (_device-rest.ps1, _android-remote.ps1).
.DESCRIPTION
    No network, no ssh, no adb, no emulator: a stub ssh plays the host and the tunnel stop is replaced by a counter.
    The portfolio root is a scratch folder.
    Cases: 1 release of one of two keeps the server and the tunnel; 2 release of the last one stops both;
    3 an unreachable host is one line and keeps the record; 4 the next contact drops the stale record;
    5 device-lease.ps1 resolves a remote serial from the state file and releases it.
#>
[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$devices = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness\devices'))
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('android-remote-release-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $scratch 'portfolio'
$null = [IO.Directory]::CreateDirectory($portfolio)
$stateFile = Join-Path $portfolio 'remote-emulators.json'

$names = 'SZA_PORTFOLIO_ROOT', 'SZA_STAGE_CONFIG', 'SZA_STAGE_SSH', 'SZA_ANDROID_ADB', 'SZA_AGENT_ID', 'SZA_AGENT_HOST_WALK',
    'SZA_DEVICE_HOLDER', 'SZA_TICKET_SOURCE', 'FILEDO_CLI_DISABLE', 'FILEDO_CLI_STATS_LOG'
$saved = @{}
foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }

$global:Host_ = @{ Down = $false; Running = @(); Ssh = [Collections.Generic.List[string]]::new(); Tunnel = 0 }
function global:Invoke-StubSsh {
    $text = @($input) -join "`n"
    $global:Host_.Ssh.Add($text)
    $global:LASTEXITCODE = 0
    if ($global:Host_.Down) { $global:LASTEXITCODE = 255; return 'connection timed out' }
    if ($text -match '\$port = (\d+)') {
        $port = [int]$Matches[1]
        $global:Host_.Running = @($global:Host_.Running | Where-Object { $_ -ne $port })
        return 'SZA-REMOTE-RESULT ' + (@{ alive = 0; running = @($global:Host_.Running) } | ConvertTo-Json -Compress)
    }
    'OK'
}
$box = [pscustomobject]@{ name = 'box'; ssh = 'box'; sdk = 'D:\Sdk'; tunnelPort = 15999 }
function Reset-Host([hashtable] $Avds) {
    if ([IO.File]::Exists($stateFile)) { [IO.File]::Delete($stateFile) }
    $global:Host_.Down = $false; $global:Host_.Ssh.Clear(); $global:Host_.Tunnel = 0
    $global:Host_.Running = @($Avds.Values)
    foreach ($avd in $Avds.Keys) { Add-AndroidRemoteEmulator -HostConfig $box -Avd $avd -Port $Avds[$avd] -StartedAt ([datetime]::UtcNow.AddHours(-1)) }
}
function Count-KillServer { return @($global:Host_.Ssh | Where-Object { $_.Contains("'kill-server'") }).Count }

try {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $null) }
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:SZA_STAGE_SSH = 'Invoke-StubSsh'
    $env:SZA_ANDROID_ADB = 'function:Invoke-NoAdb'
    $env:SZA_AGENT_ID = 'sess-runner'
    $env:SZA_AGENT_HOST_WALK = '0'
    $env:FILEDO_CLI_DISABLE = '1'
    $env:FILEDO_CLI_STATS_LOG = '0'
    . (Join-Path $devices '..\_profile.ps1')
    . (Join-Path $devices '_device-lease.ps1')
    . (Join-Path $devices '_device-rest.ps1')
    ${function:Stop-AndroidRemoteTunnel} = { param($HostConfig) $global:Host_.Tunnel++ }

    Run-Case '1. release of one of two' {
        Reset-Host @{ One = 5554; Two = 5556 }
        $lines = @(Invoke-DeviceRest -Id 'avd:One')
        Assert-That ($lines.Count -eq 1 -and $lines[0] -like '*emulator-5554 on box) shut down.') "said: $lines"
        Assert-That ($null -eq (Get-AndroidRemoteEmulator -Avd 'One') -and $null -ne (Get-AndroidRemoteEmulator -Avd 'Two')) 'only One leaves the record'
        Assert-That ($global:Host_.Ssh[0].Contains('emu kill') -and $global:Host_.Ssh[0].Contains('qemu-system')) 'killed on the host, waited for qemu'
        Assert-That ((Count-KillServer) -eq 0 -and $global:Host_.Tunnel -eq 0) 'server and tunnel stay'
    }

    Run-Case '2. release of the last one' {
        Reset-Host @{ One = 5554 }
        $lines = @(Invoke-DeviceRest -Id 'emulator-5554')
        Assert-That ($lines.Count -eq 1 -and $lines[0] -like '*shut down.') "said: $lines"
        Assert-That (-not [IO.File]::Exists($stateFile)) 'no record left'
        Assert-That ((Count-KillServer) -eq 1 -and $global:Host_.Tunnel -eq 1) 'server and tunnel are stopped'
    }

    Run-Case '3. an unreachable host' {
        Reset-Host @{ One = 5554 }
        $global:Host_.Down = $true
        $lines = @(Invoke-DeviceRest -Id 'avd:One')
        Assert-That ($lines.Count -eq 1 -and $lines[0] -like '*left running: box does not answer over ssh*') "said: $lines"
        Assert-That ($null -ne (Get-AndroidRemoteEmulator -Avd 'One') -and $global:Host_.Tunnel -eq 0) 'the record stays'
    }

    Run-Case '4. the next contact drops the stale record' {
        Reset-Host @{ Gone = 5554; Two = 5556 }
        $global:Host_.Running = @(5556)
        $null = Invoke-DeviceRest -Id 'avd:Two'
        Assert-That (-not [IO.File]::Exists($stateFile) -and (Count-KillServer) -eq 1) 'the stale one goes and the server with it'
    }

    Run-Case '5. device-lease.ps1 releases a remote serial' {
        Reset-Host @{ One = 5554; Two = 5556 }
        $null = Invoke-DeviceLease -Verb Claim -Id 'avd:One' -Reason 'case 5'
        $out = @(& (Join-Path $devices 'device-lease.ps1') Release 'emulator-5554')
        Assert-That ($LASTEXITCODE -eq 0 -and ($out -join ' ') -like '*avd:One*shut down.*') "exit $LASTEXITCODE said: $out"
        Assert-That (-not @(Get-DeviceLeases | Where-Object id -eq 'avd:One').Count) 'the lease is given back'
    }
}
finally {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if ($KeepScratch) { Write-Host "scratch: $scratch" }
    elseif ([IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}

Write-Host ("android-remote-release: {0}/{1} passed, {2} failed, {3:N1} s" -f $passed, $run, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0 -or $run -eq 0) { exit 1 }
exit 0
