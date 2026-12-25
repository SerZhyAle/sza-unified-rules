package com.sza.pqcontrol.data.lab

import com.sza.pqcontrol.data.bridge.BridgeConnectionManager
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import kotlinx.coroutines.flow.StateFlow

interface TestLabTransport {
    val connectionState: StateFlow<ConnectionState>
    val isOnline: Boolean

    suspend fun sendCommand(
        verb: String,
        args: Map<String, String> = emptyMap(),
    ): BridgeCommandOutcome
}

class BridgeConnectionTestLabTransport(
    private val bridgeManager: BridgeConnectionManager,
) : TestLabTransport {
    override val connectionState: StateFlow<ConnectionState>
        get() = bridgeManager.connectionState

    override val isOnline: Boolean
        get() = bridgeManager.connectionState.value is ConnectionState.Connected

    override suspend fun sendCommand(
        verb: String,
        args: Map<String, String>,
    ): BridgeCommandOutcome = bridgeManager.sendCommand(verb = verb, args = args)
}
