#requires -Version 7.0
# The FileDO half of the device lease library (DEVICE-LEASE 0.1). Dot-sourced by _device-lease.ps1, which owns the store
# path, the owner policy and the local path; defines functions only.
#
# FileDO serves a call only when every condition holds; otherwise the caller runs its local path on the SAME store:
#   - FILEDO_CLI_DISABLE is not 1 and the installed filedo knows devices claim, release, renew and sweep (the capability
#     probe is cached by the path, length and write time of the executable);
#   - devices.leasesDir of FileDO's cli-settings.json is this library's store (`windows-host.ps1 sync-settings` sets it);
#   - no owner hold without `schema: 1` lies in the store: FileDO takes such a file for a corrupt one and its sweep
#     deletes it after 60 s;
#   - no asked key is one FileDO would rewrite (adb:<serial>, or the bare name of a configured host).
# A failed call answers $null: the local path then does the step, idempotent over what FileDO already did. The one
# exception is the store lock itself, held by another process for 30 s, which is an error on both paths.

$script:DeviceFileDoLeaseOperations = @('devices claim', 'devices release', 'devices renew', 'devices sweep')

# FileDO's settings object, or $null. FileDO reads FILEDO_STATE_DIR when set, else <LOCALAPPDATA>\FileDO\state.
function Get-DeviceFileDoSettings {
    try {
        $dir = [string][Environment]::GetEnvironmentVariable('FILEDO_STATE_DIR')
        if ([string]::IsNullOrWhiteSpace($dir)) {
            $local = [string][Environment]::GetEnvironmentVariable('LOCALAPPDATA')
            if ([string]::IsNullOrWhiteSpace($local)) { return $null }
            $dir = Join-Path $local 'FileDO\state'
        }
        $path = Join-Path $dir.Trim() 'cli-settings.json'
        if (-not [IO.File]::Exists($path)) { return $null } # native-guard: every lease verb asks this
        return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path)) -DateKind String) # native-guard: same
    }
    catch { return $null }
}

# 'none' (no leasesDir configured), 'match' or 'other'.
function Get-DeviceFileDoStoreMatch($Settings) {
    $configured = ([string](Get-PqValue (Get-PqValue $Settings 'devices' $null) 'leasesDir' '')).Trim()
    if (-not $configured) { return 'none' }
    try {
        $want = [IO.Path]::GetFullPath((Get-DeviceLeaseDir)).TrimEnd('\', '/')
        $have = [IO.Path]::GetFullPath($configured).TrimEnd('\', '/')
        if ($have.Equals($want, [StringComparison]::OrdinalIgnoreCase)) { return 'match' }
    }
    catch { }
    return 'other'
}

function Test-DeviceLeaseBareOwnerHold {
    $dir = Get-DeviceLeaseDir
    if (-not [IO.Directory]::Exists($dir)) { return $false } # native-guard: every lease verb asks this
    foreach ($file in [IO.Directory]::GetFiles($dir, '*.json')) { # native-guard: same
        try { $text = [IO.File]::ReadAllText($file) } catch { continue } # native-guard: same
        if ($text.IndexOf('owner-hold', [StringComparison]::Ordinal) -lt 0) { continue }
        try { $lease = ConvertFrom-Json -InputObject $text -DateKind String } catch { continue }
        if ([string](Get-PqValue $lease 'sessionId' '') -ceq 'owner-hold' -and [string](Get-PqValue $lease 'schema' '') -cne '1') { return $true }
    }
    return $false
}

# @{ Exe; HolderEnv } when FileDO may serve this call on this store, else $null.
function Get-DeviceLeaseFileDo([string[]]$Keys = @()) {
    try {
        if ([Environment]::GetEnvironmentVariable('FILEDO_CLI_DISABLE') -eq '1') { return $null }
        $settings = Get-DeviceFileDoSettings
        if ($null -eq $settings -or (Get-DeviceFileDoStoreMatch $settings) -cne 'match') { return $null }
        if (@($Keys).Count -gt 0) {
            $hostNames = @(Get-PqValue $settings 'hosts' @() | ForEach-Object { [string](Get-PqValue $_ 'name' '') })
            foreach ($key in $Keys) { if ($key -match '^adb:' -or $hostNames -contains $key) { return $null } }
        }
        foreach ($operation in $script:DeviceFileDoLeaseOperations) {
            if (-not (Test-SzaFileDoCliOperation $operation)) { return $null }
        }
        if (Test-DeviceLeaseBareOwnerHold) { return $null }
        $holderEnv = [string](Get-PqValue (Get-PqValue $settings 'devices' $null) 'holderEnv' '')
        return @{ Exe = [string](Resolve-SzaFileDoCli).Exe; HolderEnv = $(if ($holderEnv) { $holderEnv } else { 'FILEDO_DEVICE_HOLDER' }) }
    }
    catch { return $null }
}

# One `filedo devices ..` call: its data object, or $null when the answer carries no outcome.
function Invoke-DeviceLeaseFileDo($FileDo, [string[]]$Arguments) {
    . Import-DeviceLeaseFileDoSession
    # An empty --holder makes FileDO read its own variable; the label is this library's to resolve.
    $prior = [Environment]::GetEnvironmentVariable($FileDo.HolderEnv)
    try {
        [Environment]::SetEnvironmentVariable($FileDo.HolderEnv, $null)
        $answer = Invoke-SzaFileDoSessionRaw -Exe $FileDo.Exe -Arguments (@('devices') + $Arguments + @('--json', 'nohist'))
    }
    finally { [Environment]::SetEnvironmentVariable($FileDo.HolderEnv, $prior) }
    if ($answer.reason -ceq 'timeout') { throw 'the device lease store stayed locked for 30 s' }
    if ($null -eq $answer.data -or -not [string](Get-PqValue $answer.data 'outcome' '')) { return $null }
    return $answer.data
}

# The non-null elements of one array field.
function Get-DeviceLeaseFileDoRows($Data, [string]$Name) {
    foreach ($row in @(Get-PqValue $Data $Name @())) { if ($null -ne $row) { $row } }
}

function Get-DeviceLeaseFileDoIdentity([string]$SessionId, [string]$Holder) {
    return @("--session=$SessionId", "--holder=$Holder")
}

# @{ state = 'claimed' | 'already-mine' | 'busy'; ids; busy = @(@{ id; holder }) }, or $null.
function Invoke-DeviceLeaseFileDoClaim {
    param($FileDo, [string[]]$Ids, [bool]$TakeAny, [string]$SessionId, [string]$Holder, [string]$Reason, [string]$Project)
    $call = @('claim') + $Ids + (Get-DeviceLeaseFileDoIdentity $SessionId $Holder)
    if ($TakeAny) { $call += '--any' }
    $cleanReason = ($Reason -replace '\p{Cc}', ' ').Trim()
    if ($cleanReason) { $call += "--reason=$cleanReason" }
    if ($Project) { $call += "--project=$Project" }
    $transcript = [string](Get-AgentSessionTranscriptPath -SessionId $SessionId)
    if ($transcript) { $call += "--transcript=$transcript" }
    # FileDO names the agent process above this shell by itself. A session that is only a process id is that process.
    if ($SessionId -cmatch '^pid-(\d+)$') { $call += "--owner-pid=$($Matches[1])" }
    $data = Invoke-DeviceLeaseFileDo $FileDo $call
    if ($null -eq $data) { return $null }
    $outcome = [string]$data.outcome
    if ($outcome -ceq 'busy') {
        $busy = foreach ($row in @(Get-DeviceLeaseFileDoRows $data 'busy')) {
            $key = [string](Get-PqValue $row 'key' '')
            # The file names the transcript too, which the summary does not; a lease that just went leaves the summary.
            $holding = Read-DeviceLease (Get-DeviceLeasePath $key)
            if ($null -eq $holding) { $holding = ConvertTo-DeviceLeaseRecord $row }
            @{ id = $key; holder = $holding }
        }
        return @{ state = 'busy'; ids = @(); busy = @($busy) }
    }
    if ($outcome -cne 'claimed' -and $outcome -cne 'already-mine') { return $null }
    return @{ state = $outcome; ids = @(Get-DeviceLeaseFileDoRows $data 'keys' | ForEach-Object { [string]$_ }); busy = @() }
}

# @{ released; absent; refused = @(@{ id; sessionId; holder }) }, or $null.
function Invoke-DeviceLeaseFileDoRelease($FileDo, [string[]]$Ids, [string]$SessionId, [string]$Holder) {
    $pending = @($Ids)
    $released = [Collections.Generic.List[string]]::new()
    $absent = [Collections.Generic.List[string]]::new()
    $refused = [Collections.Generic.List[object]]::new()
    # FileDO releases nothing when it refuses one key, and does not sweep first. The local path gives back what it may,
    # a stale lease of another session included: so sweep once, then drop the refused keys and ask again.
    $swept = $false
    while ($pending.Count -gt 0) {
        $data = Invoke-DeviceLeaseFileDo $FileDo (@('release') + $pending + (Get-DeviceLeaseFileDoIdentity $SessionId $Holder))
        if ($null -eq $data) { return $null }
        if ([string]$data.outcome -cne 'refused') {
            foreach ($key in @(Get-DeviceLeaseFileDoRows $data 'released')) { $released.Add([string]$key) }
            foreach ($key in @(Get-DeviceLeaseFileDoRows $data 'absent')) { $absent.Add([string]$key) }
            break
        }
        $rows = @(Get-DeviceLeaseFileDoRows $data 'refused')
        if ($rows.Count -eq 0) { return $null }
        if (-not $swept) {
            $swept = $true
            $sweep = Invoke-DeviceLeaseFileDoSweep $FileDo
            if ($null -eq $sweep) { return $null }
            $taken = @($pending | Where-Object { $sweep.removed -contains $_ })
            foreach ($key in $taken) { $released.Add($key) }
            $pending = @($pending | Where-Object { $taken -notcontains $_ })
            continue
        }
        $refusedKeys = @(foreach ($row in $rows) {
                $key = [string](Get-PqValue $row 'key' '')
                $refused.Add(@{ id = $key; sessionId = [string](Get-PqValue $row 'sessionId' ''); holder = [string](Get-PqValue $row 'holder' '') })
                $key
            })
        $left = @($pending | Where-Object { $refusedKeys -notcontains $_ })
        if ($left.Count -eq $pending.Count) { return $null }
        $pending = $left
    }
    # In the order asked, as the local path answers.
    return @{ released = @($Ids | Where-Object { $released -contains $_ }); absent = @($absent); refused = @($refused) }
}

# The keys of a finished session FileDO gave back, or $null when it did not answer. Wrapped: an empty list is an answer.
function Invoke-DeviceLeaseFileDoOwnerRelease($FileDo, [string]$OwnerSessionId) {
    $data = Invoke-DeviceLeaseFileDo $FileDo @('release', '--all', "--owner-session=$OwnerSessionId")
    if ($null -eq $data -or [string]$data.outcome -ceq 'refused') { return $null }
    return @{ released = @(Get-DeviceLeaseFileDoRows $data 'released' | ForEach-Object { [string]$_ }) }
}

# @{ removed } with the swept keys (a corrupt file by its base name), or $null.
function Invoke-DeviceLeaseFileDoSweep($FileDo) {
    $data = Invoke-DeviceLeaseFileDo $FileDo @('sweep')
    if ($null -eq $data) { return $null }
    $removed = foreach ($row in @(Get-DeviceLeaseFileDoRows $data 'removed')) {
        $key = [string](Get-PqValue $row 'id' '')
        if ($key) { $key } else { [IO.Path]::GetFileNameWithoutExtension([string](Get-PqValue $row 'file' '')) }
    }
    return @{ removed = @($removed) }
}

function Invoke-DeviceLeaseFileDoRenew($FileDo, [string]$SessionId, [string]$Holder) {
    $data = Invoke-DeviceLeaseFileDo $FileDo (@('renew', '--all') + (Get-DeviceLeaseFileDoIdentity $SessionId $Holder))
    return ($null -ne $data)
}
