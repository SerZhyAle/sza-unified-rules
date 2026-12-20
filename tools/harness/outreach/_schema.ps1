# OUTREACH-REGISTRY 0.1 (schema "1") validation and normalization.
# Portable harness library: no hardcoded project paths or product literals.

Set-StrictMode -Version Latest

$script:OutreachSchemaVersion = '1'
$script:OutreachAllowedKinds = @(
    'review',
    'forum-thread',
    'promotion',
    'reply',
    'release-post'
)
$script:OutreachOutwardKinds = @(
    'reply',
    'promotion',
    'release-post'
)
$script:OutreachAllowedStates = @(
    'discovered',
    'drafted',
    'pending-approval',
    'published',
    'updated',
    'archived',
    'unavailable',
    'access-restricted'
)

function Test-OutreachUtcIso8601 {
    param(
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value) {
        return $false
    }
    if ($Value -is [DateTimeOffset]) {
        return $true
    }
    if ($Value -is [DateTime]) {
        return ($Value.Kind -eq [DateTimeKind]::Utc)
    }
    if ($Value -isnot [string]) {
        return $false
    }
    $text = $Value.Trim()
    if ([string]::IsNullOrWhiteSpace($text)) {
        return $false
    }
    # Require explicit UTC 'Z' or explicit offset (+HH:MM / -HH:MM)
    if ($text -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$') {
        return $false
    }
    $parsed = [DateTimeOffset]::MinValue
    return [DateTimeOffset]::TryParse(
        $text,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [System.Globalization.DateTimeStyles]::RoundtripKind,
        [ref]$parsed
    )
}

function Get-OutreachPropertyValue {
    param(
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object]$Object,
        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    if ($null -eq $Object) {
        return $null
    }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) {
            return $Object[$Name]
        }
        return $null
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) {
        return $prop.Value
    }
    return $null
}

function Get-OutreachCanonicalSourceId {
    <#
    .SYNOPSIS
    Returns a deterministic canonical key for an outreach record's sourceId.
    #>
    param(
        [Parameter(Mandatory = $true)]
        [object]$SourceId
    )

    $platform = (Get-OutreachPropertyValue -Object $SourceId -Name 'platform')
    $kind = (Get-OutreachPropertyValue -Object $SourceId -Name 'kind')
    $externalId = (Get-OutreachPropertyValue -Object $SourceId -Name 'externalId')

    $p = if ($platform -is [string]) { $platform.Trim().ToLowerInvariant() } else { '' }
    $k = if ($kind -is [string]) { $kind.Trim().ToLowerInvariant() } else { '' }
    $e = if ($externalId -is [string]) { $externalId.Trim() } else { '' }

    return "$p|$k|$e"
}

function Test-OutreachSourceDeclaration {
    <#
    .SYNOPSIS
    Validates a product source declaration (or array of declarations).
    Each declaration must have a non-empty platform and valid kind (or kinds array).
    #>
    param(
        [Parameter(Mandatory = $true)]
        [AllowNull()]
        [object]$Declarations
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Declarations) {
        $errors.Add('Source declarations must not be null.')
        return [pscustomobject]@{
            Valid  = $false
            Errors = @($errors)
        }
    }

    $items = if ($Declarations -is [System.Collections.IEnumerable] -and $Declarations -isnot [string] -and $Declarations -isnot [System.Collections.IDictionary]) {
        @($Declarations)
    } else {
        @($Declarations)
    }

    $index = 0
    foreach ($decl in $items) {
        $platform = Get-OutreachPropertyValue -Object $decl -Name 'platform'
        if ($platform -isnot [string] -or [string]::IsNullOrWhiteSpace($platform)) {
            $errors.Add("Source declaration[$index]: 'platform' must be a non-empty string.")
        }

        $kind = Get-OutreachPropertyValue -Object $decl -Name 'kind'
        $kinds = Get-OutreachPropertyValue -Object $decl -Name 'kinds'
        if ($null -ne $kind) {
            if ($kind -isnot [string] -or $script:OutreachAllowedKinds -notcontains $kind.Trim()) {
                $errors.Add("Source declaration[$index]: 'kind' ('$kind') must be one of: $($script:OutreachAllowedKinds -join ', ').")
            }
        } elseif ($null -ne $kinds) {
            $kindList = @($kinds)
            if ($kindList.Count -eq 0) {
                $errors.Add("Source declaration[$index]: 'kinds' must not be empty.")
            }
            foreach ($k in $kindList) {
                if ($k -isnot [string] -or $script:OutreachAllowedKinds -notcontains $k.Trim()) {
                    $errors.Add("Source declaration[$index]: 'kinds' contains invalid kind '$k'.")
                }
            }
        } else {
            $errors.Add("Source declaration[$index]: must declare 'kind' or 'kinds'.")
        }
        $index++
    }

    return [pscustomobject]@{
        Valid  = ($errors.Count -eq 0)
        Errors = @($errors)
    }
}

function ConvertTo-NormalizedOutreachRecord {
    <#
    .SYNOPSIS
    Normalizes an outreach registry record while preserving all unknown fields (forward-compatible round-trip).
    #>
    param(
        [Parameter(Mandatory = $true)]
        [object]$Record
    )

    $copy = [ordered]@{}
    if ($Record -is [System.Collections.IDictionary]) {
        foreach ($key in $Record.Keys) {
            $copy[$key] = $Record[$key]
        }
    } else {
        foreach ($prop in $Record.PSObject.Properties) {
            $copy[$prop.Name] = $prop.Value
        }
    }

    if ($copy.Contains('kind') -and $copy['kind'] -is [string]) {
        $copy['kind'] = $copy['kind'].Trim().ToLowerInvariant()
    }
    if ($copy.Contains('state') -and $copy['state'] -is [string]) {
        $copy['state'] = $copy['state'].Trim().ToLowerInvariant()
    }

    if ($copy.Contains('sourceId') -and $null -ne $copy['sourceId']) {
        $sid = [ordered]@{}
        $rawSid = $copy['sourceId']
        if ($rawSid -is [System.Collections.IDictionary]) {
            foreach ($k in $rawSid.Keys) {
                $sid[$k] = $rawSid[$k]
            }
        } else {
            foreach ($p in $rawSid.PSObject.Properties) {
                $sid[$p.Name] = $p.Value
            }
        }
        if ($sid.Contains('platform') -and $sid['platform'] -is [string]) {
            $sid['platform'] = $sid['platform'].Trim().ToLowerInvariant()
        }
        if ($sid.Contains('kind') -and $sid['kind'] -is [string]) {
            $sid['kind'] = $sid['kind'].Trim().ToLowerInvariant()
        }
        if ($sid.Contains('externalId') -and $sid['externalId'] -is [string]) {
            $sid['externalId'] = $sid['externalId'].Trim()
        }
        if ($sid.Contains('url') -and $sid['url'] -is [string]) {
            $sid['url'] = $sid['url'].Trim()
        }
        $copy['sourceId'] = [pscustomobject]$sid
    }

    if ($copy.Contains('provenance') -and $null -ne $copy['provenance']) {
        $prov = [ordered]@{}
        $rawProv = $copy['provenance']
        if ($rawProv -is [System.Collections.IDictionary]) {
            foreach ($k in $rawProv.Keys) {
                $prov[$k] = $rawProv[$k]
            }
        } else {
            foreach ($p in $rawProv.PSObject.Properties) {
                $prov[$p.Name] = $p.Value
            }
        }
        if ($prov.Contains('actor') -and $prov['actor'] -is [string]) {
            $prov['actor'] = $prov['actor'].Trim()
        }
        if ($prov.Contains('method') -and $prov['method'] -is [string]) {
            $prov['method'] = $prov['method'].Trim().ToLowerInvariant()
        }
        if ($prov.Contains('approvalRef') -and $prov['approvalRef'] -is [string]) {
            $prov['approvalRef'] = $prov['approvalRef'].Trim()
        }
        $copy['provenance'] = [pscustomobject]$prov
    }

    return [pscustomobject]$copy
}

function Test-OutreachRegistryRecord {
    <#
    .SYNOPSIS
    Validates an outreach registry record against OUTREACH-REGISTRY 0.1 (schema "1").
    Optionally checks the record's source against AllowedSources declarations.
    #>
    param(
        [Parameter(Mandatory = $true)]
        [AllowNull()]
        [object]$Record,
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object[]]$AllowedSources = $null
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Record) {
        $errors.Add('Record must not be null.')
        return [pscustomobject]@{
            Valid             = $false
            Errors            = @($errors)
            CanonicalSourceId = ''
            NormalizedRecord  = $null
        }
    }

    $normalized = ConvertTo-NormalizedOutreachRecord -Record $Record

    # Rule 1: schema == "1" and kind in closed set
    $schema = Get-OutreachPropertyValue -Object $normalized -Name 'schema'
    if ($schema -isnot [string] -or $schema -ne $script:OutreachSchemaVersion) {
        $errors.Add("OUTREACH-REGISTRY rule 1: 'schema' must be string '$($script:OutreachSchemaVersion)'.")
    }

    $kind = Get-OutreachPropertyValue -Object $normalized -Name 'kind'
    if ($kind -isnot [string] -or $script:OutreachAllowedKinds -notcontains $kind) {
        $errors.Add("OUTREACH-REGISTRY rule 1: 'kind' ('$kind') must be one of: $($script:OutreachAllowedKinds -join ', ').")
    }

    # Rule 2: stable sourceId (platform, kind, externalId, optional url)
    $sourceId = Get-OutreachPropertyValue -Object $normalized -Name 'sourceId'
    $canonicalId = ''
    if ($null -eq $sourceId) {
        $errors.Add("OUTREACH-REGISTRY rule 2: 'sourceId' is required.")
    } else {
        $sidPlatform = Get-OutreachPropertyValue -Object $sourceId -Name 'platform'
        $sidKind = Get-OutreachPropertyValue -Object $sourceId -Name 'kind'
        $sidExternalId = Get-OutreachPropertyValue -Object $sourceId -Name 'externalId'
        $sidUrl = Get-OutreachPropertyValue -Object $sourceId -Name 'url'

        if ($sidPlatform -isnot [string] -or [string]::IsNullOrWhiteSpace($sidPlatform)) {
            $errors.Add("OUTREACH-REGISTRY rule 2: 'sourceId.platform' must be a non-empty string.")
        }
        if ($sidKind -isnot [string] -or [string]::IsNullOrWhiteSpace($sidKind)) {
            $errors.Add("OUTREACH-REGISTRY rule 2: 'sourceId.kind' must be a non-empty string.")
        } elseif ($kind -is [string] -and $sidKind -ne $kind) {
            $errors.Add("OUTREACH-REGISTRY rule 2: 'sourceId.kind' ('$sidKind') must match record 'kind' ('$kind').")
        }
        if ($sidExternalId -isnot [string] -or [string]::IsNullOrWhiteSpace($sidExternalId)) {
            $errors.Add("OUTREACH-REGISTRY rule 2: 'sourceId.externalId' must be a non-empty string.")
        }
        if ($null -ne $sidUrl -and ($sidUrl -isnot [string] -or [string]::IsNullOrWhiteSpace($sidUrl))) {
            $errors.Add("OUTREACH-REGISTRY rule 2: 'sourceId.url' when present must be a non-empty string.")
        }
        $canonicalId = Get-OutreachCanonicalSourceId -SourceId $sourceId

        # Rule 8 & 9: product source declarations & unsupported source rejection
        if ($null -ne $AllowedSources) {
            $matched = $false
            foreach ($decl in $AllowedSources) {
                $declPlatform = Get-OutreachPropertyValue -Object $decl -Name 'platform'
                if ($declPlatform -isnot [string] -or $declPlatform.Trim().ToLowerInvariant() -ne $sidPlatform) {
                    continue
                }
                $declKind = Get-OutreachPropertyValue -Object $decl -Name 'kind'
                $declKinds = Get-OutreachPropertyValue -Object $decl -Name 'kinds'
                if ($null -ne $declKind -and $declKind.Trim().ToLowerInvariant() -eq $sidKind) {
                    $matched = $true
                    break
                }
                if ($null -ne $declKinds) {
                    foreach ($dk in @($declKinds)) {
                        if ($dk -is [string] -and $dk.Trim().ToLowerInvariant() -eq $sidKind) {
                            $matched = $true
                            break
                        }
                    }
                    if ($matched) { break }
                }
            }
            if (-not $matched) {
                $errors.Add("OUTREACH-REGISTRY rule 9: unsupported source (platform='$sidPlatform', kind='$sidKind') is not declared in product sources.")
            }
        }
    }

    # Rule 3: observation timestamps
    $observedAt = Get-OutreachPropertyValue -Object $normalized -Name 'observedAt'
    if (-not (Test-OutreachUtcIso8601 -Value $observedAt)) {
        $errors.Add("OUTREACH-REGISTRY rule 3: 'observedAt' is required and must be a valid UTC ISO-8601 timestamp.")
    }
    $publishedAt = Get-OutreachPropertyValue -Object $normalized -Name 'publishedAt'
    if ($null -ne $publishedAt -and -not (Test-OutreachUtcIso8601 -Value $publishedAt)) {
        $errors.Add("OUTREACH-REGISTRY rule 3: 'publishedAt' must be a valid UTC ISO-8601 timestamp.")
    }
    $updatedAt = Get-OutreachPropertyValue -Object $normalized -Name 'updatedAt'
    if ($null -ne $updatedAt -and -not (Test-OutreachUtcIso8601 -Value $updatedAt)) {
        $errors.Add("OUTREACH-REGISTRY rule 3: 'updatedAt' must be a valid UTC ISO-8601 timestamp.")
    }

    # Rule 4: state vocabulary and outward approvalRef
    $state = Get-OutreachPropertyValue -Object $normalized -Name 'state'
    if ($state -isnot [string] -or $script:OutreachAllowedStates -notcontains $state) {
        $errors.Add("OUTREACH-REGISTRY rule 4: 'state' ('$state') must be one of: $($script:OutreachAllowedStates -join ', ').")
    }

    # Rule 5: provenance
    $provenance = Get-OutreachPropertyValue -Object $normalized -Name 'provenance'
    if ($null -eq $provenance) {
        $errors.Add("OUTREACH-REGISTRY rule 5: 'provenance' is required.")
    } else {
        $actor = Get-OutreachPropertyValue -Object $provenance -Name 'actor'
        $method = Get-OutreachPropertyValue -Object $provenance -Name 'method'
        $approvalRef = Get-OutreachPropertyValue -Object $provenance -Name 'approvalRef'

        if ($actor -isnot [string] -or [string]::IsNullOrWhiteSpace($actor)) {
            $errors.Add("OUTREACH-REGISTRY rule 5: 'provenance.actor' must be a non-empty string.")
        }
        if ($method -isnot [string] -or [string]::IsNullOrWhiteSpace($method)) {
            $errors.Add("OUTREACH-REGISTRY rule 5: 'provenance.method' must be a non-empty string.")
        }
        if ($state -eq 'published' -and $script:OutreachOutwardKinds -contains $kind) {
            if ($approvalRef -isnot [string] -or [string]::IsNullOrWhiteSpace($approvalRef)) {
                $errors.Add("OUTREACH-REGISTRY rule 4/5: published '$kind' record requires non-empty 'provenance.approvalRef'.")
            }
        }
    }

    return [pscustomobject]@{
        Valid             = ($errors.Count -eq 0)
        Errors            = @($errors)
        CanonicalSourceId = $canonicalId
        NormalizedRecord  = $normalized
    }
}
