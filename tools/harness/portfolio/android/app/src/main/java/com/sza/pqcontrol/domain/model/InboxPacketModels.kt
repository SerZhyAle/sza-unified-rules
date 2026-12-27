package com.sza.pqcontrol.domain.model

import androidx.annotation.StringRes
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.json.Json

object InboxFileRole {
    const val TEXT = "text"
    const val VOICE = "voice"
    const val SCREENSHOT = "screenshot"
    const val LOG = "log"
    const val OTHER = "other"

    val ALL: Set<String> = setOf(TEXT, VOICE, SCREENSHOT, LOG, OTHER)
}

@Serializable
enum class CaptureDeliveryState {
    RECORDED,
    QUEUED,
    SENDING,
    SENT,
    FILED,
    RUNNING,
    FAILED,
}

object CaptureDeliveryStatusLabels {
    @StringRes
    fun labelRes(state: CaptureDeliveryState): Int = when (state) {
        CaptureDeliveryState.RECORDED -> R.string.capture_status_recorded
        CaptureDeliveryState.QUEUED -> R.string.capture_status_queued
        CaptureDeliveryState.SENDING -> R.string.capture_status_sending
        CaptureDeliveryState.SENT -> R.string.capture_status_sent
        CaptureDeliveryState.FILED -> R.string.capture_status_filed
        CaptureDeliveryState.RUNNING -> R.string.capture_status_running
        CaptureDeliveryState.FAILED -> R.string.capture_status_failed
    }

    fun labelFor(state: CaptureDeliveryState, appText: AppText): String =
        appText.get(labelRes(state))
}

@Serializable
data class InboxPacketAuth(
    val algorithm: String,
    val value: String,
)

@Serializable
data class InboxPacketFileEntry(
    val name: String,
    val size: Long,
    val sha256: String,
    val mimeType: String,
    val role: String? = null,
)

/**
 * Conforms to DEVICE-EXCHANGE section 24 / INBOX-PACKET schemaVersion 2 (payloadKind "TICKET").
 * Unknown members are tolerated by readers; writers emit payload files first and manifest.json last.
 */
@Serializable
data class InboxPacketManifest(
    val schemaVersion: Int = SCHEMA_VERSION,
    val payloadKind: String = PAYLOAD_KIND_TICKET,
    val packetId: String,
    val createdAtEpochMs: Long,
    val senderDeviceName: String,
    val senderDeviceId: String? = null,
    val targetDeviceName: String? = null,
    val status: String = STATUS_PENDING,
    val fileNames: List<String> = emptyList(),
    val totalSizeBytes: Long = 0L,
    val ttlSeconds: Int = DEFAULT_TTL_SECONDS,
    val files: List<InboxPacketFileEntry> = emptyList(),
    val project: String? = null,
    val projects: List<String>? = null,
    val text: String? = null,
    val auth: InboxPacketAuth? = null,
) {
    companion object {
        const val SCHEMA_VERSION = 2
        const val PAYLOAD_KIND_TICKET = "TICKET"
        const val STATUS_PENDING = "PENDING"
        const val STATUS_CLAIMED = "CLAIMED"
        const val STATUS_EXPIRED = "EXPIRED"
        const val DEFAULT_TTL_SECONDS = 604800
        const val MAX_PACKET_BYTES = 209_715_200L
        const val MAX_FILES = 50
    }
}

@Serializable
data class OfflineCaptureQueueItem(
    val packetId: String,
    val manifest: InboxPacketManifest,
    val deliveryState: CaptureDeliveryState = CaptureDeliveryState.QUEUED,
    val localPayloadPaths: Map<String, String> = emptyMap(),
    val attemptCount: Int = 0,
    val lastError: String? = null,
    val assignedTicketIds: List<String> = emptyList(),
    val runningWorkerSlotId: String? = null,
    // Direct-TLS voice hints persisted beside the manifest; never serialized into manifest.json.
    val pin: Boolean = false,
    val taskTypeWireName: String? = null,
    val languageTag: String? = null,
)

object InboxPacketValidator {
    private val packetIdRegex = Regex("^[A-Za-z0-9_-]{1,64}$")
    private val projectKeyRegex = Regex("^[a-z][a-z0-9-]*$")
    private val sha256Regex = Regex("^[0-9a-f]{64}$")
    private val validStatuses = setOf(
        InboxPacketManifest.STATUS_PENDING,
        InboxPacketManifest.STATUS_CLAIMED,
        InboxPacketManifest.STATUS_EXPIRED,
    )
    private val unsafeChars = setOf('/', '\\', '<', '>', ':', '"', '|', '?', '*')

    fun validate(manifest: InboxPacketManifest): List<String> {
        val errors = mutableListOf<String>()

        if (manifest.schemaVersion != InboxPacketManifest.SCHEMA_VERSION) {
            errors.add("SchemaVersionUnsupported")
        }
        if (manifest.payloadKind != InboxPacketManifest.PAYLOAD_KIND_TICKET) {
            errors.add("PayloadKindNotTicket")
        }
        if (!packetIdRegex.matches(manifest.packetId)) {
            errors.add("PacketIdInvalid")
        }
        if (manifest.createdAtEpochMs <= 0L) {
            errors.add("CreatedAtInvalid")
        }
        if (manifest.senderDeviceName.isBlank()) {
            errors.add("SenderDeviceNameInvalid")
        }
        if (manifest.status !in validStatuses) {
            errors.add("StatusInvalid")
        }
        if (manifest.ttlSeconds <= 0) {
            errors.add("TtlInvalid")
        }

        if (manifest.files.size > InboxPacketManifest.MAX_FILES) {
            errors.add("TooManyFiles")
        }

        val computedTotal = manifest.files.fold(0L) { acc, entry -> acc + entry.size }
        if (computedTotal > InboxPacketManifest.MAX_PACKET_BYTES ||
            manifest.totalSizeBytes > InboxPacketManifest.MAX_PACKET_BYTES
        ) {
            errors.add("PacketTooLarge")
        }

        val expectedNames = manifest.files.map { it.name }
        if (manifest.fileNames != expectedNames) {
            errors.add("FileNamesMismatch")
        }
        if (manifest.totalSizeBytes != computedTotal) {
            errors.add("TotalSizeMismatch")
        }

        for (entry in manifest.files) {
            if (!isSafeFileName(entry.name)) {
                errors.add("FileNameUnsafe")
            }
            if (entry.size < 0L || !sha256Regex.matches(entry.sha256) || entry.mimeType.isBlank()) {
                errors.add("FileEntryInvalid")
            }
            if (entry.role != null && entry.role !in InboxFileRole.ALL) {
                errors.add("RoleInvalid")
            }
        }

        if (manifest.project != null && !projectKeyRegex.matches(manifest.project)) {
            errors.add("ProjectKeyInvalid")
        }
        if (manifest.projects != null && manifest.projects.any { !projectKeyRegex.matches(it) }) {
            errors.add("ProjectKeyInvalid")
        }

        val hasInlineText = manifest.text != null
        if (hasInlineText && manifest.text.isNullOrBlank()) {
            errors.add("TextInvalid")
        }
        val hasTextFile = manifest.files.any { it.role == InboxFileRole.TEXT }
        val hasVoiceFile = manifest.files.any {
            it.role == InboxFileRole.VOICE || it.mimeType.lowercase().startsWith("audio/")
        }
        if (!hasInlineText && !hasTextFile && !hasVoiceFile) {
            errors.add("TextInvalid")
        }

        return errors.distinct()
    }

    fun isSafeFileName(name: String): Boolean {
        if (name.isEmpty() || name == "." || name == ".." || name.equals("manifest.json", ignoreCase = true)) {
            return false
        }
        return name.none { ch -> ch in unsafeChars || ch.code < 0x20 }
    }
}

/**
 * Formats manifest.json with 2-space indent, LF line endings, and a trailing newline (INBOX-PACKET section 2.1).
 */
object InboxPacketManifestFormatter {
    @OptIn(ExperimentalSerializationApi::class)
    private val formatterJson = Json {
        prettyPrint = true
        prettyPrintIndent = "  "
    }

    fun format(manifest: InboxPacketManifest): String {
        val obj: JsonObject = buildJsonObject {
            put("schemaVersion", JsonPrimitive(manifest.schemaVersion))
            put("payloadKind", JsonPrimitive(manifest.payloadKind))
            put("packetId", JsonPrimitive(manifest.packetId))
            put("createdAtEpochMs", JsonPrimitive(manifest.createdAtEpochMs))
            put("senderDeviceName", JsonPrimitive(manifest.senderDeviceName))
            manifest.senderDeviceId?.let { put("senderDeviceId", JsonPrimitive(it)) }
            manifest.targetDeviceName?.let { put("targetDeviceName", JsonPrimitive(it)) }
            put("status", JsonPrimitive(manifest.status))
            put("fileNames", buildJsonArray { manifest.fileNames.forEach { add(JsonPrimitive(it)) } })
            put("totalSizeBytes", JsonPrimitive(manifest.totalSizeBytes))
            put("ttlSeconds", JsonPrimitive(manifest.ttlSeconds))
            put(
                "files",
                JsonArray(
                    manifest.files.map { entry ->
                        buildJsonObject {
                            put("name", JsonPrimitive(entry.name))
                            put("size", JsonPrimitive(entry.size))
                            put("sha256", JsonPrimitive(entry.sha256))
                            put("mimeType", JsonPrimitive(entry.mimeType))
                            entry.role?.let { put("role", JsonPrimitive(it)) }
                        }
                    },
                ),
            )
            if (manifest.project != null) {
                put("project", JsonPrimitive(manifest.project))
            } else if (manifest.projects == null) {
                put("project", JsonNull)
            }
            manifest.projects?.let { list ->
                put("projects", buildJsonArray { list.forEach { add(JsonPrimitive(it)) } })
            }
            manifest.text?.let { put("text", JsonPrimitive(it)) }
            manifest.auth?.let { auth ->
                put(
                    "auth",
                    buildJsonObject {
                        put("algorithm", JsonPrimitive(auth.algorithm))
                        put("value", JsonPrimitive(auth.value))
                    },
                )
            }
        }
        val normalized = formatterJson.encodeToString(JsonObject.serializer(), obj)
            .replace("\r\n", "\n")
            .replace("\r", "\n")
        return if (normalized.endsWith("\n")) normalized else "$normalized\n"
    }
}
