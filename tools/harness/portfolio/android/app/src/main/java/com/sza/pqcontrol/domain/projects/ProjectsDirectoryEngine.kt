package com.sza.pqcontrol.domain.projects

import com.sza.pqcontrol.domain.model.NightlyHealthDot
import com.sza.pqcontrol.domain.model.NightlyHealthStatus
import com.sza.pqcontrol.domain.model.ProjectSummary
import java.util.Locale

enum class ProjectListFilter(val label: String) {
    ALL("Все"),
    RUNNABLE("Готовы к запуску"),
    STALLED("Застряли"),
    UNBUILT("Не собраны"),
    NIGHTLY_RED("Красные ночные"),
}

enum class ProjectListSort(val label: String) {
    DEFAULT("По умолчанию"),
    NAME("По имени"),
    RUNNABLE_DESC("Больше готовых"),
    UNBUILT_DESC("Больше несобранных"),
    STALLED_DESC("Больше застрявших"),
}

data class ProjectDirectoryQuery(
    val searchText: String = "",
    val filter: ProjectListFilter = ProjectListFilter.ALL,
    val sort: ProjectListSort = ProjectListSort.DEFAULT,
)

data class ProjectRowBadges(
    val releaseLabel: String,
    val stalledBadge: String?,
    val nightlyLabel: String,
    val nightlyStatus: NightlyHealthStatus,
    val unbuiltBadge: String?,
    val stateBadge: String?,
)

object ProjectsDirectoryEngine {
    fun buildNightlyMap(nightlyHealth: List<NightlyHealthDot>): Map<String, NightlyHealthStatus> {
        if (nightlyHealth.isEmpty()) return emptyMap()
        val map = LinkedHashMap<String, NightlyHealthStatus>(nightlyHealth.size)
        for (dot in nightlyHealth) {
            map[dot.projectKey.trim().lowercase(Locale.ROOT)] = dot.status
        }
        return map
    }

    fun effectiveNightlyStatus(
        project: ProjectSummary,
        nightlyByKey: Map<String, NightlyHealthStatus>,
    ): NightlyHealthStatus {
        if (project.nightlyStatus != NightlyHealthStatus.UNKNOWN) {
            return project.nightlyStatus
        }
        return nightlyByKey[project.key.trim().lowercase(Locale.ROOT)] ?: NightlyHealthStatus.UNKNOWN
    }

    fun matchesFilter(
        project: ProjectSummary,
        filter: ProjectListFilter,
        effectiveNightly: NightlyHealthStatus,
    ): Boolean = when (filter) {
        ProjectListFilter.ALL -> true
        ProjectListFilter.RUNNABLE -> project.runnableCount > 0
        ProjectListFilter.STALLED -> project.stalledCount > 0
        ProjectListFilter.UNBUILT -> project.unbuiltCount > 0
        ProjectListFilter.NIGHTLY_RED ->
            effectiveNightly == NightlyHealthStatus.RED || effectiveNightly == NightlyHealthStatus.STALE
    }

    fun filterAndSort(
        projects: List<ProjectSummary>,
        nightlyHealth: List<NightlyHealthDot> = emptyList(),
        query: ProjectDirectoryQuery = ProjectDirectoryQuery(),
    ): List<ProjectSummary> {
        val nightlyByKey = buildNightlyMap(nightlyHealth)
        val trimmedSearch = query.searchText.trim().lowercase(Locale.ROOT)

        val filtered = projects.filter { project ->
            val effectiveNightly = effectiveNightlyStatus(project, nightlyByKey)
            if (!matchesFilter(project, query.filter, effectiveNightly)) {
                return@filter false
            }
            if (trimmedSearch.isEmpty()) {
                return@filter true
            }
            val keyLower = project.key.lowercase(Locale.ROOT)
            val nameLower = project.name.lowercase(Locale.ROOT)
            val releaseLabel = project.currentRelease?.let { "v$it" }.orEmpty()
            keyLower.contains(trimmedSearch) ||
                nameLower.contains(trimmedSearch) ||
                releaseLabel.contains(trimmedSearch)
        }

        return when (query.sort) {
            ProjectListSort.DEFAULT -> filtered
            ProjectListSort.NAME -> filtered.sortedWith(
                compareBy<ProjectSummary> { it.name.lowercase(Locale.ROOT) }
                    .thenBy { it.key.lowercase(Locale.ROOT) },
            )
            ProjectListSort.RUNNABLE_DESC -> filtered.sortedWith(
                compareByDescending<ProjectSummary> { it.runnableCount }
                    .thenBy { it.key.lowercase(Locale.ROOT) },
            )
            ProjectListSort.UNBUILT_DESC -> filtered.sortedWith(
                compareByDescending<ProjectSummary> { it.unbuiltCount }
                    .thenBy { it.key.lowercase(Locale.ROOT) },
            )
            ProjectListSort.STALLED_DESC -> filtered.sortedWith(
                compareByDescending<ProjectSummary> { it.stalledCount }
                    .thenBy { it.key.lowercase(Locale.ROOT) },
            )
        }
    }

    fun buildBadges(
        project: ProjectSummary,
        effectiveNightly: NightlyHealthStatus,
    ): ProjectRowBadges {
        val releaseLabel = project.currentRelease?.let { "v$it" } ?: "без версии"
        val stalledBadge = if (project.stalledCount > 0) "[простой] ${project.stalledCount}" else null
        val nightlyLabel = when (effectiveNightly) {
            NightlyHealthStatus.GREEN -> "Ночные ОК"
            NightlyHealthStatus.RED -> "Ночные ОШИБКА"
            NightlyHealthStatus.STALE -> "Ночные УСТАР."
            NightlyHealthStatus.UNKNOWN -> "Ночные --"
        }
        val unbuiltBadge = if (project.unbuiltCount > 0) "Не собрано: ${project.unbuiltCount}" else null
        val stateBadge = when {
            project.isHeld -> "УДЕРЖАН"
            project.isPaused -> "НА ПАУЗЕ"
            else -> null
        }
        return ProjectRowBadges(
            releaseLabel = releaseLabel,
            stalledBadge = stalledBadge,
            nightlyLabel = nightlyLabel,
            nightlyStatus = effectiveNightly,
            unbuiltBadge = unbuiltBadge,
            stateBadge = stateBadge,
        )
    }

    fun filterCounts(
        projects: List<ProjectSummary>,
        nightlyHealth: List<NightlyHealthDot> = emptyList(),
    ): Map<ProjectListFilter, Int> {
        val nightlyByKey = buildNightlyMap(nightlyHealth)
        val counts = LinkedHashMap<ProjectListFilter, Int>(ProjectListFilter.entries.size)
        for (filter in ProjectListFilter.entries) {
            counts[filter] = projects.count { project ->
                matchesFilter(project, filter, effectiveNightlyStatus(project, nightlyByKey))
            }
        }
        return counts
    }
}
