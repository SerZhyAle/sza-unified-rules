package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.BridgeDeltaReducer
import com.sza.pqcontrol.data.cache.AtomicFilePortfolioSnapshotCache
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.PrivateQueueTicket
import com.sza.pqcontrol.domain.model.ProjectPrivateQueue
import com.sza.pqcontrol.domain.model.ProjectSummary
import com.sza.pqcontrol.domain.model.ReleasePackageGroup
import com.sza.pqcontrol.domain.model.TicketQueueSection
import com.sza.pqcontrol.domain.projects.BridgeCommandDispatcher
import com.sza.pqcontrol.domain.projects.PrivateQueueGrouper
import com.sza.pqcontrol.domain.projects.RawQueueRow
import com.sza.pqcontrol.domain.projects.SteeringFeedbackTone
import com.sza.pqcontrol.domain.projects.TicketSteeringAction
import com.sza.pqcontrol.domain.projects.TicketSteeringCommandBuilder
import com.sza.pqcontrol.domain.projects.TicketSteeringController
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class PrivateQueueGroupingAndSteeringTest {
    private val appText = XmlAppText("values-ru")

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun groupsPrivateQueueIntoPackagesReleaseReadyAndWaiting() {
        val existing = ProjectPrivateQueue(
            projectKey = "canon",
            currentRelease = 26,
            packages = listOf(
                ReleasePackageGroup(
                    packageNumber = 1,
                    label = "Package 1",
                    tickets = listOf(
                        PrivateQueueTicket(
                            id = "CANONR-1027",
                            title = "Android private queues",
                            status = "Approved",
                            complexity = 35,
                            priority = 20,
                        ),
                    ),
                ),
            ),
            waiting = listOf(
                PrivateQueueTicket(
                    id = "CANONR-1029",
                    title = "Remote build installer",
                    status = "BlockByOtherTask",
                    blockerSummary = "Blocker: CANONR-1027",
                    section = TicketQueueSection.WAITING,
                ),
            ),
        )

        val rows = listOf(
            RawQueueRow(repo = "canon", id = "CANONR-1030", status = "Draft", packageLabel = "--"),
            RawQueueRow(repo = "canon", id = "CANONR-1028", status = "Approved", packageLabel = "Package 2"),
            RawQueueRow(repo = "canon", id = "CANONR-1027", status = "Approved", packageLabel = "1", isPinned = true),
            RawQueueRow(repo = "canon", id = "CANONR-1025", status = "Implemented", packageLabel = "1"),
            RawQueueRow(repo = "canon", id = "CANONR-1024", status = "Verified", packageLabel = "Package 2"),
            RawQueueRow(repo = "canon", id = "CANONR-1029", status = "BlockByOtherTask", packageLabel = "Package 1"),
        )

        val grouped = PrivateQueueGrouper.fromRawRows("canon", rows, existing)
        assertEquals(26, grouped.currentRelease)
        assertEquals(listOf("Package 1", "Package 2", "Unscheduled"), grouped.packages.map { it.label })
        assertEquals(listOf("CANONR-1027"), grouped.packages[0].tickets.map { it.id })
        assertEquals("Android private queues", grouped.packages[0].tickets.single().title)
        assertEquals(35, grouped.packages[0].tickets.single().complexity)
        assertTrue(grouped.packages[0].tickets.single().isPinned)
        assertEquals(listOf("CANONR-1024", "CANONR-1025"), grouped.releaseReady.map { it.id })
        assertEquals(listOf("CANONR-1029"), grouped.waiting.map { it.id })
        assertEquals("Blocker: CANONR-1027", grouped.waiting.single().blockerSummary)

        val merged = BridgeDeltaReducer.applyQueueList(
            current = PortfolioSnapshot(
                lastSyncedAtEpochMs = 1_000L,
                runState = PortfolioRunState.ACTIVE,
                activeWorkerCount = 0,
                projects = listOf(ProjectSummary(key = "canon", name = "Canon", currentRelease = 26)),
            ),
            projectKey = "canon",
            dataJson = """
                {
                  "project": "canon",
                  "count": 3,
                  "rows": [
                    {"repo":"canon","id":"CANONR-1001","status":"Approved","package":"Package 2","isHeld":false,"isPinned":false,"isRunnable":true},
                    {"repo":"canon","id":"CANONR-1002","status":"Implemented","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":false},
                    {"repo":"canon","id":"CANONR-1003","status":"BlockQuestions","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":false}
                  ]
                }
            """.trimIndent(),
            nowEpochMs = 2_000L,
        )
        assertEquals(2_000L, merged.lastSyncedAtEpochMs)
        val mergedQueue = merged.privateQueues.getValue("canon")
        assertEquals(1, mergedQueue.packages.size)
        assertEquals(1, mergedQueue.releaseReady.size)
        assertEquals(1, mergedQueue.waiting.size)
        assertEquals(1, merged.projects.single().runnableCount)
        assertEquals(1, merged.projects.single().blockedCount)
    }

    @Test
    fun dispatchesPinHoldReleaseAndRunNowAndSyncsBackWithDesktop() = runTest {
        val dir = tempFolder.newFolder("steering-ok")
        val cache = AtomicFilePortfolioSnapshotCache(dir.resolve("snapshot.json"))
        cache.save(
            PortfolioSnapshot(
                lastSyncedAtEpochMs = 10_000L,
                runState = PortfolioRunState.ACTIVE,
                activeWorkerCount = 1,
                projects = listOf(ProjectSummary(key = "canon", name = "Canon", currentRelease = 26, runnableCount = 1)),
                privateQueues = mapOf(
                    "canon" to ProjectPrivateQueue(
                        projectKey = "canon",
                        currentRelease = 26,
                        packages = listOf(
                            ReleasePackageGroup(
                                packageNumber = 1,
                                label = "Package 1",
                                tickets = listOf(
                                    PrivateQueueTicket(
                                        id = "CANONR-1027",
                                        title = "Android private queues",
                                        status = "Approved",
                                    ),
                                ),
                            ),
                        ),
                    ),
                ),
            ),
        )

        val calls = ArrayList<Pair<String, Map<String, String>>>()
        var pinnedState = false
        var heldState = false

        val dispatcher = BridgeCommandDispatcher { verb, args ->
            calls.add(verb to args)
            when (verb) {
                "ticket pin" -> {
                    pinnedState = true
                    BridgeCommandOutcome.Done("req-pin", null, "ok")
                }
                "ticket hold" -> {
                    heldState = true
                    BridgeCommandOutcome.Done("req-hold", null, "ok")
                }
                "ticket release" -> {
                    heldState = false
                    BridgeCommandOutcome.Done("req-rel", null, "ok")
                }
                "session launch" -> BridgeCommandOutcome.Done("req-run", null, "ok")
                "queue list" -> BridgeCommandOutcome.Done(
                    "req-q",
                    """
                        {
                          "project": "canon",
                          "count": 1,
                          "rows": [
                            {"repo":"canon","id":"CANONR-1027","status":"Approved","package":"Package 1","isHeld":$heldState,"isPinned":$pinnedState,"isRunnable":${!heldState}}
                          ]
                        }
                    """.trimIndent(),
                    "ok",
                )
                else -> BridgeCommandOutcome.BridgeError("unknown-verb", 10, "unexpected: $verb")
            }
        }

        val controller = TicketSteeringController(dispatcher, cache, appText, clockMs = { 20_000L })

        val pinFb = controller.execute("canon", "CANONR-1027", TicketSteeringAction.PIN, isOnline = true)
        assertEquals(SteeringFeedbackTone.SUCCESS, pinFb.tone)
        assertTrue(cache.state.value.snapshot!!.privateQueues.getValue("canon").packages.single().tickets.single().isPinned)

        val holdFb = controller.execute("canon", "CANONR-1027", TicketSteeringAction.HOLD, isOnline = true)
        assertEquals(SteeringFeedbackTone.SUCCESS, holdFb.tone)
        assertTrue(cache.state.value.snapshot!!.privateQueues.getValue("canon").packages.single().tickets.single().isHeld)

        val relFb = controller.execute("canon", "CANONR-1027", TicketSteeringAction.RELEASE, isOnline = true)
        assertEquals(SteeringFeedbackTone.SUCCESS, relFb.tone)
        assertFalse(cache.state.value.snapshot!!.privateQueues.getValue("canon").packages.single().tickets.single().isHeld)

        val runFb = controller.execute("canon", "CANONR-1027", TicketSteeringAction.RUN_NOW, isOnline = true)
        assertEquals(SteeringFeedbackTone.SUCCESS, runFb.tone)

        assertEquals(
            listOf(
                "ticket pin",
                "queue list",
                "ticket hold",
                "queue list",
                "ticket release",
                "queue list",
                "session launch",
                "queue list",
            ),
            calls.map { it.first },
        )
        assertEquals(mapOf("project" to "canon", "id" to "CANONR-1027"), calls[0].second)
        assertEquals(mapOf("target" to "canon:CANONR-1027"), calls[2].second)
        assertEquals(mapOf("target" to "canon:CANONR-1027"), calls[4].second)
        assertEquals(
            mapOf("project" to "canon", "ticket" to "CANONR-1027", "runtime" to "robot", "preset" to "run-now"),
            calls[6].second,
        )

        val cmd = TicketSteeringCommandBuilder.build("canon", "CANONR-1027", TicketSteeringAction.HOLD)
        assertEquals("canon:CANONR-1027", cmd.targetLabel)
    }

    @Test
    fun surfacesGrantDeniedAuthRejectedBridgeErrorAndOfflineReadOnlyCleanly() = runTest {
        val dir = tempFolder.newFolder("steering-err")
        val cache = AtomicFilePortfolioSnapshotCache(dir.resolve("snapshot.json"))
        cache.save(
            PortfolioSnapshot(
                lastSyncedAtEpochMs = 10_000L,
                runState = PortfolioRunState.ACTIVE,
                activeWorkerCount = 0,
                privateQueues = mapOf(
                    "canon" to ProjectPrivateQueue(
                        projectKey = "canon",
                        packages = listOf(
                            ReleasePackageGroup(
                                packageNumber = 1,
                                label = "Package 1",
                                tickets = listOf(
                                    PrivateQueueTicket(
                                        id = "CANONR-1027",
                                        title = "Android private queues",
                                        status = "Approved",
                                    ),
                                ),
                            ),
                        ),
                    ),
                ),
            ),
        )

        var dispatchCount = 0
        var nextOutcome: BridgeCommandOutcome = BridgeCommandOutcome.MissingGrant("ticket pin", "no-grant", 403)
        val controller = TicketSteeringController(
            appText = appText,
            dispatcher = BridgeCommandDispatcher { _, _ ->
                dispatchCount++
                nextOutcome
            },
            snapshotCache = cache,
        )

        val offlineFb = controller.execute("canon", "CANONR-1027", TicketSteeringAction.PIN, isOnline = false)
        assertTrue(offlineFb.isOffline)
        assertEquals(SteeringFeedbackTone.WARNING, offlineFb.tone)
        assertEquals(0, dispatchCount)

        val grantFb = controller.execute("canon", "CANONR-1027", TicketSteeringAction.PIN, isOnline = true)
        assertTrue(grantFb.isGrantDenied)
        assertEquals(SteeringFeedbackTone.ERROR, grantFb.tone)
        assertTrue(grantFb.message.contains("External Control"))
        assertEquals(1, dispatchCount)
        assertFalse(cache.state.value.snapshot!!.privateQueues.getValue("canon").packages.single().tickets.single().isPinned)

        nextOutcome = BridgeCommandOutcome.AuthRejected(AuthRejectionKind.REVOKED_DEVICE, "Device revoked.", 401)
        val authFb = controller.execute("canon", "CANONR-1027", TicketSteeringAction.HOLD, isOnline = true)
        assertTrue(authFb.isAuthRejected)
        assertEquals(SteeringFeedbackTone.ERROR, authFb.tone)
        assertEquals(2, dispatchCount)

        nextOutcome = BridgeCommandOutcome.Offline(OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "Bridge unreachable.")
        val netOfflineFb = controller.execute("canon", "CANONR-1027", TicketSteeringAction.RELEASE, isOnline = true)
        assertTrue(netOfflineFb.isOffline)
        assertEquals(SteeringFeedbackTone.WARNING, netOfflineFb.tone)

        nextOutcome = BridgeCommandOutcome.BridgeError("busy", 11, "queue busy")
        val errFb = controller.execute("canon", "CANONR-1027", TicketSteeringAction.RUN_NOW, isOnline = true)
        assertFalse(errFb.isGrantDenied)
        assertFalse(errFb.isAuthRejected)
        assertEquals(SteeringFeedbackTone.ERROR, errFb.tone)
        assertTrue(errFb.message.contains("queue busy"))
    }

    @Test
    fun applyQueueListMergesHeldRowsPackageMoveAndCurrentRelease() {
        val base = PortfolioSnapshot(
            lastSyncedAtEpochMs = 1_000L,
            runState = PortfolioRunState.ACTIVE,
            activeWorkerCount = 0,
            projects = listOf(ProjectSummary(key = "sandbox", name = "sandbox", runnableCount = 1)),
        )
        val initialJson = """
            {
              "project": "sandbox",
              "currentRelease": 3,
              "count": 3,
              "rows": [
                {"repo":"sandbox","id":"SBX-0001","title":"First item","status":"Approved","package":"Package 1","isHeld":true,"isPinned":true,"isRunnable":false},
                {"repo":"sandbox","id":"SBX-0002","title":"Second item","status":"Draft","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":true},
                {"repo":"sandbox","id":"SBX-0003","title":"Waiting item","status":"BlockByOtherTask","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":false,"blockerSummary":"Blocker: SBX-0001"}
              ]
            }
        """.trimIndent()
        val snap1 = BridgeDeltaReducer.applyQueueList(base, "sandbox", initialJson, 2_000L)
        val q1 = snap1.privateQueues.getValue("sandbox")
        assertEquals(3, q1.currentRelease)
        assertEquals(listOf("Package 1"), q1.packages.map { it.label })
        assertTrue(q1.packages.single().tickets.first { it.id == "SBX-0001" }.isHeld)
        assertTrue(q1.packages.single().tickets.first { it.id == "SBX-0001" }.isPinned)
        assertEquals("Blocker: SBX-0001", q1.waiting.single().blockerSummary)
        assertEquals(1, snap1.projects.single().runnableCount)
        assertEquals(1, snap1.projects.single().blockedCount)

        // Move SBX-0002 from Package 1 to Package 2 and release SBX-0001.
        val movedJson = """
            {
              "project": "sandbox",
              "currentRelease": 3,
              "count": 3,
              "rows": [
                {"repo":"sandbox","id":"SBX-0001","title":"First item","status":"Approved","package":"Package 1","isHeld":false,"isPinned":true,"isRunnable":true},
                {"repo":"sandbox","id":"SBX-0002","title":"Second item","status":"Draft","package":"Package 2","isHeld":false,"isPinned":false,"isRunnable":true},
                {"repo":"sandbox","id":"SBX-0003","title":"Waiting item","status":"BlockByOtherTask","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":false,"blockerSummary":"Blocker: SBX-0001"}
              ]
            }
        """.trimIndent()
        val snap2 = BridgeDeltaReducer.applyQueueList(snap1, "sandbox", movedJson, 3_000L)
        val q2 = snap2.privateQueues.getValue("sandbox")
        assertEquals(listOf("Package 1", "Package 2"), q2.packages.map { it.label })
        assertFalse(q2.packages[0].tickets.single().isHeld)
        assertEquals(listOf("SBX-0002"), q2.packages[1].tickets.map { it.id })
        assertEquals(2, snap2.projects.single().runnableCount)
    }
}
