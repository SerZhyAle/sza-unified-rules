package com.sza.pqcontrol.domain.projects

import androidx.annotation.StringRes
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.data.bridge.BridgeDeltaReducer
import com.sza.pqcontrol.data.cache.PortfolioSnapshotCache
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome

enum class TicketSteeringAction(
    @StringRes val labelRes: Int,
    val verb: String,
) {
    PIN(R.string.steer_action_pin, "ticket pin"),
    HOLD(R.string.steer_action_hold, "ticket hold"),
    RELEASE(R.string.steer_action_release, "ticket release"),
    RUN_NOW(R.string.steer_action_run_now, "session launch"),
}

data class TicketSteeringCommand(
    val action: TicketSteeringAction,
    val verb: String,
    val args: Map<String, String>,
    val targetLabel: String,
)

enum class SteeringFeedbackTone {
    SUCCESS,
    WARNING,
    ERROR,
    INFO,
}

data class TicketSteeringFeedback(
    val projectKey: String,
    val ticketId: String,
    val action: TicketSteeringAction,
    val tone: SteeringFeedbackTone,
    val message: String,
    val isGrantDenied: Boolean = false,
    val isOffline: Boolean = false,
    val isAuthRejected: Boolean = false,
)

fun interface BridgeCommandDispatcher {
    suspend fun send(verb: String, args: Map<String, String>): BridgeCommandOutcome
}

object TicketSteeringCommandBuilder {
    fun build(
        projectKey: String,
        ticketId: String,
        action: TicketSteeringAction,
    ): TicketSteeringCommand {
        val cleanProject = projectKey.trim()
        val cleanId = ticketId.trim()
        val target = "$cleanProject:$cleanId"
        val args = when (action) {
            TicketSteeringAction.PIN -> mapOf(
                "project" to cleanProject,
                "id" to cleanId,
            )
            TicketSteeringAction.HOLD -> mapOf(
                "target" to target,
            )
            TicketSteeringAction.RELEASE -> mapOf(
                "target" to target,
            )
            TicketSteeringAction.RUN_NOW -> mapOf(
                "project" to cleanProject,
                "ticket" to cleanId,
                "runtime" to "robot",
                "preset" to "run-now",
            )
        }
        return TicketSteeringCommand(
            action = action,
            verb = action.verb,
            args = args,
            targetLabel = target,
        )
    }
}

class TicketSteeringController(
    private val dispatcher: BridgeCommandDispatcher,
    private val snapshotCache: PortfolioSnapshotCache,
    private val appText: AppText,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    suspend fun execute(
        projectKey: String,
        ticketId: String,
        action: TicketSteeringAction,
        isOnline: Boolean,
    ): TicketSteeringFeedback {
        val cleanProject = projectKey.trim()
        val cleanId = ticketId.trim()
        if (!isOnline) {
            return TicketSteeringFeedback(
                projectKey = cleanProject,
                ticketId = cleanId,
                action = action,
                tone = SteeringFeedbackTone.WARNING,
                message = appText.get(R.string.steer_offline_readonly_action, appText.get(action.labelRes), cleanId),
                isOffline = true,
            )
        }

        val command = TicketSteeringCommandBuilder.build(cleanProject, cleanId, action)
        return when (val outcome = dispatcher.send(command.verb, command.args)) {
            is BridgeCommandOutcome.Done -> {
                val now = clockMs()
                val currentSnapshot = snapshotCache.state.value.snapshot
                val existingQueue = currentSnapshot?.privateQueues?.get(cleanProject)
                if (currentSnapshot != null && existingQueue != null) {
                    val mutated = PrivateQueueGrouper.applyLocalSteeringMutation(
                        queue = existingQueue,
                        ticketId = cleanId,
                        action = action,
                    )
                    val updatedQueues = currentSnapshot.privateQueues.toMutableMap()
                    updatedQueues[cleanProject] = mutated
                    snapshotCache.save(
                        currentSnapshot.copy(
                            lastSyncedAtEpochMs = now,
                            privateQueues = updatedQueues,
                        ),
                    )
                }
                refreshProjectQueue(cleanProject)
                val message = when (action) {
                    TicketSteeringAction.PIN -> appText.get(R.string.steer_done_pin, command.targetLabel)
                    TicketSteeringAction.HOLD -> appText.get(R.string.steer_done_hold, command.targetLabel)
                    TicketSteeringAction.RELEASE -> appText.get(R.string.steer_done_release, command.targetLabel)
                    TicketSteeringAction.RUN_NOW -> appText.get(R.string.steer_done_run_now, command.targetLabel)
                }
                TicketSteeringFeedback(
                    projectKey = cleanProject,
                    ticketId = cleanId,
                    action = action,
                    tone = SteeringFeedbackTone.SUCCESS,
                    message = message,
                )
            }

            is BridgeCommandOutcome.MissingGrant -> TicketSteeringFeedback(
                projectKey = cleanProject,
                ticketId = cleanId,
                action = action,
                tone = SteeringFeedbackTone.ERROR,
                message = appText.get(R.string.steer_grant_missing, outcome.verb),
                isGrantDenied = true,
            )

            is BridgeCommandOutcome.AuthRejected -> TicketSteeringFeedback(
                projectKey = cleanProject,
                ticketId = cleanId,
                action = action,
                tone = SteeringFeedbackTone.ERROR,
                message = outcome.reason,
                isAuthRejected = true,
            )

            is BridgeCommandOutcome.Offline -> TicketSteeringFeedback(
                projectKey = cleanProject,
                ticketId = cleanId,
                action = action,
                tone = SteeringFeedbackTone.WARNING,
                message = outcome.detail ?: appText.get(R.string.steer_offline_readonly),
                isOffline = true,
            )

            is BridgeCommandOutcome.BridgeError -> TicketSteeringFeedback(
                projectKey = cleanProject,
                ticketId = cleanId,
                action = action,
                tone = SteeringFeedbackTone.ERROR,
                message = appText.get(R.string.steer_failed, appText.get(action.labelRes), command.targetLabel, outcome.reason),
            )
        }
    }

    suspend fun refreshProjectQueue(projectKey: String): Boolean {
        val cleanProject = projectKey.trim()
        if (cleanProject.isEmpty()) return false
        val outcome = dispatcher.send("queue list", mapOf("project" to cleanProject))
        if (outcome is BridgeCommandOutcome.Done && !outcome.dataJson.isNullOrBlank()) {
            val updated = BridgeDeltaReducer.applyQueueList(
                current = snapshotCache.state.value.snapshot,
                projectKey = cleanProject,
                dataJson = outcome.dataJson,
                nowEpochMs = clockMs(),
            )
            snapshotCache.save(updated)
            return true
        }
        return false
    }
}
