package com.sza.pqcontrol.reader

import com.sza.pqcontrol.triage.TriageFetchResult
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.Locale
import kotlin.math.roundToInt

data class ImageZoomState(
    val scale: Float = 1f,
    val offsetX: Float = 0f,
    val offsetY: Float = 0f,
) {
    val zoomPercent: Int
        get() = (scale * 100f).roundToInt()

    val isZoomed: Boolean
        get() = scale > ImageZoomMath.MIN_ZOOM + 0.01f
}

/**
 * Pure zoom and pan bounds clamping for the pinch-zoomable image lightbox.
 */
object ImageZoomMath {
    const val MIN_ZOOM = 1f
    const val MAX_ZOOM = 5f
    const val DOUBLE_TAP_ZOOM = 2.5f

    fun clampScale(scale: Float): Float {
        if (!scale.isFinite()) return MIN_ZOOM
        return scale.coerceIn(MIN_ZOOM, MAX_ZOOM)
    }

    fun maxPanOffset(viewportSizePx: Float, scale: Float): Float {
        if (!viewportSizePx.isFinite() || viewportSizePx <= 0f) return 0f
        val safeScale = clampScale(scale)
        if (safeScale <= MIN_ZOOM) return 0f
        return (viewportSizePx * (safeScale - 1f)) / 2f
    }

    fun applyTransform(
        current: ImageZoomState,
        zoomFactor: Float,
        panDeltaX: Float,
        panDeltaY: Float,
        viewportWidthPx: Float,
        viewportHeightPx: Float,
    ): ImageZoomState {
        val safeFactor = if (zoomFactor.isFinite() && zoomFactor > 0f) zoomFactor else 1f
        val nextScale = clampScale(current.scale * safeFactor)
        if (nextScale <= MIN_ZOOM) {
            return reset()
        }
        val maxX = maxPanOffset(viewportWidthPx, nextScale)
        val maxY = maxPanOffset(viewportHeightPx, nextScale)
        val safePanX = if (panDeltaX.isFinite()) panDeltaX else 0f
        val safePanY = if (panDeltaY.isFinite()) panDeltaY else 0f
        return ImageZoomState(
            scale = nextScale,
            offsetX = (current.offsetX + safePanX).coerceIn(-maxX, maxX),
            offsetY = (current.offsetY + safePanY).coerceIn(-maxY, maxY),
        )
    }

    fun toggleDoubleTap(current: ImageZoomState): ImageZoomState {
        return if (current.isZoomed) {
            reset()
        } else {
            ImageZoomState(scale = DOUBLE_TAP_ZOOM, offsetX = 0f, offsetY = 0f)
        }
    }

    fun reset(): ImageZoomState = ImageZoomState()
}

enum class VoicePlaybackPhase {
    IDLE,
    LOADING,
    PLAYING,
    PAUSED,
    COMPLETED,
    UNAVAILABLE_OFFLINE,
    ERROR,
}

data class VoiceClipPlaybackState(
    val clipName: String = "",
    val phase: VoicePlaybackPhase = VoicePlaybackPhase.IDLE,
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val errorMessage: String? = null,
    val isCachedLocally: Boolean = false,
) {
    val progressFraction: Float
        get() = if (durationMs <= 0L) 0f else (positionMs.toFloat() / durationMs.toFloat()).coerceIn(0f, 1f)

    val elapsedLabel: String
        get() = VoicePlaybackReducer.formatPlaybackTime(positionMs)

    val totalLabel: String
        get() = VoicePlaybackReducer.formatPlaybackTime(durationMs)
}

/**
 * Playback-only audio engine contract (zero recording APIs).
 */
interface VoicePlaybackEngine {
    fun prepare(clipName: String, mimeType: String, bytes: ByteArray): Result<Long>
    fun play(): Result<Unit>
    fun pause(): Result<Unit>
    fun seekTo(positionMs: Long): Result<Long>
    fun currentPositionMs(): Long
    fun isPlaying(): Boolean
    fun setOnCompletionListener(listener: () -> Unit)
    fun stopAndRelease()
}

object NoOpVoicePlaybackEngine : VoicePlaybackEngine {
    override fun prepare(clipName: String, mimeType: String, bytes: ByteArray): Result<Long> =
        Result.failure(UnsupportedOperationException("Движок воспроизведения аудио не настроен."))

    override fun play(): Result<Unit> =
        Result.failure(UnsupportedOperationException("Движок воспроизведения аудио не настроен."))

    override fun pause(): Result<Unit> = Result.success(Unit)
    override fun seekTo(positionMs: Long): Result<Long> = Result.success(positionMs.coerceAtLeast(0L))
    override fun currentPositionMs(): Long = 0L
    override fun isPlaying(): Boolean = false
    override fun setOnCompletionListener(listener: () -> Unit) = Unit
    override fun stopAndRelease() = Unit
}

object VoicePlaybackReducer {
    const val UNAVAILABLE_OFFLINE_MESSAGE = "Голосовая запись недоступна офлайн. Подключитесь к сети для воспроизведения."

    fun clampPositionMs(positionMs: Long, durationMs: Long): Long {
        if (durationMs <= 0L) return 0L
        return positionMs.coerceIn(0L, durationMs)
    }

    fun formatPlaybackTime(ms: Long): String {
        val totalSeconds = (ms.coerceAtLeast(0L) / 1000L)
        val minutes = totalSeconds / 60L
        val seconds = totalSeconds % 60L
        return String.format(Locale.US, "%d:%02d", minutes, seconds)
    }

    fun onLoadStarted(clipName: String, isCachedLocally: Boolean): VoiceClipPlaybackState =
        VoiceClipPlaybackState(
            clipName = clipName,
            phase = VoicePlaybackPhase.LOADING,
            positionMs = 0L,
            durationMs = 0L,
            errorMessage = null,
            isCachedLocally = isCachedLocally,
        )

    fun onUnavailableOffline(clipName: String, message: String = UNAVAILABLE_OFFLINE_MESSAGE): VoiceClipPlaybackState =
        VoiceClipPlaybackState(
            clipName = clipName,
            phase = VoicePlaybackPhase.UNAVAILABLE_OFFLINE,
            positionMs = 0L,
            durationMs = 0L,
            errorMessage = message,
            isCachedLocally = false,
        )

    fun onPreparedAndPlaying(
        clipName: String,
        durationMs: Long,
        isCachedLocally: Boolean,
    ): VoiceClipPlaybackState = VoiceClipPlaybackState(
        clipName = clipName,
        phase = VoicePlaybackPhase.PLAYING,
        positionMs = 0L,
        durationMs = durationMs.coerceAtLeast(0L),
        errorMessage = null,
        isCachedLocally = isCachedLocally,
    )

    fun onPaused(current: VoiceClipPlaybackState, positionMs: Long): VoiceClipPlaybackState =
        current.copy(
            phase = VoicePlaybackPhase.PAUSED,
            positionMs = clampPositionMs(positionMs, current.durationMs),
            errorMessage = null,
        )

    fun onResumed(current: VoiceClipPlaybackState): VoiceClipPlaybackState =
        current.copy(
            phase = VoicePlaybackPhase.PLAYING,
            errorMessage = null,
        )

    fun onProgressTick(current: VoiceClipPlaybackState, positionMs: Long): VoiceClipPlaybackState =
        current.copy(positionMs = clampPositionMs(positionMs, current.durationMs))

    fun onSeek(current: VoiceClipPlaybackState, targetMs: Long): VoiceClipPlaybackState {
        val clamped = clampPositionMs(targetMs, current.durationMs)
        val nextPhase = if (current.phase == VoicePlaybackPhase.COMPLETED && clamped < current.durationMs) {
            VoicePlaybackPhase.PAUSED
        } else {
            current.phase
        }
        return current.copy(
            phase = nextPhase,
            positionMs = clamped,
            errorMessage = null,
        )
    }

    fun onCompleted(current: VoiceClipPlaybackState): VoiceClipPlaybackState =
        current.copy(
            phase = VoicePlaybackPhase.COMPLETED,
            positionMs = current.durationMs.coerceAtLeast(0L),
            errorMessage = null,
        )

    fun onError(clipName: String, message: String, isCachedLocally: Boolean): VoiceClipPlaybackState =
        VoiceClipPlaybackState(
            clipName = clipName,
            phase = VoicePlaybackPhase.ERROR,
            positionMs = 0L,
            durationMs = 0L,
            errorMessage = message.ifBlank { "Не удалось воспроизвести голосовую запись." },
            isCachedLocally = isCachedLocally,
        )
}

/**
 * Coordinates playback-only voice attachment fetching, in-memory replay caching,
 * pause/resume/seek transitions, and clean release.
 */
class VoiceAttachmentPlayerController(
    private val engine: VoicePlaybackEngine,
) {
    private val _state = MutableStateFlow(VoiceClipPlaybackState())
    val state: StateFlow<VoiceClipPlaybackState> = _state.asStateFlow()

    private val cachedClips = linkedMapOf<String, TicketAttachmentBinary>()
    private var preparedClipName: String? = null

    init {
        engine.setOnCompletionListener { markCompleted() }
    }

    suspend fun togglePlayPause(
        descriptor: TicketAttachmentDescriptor,
        isOnline: Boolean,
        fetcher: suspend (String) -> TriageFetchResult<TicketAttachmentBinary>,
    ) {
        val clipName = descriptor.name.trim()
        if (clipName.isEmpty()) {
            _state.value = VoicePlaybackReducer.onError("", "Не указано имя голосовой записи.", false)
            return
        }

        val current = _state.value
        val isSamePrepared = preparedClipName == clipName && current.clipName == clipName

        if (isSamePrepared) {
            when (current.phase) {
                VoicePlaybackPhase.PLAYING -> {
                    val pos = engine.currentPositionMs()
                    engine.pause()
                    _state.value = VoicePlaybackReducer.onPaused(current, pos)
                    return
                }

                VoicePlaybackPhase.PAUSED -> {
                    val playResult = engine.play()
                    _state.value = playResult.fold(
                        onSuccess = { VoicePlaybackReducer.onResumed(current) },
                        onFailure = { VoicePlaybackReducer.onError(clipName, it.message ?: "Ошибка воспроизведения.", current.isCachedLocally) },
                    )
                    return
                }

                VoicePlaybackPhase.COMPLETED -> {
                    engine.seekTo(0L)
                    val playResult = engine.play()
                    _state.value = playResult.fold(
                        onSuccess = {
                            current.copy(
                                phase = VoicePlaybackPhase.PLAYING,
                                positionMs = 0L,
                                errorMessage = null,
                            )
                        },
                        onFailure = { VoicePlaybackReducer.onError(clipName, it.message ?: "Ошибка воспроизведения.", current.isCachedLocally) },
                    )
                    return
                }

                else -> Unit
            }
        }

        engine.stopAndRelease()
        preparedClipName = null

        val cached = cachedClips[clipName]
        if (cached == null) {
            if (!isOnline || !descriptor.canFetch) {
                _state.value = VoicePlaybackReducer.onUnavailableOffline(clipName)
                return
            }
            _state.value = VoicePlaybackReducer.onLoadStarted(clipName, isCachedLocally = false)
            val fetched = fetcher(clipName)
            val binary = when (fetched) {
                is TriageFetchResult.Live -> fetched.data
                is TriageFetchResult.CachedOffline -> fetched.data
                is TriageFetchResult.Unavailable -> {
                    _state.value = if (!isOnline) {
                        VoicePlaybackReducer.onUnavailableOffline(clipName, fetched.reason.ifBlank { VoicePlaybackReducer.UNAVAILABLE_OFFLINE_MESSAGE })
                    } else {
                        VoicePlaybackReducer.onError(clipName, fetched.reason, false)
                    }
                    return
                }
            }
            cachedClips[clipName] = binary
            prepareAndStart(binary)
        } else {
            _state.value = VoicePlaybackReducer.onLoadStarted(clipName, isCachedLocally = true)
            prepareAndStart(cached)
        }
    }

    fun seekToFraction(fraction: Float) {
        val current = _state.value
        if (current.durationMs <= 0L) return
        val safeFraction = if (fraction.isFinite()) fraction.coerceIn(0f, 1f) else 0f
        seekToMs((safeFraction * current.durationMs.toFloat()).roundToInt().toLong())
    }

    fun seekToMs(targetMs: Long) {
        val current = _state.value
        if (current.clipName.isEmpty() || current.durationMs <= 0L) return
        val clamped = VoicePlaybackReducer.clampPositionMs(targetMs, current.durationMs)
        val result = engine.seekTo(clamped)
        _state.value = result.fold(
            onSuccess = { VoicePlaybackReducer.onSeek(current, it) },
            onFailure = { VoicePlaybackReducer.onError(current.clipName, it.message ?: "Не удалось перемотать запись.", current.isCachedLocally) },
        )
    }

    fun pollProgress() {
        val current = _state.value
        if (current.phase != VoicePlaybackPhase.PLAYING) return
        val pos = engine.currentPositionMs()
        _state.value = VoicePlaybackReducer.onProgressTick(current, pos)
    }

    fun markCompleted() {
        val current = _state.value
        if (current.clipName.isEmpty()) return
        _state.value = VoicePlaybackReducer.onCompleted(current)
    }

    fun stopAndRelease() {
        engine.stopAndRelease()
        preparedClipName = null
        _state.value = VoiceClipPlaybackState()
    }

    private fun prepareAndStart(binary: TicketAttachmentBinary) {
        val prepResult = engine.prepare(binary.name, binary.mimeType, binary.bytes)
        val durationMs = prepResult.getOrElse { error ->
            preparedClipName = null
            _state.value = VoicePlaybackReducer.onError(
                clipName = binary.name,
                message = error.message ?: "Не удалось подготовить голосовую запись.",
                isCachedLocally = true,
            )
            return
        }
        val playResult = engine.play()
        playResult.fold(
            onSuccess = {
                preparedClipName = binary.name
                _state.value = VoicePlaybackReducer.onPreparedAndPlaying(
                    clipName = binary.name,
                    durationMs = durationMs,
                    isCachedLocally = true,
                )
            },
            onFailure = { error ->
                preparedClipName = null
                engine.stopAndRelease()
                _state.value = VoicePlaybackReducer.onError(
                    clipName = binary.name,
                    message = error.message ?: "Не удалось запустить воспроизведение.",
                    isCachedLocally = true,
                )
            },
        )
    }
}
