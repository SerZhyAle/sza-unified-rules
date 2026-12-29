#requires -Version 7.0
# Machine-wide leases on test targets (canon TESTING_AND_QA section 4, skill device-lease).
#
# A lease says "this session is driving this target right now": an attached phone or watch (its adb serial), a running
# emulator or an emulator about to start (avd:<name>), a Windows PC or server host (node:<id>), or a browser profile
# (browser:<name>). Named nodes can also be resolved from a local node map (-NodeMap + -Node). The key is an opaque
# plain name; nothing here talks to adb or SSH.
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing. Nothing here creates a file
# except Request-DeviceLease (the lease), Update-DeviceLeaseHeartbeat (its refresh) and the directory under it.
#
# THE STORE IS OUTSIDE EVERY REPOSITORY. Two sessions in two projects share one adb server, the same phones and the same
# emulator ports, so a lease kept under one repository's temp/ is invisible to the other project - which is the case that
# produces the collision. The store is <portfolio root>\devices, with the root of Get-PqRoot: SZA_PORTFOLIO_ROOT when set,
# else <USERPROFILE>\.sza\portfolio. One file per lease, <key with ':' written as '_'>.json.
#
# The shape is the ticket lease's, not the build lock's (DEVELOPMENT section 10): the claim is one atomic file creation,
# losing it is a normal outcome ("take a different target"), and there is NO queue - a sibling's scenario has no bound, so
# waiting for it does not end. Ownership is a session; liveness is Get-AgentTicketLiveness of the harness lock library
# (the owner's process, the heartbeat, the transcript write time, subagents counted), with the `Device` timings of
# Get-AgentLockTimings: quiet for SessionStaleMinutes is stale, older than TicketCeilingMinutes is abandoned. A verdict of
# 'undetermined' is never grounds for removal.
#
#   Get-DeviceLeaseDir                   <portfolio root>\devices (never creates it)
#   Test-DeviceLeaseId <key>             a plain name: letters, digits, . _ : -, at most 96, first character alphanumeric
#   Split-DeviceLeaseIds <string[]>      each element split on , and ;, trimmed, de-duplicated, order kept
#   Invoke-DeviceLease -Verb <Claim|Release|List|Status|Sweep> [-Id <keys>] [-NodeMap <path>] [-Node <ids>] [-Any] [-All] [-Reason <text>] [-OwnerSessionId <id>] [-Holder <label>]
#       -> @{ Exit; Outcome; Text; Data }   Exit 0 done, 1 error, 3 claim lost, 4 release refused.
#          Claim takes every key or none; with -Any it takes the first key that is free. In a robot pass
#          (SZA_TICKET_SOURCE=robot), claiming a new avd:/emulator- key checks the portfolio registry's
#          resources.emulator cap under a machine-wide mutex and exits 3 ('emulator-slot') when other live
#          emulator leases reach the cap. A second emulator also needs free physical memory of at least
#          resources.emulatorSecondMinFreeGb (default 12), and two is the most; below it or unreadable the cap is one.
#          Already-mine claims stay idempotent and owner sessions are exempt.
#          Release is owner-checked;
#          with -All it releases every lease of this session and holder, or with -OwnerSessionId every lease of that
#          finished session with no liveness check (the queue runner's finally block, after the child exited). List is
#          the keys of the live leases; Status is who holds what (both filter to -Id/-Node when passed); Sweep drops
#          the stale ones (every other verb sweeps first), including leases whose owner process is gone once the
#          dead-owner grace below passes.
#
# A HOLDER is an optional label inside one session (-Holder, else SZA_DEVICE_HOLDER), for subagents that share the
# session id and must not share a target. Ownership is (session, holder); no label is the holder ''.

. (Join-Path $PSScriptRoot '..\_profile.ps1')
. (Get-SzaHarnessScript 'locks/agent-lock.ps1')
. (Get-SzaHarnessScript 'portfolio/lib/paths.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoSessionResources')) {
    $szaSessionLib = Get-SzaHarnessScript 'lib/filedo-session.ps1'
    if ([IO.File]::Exists($szaSessionLib)) { . $szaSessionLib } # native-guard: load-time check for optional session helper
}
$script:DeviceFileDoSupportCache = $null

$script:DeviceLeaseIdPattern = '^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$'
$script:DeviceHolderPattern = '^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$'

# Backstop for leases whose owner process is gone (CANONR-0643): such a lease is dropped once nothing fresh
# has been seen for this long, instead of riding the full Device SessionStaleMinutes clock. Ten minutes is
# well under that 45-minute clock and above a slow claim-then-work gap.
$script:DeviceDeadOwnerGraceMinutes = 10

function Get-DeviceLeaseDir { return (Join-Path (Get-PqRoot) 'devices') }

function Test-DeviceLeaseId([string]$Id) { return ($Id -cmatch $script:DeviceLeaseIdPattern) }

function Test-DeviceEmulatorLeaseKey([string]$Id) {
    if ([string]::IsNullOrEmpty($Id)) { return $false }
    return ($Id -match '^(avd:|emulator-)')
}

function Get-DeviceEmulatorCap {
    try {
        $regPath = Get-PqPath -Kind registry
        if (-not [IO.File]::Exists($regPath)) { return 1 } # native-guard: read inside claim mutex
        $reg = Get-SzaFileDoText -Path $regPath | ConvertFrom-Json
        $res = Get-PqValue $reg 'resources'
        $raw = Get-PqValue $res 'emulator' $null
        if ($null -eq $raw) { return 1 }
        $cap = 0
        if ([int]::TryParse([string]$raw, [ref]$cap)) { return [Math]::Max(0, $cap) }
    }
    catch { }
    return 1
}

function Get-DeviceFileDoResourcesSnapshot {
    param([string]$FileDoPath = '')
    try {
        if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoSessionResources') -or -not (Test-Path -LiteralPath 'Function:\Test-SzaFileDoSessionResourcesSupported')) {
            return $null
        }
        if ([Environment]::GetEnvironmentVariable('FILEDO_CLI_DISABLE') -eq '1') { return $null }
        $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
        if (-not $resolved.ok) { return $null }
        $exe = [string]$resolved.exe
        if (-not $exe.EndsWith('.ps1', [StringComparison]::OrdinalIgnoreCase)) {
            $cfgPath = ''
            $stateDir = [string][Environment]::GetEnvironmentVariable('FILEDO_STATE_DIR')
            if (-not [string]::IsNullOrWhiteSpace($stateDir)) {
                $cand = Join-Path $stateDir 'cli-settings.json'
                if ([IO.File]::Exists($cand)) { $cfgPath = $cand } # native-guard: fast config check
            }
            if (-not $cfgPath -and $env:LOCALAPPDATA) {
                $cand = Join-Path $env:LOCALAPPDATA 'FileDO\cli-settings.json'
                if ([IO.File]::Exists($cand)) { $cfgPath = $cand } # native-guard: fast config check
            }
            if ($cfgPath) {
                $cfg = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $cfgPath) -DateKind String
                $devices = Get-PqValue $cfg 'devices' $null
                if ($null -ne $devices) {
                    $configuredDir = ([string](Get-PqValue $devices 'leasesDir' '')).Trim()
                    if ($configuredDir) {
                        $expectedDir = [IO.Path]::GetFullPath((Get-DeviceLeaseDir)).TrimEnd('\', '/')
                        $actualDir = [IO.Path]::GetFullPath($configuredDir).TrimEnd('\', '/')
                        if (-not $actualDir.Equals($expectedDir, [StringComparison]::OrdinalIgnoreCase)) { return $null }
                    }
                }
            }
        }
        $ticks = 0L
        try { $ticks = [IO.File]::GetLastWriteTimeUtc($exe).Ticks } catch { $ticks = 0L }
        $disableFlag = [string][Environment]::GetEnvironmentVariable('FILEDO_CLI_DISABLE')
        $cacheKey = "$exe|$ticks|$disableFlag"
        $supported = $false
        if ($null -ne $script:DeviceFileDoSupportCache -and [string]$script:DeviceFileDoSupportCache.key -ceq $cacheKey) {
            $supported = [bool]$script:DeviceFileDoSupportCache.supported
        }
        else {
            $probe = Test-SzaFileDoSessionResourcesSupported -FileDoPath $exe
            $supported = [bool]($probe.ok -and $probe.supported)
            $script:DeviceFileDoSupportCache = [pscustomobject]@{ key = $cacheKey; supported = $supported }
        }
        if (-not $supported) { return $null }
        $snap = Get-SzaFileDoSessionResources -FileDoPath $exe
        if ($null -ne $snap -and $snap.ok) { return $snap }
    }
    catch { }
    return $null
}

# Free physical memory in GB, or $null when it cannot be read. SZA_DEVICE_FREE_MEMORY_GB is the test seam.
function Get-DeviceFreeMemoryGb {
    param([AllowNull()]$ResourcesSnapshot = $null)
    try {
        $injected = [string]$env:SZA_DEVICE_FREE_MEMORY_GB
        if ($injected) { return [double]::Parse($injected, [Globalization.CultureInfo]::InvariantCulture) }
        if ($null -ne $ResourcesSnapshot -and [bool](Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'ok' $false)) {
            $mem = Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'memory' $null
            if ($null -ne $mem -and ([string](Get-SzaSessionProp -Object $mem -Name 'status' '')).Trim() -ceq 'ok') {
                $availMb = ConvertTo-SzaOptionalLong (Get-SzaSessionPropAny -Object $mem -Names @('availableMb', 'availableMB'))
                if ($null -ne $availMb -and $availMb -ge 0) {
                    return ([double]$availMb / 1024.0)
                }
            }
        }
        Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
        return [double]([Microsoft.VisualBasic.Devices.ComputerInfo]::new().AvailablePhysicalMemory / 1GB)
    }
    catch { return $null }
}

# TASK-FLOW 0.91 section 66 item C: one emulator is always allowed; a second only when the registry cap permits two and
# free memory reaches resources.emulatorSecondMinFreeGb (default 12) at this claim.
function Get-DeviceEmulatorBootCap([int]$RegistryCap, [AllowNull()]$ResourcesSnapshot = $null) {
    if ($RegistryCap -lt 2) { return $RegistryCap }
    $minGb = 12.0
    try {
        $reg = Get-SzaFileDoText -Path (Get-PqPath -Kind registry) | ConvertFrom-Json
        $raw = Get-PqValue (Get-PqValue $reg 'resources') 'emulatorSecondMinFreeGb' $null
        if ($null -ne $raw -and [double]$raw -gt 0) { $minGb = [double]$raw }
    }
    catch { }
    $freeGb = Get-DeviceFreeMemoryGb -ResourcesSnapshot $ResourcesSnapshot
    if ($null -ne $freeGb -and $freeGb -ge $minGb) { return 2 }
    return 1
}

function Test-DeviceLeaseAlreadyMine([string]$Id, [string]$SessionId, [string]$Holder) {
    $path = Get-DeviceLeasePath $Id
    if (-not [IO.File]::Exists($path)) { return $false } # native-guard: check inside claim mutex
    $existing = Read-DeviceLease $path
    return ($null -ne $existing -and (Test-DeviceLeaseOwner $existing $SessionId $Holder))
}

function Format-DeviceLeaseSummary($Lease, [string]$CallerSessionId = '') {
    $session = [string]$Lease.sessionId
    if ($session.Length -gt 8) { $session = $session.Substring(0, 8) }
    $project = if ($Lease.project) { [string]$Lease.project } else { 'unknown project' }
    $when = if ($null -ne $Lease.lastSeenMinutes) { "seen $($Lease.lastSeenMinutes) min ago" } else { 'last activity unknown' }
    $who = if ($Lease.holder) { ", holder '$($Lease.holder)'" } elseif ([string]$Lease.sessionId -eq $CallerSessionId) { ', no holder label' } else { '' }
    return ("session {0} of {1} on {2}{3}, {4}, reason '{5}'" -f $session, $project, $Lease.host, $who, $when, $Lease.reason)
}

function Get-DeviceEmulatorSlotBlock([string]$SessionId, [string]$Holder, [AllowNull()]$ResourcesSnapshot = $null) {
    $cap = Get-DeviceEmulatorCap
    $others = [Collections.Generic.List[object]]::new()
    $seenLeaseIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $coveredSessions = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($SessionId) { [void]$coveredSessions.Add($SessionId) }

    foreach ($l in @(Get-DeviceLeases -Holder $Holder | Where-Object { -not $_.mine -and $_.liveness -ne 'foreign-stale' -and (Test-DeviceEmulatorLeaseKey ([string]$_.id)) })) {
        $lid = [string]$l.id
        if ($seenLeaseIds.Add($lid)) { $others.Add($l) }
        $lsid = ([string]$l.sessionId).Trim()
        if ($lsid) { [void]$coveredSessions.Add($lsid) }
    }

    if ($null -ne $ResourcesSnapshot -and [bool](Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'ok' $false)) {
        $devStatus = ([string](Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'devicesStatus' '')).Trim()
        $leasesStatus = ([string](Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'leasesStatus' '')).Trim()
        if ($devStatus -ceq 'ok' -and $leasesStatus -ceq 'ok') {
            $hasUnknownUse = $false
            foreach ($dev in @(Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'devices' @())) {
                if ($null -ne $dev -and ([string](Get-SzaSessionProp -Object $dev -Name 'use' '')).Trim() -ceq 'unknown') {
                    $hasUnknownUse = $true
                    break
                }
            }
            if (-not $hasUnknownUse) {
                $nowUtc = [DateTimeOffset]::UtcNow
                foreach ($dev in @(Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'devices' @())) {
                    if ($null -eq $dev) { continue }
                    $use = ([string](Get-SzaSessionProp -Object $dev -Name 'use' '')).Trim()
                    $lObj = Get-SzaSessionProp -Object $dev -Name 'lease' $null
                    if ($use -cne 'in-use' -and ($null -eq $lObj -or $use -ceq 'free')) { continue }
                    $lid = ([string](Get-SzaSessionProp -Object $lObj -Name 'id' '')).Trim()
                    if (-not $lid) { $lid = ([string](Get-SzaSessionProp -Object $dev -Name 'leaseKey' '')).Trim() }
                    if (-not $lid) {
                        $avd = ([string](Get-SzaSessionProp -Object $dev -Name 'avd' '')).Trim()
                        if ($avd) { $lid = "avd:$avd" }
                    }
                    if (-not $lid) { $lid = ([string](Get-SzaSessionProp -Object $dev -Name 'serial' '')).Trim() }
                    if (-not $lid -or -not (Test-DeviceEmulatorLeaseKey $lid)) { continue }
                    $lsid = ([string](Get-SzaSessionProp -Object $lObj -Name 'sessionId' '')).Trim()
                    $lHolder = ([string](Get-SzaSessionProp -Object $lObj -Name 'holder' '')).Trim()
                    if ($lsid -eq $SessionId -and $lHolder -eq $Holder) { continue }
                    $ownerAlive = ([string](Get-SzaSessionProp -Object $lObj -Name 'ownerProcessAlive' '')).Trim()
                    $lastActAgeRaw = ConvertTo-SzaOptionalLong (Get-SzaSessionProp -Object $lObj -Name 'lastActivityAgeSeconds')
                    if ($null -ne $lastActAgeRaw) {
                        if ($ownerAlive -ceq 'no' -and $lastActAgeRaw -gt 600) { continue }
                        if ($lastActAgeRaw -gt 2700) { continue }
                    }
                    if ($lsid) { [void]$coveredSessions.Add($lsid) }
                    if ($seenLeaseIds.Add($lid)) {
                        $lastSeenMin = if ($null -ne $lastActAgeRaw) { [Math]::Round([Math]::Max(0.0, ([double]$lastActAgeRaw / 60.0)), 1) } else { $null }
                        $others.Add([pscustomobject]@{
                            id              = $lid
                            sessionId       = $lsid
                            project         = [string](Get-SzaSessionProp -Object $lObj -Name 'project' '')
                            host            = [string](Get-SzaSessionProp -Object $lObj -Name 'host' '')
                            holder          = $lHolder
                            reason          = [string](Get-SzaSessionProp -Object $lObj -Name 'reason' '')
                            lastSeenMinutes = $lastSeenMin
                            liveness        = 'foreign-live'
                        })
                    }
                }
            }
        }
    }

    $otherLiveTokensCount = 0
    $tokenDir = Join-Path (Get-PqRoot) 'resources\emulator'
    if ([IO.Directory]::Exists($tokenDir)) { # native-guard: check inside claim mutex
        foreach ($tf in @(Get-SzaFileDoChildFiles -Path $tokenDir -Filter '*.json' -IncludeHidden | ForEach-Object FullName)) {
            $tok = Read-DeviceLease $tf
            if ($null -eq $tok) { continue }
            $tp = 0
            try { $tp = [int](Get-PqValue $tok 'pid' 0) } catch { $tp = 0 }
            if ($tp -le 0 -or @(Get-SzaFileDoProcesses -ProcessId $tp).Count -eq 0) { continue }
            $tsid = ([string](Get-PqValue $tok 'sessionId' '')).Trim()
            if ($tsid -and $tsid -ceq $SessionId) { continue }
            if ($tsid) { [void]$coveredSessions.Add($tsid) }
            $otherLiveTokensCount++
        }
    }

    $extraHostEmuCount = 0
    if ($null -ne $ResourcesSnapshot -and [bool](Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'ok' $false)) {
        if (([string](Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'slotsStatus' '')).Trim() -ceq 'ok') {
            foreach ($slotEntry in @(Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'slots' @())) {
                if ($null -eq $slotEntry) { continue }
                if (([string](Get-SzaSessionProp -Object $slotEntry -Name 'name' '')).Trim() -cne 'emulator') { continue }
                foreach ($h in @(Get-SzaSessionProp -Object $slotEntry -Name 'holders' @())) {
                    if ($null -eq $h) { continue }
                    $hsid = ([string](Get-SzaSessionProp -Object $h -Name 'sessionId' '')).Trim()
                    if (-not $hsid) { $hsid = ([string](Get-SzaSessionProp -Object $h -Name 'id' '')).Trim() }
                    if ($hsid) {
                        if ($coveredSessions.Contains($hsid)) { continue }
                        [void]$coveredSessions.Add($hsid)
                    }
                    $extraHostEmuCount++
                }
            }
        }
    }

    $heldCount = [Math]::Max($others.Count, $otherLiveTokensCount) + $extraHostEmuCount
    # Memory is read only when a second emulator is asked for.
    if ($heldCount -gt 0) { $cap = Get-DeviceEmulatorBootCap $cap $ResourcesSnapshot }
    if ($heldCount -lt $cap) { return $null }
    $summary = if ($others.Count -gt 0) {
        ($others | ForEach-Object { "$($_.id) ($(Format-DeviceLeaseSummary $_ $SessionId))" }) -join '; '
    }
    else {
        "$heldCount live emulator slot(s) held"
    }
    return [pscustomobject]@{
        cap     = $cap
        held    = $heldCount
        others  = @($others)
        summary = $summary
    }
}

function Invoke-DeviceLeaseClaimMutex {
    param([Parameter(Mandatory)][scriptblock]$ScriptBlock, [int]$TimeoutMs = 30000)
    $root = Get-PqRoot
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($root.ToLowerInvariant()))).Substring(0, 16)
    $mutex = [Threading.Mutex]::new($false, "Global\sza-device-lease-$hash")
    $held = $false
    try {
        try { $held = $mutex.WaitOne($TimeoutMs) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw 'the device lease store stayed locked for 30 s' }
        return (& $ScriptBlock)
    }
    finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Get-DeviceLeasePath([string]$Id) {
    return (Join-Path (Get-DeviceLeaseDir) (($Id -replace ':', '_') + '.json'))
}

function Split-DeviceLeaseIds([string[]]$Id) {
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $out = [Collections.Generic.List[string]]::new()
    foreach ($raw in @($Id)) {
        foreach ($part in ([string]$raw -split '[,;]')) {
            $key = $part.Trim()
            if ($key -and $seen.Add($key)) { $out.Add($key) }
        }
    }
    return $out.ToArray()
}

# The caller's label: the one passed, else SZA_DEVICE_HOLDER, else '' (unlabeled).
function Resolve-DeviceLeaseHolder([string]$Holder) {
    if ($Holder) { return $Holder }
    return [string]$env:SZA_DEVICE_HOLDER
}

function Test-DeviceLeaseHolder([string]$Holder) { return ($Holder -eq '' -or $Holder -cmatch $script:DeviceHolderPattern) }

# The label a lease was claimed under; a lease written without the field is unlabeled.
function Get-DeviceLeaseHolderLabel($Lease) {
    $prop = $Lease.PSObject.Properties['holder']
    if ($null -eq $prop) { return '' }
    return [string]$prop.Value
}

# Ownership is (session, holder); the label compares without case.
function Test-DeviceLeaseOwner($Lease, [string]$SessionId, [string]$Holder) {
    return ([string]$Lease.sessionId -eq $SessionId -and (Get-DeviceLeaseHolderLabel $Lease) -eq $Holder)
}

function Get-DeviceLeaseProject {
    try { return (Split-Path -Leaf (Get-SzaProjectRoot)) }
    catch { return (Split-Path -Leaf (Get-Location).Path) }
}

function Read-DeviceLease([string]$Path) {
    try { return (Get-SzaFileDoText -Path $Path | ConvertFrom-Json) }
    catch { return $null }
}

# The harness liveness reads a ticket-shaped record; a lease's own field is claimedAt, so it is shimmed across.
function Get-DeviceLeaseLiveness($Lease, [int]$StaleMinutes) {
    $shim = [pscustomobject]@{
        sessionId      = $Lease.sessionId
        transcriptPath = $Lease.transcriptPath
        lastSeenAt     = $Lease.lastSeenAt
        enqueuedAt     = $Lease.claimedAt
    }
    return (Get-AgentTicketLiveness -Ticket $shim -StaleMinutes $StaleMinutes)
}

function Get-DeviceLeaseAgeMinutes($Lease) {
    if (-not $Lease.claimedAt) { return [double]::MaxValue }
    $claimed = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$Lease.claimedAt).LocalDateTime
    return ((Get-Date) - $claimed).TotalMinutes
}

# Minutes since the holder's session last wrote anything, or $null when that cannot be read.
function Get-DeviceLeaseSeenMinutes($Lease) {
    $transcript = [string]$Lease.transcriptPath
    if ([string]::IsNullOrWhiteSpace($transcript)) { return $null }
    $seen = Get-AgentSessionTranscriptLastWrite -TranscriptPath $transcript
    if ($null -eq $seen) { return $null }
    return [math]::Round(((Get-Date) - $seen).TotalMinutes, 1)
}

# -CallerSessionId makes an unlabeled lease of the caller's own session say so, since its session id alone reads as
# the caller itself.
function Format-DeviceLeaseHolder($Lease, [string]$CallerSessionId = '') {
    $session = [string]$Lease.sessionId
    if ($session.Length -gt 8) { $session = $session.Substring(0, 8) }
    $project = [string]$Lease.project
    if (-not $project) { $project = 'unknown project' }
    $seen = Get-DeviceLeaseSeenMinutes $Lease
    $when = if ($null -ne $seen) { "seen $seen min ago" } else { 'last activity unknown' }
    $label = Get-DeviceLeaseHolderLabel $Lease
    $who = if ($label) { ", holder '$label'" } elseif ([string]$Lease.sessionId -eq $CallerSessionId) { ', no holder label' } else { '' }
    return ("session {0} of {1} on {2}{3}, {4}, reason '{5}'" -f $session, $project, $Lease.host, $who, $when, $Lease.reason)
}

# True when the lease names a numeric owner pid that is no longer that owner: no such process runs, or a
# recycled pid took its place (a process that started after the lease was written cannot be the process that
# wrote it, the S2577 bound). False when the lease names no pid or the owner process is still that owner;
# every doubt keeps the lease, so this signal alone never removes one.
function Test-DeviceLeaseOwnerProcessGone($Lease) {
    $ticketPid = 0
    try { $ticketPid = [int]$Lease.pid } catch { $ticketPid = 0 }
    if ($ticketPid -le 0) { return $false }
    $procs = @(Get-SzaFileDoProcesses -ProcessId $ticketPid)
    if ($procs.Count -eq 0) { return $true }
    if ($Lease.claimedAt) {
        try {
            $written = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$Lease.claimedAt).LocalDateTime
            $started = if ($null -ne $procs[0].StartedAtUtc) { $procs[0].StartedAtUtc.ToLocalTime() } else { $null }
            if ($null -ne $started -and $started -gt $written.AddMinutes(1)) { return $true }
        }
        catch { }
    }
    return $false
}

# Forced release of every lease one finished session owns, with no liveness check. The queue runner calls
# this after the child process exited or was stopped: the owner is gone by construction, so judging it live
# by its last heartbeat would orphan the target until the wall clock. Never call it for a live session.
function Remove-DeviceLeasesForSession([string]$SessionId) {
    $released = [Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($SessionId)) { return @() }
    $dir = Get-DeviceLeaseDir
    if (-not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) { return @() }
    foreach ($file in (Get-SzaFileDoChildFiles -Path $dir -Filter '*.json')) {
        $lease = Read-DeviceLease $file.FullName
        if ($null -eq $lease) { continue }
        if ([string]$lease.sessionId -ceq $SessionId) {
            $null = Invoke-DeviceLeaseClaimMutex { Remove-SzaFileDoItem -Path $file.FullName -Permanent -NoUndo -IgnoreErrors }
            $released.Add([string]$lease.id)
        }
    }
    return @($released)
}

# The owner's own hold on a target: a lease written by hand under the session id 'owner-hold'. It means "do not touch",
# so a tool that would contact the target, even read-only, asks this first. Returns the lease, or $null.
function Get-DeviceOwnerHold([string]$Id) {
    $path = Get-DeviceLeasePath $Id
    if (-not (Test-SzaFileDoPath -Path $path -PathType Leaf -DotNet)) { return $null }
    $lease = Read-DeviceLease $path
    if ($null -eq $lease -or [string]$lease.sessionId -ne 'owner-hold') { return $null }
    return $lease
}

# Drops a lease whose session went quiet, or that passed the absolute ceiling whatever its liveness (a transcript that
# keeps growing while the target was abandoned). 'undetermined' is skipped: it means THIS caller has no identity, so mine
# and theirs cannot be told apart and a removal would be a guess.
function Invoke-DeviceLeaseSweep {
    $dir = Get-DeviceLeaseDir
    $removed = [Collections.Generic.List[string]]::new()
    if (-not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) { return @() }
    $timings = Get-AgentLockTimings -Name Device
    foreach ($file in (Get-SzaFileDoChildFiles -Path $dir -Filter '*.json')) {
        $lease = Read-DeviceLease $file.FullName
        if ($null -eq $lease) {
            # A reader between the create and the write sees an empty file; only an old one is garbage.
            if (((Get-Date) - $file.LastWriteTime).TotalSeconds -gt 60) {
                Remove-SzaFileDoItem -Path $file.FullName -Permanent -NoUndo -IgnoreErrors
                $removed.Add($file.BaseName)
            }
            continue
        }
        $liveness = Get-DeviceLeaseLiveness $lease $timings.SessionStaleMinutes
        if ($liveness -eq 'undetermined') { continue }
        if ($liveness -eq 'foreign-stale' -or (Get-DeviceLeaseAgeMinutes $lease) -gt $timings.TicketCeilingMinutes) {
            Remove-SzaFileDoItem -Path $file.FullName -Permanent -NoUndo -IgnoreErrors
            $removed.Add([string]$lease.id)
        }
        elseif ($liveness -eq 'foreign-live' -and (Test-DeviceLeaseOwnerProcessGone $lease)) {
            # The owner process is gone but its last heartbeat is still fresh, so liveness alone keeps the
            # lease for the full clock. Drop it once nothing fresh has been seen for the dead-owner grace.
            $quiet = Get-AgentOwnerQuietMinutes -SessionId ([string]$lease.sessionId) `
                -TranscriptPath ([string]$lease.transcriptPath) -LastSeenAt $lease.lastSeenAt
            if ($null -ne $quiet -and $quiet -gt $script:DeviceDeadOwnerGraceMinutes) {
                Remove-SzaFileDoItem -Path $file.FullName -Permanent -NoUndo -IgnoreErrors
                $removed.Add([string]$lease.id)
            }
        }
    }
    return @($removed)
}

function Get-DeviceLeases([string]$Holder = '') {
    $Holder = Resolve-DeviceLeaseHolder $Holder
    $dir = Get-DeviceLeaseDir
    $out = [Collections.Generic.List[object]]::new()
    if (-not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) { return @() }
    $timings = Get-AgentLockTimings -Name Device
    foreach ($file in (Get-SzaFileDoChildFiles -Path $dir -Filter '*.json')) {
        $lease = Read-DeviceLease $file.FullName
        if ($null -eq $lease) { continue }
        $liveness = Get-DeviceLeaseLiveness $lease $timings.SessionStaleMinutes
        $out.Add([pscustomobject]@{
                id              = [string]$lease.id
                sessionId       = [string]$lease.sessionId
                project         = [string]$lease.project
                host            = [string]$lease.host
                pid             = $lease.pid
                reason          = [string]$lease.reason
                claimedAt       = $lease.claimedAt
                ageMinutes      = [math]::Round((Get-DeviceLeaseAgeMinutes $lease), 1)
                lastSeenMinutes = (Get-DeviceLeaseSeenMinutes $lease)
                liveness        = $liveness
                holder          = (Get-DeviceLeaseHolderLabel $lease)
                mine            = ($liveness -eq 'self' -and (Get-DeviceLeaseHolderLabel $lease) -eq $Holder)
            })
    }
    return @($out | Sort-Object id)
}

function Write-DeviceLeaseFile([string]$Path, [string]$Id, [string]$SessionId, [string]$Reason, [string]$Project, [string]$Holder) {
    # The transcript path is looked up before the file is opened, so the empty file a reader could catch lives for
    # microseconds, not for the length of a directory scan.
    $payload = [ordered]@{
        schema         = 1
        id             = $Id
        sessionId      = $SessionId
        holder         = $Holder
        project        = $Project
        host           = $env:COMPUTERNAME
        pid            = $PID
        reason         = $Reason
        claimedAt      = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        # Refreshed by Update-DeviceLeaseHeartbeat; claimedAt stays frozen so activity cannot extend the ceiling.
        lastSeenAt     = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        transcriptPath = (Get-AgentSessionTranscriptPath -SessionId $SessionId)
    }
    # Create-new makes "does it exist" and "create it" one call: two sessions racing for one target cannot both win, and
    # the IOException is the loser, not a fault.
    if (-not (New-SzaFileDoTextFile -Path $Path -Content ($payload | ConvertTo-Json -Depth 4 -Compress))) {
        throw [IO.IOException]::new("The lease file '$Path' already exists.")
    }
}

# Every verb a session runs refreshes the leases its holder owns, so a holder that is plainly active is never judged
# gone. Write-then-rename, best effort: a missed refresh costs a delay, never a stuck target.
function Update-DeviceLeaseHeartbeat([string]$SessionId, [string]$Holder = '') {
    $dir = Get-DeviceLeaseDir
    if (-not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) { return }
    $own = @(foreach ($file in (Get-SzaFileDoChildFiles -Path $dir -Filter '*.json')) {
            $lease = Read-DeviceLease $file.FullName
            if ($null -ne $lease -and (Test-DeviceLeaseOwner $lease $SessionId $Holder)) { $file.FullName }
        })
    if ($own.Count -eq 0) { return }
    # Read again under the store lock Release takes too: a write after a parallel process of this session removed the
    # file would bring the released lease back.
    try {
        $null = Invoke-DeviceLeaseClaimMutex -TimeoutMs 2000 -ScriptBlock {
            foreach ($file in $own) {
                $lease = Read-DeviceLease $file
                if ($null -eq $lease -or -not (Test-DeviceLeaseOwner $lease $SessionId $Holder)) { continue }
                try {
                    $lease | Add-Member -NotePropertyName 'lastSeenAt' -NotePropertyValue ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) -Force
                    Set-SzaFileDoTextAtomic -Path $file -Content ($lease | ConvertTo-Json -Depth 4 -Compress)
                }
                catch { }
            }
        }
    }
    catch { }
}

# One key: claimed, already-mine, or lost (with the holder's record).
function Request-DeviceLease([string]$Id, [string]$SessionId, [string]$Reason, [string]$Project, [string]$Holder = '') {
    $dir = Get-DeviceLeaseDir
    if (-not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) { New-SzaFileDoDirectory -Path $dir -Permanent }
    $path = Get-DeviceLeasePath $Id
    if (Test-SzaFileDoPath -Path $path -PathType Leaf -DotNet) {
        $existing = Read-DeviceLease $path
        if ($null -ne $existing -and (Test-DeviceLeaseOwner $existing $SessionId $Holder)) { return @{ state = 'already-mine'; id = $Id; holder = $existing } }
    }
    try {
        Write-DeviceLeaseFile -Path $path -Id $Id -SessionId $SessionId -Reason $Reason -Project $Project -Holder $Holder
        return @{ state = 'claimed'; id = $Id; holder = $null }
    }
    catch [IO.IOException] {
        return @{ state = 'lost'; id = $Id; holder = (Read-DeviceLease $path) }
    }
}

function New-DeviceLeaseResult([int]$Exit, [string]$Outcome, [string]$Text, $Data) {
    return [pscustomobject]@{ Exit = $Exit; Outcome = $Outcome; Text = $Text; Data = $Data }
}

function Get-DeviceLeaseNodeProperty($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    if ($Object -is [Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $null
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $null
}

function Resolve-DeviceLeaseNodeKeys([string]$NodeMap, [string[]]$Node) {
    $requested = @(Split-DeviceLeaseIds $Node)
    if ($requested.Count -eq 0) {
        return @{ ok = $true; ids = @(); outcome = $null; message = $null }
    }
    if ([string]::IsNullOrWhiteSpace($NodeMap)) {
        return @{ ok = $false; ids = @(); outcome = 'no-node-map'; message = 'device-lease: -NodeMap is required when -Node is used.' }
    }
    if (-not (Test-SzaFileDoPath -Path $NodeMap -PathType Leaf -DotNet)) {
        return @{ ok = $false; ids = @(); outcome = 'bad-node-map'; message = "device-lease: node map not found: $NodeMap" }
    }
    try {
        $raw = Get-SzaFileDoText -Path $NodeMap
        $map = $raw | ConvertFrom-Json -Depth 16
    }
    catch {
        return @{ ok = $false; ids = @(); outcome = 'bad-node-map'; message = "device-lease: node map is not valid JSON: $($_.Exception.Message)" }
    }
    $nodesVal = Get-DeviceLeaseNodeProperty $map 'nodes'
    if ($null -eq $nodesVal) {
        return @{ ok = $false; ids = @(); outcome = 'bad-node-map'; message = "device-lease: node map '$NodeMap' has no 'nodes' array." }
    }
    $nodes = @($nodesVal)
    if ($nodes.Count -eq 0) {
        return @{ ok = $false; ids = @(); outcome = 'bad-node-map'; message = "device-lease: node map '$NodeMap' has an empty 'nodes' array." }
    }

    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $out = [Collections.Generic.List[string]]::new()
    foreach ($name in $requested) {
        $match = $null
        foreach ($entry in $nodes) {
            $entryId = [string](Get-DeviceLeaseNodeProperty $entry 'id')
            if ($entryId -ieq $name) { $match = $entry; break }
        }
        if ($null -eq $match) {
            return @{ ok = $false; ids = @(); outcome = 'unknown-node'; message = "device-lease: node '$name' is not in $NodeMap." }
        }
        $matchId = [string](Get-DeviceLeaseNodeProperty $match 'id')
        $leaseKey = Get-DeviceLeaseNodeProperty $match 'leaseKey'
        $avd = [string](Get-DeviceLeaseNodeProperty $match 'avd')
        $adbSerial = [string](Get-DeviceLeaseNodeProperty $match 'adbSerial')
        $kind = [string](Get-DeviceLeaseNodeProperty $match 'kind')

        $resolvedForNode = @()
        if ($null -ne $leaseKey -and @($leaseKey).Count -gt 0) {
            $resolvedForNode = @(Split-DeviceLeaseIds (@($leaseKey) | ForEach-Object { [string]$_ }))
        }
        if ($resolvedForNode.Count -eq 0 -and -not [string]::IsNullOrWhiteSpace($avd)) {
            $trimmed = $avd.Trim()
            if ($trimmed -cmatch '^<.*>$') {
                return @{ ok = $false; ids = @(); outcome = 'bad-node-map'; message = "device-lease: unresolved placeholder '$trimmed' for node '$matchId' avd." }
            }
            $resolvedForNode = @("avd:$trimmed")
        }
        elseif ($resolvedForNode.Count -eq 0 -and -not [string]::IsNullOrWhiteSpace($adbSerial)) {
            $trimmed = $adbSerial.Trim()
            if ($trimmed -cmatch '^<.*>$') {
                return @{ ok = $false; ids = @(); outcome = 'bad-node-map'; message = "device-lease: unresolved placeholder '$trimmed' for node '$matchId' adbSerial." }
            }
            $resolvedForNode = @(Split-DeviceLeaseIds @($trimmed))
        }
        elseif ($resolvedForNode.Count -eq 0 -and $kind -ieq 'browser') {
            $resolvedForNode = @("browser:$matchId")
        }
        elseif ($resolvedForNode.Count -eq 0) {
            $resolvedForNode = @("node:$matchId")
        }

        foreach ($k in $resolvedForNode) {
            if ($seen.Add($k)) { $out.Add($k) }
        }
    }
    return @{ ok = $true; ids = @($out.ToArray()); outcome = $null; message = $null }
}

function Invoke-DeviceLease {
    param(
        [Parameter(Mandatory)][ValidateSet('Claim', 'Release', 'List', 'Status', 'Sweep')][string]$Verb,
        [string[]]$Id = @(),
        [string]$NodeMap = '',
        [string[]]$Node = @(),
        [switch]$Any,
        [switch]$All,
        [string]$Reason = 'device-lease',
        # Named OwnerSessionId, not SessionId: PowerShell variables are case-insensitive and $sessionId
        # below is the caller, so a -SessionId parameter would be overwritten by the caller's own id.
        [string]$OwnerSessionId = '',
        [string]$Holder = ''
    )
    if (-not [string]::IsNullOrWhiteSpace($OwnerSessionId) -and ($Verb -ne 'Release' -or -not $All)) {
        return (New-DeviceLeaseResult 1 'bad-session' 'device-lease: -OwnerSessionId needs -Verb Release -All.' $null)
    }
    $Holder = Resolve-DeviceLeaseHolder $Holder
    if (-not (Test-DeviceLeaseHolder $Holder)) {
        return (New-DeviceLeaseResult 1 'bad-holder' "device-lease: holder '$Holder' is not a plain label (letters, digits and . _ : -, at most 64)." $null)
    }
    $resolvedNodes = Resolve-DeviceLeaseNodeKeys -NodeMap $NodeMap -Node $Node
    if (-not $resolvedNodes.ok) {
        return (New-DeviceLeaseResult 1 $resolvedNodes.outcome $resolvedNodes.message $null)
    }
    $ids = @(Split-DeviceLeaseIds (@($Id) + @($resolvedNodes.ids)))
    foreach ($key in $ids) {
        if (-not (Test-DeviceLeaseId $key)) {
            return (New-DeviceLeaseResult 1 'bad-id' "device-lease: '$key' is not a plain target name (letters, digits and . _ : -, at most 96)." $null)
        }
    }
    $sessionId = Get-AgentSessionId
    Update-DeviceLeaseHeartbeat -SessionId $sessionId -Holder $Holder

    switch ($Verb) {
        'Claim' {
            if ($ids.Count -eq 0) { return (New-DeviceLeaseResult 1 'no-id' 'device-lease: -Id or -NodeMap/-Node is required for Claim.' $null) }
            $isRobot = ([string]$env:SZA_TICKET_SOURCE -ieq 'robot')
            $wantsEmulator = @($ids | Where-Object { Test-DeviceEmulatorLeaseKey $_ }).Count -gt 0
            # Read FileDO resources BEFORE entering the global claim mutex.
            $filedoResSnap = if ($isRobot -and $wantsEmulator) { Get-DeviceFileDoResourcesSnapshot } else { $null }
            return (Invoke-DeviceLeaseClaimMutex {
                    [void](Invoke-DeviceLeaseSweep)
                    $project = Get-DeviceLeaseProject
                    $lost = [Collections.Generic.List[object]]::new()
                    if ($Any) {
                        foreach ($key in $ids) {
                            if ($isRobot -and (Test-DeviceEmulatorLeaseKey $key) -and -not (Test-DeviceLeaseAlreadyMine $key $sessionId $Holder)) {
                                $block = Get-DeviceEmulatorSlotBlock -SessionId $sessionId -Holder $Holder -ResourcesSnapshot $filedoResSnap
                                if ($null -ne $block) {
                                    $lost.Add(@{ id = $key; slotBlock = $block; holder = $null })
                                    continue
                                }
                            }
                            $r = Request-DeviceLease $key $sessionId $Reason $project $Holder
                            if ($r.state -ne 'lost') {
                                $outcome = if ($r.state -eq 'claimed') { 'claimed' } else { 'already-mine' }
                                $verbText = if ($r.state -eq 'claimed') { 'claimed' } else { 'already held by this session' }
                                return (New-DeviceLeaseResult 0 $outcome "device-lease: $key $verbText." ([pscustomobject]@{ outcome = $outcome; id = $key; ids = @($key); sessionId = $sessionId }))
                            }
                            $lost.Add($r)
                        }
                    }
                    else {
                        $took = [Collections.Generic.List[string]]::new()
                        foreach ($key in $ids) {
                            if ($isRobot -and (Test-DeviceEmulatorLeaseKey $key) -and -not (Test-DeviceLeaseAlreadyMine $key $sessionId $Holder)) {
                                $block = Get-DeviceEmulatorSlotBlock -SessionId $sessionId -Holder $Holder -ResourcesSnapshot $filedoResSnap
                                if ($null -ne $block) {
                                    $lost.Add(@{ id = $key; slotBlock = $block; holder = $null })
                                    break
                                }
                            }
                            $r = Request-DeviceLease $key $sessionId $Reason $project $Holder
                            if ($r.state -eq 'lost') { $lost.Add($r); break }
                            if ($r.state -eq 'claimed') { $took.Add($key) }
                        }
                        if ($lost.Count -eq 0) {
                            $outcome = if ($took.Count -gt 0) { 'claimed' } else { 'already-mine' }
                            $text = if ($took.Count -gt 0) { 'device-lease: claimed ' + ($ids -join ', ') + '.' } else { 'device-lease: ' + ($ids -join ', ') + ' already held by this session.' }
                            return (New-DeviceLeaseResult 0 $outcome $text ([pscustomobject]@{ outcome = $outcome; id = $ids[0]; ids = @($ids); sessionId = $sessionId }))
                        }
                        # All or nothing: what this call took is given back, so half a set never stays held.
                        foreach ($key in $took) { $null = Remove-SzaFileDoItem -Path (Get-DeviceLeasePath $key) -Permanent -NoUndo -IgnoreErrors }
                    }
                    $first = $lost[0]
                    if ($first.ContainsKey('slotBlock') -and $null -ne $first.slotBlock) {
                        $block = $first.slotBlock
                        $firstOther = if (@($block.others).Count -gt 0) { $block.others[0] } else { $null }
                        $text = "device-lease: emulator slot full ($($block.held)/$($block.cap) in use by $($block.summary)). Wait for a slot or defer the device stage."
                        return (New-DeviceLeaseResult 3 'emulator-slot' $text ([pscustomobject]@{
                                    outcome      = 'emulator-slot'
                                    id           = $first.id
                                    ids          = @($lost | ForEach-Object { $_.id })
                                    heldBy       = $(if ($null -ne $firstOther) { [string]$firstOther.sessionId } else { '' })
                                    project      = $(if ($null -ne $firstOther) { [string]$firstOther.project } else { '' })
                                    heldByHolder = $(if ($null -ne $firstOther) { [string]$firstOther.holder } else { '' })
                                    heldCount    = $block.held
                                    cap          = $block.cap
                                    slotHolders  = @($block.others | ForEach-Object { [string]$_.id })
                                }))
                    }
                    $holderText = if ($null -ne $first.holder) { Format-DeviceLeaseHolder $first.holder $sessionId } else { 'a session that could not be read' }
                    $names = ($lost | ForEach-Object { $_.id }) -join ', '
                    $text = "device-lease: $names held by $holderText. Take a different target or defer the device stage; do not wait for it and do not touch it."
                    $heldBy = if ($null -ne $first.holder) { [string]$first.holder.sessionId } else { 'unknown' }
                    $heldProject = if ($null -ne $first.holder) { [string]$first.holder.project } else { '' }
                    $heldLabel = if ($null -ne $first.holder) { Get-DeviceLeaseHolderLabel $first.holder } else { '' }
                    return (New-DeviceLeaseResult 3 'claim-lost' $text ([pscustomobject]@{ outcome = 'claim-lost'; id = $first.id; ids = @($lost | ForEach-Object { $_.id }); heldBy = $heldBy; project = $heldProject; heldByHolder = $heldLabel }))
                })
        }
        'Release' {
            if (-not [string]::IsNullOrWhiteSpace($OwnerSessionId)) {
                $released = @(Remove-DeviceLeasesForSession -SessionId $OwnerSessionId)
                $forced = if ($released.Count -gt 0) { 'released' } else { 'absent' }
                $data = [pscustomobject]@{ outcome = $forced; released = $released; refused = @(); absent = @() }
                $text = if ($released.Count -gt 0) { 'device-lease: released ' + ($released -join ', ') + ' of the finished session.' } else { 'device-lease: the finished session holds no lease.' }
                return (New-DeviceLeaseResult 0 $forced $text $data)
            }
            if ($All) {
                $mine = @(Get-DeviceLeases -Holder $Holder | Where-Object { $_.mine } | ForEach-Object { $_.id })
                $ids = @($ids + $mine)
            }
            if ($ids.Count -eq 0) {
                $whose = if ($Holder) { "holder '$Holder' of this session" } else { 'this session' }
                if ($All) { return (New-DeviceLeaseResult 0 'absent' "device-lease: $whose holds no lease." ([pscustomobject]@{ outcome = 'absent'; released = @(); refused = @() })) }
                return (New-DeviceLeaseResult 1 'no-id' 'device-lease: -Id or -All is required for Release.' $null)
            }
            $timings = Get-AgentLockTimings -Name Device
            $released = [Collections.Generic.List[string]]::new()
            $refused = [Collections.Generic.List[string]]::new()
            $absent = [Collections.Generic.List[string]]::new()
            # Keys this session holds under another label, with that label.
            $sibling = [Collections.Generic.List[string]]::new()
            $siblingLabels = [Collections.Generic.List[string]]::new()
            foreach ($key in $ids) {
                $path = Get-DeviceLeasePath $key
                # native-guard: per-key Release loop (~20 ms/call vs <0.01 ms native)
                if (-not [IO.File]::Exists($path)) { $absent.Add($key); continue }
                $lease = Read-DeviceLease $path
                $liveness = if ($null -ne $lease) { Get-DeviceLeaseLiveness $lease $timings.SessionStaleMinutes } else { 'foreign-stale' }
                if ($liveness -eq 'foreign-live') { $refused.Add($key); continue }
                if ($null -ne $lease -and [string]$lease.sessionId -eq $sessionId -and -not (Test-DeviceLeaseOwner $lease $sessionId $Holder)) {
                    $label = Get-DeviceLeaseHolderLabel $lease
                    $sibling.Add($key)
                    $siblingLabels.Add($label)
                    continue
                }
                $null = Invoke-DeviceLeaseClaimMutex { Remove-SzaFileDoItem -Path $path -Permanent -NoUndo -IgnoreErrors }
                $released.Add($key)
            }
            $data = [pscustomobject]@{ outcome = ''; released = @($released); refused = @(@($refused) + @($sibling)); absent = @($absent) }
            if ($refused.Count + $sibling.Count -gt 0) {
                $data.outcome = 'release-refused'
                $why = [Collections.Generic.List[string]]::new()
                if ($refused.Count -gt 0) { $why.Add(($refused -join ', ') + ' - a live session owns it') }
                for ($i = 0; $i -lt $sibling.Count; $i++) {
                    $who = if ($siblingLabels[$i]) { "holder '$($siblingLabels[$i])' of this session owns it" } else { 'this session holds it with no holder label' }
                    $why.Add("$($sibling[$i]) - $who")
                }
                if ($sibling.Count -gt 0) { $data | Add-Member -NotePropertyName 'heldByHolder' -NotePropertyValue $siblingLabels[0] }
                return (New-DeviceLeaseResult 4 'release-refused' ('device-lease: refusing to release ' + ($why -join '; ') + '.') $data)
            }
            $outcome = if ($released.Count -gt 0) { 'released' } else { 'absent' }
            $data.outcome = $outcome
            $text = if ($released.Count -gt 0) { 'device-lease: released ' + ($released -join ', ') + '.' } else { 'device-lease: ' + ($absent -join ', ') + ' holds no lease.' }
            return (New-DeviceLeaseResult 0 $outcome $text $data)
        }
        'List' {
            [void](Invoke-DeviceLeaseSweep)
            $keys = @(Get-DeviceLeases | ForEach-Object { $_.id })
            if ($ids.Count -gt 0) {
                $filter = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                foreach ($k in $ids) { $null = $filter.Add($k) }
                $keys = @($keys | Where-Object { $filter.Contains($_) })
            }
            return (New-DeviceLeaseResult 0 'listed' ($keys -join "`n") $keys)
        }
        'Status' {
            [void](Invoke-DeviceLeaseSweep)
            $leases = @(Get-DeviceLeases -Holder $Holder)
            if ($ids.Count -gt 0) {
                $filter = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                foreach ($k in $ids) { $null = $filter.Add($k) }
                $leases = @($leases | Where-Object { $filter.Contains([string]$_.id) })
            }
            if ($leases.Count -eq 0) { return (New-DeviceLeaseResult 0 'listed' 'device-lease: no target is leased.' $leases) }
            $lines = foreach ($l in $leases) {
                $who = if ($l.mine) { 'this session' } else { $l.sessionId.Substring(0, [math]::Min(8, $l.sessionId.Length)) }
                $seen = if ($null -ne $l.lastSeenMinutes) { "$($l.lastSeenMinutes) min ago" } else { 'unknown' }
                $label = if ($l.holder) { "  [holder $($l.holder)]" } else { '' }
                '  {0,-28} {1,-13} {2,-22} seen {3,-12} {4}{5}' -f $l.id, $who, $l.project, $seen, $l.reason, $label
            }
            return (New-DeviceLeaseResult 0 'listed' ($lines -join "`n") $leases)
        }
        'Sweep' {
            $removed = @(Invoke-DeviceLeaseSweep)
            $text = if ($removed.Count -eq 0) { 'device-lease: nothing to sweep.' } else { 'device-lease: swept ' + $removed.Count + ' stale lease(s): ' + ($removed -join ', ') }
            return (New-DeviceLeaseResult 0 'swept' $text ([pscustomobject]@{ outcome = 'swept'; removed = $removed }))
        }
    }
}
