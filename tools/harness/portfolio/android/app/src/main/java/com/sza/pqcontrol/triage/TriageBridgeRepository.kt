package com.sza.pqcontrol.triage

import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.bridge.Base64Codec
import com.sza.pqcontrol.data.bridge.BridgeConnectionManager
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.reader.DailyWatchReportPayload
import com.sza.pqcontrol.reader.MobileReportDocument
import com.sza.pqcontrol.reader.MobileReportKind
import com.sza.pqcontrol.reader.NightlyReportPayload
import com.sza.pqcontrol.reader.ReleasesReportPayload
import com.sza.pqcontrol.reader.TicketAttachmentBinary
import com.sza.pqcontrol.reader.TicketAttachmentChunk
import com.sza.pqcontrol.reader.TicketAttachmentKind
import com.sza.pqcontrol.reader.TicketReaderDocument
import com.sza.pqcontrol.reader.TriageAndReaderCacheStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream

interface TriageCommandTransport {
    val connectionState: StateFlow<ConnectionState>
    val isOnline: Boolean
    suspend fun sendCommand(
        verb: String,
        args: Map<String, String> = emptyMap(),
    ): BridgeCommandOutcome
}

class BridgeConnectionTriageTransport(
    private val bridgeManager: BridgeConnectionManager,
) : TriageCommandTransport {
    override val connectionState: StateFlow<ConnectionState>
        get() = bridgeManager.connectionState

    override val isOnline: Boolean
        get() = bridgeManager.connectionState.value is ConnectionState.Connected

    override suspend fun sendCommand(
        verb: String,
        args: Map<String, String>,
    ): BridgeCommandOutcome = bridgeManager.sendCommand(verb = verb, args = args)
}

sealed interface TriageFetchResult<out T> {
    data class Live<out T>(val data: T) : TriageFetchResult<T>
    data class CachedOffline<out T>(
        val data: T,
        val reason: String,
    ) : TriageFetchResult<T>

    data class Unavailable(val reason: String) : TriageFetchResult<Nothing>
}

sealed interface TriageDecisionResult<out T> {
    data class Applied<out T>(val data: T) : TriageDecisionResult<T>
    data class QueuedOffline(val queued: QueuedDeviceTestDecision) : TriageDecisionResult<Nothing>
    data class RefusedOffline(val action: TriageActionKind, val reason: String) : TriageDecisionResult<Nothing>
    data class RefusedInvalidInput(val action: TriageActionKind, val reason: String) : TriageDecisionResult<Nothing>
    data class StaleConflict(val detail: StaleConflictDetail, val reason: String) : TriageDecisionResult<Nothing>
    data class AuthRejected(val kind: AuthRejectionKind, val reason: String) : TriageDecisionResult<Nothing>
    data class MissingGrant(val verb: String, val reason: String) : TriageDecisionResult<Nothing>
    data class Failed(val reason: String) : TriageDecisionResult<Nothing>
}

/**
 * Pure repository over CANONR-1025's TLS Remote Bridge client (CANONR-1059 verbs).
 * - Caches read-only triage deck, opened specs, and reports atomically for offline viewing.
 * - Strictly refuses strategic approvals, quiz answers, and owner actions while offline.
 * - Queues device-test Pass/Fail notes and validated screenshots offline and auto-flushes
 *   via "device-test decide" once the TLS bridge reconnects.
 */
class TriageBridgeRepository(
    private val appText: AppText,
    private val transport: TriageCommandTransport,
    private val cacheStore: TriageAndReaderCacheStore,
    private val deviceTestQueue: OfflineDeviceTestQueueStore,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    private val deviceTestFlusher = OfflineDeviceTestQueueFlusher(
        appText = appText,
        store = deviceTestQueue,
        deliverer = DeviceTestDecisionDeliverer { item, screenshotBytes ->
            deliverQueuedDeviceTest(item, screenshotBytes)
        },
    )

    suspend fun cachedTriageDeck(): TriageDeckSnapshot? = cacheStore.getTriageDeck()

    suspend fun cacheRawTriageDeckJson(rawJson: String): TriageDeckSnapshot? {
        if (rawJson.isBlank()) return null
        val parsed = runCatching {
            AtomicJsonFileSupport.json.decodeFromString(TriageDeckSnapshot.serializer(), rawJson)
        }.getOrNull() ?: return null
        val normalized = TriageDeckNormalizer.normalize(
            parsed.copy(
                syncedAtEpochMs = clockMs(),
                platform = ManualTestPlatformKind.ALL.wireName,
            ),
        )
        cacheStore.saveTriageDeck(normalized)
        return normalized
    }

    suspend fun fetchTriageDeck(
        project: String? = null,
        platform: ManualTestPlatformKind = ManualTestPlatformKind.ALL,
    ): TriageFetchResult<TriageDeckSnapshot> {
        val cleanProject = project?.trim().orEmpty()
        val args = buildMap {
            if (cleanProject.isNotEmpty()) put("project", cleanProject)
            if (platform != ManualTestPlatformKind.ALL) put("platform", platform.wireName)
        }
        val outcome = transport.sendCommand(VERB_TRIAGE_LIST, args)
        return when (outcome) {
            is BridgeCommandOutcome.Done -> {
                val raw = outcome.dataJson
                if (raw.isNullOrBlank()) {
                    fallbackCachedDeck(cleanProject, platform, appText.get(R.string.tr_deck_empty))
                } else {
                    val parsed = runCatching {
                        AtomicJsonFileSupport.json.decodeFromString(TriageDeckSnapshot.serializer(), raw)
                    }.getOrNull()
                    if (parsed == null) {
                        fallbackCachedDeck(cleanProject, platform, appText.get(R.string.tr_deck_unparsed))
                    } else {
                        val normalized = TriageDeckNormalizer.normalize(
                            parsed.copy(
                                syncedAtEpochMs = clockMs(),
                                project = cleanProject.ifEmpty { parsed.project },
                                platform = platform.wireName,
                            ),
                        )
                        val isUnfiltered = cleanProject.isEmpty() && platform == ManualTestPlatformKind.ALL
                        if (isUnfiltered || cacheStore.getTriageDeck() == null) {
                            cacheStore.saveTriageDeck(normalized)
                        }
                        TriageFetchResult.Live(normalized)
                    }
                }
            }

            is BridgeCommandOutcome.Offline ->
                fallbackCachedDeck(cleanProject, platform, outcome.detail ?: appText.get(R.string.tr_bridge_offline))

            is BridgeCommandOutcome.AuthRejected ->
                fallbackCachedDeck(cleanProject, platform, outcome.reason)

            is BridgeCommandOutcome.MissingGrant ->
                fallbackCachedDeck(cleanProject, platform, outcome.reason)

            is BridgeCommandOutcome.BridgeError ->
                fallbackCachedDeck(cleanProject, platform, outcome.reason)
        }
    }

    suspend fun fetchTicketReader(
        project: String,
        id: String,
        maxPasses: Int? = null,
    ): TriageFetchResult<TicketReaderDocument> {
        val cleanProject = project.trim()
        val cleanId = id.trim()
        if (cleanProject.isEmpty() || cleanId.isEmpty()) {
            return TriageFetchResult.Unavailable(appText.get(R.string.tr_need_project_ticket))
        }
        val args = buildMap {
            put("project", cleanProject)
            put("id", cleanId)
            if (maxPasses != null && maxPasses > 0) put("max-passes", maxPasses.toString())
        }
        return when (val outcome = transport.sendCommand(VERB_TICKET_READER, args)) {
            is BridgeCommandOutcome.Done -> {
                val raw = outcome.dataJson
                if (raw.isNullOrBlank()) {
                    fallbackCachedSpec(cleanProject, cleanId, appText.get(R.string.tr_spec_empty))
                } else {
                    val parsed = runCatching {
                        AtomicJsonFileSupport.json.decodeFromString(TicketReaderDocument.serializer(), raw)
                    }.getOrNull()
                    if (parsed == null) {
                        fallbackCachedSpec(cleanProject, cleanId, appText.get(R.string.tr_spec_unparsed))
                    } else {
                        val doc = parsed.copy(
                            project = parsed.project.ifBlank { cleanProject },
                            id = parsed.id.ifBlank { cleanId },
                            syncedAtEpochMs = clockMs(),
                        )
                        cacheStore.saveSpec(doc)
                        TriageFetchResult.Live(doc)
                    }
                }
            }

            is BridgeCommandOutcome.Offline ->
                fallbackCachedSpec(cleanProject, cleanId, outcome.detail ?: appText.get(R.string.tr_bridge_offline))

            is BridgeCommandOutcome.AuthRejected ->
                fallbackCachedSpec(cleanProject, cleanId, outcome.reason)

            is BridgeCommandOutcome.MissingGrant ->
                fallbackCachedSpec(cleanProject, cleanId, outcome.reason)

            is BridgeCommandOutcome.BridgeError ->
                fallbackCachedSpec(cleanProject, cleanId, outcome.reason)
        }
    }

    suspend fun fetchTicketAttachment(
        project: String,
        id: String,
        name: String,
    ): TriageFetchResult<TicketAttachmentBinary> {
        val cleanProject = project.trim()
        val cleanId = id.trim()
        val cleanName = name.trim()
        if (cleanProject.isEmpty() || cleanId.isEmpty()) {
            return TriageFetchResult.Unavailable(appText.get(R.string.tr_need_project_ticket))
        }
        if (!TriageDecisionPolicy.isSafeSingleFileName(cleanName)) {
            return TriageFetchResult.Unavailable(appText.get(R.string.tr_attachment_bad_name))
        }

        val buffer = ByteArrayOutputStream()
        var offset = 0L
        var totalBytes = 0L
        var expectedSha256 = ""
        var mimeType = "application/octet-stream"
        var kindWire = "other"

        while (true) {
            val args = mapOf(
                "project" to cleanProject,
                "id" to cleanId,
                "name" to cleanName,
                "offset" to offset.toString(),
                "max-bytes" to TriageDecisionPolicy.MAX_ATTACHMENT_CHUNK_BYTES.toString(),
            )
            when (val outcome = transport.sendCommand(VERB_TICKET_ATTACHMENT, args)) {
                is BridgeCommandOutcome.Done -> {
                    val raw = outcome.dataJson
                    if (raw.isNullOrBlank()) {
                        return TriageFetchResult.Unavailable(appText.get(R.string.tr_attachment_empty_chunk))
                    }
                    val chunk = runCatching {
                        AtomicJsonFileSupport.json.decodeFromString(TicketAttachmentChunk.serializer(), raw)
                    }.getOrNull() ?: return TriageFetchResult.Unavailable(appText.get(R.string.tr_attachment_unparsed_chunk))

                    if (chunk.totalBytes > TriageDecisionPolicy.MAX_ATTACHMENT_FILE_BYTES) {
                        return TriageFetchResult.Unavailable(appText.get(R.string.tr_attachment_too_large))
                    }
                    val decoded = runCatching { Base64Codec.decode(chunk.dataBase64) }
                        .getOrElse { return TriageFetchResult.Unavailable(appText.get(R.string.tr_attachment_bad_base64)) }
                    if (buffer.size() + decoded.size > TriageDecisionPolicy.MAX_ATTACHMENT_FILE_BYTES) {
                        return TriageFetchResult.Unavailable(appText.get(R.string.tr_attachment_exceeded))
                    }

                    buffer.write(decoded)
                    if (offset == 0L) {
                        totalBytes = chunk.totalBytes
                        expectedSha256 = chunk.sha256.trim().lowercase()
                        mimeType = chunk.mimeType.ifBlank { mimeType }
                        kindWire = chunk.kind.ifBlank { kindWire }
                    }
                    offset += decoded.size.toLong()
                    if (!chunk.hasMore) break
                    if (decoded.isEmpty()) {
                        return TriageFetchResult.Unavailable(appText.get(R.string.tr_attachment_interrupted))
                    }
                }

                is BridgeCommandOutcome.Offline ->
                    return TriageFetchResult.Unavailable(outcome.detail ?: appText.get(R.string.tr_attachment_need_network))

                is BridgeCommandOutcome.AuthRejected ->
                    return TriageFetchResult.Unavailable(outcome.reason)

                is BridgeCommandOutcome.MissingGrant ->
                    return TriageFetchResult.Unavailable(outcome.reason)

                is BridgeCommandOutcome.BridgeError ->
                    return TriageFetchResult.Unavailable(outcome.reason)
            }
        }

        val allBytes = buffer.toByteArray()
        val actualSha256 = AtomicJsonFileSupport.sha256Hex(allBytes)
        if (expectedSha256.isNotEmpty() && !actualSha256.equals(expectedSha256, ignoreCase = true)) {
            return TriageFetchResult.Unavailable(appText.get(R.string.tr_attachment_checksum))
        }

        return TriageFetchResult.Live(
            TicketAttachmentBinary(
                project = cleanProject,
                id = cleanId,
                name = cleanName,
                mimeType = mimeType,
                kind = TicketAttachmentKind.fromWire(kindWire),
                totalBytes = if (totalBytes > 0L) totalBytes else allBytes.size.toLong(),
                sha256 = actualSha256,
                bytes = allBytes,
            ),
        )
    }

    suspend fun fetchReport(kind: MobileReportKind): TriageFetchResult<MobileReportDocument> {
        val args = mapOf("name" to kind.wireName)
        return when (val outcome = transport.sendCommand(VERB_REPORT_SHOW, args)) {
            is BridgeCommandOutcome.Done -> {
                val raw = outcome.dataJson
                if (raw.isNullOrBlank()) {
                    fallbackCachedReport(kind, appText.get(R.string.tr_report_empty))
                } else {
                    val doc = parseReportDocument(kind, raw, clockMs())
                    if (doc == null) {
                        fallbackCachedReport(kind, appText.get(R.string.tr_report_unparsed, kind.wireName))
                    } else {
                        cacheStore.saveReport(doc)
                        TriageFetchResult.Live(doc)
                    }
                }
            }

            is BridgeCommandOutcome.Offline ->
                fallbackCachedReport(kind, outcome.detail ?: appText.get(R.string.tr_bridge_offline))

            is BridgeCommandOutcome.AuthRejected ->
                fallbackCachedReport(kind, outcome.reason)

            is BridgeCommandOutcome.MissingGrant ->
                fallbackCachedReport(kind, outcome.reason)

            is BridgeCommandOutcome.BridgeError ->
                fallbackCachedReport(kind, outcome.reason)
        }
    }

    suspend fun decideApproval(
        approvalTarget: String,
        decision: ApprovalDecisionKind,
        project: String? = null,
        feedback: String? = null,
        reason: String? = null,
        note: String? = null,
        expectedUpdatedAtUtc: String? = null,
    ): TriageDecisionResult<ApprovalDecisionResponse> {
        val action = TriageDecisionPolicy.actionKindFor(decision)
        when (val verdict = TriageDecisionPolicy.validateApprovalRequest(appText,
            approvalTarget = approvalTarget,
            decision = decision,
            feedback = feedback,
            reason = reason,
            note = note,
            isOnline = transport.isOnline,
        )) {
            is TriagePolicyVerdict.RefusedOffline ->
                return TriageDecisionResult.RefusedOffline(verdict.action, verdict.reason)

            is TriagePolicyVerdict.RefusedInvalidInput ->
                return TriageDecisionResult.RefusedInvalidInput(verdict.action, verdict.reason)

            TriagePolicyVerdict.AllowOnline,
            TriagePolicyVerdict.AllowOfflineQueue,
            -> Unit
        }

        val args = buildMap {
            put("approval", approvalTarget.trim())
            put("decision", decision.wireName)
            project?.trim()?.takeIf { it.isNotEmpty() }?.let { put("project", it) }
            feedback?.trim()?.takeIf { it.isNotEmpty() }?.let { put("feedback", it) }
            reason?.trim()?.takeIf { it.isNotEmpty() }?.let { put("reason", it) }
            note?.trim()?.takeIf { it.isNotEmpty() }?.let { put("note", it) }
            expectedUpdatedAtUtc?.trim()?.takeIf { it.isNotEmpty() }?.let { put("expected-updated-at", it) }
        }

        return mapOnlineDecisionOutcome(
            action = action,
            outcome = transport.sendCommand(VERB_APPROVAL_DECIDE, args),
            staleReason = STALE_APPROVAL_REASON,
        ) { raw ->
            AtomicJsonFileSupport.json.decodeFromString(ApprovalDecisionResponse.serializer(), raw)
        }
    }

    suspend fun answerQuizQuestion(
        questionTarget: String,
        answer: String,
        project: String? = null,
        reason: String? = null,
    ): TriageDecisionResult<QuizAnswerResponse> {
        val action = TriageActionKind.QUIZ_ANSWER
        when (val verdict = TriageDecisionPolicy.validateQuizAnswer(appText,
            questionTarget = questionTarget,
            answer = answer,
            isOnline = transport.isOnline,
        )) {
            is TriagePolicyVerdict.RefusedOffline ->
                return TriageDecisionResult.RefusedOffline(verdict.action, verdict.reason)

            is TriagePolicyVerdict.RefusedInvalidInput ->
                return TriageDecisionResult.RefusedInvalidInput(verdict.action, verdict.reason)

            TriagePolicyVerdict.AllowOnline,
            TriagePolicyVerdict.AllowOfflineQueue,
            -> Unit
        }

        val args = buildMap {
            put("question", questionTarget.trim())
            put("answer", answer.trim())
            project?.trim()?.takeIf { it.isNotEmpty() }?.let { put("project", it) }
            reason?.trim()?.takeIf { it.isNotEmpty() }?.let { put("reason", it) }
        }

        return mapOnlineDecisionOutcome(
            action = action,
            outcome = transport.sendCommand(VERB_QUIZ_ANSWER, args),
            staleReason = null,
        ) { raw ->
            AtomicJsonFileSupport.json.decodeFromString(QuizAnswerResponse.serializer(), raw)
        }
    }

    suspend fun decideOwnerAction(
        target: String,
        decision: OwnerActionDecisionKind,
        observed: String? = null,
        actionText: String? = null,
        expectedUpdatedAtUtc: String? = null,
    ): TriageDecisionResult<OwnerActionDecisionResponse> {
        val action = TriageDecisionPolicy.actionKindFor(decision)
        when (val verdict = TriageDecisionPolicy.validateOwnerAction(appText,
            target = target,
            decision = decision,
            observed = observed,
            isOnline = transport.isOnline,
        )) {
            is TriagePolicyVerdict.RefusedOffline ->
                return TriageDecisionResult.RefusedOffline(verdict.action, verdict.reason)

            is TriagePolicyVerdict.RefusedInvalidInput ->
                return TriageDecisionResult.RefusedInvalidInput(verdict.action, verdict.reason)

            TriagePolicyVerdict.AllowOnline,
            TriagePolicyVerdict.AllowOfflineQueue,
            -> Unit
        }

        val args = buildMap {
            put("target", target.trim())
            put("decision", decision.wireName)
            observed?.trim()?.takeIf { it.isNotEmpty() }?.let { put("observed", it) }
            actionText?.trim()?.takeIf { it.isNotEmpty() }?.let { put("action", it) }
            expectedUpdatedAtUtc?.trim()?.takeIf { it.isNotEmpty() }?.let { put("expected-updated-at", it) }
        }

        return mapOnlineDecisionOutcome(
            action = action,
            outcome = transport.sendCommand(VERB_OWNER_ACTION_DECIDE, args),
            staleReason = STALE_OWNER_ACTION_REASON,
        ) { raw ->
            AtomicJsonFileSupport.json.decodeFromString(OwnerActionDecisionResponse.serializer(), raw)
        }
    }

    suspend fun decideDeviceTest(
        project: String,
        id: String,
        decision: DeviceTestDecisionKind,
        note: String? = null,
        screenshotBytes: ByteArray? = null,
        screenshotName: String? = null,
        expectedUpdatedAtUtc: String? = null,
    ): TriageDecisionResult<DeviceTestDecisionResponse> {
        val action = TriageDecisionPolicy.actionKindFor(decision)
        val verdict = TriageDecisionPolicy.validateDeviceTest(appText,
            project = project,
            id = id,
            decision = decision,
            screenshotBytes = screenshotBytes,
            screenshotName = screenshotName,
            isOnline = transport.isOnline,
        )
        if (verdict is TriagePolicyVerdict.RefusedInvalidInput) {
            return TriageDecisionResult.RefusedInvalidInput(verdict.action, verdict.reason)
        }
        if (verdict is TriagePolicyVerdict.AllowOfflineQueue) {
            val queued = deviceTestQueue.enqueue(
                project = project,
                ticketId = id,
                decision = decision,
                note = note,
                expectedUpdatedAtUtc = expectedUpdatedAtUtc,
                screenshotBytes = screenshotBytes,
                screenshotName = screenshotName,
                createdAtEpochMs = clockMs(),
            )
            return TriageDecisionResult.QueuedOffline(queued)
        }

        val args = buildDeviceTestArgs(
            project = project,
            id = id,
            decision = decision,
            note = note,
            screenshotBytes = screenshotBytes,
            screenshotName = screenshotName,
            expectedUpdatedAtUtc = expectedUpdatedAtUtc,
        )
        val outcome = transport.sendCommand(VERB_DEVICE_TEST_DECIDE, args)
        if (outcome is BridgeCommandOutcome.Offline) {
            val queued = deviceTestQueue.enqueue(
                project = project,
                ticketId = id,
                decision = decision,
                note = note,
                expectedUpdatedAtUtc = expectedUpdatedAtUtc,
                screenshotBytes = screenshotBytes,
                screenshotName = screenshotName,
                createdAtEpochMs = clockMs(),
            )
            return TriageDecisionResult.QueuedOffline(queued)
        }
        return mapOnlineDecisionOutcome(
            action = action,
            outcome = outcome,
            staleReason = STALE_DEVICE_TEST_REASON,
        ) { raw ->
            AtomicJsonFileSupport.json.decodeFromString(DeviceTestDecisionResponse.serializer(), raw)
        }
    }

    suspend fun flushOfflineDeviceTests(): DeviceTestFlushSummary = deviceTestFlusher.flushPending()

    fun observeReconnectAndFlush(scope: CoroutineScope): Job {
        return scope.launch {
            var wasConnected = false
            transport.connectionState.collect { state ->
                val isConnected = state is ConnectionState.Connected
                if (isConnected && !wasConnected) {
                    deviceTestFlusher.flushPending()
                }
                wasConnected = isConnected
            }
        }
    }

    private suspend fun deliverQueuedDeviceTest(
        item: QueuedDeviceTestDecision,
        screenshotBytes: ByteArray?,
    ): DeviceTestDeliveryResult {
        val args = buildDeviceTestArgs(
            project = item.project,
            id = item.ticketId,
            decision = item.decision,
            note = item.note,
            screenshotBytes = screenshotBytes,
            screenshotName = item.screenshotFileName,
            expectedUpdatedAtUtc = item.expectedUpdatedAtUtc,
        )
        return when (val outcome = transport.sendCommand(VERB_DEVICE_TEST_DECIDE, args)) {
            is BridgeCommandOutcome.Done -> {
                val targetStatus = outcome.dataJson?.let { raw ->
                    runCatching {
                        AtomicJsonFileSupport.json.decodeFromString(
                            DeviceTestDecisionResponse.serializer(),
                            raw,
                        ).targetStatus
                    }.getOrNull()
                }.orEmpty()
                DeviceTestDeliveryResult.Delivered(targetStatus)
            }

            is BridgeCommandOutcome.Offline ->
                DeviceTestDeliveryResult.DeferredOffline(outcome.detail ?: appText.get(R.string.tr_bridge_offline))

            is BridgeCommandOutcome.AuthRejected ->
                DeviceTestDeliveryResult.Failed(outcome.reason)

            is BridgeCommandOutcome.MissingGrant ->
                DeviceTestDeliveryResult.Failed(outcome.reason)

            is BridgeCommandOutcome.BridgeError ->
                DeviceTestDeliveryResult.Failed(outcome.reason)
        }
    }

    private suspend fun fallbackCachedDeck(
        project: String,
        platform: ManualTestPlatformKind,
        reason: String,
    ): TriageFetchResult<TriageDeckSnapshot> {
        val cached = cacheStore.getTriageDeck()
            ?: return TriageFetchResult.Unavailable(reason)
        val filtered = TriageDeckNormalizer.filter(cached, project, platform)
        return TriageFetchResult.CachedOffline(data = filtered, reason = reason)
    }

    private suspend fun fallbackCachedSpec(
        project: String,
        id: String,
        reason: String,
    ): TriageFetchResult<TicketReaderDocument> {
        val cached = cacheStore.getSpec(project, id)
            ?: return TriageFetchResult.Unavailable(reason)
        return TriageFetchResult.CachedOffline(data = cached, reason = reason)
    }

    private suspend fun fallbackCachedReport(
        kind: MobileReportKind,
        reason: String,
    ): TriageFetchResult<MobileReportDocument> {
        val cached = cacheStore.getReport(kind)
            ?: return TriageFetchResult.Unavailable(reason)
        return TriageFetchResult.CachedOffline(data = cached, reason = reason)
    }

    private fun parseReportDocument(
        kind: MobileReportKind,
        raw: String,
        syncedAtEpochMs: Long,
    ): MobileReportDocument? {
        return runCatching {
            when (kind) {
                MobileReportKind.DAILY_WATCH -> MobileReportDocument(
                    kind = kind,
                    name = kind.wireName,
                    syncedAtEpochMs = syncedAtEpochMs,
                    dailyWatch = AtomicJsonFileSupport.json.decodeFromString(
                        DailyWatchReportPayload.serializer(),
                        raw,
                    ),
                )

                MobileReportKind.NIGHTLY -> MobileReportDocument(
                    kind = kind,
                    name = kind.wireName,
                    syncedAtEpochMs = syncedAtEpochMs,
                    nightly = AtomicJsonFileSupport.json.decodeFromString(
                        NightlyReportPayload.serializer(),
                        raw,
                    ),
                )

                MobileReportKind.RELEASES -> MobileReportDocument(
                    kind = kind,
                    name = kind.wireName,
                    syncedAtEpochMs = syncedAtEpochMs,
                    releases = AtomicJsonFileSupport.json.decodeFromString(
                        ReleasesReportPayload.serializer(),
                        raw,
                    ),
                )
            }
        }.getOrNull()
    }

    private fun buildDeviceTestArgs(
        project: String,
        id: String,
        decision: DeviceTestDecisionKind,
        note: String?,
        screenshotBytes: ByteArray?,
        screenshotName: String?,
        expectedUpdatedAtUtc: String?,
    ): Map<String, String> = buildMap {
        put("project", project.trim())
        put("id", id.trim())
        put("decision", decision.wireName)
        note?.trim()?.takeIf { it.isNotEmpty() }?.let { put("note", it) }
        expectedUpdatedAtUtc?.trim()?.takeIf { it.isNotEmpty() }?.let { put("expected-updated-at", it) }
        if (screenshotBytes != null) {
            put("screenshot-base64", Base64Codec.encode(screenshotBytes))
            screenshotName?.trim()?.takeIf { it.isNotEmpty() }?.let { put("screenshot-name", it) }
        }
    }

    private inline fun <T> mapOnlineDecisionOutcome(
        action: TriageActionKind,
        outcome: BridgeCommandOutcome,
        staleReason: String?,
        decode: (String) -> T,
    ): TriageDecisionResult<T> = when (outcome) {
        is BridgeCommandOutcome.Done -> {
            val raw = outcome.dataJson
            if (raw.isNullOrBlank()) {
                TriageDecisionResult.Failed(appText.get(R.string.tr_decision_empty))
            } else {
                runCatching { decode(raw) }
                    .map { TriageDecisionResult.Applied(it) }
                    .getOrElse { TriageDecisionResult.Failed(appText.get(R.string.tr_decision_unparsed, it.message.toString())) }
            }
        }

        is BridgeCommandOutcome.Offline -> {
            val policyRefusal = TriageDecisionPolicy.evaluate(appText, action, isOnline = false)
            if (policyRefusal is TriagePolicyVerdict.RefusedOffline) {
                TriageDecisionResult.RefusedOffline(action, policyRefusal.reason)
            } else {
                TriageDecisionResult.Failed(outcome.detail ?: appText.get(R.string.tr_bridge_offline))
            }
        }

        is BridgeCommandOutcome.AuthRejected ->
            TriageDecisionResult.AuthRejected(outcome.kind, outcome.reason)

        is BridgeCommandOutcome.MissingGrant ->
            TriageDecisionResult.MissingGrant(outcome.verb, outcome.reason)

        is BridgeCommandOutcome.BridgeError -> {
            if (staleReason != null && outcome.reason.equals(staleReason, ignoreCase = true)) {
                val detail = outcome.dataJson?.takeIf { it.isNotBlank() }?.let { raw ->
                    runCatching {
                        AtomicJsonFileSupport.json.decodeFromString(StaleConflictDetail.serializer(), raw)
                    }.getOrNull()
                } ?: StaleConflictDetail()
                TriageDecisionResult.StaleConflict(
                    detail = detail,
                    reason = outcome.reason,
                )
            } else if (action == TriageActionKind.QUIZ_ANSWER && !outcome.dataJson.isNullOrBlank()) {
                runCatching { decode(outcome.dataJson) }
                    .map { TriageDecisionResult.Applied(it) }
                    .getOrElse { TriageDecisionResult.Failed(outcome.reason) }
            } else {
                TriageDecisionResult.Failed(outcome.reason)
            }
        }
    }

    companion object {
        const val VERB_TRIAGE_LIST = "triage list"
        const val VERB_TICKET_READER = "ticket reader"
        const val VERB_TICKET_ATTACHMENT = "ticket attachment"
        const val VERB_REPORT_SHOW = "report show"
        const val VERB_APPROVAL_DECIDE = "approval decide"
        const val VERB_QUIZ_ANSWER = "quiz answer"
        const val VERB_OWNER_ACTION_DECIDE = "owner-action decide"
        const val VERB_DEVICE_TEST_DECIDE = "device-test decide"

        const val STALE_APPROVAL_REASON = "stale-approval"
        const val STALE_OWNER_ACTION_REASON = "stale-owner-action"
        const val STALE_DEVICE_TEST_REASON = "stale-device-test"
    }
}
