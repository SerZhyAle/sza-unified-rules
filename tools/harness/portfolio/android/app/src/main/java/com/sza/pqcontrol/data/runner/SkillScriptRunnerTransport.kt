package com.sza.pqcontrol.data.runner

import com.sza.pqcontrol.data.bridge.BridgeConnectionManager
import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.DoubleConfirmationProof
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow

interface SkillScriptRunnerTransport {
    val connectionState: StateFlow<ConnectionState>
    val streamEvents: SharedFlow<WireStreamEvent>
    val isOnline: Boolean

    suspend fun sendCommand(
        verb: String,
        args: Map<String, String> = emptyMap(),
        doubleConfirmation: DoubleConfirmationProof? = null,
    ): BridgeCommandOutcome
}

class BridgeConnectionRunnerTransport(
    private val bridgeManager: BridgeConnectionManager,
) : SkillScriptRunnerTransport {
    override val connectionState: StateFlow<ConnectionState>
        get() = bridgeManager.connectionState

    override val streamEvents: SharedFlow<WireStreamEvent>
        get() = bridgeManager.streamEvents

    override val isOnline: Boolean
        get() = bridgeManager.connectionState.value is ConnectionState.Connected

    override suspend fun sendCommand(
        verb: String,
        args: Map<String, String>,
        doubleConfirmation: DoubleConfirmationProof?,
    ): BridgeCommandOutcome = bridgeManager.sendCommand(
        verb = verb,
        args = args,
        doubleConfirmation = doubleConfirmation,
    )
}
