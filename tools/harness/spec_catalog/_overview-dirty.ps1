#requires -Version 7.0
# Crash-safe dirty marker for local and portfolio overview refreshes (CANONR-0429).
# Dot-sourced by _lib.ps1; defines functions only.

if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

if (-not (Get-Variable -Name OverviewRepairRunning -Scope Script -ErrorAction Ignore)) {
    $script:OverviewRepairRunning = $false
}

function Get-OverviewDirtyMarkerPath {
    $altDir = Get-SzaEnv 'SPEC_CATALOG_DIR'
    if (-not [string]::IsNullOrWhiteSpace($altDir)) {
        return (Join-Path $altDir '.sza-overview-dirty.json')
    }
    return (Join-Path (Get-SzaPath 'tempDir') 'sza-overview-dirty.json')
}

function Read-OverviewDirtyMarker {
    param([string] $Path = (Get-OverviewDirtyMarkerPath))
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.File]::Exists($Path)) { return $null } # native-guard: hot-path dirty marker check matching _sync-dirty.ps1
    try {
        $raw = Get-SzaFileDoText -Path $Path
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return ($raw | ConvertFrom-Json -ErrorAction Stop)
    } catch {
        return $null
    }
}

function Set-OverviewDirtyMarker {
    param(
        [bool] $NeedsLocal = $false,
        [bool] $NeedsPortfolio = $false,
        [string] $Reason = 'write-catalog',
        [string] $Path = (Get-OverviewDirtyMarkerPath)
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { return }
    try {
        if (-not ($NeedsLocal -and $NeedsPortfolio)) {
            $existing = Read-OverviewDirtyMarker -Path $Path
            if ($null -ne $existing) {
                if ($existing.PSObject.Properties['needsLocal'] -and [bool]$existing.needsLocal) { $NeedsLocal = $true }
                if ($existing.PSObject.Properties['needsPortfolio'] -and [bool]$existing.needsPortfolio) { $NeedsPortfolio = $true }
            }
        }
        if (-not $NeedsLocal -and -not $NeedsPortfolio) { return }
        $dir = [IO.Path]::GetDirectoryName($Path)
        if ($dir -and -not [IO.Directory]::Exists($dir)) { New-SzaFileDoDirectory -Path $dir -Permanent } # native-guard: hot-path dirty marker directory check
        $payload = ([ordered]@{
            schema         = 1
            repoRoot       = $script:RepoRoot
            reason         = $Reason
            updatedAt      = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
            needsLocal     = $NeedsLocal
            needsPortfolio = $NeedsPortfolio
        } | ConvertTo-Json -Compress)
        $tmp = "$Path.tmp-$PID"
        Set-SzaFileDoText -Path $tmp -Content $payload -Replace
        Move-ReplaceFile -Source $tmp -Destination $Path
    } catch { }
}

function Clear-OverviewDirtyMarker {
    param(
        [switch] $LocalOnly,
        [switch] $PortfolioOnly,
        [string] $Path = (Get-OverviewDirtyMarkerPath)
    )
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.File]::Exists($Path)) { return } # native-guard: hot-path dirty marker check matching _sync-dirty.ps1
    try {
        if (-not $LocalOnly -and -not $PortfolioOnly) {
            Remove-SzaFileDoItem -Path $Path -Permanent -NoUndo -IgnoreErrors
            return
        }
        $existing = Read-OverviewDirtyMarker -Path $Path
        if ($null -eq $existing) {
            Remove-SzaFileDoItem -Path $Path -Permanent -NoUndo -IgnoreErrors
            return
        }
        $needsLocal = if ($existing.PSObject.Properties['needsLocal']) { [bool]$existing.needsLocal } else { $false }
        $needsPortfolio = if ($existing.PSObject.Properties['needsPortfolio']) { [bool]$existing.needsPortfolio } else { $false }
        if ($LocalOnly) { $needsLocal = $false }
        if ($PortfolioOnly) { $needsPortfolio = $false }
        if (-not $needsLocal -and -not $needsPortfolio) {
            Remove-SzaFileDoItem -Path $Path -Permanent -NoUndo -IgnoreErrors
            return
        }
        $reasonVal = if ($existing.PSObject.Properties['reason']) { [string]$existing.reason } else { 'dirty-spool' }
        $payload = ([ordered]@{
            schema         = 1
            repoRoot       = $script:RepoRoot
            reason         = $reasonVal
            updatedAt      = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
            needsLocal     = $needsLocal
            needsPortfolio = $needsPortfolio
        } | ConvertTo-Json -Compress)
        $tmp = "$Path.tmp-$PID"
        Set-SzaFileDoText -Path $tmp -Content $payload -Replace
        Move-ReplaceFile -Source $tmp -Destination $Path
    } catch { }
}

function Repair-PendingOverviewRefresh {
    param(
        [switch] $SkipPortfolio,
        [switch] $Quiet
    )
    if ($script:OverviewRepairRunning) { return }
    if ($env:SZA_PQ_IN_SYNC -eq '1' -or (Get-SzaEnv 'SKIP_RELEASE_QUEUE')) { return }
    $markerPath = Get-OverviewDirtyMarkerPath
    if (-not [IO.File]::Exists($markerPath)) { return } # native-guard: hot-path dirty marker check matching _sync-dirty.ps1
    $marker = Read-OverviewDirtyMarker -Path $markerPath
    if ($null -eq $marker) { return }

    $needsLocal = ($marker.PSObject.Properties['needsLocal'] -and [bool]$marker.needsLocal)
    $needsPortfolio = ($marker.PSObject.Properties['needsPortfolio'] -and [bool]$marker.needsPortfolio)
    if (-not $needsLocal -and -not $needsPortfolio) {
        Clear-OverviewDirtyMarker -Path $markerPath
        return
    }

    $script:OverviewRepairRunning = $true
    try {
        if ($needsLocal) {
            $weTookLock = $false
            try {
                if (-not $script:CatalogMutex) {
                    Enter-CatalogLock
                    $weTookLock = $true
                }
                $records = Read-Catalog
                $plan = Update-ReleasePlan -Records $records
                if ($null -ne $plan) {
                    Complete-ReleasePlan -Plan $plan -Records $records
                }
                Clear-OverviewDirtyMarker -LocalOnly -Path $markerPath
            } catch {
                if (-not $Quiet) {
                    Write-Host ("  overview local repair deferred: {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow
                }
            } finally {
                if ($weTookLock) {
                    # Clear ProjectionPending before releasing so we control portfolio refresh cleanly below.
                    $script:ProjectionPending = $false
                    Exit-CatalogLock
                }
            }
        }
        if ($needsPortfolio -and -not $SkipPortfolio -and $env:SZA_PQ_NO_PROJECTION -ne '1') {
            if ($script:CatalogMutex) {
                $script:ProjectionPending = $true
            } else {
                try {
                    if ($Quiet) {
                        $null = Sync-PortfolioProjection 6>$null
                    } else {
                        Sync-PortfolioProjection
                    }
                } catch { }
            }
        }
    } finally {
        $script:OverviewRepairRunning = $false
    }
}
