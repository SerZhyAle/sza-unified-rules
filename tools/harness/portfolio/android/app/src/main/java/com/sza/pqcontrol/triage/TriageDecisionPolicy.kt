package com.sza.pqcontrol.triage

import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.R

enum class TriageActionKind {
    APPROVAL_APPROVE,
    APPROVAL_REQUEST_CHANGES,
    APPROVAL_REJECT,
    QUIZ_ANSWER,
    OWNER_ACTION_DONE,
    OWNER_ACTION_DEFER,
    DEVICE_TEST_PASS,
    DEVICE_TEST_FAIL,
}

sealed interface TriagePolicyVerdict {
    data object AllowOnline : TriagePolicyVerdict
    data object AllowOfflineQueue : TriagePolicyVerdict

    data class RefusedOffline(
        val action: TriageActionKind,
        val reason: String,
    ) : TriagePolicyVerdict

    data class RefusedInvalidInput(
        val action: TriageActionKind,
        val reason: String,
    ) : TriagePolicyVerdict
}

/**
 * Enforces Section 7.2 offline write policy:
 * - Strategic spec approvals, quiz answers, and owner-action closures are refused offline.
 * - Device-test Pass/Fail decisions and validated phone screenshots may queue durably offline.
 * - Zero batch Approve All shortcuts are permitted.
 */
object TriageDecisionPolicy {
    const val MAX_SCREENSHOT_BYTES = 45 * 1024
    const val MAX_ATTACHMENT_CHUNK_BYTES = 36 * 1024
    const val MAX_ATTACHMENT_FILE_BYTES = 4 * 1024 * 1024

    private val PNG_SIGNATURE = byteArrayOf(
        0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    )
    private val JPEG_SIGNATURE = byteArrayOf(
        0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(),
    )
    private val RIFF_SIGNATURE = byteArrayOf(0x52, 0x49, 0x46, 0x46)
    private val WEBP_SIGNATURE = byteArrayOf(0x57, 0x45, 0x42, 0x50)

    private val INVALID_FILE_CHARS = setOf('<', '>', '"', '|', '?', '*')

    fun isAllowedOffline(action: TriageActionKind): Boolean = when (action) {
        TriageActionKind.DEVICE_TEST_PASS,
        TriageActionKind.DEVICE_TEST_FAIL,
        -> true

        TriageActionKind.APPROVAL_APPROVE,
        TriageActionKind.APPROVAL_REQUEST_CHANGES,
        TriageActionKind.APPROVAL_REJECT,
        TriageActionKind.QUIZ_ANSWER,
        TriageActionKind.OWNER_ACTION_DONE,
        TriageActionKind.OWNER_ACTION_DEFER,
        -> false
    }

    fun evaluate(
        appText: AppText,
        action: TriageActionKind, isOnline: Boolean): TriagePolicyVerdict {
        if (isOnline) return TriagePolicyVerdict.AllowOnline
        if (isAllowedOffline(action)) return TriagePolicyVerdict.AllowOfflineQueue
        val label = when (action) {
            TriageActionKind.APPROVAL_APPROVE,
            TriageActionKind.APPROVAL_REQUEST_CHANGES,
            TriageActionKind.APPROVAL_REJECT,
            -> appText.get(R.string.tr_offline_approval)

            TriageActionKind.QUIZ_ANSWER ->
                appText.get(R.string.tr_offline_quiz)

            TriageActionKind.OWNER_ACTION_DONE,
            TriageActionKind.OWNER_ACTION_DEFER,
            -> appText.get(R.string.tr_offline_owner)

            TriageActionKind.DEVICE_TEST_PASS,
            TriageActionKind.DEVICE_TEST_FAIL,
            -> ""
        }
        return TriagePolicyVerdict.RefusedOffline(action = action, reason = label)
    }

    fun actionKindFor(decision: ApprovalDecisionKind): TriageActionKind = when (decision) {
        ApprovalDecisionKind.APPROVE -> TriageActionKind.APPROVAL_APPROVE
        ApprovalDecisionKind.REQUEST_CHANGES -> TriageActionKind.APPROVAL_REQUEST_CHANGES
        ApprovalDecisionKind.REJECT -> TriageActionKind.APPROVAL_REJECT
    }

    fun actionKindFor(decision: OwnerActionDecisionKind): TriageActionKind = when (decision) {
        OwnerActionDecisionKind.DONE -> TriageActionKind.OWNER_ACTION_DONE
        OwnerActionDecisionKind.DEFER -> TriageActionKind.OWNER_ACTION_DEFER
    }

    fun actionKindFor(decision: DeviceTestDecisionKind): TriageActionKind = when (decision) {
        DeviceTestDecisionKind.PASS -> TriageActionKind.DEVICE_TEST_PASS
        DeviceTestDecisionKind.FAIL -> TriageActionKind.DEVICE_TEST_FAIL
    }

    fun isSafeSingleFileName(name: String?): Boolean {
        val raw = name?.trim().orEmpty()
        if (raw.isEmpty()) return false
        if (raw == ".") return false
        if (raw.contains("..")) return false
        if (raw.indexOf('\u0000') >= 0) return false
        if (raw.indexOf('/') >= 0 || raw.indexOf('\\') >= 0 || raw.indexOf(':') >= 0) return false
        for (ch in raw) {
            if (ch.code < 0x20 || ch in INVALID_FILE_CHARS) return false
        }
        return true
    }

    fun detectSupportedImageExtension(bytes: ByteArray): String? {
        if (bytes.size >= PNG_SIGNATURE.size && startsWith(bytes, PNG_SIGNATURE)) return ".png"
        if (bytes.size >= JPEG_SIGNATURE.size && startsWith(bytes, JPEG_SIGNATURE)) return ".jpg"
        if (bytes.size >= 12 &&
            startsWith(bytes, RIFF_SIGNATURE) &&
            bytes[8] == WEBP_SIGNATURE[0] &&
            bytes[9] == WEBP_SIGNATURE[1] &&
            bytes[10] == WEBP_SIGNATURE[2] &&
            bytes[11] == WEBP_SIGNATURE[3]
        ) {
            return ".webp"
        }
        return null
    }

    fun validateApprovalRequest(
        appText: AppText,
        approvalTarget: String,
        decision: ApprovalDecisionKind,
        feedback: String? = null,
        reason: String? = null,
        note: String? = null,
        isOnline: Boolean,
    ): TriagePolicyVerdict {
        val action = actionKindFor(decision)
        val cleanTarget = approvalTarget.trim()
        if (cleanTarget.isEmpty()) {
            return TriagePolicyVerdict.RefusedInvalidInput(action, appText.get(R.string.tr_need_approval_target))
        }
        if (TriageDeckNormalizer.isBatchApprovalTarget(cleanTarget)) {
            return TriagePolicyVerdict.RefusedInvalidInput(
                action,
                appText.get(R.string.tr_no_batch_approval),
            )
        }
        when (decision) {
            ApprovalDecisionKind.REQUEST_CHANGES -> {
                val effective = feedback?.trim().takeUnless { it.isNullOrEmpty() } ?: note?.trim().orEmpty()
                if (effective.isEmpty()) {
                    return TriagePolicyVerdict.RefusedInvalidInput(
                        action,
                        appText.get(R.string.tr_need_changes_comment),
                    )
                }
            }

            ApprovalDecisionKind.REJECT -> {
                val effective = reason?.trim().takeUnless { it.isNullOrEmpty() } ?: note?.trim().orEmpty()
                if (effective.isEmpty()) {
                    return TriagePolicyVerdict.RefusedInvalidInput(
                        action,
                        appText.get(R.string.tr_need_reject_reason),
                    )
                }
            }

            ApprovalDecisionKind.APPROVE -> Unit
        }
        return evaluate(appText, action, isOnline)
    }

    fun validateQuizAnswer(
        appText: AppText,
        questionTarget: String,
        answer: String,
        isOnline: Boolean,
    ): TriagePolicyVerdict {
        val action = TriageActionKind.QUIZ_ANSWER
        if (questionTarget.trim().isEmpty()) {
            return TriagePolicyVerdict.RefusedInvalidInput(action, appText.get(R.string.tr_need_question_key))
        }
        if (answer.trim().isEmpty()) {
            return TriagePolicyVerdict.RefusedInvalidInput(action, appText.get(R.string.tr_need_answer))
        }
        return evaluate(appText, action, isOnline)
    }

    fun validateOwnerAction(
        appText: AppText,
        target: String,
        decision: OwnerActionDecisionKind,
        observed: String? = null,
        isOnline: Boolean,
    ): TriagePolicyVerdict {
        val action = actionKindFor(decision)
        if (target.trim().isEmpty()) {
            return TriagePolicyVerdict.RefusedInvalidInput(action, appText.get(R.string.tr_need_owner_target))
        }
        if (decision == OwnerActionDecisionKind.DONE && observed?.trim().isNullOrEmpty()) {
            return TriagePolicyVerdict.RefusedInvalidInput(
                action,
                appText.get(R.string.tr_need_observed),
            )
        }
        return evaluate(appText, action, isOnline)
    }

    fun validateDeviceTest(
        appText: AppText,
        project: String,
        id: String,
        decision: DeviceTestDecisionKind,
        screenshotBytes: ByteArray? = null,
        screenshotName: String? = null,
        isOnline: Boolean,
    ): TriagePolicyVerdict {
        val action = actionKindFor(decision)
        if (project.trim().isEmpty() || id.trim().isEmpty()) {
            return TriagePolicyVerdict.RefusedInvalidInput(action, appText.get(R.string.tr_need_project_ticket))
        }
        if (!screenshotName.isNullOrBlank() && !isSafeSingleFileName(screenshotName)) {
            return TriagePolicyVerdict.RefusedInvalidInput(action, appText.get(R.string.tr_bad_screenshot_name))
        }
        if (screenshotBytes != null) {
            if (screenshotBytes.isEmpty() || screenshotBytes.size > MAX_SCREENSHOT_BYTES) {
                return TriagePolicyVerdict.RefusedInvalidInput(
                    action,
                    appText.get(R.string.tr_screenshot_size, MAX_SCREENSHOT_BYTES),
                )
            }
            if (detectSupportedImageExtension(screenshotBytes) == null) {
                return TriagePolicyVerdict.RefusedInvalidInput(
                    action,
                    appText.get(R.string.tr_screenshot_invalid),
                )
            }
        }
        return evaluate(appText, action, isOnline)
    }

    private fun startsWith(data: ByteArray, prefix: ByteArray): Boolean {
        if (data.size < prefix.size) return false
        for (i in prefix.indices) {
            if (data[i] != prefix[i]) return false
        }
        return true
    }
}
