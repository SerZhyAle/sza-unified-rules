package com.sza.pqcontrol.data.voice

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import java.util.concurrent.TimeUnit

const val UNIQUE_VOICE_QUEUE_FLUSH_WORK_NAME = "pqcontrol_voice_queue_flush"

/**
 * Schedules battery-friendly WorkManager flush of offline voice and text task packets
 * whenever connectivity is available (zero WAKE_LOCK).
 */
object VoiceQueueFlushScheduler {
    fun enqueueFlush(context: Context) {
        val constraints = Constraints.Builder()
            .setRequiredNetworkType(NetworkType.CONNECTED)
            .build()
        val request = OneTimeWorkRequestBuilder<VoiceQueueFlushWorker>()
            .setConstraints(constraints)
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30L, TimeUnit.SECONDS)
            .build()
        WorkManager.getInstance(context).enqueueUniqueWork(
            UNIQUE_VOICE_QUEUE_FLUSH_WORK_NAME,
            ExistingWorkPolicy.APPEND_OR_REPLACE,
            request,
        )
    }
}
