package com.sza.pqcontrol.domain.notifications

import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import kotlinx.serialization.Serializable
import java.io.File

interface AlertDeduplicationStore {
    fun load()
    fun shouldDispatch(dedupKey: String, nowEpochMs: Long): Boolean
    fun recordDispatched(dedupKey: String, nowEpochMs: Long)
    fun clear()
    fun entryCount(): Int

    companion object {
        const val DEFAULT_COOLDOWN_MS: Long = 6L * 60L * 60L * 1000L
        const val DEFAULT_MAX_ENTRIES: Int = 500
    }
}

@Serializable
private data class DedupStorePayload(
    val schemaVersion: Int = 1,
    val entries: Map<String, Long> = emptyMap(),
)

open class InMemoryAlertDeduplicationStore(
    private val cooldownMs: Long = AlertDeduplicationStore.DEFAULT_COOLDOWN_MS,
    private val maxEntries: Int = AlertDeduplicationStore.DEFAULT_MAX_ENTRIES,
) : AlertDeduplicationStore {
    private val lock = Any()
    protected val entries: LinkedHashMap<String, Long> = LinkedHashMap()

    init {
        require(cooldownMs > 0L) { "cooldownMs must be positive." }
        require(maxEntries > 0) { "maxEntries must be positive." }
    }

    override fun load() {
        // In-memory store has no backing file.
    }

    override fun shouldDispatch(dedupKey: String, nowEpochMs: Long): Boolean {
        val cleanKey = dedupKey.trim()
        if (cleanKey.isEmpty()) return false
        synchronized(lock) {
            pruneLocked(nowEpochMs)
            val lastDispatched = entries[cleanKey] ?: return true
            return (nowEpochMs - lastDispatched) >= cooldownMs
        }
    }

    override fun recordDispatched(dedupKey: String, nowEpochMs: Long) {
        val cleanKey = dedupKey.trim()
        if (cleanKey.isEmpty()) return
        synchronized(lock) {
            entries.remove(cleanKey)
            entries[cleanKey] = nowEpochMs
            pruneLocked(nowEpochMs)
            persistLocked()
        }
    }

    override fun clear() {
        synchronized(lock) {
            entries.clear()
            persistLocked()
        }
    }

    override fun entryCount(): Int = synchronized(lock) { entries.size }

    protected open fun persistLocked() {
        // No-op in memory.
    }

    protected fun replaceEntriesLocked(newEntries: Map<String, Long>) {
        entries.clear()
        newEntries.entries
            .sortedBy { it.value }
            .forEach { (key, timestamp) ->
                if (key.isNotBlank()) {
                    entries[key] = timestamp
                }
            }
        while (entries.size > maxEntries) {
            val oldestKey = entries.entries.firstOrNull()?.key ?: break
            entries.remove(oldestKey)
        }
    }

    private fun pruneLocked(nowEpochMs: Long) {
        val iterator = entries.entries.iterator()
        while (iterator.hasNext()) {
            val entry = iterator.next()
            if ((nowEpochMs - entry.value) >= cooldownMs) {
                iterator.remove()
            }
        }
        while (entries.size > maxEntries) {
            val oldest = entries.entries
                .minByOrNull { it.value }
                ?.key
                ?: break
            entries.remove(oldest)
        }
    }
}

/**
 * Atomic JSON-backed deduplication store using java.io.File (API 24 compatible).
 * Recovers cleanly from missing or corrupt files without crashing background workers.
 */
class AtomicFileAlertDeduplicationStore(
    private val file: File,
    cooldownMs: Long = AlertDeduplicationStore.DEFAULT_COOLDOWN_MS,
    maxEntries: Int = AlertDeduplicationStore.DEFAULT_MAX_ENTRIES,
) : InMemoryAlertDeduplicationStore(cooldownMs = cooldownMs, maxEntries = maxEntries) {
    private val ioLock = Any()

    override fun load() {
        synchronized(ioLock) {
            if (!file.exists()) {
                replaceEntriesLocked(emptyMap())
                return
            }
            val parsed = runCatching {
                val raw = file.readText(Charsets.UTF_8)
                AtomicJsonFileSupport.json.decodeFromString(DedupStorePayload.serializer(), raw)
            }.getOrNull()
            replaceEntriesLocked(parsed?.entries.orEmpty())
        }
    }

    override fun persistLocked() {
        val payload = DedupStorePayload(
            schemaVersion = 1,
            entries = entries.toMap(),
        )
        val encoded = AtomicJsonFileSupport.json.encodeToString(DedupStorePayload.serializer(), payload)
        runCatching {
            AtomicJsonFileSupport.writeUtf8Atomic(file, encoded)
        }
    }
}
