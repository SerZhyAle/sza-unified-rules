# OUTREACH-REGISTRY 0.1 (schema "1") idempotent storage, deduplication, staleness, and retry engine.
# Portable harness library: no hardcoded project paths or product literals.

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '_schema.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) {
    . (Join-Path $PSScriptRoot '../lib/filedo-cli.ps1')
}

function Read-OutreachStore {
    <#
    .SYNOPSIS
    Reads an outreach registry JSON store from disk, or returns an empty store if missing.
    #>
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (-not (Test-SzaFileDoPath -Path $Path)) {
        return [ordered]@{
            schema       = $script:OutreachSchemaVersion
            records      = @()
            sourceStatus = [ordered]@{}
        }
    }

    $raw = Get-SzaFileDoText -Path $Path
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return [ordered]@{
            schema       = $script:OutreachSchemaVersion
            records      = @()
            sourceStatus = [ordered]@{}
        }
    }

    $parsed = $raw | ConvertFrom-Json -Depth 16
    $records = @()
    $parsedRecords = Get-OutreachPropertyValue -Object $parsed -Name 'records'
    if ($null -ne $parsedRecords) {
        $records = @($parsedRecords)
    }

    $sourceStatus = [ordered]@{}
    $parsedStatus = Get-OutreachPropertyValue -Object $parsed -Name 'sourceStatus'
    if ($null -ne $parsedStatus) {
        if ($parsedStatus -is [System.Collections.IDictionary]) {
            foreach ($k in $parsedStatus.Keys) {
                $sourceStatus[$k] = $parsedStatus[$k]
            }
        }
        else {
            foreach ($p in $parsedStatus.PSObject.Properties) {
                $sourceStatus[$p.Name] = $p.Value
            }
        }
    }

    return [ordered]@{
        schema       = $script:OutreachSchemaVersion
        records      = $records
        sourceStatus = $sourceStatus
    }
}

function Write-OutreachStore {
    <#
    .SYNOPSIS
    Writes an outreach registry store atomically as UTF-8 (no BOM) JSON.
    #>
    param(
        [Parameter(Mandatory = $true)]
        [object]$Store,
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $dir = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($dir) -and -not (Test-SzaFileDoPath -Path $dir)) {
        New-SzaFileDoDirectory -Path $dir -Permanent
    }

    $json = $Store | ConvertTo-Json -Depth 16
    $tempPath = "$Path.tmp.$([System.Guid]::NewGuid().ToString('N'))"
    try {
        Set-SzaFileDoText -Path $tempPath -Content $json -Replace
        Move-SzaFileDoReplace -Source $tempPath -Destination $Path
    }
    finally {
        if (Test-SzaFileDoPath -Path $tempPath) {
            Remove-SzaFileDoItem -Path $tempPath -Permanent -NoUndo -IgnoreErrors
        }
    }
}

function ConvertTo-OutreachDateTimeOffset {
    param(
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value) {
        return $null
    }
    if ($Value -is [DateTimeOffset]) {
        return $Value.ToUniversalTime()
    }
    if ($Value -is [DateTime]) {
        return [DateTimeOffset]::new($Value.ToUniversalTime())
    }
    $text = [string]$Value
    if ([string]::IsNullOrWhiteSpace($text)) {
        return $null
    }
    $parsed = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse(
            $text.Trim(),
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::RoundtripKind,
            [ref]$parsed
        )) {
        return $parsed.ToUniversalTime()
    }
    return $null
}

function Copy-OutreachObjectToOrdered {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Object
    )

    $out = [ordered]@{}
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($k in $Object.Keys) {
            $out[$k] = $Object[$k]
        }
    }
    else {
        foreach ($p in $Object.PSObject.Properties) {
            $out[$p.Name] = $p.Value
        }
    }
    return $out
}

function Merge-OutreachRegistryRecord {
    <#
    .SYNOPSIS
    Idempotently merges a validated outreach record into a store, enforcing
    sourceId deduplication, staleness rejection, manual-entry preservation,
    unknown-field preservation, and explicit unavailable/access-restricted tracking.
    #>
    param(
        [Parameter(Mandatory = $true)]
        [object]$Store,
        [Parameter(Mandatory = $true)]
        [object]$Record,
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [array]$Sources = $null
    )

    $validation = if ($null -ne $Sources) {
        Test-OutreachRegistryRecord -Record $Record -AllowedSources $Sources
    }
    else {
        Test-OutreachRegistryRecord -Record $Record
    }
    if (-not $validation.valid) {
        return [ordered]@{
            ok        = $false
            action    = 'rejected'
            sourceKey = $null
            errors    = $validation.errors
            record    = $null
        }
    }

    $normalizedRecord = ConvertTo-NormalizedOutreachRecord -Record $Record
    $incoming = Copy-OutreachObjectToOrdered -Object $normalizedRecord
    $sourceKey = Get-OutreachCanonicalSourceId -SourceId $incoming['sourceId']
    $incomingObserved = ConvertTo-OutreachDateTimeOffset -Value $incoming['observedAt']
    $incomingUpdated = ConvertTo-OutreachDateTimeOffset -Value (Get-OutreachPropertyValue -Object $incoming -Name 'updatedAt')

    # Update per-source observation tracking
    if (-not ($Store['sourceStatus'] -is [System.Collections.IDictionary])) {
        $Store['sourceStatus'] = [ordered]@{}
    }
    $prevSourceStatus = $null
    if ($Store['sourceStatus'].Contains($sourceKey)) {
        $prevSourceStatus = Copy-OutreachObjectToOrdered -Object $Store['sourceStatus'][$sourceKey]
    }
    else {
        $prevSourceStatus = [ordered]@{}
    }

    $prevLastObs = ConvertTo-OutreachDateTimeOffset -Value (Get-OutreachPropertyValue -Object $prevSourceStatus -Name 'lastObservedAt')
    if ($null -eq $prevLastObs -or $incomingObserved -ge $prevLastObs) {
        $prevSourceStatus['lastObservedAt'] = $incoming['observedAt']
        $prevSourceStatus['lastState'] = $incoming['state']
    }
    if ($incoming['state'] -notin @('unavailable', 'access-restricted')) {
        $prevSuccess = ConvertTo-OutreachDateTimeOffset -Value (Get-OutreachPropertyValue -Object $prevSourceStatus -Name 'lastSuccessfulObservedAt')
        if ($null -eq $prevSuccess -or $incomingObserved -ge $prevSuccess) {
            $prevSourceStatus['lastSuccessfulObservedAt'] = $incoming['observedAt']
        }
    }
    $Store['sourceStatus'][$sourceKey] = $prevSourceStatus

    # Find existing record by canonical sourceId
    $recordsList = [System.Collections.Generic.List[object]]::new()
    if ($null -ne $Store['records']) {
        foreach ($r in $Store['records']) {
            $recordsList.Add($r)
        }
    }

    $existingIndex = -1
    for ($i = 0; $i -lt $recordsList.Count; $i++) {
        $candSourceId = Get-OutreachPropertyValue -Object $recordsList[$i] -Name 'sourceId'
        if ($null -ne $candSourceId) {
            $candKey = Get-OutreachCanonicalSourceId -SourceId $candSourceId
            if ($candKey -eq $sourceKey) {
                $existingIndex = $i
                break
            }
        }
    }

    if ($existingIndex -lt 0) {
        $recordsList.Add($incoming)
        $Store['records'] = $recordsList.ToArray()
        return [ordered]@{
            ok        = $true
            action    = 'inserted'
            sourceKey = $sourceKey
            errors    = @()
            record    = $incoming
        }
    }

    $existing = Copy-OutreachObjectToOrdered -Object $recordsList[$existingIndex]
    $existingObserved = ConvertTo-OutreachDateTimeOffset -Value (Get-OutreachPropertyValue -Object $existing -Name 'observedAt')
    $existingUpdated = ConvertTo-OutreachDateTimeOffset -Value (Get-OutreachPropertyValue -Object $existing -Name 'updatedAt')

    # Rule 11: Stale observations must never regress newer state or overwrite fresher timestamps
    if ($null -ne $existingObserved -and $incomingObserved -lt $existingObserved) {
        return [ordered]@{
            ok        = $true
            action    = 'skipped-stale'
            sourceKey = $sourceKey
            errors    = @()
            record    = $existing
        }
    }
    if ($null -ne $existingObserved -and $incomingObserved -eq $existingObserved -and $null -ne $existingUpdated -and $null -ne $incomingUpdated -and $incomingUpdated -lt $existingUpdated) {
        return [ordered]@{
            ok        = $true
            action    = 'skipped-stale'
            sourceKey = $sourceKey
            errors    = @()
            record    = $existing
        }
    }

    # Rule 10: Manual-entry preservation
    $existingProv = Get-OutreachPropertyValue -Object $existing -Name 'provenance'
    $existingMethod = [string](Get-OutreachPropertyValue -Object $existingProv -Name 'method')
    $incomingProv = Get-OutreachPropertyValue -Object $incoming -Name 'provenance'
    $incomingMethod = [string](Get-OutreachPropertyValue -Object $incomingProv -Name 'method')

    $isExistingManual = $existingMethod -in @('manual', 'owner-action')
    $isIncomingManual = $incomingMethod -in @('manual', 'owner-action')

    if ($isExistingManual -and -not $isIncomingManual) {
        # Enrich only missing fields; preserve manual fields, state, provenance, approvalRef, notes
        foreach ($k in $incoming.Keys) {
            if ($k -in @('state', 'provenance', 'notes')) {
                continue
            }
            if (-not $existing.Contains($k) -or $null -eq $existing[$k] -or ([string]$existing[$k] -eq '')) {
                $existing[$k] = $incoming[$k]
            }
        }
        $existing['observedAt'] = $incoming['observedAt']
        $recordsList[$existingIndex] = $existing
        $Store['records'] = $recordsList.ToArray()
        return [ordered]@{
            ok        = $true
            action    = 'enriched-manual'
            sourceKey = $sourceKey
            errors    = @()
            record    = $existing
        }
    }

    # Rule 6 & 12: Preserve lastKnownState when transitioning to unavailable / access-restricted
    $merged = Copy-OutreachObjectToOrdered -Object $existing
    foreach ($k in $incoming.Keys) {
        $merged[$k] = $incoming[$k]
    }

    if ($incoming['state'] -in @('unavailable', 'access-restricted')) {
        $priorState = [string](Get-OutreachPropertyValue -Object $existing -Name 'state')
        if ($priorState -notin @('unavailable', 'access-restricted', '')) {
            $merged['lastKnownState'] = $priorState
        }
        elseif ($existing.Contains('lastKnownState')) {
            $merged['lastKnownState'] = $existing['lastKnownState']
        }
    }

    $recordsList[$existingIndex] = $merged
    $Store['records'] = $recordsList.ToArray()
    return [ordered]@{
        ok        = $true
        action    = 'updated'
        sourceKey = $sourceKey
        errors    = @()
        record    = $merged
    }
}

function Invoke-OutreachWithRetry {
    <#
    .SYNOPSIS
    Executes a collector/fetch scriptblock with bounded retries. On exhaustion,
    returns an explicit unavailable or access-restricted status with observedAt,
    reason, and preserved prior state (never zero activity).
    #>
    param(
        [Parameter(Mandatory = $true)]
        [scriptblock]$Action,
        [Parameter(Mandatory = $false)]
        [ValidateRange(1, 10)]
        [int]$MaxAttempts = 3,
        [Parameter(Mandatory = $false)]
        [ValidateRange(0, 5000)]
        [int]$DelayMs = 0,
        [Parameter(Mandatory = $false)]
        [string]$PriorState = ''
    )

    $lastError = ''
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            $result = & $Action
            return [ordered]@{
                ok       = $true
                attempts = $attempt
                result   = $result
            }
        }
        catch {
            $lastError = $_.Exception.Message
            if ($attempt -lt $MaxAttempts -and $DelayMs -gt 0) {
                if ($DelayMs -ge 1000) { Wait-SzaFileDoDuration -Duration "${DelayMs}ms" }
                else { Start-Sleep -Milliseconds $DelayMs }
            }
        }
    }

    $fallbackState = 'unavailable'
    if ($lastError -match '(?i)(captcha|sign-in|signin|login|401|403|forbidden|anti-bot|access-restricted)') {
        $fallbackState = 'access-restricted'
    }

    return [ordered]@{
        ok             = $false
        attempts       = $MaxAttempts
        state          = $fallbackState
        observedAt     = [DateTimeOffset]::UtcNow.ToString('o')
        reason         = $lastError
        lastKnownState = $PriorState
    }
}

function Get-OutreachStoreSummary {
    <#
    .SYNOPSIS
    Summarizes an outreach registry store without collapsing unavailable or
    access-restricted sources into zero activity.
    #>
    param(
        [Parameter(Mandatory = $true)]
        [object]$Store
    )

    $records = @()
    $rawRecords = Get-OutreachPropertyValue -Object $Store -Name 'records'
    if ($null -ne $rawRecords) {
        $records = @($rawRecords)
    }

    $byState = [ordered]@{}
    foreach ($s in $script:OutreachAllowedStates) {
        $byState[$s] = 0
    }

    foreach ($r in $records) {
        $st = [string](Get-OutreachPropertyValue -Object $r -Name 'state')
        if ($byState.Contains($st)) {
            $byState[$st] = $byState[$st] + 1
        }
    }

    $unavailableCount = $byState['unavailable']
    $restrictedCount = $byState['access-restricted']

    return [ordered]@{
        totalRecords          = $records.Count
        byState               = $byState
        unavailableCount      = $unavailableCount
        accessRestrictedCount = $restrictedCount
        hasUnverifiedSources  = ($unavailableCount -gt 0 -or $restrictedCount -gt 0)
    }
}
