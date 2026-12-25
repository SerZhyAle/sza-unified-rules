package com.sza.pqcontrol.domain.notifications

import java.time.ZoneId

fun interface NotificationPoster {
    fun post(alert: AlertCandidate): Boolean
}

data class AlertDispatchReport(
    val dispatched: List<AlertCandidate> = emptyList(),
    val suppressedByDisabledAlerts: Int = 0,
    val suppressedByPermissionDenied: Int = 0,
    val suppressedByChannelDisabled: Int = 0,
    val suppressedByQuietHours: Int = 0,
    val suppressedByDedup: Int = 0,
) {
    val dispatchedCount: Int
        get() = dispatched.size
}

/**
 * Evaluates master alerts toggle -> runtime permission -> per-channel toggle -> Quiet Hours -> dedup.
 * Dedup is recorded only when a notification is actually posted so quiet-hours or disabled-channel
 * suppressions never permanently swallow alerts.
 */
class SmartNotificationDispatcher(
    private val dedupStore: AlertDeduplicationStore,
    private val poster: NotificationPoster,
    private val zoneIdProvider: () -> ZoneId = { ZoneId.systemDefault() },
) {
    fun dispatch(
        candidates: List<AlertCandidate>,
        settings: NotificationSettings,
        hasPermission: Boolean,
        nowEpochMs: Long,
    ): AlertDispatchReport {
        if (candidates.isEmpty()) return AlertDispatchReport()
        if (!settings.alertsEnabled) {
            return AlertDispatchReport(suppressedByDisabledAlerts = candidates.size)
        }
        if (!hasPermission) {
            return AlertDispatchReport(suppressedByPermissionDenied = candidates.size)
        }

        val zoneId = zoneIdProvider()
        val isQuietNow = QuietHoursEvaluator.isQuietAtEpochMs(settings.quietHours, nowEpochMs, zoneId)
        val dispatched = mutableListOf<AlertCandidate>()
        var channelSuppressed = 0
        var quietSuppressed = 0
        var dedupSuppressed = 0

        for (candidate in candidates) {
            if (!settings.isChannelEnabled(candidate.channel)) {
                channelSuppressed++
                continue
            }
            if (isQuietNow) {
                quietSuppressed++
                continue
            }
            if (!dedupStore.shouldDispatch(candidate.dedupKey, nowEpochMs)) {
                dedupSuppressed++
                continue
            }
            if (poster.post(candidate)) {
                dedupStore.recordDispatched(candidate.dedupKey, nowEpochMs)
                dispatched.add(candidate)
            }
        }

        return AlertDispatchReport(
            dispatched = dispatched,
            suppressedByChannelDisabled = channelSuppressed,
            suppressedByQuietHours = quietSuppressed,
            suppressedByDedup = dedupSuppressed,
        )
    }
}
