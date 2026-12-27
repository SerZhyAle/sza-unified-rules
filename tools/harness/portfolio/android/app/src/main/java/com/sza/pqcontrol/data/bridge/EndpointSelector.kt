package com.sza.pqcontrol.data.bridge

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.BridgeEndpointConfig
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.NetworkEnvironment
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.text.AppText
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.InetSocketAddress
import java.net.Socket

data class EndpointCandidate(
    val kind: EndpointKind,
    val host: String,
    val port: Int,
)

fun interface EndpointReachabilityProbe {
    suspend fun isReachable(host: String, port: Int, timeoutMs: Int): Boolean
}

sealed interface EndpointSelection {
    data class Selected(val candidate: EndpointCandidate) : EndpointSelection
    data class Offline(val reason: OfflineReason, val detail: String) : EndpointSelection
}

class TcpEndpointReachabilityProbe : EndpointReachabilityProbe {
    override suspend fun isReachable(host: String, port: Int, timeoutMs: Int): Boolean =
        withContext(Dispatchers.IO) {
            runCatching {
                Socket().use { socket ->
                    socket.connect(InetSocketAddress(host, port), timeoutMs)
                }
                true
            }.getOrDefault(false)
        }
}

/**
 * Selects the optimal direct TLS endpoint:
 * - AIRPLANE_MODE -> immediate Offline without probing
 * - OFFLINE -> immediate Offline without probing
 * - WIFI / UNKNOWN -> LAN first, then transparent fallback to WAN (dedicated static IP + forwarded port)
 * - CELLULAR -> skips LAN, probes WAN only
 */
class EndpointSelector(
    private val appText: AppText,
    private val probe: EndpointReachabilityProbe = TcpEndpointReachabilityProbe(),
    private val lanProbeTimeoutMs: Int = DEFAULT_LAN_TIMEOUT_MS,
    private val wanProbeTimeoutMs: Int = DEFAULT_WAN_TIMEOUT_MS,
) {
    fun orderedCandidates(
        config: BridgeEndpointConfig,
        network: NetworkEnvironment,
    ): List<EndpointCandidate> = when (network) {
        NetworkEnvironment.AIRPLANE_MODE,
        NetworkEnvironment.OFFLINE,
        -> emptyList()

        NetworkEnvironment.CELLULAR -> buildList {
            if (config.publicHost.isNotBlank()) {
                add(EndpointCandidate(EndpointKind.WAN, config.publicHost.trim(), config.port))
            }
        }

        NetworkEnvironment.WIFI,
        NetworkEnvironment.UNKNOWN,
        -> buildList {
            if (config.lanAddress.isNotBlank()) {
                add(EndpointCandidate(EndpointKind.LAN, config.lanAddress.trim(), config.port))
            }
            if (config.publicHost.isNotBlank()) {
                add(EndpointCandidate(EndpointKind.WAN, config.publicHost.trim(), config.port))
            }
        }
    }

    suspend fun selectEndpoint(
        config: BridgeEndpointConfig,
        network: NetworkEnvironment,
    ): EndpointSelection {
        if (network == NetworkEnvironment.AIRPLANE_MODE) {
            return EndpointSelection.Offline(
                reason = OfflineReason.AIRPLANE_MODE,
                detail = appText.get(R.string.bridge_endpoint_airplane_mode),
            )
        }
        if (network == NetworkEnvironment.OFFLINE) {
            return EndpointSelection.Offline(
                reason = OfflineReason.NO_NETWORK,
                detail = appText.get(R.string.bridge_endpoint_no_network),
            )
        }
        val candidates = orderedCandidates(config, network)
        if (candidates.isEmpty()) {
            val msg = if (network == NetworkEnvironment.CELLULAR) {
                appText.get(R.string.bridge_endpoint_lan_only_cellular)
            } else {
                appText.get(R.string.bridge_endpoint_not_configured)
            }
            return EndpointSelection.Offline(
                reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = msg,
            )
        }

        for (candidate in candidates) {
            val timeout = if (candidate.kind == EndpointKind.LAN) lanProbeTimeoutMs else wanProbeTimeoutMs
            if (probe.isReachable(candidate.host, candidate.port, timeout)) {
                return EndpointSelection.Selected(candidate)
            }
        }
        return EndpointSelection.Offline(
            reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
            detail = appText.get(R.string.bridge_endpoint_unreachable),
        )
    }

    companion object {
        const val DEFAULT_LAN_TIMEOUT_MS = 1500
        const val DEFAULT_WAN_TIMEOUT_MS = 4000
    }
}
