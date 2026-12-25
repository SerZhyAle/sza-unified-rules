package com.sza.pqcontrol

import com.sza.pqcontrol.data.cache.AtomicFilePortfolioSnapshotCache
import com.sza.pqcontrol.data.cache.SnapshotCacheReadResult
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.ActiveWorkerSnapshot
import com.sza.pqcontrol.domain.model.InboxApprovalCounts
import com.sza.pqcontrol.domain.model.NightlyHealthDot
import com.sza.pqcontrol.domain.model.NightlyHealthStatus
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.PrivateQueueTicket
import com.sza.pqcontrol.domain.model.ProjectPrivateQueue
import com.sza.pqcontrol.domain.model.ProjectSummary
import com.sza.pqcontrol.domain.model.ProviderLimitHold
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
import com.sza.pqcontrol.domain.model.ReleasePackageGroup
import com.sza.pqcontrol.domain.model.TicketQueueSection
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class PortfolioSnapshotCacheTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun sampleSnapshot(): PortfolioSnapshot = PortfolioSnapshot(
        schemaVersion = 1,
        snapshotSeq = 42L,
        lastSyncedAtEpochMs = 1_798_000_000_000L,
        runState = PortfolioRunState.ACTIVE,
        activeWorkerCount = 1,
        projects = listOf(
            ProjectSummary(
                key = "sample-app",
                name = "SampleApp",
                currentRelease = 12,
                runnableCount = 3,
                stalledCount = 1,
                unbuiltCount = 4,
                blockedCount = 2,
                nightlyStatus = NightlyHealthStatus.GREEN,
            ),
        ),
        privateQueues = mapOf(
            "sample-app" to ProjectPrivateQueue(
                projectKey = "sample-app",
                currentRelease = 12,
                packages = listOf(
                    ReleasePackageGroup(
                        packageNumber = 12,
                        label = "Package 12",
                        tickets = listOf(
                            PrivateQueueTicket(
                                id = "SMP-0001",
                                title = "Add cache round-trip test",
                                status = "Approved",
                                complexity = 30,
                                priority = 80,
                                isPinned = true,
                                section = TicketQueueSection.PACKAGE,
                            ),
                        ),
                    ),
                ),
                releaseReady = listOf(
                    PrivateQueueTicket(
                        id = "SMP-0002",
                        title = "Ship offline banner",
                        status = "Implemented",
                        section = TicketQueueSection.RELEASE_READY,
                    ),
                ),
                waiting = listOf(
                    PrivateQueueTicket(
                        id = "SMP-0003",
                        title = "Wire TLS bridge",
                        status = "BlockByOtherTask",
                        section = TicketQueueSection.WAITING,
                        blockerSummary = "SMP-0001",
                    ),
                ),
            ),
        ),
        workers = listOf(
            ActiveWorkerSnapshot(
                slotId = "r1",
                projectKey = "sample-app",
                ticketId = "SMP-0001",
                ticketTitle = "Add cache round-trip test",
                provider = "gemini",
                model = "pro",
                phase = "Implement",
                startedAtEpochMs = 1_797_999_900_000L,
                lastHeartbeatEpochMs = 1_797_999_995_000L,
                lastStepLine = "Running fast structural checks..",
            ),
        ),
        providerLimits = listOf(
            ProviderLimitHold(
                provider = "gemini",
                pool = "primary",
                status = ProviderPoolStatus.READY,
            ),
        ),
        nightlyHealth = listOf(
            NightlyHealthDot(
                projectKey = "sample-app",
                status = NightlyHealthStatus.GREEN,
                lastRunAtEpochMs = 1_797_990_000_000L,
                failureCount = 0,
            ),
        ),
        inboxSummary = InboxApprovalCounts(
            pendingInbox = 2,
            pendingApprovals = 1,
            pendingQuestions = 3,
            pendingOwnerActions = 1,
            pendingDeviceTests = 4,
        ),
    )

    @Test
    fun roundTripPersistsAndReloadsSnapshot() = runTest {
        val file = File(tempFolder.root, "offline/portfolio_snapshot.json")
        val writer = AtomicFilePortfolioSnapshotCache(file)
        val expected = sampleSnapshot()

        writer.save(expected)
        assertTrue(file.isFile)

        val reader = AtomicFilePortfolioSnapshotCache(file)
        val result = reader.load()
        assertTrue(result is SnapshotCacheReadResult.Hit)
        assertEquals(expected, (result as SnapshotCacheReadResult.Hit).snapshot)
        assertEquals(11, result.snapshot.inboxSummary.totalPending)
    }

    @Test
    fun unknownJsonFieldsAreIgnoredForForwardCompatibility() = runTest {
        val raw = """
            {
              "schemaVersion": 1,
              "snapshotSeq": 9,
              "lastSyncedAtEpochMs": 1798000000000,
              "runState": "PAUSED",
              "activeWorkerCount": 0,
              "futureField": { "nested": true }
            }
        """.trimIndent()
        val decoded = AtomicJsonFileSupport.json.decodeFromString(PortfolioSnapshot.serializer(), raw)
        assertEquals(PortfolioRunState.PAUSED, decoded.runState)
        assertEquals(9L, decoded.snapshotSeq)
    }

    @Test
    fun corruptCacheFileReturnsCorruptResultWithoutThrowing() = runTest {
        val file = File(tempFolder.root, "portfolio_snapshot.json")
        file.writeText("{not-valid-json", Charsets.UTF_8)

        val cache = AtomicFilePortfolioSnapshotCache(file)
        val result = cache.load()
        assertTrue(result is SnapshotCacheReadResult.Corrupt)
    }
}
