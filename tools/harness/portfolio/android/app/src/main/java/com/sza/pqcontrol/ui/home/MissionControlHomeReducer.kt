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
        if (resetAtEpochMs == null) return "Время сброса неизвестно"
        val remainingMs = resetAtEpochMs - nowEpochMs
        if (remainingMs <= 0L) return "Сброс сейчас"
        val totalSeconds = if (remainingMs >= 1_000L) remainingMs / 1_000L else 1L
        val hours = totalSeconds / 3_600L
        val minutes = (totalSeconds % 3_600L) / 60L
        val seconds = totalSeconds % 60L
        return when {
            hours > 0L -> "Сброс через ${hours} ч ${minutes} мин"
            minutes > 0L -> "Сброс через ${minutes} мин " + String.format(Locale.US, "%02d с", seconds)
            else -> "Сброс через ${seconds} с"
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
                    title = "Офлайн - последнее обновление: $formatted",
                    cueLabel = "Офлайн",
                    detail = detail,
                    isOffline = true,
                    endpointLabel = null,
                )
            } else {
                HomeStatusBannerModel(
                    kind = HomeBannerKind.OFFLINE_EMPTY,
                    title = "Офлайн - снимок ещё не загружен",
                    cueLabel = "Офлайн",
                    detail = detail,
                    isOffline = true,
                    endpointLabel = null,
                )
            }
        }

        val endpointLabel = "Онлайн через ${connectionState.endpointKind.name}"
        val runState = snapshot?.runState
        return when {
            snapshot == null -> HomeStatusBannerModel(
                kind = HomeBannerKind.ACTIVE,
                title = "Подключено - синхронизация снимка..",
                cueLabel = "Активно",
                detail = null,
                isOffline = false,
                endpointLabel = endpointLabel,
            )

            runState == PortfolioRunState.PAUSED -> HomeStatusBannerModel(
                kind = HomeBannerKind.PAUSED,
                title = "На паузе",
                cueLabel = "На паузе",
                detail = "Новые проходы роботов приостановлены до возобновления.",
                isOffline = false,
                endpointLabel = endpointLabel,
            )

            runState == PortfolioRunState.STOPPED -> HomeStatusBannerModel(
                kind = HomeBannerKind.STOPPED,
                title = "Остановлено",
                cueLabel = "Остановлено",
                detail = "Остановка очереди портфолио активна.",
                isOffline = false,
                endpointLabel = endpointLabel,
            )

            runState == PortfolioRunState.OFFLINE -> {
                val formatted = OfflineBannerStateResolver.formatTimestamp(snapshot.lastSyncedAtEpochMs, zoneId)
                HomeStatusBannerModel(
                    kind = HomeBannerKind.OFFLINE_CACHED,
                    title = "Офлайн - последнее обновление: $formatted",
                    cueLabel = "Офлайн",
                    detail = "Ожидание свежего состояния портфолио.",
                    isOffline = true,
                    endpointLabel = endpointLabel,
                )
            }

            else -> HomeStatusBannerModel(
                kind = HomeBannerKind.ACTIVE,
                title = "Активно",
                cueLabel = "Активно",
                detail = null,
                isOffline = false,
                endpointLabel = endpointLabel,
            )
        }
    }

    private fun resolveWorkerChip(snapshot: PortfolioSnapshot?): WorkerChipSummary {
        val activeCount = (snapshot?.activeWorkerCount ?: 0).coerceAtLeast(0)
        val stalledCount = snapshot?.workers?.count { it.isStalled } ?: 0
        val label = "Активных воркеров: $activeCount"
        val detail = if (stalledCount > 0) "Застряли: $stalledCount" else null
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
                    "Готово"
                }

                ProviderPoolStatus.LIMIT_HELD -> {
                    limitHeldCount++
                    if ((limit.resetAtEpochMs ?: 0L) > nowEpochMs) {
                        hasActiveCountdown = true
                    }
                    "На лимите"
                }

                ProviderPoolStatus.OFF -> {
                    offCount++
                    "Выкл."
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
            append("Готово: $readyCount | На лимите: $limitHeldCount")
            if (offCount > 0) {
                append(" | Выкл.: $offCount")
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
                    "ОК"
                }

                NightlyHealthStatus.RED -> {
                    redCount++
                    "ОШИБКА"
                }

                NightlyHealthStatus.STALE -> {
                    staleCount++
                    "УСТАР."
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
            add("Одобрения: ${inbox.pendingApprovals}")
            add("Вопросы: ${inbox.pendingQuestions}")
            add("Действия: ${inbox.pendingOwnerActions}")
            add("Тесты: ${inbox.pendingDeviceTests}")
            if (inbox.pendingInbox > 0) {
                add("Входящие: ${inbox.pendingInbox}")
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
            "Для паузы, продолжения и остановки нужен связанный мост PQShell. Быстрое добавление задач работает офлайн."

        is ConnectionState.Connecting ->
            "Переподключение к PQShell.. Живое управление откроется после подключения. Быстрое добавление задач доступно."

        is ConnectionState.AuthRejected ->
            "Доступ устройства отозван или отклонён. Повторите привязку на ПК для живого управления. Быстрое добавление задач доступно."

        is ConnectionState.Offline -> when (connectionState.reason) {
            OfflineReason.AIRPLANE_MODE ->
                "Включён режим полёта. Пауза, продолжение и остановка недоступны офлайн; быстрое добавление задач ставит их в очередь."

            OfflineReason.NO_NETWORK ->
                "Нет сетевого подключения. Пауза, продолжение и остановка недоступны офлайн; быстрое добавление задач ставит их в очередь."

            OfflineReason.PC_ASLEEP_OR_TIMEOUT ->
                "ПК спит или недоступен. Живое управление отключено офлайн; быстрое добавление задач ставит их в очередь."

            OfflineReason.STREAM_DROPPED ->
                "Соединение с PQShell прервано. Живое управление недоступно до переподключения; быстрое добавление задач ставит их в очередь."

            OfflineReason.BRIDGE_OFF_OR_UNREACHABLE ->
                "Удалённый мост PQShell выключен или недоступен. Живое управление отключено; быстрое добавление задач ставит их в очередь."

            OfflineReason.UNPAIRED ->
                "Для паузы, продолжения и остановки нужен связанный мост PQShell. Быстрое добавление задач работает офлайн."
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
        ConnectionState.Unpaired -> "Свяжите PQShell, чтобы получать живой статус."
        is ConnectionState.Connecting -> "Подключение к удалённому мосту PQShell.."
        is ConnectionState.AuthRejected -> connectionState.reason
        is ConnectionState.Offline -> connectionState.detail?.takeIf { it.isNotBlank() }
        is ConnectionState.Connected -> null
    }
}
