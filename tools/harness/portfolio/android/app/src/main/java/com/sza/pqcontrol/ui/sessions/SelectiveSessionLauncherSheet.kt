package com.sza.pqcontrol.ui.sessions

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
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Terminal
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.sessions.RemoteAgentRuntime
import com.sza.pqcontrol.domain.sessions.SessionAccessGate
import com.sza.pqcontrol.domain.sessions.SessionLauncherDraft
import com.sza.pqcontrol.domain.sessions.SessionWorkflowPreset
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.text.rememberAppText
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette

@Composable
fun SessionAccessGateBanner(
    gate: SessionAccessGate,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val appText = rememberAppText()

    when (gate) {
        SessionAccessGate.Ready -> Unit

        is SessionAccessGate.Offline -> {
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
                        contentDescription = stringResource(R.string.sessions_offline_guidance_title),
                        tint = palette.warning,
                        modifier = Modifier.size(20.dp),
                    )
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(
                            text = stringResource(R.string.sessions_offline_guidance_title),
                            style = MaterialTheme.typography.labelLarge,
                            color = palette.warning,
                        )
                        Text(
                            text = gate.reason,
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textPrimary,
                        )
                        if (gate.desktopSessionsPreserved) {
                            Text(
                                text = stringResource(R.string.sessions_offline_guidance_body),
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textMuted,
                            )
                        }
                    }
                }
            }
        }

        is SessionAccessGate.MissingHighRiskGrant -> {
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

        is SessionAccessGate.AuthRejected -> {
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

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SelectiveSessionLauncherSheet(
    draft: SessionLauncherDraft,
    accessGate: SessionAccessGate,
    isOnline: Boolean,
    isInlineVoiceAvailable: Boolean,
    onSelectRuntime: (RemoteAgentRuntime) -> Unit,
    onSelectPreset: (SessionWorkflowPreset) -> Unit,
    onPromptChange: (String) -> Unit,
    onInvokeInlineVoice: () -> Unit,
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
        SelectiveSessionLauncherContent(
            draft = draft,
            accessGate = accessGate,
            isOnline = isOnline,
            isInlineVoiceAvailable = isInlineVoiceAvailable,
            onSelectRuntime = onSelectRuntime,
            onSelectPreset = onSelectPreset,
            onPromptChange = onPromptChange,
            onInvokeInlineVoice = onInvokeInlineVoice,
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
fun SelectiveSessionLauncherContent(
    draft: SessionLauncherDraft,
    accessGate: SessionAccessGate,
    isOnline: Boolean,
    isInlineVoiceAvailable: Boolean,
    onSelectRuntime: (RemoteAgentRuntime) -> Unit,
    onSelectPreset: (SessionWorkflowPreset) -> Unit,
    onPromptChange: (String) -> Unit,
    onInvokeInlineVoice: () -> Unit,
    onSubmit: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val appText = rememberAppText()

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = Icons.Outlined.Terminal,
                contentDescription = null,
                tint = palette.accent,
                modifier = Modifier.size(20.dp),
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = stringResource(R.string.sessions_launcher_title),
                    style = MaterialTheme.typography.titleMedium,
                    color = palette.textPrimary,
                )
                val ticketId = draft.ticketId
                val targetLine = if (!ticketId.isNullOrBlank()) {
                    val titleSuffix = draft.ticketTitle?.takeIf { it.isNotBlank() }?.let { " - $it" }.orEmpty()
                    stringResource(
                        R.string.sessions_launcher_target_with_ticket,
                        draft.projectName,
                        draft.projectKey,
                        ticketId,
                        titleSuffix,
                    )
                } else {
                    stringResource(
                        R.string.sessions_launcher_target_project,
                        draft.projectName,
                        draft.projectKey,
                    )
                }
                Text(
                    text = targetLine,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }
        }

        if (accessGate !is SessionAccessGate.Ready) {
            SessionAccessGateBanner(gate = accessGate)
        }

        Text(
            text = stringResource(R.string.sessions_launcher_runtime_heading),
            style = MaterialTheme.typography.labelLarge,
            color = palette.textPrimary,
        )
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
        ) {
            RemoteAgentRuntime.entries.forEach { runtime ->
                PqActionButton(
                    label = runtime.displayName(appText),
                    behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                    isSelected = draft.selectedRuntime == runtime,
                    enabled = !draft.isSubmitting,
                    onClick = { onSelectRuntime(runtime) },
                )
            }
        }

        Text(
            text = stringResource(R.string.sessions_launcher_preset_heading),
            style = MaterialTheme.typography.labelLarge,
            color = palette.textPrimary,
        )
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
        ) {
            SessionWorkflowPreset.entries.forEach { preset ->
                PqActionButton(
                    label = stringResource(preset.displayNameRes),
                    behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                    isSelected = draft.selectedPreset == preset,
                    enabled = !draft.isSubmitting,
                    onClick = { onSelectPreset(preset) },
                )
            }
        }
        Text(
            text = stringResource(draft.selectedPreset.descriptionRes),
            style = MaterialTheme.typography.bodySmall,
            color = palette.textMuted,
        )

        OutlinedTextField(
            value = draft.customPrompt,
            onValueChange = onPromptChange,
            enabled = !draft.isSubmitting,
            label = {
                val baseLabel = stringResource(R.string.sessions_launcher_prompt_label)
                Text(
                    stringResource(
                        if (draft.isCustomPromptRequired) {
                            R.string.sessions_launcher_label_required
                        } else {
                            R.string.sessions_launcher_label_optional
                        },
                        baseLabel,
                    ),
                )
            },
            placeholder = { Text(stringResource(R.string.sessions_launcher_prompt_hint)) },
            minLines = 3,
            modifier = Modifier.fillMaxWidth(),
        )

        if (isInlineVoiceAvailable) {
            PqActionButton(
                label = stringResource(R.string.sessions_launcher_dictate_prompt),
                behavior = ButtonBehavior.PARAMETERIZED,
                enabled = !draft.isSubmitting,
                icon = Icons.Outlined.Mic,
                onClick = onInvokeInlineVoice,
            )
        }

        if (!draft.inlineVoiceMessage.isNullOrBlank()) {
            Text(
                text = draft.inlineVoiceMessage,
                style = MaterialTheme.typography.bodySmall,
                color = palette.warning,
            )
        }

        if (!draft.validationError.isNullOrBlank()) {
            Text(
                text = draft.validationError,
                style = MaterialTheme.typography.bodySmall,
                color = palette.danger,
            )
        }

        Text(
            text = stringResource(R.string.sessions_launcher_pc_persistence_note),
            style = MaterialTheme.typography.bodySmall,
            color = palette.textMuted,
        )

        Spacer(modifier = Modifier.height(2.dp))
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
                label = if (draft.isSubmitting) {
                    stringResource(R.string.sessions_launcher_submitting)
                } else {
                    stringResource(R.string.sessions_launcher_submit)
                },
                rank = ButtonRank.PRIMARY,
                enabled = isOnline && !draft.isSubmitting,
                icon = Icons.Outlined.PlayArrow,
                onClick = onSubmit,
            )
        }
    }
}
