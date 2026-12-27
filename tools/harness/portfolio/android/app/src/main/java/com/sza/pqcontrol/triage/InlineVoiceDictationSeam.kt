package com.sza.pqcontrol.triage

enum class InlineDictationTarget {
    APPROVAL_REQUEST_CHANGES,
    APPROVAL_REJECT_REASON,
    QUIZ_REASON,
    OWNER_ACTION_OBSERVED,
    DEVICE_TEST_NOTE,
    SESSION_LAUNCH_PROMPT,
    SESSION_REPLY,
}

data class InlineDictationRequest(
    val target: InlineDictationTarget,
    val fieldLabel: String,
    val existingText: String = "",
    val projectKey: String? = null,
    val ticketId: String? = null,
)

sealed interface InlineDictationResult {
    data class Transcript(
        val text: String,
        val languageTag: String = "",
    ) : InlineDictationResult

    data object Cancelled : InlineDictationResult

    data class Unavailable(
        val reason: String,
        val permissionDenied: Boolean = false,
    ) : InlineDictationResult
}

/**
 * Seam wired by CANONR-1064 / CANONR-1015 to attach inline speech-to-text feedback inside
 * triage remark, rejection, owner-action, and device-test fields without creating a new ticket.
 */
interface InlineVoiceDictationSeam {
    val isAvailable: Boolean
    fun startDictation(
        request: InlineDictationRequest,
        onResult: (InlineDictationResult) -> Unit,
    )
}

object UnavailableInlineVoiceDictationSeam : InlineVoiceDictationSeam {
    override val isAvailable: Boolean = false

    override fun startDictation(
        request: InlineDictationRequest,
        onResult: (InlineDictationResult) -> Unit,
    ) {
        onResult(
            InlineDictationResult.Unavailable(
                // Blank: each consumer shows its own localized "unavailable" text.
                reason = "",
                permissionDenied = false,
            ),
        )
    }
}

fun appendDictatedText(existing: String, dictated: String): String {
    val cleanDictated = dictated.trim()
    if (cleanDictated.isEmpty()) return existing
    val cleanExisting = existing.trimEnd()
    return if (cleanExisting.isEmpty()) {
        cleanDictated
    } else {
        "$cleanExisting $cleanDictated"
    }
}
