package com.sza.pqcontrol.data.sessions

import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.domain.sessions.AttachedSessionState
import com.sza.pqcontrol.domain.sessions.DEFAULT_MAX_CHAT_ITEMS
import com.sza.pqcontrol.domain.sessions.DEFAULT_MAX_TERMINAL_LINES
import com.sza.pqcontrol.domain.sessions.DesktopSessionState
import com.sza.pqcontrol.domain.sessions.HighRiskGrantStatus
import com.sza.pqcontrol.domain.sessions.HighRiskRefusalInfo
import com.sza.pqcontrol.domain.sessions.LiveDesktopSession
import com.sza.pqcontrol.domain.sessions.LiveDesktopSessionOrder
import com.sza.pqcontrol.domain.sessions.RemoteSessionLaunchRequest
import com.sza.pqcontrol.domain.sessions.RemoteSessionOpResult
import com.sza.pqcontrol.domain.sessions.RemoteSessionSpecialKey
import com.sza.pqcontrol.domain.sessions.RemoteSessionStopMode
import com.sza.pqcontrol.domain.sessions.RequiredGrantTier
import com.sza.pqcontrol.domain.sessions.SessionOutputStreamParser
import com.sza.pqcontrol.domain.sessions.SessionSyncStatus
import com.sza.pqcontrol.domain.sessions.SessionViewMode
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import java.util.Locale

/**
 * Repository over CANONR-1025's direct TLS Bridge client and compressed delta stream
 * consuming CANONR-1065's desktop session verbs:
 * - sessions list, session launch, session attach (since-seq catch-up), session input, session stop.
 * Preserves desktop-hosted persistence: detaching, locking the phone, or transient offline drops
 * never invoke session stop and automatically replay missed output on reconnect without duplication.
 */
class RemoteSessionsRepository(
    private val transport: RemoteSessionsTransport,
    private val text: AppText,
    private val maxTerminalLines: Int = DEFAULT_MAX_TERMINAL_LINES,
    private val maxChatItems: Int = DEFAULT_MAX_CHAT_ITEMS,
    private val clockUtc: () -> String = { java.time.Instant.now().toString() },
) {
    private class SessionRuntimeRecord(
        var session: LiveDesktopSession,
        val parser: SessionOutputStreamParser,
        var lastAppliedSeq: Long = 0L,
        var oldestKnownSeq: Long = 0L,
        var viewMode: SessionViewMode = SessionViewMode.CHAT_STREAM,
        var resyncGapDetected: Boolean = false,
        var truncatedOnServer: Boolean = false,
        var syncStatus: SessionSyncStatus = SessionSyncStatus.IDLE,
        var lastErrorNotice: String? = null,
        var catchUpInFlight: Boolean = false,
    )

    private val lock = Any()
    private val runtimeById = LinkedHashMap<String, SessionRuntimeRecord>()

    private val _sessions = MutableStateFlow<List<LiveDesktopSession>>(emptyList())
    val sessions: StateFlow<List<LiveDesktopSession>> = _sessions.asStateFlow()

    private val _attachedSessions = MutableStateFlow<Map<String, AttachedSessionState>>(emptyMap())
    val attachedSessions: StateFlow<Map<String, AttachedSessionState>> = _attachedSessions.asStateFlow()

    private val _activeSessionId = MutableStateFlow<String?>(null)
    val activeSessionId: StateFlow<String?> = _activeSessionId.asStateFlow()

    private val _highRiskGrantStatus = MutableStateFlow(HighRiskGrantStatus.UNKNOWN)
    val highRiskGrantStatus: StateFlow<HighRiskGrantStatus> = _highRiskGrantStatus.asStateFlow()

    private val _lastHighRiskRefusal = MutableStateFlow<HighRiskRefusalInfo?>(null)
    val lastHighRiskRefusal: StateFlow<HighRiskRefusalInfo?> = _lastHighRiskRefusal.asStateFlow()

    suspend fun refreshSessions(
        projectKey: String? = null,
    ): RemoteSessionOpResult<List<LiveDesktopSession>> {
        val args = buildMap {
            projectKey?.trim()?.takeIf { it.isNotEmpty() }?.let { put("project", it) }
        }
        return when (val outcome = transport.sendCommand(VERB_SESSIONS_LIST, args)) {
            is BridgeCommandOutcome.Done -> {
                val raw = outcome.dataJson
                if (raw.isNullOrBlank()) {
                    return RemoteSessionOpResult.Failed("failed", 1, text.get(R.string.sessions_repo_empty_list))
                }
                val parsed = runCatching {
                    AtomicJsonFileSupport.json.decodeFromString(WireSessionsListPayload.serializer(), raw)
                }.getOrNull() ?: return RemoteSessionOpResult.Failed(
                    outcome = "failed",
                    exitCode = 1,
                    reason = text.get(R.string.sessions_repo_parse_list_failed),
                )

                val mapped = parsed.sessions
                    .map { it.toDomain() }
                    .sortedWith(LiveDesktopSessionOrder.WAITING_FIRST)

                synchronized(lock) {
                    val existingById = _sessions.value.associateBy { it.sessionId }
                    val merged = if (projectKey.isNullOrBlank()) {
                        mapped
                    } else {
                        val retained = existingById.values.filterNot {
                            it.projectKey.equals(projectKey.trim(), ignoreCase = true)
                        }
                        (retained + mapped).sortedWith(LiveDesktopSessionOrder.WAITING_FIRST)
                    }
                    _sessions.value = merged
                    for (item in mapped) {
                        val record = runtimeById[item.sessionId]
                        if (record != null) {
                            record.session = item
                        }
                    }
                    publishAttachedSnapshotLocked()
                }
                RemoteSessionOpResult.Success(mapped, outcome.requestId)
            }

            else -> mapOutcomeError(VERB_SESSIONS_LIST, outcome)
        }
    }

    suspend fun launchSession(
        request: RemoteSessionLaunchRequest,
    ): RemoteSessionOpResult<LiveDesktopSession> {
        val validationError = request.validate(text)
        if (validationError != null) {
            return RemoteSessionOpResult.InvalidInput(validationError)
        }

        val outcome = transport.sendCommand(VERB_SESSION_LAUNCH, request.toWireArgs())
        return when (outcome) {
            is BridgeCommandOutcome.Done -> {
                markHighRiskGranted()
                val raw = outcome.dataJson
                val parsed = if (!raw.isNullOrBlank()) {
                    runCatching {
                        AtomicJsonFileSupport.json.decodeFromString(WireSessionLaunchPayload.serializer(), raw)
                    }.getOrNull()
                } else {
                    null
                }

                val launched = if (parsed != null && parsed.resolvedId().isNotBlank()) {
                    parsed.toDomain(request.projectKey.trim(), request.runtime)
                } else {
                    return RemoteSessionOpResult.Failed(
                        outcome = "failed",
                        exitCode = 1,
                        reason = text.get(R.string.sessions_repo_launch_no_id),
                    )
                }

                synchronized(lock) {
                    upsertSessionListItemLocked(launched)
                    val record = getOrCreateRecordLocked(launched)
                    record.session = launched
                    if (record.syncStatus == SessionSyncStatus.IDLE) {
                        record.syncStatus = SessionSyncStatus.LIVE
                    }
                    _activeSessionId.value = launched.sessionId
                    publishAttachedSnapshotLocked()
                }
                RemoteSessionOpResult.Success(launched, outcome.requestId)
            }

            else -> mapOutcomeError(VERB_SESSION_LAUNCH, outcome)
        }
    }

    suspend fun attachSession(
        sessionId: String,
        forceFullResync: Boolean = false,
    ): RemoteSessionOpResult<AttachedSessionState> {
        val cleanId = sessionId.trim()
        if (!isSafeSessionId(cleanId)) {
            return RemoteSessionOpResult.InvalidInput(text.get(R.string.sessions_session_id_required))
        }

        val sinceSeq = synchronized(lock) {
            val record = runtimeById[cleanId]
            if (record != null) {
                record.syncStatus = if (record.lastAppliedSeq > 0L) {
                    SessionSyncStatus.RECONNECTING_CATCH_UP
                } else {
                    SessionSyncStatus.ATTACHING
                }
                record.catchUpInFlight = true
                _activeSessionId.value = cleanId
                publishAttachedSnapshotLocked()
            }
            if (forceFullResync) 0L else (record?.lastAppliedSeq ?: 0L)
        }

        val args = buildMap {
            put("session", cleanId)
            if (sinceSeq > 0L) put("since-seq", sinceSeq.toString())
        }

        val outcome = try {
            transport.sendCommand(VERB_SESSION_ATTACH, args)
        } catch (cancel: CancellationException) {
            synchronized(lock) {
                runtimeById[cleanId]?.catchUpInFlight = false
            }
            throw cancel
        }

        return when (outcome) {
            is BridgeCommandOutcome.Done -> {
                val raw = outcome.dataJson
                if (raw.isNullOrBlank()) {
                    val message = text.get(R.string.sessions_repo_empty_attach)
                    markAttachFailed(cleanId, message)
                    return RemoteSessionOpResult.Failed("failed", 1, message)
                }
                val payload = runCatching {
                    AtomicJsonFileSupport.json.decodeFromString(WireSessionAttachPayload.serializer(), raw)
                }.getOrNull()
                if (payload == null) {
                    val message = text.get(R.string.sessions_repo_parse_attach_failed)
                    markAttachFailed(cleanId, message)
                    return RemoteSessionOpResult.Failed("failed", 1, message)
                }

                val attachedState = synchronized(lock) {
                    val domainSession = payload.toDomainSession()
                    val record = getOrCreateRecordLocked(domainSession)
                    record.catchUpInFlight = false
                    record.session = domainSession.copy(
                        updatedAtUtc = domainSession.updatedAtUtc.ifBlank { record.session.updatedAtUtc },
                    )
                    record.oldestKnownSeq = payload.oldestSequence
                    record.truncatedOnServer = payload.truncated
                    record.lastErrorNotice = null

                    if (payload.resyncRequired && sinceSeq > 0L) {
                        record.parser.reset()
                        record.lastAppliedSeq = 0L
                        record.resyncGapDetected = true
                        record.syncStatus = SessionSyncStatus.RESYNC_GAP_DETECTED
                        record.parser.appendStatusNotice(
                            seq = payload.oldestSequence,
                            timestampUtc = clockUtc(),
                            state = domainSession.state,
                            message = text.get(R.string.sessions_repo_resync_rotated),
                        )
                    } else {
                        record.resyncGapDetected = false
                        record.syncStatus = SessionSyncStatus.LIVE
                    }

                    val sortedChunks = payload.chunks.sortedBy { it.seq }
                    for (chunk in sortedChunks) {
                        if (chunk.seq > record.lastAppliedSeq) {
                            record.parser.appendChunk(
                                seq = chunk.seq,
                                timestampUtc = chunk.timestampUtc,
                                rawText = chunk.text,
                            )
                            record.lastAppliedSeq = chunk.seq
                        }
                    }

                    if (payload.resyncRequired && payload.latestSequence > record.lastAppliedSeq && sortedChunks.isEmpty()) {
                        record.lastAppliedSeq = payload.latestSequence
                    }

                    upsertSessionListItemLocked(record.session)
                    _activeSessionId.value = cleanId
                    val snapshot = buildAttachedStateLocked(record)
                    publishAttachedSnapshotLocked()
                    snapshot
                }
                RemoteSessionOpResult.Success(attachedState, outcome.requestId)
            }

            else -> {
                val mappedError = mapOutcomeError(VERB_SESSION_ATTACH, outcome)
                synchronized(lock) {
                    runtimeById[cleanId]?.let { record ->
                        record.catchUpInFlight = false
                        when (mappedError) {
                            is RemoteSessionOpResult.Offline -> {
                                record.syncStatus = SessionSyncStatus.OFFLINE_DESKTOP_ALIVE
                                record.lastErrorNotice = mappedError.detail
                            }

                            is RemoteSessionOpResult.AuthRejected -> {
                                record.syncStatus = SessionSyncStatus.AUTH_REJECTED
                                record.lastErrorNotice = mappedError.reason
                            }

                            is RemoteSessionOpResult.HighRiskGrantRequired -> {
                                record.syncStatus = SessionSyncStatus.MISSING_GRANT
                                record.lastErrorNotice = mappedError.refusal.userGuidance
                            }

                            else -> {
                                // A refused attach must leave the spinner state.
                                record.syncStatus = SessionSyncStatus.IDLE
                                record.lastErrorNotice = (mappedError as? RemoteSessionOpResult.Failed)?.reason
                            }
                        }
                        publishAttachedSnapshotLocked()
                    }
                }
                mappedError
            }
        }
    }

    private fun markAttachFailed(sessionId: String, message: String) {
        synchronized(lock) {
            runtimeById[sessionId]?.let { record ->
                record.catchUpInFlight = false
                record.syncStatus = SessionSyncStatus.IDLE
                record.lastErrorNotice = message
                publishAttachedSnapshotLocked()
            }
        }
    }

    /**
     * Closes or unfocuses the local mobile view without stopping the PC-hosted session.
     * Preserves cursor and parsed buffers so re-attaching later catches up cleanly.
     */
    fun detachLocalView(sessionId: String) {
        val cleanId = sessionId.trim()
        synchronized(lock) {
            if (_activeSessionId.value == cleanId) {
                _activeSessionId.value = null
            }
            runtimeById[cleanId]?.let { record ->
                if (record.syncStatus == SessionSyncStatus.LIVE) {
                    record.syncStatus = SessionSyncStatus.IDLE
                }
                publishAttachedSnapshotLocked()
            }
        }
    }

    suspend fun sendInput(
        sessionId: String,
        text: String? = null,
        specialKey: RemoteSessionSpecialKey? = null,
    ): RemoteSessionOpResult<Unit> {
        val cleanId = sessionId.trim()
        if (!isSafeSessionId(cleanId)) {
            return RemoteSessionOpResult.InvalidInput(this.text.get(R.string.sessions_session_id_required))
        }
        val cleanText = text.orEmpty()
        if (cleanText.isEmpty() && specialKey == null) {
            return RemoteSessionOpResult.InvalidInput(this.text.get(R.string.sessions_repo_input_empty))
        }
        val args = buildMap {
            put("session", cleanId)
            if (cleanText.isNotEmpty()) put("text", cleanText)
            if (specialKey != null) put("key", specialKey.wireName)
        }
        return when (val outcome = transport.sendCommand(VERB_SESSION_INPUT, args)) {
            is BridgeCommandOutcome.Done -> {
                markHighRiskGranted()
                RemoteSessionOpResult.Success(Unit, outcome.requestId)
            }

            else -> mapOutcomeError(VERB_SESSION_INPUT, outcome)
        }
    }

    suspend fun stopSession(
        sessionId: String,
        mode: RemoteSessionStopMode = RemoteSessionStopMode.INTERRUPT,
    ): RemoteSessionOpResult<Unit> {
        val cleanId = sessionId.trim()
        if (!isSafeSessionId(cleanId)) {
            return RemoteSessionOpResult.InvalidInput(text.get(R.string.sessions_repo_stop_select_one))
        }
        val args = mapOf(
            "session" to cleanId,
            "mode" to mode.wireName,
        )
        return when (val outcome = transport.sendCommand(VERB_SESSION_STOP, args)) {
            is BridgeCommandOutcome.Done -> {
                markHighRiskGranted()
                RemoteSessionOpResult.Success(Unit, outcome.requestId)
            }

            else -> mapOutcomeError(VERB_SESSION_STOP, outcome)
        }
    }

    fun setSessionViewMode(sessionId: String, mode: SessionViewMode) {
        val cleanId = sessionId.trim()
        synchronized(lock) {
            runtimeById[cleanId]?.let { record ->
                record.viewMode = mode
                publishAttachedSnapshotLocked()
            }
        }
    }

    suspend fun catchUpAfterResume() {
        if (!transport.isOnline) return
        val idsToCatchUp = synchronized(lock) {
            runtimeById.keys.toList()
        }
        refreshSessions()
        for (id in idsToCatchUp) {
            attachSession(id, forceFullResync = false)
        }
    }

    fun startObserving(scope: CoroutineScope): Job {
        val streamJob = scope.launch {
            transport.streamEvents.collect { event ->
                if (event.topic.equals("terminal", ignoreCase = true)) {
                    handleTerminalStreamEvent(scope, event)
                }
            }
        }
        val connectionJob = scope.launch {
            var wasConnected = transport.connectionState.value is ConnectionState.Connected
            transport.connectionState.collect { state ->
                when (state) {
                    is ConnectionState.Connected -> {
                        if (!wasConnected) {
                            wasConnected = true
                            val idsToCatchUp = synchronized(lock) {
                                runtimeById.values.forEach {
                                    it.syncStatus = SessionSyncStatus.RECONNECTING_CATCH_UP
                                }
                                publishAttachedSnapshotLocked()
                                runtimeById.keys.toList()
                            }
                            if (idsToCatchUp.isNotEmpty()) {
                                refreshSessions()
                                for (id in idsToCatchUp) {
                                    attachSession(id, forceFullResync = false)
                                }
                            }
                        }
                    }

                    is ConnectionState.Offline,
                    is ConnectionState.Connecting,
                    -> {
                        wasConnected = false
                        synchronized(lock) {
                            if (_highRiskGrantStatus.value == HighRiskGrantStatus.UNKNOWN) {
                                _highRiskGrantStatus.value = HighRiskGrantStatus.OFFLINE
                            }
                            runtimeById.values.forEach {
                                it.syncStatus = SessionSyncStatus.OFFLINE_DESKTOP_ALIVE
                            }
                            publishAttachedSnapshotLocked()
                        }
                    }

                    is ConnectionState.AuthRejected -> {
                        wasConnected = false
                        synchronized(lock) {
                            _highRiskGrantStatus.value = HighRiskGrantStatus.AUTH_REJECTED
                            runtimeById.values.forEach {
                                it.syncStatus = SessionSyncStatus.AUTH_REJECTED
                                it.lastErrorNotice = state.reason
                            }
                            publishAttachedSnapshotLocked()
                        }
                    }

                    ConnectionState.Unpaired -> {
                        wasConnected = false
                        synchronized(lock) {
                            runtimeById.values.forEach {
                                it.syncStatus = SessionSyncStatus.OFFLINE_DESKTOP_ALIVE
                            }
                            publishAttachedSnapshotLocked()
                        }
                    }
                }
            }
        }

        return scope.launch {
            try {
                streamJob.join()
                connectionJob.join()
            } finally {
                streamJob.cancel()
                connectionJob.cancel()
            }
        }
    }

    private fun handleTerminalStreamEvent(
        scope: CoroutineScope,
        event: WireStreamEvent,
    ) {
        when (event.eventType.trim().lowercase(Locale.US)) {
            "terminal.output" -> {
                val payload = runCatching {
                    AtomicJsonFileSupport.json.decodeFromString(WireTerminalOutputEvent.serializer(), event.dataJson)
                }.getOrNull() ?: return
                val id = payload.sessionId.ifBlank { event.entityId.orEmpty() }
                if (id.isBlank()) return

                var needsCatchUp = false
                synchronized(lock) {
                    val record = runtimeById[id] ?: return
                    val first = payload.firstSequence
                    val last = payload.lastSequence
                    when {
                        // Already applied: strict deduplication.
                        last <= record.lastAppliedSeq -> Unit

                        // Contiguous next batch (or first batch on a fresh record).
                        record.lastAppliedSeq == 0L || first == record.lastAppliedSeq + 1L -> {
                            record.parser.appendChunk(
                                seq = last,
                                timestampUtc = event.timestampUtc,
                                rawText = payload.text,
                            )
                            record.lastAppliedSeq = last
                            record.session = record.session.copy(
                                latestSequence = maxOf(record.session.latestSequence, last),
                                updatedAtUtc = event.timestampUtc.ifBlank { record.session.updatedAtUtc },
                            )
                            upsertSessionListItemLocked(record.session)
                            publishAttachedSnapshotLocked()
                        }

                        // Gap or partial overlap: trigger single-flight sinceSeq catch-up without duplication.
                        !record.catchUpInFlight -> {
                            record.catchUpInFlight = true
                            record.syncStatus = SessionSyncStatus.RECONNECTING_CATCH_UP
                            needsCatchUp = true
                            publishAttachedSnapshotLocked()
                        }
                    }
                }
                if (needsCatchUp) {
                    scope.launch {
                        attachSession(id, forceFullResync = false)
                    }
                }
            }

            "terminal.state" -> {
                val payload = runCatching {
                    AtomicJsonFileSupport.json.decodeFromString(WireTerminalStateEvent.serializer(), event.dataJson)
                }.getOrNull() ?: return
                val id = payload.sessionId.ifBlank { event.entityId.orEmpty() }
                if (id.isBlank()) return

                synchronized(lock) {
                    val record = runtimeById[id]
                    val current = record?.session ?: _sessions.value.firstOrNull { it.sessionId == id } ?: return
                    val waitingHint = current.isWaitingForInput &&
                        payload.state.equals("running", ignoreCase = true) &&
                        !payload.reason.contains("resumed", ignoreCase = true)
                    val newState = DesktopSessionState.fromWire(
                        stateRaw = payload.state,
                        waitingFlag = if (payload.reason.contains("waiting", ignoreCase = true)) true else waitingHint,
                        reason = payload.reason,
                    )
                    val updated = current.copy(
                        state = newState,
                        isWaitingForInput = newState.isAmberWaiting,
                        exitCode = payload.exitCode,
                        latestSequence = maxOf(current.latestSequence, payload.sequence),
                        updatedAtUtc = event.timestampUtc.ifBlank { current.updatedAtUtc },
                    )
                    upsertSessionListItemLocked(updated)
                    if (record != null) {
                        record.session = updated
                        val stateLabel = when (newState) {
                            DesktopSessionState.STARTING -> text.get(R.string.sessions_repo_state_starting)
                            DesktopSessionState.RUNNING -> text.get(R.string.sessions_repo_state_running)
                            DesktopSessionState.WAITING_FOR_INPUT -> text.get(R.string.sessions_repo_state_waiting)
                            DesktopSessionState.STOPPING -> text.get(R.string.sessions_repo_state_stopping)
                            DesktopSessionState.EXITED -> text.get(R.string.sessions_repo_state_exited)
                            DesktopSessionState.FAILED -> text.get(R.string.sessions_repo_state_failed)
                            DesktopSessionState.TERMINATED -> text.get(R.string.sessions_repo_state_terminated)
                            DesktopSessionState.UNKNOWN -> text.get(R.string.sessions_repo_state_unknown)
                        }
                        val message = payload.reason.ifBlank { text.get(R.string.sessions_repo_state_notice, stateLabel) }
                        record.parser.appendStatusNotice(
                            seq = payload.sequence,
                            timestampUtc = event.timestampUtc,
                            state = newState,
                            message = message,
                        )
                        publishAttachedSnapshotLocked()
                    }
                }
            }

            "terminal.snapshot" -> {
                val payload = runCatching {
                    AtomicJsonFileSupport.json.decodeFromString(WireTerminalSnapshotEvent.serializer(), event.dataJson)
                }.getOrNull() ?: return
                val id = payload.sessionId.ifBlank { event.entityId.orEmpty() }
                if (id.isBlank()) return

                synchronized(lock) {
                    val existing = runtimeById[id]?.session ?: _sessions.value.firstOrNull { it.sessionId == id }
                    val newState = DesktopSessionState.fromWire(
                        stateRaw = payload.state,
                        waitingFlag = existing?.isWaitingForInput ?: false,
                    )
                    val updated = (existing ?: LiveDesktopSession(sessionId = id, projectKey = payload.project)).copy(
                        projectKey = payload.project.ifBlank { existing?.projectKey.orEmpty() },
                        sessionType = payload.sessionType.ifBlank { existing?.sessionType.orEmpty() },
                        title = payload.title.ifBlank { existing?.title.orEmpty() },
                        state = newState,
                        isWaitingForInput = newState.isAmberWaiting,
                        columns = if (payload.columns > 0) payload.columns else (existing?.columns ?: 0),
                        rows = if (payload.rows > 0) payload.rows else (existing?.rows ?: 0),
                        processId = if (payload.processId > 0) payload.processId else (existing?.processId ?: 0),
                        exitCode = payload.exitCode ?: existing?.exitCode,
                        latestSequence = maxOf(existing?.latestSequence ?: 0L, payload.latestSequence),
                        updatedAtUtc = event.timestampUtc.ifBlank { existing?.updatedAtUtc.orEmpty() },
                    )
                    upsertSessionListItemLocked(updated)
                    runtimeById[id]?.let { record ->
                        record.session = updated
                        publishAttachedSnapshotLocked()
                    }
                }
            }

            "terminal.resized" -> {
                val payload = runCatching {
                    AtomicJsonFileSupport.json.decodeFromString(WireTerminalResizedEvent.serializer(), event.dataJson)
                }.getOrNull() ?: return
                val id = payload.sessionId.ifBlank { event.entityId.orEmpty() }
                if (id.isBlank()) return

                synchronized(lock) {
                    val existing = runtimeById[id]?.session ?: _sessions.value.firstOrNull { it.sessionId == id } ?: return
                    val updated = existing.copy(
                        columns = payload.columns,
                        rows = payload.rows,
                        latestSequence = maxOf(existing.latestSequence, payload.sequence),
                    )
                    upsertSessionListItemLocked(updated)
                    runtimeById[id]?.let { record ->
                        record.session = updated
                        publishAttachedSnapshotLocked()
                    }
                }
            }
        }
    }

    private fun mapOutcomeError(
        verb: String,
        outcome: BridgeCommandOutcome,
    ): RemoteSessionOpResult<Nothing> {
        return when (outcome) {
            is BridgeCommandOutcome.MissingGrant -> {
                val refusal = buildGrantRefusal(verb, outcome.reason, outcome.httpEquivalentCode)
                synchronized(lock) {
                    if (refusal.requiredTier == RequiredGrantTier.HIGH_RISK) {
                        _highRiskGrantStatus.value = HighRiskGrantStatus.MISSING_GRANT
                    }
                    _lastHighRiskRefusal.value = refusal
                }
                RemoteSessionOpResult.HighRiskGrantRequired(refusal)
            }

            is BridgeCommandOutcome.AuthRejected -> {
                synchronized(lock) {
                    _highRiskGrantStatus.value = HighRiskGrantStatus.AUTH_REJECTED
                }
                RemoteSessionOpResult.AuthRejected(
                    kind = outcome.kind,
                    reason = outcome.reason,
                    httpEquivalentCode = outcome.httpEquivalentCode,
                )
            }

            is BridgeCommandOutcome.Offline -> {
                synchronized(lock) {
                    if (_highRiskGrantStatus.value == HighRiskGrantStatus.UNKNOWN) {
                        _highRiskGrantStatus.value = HighRiskGrantStatus.OFFLINE
                    }
                }
                RemoteSessionOpResult.Offline(
                    reason = outcome.reason,
                    detail = outcome.detail,
                    desktopSessionPreserved = true,
                )
            }

            is BridgeCommandOutcome.BridgeError -> {
                val lowerOutcome = outcome.outcome.trim().lowercase(Locale.US)
                val lowerReason = outcome.reason.trim().lowercase(Locale.US)
                val isGrantRefusal = lowerOutcome == "not-permitted" ||
                    outcome.exitCode == 12 ||
                    lowerReason.contains("high-risk-grant-required") ||
                    lowerReason.contains("no-grant") ||
                    lowerReason.contains("permission") ||
                    lowerReason.contains("403")
                if (isGrantRefusal) {
                    val refusal = buildGrantRefusal(verb, outcome.reason, 403)
                    synchronized(lock) {
                        if (refusal.requiredTier == RequiredGrantTier.HIGH_RISK) {
                            _highRiskGrantStatus.value = HighRiskGrantStatus.MISSING_GRANT
                        }
                        _lastHighRiskRefusal.value = refusal
                    }
                    RemoteSessionOpResult.HighRiskGrantRequired(refusal)
                } else {
                    RemoteSessionOpResult.Failed(outcome.outcome, outcome.exitCode, outcome.reason)
                }
            }

            is BridgeCommandOutcome.Done -> {
                RemoteSessionOpResult.Failed("failed", 1, text.get(R.string.sessions_repo_unexpected_ok))
            }
        }
    }

    private fun buildGrantRefusal(
        verb: String,
        reason: String,
        httpCode: Int,
    ): HighRiskRefusalInfo {
        val isHighRiskVerb = verb == VERB_SESSION_LAUNCH ||
            verb == VERB_SESSION_INPUT ||
            verb == VERB_SESSION_STOP ||
            reason.contains("high-risk", ignoreCase = true)
        val tier = if (isHighRiskVerb) RequiredGrantTier.HIGH_RISK else RequiredGrantTier.READ_ONLY
        val guidance = if (isHighRiskVerb) {
            text.get(R.string.sessions_repo_grant_high_risk)
        } else {
            text.get(R.string.sessions_repo_grant_read_only)
        }
        return HighRiskRefusalInfo(
            verb = verb,
            reason = reason,
            httpEquivalentCode = httpCode,
            requiredTier = tier,
            requiresPcGrant = true,
            userGuidance = guidance,
            canSelfWiden = false,
        )
    }

    private fun markHighRiskGranted() {
        synchronized(lock) {
            _highRiskGrantStatus.value = HighRiskGrantStatus.GRANTED
            _lastHighRiskRefusal.value = null
        }
    }

    private fun getOrCreateRecordLocked(session: LiveDesktopSession): SessionRuntimeRecord {
        return runtimeById.getOrPut(session.sessionId) {
            SessionRuntimeRecord(
                session = session,
                parser = SessionOutputStreamParser(
                    text = text,
                    maxTerminalLines = maxTerminalLines,
                    maxChatItems = maxChatItems,
                ),
            )
        }
    }

    private fun upsertSessionListItemLocked(session: LiveDesktopSession) {
        val map = LinkedHashMap<String, LiveDesktopSession>()
        for (existing in _sessions.value) {
            map[existing.sessionId] = existing
        }
        map[session.sessionId] = session
        _sessions.value = map.values.sortedWith(LiveDesktopSessionOrder.WAITING_FIRST)
    }

    private fun buildAttachedStateLocked(record: SessionRuntimeRecord): AttachedSessionState {
        val parsed = record.parser.snapshot()
        val waiting = record.session.state.isAmberWaiting || parsed.waitingForInputHint
        val displaySession = if (waiting && !record.session.state.isTerminal && record.session.state != DesktopSessionState.STOPPING) {
            record.session.copy(
                state = DesktopSessionState.WAITING_FOR_INPUT,
                isWaitingForInput = true,
            )
        } else {
            record.session
        }
        return AttachedSessionState(
            session = displaySession,
            syncStatus = record.syncStatus,
            viewMode = record.viewMode,
            lastAppliedSeq = record.lastAppliedSeq,
            oldestKnownSeq = record.oldestKnownSeq,
            resyncGapDetected = record.resyncGapDetected,
            truncatedOnServer = record.truncatedOnServer,
            chatItems = parsed.chatItems,
            quickPromptChips = parsed.quickPromptChips,
            rawTerminal = parsed.rawTerminal,
            waitingForInputHint = parsed.waitingForInputHint,
            lastErrorNotice = record.lastErrorNotice,
            highRiskGrantStatus = _highRiskGrantStatus.value,
            lastHighRiskRefusal = _lastHighRiskRefusal.value,
        )
    }

    private fun publishAttachedSnapshotLocked() {
        val map = LinkedHashMap<String, AttachedSessionState>(runtimeById.size)
        for ((id, record) in runtimeById) {
            map[id] = buildAttachedStateLocked(record)
        }
        _attachedSessions.value = map
    }

    companion object {
        const val VERB_SESSIONS_LIST = "sessions list"
        const val VERB_SESSION_LAUNCH = "session launch"
        const val VERB_SESSION_ATTACH = "session attach"
        const val VERB_SESSION_INPUT = "session input"
        const val VERB_SESSION_STOP = "session stop"

        private fun isSafeSessionId(raw: String): Boolean {
            if (raw.isEmpty()) return false
            if (raw == "*" || raw.equals("all", ignoreCase = true)) return false
            return raw.none { it.code < 0x20 || it.code == 0x7F }
        }
    }
}
