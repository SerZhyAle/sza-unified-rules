[CmdletBinding(DefaultParameterSetName = 'Uniform')]
param(
    [Parameter(ParameterSetName = 'Uniform', Mandatory)][string[]] $Id,
    [Parameter(ParameterSetName = 'Uniform')]
    [string] $Status,
    [Parameter(ParameterSetName = 'Uniform')]
    [ValidateRange(0,100)]
    [int]    $Priority = -1,
    # S2581: one reason for the whole batch, which is the semantics a bulk block already has -
    # a batch entering Block* is entering it for one shared cause. Added with the gate rather
    # than after it: without a note channel here the gate would not refuse a bad write, it
    # would silently remove this script's ability to set any Block* status at all.
    [Parameter(ParameterSetName = 'Uniform')]
    [Alias('Note')]
    [string] $StatusNote = $null,
    [Parameter(ParameterSetName = 'BatchFile', Mandatory)][string] $BatchFile,
    [Parameter(ParameterSetName = 'BatchJson', Mandatory)][string] $BatchJson,
    [switch] $Sync
)

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')

. (Join-Path $PSScriptRoot '..\_profile.ps1')

if ($PSBoundParameters.ContainsKey('Status')) {
    $refusal = Get-SzaStatusRefusal $Status
    if ($refusal) { Write-Error $refusal -ErrorAction Continue; exit 1 }
}

# CANONR-1566: while the write mode of this project is `program`, the resident ticket program writes the batch (this
# same script, in its warm process). A change it does not cover, no answer or any error: the code below runs as before.
$programAnswer = $null
try {
    . (Join-Path $PSScriptRoot '..\lib\ticket-write-client.ps1')
    $programAnswer = Get-SzaProgramScript -Harness (Split-Path -Parent $PSScriptRoot) -Name 'bulk-update' -Bound $PSBoundParameters
} catch { $programAnswer = $null }
if ($null -ne $programAnswer) {
    Write-SzaProgramAnswer $programAnswer
    exit ([int]$programAnswer.exit)
}

$cmdTimer = $null
# Convert terminating errors (Write-Error, throw, provider errors) into
# the documented `exit 1` so callers can rely on $LASTEXITCODE.
trap {
    if ($null -ne $cmdTimer) { Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 1 }
    Write-Host $_ -ForegroundColor Red
    exit 1
}

. (Join-Path $PSScriptRoot '_lib.ps1')
$script:SzaWriteSync = [bool]$Sync
$cmdTimer = Start-SzaCommandTiming -Command 'bulk-update'
Repair-PendingOverviewRefresh

if ($PSCmdlet.ParameterSetName -in @('BatchFile', 'BatchJson')) {
    $batchRaw = if ($PSCmdlet.ParameterSetName -eq 'BatchFile') {
        if (-not (Test-SzaFileDoPath -Path $BatchFile -PathType Leaf)) {
            Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 2
            Write-Error "Batch file '$BatchFile' does not exist." -ErrorAction Continue
            exit 2
        }
        Get-SzaFileDoText -Path (Resolve-SzaFileDoRealPath -Path $BatchFile)
    } else { $BatchJson }
    if ([string]::IsNullOrWhiteSpace($batchRaw)) {
        Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 2
        Write-Error 'Batch JSON input is empty.' -ErrorAction Continue
        exit 2
    }
    try {
        $batchItems = ConvertFrom-Json -InputObject $batchRaw -NoEnumerate -ErrorAction Stop
    } catch {
        Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 2
        Write-Error "Malformed batch JSON: $($_.Exception.Message)" -ErrorAction Continue
        exit 2
    }
    if ($null -eq $batchItems -or $batchItems -is [string] -or $batchItems -isnot [System.Collections.IEnumerable]) {
        Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 2
        Write-Error 'Batch JSON must be an array of update objects.' -ErrorAction Continue
        exit 2
    }
    $batchList = @($batchItems)
    if ($batchList.Count -eq 0) {
        Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 2
        Write-Error 'Batch JSON array is empty.' -ErrorAction Continue
        exit 2
    }

    $ops = New-Object System.Collections.Generic.List[object]
    $vocab = @(Get-SzaProfileValue 'grammar.statusVocabulary')
    $preErrors = New-Object System.Collections.Generic.List[string]
    for ($bi = 0; $bi -lt $batchList.Count; $bi++) {
        $it = $batchList[$bi]
        if ($null -eq $it -or $it -is [string] -or $it -is [ValueType]) {
            $preErrors.Add("Batch item [$bi] is not an object."); continue
        }
        $props = $it.PSObject.Properties
        $bId = if ($null -ne $props['id']) { [string]$props['id'].Value } else { '' }
        if (-not $bId -or -not (Test-SzaTicketId $bId)) {
            $preErrors.Add("Batch item [$bi] invalid id '$bId'."); continue
        }
        $hasStatus = ($null -ne $props['status'] -and $null -ne $props['status'].Value -and [string]$props['status'].Value -ne '')
        $bStatus = if ($hasStatus) { [string]$props['status'].Value } else { '' }
        if ($hasStatus -and ($vocab -cnotcontains $bStatus)) {
            $preErrors.Add("Batch item [$bi] ($bId) invalid status '$bStatus'."); continue
        }
        $hasPri = ($null -ne $props['priority'] -and $null -ne $props['priority'].Value)
        $bPri = if ($hasPri) { [int]$props['priority'].Value } else { -1 }
        if ($hasPri -and ($bPri -lt 0 -or $bPri -gt 100)) {
            $preErrors.Add("Batch item [$bi] ($bId) invalid priority '$bPri'."); continue
        }
        $hasTier = ($null -ne $props['tier'] -and $null -ne $props['tier'].Value)
        $bTier = if ($hasTier) { [int]$props['tier'].Value } else { -1 }
        $hasTitle = ($null -ne $props['title'] -and $null -ne $props['title'].Value)
        $bTitle = if ($hasTitle) { [string]$props['title'].Value } else { $null }
        if ($hasTitle) {
            if ($bTitle -match '[\x00-\x1f]') { $preErrors.Add("Batch item [$bi] ($bId) invalid title (control char)."); continue }
            if ($bTitle.Trim().Length -gt 80) { $preErrors.Add("Batch item [$bi] ($bId) title exceeds 80 chars."); continue }
        }
        $hasNote = ($null -ne $props['statusNote'] -and $null -ne $props['statusNote'].Value)
        $bNote = if ($hasNote) { [string]$props['statusNote'].Value } else { $null }
        $hasExpected = ($null -ne $props['expectedStatus'] -and $null -ne $props['expectedStatus'].Value -and [string]$props['expectedStatus'].Value -ne '')
        $bExpected = if ($hasExpected) { [string]$props['expectedStatus'].Value } else { '' }
        if (-not ($hasStatus -or $hasPri -or $hasTier -or $hasTitle -or $hasNote)) {
            $preErrors.Add("Batch item [$bi] ($bId) specifies no fields to update."); continue
        }
        $ops.Add([pscustomobject]@{
            id = $bId; hasStatus = $hasStatus; status = $bStatus; hasPri = $hasPri; priority = $bPri
            hasTier = $hasTier; tier = $bTier; hasTitle = $hasTitle; title = $bTitle
            hasNote = $hasNote; statusNote = $bNote; hasExpected = $hasExpected; expectedStatus = $bExpected
        })
    }
    if ($preErrors.Count -gt 0) {
        foreach ($e in $preErrors) { Write-Error $e -ErrorAction Continue }
        Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 2
        exit 2
    }

    $allRecords = [System.Collections.Generic.List[object]]::new()
    $hookMoves = [System.Collections.Generic.List[hashtable]]::new()
    $results = New-Object System.Collections.Generic.List[string]
    $probeErrors = New-Object System.Collections.Generic.List[string]
    $chatNotes = New-Object System.Collections.Generic.List[object]

    Enter-CatalogLock
    try {
        foreach ($r in (Read-Catalog)) { $allRecords.Add($r) }
        $indexMap = @{}
        for ($i = 0; $i -lt $allRecords.Count; $i++) { $indexMap[[string]$allRecords[$i].id] = $i }
        $archiveList = $null
        $archiveMap = $null

        $seenBatchIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $errors = New-Object System.Collections.Generic.List[string]
        $resolvedOps = New-Object System.Collections.Generic.List[object]

        foreach ($op in $ops) {
            $rid = Resolve-CatalogId -Id $op.id
            if (-not $seenBatchIds.Add($rid)) {
                $errors.Add("Duplicate id '$rid' in batch."); continue
            }
            $fromArchive = $false
            $old = $null
            if ($indexMap.ContainsKey($rid)) {
                $old = $allRecords[$indexMap[$rid]]
            } else {
                if ($null -eq $archiveList) {
                    $archiveList = @(Read-JsonlFile -Path (Get-ArchivePath))
                    $archiveMap = @{}
                    foreach ($ar in $archiveList) { $archiveMap[[string]$ar.id] = $ar }
                }
                if ($archiveMap.ContainsKey($rid)) {
                    $old = $archiveMap[$rid]
                    $fromArchive = $true
                }
            }
            if ($null -eq $old) {
                $errors.Add("Record '$rid' not found."); continue
            }
            if ($op.hasExpected -and [string]$old.status -cne $op.expectedStatus) {
                $errors.Add("Cannot update '$rid': expected status '$($op.expectedStatus)', found '$($old.status)'.")
                continue
            }
            $resolvedOps.Add([pscustomobject]@{ id = $rid; op = $op; old = $old; fromArchive = $fromArchive })
        }

        if ($errors.Count -gt 0) {
            foreach ($e in $errors) { Write-Error $e -ErrorAction Continue }
            Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 1
            exit 1
        }

        $now = Get-Now
        $oldRecords = @{}
        $oldArchiveRecords = @{}
        $checkerPath = Join-Path $PSScriptRoot 'check-owner-inputs.ps1'
        $hasOwnerChecker = (Test-SzaFileDoPath -Path $checkerPath)
        $fixedKeys = @('id','name','status','priority','tier','file','created','updated')
        $pendingUpdates = New-Object System.Collections.Generic.List[object]

        foreach ($item in $resolvedOps) {
            $rid = $item.id
            $op = $item.op
            $old = $item.old
            $oldStatus = [string]$old.status

            $updated = [pscustomobject]@{
                id       = [string]$old.id
                name     = [string]$old.name
                status   = if ($op.hasStatus) { $op.status } else { $oldStatus }
                priority = if ($op.hasPri) { $op.priority } else { [int]$old.priority }
                file     = [string]$old.file
                created  = [string]$old.created
                updated  = $now
            }
            if ($old.PSObject.Properties.Name -contains 'tier' -and $null -ne $old.tier -and "$($old.tier)" -ne '') {
                $updated | Add-Member -NotePropertyName 'tier' -NotePropertyValue ([int]$old.tier)
            }
            foreach ($prop in $old.PSObject.Properties) {
                if ($fixedKeys -notcontains $prop.Name -and -not ($updated.PSObject.Properties.Name -contains $prop.Name)) {
                    $updated | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value
                }
            }
            if ($op.hasTier -and $op.tier -ge 0) {
                if ($updated.PSObject.Properties.Name -contains 'tier') { $updated.tier = $op.tier }
                else { $updated | Add-Member -NotePropertyName 'tier' -NotePropertyValue $op.tier }
            }
            if ($op.hasTitle) {
                $cleanTitle = $op.title.Trim()
                if ($cleanTitle -eq '') {
                    if ($updated.PSObject.Properties.Name -contains 'title') { $updated.PSObject.Properties.Remove('title') }
                } elseif ($updated.PSObject.Properties.Name -contains 'title') { $updated.title = $cleanTitle }
                else { $updated | Add-Member -NotePropertyName 'title' -NotePropertyValue $cleanTitle }
            }
            $resolvedNote = $null
            if ($op.hasNote) {
                $resolvedNote = $op.statusNote
                if ($op.statusNote -ne '') {
                    if ($updated.PSObject.Properties.Name -contains 'statusNote') { $updated.statusNote = $op.statusNote }
                    else { $updated | Add-Member -NotePropertyName 'statusNote' -NotePropertyValue $op.statusNote }
                } elseif ($updated.PSObject.Properties.Name -contains 'statusNote') {
                    $updated.PSObject.Properties.Remove('statusNote')
                }
            } elseif ($op.hasStatus -and $oldStatus -ne $updated.status -and $updated.status -notlike 'Block*') {
                $resolvedNote = ''
                if ($updated.PSObject.Properties.Name -contains 'statusNote') { $updated.PSObject.Properties.Remove('statusNote') }
            }

            try { Assert-Record -Record $updated }
            catch { $errors.Add("$rid : $($_.Exception.Message)"); continue }

            if ($op.hasStatus) {
                try {
                    Assert-ClosingGates -Id $rid -OldStatus $oldStatus -NewStatus $updated.status `
                        -StatusNote ([string]$op.statusNote) -NoteSupplied $op.hasNote -DeferProbeExit
                } catch { $errors.Add("$rid : $($_.Exception.Message)"); continue }
            } elseif ($op.hasNote -and $oldStatus -eq 'Archived') {
                try { Assert-ArchiveReason -Id $rid -OldStatus 'Archived' -Reason $op.statusNote -Supplied $true }
                catch { $errors.Add("$rid : $($_.Exception.Message)"); continue }
            }

            if ($op.hasStatus -and $updated.status -eq 'Approved' -and $oldStatus -ne 'Approved' -and $hasOwnerChecker) {
                $checkerOut = & $checkerPath -Id $rid 2>&1
                if ($LASTEXITCODE -ne 0) {
                    $errors.Add("Cannot promote '$rid' to Approved: $(($checkerOut | ForEach-Object { "$_" }) -join ' ')")
                    continue
                }
            }

            $pendingUpdates.Add([pscustomobject]@{
                id = $rid; old = $old; oldStatus = $oldStatus; updated = $updated
                fromArchive = $item.fromArchive; hasStatus = $op.hasStatus; hasNote = $op.hasNote
                resolvedNote = $resolvedNote
            })
        }

        if ($errors.Count -gt 0) {
            foreach ($e in $errors) { Write-Error $e -ErrorAction Continue }
            Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 1
            exit 1
        }

        # Apply in-memory map updates
        foreach ($pu in $pendingUpdates) {
            if ($pu.fromArchive) {
                $oldArchiveRecords[$pu.id] = $pu.old
                $allRecords.Add($pu.updated)
                $indexMap[$pu.id] = $allRecords.Count - 1
            } else {
                $oldRecords[$pu.id] = $pu.old
                $allRecords[$indexMap[$pu.id]] = $pu.updated
            }
            if ($pu.hasStatus) {
                $hookMoves.Add(@{ Id = $pu.id; Old = $pu.oldStatus; New = [string]$pu.updated.status; NoteChanged = $pu.hasNote })
                if ($pu.oldStatus -cne [string]$pu.updated.status) {
                    $chatNotes.Add([pscustomobject]@{ id = $pu.id; from = $pu.oldStatus; to = [string]$pu.updated.status })
                }
            }
            $results.Add(("{0} {1} -> {2} (priority: {3})" -f $pu.id, $pu.oldStatus, $pu.updated.status, $pu.updated.priority))
        }

        # Probe exit batch
        $leavingIds = @($hookMoves | Where-Object { $_.Old -eq 'BlockNeedUserTest' -and $_.New -ne 'BlockNeedUserTest' } | ForEach-Object { $_.Id } | Select-Object -Unique)
        if ($leavingIds.Count -gt 0) {
            $probeVerdict = @{}
            if ($leavingIds.Count -gt 1 -and [bool](Get-SzaProfileValue 'probes.removeOnExit')) {
                try { $probeVerdict = Invoke-ProbeRemovalBatch -Id $leavingIds }
                catch { foreach ($lid in $leavingIds) { $probeVerdict[$lid] = $_.Exception.Message } }
            } else {
                foreach ($lid in $leavingIds) {
                    $mv = @($hookMoves | Where-Object { $_.Id -eq $lid })[0]
                    try { Invoke-ProbeExitStep -Id $lid -OldStatus 'BlockNeedUserTest' -NewStatus $mv.New; $probeVerdict[$lid] = $null }
                    catch { $probeVerdict[$lid] = $_.Exception.Message }
                }
            }
            foreach ($lid in $leavingIds) {
                $refusal = $probeVerdict[$lid]
                if ($null -eq $refusal) { continue }
                $probeErrors.Add("$lid : $refusal")
                if ($oldRecords.ContainsKey($lid)) {
                    $allRecords[$indexMap[$lid]] = $oldRecords[$lid]
                } elseif ($oldArchiveRecords.ContainsKey($lid)) {
                    $allRecords.RemoveAt($indexMap[$lid])
                }
                foreach ($m in @($hookMoves | Where-Object { $_.Id -eq $lid })) { [void]$hookMoves.Remove($m) }
                foreach ($r in @($results | Where-Object { $_ -like "$lid *" })) { [void]$results.Remove($r) }
            }
        }

        # Rule 70 home moves
        foreach ($pu in $pendingUpdates) {
            if (-not $pu.hasStatus) { continue }
            $curRec = $allRecords[$indexMap[$pu.id]]
            if ($null -eq $curRec -or @($probeErrors | Where-Object { $_ -like "$($pu.id) : *" }).Count -gt 0) { continue }
            $homeMove = Move-SpecToStatusHome -Record $curRec -OldStatus $pu.oldStatus -NewStatus ([string]$curRec.status)
            if ($homeMove.moved) { $curRec.file = $homeMove.file }
            if ($homeMove.note) { Write-Host ("  {0}: spec file {1}" -f $pu.id, $homeMove.note) -ForegroundColor DarkGray }
        }

        $archivedNow = @($allRecords | Where-Object { $_.status -eq 'Archived' })
        $activeNow   = @($allRecords | Where-Object { $_.status -ne 'Archived' })
        $revivedIds  = @($pendingUpdates | Where-Object { $_.fromArchive -and $_.updated.status -ne 'Archived' } | ForEach-Object { $_.id })
        if ($archivedNow.Count -gt 0 -or $revivedIds.Count -gt 0) {
            $movingOutIds = @($archivedNow | ForEach-Object { $_.id }) + $revivedIds
            $existingArchive = Read-JsonlFile -Path (Get-ArchivePath)
            $mergedArchive = @($existingArchive | Where-Object { $movingOutIds -notcontains $_.id }) + $archivedNow
            Write-ArchiveCatalog -Records ([object[]]$mergedArchive)
        }
        Write-Catalog -Records ([object[]]$activeNow)

        foreach ($pu in $pendingUpdates) {
            if (-not ($pu.hasStatus -or $pu.hasNote)) { continue }
            $curRec = $allRecords[$indexMap[$pu.id]]
            if ($null -eq $curRec) { continue }
            $statusChanged = $pu.hasStatus -and ($pu.oldStatus -cne [string]$curRec.status)
            $quizDay = if ($statusChanged -and $curRec.status -eq 'BlockQuestions') { Get-QuizEntryDay ([string]$curRec.updated) } else { $null }
            [void](Sync-SpecHeaderStatus -PathRef $curRec.file -Status $curRec.status -StatusNote $pu.resolvedNote -QuizEntryDay $quizDay -PreserveMtime:(-not $statusChanged))
        }
    } finally {
        Exit-CatalogLock
    }

    foreach ($line in $results) { Write-Output $line }
    if ($hookMoves.Count -gt 0) {
        . (Join-Path $PSScriptRoot '_block-links-hook.ps1')
        foreach ($move in $hookMoves) {
            Invoke-BlockLinksHook -Id $move.Id -OldStatus $move.Old -NewStatus $move.New -NoteChanged:([bool]$move.NoteChanged)
        }
    }
    if ($chatNotes.Count -gt 0) {
        try {
            & {
                Set-StrictMode -Off
                if (-not (Test-SzaFunction New-AgentChatMessage)) {
                    $lockLib = Get-SzaHarnessScript 'locks/agent-lock.ps1'
                    if (Test-SzaFileDoPath -Path $lockLib) { . $lockLib }
                }
                if (Test-SzaFunction New-AgentChatMessage) {
                    foreach ($cn in $chatNotes) {
                        $null = New-AgentChatMessage -Kind status -Ticket $cn.id -Note ("{0} -> {1}" -f $cn.from, $cn.to)
                    }
                }
            } *> $null
        } catch { }
    }
    $finalCode = if ($probeErrors.Count -gt 0) {
        foreach ($e in $probeErrors) { Write-Error $e -ErrorAction Continue }
        1
    } else { 0 }
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode $finalCode
    exit $finalCode
}

$Id = @($Id | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

if (-not $PSBoundParameters.ContainsKey('Status') -and $Priority -lt 0) {
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 1
    Write-Error "At least one of -Status or -Priority must be provided."
    exit 1
}

# Read once, outside the loop: '' (clear the note) and omitted (leave it alone) are different
# intents, and only the binder can tell them apart (S2581).
$noteSupplied = $PSBoundParameters.ContainsKey('StatusNote')

# Phase 1: validate all ids before touching the journal
$errors = New-Object System.Collections.Generic.List[string]
$allRecords = [System.Collections.Generic.List[object]]::new()
# S1437: read -> mutate -> write is one critical section. Two processes holding the same
# snapshot lose one change entirely - the later write replaces the whole journal.
Enter-CatalogLock
foreach ($r in (Read-Catalog)) { $allRecords.Add($r) }

# TASK-FLOW 0.37: a former id of a ticket renamed by the prefix migration names that ticket.
$Id = @($Id | ForEach-Object { if (Test-SzaTicketId $_) { Resolve-CatalogId -Id $_ } else { $_ } })
$indexMap = @{}
for ($i = 0; $i -lt $allRecords.Count; $i++) {
    $indexMap[$allRecords[$i].id] = $i
}

foreach ($ticketId in $Id) {
    if (-not (Test-SzaTicketId $ticketId)) {
        $errors.Add("Invalid id '$ticketId' (must match $(Get-SzaTicketIdDisplay)).")
        continue
    }
    if (-not $indexMap.ContainsKey($ticketId)) {
        $errors.Add("Record '$ticketId' not found.")
    }
    elseif ($Status -eq 'Archived') {
        # TASK-FLOW 0.52: judged before the probe batch below touches a file.
        $problem = Test-ArchiveReason -Record $allRecords[$indexMap[$ticketId]] -Reason $(if ($noteSupplied) { $StatusNote })
        if ($null -ne $problem) { $errors.Add("Cannot archive '$ticketId': $problem.") }
    }
}

if ($errors.Count -gt 0) {
    foreach ($e in $errors) { Write-Error $e }
    exit 1
}

# Phase 2: apply changes in memory and assert
$now = Get-Now
$results = New-Object System.Collections.Generic.List[string]
$hookMoves = [System.Collections.Generic.List[hashtable]]::new()
$oldRecords = @{}

foreach ($ticketId in $Id) {
    $idx = $indexMap[$ticketId]
    $old = $allRecords[$idx]
    $oldStatus = $old.status

    $updated = [pscustomobject]@{
        id       = [string]$old.id
        name     = [string]$old.name
        status   = if ($PSBoundParameters.ContainsKey('Status')) { $Status } else { [string]$old.status }
        priority = if ($Priority -ge 0) { $Priority } else { [int]$old.priority }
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

    # S2581: apply the batch note the way update.ps1 applies its own - set when non-empty,
    # remove when explicitly blank, and auto-clear on any status change that lands on a non-Block*
    # status so a stale reason cannot outlive the state it described (S2796; it used to fire only on
    # the way out of a Block* status, which left a Partial/Broken note on a Verified ticket).
    if ($noteSupplied) {
        if ($StatusNote -ne '') {
            if ($updated.PSObject.Properties.Name -contains 'statusNote') { $updated.statusNote = $StatusNote }
            else { $updated | Add-Member -NotePropertyName 'statusNote' -NotePropertyValue $StatusNote }
        }
        elseif ($updated.PSObject.Properties.Name -contains 'statusNote') {
            $updated.PSObject.Properties.Remove('statusNote')
        }
    }
    elseif ($PSBoundParameters.ContainsKey('Status') -and $oldStatus -ne $updated.status -and $updated.status -notlike 'Block*') {
        if ($updated.PSObject.Properties.Name -contains 'statusNote') {
            $updated.PSObject.Properties.Remove('statusNote')
        }
    }

    try { Assert-Record -Record $updated }
    catch { $errors.Add("$ticketId : $($_.Exception.Message)") }

    # This script writes the journal itself rather than delegating to update.ps1, so the
    # closing gates have to be invoked here too - otherwise a batch is a way to close a
    # ticket around them. Collected as an error rather than thrown, matching the batch
    # contract: every ticket is judged, then the whole batch aborts if any failed.
    if ($PSBoundParameters.ContainsKey('Status')) {
        # CANONR-0236: every gate is judged with the probe exit step deferred; the probes are removed
        # only after the whole batch passed, below, so a refusal leaves every probe where it was.
        try {
            Assert-ClosingGates -Id $ticketId -OldStatus $oldStatus -NewStatus $updated.status `
                -StatusNote ([string]$StatusNote) -NoteSupplied $noteSupplied -DeferProbeExit
        }
        catch { $errors.Add("$ticketId : $($_.Exception.Message)") }
    }

    $oldRecords[$ticketId] = $old
    $allRecords[$idx] = $updated
    $hookMoves.Add(@{ Id = $ticketId; Old = [string]$oldStatus; New = [string]$updated.status })
    $results.Add(("{0} {1} -> {2} (priority: {3})" -f $ticketId, $oldStatus, $updated.status, $updated.priority))
}

if ($errors.Count -gt 0) {
    foreach ($e in $errors) { Write-Error $e }
    exit 1
}

# Phase 2a - CANONR-0236: the BlockNeedUserTest exit step, after every gate of every ticket passed.
# S0056: two or more leaving tickets with probes.removeOnExit true share one batch (one scan, one lock,
# one absence check); otherwise each takes the per-ticket step. A ticket the remover refuses keeps its
# old record and is reported; the others are applied (the archive.ps1 contract), and the call exits 1.
$probeErrors = New-Object System.Collections.Generic.List[string]
if ($PSBoundParameters.ContainsKey('Status') -and $Status -ne 'BlockNeedUserTest') {
    $leavingIds = @($hookMoves | Where-Object { $_.Old -eq 'BlockNeedUserTest' } | ForEach-Object { $_.Id } | Select-Object -Unique)
    $probeVerdict = @{}
    if ($leavingIds.Count -gt 1 -and [bool](Get-SzaProfileValue 'probes.removeOnExit')) {
        try { $probeVerdict = Invoke-ProbeRemovalBatch -Id $leavingIds -NewStatus $Status }
        catch { foreach ($leavingId in $leavingIds) { $probeVerdict[$leavingId] = $_.Exception.Message } }
    }
    else {
        foreach ($leavingId in $leavingIds) {
            try { Invoke-ProbeExitStep -Id $leavingId -OldStatus 'BlockNeedUserTest' -NewStatus $Status; $probeVerdict[$leavingId] = $null }
            catch { $probeVerdict[$leavingId] = $_.Exception.Message }
        }
    }
    foreach ($leavingId in $leavingIds) {
        $refusal = $probeVerdict[$leavingId]
        if ($null -eq $refusal) { continue }
        $probeErrors.Add("$leavingId : $refusal")
        $allRecords[$indexMap[$leavingId]] = $oldRecords[$leavingId]
        foreach ($m in @($hookMoves | Where-Object { $_.Id -eq $leavingId })) { [void]$hookMoves.Remove($m) }
        foreach ($r in @($results | Where-Object { $_ -like "$leavingId *" })) { [void]$results.Remove($r) }
    }
}

# Phase 2b - TASK-FLOW rule 70 (S0076): a ticket entering Implemented, Verified or BlockNeedUserTest takes its spec
# file (and folder) into paths.specArchiveDir, one leaving them for an open status brings them back. Every gate has
# passed (they read each file where its row still names it) and the lock is held; the new `file` is written by the
# journal write below. Best effort, noted per ticket on the host stream so the result lines stay as they were.
if ($PSBoundParameters.ContainsKey('Status')) {
    foreach ($move in $hookMoves) {
        $moveRec = $allRecords[$indexMap[$move.Id]]
        $homeMove = Move-SpecToStatusHome -Record $moveRec -OldStatus $move.Old -NewStatus $move.New
        if ($homeMove.moved) { $moveRec.file = $homeMove.file }
        if ($homeMove.note) { Write-Host ("  {0}: spec file {1}" -f $move.Id, $homeMove.note) -ForegroundColor DarkGray }
    }
}

# Phase 3: atomic writes, routing newly-Archived records into the archive journal.
# (Reviving an archived id is out of scope for bulk - use update.ps1 for that.)
$archivedNow = @($allRecords | Where-Object { $_.status -eq 'Archived' })
$activeNow   = @($allRecords | Where-Object { $_.status -ne 'Archived' })
if ($archivedNow.Count -gt 0) {
    $movingIds = @($archivedNow | ForEach-Object { $_.id })
    $existingArchive = Read-JsonlFile -Path (Get-ArchivePath)
    $mergedArchive = @($existingArchive | Where-Object { $movingIds -notcontains $_.id }) + $archivedNow
    Write-ArchiveCatalog -Records ([object[]]$mergedArchive)
}
Write-Catalog -Records ([object[]]$activeNow)

# Phase 4: mirror each new status into its spec file's **Status:** header so the
# in-file header never drifts from the journal (shared fail-soft helper; only on
# status changes - a priority-only batch leaves headers untouched).
if ($PSBoundParameters.ContainsKey('Status')) {
    $quizEntries = @{}
    foreach ($move in $hookMoves) {
        if ($move.Old -ne 'BlockQuestions' -and $move.New -eq 'BlockQuestions') {
            $quizEntries[$move.Id] = Get-QuizEntryDay $now
        }
    }
    foreach ($ticketId in @($hookMoves | ForEach-Object { $_.Id })) {
        $rec = $allRecords[$indexMap[$ticketId]]
        # S2581: the note reaches the header too, so `**Status note:**` cannot say one thing in
        # the spec while the journal says another. $null when omitted, which the helper reads as
        # "leave the header's note alone".
        $headerNote = if ($noteSupplied) { $StatusNote } else { $null }
        [void](Sync-SpecHeaderStatus -PathRef $rec.file -Status $rec.status -StatusNote $headerNote -QuizEntryDay $quizEntries[$ticketId])
    }
}

Exit-CatalogLock

foreach ($line in $results) { Write-Output $line }

# TASK-FLOW rule 69, per ticket, after the lock: back-links on entry into BlockByOtherTask, releases after a move.
if ($PSBoundParameters.ContainsKey('Status')) {
    . (Join-Path $PSScriptRoot '_block-links-hook.ps1')
    foreach ($move in $hookMoves) {
        Invoke-BlockLinksHook -Id $move.Id -OldStatus $move.Old -NewStatus $move.New -NoteChanged:$noteSupplied
    }
}
$finalCode = if ($probeErrors.Count -gt 0) {
    foreach ($e in $probeErrors) { Write-Error $e -ErrorAction Continue }
    1
} else { 0 }
Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode $finalCode
exit $finalCode
