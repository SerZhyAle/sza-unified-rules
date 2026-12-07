# The chat briefing reads local portfolio state and prints a compact text snapshot.
. (Join-Path $PSScriptRoot '../../spec_catalog/_quiz-questions.ps1')

function Write-PqBriefWorkers {
    $workers = @(Get-PqWorkerFiles | Sort-Object -Property slot)
    $stops = @(Get-PqStopFiles)
    $controls = @(if (Test-PqPaused) { 'paused' }
        foreach ($stop in $stops) {
            if ($stop.kind -ceq 'all') { "STOP ($($stop.level))" }
            else { "STOP $($stop.target) ($($stop.level))" }
        })
    $suffix = if ($controls.Count) { ' | ' + ($controls -join ', ') } else { '' }
    "Workers: $($workers.Count) active$suffix"
    foreach ($worker in $workers) {
        $target = if ($worker.key) { $worker.key } else { 'idle' }
        $agent = if ($worker.agent) { " ($($worker.agent))" } else { '' }
        "  $($worker.slot): $target$agent"
    }
}

function Write-PqBriefProviders($Registry) {
    'Providers:'
    $providers = @(Get-PqProviderStatus -Registry $Registry |
        Sort-Object -Property @{ Expression = { if ($_.position) { $_.position } else { [int]::MaxValue } } }, id)
    foreach ($provider in $providers) {
        $position = if ($provider.position) { "$($provider.position)." } else { '-' }
        $state = if ($provider.held) {
            $at = if ($provider.holdUntil) { ([DateTimeOffset]$provider.holdUntil).ToString('yyyy-MM-dd HH:mm zzz') } else { 'time unknown' }
            $event = if ($provider.holdKind -ceq 'resets') { 'reset' } else { 'next probe' }
            "limit reached ($event $at)"
        }
        elseif (-not $provider.position) { 'off' }
        elseif ($provider.cliFound) { 'ready' }
        else { 'CLI unavailable' }
        $availability = if ($provider.held -and -not $provider.cliFound) { ' | CLI unavailable' } else { '' }
        "  $position $($provider.id): $state$availability"
    }
}

function Write-PqBriefQuestions($Questions, $Registry) {
    "Owner questions and actions: $($Questions.count) ticket(s)"
    $paths = @{}
    foreach ($repo in $Registry.repos) { $paths[[string]$repo.key] = [string]$repo.path }
    foreach ($ticket in $Questions.tickets) {
        $pair = "$($ticket.repo):$($ticket.id)"
        $lines = @()
        try {
            $file = Resolve-PqRepoPathValue $paths[$ticket.repo] $ticket.file
            if ($ticket.file -and [IO.File]::Exists($file)) { $lines = [IO.File]::ReadAllLines($file) }
        }
        catch { }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $items = @(foreach ($item in (Get-OpenQuizItems -Note $ticket.note -Updated $ticket.updated -Lines $lines -IncludeCurrentBlock)) {
            $text = $item -creplace ' \(requires a current done or dropped mark in Owner inputs\)$', ''
            if ($seen.Add((ConvertTo-QuizFlatText $text))) { $text }
        })
        if ($items.Count -gt 0) {
            "  $pair | $($items[0])"
            foreach ($item in ($items | Select-Object -Skip 1)) { "    $item" }
        }
        elseif ($ticket.note -and $ticket.note -cnotmatch '\b(?:Q|DO):') { "  $pair | $($ticket.note)" }
        else { "  $pair | No open item text found. Check the ticket with /sq." }
    }
}

function Write-PqBriefReleases($Registry) {
    $releases = Get-PqReleases $Registry -ChannelsOnly
    $count = 0
    $reviews = @(foreach ($repo in $releases.repos) {
        foreach ($channel in $repo.channels) {
            $versions = @(foreach ($flight in $channel.inFlight) {
                if ($flight.state -cin @('submitted', 'pending')) {
                    "$($flight.version) ($($flight.state))"
                }
            })
            if (-not $versions.Count) { continue }
            $count += $versions.Count
            "  $($repo.key)/$($channel.key) $($channel.package) | $($versions -join ', ')"
        }
    })
    "Release reviews (recorded): $count"
    $reviews
    $errors = @($releases.repos | Where-Object error | ForEach-Object key)
    if ($errors.Count) { "Release ledgers unavailable: $($errors -join ', ')" }
    $warnings = @($releases.repos | Where-Object { $_.warnings.Count -gt 0 } | ForEach-Object key)
    if ($warnings.Count) { "Release ledger warnings: $($warnings -join ', ')" }
}

function Write-PqBriefPhoneInbox {
    try {
        $root = Resolve-InboxSpoolRoot ''
        $spool = Get-InboxSpoolAge -Root $root
    }
    catch {
        'Phone inbox: unavailable'
        return
    }
    if (-not $spool.present) {
        'Phone inbox: inbox folder unavailable'
        return
    }
    $handle = $null
    $watcher = 'not running'
    try {
        if ([Threading.Mutex]::TryOpenExisting((Get-InboxWatcherLockName -Root $root), [ref]$handle)) { $watcher = 'running' }
    }
    catch { $watcher = 'unknown' }
    finally { if ($handle) { $handle.Dispose() } }
    "Phone inbox: watcher $watcher | new $($spool.waiting), processing $($spool.processing), stale $($spool.stale), oldest $($spool.oldestAge)"
}

function Invoke-PqBrief {
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $registry = $read.registry
    $inbox = Get-PqInboxReport -Registry $registry -QueuePath (Get-PqQueuePath $registry) -Compact

    Write-PqBriefWorkers
    Write-PqBriefProviders $registry
    Write-PqBriefQuestions $inbox.kinds.questions $registry
    $counts = $inbox.counts
    "Other inbox: $($counts.tests) device tests, $($counts.outside) external, $($counts.chain) dependencies, $($counts.unbuilt) implemented"
    if ($inbox.skipped.Count) { "Ticket ledgers skipped: $($inbox.skipped -join ', ')" }

    $roots = $inbox.kinds.chain.roots
    "Largest chain roots: $($roots.Count) total"
    foreach ($root in ($roots | Select-Object -First 3)) {
        $state = if ($root.state -cin @('root', 'open') -and $root.status) { $root.status } else { $root.state }
        $held = if ($root.held) { ', held' } else { '' }
        "  $($root.pair) ($state$held) -> $($root.freesCount) ticket(s)"
    }

    "Stalled: $($inbox.stalled.count) ticket(s)"
    $oldest = $inbox.stalled.tickets | Sort-Object -Property @{ Expression = { -($_.ageSeconds ?? -1) } }, repo, id | Select-Object -First 5
    foreach ($ticket in $oldest) {
        "  $($ticket.repo):$($ticket.id) (idle $($ticket.idle), $($ticket.outcome), $($ticket.age))"
    }
    Write-PqBriefReleases $registry
    Write-PqBriefPhoneInbox
    'Collected in {0:F2} s' -f $stopwatch.Elapsed.TotalSeconds
    return 0
}
