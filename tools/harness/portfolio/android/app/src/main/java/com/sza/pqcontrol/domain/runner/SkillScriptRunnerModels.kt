package com.sza.pqcontrol.domain.runner

import androidx.annotation.StringRes
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.sessions.HighRiskGrantStatus
import com.sza.pqcontrol.domain.sessions.HighRiskRefusalInfo
import com.sza.pqcontrol.domain.sessions.RequiredGrantTier
import com.sza.pqcontrol.domain.sessions.SessionAccessGateResolver
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.ui.shell.AdaptiveShellLayoutResolver
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import java.util.Locale

const val RUNNER_VERB_SKILLS_LIST = "skills list"
const val RUNNER_VERB_SCRIPTS_LIST = "scripts list"
const val RUNNER_VERB_SKILL_RUN = "skill run"
const val RUNNER_VERB_SCRIPT_RUN = "script run"
const val MAX_RUN_OUTPUT_LINES = 250
const val MAX_PARAM_VALUE_CHARS = 512

enum class RunnerEntryKind(@StringRes val sectionTitleRes: Int) {
    SAFE_SKILL(R.string.runner_kind_safe_skills),
    PROJECT_SCRIPT(R.string.runner_kind_project_scripts),
}

enum class RunnerParameterKind {
    PROJECT,
    TICKET,
    ENUM,
    BOOLEAN,
    INTEGER,
    STRING;

    companion object {
        fun fromWire(raw: String?): RunnerParameterKind = when (raw?.trim()?.lowercase(Locale.US).orEmpty()) {
            "project", "repo" -> PROJECT
            "ticket", "ticket-id", "ticketid" -> TICKET
            "enum", "choice", "select" -> ENUM
            "bool", "boolean", "flag" -> BOOLEAN
            "int", "integer", "number" -> INTEGER
            else -> STRING
        }
    }
}

enum class RunnerImpactLevel(@StringRes val labelRes: Int) {
    SAFE(R.string.runner_impact_safe),
    HIGH_IMPACT(R.string.runner_impact_high),
    FORBIDDEN_ONE_WAY_RELEASE(R.string.runner_impact_forbidden_release),
}

enum class RunnerFilter(@StringRes val labelRes: Int) {
    ALL(R.string.runner_filter_all),
    SKILLS_ONLY(R.string.runner_filter_skills),
    SCRIPTS_ONLY(R.string.runner_filter_scripts),
    CURRENT_PROJECT(R.string.runner_filter_current_project),
}

enum class RunnerExecutionStatus(@StringRes val labelRes: Int) {
    QUEUED(R.string.runner_status_queued),
    AWAITING_PC_CONFIRM(R.string.runner_status_awaiting_pc),
    CONSOLE_OPENED(R.string.runner_status_console_opened),
    RUNNING(R.string.runner_status_running),
    SUCCEEDED(R.string.runner_status_succeeded),
    FAILED(R.string.runner_status_failed),
    REFUSED(R.string.runner_status_refused);

    val isTerminal: Boolean
        get() = this == SUCCEEDED || this == FAILED || this == REFUSED
}

enum class RunnerFeedbackTone {
    INFO,
    SUCCESS,
    WARNING,
    ERROR,
}

enum class RunnerPaneMode {
    TWO_PANE,
    STACKED_LIST,
}

data class RunnerParameterSchema(
    val name: String,
    val label: String,
    val kind: RunnerParameterKind,
    val required: Boolean = false,
    val defaultValue: String = "",
    val options: List<String> = emptyList(),
    val description: String = "",
)

data class SkillOrScriptCatalogItem(
    val id: String,
    val kind: RunnerEntryKind,
    val displayName: String,
    val description: String = "",
    val category: String = "",
    val projectKey: String? = null,
    val parameters: List<RunnerParameterSchema> = emptyList(),
    val requiresDoubleConfirmation: Boolean = false,
    val requiresPcConfirm: Boolean = (kind == RunnerEntryKind.PROJECT_SCRIPT),
    val isOneWayRelease: Boolean = false,
    val impactLevel: RunnerImpactLevel = RunnerImpactLevel.SAFE,
)

data class SkillScriptCatalogSnapshot(
    val skills: List<SkillOrScriptCatalogItem> = emptyList(),
    val scripts: List<SkillOrScriptCatalogItem> = emptyList(),
    val allowRawShellRemote: Boolean = false,
    val fetchedAtEpochMs: Long? = null,
) {
    val allItems: List<SkillOrScriptCatalogItem>
        get() = skills + scripts

    fun containsDiscovered(item: SkillOrScriptCatalogItem): Boolean {
        val list = if (item.kind == RunnerEntryKind.SAFE_SKILL) skills else scripts
        return list.any { it.id.equals(item.id.trim(), ignoreCase = true) }
    }
}

data class RunnerLaunchDraft(
    val item: SkillOrScriptCatalogItem,
    val selectedProjectKey: String = "",
    val selectedTicketId: String = "",
    val parameterValues: Map<String, String> = emptyMap(),
    val validationError: String? = null,
    val isSubmitting: Boolean = false,
)

data class RunnerOutputLine(
    val lineNumber: Long,
    val seq: Long,
    val text: String,
    val timestampUtc: String,
)

data class ActiveRunnerExecution(
    val runId: String,
    val itemId: String,
    val itemTitle: String,
    val kind: RunnerEntryKind,
    val projectKey: String,
    val status: RunnerExecutionStatus,
    val statusMessage: String,
    val sessionId: String? = null,
    val exitCode: Int? = null,
    val startedAtUtc: String = "",
    val updatedAtUtc: String = "",
    val outputLines: List<RunnerOutputLine> = emptyList(),
    val droppedLineCount: Long = 0L,
    val awaitingPcConfirm: Boolean = false,
)

data class RunnerUiFeedback(
    val message: String,
    val tone: RunnerFeedbackTone,
)

sealed interface RunnerDoubleConfirmStep {
    data object Idle : RunnerDoubleConfirmStep

    data class AwaitingFirstConfirm(
        val item: SkillOrScriptCatalogItem,
        val actionLabel: String,
        val targetId: String,
        val projectKey: String,
        val parameterSummary: String,
        val wireArgs: Map<String, String>,
    ) : RunnerDoubleConfirmStep

    data class AwaitingSecondConfirm(
        val item: SkillOrScriptCatalogItem,
        val actionLabel: String,
        val targetId: String,
        val projectKey: String,
        val parameterSummary: String,
        val wireArgs: Map<String, String>,
        val firstId: String,
        val firstAtEpochMs: Long,
    ) : RunnerDoubleConfirmStep
}

sealed interface RunnerAccessGate {
    data object Ready : RunnerAccessGate

    data class Offline(
        val reason: String,
        val isReadOnly: Boolean = true,
    ) : RunnerAccessGate

    data class MissingHighRiskGrant(
        val refusal: HighRiskRefusalInfo,
        val guidanceSteps: List<String>,
    ) : RunnerAccessGate

    data class AuthRejected(
        val reason: String,
    ) : RunnerAccessGate
}

object RunnerAccessGateResolver {
    fun resolve(
        connectionState: ConnectionState,
        highRiskGrantStatus: HighRiskGrantStatus,
        lastHighRiskRefusal: HighRiskRefusalInfo?,
        text: AppText,
    ): RunnerAccessGate = when (connectionState) {
        is ConnectionState.Offline -> RunnerAccessGate.Offline(
            reason = connectionState.detail?.takeIf { it.isNotBlank() }
                ?: text.get(R.string.runner_gate_offline_default),
            isReadOnly = true,
        )

        is ConnectionState.Connecting -> RunnerAccessGate.Offline(
            reason = text.get(R.string.runner_gate_connecting),
            isReadOnly = true,
        )

        ConnectionState.Unpaired -> RunnerAccessGate.Offline(
            reason = text.get(R.string.runner_gate_unpaired),
            isReadOnly = true,
        )

        is ConnectionState.AuthRejected -> RunnerAccessGate.AuthRejected(
            reason = connectionState.reason.ifBlank {
                text.get(R.string.runner_gate_auth_rejected_default)
            },
        )

        is ConnectionState.Connected -> {
            if (highRiskGrantStatus == HighRiskGrantStatus.MISSING_GRANT) {
                val refusal = lastHighRiskRefusal ?: HighRiskRefusalInfo(
                    verb = RUNNER_VERB_SKILL_RUN,
                    reason = "high-risk-grant-required",
                    httpEquivalentCode = 403,
                    requiredTier = RequiredGrantTier.HIGH_RISK,
                    requiresPcGrant = true,
                    userGuidance = text.get(R.string.runner_gate_missing_high_risk),
                    canSelfWiden = false,
                )
                RunnerAccessGate.MissingHighRiskGrant(
                    refusal = refusal.copy(canSelfWiden = false),
                    guidanceSteps = SessionAccessGateResolver.highRiskPcGuidanceSteps(text),
                )
            } else {
                RunnerAccessGate.Ready
            }
        }
    }
}

object AdaptiveRunnerLayoutResolver {
    fun resolve(widthBucket: WindowWidthBucket): RunnerPaneMode {
        val shellLayout = AdaptiveShellLayoutResolver.resolve(widthBucket)
        return if (shellLayout.isTwoPaneProjectsEnabled) {
            RunnerPaneMode.TWO_PANE
        } else {
            RunnerPaneMode.STACKED_LIST
        }
    }
}

data class GroupedRunnerCatalog(
    val safeSkills: List<SkillOrScriptCatalogItem> = emptyList(),
    val projectScripts: List<SkillOrScriptCatalogItem> = emptyList(),
) {
    val totalCount: Int
        get() = safeSkills.size + projectScripts.size
}

data class GuidedRunnerPanelState(
    val isOpen: Boolean = false,
    val projectFilterKey: String? = null,
    val filter: RunnerFilter = RunnerFilter.ALL,
    val searchQuery: String = "",
    val isRefreshing: Boolean = false,
    val catalog: SkillScriptCatalogSnapshot = SkillScriptCatalogSnapshot(),
    val selectedDraft: RunnerLaunchDraft? = null,
    val doubleConfirmStep: RunnerDoubleConfirmStep = RunnerDoubleConfirmStep.Idle,
    val activeRun: ActiveRunnerExecution? = null,
    val recentRuns: List<ActiveRunnerExecution> = emptyList(),
    val feedback: RunnerUiFeedback? = null,
    val highRiskGrantStatus: HighRiskGrantStatus = HighRiskGrantStatus.UNKNOWN,
    val lastHighRiskRefusal: HighRiskRefusalInfo? = null,
)
