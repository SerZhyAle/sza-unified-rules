# The weekly limit of the signed-in Claude subscription and the reserve kept for the owner on it
# (TASK-FLOW 0.70 section 46; canon ticket CANONR-0535).
#
# Dot-sourced by agents.ps1 after paths.ps1, registry.ps1 and loop.ps1; defines functions only, prints nothing.
#
#   ConvertFrom-PqClaudeRateLimitStream -Text <stream-json output>
#       @{ ok; used; resetsAt; why }: the weekly window of the last `rate_limit_event` of a headless run. `used` is a
#       percentage 0-100, `resetsAt` a DateTimeOffset. why: noEvent, noWeeklyWindow or unreadable when ok is false.
#   Invoke-PqClaudeWeeklyProbe
#       one headless Claude Code turn on the signed-in subscription, read through the function above: @{ ok; used;
#       resetsAt; why } (why also noCli, timeout, launchFailed).
#   Get-PqClaudeWeekly [-Now <time>] [-MaxAgeMinutes <n>]
#       the same answer from a cache in the portfolio root (run\claude-weekly.json), kept five minutes - a failed read
#       too, so a broken CLI is not started at every ranking - and read again at once when its reset time has passed.
#       One process probes at a time; a worker that meets another's probe takes the cache as it is. @{ ok; used;
#       resetsAt; readAt; why }.
#   Get-PqWeeklyReserveVerdict -Agent <record> [-Now <time>]
#       the reserve test of Select-PqAgent: @{ active; reserve; mark; used; until; blocked; unread; why }. Active only for
#       the agent named `claude` whose weeklyReservePercent is above 0; blocked when the weekly figure is at or above the
#       mark (100 minus the reserve) and its reset time lies ahead; unread (never blocked) when no figure could be read.
#   Test-PqAgentNoOpus -Agent <record>
#       true for the agent `claude` whose noOpus is true.
#
# The source is Claude Code's own report: the `rate_limit_event` a headless run prints with --output-format stream-json,
# `rate_limit_info.unifiedWindows.seven_day` with `utilization` (a fraction, 0.72 = 72%) and `resetsAt` (unix seconds).
# Measured 2026-12-17: one probe, exit 0, 2 s, about $0.0007. The passes of the robots run plain `-p` text and never see it.

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

$script:PqWeeklyAgent = 'claude'
$script:PqWeeklyCacheMinutes = 5
$script:PqWeeklyProbeStaleSeconds = 90
# A test replaces the probe with a script block that answers @{ ok; used; resetsAt; why }.
$script:PqClaudeWeeklyProbeOverride = $null

function Test-PqAgentNoOpus($Agent) {
    if ($null -eq $Agent) { return $false }
    if ([string](Get-PqValue $Agent 'name' '') -cne $script:PqWeeklyAgent) { return $false }
    return ((Get-PqValue $Agent 'noOpus' $false) -eq $true)
}

function ConvertFrom-PqClaudeRateLimitStream {
    param([string]$Text)
    $bad = { param($why) @{ ok = $false; used = $null; resetsAt = $null; why = $why } }
    if ([string]::IsNullOrWhiteSpace($Text)) { return (& $bad 'noEvent') }
    $info = $null
    foreach ($line in ($Text -split "`r?`n")) {
        $t = $line.Trim()
        if (-not $t.StartsWith('{') -or $t.IndexOf('rate_limit_event', [StringComparison]::Ordinal) -lt 0) { continue }
        try { $obj = ConvertFrom-Json -InputObject $t -DateKind String } catch { continue }
        if ([string](Get-PqValue $obj 'type' '') -ceq 'rate_limit_event') {
            $found = Get-PqValue $obj 'rate_limit_info'
            if ($null -ne $found) { $info = $found }
        }
    }
    if ($null -eq $info) { return (& $bad 'noEvent') }
    $weekly = Get-PqValue (Get-PqValue $info 'unifiedWindows') 'seven_day'
    $util = $null
    $reset = $null
    if ($null -ne $weekly) {
        $util = Get-PqValue $weekly 'utilization'
        $reset = Get-PqValue $weekly 'resetsAt'
    }
    elseif ([string](Get-PqValue $info 'rateLimitType' '') -ceq 'seven_day') {
        # A run that reports only the window it is limited by: a spent week.
        $util = Get-PqValue $info 'utilization'
        if ($null -eq $util -and [string](Get-PqValue $info 'status' '') -ceq 'rejected') { $util = 1 }
        $reset = Get-PqValue $info 'resetsAt'
    }
    if ($null -eq $util -or $null -eq $reset) { return (& $bad 'noWeeklyWindow') }
    try {
        $u = [double]::Parse([string]$util, [Globalization.CultureInfo]::InvariantCulture)
        $r = [long]::Parse([string]$reset, [Globalization.CultureInfo]::InvariantCulture)
    }
    catch { return (& $bad 'unreadable') }
    # The event reports a fraction; a value above 1.5 can only be a percentage already.
    $used = if ($u -le 1.5) { $u * 100 } else { $u }
    $used = [Math]::Min(100.0, [Math]::Max(0.0, $used))
    try { $at = if ($r -gt 100000000000) { [DateTimeOffset]::FromUnixTimeMilliseconds($r) } else { [DateTimeOffset]::FromUnixTimeSeconds($r) } }
    catch { return (& $bad 'unreadable') }
    return @{ ok = $true; used = [Math]::Round($used, 1); resetsAt = $at; why = '' }
}

function Invoke-PqClaudeWeeklyProbe {
    param([int]$TimeoutSeconds = 60)
    if ($null -ne $script:PqClaudeWeeklyProbeOverride) { return (& $script:PqClaudeWeeklyProbeOverride) }
    $exe = Find-PqApplication 'claude'
    if (-not $exe) { return @{ ok = $false; used = $null; resetsAt = $null; why = 'noCli' } }
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $exe
    # ArgumentList, never a joined string: the empty values below must reach the CLI as real empty arguments.
    foreach ($a in @('-p', 'Reply with the single word: ready', '--output-format', 'stream-json', '--verbose', '--model', 'haiku',
            '--max-turns', '1', '--setting-sources', '', '--tools', '')) { $psi.ArgumentList.Add([string]$a) }
    # A neutral folder, so no repository's rules file loads; the subscription's own sign-in, never an API key or a
    # provider endpoint of the owner's environment: the probe must read the subscription's week, not spend credits.
    $psi.WorkingDirectory = [IO.Path]::GetTempPath()
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    foreach ($name in @($psi.Environment.Keys | Where-Object { $_ -match '^(ANTHROPIC_|CLAUDE_CODE_USE_)' })) { [void]$psi.Environment.Remove($name) }
    foreach ($name in @('SZA_PASS_PREAMBLE', 'SZA_PASS_RESULT', 'SZA_TICKET_SOURCE')) { [void]$psi.Environment.Remove($name) }
    $proc = $null
    try { $proc = [Diagnostics.Process]::Start($psi) }
    catch { return @{ ok = $false; used = $null; resetsAt = $null; why = 'launchFailed' } }
    try {
        $out = $proc.StandardOutput.ReadToEndAsync()
        $err = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
            try { $proc.Kill($true) } catch { }
            return @{ ok = $false; used = $null; resetsAt = $null; why = 'timeout' }
        }
        $proc.WaitForExit()
        [void]$err.Wait(2000)
        [void]$out.Wait(2000)
        return (ConvertFrom-PqClaudeRateLimitStream -Text ([string]$out.Result))
    }
    finally { $proc.Dispose() }
}

function Read-PqWeeklyCache([string]$File) {
    if (-not [IO.File]::Exists($File)) { return $null } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    $c = Read-PqState $File
    if ($null -eq $c) { return $null }
    try {
        $read = [DateTimeOffset]::FromUnixTimeSeconds([long](Get-PqValue $c 'readAtUnix' 0))
        $ok = ((Get-PqValue $c 'ok' $false) -eq $true)
        $reset = $null
        if ($ok) { $reset = [DateTimeOffset]::FromUnixTimeSeconds([long](Get-PqValue $c 'resetsAtUnix' 0)) }
        return @{ ok = $ok; used = $(if ($ok) { [double](Get-PqValue $c 'used' 0) } else { $null }); resetsAt = $reset; readAt = $read; why = [string](Get-PqValue $c 'why' '') }
    }
    catch { return $null }
}

function Get-PqClaudeWeekly {
    param([DateTimeOffset]$Now = [DateTimeOffset]::UtcNow, [int]$MaxAgeMinutes = $script:PqWeeklyCacheMinutes)
    $dir = Get-PqPath -Kind run
    $file = Join-Path $dir 'claude-weekly.json'
    $cache = Read-PqWeeklyCache $file
    $fresh = {
        param($c)
        if ($null -eq $c) { return $false }
        if (($Now - $c.readAt).TotalMinutes -ge $MaxAgeMinutes -or $c.readAt -gt $Now.AddMinutes(1)) { return $false }
        if ($c.ok -and $c.resetsAt -le $Now) { return $false }
        return $true
    }
    if (& $fresh $cache) { return $cache }
    if (-not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) { New-SzaFileDoDirectory -Path $dir -Permanent }
    # One probe at a time: the marker is created exclusively; one older than the probe's own limit is a dead probe's.
    $marker = Join-Path $dir 'claude-weekly.probing'
    $taken = $null
    for ($try = 0; $try -lt 2 -and $null -eq $taken; $try++) {
        # native-guard: the create-new marker is a handle held for the whole probe
        try { $taken = [IO.File]::Open($marker, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None) }
        catch {
            try {
                $markerInfo = Get-SzaFileDoFileInfo -Path $marker
                if ($null -eq $markerInfo) { continue }
                if ($null -ne $markerInfo.ModTimeUtc -and ([DateTime]::UtcNow - $markerInfo.ModTimeUtc).TotalSeconds -gt $script:PqWeeklyProbeStaleSeconds) { Remove-SzaFileDoItem -Path $marker -Permanent -NoUndo; continue }
            }
            catch { }
            break
        }
    }
    if ($null -eq $taken) {
        # Another worker is probing: its answer is a few seconds away, and this ranking does not wait for it.
        if ($null -ne $cache) { return $cache }
        return @{ ok = $false; used = $null; resetsAt = $null; readAt = $Now; why = 'probing' }
    }
    try {
        $r = Invoke-PqClaudeWeeklyProbe
        $ok = ((Get-PqValue $r 'ok' $false) -eq $true)
        $why = [string](Get-PqValue $r 'why' '')
        $row = [ordered]@{ ok = $ok; why = $why; readAtUnix = $Now.ToUnixTimeSeconds() }
        if ($ok) { $row.used = [double]$r.used; $row.resetsAtUnix = ([DateTimeOffset]$r.resetsAt).ToUnixTimeSeconds() }
        $tmp = "$file.$PID.tmp"
        Set-SzaFileDoText -Path $tmp -Content ($row | ConvertTo-Json -Compress) -Replace
        Move-SzaFileDoReplace -Source $tmp -Destination $file
        return @{ ok = $ok; used = $(if ($ok) { [double]$r.used } else { $null }); resetsAt = $(if ($ok) { [DateTimeOffset]$r.resetsAt } else { $null }); readAt = $Now; why = $why }
    }
    finally {
        $taken.Dispose()
        try { Remove-SzaFileDoItem -Path $marker -Permanent -NoUndo -IgnoreErrors } catch { }
    }
}

# The arguments of `pq reserve` as an edit of the record `claude`: @{ ok; edit; error; message }. -Percent is the text of the
# first argument (a whole number 0-95, an optional trailing %, or off), -NoOpus the text of -NoOpus (on or off) when -NoOpusGiven.
function ConvertTo-PqReserveEdit {
    param([string]$Percent, [string]$NoOpus, [bool]$NoOpusGiven = $false)
    $edit = [ordered]@{}
    if ($Percent -and $Percent.Trim()) {
        $t = $Percent.Trim()
        $n = 0
        if ($t -cin @('off', 'no')) { $n = 0 }
        elseif (-not [int]::TryParse($t.TrimEnd('%'), [Globalization.NumberStyles]::None, [Globalization.CultureInfo]::InvariantCulture, [ref]$n) -or $n -gt 95) {
            return @{ ok = $false; edit = $null; error = 'ReserveInvalid'; message = "reserve '$Percent' is not a whole number 0-95 (0 or off turns it off)" }
        }
        $edit.percent = $n
    }
    if ($NoOpusGiven) {
        $w = ([string]$NoOpus).Trim().ToLowerInvariant()
        if ($w -cin @('on', 'true', 'yes', '1')) { $edit.noOpus = $true }
        elseif ($w -cin @('off', 'false', 'no', '0')) { $edit.noOpus = $false }
        else { return @{ ok = $false; edit = $null; error = 'NoOpusInvalid'; message = "-NoOpus '$NoOpus' is not on or off" } }
    }
    return @{ ok = $true; edit = $edit; error = $null; message = $null }
}

# What `pq reserve` prints, as one object: the setting of the record, the weekly figure Claude Code reports (read even with
# the reserve off) and whether the robots are stopped.
function Get-PqReserveStatus {
    param($Agent, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    $v = Get-PqWeeklyReserveVerdict -Agent $Agent -Now $Now -ReadFigure
    return [ordered]@{
        percent = [int](Get-PqValue $Agent 'weeklyReservePercent' 0); mark = $v.mark; noOpus = (Test-PqAgentNoOpus $Agent)
        used = $v.used; until = $(if ($null -ne $v.until) { ([DateTimeOffset]$v.until).ToString('o') } else { $null })
        blocked = [bool]$v.blocked; unread = [bool]$v.unread; why = [string]$v.why
    }
}

function Get-PqWeeklyReserveVerdict {
    # -ReadFigure reads the weekly figure although the reserve is off, for the status the owner asks for (`pq reserve`);
    # such a verdict is still never `blocked`.
    param($Agent, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow, [switch]$ReadFigure)
    $v = [ordered]@{ active = $false; reserve = 0; mark = 100; used = $null; until = $null; blocked = $false; unread = $false; why = '' }
    if ($null -eq $Agent -or [string](Get-PqValue $Agent 'name' '') -cne $script:PqWeeklyAgent) { return $v }
    $reserve = 0
    if (-not [int]::TryParse([string](Get-PqValue $Agent 'weeklyReservePercent' 0), [ref]$reserve)) { $reserve = 0 }
    if ($reserve -le 0 -and -not $ReadFigure) { return $v }
    $v.active = ($reserve -gt 0)
    $v.reserve = [Math]::Max(0, [Math]::Min(95, $reserve))
    $v.mark = 100 - $v.reserve
    $w = Get-PqClaudeWeekly -Now $Now
    # An unreadable figure never stops a pass: today's behaviour stands and the line says why.
    if (-not $w.ok) { $v.unread = $true; $v.why = [string]$w.why; return $v }
    $v.used = $w.used
    $v.until = $w.resetsAt
    $v.blocked = ($v.active -and $w.used -ge $v.mark -and $w.resetsAt -gt $Now)
    return $v
}
