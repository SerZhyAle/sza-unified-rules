#requires -Version 7.0
<#
.SYNOPSIS
    Run a check that outlives one tool call: start it detached, then wait for it in foreground chunks.

.DESCRIPTION
    CANONR-1290. An agent's foreground tool call is capped (10 minutes in Claude Code), so a release preflight
    that runs longer never prints its verdict in a queue pass. The first call starts the command in its own
    process with no handle of the caller's, and waits up to -WaitSec. While the command still runs the call ends
    with exit 75 and the same -Name (no command) waits again. A finished run ends with the command's exit code.

    State is in <tempDir>/<ticket>/long-run/<name> (ticket from SZA_PASS_TICKET, omitted outside a pass):
    job.json, out.log, err.log, result.json. -Dir names another parent folder. The run is killed with its
    children after -TimeoutMinutes. In a queue pass it belongs to the pass's job, so a run the pass leaves
    behind is stopped by the end-of-pass sweep: wait for the verdict before ending the turn.

    In a queue pass the minutes of a live run count neither against runner.passCeiling nor against the run timeout,
    up to 180 minutes per launch (_long-run-allowance.ps1); the runner looks in the default folder only, so a run
    under -Dir is counted. The cost ceiling still applies.

    The command is an executable, a .cmd or a .ps1 (run by pwsh -NoProfile -File).

.PARAMETER Name
    Slug of the run: letters, digits, dot, dash, underscore.

.PARAMETER WaitSec
    How long this call waits. Default 540, under the 600 s tool cap; give the tool call a timeout of 600000 ms.

.PARAMETER TimeoutMinutes
    Limit of the whole run. Default 40; name a larger one for a longer check. Read at the start only.

.PARAMETER Tail
    Lines of stdout (and of stderr, when not empty) printed when the call ends. Default 40.

.EXAMPLE
    pwsh -NoProfile -File "$env:SZA_HARNESS_ROOT/batch/long-run.ps1" -Name preflight -- pwsh -NoProfile -File scripts/Release.ps1
    pwsh -NoProfile -File "$env:SZA_HARNESS_ROOT/batch/long-run.ps1" -Name preflight

.Exit codes
    <cmd>  the finished command's exit code
    2      invalid invocation
    70     the run ended without a result (its process was killed)
    75     still running - call again with the same -Name
    124    the run passed -TimeoutMinutes and was killed
#>
# Manual parsing, so `--` and every flag of the wrapped command pass through verbatim.
$Name = ''
$Dir = ''
$WaitSec = 540
$TimeoutMinutes = 40.0
$Tail = 40
$worker = ''
$command = [Collections.Generic.List[string]]::new()

function Stop-LongRunUsage([string]$Message) {
    [Console]::Error.WriteLine("long-run: $Message")
    exit 2
}

$i = 0
while ($i -lt $args.Count) {
    $tok = [string]$args[$i]
    if ($tok -ceq '--') {
        for ($j = $i + 1; $j -lt $args.Count; $j++) { $command.Add([string]$args[$j]) }
        break
    }
    if ($tok -ieq '-Help' -or $tok -ieq '-h' -or $tok -ieq '--help') {
        . (Join-Path $PSScriptRoot '../_help.ps1')
        Show-SzaHelp $PSCommandPath
        exit 0
    }
    if ($tok -inotin '-Name', '-Dir', '-WaitSec', '-TimeoutMinutes', '-Tail', '-Worker') { Stop-LongRunUsage "unknown argument '$tok'; the command goes after --" }
    if (++$i -ge $args.Count) { Stop-LongRunUsage "$tok requires a value" }
    $value = [string]$args[$i]
    try {
        switch ($tok) {
            '-Name' { $Name = $value }
            '-Dir' { $Dir = $value }
            '-WaitSec' { $WaitSec = [int]$value }
            '-TimeoutMinutes' { $TimeoutMinutes = [double]::Parse($value, [Globalization.CultureInfo]::InvariantCulture) }
            '-Tail' { $Tail = [int]$value }
            '-Worker' { $worker = $value }
        }
    } catch { Stop-LongRunUsage "$tok takes a number, got '$value'" }
    $i++
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-LongRunJson([string]$Path, $Value) {
    [IO.File]::WriteAllText("$Path.tmp", (ConvertTo-Json -InputObject $Value -Compress))
    [IO.File]::Move("$Path.tmp", $Path, $true)
}

function Read-LongRunJson([string]$Path) {
    if (-not [IO.File]::Exists($Path)) { return $null }
    return ([IO.File]::ReadAllText($Path) | ConvertFrom-Json)
}

# --- the detached side ---------------------------------------------------------------------------------------------
if ($worker) {
    $result = Join-Path $worker 'result.json'
    $code = 2
    $timedOut = $false
    try {
        $job = Read-LongRunJson (Join-Path $worker 'job.json')
        $psi = [Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = [string]$job.file
        foreach ($a in @($job.arguments)) { $psi.ArgumentList.Add([string]$a) }
        $psi.WorkingDirectory = [string]$job.cwd
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $out = [IO.FileStream]::new((Join-Path $worker 'out.log'), 'Create', 'Write', 'ReadWrite', 1)
        $err = [IO.FileStream]::new((Join-Path $worker 'err.log'), 'Create', 'Write', 'ReadWrite', 1)
        try {
            $p = [Diagnostics.Process]::Start($psi)
            $copies = [Threading.Tasks.Task[]]@($p.StandardOutput.BaseStream.CopyToAsync($out), $p.StandardError.BaseStream.CopyToAsync($err))
            if ($p.WaitForExit([int][Math]::Ceiling([double]$job.timeoutMinutes * 60000))) {
                $code = $p.ExitCode
            } else {
                $p.Kill($true)
                $timedOut = $true
                $code = 124
            }
            # A daemon the command left behind may hold the pipes open; the verdict does not wait for it.
            [void][Threading.Tasks.Task]::WaitAll($copies, 5000)
        } finally {
            $out.Dispose()
            $err.Dispose()
        }
    } catch {
        [IO.File]::AppendAllText((Join-Path $worker 'err.log'), "long-run: $($_.Exception.Message)`n")
    }
    Write-LongRunJson $result ([ordered]@{ exit = $code; timedOut = $timedOut; finishedAt = [DateTime]::UtcNow.ToString('o') })
    exit 0
}

# --- the caller's side ---------------------------------------------------------------------------------------------
if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { Stop-LongRunUsage '-Name is required: letters, digits, dot, dash, underscore' }
if (-not $Dir) {
    . (Join-Path $PSScriptRoot '..\_profile.ps1')
    $Dir = Get-SzaPath 'tempDir'
    if ($env:SZA_PASS_TICKET) { $Dir = Join-Path $Dir $env:SZA_PASS_TICKET }
    $Dir = Join-Path $Dir 'long-run'
}
$run = Join-Path ($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Dir)) $Name
$jobPath = Join-Path $run 'job.json'
$resultPath = Join-Path $run 'result.json'

function Test-LongRunAlive($Job) {
    if ($null -eq $Job) { return $false }
    $p = Get-Process -Id ([int]$Job.pid) -ErrorAction Ignore
    # The start time tells the worker from a later process that was given the same id.
    return ($null -ne $p -and $p.StartTime.ToUniversalTime().Ticks -eq [long]$Job.startTicks)
}

$job = Read-LongRunJson $jobPath
$running = (-not [IO.File]::Exists($resultPath)) -and (Test-LongRunAlive $job)

if ($command.Count -gt 0) {
    if ($running) { Stop-LongRunUsage "'$Name' is still running; call with -Name only to wait for it" }
    $resolved = Get-Command -Name $command[0] -CommandType Application, ExternalScript -ErrorAction Ignore | Select-Object -First 1
    if ($null -eq $resolved) { Stop-LongRunUsage "command not found: $($command[0])" }
    $file = $resolved.Source
    $arguments = @($command | Select-Object -Skip 1)
    if ($file -like '*.ps1') {
        $arguments = @('-NoProfile', '-File', $file) + $arguments
        $file = (Get-Process -Id $PID).Path
    }
    [void][IO.Directory]::CreateDirectory($run)
    foreach ($stale in 'job.json', 'result.json', 'out.log', 'err.log') { [IO.File]::Delete((Join-Path $run $stale)) }
    $spec = [ordered]@{ file = $file; arguments = $arguments; cwd = (Get-Location).ProviderPath; timeoutMinutes = $TimeoutMinutes; pid = 0; startTicks = 0L }
    Write-LongRunJson $jobPath $spec
    # No redirection and no -NoNewWindow here: Start-Process then goes through the shell and hands the child none of
    # this call's pipes, so the tool call ends while the run goes on.
    $start = @{
        FilePath     = (Get-Process -Id $PID).Path
        ArgumentList = '-NoProfile -NonInteractive -File "{0}" -Worker "{1}"' -f $PSCommandPath, $run
        PassThru     = $true
    }
    if ($IsWindows) { $start.WindowStyle = 'Hidden' }
    $p = Start-Process @start
    $spec.pid = $p.Id
    try { $spec.startTicks = $p.StartTime.ToUniversalTime().Ticks } catch { }
    Write-LongRunJson $jobPath $spec
    $job = Read-LongRunJson $jobPath
} elseif ($null -eq $job) {
    Stop-LongRunUsage "no run '$Name' under $run; give the command after --"
}

$deadline = [DateTime]::UtcNow.AddSeconds([Math]::Max(0, $WaitSec))
while (-not [IO.File]::Exists($resultPath) -and (Test-LongRunAlive $job) -and [DateTime]::UtcNow -lt $deadline) {
    Start-Sleep -Milliseconds 250
}

function Write-LongRunTail([string]$File, [string]$Label) {
    if ($Tail -le 0 -or -not [IO.File]::Exists($File)) { return }
    $stream = [IO.FileStream]::new($File, 'Open', 'Read', 'ReadWrite')
    try { $text = [IO.StreamReader]::new($stream).ReadToEnd() } finally { $stream.Dispose() }
    if (-not $text.Trim()) { return }
    Write-Output "--- $Label ($File)"
    Write-Output (@($text.TrimEnd() -split "`r?`n") | Select-Object -Last $Tail)
}

Write-LongRunTail (Join-Path $run 'out.log') 'stdout'
Write-LongRunTail (Join-Path $run 'err.log') 'stderr'

# Read after the liveness test: a worker that finished between the two has written its result by now.
$alive = Test-LongRunAlive $job
$done = Read-LongRunJson $resultPath
if ($null -ne $done) {
    Write-Output ("long-run: DONE '{0}' exit {1}{2}" -f $Name, $done.exit, $(if ($done.timedOut) { ' (killed at its time limit)' } else { '' }))
    exit ([int]$done.exit)
}
if ($alive) {
    Write-Output "long-run: RUNNING '$Name' - call again with -Name $Name (exit 75)"
    exit 75
}
Write-Output "long-run: LOST '$Name' - its process ended without a result; see $run"
exit 70
