package com.sza.pqcontrol.ui.triage

import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.R
import com.sza.pqcontrol.triage.ApprovalDecisionKind
import com.sza.pqcontrol.triage.ApprovalDecisionResponse
import com.sza.pqcontrol.triage.InlineDictationRequest
import com.sza.pqcontrol.triage.InlineDictationResult
import com.sza.pqcontrol.triage.InlineDictationTarget
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.triage.OwnerActionCard
import com.sza.pqcontrol.triage.OwnerActionDecisionKind
import com.sza.pqcontrol.triage.OwnerActionDecisionResponse
import com.sza.pqcontrol.triage.QuizAnswerResponse
import com.sza.pqcontrol.triage.QuizOptionCard
import com.sza.pqcontrol.triage.SharedQuizQuestionGroup
import com.sza.pqcontrol.triage.SpecApprovalCard
import com.sza.pqcontrol.triage.TriageActionKind
import com.sza.pqcontrol.triage.TriageBridgeRepository
import com.sza.pqcontrol.triage.TriageDecisionPolicy
import com.sza.pqcontrol.triage.TriageDecisionResult
import com.sza.pqcontrol.triage.TriageDeckSnapshot
import com.sza.pqcontrol.triage.TriageFetchResult
import com.sza.pqcontrol.triage.TriagePolicyVerdict
import com.sza.pqcontrol.triage.TriageTabKind
import com.sza.pqcontrol.triage.UnavailableInlineVoiceDictationSeam
import com.sza.pqcontrol.triage.appendDictatedText
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Pure Kotlin state holder for the Focused Triage Deck UI (approvals, grouped questions,
 * owner actions, and read-only device-test preview).
 *
 * Safety invariants:
 * - Strategic approvals always open a bottom confirmation sheet naming the exact spec title.
 * - Strategic approvals remain strictly individual (zero batch shortcuts).
 * - Offline connection refuses approvals, quiz answers, and owner actions without mutating state.
 * - Inline microphone dictation appends feedback directly to the open sheet field without
 *   creating a duplicate ticket.
 */
class TriageDeckController(
    private val appText: AppText,
    private val repository: TriageBridgeRepository,
    private val voiceDictationSeam: InlineVoiceDictationSeam = UnavailableInlineVoiceDictationSeam,
    initialOnline: Boolean = false,
) {
    private val _state = MutableStateFlow(
        TriageDeckUiReducer.reduce(
            snapshot = null,
            selectedTab = TriageTabKind.APPROVALS,
            selectedProject = null,
            isOnline = initialOnline,
            isLoading = false,
            isFromCache = false,
            busyTargetKey = null,
            activeSheet = TriageSheetState.Hidden,
            feedback = null,
        ),
    )
    val state: StateFlow<TriageDeckUiState> = _state.asStateFlow()

    fun setOnlineState(isOnline: Boolean) {
        updateState(isOnline = isOnline)
    }

    fun selectTab(tab: TriageTabKind) {
        updateState(selectedTab = tab)
    }

    fun selectProjectFilter(project: String?) {
        val clean = project?.trim()?.ifEmpty { null }
        updateState(selectedProject = clean, overrideProject = true)
    }

    fun dismissFeedback() {
        updateState(feedback = null, overrideFeedback = true)
    }

    fun dismissSheet() {
        updateState(activeSheet = TriageSheetState.Hidden)
    }

    fun applyCachedSnapshotIfEmpty(snapshot: TriageDeckSnapshot) {
        if (_state.value.sourceSnapshot == null) {
            updateState(
                snapshot = snapshot,
                isFromCache = !_state.value.isOnline,
            )
        }
    }

    suspend fun refresh(project: String? = null) {
        val nextProject = if (project != null) project.trim().ifEmpty { null } else _state.value.selectedProject
        val initialSnapshot = _state.value.sourceSnapshot ?: repository.cachedTriageDeck()
        updateState(
            snapshot = initialSnapshot,
            isLoading = true,
            selectedProject = nextProject,
            overrideProject = true,
        )

        when (val result = repository.fetchTriageDeck()) {
            is TriageFetchResult.Live -> {
                updateState(
                    snapshot = result.data,
                    selectedProject = nextProject,
                    overrideProject = true,
                    isOnline = true,
                    isLoading = false,
                    isFromCache = false,
                    overrideFeedback = false,
                )
            }

            is TriageFetchResult.CachedOffline -> {
                updateState(
                    snapshot = result.data,
                    selectedProject = nextProject,
                    overrideProject = true,
                    isOnline = false,
                    isLoading = false,
                    isFromCache = true,
                    feedback = TriageDeckFeedback(
                        message = appText.get(R.string.tr_cached_deck, appText.get(R.string.tr_offline_required)),
                        isError = false,
                    ),
                    overrideFeedback = true,
                )
            }

            is TriageFetchResult.Unavailable -> {
                updateState(
                    isLoading = false,
                    isFromCache = _state.value.sourceSnapshot != null,
                    feedback = TriageDeckFeedback(
                        message = result.reason,
                        isError = true,
                    ),
                    overrideFeedback = true,
                )
            }
        }
    }

    fun requestApprove(card: SpecApprovalCard) {
        val verdict = TriageDecisionPolicy.evaluate(appText, TriageActionKind.APPROVAL_APPROVE, _state.value.isOnline)
        if (verdict is TriagePolicyVerdict.RefusedOffline) {
            updateState(
                feedback = TriageDeckFeedback(
                    message = "${appText.get(R.string.tr_offline_required)} - ${verdict.reason}",
                    isError = true,
                ),
                overrideFeedback = true,
            )
            return
        }
        if (_state.value.busyTargetKey != null) return
        updateState(
            activeSheet = TriageSheetState.ApproveConfirm(card = card),
            feedback = null,
            overrideFeedback = true,
        )
    }

    suspend fun confirmApprove(): TriageDecisionResult<ApprovalDecisionResponse> {
        val sheet = _state.value.activeSheet as? TriageSheetState.ApproveConfirm
        if (sheet == null) {
            val msg = appText.get(R.string.tr_confirm_approve_first)
            updateState(feedback = TriageDeckFeedback(msg, isError = true), overrideFeedback = true)
            return TriageDecisionResult.RefusedInvalidInput(TriageActionKind.APPROVAL_APPROVE, msg)
        }

        val verdict = TriageDecisionPolicy.evaluate(appText, TriageActionKind.APPROVAL_APPROVE, _state.value.isOnline)
        if (verdict is TriagePolicyVerdict.RefusedOffline) {
            val msg = "${appText.get(R.string.tr_offline_required)} - ${verdict.reason}"
            updateState(
                feedback = TriageDeckFeedback(msg, isError = true),
                overrideFeedback = true,
            )
            return TriageDecisionResult.RefusedOffline(verdict.action, verdict.reason)
        }

        val card = sheet.card
        updateState(busyTargetKey = card.ticketRef, overrideBusy = true)
        val result = repository.decideApproval(
            approvalTarget = card.ticketRef,
            decision = ApprovalDecisionKind.APPROVE,
            project = card.repo,
            expectedUpdatedAtUtc = card.updatedAtUtc,
        )

        when (result) {
            is TriageDecisionResult.Applied -> {
                val updated = _state.value.sourceSnapshot?.let {
                    TriageDeckUiReducer.removeAppliedApproval(it, card.ticketRef)
                }
                updateState(
                    snapshot = updated,
                    activeSheet = TriageSheetState.Hidden,
                    busyTargetKey = null,
                    overrideBusy = true,
                    feedback = TriageDeckFeedback(
                        message = appText.get(R.string.tr_approved, card.ticketRef, card.title),
                        isError = false,
                    ),
                    overrideFeedback = true,
                )
            }

            is TriageDecisionResult.RefusedOffline -> {
                updateState(
                    isOnline = false,
                    busyTargetKey = null,
                    overrideBusy = true,
                    feedback = TriageDeckFeedback(
                        message = "${appText.get(R.string.tr_offline_required)} - ${result.reason}",
                        isError = true,
                    ),
                    overrideFeedback = true,
                )
            }

            else -> {
                updateState(
                    activeSheet = TriageSheetState.Hidden,
                    busyTargetKey = null,
                    overrideBusy = true,
                    feedback = TriageDeckFeedback(
                        message = failureMessageFor(result),
                        isError = true,
                    ),
                    overrideFeedback = true,
                )
            }
        }
        return result
    }

    fun openRequestChangesSheet(card: SpecApprovalCard) {
        val verdict = TriageDecisionPolicy.evaluate(appText,
            TriageActionKind.APPROVAL_REQUEST_CHANGES,
            _state.value.isOnline,
        )
        if (verdict is TriagePolicyVerdict.RefusedOffline) {
            updateState(
                feedback = TriageDeckFeedback(
                    message = "${appText.get(R.string.tr_offline_required)} - ${verdict.reason}",
                    isError = true,
                ),
                overrideFeedback = true,
            )
            return
        }
        if (_state.value.busyTargetKey != null) return
        updateState(
            activeSheet = TriageSheetState.RequestChanges(card = card),
            feedback = null,
            overrideFeedback = true,
        )
    }

    fun updateRequestChangesText(text: String) {
        val sheet = _state.value.activeSheet as? TriageSheetState.RequestChanges ?: return
        updateState(
            activeSheet = sheet.copy(feedbackText = text, validationError = null),
        )
    }

    suspend fun submitRequestChanges(): TriageDecisionResult<ApprovalDecisionResponse> {
        val sheet = _state.value.activeSheet as? TriageSheetState.RequestChanges
        if (sheet == null) {
            val msg = appText.get(R.string.tr_open_changes_first)
            updateState(feedback = TriageDeckFeedback(msg, isError = true), overrideFeedback = true)
            return TriageDecisionResult.RefusedInvalidInput(TriageActionKind.APPROVAL_REQUEST_CHANGES, msg)
        }

        val card = sheet.card
        val verdict = TriageDecisionPolicy.validateApprovalRequest(appText,
            approvalTarget = card.ticketRef,
            decision = ApprovalDecisionKind.REQUEST_CHANGES,
            feedback = sheet.feedbackText,
            isOnline = _state.value.isOnline,
        )
        when (verdict) {
            is TriagePolicyVerdict.RefusedInvalidInput -> {
                updateState(activeSheet = sheet.copy(validationError = verdict.reason))
                return TriageDecisionResult.RefusedInvalidInput(verdict.action, verdict.reason)
            }

            is TriagePolicyVerdict.RefusedOffline -> {
                val msg = "${appText.get(R.string.tr_offline_required)} - ${verdict.reason}"
                updateState(
                    activeSheet = sheet.copy(validationError = msg),
                    feedback = TriageDeckFeedback(msg, isError = true),
                    overrideFeedback = true,
                )
                return TriageDecisionResult.RefusedOffline(verdict.action, verdict.reason)
            }

            TriagePolicyVerdict.AllowOnline,
            TriagePolicyVerdict.AllowOfflineQueue,
            -> Unit
        }

        updateState(busyTargetKey = card.ticketRef, overrideBusy = true)
        val result = repository.decideApproval(
            approvalTarget = card.ticketRef,
            decision = ApprovalDecisionKind.REQUEST_CHANGES,
            project = card.repo,
            feedback = sheet.feedbackText.trim(),
            expectedUpdatedAtUtc = card.updatedAtUtc,
        )

        when (result) {
            is TriageDecisionResult.Applied -> {
                val updated = _state.value.sourceSnapshot?.let {
                    TriageDeckUiReducer.removeAppliedApproval(it, card.ticketRef)
                }
                updateState(
                    snapshot = updated,
                    activeSheet = TriageSheetState.Hidden,
                    busyTargetKey = null,
                    overrideBusy = true,
                    feedback = TriageDeckFeedback(
                        message = appText.get(R.string.tr_changes_requested, card.ticketRef),
                        isError = false,
                    ),
                    overrideFeedback = true,
                )
            }

            is TriageDecisionResult.RefusedOffline -> {
                val msg = "${appText.get(R.string.tr_offline_required)} - ${result.reason}"
                updateState(
                    isOnline = false,
                    busyTargetKey = null,
                    overrideBusy = true,
                    activeSheet = sheet.copy(validationError = msg),
                    feedback = TriageDeckFeedback(msg, isError = true),
                    overrideFeedback = true,
                )
            }

            else -> {
                updateState(
                    busyTargetKey = null,
                    overrideBusy = true,
                    activeSheet = sheet.copy(validationError = failureMessageFor(result)),
                    feedback = TriageDeckFeedback(failureMessageFor(result), isError = true),
                    overrideFeedback = true,
                )
            }
        }
        return result
    }

    fun openRejectSheet(card: SpecApprovalCard) {
        val verdict = TriageDecisionPolicy.evaluate(appText,
            TriageActionKind.APPROVAL_REJECT,
            _state.value.isOnline,
        )
        if (verdict is TriagePolicyVerdict.RefusedOffline) {
            updateState(
                feedback = TriageDeckFeedback(
                    message = "${appText.get(R.string.tr_offline_required)} - ${verdict.reason}",
                    isError = true,
                ),
                overrideFeedback = true,
            )
            return
        }
        if (_state.value.busyTargetKey != null) return
        updateState(
            activeSheet = TriageSheetState.RejectSpec(card = card),
            feedback = null,
            overrideFeedback = true,
        )
    }

    fun updateRejectReasonText(text: String) {
        val sheet = _state.value.activeSheet as? TriageSheetState.RejectSpec ?: return
        updateState(
            activeSheet = sheet.copy(reasonText = text, validationError = null),
        )
    }

    suspend fun submitReject(): TriageDecisionResult<ApprovalDecisionResponse> {
        val sheet = _state.value.activeSheet as? TriageSheetState.RejectSpec
        if (sheet == null) {
            val msg = appText.get(R.string.tr_open_reject_first)
            updateState(feedback = TriageDeckFeedback(msg, isError = true), overrideFeedback = true)
            return TriageDecisionResult.RefusedInvalidInput(TriageActionKind.APPROVAL_REJECT, msg)
        }

        val card = sheet.card
        val verdict = TriageDecisionPolicy.validateApprovalRequest(appText,
            approvalTarget = card.ticketRef,
            decision = ApprovalDecisionKind.REJECT,
            reason = sheet.reasonText,
            isOnline = _state.value.isOnline,
        )
        when (verdict) {
            is TriagePolicyVerdict.RefusedInvalidInput -> {
                updateState(activeSheet = sheet.copy(validationError = verdict.reason))
                return TriageDecisionResult.RefusedInvalidInput(verdict.action, verdict.reason)
            }

            is TriagePolicyVerdict.RefusedOffline -> {
                val msg = "${appText.get(R.string.tr_offline_required)} - ${verdict.reason}"
                updateState(
                    activeSheet = sheet.copy(validationError = msg),
                    feedback = TriageDeckFeedback(msg, isError = true),
                    overrideFeedback = true,
                )
                return TriageDecisionResult.RefusedOffline(verdict.action, verdict.reason)
            }

            TriagePolicyVerdict.AllowOnline,
            TriagePolicyVerdict.AllowOfflineQueue,
            -> Unit
        }

        updateState(busyTargetKey = card.ticketRef, overrideBusy = true)
        val result = repository.decideApproval(
            approvalTarget = card.ticketRef,
            decision = ApprovalDecisionKind.REJECT,
            project = card.repo,
            reason = sheet.reasonText.trim(),
            expectedUpdatedAtUtc = card.updatedAtUtc,
        )

        when (result) {
            is TriageDecisionResult.Applied -> {
                val updated = _state.value.sourceSnapshot?.let {
                    TriageDeckUiReducer.removeAppliedApproval(it, card.ticketRef)
                }
                updateState(
                    snapshot = updated,
                    activeSheet = TriageSheetState.Hidden,
                    busyTargetKey = null,
                    overrideBusy = true,
                    feedback = TriageDeckFeedback(
                        message = appText.get(R.string.tr_rejected, card.ticketRef),
                        isError = false,
                    ),
                    overrideFeedback = true,
                )
            }

            is TriageDecisionResult.RefusedOffline -> {
                val msg = "${appText.get(R.string.tr_offline_required)} - ${result.reason}"
                updateState(
                    isOnline = false,
                    busyTargetKey = null,
                    overrideBusy = true,
                    activeSheet = sheet.copy(validationError = msg),
                    feedback = TriageDeckFeedback(msg, isError = true),
                    overrideFeedback = true,
                )
            }

            else -> {
                updateState(
                    busyTargetKey = null,
                    overrideBusy = true,
                    activeSheet = sheet.copy(validationError = failureMessageFor(result)),
                    feedback = TriageDeckFeedback(failureMessageFor(result), isError = true),
                    overrideFeedback = true,
                )
            }
        }
        return result
    }

    suspend fun answerQuestion(
        group: SharedQuizQuestionGroup,
        option: QuizOptionCard,
        reason: String? = null,
    ): TriageDecisionResult<QuizAnswerResponse> {
        val target = group.shareKey.ifBlank { group.affectedTickets.firstOrNull().orEmpty() }
        val answer = option.label.ifBlank { option.rawText }
        val verdict = TriageDecisionPolicy.validateQuizAnswer(appText,
            questionTarget = target,
            answer = answer,
            isOnline = _state.value.isOnline,
        )
        when (verdict) {
            is TriagePolicyVerdict.RefusedOffline -> {
                val msg = "${appText.get(R.string.tr_offline_required)} - ${verdict.reason}"
                updateState(feedback = TriageDeckFeedback(msg, isError = true), overrideFeedback = true)
                return TriageDecisionResult.RefusedOffline(verdict.action, verdict.reason)
            }

            is TriagePolicyVerdict.RefusedInvalidInput -> {
                updateState(
                    feedback = TriageDeckFeedback(verdict.reason, isError = true),
                    overrideFeedback = true,
                )
                return TriageDecisionResult.RefusedInvalidInput(verdict.action, verdict.reason)
            }

            TriagePolicyVerdict.AllowOnline,
            TriagePolicyVerdict.AllowOfflineQueue,
            -> Unit
        }

        updateState(busyTargetKey = target, overrideBusy = true)
        val singleProject = if (group.affectedTickets.size == 1) group.items.firstOrNull()?.repo else null
        val result = repository.answerQuizQuestion(
            questionTarget = target,
            answer = answer,
            project = singleProject,
            reason = reason,
        )

        when (result) {
            is TriageDecisionResult.Applied -> {
                val response = result.data
                val settled = response.results.filter { it.success }.map { it.ticketRef }.ifEmpty {
                    if (response.allSucceeded) {
                        response.affectedTickets.ifEmpty { group.affectedTickets }
                    } else {
                        emptyList()
                    }
                }
                val updated = _state.value.sourceSnapshot?.let {
                    TriageDeckUiReducer.removeSettledQuestionGroup(
                        snapshot = it,
                        shareKey = group.shareKey,
                        settledTickets = settled,
                        allSucceeded = response.allSucceeded,
                    )
                }
                val message = if (response.allSucceeded) {
                    if (settled.size > 1) {
                        appText.get(R.string.tr_answer_applied, settled.size, settled.joinToString(", "))
                    } else {
                        appText.get(R.string.tr_answer_recorded, settled.firstOrNull() ?: target)
                    }
                } else {
                    appText.get(R.string.tr_answer_partial, settled.size, group.affectedTickets.size, response.message).trim()
                }
                updateState(
                    snapshot = updated,
                    busyTargetKey = null,
                    overrideBusy = true,
                    feedback = TriageDeckFeedback(message = message, isError = !response.allSucceeded),
                    overrideFeedback = true,
                )
            }

            is TriageDecisionResult.RefusedOffline -> {
                updateState(
                    isOnline = false,
                    busyTargetKey = null,
                    overrideBusy = true,
                    feedback = TriageDeckFeedback(
                        message = "${appText.get(R.string.tr_offline_required)} - ${result.reason}",
                        isError = true,
                    ),
                    overrideFeedback = true,
                )
            }

            else -> {
                updateState(
                    busyTargetKey = null,
                    overrideBusy = true,
                    feedback = TriageDeckFeedback(failureMessageFor(result), isError = true),
                    overrideFeedback = true,
                )
            }
        }
        return result
    }

    fun openOwnerActionDoneSheet(card: OwnerActionCard) {
        val verdict = TriageDecisionPolicy.evaluate(appText,
            TriageActionKind.OWNER_ACTION_DONE,
            _state.value.isOnline,
        )
        if (verdict is TriagePolicyVerdict.RefusedOffline) {
            updateState(
                feedback = TriageDeckFeedback(
                    message = "${appText.get(R.string.tr_offline_required)} - ${verdict.reason}",
                    isError = true,
                ),
                overrideFeedback = true,
            )
            return
        }
        if (_state.value.busyTargetKey != null) return
        updateState(
            activeSheet = TriageSheetState.OwnerActionDone(card = card),
            feedback = null,
            overrideFeedback = true,
        )
    }

    fun updateOwnerActionObservedText(text: String) {
        val sheet = _state.value.activeSheet as? TriageSheetState.OwnerActionDone ?: return
        updateState(
            activeSheet = sheet.copy(observedText = text, validationError = null),
        )
    }

    suspend fun submitOwnerActionDone(): TriageDecisionResult<OwnerActionDecisionResponse> {
        val sheet = _state.value.activeSheet as? TriageSheetState.OwnerActionDone
        if (sheet == null) {
            val msg = appText.get(R.string.tr_open_owner_first)
            updateState(feedback = TriageDeckFeedback(msg, isError = true), overrideFeedback = true)
            return TriageDecisionResult.RefusedInvalidInput(TriageActionKind.OWNER_ACTION_DONE, msg)
        }

        val card = sheet.card
        val verdict = TriageDecisionPolicy.validateOwnerAction(appText,
            target = card.ticketRef,
            decision = OwnerActionDecisionKind.DONE,
            observed = sheet.observedText,
            isOnline = _state.value.isOnline,
        )
        when (verdict) {
            is TriagePolicyVerdict.RefusedInvalidInput -> {
                updateState(activeSheet = sheet.copy(validationError = verdict.reason))
                return TriageDecisionResult.RefusedInvalidInput(verdict.action, verdict.reason)
            }

            is TriagePolicyVerdict.RefusedOffline -> {
                val msg = "${appText.get(R.string.tr_offline_required)} - ${verdict.reason}"
                updateState(
                    activeSheet = sheet.copy(validationError = msg),
                    feedback = TriageDeckFeedback(msg, isError = true),
                    overrideFeedback = true,
                )
                return TriageDecisionResult.RefusedOffline(verdict.action, verdict.reason)
            }

            TriagePolicyVerdict.AllowOnline,
            TriagePolicyVerdict.AllowOfflineQueue,
            -> Unit
        }

        updateState(busyTargetKey = card.ticketRef, overrideBusy = true)
        val result = repository.decideOwnerAction(
            target = card.ticketRef,
            decision = OwnerActionDecisionKind.DONE,
            observed = sheet.observedText.trim(),
            actionText = card.primaryActionText,
            expectedUpdatedAtUtc = card.updatedAtUtc,
        )

        when (result) {
            is TriageDecisionResult.Applied -> {
                val updated = _state.value.sourceSnapshot?.let {
                    TriageDeckUiReducer.applyOwnerActionUpdate(it, card.ticketRef, OwnerActionDecisionKind.DONE)
                }
                updateState(
                    snapshot = updated,
                    activeSheet = TriageSheetState.Hidden,
                    busyTargetKey = null,
                    overrideBusy = true,
                    feedback = TriageDeckFeedback(
                        message = appText.get(R.string.tr_marked_done, card.ticketRef),
                        isError = false,
                    ),
                    overrideFeedback = true,
                )
            }

            is TriageDecisionResult.RefusedOffline -> {
                val msg = "${appText.get(R.string.tr_offline_required)} - ${result.reason}"
                updateState(
                    isOnline = false,
                    busyTargetKey = null,
                    overrideBusy = true,
                    activeSheet = sheet.copy(validationError = msg),
                    feedback = TriageDeckFeedback(msg, isError = true),
                    overrideFeedback = true,
                )
            }

            else -> {
                updateState(
                    busyTargetKey = null,
                    overrideBusy = true,
                    activeSheet = sheet.copy(validationError = failureMessageFor(result)),
                    feedback = TriageDeckFeedback(failureMessageFor(result), isError = true),
                    overrideFeedback = true,
                )
            }
        }
        return result
    }

    suspend fun deferOwnerAction(card: OwnerActionCard): TriageDecisionResult<OwnerActionDecisionResponse> {
        val verdict = TriageDecisionPolicy.validateOwnerAction(appText,
            target = card.ticketRef,
            decision = OwnerActionDecisionKind.DEFER,
            isOnline = _state.value.isOnline,
        )
        when (verdict) {
            is TriagePolicyVerdict.RefusedOffline -> {
                val msg = "${appText.get(R.string.tr_offline_required)} - ${verdict.reason}"
                updateState(feedback = TriageDeckFeedback(msg, isError = true), overrideFeedback = true)
                return TriageDecisionResult.RefusedOffline(verdict.action, verdict.reason)
            }

            is TriagePolicyVerdict.RefusedInvalidInput -> {
                updateState(
                    feedback = TriageDeckFeedback(verdict.reason, isError = true),
                    overrideFeedback = true,
                )
                return TriageDecisionResult.RefusedInvalidInput(verdict.action, verdict.reason)
            }

            TriagePolicyVerdict.AllowOnline,
            TriagePolicyVerdict.AllowOfflineQueue,
            -> Unit
        }

        updateState(busyTargetKey = card.ticketRef, overrideBusy = true)
        val result = repository.decideOwnerAction(
            target = card.ticketRef,
            decision = OwnerActionDecisionKind.DEFER,
            actionText = card.primaryActionText,
            expectedUpdatedAtUtc = card.updatedAtUtc,
        )

        when (result) {
            is TriageDecisionResult.Applied -> {
                val updated = _state.value.sourceSnapshot?.let {
                    TriageDeckUiReducer.applyOwnerActionUpdate(it, card.ticketRef, OwnerActionDecisionKind.DEFER)
                }
                updateState(
                    snapshot = updated,
                    busyTargetKey = null,
                    overrideBusy = true,
                    feedback = TriageDeckFeedback(
                        message = appText.get(R.string.tr_deferred, card.ticketRef),
                        isError = false,
                    ),
                    overrideFeedback = true,
                )
            }

            is TriageDecisionResult.RefusedOffline -> {
                updateState(
                    isOnline = false,
                    busyTargetKey = null,
                    overrideBusy = true,
                    feedback = TriageDeckFeedback(
                        message = "${appText.get(R.string.tr_offline_required)} - ${result.reason}",
                        isError = true,
                    ),
                    overrideFeedback = true,
                )
            }

            else -> {
                updateState(
                    busyTargetKey = null,
                    overrideBusy = true,
                    feedback = TriageDeckFeedback(failureMessageFor(result), isError = true),
                    overrideFeedback = true,
                )
            }
        }
        return result
    }

    fun startInlineDictation() {
        val activeSheet = _state.value.activeSheet
        val request = when (activeSheet) {
            is TriageSheetState.RequestChanges -> InlineDictationRequest(
                target = InlineDictationTarget.APPROVAL_REQUEST_CHANGES,
                fieldLabel = appText.get(R.string.tr_field_changes),
                existingText = activeSheet.feedbackText,
                projectKey = activeSheet.card.repo,
                ticketId = activeSheet.card.id,
            )

            is TriageSheetState.RejectSpec -> InlineDictationRequest(
                target = InlineDictationTarget.APPROVAL_REJECT_REASON,
                fieldLabel = appText.get(R.string.tr_field_reject),
                existingText = activeSheet.reasonText,
                projectKey = activeSheet.card.repo,
                ticketId = activeSheet.card.id,
            )

            is TriageSheetState.OwnerActionDone -> InlineDictationRequest(
                target = InlineDictationTarget.OWNER_ACTION_OBSERVED,
                fieldLabel = appText.get(R.string.tr_field_observed),
                existingText = activeSheet.observedText,
                projectKey = activeSheet.card.repo,
                ticketId = activeSheet.card.id,
            )

            TriageSheetState.Hidden,
            is TriageSheetState.ApproveConfirm,
            -> return
        }

        voiceDictationSeam.startDictation(request) { result ->
            applyInlineDictationResult(result)
        }
    }

    private fun applyInlineDictationResult(result: InlineDictationResult) {
        val current = _state.value.activeSheet
        val updatedSheet = when (current) {
            is TriageSheetState.RequestChanges -> when (result) {
                is InlineDictationResult.Transcript -> current.copy(
                    feedbackText = appendDictatedText(current.feedbackText, result.text),
                    validationError = null,
                    dictationMessage = null,
                )

                InlineDictationResult.Cancelled -> current.copy(dictationMessage = null)

                is InlineDictationResult.Unavailable -> current.copy(dictationMessage = result.reason)
            }

            is TriageSheetState.RejectSpec -> when (result) {
                is InlineDictationResult.Transcript -> current.copy(
                    reasonText = appendDictatedText(current.reasonText, result.text),
                    validationError = null,
                    dictationMessage = null,
                )

                InlineDictationResult.Cancelled -> current.copy(dictationMessage = null)

                is InlineDictationResult.Unavailable -> current.copy(dictationMessage = result.reason)
            }

            is TriageSheetState.OwnerActionDone -> when (result) {
                is InlineDictationResult.Transcript -> current.copy(
                    observedText = appendDictatedText(current.observedText, result.text),
                    validationError = null,
                    dictationMessage = null,
                )

                InlineDictationResult.Cancelled -> current.copy(dictationMessage = null)

                is InlineDictationResult.Unavailable -> current.copy(dictationMessage = result.reason)
            }

            TriageSheetState.Hidden,
            is TriageSheetState.ApproveConfirm,
            -> current
        }
        updateState(activeSheet = updatedSheet)
    }

    private fun failureMessageFor(result: TriageDecisionResult<*>): String = when (result) {
        is TriageDecisionResult.StaleConflict ->
            appText.get(R.string.tr_stale_reason, result.reason)

        is TriageDecisionResult.AuthRejected -> result.reason
        is TriageDecisionResult.MissingGrant -> result.reason
        is TriageDecisionResult.RefusedInvalidInput -> result.reason
        is TriageDecisionResult.RefusedOffline ->
            "${appText.get(R.string.tr_offline_required)} - ${result.reason}"

        is TriageDecisionResult.Failed -> result.reason
        is TriageDecisionResult.QueuedOffline -> appText.get(R.string.tr_queued_offline)
        is TriageDecisionResult.Applied -> ""
    }

    private fun updateState(
        snapshot: TriageDeckSnapshot? = _state.value.sourceSnapshot,
        selectedTab: TriageTabKind = _state.value.selectedTab,
        selectedProject: String? = _state.value.selectedProject,
        overrideProject: Boolean = false,
        isOnline: Boolean = _state.value.isOnline,
        isLoading: Boolean = _state.value.isLoading,
        isFromCache: Boolean = _state.value.isFromCache,
        busyTargetKey: String? = _state.value.busyTargetKey,
        overrideBusy: Boolean = false,
        activeSheet: TriageSheetState = _state.value.activeSheet,
        feedback: TriageDeckFeedback? = _state.value.feedback,
        overrideFeedback: Boolean = false,
    ) {
        val current = _state.value
        _state.value = TriageDeckUiReducer.reduce(
            snapshot = snapshot,
            selectedTab = selectedTab,
            selectedProject = if (overrideProject) selectedProject else current.selectedProject,
            isOnline = isOnline,
            isLoading = isLoading,
            isFromCache = isFromCache,
            busyTargetKey = if (overrideBusy) busyTargetKey else current.busyTargetKey,
            activeSheet = activeSheet,
            feedback = if (overrideFeedback) feedback else current.feedback,
        )
    }
}
