package com.sza.pqcontrol.domain.projects

import androidx.annotation.StringRes
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.data.bridge.BridgeDeltaReducer
import com.sza.pqcontrol.data.cache.PortfolioSnapshotCache
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import java.util.Locale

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
    companion object {
        const val DEFAULT_PAGE_LIMIT = 200
        const val MAX_LOAD_ALL_PAGES = 50
    }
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
                val existingEntry = currentSnapshot?.privateQueues?.entries
                    ?.firstOrNull { it.key.equals(cleanProject, ignoreCase = true) }
                if (currentSnapshot != null && existingEntry != null) {
                    val mutated = PrivateQueueGrouper.applyLocalSteeringMutation(
                        queue = existingEntry.value,
                        ticketId = cleanId,
                        action = action,
                    )
                    val updatedQueues = currentSnapshot.privateQueues.toMutableMap()
                    updatedQueues[existingEntry.key] = mutated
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

    suspend fun refreshProjectQueue(
        projectKey: String,
        sectionFilter: String? = null,
        query: String? = null,
        limit: Int = DEFAULT_PAGE_LIMIT,
    ): Boolean {
        val cleanProject = projectKey.trim()
        if (cleanProject.isEmpty()) return false
        val existingQueue = findQueue(cleanProject)
        val effectiveSection = (sectionFilter ?: existingQueue?.activeSectionFilter ?: "all")
            .trim().lowercase(Locale.ROOT).ifEmpty { "all" }
        val effectiveQuery = (query ?: existingQueue?.activeQuery ?: "").trim()
        val args = buildQueueListArgs(
            projectKey = cleanProject,
            offset = 0,
            limit = limit,
            sectionFilter = effectiveSection,
            query = effectiveQuery,
        )
        val outcome = dispatcher.send("queue list", args)
        if (outcome is BridgeCommandOutcome.Done && !outcome.dataJson.isNullOrBlank()) {
            val updated = BridgeDeltaReducer.applyQueueList(
                current = snapshotCache.state.value.snapshot,
                projectKey = cleanProject,
                dataJson = outcome.dataJson,
                nowEpochMs = clockMs(),
                append = false,
                sectionFilter = effectiveSection,
                query = effectiveQuery,
            )
            snapshotCache.save(updated)
            return true
        }
        return false
    }

    suspend fun loadMoreProjectQueue(
        projectKey: String,
        limit: Int = DEFAULT_PAGE_LIMIT,
    ): Boolean {
        val cleanProject = projectKey.trim()
        if (cleanProject.isEmpty()) return false
        val existingQueue = findQueue(cleanProject) ?: return false
        if (!existingQueue.pagingSupported || !existingQueue.hasMore) return false
        val loadedBefore = existingQueue.loadedRowCount.takeIf { it > 0 }
            ?: (existingQueue.packages.sumOf { it.tickets.size } +
                existingQueue.releaseReady.size +
                existingQueue.waiting.size)
        val nextOffset = existingQueue.nextOffset ?: loadedBefore.takeIf { it > 0 } ?: return false
        val effectiveSection = existingQueue.activeSectionFilter.trim().lowercase(Locale.ROOT).ifEmpty { "all" }
        val effectiveQuery = existingQueue.activeQuery.trim()
        val args = buildQueueListArgs(
            projectKey = cleanProject,
            offset = nextOffset,
            limit = limit,
            sectionFilter = effectiveSection,
            query = effectiveQuery,
        )
        val outcome = dispatcher.send("queue list", args)
        if (outcome is BridgeCommandOutcome.Done && !outcome.dataJson.isNullOrBlank()) {
            val prevOffset = existingQueue.nextOffset
            val updated = BridgeDeltaReducer.applyQueueList(
                current = snapshotCache.state.value.snapshot,
                projectKey = cleanProject,
                dataJson = outcome.dataJson,
                nowEpochMs = clockMs(),
                append = true,
                sectionFilter = effectiveSection,
                query = effectiveQuery,
            )
            snapshotCache.save(updated)
            val nextQueue = updated.privateQueues.entries
                .firstOrNull { it.key.equals(cleanProject, ignoreCase = true) }?.value
            return nextQueue != null && (
                nextQueue.loadedRowCount > loadedBefore ||
                    nextQueue.nextOffset != prevOffset ||
                    !nextQueue.hasMore
                )
        }
        return false
    }

    suspend fun loadAllRemainingProjectQueue(
        projectKey: String,
        limit: Int = DEFAULT_PAGE_LIMIT,
        maxPages: Int = MAX_LOAD_ALL_PAGES,
        isOnlineProvider: () -> Boolean = { true },
    ): Boolean {
        val cleanProject = projectKey.trim()
        if (cleanProject.isEmpty()) return false
        var pagesLoaded = 0
        val boundedMax = maxPages.coerceIn(1, MAX_LOAD_ALL_PAGES)
        while (pagesLoaded < boundedMax) {
            if (!isOnlineProvider()) return false
            val queue = findQueue(cleanProject) ?: return false
            if (!queue.pagingSupported || !queue.hasMore) return true
            val ok = loadMoreProjectQueue(cleanProject, limit = limit)
            if (!ok) return false
            pagesLoaded++
            val afterQueue = findQueue(cleanProject)
            if (afterQueue == null || !afterQueue.pagingSupported || !afterQueue.hasMore) {
                return true
            }
        }
        return false
    }

    suspend fun updateQueueFilter(
        projectKey: String,
        sectionFilter: String,
        query: String,
        isOnline: Boolean,
        limit: Int = DEFAULT_PAGE_LIMIT,
    ): Boolean {
        val cleanProject = projectKey.trim()
        if (cleanProject.isEmpty()) return false
        val cleanSection = sectionFilter.trim().lowercase(Locale.ROOT).ifEmpty { "all" }
        val cleanQuery = query.trim()
        val existingQueue = findQueue(cleanProject)
        if (!isOnline || (existingQueue != null && !existingQueue.pagingSupported)) {
            updateLocalQueueFilter(cleanProject, cleanSection, cleanQuery)
            return false
        }
        return refreshProjectQueue(
            projectKey = cleanProject,
            sectionFilter = cleanSection,
            query = cleanQuery,
            limit = limit,
        )
    }

    private suspend fun updateLocalQueueFilter(
        projectKey: String,
        sectionFilter: String,
        query: String,
    ) {
        val current = snapshotCache.state.value.snapshot ?: return
        val entry = current.privateQueues.entries
            .firstOrNull { it.key.equals(projectKey, ignoreCase = true) } ?: return
        val updatedQueues = current.privateQueues.toMutableMap()
        updatedQueues[entry.key] = entry.value.copy(
            activeSectionFilter = sectionFilter,
            activeQuery = query,
        )
        snapshotCache.save(current.copy(privateQueues = updatedQueues))
    }

    private fun findQueue(projectKey: String) =
        snapshotCache.state.value.snapshot?.privateQueues?.entries
            ?.firstOrNull { it.key.equals(projectKey, ignoreCase = true) }?.value

    private fun buildQueueListArgs(
        projectKey: String,
        offset: Int,
        limit: Int,
        sectionFilter: String,
        query: String,
    ): Map<String, String> = buildMap {
        put("project", projectKey)
        put("offset", offset.coerceAtLeast(0).toString())
        put("limit", limit.coerceIn(1, 500).toString())
        if (sectionFilter != "all") {
            put("section", sectionFilter)
        }
        if (query.isNotEmpty()) {
            put("query", query)
        }
    }
}
