package com.sza.pqcontrol.domain.model

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

enum class OfflineBannerKind {
    HIDDEN,
    QUEUED_SYNCING,
    CONNECTING,
    OFFLINE_CACHED,
    OFFLINE_EMPTY,
}

data class OfflineBannerState(
    val kind: OfflineBannerKind,
    val headline: String,
    val detail: String? = null,
    val lastSyncedAtEpochMs: Long? = null,
    val queuedCaptureCount: Int = 0,
)

object OfflineBannerStateResolver {
    private val timestampFormatter: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm")

    fun resolve(
        connectionStatus: ConnectionStatus,
        lastSyncedAtEpochMs: Long?,
        queuedCaptureCount: Int,
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): OfflineBannerState {
        val safeQueued = queuedCaptureCount.coerceAtLeast(0)
        val queuedDetail = if (safeQueued > 0) {
            "В офлайн-очереди задач: $safeQueued"
        } else {
            null
        }
        return when (connectionStatus) {
            ConnectionStatus.OFFLINE -> {
                if (lastSyncedAtEpochMs != null) {
                    val formatted = formatTimestamp(lastSyncedAtEpochMs, zoneId)
                    OfflineBannerState(
                        kind = OfflineBannerKind.OFFLINE_CACHED,
                        headline = "Офлайн - последнее обновление: $formatted",
                        detail = queuedDetail,
                        lastSyncedAtEpochMs = lastSyncedAtEpochMs,
                        queuedCaptureCount = safeQueued,
                    )
                } else {
                    OfflineBannerState(
                        kind = OfflineBannerKind.OFFLINE_EMPTY,
                        headline = "Офлайн - снимок ещё не загружен",
                        detail = queuedDetail,
                        lastSyncedAtEpochMs = null,
                        queuedCaptureCount = safeQueued,
                    )
                }
            }

            ConnectionStatus.CONNECTING -> {
                val detailParts = buildList {
                    if (lastSyncedAtEpochMs != null) {
                        add("Последнее обновление: ${formatTimestamp(lastSyncedAtEpochMs, zoneId)}")
                    }
                    if (queuedDetail != null) {
                        add(queuedDetail)
                    }
                }
                OfflineBannerState(
                    kind = OfflineBannerKind.CONNECTING,
                    headline = "Подключение..",
                    detail = detailParts.takeIf { it.isNotEmpty() }?.joinToString(" | "),
                    lastSyncedAtEpochMs = lastSyncedAtEpochMs,
                    queuedCaptureCount = safeQueued,
                )
            }

            ConnectionStatus.CONNECTED -> {
                if (safeQueued > 0) {
                    OfflineBannerState(
                        kind = OfflineBannerKind.QUEUED_SYNCING,
                        headline = "Синхронизация $safeQueued задач(и) из очереди..",
                        detail = null,
                        lastSyncedAtEpochMs = lastSyncedAtEpochMs,
                        queuedCaptureCount = safeQueued,
                    )
                } else {
                    OfflineBannerState(
                        kind = OfflineBannerKind.HIDDEN,
                        headline = "",
                        detail = null,
                        lastSyncedAtEpochMs = lastSyncedAtEpochMs,
                        queuedCaptureCount = 0,
                    )
                }
            }
        }
    }

    fun formatTimestamp(epochMs: Long, zoneId: ZoneId = ZoneId.systemDefault()): String {
        return Instant.ofEpochMilli(epochMs).atZone(zoneId).format(timestampFormatter)
    }
}
