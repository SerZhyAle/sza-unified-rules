package com.sza.pqcontrol

import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.InboxFileRole
import com.sza.pqcontrol.domain.model.InboxPacketManifest
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.reader.AtomicFileTriageAndReaderCacheStore
import com.sza.pqcontrol.share.RawShareIntentData
import com.sza.pqcontrol.share.ShareChooserMode
import com.sza.pqcontrol.share.ShareIntentConstants
import com.sza.pqcontrol.share.ShareIntentParser
import com.sza.pqcontrol.share.ShareParseResult
import com.sza.pqcontrol.share.SharedStreamReadResult
import com.sza.pqcontrol.share.SharedStreamSource
import com.sza.pqcontrol.triage.AtomicFileOfflineDeviceTestQueueStore
import com.sza.pqcontrol.triage.DeviceTestCard
import com.sza.pqcontrol.triage.DeviceTestDecisionKind
import com.sza.pqcontrol.triage.DeviceTestQueueState
import com.sza.pqcontrol.triage.InlineDictationRequest
import com.sza.pqcontrol.triage.InlineDictationResult
import com.sza.pqcontrol.triage.InlineDictationTarget
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.triage.ManualTestPlatformKind
import com.sza.pqcontrol.triage.TriageBridgeRepository
import com.sza.pqcontrol.triage.TriageCommandTransport
import com.sza.pqcontrol.triage.TriageDecisionPolicy
import com.sza.pqcontrol.triage.TriageDecisionResult
import com.sza.pqcontrol.ui.share.ShareIntentFlowController
import com.sza.pqcontrol.ui.triage.DeviceTestSignOffController
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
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

private class FakeDeviceTestTransport(online: Boolean = true) : TriageCommandTransport {
    private val _connectionState = MutableStateFlow<ConnectionState>(
        if (online) {
            ConnectionState.Connected(EndpointKind.LAN, "192.168.1.10", 8443, 1_000L)
        } else {
            ConnectionState.Offline(1_000L, OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        },
    )
    override val connectionState: StateFlow<ConnectionState> = _connectionState.asStateFlow()
    override val isOnline: Boolean
        get() = _connectionState.value is ConnectionState.Connected

    val recordedCalls = mutableListOf<Pair<String, Map<String, String>>>()
    var handler: (String, Map<String, String>) -> BridgeCommandOutcome = { _, _ ->
        BridgeCommandOutcome.Done(
            requestId = "req-1",
            dataJson = """{"ticketRef":"alpha:ALP-0001","decision":"fail","success":true,"targetStatus":"Broken","message":"ok","copiedAttachments":["shot.png"],"attachmentLinks":["shot.png"]}""",
            reason = "ok",
        )
    }

    fun setOnline(online: Boolean) {
        _connectionState.value = if (online) {
            ConnectionState.Connected(EndpointKind.LAN, "192.168.1.10", 8443, 2_000L)
        } else {
            ConnectionState.Offline(2_000L, OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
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

private class FakeDeviceTestVoiceSeam(
    private val result: InlineDictationResult,
) : InlineVoiceDictationSeam {
    override val isAvailable: Boolean = true
    val requests = mutableListOf<InlineDictationRequest>()

    override fun startDictation(
        request: InlineDictationRequest,
        onResult: (InlineDictationResult) -> Unit,
    ) {
        requests.add(request)
        onResult(result)
    }
}

class DeviceTestSignOffAndShareSheetTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun samplePng(extraBytes: Int = 16): ByteArray {
        val header = byteArrayOf(
            0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        )
        return header + ByteArray(extraBytes) { (it % 127).toByte() }
    }

    private fun sampleJpeg(extraBytes: Int = 16): ByteArray {
        val header = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte())
        return header + ByteArray(extraBytes) { ((it + 3) % 127).toByte() }
    }

    private fun sampleWebp(extraBytes: Int = 8): ByteArray {
        val header = byteArrayOf(
            0x52, 0x49, 0x46, 0x46,
            0x10, 0x00, 0x00, 0x00,
            0x57, 0x45, 0x42, 0x50,
        )
        return header + ByteArray(extraBytes) { ((it + 5) % 127).toByte() }
    }

    private fun sampleCard(
        repo: String,
        id: String,
        platform: String,
        freesCount: Int = 2,
        ageDays: Double = 3.0,
    ): DeviceTestCard = DeviceTestCard(
        repo = repo,
        id = id,
        ticketRef = "$repo:$id",
        title = "Check $id on $platform",
        platform = platform,
        deviceChecks = listOf("Open screen and verify contrast"),
        ageDays = ageDays,
        freesCount = freesCount,
        updatedAtUtc = "2026-12-25T10:00:00Z",
    )

    @Test
    fun parsesSingleTextAndSingleImageShareIntentsAndCopiesPrivatelyWithSha256() {
        val dir = tempFolder.newFolder("share_single")
        val textRes = ShareIntentParser.parseAndCopy(
            appText = XmlAppText("values-ru"),
            raw = RawShareIntentData(
                action = ShareIntentConstants.ACTION_SEND,
                mimeType = ShareIntentConstants.MIME_TEXT_PLAIN,
                sharedSubject = "Login bug",
                sharedText = "Button clips on narrow phone",
            ),
            destinationDir = dir,
            clockMs = { 1_700_000_000_000L },
            shareIdProvider = { "shr-text" },
        )
        assertTrue(textRes is ShareParseResult.Ready)
        val textPayload = (textRes as ShareParseResult.Ready).payload
        assertEquals("Login bug\nButton clips on narrow phone", textPayload.effectiveText)
        assertTrue(textPayload.copiedImages.isEmpty())

        val png = samplePng(32)
        val imgRes = ShareIntentParser.parseAndCopy(
            appText = XmlAppText("values-ru"),
            raw = RawShareIntentData(
                action = ShareIntentConstants.ACTION_SEND,
                mimeType = ShareIntentConstants.MIME_IMAGE_ANY,
                streamSources = listOf(
                    SharedStreamSource(
                        sourceUri = "content://media/1",
                        suggestedName = "../evil/manifest.json",
                        declaredMimeType = "image/png",
                        readBytes = { SharedStreamReadResult.Ok(png) },
                    ),
                ),
            ),
            destinationDir = dir,
            clockMs = { 1_700_000_000_000L },
            shareIdProvider = { "shr-img" },
        )
        assertTrue(imgRes is ShareParseResult.Ready)
        val copied = (imgRes as ShareParseResult.Ready).payload.copiedImages.single()
        assertFalse(copied.fileName.contains(".."))
        assertFalse(copied.fileName.equals("manifest.json", ignoreCase = true))
        assertTrue(copied.fileName.endsWith(".png"))
        assertEquals(64, copied.sha256.length)
        assertEquals(png.size.toLong(), copied.sizeBytes)
        assertTrue(File(copied.localFilePath).isFile)
    }

    @Test
    fun parsesMultiImageShareIntentAndEnforcesSizeAndMagicByteLimits() {
        val dir = tempFolder.newFolder("share_multi")
        val sources = listOf(
            SharedStreamSource(
                sourceUri = "content://media/png",
                suggestedName = "screen.png",
                readBytes = { SharedStreamReadResult.Ok(samplePng()) },
            ),
            SharedStreamSource(
                sourceUri = "content://media/jpg",
                suggestedName = "screen.png",
                readBytes = { SharedStreamReadResult.Ok(sampleJpeg()) },
            ),
            SharedStreamSource(
                sourceUri = "content://media/webp",
                suggestedName = "shot.webp",
                readBytes = { SharedStreamReadResult.Ok(sampleWebp()) },
            ),
            SharedStreamSource(
                sourceUri = "content://media/fake",
                suggestedName = "not-an-image.png",
                readBytes = { SharedStreamReadResult.Ok("plain text masquerading".toByteArray()) },
            ),
            SharedStreamSource(
                sourceUri = "content://media/huge",
                suggestedName = "huge.png",
                readBytes = { max -> SharedStreamReadResult.TooLarge(max) },
            ),
        )
        val res = ShareIntentParser.parseAndCopy(
            appText = XmlAppText("values-ru"),
            raw = RawShareIntentData(
                action = ShareIntentConstants.ACTION_SEND_MULTIPLE,
                mimeType = ShareIntentConstants.MIME_IMAGE_ANY,
                streamSources = sources,
            ),
            destinationDir = dir,
            clockMs = { 1_700_000_000_123L },
            shareIdProvider = { "shr-multi" },
        )
        assertTrue(res is ShareParseResult.Ready)
        val payload = (res as ShareParseResult.Ready).payload
        assertEquals(3, payload.copiedImages.size)
        assertEquals(2, payload.warnings.size)
        assertTrue(payload.copiedImages[0].fileName.endsWith(".png"))
        assertTrue(payload.copiedImages[1].fileName.endsWith(".jpg"))
        assertTrue(payload.copiedImages[2].fileName.endsWith(".webp"))
        assertTrue(payload.copiedImages.all { it.sizeBytes <= ShareIntentConstants.MAX_SHARED_IMAGE_BYTES })

        val rejectedAll = ShareIntentParser.parseAndCopy(
            appText = XmlAppText("values-ru"),
            raw = RawShareIntentData(
                action = ShareIntentConstants.ACTION_SEND,
                mimeType = ShareIntentConstants.MIME_IMAGE_ANY,
                streamSources = listOf(
                    SharedStreamSource(
                        sourceUri = "content://media/bad",
                        suggestedName = "bad.png",
                        readBytes = { SharedStreamReadResult.Ok("nope".toByteArray()) },
                    ),
                ),
            ),
            destinationDir = dir,
            shareIdProvider = { "shr-bad" },
        )
        assertTrue(rejectedAll is ShareParseResult.Rejected)
    }

    @Test
    fun shareChooserNewTaskEnqueuesValidInboxPacketWithCopiedImages() = runTest {
        val dir = tempFolder.newFolder("share_new_task")
        val captureQueue = AtomicFileOfflineCaptureQueueStore(File(dir, "capture_queue.json"))
        var enqueuedId: String? = null
        var enqueuedImageCount = -1
        val controller = ShareIntentFlowController(
            appText = XmlAppText("values-ru"),
            captureQueue = captureQueue,
            shareStorageDir = File(dir, "shared_inbox"),
            deviceDisplayName = "Pixel Test",
            clockMs = { 1_700_000_555_000L },
            packetIdProvider = { "pkt-share-001" },
            onNewTaskEnqueued = { id, count ->
                enqueuedId = id
                enqueuedImageCount = count
            },
        )

        val png = samplePng(64)
        controller.handleIncomingShare(
            raw = RawShareIntentData(
                action = ShareIntentConstants.ACTION_SEND,
                mimeType = ShareIntentConstants.MIME_IMAGE_ANY,
                sharedText = "Fix overflow on settings card",
                streamSources = listOf(
                    SharedStreamSource(
                        sourceUri = "content://media/overflow",
                        suggestedName = "overflow.png",
                        readBytes = { SharedStreamReadResult.Ok(png) },
                    ),
                ),
            ),
            defaultProjectKey = "fms-a",
        )
        assertTrue(controller.state.value.isOpen)
        assertEquals(ShareChooserMode.CHOOSE_DESTINATION, controller.state.value.mode)

        controller.chooseNewTask()
        assertEquals(ShareChooserMode.NEW_TASK_COMPOSER, controller.state.value.mode)
        assertTrue(controller.submitNewTask())
        assertFalse(controller.state.value.isOpen)
        assertEquals("pkt-share-001", enqueuedId)
        assertEquals(1, enqueuedImageCount)

        val stored = captureQueue.items.value.single()
        assertEquals(InboxPacketManifest.SCHEMA_VERSION, stored.manifest.schemaVersion)
        assertEquals("fms-a", stored.manifest.project)
        assertEquals("Fix overflow on settings card", stored.manifest.text)
        val entry = stored.manifest.files.single()
        assertEquals(InboxFileRole.SCREENSHOT, entry.role)
        val localPath = stored.localPayloadPaths[entry.name]
        assertNotNull(localPath)
        assertTrue(File(localPath!!).isFile)
    }

    @Test
    fun shareChooserAttachToActiveTestPrePopulatesPassFailSheetAndHandlesSizeLimit() = runTest {
        val dir = tempFolder.newFolder("share_attach")
        val captureQueue = AtomicFileOfflineCaptureQueueStore(File(dir, "capture_queue.json"))
        val cache = AtomicFileTriageAndReaderCacheStore(File(dir, "triage_cache.json"))
        val dtQueue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(dir, "dt_queue.json"))
        val repo = TriageBridgeRepository(XmlAppText("values-ru"), FakeDeviceTestTransport(online = true), cache, dtQueue)
        val smallCompressed = sampleJpeg(48)
        val signOffController = DeviceTestSignOffController(
            appText = XmlAppText("values-ru"),
            repository = repo,
            deviceTestQueue = dtQueue,
            screenshotCompressor = { _, maxBytes ->
                if (smallCompressed.size <= maxBytes) smallCompressed else null
            },
            initialOnline = true,
        )
        val shareController = ShareIntentFlowController(
            appText = XmlAppText("values-ru"),
            captureQueue = captureQueue,
            shareStorageDir = File(dir, "shared_inbox"),
            deviceDisplayName = "Pixel Test",
            onAttachToDeviceTest = { card, noteText, screenshotBytes, screenshotName ->
                signOffController.openSignOffSheet(
                    card = card,
                    decision = DeviceTestDecisionKind.FAIL,
                    prefilledNote = noteText,
                    prefilledScreenshotBytes = screenshotBytes,
                    prefilledScreenshotName = screenshotName,
                )
            },
        )

        val card = sampleCard("alpha", "ALP-0001", "android", freesCount = 4)
        val oversizedPng = samplePng(TriageDecisionPolicy.MAX_SCREENSHOT_BYTES + 2048)
        shareController.handleIncomingShare(
            raw = RawShareIntentData(
                action = ShareIntentConstants.ACTION_SEND,
                mimeType = ShareIntentConstants.MIME_IMAGE_ANY,
                sharedText = "Text overlaps icon",
                streamSources = listOf(
                    SharedStreamSource(
                        sourceUri = "content://media/big",
                        suggestedName = "big_shot.png",
                        readBytes = { SharedStreamReadResult.Ok(oversizedPng) },
                    ),
                ),
            ),
        )
        shareController.chooseAttachToActiveTest()
        assertEquals(ShareChooserMode.PICK_ACTIVE_TEST, shareController.state.value.mode)
        assertTrue(shareController.selectActiveTest(card))
        assertFalse(shareController.state.value.isOpen)

        val sheet = signOffController.state.value.activeSheet
        assertNotNull(sheet)
        assertEquals(DeviceTestDecisionKind.FAIL, sheet!!.decision)
        assertEquals("Text overlaps icon", sheet.noteText)
        assertNotNull(sheet.attachedScreenshot)
        assertTrue(sheet.attachedScreenshot!!.bytes.size <= TriageDecisionPolicy.MAX_SCREENSHOT_BYTES)
        assertTrue(sheet.attachedScreenshot!!.fileName.endsWith(".jpg"))
        assertNull(sheet.attachmentError)

        // Without a compressor, oversized images are rejected with a clear message.
        val strictController = DeviceTestSignOffController(repo, dtQueue, appText = XmlAppText("values-ru"), screenshotCompressor = null, initialOnline = true)
        strictController.openSignOffSheet(card, DeviceTestDecisionKind.FAIL)
        assertFalse(strictController.attachScreenshotBytes(oversizedPng, "huge.png"))
        assertNotNull(strictController.state.value.activeSheet?.attachmentError)
    }

    @Test
    fun deviceTestsTabPrioritizesAndroidFirstFiltersByPlatformAndShowsQueuedBadges() = runTest {
        val dir = tempFolder.newFolder("dt_order")
        val cache = AtomicFileTriageAndReaderCacheStore(File(dir, "triage_cache.json"))
        val dtQueue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(dir, "dt_queue.json"))
        val repo = TriageBridgeRepository(XmlAppText("values-ru"), FakeDeviceTestTransport(online = false), cache, dtQueue)
        val controller = DeviceTestSignOffController(repo, dtQueue, appText = XmlAppText("values-ru"), initialOnline = false)

        val winHigh = sampleCard("winapp", "WIN-0009", "windows", freesCount = 10, ageDays = 5.0)
        val androidLow = sampleCard("mob", "MOB-0001", "android", freesCount = 1, ageDays = 0.4)
        val androidHigh = sampleCard("mob", "MOB-0002", "android", freesCount = 5, ageDays = 2.6)
        val webCard = sampleCard("site", "WEB-0003", "web", freesCount = 2, ageDays = 1.2)
        controller.updateCards(listOf(winHigh, androidLow, webCard, androidHigh))

        val queued = dtQueue.enqueue(
            project = "mob",
            ticketId = "MOB-0002",
            decision = DeviceTestDecisionKind.FAIL,
            note = "Queued failure",
            createdAtEpochMs = 1_700_000_001L,
        )
        controller.updateQueuedItems(listOf(queued))

        val allOrdered = controller.state.value.cards
        assertEquals(listOf("mob:MOB-0002", "mob:MOB-0001", "winapp:WIN-0009", "site:WEB-0003"), allOrdered.map { it.card.ticketRef })
        assertEquals("2 д", allOrdered[0].ageLabel)
        assertEquals("< 1 д", allOrdered[1].ageLabel)
        assertEquals(DeviceTestQueueState.QUEUED, allOrdered[0].queuedItem?.state)
        assertEquals(1, controller.state.value.queuedPendingCount)

        controller.selectPlatformFilter(ManualTestPlatformKind.ANDROID)
        assertEquals(2, controller.state.value.cards.size)
        assertEquals(2, controller.state.value.platformChips.first { it.platform == ManualTestPlatformKind.ANDROID }.count)
    }

    @Test
    fun deviceTestPassFailSubmitsOnlineWithScreenshotAndQueuesDurablyOffline() = runTest {
        val dir = tempFolder.newFolder("dt_submit")
        val cache = AtomicFileTriageAndReaderCacheStore(File(dir, "triage_cache.json"))
        val dtQueue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(dir, "dt_queue.json"))
        val transport = FakeDeviceTestTransport(online = true)
        val repo = TriageBridgeRepository(XmlAppText("values-ru"), transport, cache, dtQueue, clockMs = { 9_000L })
        val controller = DeviceTestSignOffController(repo, dtQueue, appText = XmlAppText("values-ru"), initialOnline = true)

        val card1 = sampleCard("alpha", "ALP-0001", "android")
        val card2 = sampleCard("beta", "BET-0002", "android")
        controller.updateCards(listOf(card1, card2))

        val shot = samplePng(24)
        controller.openSignOffSheet(card1, DeviceTestDecisionKind.FAIL)
        controller.updateNoteText("Shadow overlaps footer")
        assertTrue(controller.attachScreenshotBytes(shot, "footer.png"))
        val onlineRes = controller.submitSignOff()
        assertTrue(onlineRes is TriageDecisionResult.Applied)
        assertEquals(1, transport.recordedCalls.size)
        assertEquals(TriageBridgeRepository.VERB_DEVICE_TEST_DECIDE, transport.recordedCalls[0].first)
        assertEquals("footer.png", transport.recordedCalls[0].second["screenshot-name"])
        assertNotNull(transport.recordedCalls[0].second["screenshot-base64"])
        assertEquals(listOf("beta:BET-0002"), controller.state.value.allCards.map { it.ticketRef })

        // Now go offline: Pass/Fail queues durably with screenshot.
        transport.setOnline(false)
        controller.setOnlineState(false)
        controller.openSignOffSheet(card2, DeviceTestDecisionKind.PASS)
        controller.updateNoteText("Verified on phone")
        assertTrue(controller.attachScreenshotBytes(shot, "pass.png"))
        val offlineRes = controller.submitSignOff()
        assertTrue(offlineRes is TriageDecisionResult.QueuedOffline)
        assertEquals(1, dtQueue.items.value.size)
        assertEquals(1, controller.state.value.queuedPendingCount)
        assertEquals(DeviceTestQueueState.QUEUED, controller.state.value.cards.single().queuedItem?.state)

        // Reconnect and flush queue.
        transport.setOnline(true)
        controller.setOnlineState(true)
        controller.flushOfflineQueue()
        assertEquals(2, transport.recordedCalls.size)
        assertEquals(0, controller.state.value.queuedPendingCount)
    }

    @Test
    fun deviceTestSignOffInlineVoiceDictationAppendsNoteWithoutDuplicateTicket() = runTest {
        val dir = tempFolder.newFolder("dt_voice")
        val captureQueue = AtomicFileOfflineCaptureQueueStore(File(dir, "capture_queue.json"))
        val cache = AtomicFileTriageAndReaderCacheStore(File(dir, "triage_cache.json"))
        val dtQueue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(dir, "dt_queue.json"))
        val repo = TriageBridgeRepository(XmlAppText("values-ru"), FakeDeviceTestTransport(online = true), cache, dtQueue)
        val voiceSeam = FakeDeviceTestVoiceSeam(InlineDictationResult.Transcript("Text stays crisp in dark mode."))
        val controller = DeviceTestSignOffController(repo, dtQueue, appText = XmlAppText("values-ru"), voiceDictationSeam = voiceSeam, initialOnline = true)

        val card = sampleCard("alpha", "ALP-0007", "android")
        controller.openSignOffSheet(card, DeviceTestDecisionKind.PASS, prefilledNote = "Tested on Pixel.")
        controller.startInlineDictation()

        assertEquals(1, voiceSeam.requests.size)
        assertEquals(InlineDictationTarget.DEVICE_TEST_NOTE, voiceSeam.requests[0].target)
        assertEquals("Tested on Pixel. Text stays crisp in dark mode.", controller.state.value.activeSheet?.noteText)
        assertTrue(captureQueue.items.value.isEmpty())
    }
}
