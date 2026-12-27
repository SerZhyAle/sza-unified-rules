package com.sza.pqcontrol

import com.sza.pqcontrol.reader.AtomicFileTriageAndReaderCacheStore
import com.sza.pqcontrol.reader.DailyWatchAlert
import com.sza.pqcontrol.reader.DailyWatchCategory
import com.sza.pqcontrol.reader.DailyWatchReportPayload
import com.sza.pqcontrol.reader.MobileReportDocument
import com.sza.pqcontrol.reader.MobileReportKind
import com.sza.pqcontrol.reader.TicketReaderDocument
import com.sza.pqcontrol.reader.TriageCacheReadResult
import com.sza.pqcontrol.triage.AtomicFileOfflineDeviceTestQueueStore
import com.sza.pqcontrol.triage.DeviceTestDecisionDeliverer
import com.sza.pqcontrol.triage.DeviceTestDecisionKind
import com.sza.pqcontrol.triage.DeviceTestDeliveryResult
import com.sza.pqcontrol.triage.DeviceTestQueueState
import com.sza.pqcontrol.triage.OfflineDeviceTestQueueFlusher
import com.sza.pqcontrol.triage.SpecApprovalCard
import com.sza.pqcontrol.triage.TriageDeckSnapshot
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class TriageCacheAndOfflineDeviceTestQueueTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun samplePng(): ByteArray = byteArrayOf(
        0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03, 0x04,
    )

    @Test
    fun atomicCachePersistsTriageDeckSpecsAndReportsAndHandlesCorruptJson() = runTest {
        val cacheFile = File(tempFolder.newFolder("cache-basic"), "triage_reader_cache.json")
        val store = AtomicFileTriageAndReaderCacheStore(cacheFile)
        assertTrue(store.load() is TriageCacheReadResult.Empty)

        val deck = TriageDeckSnapshot(
            capturedAtUtc = "2026-12-25T17:00:00Z",
            syncedAtEpochMs = 1_000L,
            approvals = listOf(SpecApprovalCard(repo = "canon", id = "CANONR-1060", ticketRef = "canon:CANONR-1060", freesCount = 3)),
        )
        val spec = TicketReaderDocument(
            project = "canon",
            id = "CANONR-1060",
            title = "Android triage models",
            status = "Approved",
            content = "# Spec\n\nBody text.",
            syncedAtEpochMs = 2_000L,
        )
        val report = MobileReportDocument(
            kind = MobileReportKind.DAILY_WATCH,
            syncedAtEpochMs = 3_000L,
            dailyWatch = DailyWatchReportPayload(
                categories = listOf(
                    DailyWatchCategory(
                        category = "Store",
                        count = 1,
                        alerts = listOf(DailyWatchAlert(dedupKey = "k1", title = "Review pending", severity = "warning")),
                    ),
                ),
            ),
        )

        store.saveTriageDeck(deck)
        store.saveSpec(spec)
        store.saveReport(report)

        val reloadedStore = AtomicFileTriageAndReaderCacheStore(cacheFile)
        val hit = reloadedStore.load()
        assertTrue(hit is TriageCacheReadResult.Hit)
        assertEquals(1, reloadedStore.getTriageDeck()?.approvals?.size)
        assertEquals("# Spec\n\nBody text.", reloadedStore.getSpec("CANON", "canonr-1060")?.content)
        assertEquals(1, reloadedStore.getReport(MobileReportKind.DAILY_WATCH)?.dailyWatch?.categories?.size)

        cacheFile.writeText("{not valid json")
        val corrupt = reloadedStore.load()
        assertTrue(corrupt is TriageCacheReadResult.Corrupt)
        assertNotNull(reloadedStore.state.value.lastReadError)
        assertNull(reloadedStore.getTriageDeck())
    }

    @Test
    fun atomicCacheEvictsOldestSpecsBeyondMaxCapacity() = runTest {
        val cacheFile = File(tempFolder.newFolder("cache-evict"), "triage_reader_cache.json")
        val store = AtomicFileTriageAndReaderCacheStore(cacheFile, maxCachedSpecs = 2)

        store.saveSpec(TicketReaderDocument(project = "canon", id = "T-1", syncedAtEpochMs = 100L))
        store.saveSpec(TicketReaderDocument(project = "canon", id = "T-2", syncedAtEpochMs = 200L))
        store.saveSpec(TicketReaderDocument(project = "canon", id = "T-3", syncedAtEpochMs = 300L))

        assertNull(store.getSpec("canon", "T-1"))
        assertNotNull(store.getSpec("canon", "T-2"))
        assertNotNull(store.getSpec("canon", "T-3"))
    }

    @Test
    fun offlineDeviceTestQueuePersistsNotesAndScreenshotsAndFlushesOnReconnect() = runTest {
        val dir = tempFolder.newFolder("dt-queue-ok")
        val storeFile = File(dir, "device_test_queue.json")
        val store = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), storeFile)
        val pngBytes = samplePng()

        val queued = store.enqueue(
            project = "canon",
            ticketId = "CANONR-1060",
            decision = DeviceTestDecisionKind.FAIL,
            note = "Button clipped on phone",
            screenshotBytes = pngBytes,
            screenshotName = "clip.png",
            createdAtEpochMs = 5_000L,
            queueId = "dt-1",
        )
        assertNotNull(queued.screenshotLocalPath)
        assertTrue(File(queued.screenshotLocalPath!!).isFile)

        val reloaded = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), storeFile)
        val items = reloaded.load()
        assertEquals(1, items.size)
        assertTrue(reloaded.readScreenshotBytes(items.single())!!.contentEquals(pngBytes))

        val delivered = mutableListOf<String>()
        val flusher = OfflineDeviceTestQueueFlusher(XmlAppText("values-ru"),
            store = reloaded,
            deliverer = DeviceTestDecisionDeliverer { item, bytes ->
                assertNotNull(bytes)
                assertTrue(bytes!!.contentEquals(pngBytes))
                delivered.add(item.queueId)
                DeviceTestDeliveryResult.Delivered("In Progress")
            },
        )
        val summary = flusher.flushPending()
        assertEquals(1, summary.attempted)
        assertEquals(1, summary.delivered)
        assertEquals(0, summary.deferredOffline)
        assertEquals(0, summary.failed)
        assertEquals(listOf("dt-1"), delivered)
        assertEquals(DeviceTestQueueState.SENT, reloaded.items.value.single().state)
        assertFalse(File(queued.screenshotLocalPath!!).exists())
    }

    @Test
    fun offlineDeviceTestQueueKeepsItemsQueuedWhenBridgeDropsMidFlush() = runTest {
        val dir = tempFolder.newFolder("dt-queue-drop")
        val store = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(dir, "device_test_queue.json"))
        store.enqueue("canon", "T-1", DeviceTestDecisionKind.PASS, note = "First", createdAtEpochMs = 1L, queueId = "q-1")
        store.enqueue("canon", "T-2", DeviceTestDecisionKind.FAIL, note = "Second", createdAtEpochMs = 2L, queueId = "q-2")

        val attempted = mutableListOf<String>()
        val flusher = OfflineDeviceTestQueueFlusher(XmlAppText("values-ru"),
            store = store,
            deliverer = DeviceTestDecisionDeliverer { item, _ ->
                attempted.add(item.queueId)
                DeviceTestDeliveryResult.DeferredOffline("Connection dropped")
            },
        )
        val summary = flusher.flushPending()
        assertEquals(1, summary.attempted)
        assertEquals(1, summary.deferredOffline)
        assertEquals(listOf("q-1"), attempted)
        assertEquals(
            listOf(DeviceTestQueueState.QUEUED, DeviceTestQueueState.QUEUED),
            store.items.value.map { it.state },
        )
    }
}
