# Longest-waiter-first provider slot queue (TASK-FLOW 0.65; CANONR-0441).
#
# Dot-source this file after loop.ps1 and agents.ps1; it defines functions only, sets no preference and prints nothing.
#
#   Get-PqBusyFallbackAgents  distinct provider names passed over solely for maxParallel in a Select-PqAgent pick.
#   Get-PqWorkerWaitAgents    provider names recorded on a worker state file's wait note (waitAgents / waitAgent).
#   Get-PqProviderWaiters     live, unstopped, unassigned workers waiting for a given provider, ordered by (waitSince, slot).
#   Get-PqWaiterPosition      1-based position of a worker slot in an ordered waiter list.
#   Format-PqWaitOrdinal      English ordinal word/suffix for queue position display (first, second, third, 4th, ..).
#   Format-PqSlotWaitLine     console status line naming the busy provider, queue position, and look interval.
#   Set-PqWorkerWait          records or refreshes a worker's busy-provider wait note, preserving waitSince on overlap.
#   Clear-PqWorkerWait        clears a worker's wait note when leaving a busy-provider wait without assignment.
#   Test-PqShouldYieldSlot    decides whether a worker about to claim a free slot must give way to a senior waiter.
#   Invoke-PqSlotYieldWait    bounded one-shot give-way wait (at most 15 s) that wakes early when the slot is taken or stopped.

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-SzaFunction Get-SzaFileDoTextLines)) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')
}
$script:PqSlotWaitPollSeconds = 5
$script:PqSlotYieldMaxSeconds = 15
$script:PqSlotWaitPollMsOverride = 0
$script:PqSlotYieldStepMsOverride = 0
$script:PqSlotYieldMaxMsOverride = 0

function Get-PqBusyFallbackAgents($Pick) {
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $out = [Collections.Generic.List[string]]::new()
    if ($null -eq $Pick) { return [string[]]@() }
    foreach ($fb in @(Get-PqValue $Pick 'fallbacks' @())) {
        if ($null -eq $fb) { continue }
        if ([string](Get-PqValue $fb 'why' '') -cne 'maxParallel') { continue }
        $from = [string](Get-PqValue $fb 'from' '')
        if ($from -and $seen.Add($from)) { $out.Add($from) }
    }
    return [string[]]@($out)
}

function Get-PqWorkerWaitAgents($State) {
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $out = [Collections.Generic.List[string]]::new()
    if ($null -eq $State) { return [string[]]@() }
    $arr = Get-PqValue $State 'waitAgents' $null
    if ($null -ne $arr) {
        foreach ($a in @($arr)) {
            $s = [string]$a
            if ($s -and $seen.Add($s)) { $out.Add($s) }
        }
    }
    if ($out.Count -eq 0) {
        $single = [string](Get-PqValue $State 'waitAgent' '')
        if ($single -and $seen.Add($single)) { $out.Add($single) }
    }
    return [string[]]@($out)
}

function Get-PqProviderWaiters {
    param(
        [Parameter(Mandatory)][string]$Agent,
        $Stops = $null,
        $Paused = $null
    )
    if ($null -eq $Paused -and (Test-SzaFunction Test-PqPaused)) {
        $Paused = Test-PqPaused
    }
    if ([bool]$Paused) { return @() }
    if ($null -eq $Stops -and (Test-SzaFunction Get-PqStopFiles)) {
        $Stops = @(Get-PqStopFiles)
    }
    $stopWorkerSlots = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($s in @($Stops)) {
        if ($null -eq $s) { continue }
        $kind = [string](Get-PqValue $s 'kind' '')
        $target = [string](Get-PqValue $s 'target' '')
        if ($kind -ceq 'all') { return @() }
        if ($kind -ceq 'agent' -and $target -ceq $Agent) { return @() }
        if ($kind -ceq 'worker' -and $target) { [void]$stopWorkerSlots.Add($target) }
    }
    $runDir = Join-Path (Get-PqRoot) 'run'
    if (-not [IO.Directory]::Exists($runDir)) { return @() } # native-guard: wait loop, polled
    $waiters = [Collections.Generic.List[object]]::new()
    foreach ($wf in @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'worker-*.json' -IncludeHidden | ForEach-Object { $_.FullName })) {
        $fn = [IO.Path]::GetFileNameWithoutExtension($wf)
        if ($fn -cnotmatch '^worker-(\d+)$') { continue }
        $slot = [int]$Matches[1]
        if ($stopWorkerSlots.Contains([string]$slot)) { continue }
        $st = Read-PqState $wf
        if ($null -eq $st -or -not (Test-PqStateOwner $st)) { continue }
        if ([string](Get-PqValue $st 'ticket' '') -or [string](Get-PqValue $st 'repository' '')) { continue }
        $waitAgents = @(Get-PqWorkerWaitAgents $st)
        if ($waitAgents -cnotcontains $Agent) { continue }
        $waitSinceRaw = [string](Get-PqValue $st 'waitSince' '')
        $waitSinceUtc = ConvertTo-PqStateTime $waitSinceRaw
        if ($null -eq $waitSinceUtc) { continue }
        $waiters.Add([pscustomobject]@{
            slot = $slot
            pid = [int](Get-PqValue $st 'pid' 0)
            waitSince = $waitSinceRaw
            waitSinceUtc = $waitSinceUtc
            waitAgents = $waitAgents
        })
    }
    return @($waiters | Sort-Object -Property @{ Expression = { $_.waitSinceUtc } }, @{ Expression = { $_.slot } })
}

function Get-PqWaiterPosition {
    param(
        $Waiters,
        [Parameter(Mandatory)][int]$Slot
    )
    $list = @($Waiters)
    for ($i = 0; $i -lt $list.Count; $i++) {
        if ($null -ne $list[$i] -and [int]$list[$i].slot -eq $Slot) { return ($i + 1) }
    }
    return 0
}

function Format-PqWaitOrdinal([int]$Position) {
    if ($Position -le 0) { return '0th' }
    if ($Position -eq 1) { return 'first' }
    if ($Position -eq 2) { return 'second' }
    if ($Position -eq 3) { return 'third' }
    $mod100 = $Position % 100
    if ($mod100 -ge 11 -and $mod100 -le 13) { return "${Position}th" }
    switch ($Position % 10) {
        1 { return "${Position}st" }
        2 { return "${Position}nd" }
        3 { return "${Position}rd" }
        default { return "${Position}th" }
    }
}

function Format-PqSlotWaitLine {
    param(
        [string]$RepoKey = '',
        [string]$TicketId = '',
        [Parameter(Mandatory)][string]$Agent,
        [int]$Position = 1,
        [int]$PollSeconds = $script:PqSlotWaitPollSeconds
    )
    $posWord = if ($Position -gt 0) { "$(Format-PqWaitOrdinal $Position) in line" } else { 'in line' }
    if ($RepoKey -and $TicketId) {
        return "ticket ${RepoKey}:${TicketId} - waiting for a $Agent slot, $posWord (checking every ${PollSeconds} s)"
    }
    return "waiting for a $Agent slot, $posWord (checking every ${PollSeconds} s)"
}

function Set-PqWorkerWait {
    param(
        [Parameter(Mandatory)][int]$Slot,
        [string[]]$Agents = @(),
        [string]$Since = ''
    )
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $clean = [Collections.Generic.List[string]]::new()
    foreach ($a in @($Agents)) {
        $s = [string]$a
        if ($s -and $seen.Add($s)) { $clean.Add($s) }
    }
    return (Invoke-PqStateLock {
        if ($clean.Count -eq 0) {
            Set-PqWorkerState -Slot $Slot
            return ''
        }
        $wf = Join-Path (Join-Path (Get-PqRoot) 'run') "worker-$Slot.json"
        $existing = if ([IO.File]::Exists($wf)) { Read-PqState $wf } else { $null } # native-guard: wait loop, polled
        $effectiveSince = ''
        if ($Since -and $null -ne (ConvertTo-PqStateTime $Since)) {
            $effectiveSince = $Since
        }
        elseif ($null -ne $existing) {
            $oldSince = [string](Get-PqValue $existing 'waitSince' '')
            if ($oldSince -and $null -ne (ConvertTo-PqStateTime $oldSince)) {
                $oldAgents = @(Get-PqWorkerWaitAgents $existing)
                if (@($oldAgents | Where-Object { $clean -ccontains $_ }).Count -gt 0) {
                    $effectiveSince = $oldSince
                }
            }
        }
        if (-not $effectiveSince) {
            $effectiveSince = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        }
        Set-PqWorkerState -Slot $Slot -WaitAgent $clean[0] -WaitAgents ([string[]]@($clean)) -WaitSince $effectiveSince
        return $effectiveSince
    })
}

function Clear-PqWorkerWait {
    param([Parameter(Mandatory)][int]$Slot)
    Invoke-PqStateLock {
        $wf = Join-Path (Join-Path (Get-PqRoot) 'run') "worker-$Slot.json"
        if (-not [IO.File]::Exists($wf)) { return } # native-guard: wait loop, polled
        $st = Read-PqState $wf
        if ($null -eq $st -or [int](Get-PqValue $st 'pid' 0) -ne $PID) { return }
        if ([string](Get-PqValue $st 'ticket' '') -or [string](Get-PqValue $st 'repository' '')) { return }
        $hasWait = [bool](
            [string](Get-PqValue $st 'waitAgent' '') -or
            @(Get-PqWorkerWaitAgents $st).Count -gt 0 -or
            [string](Get-PqValue $st 'waitSince' '')
        )
        if ($hasWait) { Set-PqWorkerState -Slot $Slot }
    }
}

function Test-PqShouldYieldSlot {
    param(
        [Parameter(Mandatory)][string]$Agent,
        [Parameter(Mandatory)][int]$SelfSlot,
        [int]$AgentMax = 1,
        [string]$SelfWaitSince = '',
        [bool]$AlreadyYielded = $false,
        [int]$LiveCount = -1,
        $Waiters = $null,
        [AllowNull()]$AgentRecord = $null,
        [AllowNull()]$Registry = $null,
        [AllowNull()]$HostSessions = $null
    )
    if ($AlreadyYielded) {
        return @{ yield = $false; senior = $null; seniorCount = 0; freeSlots = 0; reason = 'alreadyYielded' }
    }
    $live = if ($LiveCount -ge 0) {
        $LiveCount
    }
    else {
        $cmd = Get-Command -Name Get-PqAgentLiveCount -CommandType Function -ErrorAction Ignore
        if ($null -ne $cmd -and $cmd.Parameters.ContainsKey('AgentRecord') -and ($null -ne $AgentRecord -or $null -ne $Registry -or $null -ne $HostSessions)) {
            $splat = @{ Name = $Agent }
            if ($null -ne $AgentRecord) { $splat.AgentRecord = $AgentRecord }
            if ($null -ne $Registry) { $splat.Registry = $Registry }
            if ($null -ne $HostSessions) { $splat.HostSessions = $HostSessions }
            Get-PqAgentLiveCount @splat
        }
        else {
            Get-PqAgentLiveCount $Agent
        }
    }
    $freeSlots = $AgentMax - $live
    if ($freeSlots -le 0) {
        return @{ yield = $false; senior = $null; seniorCount = 0; freeSlots = $freeSlots; reason = 'noFreeSlot' }
    }
    $allWaiters = if ($null -ne $Waiters) { @($Waiters) } else { @(Get-PqProviderWaiters -Agent $Agent) }
    $selfUtc = ConvertTo-PqStateTime $SelfWaitSince
    $seniors = @($allWaiters | Where-Object {
        $null -ne $_ -and
        [int]$_.slot -ne $SelfSlot -and
        ($null -eq $selfUtc -or $_.waitSinceUtc -lt $selfUtc -or ($_.waitSinceUtc -eq $selfUtc -and [int]$_.slot -lt $SelfSlot))
    })
    if ($seniors.Count -ge $freeSlots) {
        return @{ yield = $true; senior = $seniors[0]; seniorCount = $seniors.Count; freeSlots = $freeSlots; reason = 'seniorWaiter' }
    }
    return @{ yield = $false; senior = $null; seniorCount = $seniors.Count; freeSlots = $freeSlots; reason = 'noSeniorWaiter' }
}

function Invoke-PqSlotYieldWait {
    param(
        [Parameter(Mandatory)][string]$Agent,
        [Parameter(Mandatory)][int]$SelfSlot,
        [Parameter(Mandatory)][int]$SeniorSlot,
        [int]$AgentMax = 1,
        [int]$MaxSeconds = $script:PqSlotYieldMaxSeconds,
        [scriptblock]$StopCheck = $null,
        [scriptblock]$WaiterCheck = $null,
        [AllowNull()]$AgentRecord = $null,
        [AllowNull()]$Registry = $null,
        [AllowNull()]$HostSessions = $null
    )
    $maxMs = if ($script:PqSlotYieldMaxMsOverride -gt 0) { [long]$script:PqSlotYieldMaxMsOverride } else { [long]$MaxSeconds * 1000 }
    $stepMs = if ($script:PqSlotYieldStepMsOverride -gt 0) { [int]$script:PqSlotYieldStepMsOverride } else { 1000 }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $maxMs) {
        if ($null -ne $StopCheck -and (& $StopCheck)) {
            return @{ ended = 'stop'; elapsedSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 2) }
        }
        $remaining = [int]($maxMs - $sw.ElapsedMilliseconds)
        if ($remaining -le 0) { break }
        $slotSleepMs = [Math]::Min($stepMs, [Math]::Max(10, $remaining))
        if ($slotSleepMs -ge 1000) { Wait-SzaFileDoDuration -Duration "${slotSleepMs}ms" }
        else { Start-Sleep -Milliseconds $slotSleepMs }
        if ($null -ne $StopCheck -and (& $StopCheck)) {
            return @{ ended = 'stop'; elapsedSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 2) }
        }
        $stillWaitingAndFree = if ($null -ne $WaiterCheck) {
            [bool](& $WaiterCheck)
        }
        else {
            $cmd = Get-Command -Name Get-PqAgentLiveCount -CommandType Function -ErrorAction Ignore
            $liveNow = if ($null -ne $cmd -and $cmd.Parameters.ContainsKey('AgentRecord') -and ($null -ne $AgentRecord -or $null -ne $Registry -or $null -ne $HostSessions)) {
                $splat = @{ Name = $Agent }
                if ($null -ne $AgentRecord) { $splat.AgentRecord = $AgentRecord }
                if ($null -ne $Registry) { $splat.Registry = $Registry }
                if ($null -ne $HostSessions) { $splat.HostSessions = $HostSessions }
                Get-PqAgentLiveCount @splat
            }
            else {
                Get-PqAgentLiveCount $Agent
            }
            (@(Get-PqProviderWaiters -Agent $Agent | Where-Object { [int]$_.slot -eq $SeniorSlot }).Count -gt 0) -and ($liveNow -lt $AgentMax)
        }
        if (-not $stillWaitingAndFree) {
            return @{ ended = 'taken'; elapsedSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 2) }
        }
    }
    return @{ ended = 'timeout'; elapsedSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 2) }
}
