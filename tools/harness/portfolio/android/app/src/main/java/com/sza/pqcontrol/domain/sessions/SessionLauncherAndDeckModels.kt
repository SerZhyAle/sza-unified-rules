package com.sza.pqcontrol.domain.sessions

import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.ui.shell.AdaptiveShellLayoutResolver
import com.sza.pqcontrol.ui.shell.VoiceCaptureSeam
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import java.time.Instant
import java.util.Locale

enum class SessionWorkflowPreset(
    val wireName: String,
    val displayName: String,
    val description: String,
) {
    SPEC_TO_AUDIT(
        wireName = "spec-to-audit",
        displayName = "Spec to Audit",
        description = "Full lifecycle from spec through self-audit",
    ),
    IMPLEMENT(
        wireName = "implement",
        displayName = "Implement",
        description = "Implement planned steps and run fast checks",
    ),
    FIX_BUG(
        wireName = "fix-bug",
        displayName = "Fix Bug",
        description = "Investigate and fix a focused bug",
    ),
    AUDIT(
        wireName = "audit",
        displayName = "Audit Only",
        description = "Run static adversarial audit against acceptance criteria",
    ),
    PRIVATE_CHAT(
        wireName = "private-chat",
        displayName = "Private Project Chat",
        description = "Open an interactive project session with no fixed workflow",
    ),
    CUSTOM(
        wireName = "custom",
        displayName = "Custom Prompt",
        description = "Send a custom typed or dictated instruction",
    );

    companion object {
        fun fromWire(raw: String?): SessionWorkflowPreset? {
            val normalized = raw?.trim()?.lowercase(Locale.US).orEmpty()
            if (normalized.isEmpty()) return null
            return entries.firstOrNull { it.wireName == normalized }
        }

        fun displayLabel(raw: String?): String {
            val trimmed = raw?.trim().orEmpty()
            if (trimmed.isEmpty()) return ""
            return fromWire(trimmed)?.displayName ?: trimmed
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

    fun validate(): String? {
        val baseError = toLaunchRequest().validate()
        if (baseError != null) return baseError
        if (isCustomPromptRequired && customPrompt.trim().isEmpty()) {
            return "Enter a custom prompt or pick a workflow preset."
        }
        return null
    }
}

enum class LiveSessionsFilter(val label: String) {
    ALL("All Active"),
    WAITING_ONLY("Waiting for Input"),
    CURRENT_PROJECT("Current Project"),
    INCLUDE_FINISHED("Include Finished"),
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
        return runCatching { Instant.parse(trimmed).toEpochMilli() }.getOrNull()
    }

    fun formatElapsed(sinceEpochMs: Long?, nowEpochMs: Long): String {
        if (sinceEpochMs == null || sinceEpochMs <= 0L) return "live"
        val deltaSec = ((nowEpochMs - sinceEpochMs) / 1_000L).coerceAtLeast(0L)
        return when {
            deltaSec < 10L -> "just now"
            deltaSec < 60L -> "${deltaSec}s"
            deltaSec < 3_600L -> "${deltaSec / 60L}m"
            deltaSec < 86_400L -> {
                val hours = deltaSec / 3_600L
                val minutes = (deltaSec % 3_600L) / 60L
                "${hours}h ${minutes}m"
            }
            else -> {
                val days = deltaSec / 86_400L
                val hours = (deltaSec % 86_400L) / 3_600L
                "${days}d ${hours}h"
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
                    val runtimeText = session.runtime?.displayName ?: session.runtimeLabel
                    val presetText = SessionWorkflowPreset.displayLabel(session.workflowPreset)
                    session.displayTitle.lowercase(Locale.US).contains(normSearch) ||
                        session.projectKey.lowercase(Locale.US).contains(normSearch) ||
                        session.ticketId.lowercase(Locale.US).contains(normSearch) ||
                        runtimeText.lowercase(Locale.US).contains(normSearch) ||
                        presetText.lowercase(Locale.US).contains(normSearch) ||
                        session.sessionId.lowercase(Locale.US).contains(normSearch)
                }
            }
            .sortedWith(LiveDesktopSessionOrder.WAITING_FIRST)
            .map { session ->
                val waiting = isWaitingForInput(session)
                val runtimeText = session.runtime?.displayName
                    ?: session.runtimeLabel.trim().ifEmpty { "Agent" }
                val presetText = SessionWorkflowPreset.displayLabel(session.workflowPreset)
                val elapsed = formatElapsed(parseUtcEpochMs(session.updatedAtUtc), nowEpochMs)
                val statusText = when {
                    waiting -> "Waiting for input"
                    session.state == DesktopSessionState.STARTING -> "Starting"
                    session.state == DesktopSessionState.RUNNING -> "Running"
                    session.state == DesktopSessionState.STOPPING -> "Stopping"
                    session.state == DesktopSessionState.EXITED -> "Exited"
                    session.state == DesktopSessionState.FAILED -> "Failed"
                    session.state == DesktopSessionState.TERMINATED -> "Terminated"
                    else -> "Live"
                }
                val accessibleCue = if (waiting) {
                    "Waiting for input - tap to attach and reply"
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
    val HIGH_RISK_PC_GUIDANCE_STEPS: List<String> = listOf(
        "1. Open PQShell on your PC.",
        "2. Open External Control -> Device Grants.",
        "3. Select this paired Android device.",
        "4. Enable High-Risk Control explicitly (this phone never self-widens permissions).",
    )

    fun resolve(
        connectionState: ConnectionState,
        highRiskGrantStatus: HighRiskGrantStatus,
        lastHighRiskRefusal: HighRiskRefusalInfo?,
    ): SessionAccessGate = when (connectionState) {
        is ConnectionState.Offline -> SessionAccessGate.Offline(
            reason = connectionState.detail?.takeIf { it.isNotBlank() }
                ?: "PC bridge is offline. Active desktop sessions keep running on your PC.",
            desktopSessionsPreserved = true,
        )

        is ConnectionState.Connecting -> SessionAccessGate.Offline(
            reason = "Connecting to PQShell bridge.. Active desktop sessions keep running on your PC.",
            desktopSessionsPreserved = true,
        )

        ConnectionState.Unpaired -> SessionAccessGate.Offline(
            reason = "Pair PQShell over direct TLS in Settings before launching or attaching to remote sessions.",
            desktopSessionsPreserved = true,
        )

        is ConnectionState.AuthRejected -> SessionAccessGate.AuthRejected(
            reason = connectionState.reason.ifBlank {
                "Device authentication was rejected by PQShell. Re-pair from External Control on your PC."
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
                    userGuidance = "High-Risk Control grant is required in PQShell External Control on your PC.",
                    canSelfWiden = false,
                )
                SessionAccessGate.MissingHighRiskGrant(
                    refusal = refusal.copy(canSelfWiden = false),
                    guidanceSteps = HIGH_RISK_PC_GUIDANCE_STEPS,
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
