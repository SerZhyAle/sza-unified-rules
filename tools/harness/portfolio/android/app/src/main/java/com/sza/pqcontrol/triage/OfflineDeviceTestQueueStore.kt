package com.sza.pqcontrol.triage

import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.UUID

@Serializable
enum class DeviceTestQueueState {
    QUEUED,
    SENDING,
    SENT,
    FAILED,
}

@Serializable
data class QueuedDeviceTestDecision(
    val queueId: String,
    val project: String,
    val ticketId: String,
    val decision: DeviceTestDecisionKind,
    val note: String? = null,
    val expectedUpdatedAtUtc: String? = null,
    val screenshotFileName: String? = null,
    val screenshotLocalPath: String? = null,
    val screenshotSha256: String? = null,
    val screenshotSizeBytes: Int = 0,
    val createdAtEpochMs: Long,
    val state: DeviceTestQueueState = DeviceTestQueueState.QUEUED,
    val attemptCount: Int = 0,
    val lastError: String? = null,
    val lastServerTargetStatus: String? = null,
)

@Serializable
private data class PersistedDeviceTestQueue(
    val schemaVersion: Int = 1,
    val items: List<QueuedDeviceTestDecision> = emptyList(),
)

interface OfflineDeviceTestQueueStore {
    val items: StateFlow<List<QueuedDeviceTestDecision>>
    suspend fun load(): List<QueuedDeviceTestDecision>
    suspend fun enqueue(
        project: String,
        ticketId: String,
        decision: DeviceTestDecisionKind,
        note: String? = null,
        expectedUpdatedAtUtc: String? = null,
        screenshotBytes: ByteArray? = null,
        screenshotName: String? = null,
        createdAtEpochMs: Long = System.currentTimeMillis(),
        queueId: String = "dt-${createdAtEpochMs}-${UUID.randomUUID().toString().take(8)}",
    ): QueuedDeviceTestDecision

    suspend fun pendingForFlush(): List<QueuedDeviceTestDecision>
    suspend fun readScreenshotBytes(item: QueuedDeviceTestDecision): ByteArray?
    suspend fun markQueued(queueId: String)
    suspend fun markSending(queueId: String)
    suspend fun markSent(queueId: String, targetStatus: String? = null)
    suspend fun markFailed(queueId: String, error: String)
    suspend fun remove(queueId: String)
}

/**
 * Durable offline queue for device-test Pass/Fail decisions and validated phone screenshots
 * (Section 7.2). Screenshot payloads are written privately with fsync and SHA-256 verification.
 */
class AtomicFileOfflineDeviceTestQueueStore(
    private val appText: AppText,
    private val storeFile: File,
    private val attachmentsDir: File = File(storeFile.parentFile ?: File("."), "device_test_screenshots"),
) : OfflineDeviceTestQueueStore {
    private val mutex = Mutex()
    private val _items = MutableStateFlow<List<QueuedDeviceTestDecision>>(emptyList())
    override val items: StateFlow<List<QueuedDeviceTestDecision>> = _items.asStateFlow()

    override suspend fun load(): List<QueuedDeviceTestDecision> = mutex.withLock {
        if (!storeFile.exists()) {
            _items.value = emptyList()
            return@withLock emptyList()
        }
        val decoded = runCatching {
            val raw = storeFile.readText(Charsets.UTF_8)
            AtomicJsonFileSupport.json.decodeFromString(PersistedDeviceTestQueue.serializer(), raw)
        }.getOrElse {
            PersistedDeviceTestQueue()
        }
        val ordered = decoded.items.sortedBy { it.createdAtEpochMs }
        _items.value = ordered
        ordered
    }

    override suspend fun enqueue(
        project: String,
        ticketId: String,
        decision: DeviceTestDecisionKind,
        note: String?,
        expectedUpdatedAtUtc: String?,
        screenshotBytes: ByteArray?,
        screenshotName: String?,
        createdAtEpochMs: Long,
        queueId: String,
    ): QueuedDeviceTestDecision = mutex.withLock {
        val validation = TriageDecisionPolicy.validateDeviceTest(appText,
            project = project,
            id = ticketId,
            decision = decision,
            screenshotBytes = screenshotBytes,
            screenshotName = screenshotName,
            isOnline = false,
        )
        if (validation is TriagePolicyVerdict.RefusedInvalidInput) {
            throw IllegalArgumentException(validation.reason)
        }

        val cleanProject = project.trim()
        val cleanId = ticketId.trim()
        val cleanNote = note?.trim()?.takeIf { it.isNotEmpty() }
        val cleanExpected = expectedUpdatedAtUtc?.trim()?.takeIf { it.isNotEmpty() }

        var savedName: String? = null
        var savedPath: String? = null
        var savedSha256: String? = null
        var savedSize = 0

        if (screenshotBytes != null) {
            val ext = TriageDecisionPolicy.detectSupportedImageExtension(screenshotBytes)
                ?: throw IllegalArgumentException(appText.get(R.string.tr_screenshot_invalid))
            savedName = resolveSafeScreenshotName(screenshotName, ext, createdAtEpochMs)
            savedSha256 = AtomicJsonFileSupport.sha256Hex(screenshotBytes)
            savedSize = screenshotBytes.size
            if (!attachmentsDir.exists() && !attachmentsDir.mkdirs()) {
                throw IOException(appText.get(R.string.tr_queue_dir_failed, attachmentsDir.absolutePath))
            }
            val target = File(attachmentsDir, "${queueId}_$savedName")
            val temp = File(attachmentsDir, "${target.name}.tmp")
            FileOutputStream(temp).use { stream ->
                stream.write(screenshotBytes)
                stream.flush()
                stream.fd.sync()
            }
            if (!temp.renameTo(target)) {
                if (target.exists() && !target.delete()) {
                    throw IOException(appText.get(R.string.tr_queue_replace_failed, target.absolutePath))
                }
                if (!temp.renameTo(target)) {
                    throw IOException(appText.get(R.string.tr_queue_save_failed, target.absolutePath))
                }
            }
            savedPath = target.absolutePath
        }

        val item = QueuedDeviceTestDecision(
            queueId = queueId,
            project = cleanProject,
            ticketId = cleanId,
            decision = decision,
            note = cleanNote,
            expectedUpdatedAtUtc = cleanExpected,
            screenshotFileName = savedName,
            screenshotLocalPath = savedPath,
            screenshotSha256 = savedSha256,
            screenshotSizeBytes = savedSize,
            createdAtEpochMs = createdAtEpochMs,
            state = DeviceTestQueueState.QUEUED,
            attemptCount = 0,
        )
        val updated = (_items.value.filterNot { it.queueId == queueId } + item)
            .sortedBy { it.createdAtEpochMs }
        persistLocked(updated)
        item
    }

    override suspend fun pendingForFlush(): List<QueuedDeviceTestDecision> = mutex.withLock {
        _items.value.filter {
            it.state == DeviceTestQueueState.QUEUED || it.state == DeviceTestQueueState.FAILED
        }.sortedBy { it.createdAtEpochMs }
    }

    override suspend fun readScreenshotBytes(item: QueuedDeviceTestDecision): ByteArray? = mutex.withLock {
        val path = item.screenshotLocalPath ?: return@withLock null
        val file = File(path)
        if (!file.isFile) return@withLock null
        val bytes = file.readBytes()
        val expectedSha = item.screenshotSha256?.trim().orEmpty()
        if (expectedSha.isNotEmpty()) {
            val actualSha = AtomicJsonFileSupport.sha256Hex(bytes)
            if (!actualSha.equals(expectedSha, ignoreCase = true)) {
                throw IOException(appText.get(R.string.tr_queue_checksum, item.queueId))
            }
        }
        bytes
    }

    override suspend fun markQueued(queueId: String) = updateItem(queueId) { item ->
        item.copy(state = DeviceTestQueueState.QUEUED)
    }

    override suspend fun markSending(queueId: String) = updateItem(queueId) { item ->
        item.copy(
            state = DeviceTestQueueState.SENDING,
            attemptCount = item.attemptCount + 1,
            lastError = null,
        )
    }

    override suspend fun markSent(queueId: String, targetStatus: String?) = mutex.withLock {
        var screenshotPathToDelete: String? = null
        val updated = _items.value.map { item ->
            if (item.queueId == queueId) {
                screenshotPathToDelete = item.screenshotLocalPath
                item.copy(
                    state = DeviceTestQueueState.SENT,
                    lastError = null,
                    lastServerTargetStatus = targetStatus,
                )
            } else {
                item
            }
        }
        persistLocked(updated)
        deleteScreenshotFileQuietly(screenshotPathToDelete)
    }

    override suspend fun markFailed(queueId: String, error: String) = updateItem(queueId) { item ->
        item.copy(
            state = DeviceTestQueueState.FAILED,
            lastError = error,
        )
    }

    override suspend fun remove(queueId: String) = mutex.withLock {
        val removed = _items.value.firstOrNull { it.queueId == queueId }
        val updated = _items.value.filterNot { it.queueId == queueId }
        persistLocked(updated)
        deleteScreenshotFileQuietly(removed?.screenshotLocalPath)
    }

    private suspend fun updateItem(
        queueId: String,
        transform: (QueuedDeviceTestDecision) -> QueuedDeviceTestDecision,
    ) = mutex.withLock {
        val updated = _items.value.map { item ->
            if (item.queueId == queueId) transform(item) else item
        }
        persistLocked(updated)
    }

    private fun persistLocked(items: List<QueuedDeviceTestDecision>) {
        val encoded = AtomicJsonFileSupport.json.encodeToString(
            PersistedDeviceTestQueue.serializer(),
            PersistedDeviceTestQueue(schemaVersion = 1, items = items),
        )
        val payload = if (encoded.endsWith("\n")) encoded else "$encoded\n"
        AtomicJsonFileSupport.writeUtf8Atomic(storeFile, payload)
        _items.value = items
    }

    private fun deleteScreenshotFileQuietly(path: String?) {
        if (path.isNullOrBlank()) return
        runCatching {
            val file = File(path)
            if (file.exists()) file.delete()
        }
    }

    private fun resolveSafeScreenshotName(
        requestedName: String?,
        detectedExt: String,
        createdAtEpochMs: Long,
    ): String {
        val clean = requestedName?.trim().orEmpty()
        if (clean.isEmpty() || !TriageDecisionPolicy.isSafeSingleFileName(clean)) {
            return "device-test-$createdAtEpochMs$detectedExt"
        }
        val dotIndex = clean.lastIndexOf('.')
        val ext = if (dotIndex >= 0) clean.substring(dotIndex).lowercase() else ""
        val matches = ext.equals(detectedExt, ignoreCase = true) ||
            (detectedExt == ".jpg" && ext == ".jpeg")
        if (matches) return clean
        val stem = if (dotIndex > 0) clean.substring(0, dotIndex) else clean
        return "${stem.ifBlank { "device-test" }}$detectedExt"
    }
}

sealed interface DeviceTestDeliveryResult {
    data class Delivered(val targetStatus: String = "") : DeviceTestDeliveryResult
    data class DeferredOffline(val reason: String) : DeviceTestDeliveryResult
    data class Failed(val reason: String) : DeviceTestDeliveryResult
}

fun interface DeviceTestDecisionDeliverer {
    suspend fun deliver(
        item: QueuedDeviceTestDecision,
        screenshotBytes: ByteArray?,
    ): DeviceTestDeliveryResult
}

data class DeviceTestFlushSummary(
    val attempted: Int,
    val delivered: Int,
    val deferredOffline: Int,
    val failed: Int,
)

class OfflineDeviceTestQueueFlusher(
    private val appText: AppText,
    private val store: OfflineDeviceTestQueueStore,
    private val deliverer: DeviceTestDecisionDeliverer,
) {
    suspend fun flushPending(): DeviceTestFlushSummary {
        val pending = store.pendingForFlush()
        var delivered = 0
        var deferred = 0
        var failed = 0
        var attempted = 0

        for (item in pending) {
            attempted++
            store.markSending(item.queueId)
            val screenshotBytes = runCatching { store.readScreenshotBytes(item) }
                .getOrElse { error ->
                    store.markFailed(item.queueId, error.message ?: appText.get(R.string.tr_queue_read_failed))
                    failed++
                    continue
                }

            val result = runCatching { deliverer.deliver(item, screenshotBytes) }
                .getOrElse { error ->
                    DeviceTestDeliveryResult.Failed(error.message ?: error::class.java.simpleName)
                }

            when (result) {
                is DeviceTestDeliveryResult.Delivered -> {
                    store.markSent(item.queueId, result.targetStatus.ifBlank { null })
                    delivered++
                }

                is DeviceTestDeliveryResult.DeferredOffline -> {
                    store.markQueued(item.queueId)
                    deferred++
                    break
                }

                is DeviceTestDeliveryResult.Failed -> {
                    store.markFailed(item.queueId, result.reason)
                    failed++
                }
            }
        }

        return DeviceTestFlushSummary(
            attempted = attempted,
            delivered = delivered,
            deferredOffline = deferred,
            failed = failed,
        )
    }
}
