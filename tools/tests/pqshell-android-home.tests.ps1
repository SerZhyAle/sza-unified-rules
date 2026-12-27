#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural and safety gate for the PQ Control Android Mission Control Home and steering (CANONR-1026).
.DESCRIPTION
    Verifies file layout, API 24 NewApi guard, house style, Home reducer and countdown formatting, steering
    controller Stop confirmation guard (with negative fixture), MissionControlHomeScreen integration and
    dead-code cleanup in PqControlShell.kt, live delta/report parity against RemoteTriageAndReaderService.cs
    and RemoteCommandCatalog.cs, AndroidManifest normal-only permission invariance, and JVM unit test coverage.
    Runs in-process with zero Gradle execution.
    Cases:
      1  file layout, no *token*/*secret* names, API 24 guard, zero TODO()/GlobalScope, house style
      2  Home models and reducer contract (banner kinds, offline banner, countdown, quick capture, non-color cues)
      3  steering controller verbs, Stop confirmation guard, zero silent retries, and negative fixture
      4  MissionControlHomeScreen UI and shell/ViewModel/MainActivity wiring (HomeOverviewPane removed)
      5  BridgeDeltaReducer/BridgeConnectionManager delta/report parity and manifest permission invariance
      6  MissionControlHomeReducerTest.kt covers all 6 required JVM unit test methods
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
$homeDir = Join-Path $srcRoot 'ui\home'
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

function Test-StopConfirmationSafety([string]$ControllerText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $ControllerText.Contains('StopConfirmationState.Confirming')) {
        $problems.Add('confirmStop must require StopConfirmationState.Confirming')
    }
    $reqMatch = [regex]::Match($ControllerText, '(?s)fun requestStop\((.*?)\n    \}')
    if (-not $reqMatch.Success) {
        $problems.Add('requestStop method missing')
    }
    elseif ($reqMatch.Groups[1].Value.Contains('sendSteeringCommand(') -or $reqMatch.Groups[1].Value.Contains('VERB_QUEUE_STOP')) {
        $problems.Add('requestStop must never dispatch VERB_QUEUE_STOP directly')
    }
    if (-not $ControllerText.Contains('unknown-verb')) {
        $problems.Add('must handle unknown-verb honestly for older bridges')
    }
    return @($problems)
}

Run-Case '1. home file layout, no *token*/*secret* names, API 24 guard, house style' {
    foreach ($file in @('MissionControlHomeModels.kt', 'MissionControlHomeReducer.kt', 'HomeSteeringController.kt', 'MissionControlHomeScreen.kt')) {
        Assert-That (Test-Path -LiteralPath (Join-Path $homeDir $file) -PathType Leaf) "missing home file: $file"
    }
    $badFiles = @(Get-ChildItem -LiteralPath $androidRoot -Recurse -File | Where-Object { $_.Name -match 'token|secret' })
    Assert-That ($badFiles.Count -eq 0) ("filename matches *token*/*secret*: " + (($badFiles | ForEach-Object { $_.Name }) -join ', '))

    $homeKt = @(Get-ChildItem -LiteralPath $homeDir -Filter '*.kt')
    $testFile = Get-Item -LiteralPath (Join-Path $testRoot 'MissionControlHomeReducerTest.kt')
    foreach ($f in ($homeKt + @($testFile))) {
        $txt = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not $txt.Contains('java.util.Base64')) "$($f.Name) uses java.util.Base64 (violates minSdk 24)"
        Assert-That (-not $txt.Contains('TODO(')) "$($f.Name) contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$($f.Name) uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$($f.Name) contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$($f.Name) contains em/en-dash"
    }
    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'
}

Run-Case '2. Home models and reducer contract (banners, countdown, offline gating, quick capture)' {
    $models = Get-Content -LiteralPath (Join-Path $homeDir 'MissionControlHomeModels.kt') -Raw
    foreach ($tok in @('enum class HomeBannerKind', 'OFFLINE_CACHED', 'OFFLINE_EMPTY', 'StopConfirmationState', 'QuickCaptureTarget', 'quickCaptureEnabled', 'liveControlsDisabledReason')) {
        Assert-That ($models.Contains($tok)) "MissionControlHomeModels.kt missing $tok"
    }
    $reducer = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $homeDir 'MissionControlHomeReducer.kt') -Raw)
    foreach ($tok in @(
        'object ProviderQuotaCountdownFormatter',
        'object HomeQuickCaptureRouter',
        'object MissionControlHomeReducer',
        'Офлайн - последнее обновление: ',
        'Время сброса неизвестно',
        'Сброс сейчас',
        '"Активно"', '"На паузе"', '"Остановлено"', '"Офлайн"',
        'quickCaptureEnabled = true',
        'OfflineReason.AIRPLANE_MODE'
    )) {
        Assert-That ($reducer.Contains($tok)) "MissionControlHomeReducer.kt missing $tok"
    }
}

Run-Case '3. steering controller verbs, Stop confirmation guard, and negative fixture' {
    $csCatalog = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteCommandCatalog.cs') -Raw
    $controller = Get-Content -LiteralPath (Join-Path $homeDir 'HomeSteeringController.kt') -Raw

    foreach ($verb in @('queue pause', 'queue resume')) {
        Assert-That ($csCatalog.Contains("`"$verb`"") -and $controller.Contains("`"$verb`"")) "verb mismatch with RemoteCommandCatalog.cs: $verb"
    }
    Assert-That ($controller.Contains('VERB_QUEUE_STOP = "queue stop"')) 'HomeSteeringController must define VERB_QUEUE_STOP = "queue stop"'

    $issues = @(Test-StopConfirmationSafety $controller)
    Assert-That ($issues.Count -eq 0) ("HomeSteeringController violations: " + ($issues -join '; '))

    # Provable-failable negative fixture: injecting direct VERB_QUEUE_STOP inside requestStop must fail.
    $badCtrl = $controller.Replace(
        'if (_state.value.inFlightAction != null) return',
        'gateway.sendSteeringCommand(VERB_QUEUE_STOP, emptyMap())'
    )
    $badIssues = @(Test-StopConfirmationSafety $badCtrl)
    Assert-That ($badIssues.Count -ge 1) 'negative fixture must catch unconfirmed Stop dispatch inside requestStop'
}

Run-Case '4. MissionControlHomeScreen UI and shell/ViewModel/MainActivity integration' {
    $screen = Get-Content -LiteralPath (Join-Path $homeDir 'MissionControlHomeScreen.kt') -Raw
    foreach ($tok in @('LocalPqPalette', 'LocalPqMetrics', 'ModalBottomSheet', 'PqDestination.WORKERS', 'PqDestination.LIMITS', 'seams.triage', 'seams.voiceCapture', 'StopConfirmationSheet', 'LaunchedEffect(', 'state.homeSteeringInFlight', 'state.homeSteeringFeedback', 'state.homeSteeringFeedbackIsError')) {
        Assert-That ($screen.Contains($tok)) "MissionControlHomeScreen.kt missing $tok"
    }
    $shell = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    Assert-That ($shell.Contains('MissionControlHomeScreen(')) 'PqControlShell must delegate Home to MissionControlHomeScreen'
    Assert-That (-not $shell.Contains('private fun HomeOverviewPane(')) 'dead HomeOverviewPane must be removed from PqControlShell.kt'

    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    foreach ($fn in @('fun pausePortfolio()', 'fun resumePortfolio()', 'fun requestStopPortfolio()', 'fun cancelStopPortfolio()', 'fun confirmStopPortfolio()', 'fun refreshDashboard()')) {
        Assert-That ($vm.Contains($fn)) "PqControlViewModel missing $fn"
    }

    $main = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    foreach ($ref in @('viewModel::pausePortfolio', 'viewModel::resumePortfolio', 'viewModel::requestStopPortfolio', 'viewModel::confirmStopPortfolio', 'viewModel::refreshDashboard')) {
        Assert-That ($main.Contains($ref)) "MainActivity missing wiring: $ref"
    }
}

Run-Case '5. BridgeDeltaReducer/BridgeConnectionManager parity and manifest invariance' {
    $csTriage = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteTriageAndReaderService.cs') -Raw
    Assert-That ($csTriage.Contains('approvals') -and $csTriage.Contains('deviceTests') -and $csTriage.Contains('isStale')) 'RemoteTriageAndReaderService.cs missing expected JSON fields'

    $reducer = Get-Content -LiteralPath (Join-Path $srcRoot 'data\bridge\BridgeDeltaReducer.kt') -Raw
    foreach ($tok in @('fun applyTriageList(', 'fun applyNightlyReport(', 'fun applyLocalSteeringState(', '"limits.delta"', '"nightly.delta"', '"triage.delta"', 'event.seq <= current.snapshotSeq')) {
        Assert-That ($reducer.Contains($tok)) "BridgeDeltaReducer.kt missing $tok"
    }
    $mgr = Get-Content -LiteralPath (Join-Path $srcRoot 'data\bridge\BridgeConnectionManager.kt') -Raw
    foreach ($tok in @('sendCommand("triage list")', 'sendCommand("report show", mapOf("name" to "nightly"))', 'suspend fun refreshSnapshotNow()', 'if (snapshotCache.state.value.snapshot == null)')) {
        Assert-That ($mgr.Contains($tok)) "BridgeConnectionManager.kt missing $tok"
    }
    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    $perms = @([regex]::Matches($manifest, 'uses-permission[^>]*android:name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    foreach ($p in $perms) {
        Assert-That ($p -in @('android.permission.INTERNET', 'android.permission.ACCESS_NETWORK_STATE', 'android.permission.REQUEST_INSTALL_PACKAGES', 'android.permission.POST_NOTIFICATIONS', 'android.permission.RECORD_AUDIO')) "unexpected permission in AndroidManifest.xml: $p"
    }
    Assert-That ($manifest.Contains('usesCleartextTraffic="false"')) 'AndroidManifest.xml must keep usesCleartextTraffic=false'
}

Run-Case '6. MissionControlHomeReducerTest.kt covers all 6 required JVM unit tests' {
    $testPath = Join-Path $testRoot 'MissionControlHomeReducerTest.kt'
    Assert-That (Test-Path -LiteralPath $testPath -PathType Leaf) 'missing MissionControlHomeReducerTest.kt'
    $txt = Get-Content -LiteralPath $testPath -Raw
    foreach ($fn in @(
        'reducesHomeUiStateFromLiveSnapshotAndDeltas',
        'formatsProviderLimitCountdownsAccurately',
        'offlineAndAirplaneModeShowCachedBannerAndGateLiveSteeringWithPlainReason',
        'stopConfirmationFlowRequiresExplicitConfirmAndCannotBypass',
        'quickCaptureHandoffUsesVoiceSeamWhenAvailableAndFallsBackToOfflineTextQueue',
        'deltaReducerAppliesLimitsNightlyAndTriagePayloads'
    )) {
        Assert-That ($txt.Contains("fun $fn(")) "MissionControlHomeReducerTest.kt missing test method: $fn"
    }
}

$clock.Stop()
Write-Host ("pqshell-android-home: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
