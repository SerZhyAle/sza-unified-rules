package com.sza.pqcontrol.domain.voice

import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.queue.CaptureDeliveryResult
import com.sza.pqcontrol.data.queue.CaptureTransport
import com.sza.pqcontrol.data.queue.OfflineCaptureQueueStore
import com.sza.pqcontrol.data.queue.QueuePayloadAttachment
import com.sza.pqcontrol.domain.model.ActiveWorkerSnapshot
import com.sza.pqcontrol.domain.model.CaptureDeliveryState
import com.sza.pqcontrol.domain.model.InboxFileRole
import com.sza.pqcontrol.domain.model.OfflineCaptureQueueItem
import com.sza.pqcontrol.domain.text.AppText
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File

data class VoiceSubmissionOutcome(
    val packetId: String,
    val state: CaptureDeliveryState,
    val assignedTicketIds: List<String>,
    val statusLabel: String,
    val summaryMessage: String,
    val exportedToDriveSpool: Boolean,
)

/**
 * Orchestrates both full voice-task capture (TASK mode: records .m4a AAC, transcribes verbatim,
 * runs smart routing hints, enforces draft-only release guardrail, and delivers via direct TLS
 * or offline INBOX-PACKET v2 queue) and reusable inline dictation (INLINE mode: inserts verbatim
 * transcript into approval/quiz/rejection/session prompt fields without creating a ticket).
 */
class VoiceCaptureController(
    private val recorder: VoiceAudioRecorderEngine,
    private val stt: SpeechTranscriptionEngine,
    private val clipsDirectory: File,
    private val appText: AppText,
    private val deliveryCoordinator: VoiceTaskDeliveryCoordinator? = null,
    private val registryProvider: () -> List<VoiceProjectRegistryEntry> = { emptyList() },
    private val preferOfflineStt: Boolean = true,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val packetIdFactory: () -> String = { "voice-${System.currentTimeMillis()}" },
    private val onRequestRecordAudioPermission: () -> Unit = {},
) {
    private val _state = MutableStateFlow(VoiceCaptureSessionState())
    val state: StateFlow<VoiceCaptureSessionState> = _state.asStateFlow()

    private var activeClipFile: File? = null
    private var accumulatedElapsedMs: Long = 0L
    private var segmentStartedAtMs: Long = 0L
    private var pendingInlineCallback: ((String, String) -> Unit)? = null
    private var pendingInlineCancelledCallback: (() -> Unit)? = null
    private var pendingInlineUnavailableCallback: ((reason: String, permissionDenied: Boolean) -> Unit)? = null
    private var pendingAutoStartOnPermission: Boolean = false
    private val actionMutex = Mutex()

    fun openTaskCapture(preselectedProject: String? = null) {
        pendingInlineCallback = null
        pendingInlineCancelledCallback = null
        pendingInlineUnavailableCallback = null
        val cleanProject = preselectedProject?.trim()?.ifEmpty { null }
        val baseHint = VoiceRoutingHintAnalyzer.analyze("", registryProvider(), cleanProject)
        _state.value = VoiceCaptureSessionState(
            isOpen = true,
            mode = VoiceCaptureMode.TASK,
            phase = VoiceRecorderPhase.IDLE,
            selectedLanguage = _state.value.selectedLanguage,
            routingHint = baseHint,
            selectedProjectOverride = cleanProject,
            entrySource = VoiceEntrySource.IN_APP,
            instantSendEnabled = false,
            undoWindowSeconds = _state.value.undoWindowSeconds,
            undoWindowState = VoiceUndoWindowState.Idle,
        )
    }

    fun openQuickVoiceEntry(
        source: VoiceEntrySource,
        undoWindowSeconds: Int = VoiceUndoWindowConfig.DEFAULT_SECONDS,
        instantSendEnabled: Boolean = true,
        preselectedProject: String? = null,
    ) {
        pendingInlineCallback = null
        pendingInlineCancelledCallback = null
        pendingInlineUnavailableCallback = null
        val cleanProject = preselectedProject?.trim()?.ifEmpty { null }
        val baseHint = VoiceRoutingHintAnalyzer.analyze("", registryProvider(), cleanProject)
        val clampedUndo = VoiceUndoWindowConfig.clampSeconds(undoWindowSeconds)
        _state.value = VoiceCaptureSessionState(
            isOpen = true,
            mode = VoiceCaptureMode.TASK,
            phase = VoiceRecorderPhase.IDLE,
            selectedLanguage = _state.value.selectedLanguage,
            routingHint = baseHint,
            selectedProjectOverride = cleanProject,
            entrySource = source,
            instantSendEnabled = instantSendEnabled,
            undoWindowSeconds = clampedUndo,
            undoWindowState = VoiceUndoWindowState.Idle,
        )
    }

    fun setUndoWindowSeconds(seconds: Int) {
        _state.value = _state.value.copy(
            undoWindowSeconds = VoiceUndoWindowConfig.clampSeconds(seconds),
        )
    }

    fun openInlineDictation(
        fieldLabel: String,
        existingText: String,
        projectKey: String? = null,
        ticketId: String? = null,
        onTranscript: (text: String, languageTag: String) -> Unit,
        onCancelled: () -> Unit = {},
        onUnavailable: (reason: String, permissionDenied: Boolean) -> Unit = { _, _ -> },
    ) {
        pendingInlineCallback = onTranscript
        pendingInlineCancelledCallback = onCancelled
        pendingInlineUnavailableCallback = onUnavailable
        _state.value = VoiceCaptureSessionState(
            isOpen = true,
            mode = VoiceCaptureMode.INLINE,
            phase = VoiceRecorderPhase.IDLE,
            selectedLanguage = _state.value.selectedLanguage,
            inlineTargetLabel = fieldLabel,
            inlineExistingText = existingText,
            inlineProjectKey = projectKey,
            inlineTicketId = ticketId,
        )
    }

    fun selectLanguage(language: VoiceLanguage) {
        _state.value = _state.value.copy(selectedLanguage = language)
    }

    fun selectProjectOverride(projectKey: String?) {
        val clean = projectKey?.trim()?.ifEmpty { null }
        val current = _state.value
        val hint = VoiceRoutingHintAnalyzer.analyze(current.effectiveText, registryProvider(), clean)
        _state.value = current.copy(
            selectedProjectOverride = clean,
            routingHint = hint,
            pinTicket = current.pinTicket || hint.suggestPin,
        )
    }

    fun selectTaskTypeOverride(taskType: VoiceTaskType?) {
        _state.value = _state.value.copy(taskTypeOverride = taskType)
    }

    fun setPinTicket(pin: Boolean) {
        _state.value = _state.value.copy(pinTicket = pin)
    }

    fun updateEditableText(text: String) {
        val current = _state.value
        val hint = if (current.mode == VoiceCaptureMode.TASK) {
            VoiceRoutingHintAnalyzer.analyze(text, registryProvider(), current.selectedProjectOverride)
        } else {
            null
        }
        _state.value = current.copy(
            editableText = text,
            routingHint = hint,
            isVoiceOnlyFallback = text.isBlank() && current.recordedClip != null,
        )
    }

    fun startRecording(
        hasMicrophoneHardware: Boolean,
        hasRecordAudioPermission: Boolean,
        isPermanentlyDenied: Boolean,
    ): VoicePermissionDecision {
        val decision = VoicePermissionPolicy.evaluate(
            trigger = VoicePermissionTrigger.TAP_RECORD,
            hasMicrophoneHardware = hasMicrophoneHardware,
            hasRecordAudioPermission = hasRecordAudioPermission,
            isPermanentlyDenied = isPermanentlyDenied,
            appText = appText,
        )
        when (decision) {
            VoicePermissionDecision.Proceed -> {
                pendingAutoStartOnPermission = false
                beginRecordingInternal()
            }

            is VoicePermissionDecision.RequestRuntimePermission -> {
                pendingAutoStartOnPermission = true
                _state.value = _state.value.copy(permissionGuidance = null, errorMessage = null)
                onRequestRecordAudioPermission()
            }

            is VoicePermissionDecision.Unavailable -> {
                pendingAutoStartOnPermission = false
                _state.value = _state.value.copy(
                    permissionGuidance = decision,
                    phase = VoiceRecorderPhase.IDLE,
                )
                if (_state.value.mode == VoiceCaptureMode.INLINE) {
                    pendingInlineUnavailableCallback?.invoke(decision.reason, hasMicrophoneHardware)
                }
            }

            VoicePermissionDecision.DoNotRequestAtLaunch -> Unit
        }
        return decision
    }

    fun onPermissionResult(granted: Boolean, isPermanentlyDenied: Boolean) {
        if (granted) {
            _state.value = _state.value.copy(permissionGuidance = null, errorMessage = null)
            if (pendingAutoStartOnPermission) {
                pendingAutoStartOnPermission = false
                beginRecordingInternal()
            }
        } else {
            pendingAutoStartOnPermission = false
            val decision = VoicePermissionPolicy.evaluate(
                trigger = VoicePermissionTrigger.TAP_RECORD,
                hasMicrophoneHardware = true,
                hasRecordAudioPermission = false,
                isPermanentlyDenied = isPermanentlyDenied,
                appText = appText,
            )
            val guidance = decision as? VoicePermissionDecision.Unavailable
                ?: VoicePermissionDecision.Unavailable(
                    reason = appText.get(VoicePermissionPolicy.REASON_PERMISSION_DENIED_SETTINGS_RES),
                    showOpenAppSettings = true,
                    typedCaptureRemainsAvailable = true,
                )
            _state.value = _state.value.copy(
                permissionGuidance = guidance,
                phase = VoiceRecorderPhase.IDLE,
            )
            if (_state.value.mode == VoiceCaptureMode.INLINE) {
                pendingInlineUnavailableCallback?.invoke(guidance.reason, true)
            }
        }
    }

    private fun beginRecordingInternal() {
        if (!clipsDirectory.exists()) {
            clipsDirectory.mkdirs()
        }
        val fileName = "${packetIdFactory()}.m4a"
        val outFile = File(clipsDirectory, fileName)
        activeClipFile = outFile
        accumulatedElapsedMs = 0L
        segmentStartedAtMs = clockMs()

        runCatching {
            recorder.start(outFile)
        }.onFailure { err ->
            activeClipFile = null
            _state.value = _state.value.copy(
                phase = VoiceRecorderPhase.ERROR,
                errorMessage = appText.get(R.string.voice_record_start_failed, err.message ?: err::class.java.simpleName),
            )
            return
        }

        val currentLang = _state.value.selectedLanguage
        _state.value = _state.value.copy(
            phase = VoiceRecorderPhase.RECORDING,
            amplitude = 0f,
            elapsedMs = 0L,
            partialTranscript = "",
            finalTranscript = "",
            editableText = "",
            isVoiceOnlyFallback = false,
            sttWarning = null,
            recordedClip = null,
            permissionGuidance = null,
            errorMessage = null,
            lastDeliverySummary = null,
        )

        if (stt.isAvailable) {
            stt.start(
                language = currentLang,
                preferOffline = preferOfflineStt,
                onPartial = { partial ->
                    _state.value = _state.value.copy(partialTranscript = partial)
                },
                onFinal = { finalText ->
                    val current = _state.value
                    val preserved = if (finalText.isNotEmpty()) finalText else current.partialTranscript
                    val hint = if (current.mode == VoiceCaptureMode.TASK) {
                        VoiceRoutingHintAnalyzer.analyze(preserved, registryProvider(), current.selectedProjectOverride)
                    } else {
                        null
                    }
                    _state.value = current.copy(
                        finalTranscript = preserved,
                        editableText = if (current.editableText.isBlank()) preserved else current.editableText,
                        isVoiceOnlyFallback = preserved.isBlank(),
                        routingHint = hint,
                        pinTicket = current.pinTicket || (hint?.suggestPin == true),
                    )
                },
                onError = { sttErr ->
                    val current = _state.value
                    val hasText = current.finalTranscript.isNotBlank() || current.partialTranscript.isNotBlank()
                    _state.value = current.copy(
                        sttWarning = if (hasText) {
                            sttErr
                        } else {
                            appText.get(R.string.voice_stt_fallback_warning, sttErr)
                        },
                        isVoiceOnlyFallback = !hasText,
                    )
                },
            )
        } else {
            _state.value = _state.value.copy(
                sttWarning = appText.get(R.string.voice_stt_missing_warning),
                isVoiceOnlyFallback = true,
            )
        }
    }

    fun pollMeterTick() {
        val current = _state.value
        if (current.phase != VoiceRecorderPhase.RECORDING) return
        val now = clockMs()
        val elapsed = accumulatedElapsedMs + (now - segmentStartedAtMs).coerceAtLeast(0L)
        val level = VoiceAmplitudeNormalizer.normalize(recorder.readAmplitude())
        _state.value = current.copy(amplitude = level, elapsedMs = elapsed)
    }

    fun pauseRecording() {
        val current = _state.value
        if (current.phase != VoiceRecorderPhase.RECORDING) return
        accumulatedElapsedMs += (clockMs() - segmentStartedAtMs).coerceAtLeast(0L)
        runCatching { recorder.pause() }
        _state.value = current.copy(
            phase = VoiceRecorderPhase.PAUSED,
            amplitude = 0f,
            elapsedMs = accumulatedElapsedMs,
        )
    }

    fun resumeRecording() {
        val current = _state.value
        if (current.phase != VoiceRecorderPhase.PAUSED) return
        segmentStartedAtMs = clockMs()
        runCatching { recorder.resume() }
        _state.value = current.copy(phase = VoiceRecorderPhase.RECORDING)
    }

    fun finishRecording() {
        val current = _state.value
        if (current.phase != VoiceRecorderPhase.RECORDING && current.phase != VoiceRecorderPhase.PAUSED) {
            return
        }
        if (current.phase == VoiceRecorderPhase.RECORDING) {
            accumulatedElapsedMs += (clockMs() - segmentStartedAtMs).coerceAtLeast(0L)
        }
        _state.value = current.copy(phase = VoiceRecorderPhase.FINALIZING, amplitude = 0f)
        if (stt.isAvailable) {
            runCatching { stt.stop() }
        }
        val clip = runCatching { recorder.stop() }.getOrElse { err ->
            activeClipFile = null
            _state.value = _state.value.copy(
                phase = VoiceRecorderPhase.ERROR,
                errorMessage = appText.get(R.string.voice_record_save_failed, err.message ?: err::class.java.simpleName),
            )
            return
        }
        activeClipFile = null

        val afterStop = _state.value
        val verbatimText = afterStop.editableText
            .ifBlank { afterStop.finalTranscript }
            .ifBlank { afterStop.partialTranscript }
        val isVoiceOnly = verbatimText.isBlank()
        val hint = if (afterStop.mode == VoiceCaptureMode.TASK) {
            VoiceRoutingHintAnalyzer.analyze(
                transcript = verbatimText,
                registry = registryProvider(),
                explicitProjectKey = afterStop.selectedProjectOverride,
            )
        } else {
            null
        }
        val resolvedPin = afterStop.pinTicket || (hint?.suggestPin == true)
        val resolvedProject = afterStop.selectedProjectOverride ?: hint?.suggestedProjectKey
        val resolvedTaskType = afterStop.taskTypeOverride ?: hint?.suggestedTaskType ?: VoiceTaskType.FEATURE

        if (afterStop.mode == VoiceCaptureMode.TASK &&
            afterStop.instantSendEnabled &&
            afterStop.undoWindowSeconds > 0
        ) {
            val undoState = VoiceUndoWindowMachine.start(
                durationSeconds = afterStop.undoWindowSeconds,
                nowEpochMs = clockMs(),
                previewText = verbatimText,
                isVoiceOnly = isVoiceOnly,
                suggestedProjectKey = resolvedProject,
                taskType = resolvedTaskType,
                entrySource = afterStop.entrySource,
            )
            val nextPhase = if (undoState is VoiceUndoWindowState.CountingDown) {
                VoiceRecorderPhase.UNDO_COUNTDOWN
            } else {
                VoiceRecorderPhase.REVIEW
            }
            _state.value = afterStop.copy(
                phase = nextPhase,
                elapsedMs = accumulatedElapsedMs.coerceAtLeast(clip.durationMs),
                recordedClip = clip,
                editableText = verbatimText,
                isVoiceOnlyFallback = isVoiceOnly,
                routingHint = hint,
                pinTicket = resolvedPin,
                undoWindowState = undoState,
            )
            return
        }

        _state.value = afterStop.copy(
            phase = VoiceRecorderPhase.REVIEW,
            elapsedMs = accumulatedElapsedMs.coerceAtLeast(clip.durationMs),
            recordedClip = clip,
            editableText = verbatimText,
            isVoiceOnlyFallback = isVoiceOnly,
            routingHint = hint,
            pinTicket = resolvedPin,
            undoWindowState = VoiceUndoWindowState.Idle,
        )
    }

    fun tickUndoWindow(): Boolean {
        val current = _state.value
        if (current.phase != VoiceRecorderPhase.UNDO_COUNTDOWN) return false
        val next = VoiceUndoWindowMachine.tick(current.undoWindowState, clockMs())
        _state.value = current.copy(undoWindowState = next)
        return next is VoiceUndoWindowState.ReadyToSend
    }

    fun undoPendingSend() {
        val current = _state.value
        val cancelled = VoiceUndoWindowMachine.undo(current.undoWindowState, clockMs())
        current.recordedClip?.let { clip ->
            runCatching { File(clip.filePath).delete() }
        }
        activeClipFile?.let { file ->
            if (file.exists()) runCatching { file.delete() }
        }
        activeClipFile = null
        _state.value = VoiceCaptureSessionState(
            isOpen = false,
            selectedLanguage = current.selectedLanguage,
            undoWindowSeconds = current.undoWindowSeconds,
            undoWindowState = cancelled,
            lastDeliverySummary = appText.get(R.string.voice_task_cancelled),
            lastDeliveryConfirmation = current.lastDeliveryConfirmation,
        )
    }

    fun pauseUndoForEdit() {
        val current = _state.value
        if (current.phase != VoiceRecorderPhase.UNDO_COUNTDOWN) return
        val paused = VoiceUndoWindowMachine.edit(current.undoWindowState, clockMs())
        _state.value = current.copy(
            phase = VoiceRecorderPhase.REVIEW,
            instantSendEnabled = false,
            undoWindowState = paused,
        )
    }

    fun triggerSendNowFromUndo(): Boolean {
        val current = _state.value
        if (current.phase != VoiceRecorderPhase.UNDO_COUNTDOWN) return false
        val ready = VoiceUndoWindowMachine.sendNow(current.undoWindowState)
        _state.value = current.copy(undoWindowState = ready)
        return ready is VoiceUndoWindowState.ReadyToSend
    }

    fun cancelRecording() {
        pendingAutoStartOnPermission = false
        val current = _state.value
        if (current.phase == VoiceRecorderPhase.RECORDING || current.phase == VoiceRecorderPhase.PAUSED) {
            if (stt.isAvailable) runCatching { stt.cancel() }
            runCatching { recorder.cancel() }
        }
        activeClipFile?.let { file ->
            if (file.exists()) runCatching { file.delete() }
        }
        activeClipFile = null
        current.recordedClip?.let { clip ->
            runCatching { File(clip.filePath).delete() }
        }
        val inlineCancel = pendingInlineCancelledCallback
        pendingInlineCallback = null
        pendingInlineCancelledCallback = null
        pendingInlineUnavailableCallback = null
        inlineCancel?.invoke()
        _state.value = VoiceCaptureSessionState(
            isOpen = false,
            selectedLanguage = current.selectedLanguage,
        )
    }

    fun dismissSheet() {
        val current = _state.value
        if (current.phase == VoiceRecorderPhase.RECORDING || current.phase == VoiceRecorderPhase.PAUSED) {
            cancelRecording()
            return
        }
        if (current.phase == VoiceRecorderPhase.UNDO_COUNTDOWN) {
            undoPendingSend()
            return
        }
        if (current.mode == VoiceCaptureMode.INLINE && current.permissionGuidance == null) {
            pendingInlineCancelledCallback?.invoke()
        }
        pendingInlineCallback = null
        pendingInlineCancelledCallback = null
        pendingInlineUnavailableCallback = null
        _state.value = current.copy(isOpen = false)
    }

    fun confirmInlineInsert(): Boolean {
        val current = _state.value
        if (current.mode != VoiceCaptureMode.INLINE) return false
        val transcript = current.effectiveText
        if (transcript.isBlank()) {
            _state.value = current.copy(
                errorMessage = appText.get(R.string.voice_inline_nothing_recognized),
            )
            return false
        }
        val callback = pendingInlineCallback
        pendingInlineCallback = null
        pendingInlineCancelledCallback = null
        pendingInlineUnavailableCallback = null
        // Delete temporary inline audio so inline remarks never create ticket attachments or packets.
        current.recordedClip?.let { clip ->
            runCatching { File(clip.filePath).delete() }
        }
        _state.value = VoiceCaptureSessionState(
            isOpen = false,
            selectedLanguage = current.selectedLanguage,
        )
        callback?.invoke(transcript, current.selectedLanguage.bcp47Tag.orEmpty())
        return true
    }

    suspend fun submitVoiceTask(
        senderDeviceName: String,
        isOnline: Boolean,
        driveInboxRoot: File? = null,
    ): VoiceSubmissionOutcome? = actionMutex.withLock {
        val current = _state.value
        if (current.mode != VoiceCaptureMode.TASK) return@withLock null
        val clip = current.recordedClip ?: return@withLock null
        val coordinator = deliveryCoordinator ?: return@withLock null

        _state.value = current.copy(isSubmitting = true, errorMessage = null)
        val verbatimText = current.editableText.ifBlank { current.finalTranscript }.ifBlank { current.partialTranscript }
        val textOrNull = if (verbatimText.isBlank()) null else verbatimText
        val hint = VoiceRoutingHintAnalyzer.analyze(
            transcript = verbatimText,
            registry = registryProvider(),
            explicitProjectKey = current.selectedProjectOverride,
        )
        val outcome = coordinator.submit(
            clip = clip,
            transcriptVerbatim = textOrNull,
            projectKey = current.effectiveProjectKey,
            senderDeviceName = senderDeviceName,
            isOnline = isOnline,
            driveInboxRoot = driveInboxRoot,
            pin = current.pinTicket,
            taskType = current.effectiveTaskType,
            language = current.selectedLanguage,
        )
        val confirmation = VoiceDeliveryConfirmationPresenter.fromOutcome(
            appText = appText,
            outcome = outcome,
            projectKey = current.effectiveProjectKey,
            createdAtEpochMs = clockMs(),
        )
        _state.value = _state.value.copy(
            isSubmitting = false,
            isOpen = false,
            phase = VoiceRecorderPhase.IDLE,
            recordedClip = null,
            routingHint = hint,
            undoWindowState = VoiceUndoWindowState.Idle,
            lastDeliverySummary = confirmation.headline,
            lastDeliveryConfirmation = confirmation,
        )
        outcome
    }
}
