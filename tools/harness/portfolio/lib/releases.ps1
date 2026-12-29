# pq releases - the release ledgers of every registered repository, read-only (RELEASE-LEDGER 0.1, canon S0092).
#
# Get-PqReleases reads each registered repository's ledger folder (its own .sza-profile.json paths.releasesDir, else the
# shipped default) through the ledger library of tools/harness/releases, in the project order (registry rank). It
# writes nothing, calls no channel and starts no probe: what it shows is what the repositories recorded. A repository
# without a ledger folder is listed with hasLedger false; a ledger that cannot be read is listed with its error, and the
# others are still read.

. (Join-Path $PSScriptRoot '..\..\releases\_lib.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')
}

function Get-PqReleases($Registry, [switch]$ChannelsOnly, [string[]]$Only, [switch]$BuildsOnly) {
    # -BuildsOnly reads builds.json alone (the unbuilt figure): channels, history and threads stay empty.
    $order = @(Get-PqRepoOrder $Registry)
    if ($PSBoundParameters.ContainsKey('Only')) { $order = @($order | Where-Object { @($Only) -ccontains [string]$_.key }) }
    $rows = [System.Collections.Generic.List[object]]::new()
    # Every repository's profile, then every ledger file, with one call each (CANONR-0818).
    if (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache') {
        $keys = @($order | ForEach-Object { [string]$_.key })
        $repoPaths = @(foreach ($r in @($Registry.repos)) {
                $p = [string](Get-PqValue $r 'path')
                if ($keys -ccontains [string](Get-PqValue $r 'key') -and $p -and [IO.Directory]::Exists($p)) { $p } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
            })
        Add-SzaFileDoTextCache -Path @(foreach ($p in $repoPaths) { Join-Path $p '.sza-profile.json' })
        Add-SzaFileDoTextCache -Path @(foreach ($p in $repoPaths) {
                try {
                    $files = Get-RlFiles (Resolve-RlDirForRepo $p)
                    if ($BuildsOnly) { $files.Builds } else { $files.Channels; $files.Builds; $files.History }
                } catch { }
            })
    }
    foreach ($o in $order) {
        $repo = @($Registry.repos) | Where-Object { [string](Get-PqValue $_ 'key') -ceq $o.key } | Select-Object -First 1
        if ($null -eq $repo) { continue }
        $path = [string](Get-PqValue $repo 'path')
        $row = [ordered]@{
            key = $o.key; rank = $o.rank; path = $path; dir = $null; hasLedger = $false; error = $null
            builds = @(); lastBuild = $null; channels = @(); threads = @(); unpublished = @(); events = 0; warnings = @()
        }
        try {
            if (-not [IO.Directory]::Exists($path)) { throw "the repository path does not exist" } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
            $dir = Resolve-RlDirForRepo $path
            $row.dir = ConvertTo-RlRepoPath -RepoRoot $path -Path $dir
            if ($BuildsOnly) {
                if ([IO.Directory]::Exists($dir)) { # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
                    $row.builds = [object[]]@((Read-RlBuilds $dir).builds)
                    $row.hasLedger = $true
                }
            }
            elseif ([IO.Directory]::Exists($dir)) { # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
                $snap = Get-RlSnapshot $dir -ChannelsOnly:$ChannelsOnly
                $row.hasLedger = $true
                $row.builds = [object[]]$snap.builds
                $row.lastBuild = @($snap.builds | Sort-Object -Property @{ Expression = { $t = ConvertTo-RlInstant ([string](Get-RlProp $_ 'builtAt')); if ($t) { $t.UtcTicks } else { 0 } } } -Descending) | Select-Object -First 1
                $row.channels = [object[]]@($snap.channels | ForEach-Object {
                        [pscustomobject]@{ key = $_.key; channel = $_.channel; kind = $_.kind; package = $_.package; title = $_.title; status = $_.status; live = $_.live; inFlight = [object[]]$_.inFlight; superseded = [object[]]@(Get-RlProp $_ 'superseded' | Where-Object { $null -ne $_ }); events = $_.events; legacyApi = $_.legacyApi }
                    })
                $row.threads = [object[]]@(Get-PqThreadUpdates -Repo $o.key -Channels $row.channels)
                $row.unpublished = [object[]]$snap.unpublished
                $row.events = $snap.events
                $row.warnings = [object[]]$snap.warnings
            }
        } catch {
            $row.error = $_.Exception.Message
        }
        $rows.Add([pscustomobject]$row)
    }
    return [pscustomobject]@{ generatedAt = (Get-RlNow); repos = [object[]]$rows.ToArray() }
}

function Get-PqShipFigures {
    # TASK-FLOW 0.79 item D: unshipped work, the share of the window that went to shipped tickets, and why the
    # window's new tickets exist. Read only; a repository with no shipment record says so instead of showing zeros.
    param($Registry, $Runs, [datetime]$Since)
    $result = [ordered]@{ repos = [ordered]@{}; total = $null }
    $total = [ordered]@{ unshipped = 0; passes = 0; shippedPasses = 0; costUsd = 0.0; shippedCostUsd = 0.0 }
    $sinceDay = $Since.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    $byRepo = @{}
    foreach ($run in @($Runs)) {
        $key = [string](Get-PqValue $run 'repo' '')
        if (-not $byRepo.ContainsKey($key)) { $byRepo[$key] = [Collections.Generic.List[object]]::new() }
        $byRepo[$key].Add($run)
    }
    foreach ($repo in @($Registry.repos)) {
        $key = [string]$repo.key
        try {
            $paths = Get-PqRepoPaths -RepoPath ([string]$repo.path)
            $shipped = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            $kinds = [ordered]@{}
            $records = $false
            $unshipped = 0; $oldest = ''
            foreach ($path in @($paths.Ledger, $paths.Archive)) {
                if (-not [IO.File]::Exists($path)) { continue } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
                $live = $path -ceq $paths.Ledger
                $text = Get-SzaFileDoText -Path $path -PreserveEol
                foreach ($line in $text.TrimStart([char]0xFEFF).Split("`n")) {
                    if (-not $line.Trim()) { continue }
                    try { $row = ConvertFrom-Json -InputObject $line -DateKind String } catch { continue }
                    $shipments = @(Get-PqValue $row 'shipments' @() | Where-Object { $null -ne $_ })
                    $has = $shipments.Count -gt 0
                    $inWindow = @($shipments | Where-Object { [string]::CompareOrdinal([string](Get-PqValue $_ 'date' ''), $sinceDay) -ge 0 }).Count -gt 0
                    if ($has) { $records = $true }
                    if ($inWindow) {
                        foreach ($id in @(Get-PqValue $row 'id' '') + @(Get-PqValue $row 'formerIds' @())) { if ($id) { [void]$shipped.Add([string]$id) } }
                    }
                    if (-not $has -and $live -and [string](Get-PqValue $row 'status' '') -ceq 'Implemented') {
                        $unshipped++
                        $updated = [string](Get-PqValue $row 'updated' '')
                        if ($updated.Length -ge 10 -and (-not $oldest -or [string]::CompareOrdinal($updated.Substring(0, 10), $oldest) -lt 0)) { $oldest = $updated.Substring(0, 10) }
                    }
                    if ([string]::CompareOrdinal([string](Get-PqValue $row 'created' ''), $sinceDay) -ge 0) {
                        $kind = [string](Get-PqValue $row 'kind' '')
                        if ($kind -cnotin 'split', 'finding', 'walk', 'owner', 'campaign') { $kind = 'not recorded' }
                        $kinds[$kind] = 1 + [int]$kinds[$kind]
                    }
                }
            }
            $f = [ordered]@{ records = $records; unshipped = $unshipped; oldest = $oldest; passes = 0; shippedPasses = 0; costUsd = 0.0; shippedCostUsd = 0.0; kinds = $kinds }
            foreach ($run in @($byRepo[$key] | Where-Object { $null -ne $_ })) {
                $cost = [double](Get-PqValue $run 'costUsd' 0)
                $f.passes++; $f.costUsd += $cost
                if ($shipped.Contains([string](Get-PqValue $run 'id' ''))) { $f.shippedPasses++; $f.shippedCostUsd += $cost }
            }
            foreach ($field in @($total.Keys)) { $total[$field] += $f[$field] }
            $result.repos[$key] = $f
        }
        catch { $result.repos[$key] = [ordered]@{ error = $_.Exception.Message } }
    }
    $result.total = $total
    return $result
}

function Format-PqShipLines($Ship) {
    $pct = { param($part, $whole) if ($whole -gt 0) { '{0:0}%' -f (100.0 * $part / $whole) } else { 'n/a' } }
    $line = { param($name, $f) '  {0,-18} unshipped {1}{2}; to shipped tickets: {3} of {4} passes ({5}), {6} of dollars' -f $name, $f.unshipped,
        $(if ($f['oldest']) { " (oldest $($f['oldest']))" } else { '' }), $f.shippedPasses, $f.passes, (& $pct $f.shippedPasses $f.passes), (& $pct $f.shippedCostUsd $f.costUsd) }
    'shipping (unshipped: Implemented rows with no shipment record; shares: tickets shipped within this window):'
    foreach ($k in $Ship.repos.Keys) {
        $f = $Ship.repos[$k]
        if ($f.Contains('error')) { "  {0,-18} not available ({1})" -f $k, $f.error }
        elseif (-not $f.records) { "  {0,-18} no shipment records" -f $k }
        else { & $line $k $f }
    }
    & $line 'total' $Ship.total
    'new tickets by kind:'
    foreach ($k in $Ship.repos.Keys) {
        $kinds = Get-PqValue $Ship.repos[$k] 'kinds' $null
        if ($null -eq $kinds -or $kinds.Count -eq 0) { continue }
        "  {0,-18} {1}" -f $k, (@($kinds.Keys | ForEach-Object { "$_ $($kinds[$_])" }) -join ', ')
    }
}

function Get-PqClosedUnbuilt {
    # Closed without a build, per registered repository (S0135, TASK-FLOW 0.36), counted and never asked of a pass.
    # -Releases: Get-PqReleases' result. -Tickets and -Skipped: rows and skipped of Get-PqInboxRows ("<key> - <why>").
    param($Releases, $Tickets, $Skipped)
    $out = [ordered]@{}
    # The rows of every repository in one pass; a pipeline per repository costs more than the figure.
    $byRepo = [Collections.Generic.Dictionary[string, Collections.Generic.List[object]]]::new([StringComparer]::Ordinal)
    foreach ($t in @($Tickets)) {
        if ($null -eq $t) { continue }
        $k = [string]$t.repo
        if (-not $byRepo.ContainsKey($k)) { $byRepo[$k] = [Collections.Generic.List[object]]::new() }
        $byRepo[$k].Add($t)
    }
    foreach ($x in @($Releases.repos)) {
        $key = [string]$x.key
        $entry = [ordered]@{ available = $false; why = ''; lastBuiltAt = ''; lastKind = ''; implemented = $null; sinceBuild = $null }
        $out[$key] = $entry
        if ($x.error) { $entry.why = "release ledger not read: $($x.error)"; continue }
        if (-not $x.hasLedger) { $entry.why = 'no release ledger'; continue }
        if (@(@($Skipped) | Where-Object { ([string]$_).StartsWith("$key - ", [StringComparison]::Ordinal) }).Count -gt 0) { $entry.why = 'ticket ledger not read'; continue }
        $mine = [object[]]@(if ($byRepo.ContainsKey($key)) { $byRepo[$key] })
        $f = Get-RlClosedSinceBuild -Builds ([object[]]@($x.builds)) -Tickets $mine
        $entry.implemented = $f.atStatus
        if (-not $f.lastBuiltAt) { $entry.why = 'no build recorded'; continue }
        $entry.available = $true
        $entry.lastBuiltAt = $f.lastBuiltAt
        $entry.lastKind = $f.lastKind
        $entry.sinceBuild = $f.sinceBuild
    }
    return $out
}

function Format-PqReleaseChannel($C) {
    $parts = [System.Collections.Generic.List[string]]::new()
    if ($null -ne $C.live) { $parts.Add("live $($C.live.version) ($(Format-RlDay $C.live.at))") }
    foreach ($f in @($C.inFlight)) { $parts.Add("$($f.state) $($f.version) ($(Format-RlDay $f.at))") }
    if ($parts.Count -eq 0) { $parts.Add($(if ($C.status -ne 'none') { $C.status } else { 'nothing recorded' })) }
    $legacy = [int](Get-RlProp $C 'legacyApi')
    if ($legacy -gt 0) { $parts.Add("$legacy legacy Play API row(s) not counted") }
    return ($parts -join '; ')
}

# ---- forum threads that fell behind a release (CANONR-0406, PROMOTION section 1 rule 7) ----

function Get-PqThreadUpdates {
    # One row per forum thread of a repository: a channel whose key is 'forum' or starts with 'forum-' (a naming
    # convention of this reader, not a RELEASE-LEDGER field). The version the thread names is the channel's live version;
    # the public one is the newest live version of a github channel of the same package, where the thread's files come
    # from. state: current; waiting (behind, but its last post is younger than one calendar month); due; unknown (no
    # post recorded, or no live github version to compare with), with the reason in why.
    param([Parameter(Mandatory)][string]$Repo, [AllowEmptyCollection()][object[]]$Channels = @())
    $now = ConvertTo-RlInstant (Get-RlNow)
    foreach ($c in @($Channels | Where-Object { [string]$_.key -cmatch '^forum(-|$)' })) {
        $row = [ordered]@{
            repo = $Repo; key = [string]$c.key; package = [string]$c.package; state = 'unknown'; why = ''
            posted = ''; postedAt = ''; public = ''; dueOn = ''; url = ''
        }
        $public = @($Channels | Where-Object { [string]$_.kind -ceq 'github' -and [string]$_.package -ceq $row.package -and $null -ne $_.live } |
                Sort-Object -Property @{ Expression = { (ConvertTo-RlInstant ([string]$_.live.at)).UtcTicks } } -Descending | Select-Object -First 1)
        if ($public.Count -gt 0) { $row.public = [string]$public[0].live.version }
        if ($null -eq $c.live) { $row.why = 'no post recorded' }
        else {
            $row.posted = [string]$c.live.version
            $row.postedAt = [string]$c.live.at
            $row.url = [string](Get-RlProp $c.live 'url')
            $due = (ConvertTo-RlInstant $row.postedAt).AddMonths(1)
            if (-not $row.public) { $row.why = "no live github version of package $($row.package)" }
            elseif (Test-RlVersionMatch $row.posted $row.public) { $row.state = 'current' }
            else {
                $row.dueOn = $due.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
                $row.state = if ($now.Date -ge $due.Date) { 'due' } else { 'waiting' }
            }
        }
        [pscustomobject]$row
    }
}

function Format-PqThreadLine {
    # One thread as pq releases prints it under its channel; '' when the thread names the public version.
    param([Parameter(Mandatory)]$Thread)
    switch ($Thread.state) {
        'due' { return "thread update due since $($Thread.dueOn): $($Thread.public) is public" }
        'waiting' { return "thread update due on $($Thread.dueOn): $($Thread.public) is public" }
        'unknown' { return "thread not compared: $($Thread.why)" }
    }
    return ''
}

function Get-PqThreadBriefLines {
    # The due threads of a Get-PqReleases result for pq brief; nothing at all when none is due.
    param([Parameter(Mandatory)]$Releases)
    $due = @(@($Releases.repos) | ForEach-Object { Get-RlProp $_ 'threads' } | Where-Object { $null -ne $_ -and $_.state -ceq 'due' })
    if ($due.Count -eq 0) { return }
    "Forum threads due for an update: $($due.Count)"
    foreach ($t in $due) { "  $($t.repo)/$($t.key) | $($t.posted) -> $($t.public), last post $(Format-RlDay $t.postedAt)" }
}

# ---- the superseded list, the unbuilt backlog and the probe sweep (CANONR-0392, RELEASE-LEDGER 0.4) ----

# Closed without a build is shown in the brief and in pq status from this many Implemented tickets since the last build.
$script:PqUnbuiltBriefThreshold = 10

function Format-PqReleaseSuperseded($C) {
    # The channel's superseded in-flight versions (RELEASE-LEDGER 0.4 rule 7) on one line, '' when there are none.
    $sup = @(Get-RlProp $C 'superseded' | Where-Object { $null -ne $_ })
    if ($sup.Count -eq 0) { return '' }
    return 'superseded: ' + ((@($sup | ForEach-Object { "$($_.state) $($_.version) ($(Format-RlDay $_.at))" })) -join '; ')
}

function Get-PqUnbuiltBacklog {
    # Closed-without-a-build figures (Get-PqClosedUnbuilt's shape) for the repositories that hold at least -Threshold
    # Implemented rows. Only those repositories' ledgers are read, so the brief and status stay cheap.
    param($Registry, $Rows, $Skipped, [int]$Threshold = $script:PqUnbuiltBriefThreshold)
    $counts = @{}
    foreach ($r in @($Rows)) {
        if ($null -eq $r -or [string]$r.status -cne 'Implemented') { continue }
        $k = [string]$r.repo
        $counts[$k] = 1 + [int]$counts[$k]
    }
    $keys = [string[]]@($counts.Keys | Where-Object { $counts[$_] -ge $Threshold })
    if ($keys.Count -eq 0) { return [ordered]@{} }
    $rel = Get-PqReleases $Registry -Only $keys -BuildsOnly
    return Get-PqClosedUnbuilt -Releases $rel -Tickets $Rows -Skipped $Skipped
}

function Get-PqUnbuiltItems {
    # The repositories of a Get-PqClosedUnbuilt result at or over the threshold, biggest backlog first.
    param($ClosedUnbuilt, [int]$Threshold = $script:PqUnbuiltBriefThreshold)
    $items = foreach ($k in @($ClosedUnbuilt.Keys)) {
        $e = $ClosedUnbuilt[$k]
        if (-not $e.available -or $null -eq $e.sinceBuild -or [int]$e.sinceBuild -lt $Threshold) { continue }
        [pscustomobject]@{ repo = [string]$k; count = [int]$e.sinceBuild; since = (Format-RlDay ([string]$e.lastBuiltAt)); kind = [string](Get-RlProp $e 'lastKind') }
    }
    return [object[]]@($items | Sort-Object -Property @{ Expression = { -$_.count } }, repo)
}

function Format-PqClosedUnbuiltLine {
    # One line for pq brief and pq status: 'closed without a build: fms-a 12 since 2026-12-11 (debug), ..'; '' when no
    # repository is at the threshold. The kind is the newest build of any kind (TASK-FLOW 0.36 rule 23), so a debug or
    # test build that reset the figure shows.
    param($ClosedUnbuilt, [int]$Threshold = $script:PqUnbuiltBriefThreshold)
    $items = @(Get-PqUnbuiltItems -ClosedUnbuilt $ClosedUnbuilt -Threshold $Threshold)
    if ($items.Count -eq 0) { return '' }
    $parts = foreach ($i in $items) { "$($i.repo) $($i.count) since $($i.since)$(if ($i.kind) { " ($($i.kind))" })" }
    return 'closed without a build: ' + ($parts -join ', ')
}

function ConvertFrom-PqProbeOutput {
    # Folds the console output of one `release-ledger.ps1 probe` into one result per declared channel: changed (an event
    # was or, in a dry run, would be recorded), unchanged, or unverified with the reason. -Channels: key, kind of each.
    param([AllowEmptyCollection()][string[]]$Lines = @(), [AllowEmptyCollection()][object[]]$Channels = @())
    $by = [ordered]@{}
    foreach ($c in $Channels) { $by[[string]$c.key] = [ordered]@{ key = [string]$c.key; kind = [string]$c.kind; changed = [System.Collections.Generic.List[string]]::new(); readings = [System.Collections.Generic.List[string]]::new(); unverified = ''; seen = $false } }
    foreach ($line in $Lines) {
        if ($line -cnotmatch '^(would record|recorded|unverified|seen|same|ignored|reading)\s+(\S+)\s*(.*)$') { continue }
        # Taken out of $Matches first: the -cmatch below replaces it.
        $word = $Matches[1]; $key = $Matches[2]; $rest = $Matches[3].Trim()
        if (-not $by.Contains($key)) { continue }
        $e = $by[$key]
        $e.seen = $true
        switch ($word) {
            'unverified' { $e.unverified = $rest }
            'recorded' { $e.changed.Add($rest) }
            'would record' { $e.changed.Add($rest) }
            'reading' { if ($rest -cmatch '\blifecycle\b') { $e.readings.Add($rest) } }
        }
    }
    foreach ($e in $by.Values) {
        $result = 'unchanged'; $detail = ''
        if ($e.unverified) { $result = 'unverified'; $detail = $e.unverified }
        elseif ($e.changed.Count -gt 0) { $result = 'changed'; $detail = ($e.changed -join ', ') }
        elseif (-not $e.seen) { $result = 'unverified'; $detail = 'the probe printed nothing for this channel' }
        [pscustomobject]@{ key = $e.key; kind = $e.kind; result = $result; detail = $detail; readings = [string[]]$e.readings.ToArray() }
    }
}

function Invoke-PqProbeCli {
    # The default probe runner: the repository's own ledger writer in a child process, so an exit or a lock in it never
    # reaches pq. Returns the exit code and the output lines.
    param([Parameter(Mandatory)][string]$RepoPath, [switch]$DryRun)
    $script = Join-Path $PSScriptRoot '..\..\releases\release-ledger.ps1'
    $a = @('-NoProfile', '-File', $script, 'probe', '-RepoRoot', $RepoPath)
    if ($DryRun) { $a += '-DryRun' }
    $out = & pwsh @a 2>&1
    return [pscustomobject]@{ code = $LASTEXITCODE; lines = [string[]]@($out | ForEach-Object { "$_" }) }
}

function Invoke-PqReleasesProbe {
    # pq releases -Probe: each ledger-keeping repository's own `release-ledger.ps1 probe`, in turn (RELEASE-LEDGER rule 8:
    # a probe only reads and appends what changed; -DryRun passes through and nothing is written). -Releases is
    # Get-PqReleases' result, already narrowed to -Repo. -Runner is a scriptblock { param($RepoPath, $DryRun) } that
    # returns @{ code; lines }; tests stub it. Returns { lines; results; failed } - lines are the console text.
    param([Parameter(Mandatory)]$Releases, [switch]$DryRun, [scriptblock]$Runner)
    $lines = [System.Collections.Generic.List[string]]::new()
    $results = [System.Collections.Generic.List[object]]::new()
    $failed = 0
    $ledger = Join-Path $PSScriptRoot '..\..\releases\release-ledger.ps1'
    $ledger = [IO.Path]::GetFullPath($ledger)
    foreach ($x in @($Releases.repos)) {
        if ($x.error -or -not $x.hasLedger) { continue }
        if (@($x.channels).Count -eq 0) { $lines.Add(('{0,-16} no channels declared, not probed' -f $x.key)); continue }
        $lines.Add(('{0,-16} probe{1}' -f $x.key, $(if ($DryRun) { ' (dry run)' } else { '' })))
        try {
            $run = if ($Runner) { & $Runner ([string]$x.path) $DryRun.IsPresent } else { Invoke-PqProbeCli -RepoPath ([string]$x.path) -DryRun:$DryRun }
        } catch { $run = [pscustomobject]@{ code = 1; lines = @($_.Exception.Message) } }
        if ([int]$run.code -ne 0) {
            $failed++
            $why = (@($run.lines) | Where-Object { $_ } | Select-Object -First 1)
            $lines.Add(('  probe failed (exit {0}): {1}' -f $run.code, $why))
            $results.Add([pscustomobject]@{ repo = [string]$x.key; key = ''; kind = ''; result = 'failed'; detail = [string]$why; confirm = '' })
            continue
        }
        foreach ($r in @(ConvertFrom-PqProbeOutput -Lines ([string[]]@($run.lines)) -Channels @($x.channels))) {
            $text = switch ($r.result) { 'changed' { "changed: $($r.detail)" } 'unverified' { "unverified: $($r.detail)" } default { 'unchanged' } }
            $lines.Add(('  {0,-14} {1}' -f $r.key, $text))
            # What Play itself says of each release of the track (in review, approved and waiting, rejected): a reading, so
            # it changes nothing in the ledger (RELEASE-LEDGER rule 12), and it is the one place the owner sees it.
            foreach ($rd in @($r.readings)) { $lines.Add(('  {0,-14} reading: {1}' -f $r.key, ($rd -replace '; scoped to this track.*$', ''))) }
            $confirm = ''
            if ($r.kind -ceq 'play') {
                # RELEASE-LEDGER rule 12: a Play probe writes nothing, so the live state is confirmed by hand.
                $ch = @($x.channels | Where-Object { [string]$_.key -ceq $r.key }) | Select-Object -First 1
                $v = @(@($ch.inFlight) | Where-Object { $null -ne $_ } | Select-Object -First 1)
                $ver = if ($v.Count -gt 0) { [string]$v[0].version } else { '<version>' }
                $confirm = "pwsh -NoProfile -File `"$ledger`" confirm -RepoRoot `"$([string]$x.path)`" -Key $($r.key) -Version $ver -State live"
                $lines.Add("                 manual confirm needed (a Play probe writes nothing): $confirm")
            }
            $results.Add([pscustomobject]@{ repo = [string]$x.key; key = $r.key; kind = $r.kind; result = $r.result; detail = $r.detail; confirm = $confirm })
        }
    }
    $n = @($results | Where-Object { $_.result -cne 'failed' }).Count
    $lines.Add(('pq releases -Probe: {0} channel(s): changed {1}, unchanged {2}, unverified {3}{4}{5}' -f $n,
            @($results | Where-Object { $_.result -ceq 'changed' }).Count, @($results | Where-Object { $_.result -ceq 'unchanged' }).Count,
            @($results | Where-Object { $_.result -ceq 'unverified' }).Count, $(if ($failed) { ", $failed repository probe(s) failed" } else { '' }),
            $(if ($DryRun) { ' (dry run, nothing written)' } else { '' })))
    return [pscustomobject]@{ lines = $lines.ToArray(); results = $results.ToArray(); failed = $failed }
}
