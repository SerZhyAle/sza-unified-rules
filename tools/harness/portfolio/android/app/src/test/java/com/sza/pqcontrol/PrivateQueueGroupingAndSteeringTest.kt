package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.BridgeDeltaReducer
import com.sza.pqcontrol.data.cache.AtomicFilePortfolioSnapshotCache
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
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
import org.junit.Assert.assertNull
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

    @Test
    fun applyQueueListPagesAndDeduplicatesByIdWithAuthoritativeCounts() {
        val base = PortfolioSnapshot(
            lastSyncedAtEpochMs = 1_000L,
            runState = PortfolioRunState.ACTIVE,
            activeWorkerCount = 0,
            projects = listOf(ProjectSummary(key = "canon", name = "Canon", runnableCount = 0, blockedCount = 0)),
        )
        val page0Json = """
            {
              "project": "canon",
              "count": 4,
              "totalCount": 4,
              "filteredCount": 4,
              "runnableCount": 2,
              "waitingCount": 1,
              "blockedCount": 1,
              "releaseReadyCount": 1,
              "packageCount": 2,
              "pagingSupported": true,
              "offset": 0,
              "limit": 2,
              "nextOffset": 2,
              "hasMore": true,
              "truncated": true,
              "rows": [
                {"repo":"canon","id":"CANONR-2001","title":"First item","status":"Approved","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":true},
                {"repo":"canon","id":"CANONR-2002","title":"Second item","status":"BlockByOtherTask","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":false}
              ]
            }
        """.trimIndent()
        val snap1 = BridgeDeltaReducer.applyQueueList(base, "canon", page0Json, 2_000L, append = false)
        val q1 = snap1.privateQueues.getValue("canon")
        assertEquals(4, q1.totalCount)
        assertEquals(4, q1.filteredCount)
        assertEquals(2, q1.loadedRowCount)
        assertTrue(q1.pagingSupported)
        assertTrue(q1.hasMore)
        assertTrue(q1.truncated)
        assertEquals(2, q1.nextOffset)
        assertEquals(2, q1.serverPackageCount)
        assertEquals(1, q1.serverReleaseReadyCount)
        assertEquals(1, q1.serverWaitingCount)
        assertEquals(2, q1.serverRunnableCount)
        assertEquals(2, snap1.projects.single().runnableCount)
        assertEquals(1, snap1.projects.single().blockedCount)

        // Append page 1 with a case-insensitive duplicate (CANONR-2001) plus two new rows.
        val page1Json = """
            {
              "project": "canon",
              "count": 4,
              "totalCount": 4,
              "filteredCount": 4,
              "runnableCount": 2,
              "waitingCount": 1,
              "blockedCount": 1,
              "releaseReadyCount": 1,
              "packageCount": 2,
              "pagingSupported": true,
              "offset": 2,
              "limit": 2,
              "hasMore": false,
              "truncated": false,
              "rows": [
                {"repo":"canon","id":"canonr-2001","title":"First item updated","status":"Approved","package":"Package 1","isHeld":false,"isPinned":true,"isRunnable":true},
                {"repo":"canon","id":"CANONR-2003","title":"Third item","status":"Draft","package":"Package 2","isHeld":false,"isPinned":false,"isRunnable":true},
                {"repo":"canon","id":"CANONR-2004","title":"Fourth item","status":"Implemented","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":false}
              ]
            }
        """.trimIndent()
        val snap2 = BridgeDeltaReducer.applyQueueList(snap1, "canon", page1Json, 3_000L, append = true)
        val q2 = snap2.privateQueues.getValue("canon")
        assertEquals(4, q2.loadedRowCount)
        assertEquals(2, q2.packages.sumOf { it.tickets.size })
        assertEquals(1, q2.releaseReady.size)
        assertEquals(1, q2.waiting.size)
        assertFalse(q2.hasMore)
        assertFalse(q2.truncated)
        assertNull(q2.nextOffset)
        val updatedFirst = q2.packages.flatMap { it.tickets }.first { it.id.equals("CANONR-2001", ignoreCase = true) }
        assertTrue(updatedFirst.isPinned)
        assertEquals("First item updated", updatedFirst.title)
        assertEquals(2, snap2.projects.single().runnableCount)
        assertEquals(1, snap2.projects.single().blockedCount)

        // Normalization and local steering mutation preserve paging/server metadata.
        val steered = PrivateQueueGrouper.applyLocalSteeringMutation(q1, "CANONR-2001", TicketSteeringAction.HOLD)
        assertEquals(4, steered.totalCount)
        assertEquals(2, steered.loadedRowCount)
        assertTrue(steered.pagingSupported)
        assertTrue(steered.hasMore)
        assertEquals(2, steered.nextOffset)
        assertEquals(2, steered.serverRunnableCount)
    }

    @Test
    fun applyQueueListOlderPanelTruncatedFallbackPreservesDashboardCounts() {
        val base = PortfolioSnapshot(
            lastSyncedAtEpochMs = 1_000L,
            runState = PortfolioRunState.ACTIVE,
            activeWorkerCount = 0,
            projects = listOf(ProjectSummary(key = "filedo", name = "FileDO", runnableCount = 500, blockedCount = 150)),
        )
        val explicitTruncatedJson = """
            {
              "project": "filedo",
              "count": 718,
              "truncated": true,
              "rows": [
                {"repo":"filedo","id":"FD-0001","status":"Approved","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":true},
                {"repo":"filedo","id":"FD-0002","status":"Implemented","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":false}
              ]
            }
        """.trimIndent()
        val snap1 = BridgeDeltaReducer.applyQueueList(base, "filedo", explicitTruncatedJson, 2_000L)
        val q1 = snap1.privateQueues.getValue("filedo")
        assertTrue(q1.truncated)
        assertFalse(q1.pagingSupported)
        assertFalse(q1.hasMore)
        assertNull(q1.nextOffset)
        assertEquals(718, q1.totalCount)
        assertEquals(2, q1.loadedRowCount)
        assertNull(q1.serverRunnableCount)
        assertEquals(500, snap1.projects.single().runnableCount)
        assertEquals(150, snap1.projects.single().blockedCount)

        // Older panel omitting truncated flag where count > rows.size.
        val implicitTruncatedJson = """
            {
              "project": "filedo",
              "count": 718,
              "rows": [
                {"repo":"filedo","id":"FD-0001","status":"Approved","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":true}
              ]
            }
        """.trimIndent()
        val snap2 = BridgeDeltaReducer.applyQueueList(base, "filedo", implicitTruncatedJson, 3_000L)
        val q2 = snap2.privateQueues.getValue("filedo")
        assertTrue(q2.truncated)
        assertFalse(q2.pagingSupported)
        assertFalse(q2.hasMore)
        assertEquals(500, snap2.projects.single().runnableCount)
        assertEquals(150, snap2.projects.single().blockedCount)

        // Filtered response without authoritative server counts preserves existing dashboard totals.
        val filteredNoCountsJson = """
            {
              "project": "filedo",
              "count": 718,
              "pagingSupported": true,
              "filteredCount": 1,
              "offset": 0,
              "limit": 200,
              "hasMore": false,
              "truncated": false,
              "rows": [
                {"repo":"filedo","id":"FD-0002","status":"BlockQuestions","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":false}
              ]
            }
        """.trimIndent()
        val snap3 = BridgeDeltaReducer.applyQueueList(
            base,
            "filedo",
            filteredNoCountsJson,
            4_000L,
            sectionFilter = "waiting",
            query = "FD-0002",
        )
        assertEquals(500, snap3.projects.single().runnableCount)
        assertEquals(150, snap3.projects.single().blockedCount)
        assertEquals("waiting", snap3.privateQueues.getValue("filedo").activeSectionFilter)
        assertEquals("FD-0002", snap3.privateQueues.getValue("filedo").activeQuery)
    }

    @Test
    fun projectPrivateQueueCachedJsonWithoutPagingFieldsUsesDefaults() {
        val legacyJson = """
            {
              "projectKey": "canon",
              "currentRelease": 26,
              "packages": [],
              "releaseReady": [],
              "waiting": []
            }
        """.trimIndent()
        val decoded = AtomicJsonFileSupport.json.decodeFromString(ProjectPrivateQueue.serializer(), legacyJson)
        assertNull(decoded.totalCount)
        assertNull(decoded.filteredCount)
        assertEquals(0, decoded.loadedRowCount)
        assertFalse(decoded.truncated)
        assertFalse(decoded.hasMore)
        assertNull(decoded.nextOffset)
        assertFalse(decoded.pagingSupported)
        assertNull(decoded.serverPackageCount)
        assertNull(decoded.serverReleaseReadyCount)
        assertNull(decoded.serverWaitingCount)
        assertNull(decoded.serverRunnableCount)
        assertEquals("all", decoded.activeSectionFilter)
        assertEquals("", decoded.activeQuery)
    }

    @Test
    fun controllerPagesLoadsAllFiltersAndFallsBackOnOlderPanels() = runTest {
        val dir = tempFolder.newFolder("paging-ctrl")
        val cache = AtomicFilePortfolioSnapshotCache(dir.resolve("snapshot.json"))
        cache.save(
            PortfolioSnapshot(
                lastSyncedAtEpochMs = 1_000L,
                runState = PortfolioRunState.ACTIVE,
                activeWorkerCount = 0,
                projects = listOf(ProjectSummary(key = "canon", name = "Canon", runnableCount = 50, blockedCount = 10)),
            ),
        )

        val calls = ArrayList<Map<String, String>>()
        var mode = "paged"
        var online = true
        var failAtOffset4 = false
        var stalledCursor = false

        val dispatcher = BridgeCommandDispatcher { verb, args ->
            assertEquals("queue list", verb)
            calls.add(args)
            when (mode) {
                "older" -> BridgeCommandOutcome.Done(
                    "req-old",
                    """
                        {
                          "project": "canon",
                          "count": 500,
                          "truncated": true,
                          "rows": [
                            {"repo":"canon","id":"CANONR-3001","status":"Approved","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":true}
                          ]
                        }
                    """.trimIndent(),
                    "ok",
                )
                else -> {
                    val offset = args["offset"]?.toInt() ?: 0
                    val section = args["section"] ?: "all"
                    val query = args["query"].orEmpty()
                    if (failAtOffset4 && offset >= 4) {
                        return@BridgeCommandDispatcher BridgeCommandOutcome.Offline(
                            OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                            "lost link",
                        )
                    }
                    if (stalledCursor) {
                        return@BridgeCommandDispatcher BridgeCommandOutcome.Done(
                            "req-stall",
                            """
                                {
                                  "project": "canon",
                                  "count": 5,
                                  "totalCount": 5,
                                  "filteredCount": 5,
                                  "runnableCount": 3,
                                  "waitingCount": 1,
                                  "blockedCount": 1,
                                  "releaseReadyCount": 1,
                                  "packageCount": 3,
                                  "pagingSupported": true,
                                  "offset": $offset,
                                  "limit": 2,
                                  "nextOffset": $offset,
                                  "hasMore": true,
                                  "truncated": true,
                                  "rows": [
                                    {"repo":"canon","id":"CANONR-3001","status":"Approved","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":true}
                                  ]
                                }
                            """.trimIndent(),
                            "ok",
                        )
                    }
                    if (section == "waiting" || query == "3004") {
                        return@BridgeCommandDispatcher BridgeCommandOutcome.Done(
                            "req-filter",
                            """
                                {
                                  "project": "canon",
                                  "count": 5,
                                  "totalCount": 5,
                                  "filteredCount": 1,
                                  "runnableCount": 3,
                                  "waitingCount": 1,
                                  "blockedCount": 1,
                                  "releaseReadyCount": 1,
                                  "packageCount": 3,
                                  "pagingSupported": true,
                                  "offset": 0,
                                  "limit": 200,
                                  "hasMore": false,
                                  "truncated": false,
                                  "rows": [
                                    {"repo":"canon","id":"CANONR-3004","status":"BlockQuestions","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":false}
                                  ]
                                }
                            """.trimIndent(),
                            "ok",
                        )
                    }
                    when (offset) {
                        0 -> BridgeCommandOutcome.Done(
                            "req-0",
                            """
                                {
                                  "project": "canon",
                                  "count": 5,
                                  "totalCount": 5,
                                  "filteredCount": 5,
                                  "runnableCount": 3,
                                  "waitingCount": 1,
                                  "blockedCount": 1,
                                  "releaseReadyCount": 1,
                                  "packageCount": 3,
                                  "pagingSupported": true,
                                  "offset": 0,
                                  "limit": 2,
                                  "nextOffset": 2,
                                  "hasMore": true,
                                  "truncated": true,
                                  "rows": [
                                    {"repo":"canon","id":"CANONR-3001","status":"Approved","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":true},
                                    {"repo":"canon","id":"CANONR-3002","status":"Approved","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":true}
                                  ]
                                }
                            """.trimIndent(),
                            "ok",
                        )
                        2 -> BridgeCommandOutcome.Done(
                            "req-2",
                            """
                                {
                                  "project": "canon",
                                  "count": 5,
                                  "totalCount": 5,
                                  "filteredCount": 5,
                                  "runnableCount": 3,
                                  "waitingCount": 1,
                                  "blockedCount": 1,
                                  "releaseReadyCount": 1,
                                  "packageCount": 3,
                                  "pagingSupported": true,
                                  "offset": 2,
                                  "limit": 2,
                                  "nextOffset": 4,
                                  "hasMore": true,
                                  "truncated": true,
                                  "rows": [
                                    {"repo":"canon","id":"CANONR-3002","status":"Approved","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":true},
                                    {"repo":"canon","id":"CANONR-3003","status":"Draft","package":"Package 2","isHeld":false,"isPinned":false,"isRunnable":true},
                                    {"repo":"canon","id":"CANONR-3004","status":"BlockQuestions","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":false}
                                  ]
                                }
                            """.trimIndent(),
                            "ok",
                        )
                        else -> BridgeCommandOutcome.Done(
                            "req-4",
                            """
                                {
                                  "project": "canon",
                                  "count": 5,
                                  "totalCount": 5,
                                  "filteredCount": 5,
                                  "runnableCount": 3,
                                  "waitingCount": 1,
                                  "blockedCount": 1,
                                  "releaseReadyCount": 1,
                                  "packageCount": 3,
                                  "pagingSupported": true,
                                  "offset": 4,
                                  "limit": 2,
                                  "hasMore": false,
                                  "truncated": false,
                                  "rows": [
                                    {"repo":"canon","id":"CANONR-3005","status":"Implemented","package":"Package 1","isHeld":false,"isPinned":false,"isRunnable":false}
                                  ]
                                }
                            """.trimIndent(),
                            "ok",
                        )
                    }
                }
            }
        }

        val controller = TicketSteeringController(dispatcher, cache, appText, clockMs = { 5_000L })

        // Default refresh sends offset=0 and limit=200 without section/query.
        assertTrue(controller.refreshProjectQueue("canon"))
        assertEquals(mapOf("project" to "canon", "offset" to "0", "limit" to "200"), calls.last())

        // loadAllRemainingProjectQueue traverses remaining pages and deduplicates CANONR-3002.
        assertTrue(controller.loadAllRemainingProjectQueue("canon", limit = 2, isOnlineProvider = { online }))
        val fullQueue = cache.state.value.snapshot!!.privateQueues.getValue("canon")
        assertEquals(5, fullQueue.loadedRowCount)
        assertFalse(fullQueue.hasMore)
        assertEquals(3, fullQueue.packages.sumOf { it.tickets.size })
        assertEquals(1, fullQueue.waiting.size)
        assertEquals(1, fullQueue.releaseReady.size)

        // Going offline stops load-all before issuing further page requests.
        assertTrue(controller.refreshProjectQueue("canon"))
        val callsBeforeOffline = calls.size
        online = false
        assertFalse(controller.loadAllRemainingProjectQueue("canon", limit = 2, isOnlineProvider = { online }))
        assertEquals(callsBeforeOffline, calls.size)
        online = true

        // Failure mid-loop stops cleanly and preserves already-loaded rows.
        failAtOffset4 = true
        assertTrue(controller.refreshProjectQueue("canon"))
        assertFalse(controller.loadAllRemainingProjectQueue("canon", limit = 2, isOnlineProvider = { online }))
        assertEquals(4, cache.state.value.snapshot!!.privateQueues.getValue("canon").loadedRowCount)
        failAtOffset4 = false

        // Stalled paging cursor stops cleanly without infinite loop.
        assertTrue(controller.refreshProjectQueue("canon"))
        stalledCursor = true
        assertFalse(controller.loadAllRemainingProjectQueue("canon", limit = 2, isOnlineProvider = { online }))
        stalledCursor = false

        // Server-backed filter preserves full-queue authoritative counts and active filter on refresh.
        assertTrue(controller.updateQueueFilter("canon", "waiting", "3004", isOnline = true))
        assertEquals(
            mapOf("project" to "canon", "offset" to "0", "limit" to "200", "section" to "waiting", "query" to "3004"),
            calls.last(),
        )
        val filteredQueue = cache.state.value.snapshot!!.privateQueues.getValue("canon")
        assertEquals(5, filteredQueue.totalCount)
        assertEquals(1, filteredQueue.filteredCount)
        assertEquals(1, filteredQueue.loadedRowCount)
        assertEquals(3, filteredQueue.serverRunnableCount)
        assertEquals("waiting", filteredQueue.activeSectionFilter)
        assertEquals("3004", filteredQueue.activeQuery)
        assertTrue(controller.refreshProjectQueue("canon"))
        assertEquals(
            mapOf("project" to "canon", "offset" to "0", "limit" to "200", "section" to "waiting", "query" to "3004"),
            calls.last(),
        )

        // Older panel fallback: no broken load-more or server filter dispatches, dashboard counts preserved.
        mode = "older"
        cache.save(
            PortfolioSnapshot(
                lastSyncedAtEpochMs = 6_000L,
                runState = PortfolioRunState.ACTIVE,
                activeWorkerCount = 0,
                projects = listOf(ProjectSummary(key = "canon", name = "Canon", runnableCount = 50, blockedCount = 10)),
            ),
        )
        assertTrue(controller.refreshProjectQueue("canon"))
        val callsAfterOlderRefresh = calls.size
        assertFalse(controller.loadMoreProjectQueue("canon"))
        assertFalse(controller.updateQueueFilter("canon", "packages", "3001", isOnline = true))
        assertEquals(callsAfterOlderRefresh, calls.size)
        val olderQueue = cache.state.value.snapshot!!.privateQueues.getValue("canon")
        assertTrue(olderQueue.truncated)
        assertFalse(olderQueue.pagingSupported)
        assertFalse(olderQueue.hasMore)
        assertEquals("packages", olderQueue.activeSectionFilter)
        assertEquals("3001", olderQueue.activeQuery)
        assertEquals(50, cache.state.value.snapshot!!.projects.single().runnableCount)
        assertEquals(10, cache.state.value.snapshot!!.projects.single().blockedCount)
    }
}
