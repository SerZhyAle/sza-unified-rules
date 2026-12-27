package com.sza.pqcontrol.ui.reader

import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.R
import android.media.AudioAttributes
import android.media.MediaPlayer
import com.sza.pqcontrol.reader.VoicePlaybackEngine
import java.io.File
import java.io.FileOutputStream

/**
 * Playback-only MediaPlayer adapter backed by temp files inside cacheDir (java.io.File, API 24 clean).
 * Uses zero recording APIs.
 */
class AndroidMediaPlayerVoiceEngine(
    private val appText: AppText,
    private val cacheDir: File,
) : VoicePlaybackEngine {
    private var mediaPlayer: MediaPlayer? = null
    private var tempAudioFile: File? = null
    private var completionListener: (() -> Unit)? = null

    override fun prepare(clipName: String, mimeType: String, bytes: ByteArray): Result<Long> {
        stopAndRelease()
        return runCatching {
            val dir = File(cacheDir, PLAYBACK_CACHE_DIR)
            if (!dir.exists()) {
                dir.mkdirs()
            }
            val safeName = sanitizeFileName(clipName, mimeType)
            val tempFile = File(dir, safeName)
            FileOutputStream(tempFile).use { out ->
                out.write(bytes)
                out.flush()
            }
            tempAudioFile = tempFile

            val player = MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build(),
                )
                setOnCompletionListener {
                    completionListener?.invoke()
                }
                setDataSource(tempFile.absolutePath)
                prepare()
            }
            mediaPlayer = player
            player.duration.coerceAtLeast(0).toLong()
        }.onFailure {
            stopAndRelease()
        }
    }

    override fun play(): Result<Unit> = runCatching {
        val player = mediaPlayer ?: throw IllegalStateException(appText.get(R.string.rd_voice_not_prepared))
        if (!player.isPlaying) {
            player.start()
        }
    }

    override fun pause(): Result<Unit> = runCatching {
        val player = mediaPlayer ?: return@runCatching
        if (player.isPlaying) {
            player.pause()
        }
    }

    override fun seekTo(positionMs: Long): Result<Long> = runCatching {
        val player = mediaPlayer ?: throw IllegalStateException(appText.get(R.string.rd_voice_not_prepared))
        val duration = player.duration.coerceAtLeast(0).toLong()
        val clamped = positionMs.coerceIn(0L, duration)
        player.seekTo(clamped.toInt())
        clamped
    }

    override fun currentPositionMs(): Long {
        val player = mediaPlayer ?: return 0L
        return runCatching { player.currentPosition.coerceAtLeast(0).toLong() }.getOrDefault(0L)
    }

    override fun isPlaying(): Boolean {
        val player = mediaPlayer ?: return false
        return runCatching { player.isPlaying }.getOrDefault(false)
    }

    override fun setOnCompletionListener(listener: () -> Unit) {
        completionListener = listener
    }

    override fun stopAndRelease() {
        val player = mediaPlayer
        mediaPlayer = null
        if (player != null) {
            runCatching {
                if (player.isPlaying) {
                    player.stop()
                }
            }
            runCatching { player.release() }
        }
        val oldFile = tempAudioFile
        tempAudioFile = null
        if (oldFile != null && oldFile.exists()) {
            runCatching { oldFile.delete() }
        }
    }

    private fun sanitizeFileName(rawName: String, mimeType: String): String {
        val base = rawName.substringAfterLast('/').substringAfterLast('\\')
            .replace(Regex("""[^A-Za-z0-9._-]"""), "_")
            .take(64)
            .ifBlank { "clip" }
        val hasExt = base.contains('.')
        if (hasExt) return base
        val ext = when {
            mimeType.contains("ogg", ignoreCase = true) -> ".ogg"
            mimeType.contains("wav", ignoreCase = true) -> ".wav"
            mimeType.contains("mp4", ignoreCase = true) || mimeType.contains("m4a", ignoreCase = true) -> ".m4a"
            mimeType.contains("mpeg", ignoreCase = true) || mimeType.contains("mp3", ignoreCase = true) -> ".mp3"
            else -> ".bin"
        }
        return "$base$ext"
    }

    companion object {
        private const val PLAYBACK_CACHE_DIR = "pq_voice_playback"
    }
}
