<#
.SYNOPSIS
    Trims aged Go build cache entries and old build scratch folders (CANONR-1332).
.DESCRIPTION
    Reads diskGuard.trim from <portfolio root>\safety-net.json. Without -Apply it only reports. Registered
    repositories, extraRepos, backupDir, the delivery root and folders with .git, PLAN, evidence, RELEASES.md
    or .keep are never deleted.
.PARAMETER DryRun
    Report candidates and reclaimable bytes; delete nothing. The default.
.PARAMETER Apply
    Delete the candidates and log the result to <portfolio root>\safety-net.log.
#>
param([switch]$DryRun, [switch]$Apply)
$ErrorActionPreference = 'Stop'
if ($DryRun -and $Apply) { [Console]::Error.WriteLine('trim-dev-caches: -DryRun and -Apply exclude each other'); exit 2 }
. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
$lib = Join-Path $PSScriptRoot 'lib'
foreach ($name in 'paths', 'events', 'delivery', 'registry', 'safety-net') { . (Join-Path $lib "$name.ps1") }

$read = Read-PqRegistry
if ($null -eq $read.registry) { [Console]::Error.WriteLine('trim-dev-caches: the registry cannot be read'); exit 2 }
$config = Get-PqSafetyNetConfig
if ($config['error']) { [Console]::Error.WriteLine("trim-dev-caches: $($config['error'])"); exit 2 }

$plan = Get-PqTrimPlan $read.registry $config
foreach ($r in $plan.refused) { "KEEP $r" }
foreach ($i in @($plan.items | Where-Object kind -ceq 'scratch')) { [string]::Format([cultureinfo]::InvariantCulture, 'OLD {0} ({1:0.00} GB)', $i.path, $i.bytes / 1GB) }
[long]$total = 0; foreach ($i in $plan.items) { $total += $i.bytes }
$go = @($plan.items | Where-Object kind -ceq 'go-cache').Count
[string]::Format([cultureinfo]::InvariantCulture, 'disk-trim candidates: {0} go cache entries, {1} scratch folders, {2:0.00} GB reclaimable', $go, ($plan.items.Count - $go), $total / 1GB)
if (-not $Apply) { exit 0 }

$result = Remove-PqTrimItems $plan.items
$line = [string]::Format([cultureinfo]::InvariantCulture, 'disk-trim removed {0}, freed {1} bytes ({2:0.00} GB), skipped {3}', $result.removed, $result.freedBytes, $result.freedBytes / 1GB, $result.skipped)
$line
Add-SzaFileDoText -Path (Join-Path (Get-PqRoot) 'safety-net.log') -Content (('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $line) + [Environment]::NewLine) -NoBom
exit 0
