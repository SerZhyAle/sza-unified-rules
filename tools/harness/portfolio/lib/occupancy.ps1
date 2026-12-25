# The robot yields to the owner (TASK-FLOW rule 61; S0016 R64, decision D16 of 2026-11-10: the window is 3 minutes).
#
# Dot-source this file after loop.ps1 and picker.ps1; it defines functions only, sets no preference and prints nothing.
#
#   Get-PqTranscriptDir        the folder Claude Code keeps a repository's session transcripts in (~\.claude\projects\<path
#                              with every character that is not a letter or a digit written as '-'>), or $null.
#   Get-PqPassSessions         the session ids the dispatcher's own passes ran under (run\pass-sessions.json).
#   Add-PqPassSessions         remember more of them; the file keeps the newest 200.
#   Get-PqTranscriptOccupiedRepos  the enabled repositories a live manual session holds, by transcript alone.
#   Get-PqSessionNoYieldSet    the session ids carrying a live PID-verified opt-out marker (run\session-noyield-*.json).
#   Get-PqRepoSessionHoldOccupancy  the first live PID-verified per-session hold marker (run\session-hold-<repo>-*.json)
#                              not overridden by a live opt-out marker, honoring any runtime even when yieldToOwner is false.
#   Get-PqRepoOccupancy        is a repository occupied by a live manual session: @{ occupied; by;
#                              holderKind; ageSeconds; freeInSeconds; detail }. Five kinds of evidence are read:
#                                session-hold - a live PID-verified per-session hold marker (run\session-hold-<repo>-*.json)
#                                             not overridden by a live opt-out (run\session-noyield-*.json); honored even
#                                             when global yieldToOwner is false so any runtime can hold robots explicitly;
#                                transcript - a session transcript of the repository written within `occupiedMinutes`
#                                             (registry, default 10; the owner set 3) that is not one of the passes' own
#                                             and has no live opt-out marker;
#                                lease      - a live ticket lease whose holder is not a dispatcher pass;
#                                lock       - a live code or build lock of the repository's lock store whose holder is not
#                                             a dispatcher pass (TASK-FLOW rule 61; CANONR-0196 C-G13). In a `concurrent`
#                                             repository only a lock of the ticket itself (-TicketId) counts.
#                              A hold is not read here: the rank already skips a repository on hold.
#                              An unreadable lease listing, lock file, or session marker is no evidence (it never blocks all work);
#                              a dead PID on a session marker is ignored so crashes never leave stale holds; a transcript folder
#                              that does not exist is no evidence either (an agent that writes none is invisible, rule 61).
#                              -SkipTranscript drops the transcript kind for one call: the loop passes it for the repository
#                              a `pq start -Repo` worker names, where the owner's open session is not waited for (0.40).

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-SzaFunction Get-SzaFileDoTextLines)) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')
}

function Get-PqTranscriptDir([string]$RepoPath) {
    $profileDir = $env:USERPROFILE
    if ([string]::IsNullOrWhiteSpace($profileDir)) { $profileDir = [Environment]::GetFolderPath('UserProfile') }
    $base = Join-Path (Join-Path $profileDir '.claude') 'projects'
    if (-not [IO.Directory]::Exists($base)) { return $null } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
    $dir = Join-Path $base ([regex]::Replace([string]$RepoPath, '[^A-Za-z0-9]', '-'))
    if ([IO.Directory]::Exists($dir)) { return $dir } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
    return $null
}

function Get-PqAgyOccupancyDir([string]$RepoPath) {
    $profileDir = $env:USERPROFILE
    if ([string]::IsNullOrWhiteSpace($profileDir)) { $profileDir = [Environment]::GetFolderPath('UserProfile') }
    $base = Join-Path (Join-Path $profileDir '.gemini') 'sza-occupancy'
    if (-not [IO.Directory]::Exists($base)) { return $null } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
    $dir = Join-Path $base ([regex]::Replace([string]$RepoPath, '[^A-Za-z0-9]', '-').ToLowerInvariant())
    if ([IO.Directory]::Exists($dir)) { return $dir } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
    return $null
}

function Get-PqPassSessionsPath { return (Join-Path (Join-Path (Get-PqRoot) 'run') 'pass-sessions.json') }

function Get-PqPassSessions {
    $set = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    try {
        $path = Get-PqPassSessionsPath
        if ([IO.File]::Exists($path)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
            $doc = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $path) -DateKind String
            foreach ($item in @($doc)) {
                if ($null -eq $item) { continue }
                foreach ($id in ([string]$item -split '\s+')) {
                    if ($id) { [void]$set.Add($id) }
                }
            }
        }
    }
    catch { }
    return , $set
}

function Add-PqPassSessions([string[]]$Ids) {
    $new = @(@($Ids) | Where-Object { $_ })
    if ($new.Count -eq 0) { return }
    $path = Get-PqPassSessionsPath
    try {
        Invoke-PqStateLock {
            $dir = Split-Path -Parent $path
            New-SzaFileDoDirectory -Path $dir -Permanent
            $all = [Collections.Generic.List[string]]::new()
            try {
                if ([IO.File]::Exists($path)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
                    $existing = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $path) -DateKind String
                    foreach ($item in @($existing)) {
                        if ($null -eq $item) { continue }
                        foreach ($id in ([string]$item -split '\s+')) {
                            if ($id -and -not $all.Contains($id)) { $all.Add($id) }
                        }
                    }
                }
            }
            catch { }
            foreach ($entry in $new) {
                foreach ($id in ([string]$entry -split '\s+')) {
                    if ($id -and -not $all.Contains($id)) { $all.Add($id) }
                }
            }
            $keep = if ($all.Count -gt 200) { $all.GetRange($all.Count - 200, 200) } else { $all }
            $tmp = "$path.$PID.tmp"
            Set-SzaFileDoText -Path $tmp -Content (ConvertTo-Json -InputObject @($keep) -Compress) -Replace
            Move-SzaFileDoReplace -Source $tmp -Destination $path
        }
    }
    catch { }
}

# The holder of a lease is a dispatcher pass when the lease says the runner took it for a pass of its own
# (reason 'run-spec-queue pq<k>', the form Remove-PqKilledPassLease also relies on) or names a session a pass ran under.
function Test-PqLeaseIsPass($Lease, $PassSessions) {
    if ([string](Get-PqValue $Lease 'reason' '') -match '^run-spec-queue pq\d+') { return $true }
    $sid = [string](Get-PqValue $Lease 'sessionId' '')
    return ($sid -and $null -ne $PassSessions -and $PassSessions.Contains($sid))
}

function Test-PqTranscriptIsRobot([string]$FilePath) {
    try {
        if (-not [IO.File]::Exists($FilePath)) { return $false } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
        $buf = Read-SzaFileDoBytes -Path $FilePath -MaxBytes 1024
        if ($buf.Length -le 0) { return $false }
        return ([Text.Encoding]::UTF8.GetString($buf).Contains('an unattended queue pass'))
    }
    catch {
        return $false
    }
}

# The repository's lock store (paths.locksDir of its profile, the canon default 'temp'), resolved against the repository.
function Get-PqRepoLocksDir([string]$RepoPath) {
    $rel = 'temp'
    if ($null -ne (Get-Variable -Name PqRepoDefaults -Scope Script -ErrorAction Ignore)) {
        $d = [string]$script:PqRepoDefaults.paths['locksDir']
        if ($d) { $rel = $d }
    }
    $profileFile = Join-Path $RepoPath '.sza-profile.json'
    if ([IO.File]::Exists($profileFile)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
        try {
            $p = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $profileFile) -DateKind String
            $v = $p.paths.locksDir
            if ($v -is [string] -and $v) { $rel = $v }
        }
        catch { }
    }
    if ([IO.Path]::IsPathRooted($rel)) { return $rel }
    return (Join-Path $RepoPath $rel)
}

# A lock's process is alive with the start time the lock recorded. When Process.StartTime is denied (e.g. a recycled
# system/elevated PID like svchost), fall back to Win32_Process.CreationDate before counting it as alive; a lock
# without procStart is judged by the pid alone.
function Test-PqLockProcessAlive([int]$ProcessId, [long]$ProcStart) {
    if ($ProcessId -le 0) { return $false }
    try {
        $pRec = @(Get-SzaFileDoProcesses -ProcessId $ProcessId -Details)
        if ($pRec.Count -eq 0) { return $false }
        if ($ProcStart -eq 0) { return $true }
        if ($pRec[0].ExactStartTime) { return ($pRec[0].StartedAtUtc.ToLocalTime().Ticks -eq $ProcStart) }
        if ($null -ne $pRec[0].StartedAtUtc) {
            return ([Math]::Abs($pRec[0].StartedAtUtc.ToLocalTime().Ticks - $ProcStart) -lt 20000000L)
        }
    }
    catch { }
    return $true
}

# The pass intervals of one repository (TASK-FLOW rule 61, lock evidence): the live pass of the repository lock
# run\repo-<key>.lock (passStartedAt to now, its runner pid) and the finished passes of runs.jsonl (finishedAt minus
# seconds to finishedAt; finishedAt is local time). Only the last 512 KB of runs.jsonl are read. -> @{ intervals; runners }.
function Get-PqRepoPassIntervals([string]$RepoKey) {
    $intervals = [Collections.Generic.List[object]]::new()
    $runners = [Collections.Generic.List[int]]::new()
    $root = $null
    try { $root = Get-PqRoot } catch { $root = $null }
    if (-not $root) { return @{ intervals = $intervals; runners = $runners } }
    try {
        $lf = Join-Path (Join-Path $root 'run') "repo-$RepoKey.lock"
        if ([IO.File]::Exists($lf)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
            $st = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $lf) -DateKind String
            $passPid = [int](Get-PqValue $st 'passPid' 0)
            $since = [string](Get-PqValue $st 'passStartedAt' '')
            if ($passPid -gt 0 -and $since) {
                $start = [DateTimeOffset]::Parse($since, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
                $same = $false
                try {
                    $pRec = @(Get-SzaFileDoProcesses -ProcessId $passPid)
                    if ($pRec.Count -gt 0) {
                        if ($null -ne $pRec[0].StartedAtUtc) {
                            $same = ([Math]::Abs(($pRec[0].StartedAtUtc - $start).TotalSeconds) -lt 2)
                        }
                        else { $same = $true }
                    }
                }
                catch { $same = $true }
                if ($same) {
                    $runners.Add($passPid)
                    $intervals.Add(@{ start = $start; end = [DateTime]::UtcNow })
                }
            }
        }
    }
    catch { }
    try {
        $runs = Join-Path $root 'runs.jsonl'
        if ([IO.File]::Exists($runs)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
            $fs = [IO.FileStream]::new($runs, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)) # native-guard: read-text does not share delete (filedo:FILEDO-1486)
            try {
                $take = [long][Math]::Min($fs.Length, 524288)
                $null = $fs.Seek(-$take, [IO.SeekOrigin]::End)
                $buf = [byte[]]::new($take)
                $n = 0
                while ($n -lt $take) { $r = $fs.Read($buf, $n, $take - $n); if ($r -le 0) { break }; $n += $r }
                $text = [Text.Encoding]::UTF8.GetString($buf, 0, $n)
            }
            finally { $fs.Dispose() }
            $needle = '"repo":"' + $RepoKey + '"'
            foreach ($line in $text -split "`n") {
                if (-not $line.Contains($needle)) { continue }
                try { $row = ConvertFrom-Json -InputObject $line -DateKind String } catch { continue }
                if ([string]$row.repo -cne $RepoKey) { continue }
                $fin = [DateTime]::MinValue
                if (-not [DateTime]::TryParse([string]$row.finishedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal, [ref]$fin)) { continue }
                $end = $fin.ToUniversalTime()
                $secs = 0.0
                if ($null -ne $row.seconds) { $secs = [double]$row.seconds } elseif ($null -ne $row.minutes) { $secs = [double]$row.minutes * 60 }
                $intervals.Add(@{ start = $end.AddSeconds(-$secs); end = $end })
            }
        }
    }
    catch { }
    return @{ intervals = $intervals; runners = $runners }
}

# The holder of a lock is a dispatcher pass (TASK-FLOW rule 61): its process descends from the runner process of a live
# pass, or its acquiredAt lies inside one of the repository's pass intervals widened by 60 seconds at each end.
function Test-PqLockIsPass([DateTime]$AcquiredUtc, [int]$ProcessId, [bool]$Alive, $Passes) {
    foreach ($iv in @($Passes.intervals)) {
        if ($AcquiredUtc -ge $iv.start.AddSeconds(-60) -and $AcquiredUtc -le $iv.end.AddSeconds(60)) { return $true }
    }
    if (-not $Alive -or @($Passes.runners).Count -eq 0) { return $false }
    try {
        $parent = @{}
        foreach ($p in @(Get-SzaFileDoProcesses -Details)) {
            $parent[[int]$p.ProcessId] = [int]$p.ParentProcessId
        }
        $at = $ProcessId
        for ($hop = 0; $hop -lt 32 -and $parent.ContainsKey($at); $hop++) {
            if (@($Passes.runners) -contains $at) { return $true }
            $next = $parent[$at]
            if ($next -le 0 -or $next -eq $at) { break }
            $at = $next
        }
        if (@($Passes.runners) -contains $at) { return $true }
    }
    catch { }
    return $false
}

# The first live lock of the repository's lock store whose holder is not a dispatcher pass, as an occupancy result, else
# $null. A lock is live while its process (same start time) is alive or while acquiredAt is younger than
# occupiedMinutes (rule 61). In a concurrent repository only a lock whose reason begins with the ticket's id as a whole
# word counts. Queue folders (<NAME>.QUEUE) and unreadable files are no evidence.
function Get-PqRepoLockOccupancy([string]$RepoPath, [string]$RepoKey, [int]$Minutes, [bool]$Concurrent, [string]$TicketId) {
    if ($Concurrent -and -not $TicketId) { return $null }
    $dir = Get-PqRepoLocksDir $RepoPath
    if (-not [IO.Directory]::Exists($dir)) { return $null } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
    $files = @()
    try { $files = @(Get-SzaFileDoChildFiles -Path $dir -Filter '*.LOCK' -IncludeHidden | ForEach-Object { $_.FullName }) } catch { return $null }
    if ($files.Count -eq 0) { return $null }
    $passes = $null
    $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    foreach ($f in $files) {
        $raw = $null
        try { $raw = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $f) -DateKind String } catch { continue }
        if ($null -eq $raw -or $raw -isnot [Management.Automation.PSCustomObject]) { continue }
        if ($null -eq $raw.acquiredAt -or $null -eq $raw.lockType) { continue }
        $acq = 0L
        if (-not [long]::TryParse([string]$raw.acquiredAt, [ref]$acq)) { continue }
        $ageSec = [Math]::Max(0, ($nowMs - $acq) / 1000.0)
        $procStart = 0L
        if ($null -ne $raw.procStart) { $null = [long]::TryParse([string]$raw.procStart, [ref]$procStart) }
        $pidValue = 0
        if ($null -ne $raw.pid) { $null = [int]::TryParse([string]$raw.pid, [ref]$pidValue) }
        $alive = Test-PqLockProcessAlive $pidValue $procStart
        if (-not $alive -and $ageSec -ge ($Minutes * 60)) { continue }
        $reason = [string]$raw.reason
        if ($Concurrent -and $reason -notmatch ('^' + [regex]::Escape($TicketId) + '\b')) { continue }
        if ($null -eq $passes) { $passes = Get-PqRepoPassIntervals $RepoKey }
        $acqUtc = [DateTimeOffset]::FromUnixTimeMilliseconds($acq).UtcDateTime
        if (Test-PqLockIsPass $acqUtc $pidValue $alive $passes) { continue }
        $freeIn = if ($alive) { 0 } else { [int][Math]::Ceiling([Math]::Max(0, $Minutes * 60 - $ageSec)) }
        return @{ occupied = $true; by = 'lock'; holderKind = 'manual'; ageSeconds = [int]$ageSec; freeInSeconds = $freeIn
            detail = ([IO.Path]::GetFileName($f) + $(if ($reason) { " $reason" } else { '' })) }
    }
    return $null
}

# Live PID-verified per-session opt-out markers (run\session-noyield-<sessionId>.json).
# Dead, zero, recycled, or unreadable markers are ignored so crashes never mask live holds or transcripts.
function Get-PqSessionNoYieldSet {
    param([string[]]$Files)
    $set = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $candidates = $Files
    if ($null -eq $candidates) {
        $candidates = @()
        try {
            $runDir = Join-Path (Get-PqRoot) 'run'
            if ([IO.Directory]::Exists($runDir)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
                $candidates = @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'session-noyield-*.json' -IncludeHidden | ForEach-Object { $_.FullName })
            }
        }
        catch { return , $set }
    }
    foreach ($f in @($candidates)) {
        if (-not $f) { continue }
        $raw = $null
        try { $raw = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $f) -DateKind String } catch { continue }
        if ($null -eq $raw -or $raw -isnot [Management.Automation.PSCustomObject]) { continue }
        $pidValue = 0
        if ($null -ne $raw.pid) { $null = [int]::TryParse([string]$raw.pid, [ref]$pidValue) }
        $procStart = 0L
        if ($null -ne $raw.procStart) { $null = [long]::TryParse([string]$raw.procStart, [ref]$procStart) }
        if ($pidValue -le 0 -or -not (Test-PqLockProcessAlive $pidValue $procStart)) { continue }
        $sid = [string](Get-PqValue $raw 'sessionId' '')
        if ($sid) { [void]$set.Add($sid) }
        $rtSid = [string](Get-PqValue $raw 'runtimeSessionId' '')
        if ($rtSid) { [void]$set.Add($rtSid) }
        $stem = [IO.Path]::GetFileNameWithoutExtension($f)
        if ($stem -match '^session-noyield-(.+)$') { [void]$set.Add($Matches[1]) }
    }
    return , $set
}

# The first live PID-verified per-session hold marker (run\session-hold-<repo>-*.json) not overridden by a live opt-out.
# Honored for any runtime (Claude, Codex, Gemini, Antigravity) even when global yieldToOwner is false.
function Get-PqRepoSessionHoldOccupancy {
    param([string]$RepoKey, $NoYield, [string[]]$Files)
    if ([string]::IsNullOrWhiteSpace($RepoKey)) { return $null }
    $candidates = $Files
    if ($null -eq $candidates) {
        $candidates = @()
        try {
            $runDir = Join-Path (Get-PqRoot) 'run'
            if (-not [IO.Directory]::Exists($runDir)) { return $null } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
            $candidates = @(Get-SzaFileDoChildFiles -Path $runDir -Filter "session-hold-$RepoKey-*.json" -IncludeHidden | ForEach-Object { $_.FullName })
        }
        catch { return $null }
    }
    if (@($candidates).Count -eq 0) { return $null }
    if ($null -eq $NoYield) { $NoYield = Get-PqSessionNoYieldSet }
    $prefixPattern = '^session-hold-' + [regex]::Escape($RepoKey) + '-(.+)$'
    $nowUtc = [DateTime]::UtcNow
    foreach ($f in @($candidates)) {
        if (-not $f) { continue }
        $raw = $null
        try { $raw = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $f) -DateKind String } catch { continue }
        if ($null -eq $raw -or $raw -isnot [Management.Automation.PSCustomObject]) { continue }
        $markerRepo = [string](Get-PqValue $raw 'repo' '')
        if ($markerRepo -and $markerRepo -ine $RepoKey) { continue }
        $pidValue = 0
        if ($null -ne $raw.pid) { $null = [int]::TryParse([string]$raw.pid, [ref]$pidValue) }
        $procStart = 0L
        if ($null -ne $raw.procStart) { $null = [long]::TryParse([string]$raw.procStart, [ref]$procStart) }
        if ($pidValue -le 0 -or -not (Test-PqLockProcessAlive $pidValue $procStart)) { continue }
        $sid = [string](Get-PqValue $raw 'sessionId' '')
        if (-not $sid) {
            $stem = [IO.Path]::GetFileNameWithoutExtension($f)
            if ($stem -match $prefixPattern) { $sid = $Matches[1] }
        }
        $rtSid = [string](Get-PqValue $raw 'runtimeSessionId' '')
        if ($null -ne $NoYield -and (($sid -and $NoYield.Contains($sid)) -or ($rtSid -and $NoYield.Contains($rtSid)))) { continue }
        $ageSec = 0
        $created = [string](Get-PqValue $raw 'createdAtUtc' '')
        if ($created) {
            $parsed = [DateTimeOffset]::MinValue
            if ([DateTimeOffset]::TryParse($created, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) {
                $ageSec = [int][Math]::Max(0, ($nowUtc - $parsed.UtcDateTime).TotalSeconds)
            }
        }
        $rt = [string](Get-PqValue $raw 'runtime' '')
        $detail = if ($rt -and $sid) { "${rt}:${sid}" } elseif ($sid) { $sid } else { [IO.Path]::GetFileName($f) }
        return @{ occupied = $true; by = 'session-hold'; holderKind = 'manual'; ageSeconds = $ageSec; freeInSeconds = 0; detail = $detail }
    }
    return $null
}

function Get-PqRepoOccupancy {
    # -SkipTranscript: the repository is the one an owner's `pq start -Repo` names (TASK-FLOW 0.40 section 18), so a session
    # of the owner there is not waited for; explicit session-hold markers and lease evidence are still read.
    # -NoLock drops the lock kind (the transcript-only pre-mark); -TicketId names the ticket a lock of a concurrent
    # repository must belong to.
    param([Parameter(Mandatory)]$Repo, [Parameter(Mandatory)]$Registry, [string]$HarnessRoot, [switch]$NoLease, [switch]$SkipTranscript,
        [switch]$NoLock, [string]$TicketId)
    $path = [string]$Repo.path
    $repoKey = [string](Get-PqValue $Repo 'key' '')
    $minutes = [int](Get-PqValue $Registry 'occupiedMinutes' 10)
    $own = Get-PqPassSessions
    # TASK-FLOW 0.85 section 60: the owner regulates their own sessions; a lock still occupies the repository, a lease
    # only the ticket it names. An explicit live PID-verified session-hold marker still holds robots for any runtime.
    $yield = (Get-PqValue $Registry 'yieldToOwner' $true) -ne $false
    if (-not $yield) { $SkipTranscript = $true }

    $noYield = $null
    try {
        $runDir = Join-Path (Get-PqRoot) 'run'
        if ([IO.Directory]::Exists($runDir)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
            $sessionFiles = @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'session-*.json' -IncludeHidden | ForEach-Object { $_.FullName })
            if ($sessionFiles.Count -gt 0) {
                $noYieldFiles = @($sessionFiles | Where-Object { [IO.Path]::GetFileName($_) -like 'session-noyield-*.json' })
                if ($noYieldFiles.Count -gt 0) { $noYield = Get-PqSessionNoYieldSet -Files $noYieldFiles }
                if ($repoKey) {
                    $holdPrefix = "session-hold-$repoKey-"
                    $holdFiles = @($sessionFiles | Where-Object { [IO.Path]::GetFileName($_).StartsWith($holdPrefix, [StringComparison]::OrdinalIgnoreCase) })
                    if ($holdFiles.Count -gt 0) {
                        $holdOcc = Get-PqRepoSessionHoldOccupancy -RepoKey $repoKey -NoYield $noYield -Files $holdFiles
                        if ($null -ne $holdOcc) { return $holdOcc }
                    }
                }
            }
        }
    }
    catch { }

    $dir = if ($SkipTranscript) { $null } else { Get-PqTranscriptDir $path }
    if ($null -ne $dir) {
        $newest = $null
        $newestId = ''
        try {
            $cutoff = [DateTime]::UtcNow.AddMinutes(-$minutes)
            foreach ($fi in @(Get-SzaFileDoChildFiles -Path $dir -Filter '*.jsonl' -IncludeHidden)) {
                $f = $fi.FullName
                $t = $fi.LastWriteTimeUtc
                if ($t -lt $cutoff) { continue }
                $sid = [IO.Path]::GetFileNameWithoutExtension($f)
                if ($own.Contains($sid)) { continue }
                if ($null -ne $noYield -and $noYield.Contains($sid)) { continue }
                if (Test-PqTranscriptIsRobot $f) { continue }
                if ($null -eq $newest -or $t -gt $newest) { $newest = $t; $newestId = $sid }
            }
        }
        catch { }
        if ($null -ne $newest) {
            $age = ([DateTime]::UtcNow - $newest).TotalMinutes
            if ($age -lt $minutes) {
                # freeInSeconds: a transcript only gets younger, so the repository cannot be free before the window runs out.
                return @{ occupied = $true; by = 'transcript'; holderKind = 'manual'; ageSeconds = [int][Math]::Max(0, $age * 60); freeInSeconds = [int][Math]::Ceiling([Math]::Max(0, ($minutes - $age) * 60)); detail = $newestId }
            }
        }
    }

    $agyDir = if ($SkipTranscript) { $null } else { Get-PqAgyOccupancyDir $path }
    if ($null -ne $agyDir) {
        $agyNewest = $null
        $agyNewestId = ''
        try {
            $cutoff = [DateTime]::UtcNow.AddMinutes(-$minutes)
            foreach ($pf in @(Get-SzaFileDoChildFiles -Path $agyDir -Filter '*.json' -IncludeHidden | ForEach-Object { $_.FullName })) {
                $sid = [IO.Path]::GetFileNameWithoutExtension($pf)
                if ($own.Contains($sid)) { continue }
                if ($null -ne $noYield -and $noYield.Contains($sid)) { continue }
                $txFile = $null
                try {
                    $meta = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $pf) -DateKind String
                    $txFile = [string]$meta.transcript
                }
                catch { continue }
                $targetFile = if ($txFile -and [IO.File]::Exists($txFile)) { $txFile } else { $pf } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                $t = Get-SzaFileDoLastWriteTimeUtc $targetFile
                if ($t -lt $cutoff) { continue }
                if ($txFile -and [IO.File]::Exists($txFile) -and (Test-PqTranscriptIsRobot $txFile)) { continue } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                if ($null -eq $agyNewest -or $t -gt $agyNewest) { $agyNewest = $t; $agyNewestId = "agy:$sid" }
            }
        }
        catch { }
        if ($null -ne $agyNewest) {
            $age = ([DateTime]::UtcNow - $agyNewest).TotalMinutes
            if ($age -lt $minutes) {
                return @{ occupied = $true; by = 'transcript'; holderKind = 'manual'; ageSeconds = [int][Math]::Max(0, $age * 60); freeInSeconds = [int][Math]::Ceiling([Math]::Max(0, ($minutes - $age) * 60)); detail = $agyNewestId }
            }
        }
    }

    if (-not $NoLock) {
        $concurrent = (Get-PqValue $Repo 'concurrent' $false) -eq $true
        $lockOcc = $null
        try { $lockOcc = Get-PqRepoLockOccupancy -RepoPath $path -RepoKey ([string](Get-PqValue $Repo 'key' '')) -Minutes $minutes -Concurrent $concurrent -TicketId $TicketId }
        catch { $lockOcc = $null }
        if ($null -ne $lockOcc) { return $lockOcc }
    }

    if (-not $NoLease) {
        try {
            $script = Join-Path (Get-PqHarnessRoot $HarnessRoot) 'locks\ticket-lease.ps1'
            $r = Invoke-PqRepoChild -RepoPath $path -Script $script -Arguments @('-Verb', 'Status', '-Json') -TimeoutSeconds 60
            if (-not $r.timedOut -and $r.code -eq 0) {
                $parsed = ConvertFrom-PqLastJsonLine ([string]$r.stdout) -Array
                if ($parsed.ok) {
                    foreach ($lease in @($parsed.value)) {
                        if ($null -eq $lease) { continue }
                        $live = [string](Get-PqValue $lease 'liveness' '')
                        if ($live -cnotin @('foreign-live', 'undetermined')) { continue }
                        if (Test-PqLeaseIsPass $lease $own) { continue }
                        if (-not $yield -and [string](Get-PqValue $lease 'id' '') -cne $TicketId) { continue }
                        $quiet = Get-PqValue $lease 'lastSeenMinutes'
                        $age = if ($null -ne $quiet) { [int]([double]$quiet * 60) } else { 0 }
                        return @{ occupied = $true; by = 'lease'; holderKind = $(if ($live -ceq 'undetermined') { 'unknown' } else { 'manual' }); ageSeconds = $age; freeInSeconds = 0; detail = [string](Get-PqValue $lease 'id' '') }
                    }
                }
            }
        }
        catch { }
    }
    return @{ occupied = $false; by = $null; holderKind = $null; ageSeconds = 0; freeInSeconds = 0; detail = '' }
}

# Every enabled repository a session of the owner holds right now, read from transcripts alone: a directory listing and a
# 1 KB read per repository, no lease listing and so no child process. The loop marks them all before it ranks, so one walk
# of the rank goes past all of them. Without it the rank hands back one occupied repository per walk, a walk costs
# seconds to minutes, and the half-minute mark of the first one has lapsed before the walk for the second one is done.
# Returns an ordered map repository key -> the Get-PqRepoOccupancy result.
function Get-PqTranscriptOccupiedRepos {
    param([Parameter(Mandatory)]$Registry, [string]$HarnessRoot)
    $found = [ordered]@{}
    foreach ($r in @($Registry.repos)) {
        if ((Get-PqValue $r 'enabled' $false) -ne $true) { continue }
        $key = [string](Get-PqValue $r 'key' '')
        if (-not $key) { continue }
        try { $occ = Get-PqRepoOccupancy -Repo $r -Registry $Registry -HarnessRoot $HarnessRoot -NoLease -NoLock }
        catch { continue }
        if ($occ.occupied) { $found[$key] = $occ }
    }
    return $found
}
