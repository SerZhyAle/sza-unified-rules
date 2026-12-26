package com.sza.pqcontrol.data.bridge

import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.OfflineReason

enum class AuthHandlingAction {
    NONE,
    REVOKED_OR_UNTRUSTED,
    MISSING_GRANT,
    BRIDGE_OFFLINE,
    TRANSIENT_FAILURE,
}

data class AuthClassification(
    val action: AuthHandlingAction,
    val rejectionKind: AuthRejectionKind? = null,
    val offlineReason: OfflineReason? = null,
    val shouldRetry: Boolean,
    val mustMarkRevoked: Boolean,
    val canWidenPermissions: Boolean = false,
    val httpEquivalentCode: Int? = null,
    val userMessage: String,
)

/**
 * Classifies CANONR-0943 outcome/reason codes and HTTP 401/403 equivalents.
 * Enforces zero silent retries on revoked keys or missing grants and never widens permissions.
 */
object BridgeAuthClassifier {
    fun classify(
        outcome: String,
        reason: String,
        httpStatusCode: Int? = null,
    ): AuthClassification {
        val normOutcome = outcome.trim().lowercase()
        val normReason = reason.trim().lowercase()

        if (httpStatusCode == 401 ||
            normReason == "device-revoked" ||
            normReason == "unknown-device" ||
            normReason == "key-changed" ||
            normOutcome == "sealed-failed"
        ) {
            val kind = when {
                normReason == "unknown-device" -> AuthRejectionKind.UNKNOWN_DEVICE
                normReason == "key-changed" -> AuthRejectionKind.KEY_CHANGED
                else -> AuthRejectionKind.REVOKED_DEVICE
            }
            val msg = when (kind) {
                AuthRejectionKind.UNKNOWN_DEVICE -> "Это устройство больше не зарегистрировано в PQShell. Выполните привязку заново на ПК."
                AuthRejectionKind.KEY_CHANGED -> "Ключ подписи устройства изменился. Выполните повторную привязку в PQShell на ПК."
                else -> "Доступ этого устройства отозван на ПК. Выполните повторную привязку в PQShell External Control."
            }
            return AuthClassification(
                action = AuthHandlingAction.REVOKED_OR_UNTRUSTED,
                rejectionKind = kind,
                shouldRetry = false,
                mustMarkRevoked = true,
                canWidenPermissions = false,
                httpEquivalentCode = 401,
                userMessage = msg,
            )
        }

        if (httpStatusCode == 403 ||
            normReason == "no-grant" ||
            normReason == "setup-is-local-only" ||
            (normOutcome == "not-permitted" && normReason != "listening-is-off")
        ) {
            val msg = if (normReason == "setup-is-local-only") {
                "Настройку разрешений можно менять только непосредственно на ПК."
            } else {
                "Нет разрешения в PQShell External Control. Свяжите телефон заново, переключите режим доступа на ПК на Личный или выдайте разрешение на ПК."
            }
            return AuthClassification(
                action = AuthHandlingAction.MISSING_GRANT,
                rejectionKind = AuthRejectionKind.MISSING_GRANT,
                shouldRetry = false,
                mustMarkRevoked = false,
                canWidenPermissions = false,
                httpEquivalentCode = 403,
                userMessage = msg,
            )
        }

        if (normReason == "listening-is-off" || normReason == "bridge-stopped") {
            return AuthClassification(
                action = AuthHandlingAction.BRIDGE_OFFLINE,
                offlineReason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                shouldRetry = true,
                mustMarkRevoked = false,
                canWidenPermissions = false,
                userMessage = "Приём подключений PQShell External Control выключен на ПК.",
            )
        }

        if (normOutcome == "done") {
            return AuthClassification(
                action = AuthHandlingAction.NONE,
                shouldRetry = false,
                mustMarkRevoked = false,
                canWidenPermissions = false,
                userMessage = "",
            )
        }

        return AuthClassification(
            action = AuthHandlingAction.TRANSIENT_FAILURE,
            shouldRetry = false,
            mustMarkRevoked = false,
            canWidenPermissions = false,
            userMessage = if (reason.isBlank()) "Ошибка запроса к мосту ($normOutcome)." else reason,
        )
    }

    fun toCommandOutcome(
        verb: String,
        response: WireResponse,
    ): BridgeCommandOutcome {
        val result = response.commandResult
        val outcome = result?.outcome ?: response.outcome
        val reason = result?.reason ?: response.reason
        val exitCode = result?.exitCode ?: response.exitCode
        val requestId = result?.requestId.orEmpty()

        val classification = classify(outcome, reason)
        return when (classification.action) {
            AuthHandlingAction.NONE -> BridgeCommandOutcome.Done(
                requestId = requestId,
                dataJson = result?.data,
                reason = reason,
            )

            AuthHandlingAction.REVOKED_OR_UNTRUSTED -> BridgeCommandOutcome.AuthRejected(
                kind = classification.rejectionKind ?: AuthRejectionKind.REVOKED_DEVICE,
                reason = classification.userMessage,
                httpEquivalentCode = 401,
            )

            AuthHandlingAction.MISSING_GRANT -> BridgeCommandOutcome.MissingGrant(
                verb = verb,
                reason = classification.userMessage,
                httpEquivalentCode = 403,
            )

            AuthHandlingAction.BRIDGE_OFFLINE -> BridgeCommandOutcome.Offline(
                reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = classification.userMessage,
            )

            AuthHandlingAction.TRANSIENT_FAILURE -> BridgeCommandOutcome.BridgeError(
                outcome = outcome,
                exitCode = exitCode,
                reason = classification.userMessage,
                dataJson = result?.data,
            )
        }
    }
}
