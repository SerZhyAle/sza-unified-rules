#requires -Version 7.0
# Tests for CANONR-0719: pq worker code-reload watch list covers the in-process picker module and its transitive dot-sources.
# Cases:
#   1. Real tree: Get-PqCodeFiles covers preflight entry files and transitive dot-sources (_release-prep.ps1,
#      schema-carrier.ps1), deduplicates shared files, and excludes unrelated spec_catalog scripts and _help.ps1.
#   2. Real tree: Get-PqPreflightModule loads cleanly from the shared entry list and exports Invoke-SpecNextRankProjection.
#   3. Sandbox: updating the write time of spec_catalog/_release-prep.ps1 advances Get-PqCodeMaxWriteTime.
#   4. Sandbox: updating the write time of an unrelated file in spec_catalog/ does not advance Get-PqCodeMaxWriteTime.
#   5. Sandbox: adding a new dot-sourced helper to spec_catalog/_auto-skip.ps1 invalidates the parse cache and adds it automatically.
#   6. Sandbox: a syntax error in spec_catalog/_release-prep.ps1 is caught by Test-PqCodeReloadReady at stage=parse.
# Touches only a throwaway temp folder; pass -KeepScratch to leave it for inspection.
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$harnessRoot = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$lib = Join-Path $harnessRoot 'portfolio/lib'
. (Join-Path $lib 'picker.ps1')
. (Join-Path $lib 'loop.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-code-reload-picker-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)

try {
    $utf8 = [Text.UTF8Encoding]::new($false)

    # ---- Case 1: Real tree coverage, deduplication, and exclusion of unrelated spec_catalog files ----
    Write-Host 'Case 1: Real tree Get-PqCodeFiles covers transitive picker files and ignores unrelated spec_catalog scripts...' -NoNewline
    $realFiles = @(Get-PqCodeFiles)
    $normReal = @($realFiles | ForEach-Object { $_ -replace '/', '\' })
    foreach ($mustSuffix in @(
        '\tools\harness\_profile.ps1'
        '\tools\harness\batch\_idle-runs.ps1'
        '\tools\harness\spec_catalog\_lib.ps1'
        '\tools\harness\spec_catalog\_lib-write.ps1'
        '\tools\harness\spec_catalog\_status-sets.ps1'
        '\tools\harness\lib\tool-failure-journal.ps1'
        '\tools\harness\spec_catalog\_auto-skip.ps1'
        '\tools\harness\spec_catalog\_portfolio-order.ps1'
        '\tools\harness\spec_catalog\_rank-projection.ps1'
        '\tools\harness\spec_catalog\_release-prep.ps1'
        '\tools\harness\spec_catalog\_blocker-links.ps1'
        '\tools\harness\lib\function-check.ps1'
        '\tools\lib\schema-carrier.ps1'
    )) {
        $hits = @($normReal | Where-Object { $_.EndsWith($mustSuffix, [StringComparison]::OrdinalIgnoreCase) })
        if ($hits.Count -ne 1) {
            throw "Expected exactly 1 match for '$mustSuffix' in Get-PqCodeFiles, got $($hits.Count)"
        }
    }
    # _help.ps1 is read from disk by each Show-SzaHelp call (CANONR-1293), so a worker never holds an old copy of it.
    foreach ($mustExclude in @(
        '\tools\harness\_help.ps1'
        '\tools\harness\spec_catalog\update.ps1'
        '\tools\harness\spec_catalog\_release-note.ps1'
    )) {
        $hits = @($normReal | Where-Object { $_.EndsWith($mustExclude, [StringComparison]::OrdinalIgnoreCase) })
        if ($hits.Count -ne 0) {
            throw "Expected unrelated file '$mustExclude' to be excluded from Get-PqCodeFiles, got $($hits.Count)"
        }
    }
    Write-Host ' PASS' -ForegroundColor Green

    # ---- Case 2: Get-PqPreflightModule loads cleanly from the shared entry list ----
    Write-Host 'Case 2: Get-PqPreflightModule loads cleanly from shared entry list...' -NoNewline
    $repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $mod = Get-PqPreflightModule -HarnessRoot $harnessRoot -InitRepoPath $repoRoot
    if ($null -eq $mod -or -not $mod.ExportedFunctions.ContainsKey('Invoke-SpecNextRankProjection')) {
        throw 'Get-PqPreflightModule did not export Invoke-SpecNextRankProjection'
    }
    Write-Host ' PASS' -ForegroundColor Green

    # ---- Build sandbox harness tree for Cases 3-6 ----
    $fakeHarness = Join-Path $scratch 'fake-harness'
    $fakePortfolio = Join-Path $fakeHarness 'portfolio'
    $fakePortfolioLib = Join-Path $fakePortfolio 'lib'
    $fakeHarnessLib = Join-Path $fakeHarness 'lib'
    $fakeSpecCat = Join-Path $fakeHarness 'spec_catalog'
    $fakeBatch = Join-Path $fakeHarness 'batch'
    foreach ($d in @($fakePortfolioLib, $fakeHarnessLib, $fakeSpecCat, $fakeBatch)) {
        $null = [IO.Directory]::CreateDirectory($d)
    }

    $fakePq = Join-Path $fakePortfolio 'pq.ps1'
    $fakeProfile = Join-Path $fakeHarness '_profile.ps1'
    $fakeLib = Join-Path $fakeSpecCat '_lib.ps1'
    $fakeAutoSkip = Join-Path $fakeSpecCat '_auto-skip.ps1'
    $fakeReleasePrep = Join-Path $fakeSpecCat '_release-prep.ps1'
    $fakeIdleRuns = Join-Path $fakeBatch '_idle-runs.ps1'
    $fakeOrder = Join-Path $fakeSpecCat '_portfolio-order.ps1'
    $fakeRankProj = Join-Path $fakeSpecCat '_rank-projection.ps1'
    $fakeUnrelated = Join-Path $fakeSpecCat 'unrelated-tool.ps1'

    [IO.File]::WriteAllText($fakePq, "param([switch]`$Help)`nif (`$Help) { exit 0 }`n", $utf8)
    [IO.File]::WriteAllText($fakeProfile, "function Get-FakeProfile { return 1 }`n", $utf8)
    [IO.File]::WriteAllText($fakeLib, "function Get-FakeLib { return 1 }`n", $utf8)
    [IO.File]::WriteAllText($fakeAutoSkip, ". (Join-Path `$PSScriptRoot '_release-prep.ps1')`nfunction Get-FakeSkip { return 1 }`n", $utf8)
    [IO.File]::WriteAllText($fakeReleasePrep, "function Get-FakeStage { return 'normal' }`n", $utf8)
    [IO.File]::WriteAllText($fakeIdleRuns, "function Get-FakeIdle { return 0 }`n", $utf8)
    [IO.File]::WriteAllText($fakeOrder, "function Get-FakeOrder { return @() }`n", $utf8)
    [IO.File]::WriteAllText($fakeRankProj, "function Invoke-SpecNextRankProjection { return @{} }`n", $utf8)
    [IO.File]::WriteAllText($fakeUnrelated, "function Invoke-Unrelated { return 42 }`n", $utf8)

    $tBase = [DateTime]::UtcNow.AddMinutes(-10)
    foreach ($f in @($fakePq, $fakeProfile, $fakeLib, $fakeAutoSkip, $fakeReleasePrep, $fakeIdleRuns, $fakeOrder, $fakeRankProj, $fakeUnrelated)) {
        [IO.File]::SetLastWriteTimeUtc($f, $tBase)
    }

    # ---- Case 3: Sandbox _release-prep.ps1 write time advances Get-PqCodeMaxWriteTime ----
    Write-Host 'Case 3: Sandbox spec_catalog/_release-prep.ps1 touch advances Get-PqCodeMaxWriteTime...' -NoNewline
    $tBefore = Get-PqCodeMaxWriteTime -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib
    $tTouch = $tBase.AddMinutes(3)
    [IO.File]::SetLastWriteTimeUtc($fakeReleasePrep, $tTouch)
    $tAfter = Get-PqCodeMaxWriteTime -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib
    if ($tAfter -le $tBefore) {
        throw "Get-PqCodeMaxWriteTime did not advance when spec_catalog/_release-prep.ps1 changed: before=$tBefore after=$tAfter"
    }
    Write-Host ' PASS' -ForegroundColor Green

    # ---- Case 4: Sandbox unrelated file in spec_catalog/ is still ignored ----
    Write-Host 'Case 4: Sandbox unrelated spec_catalog file is ignored by Get-PqCodeFiles and Get-PqCodeMaxWriteTime...' -NoNewline
    $sandboxFiles = @(Get-PqCodeFiles -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib)
    if (@($sandboxFiles | Where-Object { $_ -ieq $fakeUnrelated }).Count -ne 0) {
        throw "Unrelated file '$fakeUnrelated' should not be in Get-PqCodeFiles"
    }
    $tBeforeUnrelated = Get-PqCodeMaxWriteTime -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib
    [IO.File]::SetLastWriteTimeUtc($fakeUnrelated, $tBase.AddMinutes(8))
    $tAfterUnrelated = Get-PqCodeMaxWriteTime -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib
    if ($tAfterUnrelated -ne $tBeforeUnrelated) {
        throw "Get-PqCodeMaxWriteTime changed when unrelated spec_catalog file was touched: before=$tBeforeUnrelated after=$tAfterUnrelated"
    }
    Write-Host ' PASS' -ForegroundColor Green

    # ---- Case 5: Dynamically adding a new transitive dot-source invalidates cache and watches it ----
    Write-Host 'Case 5: Newly dot-sourced helper in _auto-skip.ps1 is picked up automatically...' -NoNewline
    $fakeNewHelper = Join-Path $fakeSpecCat '_new-helper.ps1'
    [IO.File]::WriteAllText($fakeNewHelper, "function Get-FakeNewHelper { return 1 }`n", $utf8)
    [IO.File]::SetLastWriteTimeUtc($fakeNewHelper, $tBase)
    [IO.File]::WriteAllText($fakeAutoSkip, ". (Join-Path `$PSScriptRoot '_release-prep.ps1')`n. (Join-Path `$PSScriptRoot '_new-helper.ps1')`nfunction Get-FakeSkip { return 1 }`n", $utf8)
    [IO.File]::SetLastWriteTimeUtc($fakeAutoSkip, $tBase.AddMinutes(4))
    $tBeforeNew = Get-PqCodeMaxWriteTime -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib
    [IO.File]::SetLastWriteTimeUtc($fakeNewHelper, $tBase.AddMinutes(6))
    $tAfterNew = Get-PqCodeMaxWriteTime -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib
    if ($tAfterNew -le $tBeforeNew) {
        throw "Get-PqCodeMaxWriteTime did not pick up newly dot-sourced _new-helper.ps1: before=$tBeforeNew after=$tAfterNew"
    }
    Write-Host ' PASS' -ForegroundColor Green

    # ---- Case 6: Parse error in transitive picker file caught by Test-PqCodeReloadReady ----
    Write-Host 'Case 6: Syntax error in spec_catalog/_release-prep.ps1 caught at stage=parse...' -NoNewline
    [IO.File]::WriteAllText($fakeReleasePrep, "function Get-FakeStage { if (`$true { }`n", $utf8)
    $resParse = Test-PqCodeReloadReady -PortfolioDir $fakePortfolio -HarnessLibDir $fakeHarnessLib
    if ($resParse.ok -or $resParse.stage -cne 'parse' -or @($resParse.parseErrors).Count -lt 1) {
        throw "Expected parse failure for broken _release-prep.ps1, got: $($resParse | ConvertTo-Json -Compress)"
    }
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host "`nAll 6 picker code-reload test cases PASSED cleanly." -ForegroundColor Green
    exit 0
}
finally {
    if (-not $KeepScratch) {
        try { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}
