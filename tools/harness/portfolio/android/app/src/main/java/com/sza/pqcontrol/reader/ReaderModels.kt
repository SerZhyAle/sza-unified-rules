package com.sza.pqcontrol.reader

import kotlinx.serialization.Serializable

@Serializable
enum class TicketAttachmentKind(val wireName: String) {
    IMAGE("image"),
    VOICE("voice"),
    AUDIO("audio"),
    LOG("log"),
    OTHER("other");

    companion object {
        fun fromWire(raw: String?): TicketAttachmentKind {
            return when (raw?.trim()?.lowercase()) {
                "image" -> IMAGE
                "voice" -> VOICE
                "audio" -> AUDIO
                "log" -> LOG
                else -> OTHER
            }
        }
    }
}

@Serializable
data class TicketAttachmentDescriptor(
    val name: String = "",
    val kind: String = "other",
    val mimeType: String = "application/octet-stream",
    val sizeBytes: Long = 0L,
    val sizeDisplay: String = "",
    val lastWriteTimeUtc: String? = null,
    val exists: Boolean = false,
    val canFetch: Boolean = false,
) {
    val attachmentKind: TicketAttachmentKind
        get() = TicketAttachmentKind.fromWire(kind)
}

@Serializable
data class TicketPassTimelineEntry(
    val timestamp: String? = null,
    val passId: String = "",
    val provider: String = "",
    val model: String = "",
    val statusBefore: String = "",
    val statusAfter: String = "",
    val outcome: String = "",
    val durationSeconds: Double = 0.0,
    val costUsd: Double? = null,
    val exitCode: Int? = null,
    val failed: Boolean = false,
    val advanced: Boolean = false,
    val note: String = "",
)

@Serializable
data class TicketPassTimeline(
    val totalPasses: Int = 0,
    val shownPasses: Int = 0,
    val totalDurationSeconds: Double = 0.0,
    val warningBadge: String = "",
    val warningText: String = "",
    val entries: List<TicketPassTimelineEntry> = emptyList(),
)

@Serializable
data class TicketReaderDocument(
    val schemaVersion: Int = 1,
    val project: String = "",
    val id: String = "",
    val title: String = "",
    val status: String = "",
    val updatedAtUtc: String? = null,
    val truncated: Boolean = false,
    val content: String = "",
    val attachments: List<TicketAttachmentDescriptor> = emptyList(),
    val timeline: TicketPassTimeline = TicketPassTimeline(),
    val syncedAtEpochMs: Long = 0L,
) {
    val ticketRef: String
        get() = if (project.isNotBlank() && id.isNotBlank()) "$project:$id" else id
}

@Serializable
data class TicketAttachmentChunk(
    val project: String = "",
    val id: String = "",
    val name: String = "",
    val mimeType: String = "application/octet-stream",
    val kind: String = "other",
    val totalBytes: Long = 0L,
    val offset: Long = 0L,
    val length: Int = 0,
    val hasMore: Boolean = false,
    val truncated: Boolean = false,
    val sha256: String = "",
    val dataBase64: String = "",
)

data class TicketAttachmentBinary(
    val project: String,
    val id: String,
    val name: String,
    val mimeType: String,
    val kind: TicketAttachmentKind,
    val totalBytes: Long,
    val sha256: String,
    val bytes: ByteArray,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is TicketAttachmentBinary) return false
        return project == other.project &&
            id == other.id &&
            name == other.name &&
            mimeType == other.mimeType &&
            kind == other.kind &&
            totalBytes == other.totalBytes &&
            sha256 == other.sha256 &&
            bytes.contentEquals(other.bytes)
    }

    override fun hashCode(): Int {
        var result = project.hashCode()
        result = 31 * result + id.hashCode()
        result = 31 * result + name.hashCode()
        result = 31 * result + mimeType.hashCode()
        result = 31 * result + kind.hashCode()
        result = 31 * result + totalBytes.hashCode()
        result = 31 * result + sha256.hashCode()
        result = 31 * result + bytes.contentHashCode()
        return result
    }
}

@Serializable
enum class MobileReportKind(val wireName: String) {
    DAILY_WATCH("daily-watch"),
    NIGHTLY("nightly"),
    RELEASES("releases");

    companion object {
        fun fromWire(raw: String?): MobileReportKind? = when (raw?.trim()?.lowercase()) {
            "daily-watch" -> DAILY_WATCH
            "nightly" -> NIGHTLY
            "releases" -> RELEASES
            else -> null
        }
    }
}

@Serializable
data class ReportLinkedTicket(
    val repo: String = "",
    val id: String = "",
    val status: String = "",
    val note: String = "",
)

@Serializable
data class DailyWatchAlert(
    val dedupKey: String = "",
    val repo: String = "",
    val productChannel: String = "",
    val title: String = "",
    val detail: String = "",
    val severity: String = "info",
    val ageDays: Int? = null,
    val isNewToday: Boolean = false,
    val sourceFeed: String = "",
    val linkedTickets: List<ReportLinkedTicket> = emptyList(),
)

@Serializable
data class DailyWatchCategory(
    val category: String = "",
    val count: Int = 0,
    val alerts: List<DailyWatchAlert> = emptyList(),
)

@Serializable
data class DailyWatchFreshness(
    val hasRunRecord: Boolean = false,
    val hasStateSummary: Boolean = false,
    val isOverdue: Boolean = false,
    val isMissingRecord: Boolean = false,
    val wholeHoursSinceFinished: Long? = null,
    val exitCode: Int? = null,
    val summaryLine: String = "",
)

@Serializable
data class DailyWatchCounts(
    val totalAlerts: Int = 0,
    val critical: Int = 0,
    val warning: Int = 0,
    val info: Int = 0,
    val unreadableSources: Int = 0,
)

@Serializable
data class ReportSourceWarning(
    val sourceKey: String = "",
    val sourceName: String = "",
    val status: String = "",
    val reason: String = "",
)

@Serializable
data class DailyWatchReportPayload(
    val name: String = "daily-watch",
    val evaluatedAtUtc: String = "",
    val freshness: DailyWatchFreshness = DailyWatchFreshness(),
    val counts: DailyWatchCounts = DailyWatchCounts(),
    val categories: List<DailyWatchCategory> = emptyList(),
    val unreadableSources: List<ReportSourceWarning> = emptyList(),
    val ledgerBehind: List<String> = emptyList(),
    val recentChanges: List<String> = emptyList(),
    val limits: List<String> = emptyList(),
)

@Serializable
data class NightlyReportRow(
    val repo: String = "",
    val state: String = "",
    val isStale: Boolean = false,
    val isLastResultRed: Boolean = false,
    val lastRunAtUtc: String? = null,
    val redSinceUtc: String? = null,
    val redStreakHours: Double? = null,
    val ticketId: String = "",
    val statusSummary: String = "",
    val failures: List<String> = emptyList(),
    val diagnostic: String = "",
)

@Serializable
data class NightlyReportCounts(
    val total: Int = 0,
    val green: Int = 0,
    val red: Int = 0,
    val stale: Int = 0,
    val running: Int = 0,
    val warnings: Int = 0,
)

@Serializable
data class NightlyReportPayload(
    val name: String = "nightly",
    val evaluatedAtUtc: String = "",
    val fileExists: Boolean = false,
    val isUnreadable: Boolean = false,
    val unreadableReason: String = "",
    val counts: NightlyReportCounts = NightlyReportCounts(),
    val rows: List<NightlyReportRow> = emptyList(),
    val warnings: List<ReportSourceWarning> = emptyList(),
)

@Serializable
data class ReleaseChannelCell(
    val kind: String = "",
    val text: String = "",
    val severity: Int = 0,
    val statusBadge: String = "",
)

@Serializable
data class ReleaseRepoSummary(
    val key: String = "",
    val currentRelease: String = "",
    val hasLedger: Boolean = false,
    val lastBuild: String = "",
    val lastBuildAt: String = "",
    val unpublished: List<String> = emptyList(),
    val warnings: List<String> = emptyList(),
    val errorText: String = "",
    val channels: List<ReleaseChannelCell> = emptyList(),
)

@Serializable
data class ReleasesReportPayload(
    val name: String = "releases",
    val ok: Boolean = false,
    val errorText: String = "",
    val readAtUtc: String = "",
    val probed: Boolean = false,
    val summary: String = "",
    val repoCount: Int = 0,
    val repos: List<ReleaseRepoSummary> = emptyList(),
)

@Serializable
data class MobileReportDocument(
    val schemaVersion: Int = 1,
    val kind: MobileReportKind,
    val name: String = kind.wireName,
    val syncedAtEpochMs: Long = 0L,
    val dailyWatch: DailyWatchReportPayload? = null,
    val nightly: NightlyReportPayload? = null,
    val releases: ReleasesReportPayload? = null,
)
