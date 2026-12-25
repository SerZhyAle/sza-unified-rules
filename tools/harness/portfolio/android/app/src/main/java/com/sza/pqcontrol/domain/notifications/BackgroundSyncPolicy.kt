package com.sza.pqcontrol.domain.notifications

import kotlinx.serialization.Serializable

const val MIN_PERIODIC_INTERVAL_MINUTES = 15L
const val DEFAULT_FLEX_INTERVAL_MINUTES = 5L
const val MAX_BACKOFF_INTERVAL_MINUTES = 240L
const val UNIQUE_SYNC_WORK_NAME = "pq_control_background_delta_sync"

@Serializable
data class SyncBackoffState(
    val consecutiveOfflineFailures: Int = 0,
    val currentIntervalMinutes: Long = MIN_PERIODIC_INTERVAL_MINUTES,
    val lastAttemptAtEpochMs: Long? = null,
    val lastSuccessAtEpochMs: Long? = null,
    val lastError: String? = null,
)

data class BackgroundSyncWorkSpec(
    val uniqueWorkName: String,
    val repeatIntervalMinutes: Long,
    val flexIntervalMinutes: Long,
    val requiresConnectedNetwork: Boolean,
    val requiresBatteryNotLow: Boolean,
    val usesWakeLock: Boolean,
    val exponentialBackoffInitialSeconds: Long,
)

object BackgroundSyncPolicy {
    val ADAPTIVE_INTERVAL_STEPS_MINUTES: List<Long> = listOf(15L, 30L, 60L, 120L, 240L)

    fun onSyncSuccess(
        state: SyncBackoffState,
        nowEpochMs: Long,
    ): SyncBackoffState = state.copy(
        consecutiveOfflineFailures = 0,
        currentIntervalMinutes = MIN_PERIODIC_INTERVAL_MINUTES,
        lastAttemptAtEpochMs = nowEpochMs,
        lastSuccessAtEpochMs = nowEpochMs,
        lastError = null,
    )

    fun onPcOfflineOrUnreachable(
        state: SyncBackoffState,
        nowEpochMs: Long,
        reason: String?,
    ): SyncBackoffState {
        val nextFailures = (state.consecutiveOfflineFailures + 1).coerceAtLeast(1)
        val stepIndex = (nextFailures - 1).coerceIn(0, ADAPTIVE_INTERVAL_STEPS_MINUTES.lastIndex)
        val nextInterval = ADAPTIVE_INTERVAL_STEPS_MINUTES[stepIndex].coerceAtMost(MAX_BACKOFF_INTERVAL_MINUTES)
        return state.copy(
            consecutiveOfflineFailures = nextFailures,
            currentIntervalMinutes = nextInterval,
            lastAttemptAtEpochMs = nowEpochMs,
            lastError = reason?.takeIf { it.isNotBlank() },
        )
    }

    fun shouldSchedule(
        isPaired: Boolean,
        isRevoked: Boolean,
        settings: NotificationSettings,
    ): Boolean = isPaired && !isRevoked && settings.backgroundSyncEnabled

    fun buildWorkSpec(state: SyncBackoffState): BackgroundSyncWorkSpec {
        val interval = state.currentIntervalMinutes.coerceIn(
            MIN_PERIODIC_INTERVAL_MINUTES,
            MAX_BACKOFF_INTERVAL_MINUTES,
        )
        val flex = DEFAULT_FLEX_INTERVAL_MINUTES.coerceAtMost(interval / 3L).coerceAtLeast(5L)
        return BackgroundSyncWorkSpec(
            uniqueWorkName = UNIQUE_SYNC_WORK_NAME,
            repeatIntervalMinutes = interval,
            flexIntervalMinutes = flex,
            requiresConnectedNetwork = true,
            requiresBatteryNotLow = true,
            usesWakeLock = false,
            exponentialBackoffInitialSeconds = 60L,
        )
    }
}
