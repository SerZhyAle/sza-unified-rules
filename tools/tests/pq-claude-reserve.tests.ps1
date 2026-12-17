#requires -Version 7.0
# Tests for canon ticket CANONR-0535 (TASK-FLOW 0.70): the share of the weekly Claude limit kept for the owner, and no opus
# on the subscription. Fast: no Claude and no second PowerShell is started - the probe is replaced by a stub after the
# libraries load. Touches only a throwaway portfolio root under the system temp directory (SZA_PORTFOLIO_ROOT points there
# while it runs), where the cache and a registry are written.
#
# Cases:
#   1  the reader: the rate_limit_event measured on 2026-12-17 reads as 72% and its reset; every other shape is named
#   2  registry: weeklyReservePercent and noOpus refused when malformed, accepted when valid
#   3  the verdict: off reads nothing; below the mark passes; at the mark stops until the reset; an unread figure never stops
#   4  the cache: five minutes, a failed read too, read again at once after the reset time
#   5  the pick: the reserve passes claude over (weeklyReserve) and the next provider takes the ticket; below the mark it does not
#   6  no opus: a route cut at the first opus row (aboveCeiling), a record with no routes refuses the level hard
#   7  the words and the wait: the summary names the reserve and the reset; the ticket waits for the reset when another provider is free
#   8  settings: Get/Set-PqAgentSettings carry both keys, refuse a bad value whole, keep the routes; the provider row of pq agents
#   9  the verb: the arguments of `pq reserve` and its status object (the two library functions pq.ps1 prints from)
param([switch]$KeepScratch)
$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$pqLib = Join-Path $harness 'portfolio/lib'
. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'agents.ps1')

# Stubs: the live passes of each agent and the pipeline form (no agent is launched here).
function Get-PqAgentLiveCount([Parameter(Mandatory)][string]$Name) { return 0 }
function Get-PqAgentPrompt {
    param([Parameter(Mandatory)]$Agent, [Parameter(Mandatory)][string]$RepoPath)
    return @{ ok = $true; template = $null; why = $null }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-reserve-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)
$origEnv = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = $scratch
$cacheFile = Join-Path (Join-Path $scratch 'run') 'claude-weekly.json'

# The probe stub: how many times it ran and what it answers.
$script:probeCalls = 0
$script:probeAnswer = $null
$script:PqClaudeWeeklyProbeOverride = { $script:probeCalls++; return $script:probeAnswer }
function Set-Probe($Used, [DateTimeOffset]$Reset, [string]$Why = '') {
    $script:probeCalls = 0
    if ($null -eq $Used) { $script:probeAnswer = @{ ok = $false; used = $null; resetsAt = $null; why = $Why } }
    else { $script:probeAnswer = @{ ok = $true; used = [double]$Used; resetsAt = $Reset; why = '' } }
}

$failed = 0
function Clear-WeeklyCache { if (Test-Path -LiteralPath $cacheFile) { Remove-Item -LiteralPath $cacheFile -Force } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    Clear-WeeklyCache
    $script:probeCalls = 0
    try { & $Body; Write-Host "PASS $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red }
}
function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Get-Why($Pick, [string]$From) { return (@($Pick.fallbacks | Where-Object { $_.from -ceq $From }) | ForEach-Object { $_.why }) -join ',' }

# The event a headless run printed on 2026-12-17 (one probe, exit 0, 2 s): 72% of the week, reset 2026-12-22 12:00 UTC.
$measured = '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1797940800,"rateLimitType":"seven_day","overageStatus":"rejected","overageDisabledReason":"out_of_credits","isUsingOverage":false,"unifiedWindows":{"seven_day":{"utilization":0.72,"resetsAt":1797940800,"status":"allowed"}},"usageScopes":{"others":{"264d05e766ec":{"utilization":0,"resets_at":1797940800,"at_limit":false}}},"fastWeeklyPace":{"utilization":0.72,"resetsAt":1797940800}},"uuid":"567269e2-f4e2-467d-b6dd-37b5fabe80a8","session_id":"387e7f30-b44f-419c-a2ea-60b09b891add","written_at":"2026-12-17T22:04:51.647Z"}'

$routes = @(
    [pscustomobject]@{ max = 2; model = 'haiku' }
    [pscustomobject]@{ max = 5; model = 'sonnet'; effort = 'high' }
    [pscustomobject]@{ max = 7; model = 'opus'; effort = 'medium' }
    [pscustomobject]@{ max = 9; model = 'opus'; effort = 'max' }
)
function New-Claude([int]$Reserve = 0, [bool]$NoOpus = $false, [bool]$WithRoutes = $true) {
    $r = [ordered]@{ name = 'claude'; command = 'claude'; maxParallel = 5; levels = @('light', 'medium', 'hard')
        modelByComplexity = [pscustomobject]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' } }
    if ($WithRoutes) { $r.routes = $routes }
    if ($Reserve -gt 0) { $r.weeklyReservePercent = $Reserve }
    if ($NoOpus) { $r.noOpus = $true }
    return [pscustomobject]$r
}
$api = [pscustomobject]@{ name = 'claude-api'; command = 'claude'; model = 'sonnet'; effort = 'high'; maxParallel = 2; costTier = 'metered' }
$zai = [pscustomobject]@{ name = 'zai'; command = 'claude'; model = 'glm'; effort = 'default'; maxParallel = 2; routes = @([pscustomobject]@{ max = 4 }) }
$future = [DateTimeOffset]::UtcNow.AddDays(3)

try {
    Test-Case '1 the reader' {
        $r = ConvertFrom-PqClaudeRateLimitStream -Text ("{`"type`":`"system`",`"subtype`":`"init`"}`n$measured`n{`"type`":`"result`",`"subtype`":`"success`"}`n")
        Assert-Eq $r.ok $true 'the measured event reads'
        Assert-Eq $r.used 72 'used'
        Assert-Eq $r.resetsAt.UtcDateTime.ToString('yyyy-MM-dd HH:mm') '2026-12-22 12:00' 'reset'
        Assert-Eq (ConvertFrom-PqClaudeRateLimitStream -Text '').why 'noEvent' 'empty output'
        Assert-Eq (ConvertFrom-PqClaudeRateLimitStream -Text '{"type":"result"}').why 'noEvent' 'no event'
        Assert-Eq (ConvertFrom-PqClaudeRateLimitStream -Text 'not json at all rate_limit_event').why 'noEvent' 'not JSON'
        $noWeek = '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"five_hour","unifiedWindows":{"five_hour":{"utilization":0.3,"resetsAt":1797940800}}}}'
        Assert-Eq (ConvertFrom-PqClaudeRateLimitStream -Text $noWeek).why 'noWeeklyWindow' 'only the 5-hour window'
        $spent = '{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"seven_day","resetsAt":1797940800}}'
        $s = ConvertFrom-PqClaudeRateLimitStream -Text $spent
        Assert-Eq $s.ok $true 'a spent week reads'
        Assert-Eq $s.used 100 'a spent week is 100%'
        $pct = '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":72,"resetsAt":1797940800}}}}'
        Assert-Eq (ConvertFrom-PqClaudeRateLimitStream -Text $pct).used 72 'a percentage already'
        $ms = '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":0.5,"resetsAt":1797940800000}}}}'
        Assert-Eq (ConvertFrom-PqClaudeRateLimitStream -Text $ms).resetsAt.UtcDateTime.Year 2026 'milliseconds read as milliseconds'
        $bad = '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":"x","resetsAt":"y"}}}}'
        Assert-Eq (ConvertFrom-PqClaudeRateLimitStream -Text $bad).why 'unreadable' 'garbage values'
    }

    Test-Case '2 registry' {
        $base = { param($a) [pscustomobject][ordered]@{ schemaVersion = '1.0'; repos = @(); agentOrder = @('claude'); agents = @($a) } }
        $codes = { param($a) (@((Test-PqRegistry -Registry (& $base $a)).errors) | ForEach-Object { "$($_.name)@$($_.where)" }) -join ' ' }
        foreach ($good in @(0, 1, 30, 95)) {
            $c = & $codes ([pscustomobject]@{ name = 'claude'; command = 'claude'; weeklyReservePercent = $good; noOpus = $true })
            if ($c -match 'AgentWeeklyReserveInvalid|AgentNoOpusInvalid') { throw "valid $good refused: $c" }
        }
        foreach ($bad in @(-1, 96, 30.5, 'x', '30', $true)) {
            $c = & $codes ([pscustomobject]@{ name = 'claude'; command = 'claude'; weeklyReservePercent = $bad })
            if ($c -notmatch 'AgentWeeklyReserveInvalid@agents\[0\]\.weeklyReservePercent') { throw "'$bad' not refused: $c" }
        }
        foreach ($bad in @('yes', 1, 'true')) {
            $c = & $codes ([pscustomobject]@{ name = 'claude'; command = 'claude'; noOpus = $bad })
            if ($c -notmatch 'AgentNoOpusInvalid@agents\[0\]\.noOpus') { throw "noOpus '$bad' not refused: $c" }
        }
        $json = '{"name":"claude","command":"claude","weeklyReservePercent":30,"noOpus":false}' | ConvertFrom-Json
        if ((& $codes $json) -match 'AgentWeeklyReserveInvalid|AgentNoOpusInvalid') { throw 'JSON values were refused' }
    }

    Test-Case '3 the verdict' {
        Set-Probe 72 $future
        $off = Get-PqWeeklyReserveVerdict -Agent (New-Claude 0)
        Assert-Eq $off.active $false 'off is inactive'
        Assert-Eq $script:probeCalls 0 'off reads nothing'
        Assert-Eq (Get-PqWeeklyReserveVerdict -Agent $api).active $false 'another agent is never read'
        $below = Get-PqWeeklyReserveVerdict -Agent (New-Claude 20)
        Assert-Eq $below.mark 80 'mark of a 20% reserve'
        Assert-Eq $below.blocked $false '72% is below the mark 80'
        Assert-Eq $below.used 72 'used'
        $at = Get-PqWeeklyReserveVerdict -Agent (New-Claude 28)
        Assert-Eq $at.blocked $true '72% is at the mark 72'
        Assert-Eq $at.until.ToUnixTimeSeconds() $future.ToUnixTimeSeconds() 'until is the reset time'
        Assert-Eq (Get-PqWeeklyReserveVerdict -Agent (New-Claude 30)).blocked $true '72% is above the mark 70'
        Assert-Eq (Get-PqWeeklyReserveVerdict -Agent (New-Claude 95)).mark 5 'a 95% reserve stops the robots at 5% used'
        Set-Probe $null $future 'timeout'
        Clear-WeeklyCache
        $unread = Get-PqWeeklyReserveVerdict -Agent (New-Claude 30)
        Assert-Eq $unread.blocked $false 'an unread figure never stops'
        Assert-Eq $unread.unread $true 'it says so'
        Assert-Eq $unread.why 'timeout' 'and why'
        Set-Probe 10 $future
        Clear-WeeklyCache
        $shown = Get-PqWeeklyReserveVerdict -Agent (New-Claude 0) -ReadFigure
        Assert-Eq $shown.used 10 'the status reads the figure with the reserve off'
        Assert-Eq $shown.blocked $false 'and never stops with it off'
    }

    Test-Case '4 the cache' {
        $t0 = [DateTimeOffset]::UtcNow
        Set-Probe 40 $t0.AddDays(2)
        $null = Get-PqClaudeWeekly -Now $t0
        Assert-Eq $script:probeCalls 1 'the first read probes'
        $b = Get-PqClaudeWeekly -Now $t0.AddMinutes(4)
        Assert-Eq $script:probeCalls 1 'a read inside five minutes is the cached one'
        Assert-Eq $b.used 40 'cached figure'
        $null = Get-PqClaudeWeekly -Now $t0.AddMinutes(6)
        Assert-Eq $script:probeCalls 2 'read again after five minutes'
        # The reset time has passed although the reading is two minutes old: read again at once.
        Clear-WeeklyCache
        Set-Probe 80 $t0.AddMinutes(1)
        $null = Get-PqClaudeWeekly -Now $t0
        $script:probeAnswer = @{ ok = $true; used = [double]3; resetsAt = $t0.AddDays(7); why = '' }
        $after = Get-PqClaudeWeekly -Now $t0.AddMinutes(2)
        Assert-Eq $script:probeCalls 2 'a reading whose reset has passed is read again'
        Assert-Eq $after.used 3 'the new week'
        # A failed read is kept five minutes too.
        Clear-WeeklyCache
        Set-Probe $null $t0 'timeout'
        $f = Get-PqClaudeWeekly -Now $t0
        Assert-Eq $f.ok $false 'failed read'
        $null = Get-PqClaudeWeekly -Now $t0.AddMinutes(3)
        Assert-Eq $script:probeCalls 1 'a broken CLI is not started at every ranking'
        $null = Get-PqClaudeWeekly -Now $t0.AddMinutes(6)
        Assert-Eq $script:probeCalls 2 'but it is tried again'
        # One probe at a time: a live marker means another worker is probing, a dead one is taken over.
        Clear-WeeklyCache
        Set-Probe 50 $t0.AddDays(2)
        $marker = Join-Path (Join-Path $scratch 'run') 'claude-weekly.probing'
        [IO.File]::WriteAllText($marker, 'x')
        $busy = Get-PqClaudeWeekly -Now $t0
        Assert-Eq $busy.why 'probing' 'a live marker'
        Assert-Eq $script:probeCalls 0 'no second probe'
        [IO.File]::SetLastWriteTimeUtc($marker, [DateTime]::UtcNow.AddMinutes(-5))
        $took = Get-PqClaudeWeekly -Now $t0
        Assert-Eq $took.ok $true 'a dead marker is taken over'
        Assert-Eq $script:probeCalls 1 'and probes'
        Assert-Eq ([IO.File]::Exists($marker)) $false 'the marker is released'
    }

    Test-Case '5 the pick' {
        Set-Probe 72 $future
        $only = [pscustomobject]@{ agents = @((New-Claude 30)); agentOrder = @('claude') }
        $p = Select-PqAgent -Registry $only -RepoPath $scratch -Level 'medium' -Score 4
        Assert-Eq $p.agent $null 'claude alone, 72% used, 30% kept'
        Assert-Eq (Get-Why $p 'claude') 'weeklyReserve' 'why'
        $fb = @($p.fallbacks)[0]
        Assert-Eq ([DateTimeOffset]::Parse($fb.until).ToUnixTimeSeconds()) $future.ToUnixTimeSeconds() 'the pass-over carries the reset time'
        Assert-Eq $fb.mark 70 'and the mark'
        $two = [pscustomobject]@{ agents = @((New-Claude 30), $api); agentOrder = @('claude', 'claude-api') }
        $p = Select-PqAgent -Registry $two -RepoPath $scratch -Level 'medium' -Score 4
        Assert-Eq $p.agent 'claude-api' 'the next provider of the order takes the ticket'
        Assert-Eq (Test-PqFallbackWhy 'weeklyReserve') $false 'not an agent.fallback reason'
        Assert-Eq @(Get-PqRankingFallbacks $p).Count 0 'nothing is recorded per ranking'
        Set-Probe 60 $future; Clear-WeeklyCache
        Assert-Eq (Select-PqAgent -Registry $only -RepoPath $scratch -Level 'medium' -Score 4).agent 'claude' '60% is below the mark 70'
        Set-Probe 99 $future; Clear-WeeklyCache
        $off = [pscustomobject]@{ agents = @((New-Claude 0)); agentOrder = @('claude') }
        Assert-Eq (Select-PqAgent -Registry $off -RepoPath $scratch -Level 'medium' -Score 4).agent 'claude' 'off: 99% changes nothing'
        Assert-Eq $script:probeCalls 0 'and nothing is read'
        Set-Probe $null $future 'timeout'; Clear-WeeklyCache
        Assert-Eq (Select-PqAgent -Registry $only -RepoPath $scratch -Level 'medium' -Score 4).agent 'claude' 'an unread figure never stops a pass'
        Set-Probe 72 ([DateTimeOffset]::UtcNow.AddMinutes(-1)); Clear-WeeklyCache
        Assert-Eq (Select-PqAgent -Registry $only -RepoPath $scratch -Level 'medium' -Score 4).agent 'claude' 'after the reset time the robots are back'
    }

    Test-Case '6 no opus' {
        $cl = New-Claude 0 $true
        Assert-Eq (Get-PqAgentCeiling $cl) 5 'ceiling without the opus rows'
        Assert-Eq (Get-PqAgentCeiling (New-Claude)) 9 'ceiling with them'
        $only = [pscustomobject]@{ agents = @($cl); agentOrder = @('claude') }
        $p = Select-PqAgent -Registry $only -RepoPath $scratch -Level 'medium' -Score 5
        Assert-Eq $p.agent 'claude' 'grade 5 still goes to sonnet'
        Assert-Eq $p.route.model 'sonnet' 'with its route'
        $p = Select-PqAgent -Registry $only -RepoPath $scratch -Level 'medium' -Score 6
        Assert-Eq (Get-Why $p 'claude') 'aboveCeiling' 'grade 6 would be opus'
        $p = Select-PqAgent -Registry $only -RepoPath $scratch -Level 'hard' -Score 8
        Assert-Eq $p.agent $null 'grade 8'
        $two = [pscustomobject]@{ agents = @($cl, $api); agentOrder = @('claude', 'claude-api') }
        Assert-Eq (Select-PqAgent -Registry $two -RepoPath $scratch -Level 'hard' -Score 8).agent 'claude-api' 'a hard ticket goes to the other provider'
        $on = [pscustomobject]@{ agents = @((New-Claude)); agentOrder = @('claude') }
        $p = Select-PqAgent -Registry $on -RepoPath $scratch -Level 'hard' -Score 8
        Assert-Eq $p.route.model 'opus' 'with noOpus off the opus route is there'
        $bare = New-Claude 0 $true $false
        $reg = [pscustomobject]@{ agents = @($bare); agentOrder = @('claude') }
        Assert-Eq (Get-Why (Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'hard' -Score 8) 'claude') 'levelNotAllowed' 'no routes: the level hard is refused'
        Assert-Eq (Select-PqAgent -Registry $reg -RepoPath $scratch -Level 'medium' -Score 5).agent 'claude' 'no routes: medium stays'
        $other = [pscustomobject]@{ name = 'zai'; command = 'claude'; model = 'glm'; effort = 'x'; noOpus = $true; routes = @([pscustomobject]@{ max = 9; model = 'opus' }) }
        Assert-Eq (Get-PqAgentCeiling $other) 9 'noOpus is read for claude only'
        $allOpus = [pscustomobject]@{ name = 'claude'; command = 'claude'; noOpus = $true; routes = @([pscustomobject]@{ max = 9; model = 'opus' }) }
        Assert-Eq (Get-PqAgentCeiling $allOpus) (-1) 'every row opus: none to take'
        Assert-Eq (Get-Why (Select-PqAgent -Registry ([pscustomobject]@{ agents = @($allOpus); agentOrder = @('claude') }) -RepoPath $scratch -Level 'light' -Score 1) 'claude') 'aboveCeiling' 'so even grade 1 is above it'
    }

    Test-Case '7 the words and the wait' {
        Set-Probe 72 $future
        $now = [DateTimeOffset]::UtcNow
        $mixed = [pscustomobject]@{ agents = @($zai, (New-Claude 30)); agentOrder = @('zai', 'claude') }
        $p = Select-PqAgent -Registry $mixed -RepoPath $scratch -Level 'hard' -Score 8
        Assert-Eq $p.agent $null 'zai is above its ceiling, claude is reserved'
        $line = Get-PqNoAgentSummary -Pick $p -Registry $mixed
        if (-not $line.Contains('claude: weekly reserve kept for the owner (30% - 72% of the week used, the robots stop at 70%), back at ')) { throw "summary: $line" }
        $h = Get-PqNoAgentHold -Pick $p -Registry $mixed -Now $now
        Assert-Eq $h.passOver $true 'zai is free for other work, so the ticket is passed over'
        if ([Math]::Abs(($h.until - $future.UtcDateTime).TotalSeconds) -gt 2) { throw "pass-over should last until the reset, got $($h.until)" }
        $only = [pscustomobject]@{ agents = @((New-Claude 30)); agentOrder = @('claude') }
        $p = Select-PqAgent -Registry $only -RepoPath $scratch -Level 'medium' -Score 4
        $h = Get-PqNoAgentHold -Pick $p -Registry $only -Now $now
        Assert-Eq $h.passOver $false 'with no other provider the ticket waits in place'
        $cut = [pscustomobject]@{ agents = @((New-Claude 0 $true)); agentOrder = @('claude') }
        $p = Select-PqAgent -Registry $cut -RepoPath $scratch -Level 'hard' -Score 8
        $line = Get-PqNoAgentSummary -Pick $p -Registry $cut
        if (-not $line.Contains('claude: grade 8 above its ceiling 5 (no opus)')) { throw "summary: $line" }
    }

    Test-Case '8 settings and the verb' {
        $file = Join-Path $scratch 'repos.json'
        $rec = [ordered]@{ name = 'claude'; command = 'claude'; argsTemplate = @('-p', '{prompt}'); maxParallel = 5; routes = $routes
            modelByComplexity = [ordered]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' } }
        $doc = [ordered]@{ schemaVersion = '1.0'; permissionMode = 'acceptEdits'; repos = @(); agentOrder = @('claude'); agents = @($rec) }
        [IO.File]::WriteAllText($file, ($doc | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
        $read = { (Read-PqRegistryForWrite $file).document }
        $first = (Get-PqAgentSettings -Registry (& $read)).agents | Where-Object { $_.name -ceq 'claude' }
        Assert-Eq $first.reservePercent 0 'default reserve'
        Assert-Eq $first.noOpus $false 'default noOpus'
        $r = Set-PqAgentSettings -Settings @{ reserve = @{ claude = @{ percent = 30; noOpus = $true } } } -RegistryPath $file
        Assert-Eq "$($r.ok)/$($r.changed)" 'True/True' "write: $($r.error) $($r.message)"
        $now = (& $read).agents[0]
        Assert-Eq $now.weeklyReservePercent 30 'written percent'
        Assert-Eq $now.noOpus $true 'written noOpus'
        Assert-Eq @($now.routes).Count 4 'the routes are kept'
        $again = Set-PqAgentSettings -Settings @{ reserve = @{ claude = @{ percent = 30; noOpus = $true } } } -RegistryPath $file
        Assert-Eq $again.changed $false 'the same settings change nothing'
        $null = Set-PqAgentSettings -Settings ('{"reserve":{"claude":{"percent":"25"}}}' | ConvertFrom-Json) -RegistryPath $file
        Assert-Eq (& $read).agents[0].weeklyReservePercent 25 'a numeric string is an integer'
        Assert-Eq (& $read).agents[0].noOpus $true 'a key the object leaves out is not touched'
        $before = [IO.File]::ReadAllText($file)
        $bad = Set-PqAgentSettings -Settings @{ reserve = @{ claude = @{ percent = 120 } } } -RegistryPath $file
        Assert-Eq $bad.ok $false 'out of range is refused'
        Assert-Eq $bad.error 'AgentWeeklyReserveInvalid' 'by name'
        Assert-Eq ([IO.File]::ReadAllText($file)) $before 'and nothing is written'
        Assert-Eq (Set-PqAgentSettings -Settings @{ reserve = @{ nope = @{ percent = 5 } } } -RegistryPath $file).error 'UnknownAgent' 'unknown agent'
        Set-Probe 72 $future; Clear-WeeklyCache
        $row = Get-PqProviderStatus -Registry (& $read) | Where-Object { $_.id -ceq 'anthropic' }
        Assert-Eq $row.reserve.percent 25 'the provider row carries the reserve'
        Assert-Eq $row.reserve.blocked $false '72% is below the mark 75'
        $null = Set-PqAgentSettings -Settings @{ reserve = @{ claude = @{ percent = 0; noOpus = $false } } } -RegistryPath $file
        $a = (& $read).agents[0]
        if ($a.PSObject.Properties['weeklyReservePercent'] -or $a.PSObject.Properties['noOpus']) { throw 'both keys should be gone after 0 / false' }
    }

    Test-Case '9 the verb' {
        # `pq reserve` reads its arguments and builds its status through two library functions, so the verb is proved here
        # without starting a second PowerShell (a `pq` start alone takes seconds).
        foreach ($ok in @(@('30', 30), @(' 30% ', 30), @('0', 0), @('off', 0), @('95', 95))) {
            $e = ConvertTo-PqReserveEdit -Percent $ok[0]
            Assert-Eq "$($e.ok)/$($e.edit.percent)" "True/$($ok[1])" "argument '$($ok[0])'"
        }
        foreach ($bad in @('96', '-1', 'x', '3.5', '30 %%')) {
            $e = ConvertTo-PqReserveEdit -Percent $bad
            Assert-Eq "$($e.ok)/$($e.error)" 'False/ReserveInvalid' "argument '$bad'"
        }
        Assert-Eq (ConvertTo-PqReserveEdit -Percent '').edit.Count 0 'no argument edits nothing'
        Assert-Eq (ConvertTo-PqReserveEdit -NoOpus 'on' -NoOpusGiven $true).edit.noOpus $true 'on'
        Assert-Eq (ConvertTo-PqReserveEdit -NoOpus 'OFF' -NoOpusGiven $true).edit.noOpus $false 'OFF'
        Assert-Eq (ConvertTo-PqReserveEdit -NoOpus 'maybe' -NoOpusGiven $true).error 'NoOpusInvalid' 'maybe'
        $both = ConvertTo-PqReserveEdit -Percent '30' -NoOpus 'on' -NoOpusGiven $true
        Assert-Eq "$($both.edit.percent)/$($both.edit.noOpus)" '30/True' 'both together'
        # The status: with the figure read, and with none (no CLI): unread never stops.
        Set-Probe 72 $future
        $s = Get-PqReserveStatus -Agent (New-Claude 30 $true)
        Assert-Eq "$($s.percent)/$($s.mark)/$($s.noOpus)/$($s.used)/$($s.blocked)/$($s.unread)" '30/70/True/72/True/False' 'status with the figure'
        Assert-Eq ([DateTimeOffset]::Parse($s.until).ToUnixTimeSeconds()) $future.ToUnixTimeSeconds() 'status reset time'
        Clear-WeeklyCache
        Set-Probe $null $future 'noCli'
        $u = Get-PqReserveStatus -Agent (New-Claude 30)
        Assert-Eq "$($u.blocked)/$($u.unread)/$($u.why)" 'False/True/noCli' 'status with no CLI'
        $o = Get-PqReserveStatus -Agent (New-Claude 0)
        Assert-Eq "$($o.percent)/$($o.blocked)" '0/False' 'status with the reserve off'
    }
}
finally {
    $script:PqClaudeWeeklyProbeOverride = $null
    $env:SZA_PORTFOLIO_ROOT = $origEnv
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}
if ($failed -gt 0) { Write-Host "$failed case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'all cases passed' -ForegroundColor Green
exit 0
