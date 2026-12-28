package com.sza.pqcontrol

import com.sza.pqcontrol.R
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
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.sza.pqcontrol.BuildConfig
import com.sza.pqcontrol.data.build.AndroidApkInstaller
import com.sza.pqcontrol.data.bridge.AndroidKeyStoreAesGcmCipher
import com.sza.pqcontrol.data.bridge.AndroidKeyStoreDeviceKeyProvider
import com.sza.pqcontrol.data.bridge.AndroidNetworkMonitor
import com.sza.pqcontrol.data.bridge.Base64Codec
import com.sza.pqcontrol.data.bridge.BridgeConnectionManager
import com.sza.pqcontrol.data.bridge.DirectTlsBridgeTransport
import com.sza.pqcontrol.data.bridge.EncryptedFileBridgeProfileStore
import com.sza.pqcontrol.data.bridge.EndpointSelector
import com.sza.pqcontrol.data.bridge.PreprovisionedEcdsaKeyProvider
import com.sza.pqcontrol.data.bridge.TlsPinValidator
import com.sza.pqcontrol.domain.model.BridgeEndpointConfig
import com.sza.pqcontrol.domain.model.BridgeProfile
import com.sza.pqcontrol.data.cache.AtomicFilePortfolioSnapshotCache
import com.sza.pqcontrol.data.notifications.AndroidNotificationPoster
import com.sza.pqcontrol.data.notifications.BackgroundSyncScheduler
import com.sza.pqcontrol.data.notifications.BatteryOptimizationNavigator
import com.sza.pqcontrol.data.prefs.DataStoreAppPreferencesStore
import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.data.text.AndroidAppText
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
import com.sza.pqcontrol.ui.pairing.GmsQrCodeScanner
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
            appText = AndroidAppText(applicationContext),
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
                    getString(R.string.share_image_too_large),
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
        val deviceTestQueueStore = AtomicFileOfflineDeviceTestQueueStore(AndroidAppText(applicationContext), File(offlineCacheDir, "device_test_queue.json"))
        val prefsStore = DataStoreAppPreferencesStore(applicationContext)
        val profileStore = EncryptedFileBridgeProfileStore(
            file = File(offlineCacheDir, "bridge_profile.enc"),
            cipher = AndroidKeyStoreAesGcmCipher(),
        )
        val deviceName = Build.MODEL?.takeIf { it.isNotBlank() } ?: "Android"
        val preprovisionedPort = BuildConfig.DEFAULT_PORT.toIntOrNull()
        val hasPreprovisioned = BuildConfig.PREPROVISIONED_DEVICE_ID.isNotBlank() &&
            BuildConfig.PREPROVISIONED_PRIVATE_KEY_B64.isNotBlank() &&
            BuildConfig.PREPROVISIONED_PUBLIC_KEY_B64.isNotBlank() &&
            preprovisionedPort != null &&
            (BuildConfig.DEFAULT_PUBLIC_HOST.isNotBlank() || BuildConfig.DEFAULT_LAN_ADDRESS.isNotBlank())
        val keyProvider = if (hasPreprovisioned) {
            PreprovisionedEcdsaKeyProvider(
                pkcs8Base64 = BuildConfig.PREPROVISIONED_PRIVATE_KEY_B64,
                spkiBase64 = BuildConfig.PREPROVISIONED_PUBLIC_KEY_B64,
            )
        } else {
            AndroidKeyStoreDeviceKeyProvider()
        }
        val preprovisionedProfile = if (hasPreprovisioned) {
            BridgeProfile(
                schemaVersion = 1,
                deviceId = BuildConfig.PREPROVISIONED_DEVICE_ID,
                deviceName = BuildConfig.PREPROVISIONED_DEVICE_NAME.ifBlank { deviceName },
                keyFingerprint = keyProvider.ensureKeyPair().spkiSha256Fingerprint,
                endpoint = BridgeEndpointConfig(
                    publicHost = BuildConfig.DEFAULT_PUBLIC_HOST,
                    lanAddress = BuildConfig.DEFAULT_LAN_ADDRESS,
                    port = preprovisionedPort!!,
                ),
                pinnedCertSha256 = BuildConfig.DEFAULT_CERT_FINGERPRINT,
                pinnedSpkiSha256 = BuildConfig.DEFAULT_SPKI_FINGERPRINT,
                enrolledAtEpochMs = System.currentTimeMillis(),
                revoked = false,
                revokedReason = null,
                lastStreamSeq = 0L,
            )
        } else {
            null
        }
        val appText = AndroidAppText(applicationContext)
        val bridgeManager = BridgeConnectionManager(
            profileStore = profileStore,
            keyProvider = keyProvider,
            transport = DirectTlsBridgeTransport(appText = appText),
            endpointSelector = EndpointSelector(appText = appText),
            networkProvider = AndroidNetworkMonitor(applicationContext),
            snapshotCache = snapshotCache,
            captureQueue = captureQueue,
            appText = appText,
            preprovisionedProfile = preprovisionedProfile,
        )
        val alertDedupStore = AtomicFileAlertDeduplicationStore(File(offlineCacheDir, "alert_dedup.json"))
        val syncBackoffStore = AtomicFileSyncBackoffStore(File(offlineCacheDir, "sync_backoff.json"))
        val poster = AndroidNotificationPoster(applicationContext)
        PqControlViewModel.Factory(
            snapshotCache = snapshotCache,
            captureQueue = captureQueue,
            preferencesStore = prefsStore,
            deviceDisplayName = deviceName,
            appText = appText,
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
            readerVoiceEngine = AndroidMediaPlayerVoiceEngine(AndroidAppText(applicationContext), cacheDir),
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
            val qrScanner = remember(this@MainActivity) { GmsQrCodeScanner(this@MainActivity) }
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
                        val raw = AndroidShareIntentExtractor.extract(pending, contentResolver, AndroidAppText(applicationContext))
                        viewModel.handleIncomingShareIntent(raw)
                        latestIntent = null
                    }
                }
            }

            val cb = remember(viewModel) {
                object {
                    val onSelectDestination = viewModel::selectDestination
                    val onEnqueueTextTask = viewModel::enqueueQuickTextTask
                    val onSelectThemeMode = viewModel::setThemeMode
                    val onSelectSizeProfile = viewModel::setUiSizeProfile
                    val onOpenPairing = viewModel::openPairingDialog
                    val onDismissPairing = viewModel::dismissPairingDialog
                    val onSubmitPairingPayload = viewModel::submitPairingPayload
                    val onReconnectBridge = viewModel::reconnectBridge
                    val onUnpairBridge = viewModel::unpairBridge
                    val onCloseProjectQueue = viewModel::closeProjectQueueDetail
                    val onProjectSearchChange = viewModel::updateProjectSearch
                    val onSelectProjectFilter = viewModel::selectProjectFilter
                    val onSelectProjectSort = viewModel::selectProjectSort
                    val onClearProjectFilters = viewModel::clearProjectFilters
                    val onRefreshProjectQueue = viewModel::refreshProjectQueue
                    val onLoadMoreProjectQueue = viewModel::loadMoreProjectQueue
                    val onLoadAllProjectQueue = viewModel::loadAllRemainingProjectQueue
                    val onUpdateQueueFilter = viewModel::updateQueueFilter
                    val onSteerTicket = viewModel::steerTicket
                    val onDismissSteeringFeedback = viewModel::dismissSteeringFeedback
                    val onPausePortfolio = viewModel::pausePortfolio
                    val onResumePortfolio = viewModel::resumePortfolio
                    val onRequestStopPortfolio = viewModel::requestStopPortfolio
                    val onCancelStopPortfolio = viewModel::cancelStopPortfolio
                    val onConfirmStopPortfolio = viewModel::confirmStopPortfolio
                    val onRefreshDashboard = viewModel::refreshDashboard
                    val onTriageUnavailable = viewModel::notifyTriageUnavailable
                    val onWorkerScrolledUp = viewModel::onWorkerScrolledUp
                    val onWorkerReachedBottom = viewModel::onWorkerReachedBottom
                    val onJumpWorkerToLatest = viewModel::jumpWorkerToLatest
                    val onStopWorkerAfterPass = viewModel::stopWorkerAfterPass
                    val onRequestForceKill = viewModel::requestForceKill
                    val onConfirmForceKillStepOne = viewModel::confirmForceKillStepOne
                    val onConfirmForceKillStepTwo = viewModel::confirmForceKillStepTwo
                    val onDismissForceKillDialog = viewModel::dismissForceKillDialog
                    val onDismissWorkerSteeringFeedback = viewModel::dismissWorkerSteeringFeedback
                    val onClearProviderLimit = viewModel::clearProviderLimit
                    val onDismissLimitActionFeedback = viewModel::dismissLimitActionFeedback
                    val onOpenBuildDeliverSheet = viewModel::openBuildDeliverSheet
                    val onDismissBuildDeliverSheet = viewModel::dismissBuildDeliverSheet
                    val onTriggerRemoteBuild = viewModel::triggerRemoteBuild
                    val onTapInstallBuild: (String) -> Unit = { projectKey ->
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
                    }
                    val onSetAlertsEnabled: (Boolean) -> Unit = { enabled ->
                        viewModel.setAlertsEnabled(
                            enabled = enabled,
                            sdkInt = Build.VERSION.SDK_INT,
                            isPermissionGranted = AndroidNotificationPoster.hasPostNotificationsPermission(this@MainActivity),
                        )
                    }
                    val onRequestNotificationPermissionPrompt: () -> Unit = {
                        viewModel.requestNotificationPermissionPrompt(
                            sdkInt = Build.VERSION.SDK_INT,
                            isPermissionGranted = AndroidNotificationPoster.hasPostNotificationsPermission(this@MainActivity),
                        )
                    }
                    val onOpenNotificationSettings: () -> Unit = {
                        runCatching {
                            startActivity(BatteryOptimizationNavigator.createAppNotificationSettingsIntent(this@MainActivity))
                        }
                    }
                    val onSetAlertChannelEnabled = viewModel::setAlertChannelEnabled
                    val onUpdateQuietHours = viewModel::updateQuietHours
                    val onSetBackgroundSyncEnabled = viewModel::setBackgroundSyncEnabled
                    val onOpenBatterySettings: () -> Unit = {
                        runCatching {
                            startActivity(BatteryOptimizationNavigator.createBatteryOptimizationSettingsIntent(this@MainActivity))
                        }
                    }
                    val onOpenLiveSessions = viewModel::openLiveSessions
                    val onCloseLiveSessions = viewModel::closeLiveSessions
                    val onRefreshLiveSessions = viewModel::refreshLiveSessions
                    val onSelectLiveSessionsFilter = viewModel::setLiveSessionsFilter
                    val onUpdateLiveSessionsSearch = viewModel::updateLiveSessionsSearch
                    val onAttachDesktopSession: (String) -> Unit = { sessionId -> viewModel.attachToDesktopSession(sessionId) }
                    val onDetachLocalSessionView = viewModel::detachLocalSessionView
                    val onOpenSessionLauncher = viewModel::openSessionLauncher
                    val onDismissSessionLauncher = viewModel::dismissSessionLauncher
                    val onSelectLauncherRuntime = viewModel::selectLauncherRuntime
                    val onSelectLauncherPreset = viewModel::selectLauncherPreset
                    val onLauncherPromptChange = viewModel::updateLauncherCustomPrompt
                    val onInvokeLauncherVoice: () -> Unit = {
                        viewModel.invokeLauncherVoiceDictation(
                            voiceCaptureSeam = viewModel.appVoiceCaptureSeam,
                            inlineVoiceSeam = viewModel.appInlineVoiceDictationSeam,
                        )
                    }
                    val onSubmitSessionLaunch = viewModel::submitSessionLaunch
                    val onDismissSessionsFeedback = viewModel::dismissSessionsFeedback
                    val onSelectSessionViewMode = viewModel::setSessionViewMode
                    val onToggleSessionToolCall = viewModel::toggleSessionToolCall
                    val onSessionScrolledUp = viewModel::onSessionScrolledUp
                    val onSessionReachedBottom = viewModel::onSessionReachedBottom
                    val onJumpSessionToLatest = viewModel::jumpSessionToLatest
                    val onSessionReplyDraftChange = viewModel::updateSessionReplyDraft
                    val onSendSessionReply = viewModel::sendSessionReply
                    val onInvokeSessionReplyVoice: (String, String?, String?) -> Unit = { sessionId, projectKey, ticketId ->
                        viewModel.invokeSessionReplyVoice(
                            sessionId = sessionId,
                            projectKey = projectKey,
                            ticketId = ticketId,
                            voiceCaptureSeam = viewModel.appVoiceCaptureSeam,
                            inlineVoiceSeam = viewModel.appInlineVoiceDictationSeam,
                        )
                    }
                    val onSendSessionQuickChip = viewModel::sendSessionQuickPromptChip
                    val onSendSessionSpecialKey = viewModel::sendSessionSpecialKey
                    val onInterruptSession = viewModel::interruptSession
                    val onRequestStopSession = viewModel::requestStopSession
                    val onConfirmStopSession = viewModel::confirmStopSession
                    val onCancelStopSession = viewModel::cancelStopSession
                    val onDismissSessionInteractiveFeedback = viewModel::dismissSessionInteractiveFeedback
                    val onOpenSkillScriptRunner = viewModel::openSkillScriptRunner
                    val onCloseSkillScriptRunner = viewModel::closeSkillScriptRunner
                    val onRefreshSkillScriptCatalog = viewModel::refreshSkillScriptCatalog
                    val onSelectRunnerFilter = viewModel::setRunnerFilter
                    val onUpdateRunnerSearch = viewModel::updateRunnerSearch
                    val onSelectRunnerItem = viewModel::selectRunnerItem
                    val onDismissRunnerDraft = viewModel::dismissRunnerDraft
                    val onUpdateRunnerDraftProject = viewModel::updateRunnerDraftProject
                    val onUpdateRunnerDraftTicket = viewModel::updateRunnerDraftTicket
                    val onUpdateRunnerDraftParameter = viewModel::updateRunnerDraftParameter
                    val onSubmitRunnerDraft = viewModel::submitRunnerDraft
                    val onConfirmRunnerDoubleStepOne = viewModel::confirmRunnerDoubleStepOne
                    val onConfirmRunnerDoubleStepTwo = viewModel::confirmRunnerDoubleStepTwo
                    val onDismissRunnerDoubleConfirm = viewModel::dismissRunnerDoubleConfirm
                    val onDismissRunnerFeedback = viewModel::dismissRunnerFeedback
                    val onOpenTestLab = viewModel::openTestLab
                    val onCloseTestLab = viewModel::closeTestLab
                    val onRefreshTestLab = viewModel::refreshTestLab
                    val onSelectTestLabFilter = viewModel::setTestLabFilter
                    val onUpdateTestLabSearch = viewModel::updateTestLabSearch
                    val onSelectTestLabTarget = viewModel::selectTestLabTarget
                    val onWakeTestLabStage = viewModel::wakeTestLabStage
                    val onSleepTestLabStage = viewModel::sleepTestLabStage
                    val onCaptureTestLabScreenshot = viewModel::captureTestLabScreenshot
                    val onRefreshActiveTestLabScreenshot = viewModel::refreshActiveTestLabScreenshot
                    val onDismissTestLabScreenshot = viewModel::dismissTestLabScreenshot
                    val onUpdateTestLabScreenshotTransform = viewModel::updateTestLabScreenshotTransform
                    val onToggleTestLabScreenshotDoubleTap = viewModel::toggleTestLabScreenshotDoubleTap
                    val onResetTestLabScreenshotZoom = viewModel::resetTestLabScreenshotZoom
                    val onStepTestLabScreenshotZoom = viewModel::stepTestLabScreenshotZoom
                    val onDismissTestLabFeedback = viewModel::dismissTestLabFeedback
                    val onChooseShareNewTask = viewModel::chooseShareNewTask
                    val onChooseShareAttachToActiveTest = viewModel::chooseShareAttachToActiveTest
                    val onBackToShareChooser = viewModel::backToShareChooser
                    val onSelectShareImage = viewModel::selectShareImage
                    val onUpdateShareTaskProjectKey = viewModel::updateShareTaskProjectKey
                    val onUpdateShareTaskText = viewModel::updateShareTaskText
                    val onSubmitShareNewTask = viewModel::submitShareNewTask
                    val onSelectShareActiveTest = viewModel::selectShareActiveTest
                    val onDismissShareChooser = viewModel::dismissShareChooser
                    val onSelectDeviceTestDecision = viewModel::selectDeviceTestDecision
                    val onUpdateDeviceTestNote = viewModel::updateDeviceTestNote
                    val onStartDeviceTestInlineDictation = viewModel::startDeviceTestInlineDictation
                    val onLaunchDeviceTestPhotoPicker: () -> Unit = {
                        pickDeviceTestScreenshotLauncher.launch(
                            PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly),
                        )
                    }
                    val onRemoveDeviceTestScreenshot = viewModel::removeDeviceTestScreenshot
                    val onSubmitDeviceTestSignOff = viewModel::submitDeviceTestSignOff
                    val onDismissDeviceTestSignOffSheet = viewModel::dismissDeviceTestSignOffSheet
                    val onSelectVoiceLanguage = viewModel::selectVoiceLanguage
                    val onStartVoiceRecording: () -> Unit = {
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
                    }
                    val onPauseVoiceRecording = viewModel::pauseVoiceRecording
                    val onResumeVoiceRecording = viewModel::resumeVoiceRecording
                    val onFinishVoiceRecording = viewModel::finishVoiceRecording
                    val onCancelVoiceRecording = viewModel::cancelVoiceRecording
                    val onPollVoiceMeterTick = viewModel::pollVoiceMeterTick
                    val onVoiceEditableTextChange = viewModel::updateVoiceEditableText
                    val onSelectVoiceProjectOverride = viewModel::selectVoiceProjectOverride
                    val onSelectVoiceTaskTypeOverride = viewModel::selectVoiceTaskTypeOverride
                    val onToggleVoicePin = viewModel::setVoicePinTicket
                    val onOpenVoiceAppSettings: () -> Unit = {
                        runCatching {
                            startActivity(VoicePermissionNavigator.createOpenAppSettingsIntent(this@MainActivity))
                        }
                    }
                    val onSubmitVoiceTask = viewModel::submitVoiceTask
                    val onConfirmVoiceInlineInsert = viewModel::confirmVoiceInlineInsert
                    val onFlushVoiceQueue = viewModel::flushVoiceQueueNow
                    val onDismissVoiceCapture = viewModel::dismissVoiceCapture
                    val onTickVoiceUndoWindow = viewModel::tickVoiceUndoWindow
                    val onUndoPendingVoiceSend = viewModel::undoPendingVoiceSend
                    val onEditPendingVoiceSend = viewModel::editPendingVoiceSend
                    val onSendVoiceNowFromUndo = viewModel::sendVoiceNowFromUndo
                    val onSetVoiceUndoWindowSeconds = viewModel::setVoiceUndoWindowSeconds
                    val onTapVoiceDeliveryConfirmation = viewModel::onTapVoiceDeliveryConfirmation
                    val onDismissVoiceDeliveryConfirmation = viewModel::dismissVoiceDeliveryConfirmation
                    val onDismissVoiceDeliveryStatusSheet = viewModel::dismissVoiceDeliveryStatusSheet
                    val onOpenTriageDeck = viewModel::openTriageDeck
                    val onCloseTriageDeck = viewModel::closeTriageDeck
                    val onRefreshTriageDeck = viewModel::refreshTriageDeck
                    val onSelectTriageTab = viewModel::selectTriageTab
                    val onSelectTriageProjectFilter = viewModel::selectTriageProjectFilter
                    val onRequestApproveSpec = viewModel::requestApproveSpec
                    val onConfirmApproveSpec = viewModel::confirmApproveSpec
                    val onOpenRequestChangesSheet = viewModel::openRequestChangesSheet
                    val onUpdateRequestChangesText = viewModel::updateRequestChangesText
                    val onSubmitRequestChanges = viewModel::submitRequestChanges
                    val onOpenRejectSpecSheet = viewModel::openRejectSpecSheet
                    val onUpdateRejectReasonText = viewModel::updateRejectReasonText
                    val onSubmitRejectSpec = viewModel::submitRejectSpec
                    val onAnswerTriageQuestion = viewModel::answerTriageQuestion
                    val onOpenOwnerActionDoneSheet = viewModel::openOwnerActionDoneSheet
                    val onUpdateOwnerActionObservedText = viewModel::updateOwnerActionObservedText
                    val onSubmitOwnerActionDone = viewModel::submitOwnerActionDone
                    val onDeferOwnerAction = viewModel::deferOwnerAction
                    val onStartTriageInlineDictation = viewModel::startTriageInlineDictation
                    val onDismissTriageSheet = viewModel::dismissTriageSheet
                    val onDismissTriageFeedback = viewModel::dismissTriageFeedback
                    val onSelectDeviceTestPlatform = viewModel::selectDeviceTestPlatform
                    val onOpenDeviceTestSignOff = viewModel::openDeviceTestSignOff
                    val onFlushOfflineDeviceTests = viewModel::flushOfflineDeviceTests
                    val onDismissDeviceTestFeedback = viewModel::dismissDeviceTestFeedback
                    val onOpenSpecReader = viewModel::openSpecReader
                    val onCloseSpecReader = viewModel::closeSpecReader
                    val onRefreshSpecReader = viewModel::refreshSpecReader
                    val onOpenSpecImageLightbox = viewModel::openSpecImageLightbox
                    val onUpdateSpecImageTransform = viewModel::updateSpecImageTransform
                    val onDoubleTapSpecImageZoom = viewModel::doubleTapSpecImageZoom
                    val onResetSpecImageZoom = viewModel::resetSpecImageZoom
                    val onCloseSpecImageLightbox = viewModel::closeSpecImageLightbox
                    val onToggleSpecVoiceClip = viewModel::toggleSpecVoiceClip
                    val onSeekSpecVoice = viewModel::seekSpecVoice
                    val onPollSpecVoiceProgress = viewModel::pollSpecVoiceProgress
                    val onReleaseSpecReaderMedia = viewModel::releaseSpecReaderMedia
                    val onCloseReportReader = viewModel::closeReportReader
                    val onSelectReportKind = viewModel::selectReportKind
                    val onRefreshReportReader = viewModel::refreshReportReader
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
                    onSelectDestination = cb.onSelectDestination,
                    onSelectProject = { projectKey -> viewModel.selectProject(projectKey) },
                    onEnqueueTextTask = cb.onEnqueueTextTask,
                    onSelectThemeMode = cb.onSelectThemeMode,
                    onSelectSizeProfile = cb.onSelectSizeProfile,
                    onOpenPairing = cb.onOpenPairing,
                    onDismissPairing = cb.onDismissPairing,
                    onSubmitPairingPayload = cb.onSubmitPairingPayload,
                    onReconnectBridge = cb.onReconnectBridge,
                    onUnpairBridge = cb.onUnpairBridge,
                    onCloseProjectQueue = cb.onCloseProjectQueue,
                    onProjectSearchChange = cb.onProjectSearchChange,
                    onSelectProjectFilter = cb.onSelectProjectFilter,
                    onSelectProjectSort = cb.onSelectProjectSort,
                    onClearProjectFilters = cb.onClearProjectFilters,
                    onRefreshProjectQueue = cb.onRefreshProjectQueue,
                    onLoadMoreProjectQueue = cb.onLoadMoreProjectQueue,
                    onLoadAllProjectQueue = cb.onLoadAllProjectQueue,
                    onUpdateQueueFilter = cb.onUpdateQueueFilter,
                    onSteerTicket = cb.onSteerTicket,
                    onDismissSteeringFeedback = cb.onDismissSteeringFeedback,
                    onPausePortfolio = cb.onPausePortfolio,
                    onResumePortfolio = cb.onResumePortfolio,
                    onRequestStopPortfolio = cb.onRequestStopPortfolio,
                    onCancelStopPortfolio = cb.onCancelStopPortfolio,
                    onConfirmStopPortfolio = cb.onConfirmStopPortfolio,
                    onRefreshDashboard = cb.onRefreshDashboard,
                    onTriageUnavailable = cb.onTriageUnavailable,
                    onWorkerScrolledUp = cb.onWorkerScrolledUp,
                    onWorkerReachedBottom = cb.onWorkerReachedBottom,
                    onJumpWorkerToLatest = cb.onJumpWorkerToLatest,
                    onStopWorkerAfterPass = cb.onStopWorkerAfterPass,
                    onRequestForceKill = cb.onRequestForceKill,
                    onConfirmForceKillStepOne = cb.onConfirmForceKillStepOne,
                    onConfirmForceKillStepTwo = cb.onConfirmForceKillStepTwo,
                    onDismissForceKillDialog = cb.onDismissForceKillDialog,
                    onDismissWorkerSteeringFeedback = cb.onDismissWorkerSteeringFeedback,
                    onClearProviderLimit = cb.onClearProviderLimit,
                    onDismissLimitActionFeedback = cb.onDismissLimitActionFeedback,
                    onOpenBuildDeliverSheet = cb.onOpenBuildDeliverSheet,
                    onDismissBuildDeliverSheet = cb.onDismissBuildDeliverSheet,
                    onTriggerRemoteBuild = cb.onTriggerRemoteBuild,
                    onTapInstallBuild = cb.onTapInstallBuild,
                    onSetAlertsEnabled = cb.onSetAlertsEnabled,
                    onRequestNotificationPermissionPrompt = cb.onRequestNotificationPermissionPrompt,
                    onOpenNotificationSettings = cb.onOpenNotificationSettings,
                    onSetAlertChannelEnabled = cb.onSetAlertChannelEnabled,
                    onUpdateQuietHours = cb.onUpdateQuietHours,
                    onSetBackgroundSyncEnabled = cb.onSetBackgroundSyncEnabled,
                    onOpenBatterySettings = cb.onOpenBatterySettings,
                    onOpenLiveSessions = cb.onOpenLiveSessions,
                    onCloseLiveSessions = cb.onCloseLiveSessions,
                    onRefreshLiveSessions = cb.onRefreshLiveSessions,
                    onSelectLiveSessionsFilter = cb.onSelectLiveSessionsFilter,
                    onUpdateLiveSessionsSearch = cb.onUpdateLiveSessionsSearch,
                    onAttachDesktopSession = cb.onAttachDesktopSession,
                    onDetachLocalSessionView = cb.onDetachLocalSessionView,
                    onOpenSessionLauncher = cb.onOpenSessionLauncher,
                    onDismissSessionLauncher = cb.onDismissSessionLauncher,
                    onSelectLauncherRuntime = cb.onSelectLauncherRuntime,
                    onSelectLauncherPreset = cb.onSelectLauncherPreset,
                    onLauncherPromptChange = cb.onLauncherPromptChange,
                    onInvokeLauncherVoice = cb.onInvokeLauncherVoice,
                    onSubmitSessionLaunch = cb.onSubmitSessionLaunch,
                    onDismissSessionsFeedback = cb.onDismissSessionsFeedback,
                    onSelectSessionViewMode = cb.onSelectSessionViewMode,
                    onToggleSessionToolCall = cb.onToggleSessionToolCall,
                    onSessionScrolledUp = cb.onSessionScrolledUp,
                    onSessionReachedBottom = cb.onSessionReachedBottom,
                    onJumpSessionToLatest = cb.onJumpSessionToLatest,
                    onSessionReplyDraftChange = cb.onSessionReplyDraftChange,
                    onSendSessionReply = cb.onSendSessionReply,
                    onInvokeSessionReplyVoice = cb.onInvokeSessionReplyVoice,
                    onSendSessionQuickChip = cb.onSendSessionQuickChip,
                    onSendSessionSpecialKey = cb.onSendSessionSpecialKey,
                    onInterruptSession = cb.onInterruptSession,
                    onRequestStopSession = cb.onRequestStopSession,
                    onConfirmStopSession = cb.onConfirmStopSession,
                    onCancelStopSession = cb.onCancelStopSession,
                    onDismissSessionInteractiveFeedback = cb.onDismissSessionInteractiveFeedback,
                    onOpenSkillScriptRunner = cb.onOpenSkillScriptRunner,
                    onCloseSkillScriptRunner = cb.onCloseSkillScriptRunner,
                    onRefreshSkillScriptCatalog = cb.onRefreshSkillScriptCatalog,
                    onSelectRunnerFilter = cb.onSelectRunnerFilter,
                    onUpdateRunnerSearch = cb.onUpdateRunnerSearch,
                    onSelectRunnerItem = cb.onSelectRunnerItem,
                    onDismissRunnerDraft = cb.onDismissRunnerDraft,
                    onUpdateRunnerDraftProject = cb.onUpdateRunnerDraftProject,
                    onUpdateRunnerDraftTicket = cb.onUpdateRunnerDraftTicket,
                    onUpdateRunnerDraftParameter = cb.onUpdateRunnerDraftParameter,
                    onSubmitRunnerDraft = cb.onSubmitRunnerDraft,
                    onConfirmRunnerDoubleStepOne = cb.onConfirmRunnerDoubleStepOne,
                    onConfirmRunnerDoubleStepTwo = cb.onConfirmRunnerDoubleStepTwo,
                    onDismissRunnerDoubleConfirm = cb.onDismissRunnerDoubleConfirm,
                    onDismissRunnerFeedback = cb.onDismissRunnerFeedback,
                    onOpenTestLab = cb.onOpenTestLab,
                    onCloseTestLab = cb.onCloseTestLab,
                    onRefreshTestLab = cb.onRefreshTestLab,
                    onSelectTestLabFilter = cb.onSelectTestLabFilter,
                    onUpdateTestLabSearch = cb.onUpdateTestLabSearch,
                    onSelectTestLabTarget = cb.onSelectTestLabTarget,
                    onToggleTestLabOwnerHold = { target -> viewModel.toggleTestLabOwnerHold(target) },
                    onWakeTestLabStage = cb.onWakeTestLabStage,
                    onSleepTestLabStage = cb.onSleepTestLabStage,
                    onCaptureTestLabScreenshot = cb.onCaptureTestLabScreenshot,
                    onRefreshActiveTestLabScreenshot = cb.onRefreshActiveTestLabScreenshot,
                    onDismissTestLabScreenshot = cb.onDismissTestLabScreenshot,
                    onUpdateTestLabScreenshotTransform = cb.onUpdateTestLabScreenshotTransform,
                    onToggleTestLabScreenshotDoubleTap = cb.onToggleTestLabScreenshotDoubleTap,
                    onResetTestLabScreenshotZoom = cb.onResetTestLabScreenshotZoom,
                    onStepTestLabScreenshotZoom = cb.onStepTestLabScreenshotZoom,
                    onDismissTestLabFeedback = cb.onDismissTestLabFeedback,
                    onChooseShareNewTask = cb.onChooseShareNewTask,
                    onChooseShareAttachToActiveTest = cb.onChooseShareAttachToActiveTest,
                    onBackToShareChooser = cb.onBackToShareChooser,
                    onSelectShareImage = cb.onSelectShareImage,
                    onUpdateShareTaskProjectKey = cb.onUpdateShareTaskProjectKey,
                    onUpdateShareTaskText = cb.onUpdateShareTaskText,
                    onSubmitShareNewTask = cb.onSubmitShareNewTask,
                    onSelectShareActiveTest = cb.onSelectShareActiveTest,
                    onDismissShareChooser = cb.onDismissShareChooser,
                    onSelectDeviceTestDecision = cb.onSelectDeviceTestDecision,
                    onUpdateDeviceTestNote = cb.onUpdateDeviceTestNote,
                    onStartDeviceTestInlineDictation = cb.onStartDeviceTestInlineDictation,
                    onLaunchDeviceTestPhotoPicker = cb.onLaunchDeviceTestPhotoPicker,
                    onRemoveDeviceTestScreenshot = cb.onRemoveDeviceTestScreenshot,
                    onSubmitDeviceTestSignOff = cb.onSubmitDeviceTestSignOff,
                    onDismissDeviceTestSignOffSheet = cb.onDismissDeviceTestSignOffSheet,
                    onSelectVoiceLanguage = cb.onSelectVoiceLanguage,
                    onStartVoiceRecording = cb.onStartVoiceRecording,
                    onPauseVoiceRecording = cb.onPauseVoiceRecording,
                    onResumeVoiceRecording = cb.onResumeVoiceRecording,
                    onFinishVoiceRecording = cb.onFinishVoiceRecording,
                    onCancelVoiceRecording = cb.onCancelVoiceRecording,
                    onPollVoiceMeterTick = cb.onPollVoiceMeterTick,
                    onVoiceEditableTextChange = cb.onVoiceEditableTextChange,
                    onSelectVoiceProjectOverride = cb.onSelectVoiceProjectOverride,
                    onSelectVoiceTaskTypeOverride = cb.onSelectVoiceTaskTypeOverride,
                    onToggleVoicePin = cb.onToggleVoicePin,
                    onOpenVoiceAppSettings = cb.onOpenVoiceAppSettings,
                    onSubmitVoiceTask = cb.onSubmitVoiceTask,
                    onConfirmVoiceInlineInsert = cb.onConfirmVoiceInlineInsert,
                    onFlushVoiceQueue = cb.onFlushVoiceQueue,
                    onDismissVoiceCapture = cb.onDismissVoiceCapture,
                    onTickVoiceUndoWindow = cb.onTickVoiceUndoWindow,
                    onUndoPendingVoiceSend = cb.onUndoPendingVoiceSend,
                    onEditPendingVoiceSend = cb.onEditPendingVoiceSend,
                    onSendVoiceNowFromUndo = cb.onSendVoiceNowFromUndo,
                    onSetVoiceUndoWindowSeconds = cb.onSetVoiceUndoWindowSeconds,
                    onTapVoiceDeliveryConfirmation = cb.onTapVoiceDeliveryConfirmation,
                    onDismissVoiceDeliveryConfirmation = cb.onDismissVoiceDeliveryConfirmation,
                    onDismissVoiceDeliveryStatusSheet = cb.onDismissVoiceDeliveryStatusSheet,
                    onOpenTriageDeck = cb.onOpenTriageDeck,
                    onCloseTriageDeck = cb.onCloseTriageDeck,
                    onRefreshTriageDeck = cb.onRefreshTriageDeck,
                    onSelectTriageTab = cb.onSelectTriageTab,
                    onSelectTriageProjectFilter = cb.onSelectTriageProjectFilter,
                    onRequestApproveSpec = cb.onRequestApproveSpec,
                    onConfirmApproveSpec = cb.onConfirmApproveSpec,
                    onOpenRequestChangesSheet = cb.onOpenRequestChangesSheet,
                    onUpdateRequestChangesText = cb.onUpdateRequestChangesText,
                    onSubmitRequestChanges = cb.onSubmitRequestChanges,
                    onOpenRejectSpecSheet = cb.onOpenRejectSpecSheet,
                    onUpdateRejectReasonText = cb.onUpdateRejectReasonText,
                    onSubmitRejectSpec = cb.onSubmitRejectSpec,
                    onAnswerTriageQuestion = cb.onAnswerTriageQuestion,
                    onOpenOwnerActionDoneSheet = cb.onOpenOwnerActionDoneSheet,
                    onUpdateOwnerActionObservedText = cb.onUpdateOwnerActionObservedText,
                    onSubmitOwnerActionDone = cb.onSubmitOwnerActionDone,
                    onDeferOwnerAction = cb.onDeferOwnerAction,
                    onStartTriageInlineDictation = cb.onStartTriageInlineDictation,
                    onDismissTriageSheet = cb.onDismissTriageSheet,
                    onDismissTriageFeedback = cb.onDismissTriageFeedback,
                    onSelectDeviceTestPlatform = cb.onSelectDeviceTestPlatform,
                    onOpenDeviceTestSignOff = cb.onOpenDeviceTestSignOff,
                    onFlushOfflineDeviceTests = cb.onFlushOfflineDeviceTests,
                    onDismissDeviceTestFeedback = cb.onDismissDeviceTestFeedback,
                    onOpenSpecReader = cb.onOpenSpecReader,
                    onCloseSpecReader = cb.onCloseSpecReader,
                    onRefreshSpecReader = cb.onRefreshSpecReader,
                    onOpenSpecImageLightbox = cb.onOpenSpecImageLightbox,
                    onUpdateSpecImageTransform = cb.onUpdateSpecImageTransform,
                    onDoubleTapSpecImageZoom = cb.onDoubleTapSpecImageZoom,
                    onResetSpecImageZoom = cb.onResetSpecImageZoom,
                    onCloseSpecImageLightbox = cb.onCloseSpecImageLightbox,
                    onToggleSpecVoiceClip = cb.onToggleSpecVoiceClip,
                    onSeekSpecVoice = cb.onSeekSpecVoice,
                    onPollSpecVoiceProgress = cb.onPollSpecVoiceProgress,
                    onReleaseSpecReaderMedia = cb.onReleaseSpecReaderMedia,
                    onCloseReportReader = cb.onCloseReportReader,
                    onSelectReportKind = cb.onSelectReportKind,
                    onRefreshReportReader = cb.onRefreshReportReader,
                    qrScanner = qrScanner,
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
