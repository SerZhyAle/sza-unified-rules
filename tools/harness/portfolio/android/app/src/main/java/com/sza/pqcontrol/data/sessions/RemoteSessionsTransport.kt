package com.sza.pqcontrol.data.sessions

import com.sza.pqcontrol.data.bridge.BridgeConnectionManager
import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow

interface RemoteSessionsTransport {
    val connectionState: StateFlow<ConnectionState>
    val streamEvents: SharedFlow<WireStreamEvent>
    val isOnline: Boolean

    suspend fun sendCommand(
        verb: String,
        args: Map<String, String> = emptyMap(),
    ): BridgeCommandOutcome
}

class BridgeConnectionSessionsTransport(
    private val bridgeManager: BridgeConnectionManager,
) : RemoteSessionsTransport {
    override val connectionState: StateFlow<ConnectionState>
        get() = bridgeManager.connectionState

    override val streamEvents: SharedFlow<WireStreamEvent>
        get() = bridgeManager.streamEvents

    override val isOnline: Boolean
        get() = bridgeManager.connectionState.value is ConnectionState.Connected

    override suspend fun sendCommand(
        verb: String,
        args: Map<String, String>,
    ): BridgeCommandOutcome = bridgeManager.sendCommand(verb = verb, args = args)
}
