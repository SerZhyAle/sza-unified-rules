<#
.SYNOPSIS
    Ship the finished rows of the release plan, then archive what is proven shipped (TASK-FLOW 0.55 rule 16, steps 2 and 3).
.DESCRIPTION
    Run once per release, after the release is proven live: by the release skill (Phase 8) and by the canon's own
    deploy. It edits no file itself: it calls release-queue.ps1 -Ship once for the current marker (capturing all ready
    rows with numeric packages up to the marker under that single release number), puts the marker on the next package,
    then calls archive.ps1 -FromShipment for every Verified ledger row that is on neither side of the plan and records a
    shipment with a release version (TASK-FLOW 0.52). A Verified row with no such shipment - never planned, or shipped
    without -Version - stays active until someone archives it with a reason, and is counted. Rows under the unscheduled
    heading or a later package stay and are counted. -Version is recorded on each shipment; -Release (if given) must
    match current-next-release; -Exclude <ids> (CANONR-0334) names ready rows that stay out of the shipment - each keeps
    its package and ships with the next release; the ids are passed to release-queue.ps1 -Ship, which refuses (exit 1,
    a dry run included) an id that is not a ready row of the current or an earlier package; -DryRun changes nothing;
    -KeepCurrent is retired (TASK-FLOW 0.55) and refused with exit 1.
    Exit codes: 0 shipped, or nothing was ready; 1 a ship or an archive call failed or -Release/-KeepCurrent refused;
    2 cannot verify - no queue file, or no positive numeric current-next-release marker.
#>
[CmdletBinding()]
param([string] $Version = '', [string] $Release = '', [string] $Exclude = '', [switch] $DryRun, [switch] $KeepCurrent)

. (Join-Path $PSScriptRoot '..\_profile.ps1')
trap { Write-Host $_ -ForegroundColor Red; exit 1 }
. (Join-Path $PSScriptRoot '_lib.ps1')
. (Join-Path $PSScriptRoot '_release-prep.ps1')

if ($KeepCurrent) {
    Write-Output "ship-package: -KeepCurrent is retired (TASK-FLOW 0.55): every shipment spends its release number and advances current-next-release by 1"
    exit 1
}

$shipVersion = ''
if (-not [string]::IsNullOrWhiteSpace($Version)) {
    $shipVersion = Resolve-ShipVersion -Version $Version
    if ($shipVersion -notmatch '^\d\S*$') {
        Write-Output "ship-package: -Version '$Version' is not a parsable release version (expected a leading digit, optional single 'v' prefix) - nothing shipped"
        exit 1
    }
}

$pwsh = if ([Environment]::ProcessPath) { [Environment]::ProcessPath } else { 'pwsh' }
$queueTool = Join-Path $PSScriptRoot 'release-queue.ps1'
$archiveTool = Join-Path $PSScriptRoot 'archive.ps1'
if (-not (Test-SzaFileDoPath -Path (Get-ReleaseQueuePath))) {
    Write-Output "ship-package: no queue file at $(Get-SzaPath 'releaseQueue' -Relative) - nothing shipped"; exit 2
}
$fileMarker = [string](Get-CurrentRelease)
if ($fileMarker -notmatch '^\d+$' -or [int]$fileMarker -lt 1) {
    Write-Output "ship-package: no numeric current-next-release marker (got '$fileMarker') - nothing shipped"; exit 2
}
if ($Release -and $Release -cne $fileMarker) {
    Write-Output "ship-package: -Release '$Release' does not match current-next-release: $fileMarker (TASK-FLOW 0.55: only the current release package may ship)"
    exit 1
}
$marker = $fileMarker
$markerNo = [int]$marker
$nextNo = $markerNo + 1

    # A row keeps its package when it finishes, so a row that finished after its package shipped sits under an
    # earlier number: every ready row with a numeric package <= marker ships under the current release number.
    # CANONR-0334: a row named in -Exclude stays out of that count - it keeps its package and ships with the next
    # release, and the ship call below carries the same list, so both scripts leave the same rows out.
$excludeIds = @{}
if (-not [string]::IsNullOrWhiteSpace($Exclude)) {
    foreach ($token in ($Exclude -split ',')) {
        $name = $token.Trim()
        if ($name) { $excludeIds[$name] = $true }
    }
}
$shippingIds = @{}
$stay = 0
$leftOut = New-Object System.Collections.Generic.List[string]
$ledgerStatus = @{}
$records = Read-Catalog
foreach ($record in $records) { $ledgerStatus[[string]$record.id] = [string]$record.status }
$readyLines = Read-ReleaseReady
foreach ($line in $readyLines) {
    if ($line.Kind -ne 'ticket') { continue }
    if (-not (Test-ReleaseReadyStatus -Status $ledgerStatus[[string]$line.Id])) { continue }
    $package = [string]$line.Release
    if ($excludeIds.ContainsKey([string]$line.Id)) {
        if ($package -match '^\d+$' -and [int]$package -le $markerNo) { $leftOut.Add([string]$line.Id) }
        else { $stay++ }
        continue
    }
    if ($package -match '^\d+$' -and [int]$package -le $markerNo) { $shippingIds[[string]$line.Id] = $true }
    else { $stay++ }
}
if ($leftOut.Count -gt 0) {
    Write-Output ("ship-package: {0} ready row(s) left out by -Exclude, package kept for the next release: {1}" -f $leftOut.Count, ($leftOut -join ', '))
}
if ($shippingIds.Count -gt 0) {
    $argv = @('-NoProfile', '-File', $queueTool, '-Ship', '-Release', $marker)
    if ($shipVersion) { $argv += @('-Version', $shipVersion) }
    if ($Exclude) { $argv += @('-Exclude', $Exclude) }
    if ($DryRun) { $argv += '-DryRun' }
    & $pwsh @argv | ForEach-Object { Write-Output "$_" }
    if ($LASTEXITCODE -ne 0) {
        Write-Output "ship-package: release-queue -Ship -Release $marker exited $LASTEXITCODE - stopped before the archive sweep"
        exit 1
    }
    if ($DryRun) { Write-Output "ship-package: DRY RUN - the marker would go to $nextNo" }
} else {
    Write-Output "ship-package: nothing ready in package $marker or earlier"
}
if ($stay -gt 0) { Write-Output "ship-package: $stay ready row(s) stay (unscheduled, or a package after $marker)" }

# TASK-FLOW 0.82 section 57 items B-C (CANONR-0709): a published release closes release preparation
# and removes **Stage:** after-release headers from open tickets.
if ($shippingIds.Count -gt 0 -or $shipVersion) {
    $rpSpecsDir = Get-SzaPath 'specsDir'
    $rpState = Read-ReleasePrepState -SpecsDir $rpSpecsDir -EmitWarning
    if ($rpState.open) {
        if ($DryRun) {
            Write-Output "ship-package: DRY RUN - would close release preparation (phase '$($rpState.phase)') and remove **Stage:** after-release headers"
        } else {
            $rpClosed = Close-ReleasePrepState -SpecsDir $rpSpecsDir -ClosedBy 'release' -Note "published release $shipVersion" -ProjectRoot (Get-SzaProjectRoot)
            Write-Output ("ship-package: closed release preparation (removed after-release header from {0} ticket(s))" -f $rpClosed.removedFrom.Count)
        }
    }
}

    # The sweep takes only what the plan no longer holds and what a recorded shipment proves, so it can never drop
    # a row that has not shipped. A shipment an older tool wrote is put on its row first.
if (-not $DryRun) { Save-LegacyPlanImport }
$planned = @{}
$queueLines = Read-ReleaseQueue
foreach ($line in $queueLines) { if ($line.Kind -eq 'ticket') { $planned[[string]$line.Id] = $true } }
$readyNow = Read-ReleaseReady
foreach ($line in $readyNow) {
    if ($line.Kind -ne 'ticket') { continue }
    if ($DryRun -and $shippingIds.ContainsKey([string]$line.Id)) { continue }
    $planned[[string]$line.Id] = $true
}
$ids = New-Object System.Collections.Generic.List[string]
$unproven = New-Object System.Collections.Generic.List[string]
$sweep = (Read-PlanRecords).Active
foreach ($record in $sweep) {
    $id = [string]$record.id
    if ([string]$record.status -ne 'Verified' -or $planned.ContainsKey($id)) { continue }
    $proven = ($null -ne (Get-ShippedArchiveReason -Record $record)) -or ($DryRun -and $shipVersion -and $shippingIds.ContainsKey($id))
    if ($proven) { $ids.Add($id) } else { $unproven.Add($id) }
}
if ($unproven.Count -gt 0) {
    Write-Output ("ship-package: {0} Verified ticket(s) stay - no recorded shipment with a release version; archive each with a reason: {1}" -f $unproven.Count, ($unproven -join ', '))
}
if ($ids.Count -eq 0) { Write-Output 'ship-package: no shipped Verified ticket to archive'; exit 0 }
if ($DryRun) {
    Write-Output ("ship-package: DRY RUN - would archive {0} Verified ticket(s): {1}" -f $ids.Count, ($ids -join ', ')); exit 0
}
& $pwsh -NoProfile -File $archiveTool -Id ($ids -join ',') -FromShipment | ForEach-Object { Write-Output "$_" }
if ($LASTEXITCODE -ne 0) {
    Write-Output "ship-package: archive exited $LASTEXITCODE - the ids it names as failed stay in the ledger"; exit 1
}
Write-Output ("ship-package: archived {0} Verified ticket(s)" -f $ids.Count)
exit 0
