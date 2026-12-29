# The route breaker (TASK-FLOW 0.75 section 51; canon ticket CANONR-0672): a route is one agent and model.
#
# The state is not kept in a file of its own. It is replayed from the run rows (<root>\runs.jsonl), so the dispatcher,
# `pq status` and `pq breaker` answer from one function and a restart changes nothing. A live process keeps the replayed
# routes and feeds them only the appended rows (CANONR-1470); `pq status` keeps them between its calls the same way, in
# a cache file outside the portfolio root (CANONR-1479).
#
# A route trips when, over its last `window` judged passes, the no-progress share reaches `noProgressShare` or the
# self-yield share reaches `selfYieldShare`. It is then skipped for `holdHours`; the first judged pass that starts after
# that is the probe: a good one reopens the route with an empty window, a bad one holds it again. Limit, ceiling,
# resource and interrupted outcomes are not judged, and the closed share is never read. A pass that started while the
# route was held (it was already running at the trip, or ran before the breaker existed) is ignored.

$script:PqBreakerNoProgress = @('no-progress', 'no-progress-or-claim-lost')
$script:PqBreakerJudged = @('ok', 'self-yield', 'child-failed') + $script:PqBreakerNoProgress
# How far back the live state reads. A window is emptied at a trip, so older rows change little.
$script:PqBreakerLookbackDays = 7
# How far a continued state may lag behind the lookback before the whole of it is replayed again.
$script:PqBreakerRebaseHours = 1
$script:PqBreakerCache = $null

# The optional registry object `routeBreaker`; a missing or unusable value keeps its default.
function Get-PqBreakerSettings($Registry) {
    $s = @{ enabled = $true; window = 20; noProgressShare = 0.35; selfYieldShare = 0.5; holdHours = 6.0 }
    $cfg = $null
    if ($null -ne $Registry) {
        if ($Registry -is [Collections.IDictionary]) { if ($Registry.Contains('routeBreaker')) { $cfg = $Registry['routeBreaker'] } }
        elseif ($null -ne $Registry.PSObject.Properties['routeBreaker']) { $cfg = $Registry.routeBreaker }
    }
    if ($null -eq $cfg) { return $s }
    foreach ($name in @('enabled', 'window', 'noProgressShare', 'selfYieldShare', 'holdHours')) {
        $v = if ($cfg -is [Collections.IDictionary]) { $cfg[$name] } elseif ($null -ne $cfg.PSObject.Properties[$name]) { $cfg.$name } else { $null }
        if ($null -eq $v) { continue }
        if ($name -ceq 'enabled') { if ($v -is [bool]) { $s.enabled = $v }; continue }
        $n = 0.0
        if (-not [double]::TryParse([string]$v, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n) -or $n -le 0) { continue }
        if ($name -ceq 'window') { $s.window = [int][Math]::Max(1, $n) }
        elseif ($name -ceq 'holdHours') { $s.holdHours = $n }
        elseif ($n -le 1) { $s[$name] = $n }
    }
    return $s
}

function Get-PqBreakerKey([string]$Agent, [string]$Model) { return "$Agent|$Model" }

# Replays run rows in the order they finished. -NoProbe reopens a route as soon as its hold ends, with no probe (the
# form the process study of 2026-12-22 counted). -From and -To bound what is reported (trips, held passes), not what is
# read. -Routes continues an earlier result with rows appended since; outOfOrder then says that a judged row is older
# than one already counted for its route, so only a replay of all the rows gives the right state.
# @{ routes (key -> @{ agent; model; window; until; probing; why; tripAt; lastAt }); trips; held; heldMinutes;
# outOfOrder }.
function Invoke-PqBreakerReplay {
    param($Rows, $Settings, [switch]$NoProbe, [datetime]$From = [datetime]::MinValue, [datetime]$To = [datetime]::MaxValue, $Routes = $null)
    # Keyed by time then file order: a sorted array, because a pipeline sort of thousands of rows is what costs.
    $timed = [Collections.Generic.List[object]]::new()
    $order = [Collections.Generic.List[string]]::new()
    foreach ($r in @($Rows)) {
        if ($null -eq $r) { continue }
        $at = [datetime]::MinValue
        if (-not [datetime]::TryParse([string]$r.finishedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$at)) { continue }
        $order.Add($at.Ticks.ToString('d19') + $timed.Count.ToString('d9'))
        $timed.Add(@{ at = $at; row = $r })
    }
    $keys = $order.ToArray()
    # Sort the keys alone: PowerShell 7 binds the keys/items overload so that the items stay in file order. Each key ends
    # in the 9-digit file position, so the sorted key names the row to take.
    [Array]::Sort($keys, [StringComparer]::Ordinal)
    $items = [object[]]::new($keys.Length)
    for ($k = 0; $k -lt $keys.Length; $k++) { $items[$k] = $timed[[int]$keys[$k].Substring(19)] }
    if ($null -eq $Routes) { $Routes = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal) }
    $trips = [Collections.Generic.List[object]]::new()
    $held = 0
    $heldMinutes = 0.0
    $outOfOrder = $false
    foreach ($t in $items) {
        $r = $t.row
        $agent = [string]$r.agent
        $model = [string]$r.model
        if (-not $agent -or -not $model) { continue }
        $key = Get-PqBreakerKey $agent $model
        $route = $null
        if (-not $Routes.TryGetValue($key, [ref]$route)) {
            $route = @{ agent = $agent; model = $model; window = [Collections.Generic.List[string]]::new(); until = [datetime]::MinValue; probing = $false; why = ''; tripAt = [datetime]::MinValue; lastAt = [datetime]::MinValue }
            $Routes[$key] = $route
        }
        # Before the held test: an older judged row may belong in front of the trip that would now hold it.
        if ($t.at -lt $route.lastAt -and $script:PqBreakerJudged -ccontains [string]$r.outcome) { $outOfOrder = $true }
        $seconds = [double]($r.seconds ?? 0)
        if ($t.at.AddSeconds(-$seconds) -lt $route.until) {
            if ($t.at -ge $From -and $t.at -le $To) { $held++; $heldMinutes += [double]($r.minutes ?? 0) }
            continue
        }
        $outcome = [string]$r.outcome
        if ($script:PqBreakerJudged -cnotcontains $outcome) { continue }
        $route.lastAt = $t.at
        $why = ''
        if ($route.probing) {
            $route.probing = $false
            if ($script:PqBreakerNoProgress -ccontains $outcome) { $why = 'probe no-progress' }
            elseif ($outcome -ceq 'self-yield') { $why = 'probe self-yield' }
            else { $route.window.Clear(); $route.why = '' }
        }
        if (-not $why) {
            $route.window.Add($outcome)
            while ($route.window.Count -gt $Settings.window) { $route.window.RemoveAt(0) }
            if ($route.window.Count -ge $Settings.window) {
                $np = 0
                $sy = 0
                foreach ($o in $route.window) {
                    if ($script:PqBreakerNoProgress -ccontains $o) { $np++ }
                    elseif ($o -ceq 'self-yield') { $sy++ }
                }
                if ($np / $route.window.Count -ge $Settings.noProgressShare) { $why = "no-progress $np of $($route.window.Count)" }
                elseif ($sy / $route.window.Count -ge $Settings.selfYieldShare) { $why = "self-yield $sy of $($route.window.Count)" }
            }
        }
        if ($why) {
            $route.window.Clear()
            $route.until = $t.at.AddHours($Settings.holdHours)
            $route.probing = -not $NoProbe
            $route.why = $why
            $route.tripAt = $t.at
            if ($t.at -ge $From -and $t.at -le $To) {
                $trips.Add([pscustomobject][ordered]@{ agent = $agent; model = $model; at = $t.at; until = $route.until; why = $why })
            }
        }
    }
    return @{ routes = $Routes; trips = @($trips); held = $held; heldMinutes = [Math]::Round($heldMinutes); outOfOrder = $outOfOrder }
}

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

# The one reader of <Root>\runs.jsonl in a process (CANONR-1466). The writers only append, so after the first read only
# the added bytes are read. The mark - the bytes just before the read position - proves an append; a rewritten or
# shortened file is read again from the start.
$script:PqRunsCache = $null
$script:PqRunsMarkBytes = 1024

# @{ lines (complete lines); tail (a last row not yet ended with a line break); newest; indexed; .. }, $null without
# the file.
function Get-PqRunsCache([string]$Root) {
    $file = [IO.FileInfo]::new((Join-Path $Root 'runs.jsonl')) # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    if (-not $file.Exists) { return $null }
    $length = $file.Length
    $ticks = $file.LastWriteTimeUtc.Ticks
    $c = $script:PqRunsCache
    if ($null -ne $c -and $c.path -ceq $file.FullName) {
        if ($c.length -eq $length -and $c.ticks -eq $ticks) { return $c }
    }
    else { $c = $null }
    # native-guard: only the added bytes are read, on the loop path; a writer may be appending
    $stream = [IO.FileStream]::new($file.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
    try {
        # The same length with another write time is a rewrite, never an append.
        $appended = $null -ne $c -and $length -ne $c.length -and $stream.Length -ge $c.offset
        $start = [long]0
        if ($appended) { $start = [long]($c.offset - $c.markBytes) }
        $null = $stream.Seek($start, [IO.SeekOrigin]::Begin)
        $buffer = [IO.MemoryStream]::new()
        $stream.CopyTo($buffer)
        $bytes = $buffer.ToArray()
        if ($appended -and ($bytes.Length -lt $c.markBytes -or [Convert]::ToBase64String($bytes, 0, $c.markBytes) -cne $c.mark)) {
            $appended = $false
            $start = [long]0
            $null = $stream.Seek(0, [IO.SeekOrigin]::Begin)
            $buffer = [IO.MemoryStream]::new()
            $stream.CopyTo($buffer)
            $bytes = $buffer.ToArray()
        }
    }
    finally { $stream.Dispose() }
    if (-not $appended) {
        $c = @{ path = $file.FullName; lines = [Collections.Generic.List[string]]::new(); times = [Collections.Generic.List[long]]::new(); newest = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal); indexed = 0 }
    }
    $from = 0
    if ($appended) { $from = $c.markBytes }
    elseif ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $from = 3 }
    $end = [Math]::Max($from, [Array]::LastIndexOf($bytes, [byte]10) + 1)
    foreach ($line in [Text.Encoding]::UTF8.GetString($bytes, $from, $end - $from).Split([char]10)) {
        if (-not [string]::IsNullOrWhiteSpace($line)) { $c.lines.Add($line.TrimEnd([char]13)) }
    }
    # A row caught in the middle of its write does not parse; it is read again when its line ends.
    $tail = [Text.Encoding]::UTF8.GetString($bytes, $end, $bytes.Length - $end).Trim()
    if ($tail) { try { $null = ConvertFrom-Json -InputObject $tail -DateKind String } catch { $tail = '' } }
    $markBytes = [int][Math]::Min($end, $script:PqRunsMarkBytes)
    $c.tail = $tail
    $c.offset = $start + $end
    $c.markBytes = $markBytes
    $c.mark = [Convert]::ToBase64String($bytes, $end - $markBytes, $markBytes)
    $c.length = $length
    $c.ticks = $ticks
    $script:PqRunsCache = $c
    return $c
}

# `repo` and ticket of a run row line as one key, '' when the line names none. Rows carry `id`; `ticket` is read too.
function Get-PqRunLineKey([string]$Line) {
    $repo = [regex]::Match($Line, '"repo"\s*:\s*"([^"\\]*)"')
    if (-not $repo.Success) { return '' }
    $id = [regex]::Match($Line, '"id"\s*:\s*"([^"\\]*)"')
    if (-not $id.Success) { $id = [regex]::Match($Line, '"ticket"\s*:\s*"([^"\\]*)"') }
    if (-not $id.Success) { return '' }
    return "$($repo.Groups[1].Value)`n$($id.Groups[1].Value)"
}

# The newest run row line of one ticket of one repository, '' when it has none. Each line is indexed once.
function Get-PqNewestRunLine([string]$Root, [string]$RepoKey, [string]$TicketId) {
    $c = Get-PqRunsCache $Root
    if ($null -eq $c) { return '' }
    $key = "$RepoKey`n$TicketId"
    for ($i = $c.indexed; $i -lt $c.lines.Count; $i++) {
        $lineKey = Get-PqRunLineKey $c.lines[$i]
        if ($lineKey) { $c.newest[$lineKey] = $c.lines[$i] }
    }
    $c.indexed = $c.lines.Count
    if ($c.tail -and (Get-PqRunLineKey $c.tail) -ceq $key) { return $c.tail }
    $found = ''
    if ($c.newest.TryGetValue($key, [ref]$found)) { return $found }
    return ''
}

# The run rows of <Root>\runs.jsonl, the file shared with the writers. Lines that do not parse are skipped. -First skips
# the lines before that index; -Cache takes them from a read the caller already holds.
function Read-PqBreakerRows([string]$Root, [datetime]$Since = [datetime]::MinValue, [int]$First = 0, $Cache = $null) {
    $cache = $Cache ?? (Get-PqRunsCache $Root)
    if ($null -eq $cache) { return @() }
    # An old row is dropped on its text, before the parse. Its time is read once per line; a line without one is kept.
    for ($i = $cache.times.Count; $i -lt $cache.lines.Count; $i++) {
        $m = [regex]::Match($cache.lines[$i], '"finishedAt":"([^"]+)"')
        $at = [datetime]::MinValue
        $cache.times.Add($(if ($m.Success -and [datetime]::TryParse($m.Groups[1].Value, [ref]$at)) { $at.Ticks } else { [long]::MaxValue }))
    }
    $keep = [Collections.Generic.List[string]]::new()
    $from = $Since.Ticks
    for ($i = $First; $i -lt $cache.lines.Count; $i++) {
        if ($cache.times[$i] -ge $from) { $keep.Add($cache.lines[$i]) }
    }
    if ($cache.tail) {
        $m = [regex]::Match($cache.tail, '"finishedAt":"([^"]+)"')
        $at = [datetime]::MinValue
        if (-not ($m.Success -and [datetime]::TryParse($m.Groups[1].Value, [ref]$at) -and $at -lt $Since)) { $keep.Add($cache.tail) }
    }
    if ($keep.Count -eq 0) { return @() }
    # One parse of all rows is about twice as fast as one per line; a single bad line sends it the slow way.
    try { return @(ConvertFrom-Json -InputObject ('[' + [string]::Join(',', $keep) + ']') -DateKind String) }
    catch {
        $rows = [Collections.Generic.List[object]]::new()
        foreach ($line in $keep) {
            try { $rows.Add((ConvertFrom-Json -InputObject $line -DateKind String)) } catch { continue }
        }
        return @($rows)
    }
}

# The routes of the live state. The routes of the last call are continued with the appended lines alone, unless the file
# was read again from the start, a setting changed, a row has no line break yet or came out of order, or the replayed
# rows start too far from the lookback's start; then the whole lookback is replayed.
function Get-PqBreakerRoutes($Settings, [string]$Root, [datetime]$Now, [string]$SettingsKey) {
    $base = $script:PqBreakerCache
    # A replay that fails half way leaves no half-fed routes behind.
    $script:PqBreakerCache = $null
    $runs = Get-PqRunsCache $Root
    if ($null -eq $runs) { return @{ routes = @{} } }
    $since = $Now.AddDays(-$script:PqBreakerLookbackDays)
    $result = $null
    if ($null -ne $base -and $base.settingsKey -ceq $SettingsKey -and [object]::ReferenceEquals($base.runs, $runs) -and -not $runs.tail) {
        # Either way round: a caller may pass a -Now taken just before the last full replay.
        if ([Math]::Abs(($since - $base.since).TotalHours) -le $script:PqBreakerRebaseHours) {
            $rows = Read-PqBreakerRows $Root $base.since -First $base.fed -Cache $runs
            $result = Invoke-PqBreakerReplay -Rows $rows -Settings $Settings -Routes $base.routes
            if ($result.outOfOrder) { $result = $null } else { $since = $base.since }
        }
    }
    if ($null -eq $result) {
        $rows = Read-PqBreakerRows $Root $since -Cache $runs
        $result = Invoke-PqBreakerReplay -Rows $rows -Settings $Settings
    }
    # A tail row is replayed but is not yet one of the lines, so these routes are not continued.
    return @{ routes = $result.routes; settingsKey = $SettingsKey; runs = $(if ($runs.tail) { $null } else { $runs }); fed = $runs.lines.Count; since = $since }
}

# The routes kept between processes, outside the portfolio root (CANONR-1479): `pq status` is a new process each call.
# Raise the number when a rule of the replay changes.
$script:PqBreakerDiskVersion = 1

function Get-PqBreakerDiskPath([string]$Root) {
    $bytes = [Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($Root).ToLowerInvariant())
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).Substring(0, 16)
    return [IO.Path]::Combine([Environment]::GetFolderPath('LocalApplicationData'), 'sza', 'cache', "pq-breaker-$hash.json")
}

# -Offset and -Mark are the read position of runs.jsonl and the bytes just before it, as Get-PqRunsCache keeps them. A
# state that cannot be written changes nothing.
function Save-PqBreakerDisk([string]$Root, [string]$SettingsKey, [datetime]$Since, [long]$Offset, [string]$Mark, $Routes) {
    try {
        $rows = @(foreach ($r in $Routes.Values) {
                [ordered]@{ agent = $r.agent; model = $r.model; window = [string[]]@($r.window); until = $r.until.Ticks
                    probing = $r.probing; why = $r.why; tripAt = $r.tripAt.Ticks; lastAt = $r.lastAt.Ticks }
            })
        $json = ConvertTo-Json -InputObject ([ordered]@{ version = $script:PqBreakerDiskVersion; settingsKey = $SettingsKey
                since = $Since.Ticks; offset = $Offset; mark = $Mark; routes = $rows }) -Depth 4 -Compress
        $path = Get-PqBreakerDiskPath $Root
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path)) # native-guard: one small cache file on the status path
        $part = "$path.$PID.part"
        [IO.File]::WriteAllText($part, $json) # native-guard: one small cache file on the status path
        [IO.File]::Move($part, $path, $true) # native-guard: one small cache file on the status path
    }
    catch { Write-Verbose "PqBreakerDisk: $($_.Exception.Message)" }
}

# The saved routes continued with the rows appended since, in the shape of Get-PqBreakerRoutes. $null when there is
# nothing to continue: another version or settings, a base too far from -Since, a file that is not an append of the one
# read, a row without its line break, a row out of order, or a state that cannot be read.
function Get-PqBreakerDiskRoutes($Settings, [string]$Root, [datetime]$Since, [string]$SettingsKey) {
    try {
        $path = Get-PqBreakerDiskPath $Root
        if (-not [IO.File]::Exists($path)) { return $null } # native-guard: one small cache file on the status path
        $d = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path)) -DateKind String # native-guard: one small cache file on the status path
        if ($d.version -ne $script:PqBreakerDiskVersion -or $d.settingsKey -cne $SettingsKey) { return $null }
        $base = [datetime]::new([long]$d.since)
        if ([Math]::Abs(($Since - $base).TotalHours) -gt $script:PqBreakerRebaseHours) { return $null }
        $markLength = [Convert]::FromBase64String([string]$d.mark).Length
        $start = [long]$d.offset - $markLength
        # native-guard: only the appended bytes are read; a writer may be appending
        $stream = [IO.FileStream]::new((Join-Path $Root 'runs.jsonl'), [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
        try {
            if ($start -lt 0 -or $stream.Length -lt [long]$d.offset) { return $null }
            $null = $stream.Seek($start, [IO.SeekOrigin]::Begin)
            $buffer = [IO.MemoryStream]::new()
            $stream.CopyTo($buffer)
            $bytes = $buffer.ToArray()
        }
        finally { $stream.Dispose() }
        if ($bytes.Length -lt $markLength -or [Convert]::ToBase64String($bytes, 0, $markLength) -cne $d.mark) { return $null }
        $appended = $bytes.Length -gt $markLength
        if ($appended -and $bytes[-1] -ne 10) { return $null }
        $routes = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
        foreach ($r in @($d.routes)) {
            $window = [Collections.Generic.List[string]]::new()
            foreach ($o in @($r.window)) { if ($o) { $window.Add([string]$o) } }
            $routes[(Get-PqBreakerKey $r.agent $r.model)] = @{ agent = [string]$r.agent; model = [string]$r.model; window = $window
                until = [datetime]::new([long]$r.until); probing = [bool]$r.probing; why = [string]$r.why
                tripAt = [datetime]::new([long]$r.tripAt); lastAt = [datetime]::new([long]$r.lastAt) }
        }
        if ($appended) {
            $lines = [Collections.Generic.List[string]]::new()
            foreach ($line in [Text.Encoding]::UTF8.GetString($bytes, $markLength, $bytes.Length - $markLength).Split([char]10)) {
                if (-not [string]::IsNullOrWhiteSpace($line)) { $lines.Add($line.TrimEnd([char]13)) }
            }
            $rows = Read-PqBreakerRows $Root $base -Cache @{ lines = $lines; times = [Collections.Generic.List[long]]::new(); tail = '' }
            $result = Invoke-PqBreakerReplay -Rows $rows -Settings $Settings -Routes $routes
            if ($result.outOfOrder) { return $null }
            $markNow = [Math]::Min($bytes.Length, $script:PqRunsMarkBytes)
            Save-PqBreakerDisk $Root $SettingsKey $base ($start + $bytes.Length) ([Convert]::ToBase64String($bytes, $bytes.Length - $markNow, $markNow)) $routes
        }
        return @{ routes = $routes; settingsKey = $SettingsKey; runs = $null; fed = 0; since = $base }
    }
    catch { return $null }
}

# The live state of every route, brought up to date once per change of runs.jsonl: key -> @{ agent; model; why; until;
# tripAt; held (the hold runs now); probe (the hold ended, one probe pass is due) }, only the routes that are not open.
# -Persist starts from the routes an earlier process saved and saves them for the next one (a short-lived caller).
function Get-PqBreakerState {
    param($Registry, [string]$Root, [datetime]$Now = [datetime]::Now, [switch]$Persist)
    $open = @{}
    $settings = Get-PqBreakerSettings $Registry
    if (-not $settings.enabled) { return $open }
    try {
        $file = [IO.FileInfo]::new((Join-Path $Root 'runs.jsonl'))
        if (-not $file.Exists) { return $open }
        $settingsKey = "$($file.FullName)|$($settings.window)|$($settings.noProgressShare)|$($settings.selfYieldShare)|$($settings.holdHours)"
        $stamp = "$settingsKey|$($file.Length)|$($file.LastWriteTimeUtc.Ticks)"
        if ($null -eq $script:PqBreakerCache -or $script:PqBreakerCache.stamp -cne $stamp) {
            $state = $null
            if ($Persist -and $null -eq $script:PqBreakerCache) {
                $state = Get-PqBreakerDiskRoutes $settings $Root $Now.AddDays(-$script:PqBreakerLookbackDays) $settingsKey
            }
            if ($null -eq $state) {
                $state = Get-PqBreakerRoutes $settings $Root $Now $settingsKey
                if ($Persist -and $null -ne $state.runs) {
                    Save-PqBreakerDisk $Root $settingsKey $state.since $state.runs.offset $state.runs.mark $state.routes
                }
            }
            $state.stamp = $stamp
            $script:PqBreakerCache = $state
        }
        foreach ($entry in $script:PqBreakerCache.routes.GetEnumerator()) {
            $route = $entry.Value
            $isHeld = $Now -lt $route.until
            if (-not $isHeld -and -not $route.probing) { continue }
            $open[$entry.Key] = @{ agent = $route.agent; model = $route.model; why = $route.why; until = $route.until; tripAt = $route.tripAt; held = $isHeld; probe = -not $isHeld }
        }
    }
    catch { Write-Host "route breaker - the run rows could not be read, no route is skipped: $($_.Exception.Message)" -ForegroundColor DarkYellow }
    return $open
}

# True when the run row is the one that tripped its route.
function Test-PqTripRow($Route, $Row) {
    if ($null -eq $Route) { return $false }
    $at = [datetime]::MinValue
    if (-not [datetime]::TryParse([string]$Row.finishedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$at)) { return $false }
    return $at -eq $Route.tripAt
}

# True when a pass's lack of progress is charged to its route, so the ticket's grade is not raised: the route is held.
function Test-PqRouteFault($Route, [string]$Outcome) {
    return $null -ne $Route -and $Route.held -and $script:PqBreakerNoProgress -ccontains $Outcome
}

# The one line of `pq status` per route that is not open.
function Format-PqBreakerLine($Route) {
    $head = "Route tripped: $($Route.agent) $($Route.model) - $($Route.why)"
    if ($Route.held) { return "$head, skipped until $($Route.until.ToString('yyyy-MM-dd HH:mm'))" }
    return "$head, one probe pass is due"
}
