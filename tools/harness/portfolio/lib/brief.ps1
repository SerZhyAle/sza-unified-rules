# The chat briefing reads local portfolio state and prints a compact text snapshot.
. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }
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
        $pinnedRepo = [string](Get-PqValue $worker 'pinnedRepo' '')
        $strictRepo = [bool](Get-PqValue $worker 'strictRepo' $false)
        $workMode = [string](Get-PqValue $worker 'workMode' '')
        $pinTag = ''
        if ($pinnedRepo -and $workMode -cin @('pinned', 'fallback', 'idle') -and -not ($strictRepo -and $workMode -ceq 'fallback')) {
            if ($strictRepo) {
                $pinTag = if ($workMode -ceq 'idle') { " [pinned=$pinnedRepo, strict, idle]" } else { " [pinned=$pinnedRepo, strict]" }
            }
            elseif ($workMode -ceq 'fallback') {
                $pinTag = " [pinned=$pinnedRepo, fallback]"
            }
            elseif ($workMode -ceq 'idle') {
                $pinTag = " [pinned=$pinnedRepo, idle]"
            }
            else {
                $pinTag = " [pinned=$pinnedRepo]"
            }
        }
        "  $($worker.slot): $target$agent$pinTag"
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
            if ($provider.holdReason -ceq 'server-down') { "server does not answer ($event $at)" } else { "limit reached ($event $at)" }
        }
        elseif ($null -ne $provider.reserve -and $provider.reserve.blocked) {
            # TASK-FLOW 0.70: the owner's weekly reserve keeps the robots off the subscription until the week resets.
            "weekly reserve $($provider.reserve.percent)% kept for the owner (robots stopped until $(([DateTimeOffset]$provider.reserve.until).ToString('yyyy-MM-dd HH:mm zzz')))"
        }
        elseif ($provider.localMemoryHold) { "held - $($provider.localMemoryHold)" }
        elseif (-not $provider.position) { 'off' }
        elseif ($provider.cliFound) { 'ready' }
        else { 'CLI unavailable' }
        $availability = if ($provider.held -and -not $provider.cliFound) { ' | CLI unavailable' } else { '' }
        "  $position $($provider.id): $state$availability"
    }
}

function Write-PqBriefQuestions($Questions, $Registry) {
    $paths = @{}
    foreach ($repo in $Registry.repos) { $paths[[string]$repo.key] = [string]$repo.path }
    $idPrefixes = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($ticket in @($Questions.tickets)) {
        if ([string]$ticket.id -match '^(.*?[^\d])\d+$') { [void]$idPrefixes.Add($Matches[1]) }
    }
    $prefixArr = @($idPrefixes)
    $regularEntries = [Collections.Generic.List[string]]::new()
    $regularCount = 0
    $approvalTotal = 0
    $approvalByRepo = [ordered]@{}
    if (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache') {
        Add-SzaFileDoTextCache -Path @(foreach ($ticket in @($Questions.tickets)) {
                if ($ticket.file) { try { Resolve-PqRepoPathValue $paths[$ticket.repo] $ticket.file } catch { } }
            })
    }
    foreach ($ticket in $Questions.tickets) {
        $pair = "$($ticket.repo):$($ticket.id)"
        $lines = @()
        try {
            $file = Resolve-PqRepoPathValue $paths[$ticket.repo] $ticket.file
            if ($ticket.file -and [IO.File]::Exists($file)) { $lines = @(Get-SzaFileDoTextLines -Path $file) } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        }
        catch { }
        $src = Get-OpenQuizItemSources -Note $ticket.note -Updated $ticket.updated -Lines $lines -IncludeCurrentBlock
        $items = [Collections.Generic.List[string]]::new()
        $seenQ = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($q in (@($src.noteQuestions) + @($src.blockQuestions))) {
            $k = Get-QuizShareKey $q $prefixArr
            if ($seenQ.Add($k)) { $items.Add("Q: $(ConvertTo-QuizFlatText $q)") }
        }
        $noteActionKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $uniqueNoteActions = [Collections.Generic.List[string]]::new()
        foreach ($a in @($src.noteActions)) {
            $k = Get-QuizShareKey $a $prefixArr
            if ($noteActionKeys.Add($k)) { $uniqueNoteActions.Add((ConvertTo-QuizFlatText $a)) }
        }
        $extraActionKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $extraSpecActions = [Collections.Generic.List[string]]::new()
        foreach ($a in (@($src.ownerActions) + @($src.blockActions))) {
            $k = Get-QuizShareKey $a $prefixArr
            if (-not $noteActionKeys.Contains($k) -and $extraActionKeys.Add($k)) {
                $extraSpecActions.Add((ConvertTo-QuizFlatText $a))
            }
        }
        if ($uniqueNoteActions.Count -gt 0) {
            foreach ($a in $uniqueNoteActions) { $items.Add("DO: $a") }
            if ($extraSpecActions.Count -gt 0) {
                $word = if ($extraSpecActions.Count -eq 1) { 'line' } else { 'lines' }
                $items.Add("(+ $($extraSpecActions.Count) older open DO $word in the spec)".Replace('+ ', '+'))
            }
        }
        else {
            foreach ($a in $extraSpecActions) { $items.Add("DO: $a") }
        }
        $hasOpenApproval = (@($src.noteApprovals).Count + @($src.ownerApprovals).Count + @($src.blockApprovals).Count) -gt 0
        if ($hasOpenApproval) {
            $approvalTotal++
            $repoKey = [string]$ticket.repo
            if (-not $approvalByRepo.Contains($repoKey)) { $approvalByRepo[$repoKey] = 0 }
            $approvalByRepo[$repoKey]++
            if ($items.Count -eq 0) { continue }
        }
        $regularCount++
        if ($items.Count -gt 0) {
            $regularEntries.Add("  $pair | $($items[0])")
            foreach ($item in ($items | Select-Object -Skip 1)) { $regularEntries.Add("    $item") }
        }
        elseif ($ticket.note -and $ticket.note -cnotmatch '\b(?:Q|DO|APPROVE):') { $regularEntries.Add("  $pair | $($ticket.note)") }
        else { $regularEntries.Add("  $pair | No open item text found. Check the ticket with /sq.") }
    }
    "Owner questions and actions: $regularCount ticket(s)"
    foreach ($entryLine in $regularEntries) { $entryLine }
    if ($approvalTotal -gt 0) {
        $repoCounts = @($approvalByRepo.GetEnumerator() | ForEach-Object { "$($_.Key): $($_.Value)" }) -join ', '
        "Pending approvals: $approvalTotal ($repoCounts) - run /sq"
    }
}

function Get-PqBriefReleaseLines($Releases) {
    # One in-flight review per channel: RELEASE-LEDGER 0.4 rule 7 folds an older version out once a newer pending,
    # submitted or live event exists, and the older reviews that were folded are counted at the end of the block.
    $count = 0
    $folded = 0
    $reviews = @(foreach ($repo in $Releases.repos) {
        foreach ($channel in $repo.channels) {
            $flights = @($channel.inFlight | Where-Object { $_.state -cin @('submitted', 'pending') } | Select-Object -First 1)
            $folded += @(Get-RlProp $channel 'superseded' | Where-Object { $null -ne $_ -and $_.state -cin @('submitted', 'pending') }).Count
            if (-not $flights.Count) { continue }
            $count += 1
            "  $($repo.key)/$($channel.key) $($channel.package) | $($flights[0].version) ($($flights[0].state))"
        }
    })
    "Release reviews (recorded): $count"
    $reviews
    $errors = @($Releases.repos | Where-Object error | ForEach-Object key)
    if ($errors.Count) { "Release ledgers unavailable: $($errors -join ', ')" }
    $warnings = @($Releases.repos | Where-Object { $_.warnings.Count -gt 0 } | ForEach-Object key)
    if ($warnings.Count) { "Release ledger warnings: $($warnings -join ', ')" }
    if ($folded -gt 0) { "(+$folded superseded, see pq releases)" }
}

function Write-PqBriefReleases($Registry) {
    $releases = Get-PqReleases $Registry -ChannelsOnly
    Get-PqBriefReleaseLines $releases
    Get-PqThreadBriefLines $releases
}

# CANONR-0392: repositories with 10 or more Implemented tickets since their last recorded build, one line, or nothing.
function Write-PqBriefUnbuilt($Registry) {
    try {
        $gathered = Get-PqInboxRows $Registry -WaitingOnly
        $line = Format-PqClosedUnbuiltLine (Get-PqUnbuiltBacklog -Registry $Registry -Rows $gathered.rows -Skipped $gathered.skipped)
    }
    catch { return }
    if ($line) { $line }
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

function Format-PqDailyWatchBriefLine($State) {
    if ($null -eq $State) { return '' }
    $date = [string](Get-PqValue $State 'checkedDate')
    if (-not $date) {
        $at = [string](Get-PqValue $State 'checkedAt')
        $date = if ($at.Length -ge 10) { $at.Substring(0, 10) } else { 'unknown' }
    }
    $alerts = [int](Get-PqValue $State 'alertCount')
    $unreplied = [int](Get-PqValue $State 'unrepliedReviews')
    $issues = [int](Get-PqValue $State 'errorIssues')
    $forum = [int](Get-PqValue $State 'forumAlerts')
    $errors = [int](Get-PqValue $State 'errorCount')
    if ($alerts -eq 0 -and $unreplied -eq 0 -and $issues -eq 0 -and $forum -eq 0 -and $errors -eq 0) {
        return "Daily watch ($date): clean"
    }
    $errPart = if ($errors -gt 0) { " | errors: $errors" } else { '' }
    return "Daily watch ($date): $alerts alert(s) | store: $unreplied unreplied review(s), $issues crash/ANR issue(s) | forum: $forum alert(s)$errPart"
}

function Format-PqDailyWatchRunLines($Record, [datetime]$Now) {
    # The run record of the daily routine: when it ran, what it counted, which part it could not read. A routine that
    # stopped running is said first, because its counts are then old news.
    $at = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse([string](Get-PqValue $Record 'finishedAt'), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$at)) { return @() }
    $stamp = $at.LocalDateTime.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
    $hours = [int][Math]::Floor(($Now - $at.LocalDateTime).TotalHours)
    $c = Get-PqValue $Record 'counts'
    $head = if ($hours -ge 26) { "Daily watch did not run for $hours h, last run ${stamp}:" } else { "Daily watch ${stamp}:" }
    $line = "$head $([int](Get-PqValue $c 'publish')) to publish, $([int](Get-PqValue $c 'stuck')) stuck, $([int](Get-PqValue $c 'answer')) to answer, $([int](Get-PqValue $c 'crash')) with crashes, $([int](Get-PqValue $c 'review')) in review"
    $names = @{ play = 'Play Console'; microsoft = 'Partner Center'; forums = 'forums'; mail = 'Reddit letters'; console = 'consoles'; store = 'store watch'; forum = 'forum watch'; releases = 'release probe'; externalBlocks = 'external waits' }
    $missing = @()
    $parts = Get-PqValue $Record 'parts'
    if ($null -ne $parts) {
        $missing = @(foreach ($p in $parts.PSObject.Properties) {
                if ([string](Get-PqValue $p.Value 'status') -ceq 'ok') { continue }
                $why = [string](Get-PqValue $p.Value 'reason')
                if ($why.Length -gt 80) { $why = $why.Substring(0, 78) + '..' }
                "$($names[$p.Name] ?? $p.Name)$(if ($why) { " ($why)" })"
            })
    }
    if ($missing.Count) { $line += " | not read: $($missing -join ', ')" }
    $line
    $report = [string](Get-PqValue $Record 'reportPath')
    if ($report) { "  report: $report" }
}

function Write-PqBriefDailyWatch {
    try {
        $runPath = Join-Path (Get-PqRoot) 'daily-watch-run.json'
        if (Test-SzaFileDoPath -Path $runPath -PathType Leaf -DotNet) {
            $record = (Get-SzaFileDoText -Path $runPath) | ConvertFrom-Json -Depth 20 -DateKind String
            $lines = @(Format-PqDailyWatchRunLines $record (Get-Date))
            if ($lines.Count) { return $lines }
        }
        $path = Join-Path (Get-PqRoot) 'daily-watch-state.json'
        if (-not (Test-SzaFileDoPath -Path $path -PathType Leaf -DotNet)) { return }
        $state = (Get-SzaFileDoText -Path $path) | ConvertFrom-Json -Depth 10
        $line = Format-PqDailyWatchBriefLine $state
        if ($line) { $line }
    }
    catch { return }
}

function Write-PqBriefOwnPrograms($Registry) {
    try {
        if (-not (Test-SzaFunction Read-PqOwnProgramsAdoption)) { return }
        $adoption = Read-PqOwnProgramsAdoption -Registry $Registry
        if ($null -eq $adoption -or -not $adoption.present) { return }
        foreach ($line in @(Format-PqOwnProgramsLines $adoption)) { $line }
    }
    catch { return }
}

function Write-PqBriefCrossAudit($Registry) {
    try {
        if (-not (Test-SzaFunction Get-PqCrossAuditConfig) -or -not (Test-SzaFunction Get-PqCrossAuditSummary)) { return }
        $enabled = [bool](Get-PqCrossAuditConfig -Registry $Registry).enabled
        $sum = Get-PqCrossAuditSummary
        if (-not $enabled -and [int]$sum.pending -eq 0 -and [int]$sum.skipped -eq 0 -and [int]$sum.capped -eq 0) { return }
        "Cross-audit: $(if ($enabled) { 'on' } else { 'off' }) | pending $($sum.pending), skipped $($sum.skipped) (noQualifyingReviewer $($sum.skippedNoReviewer), auditFailed $($sum.skippedFailed)), capped $($sum.capped)"
    }
    catch { return }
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
    Write-PqBriefUnbuilt $registry
    Write-PqBriefPhoneInbox
    Write-PqBriefDailyWatch
    . (Join-Path $PSScriptRoot 'night.ps1')
    Get-PqNightLines $registry
    Write-PqBriefOwnPrograms $registry
    Write-PqBriefCrossAudit $registry
    . (Join-Path $PSScriptRoot 'safety-net.ps1')
    Get-PqBriefSafetyLines $registry
    'Collected in {0:F2} s' -f $stopwatch.Elapsed.TotalSeconds
    return 0
}
