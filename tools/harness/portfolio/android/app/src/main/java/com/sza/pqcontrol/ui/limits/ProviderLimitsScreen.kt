package com.sza.pqcontrol.ui.limits

import com.sza.pqcontrol.ui.text.rememberAppText
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.PauseCircle
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Schedule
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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.limits.ProviderLimitActionFeedback
import com.sza.pqcontrol.domain.limits.ProviderLimitCardState
import com.sza.pqcontrol.domain.limits.ProviderLimitsProjector
import com.sza.pqcontrol.domain.model.ProviderLimitHold
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
import com.sza.pqcontrol.domain.workers.WorkerSteeringFeedbackTone
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import kotlinx.coroutines.delay

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ProviderLimitsScreen(
    limits: List<ProviderLimitHold>,
    isOnline: Boolean,
    busyPoolKey: String?,
    feedback: ProviderLimitActionFeedback?,
    onClearLimit: (ProviderLimitHold) -> Unit,
    onDismissFeedback: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val hasCountdown = limits.any { it.resetAtEpochMs != null }
    var nowEpochMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    var pendingClearLimit by remember { mutableStateOf<ProviderLimitHold?>(null) }

    LaunchedEffect(hasCountdown) {
        if (hasCountdown) {
            while (true) {
                nowEpochMs = System.currentTimeMillis()
                delay(1_000L)
            }
        }
    }

    val appText = rememberAppText()
    val (summary, cards) = remember(limits, nowEpochMs, isOnline, busyPoolKey, appText) {
        ProviderLimitsProjector.project(
            limits = limits,
            nowEpochMs = nowEpochMs,
            isOnline = isOnline,
            appText = appText,
            busyPoolKey = busyPoolKey,
        )
    }

    Column(
        modifier = modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (!isOnline) {
            LimitsNoticeBanner(
                text = stringResource(R.string.limits_offline_readonly_notice),
                icon = Icons.Outlined.CloudOff,
                toneColor = palette.warning,
                onDismiss = null,
            )
        }

        if (feedback != null) {
            val tone = when (feedback.tone) {
                WorkerSteeringFeedbackTone.SUCCESS -> palette.success
                WorkerSteeringFeedbackTone.WARNING -> palette.warning
                WorkerSteeringFeedbackTone.ERROR -> palette.danger
                WorkerSteeringFeedbackTone.INFO -> palette.info
            }
            val icon = when (feedback.tone) {
                WorkerSteeringFeedbackTone.ERROR -> Icons.Outlined.ErrorOutline
                WorkerSteeringFeedbackTone.WARNING -> Icons.Outlined.WarningAmber
                else -> Icons.Outlined.CheckCircle
            }
            LimitsNoticeBanner(
                text = feedback.message,
                icon = icon,
                toneColor = tone,
                onDismiss = onDismissFeedback,
            )
        }

        Surface(
            modifier = Modifier.fillMaxWidth(),
            color = palette.surfaceRaised,
            border = BorderStroke(metrics.borderWidth, palette.border),
            shape = RoundedCornerShape(metrics.cornerRadius),
        ) {
            Column(
                modifier = Modifier.padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = stringResource(R.string.limits_screen_title),
                    style = MaterialTheme.typography.titleSmall,
                    color = palette.textPrimary,
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    LimitBadgePill(
                        text = stringResource(R.string.limits_summary_ready, summary.readyCount),
                        color = palette.success,
                        borderColor = palette.success,
                    )
                    LimitBadgePill(
                        text = stringResource(R.string.limits_summary_held, summary.limitHeldCount),
                        color = palette.warning,
                        borderColor = palette.warning,
                    )
                    LimitBadgePill(
                        text = stringResource(R.string.limits_summary_off, summary.offCount),
                        color = palette.textMuted,
                        borderColor = palette.border,
                    )
                }
            }
        }

        if (cards.isEmpty()) {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                color = palette.surfaceRaised,
                border = BorderStroke(metrics.borderWidth, palette.border),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Text(
                    text = stringResource(R.string.empty_limits),
                    style = MaterialTheme.typography.bodyMedium,
                    color = palette.textMuted,
                    modifier = Modifier.padding(14.dp),
                )
            }
        } else {
            LazyColumn(
                modifier = Modifier.weight(1f).fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                items(cards, key = { it.poolKey }) { card ->
                    ProviderLimitPoolCard(
                        card = card,
                        isBusy = busyPoolKey == card.poolKey,
                        onRequestClearLimit = { pendingClearLimit = card.source },
                    )
                }
            }
        }
    }

    val confirmTarget = pendingClearLimit
    if (confirmTarget != null) {
        ClearLimitConfirmationDialog(
            limit = confirmTarget,
            isOnline = isOnline,
            onConfirm = {
                pendingClearLimit = null
                onClearLimit(confirmTarget)
            },
            onDismiss = { pendingClearLimit = null },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ProviderLimitPoolCard(
    card: ProviderLimitCardState,
    isBusy: Boolean,
    onRequestClearLimit: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    val toneColor = when (card.status) {
        ProviderPoolStatus.READY -> palette.success
        ProviderPoolStatus.LIMIT_HELD -> palette.warning
        ProviderPoolStatus.OFF -> palette.textMuted
    }
    val statusIcon = when (card.status) {
        ProviderPoolStatus.READY -> Icons.Outlined.CheckCircle
        ProviderPoolStatus.LIMIT_HELD -> Icons.Outlined.WarningAmber
        ProviderPoolStatus.OFF -> Icons.Outlined.PauseCircle
    }

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, if (card.status == ProviderPoolStatus.LIMIT_HELD) palette.warning else palette.border),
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
                    text = "${card.provider} / ${card.pool}",
                    style = MaterialTheme.typography.titleSmall,
                    color = palette.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                LimitBadgePill(
                    text = card.statusLabel,
                    color = toneColor,
                    borderColor = toneColor,
                    icon = statusIcon,
                )
            }

            if (!card.reason.isNullOrBlank()) {
                Text(
                    text = card.reason,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }

            // "-" means no reset time is known; a clock pill with a dash says nothing.
            if (card.countdownText != "-") {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    LimitBadgePill(
                        text = card.countdownText,
                        color = if (card.status == ProviderPoolStatus.LIMIT_HELD) palette.warning else palette.textMuted,
                        borderColor = if (card.status == ProviderPoolStatus.LIMIT_HELD) palette.warning else palette.border,
                        icon = Icons.Outlined.Schedule,
                    )
                }
            }

            if (card.status == ProviderPoolStatus.LIMIT_HELD) {
                Spacer(modifier = Modifier.height(2.dp))
                PqActionButton(
                    label = if (isBusy) {
                        stringResource(R.string.limits_clearing_label)
                    } else {
                        stringResource(R.string.limits_action_clear_limit)
                    },
                    rank = ButtonRank.PRIMARY,
                    icon = Icons.Outlined.Refresh,
                    enabled = card.canClearLimit,
                    onClick = onRequestClearLimit,
                )
            }
        }
    }
}

@Composable
private fun ClearLimitConfirmationDialog(
    limit: ProviderLimitHold,
    isOnline: Boolean,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = palette.surfaceRaised,
        title = {
            Text(
                text = stringResource(R.string.clear_limit_dialog_title),
                color = palette.textPrimary,
            )
        },
        text = {
            Text(
                text = stringResource(R.string.clear_limit_dialog_body, limit.provider, limit.pool),
                style = MaterialTheme.typography.bodyMedium,
                color = palette.textPrimary,
            )
        },
        dismissButton = {
            PqActionButton(
                label = stringResource(R.string.action_cancel),
                onClick = onDismiss,
            )
        },
        confirmButton = {
            PqActionButton(
                label = stringResource(R.string.limits_action_clear_limit),
                rank = ButtonRank.PRIMARY,
                enabled = isOnline,
                onClick = onConfirm,
            )
        },
    )
}

@Composable
private fun LimitsNoticeBanner(
    text: String,
    icon: ImageVector,
    toneColor: Color,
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
private fun LimitBadgePill(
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
