package com.sza.pqcontrol.domain.projects

import com.sza.pqcontrol.domain.model.ProjectSummary
import com.sza.pqcontrol.ui.shell.AdaptiveShellLayoutResolver
import com.sza.pqcontrol.ui.shell.WindowWidthBucket

enum class ProjectsPaneMode {
    TWO_PANE,
    STACKED_LIST,
    STACKED_DETAIL,
}

data class ProjectsPaneResolution(
    val mode: ProjectsPaneMode,
    val activeProjectKey: String?,
    val showBackButton: Boolean,
)

object AdaptiveProjectsPaneResolver {
    fun resolve(
        widthBucket: WindowWidthBucket,
        projects: List<ProjectSummary>,
        selectedProjectKey: String?,
        isQueueDetailOpen: Boolean,
    ): ProjectsPaneResolution {
        val matchingKey = selectedProjectKey?.takeIf { candidate ->
            projects.any { it.key.equals(candidate, ignoreCase = true) }
        }
        val isTwoPane = AdaptiveShellLayoutResolver.resolve(widthBucket).isTwoPaneProjectsEnabled
        if (isTwoPane) {
            return ProjectsPaneResolution(
                mode = ProjectsPaneMode.TWO_PANE,
                activeProjectKey = matchingKey ?: projects.firstOrNull()?.key,
                showBackButton = false,
            )
        }
        val activeKey = matchingKey ?: if (isQueueDetailOpen) projects.firstOrNull()?.key else null
        return if (isQueueDetailOpen && activeKey != null) {
            ProjectsPaneResolution(
                mode = ProjectsPaneMode.STACKED_DETAIL,
                activeProjectKey = activeKey,
                showBackButton = true,
            )
        } else {
            ProjectsPaneResolution(
                mode = ProjectsPaneMode.STACKED_LIST,
                activeProjectKey = matchingKey ?: projects.firstOrNull()?.key,
                showBackButton = false,
            )
        }
    }
}
