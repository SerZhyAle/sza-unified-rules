package com.sza.pqcontrol.domain.runner

import com.sza.pqcontrol.data.runner.SkillScriptRunnerRepository
import com.sza.pqcontrol.domain.sessions.RemoteSessionOpResult
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.util.Locale
import java.util.UUID

object GuidedRunnerCatalogProjector {
    fun filterAndGroup(
        catalog: SkillScriptCatalogSnapshot,
        filter: RunnerFilter,
        projectFilterKey: String?,
        searchQuery: String,
    ): GroupedRunnerCatalog {
        val normProject = projectFilterKey?.trim().orEmpty()
        val normQuery = searchQuery.trim().lowercase(Locale.US)

        fun matchesQuery(item: SkillOrScriptCatalogItem): Boolean {
            if (normQuery.isEmpty()) return true
            return item.id.lowercase(Locale.US).contains(normQuery) ||
                item.displayName.lowercase(Locale.US).contains(normQuery) ||
                item.description.lowercase(Locale.US).contains(normQuery) ||
                item.category.lowercase(Locale.US).contains(normQuery) ||
                item.projectKey.orEmpty().lowercase(Locale.US).contains(normQuery)
        }

        fun matchesProject(item: SkillOrScriptCatalogItem): Boolean {
            if (filter != RunnerFilter.CURRENT_PROJECT || normProject.isEmpty()) return true
            return item.projectKey.isNullOrBlank() || item.projectKey.equals(normProject, ignoreCase = true)
        }

        val skills = if (filter == RunnerFilter.SCRIPTS_ONLY) {
            emptyList()
        } else {
            catalog.skills
                .filter { matchesProject(it) && matchesQuery(it) }
                .sortedWith(compareBy<SkillOrScriptCatalogItem> { it.impactLevel == RunnerImpactLevel.FORBIDDEN_ONE_WAY_RELEASE }.thenBy { it.displayName.lowercase(Locale.US) })
        }

        val scripts = if (filter == RunnerFilter.SKILLS_ONLY) {
            emptyList()
        } else {
            catalog.scripts
                .filter { matchesProject(it) && matchesQuery(it) }
                .sortedWith(compareBy<SkillOrScriptCatalogItem> { it.impactLevel == RunnerImpactLevel.FORBIDDEN_ONE_WAY_RELEASE }.thenBy { it.displayName.lowercase(Locale.US) })
        }

        return GroupedRunnerCatalog(safeSkills = skills, projectScripts = scripts)
    }
}

class SkillScriptRunnerController(
    private val repository: SkillScriptRunnerRepository,
    private val isOnlineProvider: () -> Boolean,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val idFactory: () -> String = { UUID.randomUUID().toString() },
) {
    private val _state = MutableStateFlow(GuidedRunnerPanelState())
    val state: StateFlow<GuidedRunnerPanelState> = _state.asStateFlow()

    private var defaultTicketId: String? = null

    fun observeRepository(scope: CoroutineScope) {
        scope.launch {
            repository.catalog.collect { snapshot ->
                _state.update { it.copy(catalog = snapshot) }
            }
        }
        scope.launch {
            repository.activeRun.collect { run ->
                _state.update { it.copy(activeRun = run) }
            }
        }
        scope.launch {
            repository.recentRuns.collect { runs ->
                _state.update { it.copy(recentRuns = runs) }
            }
        }
        scope.launch {
            repository.highRiskGrantStatus.collect { status ->
                _state.update { it.copy(highRiskGrantStatus = status) }
            }
        }
        scope.launch {
            repository.lastHighRiskRefusal.collect { refusal ->
                _state.update { it.copy(lastHighRiskRefusal = refusal) }
            }
        }
    }

    fun openRunner(projectKey: String? = null, ticketId: String? = null) {
        val cleanProject = projectKey?.trim()?.takeIf { it.isNotEmpty() }
        defaultTicketId = ticketId?.trim()?.takeIf { it.isNotEmpty() }
        _state.update { current ->
            current.copy(
                isOpen = true,
                projectFilterKey = cleanProject ?: current.projectFilterKey,
                feedback = null,
            )
        }
    }

    fun closeRunner() {
        _state.update { current ->
            current.copy(
                isOpen = false,
                selectedDraft = null,
                doubleConfirmStep = RunnerDoubleConfirmStep.Idle,
            )
        }
    }

    fun setFilter(filter: RunnerFilter) {
        _state.update { it.copy(filter = filter) }
    }

    fun setProjectFilter(projectKey: String?) {
        _state.update { it.copy(projectFilterKey = projectKey?.trim()?.takeIf(String::isNotEmpty)) }
    }

    fun updateSearchQuery(query: String) {
        _state.update { it.copy(searchQuery = query) }
    }

    suspend fun refreshCatalog() {
        if (!isOnlineProvider()) {
            _state.update {
                it.copy(
                    isRefreshing = false,
                    feedback = RunnerUiFeedback(
                        message = "Офлайн - каталог доступен только для чтения. Переподключитесь для обновления навыков и скриптов.",
                        tone = RunnerFeedbackTone.WARNING,
                    ),
                )
            }
            return
        }
        val projectKey = _state.value.projectFilterKey
        _state.update { it.copy(isRefreshing = true, feedback = null) }
        when (val result = repository.refreshCatalog(projectKey)) {
            is RemoteSessionOpResult.Success -> {
                _state.update { current ->
                    current.copy(
                        isRefreshing = false,
                        catalog = result.data,
                        feedback = RunnerUiFeedback(
                            message = "Загружено навыков: ${result.data.skills.size}, скриптов проекта: ${result.data.scripts.size}.",
                            tone = RunnerFeedbackTone.INFO,
                        ),
                    )
                }
            }

            is RemoteSessionOpResult.HighRiskGrantRequired -> {
                _state.update { current ->
                    current.copy(
                        isRefreshing = false,
                        feedback = RunnerUiFeedback(result.refusal.userGuidance, RunnerFeedbackTone.ERROR),
                    )
                }
            }

            is RemoteSessionOpResult.AuthRejected -> {
                _state.update { current ->
                    current.copy(
                        isRefreshing = false,
                        feedback = RunnerUiFeedback(result.reason, RunnerFeedbackTone.ERROR),
                    )
                }
            }

            is RemoteSessionOpResult.Offline -> {
                _state.update { current ->
                    current.copy(
                        isRefreshing = false,
                        feedback = RunnerUiFeedback(
                            message = result.detail ?: "Офлайн - показан последний синхронизированный каталог только для чтения.",
                            tone = RunnerFeedbackTone.WARNING,
                        ),
                    )
                }
            }

            is RemoteSessionOpResult.InvalidInput -> {
                _state.update { current ->
                    current.copy(
                        isRefreshing = false,
                        feedback = RunnerUiFeedback(result.reason, RunnerFeedbackTone.ERROR),
                    )
                }
            }

            is RemoteSessionOpResult.Failed -> {
                _state.update { current ->
                    current.copy(
                        isRefreshing = false,
                        feedback = RunnerUiFeedback(result.reason, RunnerFeedbackTone.ERROR),
                    )
                }
            }
        }
    }

    fun selectItemForConfigure(
        item: SkillOrScriptCatalogItem,
        defaultProjectKey: String? = null,
        defaultTicketId: String? = this.defaultTicketId,
    ) {
        val initialProject = item.projectKey?.takeIf { it.isNotBlank() }
            ?: defaultProjectKey?.trim()?.takeIf { it.isNotEmpty() }
            ?: _state.value.projectFilterKey.orEmpty()
        val initialTicket = defaultTicketId?.trim().orEmpty()
        val defaults = buildMap {
            for (schema in item.parameters) {
                if (schema.kind == RunnerParameterKind.PROJECT && initialProject.isNotEmpty()) {
                    put(schema.name, initialProject)
                } else if (schema.kind == RunnerParameterKind.TICKET && initialTicket.isNotEmpty()) {
                    put(schema.name, initialTicket)
                } else if (schema.defaultValue.isNotEmpty()) {
                    put(schema.name, schema.defaultValue)
                } else if (schema.kind == RunnerParameterKind.BOOLEAN) {
                    put(schema.name, "false")
                } else if (schema.kind == RunnerParameterKind.ENUM && schema.options.isNotEmpty() && schema.required) {
                    put(schema.name, schema.options.first())
                }
            }
        }
        _state.update { current ->
            current.copy(
                selectedDraft = RunnerLaunchDraft(
                    item = item,
                    selectedProjectKey = initialProject,
                    selectedTicketId = initialTicket,
                    parameterValues = defaults,
                    validationError = null,
                    isSubmitting = false,
                ),
                doubleConfirmStep = RunnerDoubleConfirmStep.Idle,
            )
        }
    }

    fun dismissConfigureSheet() {
        _state.update { it.copy(selectedDraft = null) }
    }

    fun updateDraftProject(projectKey: String) {
        _state.update { current ->
            val draft = current.selectedDraft ?: return@update current
            val nextParams = draft.parameterValues.toMutableMap()
            draft.item.parameters.filter { it.kind == RunnerParameterKind.PROJECT }.forEach { schema ->
                nextParams[schema.name] = projectKey
            }
            current.copy(
                selectedDraft = draft.copy(
                    selectedProjectKey = projectKey,
                    parameterValues = nextParams,
                    validationError = null,
                ),
            )
        }
    }

    fun updateDraftTicket(ticketId: String) {
        _state.update { current ->
            val draft = current.selectedDraft ?: return@update current
            val nextParams = draft.parameterValues.toMutableMap()
            draft.item.parameters.filter { it.kind == RunnerParameterKind.TICKET }.forEach { schema ->
                nextParams[schema.name] = ticketId
            }
            current.copy(
                selectedDraft = draft.copy(
                    selectedTicketId = ticketId,
                    parameterValues = nextParams,
                    validationError = null,
                ),
            )
        }
    }

    fun updateDraftParameter(name: String, value: String) {
        _state.update { current ->
            val draft = current.selectedDraft ?: return@update current
            val nextParams = draft.parameterValues.toMutableMap()
            nextParams[name] = value
            current.copy(
                selectedDraft = draft.copy(
                    parameterValues = nextParams,
                    validationError = null,
                ),
            )
        }
    }

    suspend fun submitDraft(): RemoteSessionOpResult<ActiveRunnerExecution>? {
        val snapshot = _state.value
        val draft = snapshot.selectedDraft ?: return null

        val paramError = SkillScriptSafetyPolicy.validateParameters(
            item = draft.item,
            projectKey = draft.selectedProjectKey,
            ticketId = draft.selectedTicketId,
            values = draft.parameterValues,
        )
        if (paramError != null) {
            _state.update { it.copy(selectedDraft = draft.copy(validationError = paramError)) }
            return RemoteSessionOpResult.InvalidInput(paramError)
        }

        val wireArgs = repository.buildWireArgs(
            item = draft.item,
            projectKey = draft.selectedProjectKey,
            ticketId = draft.selectedTicketId,
            parameterValues = draft.parameterValues,
            doubleConfirmation = null,
        )
        when (val verdict = SkillScriptSafetyPolicy.validateRunRequest(draft.item, snapshot.catalog, wireArgs)) {
            RunnerSafetyVerdict.Allowed -> Unit
            is RunnerSafetyVerdict.RefusedOneWayRelease -> {
                val msg = "Заблокировано: односторонние публичные релизы всегда запрещены (${verdict.reason})."
                _state.update {
                    it.copy(
                        selectedDraft = draft.copy(validationError = msg),
                        feedback = RunnerUiFeedback(msg, RunnerFeedbackTone.ERROR),
                    )
                }
                return RemoteSessionOpResult.InvalidInput(msg)
            }

            is RunnerSafetyVerdict.RefusedArbitraryShell -> {
                val msg = "Заблокировано: произвольные команды оболочки отключены по умолчанию (${verdict.reason})."
                _state.update {
                    it.copy(
                        selectedDraft = draft.copy(validationError = msg),
                        feedback = RunnerUiFeedback(msg, RunnerFeedbackTone.ERROR),
                    )
                }
                return RemoteSessionOpResult.InvalidInput(msg)
            }

            is RunnerSafetyVerdict.RefusedUndiscoveredTarget -> {
                val msg = "Заблокировано: '${draft.item.id}' отсутствует в загруженном каталоге (${verdict.reason})."
                _state.update {
                    it.copy(
                        selectedDraft = draft.copy(validationError = msg),
                        feedback = RunnerUiFeedback(msg, RunnerFeedbackTone.ERROR),
                    )
                }
                return RemoteSessionOpResult.InvalidInput(msg)
            }

            is RunnerSafetyVerdict.RefusedInvalidInput -> {
                _state.update { it.copy(selectedDraft = draft.copy(validationError = verdict.reason)) }
                return RemoteSessionOpResult.InvalidInput(verdict.reason)
            }
        }

        if (!isOnlineProvider()) {
            val msg = "Офлайн - каталог доступен только для чтения. Переподключитесь для запуска навыков и скриптов."
            _state.update {
                it.copy(
                    selectedDraft = draft.copy(validationError = msg),
                    feedback = RunnerUiFeedback(msg, RunnerFeedbackTone.WARNING),
                )
            }
            return RemoteSessionOpResult.Offline(
                reason = com.sza.pqcontrol.domain.model.OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = msg,
                desktopSessionPreserved = true,
            )
        }

        if (SkillScriptSafetyPolicy.isHighImpact(draft.item, wireArgs)) {
            val actionLabel = if (draft.item.kind == RunnerEntryKind.SAFE_SKILL) {
                "Запуск навыка высокого риска"
            } else {
                "Запуск скрипта высокого риска"
            }
            val summary = formatParameterSummary(draft)
            _state.update { current ->
                current.copy(
                    doubleConfirmStep = RunnerDoubleConfirmStep.AwaitingFirstConfirm(
                        item = draft.item,
                        actionLabel = actionLabel,
                        targetId = draft.item.id,
                        projectKey = draft.selectedProjectKey.trim(),
                        parameterSummary = summary,
                        wireArgs = wireArgs,
                    ),
                )
            }
            return null
        }

        return executeDraftNow(draft, doubleConfirmation = null)
    }

    fun confirmDoubleStepOne() {
        _state.update { current ->
            val step = current.doubleConfirmStep as? RunnerDoubleConfirmStep.AwaitingFirstConfirm ?: return@update current
            current.copy(
                doubleConfirmStep = RunnerDoubleConfirmStep.AwaitingSecondConfirm(
                    item = step.item,
                    actionLabel = step.actionLabel,
                    targetId = step.targetId,
                    projectKey = step.projectKey,
                    parameterSummary = step.parameterSummary,
                    wireArgs = step.wireArgs,
                    firstId = idFactory(),
                    firstAtEpochMs = clockMs(),
                ),
            )
        }
    }

    suspend fun confirmDoubleStepTwo(): RemoteSessionOpResult<ActiveRunnerExecution>? {
        val current = _state.value
        val step = current.doubleConfirmStep as? RunnerDoubleConfirmStep.AwaitingSecondConfirm ?: return null
        val draft = current.selectedDraft ?: return null

        val (proof, error) = SkillScriptSafetyPolicy.buildDoubleConfirmationProof(
            step = step,
            nowEpochMs = clockMs(),
            secondId = idFactory(),
        )
        if (error != null || proof == null) {
            val msg = "Подтверждение заблокировано ($error). Пройдите оба шага заново для '${step.targetId}'."
            _state.update {
                it.copy(
                    feedback = RunnerUiFeedback(msg, RunnerFeedbackTone.WARNING),
                    selectedDraft = draft.copy(validationError = msg),
                )
            }
            return RemoteSessionOpResult.InvalidInput(msg)
        }

        _state.update { it.copy(doubleConfirmStep = RunnerDoubleConfirmStep.Idle) }
        return executeDraftNow(draft, doubleConfirmation = proof)
    }

    fun dismissDoubleConfirm() {
        _state.update { it.copy(doubleConfirmStep = RunnerDoubleConfirmStep.Idle) }
    }

    fun dismissFeedback() {
        _state.update { it.copy(feedback = null) }
    }

    private suspend fun executeDraftNow(
        draft: RunnerLaunchDraft,
        doubleConfirmation: com.sza.pqcontrol.domain.model.DoubleConfirmationProof?,
    ): RemoteSessionOpResult<ActiveRunnerExecution> {
        _state.update { current ->
            current.copy(
                selectedDraft = draft.copy(isSubmitting = true, validationError = null),
                feedback = null,
            )
        }

        val result = repository.executeItem(
            item = draft.item,
            projectKey = draft.selectedProjectKey,
            ticketId = draft.selectedTicketId,
            parameterValues = draft.parameterValues,
            doubleConfirmation = doubleConfirmation,
        )

        when (result) {
            is RemoteSessionOpResult.Success -> {
                val exec = result.data
                val tone = if (exec.status == RunnerExecutionStatus.AWAITING_PC_CONFIRM || exec.status == RunnerExecutionStatus.CONSOLE_OPENED) {
                    RunnerFeedbackTone.WARNING
                } else {
                    RunnerFeedbackTone.SUCCESS
                }
                _state.update { current ->
                    current.copy(
                        selectedDraft = null,
                        doubleConfirmStep = RunnerDoubleConfirmStep.Idle,
                        activeRun = current.activeRun?.takeIf { it.runId == exec.runId } ?: exec,
                        feedback = RunnerUiFeedback(exec.statusMessage, tone),
                    )
                }
            }

            is RemoteSessionOpResult.HighRiskGrantRequired -> {
                _state.update { current ->
                    current.copy(
                        selectedDraft = draft.copy(isSubmitting = false, validationError = result.refusal.userGuidance),
                        feedback = RunnerUiFeedback(result.refusal.userGuidance, RunnerFeedbackTone.ERROR),
                    )
                }
            }

            is RemoteSessionOpResult.AuthRejected -> {
                _state.update { current ->
                    current.copy(
                        selectedDraft = draft.copy(isSubmitting = false, validationError = result.reason),
                        feedback = RunnerUiFeedback(result.reason, RunnerFeedbackTone.ERROR),
                    )
                }
            }

            is RemoteSessionOpResult.Offline -> {
                val msg = result.detail ?: "Офлайн - переподключитесь для запуска '${draft.item.displayName}'."
                _state.update { current ->
                    current.copy(
                        selectedDraft = draft.copy(isSubmitting = false, validationError = msg),
                        feedback = RunnerUiFeedback(msg, RunnerFeedbackTone.WARNING),
                    )
                }
            }

            is RemoteSessionOpResult.InvalidInput -> {
                _state.update { current ->
                    current.copy(
                        selectedDraft = draft.copy(isSubmitting = false, validationError = result.reason),
                        feedback = RunnerUiFeedback(result.reason, RunnerFeedbackTone.ERROR),
                    )
                }
            }

            is RemoteSessionOpResult.Failed -> {
                _state.update { current ->
                    current.copy(
                        selectedDraft = draft.copy(isSubmitting = false, validationError = result.reason),
                        feedback = RunnerUiFeedback(result.reason, RunnerFeedbackTone.ERROR),
                    )
                }
            }
        }
        return result
    }

    private fun formatParameterSummary(draft: RunnerLaunchDraft): String {
        val parts = mutableListOf<String>()
        if (draft.selectedProjectKey.isNotBlank()) parts.add("project=${draft.selectedProjectKey.trim()}")
        if (draft.selectedTicketId.isNotBlank()) parts.add("ticket=${draft.selectedTicketId.trim()}")
        draft.parameterValues.entries
            .sortedBy { it.key }
            .filter { it.value.isNotBlank() && it.key != "project" && it.key != "ticket" }
            .forEach { (k, v) -> parts.add("$k=$v") }
        return if (parts.isEmpty()) "параметры по умолчанию" else parts.joinToString(", ")
    }
}
