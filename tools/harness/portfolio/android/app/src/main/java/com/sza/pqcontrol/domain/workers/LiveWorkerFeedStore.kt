package com.sza.pqcontrol.domain.workers

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.domain.model.ActiveWorkerSnapshot
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.util.Locale

data class WorkerFeedRecord(
    val slotId: String,
    val ticketId: String,
    val alertLevel: String = "",
    val alertReason: String = "",
    val errorCount: Int = 0,
    val steps: List<WorkerStepEntry> = emptyList(),
    val scrollState: WorkerScrollPinState = WorkerScrollPinState(),
    val lastPhase: String = "",
    val lastStepLine: String = "",
    val nextSequence: Long = 1L,
)

data class LiveWorkerFeedState(
    val entriesBySlot: Map<String, WorkerFeedRecord> = emptyMap(),
)

/**
 * Bounded per-worker live step feed and scroll-pinning state store.
 * Keeps ActiveWorkerSnapshot unchanged for A1/A2/A3 serialization compatibility.
 */
class LiveWorkerFeedStore(
    private val appText: AppText,
    private val maxStepsPerWorker: Int = DEFAULT_MAX_STEPS_PER_WORKER,
) {
    private val lock = Any()
    private val json = Json { ignoreUnknownKeys = true }
    private var state: LiveWorkerFeedState = LiveWorkerFeedState()

    fun snapshotState(): LiveWorkerFeedState = synchronized(lock) { state }

    fun syncFromSnapshot(
        snapshot: PortfolioSnapshot?,
        nowEpochMs: Long,
    ): LiveWorkerFeedState = synchronized(lock) {
        val workers = snapshot?.workers.orEmpty()
        if (workers.isEmpty()) {
            state = LiveWorkerFeedState()
            return state
        }

        val updated = LinkedHashMap<String, WorkerFeedRecord>(workers.size)
        for (worker in workers) {
            val prev = state.entriesBySlot[worker.slotId]
            var record = if (prev != null && prev.ticketId == worker.ticketId) {
                prev
            } else {
                WorkerFeedRecord(
                    slotId = worker.slotId,
                    ticketId = worker.ticketId,
                    lastPhase = worker.phase,
                )
            }

            val stepTimestampMs = worker.lastHeartbeatEpochMs.takeIf { it > 0L }
                ?: worker.startedAtEpochMs.takeIf { it > 0L }
                ?: nowEpochMs

            if (worker.phase.isNotBlank() && worker.phase != record.lastPhase) {
                record = appendStep(
                    record = record,
                    timestampEpochMs = stepTimestampMs,
                    kind = WorkerStepKind.PHASE,
                    badge = appText.get(R.string.badge_phase),
                    text = worker.phase,
                    isError = false,
                ).copy(lastPhase = worker.phase)
            } else if (record.steps.isEmpty() && worker.phase.isNotBlank()) {
                record = appendStep(
                    record = record,
                    timestampEpochMs = stepTimestampMs,
                    kind = WorkerStepKind.PHASE,
                    badge = appText.get(R.string.badge_phase),
                    text = worker.phase,
                    isError = false,
                ).copy(lastPhase = worker.phase)
            }

            val stepLine = worker.lastStepLine.trim()
            if (stepLine.isNotEmpty() && stepLine != record.lastStepLine) {
                val isErr = looksLikeError(stepLine)
                record = appendStep(
                    record = record,
                    timestampEpochMs = stepTimestampMs,
                    kind = if (isErr) WorkerStepKind.ERROR else WorkerStepKind.NOTE,
                    badge = if (isErr) appText.get(R.string.badge_error) else appText.get(R.string.badge_step),
                    text = stepLine,
                    isError = isErr,
                ).copy(lastStepLine = stepLine)
            }

            if (worker.isStalled && record.alertLevel.isBlank()) {
                record = record.copy(alertLevel = "warning")
            }

            updated[worker.slotId] = record
        }
        state = LiveWorkerFeedState(entriesBySlot = updated)
        return state
    }

    fun applyStreamEvent(
        event: WireStreamEvent,
        nowEpochMs: Long,
    ): LiveWorkerFeedState = synchronized(lock) {
        val obj = parseObject(event.dataJson) ?: return state
        return when (event.eventType.trim().lowercase(Locale.US)) {
            "workers.delta" -> applyWorkersDelta(obj, nowEpochMs)
            "alerts.updated" -> applyAlertsUpdated(obj, nowEpochMs)
            else -> state
        }
    }

    fun notifyUserScrolledUp(slotId: String): LiveWorkerFeedState = synchronized(lock) {
        val prev = state.entriesBySlot[slotId] ?: return state
        if (!prev.scrollState.isPinnedToBottom) return state
        val updated = state.entriesBySlot.toMutableMap()
        updated[slotId] = prev.copy(
            scrollState = prev.scrollState.copy(isPinnedToBottom = false),
        )
        state = LiveWorkerFeedState(entriesBySlot = updated)
        return state
    }

    fun notifyReachedBottom(slotId: String): LiveWorkerFeedState = synchronized(lock) {
        val prev = state.entriesBySlot[slotId] ?: return state
        if (prev.scrollState.isPinnedToBottom && prev.scrollState.unreadCount == 0) return state
        val updated = state.entriesBySlot.toMutableMap()
        updated[slotId] = prev.copy(
            scrollState = WorkerScrollPinState(isPinnedToBottom = true, unreadCount = 0),
        )
        state = LiveWorkerFeedState(entriesBySlot = updated)
        return state
    }

    fun jumpToLatest(slotId: String): LiveWorkerFeedState = notifyReachedBottom(slotId)

    fun buildCards(
        snapshot: PortfolioSnapshot?,
        nowEpochMs: Long,
        stopRequestedSlots: Set<String> = emptySet(),
        thresholds: WorkerStallThresholds = WorkerStallThresholds(),
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): List<LiveWorkerCardState> = projectCards(
        snapshot = snapshot,
        feedState = snapshotState(),
        nowEpochMs = nowEpochMs,
        appText = appText,
        stopRequestedSlots = stopRequestedSlots,
        thresholds = thresholds,
        zoneId = zoneId,
    )

    private fun applyWorkersDelta(
        obj: JsonObject,
        nowEpochMs: Long,
    ): LiveWorkerFeedState {
        val updated = state.entriesBySlot.toMutableMap()

        val removed = obj["removedSlots"] as? JsonArray
        if (removed != null) {
            for (item in removed) {
                val slotId = (item as? JsonPrimitive)?.contentOrNull?.trim().orEmpty()
                if (slotId.isNotEmpty()) updated.remove(slotId)
            }
        }

        val changed = obj["changed"] as? JsonArray
        if (changed != null) {
            for (item in changed) {
                val wObj = item as? JsonObject ?: continue
                val slotId = wObj.stringField("slot") ?: wObj.intField("slot")?.toString() ?: continue
                val ticketId = wObj.stringField("ticketId").orEmpty()
                val prev = updated[slotId]
                var record = if (prev != null && (ticketId.isEmpty() || prev.ticketId == ticketId)) {
                    prev
                } else {
                    WorkerFeedRecord(slotId = slotId, ticketId = ticketId)
                }

                val nextAlertLevel = wObj.stringField("alertLevel") ?: record.alertLevel
                val nextAlertReason = wObj.stringField("alertReason") ?: record.alertReason
                val nextErrorCount = wObj.intField("errorCount") ?: record.errorCount
                record = record.copy(
                    ticketId = ticketId.ifEmpty { record.ticketId },
                    alertLevel = nextAlertLevel,
                    alertReason = nextAlertReason,
                    errorCount = nextErrorCount.coerceAtLeast(0),
                )

                val workerEventTs = extractTimestampEpochMs(wObj, nowEpochMs)
                val phase = wObj.stringField("phase")?.trim().orEmpty()
                if (phase.isNotEmpty() && phase != record.lastPhase) {
                    record = appendStep(
                        record = record,
                        timestampEpochMs = workerEventTs,
                        kind = WorkerStepKind.PHASE,
                        badge = appText.get(R.string.badge_phase),
                        text = phase,
                        isError = false,
                    ).copy(lastPhase = phase)
                }

                val stepsArray = wObj["steps"] as? JsonArray
                if (stepsArray != null) {
                    for (stepEl in stepsArray) {
                        val line = when (stepEl) {
                            is JsonPrimitive -> stepEl.contentOrNull?.trim().orEmpty()
                            is JsonObject -> (stepEl.stringField("text") ?: stepEl.stringField("summary") ?: stepEl.stringField("line"))?.trim().orEmpty()
                            else -> ""
                        }
                        if (line.isNotEmpty()) {
                            val stepObj = stepEl as? JsonObject
                            val stepTs = if (stepObj != null) extractTimestampEpochMs(stepObj, workerEventTs) else workerEventTs
                            val isErr = stepObj?.stringField("kind")?.equals("error", ignoreCase = true) == true ||
                                looksLikeError(line)
                            val badge = if (isErr) appText.get(R.string.badge_error) else appText.get(R.string.badge_tool)
                            val kind = if (isErr) WorkerStepKind.ERROR else WorkerStepKind.TOOL
                            record = appendStep(record, stepTs, kind, badge, line, isErr)
                                .copy(lastStepLine = line)
                        }
                    }
                } else {
                    val stepLine = (
                        wObj.stringField("stepLine")
                            ?: wObj.stringField("lastStep")
                            ?: wObj.stringField("summary")
                            ?: wObj.stringField("alertReason")
                        )?.trim().orEmpty()
                    if (stepLine.isNotEmpty() && stepLine != record.lastStepLine) {
                        val isErr = looksLikeError(stepLine) ||
                            nextAlertLevel.lowercase(Locale.US) in setOf("danger", "thrash", "error")
                        record = appendStep(
                            record = record,
                            timestampEpochMs = workerEventTs,
                            kind = if (isErr) WorkerStepKind.ERROR else WorkerStepKind.TOOL,
                            badge = if (isErr) appText.get(R.string.badge_error) else appText.get(R.string.badge_step),
                            text = stepLine,
                            isError = isErr,
                        ).copy(lastStepLine = stepLine)
                    }
                }

                updated[slotId] = record
            }
        }

        state = LiveWorkerFeedState(entriesBySlot = updated)
        return state
    }

    private fun applyAlertsUpdated(
        obj: JsonObject,
        nowEpochMs: Long,
    ): LiveWorkerFeedState {
        val changes = obj["changes"] as? JsonArray ?: return state
        val updated = state.entriesBySlot.toMutableMap()
        for (item in changes) {
            val cObj = item as? JsonObject ?: continue
            val slotId = cObj.stringField("slot") ?: cObj.intField("slot")?.toString() ?: continue
            val level = cObj.stringField("level").orEmpty()
            val reason = cObj.stringField("reason").orEmpty()
            val ticketId = cObj.stringField("ticketId").orEmpty()
            val prev = updated[slotId] ?: WorkerFeedRecord(slotId = slotId, ticketId = ticketId)
            val isErr = level.lowercase(Locale.US) in setOf("danger", "thrash", "thrashdanger", "error")
            var record = prev.copy(
                ticketId = ticketId.ifEmpty { prev.ticketId },
                alertLevel = level.ifEmpty { prev.alertLevel },
                alertReason = reason.ifEmpty { prev.alertReason },
            )
            if (reason.isNotBlank()) {
                val alertTs = extractTimestampEpochMs(cObj, nowEpochMs)
                record = appendStep(
                    record = record,
                    timestampEpochMs = alertTs,
                    kind = if (isErr) WorkerStepKind.ERROR else WorkerStepKind.ALERT,
                    badge = if (isErr) appText.get(R.string.badge_error) else appText.get(R.string.badge_signal),
                    text = reason,
                    isError = isErr,
                )
            }
            updated[slotId] = record
        }
        state = LiveWorkerFeedState(entriesBySlot = updated)
        return state
    }

    private fun appendStep(
        record: WorkerFeedRecord,
        timestampEpochMs: Long,
        kind: WorkerStepKind,
        badge: String,
        text: String,
        isError: Boolean,
    ): WorkerFeedRecord {
        val cleanText = text.trim().replace(Regex("\\s+"), " ")
        if (cleanText.isEmpty()) return record
        val entry = WorkerStepEntry(
            sequence = record.nextSequence,
            timestampEpochMs = timestampEpochMs,
            kind = kind,
            badge = badge,
            text = cleanText,
            isError = isError,
        )
        val combined = record.steps + entry
        val cap = maxStepsPerWorker.coerceAtLeast(1)
        val bounded = if (combined.size > cap) combined.subList(combined.size - cap, combined.size) else combined
        val nextScroll = if (record.scrollState.isPinnedToBottom) {
            WorkerScrollPinState(isPinnedToBottom = true, unreadCount = 0)
        } else {
            WorkerScrollPinState(
                isPinnedToBottom = false,
                unreadCount = record.scrollState.unreadCount + 1,
            )
        }
        return record.copy(
            steps = bounded,
            scrollState = nextScroll,
            nextSequence = record.nextSequence + 1L,
        )
    }

    private fun parseObject(raw: String): JsonObject? {
        if (raw.isBlank()) return null
        return runCatching { json.parseToJsonElement(raw).jsonObject }.getOrNull()
    }

    private fun JsonObject.stringField(name: String): String? =
        (this[name] as? JsonPrimitive)?.contentOrNull

    private fun JsonObject.intField(name: String): Int? =
        (this[name] as? JsonPrimitive)?.intOrNull

    private fun JsonObject.longField(name: String): Long? =
        (this[name] as? JsonPrimitive)?.longOrNull

    private fun extractTimestampEpochMs(obj: JsonObject, fallbackEpochMs: Long): Long {
        val numeric = obj.longField("timestampEpochMs")
            ?: obj.longField("tsEpochMs")
            ?: obj.longField("lastHeartbeatEpochMs")
        if (numeric != null && numeric > 0L) return numeric

        val iso = obj.stringField("timestampUtc")
            ?: obj.stringField("atUtc")
            ?: obj.stringField("timestamp")
            ?: obj.stringField("lastHeartbeatUtc")
            ?: obj.stringField("lastActivityUtc")
        if (!iso.isNullOrBlank()) {
            parseIsoEpochMs(iso)?.takeIf { it > 0L }?.let { return it }
        }
        return fallbackEpochMs
    }

    private fun parseIsoEpochMs(raw: String): Long? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        return runCatching { Instant.parse(trimmed).toEpochMilli() }.getOrNull()
            ?: runCatching { OffsetDateTime.parse(trimmed).toInstant().toEpochMilli() }.getOrNull()
    }

    private fun looksLikeError(text: String): Boolean {
        val lower = text.lowercase(Locale.US)
        return lower.contains("error") || lower.contains("failed") || lower.contains("exception") || lower.contains("thrash")
    }

    companion object {
        const val DEFAULT_MAX_STEPS_PER_WORKER = 120

        fun projectCards(
            snapshot: PortfolioSnapshot?,
            feedState: LiveWorkerFeedState,
            nowEpochMs: Long,
            appText: AppText,
            stopRequestedSlots: Set<String> = emptySet(),
            thresholds: WorkerStallThresholds = WorkerStallThresholds(),
            zoneId: ZoneId = ZoneId.systemDefault(),
        ): List<LiveWorkerCardState> {
            val workers = snapshot?.workers.orEmpty()
            return workers
                .sortedBy { it.slotId }
                .map { worker ->
                    toCardState(
                        worker = worker,
                        feed = feedState.entriesBySlot[worker.slotId],
                        nowEpochMs = nowEpochMs,
                        appText = appText,
                        stopRequestedSlots = stopRequestedSlots,
                        thresholds = thresholds,
                        zoneId = zoneId,
                    )
                }
        }

        private fun toCardState(
            worker: ActiveWorkerSnapshot,
            feed: WorkerFeedRecord?,
            nowEpochMs: Long,
            appText: AppText,
            stopRequestedSlots: Set<String>,
            thresholds: WorkerStallThresholds,
            zoneId: ZoneId,
        ): LiveWorkerCardState {
            val alertLevel = feed?.alertLevel.orEmpty()
            val alertReason = feed?.alertReason?.takeIf { it.isNotBlank() } ?: worker.lastStepLine
            val errorCount = feed?.errorCount ?: 0
            val health = WorkerHealthEvaluator.evaluate(
                lastHeartbeatEpochMs = worker.lastHeartbeatEpochMs,
                nowEpochMs = nowEpochMs,
                isStalledFlag = worker.isStalled,
                wireAlertLevel = alertLevel,
                wireAlertReason = alertReason,
                errorCount = errorCount,
                appText = appText,
                thresholds = thresholds,
            )
            val elapsedMs = (nowEpochMs - worker.startedAtEpochMs).coerceAtLeast(0L)
            val fallbackStepTs = worker.lastHeartbeatEpochMs.takeIf { it > 0L }
                ?: worker.startedAtEpochMs.takeIf { it > 0L }
                ?: nowEpochMs
            val rawSteps = if (feed != null && feed.steps.isNotEmpty()) {
                feed.steps
            } else {
                buildList {
                    if (worker.phase.isNotBlank()) {
                        add(
                            WorkerStepEntry(
                                sequence = 1L,
                                timestampEpochMs = fallbackStepTs,
                                kind = WorkerStepKind.PHASE,
                                badge = appText.get(R.string.badge_phase),
                                text = worker.phase,
                            ),
                        )
                    }
                    if (worker.lastStepLine.isNotBlank()) {
                        add(
                            WorkerStepEntry(
                                sequence = (size + 1).toLong(),
                                timestampEpochMs = fallbackStepTs,
                                kind = WorkerStepKind.NOTE,
                                badge = appText.get(R.string.badge_step),
                                text = worker.lastStepLine,
                            ),
                        )
                    }
                }
            }
            val formattedSteps = rawSteps.map { step ->
                step.copy(
                    timestampText = WorkerTimestampFormatter.formatTimestamp(
                        epochMs = step.timestampEpochMs,
                        referenceEpochMs = nowEpochMs,
                        zoneId = zoneId,
                    ),
                )
            }
            return LiveWorkerCardState(
                slotId = worker.slotId,
                projectKey = worker.projectKey,
                ticketId = worker.ticketId,
                ticketTitle = worker.ticketTitle.ifBlank { worker.ticketId },
                provider = worker.provider.ifBlank { appText.get(R.string.worker_provider_unknown) },
                model = worker.model.ifBlank { appText.get(R.string.worker_model_default) },
                phase = worker.phase.ifBlank { appText.get(R.string.worker_phase_running) },
                startedAtEpochMs = worker.startedAtEpochMs,
                lastHeartbeatEpochMs = worker.lastHeartbeatEpochMs,
                elapsedMs = elapsedMs,
                elapsedText = WorkerDurationFormatter.formatDuration(elapsedMs, appText),
                heartbeatAgeMs = health.heartbeatAgeMs,
                heartbeatAgeText = health.heartbeatAgeText,
                severity = health.severity,
                severityBadge = health.badge,
                alertReason = health.reason,
                errorCount = errorCount,
                steps = formattedSteps,
                scrollState = feed?.scrollState ?: WorkerScrollPinState(),
                stopAfterPassRequested = worker.slotId in stopRequestedSlots,
                startedAtText = WorkerTimestampFormatter.formatTimestamp(
                    epochMs = worker.startedAtEpochMs,
                    referenceEpochMs = nowEpochMs,
                    zoneId = zoneId,
                ),
            )
        }
    }
}
