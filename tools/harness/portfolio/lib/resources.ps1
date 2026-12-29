# Machine-wide exclusive resources of the robots (TASK-FLOW rule 62; S0016 R65, decision D17 of 2026-11-10: build 3,
# emulator 1; device takes no token and, since TASK-FLOW 0.21, is offered to a robot like any other level).
#
# Dot-source this file after paths.ps1, ledger-watch.ps1 and loop.ps1; it defines functions only, sets no preference and
# prints nothing.
#
#   Get-PqTicketVerify -RepoPath <dir> -TicketId <id> [-Snapshots <hashtable>] [-RepoKey <key>]
#       edit | build | emulator | device | stage from the spec's `**Verify:** <level> - <reason>` line within its first 40 lines.
#       TASK-FLOW 0.60 rule 62: absent line defaults to `edit` between releases, and to `build` for release-type tickets
#       (ledger `type` equals `release`, ledger `tags` contains `release`, or spec first 40 lines carry `**Type:** release`).
#       An explicit `**Verify:**` line always wins; an explicit value outside the table counts as `build`.
#       When -Snapshots is supplied, reuses cached ledger metadata and spec text (xrepo `spec|<path>`, cached `verifyHead|<path>`,
#       or a text held by Add-SzaFileDoTextCache) instead of re-reading disk per candidate.
#   Get-PqLiveResourceSnapshot -Registry <reg> [-TimeoutSeconds 10]
#       read-only live snapshot of build, emulator, and stage token counts (without -ClearStale and never taking Invoke-PqStateLock),
#       dynamic caps (registry.resources and Get-PqStageKeys), and at most one Get-PqDeviceLeases call when <root>\devices has *.json.
#   Test-PqResourceAvailable -Snapshot <snap> -Verify <level>
#       checks Get-PqVerifyTokens against a Get-PqLiveResourceSnapshot result; edit and device always return ok=$true.
#   Get-PqLaunchVerify -Verify <level>  -> 'stage' or 'edit', the level the dispatcher requests and filters at launch
#   Get-PqVerifyTokens -Verify <level>
#       the tokens that level takes: edit none, build `build`, emulator `build` and `emulator`; device none (the pass does the work and parks the ticket in BlockNeedUserTest), stage `stage`.
#   Get-PqStageKeys
#       the lease keys of the stages of <root>\stage.json (or SZA_STAGE_CONFIG); none without a readable file. Their
#       number is the capacity of `stage`, and a live lease on one of them counts as held (TASK-FLOW 0.78 section 54).
#   Get-PqResourceHeld -Token <build|emulator|stage> [-ClearStale]
#       the live token files (and, with -ClearStale, the dead owners' files removed first, returned in .stale).
#   Request-PqResources -Registry -RepoKey -TicketId -Verify -PassId
#       @{ ok; held = @(tokens taken); why; resource; heldCount; cap; stale; counts } - all tokens or none: a token is a file
#       <root>\resources\<token>\<repo>__<id>.json with token, repo, id, pid, procStart, pass, at; the count of files is
#       the number held; the check and the writes are one state transaction, so two workers cannot both take the last one.
#       counts is @{ <token> = @{ held; cap } } for every token looked at - after the take on success - so an event of one
#       token reports that token's own count (rule 62).
#   Remove-PqResources -RepoKey -TicketId
#       release every token that ticket holds (also the dispatcher's own, whenever it ends).
#
# Device leases (TASK-FLOW 0.41 section 19; canon TESTING_AND_QA section 4). A session of any project that drives a phone,
# a watch or an emulator holds a lease in <root>\devices, written by tools/harness/devices/device-lease.ps1. The dispatcher
# only reads them, through that tool, so the judgement of who is alive stays in one place:
#   Get-PqDeviceLeaseDir
#       <root>\devices; never created here, nothing is written there.
#   Test-PqEmulatorLeaseKey <key>
#       avd:<name> or emulator-<port>: the keys that name an emulator.
#   Get-PqDeviceLeases [-EmulatorOnly] [-TimeoutSeconds 20]
#       @{ ok; why; leases } - the live leases: id, project, sessionId, reason, ageMinutes, lastSeenMinutes, liveness
#       (the tool's `Status -Json`, which also sweeps the stale ones, as every verb of that tool does). A store with no lease
#       file is answered from the directory listing, with no child process. A tool that is missing, fails or is silent past
#       the timeout answers ok false and no leases: the lease is advisory, and a dispatcher that cannot read it goes on.
#   An `emulator` request counts the larger of its token files and the live emulator leases as held: a robot's own lease
#   and its own token are one emulator. `build` and `device` read no lease.

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-SzaFunction Get-SzaFileDoTextLines)) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')
}
function Import-PqFileDoSession {
    if (-not (Test-SzaFunction Get-SzaFileDoSessionResources)) {
        $szaSessionLib = Join-Path $PSScriptRoot '..\..\lib\filedo-session.ps1'
        if ([IO.File]::Exists($szaSessionLib)) { . $szaSessionLib } # native-guard: lazy load of optional session helper
    }
}
$script:PqVerifyLevels = @('edit', 'build', 'emulator', 'device', 'stage')
$script:PqResourcesSupportCache = $null

function Test-PqTicketIsRelease {
    param($Ticket, [string[]]$HeaderLines = @())
    if ($null -ne $Ticket) {
        $t = Get-PqLwText $Ticket 'type'
        if ($t -and $t.Trim() -ieq 'release') { return $true }
        $tags = Get-PqLwField $Ticket 'tags'
        if ($null -ne $tags) {
            foreach ($tag in @($tags)) {
                if ($tag -is [string] -and $tag.Trim() -ieq 'release') { return $true }
            }
        }
    }
    foreach ($line in @($HeaderLines)) {
        if ($line -match '^\*\*Type:\*\*\s*release(?:\b|$)') { return $true }
    }
    return $false
}

function Get-PqTicketVerify {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$TicketId,
        [hashtable]$Snapshots = $null,
        [string]$RepoKey = ''
    )
    $ticket = $null
    $headerLines = @()
    try {
        $snap = $null
        $normRepo = try { [IO.Path]::GetFullPath($RepoPath).TrimEnd('\', '/') } catch { $RepoPath.TrimEnd('\', '/') }
        $cacheKey = if ($RepoKey) { $RepoKey } else { "verifySnap|$normRepo" }
        $isUsableSnap = {
            param($Candidate)
            if ($null -eq $Candidate -or $Candidate -is [string] -or $Candidate -is [ValueType] -or $Candidate -is [Collections.IDictionary]) { return $false }
            $pComplete = $Candidate.PSObject.Properties['complete']
            $pTickets = $Candidate.PSObject.Properties['tickets']
            return ($null -ne $pComplete -and $pComplete.Value -eq $true -and $null -ne $pTickets -and $null -ne $pTickets.Value)
        }
        if ($null -ne $Snapshots) {
            foreach ($lookupKey in @($RepoKey, $RepoPath, $normRepo, "verifySnap|$normRepo")) {
                if (-not $lookupKey -or -not $Snapshots.ContainsKey($lookupKey)) { continue }
                $cand = $Snapshots[$lookupKey]
                if (& $isUsableSnap $cand) { $snap = $cand; break }
            }
            if ($null -eq $snap) {
                foreach ($cand in $Snapshots.Values) {
                    if (-not (& $isUsableSnap $cand)) { continue }
                    $pRoot = $cand.PSObject.Properties['root']
                    if ($null -ne $pRoot -and $pRoot.Value -and ([string]$pRoot.Value).TrimEnd('\', '/') -ieq $normRepo) {
                        $snap = $cand
                        break
                    }
                }
            }
        }
        if ($null -eq $snap) {
            $snap = Get-PqLedgerSnapshot -RepoPath $RepoPath
            if ($null -ne $Snapshots -and (& $isUsableSnap $snap)) {
                $Snapshots[$cacheKey] = $snap
            }
        }
        if (-not $snap.tickets.Contains($TicketId)) {
            $pAliases = $snap.PSObject.Properties['aliases']
            if ($null -ne $pAliases -and $pAliases.Value -is [Collections.IDictionary] -and ([Collections.IDictionary]$pAliases.Value).Contains($TicketId)) {
                $TicketId = [string]$pAliases.Value[$TicketId]
            }
        }
        if (-not $snap.tickets.Contains($TicketId)) { return 'edit' }
        $ticket = $snap.tickets[$TicketId]
        $file = [string]$ticket.file
        if ($file) {
            $spec = Resolve-PqRepoPathValue $snap.root $file
            $specCacheKey = "spec|$spec"
            $headCacheKey = "verifyHead|$spec"
            $gotHeader = $false
            if ($null -ne $Snapshots -and $Snapshots.ContainsKey($specCacheKey)) {
                $headerLines = @(([string]$Snapshots[$specCacheKey] -split "`r?`n") | Select-Object -First 40)
                $gotHeader = $true
            }
            elseif ($null -ne $Snapshots -and $Snapshots.ContainsKey($headCacheKey)) {
                $headerLines = @($Snapshots[$headCacheKey])
                $gotHeader = $true
            }
            elseif ((Test-SzaFunction Get-SzaFileDoStoredText) -and (Test-SzaFunction ConvertTo-SzaFileDoFullPath) -and (Test-SzaFunction ConvertTo-SzaFileDoLines)) {
                $stored = Get-SzaFileDoStoredText (ConvertTo-SzaFileDoFullPath $spec)
                if ($null -ne $stored) {
                    $headerLines = [string[]]@((ConvertTo-SzaFileDoLines $stored.Text) | Select-Object -First 40)
                    if ($null -ne $Snapshots) {
                        $Snapshots[$headCacheKey] = $headerLines
                    }
                    $gotHeader = $true
                }
            }
            if (-not $gotHeader -and (Test-SzaFileDoPath -Path $spec -PathType Leaf -DotNet)) {
                $headerLines = @(Get-SzaFileDoTextLines -Path $spec -Head 40)
                if ($null -ne $Snapshots) {
                    $Snapshots[$headCacheKey] = $headerLines
                }
            }
            foreach ($line in $headerLines) {
                if ($line -match '^\*\*Verify:\*\*\s*([A-Za-z]+)') {
                    $level = $Matches[1].ToLowerInvariant()
                    if ($script:PqVerifyLevels -ccontains $level) { return $level }
                    return 'build'
                }
            }
        }
    }
    catch { }
    if (Test-PqTicketIsRelease -Ticket $ticket -HeaderLines $headerLines) { return 'build' }
    return 'edit'
}

function Get-PqVerifyTokens([string]$Verify) {
    switch ($Verify) {
        'edit' { return [string[]]@() }
        'emulator' { return [string[]]@('build', 'emulator') }
        'device' { return [string[]]@() }
        'stage' { return [string[]]@('stage') }
        default { return [string[]]@('build') }
    }
}

# TASK-FLOW 0.91 section 66: what the dispatcher takes before it launches a pass. `build` is held only while a command
# runs and `emulator` from the device claim, so `stage` is the one level that still gates a launch.
function Get-PqLaunchVerify([string]$Verify) {
    if ($Verify -ceq 'stage') { return 'stage' }
    return 'edit'
}

function Get-PqResourceTokenDir([string]$Token) { return (Join-Path (Get-PqPath -Kind resources) $Token) }

function Get-PqDeviceLeaseDir { return (Join-Path (Get-PqRoot) 'devices') }

function Test-PqEmulatorLeaseKey([string]$Id) { return ($Id -cmatch '^(avd:|emulator-)') }

function Test-PqResourcesFileDoSupported {
    param([string]$FileDoPath = '')
    Import-PqFileDoSession
    if (-not (Test-SzaFunction Get-SzaFileDoSessionResources) -or -not (Test-SzaFunction Test-SzaFileDoSessionResourcesSupported)) {
        return $false
    }
    if (Test-SzaFunction Test-PqFileDoSessionResourcesSupported) {
        return [bool](Test-PqFileDoSessionResourcesSupported -FileDoPath $FileDoPath)
    }
    $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
    if (-not $resolved.ok) { return $false }
    $exe = [string]$resolved.exe
    $ticks = 0L
    try { $ticks = [IO.File]::GetLastWriteTimeUtc($exe).Ticks } catch { $ticks = 0L }
    $disableFlag = [string][Environment]::GetEnvironmentVariable('FILEDO_CLI_DISABLE')
    $cacheKey = "$exe|$ticks|$disableFlag"
    if ($null -ne $script:PqResourcesSupportCache -and [string]$script:PqResourcesSupportCache.key -ceq $cacheKey) {
        return [bool]$script:PqResourcesSupportCache.supported
    }
    $probe = Test-SzaFileDoSessionResourcesSupported -FileDoPath $exe
    $supported = [bool]($probe.ok -and $probe.supported)
    $script:PqResourcesSupportCache = [pscustomobject]@{ key = $cacheKey; supported = $supported }
    return $supported
}

function Test-PqFileDoLeaseDirMatches {
    # -RequireNamed (a caller that wants the leases alone): false unless the settings file names this lease folder,
    # because FileDO then answers leasesStatus 'not-configured' after probing every device (CANONR-1475).
    param([string]$FileDoPath = '', [switch]$RequireNamed)
    try {
        $effectiveExe = if (-not [string]::IsNullOrWhiteSpace($FileDoPath)) { $FileDoPath } else { [string][Environment]::GetEnvironmentVariable('FILEDO_CLI_EXE') }
        if ($effectiveExe -and $effectiveExe.EndsWith('.ps1', [StringComparison]::OrdinalIgnoreCase)) { return $true }
        $cfgPath = ''
        $stateDir = [string][Environment]::GetEnvironmentVariable('FILEDO_STATE_DIR')
        if (-not [string]::IsNullOrWhiteSpace($stateDir)) {
            $cand = Join-Path $stateDir 'cli-settings.json'
            if ([IO.File]::Exists($cand)) { $cfgPath = $cand } # native-guard: fast config check
        }
        if (-not $cfgPath -and $env:LOCALAPPDATA) {
            $cand = Join-Path $env:LOCALAPPDATA 'FileDO\state\cli-settings.json'
            if ([IO.File]::Exists($cand)) { $cfgPath = $cand } # native-guard: fast config check
        }
        if (-not $cfgPath) { return (-not $RequireNamed) }
        # native-guard: fast config check
        $rawCfg = [IO.File]::ReadAllText($cfgPath)
        if ($rawCfg.Length -gt 0 -and $rawCfg[0] -eq [char]0xFEFF) { $rawCfg = $rawCfg.Substring(1) }
        $cfg = ConvertFrom-Json -InputObject $rawCfg -DateKind String
        $devices = Get-PqValue $cfg 'devices' $null
        if ($null -eq $devices) { return (-not $RequireNamed) }
        $configuredDir = ([string](Get-PqValue $devices 'leasesDir' '')).Trim()
        if (-not $configuredDir) { return (-not $RequireNamed) }
        $expectedDir = [IO.Path]::GetFullPath((Get-PqDeviceLeaseDir)).TrimEnd('\', '/')
        $actualDir = [IO.Path]::GetFullPath($configuredDir).TrimEnd('\', '/')
        return $actualDir.Equals($expectedDir, [StringComparison]::OrdinalIgnoreCase)
    }
    catch { return $true }
}

function ConvertFrom-PqFileDoResourceLeases {
    param(
        [AllowNull()]$Snapshot,
        [switch]$EmulatorOnly
    )
    if ($null -eq $Snapshot) { return @{ ok = $false; why = 'filedo-unknown'; leases = @(); source = 'filedo' } }
    Import-PqFileDoSession
    $snapOk = [bool](Get-SzaSessionProp -Object $Snapshot -Name 'ok' $false)
    $devStatus = ([string](Get-SzaSessionProp -Object $Snapshot -Name 'devicesStatus' '')).Trim()
    $leasesStatus = ([string](Get-SzaSessionProp -Object $Snapshot -Name 'leasesStatus' '')).Trim()
    if (-not $snapOk -or $devStatus -cne 'ok' -or $leasesStatus -cne 'ok') {
        return @{ ok = $false; why = 'filedo-unknown'; leases = @(); source = 'filedo' }
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $out = [Collections.Generic.List[object]]::new()
    $nowUtc = [DateTimeOffset]::UtcNow
    foreach ($dev in @(Get-SzaSessionProp -Object $Snapshot -Name 'devices' @())) {
        if ($null -eq $dev) { continue }
        $use = ([string](Get-SzaSessionProp -Object $dev -Name 'use' '')).Trim()
        if ($use -ceq 'unknown') {
            return @{ ok = $false; why = 'device-use-unknown'; leases = @(); source = 'filedo' }
        }
        $leaseObj = Get-SzaSessionProp -Object $dev -Name 'lease' $null
        if ($use -cne 'in-use' -and ($null -eq $leaseObj -or $use -ceq 'free')) { continue }

        $leaseId = ([string](Get-SzaSessionProp -Object $leaseObj -Name 'id' '')).Trim()
        if (-not $leaseId) { $leaseId = ([string](Get-SzaSessionProp -Object $dev -Name 'leaseKey' '')).Trim() }
        if (-not $leaseId) { $leaseId = ([string](Get-SzaSessionProp -Object $dev -Name 'id' '')).Trim() }
        if (-not $leaseId) {
            $avd = ([string](Get-SzaSessionProp -Object $dev -Name 'avd' '')).Trim()
            if ($avd) { $leaseId = "avd:$avd" }
        }
        if (-not $leaseId) { $leaseId = ([string](Get-SzaSessionProp -Object $dev -Name 'serial' '')).Trim() }
        if (-not $leaseId) { $leaseId = ([string](Get-SzaSessionProp -Object $dev -Name 'name' '')).Trim() }
        if (-not $leaseId) { continue }

        $ownerAlive = ([string](Get-SzaSessionProp -Object $leaseObj -Name 'ownerProcessAlive' '')).Trim()
        $lastActAgeRaw = ConvertTo-SzaOptionalLong (Get-SzaSessionProp -Object $leaseObj -Name 'lastActivityAgeSeconds')
        if ($null -ne $lastActAgeRaw) {
            if ($ownerAlive -ceq 'no' -and $lastActAgeRaw -gt 600) { continue }
            if ($lastActAgeRaw -gt 2700) { continue }
        }
        if (-not $seen.Add($leaseId)) { continue }

        $ageMin = $null
        $claimedRaw = [string](Get-SzaSessionProp -Object $leaseObj -Name 'claimedAt' '')
        if ($claimedRaw) {
            $claimedDt = [DateTimeOffset]::MinValue
            if ([DateTimeOffset]::TryParse($claimedRaw, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$claimedDt)) {
                $ageMin = [Math]::Round([Math]::Max(0.0, ($nowUtc - $claimedDt.ToUniversalTime()).TotalMinutes), 1)
            }
        }
        $lastSeenMin = $null
        if ($null -ne $lastActAgeRaw) {
            $lastSeenMin = [Math]::Round([Math]::Max(0.0, ([double]$lastActAgeRaw / 60.0)), 1)
        }
        else {
            $lsRaw = [string](Get-SzaSessionProp -Object $leaseObj -Name 'lastSeenAt' '')
            if ($lsRaw) {
                $lsDt = [DateTimeOffset]::MinValue
                if ([DateTimeOffset]::TryParse($lsRaw, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$lsDt)) {
                    $lastSeenMin = [Math]::Round([Math]::Max(0.0, ($nowUtc - $lsDt.ToUniversalTime()).TotalMinutes), 1)
                }
            }
        }

        $pidRaw = ConvertTo-SzaOptionalLong (Get-SzaSessionProp -Object $leaseObj -Name 'pid')
        $out.Add([pscustomobject]@{
            id              = $leaseId
            project         = [string](Get-SzaSessionProp -Object $leaseObj -Name 'project' '')
            sessionId       = [string](Get-SzaSessionProp -Object $leaseObj -Name 'sessionId' '')
            holder          = [string](Get-SzaSessionProp -Object $leaseObj -Name 'holder' '')
            host            = [string](Get-SzaSessionProp -Object $leaseObj -Name 'host' '')
            pid             = $(if ($null -ne $pidRaw) { [int]$pidRaw } else { 0 })
            reason          = [string](Get-SzaSessionProp -Object $leaseObj -Name 'reason' '')
            ageMinutes      = $ageMin
            lastSeenMinutes = $lastSeenMin
            liveness        = 'foreign-live'
            source          = 'filedo'
        })
    }
    $live = @($out)
    if ($EmulatorOnly) { $live = @($live | Where-Object { Test-PqEmulatorLeaseKey ([string]$_.id) }) }
    return @{ ok = $true; why = $null; leases = $live; source = 'filedo' }
}

function Get-PqFileDoSlotHolders {
    param(
        [AllowNull()]$Snapshot,
        [Parameter(Mandatory)][string]$SlotName
    )
    if ($null -eq $Snapshot) { return @() }
    Import-PqFileDoSession
    if (-not [bool](Get-SzaSessionProp -Object $Snapshot -Name 'ok' $false)) { return @() }
    if (([string](Get-SzaSessionProp -Object $Snapshot -Name 'slotsStatus' '')).Trim() -cne 'ok') { return @() }
    foreach ($slotEntry in @(Get-SzaSessionProp -Object $Snapshot -Name 'slots' @())) {
        if ($null -eq $slotEntry) { continue }
        if (([string](Get-SzaSessionProp -Object $slotEntry -Name 'name' '')).Trim() -ceq $SlotName) {
            return @(Get-SzaSessionProp -Object $slotEntry -Name 'holders' @())
        }
    }
    return @()
}

# Counts live resource tokens, leases (for emulator/stage), and FileDO host slot holders
# deduplicated by sessionId (including live worker-*.json sessionId lookup for matching repo/id tokens).
function Get-PqUnifiedResourceHeldCount {
    param(
        [Parameter(Mandatory)][string]$Token,
        $LiveTokens = @(),
        $LeaseRecords = @(),
        $HostHolders = @()
    )
    $tokensList = @($LiveTokens | Where-Object { $null -ne $_ })
    $leasesList = @($LeaseRecords | Where-Object { $null -ne $_ })
    $holdersList = @($HostHolders | Where-Object { $null -ne $_ })

    $coveredSessionIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $tokenTicketKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($tok in $tokensList) {
        $sid = ([string](Get-PqValue $tok 'sessionId' '')).Trim()
        if ($sid) { [void]$coveredSessionIds.Add($sid) }
        $tRepo = ([string](Get-PqValue $tok 'repo' '')).Trim()
        $tId = ([string](Get-PqValue $tok 'id' '')).Trim()
        if ($tRepo -and $tId) { [void]$tokenTicketKeys.Add("${tRepo}:${tId}") }
    }
    foreach ($lr in $leasesList) {
        $lsid = ([string](Get-PqValue $lr 'sessionId' '')).Trim()
        if ($lsid) { [void]$coveredSessionIds.Add($lsid) }
    }
    if ($tokenTicketKeys.Count -gt 0 -and $holdersList.Count -gt 0) {
        $runDir = Join-Path (Get-PqRoot) 'run'
        if ([IO.Directory]::Exists($runDir)) { # native-guard: fast scan only when both tokens and host holders exist
            foreach ($wf in @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'worker-*.json' -IncludeHidden | ForEach-Object FullName)) {
                $ws = Read-PqState $wf
                if ($null -eq $ws -or -not (Test-PqStateOwner $ws)) { continue }
                $wRepo = ([string](Get-PqValue $ws 'repository' '')).Trim()
                $wTk = ([string](Get-PqValue $ws 'ticket' '')).Trim()
                if ($wRepo -and $wTk -and $tokenTicketKeys.Contains("${wRepo}:${wTk}")) {
                    $wsid = ([string](Get-PqValue $ws 'sessionId' '')).Trim()
                    if ($wsid) { [void]$coveredSessionIds.Add($wsid) }
                }
            }
        }
    }

    $base = if ($Token -ceq 'emulator' -or $Token -ceq 'stage') {
        [Math]::Max($tokensList.Count, $leasesList.Count)
    }
    else {
        $tokensList.Count
    }

    $extraHostCount = 0
    foreach ($h in $holdersList) {
        $hsid = ([string](Get-SzaSessionProp -Object $h -Name 'sessionId' '')).Trim()
        if (-not $hsid) { $hsid = ([string](Get-SzaSessionProp -Object $h -Name 'id' '')).Trim() }
        if ($hsid) {
            if ($coveredSessionIds.Contains($hsid)) { continue }
            [void]$coveredSessionIds.Add($hsid)
        }
        $extraHostCount++
    }
    return ($base + $extraHostCount)
}

function Get-PqDeviceLeases {
    param(
        [switch]$EmulatorOnly,
        [int]$TimeoutSeconds = 20,
        [AllowNull()]$ResourcesSnapshot = $null,
        [string]$FileDoPath = ''
    )
    # Step A: prefer FileDO session resources snapshot when ok (never fall back silently from an explicit ok snapshot).
    try {
        if ($null -ne $ResourcesSnapshot) {
            $conv = ConvertFrom-PqFileDoResourceLeases -Snapshot $ResourcesSnapshot -EmulatorOnly:$EmulatorOnly
            if ($conv.ok) { return $conv }
        }
        elseif ($TimeoutSeconds -gt 0 -and (Test-PqFileDoLeaseDirMatches -FileDoPath $FileDoPath -RequireNamed) -and (Test-PqResourcesFileDoSupported -FileDoPath $FileDoPath)) {
            $snap = Get-SzaFileDoSessionResources -FileDoPath $FileDoPath
            $conv = ConvertFrom-PqFileDoResourceLeases -Snapshot $snap -EmulatorOnly:$EmulatorOnly
            if ($conv.ok) { return $conv }
        }
    }
    catch { }

    # Step B: fallback to local device-lease.ps1 Status -Json.
    try {
        $dir = Get-PqDeviceLeaseDir
        if (-not [IO.Directory]::Exists($dir) -or [IO.Directory]::GetFiles($dir, '*.json').Length -eq 0) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            return @{ ok = $true; why = $null; leases = @(); source = 'device-lease' }
        }
        $tool = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\devices\device-lease.ps1'))
        if (-not [IO.File]::Exists($tool)) { return @{ ok = $false; why = 'tool-missing'; leases = @(); source = 'device-lease' } } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        # The picker's child runner starts the tool with the agent session variables removed (rule 29), so the reader never
        # speaks as the session that started the dispatcher and never refreshes that session's own leases by reading.
        # By both function and state (CANONR-0442, CANONR-0574): picker.ps1 keeps $script: state in the script scope
        # that loads it and its functions only in the loading scope.
        if (-not (Test-SzaFunction Invoke-PqRepoChild) -or $null -eq (Get-Variable -Name PqAgentSessionEnvPattern -Scope Script -ErrorAction Ignore)) { . (Join-Path $PSScriptRoot 'picker.ps1') }
        $child = Invoke-PqRepoChild -RepoPath (Get-PqHarnessRoot '') -Script $tool -Arguments @('-Verb', 'Status', '-Json') -TimeoutSeconds $TimeoutSeconds
        if ($child.timedOut) { return @{ ok = $false; why = 'timeout'; leases = @(); source = 'device-lease' } }
        if ($child.code -ne 0) { return @{ ok = $false; why = "exit-$($child.code)"; leases = @(); source = 'device-lease' } }
        $parsed = ConvertFrom-PqLastJsonLine ([string]$child.stdout) -Array
        if (-not $parsed.ok) { return @{ ok = $false; why = 'unreadable'; leases = @(); source = 'device-lease' } }
        # 'foreign-stale' is a lease whose session went quiet; anything the tool could not judge is kept, as the tool keeps it.
        $live = @(@($parsed.value) | Where-Object { $null -ne $_ -and [string]$_.liveness -cne 'foreign-stale' })
        if ($EmulatorOnly) { $live = @($live | Where-Object { Test-PqEmulatorLeaseKey ([string]$_.id) }) }
        return @{ ok = $true; why = $null; leases = $live; source = 'device-lease' }
    }
    catch { return @{ ok = $false; why = 'error'; leases = @(); source = 'device-lease' } }
}

function Get-PqStageKeys {
    try {
        $path = if ($env:SZA_STAGE_CONFIG) { $env:SZA_STAGE_CONFIG } else { Join-Path (Get-PqRoot) 'stage.json' }
        if (-not [IO.File]::Exists($path)) { return @() } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        $raw = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $path)
        $entries = if ($raw -isnot [array] -and $raw.PSObject.Properties['stages']) { @($raw.stages) } else { @($raw) }
        return @($entries | Where-Object { $null -ne $_ -and $_.PSObject.Properties['leaseKey'] } | ForEach-Object { [string]$_.leaseKey } | Where-Object { $_ })
    }
    catch { return @() }
}

# Callers hold the state lock when they clear, so a stale file is removed once.
function Get-PqResourceHeld {
    param([Parameter(Mandatory)][string]$Token, [switch]$ClearStale)
    $dir = Get-PqResourceTokenDir $Token
    $live = [Collections.Generic.List[object]]::new()
    $stale = [Collections.Generic.List[string]]::new()
    if ([IO.Directory]::Exists($dir)) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        foreach ($f in @(Get-SzaFileDoChildFiles -Path $dir -Filter '*.json' -IncludeHidden | ForEach-Object { $_.FullName })) {
            $s = Read-PqState $f
            $alive = ($null -ne $s) -and (Test-PqProcessAlive ([int](Get-PqValue $s 'pid' 0)) (Get-PqValue $s 'procStart'))
            if ($alive) { $live.Add($s); continue }
            if ($ClearStale) {
                Remove-SzaFileDoItem -Path $f -Permanent -NoUndo -IgnoreErrors
                $stale.Add([IO.Path]::GetFileNameWithoutExtension($f))
            }
            elseif ($null -ne $s) { $live.Add($s) }
        }
    }
    return @{ live = @($live); stale = @($stale) }
}

# Read-only snapshot of machine-wide resource tokens and device leases. Never takes Invoke-PqStateLock and never clears stale files.
function Get-PqLiveResourceSnapshot {
    param(
        [Parameter(Mandatory)]$Registry,
        [int]$TimeoutSeconds = 10,
        [AllowNull()]$ResourcesSnapshot = $null,
        [string]$FileDoPath = ''
    )
    $res = Get-PqValue $Registry 'resources'
    $buildCap = [int](Get-PqValue $res 'build' 3)
    $emuCap = [int](Get-PqValue $res 'emulator' 1)
    $stageKeys = @(Get-PqStageKeys)
    $stageCap = $stageKeys.Count

    $liveTokens = [ordered]@{ build = @(); emulator = @(); stage = @() }
    foreach ($t in @('build', 'emulator', 'stage')) {
        $h = Get-PqResourceHeld -Token $t
        $aliveList = [Collections.Generic.List[object]]::new()
        foreach ($s in @($h.live)) {
            if ($null -ne $s -and (Test-PqProcessAlive ([int](Get-PqValue $s 'pid' 0)) (Get-PqValue $s 'procStart'))) {
                $aliveList.Add($s)
            }
        }
        $liveTokens[$t] = @($aliveList)
    }

    $resSnap = $ResourcesSnapshot
    if ($null -eq $resSnap -and $TimeoutSeconds -gt 0 -and (Test-PqFileDoLeaseDirMatches -FileDoPath $FileDoPath) -and (Test-PqResourcesFileDoSupported -FileDoPath $FileDoPath)) {
        try { $resSnap = Get-SzaFileDoSessionResources -FileDoPath $FileDoPath } catch { $resSnap = $null }
    }

    $leaseRead = @{ ok = $true; why = $null; leases = @(); source = 'device-lease' }
    $leaseDir = Get-PqDeviceLeaseDir
    $hasLeaseFiles = [IO.Directory]::Exists($leaseDir) -and [IO.Directory]::GetFiles($leaseDir, '*.json').Length -gt 0 # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    $resSnapHasLeases = ($null -ne $resSnap) -and (Test-SzaFunction Get-SzaSessionProp) -and
        [bool](Get-SzaSessionProp -Object $resSnap -Name 'ok' $false) -and
        (([string](Get-SzaSessionProp -Object $resSnap -Name 'devicesStatus' '')).Trim() -ceq 'ok') -and
        (([string](Get-SzaSessionProp -Object $resSnap -Name 'leasesStatus' '')).Trim() -ceq 'ok')
    if ($resSnapHasLeases -or $hasLeaseFiles) {
        try {
            $leaseRead = Get-PqDeviceLeases -TimeoutSeconds $TimeoutSeconds -ResourcesSnapshot $resSnap -FileDoPath $FileDoPath
        }
        catch {
            $leaseRead = @{ ok = $false; why = 'error'; leases = @(); source = 'device-lease' }
        }
    }
    $leasesOk = [bool](Get-PqValue $leaseRead 'ok' $false)
    $leasesWhy = Get-PqValue $leaseRead 'why' $null
    $leasesSource = [string](Get-PqValue $leaseRead 'source' 'device-lease')
    $allLeases = @(@(Get-PqValue $leaseRead 'leases' @()) | Where-Object { $null -ne $_ })
    $emulatorLeaseRecords = @($allLeases | Where-Object { Test-PqEmulatorLeaseKey ([string](Get-PqValue $_ 'id' '')) })
    $stageLeaseRecords = @($allLeases | Where-Object { $stageKeys -contains ([string](Get-PqValue $_ 'id' '')) })
    $emulatorLeases = @($emulatorLeaseRecords | ForEach-Object { [string](Get-PqValue $_ 'id' '') } | Where-Object { $_ })
    $stageLeases = @($stageLeaseRecords | ForEach-Object { [string](Get-PqValue $_ 'id' '') } | Where-Object { $_ })

    $buildHolders = @(Get-PqFileDoSlotHolders -Snapshot $resSnap -SlotName 'build')
    $emuHolders = @(Get-PqFileDoSlotHolders -Snapshot $resSnap -SlotName 'emulator')

    $buildHeld = Get-PqUnifiedResourceHeldCount -Token 'build' -LiveTokens $liveTokens['build'] -HostHolders $buildHolders
    $emuHeld = Get-PqUnifiedResourceHeldCount -Token 'emulator' -LiveTokens $liveTokens['emulator'] -LeaseRecords $emulatorLeaseRecords -HostHolders $emuHolders
    $stageHeld = Get-PqUnifiedResourceHeldCount -Token 'stage' -LiveTokens $liveTokens['stage'] -LeaseRecords $stageLeaseRecords

    return @{
        at = [DateTimeOffset]::UtcNow
        tokens = [ordered]@{
            build    = @{ held = $buildHeld; cap = $buildCap; tokenCount = @($liveTokens['build']).Count; leaseCount = 0 }
            emulator = @{ held = $emuHeld; cap = $emuCap; tokenCount = @($liveTokens['emulator']).Count; leaseCount = $emulatorLeases.Count }
            stage    = @{ held = $stageHeld; cap = $stageCap; tokenCount = @($liveTokens['stage']).Count; leaseCount = $stageLeases.Count }
        }
        stageKeys = $stageKeys
        emulatorLeases = $emulatorLeases
        stageLeases = $stageLeases
        leasesOk = $leasesOk
        leasesWhy = $leasesWhy
        leasesSource = $leasesSource
    }
}

function Test-PqResourceAvailable {
    param(
        [Parameter(Mandatory)]$Snapshot,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Verify
    )
    $level = if ($Verify) { $Verify } else { 'edit' }
    $tokens = @(Get-PqVerifyTokens $level)
    if ($tokens.Count -eq 0) {
        return @{ ok = $true; resource = $null; held = 0; cap = 0; verify = $level; why = $null }
    }
    $tokenMap = Get-PqValue $Snapshot 'tokens'
    foreach ($t in $tokens) {
        $entry = Get-PqValue $tokenMap $t
        $defaultCap = if ($t -ceq 'build') { 3 } elseif ($t -ceq 'emulator') { 1 } else { 0 }
        $held = [int](Get-PqValue $entry 'held' 0)
        $cap = [int](Get-PqValue $entry 'cap' $defaultCap)
        if ($held -ge $cap) {
            return @{ ok = $false; resource = $t; held = $held; cap = $cap; verify = $level; why = 'resource' }
        }
    }
    return @{ ok = $true; resource = $null; held = 0; cap = 0; verify = $level; why = $null }
}

function Request-PqResources {
    param(
        [Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][string]$RepoKey, [Parameter(Mandatory)][string]$TicketId,
        [Parameter(Mandatory)][string]$Verify, [string]$PassId = '', [string]$SessionId = '',
        [AllowNull()]$ResourcesSnapshot = $null, [string]$FileDoPath = ''
    )
    $tokens = @(Get-PqVerifyTokens $Verify)
    if ($tokens.Count -eq 0) { return @{ ok = $true; held = @(); why = $null; resource = $null; heldCount = 0; cap = 0; stale = @() } }
    $res = Get-PqValue $Registry 'resources'
    # Read FileDO resources / device leases before the state transaction, never inside it (a child process under the lock
    # would hold every other worker). A lease that cannot be read is no lease.
    $resSnap = $ResourcesSnapshot
    if ($null -eq $resSnap -and (Test-PqFileDoLeaseDirMatches -FileDoPath $FileDoPath) -and (Test-PqResourcesFileDoSupported -FileDoPath $FileDoPath)) {
        try { $resSnap = Get-SzaFileDoSessionResources -FileDoPath $FileDoPath } catch { $resSnap = $null }
    }
    $leaseRead = @{ ok = $true; why = $null; leases = @() }
    if ($tokens -ccontains 'emulator') {
        try { $leaseRead = Get-PqDeviceLeases -EmulatorOnly -ResourcesSnapshot $resSnap -FileDoPath $FileDoPath } catch { $leaseRead = @{ ok = $false; why = 'error'; leases = @() } }
    }
    $emuLeaseRecords = @(@($leaseRead.leases) | Where-Object { $null -ne $_ })
    $leaseKeys = @($emuLeaseRecords | ForEach-Object { [string]$_.id })
    $stageKeys = @()
    $stageLeaseRecords = @()
    if ($tokens -ccontains 'stage') {
        $stageKeys = @(Get-PqStageKeys)
        try { $stageRead = Get-PqDeviceLeases -ResourcesSnapshot $resSnap -FileDoPath $FileDoPath } catch { $stageRead = @{ leases = @() } }
        $stageLeaseRecords = @(@($stageRead.leases) | Where-Object { $null -ne $_ -and $stageKeys -contains ([string]$_.id) })
    }
    $hostHoldersByToken = @{
        build    = @(Get-PqFileDoSlotHolders -Snapshot $resSnap -SlotName 'build')
        emulator = @(Get-PqFileDoSlotHolders -Snapshot $resSnap -SlotName 'emulator')
        stage    = @()
    }
    $resourceRepo = $RepoKey
    $resourceId = $TicketId
    $resourcePass = $PassId
    $resourceSessionId = if (-not [string]::IsNullOrWhiteSpace($SessionId)) { $SessionId.Trim() } else { ([string]$env:SZA_AGENT_ID).Trim() }
    $startedAt = (Get-SzaFileDoProcessStart -ProcessId $PID).Utc.ToString('o')
    return (Invoke-PqStateLock {
            $stale = [Collections.Generic.List[string]]::new()
            $counts = [ordered]@{}
            foreach ($t in $tokens) {
                $cap = if ($t -ceq 'stage') { $stageKeys.Count } else { [int](Get-PqValue $res $t $(if ($t -ceq 'build') { 3 } else { 1 })) }
                $h = Get-PqResourceHeld -Token $t -ClearStale
                foreach ($s in @($h.stale)) { $stale.Add("$t/$s") }
                $tLeases = if ($t -ceq 'emulator') { $emuLeaseRecords } elseif ($t -ceq 'stage') { $stageLeaseRecords } else { @() }
                $heldNow = Get-PqUnifiedResourceHeldCount -Token $t -LiveTokens @($h.live) -LeaseRecords $tLeases -HostHolders @($hostHoldersByToken[$t])
                $counts[$t] = @{ held = $heldNow; cap = $cap }
                $sameTicket = @($h.live | Where-Object { (Get-PqValue $_ 'repo') -ceq $resourceRepo -and (Get-PqValue $_ 'id') -ceq $resourceId })
                $mine = @($sameTicket | Where-Object { [int](Get-PqValue $_ 'pid' 0) -eq $PID -and (Get-PqValue $_ 'pass') -ceq $resourcePass }).Count
                if ($sameTicket.Count -gt $mine) {
                    return @{ ok = $false; held = @(); why = 'resource'; resource = $t; heldCount = $heldNow; cap = $cap; stale = @($stale); counts = $counts; leases = $leaseKeys }
                }
                if ($mine -eq 0 -and $heldNow -ge $cap) {
                    return @{ ok = $false; held = @(); why = 'resource'; resource = $t; heldCount = $heldNow; cap = $cap; stale = @($stale); counts = $counts; leases = $leaseKeys }
                }
            }
            foreach ($t in $tokens) {
                $file = Get-PqPath -Kind resourceToken -Token $t -Repo $resourceRepo -Id $resourceId
                $dir = Split-Path -Parent $file
                New-SzaFileDoDirectory -Path $dir -Permanent
                $obj = [ordered]@{
                    token = $t; repo = $resourceRepo; id = $resourceId; pid = $PID; procStart = $startedAt; pass = $resourcePass
                    at = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
                }
                if ($resourceSessionId) { $obj.sessionId = $resourceSessionId }
                $tmp = "$file.$PID.tmp"
                Set-SzaFileDoText -Path $tmp -Content ($obj | ConvertTo-Json -Compress) -Replace
                Move-SzaFileDoReplace -Source $tmp -Destination $file
            }
            foreach ($t in $tokens) {
                $tLeases = if ($t -ceq 'emulator') { $emuLeaseRecords } elseif ($t -ceq 'stage') { $stageLeaseRecords } else { @() }
                $afterLive = @((Get-PqResourceHeld -Token $t).live)
                $counts[$t].held = Get-PqUnifiedResourceHeldCount -Token $t -LiveTokens $afterLive -LeaseRecords $tLeases -HostHolders @($hostHoldersByToken[$t])
            }
            $first = $tokens[-1]
            return @{ ok = $true; held = $tokens; why = $null; resource = $first; heldCount = $counts[$first].held; cap = $counts[$first].cap; stale = @($stale); counts = $counts; leases = $leaseKeys }
        })
}

# The `d` of a resource event for one token (EVENTS.md): resource, verify, and that token's own held and cap from a
# Request-PqResources result; a stale clear adds `stale` (the dead owner's file name).
function Get-PqResourceEventData($Request, [string]$Token, [string]$Verify, [string]$Stale = '') {
    $c = $null
    $counts = Get-PqValue $Request 'counts'
    if ($null -ne $counts -and $counts.Contains($Token)) { $c = $counts[$Token] }
    $d = [ordered]@{ resource = $Token; verify = $Verify; held = $(if ($c) { [int]$c.held } else { 0 }); cap = $(if ($c) { [int]$c.cap } else { 0 }) }
    if ($Stale) { $d.stale = $Stale }
    return $d
}

function Remove-PqResources {
    param(
        [Parameter(Mandatory)][string]$RepoKey,
        [Parameter(Mandatory)][string]$TicketId,
        [string]$PassId = '',
        [int]$OwnerPid = 0,
        [switch]$Force
    )
    return (Invoke-PqStateLock {
        $released = [Collections.Generic.List[string]]::new()
        try {
            $targetPid = if ($OwnerPid -gt 0) { $OwnerPid } else { $PID }
            foreach ($t in @('build', 'emulator', 'stage')) {
                $file = Get-PqPath -Kind resourceToken -Token $t -Repo $RepoKey -Id $TicketId
                $state = Read-PqState $file
                if ($null -eq $state) { continue }
                $tokPid = [int](Get-PqValue $state 'pid' 0)
                $tokProcStart = Get-PqValue $state 'procStart'
                $tokPass = [string](Get-PqValue $state 'pass' '')
                $isMine = ($tokPid -eq $targetPid) -and (Test-PqProcessAlive $targetPid $tokProcStart)
                $isSamePass = (-not [string]::IsNullOrWhiteSpace($PassId)) -and ($tokPass -ceq $PassId)
                $isDeadOwner = ($tokPid -gt 0) -and (-not (Test-PqProcessAlive $tokPid $tokProcStart))
                if ($Force -or $isMine -or $isSamePass -or $isDeadOwner) {
                    Remove-SzaFileDoItem -Path $file -Permanent -NoUndo -IgnoreErrors
                    $released.Add($t)
                }
            }
        }
        catch { }
        return @($released)
    })
}
