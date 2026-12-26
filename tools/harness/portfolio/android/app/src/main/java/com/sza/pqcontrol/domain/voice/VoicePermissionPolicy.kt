package com.sza.pqcontrol.domain.voice

const val PERMISSION_RECORD_AUDIO = "android.permission.RECORD_AUDIO"

enum class VoicePermissionTrigger {
    APP_LAUNCH,
    TAP_RECORD,
}

sealed interface VoicePermissionDecision {
    data object Proceed : VoicePermissionDecision

    data class RequestRuntimePermission(
        val permission: String = PERMISSION_RECORD_AUDIO,
    ) : VoicePermissionDecision

    data object DoNotRequestAtLaunch : VoicePermissionDecision

    data class Unavailable(
        val reason: String,
        val showOpenAppSettings: Boolean,
        val typedCaptureRemainsAvailable: Boolean = true,
    ) : VoicePermissionDecision
}

/**
 * Enforces just-in-time RECORD_AUDIO permission prompts (only when tapping Record, never at
 * app launch) and plain non-blocking guidance when denied or when no microphone exists.
 */
object VoicePermissionPolicy {
    const val REASON_NO_MICROPHONE =
        "Микрофон на этом устройстве не обнаружен. Вы всё равно можете вводить задачи текстом и прикреплять скриншоты или файлы."
    const val REASON_PERMISSION_DENIED_SETTINGS =
        "Доступ к микрофону отключён. Откройте настройки приложения, чтобы разрешить микрофон, или продолжайте вводить задачи текстом и с вложениями."

    fun evaluate(
        trigger: VoicePermissionTrigger,
        hasMicrophoneHardware: Boolean,
        hasRecordAudioPermission: Boolean,
        isPermanentlyDenied: Boolean,
    ): VoicePermissionDecision {
        if (trigger == VoicePermissionTrigger.APP_LAUNCH) {
            return VoicePermissionDecision.DoNotRequestAtLaunch
        }
        if (!hasMicrophoneHardware) {
            return VoicePermissionDecision.Unavailable(
                reason = REASON_NO_MICROPHONE,
                showOpenAppSettings = false,
                typedCaptureRemainsAvailable = true,
            )
        }
        if (hasRecordAudioPermission) {
            return VoicePermissionDecision.Proceed
        }
        if (isPermanentlyDenied) {
            return VoicePermissionDecision.Unavailable(
                reason = REASON_PERMISSION_DENIED_SETTINGS,
                showOpenAppSettings = true,
                typedCaptureRemainsAvailable = true,
            )
        }
        return VoicePermissionDecision.RequestRuntimePermission(PERMISSION_RECORD_AUDIO)
    }
}
