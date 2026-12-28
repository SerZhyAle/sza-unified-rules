#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural, safety, and conformance gate for Android voice capture, hints, inline dictation,
    and dual-transport offline queue (CANONR-1015).
.DESCRIPTION
    Verifies file layout, API 24 NewApi guard, house style, AndroidManifest.xml JIT RECORD_AUDIO +
    optional microphone hardware feature (with negative fixture), VoicePermissionPolicy (never at launch,
    Open App Settings guidance, non-blocking typed capture), .m4a AAC recorder/STT/UI features, smart
    routing with draftOnly release guardrail (with negative fixture), reusable inline dictation sheet,
    5-stage delivery status state machine, WorkManager zero-WAKE_LOCK flush worker, INBOX-PACKET v2
    byte-conformance against tools/tests/data/inbox-ticket-vector/, and JVM unit test coverage.
    Runs in-process with zero Gradle execution.
    Cases:
      1  voice file layout, no *token*/*secret* names, API 24 NewApi guard, house style
      2  AndroidManifest.xml RECORD_AUDIO + optional microphone feature, security flags, negative fixture
      3  runtime RECORD_AUDIO JIT policy (never at launch, Open App Settings, typed non-blocking) + negative fixture
      4  .m4a AAC capture engine, STT verbatim fallback, amplitude meter, timer, 4 languages, controls
      5  smart routing hints, draftOnly release guardrail (+ negative fixture), and reusable inline dictation wiring
      6  dual-transport delivery states, WorkManager flush, done result reader, and vector s0045-a byte conformance
      7  JVM unit test suites cover all required test methods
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
$domainVoiceDir = Join-Path $srcRoot 'domain\voice'
$dataVoiceDir = Join-Path $srcRoot 'data\voice'
$uiVoiceDir = Join-Path $srcRoot 'ui\voice'
$testRoot = Join-Path $appRoot 'src\test\java\com\sza\pqcontrol'
$vectorDir = Join-Path $repoRoot 'tools\tests\data\inbox-ticket-vector'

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

function Test-VoiceManifestGuards([string]$ManifestXml) {
    $problems = [Collections.Generic.List[string]]::new()
    $allowed = @(
        'android.permission.INTERNET',
        'android.permission.ACCESS_NETWORK_STATE',
        'android.permission.REQUEST_INSTALL_PACKAGES',
        'android.permission.POST_NOTIFICATIONS',
        'android.permission.RECORD_AUDIO'
    )
    $perms = @([regex]::Matches($ManifestXml, 'uses-permission[^>]*android:name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    if ($perms -notcontains 'android.permission.RECORD_AUDIO') {
        $problems.Add('manifest missing RECORD_AUDIO')
    }
    foreach ($p in $perms) {
        if ($allowed -notcontains $p) {
            $problems.Add("disallowed permission: $p")
        }
    }
    if ($ManifestXml -notmatch 'android\.hardware\.microphone[^>]*android:required="false"') {
        $problems.Add('manifest must declare hardware.microphone required=false')
    }
    if ($ManifestXml -notmatch 'android:usesCleartextTraffic="false"') {
        $problems.Add('usesCleartextTraffic must remain false')
    }
    if ($ManifestXml -notmatch 'android:allowBackup="false"') {
        $problems.Add('allowBackup must remain false')
    }
    return @($problems)
}

function Test-PermissionPolicyGuards([string]$PolicyText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $PolicyText.Contains('APP_LAUNCH')) {
        $problems.Add('missing APP_LAUNCH guard')
    }
    if (-not $PolicyText.Contains('DoNotRequestAtLaunch')) {
        $problems.Add('APP_LAUNCH must return DoNotRequestAtLaunch')
    }
    if (-not $PolicyText.Contains('showOpenAppSettings = true')) {
        $problems.Add('permanently denied state must offer Open App Settings')
    }
    if (-not $PolicyText.Contains('typedCaptureRemainsAvailable = true')) {
        $problems.Add('typed capture must remain available when mic is denied or missing')
    }
    return @($problems)
}

function Test-ReleaseGuardrail([string]$AnalyzerText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $AnalyzerText.Contains('draftOnly: Boolean = true')) {
        $problems.Add('VoiceRoutingHint must default draftOnly = true')
    }
    if (-not $AnalyzerText.Contains('draftOnly = true,')) {
        $problems.Add('analyze() must force draftOnly = true')
    }
    if ($AnalyzerText.Contains('draftOnly = false')) {
        $problems.Add('analyze() must never set draftOnly = false')
    }
    return @($problems)
}

Run-Case '1. voice file layout, no *token*/*secret* names, API 24 NewApi guard, house style' {
    foreach ($f in @('VoiceCaptureModels.kt', 'VoicePermissionPolicy.kt', 'VoiceRoutingHintAnalyzer.kt', 'VoiceDeliveryTracker.kt', 'VoiceCaptureController.kt')) {
        Assert-That (Test-Path -LiteralPath (Join-Path $domainVoiceDir $f) -PathType Leaf) "missing domain/voice/$f"
    }
    foreach ($f in @('AndroidM4aAudioRecorder.kt', 'AndroidSpeechRecognizerEngine.kt', 'VoicePermissionNavigator.kt', 'VoiceQueueFlushScheduler.kt', 'VoiceQueueFlushWorker.kt')) {
        Assert-That (Test-Path -LiteralPath (Join-Path $dataVoiceDir $f) -PathType Leaf) "missing data/voice/$f"
    }
    foreach ($f in @('VoiceCaptureSheet.kt', 'InlineVoiceDictationSheet.kt')) {
        Assert-That (Test-Path -LiteralPath (Join-Path $uiVoiceDir $f) -PathType Leaf) "missing ui/voice/$f"
    }

    $allVoiceFiles = @(
        Get-ChildItem -LiteralPath $domainVoiceDir -Filter '*.kt'
        Get-ChildItem -LiteralPath $dataVoiceDir -Filter '*.kt'
        Get-ChildItem -LiteralPath $uiVoiceDir -Filter '*.kt'
        Get-Item -LiteralPath (Join-Path $testRoot 'VoiceCaptureAndPermissionTest.kt')
        Get-Item -LiteralPath (Join-Path $testRoot 'VoiceRoutingHintsAndDeliveryTest.kt')
    )
    foreach ($f in $allVoiceFiles) {
        Assert-That ($f.Name -notmatch 'token|secret') "forbidden filename: $($f.Name)"
        $txt = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not $txt.Contains('java.util.Base64')) "$($f.Name) uses java.util.Base64 (violates minSdk 24)"
        Assert-That (-not $txt.Contains('TODO(')) "$($f.Name) contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$($f.Name) uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$($f.Name) contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$($f.Name) contains em/en-dash"
    }

    $recorderTxt = Get-Content -LiteralPath (Join-Path $dataVoiceDir 'AndroidM4aAudioRecorder.kt') -Raw
    Assert-That ($recorderTxt.Contains('Build.VERSION.SDK_INT >= Build.VERSION_CODES.S')) 'MediaRecorder(context) must be guarded for API 31+'
    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'
}

Run-Case '2. AndroidManifest.xml RECORD_AUDIO + optional microphone, security flags, negative fixture' {
    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    $issues = @(Test-VoiceManifestGuards $manifest)
    Assert-That ($issues.Count -eq 0) ("manifest violations: " + ($issues -join '; '))

    $bad = $manifest.Replace('android:required="false"', 'android:required="true"').Replace(
        'INTERNET" />', 'INTERNET" /><uses-permission android:name="android.permission.CAMERA" />'
    )
    $badIssues = @(Test-VoiceManifestGuards $bad)
    Assert-That ($badIssues.Count -ge 2) "negative manifest fixture must catch flaws, got: $($badIssues -join '; ')"
}

Run-Case '3. runtime RECORD_AUDIO JIT policy + negative fixture' {
    $policy = Get-Content -LiteralPath (Join-Path $domainVoiceDir 'VoicePermissionPolicy.kt') -Raw
    $issues = @(Test-PermissionPolicyGuards $policy)
    Assert-That ($issues.Count -eq 0) ("permission policy violations: " + ($issues -join '; '))

    $bad = $policy.Replace('DoNotRequestAtLaunch', 'RequestRuntimePermission(PERMISSION_RECORD_AUDIO)').Replace(
        'typedCaptureRemainsAvailable = true', 'typedCaptureRemainsAvailable = false'
    )
    $badIssues = @(Test-PermissionPolicyGuards $bad)
    Assert-That ($badIssues.Count -ge 2) "negative permission fixture must catch flaws, got: $($badIssues -join '; ')"

    $activity = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    Assert-That ($activity.Contains('viewModel.voicePermissionRequests.collect')) 'MainActivity must trigger RECORD_AUDIO via voicePermissionRequests flow'
    Assert-That ($activity.Contains('VoicePermissionNavigator.createOpenAppSettingsIntent')) 'MainActivity must wire Open App Settings intent'
}

Run-Case '4. .m4a AAC recorder, STT verbatim fallback, amplitude meter, timer, 4 languages, controls' {
    $recorder = Get-Content -LiteralPath (Join-Path $dataVoiceDir 'AndroidM4aAudioRecorder.kt') -Raw
    foreach ($tok in @('OutputFormat.MPEG_4', 'AudioEncoder.AAC', 'audio/mp4', 'fun pause()', 'fun resume()', 'maxAmplitude')) {
        Assert-That ($recorder.Contains($tok)) "AndroidM4aAudioRecorder missing $tok"
    }
    $stt = Get-Content -LiteralPath (Join-Path $dataVoiceDir 'AndroidSpeechRecognizerEngine.kt') -Raw
    foreach ($tok in @('ACTION_RECOGNIZE_SPEECH', 'EXTRA_PARTIAL_RESULTS', 'EXTRA_PREFER_OFFLINE', 'isRecognitionAvailable')) {
        Assert-That ($stt.Contains($tok)) "AndroidSpeechRecognizerEngine missing $tok"
    }
    $models = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $domainVoiceDir 'VoiceCaptureModels.kt') -Raw)
    foreach ($lang in @('AUTO(R.string.voice_language_auto "Авто"', 'RUSSIAN(R.string.voice_language_russian "Русский"', 'UKRAINIAN(R.string.voice_language_ukrainian "Украинский"', 'ENGLISH(R.string.voice_language_english "Английский"')) {
        Assert-That ($models.Contains($lang)) "VoiceLanguage missing $lang"
    }
    $sheet = Get-Content -LiteralPath (Join-Path $uiVoiceDir 'VoiceCaptureSheet.kt') -Raw
    foreach ($tok in @('VoiceAmplitudeMeterBar', 'elapsedFormatted', 'onPauseRecording', 'onResumeRecording', 'onFinishRecording', 'onCancelRecording', 'onOpenAppSettings', 'onOpenTypedCapture', 'LocalPqPalette', 'LocalPqMetrics')) {
        Assert-That ($sheet.Contains($tok)) "VoiceCaptureSheet missing $tok"
    }
    Assert-That (-not [regex]::IsMatch($sheet, 'Color\(0x[0-9A-Fa-f]{6,8}\)')) 'VoiceCaptureSheet must not hardcode hex colors'
}

Run-Case '5. smart routing hints, draftOnly release guardrail (+ negative fixture), inline dictation wiring' {
    $analyzer = Get-Content -LiteralPath (Join-Path $domainVoiceDir 'VoiceRoutingHintAnalyzer.kt') -Raw
    foreach ($tok in @('parseProjectsJson', 'mergeRegistries', 'containsWholeName', 'KIND_ALIAS', 'KIND_FOLDER', 'KIND_KEY', 'KIND_SLUG', 'KIND_OVERRIDE', 'hasReleaseOrPublishPhrase')) {
        Assert-That ($analyzer.Contains($tok)) "VoiceRoutingHintAnalyzer missing $tok"
    }
    $guardIssues = @(Test-ReleaseGuardrail $analyzer)
    Assert-That ($guardIssues.Count -eq 0) ("release guardrail violations: " + ($guardIssues -join '; '))

    $badAnalyzer = $analyzer.Replace('draftOnly = true,', 'draftOnly = false,')
    $badGuardIssues = @(Test-ReleaseGuardrail $badAnalyzer)
    Assert-That ($badGuardIssues.Count -ge 1) 'negative release guardrail fixture must catch draftOnly = false'

    $inlineSheet = Get-Content -LiteralPath (Join-Path $uiVoiceDir 'InlineVoiceDictationSheet.kt') -Raw
    Assert-That ($inlineSheet.Contains('onInsertTranscript')) 'InlineVoiceDictationSheet missing onInsertTranscript'
    Assert-That (-not $inlineSheet.Contains('OfflineCaptureQueueStore')) 'InlineVoiceDictationSheet must never touch OfflineCaptureQueueStore'
    Assert-That (-not [regex]::IsMatch($inlineSheet, 'Color\(0x[0-9A-Fa-f]{6,8}\)')) 'InlineVoiceDictationSheet must not hardcode hex colors'

    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    foreach ($tok in @('val appVoiceCaptureSeam: VoiceCaptureSeam', 'val appInlineVoiceDictationSeam: InlineVoiceDictationSeam', 'voiceDictationSeam = appInlineVoiceDictationSeam', 'fun confirmVoiceInlineInsert()', 'fun submitVoiceTask()')) {
        Assert-That ($vm.Contains($tok)) "PqControlViewModel missing $tok"
    }
    $activity = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    Assert-That ($activity.Contains('voiceCapture = viewModel.appVoiceCaptureSeam')) 'MainActivity must wire voiceCapture seam'
    Assert-That ($activity.Contains('inlineVoiceDictation = viewModel.appInlineVoiceDictationSeam')) 'MainActivity must wire inlineVoiceDictation seam'
}

Run-Case '6. dual-transport delivery, WorkManager zero WAKE_LOCK, done result reader, vector byte conformance' {
    $models = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $srcRoot 'domain\model\InboxPacketModels.kt') -Raw)
    foreach ($tok in @('RECORDED,', 'QUEUED,', 'SENT,', 'FILED,', 'RUNNING,', '"Оформлен тикет"', '"В работе"')) {
        Assert-That ($models.Contains($tok)) "InboxPacketModels.kt missing $tok"
    }
    $tracker = Get-Content -LiteralPath (Join-Path $domainVoiceDir 'VoiceDeliveryTracker.kt') -Raw
    foreach ($tok in @('object VoiceDeliveryStateMachine', 'object VoiceBridgeDeliveryMapper', 'object VoiceBridgeTicketIdParser', 'object InboxDoneResultReader', 'class VoiceDeliveryReconciler', 'class VoiceTaskDeliveryCoordinator', 'Base64Codec.encode', 'enqueueRecordedVoice', 'markQueued', 'exportPacketFolder', 'result.json', 'reason.json')) {
        Assert-That ($tracker.Contains($tok)) "VoiceDeliveryTracker.kt missing $tok"
    }
    $worker = Get-Content -LiteralPath (Join-Path $dataVoiceDir 'VoiceQueueFlushWorker.kt') -Raw
    Assert-That ($worker.Contains('CoroutineWorker') -and (-not $worker.Contains('newWakeLock'))) 'VoiceQueueFlushWorker must be CoroutineWorker with zero wake locks'
    $scheduler = Get-Content -LiteralPath (Join-Path $dataVoiceDir 'VoiceQueueFlushScheduler.kt') -Raw
    Assert-That ($scheduler.Contains('NetworkType.CONNECTED') -and $scheduler.Contains('BackoffPolicy.EXPONENTIAL')) 'VoiceQueueFlushScheduler missing CONNECTED/EXPONENTIAL constraints'

    # Verify checked-in vector integrity matches the exact hash asserted by VoiceRoutingHintsAndDeliveryTest.
    $vectorJson = Get-Content -LiteralPath (Join-Path $vectorDir 'vector.json') -Raw | ConvertFrom-Json
    $manifestPath = Join-Path $vectorDir "$($vectorJson.folder)\manifest.json"
    $actualManifestHash = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-That ($actualManifestHash -eq $vectorJson.manifestSha256) "vector manifest hash drift: expected $($vectorJson.manifestSha256), got $actualManifestHash"

    $jvmTest = Get-Content -LiteralPath (Join-Path $testRoot 'VoiceRoutingHintsAndDeliveryTest.kt') -Raw
    Assert-That ($jvmTest.Contains($vectorJson.manifestSha256)) 'VoiceRoutingHintsAndDeliveryTest must assert exact vector manifestSha256'
    $formatter = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\model\InboxPacketModels.kt') -Raw
    $expectedKeys = @('schemaVersion', 'payloadKind', 'packetId', 'createdAtEpochMs', 'senderDeviceName', 'senderDeviceId', 'targetDeviceName', 'status', 'fileNames', 'totalSizeBytes', 'ttlSeconds', 'files', 'project', 'text')
    $lastIdx = -1
    foreach ($k in $expectedKeys) {
        $m = [regex]::Match($formatter.Substring([Math]::Max(0, $lastIdx + 1)), "put\s*\(\s*`"$k`"\s*,")
        Assert-That $m.Success "InboxPacketManifestFormatter key out of order or missing: $k"
        $lastIdx = [Math]::Max(0, $lastIdx + 1) + $m.Index
    }
}

Run-Case '7. JVM unit test suites cover all required test methods' {
    $t1 = Get-Content -LiteralPath (Join-Path $testRoot 'VoiceCaptureAndPermissionTest.kt') -Raw
    foreach ($m in @(
        'recordingLifecycleSupportsPauseResumeAndCancelCleanup',
        'amplitudeNormalizerAndElapsedTimerFormatCleanly',
        'languageSelectorPassesAllFourModesAndPreservesSpokenWordingVerbatim',
        'offlineSttUnavailableFallsBackToVoiceOnlyPacketWithoutLosingRecording',
        'runtimePermissionPolicyNeverRequestsAtLaunchAndKeepsTypedEntryUsable',
        'inlineDictationInsertsVerbatimTextWithoutCreatingTicketsOrPackets'
    )) {
        Assert-That ($t1.Contains("fun $m(")) "VoiceCaptureAndPermissionTest missing $m"
    }

    $t2 = Get-Content -LiteralPath (Join-Path $testRoot 'VoiceRoutingHintsAndDeliveryTest.kt') -Raw
    foreach ($m in @(
        'smartHintRoutingParsesProjectsJsonAndExcludesCanon',
        'releaseAndPublishPhrasesNeverAutoTriggerReleases',
        'deliveryStatusStateMachineEnforcesForwardOrderAndNoRegression',
        'directTlsSubmissionExtractsTicketIdAndFallsBackWhenAttachmentUnconfirmed',
        'directTlsVoiceHintsSurviveQueuePersistenceAndReachBridgeArgs',
        'reconcilerReadsDoneResultJsonFailedReasonJsonAndPromotesRunningWorkers',
        'inboxPacketFormatterMatchesVectorS0045AByteForByte'
    )) {
        Assert-That ($t2.Contains("fun $m(")) "VoiceRoutingHintsAndDeliveryTest missing $m"
    }
}

Run-Case '8. voice pin, taskType and language hints persist in the queue item and reach direct TLS args' {
    $dataRoot = Join-Path $mainRoot 'java\com\sza\pqcontrol'
    $models = Get-Content -LiteralPath (Join-Path $dataRoot 'domain\model\InboxPacketModels.kt') -Raw
    $store = Get-Content -LiteralPath (Join-Path $dataRoot 'data\queue\OfflineCaptureQueueStore.kt') -Raw
    $tracker = Get-Content -LiteralPath (Join-Path $domainVoiceDir 'VoiceDeliveryTracker.kt') -Raw
    $bridge = Get-Content -LiteralPath (Join-Path $dataRoot 'data\bridge\BridgeConnectionManager.kt') -Raw
    $item = [regex]::Match($models, 'data class OfflineCaptureQueueItem\((?s:.*?)\n\)').Value
    foreach ($f in @('val pin: Boolean = false', 'val taskTypeWireName: String? = null', 'val languageTag: String? = null')) {
        Assert-That $item.Contains($f) "OfflineCaptureQueueItem missing field: $f"
    }
    $manifestBlock = [regex]::Match($models, 'data class InboxPacketManifest\((?s:.*?)\n\)').Value
    Assert-That (-not $manifestBlock.Contains('taskTypeWireName')) 'InboxPacketManifest must stay free of voice hint fields'
    Assert-That ($store.Contains('taskTypeWireName = taskTypeWireName')) 'queue store must persist taskTypeWireName'
    Assert-That ($store.Contains('languageTag = languageTag')) 'queue store must persist languageTag'
    Assert-That ($tracker.Contains('taskTypeWireName = taskType.wireName')) 'coordinator must forward taskType to the queue'
    Assert-That ($tracker.Contains('languageTag = language.bcp47Tag')) 'coordinator must forward language to the queue'
    Assert-That ($bridge.Contains('pin = item.pin')) 'bridge deliver must read persisted pin'
    Assert-That ($bridge.Contains('item.taskTypeWireName')) 'bridge deliver must read persisted taskType'
    Assert-That ($bridge.Contains('item.languageTag')) 'bridge deliver must read persisted language'
}

function Test-QueueRaceAndRegressionGuards([string]$StoreText, [string]$TrackerText) {
    $problems = [Collections.Generic.List[string]]::new()
    if ($StoreText -notmatch 'private val pathLocks = HashMap<String, Mutex>\(\)') {
        $problems.Add('missing shared per-path Mutex map')
    }
    if ($StoreText -notmatch 'private val mutex: Mutex = lockFor\(storeFile\)') {
        $problems.Add('AtomicFileOfflineCaptureQueueStore must acquire lockFor(storeFile)')
    }
    $reloadCalls = ([regex]::Matches($StoreText, 'reloadFromDiskLocked\(\)')).Count
    if ($reloadCalls -lt 8) {
        $problems.Add("expected reloadFromDiskLocked() definition plus >=7 call sites, found $reloadCalls")
    }
    foreach ($state in @('QUEUED', 'SENDING', 'SENT', 'FAILED')) {
        if ($StoreText -notmatch "VoiceDeliveryStateMachine\.canTransition\(item\.deliveryState, CaptureDeliveryState\.$state\)") {
            $problems.Add("missing VoiceDeliveryStateMachine.canTransition guard for $state")
        }
    }
    if ($StoreText -notmatch 'override suspend fun tryClaimForSending\(') {
        $problems.Add('missing atomic tryClaimForSending override')
    }
    if ($StoreText -notmatch 'store\.tryClaimForSending\(item\.packetId\) \?: continue') {
        $problems.Add('OfflineQueueFlusher must claim via tryClaimForSending before deliver')
    }
    if ($TrackerText -notmatch 'queueStore\.tryClaimForSending\(packetId\)') {
        $problems.Add('VoiceTaskDeliveryCoordinator must claim via tryClaimForSending')
    }
    if ($TrackerText -match 'queueStore\.markSending\(packetId\)') {
        $problems.Add('VoiceTaskDeliveryCoordinator must not use unguarded markSending')
    }
    return @($problems)
}

Run-Case '9. offline queue cross-instance lock, reload, atomic claim, and terminal state guards' {
    $dataRoot = Join-Path $mainRoot 'java\com\sza\pqcontrol'
    $storeTxt = Get-Content -LiteralPath (Join-Path $dataRoot 'data\queue\OfflineCaptureQueueStore.kt') -Raw
    $trackerTxt = Get-Content -LiteralPath (Join-Path $domainVoiceDir 'VoiceDeliveryTracker.kt') -Raw
    $issues = @(Test-QueueRaceAndRegressionGuards $storeTxt $trackerTxt)
    Assert-That ($issues.Count -eq 0) ("queue guard violations: " + ($issues -join '; '))

    $badStore = $storeTxt.Replace(
        'VoiceDeliveryStateMachine.canTransition(item.deliveryState, CaptureDeliveryState.FAILED)',
        'true'
    ).Replace(
        'store.tryClaimForSending(item.packetId) ?: continue',
        'item'
    )
    $badIssues = @(Test-QueueRaceAndRegressionGuards $badStore $trackerTxt)
    Assert-That ($badIssues.Count -ge 2) "negative queue fixture must catch removed guards, got: $($badIssues -join '; ')"

    $queueTestTxt = Get-Content -LiteralPath (Join-Path $testRoot 'OfflineCaptureQueueTest.kt') -Raw
    Assert-That ($queueTestTxt.Contains('fun concurrentFlushersAcrossSeparateInstancesSendPacketOnce(')) 'OfflineCaptureQueueTest missing concurrent flusher test'
    Assert-That ($queueTestTxt.Contains('fun terminalForwardStatesRejectRegressionFromStaleInstance(')) 'OfflineCaptureQueueTest missing terminal state regression test'
}

$clock.Stop()
Write-Host ("pqshell-android-voice: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
