package com.sza.pqcontrol

import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.core.app.ActivityCompat
import androidx.compose.material3.windowsizeclass.ExperimentalMaterial3WindowSizeClassApi
import androidx.compose.material3.windowsizeclass.WindowWidthSizeClass
import androidx.compose.material3.windowsizeclass.calculateWindowSizeClass
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.sza.pqcontrol.data.build.AndroidApkInstaller
import com.sza.pqcontrol.data.bridge.AndroidKeyStoreAesGcmCipher
import com.sza.pqcontrol.data.bridge.AndroidKeyStoreDeviceKeyProvider
import com.sza.pqcontrol.data.bridge.AndroidNetworkMonitor
import com.sza.pqcontrol.data.bridge.BridgeConnectionManager
import com.sza.pqcontrol.data.bridge.DirectTlsBridgeTransport
import com.sza.pqcontrol.data.bridge.EncryptedFileBridgeProfileStore
import com.sza.pqcontrol.data.bridge.EndpointSelector
import com.sza.pqcontrol.data.cache.AtomicFilePortfolioSnapshotCache
import com.sza.pqcontrol.data.notifications.AndroidNotificationPoster
import com.sza.pqcontrol.data.notifications.BackgroundSyncScheduler
import com.sza.pqcontrol.data.notifications.BatteryOptimizationNavigator
import com.sza.pqcontrol.data.prefs.DataStoreAppPreferencesStore
import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.data.voice.AndroidM4aAudioRecorder
import com.sza.pqcontrol.data.voice.AndroidSpeechRecognizerEngine
import com.sza.pqcontrol.data.voice.VoicePermissionNavigator
import com.sza.pqcontrol.data.voice.VoiceQueueFlushScheduler
import com.sza.pqcontrol.domain.voice.PERMISSION_RECORD_AUDIO
import com.sza.pqcontrol.domain.voice.VoiceEntryIntentContract
import com.sza.pqcontrol.voice.VoiceDeliveryNotificationPoster
import com.sza.pqcontrol.voice.VoiceShortcutManager
import com.sza.pqcontrol.voice.VoiceTaskWidgetProvider
import com.sza.pqcontrol.domain.build.ApkInstallLaunchDecision
import com.sza.pqcontrol.domain.notifications.AlertIntentContract
import com.sza.pqcontrol.domain.notifications.AtomicFileAlertDeduplicationStore
import com.sza.pqcontrol.domain.notifications.AtomicFileSyncBackoffStore
import com.sza.pqcontrol.domain.notifications.PERMISSION_POST_NOTIFICATIONS
import com.sza.pqcontrol.reader.AtomicFileTriageAndReaderCacheStore
import com.sza.pqcontrol.reader.MobileReportKind
import com.sza.pqcontrol.share.AndroidShareIntentExtractor
import com.sza.pqcontrol.share.ShareIntentConstants
import com.sza.pqcontrol.share.SharedStreamReadResult
import com.sza.pqcontrol.triage.AtomicFileOfflineDeviceTestQueueStore
import com.sza.pqcontrol.triage.TriageTabKind
import com.sza.pqcontrol.ui.PqControlViewModel
import com.sza.pqcontrol.ui.reader.AndroidMediaPlayerVoiceEngine
import com.sza.pqcontrol.ui.shell.BridgeClientSeam
import com.sza.pqcontrol.ui.shell.GuidedRunnerSeam
import com.sza.pqcontrol.ui.shell.PqControlShell
import com.sza.pqcontrol.ui.shell.PqExtensionSeams
import com.sza.pqcontrol.ui.shell.RemoteBuildSeam
import com.sza.pqcontrol.ui.shell.RemoteSessionsSeam
import com.sza.pqcontrol.ui.shell.TestLabSeam
import com.sza.pqcontrol.ui.shell.TriageSeam
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import com.sza.pqcontrol.ui.theme.PqControlTheme
import java.io.File

class MainActivity : ComponentActivity() {
    private var pendingInstallProjectKey: String? = null
    private var latestIntent by mutableStateOf<Intent?>(null)

    private val pickDeviceTestScreenshotLauncher = registerForActivityResult(
        ActivityResultContracts.PickVisualMedia(),
    ) { uri ->
        if (uri == null) return@registerForActivityResult
        val (displayName, readResult) = AndroidShareIntentExtractor.readPickedPhoto(
            uri = uri,
            contentResolver = contentResolver,
            maxRawBytes = ShareIntentConstants.MAX_SHARED_IMAGE_BYTES,
        )
        when (readResult) {
            is SharedStreamReadResult.Ok -> {
                viewModel.onDeviceTestScreenshotPicked(
                    bytes = readResult.bytes,
                    fileName = displayName,
                )
            }

            is SharedStreamReadResult.TooLarge -> {
                viewModel.onDeviceTestScreenshotError(
                    "Selected image exceeds the maximum supported size limit.",
                )
            }

            is SharedStreamReadResult.Unreadable -> {
                viewModel.onDeviceTestScreenshotError(readResult.reason)
            }
        }
    }

    private val notificationPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        val permanentlyDenied = !granted &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            !ActivityCompat.shouldShowRequestPermissionRationale(this, PERMISSION_POST_NOTIFICATIONS)
        viewModel.onNotificationPermissionResult(
            granted = granted,
            permanentlyDenied = permanentlyDenied,
        )
    }

    private val recordAudioPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        val permanentlyDenied = !granted &&
            !ActivityCompat.shouldShowRequestPermissionRationale(this, PERMISSION_RECORD_AUDIO)
        viewModel.onVoicePermissionResult(
            granted = granted,
            isPermanentlyDenied = permanentlyDenied,
        )
    }

    private val unknownSourcesLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult(),
    ) {
        val projectKey = pendingInstallProjectKey ?: return@registerForActivityResult
        pendingInstallProjectKey = null
        val granted = AndroidApkInstaller.canRequestPackageInstalls(this)
        viewModel.onUnknownSourcesPermissionResult(
            projectKey = projectKey,
            granted = granted,
            applicationId = packageName,
            sdkInt = Build.VERSION.SDK_INT,
            contentUriProvider = { file, authority ->
                AndroidApkInstaller.contentUriForApk(this, file, authority)
            },
        )
    }

    private val viewModel: PqControlViewModel by viewModels {
        val offlineCacheDir = File(filesDir, "offline_cache")
        val snapshotCache = AtomicFilePortfolioSnapshotCache(File(offlineCacheDir, "portfolio_snapshot.json"))
        val captureQueue = AtomicFileOfflineCaptureQueueStore(File(offlineCacheDir, "capture_queue.json"))
        val triageCacheStore = AtomicFileTriageAndReaderCacheStore(File(offlineCacheDir, "triage_reader_cache.json"))
        val deviceTestQueueStore = AtomicFileOfflineDeviceTestQueueStore(File(offlineCacheDir, "device_test_queue.json"))
        val prefsStore = DataStoreAppPreferencesStore(applicationContext)
        val profileStore = EncryptedFileBridgeProfileStore(
            file = File(offlineCacheDir, "bridge_profile.enc"),
            cipher = AndroidKeyStoreAesGcmCipher(),
        )
        val bridgeManager = BridgeConnectionManager(
            profileStore = profileStore,
            keyProvider = AndroidKeyStoreDeviceKeyProvider(),
            transport = DirectTlsBridgeTransport(),
            endpointSelector = EndpointSelector(),
            networkProvider = AndroidNetworkMonitor(applicationContext),
            snapshotCache = snapshotCache,
            captureQueue = captureQueue,
        )
        val deviceName = Build.MODEL?.takeIf { it.isNotBlank() } ?: "Android"
        val alertDedupStore = AtomicFileAlertDeduplicationStore(File(offlineCacheDir, "alert_dedup.json"))
        val syncBackoffStore = AtomicFileSyncBackoffStore(File(offlineCacheDir, "sync_backoff.json"))
        val poster = AndroidNotificationPoster(applicationContext)
        PqControlViewModel.Factory(
            snapshotCache = snapshotCache,
            captureQueue = captureQueue,
            preferencesStore = prefsStore,
            deviceDisplayName = deviceName,
            bridgeManager = bridgeManager,
            remoteBuildCacheRoot = cacheDir,
            alertDeduplicationStore = alertDedupStore,
            notificationPoster = poster,
            syncBackoffStore = syncBackoffStore,
            initialHasNotificationPermission = AndroidNotificationPoster.hasPostNotificationsPermission(applicationContext),
            onBackgroundSyncScheduleChanged = { isPaired, isRevoked, settings, backoffState ->
                BackgroundSyncScheduler.syncSchedule(
                    context = applicationContext,
                    isPaired = isPaired,
                    isRevoked = isRevoked,
                    settings = settings,
                    backoffState = backoffState,
                )
            },
            triageCacheStore = triageCacheStore,
            deviceTestQueueStore = deviceTestQueueStore,
            shareStorageDir = File(filesDir, "shared_inbox"),
            screenshotCompressor = { sourceBytes, maxBytes ->
                AndroidShareIntentExtractor.compressImageToLimit(sourceBytes, maxBytes)
            },
            voiceAudioRecorder = AndroidM4aAudioRecorder(applicationContext),
            speechTranscriptionEngine = AndroidSpeechRecognizerEngine(applicationContext),
            voiceClipsDir = File(filesDir, "voice_clips"),
            driveInboxRoot = File(filesDir, "drive_inbox"),
            onVoiceQueueFlushRequested = {
                VoiceQueueFlushScheduler.enqueueFlush(applicationContext)
            },
            readerVoiceEngine = AndroidMediaPlayerVoiceEngine(cacheDir),
            onVoiceDeliveryConfirmed = { confirmation ->
                VoiceDeliveryNotificationPoster(applicationContext).post(confirmation)
                VoiceTaskWidgetProvider.updateAllWidgets(applicationContext, confirmation.headline)
            },
        )
    }

    @OptIn(ExperimentalMaterial3WindowSizeClassApi::class)
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        AndroidNotificationPoster.ensureChannelsCreated(applicationContext)
        VoiceDeliveryNotificationPoster.ensureChannelCreated(applicationContext)
        VoiceShortcutManager.publishDynamicShortcut(applicationContext)
        latestIntent = intent

        setContent {
            val sizeClass = calculateWindowSizeClass(this)
            val widthBucket = when (sizeClass.widthSizeClass) {
                WindowWidthSizeClass.Compact -> WindowWidthBucket.COMPACT
                WindowWidthSizeClass.Medium -> WindowWidthBucket.MEDIUM
                WindowWidthSizeClass.Expanded -> WindowWidthBucket.EXPANDED
                else -> WindowWidthBucket.COMPACT
            }
            val uiState by viewModel.uiState.collectAsStateWithLifecycle()
            LaunchedEffect(viewModel) {
                viewModel.installLaunchRequests.collect { decision ->
                    when (decision) {
                        is ApkInstallLaunchDecision.RequestUnknownSourcesPermission -> {
                            val settingsIntent = AndroidApkInstaller.createUnknownSourcesSettingsIntent(decision.packageName)
                            if (settingsIntent != null) {
                                pendingInstallProjectKey = pendingInstallProjectKey ?: viewModel.uiState.value.activeBuildSheetProjectKey
                                runCatching { unknownSourcesLauncher.launch(settingsIntent) }
                            }
                        }

                        is ApkInstallLaunchDecision.LaunchInstaller -> {
                            val installIntent = AndroidApkInstaller.createInstallIntent(decision.intentSpec)
                            runCatching { startActivity(installIntent) }
                        }

                        is ApkInstallLaunchDecision.Refused -> Unit
                    }
                }
            }
            LaunchedEffect(viewModel) {
                viewModel.notificationPermissionRequests.collect { request ->
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        runCatching { notificationPermissionLauncher.launch(request.permission) }
                    }
                }
            }
            LaunchedEffect(viewModel) {
                viewModel.voicePermissionRequests.collect {
                    runCatching { recordAudioPermissionLauncher.launch(PERMISSION_RECORD_AUDIO) }
                }
            }

            val bridgeSeam = object : BridgeClientSeam {
                override val isPaired: Boolean
                    get() = uiState.pairedProfile != null && uiState.pairedProfile?.revoked == false

                override fun openPairingFlow() {
                    viewModel.openPairingDialog()
                }
            }

            val remoteBuildSeam = object : RemoteBuildSeam {
                override val isAvailable: Boolean = true

                override fun startBuildAndDeliver(projectKey: String) {
                    viewModel.openBuildDeliverSheet(projectKey)
                    viewModel.triggerRemoteBuild(projectKey)
                }
            }

            val remoteSessionsSeam = object : RemoteSessionsSeam {
                override val isAvailable: Boolean = true

                override fun openProjectSessions(projectKey: String) {
                    viewModel.openLiveSessions(projectKey)
                }

                override fun openSessionLauncher(projectKey: String, ticketId: String?) {
                    viewModel.openSessionLauncher(projectKey, ticketId)
                }

                override fun openLiveSessions(projectFilter: String?) {
                    viewModel.openLiveSessions(projectFilter)
                }

                override fun attachToSession(sessionId: String, projectKey: String?) {
                    viewModel.attachToDesktopSession(sessionId, projectKey)
                }
            }

            val guidedRunnerSeam = object : GuidedRunnerSeam {
                override val isAvailable: Boolean = true

                override fun openSkillScriptRunner(projectKey: String?, ticketId: String?) {
                    viewModel.openSkillScriptRunner(projectKey, ticketId)
                }
            }

            val testLabSeam = object : TestLabSeam {
                override val isAvailable: Boolean = true

                override fun openTestLab(targetId: String?) {
                    viewModel.openTestLab(targetId)
                }
            }

            val triageSeam = object : TriageSeam {
                override val isAvailable: Boolean = true

                override fun openTriageInbox() {
                    viewModel.openTriageDeck(null)
                }

                override fun openTriageTab(tab: TriageTabKind, ticketRef: String?) {
                    viewModel.openTriageDeck(tab)
                }

                override fun openSpecReader(projectKey: String, ticketId: String) {
                    viewModel.openSpecReader(projectKey, ticketId)
                }

                override fun openReportReader(kind: MobileReportKind) {
                    viewModel.openReportReader(kind)
                }
            }

            val seams = PqExtensionSeams(
                voiceCapture = viewModel.appVoiceCaptureSeam,
                triage = triageSeam,
                bridgeClient = bridgeSeam,
                remoteBuild = remoteBuildSeam,
                remoteSessions = remoteSessionsSeam,
                guidedRunner = guidedRunnerSeam,
                inlineVoiceDictation = viewModel.appInlineVoiceDictationSeam,
                testLab = testLabSeam,
            )

            LaunchedEffect(latestIntent) {
                val pending = latestIntent ?: return@LaunchedEffect
                when {
                    pending.action == AlertIntentContract.ACTION_OPEN_ALERT -> {
                        viewModel.handleAlertIntentExtras(extractAlertExtras(pending), seams)
                        latestIntent = null
                    }

                    pending.action == VoiceEntryIntentContract.ACTION_QUICK_VOICE_CAPTURE -> {
                        val hasMic = VoicePermissionNavigator.hasMicrophoneHardware(this@MainActivity)
                        val hasPerm = VoicePermissionNavigator.hasRecordAudioPermission(this@MainActivity)
                        val permanentlyDenied = !hasPerm &&
                            !ActivityCompat.shouldShowRequestPermissionRationale(this@MainActivity, PERMISSION_RECORD_AUDIO) &&
                            getSharedPreferences("pqcontrol_voice_prefs", MODE_PRIVATE).getBoolean("mic_requested", false)
                        if (!hasPerm && hasMic) {
                            getSharedPreferences("pqcontrol_voice_prefs", MODE_PRIVATE)
                                .edit()
                                .putBoolean("mic_requested", true)
                                .apply()
                        }
                        viewModel.handleVoiceEntryIntentExtras(
                            action = pending.action,
                            extras = extractVoiceExtras(pending),
                            hasMicrophoneHardware = hasMic,
                            hasRecordAudioPermission = hasPerm,
                            isPermanentlyDenied = permanentlyDenied,
                        )
                        latestIntent = null
                    }

                    pending.action == VoiceEntryIntentContract.ACTION_OPEN_VOICE_DELIVERY -> {
                        viewModel.handleVoiceDeliveryIntentExtras(
                            action = pending.action,
                            extras = extractVoiceExtras(pending),
                        )
                        latestIntent = null
                    }

                    AndroidShareIntentExtractor.isShareIntent(pending) -> {
                        val raw = AndroidShareIntentExtractor.extract(pending, contentResolver)
                        viewModel.handleIncomingShareIntent(raw)
                        latestIntent = null
                    }
                }
            }

            PqControlTheme(
                themeMode = uiState.themeMode,
                sizeProfile = uiState.sizeProfile,
            ) {
                PqControlShell(
                    state = uiState,
                    widthBucket = widthBucket,
                    seams = seams,
                    onSelectDestination = viewModel::selectDestination,
                    onSelectProject = viewModel::selectProject,
                    onEnqueueTextTask = viewModel::enqueueQuickTextTask,
                    onSelectThemeMode = viewModel::setThemeMode,
                    onSelectSizeProfile = viewModel::setUiSizeProfile,
                    onOpenPairing = viewModel::openPairingDialog,
                    onDismissPairing = viewModel::dismissPairingDialog,
                    onSubmitPairingPayload = viewModel::submitPairingPayload,
                    onReconnectBridge = viewModel::reconnectBridge,
                    onUnpairBridge = viewModel::unpairBridge,
                    onCloseProjectQueue = viewModel::closeProjectQueueDetail,
                    onProjectSearchChange = viewModel::updateProjectSearch,
                    onSelectProjectFilter = viewModel::selectProjectFilter,
                    onSelectProjectSort = viewModel::selectProjectSort,
                    onClearProjectFilters = viewModel::clearProjectFilters,
                    onRefreshProjectQueue = viewModel::refreshProjectQueue,
                    onSteerTicket = viewModel::steerTicket,
                    onDismissSteeringFeedback = viewModel::dismissSteeringFeedback,
                    onPausePortfolio = viewModel::pausePortfolio,
                    onResumePortfolio = viewModel::resumePortfolio,
                    onRequestStopPortfolio = viewModel::requestStopPortfolio,
                    onCancelStopPortfolio = viewModel::cancelStopPortfolio,
                    onConfirmStopPortfolio = viewModel::confirmStopPortfolio,
                    onRefreshDashboard = viewModel::refreshDashboard,
                    onTriageUnavailable = viewModel::notifyTriageUnavailable,
                    onWorkerScrolledUp = viewModel::onWorkerScrolledUp,
                    onWorkerReachedBottom = viewModel::onWorkerReachedBottom,
                    onJumpWorkerToLatest = viewModel::jumpWorkerToLatest,
                    onStopWorkerAfterPass = viewModel::stopWorkerAfterPass,
                    onRequestForceKill = viewModel::requestForceKill,
                    onConfirmForceKillStepOne = viewModel::confirmForceKillStepOne,
                    onConfirmForceKillStepTwo = viewModel::confirmForceKillStepTwo,
                    onDismissForceKillDialog = viewModel::dismissForceKillDialog,
                    onDismissWorkerSteeringFeedback = viewModel::dismissWorkerSteeringFeedback,
                    onClearProviderLimit = viewModel::clearProviderLimit,
                    onDismissLimitActionFeedback = viewModel::dismissLimitActionFeedback,
                    onOpenBuildDeliverSheet = viewModel::openBuildDeliverSheet,
                    onDismissBuildDeliverSheet = viewModel::dismissBuildDeliverSheet,
                    onTriggerRemoteBuild = viewModel::triggerRemoteBuild,
                    onTapInstallBuild = { projectKey ->
                        pendingInstallProjectKey = projectKey
                        viewModel.requestInstallBuild(
                            projectKey = projectKey,
                            applicationId = packageName,
                            sdkInt = Build.VERSION.SDK_INT,
                            canRequestPackageInstalls = AndroidApkInstaller.canRequestPackageInstalls(this@MainActivity),
                            contentUriProvider = { file, authority ->
                                AndroidApkInstaller.contentUriForApk(this@MainActivity, file, authority)
                            },
                        )
                    },
                    onSetAlertsEnabled = { enabled ->
                        viewModel.setAlertsEnabled(
                            enabled = enabled,
                            sdkInt = Build.VERSION.SDK_INT,
                            isPermissionGranted = AndroidNotificationPoster.hasPostNotificationsPermission(this@MainActivity),
                        )
                    },
                    onRequestNotificationPermissionPrompt = {
                        viewModel.requestNotificationPermissionPrompt(
                            sdkInt = Build.VERSION.SDK_INT,
                            isPermissionGranted = AndroidNotificationPoster.hasPostNotificationsPermission(this@MainActivity),
                        )
                    },
                    onOpenNotificationSettings = {
                        runCatching {
                            startActivity(BatteryOptimizationNavigator.createAppNotificationSettingsIntent(this@MainActivity))
                        }
                    },
                    onSetAlertChannelEnabled = viewModel::setAlertChannelEnabled,
                    onUpdateQuietHours = viewModel::updateQuietHours,
                    onSetBackgroundSyncEnabled = viewModel::setBackgroundSyncEnabled,
                    onOpenBatterySettings = {
                        runCatching {
                            startActivity(BatteryOptimizationNavigator.createBatteryOptimizationSettingsIntent(this@MainActivity))
                        }
                    },
                    onOpenLiveSessions = viewModel::openLiveSessions,
                    onCloseLiveSessions = viewModel::closeLiveSessions,
                    onRefreshLiveSessions = viewModel::refreshLiveSessions,
                    onSelectLiveSessionsFilter = viewModel::setLiveSessionsFilter,
                    onUpdateLiveSessionsSearch = viewModel::updateLiveSessionsSearch,
                    onAttachDesktopSession = { sessionId -> viewModel.attachToDesktopSession(sessionId) },
                    onDetachLocalSessionView = viewModel::detachLocalSessionView,
                    onOpenSessionLauncher = viewModel::openSessionLauncher,
                    onDismissSessionLauncher = viewModel::dismissSessionLauncher,
                    onSelectLauncherRuntime = viewModel::selectLauncherRuntime,
                    onSelectLauncherPreset = viewModel::selectLauncherPreset,
                    onLauncherPromptChange = viewModel::updateLauncherCustomPrompt,
                    onInvokeLauncherVoice = {
                        viewModel.invokeLauncherVoiceDictation(
                            voiceCaptureSeam = seams.voiceCapture,
                            inlineVoiceSeam = seams.inlineVoiceDictation,
                        )
                    },
                    onSubmitSessionLaunch = viewModel::submitSessionLaunch,
                    onDismissSessionsFeedback = viewModel::dismissSessionsFeedback,
                    onSelectSessionViewMode = viewModel::setSessionViewMode,
                    onToggleSessionToolCall = viewModel::toggleSessionToolCall,
                    onSessionScrolledUp = viewModel::onSessionScrolledUp,
                    onSessionReachedBottom = viewModel::onSessionReachedBottom,
                    onJumpSessionToLatest = viewModel::jumpSessionToLatest,
                    onSessionReplyDraftChange = viewModel::updateSessionReplyDraft,
                    onSendSessionReply = viewModel::sendSessionReply,
                    onInvokeSessionReplyVoice = { sessionId, projectKey, ticketId ->
                        viewModel.invokeSessionReplyVoice(
                            sessionId = sessionId,
                            projectKey = projectKey,
                            ticketId = ticketId,
                            voiceCaptureSeam = seams.voiceCapture,
                            inlineVoiceSeam = seams.inlineVoiceDictation,
                        )
                    },
                    onSendSessionQuickChip = viewModel::sendSessionQuickPromptChip,
                    onSendSessionSpecialKey = viewModel::sendSessionSpecialKey,
                    onInterruptSession = viewModel::interruptSession,
                    onRequestStopSession = viewModel::requestStopSession,
                    onConfirmStopSession = viewModel::confirmStopSession,
                    onCancelStopSession = viewModel::cancelStopSession,
                    onDismissSessionInteractiveFeedback = viewModel::dismissSessionInteractiveFeedback,
                    onOpenSkillScriptRunner = viewModel::openSkillScriptRunner,
                    onCloseSkillScriptRunner = viewModel::closeSkillScriptRunner,
                    onRefreshSkillScriptCatalog = viewModel::refreshSkillScriptCatalog,
                    onSelectRunnerFilter = viewModel::setRunnerFilter,
                    onUpdateRunnerSearch = viewModel::updateRunnerSearch,
                    onSelectRunnerItem = viewModel::selectRunnerItem,
                    onDismissRunnerDraft = viewModel::dismissRunnerDraft,
                    onUpdateRunnerDraftProject = viewModel::updateRunnerDraftProject,
                    onUpdateRunnerDraftTicket = viewModel::updateRunnerDraftTicket,
                    onUpdateRunnerDraftParameter = viewModel::updateRunnerDraftParameter,
                    onSubmitRunnerDraft = viewModel::submitRunnerDraft,
                    onConfirmRunnerDoubleStepOne = viewModel::confirmRunnerDoubleStepOne,
                    onConfirmRunnerDoubleStepTwo = viewModel::confirmRunnerDoubleStepTwo,
                    onDismissRunnerDoubleConfirm = viewModel::dismissRunnerDoubleConfirm,
                    onDismissRunnerFeedback = viewModel::dismissRunnerFeedback,
                    onOpenTestLab = viewModel::openTestLab,
                    onCloseTestLab = viewModel::closeTestLab,
                    onRefreshTestLab = viewModel::refreshTestLab,
                    onSelectTestLabFilter = viewModel::setTestLabFilter,
                    onUpdateTestLabSearch = viewModel::updateTestLabSearch,
                    onSelectTestLabTarget = viewModel::selectTestLabTarget,
                    onToggleTestLabOwnerHold = { target -> viewModel.toggleTestLabOwnerHold(target) },
                    onWakeTestLabStage = viewModel::wakeTestLabStage,
                    onSleepTestLabStage = viewModel::sleepTestLabStage,
                    onCaptureTestLabScreenshot = viewModel::captureTestLabScreenshot,
                    onRefreshActiveTestLabScreenshot = viewModel::refreshActiveTestLabScreenshot,
                    onDismissTestLabScreenshot = viewModel::dismissTestLabScreenshot,
                    onUpdateTestLabScreenshotTransform = viewModel::updateTestLabScreenshotTransform,
                    onToggleTestLabScreenshotDoubleTap = viewModel::toggleTestLabScreenshotDoubleTap,
                    onResetTestLabScreenshotZoom = viewModel::resetTestLabScreenshotZoom,
                    onStepTestLabScreenshotZoom = viewModel::stepTestLabScreenshotZoom,
                    onDismissTestLabFeedback = viewModel::dismissTestLabFeedback,
                    onChooseShareNewTask = viewModel::chooseShareNewTask,
                    onChooseShareAttachToActiveTest = viewModel::chooseShareAttachToActiveTest,
                    onBackToShareChooser = viewModel::backToShareChooser,
                    onSelectShareImage = viewModel::selectShareImage,
                    onUpdateShareTaskProjectKey = viewModel::updateShareTaskProjectKey,
                    onUpdateShareTaskText = viewModel::updateShareTaskText,
                    onSubmitShareNewTask = viewModel::submitShareNewTask,
                    onSelectShareActiveTest = viewModel::selectShareActiveTest,
                    onDismissShareChooser = viewModel::dismissShareChooser,
                    onSelectDeviceTestDecision = viewModel::selectDeviceTestDecision,
                    onUpdateDeviceTestNote = viewModel::updateDeviceTestNote,
                    onStartDeviceTestInlineDictation = viewModel::startDeviceTestInlineDictation,
                    onLaunchDeviceTestPhotoPicker = {
                        pickDeviceTestScreenshotLauncher.launch(
                            PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly),
                        )
                    },
                    onRemoveDeviceTestScreenshot = viewModel::removeDeviceTestScreenshot,
                    onSubmitDeviceTestSignOff = viewModel::submitDeviceTestSignOff,
                    onDismissDeviceTestSignOffSheet = viewModel::dismissDeviceTestSignOffSheet,
                    onSelectVoiceLanguage = viewModel::selectVoiceLanguage,
                    onStartVoiceRecording = {
                        val hasMic = VoicePermissionNavigator.hasMicrophoneHardware(this@MainActivity)
                        val hasPerm = VoicePermissionNavigator.hasRecordAudioPermission(this@MainActivity)
                        val permanentlyDenied = !hasPerm &&
                            !ActivityCompat.shouldShowRequestPermissionRationale(this@MainActivity, PERMISSION_RECORD_AUDIO) &&
                            getSharedPreferences("pqcontrol_voice_prefs", MODE_PRIVATE).getBoolean("mic_requested", false)
                        if (!hasPerm && hasMic) {
                            getSharedPreferences("pqcontrol_voice_prefs", MODE_PRIVATE)
                                .edit()
                                .putBoolean("mic_requested", true)
                                .apply()
                        }
                        viewModel.startVoiceRecording(
                            hasMicrophoneHardware = hasMic,
                            hasRecordAudioPermission = hasPerm,
                            isPermanentlyDenied = permanentlyDenied,
                        )
                    },
                    onPauseVoiceRecording = viewModel::pauseVoiceRecording,
                    onResumeVoiceRecording = viewModel::resumeVoiceRecording,
                    onFinishVoiceRecording = viewModel::finishVoiceRecording,
                    onCancelVoiceRecording = viewModel::cancelVoiceRecording,
                    onPollVoiceMeterTick = viewModel::pollVoiceMeterTick,
                    onVoiceEditableTextChange = viewModel::updateVoiceEditableText,
                    onSelectVoiceProjectOverride = viewModel::selectVoiceProjectOverride,
                    onSelectVoiceTaskTypeOverride = viewModel::selectVoiceTaskTypeOverride,
                    onToggleVoicePin = viewModel::setVoicePinTicket,
                    onOpenVoiceAppSettings = {
                        runCatching {
                            startActivity(VoicePermissionNavigator.createOpenAppSettingsIntent(this@MainActivity))
                        }
                    },
                    onSubmitVoiceTask = viewModel::submitVoiceTask,
                    onConfirmVoiceInlineInsert = viewModel::confirmVoiceInlineInsert,
                    onFlushVoiceQueue = viewModel::flushVoiceQueueNow,
                    onDismissVoiceCapture = viewModel::dismissVoiceCapture,
                    onTickVoiceUndoWindow = viewModel::tickVoiceUndoWindow,
                    onUndoPendingVoiceSend = viewModel::undoPendingVoiceSend,
                    onEditPendingVoiceSend = viewModel::editPendingVoiceSend,
                    onSendVoiceNowFromUndo = viewModel::sendVoiceNowFromUndo,
                    onSetVoiceUndoWindowSeconds = viewModel::setVoiceUndoWindowSeconds,
                    onTapVoiceDeliveryConfirmation = viewModel::onTapVoiceDeliveryConfirmation,
                    onDismissVoiceDeliveryConfirmation = viewModel::dismissVoiceDeliveryConfirmation,
                    onDismissVoiceDeliveryStatusSheet = viewModel::dismissVoiceDeliveryStatusSheet,
                    onOpenTriageDeck = viewModel::openTriageDeck,
                    onCloseTriageDeck = viewModel::closeTriageDeck,
                    onRefreshTriageDeck = viewModel::refreshTriageDeck,
                    onSelectTriageTab = viewModel::selectTriageTab,
                    onSelectTriageProjectFilter = viewModel::selectTriageProjectFilter,
                    onRequestApproveSpec = viewModel::requestApproveSpec,
                    onConfirmApproveSpec = viewModel::confirmApproveSpec,
                    onOpenRequestChangesSheet = viewModel::openRequestChangesSheet,
                    onUpdateRequestChangesText = viewModel::updateRequestChangesText,
                    onSubmitRequestChanges = viewModel::submitRequestChanges,
                    onOpenRejectSpecSheet = viewModel::openRejectSpecSheet,
                    onUpdateRejectReasonText = viewModel::updateRejectReasonText,
                    onSubmitRejectSpec = viewModel::submitRejectSpec,
                    onAnswerTriageQuestion = viewModel::answerTriageQuestion,
                    onOpenOwnerActionDoneSheet = viewModel::openOwnerActionDoneSheet,
                    onUpdateOwnerActionObservedText = viewModel::updateOwnerActionObservedText,
                    onSubmitOwnerActionDone = viewModel::submitOwnerActionDone,
                    onDeferOwnerAction = viewModel::deferOwnerAction,
                    onStartTriageInlineDictation = viewModel::startTriageInlineDictation,
                    onDismissTriageSheet = viewModel::dismissTriageSheet,
                    onDismissTriageFeedback = viewModel::dismissTriageFeedback,
                    onSelectDeviceTestPlatform = viewModel::selectDeviceTestPlatform,
                    onOpenDeviceTestSignOff = viewModel::openDeviceTestSignOff,
                    onFlushOfflineDeviceTests = viewModel::flushOfflineDeviceTests,
                    onDismissDeviceTestFeedback = viewModel::dismissDeviceTestFeedback,
                    onOpenSpecReader = viewModel::openSpecReader,
                    onCloseSpecReader = viewModel::closeSpecReader,
                    onRefreshSpecReader = viewModel::refreshSpecReader,
                    onOpenSpecImageLightbox = viewModel::openSpecImageLightbox,
                    onUpdateSpecImageTransform = viewModel::updateSpecImageTransform,
                    onDoubleTapSpecImageZoom = viewModel::doubleTapSpecImageZoom,
                    onResetSpecImageZoom = viewModel::resetSpecImageZoom,
                    onCloseSpecImageLightbox = viewModel::closeSpecImageLightbox,
                    onToggleSpecVoiceClip = viewModel::toggleSpecVoiceClip,
                    onSeekSpecVoice = viewModel::seekSpecVoice,
                    onPollSpecVoiceProgress = viewModel::pollSpecVoiceProgress,
                    onReleaseSpecReaderMedia = viewModel::releaseSpecReaderMedia,
                    onCloseReportReader = viewModel::closeReportReader,
                    onSelectReportKind = viewModel::selectReportKind,
                    onRefreshReportReader = viewModel::refreshReportReader,
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        latestIntent = intent
    }

    override fun onStop() {
        super.onStop()
        viewModel.onAppBackgrounded()
    }

    override fun onResume() {
        super.onResume()
        viewModel.setNotificationPermissionStatus(
            AndroidNotificationPoster.hasPostNotificationsPermission(applicationContext),
        )
        viewModel.catchUpSessionsOnResume()
    }

    private fun extractAlertExtras(intent: Intent): Map<String, String?> = buildMap {
        put(AlertIntentContract.EXTRA_ROUTE, intent.getStringExtra(AlertIntentContract.EXTRA_ROUTE))
        put(AlertIntentContract.EXTRA_CHANNEL, intent.getStringExtra(AlertIntentContract.EXTRA_CHANNEL))
        put(AlertIntentContract.EXTRA_PROJECT_KEY, intent.getStringExtra(AlertIntentContract.EXTRA_PROJECT_KEY))
        put(AlertIntentContract.EXTRA_SLOT_ID, intent.getStringExtra(AlertIntentContract.EXTRA_SLOT_ID))
        put(AlertIntentContract.EXTRA_PROVIDER, intent.getStringExtra(AlertIntentContract.EXTRA_PROVIDER))
        put(AlertIntentContract.EXTRA_POOL, intent.getStringExtra(AlertIntentContract.EXTRA_POOL))
        put(AlertIntentContract.EXTRA_DEDUP_KEY, intent.getStringExtra(AlertIntentContract.EXTRA_DEDUP_KEY))
        put(AlertIntentContract.EXTRA_BUILD_ID, intent.getStringExtra(AlertIntentContract.EXTRA_BUILD_ID))
        put(AlertIntentContract.EXTRA_SESSION_ID, intent.getStringExtra(AlertIntentContract.EXTRA_SESSION_ID))
        put(AlertIntentContract.EXTRA_TAB_KIND, intent.getStringExtra(AlertIntentContract.EXTRA_TAB_KIND))
        put(AlertIntentContract.EXTRA_TICKET_REF, intent.getStringExtra(AlertIntentContract.EXTRA_TICKET_REF))
    }

    private fun extractVoiceExtras(intent: Intent): Map<String, String?> = buildMap {
        put(VoiceEntryIntentContract.EXTRA_ENTRY_SOURCE, intent.getStringExtra(VoiceEntryIntentContract.EXTRA_ENTRY_SOURCE))
        put(VoiceEntryIntentContract.EXTRA_AUTO_START, intent.getStringExtra(VoiceEntryIntentContract.EXTRA_AUTO_START))
        put(VoiceEntryIntentContract.EXTRA_INSTANT_SEND, intent.getStringExtra(VoiceEntryIntentContract.EXTRA_INSTANT_SEND))
        put(VoiceEntryIntentContract.EXTRA_PROJECT_KEY, intent.getStringExtra(VoiceEntryIntentContract.EXTRA_PROJECT_KEY))
        put(VoiceEntryIntentContract.EXTRA_DELIVERY_TARGET, intent.getStringExtra(VoiceEntryIntentContract.EXTRA_DELIVERY_TARGET))
        put(VoiceEntryIntentContract.EXTRA_TICKET_ID, intent.getStringExtra(VoiceEntryIntentContract.EXTRA_TICKET_ID))
        put(VoiceEntryIntentContract.EXTRA_PACKET_ID, intent.getStringExtra(VoiceEntryIntentContract.EXTRA_PACKET_ID))
    }
}
