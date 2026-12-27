package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.BridgeDeltaReducer
import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.data.cache.AtomicFilePortfolioSnapshotCache
import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.domain.model.ActiveWorkerSnapshot
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.InboxApprovalCounts
import com.sza.pqcontrol.domain.model.NightlyHealthDot
import com.sza.pqcontrol.domain.model.NightlyHealthStatus
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.ProviderLimitHold
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
import com.sza.pqcontrol.ui.home.HomeBannerKind
import com.sza.pqcontrol.ui.home.HomeQuickCaptureRouter
import com.sza.pqcontrol.ui.home.HomeSteeringController
import com.sza.pqcontrol.ui.home.MissionControlHomeReducer
import com.sza.pqcontrol.ui.home.ProviderQuotaCountdownFormatter
import com.sza.pqcontrol.ui.home.QuickCaptureTarget
import com.sza.pqcontrol.ui.home.SteeringCommandGateway
import com.sza.pqcontrol.ui.home.SteeringDispatchResult
import com.sza.pqcontrol.ui.home.StopConfirmationState
import com.sza.pqcontrol.ui.shell.VoiceCaptureSeam
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.time.ZoneOffset

class MissionControlHomeReducerTest {
    private val appText = XmlAppText("values-ru")

    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun richSnapshot(
        runState: PortfolioRunState = PortfolioRunState.ACTIVE,
        lastSyncedAt: Long = 1_798_000_000_000L,
    ): PortfolioSnapshot = PortfolioSnapshot(
        schemaVersion = 1,
        snapshotSeq = 20L,
        lastSyncedAtEpochMs = lastSyncedAt,
        runState = runState,
        activeWorkerCount = 2,
        workers = listOf(
            ActiveWorkerSnapshot(
                slotId = "r1",
                projectKey = "canon",
                ticketId = "CANONR-1026",
                ticketTitle = "Mission Control Home",
                provider = "gemini",
                model = "pro",
                phase = "implement",
                startedAtEpochMs = lastSyncedAt - 60_000L,
                lastHeartbeatEpochMs = lastSyncedAt - 1_000L,
                isStalled = false,
            ),
            ActiveWorkerSnapshot(
                slotId = "r2",
                projectKey = "fms-a",
                ticketId = "FMSA-0010",
                ticketTitle = "Grid fix",
                provider = "codex",
                model = "terra",
                phase = "verify",
                startedAtEpochMs = lastSyncedAt - 300_000L,
                lastHeartbeatEpochMs = lastSyncedAt - 120_000L,
                isStalled = true,
            ),
        ),
        providerLimits = listOf(
            ProviderLimitHold(
                provider = "gemini",
                pool = "primary",
                status = ProviderPoolStatus.READY,
            ),
            ProviderLimitHold(
                provider = "codex",
                pool = "default",
                status = ProviderPoolStatus.LIMIT_HELD,
                reason = "Rate limit window",
                resetAtEpochMs = lastSyncedAt + 249_000L,
            ),
            ProviderLimitHold(
                provider = "claude",
                pool = "default",
                status = ProviderPoolStatus.OFF,
            ),
        ),
        nightlyHealth = listOf(
            NightlyHealthDot("canon", NightlyHealthStatus.GREEN, lastSyncedAt, 0),
            NightlyHealthDot("fms-a", NightlyHealthStatus.RED, lastSyncedAt, 2),
            NightlyHealthDot("fms-win", NightlyHealthStatus.STALE, lastSyncedAt - 86_400_000L, 0),
        ),
        inboxSummary = InboxApprovalCounts(
            pendingInbox = 1,
            pendingApprovals = 2,
            pendingQuestions = 3,
            pendingOwnerActions = 1,
            pendingDeviceTests = 4,
        ),
    )

    @Test
    fun reducesHomeUiStateFromLiveSnapshotAndDeltas() {
        val now = 1_798_000_000_000L
        val connectedLan = ConnectionState.Connected(
            endpointKind = EndpointKind.LAN,
            host = "192.168.1.50",
            port = 48443,
            lastUpdatedAtEpochMs = now,
        )

        val activeUi = MissionControlHomeReducer.reduce(
            appText = appText,
            snapshot = richSnapshot(PortfolioRunState.ACTIVE, now),
            connectionState = connectedLan,
            queuedCaptureCount = 0,
            nowEpochMs = now,
            voiceSeamAvailable = true,
            zoneId = ZoneOffset.UTC,
        )
        assertEquals(HomeBannerKind.ACTIVE, activeUi.statusBanner.kind)
        assertEquals("Активно", activeUi.statusBanner.title)
        assertEquals("Активно", activeUi.statusBanner.cueLabel)
        assertEquals("Онлайн через LAN", activeUi.statusBanner.endpointLabel)
        assertFalse(activeUi.statusBanner.isOffline)
        assertEquals(2, activeUi.workerChip.activeCount)
        assertEquals(1, activeUi.workerChip.stalledCount)
        assertEquals("Застряли: 1", activeUi.workerChip.detail)
        assertEquals(1, activeUi.quotaStrip.readyCount)
        assertEquals(1, activeUi.quotaStrip.limitHeldCount)
        assertEquals(1, activeUi.quotaStrip.offCount)
        assertTrue(activeUi.quotaStrip.hasActiveCountdown)
        assertEquals("Готово: 1 | На лимите: 1 | Выкл.: 1", activeUi.quotaStrip.summaryLine)
        assertEquals(1, activeUi.nightlyHealth.greenCount)
        assertEquals(1, activeUi.nightlyHealth.redCount)
        assertEquals(1, activeUi.nightlyHealth.staleCount)
        assertEquals(11, activeUi.inboxBadge.totalPending)
        assertTrue(activeUi.steering.canPause)
        assertFalse(activeUi.steering.canResume)
        assertTrue(activeUi.steering.canStop)
        assertTrue(activeUi.steering.quickCaptureEnabled)
        assertNull(activeUi.steering.liveControlsDisabledReason)

        val pausedUi = MissionControlHomeReducer.reduce(
            appText = appText,
            snapshot = richSnapshot(PortfolioRunState.PAUSED, now),
            connectionState = connectedLan,
            queuedCaptureCount = 0,
            nowEpochMs = now,
            voiceSeamAvailable = false,
            zoneId = ZoneOffset.UTC,
        )
        assertEquals(HomeBannerKind.PAUSED, pausedUi.statusBanner.kind)
        assertEquals("На паузе", pausedUi.statusBanner.cueLabel)
        assertFalse(pausedUi.steering.canPause)
        assertTrue(pausedUi.steering.canResume)
        assertTrue(pausedUi.steering.canStop)

        val stoppedUi = MissionControlHomeReducer.reduce(
            appText = appText,
            snapshot = richSnapshot(PortfolioRunState.STOPPED, now),
            connectionState = connectedLan,
            queuedCaptureCount = 0,
            nowEpochMs = now,
            voiceSeamAvailable = false,
            zoneId = ZoneOffset.UTC,
        )
        assertEquals(HomeBannerKind.STOPPED, stoppedUi.statusBanner.kind)
        assertEquals("Остановлено", stoppedUi.statusBanner.cueLabel)
        assertFalse(stoppedUi.steering.canPause)
        assertTrue(stoppedUi.steering.canResume)
        assertFalse(stoppedUi.steering.canStop)
    }

    @Test
    fun formatsProviderLimitCountdownsAccurately() {
        val now = 1_798_000_000_000L
        assertEquals("Время сброса неизвестно", ProviderQuotaCountdownFormatter.format(null, now, appText))
        assertEquals("Сброс сейчас", ProviderQuotaCountdownFormatter.format(now, now, appText))
        assertEquals("Сброс сейчас", ProviderQuotaCountdownFormatter.format(now - 5_000L, now, appText))
        assertEquals("Сброс через 45 с", ProviderQuotaCountdownFormatter.format(now + 45_000L, now, appText))
        assertEquals("Сброс через 4 мин 09 с", ProviderQuotaCountdownFormatter.format(now + 249_000L, now, appText))
        assertEquals("Сброс через 2 ч 15 мин", ProviderQuotaCountdownFormatter.format(now + 8_100_000L, now, appText))
    }

    @Test
    fun offlineAndAirplaneModeShowCachedBannerAndGateLiveSteeringWithPlainReason() {
        val cachedAt = 1_798_000_000_000L
        val snapshot = richSnapshot(PortfolioRunState.ACTIVE, cachedAt)
        val states = listOf(
            ConnectionState.Offline(cachedAt, OfflineReason.AIRPLANE_MODE),
            ConnectionState.Offline(cachedAt, OfflineReason.NO_NETWORK),
            ConnectionState.Unpaired,
            ConnectionState.AuthRejected(AuthRejectionKind.REVOKED_DEVICE, "Device revoked", cachedAt),
        )

        states.forEach { state ->
            val ui = MissionControlHomeReducer.reduce(
                appText = appText,
                snapshot = snapshot,
                connectionState = state,
                queuedCaptureCount = 2,
                nowEpochMs = cachedAt + 10_000L,
                voiceSeamAvailable = false,
                zoneId = ZoneOffset.UTC,
            )
            assertEquals(HomeBannerKind.OFFLINE_CACHED, ui.statusBanner.kind)
            assertTrue(ui.statusBanner.title.startsWith("Офлайн - последнее обновление: "))
            assertEquals("Офлайн", ui.statusBanner.cueLabel)
            assertTrue(ui.statusBanner.isOffline)
            assertFalse(ui.steering.canPause)
            assertFalse(ui.steering.canResume)
            assertFalse(ui.steering.canStop)
            assertNotNull(ui.steering.liveControlsDisabledReason)
            assertTrue(ui.steering.liveControlsDisabledReason.orEmpty().isNotBlank())
            assertTrue(ui.steering.quickCaptureEnabled)
        }
    }

    @Test
    fun stopConfirmationFlowRequiresExplicitConfirmAndCannotBypass() = runTest {
        val dir = tempFolder.newFolder("home_steering")
        val cache = AtomicFilePortfolioSnapshotCache(dir.resolve("snapshot.json"))
        val now = 1_798_000_000_000L
        cache.save(richSnapshot(PortfolioRunState.ACTIVE, now))

        val sentVerbs = mutableListOf<String>()
        var nextOutcome: BridgeCommandOutcome = BridgeCommandOutcome.Done("req-1", "{}", "ok")
        val controller = HomeSteeringController(
            appText = appText,
            gateway = SteeringCommandGateway { verb, _ ->
                sentVerbs.add(verb)
                nextOutcome
            },
            snapshotCache = cache,
            clockMs = { now + 5_000L },
        )
        val connected = ConnectionState.Connected(EndpointKind.LAN, "192.168.1.50", 48443, now)
        val offline = ConnectionState.Offline(now, OfflineReason.AIRPLANE_MODE)

        // Cannot bypass confirmation sheet.
        val unconfirmed = controller.confirmStop(connected)
        assertTrue(unconfirmed is SteeringDispatchResult.NotConfirmed)
        assertTrue(sentVerbs.isEmpty())

        // Offline requestStop keeps sheet hidden and sends nothing.
        controller.requestStop(offline, cache.state.value.snapshot)
        assertTrue(controller.state.value.stopConfirmation is StopConfirmationState.Hidden)
        assertTrue(sentVerbs.isEmpty())

        // Connected requestStop opens confirmation sheet without dispatching Stop.
        controller.requestStop(connected, cache.state.value.snapshot)
        val confirming = controller.state.value.stopConfirmation
        assertTrue(confirming is StopConfirmationState.Confirming)
        assertEquals(2, (confirming as StopConfirmationState.Confirming).activeWorkerCount)
        assertTrue(sentVerbs.isEmpty())

        // Cancel dismisses without sending Stop.
        controller.cancelStopConfirmation()
        assertTrue(controller.state.value.stopConfirmation is StopConfirmationState.Hidden)
        assertTrue(sentVerbs.isEmpty())

        // Pause and resume send exact canonical verbs and update cached state.
        val pauseRes = controller.pause(connected)
        assertTrue(pauseRes is SteeringDispatchResult.Applied)
        assertEquals(listOf("queue pause"), sentVerbs)
        assertEquals(PortfolioRunState.PAUSED, cache.state.value.snapshot?.runState)

        val resumeRes = controller.resume(connected)
        assertTrue(resumeRes is SteeringDispatchResult.Applied)
        assertEquals(listOf("queue pause", "queue resume"), sentVerbs)
        assertEquals(PortfolioRunState.ACTIVE, cache.state.value.snapshot?.runState)

        // Confirmed Stop dispatches queue stop once and handles unknown-verb honestly without retrying.
        nextOutcome = BridgeCommandOutcome.BridgeError("unknown-verb", 10, "unknown-verb")
        controller.requestStop(connected, cache.state.value.snapshot)
        val stopUnknown = controller.confirmStop(connected)
        assertTrue(stopUnknown is SteeringDispatchResult.Rejected)
        assertEquals(listOf("queue pause", "queue resume", "queue stop"), sentVerbs)
        assertTrue(controller.state.value.feedbackMessage.orEmpty().contains("не поддерживает удалённую остановку"))

        // Confirmed Stop succeeding transitions cached snapshot to STOPPED.
        nextOutcome = BridgeCommandOutcome.Done("req-stop", "{}", "ok")
        controller.requestStop(connected, cache.state.value.snapshot)
        val stopOk = controller.confirmStop(connected)
        assertTrue(stopOk is SteeringDispatchResult.Applied)
        assertEquals(PortfolioRunState.STOPPED, cache.state.value.snapshot?.runState)
        assertEquals(4, sentVerbs.size)
    }

    @Test
    fun quickCaptureHandoffUsesVoiceSeamWhenAvailableAndFallsBackToOfflineTextQueue() = runTest {
        val voiceOn = object : VoiceCaptureSeam {
            override val isAvailable: Boolean = true
            override fun openVoiceCapture(preselectedProject: String?) = Unit
        }
        val voiceOff = object : VoiceCaptureSeam {
            override val isAvailable: Boolean = false
            override fun openVoiceCapture(preselectedProject: String?) = Unit
        }

        val withSeam = HomeQuickCaptureRouter.resolveAction(voiceOn, "canon")
        assertTrue(withSeam is QuickCaptureTarget.VoiceSeam)
        assertEquals("canon", (withSeam as QuickCaptureTarget.VoiceSeam).preselectedProject)

        val withoutSeam = HomeQuickCaptureRouter.resolveAction(null, "fms-a")
        assertTrue(withoutSeam is QuickCaptureTarget.TextCaptureFallback)
        assertEquals("fms-a", (withoutSeam as QuickCaptureTarget.TextCaptureFallback).preselectedProject)

        val disabledSeam = HomeQuickCaptureRouter.resolveAction(voiceOff, null)
        assertTrue(disabledSeam is QuickCaptureTarget.TextCaptureFallback)

        val queue = AtomicFileOfflineCaptureQueueStore(tempFolder.newFile("home_capture_queue.json"))
        queue.enqueueText("pkt-home-1", "Check nightly failure", "Pixel", 1_798_000_000_000L, project = "canon")
        assertEquals(1, queue.items.value.size)
        assertEquals("pkt-home-1", queue.items.value.single().packetId)
    }

    @Test
    fun deltaReducerAppliesLimitsNightlyAndTriagePayloads() {
        val t0 = 1_798_000_000_000L
        val triageJson = """
            {
              "counts": {
                "approvals": 2,
                "questions": 5,
                "ownerActions": 1,
                "deviceTests": 3,
                "totalWaiting": 11
              }
            }
        """.trimIndent()
        val s1 = BridgeDeltaReducer.applyTriageList(null, triageJson, t0)
        assertEquals(2, s1.inboxSummary.pendingApprovals)
        assertEquals(5, s1.inboxSummary.pendingQuestions)
        assertEquals(1, s1.inboxSummary.pendingOwnerActions)
        assertEquals(3, s1.inboxSummary.pendingDeviceTests)
        assertEquals(11, s1.inboxSummary.totalPending)

        val nightlyJson = """
            {
              "rows": [
                { "repo": "fms-a", "state": "red", "isStale": false, "lastRunAtUtc": "2026-12-25T10:00:00Z", "failures": ["test1", "test2"] },
                { "repo": "canon", "state": "green", "isStale": false, "lastRunAtUtc": "2026-12-25T11:00:00Z", "failures": [] },
                { "repo": "fms-win", "state": "green", "isStale": true, "lastRunAtUtc": "2026-12-20T11:00:00Z", "failures": [] }
              ]
            }
        """.trimIndent()
        val s2 = BridgeDeltaReducer.applyNightlyReport(s1, nightlyJson, t0 + 1_000L)
        assertEquals(3, s2.nightlyHealth.size)
        assertEquals("canon", s2.nightlyHealth[0].projectKey)
        assertEquals(NightlyHealthStatus.GREEN, s2.nightlyHealth[0].status)
        assertEquals(NightlyHealthStatus.RED, s2.nightlyHealth[1].status)
        assertEquals(2, s2.nightlyHealth[1].failureCount)
        assertEquals(NightlyHealthStatus.STALE, s2.nightlyHealth[2].status)

        val s3 = BridgeDeltaReducer.applyStreamEvent(
            current = s2,
            event = WireStreamEvent(
                seq = 50L,
                topic = "portfolio",
                eventType = "limits.delta",
                dataJson = """{"providerLimits":[{"provider":"gemini","pool":"primary","status":"limit_held","reason":"Quota hit","resetAtUtc":"2026-12-25T12:00:00Z"}]}""",
            ),
            nowEpochMs = t0 + 2_000L,
        )!!
        assertEquals(50L, s3.snapshotSeq)
        assertEquals(1, s3.providerLimits.size)
        assertEquals(ProviderPoolStatus.LIMIT_HELD, s3.providerLimits.single().status)
        assertEquals(
            java.time.Instant.parse("2026-12-25T12:00:00Z").toEpochMilli(),
            s3.providerLimits.single().resetAtEpochMs,
        )

        // C# DateTimeOffset.ToString("O") emits "+00:00" (and non-UTC offsets like "+01:00") with 7 fractional digits.
        val s4 = BridgeDeltaReducer.applyStreamEvent(
            current = s3,
            event = WireStreamEvent(
                seq = 51L,
                topic = "portfolio",
                eventType = "limits.delta",
                dataJson = """{"providerLimits":[
                    {"provider":"openai","pool":"codex","status":"limit-held","reason":"quota limit (log)","resetAtUtc":"2026-12-26T20:15:19.6686991+00:00"},
                    {"provider":"gemini","pool":"gemini","status":"limit-held","reason":"quota limit (log)","resetAtUtc":"2026-12-26T21:15:19.6686991+01:00"}
                ]}""",
            ),
            nowEpochMs = t0 + 2_500L,
        )!!
        val expectedMs = java.time.OffsetDateTime.parse("2026-12-26T20:15:19.6686991+00:00").toInstant().toEpochMilli()
        val codexLimit = s4.providerLimits.single { it.pool == "codex" }
        val geminiLimit = s4.providerLimits.single { it.pool == "gemini" }
        assertEquals(expectedMs, codexLimit.resetAtEpochMs)
        assertEquals(expectedMs, geminiLimit.resetAtEpochMs)

        // Stale seq is ignored.
        assertNull(
            BridgeDeltaReducer.applyStreamEvent(
                current = s4,
                event = WireStreamEvent(
                    seq = 49L,
                    topic = "portfolio",
                    eventType = "triage.delta",
                    dataJson = """{"counts":{"approvals":99}}""",
                ),
                nowEpochMs = t0 + 3_000L,
            ),
        )
    }
}
