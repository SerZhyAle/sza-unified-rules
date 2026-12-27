package com.sza.pqcontrol.data.bridge

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.text.AppText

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
        appText: AppText,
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
                AuthRejectionKind.UNKNOWN_DEVICE -> appText.get(R.string.bridge_auth_unknown_device)
                AuthRejectionKind.KEY_CHANGED -> appText.get(R.string.bridge_auth_key_changed)
                else -> appText.get(R.string.bridge_auth_revoked_device)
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
                appText.get(R.string.bridge_auth_setup_local_only)
            } else {
                appText.get(R.string.bridge_auth_missing_grant)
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
                userMessage = appText.get(R.string.bridge_auth_listening_off),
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
            userMessage = if (reason.isBlank()) appText.get(R.string.bridge_auth_request_error, normOutcome) else reason,
        )
    }

    fun toCommandOutcome(
        verb: String,
        response: WireResponse,
        appText: AppText,
    ): BridgeCommandOutcome {
        val result = response.commandResult
        val outcome = result?.outcome ?: response.outcome
        val reason = result?.reason ?: response.reason
        val exitCode = result?.exitCode ?: response.exitCode
        val requestId = result?.requestId.orEmpty()

        val classification = classify(outcome, reason, appText)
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
