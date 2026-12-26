package com.sza.pqcontrol.domain.voice

import java.io.File
import java.util.Locale
import kotlin.math.sqrt

enum class VoiceLanguage(
    val label: String,
    val bcp47Tag: String?,
) {
    AUTO("Авто", null),
    RUSSIAN("Русский", "ru-RU"),
    UKRAINIAN("Украинский", "uk-UA"),
    ENGLISH("Английский", "en-US"),
}

enum class VoiceTaskType(
    val wireName: String,
    val slugPrefix: String,
    val label: String,
) {
    FEATURE("feature", "", "Задача"),
    BUG("bug", "bugfix-", "Баг"),
    HOTFIX("hotfix", "hotfix-", "Хотфикс"),
}

enum class VoiceRecorderPhase {
    IDLE,
    RECORDING,
    PAUSED,
    FINALIZING,
    UNDO_COUNTDOWN,
    REVIEW,
    ERROR,
}

enum class VoiceCaptureMode {
    TASK,
    INLINE,
}

data class RecordedAudioClip(
    val filePath: String,
    val fileName: String,
    val mimeType: String = "audio/mp4",
    val durationMs: Long,
    val sizeBytes: Long,
    val sha256: String,
)

data class VoiceCaptureSessionState(
    val isOpen: Boolean = false,
    val mode: VoiceCaptureMode = VoiceCaptureMode.TASK,
    val phase: VoiceRecorderPhase = VoiceRecorderPhase.IDLE,
    val amplitude: Float = 0f,
    val elapsedMs: Long = 0L,
    val selectedLanguage: VoiceLanguage = VoiceLanguage.AUTO,
    val partialTranscript: String = "",
    val finalTranscript: String = "",
    val editableText: String = "",
    val isVoiceOnlyFallback: Boolean = false,
    val sttWarning: String? = null,
    val recordedClip: RecordedAudioClip? = null,
    val routingHint: VoiceRoutingHint? = null,
    val selectedProjectOverride: String? = null,
    val pinTicket: Boolean = false,
    val taskTypeOverride: VoiceTaskType? = null,
    val permissionGuidance: VoicePermissionDecision.Unavailable? = null,
    val isSubmitting: Boolean = false,
    val lastDeliverySummary: String? = null,
    val errorMessage: String? = null,
    val inlineTargetLabel: String? = null,
    val inlineExistingText: String = "",
    val inlineProjectKey: String? = null,
    val inlineTicketId: String? = null,
    val entrySource: VoiceEntrySource = VoiceEntrySource.IN_APP,
    val instantSendEnabled: Boolean = false,
    val undoWindowSeconds: Int = VoiceUndoWindowConfig.DEFAULT_SECONDS,
    val undoWindowState: VoiceUndoWindowState = VoiceUndoWindowState.Idle,
    val lastDeliveryConfirmation: VoiceDeliveryConfirmation? = null,
) {
    val effectiveProjectKey: String?
        get() = selectedProjectOverride?.trim()?.ifEmpty { null }
            ?: routingHint?.suggestedProjectKey

    val effectiveTaskType: VoiceTaskType
        get() = taskTypeOverride ?: routingHint?.suggestedTaskType ?: VoiceTaskType.FEATURE

    val effectiveText: String
        get() = editableText.ifBlank { finalTranscript.ifBlank { partialTranscript } }

    val elapsedFormatted: String
        get() = VoiceElapsedTimerFormatter.format(elapsedMs)
}

object VoiceAmplitudeNormalizer {
    private const val MAX_RAW_AMPLITUDE = 32767f

    /**
     * Maps Android MediaRecorder.getMaxAmplitude() (0..32767) into a perceptual 0..1 level.
     */
    fun normalize(rawAmplitude: Int): Float {
        if (rawAmplitude <= 0) return 0f
        val linear = (rawAmplitude.toFloat() / MAX_RAW_AMPLITUDE).coerceIn(0f, 1f)
        return sqrt(linear).coerceIn(0f, 1f)
    }
}

object VoiceElapsedTimerFormatter {
    fun format(elapsedMs: Long): String {
        val totalSeconds = (elapsedMs / 1000L).coerceAtLeast(0L)
        val minutes = totalSeconds / 60L
        val seconds = totalSeconds % 60L
        return String.format(Locale.US, "%02d:%02d", minutes, seconds)
    }
}

interface VoiceAudioRecorderEngine {
    fun start(outputFile: File)
    fun pause()
    fun resume()
    fun stop(): RecordedAudioClip
    fun cancel()
    fun readAmplitude(): Int
}

interface SpeechTranscriptionEngine {
    val isAvailable: Boolean
    fun start(
        language: VoiceLanguage,
        preferOffline: Boolean,
        onPartial: (String) -> Unit,
        onFinal: (String) -> Unit,
        onError: (String) -> Unit,
    )
    fun stop()
    fun cancel()
}
