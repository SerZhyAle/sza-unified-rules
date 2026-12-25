package com.sza.pqcontrol.ui.lab

import android.graphics.BitmapFactory
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Bedtime
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.RestartAlt
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material.icons.outlined.ZoomIn
import androidx.compose.material.icons.outlined.ZoomOut
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.lab.StageScreenshotViewerState
import com.sza.pqcontrol.reader.ImageZoomMath
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette

/**
 * Full-screen on-demand pinch-zoomable / pan-able Screenshot Viewer for Windows stages
 * and connected test devices. Zero continuous video streaming and zero auto-wake.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun StageScreenshotViewerSheet(
    viewerState: StageScreenshotViewerState,
    isOnline: Boolean,
    canWakeSleepingStage: Boolean,
    onRefresh: () -> Unit,
    onWakeStage: () -> Unit,
    onUpdateTransform: (
        zoomFactor: Float,
        panDeltaX: Float,
        panDeltaY: Float,
        viewportWidthPx: Float,
        viewportHeightPx: Float,
    ) -> Unit,
    onDoubleTap: () -> Unit,
    onResetZoom: () -> Unit,
    onStepZoom: (zoomIn: Boolean, viewportWidthPx: Float, viewportHeightPx: Float) -> Unit,
    onDismiss: () -> Unit,
) {
    if (viewerState is StageScreenshotViewerState.Hidden) return

    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    var viewportSize by remember { mutableStateOf(IntSize.Zero) }

    val headerTitle = when (viewerState) {
        is StageScreenshotViewerState.Loading -> viewerState.targetName
        is StageScreenshotViewerState.Ready -> viewerState.capture.targetName
        is StageScreenshotViewerState.Error -> viewerState.targetName
        StageScreenshotViewerState.Hidden -> ""
    }

    val capturedAtText = if (viewerState is StageScreenshotViewerState.Ready) {
        viewerState.capture.capturedAtUtc
    } else {
        ""
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(
            modifier = Modifier
                .fillMaxSize()
                .padding(8.dp),
            color = palette.surfaceWindow,
            border = BorderStroke(metrics.borderWidth, palette.border),
            shape = RoundedCornerShape(metrics.cornerRadius),
        ) {
            Column(modifier = Modifier.fillMaxSize()) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(palette.surfaceRaised)
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = headerTitle,
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                            color = palette.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        if (capturedAtText.isNotBlank()) {
                            Text(
                                text = stringResource(R.string.lab_screenshot_captured_at, capturedAtText),
                                style = MaterialTheme.typography.labelSmall,
                                color = palette.textMuted,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }

                    if (viewerState is StageScreenshotViewerState.Ready) {
                        Surface(
                            color = palette.surfaceSunken,
                            border = BorderStroke(metrics.borderWidth, palette.border),
                            shape = RoundedCornerShape(metrics.cornerRadius),
                        ) {
                            Text(
                                text = "${viewerState.zoom.zoomPercent}%",
                                style = MaterialTheme.typography.labelSmall,
                                color = palette.textPrimary,
                                modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                            )
                        }
                        IconButton(
                            onClick = onResetZoom,
                            modifier = Modifier.defaultMinSize(
                                minWidth = metrics.minTouchHeight,
                                minHeight = metrics.minTouchHeight,
                            ),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.RestartAlt,
                                contentDescription = stringResource(R.string.lab_screenshot_reset_zoom),
                                tint = palette.textPrimary,
                            )
                        }
                    }

                    IconButton(
                        onClick = onRefresh,
                        enabled = isOnline && viewerState !is StageScreenshotViewerState.Loading,
                        modifier = Modifier.defaultMinSize(
                            minWidth = metrics.minTouchHeight,
                            minHeight = metrics.minTouchHeight,
                        ),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Refresh,
                            contentDescription = stringResource(R.string.lab_screenshot_refresh),
                            tint = if (isOnline) palette.textPrimary else palette.textDisabled,
                        )
                    }

                    IconButton(
                        onClick = onDismiss,
                        modifier = Modifier.defaultMinSize(
                            minWidth = metrics.minTouchHeight,
                            minHeight = metrics.minTouchHeight,
                        ),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Close,
                            contentDescription = stringResource(R.string.action_close),
                            tint = palette.textPrimary,
                        )
                    }
                }
                HorizontalDivider(color = palette.border)

                Box(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .onSizeChanged { viewportSize = it },
                    contentAlignment = Alignment.Center,
                ) {
                    when (viewerState) {
                        is StageScreenshotViewerState.Loading -> {
                            Column(
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(12.dp),
                                modifier = Modifier.padding(metrics.horizontalPadding),
                            ) {
                                CircularProgressIndicator(color = palette.accent)
                                Text(
                                    text = stringResource(R.string.lab_screenshot_loading),
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = palette.textMuted,
                                    textAlign = TextAlign.Center,
                                )
                            }
                        }

                        is StageScreenshotViewerState.Error -> {
                            Column(
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(10.dp),
                                modifier = Modifier.padding(metrics.horizontalPadding),
                            ) {
                                Icon(
                                    imageVector = when {
                                        viewerState.isOffline -> Icons.Outlined.CloudOff
                                        viewerState.isSleepingStage -> Icons.Outlined.Bedtime
                                        else -> Icons.Outlined.WarningAmber
                                    },
                                    contentDescription = null,
                                    tint = if (viewerState.isOffline || viewerState.isSleepingStage) {
                                        palette.warning
                                    } else {
                                        palette.danger
                                    },
                                    modifier = Modifier.size(36.dp),
                                )
                                Text(
                                    text = viewerState.message,
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = palette.textPrimary,
                                    textAlign = TextAlign.Center,
                                )
                                FlowRow(
                                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                                ) {
                                    if (viewerState.isSleepingStage && isOnline && canWakeSleepingStage) {
                                        PqActionButton(
                                            label = stringResource(R.string.lab_action_wake),
                                            rank = ButtonRank.PRIMARY,
                                            onClick = onWakeStage,
                                        )
                                    }
                                    if (viewerState.canRetry) {
                                        PqActionButton(
                                            label = stringResource(R.string.lab_action_retry),
                                            rank = ButtonRank.PRIMARY,
                                            enabled = isOnline,
                                            icon = Icons.Outlined.Refresh,
                                            onClick = onRefresh,
                                        )
                                    }
                                    PqActionButton(
                                        label = stringResource(R.string.action_close),
                                        onClick = onDismiss,
                                    )
                                }
                            }
                        }

                        is StageScreenshotViewerState.Ready -> {
                            val capture = viewerState.capture
                            val bitmap = remember(capture.targetId, capture.capturedAtUtc, capture.imageBytes.size) {
                                runCatching {
                                    BitmapFactory.decodeByteArray(
                                        capture.imageBytes,
                                        0,
                                        capture.imageBytes.size,
                                    )?.asImageBitmap()
                                }.getOrNull()
                            }
                            if (bitmap == null) {
                                Column(
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(10.dp),
                                    modifier = Modifier.padding(metrics.horizontalPadding),
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.WarningAmber,
                                        contentDescription = null,
                                        tint = palette.danger,
                                        modifier = Modifier.size(36.dp),
                                    )
                                    Text(
                                        text = stringResource(R.string.lab_screenshot_decode_failed),
                                        style = MaterialTheme.typography.bodyMedium,
                                        color = palette.danger,
                                        textAlign = TextAlign.Center,
                                    )
                                    PqActionButton(
                                        label = stringResource(R.string.lab_action_retry),
                                        rank = ButtonRank.PRIMARY,
                                        enabled = isOnline,
                                        icon = Icons.Outlined.Refresh,
                                        onClick = onRefresh,
                                    )
                                }
                            } else {
                                Image(
                                    bitmap = bitmap,
                                    contentDescription = capture.targetName,
                                    contentScale = ContentScale.Fit,
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .pointerInput(capture.targetId, capture.capturedAtUtc) {
                                            detectTapGestures(onDoubleTap = { onDoubleTap() })
                                        }
                                        .pointerInput(capture.targetId, viewportSize) {
                                            detectTransformGestures { _, pan, zoom, _ ->
                                                onUpdateTransform(
                                                    zoom,
                                                    pan.x,
                                                    pan.y,
                                                    viewportSize.width.toFloat(),
                                                    viewportSize.height.toFloat(),
                                                )
                                            }
                                        }
                                        .graphicsLayer {
                                            scaleX = viewerState.zoom.scale
                                            scaleY = viewerState.zoom.scale
                                            translationX = viewerState.zoom.offsetX
                                            translationY = viewerState.zoom.offsetY
                                        },
                                )
                                if (viewerState.isRefreshing) {
                                    Surface(
                                        color = palette.surfaceRaised,
                                        border = BorderStroke(metrics.borderWidth, palette.border),
                                        shape = RoundedCornerShape(metrics.cornerRadius),
                                        modifier = Modifier
                                            .align(Alignment.TopCenter)
                                            .padding(top = 12.dp),
                                    ) {
                                        Row(
                                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                        ) {
                                            CircularProgressIndicator(
                                                color = palette.accent,
                                                modifier = Modifier.size(16.dp),
                                            )
                                            Text(
                                                text = stringResource(R.string.lab_screenshot_refreshing),
                                                style = MaterialTheme.typography.labelSmall,
                                                color = palette.textPrimary,
                                            )
                                        }
                                    }
                                }
                            }
                        }

                        StageScreenshotViewerState.Hidden -> Unit
                    }
                }

                if (viewerState is StageScreenshotViewerState.Ready) {
                    HorizontalDivider(color = palette.border)
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(palette.surfaceRaised)
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        FlowRow(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                            verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                        ) {
                            PqActionButton(
                                label = stringResource(R.string.lab_screenshot_zoom_out),
                                behavior = ButtonBehavior.IMMEDIATE,
                                enabled = viewerState.zoom.scale > ImageZoomMath.MIN_ZOOM + 0.01f,
                                icon = Icons.Outlined.ZoomOut,
                                onClick = {
                                    onStepZoom(false, viewportSize.width.toFloat(), viewportSize.height.toFloat())
                                },
                            )
                            PqActionButton(
                                label = stringResource(R.string.lab_screenshot_zoom_in),
                                behavior = ButtonBehavior.IMMEDIATE,
                                enabled = viewerState.zoom.scale < ImageZoomMath.MAX_ZOOM - 0.01f,
                                icon = Icons.Outlined.ZoomIn,
                                onClick = {
                                    onStepZoom(true, viewportSize.width.toFloat(), viewportSize.height.toFloat())
                                },
                            )
                            PqActionButton(
                                label = stringResource(R.string.lab_screenshot_refresh),
                                rank = ButtonRank.PRIMARY,
                                enabled = isOnline && !viewerState.isRefreshing,
                                icon = Icons.Outlined.Refresh,
                                onClick = onRefresh,
                            )
                        }
                        val capture = viewerState.capture
                        val dims = if (capture.width > 0 && capture.height > 0) {
                            "${capture.width}x${capture.height} - "
                        } else {
                            ""
                        }
                        Text(
                            text = dims + stringResource(R.string.lab_screenshot_on_demand_note),
                            style = MaterialTheme.typography.labelSmall,
                            color = palette.textMuted,
                        )
                    }
                }
            }
        }
    }
}
