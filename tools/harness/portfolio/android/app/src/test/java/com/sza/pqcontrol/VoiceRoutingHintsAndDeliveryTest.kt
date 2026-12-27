package com.sza.pqcontrol

import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.data.queue.CaptureDeliveryResult
import com.sza.pqcontrol.data.queue.CaptureTransport
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.ActiveWorkerSnapshot
import com.sza.pqcontrol.domain.model.CaptureDeliveryState
import com.sza.pqcontrol.domain.model.InboxFileRole
import com.sza.pqcontrol.domain.model.InboxPacketFileEntry
import com.sza.pqcontrol.domain.model.InboxPacketManifest
import com.sza.pqcontrol.domain.model.InboxPacketManifestFormatter
import com.sza.pqcontrol.domain.voice.InboxDoneResultReader
import com.sza.pqcontrol.domain.voice.InboxResultOutcome
import com.sza.pqcontrol.domain.voice.RecordedAudioClip
import com.sza.pqcontrol.domain.voice.VoiceBridgeDeliveryMapper
import com.sza.pqcontrol.domain.voice.VoiceBridgeTicketIdParser
import com.sza.pqcontrol.domain.voice.VoiceDeliveryReconciler
import com.sza.pqcontrol.domain.voice.VoiceDeliveryStateMachine
import com.sza.pqcontrol.domain.voice.VoiceLanguage
import com.sza.pqcontrol.domain.voice.VoiceRoutingHintAnalyzer
import com.sza.pqcontrol.domain.voice.VoiceTaskDeliveryCoordinator
import com.sza.pqcontrol.domain.voice.VoiceTaskType
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class VoiceRoutingHintsAndDeliveryTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun smartHintRoutingParsesProjectsJsonAndExcludesCanon() {
        val projectsJson = """
            {
              "schemaVersion": 1,
              "projects": [
                { "key": "canon", "name": "sza-unified-rules", "role": "canon-home" },
                { "key": "fms-a", "name": "FastMediaSorter_mob_v2", "aliases": ["FMS Android", "Media Sorter"] },
                { "key": "filedo", "name": "FileDO", "aliases": ["file do"] }
              ]
            }
        """.trimIndent()
        val registry = VoiceRoutingHintAnalyzer.parseProjectsJson(projectsJson)
        assertEquals(3, registry.size)

        // Alias + RU bug + pin intent.
        val ruHint = VoiceRoutingHintAnalyzer.analyze("Срочно баг в FMS Android, нужно закрепить в приоритет", registry)
        assertEquals("fms-a", ruHint.suggestedProjectKey)
        assertEquals(VoiceRoutingHintAnalyzer.KIND_ALIAS, ruHint.matchedHintKind)
        assertEquals(VoiceTaskType.HOTFIX, ruHint.suggestedTaskType)
        assertTrue(ruHint.suggestPin)
        assertTrue(ruHint.draftOnly)

        // UK bug hint + folder match with underscore folding.
        val ukHint = VoiceRoutingHintAnalyzer.analyze("Помилка в fast media sorter mob v2, зламал список", registry)
        assertEquals("fms-a", ukHint.suggestedProjectKey)
        assertEquals(VoiceTaskType.BUG, ukHint.suggestedTaskType)
        assertTrue(ukHint.draftOnly)

        // Ambiguous match returns null suggestion and candidates.
        val amb = VoiceRoutingHintAnalyzer.analyze("Fix bug between fms-a and filedo", registry)
        assertNull(amb.suggestedProjectKey)
        assertTrue(amb.isAmbiguous)
        assertEquals(listOf("fms-a", "filedo"), amb.ambiguousCandidates)

        // Canon is never auto-guessed.
        val canonHint = VoiceRoutingHintAnalyzer.analyze("Update canon rule wording", registry)
        assertNull(canonHint.suggestedProjectKey)
    }

    @Test
    fun releaseAndPublishPhrasesNeverAutoTriggerReleases() {
        val registry = VoiceRoutingHintAnalyzer.parseProjectsJson(
            """{ "projects": [ { "key": "fms-a", "name": "FastMediaSorter_mob_v2" } ] }""",
        )
        for (phrase in listOf(
            "Сделай релиз fms-a и опубликуй в стор",
            "Опублікуй реліз fms-a",
            "Release and publish fms-a right now and deploy",
        )) {
            val hint = VoiceRoutingHintAnalyzer.analyze(phrase, registry)
            assertTrue("Expected release phrase flag for: $phrase", hint.hasReleaseOrPublishPhrase)
            assertTrue(hint.releasePhrases.isNotEmpty())
            assertTrue("Voice must remain draftOnly", hint.draftOnly)
        }
    }

    @Test
    fun deliveryStatusStateMachineEnforcesForwardOrderAndNoRegression() {
        assertTrue(VoiceDeliveryStateMachine.canTransition(CaptureDeliveryState.RECORDED, CaptureDeliveryState.QUEUED))
        assertTrue(VoiceDeliveryStateMachine.canTransition(CaptureDeliveryState.QUEUED, CaptureDeliveryState.SENDING))
        assertTrue(VoiceDeliveryStateMachine.canTransition(CaptureDeliveryState.SENDING, CaptureDeliveryState.SENT))
        assertTrue(VoiceDeliveryStateMachine.canTransition(CaptureDeliveryState.SENT, CaptureDeliveryState.FILED))
        assertTrue(VoiceDeliveryStateMachine.canTransition(CaptureDeliveryState.FILED, CaptureDeliveryState.RUNNING))

        assertFalse(VoiceDeliveryStateMachine.canTransition(CaptureDeliveryState.FILED, CaptureDeliveryState.QUEUED))
        assertFalse(VoiceDeliveryStateMachine.canTransition(CaptureDeliveryState.RUNNING, CaptureDeliveryState.SENT))
        assertEquals(
            CaptureDeliveryState.RUNNING,
            VoiceDeliveryStateMachine.resolveNext(CaptureDeliveryState.RUNNING, CaptureDeliveryState.QUEUED),
        )
    }

    @Test
    fun directTlsSubmissionExtractsTicketIdAndFallsBackWhenAttachmentUnconfirmed() = runTest {
        val audioFile = File(tempFolder.root, "clip-01.m4a")
        val audioBytes = "m4a-audio-bytes".toByteArray(Charsets.UTF_8)
        audioFile.writeBytes(audioBytes)
        val clip = RecordedAudioClip(
            filePath = audioFile.absolutePath,
            fileName = audioFile.name,
            durationMs = 1_000L,
            sizeBytes = audioBytes.size.toLong(),
            sha256 = AtomicJsonFileSupport.sha256Hex(audioBytes),
        )

        val queue = AtomicFileOfflineCaptureQueueStore(File(tempFolder.root, "queue.json"))
        val onlineCoordinator = VoiceTaskDeliveryCoordinator(
            appText = XmlAppText("values-ru"),
            queueStore = queue,
            directTransport = CaptureTransport { item ->
                val mapped = VoiceBridgeDeliveryMapper.buildArgs(item)
                assertTrue(mapped != null && mapped.expectsAttachmentAck)
                CaptureDeliveryResult.Filed(listOf("fms-a:FMSA-0412"))
            },
            packetIdFactory = { "voice-tls-01" },
        )
        val onlineOutcome = onlineCoordinator.submit(
            clip = clip,
            transcriptVerbatim = "Crash on launch",
            projectKey = "fms-a",
            senderDeviceName = "Pixel 9",
            isOnline = true,
        )
        assertEquals(CaptureDeliveryState.FILED, onlineOutcome.state)
        assertEquals("Оформлен тикет", onlineOutcome.statusLabel)
        assertEquals("Создан тикет fms-a:FMSA-0412", onlineOutcome.summaryMessage)
        assertEquals(listOf("fms-a:FMSA-0412"), onlineOutcome.assignedTicketIds)

        assertTrue(VoiceBridgeTicketIdParser.isAttachmentAcknowledged("""{"ticketId":"fms-a:FMSA-0412","audioAttached":true}"""))
        assertFalse(VoiceBridgeTicketIdParser.isAttachmentAcknowledged("""{"output":"Created CANONR-1100"}"""))
        assertEquals(listOf("CANONR-1100"), VoiceBridgeTicketIdParser.extractTicketIds("""{"output":"Created CANONR-1100"}"""))

        val driveInbox = File(tempFolder.root, "drive_inbox")
        val fallbackCoordinator = VoiceTaskDeliveryCoordinator(
            appText = XmlAppText("values-ru"),
            queueStore = queue,
            directTransport = CaptureTransport {
                CaptureDeliveryResult.Failed("Queued for Drive inbox fallback (preserving audio attachment).")
            },
            packetIdFactory = { "voice-fallback-01" },
        )
        val fallbackOutcome = fallbackCoordinator.submit(
            clip = clip,
            transcriptVerbatim = "Preserve my voice clip",
            projectKey = "fms-a",
            senderDeviceName = "Pixel 9",
            isOnline = true,
            driveInboxRoot = driveInbox,
        )
        assertEquals(CaptureDeliveryState.QUEUED, fallbackOutcome.state)
        assertEquals("В очереди", fallbackOutcome.statusLabel)
        assertTrue(fallbackOutcome.exportedToDriveSpool)
        assertTrue(File(driveInbox, "new/voice-fallback-01/clip-01.m4a").isFile)
        assertTrue(File(driveInbox, "new/voice-fallback-01/manifest.json").isFile)
    }

    @Test
    fun directTlsVoiceHintsSurviveQueuePersistenceAndReachBridgeArgs() = runTest {
        val audioFile = File(tempFolder.root, "clip-hints.m4a")
        val audioBytes = "m4a-hint-bytes".toByteArray(Charsets.UTF_8)
        audioFile.writeBytes(audioBytes)
        val clip = RecordedAudioClip(
            filePath = audioFile.absolutePath,
            fileName = audioFile.name,
            durationMs = 1_000L,
            sizeBytes = audioBytes.size.toLong(),
            sha256 = AtomicJsonFileSupport.sha256Hex(audioBytes),
        )
        val queueFile = File(tempFolder.root, "queue-hints.json")
        val queue = AtomicFileOfflineCaptureQueueStore(queueFile)
        var seenArgs: Map<String, String>? = null
        val coordinator = VoiceTaskDeliveryCoordinator(
            appText = XmlAppText("values-ru"),
            queueStore = queue,
            directTransport = CaptureTransport { item ->
                val mapped = VoiceBridgeDeliveryMapper.buildArgs(
                    item,
                    pin = item.pin,
                    taskType = VoiceTaskType.values().firstOrNull { it.wireName == item.taskTypeWireName },
                    language = VoiceLanguage.values().firstOrNull { it.bcp47Tag != null && it.bcp47Tag == item.languageTag },
                )
                seenArgs = mapped?.args
                CaptureDeliveryResult.Filed(listOf("fms-a:FMSA-0500"))
            },
            packetIdFactory = { "voice-hints-01" },
        )
        coordinator.submit(
            clip = clip,
            transcriptVerbatim = "Crash on launch",
            projectKey = "fms-a",
            senderDeviceName = "Pixel 9",
            isOnline = true,
            pin = true,
            taskType = VoiceTaskType.BUG,
            language = VoiceLanguage.UKRAINIAN,
        )
        val args = seenArgs
        assertTrue(args != null)
        assertEquals("true", args!!["pin"])
        assertEquals("bug", args["taskType"])
        assertEquals("bugfix-", args["slugPrefix"])
        assertEquals("uk-UA", args["language"])

        val reloaded = AtomicFileOfflineCaptureQueueStore(queueFile).load().first { it.packetId == "voice-hints-01" }
        assertTrue(reloaded.pin)
        assertEquals("bug", reloaded.taskTypeWireName)
        assertEquals("uk-UA", reloaded.languageTag)
        assertFalse(InboxPacketManifestFormatter.format(reloaded.manifest).contains("taskType"))
    }

    @Test
    fun reconcilerReadsDoneResultJsonFailedReasonJsonAndPromotesRunningWorkers() = runTest {
        val queue = AtomicFileOfflineCaptureQueueStore(File(tempFolder.root, "queue.json"))
        queue.enqueueText("pkt-done", "Task one", "Pixel 9", 1_798_000_000_000L, project = "fms-a")
        queue.enqueueText("pkt-fail", "Task two", "Pixel 9", 1_798_000_001_000L, project = "fms-a")

        val inboxRoot = File(tempFolder.root, "drive_inbox")
        File(inboxRoot, "done/pkt-done").mkdirs()
        File(inboxRoot, "done/pkt-done/result.json").writeText(
            """{"packetId":"pkt-done","tickets":["fms-a:FMSA-0777"],"verdict":"filed"}""",
            Charsets.UTF_8,
        )
        File(inboxRoot, "failed/pkt-fail").mkdirs()
        File(inboxRoot, "failed/pkt-fail/reason.json").writeText(
            """{"error":"FileHashMismatch","detail":"Corrupted upload"}""",
            Charsets.UTF_8,
        )

        val reconciler = VoiceDeliveryReconciler(queue)
        reconciler.reconcile(driveInboxRoot = inboxRoot)

        val afterInbox = queue.items.value.associateBy { it.packetId }
        assertEquals(CaptureDeliveryState.FILED, afterInbox["pkt-done"]?.deliveryState)
        assertEquals(listOf("fms-a:FMSA-0777"), afterInbox["pkt-done"]?.assignedTicketIds)
        assertEquals(CaptureDeliveryState.FAILED, afterInbox["pkt-fail"]?.deliveryState)
        assertTrue(afterInbox["pkt-fail"]?.lastError?.contains("FileHashMismatch") == true)

        val worker = ActiveWorkerSnapshot(
            slotId = "slot-2",
            projectKey = "fms-a",
            ticketId = "FMSA-0777",
            ticketTitle = "Task one",
            provider = "gemini",
            model = "pro",
            phase = "Implement",
            startedAtEpochMs = 1_798_000_005_000L,
            lastHeartbeatEpochMs = 1_798_000_006_000L,
        )
        reconciler.reconcile(activeWorkers = listOf(worker))
        val afterWorker = queue.items.value.associateBy { it.packetId }
        assertEquals(CaptureDeliveryState.RUNNING, afterWorker["pkt-done"]?.deliveryState)
        assertEquals("slot-2", afterWorker["pkt-done"]?.runningWorkerSlotId)

        val runningParsed = InboxDoneResultReader.parseDoneResultJson(
            """{"packetId":"pkt-run","tickets":["fms-a:FMSA-0888"],"execution":"running"}""",
        )
        assertTrue(runningParsed is InboxResultOutcome.Running)
    }

    @Test
    fun inboxPacketFormatterMatchesVectorS0045AByteForByte() {
        val manifest = InboxPacketManifest(
            schemaVersion = 2,
            payloadKind = "TICKET",
            packetId = "ticket-vector-s0045-a",
            createdAtEpochMs = 1794389400000L,
            senderDeviceName = "Pixel 8",
            senderDeviceId = "dev-A_0123456789abcdef",
            targetDeviceName = "SZA-PC",
            status = "PENDING",
            fileNames = listOf("text.md", "voice-note.m4a", "screenshot-01.png", "app-log.txt"),
            totalSizeBytes = 495L,
            ttlSeconds = 604800,
            files = listOf(
                InboxPacketFileEntry("text.md", 214L, "2048e993cd9168c8d4ec87eab0fd985c0cca3a95850c7c6eb4d7c1328ffcea9e", "text/markdown", InboxFileRole.TEXT),
                InboxPacketFileEntry("voice-note.m4a", 75L, "5f3f0a4be9e9eb7e6fbb753f61ea050c26418bcbe887f04140fdc57faee61ff2", "audio/mp4", InboxFileRole.VOICE),
                InboxPacketFileEntry("screenshot-01.png", 75L, "12fbc866f242cd5e66ed836c07a17b0ff21d73ac33d0d84015be54d145a61172", "image/png", InboxFileRole.SCREENSHOT),
                InboxPacketFileEntry("app-log.txt", 131L, "9825475a4a3a6e80628967f3b9ac8211c708e53d877be67ee308416360f86346", "text/plain", InboxFileRole.LOG),
            ),
            project = "fms-a",
            text = "Conformance vector packet for the phone-ticket transport (S0045). Replay it; never file it. If it arrives as a real ticket, it leaked out of tools/tests/data/inbox-ticket-vector.",
        )
        val formatted = InboxPacketManifestFormatter.format(manifest)
        val sha256 = AtomicJsonFileSupport.sha256Hex(formatted.toByteArray(Charsets.UTF_8))
        assertEquals("d24baab4374df3606f2afe0ec0403f5dec31d0b28ef5080a1c69da5f3f3d9d76", sha256)
    }

    @Test
    fun inlineAudioBridgeCapStaysUnder64KbWireLimit() = runTest {
        assertTrue(VoiceBridgeDeliveryMapper.MAX_INLINE_AUDIO_BYTES <= 45 * 1024)

        val queue = AtomicFileOfflineCaptureQueueStore(File(tempFolder.root, "audio_cap_queue.json"))
        val fitBytes = ByteArray(VoiceBridgeDeliveryMapper.MAX_INLINE_AUDIO_BYTES) { 0x11 }
        val fitFile = File(tempFolder.root, "fit.m4a").apply { writeBytes(fitBytes) }
        val fitItem = queue.enqueueRecordedVoice(
            packetId = "voice-fit",
            text = "Short note",
            attachments = listOf(
                com.sza.pqcontrol.data.queue.QueuePayloadAttachment(
                    fileName = fitFile.name,
                    localPath = fitFile.absolutePath,
                    mimeType = "audio/mp4",
                    role = InboxFileRole.VOICE,
                    sizeBytes = fitBytes.size.toLong(),
                    sha256 = AtomicJsonFileSupport.sha256Hex(fitBytes),
                ),
            ),
            senderDeviceName = "Pixel",
            createdAtEpochMs = 1_798_000_000_000L,
            project = "pq-sandbox",
        )
        val mappedFit = VoiceBridgeDeliveryMapper.buildArgs(fitItem)
        assertTrue(mappedFit != null && mappedFit.expectsAttachmentAck)
        val encodedB64Len = mappedFit!!.args["audioBase64"]!!.length
        assertTrue("Expected base64 + envelope headroom under 65536 bytes, got $encodedB64Len", encodedB64Len < 62_000)

        val tooBigBytes = ByteArray(VoiceBridgeDeliveryMapper.MAX_INLINE_AUDIO_BYTES + 1) { 0x22 }
        val tooBigFile = File(tempFolder.root, "too_big.m4a").apply { writeBytes(tooBigBytes) }
        val tooBigItem = queue.enqueueRecordedVoice(
            packetId = "voice-big",
            text = "Long clip",
            attachments = listOf(
                com.sza.pqcontrol.data.queue.QueuePayloadAttachment(
                    fileName = tooBigFile.name,
                    localPath = tooBigFile.absolutePath,
                    mimeType = "audio/mp4",
                    role = InboxFileRole.VOICE,
                    sizeBytes = tooBigBytes.size.toLong(),
                    sha256 = AtomicJsonFileSupport.sha256Hex(tooBigBytes),
                ),
            ),
            senderDeviceName = "Pixel",
            createdAtEpochMs = 1_798_000_001_000L,
            project = "pq-sandbox",
        )
        assertNull(VoiceBridgeDeliveryMapper.buildArgs(tooBigItem))
    }
}
