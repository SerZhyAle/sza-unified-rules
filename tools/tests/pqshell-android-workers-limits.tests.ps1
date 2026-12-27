#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural and parity gate for PQ Control Android Live Workers monitor and
    Subscriptions & Limits screen (CANONR-1028).
.DESCRIPTION
    Verifies file layout, API 24 NewApi guards, house style, zero hardcoded hex colors in
    ui/workers/ and ui/limits/, stall/error threshold parity with CANONR-0936 WorkerStallDetector.cs,
    scroll-pinning delta feed, calm empty reasons, Force Kill double-confirmation parity with
    CANONR-0943 RemotePermissionEvaluator.cs and RemoteCommandCatalog.cs (with negative fixtures),
    Subscriptions & Limits countdown and Clear Limit flow (with negative fixture), ViewModel/Shell/
    MainActivity/strings wiring, AndroidManifest normal-only invariance, and JVM unit test coverage.
    Runs in-process with zero Gradle execution.
    Cases:
      1  file layout, no *token*/*secret* names, API 24 guard, house style, zero hex UI colors
      2  worker models, stall/error thresholds, calm empty reasons, feed store, delta reducer timestamps
      3  guarded worker steering parity with RemoteCommandCatalog/PermissionEvaluator & negative fixture
      4  Subscriptions & Limits projector, countdown, Clear Limit parity, offline guard & negative fixture
      5  LiveWorkersScreen and ProviderLimitsScreen Compose controls, scrollback, cooldown, empty state
      6  ViewModel, Shell, MainActivity, strings.xml wiring, and AndroidManifest normal-only invariance
      7  JVM unit test suites cover feed/scrollback, thresholds, Force Kill, countdown, and Clear Limit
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
$csObsDir = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern\Observatory'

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

function Test-WorkerSafetySource([string]$SteeringText, [string]$ScreenText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $SteeringText.Contains('if (!isOnline)')) {
        $problems.Add('steering controller must block dispatch when offline')
    }
    if (-not $SteeringText.Contains('ForceKillGuard.validateProof')) {
        $problems.Add('forceKill must validate double-confirmation proof locally')
    }
    if (-not $SteeringText.Contains('BridgeCommandOutcome.MissingGrant')) {
        $problems.Add('steering controller must surface MissingGrant explicitly')
    }
    if (-not $ScreenText.Contains('enabled = isOnline && remainingMs == 0L')) {
        $problems.Add('Force Kill step 2 button must enforce online state and cooldown')
    }
    if ($ScreenText -match 'Color\(0x[0-9A-Fa-f]{6,8}\)') {
        $problems.Add('ui/workers screen must not hardcode Color(0x...) values')
    }
    return @($problems)
}

function Test-LimitsSafetySource([string]$LimitsText, [string]$ScreenText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $LimitsText.Contains('if (!isOnline)')) {
        $problems.Add('clearLimit must refuse dispatch when offline')
    }
    if (-not $LimitsText.Contains('limit.status != ProviderPoolStatus.LIMIT_HELD')) {
        $problems.Add('clearLimit must only act on LIMIT_HELD pools')
    }
    if (-not $LimitsText.Contains('BridgeCommandOutcome.MissingGrant')) {
        $problems.Add('clearLimit must surface MissingGrant explicitly')
    }
    if ($ScreenText -match 'Color\(0x[0-9A-Fa-f]{6,8}\)') {
        $problems.Add('ui/limits screen must not hardcode Color(0x...) values')
    }
    return @($problems)
}

Run-Case '1. file layout, no *token*/*secret* names, API 24 guard, house style, zero hex UI colors' {
    $required = @(
        'domain\workers\LiveWorkerModels.kt',
        'domain\workers\LiveWorkerFeedStore.kt',
        'domain\workers\WorkerSteeringController.kt',
        'domain\limits\ProviderLimitsController.kt',
        'ui\workers\LiveWorkersScreen.kt',
        'ui\limits\ProviderLimitsScreen.kt'
    )
    foreach ($rel in $required) {
        Assert-That (Test-Path -LiteralPath (Join-Path $srcRoot $rel) -PathType Leaf) "missing source file: $rel"
    }

    $badFiles = @(Get-ChildItem -LiteralPath $androidRoot -Recurse -File | Where-Object { $_.Name -match 'token|secret' })
    Assert-That ($badFiles.Count -eq 0) ("filename matches *token*/*secret*: " + (($badFiles | ForEach-Object { $_.Name }) -join ', '))

    $allKt = @(Get-ChildItem -LiteralPath $appRoot -Recurse -Filter '*.kt')
    foreach ($f in $allKt) {
        $txt = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not $txt.Contains('java.util.Base64')) "$($f.Name) uses java.util.Base64 (API 26+, violates minSdk 24)"
        Assert-That (-not $txt.Contains('TODO(')) "$($f.Name) contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$($f.Name) uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$($f.Name) contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$($f.Name) contains em/en-dash"
    }

    foreach ($uiRel in @('ui\workers\LiveWorkersScreen.kt', 'ui\limits\ProviderLimitsScreen.kt')) {
        $uiTxt = Get-Content -LiteralPath (Join-Path $srcRoot $uiRel) -Raw
        Assert-That ($uiTxt -notmatch 'Color\(0x[0-9A-Fa-f]{6,8}\)') "$uiRel must use LocalPqPalette, not hardcoded hex colors"
    }

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'
}

Run-Case '2. worker models, thresholds, calm empty reasons, feed store, and delta reducer' {
    $csStall = Get-Content -LiteralPath (Join-Path $csObsDir 'WorkerStallDetector.cs') -Raw
    $models = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\workers\LiveWorkerModels.kt') -Raw
    Assert-That ($csStall.Contains('DefaultQuietThresholdSeconds = 180') -and $models.Contains('180_000L')) 'quiet threshold must match WorkerStallDetector (180s)'
    Assert-That ($csStall.Contains('DefaultThrashErrorCount = 3') -and $models.Contains('DEFAULT_ERROR_DANGER_THRESHOLD = 3')) 'error threshold must match WorkerStallDetector (3 errors)'

    foreach ($tok in @(
        'STALL_WARNING', 'ERROR_DANGER', 'WorkerEmptyReason.IDLE', 'WorkerEmptyReason.PAUSED',
        'WorkerEmptyReason.STOPPED', 'WorkerEmptyReason.PROVIDER_LIMIT', 'WorkerDurationFormatter'
    )) {
        Assert-That ($models.Contains($tok)) "LiveWorkerModels missing: $tok"
    }

    $store = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\workers\LiveWorkerFeedStore.kt') -Raw
    foreach ($tok in @('DEFAULT_MAX_STEPS_PER_WORKER = 120', 'notifyUserScrolledUp', 'notifyReachedBottom', 'jumpToLatest', 'workers.delta', 'alerts.updated', 'projectCards')) {
        Assert-That ($store.Contains($tok)) "LiveWorkerFeedStore missing: $tok"
    }

    $reducer = Get-Content -LiteralPath (Join-Path $srcRoot 'data\bridge\BridgeDeltaReducer.kt') -Raw
    foreach ($tok in @('existingBySlot', 'startedAtUtc', 'lastHeartbeatUtc', 'stepLine')) {
        Assert-That ($reducer.Contains($tok)) "BridgeDeltaReducer missing worker timestamp/step support: $tok"
    }
}

Run-Case '3. guarded worker steering parity and negative fixture' {
    $catalog = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteCommandCatalog.cs') -Raw
    $evaluator = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemotePermissionEvaluator.cs') -Raw
    $steering = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\workers\WorkerSteeringController.kt') -Raw
    $screen = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\workers\LiveWorkersScreen.kt') -Raw

    foreach ($verb in @('worker kill', 'queue pause')) {
        Assert-That ($catalog.Contains("`"$verb`"") -and $steering.Contains("`"$verb`"")) "verb mismatch against RemoteCommandCatalog.cs: $verb"
    }
    foreach ($constPair in @(
        @('ConfirmationMinGapSeconds = 1', 'CONFIRMATION_MIN_GAP_MS = 1_000L'),
        @('ConfirmationMaxGapSeconds = 120', 'CONFIRMATION_MAX_GAP_MS = 120_000L'),
        @('ConfirmationMaxAgeSeconds = 300', 'CONFIRMATION_MAX_AGE_MS = 300_000L')
    )) {
        Assert-That ($evaluator.Contains($constPair[0]) -and $steering.Contains($constPair[1])) "double-confirm constant mismatch: $($constPair[0])"
    }
    foreach ($arg in @('worker', 'confirm-first', 'confirm-second')) {
        Assert-That ($steering.Contains("`"$arg`"")) "WorkerSteeringController missing arg: $arg"
    }

    $issues = @(Test-WorkerSafetySource $steering $screen)
    Assert-That ($issues.Count -eq 0) ("worker safety violations: " + ($issues -join '; '))

    $badSteering = $steering.Replace('if (!isOnline)', 'if (false)').Replace('ForceKillGuard.validateProof', 'skipProofCheck')
    $badScreen = $screen.Replace('enabled = isOnline && remainingMs == 0L', 'enabled = true') + "`nval c = Color(0xFFFF0000)"
    $badIssues = @(Test-WorkerSafetySource $badSteering $badScreen)
    Assert-That ($badIssues.Count -ge 4) "negative worker safety fixture must catch injected flaws, got: $($badIssues -join '; ')"
}

Run-Case '4. Subscriptions & Limits projector, Clear Limit parity, and negative fixture' {
    $catalog = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteCommandCatalog.cs') -Raw
    $limits = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $srcRoot 'domain\limits\ProviderLimitsController.kt') -Raw)
    $screen = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\limits\ProviderLimitsScreen.kt') -Raw

    Assert-That ($catalog.Contains('"ticket release"') -and $limits.Contains('VERB_CLEAR_LIMIT = "ticket release"')) 'Clear Limit verb mismatch against RemoteCommandCatalog.cs'
    foreach ($tok in @('"Готов"', '"На лимите"', '"Выкл."', 'Сброс прямо сейчас', 'Сброс через ', 'canClearLimit', 'snapshotCache.save(')) {
        Assert-That ($limits.Contains($tok)) "ProviderLimitsController missing: $tok"
    }

    $issues = @(Test-LimitsSafetySource $limits $screen)
    Assert-That ($issues.Count -eq 0) ("limits safety violations: " + ($issues -join '; '))

    $badLimits = $limits.Replace('if (!isOnline)', 'if (false)').Replace('limit.status != ProviderPoolStatus.LIMIT_HELD', 'false')
    $badScreen = $screen + "`nval c = Color(0xFF00FF00)"
    $badIssues = @(Test-LimitsSafetySource $badLimits $badScreen)
    Assert-That ($badIssues.Count -ge 3) "negative limits fixture must catch injected flaws, got: $($badIssues -join '; ')"
}

Run-Case '5. LiveWorkersScreen and ProviderLimitsScreen Compose controls and offline states' {
    $workersUi = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\workers\LiveWorkersScreen.kt') -Raw
    foreach ($tok in @(
        'delay(1_000L)', 'snapshotFlow', 'onUserScrolledUp()', 'onReachedBottom()', 'onJumpToLatest()',
        'ForceKillConfirmationDialog', 'remainingCooldownMs', 'WorkerEmptyStateCard',
        'R.string.workers_offline_readonly_notice', 'R.string.workers_action_stop_after_pass', 'R.string.workers_action_force_kill'
    )) {
        Assert-That ($workersUi.Contains($tok)) "LiveWorkersScreen missing: $tok"
    }

    $limitsUi = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\limits\ProviderLimitsScreen.kt') -Raw
    foreach ($tok in @(
        'delay(1_000L)', 'ProviderLimitsProjector.project', 'ClearLimitConfirmationDialog',
        'R.string.limits_offline_readonly_notice', 'R.string.limits_action_clear_limit',
        'R.string.limits_summary_ready', 'R.string.limits_summary_held', 'R.string.limits_summary_off'
    )) {
        Assert-That ($limitsUi.Contains($tok)) "ProviderLimitsScreen missing: $tok"
    }
}

Run-Case '6. ViewModel, Shell, MainActivity, strings.xml wiring, and manifest invariance' {
    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    foreach ($tok in @(
        'LiveWorkerFeedStore', 'WorkerSteeringController', 'ProviderLimitsActionController',
        'onWorkerScrolledUp', 'onWorkerReachedBottom', 'jumpWorkerToLatest',
        'stopWorkerAfterPass', 'requestForceKill', 'confirmForceKillStepOne', 'confirmForceKillStepTwo',
        'dismissForceKillDialog', 'clearProviderLimit', 'dismissLimitActionFeedback', 'manager.streamEvents.collect'
    )) {
        Assert-That ($vm.Contains($tok)) "PqControlViewModel missing: $tok"
    }

    $shell = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    foreach ($tok in @('LiveWorkersScreen(', 'ProviderLimitsScreen(', 'NavigationBar(', 'NavigationRail(', 'ProjectPrivateQueuePane(')) {
        Assert-That ($shell.Contains($tok)) "PqControlShell missing: $tok"
    }
    Assert-That (-not $shell.Contains('private fun WorkersPane(') -and -not $shell.Contains('private fun LimitsPane(')) 'dead WorkersPane/LimitsPane stubs must be removed from PqControlShell.kt'

    $mainAct = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    foreach ($tok in @('onStopWorkerAfterPass = viewModel::stopWorkerAfterPass', 'onConfirmForceKillStepTwo = viewModel::confirmForceKillStepTwo', 'onClearProviderLimit = viewModel::clearProviderLimit')) {
        Assert-That ($mainAct.Contains($tok)) "MainActivity missing wiring: $tok"
    }

    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    $perms = @([regex]::Matches($manifest, 'uses-permission[^>]*android:name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    $allowedPerms = @('android.permission.INTERNET', 'android.permission.ACCESS_NETWORK_STATE', 'android.permission.REQUEST_INSTALL_PACKAGES', 'android.permission.POST_NOTIFICATIONS', 'android.permission.RECORD_AUDIO')
    foreach ($p in $perms) {
        Assert-That ($p -in $allowedPerms) "unexpected permission in AndroidManifest.xml: $p"
    }
    Assert-That ($perms.Count -le 5) "AndroidManifest.xml must keep non-eager <= 5 permissions, got $($perms.Count)"
}

Run-Case '7. JVM unit test suites cover feed, thresholds, Force Kill, countdown, and Clear Limit' {
    $expectedTests = @{
        'LiveWorkersFeedAndSteeringTest.kt' = @(
            'appendsLiveWorkerDeltaStepsAndPreservesScrollPinningOnManualScrollback',
            'evaluatesAmberStallAndRedErrorBadgeThresholdsAndCalmEmptyReasons',
            'enforcesDoubleConfirmedForceKillGuardHighRiskGrantAndOfflineDisable'
        )
        'ProviderLimitsAndClearFlowTest.kt' = @(
            'projectsProviderPoolsWithLiveTickingResetCountdownAndOrdering',
            'dispatchesClearLimitCommandUpdatesCacheAndBlocksOfflineOrMissingGrant'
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

Run-Case '8. sandbox-bridge SandboxHighRiskHooks publishes Force Kill deltas in pure C# (no Runspace callbacks)' {
    $sbPath = Join-Path $androidRoot 'sandbox-bridge.ps1'
    Assert-That (Test-Path -LiteralPath $sbPath -PathType Leaf) 'missing sandbox-bridge.ps1'
    $sbText = Get-Content -LiteralPath $sbPath -Raw
    Assert-That (-not [regex]::IsMatch($sbText, '\[Action(?:<|\[)')) 'sandbox-bridge.ps1 must not pass PowerShell [Action] scriptblock delegates into SandboxHighRiskHooks'
    Assert-That ($sbText.Contains('IPortfolioDataService? dataService = null')) 'SandboxHighRiskHooks must accept IPortfolioDataService directly'
    Assert-That ($sbText.Contains('RemoteBridgeRuntime? runtime = null')) 'SandboxHighRiskHooks must accept RemoteBridgeRuntime directly'
    Assert-That ($sbText.Contains('_runtime.StreamHub.Publish(RemoteStreamTopics.Workers, "workers.delta", deltaJson)')) 'ForceKillWorkerAsync must publish workers.delta in pure C#'
}

$clock.Stop()
Write-Host ("pqshell-android-workers-limits: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
