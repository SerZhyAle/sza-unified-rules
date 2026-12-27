package com.sza.pqcontrol.domain.notifications

import androidx.annotation.StringRes
import com.sza.pqcontrol.R
import kotlinx.serialization.Serializable

@Serializable
enum class AlertImportance {
    DEFAULT,
    HIGH,
}

@Serializable
enum class AlertChannel(
    val channelId: String,
    @StringRes val displayNameRes: Int,
    @StringRes val descriptionRes: Int,
    val importance: AlertImportance,
) {
    RED_NIGHTLY(
        channelId = "pq_alerts_red_nightly",
        displayNameRes = R.string.notif_channel_red_nightly,
        descriptionRes = R.string.notif_channel_red_nightly_desc,
        importance = AlertImportance.HIGH,
    ),
    STALLED_WORKERS(
        channelId = "pq_alerts_stalled_workers",
        displayNameRes = R.string.notif_channel_stalled_workers,
        descriptionRes = R.string.notif_channel_stalled_workers_desc,
        importance = AlertImportance.HIGH,
    ),
    PROVIDER_LIMITS(
        channelId = "pq_alerts_provider_limits",
        displayNameRes = R.string.notif_channel_provider_limits,
        descriptionRes = R.string.notif_channel_provider_limits_desc,
        importance = AlertImportance.DEFAULT,
    ),
    STORE_CRASH_ALERTS(
        channelId = "pq_alerts_store_crash",
        displayNameRes = R.string.notif_channel_store_crash,
        descriptionRes = R.string.notif_channel_store_crash_desc,
        importance = AlertImportance.HIGH,
    ),
    BUILD_READY(
        channelId = "pq_alerts_build_ready",
        displayNameRes = R.string.notif_channel_build_ready,
        descriptionRes = R.string.notif_channel_build_ready_desc,
        importance = AlertImportance.HIGH,
    ),
    SESSION_WAITING_REPLY(
        channelId = "pq_alerts_session_waiting",
        displayNameRes = R.string.notif_channel_session_waiting,
        descriptionRes = R.string.notif_channel_session_waiting_desc,
        importance = AlertImportance.HIGH,
    ),
    OWNER_QUESTIONS_APPROVALS(
        channelId = "pq_alerts_owner_questions",
        displayNameRes = R.string.notif_channel_owner_questions,
        descriptionRes = R.string.notif_channel_owner_questions_desc,
        importance = AlertImportance.DEFAULT,
    ),
}

@Serializable
data class QuietHoursConfig(
    val enabled: Boolean = false,
    val startMinuteOfDay: Int = 22 * 60,
    val endMinuteOfDay: Int = 8 * 60,
) {
    init {
        require(startMinuteOfDay in 0..1439) { "startMinuteOfDay must be in 0..1439." }
        require(endMinuteOfDay in 0..1439) { "endMinuteOfDay must be in 0..1439." }
    }
}

@Serializable
data class NotificationSettings(
    val alertsEnabled: Boolean = false,
    val enabledChannels: Set<AlertChannel> = AlertChannel.entries.toSet(),
    val quietHours: QuietHoursConfig = QuietHoursConfig(),
    val backgroundSyncEnabled: Boolean = true,
) {
    fun isChannelEnabled(channel: AlertChannel): Boolean = channel in enabledChannels
}

sealed interface AlertDeepLink {
    data class NightlyHealth(val projectKey: String) : AlertDeepLink

    data class LiveWorkers(
        val slotId: String? = null,
        val projectKey: String? = null,
    ) : AlertDeepLink

    data class ProviderLimits(
        val provider: String? = null,
        val pool: String? = null,
    ) : AlertDeepLink

    data class StoreCrashReport(
        val projectKey: String? = null,
        val dedupKey: String? = null,
    ) : AlertDeepLink

    data class InstallBuildSheet(
        val projectKey: String,
        val buildId: String? = null,
    ) : AlertDeepLink

    data class RemoteSessionWaiting(
        val sessionId: String,
        val projectKey: String? = null,
    ) : AlertDeepLink

    data class OwnerTriageInbox(
        val tabKind: String? = null,
        val ticketRef: String? = null,
    ) : AlertDeepLink
}

data class AlertCandidate(
    val channel: AlertChannel,
    val dedupKey: String,
    val title: String,
    val body: String,
    val deepLink: AlertDeepLink,
    val createdAtEpochMs: Long,
    val notificationId: Int,
)
