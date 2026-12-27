package com.sza.pqcontrol.ui.share

import androidx.compose.ui.platform.LocalContext
import com.sza.pqcontrol.data.text.AndroidAppText
import android.graphics.BitmapFactory
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.AddTask
import androidx.compose.material.icons.outlined.FactCheck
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
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.share.CopiedSharedImage
import com.sza.pqcontrol.share.IncomingSharePayload
import com.sza.pqcontrol.share.ShareChooserMode
import com.sza.pqcontrol.share.ShareChooserUiState
import com.sza.pqcontrol.triage.DeviceTestCard
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import com.sza.pqcontrol.ui.triage.DeviceTestSignOffReducer
import com.sza.pqcontrol.ui.triage.formattedPlatformLabel
import java.io.File

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ShareChooserSheet(
    state: ShareChooserUiState,
    waitingDeviceTests: List<DeviceTestCard>,
    onChooseNewTask: () -> Unit,
    onChooseAttachToActiveTest: () -> Unit,
    onBackToChooser: () -> Unit,
    onSelectImage: (Int) -> Unit,
    onTaskProjectChange: (String) -> Unit,
    onTaskTextChange: (String) -> Unit,
    onSubmitNewTask: () -> Unit,
    onSelectActiveTest: (DeviceTestCard) -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val modalState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val sortedTests = remember(waitingDeviceTests) {
        DeviceTestSignOffReducer.sortAndroidFirst(waitingDeviceTests)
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
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(metrics.glyphGap),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (state.mode != ShareChooserMode.CHOOSE_DESTINATION && state.payload != null) {
                    IconButton(
                        onClick = onBackToChooser,
                        modifier = Modifier.defaultMinSize(
                            minWidth = metrics.minTouchHeight,
                            minHeight = metrics.minTouchHeight,
                        ),
                    ) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Outlined.ArrowBack,
                            contentDescription = stringResource(R.string.triage_action_back),
                            tint = palette.textPrimary,
                        )
                    }
                }
                Text(
                    text = when (state.mode) {
                        ShareChooserMode.CHOOSE_DESTINATION -> stringResource(R.string.share_sheet_title)
                        ShareChooserMode.NEW_TASK_COMPOSER -> stringResource(R.string.share_option_new_task)
                        ShareChooserMode.PICK_ACTIVE_TEST -> stringResource(R.string.share_option_attach_test)
                    },
                    style = MaterialTheme.typography.titleMedium,
                    color = palette.textPrimary,
                )
            }

            if (state.payload == null) {
                Text(
                    text = state.errorNotice ?: stringResource(R.string.share_empty_error),
                    style = MaterialTheme.typography.bodyMedium,
                    color = palette.danger,
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.End,
                ) {
                    PqActionButton(
                        label = stringResource(R.string.action_close),
                        rank = ButtonRank.SECONDARY,
                        onClick = onDismiss,
                    )
                }
            } else {
                SharePayloadPreview(
                    payload = state.payload,
                    selectedImageIndex = state.selectedImageIndex,
                    allowImageSelection = state.mode == ShareChooserMode.PICK_ACTIVE_TEST,
                    onSelectImage = onSelectImage,
                )

                when (state.mode) {
                    ShareChooserMode.CHOOSE_DESTINATION -> {
                        PqActionButton(
                            label = stringResource(R.string.share_option_new_task),
                            icon = Icons.Outlined.AddTask,
                            rank = ButtonRank.PRIMARY,
                            behavior = ButtonBehavior.PARAMETERIZED,
                            onClick = onChooseNewTask,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        Text(
                            text = stringResource(R.string.share_option_new_task_desc),
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textMuted,
                        )
                        PqActionButton(
                            label = stringResource(R.string.share_option_attach_test),
                            icon = Icons.Outlined.FactCheck,
                            rank = ButtonRank.SECONDARY,
                            behavior = ButtonBehavior.PARAMETERIZED,
                            onClick = onChooseAttachToActiveTest,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        Text(
                            text = stringResource(R.string.share_option_attach_test_desc, sortedTests.size),
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textMuted,
                        )
                    }

                    ShareChooserMode.NEW_TASK_COMPOSER -> {
                        OutlinedTextField(
                            value = state.taskProjectKey,
                            onValueChange = onTaskProjectChange,
                            label = { Text(stringResource(R.string.capture_project_label)) },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = state.taskText,
                            onValueChange = onTaskTextChange,
                            label = { Text(stringResource(R.string.capture_text_label)) },
                            placeholder = { Text(stringResource(R.string.capture_text_hint)) },
                            minLines = 3,
                            maxLines = 6,
                            isError = state.validationError != null,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        if (!state.validationError.isNullOrBlank()) {
                            Text(
                                text = state.validationError,
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.danger,
                            )
                        }
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap, Alignment.End),
                        ) {
                            PqActionButton(
                                label = stringResource(R.string.action_cancel),
                                rank = ButtonRank.SECONDARY,
                                enabled = !state.isSubmitting,
                                onClick = onDismiss,
                            )
                            PqActionButton(
                                label = stringResource(R.string.action_queue_task),
                                rank = ButtonRank.PRIMARY,
                                enabled = !state.isSubmitting,
                                onClick = onSubmitNewTask,
                            )
                        }
                    }

                    ShareChooserMode.PICK_ACTIVE_TEST -> {
                        if (state.payload.copiedImages.size > 1) {
                            Text(
                                text = stringResource(R.string.share_pick_image_hint),
                                style = MaterialTheme.typography.labelSmall,
                                color = palette.textMuted,
                            )
                        }
                        if (sortedTests.isEmpty()) {
                            Text(
                                text = stringResource(R.string.share_no_active_tests),
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textMuted,
                            )
                            PqActionButton(
                                label = stringResource(R.string.share_option_new_task),
                                rank = ButtonRank.PRIMARY,
                                onClick = onChooseNewTask,
                            )
                        } else {
                            LazyColumn(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(max = 280.dp),
                                contentPadding = PaddingValues(vertical = 4.dp),
                                verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                            ) {
                                items(sortedTests, key = { it.ticketRef }) { card ->
                                    Surface(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .defaultMinSize(minHeight = metrics.minTouchHeight)
                                            .clickable { onSelectActiveTest(card) },
                                        color = palette.surfaceSunken,
                                        border = BorderStroke(metrics.borderWidth, palette.border),
                                        shape = RoundedCornerShape(metrics.cornerRadius),
                                    ) {
                                        Column(
                                            modifier = Modifier.padding(10.dp),
                                            verticalArrangement = Arrangement.spacedBy(2.dp),
                                        ) {
                                            Text(
                                                text = "${card.ticketRef} - ${card.formattedPlatformLabel(AndroidAppText(LocalContext.current))}",
                                                style = MaterialTheme.typography.labelLarge,
                                                color = palette.accent,
                                            )
                                            Text(
                                                text = card.title,
                                                style = MaterialTheme.typography.bodyMedium,
                                                color = palette.textPrimary,
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Spacer(modifier = Modifier.height(8.dp))
        }
    }
}

@Composable
private fun SharePayloadPreview(
    payload: IncomingSharePayload,
    selectedImageIndex: Int,
    allowImageSelection: Boolean,
    onSelectImage: (Int) -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    if (payload.copiedImages.isNotEmpty()) {
        LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            itemsIndexed(payload.copiedImages, key = { _, img -> img.sha256 + img.fileName }) { idx, img ->
                SharedImageThumb(
                    image = img,
                    selected = allowImageSelection && idx == selectedImageIndex,
                    clickable = allowImageSelection,
                    onClick = { onSelectImage(idx) },
                )
            }
        }
    }

    if (payload.effectiveText.isNotEmpty()) {
        Surface(
            modifier = Modifier.fillMaxWidth(),
            color = palette.surfaceSunken,
            border = BorderStroke(metrics.borderWidth, palette.border),
            shape = RoundedCornerShape(metrics.cornerRadius),
        ) {
            Text(
                text = payload.effectiveText.take(280),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textPrimary,
                modifier = Modifier.padding(10.dp),
            )
        }
    }

    payload.warnings.forEach { warning ->
        Text(
            text = warning,
            style = MaterialTheme.typography.bodySmall,
            color = palette.warning,
        )
    }
}

@Composable
private fun SharedImageThumb(
    image: CopiedSharedImage,
    selected: Boolean,
    clickable: Boolean,
    onClick: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val bitmap = remember(image.localFilePath) {
        runCatching {
            val file = File(image.localFilePath)
            if (!file.isFile) return@runCatching null
            BitmapFactory.decodeFile(file.absolutePath)?.asImageBitmap()
        }.getOrNull()
    }

    Surface(
        modifier = Modifier
            .size(68.dp)
            .let { if (clickable) it.clickable(onClick = onClick) else it },
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, if (selected) palette.accent else palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        if (bitmap != null) {
            Image(
                bitmap = bitmap,
                contentDescription = image.fileName,
                contentScale = ContentScale.Crop,
                modifier = Modifier.clip(RoundedCornerShape(metrics.cornerRadius)),
            )
        } else {
            Text(
                text = image.fileName.take(10),
                style = MaterialTheme.typography.labelSmall,
                color = palette.textMuted,
                modifier = Modifier.padding(6.dp),
            )
        }
    }
}
