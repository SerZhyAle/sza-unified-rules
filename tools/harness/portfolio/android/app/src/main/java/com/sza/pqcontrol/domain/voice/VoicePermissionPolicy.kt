package com.sza.pqcontrol.domain.voice

import androidx.annotation.StringRes
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText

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
    @StringRes val REASON_NO_MICROPHONE_RES = R.string.voice_permission_no_microphone
    @StringRes val REASON_PERMISSION_DENIED_SETTINGS_RES = R.string.voice_permission_denied_settings

    fun evaluate(
        trigger: VoicePermissionTrigger,
        hasMicrophoneHardware: Boolean,
        hasRecordAudioPermission: Boolean,
        isPermanentlyDenied: Boolean,
        appText: AppText,
    ): VoicePermissionDecision {
        if (trigger == VoicePermissionTrigger.APP_LAUNCH) {
            return VoicePermissionDecision.DoNotRequestAtLaunch
        }
        if (!hasMicrophoneHardware) {
            return VoicePermissionDecision.Unavailable(
                reason = appText.get(REASON_NO_MICROPHONE_RES),
                showOpenAppSettings = false,
                typedCaptureRemainsAvailable = true,
            )
        }
        if (hasRecordAudioPermission) {
            return VoicePermissionDecision.Proceed
        }
        if (isPermanentlyDenied) {
            return VoicePermissionDecision.Unavailable(
                reason = appText.get(REASON_PERMISSION_DENIED_SETTINGS_RES),
                showOpenAppSettings = true,
                typedCaptureRemainsAvailable = true,
            )
        }
        return VoicePermissionDecision.RequestRuntimePermission(PERMISSION_RECORD_AUDIO)
    }
}
