#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural and parity gate for PQ Control Android smart notifications, quiet hours,
    alert deduplication, JIT POST_NOTIFICATIONS permission, and WorkManager adaptive sync (CANONR-1030).
.DESCRIPTION
    Verifies file layout, no *token*/*secret* names, API 24 NewApi guards, house style, zero hardcoded
    hex colors in ui/notifications/, all 7 dedicated notification channels & deep-link seams,
    quiet hours & deduplication store, JIT POST_NOTIFICATIONS with negative fixture, battery-friendly
    WorkManager constraints with zero wakelocks and negative fixture, UI/ViewModel/MainActivity/strings
    wiring, and JVM unit test coverage. Runs in-process with zero Gradle execution.
    Cases:
      1  file layout, WorkManager Gradle pin, drawable, house style, API 24 guard, zero hex colors
      2  all 7 notification channels, deep-link routing contract, and CANONR-0945/0946/1029 seams
      3  quiet hours midnight wrap-around and atomic deduplication store
      4  JIT POST_NOTIFICATIONS manifest/policy/activity guards with negative fixture
      5  battery-friendly WorkManager constraints, adaptive backoff, zero wakelocks, and negative fixture
      6  AppPreferencesStore, Settings UI, ViewModel, Shell, MainActivity, and strings.xml wiring
      7  JVM unit test suites cover classifiers, routing, quiet hours, dedup, permission, and backoff
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$androidRoot = Join-Path $repoRoot 'tools\harness\portfolio\android'
$appRoot = Join-Path $androidRoot 'app'
$mainRoot = Join-Path $appRoot 'src\main'
$srcRoot = Join-Path $mainRoot 'java\com\sza\pqcontrol'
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

function Test-NotificationPermissionGuards([string]$ManifestXml, [string]$PolicyText, [string]$ActivityText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $ManifestXml.Contains('android.permission.POST_NOTIFICATIONS')) {
        $problems.Add('manifest missing POST_NOTIFICATIONS')
    }
    $perms = @([regex]::Matches($ManifestXml, 'uses-permission[^>]*android:name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    $allowed = @('android.permission.INTERNET', 'android.permission.ACCESS_NETWORK_STATE', 'android.permission.REQUEST_INSTALL_PACKAGES', 'android.permission.POST_NOTIFICATIONS', 'android.permission.RECORD_AUDIO')
    foreach ($p in $perms) {
        if ($allowed -notcontains $p) { $problems.Add("disallowed permission: $p") }
    }
    if (-not $PolicyText.Contains('POST_NOTIFICATIONS_MIN_SDK = 33')) {
        $problems.Add('policy missing API 33 gate')
    }
    if (-not $PolicyText.Contains('NotificationPermissionTrigger.APP_LAUNCH -> NotificationPermissionDecision.DoNotRequestAtLaunch')) {
        $problems.Add('policy must refuse prompting at app launch')
    }
    $onCreateMatch = [regex]::Match($ActivityText, '(?s)override fun onCreate\(.*?setContent\s*\{')
    if ($onCreateMatch.Success -and $onCreateMatch.Value.Contains('notificationPermissionLauncher.launch(')) {
        $problems.Add('notificationPermissionLauncher must never launch inside onCreate')
    }
    $launchHits = @([regex]::Matches($ActivityText, 'notificationPermissionLauncher\.launch\('))
    if ($launchHits.Count -ne 1) {
        $problems.Add("expected exactly 1 JIT notificationPermissionLauncher.launch site, found $($launchHits.Count)")
    }
    if (-not $ActivityText.Contains('Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU')) {
        $problems.Add('MainActivity must guard POST_NOTIFICATIONS behind API 33 TIRAMISU check')
    }
    return @($problems)
}

function Test-WorkManagerBatterySafety([string]$ManifestXml, [string]$SchedulerText, [string]$WorkerText, [string]$PolicyText) {
    $problems = [Collections.Generic.List[string]]::new()
    if ($ManifestXml.Contains('WAKE_LOCK') -or $ManifestXml.Contains('REQUEST_IGNORE_BATTERY_OPTIMIZATIONS')) {
        $problems.Add('manifest must not declare WAKE_LOCK or REQUEST_IGNORE_BATTERY_OPTIMIZATIONS')
    }
    if ($WorkerText.Contains('WakeLock') -or $WorkerText.Contains('newWakeLock')) {
        $problems.Add('worker must never acquire manual WakeLocks')
    }
    if (-not $SchedulerText.Contains('NetworkType.CONNECTED')) {
        $problems.Add('scheduler must require NetworkType.CONNECTED')
    }
    if (-not $SchedulerText.Contains('BackoffPolicy.EXPONENTIAL')) {
        $problems.Add('scheduler must use BackoffPolicy.EXPONENTIAL')
    }
    if (-not $SchedulerText.Contains('PeriodicWorkRequestBuilder')) {
        $problems.Add('scheduler must use PeriodicWorkRequestBuilder')
    }
    if (-not $PolicyText.Contains('MIN_PERIODIC_INTERVAL_MINUTES = 15L')) {
        $problems.Add('policy must enforce 15-minute minimum periodic interval')
    }
    if (-not $PolicyText.Contains('usesWakeLock = false')) {
        $problems.Add('policy work spec must declare usesWakeLock = false')
    }
    return @($problems)
}

Run-Case '1. file layout, WorkManager Gradle pin, drawable, house style, API 24 guard, zero hex colors' {
    $required = @(
        'domain\notifications\NotificationModels.kt',
        'domain\notifications\NotificationRouting.kt',
        'domain\notifications\QuietHoursEvaluator.kt',
        'domain\notifications\AlertDeduplicationStore.kt',
        'domain\notifications\AlertClassifier.kt',
        'domain\notifications\NotificationPermissionPolicy.kt',
        'domain\notifications\SmartNotificationDispatcher.kt',
        'domain\notifications\BackgroundSyncPolicy.kt',
        'domain\notifications\BackgroundDeltaSyncRunner.kt',
        'data\notifications\AndroidNotificationPoster.kt',
        'data\notifications\BatteryOptimizationNavigator.kt',
        'data\notifications\BackgroundSyncScheduler.kt',
        'data\notifications\PortfolioDeltaSyncWorker.kt',
        'ui\notifications\NotificationSettingsSection.kt'
    )
    foreach ($rel in $required) {
        Assert-That (Test-Path -LiteralPath (Join-Path $srcRoot $rel) -PathType Leaf) "missing source file: $rel"
    }
    Assert-That (Test-Path -LiteralPath (Join-Path $mainRoot 'res\drawable\ic_notification_pq.xml') -PathType Leaf) 'missing ic_notification_pq.xml'

    $toml = Get-Content -LiteralPath (Join-Path $androidRoot 'gradle\libs.versions.toml') -Raw
    Assert-That ($toml.Contains('androidx-work = "2.10.1"') -and $toml.Contains('work-runtime-ktx')) 'libs.versions.toml missing cached WorkManager 2.10.1 pin'
    $gradle = Get-Content -LiteralPath (Join-Path $appRoot 'build.gradle.kts') -Raw
    Assert-That ($gradle.Contains('libs.androidx.work.runtime.ktx')) 'app/build.gradle.kts missing work-runtime-ktx dependency'

    $badFiles = @(Get-ChildItem -LiteralPath $androidRoot -Recurse -File | Where-Object { $_.Name -match 'token|secret' })
    Assert-That ($badFiles.Count -eq 0) ("filename matches *token*/*secret*: " + (($badFiles | ForEach-Object { $_.Name }) -join ', '))

    $allMainKt = @(Get-ChildItem -LiteralPath $srcRoot -Recurse -Filter '*.kt')
    foreach ($f in $allMainKt) {
        $txt = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not ($txt -match '(?m)^\s*import\s+java\.util\.Base64\b' -or $txt.Contains('java.util.Base64.'))) "$($f.Name) uses java.util.Base64"
        Assert-That (-not ($txt -match '(?m)^\s*import\s+java\.nio\.file\b' -or $txt.Contains('java.nio.file.'))) "$($f.Name) uses java.nio.file"
        Assert-That (-not $txt.Contains('TODO(')) "$($f.Name) contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$($f.Name) uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$($f.Name) contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$($f.Name) contains em/en-dash"
    }

    $uiText = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\notifications\NotificationSettingsSection.kt') -Raw
    Assert-That ($uiText -notmatch 'Color\(0x[0-9A-Fa-f]{6,8}\)') 'NotificationSettingsSection.kt must use LocalPqPalette, not hardcoded hex colors'

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'
}

Run-Case '2. all 7 notification channels, deep-link routing contract, and sibling seams' {
    $models = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\notifications\NotificationModels.kt') -Raw
    foreach ($ch in @('RED_NIGHTLY', 'STALLED_WORKERS', 'PROVIDER_LIMITS', 'STORE_CRASH_ALERTS', 'BUILD_READY', 'SESSION_WAITING_REPLY', 'OWNER_QUESTIONS_APPROVALS')) {
        Assert-That ($models.Contains($ch)) "NotificationModels.kt missing channel: $ch"
    }
    foreach ($dl in @('InstallBuildSheet', 'RemoteSessionWaiting', 'OwnerTriageInbox', 'NightlyHealth', 'LiveWorkers', 'ProviderLimits', 'StoreCrashReport')) {
        Assert-That ($models.Contains("data class $dl")) "NotificationModels.kt missing deep link: $dl"
    }

    $routing = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\notifications\NotificationRouting.kt') -Raw
    Assert-That ($routing.Contains('ACTION_OPEN_ALERT') -and $routing.Contains('toExtrasMap') -and $routing.Contains('parseDeepLink')) 'NotificationRouting.kt missing routing helpers'

    $classifier = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\notifications\AlertClassifier.kt') -Raw
    foreach ($fn in @('classifyRedNightly', 'classifyStalledWorkers', 'classifyProviderLimits', 'classifyStoreCrashAlerts', 'classifyBuildReady', 'classifySessionWaitingReply', 'classifyOwnerQuestionsAndApprovals')) {
        Assert-That ($classifier.Contains("fun $fn(")) "AlertClassifier.kt missing classifier: $fn"
    }
}

Run-Case '3. quiet hours midnight wrap-around and atomic deduplication store' {
    $quiet = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\notifications\QuietHoursEvaluator.kt') -Raw
    Assert-That ($quiet.Contains('normalized >= start || normalized < end')) 'QuietHoursEvaluator missing midnight wrap-around check'

    $dedup = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\notifications\AlertDeduplicationStore.kt') -Raw
    Assert-That ($dedup.Contains('AtomicJsonFileSupport.writeUtf8Atomic') -and $dedup.Contains('AtomicFileAlertDeduplicationStore')) 'AlertDeduplicationStore missing atomic persistence'

    $dispatcher = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\notifications\SmartNotificationDispatcher.kt') -Raw
    Assert-That ($dispatcher.Contains('if (poster.post(candidate))') -and $dispatcher.Contains('dedupStore.recordDispatched')) 'SmartNotificationDispatcher must record dedup only after posting'
}

Run-Case '4. JIT POST_NOTIFICATIONS manifest/policy/activity guards with negative fixture' {
    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    $policy = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\notifications\NotificationPermissionPolicy.kt') -Raw
    $activity = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    $poster = Get-Content -LiteralPath (Join-Path $srcRoot 'data\notifications\AndroidNotificationPoster.kt') -Raw

    Assert-That ($poster.Contains('Build.VERSION.SDK_INT < Build.VERSION_CODES.O')) 'AndroidNotificationPoster must guard NotificationChannel for API 26+'
    Assert-That ($poster.Contains('Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU')) 'AndroidNotificationPoster must guard POST_NOTIFICATIONS check for API 33+'
    Assert-That ($manifest.Contains('android:launchMode="singleTop"')) 'MainActivity must declare singleTop for notification tap routing'

    $issues = @(Test-NotificationPermissionGuards $manifest $policy $activity)
    Assert-That ($issues.Count -eq 0) ("permission guard violations: " + ($issues -join '; '))

    $badManifest = $manifest.Replace('POST_NOTIFICATIONS" />', 'POST_NOTIFICATIONS" /><uses-permission android:name="android.permission.CAMERA" />')
    $badPolicy = $policy.Replace('DoNotRequestAtLaunch', 'RequestRuntimePermission(PERMISSION_POST_NOTIFICATIONS)')
    $badIssues = @(Test-NotificationPermissionGuards $badManifest $badPolicy $activity)
    Assert-That ($badIssues.Count -ge 2) "negative permission fixture must catch injected flaws, got: $($badIssues -join '; ')"
}

Run-Case '5. battery-friendly WorkManager constraints, adaptive backoff, zero wakelocks, and negative fixture' {
    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    $scheduler = Get-Content -LiteralPath (Join-Path $srcRoot 'data\notifications\BackgroundSyncScheduler.kt') -Raw
    $worker = Get-Content -LiteralPath (Join-Path $srcRoot 'data\notifications\PortfolioDeltaSyncWorker.kt') -Raw
    $policy = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\notifications\BackgroundSyncPolicy.kt') -Raw
    $battery = Get-Content -LiteralPath (Join-Path $srcRoot 'data\notifications\BatteryOptimizationNavigator.kt') -Raw

    Assert-That ($battery.Contains('ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS')) 'BatteryOptimizationNavigator missing battery settings intent'

    $issues = @(Test-WorkManagerBatterySafety $manifest $scheduler $worker $policy)
    Assert-That ($issues.Count -eq 0) ("WorkManager battery violations: " + ($issues -join '; '))

    $badManifest = $manifest.Replace('INTERNET" />', 'INTERNET" /><uses-permission android:name="android.permission.WAKE_LOCK" />')
    $badScheduler = $scheduler.Replace('NetworkType.CONNECTED', 'NetworkType.NOT_REQUIRED')
    $badWorker = "$worker`n// PowerManager.newWakeLock"
    $badIssues = @(Test-WorkManagerBatterySafety $badManifest $badScheduler $badWorker $policy)
    Assert-That ($badIssues.Count -ge 3) "negative WorkManager fixture must catch injected flaws, got: $($badIssues -join '; ')"
}

Run-Case '6. AppPreferencesStore, Settings UI, ViewModel, Shell, MainActivity, and strings wiring' {
    $prefs = Get-Content -LiteralPath (Join-Path $srcRoot 'data\prefs\AppPreferencesStore.kt') -Raw
    Assert-That ($prefs.Contains('notificationSettings') -and $prefs.Contains('setNotificationSettings')) 'AppPreferencesStore missing notificationSettings'

    $shell = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    foreach ($tok in @('NotificationSettingsSection(', 'notificationSettings:', 'onSetAlertsEnabled', 'onSetAlertChannelEnabled', 'onUpdateQuietHours', 'onSetBackgroundSyncEnabled', 'onOpenBatterySettings')) {
        Assert-That ($shell.Contains($tok)) "PqControlShell.kt missing: $tok"
    }

    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    foreach ($tok in @('combinedBuildReadyListener', 'notificationPermissionRequests', 'handleAlertDeepLink', 'openBuildDeliverSheet(deepLink.projectKey)', 'seams.remoteSessions', 'seams.triage', 'setAlertsEnabled', 'setAlertChannelEnabled', 'updateQuietHours', 'setBackgroundSyncEnabled')) {
        Assert-That ($vm.Contains($tok)) "PqControlViewModel.kt missing: $tok"
    }

    $activity = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    foreach ($tok in @('ensureChannelsCreated', 'BackgroundSyncScheduler.syncSchedule', 'BatteryOptimizationNavigator', 'override fun onNewIntent', 'ACTION_OPEN_ALERT')) {
        Assert-That ($activity.Contains($tok)) "MainActivity.kt missing: $tok"
    }
    Assert-That ($activity -match 'latestIntent\s+by\s+mutableStateOf') 'MainActivity.kt must back latestIntent with Compose mutableStateOf'

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    foreach ($key in @('notif_section_title', 'notif_channel_build_ready', 'notif_quiet_hours_title', 'notif_sync_title', 'notif_action_battery_settings')) {
        Assert-That ($stringsXml.Contains("name=`"$key`"")) "strings.xml missing key: $key"
    }
}

Run-Case '7. JVM unit test suites cover classifiers, routing, quiet hours, dedup, permission, and backoff' {
    $expectedTests = @{
        'SmartNotificationsClassifierAndRoutingTest.kt' = @(
            'classifiesAllSevenDedicatedAlertChannels',
            'roundTripsChannelRoutingAndDeepLinkIntentExtrasForAllRoutes',
            'evaluatesQuietHoursIncludingMidnightWrapAround',
            'deduplicationStoreSuppressesRepeatsPersistsAtomicallyAndDoesNotBurnDuringQuietHours'
        )
        'NotificationPermissionAndBackgroundSyncTest.kt' = @(
            'enforcesJustInTimePostNotificationsPermissionOnApi33Plus',
            'computesAdaptiveExponentialBackoffAndEnforcesBatteryFriendlyWorkSpec',
            'runnerBacksOffWhenPcIsOfflineAndDispatchesEnabledChannelsWhenOnline'
        )
    }
    foreach ($entry in $expectedTests.GetEnumerator()) {
        $p = Join-Path $testRoot $entry.Key
        Assert-That (Test-Path -LiteralPath $p -PathType Leaf) "missing JVM test file: $($entry.Key)"
        $txt = Get-Content -LiteralPath $p -Raw
        foreach ($fn in $entry.Value) {
            Assert-That ($txt.Contains("fun $fn(")) "$($entry.Key) missing test: $fn"
        }
    }
}

$clock.Stop()
Write-Host ("pqshell-android-notifications: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0) { exit 1 }
exit 0
