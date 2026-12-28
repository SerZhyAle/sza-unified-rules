package com.sza.pqcontrol.domain.sessions

import androidx.annotation.StringRes
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.Locale

const val DEFAULT_MAX_TERMINAL_LINES = 500
const val DEFAULT_MAX_CHAT_ITEMS = 400
const val DEFAULT_MAX_TOOL_DETAIL_LINES = 32
const val MAX_LAUNCH_PROMPT_CHARS = 16_384

@Serializable
enum class RemoteAgentRuntime(
    val wireName: String,
    private val fixedDisplayName: String? = null,
    @StringRes val displayNameRes: Int? = null,
) {
    @SerialName("claude")
    CLAUDE("claude", fixedDisplayName = "Claude"),

    @SerialName("codex")
    CODEX("codex", fixedDisplayName = "Codex"),

    @SerialName("gemini")
    GEMINI("gemini", fixedDisplayName = "Gemini"),

    @SerialName("antigravity")
    ANTIGRAVITY("antigravity", fixedDisplayName = "Antigravity"),

    @SerialName("single-pass-robot")
    SINGLE_PASS_ROBOT("single-pass-robot", displayNameRes = R.string.session_runtime_single_pass_robot);

    fun displayName(text: AppText): String =
        displayNameRes?.let(text::get) ?: fixedDisplayName.orEmpty()

    companion object {
        fun fromWire(raw: String?): RemoteAgentRuntime? {
            val normalized = raw?.trim()?.lowercase(Locale.US).orEmpty()
            if (normalized.isEmpty()) return null
            return when (normalized) {
                "claude" -> CLAUDE
                "codex" -> CODEX
                "gemini" -> GEMINI
                "antigravity", "agy" -> ANTIGRAVITY
                "single-pass-robot", "single_pass_robot", "robot" -> SINGLE_PASS_ROBOT
                else -> null
            }
        }
    }
}

@Serializable
enum class RemoteSessionStopMode(
    val wireName: String,
    @StringRes val displayNameRes: Int,
) {
    @SerialName("interrupt")
    INTERRUPT("interrupt", R.string.session_stop_mode_interrupt),

    @SerialName("graceful")
    GRACEFUL("graceful", R.string.session_stop_mode_graceful);

    fun displayName(text: AppText): String = text.get(displayNameRes)

    companion object {
        fun fromWire(raw: String?): RemoteSessionStopMode? {
            val normalized = raw?.trim()?.lowercase(Locale.US).orEmpty()
            return entries.firstOrNull { it.wireName == normalized }
        }
    }
}

@Serializable
enum class RemoteSessionSpecialKey(
    val wireName: String,
    private val fixedLabel: String? = null,
    @StringRes val labelRes: Int? = null,
) {
    @SerialName("tab")
    TAB("tab", fixedLabel = "Tab"),

    @SerialName("ctrl-c")
    CTRL_C("ctrl-c", fixedLabel = "Ctrl+C"),

    @SerialName("esc")
    ESC("esc", fixedLabel = "Esc"),

    @SerialName("up")
    UP("up", labelRes = R.string.session_key_up),

    @SerialName("down")
    DOWN("down", labelRes = R.string.session_key_down),

    @SerialName("left")
    LEFT("left", labelRes = R.string.session_key_left),

    @SerialName("right")
    RIGHT("right", labelRes = R.string.session_key_right),

    @SerialName("enter")
    ENTER("enter", fixedLabel = "Enter");

    fun label(text: AppText): String =
        labelRes?.let(text::get) ?: fixedLabel.orEmpty()

    companion object {
        fun fromWire(raw: String?): RemoteSessionSpecialKey? {
            val normalized = raw?.trim()?.lowercase(Locale.US).orEmpty()
            return entries.firstOrNull { it.wireName == normalized }
        }
    }
}

@Serializable
data class RemoteSessionLaunchRequest(
    val projectKey: String,
    val runtime: RemoteAgentRuntime,
    val workflowPreset: String? = null,
    val ticketId: String? = null,
    val customPrompt: String? = null,
) {
    fun validate(text: AppText): String? {
        val project = projectKey.trim()
        if (project.isEmpty()) {
            return text.get(R.string.session_validate_project_required)
        }
        if (project == "*" || project.equals("all", ignoreCase = true)) {
            return text.get(R.string.session_validate_wildcard_forbidden)
        }
        if (hasUnsafePathOrControl(project)) {
            return text.get(R.string.session_validate_project_invalid_chars)
        }
        val ticket = ticketId?.trim().orEmpty()
        if (ticket.isNotEmpty() && hasUnsafePathOrControl(ticket)) {
            return text.get(R.string.session_validate_ticket_invalid_chars)
        }
        val prompt = customPrompt.orEmpty()
        if (prompt.length > MAX_LAUNCH_PROMPT_CHARS) {
            return text.get(R.string.session_validate_prompt_too_long, MAX_LAUNCH_PROMPT_CHARS)
        }
        return null
    }

    fun toWireArgs(): Map<String, String> = buildMap {
        put("project", projectKey.trim())
        put("runtime", runtime.wireName)
        ticketId?.trim()?.takeIf { it.isNotEmpty() }?.let { put("ticket", it) }
        workflowPreset?.trim()?.takeIf { it.isNotEmpty() }?.let { put("preset", it) }
        customPrompt?.trim()?.takeIf { it.isNotEmpty() }?.let { put("prompt", it) }
    }

    companion object {
        private fun hasUnsafePathOrControl(value: String): Boolean {
            if (value.contains("..") || value.contains('/') || value.contains('\\')) return true
            return value.any { it.code < 0x20 || it.code == 0x7F }
        }
    }
}

@Serializable
enum class DesktopSessionState {
    STARTING,
    RUNNING,
    WAITING_FOR_INPUT,
    STOPPING,
    EXITED,
    FAILED,
    TERMINATED,
    UNKNOWN;

    val isAmberWaiting: Boolean
        get() = this == WAITING_FOR_INPUT

    val isTerminal: Boolean
        get() = this == EXITED || this == FAILED || this == TERMINATED

    val isActive: Boolean
        get() = this == STARTING || this == RUNNING || this == WAITING_FOR_INPUT || this == STOPPING

    companion object {
        fun fromWire(
            stateRaw: String?,
            waitingFlag: Boolean,
            reason: String? = null,
        ): DesktopSessionState {
            val state = stateRaw?.trim()?.lowercase(Locale.US).orEmpty()
            val normReason = reason?.trim()?.lowercase(Locale.US).orEmpty()
            return when (state) {
                "exited" -> EXITED
                "failed" -> FAILED
                "terminated" -> TERMINATED
                "stopping" -> STOPPING
                else -> when {
                    waitingFlag || state.contains("waiting") || normReason.contains("waiting") -> WAITING_FOR_INPUT
                    state == "starting" -> STARTING
                    state == "running" || state == "active" -> RUNNING
                    else -> UNKNOWN
                }
            }
        }
    }
}

@Serializable
data class LiveDesktopSession(
    val sessionId: String,
    val projectKey: String,
    val ticketId: String = "",
    val runtime: RemoteAgentRuntime? = null,
    val runtimeLabel: String = "",
    val workflowPreset: String = "",
    val title: String = "",
    val sessionType: String = "",
    val state: DesktopSessionState = DesktopSessionState.RUNNING,
    val isWaitingForInput: Boolean = (state == DesktopSessionState.WAITING_FOR_INPUT),
    val columns: Int = 0,
    val rows: Int = 0,
    val processId: Int = 0,
    val exitCode: Int? = null,
    val latestSequence: Long = 0L,
    val updatedAtUtc: String = "",
) {
    val isActive: Boolean
        get() = state.isActive

    val displayTitle: String
        get() = when {
            title.isNotBlank() -> title
            ticketId.isNotBlank() -> "$projectKey: $ticketId"
            else -> "$projectKey ($sessionId)"
        }
}

object LiveDesktopSessionOrder {
    val WAITING_FIRST: Comparator<LiveDesktopSession> = compareByDescending<LiveDesktopSession> {
        it.state.isAmberWaiting || (it.isWaitingForInput && !it.state.isTerminal && it.state != DesktopSessionState.STOPPING)
    }
        .thenByDescending { it.isActive }
        .thenByDescending { it.updatedAtUtc }
        .thenBy { it.sessionId }
}

enum class SessionViewMode {
    CHAT_STREAM,
    RAW_TERMINAL,
}

enum class ToolCallStatus {
    RUNNING,
    COMPLETED,
    FAILED,
}

enum class SessionErrorSeverity {
    WARNING,
    ERROR,
}

sealed interface SessionChatItem {
    val id: String
    val seq: Long
    val timestampUtc: String

    data class AgentMessage(
        override val id: String,
        override val seq: Long,
        override val timestampUtc: String,
        val text: String,
        val isPromptQuestion: Boolean = false,
    ) : SessionChatItem

    data class ToolCallPill(
        override val id: String,
        override val seq: Long,
        override val timestampUtc: String,
        val toolName: String,
        val summary: String,
        val details: String,
        val status: ToolCallStatus = ToolCallStatus.COMPLETED,
        val isExpandedByDefault: Boolean = false,
    ) : SessionChatItem

    data class ErrorBlock(
        override val id: String,
        override val seq: Long,
        override val timestampUtc: String,
        val title: String,
        val body: String,
        val severity: SessionErrorSeverity = SessionErrorSeverity.ERROR,
    ) : SessionChatItem

    data class QuickPromptChip(
        override val id: String,
        override val seq: Long,
        override val timestampUtc: String,
        val label: String,
        val inputText: String,
        val specialKey: RemoteSessionSpecialKey? = null,
    ) : SessionChatItem

    data class StatusNotice(
        override val id: String,
        override val seq: Long,
        override val timestampUtc: String,
        val state: DesktopSessionState,
        val message: String,
    ) : SessionChatItem
}

enum class TerminalSemanticColor {
    DEFAULT,
    MUTED,
    PRIMARY,
    ACCENT,
    INFO,
    SUCCESS,
    WARNING,
    DANGER,
}

@Serializable
data class TerminalTextSpan(
    val text: String,
    val color: TerminalSemanticColor = TerminalSemanticColor.DEFAULT,
    val bold: Boolean = false,
    val dim: Boolean = false,
    val underline: Boolean = false,
)

@Serializable
data class RawTerminalLine(
    val lineNumber: Long,
    val seq: Long,
    val plainText: String,
    val spans: List<TerminalTextSpan>,
)

@Serializable
data class RawTerminalBufferSnapshot(
    val lines: List<RawTerminalLine> = emptyList(),
    val maxLines: Int = DEFAULT_MAX_TERMINAL_LINES,
    val droppedLineCount: Long = 0L,
    val partialLinePlainText: String = "",
    val partialLineSpans: List<TerminalTextSpan> = emptyList(),
) {
    val visibleLines: List<RawTerminalLine>
        get() {
            if (partialLinePlainText.isEmpty()) return lines
            val nextNumber = (lines.lastOrNull()?.lineNumber ?: droppedLineCount) + 1L
            val lastSeq = lines.lastOrNull()?.seq ?: 0L
            val partial = RawTerminalLine(
                lineNumber = nextNumber,
                seq = lastSeq,
                plainText = partialLinePlainText,
                spans = if (partialLineSpans.isEmpty()) {
                    listOf(TerminalTextSpan(partialLinePlainText))
                } else {
                    partialLineSpans
                },
            )
            return lines + partial
        }
}

enum class HighRiskGrantStatus {
    UNKNOWN,
    GRANTED,
    MISSING_GRANT,
    AUTH_REJECTED,
    OFFLINE,
}

enum class RequiredGrantTier {
    READ_ONLY,
    HIGH_RISK,
}

@Serializable
data class HighRiskRefusalInfo(
    val verb: String,
    val reason: String,
    val httpEquivalentCode: Int = 403,
    val requiredTier: RequiredGrantTier = RequiredGrantTier.HIGH_RISK,
    val requiresPcGrant: Boolean = true,
    val userGuidance: String,
    val canSelfWiden: Boolean = false,
)

enum class SessionSyncStatus {
    IDLE,
    ATTACHING,
    LIVE,
    RECONNECTING_CATCH_UP,
    RESYNC_GAP_DETECTED,
    OFFLINE_DESKTOP_ALIVE,
    AUTH_REJECTED,
    MISSING_GRANT,
}

data class AttachedSessionState(
    val session: LiveDesktopSession,
    val syncStatus: SessionSyncStatus = SessionSyncStatus.IDLE,
    val viewMode: SessionViewMode = SessionViewMode.CHAT_STREAM,
    val lastAppliedSeq: Long = 0L,
    val oldestKnownSeq: Long = 0L,
    val resyncGapDetected: Boolean = false,
    val truncatedOnServer: Boolean = false,
    val chatItems: List<SessionChatItem> = emptyList(),
    val quickPromptChips: List<SessionChatItem.QuickPromptChip> = emptyList(),
    val rawTerminal: RawTerminalBufferSnapshot = RawTerminalBufferSnapshot(),
    val waitingForInputHint: Boolean = false,
    val lastErrorNotice: String? = null,
    val highRiskGrantStatus: HighRiskGrantStatus = HighRiskGrantStatus.UNKNOWN,
    val lastHighRiskRefusal: HighRiskRefusalInfo? = null,
)

sealed interface RemoteSessionOpResult<out T> {
    data class Success<out T>(
        val data: T,
        val requestId: String = "",
    ) : RemoteSessionOpResult<T>

    data class HighRiskGrantRequired(
        val refusal: HighRiskRefusalInfo,
    ) : RemoteSessionOpResult<Nothing>

    data class AuthRejected(
        val kind: com.sza.pqcontrol.domain.model.AuthRejectionKind,
        val reason: String,
        val httpEquivalentCode: Int = 401,
    ) : RemoteSessionOpResult<Nothing>

    data class Offline(
        val reason: com.sza.pqcontrol.domain.model.OfflineReason,
        val detail: String? = null,
        val desktopSessionPreserved: Boolean = true,
    ) : RemoteSessionOpResult<Nothing>

    data class InvalidInput(
        val reason: String,
    ) : RemoteSessionOpResult<Nothing>

    data class Failed(
        val outcome: String,
        val exitCode: Int,
        val reason: String,
    ) : RemoteSessionOpResult<Nothing>
}
