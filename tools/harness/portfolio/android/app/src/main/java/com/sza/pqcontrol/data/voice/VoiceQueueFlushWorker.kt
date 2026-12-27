package com.sza.pqcontrol.data.voice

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
import com.sza.pqcontrol.data.cache.SnapshotCacheReadResult
import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.data.queue.OfflineQueueFlusher
import com.sza.pqcontrol.data.text.AndroidAppText
import com.sza.pqcontrol.domain.voice.VoiceDeliveryReconciler
import java.io.File

/**
 * Flushes durably queued offline voice/text INBOX-PACKET v2 items via direct TLS bridge
 * (or exports audio packets to local Drive spool fallback when present) and reconciles
 * done/<packetId>/result.json + active workers. Zero WAKE_LOCK.
 */
class VoiceQueueFlushWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {
    override suspend fun doWork(): Result {
        val cacheDir = File(applicationContext.filesDir, "offline_cache")
        val snapshotCache = AtomicFilePortfolioSnapshotCache(File(cacheDir, "portfolio_snapshot.json"))
        val snapshot = (snapshotCache.load() as? SnapshotCacheReadResult.Hit)?.snapshot
        val captureQueue = AtomicFileOfflineCaptureQueueStore(File(cacheDir, "capture_queue.json"))
        captureQueue.load()

        val profileStore = EncryptedFileBridgeProfileStore(
            file = File(cacheDir, "bridge_profile.enc"),
            cipher = AndroidKeyStoreAesGcmCipher(),
        )
        val profile = profileStore.load()

        var failedCount = 0
        if (profile != null && !profile.revoked) {
            val appText = AndroidAppText(applicationContext)
            val bridgeManager = BridgeConnectionManager(
                profileStore = profileStore,
                keyProvider = AndroidKeyStoreDeviceKeyProvider(),
                transport = DirectTlsBridgeTransport(appText = appText),
                endpointSelector = EndpointSelector(appText = appText),
                networkProvider = AndroidNetworkMonitor(applicationContext),
                snapshotCache = snapshotCache,
                captureQueue = captureQueue,
                appText = appText,
            )
            val flusher = OfflineQueueFlusher(captureQueue, bridgeManager)
            val summary = flusher.flushPending()
            failedCount = summary.failed
        }

        val driveInboxDir = File(applicationContext.filesDir, "drive_inbox")
        if (driveInboxDir.isDirectory) {
            val newSpool = File(driveInboxDir, "new")
            for (item in captureQueue.pendingForFlush()) {
                runCatching { captureQueue.exportPacketFolder(item.packetId, newSpool) }
            }
        }

        val reconciler = VoiceDeliveryReconciler(captureQueue)
        reconciler.reconcile(
            driveInboxRoot = driveInboxDir.takeIf { it.isDirectory },
            activeWorkers = snapshot?.workers.orEmpty(),
        )

        return if (failedCount > 0) Result.retry() else Result.success()
    }
}
