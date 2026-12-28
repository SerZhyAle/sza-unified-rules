#requires -Version 7.0
# The re-pick hold of a `device-wait` pass (TASK-FLOW 0.91 section 66 item D): the ticket is not offered again for at
# least $script:PqDeviceWaitMinHoldSeconds (600 s) or while no emulator slot is free. One file per held ticket under
# <portfolio root>\device-wait, so every worker sees it.
# Dot-source after paths.ps1; defines functions only.
#
#   Set-PqDeviceWaitHold -Repo <key> -Id <ticket>   writes the hold.
#   Get-PqDeviceWaitHeld [-SlotFree <scriptblock>] [-MinHoldSeconds <int>] [-Now <datetime>]
#                                                   the '<repo>:<id>' keys still held; drops a hold only after its
#                                                   minimum cooldown has elapsed and a slot is free.

$script:PqDeviceWaitMinHoldSeconds = 600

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
    param(
        [scriptblock] $SlotFree = { Test-PqEmulatorSlotFree },
        [int] $MinHoldSeconds = $script:PqDeviceWaitMinHoldSeconds,
        [datetime] $Now = [DateTime]::UtcNow
    )
    $dir = Get-PqDeviceWaitDir
    if (-not [IO.Directory]::Exists($dir)) { return @() } # native-guard: loop path, the wrapper costs about 21 ms a call
    $files = @([IO.Directory]::GetFiles($dir, '*.json'))
    if ($files.Count -eq 0) { return @() }
    $nowUtc = if ($Now.Kind -eq [DateTimeKind]::Utc) { $Now } else { $Now.ToUniversalTime() }
    $free = $null
    $keys = [Collections.Generic.List[string]]::new()
    foreach ($file in $files) {
        try {
            $hold = [IO.File]::ReadAllText($file) | ConvertFrom-Json -DateKind String
            $repo = [string]$hold.repo
            $id = [string]$hold.id
            if (-not $repo -or -not $id) { try { [IO.File]::Delete($file) } catch { }; continue }
            $inCooldown = $false
            if ($MinHoldSeconds -gt 0 -and $null -ne $hold.PSObject.Properties['at'] -and $hold.at) {
                $heldAt = [DateTimeOffset]::MinValue
                if ([DateTimeOffset]::TryParse([string]$hold.at, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$heldAt)) {
                    $inCooldown = (($nowUtc - $heldAt.UtcDateTime).TotalSeconds -lt $MinHoldSeconds)
                }
            }
            if (-not $inCooldown) {
                if ($null -eq $free) {
                    # A failed reading offers the ticket again: its own claim is the authority.
                    try { $free = [bool](& $SlotFree) } catch { $free = $true }
                }
                if ($free) { try { [IO.File]::Delete($file) } catch { }; continue }
            }
            $keys.Add("$repo`:$id")
        } catch { try { [IO.File]::Delete($file) } catch { } }
    }
    return @($keys)
}
