package com.sza.pqcontrol.ui.home

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.InboxApprovalCounts
import com.sza.pqcontrol.domain.model.NightlyHealthStatus
import com.sza.pqcontrol.domain.model.OfflineBannerStateResolver
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
import com.sza.pqcontrol.ui.shell.VoiceCaptureSeam
import java.time.ZoneId
import java.util.Locale

object ProviderQuotaCountdownFormatter {
    fun format(resetAtEpochMs: Long?, nowEpochMs: Long, appText: AppText): String {
        if (resetAtEpochMs == null) return appText.get(R.string.home_reset_unknown)
        val remainingMs = resetAtEpochMs - nowEpochMs
        if (remainingMs <= 0L) return appText.get(R.string.home_reset_now)
        val totalSeconds = if (remainingMs >= 1_000L) remainingMs / 1_000L else 1L
        val hours = totalSeconds / 3_600L
        val minutes = (totalSeconds % 3_600L) / 60L
        val seconds = totalSeconds % 60L
        return when {
            hours > 0L -> appText.get(R.string.home_reset_hours, hours, minutes)
            minutes > 0L -> appText.get(R.string.home_reset_minutes, minutes, seconds)
            else -> appText.get(R.string.home_reset_seconds, seconds)
        }
    }
}

object HomeQuickCaptureRouter {
    fun resolveAction(
        voiceSeam: VoiceCaptureSeam?,
        preselectedProject: String?,
    ): QuickCaptureTarget {
        return if (voiceSeam?.isAvailable == true) {
            QuickCaptureTarget.VoiceSeam(preselectedProject)
        } else {
            QuickCaptureTarget.TextCaptureFallback(preselectedProject)
        }
    }
}

object MissionControlHomeReducer {
    fun reduce(
        snapshot: PortfolioSnapshot?,
        connectionState: ConnectionState,
        queuedCaptureCount: Int,
        nowEpochMs: Long,
        voiceSeamAvailable: Boolean,
        appText: AppText,
        steeringInFlight: SteeringAction? = null,
        stopConfirmation: StopConfirmationState = StopConfirmationState.Hidden,
        steeringFeedback: Pair<String, Boolean>? = null,
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): MissionControlHomeUiState {
        val safeQueued = queuedCaptureCount.coerceAtLeast(0)
        val isLiveOnline = connectionState is ConnectionState.Connected
        val statusBanner = resolveStatusBanner(snapshot, connectionState, zoneId, appText)
        val workerChip = resolveWorkerChip(snapshot, appText)
        val quotaStrip = resolveQuotaStrip(snapshot, nowEpochMs, appText)
        val nightlyHealth = resolveNightlyHealth(snapshot, appText)
        val inboxBadge = resolveInboxBadge(snapshot, appText)
        val steering = resolveSteeringControls(
            snapshot = snapshot,
            connectionState = connectionState,
            voiceSeamAvailable = voiceSeamAvailable,
            steeringInFlight = steeringInFlight,
            stopConfirmation = stopConfirmation,
            steeringFeedback = steeringFeedback,
            appText = appText,
        )
        return MissionControlHomeUiState(
            statusBanner = statusBanner,
            workerChip = workerChip,
            quotaStrip = quotaStrip,
            nightlyHealth = nightlyHealth,
            inboxBadge = inboxBadge,
            steering = steering,
            queuedCaptureCount = safeQueued,
            isConnected = isLiveOnline,
        )
    }

    private fun resolveStatusBanner(
        snapshot: PortfolioSnapshot?,
        connectionState: ConnectionState,
        zoneId: ZoneId,
        appText: AppText,
    ): HomeStatusBannerModel {
        if (connectionState !is ConnectionState.Connected) {
            val lastSynced = lastSyncedAtFor(snapshot, connectionState)
            val detail = offlineDetailFor(connectionState, appText)
            return if (lastSynced != null) {
                val formatted = OfflineBannerStateResolver.formatTimestamp(lastSynced, zoneId)
                HomeStatusBannerModel(
                    kind = HomeBannerKind.OFFLINE_CACHED,
                    title = appText.get(R.string.home_banner_offline_updated, formatted),
                    cueLabel = appText.get(R.string.home_cue_offline),
                    detail = detail,
                    isOffline = true,
                    endpointLabel = null,
                )
            } else {
                HomeStatusBannerModel(
                    kind = HomeBannerKind.OFFLINE_EMPTY,
                    title = appText.get(R.string.home_banner_offline_empty),
                    cueLabel = appText.get(R.string.home_cue_offline),
                    detail = detail,
                    isOffline = true,
                    endpointLabel = null,
                )
            }
        }

        val endpointLabel = appText.get(R.string.home_online_via, connectionState.endpointKind.name)
        val runState = snapshot?.runState
        return when {
            snapshot == null -> HomeStatusBannerModel(
                kind = HomeBannerKind.ACTIVE,
                title = appText.get(R.string.home_banner_syncing),
                cueLabel = appText.get(R.string.home_cue_active),
                detail = null,
                isOffline = false,
                endpointLabel = endpointLabel,
            )

            runState == PortfolioRunState.PAUSED -> HomeStatusBannerModel(
                kind = HomeBannerKind.PAUSED,
                title = appText.get(R.string.home_cue_paused),
                cueLabel = appText.get(R.string.home_cue_paused),
                detail = appText.get(R.string.home_paused_detail),
                isOffline = false,
                endpointLabel = endpointLabel,
            )

            runState == PortfolioRunState.STOPPED -> HomeStatusBannerModel(
                kind = HomeBannerKind.STOPPED,
                title = appText.get(R.string.home_cue_stopped),
                cueLabel = appText.get(R.string.home_cue_stopped),
                detail = appText.get(R.string.home_stopped_detail),
                isOffline = false,
                endpointLabel = endpointLabel,
            )

            runState == PortfolioRunState.OFFLINE -> {
                val formatted = OfflineBannerStateResolver.formatTimestamp(snapshot.lastSyncedAtEpochMs, zoneId)
                HomeStatusBannerModel(
                    kind = HomeBannerKind.OFFLINE_CACHED,
                    title = appText.get(R.string.home_banner_offline_updated, formatted),
                    cueLabel = appText.get(R.string.home_cue_offline),
                    detail = appText.get(R.string.home_waiting_state),
                    isOffline = true,
                    endpointLabel = endpointLabel,
                )
            }

            else -> HomeStatusBannerModel(
                kind = HomeBannerKind.ACTIVE,
                title = appText.get(R.string.home_cue_active),
                cueLabel = appText.get(R.string.home_cue_active),
                detail = null,
                isOffline = false,
                endpointLabel = endpointLabel,
            )
        }
    }

    private fun resolveWorkerChip(snapshot: PortfolioSnapshot?, appText: AppText): WorkerChipSummary {
        val activeCount = (snapshot?.activeWorkerCount ?: 0).coerceAtLeast(0)
        val stalledCount = snapshot?.workers?.count { it.isStalled } ?: 0
        val label = appText.get(R.string.home_workers_active, activeCount)
        val detail = if (stalledCount > 0) appText.get(R.string.home_workers_stalled, stalledCount) else null
        return WorkerChipSummary(
            activeCount = activeCount,
            stalledCount = stalledCount,
            label = label,
            detail = detail,
        )
    }

    private fun resolveQuotaStrip(
        snapshot: PortfolioSnapshot?,
        nowEpochMs: Long,
        appText: AppText,
    ): ProviderQuotaStripSummary {
        val rawLimits = snapshot?.providerLimits.orEmpty()
        var readyCount = 0
        var limitHeldCount = 0
        var offCount = 0
        var hasActiveCountdown = false
        val pools = rawLimits.map { limit ->
            val cueLabel = when (limit.status) {
                ProviderPoolStatus.READY -> {
                    readyCount++
                    appText.get(R.string.home_quota_ready)
                }

                ProviderPoolStatus.LIMIT_HELD -> {
                    limitHeldCount++
                    if ((limit.resetAtEpochMs ?: 0L) > nowEpochMs) {
                        hasActiveCountdown = true
                    }
                    appText.get(R.string.limit_status_held)
                }

                ProviderPoolStatus.OFF -> {
                    offCount++
                    appText.get(R.string.limit_status_off)
                }
            }
            val countdownText = if (limit.status == ProviderPoolStatus.LIMIT_HELD) {
                ProviderQuotaCountdownFormatter.format(limit.resetAtEpochMs, nowEpochMs, appText)
            } else {
                null
            }
            ProviderQuotaItemUi(
                provider = limit.provider,
                pool = limit.pool,
                status = limit.status,
                cueLabel = cueLabel,
                reason = limit.reason,
                countdownText = countdownText,
                resetAtEpochMs = limit.resetAtEpochMs,
            )
        }
        val summaryLine = buildString {
            append(appText.get(R.string.home_quota_summary, readyCount, limitHeldCount))
            if (offCount > 0) {
                append(" | ")
                append(appText.get(R.string.home_quota_summary_off, offCount))
            }
        }
        return ProviderQuotaStripSummary(
            readyCount = readyCount,
            limitHeldCount = limitHeldCount,
            offCount = offCount,
            hasActiveCountdown = hasActiveCountdown,
            summaryLine = summaryLine,
            pools = pools,
        )
    }

    private fun resolveNightlyHealth(snapshot: PortfolioSnapshot?, appText: AppText): NightlyHealthSummary {
        var greenCount = 0
        var redCount = 0
        var staleCount = 0
        var unknownCount = 0
        val dots = snapshot?.nightlyHealth.orEmpty().map { dot ->
            val cueLabel = when (dot.status) {
                NightlyHealthStatus.GREEN -> {
                    greenCount++
                    appText.get(R.string.home_nightly_ok)
                }

                NightlyHealthStatus.RED -> {
                    redCount++
                    appText.get(R.string.home_nightly_failed)
                }

                NightlyHealthStatus.STALE -> {
                    staleCount++
                    appText.get(R.string.home_nightly_stale)
                }

                NightlyHealthStatus.UNKNOWN -> {
                    unknownCount++
                    "?"
                }
            }
            NightlyDotItemUi(
                projectKey = dot.projectKey,
                status = dot.status,
                cueLabel = cueLabel,
                failureCount = dot.failureCount.coerceAtLeast(0),
            )
        }
        return NightlyHealthSummary(
            greenCount = greenCount,
            redCount = redCount,
            staleCount = staleCount,
            unknownCount = unknownCount,
            dots = dots,
        )
    }

    private fun resolveInboxBadge(snapshot: PortfolioSnapshot?, appText: AppText): PendingInboxBadgeSummary {
        val inbox = snapshot?.inboxSummary ?: InboxApprovalCounts()
        val breakdown = buildList {
            add(appText.get(R.string.home_inbox_approvals, inbox.pendingApprovals))
            add(appText.get(R.string.home_inbox_questions, inbox.pendingQuestions))
            add(appText.get(R.string.home_inbox_actions, inbox.pendingOwnerActions))
            add(appText.get(R.string.home_inbox_tests, inbox.pendingDeviceTests))
            if (inbox.pendingInbox > 0) {
                add(appText.get(R.string.home_inbox_inbox, inbox.pendingInbox))
            }
        }.joinToString(" | ")
        return PendingInboxBadgeSummary(
            totalPending = inbox.totalPending,
            approvalsCount = inbox.pendingApprovals,
            questionsCount = inbox.pendingQuestions,
            ownerActionsCount = inbox.pendingOwnerActions,
            deviceTestsCount = inbox.pendingDeviceTests,
            inboxCount = inbox.pendingInbox,
            breakdownLine = breakdown,
        )
    }

    private fun resolveSteeringControls(
        snapshot: PortfolioSnapshot?,
        connectionState: ConnectionState,
        voiceSeamAvailable: Boolean,
        steeringInFlight: SteeringAction?,
        stopConfirmation: StopConfirmationState,
        steeringFeedback: Pair<String, Boolean>?,
        appText: AppText,
    ): SteeringControlsState {
        val isLiveOnline = connectionState is ConnectionState.Connected
        val isBusy = steeringInFlight != null
        val runState = snapshot?.runState ?: PortfolioRunState.ACTIVE
        val canPause = isLiveOnline && !isBusy && runState == PortfolioRunState.ACTIVE
        val canResume = isLiveOnline && !isBusy && (runState == PortfolioRunState.PAUSED || runState == PortfolioRunState.STOPPED)
        val canStop = isLiveOnline && !isBusy && runState != PortfolioRunState.STOPPED
        val disabledReason = liveControlsDisabledReasonFor(connectionState, appText)
        return SteeringControlsState(
            canPause = canPause,
            canResume = canResume,
            canStop = canStop,
            isBusy = isBusy,
            inFlightAction = steeringInFlight,
            liveControlsDisabledReason = disabledReason,
            quickCaptureEnabled = true,
            voiceSeamAvailable = voiceSeamAvailable,
            stopConfirmation = if (isLiveOnline) stopConfirmation else StopConfirmationState.Hidden,
            feedbackMessage = steeringFeedback?.first,
            feedbackIsError = steeringFeedback?.second == true,
        )
    }

    private fun liveControlsDisabledReasonFor(connectionState: ConnectionState, appText: AppText): String? = when (connectionState) {
        is ConnectionState.Connected -> null
        ConnectionState.Unpaired ->
            appText.get(R.string.home_disabled_unpaired)

        is ConnectionState.Connecting ->
            appText.get(R.string.home_disabled_connecting)

        is ConnectionState.AuthRejected ->
            appText.get(R.string.home_disabled_auth)

        is ConnectionState.Offline -> when (connectionState.reason) {
            OfflineReason.AIRPLANE_MODE ->
                appText.get(R.string.home_disabled_airplane)

            OfflineReason.NO_NETWORK ->
                appText.get(R.string.home_disabled_no_network)

            OfflineReason.PC_ASLEEP_OR_TIMEOUT ->
                appText.get(R.string.home_disabled_pc_asleep)

            OfflineReason.STREAM_DROPPED ->
                appText.get(R.string.home_disabled_dropped)

            OfflineReason.BRIDGE_OFF_OR_UNREACHABLE ->
                appText.get(R.string.home_disabled_bridge_off)

            OfflineReason.UNPAIRED ->
                appText.get(R.string.home_disabled_unpaired)
        }
    }

    private fun lastSyncedAtFor(
        snapshot: PortfolioSnapshot?,
        connectionState: ConnectionState,
    ): Long? = when (connectionState) {
        is ConnectionState.Offline -> connectionState.lastUpdatedAtEpochMs ?: snapshot?.lastSyncedAtEpochMs
        is ConnectionState.Connecting -> connectionState.lastUpdatedAtEpochMs ?: snapshot?.lastSyncedAtEpochMs
        is ConnectionState.AuthRejected -> connectionState.lastUpdatedAtEpochMs ?: snapshot?.lastSyncedAtEpochMs
        is ConnectionState.Connected -> connectionState.lastUpdatedAtEpochMs ?: snapshot?.lastSyncedAtEpochMs
        ConnectionState.Unpaired -> snapshot?.lastSyncedAtEpochMs
    }

    private fun offlineDetailFor(connectionState: ConnectionState, appText: AppText): String? = when (connectionState) {
        ConnectionState.Unpaired -> appText.get(R.string.home_detail_unpaired)
        is ConnectionState.Connecting -> appText.get(R.string.home_detail_connecting)
        is ConnectionState.AuthRejected -> connectionState.reason
        is ConnectionState.Offline -> connectionState.detail?.takeIf { it.isNotBlank() }
        is ConnectionState.Connected -> null
    }
}
