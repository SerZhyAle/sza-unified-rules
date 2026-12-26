package com.sza.pqcontrol.domain.projects

import com.sza.pqcontrol.data.bridge.BridgeDeltaReducer
import com.sza.pqcontrol.data.cache.PortfolioSnapshotCache
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome

enum class TicketSteeringAction(
    val label: String,
    val verb: String,
) {
    PIN("Закрепить", "ticket pin"),
    HOLD("Удержать", "ticket hold"),
    RELEASE("Снять удержание", "ticket release"),
    RUN_NOW("Запустить сейчас", "session launch"),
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
                message = "Офлайн - кэшированная очередь открыта только для чтения. Подключитесь к сети, чтобы выполнить ${action.label} для $cleanId.",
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
                    TicketSteeringAction.PIN -> "Закреплён тикет ${command.targetLabel}."
                    TicketSteeringAction.HOLD -> "Поставлен на удержание тикет ${command.targetLabel}."
                    TicketSteeringAction.RELEASE -> "Снято удержание с тикета ${command.targetLabel}."
                    TicketSteeringAction.RUN_NOW -> "Запрошен запуск сейчас для ${command.targetLabel}."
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
                message = "Нет разрешения для '${outcome.verb}'. Свяжите телефон заново, переключите режим доступа на ПК на Личный или включите его в PQShell External Control на ПК.",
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
                message = outcome.detail ?: "Офлайн - кэшированная очередь открыта только для чтения.",
                isOffline = true,
            )

            is BridgeCommandOutcome.BridgeError -> TicketSteeringFeedback(
                projectKey = cleanProject,
                ticketId = cleanId,
                action = action,
                tone = SteeringFeedbackTone.ERROR,
                message = "Не удалось выполнить ${action.label} для ${command.targetLabel}: ${outcome.reason}",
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
