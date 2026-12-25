package com.sza.pqcontrol.domain.model

import kotlinx.serialization.Serializable

@Serializable
enum class EndpointKind {
    LAN,
    WAN,
}

enum class NetworkEnvironment {
    WIFI,
    CELLULAR,
    OFFLINE,
    AIRPLANE_MODE,
    UNKNOWN,
}

enum class OfflineReason {
    UNPAIRED,
    AIRPLANE_MODE,
    NO_NETWORK,
    BRIDGE_OFF_OR_UNREACHABLE,
    PC_ASLEEP_OR_TIMEOUT,
    STREAM_DROPPED,
}

enum class AuthRejectionKind {
    REVOKED_DEVICE,
    UNKNOWN_DEVICE,
    KEY_CHANGED,
    MISSING_GRANT,
    CERTIFICATE_PIN_MISMATCH,
}

sealed interface ConnectionState {
    data object Unpaired : ConnectionState

    data class Connecting(
        val endpointKind: EndpointKind?,
        val lastUpdatedAtEpochMs: Long?,
    ) : ConnectionState

    data class Connected(
        val endpointKind: EndpointKind,
        val host: String,
        val port: Int,
        val lastUpdatedAtEpochMs: Long?,
    ) : ConnectionState

    data class Offline(
        val lastUpdatedAtEpochMs: Long?,
        val reason: OfflineReason,
        val detail: String? = null,
    ) : ConnectionState

    data class AuthRejected(
        val kind: AuthRejectionKind,
        val reason: String,
        val lastUpdatedAtEpochMs: Long?,
    ) : ConnectionState
}

fun ConnectionState.toConnectionStatus(): ConnectionStatus = when (this) {
    is ConnectionState.Connected -> ConnectionStatus.CONNECTED
    is ConnectionState.Connecting -> ConnectionStatus.CONNECTING
    ConnectionState.Unpaired,
    is ConnectionState.Offline,
    is ConnectionState.AuthRejected,
    -> ConnectionStatus.OFFLINE
}

@Serializable
data class BridgeEndpointConfig(
    val publicHost: String = "",
    val lanAddress: String = "",
    val port: Int,
) {
    fun isValid(): Boolean {
        if (port !in MIN_PORT..MAX_PORT) return false
        val hasPublic = publicHost.isNotBlank()
        val hasLan = lanAddress.isNotBlank()
        if (!hasPublic && !hasLan) return false
        if (hasPublic && !isSafeHost(publicHost)) return false
        if (hasLan && !isSafeHost(lanAddress)) return false
        return true
    }

    companion object {
        const val MIN_PORT = 1024
        const val MAX_PORT = 65535
        private const val MAX_HOST_LENGTH = 253

        fun isSafeHost(raw: String): Boolean {
            val value = raw.trim()
            if (value.isEmpty() || value.length > MAX_HOST_LENGTH) return false
            for (ch in value) {
                val ok = ch in '0'..'9' ||
                    ch in 'a'..'z' ||
                    ch in 'A'..'Z' ||
                    ch == '.' ||
                    ch == '-' ||
                    ch == ':' ||
                    ch == '[' ||
                    ch == ']'
                if (!ok) return false
            }
            return true
        }
    }
}

@Serializable
data class BridgeProfile(
    val schemaVersion: Int = 1,
    val deviceId: String,
    val deviceName: String,
    val keyFingerprint: String,
    val endpoint: BridgeEndpointConfig,
    val pinnedCertSha256: String,
    val pinnedSpkiSha256: String = "",
    val enrolledAtEpochMs: Long,
    val revoked: Boolean = false,
    val revokedReason: String? = null,
    val lastStreamSeq: Long = 0L,
)

data class PairingPayload(
    val publicHost: String,
    val lanAddress: String,
    val port: Int,
    val certSha256Fingerprint: String,
    val spkiSha256Fingerprint: String,
    val pairingCode: String,
    val expiresAtEpochSec: Long,
) {
    fun toEndpointConfig(): BridgeEndpointConfig = BridgeEndpointConfig(
        publicHost = publicHost,
        lanAddress = lanAddress,
        port = port,
    )
}

data class DoubleConfirmationProof(
    val firstId: String,
    val firstAtEpochMs: Long,
    val secondId: String,
    val secondAtEpochMs: Long,
    val targetWorkerId: String,
)

sealed interface BridgeCommandOutcome {
    data class Done(
        val requestId: String,
        val dataJson: String?,
        val reason: String,
    ) : BridgeCommandOutcome

    data class AuthRejected(
        val kind: AuthRejectionKind,
        val reason: String,
        val httpEquivalentCode: Int = 401,
    ) : BridgeCommandOutcome

    data class MissingGrant(
        val verb: String,
        val reason: String,
        val httpEquivalentCode: Int = 403,
    ) : BridgeCommandOutcome

    data class Offline(
        val reason: OfflineReason,
        val detail: String? = null,
    ) : BridgeCommandOutcome

    data class BridgeError(
        val outcome: String,
        val exitCode: Int,
        val reason: String,
        val dataJson: String? = null,
    ) : BridgeCommandOutcome
}
