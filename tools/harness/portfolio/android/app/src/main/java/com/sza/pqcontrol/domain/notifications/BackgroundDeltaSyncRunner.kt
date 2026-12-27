package com.sza.pqcontrol.domain.notifications

import com.sza.pqcontrol.data.bridge.BridgeDeltaReducer
import com.sza.pqcontrol.data.cache.PortfolioSnapshotCache
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.text.AppText
import java.io.File

interface BackgroundSyncGateway {
    fun isPairedAndActive(): Boolean
    suspend fun sendCommand(
        verb: String,
        args: Map<String, String> = emptyMap(),
    ): BridgeCommandOutcome
}

interface SyncBackoffStore {
    fun load(): SyncBackoffState
    fun save(state: SyncBackoffState)
}

class InMemorySyncBackoffStore(
    initialState: SyncBackoffState = SyncBackoffState(),
) : SyncBackoffStore {
    private var current: SyncBackoffState = initialState

    override fun load(): SyncBackoffState = current

    override fun save(state: SyncBackoffState) {
        current = state
    }
}

class AtomicFileSyncBackoffStore(
    private val file: File,
) : SyncBackoffStore {
    override fun load(): SyncBackoffState {
        if (!file.exists()) return SyncBackoffState()
        return runCatching {
            val raw = file.readText(Charsets.UTF_8)
            AtomicJsonFileSupport.json.decodeFromString(SyncBackoffState.serializer(), raw)
        }.getOrDefault(SyncBackoffState())
    }

    override fun save(state: SyncBackoffState) {
        val encoded = AtomicJsonFileSupport.json.encodeToString(SyncBackoffState.serializer(), state)
        runCatching {
            AtomicJsonFileSupport.writeUtf8Atomic(file, encoded)
        }
    }
}

sealed interface BackgroundSyncOutcome {
    data class Synced(
        val report: AlertDispatchReport,
        val nextIntervalMinutes: Long,
    ) : BackgroundSyncOutcome

    data class PcOfflineBackoff(
        val nextIntervalMinutes: Long,
        val consecutiveFailures: Int,
        val detail: String?,
    ) : BackgroundSyncOutcome

    data object SkippedUnpairedOrRevoked : BackgroundSyncOutcome

    data class AuthRejected(val reason: String) : BackgroundSyncOutcome
}

/**
 * Performs one battery-friendly delta sync cycle against PQShell's Remote Bridge
 * without holding wakelocks, preserving the cached snapshot when the PC is offline.
 */
class BackgroundDeltaSyncRunner(
    private val gateway: BackgroundSyncGateway,
    private val snapshotCache: PortfolioSnapshotCache,
    private val backoffStore: SyncBackoffStore,
    private val dispatcher: SmartNotificationDispatcher,
    private val appText: AppText,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    suspend fun runOnce(
        settings: NotificationSettings,
        hasPermission: Boolean,
    ): BackgroundSyncOutcome {
        if (!gateway.isPairedAndActive()) {
            return BackgroundSyncOutcome.SkippedUnpairedOrRevoked
        }

        val nowMs = clockMs()
        val previousSnapshot = snapshotCache.state.value.snapshot
        val currentBackoff = backoffStore.load()

        val summaryOutcome = gateway.sendCommand("dashboard summary")
        when (summaryOutcome) {
            is BridgeCommandOutcome.Offline -> {
                val nextBackoff = BackgroundSyncPolicy.onPcOfflineOrUnreachable(
                    state = currentBackoff,
                    nowEpochMs = nowMs,
                    reason = summaryOutcome.detail ?: summaryOutcome.reason.name,
                )
                backoffStore.save(nextBackoff)
                return BackgroundSyncOutcome.PcOfflineBackoff(
                    nextIntervalMinutes = nextBackoff.currentIntervalMinutes,
                    consecutiveFailures = nextBackoff.consecutiveOfflineFailures,
                    detail = nextBackoff.lastError,
                )
            }

            is BridgeCommandOutcome.AuthRejected -> {
                return BackgroundSyncOutcome.AuthRejected(summaryOutcome.reason)
            }

            else -> Unit
        }

        var workingSnapshot = previousSnapshot
        if (summaryOutcome is BridgeCommandOutcome.Done && !summaryOutcome.dataJson.isNullOrBlank()) {
            workingSnapshot = BridgeDeltaReducer.applyDashboardSummary(
                workingSnapshot,
                summaryOutcome.dataJson,
                nowMs,
            )
        }

        val workersOutcome = gateway.sendCommand("workers list")
        if (workersOutcome is BridgeCommandOutcome.AuthRejected) {
            return BackgroundSyncOutcome.AuthRejected(workersOutcome.reason)
        }
        if (workersOutcome is BridgeCommandOutcome.Done && !workersOutcome.dataJson.isNullOrBlank()) {
            workingSnapshot = BridgeDeltaReducer.applyWorkersList(
                workingSnapshot,
                workersOutcome.dataJson,
                nowMs,
            )
        }

        val triageOutcome = gateway.sendCommand("triage list")
        if (triageOutcome is BridgeCommandOutcome.AuthRejected) {
            return BackgroundSyncOutcome.AuthRejected(triageOutcome.reason)
        }
        if (triageOutcome is BridgeCommandOutcome.Done && !triageOutcome.dataJson.isNullOrBlank()) {
            workingSnapshot = BridgeDeltaReducer.applyTriageList(
                workingSnapshot,
                triageOutcome.dataJson,
                nowMs,
            )
        }

        val nightlyOutcome = gateway.sendCommand("report show", mapOf("name" to "nightly"))
        if (nightlyOutcome is BridgeCommandOutcome.AuthRejected) {
            return BackgroundSyncOutcome.AuthRejected(nightlyOutcome.reason)
        }
        if (nightlyOutcome is BridgeCommandOutcome.Done && !nightlyOutcome.dataJson.isNullOrBlank()) {
            workingSnapshot = BridgeDeltaReducer.applyNightlyReport(
                workingSnapshot,
                nightlyOutcome.dataJson,
                nowMs,
            )
        }

        val candidates = mutableListOf<AlertCandidate>()
        if (workingSnapshot != null) {
            snapshotCache.save(workingSnapshot)
            candidates.addAll(
                AlertClassifier.classifySnapshotTransition(previousSnapshot, workingSnapshot, nowMs, appText),
            )
        }

        val dailyWatchOutcome = gateway.sendCommand("report show", mapOf("name" to "daily-watch"))
        if (dailyWatchOutcome is BridgeCommandOutcome.AuthRejected) {
            return BackgroundSyncOutcome.AuthRejected(dailyWatchOutcome.reason)
        }
        if (dailyWatchOutcome is BridgeCommandOutcome.Done && !dailyWatchOutcome.dataJson.isNullOrBlank()) {
            candidates.addAll(
                AlertClassifier.classifyStoreCrashAlerts(dailyWatchOutcome.dataJson, nowMs, appText),
            )
        }

        val sessionsOutcome = gateway.sendCommand("sessions list")
        if (sessionsOutcome is BridgeCommandOutcome.AuthRejected) {
            return BackgroundSyncOutcome.AuthRejected(sessionsOutcome.reason)
        }
        if (sessionsOutcome is BridgeCommandOutcome.Done && !sessionsOutcome.dataJson.isNullOrBlank()) {
            candidates.addAll(
                AlertClassifier.classifySessionWaitingFromListJson(sessionsOutcome.dataJson, nowMs, appText),
            )
        }

        val report = dispatcher.dispatch(
            candidates = candidates,
            settings = settings,
            hasPermission = hasPermission,
            nowEpochMs = nowMs,
        )
        val resetBackoff = BackgroundSyncPolicy.onSyncSuccess(currentBackoff, nowMs)
        backoffStore.save(resetBackoff)
        return BackgroundSyncOutcome.Synced(
            report = report,
            nextIntervalMinutes = resetBackoff.currentIntervalMinutes,
        )
    }
}
