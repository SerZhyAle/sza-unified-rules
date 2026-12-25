package com.sza.pqcontrol.ui.home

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
    fun format(resetAtEpochMs: Long?, nowEpochMs: Long): String {
        if (resetAtEpochMs == null) return "Reset time unknown"
        val remainingMs = resetAtEpochMs - nowEpochMs
        if (remainingMs <= 0L) return "Resetting now"
        val totalSeconds = if (remainingMs >= 1_000L) remainingMs / 1_000L else 1L
        val hours = totalSeconds / 3_600L
        val minutes = (totalSeconds % 3_600L) / 60L
        val seconds = totalSeconds % 60L
        return when {
            hours > 0L -> "Reset in ${hours}h ${minutes}m"
            minutes > 0L -> "Reset in ${minutes}m " + String.format(Locale.US, "%02ds", seconds)
            else -> "Reset in ${seconds}s"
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
        steeringInFlight: SteeringAction? = null,
        stopConfirmation: StopConfirmationState = StopConfirmationState.Hidden,
        steeringFeedback: Pair<String, Boolean>? = null,
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): MissionControlHomeUiState {
        val safeQueued = queuedCaptureCount.coerceAtLeast(0)
        val isLiveOnline = connectionState is ConnectionState.Connected
        val statusBanner = resolveStatusBanner(snapshot, connectionState, zoneId)
        val workerChip = resolveWorkerChip(snapshot)
        val quotaStrip = resolveQuotaStrip(snapshot, nowEpochMs)
        val nightlyHealth = resolveNightlyHealth(snapshot)
        val inboxBadge = resolveInboxBadge(snapshot)
        val steering = resolveSteeringControls(
            snapshot = snapshot,
            connectionState = connectionState,
            voiceSeamAvailable = voiceSeamAvailable,
            steeringInFlight = steeringInFlight,
            stopConfirmation = stopConfirmation,
            steeringFeedback = steeringFeedback,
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
    ): HomeStatusBannerModel {
        if (connectionState !is ConnectionState.Connected) {
            val lastSynced = lastSyncedAtFor(snapshot, connectionState)
            val detail = offlineDetailFor(connectionState)
            return if (lastSynced != null) {
                val formatted = OfflineBannerStateResolver.formatTimestamp(lastSynced, zoneId)
                HomeStatusBannerModel(
                    kind = HomeBannerKind.OFFLINE_CACHED,
                    title = "Offline - Last updated at $formatted",
                    cueLabel = "Offline",
                    detail = detail,
                    isOffline = true,
                    endpointLabel = null,
                )
            } else {
                HomeStatusBannerModel(
                    kind = HomeBannerKind.OFFLINE_EMPTY,
                    title = "Offline - No snapshot synced yet",
                    cueLabel = "Offline",
                    detail = detail,
                    isOffline = true,
                    endpointLabel = null,
                )
            }
        }

        val endpointLabel = "Live via ${connectionState.endpointKind.name}"
        val runState = snapshot?.runState
        return when {
            snapshot == null -> HomeStatusBannerModel(
                kind = HomeBannerKind.ACTIVE,
                title = "Connected - Syncing snapshot..",
                cueLabel = "Running",
                detail = null,
                isOffline = false,
                endpointLabel = endpointLabel,
            )

            runState == PortfolioRunState.PAUSED -> HomeStatusBannerModel(
                kind = HomeBannerKind.PAUSED,
                title = "Paused",
                cueLabel = "Paused",
                detail = "New robot passes are paused until resumed.",
                isOffline = false,
                endpointLabel = endpointLabel,
            )

            runState == PortfolioRunState.STOPPED -> HomeStatusBannerModel(
                kind = HomeBannerKind.STOPPED,
                title = "Stopped",
                cueLabel = "Stopped",
                detail = "Portfolio queue stop is active.",
                isOffline = false,
                endpointLabel = endpointLabel,
            )

            runState == PortfolioRunState.OFFLINE -> {
                val formatted = OfflineBannerStateResolver.formatTimestamp(snapshot.lastSyncedAtEpochMs, zoneId)
                HomeStatusBannerModel(
                    kind = HomeBannerKind.OFFLINE_CACHED,
                    title = "Offline - Last updated at $formatted",
                    cueLabel = "Offline",
                    detail = "Waiting for fresh portfolio state.",
                    isOffline = true,
                    endpointLabel = endpointLabel,
                )
            }

            else -> HomeStatusBannerModel(
                kind = HomeBannerKind.ACTIVE,
                title = "Active",
                cueLabel = "Running",
                detail = null,
                isOffline = false,
                endpointLabel = endpointLabel,
            )
        }
    }

    private fun resolveWorkerChip(snapshot: PortfolioSnapshot?): WorkerChipSummary {
        val activeCount = (snapshot?.activeWorkerCount ?: 0).coerceAtLeast(0)
        val stalledCount = snapshot?.workers?.count { it.isStalled } ?: 0
        val label = if (activeCount == 1) "1 active worker" else "$activeCount active workers"
        val detail = if (stalledCount > 0) "$stalledCount stalled" else null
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
                    "Ready"
                }

                ProviderPoolStatus.LIMIT_HELD -> {
                    limitHeldCount++
                    if ((limit.resetAtEpochMs ?: 0L) > nowEpochMs) {
                        hasActiveCountdown = true
                    }
                    "Limit-Held"
                }

                ProviderPoolStatus.OFF -> {
                    offCount++
                    "Off"
                }
            }
            val countdownText = if (limit.status == ProviderPoolStatus.LIMIT_HELD) {
                ProviderQuotaCountdownFormatter.format(limit.resetAtEpochMs, nowEpochMs)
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
            append("Ready: $readyCount | Limit-Held: $limitHeldCount")
            if (offCount > 0) {
                append(" | Off: $offCount")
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

    private fun resolveNightlyHealth(snapshot: PortfolioSnapshot?): NightlyHealthSummary {
        var greenCount = 0
        var redCount = 0
        var staleCount = 0
        var unknownCount = 0
        val dots = snapshot?.nightlyHealth.orEmpty().map { dot ->
            val cueLabel = when (dot.status) {
                NightlyHealthStatus.GREEN -> {
                    greenCount++
                    "OK"
                }

                NightlyHealthStatus.RED -> {
                    redCount++
                    "FAIL"
                }

                NightlyHealthStatus.STALE -> {
                    staleCount++
                    "STALE"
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

    private fun resolveInboxBadge(snapshot: PortfolioSnapshot?): PendingInboxBadgeSummary {
        val inbox = snapshot?.inboxSummary ?: InboxApprovalCounts()
        val breakdown = buildList {
            add("Approvals: ${inbox.pendingApprovals}")
            add("Questions: ${inbox.pendingQuestions}")
            add("Actions: ${inbox.pendingOwnerActions}")
            add("Tests: ${inbox.pendingDeviceTests}")
            if (inbox.pendingInbox > 0) {
                add("Inbox: ${inbox.pendingInbox}")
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
    ): SteeringControlsState {
        val isLiveOnline = connectionState is ConnectionState.Connected
        val isBusy = steeringInFlight != null
        val runState = snapshot?.runState ?: PortfolioRunState.ACTIVE
        val canPause = isLiveOnline && !isBusy && runState == PortfolioRunState.ACTIVE
        val canResume = isLiveOnline && !isBusy && (runState == PortfolioRunState.PAUSED || runState == PortfolioRunState.STOPPED)
        val canStop = isLiveOnline && !isBusy && runState != PortfolioRunState.STOPPED
        val disabledReason = liveControlsDisabledReasonFor(connectionState)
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

    private fun liveControlsDisabledReasonFor(connectionState: ConnectionState): String? = when (connectionState) {
        is ConnectionState.Connected -> null
        ConnectionState.Unpaired ->
            "Pause, Resume, and Stop need a paired PQShell bridge. Quick task capture still queues offline."

        is ConnectionState.Connecting ->
            "Reconnecting to PQShell.. Live steering unlocks once connected. Quick task capture stays active."

        is ConnectionState.AuthRejected ->
            "Device access was revoked or rejected. Re-pair on PC to restore live steering. Quick task capture stays active."

        is ConnectionState.Offline -> when (connectionState.reason) {
            OfflineReason.AIRPLANE_MODE ->
                "Airplane mode is on. Live Pause, Resume, and Stop are disabled while offline; quick task capture queues offline."

            OfflineReason.NO_NETWORK ->
                "No network connection. Live Pause, Resume, and Stop are disabled while offline; quick task capture queues offline."

            OfflineReason.PC_ASLEEP_OR_TIMEOUT ->
                "PC appears asleep or unreachable. Live steering is disabled while offline; quick task capture queues offline."

            OfflineReason.STREAM_DROPPED ->
                "Connection to PQShell dropped. Live steering is paused until reconnect; quick task capture queues offline."

            OfflineReason.BRIDGE_OFF_OR_UNREACHABLE ->
                "PQShell bridge is off or unreachable. Live steering is disabled; quick task capture queues offline."

            OfflineReason.UNPAIRED ->
                "Pause, Resume, and Stop need a paired PQShell bridge. Quick task capture still queues offline."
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

    private fun offlineDetailFor(connectionState: ConnectionState): String? = when (connectionState) {
        ConnectionState.Unpaired -> "Pair PQShell to stream live status."
        is ConnectionState.Connecting -> "Connecting to PQShell bridge.."
        is ConnectionState.AuthRejected -> connectionState.reason
        is ConnectionState.Offline -> connectionState.detail?.takeIf { it.isNotBlank() }
        is ConnectionState.Connected -> null
    }
}
