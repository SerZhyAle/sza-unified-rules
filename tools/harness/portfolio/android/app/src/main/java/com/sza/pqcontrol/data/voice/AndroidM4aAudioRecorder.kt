package com.sza.pqcontrol.data.voice

import android.content.Context
import android.media.MediaRecorder
import android.os.Build
import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.voice.RecordedAudioClip
import com.sza.pqcontrol.domain.voice.VoiceAudioRecorderEngine
import java.io.File

/**
 * Records mono AAC audio inside an .m4a (MPEG-4) container via Android MediaRecorder.
 * pause()/resume() are supported natively from minSdk 24. Constructor selection is guarded
 * for API 31+ (Build.VERSION_CODES.S) so lint NewApi stays clean.
 */
class AndroidM4aAudioRecorder(
    private val context: Context,
) : VoiceAudioRecorderEngine {
    private var mediaRecorder: MediaRecorder? = null
    private var currentOutputFile: File? = null
    private var startedAtMs: Long = 0L

    override fun start(outputFile: File) {
        releaseQuietly()
        outputFile.parentFile?.mkdirs()

        val recorder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            MediaRecorder(context)
        } else {
            @Suppress("DEPRECATION")
            MediaRecorder()
        }
        try {
            recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
            recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            recorder.setAudioSamplingRate(44100)
            recorder.setAudioEncodingBitRate(64000)
            recorder.setAudioChannels(1)
            recorder.setOutputFile(outputFile.absolutePath)
            recorder.prepare()
            recorder.start()
            mediaRecorder = recorder
            currentOutputFile = outputFile
            startedAtMs = System.currentTimeMillis()
        } catch (err: Exception) {
            runCatching { recorder.release() }
            runCatching { outputFile.delete() }
            mediaRecorder = null
            currentOutputFile = null
            throw err
        }
    }

    override fun pause() {
        mediaRecorder?.pause()
    }

    override fun resume() {
        mediaRecorder?.resume()
    }

    override fun stop(): RecordedAudioClip {
        val recorder = mediaRecorder
            ?: throw IllegalStateException(context.getString(R.string.voice_record_not_active))
        val file = currentOutputFile
            ?: throw IllegalStateException(context.getString(R.string.voice_record_no_file))
        val durationMs = (System.currentTimeMillis() - startedAtMs).coerceAtLeast(0L)
        try {
            recorder.stop()
        } finally {
            runCatching { recorder.release() }
            mediaRecorder = null
            currentOutputFile = null
        }
        val bytes = file.readBytes()
        val sha256 = AtomicJsonFileSupport.sha256Hex(bytes)
        return RecordedAudioClip(
            filePath = file.absolutePath,
            fileName = file.name,
            mimeType = "audio/mp4",
            durationMs = durationMs,
            sizeBytes = bytes.size.toLong(),
            sha256 = sha256,
        )
    }

    override fun cancel() {
        val file = currentOutputFile
        releaseQuietly()
        file?.let { runCatching { it.delete() } }
    }

    override fun readAmplitude(): Int =
        runCatching { mediaRecorder?.maxAmplitude ?: 0 }.getOrDefault(0)

    private fun releaseQuietly() {
        mediaRecorder?.let { recorder ->
            runCatching { recorder.stop() }
            runCatching { recorder.release() }
        }
        mediaRecorder = null
        currentOutputFile = null
    }
}
