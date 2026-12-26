package com.sza.pqcontrol.ui.triage

import com.sza.pqcontrol.triage.DeviceTestCard
import com.sza.pqcontrol.triage.OwnerActionCard
import com.sza.pqcontrol.triage.OwnerActionDecisionKind
import com.sza.pqcontrol.triage.SharedQuizQuestionGroup
import com.sza.pqcontrol.triage.SpecApprovalCard
import com.sza.pqcontrol.triage.TriageDeckCounts
import com.sza.pqcontrol.triage.TriageDeckNormalizer
import com.sza.pqcontrol.triage.TriageDeckSnapshot
import com.sza.pqcontrol.triage.TriageTabKind

data class TriageDeckTabBadge(
    val tab: TriageTabKind,
    val label: String,
    val count: Int,
    val secondaryCount: Int = 0,
)

data class TriageDeckFeedback(
    val message: String,
    val isError: Boolean = false,
)

sealed interface TriageSheetState {
    data object Hidden : TriageSheetState

    data class ApproveConfirm(
        val card: SpecApprovalCard,
    ) : TriageSheetState

    data class RequestChanges(
        val card: SpecApprovalCard,
        val feedbackText: String = "",
        val validationError: String? = null,
        val dictationMessage: String? = null,
    ) : TriageSheetState

    data class RejectSpec(
        val card: SpecApprovalCard,
        val reasonText: String = "",
        val validationError: String? = null,
        val dictationMessage: String? = null,
    ) : TriageSheetState

    data class OwnerActionDone(
        val card: OwnerActionCard,
        val observedText: String = "",
        val validationError: String? = null,
        val dictationMessage: String? = null,
    ) : TriageSheetState
}

data class TriageDeckUiState(
    val selectedTab: TriageTabKind = TriageTabKind.APPROVALS,
    val selectedProject: String? = null,
    val availableProjects: List<String> = emptyList(),
    val sourceSnapshot: TriageDeckSnapshot? = null,
    val filteredSnapshot: TriageDeckSnapshot = TriageDeckSnapshot(),
    val tabBadges: List<TriageDeckTabBadge> = defaultTabBadges(),
    val isOnline: Boolean = false,
    val isLoading: Boolean = false,
    val isFromCache: Boolean = false,
    val busyTargetKey: String? = null,
    val activeSheet: TriageSheetState = TriageSheetState.Hidden,
    val feedback: TriageDeckFeedback? = null,
) {
    val offlineDisabledNotice: String?
        get() = if (isOnline) null else OFFLINE_REQUIRED_LABEL

    companion object {
        const val OFFLINE_REQUIRED_LABEL = "Требуется подключение к сети"

        fun defaultTabBadges(): List<TriageDeckTabBadge> = listOf(
            TriageDeckTabBadge(TriageTabKind.APPROVALS, "Одобрения", 0),
            TriageDeckTabBadge(TriageTabKind.QUESTIONS, "Вопросы", 0),
            TriageDeckTabBadge(TriageTabKind.OWNER_ACTIONS, "Действия", 0),
            TriageDeckTabBadge(TriageTabKind.DEVICE_TESTS, "Тесты на устройствах", 0),
        )
    }
}

/**
 * Pure reducer for the Focused Triage Deck UI.
 * Keeps all four triage lists sorted by freesCount descending, keeps strategic approvals
 * individual, and updates multi-ticket shared question groups accurately.
 */
object TriageDeckUiReducer {
    fun extractAvailableProjects(snapshot: TriageDeckSnapshot): List<String> {
        val projects = linkedMapOf<String, String>()
        fun addRepo(raw: String) {
            val clean = raw.trim()
            if (clean.isNotEmpty()) {
                projects.putIfAbsent(clean.lowercase(), clean)
            }
        }
        snapshot.approvals.forEach { addRepo(it.repo) }
        snapshot.questions.forEach { group ->
            group.items.forEach { addRepo(it.repo) }
            group.affectedTickets.forEach { ref ->
                val colonIdx = ref.indexOf(':')
                if (colonIdx > 0) addRepo(ref.substring(0, colonIdx))
            }
        }
        snapshot.ownerActions.forEach { addRepo(it.repo) }
        snapshot.deviceTests.forEach { addRepo(it.repo) }
        return projects.values.sortedBy { it.lowercase() }
    }

    fun reduce(
        snapshot: TriageDeckSnapshot?,
        selectedTab: TriageTabKind,
        selectedProject: String?,
        isOnline: Boolean,
        isLoading: Boolean,
        isFromCache: Boolean,
        busyTargetKey: String?,
        activeSheet: TriageSheetState,
        feedback: TriageDeckFeedback?,
    ): TriageDeckUiState {
        val cleanProject = selectedProject?.trim()?.ifEmpty { null }
        val normalized = snapshot?.let { TriageDeckNormalizer.normalize(it) }
        val projects = normalized?.let { extractAvailableProjects(it) }.orEmpty()
        val effectiveProject = cleanProject?.takeIf { key ->
            projects.isEmpty() || projects.any { it.equals(key, ignoreCase = true) }
        } ?: cleanProject
        val filtered = normalized?.let {
            TriageDeckNormalizer.filter(it, project = effectiveProject)
        } ?: TriageDeckSnapshot()

        val badges = buildTabBadges(filtered)
        return TriageDeckUiState(
            selectedTab = selectedTab,
            selectedProject = effectiveProject,
            availableProjects = projects,
            sourceSnapshot = normalized,
            filteredSnapshot = filtered,
            tabBadges = badges,
            isOnline = isOnline,
            isLoading = isLoading,
            isFromCache = isFromCache,
            busyTargetKey = busyTargetKey,
            activeSheet = activeSheet,
            feedback = feedback,
        )
    }

    fun removeAppliedApproval(
        snapshot: TriageDeckSnapshot,
        ticketRef: String,
    ): TriageDeckSnapshot {
        val remaining = snapshot.approvals.filterNot {
            it.ticketRef.equals(ticketRef, ignoreCase = true)
        }
        return TriageDeckNormalizer.normalize(
            snapshot.copy(
                counts = TriageDeckCounts(),
                approvals = remaining,
            ),
        )
    }

    fun removeSettledQuestionGroup(
        snapshot: TriageDeckSnapshot,
        shareKey: String,
        settledTickets: List<String>,
        allSucceeded: Boolean,
    ): TriageDeckSnapshot {
        val normalizedKey = shareKey.trim()
        val settledSet = settledTickets.mapNotNull { it.trim().lowercase().ifEmpty { null } }.toSet()

        val updatedGroups = if (allSucceeded) {
            snapshot.questions.mapNotNull { group ->
                val isTargetGroup = if (normalizedKey.isNotEmpty()) {
                    group.shareKey.equals(normalizedKey, ignoreCase = true)
                } else {
                    group.affectedTickets.any { it.lowercase() in settledSet } ||
                        group.items.any { it.ticketRef.lowercase() in settledSet }
                }
                if (isTargetGroup) {
                    null
                } else {
                    pruneSettledTicketsFromGroup(group, settledSet)
                }
            }
        } else {
            snapshot.questions.mapNotNull { group ->
                pruneSettledTicketsFromGroup(group, settledSet)
            }
        }

        return TriageDeckNormalizer.normalize(
            snapshot.copy(
                counts = TriageDeckCounts(),
                questions = updatedGroups,
            ),
        )
    }

    fun applyOwnerActionUpdate(
        snapshot: TriageDeckSnapshot,
        ticketRef: String,
        decision: OwnerActionDecisionKind,
    ): TriageDeckSnapshot {
        val updatedActions = when (decision) {
            OwnerActionDecisionKind.DONE -> snapshot.ownerActions.filterNot {
                it.ticketRef.equals(ticketRef, ignoreCase = true)
            }

            OwnerActionDecisionKind.DEFER -> snapshot.ownerActions.map { card ->
                if (card.ticketRef.equals(ticketRef, ignoreCase = true)) {
                    card.copy(isDeferred = true)
                } else {
                    card
                }
            }
        }
        return TriageDeckNormalizer.normalize(
            snapshot.copy(
                counts = TriageDeckCounts(),
                ownerActions = updatedActions,
            ),
        )
    }

    private fun buildTabBadges(snapshot: TriageDeckSnapshot): List<TriageDeckTabBadge> {
        val approvalCount = snapshot.approvals.size
        val questionGroupCount = snapshot.questions.size
        val questionTicketCount = snapshot.questions.sumOf { group ->
            if (group.affectedTickets.isNotEmpty()) group.affectedTickets.size else group.items.size
        }
        val activeOwnerCount = snapshot.ownerActions.count { !it.isDeferred }
        val deferredOwnerCount = snapshot.ownerActions.count { it.isDeferred }
        val deviceTestCount = snapshot.deviceTests.size

        return listOf(
            TriageDeckTabBadge(
                tab = TriageTabKind.APPROVALS,
                label = "Одобрения",
                count = approvalCount,
            ),
            TriageDeckTabBadge(
                tab = TriageTabKind.QUESTIONS,
                label = "Вопросы",
                count = questionGroupCount,
                secondaryCount = questionTicketCount,
            ),
            TriageDeckTabBadge(
                tab = TriageTabKind.OWNER_ACTIONS,
                label = "Действия",
                count = activeOwnerCount,
                secondaryCount = deferredOwnerCount,
            ),
            TriageDeckTabBadge(
                tab = TriageTabKind.DEVICE_TESTS,
                label = "Тесты на устройствах",
                count = deviceTestCount,
            ),
        )
    }

    private fun pruneSettledTicketsFromGroup(
        group: SharedQuizQuestionGroup,
        settledSet: Set<String>,
    ): SharedQuizQuestionGroup? {
        if (settledSet.isEmpty()) return group
        val remainingItems = group.items.filterNot { item ->
            val ref = item.ticketRef.ifBlank { "${item.repo}:${item.id}" }
            ref.lowercase() in settledSet
        }
        val remainingRefs = group.affectedTickets.filterNot { it.lowercase() in settledSet }
        val finalRefs = if (remainingRefs.isNotEmpty()) {
            remainingRefs
        } else {
            remainingItems.mapNotNull { item ->
                item.ticketRef.ifBlank { "${item.repo}:${item.id}" }.takeIf { it.isNotBlank() && it != ":" }
            }
        }
        if (finalRefs.isEmpty() && remainingItems.isEmpty()) return null
        return group.copy(
            items = remainingItems,
            affectedTickets = finalRefs,
            isShared = finalRefs.size > 1,
        )
    }
}

fun DeviceTestCard.formattedPlatformLabel(): String = when (platformKind) {
    com.sza.pqcontrol.triage.ManualTestPlatformKind.ANDROID -> "Android"
    com.sza.pqcontrol.triage.ManualTestPlatformKind.WINDOWS -> "Windows"
    com.sza.pqcontrol.triage.ManualTestPlatformKind.WEB -> "Веб"
    com.sza.pqcontrol.triage.ManualTestPlatformKind.ALL -> "Все"
    com.sza.pqcontrol.triage.ManualTestPlatformKind.OTHER -> "Другое"
}
