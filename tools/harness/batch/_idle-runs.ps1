# The idle-run series of a ticket - how many runs in a row handed it back without moving its
# status, and what the last one's outcome was (S2695).
#
# Dot-sourced, never invoked. Holds one process-scope cache and nothing else mutable.
#
# WHY IT IS DERIVED AND NOT STORED. A stored counter would have to be zeroed on a status move,
# which means catching that event in every catalog mutator; the run journals already record both
# the outcome and whether the status moved. Walk back to the first move - or progressed row, which
# reads as moved (TASK-FLOW 0.71 section 47 item E) - other than a repeat park:
# entering the same parked status seen on either side of any of the preceding three rows for
# this ticket counts, regardless of outcome (TASK-FLOW 0.46 rule 24). The walk spans instances because every
# runs-*.jsonl is read - which is the half a per-process $processed list can never cover. The
# skip cache is not an option: the runner wipes it at every start by design, so a mark left there
# would not survive one launch.
#
# Compatible with PowerShell 5.1 and 7+, and safe to load under Set-StrictMode Latest.

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaPath') -or $null -eq (Get-Variable -Name SzaProfileDefaults -Scope Script -ErrorAction Ignore)) {
    . (Join-Path $PSScriptRoot '..\_profile.ps1')
}
if (-not (Test-Path -LiteralPath 'Function:\Test-SzaFunction')) {
    . (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
}
if (-not (Test-SzaFunction Set-SzaFileDoText)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

# Fallbacks, used only when the consuming project's profile does not carry the keys.
# Get-SzaProfileValue THROWS on an unknown key - deliberately, so a typo cannot read as "not
# configured" - and the other adopting repositories have no runner.idle* block at all, so every
# read here has to survive its absence or this library would break them the moment it loads.
$script:IdleRunDefaultThreshold = 2
$script:IdleRunDefaultOutcomes = @(
    'ok', 'timeout', 'ceiling-hit', 'claim-lost', 'no-progress', 'no-progress-or-claim-lost'
)

# One outcome under two spellings (TASK-FLOW 0.51): rows written before it say no-progress-or-claim-lost, a profile
# may name either, and a set that names one counts both.
$script:IdleRunSpellings = @('no-progress', 'no-progress-or-claim-lost')

# A runner's end of a child that worked the ticket (TASK-FLOW 0.56 item F): a set that names `timeout` counts
# `ceiling-hit` too, so a project with its own runner.idleOutcomes keeps the hold on a ticket that keeps reaching it.
$script:IdleRunCeilingKin = 'timeout'
$script:IdleRunCeilingOutcome = 'ceiling-hit'

# The third class (S4265, CANONR-0456, CANONR-0620, CANONR-0623, CANONR-1222). A run is one of: one that COUNTS (an idle outcome), one that ENDS the
# series (any other outcome, or a status move), and one that is NEUTRAL - it says nothing about the
# ticket, so the walk steps over it and neither grows nor cuts the series. Eight members: a run that
# ended on the account's usage limit, the two outcomes written when no child worked the ticket at
# all - a sibling took the claim before the launch, or the launch itself failed (TASK-FLOW rule 24) -
# an agy.exe idle background-task stall (TASK-FLOW 0.67), an honest out-of-lane self-yield
# handoff (TASK-FLOW 0.73), independent cross-model audit pass/bounce verdicts (TASK-FLOW 0.74), and
# a drift-requeue handoff (TASK-FLOW 0.89 section 64 item E).
# Not configurable on purpose: the walk tests this list BEFORE the project's own, so a profile that
# still names one of them in runner.idleOutcomes cannot change what the word means.
$script:IdleRunNeutralOutcomes = @('limit-hit', 'claim-lost-before-launch', 'launch-failed', 'idle-stall', 'self-yield', 'cross-audit-pass', 'cross-audit-bounce', 'drift-requeue', 'device-wait')

# The lift (TASK-FLOW rule 24). A held ticket whose spec file was written after its newest counted
# run ended has been edited since, and is offered once more. finishedAt is cut to whole seconds, so
# without the grace a write in the same second as the journal row would read as an edit.
$script:IdleRunLiftGraceSeconds = 60

$script:IdleRunMap = $null

function Clear-IdleRunCache {
    $script:IdleRunMap = $null
}

function Get-IdleRunProfileValue {
    param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)] $Default)
    $parts = $Path.Split('.')
    if ($parts.Length -eq 2 -and $parts[0] -ceq 'runner') {
        try {
            $runner = Get-SzaProfileValue 'runner'
            if ($null -ne $runner) {
                if ($runner -is [System.Collections.IDictionary]) {
                    if ($runner.Contains($parts[1])) { return $runner[$parts[1]] }
                    return $Default
                }
                $prop = $runner.PSObject.Properties[$parts[1]]
                if ($null -ne $prop) { return $prop.Value }
                return $Default
            }
        } catch { }
    }
    try { return (Get-SzaProfileValue $Path) } catch { return $Default }
}

function Get-IdleRunPolicy {
    <#
    .SYNOPSIS
        The project's idle-run policy: the threshold, and which outcomes count as idle.
    #>
    $threshold = [int] (Get-IdleRunProfileValue -Path 'runner.idleRunThreshold' -Default $script:IdleRunDefaultThreshold)
    if ($threshold -lt 1) { $threshold = $script:IdleRunDefaultThreshold }
    $outcomes = @(Get-IdleRunProfileValue -Path 'runner.idleOutcomes' -Default $script:IdleRunDefaultOutcomes)
    if ($outcomes.Count -eq 0) { $outcomes = $script:IdleRunDefaultOutcomes }
    $outcomes = @($outcomes | ForEach-Object { [string] $_ })
    if (@($outcomes | Where-Object { $script:IdleRunSpellings -contains $_ }).Count -gt 0) {
        $outcomes = @($outcomes + $script:IdleRunSpellings | Select-Object -Unique)
    }
    if ($outcomes -contains $script:IdleRunCeilingKin -and $outcomes -notcontains $script:IdleRunCeilingOutcome) {
        $outcomes = @($outcomes + $script:IdleRunCeilingOutcome)
    }
    return [pscustomobject]@{ Threshold = $threshold; Outcomes = $outcomes }
}

function ConvertTo-IdleRunDate {
    <#
    .SYNOPSIS
        A journal timestamp as a DateTime, whatever shape it arrived in. An unreadable one sorts
        first (MinValue) rather than throwing - a row with no usable time must not be able to
        become the newest one and end a series that is still running.
    #>
    param($Value)
    if ($Value -is [datetime]) { return $Value }
    $parsed = [datetime]::MinValue
    if ([datetime]::TryParse([string] $Value, [ref] $parsed)) { return $parsed }
    return [datetime]::MinValue
}

function Format-IdleRunDate {
    # The sortable form the journal itself writes, so a series reports the same text the row holds.
    param($Value)
    $date = ConvertTo-IdleRunDate $Value
    if ($date -eq [datetime]::MinValue) { return '' }
    return $date.ToString('s')
}

function Get-IdleRunSpecHash {
    <#
    .SYNOPSIS
        SHA-256 of the spec file normalized to LF with robot-managed header/bookkeeping lines stripped.
        Used so robot self-writes do not lift idle holds (TASK-FLOW 0.59). Compatible with PS 5.1 and 7+.
    #>
    param([string] $SpecPath = '')
    if ([string]::IsNullOrWhiteSpace($SpecPath)) { return '' }
    try {
        if (-not (Test-SzaFileDoPath -Path $SpecPath -PathType Leaf -DotNet)) { return '' }
        $raw = Get-SzaFileDoText -Path $SpecPath -NormalizeEol
        $lines = $raw.Split("`n")
        $kept = New-Object System.Collections.Generic.List[string]
        foreach ($line in $lines) {
            if ($line -match '^(?:\*\*Status:\*\*|\*\*Status note:\*\*|\*\*Updated:\*\*|Updated:|\*\*Complexity:\*\*|<!--\s*BlockQuestions entered:.*-->$|[ \t]*-\s+Blocks:\s)') {
                continue
            }
            $kept.Add($line)
        }
        $norm = [string]::Join("`n", $kept.ToArray())
        $bytes = [Text.Encoding]::UTF8.GetBytes($norm)
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            $hash = $sha.ComputeHash($bytes)
            return [BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant()
        } finally {
            $sha.Dispose()
        }
    } catch {
        return ''
    }
}

function Get-IdleRunMap {
    <#
    .SYNOPSIS
        Ticket id -> the ticket's current idle series, for every ticket the journals mention.
    .PARAMETER Refresh
        Re-read the journals. Without it the first reading in this process is reused - this map is
        built on the hot path of every release-file write, and re-reading every journal there would
        put the cost of the whole run history on each status change.
    .PARAMETER OnlyId
        Read the offered candidates' histories without replacing the process-wide full map.
    #>
    param([switch] $Refresh, [string[]]$OnlyId)
    $filtered = $PSBoundParameters.ContainsKey('OnlyId')
    if (-not $filtered -and $null -ne $script:IdleRunMap -and -not $Refresh) { return $script:IdleRunMap }

    $map = @{}
    if (-not $filtered) { $script:IdleRunMap = $map }
    elseif (-not $OnlyId) { return $map }
    $idSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($filtered) {
        foreach ($id in $OnlyId) { if ($id) { [void]$idSet.Add([string]$id) } }
    }
    # Fast fixed regex instead of a 70-way alternation across hundreds of KB of JSONL (CANONR-1219).
    $idFieldRx = [regex]::new('"id"\s*:\s*"([^"\\]+)"', [Text.RegularExpressions.RegexOptions]::CultureInvariant)

    $runsDir = $null
    try { $runsDir = (Get-SzaPath 'queueRunsDir') } catch { return $map }
    if (-not $runsDir -or -not [System.IO.Directory]::Exists($runsDir)) { return $map } # native-guard: hot-path queue write matching GetFiles below (CANONR-1207)

    $policy = Get-IdleRunPolicy
    $byId = @{}
    # .NET reads: the FileDO listing and the batch read each start a process, about 200 ms on every queue-file write
    # against 6 ms here (CANONR-1207).
    $journals = @([System.IO.DirectoryInfo]::new($runsDir).GetFiles('runs-*.jsonl') | Sort-Object -Property Name)
    foreach ($file in $journals) {
        $text = $null
        try { $text = Read-SzaFileDoNativeText -FullPath $file.FullName }
        catch { continue }
        if ([string]::IsNullOrEmpty($text)) { continue }

        $matchedLines = [Collections.Generic.List[string]]::new()
        if ($filtered) {
            $hasUnicode = $text.Contains('\u')
            if (-not $hasUnicode) {
                $matches = $idFieldRx.Matches($text)
                if ($matches.Count -eq 0) { continue }
                $seenStarts = [Collections.Generic.HashSet[int]]::new()
                foreach ($m in $matches) {
                    if (-not $idSet.Contains($m.Groups[1].Value)) { continue }
                    $ls = $text.LastIndexOf([char]"`n", $m.Index) + 1
                    if (-not $seenStarts.Add($ls)) { continue }
                    $le = $text.IndexOf([char]"`n", $m.Index)
                    if ($le -lt 0) { $le = $text.Length }
                    $line = $text.Substring($ls, $le - $ls).TrimEnd("`r").Trim()
                    if ($line.Length -gt 0) { $matchedLines.Add($line) }
                }
            }
        }
        if ($matchedLines.Count -eq 0 -and (-not $filtered -or $text.Contains('\u'))) {
            foreach ($rawLine in $text.Split("`n")) {
                $line = $rawLine.TrimEnd("`r").Trim()
                if ($line.Length -eq 0) { continue }
                if ($filtered -and -not $line.Contains('\u')) {
                    $lm = $idFieldRx.Match($line)
                    if (-not $lm.Success -or -not $idSet.Contains($lm.Groups[1].Value)) { continue }
                }
                $matchedLines.Add($line)
            }
        }
        if ($matchedLines.Count -eq 0) { continue }

        # Parse all matched rows in one ConvertFrom-Json call; fall back per line when a half-written tail line fails.
        $parsedRows = $null
        try {
            $parsedRows = ConvertFrom-Json -InputObject ('[' + [string]::Join(',', $matchedLines) + ']') -NoEnumerate -ErrorAction Stop
        } catch {
            $parsedRows = $null
        }
        if ($null -ne $parsedRows) {
            foreach ($record in $parsedRows) {
                if ($null -eq $record) { continue }
                $idProp = $record.PSObject.Properties['id']
                if ($null -eq $idProp) { continue }
                $id = [string]$idProp.Value
                if ([string]::IsNullOrWhiteSpace($id)) { continue }
                if ($filtered -and -not $idSet.Contains($id)) { continue }
                if (-not $byId.ContainsKey($id)) { $byId[$id] = New-Object System.Collections.Generic.List[object] }
                $byId[$id].Add($record)
            }
        } else {
            foreach ($line in $matchedLines) {
                $record = $null
                try { $record = ConvertFrom-Json -InputObject $line -ErrorAction Stop } catch { continue }
                if ($null -eq $record) { continue }
                $idProp = $record.PSObject.Properties['id']
                if ($null -eq $idProp) { continue }
                $id = [string]$idProp.Value
                if ([string]::IsNullOrWhiteSpace($id)) { continue }
                if ($filtered -and -not $idSet.Contains($id)) { continue }
                if (-not $byId.ContainsKey($id)) { $byId[$id] = New-Object System.Collections.Generic.List[object] }
                $byId[$id].Add($record)
            }
        }
    }

    foreach ($id in $byId.Keys) {
        # Sorted by the record's own finishedAt, not by file order: two instances write two files,
        # and their rows interleave in time.
        #
        # Sorted as a DATE, never as the string. ConvertFrom-Json turns the journal's sortable
        # 's' timestamp into a DateTime, and casting that back to a string renders it in the
        # current culture - '09/06/2026 17:18:16' here - which sorts month-first and puts every
        # January after every December. Coerce both shapes to a DateTime instead.
        $listForId = $byId[$id]
        $ordered = @()
        if ($listForId.Count -le 1) {
            $ordered = @($listForId.ToArray())
        } else {
            $ordered = @($listForId | Sort-Object -Property @{ Expression = { ConvertTo-IdleRunDate $_.finishedAt } })
        }
        $count = 0
        $lastOutcome = ''
        $lastFinishedAt = ''
        $lastSpecHash = ''
        # The outcome of the newest run that a child worked, moved or not (CANONR-0390): the idle walk below stops at a
        # status move, but a pass that moved the ticket and then hit the ceiling is exactly the one a later pass must
        # not repeat whole. Neutral rows (no child worked the ticket) are stepped over.
        $previousOutcome = ''
        for ($i = $ordered.Count - 1; $i -ge 0; $i--) {
            $candidate = ''
            try { $candidate = [string] $ordered[$i].outcome } catch { $candidate = '' }
            if ($script:IdleRunNeutralOutcomes -contains $candidate) { continue }
            $previousOutcome = $candidate
            break
        }
        for ($i = $ordered.Count - 1; $i -ge 0; $i--) {
            $record = $ordered[$i]
            $moved = $false
            try { $moved = [bool] $record.moved } catch { $moved = $false }
            if (-not $moved) {
                # A progressed run advanced the ticket without moving its status (TASK-FLOW 0.71
                # section 47 item E): the walk ends the series here exactly as on a move. Rows
                # written before the key read as before.
                try { if ([bool] $record.progressed) { $moved = $true } } catch { $moved = $false }
            }
            $repeatPark = $false
            if ($moved) {
                $after = $record.PSObject.Properties['statusAfter']
                if ($after -and $after.Value -in @('BlockQuestions', 'BlockExternal', 'BlockByOtherTask')) {
                    for ($j = $i - 1; $j -ge [Math]::Max(0, $i - 3); $j--) {
                        $prior = $ordered[$j]
                        $priorBefore = $prior.PSObject.Properties['statusBefore']
                        $priorAfter = $prior.PSObject.Properties['statusAfter']
                        if (($priorBefore -and $priorBefore.Value -eq $after.Value) -or
                            ($priorAfter -and $priorAfter.Value -eq $after.Value)) {
                            $repeatPark = $true
                            break
                        }
                    }
                }
                if (-not $repeatPark) { break }
            }
            $outcome = ''
            try { $outcome = [string] $record.outcome } catch { $outcome = '' }
            if (-not $repeatPark -and $script:IdleRunNeutralOutcomes -contains $outcome) { continue }
            # An outcome the project does not call idle ends the series rather than being skipped
            # over: the series claims CONSECUTIVE idle runs, and stepping past a record that is not
            # one would join two separate series into a count no run ever produced.
            if (-not $repeatPark -and $policy.Outcomes -notcontains $outcome) { break }
            if ($count -eq 0) {
                $lastOutcome = $outcome
                try { $lastFinishedAt = Format-IdleRunDate $record.finishedAt } catch { $lastFinishedAt = '' }
                try {
                    $sh = $record.PSObject.Properties['specHash']
                    if ($sh -and $sh.Value) { $lastSpecHash = [string] $sh.Value }
                } catch { $lastSpecHash = '' }
            }
            $count++
        }
        $map[$id] = [pscustomobject]@{
            Id             = $id
            Count          = $count
            LastOutcome    = $lastOutcome
            LastFinishedAt = $lastFinishedAt
            LastSpecHash   = $lastSpecHash
            PreviousOutcome = $previousOutcome
        }
    }

    return $map
}

function Get-PreviousRunOutcome {
    <#
    .SYNOPSIS
        The outcome of the newest run that worked the ticket ('ceiling-hit', 'ok', ..), or '' when the journals never
        mention it. Reads only this ticket's rows and leaves the process-wide map alone. Never throws.
    #>
    param([Parameter(Mandatory)][string] $Id)
    try {
        $map = Get-IdleRunMap -OnlyId @($Id)
        if ($map.ContainsKey($Id)) { return [string] $map[$Id].PreviousOutcome }
    } catch { }
    return ''
}

function Get-IdleRunSeries {
    <#
    .SYNOPSIS
        One ticket's idle series. A ticket the journals never mention reports a zero count, never
        $null, so a caller can read .Count without testing for absence first.
    #>
    param([Parameter(Mandatory)][string] $Id, [switch] $Refresh)
    $map = Get-IdleRunMap -Refresh:$Refresh
    if ($map.ContainsKey($Id)) { return $map[$Id] }
    return [pscustomobject]@{ Id = $Id; Count = 0; LastOutcome = ''; LastFinishedAt = ''; LastSpecHash = ''; PreviousOutcome = '' }
}

function Test-IdleRunLifted {
    <#
    .SYNOPSIS
        True when the ticket's spec file was last written more than the grace after its newest counted
        run ended: the ticket was edited since, so the hold steps aside for one pass. Every doubt
        answers $false - no path, no file, an unreadable time. -SpecPath is an absolute path.
    #>
    param([Parameter(Mandatory)] $Series, [string] $SpecPath = '')
    if ([string]::IsNullOrWhiteSpace($SpecPath)) { return $false }
    $finished = ConvertTo-IdleRunDate $Series.LastFinishedAt
    if ($finished -eq [datetime]::MinValue) { return $false }
    try {
        $fi = [IO.FileInfo]::new($SpecPath) # native-guard: hot-path queue-file idle lift mtime matching Get-IdleRunMap
        if (-not $fi.Exists) { return $false }
        $written = $fi.LastWriteTimeUtc.ToLocalTime()
        if ($written -le $finished.AddSeconds($script:IdleRunLiftGraceSeconds)) { return $false }
        $shProp = $Series.PSObject.Properties['LastSpecHash']
        if ($shProp -and -not [string]::IsNullOrWhiteSpace([string]$shProp.Value)) {
            $nowHash = Get-IdleRunSpecHash -SpecPath $SpecPath
            if ($nowHash -and $nowHash -ceq [string]$shProp.Value) { return $false }
        }
        return $true
    } catch {
        return $false
    }
}

function Test-IdleRunHeld {
    <#
    .SYNOPSIS
        True when this ticket has reached the project's threshold and automatic ranking must pass
        it over. The comparison lives here so the ranker, the queue renderer and the runner cannot
        disagree about where the line is. With -SpecPath the lift applies (TASK-FLOW rule 24).
    #>
    param([Parameter(Mandatory)][string] $Id, [string] $SpecPath = '', [switch] $Refresh, $Series)
    if ($null -eq $Series) { $Series = Get-IdleRunSeries -Id $Id -Refresh:$Refresh }
    if ($series.Count -lt (Get-IdleRunPolicy).Threshold) { return $false }
    return (-not (Test-IdleRunLifted -Series $series -SpecPath $SpecPath))
}
