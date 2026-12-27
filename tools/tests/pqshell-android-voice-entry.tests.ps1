#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural, safety, and conformance gate for Android voice home widget, app shortcut,
    Quick Settings tile, instant-send undo window, and delivery confirmation (CANONR-1016).
.DESCRIPTION
    Verifies file layout, no *token*/*secret* names, API 24 NewApi guards (TileService API 34+,
    subtitle API 29+, NotificationChannel API 26+), house style, zero hardcoded hex colors in
    ui/voice/, AndroidManifest widget/shortcut/tile registration and permission invariance (with
    negative fixture), undo-window state machine and clip cleanup (with negative fixture), delivery
    confirmation chip/sheet/notification channel, ViewModel/Shell/MainActivity/strings wiring, and
    JVM unit test coverage. Runs in-process with zero Gradle execution.
    Cases:
      1  file layout, no *token*/*secret* names, API 24 NewApi guards, house style, zero hex colors
      2  AndroidManifest.xml widget/shortcut/tile registrations, permission invariance, negative fixture
      3  widget/shortcut/tile XML resources and runtime API guards (+ negative fixture)
      4  undo-window state machine, clip delete on Undo, review preservation on Edit (+ negative fixture)
      5  delivery confirmation copy, dedicated channel, chip, status sheet, tap target contract
      6  AppPreferencesStore, ViewModel, Shell, MainActivity (1 notif launch), strings.xml wiring
      7  VoiceEntryPointsAndUndoWindowTest.kt covers all 6 required JVM unit tests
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
$resRoot = Join-Path $mainRoot 'res'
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

function Test-VoiceEntryManifest([string]$ManifestXml) {
    $problems = [Collections.Generic.List[string]]::new()
    $allowed = @(
        'android.permission.INTERNET',
        'android.permission.ACCESS_NETWORK_STATE',
        'android.permission.REQUEST_INSTALL_PACKAGES',
        'android.permission.POST_NOTIFICATIONS',
        'android.permission.RECORD_AUDIO'
    )
    $perms = @([regex]::Matches($ManifestXml, 'uses-permission[^>]*android:name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    foreach ($p in $perms) {
        if ($allowed -notcontains $p) { $problems.Add("disallowed permission: $p") }
    }
    if (-not $ManifestXml.Contains('android.app.shortcuts') -or -not $ManifestXml.Contains('@xml/shortcuts')) {
        $problems.Add('MainActivity missing android.app.shortcuts meta-data')
    }
    if (-not $ManifestXml.Contains('.voice.VoiceTaskWidgetProvider') -or -not $ManifestXml.Contains('APPWIDGET_UPDATE')) {
        $problems.Add('manifest missing VoiceTaskWidgetProvider APPWIDGET_UPDATE receiver')
    }
    if (-not $ManifestXml.Contains('.voice.VoiceTaskTileService') -or
        -not $ManifestXml.Contains('BIND_QUICK_SETTINGS_TILE') -or
        -not $ManifestXml.Contains('android.service.quicksettings.action.QS_TILE')) {
        $problems.Add('manifest missing VoiceTaskTileService with BIND_QUICK_SETTINGS_TILE')
    }
    if ($ManifestXml -notmatch 'android:usesCleartextTraffic="false"') { $problems.Add('usesCleartextTraffic must be false') }
    if ($ManifestXml -notmatch 'android:allowBackup="false"') { $problems.Add('allowBackup must be false') }
    return @($problems)
}

function Test-TileApi34Guard([string]$TileText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $TileText.Contains('Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE')) {
        $problems.Add('TileService missing API 34 UPSIDE_DOWN_CAKE guard')
    }
    if (-not $TileText.Contains('Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q')) {
        $problems.Add('TileService missing API 29 Q guard for qsTile.subtitle')
    }
    if (-not $TileText.Contains('PendingIntent.FLAG_IMMUTABLE')) {
        $problems.Add('TileService missing PendingIntent.FLAG_IMMUTABLE')
    }
    if (-not $TileText.Contains('unlockAndRun')) {
        $problems.Add('TileService should call unlockAndRun when locked')
    }
    return @($problems)
}

function Test-UndoStateMachine([string]$ModelsText, [string]$ControllerText) {
    $problems = [Collections.Generic.List[string]]::new()
    foreach ($tok in @('DEFAULT_SECONDS = 5', 'CountingDown', 'CancelledByUndo', 'PausedForEdit', 'ReadyToSend', 'fun start(', 'fun tick(', 'fun undo(', 'fun edit(', 'fun sendNow(')) {
        if (-not $ModelsText.Contains($tok)) { $problems.Add("VoiceQuickEntryModels missing $tok") }
    }
    if (-not $ControllerText.Contains('fun undoPendingSend()') -or -not $ControllerText.Contains('File(clip.filePath).delete()')) {
        $problems.Add('undoPendingSend must delete temporary clip file')
    }
    if (-not $ControllerText.Contains('fun pauseUndoForEdit()') -or -not $ControllerText.Contains('VoiceRecorderPhase.REVIEW')) {
        $problems.Add('pauseUndoForEdit must transition to REVIEW preserving clip')
    }
    if (-not $ControllerText.Contains('fun triggerSendNowFromUndo()')) {
        $problems.Add('missing triggerSendNowFromUndo')
    }
    return @($problems)
}

Run-Case '1. file layout, no *token*/*secret* names, API 24 NewApi guards, house style, zero hex colors' {
    $required = @(
        'domain\voice\VoiceQuickEntryModels.kt',
        'voice\VoiceTaskWidgetProvider.kt',
        'voice\VoiceShortcutManager.kt',
        'voice\VoiceTaskTileService.kt',
        'voice\VoiceDeliveryNotificationPoster.kt',
        'ui\voice\VoiceDeliveryConfirmationChip.kt'
    )
    foreach ($rel in $required) {
        Assert-That (Test-Path -LiteralPath (Join-Path $srcRoot $rel) -PathType Leaf) "missing source file: $rel"
    }
    foreach ($res in @(
        'drawable\ic_voice_mic.xml',
        'drawable\widget_voice_bg.xml',
        'layout\widget_voice_task.xml',
        'xml\voice_task_widget_info.xml',
        'xml\shortcuts.xml'
    )) {
        Assert-That (Test-Path -LiteralPath (Join-Path $resRoot $res) -PathType Leaf) "missing resource: $res"
    }

    $checkedKt = @(
        Get-Item -LiteralPath (Join-Path $srcRoot 'domain\voice\VoiceQuickEntryModels.kt')
        Get-Item -LiteralPath (Join-Path $srcRoot 'domain\voice\VoiceCaptureModels.kt')
        Get-Item -LiteralPath (Join-Path $srcRoot 'domain\voice\VoiceCaptureController.kt')
        Get-ChildItem -LiteralPath (Join-Path $srcRoot 'voice') -Filter '*.kt'
        Get-Item -LiteralPath (Join-Path $srcRoot 'ui\voice\VoiceDeliveryConfirmationChip.kt')
        Get-Item -LiteralPath (Join-Path $srcRoot 'ui\voice\VoiceCaptureSheet.kt')
        Get-Item -LiteralPath (Join-Path $testRoot 'VoiceEntryPointsAndUndoWindowTest.kt')
    )
    foreach ($f in $checkedKt) {
        Assert-That ($f.Name -notmatch 'token|secret') "forbidden filename: $($f.Name)"
        $txt = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not $txt.Contains('java.util.Base64')) "$($f.Name) uses java.util.Base64"
        Assert-That (-not $txt.Contains('java.nio.file')) "$($f.Name) uses java.nio.file"
        Assert-That (-not $txt.Contains('TODO(')) "$($f.Name) contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$($f.Name) uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$($f.Name) contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$($f.Name) contains em/en-dash"
    }
    foreach ($uiFile in @('VoiceDeliveryConfirmationChip.kt', 'VoiceCaptureSheet.kt')) {
        $uiTxt = Get-Content -LiteralPath (Join-Path $srcRoot "ui\voice\$uiFile") -Raw
        Assert-That ($uiTxt -notmatch 'Color\(0x[0-9A-Fa-f]{6,8}\)') "$uiFile must use LocalPqPalette, not hardcoded hex colors"
    }
    $stringsXml = Get-Content -LiteralPath (Join-Path $resRoot 'values-ru\strings.xml') -Raw
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'
}

Run-Case '2. AndroidManifest.xml widget/shortcut/tile registrations, permission invariance, negative fixture' {
    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    $issues = @(Test-VoiceEntryManifest $manifest)
    Assert-That ($issues.Count -eq 0) ("manifest violations: " + ($issues -join '; '))

    $bad = $manifest.Replace('BIND_QUICK_SETTINGS_TILE', 'INTERNET').Replace(
        'INTERNET" />', 'INTERNET" /><uses-permission android:name="android.permission.CAMERA" />'
    )
    $badIssues = @(Test-VoiceEntryManifest $bad)
    Assert-That ($badIssues.Count -ge 2) "negative manifest fixture must catch flaws, got: $($badIssues -join '; ')"
}

Run-Case '3. widget/shortcut/tile XML resources and runtime API guards (+ negative fixture)' {
    $shortcutsXml = Get-Content -LiteralPath (Join-Path $resRoot 'xml\shortcuts.xml') -Raw
    foreach ($tok in @('dictate_task', 'com.sza.pqcontrol.action.QUICK_VOICE_CAPTURE', 'pq_voice_entry_source', 'shortcut', 'pq_voice_auto_start', 'pq_voice_instant_send')) {
        Assert-That ($shortcutsXml.Contains($tok)) "shortcuts.xml missing $tok"
    }
    $widgetInfo = Get-Content -LiteralPath (Join-Path $resRoot 'xml\voice_task_widget_info.xml') -Raw
    Assert-That ($widgetInfo.Contains('widget_voice_task') -and $widgetInfo.Contains('home_screen')) 'voice_task_widget_info.xml incomplete'

    $widgetKt = Get-Content -LiteralPath (Join-Path $srcRoot 'voice\VoiceTaskWidgetProvider.kt') -Raw
    Assert-That ($widgetKt.Contains('AppWidgetProvider') -and $widgetKt.Contains('PendingIntent.FLAG_IMMUTABLE') -and $widgetKt.Contains('VoiceEntrySource.WIDGET')) 'VoiceTaskWidgetProvider incomplete'

    $shortcutKt = Get-Content -LiteralPath (Join-Path $srcRoot 'voice\VoiceShortcutManager.kt') -Raw
    Assert-That ($shortcutKt.Contains('ShortcutManagerCompat.pushDynamicShortcut') -and $shortcutKt.Contains('VoiceEntrySource.SHORTCUT')) 'VoiceShortcutManager incomplete'

    $tileKt = Get-Content -LiteralPath (Join-Path $srcRoot 'voice\VoiceTaskTileService.kt') -Raw
    $tileIssues = @(Test-TileApi34Guard $tileKt)
    Assert-That ($tileIssues.Count -eq 0) ("TileService guard violations: " + ($tileIssues -join '; '))

    $badTile = $tileKt.Replace('Build.VERSION_CODES.UPSIDE_DOWN_CAKE', 'Build.VERSION_CODES.N').Replace('FLAG_IMMUTABLE', 'FLAG_MUTABLE')
    $badTileIssues = @(Test-TileApi34Guard $badTile)
    Assert-That ($badTileIssues.Count -ge 2) "negative TileService fixture must catch flaws, got: $($badTileIssues -join '; ')"
}

Run-Case '4. undo-window state machine, clip delete on Undo, review preservation on Edit (+ negative fixture)' {
    $quickModels = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $srcRoot 'domain\voice\VoiceQuickEntryModels.kt') -Raw)
    $controller = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\voice\VoiceCaptureController.kt') -Raw
    $issues = @(Test-UndoStateMachine $quickModels $controller)
    Assert-That ($issues.Count -eq 0) ("undo state machine violations: " + ($issues -join '; '))

    $badModels = $quickModels.Replace('fun undo(', 'fun drop(')
    $badIssues = @(Test-UndoStateMachine $badModels $controller)
    Assert-That ($badIssues.Count -ge 1) 'negative undo fixture must catch missing undo()'
}

Run-Case '5. delivery confirmation copy, dedicated channel, chip, status sheet, tap target contract' {
    $quickModels = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $srcRoot 'domain\voice\VoiceQuickEntryModels.kt') -Raw)
    foreach ($tok in @('Создан тикет %1$s', 'В офлайн-очереди - доставится автоматически', 'OpenTicket', 'OpenDeliveryStatusList', 'ACTION_OPEN_VOICE_DELIVERY')) {
        Assert-That ($quickModels.Contains($tok)) "VoiceQuickEntryModels missing $tok"
    }
    $poster = Get-Content -LiteralPath (Join-Path $srcRoot 'voice\VoiceDeliveryNotificationPoster.kt') -Raw
    foreach ($tok in @('CHANNEL_ID = "pq_voice_delivery"', 'Build.VERSION_CODES.O', 'hasPostNotificationsPermission', 'PendingIntent.FLAG_IMMUTABLE')) {
        Assert-That ($poster.Contains($tok)) "VoiceDeliveryNotificationPoster missing $tok"
    }
    $chip = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\voice\VoiceDeliveryConfirmationChip.kt') -Raw
    Assert-That ($chip.Contains('fun VoiceDeliveryConfirmationChip(') -and $chip.Contains('fun VoiceDeliveryStatusSheet(')) 'VoiceDeliveryConfirmationChip.kt missing composables'
}

Run-Case '6. AppPreferencesStore, ViewModel, Shell, MainActivity (1 notif launch), strings.xml wiring' {
    $prefs = Get-Content -LiteralPath (Join-Path $srcRoot 'data\prefs\AppPreferencesStore.kt') -Raw
    Assert-That ($prefs.Contains('voiceUndoWindowSeconds') -and $prefs.Contains('suspend fun setVoiceUndoWindowSeconds(seconds: Int) {}')) 'AppPreferencesStore missing backward-compatible undo preference'

    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    foreach ($tok in @('fun setVoiceUndoWindowSeconds(', 'fun handleVoiceEntryIntentExtras(', 'fun handleVoiceDeliveryIntentExtras(', 'fun tickVoiceUndoWindow(', 'fun undoPendingVoiceSend(', 'fun editPendingVoiceSend(', 'fun sendVoiceNowFromUndo(', 'fun onTapVoiceDeliveryConfirmation(')) {
        Assert-That ($vm.Contains($tok)) "PqControlViewModel missing $tok"
    }
    $shell = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    foreach ($tok in @('VoiceDeliveryConfirmationChip(', 'VoiceDeliveryStatusSheet(', 'settings_quick_voice_title', 'onTickUndoWindow', 'onUndoPendingSend', 'onEditPendingSend', 'onSendNowFromUndo')) {
        Assert-That ($shell.Contains($tok)) "PqControlShell missing $tok"
    }
    $activity = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    foreach ($tok in @('VoiceDeliveryNotificationPoster.ensureChannelCreated', 'VoiceShortcutManager.publishDynamicShortcut', 'VoiceTaskWidgetProvider.updateAllWidgets', 'ACTION_QUICK_VOICE_CAPTURE', 'ACTION_OPEN_VOICE_DELIVERY')) {
        Assert-That ($activity.Contains($tok)) "MainActivity missing $tok"
    }
    $launchHits = @([regex]::Matches($activity, 'notificationPermissionLauncher\.launch\('))
    Assert-That ($launchHits.Count -eq 1) "MainActivity must keep exactly 1 notificationPermissionLauncher.launch site, found $($launchHits.Count)"

    $stringsXml = Get-Content -LiteralPath (Join-Path $resRoot 'values-ru\strings.xml') -Raw
    foreach ($s in @('widget_voice_task_title', 'shortcut_dictate_task_short', 'tile_voice_task_label', 'voice_undo_countdown_title', 'voice_undo_action', 'voice_edit_action', 'voice_send_now_action', 'settings_quick_voice_title')) {
        Assert-That ($stringsXml.Contains("name=`"$s`"")) "strings.xml missing $s"
    }
}

Run-Case '7. VoiceEntryPointsAndUndoWindowTest.kt covers all 6 required JVM unit tests' {
    $t = Get-Content -LiteralPath (Join-Path $testRoot 'VoiceEntryPointsAndUndoWindowTest.kt') -Raw
    foreach ($m in @(
        'undoWindowCountsDownToAutoSendAndRespectsConfigurableDuration',
        'undoCancelsPendingSendDeletesClipAndPreventsTicketCreation',
        'editPausesUndoCountdownPreservesAudioAndSwitchesToReview',
        'sendNowCommitsImmediatelyWithoutWaitingForCountdown',
        'widgetShortcutAndTileIntentsRouteToInstantAutoStartCapture',
        'deliveryConfirmationPresentsOnlineTicketAndOfflineQueueWithTapTargets'
    )) {
        Assert-That ($t.Contains("fun $m(")) "VoiceEntryPointsAndUndoWindowTest missing $m"
    }
}

$clock.Stop()
Write-Host ("pqshell-android-voice-entry: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
