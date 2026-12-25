package com.sza.pqcontrol.data.queue

import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.CaptureDeliveryState
import com.sza.pqcontrol.domain.model.InboxPacketFileEntry
import com.sza.pqcontrol.domain.model.InboxPacketManifest
import com.sza.pqcontrol.domain.model.InboxPacketManifestFormatter
import com.sza.pqcontrol.domain.model.InboxPacketValidator
import com.sza.pqcontrol.domain.model.OfflineCaptureQueueItem
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import java.io.File
import java.io.IOException

@Serializable
private data class PersistedCaptureQueue(
    val schemaVersion: Int = 1,
    val items: List<OfflineCaptureQueueItem> = emptyList(),
)

data class QueuePayloadAttachment(
    val fileName: String,
    val localPath: String,
    val mimeType: String,
    val role: String,
    val sizeBytes: Long,
    val sha256: String,
)

sealed interface CaptureDeliveryResult {
    data class Sent(val remoteRef: String? = null) : CaptureDeliveryResult
    data class Filed(val ticketIds: List<String>) : CaptureDeliveryResult
    data class Running(val ticketIds: List<String>, val workerSlotId: String? = null) : CaptureDeliveryResult
    data class Failed(val reason: String) : CaptureDeliveryResult
}

fun interface CaptureTransport {
    suspend fun deliver(item: OfflineCaptureQueueItem): CaptureDeliveryResult
}

interface OfflineCaptureQueueStore {
    val items: StateFlow<List<OfflineCaptureQueueItem>>
    suspend fun load(): List<OfflineCaptureQueueItem>
    suspend fun enqueueText(
        packetId: String,
        text: String,
        senderDeviceName: String,
        createdAtEpochMs: Long,
        project: String? = null,
        senderDeviceId: String? = null,
        targetDeviceName: String? = null,
    ): OfflineCaptureQueueItem

    suspend fun enqueueWithFiles(
        packetId: String,
        text: String?,
        attachments: List<QueuePayloadAttachment>,
        senderDeviceName: String,
        createdAtEpochMs: Long,
        project: String? = null,
        projects: List<String>? = null,
        senderDeviceId: String? = null,
        targetDeviceName: String? = null,
    ): OfflineCaptureQueueItem

    suspend fun enqueueRecordedVoice(
        packetId: String,
        text: String?,
        attachments: List<QueuePayloadAttachment>,
        senderDeviceName: String,
        createdAtEpochMs: Long,
        project: String? = null,
        projects: List<String>? = null,
        senderDeviceId: String? = null,
        targetDeviceName: String? = null,
        pin: Boolean = false,
        taskTypeWireName: String? = null,
        languageTag: String? = null,
    ): OfflineCaptureQueueItem

    suspend fun pendingForFlush(): List<OfflineCaptureQueueItem>
    suspend fun markQueued(packetId: String)
    suspend fun markSending(packetId: String)
    suspend fun markSent(packetId: String)
    suspend fun markFiled(packetId: String, ticketIds: List<String>)
    suspend fun markRunning(packetId: String, ticketIds: List<String>, workerSlotId: String? = null)
    suspend fun markFailed(packetId: String, error: String)
    suspend fun remove(packetId: String)

    /**
     * Materializes a packet folder under newSpoolDir writing payload files FIRST and manifest.json LAST
     * (the commit-marker invariant of DEVICE-EXCHANGE item CN).
     */
    suspend fun exportPacketFolder(packetId: String, newSpoolDir: File): File
}

class AtomicFileOfflineCaptureQueueStore(
    private val storeFile: File,
) : OfflineCaptureQueueStore {
    private val mutex = Mutex()
    private val _items = MutableStateFlow<List<OfflineCaptureQueueItem>>(emptyList())
    override val items: StateFlow<List<OfflineCaptureQueueItem>> = _items.asStateFlow()

    override suspend fun load(): List<OfflineCaptureQueueItem> = mutex.withLock {
        if (!storeFile.exists()) {
            _items.value = emptyList()
            return@withLock emptyList()
        }
        val decoded = runCatching {
            val raw = storeFile.readText(Charsets.UTF_8)
            AtomicJsonFileSupport.json.decodeFromString(PersistedCaptureQueue.serializer(), raw)
        }.getOrElse {
            PersistedCaptureQueue()
        }
        val ordered = decoded.items.sortedBy { it.manifest.createdAtEpochMs }
        _items.value = ordered
        ordered
    }

    override suspend fun enqueueText(
        packetId: String,
        text: String,
        senderDeviceName: String,
        createdAtEpochMs: Long,
        project: String?,
        senderDeviceId: String?,
        targetDeviceName: String?,
    ): OfflineCaptureQueueItem {
        return enqueueWithFiles(
            packetId = packetId,
            text = text,
            attachments = emptyList(),
            senderDeviceName = senderDeviceName,
            createdAtEpochMs = createdAtEpochMs,
            project = project,
            projects = null,
            senderDeviceId = senderDeviceId,
            targetDeviceName = targetDeviceName,
        )
    }

    override suspend fun enqueueWithFiles(
        packetId: String,
        text: String?,
        attachments: List<QueuePayloadAttachment>,
        senderDeviceName: String,
        createdAtEpochMs: Long,
        project: String?,
        projects: List<String>?,
        senderDeviceId: String?,
        targetDeviceName: String?,
    ): OfflineCaptureQueueItem = enqueueInternal(
        packetId = packetId,
        text = text,
        attachments = attachments,
        senderDeviceName = senderDeviceName,
        createdAtEpochMs = createdAtEpochMs,
        project = project,
        projects = projects,
        senderDeviceId = senderDeviceId,
        targetDeviceName = targetDeviceName,
        initialState = CaptureDeliveryState.QUEUED,
    )

    override suspend fun enqueueRecordedVoice(
        packetId: String,
        text: String?,
        attachments: List<QueuePayloadAttachment>,
        senderDeviceName: String,
        createdAtEpochMs: Long,
        project: String?,
        projects: List<String>?,
        senderDeviceId: String?,
        targetDeviceName: String?,
        pin: Boolean,
        taskTypeWireName: String?,
        languageTag: String?,
    ): OfflineCaptureQueueItem = enqueueInternal(
        packetId = packetId,
        text = text,
        attachments = attachments,
        senderDeviceName = senderDeviceName,
        createdAtEpochMs = createdAtEpochMs,
        project = project,
        projects = projects,
        senderDeviceId = senderDeviceId,
        targetDeviceName = targetDeviceName,
        initialState = CaptureDeliveryState.RECORDED,
        pin = pin,
        taskTypeWireName = taskTypeWireName,
        languageTag = languageTag,
    )

    private suspend fun enqueueInternal(
        packetId: String,
        text: String?,
        attachments: List<QueuePayloadAttachment>,
        senderDeviceName: String,
        createdAtEpochMs: Long,
        project: String?,
        projects: List<String>?,
        senderDeviceId: String?,
        targetDeviceName: String?,
        initialState: CaptureDeliveryState,
        pin: Boolean = false,
        taskTypeWireName: String? = null,
        languageTag: String? = null,
    ): OfflineCaptureQueueItem = mutex.withLock {
        val entries = attachments.map { att ->
            InboxPacketFileEntry(
                name = att.fileName,
                size = att.sizeBytes,
                sha256 = att.sha256.lowercase(),
                mimeType = att.mimeType,
                role = att.role,
            )
        }
        val manifest = InboxPacketManifest(
            schemaVersion = InboxPacketManifest.SCHEMA_VERSION,
            payloadKind = InboxPacketManifest.PAYLOAD_KIND_TICKET,
            packetId = packetId,
            createdAtEpochMs = createdAtEpochMs,
            senderDeviceName = senderDeviceName,
            senderDeviceId = senderDeviceId,
            targetDeviceName = targetDeviceName,
            status = InboxPacketManifest.STATUS_PENDING,
            fileNames = entries.map { it.name },
            totalSizeBytes = entries.fold(0L) { acc, entry -> acc + entry.size },
            ttlSeconds = InboxPacketManifest.DEFAULT_TTL_SECONDS,
            files = entries,
            project = project,
            projects = projects,
            text = text,
        )
        val errors = InboxPacketValidator.validate(manifest)
        if (errors.isNotEmpty()) {
            throw IllegalArgumentException("Invalid inbox packet: ${errors.joinToString(", ")}")
        }
        val item = OfflineCaptureQueueItem(
            packetId = packetId,
            manifest = manifest,
            deliveryState = initialState,
            localPayloadPaths = attachments.associate { it.fileName to it.localPath },
            attemptCount = 0,
            pin = pin,
            taskTypeWireName = taskTypeWireName,
            languageTag = languageTag,
        )
        val updated = (_items.value.filterNot { it.packetId == packetId } + item)
            .sortedBy { it.manifest.createdAtEpochMs }
        persistLocked(updated)
        item
    }

    override suspend fun pendingForFlush(): List<OfflineCaptureQueueItem> = mutex.withLock {
        _items.value.filter {
            it.deliveryState == CaptureDeliveryState.QUEUED || it.deliveryState == CaptureDeliveryState.FAILED
        }.sortedBy { it.manifest.createdAtEpochMs }
    }

    override suspend fun markQueued(packetId: String) = updateItem(packetId) { item ->
        if (item.deliveryState == CaptureDeliveryState.FILED || item.deliveryState == CaptureDeliveryState.RUNNING) {
            item
        } else {
            item.copy(
                deliveryState = CaptureDeliveryState.QUEUED,
                lastError = null,
            )
        }
    }

    override suspend fun markSending(packetId: String) = updateItem(packetId) { item ->
        item.copy(
            deliveryState = CaptureDeliveryState.SENDING,
            attemptCount = item.attemptCount + 1,
            lastError = null,
        )
    }

    override suspend fun markSent(packetId: String) = updateItem(packetId) { item ->
        if (item.deliveryState == CaptureDeliveryState.FILED || item.deliveryState == CaptureDeliveryState.RUNNING) {
            item
        } else {
            item.copy(
                deliveryState = CaptureDeliveryState.SENT,
                lastError = null,
            )
        }
    }

    override suspend fun markFiled(packetId: String, ticketIds: List<String>) = updateItem(packetId) { item ->
        if (item.deliveryState == CaptureDeliveryState.RUNNING) {
            item.copy(
                assignedTicketIds = ticketIds.ifEmpty { item.assignedTicketIds },
                lastError = null,
            )
        } else {
            item.copy(
                deliveryState = CaptureDeliveryState.FILED,
                assignedTicketIds = ticketIds,
                lastError = null,
            )
        }
    }

    override suspend fun markRunning(
        packetId: String,
        ticketIds: List<String>,
        workerSlotId: String?,
    ) = updateItem(packetId) { item ->
        item.copy(
            deliveryState = CaptureDeliveryState.RUNNING,
            assignedTicketIds = ticketIds.ifEmpty { item.assignedTicketIds },
            runningWorkerSlotId = workerSlotId ?: item.runningWorkerSlotId,
            lastError = null,
        )
    }

    override suspend fun markFailed(packetId: String, error: String) = updateItem(packetId) { item ->
        item.copy(
            deliveryState = CaptureDeliveryState.FAILED,
            lastError = error,
        )
    }

    override suspend fun remove(packetId: String) = mutex.withLock {
        val updated = _items.value.filterNot { it.packetId == packetId }
        persistLocked(updated)
    }

    override suspend fun exportPacketFolder(packetId: String, newSpoolDir: File): File = mutex.withLock {
        val item = _items.value.firstOrNull { it.packetId == packetId }
            ?: throw IllegalArgumentException("Packet not found in queue: $packetId")
        val errors = InboxPacketValidator.validate(item.manifest)
        if (errors.isNotEmpty()) {
            throw IllegalStateException("Cannot export invalid packet '$packetId': ${errors.joinToString(", ")}")
        }
        val packetDir = File(newSpoolDir, item.packetId)
        if (!packetDir.exists() && !packetDir.mkdirs()) {
            throw IOException("Failed to create packet directory: ${packetDir.absolutePath}")
        }
        // Payload files are written first; manifest.json is the commit marker written last.
        for (entry in item.manifest.files) {
            val sourcePath = item.localPayloadPaths[entry.name]
                ?: throw IOException("Missing local payload path for '${entry.name}'")
            val sourceFile = File(sourcePath)
            if (!sourceFile.isFile) {
                throw IOException("Local payload file missing: ${sourceFile.absolutePath}")
            }
            val bytes = sourceFile.readBytes()
            val target = File(packetDir, entry.name)
            target.writeBytes(bytes)
        }
        val manifestText = InboxPacketManifestFormatter.format(item.manifest)
        AtomicJsonFileSupport.writeUtf8Atomic(File(packetDir, "manifest.json"), manifestText)
        packetDir
    }

    private suspend fun updateItem(
        packetId: String,
        transform: (OfflineCaptureQueueItem) -> OfflineCaptureQueueItem,
    ) = mutex.withLock {
        val updated = _items.value.map { item ->
            if (item.packetId == packetId) transform(item) else item
        }
        persistLocked(updated)
    }

    private fun persistLocked(items: List<OfflineCaptureQueueItem>) {
        val payload = AtomicJsonFileSupport.json.encodeToString(
            PersistedCaptureQueue.serializer(),
            PersistedCaptureQueue(schemaVersion = 1, items = items),
        )
        val normalized = if (payload.endsWith("\n")) payload else "$payload\n"
        AtomicJsonFileSupport.writeUtf8Atomic(storeFile, normalized)
        _items.value = items
    }
}

class OfflineQueueFlusher(
    private val store: OfflineCaptureQueueStore,
    private val transport: CaptureTransport,
) {
    data class FlushSummary(
        val attempted: Int,
        val succeeded: Int,
        val failed: Int,
    )

    suspend fun flushPending(): FlushSummary {
        val pending = store.pendingForFlush()
        var succeeded = 0
        var failed = 0
        for (item in pending) {
            store.markSending(item.packetId)
            val result = runCatching { transport.deliver(item) }
                .getOrElse { error ->
                    CaptureDeliveryResult.Failed(error.message ?: error::class.java.simpleName)
                }
            when (result) {
                is CaptureDeliveryResult.Sent -> {
                    store.markSent(item.packetId)
                    succeeded++
                }

                is CaptureDeliveryResult.Filed -> {
                    store.markFiled(item.packetId, result.ticketIds)
                    succeeded++
                }

                is CaptureDeliveryResult.Running -> {
                    store.markRunning(item.packetId, result.ticketIds, result.workerSlotId)
                    succeeded++
                }

                is CaptureDeliveryResult.Failed -> {
                    store.markFailed(item.packetId, result.reason)
                    failed++
                }
            }
        }
        return FlushSummary(
            attempted = pending.size,
            succeeded = succeeded,
            failed = failed,
        )
    }
}
