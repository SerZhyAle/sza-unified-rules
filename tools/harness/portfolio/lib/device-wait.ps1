#requires -Version 7.0
# The re-pick hold of a `device-wait` pass (TASK-FLOW 0.91 section 66 item D): the ticket is not offered again while
# no emulator slot is free. One file per held ticket under <portfolio root>\device-wait, so every worker sees it.
# Dot-source after paths.ps1; defines functions only.
#
#   Set-PqDeviceWaitHold -Repo <key> -Id <ticket>   writes the hold.
#   Get-PqDeviceWaitHeld [-SlotFree <scriptblock>]  the '<repo>:<id>' keys still held; drops every hold once a slot is
#                                                   free. -SlotFree is the test seam.

function Get-PqDeviceWaitDir { return (Join-Path (Get-PqRoot) 'device-wait') }

function Set-PqDeviceWaitHold {
    param([Parameter(Mandatory)][string] $Repo, [Parameter(Mandatory)][string] $Id)
    $dir = Get-PqDeviceWaitDir
    $null = [IO.Directory]::CreateDirectory($dir)
    $body = [ordered]@{ repo = $Repo; id = $Id; at = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json -Compress
    [IO.File]::WriteAllText((Join-Path $dir "$Repo.$Id.json"), $body)
}

function Test-PqEmulatorSlotFree {
    # Dot-sourced in this function's scope: the lease library must not redefine the dispatcher's own functions.
    . (Join-Path $PSScriptRoot '..\..\devices\_device-lease.ps1')
    return ($null -eq (Get-DeviceEmulatorSlotBlock -SessionId (Get-AgentSessionId) -Holder ''))
}

function Get-PqDeviceWaitHeld {
    param([scriptblock] $SlotFree = { Test-PqEmulatorSlotFree })
    $dir = Get-PqDeviceWaitDir
    if (-not [IO.Directory]::Exists($dir)) { return @() } # native-guard: loop path, the wrapper costs about 21 ms a call
    $files = @([IO.Directory]::GetFiles($dir, '*.json'))
    if ($files.Count -eq 0) { return @() }
    # A failed reading offers the ticket again: its own claim is the authority.
    $free = $true
    try { $free = [bool](& $SlotFree) } catch { $free = $true }
    $keys = [Collections.Generic.List[string]]::new()
    foreach ($file in $files) {
        if ($free) { try { [IO.File]::Delete($file) } catch { }; continue }
        try {
            $hold = [IO.File]::ReadAllText($file) | ConvertFrom-Json
            $keys.Add("$($hold.repo):$($hold.id)")
        } catch { try { [IO.File]::Delete($file) } catch { } }
    }
    return @($keys)
}
