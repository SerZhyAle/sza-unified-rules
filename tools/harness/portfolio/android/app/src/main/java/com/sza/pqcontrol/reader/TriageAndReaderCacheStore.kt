package com.sza.pqcontrol.reader

import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.triage.TriageDeckSnapshot
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import java.io.File

@Serializable
data class TriageAndReaderCacheSnapshot(
    val schemaVersion: Int = 1,
    val triageDeck: TriageDeckSnapshot? = null,
    val specs: Map<String, TicketReaderDocument> = emptyMap(),
    val reports: Map<String, MobileReportDocument> = emptyMap(),
)

sealed interface TriageCacheReadResult {
    data object Empty : TriageCacheReadResult
    data class Hit(val snapshot: TriageAndReaderCacheSnapshot) : TriageCacheReadResult
    data class Corrupt(val reason: String) : TriageCacheReadResult
}

data class TriageCacheState(
    val cache: TriageAndReaderCacheSnapshot = TriageAndReaderCacheSnapshot(),
    val lastReadError: String? = null,
)

interface TriageAndReaderCacheStore {
    val state: StateFlow<TriageCacheState>
    suspend fun load(): TriageCacheReadResult
    suspend fun saveTriageDeck(deck: TriageDeckSnapshot)
    suspend fun getTriageDeck(): TriageDeckSnapshot?
    suspend fun saveSpec(document: TicketReaderDocument)
    suspend fun getSpec(project: String, id: String): TicketReaderDocument?
    suspend fun saveReport(report: MobileReportDocument)
    suspend fun getReport(kind: MobileReportKind): MobileReportDocument?
    suspend fun clear()
}

/**
 * Atomic offline read cache for the last synced triage deck, opened ticket specifications,
 * and structured reports. Uses writeUtf8Atomic (temp file + fsync + rename) with java.io.File
 * so minSdk 24 stays NewApi-clean.
 */
class AtomicFileTriageAndReaderCacheStore(
    private val file: File,
    private val maxCachedSpecs: Int = DEFAULT_MAX_CACHED_SPECS,
) : TriageAndReaderCacheStore {
    init {
        require(maxCachedSpecs >= 1) { "maxCachedSpecs must be >= 1" }
    }

    private val mutex = Mutex()
    private val _state = MutableStateFlow(TriageCacheState())
    override val state: StateFlow<TriageCacheState> = _state.asStateFlow()

    override suspend fun load(): TriageCacheReadResult = mutex.withLock {
        if (!file.exists()) {
            _state.value = TriageCacheState()
            return@withLock TriageCacheReadResult.Empty
        }
        return@withLock runCatching {
            val raw = file.readText(Charsets.UTF_8)
            val decoded = AtomicJsonFileSupport.json.decodeFromString(
                TriageAndReaderCacheSnapshot.serializer(),
                raw,
            )
            _state.value = TriageCacheState(cache = decoded, lastReadError = null)
            TriageCacheReadResult.Hit(decoded)
        }.getOrElse { error ->
            val reason = error.message ?: error::class.java.simpleName
            _state.value = TriageCacheState(
                cache = TriageAndReaderCacheSnapshot(),
                lastReadError = reason,
            )
            TriageCacheReadResult.Corrupt(reason)
        }
    }

    override suspend fun saveTriageDeck(deck: TriageDeckSnapshot) = mutex.withLock {
        val next = _state.value.cache.copy(triageDeck = deck)
        persistLocked(next)
    }

    override suspend fun getTriageDeck(): TriageDeckSnapshot? = mutex.withLock {
        _state.value.cache.triageDeck
    }

    override suspend fun saveSpec(document: TicketReaderDocument) = mutex.withLock {
        val key = specKey(document.project, document.id)
        val mutable = _state.value.cache.specs.toMutableMap()
        mutable[key] = document
        if (mutable.size > maxCachedSpecs) {
            val keysToEvict = mutable.entries
                .sortedWith(
                    compareBy<Map.Entry<String, TicketReaderDocument>> { it.value.syncedAtEpochMs }
                        .thenBy { it.key },
                )
                .take(mutable.size - maxCachedSpecs)
                .map { it.key }
            for (evictKey in keysToEvict) {
                mutable.remove(evictKey)
            }
        }
        val next = _state.value.cache.copy(specs = mutable)
        persistLocked(next)
    }

    override suspend fun getSpec(project: String, id: String): TicketReaderDocument? = mutex.withLock {
        _state.value.cache.specs[specKey(project, id)]
    }

    override suspend fun saveReport(report: MobileReportDocument) = mutex.withLock {
        val mutable = _state.value.cache.reports.toMutableMap()
        mutable[report.kind.wireName] = report
        val next = _state.value.cache.copy(reports = mutable)
        persistLocked(next)
    }

    override suspend fun getReport(kind: MobileReportKind): MobileReportDocument? = mutex.withLock {
        _state.value.cache.reports[kind.wireName]
    }

    override suspend fun clear() = mutex.withLock {
        if (file.exists()) {
            file.delete()
        }
        _state.value = TriageCacheState()
    }

    private fun persistLocked(snapshot: TriageAndReaderCacheSnapshot) {
        val encoded = AtomicJsonFileSupport.json.encodeToString(
            TriageAndReaderCacheSnapshot.serializer(),
            snapshot,
        )
        val payload = if (encoded.endsWith("\n")) encoded else "$encoded\n"
        AtomicJsonFileSupport.writeUtf8Atomic(file, payload)
        _state.value = TriageCacheState(cache = snapshot, lastReadError = null)
    }

    companion object {
        const val DEFAULT_MAX_CACHED_SPECS = 40

        fun specKey(project: String, id: String): String =
            "${project.trim().lowercase()}:${id.trim().uppercase()}"
    }
}
