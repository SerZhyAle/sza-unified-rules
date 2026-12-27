package com.sza.pqcontrol.domain.sessions

import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.ui.shell.AdaptiveShellLayoutResolver
import com.sza.pqcontrol.ui.shell.VoiceCaptureSeam
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import java.time.Instant
import java.time.OffsetDateTime
import java.util.Locale

enum class SessionWorkflowPreset(
    val wireName: String,
    val displayName: String,
    val description: String,
) {
    SPEC_TO_AUDIT(
        wireName = "spec-to-audit",
        displayName = "Спека до аудита",
        description = "Полный цикл от спецификации до самоаудита",
    ),
    IMPLEMENT(
        wireName = "implement",
        displayName = "Реализация",
        description = "Выполнить запланированные шаги и быстрые проверки",
    ),
    FIX_BUG(
        wireName = "fix-bug",
        displayName = "Исправить баг",
        description = "Разобраться и исправить точечную ошибку",
    ),
    AUDIT(
        wireName = "audit",
        displayName = "Только аудит",
        description = "Выполнить статический аудит по критериям приёмки",
    ),
    PRIVATE_CHAT(
        wireName = "private-chat",
        displayName = "Чат по проекту",
        description = "Открыть интерактивную сессию проекта без жёсткого сценария",
    ),
    CUSTOM(
        wireName = "custom",
        displayName = "Свой запрос",
        description = "Отправить произвольную текстовую или надиктованную инструкцию",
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
            return "Введите свой запрос или выберите сценарий."
        }
        return null
    }
}

enum class LiveSessionsFilter(val label: String) {
    ALL("Все активные"),
    WAITING_ONLY("Ждут ответа"),
    CURRENT_PROJECT("Текущий проект"),
    INCLUDE_FINISHED("С завершёнными"),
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

    fun formatElapsed(sinceEpochMs: Long?, nowEpochMs: Long): String {
        if (sinceEpochMs == null || sinceEpochMs <= 0L) return "активна"
        val deltaSec = ((nowEpochMs - sinceEpochMs) / 1_000L).coerceAtLeast(0L)
        return when {
            deltaSec < 10L -> "только что"
            deltaSec < 60L -> "${deltaSec} с"
            deltaSec < 3_600L -> "${deltaSec / 60L} мин"
            deltaSec < 86_400L -> {
                val hours = deltaSec / 3_600L
                val minutes = (deltaSec % 3_600L) / 60L
                "${hours} ч ${minutes} мин"
            }
            else -> {
                val days = deltaSec / 86_400L
                val hours = (deltaSec % 86_400L) / 3_600L
                "${days} д ${hours} ч"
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
                        session.runtimeLabel.lowercase(Locale.US).contains(normSearch) ||
                        presetText.lowercase(Locale.US).contains(normSearch) ||
                        session.workflowPreset.lowercase(Locale.US).contains(normSearch) ||
                        session.sessionId.lowercase(Locale.US).contains(normSearch)
                }
            }
            .sortedWith(LiveDesktopSessionOrder.WAITING_FIRST)
            .map { session ->
                val waiting = isWaitingForInput(session)
                val runtimeText = session.runtime?.displayName
                    ?: session.runtimeLabel.trim().ifEmpty { "Агент" }
                val presetText = SessionWorkflowPreset.displayLabel(session.workflowPreset)
                val elapsed = formatElapsed(parseUtcEpochMs(session.updatedAtUtc), nowEpochMs)
                val statusText = when {
                    waiting -> "Ожидает ввода"
                    session.state == DesktopSessionState.STARTING -> "Запуск"
                    session.state == DesktopSessionState.RUNNING -> "В работе"
                    session.state == DesktopSessionState.STOPPING -> "Остановка"
                    session.state == DesktopSessionState.EXITED -> "Завершена"
                    session.state == DesktopSessionState.FAILED -> "Ошибка"
                    session.state == DesktopSessionState.TERMINATED -> "Прервана"
                    else -> "Активна"
                }
                val accessibleCue = if (waiting) {
                    "Ожидает ввода - нажмите, чтобы подключиться и ответить"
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
        "1. Откройте PQShell на ПК.",
        "2. Свяжите телефон заново в личном режиме или переключите режим доступа на ПК на Личный.",
        "3. Для строгого режима откройте External Control -> Device Grants и выберите этот телефон.",
        "4. Включите High-Risk Control на ПК (телефон никогда не расширяет права сам).",
    )

    fun resolve(
        connectionState: ConnectionState,
        highRiskGrantStatus: HighRiskGrantStatus,
        lastHighRiskRefusal: HighRiskRefusalInfo?,
    ): SessionAccessGate = when (connectionState) {
        is ConnectionState.Offline -> SessionAccessGate.Offline(
            reason = connectionState.detail?.takeIf { it.isNotBlank() }
                ?: "Мост ПК не в сети. Активные сессии продолжают работать на ПК.",
            desktopSessionsPreserved = true,
        )

        is ConnectionState.Connecting -> SessionAccessGate.Offline(
            reason = "Подключение к мосту PQShell.. Активные сессии продолжают работать на ПК.",
            desktopSessionsPreserved = true,
        )

        ConnectionState.Unpaired -> SessionAccessGate.Offline(
            reason = "Свяжите PQShell по прямому TLS в Настройках перед запуском или подключением к удалённым сессиям.",
            desktopSessionsPreserved = true,
        )

        is ConnectionState.AuthRejected -> SessionAccessGate.AuthRejected(
            reason = connectionState.reason.ifBlank {
                "PQShell отклонил аутентификацию устройства. Повторите привязку в External Control на ПК."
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
                    userGuidance = "В PQShell External Control на ПК нет разрешения High-Risk Control. Свяжите телефон заново или смените режим доступа на ПК.",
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
