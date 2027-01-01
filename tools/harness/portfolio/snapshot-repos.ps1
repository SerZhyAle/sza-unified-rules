<#
.SYNOPSIS
    Snapshots every registered repository into its private refs/backup/autosnap (CANONR-0682).
.DESCRIPTION
    Files, index, HEAD and branches are not touched; an unchanged tree is skipped; snapshots older than keepDays
    are dropped. Restore one file by hand: git show refs/backup/autosnap/<stamp>:<path>
    Ticket texts, which git ignores, go to refs/backup/tickets/<stamp> the same way (CANONR-1525).
.PARAMETER Key
    Only these repository keys.
#>
param([string[]]$Key)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
$lib = Join-Path $PSScriptRoot 'lib'
foreach ($name in 'paths', 'events', 'delivery', 'registry', 'safety-net') { . (Join-Path $lib "$name.ps1") }

$read = Read-PqRegistry
if ($null -eq $read.registry) { [Console]::Error.WriteLine('snapshot-repos: the registry cannot be read'); exit 2 }
$config = Get-PqSafetyNetConfig
$log = Join-Path (Get-PqRoot) 'safety-net.log'
$failed = 0
$covered = @{}
foreach ($repo in Get-PqSafetyNetRepos $read.registry $config) {
    if ($Key -and $Key -notcontains $repo.key) { continue }
    $extra = if ($config['forceInclude']) { @($config['forceInclude'][$repo.key]) } else { @() }
    $r = New-SzaTreeSnapshot -RepoRoot $repo.path -ForceInclude $extra -KeepDays $config['keepDays'] -TimeoutSeconds 300
    $line = '{0} {1} {2:0.00}s {3}{4}' -f $repo.key, $r.state, $r.seconds, $r.ref, $r.message
    $line
    if ($r.state -cne 'unchanged') { Add-SzaFileDoText -Path $log -Content (('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $line) + [Environment]::NewLine) -NoBom }
    if ($r.state -ceq 'failed') { $failed++ }
    elseif ($r.state -cne 'skipped') { $covered[$repo.key] = (Get-Date).ToString('s') }

    $t = New-SzaTicketSnapshot -RepoRoot $repo.path -KeepDays $config['keepDays']
    if ($t.state -ceq 'skipped') { continue }
    $line = '{0} tickets {1} {2:0.00}s {3}{4}' -f $repo.key, $t.state, $t.seconds, $t.ref, $t.message
    $line
    if ($t.state -cne 'unchanged') { Add-SzaFileDoText -Path $log -Content (('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $line) + [Environment]::NewLine) -NoBom }
    if ($t.state -ceq 'failed') { $failed++ } else { $covered["tickets:$($repo.key)"] = (Get-Date).ToString('s') }
}
Save-PqSafetyNetSeen $covered

# Disk trim (CANONR-1332): after the snapshots, only when enabled and due; its failure never fails the snapshots.
if (-not $Key) {
    try {
        $trim = Get-PqTrimSettings $config
        $stamp = Join-Path (Get-PqRoot) 'disk-trim-last.json'
        $disks = if ($trim.enabled) { @(Get-PqDiskStates -Paths @(Get-PqSafetyNetRepos $read.registry $config | ForEach-Object path) -Config $config) } else { @() }
        if (Test-PqTrimDue $stamp $trim $disks) {
            Set-SzaFileDoText -Path $stamp -Content (@{ at = (Get-Date).ToString('s') } | ConvertTo-Json) -Replace
            & (Join-Path $PSScriptRoot 'trim-dev-caches.ps1') -Apply
            # The temp folders inside the repositories (CANONR-1473), last: it may use the rest of the task's time.
            if ((Get-PqRepoTempSettings $config).enabled) { & (Join-Path $PSScriptRoot 'clean-repo-temps.ps1') -Apply }
        }
    }
    catch {
        Add-SzaFileDoText -Path $log -Content (('{0:yyyy-MM-dd HH:mm:ss} disk-trim failed: {1}' -f (Get-Date), $_.Exception.Message) + [Environment]::NewLine) -NoBom
    }
}
exit $(if ($failed) { 1 } else { 0 })
