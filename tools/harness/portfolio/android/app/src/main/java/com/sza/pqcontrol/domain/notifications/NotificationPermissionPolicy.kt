package com.sza.pqcontrol.domain.notifications

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText

const val POST_NOTIFICATIONS_MIN_SDK = 33
const val PERMISSION_POST_NOTIFICATIONS = "android.permission.POST_NOTIFICATIONS"

enum class NotificationPermissionTrigger {
    APP_LAUNCH,
    ENABLE_ALERTS_TOGGLE,
    EXPLICIT_SETUP_PROMPT,
}

sealed interface NotificationPermissionDecision {
    data object AlreadyGranted : NotificationPermissionDecision
    data class RequestRuntimePermission(val permission: String) : NotificationPermissionDecision
    data object DoNotRequestAtLaunch : NotificationPermissionDecision
}

object NotificationPermissionPolicy {
    fun requiresRuntimePermission(sdkInt: Int): Boolean = sdkInt >= POST_NOTIFICATIONS_MIN_SDK

    fun decide(
        sdkInt: Int,
        isGranted: Boolean,
        trigger: NotificationPermissionTrigger,
    ): NotificationPermissionDecision {
        if (!requiresRuntimePermission(sdkInt) || isGranted) {
            return NotificationPermissionDecision.AlreadyGranted
        }
        return when (trigger) {
            NotificationPermissionTrigger.APP_LAUNCH -> NotificationPermissionDecision.DoNotRequestAtLaunch
            NotificationPermissionTrigger.ENABLE_ALERTS_TOGGLE,
            NotificationPermissionTrigger.EXPLICIT_SETUP_PROMPT,
            -> NotificationPermissionDecision.RequestRuntimePermission(PERMISSION_POST_NOTIFICATIONS)
        }
    }

    fun deniedGuidance(permanentlyDenied: Boolean, appText: AppText): String =
        appText.get(
            if (permanentlyDenied) {
                R.string.notif_permission_blocked_guidance
            } else {
                R.string.notif_permission_declined_guidance
            },
        )
}
