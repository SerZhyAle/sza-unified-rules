#requires -Version 7.0
<# Map-only and default document generation over a throwaway docs-root site.
Exit 0 when all cases pass, 1 on a failed case. #>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '../harness/_profile.ps1')
$generate = Join-Path $PSScriptRoot '../harness/document_registry/generate.ps1'
$failures = 0
function Assert-Case([bool] $Condition, [string] $Case, [string[]] $Output) {
    if ($Condition) { Write-Host "PASS $Case"; return }
    Write-Host "FAIL $Case"; $Output | ForEach-Object { Write-Host "    $_" }; $script:failures++
}
function Invoke-Tool([string] $Script, [string[]] $Arguments = @()) {
    $output = @(& pwsh -NoProfile -File $Script @Arguments 2>&1 | ForEach-Object { "$_".Trim() })
    return [pscustomobject]@{ Code = $LASTEXITCODE; Output = $output }
}
$scratch = Join-Path (Get-SzaPath 'tempDir') ('map-only-tests-' + [guid]::NewGuid().ToString('N'))
$priorRoot = $env:SZA_PROJECT_ROOT
try {
    New-Item -ItemType Directory -Force -Path (Join-Path $scratch 'docs') | Out-Null
    [IO.File]::WriteAllText((Join-Path $scratch '.sza-profile.json'), '{"version":"1"}')
    [IO.File]::WriteAllText((Join-Path $scratch 'docs/DOCUMENT_REGISTRY.jsonl'), '{"id":"page","title":"Page","category":"technical","audience":"developer","paths":["docs/page.md"],"published":false,"indexable":false,"product_areas":["area"]}')
    $env:SZA_PROJECT_ROOT = $scratch
    # 7. A docs-root site owns its localized sitemap independently of the generated map.
    $site = Join-Path $scratch 'docs/sitemap.xml'
    $rootSite = Join-Path $scratch 'sitemap.xml'
    $map = Join-Path $scratch 'docs/DOCS_MAP.md'
    $localized = '<urlset><url><loc>/en/</loc><link hreflang="ru" href="/ru/"/></url><url><loc>/ru/</loc><link hreflang="en" href="/en/"/></url></urlset>'
    [IO.File]::WriteAllText($site, $localized)
    $run = Invoke-Tool $generate @('-MapOnly')
    Assert-Case ($run.Code -eq 0 -and (Test-Path $map) -and -not (Test-Path $rootSite) -and [IO.File]::ReadAllText($site) -ceq $localized) 'map-only writes the map and preserves the served sitemap' $run.Output
    $run = Invoke-Tool $generate @('-MapOnly', '-Check')
    Assert-Case ($run.Code -eq 0) 'map-only check ignores the absent root sitemap' $run.Output
    [IO.File]::WriteAllText($map, 'stale')
    $run = Invoke-Tool $generate @('-MapOnly', '-Check')
    Assert-Case ($run.Code -eq 1 -and [IO.File]::ReadAllText($map) -ceq 'stale' -and [IO.File]::ReadAllText($site) -ceq $localized) 'map-only check detects drift without writing' $run.Output
    $run = Invoke-Tool $generate
    Assert-Case ($run.Code -eq 0 -and (Test-Path $rootSite) -and [IO.File]::ReadAllText($site) -ceq $localized) 'default generation still writes the root sitemap' $run.Output
    [IO.File]::WriteAllText($rootSite, 'stale')
    $run = Invoke-Tool $generate @('-Check')
    Assert-Case ($run.Code -eq 1) 'default check detects root sitemap drift' $run.Output
    $run = Invoke-Tool $generate @('-MapOnly', '-Check')
    Assert-Case ($run.Code -eq 0 -and [IO.File]::ReadAllText($rootSite) -ceq 'stale') 'map-only check ignores an existing stale root sitemap' $run.Output

} finally {
    if ($null -eq $priorRoot) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PROJECT_ROOT = $priorRoot }
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}
if ($failures -gt 0) { Write-Host "map-only.tests: $failures case(s) failed"; exit 1 }
Write-Host 'map-only.tests: all cases passed'
exit 0
