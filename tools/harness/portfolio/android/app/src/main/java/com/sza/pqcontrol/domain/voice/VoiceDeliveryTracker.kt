package com.sza.pqcontrol.domain.voice

import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.bridge.Base64Codec
import com.sza.pqcontrol.data.queue.CaptureDeliveryResult
import com.sza.pqcontrol.data.queue.CaptureTransport
import com.sza.pqcontrol.data.queue.OfflineCaptureQueueStore
import com.sza.pqcontrol.data.queue.QueuePayloadAttachment
import com.sza.pqcontrol.domain.model.ActiveWorkerSnapshot
import com.sza.pqcontrol.domain.model.CaptureDeliveryState
import com.sza.pqcontrol.domain.model.CaptureDeliveryStatusLabels
import com.sza.pqcontrol.domain.model.InboxFileRole
import com.sza.pqcontrol.domain.model.OfflineCaptureQueueItem
import com.sza.pqcontrol.domain.text.AppText
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import java.io.File

/**
 * Validated delivery state machine:
 * Recorded -> Queued -> Sending -> Sent -> Filed as Ticket -> Running (with Failed retry loop).
 * Terminal forward states (FILED, RUNNING) never regress to earlier transport states.
 */
object VoiceDeliveryStateMachine {
    private fun rank(state: CaptureDeliveryState): Int = when (state) {
        CaptureDeliveryState.RECORDED -> 0
        CaptureDeliveryState.QUEUED -> 1
        CaptureDeliveryState.SENDING -> 2
        CaptureDeliveryState.FAILED -> 1
        CaptureDeliveryState.SENT -> 3
        CaptureDeliveryState.FILED -> 4
        CaptureDeliveryState.RUNNING -> 5
    }

    fun canTransition(from: CaptureDeliveryState, to: CaptureDeliveryState): Boolean {
        if (from == to) return true
        if (from == CaptureDeliveryState.RUNNING) return false
        if (from == CaptureDeliveryState.FILED) return to == CaptureDeliveryState.RUNNING
        if (to == CaptureDeliveryState.FAILED) return from == CaptureDeliveryState.SENDING || from == CaptureDeliveryState.QUEUED || from == CaptureDeliveryState.SENT
        if (from == CaptureDeliveryState.FAILED) return to == CaptureDeliveryState.QUEUED || to == CaptureDeliveryState.SENDING
        return rank(to) >= rank(from)
    }

    fun resolveNext(from: CaptureDeliveryState, requested: CaptureDeliveryState): CaptureDeliveryState =
        if (canTransition(from, requested)) requested else from

    val ORDERED_DISPLAY_STAGES: List<CaptureDeliveryState> = listOf(
        CaptureDeliveryState.RECORDED,
        CaptureDeliveryState.QUEUED,
        CaptureDeliveryState.SENT,
        CaptureDeliveryState.FILED,
        CaptureDeliveryState.RUNNING,
    )
}

data class MappedBridgeVoiceArgs(
    val args: Map<String, String>,
    val expectsAttachmentAck: Boolean,
)

object VoiceBridgeDeliveryMapper {
    // Base64-encoded inline audio + JSON command envelope must stay under RemoteWireFraming.MaxCommandPayloadBytes (64 KB).
    const val MAX_INLINE_AUDIO_BYTES = 45 * 1024

    /**
     * Maps a queued capture item into `"voice task"` arguments for PQShell's direct TLS bridge.
     * Returns null when an attachment is missing on disk or exceeds the inline bridge size cap,
     * forcing the caller to keep the packet safely queued for INBOX-PACKET v2 Drive fallback.
     */
    fun buildArgs(
        item: OfflineCaptureQueueItem,
        pin: Boolean = false,
        taskType: VoiceTaskType? = null,
        language: VoiceLanguage? = null,
    ): MappedBridgeVoiceArgs? {
        val text = item.manifest.text?.trim().orEmpty()
        val hasFiles = item.manifest.files.isNotEmpty()
        if (!hasFiles && text.isEmpty()) return null

        val args = linkedMapOf<String, String>()
        args["packetId"] = item.packetId
        if (text.isNotEmpty()) {
            args["text"] = text
        }
        item.manifest.project?.takeIf { it.isNotBlank() }?.let { args["project"] = it }
        if (pin) args["pin"] = "true"
        taskType?.takeIf { it != VoiceTaskType.FEATURE }?.let {
            args["taskType"] = it.wireName
            if (it.slugPrefix.isNotEmpty()) args["slugPrefix"] = it.slugPrefix
        }
        language?.bcp47Tag?.let { args["language"] = it }

        if (!hasFiles) {
            return MappedBridgeVoiceArgs(args = args, expectsAttachmentAck = false)
        }

        val voiceEntry = item.manifest.files.firstOrNull {
            it.role == InboxFileRole.VOICE || it.mimeType.lowercase().startsWith("audio/")
        } ?: return null

        if (item.manifest.files.size > 1) return null
        if (voiceEntry.size <= 0L || voiceEntry.size > MAX_INLINE_AUDIO_BYTES) return null

        val localPath = item.localPayloadPaths[voiceEntry.name] ?: return null
        val audioFile = File(localPath)
        if (!audioFile.isFile || audioFile.length() > MAX_INLINE_AUDIO_BYTES) return null

        val bytes = runCatching { audioFile.readBytes() }.getOrNull() ?: return null
        args["audioFileName"] = voiceEntry.name
        args["audioMimeType"] = voiceEntry.mimeType
        args["audioSha256"] = voiceEntry.sha256.lowercase()
        args["audioBase64"] = Base64Codec.encode(bytes)
        if (text.isEmpty()) {
            args["voiceOnly"] = "true"
        }
        return MappedBridgeVoiceArgs(args = args, expectsAttachmentAck = true)
    }
}

object VoiceBridgeTicketIdParser {
    private val tolerantJson = Json { ignoreUnknownKeys = true }
    private val ticketIdRegex = Regex("\\b(?:[a-z][a-z0-9-]*:)?[A-Z]{2,8}-\\d{4}\\b")

    fun extractTicketIds(dataJson: String?): List<String> {
        if (dataJson.isNullOrBlank()) return emptyList()
        val parsed = runCatching {
            val obj = tolerantJson.parseToJsonElement(dataJson).jsonObject
            val ids = mutableListOf<String>()
            val single = (obj["ticketId"] as? JsonPrimitive)?.contentOrNull?.trim()
            if (!single.isNullOrEmpty()) ids.add(single)
            val list = obj["tickets"] as? JsonArray
            list?.forEach { elem ->
                val v = (elem as? JsonPrimitive)?.contentOrNull?.trim()
                if (!v.isNullOrEmpty()) ids.add(v)
            }
            if (ids.isEmpty()) {
                val output = (obj["output"] as? JsonPrimitive)?.contentOrNull.orEmpty()
                ids.addAll(ticketIdRegex.findAll(output).map { it.value })
            }
            ids.distinct()
        }.getOrElse { emptyList() }
        return if (parsed.isNotEmpty()) parsed else ticketIdRegex.findAll(dataJson).map { it.value }.distinct().toList()
    }

    fun isAttachmentAcknowledged(dataJson: String?): Boolean {
        if (dataJson.isNullOrBlank()) return false
        return runCatching {
            val obj = tolerantJson.parseToJsonElement(dataJson).jsonObject
            (obj["audioAttached"] as? JsonPrimitive)?.booleanOrNull == true
        }.getOrDefault(false)
    }
}

sealed interface InboxResultOutcome {
    data class Filed(val ticketIds: List<String>) : InboxResultOutcome
    data class Running(val ticketIds: List<String>, val workerSlotId: String? = null) : InboxResultOutcome
    data class Failed(val error: String, val detail: String) : InboxResultOutcome
}

/**
 * Reads INBOX-PACKET.md section 5 done/<packetId>/result.json and failed/<packetId>/reason.json
 * without deleting recordings or assuming a fixed optional schema.
 */
object InboxDoneResultReader {
    private val tolerantJson = Json { ignoreUnknownKeys = true }

    fun readPacketOutcome(inboxRoot: File, packetId: String): InboxResultOutcome? {
        val doneFile = File(File(File(inboxRoot, "done"), packetId), "result.json")
        if (doneFile.isFile) {
            return parseDoneResultJson(runCatching { doneFile.readText(Charsets.UTF_8) }.getOrNull().orEmpty())
        }
        val failedFile = File(File(File(inboxRoot, "failed"), packetId), "reason.json")
        if (failedFile.isFile) {
            return parseFailedReasonJson(runCatching { failedFile.readText(Charsets.UTF_8) }.getOrNull().orEmpty())
        }
        return null
    }

    fun parseDoneResultJson(rawJson: String): InboxResultOutcome? {
        if (rawJson.isBlank()) return null
        return runCatching {
            val obj = tolerantJson.parseToJsonElement(rawJson).jsonObject
            val tickets = (obj["tickets"] as? JsonArray)
                ?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull?.trim()?.takeIf(String::isNotEmpty) }
                .orEmpty()
            if (tickets.isEmpty()) return@runCatching null

            val executionText = (obj["execution"] as? JsonPrimitive)?.contentOrNull.orEmpty().lowercase()
            val executionsArr = obj["executions"] as? JsonArray
            val anyRunningInArray = executionsArr?.any { elem ->
                val o = elem as? JsonObject ?: return@any false
                val st = (o["status"] ?: o["outcome"] ?: o["state"])
                    ?.let { (it as? JsonPrimitive)?.contentOrNull }
                    .orEmpty()
                    .lowercase()
                st.contains("running") || st.contains("in progress") || st.contains("in-progress")
            } == true
            val isRunning = executionText.contains("running") ||
                executionText.contains("in progress") ||
                anyRunningInArray

            if (isRunning) {
                InboxResultOutcome.Running(ticketIds = tickets)
            } else {
                InboxResultOutcome.Filed(ticketIds = tickets)
            }
        }.getOrNull()
    }

    fun parseFailedReasonJson(rawJson: String): InboxResultOutcome.Failed? {
        if (rawJson.isBlank()) return null
        return runCatching {
            val obj = tolerantJson.parseToJsonElement(rawJson).jsonObject
            val error = (obj["error"] as? JsonPrimitive)?.contentOrNull?.trim().orEmpty().ifEmpty { "PacketFailed" }
            val detail = (obj["detail"] as? JsonPrimitive)?.contentOrNull?.trim().orEmpty()
            InboxResultOutcome.Failed(error = error, detail = detail)
        }.getOrNull()
    }
}

class VoiceDeliveryReconciler(
    private val queueStore: OfflineCaptureQueueStore,
) {
    /**
     * Reconciles queued/sent/filed voice tickets against optional Drive inbox done/failed markers
     * and live active workers from PortfolioSnapshot.
     */
    suspend fun reconcile(
        driveInboxRoot: File? = null,
        activeWorkers: List<ActiveWorkerSnapshot> = emptyList(),
    ): Int {
        var updates = 0
        val items = queueStore.items.value
        for (item in items) {
            if (driveInboxRoot != null && driveInboxRoot.isDirectory &&
                item.deliveryState != CaptureDeliveryState.RUNNING
            ) {
                when (val outcome = InboxDoneResultReader.readPacketOutcome(driveInboxRoot, item.packetId)) {
                    is InboxResultOutcome.Running -> {
                        queueStore.markRunning(item.packetId, outcome.ticketIds, outcome.workerSlotId)
                        updates++
                        continue
                    }

                    is InboxResultOutcome.Filed -> {
                        if (item.deliveryState != CaptureDeliveryState.FILED || item.assignedTicketIds != outcome.ticketIds) {
                            queueStore.markFiled(item.packetId, outcome.ticketIds)
                            updates++
                        }
                    }

                    is InboxResultOutcome.Failed -> {
                        if (item.deliveryState != CaptureDeliveryState.FILED) {
                            val msg = if (outcome.detail.isNotBlank()) "${outcome.error}: ${outcome.detail}" else outcome.error
                            queueStore.markFailed(item.packetId, msg)
                            updates++
                        }
                    }

                    null -> Unit
                }
            }

            val latest = queueStore.items.value.firstOrNull { it.packetId == item.packetId } ?: continue
            if (latest.assignedTicketIds.isNotEmpty() && activeWorkers.isNotEmpty() &&
                latest.deliveryState != CaptureDeliveryState.RUNNING
            ) {
                val matchingWorker = activeWorkers.firstOrNull { worker ->
                    val qualified = "${worker.projectKey}:${worker.ticketId}"
                    latest.assignedTicketIds.any { id ->
                        id.equals(worker.ticketId, ignoreCase = true) || id.equals(qualified, ignoreCase = true)
                    }
                }
                if (matchingWorker != null) {
                    queueStore.markRunning(latest.packetId, latest.assignedTicketIds, matchingWorker.slotId)
                    updates++
                }
            }
        }
        return updates
    }
}

class VoiceTaskDeliveryCoordinator(
    private val queueStore: OfflineCaptureQueueStore,
    private val appText: AppText,
    private val directTransport: CaptureTransport? = null,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val packetIdFactory: () -> String = { "voice-${System.currentTimeMillis()}" },
    private val onEnqueueBackgroundFlush: () -> Unit = {},
) {
    /**
     * Persists Recorded -> Queued immediately so zero recordings are lost, then attempts direct TLS
     * submission when online or exports a conformant INBOX-PACKET v2 folder to Drive spool fallback
     * (payload files FIRST, manifest.json LAST).
     */
    suspend fun submit(
        clip: RecordedAudioClip,
        transcriptVerbatim: String?,
        projectKey: String?,
        senderDeviceName: String,
        isOnline: Boolean,
        driveInboxRoot: File? = null,
        pin: Boolean = false,
        taskType: VoiceTaskType = VoiceTaskType.FEATURE,
        language: VoiceLanguage = VoiceLanguage.AUTO,
    ): VoiceSubmissionOutcome {
        val packetId = sanitizePacketId(packetIdFactory())
        val attachment = QueuePayloadAttachment(
            fileName = clip.fileName,
            localPath = clip.filePath,
            mimeType = clip.mimeType,
            role = InboxFileRole.VOICE,
            sizeBytes = clip.sizeBytes,
            sha256 = clip.sha256.lowercase(),
        )
        val cleanText = transcriptVerbatim?.takeIf { it.isNotBlank() }

        // Step 1: persist durably as Recorded, then immediately promote to Queued.
        queueStore.enqueueRecordedVoice(
            packetId = packetId,
            text = cleanText,
            attachments = listOf(attachment),
            senderDeviceName = senderDeviceName,
            createdAtEpochMs = clockMs(),
            project = projectKey?.trim()?.ifEmpty { null },
            pin = pin,
            taskTypeWireName = taskType.wireName,
            languageTag = language.bcp47Tag,
        )
        queueStore.markQueued(packetId)

        var exportedToDrive = false
        val activeTransport = directTransport
        if (isOnline && activeTransport != null) {
            val claimedItem = queueStore.tryClaimForSending(packetId)
            if (claimedItem != null) {
                val delivery = runCatching {
                    activeTransport.deliver(claimedItem)
                }.getOrElse { err ->
                    CaptureDeliveryResult.Failed(err.message ?: err::class.java.simpleName)
                }
                when (delivery) {
                    is CaptureDeliveryResult.Filed -> {
                        queueStore.markFiled(packetId, delivery.ticketIds)
                        val ticketDisplay = delivery.ticketIds.joinToString(", ")
                        return VoiceSubmissionOutcome(
                            packetId = packetId,
                            state = CaptureDeliveryState.FILED,
                            assignedTicketIds = delivery.ticketIds,
                            statusLabel = CaptureDeliveryStatusLabels.labelFor(CaptureDeliveryState.FILED, appText),
                            summaryMessage = appText.get(R.string.voice_ticket_created, ticketDisplay),
                            exportedToDriveSpool = false,
                        )
                    }

                    is CaptureDeliveryResult.Running -> {
                        queueStore.markRunning(packetId, delivery.ticketIds, delivery.workerSlotId)
                        val ticketDisplay = delivery.ticketIds.joinToString(", ")
                        return VoiceSubmissionOutcome(
                            packetId = packetId,
                            state = CaptureDeliveryState.RUNNING,
                            assignedTicketIds = delivery.ticketIds,
                            statusLabel = CaptureDeliveryStatusLabels.labelFor(CaptureDeliveryState.RUNNING, appText),
                            summaryMessage = appText.get(R.string.voice_ticket_running, ticketDisplay),
                            exportedToDriveSpool = false,
                        )
                    }

                    is CaptureDeliveryResult.Sent -> {
                        queueStore.markSent(packetId)
                        return VoiceSubmissionOutcome(
                            packetId = packetId,
                            state = CaptureDeliveryState.SENT,
                            assignedTicketIds = emptyList(),
                            statusLabel = CaptureDeliveryStatusLabels.labelFor(CaptureDeliveryState.SENT, appText),
                            summaryMessage = appText.get(R.string.voice_sent_waiting_id),
                            exportedToDriveSpool = false,
                        )
                    }

                    is CaptureDeliveryResult.Failed -> {
                        queueStore.markFailed(packetId, delivery.reason)
                    }
                }
            } else {
                val existing = queueStore.items.value.firstOrNull { it.packetId == packetId }
                when (existing?.deliveryState) {
                    CaptureDeliveryState.FILED -> {
                        val ticketDisplay = existing.assignedTicketIds.joinToString(", ")
                        return VoiceSubmissionOutcome(
                            packetId = packetId,
                            state = CaptureDeliveryState.FILED,
                            assignedTicketIds = existing.assignedTicketIds,
                            statusLabel = CaptureDeliveryStatusLabels.labelFor(CaptureDeliveryState.FILED, appText),
                            summaryMessage = appText.get(R.string.voice_ticket_created, ticketDisplay),
                            exportedToDriveSpool = false,
                        )
                    }

                    CaptureDeliveryState.RUNNING -> {
                        val ticketDisplay = existing.assignedTicketIds.joinToString(", ")
                        return VoiceSubmissionOutcome(
                            packetId = packetId,
                            state = CaptureDeliveryState.RUNNING,
                            assignedTicketIds = existing.assignedTicketIds,
                            statusLabel = CaptureDeliveryStatusLabels.labelFor(CaptureDeliveryState.RUNNING, appText),
                            summaryMessage = appText.get(R.string.voice_ticket_running, ticketDisplay),
                            exportedToDriveSpool = false,
                        )
                    }

                    CaptureDeliveryState.SENT -> {
                        return VoiceSubmissionOutcome(
                            packetId = packetId,
                            state = CaptureDeliveryState.SENT,
                            assignedTicketIds = emptyList(),
                            statusLabel = CaptureDeliveryStatusLabels.labelFor(CaptureDeliveryState.SENT, appText),
                            summaryMessage = appText.get(R.string.voice_sent_waiting_id),
                            exportedToDriveSpool = false,
                        )
                    }

                    CaptureDeliveryState.SENDING -> {
                        val label = if (cleanText == null) {
                            appText.get(R.string.voice_queued_note)
                        } else {
                            appText.get(R.string.voice_queued_task)
                        }
                        return VoiceSubmissionOutcome(
                            packetId = packetId,
                            state = CaptureDeliveryState.SENDING,
                            assignedTicketIds = emptyList(),
                            statusLabel = CaptureDeliveryStatusLabels.labelFor(CaptureDeliveryState.SENDING, appText),
                            summaryMessage = label,
                            exportedToDriveSpool = false,
                        )
                    }

                    else -> Unit
                }
            }
        }

        // Offline or direct bridge did not confirm audio attachment: keep durably queued and export to Drive spool.
        if (driveInboxRoot != null) {
            val newSpool = File(driveInboxRoot, "new")
            exportedToDrive = runCatching {
                queueStore.exportPacketFolder(packetId, newSpool)
                true
            }.getOrDefault(false)
        }
        onEnqueueBackgroundFlush()

        val label = if (cleanText == null) {
            appText.get(R.string.voice_queued_note)
        } else {
            appText.get(R.string.voice_queued_task)
        }
        return VoiceSubmissionOutcome(
            packetId = packetId,
            state = CaptureDeliveryState.QUEUED,
            assignedTicketIds = emptyList(),
            statusLabel = CaptureDeliveryStatusLabels.labelFor(CaptureDeliveryState.QUEUED, appText),
            summaryMessage = label,
            exportedToDriveSpool = exportedToDrive,
        )
    }

    private fun sanitizePacketId(raw: String): String {
        val cleaned = raw.replace(Regex("[^A-Za-z0-9_-]"), "-").take(64).trim('-')
        return cleaned.ifEmpty { "voice-${clockMs()}" }
    }
}
