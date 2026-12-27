package com.sza.pqcontrol.ui.triage

import androidx.compose.ui.platform.LocalContext
import com.sza.pqcontrol.data.text.AndroidAppText
import android.graphics.BitmapFactory
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AddPhotoAlternate
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.triage.DeviceTestCard
import com.sza.pqcontrol.triage.DeviceTestDecisionKind
import com.sza.pqcontrol.triage.DeviceTestQueueState
import com.sza.pqcontrol.triage.ManualTestPlatformKind
import com.sza.pqcontrol.triage.QueuedDeviceTestDecision
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette

@Composable
fun DeviceTestsTabPane(
    state: DeviceTestsTabUiState,
    onSelectPlatform: (ManualTestPlatformKind) -> Unit,
    onOpenSignOff: (DeviceTestCard, DeviceTestDecisionKind) -> Unit,
    onOpenSpecReader: (project: String, id: String) -> Unit,
    onFlushOfflineQueue: () -> Unit,
    onDismissFeedback: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
    ) {
        LazyRow(
            horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            contentPadding = PaddingValues(vertical = 2.dp),
        ) {
            items(state.platformChips, key = { it.platform.wireName }) { chip ->
                val label = "${DeviceTestSignOffReducer.platformDisplayLabel(AndroidAppText(LocalContext.current), chip.platform)} (${chip.count})"
                PqActionButton(
                    label = label,
                    behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                    isSelected = state.selectedPlatform == chip.platform,
                    onClick = { onSelectPlatform(chip.platform) },
                )
            }
        }

        if (state.queuedPendingCount > 0) {
            DeviceTestQueuedBanner(
                queuedCount = state.queuedPendingCount,
                isOnline = state.isOnline,
                isFlushing = state.isFlushingQueue,
                onFlush = onFlushOfflineQueue,
            )
        }

        state.feedback?.let { feedback ->
            Surface(
                modifier = Modifier.fillMaxWidth(),
                color = palette.surfaceRaised,
                border = BorderStroke(
                    metrics.borderWidth,
                    if (feedback.isError) palette.danger else palette.success,
                ),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Row(
                    modifier = Modifier.padding(start = 12.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = feedback.message,
                        style = MaterialTheme.typography.bodySmall,
                        color = if (feedback.isError) palette.danger else palette.textPrimary,
                        modifier = Modifier.weight(1f),
                    )
                    IconButton(
                        onClick = onDismissFeedback,
                        modifier = Modifier.defaultMinSize(
                            minWidth = metrics.minTouchHeight,
                            minHeight = metrics.minTouchHeight,
                        ),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Close,
                            contentDescription = stringResource(R.string.action_close),
                            tint = palette.textMuted,
                        )
                    }
                }
            }
        }

        if (state.cards.isEmpty()) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 32.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = stringResource(R.string.triage_empty_device_tests),
                    style = MaterialTheme.typography.bodyMedium,
                    color = palette.textMuted,
                )
            }
        } else {
            LazyColumn(
                contentPadding = PaddingValues(vertical = metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(metrics.groupGap),
            ) {
                items(state.cards, key = { it.card.ticketRef }) { presentation ->
                    DeviceTestSignOffCard(
                        presentation = presentation,
                        onPass = { onOpenSignOff(presentation.card, DeviceTestDecisionKind.PASS) },
                        onFail = { onOpenSignOff(presentation.card, DeviceTestDecisionKind.FAIL) },
                        onOpenSpecReader = { onOpenSpecReader(presentation.card.repo, presentation.card.id) },
                    )
                }
            }
        }
    }
}

@Composable
private fun DeviceTestQueuedBanner(
    queuedCount: Int,
    isOnline: Boolean,
    isFlushing: Boolean,
    onFlush: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, palette.warning),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier = Modifier.weight(1f),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(
                    imageVector = Icons.Outlined.CloudOff,
                    contentDescription = null,
                    tint = palette.warning,
                )
                Text(
                    text = stringResource(R.string.device_test_queued_banner, queuedCount),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textPrimary,
                )
            }
            if (isOnline) {
                PqActionButton(
                    label = if (isFlushing) {
                        stringResource(R.string.device_test_flushing)
                    } else {
                        stringResource(R.string.device_test_flush_now)
                    },
                    enabled = !isFlushing,
                    onClick = onFlush,
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DeviceTestSignOffCard(
    presentation: DeviceTestCardPresentation,
    onPass: () -> Unit,
    onFail: () -> Unit,
    onOpenSpecReader: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val card = presentation.card

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(metrics.horizontalPadding),
            verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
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
                    Text(
                        text = card.ticketRef,
                        style = MaterialTheme.typography.labelLarge,
                        color = palette.accent,
                    )
                    Surface(
                        color = if (card.platformKind == ManualTestPlatformKind.ANDROID) {
                            palette.surfaceSelected
                        } else {
                            palette.surfaceSunken
                        },
                        border = BorderStroke(
                            metrics.borderWidth,
                            if (card.platformKind == ManualTestPlatformKind.ANDROID) palette.accent else palette.border,
                        ),
                        shape = RoundedCornerShape(metrics.cornerRadius),
                    ) {
                        Text(
                            text = card.formattedPlatformLabel(AndroidAppText(LocalContext.current)),
                            style = MaterialTheme.typography.labelSmall,
                            color = palette.textPrimary,
                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                    Surface(
                        color = palette.surfaceSunken,
                        border = BorderStroke(metrics.borderWidth, palette.border),
                        shape = RoundedCornerShape(metrics.cornerRadius),
                    ) {
                        Text(
                            text = stringResource(R.string.device_test_age_label, presentation.ageLabel),
                            style = MaterialTheme.typography.labelSmall,
                            color = palette.textMuted,
                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                }
                Surface(
                    color = if (card.freesCount >= 3) palette.surfaceSelected else palette.surfaceSunken,
                    border = BorderStroke(
                        metrics.borderWidth,
                        if (card.freesCount >= 3) palette.accent else palette.border,
                    ),
                    shape = RoundedCornerShape(metrics.cornerRadius),
                ) {
                    Text(
                        text = stringResource(R.string.triage_unblocks_count, card.freesCount),
                        style = MaterialTheme.typography.labelSmall,
                        color = palette.textPrimary,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                    )
                }
            }

            presentation.queuedItem?.let { queued ->
                DeviceTestQueuedBadge(item = queued)
            }

            Text(
                text = card.title,
                style = MaterialTheme.typography.titleMedium,
                color = palette.textPrimary,
            )

            if (card.deviceChecks.isNotEmpty()) {
                Text(
                    text = stringResource(R.string.device_test_check_heading),
                    style = MaterialTheme.typography.labelSmall,
                    color = palette.textMuted,
                    fontWeight = FontWeight.SemiBold,
                )
                card.deviceChecks.forEach { check ->
                    Text(
                        text = "- $check",
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textPrimary,
                    )
                }
            }

            // Pass and Fail stay enabled online and offline (Section 7.2 durable queue).
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            ) {
                PqActionButton(
                    label = stringResource(R.string.device_test_action_pass),
                    icon = Icons.Outlined.CheckCircle,
                    rank = ButtonRank.PRIMARY,
                    behavior = ButtonBehavior.PARAMETERIZED,
                    onClick = onPass,
                )
                PqActionButton(
                    label = stringResource(R.string.device_test_action_fail),
                    icon = Icons.Outlined.ErrorOutline,
                    rank = ButtonRank.DESTRUCTIVE,
                    behavior = ButtonBehavior.PARAMETERIZED,
                    onClick = onFail,
                )
                PqActionButton(
                    label = stringResource(R.string.triage_read_spec),
                    rank = ButtonRank.SECONDARY,
                    behavior = ButtonBehavior.CHILD_NAVIGATION,
                    onClick = onOpenSpecReader,
                )
            }
        }
    }
}

@Composable
private fun DeviceTestQueuedBadge(item: QueuedDeviceTestDecision) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val label = when (item.state) {
        DeviceTestQueueState.QUEUED -> stringResource(R.string.device_test_badge_queued)
        DeviceTestQueueState.SENDING -> stringResource(R.string.device_test_badge_sending)
        DeviceTestQueueState.FAILED -> stringResource(R.string.device_test_badge_retry)
        DeviceTestQueueState.SENT -> stringResource(R.string.device_test_badge_sent)
    }
    val decisionWord = if (item.decision == DeviceTestDecisionKind.PASS) {
        stringResource(R.string.device_test_action_pass)
    } else {
        stringResource(R.string.device_test_action_fail)
    }
    val borderColor = if (item.state == DeviceTestQueueState.FAILED) palette.danger else palette.warning
    Surface(
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, borderColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
        modifier = Modifier.semantics { contentDescription = "$label: $decisionWord" },
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = Icons.Outlined.Schedule,
                contentDescription = null,
                tint = borderColor,
                modifier = Modifier.size(14.dp),
            )
            Text(
                text = "$label - $decisionWord",
                style = MaterialTheme.typography.labelSmall,
                color = palette.textPrimary,
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DeviceTestSignOffSheet(
    sheetState: DeviceTestSignOffSheetState,
    isOnline: Boolean,
    onSelectDecision: (DeviceTestDecisionKind) -> Unit,
    onNoteChange: (String) -> Unit,
    onStartInlineDictation: () -> Unit,
    onLaunchPhotoPicker: () -> Unit,
    onRemoveScreenshot: () -> Unit,
    onSubmit: () -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val modalState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val submitLabel = when {
        sheetState.isSubmitting -> stringResource(R.string.device_test_submitting)
        isOnline && sheetState.decision == DeviceTestDecisionKind.PASS -> stringResource(R.string.device_test_submit_pass)
        isOnline && sheetState.decision == DeviceTestDecisionKind.FAIL -> stringResource(R.string.device_test_submit_fail)
        sheetState.decision == DeviceTestDecisionKind.PASS -> stringResource(R.string.device_test_queue_pass)
        else -> stringResource(R.string.device_test_queue_fail)
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = modalState,
        containerColor = palette.surfaceRaised,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = metrics.horizontalPadding, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
        ) {
            Text(
                text = stringResource(R.string.device_test_sheet_title),
                style = MaterialTheme.typography.titleMedium,
                color = palette.textPrimary,
            )
            Text(
                text = "${sheetState.card.ticketRef} - ${sheetState.card.title}",
                style = MaterialTheme.typography.bodySmall,
                color = palette.textMuted,
            )

            if (sheetState.card.deviceChecks.isNotEmpty()) {
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    color = palette.surfaceSunken,
                    border = BorderStroke(metrics.borderWidth, palette.border),
                    shape = RoundedCornerShape(metrics.cornerRadius),
                ) {
                    Column(
                        modifier = Modifier.padding(10.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Text(
                            text = stringResource(R.string.device_test_check_heading),
                            style = MaterialTheme.typography.labelSmall,
                            color = palette.textMuted,
                            fontWeight = FontWeight.SemiBold,
                        )
                        sheetState.card.deviceChecks.forEach { check ->
                            Text(
                                text = "- $check",
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textPrimary,
                            )
                        }
                    }
                }
            }

            Row(horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap)) {
                PqActionButton(
                    label = stringResource(R.string.device_test_action_pass),
                    behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                    isSelected = sheetState.decision == DeviceTestDecisionKind.PASS,
                    enabled = !sheetState.isSubmitting,
                    onClick = { onSelectDecision(DeviceTestDecisionKind.PASS) },
                )
                PqActionButton(
                    label = stringResource(R.string.device_test_action_fail),
                    behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                    isSelected = sheetState.decision == DeviceTestDecisionKind.FAIL,
                    enabled = !sheetState.isSubmitting,
                    onClick = { onSelectDecision(DeviceTestDecisionKind.FAIL) },
                )
            }

            OutlinedTextField(
                value = sheetState.noteText,
                onValueChange = onNoteChange,
                label = { Text(stringResource(R.string.device_test_notes_label)) },
                placeholder = { Text(stringResource(R.string.device_test_notes_hint)) },
                minLines = 3,
                maxLines = 6,
                isError = sheetState.validationError != null,
                trailingIcon = {
                    IconButton(
                        onClick = onStartInlineDictation,
                        enabled = !sheetState.isSubmitting,
                        modifier = Modifier.defaultMinSize(
                            minWidth = metrics.minTouchHeight,
                            minHeight = metrics.minTouchHeight,
                        ),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Mic,
                            contentDescription = stringResource(R.string.triage_dictate_feedback),
                            tint = palette.accent,
                        )
                    }
                },
                modifier = Modifier.fillMaxWidth(),
            )

            PqActionButton(
                label = stringResource(R.string.device_test_attach_screenshot),
                icon = Icons.Outlined.AddPhotoAlternate,
                rank = ButtonRank.SECONDARY,
                enabled = !sheetState.isSubmitting,
                onClick = onLaunchPhotoPicker,
            )

            sheetState.attachedScreenshot?.let { draft ->
                ScreenshotThumbnailPreviewCard(
                    draft = draft,
                    enabled = !sheetState.isSubmitting,
                    onRemove = onRemoveScreenshot,
                )
            }

            if (!sheetState.attachmentError.isNullOrBlank()) {
                Text(
                    text = sheetState.attachmentError,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.danger,
                )
            }
            if (!sheetState.dictationMessage.isNullOrBlank()) {
                Text(
                    text = sheetState.dictationMessage,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.warning,
                )
            }
            if (!sheetState.validationError.isNullOrBlank()) {
                Text(
                    text = sheetState.validationError,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.danger,
                )
            }
            if (!isOnline) {
                Text(
                    text = stringResource(R.string.device_test_offline_queue_notice),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.warning,
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap, Alignment.End),
            ) {
                PqActionButton(
                    label = stringResource(R.string.action_cancel),
                    rank = ButtonRank.SECONDARY,
                    enabled = !sheetState.isSubmitting,
                    onClick = onDismiss,
                )
                PqActionButton(
                    label = submitLabel,
                    rank = if (sheetState.decision == DeviceTestDecisionKind.FAIL) {
                        ButtonRank.DESTRUCTIVE
                    } else {
                        ButtonRank.PRIMARY
                    },
                    enabled = !sheetState.isSubmitting,
                    onClick = onSubmit,
                )
            }
            Spacer(modifier = Modifier.height(8.dp))
        }
    }
}

@Composable
private fun ScreenshotThumbnailPreviewCard(
    draft: AttachedScreenshotDraft,
    enabled: Boolean,
    onRemove: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val bitmap = remember(draft.sha256) {
        runCatching {
            BitmapFactory.decodeByteArray(draft.bytes, 0, draft.bytes.size)?.asImageBitmap()
        }.getOrNull()
    }
    val sizeKb = ((draft.sizeBytes + 1023) / 1024).coerceAtLeast(1)

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(8.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (bitmap != null) {
                Image(
                    bitmap = bitmap,
                    contentDescription = draft.fileName,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier
                        .size(56.dp)
                        .clip(RoundedCornerShape(metrics.cornerRadius)),
                )
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = draft.fileName,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textPrimary,
                )
                Text(
                    text = stringResource(R.string.tr_size_kb, sizeKb, draft.mimeType),
                    style = MaterialTheme.typography.labelSmall,
                    color = palette.textMuted,
                )
            }
            IconButton(
                onClick = onRemove,
                enabled = enabled,
                modifier = Modifier.defaultMinSize(
                    minWidth = metrics.minTouchHeight,
                    minHeight = metrics.minTouchHeight,
                ),
            ) {
                Icon(
                    imageVector = Icons.Outlined.Delete,
                    contentDescription = stringResource(R.string.device_test_remove_screenshot),
                    tint = palette.danger,
                )
            }
        }
    }
}
