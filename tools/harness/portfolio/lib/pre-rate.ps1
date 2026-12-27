# Background pre-rating of the next ungraded tickets (canon ticket CANONR-1261).
#
# Dot-source after loop.ps1 (rater.ps1, offer-limit.ps1), ledger-watch.ps1, queue-file.ps1, stop.ps1 and agents.ps1.
# Functions only: sets no preference and prints nothing.
#
#   Get-PqRateAhead -Registry            the registry's rateAhead (default 5; 0 turns the feature off).
#   Get-PqPreRateList -Registry [-Limit] the first tickets to rate, in the order of PORTFOLIO_QUEUE.md.
#   Test-PqPreRateTicket -Registry -RepoKey -TicketId -Context
#                                        one ticket against every skip reason: @{ ok; why; item }.
#   Read-PqPreRate / Set-PqPreRate       run\pre-rate.json: per 'repo:id' the spec's owner hash at the rating, the time
#                                        and the last failure; the newest 500 are kept.
#   Get-PqStaleRatingHash -Key -SpecPath the recorded owner hash when a rated line no longer matches the spec, else ''.
#   Start-PqPreRaterIfNeeded             start pre-rater.ps1 detached when there is something to rate.

$script:PqPreRateStatuses = @('Draft', 'Approved', 'Tactical', 'In Progress', 'Partial', 'Broken')
$script:PqPreRateKeep = 500
$script:PqPreRateRetryMinutes = 60
$script:PqPreRateQuietMinutes = 2
# A lease file younger than this counts as live; reading the real liveness costs a child process per repository.
$script:PqPreRateLeaseHours = 6
$script:PqPreRateNextMs = 0L

function Get-PqRateAhead($Registry) { return [int](Get-PqValue $Registry 'rateAhead' 5) }

function Get-PqPreRatePath { return [IO.Path]::Combine((Get-PqRoot), 'run', 'pre-rate.json') }

function Get-PqPreRateMutexName([string]$Purpose) {
    $key = ((Get-PqRoot) + '|' + $Purpose).ToLowerInvariant()
    return "sza-pq-$Purpose-" + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($key)))
}

function Read-PqPreRate {
    $map = @{}
    $path = Get-PqPreRatePath
    if (-not [IO.File]::Exists($path)) { return $map } # native-guard: polled path
    try {
        $doc = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path)) -AsHashtable -DateKind String
        if ($null -ne $doc -and $null -ne $doc.tickets) { foreach ($k in @($doc.tickets.Keys)) { $map[[string]$k] = $doc.tickets[$k] } }
    }
    catch { }
    return $map
}

# A rating clears the last failure; a failure (-Failed) keeps the hash of an earlier rating.
function Set-PqPreRate([string]$Key, [string]$Hash = '', [switch]$Failed) {
    $mutex = [Threading.Mutex]::new($false, (Get-PqPreRateMutexName 'prerate-file'))
    $held = $false
    try {
        try { $held = $mutex.WaitOne(5000) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { return }
        $map = Read-PqPreRate
        $now = [DateTime]::UtcNow.ToString('o')
        $old = if ($map.ContainsKey($Key)) { $map[$Key] } else { @{} }
        $map[$Key] = if ($Failed) { @{ hash = [string]$old['hash']; at = $now; failedAt = $now } }
                     else { @{ hash = $Hash; at = $now; failedAt = '' } }
        $keep = [ordered]@{}
        foreach ($k in @($map.Keys | Sort-Object -Property @{ Expression = { [string]$map[$_]['at'] } } -Descending | Select-Object -First $script:PqPreRateKeep)) { $keep[$k] = $map[$k] }
        $path = Get-PqPreRatePath
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        $tmp = "$path.tmp"
        [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject @{ tickets = $keep } -Depth 4), [Text.UTF8Encoding]::new($false))
        [IO.File]::Move($tmp, $path, $true)
    }
    finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

# A grade goes stale only when its line is still a rater's (not pinned, escalated or hand-written) and the recorded
# owner hash of the spec differs from the one it has now.
function Get-PqStaleRatingHash([string]$Key, [string]$SpecPath, $Records = $null) {
    if (-not $SpecPath) { return '' }
    if ($null -eq $Records) { $Records = Read-PqPreRate }
    if (-not $Records.ContainsKey($Key)) { return '' }
    $hash = [string]$Records[$Key]['hash']
    if (-not $hash -or -not (Test-PqSpecRatedByModel $SpecPath)) { return '' }
    $now = Get-PqSpecOwnerHash -SpecPath $SpecPath
    if (-not $now -or $now -ceq $hash) { return '' }
    return $hash
}

# What one list or one check reads once: the failures and hashes, the held and stopped repositories and tickets, and
# the tickets a live worker names.
function New-PqPreRateContext($Registry, $Queue = $null) {
    if ($null -eq $Queue) { $Queue = Read-PqQueueFile -Path (Get-PqQueuePath $Registry) }
    $heldRepos = @{}
    $heldTickets = @{}
    foreach ($h in @($Queue.held)) {
        if ($null -eq $h.id) { $heldRepos[[string]$h.repo] = $true } else { $heldTickets["$($h.repo):$($h.id)"] = $true }
    }
    foreach ($k in @(Get-PqStoppedRepos $Registry)) { $heldRepos[[string]$k] = $true }
    foreach ($s in @(Get-PqStopFiles)) {
        if ($s.kind -ceq 'repo') { $heldRepos[[string]$s.target] = $true }
        elseif ($s.kind -ceq 'ticket') { $heldTickets[[string]$s.target] = $true }
    }
    $taken = @{}
    foreach ($w in @(Get-PqWorkerFiles)) {
        if ($w.key) { $taken[[string]$w.key] = $true }
        if ($w.carry) { $taken[[string]$w.carry] = $true }
    }
    $repos = @{}
    foreach ($r in @($Registry.repos)) { $repos[[string]$r.key] = $r }
    return @{ queue = $Queue; repos = $repos; heldRepos = $heldRepos; heldTickets = $heldTickets; taken = $taken
        records = (Read-PqPreRate); paths = @{}; snapshots = @{} }
}

# Whether the header holds a number grade; anything else, an unreadable file included, is left to the full check.
function Test-PqPreRateGraded([string]$SpecPath) {
    $reader = $null
    try {
        # Disposed here: a `break` out of a PowerShell foreach leaves the file open and blocks the grade's write.
        $reader = [IO.StreamReader]::new($SpecPath) # native-guard: per queue row
        for ($n = 0; $n -lt 40; $n++) {
            $line = $reader.ReadLine()
            if ($null -eq $line) { break }
            if ($line.StartsWith('**Complexity:**')) { return ($line -cmatch '^\*\*Complexity:\*\*\s*\d') }
        }
    }
    catch { }
    finally { if ($null -ne $reader) { $reader.Dispose() } }
    return $false
}

function Test-PqPreRateTicket($Registry, [string]$RepoKey, [string]$TicketId, $Context) {
    $no = { param($why) return @{ ok = $false; why = $why; item = $null } }
    $repo = $Context.repos[$RepoKey]
    if ($null -eq $repo -or (Get-PqValue $repo 'enabled' $false) -ne $true) { return (& $no 'disabled') }
    if ((Get-PqValue $repo 'hold' $false) -eq $true -or $Context.heldRepos.ContainsKey($RepoKey)) { return (& $no 'held') }
    if (-not $Context.snapshots.ContainsKey($RepoKey)) {
        $paths = Get-PqRepoPaths -RepoPath ([string]$repo.path)
        $Context.paths[$RepoKey] = $paths
        $Context.snapshots[$RepoKey] = Get-PqLedgerSnapshot -Paths $paths -SkipArchive
    }
    $snap = $Context.snapshots[$RepoKey]
    $id = Resolve-PqSnapshotTicketId $snap $TicketId
    if (-not $id -or -not $snap.tickets.Contains($id)) { return (& $no 'unknown') }
    $key = "$RepoKey`:$id"
    if ($Context.heldTickets.ContainsKey($key)) { return (& $no 'held') }
    if ($script:PqPreRateStatuses -cnotcontains [string]$snap.tickets[$id].status) { return (& $no 'status') }
    if ($Context.taken.ContainsKey($key)) { return (& $no 'worker') }
    $lease = [IO.Path]::Combine([string]$Context.paths[$RepoKey].LeasesDir, "$id.json")
    if ([IO.File]::Exists($lease) -and ([DateTime]::UtcNow - [IO.File]::GetLastWriteTimeUtc($lease)).TotalHours -lt $script:PqPreRateLeaseHours) { return (& $no 'leased') } # native-guard: per candidate
    $record = $Context.records[$key]
    if ($null -ne $record -and $record['failedAt']) {
        $failed = [DateTimeOffset]::Parse([string]$record['failedAt'], [Globalization.CultureInfo]::InvariantCulture)
        if (([DateTimeOffset]::UtcNow - $failed).TotalMinutes -lt $script:PqPreRateRetryMinutes) { return (& $no 'failed') }
    }
    # Most rows are graded already: a plain read drops them, where Get-PqTicketLevelInfo costs tens of ms a ticket.
    if ($null -eq $record -and (Test-PqPreRateGraded ([IO.Path]::Combine([string]$snap.root, [string]$snap.tickets[$id].file)))) { return (& $no 'notDue') }
    $info = Get-PqTicketLevelInfo -RepoPath ([string]$repo.path) -TicketId $id -Snapshot $snap
    $stale = ''
    if (-not (Test-PqRaterDue -Registry $Registry -Info $info -Key $key -Tried $null)) {
        if ($info.pinned) { return (& $no 'notDue') }
        $stale = Get-PqStaleRatingHash -Key $key -SpecPath $info.spec -Records $Context.records
        if (-not $stale) { return (& $no 'notDue') }
    }
    if (([DateTime]::UtcNow - [IO.File]::GetLastWriteTimeUtc($info.spec)).TotalMinutes -lt $script:PqPreRateQuietMinutes) { return (& $no 'fresh') }
    return @{ ok = $true; why = ''; item = @{ key = $key; repo = $RepoKey; id = $id; info = $info; stale = $stale } }
}

function Get-PqPreRateList($Registry, [int]$Limit = -1) {
    if ($Limit -lt 0) { $Limit = Get-PqRateAhead $Registry }
    $out = [Collections.Generic.List[object]]::new()
    if ($Limit -le 0 -or @(Get-PqRaters $Registry).Count -eq 0) { return $out.ToArray() }
    $context = New-PqPreRateContext $Registry
    $seen = @{}
    foreach ($row in @($context.queue.rows)) {
        if ($out.Count -ge $Limit) { break }
        if ($row.kind -cne 'ticket') { continue }
        try { $check = Test-PqPreRateTicket $Registry ([string]$row.repo) ([string]$row.id) $context } catch { continue }
        if (-not $check.ok -or $seen.ContainsKey($check.item.key)) { continue }
        $seen[$check.item.key] = $true
        $out.Add($check.item)
    }
    return $out.ToArray()
}

# The provider of a rater is the agent record that runs the same command against the same endpoint.
function Test-PqRaterProviderHeld($Registry, $Rater) {
    $endpoint = { param($rec) [string](Get-PqValue (Get-PqValue $rec 'env') 'ANTHROPIC_BASE_URL' '') }
    foreach ($a in @(Get-PqValue $Registry 'agents' @())) {
        if ($null -eq $a) { continue }
        if ([string](Get-PqValue $a 'command' '') -cne [string](Get-PqValue $Rater 'command' '')) { continue }
        if ((& $endpoint $a) -cne (& $endpoint $Rater)) { continue }
        if (Test-PqAgentHeld (Get-PqAgentHold ([string]$a.name)) $a) { return $true }
    }
    return $false
}

function Test-PqPreRaterRunning {
    $mutex = [Threading.Mutex]::new($false, (Get-PqPreRateMutexName 'prerater'))
    try {
        try { if (-not $mutex.WaitOne(0)) { return $true } } catch [Threading.AbandonedMutexException] { }
        $mutex.ReleaseMutex()
        return $false
    }
    finally { $mutex.Dispose() }
}

# Never throws: a failure here must not touch the pass that called it. -Throttle limits the caller to one look a minute.
function Start-PqPreRaterIfNeeded {
    param($Registry = $null, [string]$HarnessRoot = '', [switch]$Throttle,
        # Test seam: replaces the process start.
        [scriptblock]$Starter = $null)
    try {
        if ($Throttle) {
            if ([Environment]::TickCount64 -lt $script:PqPreRateNextMs) { return 'throttled' }
            $script:PqPreRateNextMs = [Environment]::TickCount64 + 60000
        }
        if ($null -eq $Registry) {
            $read = Read-PqRegistry
            if (-not $read.ok) { return 'no-registry' }
            $Registry = $read.registry
        }
        if ((Get-PqRateAhead $Registry) -le 0) { return 'off' }
        $raters = @(Get-PqRaters $Registry)
        if ($raters.Count -eq 0) { return 'off' }
        if (Test-PqPaused) { return 'paused' }
        if (@(Get-PqStopFiles | Where-Object { $_.kind -ceq 'all' }).Count -gt 0) { return 'stopped' }
        if (@($raters | Where-Object { -not (Test-PqRaterProviderHeld $Registry $_) }).Count -eq 0) { return 'limit' }
        if (Test-PqPreRaterRunning) { return 'running' }
        if (@(Get-PqPreRateList $Registry).Count -eq 0) {
            # Building an empty list costs seconds on a large portfolio: look again later.
            if ($Throttle) { $script:PqPreRateNextMs = [Environment]::TickCount64 + 300000 }
            return 'empty'
        }
        if (-not $HarnessRoot) { $HarnessRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..')) }
        $script = [IO.Path]::Combine($HarnessRoot, 'portfolio', 'pre-rater.ps1')
        if (-not [IO.File]::Exists($script)) { return 'missing' } # native-guard: before spawn
        if ($null -ne $Starter) { & $Starter $script; return 'spawned' }
        $psi = [Diagnostics.ProcessStartInfo]::new([Environment]::ProcessPath)
        foreach ($a in @('-NoProfile', '-File', $script)) { $psi.ArgumentList.Add($a) }
        # ShellExecute passes no handles down: an inherited stdout pipe would keep the caller waiting.
        $psi.UseShellExecute = $true
        $psi.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
        $saved = $env:SZA_PORTFOLIO_ROOT
        try {
            $env:SZA_PORTFOLIO_ROOT = Get-PqRoot
            $proc = [Diagnostics.Process]::Start($psi)
            if ($null -ne $proc) { $proc.Dispose() }
        }
        finally { $env:SZA_PORTFOLIO_ROOT = $saved }
        return 'spawned'
    }
    catch { return "error: $($_.Exception.Message)" }
}
