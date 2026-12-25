package com.sza.pqcontrol.triage

import com.sza.pqcontrol.domain.model.InboxApprovalCounts
import kotlinx.serialization.Serializable

@Serializable
enum class TriageTabKind {
    APPROVALS,
    QUESTIONS,
    OWNER_ACTIONS,
    DEVICE_TESTS,
}

@Serializable
enum class ManualTestPlatformKind(val wireName: String) {
    ALL("all"),
    ANDROID("android"),
    WINDOWS("windows"),
    WEB("web"),
    OTHER("other");

    companion object {
        fun fromWire(raw: String?): ManualTestPlatformKind {
            return when (raw?.trim()?.lowercase()) {
                "android" -> ANDROID
                "windows" -> WINDOWS
                "web" -> WEB
                "other" -> OTHER
                "", "all", null -> ALL
                else -> OTHER
            }
        }
    }
}

@Serializable
data class TriageDeckCounts(
    val approvals: Int = 0,
    val questions: Int = 0,
    val questionTickets: Int = 0,
    val ownerActions: Int = 0,
    val deferredOwnerActions: Int = 0,
    val deviceTests: Int = 0,
    val externalWaits: Int = 0,
    val stalledTickets: Int = 0,
    val totalWaiting: Int = 0,
) {
    fun toInboxApprovalCounts(): InboxApprovalCounts = InboxApprovalCounts(
        pendingInbox = externalWaits + stalledTickets,
        pendingApprovals = approvals,
        pendingQuestions = questions,
        pendingOwnerActions = ownerActions,
        pendingDeviceTests = deviceTests,
    )
}

@Serializable
data class SpecApprovalCard(
    val repo: String = "",
    val id: String = "",
    val ticketRef: String = "",
    val title: String = "",
    val summaryLine: String = "",
    val whatItIs: String = "",
    val whoNeedsIt: String = "",
    val whatUserWillSee: String = "",
    val notIncluded: String = "",
    val sizeAndRisk: String = "",
    val openChoices: String = "",
    val updatedAtUtc: String? = null,
    val ageDays: Double = 0.0,
    val priority: Int = 0,
    val freesCount: Int = 0,
    val unblockChain: List<String> = emptyList(),
    val statusNote: String = "",
    val questionBlockState: String = "",
)

@Serializable
data class QuizOptionCard(
    val label: String = "",
    val consequence: String = "",
    val isRecommended: Boolean = false,
    val rawText: String = "",
)

@Serializable
data class QuizTicketItem(
    val repo: String = "",
    val id: String = "",
    val ticketRef: String = "",
    val title: String = "",
    val updatedAtUtc: String? = null,
    val freesCount: Int = 0,
)

@Serializable
data class SharedQuizQuestionGroup(
    val shareKey: String = "",
    val questionText: String = "",
    val isShared: Boolean = false,
    val freesCount: Int = 0,
    val unblockChain: List<String> = emptyList(),
    val maxPriority: Int = 0,
    val oldestUtc: String? = null,
    val maxAgeDays: Double = 0.0,
    val affectedTickets: List<String> = emptyList(),
    val options: List<QuizOptionCard> = emptyList(),
    val items: List<QuizTicketItem> = emptyList(),
)

@Serializable
data class OwnerActionCard(
    val repo: String = "",
    val id: String = "",
    val ticketRef: String = "",
    val title: String = "",
    val status: String = "",
    val sittingKey: String = "",
    val sittingTitle: String = "",
    val primaryActionText: String = "",
    val actionTexts: List<String> = emptyList(),
    val ownerClassWhy: String = "",
    val notBeforeDate: String? = null,
    val isNotYetDue: Boolean = false,
    val isDeferred: Boolean = false,
    val updatedAtUtc: String? = null,
    val ageDays: Double = 0.0,
    val priority: Int = 0,
    val freesCount: Int = 0,
    val unblockChain: List<String> = emptyList(),
)

@Serializable
data class DeviceTestCard(
    val repo: String = "",
    val id: String = "",
    val ticketRef: String = "",
    val title: String = "",
    val platform: String = "other",
    val deviceChecks: List<String> = emptyList(),
    val updatedAtUtc: String? = null,
    val ageDays: Double = 0.0,
    val priority: Int = 0,
    val freesCount: Int = 0,
    val unblockChain: List<String> = emptyList(),
    val buildHintPath: String? = null,
) {
    val platformKind: ManualTestPlatformKind
        get() = ManualTestPlatformKind.fromWire(platform)
}

@Serializable
data class TriageDeckSnapshot(
    val schemaVersion: Int = 1,
    val capturedAtUtc: String = "",
    val syncedAtEpochMs: Long = 0L,
    val project: String = "",
    val platform: String = "all",
    val truncated: Boolean = false,
    val counts: TriageDeckCounts = TriageDeckCounts(),
    val approvals: List<SpecApprovalCard> = emptyList(),
    val questions: List<SharedQuizQuestionGroup> = emptyList(),
    val ownerActions: List<OwnerActionCard> = emptyList(),
    val deviceTests: List<DeviceTestCard> = emptyList(),
) {
    fun sortedByImpact(): TriageDeckSnapshot = TriageDeckNormalizer.normalize(this)
}

@Serializable
enum class ApprovalDecisionKind(val wireName: String) {
    APPROVE("approve"),
    REQUEST_CHANGES("request-changes"),
    REJECT("reject"),
}

@Serializable
enum class OwnerActionDecisionKind(val wireName: String) {
    DONE("done"),
    DEFER("defer"),
}

@Serializable
enum class DeviceTestDecisionKind(val wireName: String) {
    PASS("pass"),
    FAIL("fail"),
}

@Serializable
data class ApprovalDecisionResponse(
    val ticketRef: String = "",
    val decision: String = "",
    val success: Boolean = false,
    val targetStatus: String = "",
    val message: String = "",
)

@Serializable
data class QuizTicketDecisionItem(
    val ticketRef: String = "",
    val success: Boolean = false,
    val targetStatus: String = "",
    val message: String = "",
)

@Serializable
data class QuizAnswerResponse(
    val shareKey: String = "",
    val affectedTickets: List<String> = emptyList(),
    val allSucceeded: Boolean = false,
    val message: String = "",
    val results: List<QuizTicketDecisionItem> = emptyList(),
)

@Serializable
data class OwnerActionDecisionResponse(
    val ticketRef: String = "",
    val decision: String = "",
    val success: Boolean = false,
    val targetStatus: String = "",
    val message: String = "",
)

@Serializable
data class DeviceTestDecisionResponse(
    val ticketRef: String = "",
    val decision: String = "",
    val success: Boolean = false,
    val targetStatus: String = "",
    val message: String = "",
    val copiedAttachments: List<String> = emptyList(),
    val attachmentLinks: List<String> = emptyList(),
)

@Serializable
data class StaleConflictDetail(
    val ticketRef: String = "",
    val expectedUpdatedAtUtc: String? = null,
    val actualUpdatedAtUtc: String? = null,
)

/**
 * Normalizes triage snapshots: groups identical routine questions by shareKey while never
 * grouping strategic SpecApprovalCard items, and sorts every section by freesCount descending.
 */
object TriageDeckNormalizer {
    private val approvalOrder = compareByDescending<SpecApprovalCard> { it.freesCount }
        .thenByDescending { it.priority }
        .thenByDescending { it.ageDays }
        .thenBy { it.ticketRef.lowercase() }

    private val questionOrder = compareByDescending<SharedQuizQuestionGroup> { it.freesCount }
        .thenByDescending { it.maxPriority }
        .thenByDescending { it.maxAgeDays }
        .thenBy { it.shareKey.lowercase() }

    private val ownerActionOrder = compareByDescending<OwnerActionCard> { it.freesCount }
        .thenByDescending { it.priority }
        .thenByDescending { it.ageDays }
        .thenBy { it.ticketRef.lowercase() }

    private val deviceTestOrder = compareByDescending<DeviceTestCard> { it.freesCount }
        .thenByDescending { it.priority }
        .thenByDescending { it.ageDays }
        .thenBy { it.ticketRef.lowercase() }

    fun normalize(snapshot: TriageDeckSnapshot): TriageDeckSnapshot {
        // Strategic approvals are NEVER grouped into shared cards.
        val sortedApprovals = snapshot.approvals.sortedWith(approvalOrder)

        val mergedQuestions = mergeRoutineQuestions(snapshot.questions)
            .sortedWith(questionOrder)

        val sortedOwnerActions = snapshot.ownerActions.sortedWith(ownerActionOrder)
        val sortedDeviceTests = snapshot.deviceTests.sortedWith(deviceTestOrder)

        val recomputedQuestionTickets = mergedQuestions.sumOf { group ->
            if (group.affectedTickets.isNotEmpty()) group.affectedTickets.size else group.items.size
        }
        val normalizedCounts = if (snapshot.counts == TriageDeckCounts()) {
            TriageDeckCounts(
                approvals = sortedApprovals.size,
                questions = mergedQuestions.size,
                questionTickets = recomputedQuestionTickets,
                ownerActions = sortedOwnerActions.count { !it.isDeferred },
                deferredOwnerActions = sortedOwnerActions.count { it.isDeferred },
                deviceTests = sortedDeviceTests.size,
                totalWaiting = sortedApprovals.size +
                    recomputedQuestionTickets +
                    sortedOwnerActions.size +
                    sortedDeviceTests.size,
            )
        } else {
            snapshot.counts
        }

        return snapshot.copy(
            counts = normalizedCounts,
            approvals = sortedApprovals,
            questions = mergedQuestions,
            ownerActions = sortedOwnerActions,
            deviceTests = sortedDeviceTests,
        )
    }

    fun filter(
        snapshot: TriageDeckSnapshot,
        project: String? = null,
        platform: ManualTestPlatformKind = ManualTestPlatformKind.ALL,
    ): TriageDeckSnapshot {
        val cleanProject = project?.trim().orEmpty()
        val hasProject = cleanProject.isNotEmpty()

        val filteredApprovals = if (hasProject) {
            snapshot.approvals.filter { it.repo.equals(cleanProject, ignoreCase = true) }
        } else {
            snapshot.approvals
        }

        val filteredQuestions = if (hasProject) {
            snapshot.questions.mapNotNull { group ->
                val matchingItems = group.items.filter { it.repo.equals(cleanProject, ignoreCase = true) }
                val matchingRefs = group.affectedTickets.filter {
                    it.startsWith("$cleanProject:", ignoreCase = true)
                }
                if (matchingItems.isEmpty() && matchingRefs.isEmpty()) {
                    null
                } else {
                    val refs = if (matchingRefs.isNotEmpty()) matchingRefs else matchingItems.map { it.ticketRef }
                    group.copy(
                        items = matchingItems,
                        affectedTickets = refs,
                        isShared = refs.size > 1,
                    )
                }
            }
        } else {
            snapshot.questions
        }

        val filteredOwnerActions = if (hasProject) {
            snapshot.ownerActions.filter { it.repo.equals(cleanProject, ignoreCase = true) }
        } else {
            snapshot.ownerActions
        }

        val filteredDeviceTests = snapshot.deviceTests.filter { card ->
            val projectOk = !hasProject || card.repo.equals(cleanProject, ignoreCase = true)
            val platformOk = platform == ManualTestPlatformKind.ALL || card.platformKind == platform
            projectOk && platformOk
        }

        val filteredQuestionTickets = filteredQuestions.sumOf { group ->
            if (group.affectedTickets.isNotEmpty()) group.affectedTickets.size else group.items.size
        }
        val activeOwnerActions = filteredOwnerActions.count { !it.isDeferred }
        val deferredOwnerActions = filteredOwnerActions.count { it.isDeferred }

        return normalize(
            snapshot.copy(
                project = cleanProject,
                platform = platform.wireName,
                counts = TriageDeckCounts(
                    approvals = filteredApprovals.size,
                    questions = filteredQuestions.size,
                    questionTickets = filteredQuestionTickets,
                    ownerActions = activeOwnerActions,
                    deferredOwnerActions = deferredOwnerActions,
                    deviceTests = filteredDeviceTests.size,
                    externalWaits = if (hasProject) 0 else snapshot.counts.externalWaits,
                    stalledTickets = if (hasProject) 0 else snapshot.counts.stalledTickets,
                    totalWaiting = filteredApprovals.size +
                        filteredQuestionTickets +
                        activeOwnerActions +
                        filteredDeviceTests.size +
                        (if (hasProject) 0 else snapshot.counts.externalWaits + snapshot.counts.stalledTickets),
                ),
                approvals = filteredApprovals,
                questions = filteredQuestions,
                ownerActions = filteredOwnerActions,
                deviceTests = filteredDeviceTests,
            ),
        )
    }

    fun isBatchApprovalTarget(rawTarget: String): Boolean {
        val trimmed = rawTarget.trim()
        if (trimmed.isEmpty()) return false
        if (trimmed.equals("all", ignoreCase = true)) return true
        if (trimmed == "*") return true
        return trimmed.contains(',') || trimmed.contains(';')
    }

    private fun mergeRoutineQuestions(
        groups: List<SharedQuizQuestionGroup>,
    ): List<SharedQuizQuestionGroup> {
        if (groups.isEmpty()) return emptyList()
        val ungrouped = mutableListOf<SharedQuizQuestionGroup>()
        val byKey = LinkedHashMap<String, MutableList<SharedQuizQuestionGroup>>()

        for (group in groups) {
            val normalizedKey = group.shareKey.trim().lowercase()
            if (normalizedKey.isEmpty()) {
                val uniqueRefs = collectTicketRefs(listOf(group))
                ungrouped.add(group.copy(affectedTickets = uniqueRefs, isShared = uniqueRefs.size > 1))
            } else {
                byKey.getOrPut(normalizedKey) { mutableListOf() }.add(group)
            }
        }

        val merged = mutableListOf<SharedQuizQuestionGroup>()
        for ((_, cluster) in byKey) {
            if (cluster.size == 1) {
                val single = cluster[0]
                val uniqueRefs = collectTicketRefs(cluster)
                merged.add(
                    single.copy(
                        affectedTickets = uniqueRefs,
                        isShared = single.isShared || uniqueRefs.size > 1,
                    ),
                )
            } else {
                val head = cluster.first()
                val itemsByRef = LinkedHashMap<String, QuizTicketItem>()
                for (g in cluster) {
                    for (item in g.items) {
                        val refKey = item.ticketRef.ifBlank { "${item.repo}:${item.id}" }.lowercase()
                        if (!itemsByRef.containsKey(refKey)) {
                            itemsByRef[refKey] = item
                        }
                    }
                }
                val uniqueRefs = collectTicketRefs(cluster)
                val uniqueChain = linkedSetOf<String>()
                for (g in cluster) {
                    for (entry in g.unblockChain) {
                        if (entry.isNotBlank()) uniqueChain.add(entry)
                    }
                }
                val oldestUtc = cluster.mapNotNull { it.oldestUtc?.takeIf(String::isNotBlank) }.minOrNull()
                val mergedOptions = cluster.firstOrNull { it.options.isNotEmpty() }?.options ?: emptyList()
                val totalFrees = maxOf(
                    cluster.sumOf { it.freesCount },
                    uniqueChain.size,
                )
                merged.add(
                    head.copy(
                        isShared = uniqueRefs.size > 1 || itemsByRef.size > 1,
                        freesCount = totalFrees,
                        unblockChain = uniqueChain.toList(),
                        maxPriority = cluster.maxOf { it.maxPriority },
                        oldestUtc = oldestUtc,
                        maxAgeDays = cluster.maxOf { it.maxAgeDays },
                        affectedTickets = uniqueRefs,
                        options = mergedOptions,
                        items = itemsByRef.values.toList(),
                    ),
                )
            }
        }
        merged.addAll(ungrouped)
        return merged
    }

    private fun collectTicketRefs(cluster: List<SharedQuizQuestionGroup>): List<String> {
        val seen = linkedSetOf<String>()
        for (g in cluster) {
            for (ref in g.affectedTickets) {
                if (ref.isNotBlank()) seen.add(ref)
            }
            for (item in g.items) {
                val ref = item.ticketRef.ifBlank { "${item.repo}:${item.id}" }
                if (ref.isNotBlank() && ref != ":") seen.add(ref)
            }
        }
        return seen.toList()
    }
}
