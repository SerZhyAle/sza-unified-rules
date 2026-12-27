package com.sza.pqcontrol.ui.voice

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.MicOff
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
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.voice.VoiceCaptureSessionState
import com.sza.pqcontrol.domain.voice.VoiceLanguage
import com.sza.pqcontrol.domain.voice.VoiceRecorderPhase
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import kotlinx.coroutines.delay

/**
 * Reusable inline voice-dictation sheet for approval, quiz, rejection, device-test, and
 * session-prompt fields. Inserts verbatim spoken wording into the target field and never
 * creates an unrelated ticket or offline inbox packet.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun InlineVoiceDictationSheet(
    state: VoiceCaptureSessionState,
    onSelectLanguage: (VoiceLanguage) -> Unit,
    onStartRecording: () -> Unit,
    onPauseRecording: () -> Unit,
    onResumeRecording: () -> Unit,
    onFinishRecording: () -> Unit,
    onCancelRecording: () -> Unit,
    onPollMeterTick: () -> Unit,
    onEditableTextChange: (String) -> Unit,
    onOpenAppSettings: () -> Unit,
    onInsertTranscript: () -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    LaunchedEffect(state.phase) {
        while (state.phase == VoiceRecorderPhase.RECORDING) {
            onPollMeterTick()
            delay(80L)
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
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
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
                Column {
                    Text(
                        text = stringResource(
                            R.string.voice_inline_title,
                            state.inlineTargetLabel ?: stringResource(R.string.voice_inline_default_field),
                        ),
                        style = MaterialTheme.typography.titleMedium,
                        color = palette.textPrimary,
                    )
                    Text(
                        text = stringResource(R.string.voice_inline_no_ticket_note),
                        style = MaterialTheme.typography.labelSmall,
                        color = palette.textMuted,
                    )
                }
            }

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
                                label = stringResource(R.string.voice_inline_type_instead),
                                onClick = onDismiss,
                            )
                        }
                    }
                }
            }

            Surface(
                modifier = Modifier.fillMaxWidth(),
                color = palette.surfaceWindow,
                border = BorderStroke(metrics.borderWidth, palette.border),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = when (state.phase) {
                                VoiceRecorderPhase.RECORDING -> stringResource(R.string.voice_phase_recording)
                                VoiceRecorderPhase.PAUSED -> stringResource(R.string.voice_phase_paused)
                                VoiceRecorderPhase.REVIEW -> stringResource(R.string.voice_phase_review)
                                else -> stringResource(R.string.voice_phase_ready)
                            },
                            style = MaterialTheme.typography.labelMedium,
                            color = palette.textPrimary,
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
                }
            }

            if (state.phase == VoiceRecorderPhase.REVIEW || state.effectiveText.isNotBlank()) {
                OutlinedTextField(
                    value = state.editableText,
                    onValueChange = onEditableTextChange,
                    label = { Text(stringResource(R.string.voice_transcript_label)) },
                    minLines = 2,
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            if (!state.errorMessage.isNullOrBlank()) {
                Text(
                    text = state.errorMessage,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.danger,
                )
            }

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
                            label = stringResource(R.string.action_cancel),
                            onClick = onCancelRecording,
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

                    VoiceRecorderPhase.REVIEW -> {
                        PqActionButton(
                            label = stringResource(R.string.voice_inline_insert),
                            rank = ButtonRank.PRIMARY,
                            onClick = onInsertTranscript,
                        )
                        PqActionButton(
                            label = stringResource(R.string.voice_action_rerecord),
                            onClick = onStartRecording,
                        )
                        PqActionButton(
                            label = stringResource(R.string.action_cancel),
                            onClick = onCancelRecording,
                        )
                    }

                    VoiceRecorderPhase.UNDO_COUNTDOWN -> Unit
                }
            }

            Spacer(modifier = Modifier.height(16.dp))
        }
    }
}
