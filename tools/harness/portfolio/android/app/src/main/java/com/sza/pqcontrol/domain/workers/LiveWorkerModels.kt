package com.sza.pqcontrol.domain.workers

import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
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
)

object WorkerDurationFormatter {
    fun formatDuration(durationMs: Long): String {
        val totalSeconds = (durationMs.coerceAtLeast(0L)) / 1_000L
        if (totalSeconds < 60L) {
            return "${totalSeconds}s"
        }
        val hours = totalSeconds / 3_600L
        val minutes = (totalSeconds % 3_600L) / 60L
        val seconds = totalSeconds % 60L
        return if (hours == 0L) {
            String.format(Locale.US, "%dm %02ds", minutes, seconds)
        } else {
            String.format(Locale.US, "%dh %02dm %02ds", hours, minutes, seconds)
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
        thresholds: WorkerStallThresholds = WorkerStallThresholds(),
    ): WorkerHealthAssessment {
        val ageMs = (nowEpochMs - lastHeartbeatEpochMs).coerceAtLeast(0L)
        val ageText = WorkerDurationFormatter.formatDuration(ageMs)
        val normalizedLevel = wireAlertLevel.trim().lowercase(Locale.US)
        val cleanReason = wireAlertReason.trim()
        val quietThreshold = thresholds.quietThresholdMs.coerceAtLeast(1_000L)
        val dangerThreshold = thresholds.errorDangerThreshold.coerceAtLeast(1)

        if (errorCount >= dangerThreshold || normalizedLevel in DANGER_LEVELS) {
            val fallbackReason = if (errorCount >= dangerThreshold) {
                "Repeated tool errors ($errorCount)"
            } else {
                "Worker error state"
            }
            return WorkerHealthAssessment(
                severity = WorkerHealthSeverity.ERROR_DANGER,
                badge = "[ERROR]",
                reason = cleanReason.ifEmpty { fallbackReason },
                heartbeatAgeMs = ageMs,
                heartbeatAgeText = ageText,
            )
        }

        if (isStalledFlag || ageMs > quietThreshold || normalizedLevel in WARNING_LEVELS) {
            val fallbackReason = if (ageMs > quietThreshold) {
                "No heartbeat for $ageText (threshold ${WorkerDurationFormatter.formatDuration(quietThreshold)})"
            } else {
                "Worker quiet warning"
            }
            return WorkerHealthAssessment(
                severity = WorkerHealthSeverity.STALL_WARNING,
                badge = "[QUIET]",
                reason = cleanReason.ifEmpty { fallbackReason },
                heartbeatAgeMs = ageMs,
                heartbeatAgeText = ageText,
            )
        }

        return WorkerHealthAssessment(
            severity = WorkerHealthSeverity.NORMAL,
            badge = "[LIVE]",
            reason = cleanReason,
            heartbeatAgeMs = ageMs,
            heartbeatAgeText = ageText,
        )
    }
}

object WorkerEmptyReasonResolver {
    fun resolve(snapshot: PortfolioSnapshot?): WorkerEmptyPresentation {
        if (snapshot?.runState == PortfolioRunState.STOPPED) {
            return WorkerEmptyPresentation(
                reason = WorkerEmptyReason.STOPPED,
                badge = "[STOPPED]",
                headline = "Workers Stopped",
                detail = "A global stop flag is active on PQShell. Resume from Home or desktop when ready.",
            )
        }
        if (snapshot?.runState == PortfolioRunState.PAUSED) {
            return WorkerEmptyPresentation(
                reason = WorkerEmptyReason.PAUSED,
                badge = "[PAUSED]",
                headline = "Queue Paused",
                detail = "No new robot passes are starting while the portfolio queue is paused.",
            )
        }
        val hasLimitHeld = snapshot?.providerLimits?.any { it.status == ProviderPoolStatus.LIMIT_HELD } == true
        val hasReadyPool = snapshot?.providerLimits?.any { it.status == ProviderPoolStatus.READY } == true
        if (hasLimitHeld && !hasReadyPool) {
            return WorkerEmptyPresentation(
                reason = WorkerEmptyReason.PROVIDER_LIMIT,
                badge = "[LIMIT]",
                headline = "Provider Limit",
                detail = "All active provider quota pools are held by rate limits. Check Limits for reset countdowns.",
            )
        }
        return WorkerEmptyPresentation(
            reason = WorkerEmptyReason.IDLE,
            badge = "[IDLE]",
            headline = "Idle",
            detail = "No autonomous workers are running right now.",
        )
    }
}
