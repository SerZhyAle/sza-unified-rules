package com.sza.pqcontrol.data.bridge

import com.sza.pqcontrol.domain.model.ActiveWorkerSnapshot
import com.sza.pqcontrol.domain.model.InboxApprovalCounts
import com.sza.pqcontrol.domain.model.NightlyHealthDot
import com.sza.pqcontrol.domain.model.NightlyHealthStatus
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.ProjectPrivateQueue
import com.sza.pqcontrol.domain.model.ProjectSummary
import com.sza.pqcontrol.domain.model.ProviderLimitHold
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
import com.sza.pqcontrol.domain.model.TicketQueueSection
import com.sza.pqcontrol.domain.projects.PrivateQueueGrouper
import com.sza.pqcontrol.domain.projects.RawQueueRow
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.time.Instant
import java.time.OffsetDateTime
import java.util.Locale

/**
 * Pure reducer folding CANONR-0943 command snapshots and compressed stream deltas
 * into A1's immutable PortfolioSnapshot cache model.
 */
object BridgeDeltaReducer {
    private val json = Json { ignoreUnknownKeys = true }

    fun applyDashboardSummary(
        current: PortfolioSnapshot?,
        dataJson: String,
        nowEpochMs: Long,
    ): PortfolioSnapshot {
        val obj = parseObject(dataJson)
        val base = current ?: emptySnapshot(nowEpochMs)
        val paused = obj?.boolField("paused") ?: (base.runState == PortfolioRunState.PAUSED)
        val stopped = obj?.boolField("globalStop") ?: (base.runState == PortfolioRunState.STOPPED)
        val activeWorkers = obj?.intField("activeWorkers") ?: base.activeWorkerCount
        val runState = resolveRunState(paused = paused, globalStop = stopped)
        val limits = obj?.let { parseProviderLimitsFromContainer(it) } ?: base.providerLimits
        val nightly = obj?.let { parseNightlyFromContainer(it) } ?: base.nightlyHealth
        val inbox = obj?.let { parseInboxFromContainer(it) } ?: base.inboxSummary
        val projects = obj?.let { parseProjectsFromDashboard(it, base.projects) } ?: base.projects
        return base.copy(
            lastSyncedAtEpochMs = nowEpochMs,
            runState = runState,
            activeWorkerCount = activeWorkers,
            projects = projects,
            providerLimits = limits,
            nightlyHealth = nightly,
            inboxSummary = inbox,
        )
    }

    fun applyTriageList(
        current: PortfolioSnapshot?,
        dataJson: String,
        nowEpochMs: Long,
    ): PortfolioSnapshot {
        val obj = parseObject(dataJson)
        val base = current ?: emptySnapshot(nowEpochMs)
        val inbox = obj?.let { parseInboxFromContainer(it) } ?: base.inboxSummary
        return base.copy(
            lastSyncedAtEpochMs = nowEpochMs,
            inboxSummary = inbox,
        )
    }

    fun applyNightlyReport(
        current: PortfolioSnapshot?,
        dataJson: String,
        nowEpochMs: Long,
    ): PortfolioSnapshot {
        val obj = parseObject(dataJson)
        val base = current ?: emptySnapshot(nowEpochMs)
        val nightly = obj?.let { parseNightlyFromContainer(it) } ?: base.nightlyHealth
        return base.copy(
            lastSyncedAtEpochMs = nowEpochMs,
            nightlyHealth = nightly,
        )
    }

    fun applyLocalSteeringState(
        current: PortfolioSnapshot?,
        newState: PortfolioRunState,
        nowEpochMs: Long,
    ): PortfolioSnapshot {
        val base = current ?: emptySnapshot(nowEpochMs)
        return base.copy(
            lastSyncedAtEpochMs = nowEpochMs,
            runState = newState,
        )
    }

    fun applyWorkersList(
        current: PortfolioSnapshot?,
        dataJson: String,
        nowEpochMs: Long,
    ): PortfolioSnapshot {
        val obj = parseObject(dataJson)
        val base = current ?: emptySnapshot(nowEpochMs)
        val array = obj?.get("workers") as? JsonArray ?: return base.copy(lastSyncedAtEpochMs = nowEpochMs)
        val existingBySlot = base.workers.associateBy { it.slotId }
        val workers = array.mapNotNull { element -> parseWorker(element, nowEpochMs, existingBySlot) }
        return base.copy(
            lastSyncedAtEpochMs = nowEpochMs,
            activeWorkerCount = obj.intField("count") ?: workers.size,
            workers = workers,
        )
    }

    fun applyQueueList(
        current: PortfolioSnapshot?,
        projectKey: String,
        dataJson: String,
        nowEpochMs: Long,
        append: Boolean = false,
        sectionFilter: String = "all",
        query: String = "",
    ): PortfolioSnapshot {
        val base = current ?: emptySnapshot(nowEpochMs)
        val cleanKey = projectKey.trim()
        if (cleanKey.isEmpty()) return base.copy(lastSyncedAtEpochMs = nowEpochMs)

        val obj = parseObject(dataJson) ?: return base.copy(lastSyncedAtEpochMs = nowEpochMs)
        val existingQueue = base.privateQueues.entries.firstOrNull {
            it.key.equals(cleanKey, ignoreCase = true)
        }?.value
        val resolvedProjectKey = obj.stringField("project")?.takeIf { it.isNotBlank() } ?: cleanKey
        val existingSummary = base.projects.firstOrNull {
            it.key.equals(resolvedProjectKey, ignoreCase = true)
        }

        val normalizedSectionFilter = sectionFilter.trim().lowercase(Locale.ROOT).ifEmpty { "all" }
        val cleanQuery = query.trim()
        val isFilteredRequest = normalizedSectionFilter != "all" || cleanQuery.isNotEmpty()

        val serverTotalCount = (obj.intField("totalCount") ?: obj.intField("count"))?.coerceAtLeast(0)
        val serverFilteredCount = obj.intField("filteredCount")?.coerceAtLeast(0)
        val serverRunnableCount = obj.intField("runnableCount")?.coerceAtLeast(0)
        val serverWaitingCount = (obj.intField("waitingCount") ?: obj.intField("blockedCount"))?.coerceAtLeast(0)
        val serverReleaseReadyCount = obj.intField("releaseReadyCount")?.coerceAtLeast(0)
        val serverPackageCount = obj.intField("packageCount")?.coerceAtLeast(0)
        val explicitPagingSupported = obj.boolField("pagingSupported")
        val hasAuthoritativeServerCounts = serverRunnableCount != null ||
            serverWaitingCount != null ||
            serverReleaseReadyCount != null ||
            serverPackageCount != null
        val serverTruncated = obj.boolField("truncated")
        val serverHasMore = obj.boolField("hasMore")
        val serverNextOffset = obj.intField("nextOffset")?.takeIf { it >= 0 }
        val serverOffset = obj.intField("offset")?.coerceAtLeast(0) ?: 0
        val resolvedPagingSupported = explicitPagingSupported == true

        val queue: ProjectPrivateQueue
        val runnableFromRows: Int
        val rowsArray = obj["rows"] as? JsonArray
        val hasStructuredShape = obj.containsKey("packages") ||
            obj.containsKey("releaseReady") ||
            obj.containsKey("waiting")

        if (hasStructuredShape && rowsArray == null) {
            val decoded = runCatching {
                json.decodeFromString(ProjectPrivateQueue.serializer(), dataJson)
            }.getOrNull()
            val normalized = PrivateQueueGrouper.normalizeQueue(
                (decoded ?: existingQueue ?: ProjectPrivateQueue(projectKey = resolvedProjectKey)).copy(
                    projectKey = resolvedProjectKey,
                    currentRelease = decoded?.currentRelease
                        ?: obj.intField("currentRelease")
                        ?: existingQueue?.currentRelease
                        ?: existingSummary?.currentRelease,
                ),
            )
            val loadedCount = normalized.packages.sumOf { it.tickets.size } +
                normalized.releaseReady.size +
                normalized.waiting.size
            val isOlderTruncated = !resolvedPagingSupported &&
                (serverTruncated == true || (serverTotalCount != null && serverTotalCount > loadedCount))
            val resolvedHasMore = if (resolvedPagingSupported) {
                serverHasMore ?: decoded?.hasMore ?: false
            } else {
                false
            }
            val resolvedTruncated = if (resolvedPagingSupported) {
                serverTruncated ?: resolvedHasMore
            } else {
                isOlderTruncated || (decoded?.truncated == true && !hasAuthoritativeServerCounts)
            }
            val resolvedNextOffset = if (resolvedPagingSupported && resolvedHasMore) {
                serverNextOffset ?: decoded?.nextOffset
            } else {
                null
            }
            queue = normalized.copy(
                totalCount = serverTotalCount ?: decoded?.totalCount,
                filteredCount = serverFilteredCount ?: decoded?.filteredCount,
                loadedRowCount = loadedCount,
                truncated = resolvedTruncated,
                hasMore = resolvedHasMore,
                nextOffset = resolvedNextOffset,
                pagingSupported = resolvedPagingSupported,
                serverPackageCount = serverPackageCount ?: decoded?.serverPackageCount,
                serverReleaseReadyCount = serverReleaseReadyCount ?: decoded?.serverReleaseReadyCount,
                serverWaitingCount = serverWaitingCount ?: decoded?.serverWaitingCount,
                serverRunnableCount = serverRunnableCount ?: decoded?.serverRunnableCount,
                activeSectionFilter = normalizedSectionFilter,
                activeQuery = cleanQuery,
            )
            runnableFromRows = normalized.packages.sumOf { pkg ->
                pkg.tickets.count { !it.isHeld && it.section == TicketQueueSection.PACKAGE }
            }
        } else if (rowsArray != null) {
            val rawRows = rowsArray.mapNotNull { element -> parseRawQueueRow(element, resolvedProjectKey) }
            val dedupedById = LinkedHashMap<String, RawQueueRow>()
            if (append && existingQueue != null) {
                for (row in extractExistingRows(existingQueue, resolvedProjectKey)) {
                    dedupedById[row.id.lowercase(Locale.ROOT)] = row
                }
            }
            for (row in rawRows) {
                dedupedById[row.id.lowercase(Locale.ROOT)] = row
            }
            val mergedRows = dedupedById.values.toList()
            val grouped = PrivateQueueGrouper.fromRawRows(
                projectKey = resolvedProjectKey,
                rows = mergedRows,
                existingQueue = existingQueue,
                currentRelease = obj.intField("currentRelease")
                    ?: existingQueue?.currentRelease
                    ?: existingSummary?.currentRelease,
            )
            val loadedCount = grouped.packages.sumOf { it.tickets.size } +
                grouped.releaseReady.size +
                grouped.waiting.size
            val isOlderTruncated = !resolvedPagingSupported &&
                (serverTruncated == true || (serverTotalCount != null && serverTotalCount > rawRows.size))
            val resolvedHasMore = if (resolvedPagingSupported) {
                serverHasMore ?: run {
                    val effectiveTotal = serverFilteredCount ?: serverTotalCount
                    effectiveTotal != null && rawRows.isNotEmpty() && (serverOffset + rawRows.size) < effectiveTotal
                }
            } else {
                false
            }
            val resolvedTruncated = if (resolvedPagingSupported) {
                serverTruncated ?: resolvedHasMore
            } else {
                isOlderTruncated
            }
            val resolvedNextOffset = if (resolvedPagingSupported && resolvedHasMore) {
                serverNextOffset ?: (serverOffset + rawRows.size)
            } else {
                null
            }
            queue = grouped.copy(
                totalCount = serverTotalCount,
                filteredCount = serverFilteredCount,
                loadedRowCount = loadedCount,
                truncated = resolvedTruncated,
                hasMore = resolvedHasMore,
                nextOffset = resolvedNextOffset,
                pagingSupported = resolvedPagingSupported,
                serverPackageCount = serverPackageCount,
                serverReleaseReadyCount = serverReleaseReadyCount,
                serverWaitingCount = serverWaitingCount,
                serverRunnableCount = serverRunnableCount,
                activeSectionFilter = normalizedSectionFilter,
                activeQuery = cleanQuery,
            )
            runnableFromRows = mergedRows.count { it.isRunnable && !it.isHeld }
        } else {
            return base.copy(lastSyncedAtEpochMs = nowEpochMs)
        }

        val updatedQueues = base.privateQueues.toMutableMap()
        val existingMapKey = updatedQueues.keys.firstOrNull { it.equals(resolvedProjectKey, ignoreCase = true) }
        if (existingMapKey != null && existingMapKey != resolvedProjectKey) {
            updatedQueues.remove(existingMapKey)
        }
        updatedQueues[resolvedProjectKey] = queue

        val platformOverlay = obj.stringField("platformOverlay")?.takeIf { it.isNotBlank() }
        val supportsAndroidBuild = obj.boolField("supportsAndroidBuild")
        val artifactExtensions = (obj["artifactExtensions"] as? JsonArray)
            ?.mapNotNull { element -> (element as? JsonPrimitive)?.contentOrNull?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } }
            ?.distinct()

        val nextRunnableCount = serverRunnableCount
            ?: if ((queue.truncated || isFilteredRequest) && existingSummary != null) {
                existingSummary.runnableCount
            } else {
                runnableFromRows
            }
        val nextBlockedCount = serverWaitingCount
            ?: if ((queue.truncated || isFilteredRequest) && existingSummary != null) {
                existingSummary.blockedCount
            } else {
                queue.waiting.size
            }
        val nextProjects = if (existingSummary != null) {
            base.projects.map { project ->
                if (project.key.equals(resolvedProjectKey, ignoreCase = true)) {
                    project.copy(
                        runnableCount = nextRunnableCount,
                        blockedCount = nextBlockedCount,
                        currentRelease = queue.currentRelease ?: project.currentRelease,
                        platformOverlay = platformOverlay ?: project.platformOverlay,
                        supportsAndroidBuild = supportsAndroidBuild ?: project.supportsAndroidBuild,
                        artifactExtensions = artifactExtensions ?: project.artifactExtensions,
                    )
                } else {
                    project
                }
            }
        } else {
            (base.projects + ProjectSummary(
                key = resolvedProjectKey,
                name = resolvedProjectKey,
                currentRelease = queue.currentRelease,
                runnableCount = nextRunnableCount,
                blockedCount = nextBlockedCount,
                platformOverlay = platformOverlay,
                supportsAndroidBuild = supportsAndroidBuild,
                artifactExtensions = artifactExtensions.orEmpty(),
            )).sortedBy { it.key.lowercase() }
        }

        return base.copy(
            lastSyncedAtEpochMs = nowEpochMs,
            projects = nextProjects,
            privateQueues = updatedQueues,
        )
    }

    /**
     * Returns null if the event is stale/duplicate (seq <= current.snapshotSeq) so callers
     * never regress cached state or trigger redundant disk writes.
     */
    fun applyStreamEvent(
        current: PortfolioSnapshot?,
        event: WireStreamEvent,
        nowEpochMs: Long,
    ): PortfolioSnapshot? {
        if (current != null && event.seq > 0L && event.seq <= current.snapshotSeq) {
            return null
        }
        val base = (current ?: emptySnapshot(nowEpochMs)).copy(
            snapshotSeq = if (event.seq > 0L) event.seq else (current?.snapshotSeq ?: 0L),
            lastSyncedAtEpochMs = nowEpochMs,
        )
        val obj = parseObject(event.dataJson)

        return when (event.eventType.trim().lowercase()) {
            "portfolio.summary" -> {
                val paused = obj?.boolField("paused") ?: (base.runState == PortfolioRunState.PAUSED)
                val stopped = obj?.boolField("globalStop") ?: (base.runState == PortfolioRunState.STOPPED)
                val workers = obj?.intField("workerCount") ?: base.activeWorkerCount
                val limits = obj?.let { parseProviderLimitsFromContainer(it) } ?: base.providerLimits
                val nightly = obj?.let { parseNightlyFromContainer(it) } ?: base.nightlyHealth
                val inbox = obj?.let { parseInboxFromContainer(it) } ?: base.inboxSummary
                base.copy(
                    runState = resolveRunState(paused = paused, globalStop = stopped),
                    activeWorkerCount = workers,
                    providerLimits = limits,
                    nightlyHealth = nightly,
                    inboxSummary = inbox,
                )
            }

            "portfolio.stop-state", "alerts.stop-state" -> {
                val paused = obj?.boolField("paused") ?: false
                val stopped = obj?.boolField("globalStop") ?: false
                val workers = obj?.intField("activeWorkers") ?: base.activeWorkerCount
                base.copy(
                    runState = resolveRunState(paused = paused, globalStop = stopped),
                    activeWorkerCount = workers,
                )
            }

            "workers.delta" -> applyWorkersDelta(base, obj, nowEpochMs)

            "queues.delta" -> applyQueuesDelta(base, obj)

            "limits.delta", "providers.delta", "limits.updated" -> {
                val limits = obj?.let { parseProviderLimitsFromContainer(it) } ?: return base
                base.copy(providerLimits = limits)
            }

            "nightly.delta", "nightly.updated" -> {
                val nightly = obj?.let { parseNightlyFromContainer(it) } ?: return base
                base.copy(nightlyHealth = nightly)
            }

            "triage.delta", "inbox.delta", "triage.updated" -> {
                val inbox = obj?.let { parseInboxFromContainer(it) } ?: return base
                base.copy(inboxSummary = inbox)
            }

            "portfolio.snapshot" -> {
                runCatching {
                    json.decodeFromString(PortfolioSnapshot.serializer(), event.dataJson).copy(
                        snapshotSeq = base.snapshotSeq,
                        lastSyncedAtEpochMs = nowEpochMs,
                    )
                }.getOrDefault(base)
            }

            else -> base
        }
    }

    private fun applyWorkersDelta(
        base: PortfolioSnapshot,
        obj: JsonObject?,
        nowEpochMs: Long,
    ): PortfolioSnapshot {
        if (obj == null) return base
        val workerMap = base.workers.associateBy { it.slotId }.toMutableMap()

        val removed = obj["removedSlots"] as? JsonArray
        if (removed != null) {
            for (item in removed) {
                val slotId = item.jsonPrimitive.contentOrNull ?: continue
                workerMap.remove(slotId)
            }
        }

        val existingBySlot = base.workers.associateBy { it.slotId }
        val changed = obj["changed"] as? JsonArray
        if (changed != null) {
            for (item in changed) {
                val parsed = parseWorker(item, nowEpochMs, existingBySlot) ?: continue
                workerMap[parsed.slotId] = parsed
            }
        }

        val paused = obj.boolField("paused")
        val stopped = obj.boolField("globalStop")
        val nextRunState = if (paused != null || stopped != null) {
            resolveRunState(
                paused = paused ?: (base.runState == PortfolioRunState.PAUSED),
                globalStop = stopped ?: (base.runState == PortfolioRunState.STOPPED),
            )
        } else {
            base.runState
        }

        val orderedWorkers = workerMap.values.sortedBy { it.slotId }
        return base.copy(
            runState = nextRunState,
            activeWorkerCount = obj.intField("activeCount") ?: orderedWorkers.size,
            workers = orderedWorkers,
        )
    }

    private fun applyQueuesDelta(
        base: PortfolioSnapshot,
        obj: JsonObject?,
    ): PortfolioSnapshot {
        val byRepo = obj?.get("byRepo") as? JsonObject ?: return base
        val projectsByKey = base.projects.associateBy { it.key.lowercase() }.toMutableMap()
        for ((repoKey, countEl) in byRepo) {
            val count = countEl.jsonPrimitive.intOrNull ?: continue
            val normalizedKey = repoKey.lowercase()
            val existing = projectsByKey[normalizedKey]
            if (existing != null) {
                projectsByKey[normalizedKey] = existing.copy(runnableCount = count)
            } else {
                projectsByKey[normalizedKey] = ProjectSummary(
                    key = repoKey,
                    name = repoKey,
                    runnableCount = count,
                )
            }
        }
        return base.copy(projects = projectsByKey.values.sortedBy { it.key.lowercase() })
    }

    private fun extractExistingRows(
        queue: ProjectPrivateQueue,
        fallbackRepo: String,
    ): List<RawQueueRow> {
        val rows = ArrayList<RawQueueRow>()
        for (pkg in queue.packages) {
            val label = pkg.label.ifBlank {
                if (pkg.packageNumber == PrivateQueueGrouper.UNSCHEDULED_PACKAGE_NUMBER) {
                    PrivateQueueGrouper.UNSCHEDULED_LABEL
                } else {
                    PrivateQueueGrouper.numberedPackageLabel(pkg.packageNumber)
                }
            }
            for (ticket in pkg.tickets) {
                rows.add(
                    RawQueueRow(
                        repo = fallbackRepo,
                        id = ticket.id,
                        target = "$fallbackRepo:${ticket.id}",
                        title = ticket.title,
                        status = ticket.status,
                        packageLabel = label,
                        isHeld = ticket.isHeld,
                        isPinned = ticket.isPinned,
                        isRunnable = !ticket.isHeld && ticket.section == TicketQueueSection.PACKAGE,
                        complexity = ticket.complexity,
                        priority = ticket.priority,
                        blockerSummary = ticket.blockerSummary,
                    ),
                )
            }
        }
        for (ticket in queue.releaseReady) {
            rows.add(
                RawQueueRow(
                    repo = fallbackRepo,
                    id = ticket.id,
                    target = "$fallbackRepo:${ticket.id}",
                    title = ticket.title,
                    status = ticket.status,
                    packageLabel = "release-ready",
                    isHeld = ticket.isHeld,
                    isPinned = ticket.isPinned,
                    isRunnable = false,
                    complexity = ticket.complexity,
                    priority = ticket.priority,
                    blockerSummary = ticket.blockerSummary,
                ),
            )
        }
        for (ticket in queue.waiting) {
            rows.add(
                RawQueueRow(
                    repo = fallbackRepo,
                    id = ticket.id,
                    target = "$fallbackRepo:${ticket.id}",
                    title = ticket.title,
                    status = ticket.status,
                    packageLabel = "waiting",
                    isHeld = ticket.isHeld,
                    isPinned = ticket.isPinned,
                    isRunnable = false,
                    complexity = ticket.complexity,
                    priority = ticket.priority,
                    blockerSummary = ticket.blockerSummary,
                ),
            )
        }
        return rows
    }

    private fun parseRawQueueRow(element: JsonElement, fallbackRepo: String): RawQueueRow? {
        val obj = element as? JsonObject ?: return null
        val id = obj.stringField("id")?.trim().orEmpty()
        if (id.isEmpty()) return null
        val repo = obj.stringField("repo")?.takeIf { it.isNotBlank() } ?: fallbackRepo
        val target = obj.stringField("target")?.takeIf { it.isNotBlank() } ?: "$repo:$id"
        return RawQueueRow(
            repo = repo,
            id = id,
            target = target,
            title = obj.stringField("title"),
            status = obj.stringField("status").orEmpty(),
            packageLabel = obj.stringField("package") ?: obj.stringField("packageLabel"),
            isHeld = obj.boolField("isHeld") ?: false,
            isPinned = obj.boolField("isPinned") ?: false,
            isRunnable = obj.boolField("isRunnable") ?: !(obj.boolField("isHeld") ?: false),
            complexity = obj.intField("complexity"),
            priority = obj.intField("priority") ?: 50,
            blockerSummary = obj.stringField("blockerSummary"),
        )
    }

    private fun parseWorker(
        element: JsonElement,
        nowEpochMs: Long,
        existingBySlot: Map<String, ActiveWorkerSnapshot> = emptyMap(),
    ): ActiveWorkerSnapshot? {
        val obj = element as? JsonObject ?: return null
        val slot = obj.stringField("slot") ?: obj.intField("slot")?.toString() ?: return null
        val ticketId = obj.stringField("ticketId").orEmpty()
        val existing = existingBySlot[slot]
        val alertLevel = obj.stringField("alertLevel").orEmpty().lowercase()
        val isStalled = alertLevel == "warning" || alertLevel == "danger" || alertLevel == "quiet" || alertLevel == "thrash"
        val startedAtEpochMs = obj.longField("startedAtEpochMs")
            ?: obj.stringField("startedAtUtc")?.let { parseIsoEpochMs(it) }
            ?: existing?.takeIf { ticketId.isEmpty() || it.ticketId == ticketId }?.startedAtEpochMs
            ?: nowEpochMs
        val lastHeartbeatEpochMs = obj.longField("lastHeartbeatEpochMs")
            ?: obj.stringField("lastHeartbeatUtc")?.let { parseIsoEpochMs(it) }
            ?: obj.stringField("lastActivityUtc")?.let { parseIsoEpochMs(it) }
            ?: nowEpochMs
        val stepLine = listOfNotNull(
            obj.stringField("stepLine"),
            obj.stringField("lastStep"),
            obj.stringField("summary"),
            obj.stringField("alertReason"),
        ).firstOrNull { it.isNotBlank() }.orEmpty()
        return ActiveWorkerSnapshot(
            slotId = slot,
            projectKey = obj.stringField("repo").orEmpty(),
            ticketId = ticketId,
            ticketTitle = obj.stringField("title").orEmpty(),
            provider = obj.stringField("provider").orEmpty(),
            model = obj.stringField("model").orEmpty(),
            phase = obj.stringField("phase").orEmpty(),
            startedAtEpochMs = startedAtEpochMs,
            lastHeartbeatEpochMs = lastHeartbeatEpochMs,
            isStalled = isStalled,
            lastStepLine = stepLine,
        )
    }

    private fun parseProjectsFromDashboard(
        obj: JsonObject,
        existing: List<ProjectSummary>,
    ): List<ProjectSummary>? {
        val array = obj["projects"] as? JsonArray ?: return null
        val existingByKey = existing.associateBy { it.key.lowercase() }
        val parsed = array.mapNotNull { element ->
            val pObj = element as? JsonObject ?: return@mapNotNull null
            val key = pObj.stringField("key")?.trim()?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            val prev = existingByKey[key.lowercase()]
            val artifactExtensions = (pObj["artifactExtensions"] as? JsonArray)
                ?.mapNotNull { el -> (el as? JsonPrimitive)?.contentOrNull?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } }
                ?.distinct()
                ?: prev?.artifactExtensions.orEmpty()
            ProjectSummary(
                key = key,
                name = pObj.stringField("name")?.takeIf { it.isNotBlank() } ?: prev?.name ?: key,
                currentRelease = pObj.intField("currentRelease") ?: prev?.currentRelease,
                runnableCount = pObj.intField("runnableCount") ?: prev?.runnableCount ?: 0,
                stalledCount = pObj.intField("stalledCount") ?: prev?.stalledCount ?: 0,
                unbuiltCount = pObj.intField("unbuiltCount") ?: prev?.unbuiltCount ?: 0,
                blockedCount = pObj.intField("blockedCount") ?: prev?.blockedCount ?: 0,
                nightlyStatus = prev?.nightlyStatus ?: NightlyHealthStatus.UNKNOWN,
                isPaused = pObj.boolField("isPaused") ?: prev?.isPaused ?: false,
                isHeld = pObj.boolField("isHeld") ?: prev?.isHeld ?: false,
                platformOverlay = pObj.stringField("platformOverlay")?.takeIf { it.isNotBlank() } ?: prev?.platformOverlay,
                supportsAndroidBuild = pObj.boolField("supportsAndroidBuild") ?: prev?.supportsAndroidBuild,
                artifactExtensions = artifactExtensions,
            )
        }
        return parsed.sortedBy { it.key.lowercase() }
    }

    private fun parseProviderLimitsFromContainer(obj: JsonObject): List<ProviderLimitHold>? {
        val array = (obj["providerLimits"] ?: obj["providers"] ?: obj["limits"]) as? JsonArray ?: return null
        return array.mapNotNull { element -> parseProviderLimit(element) }
            .sortedWith(compareBy({ it.provider.lowercase() }, { it.pool.lowercase() }))
    }

    private fun parseProviderLimit(element: JsonElement): ProviderLimitHold? {
        val obj = element as? JsonObject ?: return null
        val provider = obj.stringField("provider")?.takeIf { it.isNotBlank() } ?: return null
        val pool = obj.stringField("pool")?.takeIf { it.isNotBlank() } ?: "default"
        val rawStatus = (obj.stringField("status") ?: obj.stringField("state")).orEmpty().trim().lowercase()
        val status = when (rawStatus) {
            "ready", "ok", "active" -> ProviderPoolStatus.READY
            "limit_held", "limit-held", "limited", "held", "limit" -> ProviderPoolStatus.LIMIT_HELD
            "off", "disabled" -> ProviderPoolStatus.OFF
            else -> if (obj.boolField("enabled") == false) ProviderPoolStatus.OFF else ProviderPoolStatus.READY
        }
        val resetEpochMs = obj.longField("resetAtEpochMs")
            ?: obj.stringField("resetAtUtc")?.let { parseIsoEpochMs(it) }
            ?: obj.stringField("resetAt")?.let { parseIsoEpochMs(it) }
        return ProviderLimitHold(
            provider = provider,
            pool = pool,
            status = status,
            reason = obj.stringField("reason")?.takeIf { it.isNotBlank() },
            resetAtEpochMs = resetEpochMs,
        )
    }

    private fun parseNightlyFromContainer(obj: JsonObject): List<NightlyHealthDot>? {
        val array = (obj["nightlyHealth"] ?: obj["nightly"] ?: obj["rows"]) as? JsonArray ?: return null
        return array.mapNotNull { element -> parseNightlyDot(element) }
            .sortedBy { it.projectKey.lowercase() }
    }

    private fun parseNightlyDot(element: JsonElement): NightlyHealthDot? {
        val obj = element as? JsonObject ?: return null
        val key = (obj.stringField("projectKey") ?: obj.stringField("repo"))?.takeIf { it.isNotBlank() } ?: return null
        val rawStatus = (obj.stringField("status") ?: obj.stringField("state")).orEmpty().trim().lowercase()
        val isStale = obj.boolField("isStale") == true
        val status = when {
            rawStatus == "green" || rawStatus == "ok" || rawStatus == "pass" -> if (isStale) NightlyHealthStatus.STALE else NightlyHealthStatus.GREEN
            rawStatus == "red" || rawStatus == "fail" || rawStatus == "failed" -> NightlyHealthStatus.RED
            rawStatus == "stale" || isStale -> NightlyHealthStatus.STALE
            else -> NightlyHealthStatus.UNKNOWN
        }
        val lastRunAtEpochMs = obj.longField("lastRunAtEpochMs")
            ?: obj.stringField("lastRunAtUtc")?.let { parseIsoEpochMs(it) }
        val failureCount = obj.intField("failureCount")
            ?: (obj["failures"] as? JsonArray)?.size
            ?: 0
        return NightlyHealthDot(
            projectKey = key,
            status = status,
            lastRunAtEpochMs = lastRunAtEpochMs,
            failureCount = failureCount.coerceAtLeast(0),
        )
    }

    private fun parseInboxFromContainer(obj: JsonObject): InboxApprovalCounts? {
        val nested = (obj["inboxSummary"] ?: obj["triageCounts"] ?: obj["counts"]) as? JsonObject
        val source = nested ?: obj
        val hasAny = listOf(
            "pendingInbox",
            "inbox",
            "pendingApprovals",
            "approvals",
            "pendingQuestions",
            "questions",
            "pendingOwnerActions",
            "ownerActions",
            "pendingDeviceTests",
            "deviceTests",
        ).any { source.containsKey(it) }
        if (!hasAny) return null
        return InboxApprovalCounts(
            pendingInbox = (source.intField("pendingInbox") ?: source.intField("inbox") ?: 0).coerceAtLeast(0),
            pendingApprovals = (source.intField("pendingApprovals") ?: source.intField("approvals") ?: 0).coerceAtLeast(0),
            pendingQuestions = (source.intField("pendingQuestions") ?: source.intField("questions") ?: 0).coerceAtLeast(0),
            pendingOwnerActions = (source.intField("pendingOwnerActions") ?: source.intField("ownerActions") ?: 0).coerceAtLeast(0),
            pendingDeviceTests = (source.intField("pendingDeviceTests") ?: source.intField("deviceTests") ?: 0).coerceAtLeast(0),
        )
    }

    private fun parseIsoEpochMs(raw: String): Long? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        return runCatching { OffsetDateTime.parse(trimmed).toInstant().toEpochMilli() }
            .getOrElse { runCatching { Instant.parse(trimmed).toEpochMilli() }.getOrNull() }
    }

    private fun resolveRunState(paused: Boolean, globalStop: Boolean): PortfolioRunState = when {
        globalStop -> PortfolioRunState.STOPPED
        paused -> PortfolioRunState.PAUSED
        else -> PortfolioRunState.ACTIVE
    }

    private fun emptySnapshot(nowEpochMs: Long): PortfolioSnapshot = PortfolioSnapshot(
        schemaVersion = 1,
        snapshotSeq = 0L,
        lastSyncedAtEpochMs = nowEpochMs,
        runState = PortfolioRunState.ACTIVE,
        activeWorkerCount = 0,
        inboxSummary = InboxApprovalCounts(),
    )

    private fun parseObject(raw: String): JsonObject? {
        if (raw.isBlank()) return null
        return runCatching { json.parseToJsonElement(raw).jsonObject }.getOrNull()
    }

    private fun JsonObject.stringField(name: String): String? =
        (this[name] as? JsonPrimitive)?.contentOrNull

    private fun JsonObject.intField(name: String): Int? =
        (this[name] as? JsonPrimitive)?.intOrNull

    private fun JsonObject.longField(name: String): Long? =
        (this[name] as? JsonPrimitive)?.longOrNull

    private fun JsonObject.boolField(name: String): Boolean? =
        (this[name] as? JsonPrimitive)?.booleanOrNull
}
