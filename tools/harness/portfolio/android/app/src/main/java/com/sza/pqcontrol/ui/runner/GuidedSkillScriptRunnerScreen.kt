package com.sza.pqcontrol.ui.runner

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.AutoFixHigh
import androidx.compose.material.icons.outlined.Block
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Security
import androidx.compose.material.icons.outlined.Terminal
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.ProjectPrivateQueue
import com.sza.pqcontrol.domain.model.ProjectSummary
import com.sza.pqcontrol.domain.runner.ActiveRunnerExecution
import com.sza.pqcontrol.domain.runner.AdaptiveRunnerLayoutResolver
import com.sza.pqcontrol.domain.runner.GuidedRunnerCatalogProjector
import com.sza.pqcontrol.domain.runner.GuidedRunnerPanelState
import com.sza.pqcontrol.domain.runner.RunnerAccessGate
import com.sza.pqcontrol.domain.runner.RunnerDoubleConfirmStep
import com.sza.pqcontrol.domain.runner.RunnerEntryKind
import com.sza.pqcontrol.domain.runner.RunnerExecutionStatus
import com.sza.pqcontrol.domain.runner.RunnerFeedbackTone
import com.sza.pqcontrol.domain.runner.RunnerFilter
import com.sza.pqcontrol.domain.runner.RunnerImpactLevel
import com.sza.pqcontrol.domain.runner.RunnerLaunchDraft
import com.sza.pqcontrol.domain.runner.RunnerPaneMode
import com.sza.pqcontrol.domain.runner.RunnerParameterKind
import com.sza.pqcontrol.domain.runner.RunnerParameterSchema
import com.sza.pqcontrol.domain.runner.SkillOrScriptCatalogItem
import com.sza.pqcontrol.domain.runner.SkillScriptSafetyPolicy
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import kotlinx.coroutines.delay

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun GuidedSkillScriptRunnerScreen(
    panelState: GuidedRunnerPanelState,
    accessGate: RunnerAccessGate,
    isOnline: Boolean,
    widthBucket: WindowWidthBucket,
    availableProjects: List<ProjectSummary>,
    privateQueues: Map<String, ProjectPrivateQueue>,
    defaultProjectKey: String?,
    onClose: () -> Unit,
    onRefresh: () -> Unit,
    onSelectFilter: (RunnerFilter) -> Unit,
    onSearchChange: (String) -> Unit,
    onSelectItem: (SkillOrScriptCatalogItem) -> Unit,
    onDismissDraft: () -> Unit,
    onDraftProjectChange: (String) -> Unit,
    onDraftTicketChange: (String) -> Unit,
    onDraftParameterChange: (name: String, value: String) -> Unit,
    onSubmitDraft: () -> Unit,
    onConfirmDoubleStepOne: () -> Unit,
    onConfirmDoubleStepTwo: () -> Unit,
    onDismissDoubleConfirm: () -> Unit,
    onDismissFeedback: () -> Unit,
    onOpenLiveSession: ((sessionId: String, projectKey: String?) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    BackHandler(onBack = onClose)

    val grouped = remember(
        panelState.catalog,
        panelState.filter,
        panelState.projectFilterKey,
        panelState.searchQuery,
    ) {
        GuidedRunnerCatalogProjector.filterAndGroup(
            catalog = panelState.catalog,
            filter = panelState.filter,
            projectFilterKey = panelState.projectFilterKey ?: defaultProjectKey,
            searchQuery = panelState.searchQuery,
        )
    }

    val paneMode = AdaptiveRunnerLayoutResolver.resolve(widthBucket)

    // Pinned above the two panes; on a phone they scroll away with the list, or the cards get no room.
    val headerCard: @Composable () -> Unit = {
        Surface(
            modifier = Modifier.fillMaxWidth(),
            color = palette.surfaceRaised,
            border = BorderStroke(metrics.borderWidth, palette.border),
            shape = RoundedCornerShape(metrics.cornerRadius),
        ) {
            Column(
                modifier = Modifier.padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    PqActionButton(
                        label = stringResource(R.string.triage_action_back),
                        behavior = ButtonBehavior.CHILD_NAVIGATION,
                        icon = Icons.AutoMirrored.Outlined.ArrowBack,
                        onClick = onClose,
                    )
                    PqActionButton(
                        label = if (panelState.isRefreshing) {
                            stringResource(R.string.runner_action_refreshing)
                        } else {
                            stringResource(R.string.runner_action_refresh)
                        },
                        enabled = isOnline && !panelState.isRefreshing,
                        icon = Icons.Outlined.Refresh,
                        onClick = onRefresh,
                    )
                }

                Text(
                    text = stringResource(R.string.runner_screen_title),
                    style = MaterialTheme.typography.titleMedium,
                    color = palette.textPrimary,
                )

                Text(
                    text = if (panelState.catalog.allowRawShellRemote) {
                        stringResource(R.string.runner_security_policy_pc_enabled)
                    } else {
                        stringResource(R.string.runner_security_policy_safe_only)
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )

                RunnerPill(
                    text = stringResource(R.string.runner_no_raw_shell_badge),
                    color = palette.info,
                    borderColor = palette.info,
                    icon = Icons.Outlined.Security,
                )
            }
        }
    }

    val searchAndFilters: @Composable () -> Unit = {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            OutlinedTextField(
                value = panelState.searchQuery,
                onValueChange = onSearchChange,
                placeholder = { Text(stringResource(R.string.runner_search_hint)) },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            ) {
                RunnerFilter.entries.forEach { filter ->
                    PqActionButton(
                        label = stringResource(filter.labelRes),
                        behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                        isSelected = panelState.filter == filter,
                        onClick = { onSelectFilter(filter) },
                    )
                }
            }
        }
    }

    val accessBanner: @Composable () -> Unit = {
        if (accessGate !is RunnerAccessGate.Ready) {
            RunnerAccessGateBanner(gate = accessGate)
        }
    }

    Column(
        modifier = modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (paneMode == RunnerPaneMode.TWO_PANE) {
            headerCard()
            accessBanner()
        }

        panelState.feedback?.let { fb ->
            val toneColor = when (fb.tone) {
                RunnerFeedbackTone.SUCCESS -> palette.success
                RunnerFeedbackTone.WARNING -> palette.warning
                RunnerFeedbackTone.ERROR -> palette.danger
                RunnerFeedbackTone.INFO -> palette.info
            }
            val icon = when (fb.tone) {
                RunnerFeedbackTone.SUCCESS -> Icons.Outlined.CheckCircle
                RunnerFeedbackTone.WARNING -> Icons.Outlined.WarningAmber
                RunnerFeedbackTone.ERROR -> Icons.Outlined.ErrorOutline
                RunnerFeedbackTone.INFO -> Icons.Outlined.Security
            }
            RunnerNoticeBanner(
                text = fb.message,
                toneColor = toneColor,
                icon = icon,
                onDismiss = onDismissFeedback,
            )
        }

        if (paneMode == RunnerPaneMode.TWO_PANE) {
            searchAndFilters()
            Row(
                modifier = Modifier.weight(1f).fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                RunnerCatalogListPane(
                    grouped = grouped,
                    hasAnyCatalogItems = panelState.catalog.allItems.isNotEmpty(),
                    showActiveRunInline = false,
                    activeRun = null,
                    onSelectItem = onSelectItem,
                    onOpenLiveSession = onOpenLiveSession,
                    modifier = Modifier.weight(0.54f).fillMaxHeight(),
                )
                Box(modifier = Modifier.weight(0.46f).fillMaxHeight()) {
                    ActiveRunMonitorPane(
                        activeRun = panelState.activeRun,
                        onOpenLiveSession = onOpenLiveSession,
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        } else {
            RunnerCatalogListPane(
                grouped = grouped,
                hasAnyCatalogItems = panelState.catalog.allItems.isNotEmpty(),
                showActiveRunInline = panelState.activeRun != null,
                activeRun = panelState.activeRun,
                onSelectItem = onSelectItem,
                onOpenLiveSession = onOpenLiveSession,
                modifier = Modifier.weight(1f).fillMaxWidth(),
                scrollingControls = {
                    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        headerCard()
                        accessBanner()
                        searchAndFilters()
                    }
                },
            )
        }
    }

    val draft = panelState.selectedDraft
    if (draft != null) {
        RunnerParameterSheet(
            draft = draft,
            accessGate = accessGate,
            isOnline = isOnline,
            availableProjects = availableProjects,
            privateQueues = privateQueues,
            onProjectChange = onDraftProjectChange,
            onTicketChange = onDraftTicketChange,
            onParameterChange = onDraftParameterChange,
            onSubmit = onSubmitDraft,
            onDismiss = onDismissDraft,
        )
    }

    if (panelState.doubleConfirmStep !is RunnerDoubleConfirmStep.Idle) {
        RunnerDoubleConfirmationDialog(
            step = panelState.doubleConfirmStep,
            isOnline = isOnline,
            onConfirmStepOne = onConfirmDoubleStepOne,
            onConfirmStepTwo = onConfirmDoubleStepTwo,
            onDismiss = onDismissDoubleConfirm,
        )
    }
}

@Composable
fun RunnerAccessGateBanner(
    gate: RunnerAccessGate,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    when (gate) {
        RunnerAccessGate.Ready -> Unit

        is RunnerAccessGate.Offline -> {
            Surface(
                modifier = modifier
                    .fillMaxWidth()
                    .semantics { contentDescription = gate.reason },
                color = palette.surfaceSunken,
                border = BorderStroke(metrics.borderWidth, palette.warning),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Row(
                    modifier = Modifier.padding(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.Top,
                ) {
                    Icon(
                        imageVector = Icons.Outlined.CloudOff,
                        contentDescription = stringResource(R.string.runner_offline_readonly_title),
                        tint = palette.warning,
                        modifier = Modifier.size(20.dp),
                    )
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(
                            text = stringResource(R.string.runner_offline_readonly_title),
                            style = MaterialTheme.typography.labelLarge,
                            color = palette.warning,
                        )
                        Text(
                            text = gate.reason,
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textPrimary,
                        )
                        if (gate.isReadOnly) {
                            Text(
                                text = stringResource(R.string.runner_offline_readonly_body),
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textMuted,
                            )
                        }
                    }
                }
            }
        }

        is RunnerAccessGate.MissingHighRiskGrant -> {
            Surface(
                modifier = modifier
                    .fillMaxWidth()
                    .semantics { contentDescription = gate.refusal.userGuidance },
                color = palette.surfaceSunken,
                border = BorderStroke(metrics.borderWidth, palette.warning),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Row(
                    modifier = Modifier.padding(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.Top,
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Lock,
                        contentDescription = stringResource(R.string.sessions_grant_missing_title),
                        tint = palette.warning,
                        modifier = Modifier.size(20.dp),
                    )
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(
                            text = stringResource(R.string.sessions_grant_missing_title),
                            style = MaterialTheme.typography.labelLarge,
                            color = palette.warning,
                        )
                        Text(
                            text = gate.refusal.userGuidance,
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textPrimary,
                        )
                        gate.guidanceSteps.forEach { step ->
                            Text(
                                text = step,
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textMuted,
                            )
                        }
                        Text(
                            text = stringResource(R.string.sessions_grant_missing_no_self_widen),
                            style = MaterialTheme.typography.labelSmall,
                            color = palette.textMuted,
                        )
                    }
                }
            }
        }

        is RunnerAccessGate.AuthRejected -> {
            Surface(
                modifier = modifier
                    .fillMaxWidth()
                    .semantics { contentDescription = gate.reason },
                color = palette.surfaceSunken,
                border = BorderStroke(metrics.borderWidth, palette.danger),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Row(
                    modifier = Modifier.padding(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.Top,
                ) {
                    Icon(
                        imageVector = Icons.Outlined.ErrorOutline,
                        contentDescription = stringResource(R.string.sessions_auth_rejected_title),
                        tint = palette.danger,
                        modifier = Modifier.size(20.dp),
                    )
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(
                            text = stringResource(R.string.sessions_auth_rejected_title),
                            style = MaterialTheme.typography.labelLarge,
                            color = palette.danger,
                        )
                        Text(
                            text = gate.reason,
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textPrimary,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun RunnerCatalogListPane(
    grouped: com.sza.pqcontrol.domain.runner.GroupedRunnerCatalog,
    hasAnyCatalogItems: Boolean,
    showActiveRunInline: Boolean,
    activeRun: ActiveRunnerExecution?,
    onSelectItem: (SkillOrScriptCatalogItem) -> Unit,
    onOpenLiveSession: ((sessionId: String, projectKey: String?) -> Unit)?,
    modifier: Modifier = Modifier,
    scrollingControls: (@Composable () -> Unit)? = null,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    // The run card is inserted above the anchored first item, so a new run must be scrolled into view.
    val listState = rememberLazyListState()
    val inlineRunId = activeRun?.runId.takeIf { showActiveRunInline }
    val runCardIndex = if (scrollingControls != null) 1 else 0
    LaunchedEffect(inlineRunId) {
        if (inlineRunId != null) listState.animateScrollToItem(runCardIndex)
    }

    LazyColumn(
        state = listState,
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (scrollingControls != null) {
            item(key = "controls") { scrollingControls() }
        }

        if (showActiveRunInline && activeRun != null) {
            item(key = "active_run") {
                ActiveRunMonitorPane(
                    activeRun = activeRun,
                    onOpenLiveSession = onOpenLiveSession,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }

        if (grouped.totalCount == 0) {
            item(key = "empty") {
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    color = palette.surfaceRaised,
                    border = BorderStroke(metrics.borderWidth, palette.border),
                    shape = RoundedCornerShape(metrics.cornerRadius),
                ) {
                    Text(
                        text = if (hasAnyCatalogItems) {
                            stringResource(R.string.runner_empty_filtered)
                        } else {
                            stringResource(R.string.runner_empty_catalog)
                        },
                        style = MaterialTheme.typography.bodyMedium,
                        color = palette.textMuted,
                        modifier = Modifier.padding(14.dp),
                    )
                }
            }
        } else {
            if (grouped.safeSkills.isNotEmpty()) {
                item(key = "header_skills") {
                    Text(
                        text = "${stringResource(RunnerEntryKind.SAFE_SKILL.sectionTitleRes)} (${grouped.safeSkills.size})",
                        style = MaterialTheme.typography.titleSmall,
                        color = palette.textPrimary,
                    )
                }
                items(
                    items = grouped.safeSkills,
                    key = { "skill:${it.id}" },
                ) { item ->
                    RunnerCatalogCard(
                        item = item,
                        onConfigure = { onSelectItem(item) },
                    )
                }
            }

            if (grouped.projectScripts.isNotEmpty()) {
                item(key = "header_scripts") {
                    Spacer(modifier = Modifier.height(4.dp))
                    Text(
                        text = "${stringResource(RunnerEntryKind.PROJECT_SCRIPT.sectionTitleRes)} (${grouped.projectScripts.size})",
                        style = MaterialTheme.typography.titleSmall,
                        color = palette.textPrimary,
                    )
                }
                items(
                    items = grouped.projectScripts,
                    key = { "script:${it.id}" },
                ) { item ->
                    RunnerCatalogCard(
                        item = item,
                        onConfigure = { onSelectItem(item) },
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RunnerCatalogCard(
    item: SkillOrScriptCatalogItem,
    onConfigure: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val isForbidden = item.impactLevel == RunnerImpactLevel.FORBIDDEN_ONE_WAY_RELEASE
    val isHighImpact = item.impactLevel == RunnerImpactLevel.HIGH_IMPACT || item.requiresDoubleConfirmation
    val borderColor = when {
        isForbidden -> palette.danger
        isHighImpact -> palette.warning
        else -> palette.border
    }

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, borderColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(
                    imageVector = if (item.kind == RunnerEntryKind.SAFE_SKILL) {
                        Icons.Outlined.AutoFixHigh
                    } else {
                        Icons.Outlined.Terminal
                    },
                    contentDescription = null,
                    tint = when {
                        isForbidden -> palette.danger
                        isHighImpact -> palette.warning
                        else -> palette.accent
                    },
                    modifier = Modifier.size(20.dp),
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = item.displayName,
                        style = MaterialTheme.typography.titleSmall,
                        color = palette.textPrimary,
                    )
                    Text(
                        text = item.id,
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textMuted,
                    )
                }
            }

            if (item.description.isNotBlank()) {
                Text(
                    text = item.description,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (item.category.isNotBlank()) {
                    RunnerPill(
                        text = item.category,
                        color = palette.textPrimary,
                        borderColor = palette.border,
                    )
                }
                val projectKey = item.projectKey
                if (!projectKey.isNullOrBlank()) {
                    RunnerPill(
                        text = stringResource(R.string.runner_project_chip, projectKey),
                        color = palette.info,
                        borderColor = palette.info,
                    )
                }
                if (item.requiresPcConfirm) {
                    RunnerPill(
                        text = stringResource(R.string.runner_badge_pc_confirm),
                        color = palette.warning,
                        borderColor = palette.warning,
                        icon = Icons.Outlined.Lock,
                    )
                }
                if (isForbidden) {
                    RunnerPill(
                        text = stringResource(R.string.runner_badge_release_blocked),
                        color = palette.danger,
                        borderColor = palette.danger,
                        icon = Icons.Outlined.Block,
                    )
                } else if (isHighImpact) {
                    RunnerPill(
                        text = stringResource(R.string.runner_badge_double_confirm),
                        color = palette.warning,
                        borderColor = palette.warning,
                        icon = Icons.Outlined.WarningAmber,
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = if (item.parameters.isEmpty()) {
                        stringResource(R.string.runner_params_none)
                    } else {
                        stringResource(R.string.runner_params_count, item.parameters.size)
                    },
                    style = MaterialTheme.typography.labelSmall,
                    color = palette.textMuted,
                )
                PqActionButton(
                    label = if (isForbidden) {
                        stringResource(R.string.runner_action_blocked)
                    } else {
                        stringResource(R.string.runner_action_configure_run)
                    },
                    behavior = ButtonBehavior.PARAMETERIZED,
                    rank = if (isHighImpact) ButtonRank.ORDINARY else ButtonRank.PRIMARY,
                    enabled = !isForbidden,
                    icon = if (isForbidden) Icons.Outlined.Block else Icons.Outlined.PlayArrow,
                    onClick = onConfigure,
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RunnerParameterSheet(
    draft: RunnerLaunchDraft,
    accessGate: RunnerAccessGate,
    isOnline: Boolean,
    availableProjects: List<ProjectSummary>,
    privateQueues: Map<String, ProjectPrivateQueue>,
    onProjectChange: (String) -> Unit,
    onTicketChange: (String) -> Unit,
    onParameterChange: (name: String, value: String) -> Unit,
    onSubmit: () -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = palette.surfaceRaised,
    ) {
        RunnerParameterSheetContent(
            draft = draft,
            accessGate = accessGate,
            isOnline = isOnline,
            availableProjects = availableProjects,
            privateQueues = privateQueues,
            onProjectChange = onProjectChange,
            onTicketChange = onTicketChange,
            onParameterChange = onParameterChange,
            onSubmit = onSubmit,
            onDismiss = onDismiss,
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun RunnerParameterSheetContent(
    draft: RunnerLaunchDraft,
    accessGate: RunnerAccessGate,
    isOnline: Boolean,
    availableProjects: List<ProjectSummary>,
    privateQueues: Map<String, ProjectPrivateQueue>,
    onProjectChange: (String) -> Unit,
    onTicketChange: (String) -> Unit,
    onParameterChange: (name: String, value: String) -> Unit,
    onSubmit: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val item = draft.item
    val isForbidden = item.impactLevel == RunnerImpactLevel.FORBIDDEN_ONE_WAY_RELEASE
    val isHighImpact = item.impactLevel == RunnerImpactLevel.HIGH_IMPACT || item.requiresDoubleConfirmation

    val selectedQueueTickets = remember(draft.selectedProjectKey, privateQueues) {
        val queue = privateQueues.entries
            .firstOrNull { it.key.equals(draft.selectedProjectKey.trim(), ignoreCase = true) }
            ?.value
        if (queue == null) {
            emptyList()
        } else {
            buildList {
                queue.packages.forEach { addAll(it.tickets) }
                addAll(queue.releaseReady)
                addAll(queue.waiting)
            }.distinctBy { it.id }.take(12)
        }
    }

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            text = item.displayName,
            style = MaterialTheme.typography.titleMedium,
            color = palette.textPrimary,
        )
        Text(
            text = "${stringResource(item.kind.sectionTitleRes)} | ${item.id}",
            style = MaterialTheme.typography.bodySmall,
            color = palette.textMuted,
        )
        if (item.description.isNotBlank()) {
            Text(
                text = item.description,
                style = MaterialTheme.typography.bodySmall,
                color = palette.textMuted,
            )
        }

        if (accessGate !is RunnerAccessGate.Ready) {
            RunnerAccessGateBanner(gate = accessGate)
        }

        if (item.requiresPcConfirm) {
            RunnerNoticeBanner(
                text = stringResource(R.string.runner_pc_confirm_note),
                toneColor = palette.warning,
                icon = Icons.Outlined.Lock,
                onDismiss = null,
            )
        }
        if (isHighImpact) {
            RunnerNoticeBanner(
                text = stringResource(R.string.runner_double_confirm_note),
                toneColor = palette.warning,
                icon = Icons.Outlined.WarningAmber,
                onDismiss = null,
            )
        }

        if (availableProjects.isNotEmpty() || item.parameters.any { it.kind == RunnerParameterKind.PROJECT }) {
            Text(
                text = stringResource(R.string.runner_picker_project_heading),
                style = MaterialTheme.typography.labelLarge,
                color = palette.textPrimary,
            )
            if (availableProjects.isNotEmpty()) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    availableProjects.take(12).forEach { project ->
                        PqActionButton(
                            label = project.key,
                            behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                            isSelected = draft.selectedProjectKey.equals(project.key, ignoreCase = true),
                            enabled = !draft.isSubmitting,
                            onClick = { onProjectChange(project.key) },
                        )
                    }
                }
            } else {
                OutlinedTextField(
                    value = draft.selectedProjectKey,
                    onValueChange = onProjectChange,
                    label = { Text(stringResource(R.string.runner_picker_project_heading)) },
                    singleLine = true,
                    enabled = !draft.isSubmitting,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }

        val hasTicketParam = item.parameters.any { it.kind == RunnerParameterKind.TICKET }
        if (hasTicketParam || selectedQueueTickets.isNotEmpty()) {
            Text(
                text = stringResource(R.string.runner_picker_ticket_heading),
                style = MaterialTheme.typography.labelLarge,
                color = palette.textPrimary,
            )
            if (selectedQueueTickets.isNotEmpty()) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    selectedQueueTickets.forEach { ticket ->
                        PqActionButton(
                            label = ticket.id,
                            behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                            isSelected = draft.selectedTicketId.equals(ticket.id, ignoreCase = true),
                            enabled = !draft.isSubmitting,
                            onClick = { onTicketChange(ticket.id) },
                        )
                    }
                }
            }
            if (hasTicketParam) {
                OutlinedTextField(
                    value = draft.selectedTicketId,
                    onValueChange = onTicketChange,
                    label = { Text(stringResource(R.string.runner_picker_ticket_heading)) },
                    singleLine = true,
                    enabled = !draft.isSubmitting,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }

        item.parameters
            .filter { it.kind != RunnerParameterKind.PROJECT && it.kind != RunnerParameterKind.TICKET }
            .forEach { schema ->
                TypedParameterControl(
                    schema = schema,
                    value = draft.parameterValues[schema.name].orEmpty(),
                    enabled = !draft.isSubmitting,
                    onValueChange = { onParameterChange(schema.name, it) },
                )
            }

        if (!draft.validationError.isNullOrBlank()) {
            Text(
                text = draft.validationError,
                style = MaterialTheme.typography.bodySmall,
                color = palette.danger,
            )
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap, Alignment.End),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            PqActionButton(
                label = stringResource(R.string.action_cancel),
                enabled = !draft.isSubmitting,
                onClick = onDismiss,
            )
            PqActionButton(
                label = when {
                    draft.isSubmitting -> stringResource(R.string.runner_action_starting)
                    isHighImpact -> stringResource(R.string.runner_action_review_confirm)
                    else -> stringResource(R.string.runner_action_run_now)
                },
                rank = if (isHighImpact) ButtonRank.DESTRUCTIVE else ButtonRank.PRIMARY,
                enabled = isOnline && !draft.isSubmitting && !isForbidden,
                icon = Icons.Outlined.PlayArrow,
                onClick = onSubmit,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TypedParameterControl(
    schema: RunnerParameterSchema,
    value: String,
    enabled: Boolean,
    onValueChange: (String) -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val heading = if (schema.required) "${schema.label} *" else schema.label

    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(
            text = heading,
            style = MaterialTheme.typography.labelLarge,
            color = palette.textPrimary,
        )
        if (schema.description.isNotBlank()) {
            Text(
                text = schema.description,
                style = MaterialTheme.typography.bodySmall,
                color = palette.textMuted,
            )
        }
        when (schema.kind) {
            RunnerParameterKind.ENUM -> {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    schema.options.forEach { opt ->
                        PqActionButton(
                            label = opt,
                            behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                            isSelected = value.equals(opt, ignoreCase = true),
                            enabled = enabled,
                            onClick = { onValueChange(opt) },
                        )
                    }
                }
            }

            RunnerParameterKind.BOOLEAN -> {
                val checked = value.equals("true", ignoreCase = true)
                Row(
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Switch(
                        checked = checked,
                        onCheckedChange = { onValueChange(if (it) "true" else "false") },
                        enabled = enabled,
                    )
                    Text(
                        text = stringResource(if (checked) R.string.runner_bool_true else R.string.runner_bool_false),
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textPrimary,
                    )
                }
            }

            RunnerParameterKind.INTEGER -> {
                OutlinedTextField(
                    value = value,
                    onValueChange = onValueChange,
                    singleLine = true,
                    enabled = enabled,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    placeholder = { Text(schema.defaultValue.ifBlank { stringResource(R.string.runner_int_placeholder) }) },
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            RunnerParameterKind.STRING,
            RunnerParameterKind.PROJECT,
            RunnerParameterKind.TICKET,
            -> {
                OutlinedTextField(
                    value = value,
                    onValueChange = onValueChange,
                    singleLine = true,
                    enabled = enabled,
                    placeholder = { Text(schema.defaultValue.ifBlank { stringResource(R.string.runner_string_placeholder, schema.label) }) },
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
    }
}

@Composable
fun RunnerDoubleConfirmationDialog(
    step: RunnerDoubleConfirmStep,
    isOnline: Boolean,
    onConfirmStepOne: () -> Unit,
    onConfirmStepTwo: () -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    var nowMs by remember(step) { mutableLongStateOf(System.currentTimeMillis()) }

    LaunchedEffect(step) {
        if (step is RunnerDoubleConfirmStep.AwaitingSecondConfirm) {
            while (SkillScriptSafetyPolicy.remainingCooldownMs(step.firstAtEpochMs, nowMs) > 0L) {
                delay(100L)
                nowMs = System.currentTimeMillis()
            }
        }
    }

    when (step) {
        RunnerDoubleConfirmStep.Idle -> Unit

        is RunnerDoubleConfirmStep.AwaitingFirstConfirm -> {
            AlertDialog(
                onDismissRequest = onDismiss,
                containerColor = palette.surfaceRaised,
                title = {
                    Text(
                        text = stringResource(R.string.runner_confirm_step1_title),
                        color = palette.textPrimary,
                    )
                },
                text = {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = stringResource(
                                R.string.runner_confirm_step1_body,
                                step.actionLabel,
                                step.targetId,
                                step.projectKey.ifBlank { stringResource(R.string.runner_portfolio_fallback) },
                            ),
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.textPrimary,
                        )
                        Text(
                            text = stringResource(R.string.runner_confirm_params_line, step.parameterSummary),
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textMuted,
                        )
                        Text(
                            text = stringResource(R.string.runner_double_confirm_note),
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.warning,
                        )
                    }
                },
                dismissButton = {
                    PqActionButton(
                        label = stringResource(R.string.action_cancel),
                        onClick = onDismiss,
                    )
                },
                confirmButton = {
                    PqActionButton(
                        label = stringResource(R.string.runner_confirm_step1_button),
                        rank = ButtonRank.DESTRUCTIVE,
                        enabled = isOnline,
                        onClick = onConfirmStepOne,
                    )
                },
            )
        }

        is RunnerDoubleConfirmStep.AwaitingSecondConfirm -> {
            val remainingMs = SkillScriptSafetyPolicy.remainingCooldownMs(step.firstAtEpochMs, nowMs)
            val cooldownSec = ((remainingMs + 999L) / 1_000L).toInt()
            val confirmLabel = if (remainingMs > 0L) {
                stringResource(R.string.runner_confirm_step2_wait, cooldownSec)
            } else {
                stringResource(R.string.runner_confirm_step2_button)
            }
            AlertDialog(
                onDismissRequest = onDismiss,
                containerColor = palette.surfaceRaised,
                title = {
                    Text(
                        text = stringResource(R.string.runner_confirm_step2_title),
                        color = palette.danger,
                    )
                },
                text = {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = stringResource(
                                R.string.runner_confirm_step2_body,
                                step.actionLabel,
                                step.targetId,
                            ),
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.textPrimary,
                        )
                        Text(
                            text = stringResource(R.string.runner_confirm_params_line, step.parameterSummary),
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textMuted,
                        )
                    }
                },
                dismissButton = {
                    PqActionButton(
                        label = stringResource(R.string.action_cancel),
                        onClick = onDismiss,
                    )
                },
                confirmButton = {
                    PqActionButton(
                        label = confirmLabel,
                        rank = ButtonRank.DESTRUCTIVE,
                        enabled = isOnline && remainingMs == 0L,
                        onClick = onConfirmStepTwo,
                    )
                },
            )
        }
    }
}

@Composable
fun ActiveRunMonitorPane(
    activeRun: ActiveRunnerExecution?,
    onOpenLiveSession: ((sessionId: String, projectKey: String?) -> Unit)?,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Surface(
        modifier = modifier,
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        if (activeRun == null) {
            Column(
                modifier = Modifier.padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = stringResource(R.string.runner_monitor_heading),
                    style = MaterialTheme.typography.titleSmall,
                    color = palette.textPrimary,
                )
                Text(
                    text = stringResource(R.string.runner_monitor_empty),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }
            return@Surface
        }

        val statusColor = when (activeRun.status) {
            RunnerExecutionStatus.SUCCEEDED -> palette.success
            RunnerExecutionStatus.FAILED,
            RunnerExecutionStatus.REFUSED,
            -> palette.danger
            RunnerExecutionStatus.AWAITING_PC_CONFIRM,
            RunnerExecutionStatus.CONSOLE_OPENED,
            -> palette.warning
            RunnerExecutionStatus.RUNNING,
            RunnerExecutionStatus.QUEUED,
            -> palette.accent
        }

        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = activeRun.itemTitle,
                        style = MaterialTheme.typography.titleSmall,
                        color = palette.textPrimary,
                    )
                    val exitSuffix = activeRun.exitCode?.let { stringResource(R.string.runner_exit_code_suffix, it) }.orEmpty()
                    Text(
                        text = "${activeRun.itemId} | ${activeRun.projectKey.ifBlank { stringResource(R.string.runner_portfolio_fallback) }}$exitSuffix",
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textMuted,
                    )
                }
                RunnerPill(
                    text = stringResource(activeRun.status.labelRes),
                    color = statusColor,
                    borderColor = statusColor,
                )
            }

            if (activeRun.statusMessage.isNotBlank()) {
                Text(
                    text = activeRun.statusMessage,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textPrimary,
                )
            }

            if (!activeRun.sessionId.isNullOrBlank() && onOpenLiveSession != null) {
                PqActionButton(
                    label = stringResource(R.string.runner_action_open_session),
                    behavior = ButtonBehavior.CHILD_NAVIGATION,
                    icon = Icons.Outlined.Terminal,
                    onClick = { onOpenLiveSession(activeRun.sessionId, activeRun.projectKey.takeIf(String::isNotBlank)) },
                )
            }

            if (activeRun.droppedLineCount > 0L) {
                Text(
                    text = stringResource(R.string.runner_output_truncated, activeRun.droppedLineCount),
                    style = MaterialTheme.typography.labelSmall,
                    color = palette.textMuted,
                )
            }

            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 96.dp, max = 260.dp)
                    .background(palette.surfaceSunken, RoundedCornerShape(metrics.cornerRadius))
                    .padding(10.dp)
                    .verticalScroll(rememberScrollState())
                    .horizontalScroll(rememberScrollState()),
            ) {
                val hasVisibleOutput = activeRun.outputLines.any { it.text.isNotBlank() }
                val outputText = if (!hasVisibleOutput) {
                    stringResource(
                        if (activeRun.status.isTerminal) {
                            R.string.runner_output_empty
                        } else {
                            R.string.runner_output_waiting
                        },
                    )
                } else {
                    activeRun.outputLines.joinToString("\n") { it.text }
                }
                Text(
                    text = outputText,
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    color = if (!hasVisibleOutput) palette.textMuted else palette.textPrimary,
                )
            }
        }
    }
}

@Composable
private fun RunnerNoticeBanner(
    text: String,
    toneColor: Color,
    icon: ImageVector,
    onDismiss: (() -> Unit)?,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, toneColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = toneColor,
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
                        imageVector = Icons.Outlined.Close,
                        contentDescription = stringResource(R.string.action_close),
                        tint = palette.textMuted,
                    )
                }
            }
        }
    }
}

@Composable
private fun RunnerPill(
    text: String,
    color: Color,
    borderColor: Color,
    icon: ImageVector? = null,
) {
    val metrics = LocalPqMetrics.current
    Surface(
        color = Color.Transparent,
        border = BorderStroke(metrics.borderWidth, borderColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (icon != null) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = color,
                    modifier = Modifier.size(14.dp),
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
