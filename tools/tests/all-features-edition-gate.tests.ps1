<#
.SYNOPSIS
    Regression tests for CANONR-0729: edition-only gate (`edition:<name>[,<name>...]`) in
    tools/harness/all_features/_lib.ps1, add.ps1, patch.ps1, and validate.ps1.

.DESCRIPTION
    Cases:
      1. Resolve-FeatureGateShape & Resolve-FeatureGateExpectedSet (valid/invalid edition and flag gates)
      2. add.ps1 accepts single and multi-edition gates, rejects unexplained/mismatched/full-dimension/unknown
      3. validate.ps1 accepts edition-gated records under baseline=0 ratchet, rejects mismatched/invalid
      4. patch.ps1 preserves edition gates on unrelated edits, updates to valid edition gate, rejects bogus
      5. Matrix-less profile accepts edition gate in add.ps1 and validate.ps1 while refusing flag gates
#>
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$fixture = Join-Path $repo 'temp/CANONR-0729/test-fixture'
$oldRoot = $env:SZA_PROJECT_ROOT
$oldHarness = $env:SZA_HARNESS_ROOT

$libPath = Join-Path $repo 'tools/harness/all_features/_lib.ps1'
$addPath = Join-Path $repo 'tools/harness/all_features/add.ps1'
$patchPath = Join-Path $repo 'tools/harness/all_features/patch.ps1'
$validatePath = Join-Path $repo 'tools/harness/all_features/validate.ps1'

function Assert-True([bool]$Cond, [string]$Msg) {
    if (-not $Cond) { throw "FAIL: $Msg" }
}

function Invoke-Script([string]$Script, [hashtable]$NamedArgs, [switch]$Subprocess) {
    if ($Subprocess) {
        $cli = @('-NoProfile', '-File', $Script)
        foreach ($k in $NamedArgs.Keys) {
            $v = $NamedArgs[$k]
            if ($v -is [bool]) { if ($v) { $cli += "-$k" } }
            else { $cli += @("-$k", "$v") }
        }
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try { $out = & pwsh @cli 2>&1 | Out-String; $code = $LASTEXITCODE }
        finally { $ErrorActionPreference = $prev }
        return [pscustomobject]@{ Code = $code; Output = $out }
    }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $out = ''
    $code = 0
    try {
        $global:LASTEXITCODE = 0
        $out = & $Script @NamedArgs 2>&1 | Out-String
        $code = if ($null -ne $LASTEXITCODE) { $LASTEXITCODE } else { 0 }
    } catch {
        $out = $_.ToString()
        $code = 1
    } finally {
        $ErrorActionPreference = $prev
    }
    return [pscustomobject]@{ Code = $code; Output = $out }
}

try {
    # --- Case 1: in-process _lib.ps1 helpers ---
    . $libPath
    $dims = @('standard', 'legacy', 'noLegal')
    $matrix = @{
        FLAG_A = @('standard', 'noLegal')
        FLAG_B = @('standard')
    }

    $r1 = Resolve-FeatureGateShape -Gate 'edition:legacy' -ValidDimensions $dims
    Assert-True ($r1.Valid -and $r1.Kind -eq 'edition' -and ($r1.Terms -join ',') -ceq 'legacy') 'single edition gate parsed'

    $r2 = Resolve-FeatureGateShape -Gate 'edition:legacy,noLegal' -ValidDimensions $dims
    Assert-True ($r2.Valid -and $r2.Kind -eq 'edition' -and ($r2.Terms -join ',') -ceq 'legacy,noLegal') 'multi edition gate parsed'

    $rFlag = Resolve-FeatureGateShape -Gate 'FLAG_A+FLAG_B' -ValidDimensions $dims
    Assert-True ($rFlag.Valid -and $rFlag.Kind -eq 'flag' -and ($rFlag.Terms -join '+') -ceq 'FLAG_A+FLAG_B') 'flag conjunction parsed'

    foreach ($bad in @(
        'Edition:legacy',
        'EDITION:legacy',
        'edition:',
        'edition:legacy,',
        'edition:legacy,legacy',
        'edition:unknown',
        'edition:nolegal',
        'edition:standard,legacy,noLegal',
        'FLAG_A+FLAG_A',
        'flag_a'
    )) {
        $rb = Resolve-FeatureGateShape -Gate $bad -ValidDimensions $dims
        Assert-True (-not $rb.Valid) "expected invalid gate '$bad' to fail"
    }

    $expEd = Resolve-FeatureGateExpectedSet -ParsedGate $r1 -MatrixFlags @{}
    Assert-True ($expEd.Valid -and ($expEd.Expected -join ',') -ceq 'legacy') 'edition expected set works without matrix'

    $expFlag = Resolve-FeatureGateExpectedSet -ParsedGate $rFlag -MatrixFlags $matrix
    Assert-True ($expFlag.Valid -and ($expFlag.Expected -join ',') -ceq 'standard') 'flag intersection expected set'

    $expNoMatrix = Resolve-FeatureGateExpectedSet -ParsedGate $rFlag -MatrixFlags @{}
    Assert-True (-not $expNoMatrix.Valid) 'flag gate requires readable matrix'
    Write-Host 'PASS Case 1: _lib.ps1 gate shape and expected-set helpers'

    # --- Setup matrix fixture ---
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
    New-Item -ItemType Directory -Force (Join-Path $fixture 'docs'), (Join-Path $fixture 'PLAN') | Out-Null
    $env:SZA_PROJECT_ROOT = $fixture
    $env:SZA_HARNESS_ROOT = Join-Path $repo 'tools/harness'

    @{
        paths = @{
            featureMatrix               = 'docs/FLAVOR_MATRIX.md'
            allFeatures                 = 'docs/ALL_FEATURES.jsonl'
            allFeaturesSchema           = 'docs/ALL_FEATURES.schema.json'
            allFeaturesFlavorsBaseline  = 'docs/baseline.txt'
        }
        inventory = @{
            dimensionName = 'flavors'
            dimensions    = @('standard', 'legacy', 'noLegal')
        }
    } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $fixture '.sza-profile.json') -Encoding UTF8

    @(
        '| Flag | standard | legacy | noLegal |',
        '| --- | --- | --- | --- |',
        '| FLAG_A | [+] | [-] | [+] |',
        '| FLAG_B | [+] | [-] | [-] |'
    ) | Set-Content -LiteralPath (Join-Path $fixture 'docs/FLAVOR_MATRIX.md') -Encoding UTF8
    '{"properties":{"area":{"enum":["General"]}}}' | Set-Content -LiteralPath (Join-Path $fixture 'docs/ALL_FEATURES.schema.json') -Encoding UTF8
    '0' | Set-Content -LiteralPath (Join-Path $fixture 'docs/baseline.txt') -Encoding UTF8

    # --- Case 2: add.ps1 ---
    $res = Invoke-Script $addPath @{
        Id = 'general.legacy_install'; Area = 'General'; Name = 'Legacy install'
        Description = 'Install on older OS via legacy edition'; Flavors = 'legacy'; Gate = 'edition:legacy'; Quiet = $true
    }
    Assert-True ($res.Code -eq 0) "add.ps1 single edition gate failed: $($res.Output)"

    $res = Invoke-Script $addPath @{
        Id = 'general.dual_edition'; Area = 'General'; Name = 'Dual edition'
        Description = 'Exists in legacy and noLegal editions'; Flavors = 'legacy,noLegal'; Gate = 'edition:legacy,noLegal'; Quiet = $true
    }
    Assert-True ($res.Code -eq 0) "add.ps1 multi edition gate failed: $($res.Output)"

    $res = Invoke-Script $addPath @{
        Id = 'general.flag_cap'; Area = 'General'; Name = 'Flag cap'
        Description = 'Flag gated capability'; Flavors = 'standard,noLegal'; Gate = 'FLAG_A'; Quiet = $true
    }
    Assert-True ($res.Code -eq 0) "add.ps1 flag gate failed: $($res.Output)"

    $invPath = Join-Path $fixture 'docs/ALL_FEATURES.jsonl'
    $before = Get-Content -LiteralPath $invPath -Raw

    # Ungated unexplained set fails and hints edition:<name>
    $res = Invoke-Script $addPath @{
        Id = 'general.unexplained'; Area = 'General'; Name = 'Bad'
        Description = 'Bad'; Flavors = 'legacy'; Quiet = $true
    }
    Assert-True ($res.Code -ne 0 -and $res.Output -match 'edition:<name>') "expected hint for edition:<name>, got: $($res.Output)"

    # Mismatched, full-dimension, unknown edition gates fail without mutating inventory
    foreach ($badCall in @(
        @{ Id = 'general.bad1'; Area = 'General'; Name = 'Bad'; Description = 'Bad'; Flavors = 'standard'; Gate = 'edition:legacy'; Quiet = $true },
        @{ Id = 'general.bad2'; Area = 'General'; Name = 'Bad'; Description = 'Bad'; Flavors = 'standard,legacy,noLegal'; Gate = 'edition:standard,legacy,noLegal'; Quiet = $true },
        @{ Id = 'general.bad3'; Area = 'General'; Name = 'Bad'; Description = 'Bad'; Flavors = 'legacy'; Gate = 'edition:bogus'; Quiet = $true }
    )) {
        $r = Invoke-Script $addPath $badCall
        Assert-True ($r.Code -ne 0) "expected refusal for $($badCall.Id)"
    }
    Assert-True ((Get-Content -LiteralPath $invPath -Raw) -ceq $before) 'inventory unchanged after failed adds'
    Write-Host 'PASS Case 2: add.ps1 edition-only authoring and refusals'

    # --- Case 3: validate.ps1 clean pass under baseline=0 ratchet ---
    $res = Invoke-Script $validatePath @{ Quiet = $true }
    Assert-True ($res.Code -eq 0) "validate.ps1 failed on valid edition-gated inventory: $($res.Output)"

    # --- Case 4: patch.ps1 preserves and validates edition gates ---
    $res = Invoke-Script $patchPath @{ Id = 'general.legacy_install'; Description = 'Updated description'; Quiet = $true }
    Assert-True ($res.Code -eq 0) "patch.ps1 failed on edition-gated record: $($res.Output)"
    $rec = Get-Content -LiteralPath $invPath | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.id -eq 'general.legacy_install' }
    Assert-True ($rec.gate -ceq 'edition:legacy' -and $rec.description -ceq 'Updated description') 'patch.ps1 preserved edition gate'

    $res = Invoke-Script $patchPath @{ Id = 'general.legacy_install'; Gate = 'edition:bogus'; Quiet = $true }
    Assert-True ($res.Code -ne 0) 'patch.ps1 must reject unknown edition gate'

    $res = Invoke-Script $patchPath @{ Id = 'general.legacy_install'; Gate = 'edition:noLegal'; SetFlavors = 'noLegal'; Quiet = $true }
    Assert-True ($res.Code -eq 0) "patch.ps1 failed updating to valid edition gate: $($res.Output)"

    $res = Invoke-Script $validatePath @{ Quiet = $true }
    Assert-True ($res.Code -eq 0) "validate.ps1 failed after valid patch: $($res.Output)"
    Write-Host 'PASS Case 3 & 4: validate.ps1 ratchet exclusion and patch.ps1 preservation'

    # --- Case 3b: validate.ps1 rejects mismatched / invalid edition records ---
    foreach ($badLine in @(
        '{"id":"general.mismatched","area":"General","name":"Bad","description":"Bad","flavors":["standard"],"gate":"edition:legacy","spec":null,"status":"active"}',
        '{"id":"general.unknown_ed","area":"General","name":"Bad","description":"Bad","flavors":["legacy"],"gate":"edition:bogus","spec":null,"status":"active"}',
        '{"id":"general.full_ed","area":"General","name":"Bad","description":"Bad","flavors":["standard","legacy","noLegal"],"gate":"edition:standard,legacy,noLegal","spec":null,"status":"active"}'
    )) {
        Set-Content -LiteralPath $invPath -Value $badLine -Encoding UTF8
        $r = Invoke-Script $validatePath @{ Gate = $true }
        Assert-True ($r.Code -eq 1) "validate.ps1 should reject: $badLine"
    }
    Write-Host 'PASS Case 3b: validate.ps1 rejects mismatched, unknown, and full-dimension edition gates'

    # --- Case 5: matrix-less profile ---
    @{
        paths = @{
            allFeatures       = 'docs/ALL_FEATURES.jsonl'
            allFeaturesSchema = 'docs/ALL_FEATURES.schema.json'
        }
        inventory = @{
            dimensionName = 'editions'
            dimensions    = @('free', 'pro')
        }
    } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $fixture '.sza-profile.json') -Encoding UTF8
    Remove-Item -LiteralPath $invPath -Force

    $res = Invoke-Script $addPath @{
        Id = 'general.pro_only'; Area = 'General'; Name = 'Pro only'
        Description = 'Pro edition feature'; Flavors = 'pro'; Gate = 'edition:pro'; Quiet = $true
    } -Subprocess
    Assert-True ($res.Code -eq 0) "matrix-less add.ps1 edition gate failed: $($res.Output)"

    $res = Invoke-Script $addPath @{
        Id = 'general.flag_without_matrix'; Area = 'General'; Name = 'Bad'
        Description = 'Bad'; Flavors = 'pro'; Gate = 'FLAG_A'; Quiet = $true
    } -Subprocess
    Assert-True ($res.Code -ne 0) 'matrix-less add.ps1 must still refuse flag gates'

    $res = Invoke-Script $validatePath @{ Quiet = $true } -Subprocess
    Assert-True ($res.Code -eq 0) "matrix-less validate.ps1 edition gate failed: $($res.Output)"
    Write-Host 'PASS Case 5: matrix-less profile edition gate'
} finally {
    $env:SZA_PROJECT_ROOT = $oldRoot
    $env:SZA_HARNESS_ROOT = $oldHarness
    if (-not $KeepScratch -and (Test-Path -LiteralPath $fixture)) {
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}
exit 0
