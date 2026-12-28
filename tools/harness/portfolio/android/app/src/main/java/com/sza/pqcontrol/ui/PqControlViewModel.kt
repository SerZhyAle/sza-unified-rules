package com.sza.pqcontrol.ui

import com.sza.pqcontrol.R
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.sza.pqcontrol.data.bridge.BridgeConnectionManager
import com.sza.pqcontrol.data.bridge.PairingFlowResult
import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.data.cache.PortfolioSnapshotCache
import com.sza.pqcontrol.data.lab.BridgeConnectionTestLabTransport
import com.sza.pqcontrol.data.lab.TestLabRepository
import com.sza.pqcontrol.data.lab.TestLabTransport
import com.sza.pqcontrol.data.prefs.AppPreferencesStore
import com.sza.pqcontrol.data.prefs.ThemeMode
import com.sza.pqcontrol.data.prefs.UiSizeProfile
import com.sza.pqcontrol.data.queue.OfflineCaptureQueueStore
import com.sza.pqcontrol.data.runner.BridgeConnectionRunnerTransport
import com.sza.pqcontrol.data.runner.SkillScriptRunnerRepository
import com.sza.pqcontrol.data.runner.SkillScriptRunnerTransport
import com.sza.pqcontrol.data.sessions.BridgeConnectionSessionsTransport
import com.sza.pqcontrol.data.sessions.RemoteSessionsRepository
import com.sza.pqcontrol.data.sessions.RemoteSessionsTransport
import com.sza.pqcontrol.domain.build.ApkInstallLaunchDecision
import com.sza.pqcontrol.domain.build.BridgeChunkedApkDownloader
import com.sza.pqcontrol.domain.build.BuildReadyEvent
import com.sza.pqcontrol.domain.build.BuildReadyEventListener
import com.sza.pqcontrol.domain.build.RemoteBuildCommandGateway
import com.sza.pqcontrol.domain.build.RemoteBuildController
import com.sza.pqcontrol.domain.build.RemoteBuildSessionState
import com.sza.pqcontrol.domain.lab.LabTargetFilter
import com.sza.pqcontrol.domain.lab.LabTargetItem
import com.sza.pqcontrol.domain.lab.TestLabController
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.lab.TestLabPanelState
import com.sza.pqcontrol.reader.AtomicFileTriageAndReaderCacheStore
import com.sza.pqcontrol.reader.MobileReportKind
import com.sza.pqcontrol.reader.NoOpVoicePlaybackEngine
import com.sza.pqcontrol.reader.TicketAttachmentDescriptor
import com.sza.pqcontrol.reader.TriageAndReaderCacheStore
import com.sza.pqcontrol.reader.VoicePlaybackEngine
import com.sza.pqcontrol.share.RawShareIntentData
import com.sza.pqcontrol.share.ShareChooserUiState
import com.sza.pqcontrol.share.ShareParseResult
import com.sza.pqcontrol.triage.AtomicFileOfflineDeviceTestQueueStore
import com.sza.pqcontrol.triage.BridgeConnectionTriageTransport
import com.sza.pqcontrol.triage.DeviceTestCard
import com.sza.pqcontrol.triage.DeviceTestDecisionKind
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.triage.ManualTestPlatformKind
import com.sza.pqcontrol.triage.OfflineDeviceTestQueueStore
import com.sza.pqcontrol.triage.OwnerActionCard
import com.sza.pqcontrol.triage.QuizOptionCard
import com.sza.pqcontrol.triage.SharedQuizQuestionGroup
import com.sza.pqcontrol.triage.SpecApprovalCard
import com.sza.pqcontrol.triage.TriageBridgeRepository
import com.sza.pqcontrol.triage.TriageCommandTransport
import com.sza.pqcontrol.triage.TriageDecisionResult
import com.sza.pqcontrol.triage.TriageTabKind
import com.sza.pqcontrol.triage.UnavailableInlineVoiceDictationSeam
import com.sza.pqcontrol.ui.reader.MobileReportReaderController
import com.sza.pqcontrol.ui.reader.SpecReaderController
import com.sza.pqcontrol.ui.share.ShareIntentFlowController
import com.sza.pqcontrol.ui.triage.DeviceTestSignOffController
import com.sza.pqcontrol.ui.triage.DeviceTestsTabUiState
import com.sza.pqcontrol.ui.triage.TriageDeckController
import com.sza.pqcontrol.domain.limits.ProviderLimitActionFeedback
import com.sza.pqcontrol.domain.limits.ProviderLimitsActionController
import com.sza.pqcontrol.domain.limits.ProviderLimitsProjector
import com.sza.pqcontrol.domain.model.BridgeProfile
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.ConnectionStatus
import com.sza.pqcontrol.domain.model.OfflineBannerStateResolver
import com.sza.pqcontrol.domain.model.PairingPayload
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.ProviderLimitHold
import com.sza.pqcontrol.domain.model.toConnectionStatus
import com.sza.pqcontrol.domain.notifications.AlertChannel
import com.sza.pqcontrol.domain.notifications.AlertClassifier
import com.sza.pqcontrol.domain.notifications.AlertDeduplicationStore
import com.sza.pqcontrol.domain.notifications.AlertDeepLink
import com.sza.pqcontrol.domain.notifications.AlertIntentContract
import com.sza.pqcontrol.domain.notifications.InMemoryAlertDeduplicationStore
import com.sza.pqcontrol.domain.notifications.InMemorySyncBackoffStore
import com.sza.pqcontrol.domain.notifications.NotificationPermissionDecision
import com.sza.pqcontrol.domain.notifications.NotificationPermissionPolicy
import com.sza.pqcontrol.domain.notifications.NotificationPermissionTrigger
import com.sza.pqcontrol.domain.notifications.NotificationPoster
import com.sza.pqcontrol.domain.notifications.NotificationSettings
import com.sza.pqcontrol.domain.notifications.QuietHoursConfig
import com.sza.pqcontrol.domain.notifications.SmartNotificationDispatcher
import com.sza.pqcontrol.domain.notifications.SyncBackoffState
import com.sza.pqcontrol.domain.notifications.SyncBackoffStore
import com.sza.pqcontrol.domain.projects.BridgeCommandDispatcher
import com.sza.pqcontrol.domain.projects.ProjectDirectoryQuery
import com.sza.pqcontrol.domain.projects.ProjectListFilter
import com.sza.pqcontrol.domain.projects.ProjectListSort
import com.sza.pqcontrol.domain.projects.SteeringFeedbackTone
import com.sza.pqcontrol.domain.projects.TicketSteeringAction
import com.sza.pqcontrol.domain.projects.TicketSteeringController
import com.sza.pqcontrol.domain.projects.TicketSteeringFeedback
import com.sza.pqcontrol.domain.runner.GuidedRunnerPanelState
import com.sza.pqcontrol.domain.runner.RunnerFilter
import com.sza.pqcontrol.domain.runner.SkillOrScriptCatalogItem
import com.sza.pqcontrol.domain.runner.SkillScriptRunnerController
import com.sza.pqcontrol.domain.sessions.InteractiveSessionController
import com.sza.pqcontrol.domain.sessions.InteractiveSessionsUiState
import com.sza.pqcontrol.domain.sessions.LiveSessionsFilter
import com.sza.pqcontrol.domain.sessions.LiveSessionsPanelState
import com.sza.pqcontrol.domain.sessions.RemoteAgentRuntime
import com.sza.pqcontrol.domain.sessions.RemoteSessionSpecialKey
import com.sza.pqcontrol.domain.sessions.SessionChatItem
import com.sza.pqcontrol.domain.sessions.SessionLauncherController
import com.sza.pqcontrol.domain.sessions.SessionViewMode
import com.sza.pqcontrol.domain.sessions.SessionWorkflowPreset
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.domain.workers.ForceKillGuard
import com.sza.pqcontrol.domain.workers.ForceKillStep
import com.sza.pqcontrol.domain.workers.LiveWorkerFeedState
import com.sza.pqcontrol.domain.workers.LiveWorkerFeedStore
import com.sza.pqcontrol.domain.workers.WorkerBridgeCommandDispatcher
import com.sza.pqcontrol.domain.workers.WorkerSteeringController
import com.sza.pqcontrol.domain.workers.WorkerSteeringFeedback
import com.sza.pqcontrol.domain.workers.WorkerSteeringFeedbackTone
import com.sza.pqcontrol.triage.InlineDictationRequest
import com.sza.pqcontrol.triage.InlineDictationResult
import com.sza.pqcontrol.domain.voice.SpeechTranscriptionEngine
import com.sza.pqcontrol.domain.voice.VoiceAudioRecorderEngine
import com.sza.pqcontrol.domain.voice.VoiceCaptureController
import com.sza.pqcontrol.domain.voice.VoiceCaptureSessionState
import com.sza.pqcontrol.domain.voice.VoiceDeliveryConfirmation
import com.sza.pqcontrol.domain.voice.VoiceDeliveryConfirmationPresenter
import com.sza.pqcontrol.domain.voice.VoiceDeliveryReconciler
import com.sza.pqcontrol.domain.voice.VoiceDeliveryTapTarget
import com.sza.pqcontrol.domain.voice.VoiceEntryIntentContract
import com.sza.pqcontrol.domain.voice.VoiceEntrySource
import com.sza.pqcontrol.domain.voice.VoiceLanguage
import com.sza.pqcontrol.domain.voice.VoiceProjectRegistryEntry
import com.sza.pqcontrol.domain.voice.VoiceRoutingHintAnalyzer
import com.sza.pqcontrol.domain.voice.VoiceTaskDeliveryCoordinator
import com.sza.pqcontrol.domain.voice.VoiceTaskType
import com.sza.pqcontrol.domain.voice.VoiceUndoWindowConfig
import com.sza.pqcontrol.ui.home.HomeSteeringController
import com.sza.pqcontrol.ui.home.SteeringAction
import com.sza.pqcontrol.ui.home.SteeringCommandGateway
import com.sza.pqcontrol.ui.home.SteeringRuntimeState
import com.sza.pqcontrol.ui.home.StopConfirmationState
import com.sza.pqcontrol.ui.shell.PqControlUiState
import com.sza.pqcontrol.ui.shell.PqDestination
import com.sza.pqcontrol.ui.shell.PqExtensionSeams
import com.sza.pqcontrol.ui.shell.TriageSuiteUiState
import com.sza.pqcontrol.ui.shell.VoiceCaptureSeam
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.withContext
import kotlinx.coroutines.launch
import java.io.File
import java.util.UUID

class PqControlViewModel(
    private val snapshotCache: PortfolioSnapshotCache,
    private val captureQueue: OfflineCaptureQueueStore,
    private val preferencesStore: AppPreferencesStore,
    private val deviceDisplayName: String,
    private val appText: AppText,
    private val bridgeManager: BridgeConnectionManager? = null,
    remoteBuildCacheRoot: File? = null,
    buildReadyListener: BuildReadyEventListener? = null,
    private val alertDeduplicationStore: AlertDeduplicationStore = InMemoryAlertDeduplicationStore(),
    private val notificationPoster: NotificationPoster = NotificationPoster { false },
    private val syncBackoffStore: SyncBackoffStore = InMemorySyncBackoffStore(),
    private val initialHasNotificationPermission: Boolean = true,
    private val onBackgroundSyncScheduleChanged: (
        isPaired: Boolean,
        isRevoked: Boolean,
        settings: NotificationSettings,
        backoffState: SyncBackoffState,
    ) -> Unit = { _, _, _, _ -> },
    private val triageCacheStore: TriageAndReaderCacheStore? = null,
    private val deviceTestQueueStore: OfflineDeviceTestQueueStore? = null,
    private val shareStorageDir: File? = null,
    private val screenshotCompressor: ((sourceBytes: ByteArray, maxBytes: Int) -> ByteArray?)? = null,
    private val inlineVoiceDictationSeam: InlineVoiceDictationSeam = UnavailableInlineVoiceDictationSeam,
    private val voiceAudioRecorder: VoiceAudioRecorderEngine? = null,
    private val speechTranscriptionEngine: SpeechTranscriptionEngine? = null,
    private val voiceClipsDir: File? = null,
    private val driveInboxRoot: File? = null,
    private val onVoiceQueueFlushRequested: () -> Unit = {},
    private val readerVoiceEngine: VoicePlaybackEngine = NoOpVoicePlaybackEngine,
    private val onVoiceDeliveryConfirmed: (VoiceDeliveryConfirmation) -> Unit = {},
) : ViewModel() {
    private val destinationFlow = MutableStateFlow(PqDestination.HOME)
    private val selectedProjectFlow = MutableStateFlow<String?>(null)
    private val captureMessageFlow = MutableStateFlow<String?>(null)
    private val showPairingDialogFlow = MutableStateFlow(false)
    private val pairingInProgressFlow = MutableStateFlow(false)
    private val pairingErrorFlow = MutableStateFlow<String?>(null)
    private val projectQueryFlow = MutableStateFlow(ProjectDirectoryQuery())
    private val isQueueDetailOpenFlow = MutableStateFlow(false)
    private val steeringBusyTicketFlow = MutableStateFlow<String?>(null)
    private val steeringFeedbackFlow = MutableStateFlow<TicketSteeringFeedback?>(null)
    private val queueLoadingMoreProjectFlow = MutableStateFlow<String?>(null)
    private val queueSectionFiltersByProjectFlow = MutableStateFlow<Map<String, String>>(emptyMap())
    private val queueSearchQueriesByProjectFlow = MutableStateFlow<Map<String, String>>(emptyMap())
    private var activeQueueLoadingSeq = 0L
    private val homeSteeringNoticeFlow = MutableStateFlow<Pair<String, Boolean>?>(null)
    private val workerFeedStore = LiveWorkerFeedStore(appText)
    private val workerFeedStateFlow = MutableStateFlow(LiveWorkerFeedState())
    private val stopAfterPassSlotsFlow = MutableStateFlow<Set<String>>(emptySet())
    private val forceKillStepFlow = MutableStateFlow<ForceKillStep>(ForceKillStep.Idle)
    private val workerSteeringBusySlotFlow = MutableStateFlow<String?>(null)
    private val workerSteeringFeedbackFlow = MutableStateFlow<WorkerSteeringFeedback?>(null)
    private val limitActionBusyPoolKeyFlow = MutableStateFlow<String?>(null)
    private val limitActionFeedbackFlow = MutableStateFlow<ProviderLimitActionFeedback?>(null)
    private val _installLaunchRequests = MutableSharedFlow<ApkInstallLaunchDecision>(extraBufferCapacity = 8)
    val installLaunchRequests: SharedFlow<ApkInstallLaunchDecision> = _installLaunchRequests.asSharedFlow()

    private val _notificationPermissionRequests =
        MutableSharedFlow<NotificationPermissionDecision.RequestRuntimePermission>(extraBufferCapacity = 4)
    val notificationPermissionRequests: SharedFlow<NotificationPermissionDecision.RequestRuntimePermission> =
        _notificationPermissionRequests.asSharedFlow()

    private val _voicePermissionRequests = MutableSharedFlow<Unit>(extraBufferCapacity = 4)
    val voicePermissionRequests: SharedFlow<Unit> = _voicePermissionRequests.asSharedFlow()

    private val voiceDeliveryConfirmationFlow = MutableStateFlow<VoiceDeliveryConfirmation?>(null)
    private val showVoiceDeliveryStatusSheetFlow = MutableStateFlow(false)
    private val highlightedVoicePacketIdFlow = MutableStateFlow<String?>(null)
    private var latestVoiceUndoSeconds: Int = VoiceUndoWindowConfig.DEFAULT_SECONDS

    private val projectsJsonRegistryFlow = MutableStateFlow<List<VoiceProjectRegistryEntry>>(emptyList())
    private val voiceDeliveryReconciler = VoiceDeliveryReconciler(captureQueue)

    private val voiceDeliveryCoordinator: VoiceTaskDeliveryCoordinator = VoiceTaskDeliveryCoordinator(
        queueStore = captureQueue,
        appText = appText,
        directTransport = bridgeManager,
        onEnqueueBackgroundFlush = onVoiceQueueFlushRequested,
    )

    val voiceCaptureController: VoiceCaptureController? = if (voiceAudioRecorder != null && speechTranscriptionEngine != null) {
        VoiceCaptureController(
            recorder = voiceAudioRecorder,
            stt = speechTranscriptionEngine,
            appText = appText,
            clipsDirectory = voiceClipsDir ?: File(System.getProperty("java.io.tmpdir") ?: ".", "pqcontrol_voice_clips"),
            deliveryCoordinator = voiceDeliveryCoordinator,
            registryProvider = {
                val bridgeEntries = VoiceRoutingHintAnalyzer.fromPortfolioProjects(
                    snapshotCache.state.value.snapshot?.projects.orEmpty(),
                )
                VoiceRoutingHintAnalyzer.mergeRegistries(projectsJsonRegistryFlow.value, bridgeEntries)
            },
            onRequestRecordAudioPermission = {
                _voicePermissionRequests.tryEmit(Unit)
            },
        )
    } else {
        null
    }

    private val fallbackVoiceStateFlow = MutableStateFlow(VoiceCaptureSessionState())

    val appInlineVoiceDictationSeam: InlineVoiceDictationSeam = object : InlineVoiceDictationSeam {
        override val isAvailable: Boolean
            get() = inlineVoiceDictationSeam.isAvailable || voiceCaptureController != null

        override fun startDictation(
            request: InlineDictationRequest,
            onResult: (InlineDictationResult) -> Unit,
        ) {
            if (inlineVoiceDictationSeam.isAvailable) {
                inlineVoiceDictationSeam.startDictation(request, onResult)
                return
            }
            val controller = voiceCaptureController
            if (controller == null) {
                onResult(
                    com.sza.pqcontrol.triage.InlineDictationResult.Unavailable(appText.get(R.string.tr_dictation_unavailable)),
                )
                return
            }
            controller.openInlineDictation(
                fieldLabel = request.fieldLabel,
                existingText = request.existingText,
                projectKey = request.projectKey,
                ticketId = request.ticketId,
                onTranscript = { text, langTag ->
                    onResult(InlineDictationResult.Transcript(text = text, languageTag = langTag))
                },
                onCancelled = {
                    onResult(InlineDictationResult.Cancelled)
                },
                onUnavailable = { reason, permissionDenied ->
                    onResult(InlineDictationResult.Unavailable(reason = reason, permissionDenied = permissionDenied))
                },
            )
        }
    }

    val appVoiceCaptureSeam: VoiceCaptureSeam = object : VoiceCaptureSeam {
        override val isAvailable: Boolean
            get() = voiceCaptureController != null

        override val supportsInlineDictation: Boolean
            get() = voiceCaptureController != null

        override fun openVoiceCapture(preselectedProject: String?) {
            voiceCaptureController?.openTaskCapture(preselectedProject)
        }

        override fun dictateInlinePrompt(
            projectKey: String?,
            ticketId: String?,
            existingText: String,
            onTranscript: (String) -> Unit,
        ) {
            voiceCaptureController?.openInlineDictation(
                fieldLabel = appText.get(R.string.session_prompt_field_label),
                existingText = existingText,
                projectKey = projectKey,
                ticketId = ticketId,
                onTranscript = { text, _ -> onTranscript(text) },
            )
        }
    }

    private val hasNotificationPermissionFlow = MutableStateFlow(initialHasNotificationPermission)
    private val notificationPermissionDeniedGuidanceFlow = MutableStateFlow<String?>(null)
    private val syncBackoffFlow = MutableStateFlow(syncBackoffStore.load())
    private val lastAlertRouteNoticeFlow = MutableStateFlow<String?>(null)
    private var latestNotificationSettings: NotificationSettings = NotificationSettings()
    private var lastObservedSnapshotForAlerts: PortfolioSnapshot? = null
    private val alertDispatcher = SmartNotificationDispatcher(
        dedupStore = alertDeduplicationStore,
        poster = notificationPoster,
    )

    private val combinedBuildReadyListener = BuildReadyEventListener { event ->
        buildReadyListener?.onBuildReady(event)
        val candidate = AlertClassifier.classifyBuildReady(event, appText)
        alertDispatcher.dispatch(
            candidates = listOf(candidate),
            settings = latestNotificationSettings,
            hasPermission = hasNotificationPermissionFlow.value,
            nowEpochMs = System.currentTimeMillis(),
        )
    }

    private val remoteBuildGateway: RemoteBuildCommandGateway = bridgeManager?.let { manager ->
        RemoteBuildCommandGateway { verb, args -> manager.sendCommand(verb, args) }
    } ?: RemoteBuildCommandGateway { _, _ ->
        com.sza.pqcontrol.domain.model.BridgeCommandOutcome.Offline(
            reason = com.sza.pqcontrol.domain.model.OfflineReason.UNPAIRED,
            detail = appText.get(R.string.vm_pair_before_builds),
        )
    }

    private val remoteBuildController: RemoteBuildController = RemoteBuildController(
        gateway = remoteBuildGateway,
        downloader = BridgeChunkedApkDownloader(remoteBuildGateway, appText),
        cacheRootDir = remoteBuildCacheRoot ?: File(System.getProperty("java.io.tmpdir") ?: ".", "pqcontrol_builds"),
        buildReadyListener = combinedBuildReadyListener,
        appText = appText,
    )

    val buildReadyEvents: SharedFlow<BuildReadyEvent> = remoteBuildController.buildReadyEvents

    private val workerDispatcher: WorkerBridgeCommandDispatcher? = bridgeManager?.let { manager ->
        WorkerBridgeCommandDispatcher { verb, args, doubleConfirmation ->
            manager.sendCommand(verb, args, doubleConfirmation)
        }
    }

    private val workerSteeringController: WorkerSteeringController? = workerDispatcher?.let { dispatcher ->
        WorkerSteeringController(dispatcher = dispatcher, appText = appText)
    }

    private val limitsActionController: ProviderLimitsActionController? = workerDispatcher?.let { dispatcher ->
        ProviderLimitsActionController(
            dispatcher = dispatcher,
            snapshotCache = snapshotCache,
            appText = appText,
        )
    }

    private val steeringController: TicketSteeringController? = bridgeManager?.let { manager ->
        TicketSteeringController(
            dispatcher = BridgeCommandDispatcher { verb, args -> manager.sendCommand(verb, args) },
            snapshotCache = snapshotCache,
            appText = appText,
        )
    }

    private val homeSteeringController: HomeSteeringController = HomeSteeringController(
        gateway = bridgeManager?.let { manager ->
            SteeringCommandGateway { verb, args -> manager.sendCommand(verb, args) }
        } ?: SteeringCommandGateway { _, _ ->
            com.sza.pqcontrol.domain.model.BridgeCommandOutcome.Offline(
                reason = com.sza.pqcontrol.domain.model.OfflineReason.UNPAIRED,
                detail = appText.get(R.string.vm_pair_before_steering),
            )
        },
        snapshotCache = snapshotCache,
        appText = appText,
    )

    private val fallbackConnectionState = MutableStateFlow<ConnectionState>(ConnectionState.Unpaired)
    private val connectionStateFlow: StateFlow<ConnectionState> =
        bridgeManager?.connectionState ?: fallbackConnectionState
    private val fallbackProfileFlow = MutableStateFlow<BridgeProfile?>(null)
    private val pairedProfileFlow: StateFlow<BridgeProfile?> =
        bridgeManager?.profile ?: fallbackProfileFlow
    private val fallbackStreamEvents = MutableSharedFlow<WireStreamEvent>(extraBufferCapacity = 16)

    private val remoteSessionsTransport: RemoteSessionsTransport = bridgeManager?.let { manager ->
        BridgeConnectionSessionsTransport(manager)
    } ?: object : RemoteSessionsTransport {
        override val connectionState: StateFlow<ConnectionState> = fallbackConnectionState
        override val streamEvents: SharedFlow<WireStreamEvent> = fallbackStreamEvents.asSharedFlow()
        override val isOnline: Boolean = false

        override suspend fun sendCommand(
            verb: String,
            args: Map<String, String>,
        ): com.sza.pqcontrol.domain.model.BridgeCommandOutcome =
            com.sza.pqcontrol.domain.model.BridgeCommandOutcome.Offline(
                reason = com.sza.pqcontrol.domain.model.OfflineReason.UNPAIRED,
                detail = appText.get(R.string.vm_pair_before_sessions),
            )
    }

    val remoteSessionsRepository: RemoteSessionsRepository = RemoteSessionsRepository(
        transport = remoteSessionsTransport,
        text = appText,
    )

    private val sessionLauncherController: SessionLauncherController = SessionLauncherController(
        repository = remoteSessionsRepository,
        isOnlineProvider = { connectionStateFlow.value is ConnectionState.Connected },
        text = appText,
    )

    val interactiveSessionController: InteractiveSessionController = InteractiveSessionController(
        repository = remoteSessionsRepository,
        isOnlineProvider = { connectionStateFlow.value is ConnectionState.Connected },
        text = appText,
        onTriggerBridgeReconnect = { bridgeManager?.triggerReconnect() },
    )

    private val runnerTransport: SkillScriptRunnerTransport = bridgeManager?.let { manager ->
        BridgeConnectionRunnerTransport(manager)
    } ?: object : SkillScriptRunnerTransport {
        override val connectionState: StateFlow<ConnectionState> = fallbackConnectionState
        override val streamEvents: SharedFlow<WireStreamEvent> = fallbackStreamEvents.asSharedFlow()
        override val isOnline: Boolean = false

        override suspend fun sendCommand(
            verb: String,
            args: Map<String, String>,
            doubleConfirmation: com.sza.pqcontrol.domain.model.DoubleConfirmationProof?,
        ): com.sza.pqcontrol.domain.model.BridgeCommandOutcome =
            com.sza.pqcontrol.domain.model.BridgeCommandOutcome.Offline(
                reason = com.sza.pqcontrol.domain.model.OfflineReason.UNPAIRED,
                detail = appText.get(R.string.vm_pair_before_runner),
            )
    }

    val skillScriptRunnerRepository: SkillScriptRunnerRepository = SkillScriptRunnerRepository(
        transport = runnerTransport,
        text = appText,
    )

    private val skillScriptRunnerController: SkillScriptRunnerController = SkillScriptRunnerController(
        repository = skillScriptRunnerRepository,
        isOnlineProvider = { connectionStateFlow.value is ConnectionState.Connected },
        text = appText,
    )

    private val testLabTransport: TestLabTransport = bridgeManager?.let { manager ->
        BridgeConnectionTestLabTransport(manager)
    } ?: object : TestLabTransport {
        override val connectionState: StateFlow<ConnectionState> = fallbackConnectionState
        override val isOnline: Boolean = false

        override suspend fun sendCommand(
            verb: String,
            args: Map<String, String>,
        ): com.sza.pqcontrol.domain.model.BridgeCommandOutcome =
            com.sza.pqcontrol.domain.model.BridgeCommandOutcome.Offline(
                reason = com.sza.pqcontrol.domain.model.OfflineReason.UNPAIRED,
                detail = appText.get(R.string.vm_pair_before_test_lab),
            )
    }

    val testLabRepository: TestLabRepository = TestLabRepository(
        transport = testLabTransport,
        appText = appText,
    )

    private val testLabController: TestLabController = TestLabController(
        repository = testLabRepository,
        appText = appText,
        isOnlineProvider = { connectionStateFlow.value is ConnectionState.Connected },
    )

    private val resolvedTriageCacheRoot: File =
        remoteBuildCacheRoot ?: File(System.getProperty("java.io.tmpdir") ?: ".", "pqcontrol_triage")

    private val resolvedTriageCache: TriageAndReaderCacheStore = triageCacheStore
        ?: AtomicFileTriageAndReaderCacheStore(File(resolvedTriageCacheRoot, "triage_reader_cache.json"))

    private val resolvedDeviceTestQueue: OfflineDeviceTestQueueStore = deviceTestQueueStore
        ?: AtomicFileOfflineDeviceTestQueueStore(appText, File(resolvedTriageCacheRoot, "device_test_queue.json"))

    private val resolvedShareStorageDir: File = shareStorageDir
        ?: File(resolvedTriageCacheRoot, "shared_inbox")

    private val triageTransport: TriageCommandTransport = bridgeManager?.let { manager ->
        BridgeConnectionTriageTransport(manager)
    } ?: object : TriageCommandTransport {
        override val connectionState: StateFlow<ConnectionState> = fallbackConnectionState
        override val isOnline: Boolean = false

        override suspend fun sendCommand(
            verb: String,
            args: Map<String, String>,
        ): com.sza.pqcontrol.domain.model.BridgeCommandOutcome =
            com.sza.pqcontrol.domain.model.BridgeCommandOutcome.Offline(
                reason = com.sza.pqcontrol.domain.model.OfflineReason.UNPAIRED,
                detail = appText.get(R.string.vm_pair_before_triage),
            )
    }

    val triageRepository: TriageBridgeRepository = TriageBridgeRepository(appText,
        transport = triageTransport,
        cacheStore = resolvedTriageCache,
        deviceTestQueue = resolvedDeviceTestQueue,
    )

    val triageDeckController: TriageDeckController = TriageDeckController(appText,
        repository = triageRepository,
        voiceDictationSeam = appInlineVoiceDictationSeam,
        initialOnline = connectionStateFlow.value is ConnectionState.Connected,
    )

    val specReaderController: SpecReaderController = SpecReaderController(appText,
        repository = triageRepository,
        voiceEngine = readerVoiceEngine,
        initialOnline = connectionStateFlow.value is ConnectionState.Connected,
    )

    val mobileReportReaderController: MobileReportReaderController = MobileReportReaderController(appText,
        repository = triageRepository,
        initialOnline = connectionStateFlow.value is ConnectionState.Connected,
    )

    private val isTriageDeckOpenFlow = MutableStateFlow(false)
    private val isSpecReaderOpenFlow = MutableStateFlow(false)
    private val isReportReaderOpenFlow = MutableStateFlow(false)

    val deviceTestSignOffController: DeviceTestSignOffController = DeviceTestSignOffController(
        repository = triageRepository,
        deviceTestQueue = resolvedDeviceTestQueue,
        appText = appText,
        voiceDictationSeam = appInlineVoiceDictationSeam,
        screenshotCompressor = screenshotCompressor,
        initialOnline = connectionStateFlow.value is ConnectionState.Connected,
    )

    val shareIntentFlowController: ShareIntentFlowController = ShareIntentFlowController(
        captureQueue = captureQueue,
        shareStorageDir = resolvedShareStorageDir,
        deviceDisplayName = deviceDisplayName,
        appText = appText,
        onNewTaskEnqueued = { packetId, imageCount ->
            val fallbackMsg = if (imageCount > 0) {
                appText.get(R.string.vm_share_queued_with_images, packetId, imageCount)
            } else {
                appText.get(R.string.vm_share_queued, packetId)
            }
            captureMessageFlow.value = fallbackMsg
            val manager = bridgeManager
            if (manager != null && connectionStateFlow.value is ConnectionState.Connected) {
                viewModelScope.launch {
                    manager.flushPendingCapturesNow()
                    captureMessageFlow.value = formatQueuedCaptureStatus(packetId, fallbackMsg)
                }
            } else {
                manager?.triggerReconnect()
            }
        },
        onAttachToDeviceTest = { card, noteText, screenshotBytes, screenshotName ->
            deviceTestSignOffController.openSignOffSheet(
                card = card,
                decision = DeviceTestDecisionKind.FAIL,
                prefilledNote = noteText,
                prefilledScreenshotBytes = screenshotBytes,
                prefilledScreenshotName = screenshotName,
            )
        },
    )

    private data class PairingUiMeta(
        val showDialog: Boolean,
        val inProgress: Boolean,
        val error: String?,
    )

    private val pairingUiFlow = combine(
        showPairingDialogFlow,
        pairingInProgressFlow,
        pairingErrorFlow,
    ) { show, inProgress, error ->
        PairingUiMeta(showDialog = show, inProgress = inProgress, error = error)
    }

    private data class QueuePagingUiMeta(
        val loadingMoreProjectKey: String? = null,
        val sectionFiltersByProject: Map<String, String> = emptyMap(),
        val searchQueriesByProject: Map<String, String> = emptyMap(),
    )

    private val queuePagingUiFlow = combine(
        queueLoadingMoreProjectFlow,
        queueSectionFiltersByProjectFlow,
        queueSearchQueriesByProjectFlow,
    ) { loadingMoreKey, sectionFilters, searchQueries ->
        QueuePagingUiMeta(
            loadingMoreProjectKey = loadingMoreKey,
            sectionFiltersByProject = sectionFilters,
            searchQueriesByProject = searchQueries,
        )
    }

    private data class ProjectsUiMeta(
        val query: ProjectDirectoryQuery,
        val isQueueDetailOpen: Boolean,
        val steeringBusyTicketId: String?,
        val steeringFeedback: TicketSteeringFeedback?,
        val queuePaging: QueuePagingUiMeta,
    )

    private val projectsUiFlow = combine(
        projectQueryFlow,
        isQueueDetailOpenFlow,
        steeringBusyTicketFlow,
        steeringFeedbackFlow,
        queuePagingUiFlow,
    ) { query, detailOpen, busyTicket, feedback, queuePaging ->
        ProjectsUiMeta(
            query = query,
            isQueueDetailOpen = detailOpen,
            steeringBusyTicketId = busyTicket,
            steeringFeedback = feedback,
            queuePaging = queuePaging,
        )
    }

    private data class HomeSteeringUiMeta(
        val inFlightAction: SteeringAction?,
        val stopConfirmation: StopConfirmationState,
        val feedbackMessage: String?,
        val feedbackIsError: Boolean,
    )

    private val homeSteeringUiFlow = combine(
        homeSteeringController.state,
        homeSteeringNoticeFlow,
    ) { runtime: SteeringRuntimeState, notice ->
        val message = runtime.feedbackMessage ?: notice?.first
        val isError = if (runtime.feedbackMessage != null) runtime.feedbackIsError else (notice?.second == true)
        HomeSteeringUiMeta(
            inFlightAction = runtime.inFlightAction,
            stopConfirmation = runtime.stopConfirmation,
            feedbackMessage = message,
            feedbackIsError = isError,
        )
    }

    private data class WorkersLimitsUiMeta(
        val workerFeedState: LiveWorkerFeedState,
        val stopAfterPassSlots: Set<String>,
        val forceKillStep: ForceKillStep,
        val workerSteeringBusySlot: String?,
        val workerSteeringFeedback: WorkerSteeringFeedback?,
        val limitActionBusyPoolKey: String?,
        val limitActionFeedback: ProviderLimitActionFeedback?,
    )

    private val workersUiFlow = combine(
        workerFeedStateFlow,
        stopAfterPassSlotsFlow,
        forceKillStepFlow,
        workerSteeringBusySlotFlow,
        workerSteeringFeedbackFlow,
    ) { feed, stopSlots, fkStep, busySlot, feedback ->
        Triple(feed, stopSlots to fkStep, busySlot to feedback)
    }

    private val workersLimitsUiFlow = combine(
        workersUiFlow,
        limitActionBusyPoolKeyFlow,
        limitActionFeedbackFlow,
    ) { (feed, stopAndKill, busyAndFeedback), limitBusy, limitFeedback ->
        WorkersLimitsUiMeta(
            workerFeedState = feed,
            stopAfterPassSlots = stopAndKill.first,
            forceKillStep = stopAndKill.second,
            workerSteeringBusySlot = busyAndFeedback.first,
            workerSteeringFeedback = busyAndFeedback.second,
            limitActionBusyPoolKey = limitBusy,
            limitActionFeedback = limitFeedback,
        )
    }

    private data class NotificationUiMeta(
        val hasPermission: Boolean,
        val deniedGuidance: String?,
        val backoffState: SyncBackoffState,
        val routeNotice: String?,
    )

    private val notificationUiFlow = combine(
        hasNotificationPermissionFlow,
        notificationPermissionDeniedGuidanceFlow,
        syncBackoffFlow,
        lastAlertRouteNoticeFlow,
    ) { hasPerm, guidance, backoff, routeNotice ->
        NotificationUiMeta(
            hasPermission = hasPerm,
            deniedGuidance = guidance,
            backoffState = backoff,
            routeNotice = routeNotice,
        )
    }

    private data class ViewMeta(
        val selectedProject: String?,
        val connectionState: ConnectionState,
        val pairedProfile: BridgeProfile?,
        val captureMessage: String?,
        val pairing: PairingUiMeta,
        val projectsUi: ProjectsUiMeta,
        val homeSteering: HomeSteeringUiMeta,
        val workersLimits: WorkersLimitsUiMeta,
        val remoteBuilds: Map<String, RemoteBuildSessionState>,
        val activeBuildSheetProjectKey: String?,
        val notificationUi: NotificationUiMeta,
        val liveSessionsPanel: LiveSessionsPanelState,
        val interactiveSessionsUi: InteractiveSessionsUiState,
        val skillScriptRunnerPanel: GuidedRunnerPanelState,
        val testLabPanel: TestLabPanelState,
        val deviceTestSignOffState: DeviceTestsTabUiState,
        val shareChooserState: ShareChooserUiState,
        val voiceCaptureState: VoiceCaptureSessionState,
        val triageSuite: TriageSuiteUiState,
        val voiceDeliveryConfirmation: VoiceDeliveryConfirmation?,
        val showVoiceDeliveryStatusSheet: Boolean,
        val highlightedVoicePacketId: String?,
    )

    private val triageSuiteFlow = combine(
        combine(
            isTriageDeckOpenFlow,
            isSpecReaderOpenFlow,
            isReportReaderOpenFlow,
        ) { deckOpen, specOpen, reportOpen -> Triple(deckOpen, specOpen, reportOpen) },
        triageDeckController.state,
        specReaderController.state,
        specReaderController.voicePlaybackState,
        mobileReportReaderController.state,
    ) { (deckOpen, specOpen, reportOpen), deckState, specState, voicePlayback, reportState ->
        TriageSuiteUiState(
            isTriageDeckOpen = deckOpen,
            isSpecReaderOpen = specOpen,
            isReportReaderOpen = reportOpen,
            triageDeckState = deckState,
            specReaderState = specState,
            specVoicePlaybackState = voicePlayback,
            reportReaderState = reportState,
        )
    }

    private val voiceQuickUiFlow = combine(
        voiceDeliveryConfirmationFlow,
        showVoiceDeliveryStatusSheetFlow,
        highlightedVoicePacketIdFlow,
    ) { confirmation, showStatus, highlightedPacket ->
        Triple(confirmation, showStatus, highlightedPacket)
    }

    private val overlayPanelsFlow = combine(
        combine(
            sessionLauncherController.state,
            skillScriptRunnerController.state,
            testLabController.state,
            deviceTestSignOffController.state,
            shareIntentFlowController.state,
        ) { sessionsPanel, runnerPanel, labPanel, deviceTests, shareChooser ->
            OverlayPanelsBundle(
                sessionsPanel = sessionsPanel,
                runnerPanel = runnerPanel,
                labPanel = labPanel,
                deviceTestSignOffState = deviceTests,
                shareChooserState = shareChooser,
                voiceCaptureState = VoiceCaptureSessionState(),
            )
        },
        voiceCaptureController?.state ?: fallbackVoiceStateFlow,
        interactiveSessionController.state,
        triageSuiteFlow,
        voiceQuickUiFlow,
    ) { bundle, voiceState, interactiveUi, triageSuite, voiceQuick ->
        bundle.copy(
            voiceCaptureState = voiceState,
            interactiveSessionsUi = interactiveUi,
            triageSuite = triageSuite,
            voiceDeliveryConfirmation = voiceQuick.first,
            showVoiceDeliveryStatusSheet = voiceQuick.second,
            highlightedVoicePacketId = voiceQuick.third,
        )
    }

    private data class OverlayPanelsBundle(
        val sessionsPanel: LiveSessionsPanelState,
        val runnerPanel: GuidedRunnerPanelState,
        val labPanel: TestLabPanelState,
        val deviceTestSignOffState: DeviceTestsTabUiState,
        val shareChooserState: ShareChooserUiState,
        val voiceCaptureState: VoiceCaptureSessionState,
        val interactiveSessionsUi: InteractiveSessionsUiState = InteractiveSessionsUiState(),
        val triageSuite: TriageSuiteUiState = TriageSuiteUiState(),
        val voiceDeliveryConfirmation: VoiceDeliveryConfirmation? = null,
        val showVoiceDeliveryStatusSheet: Boolean = false,
        val highlightedVoicePacketId: String? = null,
    )

    private val buildUiFlow = combine(
        remoteBuildController.sessions,
        remoteBuildController.activeSheetProjectKey,
        notificationUiFlow,
        overlayPanelsFlow,
    ) { builds, activeSheetKey, notifUi, panels ->
        Triple(builds to activeSheetKey, notifUi, panels)
    }

    private val viewMetaFlow = combine(
        selectedProjectFlow,
        connectionStateFlow,
        pairedProfileFlow,
        captureMessageFlow,
        combine(pairingUiFlow, projectsUiFlow, homeSteeringUiFlow, workersLimitsUiFlow, buildUiFlow) { pairing, projectsUi, homeSteering, workersLimits, buildUi ->
            Triple(pairing to projectsUi, homeSteering to workersLimits, buildUi)
        },
    ) { project, connState, profile, msg, (pairAndProjects, homeAndWorkers, buildUi) ->
        ViewMeta(
            selectedProject = project,
            connectionState = connState,
            pairedProfile = profile,
            captureMessage = msg,
            pairing = pairAndProjects.first,
            projectsUi = pairAndProjects.second,
            homeSteering = homeAndWorkers.first,
            workersLimits = homeAndWorkers.second,
            remoteBuilds = buildUi.first.first,
            activeBuildSheetProjectKey = buildUi.first.second,
            notificationUi = buildUi.second,
            liveSessionsPanel = buildUi.third.sessionsPanel,
            interactiveSessionsUi = buildUi.third.interactiveSessionsUi,
            skillScriptRunnerPanel = buildUi.third.runnerPanel,
            testLabPanel = buildUi.third.labPanel,
            deviceTestSignOffState = buildUi.third.deviceTestSignOffState,
            shareChooserState = buildUi.third.shareChooserState,
            voiceCaptureState = buildUi.third.voiceCaptureState,
            triageSuite = buildUi.third.triageSuite,
            voiceDeliveryConfirmation = buildUi.third.voiceDeliveryConfirmation,
            showVoiceDeliveryStatusSheet = buildUi.third.showVoiceDeliveryStatusSheet,
            highlightedVoicePacketId = buildUi.third.highlightedVoicePacketId,
        )
    }

    val uiState: StateFlow<PqControlUiState> = combine(
        snapshotCache.state,
        captureQueue.items,
        preferencesStore.preferences,
        destinationFlow,
        viewMetaFlow,
    ) { cacheState, queuedItems, prefs, destination, meta ->
        val connState = meta.connectionState
        val lastSynced = when (connState) {
            is ConnectionState.Offline -> connState.lastUpdatedAtEpochMs ?: cacheState.snapshot?.lastSyncedAtEpochMs
            is ConnectionState.Connected -> connState.lastUpdatedAtEpochMs ?: cacheState.snapshot?.lastSyncedAtEpochMs
            is ConnectionState.Connecting -> connState.lastUpdatedAtEpochMs ?: cacheState.snapshot?.lastSyncedAtEpochMs
            is ConnectionState.AuthRejected -> connState.lastUpdatedAtEpochMs ?: cacheState.snapshot?.lastSyncedAtEpochMs
            ConnectionState.Unpaired -> cacheState.snapshot?.lastSyncedAtEpochMs
        }
        val banner = OfflineBannerStateResolver.resolve(
            connectionStatus = connState.toConnectionStatus(),
            lastSyncedAtEpochMs = lastSynced,
            queuedCaptureCount = queuedItems.size,
            text = appText,
        )
        val resolvedSelectedProjectKey = meta.selectedProject ?: cacheState.snapshot?.projects?.firstOrNull()?.key
        val activeQueue = resolvedSelectedProjectKey?.let { key ->
            cacheState.snapshot?.privateQueues?.entries
                ?.firstOrNull { it.key.equals(key, ignoreCase = true) }?.value
        }
        val activeQueueSectionFilter = resolvedSelectedProjectKey?.let { key ->
            meta.projectsUi.queuePaging.sectionFiltersByProject[key.lowercase()]
        } ?: activeQueue?.activeSectionFilter ?: "all"
        val activeQueueSearchQuery = resolvedSelectedProjectKey?.let { key ->
            meta.projectsUi.queuePaging.searchQueriesByProject[key.lowercase()]
        } ?: activeQueue?.activeQuery.orEmpty()
        PqControlUiState(
            destination = destination,
            snapshot = cacheState.snapshot,
            banner = banner,
            selectedProjectKey = resolvedSelectedProjectKey,
            queuedItems = queuedItems,
            themeMode = prefs.themeMode,
            sizeProfile = prefs.uiSizeProfile,
            lastCaptureMessage = meta.captureMessage,
            connectionState = connState,
            pairedProfile = meta.pairedProfile,
            showPairingDialog = meta.pairing.showDialog,
            pairingInProgress = meta.pairing.inProgress,
            pairingError = meta.pairing.error,
            projectQuery = meta.projectsUi.query,
            isQueueDetailOpen = meta.projectsUi.isQueueDetailOpen,
            steeringBusyTicketId = meta.projectsUi.steeringBusyTicketId,
            steeringFeedback = meta.projectsUi.steeringFeedback,
            queueLoadingMoreProjectKey = meta.projectsUi.queuePaging.loadingMoreProjectKey,
            queueSectionFilter = activeQueueSectionFilter,
            queueSearchQuery = activeQueueSearchQuery,
            homeSteeringInFlight = meta.homeSteering.inFlightAction,
            stopConfirmation = meta.homeSteering.stopConfirmation,
            homeSteeringFeedback = meta.homeSteering.feedbackMessage,
            homeSteeringFeedbackIsError = meta.homeSteering.feedbackIsError,
            workerFeedState = meta.workersLimits.workerFeedState,
            stopAfterPassSlots = meta.workersLimits.stopAfterPassSlots,
            forceKillStep = meta.workersLimits.forceKillStep,
            workerSteeringBusySlot = meta.workersLimits.workerSteeringBusySlot,
            workerSteeringFeedback = meta.workersLimits.workerSteeringFeedback,
            limitActionBusyPoolKey = meta.workersLimits.limitActionBusyPoolKey,
            limitActionFeedback = meta.workersLimits.limitActionFeedback,
            remoteBuilds = meta.remoteBuilds,
            activeBuildSheetProjectKey = meta.activeBuildSheetProjectKey,
            notificationSettings = prefs.notificationSettings,
            hasNotificationPermission = meta.notificationUi.hasPermission,
            notificationPermissionDeniedGuidance = meta.notificationUi.deniedGuidance,
            backgroundSyncBackoff = meta.notificationUi.backoffState,
            lastAlertRouteNotice = meta.notificationUi.routeNotice,
            liveSessionsPanel = meta.liveSessionsPanel,
            interactiveSessionsUi = meta.interactiveSessionsUi,
            skillScriptRunnerPanel = meta.skillScriptRunnerPanel,
            testLabPanel = meta.testLabPanel,
            deviceTestSignOffState = meta.deviceTestSignOffState,
            shareChooserState = meta.shareChooserState,
            voiceCaptureState = meta.voiceCaptureState,
            triageSuite = meta.triageSuite,
            voiceUndoWindowSeconds = prefs.voiceUndoWindowSeconds,
            voiceDeliveryConfirmation = meta.voiceDeliveryConfirmation,
            showVoiceDeliveryStatusSheet = meta.showVoiceDeliveryStatusSheet,
            highlightedVoicePacketId = meta.highlightedVoicePacketId,
        )
    }.stateIn(
        scope = viewModelScope,
        started = SharingStarted.WhileSubscribed(5_000L),
        initialValue = PqControlUiState(
            banner = OfflineBannerStateResolver.resolve(
                connectionStatus = ConnectionStatus.OFFLINE,
                lastSyncedAtEpochMs = null,
                queuedCaptureCount = 0,
                text = appText,
            ),
        ),
    )

    init {
        viewModelScope.launch {
            alertDeduplicationStore.load()
            syncBackoffFlow.value = syncBackoffStore.load()
            snapshotCache.load()
            lastObservedSnapshotForAlerts = snapshotCache.state.value.snapshot
            captureQueue.load()
            loadProjectsJsonRegistry()
            voiceDeliveryReconciler.reconcile(
                driveInboxRoot = driveInboxRoot,
                activeWorkers = snapshotCache.state.value.snapshot?.workers.orEmpty(),
            )
            val cachedDeck = resolvedTriageCache.getTriageDeck()
            if (cachedDeck != null) {
                triageDeckController.applyCachedSnapshotIfEmpty(cachedDeck)
                deviceTestSignOffController.updateCards(cachedDeck.deviceTests)
            }
            val loadedDeviceTests = resolvedDeviceTestQueue.load()
            deviceTestSignOffController.updateQueuedItems(loadedDeviceTests)
            triageRepository.observeReconnectAndFlush(viewModelScope)
            bridgeManager?.onTriageDeckJsonReceived = { rawJson ->
                val cached = triageRepository.cacheRawTriageDeckJson(rawJson)
                if (cached != null) {
                    triageDeckController.applyCachedSnapshotIfEmpty(cached)
                    deviceTestSignOffController.updateCards(cached.deviceTests)
                }
            }
            bridgeManager?.start(viewModelScope)
        }
        viewModelScope.launch {
            resolvedDeviceTestQueue.items.collect { items ->
                deviceTestSignOffController.updateQueuedItems(items)
            }
        }
        viewModelScope.launch {
            triageDeckController.state.collect { deckState ->
                if (deckState.sourceSnapshot != null) {
                    deviceTestSignOffController.updateCards(deckState.filteredSnapshot.deviceTests)
                }
            }
        }
        viewModelScope.launch {
            connectionStateFlow.collect { state ->
                val connected = state is ConnectionState.Connected
                deviceTestSignOffController.setOnlineState(connected)
                triageDeckController.setOnlineState(connected)
                specReaderController.setOnlineState(connected)
                mobileReportReaderController.setOnlineState(connected)
                if (connected) {
                    if (isTriageDeckOpenFlow.value) {
                        triageDeckController.refresh()
                    }
                    if (captureQueue.pendingForFlush().isNotEmpty()) {
                        onVoiceQueueFlushRequested()
                    }
                    voiceDeliveryReconciler.reconcile(
                        driveInboxRoot = driveInboxRoot,
                        activeWorkers = snapshotCache.state.value.snapshot?.workers.orEmpty(),
                    )
                }
            }
        }
        remoteSessionsRepository.startObserving(viewModelScope)
        sessionLauncherController.observeRepository(viewModelScope)
        viewModelScope.launch {
            remoteSessionsRepository.attachedSessions.collect { attachedMap ->
                interactiveSessionController.observeOutputUpdates(attachedMap)
            }
        }
        skillScriptRunnerRepository.startObserving(viewModelScope)
        skillScriptRunnerController.observeRepository(viewModelScope)
        viewModelScope.launch {
            preferencesStore.preferences.collect { prefs ->
                latestNotificationSettings = prefs.notificationSettings
                latestVoiceUndoSeconds = prefs.voiceUndoWindowSeconds
                voiceCaptureController?.setUndoWindowSeconds(prefs.voiceUndoWindowSeconds)
                notifyScheduleChanged()
            }
        }
        viewModelScope.launch {
            pairedProfileFlow.collect {
                notifyScheduleChanged()
            }
        }
        viewModelScope.launch {
            snapshotCache.state.collect { cacheState ->
                val current = cacheState.snapshot
                val nowMs = System.currentTimeMillis()
                workerFeedStateFlow.value = workerFeedStore.syncFromSnapshot(
                    snapshot = current,
                    nowEpochMs = nowMs,
                )
                if (current != null && current.workers.isNotEmpty() && captureQueue.items.value.isNotEmpty()) {
                    viewModelScope.launch {
                        voiceDeliveryReconciler.reconcile(
                            driveInboxRoot = driveInboxRoot,
                            activeWorkers = current.workers,
                        )
                    }
                }
                val previous = lastObservedSnapshotForAlerts
                if (current != null && previous != null && current !== previous) {
                    val candidates = AlertClassifier.classifySnapshotTransition(previous, current, nowMs, appText)
                    alertDispatcher.dispatch(
                        candidates = candidates,
                        settings = latestNotificationSettings,
                        hasPermission = hasNotificationPermissionFlow.value,
                        nowEpochMs = nowMs,
                    )
                }
                if (current != null) {
                    lastObservedSnapshotForAlerts = current
                }
            }
        }
        bridgeManager?.let { manager ->
            viewModelScope.launch {
                manager.streamEvents.collect { event ->
                    val nowMs = System.currentTimeMillis()
                    workerFeedStateFlow.value = workerFeedStore.applyStreamEvent(
                        event = event,
                        nowEpochMs = nowMs,
                    )
                    if (event.eventType.equals("queues.delta", ignoreCase = true) &&
                        connectionStateFlow.value is ConnectionState.Connected
                    ) {
                        val activeProject = selectedProjectFlow.value
                            ?: snapshotCache.state.value.snapshot?.projects?.firstOrNull()?.key
                        if (!activeProject.isNullOrBlank() &&
                            queueLoadingMoreProjectFlow.value == null &&
                            (destinationFlow.value == PqDestination.PROJECTS || isQueueDetailOpenFlow.value)
                        ) {
                            refreshProjectQueue(activeProject)
                        }
                    }
                    if (event.eventType.equals("workers.delta", ignoreCase = true)) {
                        val liveSlots = snapshotCache.state.value.snapshot?.workers?.map { it.slotId }?.toSet().orEmpty()
                        if (stopAfterPassSlotsFlow.value.any { it !in liveSlots }) {
                            stopAfterPassSlotsFlow.value = stopAfterPassSlotsFlow.value.intersect(liveSlots)
                        }
                    }
                    withContext(Dispatchers.IO) {
                        remoteBuildController.applyStreamEvent(event)
                    }
                    val streamAlerts = buildList {
                        addAll(AlertClassifier.classifyStalledWorkersFromStreamEvent(event, nowMs, appText))
                        addAll(AlertClassifier.classifyStoreCrashStreamEvent(event, nowMs, appText))
                        addAll(AlertClassifier.classifySessionWaitingReply(event, nowMs, appText))
                    }
                    if (streamAlerts.isNotEmpty()) {
                        alertDispatcher.dispatch(
                            candidates = streamAlerts,
                            settings = latestNotificationSettings,
                            hasPermission = hasNotificationPermissionFlow.value,
                            nowEpochMs = nowMs,
                        )
                    }
                }
            }
        }
    }

    fun selectDestination(destination: PqDestination) {
        destinationFlow.value = destination
        skillScriptRunnerController.closeRunner()
        testLabController.close()
        closeAllTriageOverlays()
        if (connectionStateFlow.value is ConnectionState.Connected) {
            when (destination) {
                PqDestination.PROJECTS -> {
                    val activeProject = selectedProjectFlow.value
                        ?: snapshotCache.state.value.snapshot?.projects?.firstOrNull()?.key
                    if (!activeProject.isNullOrBlank()) {
                        refreshProjectQueue(activeProject)
                    }
                }
                PqDestination.WORKERS, PqDestination.LIMITS -> refreshDashboard()
                else -> Unit
            }
        }
    }

    fun selectProject(projectKey: String, openDetail: Boolean = true) {
        selectedProjectFlow.value = projectKey
        if (openDetail) {
            isQueueDetailOpenFlow.value = true
        }
        steeringFeedbackFlow.value = null
        if (connectionStateFlow.value is ConnectionState.Connected) {
            refreshProjectQueue(projectKey)
        }
    }

    fun closeProjectQueueDetail() {
        isQueueDetailOpenFlow.value = false
    }

    fun updateProjectSearch(searchText: String) {
        projectQueryFlow.value = projectQueryFlow.value.copy(searchText = searchText)
    }

    fun selectProjectFilter(filter: ProjectListFilter) {
        projectQueryFlow.value = projectQueryFlow.value.copy(filter = filter)
    }

    fun selectProjectSort(sort: ProjectListSort) {
        projectQueryFlow.value = projectQueryFlow.value.copy(sort = sort)
    }

    fun clearProjectFilters() {
        projectQueryFlow.value = ProjectDirectoryQuery()
    }

    fun refreshProjectQueue(projectKey: String) {
        val controller = steeringController ?: return
        if (connectionStateFlow.value !is ConnectionState.Connected) return
        val cleanKey = projectKey.trim()
        if (cleanKey.isEmpty()) return
        val normKey = cleanKey.lowercase()
        val activeQueue = snapshotCache.state.value.snapshot?.privateQueues?.entries
            ?.firstOrNull { it.key.equals(cleanKey, ignoreCase = true) }?.value
        val section = queueSectionFiltersByProjectFlow.value[normKey] ?: activeQueue?.activeSectionFilter ?: "all"
        val query = queueSearchQueriesByProjectFlow.value[normKey] ?: activeQueue?.activeQuery.orEmpty()
        viewModelScope.launch {
            controller.refreshProjectQueue(
                projectKey = cleanKey,
                sectionFilter = section,
                query = query,
            )
        }
    }

    fun loadMoreProjectQueue(projectKey: String) {
        val controller = steeringController ?: return
        if (connectionStateFlow.value !is ConnectionState.Connected) return
        if (queueLoadingMoreProjectFlow.value != null) return
        val cleanKey = projectKey.trim()
        if (cleanKey.isEmpty()) return
        val seq = ++activeQueueLoadingSeq
        viewModelScope.launch {
            queueLoadingMoreProjectFlow.value = cleanKey
            try {
                controller.loadMoreProjectQueue(cleanKey)
            } finally {
                if (activeQueueLoadingSeq == seq && queueLoadingMoreProjectFlow.value == cleanKey) {
                    queueLoadingMoreProjectFlow.value = null
                }
            }
        }
    }

    fun loadAllRemainingProjectQueue(projectKey: String) {
        val controller = steeringController ?: return
        if (connectionStateFlow.value !is ConnectionState.Connected) return
        if (queueLoadingMoreProjectFlow.value != null) return
        val cleanKey = projectKey.trim()
        if (cleanKey.isEmpty()) return
        val seq = ++activeQueueLoadingSeq
        viewModelScope.launch {
            queueLoadingMoreProjectFlow.value = cleanKey
            try {
                controller.loadAllRemainingProjectQueue(
                    projectKey = cleanKey,
                    isOnlineProvider = { connectionStateFlow.value is ConnectionState.Connected },
                )
            } finally {
                if (activeQueueLoadingSeq == seq && queueLoadingMoreProjectFlow.value == cleanKey) {
                    queueLoadingMoreProjectFlow.value = null
                }
            }
        }
    }

    fun updateQueueFilter(projectKey: String, section: String, query: String) {
        val cleanKey = projectKey.trim()
        if (cleanKey.isEmpty()) return
        val normKey = cleanKey.lowercase()
        val cleanSection = section.trim().lowercase().ifEmpty { "all" }
        val cleanQuery = query.trim()
        queueSectionFiltersByProjectFlow.value = queueSectionFiltersByProjectFlow.value + (normKey to cleanSection)
        queueSearchQueriesByProjectFlow.value = queueSearchQueriesByProjectFlow.value + (normKey to cleanQuery)
        val controller = steeringController ?: return
        val isOnline = connectionStateFlow.value is ConnectionState.Connected
        val queueBefore = snapshotCache.state.value.snapshot?.privateQueues?.entries
            ?.firstOrNull { it.key.equals(cleanKey, ignoreCase = true) }?.value
        val needsServerFetch = isOnline && (queueBefore == null || queueBefore.pagingSupported)
        val seq = if (needsServerFetch) ++activeQueueLoadingSeq else null
        viewModelScope.launch {
            if (needsServerFetch) {
                queueLoadingMoreProjectFlow.value = cleanKey
            }
            try {
                controller.updateQueueFilter(
                    projectKey = cleanKey,
                    sectionFilter = cleanSection,
                    query = cleanQuery,
                    isOnline = isOnline,
                )
            } finally {
                if (seq != null && activeQueueLoadingSeq == seq && queueLoadingMoreProjectFlow.value == cleanKey) {
                    queueLoadingMoreProjectFlow.value = null
                }
            }
        }
    }

    fun steerTicket(projectKey: String, ticketId: String, action: TicketSteeringAction) {
        val controller = steeringController
        val isOnline = connectionStateFlow.value is ConnectionState.Connected
        if (controller == null) {
            steeringFeedbackFlow.value = TicketSteeringFeedback(
                projectKey = projectKey,
                ticketId = ticketId,
                action = action,
                tone = SteeringFeedbackTone.WARNING,
                message = appText.get(R.string.steer_offline_readonly_action, appText.get(action.labelRes), ticketId),
                isOffline = true,
            )
            return
        }
        if (steeringBusyTicketFlow.value != null) return
        viewModelScope.launch {
            steeringBusyTicketFlow.value = ticketId
            try {
                steeringFeedbackFlow.value = controller.execute(
                    projectKey = projectKey,
                    ticketId = ticketId,
                    action = action,
                    isOnline = isOnline,
                )
            } finally {
                steeringBusyTicketFlow.value = null
            }
        }
    }

    fun dismissSteeringFeedback() {
        steeringFeedbackFlow.value = null
    }

    fun pausePortfolio() {
        homeSteeringNoticeFlow.value = null
        viewModelScope.launch {
            homeSteeringController.pause(connectionStateFlow.value)
        }
    }

    fun resumePortfolio() {
        homeSteeringNoticeFlow.value = null
        viewModelScope.launch {
            homeSteeringController.resume(connectionStateFlow.value)
        }
    }

    fun requestStopPortfolio() {
        homeSteeringNoticeFlow.value = null
        homeSteeringController.requestStop(
            connectionState = connectionStateFlow.value,
            snapshot = snapshotCache.state.value.snapshot,
        )
    }

    fun cancelStopPortfolio() {
        homeSteeringController.cancelStopConfirmation()
    }

    fun confirmStopPortfolio() {
        homeSteeringNoticeFlow.value = null
        viewModelScope.launch {
            homeSteeringController.confirmStop(connectionStateFlow.value)
        }
    }

    fun refreshDashboard() {
        val manager = bridgeManager ?: return
        viewModelScope.launch {
            manager.refreshSnapshotNow()
        }
    }

    fun notifyTriageUnavailable() {
        homeSteeringNoticeFlow.value = appText.get(R.string.vm_triage_not_wired) to false
    }

    fun onWorkerScrolledUp(slotId: String) {
        workerFeedStateFlow.value = workerFeedStore.notifyUserScrolledUp(slotId)
    }

    fun onWorkerReachedBottom(slotId: String) {
        workerFeedStateFlow.value = workerFeedStore.notifyReachedBottom(slotId)
    }

    fun jumpWorkerToLatest(slotId: String) {
        workerFeedStateFlow.value = workerFeedStore.jumpToLatest(slotId)
    }

    fun stopWorkerAfterPass(slotId: String) {
        val controller = workerSteeringController
        val isOnline = connectionStateFlow.value is ConnectionState.Connected
        if (controller == null) {
            workerSteeringFeedbackFlow.value = WorkerSteeringFeedback(
                slotId = slotId,
                actionLabel = appText.get(R.string.worker_action_stop_after_pass),
                tone = WorkerSteeringFeedbackTone.WARNING,
                message = appText.get(R.string.worker_stop_offline_slot, slotId),
                isOffline = true,
            )
            return
        }
        if (workerSteeringBusySlotFlow.value != null) return
        viewModelScope.launch {
            workerSteeringBusySlotFlow.value = slotId
            try {
                val feedback = controller.stopAfterPass(slotId = slotId, isOnline = isOnline)
                workerSteeringFeedbackFlow.value = feedback
                if (feedback.tone == WorkerSteeringFeedbackTone.SUCCESS) {
                    stopAfterPassSlotsFlow.value = stopAfterPassSlotsFlow.value + slotId
                }
            } finally {
                workerSteeringBusySlotFlow.value = null
            }
        }
    }

    fun requestForceKill(slotId: String, projectKey: String, ticketId: String) {
        if (connectionStateFlow.value !is ConnectionState.Connected) {
            workerSteeringFeedbackFlow.value = WorkerSteeringFeedback(
                slotId = slotId,
                actionLabel = appText.get(R.string.worker_action_force_kill),
                tone = WorkerSteeringFeedbackTone.WARNING,
                message = appText.get(R.string.worker_kill_offline),
                isOffline = true,
            )
            return
        }
        forceKillStepFlow.value = ForceKillStep.AwaitingFirstConfirm(
            slotId = slotId,
            projectKey = projectKey,
            ticketId = ticketId,
        )
    }

    fun confirmForceKillStepOne() {
        val current = forceKillStepFlow.value as? ForceKillStep.AwaitingFirstConfirm ?: return
        val controller = workerSteeringController
        forceKillStepFlow.value = if (controller != null) {
            controller.beginFirstConfirmation(current)
        } else {
            ForceKillStep.AwaitingSecondConfirm(
                slotId = current.slotId,
                projectKey = current.projectKey,
                ticketId = current.ticketId,
                firstId = UUID.randomUUID().toString(),
                firstAtEpochMs = System.currentTimeMillis(),
            )
        }
    }

    fun confirmForceKillStepTwo() {
        val current = forceKillStepFlow.value as? ForceKillStep.AwaitingSecondConfirm ?: return
        val controller = workerSteeringController
        val isOnline = connectionStateFlow.value is ConnectionState.Connected
        val (proof, error) = ForceKillGuard.buildProofFromStep(
            step = current,
            nowEpochMs = System.currentTimeMillis(),
            secondId = UUID.randomUUID().toString(),
        )
        if (error != null || proof == null) {
            workerSteeringFeedbackFlow.value = WorkerSteeringFeedback(
                slotId = current.slotId,
                actionLabel = appText.get(R.string.worker_action_force_kill),
                tone = WorkerSteeringFeedbackTone.WARNING,
                message = appText.get(R.string.vm_force_kill_confirm_blocked, error.orEmpty()),
            )
            return
        }
        forceKillStepFlow.value = ForceKillStep.Idle
        if (controller == null) {
            workerSteeringFeedbackFlow.value = WorkerSteeringFeedback(
                slotId = current.slotId,
                actionLabel = appText.get(R.string.worker_action_force_kill),
                tone = WorkerSteeringFeedbackTone.WARNING,
                message = appText.get(R.string.worker_kill_offline),
                isOffline = true,
            )
            return
        }
        if (workerSteeringBusySlotFlow.value != null) return
        viewModelScope.launch {
            workerSteeringBusySlotFlow.value = current.slotId
            try {
                workerSteeringFeedbackFlow.value = controller.forceKill(
                    slotId = current.slotId,
                    proof = proof,
                    isOnline = isOnline,
                )
            } finally {
                workerSteeringBusySlotFlow.value = null
            }
        }
    }

    fun dismissForceKillDialog() {
        forceKillStepFlow.value = ForceKillStep.Idle
    }

    fun dismissWorkerSteeringFeedback() {
        workerSteeringFeedbackFlow.value = null
    }

    fun clearProviderLimit(limit: ProviderLimitHold) {
        val poolKey = ProviderLimitsProjector.poolKeyOf(limit.provider, limit.pool)
        val controller = limitsActionController
        val isOnline = connectionStateFlow.value is ConnectionState.Connected
        if (controller == null) {
            limitActionFeedbackFlow.value = ProviderLimitActionFeedback(
                poolKey = poolKey,
                provider = limit.provider,
                pool = limit.pool,
                tone = WorkerSteeringFeedbackTone.WARNING,
                message = appText.get(R.string.limit_clear_offline),
                isOffline = true,
            )
            return
        }
        if (limitActionBusyPoolKeyFlow.value != null) return
        viewModelScope.launch {
            limitActionBusyPoolKeyFlow.value = poolKey
            try {
                limitActionFeedbackFlow.value = controller.clearLimit(limit = limit, isOnline = isOnline)
            } finally {
                limitActionBusyPoolKeyFlow.value = null
            }
        }
    }

    fun dismissLimitActionFeedback() {
        limitActionFeedbackFlow.value = null
    }

    fun openBuildDeliverSheet(projectKey: String) {
        val projectName = snapshotCache.state.value.snapshot?.projects
            ?.firstOrNull { it.key.equals(projectKey, ignoreCase = true) }
            ?.name
            ?: projectKey
        remoteBuildController.openBuildSheet(projectKey, projectName)
    }

    fun dismissBuildDeliverSheet() {
        remoteBuildController.dismissBuildSheet()
    }

    fun triggerRemoteBuild(projectKey: String) {
        val project = snapshotCache.state.value.snapshot?.projects
            ?.firstOrNull { it.key.equals(projectKey, ignoreCase = true) }
        val isOnline = connectionStateFlow.value is ConnectionState.Connected
        openBuildDeliverSheet(projectKey)
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                remoteBuildController.startBuildAndDeliver(project = project, isOnline = isOnline)
            }
        }
    }

    fun requestInstallBuild(
        projectKey: String,
        applicationId: String,
        sdkInt: Int,
        canRequestPackageInstalls: Boolean,
        contentUriProvider: (file: File, authority: String) -> String,
    ) {
        val decision = remoteBuildController.planInstallForProject(
            projectKey = projectKey,
            applicationId = applicationId,
            sdkInt = sdkInt,
            canRequestPackageInstalls = canRequestPackageInstalls,
            contentUriProvider = contentUriProvider,
        )
        _installLaunchRequests.tryEmit(decision)
    }

    fun onUnknownSourcesPermissionResult(
        projectKey: String,
        granted: Boolean,
        applicationId: String,
        sdkInt: Int,
        contentUriProvider: (file: File, authority: String) -> String,
    ) {
        remoteBuildController.markAwaitingInstallPermission(projectKey, false)
        if (!granted) {
            remoteBuildController.recordInstallFailure(
                projectKey = projectKey,
                reason = appText.get(R.string.vm_unknown_sources_still_off),
            )
            return
        }
        requestInstallBuild(
            projectKey = projectKey,
            applicationId = applicationId,
            sdkInt = sdkInt,
            canRequestPackageInstalls = true,
            contentUriProvider = contentUriProvider,
        )
    }

    fun openPairingDialog() {
        pairingErrorFlow.value = null
        showPairingDialogFlow.value = true
    }

    fun dismissPairingDialog() {
        if (pairingInProgressFlow.value) return
        showPairingDialogFlow.value = false
        pairingErrorFlow.value = null
    }

    fun submitPairingPayload(payload: PairingPayload) {
        val manager = bridgeManager ?: run {
            pairingErrorFlow.value = appText.get(R.string.vm_bridge_manager_missing)
            return
        }
        if (pairingInProgressFlow.value) return
        viewModelScope.launch {
            pairingInProgressFlow.value = true
            pairingErrorFlow.value = null
            val result = manager.pairWithPayload(payload, deviceDisplayName)
            pairingInProgressFlow.value = false
            when (result) {
                is PairingFlowResult.Paired -> {
                    showPairingDialogFlow.value = false
                    captureMessageFlow.value = appText.get(R.string.vm_paired_via, result.endpointKind.name)
                }

                is PairingFlowResult.Failed -> {
                    pairingErrorFlow.value = result.message
                }
            }
        }
    }

    fun reconnectBridge() {
        bridgeManager?.triggerReconnect()
    }

    fun unpairBridge() {
        val manager = bridgeManager ?: return
        viewModelScope.launch {
            manager.unpair()
            captureMessageFlow.value = appText.get(R.string.vm_unpaired_from_pqshell)
        }
    }

    fun enqueueQuickTextTask(projectKey: String?, text: String) {
        viewModelScope.launch {
            val packetId = "pkt-${System.currentTimeMillis()}-${UUID.randomUUID().toString().take(8)}"
            runCatching {
                captureQueue.enqueueText(
                    packetId = packetId,
                    text = text,
                    senderDeviceName = deviceDisplayName,
                    createdAtEpochMs = System.currentTimeMillis(),
                    project = projectKey,
                )
            }.onSuccess {
                val fallbackMsg = appText.get(R.string.vm_queued_offline_id, packetId)
                val manager = bridgeManager
                if (manager != null && connectionStateFlow.value is ConnectionState.Connected) {
                    manager.flushPendingCapturesNow()
                    captureMessageFlow.value = formatQueuedCaptureStatus(packetId, fallbackMsg)
                } else {
                    captureMessageFlow.value = fallbackMsg
                    manager?.triggerReconnect()
                }
            }.onFailure { error ->
                captureMessageFlow.value = error.message ?: appText.get(R.string.vm_queue_task_failed)
            }
        }
    }

    private fun formatQueuedCaptureStatus(packetId: String, fallbackMsg: String): String {
        val item = captureQueue.items.value.firstOrNull { it.packetId == packetId } ?: return fallbackMsg
        return when (item.deliveryState) {
            com.sza.pqcontrol.domain.model.CaptureDeliveryState.FILED,
            com.sza.pqcontrol.domain.model.CaptureDeliveryState.RUNNING,
            -> if (item.assignedTicketIds.isNotEmpty()) {
                appText.get(R.string.voice_ticket_created, item.assignedTicketIds.joinToString(", "))
            } else {
                appText.get(R.string.vm_sent_to_pqshell, packetId)
            }

            com.sza.pqcontrol.domain.model.CaptureDeliveryState.SENT -> appText.get(R.string.vm_sent_to_pqshell, packetId)
            else -> fallbackMsg
        }
    }

    fun setThemeMode(mode: ThemeMode) {
        viewModelScope.launch {
            preferencesStore.setThemeMode(mode)
        }
    }

    fun setUiSizeProfile(profile: UiSizeProfile) {
        viewModelScope.launch {
            preferencesStore.setUiSizeProfile(profile)
        }
    }

    fun setNotificationPermissionStatus(granted: Boolean) {
        hasNotificationPermissionFlow.value = granted
        if (granted) {
            notificationPermissionDeniedGuidanceFlow.value = null
        }
    }

    fun setAlertsEnabled(
        enabled: Boolean,
        sdkInt: Int,
        isPermissionGranted: Boolean,
    ) {
        hasNotificationPermissionFlow.value = isPermissionGranted
        if (!enabled) {
            updateNotificationSettings { it.copy(alertsEnabled = false) }
            return
        }
        when (
            val decision = NotificationPermissionPolicy.decide(
                sdkInt = sdkInt,
                isGranted = isPermissionGranted,
                trigger = NotificationPermissionTrigger.ENABLE_ALERTS_TOGGLE,
            )
        ) {
            NotificationPermissionDecision.AlreadyGranted -> {
                notificationPermissionDeniedGuidanceFlow.value = null
                updateNotificationSettings { it.copy(alertsEnabled = true) }
            }

            is NotificationPermissionDecision.RequestRuntimePermission -> {
                _notificationPermissionRequests.tryEmit(decision)
            }

            NotificationPermissionDecision.DoNotRequestAtLaunch -> Unit
        }
    }

    fun requestNotificationPermissionPrompt(
        sdkInt: Int,
        isPermissionGranted: Boolean,
    ) {
        hasNotificationPermissionFlow.value = isPermissionGranted
        when (
            val decision = NotificationPermissionPolicy.decide(
                sdkInt = sdkInt,
                isGranted = isPermissionGranted,
                trigger = NotificationPermissionTrigger.EXPLICIT_SETUP_PROMPT,
            )
        ) {
            NotificationPermissionDecision.AlreadyGranted -> {
                notificationPermissionDeniedGuidanceFlow.value = null
                updateNotificationSettings { it.copy(alertsEnabled = true) }
            }

            is NotificationPermissionDecision.RequestRuntimePermission -> {
                _notificationPermissionRequests.tryEmit(decision)
            }

            NotificationPermissionDecision.DoNotRequestAtLaunch -> Unit
        }
    }

    fun onNotificationPermissionResult(
        granted: Boolean,
        permanentlyDenied: Boolean,
    ) {
        hasNotificationPermissionFlow.value = granted
        if (granted) {
            notificationPermissionDeniedGuidanceFlow.value = null
            updateNotificationSettings { it.copy(alertsEnabled = true) }
        } else {
            notificationPermissionDeniedGuidanceFlow.value = NotificationPermissionPolicy.deniedGuidance(permanentlyDenied, appText)
            updateNotificationSettings { it.copy(alertsEnabled = false) }
        }
    }

    fun setAlertChannelEnabled(channel: AlertChannel, enabled: Boolean) {
        updateNotificationSettings { current ->
            val nextChannels = if (enabled) {
                current.enabledChannels + channel
            } else {
                current.enabledChannels - channel
            }
            current.copy(enabledChannels = nextChannels)
        }
    }

    fun updateQuietHours(config: QuietHoursConfig) {
        updateNotificationSettings { it.copy(quietHours = config) }
    }

    fun setBackgroundSyncEnabled(enabled: Boolean) {
        updateNotificationSettings { it.copy(backgroundSyncEnabled = enabled) }
    }

    fun handleAlertIntentExtras(
        extras: Map<String, String?>,
        seams: PqExtensionSeams,
    ): Boolean {
        val deepLink = AlertIntentContract.parseDeepLink(extras) ?: return false
        handleAlertDeepLink(deepLink, seams)
        return true
    }

    fun handleAlertDeepLink(
        deepLink: AlertDeepLink,
        seams: PqExtensionSeams,
    ) {
        when (deepLink) {
            is AlertDeepLink.NightlyHealth -> {
                if (seams.triage?.isAvailable == true) {
                    seams.triage.openReportReader(MobileReportKind.NIGHTLY)
                    lastAlertRouteNoticeFlow.value = appText.get(R.string.vm_alert_opened_nightly_report, deepLink.projectKey)
                } else {
                    selectDestination(PqDestination.HOME)
                    lastAlertRouteNoticeFlow.value = appText.get(R.string.vm_alert_opened_nightly_status, deepLink.projectKey)
                }
            }

            is AlertDeepLink.LiveWorkers -> {
                selectDestination(PqDestination.WORKERS)
                lastAlertRouteNoticeFlow.value = deepLink.slotId?.let { appText.get(R.string.vm_alert_opened_worker_slot, it) }
            }

            is AlertDeepLink.ProviderLimits -> {
                selectDestination(PqDestination.LIMITS)
                lastAlertRouteNoticeFlow.value = deepLink.provider?.let { appText.get(R.string.vm_alert_opened_provider_limits, it) }
            }

            is AlertDeepLink.StoreCrashReport -> {
                if (seams.triage?.isAvailable == true) {
                    seams.triage.openReportReader(MobileReportKind.DAILY_WATCH)
                    lastAlertRouteNoticeFlow.value = appText.get(R.string.vm_alert_opened_daily_watch)
                } else {
                    selectDestination(PqDestination.HOME)
                    lastAlertRouteNoticeFlow.value = appText.get(R.string.vm_alert_opened_daily_watch_overview)
                }
            }

            is AlertDeepLink.InstallBuildSheet -> {
                selectDestination(PqDestination.PROJECTS)
                selectProject(deepLink.projectKey, openDetail = true)
                openBuildDeliverSheet(deepLink.projectKey)
            }

            is AlertDeepLink.RemoteSessionWaiting -> {
                val targetProject = deepLink.projectKey ?: selectedProjectFlow.value
                if (seams.remoteSessions?.isAvailable == true) {
                    seams.remoteSessions.attachToSession(deepLink.sessionId, targetProject)
                } else {
                    selectDestination(PqDestination.WORKERS)
                    lastAlertRouteNoticeFlow.value = appText.get(R.string.vm_alert_session_waiting_unwired, deepLink.sessionId)
                }
            }

            is AlertDeepLink.OwnerTriageInbox -> {
                if (seams.triage?.isAvailable == true) {
                    val tab = when (deepLink.tabKind?.trim()?.uppercase()) {
                        "QUESTIONS", "QUIZ" -> TriageTabKind.QUESTIONS
                        "OWNER_ACTIONS", "OWNER" -> TriageTabKind.OWNER_ACTIONS
                        "DEVICE_TESTS", "MANUAL_TESTS", "DEVICE" -> TriageTabKind.DEVICE_TESTS
                        else -> TriageTabKind.APPROVALS
                    }
                    seams.triage.openTriageTab(tab, deepLink.ticketRef)
                } else {
                    selectDestination(PqDestination.HOME)
                    lastAlertRouteNoticeFlow.value = appText.get(R.string.vm_alert_owner_items_unwired)
                }
            }
        }
    }

    fun openLiveSessions(projectFilterKey: String? = null) {
        skillScriptRunnerController.closeRunner()
        testLabController.close()
        closeAllTriageOverlays()
        sessionLauncherController.openLiveSessions(projectFilterKey)
        if (connectionStateFlow.value is ConnectionState.Connected) {
            refreshLiveSessions()
        }
    }

    fun closeLiveSessions() {
        sessionLauncherController.closeLiveSessions()
    }

    fun openSessionLauncher(projectKey: String, ticketId: String? = null) {
        val snapshot = snapshotCache.state.value.snapshot
        val project = snapshot?.projects?.firstOrNull { it.key.equals(projectKey, ignoreCase = true) }
        val ticketTitle = if (!ticketId.isNullOrBlank()) {
            val queue = snapshot?.privateQueues?.entries
                ?.firstOrNull { it.key.equals(projectKey, ignoreCase = true) }
                ?.value
            val allTickets = buildList {
                queue?.packages?.forEach { addAll(it.tickets) }
                queue?.releaseReady?.let { addAll(it) }
                queue?.waiting?.let { addAll(it) }
            }
            allTickets.firstOrNull { it.id.equals(ticketId, ignoreCase = true) }?.title
        } else {
            null
        }
        sessionLauncherController.openLauncher(
            projectKey = projectKey,
            projectName = project?.name ?: projectKey,
            ticketId = ticketId,
            ticketTitle = ticketTitle,
        )
    }

    fun dismissSessionLauncher() {
        sessionLauncherController.dismissLauncher()
    }

    fun selectLauncherRuntime(runtime: RemoteAgentRuntime) {
        sessionLauncherController.selectRuntime(runtime)
    }

    fun selectLauncherPreset(preset: SessionWorkflowPreset) {
        sessionLauncherController.selectPreset(preset)
    }

    fun updateLauncherCustomPrompt(text: String) {
        sessionLauncherController.updateCustomPrompt(text)
    }

    fun invokeLauncherVoiceDictation(
        voiceCaptureSeam: VoiceCaptureSeam?,
        inlineVoiceSeam: InlineVoiceDictationSeam?,
    ) {
        sessionLauncherController.invokeInlineVoiceDictation(voiceCaptureSeam, inlineVoiceSeam)
    }

    fun submitSessionLaunch() {
        viewModelScope.launch {
            sessionLauncherController.submitLaunch()
        }
    }

    fun refreshLiveSessions() {
        viewModelScope.launch {
            sessionLauncherController.refreshSessions()
        }
    }

    fun setLiveSessionsFilter(filter: LiveSessionsFilter) {
        sessionLauncherController.setFilter(filter)
    }

    fun setLiveSessionsProjectFilter(projectKey: String?) {
        sessionLauncherController.setProjectFilter(projectKey)
    }

    fun updateLiveSessionsSearch(query: String) {
        sessionLauncherController.updateSearchQuery(query)
    }

    fun attachToDesktopSession(sessionId: String, projectKey: String? = null) {
        skillScriptRunnerController.closeRunner()
        testLabController.close()
        closeAllTriageOverlays()
        if (!projectKey.isNullOrBlank()) {
            sessionLauncherController.openLiveSessions(projectKey)
        } else {
            sessionLauncherController.openLiveSessions(null)
        }
        viewModelScope.launch {
            sessionLauncherController.attachToSession(sessionId)
        }
    }

    fun detachLocalSessionView() {
        sessionLauncherController.detachLocalSessionView()
    }

    fun dismissSessionsFeedback() {
        sessionLauncherController.dismissFeedback()
    }

    fun setSessionViewMode(sessionId: String, mode: SessionViewMode) {
        interactiveSessionController.setViewMode(sessionId, mode)
    }

    fun toggleSessionToolCall(sessionId: String, itemId: String) {
        interactiveSessionController.toggleToolCallExpanded(sessionId, itemId)
    }

    fun onSessionScrolledUp(sessionId: String, mode: SessionViewMode) {
        interactiveSessionController.onUserScrolledUp(sessionId, mode)
    }

    fun onSessionReachedBottom(sessionId: String, mode: SessionViewMode, seq: Long, itemCount: Int) {
        interactiveSessionController.onReachedBottom(sessionId, mode, seq, itemCount)
    }

    fun jumpSessionToLatest(sessionId: String, mode: SessionViewMode, seq: Long, itemCount: Int) {
        interactiveSessionController.jumpToLatest(sessionId, mode, seq, itemCount)
    }

    fun updateSessionReplyDraft(sessionId: String, text: String) {
        interactiveSessionController.updateReplyDraft(sessionId, text)
    }

    fun sendSessionReply(sessionId: String) {
        viewModelScope.launch {
            interactiveSessionController.sendTypedReply(sessionId)
        }
    }

    fun invokeSessionReplyVoice(
        sessionId: String,
        projectKey: String?,
        ticketId: String?,
        voiceCaptureSeam: VoiceCaptureSeam?,
        inlineVoiceSeam: InlineVoiceDictationSeam?,
    ) {
        interactiveSessionController.invokeReplyVoiceDictation(
            sessionId = sessionId,
            projectKey = projectKey,
            ticketId = ticketId,
            voiceCaptureSeam = voiceCaptureSeam,
            inlineVoiceSeam = inlineVoiceSeam,
        )
    }

    fun sendSessionQuickPromptChip(sessionId: String, chip: SessionChatItem.QuickPromptChip) {
        viewModelScope.launch {
            interactiveSessionController.sendQuickPromptChip(sessionId, chip)
        }
    }

    fun sendSessionSpecialKey(sessionId: String, key: RemoteSessionSpecialKey) {
        viewModelScope.launch {
            interactiveSessionController.sendSpecialKey(sessionId, key)
        }
    }

    fun interruptSession(sessionId: String) {
        viewModelScope.launch {
            interactiveSessionController.sendInterrupt(sessionId)
        }
    }

    fun requestStopSession(sessionId: String, sessionTitle: String) {
        interactiveSessionController.requestStopSession(sessionId, sessionTitle)
    }

    fun confirmStopSession(sessionId: String) {
        viewModelScope.launch {
            interactiveSessionController.confirmStopSession(sessionId)
        }
    }

    fun cancelStopSession(sessionId: String) {
        interactiveSessionController.cancelStopSession(sessionId)
    }

    fun dismissSessionInteractiveFeedback(sessionId: String) {
        interactiveSessionController.dismissFeedback(sessionId)
    }

    fun onAppBackgrounded() {
        interactiveSessionController.onAppBackgrounded()
    }

    fun catchUpSessionsOnResume() {
        viewModelScope.launch {
            interactiveSessionController.handleLifecycleResume()
        }
    }

    fun openSkillScriptRunner(projectKey: String? = null, ticketId: String? = null) {
        sessionLauncherController.closeLiveSessions()
        testLabController.close()
        closeAllTriageOverlays()
        skillScriptRunnerController.openRunner(projectKey = projectKey, ticketId = ticketId)
        if (connectionStateFlow.value is ConnectionState.Connected) {
            refreshSkillScriptCatalog()
        }
    }

    fun closeSkillScriptRunner() {
        skillScriptRunnerController.closeRunner()
    }

    fun refreshSkillScriptCatalog() {
        viewModelScope.launch {
            skillScriptRunnerController.refreshCatalog()
        }
    }

    fun setRunnerFilter(filter: RunnerFilter) {
        skillScriptRunnerController.setFilter(filter)
    }

    fun updateRunnerSearch(query: String) {
        skillScriptRunnerController.updateSearchQuery(query)
    }

    fun selectRunnerItem(item: SkillOrScriptCatalogItem) {
        skillScriptRunnerController.selectItemForConfigure(
            item = item,
            defaultProjectKey = selectedProjectFlow.value,
        )
    }

    fun dismissRunnerDraft() {
        skillScriptRunnerController.dismissConfigureSheet()
    }

    fun updateRunnerDraftProject(projectKey: String) {
        skillScriptRunnerController.updateDraftProject(projectKey)
    }

    fun updateRunnerDraftTicket(ticketId: String) {
        skillScriptRunnerController.updateDraftTicket(ticketId)
    }

    fun updateRunnerDraftParameter(name: String, value: String) {
        skillScriptRunnerController.updateDraftParameter(name, value)
    }

    fun submitRunnerDraft() {
        viewModelScope.launch {
            skillScriptRunnerController.submitDraft()
        }
    }

    fun confirmRunnerDoubleStepOne() {
        skillScriptRunnerController.confirmDoubleStepOne()
    }

    fun confirmRunnerDoubleStepTwo() {
        viewModelScope.launch {
            skillScriptRunnerController.confirmDoubleStepTwo()
        }
    }

    fun dismissRunnerDoubleConfirm() {
        skillScriptRunnerController.dismissDoubleConfirm()
    }

    fun dismissRunnerFeedback() {
        skillScriptRunnerController.dismissFeedback()
    }

    fun openTestLab(targetId: String? = null) {
        sessionLauncherController.closeLiveSessions()
        skillScriptRunnerController.closeRunner()
        closeAllTriageOverlays()
        testLabController.open(targetId)
        if (connectionStateFlow.value is ConnectionState.Connected) {
            refreshTestLab()
        }
    }

    fun closeTestLab() {
        testLabController.close()
    }

    fun refreshTestLab() {
        viewModelScope.launch {
            testLabController.refreshLab()
        }
    }

    fun setTestLabFilter(filter: LabTargetFilter) {
        testLabController.setFilter(filter)
    }

    fun updateTestLabSearch(query: String) {
        testLabController.updateSearchQuery(query)
    }

    fun selectTestLabTarget(targetId: String) {
        testLabController.selectTarget(targetId)
    }

    fun toggleTestLabOwnerHold(target: LabTargetItem, note: String = "") {
        viewModelScope.launch {
            testLabController.toggleOwnerHold(target, note)
        }
    }

    fun wakeTestLabStage(target: LabTargetItem) {
        viewModelScope.launch {
            testLabController.wakeStage(target)
        }
    }

    fun sleepTestLabStage(target: LabTargetItem) {
        viewModelScope.launch {
            testLabController.sleepStage(target)
        }
    }

    fun captureTestLabScreenshot(target: LabTargetItem) {
        viewModelScope.launch {
            testLabController.captureScreenshot(target)
        }
    }

    fun refreshActiveTestLabScreenshot() {
        viewModelScope.launch {
            testLabController.refreshActiveScreenshot()
        }
    }

    fun dismissTestLabScreenshot() {
        testLabController.dismissScreenshotViewer()
    }

    fun updateTestLabScreenshotTransform(
        zoomFactor: Float,
        panDeltaX: Float,
        panDeltaY: Float,
        viewportWidthPx: Float,
        viewportHeightPx: Float,
    ) {
        testLabController.updateScreenshotTransform(
            zoomFactor = zoomFactor,
            panDeltaX = panDeltaX,
            panDeltaY = panDeltaY,
            viewportWidthPx = viewportWidthPx,
            viewportHeightPx = viewportHeightPx,
        )
    }

    fun toggleTestLabScreenshotDoubleTap() {
        testLabController.toggleScreenshotDoubleTap()
    }

    fun resetTestLabScreenshotZoom() {
        testLabController.resetScreenshotZoom()
    }

    fun stepTestLabScreenshotZoom(
        zoomIn: Boolean,
        viewportWidthPx: Float,
        viewportHeightPx: Float,
    ) {
        testLabController.stepScreenshotZoom(
            zoomIn = zoomIn,
            viewportWidthPx = viewportWidthPx,
            viewportHeightPx = viewportHeightPx,
        )
    }

    fun dismissTestLabFeedback() {
        testLabController.dismissFeedback()
    }

    fun handleIncomingShareIntent(raw: RawShareIntentData): ShareParseResult {
        val result = shareIntentFlowController.handleIncomingShare(
            raw = raw,
            defaultProjectKey = selectedProjectFlow.value,
        )
        if (connectionStateFlow.value is ConnectionState.Connected &&
            deviceTestSignOffController.state.value.allCards.isEmpty()
        ) {
            viewModelScope.launch {
                triageDeckController.refresh()
            }
        }
        return result
    }

    fun chooseShareNewTask() {
        shareIntentFlowController.chooseNewTask()
    }

    fun chooseShareAttachToActiveTest() {
        shareIntentFlowController.chooseAttachToActiveTest()
    }

    fun backToShareChooser() {
        shareIntentFlowController.backToChooser()
    }

    fun selectShareImage(index: Int) {
        shareIntentFlowController.selectSharedImage(index)
    }

    fun updateShareTaskProjectKey(projectKey: String) {
        shareIntentFlowController.updateTaskProjectKey(projectKey)
    }

    fun updateShareTaskText(text: String) {
        shareIntentFlowController.updateTaskText(text)
    }

    fun submitShareNewTask() {
        viewModelScope.launch {
            shareIntentFlowController.submitNewTask()
        }
    }

    fun selectShareActiveTest(card: DeviceTestCard) {
        shareIntentFlowController.selectActiveTest(card)
    }

    fun dismissShareChooser() {
        shareIntentFlowController.dismiss()
    }

    fun selectDeviceTestPlatform(platform: ManualTestPlatformKind) {
        deviceTestSignOffController.selectPlatformFilter(platform)
    }

    fun openDeviceTestSignOff(card: DeviceTestCard, decision: DeviceTestDecisionKind) {
        deviceTestSignOffController.openSignOffSheet(card = card, decision = decision)
    }

    fun selectDeviceTestDecision(decision: DeviceTestDecisionKind) {
        deviceTestSignOffController.selectDecision(decision)
    }

    fun updateDeviceTestNote(text: String) {
        deviceTestSignOffController.updateNoteText(text)
    }

    fun onDeviceTestScreenshotPicked(bytes: ByteArray, fileName: String?) {
        deviceTestSignOffController.attachScreenshotBytes(bytes = bytes, fileName = fileName)
    }

    fun onDeviceTestScreenshotError(message: String) {
        deviceTestSignOffController.reportAttachmentError(message)
    }

    fun removeDeviceTestScreenshot() {
        deviceTestSignOffController.removeAttachedScreenshot()
    }

    fun startDeviceTestInlineDictation() {
        deviceTestSignOffController.startInlineDictation()
    }

    fun submitDeviceTestSignOff() {
        viewModelScope.launch {
            val result = deviceTestSignOffController.submitSignOff()
            if (result is TriageDecisionResult.Applied) {
                if (isTriageDeckOpenFlow.value) {
                    triageDeckController.refresh()
                }
                bridgeManager?.refreshSnapshotNow()
            }
        }
    }

    fun dismissDeviceTestSignOffSheet() {
        deviceTestSignOffController.dismissSheet()
    }

    fun flushOfflineDeviceTests() {
        viewModelScope.launch {
            deviceTestSignOffController.flushOfflineQueue()
        }
    }

    fun dismissDeviceTestFeedback() {
        deviceTestSignOffController.dismissFeedback()
    }

    private fun closeAllTriageOverlays() {
        isTriageDeckOpenFlow.value = false
        isSpecReaderOpenFlow.value = false
        isReportReaderOpenFlow.value = false
        specReaderController.releaseMedia()
    }

    fun openTriageDeck(initialTab: TriageTabKind? = null) {
        sessionLauncherController.closeLiveSessions()
        skillScriptRunnerController.closeRunner()
        testLabController.close()
        isSpecReaderOpenFlow.value = false
        isReportReaderOpenFlow.value = false
        specReaderController.releaseMedia()
        if (initialTab != null) {
            triageDeckController.selectTab(initialTab)
        }
        isTriageDeckOpenFlow.value = true
        viewModelScope.launch {
            triageDeckController.refresh()
        }
    }

    fun closeTriageDeck() {
        isTriageDeckOpenFlow.value = false
    }

    fun refreshTriageDeck() {
        viewModelScope.launch {
            triageDeckController.refresh()
        }
    }

    fun selectTriageTab(tab: TriageTabKind) {
        triageDeckController.selectTab(tab)
    }

    fun selectTriageProjectFilter(project: String?) {
        triageDeckController.selectProjectFilter(project)
    }

    fun requestApproveSpec(card: SpecApprovalCard) {
        triageDeckController.requestApprove(card)
    }

    fun confirmApproveSpec() {
        viewModelScope.launch {
            val result = triageDeckController.confirmApprove()
            if (result is TriageDecisionResult.Applied) {
                bridgeManager?.refreshSnapshotNow()
            }
        }
    }

    fun openRequestChangesSheet(card: SpecApprovalCard) {
        triageDeckController.openRequestChangesSheet(card)
    }

    fun updateRequestChangesText(text: String) {
        triageDeckController.updateRequestChangesText(text)
    }

    fun submitRequestChanges() {
        viewModelScope.launch {
            val result = triageDeckController.submitRequestChanges()
            if (result is TriageDecisionResult.Applied) {
                bridgeManager?.refreshSnapshotNow()
            }
        }
    }

    fun openRejectSpecSheet(card: SpecApprovalCard) {
        triageDeckController.openRejectSheet(card)
    }

    fun updateRejectReasonText(text: String) {
        triageDeckController.updateRejectReasonText(text)
    }

    fun submitRejectSpec() {
        viewModelScope.launch {
            val result = triageDeckController.submitReject()
            if (result is TriageDecisionResult.Applied) {
                bridgeManager?.refreshSnapshotNow()
            }
        }
    }

    fun answerTriageQuestion(group: SharedQuizQuestionGroup, option: QuizOptionCard) {
        viewModelScope.launch {
            val result = triageDeckController.answerQuestion(group, option)
            if (result is TriageDecisionResult.Applied) {
                bridgeManager?.refreshSnapshotNow()
            }
        }
    }

    fun openOwnerActionDoneSheet(card: OwnerActionCard) {
        triageDeckController.openOwnerActionDoneSheet(card)
    }

    fun updateOwnerActionObservedText(text: String) {
        triageDeckController.updateOwnerActionObservedText(text)
    }

    fun submitOwnerActionDone() {
        viewModelScope.launch {
            val result = triageDeckController.submitOwnerActionDone()
            if (result is TriageDecisionResult.Applied) {
                bridgeManager?.refreshSnapshotNow()
            }
        }
    }

    fun deferOwnerAction(card: OwnerActionCard) {
        viewModelScope.launch {
            val result = triageDeckController.deferOwnerAction(card)
            if (result is TriageDecisionResult.Applied) {
                bridgeManager?.refreshSnapshotNow()
            }
        }
    }

    fun startTriageInlineDictation() {
        triageDeckController.startInlineDictation()
    }

    fun dismissTriageSheet() {
        triageDeckController.dismissSheet()
    }

    fun dismissTriageFeedback() {
        triageDeckController.dismissFeedback()
    }

    fun openSpecReader(projectKey: String, ticketId: String) {
        sessionLauncherController.closeLiveSessions()
        skillScriptRunnerController.closeRunner()
        testLabController.close()
        isSpecReaderOpenFlow.value = true
        viewModelScope.launch {
            specReaderController.openTicket(projectKey, ticketId)
        }
    }

    fun closeSpecReader() {
        isSpecReaderOpenFlow.value = false
        specReaderController.releaseMedia()
    }

    fun refreshSpecReader() {
        val current = specReaderController.state.value
        if (current.project.isBlank() || current.ticketId.isBlank()) return
        viewModelScope.launch {
            specReaderController.openTicket(current.project, current.ticketId)
        }
    }

    fun openSpecImageLightbox(descriptor: TicketAttachmentDescriptor) {
        viewModelScope.launch {
            specReaderController.openImageLightbox(descriptor)
        }
    }

    fun updateSpecImageTransform(
        zoomFactor: Float,
        panDeltaX: Float,
        panDeltaY: Float,
        viewportWidthPx: Float,
        viewportHeightPx: Float,
    ) {
        specReaderController.updateImageTransform(
            zoomFactor = zoomFactor,
            panDeltaX = panDeltaX,
            panDeltaY = panDeltaY,
            viewportWidthPx = viewportWidthPx,
            viewportHeightPx = viewportHeightPx,
        )
    }

    fun doubleTapSpecImageZoom() {
        specReaderController.doubleTapImageZoom()
    }

    fun resetSpecImageZoom() {
        specReaderController.resetImageZoom()
    }

    fun closeSpecImageLightbox() {
        specReaderController.closeImageLightbox()
    }

    fun toggleSpecVoiceClip(descriptor: TicketAttachmentDescriptor) {
        viewModelScope.launch {
            specReaderController.toggleVoiceClip(descriptor)
        }
    }

    fun seekSpecVoice(fraction: Float) {
        specReaderController.seekVoiceToFraction(fraction)
    }

    fun pollSpecVoiceProgress() {
        specReaderController.pollVoiceProgress()
    }

    fun releaseSpecReaderMedia() {
        specReaderController.releaseMedia()
    }

    fun openReportReader(kind: MobileReportKind = MobileReportKind.DAILY_WATCH) {
        sessionLauncherController.closeLiveSessions()
        skillScriptRunnerController.closeRunner()
        testLabController.close()
        isSpecReaderOpenFlow.value = false
        specReaderController.releaseMedia()
        isReportReaderOpenFlow.value = true
        viewModelScope.launch {
            mobileReportReaderController.selectKind(kind, forceRefresh = false)
        }
    }

    fun closeReportReader() {
        isReportReaderOpenFlow.value = false
    }

    fun selectReportKind(kind: MobileReportKind) {
        viewModelScope.launch {
            mobileReportReaderController.selectKind(kind, forceRefresh = false)
        }
    }

    fun refreshReportReader() {
        viewModelScope.launch {
            mobileReportReaderController.refreshCurrent()
        }
    }

    fun openVoiceCapture(preselectedProject: String? = null) {
        voiceCaptureController?.openTaskCapture(preselectedProject ?: selectedProjectFlow.value)
    }

    fun selectVoiceLanguage(language: VoiceLanguage) {
        voiceCaptureController?.selectLanguage(language)
    }

    fun selectVoiceProjectOverride(projectKey: String?) {
        voiceCaptureController?.selectProjectOverride(projectKey)
    }

    fun selectVoiceTaskTypeOverride(taskType: VoiceTaskType?) {
        voiceCaptureController?.selectTaskTypeOverride(taskType)
    }

    fun setVoicePinTicket(pin: Boolean) {
        voiceCaptureController?.setPinTicket(pin)
    }

    fun updateVoiceEditableText(text: String) {
        voiceCaptureController?.updateEditableText(text)
    }

    fun startVoiceRecording(
        hasMicrophoneHardware: Boolean,
        hasRecordAudioPermission: Boolean,
        isPermanentlyDenied: Boolean,
    ) {
        voiceCaptureController?.startRecording(
            hasMicrophoneHardware = hasMicrophoneHardware,
            hasRecordAudioPermission = hasRecordAudioPermission,
            isPermanentlyDenied = isPermanentlyDenied,
        )
    }

    fun onVoicePermissionResult(granted: Boolean, isPermanentlyDenied: Boolean) {
        voiceCaptureController?.onPermissionResult(granted = granted, isPermanentlyDenied = isPermanentlyDenied)
    }

    fun pollVoiceMeterTick() {
        voiceCaptureController?.pollMeterTick()
    }

    fun pauseVoiceRecording() {
        voiceCaptureController?.pauseRecording()
    }

    fun resumeVoiceRecording() {
        voiceCaptureController?.resumeRecording()
    }

    fun finishVoiceRecording() {
        voiceCaptureController?.finishRecording()
    }

    fun cancelVoiceRecording() {
        voiceCaptureController?.cancelRecording()
    }

    fun dismissVoiceCapture() {
        voiceCaptureController?.dismissSheet()
    }

    fun confirmVoiceInlineInsert() {
        voiceCaptureController?.confirmInlineInsert()
    }

    fun submitVoiceTask() {
        val controller = voiceCaptureController ?: return
        val projectKeyBeforeSubmit = controller.state.value.effectiveProjectKey
        viewModelScope.launch {
            val outcome = controller.submitVoiceTask(
                senderDeviceName = deviceDisplayName,
                isOnline = connectionStateFlow.value is ConnectionState.Connected,
                driveInboxRoot = driveInboxRoot,
            )
            if (outcome != null) {
                val confirmation = controller.state.value.lastDeliveryConfirmation
                    ?: VoiceDeliveryConfirmationPresenter.fromOutcome(
                        outcome = outcome,
                        projectKey = projectKeyBeforeSubmit,
                        appText = appText,
                        createdAtEpochMs = System.currentTimeMillis(),
                    )
                voiceDeliveryConfirmationFlow.value = confirmation
                captureMessageFlow.value = confirmation.headline
                onVoiceDeliveryConfirmed(confirmation)
            }
        }
    }

    fun setVoiceUndoWindowSeconds(seconds: Int) {
        val clamped = VoiceUndoWindowConfig.clampSeconds(seconds)
        latestVoiceUndoSeconds = clamped
        voiceCaptureController?.setUndoWindowSeconds(clamped)
        viewModelScope.launch {
            preferencesStore.setVoiceUndoWindowSeconds(clamped)
        }
    }

    fun handleVoiceEntryIntentExtras(
        action: String?,
        extras: Map<String, String?>,
        hasMicrophoneHardware: Boolean,
        hasRecordAudioPermission: Boolean,
        isPermanentlyDenied: Boolean,
    ): Boolean {
        val request = VoiceEntryIntentContract.parseQuickCaptureLaunch(action, extras) ?: return false
        val controller = voiceCaptureController ?: return false
        controller.openQuickVoiceEntry(
            source = request.source,
            undoWindowSeconds = latestVoiceUndoSeconds,
            instantSendEnabled = request.useInstantSendUndoWindow,
            preselectedProject = request.preselectedProject ?: selectedProjectFlow.value,
        )
        if (request.autoStartRecording) {
            controller.startRecording(
                hasMicrophoneHardware = hasMicrophoneHardware,
                hasRecordAudioPermission = hasRecordAudioPermission,
                isPermanentlyDenied = isPermanentlyDenied,
            )
        }
        return true
    }

    fun handleVoiceDeliveryIntentExtras(
        action: String?,
        extras: Map<String, String?>,
    ): Boolean {
        val target = VoiceEntryIntentContract.parseDeliveryTapTarget(action, extras) ?: return false
        routeVoiceDeliveryTapTarget(target)
        return true
    }

    fun tickVoiceUndoWindow() {
        val ready = voiceCaptureController?.tickUndoWindow() == true
        if (ready) {
            submitVoiceTask()
        }
    }

    fun undoPendingVoiceSend() {
        voiceCaptureController?.undoPendingSend()
        captureMessageFlow.value = appText.get(R.string.voice_task_cancelled)
    }

    fun editPendingVoiceSend() {
        voiceCaptureController?.pauseUndoForEdit()
    }

    fun sendVoiceNowFromUndo() {
        if (voiceCaptureController?.triggerSendNowFromUndo() == true) {
            submitVoiceTask()
        }
    }

    fun onTapVoiceDeliveryConfirmation() {
        val confirmation = voiceDeliveryConfirmationFlow.value ?: return
        routeVoiceDeliveryTapTarget(confirmation.tapTarget)
    }

    fun dismissVoiceDeliveryConfirmation() {
        voiceDeliveryConfirmationFlow.value = null
    }

    fun dismissVoiceDeliveryStatusSheet() {
        showVoiceDeliveryStatusSheetFlow.value = false
    }

    private fun routeVoiceDeliveryTapTarget(target: VoiceDeliveryTapTarget) {
        when (target) {
            is VoiceDeliveryTapTarget.OpenTicket -> {
                showVoiceDeliveryStatusSheetFlow.value = false
                selectDestination(PqDestination.PROJECTS)
                val targetProject = target.projectKey ?: selectedProjectFlow.value
                if (!targetProject.isNullOrBlank()) {
                    selectProject(targetProject, openDetail = true)
                }
                captureMessageFlow.value = if (!targetProject.isNullOrBlank()) {
                    appText.get(R.string.vm_opened_ticket_project, targetProject, target.ticketId)
                } else {
                    appText.get(R.string.vm_opened_ticket, target.ticketId)
                }
            }

            is VoiceDeliveryTapTarget.OpenDeliveryStatusList -> {
                highlightedVoicePacketIdFlow.value = target.packetId.takeIf { it.isNotBlank() }
                selectDestination(PqDestination.HOME)
                showVoiceDeliveryStatusSheetFlow.value = true
            }
        }
    }

    fun flushVoiceQueueNow() {
        onVoiceQueueFlushRequested()
        viewModelScope.launch {
            if (connectionStateFlow.value is ConnectionState.Connected) {
                bridgeManager?.flushPendingCapturesNow()
            }
            voiceDeliveryReconciler.reconcile(
                driveInboxRoot = driveInboxRoot,
                activeWorkers = snapshotCache.state.value.snapshot?.workers.orEmpty(),
            )
        }
        bridgeManager?.triggerReconnect()
    }

    private fun loadProjectsJsonRegistry() {
        val root = driveInboxRoot ?: return
        val file = File(root, "projects.json")
        if (!file.isFile) return
        val raw = runCatching { file.readText(Charsets.UTF_8) }.getOrNull().orEmpty()
        if (raw.isNotBlank()) {
            projectsJsonRegistryFlow.value = VoiceRoutingHintAnalyzer.parseProjectsJson(raw)
        }
    }

    private fun updateNotificationSettings(transform: (NotificationSettings) -> NotificationSettings) {
        val next = transform(latestNotificationSettings)
        latestNotificationSettings = next
        viewModelScope.launch {
            preferencesStore.setNotificationSettings(next)
            notifyScheduleChanged()
        }
    }

    private fun notifyScheduleChanged() {
        val profile = pairedProfileFlow.value
        onBackgroundSyncScheduleChanged(
            profile != null,
            profile?.revoked == true,
            latestNotificationSettings,
            syncBackoffFlow.value,
        )
    }

    override fun onCleared() {
        specReaderController.releaseMedia()
        bridgeManager?.stop()
        super.onCleared()
    }

    class Factory(
        private val snapshotCache: PortfolioSnapshotCache,
        private val captureQueue: OfflineCaptureQueueStore,
        private val preferencesStore: AppPreferencesStore,
        private val deviceDisplayName: String,
        private val appText: AppText,
        private val bridgeManager: BridgeConnectionManager? = null,
        private val remoteBuildCacheRoot: File? = null,
        private val buildReadyListener: BuildReadyEventListener? = null,
        private val alertDeduplicationStore: AlertDeduplicationStore = InMemoryAlertDeduplicationStore(),
        private val notificationPoster: NotificationPoster = NotificationPoster { false },
        private val syncBackoffStore: SyncBackoffStore = InMemorySyncBackoffStore(),
        private val initialHasNotificationPermission: Boolean = true,
        private val onBackgroundSyncScheduleChanged: (
            isPaired: Boolean,
            isRevoked: Boolean,
            settings: NotificationSettings,
            backoffState: SyncBackoffState,
        ) -> Unit = { _, _, _, _ -> },
        private val triageCacheStore: TriageAndReaderCacheStore? = null,
        private val deviceTestQueueStore: OfflineDeviceTestQueueStore? = null,
        private val shareStorageDir: File? = null,
        private val screenshotCompressor: ((sourceBytes: ByteArray, maxBytes: Int) -> ByteArray?)? = null,
        private val inlineVoiceDictationSeam: InlineVoiceDictationSeam = UnavailableInlineVoiceDictationSeam,
        private val voiceAudioRecorder: VoiceAudioRecorderEngine? = null,
        private val speechTranscriptionEngine: SpeechTranscriptionEngine? = null,
        private val voiceClipsDir: File? = null,
        private val driveInboxRoot: File? = null,
        private val onVoiceQueueFlushRequested: () -> Unit = {},
        private val readerVoiceEngine: VoicePlaybackEngine = NoOpVoicePlaybackEngine,
        private val onVoiceDeliveryConfirmed: (VoiceDeliveryConfirmation) -> Unit = {},
    ) : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T {
            return PqControlViewModel(
                snapshotCache = snapshotCache,
                captureQueue = captureQueue,
                preferencesStore = preferencesStore,
                deviceDisplayName = deviceDisplayName,
                appText = appText,
                bridgeManager = bridgeManager,
                remoteBuildCacheRoot = remoteBuildCacheRoot,
                buildReadyListener = buildReadyListener,
                alertDeduplicationStore = alertDeduplicationStore,
                notificationPoster = notificationPoster,
                syncBackoffStore = syncBackoffStore,
                initialHasNotificationPermission = initialHasNotificationPermission,
                onBackgroundSyncScheduleChanged = onBackgroundSyncScheduleChanged,
                triageCacheStore = triageCacheStore,
                deviceTestQueueStore = deviceTestQueueStore,
                shareStorageDir = shareStorageDir,
                screenshotCompressor = screenshotCompressor,
                inlineVoiceDictationSeam = inlineVoiceDictationSeam,
                voiceAudioRecorder = voiceAudioRecorder,
                speechTranscriptionEngine = speechTranscriptionEngine,
                voiceClipsDir = voiceClipsDir,
                driveInboxRoot = driveInboxRoot,
                onVoiceQueueFlushRequested = onVoiceQueueFlushRequested,
                readerVoiceEngine = readerVoiceEngine,
                onVoiceDeliveryConfirmed = onVoiceDeliveryConfirmed,
            ) as T
        }
    }
}
