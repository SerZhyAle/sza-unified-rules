package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.domain.model.ActiveWorkerSnapshot
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.DoubleConfirmationProof
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.ProviderLimitHold
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
import com.sza.pqcontrol.domain.workers.ForceKillGuard
import com.sza.pqcontrol.domain.workers.ForceKillStep
import com.sza.pqcontrol.domain.workers.LiveWorkerFeedStore
import com.sza.pqcontrol.domain.workers.WorkerBridgeCommandDispatcher
import com.sza.pqcontrol.domain.workers.WorkerDurationFormatter
import com.sza.pqcontrol.domain.workers.WorkerEmptyReason
import com.sza.pqcontrol.domain.workers.WorkerEmptyReasonResolver
import com.sza.pqcontrol.domain.workers.WorkerHealthEvaluator
import com.sza.pqcontrol.domain.workers.WorkerHealthSeverity
import com.sza.pqcontrol.domain.workers.WorkerSteeringController
import com.sza.pqcontrol.domain.workers.WorkerSteeringFeedbackTone
import com.sza.pqcontrol.domain.workers.WorkerTimestampFormatter
import kotlinx.coroutines.runBlocking
import java.time.Instant
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveWorkersFeedAndSteeringTest {
    private val appText = XmlAppText("values-ru")

    @Test
    fun appendsLiveWorkerDeltaStepsAndPreservesScrollPinningOnManualScrollback() {
        val baseTime = 1_766_680_000_000L
        val store = LiveWorkerFeedStore(appText, maxStepsPerWorker = 4)
        val snapshot = PortfolioSnapshot(
            lastSyncedAtEpochMs = baseTime,
            runState = PortfolioRunState.ACTIVE,
            activeWorkerCount = 1,
            workers = listOf(
                ActiveWorkerSnapshot(
                    slotId = "1",
                    projectKey = "canon",
                    ticketId = "CANONR-1028",
                    ticketTitle = "Live Workers",
                    provider = "gemini",
                    model = "pro",
                    phase = "Implement",
                    startedAtEpochMs = baseTime - 60_000L,
                    lastHeartbeatEpochMs = baseTime - 5_000L,
                    lastStepLine = "Opened LiveWorkerModels.kt",
                ),
            ),
        )

        store.syncFromSnapshot(snapshot, baseTime)
        val initialCard = store.buildCards(snapshot, baseTime).single()
        assertTrue(initialCard.scrollState.isPinnedToBottom)
        assertEquals(0, initialCard.scrollState.unreadCount)
        assertEquals(2, initialCard.steps.size)

        // Simulate owner scrolling up to inspect older output.
        store.notifyUserScrolledUp("1")
        store.applyStreamEvent(
            WireStreamEvent(
                seq = 10L,
                topic = "workers",
                eventType = "workers.delta",
                dataJson = """{"changed":[{"slot":1,"ticketId":"CANONR-1028","phase":"Verify","steps":["Running fast gate","Tool error on check"]}]}""",
            ),
            baseTime + 2_000L,
        )

        val unpinnedCard = store.buildCards(snapshot, baseTime + 2_000L).single()
        assertFalse(unpinnedCard.scrollState.isPinnedToBottom)
        assertEquals(3, unpinnedCard.scrollState.unreadCount)
        // Bounded ring buffer keeps only the newest 4 entries.
        assertEquals(4, unpinnedCard.steps.size)
        assertTrue(unpinnedCard.steps.last().isError)

        // Jumping to latest re-pins and clears unread count without losing steps.
        store.jumpToLatest("1")
        val repinnedCard = store.buildCards(snapshot, baseTime + 3_000L).single()
        assertTrue(repinnedCard.scrollState.isPinnedToBottom)
        assertEquals(0, repinnedCard.scrollState.unreadCount)
        assertEquals(4, repinnedCard.steps.size)
    }

    @Test
    fun evaluatesAmberStallAndRedErrorBadgeThresholdsAndCalmEmptyReasons() {
        val now = 1_766_680_300_000L

        val normal = WorkerHealthEvaluator.evaluate(
            appText = appText,
            lastHeartbeatEpochMs = now - 30_000L,
            nowEpochMs = now,
            isStalledFlag = false,
            wireAlertLevel = "normal",
            wireAlertReason = "",
            errorCount = 0,
        )
        assertEquals(WorkerHealthSeverity.NORMAL, normal.severity)
        assertEquals("[В РАБОТЕ]", normal.badge)
        assertEquals("30с", normal.heartbeatAgeText)

        val quiet = WorkerHealthEvaluator.evaluate(
            appText = appText,
            lastHeartbeatEpochMs = now - 181_000L,
            nowEpochMs = now,
            isStalledFlag = false,
            wireAlertLevel = "",
            wireAlertReason = "",
            errorCount = 1,
        )
        assertEquals(WorkerHealthSeverity.STALL_WARNING, quiet.severity)
        assertEquals("[ТИХО]", quiet.badge)
        assertEquals("3м 01с", WorkerDurationFormatter.formatDuration(181_000L, appText))

        val error = WorkerHealthEvaluator.evaluate(
            appText = appText,
            lastHeartbeatEpochMs = now - 10_000L,
            nowEpochMs = now,
            isStalledFlag = false,
            wireAlertLevel = "normal",
            wireAlertReason = "",
            errorCount = 3,
        )
        assertEquals(WorkerHealthSeverity.ERROR_DANGER, error.severity)
        assertEquals("[ОШИБКА]", error.badge)

        assertEquals(
            WorkerEmptyReason.IDLE,
            WorkerEmptyReasonResolver.resolve(
                PortfolioSnapshot(lastSyncedAtEpochMs = now, runState = PortfolioRunState.ACTIVE, activeWorkerCount = 0), appText
            ).reason,
        )
        assertEquals(
            WorkerEmptyReason.PAUSED,
            WorkerEmptyReasonResolver.resolve(
                PortfolioSnapshot(lastSyncedAtEpochMs = now, runState = PortfolioRunState.PAUSED, activeWorkerCount = 0), appText
            ).reason,
        )
        assertEquals(
            WorkerEmptyReason.STOPPED,
            WorkerEmptyReasonResolver.resolve(
                PortfolioSnapshot(lastSyncedAtEpochMs = now, runState = PortfolioRunState.STOPPED, activeWorkerCount = 0), appText
            ).reason,
        )
        assertEquals(
            WorkerEmptyReason.PROVIDER_LIMIT,
            WorkerEmptyReasonResolver.resolve(
                PortfolioSnapshot(
                    lastSyncedAtEpochMs = now,
                    runState = PortfolioRunState.ACTIVE,
                    activeWorkerCount = 0,
                    providerLimits = listOf(
                        ProviderLimitHold(
                            provider = "claude",
                            pool = "default",
                            status = ProviderPoolStatus.LIMIT_HELD,
                            reason = "Weekly quota reached",
                            resetAtEpochMs = now + 3_600_000L,
                        ),
                    ),
                ), appText
            ).reason,
        )
    }

    @Test
    fun enforcesDoubleConfirmedForceKillGuardHighRiskGrantAndOfflineDisable() = runBlocking {
        var fakeClock = 1_766_680_000_000L
        var nextIdIndex = 0
        val ids = listOf("confirm-a", "confirm-b", "confirm-c")
        val sentCalls = mutableListOf<Triple<String, Map<String, String>, DoubleConfirmationProof?>>()
        var nextOutcome: BridgeCommandOutcome = BridgeCommandOutcome.Done("req-1", "{}", "ok")

        val controller = WorkerSteeringController(
            appText = appText,
            dispatcher = WorkerBridgeCommandDispatcher { verb, args, dc ->
                sentCalls += Triple(verb, args, dc)
                nextOutcome
            },
            clockMs = { fakeClock },
            idFactory = { ids[nextIdIndex++] },
        )

        // Offline blocks both Stop After Pass and Force Kill without calling dispatcher.
        val offlineStop = controller.stopAfterPass("2", isOnline = false)
        assertTrue(offlineStop.isOffline)
        val offlineKill = controller.forceKill(
            slotId = "2",
            proof = DoubleConfirmationProof("a", fakeClock - 2_000L, "b", fakeClock - 500L, "2"),
            isOnline = false,
        )
        assertTrue(offlineKill.isOffline)
        assertEquals(0, sentCalls.size)

        // Step 1 -> Step 2 rejects confirmations that happen too quickly (< 1s gap).
        val step2 = controller.beginFirstConfirmation(
            ForceKillStep.AwaitingFirstConfirm(slotId = "2", projectKey = "canon", ticketId = "CANONR-1028"),
        )
        val (tooSoonProof, tooSoonErr) = ForceKillGuard.buildProofFromStep(step2, fakeClock + 500L, "confirm-b")
        assertNull(tooSoonProof)
        assertEquals("double-confirmation-too-close", tooSoonErr)

        // Wrong target worker is rejected locally.
        fakeClock += 2_000L
        val (wrongWorkerProof, wrongWorkerErr) = ForceKillGuard.buildProofFromStep(
            step2.copy(slotId = "9"),
            fakeClock,
            "confirm-b",
        )
        assertNull(wrongWorkerErr)
        assertNotNull(wrongWorkerProof)
        val wrongTargetFeedback = controller.forceKill("2", wrongWorkerProof, isOnline = true)
        assertEquals(WorkerSteeringFeedbackTone.ERROR, wrongTargetFeedback.tone)
        assertEquals(0, sentCalls.size)

        // Valid proof with missing server-side High-Risk grant surfaces grant denied cleanly.
        val (validProof, validErr) = ForceKillGuard.buildProofFromStep(step2, fakeClock, "confirm-b")
        assertNull(validErr)
        assertNotNull(validProof)
        nextOutcome = BridgeCommandOutcome.MissingGrant("worker kill", "high-risk-grant-required")
        val deniedFeedback = controller.forceKill("2", validProof, isOnline = true)
        assertTrue(deniedFeedback.isGrantDenied)
        assertEquals("worker kill", sentCalls.single().first)
        assertEquals("confirm-a", sentCalls.single().second["confirm-first"])
        assertEquals("confirm-b", sentCalls.single().second["confirm-second"])

        // Auth rejection surfaces clearly without silent retry.
        nextOutcome = BridgeCommandOutcome.AuthRejected(AuthRejectionKind.REVOKED_DEVICE, "device-revoked")
        val revokedStop = controller.stopAfterPass("2", isOnline = true)
        assertTrue(revokedStop.isAuthRejected)
        assertEquals("queue pause", sentCalls.last().first)
        assertEquals("after-pass", sentCalls.last().second["mode"])
    }

    @Test
    fun deltaReducerHandlesStalledWorkerAndNumericRemovedSlots() {
        val baseTime = 1_766_680_000_000L
        val initial = PortfolioSnapshot(
            snapshotSeq = 1L,
            lastSyncedAtEpochMs = baseTime,
            runState = PortfolioRunState.ACTIVE,
            activeWorkerCount = 0,
        )
        val added = com.sza.pqcontrol.data.bridge.BridgeDeltaReducer.applyStreamEvent(
            initial,
            WireStreamEvent(
                seq = 2L,
                topic = "workers",
                eventType = "workers.delta",
                dataJson = """{"activeCount":1,"removedSlots":[],"changed":[{"slot":1,"repo":"sandbox","ticketId":"SBX-0001","title":"Test","provider":"codex","model":"gpt","phase":"Implement","alertLevel":"warning","alertReason":"Quiet for 4m"}]}""",
            ),
            baseTime + 1_000L,
        )
        assertNotNull(added)
        assertEquals(1, added!!.workers.size)
        assertTrue(added.workers.single().isStalled)
        assertEquals("Quiet for 4m", added.workers.single().lastStepLine)

        val removed = com.sza.pqcontrol.data.bridge.BridgeDeltaReducer.applyStreamEvent(
            added,
            WireStreamEvent(
                seq = 3L,
                topic = "workers",
                eventType = "workers.delta",
                dataJson = """{"activeCount":0,"changed":[],"removedSlots":[1]}""",
            ),
            baseTime + 2_000L,
        )
        assertNotNull(removed)
        assertEquals(0, removed!!.workers.size)
        assertEquals(0, removed.activeWorkerCount)
    }

    @Test
    fun formatsWorkerStartAndEventTimestampsAcrossSameDayCrossDayAndWireSteps() {
        val nowMs = Instant.parse("2026-12-27T14:30:45Z").toEpochMilli()
        val sameDayStartMs = Instant.parse("2026-12-27T14:05:12Z").toEpochMilli()
        val prevDayStartMs = Instant.parse("2026-12-26T23:58:10Z").toEpochMilli()
        val stepUtc = "2026-12-27T14:29:03Z"
        val stepEpochMs = Instant.parse("2026-12-27T14:30:11Z").toEpochMilli()

        assertEquals("14:05:12", WorkerTimestampFormatter.formatTimestamp(sameDayStartMs, nowMs, ZoneOffset.UTC))
        assertEquals("12-26 23:58:10", WorkerTimestampFormatter.formatTimestamp(prevDayStartMs, nowMs, ZoneOffset.UTC))
        assertEquals("", WorkerTimestampFormatter.formatTimestamp(0L, nowMs, ZoneOffset.UTC))

        val store = LiveWorkerFeedStore(appText)
        val snapshot = PortfolioSnapshot(
            lastSyncedAtEpochMs = nowMs,
            runState = PortfolioRunState.ACTIVE,
            activeWorkerCount = 2,
            workers = listOf(
                ActiveWorkerSnapshot(
                    slotId = "1",
                    projectKey = "canon",
                    ticketId = "CANONR-1365",
                    ticketTitle = "Worker timestamps",
                    provider = "gemini",
                    model = "neon",
                    phase = "Implement",
                    startedAtEpochMs = sameDayStartMs,
                    lastHeartbeatEpochMs = nowMs - 5_000L,
                    lastStepLine = "Editing LiveWorkersScreen.kt",
                ),
                ActiveWorkerSnapshot(
                    slotId = "2",
                    projectKey = "canon",
                    ticketId = "CANONR-1366",
                    ticketTitle = "No start time",
                    provider = "claude",
                    model = "sonnet",
                    phase = "Spec",
                    startedAtEpochMs = 0L,
                    lastHeartbeatEpochMs = 0L,
                    lastStepLine = "Drafting",
                ),
            ),
        )

        // Fallback projection before syncFromSnapshot still formats start and step timestamps.
        val fallbackCards = store.buildCards(snapshot, nowMs, zoneId = ZoneOffset.UTC)
        assertEquals("14:05:12", fallbackCards[0].startedAtText)
        assertEquals("14:30:40", fallbackCards[0].steps.first().timestampText)
        assertEquals("", fallbackCards[1].startedAtText)
        assertEquals("14:30:45", fallbackCards[1].steps.first().timestampText)

        store.syncFromSnapshot(snapshot, nowMs)
        store.applyStreamEvent(
            WireStreamEvent(
                seq = 20L,
                topic = "workers",
                eventType = "workers.delta",
                dataJson = """{"changed":[{"slot":1,"ticketId":"CANONR-1365","steps":[{"text":"Parsed wire UTC","timestampUtc":"$stepUtc"},{"text":"Parsed wire epoch","timestampEpochMs":$stepEpochMs}]}]}""",
            ),
            nowMs,
        )

        val liveCard = store.buildCards(snapshot, nowMs, zoneId = ZoneOffset.UTC).first { it.slotId == "1" }
        assertEquals("14:05:12", liveCard.startedAtText)
        val stepTexts = liveCard.steps.associate { it.text to it.timestampText }
        assertEquals("14:29:03", stepTexts["Parsed wire UTC"])
        assertEquals("14:30:11", stepTexts["Parsed wire epoch"])
    }
}
