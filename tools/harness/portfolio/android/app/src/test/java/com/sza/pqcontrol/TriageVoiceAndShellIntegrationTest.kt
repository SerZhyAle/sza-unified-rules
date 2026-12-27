package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.Base64Codec
import com.sza.pqcontrol.data.bridge.BridgeAuthClassifier
import com.sza.pqcontrol.data.bridge.WireCommandResult
import com.sza.pqcontrol.data.bridge.WireResponse
import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.voice.RecordedAudioClip
import com.sza.pqcontrol.domain.voice.SpeechTranscriptionEngine
import com.sza.pqcontrol.domain.voice.VoiceAudioRecorderEngine
import com.sza.pqcontrol.domain.voice.VoiceCaptureController
import com.sza.pqcontrol.domain.voice.VoiceLanguage
import com.sza.pqcontrol.domain.voice.VoiceTaskDeliveryCoordinator
import com.sza.pqcontrol.reader.AtomicFileTriageAndReaderCacheStore
import com.sza.pqcontrol.reader.MobileReportKind
import com.sza.pqcontrol.triage.ApprovalDecisionKind
import com.sza.pqcontrol.triage.AtomicFileOfflineDeviceTestQueueStore
import com.sza.pqcontrol.triage.DeviceTestCard
import com.sza.pqcontrol.triage.DeviceTestDecisionKind
import com.sza.pqcontrol.triage.DeviceTestQueueState
import com.sza.pqcontrol.triage.InlineDictationRequest
import com.sza.pqcontrol.triage.InlineDictationResult
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.triage.OwnerActionCard
import com.sza.pqcontrol.triage.QuizAnswerResponse
import com.sza.pqcontrol.triage.SpecApprovalCard
import com.sza.pqcontrol.triage.TriageBridgeRepository
import com.sza.pqcontrol.triage.TriageCommandTransport
import com.sza.pqcontrol.triage.TriageDecisionResult
import com.sza.pqcontrol.triage.TriageFetchResult
import com.sza.pqcontrol.ui.reader.MobileReportReaderController
import com.sza.pqcontrol.ui.reader.SpecReaderController
import com.sza.pqcontrol.ui.triage.DeviceTestSignOffController
import com.sza.pqcontrol.ui.triage.TriageDeckController
import com.sza.pqcontrol.ui.triage.TriageSheetState
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

private class IntegrationFakeTriageTransport(
    initialState: ConnectionState = ConnectionState.Connected(
        endpointKind = EndpointKind.LAN,
        host = "192.168.1.10",
        port = 8443,
        lastUpdatedAtEpochMs = 1_000L,
    ),
) : TriageCommandTransport {
    val stateFlow = MutableStateFlow(initialState)
    val calls = mutableListOf<Pair<String, Map<String, String>>>()
    var handler: (verb: String, args: Map<String, String>) -> BridgeCommandOutcome = { verb, _ ->
        BridgeCommandOutcome.BridgeError("failed", 1, "unhandled-$verb")
    }

    override val connectionState: StateFlow<ConnectionState>
        get() = stateFlow

    override val isOnline: Boolean
        get() = stateFlow.value is ConnectionState.Connected

    override suspend fun sendCommand(
        verb: String,
        args: Map<String, String>,
    ): BridgeCommandOutcome {
        calls.add(verb to args)
        if (!isOnline) {
            return BridgeCommandOutcome.Offline(OfflineReason.NO_NETWORK, "Offline")
        }
        return handler(verb, args)
    }
}

private class IntegrationFakeRecorder : VoiceAudioRecorderEngine {
    var activeFile: File? = null
    var bytes: ByteArray = "inline-dictation-temp-audio".toByteArray(Charsets.UTF_8)

    override fun start(outputFile: File) {
        activeFile = outputFile
        outputFile.parentFile?.mkdirs()
        outputFile.writeBytes(bytes)
    }

    override fun pause() = Unit
    override fun resume() = Unit

    override fun stop(): RecordedAudioClip {
        val file = activeFile ?: error("Recorder not started")
        activeFile = null
        return RecordedAudioClip(
            filePath = file.absolutePath,
            fileName = file.name,
            mimeType = "audio/mp4",
            durationMs = 1_800L,
            sizeBytes = bytes.size.toLong(),
            sha256 = AtomicJsonFileSupport.sha256Hex(bytes),
        )
    }

    override fun cancel() {
        activeFile?.delete()
        activeFile = null
    }

    override fun readAmplitude(): Int = 10_000
}

private class IntegrationFakeStt(
    override var isAvailable: Boolean = true,
    private val transcriptToEmit: String = "",
) : SpeechTranscriptionEngine {
    private var finalCallback: ((String) -> Unit)? = null

    override fun start(
        language: VoiceLanguage,
        preferOffline: Boolean,
        onPartial: (String) -> Unit,
        onFinal: (String) -> Unit,
        onError: (String) -> Unit,
    ) {
        finalCallback = onFinal
    }

    override fun stop() {
        finalCallback?.invoke(transcriptToEmit)
    }

    override fun cancel() {
        finalCallback = null
    }
}

class TriageVoiceAndShellIntegrationTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private val validPngBytes = byteArrayOf(
        0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    )

    @Test
    fun verifiesWireShapeCompatibilityAcrossAllCanon1059PayloadsAndStaleConflicts() = runTest {
        val transport = IntegrationFakeTriageTransport()
        val cache = AtomicFileTriageAndReaderCacheStore(File(tempFolder.root, "cache.json"))
        val dtQueue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(tempFolder.root, "dt_queue.json"))
        val repo = TriageBridgeRepository(XmlAppText("values-ru"), transport, cache, dtQueue, clockMs = { 5_000L })

        val triageListJson = """
            {
              "capturedAtUtc": "2026-12-25T18:00:00Z",
              "project": "",
              "platform": "all",
              "truncated": false,
              "counts": {"approvals":1,"questions":1,"questionTickets":2,"ownerActions":1,"deferredOwnerActions":0,"deviceTests":1,"externalWaits":0,"stalledTickets":0,"totalWaiting":5},
              "approvals": [{"repo":"canon","id":"CANONR-1001","ticketRef":"canon:CANONR-1001","title":"Spec One","whatItIs":"A","whoNeedsIt":"B","whatUserWillSee":"C","notIncluded":"D","sizeAndRisk":"E","openChoices":"F","updatedAtUtc":"2026-12-25T17:00:00Z","freesCount":3,"unblockChain":["canon:CANONR-1002"]}],
              "questions": [{"shareKey":"k1","questionText":"Pick mode?","isShared":true,"freesCount":2,"affectedTickets":["canon:CANONR-1010","alpha:ALPH-0001"],"options":[{"label":"Fast","isRecommended":true}],"items":[{"repo":"canon","id":"CANONR-1010","ticketRef":"canon:CANONR-1010","title":"Q1"}]}],
              "ownerActions": [{"repo":"canon","id":"CANONR-1020","ticketRef":"canon:CANONR-1020","title":"Flip toggle","primaryActionText":"Enable setting","freesCount":1,"unblockChain":["canon:CANONR-1021"]}],
              "deviceTests": [{"repo":"fms-a","id":"FMSA-0050","ticketRef":"fms-a:FMSA-0050","title":"Verify banner","platform":"android","deviceChecks":["Open home"],"freesCount":2}]
            }
        """.trimIndent()
        val readerJson = """
            {
              "project":"canon","id":"CANONR-1001","title":"Spec One","status":"BlockQuestions","truncated":false,
              "content":"# Spec One\n\nBody text.",
              "attachments":[{"name":"shot.png","kind":"image","mimeType":"image/png","sizeBytes":16,"exists":true,"canFetch":true}],
              "timeline":{"totalPasses":1,"shownPasses":1,"warningBadge":"","entries":[{"passId":"p1","provider":"claude","model":"sonnet","outcome":"implemented","durationSeconds":12.5}]}
            }
        """.trimIndent()
        val chunkJson = """
            {
              "project":"canon","id":"CANONR-1001","name":"shot.png","mimeType":"image/png","kind":"image",
              "totalBytes":${validPngBytes.size},"offset":0,"length":${validPngBytes.size},"hasMore":false,"truncated":false,
              "sha256":"${AtomicJsonFileSupport.sha256Hex(validPngBytes)}","dataBase64":"${Base64Codec.encode(validPngBytes)}"
            }
        """.trimIndent()
        val dailyWatchJson = """{"name":"daily-watch","evaluatedAtUtc":"2026-12-25T18:00:00Z","counts":{"totalAlerts":0,"critical":0,"warning":0,"info":0,"unreadableSources":0},"categories":[],"unreadableSources":[]}"""
        val nightlyJson = """{"name":"nightly","evaluatedAtUtc":"2026-12-25T18:00:00Z","fileExists":true,"isUnreadable":false,"counts":{"total":1,"green":0,"red":1,"stale":0,"running":0,"warnings":0},"rows":[{"repo":"fms-a","state":"red","redStreakHours":4.5,"failures":["testA"]}],"warnings":[]}"""
        val releasesJson = """{"name":"releases","ok":true,"readAtUtc":"2026-12-25T18:00:00Z","probed":false,"summary":"ok","repoCount":1,"repos":[{"key":"fms-a","currentRelease":"1.2","hasLedger":true,"channels":[{"kind":"play","text":"1.1","severity":1,"statusBadge":"behind"}]}]}"""
        val staleDetailJson = """{"ticketRef":"canon:CANONR-1001","expectedUpdatedAtUtc":"2026-12-25T17:00:00Z","actualUpdatedAtUtc":"2026-12-25T17:59:00Z"}"""
        val partialQuizJson = """{"shareKey":"k1","affectedTickets":["canon:CANONR-1010","alpha:ALPH-0001"],"allSucceeded":false,"message":"1 of 2 applied","results":[{"ticketRef":"canon:CANONR-1010","success":true,"targetStatus":"Approved","message":"ok"},{"ticketRef":"alpha:ALPH-0001","success":false,"targetStatus":"BlockQuestions","message":"busy"}]}"""
        val ownerDoneJson = """{"ticketRef":"canon:CANONR-1020","decision":"done","success":true,"targetStatus":"Approved","message":"ok"}"""
        val dtDecideJson = """{"ticketRef":"fms-a:FMSA-0050","decision":"fail","success":true,"targetStatus":"Broken","message":"ok","copiedAttachments":["fail.png"],"attachmentLinks":["![fail](fail.png)"]}"""

        transport.handler = { verb, _ ->
            when (verb) {
                "triage list" -> BridgeCommandOutcome.Done("r1", triageListJson, "ok")
                "ticket reader" -> BridgeCommandOutcome.Done("r2", readerJson, "ok")
                "ticket attachment" -> BridgeCommandOutcome.Done("r3", chunkJson, "ok")
                "report show" -> {
                    val name = transport.calls.last().second["name"]
                    val json = when (name) {
                        "daily-watch" -> dailyWatchJson
                        "nightly" -> nightlyJson
                        else -> releasesJson
                    }
                    BridgeCommandOutcome.Done("r4", json, "ok")
                }
                "approval decide" -> {
                    val wire = WireResponse(
                        commandResult = WireCommandResult(
                            requestId = "r5",
                            outcome = "refused",
                            exitCode = 1,
                            reason = "stale-approval",
                            data = staleDetailJson,
                        ),
                    )
                    BridgeAuthClassifier.toCommandOutcome(verb, wire, XmlAppText("values-ru"))
                }
                "quiz answer" -> {
                    val wire = WireResponse(
                        commandResult = WireCommandResult(
                            requestId = "r6",
                            outcome = "failed",
                            exitCode = 1,
                            reason = "1 of 2 applied",
                            data = partialQuizJson,
                        ),
                    )
                    BridgeAuthClassifier.toCommandOutcome(verb, wire, XmlAppText("values-ru"))
                }
                "owner-action decide" -> BridgeCommandOutcome.Done("r7", ownerDoneJson, "ok")
                "device-test decide" -> BridgeCommandOutcome.Done("r8", dtDecideJson, "ok")
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unknown-verb")
            }
        }

        assertTrue(repo.fetchTriageDeck() is TriageFetchResult.Live)
        assertTrue(repo.fetchTicketReader("canon", "CANONR-1001") is TriageFetchResult.Live)
        assertTrue(repo.fetchTicketAttachment("canon", "CANONR-1001", "shot.png") is TriageFetchResult.Live)
        assertTrue(repo.fetchReport(MobileReportKind.DAILY_WATCH) is TriageFetchResult.Live)
        assertTrue(repo.fetchReport(MobileReportKind.NIGHTLY) is TriageFetchResult.Live)
        assertTrue(repo.fetchReport(MobileReportKind.RELEASES) is TriageFetchResult.Live)

        val staleRes = repo.decideApproval(
            approvalTarget = "canon:CANONR-1001",
            decision = ApprovalDecisionKind.APPROVE,
            expectedUpdatedAtUtc = "2026-12-25T17:00:00Z",
        )
        assertTrue(staleRes is TriageDecisionResult.StaleConflict)
        val detail = (staleRes as TriageDecisionResult.StaleConflict).detail
        assertEquals("canon:CANONR-1001", detail.ticketRef)
        assertEquals("2026-12-25T17:59:00Z", detail.actualUpdatedAtUtc)

        val quizRes = repo.answerQuizQuestion("k1", "Fast")
        assertTrue(quizRes is TriageDecisionResult.Applied<QuizAnswerResponse>)
        val quizPayload = (quizRes as TriageDecisionResult.Applied<QuizAnswerResponse>).data
        assertFalse(quizPayload.allSucceeded)
        assertEquals(2, quizPayload.results.size)

        assertTrue(repo.decideOwnerAction("canon:CANONR-1020", com.sza.pqcontrol.triage.OwnerActionDecisionKind.DONE, observed = "done") is TriageDecisionResult.Applied)
        assertTrue(repo.decideDeviceTest("fms-a", "FMSA-0050", DeviceTestDecisionKind.FAIL, note = "bad", screenshotBytes = validPngBytes, screenshotName = "fail.png") is TriageDecisionResult.Applied)
    }

    @Test
    fun inlineVoiceDictationWiresAllTriageAndDeviceTestFieldsWithoutDuplicateTickets() = runTest {
        val clipsDir = File(tempFolder.root, "inline_clips")
        val captureQueue = AtomicFileOfflineCaptureQueueStore(File(tempFolder.root, "capture_queue.json"))
        val voiceController = VoiceCaptureController(
            appText = XmlAppText("values-ru"),
            recorder = IntegrationFakeRecorder(),
            stt = IntegrationFakeStt(isAvailable = true, transcriptToEmit = "Please tighten contrast."),
            clipsDirectory = clipsDir,
            deliveryCoordinator = VoiceTaskDeliveryCoordinator(appText = XmlAppText("values-ru"), queueStore = captureQueue),
            packetIdFactory = { "inline-tmp" },
        )
        val seam = object : InlineVoiceDictationSeam {
            override val isAvailable: Boolean = true
            override fun startDictation(
                request: InlineDictationRequest,
                onResult: (InlineDictationResult) -> Unit,
            ) {
                voiceController.openInlineDictation(
                    fieldLabel = request.fieldLabel,
                    existingText = request.existingText,
                    projectKey = request.projectKey,
                    ticketId = request.ticketId,
                    onTranscript = { text, langTag ->
                        onResult(InlineDictationResult.Transcript(text = text, languageTag = langTag))
                    },
                    onCancelled = { onResult(InlineDictationResult.Cancelled) },
                    onUnavailable = { reason, permissionDenied ->
                        onResult(InlineDictationResult.Unavailable(reason = reason, permissionDenied = permissionDenied))
                    },
                )
            }
        }

        val repo = TriageBridgeRepository(XmlAppText("values-ru"),
            transport = IntegrationFakeTriageTransport(),
            cacheStore = AtomicFileTriageAndReaderCacheStore(File(tempFolder.root, "cache.json")),
            deviceTestQueue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(tempFolder.root, "dt.json")),
        )
        val deckCtrl = TriageDeckController(XmlAppText("values-ru"), repository = repo, voiceDictationSeam = seam, initialOnline = true)
        val dtCtrl = DeviceTestSignOffController(
            appText = XmlAppText("values-ru"),
            repository = repo,
            deviceTestQueue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(tempFolder.root, "dt2.json")),
            voiceDictationSeam = seam,
            initialOnline = true,
        )

        val approval = SpecApprovalCard(repo = "canon", id = "CANONR-1100", ticketRef = "canon:CANONR-1100", title = "T")
        val ownerAction = OwnerActionCard(repo = "canon", id = "CANONR-1101", ticketRef = "canon:CANONR-1101", title = "O")
        val deviceTest = DeviceTestCard(repo = "fms-a", id = "FMSA-0100", ticketRef = "fms-a:FMSA-0100", title = "D", platform = "android")

        // 1. Request Changes
        deckCtrl.openRequestChangesSheet(approval)
        deckCtrl.updateRequestChangesText("Header")
        deckCtrl.startInlineDictation()
        voiceController.startRecording(hasMicrophoneHardware = true, hasRecordAudioPermission = true, isPermanentlyDenied = false)
        voiceController.finishRecording()
        assertTrue(voiceController.confirmInlineInsert())
        assertEquals("Header Please tighten contrast.", (deckCtrl.state.value.activeSheet as TriageSheetState.RequestChanges).feedbackText)

        // 2. Reject Reason
        deckCtrl.openRejectSheet(approval)
        deckCtrl.startInlineDictation()
        voiceController.startRecording(hasMicrophoneHardware = true, hasRecordAudioPermission = true, isPermanentlyDenied = false)
        voiceController.finishRecording()
        assertTrue(voiceController.confirmInlineInsert())
        assertEquals("Please tighten contrast.", (deckCtrl.state.value.activeSheet as TriageSheetState.RejectSpec).reasonText)

        // 3. Owner Action Observed
        deckCtrl.openOwnerActionDoneSheet(ownerAction)
        deckCtrl.startInlineDictation()
        voiceController.startRecording(hasMicrophoneHardware = true, hasRecordAudioPermission = true, isPermanentlyDenied = false)
        voiceController.finishRecording()
        assertTrue(voiceController.confirmInlineInsert())
        assertEquals("Please tighten contrast.", (deckCtrl.state.value.activeSheet as TriageSheetState.OwnerActionDone).observedText)

        // 4. Device Test Note
        dtCtrl.openSignOffSheet(deviceTest, DeviceTestDecisionKind.FAIL)
        dtCtrl.startInlineDictation()
        voiceController.startRecording(hasMicrophoneHardware = true, hasRecordAudioPermission = true, isPermanentlyDenied = false)
        voiceController.finishRecording()
        assertTrue(voiceController.confirmInlineInsert())
        assertEquals("Please tighten contrast.", dtCtrl.state.value.activeSheet?.noteText)

        // Zero duplicate tickets created and temp inline audio deleted.
        assertTrue(captureQueue.items.value.isEmpty())
        val leftover = clipsDir.listFiles().orEmpty()
        assertTrue(leftover.isEmpty())
    }

    @Test
    fun inlineVoiceDictationDegradesCleanlyWhenMicPermissionDenied() = runTest {
        val captureQueue = AtomicFileOfflineCaptureQueueStore(File(tempFolder.root, "capture_queue.json"))
        val voiceController = VoiceCaptureController(
            appText = XmlAppText("values-ru"),
            recorder = IntegrationFakeRecorder(),
            stt = IntegrationFakeStt(isAvailable = true, transcriptToEmit = "unused"),
            clipsDirectory = File(tempFolder.root, "clips"),
            deliveryCoordinator = VoiceTaskDeliveryCoordinator(appText = XmlAppText("values-ru"), queueStore = captureQueue),
        )
        val seam = object : InlineVoiceDictationSeam {
            override val isAvailable: Boolean = true
            override fun startDictation(
                request: InlineDictationRequest,
                onResult: (InlineDictationResult) -> Unit,
            ) {
                voiceController.openInlineDictation(
                    fieldLabel = request.fieldLabel,
                    existingText = request.existingText,
                    projectKey = request.projectKey,
                    ticketId = request.ticketId,
                    onTranscript = { text, langTag ->
                        onResult(InlineDictationResult.Transcript(text = text, languageTag = langTag))
                    },
                    onCancelled = { onResult(InlineDictationResult.Cancelled) },
                    onUnavailable = { reason, permissionDenied ->
                        onResult(InlineDictationResult.Unavailable(reason = reason, permissionDenied = permissionDenied))
                    },
                )
            }
        }
        val repo = TriageBridgeRepository(XmlAppText("values-ru"),
            transport = IntegrationFakeTriageTransport(),
            cacheStore = AtomicFileTriageAndReaderCacheStore(File(tempFolder.root, "cache.json")),
            deviceTestQueue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(tempFolder.root, "dt.json")),
        )
        val deckCtrl = TriageDeckController(XmlAppText("values-ru"), repository = repo, voiceDictationSeam = seam, initialOnline = true)
        val dtCtrl = DeviceTestSignOffController(
            appText = XmlAppText("values-ru"),
            repository = repo,
            deviceTestQueue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(tempFolder.root, "dt2.json")),
            voiceDictationSeam = seam,
            initialOnline = true,
        )

        // Transient permission denial on triage sheet.
        deckCtrl.openRequestChangesSheet(SpecApprovalCard(repo = "canon", id = "CANONR-1200", ticketRef = "canon:CANONR-1200", title = "T"))
        deckCtrl.startInlineDictation()
        voiceController.startRecording(hasMicrophoneHardware = true, hasRecordAudioPermission = false, isPermanentlyDenied = false)
        voiceController.onPermissionResult(granted = false, isPermanentlyDenied = false)
        assertTrue(voiceController.state.value.permissionGuidance?.typedCaptureRemainsAvailable == true)
        val triageSheet = deckCtrl.state.value.activeSheet as TriageSheetState.RequestChanges
        assertNotNull(triageSheet.dictationMessage)
        voiceController.dismissSheet()
        deckCtrl.updateRequestChangesText("Typed remark still works.")
        assertEquals("Typed remark still works.", (deckCtrl.state.value.activeSheet as TriageSheetState.RequestChanges).feedbackText)

        // Permanent permission denial on device-test sheet.
        dtCtrl.openSignOffSheet(DeviceTestCard(repo = "fms-a", id = "FMSA-0200", ticketRef = "fms-a:FMSA-0200", title = "D", platform = "android"), DeviceTestDecisionKind.FAIL)
        dtCtrl.startInlineDictation()
        voiceController.startRecording(hasMicrophoneHardware = true, hasRecordAudioPermission = false, isPermanentlyDenied = true)
        assertTrue(voiceController.state.value.permissionGuidance?.showOpenAppSettings == true)
        assertNotNull(dtCtrl.state.value.activeSheet?.dictationMessage)
        assertTrue(captureQueue.items.value.isEmpty())
    }

    @Test
    fun offlineDeviceTestQueueAutoFlushesOnBridgeReconnectAndClearsQueuedBadge() = runTest {
        val transport = IntegrationFakeTriageTransport(
            initialState = ConnectionState.Offline(null, OfflineReason.NO_NETWORK, "Offline"),
        )
        transport.handler = { verb, _ ->
            if (verb == "device-test decide") {
                BridgeCommandOutcome.Done(
                    "dt-1",
                    """{"ticketRef":"fms-a:FMSA-0300","decision":"fail","success":true,"targetStatus":"Broken","message":"ok","copiedAttachments":["fail.png"],"attachmentLinks":[]}""",
                    "ok",
                )
            } else {
                BridgeCommandOutcome.BridgeError("failed", 1, "unexpected")
            }
        }
        val dtQueue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(tempFolder.root, "dt_queue.json"))
        val repo = TriageBridgeRepository(XmlAppText("values-ru"),
            transport = transport,
            cacheStore = AtomicFileTriageAndReaderCacheStore(File(tempFolder.root, "cache.json")),
            deviceTestQueue = dtQueue,
            clockMs = { 10_000L },
        )
        val dtCtrl = DeviceTestSignOffController(repo, dtQueue, appText = XmlAppText("values-ru"), initialOnline = false)
        val flushJob = repo.observeReconnectAndFlush(this)

        dtCtrl.openSignOffSheet(
            card = DeviceTestCard(repo = "fms-a", id = "FMSA-0300", ticketRef = "fms-a:FMSA-0300", title = "Test", platform = "android"),
            decision = DeviceTestDecisionKind.FAIL,
            prefilledNote = "Button clipped",
            prefilledScreenshotBytes = validPngBytes,
            prefilledScreenshotName = "fail.png",
        )
        val queued = dtCtrl.submitSignOff()
        assertTrue(queued is TriageDecisionResult.QueuedOffline)
        assertEquals(1, dtQueue.items.value.size)

        // Transition Offline -> Connected triggers auto-flush.
        transport.stateFlow.value = ConnectionState.Connected(EndpointKind.WAN, "198.51.100.1", 8443, 12_000L)
        advanceUntilIdle()

        assertTrue(dtQueue.pendingForFlush().isEmpty())
        assertEquals(DeviceTestQueueState.SENT, dtQueue.items.value.single().state)
        val dtCalls = transport.calls.filter { it.first == "device-test decide" }
        assertEquals(1, dtCalls.size)
        assertEquals(Base64Codec.encode(validPngBytes), dtCalls[0].second["screenshot-base64"])

        dtCtrl.updateQueuedItems(dtQueue.items.value)
        assertEquals(0, dtCtrl.state.value.queuedPendingCount)
        flushJob.cancel()
    }

    @Test
    fun triageDeckReaderAndDeviceTestsIntegrateEndToEndWithZeroBatchApprovals() = runTest {
        val transport = IntegrationFakeTriageTransport()
        transport.handler = { verb, args ->
            when (verb) {
                "triage list" -> BridgeCommandOutcome.Done(
                    "t1",
                    """{"capturedAtUtc":"2026-12-25T18:00:00Z","counts":{"approvals":1,"questions":0,"questionTickets":0,"ownerActions":0,"deferredOwnerActions":0,"deviceTests":1,"externalWaits":0,"stalledTickets":0,"totalWaiting":2},"approvals":[{"repo":"canon","id":"CANONR-1300","ticketRef":"canon:CANONR-1300","title":"Approve Me","whatItIs":"W","whoNeedsIt":"Who","whatUserWillSee":"See","notIncluded":"No","sizeAndRisk":"Low","openChoices":"None","freesCount":1}],"questions":[],"ownerActions":[],"deviceTests":[{"repo":"fms-a","id":"FMSA-0400","ticketRef":"fms-a:FMSA-0400","title":"Phone Check","platform":"android","deviceChecks":["Tap Pass"],"freesCount":1}]}""",
                    "ok",
                )
                "ticket reader" -> BridgeCommandOutcome.Done(
                    "t2",
                    """{"project":"${args["project"]}","id":"${args["id"]}","title":"Approve Me","status":"BlockQuestions","content":"# Approve Me\n\nDetails.","attachments":[],"timeline":{"totalPasses":0,"shownPasses":0,"entries":[]}}""",
                    "ok",
                )
                "report show" -> BridgeCommandOutcome.Done(
                    "t3",
                    """{"name":"nightly","evaluatedAtUtc":"2026-12-25T18:00:00Z","fileExists":true,"isUnreadable":false,"counts":{"total":1,"green":1,"red":0,"stale":0,"running":0,"warnings":0},"rows":[{"repo":"fms-a","state":"green"}],"warnings":[]}""",
                    "ok",
                )
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected-$verb")
            }
        }
        val cache = AtomicFileTriageAndReaderCacheStore(File(tempFolder.root, "cache.json"))
        val dtQueue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(tempFolder.root, "dt.json"))
        val repo = TriageBridgeRepository(XmlAppText("values-ru"), transport, cache, dtQueue)
        val deckCtrl = TriageDeckController(XmlAppText("values-ru"), repo, initialOnline = true)
        val specCtrl = SpecReaderController(XmlAppText("values-ru"), repo, initialOnline = true)
        val reportCtrl = MobileReportReaderController(XmlAppText("values-ru"), repo, initialOnline = true)

        deckCtrl.refresh()
        assertEquals(1, deckCtrl.state.value.filteredSnapshot.approvals.size)
        specCtrl.openTicket("canon", "CANONR-1300")
        assertEquals("Approve Me", specCtrl.state.value.parsedSpec?.title)
        reportCtrl.selectKind(MobileReportKind.NIGHTLY)
        assertNotNull(reportCtrl.state.value.currentParsedReport)

        // Disconnect: cached reads still work, strategic approvals are strictly refused offline.
        transport.stateFlow.value = ConnectionState.Offline(null, OfflineReason.NO_NETWORK, "Offline")
        deckCtrl.setOnlineState(false)
        specCtrl.setOnlineState(false)
        reportCtrl.setOnlineState(false)

        val approvalCard = deckCtrl.state.value.filteredSnapshot.approvals.first()
        deckCtrl.requestApprove(approvalCard)
        assertFalse(deckCtrl.state.value.activeSheet is TriageSheetState.ApproveConfirm)

        specCtrl.openTicket("canon", "CANONR-1300")
        assertTrue(specCtrl.state.value.isFromCache)
        reportCtrl.refreshCurrent()
        assertTrue(reportCtrl.state.value.isCurrentFromCache)
    }

    @Test
    fun viewModelWiresOnlineCaptureFlushShareTriageRefreshAndSnapshotSync() {
        val candidates = listOf(
            File("src/main/java/com/sza/pqcontrol/ui/PqControlViewModel.kt"),
            File("app/src/main/java/com/sza/pqcontrol/ui/PqControlViewModel.kt"),
        )
        val vmFile = candidates.firstOrNull { it.isFile }
            ?: error("PqControlViewModel.kt not found from ${File(".").absolutePath}")
        val src = vmFile.readText(Charsets.UTF_8)
        assertTrue(src.contains("manager.flushPendingCapturesNow()"))
        assertTrue(src.contains("formatQueuedCaptureStatus(packetId, fallbackMsg)"))
        assertTrue(src.contains("deviceTestSignOffController.state.value.allCards.isEmpty()"))
        assertTrue(src.contains("bridgeManager?.refreshSnapshotNow()"))
        assertTrue(src.contains("bridgeManager?.onTriageDeckJsonReceived"))
        assertTrue(src.contains("triageDeckController.applyCachedSnapshotIfEmpty(cached)"))
    }

    @Test
    fun triageDeckCacheHydratesFromRawBridgeSnapshotWithoutRefetch() = runTest {
        val transport = IntegrationFakeTriageTransport()
        val cache = AtomicFileTriageAndReaderCacheStore(File(tempFolder.root, "hydrate_cache.json"))
        val dtQueue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(tempFolder.root, "hydrate_dt.json"))
        val repo = TriageBridgeRepository(XmlAppText("values-ru"), transport, cache, dtQueue, clockMs = { 9_000L })
        val deckCtrl = TriageDeckController(XmlAppText("values-ru"), repo, initialOnline = true)
        val dtCtrl = DeviceTestSignOffController(repo, dtQueue, appText = XmlAppText("values-ru"), initialOnline = true)

        val rawTriageJson = """
            {
              "capturedAtUtc": "2026-12-26T18:00:00Z",
              "project": "",
              "platform": "all",
              "truncated": false,
              "counts": {"approvals":1,"questions":0,"questionTickets":0,"ownerActions":0,"deferredOwnerActions":0,"deviceTests":1,"externalWaits":0,"stalledTickets":0,"totalWaiting":2},
              "approvals": [{"repo":"pq-sandbox","id":"PQSBX1-0020","ticketRef":"pq-sandbox:PQSBX1-0020","title":"Preview dark theme","updatedAtUtc":"2026-12-26T18:00:00Z","freesCount":0}],
              "questions": [],
              "ownerActions": [],
              "deviceTests": [{"repo":"pq-sandbox","id":"PQSBX1-0024","ticketRef":"pq-sandbox:PQSBX1-0024","title":"Dark contrast","platform":"android","deviceChecks":["Verify contrast"],"freesCount":0}]
            }
        """.trimIndent()

        // Simulate BridgeConnectionManager.onTriageDeckJsonReceived firing after initial connect sync.
        val cached = repo.cacheRawTriageDeckJson(rawTriageJson)
        assertNotNull(cached)
        deckCtrl.applyCachedSnapshotIfEmpty(cached!!)
        dtCtrl.updateCards(cached.deviceTests)

        assertNotNull(repo.cachedTriageDeck())
        assertEquals(1, deckCtrl.state.value.filteredSnapshot.approvals.size)
        assertEquals("PQSBX1-0020", deckCtrl.state.value.filteredSnapshot.approvals.first().id)
        assertEquals(1, dtCtrl.state.value.allCards.size)
        assertEquals("PQSBX1-0024", dtCtrl.state.value.allCards.first().id)
        // Zero extra bridge commands were needed to populate the triage deck and device-test cards.
        assertTrue(transport.calls.isEmpty())
    }
}
