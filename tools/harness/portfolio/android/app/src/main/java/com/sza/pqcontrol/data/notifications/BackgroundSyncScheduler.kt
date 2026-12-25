package com.sza.pqcontrol.data.notifications

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import com.sza.pqcontrol.domain.notifications.BackgroundSyncPolicy
import com.sza.pqcontrol.domain.notifications.NotificationSettings
import com.sza.pqcontrol.domain.notifications.SyncBackoffState
import com.sza.pqcontrol.domain.notifications.UNIQUE_SYNC_WORK_NAME
import java.util.concurrent.TimeUnit

object BackgroundSyncScheduler {
    fun syncSchedule(
        context: Context,
        isPaired: Boolean,
        isRevoked: Boolean,
        settings: NotificationSettings,
        backoffState: SyncBackoffState,
    ) {
        val workManager = WorkManager.getInstance(context)
        if (!BackgroundSyncPolicy.shouldSchedule(isPaired, isRevoked, settings)) {
            workManager.cancelUniqueWork(UNIQUE_SYNC_WORK_NAME)
            return
        }
        val spec = BackgroundSyncPolicy.buildWorkSpec(backoffState)
        val constraints = Constraints.Builder()
            .setRequiredNetworkType(NetworkType.CONNECTED)
            .setRequiresBatteryNotLow(spec.requiresBatteryNotLow)
            .build()
        val request = PeriodicWorkRequestBuilder<PortfolioDeltaSyncWorker>(
            spec.repeatIntervalMinutes,
            TimeUnit.MINUTES,
            spec.flexIntervalMinutes,
            TimeUnit.MINUTES,
        )
            .setConstraints(constraints)
            .setBackoffCriteria(
                BackoffPolicy.EXPONENTIAL,
                spec.exponentialBackoffInitialSeconds,
                TimeUnit.SECONDS,
            )
            .build()

        workManager.enqueueUniquePeriodicWork(
            spec.uniqueWorkName,
            ExistingPeriodicWorkPolicy.UPDATE,
            request,
        )
    }

    fun cancel(context: Context) {
        WorkManager.getInstance(context).cancelUniqueWork(UNIQUE_SYNC_WORK_NAME)
    }
}
