package com.sza.pqcontrol.ui.home

import com.sza.pqcontrol.data.cache.PortfolioSnapshotCache
import com.sza.pqcontrol.data.bridge.BridgeDeltaReducer
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

fun interface SteeringCommandGateway {
    suspend fun sendSteeringCommand(
        verb: String,
        args: Map<String, String>,
    ): BridgeCommandOutcome
}

data class SteeringRuntimeState(
    val inFlightAction: SteeringAction? = null,
    val stopConfirmation: StopConfirmationState = StopConfirmationState.Hidden,
    val feedbackMessage: String? = null,
    val feedbackIsError: Boolean = false,
)

sealed interface SteeringDispatchResult {
    data object Applied : SteeringDispatchResult
    data object OfflineBlocked : SteeringDispatchResult
    data object NotConfirmed : SteeringDispatchResult
    data object Busy : SteeringDispatchResult
    data class Rejected(val message: String) : SteeringDispatchResult
}

class HomeSteeringController(
    private val gateway: SteeringCommandGateway,
    private val snapshotCache: PortfolioSnapshotCache,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    private val _state = MutableStateFlow(SteeringRuntimeState())
    val state: StateFlow<SteeringRuntimeState> = _state.asStateFlow()

    suspend fun pause(connectionState: ConnectionState): SteeringDispatchResult {
        if (connectionState !is ConnectionState.Connected) {
            return blockOffline("Cannot pause while offline. Connect to PQShell first.")
        }
        return dispatchSteeringVerb(
            action = SteeringAction.PAUSE,
            verb = VERB_QUEUE_PAUSE,
            targetState = PortfolioRunState.PAUSED,
            successMessage = "Portfolio paused.",
        )
    }

    suspend fun resume(connectionState: ConnectionState): SteeringDispatchResult {
        if (connectionState !is ConnectionState.Connected) {
            return blockOffline("Cannot resume while offline. Connect to PQShell first.")
        }
        return dispatchSteeringVerb(
            action = SteeringAction.RESUME,
            verb = VERB_QUEUE_RESUME,
            targetState = PortfolioRunState.ACTIVE,
            successMessage = "Portfolio resumed.",
        )
    }

    fun requestStop(
        connectionState: ConnectionState,
        snapshot: PortfolioSnapshot?,
    ) {
        if (connectionState !is ConnectionState.Connected) {
            _state.value = _state.value.copy(
                stopConfirmation = StopConfirmationState.Hidden,
                feedbackMessage = "Cannot stop while offline. Connect to PQShell first.",
                feedbackIsError = true,
            )
            return
        }
        if (_state.value.inFlightAction != null) return
        _state.value = _state.value.copy(
            stopConfirmation = StopConfirmationState.Confirming(
                activeWorkerCount = (snapshot?.activeWorkerCount ?: 0).coerceAtLeast(0),
                currentRunState = snapshot?.runState ?: PortfolioRunState.ACTIVE,
            ),
            feedbackMessage = null,
            feedbackIsError = false,
        )
    }

    fun cancelStopConfirmation() {
        _state.value = _state.value.copy(
            stopConfirmation = StopConfirmationState.Hidden,
        )
    }

    suspend fun confirmStop(connectionState: ConnectionState): SteeringDispatchResult {
        if (_state.value.stopConfirmation !is StopConfirmationState.Confirming) {
            _state.value = _state.value.copy(
                feedbackMessage = "Confirm Stop from the sheet before stopping.",
                feedbackIsError = true,
            )
            return SteeringDispatchResult.NotConfirmed
        }
        _state.value = _state.value.copy(stopConfirmation = StopConfirmationState.Hidden)
        if (connectionState !is ConnectionState.Connected) {
            return blockOffline("Connection lost before Stop was sent. Nothing was stopped.")
        }
        return dispatchSteeringVerb(
            action = SteeringAction.STOP,
            verb = VERB_QUEUE_STOP,
            targetState = PortfolioRunState.STOPPED,
            successMessage = "Portfolio stopped.",
        )
    }

    private suspend fun dispatchSteeringVerb(
        action: SteeringAction,
        verb: String,
        targetState: PortfolioRunState,
        successMessage: String,
    ): SteeringDispatchResult {
        if (_state.value.inFlightAction != null) {
            return SteeringDispatchResult.Busy
        }
        _state.value = _state.value.copy(
            inFlightAction = action,
            feedbackMessage = null,
            feedbackIsError = false,
        )
        val outcome = gateway.sendSteeringCommand(verb, emptyMap())
        return when (outcome) {
            is BridgeCommandOutcome.Done -> {
                val updated = BridgeDeltaReducer.applyLocalSteeringState(
                    current = snapshotCache.state.value.snapshot,
                    newState = targetState,
                    nowEpochMs = clockMs(),
                )
                snapshotCache.save(updated)
                _state.value = _state.value.copy(
                    inFlightAction = null,
                    feedbackMessage = successMessage,
                    feedbackIsError = false,
                )
                SteeringDispatchResult.Applied
            }

            is BridgeCommandOutcome.MissingGrant -> {
                val msg = "Permission missing for '$verb'. Grant Everyday Control on the PC."
                _state.value = _state.value.copy(
                    inFlightAction = null,
                    feedbackMessage = msg,
                    feedbackIsError = true,
                )
                SteeringDispatchResult.Rejected(msg)
            }

            is BridgeCommandOutcome.AuthRejected -> {
                val msg = outcome.reason.ifBlank { "Device access revoked or rejected. Re-pair on the PC." }
                _state.value = _state.value.copy(
                    inFlightAction = null,
                    feedbackMessage = msg,
                    feedbackIsError = true,
                )
                SteeringDispatchResult.Rejected(msg)
            }

            is BridgeCommandOutcome.Offline -> {
                val msg = "PQShell bridge is offline. Command was not sent."
                _state.value = _state.value.copy(
                    inFlightAction = null,
                    feedbackMessage = msg,
                    feedbackIsError = true,
                )
                SteeringDispatchResult.OfflineBlocked
            }

            is BridgeCommandOutcome.BridgeError -> {
                val msg = if (
                    verb == VERB_QUEUE_STOP &&
                    outcome.outcome.equals("unknown-verb", ignoreCase = true)
                ) {
                    "This PQShell bridge version does not support remote Stop yet. Update PQShell or stop from the PC."
                } else {
                    outcome.reason.ifBlank { "Command '$verb' failed (${outcome.outcome})." }
                }
                _state.value = _state.value.copy(
                    inFlightAction = null,
                    feedbackMessage = msg,
                    feedbackIsError = true,
                )
                SteeringDispatchResult.Rejected(msg)
            }
        }
    }

    private fun blockOffline(message: String): SteeringDispatchResult {
        _state.value = _state.value.copy(
            feedbackMessage = message,
            feedbackIsError = true,
        )
        return SteeringDispatchResult.OfflineBlocked
    }

    companion object {
        const val VERB_QUEUE_PAUSE = "queue pause"
        const val VERB_QUEUE_RESUME = "queue resume"
        const val VERB_QUEUE_STOP = "queue stop"
    }
}
