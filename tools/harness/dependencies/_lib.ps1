#requires -Version 7.5
<#
    Shared helpers of the dependency-library tools (contract DEPENDENCY-LIBRARY, schema "1"): library root
    resolution, JSON reading that keeps timestamps as text, the validators and the triage-band computation.
    Dot-sourced by validate-inventory.ps1, merge-library.ps1 and query-library.ps1; runs nothing by itself.
#>
Set-StrictMode -Version Latest
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

$script:DlEcosystems = 'nuget', 'gradle', 'gomod', 'npm', 'pip', 'binary', 'native-lib', 'sdk', 'installer', 'font-asset', 'other'
$script:DlDirectOrTransitive = 'direct', 'transitive', 'bundled-binary', 'build-tool', 'runtime-sdk'
$script:DlScope = 'runtime', 'build', 'test', 'installer'
$script:DlCoupling = 'isolated', 'moderate', 'deep', 'core-architecture'
$script:DlCopyleft = 'none', 'weak', 'strong', 'network', 'proprietary', 'unknown'
$script:DlCommercial = 'yes', 'conditional', 'no', 'unknown'
$script:DlPatentLevel = 'none', 'low', 'medium', 'high', 'critical', 'unknown'
$script:DlVerdict = 'keep', 'drop', 'rewrite-self', 'replace-alternative', 'undecided'
$script:DlRewrite = 'trivial', 'small', 'medium', 'large', 'impractical'
$script:DlOwnerDecision = 'pending', 'approved', 'rejected', 'deferred'

function Resolve-DlLibraryRoot([string] $LibraryRoot) {
    if ($LibraryRoot) { return $LibraryRoot }
    $catalog = if ($env:SZA_CONTRACTS_ROOT) { $env:SZA_CONTRACTS_ROOT } else { 'P:\Contracts' }
    return (Join-Path $catalog 'dependency-library')
}

function Read-DlJson([string] $Path) {
    return (Get-SzaFileDoText -Path $Path -PreserveEol | ConvertFrom-Json -DateKind String)
}

function Test-DlHas($Obj, [string] $Name) {
    return ($null -ne $Obj) -and ($Obj -is [pscustomobject]) -and ($Obj.PSObject.Properties.Name -contains $Name)
}

function Test-DlIsoUtc($Value) {
    return ($Value -is [string]) -and ($Value -match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$')
}

function Add-DlRequired($Obj, [string[]] $Names, [string] $Where, [System.Collections.Generic.List[string]] $Errors) {
    foreach ($n in $Names) { if (-not (Test-DlHas $Obj $n)) { $Errors.Add("$Where`: missing required key '$n'") } }
}

function Test-DlEnum($Obj, [string] $Name, [string[]] $Allowed, [string] $Where, [System.Collections.Generic.List[string]] $Errors) {
    if (-not (Test-DlHas $Obj $Name)) { return }
    $v = $Obj.$Name
    if (-not ($v -is [string]) -or ($Allowed -cnotcontains $v)) { $Errors.Add("$Where`: '$Name' value '$v' is not one of: $($Allowed -join ', ')") }
}

function Test-DlText($Obj, [string] $Name, [string] $Where, [bool] $NonEmpty, [System.Collections.Generic.List[string]] $Errors) {
    if (-not (Test-DlHas $Obj $Name)) { return }
    $v = $Obj.$Name
    if (-not ($v -is [string])) { $Errors.Add("$Where`: '$Name' must be a string"); return }
    if ($NonEmpty -and [string]::IsNullOrWhiteSpace($v)) { $Errors.Add("$Where`: '$Name' must not be empty") }
}

function Test-DlStringArray($Obj, [string] $Name, [string] $Where, [System.Collections.Generic.List[string]] $Errors) {
    if (-not (Test-DlHas $Obj $Name)) { return }
    $v = $Obj.$Name
    if ($v -is [string] -or $v -isnot [System.Collections.IEnumerable]) { $Errors.Add("$Where`: '$Name' must be an array"); return }
    foreach ($e in $v) { if ($e -isnot [string]) { $Errors.Add("$Where`: '$Name' must hold strings only") ; break } }
}

function Test-DlComponentId($Value, [string] $Where, [System.Collections.Generic.List[string]] $Errors) {
    $pattern = '^(' + ($script:DlEcosystems -join '|') + '):\S+$'
    if (-not ($Value -is [string]) -or $Value -cnotmatch $pattern) { $Errors.Add("$Where`: componentId '$Value' is not <ecosystem>:<canonical-name> with a known ecosystem") }
}

function Test-DlSchema($Obj, [string] $Where, [System.Collections.Generic.List[string]] $Errors) {
    if (-not (Test-DlHas $Obj 'schema')) { $Errors.Add("$Where`: missing required key 'schema'"); return }
    if (-not ($Obj.schema -is [string]) -or $Obj.schema -ne '1') { $Errors.Add("$Where`: unsupported schema '$($Obj.schema)' (this reader accepts schema 1 only)") }
}

# Returns a list of error strings for one project inventory object; empty when valid.
function Test-DlProject($Obj, [string] $Where, [string] $ExpectedKey) {
    $errors = [System.Collections.Generic.List[string]]::new()
    if ($Obj -isnot [pscustomobject]) { $errors.Add("$Where`: top level must be an object"); return , $errors }
    Test-DlSchema $Obj $Where $errors
    Add-DlRequired $Obj @('projectKey', 'repoName', 'scannedAt', 'ecosystems', 'manifestsScanned', 'usages') $Where $errors
    Test-DlText $Obj 'projectKey' $Where $true $errors
    Test-DlText $Obj 'repoName' $Where $true $errors
    if ((Test-DlHas $Obj 'scannedAt') -and -not (Test-DlIsoUtc $Obj.scannedAt)) { $errors.Add("$Where`: 'scannedAt' must be UTC ISO-8601 (...Z)") }
    if ($ExpectedKey -and (Test-DlHas $Obj 'projectKey') -and $Obj.projectKey -cne $ExpectedKey) { $errors.Add("$Where`: projectKey '$($Obj.projectKey)' differs from the file name '$ExpectedKey'") }
    Test-DlStringArray $Obj 'ecosystems' $Where $errors
    if (Test-DlHas $Obj 'ecosystems') { foreach ($e in @($Obj.ecosystems)) { if ($script:DlEcosystems -cnotcontains $e) { $errors.Add("$Where`: ecosystem '$e' is not one of: $($script:DlEcosystems -join ', ')") } } }
    Test-DlStringArray $Obj 'manifestsScanned' $Where $errors
    if (Test-DlHas $Obj 'usages') {
        if ($Obj.usages -is [string] -or $Obj.usages -isnot [System.Collections.IEnumerable]) { $errors.Add("$Where`: 'usages' must be an array") }
        else {
            $i = 0
            foreach ($u in $Obj.usages) {
                $uw = "$Where usages[$i]"; $i++
                if ($u -isnot [pscustomobject]) { $errors.Add("$uw`: must be an object"); continue }
                Add-DlRequired $u @('componentId', 'version', 'directOrTransitive', 'scope', 'couplingLevel', 'usedFor', 'entryPoints', 'licenseObserved', 'patentFlags', 'notes') $uw $errors
                if (Test-DlHas $u 'componentId') { Test-DlComponentId $u.componentId $uw $errors }
                Test-DlText $u 'version' $uw $false $errors
                Test-DlEnum $u 'directOrTransitive' $script:DlDirectOrTransitive $uw $errors
                Test-DlEnum $u 'scope' $script:DlScope $uw $errors
                Test-DlEnum $u 'couplingLevel' $script:DlCoupling $uw $errors
                Test-DlText $u 'usedFor' $uw $true $errors
                Test-DlText $u 'licenseObserved' $uw $true $errors
                Test-DlText $u 'notes' $uw $false $errors
                Test-DlStringArray $u 'entryPoints' $uw $errors
                Test-DlStringArray $u 'patentFlags' $uw $errors
            }
        }
    }
    return , $errors
}

function Test-DlBool($Obj, [string] $Name, [string] $Where, [System.Collections.Generic.List[string]] $Errors) {
    if ((Test-DlHas $Obj $Name) -and $Obj.$Name -isnot [bool]) { $Errors.Add("$Where`: '$Name' must be a boolean") }
}

# Returns a list of error strings for one research record object; empty when valid.
function Test-DlResearch($Obj, [string] $Where) {
    $errors = [System.Collections.Generic.List[string]]::new()
    if ($Obj -isnot [pscustomobject]) { $errors.Add("$Where`: top level must be an object"); return , $errors }
    Test-DlSchema $Obj $Where $errors
    Add-DlRequired $Obj @('componentId', 'license', 'patentRoyaltyRisk', 'research') $Where $errors
    if (Test-DlHas $Obj 'componentId') { Test-DlComponentId $Obj.componentId $Where $errors }
    if (Test-DlHas $Obj 'license') {
        $l = $Obj.license; $lw = "$Where license"
        if ($l -isnot [pscustomobject]) { $errors.Add("$lw`: must be an object") }
        else {
            Add-DlRequired $l @('spdx', 'raw', 'copyleftKind', 'commercialUseAllowed', 'attributionRequired', 'sourceDisclosureRequired', 'policyNotes', 'verifiedFrom', 'verifiedAt') $lw $errors
            Test-DlEnum $l 'copyleftKind' $script:DlCopyleft $lw $errors
            Test-DlEnum $l 'commercialUseAllowed' $script:DlCommercial $lw $errors
            Test-DlBool $l 'attributionRequired' $lw $errors
            Test-DlBool $l 'sourceDisclosureRequired' $lw $errors
            foreach ($n in 'spdx', 'raw') { Test-DlText $l $n $lw $true $errors }
            foreach ($n in 'policyNotes', 'verifiedFrom') { Test-DlText $l $n $lw $false $errors }
            if ((Test-DlHas $l 'verifiedAt') -and -not (Test-DlIsoUtc $l.verifiedAt)) { $errors.Add("$lw`: 'verifiedAt' must be UTC ISO-8601 (...Z)") }
        }
    }
    if (Test-DlHas $Obj 'patentRoyaltyRisk') {
        $p = $Obj.patentRoyaltyRisk; $pw = "$Where patentRoyaltyRisk"
        if ($p -isnot [pscustomobject]) { $errors.Add("$pw`: must be an object") }
        else {
            Add-DlRequired $p @('level', 'paidOrDualLicensed', 'patentEncumbered', 'codecOrStandardPatents', 'royaltyTrigger', 'notes') $pw $errors
            Test-DlEnum $p 'level' $script:DlPatentLevel $pw $errors
            Test-DlBool $p 'paidOrDualLicensed' $pw $errors
            Test-DlBool $p 'patentEncumbered' $pw $errors
            Test-DlStringArray $p 'codecOrStandardPatents' $pw $errors
            foreach ($n in 'royaltyTrigger', 'notes') { Test-DlText $p $n $pw $false $errors }
        }
    }
    if (Test-DlHas $Obj 'research') {
        $r = $Obj.research; $rw = "$Where research"
        if ($r -isnot [pscustomobject]) { $errors.Add("$rw`: must be an object") }
        else {
            Add-DlRequired $r @('verdict', 'rewriteComplexity', 'alternatives', 'rationale', 'researchedAt', 'ownerDecision') $rw $errors
            Test-DlEnum $r 'verdict' $script:DlVerdict $rw $errors
            Test-DlEnum $r 'rewriteComplexity' $script:DlRewrite $rw $errors
            Test-DlEnum $r 'ownerDecision' $script:DlOwnerDecision $rw $errors
            Test-DlStringArray $r 'alternatives' $rw $errors
            Test-DlText $r 'rationale' $rw $false $errors
            if ((Test-DlHas $r 'researchedAt') -and -not (Test-DlIsoUtc $r.researchedAt)) { $errors.Add("$rw`: 'researchedAt' must be UTC ISO-8601 (...Z)") }
        }
    }
    return , $errors
}

# The safe key of a componentId (contract section 2): lower-case, first ':' -> '__', other chars outside [a-z0-9._-] -> '_'.
function Get-DlSafeKey([string] $ComponentId) {
    $k = $ComponentId.ToLowerInvariant()
    $i = $k.IndexOf(':')
    if ($i -ge 0) { $k = $k.Substring(0, $i) + '__' + $k.Substring($i + 1) }
    return ([regex]::Replace($k, '[^a-z0-9._-]', '_'))
}

# First matching band of contract rule 6 for one merged component; 'untriaged' when it has no research record.
function Get-DlTriageBand($Research, $Usages) {
    if ($null -eq $Research) { return 'untriaged' }
    $lic = $Research.license; $pat = $Research.patentRoyaltyRisk; $res = $Research.research
    if ($pat.level -in 'high', 'critical' -or $pat.paidOrDualLicensed -eq $true -or $pat.patentEncumbered -eq $true -or
        $lic.copyleftKind -eq 'proprietary' -or $lic.commercialUseAllowed -eq 'no') { return 'P0' }
    if ($lic.copyleftKind -in 'strong', 'network') { return 'P1' }
    $deepUnknown = $false
    foreach ($u in $Usages) {
        if ($u.couplingLevel -in 'deep', 'core-architecture' -and ($lic.copyleftKind -eq 'unknown' -or $pat.level -eq 'unknown')) { $deepUnknown = $true }
    }
    if ($lic.copyleftKind -eq 'weak' -or $deepUnknown) { return 'P2' }
    if ($lic.copyleftKind -eq 'none' -and ($res.verdict -eq 'rewrite-self' -or $res.rewriteComplexity -in 'trivial', 'small')) { return 'P3' }
    return 'P4'
}
