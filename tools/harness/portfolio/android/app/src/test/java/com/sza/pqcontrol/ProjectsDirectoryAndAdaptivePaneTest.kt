package com.sza.pqcontrol

import com.sza.pqcontrol.domain.model.NightlyHealthDot
import com.sza.pqcontrol.domain.model.NightlyHealthStatus
import com.sza.pqcontrol.domain.model.ProjectSummary
import com.sza.pqcontrol.domain.projects.AdaptiveProjectsPaneResolver
import com.sza.pqcontrol.domain.projects.ProjectDirectoryQuery
import com.sza.pqcontrol.domain.projects.ProjectListFilter
import com.sza.pqcontrol.domain.projects.ProjectListSort
import com.sza.pqcontrol.domain.projects.ProjectsDirectoryEngine
import com.sza.pqcontrol.domain.projects.ProjectsPaneMode
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProjectsDirectoryAndAdaptivePaneTest {
    private val appText = XmlAppText("values-ru")

    private fun sample20Projects(): List<ProjectSummary> = (1..20).map { i ->
        val key = "proj%02d".format(i)
        ProjectSummary(
            key = key,
            name = "Portfolio Project %02d".format(21 - i),
            currentRelease = if (i % 5 == 0) null else 100 + i,
            runnableCount = if (i % 3 == 0) 0 else i,
            stalledCount = if (i % 4 == 0) i / 2 else 0,
            unbuiltCount = if (i % 2 == 0) i * 2 else 0,
            blockedCount = if (i % 6 == 0) 2 else 0,
            nightlyStatus = when {
                i == 2 -> NightlyHealthStatus.RED
                i == 7 -> NightlyHealthStatus.STALE
                i % 3 == 1 -> NightlyHealthStatus.GREEN
                else -> NightlyHealthStatus.UNKNOWN
            },
            isPaused = i == 10,
            isHeld = i == 15,
        )
    }

    @Test
    fun listsAll20PortfolioProjectsWithSearchFilterAndSort() {
        val projects = sample20Projects()
        val nightlyDots = listOf(
            NightlyHealthDot(projectKey = "proj08", status = NightlyHealthStatus.RED, failureCount = 3),
        )
        assertEquals(20, projects.size)

        val all = ProjectsDirectoryEngine.filterAndSort(projects, nightlyDots, ProjectDirectoryQuery())
        assertEquals(20, all.size)

        val searchByKey = ProjectsDirectoryEngine.filterAndSort(
            projects,
            nightlyDots,
            ProjectDirectoryQuery(searchText = "proj05"),
        )
        assertEquals(listOf("proj05"), searchByKey.map { it.key })

        val searchByRelease = ProjectsDirectoryEngine.filterAndSort(
            projects,
            nightlyDots,
            ProjectDirectoryQuery(searchText = "v112"),
        )
        assertEquals(listOf("proj12"), searchByRelease.map { it.key })

        val stalledOnly = ProjectsDirectoryEngine.filterAndSort(
            projects,
            nightlyDots,
            ProjectDirectoryQuery(filter = ProjectListFilter.STALLED, sort = ProjectListSort.STALLED_DESC),
        )
        assertEquals(listOf("proj20", "proj16", "proj12", "proj08", "proj04"), stalledOnly.map { it.key })

        val unbuiltTop = ProjectsDirectoryEngine.filterAndSort(
            projects,
            nightlyDots,
            ProjectDirectoryQuery(filter = ProjectListFilter.UNBUILT, sort = ProjectListSort.UNBUILT_DESC),
        )
        assertEquals("proj20", unbuiltTop.first().key)
        assertTrue(unbuiltTop.all { it.unbuiltCount > 0 })

        val nightlyRed = ProjectsDirectoryEngine.filterAndSort(
            projects,
            nightlyDots,
            ProjectDirectoryQuery(filter = ProjectListFilter.NIGHTLY_RED),
        )
        assertEquals(setOf("proj02", "proj07", "proj08"), nightlyRed.map { it.key }.toSet())

        val sortedByName = ProjectsDirectoryEngine.filterAndSort(
            projects,
            nightlyDots,
            ProjectDirectoryQuery(sort = ProjectListSort.NAME),
        )
        assertEquals("proj20", sortedByName.first().key)
        assertEquals("proj01", sortedByName.last().key)

        val sortedByRunnable = ProjectsDirectoryEngine.filterAndSort(
            projects,
            nightlyDots,
            ProjectDirectoryQuery(sort = ProjectListSort.RUNNABLE_DESC),
        )
        assertEquals("proj20", sortedByRunnable.first().key)

        val counts = ProjectsDirectoryEngine.filterCounts(projects, nightlyDots)
        assertEquals(20, counts[ProjectListFilter.ALL])
        assertEquals(5, counts[ProjectListFilter.STALLED])
        assertEquals(10, counts[ProjectListFilter.UNBUILT])
        assertEquals(3, counts[ProjectListFilter.NIGHTLY_RED])

        val stalledBadges = ProjectsDirectoryEngine.buildBadges(
            projects.first { it.key == "proj08" },
            NightlyHealthStatus.RED,
            appText,
        )
        assertEquals("v108", stalledBadges.releaseLabel)
        assertEquals("[простой] 4", stalledBadges.stalledBadge)
        assertEquals("Ночные ОШИБКА", stalledBadges.nightlyLabel)
        assertEquals("Не собрано: 16", stalledBadges.unbuiltBadge)

        val heldBadges = ProjectsDirectoryEngine.buildBadges(
            projects.first { it.key == "proj15" },
            NightlyHealthStatus.GREEN,
            appText,
        )
        assertEquals("без версии", heldBadges.releaseLabel)
        assertNull(heldBadges.stalledBadge)
        assertEquals("УДЕРЖАН", heldBadges.stateBadge)
    }

    @Test
    fun resolvesAdaptiveTwoPaneOnExpandedAndStackedNavigationOnPhone() {
        val projects = sample20Projects()

        val expandedDefault = AdaptiveProjectsPaneResolver.resolve(
            widthBucket = WindowWidthBucket.EXPANDED,
            projects = projects,
            selectedProjectKey = null,
            isQueueDetailOpen = false,
        )
        assertEquals(ProjectsPaneMode.TWO_PANE, expandedDefault.mode)
        assertEquals("proj01", expandedDefault.activeProjectKey)
        assertFalse(expandedDefault.showBackButton)

        val expandedSelected = AdaptiveProjectsPaneResolver.resolve(
            widthBucket = WindowWidthBucket.EXPANDED,
            projects = projects,
            selectedProjectKey = "proj04",
            isQueueDetailOpen = false,
        )
        assertEquals(ProjectsPaneMode.TWO_PANE, expandedSelected.mode)
        assertEquals("proj04", expandedSelected.activeProjectKey)
        assertFalse(expandedSelected.showBackButton)

        val compactList = AdaptiveProjectsPaneResolver.resolve(
            widthBucket = WindowWidthBucket.COMPACT,
            projects = projects,
            selectedProjectKey = "proj04",
            isQueueDetailOpen = false,
        )
        assertEquals(ProjectsPaneMode.STACKED_LIST, compactList.mode)
        assertFalse(compactList.showBackButton)

        val compactDetail = AdaptiveProjectsPaneResolver.resolve(
            widthBucket = WindowWidthBucket.COMPACT,
            projects = projects,
            selectedProjectKey = "proj04",
            isQueueDetailOpen = true,
        )
        assertEquals(ProjectsPaneMode.STACKED_DETAIL, compactDetail.mode)
        assertEquals("proj04", compactDetail.activeProjectKey)
        assertTrue(compactDetail.showBackButton)

        val mediumList = AdaptiveProjectsPaneResolver.resolve(
            widthBucket = WindowWidthBucket.MEDIUM,
            projects = projects,
            selectedProjectKey = null,
            isQueueDetailOpen = false,
        )
        assertEquals(ProjectsPaneMode.STACKED_LIST, mediumList.mode)
        assertFalse(mediumList.showBackButton)

        val mediumDetailMissingKey = AdaptiveProjectsPaneResolver.resolve(
            widthBucket = WindowWidthBucket.MEDIUM,
            projects = projects,
            selectedProjectKey = "deleted-key",
            isQueueDetailOpen = true,
        )
        assertEquals(ProjectsPaneMode.STACKED_DETAIL, mediumDetailMissingKey.mode)
        assertEquals("proj01", mediumDetailMissingKey.activeProjectKey)
        assertTrue(mediumDetailMissingKey.showBackButton)
    }
}
