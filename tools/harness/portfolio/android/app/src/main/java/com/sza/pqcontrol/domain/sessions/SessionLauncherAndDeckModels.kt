package com.sza.pqcontrol.domain.sessions

import androidx.annotation.StringRes
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.ui.shell.AdaptiveShellLayoutResolver
import com.sza.pqcontrol.ui.shell.VoiceCaptureSeam
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import java.time.Instant
import java.time.OffsetDateTime
import java.util.Locale

enum class SessionWorkflowPreset(
    val wireName: String,
    @StringRes val displayNameRes: Int,
    @StringRes val descriptionRes: Int,
) {
    SPEC_TO_AUDIT(
        wireName = "spec-to-audit",
        displayNameRes = R.string.session_preset_spec_to_audit,
        descriptionRes = R.string.session_preset_spec_to_audit_desc,
    ),
    IMPLEMENT(
        wireName = "implement",
        displayNameRes = R.string.session_preset_implement,
        descriptionRes = R.string.session_preset_implement_desc,
    ),
    FIX_BUG(
        wireName = "fix-bug",
        displayNameRes = R.string.session_preset_fix_bug,
        descriptionRes = R.string.session_preset_fix_bug_desc,
    ),
    AUDIT(
        wireName = "audit",
        displayNameRes = R.string.session_preset_audit,
        descriptionRes = R.string.session_preset_audit_desc,
    ),
    PRIVATE_CHAT(
        wireName = "private-chat",
        displayNameRes = R.string.session_preset_private_chat,
        descriptionRes = R.string.session_preset_private_chat_desc,
    ),
    CUSTOM(
        wireName = "custom",
        displayNameRes = R.string.session_preset_custom,
        descriptionRes = R.string.session_preset_custom_desc,
    );

    fun displayName(text: AppText): String = text.get(displayNameRes)

    fun description(text: AppText): String = text.get(descriptionRes)

    companion object {
        fun fromWire(raw: String?): SessionWorkflowPreset? {
            val normalized = raw?.trim()?.lowercase(Locale.US).orEmpty()
            if (normalized.isEmpty()) return null
            return entries.firstOrNull { it.wireName == normalized }
        }

        fun displayLabel(raw: String?, text: AppText): String {
            val trimmed = raw?.trim().orEmpty()
            if (trimmed.isEmpty()) return ""
            return fromWire(trimmed)?.displayName(text) ?: trimmed
        }
    }
}

data class SessionLauncherDraft(
    val projectKey: String,
    val projectName: String = projectKey,
    val ticketId: String? = null,
    val ticketTitle: String? = null,
    val selectedRuntime: RemoteAgentRuntime = RemoteAgentRuntime.CLAUDE,
    val selectedPreset: SessionWorkflowPreset = SessionWorkflowPreset.SPEC_TO_AUDIT,
    val customPrompt: String = "",
    val validationError: String? = null,
    val isSubmitting: Boolean = false,
    val inlineVoiceMessage: String? = null,
) {
    val isCustomPromptRequired: Boolean
        get() = selectedPreset == SessionWorkflowPreset.CUSTOM

    fun toLaunchRequest(): RemoteSessionLaunchRequest = RemoteSessionLaunchRequest(
        projectKey = projectKey.trim(),
        runtime = selectedRuntime,
        workflowPreset = if (selectedPreset == SessionWorkflowPreset.CUSTOM) null else selectedPreset.wireName,
        ticketId = ticketId?.trim()?.takeIf { it.isNotEmpty() },
        customPrompt = customPrompt.trim().takeIf { it.isNotEmpty() },
    )

    fun validate(text: AppText): String? {
        val baseError = toLaunchRequest().validate(text)
        if (baseError != null) return baseError
        if (isCustomPromptRequired && customPrompt.trim().isEmpty()) {
            return text.get(R.string.session_validate_custom_prompt_required)
        }
        return null
    }
}

enum class LiveSessionsFilter(@StringRes val labelRes: Int) {
    ALL(R.string.sessions_filter_all),
    WAITING_ONLY(R.string.sessions_filter_waiting_only),
    CURRENT_PROJECT(R.string.sessions_filter_current_project),
    INCLUDE_FINISHED(R.string.sessions_filter_include_finished),
}

data class LiveSessionRowModel(
    val session: LiveDesktopSession,
    val displayTitle: String,
    val projectKey: String,
    val ticketId: String,
    val runtimeLabel: String,
    val presetLabel: String,
    val elapsedLabel: String,
    val isWaitingForInput: Boolean,
    val statusBadgeText: String,
    val accessibleStatusCue: String,
    val canAttach: Boolean,
)

object LiveDesktopSessionsProjector {
    fun parseUtcEpochMs(utcIso: String): Long? {
        val trimmed = utcIso.trim()
        if (trimmed.isEmpty()) return null
        return runCatching { OffsetDateTime.parse(trimmed).toInstant().toEpochMilli() }
            .getOrElse { runCatching { Instant.parse(trimmed).toEpochMilli() }.getOrNull() }
    }

    fun formatElapsed(sinceEpochMs: Long?, nowEpochMs: Long, text: AppText): String {
        if (sinceEpochMs == null || sinceEpochMs <= 0L) return text.get(R.string.sessions_elapsed_active)
        val deltaSec = ((nowEpochMs - sinceEpochMs) / 1_000L).coerceAtLeast(0L)
        return when {
            deltaSec < 10L -> text.get(R.string.sessions_elapsed_just_now)
            deltaSec < 60L -> text.get(R.string.sessions_elapsed_seconds, deltaSec)
            deltaSec < 3_600L -> text.get(R.string.sessions_elapsed_minutes, deltaSec / 60L)
            deltaSec < 86_400L -> {
                val hours = deltaSec / 3_600L
                val minutes = (deltaSec % 3_600L) / 60L
                text.get(R.string.sessions_elapsed_hours_minutes, hours, minutes)
            }
            else -> {
                val days = deltaSec / 86_400L
                val hours = (deltaSec % 86_400L) / 3_600L
                text.get(R.string.sessions_elapsed_days_hours, days, hours)
            }
        }
    }

    fun isWaitingForInput(session: LiveDesktopSession): Boolean =
        session.state.isAmberWaiting ||
            (session.isWaitingForInput && !session.state.isTerminal && session.state != DesktopSessionState.STOPPING)

    fun waitingCount(sessions: List<LiveDesktopSession>): Int =
        sessions.count { isWaitingForInput(it) }

    fun activeCount(sessions: List<LiveDesktopSession>): Int =
        sessions.count { it.isActive }

    fun project(
        sessions: List<LiveDesktopSession>,
        filter: LiveSessionsFilter,
        projectFilterKey: String?,
        searchQuery: String,
        nowEpochMs: Long,
        isOnline: Boolean,
        text: AppText,
    ): List<LiveSessionRowModel> {
        val normProject = projectFilterKey?.trim().orEmpty()
        val normSearch = searchQuery.trim().lowercase(Locale.US)

        return sessions
            .filter { session ->
                when (filter) {
                    LiveSessionsFilter.ALL -> session.isActive
                    LiveSessionsFilter.WAITING_ONLY -> isWaitingForInput(session)
                    LiveSessionsFilter.CURRENT_PROJECT -> {
                        session.isActive && (normProject.isEmpty() || session.projectKey.equals(normProject, ignoreCase = true))
                    }
                    LiveSessionsFilter.INCLUDE_FINISHED -> true
                }
            }
            .filter { session ->
                if (normSearch.isEmpty()) {
                    true
                } else {
                    val runtimeText = session.runtime?.displayName(text) ?: session.runtimeLabel
                    val presetText = SessionWorkflowPreset.displayLabel(session.workflowPreset, text)
                    session.displayTitle.lowercase(Locale.US).contains(normSearch) ||
                        session.projectKey.lowercase(Locale.US).contains(normSearch) ||
                        session.ticketId.lowercase(Locale.US).contains(normSearch) ||
                        runtimeText.lowercase(Locale.US).contains(normSearch) ||
                        session.runtimeLabel.lowercase(Locale.US).contains(normSearch) ||
                        presetText.lowercase(Locale.US).contains(normSearch) ||
                        session.workflowPreset.lowercase(Locale.US).contains(normSearch) ||
                        session.sessionId.lowercase(Locale.US).contains(normSearch)
                }
            }
            .sortedWith(LiveDesktopSessionOrder.WAITING_FIRST)
            .map { session ->
                val waiting = isWaitingForInput(session)
                val runtimeText = session.runtime?.displayName(text)
                    ?: session.runtimeLabel.trim().ifEmpty { text.get(R.string.sessions_runtime_fallback_agent) }
                val presetText = SessionWorkflowPreset.displayLabel(session.workflowPreset, text)
                val elapsed = formatElapsed(parseUtcEpochMs(session.updatedAtUtc), nowEpochMs, text)
                val statusText = when {
                    waiting -> text.get(R.string.sessions_status_waiting)
                    session.state == DesktopSessionState.STARTING -> text.get(R.string.sessions_status_starting)
                    session.state == DesktopSessionState.RUNNING -> text.get(R.string.sessions_status_running)
                    session.state == DesktopSessionState.STOPPING -> text.get(R.string.sessions_status_stopping)
                    session.state == DesktopSessionState.EXITED -> text.get(R.string.sessions_status_exited)
                    session.state == DesktopSessionState.FAILED -> text.get(R.string.sessions_status_failed)
                    session.state == DesktopSessionState.TERMINATED -> text.get(R.string.sessions_status_terminated)
                    else -> text.get(R.string.sessions_status_active)
                }
                val accessibleCue = if (waiting) {
                    text.get(R.string.sessions_row_a11y_waiting)
                } else {
                    "$statusText - ${session.displayTitle}"
                }
                LiveSessionRowModel(
                    session = session,
                    displayTitle = session.displayTitle,
                    projectKey = session.projectKey,
                    ticketId = session.ticketId,
                    runtimeLabel = runtimeText,
                    presetLabel = presetText,
                    elapsedLabel = elapsed,
                    isWaitingForInput = waiting,
                    statusBadgeText = statusText,
                    accessibleStatusCue = accessibleCue,
                    canAttach = isOnline,
                )
            }
    }
}

enum class SessionsFeedbackTone {
    INFO,
    SUCCESS,
    WARNING,
    ERROR,
}

data class SessionsUiFeedback(
    val message: String,
    val tone: SessionsFeedbackTone,
)

sealed interface SessionAccessGate {
    data object Ready : SessionAccessGate

    data class Offline(
        val reason: String,
        val desktopSessionsPreserved: Boolean = true,
    ) : SessionAccessGate

    data class MissingHighRiskGrant(
        val refusal: HighRiskRefusalInfo,
        val guidanceSteps: List<String>,
    ) : SessionAccessGate

    data class AuthRejected(
        val reason: String,
    ) : SessionAccessGate
}

object SessionAccessGateResolver {
    fun highRiskPcGuidanceSteps(text: AppText): List<String> = listOf(
        text.get(R.string.sessions_high_risk_step_1),
        text.get(R.string.sessions_high_risk_step_2),
        text.get(R.string.sessions_high_risk_step_3),
        text.get(R.string.sessions_high_risk_step_4),
    )

    fun resolve(
        connectionState: ConnectionState,
        highRiskGrantStatus: HighRiskGrantStatus,
        lastHighRiskRefusal: HighRiskRefusalInfo?,
        text: AppText,
    ): SessionAccessGate = when (connectionState) {
        is ConnectionState.Offline -> SessionAccessGate.Offline(
            reason = connectionState.detail?.takeIf { it.isNotBlank() }
                ?: text.get(R.string.sessions_gate_offline_default),
            desktopSessionsPreserved = true,
        )

        is ConnectionState.Connecting -> SessionAccessGate.Offline(
            reason = text.get(R.string.sessions_gate_connecting),
            desktopSessionsPreserved = true,
        )

        ConnectionState.Unpaired -> SessionAccessGate.Offline(
            reason = text.get(R.string.sessions_gate_unpaired),
            desktopSessionsPreserved = true,
        )

        is ConnectionState.AuthRejected -> SessionAccessGate.AuthRejected(
            reason = connectionState.reason.ifBlank {
                text.get(R.string.sessions_gate_auth_rejected_default)
            },
        )

        is ConnectionState.Connected -> {
            if (highRiskGrantStatus == HighRiskGrantStatus.MISSING_GRANT) {
                val refusal = lastHighRiskRefusal ?: HighRiskRefusalInfo(
                    verb = "session launch",
                    reason = "high-risk-grant-required",
                    httpEquivalentCode = 403,
                    requiredTier = RequiredGrantTier.HIGH_RISK,
                    requiresPcGrant = true,
                    userGuidance = text.get(R.string.sessions_gate_missing_high_risk),
                    canSelfWiden = false,
                )
                SessionAccessGate.MissingHighRiskGrant(
                    refusal = refusal.copy(canSelfWiden = false),
                    guidanceSteps = highRiskPcGuidanceSteps(text),
                )
            } else {
                SessionAccessGate.Ready
            }
        }
    }
}

enum class SessionsPaneMode {
    TWO_PANE,
    STACKED_LIST,
}

object AdaptiveSessionsLayoutResolver {
    fun resolve(widthBucket: WindowWidthBucket): SessionsPaneMode {
        val shellLayout = AdaptiveShellLayoutResolver.resolve(widthBucket)
        return if (shellLayout.isTwoPaneProjectsEnabled) {
            SessionsPaneMode.TWO_PANE
        } else {
            SessionsPaneMode.STACKED_LIST
        }
    }
}

data class LiveSessionsPanelState(
    val isOpen: Boolean = false,
    val projectFilterKey: String? = null,
    val filter: LiveSessionsFilter = LiveSessionsFilter.ALL,
    val searchQuery: String = "",
    val isRefreshing: Boolean = false,
    val attachingSessionId: String? = null,
    val activeAttachedSessionId: String? = null,
    val launcherDraft: SessionLauncherDraft? = null,
    val feedback: SessionsUiFeedback? = null,
    val sessions: List<LiveDesktopSession> = emptyList(),
    val attachedSessions: Map<String, AttachedSessionState> = emptyMap(),
    val highRiskGrantStatus: HighRiskGrantStatus = HighRiskGrantStatus.UNKNOWN,
    val lastHighRiskRefusal: HighRiskRefusalInfo? = null,
)

fun isInlineVoiceDictationAvailable(
    voiceCaptureSeam: VoiceCaptureSeam?,
    inlineVoiceSeam: InlineVoiceDictationSeam?,
): Boolean = inlineVoiceSeam?.isAvailable == true ||
    (voiceCaptureSeam?.isAvailable == true && voiceCaptureSeam.supportsInlineDictation)
