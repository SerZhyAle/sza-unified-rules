package com.sza.pqcontrol

import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.data.queue.CaptureDeliveryResult
import com.sza.pqcontrol.data.queue.OfflineQueueFlusher
import com.sza.pqcontrol.data.queue.QueuePayloadAttachment
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.CaptureDeliveryState
import com.sza.pqcontrol.domain.model.InboxFileRole
import com.sza.pqcontrol.domain.model.InboxPacketFileEntry
import com.sza.pqcontrol.domain.model.InboxPacketManifest
import com.sza.pqcontrol.domain.model.InboxPacketManifestFormatter
import com.sza.pqcontrol.domain.model.InboxPacketValidator
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class OfflineCaptureQueueTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun textOnlyPacketPersistsAndReloadsWithSchemaVersion2() = runTest {
        val storeFile = File(tempFolder.root, "capture_queue.json")
        val writer = AtomicFileOfflineCaptureQueueStore(storeFile)
        val item = writer.enqueueText(
            packetId = "pkt-text-01",
            text = "Fix offline banner refresh.",
            senderDeviceName = "Pixel Test",
            createdAtEpochMs = 1_798_000_000_000L,
            project = "sample-app",
        )
        assertEquals(2, item.manifest.schemaVersion)
        assertEquals("TICKET", item.manifest.payloadKind)
        assertEquals(emptyList<InboxPacketFileEntry>(), item.manifest.files)
        assertEquals(0L, item.manifest.totalSizeBytes)

        val reader = AtomicFileOfflineCaptureQueueStore(storeFile)
        val reloaded = reader.load()
        assertEquals(1, reloaded.size)
        assertEquals("pkt-text-01", reloaded.first().packetId)
        assertEquals(CaptureDeliveryState.QUEUED, reloaded.first().deliveryState)
    }

    @Test
    fun voiceOnlyPacketAcceptedPerItemHl() = runTest {
        val voiceFile = File(tempFolder.root, "voice-note.m4a")
        val voiceBytes = "fake-audio-payload".toByteArray(Charsets.UTF_8)
        voiceFile.writeBytes(voiceBytes)
        val sha = AtomicJsonFileSupport.sha256Hex(voiceBytes)

        val store = AtomicFileOfflineCaptureQueueStore(File(tempFolder.root, "queue.json"))
        val item = store.enqueueWithFiles(
            packetId = "pkt-voice-01",
            text = null,
            attachments = listOf(
                QueuePayloadAttachment(
                    fileName = "voice-note.m4a",
                    localPath = voiceFile.absolutePath,
                    mimeType = "audio/mp4",
                    role = InboxFileRole.VOICE,
                    sizeBytes = voiceBytes.size.toLong(),
                    sha256 = sha,
                ),
            ),
            senderDeviceName = "Pixel Test",
            createdAtEpochMs = 1_798_000_001_000L,
        )

        val spoolNew = File(tempFolder.root, "inbox/new")
        val packetDir = store.exportPacketFolder(item.packetId, spoolNew)
        val manifestFile = File(packetDir, "manifest.json")
        val payloadOut = File(packetDir, "voice-note.m4a")
        assertTrue(payloadOut.isFile)
        assertTrue(manifestFile.isFile)

        val bytes = manifestFile.readBytes()
        assertFalse(bytes.size >= 3 && bytes[0] == 0xEF.toByte() && bytes[1] == 0xBB.toByte() && bytes[2] == 0xBF.toByte())
        val content = bytes.toString(Charsets.UTF_8)
        assertFalse(content.contains("\r\n"))
        assertTrue(content.endsWith("\n"))
        assertTrue(content.contains("\"schemaVersion\": 2"))
        assertTrue(content.contains("\"payloadKind\": \"TICKET\""))
        assertTrue(content.contains("\"project\": null"))
    }

    @Test
    fun validatorRefusesInvalidPackets() {
        val validSha = "a".repeat(64)
        val base = InboxPacketManifest(
            packetId = "pkt-ok",
            createdAtEpochMs = 1_798_000_000_000L,
            senderDeviceName = "Pixel",
            text = "Valid request",
        )
        assertEquals(emptyList<String>(), InboxPacketValidator.validate(base))

        assertTrue("PacketIdInvalid" in InboxPacketValidator.validate(base.copy(packetId = "bad id!")))
        assertTrue("ProjectKeyInvalid" in InboxPacketValidator.validate(base.copy(project = "BadKey")))
        assertTrue("TextInvalid" in InboxPacketValidator.validate(base.copy(text = "   ")))
        assertTrue("TextInvalid" in InboxPacketValidator.validate(base.copy(text = null)))
        assertTrue(
            "FileNameUnsafe" in InboxPacketValidator.validate(
                base.copy(
                    fileNames = listOf("../escape.txt"),
                    totalSizeBytes = 1L,
                    files = listOf(InboxPacketFileEntry("../escape.txt", 1L, validSha, "text/plain", InboxFileRole.TEXT)),
                ),
            ),
        )
        assertTrue(
            "FileNameUnsafe" in InboxPacketValidator.validate(
                base.copy(
                    fileNames = listOf("manifest.json"),
                    totalSizeBytes = 1L,
                    files = listOf(InboxPacketFileEntry("manifest.json", 1L, validSha, "application/json", InboxFileRole.OTHER)),
                ),
            ),
        )
        assertTrue(
            "FileNameUnsafe" in InboxPacketValidator.validate(
                base.copy(
                    fileNames = listOf("bad:name.txt"),
                    totalSizeBytes = 1L,
                    files = listOf(InboxPacketFileEntry("bad:name.txt", 1L, validSha, "text/plain", InboxFileRole.TEXT)),
                ),
            ),
        )
        assertTrue(
            "PacketTooLarge" in InboxPacketValidator.validate(
                base.copy(
                    fileNames = listOf("huge.bin"),
                    totalSizeBytes = InboxPacketManifest.MAX_PACKET_BYTES + 1L,
                    files = listOf(
                        InboxPacketFileEntry("huge.bin", InboxPacketManifest.MAX_PACKET_BYTES + 1L, validSha, "application/octet-stream", InboxFileRole.OTHER),
                    ),
                ),
            ),
        )
        val tooMany = (1..51).map { idx ->
            InboxPacketFileEntry("f$idx.txt", 1L, validSha, "text/plain", InboxFileRole.TEXT)
        }
        assertTrue(
            "TooManyFiles" in InboxPacketValidator.validate(
                base.copy(
                    fileNames = tooMany.map { it.name },
                    totalSizeBytes = 51L,
                    files = tooMany,
                ),
            ),
        )
    }

    @Test
    fun flusherTransitionsStatesAndRetainsFailedItems() = runTest {
        val store = AtomicFileOfflineCaptureQueueStore(File(tempFolder.root, "queue_flush.json"))
        store.enqueueText("pkt-1", "First task", "Pixel", 1_798_000_000_000L)
        store.enqueueText("pkt-2", "Second task", "Pixel", 1_798_000_001_000L)

        val flusher = OfflineQueueFlusher(store) { item ->
            if (item.packetId == "pkt-1") {
                CaptureDeliveryResult.Filed(listOf("sample:SMP-0010"))
            } else {
                CaptureDeliveryResult.Failed("Network unreachable")
            }
        }
        val summary = flusher.flushPending()
        assertEquals(2, summary.attempted)
        assertEquals(1, summary.succeeded)
        assertEquals(1, summary.failed)

        val items = store.items.value.associateBy { it.packetId }
        assertEquals(CaptureDeliveryState.FILED, items["pkt-1"]?.deliveryState)
        assertEquals(listOf("sample:SMP-0010"), items["pkt-1"]?.assignedTicketIds)
        assertEquals(CaptureDeliveryState.FAILED, items["pkt-2"]?.deliveryState)
        assertEquals("Network unreachable", items["pkt-2"]?.lastError)
        assertEquals(listOf("pkt-2"), store.pendingForFlush().map { it.packetId })
    }

    @Test
    fun manifestFormatterUsesTwoSpaceIndentAndLf() {
        val manifest = InboxPacketManifest(
            packetId = "pkt-fmt",
            createdAtEpochMs = 1_798_000_000_000L,
            senderDeviceName = "Pixel",
            text = "Hello",
        )
        val formatted = InboxPacketManifestFormatter.format(manifest)
        assertTrue(formatted.contains("\n  \"schemaVersion\": 2,"))
        assertTrue(formatted.endsWith("\n"))
        assertFalse(formatted.contains("\r"))
    }
}
