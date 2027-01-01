# Client of the resident ticket store (pqtickets serve). Dot-source it.
#
# Every call returns $null when the program does not answer, is turned off (SZA_TICKET_ENGINE=off) or answers with an
# error, so a caller falls back to its present way. When the program is not running nothing waits longer than 100 ms.

$script:SzaTicketPipe = $null
$script:SzaTicketReader = $null
$script:SzaTicketCall = 0
# The way in use (program|files|off), when the program is tried again, and the change number of the last status wait.
# The next try comes 15 s after a first failure and twice as late after each further one, up to five minutes: until
# then the caller asks by processes, and a program that only replaced itself answers again within seconds.
$script:SzaTicketWay = ''
$script:SzaTicketRetryAt = [datetime]::MinValue
$script:SzaTicketRetrySeconds = 15
$script:SzaTicketSeen = $null
# Why the last call gave $null, and whether the program may have carried the request out all the same.
$script:SzaTicketFault = ''
$script:SzaTicketTaken = $false

function Get-SzaTicketPortfolioRoot {
    $root = $env:SZA_PORTFOLIO_ROOT
    if ([string]::IsNullOrWhiteSpace($root)) { $root = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.sza/portfolio' }
    return [IO.Path]::GetFullPath($root)
}

# The same name Server.PipeName composes: the user's SID and a hash of the portfolio root.
function Get-SzaTicketPipeName {
    $root = (Get-SzaTicketPortfolioRoot).TrimEnd('\').ToLowerInvariant()
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($root))).Substring(0, 16)
    return "pqtickets-$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)-$hash"
}

function Close-SzaTicketEngine {
    if ($script:SzaTicketPipe) { $script:SzaTicketPipe.Dispose() }
    $script:SzaTicketPipe = $null
    $script:SzaTicketReader = $null
}

# The data of one answer, or $null. -Arguments becomes `args`; -TimeoutMs bounds the wait for the answer; -TextDates
# leaves a date the text it was.
function Invoke-SzaTicketEngine {
    param(
        [Parameter(Mandatory)][string]$Action,
        [hashtable]$Arguments = @{},
        [int]$TimeoutMs = 5000,
        [string]$Caller = "ps:$PID",
        [switch]$TextDates
    )
    $script:SzaTicketFault = ''
    $script:SzaTicketTaken = $false
    if ($env:SZA_TICKET_ENGINE -eq 'off') { return $null }
    # A wait answers when its own time ends, so the answer limit lies behind it.
    if ($Action -eq 'wait') {
        $held = if ($Arguments.ContainsKey('timeoutMs')) { [int]$Arguments['timeoutMs'] } else { 30000 }
        $TimeoutMs = $held + 5000
    }
    # A kept connection may belong to a program that was restarted since: one new connection is tried.
    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        $kept = $null -ne $script:SzaTicketPipe
        try {
            if (-not $kept) {
                $pipe = [IO.Pipes.NamedPipeClientStream]::new('.', (Get-SzaTicketPipeName), [IO.Pipes.PipeDirection]::InOut,
                    ([IO.Pipes.PipeOptions]::Asynchronous -bor [IO.Pipes.PipeOptions]::CurrentUserOnly))
                try { $pipe.Connect(100) } catch { $pipe.Dispose(); $script:SzaTicketFault = 'no connection in 100 ms'; return $null }
                $script:SzaTicketPipe = $pipe
                $script:SzaTicketReader = [IO.StreamReader]::new($pipe, [Text.UTF8Encoding]::new($false))
            }
            $script:SzaTicketCall++
            $request = [ordered]@{ v = 1; id = $script:SzaTicketCall; action = $Action; args = $Arguments; caller = $Caller } | ConvertTo-Json -Compress -Depth 6
            $bytes = [Text.Encoding]::UTF8.GetBytes($request + "`n")
            $script:SzaTicketTaken = $true
            $script:SzaTicketPipe.Write($bytes, 0, $bytes.Length)
            $read = $script:SzaTicketReader.ReadLineAsync()
            if (-not $read.Wait($TimeoutMs)) { Close-SzaTicketEngine; $script:SzaTicketFault = "no answer to $Action in time"; return $null }
            $line = $read.Result
            if ($null -eq $line) {
                Close-SzaTicketEngine
                if ($kept -and $Action -ne 'wait') { continue }
                $script:SzaTicketFault = "closed during $Action"
                return $null
            }
            $answer = if ($TextDates) { $line | ConvertFrom-Json -DateKind String } else { $line | ConvertFrom-Json }
            # `host`: the warm process was asked and did not answer. Every other error comes before the request is carried out.
            $script:SzaTicketTaken = -not $answer.ok -and $answer.error.code -ceq 'host'
            if (-not $answer.ok) { $script:SzaTicketFault = "$Action refused: $($answer.error.code) $($answer.error.message)"; return $null }
            return $answer.data
        }
        catch {
            Close-SzaTicketEngine
            $script:SzaTicketFault = "$Action failed: $($_.Exception.GetBaseException().GetType().Name)"
            if (-not $kept) { return $null }
        }
    }
    return $null
}

# The registry key of the project at -Root, or '' when the portfolio does not know it.
function Get-SzaTicketProjectKey([string]$Root) {
    try {
        $want = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
        $registry = [IO.File]::ReadAllText((Join-Path (Get-SzaTicketPortfolioRoot) 'repos.json')) | ConvertFrom-Json
        foreach ($repo in @($registry.repos)) {
            if ($repo.path -and [IO.Path]::GetFullPath([string]$repo.path).TrimEnd('\', '/') -ieq $want) { return [string]$repo.key }
        }
    }
    catch { }
    return ''
}

function Set-SzaTicketWay([string]$Way) {
    if ($script:SzaTicketWay -ceq $Way) { return }
    $script:SzaTicketWay = $Way
    $text = switch ($Way) {
        'program' { 'learned from pqtickets (wait)' }
        'off' { 'looked up as before (SZA_TICKET_ENGINE=off)' }
        default { "looked up as before - pqtickets does not answer, next try in $($script:SzaTicketRetrySeconds) s" }
    }
    Write-Host "  ticket changes: $text" -ForegroundColor DarkGray
    if ($Way -ne 'program') { Add-SzaTicketFallback $(if ($Way -eq 'off') { 'SZA_TICKET_ENGINE=off' } else { "pqtickets does not answer: $($script:SzaTicketFault)" }) }
}

# One line of tickets/fallback.jsonl, read by `pqtickets evidence`. Only where the program's folder exists; never fails.
function Add-SzaTicketFallback([string]$Reason) {
    try {
        $folder = Join-Path (Get-SzaTicketPortfolioRoot) 'tickets'
        if (-not [IO.Directory]::Exists($folder)) { return }
        $line = [ordered]@{ time = [DateTimeOffset]::Now.ToString('o'); caller = "ps:$PID"; reason = $Reason } | ConvertTo-Json -Compress
        [IO.File]::AppendAllText((Join-Path $folder 'fallback.jsonl'), $line + "`n", [Text.UTF8Encoding]::new($false))
    }
    catch { }
}

# `wait`, or $null while the caller has to go on with its own loop: turned off, or an error a short time ago.
function Request-SzaTicketWait([hashtable]$Arguments) {
    if ($env:SZA_TICKET_ENGINE -eq 'off') { Set-SzaTicketWay 'off'; return $null }
    if ([datetime]::UtcNow -lt $script:SzaTicketRetryAt) { return $null }
    $answer = Invoke-SzaTicketEngine -Action wait -Arguments $Arguments
    if ($null -eq $answer) {
        $script:SzaTicketRetryAt = [datetime]::UtcNow.AddSeconds($script:SzaTicketRetrySeconds)
        Set-SzaTicketWay 'files'
        $script:SzaTicketRetrySeconds = [Math]::Min(300, 2 * $script:SzaTicketRetrySeconds)
        return $null
    }
    $script:SzaTicketRetrySeconds = 15
    Set-SzaTicketWay 'program'
    return $answer
}

# Status and ticked steps of one ticket, or $null when the program cannot say. -Since [ref] carries the change number
# from call to call, so a move between two calls ends the next one at once.
function Get-SzaTicketLook([string]$Project, [string]$Id, [int]$TimeoutMs = 0, [ref]$Since) {
    if (-not $Project) { return $null }
    $arguments = @{ project = $Project; id = $Id; kinds = @('status', 'steps'); timeoutMs = [Math]::Max(0, $TimeoutMs) }
    if ($Since -and $null -ne $Since.Value) { $arguments['since'] = $Since.Value }
    $answer = Request-SzaTicketWait $arguments
    if ($null -eq $answer -or -not $answer.ticket -or -not $answer.ticket.status) { return $null }
    if ($Since) { $Since.Value = $answer.change }
    return [pscustomobject]@{ status = [string]$answer.ticket.status; steps = $answer.ticket.steps; moved = @($answer.tickets).Count -gt 0 }
}

# The ledger row of one ticket, the text `select.ps1 -Format json` prints, read from the file when that changed. $null
# when the program cannot say (not running, no such ticket, a spent id, an older build): the caller starts select.ps1.
function Get-SzaTicketRow([string]$Project, [string]$Id) {
    if (-not $Project -or -not $Id -or $env:SZA_SPEC_CATALOG_DIR -or [datetime]::UtcNow -lt $script:SzaTicketRetryAt) { return $null }
    $answer = Invoke-SzaTicketEngine -Action get -Arguments @{ project = $Project; id = $Id; fresh = $true }
    if ($null -eq $answer -or -not $answer.PSObject.Properties['fresh'] -or $answer.spent -or -not $answer.row) { return $null }
    return [string]$answer.row
}

# The sleep of a pass watch: ends at -SliceMs, at the exit of -Process (seen within 500 ms) or at a move of the ticket.
# The last look, or $null when the program was not in use; the slice is then slept on the process, as before.
function Wait-SzaTicketPass([string]$Project, [string]$Id, [Diagnostics.Process]$Process, [int]$SliceMs, [ref]$Since) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $left = [int][Math]::Max(0, $SliceMs - $clock.ElapsedMilliseconds)
        if ($Process.HasExited) { return $null }
        $look = Get-SzaTicketLook -Project $Project -Id $Id -TimeoutMs ([Math]::Min(500, $left)) -Since $Since
        if ($null -eq $look) {
            $null = $Process.WaitForExit([int][Math]::Max(0, $SliceMs - $clock.ElapsedMilliseconds))
            return $null
        }
        if ($look.moved -or $clock.ElapsedMilliseconds -ge $SliceMs) { return $look }
    }
}

# The sleep of an idle worker, up to -Milliseconds. $true: a status moved that may make a ticket offerable. $false:
# the time passed. $null: the program is not in use and the caller sleeps as before. A move to Draft does not count (the
# owner may still be typing the ticket), nor to In Progress (a taken ticket frees nothing).
function Wait-SzaTicketMove([int]$Milliseconds) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $arguments = @{ kinds = @('status'); timeoutMs = [int][Math]::Max(0, $Milliseconds - $clock.ElapsedMilliseconds) }
        if ($null -ne $script:SzaTicketSeen) { $arguments['since'] = $script:SzaTicketSeen }
        $answer = Request-SzaTicketWait $arguments
        if ($null -eq $answer) { return $null }
        $script:SzaTicketSeen = $answer.change
        if (@($answer.tickets | Where-Object { $_.status -and $_.status -notin 'Draft', 'In Progress' }).Count -gt 0) { return $true }
    } while ($clock.ElapsedMilliseconds -lt $Milliseconds)
    return $false
}

# The lines of pq doctor: nothing while the program is not installed or never served this portfolio.
function Get-PqDoctorTicketEngineLines {
    param([Parameter(Mandatory)][string]$DeliveryRoot)
    $folder = Join-Path (Get-SzaTicketPortfolioRoot) 'tickets'
    $log = Join-Path $folder 'compare.jsonl'
    if (-not [IO.File]::Exists((Join-Path $DeliveryRoot 'pqtickets.exe')) -or -not [IO.File]::Exists($log)) { return }
    Close-SzaTicketEngine
    $info = Invoke-SzaTicketEngine -Action info -TimeoutMs 2000
    Close-SzaTicketEngine
    if ($null -eq $info) { 'WARN tickets - pqtickets is installed and does not answer; run install-ticket-engine.ps1' }
    $last = $null
    try { $last = @([IO.File]::ReadAllLines($log) | Where-Object { $_ })[-1] | ConvertFrom-Json } catch { $last = $null }
    if ($null -eq $last) { 'WARN tickets - the last comparison line cannot be read' }
    elseif ($last.differences -gt 0) { "WARN tickets - the last comparison found $($last.differences) differences; run pqtickets compare" }
    elseif ($null -ne $info) { "PASS tickets - pqtickets $($info.version) answers, last comparison without differences" }
}
