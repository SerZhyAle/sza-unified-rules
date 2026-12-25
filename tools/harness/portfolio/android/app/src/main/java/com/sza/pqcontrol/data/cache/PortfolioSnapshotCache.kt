package com.sza.pqcontrol.data.cache

import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File

sealed interface SnapshotCacheReadResult {
    data object Empty : SnapshotCacheReadResult
    data class Hit(val snapshot: PortfolioSnapshot) : SnapshotCacheReadResult
    data class Corrupt(val reason: String) : SnapshotCacheReadResult
}

data class SnapshotCacheState(
    val snapshot: PortfolioSnapshot? = null,
    val lastReadError: String? = null,
)

interface PortfolioSnapshotCache {
    val state: StateFlow<SnapshotCacheState>
    suspend fun load(): SnapshotCacheReadResult
    suspend fun save(snapshot: PortfolioSnapshot)
    suspend fun clear()
}

class AtomicFilePortfolioSnapshotCache(
    private val file: File,
) : PortfolioSnapshotCache {
    private val mutex = Mutex()
    private val _state = MutableStateFlow(SnapshotCacheState())
    override val state: StateFlow<SnapshotCacheState> = _state.asStateFlow()

    override suspend fun load(): SnapshotCacheReadResult = mutex.withLock {
        if (!file.exists()) {
            _state.value = SnapshotCacheState(snapshot = null, lastReadError = null)
            return@withLock SnapshotCacheReadResult.Empty
        }
        return@withLock runCatching {
            val raw = file.readText(Charsets.UTF_8)
            val snapshot = AtomicJsonFileSupport.json.decodeFromString(PortfolioSnapshot.serializer(), raw)
            _state.value = SnapshotCacheState(snapshot = snapshot, lastReadError = null)
            SnapshotCacheReadResult.Hit(snapshot)
        }.getOrElse { error ->
            val reason = error.message ?: error::class.java.simpleName
            _state.value = SnapshotCacheState(snapshot = null, lastReadError = reason)
            SnapshotCacheReadResult.Corrupt(reason)
        }
    }

    override suspend fun save(snapshot: PortfolioSnapshot) = mutex.withLock {
        val encoded = AtomicJsonFileSupport.json.encodeToString(PortfolioSnapshot.serializer(), snapshot)
        val payload = if (encoded.endsWith("\n")) encoded else "$encoded\n"
        AtomicJsonFileSupport.writeUtf8Atomic(file, payload)
        _state.value = SnapshotCacheState(snapshot = snapshot, lastReadError = null)
    }

    override suspend fun clear() = mutex.withLock {
        if (file.exists()) {
            file.delete()
        }
        _state.value = SnapshotCacheState(snapshot = null, lastReadError = null)
    }
}
