package com.sza.pqcontrol

import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.data.queue.CaptureDeliveryResult
import com.sza.pqcontrol.data.queue.CaptureTransport
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.CaptureDeliveryState
import com.sza.pqcontrol.domain.model.OfflineCaptureQueueItem
import com.sza.pqcontrol.domain.voice.RecordedAudioClip
import com.sza.pqcontrol.domain.voice.SpeechTranscriptionEngine
import com.sza.pqcontrol.domain.voice.VoiceAudioRecorderEngine
import com.sza.pqcontrol.domain.voice.VoiceCaptureController
import com.sza.pqcontrol.domain.voice.VoiceDeliveryConfirmationPresenter
import com.sza.pqcontrol.domain.voice.VoiceDeliveryTapTarget
import com.sza.pqcontrol.domain.voice.VoiceEntryIntentContract
import com.sza.pqcontrol.domain.voice.VoiceEntrySource
import com.sza.pqcontrol.domain.voice.VoiceLanguage
import com.sza.pqcontrol.domain.voice.VoiceRecorderPhase
import com.sza.pqcontrol.domain.voice.VoiceSubmissionOutcome
import com.sza.pqcontrol.domain.voice.VoiceTaskDeliveryCoordinator
import com.sza.pqcontrol.domain.voice.VoiceTaskType
import com.sza.pqcontrol.domain.voice.VoiceUndoWindowConfig
import com.sza.pqcontrol.domain.voice.VoiceUndoWindowMachine
import com.sza.pqcontrol.domain.voice.VoiceUndoWindowState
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

private class QuickEntryFakeRecorder : VoiceAudioRecorderEngine {
    var activeFile: File? = null
    val bytes = "fake-widget-m4a-audio".toByteArray(Charsets.UTF_8)

    override fun start(outputFile: File) {
        activeFile = outputFile
        outputFile.parentFile?.mkdirs()
        outputFile.writeBytes(bytes)
    }

    override fun pause() {}
    override fun resume() {}

    override fun stop(): RecordedAudioClip {
        val f = activeFile ?: error("Recorder not started")
        activeFile = null
        return RecordedAudioClip(
            filePath = f.absolutePath,
            fileName = f.name,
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

    override fun readAmplitude(): Int = 4096
}

private class QuickEntryFakeStt : SpeechTranscriptionEngine {
    override val isAvailable: Boolean = true
    private var finalCb: ((String) -> Unit)? = null

    override fun start(
        language: VoiceLanguage,
        preferOffline: Boolean,
        onPartial: (String) -> Unit,
        onFinal: (String) -> Unit,
        onError: (String) -> Unit,
    ) {
        finalCb = onFinal
    }

    fun emitFinal(text: String) {
        finalCb?.invoke(text)
    }

    override fun stop() {}
    override fun cancel() {}
}

class VoiceEntryPointsAndUndoWindowTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun undoWindowCountsDownToAutoSendAndRespectsConfigurableDuration() {
        assertEquals(0, VoiceUndoWindowConfig.clampSeconds(-3))
        assertEquals(15, VoiceUndoWindowConfig.clampSeconds(99))
        assertEquals(5, VoiceUndoWindowConfig.DEFAULT_SECONDS)

        // Duration 0 bypasses countdown into PausedForEdit (review flow).
        val zeroState = VoiceUndoWindowMachine.start(
            durationSeconds = 0,
            nowEpochMs = 1_000L,
            previewText = "Fix export bug",
            isVoiceOnly = false,
            suggestedProjectKey = "fms-a",
            taskType = VoiceTaskType.BUG,
            entrySource = VoiceEntrySource.WIDGET,
        )
        assertTrue(zeroState is VoiceUndoWindowState.PausedForEdit)

        var state = VoiceUndoWindowMachine.start(
            durationSeconds = 3,
            nowEpochMs = 10_000L,
            previewText = "Check login timeout",
            isVoiceOnly = false,
            suggestedProjectKey = "fms-win",
            taskType = VoiceTaskType.FEATURE,
            entrySource = VoiceEntrySource.WIDGET,
        )
        assertTrue(state is VoiceUndoWindowState.CountingDown)
        assertEquals(3, (state as VoiceUndoWindowState.CountingDown).remainingSeconds)

        state = VoiceUndoWindowMachine.tick(state, 11_500L)
        val mid = state as VoiceUndoWindowState.CountingDown
        assertEquals(2, mid.remainingSeconds)
        assertEquals(1_500L, mid.remainingMs)
        assertTrue(mid.progressFraction in 0.45f..0.55f)

        state = VoiceUndoWindowMachine.tick(state, 13_000L)
        assertTrue(state is VoiceUndoWindowState.ReadyToSend)
        assertFalse((state as VoiceUndoWindowState.ReadyToSend).triggeredImmediately)
    }

    @Test
    fun undoCancelsPendingSendDeletesClipAndPreventsTicketCreation() = runTest {
        var now = 2_000L
        val recorder = QuickEntryFakeRecorder()
        val stt = QuickEntryFakeStt()
        val queueFile = File(tempFolder.root, "queue.json")
        val queueStore = AtomicFileOfflineCaptureQueueStore(queueFile)
        val coordinator = VoiceTaskDeliveryCoordinator(appText = XmlAppText("values-ru"), queueStore = queueStore)
        val controller = VoiceCaptureController(
            appText = XmlAppText("values-ru"),
            recorder = recorder,
            stt = stt,
            clipsDirectory = File(tempFolder.root, "clips"),
            deliveryCoordinator = coordinator,
            clockMs = { now },
            packetIdFactory = { "voice-undo-01" },
        )

        controller.openQuickVoiceEntry(
            source = VoiceEntrySource.WIDGET,
            undoWindowSeconds = 5,
            instantSendEnabled = true,
        )
        controller.startRecording(hasMicrophoneHardware = true, hasRecordAudioPermission = true, isPermanentlyDenied = false)
        stt.emitFinal("Accidental tap note")
        controller.finishRecording()

        assertEquals(VoiceRecorderPhase.UNDO_COUNTDOWN, controller.state.value.phase)
        val clipPath = controller.state.value.recordedClip?.filePath
        assertNotNull(clipPath)
        assertTrue(File(clipPath!!).exists())

        now = 3_500L
        assertFalse(controller.tickUndoWindow())
        controller.undoPendingSend()

        assertFalse(controller.state.value.isOpen)
        assertNull(controller.state.value.recordedClip)
        assertFalse(File(clipPath).exists())
        assertTrue(controller.state.value.undoWindowState is VoiceUndoWindowState.CancelledByUndo)
        assertEquals("Голосовая задача отменена.", controller.state.value.lastDeliverySummary)
        assertTrue(queueStore.items.value.isEmpty())
    }

    @Test
    fun editPausesUndoCountdownPreservesAudioAndSwitchesToReview() {
        val now = 5_000L
        val recorder = QuickEntryFakeRecorder()
        val stt = QuickEntryFakeStt()
        val controller = VoiceCaptureController(
            appText = XmlAppText("values-ru"),
            recorder = recorder,
            stt = stt,
            clipsDirectory = File(tempFolder.root, "clips"),
            clockMs = { now },
            packetIdFactory = { "voice-edit-01" },
        )

        controller.openQuickVoiceEntry(
            source = VoiceEntrySource.QUICK_SETTINGS_TILE,
            undoWindowSeconds = 5,
            instantSendEnabled = true,
        )
        controller.startRecording(hasMicrophoneHardware = true, hasRecordAudioPermission = true, isPermanentlyDenied = false)
        stt.emitFinal("Fix typo on home banner")
        controller.finishRecording()
        assertEquals(VoiceRecorderPhase.UNDO_COUNTDOWN, controller.state.value.phase)

        val clipPath = controller.state.value.recordedClip?.filePath
        assertNotNull(clipPath)

        controller.pauseUndoForEdit()
        val afterEdit = controller.state.value
        assertEquals(VoiceRecorderPhase.REVIEW, afterEdit.phase)
        assertFalse(afterEdit.instantSendEnabled)
        assertTrue(afterEdit.undoWindowState is VoiceUndoWindowState.PausedForEdit)
        assertTrue(File(clipPath!!).exists())
        assertEquals("Fix typo on home banner", afterEdit.editableText)
    }

    @Test
    fun sendNowCommitsImmediatelyWithoutWaitingForCountdown() = runTest {
        var now = 8_000L
        val recorder = QuickEntryFakeRecorder()
        val stt = QuickEntryFakeStt()
        val queueStore = AtomicFileOfflineCaptureQueueStore(File(tempFolder.root, "queue.json"))
        val transport = object : CaptureTransport {
            override suspend fun deliver(item: OfflineCaptureQueueItem): CaptureDeliveryResult =
                CaptureDeliveryResult.Filed(listOf("FMSA-0421"))
        }
        val coordinator = VoiceTaskDeliveryCoordinator(
            appText = XmlAppText("values-ru"),
            queueStore = queueStore,
            directTransport = transport,
            clockMs = { now },
            packetIdFactory = { "voice-sendnow-01" },
        )
        val controller = VoiceCaptureController(
            appText = XmlAppText("values-ru"),
            recorder = recorder,
            stt = stt,
            clipsDirectory = File(tempFolder.root, "clips"),
            deliveryCoordinator = coordinator,
            clockMs = { now },
            packetIdFactory = { "voice-sendnow-01" },
        )

        controller.openQuickVoiceEntry(
            source = VoiceEntrySource.SHORTCUT,
            undoWindowSeconds = 5,
            instantSendEnabled = true,
            preselectedProject = "fms-a",
        )
        controller.startRecording(hasMicrophoneHardware = true, hasRecordAudioPermission = true, isPermanentlyDenied = false)
        stt.emitFinal("Add dark theme border fix")
        controller.finishRecording()

        assertTrue(controller.triggerSendNowFromUndo())
        val ready = controller.state.value.undoWindowState as VoiceUndoWindowState.ReadyToSend
        assertTrue(ready.triggeredImmediately)

        val outcome = controller.submitVoiceTask(senderDeviceName = "Pixel", isOnline = true)
        assertNotNull(outcome)
        assertEquals(CaptureDeliveryState.FILED, outcome!!.state)
        assertEquals("Создан тикет fms-a:FMSA-0421", controller.state.value.lastDeliveryConfirmation?.headline)
    }

    @Test
    fun widgetShortcutAndTileIntentsRouteToInstantAutoStartCapture() {
        for (source in listOf(
            VoiceEntrySource.WIDGET,
            VoiceEntrySource.SHORTCUT,
            VoiceEntrySource.QUICK_SETTINGS_TILE,
        )) {
            val extras = VoiceEntryIntentContract.buildQuickCaptureExtras(
                source = source,
                autoStart = true,
                instantSend = true,
                projectKey = "canon",
            )
            val parsed = VoiceEntryIntentContract.parseQuickCaptureLaunch(
                action = VoiceEntryIntentContract.ACTION_QUICK_VOICE_CAPTURE,
                extras = extras,
            )
            assertNotNull(parsed)
            assertEquals(source, parsed!!.source)
            assertTrue(parsed.autoStartRecording)
            assertTrue(parsed.useInstantSendUndoWindow)
            assertEquals("canon", parsed.preselectedProject)
        }

        assertNull(
            VoiceEntryIntentContract.parseQuickCaptureLaunch(
                action = "com.sza.pqcontrol.action.UNRELATED",
                extras = emptyMap(),
            ),
        )
    }

    @Test
    fun deliveryConfirmationPresentsOnlineTicketAndOfflineQueueWithTapTargets() {
        val onlineOutcome = VoiceSubmissionOutcome(
            packetId = "voice-online-01",
            state = CaptureDeliveryState.FILED,
            assignedTicketIds = listOf("FMSA-0999"),
            statusLabel = "Оформлен тикет",
            summaryMessage = "Создан тикет FMSA-0999",
            exportedToDriveSpool = false,
        )
        val onlineConfirm = VoiceDeliveryConfirmationPresenter.fromOutcome(
            appText = XmlAppText("values-ru"),
            outcome = onlineOutcome,
            projectKey = "fms-a",
            createdAtEpochMs = 100L,
        )
        assertEquals("Создан тикет fms-a:FMSA-0999", onlineConfirm.headline)
        assertEquals("Открыть тикет", onlineConfirm.actionLabel)
        assertTrue(onlineConfirm.isOnlineSuccess)
        assertTrue(onlineConfirm.tapTarget is VoiceDeliveryTapTarget.OpenTicket)
        val ticketTarget = onlineConfirm.tapTarget as VoiceDeliveryTapTarget.OpenTicket
        assertEquals("fms-a", ticketTarget.projectKey)
        assertEquals("FMSA-0999", ticketTarget.ticketId)

        val onlineExtras = VoiceEntryIntentContract.buildDeliveryExtras(ticketTarget)
        assertEquals(
            ticketTarget,
            VoiceEntryIntentContract.parseDeliveryTapTarget(VoiceEntryIntentContract.ACTION_OPEN_VOICE_DELIVERY, onlineExtras),
        )

        val offlineOutcome = VoiceSubmissionOutcome(
            packetId = "voice-offline-02",
            state = CaptureDeliveryState.QUEUED,
            assignedTicketIds = emptyList(),
            statusLabel = "В очереди",
            summaryMessage = "В офлайн-очереди",
            exportedToDriveSpool = true,
        )
        val offlineConfirm = VoiceDeliveryConfirmationPresenter.fromOutcome(
            appText = XmlAppText("values-ru"),
            outcome = offlineOutcome,
            projectKey = "fms-a",
            createdAtEpochMs = 200L,
        )
        assertEquals("В офлайн-очереди - доставится автоматически", offlineConfirm.headline)
        assertEquals("Статус доставки", offlineConfirm.actionLabel)
        assertFalse(offlineConfirm.isOnlineSuccess)
        assertTrue(offlineConfirm.tapTarget is VoiceDeliveryTapTarget.OpenDeliveryStatusList)
        val statusTarget = offlineConfirm.tapTarget as VoiceDeliveryTapTarget.OpenDeliveryStatusList
        assertEquals("voice-offline-02", statusTarget.packetId)

        val offlineExtras = VoiceEntryIntentContract.buildDeliveryExtras(statusTarget)
        assertEquals(
            statusTarget,
            VoiceEntryIntentContract.parseDeliveryTapTarget(VoiceEntryIntentContract.ACTION_OPEN_VOICE_DELIVERY, offlineExtras),
        )
    }
}
