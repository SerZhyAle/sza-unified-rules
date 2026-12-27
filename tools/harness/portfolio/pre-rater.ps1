#requires -Version 7.0
<#
.SYNOPSIS
    Rate the next ungraded tickets of PORTFOLIO_QUEUE.md in the background (canon ticket CANONR-1261).

.DESCRIPTION
    One process per portfolio (a named mutex): it takes the list of lib/pre-rate.ps1 (at most the registry's rateAhead
    tickets), rates them one at a time through Invoke-PqTicketRating and exits. Every ticket is checked again right
    before its call. The ticket.complexity event carries no worker.

.PARAMETER DryRun
    Print the list and exit; no model is called and no file is written.

.NOTES
    Exit codes: 0 done, or another pre-rater runs; 1 the registry cannot be read or the run failed.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [switch] $DryRun,
    [switch] $Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }
$ErrorActionPreference = 'Stop'
$lib = Join-Path $PSScriptRoot 'lib'
# The mutex is taken before the heavy libraries load, so a second pre-rater exits at once.
foreach ($f in 'paths', 'pre-rate') { . (Join-Path $lib "$f.ps1") }
$mutex = $null
$held = $false
if (-not $DryRun) {
    $mutex = [Threading.Mutex]::new($false, (Get-PqPreRateMutexName 'prerater'))
    try { $held = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held = $true }
    if (-not $held) { $mutex.Dispose(); exit 0 }
}
try {
    foreach ($f in 'events', 'registry', 'queue-file', 'loop', 'ledger-watch', 'agents', 'stop') { . (Join-Path $lib "$f.ps1") }

    $read = Read-PqRegistry
    if (-not $read.ok) { Write-Host 'pre-rater: the registry cannot be read'; exit 1 }
    $registry = $read.registry

    if ($DryRun) {
        $list = @(Get-PqPreRateList $registry)
        foreach ($t in $list) { Write-Host ('{0}{1}' -f $t.key, $(if ($t.stale) { ' (spec changed since its rating)' } else { '' })) }
        Write-Host "pre-rater: $($list.Count) ticket(s) to rate, rateAhead $(Get-PqRateAhead $registry)"
        exit 0
    }

    $list = @(Get-PqPreRateList $registry)
    if ($list.Count -eq 0) { exit 0 }
    $run = 'R' + [DateTimeOffset]::UtcNow.ToString('yyyyMMddTHHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 4)
    $log = Open-PqLog -Writer 'pq' -Run $run
    foreach ($entry in $list) {
        if (Test-PqPaused) { break }
        if (@(Get-PqStopFiles | Where-Object { $_.kind -ceq 'all' }).Count -gt 0) { break }
        $current = Read-PqRegistry
        if (-not $current.ok) { break }
        $registry = $current.registry
        if ((Get-PqRateAhead $registry) -le 0) { break }
        if (@(Get-PqRaters $registry | Where-Object { -not (Test-PqRaterProviderHeld $registry $_) }).Count -eq 0) { break }
        $check = Test-PqPreRateTicket $registry $entry.repo $entry.id (New-PqPreRateContext $registry)
        if (-not $check.ok) { continue }
        $item = $check.item
        $result = Invoke-PqTicketRating -Registry $registry -Info $item.info -RepoKey $item.repo -TicketId $item.id -Log $log -Run $run -Worker $null -StaleHash $item.stale
        if ($result.ok) { Set-PqPreRate -Key $item.key -Hash (Get-PqSpecOwnerHash -SpecPath $item.info.spec) }
        # Not rated and still due: every rater failed (a worker that rated it meanwhile leaves it not due).
        elseif (Test-PqSpecRatingDue $item.info.spec -StaleHash $item.stale) { Set-PqPreRate -Key $item.key -Failed }
    }
}
catch {
    Write-Host "pre-rater: $($_.Exception.Message)"
    exit 1
}
finally {
    if ($held) { $mutex.ReleaseMutex() }
    if ($null -ne $mutex) { $mutex.Dispose() }
}
exit 0
