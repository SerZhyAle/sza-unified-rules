package com.sza.pqcontrol

import com.sza.pqcontrol.data.cache.PortfolioSnapshotCache
import com.sza.pqcontrol.data.cache.SnapshotCacheReadResult
import com.sza.pqcontrol.data.cache.SnapshotCacheState
import com.sza.pqcontrol.domain.limits.ProviderLimitCountdownFormatter
import com.sza.pqcontrol.domain.limits.ProviderLimitsActionController
import com.sza.pqcontrol.domain.limits.ProviderLimitsProjector
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.ProviderLimitHold
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
import com.sza.pqcontrol.domain.workers.WorkerBridgeCommandDispatcher
import com.sza.pqcontrol.domain.workers.WorkerSteeringFeedbackTone
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProviderLimitsAndClearFlowTest {
    private val appText = XmlAppText("values-ru")

    private class InMemorySnapshotCache(initial: PortfolioSnapshot?) : PortfolioSnapshotCache {
        private val flow = MutableStateFlow(SnapshotCacheState(snapshot = initial))
        override val state: StateFlow<SnapshotCacheState> = flow
        var saveCount = 0

        override suspend fun load(): SnapshotCacheReadResult =
            flow.value.snapshot?.let { SnapshotCacheReadResult.Hit(it) } ?: SnapshotCacheReadResult.Empty

        override suspend fun save(snapshot: PortfolioSnapshot) {
            saveCount++
            flow.value = SnapshotCacheState(snapshot = snapshot)
        }

        override suspend fun clear() {
            flow.value = SnapshotCacheState(snapshot = null)
        }
    }

    @Test
    fun projectsProviderPoolsWithLiveTickingResetCountdownAndOrdering() {
        val now = 1_766_680_000_000L
        val pools = listOf(
            ProviderLimitHold("zai", "default", ProviderPoolStatus.OFF, reason = "Disabled"),
            ProviderLimitHold("gemini", "pro", ProviderPoolStatus.READY),
            ProviderLimitHold(
                provider = "claude",
                pool = "primary",
                status = ProviderPoolStatus.LIMIT_HELD,
                reason = "Weekly quota reached",
                resetAtEpochMs = now + 3_725_000L, // 1h 02m 05s
            ),
            ProviderLimitHold(
                provider = "codex",
                pool = "default",
                status = ProviderPoolStatus.LIMIT_HELD,
                reason = "Rate limit window",
                resetAtEpochMs = now + 125_000L, // 2m 05s
            ),
        )

        val (summary, cardsOnline) = ProviderLimitsProjector.project(
            appText = appText,
            limits = pools,
            nowEpochMs = now,
            isOnline = true,
            busyPoolKey = null,
        )
        assertEquals(4, summary.totalCount)
        assertEquals(1, summary.readyCount)
        assertEquals(2, summary.limitHeldCount)
        assertEquals(1, summary.offCount)

        // Limit-held pools sort first by soonest reset, then Ready, then Off.
        assertEquals(listOf("codex", "claude", "gemini", "zai"), cardsOnline.map { it.provider })
        assertEquals("На лимите", cardsOnline[0].statusLabel)
        assertEquals("[ЛИМИТ]", cardsOnline[0].statusCue)
        assertEquals("Сброс через 2м 05с", cardsOnline[0].countdownText)
        assertTrue(cardsOnline[0].canClearLimit)
        assertEquals("Сброс через 1ч 02м 05с", cardsOnline[1].countdownText)
        assertEquals("Готов", cardsOnline[2].statusLabel)
        assertFalse(cardsOnline[2].canClearLimit)
        assertEquals("Выкл.", cardsOnline[3].statusLabel)
        assertFalse(cardsOnline[3].canClearLimit)

        // Past reset time reports Reset due now; offline disables Clear Limit.
        assertEquals("Сброс прямо сейчас", ProviderLimitCountdownFormatter.formatCountdown(now - 500L, now, appText))
        assertEquals("-", ProviderLimitCountdownFormatter.formatCountdown(null, now, appText))

        val (_, cardsOffline) = ProviderLimitsProjector.project(
            appText = appText,
            limits = pools,
            nowEpochMs = now,
            isOnline = false,
            busyPoolKey = null,
        )
        assertTrue(cardsOffline.none { it.canClearLimit })
    }

    @Test
    fun dispatchesClearLimitCommandUpdatesCacheAndBlocksOfflineOrMissingGrant() = runBlocking {
        val now = 1_766_680_000_000L
        val heldPool = ProviderLimitHold(
            provider = "codex",
            pool = "default",
            status = ProviderPoolStatus.LIMIT_HELD,
            reason = "429 limit hit",
            resetAtEpochMs = now + 600_000L,
        )
        val readyPool = ProviderLimitHold(
            provider = "gemini",
            pool = "pro",
            status = ProviderPoolStatus.READY,
        )
        val cache = InMemorySnapshotCache(
            PortfolioSnapshot(
                lastSyncedAtEpochMs = now,
                runState = PortfolioRunState.ACTIVE,
                activeWorkerCount = 0,
                providerLimits = listOf(heldPool, readyPool),
            ),
        )
        val dispatched = mutableListOf<Pair<String, Map<String, String>>>()
        var nextOutcome: BridgeCommandOutcome = BridgeCommandOutcome.MissingGrant("ticket release", "no-grant")

        val controller = ProviderLimitsActionController(
            appText = appText,
            dispatcher = WorkerBridgeCommandDispatcher { verb, args, _ ->
                dispatched += verb to args
                nextOutcome
            },
            snapshotCache = cache,
            clockMs = { now + 5_000L },
        )

        // Offline blocks Clear Limit without touching bridge or cache.
        val offlineResult = controller.clearLimit(heldPool, isOnline = false)
        assertTrue(offlineResult.isOffline)
        assertEquals(0, dispatched.size)
        assertEquals(0, cache.saveCount)

        // Ready pool is ignored safely.
        val readyResult = controller.clearLimit(readyPool, isOnline = true)
        assertEquals(WorkerSteeringFeedbackTone.INFO, readyResult.tone)
        assertEquals(0, dispatched.size)

        // Missing grant keeps pool Limit-Held and reports error clearly.
        val deniedResult = controller.clearLimit(heldPool, isOnline = true)
        assertTrue(deniedResult.isGrantDenied)
        assertEquals(1, dispatched.size)
        assertEquals("ticket release", dispatched.single().first)
        assertEquals("provider:codex:default", dispatched.single().second["target"])
        assertEquals(0, cache.saveCount)
        assertEquals(
            ProviderPoolStatus.LIMIT_HELD,
            cache.state.value.snapshot?.providerLimits?.first()?.status,
        )

        // Successful Clear Limit transitions cached pool to Ready and clears reset/reason.
        nextOutcome = BridgeCommandOutcome.Done("req-clear", "{}", "ok")
        val okResult = controller.clearLimit(heldPool, isOnline = true)
        assertEquals(WorkerSteeringFeedbackTone.SUCCESS, okResult.tone)
        assertEquals(1, cache.saveCount)
        val updatedCodex = cache.state.value.snapshot?.providerLimits?.first { it.provider == "codex" }
        assertEquals(ProviderPoolStatus.READY, updatedCodex?.status)
        assertNull(updatedCodex?.reason)
        assertNull(updatedCodex?.resetAtEpochMs)
    }
}
