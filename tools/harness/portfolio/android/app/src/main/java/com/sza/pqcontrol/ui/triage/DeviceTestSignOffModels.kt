package com.sza.pqcontrol.ui.triage

import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.R
import com.sza.pqcontrol.triage.DeviceTestCard
import com.sza.pqcontrol.triage.DeviceTestDecisionKind
import com.sza.pqcontrol.triage.DeviceTestQueueState
import com.sza.pqcontrol.triage.ManualTestPlatformKind
import com.sza.pqcontrol.triage.QueuedDeviceTestDecision
import kotlin.math.floor

data class DeviceTestPlatformChip(
    val platform: ManualTestPlatformKind,
    val count: Int,
)

data class AttachedScreenshotDraft(
    val fileName: String,
    val bytes: ByteArray,
    val mimeType: String,
    val sha256: String,
    val sizeBytes: Int = bytes.size,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is AttachedScreenshotDraft) return false
        return fileName == other.fileName &&
            bytes.contentEquals(other.bytes) &&
            mimeType == other.mimeType &&
            sha256 == other.sha256 &&
            sizeBytes == other.sizeBytes
    }

    override fun hashCode(): Int {
        var result = fileName.hashCode()
        result = 31 * result + bytes.contentHashCode()
        result = 31 * result + mimeType.hashCode()
        result = 31 * result + sha256.hashCode()
        result = 31 * result + sizeBytes
        return result
    }
}

data class DeviceTestSignOffSheetState(
    val card: DeviceTestCard,
    val decision: DeviceTestDecisionKind,
    val noteText: String = "",
    val attachedScreenshot: AttachedScreenshotDraft? = null,
    val isSubmitting: Boolean = false,
    val validationError: String? = null,
    val attachmentError: String? = null,
    val dictationMessage: String? = null,
)

data class DeviceTestCardPresentation(
    val card: DeviceTestCard,
    val ageLabel: String,
    val queuedItem: QueuedDeviceTestDecision? = null,
)

data class DeviceTestsTabUiState(
    val allCards: List<DeviceTestCard> = emptyList(),
    val selectedPlatform: ManualTestPlatformKind = ManualTestPlatformKind.ALL,
    val platformChips: List<DeviceTestPlatformChip> = defaultPlatformChips(),
    val cards: List<DeviceTestCardPresentation> = emptyList(),
    val queuedItems: List<QueuedDeviceTestDecision> = emptyList(),
    val isOnline: Boolean = false,
    val isFlushingQueue: Boolean = false,
    val activeSheet: DeviceTestSignOffSheetState? = null,
    val feedback: TriageDeckFeedback? = null,
) {
    val queuedPendingCount: Int
        get() = queuedItems.count { it.state != DeviceTestQueueState.SENT }

    companion object {
        fun defaultPlatformChips(): List<DeviceTestPlatformChip> = listOf(
            DeviceTestPlatformChip(ManualTestPlatformKind.ALL, 0),
            DeviceTestPlatformChip(ManualTestPlatformKind.ANDROID, 0),
            DeviceTestPlatformChip(ManualTestPlatformKind.WINDOWS, 0),
            DeviceTestPlatformChip(ManualTestPlatformKind.WEB, 0),
            DeviceTestPlatformChip(ManualTestPlatformKind.OTHER, 0),
        )
    }
}

/**
 * Reducer prioritizing mobile Android device checks first while preserving unblock impact order.
 */
object DeviceTestSignOffReducer {
    private val androidFirstOrder = compareByDescending<DeviceTestCard> {
        it.platformKind == ManualTestPlatformKind.ANDROID
    }
        .thenByDescending { it.freesCount }
        .thenByDescending { it.priority }
        .thenByDescending { it.ageDays }
        .thenBy { it.ticketRef.lowercase() }

    fun sortAndroidFirst(cards: List<DeviceTestCard>): List<DeviceTestCard> {
        return cards.sortedWith(androidFirstOrder)
    }

    fun formatAgeLabel(appText: AppText, ageDays: Double): String {
        if (ageDays <= 0.0 || ageDays < 1.0) return appText.get(R.string.tr_age_under_day)
        return appText.get(R.string.rd_days_short, floor(ageDays).toInt().toString())
    }

    fun platformDisplayLabel(appText: AppText, platform: ManualTestPlatformKind): String = when (platform) {
        ManualTestPlatformKind.ALL -> appText.get(R.string.tr_platform_all)
        ManualTestPlatformKind.ANDROID -> "Android"
        ManualTestPlatformKind.WINDOWS -> "Windows"
        ManualTestPlatformKind.WEB -> appText.get(R.string.tr_platform_web)
        ManualTestPlatformKind.OTHER -> appText.get(R.string.tr_platform_other)
    }

    fun reduce(
        appText: AppText,
        allCards: List<DeviceTestCard>,
        selectedPlatform: ManualTestPlatformKind,
        queuedItems: List<QueuedDeviceTestDecision>,
        isOnline: Boolean,
        isFlushingQueue: Boolean,
        activeSheet: DeviceTestSignOffSheetState?,
        feedback: TriageDeckFeedback?,
    ): DeviceTestsTabUiState {
        val sortedAll = sortAndroidFirst(allCards)
        val pendingByTicket = LinkedHashMap<String, QueuedDeviceTestDecision>()
        queuedItems
            .filter { it.state != DeviceTestQueueState.SENT }
            .sortedByDescending { it.createdAtEpochMs }
            .forEach { item ->
                val key = "${item.project.trim().lowercase()}:${item.ticketId.trim().lowercase()}"
                pendingByTicket.putIfAbsent(key, item)
            }

        val chips = ManualTestPlatformKind.entries.map { platform ->
            val count = if (platform == ManualTestPlatformKind.ALL) {
                sortedAll.size
            } else {
                sortedAll.count { it.platformKind == platform }
            }
            DeviceTestPlatformChip(
                platform = platform,
                count = count,
            )
        }

        val filtered = if (selectedPlatform == ManualTestPlatformKind.ALL) {
            sortedAll
        } else {
            sortedAll.filter { it.platformKind == selectedPlatform }
        }

        val presentations = filtered.map { card ->
            val key = "${card.repo.trim().lowercase()}:${card.id.trim().lowercase()}"
            DeviceTestCardPresentation(
                card = card,
                ageLabel = formatAgeLabel(appText, card.ageDays),
                queuedItem = pendingByTicket[key],
            )
        }

        return DeviceTestsTabUiState(
            allCards = sortedAll,
            selectedPlatform = selectedPlatform,
            platformChips = chips,
            cards = presentations,
            queuedItems = queuedItems,
            isOnline = isOnline,
            isFlushingQueue = isFlushingQueue,
            activeSheet = activeSheet,
            feedback = feedback,
        )
    }
}
