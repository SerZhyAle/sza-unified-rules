package com.sza.pqcontrol.data.voice

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import com.sza.pqcontrol.domain.voice.SpeechTranscriptionEngine
import com.sza.pqcontrol.domain.voice.VoiceLanguage

/**
 * Wraps Android SpeechRecognizer on the main looper with partial results and offline preference.
 * Preserves spoken wording verbatim and reports unavailable/errors cleanly so the caller keeps
 * the .m4a audio recording as a voice-only INBOX-PACKET v2 fallback.
 */
class AndroidSpeechRecognizerEngine(
    private val context: Context,
) : SpeechTranscriptionEngine {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var recognizer: SpeechRecognizer? = null

    override val isAvailable: Boolean
        get() = runCatching { SpeechRecognizer.isRecognitionAvailable(context) }.getOrDefault(false)

    override fun start(
        language: VoiceLanguage,
        preferOffline: Boolean,
        onPartial: (String) -> Unit,
        onFinal: (String) -> Unit,
        onError: (String) -> Unit,
    ) {
        mainHandler.post {
            if (!isAvailable) {
                onError("распознаватель речи недоступен")
                return@post
            }
            destroyInternal()
            val instance = runCatching { SpeechRecognizer.createSpeechRecognizer(context) }
                .getOrElse {
                    onError("не удалось запустить распознаватель речи")
                    return@post
                }
            recognizer = instance
            instance.setRecognitionListener(
                object : RecognitionListener {
                    override fun onReadyForSpeech(params: Bundle?) = Unit
                    override fun onBeginningOfSpeech() = Unit
                    override fun onRmsChanged(rmsdB: Float) = Unit
                    override fun onBufferReceived(buffer: ByteArray?) = Unit
                    override fun onEndOfSpeech() = Unit

                    override fun onError(error: Int) {
                        onError(mapErrorCode(error))
                    }

                    override fun onResults(results: Bundle?) {
                        val list = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        val text = list?.firstOrNull().orEmpty()
                        onFinal(text)
                    }

                    override fun onPartialResults(partialResults: Bundle?) {
                        val list = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        val text = list?.firstOrNull().orEmpty()
                        if (text.isNotEmpty()) {
                            onPartial(text)
                        }
                    }

                    override fun onEvent(eventType: Int, params: Bundle?) = Unit
                },
            )
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, preferOffline)
                language.bcp47Tag?.let { putExtra(RecognizerIntent.EXTRA_LANGUAGE, it) }
            }
            runCatching { instance.startListening(intent) }.onFailure {
                onError("не удалось начать распознавание речи")
            }
        }
    }

    override fun stop() {
        mainHandler.post {
            runCatching { recognizer?.stopListening() }
        }
    }

    override fun cancel() {
        mainHandler.post {
            destroyInternal()
        }
    }

    private fun destroyInternal() {
        recognizer?.let { instance ->
            runCatching { instance.cancel() }
            runCatching { instance.destroy() }
        }
        recognizer = null
    }

    private fun mapErrorCode(code: Int): String = when (code) {
        SpeechRecognizer.ERROR_AUDIO -> "ошибка аудиозаписи"
        SpeechRecognizer.ERROR_NETWORK -> "сеть недоступна"
        SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "превышено время ожидания сети"
        SpeechRecognizer.ERROR_NO_MATCH -> "речь не распознана"
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "распознаватель занят"
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "требуется разрешение на микрофон"
        SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "речь не обнаружена"
        else -> "ошибка распознавания (код $code)"
    }
}
