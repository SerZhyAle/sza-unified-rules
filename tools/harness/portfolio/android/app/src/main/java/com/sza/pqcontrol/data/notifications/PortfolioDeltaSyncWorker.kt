package com.sza.pqcontrol.data.notifications

import android.content.Context
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import com.sza.pqcontrol.data.bridge.AndroidKeyStoreAesGcmCipher
import com.sza.pqcontrol.data.bridge.AndroidKeyStoreDeviceKeyProvider
import com.sza.pqcontrol.data.bridge.AndroidNetworkMonitor
import com.sza.pqcontrol.data.bridge.BridgeConnectionManager
import com.sza.pqcontrol.data.bridge.DirectTlsBridgeTransport
import com.sza.pqcontrol.data.bridge.EncryptedFileBridgeProfileStore
import com.sza.pqcontrol.data.bridge.EndpointSelector
import com.sza.pqcontrol.data.cache.AtomicFilePortfolioSnapshotCache
import com.sza.pqcontrol.data.prefs.DataStoreAppPreferencesStore
import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.data.text.AndroidAppText
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.notifications.AtomicFileAlertDeduplicationStore
import com.sza.pqcontrol.domain.notifications.AtomicFileSyncBackoffStore
import com.sza.pqcontrol.domain.notifications.BackgroundDeltaSyncRunner
import com.sza.pqcontrol.domain.notifications.BackgroundSyncGateway
import com.sza.pqcontrol.domain.notifications.BackgroundSyncOutcome
import com.sza.pqcontrol.domain.notifications.SmartNotificationDispatcher
import kotlinx.coroutines.flow.first
import java.io.File

/**
 * Battery-friendly WorkManager worker that syncs delta summaries and dispatches high-signal
 * local alerts. Honors Android Doze/battery optimization and holds zero wakelocks.
 */
class PortfolioDeltaSyncWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {
    override suspend fun doWork(): Result {
        val cacheDir = File(applicationContext.filesDir, "offline_cache")
        val snapshotCache = AtomicFilePortfolioSnapshotCache(File(cacheDir, "portfolio_snapshot.json"))
        snapshotCache.load()
        val captureQueue = AtomicFileOfflineCaptureQueueStore(File(cacheDir, "capture_queue.json"))
        captureQueue.load()
        val prefs = DataStoreAppPreferencesStore(applicationContext).preferences.first()
        val profileStore = EncryptedFileBridgeProfileStore(
            file = File(cacheDir, "bridge_profile.enc"),
            cipher = AndroidKeyStoreAesGcmCipher(),
        )
        val loadedProfile = profileStore.load()
        if (loadedProfile == null || loadedProfile.revoked || !prefs.notificationSettings.backgroundSyncEnabled) {
            BackgroundSyncScheduler.cancel(applicationContext)
            return Result.success()
        }

        val networkMonitor = AndroidNetworkMonitor(applicationContext)
        val appText = AndroidAppText(applicationContext)
        val bridgeManager = BridgeConnectionManager(
            profileStore = profileStore,
            keyProvider = AndroidKeyStoreDeviceKeyProvider(),
            transport = DirectTlsBridgeTransport(appText = appText),
            endpointSelector = EndpointSelector(appText = appText),
            networkProvider = networkMonitor,
            snapshotCache = snapshotCache,
            captureQueue = captureQueue,
            appText = appText,
        )

        val dedupStore = AtomicFileAlertDeduplicationStore(File(cacheDir, "alert_dedup.json"))
        dedupStore.load()
        val backoffStore = AtomicFileSyncBackoffStore(File(cacheDir, "sync_backoff.json"))
        val previousBackoff = backoffStore.load()
        val poster = AndroidNotificationPoster(applicationContext)
        val dispatcher = SmartNotificationDispatcher(
            dedupStore = dedupStore,
            poster = poster,
        )
        val gateway = object : BackgroundSyncGateway {
            override fun isPairedAndActive(): Boolean {
                val p = profileStore.profile.value
                return p != null && !p.revoked
            }

            override suspend fun sendCommand(
                verb: String,
                args: Map<String, String>,
            ): BridgeCommandOutcome = bridgeManager.sendCommand(verb, args)
        }
        val runner = BackgroundDeltaSyncRunner(
            gateway = gateway,
            snapshotCache = snapshotCache,
            backoffStore = backoffStore,
            dispatcher = dispatcher,
            appText = appText,
        )

        val hasPermission = AndroidNotificationPoster.hasPostNotificationsPermission(applicationContext)
        val outcome = runner.runOnce(
            settings = prefs.notificationSettings,
            hasPermission = hasPermission,
        )
        return when (outcome) {
            is BackgroundSyncOutcome.Synced -> {
                val updatedBackoff = backoffStore.load()
                if (updatedBackoff.currentIntervalMinutes != previousBackoff.currentIntervalMinutes) {
                    BackgroundSyncScheduler.syncSchedule(
                        context = applicationContext,
                        isPaired = true,
                        isRevoked = false,
                        settings = prefs.notificationSettings,
                        backoffState = updatedBackoff,
                    )
                }
                Result.success()
            }

            is BackgroundSyncOutcome.PcOfflineBackoff -> {
                val updatedBackoff = backoffStore.load()
                BackgroundSyncScheduler.syncSchedule(
                    context = applicationContext,
                    isPaired = true,
                    isRevoked = false,
                    settings = prefs.notificationSettings,
                    backoffState = updatedBackoff,
                )
                Result.retry()
            }

            BackgroundSyncOutcome.SkippedUnpairedOrRevoked,
            is BackgroundSyncOutcome.AuthRejected,
            -> {
                BackgroundSyncScheduler.cancel(applicationContext)
                Result.success()
            }
        }
    }
}
