#requires -Version 7.0
<#
.SYNOPSIS
    Singleton detached debounced flusher for the per-repository dirty spool (TASK-FLOW 0.88 section 63).
.DESCRIPTION
    Acquires the named mutex sza-pq-flusher-<sha256(portfolioRoot)>. If another flusher holds it, exits 0.
    Waits the quiet debounce window (default 2.5 s, capped at 10 s from oldest firstAtUtc) unless -Immediate,
    snapshots and flushes pending dirty markers via Invoke-PqDirtyFlush, repeats until drained, double-checks
    the spool after releasing the mutex (section 63 item E), and exits cleanly.
#>
[CmdletBinding()]
param(
    [string] $PortfolioRoot = '',
    [switch] $Immediate,
    [int] $DebounceMs = 2500,
    [int] $MaxWaitMs = 10000,
    [int] $MaxCascadeRounds = 5,
    [switch] $Log,
    [switch] $Quiet
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib/paths.ps1')
. (Join-Path $PSScriptRoot 'lib/queue-file.ps1')
. (Join-Path $PSScriptRoot '..\spec_catalog\_sync-dirty.ps1')

$savedPortfolioRoot = [Environment]::GetEnvironmentVariable('SZA_PORTFOLIO_ROOT')
$mutex = $null
$acquired = $false
$exitCode = 0

try {
    $pqRoot = if (-not [string]::IsNullOrWhiteSpace($PortfolioRoot)) {
        $resolved = [IO.Path]::GetFullPath($PortfolioRoot)
        [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $resolved)
        Get-PqRoot
    } else {
        Get-PqRoot
    }

    $mutexName = Get-SzaFlusherMutexName -PortfolioRoot $pqRoot
    $mutex = [Threading.Mutex]::new($false, $mutexName)
    try {
        $acquired = $mutex.WaitOne(0)
    } catch [Threading.AbandonedMutexException] {
        $acquired = $true
    }
    if (-not $acquired) {
        exit 0
    }

    $firstPass = $true
    $noProgress = 0
    while ($true) {
        $entries = Get-SzaDirtySpoolEntries -PortfolioRoot $pqRoot
        $actionable = @($entries | Where-Object { $null -ne $_ -and ($_.ok -or $_.status -ceq 'corrupt') })
        if ($actionable.Count -eq 0) {
            # TASK-FLOW 0.88 section 63 item E: release the mutex, then look once more.
            $mutex.ReleaseMutex()
            $acquired = $false
            $recheckEntries = Get-SzaDirtySpoolEntries -PortfolioRoot $pqRoot
            $recheck = @($recheckEntries | Where-Object { $null -ne $_ -and ($_.ok -or $_.status -ceq 'corrupt') })
            if ($recheck.Count -eq 0) {
                break
            }
            try {
                $acquired = $mutex.WaitOne(0)
            } catch [Threading.AbandonedMutexException] {
                $acquired = $true
            }
            if (-not $acquired) {
                # Another flusher claimed the mutex and will drain the newly arrived entries.
                break
            }
            continue
        }

        $useImmediate = ($Immediate -and $firstPass)
        $firstPass = $false
        $res = Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Immediate:$useImmediate -DebounceMs $DebounceMs -MaxWaitMs $MaxWaitMs -MaxCascadeRounds $MaxCascadeRounds -Log:$Log

        if (-not $Quiet) {
            foreach ($w in @($res.warnings)) {
                if (-not [string]::IsNullOrWhiteSpace([string]$w)) {
                    [Console]::Error.WriteLine([string]$w)
                }
            }
        }

        if (-not $res.ok) {
            if (-not $Quiet) {
                [Console]::Error.WriteLine("sync-flusher: $($res.error): $($res.message)")
            }
            $exitCode = 1
            break
        }
        if ($res.capHit) {
            if (-not $Quiet) {
                [Console]::Error.WriteLine("sync-flusher: cascade cap ($MaxCascadeRounds rounds) reached; leaving remaining marker(s)")
            }
            break
        }
        if ([int]$res.blockLinksFailed -gt 0 -and [int]$res.casDeleted -eq 0) {
            if (-not $Quiet) {
                [Console]::Error.WriteLine("sync-flusher: block-links failed ($($res.blockLinksFailed)) with no markers drained")
            }
            $exitCode = 1
            break
        }
        if (-not $res.skipped -and [int]$res.casDeleted -eq 0) {
            $noProgress++
            if ($noProgress -ge 3) {
                break
            }
            Start-Sleep -Milliseconds 100
        } else {
            $noProgress = 0
        }
    }
} catch {
    if (-not $Quiet) {
        [Console]::Error.WriteLine("sync-flusher: $($_.Exception.Message)")
    }
    $exitCode = 1
} finally {
    if ($null -ne $mutex) {
        if ($acquired) {
            try { $mutex.ReleaseMutex() } catch { }
        }
        $mutex.Dispose()
    }
    [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $savedPortfolioRoot)
}

exit $exitCode
