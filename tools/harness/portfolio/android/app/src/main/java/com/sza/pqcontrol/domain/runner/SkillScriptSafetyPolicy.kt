package com.sza.pqcontrol.domain.runner

import com.sza.pqcontrol.domain.model.DoubleConfirmationProof
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.util.Locale

sealed interface RunnerSafetyVerdict {
    data object Allowed : RunnerSafetyVerdict
    data class RefusedOneWayRelease(val reason: String) : RunnerSafetyVerdict
    data class RefusedArbitraryShell(val reason: String) : RunnerSafetyVerdict
    data class RefusedUndiscoveredTarget(val reason: String) : RunnerSafetyVerdict
    data class RefusedInvalidInput(val reason: String) : RunnerSafetyVerdict
}

/**
 * Mirrors CANONR-1065 RemoteSessionLabPolicy.cs, RemoteCommandDispatcher.cs, and
 * RemotePermissionEvaluator.cs safety checks byte for byte.
 */
object SkillScriptSafetyPolicy {
    const val CONFIRMATION_MIN_GAP_MS = 1_000L
    const val CONFIRMATION_MAX_GAP_MS = 120_000L
    const val CONFIRMATION_MAX_AGE_MS = 300_000L

    private val SAFE_IDENTIFIER_REGEX = Regex("^[a-zA-Z0-9][a-zA-Z0-9:/._-]{0,63}$")

    private val FORBIDDEN_RELEASE_REGEX = Regex(
        "(^|[\\s:/._-])(release|publish|tag|push|upload|winget|msstore|google-play|deploy|setup)($|[\\s:/._-])",
        setOf(RegexOption.IGNORE_CASE),
    )

    private val HIGH_IMPACT_REGEX = Regex(
        "(^|[:/._-])(consolidate|reset|clean|wipe|delete|purge|prune|drop|archive|force|migrate|rollback|kill|destroy|uninstall)($|[:/._-])",
        setOf(RegexOption.IGNORE_CASE),
    )

    private val ANSI_ESCAPE_REGEX = Regex("\\u001B(?:\\[[0-?]*[ -/]*[@-~]|\\][^\\u0007\\u001B]*(?:\\u0007|\\u001B\\\\))")

    private val RAW_SHELL_ARG_KEYS = setOf(
        "command",
        "cmd",
        "shell",
        "raw",
        "raw-shell",
        "exec",
        "script-text",
        "powershell",
        "pwsh",
        "bash",
        "sh",
    )

    private val SHELL_INTERPRETER_NAMES = setOf(
        "pwsh",
        "pwsh.exe",
        "powershell",
        "powershell.exe",
        "cmd",
        "cmd.exe",
        "bash",
        "sh",
        "zsh",
        "wsl",
        "wsl.exe",
        "shell",
        "raw-shell",
        "exec",
        "eval",
        "run-shell",
    )

    fun containsShellMetacharacter(value: String): Boolean {
        if (value.isEmpty()) return false
        if (value.contains("$(")) return true
        for (ch in value) {
            if (ch == ';' || ch == '|' || ch == '&' || ch == '`' || ch == '\r' || ch == '\n' || ch == '>' || ch == '<') {
                return true
            }
        }
        return false
    }

    fun isForbiddenOneWayRelease(text: String): Boolean {
        if (text.isBlank()) return false
        return FORBIDDEN_RELEASE_REGEX.containsMatchIn(text)
    }

    fun isRawShellAttempt(targetId: String, args: Map<String, String>): Boolean {
        val cleanTarget = targetId.trim()
        if (cleanTarget.isNotEmpty()) {
            if (!SAFE_IDENTIFIER_REGEX.matches(cleanTarget)) return true
            val lowered = cleanTarget.lowercase(Locale.US)
            if (lowered in SHELL_INTERPRETER_NAMES) return true
            val colonIndex = lowered.indexOf(':')
            if (colonIndex > 0 && lowered.substring(0, colonIndex) in SHELL_INTERPRETER_NAMES) {
                return true
            }
        }

        for ((rawKey, rawValue) in args) {
            val key = rawKey.trim().lowercase(Locale.US)
            if (key in RAW_SHELL_ARG_KEYS) return true
            if (key == "confirm-first" || key == "confirm-second") continue
            if (containsShellMetacharacter(rawValue)) return true
            if (key == "skill" || key == "preset") {
                val valTrim = rawValue.trim()
                if (valTrim.isNotEmpty()) {
                    if (!SAFE_IDENTIFIER_REGEX.matches(valTrim)) return true
                    val valLower = valTrim.lowercase(Locale.US)
                    if (valLower in SHELL_INTERPRETER_NAMES) return true
                    val valColon = valLower.indexOf(':')
                    if (valColon > 0 && valLower.substring(0, valColon) in SHELL_INTERPRETER_NAMES) {
                        return true
                    }
                }
            }
        }
        return false
    }

    fun classifyImpact(
        id: String,
        explicitHighImpact: Boolean,
        explicitOneWayRelease: Boolean,
        description: String = "",
    ): RunnerImpactLevel {
        if (explicitOneWayRelease || isForbiddenOneWayRelease(id)) {
            return RunnerImpactLevel.FORBIDDEN_ONE_WAY_RELEASE
        }
        if (explicitHighImpact || HIGH_IMPACT_REGEX.containsMatchIn(id.trim())) {
            return RunnerImpactLevel.HIGH_IMPACT
        }
        if (description.isNotBlank() && isForbiddenOneWayRelease(description) && description.contains("public release", ignoreCase = true)) {
            return RunnerImpactLevel.FORBIDDEN_ONE_WAY_RELEASE
        }
        return RunnerImpactLevel.SAFE
    }

    fun isHighImpact(item: SkillOrScriptCatalogItem, args: Map<String, String>): Boolean {
        if (item.requiresDoubleConfirmation || item.impactLevel == RunnerImpactLevel.HIGH_IMPACT) {
            return true
        }
        if (HIGH_IMPACT_REGEX.containsMatchIn(item.id.trim())) {
            return true
        }
        for ((rawKey, rawValue) in args) {
            val key = rawKey.trim().lowercase(Locale.US)
            val value = rawValue.trim().lowercase(Locale.US)
            if ((key == "high-impact" || key == "requires-double-confirm") && value == "true") {
                return true
            }
        }
        return false
    }

    fun validateParameters(
        item: SkillOrScriptCatalogItem,
        projectKey: String,
        ticketId: String,
        values: Map<String, String>,
    ): String? {
        val cleanProject = projectKey.trim()
        if (cleanProject.isNotEmpty()) {
            val projectError = validateSafeToken("Проект", cleanProject)
            if (projectError != null) return projectError
            if (isForbiddenOneWayRelease(cleanProject)) {
                return "Слова одностороннего релиза или настройки запрещены в параметрах проекта."
            }
        }

        val cleanTicket = ticketId.trim()
        if (cleanTicket.isNotEmpty()) {
            val ticketError = validateSafeToken("Тикет", cleanTicket)
            if (ticketError != null) return ticketError
        }

        for (schema in item.parameters) {
            val rawValue = when (schema.kind) {
                RunnerParameterKind.PROJECT -> cleanProject.ifEmpty { values[schema.name].orEmpty().trim() }
                RunnerParameterKind.TICKET -> cleanTicket.ifEmpty { values[schema.name].orEmpty().trim() }
                else -> values[schema.name].orEmpty().trim()
            }

            if (schema.required && rawValue.isEmpty()) {
                return "Параметр '${schema.label}' обязателен."
            }
            if (rawValue.isEmpty()) continue

            if (rawValue.length > MAX_PARAM_VALUE_CHARS) {
                return "Параметр '${schema.label}' превышает лимит в $MAX_PARAM_VALUE_CHARS символов."
            }
            if (containsShellMetacharacter(rawValue)) {
                return "Параметр '${schema.label}' не может содержать управляющие символы оболочки."
            }
            if (rawValue.any { it.code < 0x20 || it.code == 0x7F }) {
                return "Параметр '${schema.label}' содержит недопустимые управляющие символы."
            }
            if (isForbiddenOneWayRelease(rawValue)) {
                return "Односторонние релизы и действия настройки заблокированы с телефона."
            }

            when (schema.kind) {
                RunnerParameterKind.PROJECT -> {
                    validateSafeToken(schema.label, rawValue)?.let { return it }
                }

                RunnerParameterKind.TICKET -> {
                    validateSafeToken(schema.label, rawValue)?.let { return it }
                }

                RunnerParameterKind.ENUM -> {
                    if (schema.options.isNotEmpty() && schema.options.none { it.equals(rawValue, ignoreCase = true) }) {
                        return "Параметр '${schema.label}' должен принимать одно из значений: ${schema.options.joinToString(", ")}."
                    }
                }

                RunnerParameterKind.BOOLEAN -> {
                    val lowered = rawValue.lowercase(Locale.US)
                    if (lowered != "true" && lowered != "false") {
                        return "Параметр '${schema.label}' должен быть true или false."
                    }
                }

                RunnerParameterKind.INTEGER -> {
                    if (rawValue.toLongOrNull() == null) {
                        return "Параметр '${schema.label}' должен быть целым числом."
                    }
                }

                RunnerParameterKind.STRING -> Unit
            }
        }
        return null
    }

    fun validateRunRequest(
        item: SkillOrScriptCatalogItem,
        catalog: SkillScriptCatalogSnapshot,
        wireArgs: Map<String, String>,
    ): RunnerSafetyVerdict {
        val targetId = item.id.trim()
        if (targetId.isEmpty()) {
            return RunnerSafetyVerdict.RefusedInvalidInput("Нужен ID целевого навыка или скрипта.")
        }

        // Unconditional Invariant 4 guard: silent one-way public releases are always refused,
        // even if raw shell were enabled on the PC.
        if (item.isOneWayRelease || item.impactLevel == RunnerImpactLevel.FORBIDDEN_ONE_WAY_RELEASE) {
            return RunnerSafetyVerdict.RefusedOneWayRelease("one-way-release-forbidden")
        }
        if (isForbiddenOneWayRelease(targetId)) {
            return RunnerSafetyVerdict.RefusedOneWayRelease("one-way-release-forbidden")
        }
        for ((rawKey, rawValue) in wireArgs) {
            val key = rawKey.trim().lowercase(Locale.US)
            if (key == "confirm-first" || key == "confirm-second") continue
            if (isForbiddenOneWayRelease(rawValue)) {
                return RunnerSafetyVerdict.RefusedOneWayRelease("one-way-release-forbidden")
            }
        }

        if (!catalog.allowRawShellRemote) {
            if (isRawShellAttempt(targetId, wireArgs)) {
                return RunnerSafetyVerdict.RefusedArbitraryShell("raw-shell-forbidden")
            }
            if (!catalog.containsDiscovered(item)) {
                return RunnerSafetyVerdict.RefusedUndiscoveredTarget("target-not-in-discovered-catalog")
            }
        } else if (!SAFE_IDENTIFIER_REGEX.matches(targetId)) {
            return RunnerSafetyVerdict.RefusedInvalidInput("Недопустимый идентификатор цели.")
        }

        return RunnerSafetyVerdict.Allowed
    }

    fun remainingCooldownMs(firstAtEpochMs: Long, nowEpochMs: Long): Long {
        val elapsed = (nowEpochMs - firstAtEpochMs).coerceAtLeast(0L)
        return (CONFIRMATION_MIN_GAP_MS - elapsed).coerceAtLeast(0L)
    }

    fun validateDoubleConfirmation(
        targetId: String,
        proof: DoubleConfirmationProof?,
        issuedAtEpochMs: Long,
    ): String? {
        if (proof == null) return "double-confirmation-required"
        if (proof.firstId.isBlank() || proof.secondId.isBlank()) return "double-confirmation-incomplete"
        if (proof.firstId == proof.secondId) return "double-confirmation-not-distinct"
        val gapMs = proof.secondAtEpochMs - proof.firstAtEpochMs
        if (gapMs < CONFIRMATION_MIN_GAP_MS) return "double-confirmation-too-close"
        if (gapMs > CONFIRMATION_MAX_GAP_MS) return "double-confirmation-too-far-apart"
        if (proof.secondAtEpochMs > issuedAtEpochMs) return "double-confirmation-after-request"
        if (issuedAtEpochMs - proof.firstAtEpochMs > CONFIRMATION_MAX_AGE_MS) return "double-confirmation-stale"
        if (proof.targetWorkerId.isBlank()) return "double-confirmation-incomplete"
        if (proof.targetWorkerId != targetId.trim()) return "double-confirmation-wrong-target"
        return null
    }

    fun buildDoubleConfirmationProof(
        step: RunnerDoubleConfirmStep.AwaitingSecondConfirm,
        nowEpochMs: Long,
        secondId: String,
    ): Pair<DoubleConfirmationProof?, String?> {
        val candidate = DoubleConfirmationProof(
            firstId = step.firstId,
            firstAtEpochMs = step.firstAtEpochMs,
            secondId = secondId,
            secondAtEpochMs = nowEpochMs,
            targetWorkerId = step.targetId.trim(),
        )
        val error = validateDoubleConfirmation(step.targetId, candidate, nowEpochMs)
        return if (error == null) candidate to null else null to error
    }

    fun buildParamsJson(
        item: SkillOrScriptCatalogItem,
        ticketId: String,
        parameterValues: Map<String, String>,
    ): String? {
        val entries = sortedMapOf<String, String>()
        val cleanTicket = ticketId.trim()
        if (cleanTicket.isNotEmpty()) {
            entries["ticket"] = cleanTicket
        }
        for (schema in item.parameters) {
            if (schema.kind == RunnerParameterKind.PROJECT) continue
            val value = when (schema.kind) {
                RunnerParameterKind.TICKET -> cleanTicket.ifEmpty { parameterValues[schema.name].orEmpty().trim() }
                else -> parameterValues[schema.name].orEmpty().trim()
            }
            if (value.isNotEmpty()) {
                entries[schema.name] = value
            }
        }
        for ((key, rawValue) in parameterValues) {
            val cleanKey = key.trim()
            val cleanValue = rawValue.trim()
            if (cleanKey.isNotEmpty() && cleanValue.isNotEmpty() && cleanKey !in entries) {
                entries[cleanKey] = cleanValue
            }
        }
        if (entries.isEmpty()) return null
        return JsonObject(entries.mapValues { (_, v) -> JsonPrimitive(v) }).toString()
    }

    fun stripAnsi(raw: String): String {
        if (raw.isEmpty()) return ""
        return ANSI_ESCAPE_REGEX.replace(raw, "").replace("\r", "")
    }

    private fun validateSafeToken(label: String, value: String): String? {
        if (value == "*" || value.equals("all", ignoreCase = true)) {
            return "$label не может быть групповым шаблоном."
        }
        if (value.contains("..") || value.contains('/') || value.contains('\\')) {
            return "$label содержит недопустимые символы пути."
        }
        if (value.any { it.code < 0x20 || it.code == 0x7F }) {
            return "$label содержит недопустимые управляющие символы."
        }
        if (containsShellMetacharacter(value)) {
            return "$label не может содержать управляющие символы оболочки."
        }
        return null
    }
}
