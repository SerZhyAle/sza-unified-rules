#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural and parity gate for PQ Control Android Remote Build & Deliver, SHA-256 verification,
    just-in-time REQUEST_INSTALL_PACKAGES permission, and scoped FileProvider APK installer (CANONR-1029).
.DESCRIPTION
    Verifies file layout, .gitignore safety, API 24 NewApi guards, house style, zero hardcoded UI hex colors,
    Android project eligibility & Invariant 4 release exclusion parity with CANONR-0943 RemoteCommandCatalog.cs,
    6-stage build lifecycle + A7 BuildReadyEvent hook + MissingGrant handling, mandatory SHA-256 verification
    with delete-on-failure (and negative fixture), JIT unknown-sources permission & FileProvider XML/manifest
    guards (with negative fixture), UI/ViewModel/Shell/MainActivity/strings wiring, and JVM unit test coverage.
    Runs in-process with zero Gradle execution.
    Cases:
      1  file layout, no *token*/*secret* names, API 24 guard, house style, zero hex colors in ui/build/
      2  Android eligibility, Invariant 4 release exclusion, and RemoteCommandCatalog.cs "build run" parity
      3  6-stage lifecycle, A7 BuildReadyEvent hook, chunked TLS download, and MissingGrant handling
      4  mandatory SHA-256 constant-time check with delete-on-mismatch/missing-hash and negative fixture
      5  JIT REQUEST_INSTALL_PACKAGES, FileProvider XML/manifest, content:// guard, and negative fixture
      6  UI sheet, Projects gating, ViewModel, Shell, MainActivity, and strings.xml wiring
      7  JVM unit test suites cover lifecycle, safety, SHA-256 refusal, JIT permission, and FileProvider intent
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_pqshell-android-text.ps1')

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$androidRoot = Join-Path $repoRoot 'tools\harness\portfolio\android'
$appRoot = Join-Path $androidRoot 'app'
$mainRoot = Join-Path $appRoot 'src\main'
$srcRoot = Join-Path $mainRoot 'java\com\sza\pqcontrol'
$testRoot = Join-Path $appRoot 'src\test\java\com\sza\pqcontrol'
$csBridgeDir = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern\RemoteBridge'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

function Test-Sha256GuardSource([string]$VerifierText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $VerifierText.Contains('MessageDigest.isEqual')) {
        $problems.Add('verifier must use constant-time MessageDigest.isEqual')
    }
    if (-not $VerifierText.Contains('deleteFileQuietly(apkFile)')) {
        $problems.Add('verifier must delete APK on missing or mismatched hash')
    }
    if (-not $VerifierText.Contains('ApkHashVerificationResult.MissingHash')) {
        $problems.Add('verifier must refuse missing hash explicitly')
    }
    if (-not $VerifierText.Contains('ApkHashVerificationResult.Mismatch')) {
        $problems.Add('verifier must refuse mismatched hash explicitly')
    }
    return @($problems)
}

function Test-InstallSafetySource([string]$ManifestXml, [string]$PlannerText, [string]$ActivityText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $ManifestXml.Contains('android.permission.REQUEST_INSTALL_PACKAGES')) {
        $problems.Add('manifest missing REQUEST_INSTALL_PACKAGES')
    }
    if (-not $ManifestXml.Contains('androidx.core.content.FileProvider')) {
        $problems.Add('manifest missing FileProvider declaration')
    }
    if (-not $ManifestXml.Contains('android:exported="false"')) {
        $problems.Add('FileProvider must not be exported')
    }
    if (-not $ManifestXml.Contains('android:grantUriPermissions="true"')) {
        $problems.Add('FileProvider must grant temporary URI permissions')
    }
    if ($ManifestXml -match 'android\.permission\.(CAMERA|READ_EXTERNAL_STORAGE|WRITE_EXTERNAL_STORAGE)') {
        $problems.Add('manifest must not declare eager unrelated runtime permissions')
    }
    if (-not $PlannerText.Contains('file://')) {
        $problems.Add('planner must document/refuse file:// URIs')
    }
    if (-not $PlannerText.Contains('if (!uriString.startsWith(requiredUriPrefix))')) {
        $problems.Add('planner must require scoped content://<authority>/ prefix')
    }
    $onCreateMatch = [regex]::Match($ActivityText, '(?s)override fun onCreate\(.*?setContent\s*\{')
    if ($onCreateMatch.Success -and $onCreateMatch.Value.Contains('unknownSourcesLauncher.launch(')) {
        $problems.Add('unknownSourcesLauncher must never launch eagerly inside onCreate')
    }
    $launchHits = @([regex]::Matches($ActivityText, 'unknownSourcesLauncher\.launch\('))
    if ($launchHits.Count -ne 1) {
        $problems.Add("expected exactly 1 JIT unknownSourcesLauncher.launch site, found $($launchHits.Count)")
    }
    if (-not $ActivityText.Contains('viewModel.installLaunchRequests.collect')) {
        $problems.Add('MainActivity must collect installLaunchRequests for JIT permission and install intents')
    }
    return @($problems)
}

Run-Case '1. file layout, no *token*/*secret* names, API 24 guard, house style, zero hex UI colors' {
    $required = @(
        'domain\build\RemoteBuildModels.kt',
        'domain\build\AndroidBuildEligibilityAndSafety.kt',
        'domain\build\ApkSha256Verifier.kt',
        'domain\build\ApkInstallCoordinator.kt',
        'domain\build\RemoteBuildController.kt',
        'data\build\AndroidApkInstaller.kt',
        'ui\build\RemoteBuildDeliverSheet.kt'
    )
    foreach ($rel in $required) {
        Assert-That (Test-Path -LiteralPath (Join-Path $srcRoot $rel) -PathType Leaf) "missing source file: $rel"
    }
    Assert-That (Test-Path -LiteralPath (Join-Path $mainRoot 'res\xml\apk_install_file_paths.xml') -PathType Leaf) 'missing res/xml/apk_install_file_paths.xml'

    $badFiles = @(Get-ChildItem -LiteralPath $androidRoot -Recurse -File | Where-Object { $_.Name -match 'token|secret' })
    Assert-That ($badFiles.Count -eq 0) ("filename matches *token*/*secret*: " + (($badFiles | ForEach-Object { $_.Name }) -join ', '))

    $allMainKt = @(Get-ChildItem -LiteralPath $srcRoot -Recurse -Filter '*.kt')
    foreach ($f in $allMainKt) {
        $txt = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not ($txt -match '(?m)^\s*import\s+java\.util\.Base64\b' -or $txt.Contains('java.util.Base64.'))) "$($f.Name) uses java.util.Base64 (API 26+, violates minSdk 24)"
        Assert-That (-not ($txt -match '(?m)^\s*import\s+java\.nio\.file\b' -or $txt.Contains('java.nio.file.'))) "$($f.Name) uses java.nio.file (API 26+, violates minSdk 24)"
        Assert-That (-not $txt.Contains('TODO(')) "$($f.Name) contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$($f.Name) uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$($f.Name) contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$($f.Name) contains em/en-dash"
    }

    $sheetText = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\build\RemoteBuildDeliverSheet.kt') -Raw
    Assert-That ($sheetText -notmatch 'Color\(0x[0-9A-Fa-f]{6,8}\)') 'RemoteBuildDeliverSheet.kt must use LocalPqPalette, not hardcoded hex colors'

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'
}

Run-Case '2. Android eligibility, Invariant 4 release exclusion, and RemoteCommandCatalog parity' {
    $catalog = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteCommandCatalog.cs') -Raw
    $safety = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\build\AndroidBuildEligibilityAndSafety.kt') -Raw

    Assert-That ($catalog.Contains('"build run"') -and $safety.Contains('const val VERB_BUILD_RUN = "build run"')) 'build run verb mismatch against RemoteCommandCatalog.cs'
    foreach ($tok in @('supportsAndroidBuild', 'artifactExtensions', 'platformOverlay', 'release', 'publish', 'google-play', 'msstore', 'winget', 'bundlerelease', 'debug-deliver', 'ReleaseActionForbiddenException')) {
        Assert-That ($safety.Contains($tok)) "AndroidBuildEligibilityAndSafety.kt missing: $tok"
    }

    $models = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $srcRoot 'domain\model\PortfolioModels.kt') -Raw)
    foreach ($field in @('val platformOverlay: String? = null', 'val supportsAndroidBuild: Boolean? = null', 'val artifactExtensions: List<String> = emptyList()')) {
        Assert-That ($models.Contains($field)) "PortfolioModels.kt missing defaulted field: $field"
    }
}

Run-Case '3. 6-stage lifecycle, A7 BuildReadyEvent hook, chunked download, and MissingGrant' {
    $models = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $srcRoot 'domain\build\RemoteBuildModels.kt') -Raw)
    foreach ($stage in @('"В очереди"', '"Ожидание токена сборки"', '"Сборка"', '"Доставка"', '"Готово"', '"Ошибка"', 'BuildReadyEvent', 'BuildReadyEventListener')) {
        Assert-That ($models.Contains($stage)) "RemoteBuildModels.kt missing: $stage"
    }

    $controller = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $srcRoot 'domain\build\RemoteBuildController.kt') -Raw)
    foreach ($tok in @('BridgeChunkedApkDownloader', 'Base64Codec.decode', 'buildReadyEvents', 'buildReadyListener?.onBuildReady', 'MISSING_HIGH_RISK_GRANT', 'High-Risk Control', 'ApkSha256Verifier.verifyAndEnforce', 'SHA256_MISMATCH', 'SHA256_MISSING')) {
        Assert-That ($controller.Contains($tok)) "RemoteBuildController.kt missing: $tok"
    }
}

Run-Case '4. mandatory SHA-256 verification, delete-on-failure, and negative fixture' {
    $verifier = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\build\ApkSha256Verifier.kt') -Raw
    $issues = @(Test-Sha256GuardSource $verifier)
    Assert-That ($issues.Count -eq 0) ("ApkSha256Verifier violations: " + ($issues -join '; '))

    $badVerifier = $verifier.Replace('MessageDigest.isEqual', 'String.equals').Replace('deleteFileQuietly(apkFile)', 'true')
    $badIssues = @(Test-Sha256GuardSource $badVerifier)
    Assert-That ($badIssues.Count -ge 2) "negative SHA-256 fixture must catch injected flaws, got: $($badIssues -join '; ')"
}

Run-Case '5. JIT REQUEST_INSTALL_PACKAGES, FileProvider XML/manifest, and negative fixture' {
    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    $pathsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\xml\apk_install_file_paths.xml') -Raw
    $planner = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\build\ApkInstallCoordinator.kt') -Raw
    $installer = Get-Content -LiteralPath (Join-Path $srcRoot 'data\build\AndroidApkInstaller.kt') -Raw
    $activity = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw

    Assert-That ($pathsXml.Contains('remote_builds/')) 'apk_install_file_paths.xml must scope cache-path to remote_builds/'
    Assert-That ($installer.Contains('Build.VERSION.SDK_INT >= Build.VERSION_CODES.O')) 'AndroidApkInstaller must guard API 26+ calls'
    Assert-That ($installer.Contains('FLAG_GRANT_READ_URI_PERMISSION')) 'AndroidApkInstaller must grant temporary read URI permission'

    $issues = @(Test-InstallSafetySource $manifest $planner $activity)
    Assert-That ($issues.Count -eq 0) ("install safety violations: " + ($issues -join '; '))

    $badManifest = $manifest.Replace('android:exported="false"', 'android:exported="true"').Replace(
        'INTERNET" />', 'INTERNET" /><uses-permission android:name="android.permission.CAMERA" />'
    )
    $badIssues = @(Test-InstallSafetySource $badManifest $planner.Replace('requiredUriPrefix', 'ignoredPrefix') $activity)
    Assert-That ($badIssues.Count -ge 3) "negative install fixture must catch injected flaws, got: $($badIssues -join '; ')"
}

Run-Case '6. UI sheet, Projects gating, ViewModel, Shell, MainActivity, and strings wiring' {
    $projectsUi = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\projects\ProjectsAndQueueScreen.kt') -Raw
    Assert-That ($projectsUi.Contains('AndroidProjectEligibilityPolicy.evaluate') -and $projectsUi.Contains('seams.remoteBuild?.isAvailable == true')) `
        'ProjectsAndQueueScreen must gate Build & Deliver on Android eligibility'

    $shell = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    foreach ($tok in @('RemoteBuildDeliverSheet(', 'remoteBuilds:', 'activeBuildSheetProjectKey:', 'onOpenBuildDeliverSheet', 'onTapInstallBuild')) {
        Assert-That ($shell.Contains($tok)) "PqControlShell.kt missing: $tok"
    }

    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    foreach ($tok in @('RemoteBuildController', 'buildReadyEvents', 'installLaunchRequests', 'triggerRemoteBuild', 'requestInstallBuild', 'onUnknownSourcesPermissionResult', 'remoteBuildController.applyStreamEvent')) {
        Assert-That ($vm.Contains($tok)) "PqControlViewModel.kt missing: $tok"
    }

    $activity = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    foreach ($tok in @('RemoteBuildSeam', 'unknownSourcesLauncher', 'AndroidApkInstaller', 'remoteBuildCacheRoot = cacheDir')) {
        Assert-That ($activity.Contains($tok)) "MainActivity.kt missing: $tok"
    }
    Assert-That (-not ($activity -match 'val\s+cacheDir\s*=\s*File\(\s*filesDir')) 'MainActivity.kt must not shadow Activity.getCacheDir() with filesDir'

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    foreach ($key in @('build_sheet_title', 'build_safety_note', 'build_action_install', 'build_sha256_verified', 'build_sha256_failed_notice', 'build_grant_missing_notice')) {
        Assert-That ($stringsXml.Contains("name=`"$key`"")) "strings.xml missing key: $key"
    }
}

Run-Case '7. JVM unit test suites cover lifecycle, safety, SHA-256 refusal, JIT permission, and FileProvider' {
    $expectedTests = @{
        'RemoteBuildLifecycleAndPolicyTest.kt' = @(
            'evaluatesAndroidProjectEligibilityAndExcludesNonAndroidProjects',
            'refusesOneWayReleaseAndVTagArgumentsBeforeDispatch',
            'streamsBuildStagesFromQueuedToReadyAndEmitsBuildReadyHookForA7',
            'surfacesMissingHighRiskGrantOfflineAndFailedStatesWithoutSilentRetry'
        )
        'ApkSha256AndInstallerIntentTest.kt' = @(
            'verifiesMatchingSha256SidecarAndAllowsInstall',
            'deletesApkAndRefusesInstallOnSha256MismatchOrMissingHash',
            'requestsUnknownSourcesPermissionJustInTimeOnlyOnInstallTap',
            'preparesScopedFileProviderContentUriIntentWithReadGrantAndRefusesFileUri'
        )
    }
    foreach ($entry in $expectedTests.GetEnumerator()) {
        $p = Join-Path $testRoot $entry.Key
        Assert-That (Test-Path -LiteralPath $p -PathType Leaf) "missing JVM test file: $($entry.Key)"
        $txt = Get-Content -LiteralPath $p -Raw
        Assert-That ($txt.Contains('@Test')) "$($entry.Key) has no @Test cases"
        foreach ($fn in $entry.Value) {
            Assert-That ($txt.Contains("fun $fn(")) "$($entry.Key) missing test method: $fn"
        }
    }
}

$clock.Stop()
Write-Host ("pqshell-android-remote-build: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })