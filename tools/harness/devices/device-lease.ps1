#requires -Version 7.0
<#
.SYNOPSIS
    Take, hold and give back a lease on a test target - a phone, a watch, an emulator, a Windows PC/host or a browser profile - for the whole machine.

.DESCRIPTION
    Two sessions on one machine share the adb server, the attached devices, the emulator ports, the test PCs/servers
    and the lab browser profiles, whatever project each works in. A lease marks a target as driven by one session, so
    a sibling is told to take a different target instead of replacing the APK, switching HOME, restarting a server or
    taking over the UI under a running scenario.

    The key is a plain name: an adb serial for a physical target (every serial it answers under - USB and wireless
    are two), avd:<name> for an emulator (claimed before the process starts; a running emulator-<port> serial passed
    here resolves to avd:<name> via adb, matching android-device.ps1), node:<id> for a PC or server host,
    browser:<name> for a browser profile. Named nodes can also be resolved from a local node map with -NodeMap and
    -Node. The store is outside every repository (<portfolio root>\devices, see _device-lease.ps1), so a session in
    one project sees the lease of a session in another. There is NO queue: a sibling's scenario has no bound, so a
    lost claim means a different target or a deferred stage, never a wait. The lease is advisory; it coordinates
    consenting callers and does not stop a raw `adb` or remote command.

    FileDO keeps the same store (DEVICE-LEASE): when the installed filedo has the lease commands and its setting
    devices.leasesDir is this store, claims, releases and sweeps go through it; otherwise this tool does them itself on
    the same files. The answers are the same. The owner's hold (session owner-hold) is never swept, taken or released.

.PARAMETER Verb
    Claim   - take the target. Atomic; idempotent for a lease this session already owns. Several keys are taken all or
              none; with -Any the first free key is taken. After a successful claim for physical Android targets,
              stream-3 media volume is muted to 0 when adb is running (or SZA_ANDROID_ADB is set) and the target is
              online, never touching ring/alarm; offline targets and absent adb still exit 0.
    Release - give it back. Owner-checked: a lease of a live foreign session is refused. -All gives back every lease of
              this session. First the target gives this PC's memory back and leaves physical Android targets quiet: an
              emulator is shut down, a stage VM of stage.json is saved (its session resumes at the next start), and a
              physical Android device has the app under test force-stopped (without clearing app data), `dumpsys audio`
              checked for active playback or recording, stream-3 media volume kept muted at 0 (re-muting if drifted,
              never raising or touching ring/alarm), and its screen turned off (`KEYCODE_SLEEP`). -KeepRunning skips
              that.
    List    - the keys of the live leases, one per line (or a JSON array under -Json). Filtered when -Id/-Node is passed.
    Status  - who holds what: key, session, project, last activity, reason. Filtered when -Id/-Node is passed.
    Sweep   - drop stale leases and report which went.
    Rest    - shut down, save, or quiet targets nobody holds, without having driven them: -Id, or every stage VM without
              one. A target a live session holds is skipped. An emulator or physical Android device is touched only when
              -Id names it.

.PARAMETER Id
    The key or keys, comma separated: emulator-5554, RFCR110NBQJ, 192.168.1.5:5555, avd:Pixel_9, node:W25, browser:lab.

.PARAMETER NodeMap
    Path to a local JSON node map containing a `nodes` array (used with -Node to resolve lease keys).

.PARAMETER Node
    One or more node ids from -NodeMap (comma separated or array). Resolves `leaseKey`, `avd:<avd>`, `adbSerial`,
    `browser:<id>` (when kind is `browser`), or `node:<id>`.

.PARAMETER Any
    Claim only. Take the first key of -Id/-Node that is free; exit 3 when every one is held.

.PARAMETER All
    Release only. Give back every lease this session holds under the caller's holder label (none = the unlabeled ones).

.PARAMETER OwnerSessionId
    Release only, with -All. Give back every lease of the finished session with no liveness check.
    The queue runner uses this in its finally block after the child process exited; never pass a live session.
    owner-hold is refused (exit 4).

.PARAMETER Holder
    Optional label inside the session, for subagents that share its id and must not share a target: a plain name of at
    most 64 characters. Default: the environment variable SZA_DEVICE_HOLDER, else no label. Ownership is (session,
    holder), so a second holder loses the claim (exit 3), may not release the lease (exit 4) and keeps it on -All.

.PARAMETER Reason
    Free text kept in the lease and shown by Status; name the scenario or the ticket.

.PARAMETER KeepRunning
    Release only. Leave the emulator, stage VM, or physical Android app/screen as it is.

.PARAMETER Package
    Optional Android package id(s) to force-stop (without clearing data) during Release or Rest on physical Android
    targets. When omitted, Release resolves packages from the lease project's `.sza-profile.json` via `repos.json`.

.PARAMETER Json
    Print the machine-readable result instead of the text.

.EXAMPLE
    pwsh -NoProfile -File <harness>/devices/device-lease.ps1 -Verb Claim -Id avd:Pixel_9 -Reason "ticket 123 UI pass"
    Takes the Pixel_9 emulator before it is started. Exit 0 when taken, 3 when a live sibling got there first.

.EXAMPLE
    pwsh -NoProfile -File <harness>/devices/device-lease.ps1 -Verb Claim -NodeMap "<lab>\nodes.json" -Node W25,P7 -Id browser:lab -Reason "F03-01"
    Resolves W25 and P7 from the node map and claims them together with browser:lab atomically.

.EXAMPLE
    pwsh -NoProfile -File <harness>/devices/device-lease.ps1 -Verb Claim -Id avd:Pixel_9,avd:Pixel_6 -Any
    Takes whichever of the two emulators is free.

.EXAMPLE
    pwsh -NoProfile -File <harness>/devices/device-lease.ps1 -Verb Release -All
    Gives back everything this session holds; run it when the scenario ends, also on the failure path.

.NOTES
    Exit codes: 0 done (claimed, released, listed or swept); 1 error (bad key or holder label, missing argument, the
    store cannot be reached); 3 claim lost - a live foreign session, or another holder of this one, holds a requested
    target; 4 release refused - such an owner has a requested lease.
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Position = 0, Mandatory, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Help')][ValidateSet('Claim', 'Release', 'List', 'Status', 'Sweep', 'Rest')][string]$Verb,
    [Parameter(Position = 1)][string[]]$Id,
    [string]$NodeMap = '',
    [string[]]$Node = @(),
    [switch]$Any,
    [switch]$All,
    [Parameter(Position = 2)][string]$Reason = 'device-lease',
    [string]$OwnerSessionId = '',
    [string]$Holder = '',
    [string[]]$Package = @(),
    [switch]$KeepRunning,
    [switch]$Json,
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

. (Join-Path $PSScriptRoot '_device-lease.ps1')

function Import-DeviceRestLib {
    if (-not (Test-Path -LiteralPath 'Function:\Invoke-DeviceRest') -or -not (Test-Path -LiteralPath 'Function:\Invoke-DevicePrepare')) {
        . (Join-Path $PSScriptRoot '_device-rest.ps1')
    }
}

# Resolves a running emulator adb serial (emulator-<port>) to its canonical avd:<name> lease key, or $null.
function Resolve-EmulatorAvdKey([string]$Key) {
    if ($Key -notmatch '^emulator-\d+$') { return $null }
    . Import-DeviceRestLib
    $remote = Get-AndroidRemoteEmulator -Serial $Key
    if ($null -ne $remote) { return "avd:$($remote.avd)" }
    # Avoid starting the adb server when no emulator process runs and no test stub is configured.
    if (-not $env:SZA_ANDROID_ADB -and (@(Get-SzaFileDoProcesses -Name 'qemu-system-*').Count -eq 0)) { return $null }
    $adb = Find-AndroidAdb
    if (-not $adb) { return $null }
    $ans = Invoke-AndroidAdbBounded -AdbPath $adb -Id $Key -AdbArgs @('emu', 'avd', 'name') -TimeoutMs 5000
    if (-not $ans.Ok) { return $null }
    $first = (($ans.Output -split '\r?\n') | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -ne 'OK' } | Select-Object -First 1)
    if ($first -cmatch '^[A-Za-z0-9._-]{1,92}$') { return "avd:$first" }
    return $null
}

# Rewrites running emulator-<port> keys to avd:<name> so CLI claims, releases, status/list filters and rests share
# the same identity as android-device.ps1. Falls back to the literal serial when adb cannot resolve it.
function Resolve-EmulatorLeaseIds {
    param(
        [string[]]$Keys,
        [ValidateSet('Claim', 'Release', 'List', 'Status', 'Sweep', 'Rest')][string]$ForVerb,
        [string]$HolderLabel = ''
    )
    $raw = @(Split-DeviceLeaseIds $Keys)
    if ($raw.Count -eq 0 -or $ForVerb -eq 'Sweep') { return $raw }
    if (@($raw | Where-Object { $_ -match '^emulator-\d+$' }).Count -eq 0) { return $raw }
    if (-not (Test-DeviceLeaseHolder (Resolve-DeviceLeaseHolder $HolderLabel))) { return $raw }
    $allLeases = if ($ForVerb -in 'Claim', 'Release', 'Rest') { @(Get-DeviceLeases -Holder $HolderLabel) } else { @() }
    $out = [Collections.Generic.List[string]]::new()
    foreach ($key in $raw) {
        $avdKey = Resolve-EmulatorAvdKey $key
        if (-not $avdKey) { $out.Add($key); continue }
        if ($ForVerb -in 'List', 'Status') {
            $out.Add($avdKey)
            $out.Add($key)
        }
        elseif ($ForVerb -eq 'Release') {
            $matching = @($allLeases | Where-Object { $_.id -ieq $avdKey -or $_.id -ieq $key } | ForEach-Object { [string]$_.id })
            if ($matching.Count -gt 0) { foreach ($m in $matching) { $out.Add($m) } }
            else { $out.Add($avdKey) }
        }
        else {
            # Honour a live foreign legacy serial lease before replacing the serial with avd:<name>.
            $legacyHeld = @($allLeases | Where-Object { $_.id -ieq $key -and -not $_.mine -and $_.liveness -ne 'foreign-stale' }).Count -gt 0
            if ($legacyHeld) { $out.Add($key) }
            else { $out.Add($avdKey) }
        }
    }
    return @(Split-DeviceLeaseIds $out.ToArray())
}

# The leases this Release is about to give back; what it would refuse is not listed, so it is never put to rest.
function Get-ReleasingLeases([string[]]$AskedKeys = @()) {
    if ($OwnerSessionId -ceq 'owner-hold') { return @() }
    $leases = @(Get-DeviceLeases -Holder $Holder)
    if ($OwnerSessionId) { return @($leases | Where-Object { $All -and $_.sessionId -ceq $OwnerSessionId }) }
    $mine = @($leases | Where-Object { $_.mine })
    if ($All) { return $mine }
    return @($mine | Where-Object { $AskedKeys -contains $_.id })
}

$rested = @()
$prepared = @()
try {
    if ($Verb -eq 'Rest') {
        . Import-DeviceRestLib
        $nodes = Resolve-DeviceLeaseNodeKeys -NodeMap $NodeMap -Node $Node
        if (-not $nodes.ok) { throw $nodes.message }
        $keys = @(Split-DeviceLeaseIds (@($Id) + @($nodes.ids)))
        if ($keys.Count -eq 0) { $keys = @(Get-DeviceRestStages | ForEach-Object Key) }
        $keys = @(Resolve-EmulatorLeaseIds -Keys $keys -ForVerb 'Rest' -HolderLabel $Holder)
        $code = 0
        $lines = foreach ($key in $keys) {
            $claim = Invoke-DeviceLease -Verb Claim -Id $key -Reason 'device-rest' -Holder $Holder -Uncapped
            if ($claim.Exit -eq 3) { "device-rest: $key is in use, left alone."; continue }
            if ($claim.Exit -ne 0) { $claim.Text; $code = 1; continue }
            try { Invoke-DeviceRest -Id $key -Package $Package }
            finally { if ($claim.Outcome -eq 'claimed') { [void](Invoke-DeviceLease -Verb Release -Id $key -Holder $Holder) } }
        }
        if ($Json) { [pscustomobject]@{ outcome = 'rest'; ids = $keys; rested = @($lines) } | ConvertTo-Json -Depth 4 -Compress }
        else { $lines }
        exit $code
    }
    $resolvedIds = $Id
    $callNodeMap = $NodeMap
    $callNode = $Node
    $askedKeys = @()
    if (-not $OwnerSessionId -and $Verb -ne 'Sweep') {
        $nodes = Resolve-DeviceLeaseNodeKeys -NodeMap $NodeMap -Node $Node
        if ($nodes.ok) {
            $resolvedIds = @(Resolve-EmulatorLeaseIds -Keys (@($Id) + @($nodes.ids)) -ForVerb $Verb -HolderLabel $Holder)
            $callNodeMap = ''
            $callNode = @()
            $askedKeys = $resolvedIds
        }
    }
    if ($Verb -eq 'Release' -and -not $KeepRunning) {
        . Import-DeviceRestLib
        $releasing = @(Get-ReleasingLeases $askedKeys)
        $projMap = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($rl in $releasing) {
            if ($rl.id -and $rl.project) { $projMap[[string]$rl.id] = [string]$rl.project }
        }
        $rested = @(Invoke-DeviceRest -Id @($releasing | ForEach-Object id) -Package $Package -ProjectByKey $projMap)
    }
    $result = Invoke-DeviceLease -Verb $Verb -Id $resolvedIds -NodeMap $callNodeMap -Node $callNode -Any:$Any -All:$All -Reason $Reason -OwnerSessionId $OwnerSessionId -Holder $Holder
    if ($Verb -eq 'Claim' -and $result.Exit -eq 0 -and $null -ne $result.Data) {
        $claimedKeys = if ($result.Data.PSObject.Properties['ids'] -and $null -ne $result.Data.ids) { @($result.Data.ids | ForEach-Object { [string]$_ }) } elseif ($result.Data.PSObject.Properties['id'] -and $result.Data.id) { @([string]$result.Data.id) } else { @() }
        $hasPhysicalCandidate = @($claimedKeys | Where-Object { $_ -and $_ -notmatch '^(avd:|emulator-|(?:node|browser|host):)' }).Count -gt 0
        if ($hasPhysicalCandidate) {
            . Import-DeviceRestLib
            try { $prepared = @(Invoke-DevicePrepare -Id $claimedKeys) }
            catch { $prepared = @("device-prepare: warning: $($_.Exception.Message)") }
        }
    }
}
catch {
    [Console]::Error.WriteLine("device-lease: $($_.Exception.Message)")
    exit 1
}

if ($Json) {
    if ($rested.Count -gt 0 -and $null -ne $result.Data) { $result.Data | Add-Member -NotePropertyName rested -NotePropertyValue $rested -Force }
    if ($prepared.Count -gt 0 -and $null -ne $result.Data) { $result.Data | Add-Member -NotePropertyName prepared -NotePropertyValue $prepared -Force }
    if ($null -eq $result.Data) { [pscustomobject]@{ outcome = $result.Outcome; message = $result.Text } | ConvertTo-Json -Compress }
    elseif ($Verb -in @('List', 'Status')) { ConvertTo-Json -InputObject @($result.Data) -Depth 4 -Compress }
    else { $result.Data | ConvertTo-Json -Depth 4 -Compress }
}
else {
    $rested
    if ($result.Text) { Write-Output $result.Text }
    $prepared
}
exit $result.Exit
