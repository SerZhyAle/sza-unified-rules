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
        return [pscustomobject]@{ nested = $true; active = $false }
    }
    return [pscustomobject]@{
        nested  = $false
        active  = $true
        command = $Command
        repo    = $Repo
        sw      = [Diagnostics.Stopwatch]::StartNew()
        phases  = [ordered]@{}
    }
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
        $path = Resolve-SzaCommandTimingsPath
        if ([string]::IsNullOrWhiteSpace($path)) { return }
        if (-not [string]::IsNullOrWhiteSpace($env:SZA_CMD_TIMINGS_PATH)) {
            $dir = [IO.Path]::GetDirectoryName($path)
            if ($dir -and -not [IO.Directory]::Exists($dir)) {
                [void][IO.Directory]::CreateDirectory($dir)
            }
        }
        $repoName = if (-not [string]::IsNullOrWhiteSpace($Repo)) { $Repo } else { [string]$Timer.repo }
        if ([string]::IsNullOrWhiteSpace($repoName)) {
            if ($env:SZA_PROJECT_ROOT) { $repoName = [IO.Path]::GetFileName($env:SZA_PROJECT_ROOT.TrimEnd('\', '/')) }
            elseif (Get-Command Get-SzaProjectRoot -ErrorAction SilentlyContinue) {
                try { $repoName = [IO.Path]::GetFileName((Get-SzaProjectRoot).TrimEnd('\', '/')) } catch { }
            }
        }
        $row = [ordered]@{
            ts     = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
            cmd    = [string]$Timer.command
            repo   = [string]$repoName
            ms     = [int][Math]::Round($Timer.sw.Elapsed.TotalMilliseconds)
            exit   = $ExitCode
            phases = $Timer.phases
        }
        $line = ($row | ConvertTo-Json -Compress -Depth 4) + "`n"
        $utf8 = [Text.UTF8Encoding]::new($false)
        for ($attempt = 0; $attempt -lt 2; $attempt++) {
            try {
                [IO.File]::AppendAllText($path, $line, $utf8)
                break
            } catch [IO.IOException] {
                if ($attempt -eq 0) { Start-Sleep -Milliseconds 15 }
            }
        }
    } catch { }
}
