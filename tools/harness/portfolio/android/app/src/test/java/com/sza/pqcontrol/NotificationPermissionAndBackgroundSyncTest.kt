package com.sza.pqcontrol

import com.sza.pqcontrol.data.cache.PortfolioSnapshotCache
import com.sza.pqcontrol.data.cache.SnapshotCacheReadResult
import com.sza.pqcontrol.data.cache.SnapshotCacheState
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.notifications.AlertChannel
import com.sza.pqcontrol.domain.notifications.BackgroundDeltaSyncRunner
import com.sza.pqcontrol.domain.notifications.BackgroundSyncGateway
import com.sza.pqcontrol.domain.notifications.BackgroundSyncOutcome
import com.sza.pqcontrol.domain.notifications.BackgroundSyncPolicy
import com.sza.pqcontrol.domain.notifications.InMemoryAlertDeduplicationStore
import com.sza.pqcontrol.domain.notifications.InMemorySyncBackoffStore
import com.sza.pqcontrol.domain.notifications.NotificationPermissionDecision
import com.sza.pqcontrol.domain.notifications.NotificationPermissionPolicy
import com.sza.pqcontrol.domain.notifications.NotificationPermissionTrigger
import com.sza.pqcontrol.domain.notifications.NotificationSettings
import com.sza.pqcontrol.domain.notifications.PERMISSION_POST_NOTIFICATIONS
import com.sza.pqcontrol.domain.notifications.SmartNotificationDispatcher
import com.sza.pqcontrol.domain.notifications.SyncBackoffState
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NotificationPermissionAndBackgroundSyncTest {
    private class InMemoryPortfolioSnapshotCache : PortfolioSnapshotCache {
        private val flow = MutableStateFlow(SnapshotCacheState())
        override val state: StateFlow<SnapshotCacheState> = flow.asStateFlow()

        override suspend fun load(): SnapshotCacheReadResult =
            flow.value.snapshot?.let { SnapshotCacheReadResult.Hit(it) } ?: SnapshotCacheReadResult.Empty

        override suspend fun save(snapshot: PortfolioSnapshot) {
            flow.value = SnapshotCacheState(snapshot = snapshot)
        }

        override suspend fun clear() {
            flow.value = SnapshotCacheState(snapshot = null)
        }
    }

    @Test
    fun enforcesJustInTimePostNotificationsPermissionOnApi33Plus() {
        assertEquals(
            NotificationPermissionDecision.AlreadyGranted,
            NotificationPermissionPolicy.decide(32, isGranted = false, NotificationPermissionTrigger.ENABLE_ALERTS_TOGGLE),
        )
        assertEquals(
            NotificationPermissionDecision.DoNotRequestAtLaunch,
            NotificationPermissionPolicy.decide(33, isGranted = false, NotificationPermissionTrigger.APP_LAUNCH),
        )
        assertEquals(
            NotificationPermissionDecision.RequestRuntimePermission(PERMISSION_POST_NOTIFICATIONS),
            NotificationPermissionPolicy.decide(34, isGranted = false, NotificationPermissionTrigger.ENABLE_ALERTS_TOGGLE),
        )
        assertEquals(
            NotificationPermissionDecision.RequestRuntimePermission(PERMISSION_POST_NOTIFICATIONS),
            NotificationPermissionPolicy.decide(35, isGranted = false, NotificationPermissionTrigger.EXPLICIT_SETUP_PROMPT),
        )
        assertEquals(
            NotificationPermissionDecision.AlreadyGranted,
            NotificationPermissionPolicy.decide(35, isGranted = true, NotificationPermissionTrigger.ENABLE_ALERTS_TOGGLE),
        )

        val ruText = XmlAppText("values-ru")
        val declined = NotificationPermissionPolicy.deniedGuidance(permanentlyDenied = false, appText = ruText)
        val blocked = NotificationPermissionPolicy.deniedGuidance(permanentlyDenied = true, appText = ruText)
        assertTrue(declined.contains("Главная панель"))
        assertTrue(blocked.contains("Настройки уведомлений"))
    }

    @Test
    fun computesAdaptiveExponentialBackoffAndEnforcesBatteryFriendlyWorkSpec() {
        var state = SyncBackoffState()
        val observed = mutableListOf<Long>()
        repeat(6) { idx ->
            state = BackgroundSyncPolicy.onPcOfflineOrUnreachable(state, 1_000L * (idx + 1), "pc-asleep")
            observed.add(state.currentIntervalMinutes)
        }
        assertEquals(listOf(15L, 30L, 60L, 120L, 240L, 240L), observed)
        assertEquals(6, state.consecutiveOfflineFailures)

        val spec = BackgroundSyncPolicy.buildWorkSpec(state)
        assertTrue(spec.requiresConnectedNetwork)
        assertTrue(spec.requiresBatteryNotLow)
        assertFalse(spec.usesWakeLock)
        assertTrue(spec.repeatIntervalMinutes >= 15L)

        val reset = BackgroundSyncPolicy.onSyncSuccess(state, 99_000L)
        assertEquals(0, reset.consecutiveOfflineFailures)
        assertEquals(15L, reset.currentIntervalMinutes)

        assertFalse(BackgroundSyncPolicy.shouldSchedule(isPaired = false, isRevoked = false, NotificationSettings()))
        assertFalse(BackgroundSyncPolicy.shouldSchedule(isPaired = true, isRevoked = true, NotificationSettings()))
        assertFalse(
            BackgroundSyncPolicy.shouldSchedule(
                isPaired = true,
                isRevoked = false,
                NotificationSettings(backgroundSyncEnabled = false),
            ),
        )
        assertTrue(BackgroundSyncPolicy.shouldSchedule(isPaired = true, isRevoked = false, NotificationSettings()))
    }

    @Test
    fun runnerBacksOffWhenPcIsOfflineAndDispatchesEnabledChannelsWhenOnline() = runTest {
        val cache = InMemoryPortfolioSnapshotCache()
        val backoffStore = InMemorySyncBackoffStore()
        val dedup = InMemoryAlertDeduplicationStore()
        val posted = mutableListOf<AlertChannel>()
        val dispatcher = SmartNotificationDispatcher(
            dedupStore = dedup,
            poster = { alert ->
                posted.add(alert.channel)
                true
            },
        )

        val offlineGateway = object : BackgroundSyncGateway {
            override fun isPairedAndActive(): Boolean = true
            override suspend fun sendCommand(verb: String, args: Map<String, String>): BridgeCommandOutcome =
                BridgeCommandOutcome.Offline(OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "PC asleep")
        }
        val ruText = XmlAppText("values-ru")
        val offlineRunner = BackgroundDeltaSyncRunner(offlineGateway, cache, backoffStore, dispatcher, appText = ruText) { 10_000L }
        val offlineOutcome = offlineRunner.runOnce(NotificationSettings(alertsEnabled = true), hasPermission = true)
        assertTrue(offlineOutcome is BackgroundSyncOutcome.PcOfflineBackoff)
        assertEquals(1, backoffStore.load().consecutiveOfflineFailures)

        val onlineGateway = object : BackgroundSyncGateway {
            override fun isPairedAndActive(): Boolean = true
            override suspend fun sendCommand(verb: String, args: Map<String, String>): BridgeCommandOutcome {
                val json = when (verb) {
                    "dashboard summary" -> """{"paused":false,"globalStop":false,"activeWorkers":1}"""
                    "workers list" -> """{"count":1,"workers":[{"slot":"1","repo":"alpha","ticketId":"ALPH-1","alertLevel":"warning","summary":"quiet 12m"}]}"""
                    "triage list" -> """{"counts":{"approvals":1,"questions":1,"ownerActions":0}}"""
                    "report show" -> if (args["name"] == "nightly") {
                        """{"nightly":[{"repo":"alpha","status":"red","failureCount":1}]}"""
                    } else {
                        """{"categories":[{"category":"StoreHealth","alerts":[{"dedupKey":"k1","repo":"alpha","title":"Crash alert","detail":"Play crash spike","severity":"critical"}]}]}"""
                    }
                    "sessions list" -> """{"sessions":[{"sessionId":"s1","projectKey":"alpha","waiting":true,"title":"Awaiting input"}]}"""
                    else -> "{}"
                }
                return BridgeCommandOutcome.Done("req-1", json, "ok")
            }
        }
        val onlineRunner = BackgroundDeltaSyncRunner(onlineGateway, cache, backoffStore, dispatcher, appText = ruText) { 20_000L }
        val settings = NotificationSettings(
            alertsEnabled = true,
            enabledChannels = setOf(
                AlertChannel.RED_NIGHTLY,
                AlertChannel.STORE_CRASH_ALERTS,
                AlertChannel.SESSION_WAITING_REPLY,
            ),
        )
        val onlineOutcome = onlineRunner.runOnce(settings, hasPermission = true)
        assertTrue(onlineOutcome is BackgroundSyncOutcome.Synced)
        assertEquals(0, backoffStore.load().consecutiveOfflineFailures)
        assertEquals(15L, backoffStore.load().currentIntervalMinutes)
        assertNotNull(cache.state.value.snapshot)
        assertTrue(posted.contains(AlertChannel.RED_NIGHTLY))
        assertTrue(posted.contains(AlertChannel.STORE_CRASH_ALERTS))
        assertTrue(posted.contains(AlertChannel.SESSION_WAITING_REPLY))
        assertFalse(posted.contains(AlertChannel.STALLED_WORKERS))
    }
}
