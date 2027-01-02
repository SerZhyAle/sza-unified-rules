# The owner's queue file, PORTFOLIO_QUEUE.md (TASK-FLOW rules 44 and 64; S0015 QUEUE-FILE.md section 4, R59-R61,
# R66, R67).
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing. State: $script: variables
# named Pq*, in the script scope that loads this file - a script run in-process by a caller does not have them.
#
#   Read-PqQueueFile -Path <file> [-KnownRepos <string[]>] [-TicketLookup <sb param($repo,$id)>]
#       @{ rows; held; bad; hash; bom; eol; present }. Never writes, locks or touches the file (FileShare.ReadWrite,
#       FileAccess.Read). rows are the active rows in effective order, held the rows under a hold heading (file
#       order), each @{ package; packageText; repo; id; kind; line; text; pinned }: kind 'ticket' for <repo>:<id>, 'head'
#       for <repo> and <repo>:* (id $null); package -1 for the implicit package before the first heading, the
#       integer value of a numbered heading, [long]::MaxValue for '--'; packageText $null, the digits as written,
#       '--' or 'hold'; pinned $true when a ticket row carries the '# pin' comment. bad entries are @{ kind; line; text; package; packageText; repo; id; rowKind; held }, kind unknownRepo,
#       unknownTicket, closed, duplicate or unparsable, text cut to 80 characters (the queue.row payload).
#       -KnownRepos absent: every key is known. -TicketLookup absent: every ticket exists and is open; it returns
#       @{ exists; closed } (closed: Verified or Archived). An absent file is an empty queue with present $false.
#
#   Add-PqQueuePin -Path -Ticket <repo:id> [-KnownRepos] [-Log] [-BeforeRename <sb>]
#       moves the row to the top of the first numbered package and marks it '  # pin' (TASK-FLOW 0.68 section 44 item F).
#   Remove-PqQueuePin -Path -Ticket <repo:id> [-KnownRepos] [-Log] [-BeforeRename <sb>]
#       strips the '# pin' marker from matching ticket row(s) while keeping all other trailing comments; ok $true,
#       changed $false when the row is not pinned or absent.
#   Move-PqQueueRow -Path -Ticket <repo:id> -Mode <Up|Down|Top|Bottom|Before|After> [-Anchor <repo:id>] [-KnownRepos] [-Log] [-BeforeRename <sb>]
#       moves an active ticket row without crossing into or out of the hold section.
#   Set-PqQueueHold -Path -Target <repo|repo:*|repo:id> [-KnownRepos] [-Log] [-BeforeRename <sb>]
#   Remove-PqQueueHold -Path -Target [-Log] [-BeforeRename <sb>]
#       @{ ok; changed; error; message; hash }. Named errors: QueueFileMissing (only -Init creates the file),
#       QueueChangedOnDisk, UnknownRepoKey, NotHeld (ok $true, changed $false), TargetInvalid, TargetNotFound,
#       TargetHeld, AnchorInvalid, AnchorNotFound, AnchorHeld, ModeInvalid, QueueWriteFailed.
#       Every write goes through Write-PqQueueText: one read, the edit, a temp file in the same directory, the
#       re-hash of the target, the rename. The file's BOM and line ending are kept; no other line moves.
#
#   Sort-PqQueueByRank -Path -ProjectOrder <string[]> [-Log] [-BeforeRename <sb>]
#       pq arrange (rule 44): the active part - from the first heading or row to the hold heading - is rewritten in
#       the order of work: one package '1', then the rows by project order - the keys as given, which pq takes from
#       the registry (Get-PqRepoOrder: rank ascending, equal ranks in array order), an unknown key after every known
#       one - each project's rows in the reader's order (package, then line), a blank line between two projects, then
#       the comment-only and unparsable lines of the active part. The order the dispatcher reads does not change.
#       Lines above the active part and everything under hold are not touched. @{ ok; changed; moved; error;
#       message; hash }.
#
#   Initialize-PqQueueFile -Path -Registry [-Log]
#       writes a first file only when none exists (rule 64): the comment header, package 1, one row per registered
#       repository in rank ascending then array order, each '<key>  # role: <role>'. @{ ok; changed; status
#       (written|exists); hash }.
#
#   Get-PqTicketQueuePath -Repo <registry record>
#       a repository's own ticket queue file: its registry record's releaseQueue, else its profile's
#       paths.releaseQueue or its ledger (paths.journal) when it has a profile, else the harness default's
#       paths.releaseQueue. No other file name is tried: a queue kept under another name is named in the profile.
#   Register-PqTicketFiles -Repo <registry record> [-HarnessRoot] [-List]
#       file -> ledger (rule 65): every '<id>_<slug>.md' of the specs directory with no row is inserted through the
#       repository's insert.ps1. @{ repo; id; file; status; ok; err } per file tried; -List only names them (ok
#       $null) and writes nothing. State: the files the tool
#       refused, not offered again by this process until they change.
#   Repair-PqTicketFileRefs -Repo <registry record> [-HarnessRoot] [-List]
#       ledger -> moved file (rule 68): a row of the active journal whose 'file' is missing gets the one file of the
#       same name in the other of paths.specsDir and paths.specArchiveDir, through the repository's update.ps1 -File.
#       @{ repo; id; from; to; ok; err } per row tried; -List only names them. State: the rows the tool refused, not
#       offered again by this process until the journal changes.
#   Read-PqTicketQueueRows -Path <file> [-RepoPath <dir>]
#       that file's ticket rows in file order, each @{ id; token; tail; unscheduled } (token: the id with its slug;
#       tail: changed, status and any note, as written; unscheduled: under its '--'); $null when the file is absent or
#       unreadable. A row's id matches the shipped S####, T#### and XX-#### shapes plus, with -RepoPath, that
#       repository's grammar.ticketIdPattern (its core between the anchors, the harness default behind it); an id of
#       any other shape still makes the whole file unsupported (S0149).
#   Get-PqQueueSources -Registry
#       [ordered] key -> Read-PqTicketQueueRows of every registered repository, in registry order.
#   Sync-PqRegisteredQueues -Path -Registry [-Key] [-Log]
#       Register-PqTicketFiles for the enabled repositories (or -Key), each result recorded as ticket.created
#       (source import) or queue.row (kind unregistered), then Repair-PqTicketFileRefs for the same repositories, each
#       rewrite recorded as ticket.relinked or queue.row (kind unrelinked), then Sync-PqQueueFile from
#       Get-PqQueueSources under the machine-wide sync lock; the result carries registered and relinked. Under the
#       registry's queueOrder list a sync that added a row, or parked one as BlockByOtherTask (0.84), then arranges the file by dependency (TASK-FLOW 0.68 section 44
#       item D, Invoke-PqSyncArrange) and the result carries arranged.
#   Sync-PqQueueFile -Path -Sources <IDictionary> [-Log] [-BeforeRename <sb>]
#       keeps the file the way a repository's plan tool keeps its RELEASE_QUEUE.md: a <repo>:<id> row whose ticket is
#       still in its repository's queue gets that ticket's slug, changed time ('yy-MM-dd HH:mm' whatever shape the source
#       has) and status (an owner's # comment stays, a note repeated in it back to back is cut to one);
#       a row whose ticket has left that queue (closed, or waiting for the owner's test) is removed; a queued ticket
#       the file names nowhere, active or held, is added right after the last active row of its repository (reader's
#       order), or, for a repository with none, in a group of its own at the bottom of the active part, above the
#       hold heading; Sources order then queue order. No line moves. A repository whose rows are $null, and a key Sources
#       does not name, are left as they are. @{ ok; changed; added; updated; removed; error; message; hash }.
#
# A row may carry its ticket's slug and columns, as the sync writes it: 'fms-web:S0033_contract-sync  26-10-19 11:51
# In Progress'. The id ends at the first '_'; the rest of the line is a comment. The column header line
# 'ticket  changed  status' is skipped.

# paths.ps1 keeps no state, so its function says whether it is loaded. events.ps1 keeps $script: state in the script
# scope that loads it (CANONR-0442) and its functions only in the loading scope (CANONR-0574): require both.
. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoChildFiles')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }
if (-not (Test-SzaFunction Get-PqPath)) { . (Join-Path $PSScriptRoot 'paths.ps1') }
if (-not (Test-SzaFunction Get-PqNow) -or $null -eq (Get-Variable -Name PqLogs -Scope Script -ErrorAction Ignore)) { . (Join-Path $PSScriptRoot 'events.ps1') }

$script:PqQueueRowPattern = '^(?<repo>[a-z][a-z0-9-]*)(?::(?<id>\*|[^\s:#_]+)(?:_[^\s#]*)?)?$'
# The ticket id shapes every repository's queue rows share; a repository's own grammar.ticketIdPattern joins them as
# one more alternative (Get-PqTicketIdShapes, S0149).
$script:PqTicketIdShapes = 'S\d{4,}|T\d{4,}|[A-Z][A-Z0-9]*-\d+'
$script:PqQueueUnscheduled = [long]::MaxValue
$script:PqQueueTicketWidth = 74
$script:PqProfileDefaults = $null
# The statuses whose ticket has left the queue, for a repository read from its ledger or from a hand-kept table: the
# release-ready set of spec_catalog/_status-sets.ps1 (Implemented, Verified, BlockNeedUserTest - a ticket waiting for the
# owner's test leaves the queue, as the header above and the operator's guide say), plus Archived and the legacy word
# Closed. One list for every reader in this file; _status-sets.ps1 itself is not dot-sourced here because it loads
# _profile.ps1, which caches one project root.
$script:PqQueueLeftStatuses = @('Verified', 'Archived', 'Implemented', 'BlockNeedUserTest', 'Closed')

function Get-PqQueueHash([byte[]]$Bytes) {
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function ConvertTo-PqQueueCut([string]$Text) {
    if ($Text.Length -le 80) { return $Text }
    return $Text.Substring(0, 80)
}

function Read-PqQueueBytes([string]$Path) {
    return , (Read-SzaFileDoBytes -Path $Path)
}

# Bytes -> @{ lines (no terminators); bom; eol; final (the text ended with a line terminator) }.
function Split-PqQueueText([byte[]]$Bytes) {
    $bom = $Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF
    $offset = if ($bom) { 3 } else { 0 }
    $text = [Text.UTF8Encoding]::new($false).GetString($Bytes, $offset, $Bytes.Length - $offset)
    $eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = [regex]::Split($text, '\r?\n')
    $final = $false
    if ($lines.Length -gt 0 -and $lines[$lines.Length - 1] -eq '') {
        $final = $lines.Length -gt 1
        $lines = if ($lines.Length -gt 1) { $lines[0..($lines.Length - 2)] } else { @() }
    }
    return @{ lines = [string[]]@($lines); bom = $bom; eol = $eol; final = $final }
}

# One line: @{ type = skip|heading|hold|row|unparsable; package; packageText; repo; id; kind; token }.
function Get-PqQueueLine([string]$Line) {
    $hash = $Line.IndexOf('#')
    $body = if ($hash -ge 0) { $Line.Substring(0, $hash) } else { $Line }
    $body = $body.Trim()
    if ($body.Length -eq 0) { return @{ type = 'skip' } }
    if ($body -match '^\d+$') {
        $value = [long]0
        if (-not [long]::TryParse($body, [ref]$value) -or $value -ge $script:PqQueueUnscheduled) { $value = $script:PqQueueUnscheduled - 1 }
        return @{ type = 'heading'; package = $value; packageText = $body }
    }
    if ($body -ceq '--') { return @{ type = 'heading'; package = $script:PqQueueUnscheduled; packageText = '--' } }
    if ($body -ieq 'hold') { return @{ type = 'hold' } }
    if ($body -cmatch '^ticket\s+changed\s+status$') { return @{ type = 'skip' } }
    $token = ($body -split '\s+', 2)[0]
    $m = [regex]::Match($token, $script:PqQueueRowPattern)
    if (-not $m.Success) { return @{ type = 'unparsable'; token = $token } }
    $id = if ($m.Groups['id'].Success -and $m.Groups['id'].Value -cne '*') { $m.Groups['id'].Value } else { $null }
    $kind = if ($null -eq $id) { 'head' } else { 'ticket' }
    return @{ type = 'row'; repo = $m.Groups['repo'].Value; id = $id; kind = $kind; token = $token }
}

function Read-PqQueueFile {
    param([Parameter(Mandatory)][string]$Path, [string[]]$KnownRepos, [scriptblock]$TicketLookup)
    $result = @{ rows = @(); held = @(); bad = @(); hash = $null; bom = $false; eol = "`n"; present = $false }
    if (-not [IO.File]::Exists($Path)) { return $result } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    $bytes = Read-PqQueueBytes $Path
    $result.present = $true
    $result.hash = Get-PqQueueHash $bytes
    $split = Split-PqQueueText $bytes
    $result.bom = $split.bom
    $result.eol = $split.eol
    $known = $null
    if ($PSBoundParameters.ContainsKey('KnownRepos')) { $known = [Collections.Generic.HashSet[string]]::new([string[]]@($KnownRepos), [StringComparer]::Ordinal) }
    $rows = [Collections.Generic.List[object]]::new()
    $held = [Collections.Generic.List[object]]::new()
    $bad = [Collections.Generic.List[object]]::new()
    $seenActive = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $seenHeld = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $package = [long]-1
    $packageText = $null
    $inHold = $false
    $lineNo = 0
    $lookupCache = @{}
    foreach ($line in $split.lines) {
        $lineNo++
        $p = Get-PqQueueLine $line
        # if, not switch: continue inside a switch continues the switch, not this loop.
        if ($p.type -eq 'skip') { continue }
        if ($p.type -eq 'heading') { $package = $p.package; $packageText = $p.packageText; $inHold = $false; continue }
        if ($p.type -eq 'hold') { $inHold = $true; continue }
        $pkgText = if ($inHold) { 'hold' } else { $packageText }
        $text = ConvertTo-PqQueueCut $line.Trim()
        if ($p.type -eq 'unparsable') {
            $bad.Add([ordered]@{ kind = 'unparsable'; line = $lineNo; text = $text; package = $package; packageText = $pkgText; repo = $null; id = $null; rowKind = $null; held = $inHold })
            continue
        }
        # pinned: the row carries the '# pin' comment of pq pin (TASK-FLOW 0.68 section 44 item F), read from the whole line.
        $rowBody = if ($line.IndexOf('#') -ge 0) { $line.Substring(0, $line.IndexOf('#')) } else { $line }
        $rowAgentLane = [string[]]@()
        if ($null -ne $p.id -and $rowBody -cmatch '\[agent:(?<lane>[^\]\s]+)\]') {
            $rowAgentLane = [string[]]@($Matches['lane'].Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
        $row = [ordered]@{ package = $package; packageText = $pkgText; repo = $p.repo; id = $p.id; kind = $p.kind; line = $lineNo; text = $text
            pinned = ($null -ne $p.id -and $line -match '(?:^|\s)#\s*pin\b'); agentLane = $rowAgentLane }
        $badKind = $null
        if ($null -ne $known -and -not $known.Contains($p.repo)) { $badKind = 'unknownRepo' }
        elseif ($null -ne $p.id -and $TicketLookup) {
            $ck = "$($p.repo):$($p.id)"
            if (-not $lookupCache.ContainsKey($ck)) { $lookupCache[$ck] = & $TicketLookup $p.repo $p.id }
            $t = $lookupCache[$ck]
            if ($null -eq $t -or -not $t.exists) { $badKind = 'unknownTicket' }
            elseif ($t.closed) { $badKind = 'closed' }
        }
        if ($null -eq $badKind) {
            $dedup = if ($null -eq $p.id) { $p.repo } else { "$($p.repo):$($p.id)" }
            # Assigned, not taken from an if expression: a collection returned that way is enumerated away.
            $seen = $seenActive
            if ($inHold) { $seen = $seenHeld }
            if (-not $seen.Add($dedup)) { $badKind = 'duplicate' }
        }
        if ($null -ne $badKind) {
            $bad.Add([ordered]@{ kind = $badKind; line = $lineNo; text = $text; package = $package; packageText = $pkgText; repo = $p.repo; id = $p.id; rowKind = $p.kind; held = $inHold })
            continue
        }
        if ($inHold) { $held.Add($row) } else { $rows.Add($row) }
    }
    # Packages ascending by value, then line order; Sort-Object -Stable keeps file order inside equal keys.
    $result.rows = @($rows | Sort-Object -Stable -Property @{ Expression = { $_.package } }, @{ Expression = { $_.line } })
    $result.held = $held.ToArray()
    $result.bad = $bad.ToArray()
    return $result
}

$script:PqQueueIdleMarker = [regex]::new('\[idle\s+(?<n>\d+),\s*(?<o>[^\]]+)\]', [Text.RegularExpressions.RegexOptions]::CultureInvariant)

function Get-PqQueueIdleRows([string]$Path) {
    # S0105: the active ticket rows that carry the marker a repository's plan tool puts on a ticket that idle runs in a
    # row have parked (spec_catalog/_lib.ps1), as the sync copies it here: file order, each @{ repo; id; idle; outcome;
    # changed } (changed: the row's 'yy-MM-dd HH:mm' column, else ''). Rows under hold are left out. Read from the raw
    # line - a row's `text` from Read-PqQueueFile is cut at 80 characters, short of the marker. Never writes; an absent
    # or unreadable file is an empty list. Callers wrap the call in @().
    $out = [Collections.Generic.List[object]]::new()
    if (-not $Path -or -not [IO.File]::Exists($Path)) { return $out.ToArray() } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    try { $lines = (Split-PqQueueText (Read-PqQueueBytes $Path)).lines } catch { return $out.ToArray() }
    $inHold = $false
    foreach ($line in $lines) {
        $p = Get-PqQueueLine $line
        if ($p.type -eq 'heading') { $inHold = $false; continue }
        if ($p.type -eq 'hold') { $inHold = $true; continue }
        if ($p.type -ne 'row' -or $p.kind -ne 'ticket' -or $inHold) { continue }
        $hash = $line.IndexOf('#')
        $body = if ($hash -ge 0) { $line.Substring(0, $hash) } else { $line }
        $m = $script:PqQueueIdleMarker.Match($body)
        if (-not $m.Success) { continue }
        $c = [regex]::Match($body, '\s(?<d>\d{2}-\d{2}-\d{2} \d{2}:\d{2})\s')
        $out.Add([ordered]@{ repo = $p.repo; id = $p.id; idle = [int]$m.Groups['n'].Value; outcome = $m.Groups['o'].Value.Trim(); changed = $(if ($c.Success) { $c.Groups['d'].Value } else { '' }) })
    }
    return $out.ToArray()
}

# ---- writers ----

function ConvertTo-PqQueueTarget([string]$Target) {
    if ([string]::IsNullOrWhiteSpace($Target)) { return $null }
    $m = [regex]::Match($Target.Trim(), $script:PqQueueRowPattern)
    if (-not $m.Success) { return $null }
    $id = if ($m.Groups['id'].Success -and $m.Groups['id'].Value -cne '*') { $m.Groups['id'].Value } else { $null }
    return @{ repo = $m.Groups['repo'].Value; id = $id; text = $Target.Trim() }
}

function Test-PqQueueMatch($Parsed, $Target) {
    return $Parsed.type -eq 'row' -and $Parsed.repo -ieq $Target.repo -and (
        ($null -eq $Parsed.id -and $null -eq $Target.id) -or ($null -ne $Parsed.id -and $Parsed.id -ceq $Target.id))
}

# Counts of the active and the held rows of a line array, for queue.edited.
function Get-PqQueueCounts([string[]]$Lines) {
    $rows = 0; $hold = 0; $inHold = $false
    foreach ($l in $Lines) {
        $p = Get-PqQueueLine $l
        switch ($p.type) {
            'heading' { $inHold = $false }
            'hold' { $inHold = $true }
            'row' { if ($inHold) { $hold++ } else { $rows++ } }
        }
    }
    return @{ rows = $rows; hold = $hold }
}

# The lock every writer of one queue file shares, across processes: the mutex of the sync. Held by the calling thread it
# is re-entrant, so a write inside a sync does not wait for itself. $null when it stayed busy for the whole wait.
function Enter-PqQueueLock([string]$Path, [int]$Seconds) {
    $bytes = [Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($Path).ToLowerInvariant())
    $mutex = [Threading.Mutex]::new($false, 'sza-pq-sync-' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)))
    $locked = $false
    try { $locked = $mutex.WaitOne([TimeSpan]::FromSeconds($Seconds)) }
    catch [Threading.AbandonedMutexException] { $locked = $true }
    if ($locked) { return $mutex }
    $mutex.Dispose()
    return $null
}

function Exit-PqQueueLock($Mutex) {
    if ($null -eq $Mutex) { return }
    $Mutex.ReleaseMutex()
    $Mutex.Dispose()
}

# The one write path of the queue file. $Edit receives a List[string] of the lines and returns $true when it changed
# them, $false for no change, or a string naming an error. The read, the edit and the rename run under the queue lock,
# so another pq writer waits instead of failing this write; QueueChangedOnDisk is left for a writer outside the lock
# (the owner's editor), and for a lock that stayed busy.
function Write-PqQueueText {
    param([string]$Path, [scriptblock]$Edit, [switch]$Log, [scriptblock]$BeforeRename)
    $queueLock = Enter-PqQueueLock $Path 30
    try { return (Write-PqQueueTextLocked -Path $Path -Edit $Edit -Log:$Log -BeforeRename $BeforeRename) }
    finally { Exit-PqQueueLock $queueLock }
}

function Write-PqQueueTextLocked {
    param([string]$Path, [scriptblock]$Edit, [switch]$Log, [scriptblock]$BeforeRename)
    if (-not [IO.File]::Exists($Path)) { return @{ ok = $false; changed = $false; error = 'QueueFileMissing'; message = "no queue file at $Path; run 'pq queue -Init'"; hash = $null } } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    $bytes = Read-PqQueueBytes $Path
    $before = Get-PqQueueHash $bytes
    $split = Split-PqQueueText $bytes
    $lines = [Collections.Generic.List[string]]::new([string[]]$split.lines)
    $outcome = & $Edit $lines
    if ($outcome -is [string]) { return @{ ok = ($outcome -ceq 'NotHeld'); changed = $false; error = $outcome; message = $null; hash = $before } }
    if (-not $outcome) { return @{ ok = $true; changed = $false; error = $null; message = $null; hash = $before } }
    $text = [string]::Join($split.eol, $lines)
    if ($split.final -or $lines.Count -gt 0) { $text += $split.eol }
    $body = [Text.UTF8Encoding]::new($false).GetBytes($text)
    if ($split.bom) { $body = [byte[]](@(0xEF, 0xBB, 0xBF) + $body) }
    $dir = Split-Path -Parent $Path
    $temp = Join-Path $dir ('.' + (Split-Path -Leaf $Path) + '.' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp')
    try {
        $null = New-SzaFileDoTextFile -Path $temp -Content $text -Bom:$split.bom
        if ($BeforeRename) { $null = & $BeforeRename }
        $now = if ([IO.File]::Exists($Path)) { Get-PqQueueHash (Read-PqQueueBytes $Path) } else { $null } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
        if ($now -cne $before) {
            Remove-SzaFileDoItem -Path $temp -Permanent -NoUndo
            return @{ ok = $false; changed = $false; error = 'QueueChangedOnDisk'; message = "$Path changed on disk since it was read; nothing written"; hash = $now }
        }
        Move-SzaFileDoReplace -Source $temp -Destination $Path
    }
    catch {
        if ([IO.File]::Exists($temp)) { try { Remove-SzaFileDoItem -Path $temp -Permanent -NoUndo -IgnoreErrors } catch { } } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
        return @{ ok = $false; changed = $false; error = 'QueueWriteFailed'; message = $_.Exception.Message; hash = $before }
    }
    $hash = Get-PqQueueHash $body
    if ($Log) {
        $c = Get-PqQueueCounts $lines.ToArray()
        if ($null -eq $script:PqDefaultLog) { $null = Open-PqLog -Writer cli }
        $null = Write-PqEvent -Ev 'queue.edited' -D ([ordered]@{ hash = $hash; rows = $c.rows; hold = $c.hold })
    }
    return @{ ok = $true; changed = $true; error = $null; message = $null; hash = $hash }
}

function Test-PqQueueKnown($Target, [string[]]$KnownRepos, [bool]$Given) {
    if (-not $Given) { return $true }
    return @($KnownRepos) -ccontains $Target.repo
}

function Add-PqQueuePin {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Ticket, [string[]]$KnownRepos, [switch]$Log, [scriptblock]$BeforeRename)
    $t = ConvertTo-PqQueueTarget $Ticket
    if ($null -eq $t -or $null -eq $t.id) { return @{ ok = $false; changed = $false; error = 'TargetInvalid'; message = "'$Ticket' is not <repoKey>:<id>"; hash = $null } }
    if (-not (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { return @{ ok = $false; changed = $false; error = 'QueueFileMissing'; message = "no queue file at $Path; run 'pq queue -Init'"; hash = $null } }
    if (-not (Test-PqQueueKnown $t $KnownRepos $PSBoundParameters.ContainsKey('KnownRepos'))) { return @{ ok = $false; changed = $false; error = 'UnknownRepoKey'; message = "no repository '$($t.repo)' in the registry"; hash = $null } }
    $rowText = "$($t.repo):$($t.id)"
    return (Write-PqQueueText -Path $Path -Log:$Log -BeforeRename $BeforeRename -Edit {
            param($lines)
            # The ticket's own active row, when the file has one, is what moves to the top: no second row appears.
            $inHold = $false
            for ($i = 0; $i -lt $lines.Count; $i++) {
                $p = Get-PqQueueLine $lines[$i]
                if ($p.type -eq 'heading') { $inHold = $false }
                elseif ($p.type -eq 'hold') { $inHold = $true }
                elseif (-not $inHold -and $p.type -eq 'row' -and $null -ne $p.id -and (Test-PqQueueMatch $p $t)) {
                    $rowText = $lines[$i].Trim()
                    $lines.RemoveAt($i)
                    break
                }
            }
            # TASK-FLOW 0.68 section 44 item F: the pinned row carries '# pin', which the dependency arrangement keeps first
            # and the sync keeps as an owner's comment.
            if ($rowText -notmatch '(?:^|\s)#\s*pin\b') { $rowText = "$rowText  # pin" }
            $best = -1; $bestValue = [long]::MaxValue
            for ($i = 0; $i -lt $lines.Count; $i++) {
                $p = Get-PqQueueLine $lines[$i]
                if ($p.type -eq 'heading' -and $p.packageText -cne '--' -and $p.package -lt $bestValue) { $best = $i; $bestValue = $p.package }
            }
            if ($best -ge 0) { $lines.Insert($best + 1, $rowText); return $true }
            $at = $lines.Count
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if ((Get-PqQueueLine $lines[$i]).type -ne 'skip') { $at = $i; break }
            }
            $lines.InsertRange($at, [string[]]@('1', $rowText, ''))
            return $true
        })
}

function Remove-PqPinMarker([string]$Line) {
    $cur = $Line
    $rx = [regex]::new('(?<lead>[ \t]+)#\s*pin\b(?<trail>[ \t]*)(?<rest>.*)$', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    while ($true) {
        $m = $rx.Match($cur)
        if (-not $m.Success) { break }
        $prefix = $cur.Substring(0, $m.Index).TrimEnd()
        $rest = $m.Groups['rest'].Value.TrimEnd()
        if (-not $rest) { $cur = $prefix }
        elseif ($rest.StartsWith('#', [StringComparison]::Ordinal)) { $cur = "$prefix  $rest" }
        else {
            $cleanRest = $rest -replace '^[-:;,\s]+', ''
            $cur = if ($cleanRest) { "$prefix  # $cleanRest" } else { $prefix }
        }
    }
    return $cur
}

function Remove-PqQueuePin {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Ticket, [string[]]$KnownRepos, [switch]$Log, [scriptblock]$BeforeRename)
    $t = ConvertTo-PqQueueTarget $Ticket
    if ($null -eq $t -or $null -eq $t.id) { return @{ ok = $false; changed = $false; error = 'TargetInvalid'; message = "'$Ticket' is not <repoKey>:<id>"; hash = $null } }
    if (-not (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { return @{ ok = $false; changed = $false; error = 'QueueFileMissing'; message = "no queue file at $Path; run 'pq queue -Init'"; hash = $null } }
    if (-not (Test-PqQueueKnown $t $KnownRepos $PSBoundParameters.ContainsKey('KnownRepos'))) { return @{ ok = $false; changed = $false; error = 'UnknownRepoKey'; message = "no repository '$($t.repo)' in the registry"; hash = $null } }
    return (Write-PqQueueText -Path $Path -Log:$Log -BeforeRename $BeforeRename -Edit {
            param($lines)
            $changed = $false
            for ($i = 0; $i -lt $lines.Count; $i++) {
                $p = Get-PqQueueLine $lines[$i]
                if ($p.type -eq 'row' -and $null -ne $p.id -and (Test-PqQueueMatch $p $t)) {
                    $updated = Remove-PqPinMarker $lines[$i]
                    if ($updated -cne $lines[$i]) {
                        $lines[$i] = $updated
                        $changed = $true
                    }
                }
            }
            return $changed
        })
}

function Move-PqQueueRow {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Ticket,
        [Parameter(Mandatory)][string]$Mode,
        [string]$Anchor,
        [string[]]$KnownRepos,
        [switch]$Log,
        [scriptblock]$BeforeRename
    )
    $t = ConvertTo-PqQueueTarget $Ticket
    if ($null -eq $t -or $null -eq $t.id) { return @{ ok = $false; changed = $false; error = 'TargetInvalid'; message = "'$Ticket' is not <repoKey>:<id>"; hash = $null } }
    if ($Mode -cnotin @('Up', 'Down', 'Top', 'Bottom', 'Before', 'After')) { return @{ ok = $false; changed = $false; error = 'ModeInvalid'; message = "unknown move mode '$Mode'; expected Up, Down, Top, Bottom, Before or After"; hash = $null } }
    $a = $null
    if ($Mode -cin @('Before', 'After')) {
        $a = ConvertTo-PqQueueTarget $Anchor
        if ($null -eq $a -or $null -eq $a.id) { return @{ ok = $false; changed = $false; error = 'AnchorInvalid'; message = "'$Anchor' is not <repoKey>:<id>"; hash = $null } }
    }
    if (-not (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { return @{ ok = $false; changed = $false; error = 'QueueFileMissing'; message = "no queue file at $Path; run 'pq queue -Init'"; hash = $null } }
    $knownGiven = $PSBoundParameters.ContainsKey('KnownRepos')
    if (-not (Test-PqQueueKnown $t $KnownRepos $knownGiven)) { return @{ ok = $false; changed = $false; error = 'UnknownRepoKey'; message = "no repository '$($t.repo)' in the registry"; hash = $null } }
    if ($null -ne $a -and -not (Test-PqQueueKnown $a $KnownRepos $knownGiven)) { return @{ ok = $false; changed = $false; error = 'UnknownRepoKey'; message = "no repository '$($a.repo)' in the registry"; hash = $null } }
    if ($null -ne $a -and $t.repo -ieq $a.repo -and $t.id -ceq $a.id) { return @{ ok = $false; changed = $false; error = 'AnchorInvalid'; message = "anchor '$($a.repo):$($a.id)' cannot be the same as target"; hash = $null } }
    $r = Write-PqQueueText -Path $Path -Log:$Log -BeforeRename $BeforeRename -Edit {
        param($lines)
        $inHold = $false
        $activeRows = [Collections.Generic.List[int]]::new()
        $activeTicketRows = [Collections.Generic.List[int]]::new()
        $targetActiveIdx = -1
        $targetHeldIdx = -1
        $anchorActiveIdx = -1
        $anchorHeldIdx = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $p = Get-PqQueueLine $lines[$i]
            if ($p.type -eq 'heading') { $inHold = $false; continue }
            if ($p.type -eq 'hold') { $inHold = $true; continue }
            if ($p.type -ne 'row') { continue }
            if (-not $inHold) {
                $activeRows.Add($i)
                if ($p.kind -ceq 'ticket') { $activeTicketRows.Add($i) }
            }
            if ($p.kind -ceq 'ticket' -and (Test-PqQueueMatch $p $t)) {
                if ($inHold) { if ($targetHeldIdx -lt 0) { $targetHeldIdx = $i } }
                else { if ($targetActiveIdx -lt 0) { $targetActiveIdx = $i } }
            }
            if ($null -ne $a -and $p.kind -ceq 'ticket' -and (Test-PqQueueMatch $p $a)) {
                if ($inHold) { if ($anchorHeldIdx -lt 0) { $anchorHeldIdx = $i } }
                else { if ($anchorActiveIdx -lt 0) { $anchorActiveIdx = $i } }
            }
        }
        if ($targetActiveIdx -lt 0) {
            if ($targetHeldIdx -ge 0) { return 'TargetHeld' }
            return 'TargetNotFound'
        }
        if ($null -ne $a -and $anchorActiveIdx -lt 0) {
            if ($anchorHeldIdx -ge 0) { return 'AnchorHeld' }
            return 'AnchorNotFound'
        }
        $refIdx = -1
        $placeBefore = $false
        switch ($Mode) {
            'Up' {
                $pos = $activeTicketRows.IndexOf($targetActiveIdx)
                if ($pos -le 0) { return $false }
                $refIdx = $activeTicketRows[$pos - 1]
                $placeBefore = $true
            }
            'Down' {
                $pos = $activeTicketRows.IndexOf($targetActiveIdx)
                if ($pos -lt 0 -or $pos -ge ($activeTicketRows.Count - 1)) { return $false }
                $refIdx = $activeTicketRows[$pos + 1]
                $placeBefore = $false
            }
            'Top' {
                if ($activeRows.Count -eq 0 -or $activeRows[0] -eq $targetActiveIdx) { return $false }
                $refIdx = $activeRows[0]
                $placeBefore = $true
            }
            'Bottom' {
                if ($activeRows.Count -eq 0 -or $activeRows[$activeRows.Count - 1] -eq $targetActiveIdx) { return $false }
                $refIdx = $activeRows[$activeRows.Count - 1]
                $placeBefore = $false
            }
            'Before' {
                $refIdx = $anchorActiveIdx
                $placeBefore = $true
            }
            'After' {
                $refIdx = $anchorActiveIdx
                $placeBefore = $false
            }
        }
        $refAfterRemove = if ($targetActiveIdx -lt $refIdx) { $refIdx - 1 } else { $refIdx }
        $insertAt = if ($placeBefore) { $refAfterRemove } else { $refAfterRemove + 1 }
        if ($insertAt -eq $targetActiveIdx) { return $false }
        $rowLine = $lines[$targetActiveIdx]
        $lines.RemoveAt($targetActiveIdx)
        $lines.Insert($insertAt, $rowLine)
        return $true
    }
    if (-not $r.ok -and -not $r.message) {
        $r.message = switch ($r.error) {
            'TargetNotFound' { "ticket '$($t.repo):$($t.id)' is not in the active queue" }
            'TargetHeld'     { "ticket '$($t.repo):$($t.id)' is under hold; release it before moving" }
            'AnchorNotFound' { "anchor '$($a.repo):$($a.id)' is not in the active queue" }
            'AnchorHeld'     { "anchor '$($a.repo):$($a.id)' is under hold" }
            default          { [string]$r.error }
        }
    }
    return $r
}

function Set-PqQueueHold {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Target, [string[]]$KnownRepos, [switch]$Log, [scriptblock]$BeforeRename)
    $t = ConvertTo-PqQueueTarget $Target
    if ($null -eq $t) { return @{ ok = $false; changed = $false; error = 'TargetInvalid'; message = "'$Target' is not <repoKey>, <repoKey>:* or <repoKey>:<id>"; hash = $null } }
    if (-not (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { return @{ ok = $false; changed = $false; error = 'QueueFileMissing'; message = "no queue file at $Path; run 'pq queue -Init'"; hash = $null } }
    if (-not (Test-PqQueueKnown $t $KnownRepos $PSBoundParameters.ContainsKey('KnownRepos'))) { return @{ ok = $false; changed = $false; error = 'UnknownRepoKey'; message = "no repository '$($t.repo)' in the registry"; hash = $null } }
    return (Write-PqQueueText -Path $Path -Log:$Log -BeforeRename $BeforeRename -Edit {
            param($lines)
            $inHold = $false; $holdAt = -1; $moveAt = -1
            for ($i = 0; $i -lt $lines.Count; $i++) {
                $p = Get-PqQueueLine $lines[$i]
                switch ($p.type) {
                    'heading' { $inHold = $false }
                    'hold' { $inHold = $true; if ($holdAt -lt 0) { $holdAt = $i } }
                    'row' {
                        if (Test-PqQueueMatch $p $t) {
                            if ($inHold) { return $false }
                            if ($moveAt -lt 0) { $moveAt = $i }
                        }
                    }
                }
            }
            $line = if ($moveAt -ge 0) { $lines[$moveAt] } else { $t.text }
            if ($moveAt -ge 0) {
                $lines.RemoveAt($moveAt)
                if ($holdAt -gt $moveAt) { $holdAt-- }
            }
            if ($holdAt -ge 0) { $lines.Insert($holdAt + 1, $line) }
            else {
                if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim().Length -gt 0) { $lines.Add('') }
                $lines.Add('hold')
                $lines.Add($line)
            }
            return $true
        })
}

function Remove-PqQueueHold {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Target, [switch]$Log, [scriptblock]$BeforeRename)
    $t = ConvertTo-PqQueueTarget $Target
    if ($null -eq $t) { return @{ ok = $false; changed = $false; error = 'TargetInvalid'; message = "'$Target' is not <repoKey>, <repoKey>:* or <repoKey>:<id>"; hash = $null } }
    return (Write-PqQueueText -Path $Path -Log:$Log -BeforeRename $BeforeRename -Edit {
            param($lines)
            $inHold = $false
            $holdAt = -1
            for ($i = 0; $i -lt $lines.Count; $i++) {
                $p = Get-PqQueueLine $lines[$i]
                switch ($p.type) {
                    'heading' { $inHold = $false; $holdAt = -1 }
                    'hold' { $inHold = $true; $holdAt = $i }
                    'row' {
                        if ($inHold -and (Test-PqQueueMatch $p $t)) {
                            $lines.RemoveAt($i)
                            if ($holdAt -ge 0) {
                                $hasContent = $false
                                $sectionEnd = $lines.Count
                                for ($j = $holdAt + 1; $j -lt $lines.Count; $j++) {
                                    $jp = Get-PqQueueLine $lines[$j]
                                    if ($jp.type -eq 'heading' -or $jp.type -eq 'hold') { $sectionEnd = $j; break }
                                    if ($lines[$j].Trim().Length -gt 0) { $hasContent = $true; break }
                                }
                                if (-not $hasContent) {
                                    $lines.RemoveAt($holdAt)
                                    if ($holdAt -eq $lines.Count -and $holdAt -gt 0 -and $lines[$holdAt - 1].Trim().Length -eq 0) {
                                        $lines.RemoveAt($holdAt - 1)
                                    }
                                }
                            }
                            return $true
                        }
                    }
                }
            }
            return 'NotHeld'
        })
}

function Sort-PqQueueByRank {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$ProjectOrder, [AllowEmptyCollection()][string[]]$NightPriority = @(), [switch]$Log, [scriptblock]$BeforeRename)
    $order = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
    foreach ($k in $ProjectOrder) { if (-not $order.ContainsKey($k)) { $order[$k] = $order.Count } }
    $nightSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $nightRepos = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($nk in @($NightPriority)) {
        $s = [string]$nk
        if ([string]::IsNullOrWhiteSpace($s)) { continue }
        $null = $nightSet.Add($s)
        $colon = $s.IndexOf(':')
        if ($colon -gt 0) { $null = $nightRepos.Add($s.Substring(0, $colon)) }
    }
    $script:PqArrangeMoved = 0
    $script:PqArrangeMovedTickets = 0
    $script:PqArrangeMovedProjects = 0
    $script:PqArrangeProjectRows = 0
    $r = Write-PqQueueText -Path $Path -Log:$Log -BeforeRename $BeforeRename -Edit {
        param($lines)
        # The active part: from the first heading or row to the hold heading (or the end).
        $start = -1; $end = $lines.Count
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $p = Get-PqQueueLine $lines[$i]
            if ($p.type -eq 'hold') { $end = $i; break }
            if ($start -lt 0 -and ($p.type -eq 'heading' -or $p.type -eq 'row')) { $start = $i }
        }
        if ($start -lt 0) { return $false }
        $rows = [Collections.Generic.List[object]]::new()
        $others = [Collections.Generic.List[string]]::new()
        $package = [long]-1
        $projectRows = 0
        for ($i = $start; $i -lt $end; $i++) {
            $p = Get-PqQueueLine $lines[$i]
            if ($p.type -eq 'heading') { $package = $p.package; continue }
            if ($p.type -eq 'row') {
                # An unknown key goes after every known one, unknown keys among themselves in the order they first appear.
                if (-not $order.ContainsKey($p.repo)) { $order[$p.repo] = $order.Count }
                $rank = $order[$p.repo]
                if ($p.kind -ceq 'head') { $projectRows++ }
                $key = if ($null -eq $p.id) { $p.repo } else { "$($p.repo):$($p.id)" }
                $nightFirst = if ($nightRepos.Contains($p.repo)) {
                    if ($p.kind -ceq 'ticket' -and $lines[$i] -match '(?:^|\s)#\s*pin\b') { -1 }
                    elseif ($p.kind -ceq 'ticket' -and $nightSet.Contains($key)) { 0 }
                    else { 1 }
                } else { 1 }
                $rows.Add([pscustomobject]@{ text = $lines[$i]; repo = $p.repo; kind = $p.kind; rank = $rank; nightFirst = $nightFirst; package = $package; pos = $rows.Count })
                continue
            }
            # A comment-only or unparsable line follows the rows; a blank line is written anew.
            if ($lines[$i].Trim().Length -gt 0) { $others.Add($lines[$i]) }
        }
        # The order of work (rule 63; TASK-FLOW 0.94 section 69 A): projects by rank, inside one any active red-night
        # ticket first among non-pinned rows, then the reader's order (package, then line).
        $sorted = @($rows | Sort-Object -Stable -Property rank, nightFirst, package, pos)
        $body = [Collections.Generic.List[string]]::new()
        $body.Add('1')
        $prev = $null
        $moved = 0
        $movedTickets = 0
        $movedProjects = 0
        for ($k = 0; $k -lt $sorted.Count; $k++) {
            if ($null -ne $prev -and $sorted[$k].repo -cne $prev) { $body.Add('') }
            $body.Add($sorted[$k].text)
            $prev = $sorted[$k].repo
            if ($sorted[$k].pos -ne $k) {
                $moved++
                if ($sorted[$k].kind -ceq 'head') { $movedProjects++ } else { $movedTickets++ }
            }
        }
        if ($others.Count -gt 0) { $body.Add(''); $body.AddRange($others) }
        if ($end -lt $lines.Count) { $body.Add('') }
        $script:PqArrangeProjectRows = $projectRows
        $old = $lines.GetRange($start, $end - $start)
        if (($old -join "`n") -ceq ($body -join "`n")) { return $false }
        $lines.RemoveRange($start, $end - $start)
        $lines.InsertRange($start, [string[]]$body.ToArray())
        $script:PqArrangeMoved = $moved
        $script:PqArrangeMovedTickets = $movedTickets
        $script:PqArrangeMovedProjects = $movedProjects
        return $true
    }
    $r.moved = $script:PqArrangeMoved
    $r.movedTickets = $script:PqArrangeMovedTickets
    $r.movedProjects = $script:PqArrangeMovedProjects
    $r.projectRows = $script:PqArrangeProjectRows
    return $r
}

function Initialize-PqQueueFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Registry, [switch]$Log)
    if ((Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { return @{ ok = $true; changed = $false; status = 'exists'; hash = (Get-PqQueueHash (Read-PqQueueBytes $Path)) } }
    $i = 0
    $repos = @(foreach ($r in @($Registry.repos)) {
            $rank = if ($null -ne $r.PSObject.Properties['rank'] -and $null -ne $r.rank) { [long]$r.rank } else { 100 }
            $role = if ($null -ne $r.PSObject.Properties['role'] -and $r.role) { [string]$r.role } else { 'unknown' }
            [pscustomobject]@{ key = [string]$r.key; rank = $rank; index = $i; role = $role }
            $i++
        })
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('# PORTFOLIO_QUEUE.md - the owner orders the work here.')
    $lines.Add('# The order of the projects is their rank in the registry (pq rank); the order of the lines is the order of work inside a project.')
    $lines.Add("# Written once by 'pq queue -Init'. Edit it by hand; the sync adds new tickets to their project, pq arrange (and pq queue) lines it up in the order of work.")
    $lines.Add("# A project name under 'hold' pauses all of its tickets; individual ticket lines stay above as saved order.")
    $lines.Add('')
    $lines.Add('1')
    foreach ($r in @($repos | Sort-Object -Stable -Property rank, index)) { $lines.Add("$($r.key)  # role: $($r.role)") }
    $text = [string]::Join("`n", $lines) + "`n"
    $body = [Text.UTF8Encoding]::new($false).GetBytes($text)
    $dir = Split-Path -Parent $Path
    if (-not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) { New-SzaFileDoDirectory -Path $dir -Permanent }
    $temp = Join-Path $dir ('.' + (Split-Path -Leaf $Path) + '.' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp')
    try {
        $null = New-SzaFileDoTextFile -Path $temp -Content $text
        # A move without -Replace: a file that appeared meanwhile is never replaced.
        Move-SzaFileDoItem -Source $temp -Destination $Path
    }
    catch {
        if ((Test-SzaFileDoPath -Path $temp -PathType Leaf -DotNet)) { try { Remove-SzaFileDoItem -Path $temp -Permanent -NoUndo -IgnoreErrors } catch { } }
        if ((Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { return @{ ok = $true; changed = $false; status = 'exists'; hash = (Get-PqQueueHash (Read-PqQueueBytes $Path)) } }
        return @{ ok = $false; changed = $false; status = 'failed'; error = 'QueueWriteFailed'; message = $_.Exception.Message; hash = $null }
    }
    $hash = Get-PqQueueHash $body
    if ($Log) {
        if ($null -eq $script:PqDefaultLog) { $null = Open-PqLog -Writer cli }
        $null = Write-PqEvent -Ev 'queue.edited' -D ([ordered]@{ hash = $hash; rows = $repos.Count; hold = 0 })
    }
    return @{ ok = $true; changed = $true; status = 'written'; hash = $hash }
}

# ---- the repositories' own ticket queues, and the sync from them ----

# The shipped profile defaults (paths.releaseQueue and every other key), read from the harness profile in an isolated
# module (that script caches one project root, so it is never dot-sourced here) and kept for the life of the process.
function Get-PqProfileDefaults {
    if ($null -eq $script:PqProfileDefaults) {
        $existing = Get-Variable -Name SzaProfileDefaults -ErrorAction Ignore
        if ($null -ne $existing -and $null -ne $existing.Value) {
            $script:PqProfileDefaults = $existing.Value
        } else {
            $script:PqProfileDefaults = New-Module -ArgumentList (Join-Path $PSScriptRoot '..\..\_profile.ps1') -ReturnResult -ScriptBlock {
                param($ProfileScript)
                . $ProfileScript
                $script:SzaProfileDefaults
            }
        }
    }
    return $script:PqProfileDefaults
}

function Get-PqDefaultReleaseQueue { return [string](Get-PqProfileDefaults).paths['releaseQueue'] }

# A repository's .sza-profile.json, parsed, or $null when it has none or it cannot be read. TASK-FLOW 0.104 section 79:
# a repository without one whose registry record carries a `prefix` answers with that id grammar and the default paths.
function Read-PqRepoProfile([string]$RepoPath) {
    $file = Join-Path $RepoPath '.sza-profile.json'
    if (-not [IO.File]::Exists($file)) { return (Get-PqRowProfile $RepoPath) } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    try { return (ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $file) -DateKind String) } catch { return $null }
}

function Get-PqRowProfile([string]$RepoPath) {
    $registry = Get-PqPath -Kind registry
    if (-not [IO.File]::Exists($registry)) { return $null } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    try {
        $text = [IO.File]::ReadAllText($registry) # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
        if ($text -notmatch '"prefix"\s*:') { return $null }
        $want = $RepoPath.Replace('/', '\').TrimEnd('\')
        foreach ($r in @((ConvertFrom-Json -InputObject $text -AsHashtable)['repos'])) {
            if ([string]$r['prefix'] -cmatch '^[A-Z][A-Z0-9]{5}$' -and ([string]$r['path']).Replace('/', '\').TrimEnd('\') -ieq $want) {
                return [pscustomobject]@{ grammar = [pscustomobject]@{ ticketIdPattern = '^' + $r['prefix'] + '-\d{4}$' } }
            }
        }
    } catch { return $null }
    return $null
}

# One profile key with the harness default behind it ('paths', 'journal'), the way the harness itself reads it.
function Get-PqRepoProfileValue([string]$RepoPath, [string]$Section, [string]$Key, $Profile = (Read-PqRepoProfile $RepoPath)) {
    if ($null -ne $Profile) {
        $s = $Profile.PSObject.Properties[$Section]
        if ($null -ne $s -and $null -ne $s.Value) {
            $v = $s.Value.PSObject.Properties[$Key]
            if ($null -ne $v -and $null -ne $v.Value -and [string]$v.Value -ne '') { return $v.Value }
        }
    }
    return (Get-PqProfileDefaults)[$Section][$Key]
}

function Get-PqRepoProfilePath([string]$RepoPath, [string]$Key, $Profile = (Read-PqRepoProfile $RepoPath)) {
    $rel = [string](Get-PqRepoProfileValue -RepoPath $RepoPath -Section 'paths' -Key $Key -Profile $Profile)
    $full = if ([IO.Path]::IsPathFullyQualified($rel)) { $rel } else { Join-Path $RepoPath $rel }
    return [IO.Path]::GetFullPath($full)
}

function Get-PqTicketQueuePath($Repo) {
    $repoPath = [string]$Repo.path
    if ($null -ne $Repo.PSObject.Properties['releaseQueue'] -and $Repo.releaseQueue) {
        $p = [string]$Repo.releaseQueue
        $full = if ([IO.Path]::IsPathFullyQualified($p)) { $p } else { Join-Path $repoPath $p }
        if ([IO.File]::Exists($full)) { return [IO.Path]::GetFullPath($full) } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    }
    $prof = Read-PqRepoProfile $repoPath
    if ($null -ne $prof) {
        $queue = Get-PqRepoProfilePath -RepoPath $repoPath -Key 'releaseQueue' -Profile $prof
        if ([IO.File]::Exists($queue)) { return $queue } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
        # A repository with a ledger and no harness queue file at the profile's path is read from its ledger: the
        # owner's own tables beside it (a RELEASE_QUEUE.md of another shape) are not the ticket list.
        $journal = Get-PqRepoProfilePath -RepoPath $repoPath -Key 'journal' -Profile $prof
        if ([IO.File]::Exists($journal)) { return $journal } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    }
    # No other file name is guessed: a repository that keeps its queue under another name says so in its profile
    # (paths.releaseQueue), so pq and the repository's own tools read the same file.
    $rel = Get-PqDefaultReleaseQueue
    return [IO.Path]::GetFullPath((Join-Path $repoPath $rel))
}

# The id alternation a queue row's id is matched against: the shipped S####, T#### and XX-#### shapes plus, for a
# repository path given, its grammar.ticketIdPattern (the core between the anchors; the harness default '^S\d{4}$'
# behind it, already one of the shipped shapes). A project whose ledger ids are L#### (fms-lite) is read from its plan
# tool's RELEASE_QUEUE.md this way; an id matching none of the alternatives is still an unsupported shape.
function Get-PqTicketIdShapes([string]$RepoPath) {
    $alt = [string]$script:PqTicketIdShapes
    if ($RepoPath) {
        $core = ([string](Get-PqRepoProfileValue -RepoPath $RepoPath -Section 'grammar' -Key 'ticketIdPattern')).TrimStart('^').TrimEnd('$')
        if ($core) { $alt = "$alt|$core" }
    }
    return $alt
}

function Read-PqTicketQueueRows {
    param([Parameter(Mandatory)][string]$Path, [string]$RepoPath)
    if (-not [IO.File]::Exists($Path)) { return $null } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call

    if ($Path.EndsWith('.jsonl', [StringComparison]::OrdinalIgnoreCase)) {
        $out = [Collections.Generic.List[object]]::new()
        $closed = $script:PqQueueLeftStatuses
        try {
            $split = Split-PqQueueText (Read-PqQueueBytes $Path)
            foreach ($line in $split.lines) {
                $t = $line.Trim()
                if (-not $t) { continue }
                try {
                    $obj = ConvertFrom-Json -InputObject $t -DateKind String
                    $id = [string]$obj.id
                    $status = [string]$obj.status
                    if ($status -in $closed) { continue }
                    $token = if ($null -ne $obj.file -and $obj.file) {
                        [IO.Path]::GetFileNameWithoutExtension([string]$obj.file)
                    } elseif ($null -ne $obj.name -and $obj.name) {
                        $slug = ([string]$obj.name).ToLowerInvariant() -replace '[^a-z0-9]+', '-' -replace '^-+|-+$', ''
                        "${id}_$slug"
                    } else { $id }
                    $token = $token -replace '\s+', '_'
                    $updated = if ($null -ne $obj.updated -and $obj.updated) { [string]$obj.updated } else { '' }
                    $tail = if ($updated) { "$updated  $status" } else { $status }
                    $out.Add([ordered]@{ id = $id; token = $token; tail = $tail; unscheduled = $false })
                } catch { }
            }
            return , $out.ToArray()
        } catch { return $null }
    }

    try { $split = Split-PqQueueText (Read-PqQueueBytes $Path) } catch { return $null }
    $out = [Collections.Generic.List[object]]::new()
    $unscheduled = $false
    $hasCurrent = $false
    $hasSection = $false
    $hasUnsupported = $false
    $idShapes = Get-PqTicketIdShapes $RepoPath
    $rowPattern = '^(?<token>(?<id>(?:' + $idShapes + '))(?:_\S*)?)(?:\s+(?<tail>.*))?$'

    foreach ($line in $split.lines) {
        $t = $line.Trim()
        if ($t -cmatch '^current-next-release:\s*\d+') { $hasCurrent = $true; continue }
        if ($t -ceq '--') { $unscheduled = $true; $hasSection = $true; continue }
        if ($t -cmatch '^\d+$') { $unscheduled = $false; $hasSection = $true; continue }
        if (-not $hasSection) { continue }
        $m = [regex]::Match($t, $rowPattern)
        if (-not $m.Success) {
            if ($t -cmatch '^\S+\s+\d{2}-\d{2}-\d{2}\s+\d{2}:\d{2}\s+') {
                $hasUnsupported = $true
                break
            }
            continue
        }
        $out.Add([ordered]@{ id = $m.Groups['id'].Value; token = $m.Groups['token'].Value; tail = $m.Groups['tail'].Value.Trim(); unscheduled = $unscheduled })
    }

    if ($hasUnsupported) { return $null }
    if ($out.Count -gt 0 -or ($hasCurrent -and $hasSection)) {
        return , $out.ToArray()
    }

    $closedStatuses = @($script:PqQueueLeftStatuses) + 'Done'
    $dir = Split-Path -Parent $Path
    $parentDir = Split-Path -Parent $dir
    $seenIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $inImplemented = $false

    foreach ($line in $split.lines) {
        $t = $line.Trim()
        if (-not $t) { continue }
        if ($t -ceq '--' -or $t -match '(?i)^##\s*(not scheduled|no package|separate backlog)') { $unscheduled = $true; continue }
        if ($t -match '(?i)^##\s*implemented') { $inImplemented = $true; continue }
        if ($t -match '(?i)^##\s*(release\s*\d+|\d+|[A-Z]\.)') { $unscheduled = $false; $inImplemented = $false; continue }
        if ($inImplemented) { continue }

        if ($t -match '^(?<num>\d+)\s+(?<tok>\d+_\S+)\s+(?<date>\d{4}-\d{2}-\d{2})\s+(?<rest>.*)$') {
            $id = $Matches['num']
            $token = $Matches['tok']
            $rest = $Matches['rest'].Trim()
            $status = ''
            if ($rest -match '^(?<st>[A-Za-z]+(?:\s+[A-Za-z]+)?)') { $status = $Matches['st'] }
            if ($status -in $closedStatuses) { continue }
            if ($seenIds.Add($id)) {
                $tail = "$($Matches['date'])  $rest"
                $out.Add([ordered]@{ id = $id; token = $token; tail = $tail; unscheduled = $unscheduled })
            }
            continue
        }

        if ($t.StartsWith('|') -and $t.EndsWith('|') -and $t -notmatch '^\|\s*[-:\s|]+\s*$' -and $t -notmatch '(?i)\|\s*(order|ticket|id|#)\s*\|') {
            $mLink = [regex]::Match($t, '\[(?<label>[^\]]+)\]\((?<link>[^)]+)\)')
            $id = $null
            $token = $null
            $link = $null

            if ($mLink.Success) {
                $link = $mLink.Groups['link'].Value
                if ($link -match '(?i)(done|archive)/') { continue }
                $token = [IO.Path]::GetFileNameWithoutExtension($link)
                $mId = [regex]::Match($token, "^(?<id>(?:$idShapes|\d{2,}))")
                if ($mId.Success) { $id = $mId.Groups['id'].Value }
                else { $id = $mLink.Groups['label'].Value.Trim() }
            } else {
                $mId = [regex]::Match($t, "\b(?<id>(?:$idShapes))\b")
                if ($mId.Success) {
                    $id = $mId.Groups['id'].Value
                    $token = $id
                }
            }

            if (-not $id) { continue }

            $status = ''
            if ($t -match '\b(?<st>Draft|Approved|Tactical|In Progress|Partial|Broken|BlockByOtherTask|BlockNeedUserTest|BlockQuestions|BlockExternal|Settled|Implemented|Verified|Archived|Closed|Done)\b') {
                $status = $Matches['st']
            }

            $specPath = $null
            if ($link) {
                $cand = Join-Path $dir $link
                if ([IO.File]::Exists($cand)) { $specPath = $cand } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
            }
            if (-not $specPath) {
                $candFiles = @(Get-SzaFileDoChildFiles -Path $dir -Filter "$id*.md")
                if ($candFiles.Count -gt 0) {
                    $specPath = $candFiles[0].FullName
                    $token = [IO.Path]::GetFileNameWithoutExtension($candFiles[0].Name)
                }
            }

            if ($specPath) {
                $firstLines = @(Get-SzaFileDoTextLines -Path $specPath -Head 20)
                foreach ($fl in $firstLines) {
                    if ($fl -match '(?i)\*\*status:\*\*\s*(?<fs>[^\r\n]+)') {
                        $fStatus = $Matches['fs'].Trim()
                        if ($fStatus -match '^(?<w>[A-Za-z]+)') { $status = $Matches['w'] }
                        break
                    }
                }
            }

            if ($status -in $closedStatuses) { continue }
            $token = $token -replace '\s+', '_'
            if ($seenIds.Add($id)) {
                $mtime = if ($specPath) { (Get-SzaFileDoLastWriteTimeUtc -Path $specPath).ToLocalTime().ToString('yy-MM-dd HH:mm') } else { '' }
                $tail = if ($mtime -and $status) { "$mtime  $status" } elseif ($status) { $status } else { 'Draft' }
                $out.Add([ordered]@{ id = $id; token = $token; tail = $tail; unscheduled = $unscheduled })
            }
            continue
        }

        if ($t -match '^-\s+\[(?<title>[^\]]+)\]\((?<link>[^)]+)\)') {
            $link = $Matches['link']
            $title = $Matches['title']
            if ($link -match '(?i)(done|archive)/') { continue }

            $specPath = Join-Path $dir $link
            if (-not [IO.File]::Exists($specPath)) { # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
                $specPath = Join-Path $parentDir $link
            }
            if (-not [IO.File]::Exists($specPath)) { continue } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call

            $token = [IO.Path]::GetFileNameWithoutExtension($link)
            $id = if ($token -match "^(?<id>(?:$idShapes|\d{2,}))") { $Matches['id'] } else { $token }

            $status = 'Draft'
            $firstLines = @(Get-SzaFileDoTextLines -Path $specPath -Head 20)
            foreach ($fl in $firstLines) {
                if ($fl -match '(?i)\*\*status:\*\*\s*(?<fs>[^\r\n]+)') {
                    $fStatus = $Matches['fs'].Trim()
                    if ($fStatus -match '^(?<w>[A-Za-z]+)') { $status = $Matches['w'] }
                    break
                }
            }

            if ($status -in $closedStatuses) { continue }
            $token = $token -replace '\s+', '_'
            if ($seenIds.Add($id)) {
                $mtime = (Get-SzaFileDoLastWriteTimeUtc -Path $specPath).ToLocalTime().ToString('yy-MM-dd HH:mm')
                $tail = "$mtime  $status"
                $out.Add([ordered]@{ id = $id; token = $token; tail = $tail; unscheduled = $unscheduled })
            }
            continue
        }
    }

    $specDirs = @($dir)
    if ((Split-Path -Leaf $dir) -in @('docs', 'DEV')) {
        $candPlan = Join-Path (Split-Path -Parent $dir) 'PLAN'
        if ([IO.Directory]::Exists($candPlan)) { $specDirs += $candPlan } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    }
    foreach ($sd in $specDirs) {
        $candFiles = @(Get-SzaFileDoChildFiles -Path $sd -Filter '*.md' | Where-Object {
            $_.Name -notmatch '(?i)^(README|INDEX|TICKET_TEMPLATE|release[-_]queue)\.md$' -and
            $_.FullName -notmatch '[\\/](done|archive)[\\/]'
        })
        Add-SzaFileDoTextCache -Path @($candFiles | ForEach-Object { $_.FullName })
        foreach ($cf in $candFiles) {
            $fn = [IO.Path]::GetFileNameWithoutExtension($cf.Name)
            $mId = [regex]::Match($fn, "^(?<id>(?:$idShapes|\d+))(?:[_-]|\b)")
            $cid = if ($mId.Success) { $mId.Groups['id'].Value } else { $fn }
            if ($seenIds.Contains($cid)) { continue }

            $cStatus = 'Draft'
            $firstLines = @(Get-SzaFileDoTextLines -Path $cf.FullName -Head 20)
            $foundStatus = $false
            foreach ($fl in $firstLines) {
                if ($fl -match '(?i)\*\*status:\*\*\s*(?<fs>[^\r\n]+)') {
                    $foundStatus = $true
                    $fStatus = $Matches['fs'].Trim()
                    if ($fStatus -match '^(?<w>[A-Za-z]+)') { $cStatus = $Matches['w'] }
                    break
                }
            }
            if ($foundStatus -or $mId.Success) {
                if ($cStatus -notin $closedStatuses) {
                    if ($seenIds.Add($cid)) {
                        $mtime = $cf.LastWriteTime.ToString('yy-MM-dd HH:mm')
                        $ctok = $fn -replace '\s+', '_'
                        $out.Add([ordered]@{ id = $cid; token = $ctok; tail = "$mtime  $cStatus"; unscheduled = $false })
                    }
                }
            }
        }
    }

    if ($out.Count -eq 0 -and -not ($hasCurrent -and $hasSection)) { return $null }
    return , $out.ToArray()
}

# Ticket files with no ledger row, registered through the repository's own insert tool (TASK-FLOW rule 65): a file
# whose name is '<id>_<slug>.md' in the specs directory, whose id matches the profile's grammar and is in neither
# journal nor the burned list. The status is the header's '**Status:**' value when it opens with a word of the
# vocabulary, else Draft. Only a repository with a profile and a ledger is read; one without is never given a ledger
# here. A file the tool refused is not offered again by this process until it changes. @{ repo; id; file; status;
# ok; err } per file tried.
$script:PqRegisterRefused = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

function Register-PqTicketFiles {
    param([Parameter(Mandatory)]$Repo, [string]$HarnessRoot, [switch]$List)
    $out = [Collections.Generic.List[object]]::new()
    $repoPath = [string]$Repo.path
    $prof = Read-PqRepoProfile $repoPath
    if ($null -eq $prof) { return $out.ToArray() }
    $journal = Get-PqRepoProfilePath -RepoPath $repoPath -Key 'journal' -Profile $prof
    if (-not [IO.File]::Exists($journal)) { return $out.ToArray() } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    $specsRel = ([string](Get-PqRepoProfileValue -RepoPath $repoPath -Section 'paths' -Key 'specsDir' -Profile $prof)).Replace('\', '/').TrimEnd('/')
    $specsDir = Get-PqRepoProfilePath -RepoPath $repoPath -Key 'specsDir' -Profile $prof
    if (-not [IO.Directory]::Exists($specsDir)) { return $out.ToArray() } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    $idCore = ([string](Get-PqRepoProfileValue -RepoPath $repoPath -Section 'grammar' -Key 'ticketIdPattern' -Profile $prof)).TrimStart('^').TrimEnd('$')
    $vocab = @(Get-PqRepoProfileValue -RepoPath $repoPath -Section 'grammar' -Key 'statusVocabulary' -Profile $prof) | Sort-Object { $_.Length } -Descending

    $known = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $ledgers = @(foreach ($k in 'journal', 'journalArchive', 'burnedIds') {
            $f = Get-PqRepoProfilePath -RepoPath $repoPath -Key $k -Profile $prof
            if ([IO.File]::Exists($f)) { $f } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
        })
    Add-SzaFileDoTextCache -Path $ledgers
    foreach ($f in $ledgers) {
        foreach ($m in [regex]::Matches((Get-SzaFileDoText -Path $f), '"id"\s*:\s*"(?<id>[^"]+)"')) { $null = $known.Add($m.Groups['id'].Value) }
    }
    $rx = [regex]::new("^(?<id>$idCore)_(?<slug>.+)\.md$")
    foreach ($fi in [IO.DirectoryInfo]::new($specsDir).GetFiles('*.md')) {
        $m = $rx.Match($fi.Name)
        if (-not $m.Success) { continue }
        $id = $m.Groups['id'].Value
        $slug = $m.Groups['slug'].Value
        if ($known.Contains($id) -or $slug.StartsWith('spec_', [StringComparison]::OrdinalIgnoreCase)) { continue }
        $refusedKey = "$($fi.FullName)|$($fi.LastWriteTimeUtc.Ticks)"
        if ($script:PqRegisterRefused.Contains($refusedKey)) { continue }
        $status = 'Draft'
        foreach ($line in @(Get-SzaFileDoTextLines -Path $fi.FullName -Head 40)) {
            $sm = [regex]::Match($line, '^\*\*Status:\*\*\s*(?<v>.*)$')
            if (-not $sm.Success) { continue }
            $v = $sm.Groups['v'].Value
            foreach ($w in $vocab) { if ($v -ceq $w -or $v.StartsWith("$w ", [StringComparison]::Ordinal)) { $status = $w; break } }
            break
        }
        $name = ($slug.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
        $rel = "$specsRel/$($fi.Name)"
        if ($List) { $out.Add([ordered]@{ repo = [string]$Repo.key; id = $id; file = $rel; status = $status; ok = $null }); continue }
        $r = $null
        $err = $null
        try {
            $r = Invoke-PqRepoChild -RepoPath $repoPath -Script (Join-Path (Get-PqHarnessRoot $HarnessRoot) 'spec_catalog\insert.ps1') `
                -Arguments @('-Id', $id, '-File', $rel, '-Name', $name, '-Status', $status) -TimeoutSeconds 120 -ExtraEnv @{ SZA_PQ_IN_SYNC = '1' }
        }
        catch { $err = $_.Exception.Message }
        $ok = ($null -ne $r -and -not $r.timedOut -and $r.code -eq 0)
        if (-not $ok) {
            if (-not $err -and $null -ne $r) { $err = (([string]$r.stdout).Trim() + ' ' + ([string]$r.stderr).Trim()).Trim() }
            $null = $script:PqRegisterRefused.Add($refusedKey)
        }
        else { $null = $known.Add($id) }
        $row = [ordered]@{ repo = [string]$Repo.key; id = $id; file = $rel; status = $status; ok = $ok }
        if (-not $ok) { $row.err = ConvertTo-PqCut ([string]$err) 300 }
        $out.Add($row)
    }
    return $out.ToArray()
}

# Ledger rows whose ticket file was moved by hand between the specs and the archive directory (TASK-FLOW rule 68): a
# row of the active journal whose 'file' does not exist gets the one file of the same name found at the top level of
# the other directory, through the repository's own update tool (-File changes 'file' and 'updated', nothing else).
# No candidate or two: the row is left for a person. A row the tool refused is not offered again by this process
# until the journal changes. @{ repo; id; from; to; ok; err } per row tried; -List only names them.
$script:PqRelinkRefused = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

function Repair-PqTicketFileRefs {
    param([Parameter(Mandatory)]$Repo, [string]$HarnessRoot, [switch]$List)
    $out = [Collections.Generic.List[object]]::new()
    $repoPath = [string]$Repo.path
    $prof = Read-PqRepoProfile $repoPath
    if ($null -eq $prof) { return $out.ToArray() }
    $journal = Get-PqRepoProfilePath -RepoPath $repoPath -Key 'journal' -Profile $prof
    if (-not (Test-SzaFileDoPath -Path $journal -PathType Leaf -DotNet)) { return $out.ToArray() }
    $dirs = @(foreach ($k in 'specsDir', 'specArchiveDir') {
            $v = [string](Get-PqRepoProfileValue -RepoPath $repoPath -Section 'paths' -Key $k -Profile $prof)
            if ($v) { $v.Replace('\', '/').TrimEnd('/') }
        }) | Select-Object -Unique
    if (@($dirs).Count -lt 2) { return $out.ToArray() }
    $journalStamp = (Get-SzaFileDoLastWriteTimeUtc -Path $journal).Ticks
    foreach ($line in @(Get-SzaFileDoTextLines -Path $journal)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $rec = ConvertFrom-Json -InputObject $line -DateKind String } catch { continue }
        $id = [string]$rec.id
        $from = ([string]$rec.file).Replace('\', '/')
        if (-not $id -or -not $from -or [IO.Path]::IsPathFullyQualified($from)) { continue }
        if ([IO.File]::Exists((Join-Path $repoPath $from))) { continue } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
        $leaf = [IO.Path]::GetFileName($from)
        $found = @(foreach ($d in $dirs) {
                $c = "$d/$leaf"
                if ($c -cne $from -and [IO.File]::Exists((Join-Path $repoPath $c))) { $c } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
            })
        if ($found.Count -ne 1) { continue }
        $to = $found[0]
        $refusedKey = "$journal|$id|$to|$journalStamp"
        if ($script:PqRelinkRefused.Contains($refusedKey)) { continue }
        if ($List) { $out.Add([ordered]@{ repo = [string]$Repo.key; id = $id; from = $from; to = $to; ok = $null }); continue }
        $r = $null
        $err = $null
        try {
            $r = Invoke-PqRepoChild -RepoPath $repoPath -Script (Join-Path (Get-PqHarnessRoot $HarnessRoot) 'spec_catalog\update.ps1') `
                -Arguments @('-Id', $id, '-File', $to) -TimeoutSeconds 120 -ExtraEnv @{ SZA_PQ_IN_SYNC = '1'; SZA_AGENT_RUNTIME = 'pq-robot' }
        }
        catch { $err = $_.Exception.Message }
        $ok = ($null -ne $r -and -not $r.timedOut -and $r.code -eq 0)
        if (-not $ok) {
            if (-not $err -and $null -ne $r) { $err = (([string]$r.stdout).Trim() + ' ' + ([string]$r.stderr).Trim()).Trim() }
            $null = $script:PqRelinkRefused.Add($refusedKey)
        }
        $row = [ordered]@{ repo = [string]$Repo.key; id = $id; from = $from; to = $to; ok = $ok }
        if (-not $ok) { $row.err = ConvertTo-PqCut ([string]$err) 300 }
        $out.Add($row)
    }
    return $out.ToArray()
}

function Add-PqQueueRowAgentLanes {
    param($Rows, [string]$RepoPath)
    if ($null -eq $Rows -or @($Rows).Count -eq 0 -or [string]::IsNullOrWhiteSpace($RepoPath)) { return $Rows }
    $specsDir = $null
    try { $specsDir = Get-PqRepoProfilePath -RepoPath $RepoPath -Key 'specsDir' } catch { $specsDir = $null }
    if ([string]::IsNullOrWhiteSpace($specsDir) -or -not [IO.Directory]::Exists($specsDir)) { return $Rows } # native-guard: queue sync spec lookup
    if (-not (Test-Path -LiteralPath 'Function:\Get-SzaAgentLane')) {
        $cg = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'spec_catalog\lib\complexity-grade.ps1'
        if ([IO.File]::Exists($cg)) { . $cg } # native-guard: lazy-load guard
    }
    if (-not (Test-Path -LiteralPath 'Function:\Get-SzaAgentLane')) { return $Rows }
    $specByIdx = @{}
    $toCache = [Collections.Generic.List[string]]::new()
    $arr = @($Rows)
    for ($i = 0; $i -lt $arr.Count; $i++) {
        $row = $arr[$i]
        if ($null -eq $row) { continue }
        $tok = [string](Get-PqValue $row 'token' '')
        if (-not $tok) { continue }
        $sp = Join-Path $specsDir "$tok.md"
        if ([IO.File]::Exists($sp)) { # native-guard: queue sync spec lookup
            $specByIdx[$i] = $sp
            $toCache.Add($sp)
        }
    }
    if ($toCache.Count -gt 0 -and (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache')) {
        try { Add-SzaFileDoTextCache -Path ([string[]]$toCache.ToArray()) } catch { }
    }
    foreach ($kv in $specByIdx.GetEnumerator()) {
        $row = $arr[[int]$kv.Key]
        $sp = [string]$kv.Value
        try {
            $lines = if (Test-Path -LiteralPath 'Function:\Get-SzaFileDoTextLines') {
                @(Get-SzaFileDoTextLines -Path $sp -Head 40)
            } else {
                @([System.Linq.Enumerable]::Take([IO.File]::ReadLines($sp), 40))
            }
            $lanes = [string[]]@(Get-SzaAgentLane -Lines $lines)
            if (@($lanes).Count -gt 0) {
                $tag = "[agent:$($lanes -join ',')]"
                $curTail = [string](Get-PqValue $row 'tail' '')
                if ($curTail -cnotmatch '\[agent:[^\]]+\]') {
                    $row['tail'] = if ($curTail) { "$curTail  $tag" } else { $tag }
                }
            }
        } catch { }
    }
    return , $arr
}

function Get-PqQueueSources($Registry) {
    $sources = [ordered]@{}
    foreach ($r in @($Registry.repos)) {
        $rows = Read-PqTicketQueueRows -Path (Get-PqTicketQueuePath $r) -RepoPath ([string]$r.path)
        if ($null -ne $rows) { $rows = Add-PqQueueRowAgentLanes -Rows $rows -RepoPath ([string]$r.path) }
        $sources[[string]$r.key] = $rows
    }
    return $sources
}

function Get-PqSyncNightPriority {
    try {
        if (-not (Test-SzaFunction Get-PqNightPriorityTickets)) {
            $nightLib = Join-Path $PSScriptRoot 'night.ps1'
            if ([IO.File]::Exists($nightLib)) { . $nightLib } # native-guard: lazy-load guard
        }
        if (Test-SzaFunction Get-PqNightPriorityTickets) {
            return (Get-PqNightPriorityTickets)
        }
    } catch { }
    return @{ byRepo = @{}; keys = [string[]]@(); keySet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal) }
}

function Invoke-PqSyncRankArrange([string]$Path, $Registry, [string[]]$NightPriority = $null, [switch]$Log) {
    try {
        $i = 0
        $projectOrder = [string[]]@(@(foreach ($rr in @($Registry.repos)) {
            [pscustomobject]@{ key = [string](Get-PqValue $rr 'key' ''); rank = [long](Get-PqValue $rr 'rank' 100); index = $i }
            $i++
        }) | Sort-Object -Stable -Property rank, index | ForEach-Object { $_.key } | Where-Object { $_ })
        $np = if ($null -ne $NightPriority) { $NightPriority } else { (Get-PqSyncNightPriority).keys }
        return (Sort-PqQueueByRank -Path $Path -ProjectOrder $projectOrder -NightPriority $np -Log:$Log)
    }
    catch { return @{ ok = $false; changed = $false; moved = 0; error = 'ArrangeFailed'; message = $_.Exception.Message; hash = $null } }
}

# TASK-FLOW 0.68 section 44 item D: under queueOrder list, a sync that adds a row arranges the file by dependency. A process
# that has not loaded the arrangement (a capture, a status write) loads it here, in this call's scope only. Never throws:
# @{ ok; changed; moved; error; message } as Invoke-PqDependencyArrange returns it, or ArrangeFailed.
function Invoke-PqSyncArrange([string]$Path, $Registry, [switch]$Log) {
    try {
        if (-not (Test-SzaFunction Get-PqRepoTicketIdFragment)) {
            . (Join-Path $PSScriptRoot 'inbox.ps1')
        }
        if (-not (Test-SzaFunction Invoke-PqDependencyArrange)) {
            foreach ($f in 'xrepo', 'queue-order') { . (Join-Path $PSScriptRoot "$f.ps1") }
        }
        return (Invoke-PqDependencyArrange -Path $Path -Registry $Registry -Log:$Log)
    }
    catch { return @{ ok = $false; changed = $false; moved = 0; error = 'ArrangeFailed'; message = $_.Exception.Message; hash = $null } }
}

# Serialize source reads and projection writes across catalog writers and portfolio workers. Otherwise a
# worker could read an old local queue, wait for a newer status to be published, then overwrite it.
function Sync-PqRegisteredQueues {
    param([string]$Path, $Registry, [string]$Key, [string[]]$Keys, [switch]$Log, [switch]$Fast, [switch]$SkipArrange)
    # File -> ledger first (rule 65), outside the lock: a ticket registered now is in this sync's sources. Every
    # registration is recorded, logged or not, because it writes a repository's ledger.
    # -Fast with -Key or -Keys skips rule 65/68 discovery (used by catalog mutator projection and dirty-spool flush).
    $targetKeys = [Collections.Generic.List[string]]::new()
    $targetSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if (-not [string]::IsNullOrWhiteSpace($Key) -and $targetSet.Add($Key)) { $targetKeys.Add($Key) }
    if ($null -ne $Keys) {
        foreach ($tk in @($Keys)) {
            if (-not [string]::IsNullOrWhiteSpace([string]$tk) -and $targetSet.Add([string]$tk)) {
                $targetKeys.Add([string]$tk)
            }
        }
    }
    $hasScopedKeys = ($targetKeys.Count -gt 0)
    $useKeysBatch = ($PSBoundParameters.ContainsKey('Keys') -and $targetKeys.Count -gt 0)
    $registered = [Collections.Generic.List[object]]::new()
    $relinked = [Collections.Generic.List[object]]::new()
    if (-not ($Fast -and $hasScopedKeys)) {
        $targets = if ($hasScopedKeys) { @($Registry.repos | Where-Object { $targetSet.Contains([string]$_.key) }) } else { @($Registry.repos | Where-Object { $_.enabled -eq $true }) }
        foreach ($t in $targets) {
            foreach ($reg in @(Register-PqTicketFiles -Repo $t)) {
                $registered.Add($reg)
                if ($null -eq $script:PqDefaultLog) { $null = Open-PqLog -Writer cli }
                if ($reg.ok) { $null = Write-PqEvent -Ev 'ticket.created' -Repo $reg.repo -Id $reg.id -D ([ordered]@{ source = 'import'; status = $reg.status; priority = 50; file = $reg.file }) }
                else { $null = Write-PqEvent -Ev 'queue.row' -Repo $reg.repo -Id $reg.id -D ([ordered]@{ kind = 'unregistered'; line = 0; text = (ConvertTo-PqCut "$($reg.file): $($reg.err)" 80) }) }
            }
            # Ledger row -> moved file (rule 68), same scope and the same reason to record every rewrite.
            foreach ($rel in @(Repair-PqTicketFileRefs -Repo $t)) {
                $relinked.Add($rel)
                if ($null -eq $script:PqDefaultLog) { $null = Open-PqLog -Writer cli }
                if ($rel.ok) { $null = Write-PqEvent -Ev 'ticket.relinked' -Repo $rel.repo -Id $rel.id -D ([ordered]@{ from = $rel.from; to = $rel.to }) }
                else { $null = Write-PqEvent -Ev 'queue.row' -Repo $rel.repo -Id $rel.id -D ([ordered]@{ kind = 'unrelinked'; line = 0; text = (ConvertTo-PqCut "$($rel.to): $($rel.err)" 80) }) }
            }
        }
    }
    $queueLock = Enter-PqQueueLock $Path 15
    if ($null -eq $queueLock) { return @{ ok = $false; error = 'QueueSyncBusy'; message = 'portfolio synchronization timed out' } }
    try {
        for ($attempt = 0; $attempt -lt 3; $attempt++) {
            if ($useKeysBatch) {
                $sources = [ordered]@{}
                foreach ($tk in $targetKeys) {
                    $repo = @($Registry.repos | Where-Object { [string]$_.key -ceq $tk }) | Select-Object -First 1
                    if ($null -eq $repo) { continue }
                    $sources[$tk] = Read-PqTicketQueueRows -Path (Get-PqTicketQueuePath $repo) -RepoPath ([string]$repo.path)
                }
            } elseif ($Key) {
                $repo = @($Registry.repos | Where-Object { [string]$_.key -ceq $Key }) | Select-Object -First 1
                if ($null -eq $repo) { return @{ ok = $false; error = 'UnknownRepoKey'; message = "no repository '$Key' in the registry" } }
                $rows = Read-PqTicketQueueRows -Path (Get-PqTicketQueuePath $repo) -RepoPath ([string]$repo.path)
                if ($null -eq $rows) { return @{ ok = $false; error = 'TicketQueueUnreadable'; message = "cannot read a complete ticket queue for $Key" } }
                $sources = [ordered]@{}; $sources[$Key] = $rows
            } else { $sources = Get-PqQueueSources $Registry }
            $unreadable = @($sources.Keys | Where-Object { $null -eq $sources[$_] })
            $result = Sync-PqQueueFile -Path $Path -Sources $sources -Log:$Log
            $result.unreadable = $unreadable
            $result.registered = $registered.ToArray()
            $result.relinked = $relinked.ToArray()
            $night = Get-PqSyncNightPriority
            $nightTouched = $false
            if ($result.ok -and $night.keySet.Count -gt 0) {
                foreach ($ck in (@($result.addedKeys) + @($result.updatedKeys))) {
                    if ($ck -and $night.keySet.Contains([string]$ck)) { $nightTouched = $true; break }
                }
            }
            $result.nightPriorityChanged = $nightTouched
            if (-not $SkipArrange -and $result.ok) {
                $queueOrder = [string](Get-PqValue $Registry 'queueOrder' 'rank')
                if ($queueOrder -ceq 'list') {
                    if ([int]$result.added -gt 0 -or [int]$result.parked -gt 0 -or $nightTouched) {
                        $result.arranged = Invoke-PqSyncArrange -Path $Path -Registry $Registry -Log:$Log
                    }
                }
                elseif ($nightTouched) {
                    $result.arranged = Invoke-PqSyncRankArrange -Path $Path -Registry $Registry -NightPriority $night.keys -Log:$Log
                }
            }
            if ($result.ok -or $result.error -cne 'QueueChangedOnDisk') { return $result }
        }
        return $result
    } finally { Exit-PqQueueLock $queueLock }
}

# The tail of a ticket row as the file carries it. A '#' is dropped: a note such as 'slices #115 and #116' would read back
# as the start of the owner's comment, and every later sync would keep that piece as a comment and write the tail again in
# front of it. The changed column is 'yy-MM-dd HH:mm', the shape the plan tools write; a ledger gives the year in full
# (and may add seconds), which would shift the status column of every row it feeds.
function ConvertTo-PqQueueTail([string]$Tail) {
    $t = $Tail.Replace('#', '')
    return [regex]::Replace($t, '^20(\d{2}-\d{2}-\d{2})[ T](\d{2}:\d{2})(?::\d{2}(?:\.\d+)?)?(?=\s|$)', '$1 $2')
}

# A comment that is one note written several times in a row ('# n  # n  # n') is that note once. The rows the sync wrote
# before it dropped the '#' of the tail carry such a run: each sync took everything from the first '#' as the owner's
# comment and wrote the tail, with the same note in it, in front of it, so the note doubled and never went away.
$script:PqQueueRepeatedComment = [regex]::new('^(?<s>#.{7,}?)(?:\s+\k<s>)+$', [Text.RegularExpressions.RegexOptions]::CultureInvariant, [TimeSpan]::FromSeconds(1))

function Compress-PqQueueComment([string]$Comment) {
    if (-not $Comment) { return $Comment }
    try {
        $m = $script:PqQueueRepeatedComment.Match($Comment)
        if ($m.Success) { return $m.Groups['s'].Value }
    }
    catch [Text.RegularExpressions.RegexMatchTimeoutException] { }
    return $Comment
}

# One ticket row as the sync writes it: '<repo>:<token>', padded, then the tail, then the owner's comment if any.
# The row's id ends at the first '_', so a token whose slug joins the id by another character ('TASK-10-contract-sync')
# is written as '<id>_<slug>': read back as a longer id, the row would be removed and added again by every sync.
function Format-PqQueueTicketLine([string]$Repo, $Row, [string]$Comment) {
    $token = [string]$Row.token
    $id = [string]$Row.id
    if ($id -and $token -cne $id -and -not $token.StartsWith("${id}_", [StringComparison]::Ordinal)) {
        $slug = if ($token.StartsWith($id, [StringComparison]::Ordinal)) { $token.Substring($id.Length).TrimStart('-', '_') } else { $token }
        $token = if ($slug) { "${id}_$slug" } else { $id }
    }
    $line = "$($Repo):$token"
    $tail = ConvertTo-PqQueueTail ([string]$Row.tail)
    if ($tail) { $line = $line.PadRight([Math]::Max($script:PqQueueTicketWidth, $line.Length + 2)) + $tail }
    if ($Comment) { $line += '  ' + $Comment }
    return $line
}

function Sync-PqQueueFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][Collections.IDictionary]$Sources, [switch]$Log, [scriptblock]$BeforeRename)
    $stats = @{ added = 0; updated = 0; removed = 0; parked = 0 }
    $addedKeys = [Collections.Generic.List[string]]::new()
    $updatedKeys = [Collections.Generic.List[string]]::new()
    $queued = [ordered]@{}
    foreach ($k in $Sources.Keys) {
        if ($null -eq $Sources[$k]) { continue }
        $rows = @($Sources[$k] | Where-Object { $null -ne $_ })
        $map = [ordered]@{}
        foreach ($row in $rows) { if (-not $map.Contains($row.id)) { $map[$row.id] = $row } }
        $queued[[string]$k] = $map
    }
    $r = Write-PqQueueText -Path $Path -Log:$Log -BeforeRename $BeforeRename -Edit {
        param($lines)
        $named = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $changed = $false
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $p = Get-PqQueueLine $lines[$i]
            if ($p.type -ne 'row' -or $null -eq $p.id -or -not $queued.Contains($p.repo)) { continue }
            $map = $queued[$p.repo]
            if (-not $map.Contains($p.id)) {
                $lines.RemoveAt($i); $i--
                $stats.removed++; $changed = $true
                continue
            }
            $null = $named.Add("$($p.repo):$($p.id)")
            $at = $lines[$i].IndexOf('#')
            $comment = if ($at -ge 0) { Compress-PqQueueComment $lines[$i].Substring($at).TrimEnd() } else { $null }
            $new = Format-PqQueueTicketLine $p.repo $map[$p.id] $comment
            if ($new -cne $lines[$i]) {
                # A row that has just started to wait: its blockers may stand below it (TASK-FLOW 0.84 section 59 item C).
                if (($new -split '#', 2)[0] -cmatch '\sBlockByOtherTask\b' -and ($lines[$i] -split '#', 2)[0] -cnotmatch '\sBlockByOtherTask\b') { $stats.parked++ }
                $lines[$i] = $new; $stats.updated++; $updatedKeys.Add("$($p.repo):$($p.id)"); $changed = $true
            }
        }
        # The last active row of every repository in the reader's order (package, then line), and the end of the active part.
        $last = @{}
        $end = $lines.Count
        $package = [long]-1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $p = Get-PqQueueLine $lines[$i]
            if ($p.type -eq 'hold') { $end = $i; break }
            if ($p.type -eq 'heading') { $package = $p.package; continue }
            if ($p.type -ne 'row') { continue }
            if (-not $last.ContainsKey($p.repo) -or $package -ge $last[$p.repo].package) { $last[$p.repo] = @{ package = $package; at = $i } }
        }
        # A new ticket goes right after the last active row of its repository, so a project's rows stay together; a
        # repository with no active row gets its own group at the bottom of the active part.
        $inserts = [Collections.Generic.List[object]]::new()
        $bottom = [Collections.Generic.List[string]]::new()
        foreach ($k in $queued.Keys) {
            $new = @(foreach ($id in $queued[$k].Keys) {
                    if (-not $named.Contains("${k}:$id")) {
                        $addedKeys.Add("${k}:$id")
                        Format-PqQueueTicketLine $k $queued[$k][$id] $null
                    }
                })
            if ($new.Count -eq 0) { continue }
            $stats.added += $new.Count; $changed = $true
            if ($last.ContainsKey($k)) { $inserts.Add(@{ at = $last[$k].at + 1; lines = [string[]]$new }) }
            else {
                $bottom.Add('')
                $bottom.AddRange([string[]]$new)
            }
        }
        if ($bottom.Count -gt 0) {
            # Right after the last non-blank line of the active part, so the blank lines above hold stay.
            $at = $end
            while ($at -gt 0 -and $lines[$at - 1].Trim().Length -eq 0) { $at-- }
            if ($at -eq 0 -or (Get-PqQueueLine $lines[$at - 1]).type -eq 'heading') { $bottom.RemoveAt(0) }
            $lines.InsertRange($at, [string[]]$bottom.ToArray())
        }
        # Bottom first, then from the last position up: an insertion never shifts one still to be made.
        foreach ($x in @($inserts | Sort-Object -Property @{ Expression = { $_.at }; Descending = $true })) { $lines.InsertRange($x.at, $x.lines) }
        return $changed
    }
    $r.added = $stats.added; $r.updated = $stats.updated; $r.removed = $stats.removed; $r.parked = $stats.parked
    $r.addedKeys = [string[]]$addedKeys.ToArray()
    $r.updatedKeys = [string[]]$updatedKeys.ToArray()
    return $r
}

function Get-PqQueuePath($Registry) {
    $override = $null
    if ($null -ne $Registry) {
        $paths = Get-PqValue $Registry 'paths'
        if ($null -ne $paths) { $override = Get-PqValue $paths 'portfolioQueue' }
    }
    if ($override) { return (Get-PqPath -Kind queue -Override $override) }
    return (Get-PqPath -Kind queue)
}

function Get-PqKnownKeys($Registry) { return [string[]]@(@($Registry.repos) | ForEach-Object { [string]$_.key }) }

# ---- dirty-spool coalesced flush (TASK-FLOW 0.88 section 63) ----

function Get-PqDirtyTimestampUtc([string]$Text, [string]$FallbackPath) {
    $parsed = [DateTimeOffset]::MinValue
    if (-not [string]::IsNullOrWhiteSpace($Text) -and
        [DateTimeOffset]::TryParse($Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) {
        return $parsed.ToUniversalTime()
    }
    if (-not [string]::IsNullOrWhiteSpace($FallbackPath) -and [IO.File]::Exists($FallbackPath)) { # native-guard: fallback mtime read
        try { return [DateTimeOffset]([IO.File]::GetLastWriteTimeUtc($FallbackPath)) } catch { }
    }
    return [DateTimeOffset]::UtcNow
}

function Get-PqDirtyDebounceState {
    param(
        [object[]]$Entries,
        [int]$DebounceMs = 2500,
        [int]$MaxWaitMs = 10000
    )
    $actionable = @($Entries | Where-Object { $null -ne $_ -and ($_.ok -or $_.status -ceq 'corrupt') })
    if ($actionable.Count -eq 0) {
        return @{ due = $false; remainingMs = 0; quietMs = 0.0; oldestMs = 0.0; actionableCount = 0 }
    }
    $nowUtc = [DateTimeOffset]::UtcNow
    $oldestFirst = [DateTimeOffset]::MaxValue
    $newestUpdated = [DateTimeOffset]::MinValue
    foreach ($e in $actionable) {
        $fAt = Get-PqDirtyTimestampUtc -Text ([string]$e.firstAtUtc) -FallbackPath ([string]$e.path)
        $uAt = Get-PqDirtyTimestampUtc -Text ([string]$e.updatedAtUtc) -FallbackPath ([string]$e.path)
        if ($fAt -lt $oldestFirst) { $oldestFirst = $fAt }
        if ($uAt -gt $newestUpdated) { $newestUpdated = $uAt }
    }
    $quietMs = ($nowUtc - $newestUpdated).TotalMilliseconds
    $oldestMs = ($nowUtc - $oldestFirst).TotalMilliseconds
    $due = ($quietMs -ge $DebounceMs) -or ($oldestMs -ge $MaxWaitMs)
    $remainingMs = if ($due) { 0 } else { [int][Math]::Ceiling([Math]::Max(0, [Math]::Min($DebounceMs - $quietMs, $MaxWaitMs - $oldestMs))) }
    return @{ due = $due; remainingMs = $remainingMs; quietMs = $quietMs; oldestMs = $oldestMs; actionableCount = $actionable.Count }
}

function Invoke-PqDirtyBlockLinkOp {
    param(
        [string]$RepoRoot,
        $OpEntry,
        [string]$PortfolioRoot,
        [string]$HarnessRoot,
        [scriptblock]$Runner = $null
    )
    if ([Environment]::GetEnvironmentVariable('SZA_BLOCK_LINKS') -eq '0') {
        return @{ ok = $true; skipped = $true; code = 0; out = '' }
    }
    if ($null -ne $Runner) {
        try {
            $rOut = & $Runner $RepoRoot $OpEntry
            if ($rOut -is [Collections.IDictionary] -and $rOut.Contains('ok')) {
                return @{
                    ok   = [bool]$rOut['ok']
                    code = if ($rOut.Contains('code')) { [int]$rOut['code'] } elseif ([bool]$rOut['ok']) { 0 } else { 1 }
                    out  = if ($rOut.Contains('out')) { [string]$rOut['out'] } else { '' }
                }
            }
            if ($null -ne $rOut -and $rOut -isnot [string] -and $rOut -isnot [ValueType] -and $null -ne $rOut.PSObject.Properties['ok']) {
                $okVal = [bool]$rOut.ok
                return @{
                    ok   = $okVal
                    code = if ($null -ne $rOut.PSObject.Properties['code']) { [int]$rOut.code } elseif ($okVal) { 0 } else { 1 }
                    out  = if ($null -ne $rOut.PSObject.Properties['out']) { [string]$rOut.out } else { '' }
                }
            }
            return @{ ok = $true; code = 0; out = '' }
        } catch {
            return @{ ok = $false; code = 1; out = $_.Exception.Message }
        }
    }
    if ([string]::IsNullOrWhiteSpace($RepoRoot) -or -not [IO.Directory]::Exists($RepoRoot)) { # native-guard: repo check before spawn
        return @{ ok = $false; code = 2; out = "repository root missing for block-links op: $RepoRoot" }
    }
    $tool = Join-Path (Join-Path $HarnessRoot 'spec_catalog') 'block-links.ps1'
    if (-not [IO.File]::Exists($tool)) { # native-guard: tool check before spawn
        return @{ ok = $false; code = 2; out = "block-links.ps1 missing at $tool" }
    }
    $exe = [Environment]::ProcessPath
    if ([string]::IsNullOrWhiteSpace($exe)) { $exe = 'pwsh' }
    $psi = [Diagnostics.ProcessStartInfo]::new($exe)
    $psi.ArgumentList.Add('-NoProfile')
    $psi.ArgumentList.Add('-File')
    $psi.ArgumentList.Add($tool)
    $op = [string]$OpEntry.op
    $tid = [string]$OpEntry.id
    if ($op -ceq 'link') {
        $psi.ArgumentList.Add('-Link')
        $psi.ArgumentList.Add('-Id')
        $psi.ArgumentList.Add($tid)
        $oldSt = [string]$OpEntry.oldStatus
        if (-not [string]::IsNullOrWhiteSpace($oldSt) -and $oldSt -notlike 'Block*' -and $oldSt -cne 'Archived') {
            $psi.ArgumentList.Add('-Was')
            $psi.ArgumentList.Add($oldSt)
        }
    } elseif ($op -ceq 'release') {
        $psi.ArgumentList.Add('-Release')
        $psi.ArgumentList.Add('-Id')
        $psi.ArgumentList.Add($tid)
    } else {
        return @{ ok = $false; code = 2; out = "unknown block-links op: $op" }
    }
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $RepoRoot
    $psi.Environment['SZA_PROJECT_ROOT'] = $RepoRoot
    $psi.Environment['SZA_PORTFOLIO_ROOT'] = $PortfolioRoot
    $psi.Environment['SZA_HARNESS_ROOT'] = $HarnessRoot
    $psi.Environment['SZA_PQ_IN_FLUSH'] = '1'
    $proc = $null
    try {
        $proc = [Diagnostics.Process]::Start($psi)
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(120000)) {
            try { $proc.Kill($true) } catch { }
            return @{ ok = $false; code = 124; out = "block-links timed out for $op $tid" }
        }
        $outText = ($stdoutTask.GetAwaiter().GetResult() + ' ' + $stderrTask.GetAwaiter().GetResult()).Trim()
        return @{ ok = ($proc.ExitCode -eq 0); code = [int]$proc.ExitCode; out = $outText }
    } catch {
        return @{ ok = $false; code = 1; out = $_.Exception.Message }
    } finally {
        if ($null -ne $proc) { $proc.Dispose() }
    }
}

function Invoke-PqDirtyFlush {
    param(
        [string] $PortfolioRoot = '',
        [string] $Path = '',
        $Registry = $null,
        [string] $HarnessRoot = '',
        [switch] $Immediate,
        [int] $DebounceMs = 2500,
        [int] $MaxWaitMs = 10000,
        [int] $MaxCascadeRounds = 5,
        [switch] $Log,
        [switch] $NoWait,
        [scriptblock] $BlockLinksRunner = $null,
        [scriptblock] $BeforeCasDelete = $null
    )
    $emptyResult = @{
        ok                 = $true
        flushed            = $false
        skipped            = $true
        reason             = 'empty'
        remainingMs        = 0
        repos              = [string[]]@()
        rounds             = 0
        syncCount          = 0
        arrangeCount       = 0
        arranged           = $false
        blockLinksExecuted = 0
        blockLinksFailed   = 0
        capHit             = $false
        casDeleted         = 0
        casRetained        = 0
        warnings           = [string[]]@()
        error              = $null
        message            = $null
    }

    $pqRoot = if (-not [string]::IsNullOrWhiteSpace($PortfolioRoot)) {
        [IO.Path]::GetFullPath($PortfolioRoot)
    } else {
        Get-PqRoot
    }
    $dirtyDir = Join-Path (Join-Path $pqRoot 'run') 'dirty'
    if (-not [IO.Directory]::Exists($dirtyDir)) { return $emptyResult } # native-guard: < 1 ms TASK-FLOW 0.88 empty-dir fast path
    $rawFiles = [IO.Directory]::GetFiles($dirtyDir, '*.json') # native-guard: < 1 ms TASK-FLOW 0.88 empty-dir fast path
    if ($null -eq $rawFiles -or $rawFiles.Length -eq 0) { return $emptyResult }

    $hRoot = if (-not [string]::IsNullOrWhiteSpace($HarnessRoot)) {
        [IO.Path]::GetFullPath($HarnessRoot)
    } else {
        [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
    }
    if (-not (Test-SzaFunction Get-SzaDirtySpoolEntries)) {
        $syncDirtyLib = Join-Path (Join-Path $hRoot 'spec_catalog') '_sync-dirty.ps1'
        if (-not [IO.File]::Exists($syncDirtyLib)) { # native-guard: lazy-load guard
            $emptyResult.ok = $false
            $emptyResult.skipped = $false
            $emptyResult.reason = 'error'
            $emptyResult.error = 'SyncDirtyLibMissing'
            $emptyResult.message = "missing _sync-dirty.ps1 at $syncDirtyLib"
            return $emptyResult
        }
        . $syncDirtyLib
    }

    $warnings = [Collections.Generic.List[string]]::new()
    if (-not $Immediate) {
        while ($true) {
            $peekEntries = Get-SzaDirtySpoolEntries -PortfolioRoot $pqRoot
            $dbState = Get-PqDirtyDebounceState -Entries $peekEntries -DebounceMs $DebounceMs -MaxWaitMs $MaxWaitMs
            if ($dbState.actionableCount -eq 0) {
                foreach ($pe in $peekEntries) {
                    if ($null -ne $pe -and $pe.status -ceq 'unsupported-schema') {
                        $warnings.Add([string]$pe.error)
                    }
                }
                $emptyResult.warnings = [string[]]@($warnings)
                return $emptyResult
            }
            if ($dbState.due) { break }
            if ($NoWait) {
                $emptyResult.reason = 'debouncing'
                $emptyResult.remainingMs = [int]$dbState.remainingMs
                return $emptyResult
            }
            $sleepMs = [Math]::Min(100, [Math]::Max(10, [int]$dbState.remainingMs))
            Start-Sleep -Milliseconds $sleepMs
        }
    }

    $savedPortfolioRoot = [Environment]::GetEnvironmentVariable('SZA_PORTFOLIO_ROOT')
    $savedInFlush = [Environment]::GetEnvironmentVariable('SZA_PQ_IN_FLUSH')
    $syncResult = $null
    $arrangeResult = $null
    try {
        [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $pqRoot)

        if ($null -eq $Registry) {
            $regPath = Join-Path $pqRoot 'repos.json'
            if (-not [IO.File]::Exists($regPath)) { # native-guard: registry existence check
                return @{
                    ok = $false; flushed = $false; skipped = $false; reason = 'error'; remainingMs = 0
                    repos = [string[]]@(); rounds = 0; syncCount = 0; arrangeCount = 0; arranged = $false
                    blockLinksExecuted = 0; blockLinksFailed = 0; capHit = $false; casDeleted = 0; casRetained = 0
                    warnings = [string[]]@($warnings); error = 'RegistryUnreadable'; message = "missing registry at $regPath"
                }
            }
            try {
                $Registry = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $regPath) -DateKind String -ErrorAction Stop
            } catch {
                return @{
                    ok = $false; flushed = $false; skipped = $false; reason = 'error'; remainingMs = 0
                    repos = [string[]]@(); rounds = 0; syncCount = 0; arrangeCount = 0; arranged = $false
                    blockLinksExecuted = 0; blockLinksFailed = 0; capHit = $false; casDeleted = 0; casRetained = 0
                    warnings = [string[]]@($warnings); error = 'RegistryUnreadable'; message = $_.Exception.Message
                }
            }
        }

        $repoByKey = @{}
        foreach ($r in @($Registry.repos)) {
            $rk = [string](Get-PqValue $r 'key' '')
            if ($rk) { $repoByKey[$rk] = $r }
        }

        $qp = if (-not [string]::IsNullOrWhiteSpace($Path)) {
            [IO.Path]::GetFullPath($Path)
        } else {
            Get-PqQueuePath $Registry
        }
        if (-not [IO.File]::Exists($qp)) { # native-guard: queue file existence check
            return @{
                ok = $false; flushed = $false; skipped = $false; reason = 'error'; remainingMs = 0
                repos = [string[]]@(); rounds = 0; syncCount = 0; arrangeCount = 0; arranged = $false
                blockLinksExecuted = 0; blockLinksFailed = 0; capHit = $false; casDeleted = 0; casRetained = 0
                warnings = [string[]]@($warnings); error = 'QueueFileMissing'; message = "no queue file at $qp"
            }
        }

        $snapshots = [ordered]@{}
        $processedSnapKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $syncRepos = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $failedRepos = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $retainedForCap = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $seenWarnings = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $anyNeedsArrange = $false
        $roundsExecuted = 0
        $capHit = $false
        $blockLinksExecuted = 0
        $blockLinksFailed = 0

        $addWarning = {
            param([string]$Msg, [switch]$Emit)
            if (-not [string]::IsNullOrWhiteSpace($Msg) -and $seenWarnings.Add($Msg)) {
                $warnings.Add($Msg)
                if ($Emit) { Write-Warning $Msg }
            }
        }

        $ingestEntries = {
            param([object[]]$Items, [bool]$AtCap)
            foreach ($e in @($Items)) {
                if ($null -eq $e) { continue }
                if (-not $e.ok) {
                    if ($e.status -ceq 'unsupported-schema') {
                        & $addWarning ([string]$e.error)
                        continue
                    }
                    if ($e.status -ceq 'corrupt') {
                        & $addWarning ([string]$e.error) -Emit
                        if (-not [string]::IsNullOrWhiteSpace([string]$e.repo)) {
                            [void]$syncRepos.Add([string]$e.repo)
                        }
                        continue
                    }
                    continue
                }
                $hasLinks = ($null -ne $e.blockLinks -and @($e.blockLinks).Count -gt 0)
                if ($AtCap -and $hasLinks) {
                    $prev = if ($snapshots.Contains([string]$e.path)) { $snapshots[[string]$e.path] } else { $null }
                    $isChanged = ($null -eq $prev) -or ([int]$prev.seq -ne [int]$e.seq) -or ([string]$prev.nonce -cne [string]$e.nonce)
                    if ($isChanged) {
                        $script:pqFlushCapHit = $true
                        [void]$retainedForCap.Add([string]$e.path)
                        continue
                    }
                }
                $snapshots[[string]$e.path] = [pscustomobject]@{
                    path           = [string]$e.path
                    repo           = [string]$e.repo
                    repoRoot       = [string]$e.repoRoot
                    seq            = [int]$e.seq
                    nonce          = [string]$e.nonce
                    data           = $e.data
                    needsPortfolio = [bool]$e.needsPortfolio
                    needsArrange   = [bool]$e.needsArrange
                    blockLinks     = [object[]]@($e.blockLinks)
                }
                if (([bool]$e.needsPortfolio -or [bool]$e.needsArrange) -and -not [string]::IsNullOrWhiteSpace([string]$e.repo)) {
                    [void]$syncRepos.Add([string]$e.repo)
                }
                if ([bool]$e.needsArrange) { $script:pqFlushNeedsArrange = $true }
            }
        }

        $script:pqFlushNeedsArrange = $false
        $script:pqFlushCapHit = $false
        $initialEntries = Get-SzaDirtySpoolEntries -PortfolioRoot $pqRoot -QuarantineCorrupt
        & $ingestEntries $initialEntries $false
        $anyNeedsArrange = [bool]$script:pqFlushNeedsArrange
        if ($snapshots.Count -eq 0 -and $syncRepos.Count -eq 0) {
            $emptyResult.warnings = [string[]]@($warnings)
            return $emptyResult
        }

        [Environment]::SetEnvironmentVariable('SZA_PQ_IN_FLUSH', '1')
        while ($true) {
            $pendingSnaps = [Collections.Generic.List[object]]::new()
            foreach ($snap in $snapshots.Values) {
                if ($null -eq $snap.blockLinks -or $snap.blockLinks.Count -eq 0) { continue }
                $snapKey = "$($snap.path)|$($snap.seq)|$($snap.nonce)"
                if (-not $processedSnapKeys.Contains($snapKey)) {
                    $pendingSnaps.Add($snap)
                }
            }
            if ($pendingSnaps.Count -eq 0) { break }
            if ($roundsExecuted -ge $MaxCascadeRounds) {
                $capHit = $true
                $pendingRepos = [string[]]@($pendingSnaps | ForEach-Object { $_.repo } | Select-Object -Unique)
                foreach ($ps in $pendingSnaps) { [void]$retainedForCap.Add([string]$ps.path) }
                & $addWarning "pq dirty flush: block-links cascade cap ($MaxCascadeRounds rounds) reached; keeping remaining dirty marker(s): $($pendingRepos -join ', ')" -Emit
                break
            }
            $roundsExecuted++
            $roundOps = [Collections.Generic.List[object]]::new()
            foreach ($ps in $pendingSnaps) {
                $snapKey = "$($ps.path)|$($ps.seq)|$($ps.nonce)"
                [void]$processedSnapKeys.Add($snapKey)
                foreach ($lnk in @($ps.blockLinks)) {
                    if ($null -eq $lnk) { continue }
                    $roundOps.Add([pscustomobject]@{ snap = $ps; op = $lnk })
                }
            }
            # Execute link ops before release ops within each round.
            $orderedOps = @(
                @($roundOps | Where-Object { [string]$_.op.op -ceq 'link' }) +
                @($roundOps | Where-Object { [string]$_.op.op -cne 'link' })
            )
            foreach ($item in $orderedOps) {
                $ps = $item.snap
                $opEntry = $item.op
                $repoRootPath = [string]$ps.repoRoot
                if ([string]::IsNullOrWhiteSpace($repoRootPath) -and $repoByKey.ContainsKey([string]$ps.repo)) {
                    $repoRootPath = [string](Get-PqValue $repoByKey[[string]$ps.repo] 'path' '')
                }
                $opRes = Invoke-PqDirtyBlockLinkOp -RepoRoot $repoRootPath -OpEntry $opEntry -PortfolioRoot $pqRoot -HarnessRoot $hRoot -Runner $BlockLinksRunner
                $blockLinksExecuted++
                if (-not $opRes.ok) {
                    $blockLinksFailed++
                    [void]$failedRepos.Add([string]$ps.repo)
                    & $addWarning "pq dirty flush: block-links $($opEntry.op) $($ps.repo):$($opEntry.id) exited $($opRes.code): $($opRes.out)" -Emit
                }
            }

            $script:pqFlushCapHit = $false
            $nextEntries = Get-SzaDirtySpoolEntries -PortfolioRoot $pqRoot -QuarantineCorrupt
            & $ingestEntries $nextEntries ($roundsExecuted -ge $MaxCascadeRounds)
            if ($script:pqFlushNeedsArrange) { $anyNeedsArrange = $true }
            if ($script:pqFlushCapHit) {
                $capHit = $true
                $capRepos = [string[]]@($retainedForCap | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) } | Select-Object -Unique)
                & $addWarning "pq dirty flush: block-links cascade cap ($MaxCascadeRounds rounds) reached; keeping remaining dirty marker(s): $($capRepos -join ', ')" -Emit
                break
            }
        }
        [Environment]::SetEnvironmentVariable('SZA_PQ_IN_FLUSH', $savedInFlush)

        $syncCount = 0
        $arrangeCount = 0
        $arranged = $false
        $syncOk = $true
        $nightPriorityTouched = $false
        if ($syncRepos.Count -gt 0) {
            $syncKeys = [string[]]@($syncRepos)
            $syncResult = Sync-PqRegisteredQueues -Path $qp -Registry $Registry -Keys $syncKeys -Fast -SkipArrange -Log:$Log
            $syncCount = 1
            if (-not $syncResult.ok) {
                $syncOk = $false
            } else {
                if ([int]$syncResult.added -gt 0 -or [int]$syncResult.parked -gt 0) {
                    $anyNeedsArrange = $true
                }
                if ([bool](Get-PqValue $syncResult 'nightPriorityChanged' $false)) {
                    $nightPriorityTouched = $true
                    $anyNeedsArrange = $true
                }
            }
        }

        $queueOrder = [string](Get-PqValue $Registry 'queueOrder' 'rank')
        if ($syncOk -and $queueOrder -ceq 'list' -and $anyNeedsArrange) {
            $arrangeResult = Invoke-PqSyncArrange -Path $qp -Registry $Registry -Log:$Log
            $arrangeCount = 1
            if ($arrangeResult.ok) {
                $arranged = $true
            } else {
                $syncOk = $false
                & $addWarning "pq dirty flush: dependency arrange failed: $($arrangeResult.error): $($arrangeResult.message)" -Emit
            }
        } elseif ($syncOk -and $queueOrder -cne 'list' -and $nightPriorityTouched) {
            $arrangeResult = Invoke-PqSyncRankArrange -Path $qp -Registry $Registry -Log:$Log
            $arrangeCount = 1
            if ($arrangeResult.ok) {
                $arranged = $true
            } else {
                $syncOk = $false
                & $addWarning "pq dirty flush: rank arrange failed: $($arrangeResult.error): $($arrangeResult.message)" -Emit
            }
        }

        if ($null -ne $BeforeCasDelete) {
            $null = & $BeforeCasDelete
        }

        $casDeleted = 0
        $casRetained = 0
        if ($syncOk) {
            foreach ($snap in $snapshots.Values) {
                if ($failedRepos.Contains([string]$snap.repo) -or $retainedForCap.Contains([string]$snap.path)) {
                    $casRetained++
                    continue
                }
                $deleted = Remove-SzaDirtySpoolEntryIfMatch -Path ([string]$snap.path) -Seq ([int]$snap.seq) -Nonce ([string]$snap.nonce)
                if ($deleted) { $casDeleted++ } else { $casRetained++ }
            }
        } else {
            $casRetained = $snapshots.Count
        }

        $errCode = $null
        $errMsg = $null
        if (-not $syncOk) {
            if ($null -ne $syncResult -and -not $syncResult.ok) {
                $errCode = $syncResult.error
                $errMsg = $syncResult.message
            } elseif ($null -ne $arrangeResult -and -not $arrangeResult.ok) {
                $errCode = $arrangeResult.error
                $errMsg = $arrangeResult.message
            } else {
                $errCode = 'FlushFailed'
                $errMsg = 'dirty flush failed'
            }
        }

        return @{
            ok                 = $syncOk
            flushed            = $true
            skipped            = $false
            reason             = 'flushed'
            remainingMs        = 0
            repos              = [string[]]@($syncRepos)
            rounds             = $roundsExecuted
            syncCount          = $syncCount
            arrangeCount       = $arrangeCount
            arranged           = $arranged
            blockLinksExecuted = $blockLinksExecuted
            blockLinksFailed   = $blockLinksFailed
            capHit             = $capHit
            casDeleted         = $casDeleted
            casRetained        = $casRetained
            warnings           = [string[]]@($warnings)
            error              = $errCode
            message            = $errMsg
        }
    } finally {
        [Environment]::SetEnvironmentVariable('SZA_PQ_IN_FLUSH', $savedInFlush)
        [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $savedPortfolioRoot)
    }
}
