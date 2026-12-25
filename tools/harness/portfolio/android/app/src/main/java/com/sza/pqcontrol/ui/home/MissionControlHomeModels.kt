package com.sza.pqcontrol.ui.home

import com.sza.pqcontrol.domain.model.NightlyHealthStatus
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.ProviderPoolStatus

enum class HomeBannerKind {
    ACTIVE,
    PAUSED,
    STOPPED,
    OFFLINE_CACHED,
    OFFLINE_EMPTY,
}

data class HomeStatusBannerModel(
    val kind: HomeBannerKind,
    val title: String,
    val cueLabel: String,
    val detail: String?,
    val isOffline: Boolean,
    val endpointLabel: String?,
)

data class WorkerChipSummary(
    val activeCount: Int,
    val stalledCount: Int,
    val label: String,
    val detail: String?,
)

data class ProviderQuotaItemUi(
    val provider: String,
    val pool: String,
    val status: ProviderPoolStatus,
    val cueLabel: String,
    val reason: String?,
    val countdownText: String?,
    val resetAtEpochMs: Long?,
)

data class ProviderQuotaStripSummary(
    val readyCount: Int,
    val limitHeldCount: Int,
    val offCount: Int,
    val hasActiveCountdown: Boolean,
    val summaryLine: String,
    val pools: List<ProviderQuotaItemUi>,
)

data class NightlyDotItemUi(
    val projectKey: String,
    val status: NightlyHealthStatus,
    val cueLabel: String,
    val failureCount: Int,
)

data class NightlyHealthSummary(
    val greenCount: Int,
    val redCount: Int,
    val staleCount: Int,
    val unknownCount: Int,
    val dots: List<NightlyDotItemUi>,
)

data class PendingInboxBadgeSummary(
    val totalPending: Int,
    val approvalsCount: Int,
    val questionsCount: Int,
    val ownerActionsCount: Int,
    val deviceTestsCount: Int,
    val inboxCount: Int,
    val breakdownLine: String,
)

enum class SteeringAction {
    PAUSE,
    RESUME,
    STOP,
}

sealed interface StopConfirmationState {
    data object Hidden : StopConfirmationState

    data class Confirming(
        val activeWorkerCount: Int,
        val currentRunState: PortfolioRunState,
    ) : StopConfirmationState
}

data class SteeringControlsState(
    val canPause: Boolean,
    val canResume: Boolean,
    val canStop: Boolean,
    val isBusy: Boolean,
    val inFlightAction: SteeringAction?,
    val liveControlsDisabledReason: String?,
    val quickCaptureEnabled: Boolean = true,
    val voiceSeamAvailable: Boolean = false,
    val stopConfirmation: StopConfirmationState = StopConfirmationState.Hidden,
    val feedbackMessage: String? = null,
    val feedbackIsError: Boolean = false,
)

sealed interface QuickCaptureTarget {
    data class VoiceSeam(val preselectedProject: String?) : QuickCaptureTarget
    data class TextCaptureFallback(val preselectedProject: String?) : QuickCaptureTarget
}

data class MissionControlHomeUiState(
    val statusBanner: HomeStatusBannerModel,
    val workerChip: WorkerChipSummary,
    val quotaStrip: ProviderQuotaStripSummary,
    val nightlyHealth: NightlyHealthSummary,
    val inboxBadge: PendingInboxBadgeSummary,
    val steering: SteeringControlsState,
    val queuedCaptureCount: Int,
    val isConnected: Boolean,
)
