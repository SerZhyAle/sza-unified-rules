#requires -Version 7.0
# Gives a test target's memory back when its driver is done (owner order 2026-12-23, canon TESTING_AND_QA section 4).
#
# An emulator is shut down; a stage whose stage.json entry names a Hyper-V `vm` is saved, so its session and programs
# are there again after the next start. Phones, watches, browser profiles and physical PCs hold no memory of this PC and
# are left alone. The caller holds the lease while this runs, so no sibling can claim a target that is going down.
#
# Dot-source it after _device-lease.ps1 (Get-PqRoot); it defines functions only and prints nothing.
#
#   Invoke-StageVm -Vm <name> -Action <start|restart|save>
#       -> 'ok'; 'viewer' (save only: a Hyper-V window shows this machine, so it was left running); else the error text.
#   Get-DeviceRestStages                 the leaseKey/vm pairs of stage.json that have a vm; none when it cannot be read
#   Invoke-DeviceRest -Id <lease keys>   -> one line of text per target it put to rest or could not; never throws

. (Join-Path $PSScriptRoot '_android-core.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Resolve-SzaFileDoCli')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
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

function Invoke-DeviceRest([string[]]$Id) {
    $stages = @(Get-DeviceRestStages)
    foreach ($key in @($Id | Where-Object { $_ })) {
        try {
            if ($key -match '^(avd:|emulator-\d+$)') { Stop-LeasedEmulator $key; continue }
            foreach ($stage in @($stages | Where-Object { $_.Key -ieq $key })) {
                $answer = Invoke-StageVm -Vm $stage.Vm -Action save
                if ($answer -eq 'ok') { "device-rest: $key asleep (VM $($stage.Vm) saved)." }
                elseif ($answer -eq 'viewer') { "device-rest: $key left running: a Hyper-V window shows VM $($stage.Vm)." }
                else { "device-rest: $key left running: $answer" }
            }
        }
        catch { "device-rest: $key left running: $($_.Exception.Message)" }
    }
}
