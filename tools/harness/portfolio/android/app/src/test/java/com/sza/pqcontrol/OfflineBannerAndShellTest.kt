package com.sza.pqcontrol

import com.sza.pqcontrol.domain.model.ConnectionStatus
import com.sza.pqcontrol.domain.model.OfflineBannerKind
import com.sza.pqcontrol.domain.model.OfflineBannerStateResolver
import com.sza.pqcontrol.ui.shell.AdaptiveShellLayoutResolver
import com.sza.pqcontrol.ui.shell.NavigationChrome
import com.sza.pqcontrol.ui.shell.PqDestination
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneOffset

class OfflineBannerAndShellTest {
    @Test
    fun connectedWithEmptyQueueHidesBanner() {
        val state = OfflineBannerStateResolver.resolve(
            connectionStatus = ConnectionStatus.CONNECTED,
            lastSyncedAtEpochMs = 1_798_000_000_000L,
            queuedCaptureCount = 0,
            zoneId = ZoneOffset.UTC,
        )
        assertEquals(OfflineBannerKind.HIDDEN, state.kind)
    }

    @Test
    fun connectedWithQueuedItemsShowsSyncingBanner() {
        val state = OfflineBannerStateResolver.resolve(
            connectionStatus = ConnectionStatus.CONNECTED,
            lastSyncedAtEpochMs = 1_798_000_000_000L,
            queuedCaptureCount = 2,
            zoneId = ZoneOffset.UTC,
        )
        assertEquals(OfflineBannerKind.QUEUED_SYNCING, state.kind)
        assertTrue(state.headline.contains("2"))
    }

    @Test
    fun offlineWithCachedSnapshotShowsHonestTimestampBanner() {
        val state = OfflineBannerStateResolver.resolve(
            connectionStatus = ConnectionStatus.OFFLINE,
            lastSyncedAtEpochMs = 1_798_000_000_000L,
            queuedCaptureCount = 3,
            zoneId = ZoneOffset.UTC,
        )
        assertEquals(OfflineBannerKind.OFFLINE_CACHED, state.kind)
        assertTrue(state.headline.startsWith("Offline - Last updated at "))
        assertEquals("3 task(s) queued offline", state.detail)
    }

    @Test
    fun offlineWithoutSnapshotShowsEmptyOfflineBanner() {
        val state = OfflineBannerStateResolver.resolve(
            connectionStatus = ConnectionStatus.OFFLINE,
            lastSyncedAtEpochMs = null,
            queuedCaptureCount = 0,
            zoneId = ZoneOffset.UTC,
        )
        assertEquals(OfflineBannerKind.OFFLINE_EMPTY, state.kind)
        assertEquals("Offline - No snapshot synced yet", state.headline)
    }

    @Test
    fun connectingShowsConnectingBanner() {
        val state = OfflineBannerStateResolver.resolve(
            connectionStatus = ConnectionStatus.CONNECTING,
            lastSyncedAtEpochMs = 1_798_000_000_000L,
            queuedCaptureCount = 1,
            zoneId = ZoneOffset.UTC,
        )
        assertEquals(OfflineBannerKind.CONNECTING, state.kind)
        assertEquals("Connecting..", state.headline)
        assertTrue(state.detail.orEmpty().contains("Last updated at"))
    }

    @Test
    fun adaptiveLayoutMapsCompactMediumExpandedCorrectly() {
        val compact = AdaptiveShellLayoutResolver.resolve(WindowWidthBucket.COMPACT)
        assertEquals(NavigationChrome.BOTTOM_BAR, compact.chrome)
        assertFalse(compact.isTwoPaneProjectsEnabled)

        val medium = AdaptiveShellLayoutResolver.resolve(WindowWidthBucket.MEDIUM)
        assertEquals(NavigationChrome.NAVIGATION_RAIL, medium.chrome)
        assertFalse(medium.isTwoPaneProjectsEnabled)

        val expanded = AdaptiveShellLayoutResolver.resolve(WindowWidthBucket.EXPANDED)
        assertEquals(NavigationChrome.NAVIGATION_RAIL, expanded.chrome)
        assertTrue(expanded.isTwoPaneProjectsEnabled)

        assertEquals(
            listOf("Home", "Projects", "Workers", "Limits", "Settings"),
            PqDestination.entries.map { it.label },
        )
    }
}
