<# Regression: inventory reach, gate diagnostics and pre-status refusal. #>
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$fixture = Join-Path $repo 'temp/CANONR-0318/test-fixture'
$oldRoot = $env:SZA_PROJECT_ROOT
New-Item -ItemType Directory -Force (Join-Path $fixture 'docs'), (Join-Path $fixture 'PLAN') | Out-Null
try {
    $env:SZA_PROJECT_ROOT = $fixture
    '{"paths":{"featureMatrix":"docs/matrix.md","allFeatures":"docs/features.jsonl","allFeaturesSchema":"docs/schema.json"},"inventory":{"dimensionName":"flavors","dimensions":["a","b","c"]}}' | Set-Content (Join-Path $fixture '.sza-profile.json')
    @('| Flag | a | b | c |','| --- | --- | --- | --- |','| ONE | [+] | [-] | [-] |','| TWO | [+] | [-] | [-] |','| THREE | [+] | [+] | [-] |') | Set-Content (Join-Path $fixture 'docs/matrix.md')
    '{"properties":{"area":{"enum":["General"]}}}' | Set-Content (Join-Path $fixture 'docs/schema.json')
    '{"id":"S0001","name":"fixture","status":"Draft","priority":50,"file":"PLAN/S0001_fixture.md","created":"2026-12-03","updated":"2026-12-03 00:00"}' | Set-Content (Join-Path $fixture 'PLAN/spec-catalog.jsonl')
    '# Fixture' | Set-Content (Join-Path $fixture 'PLAN/S0001_fixture.md')
    $add = Join-Path $repo 'tools/harness/all_features/add.ps1'
    $common = @('-NoProfile','-File',$add,'-Id','general.test','-Area','General','-Name','Test','-Description','Test','-Spec','S0001')
    & pwsh @common -Flavors 'a,b,c' 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Full dimension refused' }
    $inventory = Join-Path $fixture 'docs/features.jsonl'
    $before = Get-Content $inventory -Raw
    foreach ($testArgs in @(@('-Flavors','a,c'), @('-Flavors','a'), @('-Flavors','a','-Gate','THREE'), @('-Flavors','a','-Gate','UNKNOWN'))) {
        & pwsh @common @testArgs 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0 -or (Get-Content $inventory -Raw) -cne $before) { throw 'Bad reach accepted or inventory changed' }
    }
    & pwsh @common -Flavors 'a' -Gate ONE 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Explicit gate refused' }
    $addWrongCase = @('-NoProfile','-File',$add,'-Id','general.case_test','-Area','general','-Name','Case Test','-Description','Test','-Flavors','a,b,c','-Spec','S0001')
    & pwsh @addWrongCase 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Wrong-case area refused instead of canonicalized' }
    $caseRec = Get-Content $inventory | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.id -eq 'general.case_test' }
    if (-not $caseRec -or $caseRec.area -cne 'General') { throw "Area not canonicalized on add: '$($caseRec.area)'" }
    $beforeArea = Get-Content $inventory -Raw
    & pwsh @('-NoProfile','-File',$add,'-Id','general.bad_area','-Area','Unknown','-Name','Bad Area','-Description','Test','-Flavors','a,b,c','-Spec','S0001') 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0 -or (Get-Content $inventory -Raw) -cne $beforeArea) { throw 'Unknown area accepted or inventory changed' }
    $patch = Join-Path $repo 'tools/harness/all_features/patch.ps1'
    & pwsh -NoProfile -File $patch -Id 'general.case_test' -Area 'general' 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Wrong-case area refused on patch' }
    $patchedRec = Get-Content $inventory | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.id -eq 'general.case_test' }
    if (-not $patchedRec -or $patchedRec.area -cne 'General') { throw "Area not canonicalized on patch: '$($patchedRec.area)'" }
    & pwsh -NoProfile -File $patch -Id 'general.case_test' -Area 'Unknown' 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) { throw 'Unknown area accepted on patch' }
    $catalog = Join-Path $fixture 'PLAN/spec-catalog.jsonl'
    $beforeCatalog = Get-Content $catalog -Raw
    & pwsh -NoProfile -File (Join-Path $repo 'tools/harness/spec_catalog/close-and-log.ps1') -Id S0001 -Status 'In Progress' -FuncOp ADD -FuncDesc Test -FeatArea General -FeatName Test -FeatFlavors a -SkipCatalogSync 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 2 -or (Get-Content $catalog -Raw) -cne $beforeCatalog) { throw 'Closure mutated catalog before refusal' }
    '{"id":"bad","area":"General","name":"Test","description":"Test","flavors":["a"]}' | Set-Content $inventory
    $output = & pwsh -NoProfile -File (Join-Path $repo 'tools/harness/all_features/validate.ps1') -Gate 2>&1 | Out-String
    if ($LASTEXITCODE -ne 1 -or $output -notmatch 'not kebab') { throw 'Gate did not show schema errors' }
    Write-Host 'PASS inventory reach, closure preflight, and gate diagnostics'
} finally {
    $env:SZA_PROJECT_ROOT = $oldRoot
    Remove-Item -LiteralPath $fixture -Recurse -Force
}
