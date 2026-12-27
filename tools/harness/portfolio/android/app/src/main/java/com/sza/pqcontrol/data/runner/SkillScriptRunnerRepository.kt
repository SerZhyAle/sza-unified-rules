package com.sza.pqcontrol.data.runner

import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.DoubleConfirmationProof
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.runner.ActiveRunnerExecution
import com.sza.pqcontrol.domain.runner.MAX_RUN_OUTPUT_LINES
import com.sza.pqcontrol.domain.runner.RUNNER_VERB_SCRIPTS_LIST
import com.sza.pqcontrol.domain.runner.RUNNER_VERB_SCRIPT_RUN
import com.sza.pqcontrol.domain.runner.RUNNER_VERB_SKILLS_LIST
import com.sza.pqcontrol.domain.runner.RUNNER_VERB_SKILL_RUN
import com.sza.pqcontrol.domain.runner.RunnerEntryKind
import com.sza.pqcontrol.domain.runner.RunnerExecutionStatus
import com.sza.pqcontrol.domain.runner.RunnerOutputLine
import com.sza.pqcontrol.domain.runner.RunnerParameterKind
import com.sza.pqcontrol.domain.runner.RunnerParameterSchema
import com.sza.pqcontrol.domain.runner.RunnerSafetyVerdict
import com.sza.pqcontrol.domain.runner.SkillOrScriptCatalogItem
import com.sza.pqcontrol.domain.runner.SkillScriptCatalogSnapshot
import com.sza.pqcontrol.domain.runner.SkillScriptSafetyPolicy
import com.sza.pqcontrol.domain.sessions.HighRiskGrantStatus
import com.sza.pqcontrol.domain.sessions.HighRiskRefusalInfo
import com.sza.pqcontrol.domain.sessions.RemoteSessionOpResult
import com.sza.pqcontrol.domain.sessions.RequiredGrantTier
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import java.time.Instant
import java.util.Locale
import java.util.UUID

/**
 * Repository over CANONR-1025's direct TLS bridge for the Guided Skill & Script Runner
 * (CANONR-1065 verbs: skills list, scripts list, skill run, script run).
 * Preserves cached catalog read-only while offline, enforces safety checks before network
 * dispatch, never self-widens High-Risk grants, and streams bounded ANSI-stripped output.
 */
class SkillScriptRunnerRepository(
    private val transport: SkillScriptRunnerTransport,
    private val maxOutputLines: Int = MAX_RUN_OUTPUT_LINES,
    private val maxRecentRuns: Int = DEFAULT_MAX_RECENT_RUNS,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val clockUtc: () -> String = { Instant.now().toString() },
    private val runIdFactory: () -> String = { "run-${UUID.randomUUID().toString().take(12)}" },
) {
    private val json = Json { ignoreUnknownKeys = true }
    private val lock = Any()
    private var nextLineNumber = 1L

    private val _catalog = MutableStateFlow(SkillScriptCatalogSnapshot())
    val catalog: StateFlow<SkillScriptCatalogSnapshot> = _catalog.asStateFlow()

    private val _activeRun = MutableStateFlow<ActiveRunnerExecution?>(null)
    val activeRun: StateFlow<ActiveRunnerExecution?> = _activeRun.asStateFlow()

    private val _recentRuns = MutableStateFlow<List<ActiveRunnerExecution>>(emptyList())
    val recentRuns: StateFlow<List<ActiveRunnerExecution>> = _recentRuns.asStateFlow()

    private val _highRiskGrantStatus = MutableStateFlow(HighRiskGrantStatus.UNKNOWN)
    val highRiskGrantStatus: StateFlow<HighRiskGrantStatus> = _highRiskGrantStatus.asStateFlow()

    private val _lastHighRiskRefusal = MutableStateFlow<HighRiskRefusalInfo?>(null)
    val lastHighRiskRefusal: StateFlow<HighRiskRefusalInfo?> = _lastHighRiskRefusal.asStateFlow()

    private var streamJob: Job? = null

    fun startObserving(scope: CoroutineScope) {
        if (streamJob?.isActive == true) return
        streamJob = scope.launch {
            transport.streamEvents.collect { event ->
                applyStreamEvent(event)
            }
        }
    }

    suspend fun refreshCatalog(
        projectKey: String? = null,
    ): RemoteSessionOpResult<SkillScriptCatalogSnapshot> {
        if (!transport.isOnline) {
            return RemoteSessionOpResult.Offline(
                reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = "Офлайн - показаны последние синхронизированные навыки и скрипты только для чтения.",
                desktopSessionPreserved = true,
            )
        }

        val args = buildMap {
            projectKey?.trim()?.takeIf { it.isNotEmpty() }?.let { put("project", it) }
        }

        var parsedSkills: List<SkillOrScriptCatalogItem>? = null
        var parsedScripts: List<SkillOrScriptCatalogItem>? = null
        var allowRawShellRemote = false
        var lastRequestId = ""

        when (val skillsOutcome = transport.sendCommand(RUNNER_VERB_SKILLS_LIST, args)) {
            is BridgeCommandOutcome.Done -> {
                lastRequestId = skillsOutcome.requestId
                val decoded = parseCatalogPayload(skillsOutcome.dataJson, RunnerEntryKind.SAFE_SKILL)
                if (decoded == null) {
                    return RemoteSessionOpResult.Failed("failed", 1, "Не удалось разобрать ответ каталога навыков.")
                }
                parsedSkills = decoded.items
                allowRawShellRemote = allowRawShellRemote || decoded.allowRawShellRemote
            }

            else -> return mapOutcomeError(RUNNER_VERB_SKILLS_LIST, skillsOutcome)
        }

        when (val scriptsOutcome = transport.sendCommand(RUNNER_VERB_SCRIPTS_LIST, args)) {
            is BridgeCommandOutcome.Done -> {
                lastRequestId = scriptsOutcome.requestId
                val decoded = parseCatalogPayload(scriptsOutcome.dataJson, RunnerEntryKind.PROJECT_SCRIPT)
                if (decoded == null) {
                    return RemoteSessionOpResult.Failed("failed", 1, "Не удалось разобрать ответ каталога скриптов.")
                }
                parsedScripts = decoded.items
                allowRawShellRemote = allowRawShellRemote || decoded.allowRawShellRemote
            }

            else -> return mapOutcomeError(RUNNER_VERB_SCRIPTS_LIST, scriptsOutcome)
        }

        val snapshot = SkillScriptCatalogSnapshot(
            skills = parsedSkills.orEmpty(),
            scripts = parsedScripts.orEmpty(),
            allowRawShellRemote = allowRawShellRemote,
            fetchedAtEpochMs = clockMs(),
        )
        _catalog.value = snapshot
        return RemoteSessionOpResult.Success(snapshot, lastRequestId)
    }

    suspend fun executeItem(
        item: SkillOrScriptCatalogItem,
        projectKey: String,
        ticketId: String,
        parameterValues: Map<String, String>,
        doubleConfirmation: DoubleConfirmationProof? = null,
    ): RemoteSessionOpResult<ActiveRunnerExecution> {
        val paramError = SkillScriptSafetyPolicy.validateParameters(item, projectKey, ticketId, parameterValues)
        if (paramError != null) {
            return RemoteSessionOpResult.InvalidInput(paramError)
        }

        val verb = if (item.kind == RunnerEntryKind.SAFE_SKILL) RUNNER_VERB_SKILL_RUN else RUNNER_VERB_SCRIPT_RUN
        val wireArgs = buildWireArgs(item, projectKey, ticketId, parameterValues, doubleConfirmation)

        when (val verdict = SkillScriptSafetyPolicy.validateRunRequest(item, _catalog.value, wireArgs)) {
            RunnerSafetyVerdict.Allowed -> Unit
            is RunnerSafetyVerdict.RefusedOneWayRelease ->
                return RemoteSessionOpResult.InvalidInput("Отклонено: односторонние публичные релизы заблокированы (${verdict.reason}).")

            is RunnerSafetyVerdict.RefusedArbitraryShell ->
                return RemoteSessionOpResult.InvalidInput("Отклонено: произвольные команды оболочки отключены по умолчанию (${verdict.reason}).")

            is RunnerSafetyVerdict.RefusedUndiscoveredTarget ->
                return RemoteSessionOpResult.InvalidInput("Отклонено: '${item.id}' отсутствует в загруженном каталоге (${verdict.reason}).")

            is RunnerSafetyVerdict.RefusedInvalidInput ->
                return RemoteSessionOpResult.InvalidInput(verdict.reason)
        }

        if (SkillScriptSafetyPolicy.isHighImpact(item, wireArgs)) {
            val confirmError = SkillScriptSafetyPolicy.validateDoubleConfirmation(
                targetId = item.id,
                proof = doubleConfirmation,
                issuedAtEpochMs = clockMs(),
            )
            if (confirmError != null) {
                return RemoteSessionOpResult.InvalidInput(
                    "Для '${item.id}' требуется двойное подтверждение ($confirmError).",
                )
            }
        }

        if (!transport.isOnline) {
            return RemoteSessionOpResult.Offline(
                reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = "Офлайн - переподключитесь для запуска '${item.displayName}'.",
                desktopSessionPreserved = true,
            )
        }

        val outcome = transport.sendCommand(verb, wireArgs, doubleConfirmation)
        return when (outcome) {
            is BridgeCommandOutcome.Done -> {
                markHighRiskGranted()
                val execution = parseExecutionResult(
                    item = item,
                    projectKey = projectKey.trim(),
                    rawJson = outcome.dataJson,
                    reason = outcome.reason,
                )
                recordExecution(execution)
                RemoteSessionOpResult.Success(execution, outcome.requestId)
            }

            else -> mapOutcomeError(verb, outcome)
        }
    }

    fun applyStreamEvent(event: WireStreamEvent): ActiveRunnerExecution? {
        val typeLower = event.eventType.trim().lowercase(Locale.US)
        val isRunnerEvent = typeLower.startsWith("skill.") ||
            typeLower.startsWith("script.") ||
            typeLower.startsWith("runner.") ||
            typeLower == "terminal.chunk" ||
            typeLower == "terminal.output"
        if (!isRunnerEvent) return null

        val obj = runCatching {
            if (event.dataJson.isBlank()) null else json.parseToJsonElement(event.dataJson) as? JsonObject
        }.getOrNull()

        synchronized(lock) {
            val current = _activeRun.value ?: return null
            val eventRunId = obj?.stringField("runId") ?: obj?.stringField("id") ?: event.entityId
            val eventSessionId = obj?.stringField("sessionId")
            val matchesRun = !eventRunId.isNullOrBlank() && eventRunId == current.runId
            val matchesSession = !current.sessionId.isNullOrBlank() &&
                ((!eventSessionId.isNullOrBlank() && eventSessionId == current.sessionId) ||
                    (!event.entityId.isNullOrBlank() && event.entityId == current.sessionId))
            if (!matchesRun && !matchesSession) return null

            val timestamp = event.timestampUtc.ifBlank { clockUtc() }
            val statusRaw = obj?.stringField("status") ?: obj?.stringField("state")
            val awaitingPc = obj?.boolField("awaitingPcConfirm") == true ||
                obj?.boolField("askOnPc") == true ||
                typeLower.contains("awaiting")
            val nextStatus = resolveExecutionStatus(typeLower, statusRaw, awaitingPc, current.status)
            val nextMessage = obj?.stringField("message")
                ?: obj?.stringField("reason")
                ?: current.statusMessage
            val nextExitCode = obj?.intField("exitCode") ?: current.exitCode
            val nextSessionId = eventSessionId?.takeIf { it.isNotBlank() } ?: current.sessionId

            val incomingText = extractOutputText(obj)
            val (mergedLines, dropped) = if (incomingText.isNotEmpty()) {
                appendOutputLinesLocked(current.outputLines, current.droppedLineCount, incomingText, event.seq, timestamp)
            } else {
                current.outputLines to current.droppedLineCount
            }

            val updated = current.copy(
                status = nextStatus,
                statusMessage = nextMessage,
                sessionId = nextSessionId,
                exitCode = nextExitCode,
                updatedAtUtc = timestamp,
                outputLines = mergedLines,
                droppedLineCount = dropped,
                awaitingPcConfirm = nextStatus == RunnerExecutionStatus.AWAITING_PC_CONFIRM,
            )
            _activeRun.value = updated
            upsertRecentLocked(updated)
            return updated
        }
    }

    fun buildWireArgs(
        item: SkillOrScriptCatalogItem,
        projectKey: String,
        ticketId: String,
        parameterValues: Map<String, String>,
        doubleConfirmation: DoubleConfirmationProof?,
    ): Map<String, String> = buildMap {
        val targetKey = if (item.kind == RunnerEntryKind.SAFE_SKILL) "skill" else "preset"
        put(targetKey, item.id.trim())
        projectKey.trim().takeIf { it.isNotEmpty() }?.let { put("project", it) }
        val paramsJson = SkillScriptSafetyPolicy.buildParamsJson(item, ticketId, parameterValues)
        if (!paramsJson.isNullOrBlank()) {
            put("params", paramsJson)
        }
        if (doubleConfirmation != null) {
            put("confirm-first", doubleConfirmation.firstId)
            put("confirm-second", doubleConfirmation.secondId)
        }
    }

    private data class DecodedCatalog(
        val items: List<SkillOrScriptCatalogItem>,
        val allowRawShellRemote: Boolean,
    )

    private fun parseCatalogPayload(rawJson: String?, kind: RunnerEntryKind): DecodedCatalog? {
        if (rawJson.isNullOrBlank()) return null
        val root = runCatching { json.parseToJsonElement(rawJson) }.getOrNull() ?: return null
        val obj = root as? JsonObject
        val allowRawShell = obj?.boolField("allowRawShellRemote") == true
        val arrayElement: JsonArray = when {
            root is JsonArray -> root
            obj != null -> {
                val arrayKey = if (kind == RunnerEntryKind.SAFE_SKILL) {
                    listOf("skills", "items")
                } else {
                    listOf("scripts", "presets", "items")
                }
                arrayKey.firstNotNullOfOrNull { key -> obj[key] as? JsonArray } ?: JsonArray(emptyList())
            }

            else -> return null
        }

        val items = mutableListOf<SkillOrScriptCatalogItem>()
        for (entry in arrayElement) {
            val itemObj = entry as? JsonObject ?: continue
            val id = itemObj.stringField("id")
                ?: itemObj.stringField("name")
                ?: itemObj.stringField("skill")
                ?: itemObj.stringField("preset")
                ?: continue
            val cleanId = id.trim()
            if (cleanId.isEmpty()) continue
            val displayName = itemObj.stringField("displayName")
                ?: itemObj.stringField("title")
                ?: itemObj.stringField("label")
                ?: cleanId
            val description = itemObj.stringField("description")
                ?: itemObj.stringField("summary")
                ?: ""
            val category = itemObj.stringField("category")
                ?: if (kind == RunnerEntryKind.SAFE_SKILL) "Навык" else "Скрипт"
            val projectKey = itemObj.stringField("project")
                ?: itemObj.stringField("projectKey")
            val explicitHighImpact = itemObj.boolField("requiresDoubleConfirmation") == true ||
                itemObj.boolField("requiresDoubleConfirm") == true ||
                itemObj.boolField("highImpact") == true
            val explicitOneWayRelease = itemObj.boolField("isOneWayRelease") == true ||
                itemObj.boolField("oneWayRelease") == true ||
                itemObj.boolField("forbiddenRelease") == true
            val requiresPcConfirm = itemObj.boolField("requiresPcConfirm")
                ?: itemObj.boolField("confirmOnPc")
                ?: (kind == RunnerEntryKind.PROJECT_SCRIPT)
            val impact = SkillScriptSafetyPolicy.classifyImpact(
                id = cleanId,
                explicitHighImpact = explicitHighImpact,
                explicitOneWayRelease = explicitOneWayRelease,
                description = description,
            )
            val parameters = parseParameterSchemas(itemObj)
            items.add(
                SkillOrScriptCatalogItem(
                    id = cleanId,
                    kind = kind,
                    displayName = displayName,
                    description = description,
                    category = category,
                    projectKey = projectKey?.takeIf { it.isNotBlank() },
                    parameters = parameters,
                    requiresDoubleConfirmation = explicitHighImpact || impact == com.sza.pqcontrol.domain.runner.RunnerImpactLevel.HIGH_IMPACT,
                    requiresPcConfirm = requiresPcConfirm,
                    isOneWayRelease = explicitOneWayRelease || impact == com.sza.pqcontrol.domain.runner.RunnerImpactLevel.FORBIDDEN_ONE_WAY_RELEASE,
                    impactLevel = impact,
                ),
            )
        }
        return DecodedCatalog(items = items, allowRawShellRemote = allowRawShell)
    }

    private fun parseParameterSchemas(itemObj: JsonObject): List<RunnerParameterSchema> {
        val rawParams = itemObj["parameters"] ?: itemObj["params"] ?: itemObj["args"] ?: return emptyList()
        val array = rawParams as? JsonArray ?: return emptyList()
        val result = mutableListOf<RunnerParameterSchema>()
        for (el in array) {
            val pObj = el as? JsonObject ?: continue
            val name = pObj.stringField("name") ?: pObj.stringField("key") ?: continue
            val cleanName = name.trim()
            if (cleanName.isEmpty()) continue
            val label = pObj.stringField("label") ?: pObj.stringField("title") ?: cleanName
            val rawKind = pObj.stringField("kind") ?: pObj.stringField("type") ?: cleanName
            val kind = RunnerParameterKind.fromWire(rawKind)
            val required = pObj.boolField("required") == true
            val defaultValue = pObj.stringField("default") ?: pObj.stringField("defaultValue") ?: ""
            val optionsArray = (pObj["options"] ?: pObj["values"]) as? JsonArray
            val options = optionsArray
                ?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull?.trim()?.takeIf(String::isNotEmpty) }
                .orEmpty()
            val description = pObj.stringField("description") ?: ""
            result.add(
                RunnerParameterSchema(
                    name = cleanName,
                    label = label,
                    kind = kind,
                    required = required,
                    defaultValue = defaultValue,
                    options = options,
                    description = description,
                ),
            )
        }
        return result
    }

    private fun parseExecutionResult(
        item: SkillOrScriptCatalogItem,
        projectKey: String,
        rawJson: String?,
        reason: String,
    ): ActiveRunnerExecution {
        val nowUtc = clockUtc()
        val obj = runCatching {
            if (rawJson.isNullOrBlank()) null else json.parseToJsonElement(rawJson) as? JsonObject
        }.getOrNull()

        val runId = obj?.stringField("runId")
            ?: obj?.stringField("id")
            ?: runIdFactory()
        val sessionId = obj?.stringField("sessionId")?.takeIf { it.isNotBlank() }
        val statusRaw = obj?.stringField("status") ?: obj?.stringField("state") ?: reason
        val awaitingPc = obj?.boolField("awaitingPcConfirm") == true ||
            obj?.boolField("askOnPc") == true ||
            statusRaw.contains("ask-on-pc", ignoreCase = true) ||
            statusRaw.contains("awaiting", ignoreCase = true)
        val status = resolveExecutionStatus("", statusRaw, awaitingPc, RunnerExecutionStatus.RUNNING)
        val message = obj?.stringField("message")
            ?: obj?.stringField("reason")
            ?: if (awaitingPc) "Ожидание подтверждения на ПК." else "Запущено: ${item.displayName}."
        val exitCode = obj?.intField("exitCode")
        val initialOutput = extractOutputText(obj)

        return synchronized(lock) {
            val (lines, dropped) = if (initialOutput.isNotEmpty()) {
                appendOutputLinesLocked(emptyList(), 0L, initialOutput, 0L, nowUtc)
            } else {
                emptyList<RunnerOutputLine>() to 0L
            }
            ActiveRunnerExecution(
                runId = runId,
                itemId = item.id,
                itemTitle = item.displayName,
                kind = item.kind,
                projectKey = projectKey.ifEmpty { item.projectKey.orEmpty() },
                status = status,
                statusMessage = message,
                sessionId = sessionId,
                exitCode = exitCode,
                startedAtUtc = nowUtc,
                updatedAtUtc = nowUtc,
                outputLines = lines,
                droppedLineCount = dropped,
                awaitingPcConfirm = status == RunnerExecutionStatus.AWAITING_PC_CONFIRM,
            )
        }
    }

    private fun recordExecution(execution: ActiveRunnerExecution) {
        synchronized(lock) {
            _activeRun.value = execution
            upsertRecentLocked(execution)
        }
    }

    private fun upsertRecentLocked(execution: ActiveRunnerExecution) {
        val updated = (_recentRuns.value.filterNot { it.runId == execution.runId } + execution)
            .sortedByDescending { it.updatedAtUtc }
            .take(maxRecentRuns)
        _recentRuns.value = updated
    }

    private fun appendOutputLinesLocked(
        existing: List<RunnerOutputLine>,
        droppedSoFar: Long,
        rawText: String,
        seq: Long,
        timestampUtc: String,
    ): Pair<List<RunnerOutputLine>, Long> {
        val cleaned = SkillScriptSafetyPolicy.stripAnsi(rawText)
        if (cleaned.isBlank()) {
            return existing to droppedSoFar
        }
        val splitLines = cleaned.split('\n')
        val buffer = existing.toMutableList()
        var dropped = droppedSoFar
        for (line in splitLines) {
            if (line.isEmpty()) continue
            buffer.add(
                RunnerOutputLine(
                    lineNumber = nextLineNumber++,
                    seq = seq,
                    text = line,
                    timestampUtc = timestampUtc,
                ),
            )
        }
        if (buffer.size > maxOutputLines) {
            val overflow = buffer.size - maxOutputLines
            repeat(overflow) { buffer.removeAt(0) }
            dropped += overflow.toLong()
        }
        return buffer to dropped
    }

    private fun extractOutputText(obj: JsonObject?): String {
        if (obj == null) return ""
        obj.stringField("output")?.let { return it }
        obj.stringField("text")?.let { return it }
        obj.stringField("line")?.let { return it }
        val linesArray = obj["lines"] as? JsonArray
        if (linesArray != null) {
            return linesArray.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.joinToString("\n")
        }
        return ""
    }

    private fun resolveExecutionStatus(
        eventTypeLower: String,
        statusRaw: String?,
        awaitingPcConfirm: Boolean,
        fallback: RunnerExecutionStatus,
    ): RunnerExecutionStatus {
        if (awaitingPcConfirm) return RunnerExecutionStatus.AWAITING_PC_CONFIRM
        val raw = statusRaw?.trim()?.lowercase(Locale.US).orEmpty()
        return when {
            raw == "queued" || raw == "pending" || eventTypeLower.endsWith(".queued") -> RunnerExecutionStatus.QUEUED
            raw.contains("awaiting") || raw == "ask-on-pc" -> RunnerExecutionStatus.AWAITING_PC_CONFIRM
            raw == "console-opened" || raw == "console_opened" -> RunnerExecutionStatus.CONSOLE_OPENED
            raw == "succeeded" || raw == "done" || raw == "completed" || raw == "ok" || eventTypeLower.endsWith(".succeeded") || eventTypeLower.endsWith(".completed") ->
                RunnerExecutionStatus.SUCCEEDED

            raw == "refused" || raw == "denied" || raw == "blocked" || eventTypeLower.endsWith(".refused") ->
                RunnerExecutionStatus.REFUSED

            raw == "failed" || raw == "error" || eventTypeLower.endsWith(".failed") ->
                RunnerExecutionStatus.FAILED

            raw == "running" || raw == "started" || raw == "active" || eventTypeLower.endsWith(".started") ->
                RunnerExecutionStatus.RUNNING

            else -> fallback
        }
    }

    private fun markHighRiskGranted() {
        _highRiskGrantStatus.value = HighRiskGrantStatus.GRANTED
        _lastHighRiskRefusal.value = null
    }

    private fun mapOutcomeError(
        verb: String,
        outcome: BridgeCommandOutcome,
    ): RemoteSessionOpResult<Nothing> = when (outcome) {
        is BridgeCommandOutcome.MissingGrant -> {
            val isHighRisk = verb == RUNNER_VERB_SKILL_RUN || verb == RUNNER_VERB_SCRIPT_RUN
            val refusal = HighRiskRefusalInfo(
                verb = verb,
                reason = outcome.reason,
                httpEquivalentCode = outcome.httpEquivalentCode,
                requiredTier = if (isHighRisk) RequiredGrantTier.HIGH_RISK else RequiredGrantTier.READ_ONLY,
                requiresPcGrant = true,
                userGuidance = if (isHighRisk) {
                    "Для '$verb' нет разрешения High-Risk Control. Свяжите телефон заново, переключите режим доступа на ПК на Личный или выдайте разрешение в PQShell External Control на ПК."
                } else {
                    "Для '$verb' нет разрешения. Свяжите телефон заново, переключите режим доступа на ПК на Личный или проверьте права в PQShell External Control на ПК."
                },
                canSelfWiden = false,
            )
            if (isHighRisk) {
                _highRiskGrantStatus.value = HighRiskGrantStatus.MISSING_GRANT
                _lastHighRiskRefusal.value = refusal
            }
            RemoteSessionOpResult.HighRiskGrantRequired(refusal)
        }

        is BridgeCommandOutcome.AuthRejected -> {
            _highRiskGrantStatus.value = HighRiskGrantStatus.AUTH_REJECTED
            RemoteSessionOpResult.AuthRejected(
                kind = outcome.kind,
                reason = outcome.reason,
                httpEquivalentCode = outcome.httpEquivalentCode,
            )
        }

        is BridgeCommandOutcome.Offline -> {
            RemoteSessionOpResult.Offline(
                reason = outcome.reason,
                detail = outcome.detail,
                desktopSessionPreserved = true,
            )
        }

        is BridgeCommandOutcome.BridgeError -> {
            RemoteSessionOpResult.Failed(
                outcome = outcome.outcome,
                exitCode = outcome.exitCode,
                reason = outcome.reason,
            )
        }

        is BridgeCommandOutcome.Done -> {
            RemoteSessionOpResult.Failed("failed", 1, "Неожиданный успешный ответ без данных.")
        }
    }

    private fun JsonObject.stringField(key: String): String? =
        (this[key] as? JsonPrimitive)?.contentOrNull

    private fun JsonObject.boolField(key: String): Boolean? =
        (this[key] as? JsonPrimitive)?.booleanOrNull

    private fun JsonObject.intField(key: String): Int? =
        (this[key] as? JsonPrimitive)?.intOrNull

    private companion object {
        const val DEFAULT_MAX_RECENT_RUNS = 20
    }
}
