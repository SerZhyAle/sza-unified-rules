# The route breaker (TASK-FLOW 0.75 section 51; canon ticket CANONR-0672): a route is one agent and model.
#
# The state is not kept in a file of its own. It is replayed from the run rows (<root>\runs.jsonl), so the dispatcher,
# `pq status` and `pq breaker` answer from one function and a restart changes nothing.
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
# read. @{ routes (key -> @{ agent; model; window; until; probing; why; tripAt }); trips; held; heldMinutes }.
function Invoke-PqBreakerReplay {
    param($Rows, $Settings, [switch]$NoProbe, [datetime]$From = [datetime]::MinValue, [datetime]$To = [datetime]::MaxValue)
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
    $routes = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $trips = [Collections.Generic.List[object]]::new()
    $held = 0
    $heldMinutes = 0.0
    foreach ($t in $items) {
        $r = $t.row
        $agent = [string]$r.agent
        $model = [string]$r.model
        if (-not $agent -or -not $model) { continue }
        $key = Get-PqBreakerKey $agent $model
        $route = $null
        if (-not $routes.TryGetValue($key, [ref]$route)) {
            $route = @{ agent = $agent; model = $model; window = [Collections.Generic.List[string]]::new(); until = [datetime]::MinValue; probing = $false; why = ''; tripAt = [datetime]::MinValue }
            $routes[$key] = $route
        }
        $seconds = [double]($r.seconds ?? 0)
        if ($t.at.AddSeconds(-$seconds) -lt $route.until) {
            if ($t.at -ge $From -and $t.at -le $To) { $held++; $heldMinutes += [double]($r.minutes ?? 0) }
            continue
        }
        $outcome = [string]$r.outcome
        if ($script:PqBreakerJudged -cnotcontains $outcome) { continue }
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
    return @{ routes = $routes; trips = @($trips); held = $held; heldMinutes = [Math]::Round($heldMinutes) }
}

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

# The run rows of <Root>\runs.jsonl, the file shared with the writers. Lines that do not parse are skipped.
function Read-PqBreakerRows([string]$Root, [datetime]$Since = [datetime]::MinValue) {
    $path = Join-Path $Root 'runs.jsonl'
    if (-not [IO.File]::Exists($path)) { return @() } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    $rows = [Collections.Generic.List[object]]::new()
    foreach ($line in (Get-SzaFileDoTextLines -Path $path)) {
            if (-not $line.Trim()) { continue }
            # An old row is dropped on its text, before the parse that costs most of the read.
            $m = [regex]::Match($line, '"finishedAt":"([^"]+)"')
            $at = [datetime]::MinValue
            if ($m.Success -and [datetime]::TryParse($m.Groups[1].Value, [ref]$at) -and $at -lt $Since) { continue }
            try { $row = ConvertFrom-Json -InputObject $line -DateKind String } catch { continue }
            $rows.Add($row)
    }
    return @($rows)
}

# The live state of every route, replayed once per change of runs.jsonl: key -> @{ agent; model; why; until; tripAt;
# held (the hold runs now); probe (the hold ended, one probe pass is due) }, only the routes that are not open.
function Get-PqBreakerState {
    param($Registry, [string]$Root, [datetime]$Now = [datetime]::Now)
    $open = @{}
    $settings = Get-PqBreakerSettings $Registry
    if (-not $settings.enabled) { return $open }
    try {
        $file = [IO.FileInfo]::new((Join-Path $Root 'runs.jsonl'))
        if (-not $file.Exists) { return $open }
        $stamp = "$($file.FullName)|$($file.Length)|$($file.LastWriteTimeUtc.Ticks)|$($settings.window)|$($settings.noProgressShare)|$($settings.selfYieldShare)|$($settings.holdHours)"
        if ($null -eq $script:PqBreakerCache -or $script:PqBreakerCache.stamp -cne $stamp) {
            $rows = Read-PqBreakerRows $Root $Now.AddDays(-$script:PqBreakerLookbackDays)
            $script:PqBreakerCache = @{ stamp = $stamp; routes = (Invoke-PqBreakerReplay -Rows $rows -Settings $settings).routes }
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
