package com.sza.pqcontrol.domain.workers

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

enum class WorkerHealthSeverity {
    NORMAL,
    STALL_WARNING,
    ERROR_DANGER,
}

enum class WorkerStepKind {
    PHASE,
    TOOL,
    NOTE,
    HEARTBEAT,
    ERROR,
    ALERT,
}

data class WorkerStepEntry(
    val sequence: Long,
    val timestampEpochMs: Long,
    val kind: WorkerStepKind,
    val badge: String,
    val text: String,
    val isError: Boolean = false,
    val timestampText: String = "",
)

data class WorkerScrollPinState(
    val isPinnedToBottom: Boolean = true,
    val unreadCount: Int = 0,
)

enum class WorkerEmptyReason {
    IDLE,
    PAUSED,
    STOPPED,
    PROVIDER_LIMIT,
}

data class WorkerEmptyPresentation(
    val reason: WorkerEmptyReason,
    val badge: String,
    val headline: String,
    val detail: String,
)

data class WorkerStallThresholds(
    val quietThresholdMs: Long = DEFAULT_QUIET_THRESHOLD_MS,
    val errorDangerThreshold: Int = DEFAULT_ERROR_DANGER_THRESHOLD,
) {
    companion object {
        // Matches desktop CANONR-0936 WorkerStallDetector.cs defaults (180s quiet, 3 errors).
        const val DEFAULT_QUIET_THRESHOLD_MS = 180_000L
        const val DEFAULT_ERROR_DANGER_THRESHOLD = 3
    }
}

data class WorkerHealthAssessment(
    val severity: WorkerHealthSeverity,
    val badge: String,
    val reason: String,
    val heartbeatAgeMs: Long,
    val heartbeatAgeText: String,
)

data class LiveWorkerCardState(
    val slotId: String,
    val projectKey: String,
    val ticketId: String,
    val ticketTitle: String,
    val provider: String,
    val model: String,
    val phase: String,
    val startedAtEpochMs: Long,
    val lastHeartbeatEpochMs: Long,
    val elapsedMs: Long,
    val elapsedText: String,
    val heartbeatAgeMs: Long,
    val heartbeatAgeText: String,
    val severity: WorkerHealthSeverity,
    val severityBadge: String,
    val alertReason: String,
    val errorCount: Int,
    val steps: List<WorkerStepEntry>,
    val scrollState: WorkerScrollPinState,
    val stopAfterPassRequested: Boolean,
    val startedAtText: String = "",
)

object WorkerTimestampFormatter {
    private val timeFormatter: DateTimeFormatter =
        DateTimeFormatter.ofPattern("HH:mm:ss", Locale.US)
    private val dateTimeFormatter: DateTimeFormatter =
        DateTimeFormatter.ofPattern("MM-dd HH:mm:ss", Locale.US)

    fun formatTimestamp(
        epochMs: Long,
        referenceEpochMs: Long = epochMs,
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): String {
        if (epochMs <= 0L) return ""
        val zoned = Instant.ofEpochMilli(epochMs).atZone(zoneId)
        val refZoned = if (referenceEpochMs > 0L) {
            Instant.ofEpochMilli(referenceEpochMs).atZone(zoneId)
        } else {
            zoned
        }
        return if (zoned.toLocalDate() == refZoned.toLocalDate()) {
            zoned.format(timeFormatter)
        } else {
            zoned.format(dateTimeFormatter)
        }
    }
}

object WorkerDurationFormatter {
    fun formatDuration(durationMs: Long, appText: AppText): String {
        val totalSeconds = (durationMs.coerceAtLeast(0L)) / 1_000L
        if (totalSeconds < 60L) {
            return appText.get(R.string.duration_seconds, totalSeconds)
        }
        val hours = totalSeconds / 3_600L
        val minutes = (totalSeconds % 3_600L) / 60L
        val seconds = totalSeconds % 60L
        return if (hours == 0L) {
            appText.get(R.string.duration_minutes, minutes, seconds)
        } else {
            appText.get(R.string.duration_hours, hours, minutes, seconds)
        }
    }
}

object WorkerHealthEvaluator {
    private val DANGER_LEVELS = setOf("danger", "thrash", "thrashdanger", "error")
    private val WARNING_LEVELS = setOf("warning", "quiet", "quietwarning", "stalled")

    fun evaluate(
        lastHeartbeatEpochMs: Long,
        nowEpochMs: Long,
        isStalledFlag: Boolean,
        wireAlertLevel: String,
        wireAlertReason: String,
        errorCount: Int,
        appText: AppText,
        thresholds: WorkerStallThresholds = WorkerStallThresholds(),
    ): WorkerHealthAssessment {
        val ageMs = (nowEpochMs - lastHeartbeatEpochMs).coerceAtLeast(0L)
        val ageText = WorkerDurationFormatter.formatDuration(ageMs, appText)
        val normalizedLevel = wireAlertLevel.trim().lowercase(Locale.US)
        val cleanReason = wireAlertReason.trim()
        val quietThreshold = thresholds.quietThresholdMs.coerceAtLeast(1_000L)
        val dangerThreshold = thresholds.errorDangerThreshold.coerceAtLeast(1)

        if (errorCount >= dangerThreshold || normalizedLevel in DANGER_LEVELS) {
            val fallbackReason = if (errorCount >= dangerThreshold) {
                appText.get(R.string.worker_reason_repeated_errors, errorCount)
            } else {
                appText.get(R.string.worker_reason_error)
            }
            return WorkerHealthAssessment(
                severity = WorkerHealthSeverity.ERROR_DANGER,
                badge = appText.get(R.string.badge_error),
                reason = cleanReason.ifEmpty { fallbackReason },
                heartbeatAgeMs = ageMs,
                heartbeatAgeText = ageText,
            )
        }

        if (isStalledFlag || ageMs > quietThreshold || normalizedLevel in WARNING_LEVELS) {
            val fallbackReason = if (ageMs > quietThreshold) {
                appText.get(R.string.worker_reason_no_signal, ageText, WorkerDurationFormatter.formatDuration(quietThreshold, appText))
            } else {
                appText.get(R.string.worker_reason_quiet)
            }
            return WorkerHealthAssessment(
                severity = WorkerHealthSeverity.STALL_WARNING,
                badge = appText.get(R.string.badge_quiet),
                reason = cleanReason.ifEmpty { fallbackReason },
                heartbeatAgeMs = ageMs,
                heartbeatAgeText = ageText,
            )
        }

        return WorkerHealthAssessment(
            severity = WorkerHealthSeverity.NORMAL,
            badge = appText.get(R.string.badge_working),
            reason = cleanReason,
            heartbeatAgeMs = ageMs,
            heartbeatAgeText = ageText,
        )
    }
}

object WorkerEmptyReasonResolver {
    fun resolve(snapshot: PortfolioSnapshot?, appText: AppText): WorkerEmptyPresentation {
        if (snapshot?.runState == PortfolioRunState.STOPPED) {
            return WorkerEmptyPresentation(
                reason = WorkerEmptyReason.STOPPED,
                badge = appText.get(R.string.badge_stopped),
                headline = appText.get(R.string.worker_empty_stopped_title),
                detail = appText.get(R.string.worker_empty_stopped_detail),
            )
        }
        if (snapshot?.runState == PortfolioRunState.PAUSED) {
            return WorkerEmptyPresentation(
                reason = WorkerEmptyReason.PAUSED,
                badge = appText.get(R.string.badge_paused),
                headline = appText.get(R.string.worker_empty_paused_title),
                detail = appText.get(R.string.worker_empty_paused_detail),
            )
        }
        val hasLimitHeld = snapshot?.providerLimits?.any { it.status == ProviderPoolStatus.LIMIT_HELD } == true
        val hasReadyPool = snapshot?.providerLimits?.any { it.status == ProviderPoolStatus.READY } == true
        if (hasLimitHeld && !hasReadyPool) {
            return WorkerEmptyPresentation(
                reason = WorkerEmptyReason.PROVIDER_LIMIT,
                badge = appText.get(R.string.badge_limit),
                headline = appText.get(R.string.worker_empty_limit_title),
                detail = appText.get(R.string.worker_empty_limit_detail),
            )
        }
        return WorkerEmptyPresentation(
            reason = WorkerEmptyReason.IDLE,
            badge = appText.get(R.string.badge_idle),
            headline = appText.get(R.string.worker_empty_idle_title),
            detail = appText.get(R.string.worker_empty_idle_detail),
        )
    }
}
