package com.sza.pqcontrol.ui.projects

import com.sza.pqcontrol.ui.text.rememberAppText
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.AutoFixHigh
import androidx.compose.material.icons.outlined.Build
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Clear
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Terminal
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import java.util.Locale
import kotlinx.coroutines.delay
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.build.AndroidProjectEligibilityPolicy
import com.sza.pqcontrol.domain.build.BuildStage
import com.sza.pqcontrol.domain.build.RemoteBuildSessionState
import com.sza.pqcontrol.domain.model.NightlyHealthDot
import com.sza.pqcontrol.domain.model.NightlyHealthStatus
import com.sza.pqcontrol.domain.model.PrivateQueueTicket
import com.sza.pqcontrol.domain.model.ProjectPrivateQueue
import com.sza.pqcontrol.domain.model.ProjectSummary
import com.sza.pqcontrol.domain.projects.PrivateQueueGrouper
import com.sza.pqcontrol.domain.projects.ProjectDirectoryQuery
import com.sza.pqcontrol.domain.projects.ProjectListFilter
import com.sza.pqcontrol.domain.projects.ProjectListSort
import com.sza.pqcontrol.domain.projects.ProjectsDirectoryEngine
import com.sza.pqcontrol.domain.projects.SteeringFeedbackTone
import com.sza.pqcontrol.domain.projects.TicketSteeringAction
import com.sza.pqcontrol.domain.projects.TicketSteeringFeedback
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.shell.PqExtensionSeams
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ProjectsDirectoryPane(
    allProjects: List<ProjectSummary>,
    filteredProjects: List<ProjectSummary>,
    nightlyHealth: List<NightlyHealthDot>,
    query: ProjectDirectoryQuery,
    selectedProjectKey: String?,
    onSearchChange: (String) -> Unit,
    onSelectFilter: (ProjectListFilter) -> Unit,
    onSelectSort: (ProjectListSort) -> Unit,
    onClearFilters: () -> Unit,
    onSelectProject: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val nightlyByKey = remember(nightlyHealth) {
        ProjectsDirectoryEngine.buildNightlyMap(nightlyHealth)
    }
    val filterCounts = remember(allProjects, nightlyHealth) {
        ProjectsDirectoryEngine.filterCounts(allProjects, nightlyHealth)
    }

    val sortOptions = remember {
        listOf(
            ProjectListSort.DEFAULT,
            ProjectListSort.NAME,
            ProjectListSort.RUNNABLE_DESC,
            ProjectListSort.UNBUILT_DESC,
        )
    }

    // One scrolling list: on a small phone with the Large size a fixed header would push every project off screen.
    LazyColumn(
        modifier = modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        item {
            OutlinedTextField(
                value = query.searchText,
                onValueChange = onSearchChange,
                placeholder = { Text(stringResource(R.string.projects_search_hint)) },
                leadingIcon = {
                    Icon(
                        imageVector = Icons.Outlined.Search,
                        contentDescription = stringResource(R.string.projects_search_hint),
                    )
                },
                trailingIcon = {
                    if (query.searchText.isNotEmpty()) {
                        IconButton(onClick = { onSearchChange("") }) {
                            Icon(
                                imageVector = Icons.Outlined.Clear,
                                contentDescription = stringResource(R.string.projects_clear_filters),
                            )
                        }
                    }
                },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
        }

        item {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                ProjectListFilter.entries.forEach { filter ->
                    val count = filterCounts[filter] ?: 0
                    val filterLabel = when (filter) {
                        ProjectListFilter.ALL -> stringResource(R.string.projects_filter_all)
                        ProjectListFilter.RUNNABLE -> stringResource(R.string.projects_filter_runnable)
                        ProjectListFilter.STALLED -> stringResource(R.string.projects_filter_stalled)
                        ProjectListFilter.UNBUILT -> stringResource(R.string.projects_filter_unbuilt)
                        ProjectListFilter.NIGHTLY_RED -> stringResource(R.string.projects_filter_nightly_red)
                    }
                    PqActionButton(
                        label = "$filterLabel ($count)",
                        behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                        isSelected = query.filter == filter,
                        onClick = { onSelectFilter(filter) },
                    )
                }
            }
        }

        item {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                sortOptions.forEach { sort ->
                    val sortLabel = when (sort) {
                        ProjectListSort.DEFAULT -> stringResource(R.string.projects_sort_default)
                        ProjectListSort.NAME -> stringResource(R.string.projects_sort_name)
                        ProjectListSort.RUNNABLE_DESC -> stringResource(R.string.projects_sort_runnable)
                        ProjectListSort.UNBUILT_DESC -> stringResource(R.string.projects_sort_unbuilt)
                        ProjectListSort.STALLED_DESC -> stringResource(R.string.projects_filter_stalled)
                    }
                    PqActionButton(
                        label = sortLabel,
                        behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                        isSelected = query.sort == sort,
                        onClick = { onSelectSort(sort) },
                    )
                }
            }
        }

        item {
            Text(
                text = stringResource(R.string.projects_count_summary, filteredProjects.size, allProjects.size),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textMuted,
            )
        }

        if (filteredProjects.isEmpty()) {
            item {
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    color = palette.surfaceRaised,
                    border = BorderStroke(metrics.borderWidth, palette.border),
                    shape = RoundedCornerShape(metrics.cornerRadius),
                ) {
                    Column(
                        modifier = Modifier.padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            text = stringResource(R.string.projects_empty_filtered),
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.textMuted,
                        )
                        PqActionButton(
                            label = stringResource(R.string.projects_clear_filters),
                            onClick = onClearFilters,
                        )
                    }
                }
            }
        } else {
            items(filteredProjects, key = { it.key }) { project ->
                val effectiveNightly = ProjectsDirectoryEngine.effectiveNightlyStatus(project, nightlyByKey)
                ProjectDirectoryRowCard(
                    project = project,
                    effectiveNightly = effectiveNightly,
                    isSelected = selectedProjectKey?.equals(project.key, ignoreCase = true) == true,
                    onClick = { onSelectProject(project.key) },
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ProjectDirectoryRowCard(
    project: ProjectSummary,
    effectiveNightly: NightlyHealthStatus,
    isSelected: Boolean,
    onClick: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val badges = ProjectsDirectoryEngine.buildBadges(project, effectiveNightly, rememberAppText())

    val nightlyColor = when (badges.nightlyStatus) {
        NightlyHealthStatus.GREEN -> palette.success
        NightlyHealthStatus.RED -> palette.danger
        NightlyHealthStatus.STALE -> palette.warning
        NightlyHealthStatus.UNKNOWN -> palette.textMuted
    }
    val nightlyIcon = when (badges.nightlyStatus) {
        NightlyHealthStatus.GREEN -> Icons.Outlined.CheckCircle
        NightlyHealthStatus.RED -> Icons.Outlined.ErrorOutline
        NightlyHealthStatus.STALE -> Icons.Outlined.Schedule
        NightlyHealthStatus.UNKNOWN -> Icons.Outlined.Schedule
    }

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick),
        color = if (isSelected) palette.surfaceSelected else palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, if (isSelected) palette.accent else palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "${project.name} (${project.key})",
                    style = MaterialTheme.typography.titleSmall,
                    color = palette.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    text = badges.releaseLabel,
                    style = MaterialTheme.typography.labelMedium,
                    color = palette.accent,
                )
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                StatusChipText(
                    text = stringResource(R.string.projects_ready_count, project.runnableCount),
                    color = palette.textPrimary,
                    borderColor = palette.border,
                )
                badges.stalledBadge?.let { idleLabel ->
                    StatusChipText(
                        text = idleLabel,
                        color = palette.warning,
                        borderColor = palette.warning,
                        icon = Icons.Outlined.WarningAmber,
                    )
                }
                StatusChipText(
                    text = badges.nightlyLabel,
                    color = nightlyColor,
                    borderColor = nightlyColor,
                    icon = nightlyIcon,
                )
                badges.unbuiltBadge?.let { unbuiltLabel ->
                    StatusChipText(
                        text = unbuiltLabel,
                        color = palette.info,
                        borderColor = palette.info,
                    )
                }
                badges.stateBadge?.let { stateLabel ->
                    StatusChipText(
                        text = stateLabel,
                        color = palette.warning,
                        borderColor = palette.warning,
                    )
                }
            }
        }
    }
}

private data class QueueSectionFilterOption(
    val key: String,
    val labelRes: Int,
)

private val QUEUE_SECTION_FILTER_OPTIONS = listOf(
    QueueSectionFilterOption("all", R.string.queue_filter_all),
    QueueSectionFilterOption("packages", R.string.queue_filter_packages),
    QueueSectionFilterOption("release-ready", R.string.queue_filter_release_ready),
    QueueSectionFilterOption("waiting", R.string.queue_filter_waiting),
)

private fun ticketMatchesQueueQuery(
    ticket: PrivateQueueTicket,
    packageLabel: String,
    needle: String,
): Boolean {
    if (needle.isEmpty()) return true
    return ticket.id.contains(needle, ignoreCase = true) ||
        ticket.title.contains(needle, ignoreCase = true) ||
        ticket.status.contains(needle, ignoreCase = true) ||
        packageLabel.contains(needle, ignoreCase = true) ||
        ticket.blockerSummary?.contains(needle, ignoreCase = true) == true
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ProjectPrivateQueuePane(
    projectKey: String,
    projectSummary: ProjectSummary?,
    queue: ProjectPrivateQueue?,
    seams: PqExtensionSeams,
    isOnline: Boolean,
    showBackButton: Boolean,
    steeringBusyTicketId: String?,
    steeringFeedback: TicketSteeringFeedback?,
    onBack: () -> Unit,
    onRefreshQueue: () -> Unit,
    onSteerTicket: (ticketId: String, action: TicketSteeringAction) -> Unit,
    onDismissFeedback: () -> Unit,
    activeBuildState: RemoteBuildSessionState? = null,
    onOpenBuildSheet: () -> Unit = {},
    queueSectionFilter: String = "all",
    queueSearchQuery: String = "",
    isLoadingMore: Boolean = false,
    onLoadMore: () -> Unit = {},
    onLoadAll: () -> Unit = {},
    onUpdateQueueFilter: (section: String, query: String) -> Unit = { _, _ -> },
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    BackHandler(enabled = showBackButton, onBack = onBack)

    val normalizedQueue = remember(queue) {
        queue?.let { PrivateQueueGrouper.normalizeQueue(it) }
    }
    val activeSectionFilter = queueSectionFilter.trim().lowercase(Locale.ROOT).ifEmpty { "all" }
    val isPagingOnline = normalizedQueue?.pagingSupported == true && isOnline
    val isLocalFilterActive = normalizedQueue != null && !isPagingOnline
    var searchDraft by rememberSaveable(projectKey) { mutableStateOf(queueSearchQuery) }
    LaunchedEffect(projectKey, queueSearchQuery) {
        if (searchDraft.trim() != queueSearchQuery) {
            searchDraft = queueSearchQuery
        }
    }
    LaunchedEffect(projectKey, searchDraft, isPagingOnline, activeSectionFilter, queueSearchQuery) {
        if (isPagingOnline && searchDraft.trim() != queueSearchQuery) {
            delay(300L)
            onUpdateQueueFilter(activeSectionFilter, searchDraft)
        }
    }
    val effectiveQuery = (if (isLocalFilterActive) searchDraft else queueSearchQuery).trim()
    val isFilterActive = activeSectionFilter != "all" || effectiveQuery.isNotEmpty()
    val applySectionFilterLocally = normalizedQueue != null &&
        activeSectionFilter != "all" &&
        (isLocalFilterActive || normalizedQueue.activeSectionFilter != activeSectionFilter)
    val applyQueryFilterLocally = isLocalFilterActive && effectiveQuery.isNotEmpty()
    val filteredPackages = remember(normalizedQueue, activeSectionFilter, applySectionFilterLocally, applyQueryFilterLocally, effectiveQuery) {
        if (normalizedQueue == null) {
            emptyList()
        } else if (applySectionFilterLocally && activeSectionFilter != "packages") {
            emptyList()
        } else if (!applyQueryFilterLocally) {
            normalizedQueue.packages
        } else {
            normalizedQueue.packages.mapNotNull { pkg ->
                val matches = pkg.tickets.filter { ticketMatchesQueueQuery(it, pkg.label, effectiveQuery) }
                if (matches.isEmpty()) null else pkg.copy(tickets = matches)
            }
        }
    }
    val filteredReleaseReady = remember(normalizedQueue, activeSectionFilter, applySectionFilterLocally, applyQueryFilterLocally, effectiveQuery) {
        if (normalizedQueue == null) {
            emptyList()
        } else if (applySectionFilterLocally && activeSectionFilter != "release-ready") {
            emptyList()
        } else if (!applyQueryFilterLocally) {
            normalizedQueue.releaseReady
        } else {
            normalizedQueue.releaseReady.filter { ticketMatchesQueueQuery(it, "release-ready", effectiveQuery) }
        }
    }
    val filteredWaiting = remember(normalizedQueue, activeSectionFilter, applySectionFilterLocally, applyQueryFilterLocally, effectiveQuery) {
        if (normalizedQueue == null) {
            emptyList()
        } else if (applySectionFilterLocally && activeSectionFilter != "waiting") {
            emptyList()
        } else if (!applyQueryFilterLocally) {
            normalizedQueue.waiting
        } else {
            normalizedQueue.waiting.filter { ticketMatchesQueueQuery(it, "waiting", effectiveQuery) }
        }
    }
    val loadedCount = normalizedQueue?.let { q ->
        q.loadedRowCount.takeIf { it > 0 }
            ?: (q.packages.sumOf { it.tickets.size } + q.releaseReady.size + q.waiting.size)
    } ?: 0
    val visibleCount = filteredPackages.sumOf { it.tickets.size } +
        filteredReleaseReady.size +
        filteredWaiting.size
    val relevantFeedback = steeringFeedback?.takeIf {
        it.projectKey.equals(projectKey, ignoreCase = true)
    }

    LazyColumn(
        modifier = modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        item {
                QueueCardSurface {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (showBackButton) {
                            PqActionButton(
                                label = stringResource(R.string.queue_back_to_projects),
                                behavior = ButtonBehavior.CHILD_NAVIGATION,
                                icon = Icons.AutoMirrored.Outlined.ArrowBack,
                                onClick = onBack,
                            )
                        }
                        Column(modifier = Modifier.weight(1f)) {
                            val displayName = projectSummary?.name ?: projectKey
                            val relLabel = (normalizedQueue?.currentRelease ?: projectSummary?.currentRelease)
                                ?.let { "v$it" } ?: stringResource(R.string.projects_no_version)
                            Text(
                                text = "$displayName ($projectKey) - $relLabel",
                                style = MaterialTheme.typography.titleMedium,
                                color = palette.textPrimary,
                            )
                            val pkgCount = normalizedQueue?.serverPackageCount
                                ?: normalizedQueue?.packages?.sumOf { it.tickets.size }
                                ?: 0
                            val readyCount = normalizedQueue?.serverReleaseReadyCount
                                ?: normalizedQueue?.releaseReady?.size
                                ?: 0
                            val waitCount = normalizedQueue?.serverWaitingCount
                                ?: normalizedQueue?.waiting?.size
                                ?: 0
                            Text(
                                text = stringResource(R.string.projects_queue_summary, pkgCount, readyCount, waitCount),
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textMuted,
                            )
                            if (normalizedQueue != null) {
                                val expectedTotal = normalizedQueue.totalCount
                                val expectedFiltered = normalizedQueue.filteredCount
                                val shownSummary = when {
                                    !isLocalFilterActive && isFilterActive &&
                                        expectedFiltered != null && expectedTotal != null && expectedFiltered < expectedTotal ->
                                        stringResource(R.string.queue_filtered_loaded_summary, loadedCount, expectedFiltered, expectedTotal)
                                    expectedTotal != null && (
                                        normalizedQueue.truncated ||
                                            normalizedQueue.hasMore ||
                                            loadedCount < expectedTotal ||
                                            (isLocalFilterActive && isFilterActive)
                                        ) ->
                                        stringResource(
                                            R.string.queue_loaded_summary,
                                            if (isLocalFilterActive && isFilterActive) visibleCount else loadedCount,
                                            expectedTotal,
                                        )
                                    isLocalFilterActive && isFilterActive ->
                                        stringResource(R.string.queue_loaded_summary, visibleCount, loadedCount)
                                    else -> null
                                }
                                if (shownSummary != null) {
                                    Text(
                                        text = shownSummary,
                                        style = MaterialTheme.typography.bodySmall,
                                        color = palette.textMuted,
                                    )
                                }
                            }
                        }
                    }

                    Spacer(modifier = Modifier.height(6.dp))
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                        verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    ) {
                        val appText = rememberAppText()
                        val isAndroidEligible = remember(projectSummary, appText) {
                            AndroidProjectEligibilityPolicy.evaluate(projectSummary, appText).isEligible
                        }
                        if (seams.remoteBuild?.isAvailable == true && isAndroidEligible) {
                            PqActionButton(
                                label = stringResource(R.string.action_build_deliver),
                                rank = ButtonRank.PRIMARY,
                                enabled = isOnline,
                                icon = Icons.Outlined.Build,
                                onClick = { seams.remoteBuild.startBuildAndDeliver(projectKey) },
                            )
                        }
                        if (seams.remoteSessions?.isAvailable == true) {
                            PqActionButton(
                                label = stringResource(R.string.action_start_session),
                                behavior = ButtonBehavior.PARAMETERIZED,
                                icon = Icons.Outlined.Terminal,
                                onClick = { seams.remoteSessions.openSessionLauncher(projectKey, null) },
                            )
                            PqActionButton(
                                label = stringResource(R.string.action_live_sessions),
                                behavior = ButtonBehavior.CHILD_NAVIGATION,
                                icon = Icons.Outlined.PlayArrow,
                                onClick = { seams.remoteSessions.openProjectSessions(projectKey) },
                            )
                        }
                        if (seams.guidedRunner?.isAvailable == true) {
                            PqActionButton(
                                label = stringResource(R.string.action_skills_scripts),
                                behavior = ButtonBehavior.CHILD_NAVIGATION,
                                icon = Icons.Outlined.AutoFixHigh,
                                onClick = { seams.guidedRunner.openSkillScriptRunner(projectKey, null) },
                            )
                        }
                        PqActionButton(
                            label = stringResource(R.string.queue_action_refresh),
                            enabled = isOnline,
                            icon = Icons.Outlined.Refresh,
                            onClick = onRefreshQueue,
                        )
                    }
                }
        }

        if (!isOnline) {
            item {
                    NoticeBannerCard(
                        text = stringResource(R.string.queue_offline_readonly_notice),
                        accentColor = palette.warning,
                        icon = Icons.Outlined.CloudOff,
                    )
                }
            }

        if (normalizedQueue != null && !normalizedQueue.pagingSupported && normalizedQueue.truncated) {
            item(key = "queue-older-panel-truncated") {
                NoticeBannerCard(
                    text = stringResource(R.string.queue_older_panel_truncated_notice),
                    accentColor = palette.warning,
                    icon = Icons.Outlined.WarningAmber,
                )
            }
        }

            if (activeBuildState != null && activeBuildState.stage != BuildStage.IDLE) {
            item {
                    val buildAccent = when (activeBuildState.stage) {
                        BuildStage.READY -> palette.success
                        BuildStage.FAILED -> palette.danger
                        else -> palette.accent
                    }
                    val buildIcon = when (activeBuildState.stage) {
                        BuildStage.READY -> Icons.Outlined.CheckCircle
                        BuildStage.FAILED -> Icons.Outlined.ErrorOutline
                        else -> Icons.Outlined.Build
                    }
                    val versionSuffix = activeBuildState.version?.takeIf { it.isNotBlank() }?.let { " ($it)" }.orEmpty()
                    QueueCardSurface {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(
                                imageVector = buildIcon,
                                contentDescription = stringResource(activeBuildState.stage.labelRes),
                                tint = buildAccent,
                                modifier = Modifier.size(18.dp),
                            )
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = "${stringResource(R.string.build_sheet_title)}: ${stringResource(activeBuildState.stage.labelRes)}$versionSuffix",
                                    style = MaterialTheme.typography.labelLarge,
                                    color = buildAccent,
                                )
                                val detailText = activeBuildState.failureReason?.takeIf { it.isNotBlank() }
                                    ?: activeBuildState.statusMessage
                                if (detailText.isNotBlank()) {
                                    Text(
                                        text = detailText,
                                        style = MaterialTheme.typography.bodySmall,
                                        color = palette.textMuted,
                                    )
                                }
                            }
                            PqActionButton(
                                label = if (activeBuildState.canInstall) {
                                    stringResource(R.string.build_action_install)
                                } else {
                                    stringResource(R.string.build_action_open)
                                },
                                rank = if (activeBuildState.canInstall) ButtonRank.PRIMARY else ButtonRank.ORDINARY,
                                onClick = onOpenBuildSheet,
                            )
                        }
                    }
                }
            }

            if (relevantFeedback != null) {
            item {
                    val toneColor = when (relevantFeedback.tone) {
                        SteeringFeedbackTone.SUCCESS -> palette.success
                        SteeringFeedbackTone.WARNING -> palette.warning
                        SteeringFeedbackTone.ERROR -> palette.danger
                        SteeringFeedbackTone.INFO -> palette.info
                    }
                    val toneIcon = when (relevantFeedback.tone) {
                        SteeringFeedbackTone.SUCCESS -> Icons.Outlined.CheckCircle
                        SteeringFeedbackTone.WARNING -> Icons.Outlined.WarningAmber
                        SteeringFeedbackTone.ERROR -> Icons.Outlined.ErrorOutline
                        SteeringFeedbackTone.INFO -> Icons.Outlined.Schedule
                    }
                    NoticeBannerCard(
                        text = relevantFeedback.message,
                        accentColor = toneColor,
                        icon = toneIcon,
                        onDismiss = onDismissFeedback,
                    )
                }
            }

            if (normalizedQueue == null) {
            item {
                    QueueCardSurface {
                        Text(
                            text = stringResource(R.string.empty_queue),
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.textMuted,
                        )
                    }
            }
        } else {
            item(key = "queue-controls") {
                QueueCardSurface {
                    OutlinedTextField(
                        value = searchDraft,
                        onValueChange = { next ->
                            searchDraft = next
                            if (!isPagingOnline) {
                                onUpdateQueueFilter(activeSectionFilter, next)
                            }
                        },
                        placeholder = { Text(stringResource(R.string.queue_search_hint)) },
                        leadingIcon = {
                            Icon(
                                imageVector = Icons.Outlined.Search,
                                contentDescription = stringResource(R.string.queue_search_hint),
                            )
                        },
                        trailingIcon = {
                            if (searchDraft.isNotEmpty()) {
                                IconButton(
                                    onClick = {
                                        searchDraft = ""
                                        onUpdateQueueFilter(activeSectionFilter, "")
                                    },
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.Clear,
                                        contentDescription = stringResource(R.string.queue_filter_clear),
                                    )
                                }
                            }
                        },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                        keyboardActions = KeyboardActions(
                            onSearch = { onUpdateQueueFilter(activeSectionFilter, searchDraft) },
                        ),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        QUEUE_SECTION_FILTER_OPTIONS.forEach { option ->
                            PqActionButton(
                                label = stringResource(option.labelRes),
                                behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                                isSelected = activeSectionFilter == option.key,
                                onClick = { onUpdateQueueFilter(option.key, searchDraft) },
                            )
                        }
                    }
                }
            }

            val hasVisibleTickets = filteredPackages.any { it.tickets.isNotEmpty() } ||
                filteredReleaseReady.isNotEmpty() ||
                filteredWaiting.isNotEmpty()

            if (!hasVisibleTickets) {
                if (isFilterActive && (normalizedQueue.totalCount ?: loadedCount) > 0) {
                    item(key = "queue-empty-filtered") {
                        QueueCardSurface {
                            Text(
                                text = stringResource(R.string.queue_empty_filtered),
                                style = MaterialTheme.typography.bodyMedium,
                                color = palette.textMuted,
                            )
                            PqActionButton(
                                label = stringResource(R.string.queue_filter_clear),
                                onClick = {
                                    searchDraft = ""
                                    onUpdateQueueFilter("all", "")
                                },
                            )
                        }
                    }
                } else {
                    item {
                        QueueCardSurface {
                            Text(
                                text = stringResource(R.string.queue_empty_tickets),
                                style = MaterialTheme.typography.bodyMedium,
                                color = palette.textMuted,
                            )
                        }
                    }
                }
            }

            filteredPackages.forEach { pkg ->
                item(key = "pkg-header-${pkg.packageNumber}-${pkg.label}") {
                    QueueSectionHeader(
                        title = "${stringResource(R.string.section_packages)} - ${packageTitle(pkg.label, pkg.packageNumber)} (${pkg.tickets.size})",
                    )
                }
                items(pkg.tickets, key = { "pkg-${pkg.packageNumber}-${it.id}" }) { ticket ->
                    PrivateQueueTicketCard(
                        ticket = ticket,
                        isOnline = isOnline,
                        isBusy = steeringBusyTicketId?.equals(ticket.id, ignoreCase = true) == true,
                        onSteer = { action -> onSteerTicket(ticket.id, action) },
                        onStartSession = if (seams.remoteSessions?.isAvailable == true) {
                            { seams.remoteSessions.openSessionLauncher(projectKey, ticket.id) }
                        } else {
                            null
                        },
                        onOpenSpec = if (seams.triage?.isAvailable == true) {
                            { seams.triage.openSpecReader(projectKey, ticket.id) }
                        } else {
                            null
                        },
                    )
                }
            }

            if (filteredReleaseReady.isNotEmpty()) {
                item(key = "section-release-ready") {
                    QueueSectionHeader(
                        title = "${stringResource(R.string.section_release_ready)} (${filteredReleaseReady.size})",
                    )
                }
                items(filteredReleaseReady, key = { "ready-${it.id}" }) { ticket ->
                    PrivateQueueTicketCard(
                        ticket = ticket,
                        isOnline = isOnline,
                        isBusy = steeringBusyTicketId?.equals(ticket.id, ignoreCase = true) == true,
                        onSteer = { action -> onSteerTicket(ticket.id, action) },
                        onStartSession = if (seams.remoteSessions?.isAvailable == true) {
                            { seams.remoteSessions.openSessionLauncher(projectKey, ticket.id) }
                        } else {
                            null
                        },
                        onOpenSpec = if (seams.triage?.isAvailable == true) {
                            { seams.triage.openSpecReader(projectKey, ticket.id) }
                        } else {
                            null
                        },
                    )
                }
            }

            if (filteredWaiting.isNotEmpty()) {
                item(key = "section-waiting") {
                    QueueSectionHeader(
                        title = "${stringResource(R.string.section_waiting)} (${filteredWaiting.size})",
                    )
                }
                items(filteredWaiting, key = { "wait-${it.id}" }) { ticket ->
                    PrivateQueueTicketCard(
                        ticket = ticket,
                        isOnline = isOnline,
                        isBusy = steeringBusyTicketId?.equals(ticket.id, ignoreCase = true) == true,
                        onSteer = { action -> onSteerTicket(ticket.id, action) },
                        onStartSession = if (seams.remoteSessions?.isAvailable == true) {
                            { seams.remoteSessions.openSessionLauncher(projectKey, ticket.id) }
                        } else {
                            null
                        },
                        onOpenSpec = if (seams.triage?.isAvailable == true) {
                            { seams.triage.openSpecReader(projectKey, ticket.id) }
                        } else {
                            null
                        },
                    )
                }
            }

            if (normalizedQueue.pagingSupported && normalizedQueue.hasMore) {
                item(key = "queue-paging-controls") {
                    QueueCardSurface {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                            verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                        ) {
                            PqActionButton(
                                label = stringResource(
                                    if (isLoadingMore) R.string.queue_loading_more else R.string.queue_action_load_more,
                                ),
                                rank = ButtonRank.PRIMARY,
                                enabled = isOnline && !isLoadingMore,
                                onClick = onLoadMore,
                            )
                            PqActionButton(
                                label = stringResource(R.string.queue_action_load_all),
                                rank = ButtonRank.ORDINARY,
                                enabled = isOnline && !isLoadingMore,
                                onClick = onLoadAll,
                            )
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
private fun PrivateQueueTicketCard(
    ticket: PrivateQueueTicket,
    isOnline: Boolean,
    isBusy: Boolean,
    onSteer: (TicketSteeringAction) -> Unit,
    onStartSession: (() -> Unit)? = null,
    onOpenSpec: (() -> Unit)? = null,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val actionsEnabled = isOnline && !isBusy

    val swipeState = rememberSwipeToDismissBoxState(
        confirmValueChange = { target ->
            if (!actionsEnabled) {
                false
            } else {
                when (target) {
                    SwipeToDismissBoxValue.StartToEnd -> {
                        onSteer(TicketSteeringAction.PIN)
                        false
                    }
                    SwipeToDismissBoxValue.EndToStart -> {
                        val action = if (ticket.isHeld) {
                            TicketSteeringAction.RELEASE
                        } else {
                            TicketSteeringAction.HOLD
                        }
                        onSteer(action)
                        false
                    }
                    SwipeToDismissBoxValue.Settled -> false
                }
            }
        },
    )

    SwipeToDismissBox(
        state = swipeState,
        enableDismissFromStartToEnd = actionsEnabled,
        enableDismissFromEndToStart = actionsEnabled,
        backgroundContent = {
            val isPinSwipe = swipeState.dismissDirection == SwipeToDismissBoxValue.StartToEnd
            val isEndSwipe = swipeState.dismissDirection == SwipeToDismissBoxValue.EndToStart
            val label = when {
                isPinSwipe -> stringResource(R.string.queue_action_pin)
                isEndSwipe && ticket.isHeld -> stringResource(R.string.queue_action_release)
                isEndSwipe -> stringResource(R.string.queue_action_hold)
                else -> ""
            }
            val bgColor = when {
                isPinSwipe -> palette.surfaceSelected
                isEndSwipe -> palette.surfaceSunken
                else -> palette.surfaceWindow
            }
            Surface(
                modifier = Modifier.fillMaxSize(),
                color = bgColor,
                shape = RoundedCornerShape(metrics.cornerRadius),
                border = BorderStroke(metrics.borderWidth, palette.border),
            ) {
                Box(
                    modifier = Modifier.fillMaxSize().padding(horizontal = 16.dp),
                    contentAlignment = if (isPinSwipe) Alignment.CenterStart else Alignment.CenterEnd,
                ) {
                    if (label.isNotEmpty()) {
                        Text(
                            text = label,
                            style = MaterialTheme.typography.labelLarge,
                            color = palette.textPrimary,
                        )
                    }
                }
            }
        },
        content = {
            Surface(
                modifier = if (onOpenSpec != null) {
                    Modifier.fillMaxWidth().clickable(onClick = onOpenSpec)
                } else {
                    Modifier.fillMaxWidth()
                },
                color = if (ticket.isPinned) palette.surfaceSelected else palette.surfaceRaised,
                border = BorderStroke(
                    metrics.borderWidth,
                    if (ticket.isPinned) palette.accent else palette.border,
                ),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = ticket.id,
                            style = MaterialTheme.typography.labelLarge,
                            color = palette.accent,
                        )
                        if (ticket.isPinned) {
                            StatusChipText(
                                text = stringResource(R.string.projects_chip_pinned),
                                color = palette.accent,
                                borderColor = palette.accent,
                                icon = Icons.Outlined.PushPin,
                            )
                        }
                        if (ticket.isHeld) {
                            StatusChipText(
                                text = stringResource(R.string.projects_badge_held),
                                color = palette.warning,
                                borderColor = palette.warning,
                                icon = Icons.Outlined.Lock,
                            )
                        }
                        ticket.complexity?.let { grade ->
                            StatusChipText(
                                text = "G$grade",
                                color = palette.textMuted,
                                borderColor = palette.border,
                            )
                        }
                        Spacer(modifier = Modifier.weight(1f))
                        Text(
                            text = ticket.status,
                            style = MaterialTheme.typography.labelMedium,
                            color = palette.textMuted,
                        )
                    }

                    Text(
                        text = ticket.title,
                        style = MaterialTheme.typography.bodyMedium,
                        color = palette.textPrimary,
                    )

                    if (!ticket.blockerSummary.isNullOrBlank()) {
                        Text(
                            text = ticket.blockerSummary,
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.warning,
                        )
                    }

                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        PqActionButton(
                            label = stringResource(R.string.queue_action_pin),
                            enabled = actionsEnabled,
                            isSelected = ticket.isPinned,
                            icon = Icons.Outlined.PushPin,
                            onClick = { onSteer(TicketSteeringAction.PIN) },
                        )
                        PqActionButton(
                            label = stringResource(R.string.queue_action_hold),
                            enabled = actionsEnabled && !ticket.isHeld,
                            icon = Icons.Outlined.Lock,
                            onClick = { onSteer(TicketSteeringAction.HOLD) },
                        )
                        PqActionButton(
                            label = stringResource(R.string.queue_action_release),
                            enabled = actionsEnabled && ticket.isHeld,
                            onClick = { onSteer(TicketSteeringAction.RELEASE) },
                        )
                        PqActionButton(
                            label = stringResource(R.string.queue_action_run_now),
                            rank = ButtonRank.PRIMARY,
                            enabled = actionsEnabled,
                            icon = Icons.Outlined.PlayArrow,
                            onClick = { onSteer(TicketSteeringAction.RUN_NOW) },
                        )
                        if (onStartSession != null) {
                            PqActionButton(
                                label = stringResource(R.string.action_start_session),
                                behavior = ButtonBehavior.PARAMETERIZED,
                                icon = Icons.Outlined.Terminal,
                                onClick = onStartSession,
                            )
                        }
                        if (onOpenSpec != null) {
                            PqActionButton(
                                label = stringResource(R.string.action_read_spec),
                                behavior = ButtonBehavior.CHILD_NAVIGATION,
                                icon = Icons.Outlined.Description,
                                onClick = onOpenSpec,
                            )
                        }
                    }
                }
            }
        },
    )
}

@Composable
private fun QueueSectionHeader(title: String) {
    val palette = LocalPqPalette.current
    Text(
        text = title,
        style = MaterialTheme.typography.titleSmall,
        color = palette.textPrimary,
        modifier = Modifier.padding(top = 4.dp),
    )
}

@Composable
private fun QueueCardSurface(content: @Composable () -> Unit) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            content()
        }
    }
}

@Composable
private fun NoticeBannerCard(
    text: String,
    accentColor: Color,
    icon: ImageVector,
    onDismiss: (() -> Unit)? = null,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, accentColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = icon,
                contentDescription = text,
                tint = accentColor,
                modifier = Modifier.size(18.dp),
            )
            Text(
                text = text,
                style = MaterialTheme.typography.bodySmall,
                color = palette.textPrimary,
                modifier = Modifier.weight(1f),
            )
            if (onDismiss != null) {
                IconButton(onClick = onDismiss) {
                    Icon(
                        imageVector = Icons.Outlined.Clear,
                        contentDescription = stringResource(R.string.action_close),
                        tint = palette.textMuted,
                    )
                }
            }
        }
    }
}

@Composable
private fun StatusChipText(
    text: String,
    color: Color,
    borderColor: Color,
    icon: ImageVector? = null,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, borderColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (icon != null) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = color,
                    modifier = Modifier.size(12.dp),
                )
            }
            Text(
                text = text,
                style = MaterialTheme.typography.labelSmall,
                color = color,
            )
        }
    }
}

@Composable
private fun packageTitle(label: String, number: Int): String = when (label) {
    PrivateQueueGrouper.UNSCHEDULED_LABEL -> stringResource(R.string.projects_package_unscheduled)
    PrivateQueueGrouper.numberedPackageLabel(number) -> stringResource(R.string.projects_package_numbered, number)
    else -> label
}
