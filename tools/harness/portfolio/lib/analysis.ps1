# Telemetry analysis of the portfolio (TASK-FLOW rules 53-59; S0016 R44-R48, METRICS.md), the lean form: read-only views
# computed on demand from the run rows (<root>\runs.jsonl) and the event files, no state of their own.
#
# Dot-source this file after events.ps1 and registry.ps1; it defines functions only, sets no preference and prints nothing.
#
#   Get-PqWindow -Days <n>              @{ since; until; days } - the last n local days (n >= 1), ending now.
#   Read-PqRuns -Root -Since            the run rows (runs.jsonl) finished at or after Since, as objects.
#   Read-PqStandaloneRuns -Sources -Since
#                                       @{ rows; read; unreadable } - each registered repository's own R0 journal
#                                       (runs-mono.jsonl, TASK-FLOW rule 33) in the window, every row tagged repo and
#                                       outside = $true; Sources is @(@{ repo; path; why }), a why marking a source
#                                       that could not be resolved. An absent file is skipped, an
#                                       unparsable line dropped, an unreadable file listed in unreadable (S0037).
#   Read-PqWindowEvents -Root -Since    @{ events; bad; unsupported; gaps } merged over the UTC days the window touches, the
#                                       events from Since on.
#   Get-PqPercentile -Values -P         the p-th percentile (nearest rank) of numbers, or $null.
#   Get-PqRunStats -Runs                n, moved, ok, selfYield, crossAuditPass, crossAuditBounce, driftRequeue, okShare (self-yield, cross-audit and drift-requeue excluded), minutes p50 and p90.
#   Get-PqUsageFigures -Runs            tokens and list-price estimate (TASK-FLOW 0.20) summed by repository, model and outcome;
#                                       passes without usage, incomplete usage and unpriced passes are counted, never zero.
#   Get-PqReport -Root -Days [-Standalone <Sources>] [-Thresholds <registry analysis.thresholds>]
#                                       the report object: headline, outcome mix, ending statuses, the outsidePq block, splits by agent / model / complexity /
#                                       repository (a split prints only where n >= minSample, METRICS.md), waiting, occupancy,
#                                       resources, stops, intake, telemetry health, findings.
#   Get-PqFindings -Runs -Events -Gaps -Bad [-Thresholds]  (a threshold is named by its finding id, rule 41)
#                                       the open findings of the window, METRICS.md ids, severity first. Each: fid, severity,
#                                       target, text, value, threshold, evidence (event refs, up to 10).
#   Get-PqDispatchChurn -Events -Root   the report's dispatchChurn block (CANONR-1186): rank / pick / launch counters and ratios,
#                                       silent re-ranks, resource waits, collision skips, rank time, and the shared rank cache's
#                                       cumulative stats when <root>\run\rank-cache.json reads.
#   Get-PqTrace -Root -Repo -Id         one ticket's events in time order.
#   Compare-PqRuns -Runs -By            the same figures per value of a run-row field, in the order the values first appear, with
#                                       a plain verdict between the last two (better, worse, no evidence).
#   ConvertTo-PqRunCsv -Runs            the run rows as CSV text.
#
# The finding lifecycle events (finding.open, finding.close, finding.escalate) and the tickets of R46 (improve) are not built:
# a finding here is computed from the window each time it is asked for, nothing is filed, nothing is written.

# The walk PQ-THRASH01 shares with the loop's retry bound (TASK-FLOW 0.51 item D).
. (Join-Path $PSScriptRoot 'offer-limit.ps1')

$script:PqMinSample = 5

function Get-PqWindow([int]$Days = 7) {
    if ($Days -lt 1) { $Days = 1 }
    $until = [DateTime]::Now
    return @{ since = $until.AddDays(-$Days); until = $until; days = $Days }
}

function Read-PqRuns {
    param([Parameter(Mandatory)][string]$Root, [datetime]$Since = [datetime]::MinValue)
    return @(Read-PqRunFile -Path (Join-Path $Root 'runs.jsonl') -Since $Since)
}

function Read-PqStandaloneRuns {
    param($Sources, [datetime]$Since = [datetime]::MinValue)
    $result = [ordered]@{ rows = [Collections.Generic.List[object]]::new(); read = [Collections.Generic.List[string]]::new(); unreadable = [Collections.Generic.List[object]]::new() }
    foreach ($src in @($Sources)) {
        $key = [string](Get-PqValue $src 'repo' '')
        $why = [string](Get-PqValue $src 'why' '')
        $path = [string](Get-PqValue $src 'path' '')
        if ($why) { $result.unreadable.Add([ordered]@{ repo = $key; why = $why }); continue }
        if (-not $path -or -not [IO.File]::Exists($path)) { continue } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
        try { $rows = @(Read-PqRunFile -Path $path -Since $Since) }
        catch { $result.unreadable.Add([ordered]@{ repo = $key; why = $_.Exception.Message }); continue }
        $result.read.Add($key)
        foreach ($row in $rows) {
            if ($row -isnot [Management.Automation.PSCustomObject]) { continue }
            $row | Add-Member -NotePropertyName repo -NotePropertyValue $key -Force
            $row | Add-Member -NotePropertyName outside -NotePropertyValue $true -Force
            $result.rows.Add($row)
        }
    }
    return $result
}

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

function Read-PqRunFile {
    param([Parameter(Mandatory)][string]$Path, [datetime]$Since = [datetime]::MinValue)
    $rows = [Collections.Generic.List[object]]::new()
    if (-not [IO.File]::Exists($path)) { return @() } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    foreach ($line in (Get-SzaFileDoTextLines -Path $path)) {
                if (-not $line.Trim()) { continue }
                try { $row = ConvertFrom-Json -InputObject $line -DateKind String } catch { continue }
                $at = [datetime]::MinValue
                if ([datetime]::TryParse([string](Get-PqValue $row 'finishedAt' ''), [ref]$at) -and $at -lt $Since) { continue }
                $rows.Add($row)
    }
    return @($rows)
}

function Read-PqWindowEvents {
    param([Parameter(Mandatory)][string]$Root, [datetime]$Since = [datetime]::MinValue)
    $result = @{ events = [Collections.Generic.List[object]]::new(); bad = 0; unsupported = 0; gaps = [Collections.Generic.List[object]]::new() }
    $sinceUtc = $Since.ToUniversalTime()
    # Plain day files and the archived ones (TASK-FLOW 0.51 item F).
    foreach ($d in @(Get-PqLogDates -Root $Root)) {
        $day = [datetime]::ParseExact($d, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture).AddDays(1)
        if ($day -le $sinceUtc.Date) { continue }
        $m = Merge-PqDay -Root $Root -Date $d
        $result.bad += $m.bad
        $result.unsupported += $m.unsupported
        foreach ($g in $m.gaps) { $result.gaps.Add($g) }
        foreach ($e in $m.events) {
            $at = [datetime]::MinValue
            if ($Since -gt [datetime]::MinValue -and [datetime]::TryParse([string]$e.ts, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$at) -and $at -lt $sinceUtc) { continue }
            $result.events.Add($e)
        }
    }
    return $result
}

function Get-PqPercentile {
    param([double[]]$Values, [double]$P)
    $v = @($Values | Sort-Object)
    if ($v.Count -eq 0) { return $null }
    $rank = [int][Math]::Ceiling($P / 100.0 * $v.Count)
    return $v[[Math]::Min($v.Count, [Math]::Max(1, $rank)) - 1]
}

function Get-PqRunStats($Runs) {
    $rows = @($Runs)
    $moved = @($rows | Where-Object { (Get-PqValue $_ 'moved' $false) -eq $true }).Count
    $ok = @($rows | Where-Object { (Get-PqValue $_ 'outcome' '') -ceq 'ok' }).Count
    $selfYield = @($rows | Where-Object { (Get-PqValue $_ 'outcome' '') -ceq 'self-yield' }).Count
    $crossAuditPass = @($rows | Where-Object { (Get-PqValue $_ 'outcome' '') -ceq 'cross-audit-pass' }).Count
    $crossAuditBounce = @($rows | Where-Object { (Get-PqValue $_ 'outcome' '') -ceq 'cross-audit-bounce' }).Count
    $driftRequeue = @($rows | Where-Object { (Get-PqValue $_ 'outcome' '') -ceq 'drift-requeue' }).Count
    $neutral = @($rows | Where-Object {
        $o = [string](Get-PqValue $_ 'outcome' '')
        $pk = [string](Get-PqValue $_ 'passKind' '')
        ($o -ceq 'self-yield') -or ($o -cin @('drift-requeue', 'device-wait')) -or ($o -cin @('cross-audit-pass', 'cross-audit-bounce')) -or ($pk -ceq 'cross-audit')
    }).Count
    $judged = $rows.Count - $neutral
    $mins = @($rows | ForEach-Object { [double](Get-PqValue $_ 'minutes' 0) })
    return [ordered]@{
        n = $rows.Count; moved = $moved; ok = $ok; selfYield = $selfYield
        crossAuditPass = $crossAuditPass; crossAuditBounce = $crossAuditBounce; driftRequeue = $driftRequeue
        movedShare = $(if ($rows.Count) { [Math]::Round(100.0 * $moved / $rows.Count, 1) } else { $null })
        okShare = $(if ($judged -gt 0) { [Math]::Round(100.0 * $ok / $judged, 1) } else { $null })
        minutesP50 = (Get-PqPercentile $mins 50); minutesP90 = (Get-PqPercentile $mins 90)
    }
}

function Get-PqStatusFigures($Runs, $Events = $null) {
    $ended = [ordered]@{}
    $byAgent = [ordered]@{}
    $gates = [ordered]@{}
    foreach ($status in @('BlockQuestions', 'BlockNeedUserTest', 'BlockExternal', 'BlockByOtherTask', 'Implemented')) {
        $gates[$status] = [ordered]@{ entered = 0; left = 0; byActor = [ordered]@{} }
    }
    foreach ($row in @($Runs)) {
        $after = [string](Get-PqValue $row 'statusAfter' '')
        $agent = [string](Get-PqValue $row 'agent' '')
        if (-not $after) { $after = '(unknown)' }
        if (-not $agent) { $agent = '(unknown)' }
        if (-not $ended.Contains($after)) { $ended[$after] = 0 }
        $ended[$after]++
        if (-not $byAgent.Contains($agent)) { $byAgent[$agent] = [ordered]@{} }
        if (-not $byAgent[$agent].Contains($after)) { $byAgent[$agent][$after] = 0 }
        $byAgent[$agent][$after]++
    }
    $transitions = @($Events | Where-Object { $null -ne $_ -and [string](Get-PqValue $_ 'ev' '') -ceq 'ticket.transition' })
    if ($transitions.Count -gt 0) {
        $gatesSource = 'events'
        foreach ($e in $transitions) {
            $d = Get-PqValue $e 'd' $null
            $from = [string](Get-PqValue $d 'from' '')
            $to = [string](Get-PqValue $d 'to' '')
            $actor = [string](Get-PqValue $d 'actor' '')
            if (-not $actor) { $actor = 'unknown' }
            if (-not $from -or -not $to -or $from -ceq $to) { continue }
            if ($gates.Contains($to)) {
                $gates[$to].entered++
                if (-not $gates[$to].byActor.Contains($actor)) { $gates[$to].byActor[$actor] = [ordered]@{ entered = 0; left = 0 } }
                $gates[$to].byActor[$actor].entered++
            }
            if ($gates.Contains($from)) {
                $gates[$from].left++
                if (-not $gates[$from].byActor.Contains($actor)) { $gates[$from].byActor[$actor] = [ordered]@{ entered = 0; left = 0 } }
                $gates[$from].byActor[$actor].left++
            }
        }
    }
    else {
        $gatesSource = 'runs'
        foreach ($row in @($Runs)) {
            $before = [string](Get-PqValue $row 'statusBefore' '')
            $after = [string](Get-PqValue $row 'statusAfter' '')
            if (-not $after) { $after = '(unknown)' }
            # A missing endpoint cannot establish a transition.
            if (-not $before -or $after -eq '(unknown)' -or $before -ceq $after) { continue }
            if ($gates.Contains($after)) { $gates[$after].entered++ }
            if ($gates.Contains($before)) { $gates[$before].left++ }
        }
    }
    return [ordered]@{ ended = $ended; byAgent = $byAgent; gates = $gates; gatesSource = $gatesSource }
}

function Get-PqUsageFigures($Runs) {
    $new = { [ordered]@{ passes = 0; withUsage = 0; incomplete = 0; input = [int64]0; output = [int64]0; cacheRead = [int64]0; cacheWrite = [int64]0; costUsd = 0.0; priced = 0; unpriced = 0 } }
    $out = [ordered]@{ total = (& $new); byRepo = [ordered]@{}; byModel = [ordered]@{}; byOutcome = [ordered]@{} }
    foreach ($row in @($Runs)) {
        $u = Get-PqValue $row 'usage' $null
        $model = [string](Get-PqValue $u 'model' '')
        if (-not $model) { $model = [string](Get-PqValue $row 'model' '') }
        $keys = @(
            @($out.byRepo, [string](Get-PqValue $row 'repo' '')),
            @($out.byModel, $model),
            @($out.byOutcome, [string](Get-PqValue $row 'outcome' '')))
        $targets = @($out.total)
        foreach ($pair in $keys) {
            $k = if ($pair[1]) { $pair[1] } else { '(unknown)' }
            if (-not $pair[0].Contains($k)) { $pair[0][$k] = & $new }
            $targets += $pair[0][$k]
        }
        $c = Get-PqValue $row 'costUsd' $null
        foreach ($t in $targets) {
            $t.passes++
            if ($null -eq $u) { continue }
            $t.withUsage++
            if (-not [bool](Get-PqValue $u 'complete' $false)) { $t.incomplete++ }
            foreach ($f in @('input', 'output', 'cacheRead', 'cacheWrite')) { $t[$f] += [int64](Get-PqValue $u $f 0) }
            if ($null -eq $c) { $t.unpriced++ } else { $t.priced++; $t.costUsd += [double]$c }
        }
    }
    foreach ($t in @(@($out.total) + @($out.byRepo.Values) + @($out.byModel.Values) + @($out.byOutcome.Values))) { $t.costUsd = [Math]::Round($t.costUsd, 2) }
    return $out
}

function Group-PqRunsBy($Runs, [string]$Field) {
    $groups = [ordered]@{}
    foreach ($r in @($Runs)) {
        $k = [string](Get-PqValue $r $Field '')
        if (-not $k) { $k = '(none)' }
        if (-not $groups.Contains($k)) { $groups[$k] = [Collections.Generic.List[object]]::new() }
        $groups[$k].Add($r)
    }
    return $groups
}

function Get-PqEventRef($E) { return ('{0}#{1}' -f $E.ev, $E.seq) + $(if ($E.wr) { "@$($E.wr)" } else { '' }) }

# A finding threshold (rule 41 analysis.thresholds, S0082): the registry value named by the finding id when it is a
# number, else the METRICS.md default. A name the analysis does not use is ignored.
function Get-PqThreshold($Thresholds, [string]$Name, [double]$Default) {
    $v = Get-PqValue $Thresholds $Name
    if ($null -ne $v -and ($v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [decimal])) { return [double]$v }
    return $Default
}

# A guessed agent.hold whose until lies more than -CapHours after the event itself: a writer that did not cut its
# guess (TASK-FLOW 0.50). An event without a time, or with one that does not parse, is not one.
function Test-PqHoldOverCap($E, [double]$CapHours) {
    try {
        $d = Get-PqValue $E 'd'
        $until = [DateTimeOffset]::Parse([string](Get-PqValue $d 'until'))
        $from = [datetime]::Parse([string](Get-PqValue $E 'ts'), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal)
        return (($until - $from).TotalHours -gt $CapHours)
    }
    catch { return $false }
}

function Get-PqFindings {
    param($Runs, $Events, $Gaps, [int]$Bad = 0, $Thresholds = $null)
    $runs = @($Runs)
    $events = @($Events)
    $out = [Collections.Generic.List[object]]::new()
    $add = {
        param($fid, $sev, $target, $text, $value, $threshold, $evidence)
        $out.Add([ordered]@{ fid = $fid; severity = $sev; target = $target; text = $text; value = $value; threshold = $threshold; evidence = @($evidence | Select-Object -First 10) })
    }
    $of = { param($name) @($events | Where-Object { $_.ev -ceq $name }) }

    # PQ-RACE01: a claim lost, or a pass the runner could not claim.
    $lostEvents = @(& $of 'claim.lost')
    $lostRows = @($runs | Where-Object { (Get-PqValue $_ 'outcome' '') -cin @('claim-lost', 'claim-lost-before-launch') })
    $lost = $lostEvents.Count + $lostRows.Count
    if ($lost -gt 0) {
        $refs = @($lostEvents | ForEach-Object { Get-PqEventRef $_ }) + @($lostRows | ForEach-Object { "run $(Get-PqValue $_ 'repo' ''):$(Get-PqValue $_ 'id' '') $(Get-PqValue $_ 'pass' (Get-PqValue $_ 'finishedAt' ''))" })
        & $add 'PQ-RACE01' 'high' 'runner' "$lost claim(s) lost: two workers reached one ticket" $lost 1 $refs
    }

    # PQ-SAFE02: the cap of robot-filed tickets was reached.
    $capped = @(& $of 'intake.robotDraft' | Where-Object { (Get-PqValue $_.d 'capped' $false) -eq $true })
    if ($capped.Count -gt 0) { & $add 'PQ-SAFE02' 'low' 'owner' "the cap of robot-filed tickets was reached $($capped.Count) time(s)" $capped.Count 1 @($capped | ForEach-Object { Get-PqEventRef $_ }) }


    # PQ-LIMIT01: a guessed hold that ran longer than the cap - a writer that did not cut its guess (TASK-FLOW 0.50).
    $limitCapHours = Get-PqThreshold $Thresholds 'PQ-LIMIT01' 6
    $holds = @(& $of 'agent.hold' | Where-Object { (Get-PqValue $_.d 'resetSource' '') -ceq 'guessed' -and (Test-PqHoldOverCap $_ $limitCapHours) })
    if ($holds.Count -gt 0) { & $add 'PQ-LIMIT01' 'medium' 'runner' "$($holds.Count) guessed hold(s) longer than $limitCapHours h" $holds.Count 1 @($holds | ForEach-Object { Get-PqEventRef $_ }) }

    # PQ-THRASH01: a ticket whose offers in the window advanced nothing (the walk of the loop's retry bound,
    # offer-limit.ps1), and the loop's own ticket.thrash.
    $thr = @(& $of 'ticket.thrash')
    $byTicket = @{}
    foreach ($r in $runs) { $k = "$(Get-PqValue $r 'repo' ''):$(Get-PqValue $r 'id' '')"; if (-not $byTicket.ContainsKey($k)) { $byTicket[$k] = [Collections.Generic.List[object]]::new() }; $byTicket[$k].Add($r) }
    $thrashMin = [int](Get-PqThreshold $Thresholds 'PQ-THRASH01' $script:PqOfferLimit)
    $stuck = @($byTicket.Keys | Where-Object { $null -ne (Get-PqStuckOffers -Rows $byTicket[$_] -Min $thrashMin) } | Sort-Object)
    if ($thr.Count -gt 0 -or $stuck.Count -gt 0) {
        $stuckList = if ($stuck.Count -gt 0) { " ($($stuck -join ', '))" } else { '' }
        & $add 'PQ-THRASH01' 'medium' 'skill' "$($stuck.Count) ticket(s) offered $thrashMin+ times with no net advance$stuckList; $($thr.Count) held back by the loop" ($stuck.Count + $thr.Count) $thrashMin @($thr | ForEach-Object { Get-PqEventRef $_ })
    }

    # PQ-RES03: a ticket that waited for a resource token for half an hour or more.
    $waits = @(& $of 'resource.wait')
    $resMin = Get-PqThreshold $Thresholds 'PQ-RES03' 30
    $longWait = @($waits | Group-Object { "$($_.repo):$($_.id)" } | Where-Object {
            $ts = @($_.Group | ForEach-Object { [datetime]::Parse([string]$_.ts, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) })
            ($ts | Measure-Object -Maximum).Maximum - ($ts | Measure-Object -Minimum).Minimum -ge [timespan]::FromMinutes($resMin)
        })
    if ($longWait.Count -gt 0) { & $add 'PQ-RES03' 'medium' 'runner' "$($longWait.Count) ticket(s) waited 30+ minutes for a build or emulator token ($(@($longWait | ForEach-Object Name) -join ', '))" $longWait.Count $resMin @($waits | ForEach-Object { Get-PqEventRef $_ }) }


    # PQ-XREPO01: a cycle among cross-repository blockers.
    $cyc = @(& $of 'xrepo.cycle')
    if ($cyc.Count -gt 0) { & $add 'PQ-XREPO01' 'medium' 'owner' "$($cyc.Count) cross-repository blocker cycle(s)" $cyc.Count 1 @($cyc | ForEach-Object { Get-PqEventRef $_ }) }

    # PQ-DATA01: the log itself - a gap in seq, an error, an unparsable line, or unhandled run.error.
    $logErr = @(& $of 'log.error')
    $runErr = @(& $of 'run.error' | Where-Object { (Get-PqValue $_.d 'stage' '') -cne 'provider-pause' })
    $unexplained = @(@($Gaps) | Where-Object { (Get-PqValue $_ 'explained' $true) -eq $false })
    if ($logErr.Count -gt 0 -or $runErr.Count -gt 0 -or $unexplained.Count -gt 0 -or $Bad -gt 0) {
        $parts = [Collections.Generic.List[string]]::new()
        if ($logErr.Count -gt 0) { $parts.Add("$($logErr.Count) log.error") }
        if ($runErr.Count -gt 0) { $parts.Add("$($runErr.Count) run.error") }
        if ($unexplained.Count -gt 0) { $parts.Add("$($unexplained.Count) unexplained seq gap(s)") }
        if ($Bad -gt 0) { $parts.Add("$Bad unparsable line(s)") }
        $evRefs = @($logErr + $runErr | ForEach-Object { Get-PqEventRef $_ })
        & $add 'PQ-DATA01' 'high' 'runner' ("log health: " + ($parts -join ', ')) ($logErr.Count + $runErr.Count + $unexplained.Count + $Bad) 1 $evRefs
    }

    # PQ-COST02: `light` that needed 3+ passes in over 30 % of its tickets (at least five tickets).
    $light = @($runs | Where-Object { (Get-PqValue $_ 'complexity' '') -ceq 'light' } | Group-Object { "$(Get-PqValue $_ 'repo' ''):$(Get-PqValue $_ 'id' '')" })
    if ($light.Count -ge $script:PqMinSample) {
        $many = @($light | Where-Object { $_.Count -ge 3 }).Count
        $share = [Math]::Round(100.0 * $many / $light.Count, 1)
        $costMax = Get-PqThreshold $Thresholds 'PQ-COST02' 30
        if ($share -gt $costMax) { & $add 'PQ-COST02' 'medium' 'canon' "$share % of light tickets needed 3+ passes ($many of $($light.Count)): the level is set too low" $share $costMax @() }
    }

    # PQ-ADOPT01: a repository whose ok share is 25 points under the portfolio median (n >= 20 in it; self-yield-only repos skipped).
    $byRepo = Group-PqRunsBy $runs 'repo'
    $shares = @($byRepo.Keys | Where-Object { $byRepo[$_].Count -ge 20 } | ForEach-Object { @{ repo = $_; share = (Get-PqRunStats $byRepo[$_]).okShare } } | Where-Object { $null -ne $_.share })
    if ($shares.Count -ge 2) {
        $median = Get-PqPercentile @($shares | ForEach-Object { [double]$_.share }) 50
        $adoptGap = Get-PqThreshold $Thresholds 'PQ-ADOPT01' 25
        foreach ($s in $shares) {
            if ($median - [double]$s.share -ge $adoptGap) { & $add 'PQ-ADOPT01' 'medium' 'canon' "$($s.repo): ok share $($s.share) % against a portfolio median of $median %" $s.share $adoptGap @() }
        }
    }

    $order = @{ high = 0; medium = 1; low = 2 }
    return @($out | Sort-Object { $order[[string]$_.severity] }, { [string]$_.fid })
}

function Get-PqDispatchChurn {
    param($Events, [string]$Root = '')
    $n = @{ ranks = 0; picks = 0; launches = 0; silent = 0; waits = 0; collisions = 0; timed = 0 }
    $msTotal = [int64]0
    $pending = @{} # worker -> a pick that has neither taken a resource nor launched yet
    foreach ($e in @($Events)) {
        if ($null -eq $e) { continue }
        $ev = [string](Get-PqValue $e 'ev' '')
        $worker = [string](Get-PqValue $e 'worker' '')
        if (-not $worker) { $worker = [string](Get-PqValue $e 'wr' '') }
        switch -CaseSensitive ($ev) {
            'rank.result' {
                $n.ranks++
                $ms = Get-PqValue (Get-PqValue $e 'd' $null) 'ms' $null
                if ($null -ne $ms) { $n.timed++; $msTotal += [int64]$ms }
                if ($pending.ContainsKey($worker)) { $n.silent++; $pending.Remove($worker) }
            }
            'dispatch.pick' { $n.picks++; $pending[$worker] = $true }
            'pass.launch' { $n.launches++; $pending.Remove($worker) }
            'resource.acquire' { $pending.Remove($worker) }
            'resource.wait' { $n.waits++ }
            'dispatch.skip' { if ([string](Get-PqValue (Get-PqValue $e 'd' $null) 'why' '') -cin @('maxWorkers', 'leased')) { $n.collisions++ } }
        }
    }
    $out = [ordered]@{
        ranks = $n.ranks; picks = $n.picks; launches = $n.launches
        ranksPerLaunch = $(if ($n.launches) { [Math]::Round($n.ranks / $n.launches, 2) } else { $null })
        picksPerLaunch = $(if ($n.launches) { [Math]::Round($n.picks / $n.launches, 2) } else { $null })
        silentPickReranks = $n.silent; resourceWaits = $n.waits; collisionSkips = $n.collisions
        rankMsTotal = $msTotal
        rankMsAvg = $(if ($n.timed) { [Math]::Round($msTotal / $n.timed, 1) } else { $null })
    }
    $cache = if ($Root) { Join-Path $Root 'run\rank-cache.json' } else { '' }
    if ($cache -and [IO.File]::Exists($cache)) { # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
        try {
            $doc = ConvertFrom-Json -InputObject (@(Get-SzaFileDoTextLines -Path $cache) -join "`n") -DateKind String
            $stats = Get-PqValue $doc 'stats' $null
            if ($null -ne $stats) {
                $snap = [ordered]@{}
                foreach ($f in @('hits', 'misses', 'staleInvalidations', 'reservations')) { $snap[$f] = [int](Get-PqValue $stats $f 0) }
                $out.rankCache = $snap
            }
        }
        catch { } # a torn or foreign file only drops the optional snapshot
    }
    return $out
}

function Get-PqReport {
    param([Parameter(Mandatory)][string]$Root, [int]$Days = 7, $Standalone = @(), $Thresholds = $null)
    $w = Get-PqWindow $Days
    $runs = @(Read-PqRuns -Root $Root -Since $w.since)
    $mono = Read-PqStandaloneRuns -Sources $Standalone -Since $w.since
    $ev = Read-PqWindowEvents -Root $Root -Since $w.since
    $events = @($ev.events)
    $count = { param($name) @($events | Where-Object { $_.ev -ceq $name }).Count }
    $report = [ordered]@{
        window = [ordered]@{ since = $w.since.ToString('s'); until = $w.until.ToString('s'); days = $w.days; minSample = $script:PqMinSample }
        headline = Get-PqRunStats $runs
    }
    $report.headline.hours = [Math]::Round((@($runs | ForEach-Object { [double](Get-PqValue $_ 'minutes' 0) }) | Measure-Object -Sum).Sum / 60.0, 2)
    $outcomes = [ordered]@{}
    foreach ($g in @($runs | Group-Object { [string](Get-PqValue $_ 'outcome' 'unknown') } | Sort-Object Count -Descending)) { $outcomes[$g.Name] = $g.Count }
    $report.outcomes = $outcomes
    $report.statuses = Get-PqStatusFigures -Runs $runs -Events $events
    $report.usage = Get-PqUsageFigures $runs
    # S0037: a repository's own R0 runs, outside pq - kept apart so the pq figures above stay pq's alone.
    $monoRows = @($mono.rows)
    $monoGroups = Group-PqRunsBy $monoRows 'repo'
    $monoByRepo = [ordered]@{}
    foreach ($k in @($monoGroups.Keys)) { $monoByRepo[$k] = Get-PqRunStats @($monoGroups[$k]) }
    $report.outsidePq = [ordered]@{
        source = 'runs-mono.jsonl'; headline = Get-PqRunStats $monoRows; byRepo = $monoByRepo
        statuses = Get-PqStatusFigures $monoRows; read = @($mono.read); unreadable = @($mono.unreadable)
    }
    foreach ($field in @('agent', 'model', 'complexity', 'repo')) {
        $split = [ordered]@{}
        foreach ($k in @((Group-PqRunsBy $runs $field).Keys)) {
            $rows = @((Group-PqRunsBy $runs $field)[$k])
            $split[$k] = if ($rows.Count -ge $script:PqMinSample) { Get-PqRunStats $rows } else { [ordered]@{ n = $rows.Count; note = 'n too small' } }
        }
        $report["by_$field"] = $split
    }
    $pollSum = @($events | Where-Object { $_.ev -ceq 'poll.summary' })
    $report.waiting = [ordered]@{
        waits = (& $count 'wait.enter'); pollChanges = (& $count 'poll.change')
        polls = [int](($pollSum | ForEach-Object { [int](Get-PqValue $_.d 'polls' 0) } | Measure-Object -Sum).Sum)
        reranks = [int](($pollSum | ForEach-Object { [int](Get-PqValue $_.d 'reranks' 0) } | Measure-Object -Sum).Sum)
        skippedUnchanged = [int](($pollSum | ForEach-Object { [int](Get-PqValue $_.d 'skippedUnchanged' 0) } | Measure-Object -Sum).Sum)
    }
    $occ = [ordered]@{}
    foreach ($g in @($events | Where-Object { $_.ev -ceq 'repo.occupied' } | Group-Object repo)) { $occ[$g.Name] = $g.Count }
    $report.occupied = $occ
    $report.resources = [ordered]@{ acquired = (& $count 'resource.acquire'); waited = (& $count 'resource.wait'); deviceSkipped = @($events | Where-Object { $_.ev -ceq 'dispatch.skip' -and (Get-PqValue $_.d 'why' '') -ceq 'deviceLevel' }).Count }
    $stops = [ordered]@{}
    foreach ($g in @($events | Where-Object { $_.ev -ceq 'run.stop' } | Group-Object { "$(Get-PqValue $_.d 'level' '?') ($(Get-PqValue $_.d 'reason' '?'))" })) { $stops[$g.Name] = $g.Count }
    $report.stops = $stops
    $report.dispatchChurn = Get-PqDispatchChurn -Events $events -Root $Root
    $actions = @($events | Where-Object { $_.ev -ceq 'intake.robotThrottle' } | ForEach-Object { Get-PqValue $_.d 'action' })
    $report.intake = [ordered]@{
        robotFiled = (& $count 'intake.robotDraft')
        capped = @($events | Where-Object { $_.ev -ceq 'intake.robotDraft' -and (Get-PqValue $_.d 'capped' $false) -eq $true }).Count
        throttled = @($actions -ceq 'throttled').Count
        criticalExempt = @($actions -ceq 'exempt').Count
    }
    $report.limits = [ordered]@{ passLimits = (& $count 'pass.limit'); holds = (& $count 'agent.hold'); resumes = (& $count 'agent.resume'); fallbacks = (& $count 'agent.fallback') }
    $runErrCount = @($events | Where-Object { $_.ev -ceq 'run.error' -and (Get-PqValue $_.d 'stage' '') -cne 'provider-pause' }).Count
    $report.telemetry = [ordered]@{ events = $events.Count; logErrors = (& $count 'log.error'); runErrors = $runErrCount; seqGaps = @($ev.gaps).Count; unparsable = $ev.bad; unsupported = $ev.unsupported }
    $timings = @(Read-PqCommandTimings -Root $Root -Since $w.since)
    $report.commandTimings = Get-PqCommandTimingSummary -Timings $timings -Top 3
    $report.findings = @(Get-PqFindings -Runs $runs -Events $events -Gaps $ev.gaps -Bad $ev.bad -Thresholds $Thresholds)
    return $report
}

function Read-PqCommandTimings {
    param([Parameter(Mandatory)][string]$Root, [datetime]$Since = [datetime]::MinValue)
    $path = Join-Path $Root 'cmd-timings.jsonl'
    if (-not (Test-SzaFileDoPath -Path $path -PathType Leaf -DotNet)) { return @() }
    $sinceUtc = $Since.ToUniversalTime()
    $rows = [Collections.Generic.List[object]]::new()
    foreach ($line in (Get-SzaFileDoTextLines -Path $path)) {
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                try { $row = ConvertFrom-Json -InputObject $line -DateKind String } catch { continue }
                $cmd = [string](Get-PqValue $row 'cmd' '')
                if (-not $cmd) { continue }
                $at = [datetime]::MinValue
                if ($Since -gt [datetime]::MinValue -and
                    [datetime]::TryParse([string](Get-PqValue $row 'ts' ''), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$at) -and
                    $at -lt $sinceUtc) { continue }
                $rows.Add($row)
    }
    return @($rows)
}

function Get-PqCommandTimingSummary {
    param($Timings, [int]$Top = 3)
    $rows = @($Timings | Where-Object { $null -ne $_ })
    if ($rows.Count -eq 0) {
        return [ordered]@{ totalCalls = 0; commands = @(); slowest = @() }
    }
    $byCmd = @{}
    foreach ($r in $rows) {
        $cmd = [string](Get-PqValue $r 'cmd' '')
        if (-not $cmd) { continue }
        if (-not $byCmd.ContainsKey($cmd)) { $byCmd[$cmd] = [Collections.Generic.List[double]]::new() }
        $byCmd[$cmd].Add([double](Get-PqValue $r 'ms' 0))
    }
    $stats = [Collections.Generic.List[object]]::new()
    foreach ($cmd in $byCmd.Keys) {
        $vals = @($byCmd[$cmd])
        $sum = 0.0
        $max = 0.0
        foreach ($v in $vals) {
            $sum += $v
            if ($v -gt $max) { $max = $v }
        }
        $stats.Add([ordered]@{
            cmd      = $cmd
            count    = $vals.Count
            avgMs    = [Math]::Round($sum / $vals.Count, 1)
            p50Ms    = (Get-PqPercentile $vals 50)
            p90Ms    = (Get-PqPercentile $vals 90)
            maxMs    = [Math]::Round($max, 1)
            totalSec = [Math]::Round($sum / 1000.0, 2)
        })
    }
    $ordered = @($stats | Sort-Object -Property @{ Expression = { [double]$_.avgMs }; Descending = $true }, @{ Expression = { [double]$_.p90Ms }; Descending = $true }, @{ Expression = { [int]$_.count }; Descending = $true }, @{ Expression = { [string]$_.cmd }; Descending = $false })
    return [ordered]@{
        totalCalls = $rows.Count
        commands   = $ordered
        slowest    = @($ordered | Select-Object -First $Top)
    }
}

function Get-PqTrace {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Id)
    $ev = Read-PqWindowEvents -Root $Root
    return @($ev.events | Where-Object { $_.repo -ceq $Repo -and $_.id -ceq $Id })
}

function Compare-PqRuns {
    param($Runs, [Parameter(Mandatory)][string]$By)
    $groups = Group-PqRunsBy $Runs $By
    $rows = [Collections.Generic.List[object]]::new()
    foreach ($k in @($groups.Keys)) {
        $s = Get-PqRunStats $groups[$k]
        $rows.Add([ordered]@{ value = $k; n = $s.n; okShare = $s.okShare; movedShare = $s.movedShare; minutesP50 = $s.minutesP50 })
    }
    $verdict = 'no evidence'
    if ($rows.Count -ge 2) {
        $a = $rows[$rows.Count - 2]
        $b = $rows[$rows.Count - 1]
        if ($a.n -ge $script:PqMinSample -and $b.n -ge $script:PqMinSample) {
            if ($null -eq $a.okShare -or $null -eq $b.okShare) {
                $verdict = 'no evidence'
            }
            else {
                $diff = [double]$b.okShare - [double]$a.okShare
                $verdict = if ($diff -ge 15) { 'better' } elseif ($diff -le -15) { 'worse' } else { 'no evidence' }
            }
        }
        else { $verdict = "no evidence (n under $($script:PqMinSample))" }
    }
    return [ordered]@{ by = $By; groups = @($rows); verdict = $verdict; from = $(if ($rows.Count -ge 2) { $rows[$rows.Count - 2].value } else { $null }); to = $(if ($rows.Count) { $rows[$rows.Count - 1].value } else { $null }) }
}

function ConvertTo-PqRunCsv($Runs) {
    $cols = @('finishedAt', 'run', 'pass', 'repo', 'id', 'agent', 'model', 'complexity', 'statusBefore', 'statusAfter', 'moved', 'outcome', 'exitCode', 'minutes', 'canon', 'plugin', 'registryHash', 'profileHash')
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add(($cols -join ','))
    foreach ($r in @($Runs)) {
        $lines.Add((@($cols | ForEach-Object {
                        $v = [string](Get-PqValue $r $_ '')
                        if ($v -match '[",\r\n]') { '"' + $v.Replace('"', '""') + '"' } else { $v }
                    }) -join ','))
    }
    return ($lines -join "`n")
}
