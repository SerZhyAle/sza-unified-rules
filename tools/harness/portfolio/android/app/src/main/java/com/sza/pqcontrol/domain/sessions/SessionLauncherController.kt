package com.sza.pqcontrol.domain.sessions

import com.sza.pqcontrol.data.sessions.RemoteSessionsRepository
import com.sza.pqcontrol.triage.InlineDictationRequest
import com.sza.pqcontrol.triage.InlineDictationResult
import com.sza.pqcontrol.triage.InlineDictationTarget
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.triage.appendDictatedText
import com.sza.pqcontrol.ui.shell.VoiceCaptureSeam
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

class SessionLauncherController(
    private val repository: RemoteSessionsRepository,
    private val isOnlineProvider: () -> Boolean,
    private val onAttachedSessionOpened: (String) -> Unit = {},
) {
    private val _state = MutableStateFlow(LiveSessionsPanelState())
    val state: StateFlow<LiveSessionsPanelState> = _state.asStateFlow()

    fun syncFromRepository() {
        _state.update { current ->
            current.copy(
                sessions = repository.sessions.value,
                attachedSessions = repository.attachedSessions.value,
                highRiskGrantStatus = repository.highRiskGrantStatus.value,
                lastHighRiskRefusal = repository.lastHighRiskRefusal.value,
            )
        }
    }

    fun observeRepository(scope: CoroutineScope): Job {
        syncFromRepository()
        val sessionsJob = scope.launch {
            repository.sessions.collect { syncFromRepository() }
        }
        val attachedJob = scope.launch {
            repository.attachedSessions.collect { syncFromRepository() }
        }
        val grantJob = scope.launch {
            repository.highRiskGrantStatus.collect { syncFromRepository() }
        }
        val refusalJob = scope.launch {
            repository.lastHighRiskRefusal.collect { syncFromRepository() }
        }
        return scope.launch {
            try {
                sessionsJob.join()
                attachedJob.join()
                grantJob.join()
                refusalJob.join()
            } finally {
                sessionsJob.cancel()
                attachedJob.cancel()
                grantJob.cancel()
                refusalJob.cancel()
            }
        }
    }

    fun openLiveSessions(projectFilterKey: String? = null) {
        val cleanFilter = projectFilterKey?.trim()?.takeIf { it.isNotEmpty() }
        _state.update { current ->
            current.copy(
                isOpen = true,
                projectFilterKey = cleanFilter,
                filter = if (cleanFilter != null) LiveSessionsFilter.CURRENT_PROJECT else LiveSessionsFilter.ALL,
            )
        }
        syncFromRepository()
    }

    fun closeLiveSessions() {
        _state.update { it.copy(isOpen = false) }
    }

    fun openLauncher(
        projectKey: String,
        projectName: String = projectKey,
        ticketId: String? = null,
        ticketTitle: String? = null,
    ) {
        val cleanTicket = ticketId?.trim()?.takeIf { it.isNotEmpty() }
        val defaultPreset = if (cleanTicket != null) {
            SessionWorkflowPreset.SPEC_TO_AUDIT
        } else {
            SessionWorkflowPreset.PRIVATE_CHAT
        }
        _state.update { current ->
            current.copy(
                launcherDraft = SessionLauncherDraft(
                    projectKey = projectKey.trim(),
                    projectName = projectName.trim().ifEmpty { projectKey.trim() },
                    ticketId = cleanTicket,
                    ticketTitle = ticketTitle?.trim()?.takeIf { it.isNotEmpty() },
                    selectedRuntime = current.launcherDraft?.selectedRuntime ?: RemoteAgentRuntime.CLAUDE,
                    selectedPreset = defaultPreset,
                    customPrompt = "",
                    validationError = null,
                    isSubmitting = false,
                    inlineVoiceMessage = null,
                ),
            )
        }
        syncFromRepository()
    }

    fun dismissLauncher() {
        _state.update { it.copy(launcherDraft = null) }
    }

    fun selectRuntime(runtime: RemoteAgentRuntime) {
        _state.update { current ->
            val draft = current.launcherDraft ?: return@update current
            current.copy(
                launcherDraft = draft.copy(
                    selectedRuntime = runtime,
                    validationError = null,
                ),
            )
        }
    }

    fun selectPreset(preset: SessionWorkflowPreset) {
        _state.update { current ->
            val draft = current.launcherDraft ?: return@update current
            current.copy(
                launcherDraft = draft.copy(
                    selectedPreset = preset,
                    validationError = null,
                ),
            )
        }
    }

    fun updateCustomPrompt(text: String) {
        _state.update { current ->
            val draft = current.launcherDraft ?: return@update current
            current.copy(
                launcherDraft = draft.copy(
                    customPrompt = text,
                    validationError = null,
                    inlineVoiceMessage = null,
                ),
            )
        }
    }

    fun applyInlineVoiceResult(result: InlineDictationResult) {
        _state.update { current ->
            val draft = current.launcherDraft ?: return@update current
            val updated = when (result) {
                is InlineDictationResult.Transcript -> draft.copy(
                    customPrompt = appendDictatedText(draft.customPrompt, result.text),
                    validationError = null,
                    inlineVoiceMessage = null,
                )

                InlineDictationResult.Cancelled -> draft.copy(
                    inlineVoiceMessage = null,
                )

                is InlineDictationResult.Unavailable -> draft.copy(
                    inlineVoiceMessage = result.reason,
                )
            }
            current.copy(launcherDraft = updated)
        }
    }

    fun invokeInlineVoiceDictation(
        voiceCaptureSeam: VoiceCaptureSeam?,
        inlineVoiceSeam: InlineVoiceDictationSeam?,
    ): Boolean {
        val draft = _state.value.launcherDraft ?: return false
        if (inlineVoiceSeam?.isAvailable == true) {
            inlineVoiceSeam.startDictation(
                request = InlineDictationRequest(
                    target = InlineDictationTarget.SESSION_LAUNCH_PROMPT,
                    fieldLabel = "Запрос сессии",
                    existingText = draft.customPrompt,
                    projectKey = draft.projectKey,
                    ticketId = draft.ticketId,
                ),
                onResult = ::applyInlineVoiceResult,
            )
            return true
        }
        if (voiceCaptureSeam?.isAvailable == true && voiceCaptureSeam.supportsInlineDictation) {
            voiceCaptureSeam.dictateInlinePrompt(
                projectKey = draft.projectKey,
                ticketId = draft.ticketId,
                existingText = draft.customPrompt,
                onTranscript = { dictated ->
                    applyInlineVoiceResult(InlineDictationResult.Transcript(dictated))
                },
            )
            return true
        }
        return false
    }

    fun setFilter(filter: LiveSessionsFilter) {
        _state.update { it.copy(filter = filter) }
    }

    fun setProjectFilter(projectKey: String?) {
        val clean = projectKey?.trim()?.takeIf { it.isNotEmpty() }
        _state.update { current ->
            current.copy(
                projectFilterKey = clean,
                filter = if (clean == null && current.filter == LiveSessionsFilter.CURRENT_PROJECT) {
                    LiveSessionsFilter.ALL
                } else {
                    current.filter
                },
            )
        }
    }

    fun updateSearchQuery(query: String) {
        _state.update { it.copy(searchQuery = query) }
    }

    fun dismissFeedback() {
        _state.update { it.copy(feedback = null) }
    }

    suspend fun refreshSessions(): RemoteSessionOpResult<List<LiveDesktopSession>> {
        if (!isOnlineProvider()) {
            val offlineResult = RemoteSessionOpResult.Offline(
                reason = com.sza.pqcontrol.domain.model.OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = "Офлайн - переподключитесь, чтобы обновить живые сессии. Сессии на ПК продолжают работать.",
                desktopSessionPreserved = true,
            )
            _state.update {
                it.copy(
                    isRefreshing = false,
                    feedback = SessionsUiFeedback(
                        message = offlineResult.detail.orEmpty(),
                        tone = SessionsFeedbackTone.WARNING,
                    ),
                )
            }
            return offlineResult
        }

        _state.update { it.copy(isRefreshing = true) }
        val result = repository.refreshSessions(projectKey = null)
        syncFromRepository()
        _state.update { current ->
            val feedback = when (result) {
                is RemoteSessionOpResult.Success -> null
                is RemoteSessionOpResult.HighRiskGrantRequired -> SessionsUiFeedback(
                    message = result.refusal.userGuidance,
                    tone = SessionsFeedbackTone.WARNING,
                )
                is RemoteSessionOpResult.AuthRejected -> SessionsUiFeedback(
                    message = result.reason,
                    tone = SessionsFeedbackTone.ERROR,
                )
                is RemoteSessionOpResult.Offline -> SessionsUiFeedback(
                    message = result.detail ?: "Офлайн - активные сессии продолжают работать на ПК.",
                    tone = SessionsFeedbackTone.WARNING,
                )
                is RemoteSessionOpResult.InvalidInput -> SessionsUiFeedback(
                    message = result.reason,
                    tone = SessionsFeedbackTone.ERROR,
                )
                is RemoteSessionOpResult.Failed -> SessionsUiFeedback(
                    message = result.reason,
                    tone = SessionsFeedbackTone.ERROR,
                )
            }
            current.copy(isRefreshing = false, feedback = feedback)
        }
        return result
    }

    suspend fun submitLaunch(): RemoteSessionOpResult<LiveDesktopSession> {
        val draft = _state.value.launcherDraft
            ?: return RemoteSessionOpResult.InvalidInput("Сначала откройте окно запуска сессии.")

        val validationError = draft.validate()
        if (validationError != null) {
            _state.update { current ->
                current.copy(
                    launcherDraft = current.launcherDraft?.copy(
                        validationError = validationError,
                        isSubmitting = false,
                    ),
                )
            }
            return RemoteSessionOpResult.InvalidInput(validationError)
        }

        if (!isOnlineProvider()) {
            val message = "Мост ПК не в сети. Переподключитесь, чтобы запустить сессию на ПК."
            _state.update { current ->
                current.copy(
                    launcherDraft = current.launcherDraft?.copy(
                        validationError = message,
                        isSubmitting = false,
                    ),
                    feedback = SessionsUiFeedback(message, SessionsFeedbackTone.WARNING),
                )
            }
            return RemoteSessionOpResult.Offline(
                reason = com.sza.pqcontrol.domain.model.OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = message,
                desktopSessionPreserved = true,
            )
        }

        _state.update { current ->
            current.copy(launcherDraft = current.launcherDraft?.copy(isSubmitting = true, validationError = null))
        }

        val request = draft.toLaunchRequest()
        val result = repository.launchSession(request)
        syncFromRepository()

        return when (result) {
            is RemoteSessionOpResult.Success -> {
                val launched = result.data
                _state.update { current ->
                    current.copy(
                        launcherDraft = null,
                        isOpen = true,
                        projectFilterKey = launched.projectKey.ifBlank { draft.projectKey },
                        activeAttachedSessionId = launched.sessionId,
                        feedback = SessionsUiFeedback(
                            message = "Запущена сессия ${draft.selectedRuntime.displayName} ${launched.sessionId} в PQShell Session Deck.",
                            tone = SessionsFeedbackTone.SUCCESS,
                        ),
                    )
                }
                repository.attachSession(launched.sessionId)
                syncFromRepository()
                onAttachedSessionOpened(launched.sessionId)
                result
            }

            is RemoteSessionOpResult.HighRiskGrantRequired -> {
                _state.update { current ->
                    current.copy(
                        launcherDraft = current.launcherDraft?.copy(
                            isSubmitting = false,
                            validationError = result.refusal.userGuidance,
                        ),
                        feedback = SessionsUiFeedback(
                            message = result.refusal.userGuidance,
                            tone = SessionsFeedbackTone.WARNING,
                        ),
                    )
                }
                result
            }

            is RemoteSessionOpResult.AuthRejected -> {
                _state.update { current ->
                    current.copy(
                        launcherDraft = current.launcherDraft?.copy(
                            isSubmitting = false,
                            validationError = result.reason,
                        ),
                        feedback = SessionsUiFeedback(result.reason, SessionsFeedbackTone.ERROR),
                    )
                }
                result
            }

            is RemoteSessionOpResult.Offline -> {
                val message = result.detail ?: "Мост ПК не в сети. Переподключитесь, чтобы запустить сессию на ПК."
                _state.update { current ->
                    current.copy(
                        launcherDraft = current.launcherDraft?.copy(
                            isSubmitting = false,
                            validationError = message,
                        ),
                        feedback = SessionsUiFeedback(message, SessionsFeedbackTone.WARNING),
                    )
                }
                result
            }

            is RemoteSessionOpResult.InvalidInput -> {
                _state.update { current ->
                    current.copy(
                        launcherDraft = current.launcherDraft?.copy(
                            isSubmitting = false,
                            validationError = result.reason,
                        ),
                    )
                }
                result
            }

            is RemoteSessionOpResult.Failed -> {
                _state.update { current ->
                    current.copy(
                        launcherDraft = current.launcherDraft?.copy(
                            isSubmitting = false,
                            validationError = result.reason,
                        ),
                        feedback = SessionsUiFeedback(result.reason, SessionsFeedbackTone.ERROR),
                    )
                }
                result
            }
        }
    }

    suspend fun attachToSession(sessionId: String): RemoteSessionOpResult<AttachedSessionState> {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) {
            return RemoteSessionOpResult.InvalidInput("Нужен корректный ID сессии на ПК.")
        }
        if (!isOnlineProvider()) {
            val message = "Офлайн - переподключитесь для подключения к сессии. Активные сессии продолжают работать на ПК."
            _state.update {
                it.copy(
                    attachingSessionId = null,
                    feedback = SessionsUiFeedback(message, SessionsFeedbackTone.WARNING),
                )
            }
            return RemoteSessionOpResult.Offline(
                reason = com.sza.pqcontrol.domain.model.OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = message,
                desktopSessionPreserved = true,
            )
        }

        _state.update { it.copy(attachingSessionId = cleanId) }
        val result = repository.attachSession(cleanId)
        syncFromRepository()

        return when (result) {
            is RemoteSessionOpResult.Success -> {
                _state.update { current ->
                    current.copy(
                        isOpen = true,
                        attachingSessionId = null,
                        activeAttachedSessionId = cleanId,
                        feedback = SessionsUiFeedback(
                            message = "Подключено к ${result.data.session.displayTitle}.",
                            tone = SessionsFeedbackTone.SUCCESS,
                        ),
                    )
                }
                onAttachedSessionOpened(cleanId)
                result
            }

            is RemoteSessionOpResult.HighRiskGrantRequired -> {
                _state.update {
                    it.copy(
                        attachingSessionId = null,
                        feedback = SessionsUiFeedback(result.refusal.userGuidance, SessionsFeedbackTone.WARNING),
                    )
                }
                result
            }

            is RemoteSessionOpResult.AuthRejected -> {
                _state.update {
                    it.copy(
                        attachingSessionId = null,
                        feedback = SessionsUiFeedback(result.reason, SessionsFeedbackTone.ERROR),
                    )
                }
                result
            }

            is RemoteSessionOpResult.Offline -> {
                val message = result.detail ?: "Офлайн - активная сессия продолжает работать на ПК."
                _state.update {
                    it.copy(
                        attachingSessionId = null,
                        feedback = SessionsUiFeedback(message, SessionsFeedbackTone.WARNING),
                    )
                }
                result
            }

            is RemoteSessionOpResult.InvalidInput -> {
                _state.update {
                    it.copy(
                        attachingSessionId = null,
                        feedback = SessionsUiFeedback(result.reason, SessionsFeedbackTone.ERROR),
                    )
                }
                result
            }

            is RemoteSessionOpResult.Failed -> {
                _state.update {
                    it.copy(
                        attachingSessionId = null,
                        feedback = SessionsUiFeedback(result.reason, SessionsFeedbackTone.ERROR),
                    )
                }
                result
            }
        }
    }

    fun detachLocalSessionView() {
        val activeId = _state.value.activeAttachedSessionId ?: return
        repository.detachLocalView(activeId)
        syncFromRepository()
        _state.update {
            it.copy(
                activeAttachedSessionId = null,
                feedback = SessionsUiFeedback(
                    message = "Просмотр на телефоне отключён. Сессия продолжает работать в PQShell Session Deck.",
                    tone = SessionsFeedbackTone.INFO,
                ),
            )
        }
    }
}
