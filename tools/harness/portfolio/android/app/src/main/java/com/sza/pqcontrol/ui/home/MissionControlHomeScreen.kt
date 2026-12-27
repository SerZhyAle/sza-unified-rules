@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package com.sza.pqcontrol.ui.home

import com.sza.pqcontrol.ui.text.rememberAppText
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AddComment
import androidx.compose.material.icons.outlined.Assessment
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.HelpOutline
import androidx.compose.material.icons.outlined.Inbox
import androidx.compose.material.icons.outlined.Memory
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.PauseCircle
import androidx.compose.material.icons.outlined.PlayCircle
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.outlined.Speed
import androidx.compose.material.icons.outlined.StopCircle
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.CaptureDeliveryStatusLabels
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.NightlyHealthStatus
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
import com.sza.pqcontrol.reader.MobileReportKind
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.shell.PqControlUiState
import com.sza.pqcontrol.ui.shell.PqDestination
import com.sza.pqcontrol.ui.shell.PqExtensionSeams
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import kotlinx.coroutines.delay

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun MissionControlHomeScreen(
    state: PqControlUiState,
    seams: PqExtensionSeams,
    onOpenQuickCapture: () -> Unit,
    onOpenPairing: () -> Unit,
    onNavigate: (PqDestination) -> Unit,
    onPausePortfolio: () -> Unit,
    onResumePortfolio: () -> Unit,
    onRequestStopPortfolio: () -> Unit,
    onCancelStopPortfolio: () -> Unit,
    onConfirmStopPortfolio: () -> Unit,
    onRefreshDashboard: () -> Unit,
    onTriageUnavailable: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    var nowEpochMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    val voiceAvailable = seams.voiceCapture?.isAvailable == true

    val appText = rememberAppText()
    val homeState = remember(
        state.snapshot,
        state.connectionState,
        state.queuedItems.size,
        nowEpochMs,
        voiceAvailable,
        state.homeSteeringInFlight,
        state.stopConfirmation,
        state.homeSteeringFeedback,
        state.homeSteeringFeedbackIsError,
        appText,
    ) {
        val feedbackPair = state.homeSteeringFeedback?.takeIf { it.isNotBlank() }?.let {
            it to state.homeSteeringFeedbackIsError
        }
        MissionControlHomeReducer.reduce(
            snapshot = state.snapshot,
            connectionState = state.connectionState,
            queuedCaptureCount = state.queuedItems.size,
            nowEpochMs = nowEpochMs,
            voiceSeamAvailable = voiceAvailable,
            appText = appText,
            steeringInFlight = state.homeSteeringInFlight,
            stopConfirmation = state.stopConfirmation,
            steeringFeedback = feedbackPair,
        )
    }

    LaunchedEffect(homeState.quotaStrip.hasActiveCountdown) {
        if (!homeState.quotaStrip.hasActiveCountdown) return@LaunchedEffect
        while (true) {
            delay(1_000L)
            nowEpochMs = System.currentTimeMillis()
        }
    }

    LazyColumn(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(metrics.groupGap),
    ) {
        if (state.connectionState is ConnectionState.Unpaired) {
            item {
                HomeCard(title = stringResource(R.string.action_pair_bridge)) {
                    Text(
                        text = stringResource(R.string.home_pair_prompt),
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textMuted,
                    )
                    Spacer(modifier = Modifier.height(6.dp))
                    PqActionButton(
                        label = stringResource(R.string.action_pair_bridge),
                        rank = ButtonRank.PRIMARY,
                        onClick = onOpenPairing,
                    )
                }
            }
        } else if (state.connectionState is ConnectionState.AuthRejected) {
            item {
                HomeCard(title = stringResource(R.string.settings_bridge_status)) {
                    Text(
                        text = state.connectionState.reason,
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.danger,
                    )
                    Spacer(modifier = Modifier.height(6.dp))
                    PqActionButton(
                        label = stringResource(R.string.settings_bridge_repair),
                        rank = ButtonRank.PRIMARY,
                        onClick = onOpenPairing,
                    )
                }
            }
        }

        item {
            PortfolioStatusBannerCard(
                banner = homeState.statusBanner,
                isConnected = homeState.isConnected,
                onRefresh = onRefreshDashboard,
            )
        }

        item {
            PortfolioSteeringCard(
                steering = homeState.steering,
                lastCaptureMessage = state.lastCaptureMessage,
                onPause = onPausePortfolio,
                onResume = onResumePortfolio,
                onRequestStop = onRequestStopPortfolio,
                onQuickCapture = {
                    when (val target = HomeQuickCaptureRouter.resolveAction(seams.voiceCapture, state.selectedProjectKey)) {
                        is QuickCaptureTarget.VoiceSeam -> seams.voiceCapture?.openVoiceCapture(target.preselectedProject)
                        is QuickCaptureTarget.TextCaptureFallback -> onOpenQuickCapture()
                    }
                },
                onTextCapture = onOpenQuickCapture,
            )
        }

        item {
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            ) {
                ActiveWorkersChip(
                    summary = homeState.workerChip,
                    onClick = { onNavigate(PqDestination.WORKERS) },
                )
                PendingInboxBadgeChip(
                    summary = homeState.inboxBadge,
                    onClick = {
                        if (seams.triage?.isAvailable == true) {
                            seams.triage.openTriageInbox()
                        } else {
                            onTriageUnavailable()
                        }
                    },
                )
            }
        }

        item {
            ProviderQuotaStripCard(
                strip = homeState.quotaStrip,
                onOpenLimits = { onNavigate(PqDestination.LIMITS) },
            )
        }

        item {
            NightlyHealthDotsCard(
                health = homeState.nightlyHealth,
                onOpenNightlyReport = if (seams.triage?.isAvailable == true) {
                    { seams.triage.openReportReader(MobileReportKind.NIGHTLY) }
                } else {
                    null
                },
            )
        }

        if (seams.triage?.isAvailable == true) {
            item {
                ReportsSummaryCard(
                    onOpenReport = { kind -> seams.triage.openReportReader(kind) },
                )
            }
        }

        if (state.queuedItems.isNotEmpty()) {
            item {
                HomeCard(title = stringResource(R.string.section_offline_queue)) {
                    state.queuedItems.take(5).forEach { item ->
                        val projectTag = item.manifest.project ?: stringResource(R.string.home_queue_project_auto)
                        val summary = item.manifest.text ?: stringResource(R.string.home_queue_voice_attachment)
                        val stateLabel = CaptureDeliveryStatusLabels.labelFor(item.deliveryState, appText)
                        val ticketTag = if (item.assignedTicketIds.isNotEmpty()) {
                            " (${item.assignedTicketIds.joinToString(", ")})"
                        } else {
                            ""
                        }
                        Text(
                            text = "[$stateLabel$ticketTag] [$projectTag] $summary",
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textPrimary,
                        )
                    }
                }
            }
        }
    }

    val confirming = homeState.steering.stopConfirmation
    if (confirming is StopConfirmationState.Confirming) {
        StopConfirmationSheet(
            activeWorkerCount = confirming.activeWorkerCount,
            onDismiss = onCancelStopPortfolio,
            onConfirmStop = onConfirmStopPortfolio,
        )
    }
}

@Composable
private fun PortfolioStatusBannerCard(
    banner: HomeStatusBannerModel,
    isConnected: Boolean,
    onRefresh: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val icon: ImageVector
    val accentColor: Color
    when (banner.kind) {
        HomeBannerKind.ACTIVE -> {
            icon = Icons.Outlined.PlayCircle
            accentColor = palette.success
        }

        HomeBannerKind.PAUSED -> {
            icon = Icons.Outlined.PauseCircle
            accentColor = palette.warning
        }

        HomeBannerKind.STOPPED -> {
            icon = Icons.Outlined.StopCircle
            accentColor = palette.danger
        }

        HomeBannerKind.OFFLINE_CACHED,
        HomeBannerKind.OFFLINE_EMPTY,
        -> {
            icon = Icons.Outlined.CloudOff
            accentColor = palette.warning
        }
    }

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, accentColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            // FlowRow: on a narrow screen the Refresh button moves to its own line instead of being squeezed.
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        imageVector = icon,
                        contentDescription = null,
                        tint = accentColor,
                        modifier = Modifier.size(24.dp),
                    )
                    StatusCuePill(label = banner.cueLabel, accent = accentColor)
                    banner.endpointLabel?.let { label ->
                        Text(
                            text = label,
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textMuted,
                        )
                    }
                }
                if (isConnected) {
                    PqActionButton(
                        label = stringResource(R.string.home_refresh),
                        rank = ButtonRank.SECONDARY,
                        icon = Icons.Outlined.Refresh,
                        onClick = onRefresh,
                    )
                }
            }
            // The pill above already says the state; a title equal to it would repeat the word.
            if (banner.title != banner.cueLabel) {
                Text(
                    text = banner.title,
                    style = MaterialTheme.typography.titleMedium,
                    color = palette.textPrimary,
                )
            }
            if (!banner.detail.isNullOrBlank()) {
                Text(
                    text = banner.detail,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun PortfolioSteeringCard(
    steering: SteeringControlsState,
    lastCaptureMessage: String?,
    onPause: () -> Unit,
    onResume: () -> Unit,
    onRequestStop: () -> Unit,
    onQuickCapture: () -> Unit,
    onTextCapture: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    HomeCard(title = stringResource(R.string.home_steering_title)) {
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
        ) {
            PqActionButton(
                label = stringResource(R.string.home_action_pause),
                enabled = steering.canPause,
                icon = Icons.Outlined.PauseCircle,
                onClick = onPause,
            )
            PqActionButton(
                label = stringResource(R.string.home_action_resume),
                enabled = steering.canResume,
                icon = Icons.Outlined.PlayCircle,
                onClick = onResume,
            )
            PqActionButton(
                label = stringResource(R.string.home_action_stop),
                rank = ButtonRank.DESTRUCTIVE,
                enabled = steering.canStop,
                icon = Icons.Outlined.StopCircle,
                onClick = onRequestStop,
            )
            if (steering.voiceSeamAvailable) {
                PqActionButton(
                    label = stringResource(R.string.action_voice_task),
                    rank = ButtonRank.PRIMARY,
                    behavior = ButtonBehavior.PARAMETERIZED,
                    enabled = steering.quickCaptureEnabled,
                    icon = Icons.Outlined.Mic,
                    onClick = onQuickCapture,
                )
                PqActionButton(
                    label = stringResource(R.string.action_quick_task),
                    behavior = ButtonBehavior.PARAMETERIZED,
                    enabled = steering.quickCaptureEnabled,
                    icon = Icons.Outlined.AddComment,
                    onClick = onTextCapture,
                )
            } else {
                PqActionButton(
                    label = stringResource(R.string.action_quick_task),
                    rank = ButtonRank.PRIMARY,
                    behavior = ButtonBehavior.PARAMETERIZED,
                    enabled = steering.quickCaptureEnabled,
                    icon = Icons.Outlined.AddComment,
                    onClick = onQuickCapture,
                )
            }
        }
        if (!steering.liveControlsDisabledReason.isNullOrBlank()) {
            Text(
                text = steering.liveControlsDisabledReason,
                style = MaterialTheme.typography.bodySmall,
                color = palette.textMuted,
            )
        }
        if (!steering.feedbackMessage.isNullOrBlank()) {
            Text(
                text = steering.feedbackMessage,
                style = MaterialTheme.typography.bodySmall,
                color = if (steering.feedbackIsError) palette.danger else palette.success,
            )
        }
        if (!lastCaptureMessage.isNullOrBlank()) {
            Text(
                text = lastCaptureMessage,
                style = MaterialTheme.typography.bodySmall,
                color = palette.success,
            )
        }
    }
}

@Composable
private fun ActiveWorkersChip(
    summary: WorkerChipSummary,
    onClick: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val accent = if (summary.stalledCount > 0) palette.warning else palette.info
    Surface(
        modifier = Modifier
            .defaultMinSize(minHeight = metrics.minTouchHeight)
            .semantics {
                role = Role.Button
                contentDescription = "${summary.label}${summary.detail?.let { ", $it" }.orEmpty()}"
            }
            .clickable(onClick = onClick),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, accent),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = Icons.Outlined.Memory,
                contentDescription = null,
                tint = accent,
                modifier = Modifier.size(metrics.glyphSize),
            )
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = summary.label,
                    style = MaterialTheme.typography.labelLarge,
                    color = palette.textPrimary,
                )
                if (!summary.detail.isNullOrBlank()) {
                    Text(
                        text = summary.detail,
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.warning,
                    )
                }
            }
        }
    }
}

@Composable
private fun PendingInboxBadgeChip(
    summary: PendingInboxBadgeSummary,
    onClick: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val accent = if (summary.totalPending > 0) palette.accent else palette.border
    val pendingDescription = stringResource(R.string.home_pending_a11y, summary.totalPending)
    Surface(
        modifier = Modifier
            .defaultMinSize(minHeight = metrics.minTouchHeight)
            .semantics {
                role = Role.Button
                contentDescription = pendingDescription
            }
            .clickable(onClick = onClick),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, accent),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = Icons.Outlined.Inbox,
                contentDescription = null,
                tint = if (summary.totalPending > 0) palette.accent else palette.textMuted,
                modifier = Modifier.size(metrics.glyphSize),
            )
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = stringResource(R.string.home_pending_badge, summary.totalPending),
                    style = MaterialTheme.typography.labelLarge,
                    color = palette.textPrimary,
                )
                Text(
                    text = summary.breakdownLine,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }
        }
    }
}

@Composable
private fun ProviderQuotaStripCard(
    strip: ProviderQuotaStripSummary,
    onOpenLimits: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val borderAccent = if (strip.limitHeldCount > 0) palette.warning else palette.border
    val stripDescription = stringResource(R.string.home_quota_a11y, strip.summaryLine)
    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .semantics {
                role = Role.Button
                contentDescription = stripDescription
            }
            .clickable(onClick = onOpenLimits),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, borderAccent),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Speed,
                        contentDescription = null,
                        tint = if (strip.limitHeldCount > 0) palette.warning else palette.info,
                        modifier = Modifier.size(metrics.glyphSize),
                    )
                    Text(
                        text = stringResource(R.string.home_quotas_title),
                        style = MaterialTheme.typography.titleSmall,
                        color = palette.textPrimary,
                    )
                }
                Text(
                    text = stringResource(R.string.home_view_limits),
                    style = MaterialTheme.typography.labelMedium,
                    color = palette.link,
                )
            }
            Text(
                text = strip.summaryLine,
                style = MaterialTheme.typography.bodyMedium,
                color = palette.textPrimary,
            )
            if (strip.pools.isEmpty()) {
                Text(
                    text = stringResource(R.string.empty_limits),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            } else {
                strip.pools.forEach { pool ->
                    val tone = when (pool.status) {
                        ProviderPoolStatus.READY -> palette.success
                        ProviderPoolStatus.LIMIT_HELD -> palette.warning
                        ProviderPoolStatus.OFF -> palette.textMuted
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            StatusCuePill(label = pool.cueLabel, accent = tone)
                            Text(
                                text = "${pool.provider}/${pool.pool}",
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textPrimary,
                            )
                        }
                        val tail = pool.countdownText ?: pool.reason
                        if (!tail.isNullOrBlank()) {
                            Text(
                                text = tail,
                                style = MaterialTheme.typography.bodySmall,
                                color = if (pool.status == ProviderPoolStatus.LIMIT_HELD) palette.warning else palette.textMuted,
                            )
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ReportsSummaryCard(
    onOpenReport: (MobileReportKind) -> Unit,
) {
    val metrics = LocalPqMetrics.current
    HomeCard(title = stringResource(R.string.home_reports_title)) {
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
        ) {
            PqActionButton(
                label = stringResource(R.string.home_action_daily_watch),
                behavior = ButtonBehavior.CHILD_NAVIGATION,
                icon = Icons.Outlined.Assessment,
                onClick = { onOpenReport(MobileReportKind.DAILY_WATCH) },
            )
            PqActionButton(
                label = stringResource(R.string.home_action_nightly_report),
                behavior = ButtonBehavior.CHILD_NAVIGATION,
                icon = Icons.Outlined.ErrorOutline,
                onClick = { onOpenReport(MobileReportKind.NIGHTLY) },
            )
            PqActionButton(
                label = stringResource(R.string.home_action_releases_report),
                behavior = ButtonBehavior.CHILD_NAVIGATION,
                icon = Icons.Outlined.CheckCircle,
                onClick = { onOpenReport(MobileReportKind.RELEASES) },
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun NightlyHealthDotsCard(
    health: NightlyHealthSummary,
    onOpenNightlyReport: (() -> Unit)? = null,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    HomeCard(title = stringResource(R.string.home_nightly_title)) {
        if (onOpenNightlyReport != null) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End,
            ) {
                Text(
                    text = stringResource(R.string.home_nightly_view_report),
                    style = MaterialTheme.typography.labelMedium,
                    color = palette.link,
                    modifier = Modifier
                        .defaultMinSize(minHeight = metrics.minTouchHeight)
                        .clickable(onClick = onOpenNightlyReport)
                        .padding(horizontal = 4.dp, vertical = 12.dp),
                )
            }
        }
        if (health.dots.isEmpty()) {
            Text(
                text = stringResource(R.string.home_nightly_empty),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textMuted,
            )
        } else {
            Text(
                text = stringResource(
                    R.string.home_nightly_summary,
                    health.greenCount,
                    health.redCount,
                    health.staleCount,
                ),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textMuted,
            )
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                health.dots.forEach { dot ->
                    val dotColor: Color
                    val dotIcon: ImageVector
                    when (dot.status) {
                        NightlyHealthStatus.GREEN -> {
                            dotColor = palette.success
                            dotIcon = Icons.Outlined.CheckCircle
                        }

                        NightlyHealthStatus.RED -> {
                            dotColor = palette.danger
                            dotIcon = Icons.Outlined.ErrorOutline
                        }

                        NightlyHealthStatus.STALE -> {
                            dotColor = palette.warning
                            dotIcon = Icons.Outlined.Schedule
                        }

                        NightlyHealthStatus.UNKNOWN -> {
                            dotColor = palette.textMuted
                            dotIcon = Icons.Outlined.HelpOutline
                        }
                    }
                    Surface(
                        color = palette.surfaceSunken,
                        border = BorderStroke(metrics.borderWidth, dotColor),
                        shape = RoundedCornerShape(metrics.cornerRadius),
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(8.dp)
                                    .clip(CircleShape)
                                    .background(dotColor),
                            )
                            Icon(
                                imageVector = dotIcon,
                                contentDescription = dot.cueLabel,
                                tint = dotColor,
                                modifier = Modifier.size(14.dp),
                            )
                            val failSuffix = if (dot.failureCount > 0) " (${dot.failureCount})" else ""
                            Text(
                                text = "${dot.projectKey}: ${dot.cueLabel}$failSuffix",
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textPrimary,
                            )
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun StopConfirmationSheet(
    activeWorkerCount: Int,
    onDismiss: () -> Unit,
    onConfirmStop: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = palette.surfaceRaised,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(
                    imageVector = Icons.Outlined.StopCircle,
                    contentDescription = null,
                    tint = palette.danger,
                    modifier = Modifier.size(24.dp),
                )
                Text(
                    text = stringResource(R.string.home_stop_sheet_title),
                    style = MaterialTheme.typography.titleMedium,
                    color = palette.textPrimary,
                )
            }
            Text(
                text = stringResource(R.string.home_stop_sheet_body, activeWorkerCount),
                style = MaterialTheme.typography.bodyMedium,
                color = palette.textMuted,
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap, Alignment.End),
            ) {
                PqActionButton(
                    label = stringResource(R.string.action_cancel),
                    onClick = onDismiss,
                )
                PqActionButton(
                    label = stringResource(R.string.home_stop_sheet_confirm),
                    rank = ButtonRank.DESTRUCTIVE,
                    icon = Icons.Outlined.StopCircle,
                    onClick = onConfirmStop,
                )
            }
            Spacer(modifier = Modifier.height(12.dp))
        }
    }
}

@Composable
private fun StatusCuePill(
    label: String,
    accent: Color,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, accent),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = accent,
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
        )
    }
}

@Composable
private fun HomeCard(
    title: String,
    content: @Composable () -> Unit,
) {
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
            Text(
                text = title,
                style = MaterialTheme.typography.titleSmall,
                color = palette.textPrimary,
            )
            content()
        }
    }
}
