package com.sza.pqcontrol.domain.model

import kotlinx.serialization.Serializable

@Serializable
enum class PortfolioRunState {
    ACTIVE,
    PAUSED,
    STOPPED,
    OFFLINE,
}

@Serializable
enum class ConnectionStatus {
    CONNECTED,
    CONNECTING,
    OFFLINE,
}

@Serializable
enum class NightlyHealthStatus {
    GREEN,
    RED,
    STALE,
    UNKNOWN,
}

@Serializable
enum class TicketQueueSection {
    PACKAGE,
    RELEASE_READY,
    WAITING,
}

@Serializable
enum class ProviderPoolStatus {
    READY,
    LIMIT_HELD,
    OFF,
}

@Serializable
data class PortfolioSnapshot(
    val schemaVersion: Int = 1,
    val snapshotSeq: Long = 0L,
    val lastSyncedAtEpochMs: Long,
    val runState: PortfolioRunState,
    val activeWorkerCount: Int,
    val projects: List<ProjectSummary> = emptyList(),
    val privateQueues: Map<String, ProjectPrivateQueue> = emptyMap(),
    val workers: List<ActiveWorkerSnapshot> = emptyList(),
    val providerLimits: List<ProviderLimitHold> = emptyList(),
    val nightlyHealth: List<NightlyHealthDot> = emptyList(),
    val inboxSummary: InboxApprovalCounts = InboxApprovalCounts(),
)

@Serializable
data class ProjectSummary(
    val key: String,
    val name: String,
    val currentRelease: Int? = null,
    val runnableCount: Int = 0,
    val stalledCount: Int = 0,
    val unbuiltCount: Int = 0,
    val blockedCount: Int = 0,
    val nightlyStatus: NightlyHealthStatus = NightlyHealthStatus.UNKNOWN,
    val isPaused: Boolean = false,
    val isHeld: Boolean = false,
    val platformOverlay: String? = null,
    val supportsAndroidBuild: Boolean? = null,
    val artifactExtensions: List<String> = emptyList(),
)

@Serializable
data class ProjectPrivateQueue(
    val projectKey: String,
    val currentRelease: Int? = null,
    val packages: List<ReleasePackageGroup> = emptyList(),
    val releaseReady: List<PrivateQueueTicket> = emptyList(),
    val waiting: List<PrivateQueueTicket> = emptyList(),
    val totalCount: Int? = null,
    val filteredCount: Int? = null,
    val loadedRowCount: Int = 0,
    val truncated: Boolean = false,
    val hasMore: Boolean = false,
    val nextOffset: Int? = null,
    val pagingSupported: Boolean = false,
    val serverPackageCount: Int? = null,
    val serverReleaseReadyCount: Int? = null,
    val serverWaitingCount: Int? = null,
    val serverRunnableCount: Int? = null,
    val activeSectionFilter: String = "all",
    val activeQuery: String = "",
)

@Serializable
data class ReleasePackageGroup(
    val packageNumber: Int,
    val label: String,
    val tickets: List<PrivateQueueTicket> = emptyList(),
)

@Serializable
data class PrivateQueueTicket(
    val id: String,
    val title: String,
    val status: String,
    val complexity: Int? = null,
    val priority: Int = 50,
    val isPinned: Boolean = false,
    val isHeld: Boolean = false,
    val section: TicketQueueSection = TicketQueueSection.PACKAGE,
    val blockerSummary: String? = null,
)

@Serializable
data class ActiveWorkerSnapshot(
    val slotId: String,
    val projectKey: String,
    val ticketId: String,
    val ticketTitle: String,
    val provider: String,
    val model: String,
    val phase: String,
    val startedAtEpochMs: Long,
    val lastHeartbeatEpochMs: Long,
    val isStalled: Boolean = false,
    val lastStepLine: String = "",
)

@Serializable
data class ProviderLimitHold(
    val provider: String,
    val pool: String,
    val status: ProviderPoolStatus,
    val reason: String? = null,
    val resetAtEpochMs: Long? = null,
)

@Serializable
data class NightlyHealthDot(
    val projectKey: String,
    val status: NightlyHealthStatus,
    val lastRunAtEpochMs: Long? = null,
    val failureCount: Int = 0,
)

@Serializable
data class InboxApprovalCounts(
    val pendingInbox: Int = 0,
    val pendingApprovals: Int = 0,
    val pendingQuestions: Int = 0,
    val pendingOwnerActions: Int = 0,
    val pendingDeviceTests: Int = 0,
) {
    val totalPending: Int
        get() = pendingInbox + pendingApprovals + pendingQuestions + pendingOwnerActions + pendingDeviceTests
}
