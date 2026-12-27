package com.sza.pqcontrol.ui.voice

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AudioFile
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.MicOff
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.CaptureDeliveryState
import com.sza.pqcontrol.domain.model.CaptureDeliveryStatusLabels
import com.sza.pqcontrol.domain.model.OfflineCaptureQueueItem
import com.sza.pqcontrol.domain.model.ProjectSummary
import com.sza.pqcontrol.domain.voice.VoiceCaptureSessionState
import com.sza.pqcontrol.domain.voice.VoiceDeliveryStateMachine
import com.sza.pqcontrol.domain.voice.VoiceLanguage
import com.sza.pqcontrol.domain.voice.VoiceRecorderPhase
import com.sza.pqcontrol.domain.voice.VoiceTaskType
import com.sza.pqcontrol.domain.voice.VoiceUndoWindowState
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import kotlinx.coroutines.delay

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun VoiceCaptureSheet(
    state: VoiceCaptureSessionState,
    projects: List<ProjectSummary>,
    recentQueueItems: List<OfflineCaptureQueueItem>,
    isOnline: Boolean,
    onSelectLanguage: (VoiceLanguage) -> Unit,
    onStartRecording: () -> Unit,
    onPauseRecording: () -> Unit,
    onResumeRecording: () -> Unit,
    onFinishRecording: () -> Unit,
    onCancelRecording: () -> Unit,
    onPollMeterTick: () -> Unit,
    onEditableTextChange: (String) -> Unit,
    onSelectProjectOverride: (String?) -> Unit,
    onSelectTaskTypeOverride: (VoiceTaskType?) -> Unit,
    onTogglePin: (Boolean) -> Unit,
    onOpenAppSettings: () -> Unit,
    onOpenTypedCapture: () -> Unit,
    onSubmitTask: () -> Unit,
    onFlushQueue: () -> Unit,
    onDismiss: () -> Unit,
    onTickUndoWindow: () -> Unit = {},
    onUndoPendingSend: () -> Unit = {},
    onEditPendingSend: () -> Unit = {},
    onSendNowFromUndo: () -> Unit = {},
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    LaunchedEffect(state.phase) {
        while (state.phase == VoiceRecorderPhase.RECORDING) {
            onPollMeterTick()
            delay(80L)
        }
        while (state.phase == VoiceRecorderPhase.UNDO_COUNTDOWN) {
            onTickUndoWindow()
            delay(200L)
        }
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
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Mic,
                        contentDescription = null,
                        tint = if (state.phase == VoiceRecorderPhase.RECORDING) palette.danger else palette.accent,
                    )
                    Text(
                        text = stringResource(R.string.voice_sheet_title),
                        style = MaterialTheme.typography.titleMedium,
                        color = palette.textPrimary,
                    )
                }
                Text(
                    text = if (isOnline) stringResource(R.string.voice_mode_online) else stringResource(R.string.voice_mode_offline),
                    style = MaterialTheme.typography.labelSmall,
                    color = if (isOnline) palette.success else palette.warning,
                )
            }

            // Language selector (Auto, Russian, Ukrainian, English).
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            ) {
                VoiceLanguage.entries.forEach { lang ->
                    PqActionButton(
                        label = stringResource(lang.labelRes),
                        behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                        isSelected = state.selectedLanguage == lang,
                        enabled = state.phase == VoiceRecorderPhase.IDLE || state.phase == VoiceRecorderPhase.REVIEW,
                        onClick = { onSelectLanguage(lang) },
                    )
                }
            }

            // Runtime permission denied or microphone missing card (non-blocking).
            val guidance = state.permissionGuidance
            if (guidance != null) {
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    color = palette.surfaceWindow,
                    border = BorderStroke(metrics.borderWidth, palette.warning),
                    shape = RoundedCornerShape(metrics.cornerRadius),
                ) {
                    Column(
                        modifier = Modifier.padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.MicOff,
                                contentDescription = null,
                                tint = palette.warning,
                            )
                            Text(
                                text = guidance.reason,
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textPrimary,
                            )
                        }
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                            verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                        ) {
                            if (guidance.showOpenAppSettings) {
                                PqActionButton(
                                    label = stringResource(R.string.voice_open_app_settings),
                                    rank = ButtonRank.PRIMARY,
                                    onClick = onOpenAppSettings,
                                )
                            }
                            PqActionButton(
                                label = stringResource(R.string.voice_type_task_instead),
                                onClick = {
                                    onDismiss()
                                    onOpenTypedCapture()
                                },
                            )
                        }
                    }
                }
            }

            // Live amplitude meter bar + elapsed timer.
            Surface(
                modifier = Modifier.fillMaxWidth(),
                color = palette.surfaceWindow,
                border = BorderStroke(
                    metrics.borderWidth,
                    if (state.phase == VoiceRecorderPhase.RECORDING) palette.accent else palette.border,
                ),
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
                        Text(
                            text = when (state.phase) {
                                VoiceRecorderPhase.IDLE -> stringResource(R.string.voice_phase_ready)
                                VoiceRecorderPhase.RECORDING -> stringResource(R.string.voice_phase_recording)
                                VoiceRecorderPhase.PAUSED -> stringResource(R.string.voice_phase_paused)
                                VoiceRecorderPhase.FINALIZING -> stringResource(R.string.voice_phase_finalizing)
                                VoiceRecorderPhase.UNDO_COUNTDOWN -> stringResource(R.string.voice_phase_undo_countdown)
                                VoiceRecorderPhase.REVIEW -> stringResource(R.string.voice_phase_review)
                                VoiceRecorderPhase.ERROR -> stringResource(R.string.voice_phase_error)
                            },
                            style = MaterialTheme.typography.labelMedium,
                            color = when (state.phase) {
                                VoiceRecorderPhase.RECORDING -> palette.danger
                                VoiceRecorderPhase.PAUSED -> palette.warning
                                VoiceRecorderPhase.UNDO_COUNTDOWN -> palette.accent
                                VoiceRecorderPhase.ERROR -> palette.danger
                                else -> palette.textPrimary
                            },
                        )
                        Text(
                            text = state.elapsedFormatted,
                            style = MaterialTheme.typography.titleSmall,
                            color = palette.textPrimary,
                        )
                    }
                    VoiceAmplitudeMeterBar(
                        amplitude = state.amplitude,
                        isActive = state.phase == VoiceRecorderPhase.RECORDING,
                    )
                    if (state.phase == VoiceRecorderPhase.RECORDING && state.partialTranscript.isNotBlank()) {
                        Text(
                            text = state.partialTranscript,
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textMuted,
                        )
                    }
                }
            }

            // Recorder controls: Record / Pause / Resume / Cancel / Finish.
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            ) {
                when (state.phase) {
                    VoiceRecorderPhase.IDLE,
                    VoiceRecorderPhase.ERROR,
                    -> {
                        PqActionButton(
                            label = stringResource(R.string.voice_action_record),
                            rank = ButtonRank.PRIMARY,
                            onClick = onStartRecording,
                        )
                        PqActionButton(
                            label = stringResource(R.string.voice_type_task_instead),
                            onClick = {
                                onDismiss()
                                onOpenTypedCapture()
                            },
                        )
                        PqActionButton(
                            label = stringResource(R.string.action_close),
                            onClick = onDismiss,
                        )
                    }

                    VoiceRecorderPhase.RECORDING -> {
                        PqActionButton(
                            label = stringResource(R.string.voice_action_pause),
                            onClick = onPauseRecording,
                        )
                        PqActionButton(
                            label = stringResource(R.string.voice_action_finish),
                            rank = ButtonRank.PRIMARY,
                            onClick = onFinishRecording,
                        )
                        PqActionButton(
                            label = stringResource(R.string.action_cancel),
                            onClick = onCancelRecording,
                        )
                    }

                    VoiceRecorderPhase.PAUSED -> {
                        PqActionButton(
                            label = stringResource(R.string.voice_action_resume),
                            rank = ButtonRank.PRIMARY,
                            onClick = onResumeRecording,
                        )
                        PqActionButton(
                            label = stringResource(R.string.voice_action_finish),
                            onClick = onFinishRecording,
                        )
                        PqActionButton(
                            label = stringResource(R.string.action_cancel),
                            onClick = onCancelRecording,
                        )
                    }

                    VoiceRecorderPhase.FINALIZING -> {
                        Text(
                            text = stringResource(R.string.voice_phase_finalizing),
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textMuted,
                        )
                    }

                    VoiceRecorderPhase.UNDO_COUNTDOWN -> {
                        val countdown = state.undoWindowState as? VoiceUndoWindowState.CountingDown
                        Surface(
                            modifier = Modifier.fillMaxWidth(),
                            color = palette.surfaceWindow,
                            border = BorderStroke(metrics.borderWidth, palette.accent),
                            shape = RoundedCornerShape(metrics.cornerRadius),
                        ) {
                            Column(
                                modifier = Modifier.padding(12.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Text(
                                    text = stringResource(
                                        R.string.voice_undo_countdown_title,
                                        countdown?.remainingSeconds ?: state.undoWindowSeconds,
                                    ),
                                    style = MaterialTheme.typography.titleSmall,
                                    color = palette.textPrimary,
                                )
                                Box(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .height(6.dp)
                                        .clip(RoundedCornerShape(3.dp))
                                        .background(palette.border),
                                ) {
                                    val fraction = countdown?.progressFraction ?: 0f
                                    if (fraction > 0f) {
                                        Box(
                                            modifier = Modifier
                                                .fillMaxWidth(fraction.coerceAtLeast(0.04f))
                                                .height(6.dp)
                                                .clip(RoundedCornerShape(3.dp))
                                                .background(palette.accent),
                                        )
                                    }
                                }
                                Text(
                                    text = if (countdown?.isVoiceOnly == true) {
                                        stringResource(R.string.voice_only_fallback_notice)
                                    } else {
                                        countdown?.previewText?.take(140).orEmpty()
                                    },
                                    style = MaterialTheme.typography.bodySmall,
                                    color = palette.textMuted,
                                )
                                Text(
                                    text = "${countdown?.suggestedProjectKey ?: stringResource(R.string.voice_project_auto_label)} | ${stringResource(countdown?.taskType?.labelRes ?: VoiceTaskType.FEATURE.labelRes)} | ${stringResource(state.entrySource.labelRes)}",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = palette.textMuted,
                                )
                                FlowRow(
                                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                                ) {
                                    PqActionButton(
                                        label = stringResource(R.string.voice_undo_action),
                                        rank = ButtonRank.DESTRUCTIVE,
                                        onClick = onUndoPendingSend,
                                    )
                                    PqActionButton(
                                        label = stringResource(R.string.voice_edit_action),
                                        onClick = onEditPendingSend,
                                    )
                                    PqActionButton(
                                        label = stringResource(R.string.voice_send_now_action),
                                        rank = ButtonRank.PRIMARY,
                                        onClick = onSendNowFromUndo,
                                    )
                                }
                            }
                        }
                    }

                    VoiceRecorderPhase.REVIEW -> {
                        val clip = state.recordedClip
                        if (clip != null) {
                            Surface(
                                color = palette.surfaceWindow,
                                border = BorderStroke(metrics.borderWidth, palette.border),
                                shape = RoundedCornerShape(metrics.cornerRadius),
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.AudioFile,
                                        contentDescription = null,
                                        modifier = Modifier.size(16.dp),
                                        tint = palette.accent,
                                    )
                                    Text(
                                        text = "${clip.fileName} (${stringResource(R.string.share_size_kb, clip.sizeBytes / 1024L)})",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = palette.textPrimary,
                                    )
                                }
                            }
                        }
                    }
                }
            }

            if (!state.sttWarning.isNullOrBlank()) {
                Text(
                    text = state.sttWarning,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.warning,
                )
            }

            if (!state.errorMessage.isNullOrBlank()) {
                Text(
                    text = state.errorMessage,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.danger,
                )
            }

            // Post-recording review card: verbatim editable text, smart routing hints, draft-only guardrail.
            if (state.phase == VoiceRecorderPhase.REVIEW) {
                if (state.isVoiceOnlyFallback) {
                    Text(
                        text = stringResource(R.string.voice_only_fallback_notice),
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.warning,
                    )
                }

                OutlinedTextField(
                    value = state.editableText,
                    onValueChange = onEditableTextChange,
                    label = { Text(stringResource(R.string.voice_transcript_label)) },
                    placeholder = { Text(stringResource(R.string.voice_transcript_hint)) },
                    minLines = 3,
                    modifier = Modifier.fillMaxWidth(),
                )

                // Smart routing hints & draft-only release guardrail.
                val hint = state.routingHint
                if (hint?.hasReleaseOrPublishPhrase == true) {
                    Surface(
                        modifier = Modifier.fillMaxWidth(),
                        color = palette.surfaceWindow,
                        border = BorderStroke(metrics.borderWidth, palette.warning),
                        shape = RoundedCornerShape(metrics.cornerRadius),
                    ) {
                        Row(
                            modifier = Modifier.padding(10.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.WarningAmber,
                                contentDescription = null,
                                tint = palette.warning,
                            )
                            Text(
                                text = stringResource(
                                    R.string.voice_release_guardrail_banner,
                                    hint.releasePhrases.joinToString(", "),
                                ),
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textPrimary,
                            )
                        }
                    }
                }

                if (hint != null && hint.isAmbiguous) {
                    Text(
                        text = stringResource(
                            R.string.voice_ambiguous_project_hint,
                            hint.ambiguousCandidates.joinToString(", "),
                        ),
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.warning,
                    )
                }

                Text(
                    text = stringResource(R.string.voice_routing_project_label),
                    style = MaterialTheme.typography.labelMedium,
                    color = palette.textMuted,
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    PqActionButton(
                        label = stringResource(R.string.voice_project_auto),
                        behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                        isSelected = state.selectedProjectOverride == null && hint?.suggestedProjectKey == null,
                        onClick = { onSelectProjectOverride(null) },
                    )
                    projects.forEach { project ->
                        PqActionButton(
                            label = project.key,
                            behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                            isSelected = state.effectiveProjectKey.equals(project.key, ignoreCase = true),
                            onClick = { onSelectProjectOverride(project.key) },
                        )
                    }
                }

                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    VoiceTaskType.entries.forEach { type ->
                        PqActionButton(
                            label = stringResource(type.labelRes),
                            behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                            isSelected = state.effectiveTaskType == type,
                            onClick = { onSelectTaskTypeOverride(type) },
                        )
                    }
                    PqActionButton(
                        label = stringResource(R.string.voice_pin_ticket),
                        behavior = ButtonBehavior.TOGGLE,
                        isSelected = state.pinTicket,
                        onClick = { onTogglePin(!state.pinTicket) },
                    )
                }

                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    PqActionButton(
                        label = if (state.isSubmitting) {
                            stringResource(R.string.voice_submitting)
                        } else if (isOnline) {
                            stringResource(R.string.voice_submit_send)
                        } else {
                            stringResource(R.string.voice_submit_queue)
                        },
                        rank = ButtonRank.PRIMARY,
                        enabled = !state.isSubmitting,
                        onClick = onSubmitTask,
                    )
                    PqActionButton(
                        label = stringResource(R.string.voice_action_rerecord),
                        enabled = !state.isSubmitting,
                        onClick = onStartRecording,
                    )
                    PqActionButton(
                        label = stringResource(R.string.action_cancel),
                        enabled = !state.isSubmitting,
                        onClick = onCancelRecording,
                    )
                }
            }

            // Delivery status tracker strip (Recorded -> Queued -> Sent -> Filed as Ticket -> Running).
            if (recentQueueItems.isNotEmpty()) {
                Spacer(modifier = Modifier.height(4.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = stringResource(R.string.voice_delivery_status_heading),
                        style = MaterialTheme.typography.titleSmall,
                        color = palette.textPrimary,
                    )
                    if (recentQueueItems.any { it.deliveryState == CaptureDeliveryState.QUEUED || it.deliveryState == CaptureDeliveryState.FAILED }) {
                        PqActionButton(
                            label = stringResource(R.string.voice_flush_now),
                            onClick = onFlushQueue,
                        )
                    }
                }
                recentQueueItems.take(5).forEach { item ->
                    VoiceDeliveryStatusRow(item = item)
                }
            }

            Spacer(modifier = Modifier.height(16.dp))
        }
    }
}

@Composable
internal fun VoiceAmplitudeMeterBar(
    amplitude: Float,
    isActive: Boolean,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val level = if (isActive) amplitude.coerceIn(0f, 1f) else 0f
    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(10.dp)
            .clip(RoundedCornerShape(5.dp))
            .background(palette.border),
    ) {
        if (level > 0f) {
            Box(
                modifier = Modifier
                    .fillMaxWidth(level.coerceAtLeast(0.04f))
                    .height(10.dp)
                    .clip(RoundedCornerShape(5.dp))
                    .background(palette.accent),
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun VoiceDeliveryStatusRow(item: OfflineCaptureQueueItem) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val label = stringResource(CaptureDeliveryStatusLabels.labelRes(item.deliveryState))
    val ticketSuffix = if (item.assignedTicketIds.isNotEmpty()) {
        " - ${item.assignedTicketIds.joinToString(", ")}"
    } else {
        ""
    }
    val summary = item.manifest.text?.take(48) ?: stringResource(R.string.voice_note_placeholder)

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceWindow,
        border = BorderStroke(metrics.borderWidth, palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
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
                text = summary,
                style = MaterialTheme.typography.bodySmall,
                color = palette.textPrimary,
            )
            if (!item.lastError.isNullOrBlank()) {
                Text(
                    text = item.lastError,
                    style = MaterialTheme.typography.labelSmall,
                    color = palette.warning,
                )
            }
            // Show stage progression markers without relying on color alone.
            val currentIdx = when (item.deliveryState) {
                CaptureDeliveryState.FAILED -> 1
                CaptureDeliveryState.SENDING -> 1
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
