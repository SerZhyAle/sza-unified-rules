package com.sza.pqcontrol.domain.limits

import com.sza.pqcontrol.data.cache.PortfolioSnapshotCache
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ProviderLimitHold
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
import com.sza.pqcontrol.domain.workers.WorkerBridgeCommandDispatcher
import com.sza.pqcontrol.domain.workers.WorkerDurationFormatter
import com.sza.pqcontrol.domain.workers.WorkerSteeringFeedbackTone

data class ProviderLimitCardState(
    val poolKey: String,
    val provider: String,
    val pool: String,
    val status: ProviderPoolStatus,
    val statusLabel: String,
    val statusCue: String,
    val reason: String?,
    val resetAtEpochMs: Long?,
    val remainingMs: Long?,
    val countdownText: String,
    val canClearLimit: Boolean,
    val source: ProviderLimitHold,
)

data class ProviderLimitsSummary(
    val totalCount: Int = 0,
    val readyCount: Int = 0,
    val limitHeldCount: Int = 0,
    val offCount: Int = 0,
)

data class ProviderLimitActionFeedback(
    val poolKey: String,
    val provider: String,
    val pool: String,
    val tone: WorkerSteeringFeedbackTone,
    val message: String,
    val isGrantDenied: Boolean = false,
    val isOffline: Boolean = false,
    val isAuthRejected: Boolean = false,
)

object ProviderLimitCountdownFormatter {
    fun formatCountdown(
        resetAtEpochMs: Long?,
        nowEpochMs: Long,
    ): String {
        if (resetAtEpochMs == null) return "-"
        val remainingMs = resetAtEpochMs - nowEpochMs
        if (remainingMs <= 0L) return "Сброс прямо сейчас"
        return "Сброс через ${WorkerDurationFormatter.formatDuration(remainingMs)}"
    }
}

object ProviderLimitsProjector {
    fun poolKeyOf(provider: String, pool: String): String =
        "${provider.trim()}:${pool.trim()}"

    fun project(
        limits: List<ProviderLimitHold>,
        nowEpochMs: Long,
        isOnline: Boolean,
        busyPoolKey: String? = null,
    ): Pair<ProviderLimitsSummary, List<ProviderLimitCardState>> {
        var readyCount = 0
        var limitHeldCount = 0
        var offCount = 0

        val cards = limits.map { limit ->
            val key = poolKeyOf(limit.provider, limit.pool)
            val (label, cue) = when (limit.status) {
                ProviderPoolStatus.READY -> {
                    readyCount++
                    "Готов" to "[ГОТОВ]"
                }

                ProviderPoolStatus.LIMIT_HELD -> {
                    limitHeldCount++
                    "На лимите" to "[ЛИМИТ]"
                }

                ProviderPoolStatus.OFF -> {
                    offCount++
                    "Выкл." to "[ВЫКЛ]"
                }
            }
            val remainingMs = limit.resetAtEpochMs?.let { (it - nowEpochMs).coerceAtLeast(0L) }
            val countdownText = ProviderLimitCountdownFormatter.formatCountdown(
                resetAtEpochMs = limit.resetAtEpochMs,
                nowEpochMs = nowEpochMs,
            )
            ProviderLimitCardState(
                poolKey = key,
                provider = limit.provider,
                pool = limit.pool,
                status = limit.status,
                statusLabel = label,
                statusCue = cue,
                reason = limit.reason?.takeIf { it.isNotBlank() },
                resetAtEpochMs = limit.resetAtEpochMs,
                remainingMs = remainingMs,
                countdownText = countdownText,
                canClearLimit = (limit.status == ProviderPoolStatus.LIMIT_HELD) && isOnline && busyPoolKey != key,
                source = limit,
            )
        }.sortedWith(
            compareBy<ProviderLimitCardState>(
                { statusRank(it.status) },
                { if (it.status == ProviderPoolStatus.LIMIT_HELD) (it.resetAtEpochMs ?: Long.MAX_VALUE) else Long.MAX_VALUE },
                { it.provider.lowercase() },
                { it.pool.lowercase() },
            ),
        )

        val summary = ProviderLimitsSummary(
            totalCount = cards.size,
            readyCount = readyCount,
            limitHeldCount = limitHeldCount,
            offCount = offCount,
        )
        return summary to cards
    }

    private fun statusRank(status: ProviderPoolStatus): Int = when (status) {
        ProviderPoolStatus.LIMIT_HELD -> 0
        ProviderPoolStatus.READY -> 1
        ProviderPoolStatus.OFF -> 2
    }
}

class ProviderLimitsActionController(
    private val dispatcher: WorkerBridgeCommandDispatcher,
    private val snapshotCache: PortfolioSnapshotCache,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    suspend fun clearLimit(
        limit: ProviderLimitHold,
        isOnline: Boolean,
    ): ProviderLimitActionFeedback {
        val poolKey = ProviderLimitsProjector.poolKeyOf(limit.provider, limit.pool)
        if (!isOnline) {
            return ProviderLimitActionFeedback(
                poolKey = poolKey,
                provider = limit.provider,
                pool = limit.pool,
                tone = WorkerSteeringFeedbackTone.WARNING,
                message = "Офлайн - сброс лимита недоступен без подключения.",
                isOffline = true,
            )
        }
        if (limit.status != ProviderPoolStatus.LIMIT_HELD) {
            return ProviderLimitActionFeedback(
                poolKey = poolKey,
                provider = limit.provider,
                pool = limit.pool,
                tone = WorkerSteeringFeedbackTone.INFO,
                message = "Пул ${limit.provider}/${limit.pool} сейчас не удерживается лимитом.",
            )
        }

        val target = "provider:${limit.provider.trim()}:${limit.pool.trim()}"
        val args = mapOf(
            "target" to target,
            "scope" to "provider-limit",
            "provider" to limit.provider.trim(),
            "pool" to limit.pool.trim(),
        )
        return when (val outcome = dispatcher.send(VERB_CLEAR_LIMIT, args, null)) {
            is BridgeCommandOutcome.Done -> {
                val now = clockMs()
                val current = snapshotCache.state.value.snapshot
                if (current != null) {
                    val updatedLimits = current.providerLimits.map { existing ->
                        if (existing.provider.equals(limit.provider, ignoreCase = true) &&
                            existing.pool.equals(limit.pool, ignoreCase = true)
                        ) {
                            existing.copy(
                                status = ProviderPoolStatus.READY,
                                reason = null,
                                resetAtEpochMs = null,
                            )
                        } else {
                            existing
                        }
                    }
                    snapshotCache.save(
                        current.copy(
                            lastSyncedAtEpochMs = now,
                            providerLimits = updatedLimits,
                        ),
                    )
                }
                ProviderLimitActionFeedback(
                    poolKey = poolKey,
                    provider = limit.provider,
                    pool = limit.pool,
                    tone = WorkerSteeringFeedbackTone.SUCCESS,
                    message = "Ограничение лимита снято для ${limit.provider}/${limit.pool}.",
                )
            }

            is BridgeCommandOutcome.MissingGrant -> ProviderLimitActionFeedback(
                poolKey = poolKey,
                provider = limit.provider,
                pool = limit.pool,
                tone = WorkerSteeringFeedbackTone.ERROR,
                message = "Для команды '${outcome.verb}' нет разрешения повседневного управления (Everyday Control). Свяжите телефон заново, переключите режим доступа на ПК на Личный или включите его в PQShell -> External Control на ПК.",
                isGrantDenied = true,
            )

            is BridgeCommandOutcome.AuthRejected -> ProviderLimitActionFeedback(
                poolKey = poolKey,
                provider = limit.provider,
                pool = limit.pool,
                tone = WorkerSteeringFeedbackTone.ERROR,
                message = outcome.reason,
                isAuthRejected = true,
            )

            is BridgeCommandOutcome.Offline -> ProviderLimitActionFeedback(
                poolKey = poolKey,
                provider = limit.provider,
                pool = limit.pool,
                tone = WorkerSteeringFeedbackTone.WARNING,
                message = outcome.detail ?: "Офлайн - сброс лимита недоступен без подключения.",
                isOffline = true,
            )

            is BridgeCommandOutcome.BridgeError -> ProviderLimitActionFeedback(
                poolKey = poolKey,
                provider = limit.provider,
                pool = limit.pool,
                tone = WorkerSteeringFeedbackTone.ERROR,
                message = "Не удалось сбросить лимит для ${limit.provider}/${limit.pool}: ${outcome.reason}",
            )
        }
    }

    companion object {
        const val VERB_CLEAR_LIMIT = "ticket release"
    }
}
