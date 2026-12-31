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
# THE STORE IS SHARED WITH FILEDO (DEVICE-LEASE 0.1). When the installed filedo has the lease commands and its
# devices.leasesDir is this store, claim, release, sweep and heartbeat go through it (_device-lease-filedo.ps1); otherwise
# the local path here does the same on the same files, under the same <store>\.lease.lock. Node maps, the emulator cap and
# rest stay here on both paths. List and Status read the files themselves after the sweep: `filedo devices list` shows
# only configured hosts and attached adb devices. A lease of the session 'owner-hold' is the owner's: no path sweeps,
# overwrites or releases it.
#
#   Get-DeviceLeaseDir                   <portfolio root>\devices (never creates it)
#   Test-DeviceLeaseId <key>             a plain name: letters, digits, . _ : -, at most 96, first character alphanumeric
#   Split-DeviceLeaseIds <string[]>      each element split on , and ;, trimmed, de-duplicated, order kept
#   Invoke-DeviceLease -Verb <Claim|Release|List|Status|Sweep> [-Id <keys>] [-NodeMap <path>] [-Node <ids>] [-Any] [-All] [-Reason <text>] [-OwnerSessionId <id>] [-Holder <label>]
#       -> @{ Exit; Outcome; Text; Data }   Exit 0 done, 1 error, 3 claim lost, 4 release refused.
#          Claim takes every key or none; with -Any it takes the first key that is free. An agent's claim (a robot
#          pass or an interactive agent session) of a new avd:/emulator- key checks the portfolio registry's
#          resources.emulator cap under a machine-wide mutex and exits 3 ('emulator-slot') when other live
#          emulator leases reach the cap. A second emulator also needs free physical memory of at least
#          resources.emulatorSecondMinFreeGb (default 12), and two is the most; below it or unreadable the cap is one.
#          The cap is per host (TASK-FLOW 0.101): an emulator of the remote record (or -EmulatorSide remote) is counted
#          against the stage.json `emulator.cap`, every other one against the registry cap.
#          Already-mine claims stay idempotent. The owner's claim at a console with no agent runtime is exempt, and
#          so is a claim made only to shut the target down (-Uncapped, the Rest verb).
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
$prevReuseProfile = Get-Variable -Name SzaReuseProfile -Scope Local -ErrorAction Ignore
$local:SzaReuseProfile = $true
try {
    . (Get-SzaHarnessScript 'locks/agent-lock-base.ps1')
    . (Get-SzaHarnessScript 'locks/agent-identity.ps1')
    . (Get-SzaHarnessScript 'locks/agent-liveness.ps1')
    . (Get-SzaHarnessScript 'portfolio/lib/paths.ps1')
}
finally {
    if ($null -ne $prevReuseProfile) { $local:SzaReuseProfile = $prevReuseProfile.Value }
    else { Remove-Variable -Name SzaReuseProfile -Scope Local -ErrorAction Ignore }
}
$script:DeviceFileDoSupportCache = $null
. (Join-Path $PSScriptRoot '_device-lease-filedo.ps1')

function Import-DeviceLeaseFileDoSession {
    if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoSessionResources') -or -not (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoSessionRaw')) {
        $szaSessionLib = Get-SzaHarnessScript 'lib/filedo-session.ps1'
        # native-guard: load-time check for optional session helper
        if ([IO.File]::Exists($szaSessionLib)) { . $szaSessionLib }
    }
}

function Remove-DeviceLeaseFile([string]$Path) {
    try {
        # native-guard: small lease file delete inside store lock
        if ([IO.File]::Exists($Path)) { [IO.File]::Delete($Path) }
    }
    catch { }
}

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
        # native-guard: read inside claim mutex
        $rawReg = [IO.File]::ReadAllText($regPath)
        if ($rawReg.Length -gt 0 -and $rawReg[0] -eq [char]0xFEFF) { $rawReg = $rawReg.Substring(1) }
        $reg = $rawReg | ConvertFrom-Json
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
        if ([Environment]::GetEnvironmentVariable('FILEDO_CLI_DISABLE') -eq '1') { return $null }
        . Import-DeviceLeaseFileDoSession
        if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoSessionResources') -or -not (Test-Path -LiteralPath 'Function:\Test-SzaFileDoSessionResourcesSupported')) {
            return $null
        }
        $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
        if (-not $resolved.ok) { return $null }
        $exe = [string]$resolved.exe
        if (-not $exe.EndsWith('.ps1', [StringComparison]::OrdinalIgnoreCase)) {
            if ((Get-DeviceFileDoStoreMatch (Get-DeviceFileDoSettings)) -ceq 'other') { return $null }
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
        if ($null -ne $ResourcesSnapshot) {
            . Import-DeviceLeaseFileDoSession
            if ([bool](Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'ok' $false)) {
                $mem = Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'memory' $null
                if ($null -ne $mem -and ([string](Get-SzaSessionProp -Object $mem -Name 'status' '')).Trim() -ceq 'ok') {
                    $availMb = ConvertTo-SzaOptionalLong (Get-SzaSessionPropAny -Object $mem -Names @('availableMb', 'availableMB'))
                    if ($null -ne $availMb -and $availMb -ge 0) {
                        return ([double]$availMb / 1024.0)
                    }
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
        # native-guard: read inside claim mutex
        $rawReg = [IO.File]::ReadAllText((Get-PqPath -Kind registry))
        if ($rawReg.Length -gt 0 -and $rawReg[0] -eq [char]0xFEFF) { $rawReg = $rawReg.Substring(1) }
        $reg = $rawReg | ConvertFrom-Json
        $raw = Get-PqValue (Get-PqValue $reg 'resources') 'emulatorSecondMinFreeGb' $null
        if ($null -ne $raw -and [double]$raw -gt 0) { $minGb = [double]$raw }
    }
    catch { }
    $freeGb = Get-DeviceFreeMemoryGb -ResourcesSnapshot $ResourcesSnapshot
    if ($null -ne $freeGb -and $freeGb -ge $minGb) { return 2 }
    return 1
}

# TASK-FLOW 0.99 section 74 item A: the emulator cap binds every agent, a robot pass and an interactive session alike.
# The owner's own console, with no agent runtime behind it, is the one exemption.
function Test-DeviceLeaseAgentCaller {
    if ([string]$env:SZA_TICKET_SOURCE -ieq 'robot') { return $true }
    $runtime = [string](Get-AgentIdentityRuntime -HostId (Get-AgentSessionId))
    return ($runtime -notin @('', 'unknown', 'pqshell'))
}

function Test-DeviceLeaseAlreadyMine([string]$Id, [string]$SessionId, [string]$Holder) {
    $path = Get-DeviceLeasePath $Id
    if (-not [IO.File]::Exists($path)) { return $false } # native-guard: check inside claim mutex
    $existing = Read-DeviceLease $path
    return ($null -ne $existing -and [string]$existing.id -ieq $Id -and (Test-DeviceLeaseOwner $existing $SessionId $Holder))
}

function Format-DeviceLeaseSummary($Lease, [string]$CallerSessionId = '') {
    $session = [string]$Lease.sessionId
    if ($session.Length -gt 8) { $session = $session.Substring(0, 8) }
    $project = if ($Lease.project) { [string]$Lease.project } else { 'unknown project' }
    $when = if ($null -ne $Lease.lastSeenMinutes) { "seen $($Lease.lastSeenMinutes) min ago" } else { 'last activity unknown' }
    $who = if ($Lease.holder) { ", holder '$($Lease.holder)'" } elseif ([string]$Lease.sessionId -eq $CallerSessionId) { ', no holder label' } else { '' }
    return ("session {0} of {1} on {2}{3}, {4}, reason '{5}'" -f $session, $project, $Lease.host, $who, $when, $Lease.reason)
}

# A watch AVD, so that a phone and a watch can be told apart: the AVD's config.ini, else its name.
function Test-DeviceEmulatorWatchAvd([string]$Avd) {
    try {
        $homes = @($env:ANDROID_AVD_HOME)
        if ($env:ANDROID_USER_HOME) { $homes += Join-Path $env:ANDROID_USER_HOME 'avd' }
        if ($env:ANDROID_SDK_HOME) { $homes += Join-Path $env:ANDROID_SDK_HOME '.android\avd' }
        if ($env:USERPROFILE) { $homes += Join-Path $env:USERPROFILE '.android\avd' }
        foreach ($dir in @($homes | Where-Object { $_ })) {
            $avdDir = Join-Path $dir "$Avd.avd"
            $ini = Join-Path $dir "$Avd.ini"
            if ([IO.File]::Exists($ini)) { # native-guard: read inside claim mutex
                # native-guard: read inside claim mutex
                $pointer = [regex]::Match([IO.File]::ReadAllText($ini), '(?m)^path=(?<p>[^\r\n]+)')
                if ($pointer.Success) { $avdDir = $pointer.Groups['p'].Value.Trim() }
            }
            $config = Join-Path $avdDir 'config.ini'
            if ([IO.File]::Exists($config)) { # native-guard: read inside claim mutex
                # native-guard: read inside claim mutex
                return ([IO.File]::ReadAllText($config) -match '(?im)^\s*(?:tag\.ids?|image\.sysdir\.1)\s*=.*android-wear')
            }
        }
    }
    catch { }
    return ($Avd -match '(?i)wear|watch')
}

# The remote emulator record (CANONR-1520): the AVD names and serials that run on the emulator host. Read here, so a
# claim needs no other library; a missing or broken file means every emulator is local.
function Get-DeviceRemoteEmulatorMarks {
    $marks = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    try {
        $path = Join-Path (Get-PqRoot) 'remote-emulators.json'
        if (-not [IO.File]::Exists($path)) { return , $marks } # native-guard: read inside claim mutex
        # native-guard: read inside claim mutex
        $doc = [IO.File]::ReadAllText($path) | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        foreach ($name in @($doc['avds'].Keys)) {
            [void]$marks.Add("avd:$name")
            $port = [int]$doc['avds'][$name]['port']
            if ($port -gt 0) { [void]$marks.Add("emulator-$port") }
        }
    }
    catch { }
    return , $marks
}

# `emulator.cap` of the first stage.json host that has an `emulator` object; 1 without one.
function Get-DeviceRemoteEmulatorCap {
    try {
        $path = if ($env:SZA_STAGE_CONFIG) { $env:SZA_STAGE_CONFIG } else { Join-Path (Get-PqRoot) 'stage.json' }
        # native-guard: read inside claim mutex
        $doc = [IO.File]::ReadAllText($path) | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        foreach ($entry in @($doc['hosts'])) {
            if ($null -eq $entry['emulator']) { continue }
            $cap = 0
            if ([int]::TryParse([string]$entry['emulator']['cap'], [ref]$cap) -and $cap -ge 1 -and $cap -le 16) { return $cap }
            break
        }
    }
    catch { }
    return 1
}

# -Keys are the avd:/emulator- keys being claimed. The cap is per host: -Side names the host the last key goes to
# ('local' or 'remote'), else the remote record does. Only that host's emulators are counted.
function Get-DeviceEmulatorSlotBlock([string]$SessionId, [string]$Holder, [AllowNull()]$ResourcesSnapshot = $null, [string[]]$Keys = @(), [string]$Side = '') {
    $marks = Get-DeviceRemoteEmulatorMarks
    if (-not $Side) { $Side = if ($Keys.Count -gt 0 -and $marks.Contains($Keys[-1])) { 'remote' } else { 'local' } }
    $isRemote = $Side -eq 'remote'
    $cap = if ($isRemote) { Get-DeviceRemoteEmulatorCap } else { Get-DeviceEmulatorCap }
    $remoteSessions = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $localSessions = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $others = [Collections.Generic.List[object]]::new()
    $seenLeaseIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $coveredSessions = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($SessionId) { [void]$coveredSessions.Add($SessionId) }

    foreach ($l in @(Get-DeviceLeases -Holder $Holder | Where-Object { -not $_.mine -and $_.liveness -ne 'foreign-stale' -and (Test-DeviceEmulatorLeaseKey ([string]$_.id)) })) {
        $lid = [string]$l.id
        $lsid = ([string]$l.sessionId).Trim()
        if ($marks.Contains($lid)) { if ($lsid) { [void]$remoteSessions.Add($lsid) } }
        elseif ($lsid) { [void]$localSessions.Add($lsid) }
        if ($marks.Contains($lid) -ne $isRemote) { continue }
        if ($seenLeaseIds.Add($lid)) { $others.Add($l) }
        if ($lsid) { [void]$coveredSessions.Add($lsid) }
    }

    if ($null -ne $ResourcesSnapshot) {
        . Import-DeviceLeaseFileDoSession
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
                    if (-not $lid -or -not (Test-DeviceEmulatorLeaseKey $lid) -or $marks.Contains($lid) -ne $isRemote) { continue }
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
    if (-not $isRemote -and [IO.Directory]::Exists($tokenDir)) { # native-guard: check inside claim mutex
        # native-guard: per-claim resource token listing inside mutex
        foreach ($tf in [IO.Directory]::GetFiles($tokenDir, '*.json')) {
            $tok = Read-DeviceLease $tf
            if ($null -eq $tok) { continue }
            $tp = 0
            try { $tp = [int](Get-PqValue $tok 'pid' 0) } catch { $tp = 0 }
            $alive = $false
            if ($tp -gt 0) {
                $proc = $null
                try {
                    # native-guard: per-token pid check inside claim mutex
                    $proc = [Diagnostics.Process]::GetProcessById($tp)
                    $alive = -not $proc.HasExited
                }
                catch [ArgumentException] { $alive = $false }
                catch { $alive = $true }
                finally { if ($null -ne $proc) { $proc.Dispose() } }
            }
            if (-not $alive) { continue }
            $tsid = ([string](Get-PqValue $tok 'sessionId' '')).Trim()
            if ($tsid -and $tsid -ceq $SessionId) { continue }
            # The pass whose emulator runs on the host takes no local slot with its token.
            if ($tsid -and $remoteSessions.Contains($tsid) -and -not $localSessions.Contains($tsid)) { [void]$coveredSessions.Add($tsid); continue }
            if ($tsid) { [void]$coveredSessions.Add($tsid) }
            $otherLiveTokensCount++
        }
    }

    $extraHostEmuCount = 0
    if (-not $isRemote -and $null -ne $ResourcesSnapshot -and [bool](Get-SzaSessionProp -Object $ResourcesSnapshot -Name 'ok' $false)) {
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
    if ($heldCount -gt 0 -and -not $isRemote) { $cap = Get-DeviceEmulatorBootCap $cap $ResourcesSnapshot }
    if ($heldCount -lt $cap) {
        # TASK-FLOW 0.100 section 75: a session runs its emulators one after another; a phone and a watch may run
        # together while no other session holds a slot. Only avd: keys count: an emulator- serial may name the same one.
        $own = @(Get-DeviceLeases -Holder $Holder | Where-Object { [string]$_.sessionId -ceq $SessionId -and $_.liveness -ne 'foreign-stale' -and ([string]$_.id) -like 'avd:*' } | ForEach-Object { [string]$_.id })
        $new = @($Keys | Where-Object { $_ -like 'avd:*' -and $own -notcontains $_ })
        $mine = @(@($own) + @($new) | Sort-Object -Unique)
        if ($new.Count -eq 0 -or $mine.Count -lt 2) { return $null }
        $foreign = @($others | Where-Object { [string]$_.sessionId -cne $SessionId }).Count + $extraHostEmuCount
        $watches = @($mine | Where-Object { Test-DeviceEmulatorWatchAvd ($_ -replace '^avd:', '') }).Count
        if ($mine.Count -eq 2 -and $watches -eq 1 -and $foreign -eq 0) { return $null }
        $first = if ($own.Count -gt 0) { $own } else { @($new[0]) }
        return [pscustomobject]@{ cap = 1; held = $first.Count; others = @(); summary = ($first -join ', '); ownHolds = @($first) }
    }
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

# The store lock file FileDO takes too (DEVICE-LEASE rule 5): byte 0 of <store>\.lease.lock, freed by the system when the
# holder dies. Returns the open handle; the caller disposes it. The file itself stays.
function Lock-DeviceLeaseStore([int]$TimeoutMs) {
    $dir = Get-DeviceLeaseDir
    # native-guard: store lock setup inside claim mutex
    if (-not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    $handle = [IO.FileStream]::new((Join-Path $dir '.lease.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try { $handle.Lock(0, 1); return $handle }
        catch [IO.IOException] {
            if ($clock.ElapsedMilliseconds -ge $TimeoutMs) {
                $handle.Dispose()
                throw "the device lease store stayed locked for $([int]($TimeoutMs / 1000)) s"
            }
            [Threading.Thread]::Sleep(10)
        }
        catch { $handle.Dispose(); throw }
    }
}

# Runs the block as the only writer of the store: the mutex keeps out the harness copies that know no lock file, the lock
# file keeps out FileDO. A nested call runs inside the outer one. -NoStoreLock holds the mutex alone, for a block that lets
# FileDO write: FileDO takes the lock file itself.
$script:DeviceLeaseLockDepth = 0
function Invoke-DeviceLeaseClaimMutex {
    param([Parameter(Mandatory)][scriptblock]$ScriptBlock, [int]$TimeoutMs = 30000, [switch]$NoStoreLock)
    if ($script:DeviceLeaseLockDepth -gt 0) { return (& $ScriptBlock) }
    $lockHandle = $null
    $root = Get-PqRoot
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($root.ToLowerInvariant()))).Substring(0, 16)
    $mutex = [Threading.Mutex]::new($false, "Global\sza-device-lease-$hash")
    $held = $false
    try {
        try { $held = $mutex.WaitOne($TimeoutMs) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw 'the device lease store stayed locked for 30 s' }
        if ($NoStoreLock) { return (& $ScriptBlock) }
        $lockHandle = Lock-DeviceLeaseStore $TimeoutMs
        $script:DeviceLeaseLockDepth++
        try { return (& $ScriptBlock) }
        finally { $script:DeviceLeaseLockDepth-- }
    }
    finally {
        if ($null -ne $lockHandle) { $lockHandle.Dispose() }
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

# Ownership is (session, holder): the session exact, the label without case. An owner hold is nobody's.
function Test-DeviceLeaseOwner($Lease, [string]$SessionId, [string]$Holder) {
    $owner = [string](Get-DeviceLeaseField $Lease 'sessionId')
    return ($owner -cne 'owner-hold' -and $owner -ceq $SessionId -and (Get-DeviceLeaseHolderLabel $Lease) -eq $Holder)
}

function Get-DeviceLeaseProject {
    try { return (Split-Path -Leaf (Get-SzaProjectRoot)) }
    catch { return (Split-Path -Leaf (Get-Location).Path) }
}

# A field of a record that may not carry it: the optional ones are absent in files of older versions and of FileDO.
function Get-DeviceLeaseField($Lease, [string]$Name) {
    if ($null -eq $Lease) { return $null }
    $prop = $Lease.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

# A lease time as Unix milliseconds: milliseconds, seconds or RFC 3339 text in (DEVICE-LEASE rule 3); $null when unreadable.
function ConvertTo-DeviceLeaseMs($Value) {
    if ($null -eq $Value -or $Value -is [bool]) { return $null }
    try {
        if ($Value -is [datetime]) { return ([DateTimeOffset]$Value).ToUnixTimeMilliseconds() }
        $number = 0L
        if (-not [long]::TryParse([string]$Value, [ref]$number)) {
            return [DateTimeOffset]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal).ToUnixTimeMilliseconds()
        }
        if ($number -le 0) { return $null }
        if ($number -lt 100000000000) { return ($number * 1000) }
        return $number
    }
    catch { return $null }
}

# Every field the readers here name exists afterwards, and both times are milliseconds.
function ConvertTo-DeviceLeaseRecord($Lease) {
    foreach ($name in 'id', 'sessionId', 'project', 'host', 'pid', 'reason', 'transcriptPath') {
        if ($null -eq $Lease.PSObject.Properties[$name]) { $Lease | Add-Member -NotePropertyName $name -NotePropertyValue $null }
    }
    foreach ($name in 'claimedAt', 'lastSeenAt') {
        $Lease | Add-Member -NotePropertyName $name -NotePropertyValue (ConvertTo-DeviceLeaseMs (Get-DeviceLeaseField $Lease $name)) -Force
    }
    return $Lease
}

function Read-DeviceLease([string]$Path) {
    try {
        # native-guard: per-lease small JSON read
        $raw = [IO.File]::ReadAllText($Path)
        if ($raw.Length -gt 0 -and $raw[0] -eq [char]0xFEFF) { $raw = $raw.Substring(1) }
        $lease = $raw | ConvertFrom-Json -DateKind String
        if ($lease -isnot [pscustomobject]) { return $null }
        return (ConvertTo-DeviceLeaseRecord $lease)
    }
    catch { return $null }
}

# The process FileDO wrote beside the session (ownerPid, ownerPidStartTicks): none, alive, dead or unknown. A process
# with other start ticks, or without ticks one that started over a minute after the claim, took over a reused id.
function Get-DeviceLeaseOwnerProcess($Lease) {
    $ownerPid = 0
    try { $ownerPid = [int](Get-DeviceLeaseField $Lease 'ownerPid') } catch { $ownerPid = 0 }
    if ($ownerPid -le 0) { return 'none' }
    $process = $null
    try {
        $process = [Diagnostics.Process]::GetProcessById($ownerPid) # native-guard: FILETIME start ticks, asked per lease
        $started = $process.StartTime.ToUniversalTime()
    }
    catch [ArgumentException] { return 'dead' }
    catch { return 'unknown' }
    finally { if ($null -ne $process) { $process.Dispose() } }
    $ticks = 0L
    try { $ticks = [long](Get-DeviceLeaseField $Lease 'ownerPidStartTicks') } catch { $ticks = 0L }
    if ($ticks -gt 0) { return $(if ($started.ToFileTimeUtc() -eq $ticks) { 'alive' } else { 'dead' }) }
    $claimed = ConvertTo-DeviceLeaseMs (Get-DeviceLeaseField $Lease 'claimedAt')
    if ($null -ne $claimed -and $started -gt [DateTimeOffset]::FromUnixTimeMilliseconds($claimed).UtcDateTime.AddMinutes(1)) { return 'dead' }
    return 'alive'
}

# An owner hold is live for ever, and a named owner process settles a foreign lease; the rest is the harness liveness. That
# one reads a ticket-shaped record; a lease's own field is claimedAt, so it is shimmed across.
function Get-DeviceLeaseLiveness($Lease, [int]$StaleMinutes) {
    $owner = [string](Get-DeviceLeaseField $Lease 'sessionId')
    if ($owner -ceq 'owner-hold') { return 'foreign-live' }
    $shim = [pscustomobject]@{
        sessionId      = $owner
        transcriptPath = Get-DeviceLeaseField $Lease 'transcriptPath'
        lastSeenAt     = ConvertTo-DeviceLeaseMs (Get-DeviceLeaseField $Lease 'lastSeenAt')
        enqueuedAt     = ConvertTo-DeviceLeaseMs (Get-DeviceLeaseField $Lease 'claimedAt')
    }
    $verdict = Get-AgentTicketLiveness -Ticket $shim -StaleMinutes $StaleMinutes
    if ($verdict -notin 'foreign-live', 'foreign-stale') { return $verdict }
    switch (Get-DeviceLeaseOwnerProcess $Lease) {
        'dead' { return 'foreign-stale' }
        'none' { return $verdict }
        default { return 'foreign-live' }
    }
}

function Get-DeviceLeaseAgeMinutes($Lease) {
    $claimed = ConvertTo-DeviceLeaseMs (Get-DeviceLeaseField $Lease 'claimedAt')
    if (-not $claimed) { return [double]::MaxValue }
    return ([DateTimeOffset]::UtcNow - [DateTimeOffset]::FromUnixTimeMilliseconds($claimed)).TotalMinutes
}

# Minutes since the holder's session last wrote anything, or $null when that cannot be read.
function Get-DeviceLeaseSeenMinutes($Lease) {
    $transcript = [string](Get-DeviceLeaseField $Lease 'transcriptPath')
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
    $project = [string](Get-DeviceLeaseField $Lease 'project')
    if (-not $project) { $project = 'unknown project' }
    $seen = Get-DeviceLeaseSeenMinutes $Lease
    $when = if ($null -ne $seen) { "seen $seen min ago" } else { 'last activity unknown' }
    $label = Get-DeviceLeaseHolderLabel $Lease
    $who = if ($label) { ", holder '$label'" } elseif ([string]$Lease.sessionId -eq $CallerSessionId) { ', no holder label' } else { '' }
    return ("session {0} of {1} on {2}{3}, {4}, reason '{5}'" -f $session, $project, (Get-DeviceLeaseField $Lease 'host'), $who, $when, (Get-DeviceLeaseField $Lease 'reason'))
}

# True when the lease names a numeric owner pid that is no longer that owner: no such process runs, or a
# recycled pid took its place (a process that started after the lease was written cannot be the process that
# wrote it, the S2577 bound). False when the lease names no pid or the owner process is still that owner;
# every doubt keeps the lease, so this signal alone never removes one.
function Test-DeviceLeaseOwnerProcessGone($Lease) {
    # `pid` is only the process that wrote the file; when the owner is named beside it, that one decides.
    $owner = Get-DeviceLeaseOwnerProcess $Lease
    if ($owner -cne 'none') { return ($owner -ceq 'dead') }
    $ticketPid = 0
    try { $ticketPid = [int](Get-DeviceLeaseField $Lease 'pid') } catch { $ticketPid = 0 }
    if ($ticketPid -le 0) { return $false }
    $process = $null
    try {
        # native-guard: per-lease owner pid check
        $process = [Diagnostics.Process]::GetProcessById($ticketPid)
        $started = $process.StartTime
    }
    catch [ArgumentException] { return $true }
    catch { return $false }
    finally { if ($null -ne $process) { $process.Dispose() } }
    $claimed = ConvertTo-DeviceLeaseMs (Get-DeviceLeaseField $Lease 'claimedAt')
    if ($claimed -and $started) {
        try {
            $written = [DateTimeOffset]::FromUnixTimeMilliseconds($claimed).LocalDateTime
            if ($started -gt $written.AddMinutes(1)) { return $true }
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
    if ([string]::IsNullOrWhiteSpace($SessionId) -or $SessionId -ceq 'owner-hold') { return @() }
    $dir = Get-DeviceLeaseDir
    # native-guard: per-verb lease store check
    if (-not [IO.Directory]::Exists($dir)) { return @() }
    $fileDo = Get-DeviceLeaseFileDo
    if ($null -ne $fileDo) {
        $answer = Invoke-DeviceLeaseFileDoOwnerRelease $fileDo $SessionId
        if ($null -ne $answer) { return @($answer.released) }
    }
    $null = Invoke-DeviceLeaseClaimMutex {
        # native-guard: per-verb lease store listing
        foreach ($file in @([IO.DirectoryInfo]::new($dir).GetFiles('*.json'))) {
            $lease = Read-DeviceLease $file.FullName
            if ($null -eq $lease -or [string]$lease.sessionId -cne $SessionId) { continue }
            Remove-DeviceLeaseFile $file.FullName
            $released.Add([string]$lease.id)
        }
    }
    return @($released)
}

# The owner's own hold on a target: a lease written by hand under the session id 'owner-hold'. It means "do not touch",
# so a tool that would contact the target, even read-only, asks this first. Returns the lease, or $null.
function Get-DeviceOwnerHold([string]$Id) {
    $path = Get-DeviceLeasePath $Id
    # native-guard: per-verb lease store check
    if (-not [IO.File]::Exists($path)) { return $null }
    $lease = Read-DeviceLease $path
    if ($null -eq $lease -or [string]$lease.sessionId -ne 'owner-hold') { return $null }
    return $lease
}

# Drops a lease whose session went quiet, or that passed the absolute ceiling whatever its liveness (a transcript that
# keeps growing while the target was abandoned). 'undetermined' is skipped: it means THIS caller has no identity, so mine
# and theirs cannot be told apart and a removal would be a guess.
# Dropped at once: a lease whose named owner process is dead. Kept: an owner hold, a lease of another schema, and one whose
# owner process cannot be read. -Local keeps FileDO out, for a caller that holds the store lock.
function Invoke-DeviceLeaseSweep([switch]$Local) {
    $dir = Get-DeviceLeaseDir
    # native-guard: per-verb lease store check
    if (-not [IO.Directory]::Exists($dir)) { return @() }
    # native-guard: per-verb lease store listing
    $files = @([IO.DirectoryInfo]::new($dir).GetFiles('*.json'))
    if ($files.Count -eq 0) { return @() }
    $fileDo = if ($Local) { $null } else { Get-DeviceLeaseFileDo }
    if ($null -ne $fileDo) {
        $answer = Invoke-DeviceLeaseFileDoSweep $fileDo
        if ($null -ne $answer) { return @($answer.removed) }
    }
    $removed = [Collections.Generic.List[string]]::new()
    $timings = Get-AgentLockTimings -Name Device
    $null = Invoke-DeviceLeaseClaimMutex {
        foreach ($file in $files) {
            $lease = Read-DeviceLease $file.FullName
            if ($null -eq $lease -or -not [string]$lease.sessionId) {
                # A reader between the create and the write sees an empty file; only an old one is garbage.
                $file.Refresh()
                if ($file.Exists -and ((Get-Date) - $file.LastWriteTime).TotalSeconds -gt 60) {
                    Remove-DeviceLeaseFile $file.FullName
                    $removed.Add([IO.Path]::GetFileNameWithoutExtension($file.Name))
                }
                continue
            }
            if (Test-DeviceLeaseForeignSchema $lease) { continue }
            $liveness = Get-DeviceLeaseLiveness $lease $timings.SessionStaleMinutes
            if ($liveness -eq 'undetermined' -or [string]$lease.sessionId -ceq 'owner-hold') { continue }
            if ($liveness -eq 'foreign-live' -and (Get-DeviceLeaseOwnerProcess $lease) -ceq 'unknown') { continue }
            $drop = $liveness -eq 'foreign-stale' -or (Get-DeviceLeaseAgeMinutes $lease) -gt $timings.TicketCeilingMinutes
            if (-not $drop -and $liveness -eq 'foreign-live' -and (Test-DeviceLeaseOwnerProcessGone $lease)) {
                # The owner process is gone but its last heartbeat is still fresh, so liveness alone keeps the
                # lease for the full clock. Drop it once nothing fresh has been seen for the dead-owner grace.
                $quiet = Get-AgentOwnerQuietMinutes -SessionId ([string]$lease.sessionId) `
                    -TranscriptPath ([string]$lease.transcriptPath) -LastSeenAt $lease.lastSeenAt
                $drop = $null -ne $quiet -and $quiet -gt $script:DeviceDeadOwnerGraceMinutes
            }
            if (-not $drop) { continue }
            Remove-DeviceLeaseFile $file.FullName
            $removed.Add([string]$lease.id)
        }
    }
    return @($removed)
}

# A lease of a later format: neither swept nor released here. A file without the field is an old one.
function Test-DeviceLeaseForeignSchema($Lease) {
    $schema = Get-DeviceLeaseField $Lease 'schema'
    return ($null -ne $schema -and [string]$schema -cne '1')
}

function Get-DeviceLeases([string]$Holder = '') {
    $Holder = Resolve-DeviceLeaseHolder $Holder
    $dir = Get-DeviceLeaseDir
    $out = [Collections.Generic.List[object]]::new()
    # native-guard: per-verb lease store check
    if (-not [IO.Directory]::Exists($dir)) { return @() }
    $timings = Get-AgentLockTimings -Name Device
    # native-guard: per-verb lease store listing
    foreach ($file in @([IO.DirectoryInfo]::new($dir).GetFiles('*.json'))) {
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
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($payload | ConvertTo-Json -Depth 4 -Compress))
    # native-guard: atomic small lease file create inside store lock
    $stream = [IO.FileStream]::new($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $stream.Write($bytes, 0, $bytes.Length) }
    finally { $stream.Dispose() }
}

# Every verb a session runs refreshes the leases its holder owns, so a holder that is plainly active is never judged
# gone. Write-then-rename, best effort: a missed refresh costs a delay, never a stuck target.
function Update-DeviceLeaseHeartbeat([string]$SessionId, [string]$Holder = '') {
    $dir = Get-DeviceLeaseDir
    # native-guard: per-verb lease store check
    if (-not [IO.Directory]::Exists($dir)) { return }
    # native-guard: per-verb lease store listing
    $own = @(foreach ($file in @([IO.DirectoryInfo]::new($dir).GetFiles('*.json'))) {
            $lease = Read-DeviceLease $file.FullName
            if ($null -ne $lease -and (Test-DeviceLeaseOwner $lease $SessionId $Holder)) { $file.FullName }
        })
    if ($own.Count -eq 0) { return }
    $fileDo = Get-DeviceLeaseFileDo
    try { if ($null -ne $fileDo -and (Invoke-DeviceLeaseFileDoRenew $fileDo $SessionId $Holder)) { return } }
    catch { return }
    # Read again under the store lock Release takes too: a write after a parallel process of this session removed the
    # file would bring the released lease back.
    try {
        $null = Invoke-DeviceLeaseClaimMutex -TimeoutMs 2000 -ScriptBlock {
            foreach ($file in $own) {
                $lease = Read-DeviceLease $file
                if ($null -eq $lease -or -not (Test-DeviceLeaseOwner $lease $SessionId $Holder)) { continue }
                $tmp = "$file.$PID.$([guid]::NewGuid().ToString('N').Substring(0, 8)).tmp"
                try {
                    $lease | Add-Member -NotePropertyName 'lastSeenAt' -NotePropertyValue ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) -Force
                    # native-guard: atomic small lease heartbeat inside store lock
                    [IO.File]::WriteAllText($tmp, ($lease | ConvertTo-Json -Depth 4 -Compress), [Text.UTF8Encoding]::new($false))
                    try {
                        # native-guard: atomic small lease heartbeat inside store lock
                        [IO.File]::Replace($tmp, $file, $null)
                    }
                    catch {
                        # native-guard: atomic small lease heartbeat inside store lock
                        [IO.File]::Move($tmp, $file, $true)
                    }
                }
                catch { }
                finally {
                    # native-guard: atomic small lease heartbeat inside store lock
                    if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
                }
            }
        }
    }
    catch { }
}

# One key: claimed, already-mine, or lost (with the holder's record).
function Request-DeviceLease([string]$Id, [string]$SessionId, [string]$Reason, [string]$Project, [string]$Holder = '') {
    $dir = Get-DeviceLeaseDir
    # native-guard: per-claim lease store setup inside mutex
    if (-not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    $path = Get-DeviceLeasePath $Id
    # native-guard: per-verb lease store check
    if ([IO.File]::Exists($path)) {
        $existing = Read-DeviceLease $path
        if ($null -ne $existing -and [string]$existing.id -ieq $Id -and (Test-DeviceLeaseOwner $existing $SessionId $Holder)) { return @{ state = 'already-mine'; id = $Id; holder = $existing } }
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

# The answers of Claim and Release, one builder each for the FileDO path and the local path.
function New-DeviceClaimWonResult([string[]]$Ids, [string]$State, [string]$SessionId) {
    $text = if ($State -eq 'claimed') { 'device-lease: claimed ' + ($Ids -join ', ') + '.' } else { 'device-lease: ' + ($Ids -join ', ') + ' already held by this session.' }
    return (New-DeviceLeaseResult 0 $State $text ([pscustomobject]@{ outcome = $State; id = $Ids[0]; ids = @($Ids); sessionId = $SessionId }))
}

# $Lost: @{ id; holder = <lease record or $null>; slotBlock = <the emulator cap verdict> } per key, the first one named.
function New-DeviceClaimLostResult([object[]]$Lost, [string]$SessionId) {
    $first = $Lost[0]
    if ($first.ContainsKey('slotBlock') -and $null -ne $first.slotBlock) {
        $block = $first.slotBlock
        $firstOther = if (@($block.others).Count -gt 0) { $block.others[0] } else { $null }
        $ownHolds = @(if ($block.PSObject.Properties['ownHolds']) { $block.ownHolds })
        $text = if ($ownHolds.Count -gt 0) {
            "device-lease: this session runs one emulator at a time and already has $($block.summary). Run them one after another: give it back first (device-lease.ps1 -Verb Release -Id $($ownHolds -join ',') shuts it down), then boot the next. Only a phone and a watch run together, while no other session holds a slot."
        }
        else { "device-lease: emulator slot full ($($block.held)/$($block.cap) in use by $($block.summary)). Wait for a slot or defer the device stage." }
        return (New-DeviceLeaseResult 3 'emulator-slot' $text ([pscustomobject]@{
                    outcome      = 'emulator-slot'
                    id           = $first.id
                    ids          = @($Lost | ForEach-Object { $_.id })
                    heldBy       = $(if ($null -ne $firstOther) { [string]$firstOther.sessionId } else { '' })
                    project      = $(if ($null -ne $firstOther) { [string]$firstOther.project } else { '' })
                    heldByHolder = $(if ($null -ne $firstOther) { [string]$firstOther.holder } else { '' })
                    heldCount    = $block.held
                    cap          = $block.cap
                    slotHolders  = @(@($block.others | ForEach-Object { [string]$_.id }) + $ownHolds)
                    ownHolds     = @($ownHolds)
                }))
    }
    $holderText = if ($null -ne $first.holder) { Format-DeviceLeaseHolder $first.holder $SessionId } else { 'a session that could not be read' }
    $names = ($Lost | ForEach-Object { $_.id }) -join ', '
    $text = "device-lease: $names held by $holderText. Take a different target or defer the device stage; do not wait for it and do not touch it."
    $heldBy = if ($null -ne $first.holder) { [string]$first.holder.sessionId } else { 'unknown' }
    $heldProject = if ($null -ne $first.holder) { [string]$first.holder.project } else { '' }
    $heldLabel = if ($null -ne $first.holder) { Get-DeviceLeaseHolderLabel $first.holder } else { '' }
    return (New-DeviceLeaseResult 3 'claim-lost' $text ([pscustomobject]@{ outcome = 'claim-lost'; id = $first.id; ids = @($Lost | ForEach-Object { $_.id }); heldBy = $heldBy; project = $heldProject; heldByHolder = $heldLabel }))
}

# $Answer: @{ released; absent; refused = @(@{ id; sessionId; holder }) }. A refused lease of the caller's own session is
# another holder's; any other one is a live session's or the owner's hold.
function New-DeviceReleaseResult($Answer, [string]$SessionId) {
    $sibling = @($Answer.refused | Where-Object { $_.sessionId -ceq $SessionId })
    $foreign = @($Answer.refused | Where-Object { $_.sessionId -cne $SessionId })
    $data = [pscustomobject]@{ outcome = ''; released = @($Answer.released); refused = @(@($foreign) + @($sibling) | ForEach-Object { $_.id }); absent = @($Answer.absent) }
    if (@($data.refused).Count -gt 0) {
        $data.outcome = 'release-refused'
        $why = [Collections.Generic.List[string]]::new()
        if ($foreign.Count -gt 0) { $why.Add((@($foreign | ForEach-Object { $_.id }) -join ', ') + ' - a live session owns it') }
        foreach ($row in $sibling) {
            $who = if ($row.holder) { "holder '$($row.holder)' of this session owns it" } else { 'this session holds it with no holder label' }
            $why.Add("$($row.id) - $who")
        }
        if ($sibling.Count -gt 0) { $data | Add-Member -NotePropertyName 'heldByHolder' -NotePropertyValue $sibling[0].holder }
        return (New-DeviceLeaseResult 4 'release-refused' ('device-lease: refusing to release ' + ($why -join '; ') + '.') $data)
    }
    $data.outcome = if (@($data.released).Count -gt 0) { 'released' } else { 'absent' }
    $text = if (@($data.released).Count -gt 0) { 'device-lease: released ' + ($data.released -join ', ') + '.' } else { 'device-lease: ' + ($data.absent -join ', ') + ' holds no lease.' }
    return (New-DeviceLeaseResult 0 $data.outcome $text $data)
}

# The local release: what the caller owns and what is stale goes, the rest is refused with its owner.
function Remove-DeviceLeasesLocal([string[]]$Ids, [string]$SessionId, [string]$Holder) {
    $answer = @{ released = [Collections.Generic.List[string]]::new(); absent = [Collections.Generic.List[string]]::new(); refused = [Collections.Generic.List[object]]::new() }
    # native-guard: per-verb lease store check
    if (-not [IO.Directory]::Exists((Get-DeviceLeaseDir))) { $answer.absent.AddRange($Ids); return $answer }
    $timings = Get-AgentLockTimings -Name Device
    $null = Invoke-DeviceLeaseClaimMutex {
        foreach ($key in $Ids) {
            $path = Get-DeviceLeasePath $key
            # native-guard: per-key Release loop (~20 ms/call vs <0.01 ms native)
            if (-not [IO.File]::Exists($path)) { $answer.absent.Add($key); continue }
            $lease = Read-DeviceLease $path
            if ($null -eq $lease) {
                # Unreadable: garbage when old, a claim being written when fresh.
                $gone = ([DateTime]::UtcNow - [IO.File]::GetLastWriteTimeUtc($path)).TotalSeconds -gt 60 # native-guard: same loop
            }
            elseif ([string]$lease.id -ine $key -or (Test-DeviceLeaseForeignSchema $lease)) { $gone = $false }
            else { $gone = (Test-DeviceLeaseOwner $lease $SessionId $Holder) -or (Get-DeviceLeaseLiveness $lease $timings.SessionStaleMinutes) -in 'foreign-stale', 'undetermined' }
            if (-not $gone) {
                $answer.refused.Add(@{ id = $key; sessionId = [string](Get-DeviceLeaseField $lease 'sessionId'); holder = $(if ($null -ne $lease) { Get-DeviceLeaseHolderLabel $lease } else { '' }) })
                continue
            }
            Remove-DeviceLeaseFile $path
            $answer.released.Add($key)
        }
    }
    return $answer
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
    # native-guard: per-verb lease store check
    if (-not [IO.File]::Exists($NodeMap)) {
        return @{ ok = $false; ids = @(); outcome = 'bad-node-map'; message = "device-lease: node map not found: $NodeMap" }
    }
    try {
        # native-guard: small node map JSON read
        $raw = [IO.File]::ReadAllText($NodeMap)
        if ($raw.Length -gt 0 -and $raw[0] -eq [char]0xFEFF) { $raw = $raw.Substring(1) }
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
        [string]$Holder = '',
        # A claim that only shuts its target down takes no emulator slot (TASK-FLOW 0.99 section 74 item B).
        [switch]$Uncapped,
        # The host a `boot` placed the emulator on; empty = the remote record says.
        [ValidateSet('', 'local', 'remote')][string]$EmulatorSide = ''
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
            $wantsEmulator = @($ids | Where-Object { Test-DeviceEmulatorLeaseKey $_ }).Count -gt 0
            $isCapped = $wantsEmulator -and -not $Uncapped -and (Test-DeviceLeaseAgentCaller)
            # Read FileDO resources BEFORE entering the global claim mutex.
            $filedoResSnap = if ($isCapped) { Get-DeviceFileDoResourcesSnapshot } else { $null }
            $project = Get-DeviceLeaseProject
            $fileDo = Get-DeviceLeaseFileDo $ids
            if ($null -ne $fileDo) {
                # The mutex alone: the emulator cap is counted and the lease taken as one step among the harness callers.
                $answer = Invoke-DeviceLeaseClaimMutex -NoStoreLock -ScriptBlock {
                    $blocked = [Collections.Generic.List[object]]::new()
                    if ($isCapped) {
                        [void](Invoke-DeviceLeaseSweep)
                        $fresh = @($ids | Where-Object { (Test-DeviceEmulatorLeaseKey $_) -and -not (Test-DeviceLeaseAlreadyMine $_ $sessionId $Holder) })
                        # With -Any one key is taken, so each is judged alone; else they are taken together, in order.
                        for ($n = 0; $n -lt $fresh.Count; $n++) {
                            $together = @(if ($Any) { $fresh[$n] } else { $fresh[0..$n] })
                            $block = Get-DeviceEmulatorSlotBlock -SessionId $sessionId -Holder $Holder -ResourcesSnapshot $filedoResSnap -Keys $together -Side $EmulatorSide
                            if ($null -ne $block) { $blocked.Add(@{ id = $fresh[$n]; slotBlock = $block; holder = $null }) }
                        }
                    }
                    if ($blocked.Count -gt 0 -and -not $Any) { return (New-DeviceClaimLostResult @($blocked[0]) $sessionId) }
                    $open = @($ids | Where-Object { @($blocked | ForEach-Object { $_.id }) -notcontains $_ })
                    if ($open.Count -eq 0) { return (New-DeviceClaimLostResult @($blocked) $sessionId) }
                    $claim = Invoke-DeviceLeaseFileDoClaim -FileDo $fileDo -Ids $open -TakeAny ([bool]$Any) -SessionId $sessionId -Holder $Holder -Reason $Reason -Project $project
                    if ($null -eq $claim) { return $null }
                    if ($claim.state -ceq 'busy') {
                        $lost = @(@($blocked) + @($claim.busy))
                        $lost = @(foreach ($key in $ids) { $lost | Where-Object { $_.id -ieq $key } })
                        # Without -Any the local path stops at the first held key and names that one.
                        return (New-DeviceClaimLostResult $(if ($Any) { $lost } else { @($lost[0]) }) $sessionId)
                    }
                    return (New-DeviceClaimWonResult $(if ($Any) { $claim.ids } else { $ids }) $claim.state $sessionId)
                }
                if ($null -ne $answer) { return $answer }
            }
            return (Invoke-DeviceLeaseClaimMutex {
                    [void](Invoke-DeviceLeaseSweep -Local)
                    $lost = [Collections.Generic.List[object]]::new()
                    $took = [Collections.Generic.List[string]]::new()
                    foreach ($key in $ids) {
                        $r = $null
                        if ($isCapped -and (Test-DeviceEmulatorLeaseKey $key) -and -not (Test-DeviceLeaseAlreadyMine $key $sessionId $Holder)) {
                            $block = Get-DeviceEmulatorSlotBlock -SessionId $sessionId -Holder $Holder -ResourcesSnapshot $filedoResSnap -Keys @($key) -Side $EmulatorSide
                            if ($null -ne $block) { $r = @{ state = 'lost'; id = $key; slotBlock = $block; holder = $null } }
                        }
                        if ($null -eq $r) { $r = Request-DeviceLease $key $sessionId $Reason $project $Holder }
                        if ($r.state -eq 'lost') {
                            $lost.Add($r)
                            if ($Any) { continue } else { break }
                        }
                        if ($Any) { return (New-DeviceClaimWonResult @($key) $r.state $sessionId) }
                        if ($r.state -eq 'claimed') { $took.Add($key) }
                    }
                    if ($lost.Count -eq 0) {
                        return (New-DeviceClaimWonResult $ids $(if ($took.Count -gt 0) { 'claimed' } else { 'already-mine' }) $sessionId)
                    }
                    # All or nothing: what this call took is given back, so half a set never stays held.
                    foreach ($key in $took) { Remove-DeviceLeaseFile (Get-DeviceLeasePath $key) }
                    return (New-DeviceClaimLostResult @($lost) $sessionId)
                })
        }
        'Release' {
            if (-not [string]::IsNullOrWhiteSpace($OwnerSessionId)) {
                if ($OwnerSessionId -ceq 'owner-hold') {
                    return (New-DeviceLeaseResult 4 'release-refused' 'device-lease: refusing to release an owner hold; only the owner takes it off.' ([pscustomobject]@{ outcome = 'release-refused'; released = @(); refused = @(); absent = @() }))
                }
                $released = @(Remove-DeviceLeasesForSession -SessionId $OwnerSessionId)
                $forced = if ($released.Count -gt 0) { 'released' } else { 'absent' }
                $data = [pscustomobject]@{ outcome = $forced; released = $released; refused = @(); absent = @() }
                $text = if ($released.Count -gt 0) { 'device-lease: released ' + ($released -join ', ') + ' of the finished session.' } else { 'device-lease: the finished session holds no lease.' }
                return (New-DeviceLeaseResult 0 $forced $text $data)
            }
            if ($All) {
                $mine = @(Get-DeviceLeases -Holder $Holder | Where-Object { $_.mine } | ForEach-Object { $_.id })
                $ids = @(Split-DeviceLeaseIds @($ids + $mine))
            }
            if ($ids.Count -eq 0) {
                $whose = if ($Holder) { "holder '$Holder' of this session" } else { 'this session' }
                if ($All) { return (New-DeviceLeaseResult 0 'absent' "device-lease: $whose holds no lease." ([pscustomobject]@{ outcome = 'absent'; released = @(); refused = @() })) }
                return (New-DeviceLeaseResult 1 'no-id' 'device-lease: -Id or -All is required for Release.' $null)
            }
            $fileDo = Get-DeviceLeaseFileDo $ids
            $answer = if ($null -ne $fileDo) { Invoke-DeviceLeaseFileDoRelease $fileDo $ids $sessionId $Holder } else { $null }
            if ($null -eq $answer) { $answer = Remove-DeviceLeasesLocal $ids $sessionId $Holder }
            return (New-DeviceReleaseResult $answer $sessionId)
        }        'List' {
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
