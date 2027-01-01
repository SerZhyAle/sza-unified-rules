[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Id,
    [Parameter(Mandatory)]
    [ValidateSet('Verified','Archived')]
    [string] $Status,
    # TASK-FLOW 0.52: the one-line reason an archived ticket keeps in statusNote; required with -Status Archived.
    [Alias('StatusNote','Note')]
    [string] $Reason,
    [switch] $Sync
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')

# CANONR-1565: while the write mode of this project is `program`, the resident ticket program closes the ticket (this
# same script, in its warm process). A change it does not cover, no answer or any error: the code below runs as before.
$programAnswer = $null
try {
    . (Join-Path $PSScriptRoot '..\lib\ticket-write-client.ps1')
    $programAnswer = Get-SzaProgramScript -Harness (Split-Path -Parent $PSScriptRoot) -Name 'close' -Bound $PSBoundParameters
} catch { $programAnswer = $null }
if ($null -ne $programAnswer) {
    Write-SzaProgramAnswer $programAnswer
    exit ([int]$programAnswer.exit)
}

# Convert terminating errors (Write-Error, throw, provider errors) into
# the documented `exit 1` so callers can rely on $LASTEXITCODE.
$cmdTimer = $null
trap {
    if ($null -ne $cmdTimer) { Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 1 }
    Write-Host $_ -ForegroundColor Red
    exit 1
}

. (Join-Path $PSScriptRoot '_lib.ps1')
$script:SzaWriteSync = [bool]$Sync
$cmdTimer = Start-SzaCommandTiming -Command 'close'
Repair-PendingOverviewRefresh

if (-not (Test-SzaTicketId $Id)) { throw "Invalid -Id '$Id' (must match $(Get-SzaTicketIdDisplay))." }
# TASK-FLOW 0.37: former ids are resolved inside Enter-CatalogLock from the parsed journal (CANONR-1219).

$records = [System.Collections.Generic.List[object]]::new()
# S1437: read -> mutate -> write is one critical section. Two processes holding the same
# snapshot lose one change entirely - the later write replaces the whole journal.
Enter-CatalogLock
foreach ($r in (Read-Catalog)) { $records.Add($r) }

$idx = -1
for ($i = 0; $i -lt $records.Count; $i++) {
    if ($records[$i].id -eq $Id) { $idx = $i; break }
}
if ($idx -lt 0) {
    for ($i = 0; $i -lt $records.Count; $i++) {
        if (Test-RecordFormerId -Record $records[$i] -Id $Id) {
            $Id = [string]$records[$i].id
            $idx = $i
            break
        }
    }
}
if ($idx -lt 0) {
    Write-Error "Record '$Id' not found."
    exit 1
}

$old = $records[$idx]
$oldStatus = $old.status

if ($oldStatus -match '^Block') {
    Write-Error "Unblock first: update.ps1 -Id $Id -Status <previous>"
    exit 1
}

# Closing gates run here, before anything is written. This is the path /spec-check uses
# (close-and-log.ps1 -> close.ps1), so a gate wired only into update.ps1 would never fire
# on the way tickets are actually closed. Archived is filtered out inside the function.
$gatesWatch = [Diagnostics.Stopwatch]::StartNew()
Assert-ClosingGates -Id $Id -OldStatus $oldStatus -NewStatus $Status `
    -StatusNote ([string]$Reason) -NoteSupplied ($PSBoundParameters.ContainsKey('Reason'))
Add-SzaPhaseSince 'gates' $gatesWatch

$today = Get-Today
$now   = Get-Now

$updated = [pscustomobject]@{
    id       = [string]$old.id
    name     = [string]$old.name
    status   = [string]$Status
    priority = [int]$old.priority
    file     = [string]$old.file
    created  = [string]$old.created
    updated  = $now
}
if ($old.PSObject.Properties.Name -contains 'tier' -and $null -ne $old.tier -and "$($old.tier)" -ne '') {
    $updated | Add-Member -NotePropertyName 'tier' -NotePropertyValue ([int]$old.tier)
}
$fixedKeys = @('id','name','status','priority','tier','file','created','updated')
foreach ($prop in $old.PSObject.Properties) {
    if ($fixedKeys -notcontains $prop.Name -and -not ($updated.PSObject.Properties.Name -contains $prop.Name)) {
        $updated | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value
    }
}
$headerNote = $null
if ($Status -eq 'Archived') {
    Set-PlanProp -Record $updated -Name 'statusNote' -Value $Reason
    $headerNote = $Reason
}

Assert-Record -Record $updated

# TASK-FLOW rule 70 (S0076): closing to Verified takes the spec file (and folder) into paths.specArchiveDir; the gates
# above have read it where the row still names it. Best effort, never a failed close.
$homeMove = Move-SpecToStatusHome -Record $updated -OldStatus ([string]$oldStatus) -NewStatus ([string]$Status)
if ($homeMove.moved) { $updated.file = $homeMove.file }
if ($homeMove.note) { Write-Host ("  spec file {0}" -f $homeMove.note) -ForegroundColor DarkGray }

# Closing to Archived relocates the record into the archive journal; closing to
# Verified keeps it in the active journal.
if ($Status -eq 'Archived') {
    Add-ArchiveRecord -Record $updated
    $remaining = @($records | Where-Object { $_.id -ne $Id })
    Write-Catalog -Records ([object[]]$remaining)
} else {
    $records[$idx] = $updated
    Write-Catalog -Records $records.ToArray()
}

# Mirror the terminal status into the spec file header the same way update.ps1 does,
# so closing a ticket cannot leave the human-readable spec stale.
# S2512: unconditional for update.ps1's reason - gated on the journal having moved, a re-close at
# the same status skipped the header and left a divergence with no CLI cure. This is the closing
# path, so the transitions it skipped were the latest and most expensive ones a ticket makes.
$headerWrote = $false
$syncedSpecText = $null
if ((Sync-SpecHeaderStatus -PathRef $updated.file -Status $Status -StatusNote $headerNote -Wrote ([ref]$headerWrote) -TextOut ([ref]$syncedSpecText)) -and $headerWrote) {
    Write-Host ("  header synced -> {0}" -f $Status) -ForegroundColor DarkGray
}

if ($script:ProjectionPending -and (Test-SzaWriteAsync) -and $env:SZA_BLOCK_LINKS -ne '0') {
    if (-not (Test-SzaFunction Get-SzaPendingBlockLinks)) { . (Join-Path $PSScriptRoot '_block-links-hook.ps1') }
    $script:PendingDeferredBlockLinks = @(Get-SzaPendingBlockLinks -Id $Id -OldStatus $oldStatus -NewStatus $Status -FileRef ([string]$updated.file) -SpecText $syncedSpecText)
}

Exit-CatalogLock

Write-Output ("{0} {1} -> {2} [closed {3}]" -f $Id, $oldStatus, $Status, $today)

# TASK-FLOW rule 69: a closed ticket releases the tickets it held.
if (-not (Test-SzaFunction Invoke-BlockLinksHook)) { . (Join-Path $PSScriptRoot '_block-links-hook.ps1') }
Invoke-BlockLinksHook -Id $Id -OldStatus $oldStatus -NewStatus $Status -FileRef ([string]$updated.file) -SpecText $syncedSpecText
Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 0
exit 0
