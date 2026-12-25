# Night runs across the portfolio: one row per project in <portfolio root>\nightly.json, and the lines `pq brief`
# and `pq status` print from it. Functions only; dot-source lib\paths.ps1 first.
#
#   { "version": 1, "watch": { "<key>": "<result file, repo-relative>" }, "rows": { "<key>": { .. } } }
#
# `rows` is written by night-report.ps1. `watch` names the result file of a project whose runner does not report
# yet: it is only read. A project in either map is watched, so one that never ran is still named.

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

$script:PqNightStaleHours = 30    # a nightly job: one day plus the length of a long run
$script:PqNightRunningHours = 6   # a run started longer ago than this did not finish

function Read-PqNight {
    $path = Get-PqPath -Kind nightly
    $doc = $null
    if ([IO.File]::Exists($path)) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        $doc = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $path) -AsHashtable -DateKind String
    }
    if ($null -eq $doc) { $doc = @{} }
    foreach ($name in 'watch', 'rows') { if ($null -eq $doc[$name]) { $doc[$name] = @{} } }
    $doc['version'] = 1
    return $doc
}

# Read, change and rewrite under one named lock: night runners overlap.
function Update-PqNight([scriptblock]$Change) {
    $path = Get-PqPath -Kind nightly
    New-SzaFileDoDirectory -Path (Split-Path -Parent $path) -Permanent
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($path.ToLowerInvariant()))).Substring(0, 16)
    $mutex = [Threading.Mutex]::new($false, "sza-pq-nightly-$hash")
    $held = $false
    try {
        try { $held = $mutex.WaitOne(30000) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw "the night state is locked: $path" }
        $doc = Read-PqNight
        & $Change $doc
        $temp = "$path.$PID.tmp"
        Set-SzaFileDoText -Path $temp -Content (ConvertTo-Json -InputObject $doc -Depth 8) -Replace
        Move-SzaFileDoReplace -Source $temp -Destination $path
    }
    finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function ConvertTo-PqNightTime($Value) {
    $at = [DateTimeOffset]::MinValue
    if ($Value -and [DateTimeOffset]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal, [ref]$at)) { return $at }
    return $null
}

function Format-PqNightTime([DateTimeOffset]$At) { $At.LocalDateTime.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) }

# A row written by the reporter: '' when green and fresh, else what is wrong.
function Get-PqNightRowState($Row, [DateTimeOffset]$Now) {
    $at = ConvertTo-PqNightTime $Row['at']
    if ($null -eq $at) { return 'row has no readable time' }
    $hours = ($Now - $at).TotalHours
    if ($Row['state'] -ceq 'started') {
        if ($hours -ge $script:PqNightRunningHours) { return "did not finish (started $(Format-PqNightTime $at))" }
        return "running since $(Format-PqNightTime $at)"
    }
    $ticket = if ($Row['ticket']) { ", $($Row['ticket'])" } else { ', no ticket' }
    $old = if ($hours -ge $script:PqNightStaleHours) { " - no run since $(Format-PqNightTime $at)" } else { '' }
    if ($Row['state'] -ceq 'red') {
        $since = ConvertTo-PqNightTime $Row['redSince']
        return "red since $(Format-PqNightTime ($since ?? $at))$ticket$old"
    }
    if ($Row['state'] -ceq 'oldTree') { return "tested an old tree ($(Format-PqNightTime $at))$old" }
    if ($old) { return "did not run since $(Format-PqNightTime $at)" }
    return ''
}

# A project's own result file, read by the field names the runners already use.
function Get-PqNightFileState([string]$Path, [DateTimeOffset]$Now) {
    if (-not $Path -or -not (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { return 'never ran (no result file)' }
    try { $r = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $Path) -AsHashtable -DateKind String }
    catch { return 'result file is unreadable' }
    $at = $null
    foreach ($name in 'finishedUtc', 'finishedAtUtc', 'finishedAt', 'utc', 'at', 'checkedAt', 'date') {
        $at = ConvertTo-PqNightTime $r[$name]
        if ($null -ne $at) { break }
    }
    if ($null -eq $at) { return 'result file has no readable time' }
    $red = ($r.ContainsKey('ok') -and -not $r['ok']) -or
        ($r.ContainsKey('exitCode') -and [string]$r['exitCode'] -cne '0') -or
        ([string]$r['verdict'] -match '^(?i:fail|red)') -or ([string]$r['status'] -match '^(?i:fail|red|findings)')
    if (($Now - $at).TotalHours -ge $script:PqNightStaleHours) {
        return "no result since $(Format-PqNightTime $at) (last: $(if ($red) { 'red' } else { 'green' }))"
    }
    if ($red) { return "red ($(Format-PqNightTime $at))" }
    if ([string]$r['isolationMode'] -ceq 'git-clone') { return "tested an old tree (last commit, $(Format-PqNightTime $at))" }
    return ''
}

# The lines of `pq brief` and `pq status`: a head naming the green projects, then one line per other project.
function Get-PqNightLines($Registry, [DateTimeOffset]$Now = [DateTimeOffset]::Now) {
    try { $doc = Read-PqNight }
    catch { return @('Night runs: state file unreadable') }
    $keys = @(@($doc.rows.Keys) + @($doc.watch.Keys) | Sort-Object -Unique)
    if (-not $keys.Count) { return @() }
    $green = [Collections.Generic.List[string]]::new()
    $lines = [Collections.Generic.List[string]]::new()
    foreach ($key in $keys) {
        if ($doc.rows.ContainsKey($key)) { $state = Get-PqNightRowState $doc.rows[$key] $Now }
        else {
            $repo = @($Registry.repos | Where-Object { [string]$_.key -ceq $key }) | Select-Object -First 1
            $state = if ($repo) { Get-PqNightFileState (Join-Path ([string]$repo.path) ([string]$doc.watch[$key])) $Now } else { 'not a registered project' }
        }
        if ($state) { $lines.Add("  ${key}: $state") } else { $green.Add($key) }
    }
    $head = "Night runs: $($keys.Count) watched, $($lines.Count) not green"
    if ($green.Count) { $head += " (green: $($green -join ', '))" }
    return @($head) + @($lines)
}
