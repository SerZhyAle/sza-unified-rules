package com.sza.pqcontrol

import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.voice.RecordedAudioClip
import com.sza.pqcontrol.domain.voice.SpeechTranscriptionEngine
import com.sza.pqcontrol.domain.voice.VoiceAmplitudeNormalizer
import com.sza.pqcontrol.domain.voice.VoiceAudioRecorderEngine
import com.sza.pqcontrol.domain.voice.VoiceCaptureController
import com.sza.pqcontrol.domain.voice.VoiceElapsedTimerFormatter
import com.sza.pqcontrol.domain.voice.VoiceLanguage
import com.sza.pqcontrol.domain.voice.VoicePermissionDecision
import com.sza.pqcontrol.domain.voice.VoicePermissionPolicy
import com.sza.pqcontrol.domain.voice.VoicePermissionTrigger
import com.sza.pqcontrol.domain.voice.VoiceRecorderPhase
import com.sza.pqcontrol.domain.voice.VoiceTaskDeliveryCoordinator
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

private class FakeVoiceAudioRecorder : VoiceAudioRecorderEngine {
    var activeFile: File? = null
    var paused: Boolean = false
    var cancelled: Boolean = false
    var amplitudeToReturn: Int = 0
    var payloadBytes: ByteArray = "fake-m4a-aac-audio".toByteArray(Charsets.UTF_8)

    override fun start(outputFile: File) {
        activeFile = outputFile
        paused = false
        cancelled = false
        outputFile.parentFile?.mkdirs()
        outputFile.writeBytes(payloadBytes)
    }

    override fun pause() {
        paused = true
    }

    override fun resume() {
        paused = false
    }

    override fun stop(): RecordedAudioClip {
        val file = activeFile ?: error("Not started")
        activeFile = null
        return RecordedAudioClip(
            filePath = file.absolutePath,
            fileName = file.name,
            mimeType = "audio/mp4",
            durationMs = 2_700L,
            sizeBytes = payloadBytes.size.toLong(),
            sha256 = AtomicJsonFileSupport.sha256Hex(payloadBytes),
        )
    }

    override fun cancel() {
        cancelled = true
        activeFile?.delete()
        activeFile = null
    }

    override fun readAmplitude(): Int = amplitudeToReturn
}

private class FakeSpeechTranscriptionEngine(
    override var isAvailable: Boolean = true,
) : SpeechTranscriptionEngine {
    var lastLanguage: VoiceLanguage? = null
    var lastPreferOffline: Boolean? = null
    var partialCb: ((String) -> Unit)? = null
    var finalCb: ((String) -> Unit)? = null
    var errorCb: ((String) -> Unit)? = null
    var stopped: Boolean = false
    var cancelled: Boolean = false

    override fun start(
        language: VoiceLanguage,
        preferOffline: Boolean,
        onPartial: (String) -> Unit,
        onFinal: (String) -> Unit,
        onError: (String) -> Unit,
    ) {
        lastLanguage = language
        lastPreferOffline = preferOffline
        partialCb = onPartial
        finalCb = onFinal
        errorCb = onError
        stopped = false
        cancelled = false
    }

    override fun stop() {
        stopped = true
    }

    override fun cancel() {
        cancelled = true
    }
}

class VoiceCaptureAndPermissionTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun recordingLifecycleSupportsPauseResumeAndCancelCleanup() {
        var now = 1_000L
        val recorder = FakeVoiceAudioRecorder()
        val stt = FakeSpeechTranscriptionEngine()
        val clipsDir = File(tempFolder.root, "clips")
        val controller = VoiceCaptureController(
            appText = XmlAppText("values-ru"),
            recorder = recorder,
            stt = stt,
            clipsDirectory = clipsDir,
            clockMs = { now },
            packetIdFactory = { "voice-lifecycle-01" },
        )

        controller.openTaskCapture("fms-a")
        controller.selectLanguage(VoiceLanguage.RUSSIAN)
        val decision = controller.startRecording(
            hasMicrophoneHardware = true,
            hasRecordAudioPermission = true,
            isPermanentlyDenied = false,
        )
        assertEquals(VoicePermissionDecision.Proceed, decision)
        assertEquals(VoiceRecorderPhase.RECORDING, controller.state.value.phase)
        assertEquals(VoiceLanguage.RUSSIAN, stt.lastLanguage)
        assertEquals(true, stt.lastPreferOffline)

        recorder.amplitudeToReturn = 8192
        now = 2_500L
        controller.pollMeterTick()
        assertTrue(controller.state.value.amplitude > 0.4f)
        assertEquals(1_500L, controller.state.value.elapsedMs)

        controller.pauseRecording()
        assertEquals(VoiceRecorderPhase.PAUSED, controller.state.value.phase)
        assertTrue(recorder.paused)

        now = 5_000L
        controller.pollMeterTick()
        assertEquals(1_500L, controller.state.value.elapsedMs)

        controller.resumeRecording()
        assertEquals(VoiceRecorderPhase.RECORDING, controller.state.value.phase)
        assertFalse(recorder.paused)

        now = 6_200L
        controller.finishRecording()
        assertEquals(VoiceRecorderPhase.REVIEW, controller.state.value.phase)
        assertEquals(2_700L, controller.state.value.elapsedMs)
        assertNotNull(controller.state.value.recordedClip)

        val clipPath = controller.state.value.recordedClip!!.filePath
        controller.cancelRecording()
        assertFalse(controller.state.value.isOpen)
        assertFalse(File(clipPath).exists())
    }

    @Test
    fun amplitudeNormalizerAndElapsedTimerFormatCleanly() {
        assertEquals(0f, VoiceAmplitudeNormalizer.normalize(0), 0.0001f)
        assertEquals(0f, VoiceAmplitudeNormalizer.normalize(-50), 0.0001f)
        assertEquals(1f, VoiceAmplitudeNormalizer.normalize(32767), 0.0001f)
        assertEquals(1f, VoiceAmplitudeNormalizer.normalize(99999), 0.0001f)
        assertEquals("00:00", VoiceElapsedTimerFormatter.format(0L))
        assertEquals("01:05", VoiceElapsedTimerFormatter.format(65_000L))
    }

    @Test
    fun languageSelectorPassesAllFourModesAndPreservesSpokenWordingVerbatim() {
        val recorder = FakeVoiceAudioRecorder()
        val stt = FakeSpeechTranscriptionEngine()
        val controller = VoiceCaptureController(
            appText = XmlAppText("values-ru"),
            recorder = recorder,
            stt = stt,
            clipsDirectory = File(tempFolder.root, "clips"),
            packetIdFactory = { "voice-lang-01" },
        )
        val verbatim = "Сломался фильтр в fms-a, срочно пофиксить crash на старте!"
        val expectedLabels = mapOf(
            VoiceLanguage.AUTO to "Авто",
            VoiceLanguage.RUSSIAN to "Русский",
            VoiceLanguage.UKRAINIAN to "Украинский",
            VoiceLanguage.ENGLISH to "Английский",
        )
        for (lang in VoiceLanguage.entries) {
            assertEquals(expectedLabels[lang], XmlAppText("values-ru").get(lang.labelRes))
            controller.openTaskCapture()
            controller.selectLanguage(lang)
            controller.startRecording(
                hasMicrophoneHardware = true,
                hasRecordAudioPermission = true,
                isPermanentlyDenied = false,
            )
            assertEquals(lang, stt.lastLanguage)
            stt.finalCb?.invoke(verbatim)
            controller.finishRecording()
            assertEquals(verbatim, controller.state.value.editableText)
            assertFalse(controller.state.value.isVoiceOnlyFallback)
            controller.cancelRecording()
        }
    }

    @Test
    fun offlineSttUnavailableFallsBackToVoiceOnlyPacketWithoutLosingRecording() = runTest {
        val recorder = FakeVoiceAudioRecorder()
        val stt = FakeSpeechTranscriptionEngine(isAvailable = false)
        val queue = AtomicFileOfflineCaptureQueueStore(File(tempFolder.root, "queue.json"))
        val coordinator = VoiceTaskDeliveryCoordinator(
            appText = XmlAppText("values-ru"),
            queueStore = queue,
            packetIdFactory = { "voice-only-01" },
        )
        val controller = VoiceCaptureController(
            appText = XmlAppText("values-ru"),
            recorder = recorder,
            stt = stt,
            clipsDirectory = File(tempFolder.root, "clips"),
            deliveryCoordinator = coordinator,
            packetIdFactory = { "voice-only-01" },
        )

        controller.openTaskCapture()
        controller.startRecording(
            hasMicrophoneHardware = true,
            hasRecordAudioPermission = true,
            isPermanentlyDenied = false,
        )
        controller.finishRecording()
        assertTrue(controller.state.value.isVoiceOnlyFallback)
        assertTrue(controller.state.value.sttWarning?.contains("Распознавание речи") == true)
        assertNotNull(controller.state.value.recordedClip)
        assertTrue(File(controller.state.value.recordedClip!!.filePath).isFile)

        val outcome = controller.submitVoiceTask(
            senderDeviceName = "Pixel 9",
            isOnline = false,
        )
        assertNotNull(outcome)
        assertTrue(outcome!!.summaryMessage.contains("офлайн-очереди"))
        assertEquals(1, queue.items.value.size)
        val saved = queue.items.value.single()
        assertNull(saved.manifest.text)
        assertEquals("voice", saved.manifest.files.single().role)
        assertEquals("audio/mp4", saved.manifest.files.single().mimeType)
    }

    @Test
    fun runtimePermissionPolicyNeverRequestsAtLaunchAndKeepsTypedEntryUsable() {
        assertEquals(
            VoicePermissionDecision.DoNotRequestAtLaunch,
            VoicePermissionPolicy.evaluate(
                appText = XmlAppText("values-ru"),
                trigger = VoicePermissionTrigger.APP_LAUNCH,
                hasMicrophoneHardware = true,
                hasRecordAudioPermission = false,
                isPermanentlyDenied = false,
            ),
        )

        assertTrue(
            VoicePermissionPolicy.evaluate(
                appText = XmlAppText("values-ru"),
                trigger = VoicePermissionTrigger.TAP_RECORD,
                hasMicrophoneHardware = true,
                hasRecordAudioPermission = false,
                isPermanentlyDenied = false,
            ) is VoicePermissionDecision.RequestRuntimePermission,
        )

        val denied = VoicePermissionPolicy.evaluate(
            appText = XmlAppText("values-ru"),
            trigger = VoicePermissionTrigger.TAP_RECORD,
            hasMicrophoneHardware = true,
            hasRecordAudioPermission = false,
            isPermanentlyDenied = true,
        ) as VoicePermissionDecision.Unavailable
        assertTrue(denied.showOpenAppSettings)
        assertTrue(denied.typedCaptureRemainsAvailable)
        assertTrue(denied.reason.contains("Доступ к микрофону отключён"))

        val noMic = VoicePermissionPolicy.evaluate(
            appText = XmlAppText("values-ru"),
            trigger = VoicePermissionTrigger.TAP_RECORD,
            hasMicrophoneHardware = false,
            hasRecordAudioPermission = false,
            isPermanentlyDenied = false,
        ) as VoicePermissionDecision.Unavailable
        assertFalse(noMic.showOpenAppSettings)
        assertTrue(noMic.typedCaptureRemainsAvailable)
        assertTrue(noMic.reason.contains("Микрофон на этом устройстве не обнаружен"))
    }

    @Test
    fun inlineDictationInsertsVerbatimTextWithoutCreatingTicketsOrPackets() = runTest {
        val recorder = FakeVoiceAudioRecorder()
        val stt = FakeSpeechTranscriptionEngine()
        val queue = AtomicFileOfflineCaptureQueueStore(File(tempFolder.root, "queue.json"))
        val coordinator = VoiceTaskDeliveryCoordinator(appText = XmlAppText("values-ru"), queueStore = queue)
        val controller = VoiceCaptureController(
            appText = XmlAppText("values-ru"),
            recorder = recorder,
            stt = stt,
            clipsDirectory = File(tempFolder.root, "clips"),
            deliveryCoordinator = coordinator,
            packetIdFactory = { "inline-tmp-01" },
        )

        var capturedText: String? = null
        var capturedLang: String? = null
        controller.openInlineDictation(
            fieldLabel = "Approval remark",
            existingText = "Existing note.",
            projectKey = "fms-a",
            ticketId = "FMSA-0100",
            onTranscript = { text, lang ->
                capturedText = text
                capturedLang = lang
            },
        )
        controller.selectLanguage(VoiceLanguage.ENGLISH)
        controller.startRecording(
            hasMicrophoneHardware = true,
            hasRecordAudioPermission = true,
            isPermanentlyDenied = false,
        )
        stt.finalCb?.invoke("Keep the button pinned on the right")
        controller.finishRecording()
        val clipPath = controller.state.value.recordedClip!!.filePath
        assertTrue(controller.confirmInlineInsert())

        assertEquals("Keep the button pinned on the right", capturedText)
        assertEquals("en-US", capturedLang)
        assertTrue(queue.items.value.isEmpty())
        assertFalse(File(clipPath).exists())
    }
}
