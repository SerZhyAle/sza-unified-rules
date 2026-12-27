#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural gate for PQ Control Android Mobile Test Lab & Stage Viewer (CANONR-1070).
.DESCRIPTION
    Verifies file layout, zero *token*/*secret* filenames, API 24 NewApi guards, house style,
    zero hardcoded Color(0x...) in domain/lab and ui/lab, CANONR-1065 verb parity, passive
    non-waking refresh, zero destructive personal-device commands, Owner Hold and High-Risk
    Wake/Sleep grant gating with PC memory reclamation feedback (including negative fixture),
    on-demand pinch-zoomable Screenshot Viewer, PqControlShell/ViewModel/Activity/strings wiring,
    AndroidManifest invariance, and JVM unit test coverage. Runs in-process with zero Gradle execution.
    Cases:
      1  file layout, no *token*/*secret* names, API 24 guard, house style, zero hex UI colors
      2  domain models, states, plain-language offline/sleeping copy, leases, resources, safety notice
      3  repository & wire DTOs: CANONR-1065 verb parity, Base64Codec, non-waking refresh, zero wipes
      4  Owner Hold & High-Risk Wake/Sleep grant gating and PC memory feedback with negative fixture
      5  on-demand pinch-zoomable Screenshot Viewer (gestures, zoom bounds, timestamp, retry, no stream)
      6  TestLabSeam wiring across Shell, ViewModel, Activity, strings, and AndroidManifest invariance
      7  TestLabAndStageViewerTest.kt covers all 5 required JVM unit test methods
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
$domainDir = Join-Path $srcRoot 'domain\lab'
$dataDir = Join-Path $srcRoot 'data\lab'
$uiDir = Join-Path $srcRoot 'ui\lab'
$testRoot = Join-Path $appRoot 'src\test\java\com\sza\pqcontrol'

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

function Test-LabSafetyGuards([string]$ModelsText, [string]$RepoText, [string]$ScreenUiText, [string]$ViewerUiText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $ModelsText.Contains('canSelfWiden: Boolean = false') -or $ModelsText.Contains('canSelfWiden = true')) {
        $problems.Add('Lab grant refusals must keep canSelfWiden = false and never self-widen')
    }
    if (-not $ModelsText.Contains('NO_AUTO_WAKE_ON_REFRESH = true')) {
        $problems.Add('NO_AUTO_WAKE_ON_REFRESH must stay true')
    }
    if (-not $RepoText.Contains('if (target.state.isSleeping)')) {
        $problems.Add('Repository must refuse screenshot capture on sleeping stages without waking')
    }
    if ($ScreenUiText -match 'Color\(0x[0-9A-Fa-f]{6,8}\)' -or $ViewerUiText -match 'Color\(0x[0-9A-Fa-f]{6,8}\)') {
        $problems.Add('ui/lab files must use LocalPqPalette, not hardcoded Color(0x...)')
    }
    if (-not $ModelsText.Contains('External Control -> Device Grants')) {
        $problems.Add('LabAccessGateResolver must guide the owner to PQShell External Control -> Device Grants')
    }
    if ($RepoText -match 'setup grant|wipe-device|factory-reset|uninstall-app') {
        $problems.Add('Repository must never call setup grant or wipe/reset/uninstall commands')
    }
    return @($problems)
}

Run-Case '1. file layout, no *token*/*secret* names, API 24 guard, house style, zero hex colors' {
    $required = @(
        'domain\lab\TestLabModels.kt',
        'domain\lab\TestLabController.kt',
        'data\lab\TestLabTransport.kt',
        'data\lab\TestLabWireDtos.kt',
        'data\lab\TestLabRepository.kt',
        'ui\lab\StageScreenshotViewerSheet.kt',
        'ui\lab\TestLabAndStageViewerScreen.kt'
    )
    foreach ($rel in $required) {
        Assert-That (Test-Path -LiteralPath (Join-Path $srcRoot $rel) -PathType Leaf) "missing source file: $rel"
    }

    $badFiles = @(Get-ChildItem -LiteralPath $androidRoot -Recurse -File | Where-Object { $_.Name -match 'token|secret' })
    Assert-That ($badFiles.Count -eq 0) ("filename matches *token*/*secret*: " + (($badFiles | ForEach-Object { $_.Name }) -join ', '))

    $checkedFiles = @(
        (Get-ChildItem -LiteralPath $domainDir -Filter '*.kt') +
        (Get-ChildItem -LiteralPath $dataDir -Filter '*.kt') +
        (Get-ChildItem -LiteralPath $uiDir -Filter '*.kt') +
        @((Get-Item -LiteralPath (Join-Path $testRoot 'TestLabAndStageViewerTest.kt')))
    )
    foreach ($f in $checkedFiles) {
        $txt = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not $txt.Contains('java.util.Base64')) "$($f.Name) uses java.util.Base64 (API 26+, violates minSdk 24)"
        Assert-That (-not $txt.Contains('java.nio.file')) "$($f.Name) uses java.nio.file (violates API 24 guard)"
        Assert-That (-not $txt.Contains('TODO(')) "$($f.Name) contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$($f.Name) uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$($f.Name) contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$($f.Name) contains em/en-dash"
        Assert-That (-not [regex]::IsMatch($txt, 'Color\(0x')) "$($f.Name) contains hardcoded Color(0x...) literal"
    }
}

Run-Case '2. domain models, states, plain-language offline/sleeping copy, leases, resources, safety' {
    $models = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $domainDir 'TestLabModels.kt') -Raw)
    foreach ($tok in @(
        'enum class LabTargetKind', 'WINDOWS_STAGE', 'ANDROID_DEVICE', 'EMULATOR', 'BROWSER_PROFILE',
        'enum class LabPowerState', 'ONLINE', 'RUNNING', 'SLEEPING', 'OFFLINE', 'UNREACHABLE', 'OWNER_HELD',
        'Сохранён на диск для освобождения памяти ПК', 'Пассивное обновление никогда не будит его автоматически',
        'data class LabTargetLease', 'formatHeldDuration', 'data class LabResourceUsage',
        'object LabTargetValidator', 'Групповые шаблоны целей лаборатории запрещены',
        'PERSONAL_DEVICE_SAFETY_NOTICE', 'NO_AUTO_WAKE_ON_REFRESH = true',
        'object TestLabProjector', 'enum class LabPaneMode', 'AdaptiveLabLayoutResolver'
    )) {
        Assert-That ($models.Contains($tok)) "TestLabModels.kt missing: $tok"
    }
}

Run-Case '3. repository & wire DTOs: CANONR-1065 verb parity, Base64Codec, non-waking refresh, zero wipes' {
    $dtos = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $dataDir 'TestLabWireDtos.kt') -Raw)
    $repo = Get-Content -LiteralPath (Join-Path $dataDir 'TestLabRepository.kt') -Raw
    $transport = Get-Content -LiteralPath (Join-Path $dataDir 'TestLabTransport.kt') -Raw

    foreach ($verb in @('"lab list"', '"lab hold"', '"stage wake"', '"stage sleep"', '"screenshot capture"')) {
        Assert-That ($repo.Contains($verb)) "TestLabRepository.kt missing CANONR-1065 verb: $verb"
    }
    foreach ($tok in @('Base64Codec.decode', 'parseLabList', 'parseLabHoldAck', 'parseStagePowerAck', 'parseScreenshotPayload', 'secureWindow')) {
        Assert-That ($dtos.Contains($tok)) "TestLabWireDtos.kt missing: $tok"
    }
    Assert-That ($transport.Contains('interface TestLabTransport') -and $transport.Contains('class BridgeConnectionTestLabTransport')) `
        'TestLabTransport.kt missing transport interface or bridge adapter'

    # Ensure refreshLab strictly calls only VERB_LAB_LIST
    $refreshBlock = [regex]::Match($repo, '(?s)suspend fun refreshLab\(.*?\n    \}').Value
    Assert-That ($refreshBlock.Contains('VERB_LAB_LIST') -and -not $refreshBlock.Contains('VERB_STAGE_WAKE') -and -not $refreshBlock.Contains('wakeStage')) `
        'refreshLab must remain strictly passive and never call stage wake'

    # Confirm PC memory reclamation feedback text in wire parser
    Assert-That ($dtos.Contains('память ПК освобождена') -and $dtos.Contains('reclaimedMemoryMb')) `
        'parseStagePowerAck must emit PC memory reclamation feedback'
}

Run-Case '4. Owner Hold & High-Risk Wake/Sleep grant gating with negative fixture' {
    $models = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $domainDir 'TestLabModels.kt') -Raw)
    $repo = Get-Content -LiteralPath (Join-Path $dataDir 'TestLabRepository.kt') -Raw
    $screenUi = Get-Content -LiteralPath (Join-Path $uiDir 'TestLabAndStageViewerScreen.kt') -Raw
    $viewerUi = Get-Content -LiteralPath (Join-Path $uiDir 'StageScreenshotViewerSheet.kt') -Raw

    $issues = @(Test-LabSafetyGuards $models $repo $screenUi $viewerUi)
    Assert-That ($issues.Count -eq 0) ("lab safety violations: " + ($issues -join '; '))

    # Provable-failable negative fixture catching self-widening, auto-wake, hex color, and missing guidance
    $badModels = $models.Replace('canSelfWiden: Boolean = false', 'canSelfWiden: Boolean = true').Replace(
        'NO_AUTO_WAKE_ON_REFRESH = true', 'NO_AUTO_WAKE_ON_REFRESH = false'
    ).Replace('External Control -> Device Grants', 'Settings')
    $badRepo = $repo.Replace('if (target.state.isSleeping)', 'if (false)') + "`nsetup grant"
    $badScreen = $screenUi + "`nval c = Color(0xFFFF0000)"
    $badIssues = @(Test-LabSafetyGuards $badModels $badRepo $badScreen $viewerUi)
    Assert-That ($badIssues.Count -ge 6) "negative fixture must flag all injected flaws, got $($badIssues.Count): $($badIssues -join '; ')"
}

Run-Case '5. on-demand pinch-zoomable Screenshot Viewer (gestures, zoom bounds, timestamp, retry, no stream)' {
    $viewer = Get-Content -LiteralPath (Join-Path $uiDir 'StageScreenshotViewerSheet.kt') -Raw
    foreach ($tok in @(
        'detectTransformGestures', 'detectTapGestures', 'graphicsLayer', 'onSizeChanged',
        'BitmapFactory.decodeByteArray', 'ImageZoomMath.MIN_ZOOM', 'ImageZoomMath.MAX_ZOOM',
        'R.string.lab_screenshot_captured_at', 'R.string.lab_screenshot_reset_zoom',
        'R.string.lab_screenshot_refresh', 'R.string.lab_action_retry',
        'R.string.lab_screenshot_decode_failed', 'R.string.lab_screenshot_on_demand_note',
        'viewerState.isSleepingStage'
    )) {
        Assert-That ($viewer.Contains($tok)) "StageScreenshotViewerSheet.kt missing: $tok"
    }
    Assert-That (-not $viewer.Contains('while (true)') -and -not $viewer.Contains('delay(')) `
        'StageScreenshotViewerSheet must be strictly on-demand with zero polling/streaming loops'
}

Run-Case '6. TestLabSeam wiring across Shell, ViewModel, Activity, strings, and AndroidManifest invariance' {
    $seamModels = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\AdaptiveShellModels.kt') -Raw
    Assert-That ($seamModels.Contains('interface TestLabSeam') -and $seamModels.Contains('val testLab: TestLabSeam? = null')) `
        'AdaptiveShellModels.kt missing TestLabSeam'

    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    foreach ($tok in @(
        'BridgeConnectionTestLabTransport', 'TestLabRepository', 'TestLabController',
        'openTestLab', 'closeTestLab', 'refreshTestLab', 'toggleTestLabOwnerHold',
        'wakeTestLabStage', 'sleepTestLabStage', 'captureTestLabScreenshot',
        'updateTestLabScreenshotTransform', 'toggleTestLabScreenshotDoubleTap',
        'resetTestLabScreenshotZoom', 'stepTestLabScreenshotZoom'
    )) {
        Assert-That ($vm.Contains($tok)) "PqControlViewModel.kt missing: $tok"
    }

    $shell = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    foreach ($tok in @(
        'testLabPanel:', 'TestLabAndStageViewerScreen(', 'StageScreenshotViewerSheet(',
        'LabAccessGateResolver.resolve', 'R.string.action_test_lab',
        'R.string.sessions_quick_bar_label', 'WaitingAmberBadge('
    )) {
        Assert-That ($shell.Contains($tok)) "PqControlShell.kt missing: $tok"
    }

    $activity = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    foreach ($tok in @(
        'TestLabSeam', 'testLab = testLabSeam',
        'onOpenTestLab = viewModel::openTestLab',
        'onWakeTestLabStage = viewModel::wakeTestLabStage',
        'onSleepTestLabStage = viewModel::sleepTestLabStage',
        'onCaptureTestLabScreenshot = viewModel::captureTestLabScreenshot'
    )) {
        Assert-That ($activity.Contains($tok)) "MainActivity.kt missing: $tok"
    }

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    foreach ($key in @(
        'action_test_lab', 'lab_screen_title', 'lab_action_owner_hold',
        'lab_action_wake', 'lab_action_sleep', 'lab_action_screenshot',
        'lab_screenshot_on_demand_note', 'lab_safety_footer_note'
    )) {
        Assert-That ($stringsXml.Contains("name=`"$key`"")) "strings.xml missing key: $key"
    }
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'

    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    foreach ($forbidden in @('CAMERA', 'READ_EXTERNAL_STORAGE', 'WRITE_EXTERNAL_STORAGE', 'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION')) {
        Assert-That (-not $manifest.Contains($forbidden)) "AndroidManifest.xml must not request eager dangerous permission: $forbidden"
    }
    Assert-That ($manifest.Contains('usesCleartextTraffic="false"') -and $manifest.Contains('allowBackup="false"')) `
        'AndroidManifest.xml must preserve usesCleartextTraffic=false and allowBackup=false'
}

Run-Case '7. TestLabAndStageViewerTest.kt covers all 5 required JVM unit test methods' {
    $p = Join-Path $testRoot 'TestLabAndStageViewerTest.kt'
    Assert-That (Test-Path -LiteralPath $p -PathType Leaf) 'missing TestLabAndStageViewerTest.kt'
    $txt = Get-Content -LiteralPath $p -Raw
    foreach ($fn in @(
        'parsesRichAndCompactLabListRendersLeasesStatesHeldDurationAndResourceCounts',
        'togglesOwnerHoldValidatesTargetsAndHandlesEverydayGrantRefusalWithoutSelfWidening',
        'gatesStageWakeAndSleepBehindHighRiskGrantReclaimsMemoryAndNeverAutoWakesOnRefresh',
        'capturesOnDemandScreenshotDecodesBase64ClampsPinchZoomPanBoundsAndHandlesFailures',
        'handlesOfflineFallbackReadOnlyPreservationAndAdaptiveLayoutWiring'
    )) {
        Assert-That ($txt.Contains("fun $fn(")) "TestLabAndStageViewerTest.kt missing test method: $fn"
    }
}

$clock.Stop()
Write-Host ("pqshell-android-test-lab: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
