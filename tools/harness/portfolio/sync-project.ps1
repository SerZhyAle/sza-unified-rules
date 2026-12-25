#requires -Version 7.0
# Refresh one registered project's projection after its local queue has been reconciled.
param(
    [Parameter(Mandatory)][string]$ProjectRoot,
    [switch]$Fast,
    [string]$DirtyMarker = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib/paths.ps1')
. (Join-Path $PSScriptRoot 'lib/queue-file.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }

function Clear-SyncDirtyMarker([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { return }
    try {
        $raw = Get-SzaFileDoText -Path $Path
        $obj = $raw | ConvertFrom-Json -ErrorAction Stop
        $needsLocal = ($obj.PSObject.Properties['needsLocal'] -and [bool]$obj.needsLocal)
        if (-not $needsLocal) {
            Remove-SzaFileDoItem -Path $Path -Permanent -NoUndo -IgnoreErrors
            return
        }
        $payload = ([ordered]@{
            schema         = 1
            repoRoot       = [string]$obj.repoRoot
            reason         = [string]$obj.reason
            updatedAt      = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
            needsLocal     = $true
            needsPortfolio = $false
        } | ConvertTo-Json -Compress)
        $tmp = "$Path.tmp-$PID"
        Set-SzaFileDoText -Path $tmp -Content $payload -Replace
        Move-SzaFileDoReplace -Source $tmp -Destination $Path
    } catch { }
}

try {
    $lookup = Find-PqRegisteredRepo -ProjectRoot $ProjectRoot
    if (-not $lookup.ok) { throw $lookup.error }
    if (-not $lookup.found) {
        Clear-SyncDirtyMarker $DirtyMarker
        exit 0
    }
    $qp = [string]$lookup.queuePath
    if (-not (Test-SzaFileDoPath -Path $qp -PathType Leaf -DotNet)) {
        throw "portfolio queue not found: $qp (run pq queue -Init)"
    }
    $result = Sync-PqRegisteredQueues -Path $qp -Registry $lookup.registry -Key ([string]$lookup.repo.key) -Fast:$Fast
    if (-not $result.ok) {
        throw "$($result.error): $($result.message)"
    }
    Clear-SyncDirtyMarker $DirtyMarker
    if ($result.changed) {
        Write-Output "pq sync: $($result.added) added, $($result.updated) updated, $($result.removed) removed"
    } else {
        Write-Output 'pq sync: no change'
    }
    exit 0
} catch {
    [Console]::Error.WriteLine("portfolio sync: $($_.Exception.Message)")
    exit 2
}
