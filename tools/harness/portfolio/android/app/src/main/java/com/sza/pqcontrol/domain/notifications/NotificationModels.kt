package com.sza.pqcontrol.domain.notifications

import kotlinx.serialization.Serializable

@Serializable
enum class AlertImportance {
    DEFAULT,
    HIGH,
}

@Serializable
enum class AlertChannel(
    val channelId: String,
    val displayName: String,
    val description: String,
    val importance: AlertImportance,
) {
    RED_NIGHTLY(
        channelId = "pq_alerts_red_nightly",
        displayName = "Красные ночные прогоны",
        description = "Оповещает, когда ночной прогон репозитория стал красным.",
        importance = AlertImportance.HIGH,
    ),
    STALLED_WORKERS(
        channelId = "pq_alerts_stalled_workers",
        displayName = "Застрявшие воркеры",
        description = "Оповещает, когда воркер затихает, предупреждает, в опасности или буксует.",
        importance = AlertImportance.HIGH,
    ),
    PROVIDER_LIMITS(
        channelId = "pq_alerts_provider_limits",
        displayName = "Достигнуты лимиты провайдеров",
        description = "Оповещает, когда пул провайдера переходит в ожидание лимита.",
        importance = AlertImportance.DEFAULT,
    ),
    STORE_CRASH_ALERTS(
        channelId = "pq_alerts_store_crash",
        displayName = "Сбои в магазинах (Ежедневный обзор)",
        description = "Оповещает о критических и важных сбоях из Ежедневного обзора.",
        importance = AlertImportance.HIGH,
    ),
    BUILD_READY(
        channelId = "pq_alerts_build_ready",
        displayName = "Сборки готовы к установке",
        description = "Оповещает, когда проверенный отладочный APK готов к установке на этот телефон.",
        importance = AlertImportance.HIGH,
    ),
    SESSION_WAITING_REPLY(
        channelId = "pq_alerts_session_waiting",
        displayName = "Сессии ждут ответа",
        description = "Оповещает, когда сессия на ПК ждёт вашего ответа.",
        importance = AlertImportance.HIGH,
    ),
    OWNER_QUESTIONS_APPROVALS(
        channelId = "pq_alerts_owner_questions",
        displayName = "Вопросы и одобрения владельца",
        description = "Оповещает о новых запросах одобрения, вопросах и действиях владельца.",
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
