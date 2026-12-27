package com.sza.pqcontrol.ui.voice

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.CaptureDeliveryState
import com.sza.pqcontrol.domain.model.CaptureDeliveryStatusLabels
import com.sza.pqcontrol.domain.model.OfflineCaptureQueueItem
import com.sza.pqcontrol.domain.voice.VoiceDeliveryConfirmation
import com.sza.pqcontrol.domain.voice.VoiceDeliveryStateMachine
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun VoiceDeliveryConfirmationChip(
    confirmation: VoiceDeliveryConfirmation,
    onTap: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val accent = if (confirmation.isOnlineSuccess) palette.success else palette.warning
    val icon = if (confirmation.isOnlineSuccess) Icons.Outlined.CheckCircle else Icons.Outlined.CloudOff

    Surface(
        modifier = modifier
            .fillMaxWidth()
            .clickable(onClick = onTap),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, accent),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = confirmation.headline,
                    tint = accent,
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = confirmation.headline,
                        style = MaterialTheme.typography.labelLarge,
                        color = palette.textPrimary,
                    )
                    Text(
                        text = confirmation.detail,
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textMuted,
                    )
                }
            }
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            ) {
                PqActionButton(
                    label = confirmation.actionLabel,
                    rank = ButtonRank.PRIMARY,
                    onClick = onTap,
                )
                PqActionButton(
                    label = stringResource(R.string.action_close),
                    onClick = onDismiss,
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun VoiceDeliveryStatusSheet(
    items: List<OfflineCaptureQueueItem>,
    isOnline: Boolean,
    highlightedPacketId: String?,
    onFlushQueue: () -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val hasPending = items.any {
        it.deliveryState == CaptureDeliveryState.QUEUED || it.deliveryState == CaptureDeliveryState.FAILED
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = palette.surfaceRaised,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = stringResource(R.string.voice_delivery_status_sheet_title),
                    style = MaterialTheme.typography.titleMedium,
                    color = palette.textPrimary,
                )
                Text(
                    text = if (isOnline) stringResource(R.string.voice_mode_online) else stringResource(R.string.voice_mode_offline),
                    style = MaterialTheme.typography.labelSmall,
                    color = if (isOnline) palette.success else palette.warning,
                )
            }

            if (items.isEmpty()) {
                Text(
                    text = stringResource(R.string.voice_delivery_status_empty),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            } else {
                items.forEach { item ->
                    val isHighlighted = !highlightedPacketId.isNullOrBlank() && item.packetId == highlightedPacketId
                    val label = stringResource(CaptureDeliveryStatusLabels.labelRes(item.deliveryState))
                    val ticketSuffix = if (item.assignedTicketIds.isNotEmpty()) {
                        " - ${item.assignedTicketIds.joinToString(", ")}"
                    } else {
                        ""
                    }
                    Surface(
                        modifier = Modifier.fillMaxWidth(),
                        color = palette.surfaceWindow,
                        border = BorderStroke(
                            metrics.borderWidth,
                            if (isHighlighted) palette.accent else palette.border,
                        ),
                        shape = RoundedCornerShape(metrics.cornerRadius),
                    ) {
                        Column(
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                            ) {
                                Text(
                                    text = "$label$ticketSuffix",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = when (item.deliveryState) {
                                        CaptureDeliveryState.FILED,
                                        CaptureDeliveryState.RUNNING,
                                        -> palette.success
                                        CaptureDeliveryState.FAILED -> palette.danger
                                        else -> palette.accent
                                    },
                                )
                                Text(
                                    text = item.manifest.project ?: stringResource(R.string.voice_project_auto_label),
                                    style = MaterialTheme.typography.labelSmall,
                                    color = palette.textMuted,
                                )
                            }
                            Text(
                                text = item.manifest.text?.take(120) ?: stringResource(R.string.voice_note_placeholder),
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textPrimary,
                            )
                            val currentIdx = when (item.deliveryState) {
                                CaptureDeliveryState.FAILED,
                                CaptureDeliveryState.SENDING,
                                -> 1
                                else -> VoiceDeliveryStateMachine.ORDERED_DISPLAY_STAGES.indexOf(item.deliveryState)
                            }
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                            ) {
                                VoiceDeliveryStateMachine.ORDERED_DISPLAY_STAGES.forEachIndexed { idx, stage ->
                                    val reached = idx <= currentIdx
                                    Text(
                                        text = if (reached) "[x] ${stringResource(CaptureDeliveryStatusLabels.labelRes(stage))}" else "[ ] ${stringResource(CaptureDeliveryStatusLabels.labelRes(stage))}",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = if (reached) palette.textPrimary else palette.textMuted,
                                    )
                                }
                            }
                        }
                    }
                }
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            ) {
                if (hasPending) {
                    PqActionButton(
                        label = stringResource(R.string.voice_flush_now),
                        rank = ButtonRank.PRIMARY,
                        onClick = onFlushQueue,
                    )
                }
                PqActionButton(
                    label = stringResource(R.string.action_close),
                    onClick = onDismiss,
                )
            }

            Spacer(modifier = Modifier.height(16.dp))
        }
    }
}
