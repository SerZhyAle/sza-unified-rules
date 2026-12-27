package com.sza.pqcontrol.domain.model

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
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
        text: AppText,
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): OfflineBannerState {
        val safeQueued = queuedCaptureCount.coerceAtLeast(0)
        val queuedDetail = if (safeQueued > 0) {
            text.get(R.string.banner_queued_detail, safeQueued)
        } else {
            null
        }
        return when (connectionStatus) {
            ConnectionStatus.OFFLINE -> {
                if (lastSyncedAtEpochMs != null) {
                    val formatted = formatTimestamp(lastSyncedAtEpochMs, zoneId)
                    OfflineBannerState(
                        kind = OfflineBannerKind.OFFLINE_CACHED,
                        headline = text.get(R.string.banner_offline_cached, formatted),
                        detail = queuedDetail,
                        lastSyncedAtEpochMs = lastSyncedAtEpochMs,
                        queuedCaptureCount = safeQueued,
                    )
                } else {
                    OfflineBannerState(
                        kind = OfflineBannerKind.OFFLINE_EMPTY,
                        headline = text.get(R.string.banner_offline_empty),
                        detail = queuedDetail,
                        lastSyncedAtEpochMs = null,
                        queuedCaptureCount = safeQueued,
                    )
                }
            }

            ConnectionStatus.CONNECTING -> {
                val detailParts = buildList {
                    if (lastSyncedAtEpochMs != null) {
                        add(
                            text.get(
                                R.string.banner_last_updated,
                                formatTimestamp(lastSyncedAtEpochMs, zoneId),
                            ),
                        )
                    }
                    if (queuedDetail != null) {
                        add(queuedDetail)
                    }
                }
                OfflineBannerState(
                    kind = OfflineBannerKind.CONNECTING,
                    headline = text.get(R.string.banner_connecting),
                    detail = detailParts.takeIf { it.isNotEmpty() }?.joinToString(" | "),
                    lastSyncedAtEpochMs = lastSyncedAtEpochMs,
                    queuedCaptureCount = safeQueued,
                )
            }

            ConnectionStatus.CONNECTED -> {
                if (safeQueued > 0) {
                    OfflineBannerState(
                        kind = OfflineBannerKind.QUEUED_SYNCING,
                        headline = text.get(R.string.banner_syncing_queue, safeQueued),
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
