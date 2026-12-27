#requires -Version 7.0
<#
.SYNOPSIS
    Best-effort self-timing helper for top-level ticket commands (CANONR-0429).
.DESCRIPTION
    Dot-sourced by harness scripts. Records one compact JSONL line per top-level command into
    cmd-timings.jsonl under the portfolio root (or SZA_CMD_TIMINGS_PATH) so weekly pq report
    can surface the three slowest ticket commands without adding noticeable overhead or altering
    command stdout/exit codes.
#>

. (Join-Path $PSScriptRoot 'function-check.ps1')
if (-not (Test-SzaFunction New-SzaFileDoDirectory)) {
    . (Join-Path $PSScriptRoot 'filedo-cli.ps1')
}
function Get-SzaCommandTimingDepth {
    $val = [AppDomain]::CurrentDomain.GetData('SzaCommandTimingDepth')
    if ($null -eq $val) { return 0 }
    return [int]$val
}

function Set-SzaCommandTimingDepth([int]$Depth) {
    if ($Depth -lt 0) { $Depth = 0 }
    [AppDomain]::CurrentDomain.SetData('SzaCommandTimingDepth', $Depth)
}

function Resolve-SzaCommandTimingsPath {
    $override = $env:SZA_CMD_TIMINGS_PATH
    if (-not [string]::IsNullOrWhiteSpace($override)) {
        $trimmed = $override.Trim()
        if ($trimmed -iin @('0', 'off', 'none', 'false')) { return '' }
        return $trimmed
    }
    $pqRoot = $env:SZA_PORTFOLIO_ROOT
    if ([string]::IsNullOrWhiteSpace($pqRoot)) {
        $profileDir = $env:USERPROFILE
        if ([string]::IsNullOrWhiteSpace($profileDir)) { $profileDir = [Environment]::GetFolderPath('UserProfile') }
        if ([string]::IsNullOrWhiteSpace($profileDir)) { return '' }
        $pqRoot = Join-Path (Join-Path $profileDir '.sza') 'portfolio'
    }
    # CANONR-1294: the answer -DotNet gives, without the helper's first-call cost on every ticket command.
    if (-not [IO.Directory]::Exists($pqRoot)) { return '' }
    return (Join-Path $pqRoot 'cmd-timings.jsonl')
}

function Start-SzaCommandTiming {
    param(
        [Parameter(Mandatory)][string] $Command,
        [string] $Repo = ''
    )
    $depth = (Get-SzaCommandTimingDepth) + 1
    Set-SzaCommandTimingDepth $depth
    if ($depth -gt 1) {
        # Same shape as a top-level timer: StrictMode callers read .sw and .phases, and a nested call has no stopwatch.
        return [pscustomobject]@{ nested = $true; active = $false; command = $Command; repo = $Repo; sw = $null; offsetMs = 0; phases = [ordered]@{} }
    }
    $timer = [pscustomobject]@{
        nested   = $false
        active   = $true
        command  = $Command
        repo     = $Repo
        sw       = [Diagnostics.Stopwatch]::StartNew()
        offsetMs = (Get-SzaProcessLoadMs -Command $Command)
        phases   = [ordered]@{}
    }
    if ($Command -in @('update', 'close', 'spec-draft')) {
        $timer.phases = [ordered]@{ load = $timer.offsetMs; gates = 0; plan = 0; projection = 0; blockLinks = 0; lockWait = 0 }
    } elseif ($Command -in @('insert', 'bulk-update', 'archive', 'capture-draft', 'close-and-log')) {
        $timer.phases = [ordered]@{ blockLinks = 0; lockWait = 0 }
    }
    [AppDomain]::CurrentDomain.SetData('SzaCommandTimer', $timer)
    return $timer
}

# CANONR-0674: the time from process start to the timer, counted only when this process was started for the script
# of this command; a script called inside a long-running host has no load of its own.
function Get-SzaProcessLoadMs([string] $Command) {
    try {
        $leaf = "$Command.ps1"
        if (-not @([Environment]::GetCommandLineArgs() | Where-Object { [IO.Path]::GetFileName($_) -ieq $leaf }).Count) { return 0 }
        return [int][Math]::Max(0, ([DateTime]::Now - [Diagnostics.Process]::GetCurrentProcess().StartTime).TotalMilliseconds)
    } catch { return 0 }
}

# Adds the time since $Since (a running Stopwatch) to a phase of the top-level command's timer. Only the commands
# that declare the phase record it; anything else is a no-op, so library code may call it unconditionally.
function Add-SzaPhaseSince([string] $Name, [Diagnostics.Stopwatch] $Since) {
    $timer = [AppDomain]::CurrentDomain.GetData('SzaCommandTimer')
    if ($null -eq $timer -or $null -eq $Since -or -not $timer.phases.Contains($Name)) { return }
    $timer.phases[$Name] = [int]$timer.phases[$Name] + [int]$Since.Elapsed.TotalMilliseconds
}

function Add-SzaCommandTimingPhase {
    param(
        $Timer,
        [Parameter(Mandatory)][string] $Name,
        [int] $Ms
    )
    if ($null -eq $Timer -or -not $Timer.active) { return }
    $Timer.phases[$Name] = $Ms
}

function Complete-SzaCommandTiming {
    param(
        $Timer,
        [int] $ExitCode = 0,
        [string] $Repo = ''
    )
    if ($null -eq $Timer) { return }
    $depth = Get-SzaCommandTimingDepth
    if ($depth -gt 0) { Set-SzaCommandTimingDepth ($depth - 1) }
    if (-not $Timer.active) { return }
    try {
        if ($Timer.sw.IsRunning) { $Timer.sw.Stop() }
        [AppDomain]::CurrentDomain.SetData('SzaCommandTimer', $null)
        $path = Resolve-SzaCommandTimingsPath
        if ([string]::IsNullOrWhiteSpace($path)) { return }
        if (-not [string]::IsNullOrWhiteSpace($env:SZA_CMD_TIMINGS_PATH)) {
            $dir = [IO.Path]::GetDirectoryName($path)
            if ($dir -and -not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) {
                New-SzaFileDoDirectory -Path $dir -Permanent
            }
        }
        $repoName = if (-not [string]::IsNullOrWhiteSpace($Repo)) { $Repo } else { [string]$Timer.repo }
        if ([string]::IsNullOrWhiteSpace($repoName)) {
            if ($env:SZA_PROJECT_ROOT) { $repoName = [IO.Path]::GetFileName($env:SZA_PROJECT_ROOT.TrimEnd('\', '/')) }
            elseif (Test-SzaFunction Get-SzaProjectRoot) {
                try { $repoName = [IO.Path]::GetFileName((Get-SzaProjectRoot).TrimEnd('\', '/')) } catch { }
            }
        }
        $row = [ordered]@{
            ts     = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
            cmd    = [string]$Timer.command
            repo   = [string]$repoName
            ms     = [int][Math]::Round($Timer.offsetMs + $Timer.sw.Elapsed.TotalMilliseconds)
            exit   = $ExitCode
            phases = $Timer.phases
        }
        # CANONR-0674: a status look by a runner or the dispatcher is marked so it does not drown the figures.
        if ($env:SZA_CMD_TIMING_ORIGIN) { $row.origin = [string]$env:SZA_CMD_TIMING_ORIGIN }
        $line = ($row | ConvertTo-Json -Compress -Depth 4) + "`n"
        for ($attempt = 0; $attempt -lt 2; $attempt++) {
            try {
                Add-SzaFileDoText -Path $path -Content $line -NoBom
                break
            } catch [IO.IOException] {
                if ($attempt -eq 0) { Start-Sleep -Milliseconds 15 }
            }
        }
    } catch { }
}
