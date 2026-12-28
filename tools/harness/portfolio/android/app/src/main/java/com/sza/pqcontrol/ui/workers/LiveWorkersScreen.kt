package com.sza.pqcontrol.ui.workers

import com.sza.pqcontrol.ui.text.rememberAppText
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ArrowDownward
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.Dangerous
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.PauseCircle
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.outlined.StopCircle
import androidx.compose.material.icons.outlined.Timer
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.workers.ForceKillGuard
import com.sza.pqcontrol.domain.workers.ForceKillStep
import com.sza.pqcontrol.domain.workers.LiveWorkerCardState
import com.sza.pqcontrol.domain.workers.LiveWorkerFeedState
import com.sza.pqcontrol.domain.workers.LiveWorkerFeedStore
import com.sza.pqcontrol.domain.workers.WorkerEmptyReason
import com.sza.pqcontrol.domain.workers.WorkerEmptyReasonResolver
import com.sza.pqcontrol.domain.workers.WorkerHealthSeverity
import com.sza.pqcontrol.domain.workers.WorkerSteeringFeedback
import com.sza.pqcontrol.domain.workers.WorkerSteeringFeedbackTone
import com.sza.pqcontrol.domain.workers.WorkerStepEntry
import com.sza.pqcontrol.domain.workers.WorkerTimestampFormatter
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch

@Composable
fun LiveWorkersScreen(
    snapshot: PortfolioSnapshot?,
    feedState: LiveWorkerFeedState,
    isOnline: Boolean,
    stopAfterPassSlots: Set<String>,
    busySlot: String?,
    feedback: WorkerSteeringFeedback?,
    forceKillStep: ForceKillStep,
    onUserScrolledUp: (slotId: String) -> Unit,
    onReachedBottom: (slotId: String) -> Unit,
    onJumpToLatest: (slotId: String) -> Unit,
    onStopAfterPass: (slotId: String) -> Unit,
    onRequestForceKill: (slotId: String, projectKey: String, ticketId: String) -> Unit,
    onConfirmForceKillStepOne: () -> Unit,
    onConfirmForceKillStepTwo: () -> Unit,
    onDismissForceKillDialog: () -> Unit,
    onDismissFeedback: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val workersCount = snapshot?.workers?.size ?: 0
    var nowEpochMs by remember { mutableLongStateOf(System.currentTimeMillis()) }

    LaunchedEffect(workersCount > 0) {
        if (workersCount > 0) {
            while (true) {
                nowEpochMs = System.currentTimeMillis()
                delay(1_000L)
            }
        }
    }

    val appText = rememberAppText()
    val cards = remember(snapshot, feedState, nowEpochMs, stopAfterPassSlots, appText) {
        LiveWorkerFeedStore.projectCards(
            snapshot = snapshot,
            feedState = feedState,
            nowEpochMs = nowEpochMs,
            appText = appText,
            stopRequestedSlots = stopAfterPassSlots,
        )
    }

    Column(
        modifier = modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (!isOnline) {
            WorkersNoticeBanner(
                text = stringResource(R.string.workers_offline_readonly_notice),
                icon = Icons.Outlined.CloudOff,
                toneColor = LocalPqPalette.current.warning,
                onDismiss = null,
            )
        }

        if (feedback != null) {
            val palette = LocalPqPalette.current
            val tone = when (feedback.tone) {
                WorkerSteeringFeedbackTone.SUCCESS -> palette.success
                WorkerSteeringFeedbackTone.WARNING -> palette.warning
                WorkerSteeringFeedbackTone.ERROR -> palette.danger
                WorkerSteeringFeedbackTone.INFO -> palette.info
            }
            val icon = when (feedback.tone) {
                WorkerSteeringFeedbackTone.ERROR -> Icons.Outlined.ErrorOutline
                WorkerSteeringFeedbackTone.WARNING -> Icons.Outlined.WarningAmber
                else -> Icons.Outlined.Timer
            }
            WorkersNoticeBanner(
                text = feedback.message,
                icon = icon,
                toneColor = tone,
                onDismiss = onDismissFeedback,
            )
        }

        if (cards.isEmpty()) {
            WorkerEmptyStateCard(snapshot = snapshot)
        } else {
            LazyColumn(
                modifier = Modifier.weight(1f).fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                items(cards, key = { it.slotId }) { card ->
                    LiveWorkerCard(
                        card = card,
                        isOnline = isOnline,
                        isBusy = busySlot != null,
                        onUserScrolledUp = { onUserScrolledUp(card.slotId) },
                        onReachedBottom = { onReachedBottom(card.slotId) },
                        onJumpToLatest = { onJumpToLatest(card.slotId) },
                        onStopAfterPass = { onStopAfterPass(card.slotId) },
                        onRequestForceKill = {
                            onRequestForceKill(card.slotId, card.projectKey, card.ticketId)
                        },
                    )
                }
            }
        }
    }

    if (forceKillStep !is ForceKillStep.Idle) {
        ForceKillConfirmationDialog(
            step = forceKillStep,
            isOnline = isOnline,
            onConfirmStepOne = onConfirmForceKillStepOne,
            onConfirmStepTwo = onConfirmForceKillStepTwo,
            onDismiss = onDismissForceKillDialog,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LiveWorkerCard(
    card: LiveWorkerCardState,
    isOnline: Boolean,
    isBusy: Boolean,
    onUserScrolledUp: () -> Unit,
    onReachedBottom: () -> Unit,
    onJumpToLatest: () -> Unit,
    onStopAfterPass: () -> Unit,
    onRequestForceKill: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val scope = rememberCoroutineScope()
    val listState = rememberLazyListState()

    val borderColor = when (card.severity) {
        WorkerHealthSeverity.ERROR_DANGER -> palette.danger
        WorkerHealthSeverity.STALL_WARNING -> palette.warning
        WorkerHealthSeverity.NORMAL -> palette.border
    }
    val statusColor = when (card.severity) {
        WorkerHealthSeverity.ERROR_DANGER -> palette.danger
        WorkerHealthSeverity.STALL_WARNING -> palette.warning
        WorkerHealthSeverity.NORMAL -> palette.success
    }
    val statusIcon = when (card.severity) {
        WorkerHealthSeverity.ERROR_DANGER -> Icons.Outlined.ErrorOutline
        WorkerHealthSeverity.STALL_WARNING -> Icons.Outlined.WarningAmber
        WorkerHealthSeverity.NORMAL -> Icons.Outlined.PlayArrow
    }

    LaunchedEffect(listState) {
        snapshotFlow {
            Triple(
                listState.isScrollInProgress,
                listState.canScrollForward,
                listState.layoutInfo.totalItemsCount,
            )
        }
            .distinctUntilChanged()
            .collect { (scrolling, canScrollForward, totalCount) ->
                if (scrolling && canScrollForward) {
                    onUserScrolledUp()
                } else if (!canScrollForward && totalCount > 0) {
                    onReachedBottom()
                }
            }
    }

    LaunchedEffect(card.steps.size, card.scrollState.isPinnedToBottom) {
        if (card.scrollState.isPinnedToBottom && card.steps.isNotEmpty()) {
            listState.scrollToItem(card.steps.lastIndex)
        }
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
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                FlowRow(
                    modifier = Modifier.weight(1f),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    WorkerPill(
                        text = stringResource(R.string.workers_slot_badge, card.slotId),
                        color = palette.accent,
                        borderColor = palette.accent,
                    )
                    if (card.projectKey.isNotBlank()) {
                        WorkerPill(
                            text = card.projectKey,
                            color = palette.textPrimary,
                            borderColor = palette.border,
                        )
                    }
                    WorkerPill(
                        text = "${card.provider}/${card.model}",
                        color = palette.textMuted,
                        borderColor = palette.border,
                    )
                }
                WorkerPill(
                    text = card.severityBadge,
                    color = statusColor,
                    borderColor = statusColor,
                    icon = statusIcon,
                )
            }

            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = if (card.ticketId.isNotBlank()) {
                        "${card.ticketId} - ${card.ticketTitle}"
                    } else {
                        card.ticketTitle
                    },
                    style = MaterialTheme.typography.titleSmall,
                    color = palette.textPrimary,
                )
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                WorkerPill(
                    text = card.phase,
                    color = palette.info,
                    borderColor = palette.info,
                )
                if (card.startedAtText.isNotBlank()) {
                    WorkerPill(
                        text = stringResource(R.string.workers_started_at_label, card.startedAtText),
                        color = palette.textPrimary,
                        borderColor = palette.border,
                        icon = Icons.Outlined.Schedule,
                    )
                }
                WorkerPill(
                    text = stringResource(R.string.workers_elapsed_label, card.elapsedText),
                    color = palette.textPrimary,
                    borderColor = palette.border,
                    icon = Icons.Outlined.Timer,
                )
                WorkerPill(
                    text = stringResource(R.string.workers_heartbeat_age_label, card.heartbeatAgeText),
                    color = statusColor,
                    borderColor = statusColor,
                )
            }

            if (card.alertReason.isNotBlank() && card.severity != WorkerHealthSeverity.NORMAL) {
                Text(
                    text = card.alertReason,
                    style = MaterialTheme.typography.bodySmall,
                    color = statusColor,
                )
            }

            Surface(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 96.dp, max = 160.dp),
                color = palette.surfaceSunken,
                border = BorderStroke(metrics.borderWidth, palette.border),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                if (card.steps.isEmpty()) {
                    Text(
                        text = stringResource(R.string.workers_waiting_for_steps),
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textMuted,
                        modifier = Modifier.padding(10.dp),
                    )
                } else {
                    LazyColumn(
                        state = listState,
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 8.dp, vertical = 6.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        items(card.steps, key = { it.sequence }) { step ->
                            WorkerStepRow(step = step)
                        }
                    }
                }
            }

            if (!card.scrollState.isPinnedToBottom) {
                val jumpLabel = if (card.scrollState.unreadCount > 0) {
                    stringResource(R.string.workers_jump_to_latest_unread, card.scrollState.unreadCount)
                } else {
                    stringResource(R.string.workers_jump_to_latest)
                }
                PqActionButton(
                    label = jumpLabel,
                    icon = Icons.Outlined.ArrowDownward,
                    onClick = {
                        onJumpToLatest()
                        if (card.steps.isNotEmpty()) {
                            scope.launch {
                                listState.scrollToItem(card.steps.lastIndex)
                            }
                        }
                    },
                )
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            ) {
                PqActionButton(
                    label = if (card.stopAfterPassRequested) {
                        stringResource(R.string.workers_stop_after_pass_requested)
                    } else {
                        stringResource(R.string.workers_action_stop_after_pass)
                    },
                    icon = Icons.Outlined.PauseCircle,
                    enabled = isOnline && !isBusy && !card.stopAfterPassRequested,
                    onClick = onStopAfterPass,
                )
                PqActionButton(
                    label = stringResource(R.string.workers_action_force_kill),
                    rank = ButtonRank.DESTRUCTIVE,
                    icon = Icons.Outlined.Dangerous,
                    enabled = isOnline && !isBusy,
                    onClick = onRequestForceKill,
                )
            }
        }
    }
}

@Composable
private fun WorkerStepRow(step: WorkerStepEntry) {
    val palette = LocalPqPalette.current
    val textColor = if (step.isError) palette.danger else palette.textPrimary
    val badgeColor = if (step.isError) palette.danger else palette.textMuted
    val timestampText = step.timestampText.ifBlank {
        WorkerTimestampFormatter.formatTimestamp(step.timestampEpochMs)
    }
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.Top,
    ) {
        if (timestampText.isNotBlank()) {
            Text(
                text = timestampText,
                style = MaterialTheme.typography.labelSmall,
                color = palette.textMuted,
            )
        }
        Text(
            text = step.badge,
            style = MaterialTheme.typography.labelSmall,
            color = badgeColor,
        )
        Text(
            text = step.text,
            style = MaterialTheme.typography.bodySmall,
            color = textColor,
            modifier = Modifier.weight(1f),
        )
    }
}

@Composable
private fun WorkerEmptyStateCard(snapshot: PortfolioSnapshot?) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val appText = rememberAppText()
    val presentation = remember(snapshot, appText) { WorkerEmptyReasonResolver.resolve(snapshot, appText) }
    val toneColor = when (presentation.reason) {
        WorkerEmptyReason.STOPPED -> palette.danger
        WorkerEmptyReason.PAUSED,
        WorkerEmptyReason.PROVIDER_LIMIT,
        -> palette.warning
        WorkerEmptyReason.IDLE -> palette.textMuted
    }
    val icon = when (presentation.reason) {
        WorkerEmptyReason.STOPPED -> Icons.Outlined.StopCircle
        WorkerEmptyReason.PAUSED -> Icons.Outlined.PauseCircle
        WorkerEmptyReason.PROVIDER_LIMIT -> Icons.Outlined.WarningAmber
        WorkerEmptyReason.IDLE -> Icons.Outlined.Timer
    }

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, toneColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(imageVector = icon, contentDescription = null, tint = toneColor)
                Text(
                    text = presentation.headline,
                    style = MaterialTheme.typography.titleMedium,
                    color = palette.textPrimary,
                )
            }
            Text(
                text = presentation.detail,
                style = MaterialTheme.typography.bodyMedium,
                color = palette.textMuted,
            )
        }
    }
}

@Composable
private fun ForceKillConfirmationDialog(
    step: ForceKillStep,
    isOnline: Boolean,
    onConfirmStepOne: () -> Unit,
    onConfirmStepTwo: () -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    var nowMs by remember(step) { mutableLongStateOf(System.currentTimeMillis()) }

    LaunchedEffect(step) {
        if (step is ForceKillStep.AwaitingSecondConfirm) {
            while (ForceKillGuard.remainingCooldownMs(step.firstAtEpochMs, nowMs) > 0L) {
                delay(100L)
                nowMs = System.currentTimeMillis()
            }
        }
    }

    when (step) {
        ForceKillStep.Idle -> Unit

        is ForceKillStep.AwaitingFirstConfirm -> {
            AlertDialog(
                onDismissRequest = onDismiss,
                containerColor = palette.surfaceRaised,
                title = {
                    Text(
                        text = stringResource(R.string.force_kill_step1_title),
                        color = palette.textPrimary,
                    )
                },
                text = {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = stringResource(
                                R.string.force_kill_step1_body,
                                step.slotId,
                                step.projectKey.ifBlank { stringResource(R.string.worker_project_fallback) },
                                step.ticketId.ifBlank { stringResource(R.string.worker_ticket_fallback) },
                            ),
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.textPrimary,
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
                        label = stringResource(R.string.force_kill_step1_confirm),
                        rank = ButtonRank.DESTRUCTIVE,
                        enabled = isOnline,
                        onClick = onConfirmStepOne,
                    )
                },
            )
        }

        is ForceKillStep.AwaitingSecondConfirm -> {
            val remainingMs = ForceKillGuard.remainingCooldownMs(step.firstAtEpochMs, nowMs)
            val cooldownSec = ((remainingMs + 999L) / 1_000L).toInt()
            val confirmLabel = if (remainingMs > 0L) {
                stringResource(R.string.force_kill_step2_wait, cooldownSec)
            } else {
                stringResource(R.string.force_kill_step2_confirm)
            }
            AlertDialog(
                onDismissRequest = onDismiss,
                containerColor = palette.surfaceRaised,
                title = {
                    Text(
                        text = stringResource(R.string.force_kill_step2_title),
                        color = palette.danger,
                    )
                },
                text = {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = stringResource(
                                R.string.force_kill_step2_body,
                                step.slotId,
                                step.ticketId.ifBlank { stringResource(R.string.worker_ticket_fallback) },
                            ),
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.textPrimary,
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
private fun WorkersNoticeBanner(
    text: String,
    icon: ImageVector,
    toneColor: Color,
    onDismiss: (() -> Unit)?,
) {
    val metrics = LocalPqMetrics.current
    val palette = LocalPqPalette.current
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
private fun WorkerPill(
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
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (icon != null) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = color,
                    modifier = Modifier.size(13.dp),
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
