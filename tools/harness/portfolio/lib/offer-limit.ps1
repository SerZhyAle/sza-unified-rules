# The bound on automatic retries (TASK-FLOW 0.51 item D, 0.59 section 35): a ticket whose newest offers of the last
# 24 hours, three or more of them, brought it back to where they found it is not offered until the offers age out or its
# spec file is edited; a ticket reaching a 2nd thrash episode within 7 days, 3 consecutive unmoved no-progress passes, or
# >90 cumulative unmoved minutes within 7 days (without a fresh forward advance) enters persistent quarantine in
# run\quarantine.json until an explicit owner edit, `pq release <repo:id>`, or `pq start -Ticket <repo:id>`.
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing.
#
#   Get-PqStuckOffers -Rows <one ticket's run rows> [-Min 3]
#       @{ passes; statuses; newest } when some run of the newest -Min or more counted rows made no net advance, else
#       $null. passes = the counted rows, statuses = the status each ended in, newest = the finishedAt of the last one.
#       A row with progressed true is an advance here and in the quarantine triggers (TASK-FLOW 0.71 section 47 item E).
#   Get-PqThrashHeld -Registry <registry> [-Now <local datetime>] [-Root <portfolio root>]
#       the held and quarantined tickets of the enabled repositories, each @{ key = '<repo>:<id>'; repo; id; passes;
#       statuses; newest; quarantined; reason; unmovedMinutes; noProgressStreak; thrashCount }.
#       Calls Get-PqRoot (paths.ps1) and Get-PqValue, Get-PqDropMark (the loop's libraries) at run time.
#   Clear-PqQuarantine -Key <repo:id> [-Root <portfolio root>] [-Now <local datetime>] [-Registry <registry>] [-Force]
#       lifts persistent quarantine and records a release cutoff so older 7-day rows do not re-quarantine the ticket.

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }
$script:PqOfferLimit = 3
$script:PqOfferHours = 24
$script:PqQuarantineDays = 7
$script:PqQuarantineThrashCount = 2
$script:PqQuarantineNoProgressCount = 3
$script:PqQuarantineUnmovedMinutes = 90
# The grace of rule 24's lift: finishedAt is cut to whole seconds.
$script:PqOfferLiftGraceSeconds = 60
# A row of one of these says nothing about the ticket: no child worked it to an end, the CLI hung on a zombie background task (TASK-FLOW 0.67), the agent honestly self-yielded out of lane (TASK-FLOW 0.73), an independent cross-model audit ended in pass/bounce (TASK-FLOW 0.74), the pass was requeued on drift (TASK-FLOW 0.89 section 64 item E), or the owner ended the pass.
$script:PqNotAnOffer = @('limit-hit', 'claim-lost-before-launch', 'launch-failed', 'provider-error', 'halted', 'killed', 'idle-stall', 'self-yield', 'cross-audit-pass', 'cross-audit-bounce', 'drift-requeue', 'device-wait')
$script:PqQuarantineClosedStatuses = @('Implemented', 'Verified', 'Archived')
# Initial tail read size; Read-PqRecentRuns expands backward automatically when a 7-day window spans further back.
$script:PqOfferTailBytes = 1MB

function ConvertTo-PqRowTime([string]$Text) {
    $at = [datetime]::MinValue
    if ($Text -and [datetime]::TryParse($Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$at)) { return $at }
    return [datetime]::MinValue
}

function Get-PqSpecOwnerHash([string]$SpecPath) {
    if ([string]::IsNullOrWhiteSpace($SpecPath)) { return '' }
    try {
        if (-not [IO.File]::Exists($SpecPath)) { return '' } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        $raw = Get-SzaFileDoText -Path $SpecPath -NormalizeEol
        $lines = $raw.Split("`n")
        $kept = [Collections.Generic.List[string]]::new()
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
        }
        finally { $sha.Dispose() }
    }
    catch { return '' }
}

function Get-PqQuarantineFile([string]$Root) {
    if (-not $Root) { $Root = Get-PqRoot }
    return (Join-Path (Join-Path $Root 'run') 'quarantine.json')
}

function Read-PqQuarantineState([string]$Root) {
    $state = @{ entries = [ordered]@{}; released = [ordered]@{} }
    try {
        $file = Get-PqQuarantineFile -Root $Root
        if (-not [IO.File]::Exists($file)) { return $state } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        $raw = Get-SzaFileDoText -Path $file
        if ([string]::IsNullOrWhiteSpace($raw)) { return $state }
        $obj = ConvertFrom-Json -InputObject $raw -DateKind String -ErrorAction Stop
        if ($null -eq $obj) { return $state }
        $ep = $obj.PSObject.Properties['entries']
        if ($ep -and $null -ne $ep.Value) {
            foreach ($p in $ep.Value.PSObject.Properties) { $state.entries[[string]$p.Name] = $p.Value }
        }
        $rp = $obj.PSObject.Properties['released']
        if ($rp -and $null -ne $rp.Value) {
            foreach ($p in $rp.Value.PSObject.Properties) { $state.released[[string]$p.Name] = [string]$p.Value }
        }
    }
    catch { }
    return $state
}

function Write-PqQuarantineState([string]$Root, $State) {
    $writer = {
        $file = Get-PqQuarantineFile -Root $Root
        $dir = Split-Path -Parent $file
        if (-not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) { New-SzaFileDoDirectory -Path $dir -Permanent }
        while ($State.released.Count -gt 500) { $State.released.RemoveAt(0) }
        $payload = [ordered]@{ entries = $State.entries; released = $State.released }
        $tmp = "$file.$PID.tmp"
        Set-SzaFileDoText -Path $tmp -Content (ConvertTo-Json -InputObject $payload -Depth 6 -Compress) -Replace
        Move-SzaFileDoReplace -Source $tmp -Destination $file
    }
    try {
        if ((Test-SzaFunction Invoke-PqStateLock)) { Invoke-PqStateLock $writer }
        else { & $writer }
    }
    catch { }
}

function Get-PqStuckOffers {
    param($Rows, [int]$Min = $script:PqOfferLimit)
    if ($Min -lt 1) { $Min = $script:PqOfferLimit }
    $offers = @(@($Rows) | Where-Object {
            $null -ne $_ -and $script:PqNotAnOffer -cnotcontains [string](Get-PqValue $_ 'outcome' '') -and
            ([string](Get-PqValue $_ 'statusBefore' '') -or [string](Get-PqValue $_ 'statusAfter' ''))
        } | Sort-Object -Stable -Property @{ Expression = { ConvertTo-PqRowTime ([string](Get-PqValue $_ 'finishedAt' '')) } })
    if ($offers.Count -lt $Min) { return $null }
    $ends = @($offers | ForEach-Object {
            $after = [string](Get-PqValue $_ 'statusAfter' '')
            if ($after) { $after } else { [string](Get-PqValue $_ 'statusBefore' '') }
        })
    $last = [string]$ends[$offers.Count - 1]
    # A progressed row (TASK-FLOW 0.71 section 47 item E) advanced the ticket without moving its status, so a run that
    # holds one made a net advance: only runs that start after the newest one can be stuck.
    $floor = -1
    for ($i = $offers.Count - 1; $i -ge 0; $i--) {
        if ((Get-PqValue $offers[$i] 'progressed' $false) -eq $true) { $floor = $i; break }
    }
    for ($i = $offers.Count - $Min; $i -gt $floor; $i--) {
        if ([string](Get-PqValue $offers[$i] 'statusBefore' '') -ceq $last) {
            return @{ passes = $offers.Count; statuses = [string[]]$ends; newest = [string](Get-PqValue $offers[$offers.Count - 1] 'finishedAt' '') }
        }
    }
    return $null
}

# The run rows finished at or after -Since, read from the tail of runs.jsonl. If the initial tail byte slice does not
# reach back to -Since, the read expands backward until offset 0 or until the earliest parsed row precedes -Since.
function Read-PqRecentRuns {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][datetime]$Since, [Parameter(Mandatory)][datetime]$Until)
    $rows = [Collections.Generic.List[object]]::new()
    if (-not [IO.File]::Exists($Path)) { return @() } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    $text = ''
    $cut = $false
    $length = [IO.FileInfo]::new($Path).Length
    if ($length -eq 0) { return @() }
    $windowBytes = [long][Math]::Max(1024, $script:PqOfferTailBytes)
    while ($true) {
            $cut = $length -gt $windowBytes
            $from = if ($cut) { $length - $windowBytes } else { [long]0 }
            $text = [Text.Encoding]::UTF8.GetString((Read-SzaFileDoBytes -Path $Path -Offset $from))
            if (-not $cut) { break }
            $linesCheck = $text.Split("`n")
            $earliest = [datetime]::MaxValue
            for ($j = 1; $j -lt $linesCheck.Length; $j++) {
                $ln = $linesCheck[$j].Trim().TrimStart([char]0xFEFF)
                if (-not $ln) { continue }
                try {
                    $r = ConvertFrom-Json -InputObject $ln -DateKind String -ErrorAction Stop
                    $rt = ConvertTo-PqRowTime ([string](Get-PqValue $r 'finishedAt' ''))
                    if ($rt -gt [datetime]::MinValue) { $earliest = $rt; break }
                }
                catch { continue }
            }
            if ($earliest -lt $Since) { break }
            $windowBytes = [long][Math]::Min($length, $windowBytes * 2)
    }
    $lines = $text.Split("`n")
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $days = @(for ($d = $Since.Date.AddDays(-1); $d -le $Until.Date.AddDays(1); $d = $d.AddDays(1)) { $d.ToString('yyyy-MM-dd', $inv) })
    for ($i = $(if ($cut) { 1 } else { 0 }); $i -lt $lines.Length; $i++) {
        $line = $lines[$i]
        $named = $false
        foreach ($day in $days) { if ($line.Contains($day)) { $named = $true; break } }
        if (-not $named) { continue }
        try { $row = ConvertFrom-Json -InputObject $line.Trim().TrimStart([char]0xFEFF) -DateKind String } catch { continue }
        if ($null -eq $row) { continue }
        $fp = $row.PSObject.Properties['finishedAt']
        if ($null -eq $fp -or $null -eq $fp.Value) { continue }
        $rt = [datetime]::MinValue
        if ([datetime]::TryParse([string]$fp.Value, $inv, [Globalization.DateTimeStyles]::None, [ref]$rt) -and $rt -ge $Since) { $rows.Add($row) }
    }
    return @($rows)
}

function Get-PqQuarantineEval {
    param($Rows, [datetime]$Now = [datetime]::Now)
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $rawList = [Collections.Generic.List[object]]::new()
    foreach ($r in @($Rows)) {
        if ($null -eq $r) { continue }
        $props = $r.PSObject.Properties
        $pOc = $props['outcome']; $oc = if ($null -ne $pOc -and $null -ne $pOc.Value) { [string]$pOc.Value } else { '' }
        if ($script:PqNotAnOffer -ccontains $oc) { continue }
        $pSb = $props['statusBefore']; $sb = if ($null -ne $pSb -and $null -ne $pSb.Value) { [string]$pSb.Value } else { '' }
        $pSa = $props['statusAfter']; $sa = if ($null -ne $pSa -and $null -ne $pSa.Value) { [string]$pSa.Value } else { '' }
        if (-not $sb -and -not $sa) { continue }
        $pFin = $props['finishedAt']; $finStr = if ($null -ne $pFin -and $null -ne $pFin.Value) { [string]$pFin.Value } else { '' }
        $finDt = [datetime]::MinValue
        if ($finStr) { [void][datetime]::TryParse($finStr, $inv, [Globalization.DateTimeStyles]::None, [ref]$finDt) }
        $pMin = $props['minutes']; $minVal = 0.0
        if ($null -ne $pMin -and $null -ne $pMin.Value) { try { $minVal = [double]$pMin.Value } catch { $minVal = 0.0 } }
        $pHash = $props['specHash']; $hashStr = if ($null -ne $pHash -and $null -ne $pHash.Value) { [string]$pHash.Value } else { '' }
        $pPrg = $props['progressed']
        $rawList.Add([pscustomobject]@{
            time = $finDt; finStr = $finStr; oc = $oc; sb = $sb
            end = $(if ($sa) { $sa } else { $sb }); minutes = $minVal; specHash = $hashStr
            progressed = ($null -ne $pPrg -and $pPrg.Value -eq $true)
        })
    }
    $n = $rawList.Count
    if ($n -eq 0) { return $null }

    # Stable insertion sort by finishedAt ascending (per-ticket window counts are small).
    $offers = $rawList.ToArray()
    for ($i = 1; $i -lt $n; $i++) {
        $cur = $offers[$i]
        $curTime = $cur.time
        $j = $i - 1
        while ($j -ge 0 -and $offers[$j].time -gt $curTime) {
            $offers[$j + 1] = $offers[$j]
            $j--
        }
        $offers[$j + 1] = $cur
    }

    # 1. Count non-overlapping 24-hour stuck-offer thrash episodes in chronological order.
    $thrashCount = 0
    $start = 0
    $minOffers = $script:PqOfferLimit
    for ($end = $start + $minOffers - 1; $end -lt $n; $end++) {
        $endTime = $offers[$end].time
        if ($endTime -eq [datetime]::MinValue) { continue }
        $winStart = $endTime.AddHours(-$script:PqOfferHours)
        $sliceStart = $start
        while ($sliceStart -le $end -and $offers[$sliceStart].time -lt $winStart) { $sliceStart++ }
        if (($end - $sliceStart + 1) -ge $minOffers) {
            $lastEndStatus = $offers[$end].end
            $stuckHit = $false
            # A run that holds a progressed row advanced, whatever its statuses say.
            for ($k = $end; $k -ge $sliceStart; $k--) {
                if ($offers[$k].progressed) { break }
                if ($k -le ($end - $minOffers + 1) -and $offers[$k].sb -ceq $lastEndStatus) { $stuckHit = $true; break }
            }
            if ($stuckHit) {
                $thrashCount++
                $start = $end + 1
                $end = $start + $minOffers - 2
            }
        }
    }

    # 2. Trailing consecutive unmoved no-progress streak.
    $noProgressStreak = 0
    for ($i = $n - 1; $i -ge 0; $i--) {
        $o = $offers[$i]
        if (-not $o.progressed -and ($o.oc -ceq 'no-progress' -or $o.oc -ceq 'no-progress-or-claim-lost') -and ($o.end -ceq $o.sb -or -not $o.sb)) {
            $noProgressStreak++
        }
        else { break }
    }

    # 3. Cumulative minutes of unmoved offers in the window, and whether the newest row made a fresh forward advance.
    $unmovedMinutes = 0.0
    $ends = [string[]]::new($n)
    for ($i = 0; $i -lt $n; $i++) {
        $o = $offers[$i]
        $ends[$i] = $o.end
        if (-not $o.progressed -and ($o.end -ceq $o.sb -or -not $o.sb)) {
            if ($o.minutes -gt 0) { $unmovedMinutes += $o.minutes }
        }
    }
    $lastIdx = $n - 1
    $lastBefore = $offers[$lastIdx].sb
    $lastEnd = $ends[$lastIdx]
    $newestAdvanced = [bool]$offers[$lastIdx].progressed
    if ($lastBefore -and $lastEnd -cne $lastBefore) {
        $seenBefore = $false
        for ($i = 0; $i -lt $lastIdx; $i++) {
            if ($offers[$i].sb -ceq $lastEnd) { $seenBefore = $true; break }
        }
        if (-not $seenBefore) { $newestAdvanced = $true }
    }

    $reason = ''
    if ($thrashCount -ge $script:PqQuarantineThrashCount) { $reason = 'repeat-thrash' }
    elseif ($noProgressStreak -ge $script:PqQuarantineNoProgressCount) { $reason = 'consecutive-no-progress' }
    elseif ($unmovedMinutes -gt $script:PqQuarantineUnmovedMinutes -and -not $newestAdvanced) { $reason = 'unmoved-minutes' }

    $newestRow = $offers[$lastIdx]
    return @{
        quarantined      = ($reason -ne '')
        reason           = $reason
        passes           = $n
        statuses         = $ends
        newest           = $newestRow.finStr
        newestSpecHash   = $newestRow.specHash
        thrashCount      = $thrashCount
        noProgressStreak = $noProgressStreak
        unmovedMinutes   = [Math]::Round($unmovedMinutes, 2)
    }
}

function Test-PqSpecOwnerEdited {
    param([string]$SpecFile, [string]$SinceIso, [string]$StoredHash = '')
    if ([string]::IsNullOrWhiteSpace($SpecFile) -or -not [IO.File]::Exists($SpecFile)) { return $false } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    $since = ConvertTo-PqRowTime $SinceIso
    if ($since -eq [datetime]::MinValue) { return $false }
    try {
        $written = (Get-SzaFileDoLastWriteTimeUtc $SpecFile).ToLocalTime()
        if ($written -le $since.AddSeconds($script:PqOfferLiftGraceSeconds)) { return $false }
        if (-not [string]::IsNullOrWhiteSpace($StoredHash)) {
            $curHash = Get-PqSpecOwnerHash -SpecPath $SpecFile
            if ($curHash -and $curHash -ceq $StoredHash) { return $false }
        }
        return $true
    }
    catch { return $false }
}

function Get-PqThrashRepoSnapshot {
    param([string]$RepoKey, [string]$RepoPath, [hashtable]$Snapshots = $null, [hashtable]$Cache = $null)
    if ($null -ne $Cache -and $Cache.ContainsKey($RepoKey)) { return $Cache[$RepoKey] }
    $snap = $null
    if ($null -ne $Snapshots -and $Snapshots.ContainsKey($RepoKey)) {
        $cand = $Snapshots[$RepoKey]
        if ($null -ne $cand -and $cand.complete -and $cand.ledgerRead) { $snap = $cand }
    }
    if ($null -eq $snap -and $RepoPath -and (Test-SzaFunction Get-PqLedgerSnapshot)) {
        try {
            $cand = Get-PqLedgerSnapshot -RepoPath $RepoPath
            if ($null -ne $cand -and $cand.complete -and $cand.ledgerRead) { $snap = $cand }
        }
        catch { $snap = $null }
    }
    if ($null -ne $Cache) { $Cache[$RepoKey] = $snap }
    return $snap
}

function Resolve-PqThrashTicketId {
    param($Snap, [string]$TicketId)
    if (-not $TicketId) { return '' }
    if ($null -eq $Snap -or -not $Snap.complete -or -not $Snap.ledgerRead) { return $TicketId }
    if ($Snap.tickets.Contains($TicketId)) { return $TicketId }
    $aliases = $null
    $ap = $Snap.PSObject.Properties['aliases']
    if ($null -ne $ap) { $aliases = $ap.Value }
    if ($aliases -is [Collections.IDictionary] -and ([Collections.IDictionary]$aliases).Contains($TicketId)) {
        return [string]$aliases[$TicketId]
    }
    return ''
}

function Get-PqThrashAliasKeys {
    param([string]$Repo, [string]$TicketId, $Snap = $null)
    $keys = [Collections.Generic.List[string]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $add = {
        param([string]$IdPart)
        if ($IdPart) {
            $full = "$Repo`:$IdPart"
            if ($seen.Add($full)) { $keys.Add($full) }
        }
    }
    $curId = Resolve-PqThrashTicketId -Snap $Snap -TicketId $TicketId
    & $add $curId
    & $add $TicketId
    if ($curId -and $null -ne $Snap) {
        $ap = $Snap.PSObject.Properties['aliases']
        if ($null -ne $ap -and $ap.Value -is [Collections.IDictionary]) {
            $aliases = [Collections.IDictionary]$ap.Value
            foreach ($f in $aliases.Keys) {
                if ([string]$aliases[$f] -ceq $curId) { & $add ([string]$f) }
            }
        }
    }
    return $keys.ToArray()
}

function Get-PqReleasedCutoff {
    param([Collections.IDictionary]$Released, [string[]]$Keys)
    $best = [datetime]::MinValue
    if ($null -eq $Released -or $null -eq $Keys) { return $best }
    foreach ($k in $Keys) {
        if (-not $k -or -not $Released.Contains($k)) { continue }
        $dt = ConvertTo-PqRowTime ([string]$Released[$k])
        if ($dt -gt $best) { $best = $dt }
    }
    return $best
}

function Clear-PqQuarantine {
    param(
        [Parameter(Mandatory)][string]$Key,
        [string]$Root,
        [datetime]$Now = [datetime]::Now,
        $Registry = $null,
        [string[]]$AlternateKeys = @(),
        [switch]$Force
    )
    if (-not $Root) { $Root = Get-PqRoot }
    $keysToClear = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    [void]$keysToClear.Add($Key)
    foreach ($ak in @($AlternateKeys)) {
        if (-not [string]::IsNullOrWhiteSpace($ak)) { [void]$keysToClear.Add($ak) }
    }
    if ($null -ne $Registry -and $Key -match '^([^:]+):(.+)$') {
        $repoKey = $Matches[1]
        $ticketPart = $Matches[2]
        $rec = @(@($Registry.repos) | Where-Object { $_ -and [string]$_.key -ceq $repoKey }) | Select-Object -First 1
        if ($rec -and $rec.path) {
            $snap = Get-PqThrashRepoSnapshot -RepoKey $repoKey -RepoPath ([string]$rec.path)
            foreach ($ak in @(Get-PqThrashAliasKeys -Repo $repoKey -TicketId $ticketPart -Snap $snap)) {
                [void]$keysToClear.Add($ak)
            }
        }
    }

    $qState = Read-PqQuarantineState -Root $Root
    $hadStoredEntry = $false
    foreach ($ck in $keysToClear) {
        if ($qState.entries.Contains($ck)) { $hadStoredEntry = $true; break }
    }
    $wasQuarantined = $hadStoredEntry
    $wasThrashHeld = $false
    if ($null -ne $Registry) {
        try {
            $heldList = @(Get-PqThrashHeld -Registry $Registry -Now $Now -Root $Root)
            foreach ($h in $heldList) {
                if ($keysToClear.Contains([string]$h.key)) {
                    $wasThrashHeld = $true
                    if ([bool](Get-PqValue $h 'quarantined' $false)) { $wasQuarantined = $true }
                }
            }
        }
        catch { }
    }
    $qState = Read-PqQuarantineState -Root $Root
    $changed = $hadStoredEntry
    foreach ($ck in $keysToClear) {
        if ($qState.entries.Contains($ck)) {
            $qState.entries.Remove($ck)
            $changed = $true
        }
    }
    if ($changed -or $wasQuarantined -or $wasThrashHeld -or $Force) {
        $nowIso = $Now.ToString("yyyy-MM-dd'T'HH:mm:ss", [Globalization.CultureInfo]::InvariantCulture)
        foreach ($ck in $keysToClear) {
            $qState.released[$ck] = $nowIso
        }
        Write-PqQuarantineState -Root $Root -State $qState
        if ($changed -or $wasQuarantined -or $wasThrashHeld) { $changed = $true }
        if ((Test-SzaFunction Clear-PqSaid)) {
            foreach ($ck in $keysToClear) {
                $null = Clear-PqSaid 'thrash-said' $ck
            }
        }
    }
    return @{ ok = $true; changed = $changed; wasQuarantined = $wasQuarantined; wasThrashHeld = $wasThrashHeld }
}

function Get-PqThrashDropMark {
    param([string]$RepoKey, [string]$RepoPath, [string]$TicketId, [hashtable]$Snapshots = $null)
    if ($null -ne $Snapshots -and $Snapshots.ContainsKey($RepoKey)) {
        $snap = $Snapshots[$RepoKey]
        if ($null -ne $snap -and $snap.complete -and $snap.tickets.Contains($TicketId)) {
            return (Get-PqDropMark -RepoPath $RepoPath -TicketId $TicketId -Snapshot $snap)
        }
    }
    return (Get-PqDropMark -RepoPath $RepoPath -TicketId $TicketId)
}

function Get-PqThrashHeld {
    param([Parameter(Mandatory)]$Registry, [datetime]$Now = [datetime]::Now, [string]$Root, [hashtable]$Snapshots = $null)
    $held = [Collections.Generic.List[object]]::new()
    try {
        if (-not $Root) { $Root = Get-PqRoot }
        $byKey = @{}
        foreach ($r in @($Registry.repos)) { if ((Get-PqValue $r 'enabled' $false) -eq $true) { $byKey[[string]$r.key] = $r } }

        $qState = Read-PqQuarantineState -Root $Root
        $dirty = $false
        $alreadyHeld = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $repoSnaps = @{}
        $inv = [Globalization.CultureInfo]::InvariantCulture

        # 1. Existing persisted quarantine entries (never auto-expire; lifted only by owner spec edit, release, or closed/removed ticket).
        foreach ($k in @($qState.entries.Keys)) {
            $e = $qState.entries[$k]
            $eRepo = [string](Get-PqValue $e 'repo' '')
            $eId = [string](Get-PqValue $e 'id' '')
            if (-not $eRepo -or -not $eId -or -not $byKey.ContainsKey($eRepo)) { continue }
            $snap = Get-PqThrashRepoSnapshot -RepoKey $eRepo -RepoPath ([string]$byKey[$eRepo].path) -Snapshots $Snapshots -Cache $repoSnaps
            $curId = Resolve-PqThrashTicketId -Snap $snap -TicketId $eId
            if (-not $curId) {
                $qState.entries.Remove($k)
                $dirty = $true
                continue
            }
            $mark = Get-PqThrashDropMark -RepoKey $eRepo -RepoPath ([string]$byKey[$eRepo].path) -TicketId $curId -Snapshots $repoSnaps
            if ($null -eq $mark -or ($script:PqQuarantineClosedStatuses -ccontains [string](Get-PqValue $mark 'status' ''))) {
                $qState.entries.Remove($k)
                $dirty = $true
                continue
            }
            $curKey = "$eRepo`:$curId"
            $aliasKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            [void]$aliasKeys.Add($k)
            foreach ($ak in @(Get-PqThrashAliasKeys -Repo $eRepo -TicketId $curId -Snap $snap)) { [void]$aliasKeys.Add($ak) }
            $eNewest = [string](Get-PqValue $e 'newest' '')
            $cutoff = Get-PqReleasedCutoff -Released $qState.released -Keys ([string[]]@($aliasKeys))
            if ($cutoff -gt [datetime]::MinValue -and $cutoff -ge (ConvertTo-PqRowTime $eNewest)) {
                $qState.entries.Remove($k)
                if ($curKey -cne $k -and $qState.entries.Contains($curKey)) { $qState.entries.Remove($curKey) }
                $dirty = $true
                continue
            }
            $specFile = [string](Get-PqValue $mark 'specFile' '')
            $eHash = [string](Get-PqValue $e 'specHash' '')
            if (Test-PqSpecOwnerEdited -SpecFile $specFile -SinceIso $eNewest -StoredHash $eHash) {
                $fi = Get-SzaFileDoFileInfo -Path $specFile
                $written = if ($null -ne $fi -and $null -ne $fi.ModTimeUtc) { $fi.ModTimeUtc.ToLocalTime() } else { [IO.File]::GetLastWriteTime($specFile) } # native-guard: fallback when FileDO info gives no time
                $qState.entries.Remove($k)
                if ($curKey -cne $k -and $qState.entries.Contains($curKey)) { $qState.entries.Remove($curKey) }
                $qState.released[$curKey] = $written.ToString("yyyy-MM-dd'T'HH:mm:ss", $inv)
                $dirty = $true
                continue
            }
            if ($curKey -cne $k) {
                $qState.entries.Remove($k)
                if (-not $qState.entries.Contains($curKey)) {
                    $qState.entries[$curKey] = [ordered]@{
                        repo             = $eRepo
                        id               = $curId
                        reason           = [string](Get-PqValue $e 'reason' 'repeat-thrash')
                        passes           = [int](Get-PqValue $e 'passes' 0)
                        statuses         = [string[]]@(Get-PqValue $e 'statuses' @())
                        newest           = $eNewest
                        specHash         = $eHash
                        unmovedMinutes   = [double](Get-PqValue $e 'unmovedMinutes' 0)
                        noProgressStreak = [int](Get-PqValue $e 'noProgressStreak' 0)
                        thrashCount      = [int](Get-PqValue $e 'thrashCount' 0)
                        quarantinedAt    = [string](Get-PqValue $e 'quarantinedAt' '')
                    }
                }
                $dirty = $true
            }
            if (-not $alreadyHeld.Add($curKey)) { continue }
            $held.Add(@{
                key              = $curKey
                repo             = $eRepo
                id               = $curId
                passes           = [int](Get-PqValue $e 'passes' 0)
                statuses         = [string[]]@(Get-PqValue $e 'statuses' @())
                newest           = $eNewest
                quarantined      = $true
                reason           = [string](Get-PqValue $e 'reason' 'repeat-thrash')
                unmovedMinutes   = [double](Get-PqValue $e 'unmovedMinutes' 0)
                noProgressStreak = [int](Get-PqValue $e 'noProgressStreak' 0)
                thrashCount      = [int](Get-PqValue $e 'thrashCount' 0)
            })
        }

        # 2. Evaluate the 7-day window in runs.jsonl for new quarantine triggers and 24-hour stuck offers.
        $since7d = $Now.AddDays(-$script:PqQuarantineDays)
        $since24h = $Now.AddHours(-$script:PqOfferHours)
        $rows = @(Read-PqRecentRuns -Path (Join-Path $Root 'runs.jsonl') -Since $since7d -Until $Now)
        $minimumOffers = [Math]::Min($script:PqOfferLimit, $script:PqQuarantineNoProgressCount)
        $tickets = [ordered]@{}
        foreach ($row in $rows) {
            $props = $row.PSObject.Properties
            $pRepo = $props['repo']; $repo = if ($null -ne $pRepo -and $null -ne $pRepo.Value) { [string]$pRepo.Value } else { '' }
            $propId = $props['id']; $id = if ($null -ne $propId -and $null -ne $propId.Value) { [string]$propId.Value } else { '' }
            if (-not $id -or -not $byKey.ContainsKey($repo)) { continue }
            $snap = Get-PqThrashRepoSnapshot -RepoKey $repo -RepoPath ([string]$byKey[$repo].path) -Snapshots $Snapshots -Cache $repoSnaps
            $curId = Resolve-PqThrashTicketId -Snap $snap -TicketId $id
            if (-not $curId) { continue }
            if ($null -ne $snap -and $snap.complete -and $snap.tickets.Contains($curId)) {
                $st = [string]$snap.tickets[$curId].status
                if ($script:PqQuarantineClosedStatuses -ccontains $st) { continue }
            }
            $k = "$repo`:$curId"
            if ($alreadyHeld.Contains($k)) { continue }
            if (-not $tickets.Contains($k)) { $tickets[$k] = @{ repo = $repo; id = $curId; snap = $snap; rows = [Collections.Generic.List[object]]::new() } }
            $tickets[$k].rows.Add($row)
        }

        foreach ($k in @($tickets.Keys)) {
            $t = $tickets[$k]
            $tRowsList = $t.rows
            $aliasKeys = @(Get-PqThrashAliasKeys -Repo $t.repo -TicketId $t.id -Snap $t.snap)
            $cutoff = Get-PqReleasedCutoff -Released $qState.released -Keys $aliasKeys
            if ($cutoff -gt [datetime]::MinValue) {
                $filteredRows = [Collections.Generic.List[object]]::new($tRowsList.Count)
                foreach ($row in $tRowsList) {
                    $fp = $row.PSObject.Properties['finishedAt']
                    $rt = [datetime]::MinValue
                    if ($null -ne $fp -and $null -ne $fp.Value -and [datetime]::TryParse([string]$fp.Value, $inv, [Globalization.DateTimeStyles]::None, [ref]$rt) -and $rt -gt $cutoff) {
                        $filteredRows.Add($row)
                    }
                }
                $tRowsList = $filteredRows
            }
            if ($tRowsList.Count -eq 0) { continue }
            if ($tRowsList.Count -lt $minimumOffers) {
                # With too few rows for either streak, only the cumulative minutes rule can hold the ticket.
                # All positive minutes bound the unmoved subset, so fewer minutes cannot produce a hold.
                $totalMinutes = 0.0
                foreach ($row in $tRowsList) {
                    $mp = $row.PSObject.Properties['minutes']
                    $minutes = 0.0
                    if ($null -ne $mp -and $null -ne $mp.Value) { try { $minutes = [double]$mp.Value } catch { $minutes = 0.0 } }
                    if ($minutes -gt 0) { $totalMinutes += $minutes }
                }
                if ($totalMinutes -le $script:PqQuarantineUnmovedMinutes) { continue }
            }

            $eval = Get-PqQuarantineEval -Rows $tRowsList -Now $Now
            if ($null -ne $eval -and $eval.quarantined) {
                $mark = Get-PqThrashDropMark -RepoKey $t.repo -RepoPath ([string]$byKey[$t.repo].path) -TicketId $t.id -Snapshots $repoSnaps
                if ($null -ne $t.snap -and $t.snap.complete -and ($null -eq $mark -or ($script:PqQuarantineClosedStatuses -ccontains [string](Get-PqValue $mark 'status' '')))) { continue }
                $specFile = [string](Get-PqValue $mark 'specFile' '')
                $storedHash = $eval.newestSpecHash
                if (Test-PqSpecOwnerEdited -SpecFile $specFile -SinceIso $eval.newest -StoredHash $storedHash) {
                    $fi = Get-SzaFileDoFileInfo -Path $specFile
                    $written = if ($null -ne $fi -and $null -ne $fi.ModTimeUtc) { $fi.ModTimeUtc.ToLocalTime() } else { [IO.File]::GetLastWriteTime($specFile) } # native-guard: fallback when FileDO info gives no time
                    $qState.released[$k] = $written.ToString("yyyy-MM-dd'T'HH:mm:ss", $inv)
                    $dirty = $true
                    continue
                }
                $entryHash = if ($specFile) { Get-PqSpecOwnerHash -SpecPath $specFile } else { '' }
                if (-not $entryHash) { $entryHash = $storedHash }
                $qState.entries[$k] = [ordered]@{
                    repo             = $t.repo
                    id               = $t.id
                    reason           = $eval.reason
                    passes           = $eval.passes
                    statuses         = @($eval.statuses)
                    newest           = $eval.newest
                    specHash         = $entryHash
                    unmovedMinutes   = $eval.unmovedMinutes
                    noProgressStreak = $eval.noProgressStreak
                    thrashCount      = $eval.thrashCount
                    quarantinedAt    = $Now.ToString("yyyy-MM-dd'T'HH:mm:ss", $inv)
                }
                $dirty = $true
                $held.Add(@{
                    key              = $k
                    repo             = $t.repo
                    id               = $t.id
                    passes           = $eval.passes
                    statuses         = $eval.statuses
                    newest           = $eval.newest
                    quarantined      = $true
                    reason           = $eval.reason
                    unmovedMinutes   = $eval.unmovedMinutes
                    noProgressStreak = $eval.noProgressStreak
                    thrashCount      = $eval.thrashCount
                })
                continue
            }

            $rows24h = [Collections.Generic.List[object]]::new()
            foreach ($row in $tRowsList) {
                $fp = $row.PSObject.Properties['finishedAt']
                $rt = [datetime]::MinValue
                if ($null -ne $fp -and $null -ne $fp.Value -and [datetime]::TryParse([string]$fp.Value, $inv, [Globalization.DateTimeStyles]::None, [ref]$rt) -and $rt -ge $since24h) {
                    $rows24h.Add($row)
                }
            }
            if ($rows24h.Count -lt $script:PqOfferLimit) { continue }
            $stuck = Get-PqStuckOffers -Rows $rows24h
            if ($null -eq $stuck) { continue }
            $stuckHash = ''
            foreach ($r24 in ($rows24h | Sort-Object -Stable -Property @{ Expression = { ConvertTo-PqRowTime ([string](Get-PqValue $_ 'finishedAt' '')) } })) {
                if ([string](Get-PqValue $r24 'finishedAt' '') -ceq $stuck.newest) {
                    $stuckHash = [string](Get-PqValue $r24 'specHash' '')
                }
            }
            $mark = Get-PqThrashDropMark -RepoKey $t.repo -RepoPath ([string]$byKey[$t.repo].path) -TicketId $t.id -Snapshots $repoSnaps
            if ($null -ne $t.snap -and $t.snap.complete -and ($null -eq $mark -or ($script:PqQuarantineClosedStatuses -ccontains [string](Get-PqValue $mark 'status' '')))) { continue }
            $specFile = [string](Get-PqValue $mark 'specFile' '')
            if (Test-PqSpecOwnerEdited -SpecFile $specFile -SinceIso $stuck.newest -StoredHash $stuckHash) { continue }
            $held.Add(@{
                key              = $k
                repo             = $t.repo
                id               = $t.id
                passes           = $stuck.passes
                statuses         = $stuck.statuses
                newest           = $stuck.newest
                quarantined      = $false
                reason           = 'stuck-offers'
                unmovedMinutes   = 0
                noProgressStreak = 0
                thrashCount      = 1
            })
        }

        if ($dirty) { Write-PqQuarantineState -Root $Root -State $qState }
    }
    catch { }
    return @($held)
}
