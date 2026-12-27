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
$script:PqVerifyLevels = @('edit', 'build', 'emulator', 'device', 'stage')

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

function Get-PqDeviceLeases {
    param([switch]$EmulatorOnly, [int]$TimeoutSeconds = 20)
    try {
        $dir = Get-PqDeviceLeaseDir
        if (-not [IO.Directory]::Exists($dir) -or @(Get-SzaFileDoChildFiles -Path $dir -Filter '*.json' -IncludeHidden).Count -eq 0) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            return @{ ok = $true; why = $null; leases = @() }
        }
        $tool = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\devices\device-lease.ps1'))
        if (-not [IO.File]::Exists($tool)) { return @{ ok = $false; why = 'tool-missing'; leases = @() } } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        # The picker's child runner starts the tool with the agent session variables removed (rule 29), so the reader never
        # speaks as the session that started the dispatcher and never refreshes that session's own leases by reading.
        # By both function and state (CANONR-0442, CANONR-0574): picker.ps1 keeps $script: state in the script scope
        # that loads it and its functions only in the loading scope.
        if (-not (Test-SzaFunction Invoke-PqRepoChild) -or $null -eq (Get-Variable -Name PqAgentSessionEnvPattern -Scope Script -ErrorAction Ignore)) { . (Join-Path $PSScriptRoot 'picker.ps1') }
        $child = Invoke-PqRepoChild -RepoPath (Get-PqHarnessRoot '') -Script $tool -Arguments @('-Verb', 'Status', '-Json') -TimeoutSeconds $TimeoutSeconds
        if ($child.timedOut) { return @{ ok = $false; why = 'timeout'; leases = @() } }
        if ($child.code -ne 0) { return @{ ok = $false; why = "exit-$($child.code)"; leases = @() } }
        $parsed = ConvertFrom-PqLastJsonLine ([string]$child.stdout) -Array
        if (-not $parsed.ok) { return @{ ok = $false; why = 'unreadable'; leases = @() } }
        # 'foreign-stale' is a lease whose session went quiet; anything the tool could not judge is kept, as the tool keeps it.
        $live = @(@($parsed.value) | Where-Object { $null -ne $_ -and [string]$_.liveness -cne 'foreign-stale' })
        if ($EmulatorOnly) { $live = @($live | Where-Object { Test-PqEmulatorLeaseKey ([string]$_.id) }) }
        return @{ ok = $true; why = $null; leases = $live }
    }
    catch { return @{ ok = $false; why = 'error'; leases = @() } }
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
        [int]$TimeoutSeconds = 10
    )
    $res = Get-PqValue $Registry 'resources'
    $buildCap = [int](Get-PqValue $res 'build' 3)
    $emuCap = [int](Get-PqValue $res 'emulator' 1)
    $stageKeys = @(Get-PqStageKeys)
    $stageCap = $stageKeys.Count

    $tokenCounts = [ordered]@{ build = 0; emulator = 0; stage = 0 }
    foreach ($t in @('build', 'emulator', 'stage')) {
        $h = Get-PqResourceHeld -Token $t
        $aliveCount = 0
        foreach ($s in @($h.live)) {
            if ($null -ne $s -and (Test-PqProcessAlive ([int](Get-PqValue $s 'pid' 0)) (Get-PqValue $s 'procStart'))) {
                $aliveCount++
            }
        }
        $tokenCounts[$t] = $aliveCount
    }

    $leaseRead = @{ ok = $true; why = $null; leases = @() }
    $leaseDir = Get-PqDeviceLeaseDir
    $hasLeaseFiles = [IO.Directory]::Exists($leaseDir) -and @(Get-SzaFileDoChildFiles -Path $leaseDir -Filter '*.json' -IncludeHidden).Count -gt 0 # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    if ($hasLeaseFiles) {
        try {
            $leaseRead = Get-PqDeviceLeases -TimeoutSeconds $TimeoutSeconds
        }
        catch {
            $leaseRead = @{ ok = $false; why = 'error'; leases = @() }
        }
    }
    $leasesOk = [bool](Get-PqValue $leaseRead 'ok' $false)
    $leasesWhy = Get-PqValue $leaseRead 'why' $null
    $allLeaseIds = @(@(Get-PqValue $leaseRead 'leases' @()) | Where-Object { $null -ne $_ } | ForEach-Object { [string](Get-PqValue $_ 'id' '') } | Where-Object { $_ })
    $emulatorLeases = @($allLeaseIds | Where-Object { Test-PqEmulatorLeaseKey $_ })
    $stageLeases = @($allLeaseIds | Where-Object { $stageKeys -contains $_ })

    $buildHeld = [int]$tokenCounts['build']
    $emuHeld = [Math]::Max([int]$tokenCounts['emulator'], $emulatorLeases.Count)
    $stageHeld = [Math]::Max([int]$tokenCounts['stage'], $stageLeases.Count)

    return @{
        at = [DateTimeOffset]::UtcNow
        tokens = [ordered]@{
            build    = @{ held = $buildHeld; cap = $buildCap; tokenCount = [int]$tokenCounts['build']; leaseCount = 0 }
            emulator = @{ held = $emuHeld; cap = $emuCap; tokenCount = [int]$tokenCounts['emulator']; leaseCount = $emulatorLeases.Count }
            stage    = @{ held = $stageHeld; cap = $stageCap; tokenCount = [int]$tokenCounts['stage']; leaseCount = $stageLeases.Count }
        }
        stageKeys = $stageKeys
        emulatorLeases = $emulatorLeases
        stageLeases = $stageLeases
        leasesOk = $leasesOk
        leasesWhy = $leasesWhy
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
        [Parameter(Mandatory)][string]$Verify, [string]$PassId = ''
    )
    $tokens = @(Get-PqVerifyTokens $Verify)
    if ($tokens.Count -eq 0) { return @{ ok = $true; held = @(); why = $null; resource = $null; heldCount = 0; cap = 0; stale = @() } }
    $res = Get-PqValue $Registry 'resources'
    # 0.41 section 19: read before the state transaction, never inside it (a child process under the lock would hold every
    # other worker), and only for an `emulator` request. A lease that cannot be read is no lease.
    $leaseRead = @{ ok = $true; why = $null; leases = @() }
    if ($tokens -ccontains 'emulator') {
        try { $leaseRead = Get-PqDeviceLeases -EmulatorOnly } catch { $leaseRead = @{ ok = $false; why = 'error'; leases = @() } }
    }
    $leaseKeys = @(@($leaseRead.leases) | ForEach-Object { [string]$_.id })
    $stageKeys = @()
    $stageLeased = @()
    if ($tokens -ccontains 'stage') {
        $stageKeys = @(Get-PqStageKeys)
        try { $stageRead = Get-PqDeviceLeases } catch { $stageRead = @{ leases = @() } }
        $stageLeased = @(@($stageRead.leases) | ForEach-Object { [string]$_.id } | Where-Object { $stageKeys -contains $_ })
    }
    $resourceRepo = $RepoKey
    $resourceId = $TicketId
    $resourcePass = $PassId
    $startedAt = (Get-SzaFileDoProcessStart -ProcessId $PID).Utc.ToString('o')
    return (Invoke-PqStateLock {
            $stale = [Collections.Generic.List[string]]::new()
            $counts = [ordered]@{}
            foreach ($t in $tokens) {
                $cap = if ($t -ceq 'stage') { $stageKeys.Count } else { [int](Get-PqValue $res $t $(if ($t -ceq 'build') { 3 } else { 1 })) }
                $h = Get-PqResourceHeld -Token $t -ClearStale
                foreach ($s in @($h.stale)) { $stale.Add("$t/$s") }
                # The larger of the token files and the live emulator leases: a robot's own lease and its own token are one emulator.
                $heldNow = @($h.live).Count
                if ($t -ceq 'emulator' -and $leaseKeys.Count -gt $heldNow) { $heldNow = $leaseKeys.Count }
                if ($t -ceq 'stage' -and $stageLeased.Count -gt $heldNow) { $heldNow = $stageLeased.Count }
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
                $tmp = "$file.$PID.tmp"
                Set-SzaFileDoText -Path $tmp -Content ($obj | ConvertTo-Json -Compress) -Replace
                Move-SzaFileDoReplace -Source $tmp -Destination $file
            }
            foreach ($t in $tokens) {
                $afterTake = @((Get-PqResourceHeld -Token $t).live).Count
                if ($t -ceq 'emulator' -and $leaseKeys.Count -gt $afterTake) { $afterTake = $leaseKeys.Count }
                if ($t -ceq 'stage' -and $stageLeased.Count -gt $afterTake) { $afterTake = $stageLeased.Count }
                $counts[$t].held = $afterTake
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
    param([Parameter(Mandatory)][string]$RepoKey, [Parameter(Mandatory)][string]$TicketId)
    return (Invoke-PqStateLock {
        $released = [Collections.Generic.List[string]]::new()
        try {
            foreach ($t in @('build', 'emulator', 'stage')) {
                $file = Get-PqPath -Kind resourceToken -Token $t -Repo $RepoKey -Id $TicketId
                $state = Read-PqState $file
                if ($null -ne $state -and [int](Get-PqValue $state 'pid' 0) -eq $PID -and (Test-PqProcessAlive $PID (Get-PqValue $state 'procStart'))) {
                    Remove-SzaFileDoItem -Path $file -Permanent -NoUndo -IgnoreErrors
                    $released.Add($t)
                }
            }
        }
        catch { }
        return @($released)
    })
}
