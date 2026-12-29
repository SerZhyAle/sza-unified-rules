<#
.SYNOPSIS
    Runs the temp retention cleaner (temp/clean-temp.ps1) over every registered repository (CANONR-1473).
.DESCRIPTION
    Reads diskGuard.trim.repoTemp from <portfolio root>\safety-net.json. Without -Apply it only reports. The cleaner
    decides what may go and holds back live state, open tickets, git trees, links and folders in use. The repository
    cleaned longest ago goes first, and none is started once maxMinutes have passed: the next run goes on from there.
.PARAMETER Apply
    Archive, compress and delete, and log one line per changed repository to <portfolio root>\safety-net.log.
.PARAMETER Key
    Only these repository keys, comma-separated.
.NOTES
    Exit codes: 0 - done, 1 - a repository reported an error, 2 - the registry or the configuration cannot be read.
#>
param([switch]$Apply, [string[]]$Key)
$ErrorActionPreference = 'Stop'
$Key = @($Key | Where-Object { $_ } | ForEach-Object { $_ -split ',' }) # pwsh -File hands a list over as one string
. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
$lib = Join-Path $PSScriptRoot 'lib'
foreach ($name in 'paths', 'events', 'delivery', 'registry', 'safety-net') { . (Join-Path $lib "$name.ps1") }

$read = Read-PqRegistry
if ($null -eq $read.registry) { [Console]::Error.WriteLine('clean-repo-temps: the registry cannot be read'); exit 2 }
$config = Get-PqSafetyNetConfig
if ($config['error']) { [Console]::Error.WriteLine("clean-repo-temps: $($config['error'])"); exit 2 }
$settings = Get-PqRepoTempSettings $config

$stampPath = Join-Path (Get-PqRoot) 'repo-temp-last.json'
$log = Join-Path (Get-PqRoot) 'safety-net.log'
$last = @{}
if (Test-SzaFileDoPath -Path $stampPath -PathType Leaf -DotNet) {
    try { $last = (Get-SzaFileDoText -Path $stampPath) | ConvertFrom-Json -AsHashtable -ErrorAction Stop } catch { $last = @{} }
}
$cleaner = Join-Path (Join-Path $PSScriptRoot '..\temp') 'clean-temp.ps1'
$thresholds = @{ MinIdleHours = $settings.minIdleHours }
foreach ($name in 'archiveAfterDays', 'compressAfterDays', 'deleteAfterDays') { if ($null -ne $settings.$name) { $thresholds[$name] = $settings.$name } }

$repos = @(@($read.registry.repos) | Where-Object {
        (-not $Key.Count -or $Key -contains $_.key) -and $settings.skip -notcontains $_.key -and
        [IO.File]::Exists((Join-Path $_.path '.sza-profile.json')) # native-guard: looped check
    } | Sort-Object { $at = $last[[string]$_.key]; if ($at) { ([datetime]$at).Ticks } else { 0 } })
$watch = [Diagnostics.Stopwatch]::StartNew()
$failed = 0; $left = 0; $flushed = $false
foreach ($repo in $repos) {
    if ($Apply -and $watch.Elapsed.TotalMinutes -ge $settings.maxMinutes) { $left++; continue }
    if ($Apply) {
        # Written first, so that a repository whose run is cut off does not block the others next time.
        $last[[string]$repo.key] = (Get-Date).ToString('s')
        Set-SzaFileDoText -Path $stampPath -Content ($last | ConvertTo-Json) -Replace
    }
    try {
        $out = & $cleaner -RepoRoot $repo.path -DryRun:(-not $Apply) -SkipStatsFlush:$flushed -Json @thresholds | Out-String
        $flushed = $true
        $r = $out | ConvertFrom-Json -ErrorAction Stop
        $line = 'repo-temp {0}{1}: archived {2}, compressed {3}, deleted {4}, held {5}, errors {6}' -f $repo.key, $(if ($Apply) { '' } else { ' (dry run)' }),
            @($r.archived).Count, @($r.compressed).Count, @($r.deleted).Count, @($r.held).Count, @($r.errors).Count
        $line
        foreach ($h in @($r.held)) { "  HELD $($h.name) - $($h.reason)" }
        foreach ($e in @($r.errors)) { "  ERROR $e" }
        if (@($r.errors).Count) { $failed++; $line += " - $(@($r.errors)[0])" }
        $changed = @($r.archived).Count + @($r.compressed).Count + @($r.deleted).Count + @($r.errors).Count
    }
    catch {
        $failed++; $changed = 1
        $line = "repo-temp $($repo.key) failed: $($_.Exception.Message)"
        $line
    }
    if ($Apply -and $changed) { Add-SzaFileDoText -Path $log -Content (('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $line) + [Environment]::NewLine) -NoBom }
}
if ($left) { "repo-temp: $left repositories left for the next run (maxMinutes $($settings.maxMinutes))" }
exit $(if ($failed) { 1 } else { 0 })
