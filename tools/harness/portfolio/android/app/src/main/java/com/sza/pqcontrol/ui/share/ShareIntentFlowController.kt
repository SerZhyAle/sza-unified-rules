package com.sza.pqcontrol.ui.share

import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.queue.OfflineCaptureQueueStore
import com.sza.pqcontrol.data.queue.QueuePayloadAttachment
import com.sza.pqcontrol.domain.model.InboxFileRole
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.share.IncomingSharePayload
import com.sza.pqcontrol.share.RawShareIntentData
import com.sza.pqcontrol.share.ShareChooserMode
import com.sza.pqcontrol.share.ShareChooserUiState
import com.sza.pqcontrol.share.ShareIntentParser
import com.sza.pqcontrol.share.ShareParseResult
import com.sza.pqcontrol.triage.DeviceTestCard
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.io.File
import java.util.UUID

/**
 * Pure Kotlin state holder for the Android Share-sheet chooser (Section 7.3):
 * - "New Task": enqueues shared text and safely copied images into `OfflineCaptureQueueStore`.
 * - "Attach to Active Test": lets the owner pick a waiting device test and opens its Pass/Fail
 *   sign-off sheet pre-populated with the shared screenshot and text.
 */
class ShareIntentFlowController(
    private val captureQueue: OfflineCaptureQueueStore,
    private val shareStorageDir: File,
    private val deviceDisplayName: String,
    private val appText: AppText,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val packetIdProvider: () -> String = {
        "pkt-${clockMs()}-${UUID.randomUUID().toString().take(8)}"
    },
    private val onNewTaskEnqueued: (packetId: String, imageCount: Int) -> Unit = { _, _ -> },
    private val onAttachToDeviceTest: (
        card: DeviceTestCard,
        noteText: String,
        screenshotBytes: ByteArray?,
        screenshotName: String?,
    ) -> Unit = { _, _, _, _ -> },
) {
    private val _state = MutableStateFlow(ShareChooserUiState())
    val state: StateFlow<ShareChooserUiState> = _state.asStateFlow()

    fun handleIncomingShare(
        raw: RawShareIntentData,
        defaultProjectKey: String? = null,
    ): ShareParseResult {
        val result = ShareIntentParser.parseAndCopy(
            raw = raw,
            destinationDir = shareStorageDir,
            appText = appText,
            clockMs = clockMs,
        )
        when (result) {
            ShareParseResult.Ignored -> Unit

            is ShareParseResult.Ready -> {
                _state.value = ShareChooserUiState(
                    isOpen = true,
                    mode = ShareChooserMode.CHOOSE_DESTINATION,
                    payload = result.payload,
                    selectedImageIndex = 0,
                    taskProjectKey = defaultProjectKey?.trim()?.lowercase().orEmpty(),
                    taskText = result.payload.effectiveText,
                )
            }

            is ShareParseResult.Rejected -> {
                _state.value = ShareChooserUiState(
                    isOpen = true,
                    mode = ShareChooserMode.CHOOSE_DESTINATION,
                    payload = null,
                    errorNotice = result.reason,
                )
            }
        }
        return result
    }

    fun chooseNewTask() {
        val current = _state.value
        if (current.payload == null) return
        _state.value = current.copy(
            mode = ShareChooserMode.NEW_TASK_COMPOSER,
            validationError = null,
        )
    }

    fun chooseAttachToActiveTest() {
        val current = _state.value
        if (current.payload == null) return
        _state.value = current.copy(
            mode = ShareChooserMode.PICK_ACTIVE_TEST,
            validationError = null,
        )
    }

    fun backToChooser() {
        val current = _state.value
        if (current.payload == null) return
        _state.value = current.copy(
            mode = ShareChooserMode.CHOOSE_DESTINATION,
            validationError = null,
        )
    }

    fun selectSharedImage(index: Int) {
        val current = _state.value
        val count = current.payload?.copiedImages?.size ?: 0
        if (count == 0 || index !in 0 until count) return
        _state.value = current.copy(selectedImageIndex = index)
    }

    fun updateTaskProjectKey(projectKey: String) {
        _state.value = _state.value.copy(taskProjectKey = projectKey, validationError = null)
    }

    fun updateTaskText(text: String) {
        _state.value = _state.value.copy(taskText = text, validationError = null)
    }

    suspend fun submitNewTask(): Boolean {
        val current = _state.value
        val payload = current.payload ?: return false
        val cleanProject = current.taskProjectKey.trim().lowercase().takeIf { it.isNotEmpty() }
        if (!ShareIntentParser.isValidOptionalProjectKey(cleanProject)) {
            _state.value = current.copy(
                validationError = appText.get(R.string.share_project_key_invalid),
            )
            return false
        }

        val cleanText = current.taskText.trim()
        if (cleanText.isEmpty()) {
            _state.value = current.copy(
                validationError = appText.get(R.string.share_task_text_required),
            )
            return false
        }

        _state.value = current.copy(isSubmitting = true, validationError = null)
        val attachments = payload.copiedImages.map { image ->
            QueuePayloadAttachment(
                fileName = image.fileName,
                localPath = image.localFilePath,
                mimeType = image.mimeType,
                role = InboxFileRole.SCREENSHOT,
                sizeBytes = image.sizeBytes,
                sha256 = image.sha256,
            )
        }

        val packetId = packetIdProvider()
        return runCatching {
            captureQueue.enqueueWithFiles(
                packetId = packetId,
                text = cleanText,
                attachments = attachments,
                senderDeviceName = deviceDisplayName,
                createdAtEpochMs = clockMs(),
                project = cleanProject,
            )
        }.fold(
            onSuccess = {
                // Keep copied internal image files intact because OfflineCaptureQueueStore references them.
                _state.value = ShareChooserUiState()
                onNewTaskEnqueued(packetId, attachments.size)
                true
            },
            onFailure = { error ->
                _state.value = _state.value.copy(
                    isSubmitting = false,
                    validationError = error.message ?: appText.get(R.string.share_enqueue_failed),
                )
                false
            },
        )
    }

    fun selectActiveTest(card: DeviceTestCard): Boolean {
        val current = _state.value
        val payload = current.payload ?: return false
        val selectedImage = payload.copiedImages.getOrNull(current.selectedImageIndex)
            ?: payload.copiedImages.firstOrNull()

        var screenshotBytes: ByteArray? = null
        var screenshotName: String? = null
        if (selectedImage != null) {
            val file = File(selectedImage.localFilePath)
            if (file.isFile) {
                screenshotBytes = runCatching { file.readBytes() }.getOrNull()
                screenshotName = selectedImage.fileName
            }
        }

        val note = payload.effectiveText
        _state.value = ShareChooserUiState()
        onAttachToDeviceTest(card, note, screenshotBytes, screenshotName)
        cleanupAfterAttach(payload)
        return true
    }

    fun dismiss() {
        val payload = _state.value.payload
        _state.value = ShareChooserUiState()
        ShareIntentParser.cleanupShareDirectory(payload)
    }

    private fun cleanupAfterAttach(payload: IncomingSharePayload) {
        ShareIntentParser.cleanupShareDirectory(payload)
    }
}
