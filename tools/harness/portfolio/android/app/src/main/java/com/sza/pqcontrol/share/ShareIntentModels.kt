package com.sza.pqcontrol.share

/**
 * Pure models for incoming Android Share-sheet payloads (`ACTION_SEND`, `ACTION_SEND_MULTIPLE`)
 * and validated device-test screenshot drafts.
 */
object ShareIntentConstants {
    const val ACTION_SEND = "android.intent.action.SEND"
    const val ACTION_SEND_MULTIPLE = "android.intent.action.SEND_MULTIPLE"
    const val MIME_TEXT_PLAIN = "text/plain"
    const val MIME_IMAGE_ANY = "image/*"
    const val MAX_SHARED_IMAGE_BYTES = 20L * 1024L * 1024L
    const val MAX_SHARED_IMAGES = 10
}

sealed interface SharedStreamReadResult {
    data class Ok(val bytes: ByteArray) : SharedStreamReadResult {
        override fun equals(other: Any?): Boolean {
            if (this === other) return true
            if (other !is Ok) return false
            return bytes.contentEquals(other.bytes)
        }

        override fun hashCode(): Int = bytes.contentHashCode()
    }

    data class TooLarge(val limitBytes: Long) : SharedStreamReadResult

    data class Unreadable(val reason: String) : SharedStreamReadResult
}

data class SharedStreamSource(
    val sourceUri: String,
    val suggestedName: String? = null,
    val declaredMimeType: String? = null,
    val readBytes: (maxBytes: Long) -> SharedStreamReadResult,
)

data class RawShareIntentData(
    val action: String?,
    val mimeType: String?,
    val sharedText: String? = null,
    val sharedSubject: String? = null,
    val streamSources: List<SharedStreamSource> = emptyList(),
)

data class CopiedSharedImage(
    val fileName: String,
    val localFilePath: String,
    val mimeType: String,
    val sizeBytes: Long,
    val sha256: String,
)

data class IncomingSharePayload(
    val shareId: String,
    val createdAtEpochMs: Long,
    val sharedText: String? = null,
    val sharedSubject: String? = null,
    val copiedImages: List<CopiedSharedImage> = emptyList(),
    val warnings: List<String> = emptyList(),
) {
    val effectiveText: String
        get() {
            val subject = sharedSubject?.trim().orEmpty()
            val body = sharedText?.trim().orEmpty()
            return when {
                subject.isNotEmpty() && body.isNotEmpty() && !body.startsWith(subject, ignoreCase = true) ->
                    "$subject\n$body"

                body.isNotEmpty() -> body
                else -> subject
            }
        }

    val hasContent: Boolean
        get() = effectiveText.isNotEmpty() || copiedImages.isNotEmpty()
}

sealed interface ShareParseResult {
    data object Ignored : ShareParseResult

    data class Ready(
        val payload: IncomingSharePayload,
    ) : ShareParseResult

    data class Rejected(
        val reason: String,
        val warnings: List<String> = emptyList(),
    ) : ShareParseResult
}

sealed interface ScreenshotPreparationResult {
    data class Ready(
        val fileName: String,
        val bytes: ByteArray,
        val mimeType: String,
        val sha256: String,
    ) : ScreenshotPreparationResult {
        override fun equals(other: Any?): Boolean {
            if (this === other) return true
            if (other !is Ready) return false
            return fileName == other.fileName &&
                bytes.contentEquals(other.bytes) &&
                mimeType == other.mimeType &&
                sha256 == other.sha256
        }

        override fun hashCode(): Int {
            var result = fileName.hashCode()
            result = 31 * result + bytes.contentHashCode()
            result = 31 * result + mimeType.hashCode()
            result = 31 * result + sha256.hashCode()
            return result
        }
    }

    data class Rejected(val reason: String) : ScreenshotPreparationResult
}

enum class ShareChooserMode {
    CHOOSE_DESTINATION,
    NEW_TASK_COMPOSER,
    PICK_ACTIVE_TEST,
}

data class ShareChooserUiState(
    val isOpen: Boolean = false,
    val mode: ShareChooserMode = ShareChooserMode.CHOOSE_DESTINATION,
    val payload: IncomingSharePayload? = null,
    val selectedImageIndex: Int = 0,
    val taskProjectKey: String = "",
    val taskText: String = "",
    val isSubmitting: Boolean = false,
    val validationError: String? = null,
    val errorNotice: String? = null,
)
