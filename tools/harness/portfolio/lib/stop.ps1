# Stop files, stop levels and the pause of the portfolio dispatcher (TASK-FLOW rule 47; S0016 R54-R56).
#
# Dot-source this file after loop.ps1 (it uses Read-PqState and Test-PqStateOwner); it defines functions only, sets
# no preference and prints nothing.
#
#   Get-PqStopLevelRank        drain 1 < pass 2 < halt 3 < kill 4; anything else reads as pass (the default of pq stop).
#   Get-PqStopFiles            every stop file in the portfolio root: STOP, STOP-worker__<n>, STOP-repo__<key>,
#                              STOP-agent__<name>, STOP-ticket__<key>__<id>, each as kind, target, level, by, at, reason.
#   Get-PqApplicableStop       the most severe stop that names this worker, repository, agent or ticket (or all of them).
#   Get-PqWorkerFiles          the live workers' state files as slot, repository, ticket, agent, since, and the drain carry
#                              (`drainCarry` <key>:<id>, `carryAgent`) of a worker between two passes of one ticket.
#   Test-PqStopTargetBusy      does any live worker have work in flight under that stop's target; a worker carrying a
#                              ticket under a drain counts for that ticket's repository, agent and ticket (S0082).
#   Test-PqDrainCarry          does a pass that ended under this stop give its ticket another pass (rule 47 drain).
#   Get-PqCarryStop            the target stop (repository, agent, ticket) that lets a carried ticket go on: the most
#                              severe target stop over it when that one is a drain, else nothing.
#   Get-PqChangedSince         the repository's files git reports changed whose write time is at or after a moment,
#                              or which are gone: what a halted or killed pass changed (rule 47).
#   Clear-PqDeadLocks          the repository's coordination locks left by dead processes, cleared by the locks
#                              tool in its conservative mode (a live holder is refused, never cleared).
#   Invoke-PqStopCleanup       halt and kill cleanup of rule 47 past the lease: dead locks cleared, ledger validated,
#                              changed files collected; never decides a status and never throws.
#   Complete-PqStop            honour a target stop that has nothing left in flight: delete its file; a repository stop
#                              leaves the registry hold of that repository (rule 47).
#   Test-PqAgentSessionInterrupt
#                              true when an agent record supports polite sessionInterrupt halt (explicit sessionInterrupt
#                              with sessionHost enabled or absent, or host-backed default when halt is empty).
#   Get-PqAgentSessionHostGraceSeconds
#                              configured sessionHost.graceSeconds (5-300) or default (60).
#   Get-PqActiveSessionChild   reads active filedoHost session metadata from child-<instance>.json / active-child.<instance>.json.
#   Get-PqPoliteHaltWrapUpMessage
#                              builds the wrap-up operator message instructing the agent to stop edits, release locks,
#                              and write ticket state via update.ps1 within grace seconds.
#   Get-PqStopHaltLine         formats the pq stop -Level halt console line for a pass based on agent halt support.
#   Get-PqPausePath            <root>\PAUSE: the pause of S0016 R56.
#   Test-PqPaused              is the file there.
#   Set-PqPause / Clear-PqPause   write / delete it.

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }
if (-not (Test-Path -LiteralPath 'Function:\Read-PqState')) { . (Join-Path $PSScriptRoot 'state-read.ps1') }

function Get-PqStopLevelRank([string]$Level) {
    switch ($Level) { 'drain' { 1 } 'pass' { 2 } 'halt' { 3 } 'kill' { 4 } default { 2 } }
}

function Get-PqStopFiles {
    $root = Get-PqRoot
    $list = [Collections.Generic.List[object]]::new()
    if (-not [IO.Directory]::Exists($root)) { return @() } # native-guard: polled by wait loops
    $files = @(try { [IO.Directory]::EnumerateFiles($root, 'STOP*') } catch [IO.DirectoryNotFoundException] { return @() }) # native-guard: polled by wait loops
    foreach ($file in $files) {
        $name = [IO.Path]::GetFileName($file)
        $kind = $null
        $target = $null
        if ($name -ceq 'STOP') { $kind = 'all' }
        elseif ($name -cmatch '^STOP-(worker|repo|agent)__(.+)$') { $kind = $Matches[1]; $target = $Matches[2] }
        elseif ($name -cmatch '^STOP-ticket__(.+?)__(.+)$') { $kind = 'ticket'; $target = "$($Matches[1]):$($Matches[2])" }
        else { continue }
        $state = Read-PqState $file
        $level = [string](Get-PqValue $state 'level' 'pass')
        if ($level -cnotin @('drain', 'pass', 'halt', 'kill')) { $level = 'pass' }
        $list.Add([pscustomobject]@{
                kind = $kind; target = $target; file = $file; level = $level
                by = [string](Get-PqValue $state 'by' ''); at = [string](Get-PqValue $state 'at' ''); reason = [string](Get-PqValue $state 'reason' 'owner')
            })
    }
    return @($list)
}

function Get-PqApplicableStop {
    param($Stops, [int]$Slot = 0, [string]$Repo = '', [string]$Agent = '', [string]$Ticket = '')
    $best = $null
    foreach ($s in @($Stops)) {
        $hit = switch ($s.kind) {
            'all' { $true }
            'worker' { ($Slot -gt 0) -and (([string]$Slot) -ceq $s.target) }
            'repo' { $Repo -and ($s.target -ceq $Repo) }
            'agent' { $Agent -and ($s.target -ceq $Agent) }
            'ticket' { $Ticket -and ($s.target -ceq $Ticket) }
            default { $false }
        }
        if ($hit -and ($null -eq $best -or (Get-PqStopLevelRank $s.level) -gt (Get-PqStopLevelRank $best.level))) { $best = $s }
    }
    return $best
}

# The live workers (a process that still owns its state file) as slot, repository, ticket, agent. A worker between
# passes has no repository and no ticket.
function Get-PqWorkerFiles {
    $runDir = Join-Path (Get-PqRoot) 'run'
    $out = [Collections.Generic.List[object]]::new()
    if (-not [IO.Directory]::Exists($runDir)) { return @() } # native-guard: polled by wait loops
    foreach ($wf in @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'worker-*.json' -IncludeHidden | ForEach-Object FullName)) {
        $s = Read-PqState $wf
        if ($null -eq $s -or -not (Test-PqStateOwner $s)) { continue }
        $slot = 0
        if ([IO.Path]::GetFileNameWithoutExtension($wf) -match '^worker-(\d+)$') { $slot = [int]$Matches[1] }
        $repo = [string](Get-PqValue $s 'repository' '')
        $ticket = [string](Get-PqValue $s 'ticket' '')
        $out.Add([pscustomobject]@{
                slot = $slot; pid = [int](Get-PqValue $s 'pid' 0); repository = $repo; ticket = $ticket
                agent = [string](Get-PqValue $s 'agent' ''); key = $(if ($repo -and $ticket) { "${repo}:$ticket" } else { '' })
                carry = [string](Get-PqValue $s 'drainCarry' ''); carryAgent = [string](Get-PqValue $s 'carryAgent' '')
                since = [string](Get-PqValue $s 'since' '')
                waitAgent = [string](Get-PqValue $s 'waitAgent' ''); waitSince = [string](Get-PqValue $s 'waitSince' '')
                pinnedRepo = [string](Get-PqValue $s 'pinnedRepo' '')
                strictRepo = [bool](Get-PqValue $s 'strictRepo' $false)
                workMode = [string](Get-PqValue $s 'workMode' '')
                sessionId = [string](Get-PqValue $s 'sessionId' '')
                sessionLogPath = [string](Get-PqValue $s 'sessionLogPath' '')
                launchBackend = [string](Get-PqValue $s 'launchBackend' '')
                fallbackReason = [string](Get-PqValue $s 'fallbackReason' '')
                filedoExe = [string](Get-PqValue $s 'filedoExe' '')
                pass = [string](Get-PqValue $s 'pass' '')
                run = [string](Get-PqValue $s 'run' '')
            })
    }
    return @($out)
}

function Test-PqStopTargetBusy($Stop, $Workers) {
    foreach ($w in @($Workers)) {
        $key = [string]$w.key
        $repo = [string]$w.repository
        $agent = [string]$w.agent
        # A worker between two passes of a drained ticket still has that ticket under the stop (S0082, rule 47).
        $carry = [string](Get-PqValue $w 'carry' '')
        if (-not $key -and $carry) { $key = $carry; $repo = ($carry -split ':', 2)[0]; $agent = [string](Get-PqValue $w 'carryAgent' '') }
        if (-not $key) { continue }
        $busy = switch ($Stop.kind) {
            'all' { $true }
            'worker' { ([string]$w.slot) -ceq $Stop.target }
            'repo' { $repo -ceq $Stop.target }
            'agent' { $agent -and ($agent -ceq $Stop.target) }
            'ticket' { $key -ceq $Stop.target }
            default { $false }
        }
        if ($busy) { return $true }
    }
    return $false
}

# Rule 47 drain: a ticket whose pass moved it and was not killed gets its next pass while the stop over it is a
# drain - whatever the stop's target (S0082: before, only STOP and STOP-worker carried it).
function Test-PqDrainCarry($Stop, [bool]$Moved, [bool]$Killed) {
    return ($null -ne $Stop -and $Moved -and -not $Killed -and [string]$Stop.level -ceq 'drain')
}

# The target stop that lets a carried ticket (<key>:<id>, last run by $Agent) go on: among the repository, agent and
# ticket stops over it the most severe one, returned only when it is a drain. A pass, halt or kill over the same
# ticket wins, and then nothing carries it.
function Get-PqCarryStop {
    param($Stops, [string]$Carry, [string]$Agent = '')
    if (-not $Carry) { return $null }
    $repo = ($Carry -split ':', 2)[0]
    $targets = @(@($Stops) | Where-Object { $null -ne $_ -and $_.kind -cin @('repo', 'agent', 'ticket') })
    $best = Get-PqApplicableStop -Stops $targets -Repo $repo -Agent $Agent -Ticket $Carry
    if ($null -ne $best -and $best.level -ceq 'drain') { return $best }
    return $null
}

# What a halted or killed pass changed (rule 47): the paths `git status` names whose file was written at or after
# $Since, or which no longer exist, repository-relative with forward slashes, sorted. Untracked files count; ignored
# ones do not. Not a git repository, or git missing: an empty list.
function Get-PqChangedSince {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][datetime]$Since)
    $out = [Collections.Generic.List[string]]::new()
    $changed = [Collections.Generic.List[object]]::new()
    try {
        $raw = & git -C $RepoPath status --porcelain=v1 -z --untracked-files=all 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $raw) { return @() }
        $entries = ([string]($raw -join "`n")) -split "`0"
        $sinceUtc = $Since.ToUniversalTime()
        for ($i = 0; $i -lt $entries.Count; $i++) {
            $e = $entries[$i]
            if ($e.Length -lt 4) { continue }
            $code = $e.Substring(0, 2)
            $rel = $e.Substring(3)
            # A rename or copy entry is followed by its source path, which is not a change of its own.
            if ($code -match '[RC]') { $i++ }
            $full = Join-Path $RepoPath $rel
            $changed.Add(@{ rel = $rel; full = [IO.Path]::GetFullPath($full).TrimEnd('\', '/') })
        }
        # One listing per folder, not one call per changed path. A path that is gone counts as changed.
        $times = Get-SzaFileDoWriteTimeMap -Path @($changed | ForEach-Object { $_.full })
        foreach ($c in $changed) {
            if (-not $times.ContainsKey($c.full) -or $times[$c.full] -ge $sinceUtc) { $out.Add($c.rel.Replace('\', '/').TrimEnd('/')) }
        }
    }
    catch { return @() }
    return @($out | Sort-Object -Unique)
}

# The locks of dead processes in a repository (rule 47): the locks tool's clear-agent-lock.ps1 without -Force, for
# both bare types, so a stale or dead holder is removed and a live one is refused and left alone. Returns per type the
# tool's exit code (0 free, 1 a live holder kept, 2 no such domain) or 'timeout' / 'error'. $Invoker replaces the
# child runner (Invoke-PqRepoChild) for a test: it gets the repository path, the script and its arguments.
function Clear-PqDeadLocks {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$HarnessRoot, [scriptblock]$Invoker = $null)
    $result = [ordered]@{}
    $clear = [IO.Path]::Combine($HarnessRoot, 'locks', 'clear-agent-lock.ps1')
    foreach ($name in @('Build', 'Code')) {
        try {
            $r = if ($null -ne $Invoker) { & $Invoker $RepoPath $clear @('-Name', $name) } else { Invoke-PqRepoChild -RepoPath $RepoPath -Script $clear -Arguments @('-Name', $name) -TimeoutSeconds 60 -ExtraEnv @{ SZA_AGENT_RUNTIME = 'pq-robot' } }
            $result[$name] = if ($r.timedOut) { 'timeout' } else { [int]$r.code }
        }
        catch { $result[$name] = 'error' }
    }
    return $result
}

# Halt and kill cleanup past the lease and the resources (rule 47): stops any host-backed session, releases
# resource tokens and device leases, clears the worker state slot, clears dead process locks, validates the
# ledger (rule 10), and collects files changed since the pass began. Never decides a status, never throws.
function Invoke-PqStopCleanup {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$HarnessRoot,
        [Parameter(Mandatory)][datetime]$Since,
        [scriptblock]$Invoker = $null,
        [string]$SessionId = '',
        [string]$FileDoExe = '',
        [int]$Slot = 0,
        [string]$RepoKey = '',
        [string]$TicketId = '',
        [string]$PassId = '',
        [string[]]$OwnerSessionIds = @()
    )
    $sessionStopped = $false
    $releasedResources = [Collections.Generic.List[string]]::new()
    $releasedLeases = [Collections.Generic.List[string]]::new()
    $workerCleared = $false

    $effSessionId = $SessionId.Trim()
    $effFileDoExe = $FileDoExe.Trim()
    $workerState = $null
    if ($Slot -gt 0) {
        try {
            $wf = Join-Path (Join-Path (Get-PqRoot) 'run') "worker-$Slot.json"
            if ([IO.File]::Exists($wf)) { # native-guard: cleanup path
                $workerState = Read-PqState $wf
                if (-not $effSessionId -and $null -ne $workerState) {
                    $wBackend = [string](Get-PqValue $workerState 'launchBackend' '')
                    $wSid = ([string](Get-PqValue $workerState 'sessionId' '')).Trim()
                    if ($wSid -and (-not $wBackend -or $wBackend -ceq 'filedoHost')) {
                        $effSessionId = $wSid
                    }
                }
                if (-not $effFileDoExe -and $null -ne $workerState) {
                    $effFileDoExe = ([string](Get-PqValue $workerState 'filedoExe' '')).Trim()
                }
            }
        }
        catch { }
    }

    if ($effSessionId) {
        try {
            if (-not (Test-Path -LiteralPath 'Function:\Stop-SzaFileDoSession')) {
                $sessLib = [IO.Path]::Combine($HarnessRoot, 'lib', 'filedo-session.ps1')
                if ([IO.File]::Exists($sessLib)) { . $sessLib } # native-guard: optional session lib load
            }
            if (Test-Path -LiteralPath 'Function:\Stop-SzaFileDoSession') {
                $stopRes = Stop-SzaFileDoSession -SessionId $effSessionId -Grace '1s' -FileDoPath $effFileDoExe
                if ($null -ne $stopRes -and ($stopRes.ok -or ([string]$stopRes.reason -cin @('ended', 'not-found')))) {
                    $sessionStopped = $true
                }
            }
        }
        catch { }
    }

    if ($RepoKey -and $TicketId -and (Test-Path -LiteralPath 'Function:\Remove-PqResources')) {
        try {
            $relArgs = @{ RepoKey = $RepoKey; TicketId = $TicketId }
            if ($PassId) { $relArgs.PassId = $PassId }
            foreach ($rt in @(Remove-PqResources @relArgs)) {
                if ($rt) { $releasedResources.Add([string]$rt) }
            }
        }
        catch { }
    }

    $allOwners = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($osid in @($OwnerSessionIds)) {
        $t = ([string]$osid).Trim()
        if ($t) { [void]$allOwners.Add($t) }
    }
    if ($effSessionId) { [void]$allOwners.Add($effSessionId) }
    if ($allOwners.Count -gt 0) {
        try {
            $devicesDir = Join-Path (Get-PqRoot) 'devices'
            $hasLeaseFiles = [IO.Directory]::Exists($devicesDir) -and @(Get-SzaFileDoChildFiles -Path $devicesDir -Filter '*.json' -IncludeHidden).Count -gt 0 # native-guard: cleanup path
            if ($hasLeaseFiles) {
                $leaseScript = [IO.Path]::Combine($HarnessRoot, 'devices', 'device-lease.ps1')
                if ([IO.File]::Exists($leaseScript)) { # native-guard: cleanup path
                    foreach ($osid in @($allOwners)) {
                        $leaseArgs = @('-Verb', 'Release', '-All', '-OwnerSessionId', $osid, '-Reason', "pq-stop $TicketId")
                        $lr = if ($null -ne $Invoker) {
                            & $Invoker $RepoPath $leaseScript $leaseArgs
                        }
                        else {
                            Invoke-PqRepoChild -RepoPath $RepoPath -Script $leaseScript -Arguments $leaseArgs -TimeoutSeconds 60 -ExtraEnv @{ SZA_AGENT_RUNTIME = 'pq-robot' }
                        }
                        if ($null -ne $lr -and -not $lr.timedOut -and [int]$lr.code -eq 0) {
                            $releasedLeases.Add($osid)
                        }
                    }
                }
            }
        }
        catch { }
    }

    if ($Slot -gt 0 -and (Test-Path -LiteralPath 'Function:\Set-PqWorkerState')) {
        try {
            $wf = Join-Path (Join-Path (Get-PqRoot) 'run') "worker-$Slot.json"
            if ([IO.File]::Exists($wf)) { # native-guard: cleanup path
                $curSt = Read-PqState $wf
                $curPid = [int](Get-PqValue $curSt 'pid' 0)
                $curTk = [string](Get-PqValue $curSt 'ticket' '')
                $curAg = [string](Get-PqValue $curSt 'agent' '')
                if ($null -ne $curSt -and $curPid -eq $PID -and ($curTk -or $curAg) -and (-not $TicketId -or -not $curTk -or $curTk -ceq $TicketId)) {
                    Set-PqWorkerState -Slot $Slot -Repo $null -Ticket $null
                    $workerCleared = $true
                }
            }
        }
        catch { }
    }

    $locks = Clear-PqDeadLocks -RepoPath $RepoPath -HarnessRoot $HarnessRoot -Invoker $Invoker
    $validate = $null
    try {
        $vs = [IO.Path]::Combine($HarnessRoot, 'spec_catalog', 'validate.ps1')
        $vr = if ($null -ne $Invoker) { & $Invoker $RepoPath $vs @() } else { Invoke-PqRepoChild -RepoPath $RepoPath -Script $vs -Arguments @() -TimeoutSeconds 120 }
        $validate = if ($vr.timedOut) { 'timeout' } else { [int]$vr.code }
    }
    catch { $validate = 'error' }
    $changed = @(Get-PqChangedSince -RepoPath $RepoPath -Since $Since)
    return [ordered]@{
        validate          = $validate
        locks             = $locks
        changed           = $changed
        sessionStopped    = $sessionStopped
        releasedResources = @($releasedResources)
        releasedLeases    = @($releasedLeases)
        workerCleared     = $workerCleared
    }
}

# Honours a target stop (never the whole-portfolio STOP, which a later start clears): the file goes, and a repository
# stop leaves the registry's hold of that repository until the owner clears it (rule 47). Never throws.
function Complete-PqStop {
    param([Parameter(Mandatory)]$Stop, $Log)
    try {
        if ($Stop.kind -ceq 'all') { return }
        Remove-SzaFileDoItem -Path $Stop.file -Permanent -NoUndo -IgnoreErrors
        if ($Stop.kind -ceq 'repo') {
            if ($null -ne $Log) { $null = Set-PqRepoHold -Key $Stop.target -Hold $true -Log } else { $null = Set-PqRepoHold -Key $Stop.target -Hold $true }
        }
    }
    catch { }
}

# True when an agent record supports polite sessionInterrupt halt (TASK-FLOW 0.97 section 72 item B).
function Test-PqAgentSessionInterrupt {
    param([AllowNull()]$AgentRecord)
    if ($null -eq $AgentRecord) { return $false }
    $halt = [string](Get-PqValue $AgentRecord 'halt' '')
    if ($halt -cin @('none', 'ctrlBreak', 'closeMain')) { return $false }
    $sh = Get-PqValue $AgentRecord 'sessionHost' $null
    $hasSh = ($null -ne $sh) -and ($sh -isnot [string]) -and ($sh -isnot [ValueType]) -and ($sh -isnot [array])
    $shEnabled = $hasSh -and ((Get-PqValue $sh 'enabled' $false) -eq $true)
    if ($halt -ceq 'sessionInterrupt') {
        return ((-not $hasSh) -or $shEnabled)
    }
    if ([string]::IsNullOrWhiteSpace($halt) -and $shEnabled) {
        return $true
    }
    return $false
}

# Returns sessionHost.graceSeconds (integer 5-300) from an agent record, or $Default (60).
function Get-PqAgentSessionHostGraceSeconds {
    param([AllowNull()]$AgentRecord, [int]$Default = 60)
    if ($null -eq $AgentRecord) { return $Default }
    $sh = Get-PqValue $AgentRecord 'sessionHost' $null
    if ($null -eq $sh -or $sh -is [string] -or $sh -is [ValueType] -or $sh -is [array]) { return $Default }
    $raw = Get-PqValue $sh 'graceSeconds' $null
    if ($null -eq $raw) { return $Default }
    $parsed = 0
    if ([int]::TryParse([string]$raw, [ref]$parsed) -and $parsed -ge 5 -and $parsed -le 300) {
        return $parsed
    }
    return $Default
}

# Reads active filedoHost session metadata written by run-spec-queue.ps1 for an instance.
function Get-PqActiveSessionChild {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$Instance,
        [string]$TicketId = ''
    )
    try {
        $paths = Get-PqRepoPaths -RepoPath $RepoPath
        $runChild = Join-Path $paths.RunsDir "child-$Instance.json"
        $tempChild = Join-Path $paths.TempDir "active-child.$Instance.json"
        $haltMarker = Join-Path $paths.RunsDir "halt-$Instance.json"
        foreach ($candidate in @($runChild, $tempChild)) {
            if (-not [IO.File]::Exists($candidate)) { continue } # native-guard: polled by wait loops
            $raw = Read-PqTextShared $candidate
            if ([string]::IsNullOrWhiteSpace($raw)) { continue }
            $rec = $null
            try { $rec = ConvertFrom-Json -InputObject $raw -DateKind String } catch { continue }
            if ($null -eq $rec) { continue }
            $backend = [string](Get-PqValue $rec 'launchBackend' '')
            $sid = [string](Get-PqValue $rec 'sessionId' '')
            if ($backend -cne 'filedoHost' -or [string]::IsNullOrWhiteSpace($sid)) { continue }
            $recTicket = [string](Get-PqValue $rec 'ticket' '')
            if ($TicketId -and $recTicket -and $recTicket -cne $TicketId) { continue }
            return [pscustomobject]@{
                sessionId      = $sid
                sessionLogPath = [string](Get-PqValue $rec 'sessionLogPath' '')
                filedoExe      = [string](Get-PqValue $rec 'filedoExe' '')
                launchBackend  = $backend
                ticket         = $recTicket
                instance       = [string](Get-PqValue $rec 'instance' $Instance)
                runnerPid      = [int](Get-PqValue $rec 'runnerPid' 0)
                runChildPath   = $runChild
                tempChildPath  = $tempChild
                haltMarkerPath = $haltMarker
            }
        }
    }
    catch { }
    return $null
}

# Builds the polite-halt wrap-up message sent after interrupting an active session turn.
function Get-PqPoliteHaltWrapUpMessage {
    param([string]$TicketId = '', [double]$GraceSeconds = 60)
    $sec = [int][Math]::Ceiling([Math]::Max(1.0, $GraceSeconds))
    $target = if (-not [string]::IsNullOrWhiteSpace($TicketId)) { " for $TicketId" } else { '' }
    return "Operator halt requested$target. Stop all new edits immediately. Release any locks or leases you hold, write the current ticket state via update.ps1, and finish this turn cleanly within ${sec}s."
}

# Formats the pq stop -Level halt status line for one pass based on whether its agent supports sessionInterrupt.
function Get-PqStopHaltLine {
    param([Parameter(Mandatory)][string]$PassKey, [AllowNull()]$AgentRecord = $null)
    if (Test-PqAgentSessionInterrupt -AgentRecord $AgentRecord) {
        $g = Get-PqAgentSessionHostGraceSeconds -AgentRecord $AgentRecord
        return "  halting the pass on $PassKey (sending polite sessionInterrupt with ${g}s grace for wrap-up)"
    }
    return "  halting the pass on $PassKey (no polite interrupt exists for the agent, so it is ended at once)"
}

function Get-PqPausePath { return (Join-Path (Get-PqRoot) 'PAUSE') }

function Test-PqPaused { return [IO.File]::Exists((Get-PqPausePath)) } # native-guard: polled by wait loops

function Set-PqPause {
    $root = Initialize-PqRoot
    $obj = [ordered]@{ by = 'cli'; at = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ') }
    $path = Join-Path $root 'PAUSE'
    $existed = (Test-SzaFileDoPath -Path $path -PathType Leaf -DotNet)
    Set-SzaFileDoText -Path $path -Content ($obj | ConvertTo-Json -Compress) -Replace
    return (-not $existed)
}

function Clear-PqPause {
    $path = Get-PqPausePath
    if (-not (Test-SzaFileDoPath -Path $path -PathType Leaf -DotNet)) { return $false }
    Remove-SzaFileDoItem -Path $path -Permanent -NoUndo -IgnoreErrors
    return $true
}
