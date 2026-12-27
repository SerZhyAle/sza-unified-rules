package com.sza.pqcontrol.ui.triage

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.share.ScreenshotPreparationResult
import com.sza.pqcontrol.share.ShareIntentParser
import com.sza.pqcontrol.triage.DeviceTestCard
import com.sza.pqcontrol.triage.DeviceTestDecisionKind
import com.sza.pqcontrol.triage.DeviceTestDecisionResponse
import com.sza.pqcontrol.triage.InlineDictationRequest
import com.sza.pqcontrol.triage.InlineDictationResult
import com.sza.pqcontrol.triage.InlineDictationTarget
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.triage.ManualTestPlatformKind
import com.sza.pqcontrol.triage.OfflineDeviceTestQueueStore
import com.sza.pqcontrol.triage.QueuedDeviceTestDecision
import com.sza.pqcontrol.triage.TriageBridgeRepository
import com.sza.pqcontrol.triage.TriageDecisionPolicy
import com.sza.pqcontrol.triage.TriageDecisionResult
import com.sza.pqcontrol.triage.UnavailableInlineVoiceDictationSeam
import com.sza.pqcontrol.triage.appendDictatedText
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * State holder for the Device Tests tab and Pass/Fail sign-off sheet (Section 3.4, 7.2).
 * Supports online submission via `device-test decide` (with immediate screenshot visibility on PC),
 * durable offline queueing via `OfflineDeviceTestQueueStore`, Photo Picker / Share-sheet attachments,
 * and inline voice dictation without creating duplicate tickets.
 */
class DeviceTestSignOffController(
    private val repository: TriageBridgeRepository,
    private val deviceTestQueue: OfflineDeviceTestQueueStore,
    private val appText: AppText,
    private val voiceDictationSeam: InlineVoiceDictationSeam = UnavailableInlineVoiceDictationSeam,
    private val screenshotCompressor: ((sourceBytes: ByteArray, maxBytes: Int) -> ByteArray?)? = null,
    initialOnline: Boolean = false,
) {
    private val _state = MutableStateFlow(
        DeviceTestSignOffReducer.reduce(
            appText = appText,
            allCards = emptyList(),
            selectedPlatform = ManualTestPlatformKind.ALL,
            queuedItems = emptyList(),
            isOnline = initialOnline,
            isFlushingQueue = false,
            activeSheet = null,
            feedback = null,
        ),
    )
    val state: StateFlow<DeviceTestsTabUiState> = _state.asStateFlow()

    fun updateCards(cards: List<DeviceTestCard>) {
        updateState(allCards = cards)
    }

    fun updateQueuedItems(items: List<QueuedDeviceTestDecision>) {
        updateState(queuedItems = items)
    }

    fun setOnlineState(isOnline: Boolean) {
        updateState(isOnline = isOnline)
    }

    fun selectPlatformFilter(platform: ManualTestPlatformKind) {
        updateState(selectedPlatform = platform)
    }

    fun dismissFeedback() {
        updateState(feedback = null, overrideFeedback = true)
    }

    fun dismissSheet() {
        updateState(activeSheet = null, overrideSheet = true)
    }

    fun openSignOffSheet(
        card: DeviceTestCard,
        decision: DeviceTestDecisionKind,
        prefilledNote: String = "",
        prefilledScreenshotBytes: ByteArray? = null,
        prefilledScreenshotName: String? = null,
    ) {
        var attached: AttachedScreenshotDraft? = null
        var attachError: String? = null
        if (prefilledScreenshotBytes != null) {
            when (
                val prepared = ShareIntentParser.prepareDeviceTestScreenshot(
                    bytes = prefilledScreenshotBytes,
                    fileName = prefilledScreenshotName,
                    appText = appText,
                    maxBytes = TriageDecisionPolicy.MAX_SCREENSHOT_BYTES,
                    compressor = screenshotCompressor,
                )
            ) {
                is ScreenshotPreparationResult.Ready -> {
                    attached = AttachedScreenshotDraft(
                        fileName = prepared.fileName,
                        bytes = prepared.bytes,
                        mimeType = prepared.mimeType,
                        sha256 = prepared.sha256,
                        sizeBytes = prepared.bytes.size,
                    )
                }

                is ScreenshotPreparationResult.Rejected -> {
                    attachError = prepared.reason
                }
            }
        }

        val sheet = DeviceTestSignOffSheetState(
            card = card,
            decision = decision,
            noteText = prefilledNote.trim(),
            attachedScreenshot = attached,
            attachmentError = attachError,
        )
        updateState(
            activeSheet = sheet,
            overrideSheet = true,
            feedback = null,
            overrideFeedback = true,
        )
    }

    fun selectDecision(decision: DeviceTestDecisionKind) {
        val current = _state.value.activeSheet ?: return
        updateState(
            activeSheet = current.copy(decision = decision, validationError = null),
            overrideSheet = true,
        )
    }

    fun updateNoteText(text: String) {
        val current = _state.value.activeSheet ?: return
        updateState(
            activeSheet = current.copy(noteText = text, validationError = null),
            overrideSheet = true,
        )
    }

    fun attachScreenshotBytes(bytes: ByteArray, fileName: String?): Boolean {
        val current = _state.value.activeSheet ?: return false
        return when (
            val prepared = ShareIntentParser.prepareDeviceTestScreenshot(
                bytes = bytes,
                fileName = fileName,
                appText = appText,
                maxBytes = TriageDecisionPolicy.MAX_SCREENSHOT_BYTES,
                compressor = screenshotCompressor,
            )
        ) {
            is ScreenshotPreparationResult.Ready -> {
                updateState(
                    activeSheet = current.copy(
                        attachedScreenshot = AttachedScreenshotDraft(
                            fileName = prepared.fileName,
                            bytes = prepared.bytes,
                            mimeType = prepared.mimeType,
                            sha256 = prepared.sha256,
                            sizeBytes = prepared.bytes.size,
                        ),
                        attachmentError = null,
                    ),
                    overrideSheet = true,
                )
                true
            }

            is ScreenshotPreparationResult.Rejected -> {
                updateState(
                    activeSheet = current.copy(attachmentError = prepared.reason),
                    overrideSheet = true,
                )
                false
            }
        }
    }

    fun reportAttachmentError(message: String) {
        val current = _state.value.activeSheet ?: return
        updateState(
            activeSheet = current.copy(attachmentError = message),
            overrideSheet = true,
        )
    }

    fun removeAttachedScreenshot() {
        val current = _state.value.activeSheet ?: return
        updateState(
            activeSheet = current.copy(attachedScreenshot = null, attachmentError = null),
            overrideSheet = true,
        )
    }

    fun startInlineDictation() {
        val current = _state.value.activeSheet ?: return
        val expectedTicketRef = current.card.ticketRef
        val request = InlineDictationRequest(
            target = InlineDictationTarget.DEVICE_TEST_NOTE,
            fieldLabel = appText.get(R.string.tr_dt_note_field),
            existingText = current.noteText,
            projectKey = current.card.repo,
            ticketId = current.card.id,
        )
        voiceDictationSeam.startDictation(request) { result ->
            val sheetNow = _state.value.activeSheet ?: return@startDictation
            if (!sheetNow.card.ticketRef.equals(expectedTicketRef, ignoreCase = true)) {
                return@startDictation
            }
            val updated = when (result) {
                is InlineDictationResult.Transcript -> sheetNow.copy(
                    noteText = appendDictatedText(sheetNow.noteText, result.text),
                    validationError = null,
                    dictationMessage = null,
                )

                InlineDictationResult.Cancelled -> sheetNow.copy(dictationMessage = null)

                is InlineDictationResult.Unavailable -> sheetNow.copy(dictationMessage = result.reason)
            }
            updateState(activeSheet = updated, overrideSheet = true)
        }
    }

    suspend fun submitSignOff(): TriageDecisionResult<DeviceTestDecisionResponse> {
        val sheet = _state.value.activeSheet
            ?: return TriageDecisionResult.Failed(appText.get(R.string.tr_dt_open_sheet_first))

        val card = sheet.card
        val screenshot = sheet.attachedScreenshot
        updateState(
            activeSheet = sheet.copy(isSubmitting = true, validationError = null),
            overrideSheet = true,
        )

        val result = repository.decideDeviceTest(
            project = card.repo,
            id = card.id,
            decision = sheet.decision,
            note = sheet.noteText.trim().takeIf { it.isNotEmpty() },
            screenshotBytes = screenshot?.bytes,
            screenshotName = screenshot?.fileName,
            expectedUpdatedAtUtc = card.updatedAtUtc,
        )

        val decisionLabel = if (sheet.decision == DeviceTestDecisionKind.PASS) appText.get(R.string.tr_dt_passed) else appText.get(R.string.tr_dt_failed)
        when (result) {
            is TriageDecisionResult.Applied -> {
                val remaining = _state.value.allCards.filterNot {
                    it.repo.equals(card.repo, ignoreCase = true) && it.id.equals(card.id, ignoreCase = true)
                }
                val shotMsg = if (result.data.copiedAttachments.isNotEmpty()) {
                    " " + appText.get(R.string.tr_dt_shot_count, result.data.copiedAttachments.size)
                } else {
                    ""
                }
                updateState(
                    allCards = remaining,
                    activeSheet = null,
                    overrideSheet = true,
                    feedback = TriageDeckFeedback(
                        message = appText.get(R.string.tr_dt_recorded, decisionLabel, card.ticketRef, shotMsg),
                        isError = false,
                    ),
                    overrideFeedback = true,
                )
            }

            is TriageDecisionResult.QueuedOffline -> {
                updateState(
                    queuedItems = deviceTestQueue.items.value,
                    activeSheet = null,
                    overrideSheet = true,
                    feedback = TriageDeckFeedback(
                        message = appText.get(R.string.tr_dt_queued, decisionLabel, card.ticketRef),
                        isError = false,
                    ),
                    overrideFeedback = true,
                )
            }

            is TriageDecisionResult.RefusedInvalidInput -> {
                updateState(
                    activeSheet = sheet.copy(isSubmitting = false, validationError = result.reason),
                    overrideSheet = true,
                )
            }

            is TriageDecisionResult.StaleConflict -> {
                updateState(
                    activeSheet = sheet.copy(
                        isSubmitting = false,
                        validationError = appText.get(R.string.tr_stale_reason, result.reason),
                    ),
                    overrideSheet = true,
                    feedback = TriageDeckFeedback(
                        message = appText.get(R.string.tr_stale_ticket, card.ticketRef),
                        isError = true,
                    ),
                    overrideFeedback = true,
                )
            }

            is TriageDecisionResult.AuthRejected -> {
                updateState(
                    activeSheet = sheet.copy(isSubmitting = false, validationError = result.reason),
                    overrideSheet = true,
                    feedback = TriageDeckFeedback(result.reason, isError = true),
                    overrideFeedback = true,
                )
            }

            is TriageDecisionResult.MissingGrant -> {
                updateState(
                    activeSheet = sheet.copy(isSubmitting = false, validationError = result.reason),
                    overrideSheet = true,
                    feedback = TriageDeckFeedback(result.reason, isError = true),
                    overrideFeedback = true,
                )
            }

            is TriageDecisionResult.RefusedOffline -> {
                updateState(
                    activeSheet = sheet.copy(isSubmitting = false, validationError = result.reason),
                    overrideSheet = true,
                    feedback = TriageDeckFeedback(result.reason, isError = true),
                    overrideFeedback = true,
                )
            }

            is TriageDecisionResult.Failed -> {
                updateState(
                    activeSheet = sheet.copy(isSubmitting = false, validationError = result.reason),
                    overrideSheet = true,
                    feedback = TriageDeckFeedback(result.reason, isError = true),
                    overrideFeedback = true,
                )
            }
        }
        return result
    }

    suspend fun flushOfflineQueue() {
        if (_state.value.isFlushingQueue) return
        updateState(isFlushingQueue = true)
        val summary = repository.flushOfflineDeviceTests()
        val message = when {
            summary.attempted == 0 -> appText.get(R.string.tr_flush_none)
            summary.failed > 0 ->
                appText.get(R.string.tr_flush_partial, summary.delivered, summary.attempted, summary.failed)

            summary.deferredOffline > 0 ->
                appText.get(R.string.tr_flush_deferred, summary.delivered)

            else -> appText.get(R.string.tr_flush_done, summary.delivered)
        }
        updateState(
            queuedItems = deviceTestQueue.items.value,
            isFlushingQueue = false,
            feedback = TriageDeckFeedback(message = message, isError = summary.failed > 0),
            overrideFeedback = true,
        )
    }

    suspend fun removeQueuedDecision(queueId: String) {
        deviceTestQueue.remove(queueId)
        updateState(
            queuedItems = deviceTestQueue.items.value,
            feedback = TriageDeckFeedback(appText.get(R.string.tr_decision_removed), isError = false),
            overrideFeedback = true,
        )
    }

    private fun updateState(
        allCards: List<DeviceTestCard> = _state.value.allCards,
        selectedPlatform: ManualTestPlatformKind = _state.value.selectedPlatform,
        queuedItems: List<QueuedDeviceTestDecision> = _state.value.queuedItems,
        isOnline: Boolean = _state.value.isOnline,
        isFlushingQueue: Boolean = _state.value.isFlushingQueue,
        activeSheet: DeviceTestSignOffSheetState? = _state.value.activeSheet,
        overrideSheet: Boolean = false,
        feedback: TriageDeckFeedback? = _state.value.feedback,
        overrideFeedback: Boolean = false,
    ) {
        val current = _state.value
        _state.value = DeviceTestSignOffReducer.reduce(
            appText = appText,
            allCards = allCards,
            selectedPlatform = selectedPlatform,
            queuedItems = queuedItems,
            isOnline = isOnline,
            isFlushingQueue = isFlushingQueue,
            activeSheet = if (overrideSheet) activeSheet else current.activeSheet,
            feedback = if (overrideFeedback) feedback else current.feedback,
        )
    }
}
