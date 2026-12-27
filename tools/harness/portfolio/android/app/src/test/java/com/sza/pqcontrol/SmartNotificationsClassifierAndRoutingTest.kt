package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.domain.build.BuildReadyEvent
import com.sza.pqcontrol.domain.model.ActiveWorkerSnapshot
import com.sza.pqcontrol.domain.model.InboxApprovalCounts
import com.sza.pqcontrol.domain.model.NightlyHealthDot
import com.sza.pqcontrol.domain.model.NightlyHealthStatus
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.ProviderLimitHold
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
import com.sza.pqcontrol.domain.notifications.AlertChannel
import com.sza.pqcontrol.domain.notifications.AlertClassifier
import com.sza.pqcontrol.domain.notifications.AlertDeepLink
import com.sza.pqcontrol.domain.notifications.AlertIntentContract
import com.sza.pqcontrol.domain.notifications.AtomicFileAlertDeduplicationStore
import com.sza.pqcontrol.domain.notifications.InMemoryAlertDeduplicationStore
import com.sza.pqcontrol.domain.notifications.NotificationSettings
import com.sza.pqcontrol.domain.notifications.QuietHoursConfig
import com.sza.pqcontrol.domain.notifications.QuietHoursEvaluator
import com.sza.pqcontrol.domain.notifications.SmartNotificationDispatcher
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.LocalDateTime
import java.time.ZoneOffset

class SmartNotificationsClassifierAndRoutingTest {

    @Test
    fun classifiesAllSevenDedicatedAlertChannels() {
        val nowMs = 1_766_600_000_000L
        val prev = PortfolioSnapshot(
            lastSyncedAtEpochMs = nowMs - 60_000L,
            runState = PortfolioRunState.ACTIVE,
            activeWorkerCount = 1,
            nightlyHealth = listOf(NightlyHealthDot("alpha", NightlyHealthStatus.GREEN, nowMs - 86_400_000L, 0)),
            workers = listOf(
                ActiveWorkerSnapshot(
                    slotId = "1",
                    projectKey = "alpha",
                    ticketId = "ALPH-0001",
                    ticketTitle = "Task",
                    provider = "claude",
                    model = "sonnet",
                    phase = "implement",
                    startedAtEpochMs = nowMs - 10_000L,
                    lastHeartbeatEpochMs = nowMs - 2_000L,
                    isStalled = false,
                ),
            ),
            providerLimits = listOf(ProviderLimitHold("claude", "default", ProviderPoolStatus.READY)),
            inboxSummary = InboxApprovalCounts(pendingApprovals = 1, pendingQuestions = 0, pendingOwnerActions = 0),
        )
        val curr = prev.copy(
            lastSyncedAtEpochMs = nowMs,
            nightlyHealth = listOf(NightlyHealthDot("alpha", NightlyHealthStatus.RED, nowMs, 2)),
            workers = listOf(prev.workers[0].copy(isStalled = true, lastStepLine = "No output for 15 min")),
            providerLimits = listOf(
                ProviderLimitHold("claude", "default", ProviderPoolStatus.LIMIT_HELD, "Quota hit", nowMs + 3_600_000L),
            ),
            inboxSummary = InboxApprovalCounts(pendingApprovals = 2, pendingQuestions = 1, pendingOwnerActions = 1),
        )

        val ruText = XmlAppText("values-ru")
        val enText = XmlAppText()
        val snapshotAlerts = AlertClassifier.classifySnapshotTransition(prev, curr, nowMs, ruText)
        assertTrue(snapshotAlerts.any { it.channel == AlertChannel.RED_NIGHTLY })
        assertTrue(snapshotAlerts.any { it.channel == AlertChannel.STALLED_WORKERS })
        assertTrue(snapshotAlerts.any { it.channel == AlertChannel.PROVIDER_LIMITS })
        assertTrue(snapshotAlerts.any { it.channel == AlertChannel.OWNER_QUESTIONS_APPROVALS })

        val dailyWatchJson = """
            {
              "name": "daily-watch",
              "categories": [
                {
                  "category": "StoreHealth",
                  "count": 1,
                  "alerts": [
                    {
                      "dedupKey": "play-crash-alpha-1",
                      "repo": "alpha",
                      "title": "Crash spike on Google Play",
                      "detail": "Crash rate crossed threshold.",
                      "severity": "critical",
                      "sourceFeed": "play-vitals"
                    }
                  ]
                }
              ]
            }
        """.trimIndent()
        val storeAlerts = AlertClassifier.classifyStoreCrashAlerts(dailyWatchJson, nowMs, ruText)
        assertEquals(1, storeAlerts.size)
        assertEquals(AlertChannel.STORE_CRASH_ALERTS, storeAlerts[0].channel)

        val buildReady = AlertClassifier.classifyBuildReady(
            BuildReadyEvent(
                projectKey = "alpha",
                projectName = "Alpha App",
                buildId = "bld-42",
                version = "26.12.25",
                apkFileName = "alpha-debug.apk",
                localApkPath = "/tmp/alpha-debug.apk",
                verifiedSha256 = "abcdef0123456789abcdef0123456789",
                sizeBytes = 10_000L,
                readyAtEpochMs = nowMs,
            ),
            ruText,
        )
        assertEquals(AlertChannel.BUILD_READY, buildReady.channel)
        assertTrue(buildReady.title.contains("Сборка готова"))
        assertTrue(buildReady.deepLink is AlertDeepLink.InstallBuildSheet)
        for (channel in AlertChannel.entries) {
            assertTrue("channelId must remain pq_alerts_*", channel.channelId.startsWith("pq_alerts_"))
            assertTrue("displayName must be Cyrillic for ${channel.name}", ruText.get(channel.displayNameRes).any { it in '\u0400'..'\u04FF' })
            assertTrue("description must be Cyrillic for ${channel.name}", ruText.get(channel.descriptionRes).any { it in '\u0400'..'\u04FF' })
            assertFalse("displayName must be English in default set for ${channel.name}", enText.get(channel.displayNameRes).any { it in '\u0400'..'\u04FF' })
            assertFalse("description must be English in default set for ${channel.name}", enText.get(channel.descriptionRes).any { it in '\u0400'..'\u04FF' })
        }

        val waitingEvent = WireStreamEvent(
            seq = 17L,
            topic = "terminal",
            eventType = "terminal.state",
            projectKey = "alpha",
            entityId = "sess-9",
            dataJson = """{"sessionId":"sess-9","state":"waiting","reason":"Agent waiting for owner reply"}""",
        )
        val sessionAlerts = AlertClassifier.classifySessionWaitingReply(waitingEvent, nowMs, ruText)
        assertEquals(1, sessionAlerts.size)
        assertEquals(AlertChannel.SESSION_WAITING_REPLY, sessionAlerts[0].channel)
    }

    @Test
    fun roundTripsChannelRoutingAndDeepLinkIntentExtrasForAllRoutes() {
        val pairs = listOf(
            AlertChannel.RED_NIGHTLY to AlertDeepLink.NightlyHealth("alpha"),
            AlertChannel.STALLED_WORKERS to AlertDeepLink.LiveWorkers("2", "alpha"),
            AlertChannel.PROVIDER_LIMITS to AlertDeepLink.ProviderLimits("claude", "default"),
            AlertChannel.STORE_CRASH_ALERTS to AlertDeepLink.StoreCrashReport("alpha", "crash-1"),
            AlertChannel.BUILD_READY to AlertDeepLink.InstallBuildSheet("alpha", "bld-7"),
            AlertChannel.SESSION_WAITING_REPLY to AlertDeepLink.RemoteSessionWaiting("sess-4", "beta"),
            AlertChannel.OWNER_QUESTIONS_APPROVALS to AlertDeepLink.OwnerTriageInbox("APPROVALS", "ALPH-0010"),
        )
        for ((channel, link) in pairs) {
            val extras = AlertIntentContract.toExtrasMap(channel, link)
            assertEquals(channel.channelId, extras[AlertIntentContract.EXTRA_CHANNEL])
            val parsed = AlertIntentContract.parseDeepLink(extras)
            assertNotNull("Expected parsed deep link for $channel", parsed)
            assertEquals(link, parsed)
        }
        assertNull(AlertIntentContract.parseDeepLink(mapOf(AlertIntentContract.EXTRA_ROUTE to "install_build")))
        assertNull(AlertIntentContract.parseDeepLink(mapOf(AlertIntentContract.EXTRA_ROUTE to "unknown")))
    }

    @Test
    fun evaluatesQuietHoursIncludingMidnightWrapAround() {
        val overnight = QuietHoursConfig(enabled = true, startMinuteOfDay = 22 * 60, endMinuteOfDay = 8 * 60)
        assertTrue(QuietHoursEvaluator.isQuietAt(overnight, 22 * 60))
        assertTrue(QuietHoursEvaluator.isQuietAt(overnight, 23 * 60 + 59))
        assertTrue(QuietHoursEvaluator.isQuietAt(overnight, 0))
        assertTrue(QuietHoursEvaluator.isQuietAt(overnight, 7 * 60 + 59))
        assertFalse(QuietHoursEvaluator.isQuietAt(overnight, 8 * 60))
        assertFalse(QuietHoursEvaluator.isQuietAt(overnight, 14 * 60))

        val sameDay = QuietHoursConfig(enabled = true, startMinuteOfDay = 13 * 60, endMinuteOfDay = 15 * 60)
        assertFalse(QuietHoursEvaluator.isQuietAt(sameDay, 12 * 60 + 59))
        assertTrue(QuietHoursEvaluator.isQuietAt(sameDay, 13 * 60))
        assertTrue(QuietHoursEvaluator.isQuietAt(sameDay, 14 * 60 + 30))
        assertFalse(QuietHoursEvaluator.isQuietAt(sameDay, 15 * 60))

        val disabled = overnight.copy(enabled = false)
        assertFalse(QuietHoursEvaluator.isQuietAt(disabled, 23 * 60))

        val equalBounds = QuietHoursConfig(enabled = true, startMinuteOfDay = 9 * 60, endMinuteOfDay = 9 * 60)
        assertFalse(QuietHoursEvaluator.isQuietAt(equalBounds, 9 * 60))
    }

    @Test
    fun deduplicationStoreSuppressesRepeatsPersistsAtomicallyAndDoesNotBurnDuringQuietHours() {
        val tempFile = File.createTempFile("pq_dedup_test", ".json")
        tempFile.deleteOnExit()
        try {
            val store = AtomicFileAlertDeduplicationStore(tempFile, cooldownMs = 60_000L, maxEntries = 3)
            val quietEpoch = LocalDateTime.of(2026, 12, 25, 23, 0).toInstant(ZoneOffset.UTC).toEpochMilli()
            val awakeEpoch = LocalDateTime.of(2026, 12, 26, 10, 0).toInstant(ZoneOffset.UTC).toEpochMilli()
            val posted = mutableListOf<String>()

            val dispatcher = SmartNotificationDispatcher(
                dedupStore = store,
                poster = { candidate ->
                    posted.add(candidate.dedupKey)
                    true
                },
                zoneIdProvider = { ZoneOffset.UTC },
            )
            val alert = AlertClassifier.classifyBuildReady(
                BuildReadyEvent("alpha", "Alpha", "b1", "1.0", "a.apk", "/tmp/a.apk", "deadbeef1234", 10L, quietEpoch),
                XmlAppText("values-ru"),
            )
            val settings = NotificationSettings(
                alertsEnabled = true,
                quietHours = QuietHoursConfig(enabled = true, startMinuteOfDay = 22 * 60, endMinuteOfDay = 8 * 60),
            )

            // Suppressed by quiet hours without burning dedup key.
            val quietReport = dispatcher.dispatch(listOf(alert), settings, hasPermission = true, nowEpochMs = quietEpoch)
            assertEquals(0, quietReport.dispatchedCount)
            assertEquals(1, quietReport.suppressedByQuietHours)
            assertEquals(0, store.entryCount())

            // Dispatches once awake.
            val awakeReport1 = dispatcher.dispatch(listOf(alert), settings, hasPermission = true, nowEpochMs = awakeEpoch)
            assertEquals(1, awakeReport1.dispatchedCount)
            assertEquals(1, posted.size)

            // Duplicate inside cooldown is suppressed.
            val awakeReport2 = dispatcher.dispatch(listOf(alert), settings, hasPermission = true, nowEpochMs = awakeEpoch + 10_000L)
            assertEquals(0, awakeReport2.dispatchedCount)
            assertEquals(1, awakeReport2.suppressedByDedup)

            // Reloads cleanly from disk and re-dispatches after cooldown expires.
            val reloaded = AtomicFileAlertDeduplicationStore(tempFile, cooldownMs = 60_000L, maxEntries = 3)
            reloaded.load()
            assertFalse(reloaded.shouldDispatch(alert.dedupKey, awakeEpoch + 30_000L))
            assertTrue(reloaded.shouldDispatch(alert.dedupKey, awakeEpoch + 61_000L))

            // Corrupt JSON recovers safely.
            tempFile.writeText("{corrupt json", Charsets.UTF_8)
            val recovered = AtomicFileAlertDeduplicationStore(tempFile, cooldownMs = 60_000L, maxEntries = 3)
            recovered.load()
            assertEquals(0, recovered.entryCount())

            // Max-entry pruning.
            val mem = InMemoryAlertDeduplicationStore(cooldownMs = 60_000L, maxEntries = 2)
            mem.recordDispatched("k1", 1000L)
            mem.recordDispatched("k2", 2000L)
            mem.recordDispatched("k3", 3000L)
            assertEquals(2, mem.entryCount())
            assertTrue(mem.shouldDispatch("k1", 3100L))
            assertFalse(mem.shouldDispatch("k3", 3100L))
        } finally {
            tempFile.delete()
        }
    }
}
