package com.sza.pqcontrol.domain.sessions

import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.sessions.RemoteSessionsRepository
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.triage.InlineDictationRequest
import com.sza.pqcontrol.triage.InlineDictationResult
import com.sza.pqcontrol.triage.InlineDictationTarget
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.triage.appendDictatedText
import com.sza.pqcontrol.ui.shell.VoiceCaptureSeam
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

class InteractiveSessionController(
    private val repository: RemoteSessionsRepository,
    private val isOnlineProvider: () -> Boolean,
    private val text: AppText,
    private val onTriggerBridgeReconnect: () -> Unit = {},
) {
    private val _state = MutableStateFlow(InteractiveSessionsUiState())
    val state: StateFlow<InteractiveSessionsUiState> = _state.asStateFlow()

    fun setViewMode(sessionId: String, mode: SessionViewMode) {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) return
        repository.setSessionViewMode(cleanId, mode)
        updateSession(cleanId) { current ->
            current.copy(viewMode = mode)
        }
    }

    fun toggleViewMode(sessionId: String) {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) return
        val repoMode = repository.attachedSessions.value[cleanId]?.viewMode ?: SessionViewMode.CHAT_STREAM
        val currentMode = _state.value.forSession(cleanId, repoMode).viewMode
        val nextMode = if (currentMode == SessionViewMode.CHAT_STREAM) {
            SessionViewMode.RAW_TERMINAL
        } else {
            SessionViewMode.CHAT_STREAM
        }
        setViewMode(cleanId, nextMode)
    }

    fun toggleToolCallExpanded(sessionId: String, itemId: String) {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty() || itemId.isEmpty()) return
        updateSession(cleanId) { current ->
            val nextExpanded = if (itemId in current.expandedToolCallIds) {
                current.expandedToolCallIds - itemId
            } else {
                current.expandedToolCallIds + itemId
            }
            current.copy(expandedToolCallIds = nextExpanded)
        }
    }

    fun isToolCallExpanded(sessionId: String, item: SessionChatItem.ToolCallPill): Boolean {
        val perSession = _state.value.bySessionId[sessionId.trim()] ?: return item.isExpandedByDefault
        return if (item.id in perSession.expandedToolCallIds) true else false
    }

    fun onUserScrolledUp(sessionId: String, mode: SessionViewMode) {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) return
        updateSession(cleanId) { current ->
            when (mode) {
                SessionViewMode.CHAT_STREAM -> current.copy(
                    chatAutoScroll = current.chatAutoScroll.onUserScrolledUp(),
                )
                SessionViewMode.RAW_TERMINAL -> current.copy(
                    rawAutoScroll = current.rawAutoScroll.onUserScrolledUp(),
                )
            }
        }
    }

    fun onReachedBottom(sessionId: String, mode: SessionViewMode, seq: Long, itemCount: Int) {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) return
        updateSession(cleanId) { current ->
            when (mode) {
                SessionViewMode.CHAT_STREAM -> current.copy(
                    chatAutoScroll = current.chatAutoScroll.onReachedBottom(seq, itemCount),
                )
                SessionViewMode.RAW_TERMINAL -> current.copy(
                    rawAutoScroll = current.rawAutoScroll.onReachedBottom(seq, itemCount),
                )
            }
        }
    }

    fun jumpToLatest(sessionId: String, mode: SessionViewMode, seq: Long, itemCount: Int) {
        onReachedBottom(sessionId, mode, seq, itemCount)
    }

    fun observeOutputUpdates(attachedSessions: Map<String, AttachedSessionState>) {
        if (attachedSessions.isEmpty()) return
        _state.update { state ->
            val nextMap = LinkedHashMap(state.bySessionId)
            var changed = false
            for ((sessionId, attached) in attachedSessions) {
                val existing = nextMap[sessionId] ?: InteractiveSessionPerSessionUi(viewMode = attached.viewMode)
                val updatedChat = existing.chatAutoScroll.onNewOutput(
                    seq = attached.lastAppliedSeq,
                    itemCount = attached.chatItems.size,
                )
                val updatedRaw = existing.rawAutoScroll.onNewOutput(
                    seq = attached.lastAppliedSeq,
                    itemCount = attached.rawTerminal.visibleLines.size,
                )
                val next = existing.copy(
                    chatAutoScroll = updatedChat,
                    rawAutoScroll = updatedRaw,
                )
                if (next != existing || sessionId !in nextMap) {
                    nextMap[sessionId] = next
                    changed = true
                }
            }
            if (changed) state.copy(bySessionId = nextMap) else state
        }
    }

    fun updateReplyDraft(sessionId: String, text: String) {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) return
        updateSession(cleanId) { current ->
            current.copy(
                replyDraft = text,
                inlineVoiceMessage = null,
            )
        }
    }

    fun applyInlineVoiceResult(sessionId: String, result: InlineDictationResult) {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) return
        updateSession(cleanId) { current ->
            when (result) {
                is InlineDictationResult.Transcript -> current.copy(
                    replyDraft = appendDictatedText(current.replyDraft, result.text),
                    inlineVoiceMessage = null,
                )

                InlineDictationResult.Cancelled -> current.copy(
                    inlineVoiceMessage = null,
                )

                is InlineDictationResult.Unavailable -> current.copy(
                    inlineVoiceMessage = result.reason,
                )
            }
        }
    }

    fun invokeReplyVoiceDictation(
        sessionId: String,
        projectKey: String?,
        ticketId: String?,
        voiceCaptureSeam: VoiceCaptureSeam?,
        inlineVoiceSeam: InlineVoiceDictationSeam?,
    ): Boolean {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) return false
        val existingDraft = _state.value.forSession(cleanId).replyDraft
        if (inlineVoiceSeam?.isAvailable == true) {
            inlineVoiceSeam.startDictation(
                request = InlineDictationRequest(
                    target = InlineDictationTarget.SESSION_REPLY,
                    fieldLabel = text.get(R.string.sessions_reply_field_label),
                    existingText = existingDraft,
                    projectKey = projectKey,
                    ticketId = ticketId,
                ),
                onResult = { result -> applyInlineVoiceResult(cleanId, result) },
            )
            return true
        }
        if (voiceCaptureSeam?.isAvailable == true && voiceCaptureSeam.supportsInlineDictation) {
            voiceCaptureSeam.dictateInlinePrompt(
                projectKey = projectKey,
                ticketId = ticketId,
                existingText = existingDraft,
                onTranscript = { dictated ->
                    applyInlineVoiceResult(cleanId, InlineDictationResult.Transcript(dictated))
                },
            )
            return true
        }
        return false
    }

    suspend fun sendTypedReply(sessionId: String): RemoteSessionOpResult<Unit> {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) {
            return RemoteSessionOpResult.InvalidInput(text.get(R.string.sessions_session_id_required))
        }
        val draft = _state.value.forSession(cleanId).replyDraft.trim()
        if (draft.isEmpty()) {
            val error = text.get(R.string.sessions_reply_empty)
            updateSession(cleanId) { it.copy(feedback = SessionsUiFeedback(error, SessionsFeedbackTone.WARNING)) }
            return RemoteSessionOpResult.InvalidInput(error)
        }
        if (!isOnlineProvider()) {
            val message = text.get(R.string.sessions_reply_offline_saved)
            updateSession(cleanId) {
                it.copy(
                    isSendingInput = false,
                    feedback = SessionsUiFeedback(message, SessionsFeedbackTone.WARNING),
                )
            }
            return RemoteSessionOpResult.Offline(
                reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = message,
                desktopSessionPreserved = true,
            )
        }

        updateSession(cleanId) { it.copy(isSendingInput = true, feedback = null) }
        val result = repository.sendInput(
            sessionId = cleanId,
            text = draft,
            specialKey = RemoteSessionSpecialKey.ENTER,
        )
        applyInputOutcome(cleanId, result, clearDraftOnSuccess = true, successMessage = null)
        return result
    }

    suspend fun sendQuickPromptChip(
        sessionId: String,
        chip: SessionChatItem.QuickPromptChip,
    ): RemoteSessionOpResult<Unit> {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) {
            return RemoteSessionOpResult.InvalidInput(text.get(R.string.sessions_session_id_required))
        }
        if (!isOnlineProvider()) {
            val message = text.get(R.string.sessions_chip_offline, chip.label)
            updateSession(cleanId) {
                it.copy(
                    isSendingInput = false,
                    feedback = SessionsUiFeedback(message, SessionsFeedbackTone.WARNING),
                )
            }
            return RemoteSessionOpResult.Offline(
                reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = message,
                desktopSessionPreserved = true,
            )
        }

        updateSession(cleanId) { it.copy(isSendingInput = true, feedback = null) }
        val result = repository.sendInput(
            sessionId = cleanId,
            text = chip.inputText.takeIf { it.isNotEmpty() },
            specialKey = chip.specialKey ?: RemoteSessionSpecialKey.ENTER,
        )
        applyInputOutcome(cleanId, result, clearDraftOnSuccess = false, successMessage = null)
        return result
    }

    suspend fun sendSpecialKey(
        sessionId: String,
        key: RemoteSessionSpecialKey,
    ): RemoteSessionOpResult<Unit> {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) {
            return RemoteSessionOpResult.InvalidInput(text.get(R.string.sessions_session_id_required))
        }
        val spec = SessionSpecialKeyBarOrder.mapKey(key, text)
        if (!isOnlineProvider()) {
            val message = text.get(R.string.sessions_special_key_offline, spec.label)
            updateSession(cleanId) {
                it.copy(
                    isSendingInput = false,
                    feedback = SessionsUiFeedback(message, SessionsFeedbackTone.WARNING),
                )
            }
            return RemoteSessionOpResult.Offline(
                reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = message,
                desktopSessionPreserved = true,
            )
        }

        updateSession(cleanId) { it.copy(isSendingInput = true, feedback = null) }
        val result = repository.sendInput(
            sessionId = cleanId,
            text = null,
            specialKey = spec.key,
        )
        applyInputOutcome(cleanId, result, clearDraftOnSuccess = false, successMessage = null)
        return result
    }

    suspend fun sendInterrupt(sessionId: String): RemoteSessionOpResult<Unit> {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) {
            return RemoteSessionOpResult.InvalidInput(text.get(R.string.sessions_session_id_required))
        }
        if (!isOnlineProvider()) {
            val message = text.get(R.string.sessions_interrupt_offline)
            updateSession(cleanId) {
                it.copy(
                    isStopping = false,
                    feedback = SessionsUiFeedback(message, SessionsFeedbackTone.WARNING),
                )
            }
            return RemoteSessionOpResult.Offline(
                reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = message,
                desktopSessionPreserved = true,
            )
        }

        updateSession(cleanId) { it.copy(isStopping = true, feedback = null) }
        val result = repository.stopSession(
            sessionId = cleanId,
            mode = RemoteSessionStopMode.INTERRUPT,
        )
        applyStopOutcome(cleanId, result, successMessage = text.get(R.string.sessions_interrupt_sent))
        return result
    }

    fun requestStopSession(sessionId: String, sessionTitle: String) {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) return
        updateSession(cleanId) { current ->
            current.copy(
                stopConfirm = SessionStopConfirmState.AwaitingConfirm(
                    sessionId = cleanId,
                    sessionTitle = sessionTitle.ifBlank { cleanId },
                    mode = RemoteSessionStopMode.GRACEFUL,
                ),
            )
        }
    }

    fun cancelStopSession(sessionId: String) {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) return
        updateSession(cleanId) { current ->
            current.copy(stopConfirm = SessionStopConfirmState.Hidden)
        }
    }

    fun cancelStopSession() {
        _state.update { state ->
            val nextMap = LinkedHashMap<String, InteractiveSessionPerSessionUi>(state.bySessionId.size)
            for ((id, item) in state.bySessionId) {
                nextMap[id] = item.copy(stopConfirm = SessionStopConfirmState.Hidden)
            }
            state.copy(bySessionId = nextMap)
        }
    }

    suspend fun confirmStopSession(sessionId: String): RemoteSessionOpResult<Unit> {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) {
            return RemoteSessionOpResult.InvalidInput(text.get(R.string.sessions_session_id_required))
        }
        val currentConfirm = _state.value.forSession(cleanId).stopConfirm
        if (currentConfirm !is SessionStopConfirmState.AwaitingConfirm || currentConfirm.sessionId != cleanId) {
            return RemoteSessionOpResult.InvalidInput(text.get(R.string.sessions_stop_confirm_required))
        }
        updateSession(cleanId) { it.copy(stopConfirm = SessionStopConfirmState.Hidden) }

        if (!isOnlineProvider()) {
            val message = text.get(R.string.sessions_stop_offline)
            updateSession(cleanId) {
                it.copy(
                    isStopping = false,
                    feedback = SessionsUiFeedback(message, SessionsFeedbackTone.WARNING),
                )
            }
            return RemoteSessionOpResult.Offline(
                reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = message,
                desktopSessionPreserved = true,
            )
        }

        updateSession(cleanId) { it.copy(isStopping = true, feedback = null) }
        val result = repository.stopSession(
            sessionId = cleanId,
            mode = RemoteSessionStopMode.GRACEFUL,
        )
        applyStopOutcome(cleanId, result, successMessage = text.get(R.string.sessions_stop_requested))
        return result
    }

    /**
     * Marks the Android app as backgrounded/locked. Never stops or detaches PC-hosted sessions,
     * and preserves all parsed buffers, view mode toggles, expanded pills, and reply drafts.
     */
    fun onAppBackgrounded() {
        _state.update { it.copy(wasBackgrounded = true) }
    }

    suspend fun handleLifecycleResume() {
        val attachedIds = repository.attachedSessions.value.keys.toList()
        if (attachedIds.isEmpty()) {
            _state.update { it.copy(wasBackgrounded = false) }
            return
        }

        _state.update { state ->
            val nextMap = LinkedHashMap(state.bySessionId)
            for (id in attachedIds) {
                val existing = nextMap[id] ?: InteractiveSessionPerSessionUi(
                    viewMode = repository.attachedSessions.value[id]?.viewMode ?: SessionViewMode.CHAT_STREAM,
                )
                nextMap[id] = existing.copy(isCatchingUpOnResume = true)
            }
            state.copy(bySessionId = nextMap)
        }

        if (!isOnlineProvider()) {
            onTriggerBridgeReconnect()
            return
        }

        try {
            repository.catchUpAfterResume()
        } finally {
            _state.update { state ->
                val nextMap = LinkedHashMap(state.bySessionId)
                for (id in attachedIds) {
                    val existing = nextMap[id] ?: continue
                    nextMap[id] = existing.copy(isCatchingUpOnResume = false)
                }
                state.copy(bySessionId = nextMap, wasBackgrounded = false)
            }
        }
    }

    fun dismissFeedback(sessionId: String) {
        val cleanId = sessionId.trim()
        if (cleanId.isEmpty()) return
        updateSession(cleanId) { it.copy(feedback = null) }
    }

    private fun applyInputOutcome(
        sessionId: String,
        result: RemoteSessionOpResult<Unit>,
        clearDraftOnSuccess: Boolean,
        successMessage: String?,
    ) {
        updateSession(sessionId) { current ->
            when (result) {
                is RemoteSessionOpResult.Success -> current.copy(
                    replyDraft = if (clearDraftOnSuccess) "" else current.replyDraft,
                    isSendingInput = false,
                    feedback = successMessage?.let { SessionsUiFeedback(it, SessionsFeedbackTone.INFO) },
                )

                is RemoteSessionOpResult.HighRiskGrantRequired -> current.copy(
                    isSendingInput = false,
                    feedback = SessionsUiFeedback(result.refusal.userGuidance, SessionsFeedbackTone.WARNING),
                )

                is RemoteSessionOpResult.AuthRejected -> current.copy(
                    isSendingInput = false,
                    feedback = SessionsUiFeedback(result.reason, SessionsFeedbackTone.ERROR),
                )

                is RemoteSessionOpResult.Offline -> current.copy(
                    isSendingInput = false,
                    feedback = SessionsUiFeedback(
                        result.detail ?: text.get(R.string.sessions_active_offline_short),
                        SessionsFeedbackTone.WARNING,
                    ),
                )

                is RemoteSessionOpResult.InvalidInput -> current.copy(
                    isSendingInput = false,
                    feedback = SessionsUiFeedback(result.reason, SessionsFeedbackTone.WARNING),
                )

                is RemoteSessionOpResult.Failed -> current.copy(
                    isSendingInput = false,
                    feedback = SessionsUiFeedback(result.reason, SessionsFeedbackTone.ERROR),
                )
            }
        }
    }

    private fun applyStopOutcome(
        sessionId: String,
        result: RemoteSessionOpResult<Unit>,
        successMessage: String,
    ) {
        updateSession(sessionId) { current ->
            when (result) {
                is RemoteSessionOpResult.Success -> current.copy(
                    isStopping = false,
                    feedback = SessionsUiFeedback(successMessage, SessionsFeedbackTone.INFO),
                )

                is RemoteSessionOpResult.HighRiskGrantRequired -> current.copy(
                    isStopping = false,
                    feedback = SessionsUiFeedback(result.refusal.userGuidance, SessionsFeedbackTone.WARNING),
                )

                is RemoteSessionOpResult.AuthRejected -> current.copy(
                    isStopping = false,
                    feedback = SessionsUiFeedback(result.reason, SessionsFeedbackTone.ERROR),
                )

                is RemoteSessionOpResult.Offline -> current.copy(
                    isStopping = false,
                    feedback = SessionsUiFeedback(
                        result.detail ?: text.get(R.string.sessions_active_offline_short),
                        SessionsFeedbackTone.WARNING,
                    ),
                )

                is RemoteSessionOpResult.InvalidInput -> current.copy(
                    isStopping = false,
                    feedback = SessionsUiFeedback(result.reason, SessionsFeedbackTone.WARNING),
                )

                is RemoteSessionOpResult.Failed -> current.copy(
                    isStopping = false,
                    feedback = SessionsUiFeedback(result.reason, SessionsFeedbackTone.ERROR),
                )
            }
        }
    }

    private fun updateSession(
        sessionId: String,
        transform: (InteractiveSessionPerSessionUi) -> InteractiveSessionPerSessionUi,
    ) {
        _state.update { state ->
            val current = state.bySessionId[sessionId] ?: InteractiveSessionPerSessionUi(
                viewMode = repository.attachedSessions.value[sessionId]?.viewMode ?: SessionViewMode.CHAT_STREAM,
            )
            val next = transform(current)
            val nextMap = LinkedHashMap(state.bySessionId)
            nextMap[sessionId] = next
            state.copy(bySessionId = nextMap)
        }
    }
}
