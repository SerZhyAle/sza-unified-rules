package com.sza.pqcontrol.domain.projects

import com.sza.pqcontrol.data.bridge.BridgeDeltaReducer
import com.sza.pqcontrol.data.cache.PortfolioSnapshotCache
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome

enum class TicketSteeringAction(
    val label: String,
    val verb: String,
) {
    PIN("Pin", "ticket pin"),
    HOLD("Hold", "ticket hold"),
    RELEASE("Release", "ticket release"),
    RUN_NOW("Run Now", "session launch"),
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
                message = "Offline - cached queue is read-only. Reconnect to run ${action.label} on $cleanId.",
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
                    TicketSteeringAction.PIN -> "Pinned ${command.targetLabel}."
                    TicketSteeringAction.HOLD -> "Held ${command.targetLabel}."
                    TicketSteeringAction.RELEASE -> "Released ${command.targetLabel}."
                    TicketSteeringAction.RUN_NOW -> "Run Now requested for ${command.targetLabel}."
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
                message = "Grant required for '${outcome.verb}'. Enable this permission in PQShell External Control on the PC.",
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
                message = outcome.detail ?: "Offline - cached queue is read-only.",
                isOffline = true,
            )

            is BridgeCommandOutcome.BridgeError -> TicketSteeringFeedback(
                projectKey = cleanProject,
                ticketId = cleanId,
                action = action,
                tone = SteeringFeedbackTone.ERROR,
                message = "${action.label} failed for ${command.targetLabel}: ${outcome.reason}",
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
