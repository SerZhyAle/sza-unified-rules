package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.Base64Codec
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.reader.AtomicFileTriageAndReaderCacheStore
import com.sza.pqcontrol.reader.ImageZoomMath
import com.sza.pqcontrol.reader.ImageZoomState
import com.sza.pqcontrol.reader.TicketAttachmentBinary
import com.sza.pqcontrol.reader.TicketAttachmentChunk
import com.sza.pqcontrol.reader.TicketAttachmentDescriptor
import com.sza.pqcontrol.reader.TicketAttachmentKind
import com.sza.pqcontrol.reader.TicketReaderDocument
import com.sza.pqcontrol.reader.VoiceAttachmentPlayerController
import com.sza.pqcontrol.reader.VoicePlaybackEngine
import com.sza.pqcontrol.reader.VoicePlaybackPhase
import com.sza.pqcontrol.triage.AtomicFileOfflineDeviceTestQueueStore
import com.sza.pqcontrol.triage.TriageBridgeRepository
import com.sza.pqcontrol.triage.TriageCommandTransport
import com.sza.pqcontrol.triage.TriageFetchResult
import com.sza.pqcontrol.ui.reader.ImageLightboxState
import com.sza.pqcontrol.ui.reader.SpecReaderController
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

private class FakeVoiceEngine(
    private val durationMs: Long = 10_000L,
) : VoicePlaybackEngine {
    var preparedClip: String? = null
    var positionMs: Long = 0L
    var playing: Boolean = false
    var stopCount: Int = 0
    var pauseCount: Int = 0
    var completionCallback: (() -> Unit)? = null

    override fun prepare(clipName: String, mimeType: String, bytes: ByteArray): Result<Long> {
        preparedClip = clipName
        positionMs = 0L
        playing = false
        return Result.success(durationMs)
    }

    override fun play(): Result<Unit> {
        playing = true
        return Result.success(Unit)
    }

    override fun pause(): Result<Unit> {
        playing = false
        pauseCount++
        return Result.success(Unit)
    }

    override fun seekTo(positionMs: Long): Result<Long> {
        this.positionMs = positionMs.coerceIn(0L, durationMs)
        return Result.success(this.positionMs)
    }

    override fun currentPositionMs(): Long = positionMs
    override fun isPlaying(): Boolean = playing
    override fun setOnCompletionListener(listener: () -> Unit) {
        completionCallback = listener
    }

    override fun stopAndRelease() {
        playing = false
        preparedClip = null
        positionMs = 0L
        stopCount++
    }
}

private class FakeMediaTransport(online: Boolean = true) : TriageCommandTransport {
    private val _connectionState = MutableStateFlow<ConnectionState>(
        if (online) {
            ConnectionState.Connected(EndpointKind.LAN, "192.168.1.30", 8443, 1_000L)
        } else {
            ConnectionState.Offline(1_000L, OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        },
    )
    override val connectionState: StateFlow<ConnectionState> = _connectionState.asStateFlow()
    override val isOnline: Boolean
        get() = _connectionState.value is ConnectionState.Connected

    var handler: (String, Map<String, String>) -> BridgeCommandOutcome = { verb, _ ->
        BridgeCommandOutcome.BridgeError("failed", 1, "Unhandled: $verb")
    }

    fun setOnline(online: Boolean) {
        _connectionState.value = if (online) {
            ConnectionState.Connected(EndpointKind.LAN, "192.168.1.30", 8443, 2_000L)
        } else {
            ConnectionState.Offline(2_000L, OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        }
    }

    override suspend fun sendCommand(verb: String, args: Map<String, String>): BridgeCommandOutcome {
        if (!isOnline) {
            return BridgeCommandOutcome.Offline(OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        }
        return handler(verb, args)
    }
}

class ReaderLightboxAndVoicePlaybackTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun zoomBoundsClampScalePanAndToggleDoubleTapReset() {
        assertEquals(ImageZoomMath.MIN_ZOOM, ImageZoomMath.clampScale(0.2f), 0.001f)
        assertEquals(ImageZoomMath.MAX_ZOOM, ImageZoomMath.clampScale(12f), 0.001f)
        assertEquals(ImageZoomMath.MIN_ZOOM, ImageZoomMath.clampScale(Float.NaN), 0.001f)

        val zoomed = ImageZoomMath.applyTransform(
            current = ImageZoomState(),
            zoomFactor = 3f,
            panDeltaX = 5000f,
            panDeltaY = -5000f,
            viewportWidthPx = 1000f,
            viewportHeightPx = 800f,
        )
        assertEquals(3f, zoomed.scale, 0.001f)
        assertEquals(1000f, zoomed.offsetX, 0.001f)
        assertEquals(-800f, zoomed.offsetY, 0.001f)

        val shrunk = ImageZoomMath.applyTransform(
            current = zoomed,
            zoomFactor = 0.1f,
            panDeltaX = 200f,
            panDeltaY = 200f,
            viewportWidthPx = 1000f,
            viewportHeightPx = 800f,
        )
        assertEquals(ImageZoomMath.MIN_ZOOM, shrunk.scale, 0.001f)
        assertEquals(0f, shrunk.offsetX, 0.001f)
        assertEquals(0f, shrunk.offsetY, 0.001f)

        val dblIn = ImageZoomMath.toggleDoubleTap(ImageZoomMath.reset())
        assertEquals(ImageZoomMath.DOUBLE_TAP_ZOOM, dblIn.scale, 0.001f)
        assertTrue(dblIn.isZoomed)

        val dblOut = ImageZoomMath.toggleDoubleTap(dblIn)
        assertEquals(ImageZoomMath.MIN_ZOOM, dblOut.scale, 0.001f)
        assertFalse(dblOut.isZoomed)
    }

    @Test
    fun voicePlaybackTransitionsIdleLoadingPlayingPausedSeekCompleted() = runTest {
        val engine = FakeVoiceEngine(durationMs = 12_000L)
        val controller = VoiceAttachmentPlayerController(XmlAppText("values-ru"), engine)
        val clip = TicketAttachmentDescriptor(
            name = "note.wav",
            kind = "voice",
            mimeType = "audio/wav",
            sizeBytes = 64L,
            exists = true,
            canFetch = true,
        )
        val binary = TicketAttachmentBinary(
            project = "alpha",
            id = "ALP-0001",
            name = "note.wav",
            mimeType = "audio/wav",
            kind = TicketAttachmentKind.VOICE,
            totalBytes = 4L,
            sha256 = "00",
            bytes = byteArrayOf(1, 2, 3, 4),
        )

        assertEquals(VoicePlaybackPhase.IDLE, controller.state.value.phase)
        controller.togglePlayPause(clip, isOnline = true) { TriageFetchResult.Live(binary) }
        assertEquals(VoicePlaybackPhase.PLAYING, controller.state.value.phase)
        assertEquals("0:12", controller.state.value.totalLabel)

        engine.positionMs = 4_000L
        controller.pollProgress()
        assertEquals(4_000L, controller.state.value.positionMs)
        assertEquals("0:04", controller.state.value.elapsedLabel)

        controller.togglePlayPause(clip, isOnline = true) { TriageFetchResult.Live(binary) }
        assertEquals(VoicePlaybackPhase.PAUSED, controller.state.value.phase)
        assertEquals(1, engine.pauseCount)

        controller.seekToFraction(0.5f)
        assertEquals(6_000L, controller.state.value.positionMs)

        controller.togglePlayPause(clip, isOnline = true) { TriageFetchResult.Live(binary) }
        assertEquals(VoicePlaybackPhase.PLAYING, controller.state.value.phase)

        engine.completionCallback?.invoke()
        assertEquals(VoicePlaybackPhase.COMPLETED, controller.state.value.phase)
        assertEquals(12_000L, controller.state.value.positionMs)
    }

    @Test
    fun voicePlaybackDegradesGracefullyWhenOfflineOrUnfetchable() = runTest {
        val engine = FakeVoiceEngine()
        val controller = VoiceAttachmentPlayerController(XmlAppText("values-ru"), engine)
        var fetchCalls = 0
        val clip = TicketAttachmentDescriptor(name = "offline.ogg", kind = "voice", canFetch = true)

        controller.togglePlayPause(clip, isOnline = false) {
            fetchCalls++
            TriageFetchResult.Unavailable("offline")
        }
        assertEquals(VoicePlaybackPhase.UNAVAILABLE_OFFLINE, controller.state.value.phase)
        assertEquals(0, fetchCalls)

        val unfetchable = TicketAttachmentDescriptor(name = "missing.ogg", kind = "voice", canFetch = false)
        controller.togglePlayPause(unfetchable, isOnline = true) {
            fetchCalls++
            TriageFetchResult.Unavailable("missing")
        }
        assertEquals(VoicePlaybackPhase.UNAVAILABLE_OFFLINE, controller.state.value.phase)
        assertEquals(0, fetchCalls)
    }

    @Test
    fun voicePlaybackClipSwitchStopsPreviousAndDisposeReleasesEngine() = runTest {
        val engine = FakeVoiceEngine(durationMs = 5_000L)
        val controller = VoiceAttachmentPlayerController(XmlAppText("values-ru"), engine)
        val clipA = TicketAttachmentDescriptor(name = "a.wav", kind = "voice", canFetch = true)
        val clipB = TicketAttachmentDescriptor(name = "b.wav", kind = "voice", canFetch = true)

        fun bin(name: String) = TicketAttachmentBinary(
            project = "alpha",
            id = "ALP-0001",
            name = name,
            mimeType = "audio/wav",
            kind = TicketAttachmentKind.VOICE,
            totalBytes = 2L,
            sha256 = "00",
            bytes = byteArrayOf(1, 2),
        )

        controller.togglePlayPause(clipA, isOnline = true) { TriageFetchResult.Live(bin("a.wav")) }
        assertEquals("a.wav", engine.preparedClip)
        val stopsAfterFirst = engine.stopCount

        controller.togglePlayPause(clipB, isOnline = true) { TriageFetchResult.Live(bin("b.wav")) }
        assertEquals("b.wav", engine.preparedClip)
        assertTrue(engine.stopCount > stopsAfterFirst)

        val stopsBeforeDispose = engine.stopCount
        controller.stopAndRelease()
        assertEquals(VoicePlaybackPhase.IDLE, controller.state.value.phase)
        assertEquals(null, engine.preparedClip)
        assertTrue(engine.stopCount > stopsBeforeDispose)
    }

    @Test
    fun specReaderLightboxLoadsImageAndHandlesOfflineGracefully() = runTest {
        val dir = tempFolder.newFolder("lightbox")
        val cache = AtomicFileTriageAndReaderCacheStore(File(dir, "cache.json"))
        val queue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(dir, "queue.json"))
        val transport = FakeMediaTransport(online = true)
        val pngBytes = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
        val imgSha = AtomicJsonFileSupport.sha256Hex(pngBytes)
        val imgDescriptor = TicketAttachmentDescriptor(
            name = "shot.png",
            kind = "image",
            mimeType = "image/png",
            sizeBytes = pngBytes.size.toLong(),
            exists = true,
            canFetch = true,
        )
        val doc = TicketReaderDocument(
            project = "alpha",
            id = "ALP-0001",
            title = "Media Spec",
            status = "Draft",
            content = "# Media Spec",
            attachments = listOf(imgDescriptor),
        )
        val chunk = TicketAttachmentChunk(
            project = "alpha",
            id = "ALP-0001",
            name = "shot.png",
            mimeType = "image/png",
            kind = "image",
            totalBytes = pngBytes.size.toLong(),
            offset = 0L,
            length = pngBytes.size,
            hasMore = false,
            sha256 = imgSha,
            dataBase64 = Base64Codec.encode(pngBytes),
        )
        transport.handler = { verb, _ ->
            when (verb) {
                "ticket reader" -> BridgeCommandOutcome.Done(
                    "d1",
                    AtomicJsonFileSupport.json.encodeToString(TicketReaderDocument.serializer(), doc),
                    "ok",
                )

                "ticket attachment" -> BridgeCommandOutcome.Done(
                    "c1",
                    AtomicJsonFileSupport.json.encodeToString(TicketAttachmentChunk.serializer(), chunk),
                    "ok",
                )

                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected: $verb")
            }
        }

        val repo = TriageBridgeRepository(XmlAppText("values-ru"), transport, cache, queue, clockMs = { 7_000L })
        val controller = SpecReaderController(XmlAppText("values-ru"), repo, FakeVoiceEngine(), initialOnline = true)

        controller.openTicket("alpha", "ALP-0001")
        assertEquals(1, controller.state.value.imageAttachments.size)

        controller.openImageLightbox(imgDescriptor)
        val ready = controller.state.value.lightbox as ImageLightboxState.Ready
        assertTrue(ready.binary.bytes.contentEquals(pngBytes))
        controller.doubleTapImageZoom()
        assertEquals(
            ImageZoomMath.DOUBLE_TAP_ZOOM,
            (controller.state.value.lightbox as ImageLightboxState.Ready).zoom.scale,
            0.001f,
        )
        controller.resetImageZoom()
        assertEquals(
            ImageZoomMath.MIN_ZOOM,
            (controller.state.value.lightbox as ImageLightboxState.Ready).zoom.scale,
            0.001f,
        )
        controller.closeImageLightbox()
        assertEquals(ImageLightboxState.Hidden, controller.state.value.lightbox)

        // Uncached image while offline shows graceful UnavailableOffline state.
        transport.setOnline(false)
        controller.setOnlineState(false)
        val uncached = imgDescriptor.copy(name = "other.png")
        controller.openImageLightbox(uncached)
        assertTrue(controller.state.value.lightbox is ImageLightboxState.UnavailableOffline)
    }
}
