package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.Base64Codec
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.reader.AtomicFileTriageAndReaderCacheStore
import com.sza.pqcontrol.reader.MobileReportKind
import com.sza.pqcontrol.triage.ApprovalDecisionKind
import com.sza.pqcontrol.triage.AtomicFileOfflineDeviceTestQueueStore
import com.sza.pqcontrol.triage.DeviceTestDecisionKind
import com.sza.pqcontrol.triage.DeviceTestQueueState
import com.sza.pqcontrol.triage.OwnerActionDecisionKind
import com.sza.pqcontrol.triage.TriageBridgeRepository
import com.sza.pqcontrol.triage.TriageCommandTransport
import com.sza.pqcontrol.triage.TriageDecisionResult
import com.sza.pqcontrol.triage.TriageFetchResult
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

private class FakeTriageTransport : TriageCommandTransport {
    private val _connectionState = MutableStateFlow<ConnectionState>(
        ConnectionState.Connected(EndpointKind.LAN, "192.168.1.10", 8443, 1_000L),
    )
    override val connectionState: StateFlow<ConnectionState> = _connectionState.asStateFlow()

    override val isOnline: Boolean
        get() = _connectionState.value is ConnectionState.Connected

    val recordedCalls = mutableListOf<Pair<String, Map<String, String>>>()
    var handler: (String, Map<String, String>) -> BridgeCommandOutcome = { verb, _ ->
        BridgeCommandOutcome.BridgeError("failed", 1, "Unhandled verb: $verb")
    }

    fun setOnline(online: Boolean) {
        _connectionState.value = if (online) {
            ConnectionState.Connected(EndpointKind.LAN, "192.168.1.10", 8443, 2_000L)
        } else {
            ConnectionState.Offline(1_000L, OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        }
    }

    override suspend fun sendCommand(verb: String, args: Map<String, String>): BridgeCommandOutcome {
        recordedCalls.add(verb to args)
        if (!isOnline) {
            return BridgeCommandOutcome.Offline(OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        }
        return handler(verb, args)
    }
}

class TriageBridgeRepositoryTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun createRepo(transport: FakeTriageTransport): Triple<TriageBridgeRepository, AtomicFileTriageAndReaderCacheStore, AtomicFileOfflineDeviceTestQueueStore> {
        val dir = tempFolder.newFolder("repo")
        val cache = AtomicFileTriageAndReaderCacheStore(File(dir, "cache.json"))
        val queue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(dir, "dt_queue.json"))
        val repo = TriageBridgeRepository(XmlAppText("values-ru"), transport, cache, queue, clockMs = { 10_000L })
        return Triple(repo, cache, queue)
    }

    private fun samplePng(): ByteArray = byteArrayOf(
        0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x11, 0x22, 0x33, 0x44,
    )

    @Test
    fun fetchesTriageDeckReaderMultiChunkAttachmentAndAllThreeReportsOnlineAndFallsBackOffline() = runTest {
        val transport = FakeTriageTransport()
        val (repo, _, _) = createRepo(transport)

        val fullAttachment = ByteArray(100) { (it % 127).toByte() }
        val expectedSha = AtomicJsonFileSupport.sha256Hex(fullAttachment)

        transport.handler = { verb, args ->
            when (verb) {
                "triage list" -> BridgeCommandOutcome.Done(
                    "req-1",
                    """{"capturedAtUtc":"2026-12-25T17:00:00Z","approvals":[{"repo":"canon","id":"CANONR-1060","ticketRef":"canon:CANONR-1060","freesCount":3}]}""",
                    "ok",
                )

                "ticket reader" -> BridgeCommandOutcome.Done(
                    "req-2",
                    """{"project":"canon","id":"CANONR-1060","title":"Triage models","status":"Approved","content":"# Hello","attachments":[],"timeline":{"totalPasses":1,"entries":[]}}""",
                    "ok",
                )

                "ticket attachment" -> {
                    val offset = args["offset"]?.toInt() ?: 0
                    val end = minOf(offset + 40, fullAttachment.size)
                    val slice = fullAttachment.copyOfRange(offset, end)
                    val hasMore = end < fullAttachment.size
                    BridgeCommandOutcome.Done(
                        "req-3",
                        """{"project":"canon","id":"CANONR-1060","name":"pic.png","mimeType":"image/png","kind":"image","totalBytes":${fullAttachment.size},"offset":$offset,"length":${slice.size},"hasMore":$hasMore,"truncated":$hasMore,"sha256":"$expectedSha","dataBase64":"${Base64Codec.encode(slice)}"}""",
                        "ok",
                    )
                }

                "report show" -> when (args["name"]) {
                    "daily-watch" -> BridgeCommandOutcome.Done("r1", """{"name":"daily-watch","counts":{"totalAlerts":1}}""", "ok")
                    "nightly" -> BridgeCommandOutcome.Done("r2", """{"name":"nightly","fileExists":true,"counts":{"total":2,"red":1}}""", "ok")
                    "releases" -> BridgeCommandOutcome.Done("r3", """{"name":"releases","ok":true,"repoCount":2}""", "ok")
                    else -> BridgeCommandOutcome.BridgeError("bad-argument", 2, "invalid-report-name")
                }

                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected")
            }
        }

        assertTrue(repo.fetchTriageDeck() is TriageFetchResult.Live)
        assertTrue(repo.fetchTicketReader("canon", "CANONR-1060") is TriageFetchResult.Live)
        val attachmentResult = repo.fetchTicketAttachment("canon", "CANONR-1060", "pic.png")
        assertTrue(attachmentResult is TriageFetchResult.Live)
        val binary = (attachmentResult as TriageFetchResult.Live).data
        assertTrue(binary.bytes.contentEquals(fullAttachment))
        assertEquals(expectedSha, binary.sha256)

        assertTrue(repo.fetchReport(MobileReportKind.DAILY_WATCH) is TriageFetchResult.Live)
        assertTrue(repo.fetchReport(MobileReportKind.NIGHTLY) is TriageFetchResult.Live)
        assertTrue(repo.fetchReport(MobileReportKind.RELEASES) is TriageFetchResult.Live)

        transport.setOnline(false)
        assertTrue(repo.fetchTriageDeck() is TriageFetchResult.CachedOffline)
        assertTrue(repo.fetchTicketReader("canon", "CANONR-1060") is TriageFetchResult.CachedOffline)
        assertTrue(repo.fetchReport(MobileReportKind.NIGHTLY) is TriageFetchResult.CachedOffline)
    }

    @Test
    fun dispatchesOnlineDecisionsEnforcesOfflineRefusalsAndHandlesStaleConflicts() = runTest {
        val transport = FakeTriageTransport()
        val (repo, _, _) = createRepo(transport)

        transport.handler = { verb, _ ->
            when (verb) {
                "approval decide" -> BridgeCommandOutcome.BridgeError("refused", 1, "stale-approval")
                "quiz answer" -> BridgeCommandOutcome.Done(
                    "q1",
                    """{"shareKey":"k1","affectedTickets":["a:1","b:2"],"allSucceeded":true,"message":"done","results":[]}""",
                    "ok",
                )
                "owner-action decide" -> BridgeCommandOutcome.Done(
                    "o1",
                    """{"ticketRef":"canon:CANONR-1060","decision":"done","success":true,"targetStatus":"In Progress","message":"ok"}""",
                    "ok",
                )
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected")
            }
        }

        val stale = repo.decideApproval("canon:CANONR-1060", ApprovalDecisionKind.APPROVE, expectedUpdatedAtUtc = "2026-12-25T12:00:00Z")
        assertTrue(stale is TriageDecisionResult.StaleConflict)
        assertTrue(repo.answerQuizQuestion("k1", "Use default") is TriageDecisionResult.Applied)
        assertTrue(repo.decideOwnerAction("canon:CANONR-1060", OwnerActionDecisionKind.DONE, observed = "Checked") is TriageDecisionResult.Applied)

        transport.setOnline(false)
        val callsBeforeOffline = transport.recordedCalls.size
        assertTrue(repo.decideApproval("canon:CANONR-1060", ApprovalDecisionKind.APPROVE) is TriageDecisionResult.RefusedOffline)
        assertTrue(repo.answerQuizQuestion("k1", "Use default") is TriageDecisionResult.RefusedOffline)
        assertTrue(repo.decideOwnerAction("canon:CANONR-1060", OwnerActionDecisionKind.DONE, observed = "Checked") is TriageDecisionResult.RefusedOffline)
        assertEquals(callsBeforeOffline, transport.recordedCalls.size)
    }

    @Test
    fun queuesDeviceTestOfflineAndAutoFlushesViaReconnectObserver() = runTest {
        val transport = FakeTriageTransport()
        val (repo, _, queue) = createRepo(transport)
        val pngBytes = samplePng()

        transport.setOnline(false)
        val queuedResult = repo.decideDeviceTest(
            project = "canon",
            id = "CANONR-1060",
            decision = DeviceTestDecisionKind.FAIL,
            note = "Dialog overlapped",
            screenshotBytes = pngBytes,
            screenshotName = "dialog.png",
        )
        assertTrue(queuedResult is TriageDecisionResult.QueuedOffline)
        assertEquals(1, queue.items.value.size)

        transport.handler = { verb, args ->
            assertEquals("device-test decide", verb)
            assertEquals(Base64Codec.encode(pngBytes), args["screenshot-base64"])
            BridgeCommandOutcome.Done(
                "dt1",
                """{"ticketRef":"canon:CANONR-1060","decision":"fail","success":true,"targetStatus":"In Progress","message":"ok","copiedAttachments":["dialog.png"],"attachmentLinks":[]}""",
                "ok",
            )
        }

        val job = repo.observeReconnectAndFlush(this)
        runCurrent()
        transport.setOnline(true)
        runCurrent()
        job.cancel()

        assertEquals(DeviceTestQueueState.SENT, queue.items.value.single().state)
    }

    @Test
    fun rejectsPathTraversalAndCorruptSha256OnAttachmentFetch() = runTest {
        val transport = FakeTriageTransport()
        val (repo, _, _) = createRepo(transport)

        val traversal = repo.fetchTicketAttachment("canon", "CANONR-1060", "../secret.txt")
        assertTrue(traversal is TriageFetchResult.Unavailable)
        assertTrue(transport.recordedCalls.isEmpty())

        transport.handler = { _, _ ->
            BridgeCommandOutcome.Done(
                "a1",
                """{"project":"canon","id":"CANONR-1060","name":"pic.png","mimeType":"image/png","kind":"image","totalBytes":4,"offset":0,"length":4,"hasMore":false,"truncated":false,"sha256":"0000000000000000000000000000000000000000000000000000000000000000","dataBase64":"${Base64Codec.encode(byteArrayOf(1, 2, 3, 4))}"}""",
                "ok",
            )
        }
        val badSha = repo.fetchTicketAttachment("canon", "CANONR-1060", "pic.png")
        assertTrue(badSha is TriageFetchResult.Unavailable)
        assertTrue((badSha as TriageFetchResult.Unavailable).reason.contains("контрольная сумма", ignoreCase = true))
    }
}
