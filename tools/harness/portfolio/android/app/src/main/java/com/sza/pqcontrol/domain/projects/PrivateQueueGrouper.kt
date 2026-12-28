package com.sza.pqcontrol.domain.projects

import com.sza.pqcontrol.domain.model.PrivateQueueTicket
import com.sza.pqcontrol.domain.model.ProjectPrivateQueue
import com.sza.pqcontrol.domain.model.ReleasePackageGroup
import com.sza.pqcontrol.domain.model.TicketQueueSection
import java.util.Locale

data class RawQueueRow(
    val repo: String,
    val id: String,
    val target: String = "",
    val title: String? = null,
    val status: String = "",
    val packageLabel: String? = null,
    val isHeld: Boolean = false,
    val isPinned: Boolean = false,
    val isRunnable: Boolean = true,
    val complexity: Int? = null,
    val priority: Int = 50,
    val blockerSummary: String? = null,
)

object PrivateQueueGrouper {
    const val UNSCHEDULED_PACKAGE_NUMBER = Int.MAX_VALUE
    const val UNSCHEDULED_LABEL = "Unscheduled"
    // Label written by earlier builds; still accepted from cached and wire data.
    private const val LEGACY_UNSCHEDULED_LABEL = "Без пакета"
    private val PACKAGE_NUMBER_REGEX = Regex("""(\d+)""")
    private val PURE_NUMBER_REGEX = Regex("""^\d+$""")
    private val STANDARD_PACKAGE_REGEX = Regex("""(?i)^(?:package|пакет)\s*(\d+)$""")

    private val ticketComparator: Comparator<PrivateQueueTicket> = compareByDescending<PrivateQueueTicket> {
        it.isPinned
    }.thenBy {
        it.isHeld
    }.thenBy {
        it.priority
    }.thenBy {
        it.id.lowercase(Locale.ROOT)
    }

    fun classifySection(
        status: String,
        explicitSection: TicketQueueSection? = null,
        packageLabel: String? = null,
    ): TicketQueueSection {
        val normStatus = status.trim().lowercase(Locale.ROOT)
        if (normStatus.startsWith("block")) {
            return TicketQueueSection.WAITING
        }
        if (normStatus == "implemented" || normStatus == "verified") {
            return TicketQueueSection.RELEASE_READY
        }
        val normPkg = packageLabel?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (normPkg == "waiting") {
            return TicketQueueSection.WAITING
        }
        if (normPkg == "release-ready" || normPkg == "release ready") {
            return TicketQueueSection.RELEASE_READY
        }
        return explicitSection ?: TicketQueueSection.PACKAGE
    }

    fun numberedPackageLabel(number: Int): String = "Package $number"

    fun parsePackageNumber(packageLabel: String?): Pair<Int, String> {
        val trimmed = packageLabel?.trim().orEmpty()
        if (trimmed.isEmpty() ||
            trimmed == "--" ||
            trimmed.equals("unscheduled", ignoreCase = true) ||
            trimmed.equals(UNSCHEDULED_LABEL, ignoreCase = true) ||
            trimmed.equals(LEGACY_UNSCHEDULED_LABEL, ignoreCase = true)
        ) {
            return UNSCHEDULED_PACKAGE_NUMBER to UNSCHEDULED_LABEL
        }
        if (PURE_NUMBER_REGEX.matches(trimmed)) {
            val number = trimmed.toIntOrNull()
            if (number != null && number > 0) {
                return number to numberedPackageLabel(number)
            }
        }
        val standardMatch = STANDARD_PACKAGE_REGEX.matchEntire(trimmed)
        if (standardMatch != null) {
            val number = standardMatch.groupValues[1].toIntOrNull()
            if (number != null && number > 0) {
                return number to numberedPackageLabel(number)
            }
        }
        val match = PACKAGE_NUMBER_REGEX.find(trimmed)
        if (match != null) {
            val number = match.groupValues[1].toIntOrNull()
            if (number != null && number > 0) {
                return number to trimmed
            }
        }
        return (UNSCHEDULED_PACKAGE_NUMBER - 1) to trimmed
    }

    fun groupTickets(
        projectKey: String,
        tickets: List<PrivateQueueTicket>,
        currentRelease: Int? = null,
        packageByTicketId: Map<String, String> = emptyMap(),
    ): ProjectPrivateQueue {
        val packageBuckets = LinkedHashMap<Pair<Int, String>, MutableList<PrivateQueueTicket>>()
        val releaseReady = ArrayList<PrivateQueueTicket>()
        val waiting = ArrayList<PrivateQueueTicket>()

        for (ticket in tickets) {
            val rawPkg = packageByTicketId[ticket.id] ?: packageByTicketId[ticket.id.lowercase(Locale.ROOT)]
            val section = classifySection(
                status = ticket.status,
                explicitSection = ticket.section,
                packageLabel = rawPkg,
            )
            val normalizedTicket = ticket.copy(section = section)
            when (section) {
                TicketQueueSection.WAITING -> waiting.add(normalizedTicket)
                TicketQueueSection.RELEASE_READY -> releaseReady.add(normalizedTicket)
                TicketQueueSection.PACKAGE -> {
                    val key = parsePackageNumber(rawPkg)
                    packageBuckets.getOrPut(key) { ArrayList() }.add(normalizedTicket)
                }
            }
        }

        val sortedPackages = packageBuckets.entries
            .sortedWith(
                compareBy<Map.Entry<Pair<Int, String>, MutableList<PrivateQueueTicket>>> { it.key.first }
                    .thenBy { it.key.second.lowercase(Locale.ROOT) },
            )
            .map { entry ->
                ReleasePackageGroup(
                    packageNumber = entry.key.first,
                    label = entry.key.second,
                    tickets = entry.value.sortedWith(ticketComparator),
                )
            }

        val sortedReleaseReady = releaseReady.sortedWith(ticketComparator)
        val sortedWaiting = waiting.sortedWith(ticketComparator)
        val loadedCount = sortedPackages.sumOf { it.tickets.size } + sortedReleaseReady.size + sortedWaiting.size

        return ProjectPrivateQueue(
            projectKey = projectKey,
            currentRelease = currentRelease,
            packages = sortedPackages,
            releaseReady = sortedReleaseReady,
            waiting = sortedWaiting,
            loadedRowCount = loadedCount,
        )
    }

    fun fromRawRows(
        projectKey: String,
        rows: List<RawQueueRow>,
        existingQueue: ProjectPrivateQueue? = null,
        currentRelease: Int? = null,
    ): ProjectPrivateQueue {
        val existingById = LinkedHashMap<String, PrivateQueueTicket>()
        if (existingQueue != null) {
            for (pkg in existingQueue.packages) {
                for (ticket in pkg.tickets) {
                    existingById[ticket.id.lowercase(Locale.ROOT)] = ticket
                }
            }
            for (ticket in existingQueue.releaseReady) {
                existingById[ticket.id.lowercase(Locale.ROOT)] = ticket
            }
            for (ticket in existingQueue.waiting) {
                existingById[ticket.id.lowercase(Locale.ROOT)] = ticket
            }
        }

        val tickets = ArrayList<PrivateQueueTicket>(rows.size)
        val packageById = LinkedHashMap<String, String>(rows.size)

        for (row in rows) {
            val id = row.id.trim()
            if (id.isEmpty()) continue
            val existing = existingById[id.lowercase(Locale.ROOT)]
            val status = row.status.ifBlank { existing?.status.orEmpty() }
            val title = row.title?.takeIf { it.isNotBlank() } ?: existing?.title?.takeIf { it.isNotBlank() } ?: id
            val section = classifySection(
                status = status,
                explicitSection = existing?.section,
                packageLabel = row.packageLabel,
            )
            tickets.add(
                PrivateQueueTicket(
                    id = id,
                    title = title,
                    status = status,
                    complexity = row.complexity ?: existing?.complexity,
                    priority = if (existing != null && row.priority == 50) existing.priority else row.priority,
                    isPinned = row.isPinned,
                    isHeld = row.isHeld,
                    section = section,
                    blockerSummary = row.blockerSummary ?: existing?.blockerSummary,
                ),
            )
            if (!row.packageLabel.isNullOrBlank()) {
                packageById[id] = row.packageLabel
            }
        }

        return groupTickets(
            projectKey = projectKey,
            tickets = tickets,
            currentRelease = currentRelease ?: existingQueue?.currentRelease,
            packageByTicketId = packageById,
        )
    }

    fun normalizeQueue(queue: ProjectPrivateQueue): ProjectPrivateQueue {
        val allTickets = ArrayList<PrivateQueueTicket>()
        val packageById = LinkedHashMap<String, String>()

        for (pkg in queue.packages) {
            val label = if (pkg.label.isNotBlank()) {
                pkg.label
            } else if (pkg.packageNumber == UNSCHEDULED_PACKAGE_NUMBER) {
                UNSCHEDULED_LABEL
            } else {
                numberedPackageLabel(pkg.packageNumber)
            }
            for (ticket in pkg.tickets) {
                allTickets.add(ticket.copy(section = TicketQueueSection.PACKAGE))
                packageById[ticket.id] = label
            }
        }
        for (ticket in queue.releaseReady) {
            allTickets.add(ticket.copy(section = TicketQueueSection.RELEASE_READY))
        }
        for (ticket in queue.waiting) {
            allTickets.add(ticket.copy(section = TicketQueueSection.WAITING))
        }

        return groupTickets(
            projectKey = queue.projectKey,
            tickets = allTickets,
            currentRelease = queue.currentRelease,
            packageByTicketId = packageById,
        ).copy(
            totalCount = queue.totalCount,
            filteredCount = queue.filteredCount,
            loadedRowCount = if (queue.loadedRowCount > 0) queue.loadedRowCount else allTickets.size,
            truncated = queue.truncated,
            hasMore = queue.hasMore,
            nextOffset = queue.nextOffset,
            pagingSupported = queue.pagingSupported,
            serverPackageCount = queue.serverPackageCount,
            serverReleaseReadyCount = queue.serverReleaseReadyCount,
            serverWaitingCount = queue.serverWaitingCount,
            serverRunnableCount = queue.serverRunnableCount,
            activeSectionFilter = queue.activeSectionFilter,
            activeQuery = queue.activeQuery,
        )
    }

    fun applyLocalSteeringMutation(
        queue: ProjectPrivateQueue,
        ticketId: String,
        action: TicketSteeringAction,
    ): ProjectPrivateQueue {
        if (action == TicketSteeringAction.RUN_NOW) {
            return normalizeQueue(queue)
        }
        val cleanId = ticketId.trim()
        fun updateTicket(ticket: PrivateQueueTicket): PrivateQueueTicket {
            if (!ticket.id.equals(cleanId, ignoreCase = true)) return ticket
            return when (action) {
                TicketSteeringAction.PIN -> ticket.copy(isPinned = true)
                TicketSteeringAction.HOLD -> ticket.copy(isHeld = true)
                TicketSteeringAction.RELEASE -> ticket.copy(isHeld = false)
                TicketSteeringAction.RUN_NOW -> ticket
            }
        }

        val updated = queue.copy(
            packages = queue.packages.map { pkg ->
                pkg.copy(tickets = pkg.tickets.map(::updateTicket))
            },
            releaseReady = queue.releaseReady.map(::updateTicket),
            waiting = queue.waiting.map(::updateTicket),
        )
        return normalizeQueue(updated)
    }
}
