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
$script:PqNightDefaultPaths = $null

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

# Fast read-only, fail-soft lookup of active red night-check tickets from nightly.json (TASK-FLOW 0.94 section 69 A).
# Returns @{ byRepo = @{ repoKey -> ticketId }; keys = string[] ("repoKey:ticketId"); keySet = HashSet[string] }.
function Get-PqNightPriorityTickets {
    param([string]$PortfolioRoot = '')
    $byRepo = @{}
    $keys = [Collections.Generic.List[string]]::new()
    $keySet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    try {
        $path = if (-not [string]::IsNullOrWhiteSpace($PortfolioRoot)) {
            Join-Path $PortfolioRoot 'nightly.json'
        } elseif (Test-Path -LiteralPath 'Function:\Get-PqPath') {
            Get-PqPath -Kind nightly
        } else {
            $root = [string]$env:SZA_PORTFOLIO_ROOT
            if ([string]::IsNullOrWhiteSpace($root)) { $root = Join-Path (Join-Path $env:USERPROFILE '.sza') 'portfolio' }
            Join-Path $root 'nightly.json'
        }
        if (-not [IO.File]::Exists($path)) { # native-guard: fast read-only check on hot arrange/sync path
            return @{ byRepo = $byRepo; keys = [string[]]@(); keySet = $keySet }
        }
        $doc = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $path) -AsHashtable -DateKind String
        if ($null -eq $doc -or $doc -isnot [Collections.IDictionary]) {
            return @{ byRepo = $byRepo; keys = [string[]]@(); keySet = $keySet }
        }
        $rows = $doc['rows']
        if ($null -eq $rows -or $rows -isnot [Collections.IDictionary]) {
            return @{ byRepo = $byRepo; keys = [string[]]@(); keySet = $keySet }
        }
        foreach ($repoKey in @($rows.Keys | Sort-Object)) {
            $rk = [string]$repoKey
            if ([string]::IsNullOrWhiteSpace($rk)) { continue }
            $row = $rows[$repoKey]
            if ($null -eq $row -or $row -isnot [Collections.IDictionary]) { continue }
            $state = if ($null -ne $row['state']) { [string]$row['state'] } else { '' }
            if ($state -ceq 'green') { continue }
            $redSince = if ($null -ne $row['redSince']) { [string]$row['redSince'] } else { '' }
            if ($state -cne 'red' -and [string]::IsNullOrWhiteSpace($redSince)) { continue }
            $rawTicket = $row['ticket']
            $ticketId = if ($null -ne $rawTicket) { ([string]$rawTicket).Trim() } else { '' }
            if ([string]::IsNullOrWhiteSpace($ticketId)) { continue }
            $byRepo[$rk] = $ticketId
            $pair = "${rk}:$ticketId"
            if ($keySet.Add($pair)) { $keys.Add($pair) }
        }
    }
    catch {
        return @{ byRepo = @{}; keys = [string[]]@(); keySet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal) }
    }
    return @{ byRepo = $byRepo; keys = [string[]]$keys.ToArray(); keySet = $keySet }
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

function Get-PqNightDefaultPaths {
    if ($null -eq $script:PqNightDefaultPaths) {
        $script:PqNightDefaultPaths = New-Module -ArgumentList (Join-Path $PSScriptRoot '..\..\_profile.ps1') -ReturnResult -ScriptBlock {
            param($ProfileScript)
            . $ProfileScript
            @{
                specsDir = [string]$script:SzaProfileDefaults.paths.specsDir
                journal  = [string]$script:SzaProfileDefaults.paths.journal
            }
        }
    }
    return $script:PqNightDefaultPaths
}

# Read-only, fail-soft lookup of a ticket's ledger status, respecting .sza-profile.json paths.journal / paths.specsDir.
function Get-PqNightTicketStatus {
    param([string]$RepoPath, [string]$TicketId)
    if ([string]::IsNullOrWhiteSpace($RepoPath) -or [string]::IsNullOrWhiteSpace($TicketId)) { return $null }
    try {
        if (-not [IO.Directory]::Exists($RepoPath)) { return $null } # native-guard: optional read-only lookup, FileDO costs about 21 ms per call
        $journalRel = $null
        $specsDir = $null
        $profilePath = Join-Path $RepoPath '.sza-profile.json'
        if ([IO.File]::Exists($profilePath)) { # native-guard: optional read-only lookup, FileDO costs about 21 ms per call
            $prof = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $profilePath) -DateKind String
            if ($null -ne $prof -and $null -ne $prof.PSObject.Properties['paths'] -and $null -ne $prof.paths) {
                $p = $prof.paths
                if ($null -ne $p.PSObject.Properties['journal'] -and -not [string]::IsNullOrWhiteSpace([string]$p.journal)) {
                    $journalRel = [string]$p.journal
                }
                if ($null -ne $p.PSObject.Properties['specsDir'] -and -not [string]::IsNullOrWhiteSpace([string]$p.specsDir)) {
                    $specsDir = [string]$p.specsDir
                }
            }
        }
        if (-not $journalRel) {
            if ($specsDir) {
                $journalRel = Join-Path $specsDir 'spec-catalog.jsonl'
            }
            else {
                $journalRel = (Get-PqNightDefaultPaths).journal
            }
        }
        $ledgerPath = if ([IO.Path]::IsPathRooted($journalRel)) { $journalRel } else { Join-Path $RepoPath $journalRel }
        if (-not [IO.File]::Exists($ledgerPath)) { return $null } # native-guard: optional read-only lookup, FileDO costs about 21 ms per call
        foreach ($line in (Get-SzaFileDoTextLines -Path $ledgerPath)) {
            if (-not $line.Contains($TicketId)) { continue }
            $trimmed = $line.Trim().TrimStart([char]0xFEFF)
            if (-not $trimmed) { continue }
            $row = $null
            try { $row = ConvertFrom-Json -InputObject $trimmed -DateKind String -NoEnumerate } catch { continue }
            if ($null -eq $row -or $row -isnot [Management.Automation.PSCustomObject]) { continue }
            if ($null -ne $row.PSObject.Properties['id'] -and [string]$row.id -ceq $TicketId) {
                if ($null -ne $row.PSObject.Properties['status']) { return [string]$row.status }
                return $null
            }
        }
    }
    catch { return $null }
    return $null
}

# True when a red night-check row names a ticket whose ledger status is Implemented or Verified (never Archived).
function Test-PqNightAwaitingNextRun {
    param([hashtable]$Row, [string]$RepoPath = '', [string]$TicketStatus = '')
    if ($null -eq $Row) { return $false }
    if ([string]$Row['state'] -cne 'red') { return $false }
    $ticketId = [string]$Row['ticket']
    if ([string]::IsNullOrWhiteSpace($ticketId)) { return $false }
    $status = if ($TicketStatus) { $TicketStatus } else { Get-PqNightTicketStatus -RepoPath $RepoPath -TicketId $ticketId }
    return ($status -ceq 'Implemented' -or $status -ceq 'Verified')
}

# A row written by the reporter: '' when green and fresh, else what is wrong.
function Get-PqNightRowState($Row, [DateTimeOffset]$Now, [string]$TicketStatus = '') {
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
        $awaiting = if ($Row['ticket'] -and ($TicketStatus -ceq 'Implemented' -or $TicketStatus -ceq 'Verified')) { ' (fix closed, awaiting next night run)' } else { '' }
        return "red since $(Format-PqNightTime ($since ?? $at))$ticket$awaiting$old"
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
        $repo = if ($null -ne $Registry) { @($Registry.repos | Where-Object { [string]$_.key -ceq $key }) | Select-Object -First 1 } else { $null }
        if ($doc.rows.ContainsKey($key)) {
            $row = $doc.rows[$key]
            $ticketStatus = ''
            if ($null -ne $repo -and $row['state'] -ceq 'red' -and $row['ticket']) {
                $ticketStatus = [string](Get-PqNightTicketStatus -RepoPath ([string]$repo.path) -TicketId ([string]$row['ticket']))
            }
            $state = Get-PqNightRowState $row $Now -TicketStatus $ticketStatus
        }
        else {
            $state = if ($repo) { Get-PqNightFileState (Join-Path ([string]$repo.path) ([string]$doc.watch[$key])) $Now } else { 'not a registered project' }
        }
        if ($state) { $lines.Add("  ${key}: $state") } else { $green.Add($key) }
    }
    $head = "Night runs: $($keys.Count) watched, $($lines.Count) not green"
    if ($green.Count) { $head += " (green: $($green -join ', '))" }
    return @($head) + @($lines)
}
