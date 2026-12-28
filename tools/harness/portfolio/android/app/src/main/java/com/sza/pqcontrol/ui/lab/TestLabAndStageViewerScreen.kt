package com.sza.pqcontrol.ui.lab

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
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Bedtime
import androidx.compose.material.icons.outlined.Clear
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.Computer
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.PhoneAndroid
import androidx.compose.material.icons.outlined.PhotoCamera
import androidx.compose.material.icons.outlined.PowerSettingsNew
import androidx.compose.material.icons.outlined.Public
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Shield
import androidx.compose.material.icons.outlined.SmartToy
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.lab.AdaptiveLabLayoutResolver
import com.sza.pqcontrol.domain.lab.LabAccessGate
import com.sza.pqcontrol.domain.lab.LabFeedbackTone
import com.sza.pqcontrol.domain.lab.LabOpFeedback
import com.sza.pqcontrol.domain.lab.LabPaneMode
import com.sza.pqcontrol.domain.lab.LabPowerState
import com.sza.pqcontrol.domain.lab.LabResourceUsage
import com.sza.pqcontrol.domain.lab.LabTargetFilter
import com.sza.pqcontrol.domain.lab.LabTargetItem
import com.sza.pqcontrol.domain.lab.LabTargetKind
import com.sza.pqcontrol.domain.lab.TestLabPanelState
import com.sza.pqcontrol.domain.lab.TestLabProjector
import com.sza.pqcontrol.domain.sessions.HighRiskGrantStatus
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import kotlinx.coroutines.delay

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun TestLabAndStageViewerScreen(
    panelState: TestLabPanelState,
    accessGate: LabAccessGate,
    isOnline: Boolean,
    widthBucket: WindowWidthBucket,
    onClose: () -> Unit,
    onRefresh: () -> Unit,
    onSelectFilter: (LabTargetFilter) -> Unit,
    onSearchChange: (String) -> Unit,
    onSelectTarget: (String) -> Unit,
    onToggleOwnerHold: (LabTargetItem) -> Unit,
    onWakeStage: (LabTargetItem) -> Unit,
    onSleepStage: (LabTargetItem) -> Unit,
    onCaptureScreenshot: (LabTargetItem) -> Unit,
    onDismissFeedback: () -> Unit,
    modifier: Modifier = Modifier,
) {
    BackHandler(onBack = onClose)

    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    var nowEpochMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) {
        while (true) {
            delay(30_000L)
            nowEpochMs = System.currentTimeMillis()
        }
    }

    val appText = rememberAppText()
    val summary = remember(panelState.snapshot.targets) {
        TestLabProjector.summarize(panelState.snapshot.targets)
    }
    val rows = remember(panelState.snapshot.targets, panelState.filter, panelState.searchQuery, appText) {
        TestLabProjector.project(
            targets = panelState.snapshot.targets,
            filter = panelState.filter,
            searchQuery = panelState.searchQuery,
            appText = appText,
        )
    }
    val paneMode = AdaptiveLabLayoutResolver.resolve(widthBucket)
    val selectedTarget = remember(rows, panelState.selectedTargetId) {
        rows.firstOrNull { it.targetId.equals(panelState.selectedTargetId, ignoreCase = true) }
            ?: rows.firstOrNull()
    }

    val headerRow: @Composable () -> Unit = {
        Column(
            modifier = Modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                IconButton(onClick = onClose) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Outlined.ArrowBack,
                        contentDescription = stringResource(R.string.action_close),
                        tint = palette.textPrimary,
                    )
                }
                PqActionButton(
                    label = if (panelState.isRefreshing) {
                        stringResource(R.string.lab_action_refreshing)
                    } else {
                        stringResource(R.string.lab_action_refresh)
                    },
                    enabled = isOnline && !panelState.isRefreshing,
                    icon = Icons.Outlined.Refresh,
                    onClick = onRefresh,
                )
            }
            Text(
                text = stringResource(R.string.lab_screen_title),
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
                color = palette.textPrimary,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }

    val controlsBlock: @Composable () -> Unit = {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            LabAccessGateBanner(gate = accessGate)

            panelState.feedback?.let { feedback ->
                LabFeedbackBanner(feedback = feedback, onDismiss = onDismissFeedback)
            }

            Surface(
                modifier = Modifier.fillMaxWidth(),
                color = palette.surfaceRaised,
                border = BorderStroke(metrics.borderWidth, palette.border),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Column(
                    modifier = Modifier.padding(10.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        LabSummaryChip(
                            text = stringResource(R.string.lab_summary_awake, summary.awakeStages),
                            borderColor = if (summary.awakeStages > 0) palette.success else palette.border,
                        )
                        LabSummaryChip(
                            text = stringResource(R.string.lab_summary_sleeping, summary.sleepingStages),
                            borderColor = palette.border,
                        )
                        LabSummaryChip(
                            text = stringResource(R.string.lab_summary_leased, summary.leasedCount),
                            borderColor = if (summary.leasedCount > 0) palette.info else palette.border,
                        )
                        LabSummaryChip(
                            text = stringResource(R.string.lab_summary_held, summary.ownerHeldCount),
                            borderColor = if (summary.ownerHeldCount > 0) palette.warning else palette.border,
                        )
                    }
                    if (panelState.snapshot.resourceUsage.isNotEmpty()) {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            panelState.snapshot.resourceUsage.forEach { pool ->
                                LabResourceUsageChip(usage = pool)
                            }
                        }
                    }
                }
            }

            OutlinedTextField(
                value = panelState.searchQuery,
                onValueChange = onSearchChange,
                placeholder = { Text(stringResource(R.string.lab_search_hint)) },
                leadingIcon = {
                    Icon(
                        imageVector = Icons.Outlined.Search,
                        contentDescription = null,
                        tint = palette.textMuted,
                    )
                },
                trailingIcon = {
                    if (panelState.searchQuery.isNotEmpty()) {
                        IconButton(onClick = { onSearchChange("") }) {
                            Icon(
                                imageVector = Icons.Outlined.Clear,
                                contentDescription = stringResource(R.string.action_close),
                                tint = palette.textMuted,
                            )
                        }
                    }
                },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            ) {
                LabTargetFilter.entries.forEach { filter ->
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

    Column(
        modifier = modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (paneMode == LabPaneMode.TWO_PANE) {
            headerRow()
            controlsBlock()
        }

        Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
            if (paneMode == LabPaneMode.TWO_PANE) {
                if (rows.isEmpty()) {
                    Surface(
                        modifier = Modifier.fillMaxWidth(),
                        color = palette.surfaceRaised,
                        border = BorderStroke(metrics.borderWidth, palette.border),
                        shape = RoundedCornerShape(metrics.cornerRadius),
                    ) {
                        Column(
                            modifier = Modifier.padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text(
                                text = if (panelState.snapshot.targets.isEmpty()) {
                                    stringResource(R.string.lab_empty_targets)
                                } else {
                                    stringResource(R.string.lab_empty_filtered)
                                },
                                style = MaterialTheme.typography.bodyMedium,
                                color = palette.textMuted,
                            )
                            Text(
                                text = stringResource(R.string.lab_safety_footer_note),
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textMuted,
                            )
                        }
                    }
                } else {
                    Row(
                        modifier = Modifier.fillMaxSize(),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        LazyColumn(
                            modifier = Modifier.weight(0.48f).fillMaxHeight(),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            items(rows, key = { it.targetId }) { target ->
                                val isSelected = selectedTarget?.targetId.equals(target.targetId, ignoreCase = true)
                                LabTargetCard(
                                    target = target,
                                    isOnline = isOnline,
                                    isBusy = target.targetId in panelState.busyTargetIds,
                                    isSelected = isSelected,
                                    highRiskGrantStatus = panelState.highRiskGrantStatus,
                                    everydayGrantStatus = panelState.everydayGrantStatus,
                                    nowEpochMs = nowEpochMs,
                                    compact = true,
                                    onSelect = { onSelectTarget(target.targetId) },
                                    onToggleOwnerHold = { onToggleOwnerHold(target) },
                                    onWakeStage = { onWakeStage(target) },
                                    onSleepStage = { onSleepStage(target) },
                                    onCaptureScreenshot = { onCaptureScreenshot(target) },
                                )
                            }
                        }

                        Box(modifier = Modifier.weight(0.52f).fillMaxHeight()) {
                            if (selectedTarget != null) {
                                Column(
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .verticalScroll(rememberScrollState()),
                                    verticalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    LabTargetCard(
                                        target = selectedTarget,
                                        isOnline = isOnline,
                                        isBusy = selectedTarget.targetId in panelState.busyTargetIds,
                                        isSelected = true,
                                        highRiskGrantStatus = panelState.highRiskGrantStatus,
                                        everydayGrantStatus = panelState.everydayGrantStatus,
                                        nowEpochMs = nowEpochMs,
                                        compact = false,
                                        onSelect = {},
                                        onToggleOwnerHold = { onToggleOwnerHold(selectedTarget) },
                                        onWakeStage = { onWakeStage(selectedTarget) },
                                        onSleepStage = { onSleepStage(selectedTarget) },
                                        onCaptureScreenshot = { onCaptureScreenshot(selectedTarget) },
                                    )
                                    Text(
                                        text = stringResource(R.string.lab_safety_footer_note),
                                        style = MaterialTheme.typography.bodySmall,
                                        color = palette.textMuted,
                                    )
                                }
                            } else {
                                Text(
                                    text = stringResource(R.string.lab_two_pane_hint),
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = palette.textMuted,
                                )
                            }
                        }
                    }
                }
            } else {
                // On a phone the header, summary, search and filters scroll with the list so cards fit cleanly.
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    item(key = "controls") {
                        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            headerRow()
                            controlsBlock()
                        }
                    }
                    if (rows.isEmpty()) {
                        item(key = "empty") {
                            Surface(
                                modifier = Modifier.fillMaxWidth(),
                                color = palette.surfaceRaised,
                                border = BorderStroke(metrics.borderWidth, palette.border),
                                shape = RoundedCornerShape(metrics.cornerRadius),
                            ) {
                                Column(
                                    modifier = Modifier.padding(16.dp),
                                    verticalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    Text(
                                        text = if (panelState.snapshot.targets.isEmpty()) {
                                            stringResource(R.string.lab_empty_targets)
                                        } else {
                                            stringResource(R.string.lab_empty_filtered)
                                        },
                                        style = MaterialTheme.typography.bodyMedium,
                                        color = palette.textMuted,
                                    )
                                    Text(
                                        text = stringResource(R.string.lab_safety_footer_note),
                                        style = MaterialTheme.typography.bodySmall,
                                        color = palette.textMuted,
                                    )
                                }
                            }
                        }
                    } else {
                        items(rows, key = { it.targetId }) { target ->
                            LabTargetCard(
                                target = target,
                                isOnline = isOnline,
                                isBusy = target.targetId in panelState.busyTargetIds,
                                isSelected = target.targetId.equals(panelState.selectedTargetId, ignoreCase = true),
                                highRiskGrantStatus = panelState.highRiskGrantStatus,
                                everydayGrantStatus = panelState.everydayGrantStatus,
                                nowEpochMs = nowEpochMs,
                                compact = false,
                                onSelect = { onSelectTarget(target.targetId) },
                                onToggleOwnerHold = { onToggleOwnerHold(target) },
                                onWakeStage = { onWakeStage(target) },
                                onSleepStage = { onSleepStage(target) },
                                onCaptureScreenshot = { onCaptureScreenshot(target) },
                            )
                        }
                        item(key = "footer") {
                            Text(
                                text = stringResource(R.string.lab_safety_footer_note),
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textMuted,
                                modifier = Modifier.padding(top = 4.dp, bottom = 8.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun LabAccessGateBanner(
    gate: LabAccessGate,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    when (gate) {
        LabAccessGate.Ready -> Unit

        is LabAccessGate.Offline -> {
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
                        contentDescription = stringResource(R.string.lab_offline_guidance_title),
                        tint = palette.warning,
                        modifier = Modifier.size(20.dp),
                    )
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(
                            text = stringResource(R.string.lab_offline_guidance_title),
                            style = MaterialTheme.typography.labelLarge,
                            color = palette.warning,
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

        is LabAccessGate.MissingHighRiskGrant -> {
            GrantGuidanceCard(
                title = stringResource(R.string.lab_high_risk_grant_title),
                guidance = gate.refusal.userGuidance,
                steps = gate.refusal.guidanceSteps,
                modifier = modifier,
            )
        }

        is LabAccessGate.MissingEverydayGrant -> {
            GrantGuidanceCard(
                title = stringResource(R.string.lab_everyday_grant_title),
                guidance = gate.refusal.userGuidance,
                steps = gate.refusal.guidanceSteps,
                modifier = modifier,
            )
        }

        is LabAccessGate.AuthRejected -> {
            Surface(
                modifier = modifier.fillMaxWidth(),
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
private fun GrantGuidanceCard(
    title: String,
    guidance: String,
    steps: List<String>,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        modifier = modifier
            .fillMaxWidth()
            .semantics { contentDescription = guidance },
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
                contentDescription = title,
                tint = palette.warning,
                modifier = Modifier.size(20.dp),
            )
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(
                    text = title,
                    style = MaterialTheme.typography.labelLarge,
                    color = palette.warning,
                )
                Text(
                    text = stringResource(R.string.lab_grant_no_self_widen),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textPrimary,
                )
                steps.forEach { step ->
                    Text(
                        text = step,
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textMuted,
                    )
                }
            }
        }
    }
}

@Composable
private fun LabFeedbackBanner(
    feedback: LabOpFeedback,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val borderColor = when (feedback.tone) {
        LabFeedbackTone.SUCCESS -> palette.success
        LabFeedbackTone.WARNING -> palette.warning
        LabFeedbackTone.ERROR -> palette.danger
        LabFeedbackTone.INFO -> palette.info
    }
    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, borderColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = feedback.message,
                style = MaterialTheme.typography.bodySmall,
                color = palette.textPrimary,
                modifier = Modifier.weight(1f),
            )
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

@Composable
private fun LabSummaryChip(
    text: String,
    borderColor: Color,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, borderColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.labelSmall,
            color = palette.textPrimary,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
        )
    }
}

@Composable
private fun LabResourceUsageChip(usage: LabResourceUsage) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val borderColor = when {
        usage.staleCount > 0 || usage.isAtCapacity -> palette.warning
        usage.used > 0 -> palette.info
        else -> palette.border
    }
    val label = if (usage.staleCount > 0) {
        stringResource(R.string.lab_pool_stale, usage.badgeText, usage.staleCount)
    } else {
        usage.badgeText
    }
    Surface(
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, borderColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = palette.textPrimary,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LabTargetCard(
    target: LabTargetItem,
    isOnline: Boolean,
    isBusy: Boolean,
    isSelected: Boolean,
    highRiskGrantStatus: HighRiskGrantStatus,
    everydayGrantStatus: HighRiskGrantStatus,
    nowEpochMs: Long,
    compact: Boolean,
    onSelect: () -> Unit,
    onToggleOwnerHold: () -> Unit,
    onWakeStage: () -> Unit,
    onSleepStage: () -> Unit,
    onCaptureScreenshot: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val borderColor = when {
        isSelected -> palette.accent
        target.isOwnerHeld -> palette.warning
        target.state.isOfflineOrUnreachable -> palette.danger
        else -> palette.border
    }

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onSelect),
        color = if (isSelected) palette.surfaceSelected else palette.surfaceRaised,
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
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.weight(1f),
                ) {
                    Icon(
                        imageVector = targetKindIcon(target.kind),
                        contentDescription = stringResource(target.kind.labelRes),
                        tint = palette.textMuted,
                        modifier = Modifier.size(20.dp),
                    )
                    Column {
                        Text(
                            text = target.displayName,
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                            color = palette.textPrimary,
                        )
                        Text(
                            text = stringResource(target.kind.labelRes),
                            style = MaterialTheme.typography.labelSmall,
                            color = palette.textMuted,
                        )
                    }
                }
                LabStateBadge(target = target)
            }

            Text(
                text = target.effectivePlainLanguageState(rememberAppText()),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textMuted,
            )

            val lease = target.lease
            if (lease != null && lease.hasActiveHolder) {
                val duration = lease.formatHeldDuration(nowEpochMs, rememberAppText())
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    color = palette.surfaceSunken,
                    border = BorderStroke(
                        metrics.borderWidth,
                        if (lease.isStale) palette.warning else palette.border,
                    ),
                    shape = RoundedCornerShape(metrics.cornerRadius),
                ) {
                    Column(
                        modifier = Modifier.padding(8.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        val ownerHoldLabel = stringResource(R.string.lab_lease_owner_hold)
                        val holderParts = buildList {
                            if (lease.isOwnerHold) add(ownerHoldLabel)
                            if (lease.owner.isNotBlank()) add(lease.owner)
                            if (lease.projectKey.isNotBlank()) add(lease.projectKey)
                            if (lease.ticketId.isNotBlank()) add(lease.ticketId)
                        }
                        if (holderParts.isNotEmpty()) {
                            Text(
                                text = stringResource(
                                    R.string.lab_lease_holder_prefix,
                                    holderParts.joinToString(" | "),
                                ),
                                style = MaterialTheme.typography.labelSmall,
                                fontWeight = FontWeight.SemiBold,
                                color = palette.textPrimary,
                            )
                        }
                        if (lease.reason.isNotBlank()) {
                            Text(
                                text = lease.reason,
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textMuted,
                            )
                        }
                        if (duration.isNotBlank() || lease.isStale) {
                            val heldLabel = stringResource(R.string.lab_lease_held_for, duration)
                            val staleLabel = stringResource(R.string.lab_lease_stale)
                            val durText = buildList {
                                if (duration.isNotBlank()) add(heldLabel)
                                if (lease.isStale) add(staleLabel)
                            }.joinToString(" - ")
                            Text(
                                text = durText,
                                style = MaterialTheme.typography.labelSmall,
                                color = if (lease.isStale) palette.warning else palette.textMuted,
                            )
                        }
                    }
                }
            }

            if (!compact) {
                val osLabel = stringResource(R.string.lab_meta_os, target.osVersion)
                val metaParts = buildList {
                    if (target.resolution.isNotBlank()) add(target.resolution)
                    if (target.displayScale.isNotBlank()) add(target.displayScale)
                    if (target.freeDiskText.isNotBlank()) add(target.freeDiskText)
                    if (target.deviceModel.isNotBlank()) add(target.deviceModel)
                    if (target.osVersion.isNotBlank()) add(osLabel)
                    target.batteryPercent?.let { add("$it%") }
                }
                if (metaParts.isNotEmpty()) {
                    Text(
                        text = metaParts.joinToString(" | "),
                        style = MaterialTheme.typography.labelSmall,
                        color = palette.textMuted,
                    )
                }

                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    PqActionButton(
                        label = if (target.isOwnerHeld) {
                            stringResource(R.string.lab_action_release_hold)
                        } else {
                            stringResource(R.string.lab_action_owner_hold)
                        },
                        behavior = ButtonBehavior.TOGGLE,
                        isSelected = target.isOwnerHeld,
                        enabled = isOnline && !isBusy && everydayGrantStatus != HighRiskGrantStatus.MISSING_GRANT,
                        icon = Icons.Outlined.Shield,
                        onClick = onToggleOwnerHold,
                    )

                    if (target.supportsWakeSleep) {
                        PqActionButton(
                            label = stringResource(R.string.lab_action_wake),
                            rank = if (target.state.isSleeping) ButtonRank.PRIMARY else ButtonRank.ORDINARY,
                            enabled = isOnline && !isBusy && target.canWake && highRiskGrantStatus != HighRiskGrantStatus.MISSING_GRANT,
                            icon = Icons.Outlined.PowerSettingsNew,
                            onClick = onWakeStage,
                        )
                        PqActionButton(
                            label = stringResource(R.string.lab_action_sleep),
                            enabled = isOnline && !isBusy && target.canSleep && highRiskGrantStatus != HighRiskGrantStatus.MISSING_GRANT,
                            icon = Icons.Outlined.Bedtime,
                            onClick = onSleepStage,
                        )
                    }

                    if (target.supportsScreenshot) {
                        PqActionButton(
                            label = stringResource(R.string.lab_action_screenshot),
                            rank = ButtonRank.ORDINARY,
                            enabled = !isBusy,
                            icon = Icons.Outlined.PhotoCamera,
                            onClick = onCaptureScreenshot,
                        )
                    }
                }
                if (target.isPersonalDevice) {
                    Text(
                        text = stringResource(R.string.lab_personal_device_note),
                        style = MaterialTheme.typography.labelSmall,
                        color = palette.textMuted,
                    )
                }
            } else {
                Spacer(modifier = Modifier.size(0.dp))
            }
        }
    }
}

@Composable
private fun LabStateBadge(target: LabTargetItem) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val (bg, fg) = when {
        target.isOwnerHeld -> palette.warning to palette.warningInk
        target.state == LabPowerState.ONLINE || target.state == LabPowerState.RUNNING -> palette.success to palette.successInk
        target.state == LabPowerState.SLEEPING -> palette.surfaceSunken to palette.textMuted
        target.state.isOfflineOrUnreachable -> palette.danger to palette.dangerInk
        else -> palette.surfaceSunken to palette.textPrimary
    }
    val label = target.effectiveStateLabel(rememberAppText())
    val desc = stringResource(R.string.lab_state_description, target.displayName, label)
    Surface(
        color = bg,
        border = BorderStroke(metrics.borderWidth, palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
        modifier = Modifier.semantics { contentDescription = desc },
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            color = fg,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
        )
    }
}

private fun targetKindIcon(kind: LabTargetKind): ImageVector = when (kind) {
    LabTargetKind.WINDOWS_STAGE -> Icons.Outlined.Computer
    LabTargetKind.ANDROID_DEVICE -> Icons.Outlined.PhoneAndroid
    LabTargetKind.EMULATOR -> Icons.Outlined.SmartToy
    LabTargetKind.BROWSER_PROFILE -> Icons.Outlined.Public
}
