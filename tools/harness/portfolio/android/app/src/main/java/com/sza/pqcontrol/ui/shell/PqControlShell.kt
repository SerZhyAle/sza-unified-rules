package com.sza.pqcontrol.ui.shell

import com.sza.pqcontrol.ui.text.rememberAppText
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AddComment
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material.icons.outlined.Memory
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.Speed
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.prefs.ThemeMode
import com.sza.pqcontrol.data.prefs.UiSizeProfile
import com.sza.pqcontrol.domain.build.BuildStage
import com.sza.pqcontrol.domain.build.RemoteBuildSessionState
import com.sza.pqcontrol.domain.lab.LabAccessGateResolver
import com.sza.pqcontrol.domain.lab.LabTargetFilter
import com.sza.pqcontrol.domain.lab.LabTargetItem
import com.sza.pqcontrol.domain.lab.StageScreenshotViewerState
import com.sza.pqcontrol.domain.lab.TestLabPanelState
import com.sza.pqcontrol.domain.limits.ProviderLimitActionFeedback
import com.sza.pqcontrol.domain.notifications.AlertChannel
import com.sza.pqcontrol.domain.notifications.NotificationSettings
import com.sza.pqcontrol.domain.notifications.QuietHoursConfig
import com.sza.pqcontrol.domain.notifications.SyncBackoffState
import com.sza.pqcontrol.ui.notifications.NotificationSettingsSection
import com.sza.pqcontrol.domain.model.BridgeProfile
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.NightlyHealthDot
import com.sza.pqcontrol.domain.model.NightlyHealthStatus
import com.sza.pqcontrol.domain.model.OfflineBannerState
import com.sza.pqcontrol.domain.model.OfflineCaptureQueueItem
import com.sza.pqcontrol.domain.model.PairingPayload
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.ProjectPrivateQueue
import com.sza.pqcontrol.domain.model.ProjectSummary
import com.sza.pqcontrol.domain.model.ProviderLimitHold
import com.sza.pqcontrol.domain.projects.AdaptiveProjectsPaneResolver
import com.sza.pqcontrol.domain.projects.ProjectDirectoryQuery
import com.sza.pqcontrol.domain.projects.ProjectListFilter
import com.sza.pqcontrol.domain.projects.ProjectListSort
import com.sza.pqcontrol.domain.projects.ProjectsDirectoryEngine
import com.sza.pqcontrol.domain.projects.ProjectsPaneMode
import com.sza.pqcontrol.domain.projects.TicketSteeringAction
import com.sza.pqcontrol.domain.projects.TicketSteeringFeedback
import com.sza.pqcontrol.domain.runner.GuidedRunnerPanelState
import com.sza.pqcontrol.domain.runner.RunnerAccessGateResolver
import com.sza.pqcontrol.domain.runner.RunnerFilter
import com.sza.pqcontrol.domain.runner.SkillOrScriptCatalogItem
import com.sza.pqcontrol.domain.sessions.InteractiveSessionsUiState
import com.sza.pqcontrol.domain.sessions.LiveDesktopSessionsProjector
import com.sza.pqcontrol.domain.sessions.LiveSessionsFilter
import com.sza.pqcontrol.domain.sessions.LiveSessionsPanelState
import com.sza.pqcontrol.domain.sessions.RemoteAgentRuntime
import com.sza.pqcontrol.domain.sessions.RemoteSessionSpecialKey
import com.sza.pqcontrol.domain.sessions.SessionAccessGateResolver
import com.sza.pqcontrol.domain.sessions.SessionChatItem
import com.sza.pqcontrol.domain.sessions.SessionViewMode
import com.sza.pqcontrol.domain.sessions.SessionWorkflowPreset
import com.sza.pqcontrol.domain.sessions.isInlineVoiceDictationAvailable
import com.sza.pqcontrol.domain.workers.ForceKillStep
import com.sza.pqcontrol.domain.workers.LiveWorkerFeedState
import com.sza.pqcontrol.domain.workers.WorkerSteeringFeedback
import com.sza.pqcontrol.ui.build.RemoteBuildDeliverSheet
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.OfflineStatusBanner
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.home.MissionControlHomeScreen
import com.sza.pqcontrol.ui.home.SteeringAction
import com.sza.pqcontrol.ui.home.StopConfirmationState
import com.sza.pqcontrol.ui.lab.StageScreenshotViewerSheet
import com.sza.pqcontrol.ui.lab.TestLabAndStageViewerScreen
import com.sza.pqcontrol.ui.limits.ProviderLimitsScreen
import com.sza.pqcontrol.ui.pairing.GuidedPairingDialog
import com.sza.pqcontrol.ui.pairing.QrScannerSeam
import com.sza.pqcontrol.ui.projects.ProjectPrivateQueuePane
import com.sza.pqcontrol.ui.projects.ProjectsDirectoryPane
import com.sza.pqcontrol.ui.runner.GuidedSkillScriptRunnerScreen
import com.sza.pqcontrol.ui.sessions.InteractiveSessionScreen
import com.sza.pqcontrol.ui.sessions.LiveDesktopSessionsScreen
import com.sza.pqcontrol.ui.sessions.SelectiveSessionLauncherSheet
import com.sza.pqcontrol.ui.sessions.WaitingAmberBadge
import com.sza.pqcontrol.reader.MobileReportKind
import com.sza.pqcontrol.reader.TicketAttachmentDescriptor
import com.sza.pqcontrol.reader.VoiceClipPlaybackState
import com.sza.pqcontrol.share.ShareChooserUiState
import com.sza.pqcontrol.triage.DeviceTestCard
import com.sza.pqcontrol.triage.DeviceTestDecisionKind
import com.sza.pqcontrol.triage.ManualTestPlatformKind
import com.sza.pqcontrol.triage.OwnerActionCard
import com.sza.pqcontrol.triage.QuizOptionCard
import com.sza.pqcontrol.triage.SharedQuizQuestionGroup
import com.sza.pqcontrol.triage.SpecApprovalCard
import com.sza.pqcontrol.triage.TriageTabKind
import com.sza.pqcontrol.ui.reader.ImageLightboxState
import com.sza.pqcontrol.ui.reader.MobileReportReaderScreen
import com.sza.pqcontrol.ui.reader.MobileReportReaderUiState
import com.sza.pqcontrol.ui.reader.SpecReaderScreen
import com.sza.pqcontrol.ui.reader.SpecReaderUiState
import com.sza.pqcontrol.ui.share.ShareChooserSheet
import com.sza.pqcontrol.ui.triage.DeviceTestSignOffSheet
import com.sza.pqcontrol.ui.triage.DeviceTestsTabPane
import com.sza.pqcontrol.ui.triage.DeviceTestsTabUiState
import com.sza.pqcontrol.ui.triage.TriageDeckScreen
import com.sza.pqcontrol.ui.triage.TriageDeckUiState
import com.sza.pqcontrol.ui.triage.TriageDeckUiReducer
import com.sza.pqcontrol.domain.voice.VoiceCaptureMode
import com.sza.pqcontrol.domain.voice.VoiceCaptureSessionState
import com.sza.pqcontrol.domain.voice.VoiceDeliveryConfirmation
import com.sza.pqcontrol.domain.voice.VoiceLanguage
import com.sza.pqcontrol.domain.voice.VoiceTaskType
import com.sza.pqcontrol.domain.voice.VoiceUndoWindowConfig
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import com.sza.pqcontrol.ui.voice.InlineVoiceDictationSheet
import com.sza.pqcontrol.ui.voice.VoiceCaptureSheet
import com.sza.pqcontrol.ui.voice.VoiceDeliveryConfirmationChip
import com.sza.pqcontrol.ui.voice.VoiceDeliveryStatusSheet
import com.sza.pqcontrol.ui.workers.LiveWorkersScreen

data class TriageSuiteUiState(
    val isTriageDeckOpen: Boolean = false,
    val isSpecReaderOpen: Boolean = false,
    val isReportReaderOpen: Boolean = false,
    val triageDeckState: TriageDeckUiState = TriageDeckUiReducer.reduce(
        snapshot = null,
        selectedTab = TriageTabKind.APPROVALS,
        selectedProject = null,
        isOnline = false,
        isLoading = false,
        isFromCache = false,
        busyTargetKey = null,
        activeSheet = com.sza.pqcontrol.ui.triage.TriageSheetState.Hidden,
        feedback = null,
    ),
    val specReaderState: SpecReaderUiState = SpecReaderUiState(isOnline = false),
    val specVoicePlaybackState: VoiceClipPlaybackState = VoiceClipPlaybackState(),
    val reportReaderState: MobileReportReaderUiState = MobileReportReaderUiState(isOnline = false),
)

data class PqControlUiState(
    val destination: PqDestination = PqDestination.HOME,
    val snapshot: PortfolioSnapshot? = null,
    val banner: OfflineBannerState,
    val selectedProjectKey: String? = null,
    val queuedItems: List<OfflineCaptureQueueItem> = emptyList(),
    val themeMode: ThemeMode = ThemeMode.SYSTEM,
    val sizeProfile: UiSizeProfile = UiSizeProfile.ORDINARY,
    val lastCaptureMessage: String? = null,
    val connectionState: ConnectionState = ConnectionState.Unpaired,
    val pairedProfile: BridgeProfile? = null,
    val showPairingDialog: Boolean = false,
    val pairingInProgress: Boolean = false,
    val pairingError: String? = null,
    val projectQuery: ProjectDirectoryQuery = ProjectDirectoryQuery(),
    val isQueueDetailOpen: Boolean = false,
    val steeringBusyTicketId: String? = null,
    val steeringFeedback: TicketSteeringFeedback? = null,
    val queueLoadingMoreProjectKey: String? = null,
    val queueSectionFilter: String = "all",
    val queueSearchQuery: String = "",
    val homeSteeringInFlight: SteeringAction? = null,
    val stopConfirmation: StopConfirmationState = StopConfirmationState.Hidden,
    val homeSteeringFeedback: String? = null,
    val homeSteeringFeedbackIsError: Boolean = false,
    val workerFeedState: LiveWorkerFeedState = LiveWorkerFeedState(),
    val stopAfterPassSlots: Set<String> = emptySet(),
    val forceKillStep: ForceKillStep = ForceKillStep.Idle,
    val workerSteeringBusySlot: String? = null,
    val workerSteeringFeedback: WorkerSteeringFeedback? = null,
    val limitActionBusyPoolKey: String? = null,
    val limitActionFeedback: ProviderLimitActionFeedback? = null,
    val remoteBuilds: Map<String, RemoteBuildSessionState> = emptyMap(),
    val activeBuildSheetProjectKey: String? = null,
    val notificationSettings: NotificationSettings = NotificationSettings(),
    val hasNotificationPermission: Boolean = true,
    val notificationPermissionDeniedGuidance: String? = null,
    val backgroundSyncBackoff: SyncBackoffState = SyncBackoffState(),
    val lastAlertRouteNotice: String? = null,
    val liveSessionsPanel: LiveSessionsPanelState = LiveSessionsPanelState(),
    val interactiveSessionsUi: InteractiveSessionsUiState = InteractiveSessionsUiState(),
    val skillScriptRunnerPanel: GuidedRunnerPanelState = GuidedRunnerPanelState(),
    val testLabPanel: TestLabPanelState = TestLabPanelState(),
    val deviceTestSignOffState: DeviceTestsTabUiState = DeviceTestsTabUiState(),
    val shareChooserState: ShareChooserUiState = ShareChooserUiState(),
    val voiceCaptureState: VoiceCaptureSessionState = VoiceCaptureSessionState(),
    val triageSuite: TriageSuiteUiState = TriageSuiteUiState(),
    val voiceUndoWindowSeconds: Int = VoiceUndoWindowConfig.DEFAULT_SECONDS,
    val voiceDeliveryConfirmation: VoiceDeliveryConfirmation? = null,
    val showVoiceDeliveryStatusSheet: Boolean = false,
    val highlightedVoicePacketId: String? = null,
)

private fun destinationIcon(destination: PqDestination): ImageVector = when (destination) {
    PqDestination.HOME -> Icons.Outlined.Home
    PqDestination.PROJECTS -> Icons.Outlined.Folder
    PqDestination.WORKERS -> Icons.Outlined.Memory
    PqDestination.LIMITS -> Icons.Outlined.Speed
    PqDestination.SETTINGS -> Icons.Outlined.Settings
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun PqControlShell(
    state: PqControlUiState,
    widthBucket: WindowWidthBucket,
    seams: PqExtensionSeams,
    onSelectDestination: (PqDestination) -> Unit,
    onSelectProject: (String) -> Unit,
    onEnqueueTextTask: (projectKey: String?, text: String) -> Unit,
    onSelectThemeMode: (ThemeMode) -> Unit,
    onSelectSizeProfile: (UiSizeProfile) -> Unit,
    onOpenPairing: () -> Unit = { seams.bridgeClient?.openPairingFlow() },
    onDismissPairing: () -> Unit = {},
    onSubmitPairingPayload: (PairingPayload) -> Unit = {},
    onReconnectBridge: () -> Unit = {},
    onUnpairBridge: () -> Unit = {},
    onCloseProjectQueue: () -> Unit = {},
    onProjectSearchChange: (String) -> Unit = {},
    onSelectProjectFilter: (ProjectListFilter) -> Unit = {},
    onSelectProjectSort: (ProjectListSort) -> Unit = {},
    onClearProjectFilters: () -> Unit = {},
    onRefreshProjectQueue: (String) -> Unit = {},
    onLoadMoreProjectQueue: (String) -> Unit = {},
    onLoadAllProjectQueue: (String) -> Unit = {},
    onUpdateQueueFilter: (projectKey: String, section: String, query: String) -> Unit = { _, _, _ -> },
    onSteerTicket: (projectKey: String, ticketId: String, action: TicketSteeringAction) -> Unit = { _, _, _ -> },
    onDismissSteeringFeedback: () -> Unit = {},
    onPausePortfolio: () -> Unit = {},
    onResumePortfolio: () -> Unit = {},
    onRequestStopPortfolio: () -> Unit = {},
    onCancelStopPortfolio: () -> Unit = {},
    onConfirmStopPortfolio: () -> Unit = {},
    onRefreshDashboard: () -> Unit = {},
    onTriageUnavailable: () -> Unit = {},
    onWorkerScrolledUp: (String) -> Unit = {},
    onWorkerReachedBottom: (String) -> Unit = {},
    onJumpWorkerToLatest: (String) -> Unit = {},
    onStopWorkerAfterPass: (String) -> Unit = {},
    onRequestForceKill: (slotId: String, projectKey: String, ticketId: String) -> Unit = { _, _, _ -> },
    onConfirmForceKillStepOne: () -> Unit = {},
    onConfirmForceKillStepTwo: () -> Unit = {},
    onDismissForceKillDialog: () -> Unit = {},
    onDismissWorkerSteeringFeedback: () -> Unit = {},
    onClearProviderLimit: (ProviderLimitHold) -> Unit = {},
    onDismissLimitActionFeedback: () -> Unit = {},
    onOpenBuildDeliverSheet: (String) -> Unit = {},
    onDismissBuildDeliverSheet: () -> Unit = {},
    onTriggerRemoteBuild: (String) -> Unit = {},
    onTapInstallBuild: (String) -> Unit = {},
    onSetAlertsEnabled: (Boolean) -> Unit = {},
    onRequestNotificationPermissionPrompt: () -> Unit = {},
    onOpenNotificationSettings: () -> Unit = {},
    onSetAlertChannelEnabled: (AlertChannel, Boolean) -> Unit = { _, _ -> },
    onUpdateQuietHours: (QuietHoursConfig) -> Unit = {},
    onSetBackgroundSyncEnabled: (Boolean) -> Unit = {},
    onOpenBatterySettings: () -> Unit = {},
    onOpenLiveSessions: (String?) -> Unit = {},
    onCloseLiveSessions: () -> Unit = {},
    onRefreshLiveSessions: () -> Unit = {},
    onSelectLiveSessionsFilter: (LiveSessionsFilter) -> Unit = {},
    onUpdateLiveSessionsSearch: (String) -> Unit = {},
    onAttachDesktopSession: (String) -> Unit = {},
    onDetachLocalSessionView: () -> Unit = {},
    onOpenSessionLauncher: (projectKey: String, ticketId: String?) -> Unit = { _, _ -> },
    onDismissSessionLauncher: () -> Unit = {},
    onSelectLauncherRuntime: (RemoteAgentRuntime) -> Unit = {},
    onSelectLauncherPreset: (SessionWorkflowPreset) -> Unit = {},
    onLauncherPromptChange: (String) -> Unit = {},
    onInvokeLauncherVoice: () -> Unit = {},
    onSubmitSessionLaunch: () -> Unit = {},
    onDismissSessionsFeedback: () -> Unit = {},
    onSelectSessionViewMode: (sessionId: String, mode: SessionViewMode) -> Unit = { _, _ -> },
    onToggleSessionToolCall: (sessionId: String, itemId: String) -> Unit = { _, _ -> },
    onSessionScrolledUp: (sessionId: String, mode: SessionViewMode) -> Unit = { _, _ -> },
    onSessionReachedBottom: (sessionId: String, mode: SessionViewMode, seq: Long, itemCount: Int) -> Unit = { _, _, _, _ -> },
    onJumpSessionToLatest: (sessionId: String, mode: SessionViewMode, seq: Long, itemCount: Int) -> Unit = { _, _, _, _ -> },
    onSessionReplyDraftChange: (sessionId: String, text: String) -> Unit = { _, _ -> },
    onSendSessionReply: (sessionId: String) -> Unit = {},
    onInvokeSessionReplyVoice: (sessionId: String, projectKey: String?, ticketId: String?) -> Unit = { _, _, _ -> },
    onSendSessionQuickChip: (sessionId: String, chip: SessionChatItem.QuickPromptChip) -> Unit = { _, _ -> },
    onSendSessionSpecialKey: (sessionId: String, key: RemoteSessionSpecialKey) -> Unit = { _, _ -> },
    onInterruptSession: (sessionId: String) -> Unit = {},
    onRequestStopSession: (sessionId: String, sessionTitle: String) -> Unit = { _, _ -> },
    onConfirmStopSession: (sessionId: String) -> Unit = {},
    onCancelStopSession: (sessionId: String) -> Unit = {},
    onDismissSessionInteractiveFeedback: (sessionId: String) -> Unit = {},
    onOpenSkillScriptRunner: (projectKey: String?, ticketId: String?) -> Unit = { _, _ -> },
    onCloseSkillScriptRunner: () -> Unit = {},
    onRefreshSkillScriptCatalog: () -> Unit = {},
    onSelectRunnerFilter: (RunnerFilter) -> Unit = {},
    onUpdateRunnerSearch: (String) -> Unit = {},
    onSelectRunnerItem: (SkillOrScriptCatalogItem) -> Unit = {},
    onDismissRunnerDraft: () -> Unit = {},
    onUpdateRunnerDraftProject: (String) -> Unit = {},
    onUpdateRunnerDraftTicket: (String) -> Unit = {},
    onUpdateRunnerDraftParameter: (name: String, value: String) -> Unit = { _, _ -> },
    onSubmitRunnerDraft: () -> Unit = {},
    onConfirmRunnerDoubleStepOne: () -> Unit = {},
    onConfirmRunnerDoubleStepTwo: () -> Unit = {},
    onDismissRunnerDoubleConfirm: () -> Unit = {},
    onDismissRunnerFeedback: () -> Unit = {},
    onOpenTestLab: (String?) -> Unit = {},
    onCloseTestLab: () -> Unit = {},
    onRefreshTestLab: () -> Unit = {},
    onSelectTestLabFilter: (LabTargetFilter) -> Unit = {},
    onUpdateTestLabSearch: (String) -> Unit = {},
    onSelectTestLabTarget: (String) -> Unit = {},
    onToggleTestLabOwnerHold: (LabTargetItem) -> Unit = {},
    onWakeTestLabStage: (LabTargetItem) -> Unit = {},
    onSleepTestLabStage: (LabTargetItem) -> Unit = {},
    onCaptureTestLabScreenshot: (LabTargetItem) -> Unit = {},
    onRefreshActiveTestLabScreenshot: () -> Unit = {},
    onDismissTestLabScreenshot: () -> Unit = {},
    onUpdateTestLabScreenshotTransform: (Float, Float, Float, Float, Float) -> Unit = { _, _, _, _, _ -> },
    onToggleTestLabScreenshotDoubleTap: () -> Unit = {},
    onResetTestLabScreenshotZoom: () -> Unit = {},
    onStepTestLabScreenshotZoom: (Boolean, Float, Float) -> Unit = { _, _, _ -> },
    onDismissTestLabFeedback: () -> Unit = {},
    onChooseShareNewTask: () -> Unit = {},
    onChooseShareAttachToActiveTest: () -> Unit = {},
    onBackToShareChooser: () -> Unit = {},
    onSelectShareImage: (Int) -> Unit = {},
    onUpdateShareTaskProjectKey: (String) -> Unit = {},
    onUpdateShareTaskText: (String) -> Unit = {},
    onSubmitShareNewTask: () -> Unit = {},
    onSelectShareActiveTest: (DeviceTestCard) -> Unit = {},
    onDismissShareChooser: () -> Unit = {},
    onSelectDeviceTestDecision: (DeviceTestDecisionKind) -> Unit = {},
    onUpdateDeviceTestNote: (String) -> Unit = {},
    onStartDeviceTestInlineDictation: () -> Unit = {},
    onLaunchDeviceTestPhotoPicker: () -> Unit = {},
    onRemoveDeviceTestScreenshot: () -> Unit = {},
    onSubmitDeviceTestSignOff: () -> Unit = {},
    onDismissDeviceTestSignOffSheet: () -> Unit = {},
    onSelectVoiceLanguage: (VoiceLanguage) -> Unit = {},
    onStartVoiceRecording: () -> Unit = {},
    onPauseVoiceRecording: () -> Unit = {},
    onResumeVoiceRecording: () -> Unit = {},
    onFinishVoiceRecording: () -> Unit = {},
    onCancelVoiceRecording: () -> Unit = {},
    onPollVoiceMeterTick: () -> Unit = {},
    onVoiceEditableTextChange: (String) -> Unit = {},
    onSelectVoiceProjectOverride: (String?) -> Unit = {},
    onSelectVoiceTaskTypeOverride: (VoiceTaskType?) -> Unit = {},
    onToggleVoicePin: (Boolean) -> Unit = {},
    onOpenVoiceAppSettings: () -> Unit = {},
    onSubmitVoiceTask: () -> Unit = {},
    onConfirmVoiceInlineInsert: () -> Unit = {},
    onFlushVoiceQueue: () -> Unit = {},
    onDismissVoiceCapture: () -> Unit = {},
    onTickVoiceUndoWindow: () -> Unit = {},
    onUndoPendingVoiceSend: () -> Unit = {},
    onEditPendingVoiceSend: () -> Unit = {},
    onSendVoiceNowFromUndo: () -> Unit = {},
    onSetVoiceUndoWindowSeconds: (Int) -> Unit = {},
    onTapVoiceDeliveryConfirmation: () -> Unit = {},
    onDismissVoiceDeliveryConfirmation: () -> Unit = {},
    onDismissVoiceDeliveryStatusSheet: () -> Unit = {},
    onOpenTriageDeck: (TriageTabKind?) -> Unit = {},
    onCloseTriageDeck: () -> Unit = {},
    onRefreshTriageDeck: () -> Unit = {},
    onSelectTriageTab: (TriageTabKind) -> Unit = {},
    onSelectTriageProjectFilter: (String?) -> Unit = {},
    onRequestApproveSpec: (SpecApprovalCard) -> Unit = {},
    onConfirmApproveSpec: () -> Unit = {},
    onOpenRequestChangesSheet: (SpecApprovalCard) -> Unit = {},
    onUpdateRequestChangesText: (String) -> Unit = {},
    onSubmitRequestChanges: () -> Unit = {},
    onOpenRejectSpecSheet: (SpecApprovalCard) -> Unit = {},
    onUpdateRejectReasonText: (String) -> Unit = {},
    onSubmitRejectSpec: () -> Unit = {},
    onAnswerTriageQuestion: (SharedQuizQuestionGroup, QuizOptionCard) -> Unit = { _, _ -> },
    onOpenOwnerActionDoneSheet: (OwnerActionCard) -> Unit = {},
    onUpdateOwnerActionObservedText: (String) -> Unit = {},
    onSubmitOwnerActionDone: () -> Unit = {},
    onDeferOwnerAction: (OwnerActionCard) -> Unit = {},
    onStartTriageInlineDictation: () -> Unit = {},
    onDismissTriageSheet: () -> Unit = {},
    onDismissTriageFeedback: () -> Unit = {},
    onSelectDeviceTestPlatform: (ManualTestPlatformKind) -> Unit = {},
    onOpenDeviceTestSignOff: (DeviceTestCard, DeviceTestDecisionKind) -> Unit = { _, _ -> },
    onFlushOfflineDeviceTests: () -> Unit = {},
    onDismissDeviceTestFeedback: () -> Unit = {},
    onOpenSpecReader: (projectKey: String, ticketId: String) -> Unit = { _, _ -> },
    onCloseSpecReader: () -> Unit = {},
    onRefreshSpecReader: () -> Unit = {},
    onOpenSpecImageLightbox: (TicketAttachmentDescriptor) -> Unit = {},
    onUpdateSpecImageTransform: (Float, Float, Float, Float, Float) -> Unit = { _, _, _, _, _ -> },
    onDoubleTapSpecImageZoom: () -> Unit = {},
    onResetSpecImageZoom: () -> Unit = {},
    onCloseSpecImageLightbox: () -> Unit = {},
    onToggleSpecVoiceClip: (TicketAttachmentDescriptor) -> Unit = {},
    onSeekSpecVoice: (Float) -> Unit = {},
    onPollSpecVoiceProgress: () -> Unit = {},
    onReleaseSpecReaderMedia: () -> Unit = {},
    onCloseReportReader: () -> Unit = {},
    onSelectReportKind: (MobileReportKind) -> Unit = {},
    onRefreshReportReader: () -> Unit = {},
    qrScanner: QrScannerSeam? = null,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val layout = AdaptiveShellLayoutResolver.resolve(widthBucket)
    var showCaptureDialog by remember { mutableStateOf(false) }
    var quickBarExpanded by rememberSaveable { mutableStateOf(false) }
    val sessionsOnline = state.connectionState is ConnectionState.Connected
    val appText = rememberAppText()
    val sessionAccessGate = remember(
        appText,
        state.connectionState,
        state.liveSessionsPanel.highRiskGrantStatus,
        state.liveSessionsPanel.lastHighRiskRefusal,
    ) {
        SessionAccessGateResolver.resolve(
            connectionState = state.connectionState,
            highRiskGrantStatus = state.liveSessionsPanel.highRiskGrantStatus,
            lastHighRiskRefusal = state.liveSessionsPanel.lastHighRiskRefusal,
            text = appText,
        )
    }
    val runnerAccessGate = remember(
        appText,
        state.connectionState,
        state.skillScriptRunnerPanel.highRiskGrantStatus,
        state.skillScriptRunnerPanel.lastHighRiskRefusal,
    ) {
        RunnerAccessGateResolver.resolve(
            connectionState = state.connectionState,
            highRiskGrantStatus = state.skillScriptRunnerPanel.highRiskGrantStatus,
            lastHighRiskRefusal = state.skillScriptRunnerPanel.lastHighRiskRefusal,
            text = appText,
        )
    }
    val inlineVoiceAvailable = isInlineVoiceDictationAvailable(
        voiceCaptureSeam = seams.voiceCapture,
        inlineVoiceSeam = seams.inlineVoiceDictation,
    )
    val waitingSessionsCount = remember(state.liveSessionsPanel.sessions) {
        LiveDesktopSessionsProjector.waitingCount(state.liveSessionsPanel.sessions)
    }
    val labAccessGate = remember(
        appText,
        state.connectionState,
        state.testLabPanel.highRiskGrantStatus,
        state.testLabPanel.everydayGrantStatus,
        state.testLabPanel.lastGrantRefusal,
    ) {
        LabAccessGateResolver.resolve(
            connectionState = state.connectionState,
            highRiskGrantStatus = state.testLabPanel.highRiskGrantStatus,
            everydayGrantStatus = state.testLabPanel.everydayGrantStatus,
            lastGrantRefusal = state.testLabPanel.lastGrantRefusal,
            appText = appText,
        )
    }

    val body: @Composable (Modifier) -> Unit = { contentModifier ->
        Column(
            modifier = contentModifier
                .fillMaxSize()
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            OfflineStatusBanner(banner = state.banner)
            val deliveryConfirmation = state.voiceDeliveryConfirmation
            if (deliveryConfirmation != null) {
                VoiceDeliveryConfirmationChip(
                    confirmation = deliveryConfirmation,
                    onTap = onTapVoiceDeliveryConfirmation,
                    onDismiss = onDismissVoiceDeliveryConfirmation,
                )
            }
            if ((seams.remoteSessions?.isAvailable == true || seams.guidedRunner?.isAvailable == true || seams.testLab?.isAvailable == true || seams.triage?.isAvailable == true) &&
                !state.liveSessionsPanel.isOpen &&
                !state.skillScriptRunnerPanel.isOpen &&
                !state.testLabPanel.isOpen &&
                !state.triageSuite.isTriageDeckOpen &&
                !state.triageSuite.isSpecReaderOpen &&
                !state.triageSuite.isReportReaderOpen
            ) {
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    color = palette.surfaceRaised,
                    border = BorderStroke(
                        LocalPqMetrics.current.borderWidth,
                        if (waitingSessionsCount > 0) palette.warning else palette.border,
                    ),
                    shape = RoundedCornerShape(LocalPqMetrics.current.cornerRadius),
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 12.dp, vertical = 4.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        // On a narrow screen the open panel takes too much of every tab.
                        val collapsible = widthBucket == WindowWidthBucket.COMPACT
                        val showButtons = !collapsible || quickBarExpanded
                        val toggleLabel = stringResource(
                            if (quickBarExpanded) R.string.sessions_quick_bar_collapse else R.string.sessions_quick_bar_expand,
                        )
                        Row(
                            modifier = if (collapsible) {
                                Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 48.dp)
                                    .clickable(onClickLabel = toggleLabel, role = Role.Button) {
                                        quickBarExpanded = !quickBarExpanded
                                    }
                            } else {
                                Modifier
                            },
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = stringResource(R.string.sessions_quick_bar_label),
                                style = MaterialTheme.typography.labelLarge,
                                color = palette.textPrimary,
                                modifier = if (collapsible) Modifier.weight(1f) else Modifier,
                            )
                            if (waitingSessionsCount > 0) {
                                WaitingAmberBadge(
                                    text = stringResource(R.string.sessions_waiting_count_pill, waitingSessionsCount),
                                    contentDesc = stringResource(R.string.sessions_waiting_count_a11y, waitingSessionsCount),
                                )
                            }
                            if (collapsible) {
                                Icon(
                                    imageVector = if (quickBarExpanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                                    contentDescription = null,
                                    tint = palette.textMuted,
                                )
                            }
                        }
                        if (showButtons) FlowRow(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(LocalPqMetrics.current.buttonGap),
                            verticalArrangement = Arrangement.spacedBy(LocalPqMetrics.current.buttonGap),
                        ) {
                            if (seams.triage?.isAvailable == true) {
                                PqActionButton(
                                    label = stringResource(R.string.action_triage_inbox),
                                    behavior = ButtonBehavior.CHILD_NAVIGATION,
                                    rank = ButtonRank.ORDINARY,
                                    onClick = { onOpenTriageDeck(null) },
                                )
                            }
                            if (seams.testLab?.isAvailable == true) {
                                PqActionButton(
                                    label = stringResource(R.string.action_test_lab),
                                    behavior = ButtonBehavior.CHILD_NAVIGATION,
                                    rank = ButtonRank.ORDINARY,
                                    onClick = { onOpenTestLab(null) },
                                )
                            }
                            if (seams.guidedRunner?.isAvailable == true) {
                                PqActionButton(
                                    label = stringResource(R.string.action_skills_scripts),
                                    behavior = ButtonBehavior.CHILD_NAVIGATION,
                                    rank = ButtonRank.ORDINARY,
                                    onClick = { onOpenSkillScriptRunner(state.selectedProjectKey, null) },
                                )
                            }
                            if (seams.remoteSessions?.isAvailable == true) {
                                PqActionButton(
                                    label = stringResource(R.string.action_live_sessions),
                                    behavior = ButtonBehavior.CHILD_NAVIGATION,
                                    rank = if (waitingSessionsCount > 0) ButtonRank.PRIMARY else ButtonRank.ORDINARY,
                                    onClick = { onOpenLiveSessions(null) },
                                )
                            }
                        }
                    }
                }
            }
            Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
                if (state.triageSuite.isSpecReaderOpen) {
                    // System Back closes the overlay on screen instead of leaving the app.
                    BackHandler {
                        if (state.triageSuite.specReaderState.lightbox == ImageLightboxState.Hidden) {
                            onCloseSpecReader()
                        } else {
                            onCloseSpecImageLightbox()
                        }
                    }
                    SpecReaderScreen(
                        state = state.triageSuite.specReaderState,
                        voiceState = state.triageSuite.specVoicePlaybackState,
                        onRefresh = onRefreshSpecReader,
                        onOpenImage = onOpenSpecImageLightbox,
                        onUpdateImageTransform = onUpdateSpecImageTransform,
                        onDoubleTapImageZoom = onDoubleTapSpecImageZoom,
                        onResetImageZoom = onResetSpecImageZoom,
                        onCloseImageLightbox = onCloseSpecImageLightbox,
                        onToggleVoiceClip = onToggleSpecVoiceClip,
                        onSeekVoice = onSeekSpecVoice,
                        onPollVoiceProgress = onPollSpecVoiceProgress,
                        onReleaseMedia = onReleaseSpecReaderMedia,
                        onBack = onCloseSpecReader,
                    )
                } else if (state.triageSuite.isReportReaderOpen) {
                    BackHandler(onBack = onCloseReportReader)
                    MobileReportReaderScreen(
                        state = state.triageSuite.reportReaderState,
                        onSelectKind = onSelectReportKind,
                        onRefresh = onRefreshReportReader,
                        onOpenTicket = onOpenSpecReader,
                        onBack = onCloseReportReader,
                    )
                } else if (state.triageSuite.isTriageDeckOpen) {
                    BackHandler(onBack = onCloseTriageDeck)
                    TriageDeckScreen(
                        state = state.triageSuite.triageDeckState,
                        onSelectTab = onSelectTriageTab,
                        onSelectProjectFilter = onSelectTriageProjectFilter,
                        onRefresh = onRefreshTriageDeck,
                        onOpenSpecReader = onOpenSpecReader,
                        onRequestApprove = onRequestApproveSpec,
                        onConfirmApprove = onConfirmApproveSpec,
                        onOpenRequestChanges = onOpenRequestChangesSheet,
                        onUpdateRequestChangesText = onUpdateRequestChangesText,
                        onSubmitRequestChanges = onSubmitRequestChanges,
                        onOpenReject = onOpenRejectSpecSheet,
                        onUpdateRejectReasonText = onUpdateRejectReasonText,
                        onSubmitReject = onSubmitRejectSpec,
                        onAnswerQuestion = onAnswerTriageQuestion,
                        onOpenOwnerActionDone = onOpenOwnerActionDoneSheet,
                        onUpdateOwnerActionObservedText = onUpdateOwnerActionObservedText,
                        onSubmitOwnerActionDone = onSubmitOwnerActionDone,
                        onDeferOwnerAction = onDeferOwnerAction,
                        onStartInlineDictation = onStartTriageInlineDictation,
                        onDismissSheet = onDismissTriageSheet,
                        onDismissFeedback = onDismissTriageFeedback,
                        onBack = onCloseTriageDeck,
                        deviceTestsContent = {
                            DeviceTestsTabPane(
                                state = state.deviceTestSignOffState,
                                onSelectPlatform = onSelectDeviceTestPlatform,
                                onOpenSignOff = onOpenDeviceTestSignOff,
                                onOpenSpecReader = onOpenSpecReader,
                                onFlushOfflineQueue = onFlushOfflineDeviceTests,
                                onDismissFeedback = onDismissDeviceTestFeedback,
                            )
                        },
                    )
                } else if (state.testLabPanel.isOpen) {
                    TestLabAndStageViewerScreen(
                        panelState = state.testLabPanel,
                        accessGate = labAccessGate,
                        isOnline = sessionsOnline,
                        widthBucket = widthBucket,
                        onClose = onCloseTestLab,
                        onRefresh = onRefreshTestLab,
                        onSelectFilter = onSelectTestLabFilter,
                        onSearchChange = onUpdateTestLabSearch,
                        onSelectTarget = onSelectTestLabTarget,
                        onToggleOwnerHold = onToggleTestLabOwnerHold,
                        onWakeStage = onWakeTestLabStage,
                        onSleepStage = onSleepTestLabStage,
                        onCaptureScreenshot = onCaptureTestLabScreenshot,
                        onDismissFeedback = onDismissTestLabFeedback,
                    )
                } else if (state.skillScriptRunnerPanel.isOpen) {
                    GuidedSkillScriptRunnerScreen(
                        panelState = state.skillScriptRunnerPanel,
                        accessGate = runnerAccessGate,
                        isOnline = sessionsOnline,
                        widthBucket = widthBucket,
                        availableProjects = state.snapshot?.projects.orEmpty(),
                        privateQueues = state.snapshot?.privateQueues.orEmpty(),
                        defaultProjectKey = state.selectedProjectKey,
                        onClose = onCloseSkillScriptRunner,
                        onRefresh = onRefreshSkillScriptCatalog,
                        onSelectFilter = onSelectRunnerFilter,
                        onSearchChange = onUpdateRunnerSearch,
                        onSelectItem = onSelectRunnerItem,
                        onDismissDraft = onDismissRunnerDraft,
                        onDraftProjectChange = onUpdateRunnerDraftProject,
                        onDraftTicketChange = onUpdateRunnerDraftTicket,
                        onDraftParameterChange = onUpdateRunnerDraftParameter,
                        onSubmitDraft = onSubmitRunnerDraft,
                        onConfirmDoubleStepOne = onConfirmRunnerDoubleStepOne,
                        onConfirmDoubleStepTwo = onConfirmRunnerDoubleStepTwo,
                        onDismissDoubleConfirm = onDismissRunnerDoubleConfirm,
                        onDismissFeedback = onDismissRunnerFeedback,
                        onOpenLiveSession = { sessionId, _ -> onAttachDesktopSession(sessionId) },
                    )
                } else if (state.liveSessionsPanel.isOpen) {
                    LiveDesktopSessionsScreen(
                        panelState = state.liveSessionsPanel,
                        accessGate = sessionAccessGate,
                        isOnline = sessionsOnline,
                        widthBucket = widthBucket,
                        defaultProjectKey = state.selectedProjectKey,
                        isInlineVoiceAvailable = inlineVoiceAvailable,
                        onClose = onCloseLiveSessions,
                        onRefresh = onRefreshLiveSessions,
                        onSelectFilter = onSelectLiveSessionsFilter,
                        onSearchChange = onUpdateLiveSessionsSearch,
                        onAttachSession = onAttachDesktopSession,
                        onDetachLocalView = onDetachLocalSessionView,
                        onOpenLauncher = { projectKey -> onOpenSessionLauncher(projectKey, null) },
                        onDismissLauncher = onDismissSessionLauncher,
                        onSelectLauncherRuntime = onSelectLauncherRuntime,
                        onSelectLauncherPreset = onSelectLauncherPreset,
                        onLauncherPromptChange = onLauncherPromptChange,
                        onInvokeLauncherVoice = onInvokeLauncherVoice,
                        onSubmitLauncher = onSubmitSessionLaunch,
                        onDismissFeedback = onDismissSessionsFeedback,
                        attachedSessionContent = { attached ->
                            val sessionId = attached.session.sessionId
                            InteractiveSessionScreen(
                                attached = attached,
                                ui = state.interactiveSessionsUi.forSession(
                                    sessionId = sessionId,
                                    repositoryViewMode = attached.viewMode,
                                ),
                                connectionState = state.connectionState,
                                accessGate = sessionAccessGate,
                                isOnline = sessionsOnline,
                                isInlineVoiceAvailable = inlineVoiceAvailable,
                                onDetachLocalView = onDetachLocalSessionView,
                                onSelectViewMode = { mode -> onSelectSessionViewMode(sessionId, mode) },
                                onToggleToolCall = { itemId -> onToggleSessionToolCall(sessionId, itemId) },
                                onUserScrolledUp = { mode -> onSessionScrolledUp(sessionId, mode) },
                                onReachedBottom = { mode, seq, count ->
                                    onSessionReachedBottom(sessionId, mode, seq, count)
                                },
                                onJumpToLatest = { mode, seq, count ->
                                    onJumpSessionToLatest(sessionId, mode, seq, count)
                                },
                                onReplyDraftChange = { text -> onSessionReplyDraftChange(sessionId, text) },
                                onSendReply = { onSendSessionReply(sessionId) },
                                onInvokeReplyVoice = {
                                    onInvokeSessionReplyVoice(
                                        sessionId,
                                        attached.session.projectKey,
                                        attached.session.ticketId.takeIf { it.isNotBlank() },
                                    )
                                },
                                onSendQuickChip = { chip -> onSendSessionQuickChip(sessionId, chip) },
                                onSendSpecialKey = { key -> onSendSessionSpecialKey(sessionId, key) },
                                onInterruptSession = { onInterruptSession(sessionId) },
                                onRequestStopSession = {
                                    onRequestStopSession(sessionId, attached.session.displayTitle)
                                },
                                onConfirmStopSession = { onConfirmStopSession(sessionId) },
                                onCancelStopSession = { onCancelStopSession(sessionId) },
                                onDismissFeedback = { onDismissSessionInteractiveFeedback(sessionId) },
                            )
                        },
                    )
                } else when (state.destination) {
                    PqDestination.HOME -> MissionControlHomeScreen(
                        state = state,
                        seams = seams,
                        onOpenQuickCapture = { showCaptureDialog = true },
                        onOpenPairing = onOpenPairing,
                        onNavigate = onSelectDestination,
                        onPausePortfolio = onPausePortfolio,
                        onResumePortfolio = onResumePortfolio,
                        onRequestStopPortfolio = onRequestStopPortfolio,
                        onCancelStopPortfolio = onCancelStopPortfolio,
                        onConfirmStopPortfolio = onConfirmStopPortfolio,
                        onRefreshDashboard = onRefreshDashboard,
                        onTriageUnavailable = onTriageUnavailable,
                    )

                    PqDestination.PROJECTS -> ProjectsPane(
                        projects = state.snapshot?.projects.orEmpty(),
                        nightlyHealth = state.snapshot?.nightlyHealth.orEmpty(),
                        privateQueues = state.snapshot?.privateQueues.orEmpty(),
                        selectedProjectKey = state.selectedProjectKey,
                        query = state.projectQuery,
                        isQueueDetailOpen = state.isQueueDetailOpen,
                        isOnline = state.connectionState is ConnectionState.Connected,
                        widthBucket = widthBucket,
                        steeringBusyTicketId = state.steeringBusyTicketId,
                        steeringFeedback = state.steeringFeedback,
                        queueLoadingMoreProjectKey = state.queueLoadingMoreProjectKey,
                        queueSectionFilter = state.queueSectionFilter,
                        queueSearchQuery = state.queueSearchQuery,
                        remoteBuilds = state.remoteBuilds,
                        seams = seams,
                        onSelectProject = onSelectProject,
                        onCloseProjectQueue = onCloseProjectQueue,
                        onSearchChange = onProjectSearchChange,
                        onSelectFilter = onSelectProjectFilter,
                        onSelectSort = onSelectProjectSort,
                        onClearFilters = onClearProjectFilters,
                        onRefreshQueue = onRefreshProjectQueue,
                        onLoadMoreQueue = onLoadMoreProjectQueue,
                        onLoadAllQueue = onLoadAllProjectQueue,
                        onUpdateQueueFilter = onUpdateQueueFilter,
                        onSteerTicket = onSteerTicket,
                        onDismissFeedback = onDismissSteeringFeedback,
                        onOpenBuildDeliverSheet = onOpenBuildDeliverSheet,
                    )

                    PqDestination.WORKERS -> LiveWorkersScreen(
                        snapshot = state.snapshot,
                        feedState = state.workerFeedState,
                        isOnline = state.connectionState is ConnectionState.Connected,
                        stopAfterPassSlots = state.stopAfterPassSlots,
                        busySlot = state.workerSteeringBusySlot,
                        feedback = state.workerSteeringFeedback,
                        forceKillStep = state.forceKillStep,
                        onUserScrolledUp = onWorkerScrolledUp,
                        onReachedBottom = onWorkerReachedBottom,
                        onJumpToLatest = onJumpWorkerToLatest,
                        onStopAfterPass = onStopWorkerAfterPass,
                        onRequestForceKill = onRequestForceKill,
                        onConfirmForceKillStepOne = onConfirmForceKillStepOne,
                        onConfirmForceKillStepTwo = onConfirmForceKillStepTwo,
                        onDismissForceKillDialog = onDismissForceKillDialog,
                        onDismissFeedback = onDismissWorkerSteeringFeedback,
                    )

                    PqDestination.LIMITS -> ProviderLimitsScreen(
                        limits = state.snapshot?.providerLimits.orEmpty(),
                        isOnline = state.connectionState is ConnectionState.Connected,
                        busyPoolKey = state.limitActionBusyPoolKey,
                        feedback = state.limitActionFeedback,
                        onClearLimit = onClearProviderLimit,
                        onDismissFeedback = onDismissLimitActionFeedback,
                    )

                    PqDestination.SETTINGS -> SettingsPane(
                        themeMode = state.themeMode,
                        sizeProfile = state.sizeProfile,
                        connectionState = state.connectionState,
                        pairedProfile = state.pairedProfile,
                        notificationSettings = state.notificationSettings,
                        hasNotificationPermission = state.hasNotificationPermission,
                        notificationPermissionDeniedGuidance = state.notificationPermissionDeniedGuidance,
                        backgroundSyncBackoff = state.backgroundSyncBackoff,
                        seams = seams,
                        onSelectThemeMode = onSelectThemeMode,
                        onSelectSizeProfile = onSelectSizeProfile,
                        onOpenPairing = onOpenPairing,
                        onReconnectBridge = onReconnectBridge,
                        onUnpairBridge = onUnpairBridge,
                        onSetAlertsEnabled = onSetAlertsEnabled,
                        onRequestNotificationPermissionPrompt = onRequestNotificationPermissionPrompt,
                        onOpenNotificationSettings = onOpenNotificationSettings,
                        onSetAlertChannelEnabled = onSetAlertChannelEnabled,
                        onUpdateQuietHours = onUpdateQuietHours,
                        onSetBackgroundSyncEnabled = onSetBackgroundSyncEnabled,
                        onOpenBatterySettings = onOpenBatterySettings,
                        voiceUndoWindowSeconds = state.voiceUndoWindowSeconds,
                        onSetVoiceUndoWindowSeconds = onSetVoiceUndoWindowSeconds,
                    )
                }
            }
        }
    }

    if (layout.chrome == NavigationChrome.BOTTOM_BAR) {
        Scaffold(
            modifier = modifier,
            containerColor = palette.surfaceWindow,
            bottomBar = {
                NavigationBar(containerColor = palette.surfaceRaised) {
                    PqDestination.entries.forEach { dest ->
                        val label = stringResource(dest.labelRes)
                        NavigationBarItem(
                            selected = state.destination == dest,
                            onClick = { onSelectDestination(dest) },
                            icon = { Icon(destinationIcon(dest), contentDescription = label) },
                            label = { PqNavLabel(label) },
                        )
                    }
                }
            },
        ) { innerPadding ->
            body(Modifier.padding(innerPadding))
        }
    } else {
        Surface(modifier = modifier.fillMaxSize(), color = palette.surfaceWindow) {
            Row(modifier = Modifier.fillMaxSize()) {
                NavigationRail(containerColor = palette.surfaceRaised) {
                    PqDestination.entries.forEach { dest ->
                        val label = stringResource(dest.labelRes)
                        NavigationRailItem(
                            selected = state.destination == dest,
                            onClick = { onSelectDestination(dest) },
                            icon = { Icon(destinationIcon(dest), contentDescription = label) },
                            label = { PqNavLabel(label) },
                        )
                    }
                }
                body(Modifier.weight(1f))
            }
        }
    }

    if (showCaptureDialog) {
        QuickCaptureDialog(
            defaultProjectKey = state.selectedProjectKey,
            onDismiss = { showCaptureDialog = false },
            onSubmit = { projectKey, text ->
                onEnqueueTextTask(projectKey, text)
                showCaptureDialog = false
            },
        )
    }

    if (state.showPairingDialog) {
        GuidedPairingDialog(
            pairingInProgress = state.pairingInProgress,
            pairingError = state.pairingError,
            qrScanner = qrScanner,
            onDismiss = onDismissPairing,
            onSubmitPayload = onSubmitPairingPayload,
        )
    }

    val activeBuildKey = state.activeBuildSheetProjectKey
    if (activeBuildKey != null) {
        val projectSummary = state.snapshot?.projects?.firstOrNull {
            it.key.equals(activeBuildKey, ignoreCase = true)
        }
        val buildState = state.remoteBuilds[activeBuildKey]
            ?: state.remoteBuilds.entries.firstOrNull { it.key.equals(activeBuildKey, ignoreCase = true) }?.value
            ?: RemoteBuildSessionState(
                projectKey = activeBuildKey,
                projectName = projectSummary?.name ?: activeBuildKey,
                stage = BuildStage.IDLE,
            )
        RemoteBuildDeliverSheet(
            state = buildState,
            isOnline = state.connectionState is ConnectionState.Connected,
            onStartOrRetryBuild = { onTriggerRemoteBuild(activeBuildKey) },
            onInstallBuild = { onTapInstallBuild(activeBuildKey) },
            onDismiss = onDismissBuildDeliverSheet,
        )
    }

    val launcherDraft = state.liveSessionsPanel.launcherDraft
    if (!state.liveSessionsPanel.isOpen && launcherDraft != null) {
        SelectiveSessionLauncherSheet(
            draft = launcherDraft,
            accessGate = sessionAccessGate,
            isOnline = sessionsOnline,
            isInlineVoiceAvailable = inlineVoiceAvailable,
            onSelectRuntime = onSelectLauncherRuntime,
            onSelectPreset = onSelectLauncherPreset,
            onPromptChange = onLauncherPromptChange,
            onInvokeInlineVoice = onInvokeLauncherVoice,
            onSubmit = onSubmitSessionLaunch,
            onDismiss = onDismissSessionLauncher,
        )
    }

    val screenshotViewer = state.testLabPanel.screenshotViewer
    if (screenshotViewer !is StageScreenshotViewerState.Hidden) {
        val targetId = when (screenshotViewer) {
            is StageScreenshotViewerState.Ready -> screenshotViewer.capture.targetId
            is StageScreenshotViewerState.Error -> screenshotViewer.targetId
            is StageScreenshotViewerState.Loading -> screenshotViewer.targetId
            StageScreenshotViewerState.Hidden -> ""
        }
        val viewerTarget = state.testLabPanel.snapshot.targets.firstOrNull {
            it.targetId.equals(targetId, ignoreCase = true)
        }
        StageScreenshotViewerSheet(
            viewerState = screenshotViewer,
            isOnline = sessionsOnline,
            canWakeSleepingStage = viewerTarget?.canWake == true,
            onRefresh = onRefreshActiveTestLabScreenshot,
            onWakeStage = {
                if (viewerTarget != null) {
                    onWakeTestLabStage(viewerTarget)
                }
            },
            onUpdateTransform = onUpdateTestLabScreenshotTransform,
            onDoubleTap = onToggleTestLabScreenshotDoubleTap,
            onResetZoom = onResetTestLabScreenshotZoom,
            onStepZoom = onStepTestLabScreenshotZoom,
            onDismiss = onDismissTestLabScreenshot,
        )
    }

    if (state.shareChooserState.isOpen) {
        ShareChooserSheet(
            state = state.shareChooserState,
            waitingDeviceTests = state.deviceTestSignOffState.allCards,
            onChooseNewTask = onChooseShareNewTask,
            onChooseAttachToActiveTest = onChooseShareAttachToActiveTest,
            onBackToChooser = onBackToShareChooser,
            onSelectImage = onSelectShareImage,
            onTaskProjectChange = onUpdateShareTaskProjectKey,
            onTaskTextChange = onUpdateShareTaskText,
            onSubmitNewTask = onSubmitShareNewTask,
            onSelectActiveTest = onSelectShareActiveTest,
            onDismiss = onDismissShareChooser,
        )
    }

    val activeDeviceTestSheet = state.deviceTestSignOffState.activeSheet
    if (activeDeviceTestSheet != null) {
        DeviceTestSignOffSheet(
            sheetState = activeDeviceTestSheet,
            isOnline = state.connectionState is ConnectionState.Connected,
            onSelectDecision = onSelectDeviceTestDecision,
            onNoteChange = onUpdateDeviceTestNote,
            onStartInlineDictation = onStartDeviceTestInlineDictation,
            onLaunchPhotoPicker = onLaunchDeviceTestPhotoPicker,
            onRemoveScreenshot = onRemoveDeviceTestScreenshot,
            onSubmit = onSubmitDeviceTestSignOff,
            onDismiss = onDismissDeviceTestSignOffSheet,
        )
    }

    if (state.voiceCaptureState.isOpen) {
        if (state.voiceCaptureState.mode == VoiceCaptureMode.INLINE) {
            InlineVoiceDictationSheet(
                state = state.voiceCaptureState,
                onSelectLanguage = onSelectVoiceLanguage,
                onStartRecording = onStartVoiceRecording,
                onPauseRecording = onPauseVoiceRecording,
                onResumeRecording = onResumeVoiceRecording,
                onFinishRecording = onFinishVoiceRecording,
                onCancelRecording = onCancelVoiceRecording,
                onPollMeterTick = onPollVoiceMeterTick,
                onEditableTextChange = onVoiceEditableTextChange,
                onOpenAppSettings = onOpenVoiceAppSettings,
                onInsertTranscript = onConfirmVoiceInlineInsert,
                onDismiss = onDismissVoiceCapture,
            )
        } else {
            VoiceCaptureSheet(
                state = state.voiceCaptureState,
                projects = state.snapshot?.projects.orEmpty(),
                recentQueueItems = state.queuedItems,
                isOnline = state.connectionState is ConnectionState.Connected,
                onSelectLanguage = onSelectVoiceLanguage,
                onStartRecording = onStartVoiceRecording,
                onPauseRecording = onPauseVoiceRecording,
                onResumeRecording = onResumeVoiceRecording,
                onFinishRecording = onFinishVoiceRecording,
                onCancelRecording = onCancelVoiceRecording,
                onPollMeterTick = onPollVoiceMeterTick,
                onEditableTextChange = onVoiceEditableTextChange,
                onSelectProjectOverride = onSelectVoiceProjectOverride,
                onSelectTaskTypeOverride = onSelectVoiceTaskTypeOverride,
                onTogglePin = onToggleVoicePin,
                onOpenAppSettings = onOpenVoiceAppSettings,
                onOpenTypedCapture = { showCaptureDialog = true },
                onSubmitTask = onSubmitVoiceTask,
                onFlushQueue = onFlushVoiceQueue,
                onDismiss = onDismissVoiceCapture,
                onTickUndoWindow = onTickVoiceUndoWindow,
                onUndoPendingSend = onUndoPendingVoiceSend,
                onEditPendingSend = onEditPendingVoiceSend,
                onSendNowFromUndo = onSendVoiceNowFromUndo,
            )
        }
    }

    if (state.showVoiceDeliveryStatusSheet) {
        VoiceDeliveryStatusSheet(
            items = state.queuedItems,
            isOnline = state.connectionState is ConnectionState.Connected,
            highlightedPacketId = state.highlightedVoicePacketId,
            onFlushQueue = onFlushVoiceQueue,
            onDismiss = onDismissVoiceDeliveryStatusSheet,
        )
    }
}

@Composable
private fun ProjectsPane(
    projects: List<ProjectSummary>,
    nightlyHealth: List<NightlyHealthDot>,
    privateQueues: Map<String, ProjectPrivateQueue>,
    selectedProjectKey: String?,
    query: ProjectDirectoryQuery,
    isQueueDetailOpen: Boolean,
    isOnline: Boolean,
    widthBucket: WindowWidthBucket,
    steeringBusyTicketId: String?,
    steeringFeedback: TicketSteeringFeedback?,
    queueLoadingMoreProjectKey: String?,
    queueSectionFilter: String,
    queueSearchQuery: String,
    remoteBuilds: Map<String, RemoteBuildSessionState>,
    seams: PqExtensionSeams,
    onSelectProject: (String) -> Unit,
    onCloseProjectQueue: () -> Unit,
    onSearchChange: (String) -> Unit,
    onSelectFilter: (ProjectListFilter) -> Unit,
    onSelectSort: (ProjectListSort) -> Unit,
    onClearFilters: () -> Unit,
    onRefreshQueue: (String) -> Unit,
    onLoadMoreQueue: (String) -> Unit,
    onLoadAllQueue: (String) -> Unit,
    onUpdateQueueFilter: (projectKey: String, section: String, query: String) -> Unit,
    onSteerTicket: (projectKey: String, ticketId: String, action: TicketSteeringAction) -> Unit,
    onDismissFeedback: () -> Unit,
    onOpenBuildDeliverSheet: (String) -> Unit,
) {
    if (projects.isEmpty()) {
        EmptyStateCard(text = stringResource(R.string.empty_projects))
        return
    }
    val filteredProjects = remember(projects, nightlyHealth, query) {
        ProjectsDirectoryEngine.filterAndSort(projects, nightlyHealth, query)
    }
    val resolution = AdaptiveProjectsPaneResolver.resolve(
        widthBucket = widthBucket,
        projects = filteredProjects.ifEmpty { projects },
        selectedProjectKey = selectedProjectKey,
        isQueueDetailOpen = isQueueDetailOpen,
    )
    val activeKey = resolution.activeProjectKey
    val activeProject = activeKey?.let { key ->
        projects.firstOrNull { it.key.equals(key, ignoreCase = true) }
    }
    val activeQueue = activeKey?.let { key ->
        privateQueues.entries.firstOrNull { it.key.equals(key, ignoreCase = true) }?.value
    }
    val activeBuildState = activeKey?.let { key ->
        remoteBuilds.entries.firstOrNull { it.key.equals(key, ignoreCase = true) }?.value
    }
    val isQueueLoadingMore = activeKey != null &&
        queueLoadingMoreProjectKey?.equals(activeKey, ignoreCase = true) == true

    when (resolution.mode) {
        ProjectsPaneMode.TWO_PANE -> {
            Row(
                modifier = Modifier.fillMaxSize(),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                ProjectsDirectoryPane(
                    allProjects = projects,
                    filteredProjects = filteredProjects,
                    nightlyHealth = nightlyHealth,
                    query = query,
                    selectedProjectKey = activeKey,
                    onSearchChange = onSearchChange,
                    onSelectFilter = onSelectFilter,
                    onSelectSort = onSelectSort,
                    onClearFilters = onClearFilters,
                    onSelectProject = onSelectProject,
                    modifier = Modifier.weight(0.42f).fillMaxHeight(),
                )
                Box(modifier = Modifier.weight(0.58f).fillMaxHeight()) {
                    if (activeKey != null) {
                        ProjectPrivateQueuePane(
                            projectKey = activeKey,
                            projectSummary = activeProject,
                            queue = activeQueue,
                            seams = seams,
                            isOnline = isOnline,
                            showBackButton = false,
                            steeringBusyTicketId = steeringBusyTicketId,
                            steeringFeedback = steeringFeedback,
                            onBack = onCloseProjectQueue,
                            onRefreshQueue = { onRefreshQueue(activeKey) },
                            onSteerTicket = { ticketId, action -> onSteerTicket(activeKey, ticketId, action) },
                            onDismissFeedback = onDismissFeedback,
                            activeBuildState = activeBuildState,
                            onOpenBuildSheet = { onOpenBuildDeliverSheet(activeKey) },
                            queueSectionFilter = queueSectionFilter,
                            queueSearchQuery = queueSearchQuery,
                            isLoadingMore = isQueueLoadingMore,
                            onLoadMore = { onLoadMoreQueue(activeKey) },
                            onLoadAll = { onLoadAllQueue(activeKey) },
                            onUpdateQueueFilter = { section, q -> onUpdateQueueFilter(activeKey, section, q) },
                        )
                    } else {
                        EmptyStateCard(text = stringResource(R.string.empty_queue))
                    }
                }
            }
        }

        ProjectsPaneMode.STACKED_DETAIL -> {
            if (activeKey != null) {
                ProjectPrivateQueuePane(
                    projectKey = activeKey,
                    projectSummary = activeProject,
                    queue = activeQueue,
                    seams = seams,
                    isOnline = isOnline,
                    showBackButton = true,
                    steeringBusyTicketId = steeringBusyTicketId,
                    steeringFeedback = steeringFeedback,
                    onBack = onCloseProjectQueue,
                    onRefreshQueue = { onRefreshQueue(activeKey) },
                    onSteerTicket = { ticketId, action -> onSteerTicket(activeKey, ticketId, action) },
                    onDismissFeedback = onDismissFeedback,
                    activeBuildState = activeBuildState,
                    onOpenBuildSheet = { onOpenBuildDeliverSheet(activeKey) },
                    queueSectionFilter = queueSectionFilter,
                    queueSearchQuery = queueSearchQuery,
                    isLoadingMore = isQueueLoadingMore,
                    onLoadMore = { onLoadMoreQueue(activeKey) },
                    onLoadAll = { onLoadAllQueue(activeKey) },
                    onUpdateQueueFilter = { section, q -> onUpdateQueueFilter(activeKey, section, q) },
                )
            } else {
                EmptyStateCard(text = stringResource(R.string.empty_queue))
            }
        }

        ProjectsPaneMode.STACKED_LIST -> {
            ProjectsDirectoryPane(
                allProjects = projects,
                filteredProjects = filteredProjects,
                nightlyHealth = nightlyHealth,
                query = query,
                selectedProjectKey = null,
                onSearchChange = onSearchChange,
                onSelectFilter = onSelectFilter,
                onSelectSort = onSelectSort,
                onClearFilters = onClearFilters,
                onSelectProject = onSelectProject,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SettingsPane(
    themeMode: ThemeMode,
    sizeProfile: UiSizeProfile,
    connectionState: ConnectionState,
    pairedProfile: BridgeProfile?,
    notificationSettings: NotificationSettings,
    hasNotificationPermission: Boolean,
    notificationPermissionDeniedGuidance: String?,
    backgroundSyncBackoff: SyncBackoffState,
    seams: PqExtensionSeams,
    onSelectThemeMode: (ThemeMode) -> Unit,
    onSelectSizeProfile: (UiSizeProfile) -> Unit,
    onOpenPairing: () -> Unit,
    onReconnectBridge: () -> Unit,
    onUnpairBridge: () -> Unit,
    onSetAlertsEnabled: (Boolean) -> Unit,
    onRequestNotificationPermissionPrompt: () -> Unit,
    onOpenNotificationSettings: () -> Unit,
    onSetAlertChannelEnabled: (AlertChannel, Boolean) -> Unit,
    onUpdateQuietHours: (QuietHoursConfig) -> Unit,
    onSetBackgroundSyncEnabled: (Boolean) -> Unit,
    onOpenBatterySettings: () -> Unit,
    voiceUndoWindowSeconds: Int,
    onSetVoiceUndoWindowSeconds: (Int) -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    var confirmUnpair by rememberSaveable { mutableStateOf(false) }

    if (confirmUnpair) {
        AlertDialog(
            onDismissRequest = { confirmUnpair = false },
            containerColor = palette.surfaceRaised,
            title = {
                Text(text = stringResource(R.string.settings_unpair_confirm_title), color = palette.textPrimary)
            },
            text = {
                Text(text = stringResource(R.string.settings_unpair_confirm_body), color = palette.textPrimary)
            },
            confirmButton = {
                PqActionButton(
                    label = stringResource(R.string.settings_bridge_unpair),
                    rank = ButtonRank.DESTRUCTIVE,
                    onClick = {
                        confirmUnpair = false
                        onUnpairBridge()
                    },
                )
            },
            dismissButton = {
                PqActionButton(
                    label = stringResource(R.string.action_cancel),
                    rank = ButtonRank.SECONDARY,
                    onClick = { confirmUnpair = false },
                )
            },
        )
    }

    LazyColumn(verticalArrangement = Arrangement.spacedBy(metrics.groupGap)) {
        item {
            SectionCard(title = stringResource(R.string.settings_theme)) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    PqActionButton(
                        label = stringResource(R.string.settings_theme_system),
                        behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                        isSelected = themeMode == ThemeMode.SYSTEM,
                        onClick = { onSelectThemeMode(ThemeMode.SYSTEM) },
                    )
                    PqActionButton(
                        label = stringResource(R.string.settings_theme_light),
                        behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                        isSelected = themeMode == ThemeMode.LIGHT,
                        onClick = { onSelectThemeMode(ThemeMode.LIGHT) },
                    )
                    PqActionButton(
                        label = stringResource(R.string.settings_theme_dark),
                        behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                        isSelected = themeMode == ThemeMode.DARK,
                        onClick = { onSelectThemeMode(ThemeMode.DARK) },
                    )
                }
            }
        }
        item {
            SectionCard(title = stringResource(R.string.settings_size)) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    PqActionButton(
                        label = stringResource(R.string.settings_size_compact),
                        behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                        isSelected = sizeProfile == UiSizeProfile.COMPACT,
                        onClick = { onSelectSizeProfile(UiSizeProfile.COMPACT) },
                    )
                    PqActionButton(
                        label = stringResource(R.string.settings_size_ordinary),
                        behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                        isSelected = sizeProfile == UiSizeProfile.ORDINARY,
                        onClick = { onSelectSizeProfile(UiSizeProfile.ORDINARY) },
                    )
                    PqActionButton(
                        label = stringResource(R.string.settings_size_large),
                        behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                        isSelected = sizeProfile == UiSizeProfile.LARGE,
                        onClick = { onSelectSizeProfile(UiSizeProfile.LARGE) },
                    )
                }
            }
        }
        item {
            SectionCard(title = stringResource(R.string.settings_bridge_status)) {
                val statusText = when (connectionState) {
                    ConnectionState.Unpaired -> stringResource(R.string.settings_bridge_unpaired)
                    is ConnectionState.Connected -> {
                        val fp = pairedProfile?.pinnedCertSha256?.take(12).orEmpty()
                        stringResource(
                            R.string.settings_bridge_connected,
                            connectionState.endpointKind.name,
                            connectionState.host,
                            connectionState.port,
                            fp,
                        )
                    }

                    is ConnectionState.Connecting -> {
                        val kind = connectionState.endpointKind?.name ?: "TLS"
                        stringResource(R.string.settings_bridge_connecting, kind)
                    }

                    is ConnectionState.Offline -> {
                        connectionState.detail ?: stringResource(R.string.settings_bridge_offline_waiting)
                    }

                    is ConnectionState.AuthRejected -> {
                        connectionState.reason
                    }
                }
                val statusColor = when (connectionState) {
                    is ConnectionState.Connected -> palette.success
                    is ConnectionState.AuthRejected -> palette.danger
                    else -> palette.textMuted
                }
                Text(
                    text = statusText,
                    style = MaterialTheme.typography.bodySmall,
                    color = statusColor,
                )
                Spacer(modifier = Modifier.height(6.dp))
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    PqActionButton(
                        label = if (pairedProfile == null) {
                            stringResource(R.string.action_pair_bridge)
                        } else {
                            stringResource(R.string.settings_bridge_repair)
                        },
                        rank = ButtonRank.PRIMARY,
                        onClick = onOpenPairing,
                    )
                    if (pairedProfile != null) {
                        PqActionButton(
                            label = stringResource(R.string.settings_bridge_reconnect),
                            onClick = onReconnectBridge,
                        )
                        PqActionButton(
                            label = stringResource(R.string.settings_bridge_unpair),
                            onClick = { confirmUnpair = true },
                        )
                    }
                }
                Spacer(modifier = Modifier.height(6.dp))
                Text(
                    text = stringResource(R.string.settings_build_note),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }
        }
        item {
            NotificationSettingsSection(
                settings = notificationSettings,
                hasNotificationPermission = hasNotificationPermission,
                permissionDeniedGuidance = notificationPermissionDeniedGuidance,
                backoffState = backgroundSyncBackoff,
                onSetAlertsEnabled = onSetAlertsEnabled,
                onRequestPermissionPrompt = onRequestNotificationPermissionPrompt,
                onOpenNotificationSettings = onOpenNotificationSettings,
                onSetChannelEnabled = onSetAlertChannelEnabled,
                onUpdateQuietHours = onUpdateQuietHours,
                onSetBackgroundSyncEnabled = onSetBackgroundSyncEnabled,
                onOpenBatterySettings = onOpenBatterySettings,
            )
        }
        item {
            SectionCard(title = stringResource(R.string.settings_quick_voice_title)) {
                Text(
                    text = stringResource(R.string.settings_quick_voice_undo_desc),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    VoiceUndoWindowConfig.PRESET_OPTIONS_SECONDS.forEach { seconds ->
                        val label = if (seconds == 0) {
                            stringResource(R.string.settings_quick_voice_undo_off)
                        } else {
                            stringResource(R.string.settings_quick_voice_undo_seconds, seconds)
                        }
                        PqActionButton(
                            label = label,
                            behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                            isSelected = voiceUndoWindowSeconds == seconds,
                            onClick = { onSetVoiceUndoWindowSeconds(seconds) },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun QuickCaptureDialog(
    defaultProjectKey: String?,
    onDismiss: () -> Unit,
    onSubmit: (projectKey: String?, text: String) -> Unit,
) {
    var projectText by remember { mutableStateOf(defaultProjectKey.orEmpty()) }
    var taskText by remember { mutableStateOf("") }
    var errorText by remember { mutableStateOf<String?>(null) }
    val palette = LocalPqPalette.current
    val validationEmpty = stringResource(R.string.capture_validation_empty)

    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = palette.surfaceRaised,
        title = { Text(stringResource(R.string.capture_title), color = palette.textPrimary) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = projectText,
                    onValueChange = { projectText = it },
                    label = { Text(stringResource(R.string.capture_project_label)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = taskText,
                    onValueChange = {
                        taskText = it
                        errorText = null
                    },
                    label = { Text(stringResource(R.string.capture_text_label)) },
                    placeholder = { Text(stringResource(R.string.capture_text_hint)) },
                    minLines = 3,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (!errorText.isNullOrBlank()) {
                    Text(
                        text = errorText.orEmpty(),
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.danger,
                    )
                }
            }
        },
        dismissButton = {
            PqActionButton(
                label = stringResource(R.string.action_cancel),
                onClick = onDismiss,
            )
        },
        confirmButton = {
            PqActionButton(
                label = stringResource(R.string.action_queue_task),
                rank = ButtonRank.PRIMARY,
                onClick = {
                    val trimmed = taskText.trim()
                    if (trimmed.isEmpty()) {
                        errorText = validationEmpty
                    } else {
                        val project = projectText.trim().lowercase().takeIf { it.isNotEmpty() }
                        onSubmit(project, trimmed)
                    }
                },
            )
        },
    )
}

@Composable
private fun SectionCard(
    title: String,
    content: @Composable () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleSmall,
                color = palette.textPrimary,
            )
            content()
        }
    }
}

@Composable
private fun EmptyStateCard(text: String) {
    val palette = LocalPqPalette.current
    SectionCard(title = stringResource(R.string.app_name)) {
        Text(
            text = text,
            style = MaterialTheme.typography.bodyMedium,
            color = palette.textMuted,
        )
    }
}

/** A navigation label stays on one line: a long word must not break in the middle on a narrow phone. */
@Composable
private fun PqNavLabel(text: String) {
    Text(text = text, maxLines = 1, softWrap = false, style = MaterialTheme.typography.labelSmall)
}
