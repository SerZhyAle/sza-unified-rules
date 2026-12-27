package com.sza.pqcontrol.ui.reader

import androidx.compose.ui.platform.LocalContext
import com.sza.pqcontrol.data.text.AndroidAppText
import android.graphics.BitmapFactory
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.GraphicEq
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.Pause
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.RestartAlt
import androidx.compose.material.icons.outlined.Warning
import androidx.compose.material.icons.outlined.ZoomIn
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.sza.pqcontrol.R
import com.sza.pqcontrol.reader.MarkdownBlock
import com.sza.pqcontrol.reader.MarkdownInlineSpan
import com.sza.pqcontrol.reader.MarkdownSpecParser
import com.sza.pqcontrol.reader.MarkdownTableAlignment
import com.sza.pqcontrol.reader.formatReaderTimestamp
import com.sza.pqcontrol.reader.ReportBadgeTone
import com.sza.pqcontrol.reader.SpecChipKind
import com.sza.pqcontrol.reader.SpecMetadataChip
import com.sza.pqcontrol.reader.TicketAttachmentDescriptor
import com.sza.pqcontrol.reader.TicketPassTimeline
import com.sza.pqcontrol.reader.TicketPassTimelineEntry
import com.sza.pqcontrol.reader.VoiceClipPlaybackState
import com.sza.pqcontrol.reader.VoicePlaybackPhase
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import kotlinx.coroutines.delay

/**
 * Comfortable read-only dark/light mobile Markdown specification reader,
 * pinch-zoom image lightbox, playback-only voice strip, and pass-history timeline.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SpecReaderScreen(
    state: SpecReaderUiState,
    voiceState: VoiceClipPlaybackState,
    onRefresh: () -> Unit,
    onOpenImage: (TicketAttachmentDescriptor) -> Unit,
    onUpdateImageTransform: (
        zoomFactor: Float,
        panDeltaX: Float,
        panDeltaY: Float,
        viewportWidthPx: Float,
        viewportHeightPx: Float,
    ) -> Unit,
    onDoubleTapImageZoom: () -> Unit,
    onResetImageZoom: () -> Unit,
    onCloseImageLightbox: () -> Unit,
    onToggleVoiceClip: (TicketAttachmentDescriptor) -> Unit,
    onSeekVoice: (Float) -> Unit,
    onPollVoiceProgress: () -> Unit,
    onReleaseMedia: () -> Unit,
    onBack: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    LaunchedEffect(voiceState.phase) {
        while (voiceState.phase == VoicePlaybackPhase.PLAYING) {
            onPollVoiceProgress()
            delay(250L)
        }
    }

    DisposableEffect(Unit) {
        onDispose { onReleaseMedia() }
    }

    Surface(
        modifier = modifier.fillMaxSize(),
        color = palette.surfaceWindow,
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            ReaderTopBar(
                title = state.parsedSpec?.title?.ifBlank { state.ticketRef }
                    ?: state.ticketRef.ifBlank { stringResource(R.string.reader_spec_title) },
                subtitle = if (state.ticketRef.isNotBlank()) state.ticketRef else null,
                onBack = onBack,
                onRefresh = onRefresh,
                isLoading = state.isLoading,
            )

            if (state.isFromCache || !state.isOnline) {
                ReaderOfflineBanner(
                    headline = stringResource(R.string.reader_offline_badge),
                    detail = state.offlineNotice ?: stringResource(R.string.reader_offline_spec_notice),
                    modifier = Modifier.padding(horizontal = metrics.horizontalPadding, vertical = metrics.buttonGap),
                )
            }

            when {
                state.isLoading && state.parsedSpec == null -> {
                    Box(
                        modifier = Modifier.fillMaxSize(),
                        contentAlignment = Alignment.Center,
                    ) {
                        CircularProgressIndicator(color = palette.accent)
                    }
                }

                state.errorMessage != null && state.parsedSpec == null -> {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(metrics.horizontalPadding),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center,
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Description,
                            contentDescription = null,
                            tint = palette.textMuted,
                            modifier = Modifier.size(36.dp),
                        )
                        Spacer(modifier = Modifier.height(metrics.buttonGap))
                        Text(
                            text = state.errorMessage,
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.textPrimary,
                            textAlign = TextAlign.Center,
                        )
                        Spacer(modifier = Modifier.height(metrics.groupGap))
                        PqActionButton(
                            label = stringResource(R.string.reader_action_refresh),
                            onClick = onRefresh,
                            rank = ButtonRank.PRIMARY,
                            icon = Icons.Outlined.Refresh,
                        )
                    }
                }

                else -> {
                    val parsed = state.parsedSpec
                    LazyColumn(
                        modifier = Modifier.fillMaxSize(),
                        contentPadding = PaddingValues(
                            horizontal = metrics.horizontalPadding,
                            vertical = metrics.buttonGap,
                        ),
                        verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    ) {
                        if (parsed != null && parsed.metadataChips.isNotEmpty()) {
                            item(key = "metadata_chips") {
                                FlowRow(
                                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                                    verticalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    for (chip in parsed.metadataChips) {
                                        SpecMetadataChipView(chip = chip)
                                    }
                                }
                            }
                        }

                        if (state.document?.updatedAtUtc?.isNotBlank() == true) {
                            item(key = "updated_stamp") {
                                Text(
                                    text = stringResource(
                                        R.string.reader_updated_at,
                                        formatReaderTimestamp(state.document.updatedAtUtc),
                                    ),
                                    style = MaterialTheme.typography.labelSmall,
                                    color = palette.textMuted,
                                )
                            }
                        }

                        if (parsed != null) {
                            items(
                                items = parsed.blocks,
                            ) { block ->
                                MarkdownBlockView(block = block)
                            }
                        }

                        if (state.imageAttachments.isNotEmpty()) {
                            item(key = "image_section_header") {
                                ReaderSectionHeader(
                                    title = stringResource(
                                        R.string.reader_section_images,
                                        state.imageAttachments.size,
                                    ),
                                )
                            }
                            items(
                                items = state.imageAttachments,
                                key = { "img_${it.name}" },
                            ) { descriptor ->
                                ImageAttachmentCard(
                                    descriptor = descriptor,
                                    isOnline = state.isOnline,
                                    onClick = { onOpenImage(descriptor) },
                                )
                            }
                        }

                        if (state.voiceAttachments.isNotEmpty()) {
                            item(key = "voice_section_header") {
                                ReaderSectionHeader(
                                    title = stringResource(
                                        R.string.reader_section_voice,
                                        state.voiceAttachments.size,
                                    ),
                                )
                            }
                            items(
                                items = state.voiceAttachments,
                                key = { "voice_${it.name}" },
                            ) { descriptor ->
                                VoiceAttachmentStripCard(
                                    descriptor = descriptor,
                                    voiceState = voiceState,
                                    isOnline = state.isOnline,
                                    onTogglePlayPause = { onToggleVoiceClip(descriptor) },
                                    onSeek = onSeekVoice,
                                )
                            }
                        }

                        val timeline = state.document?.timeline
                        if (timeline != null && (timeline.totalPasses > 0 || timeline.entries.isNotEmpty())) {
                            item(key = "timeline_section") {
                                PassHistoryTimelineSection(timeline = timeline)
                            }
                        }

                        item(key = "bottom_spacer") {
                            Spacer(modifier = Modifier.height(metrics.groupGap))
                        }
                    }
                }
            }
        }
    }

    if (state.lightbox !is ImageLightboxState.Hidden) {
        ImageLightboxDialog(
            lightbox = state.lightbox,
            onUpdateTransform = onUpdateImageTransform,
            onDoubleTap = onDoubleTapImageZoom,
            onResetZoom = onResetImageZoom,
            onDismiss = onCloseImageLightbox,
        )
    }
}

@Composable
private fun ReaderTopBar(
    title: String,
    subtitle: String?,
    onBack: (() -> Unit)?,
    onRefresh: () -> Unit,
    isLoading: Boolean,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
    ) {
        Column {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 8.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (onBack != null) {
                    IconButton(
                        onClick = onBack,
                        modifier = Modifier.defaultMinSize(
                            minWidth = metrics.minTouchHeight,
                            minHeight = metrics.minTouchHeight,
                        ),
                    ) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Outlined.ArrowBack,
                            contentDescription = stringResource(R.string.reader_action_back),
                            tint = palette.textPrimary,
                        )
                    }
                }
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = title,
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (!subtitle.isNullOrBlank() && subtitle != title) {
                        Text(
                            text = subtitle,
                            style = MaterialTheme.typography.labelSmall,
                            color = palette.textMuted,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                IconButton(
                    onClick = onRefresh,
                    enabled = !isLoading,
                    modifier = Modifier.defaultMinSize(
                        minWidth = metrics.minTouchHeight,
                        minHeight = metrics.minTouchHeight,
                    ),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Refresh,
                        contentDescription = stringResource(R.string.reader_action_refresh),
                        tint = if (isLoading) palette.textDisabled else palette.textPrimary,
                    )
                }
            }
            HorizontalDivider(color = palette.border, thickness = metrics.borderWidth)
        }
    }
}

@Composable
internal fun ReaderOfflineBanner(
    headline: String,
    detail: String,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Surface(
        modifier = modifier.fillMaxWidth(),
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, palette.warning),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = Icons.Outlined.CloudOff,
                contentDescription = headline,
                tint = palette.warning,
                modifier = Modifier.size(metrics.glyphSize),
            )
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = headline,
                    style = MaterialTheme.typography.labelLarge,
                    color = palette.textPrimary,
                )
                Text(
                    text = detail,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }
        }
    }
}

@Composable
private fun ReaderSectionHeader(title: String) {
    val palette = LocalPqPalette.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 8.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text(
            text = title,
            style = MaterialTheme.typography.titleSmall,
            fontWeight = FontWeight.SemiBold,
            color = palette.textPrimary,
        )
        HorizontalDivider(color = palette.border)
    }
}

@Composable
private fun SpecMetadataChipView(chip: SpecMetadataChip) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    val accent = when (chip.kind) {
        SpecChipKind.STATUS -> palette.info
        SpecChipKind.COMPLEXITY -> palette.accent
        SpecChipKind.CREATED -> palette.textMuted
        SpecChipKind.STAGE -> palette.success
        SpecChipKind.TRUNCATED -> palette.warning
        SpecChipKind.OTHER -> palette.border
    }

    Surface(
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, accent),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "${chip.label}:",
                style = MaterialTheme.typography.labelSmall,
                color = palette.textMuted,
                fontWeight = FontWeight.Medium,
            )
            Text(
                text = chip.value,
                style = MaterialTheme.typography.labelSmall,
                color = palette.textPrimary,
                fontWeight = FontWeight.SemiBold,
            )
        }
    }
}

@Composable
private fun MarkdownBlockView(block: MarkdownBlock) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    when (block) {
        is MarkdownBlock.Heading -> {
            val style = when (block.level) {
                1 -> MaterialTheme.typography.headlineSmall
                2 -> MaterialTheme.typography.titleLarge
                3 -> MaterialTheme.typography.titleMedium
                else -> MaterialTheme.typography.titleSmall
            }
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = if (block.level <= 2) 10.dp else 4.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text(
                    text = buildStyledText(block.spans, palette.link, palette.surfaceSunken),
                    style = style,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.textPrimary,
                )
                if (block.level <= 2) {
                    HorizontalDivider(color = palette.border)
                }
            }
        }

        is MarkdownBlock.Paragraph -> {
            Text(
                text = buildStyledText(block.spans, palette.link, palette.surfaceSunken),
                style = MaterialTheme.typography.bodyMedium,
                color = palette.textPrimary,
            )
        }

        is MarkdownBlock.BulletList -> {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                for (item in block.items) {
                    val marker = when (item.checked) {
                        true -> "[x]"
                        false -> "[ ]"
                        null -> "-"
                    }
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(start = (item.indentLevel * 14).dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Text(
                            text = marker,
                            style = MaterialTheme.typography.bodyMedium,
                            fontFamily = if (item.checked != null) FontFamily.Monospace else FontFamily.Default,
                            color = if (item.checked == true) palette.success else palette.accent,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = buildStyledText(item.spans, palette.link, palette.surfaceSunken),
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.textPrimary,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            }
        }

        is MarkdownBlock.NumberedList -> {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                for (item in block.items) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Text(
                            text = "${item.number}.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.accent,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = buildStyledText(item.spans, palette.link, palette.surfaceSunken),
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.textPrimary,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            }
        }

        is MarkdownBlock.Blockquote -> {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                color = palette.surfaceAlternate,
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Row(modifier = Modifier.height(IntrinsicSize.Min)) {
                    Box(
                        modifier = Modifier
                            .width(4.dp)
                            .fillMaxHeight()
                            .background(palette.accent),
                    )
                    Column(
                        modifier = Modifier
                            .padding(horizontal = 12.dp, vertical = 8.dp)
                            .weight(1f),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        for (line in block.lines) {
                            Text(
                                text = buildStyledText(line, palette.link, palette.surfaceSunken),
                                style = MaterialTheme.typography.bodyMedium,
                                color = palette.textMuted,
                            )
                        }
                    }
                }
            }
        }

        is MarkdownBlock.CodeBlock -> {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                color = palette.surfaceSunken,
                border = BorderStroke(metrics.borderWidth, palette.border),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Column(modifier = Modifier.fillMaxWidth()) {
                    if (block.language.isNotBlank()) {
                        Text(
                            text = block.language,
                            style = MaterialTheme.typography.labelSmall,
                            color = palette.textMuted,
                            modifier = Modifier
                                .fillMaxWidth()
                                .background(palette.surfaceRaised)
                                .padding(horizontal = 10.dp, vertical = 4.dp),
                        )
                        HorizontalDivider(color = palette.border)
                    }
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState())
                            .padding(10.dp),
                    ) {
                        Text(
                            text = block.code,
                            style = MaterialTheme.typography.bodySmall.copy(
                                fontFamily = FontFamily.Monospace,
                            ),
                            color = palette.textPrimary,
                        )
                    }
                }
            }
        }

        is MarkdownBlock.Table -> {
            MarkdownTableView(
                headers = block.headers,
                alignments = block.alignments,
                rows = block.rows,
            )
        }

        MarkdownBlock.HorizontalRule -> {
            HorizontalDivider(
                color = palette.border,
                thickness = metrics.borderWidth,
                modifier = Modifier.padding(vertical = 4.dp),
            )
        }
    }
}

@Composable
private fun MarkdownTableView(
    headers: List<String>,
    alignments: List<MarkdownTableAlignment>,
    rows: List<List<String>>,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val scrollState = rememberScrollState()

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceWindow,
        border = BorderStroke(metrics.borderWidth, palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(scrollState),
        ) {
            Row(
                modifier = Modifier
                    .background(palette.surfaceSunken)
                    .padding(vertical = 8.dp),
            ) {
                headers.forEachIndexed { index, header ->
                    val align = when (alignments.getOrNull(index)) {
                        MarkdownTableAlignment.CENTER -> TextAlign.Center
                        MarkdownTableAlignment.RIGHT -> TextAlign.End
                        else -> TextAlign.Start
                    }
                    Text(
                        text = tableCellText(header),
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.textPrimary,
                        textAlign = align,
                        modifier = Modifier
                            .width(136.dp)
                            .padding(horizontal = 10.dp),
                    )
                }
            }
            HorizontalDivider(color = palette.border)
            rows.forEachIndexed { rowIndex, row ->
                val bg = if (rowIndex % 2 == 0) palette.surfaceWindow else palette.surfaceAlternate
                Row(
                    modifier = Modifier
                        .background(bg)
                        .padding(vertical = 7.dp),
                ) {
                    headers.indices.forEach { colIndex ->
                        val cellText = row.getOrNull(colIndex).orEmpty()
                        val align = when (alignments.getOrNull(colIndex)) {
                            MarkdownTableAlignment.CENTER -> TextAlign.Center
                            MarkdownTableAlignment.RIGHT -> TextAlign.End
                            else -> TextAlign.Start
                        }
                        Text(
                            text = tableCellText(cellText),
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textPrimary,
                            textAlign = align,
                            modifier = Modifier
                                .width(136.dp)
                                .padding(horizontal = 10.dp),
                        )
                    }
                }
                if (rowIndex < rows.lastIndex) {
                    HorizontalDivider(color = palette.border)
                }
            }
        }
    }
}

@Composable
private fun tableCellText(raw: String): AnnotatedString {
    val palette = LocalPqPalette.current
    return buildStyledText(
        spans = MarkdownSpecParser.parseInline(raw),
        linkColor = palette.link,
        codeBgColor = palette.surfaceSunken,
    )
}

private fun buildStyledText(
    spans: List<MarkdownInlineSpan>,
    linkColor: Color,
    codeBgColor: Color,
): AnnotatedString = buildAnnotatedString {
    for (span in spans) {
        when (span) {
            is MarkdownInlineSpan.Plain -> append(span.text)
            is MarkdownInlineSpan.Bold -> {
                pushStyle(SpanStyle(fontWeight = FontWeight.SemiBold))
                append(span.text)
                pop()
            }

            is MarkdownInlineSpan.Italic -> {
                pushStyle(SpanStyle(fontStyle = FontStyle.Italic))
                append(span.text)
                pop()
            }

            is MarkdownInlineSpan.Code -> {
                pushStyle(
                    SpanStyle(
                        fontFamily = FontFamily.Monospace,
                        background = codeBgColor,
                    ),
                )
                append(" ${span.text} ")
                pop()
            }

            is MarkdownInlineSpan.Link -> {
                pushStyle(
                    SpanStyle(
                        color = linkColor,
                        textDecoration = TextDecoration.Underline,
                    ),
                )
                append(span.label)
                pop()
            }
        }
    }
}

@Composable
private fun ImageAttachmentCard(
    descriptor: TicketAttachmentDescriptor,
    isOnline: Boolean,
    onClick: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = metrics.minTouchHeight)
            .clickable(onClick = onClick),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(
                imageVector = Icons.Outlined.Image,
                contentDescription = null,
                tint = palette.accent,
                modifier = Modifier.size(metrics.glyphSize),
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = descriptor.name,
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.Medium,
                    color = palette.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val meta = buildString {
                    if (descriptor.sizeDisplay.isNotBlank()) append(descriptor.sizeDisplay)
                    if (!isOnline || !descriptor.canFetch) {
                        if (isNotEmpty()) append(" - ")
                        append(stringResource(R.string.reader_image_offline_hint))
                    }
                }
                if (meta.isNotBlank()) {
                    Text(
                        text = meta,
                        style = MaterialTheme.typography.labelSmall,
                        color = if (!isOnline || !descriptor.canFetch) palette.warning else palette.textMuted,
                    )
                }
            }
            Icon(
                imageVector = Icons.Outlined.ZoomIn,
                contentDescription = stringResource(R.string.reader_image_open_lightbox),
                tint = palette.textMuted,
                modifier = Modifier.size(metrics.glyphSize),
            )
        }
    }
}

@Composable
private fun ImageLightboxDialog(
    lightbox: ImageLightboxState,
    onUpdateTransform: (Float, Float, Float, Float, Float) -> Unit,
    onDoubleTap: () -> Unit,
    onResetZoom: () -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    var viewportSize by remember { mutableStateOf(IntSize.Zero) }

    val descriptor = when (lightbox) {
        is ImageLightboxState.Loading -> lightbox.descriptor
        is ImageLightboxState.Ready -> lightbox.descriptor
        is ImageLightboxState.UnavailableOffline -> lightbox.descriptor
        is ImageLightboxState.Error -> lightbox.descriptor
        ImageLightboxState.Hidden -> return
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(
            modifier = Modifier.fillMaxSize(),
            color = palette.surfaceWindow,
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
                    Text(
                        text = descriptor.name,
                        style = MaterialTheme.typography.titleSmall,
                        color = palette.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    if (lightbox is ImageLightboxState.Ready) {
                        Surface(
                            color = palette.surfaceSunken,
                            border = BorderStroke(metrics.borderWidth, palette.border),
                            shape = RoundedCornerShape(metrics.cornerRadius),
                        ) {
                            Text(
                                text = "${lightbox.zoom.zoomPercent}%",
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
                                contentDescription = stringResource(R.string.reader_image_reset_zoom),
                                tint = palette.textPrimary,
                            )
                        }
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
                            contentDescription = stringResource(R.string.reader_action_close),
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
                    when (lightbox) {
                        is ImageLightboxState.Loading -> {
                            CircularProgressIndicator(color = palette.accent)
                        }

                        is ImageLightboxState.UnavailableOffline -> {
                            Column(
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(8.dp),
                                modifier = Modifier.padding(metrics.horizontalPadding),
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.CloudOff,
                                    contentDescription = null,
                                    tint = palette.warning,
                                    modifier = Modifier.size(36.dp),
                                )
                                Text(
                                    text = lightbox.reason,
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = palette.textPrimary,
                                    textAlign = TextAlign.Center,
                                )
                            }
                        }

                        is ImageLightboxState.Error -> {
                            Column(
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(8.dp),
                                modifier = Modifier.padding(metrics.horizontalPadding),
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.Warning,
                                    contentDescription = null,
                                    tint = palette.danger,
                                    modifier = Modifier.size(36.dp),
                                )
                                Text(
                                    text = lightbox.reason,
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = palette.textPrimary,
                                    textAlign = TextAlign.Center,
                                )
                            }
                        }

                        is ImageLightboxState.Ready -> {
                            val bitmap = remember(lightbox.binary.sha256, lightbox.binary.bytes.size) {
                                runCatching {
                                    BitmapFactory.decodeByteArray(
                                        lightbox.binary.bytes,
                                        0,
                                        lightbox.binary.bytes.size,
                                    )?.asImageBitmap()
                                }.getOrNull()
                            }
                            if (bitmap == null) {
                                Text(
                                    text = stringResource(R.string.reader_image_decode_failed),
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = palette.danger,
                                )
                            } else {
                                Image(
                                    bitmap = bitmap,
                                    contentDescription = descriptor.name,
                                    contentScale = ContentScale.Fit,
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .pointerInput(descriptor.name) {
                                            detectTapGestures(onDoubleTap = { onDoubleTap() })
                                        }
                                        .pointerInput(descriptor.name, viewportSize) {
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
                                            scaleX = lightbox.zoom.scale
                                            scaleY = lightbox.zoom.scale
                                            translationX = lightbox.zoom.offsetX
                                            translationY = lightbox.zoom.offsetY
                                        },
                                )
                            }
                        }

                        ImageLightboxState.Hidden -> Unit
                    }
                }
            }
        }
    }
}

@Composable
private fun VoiceAttachmentStripCard(
    descriptor: TicketAttachmentDescriptor,
    voiceState: VoiceClipPlaybackState,
    isOnline: Boolean,
    onTogglePlayPause: () -> Unit,
    onSeek: (Float) -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    val isActiveClip = voiceState.clipName == descriptor.name
    val phase = if (isActiveClip) voiceState.phase else VoicePlaybackPhase.IDLE
    val isPlaying = phase == VoicePlaybackPhase.PLAYING
    val isLoading = phase == VoicePlaybackPhase.LOADING
    val isUnavailable = phase == VoicePlaybackPhase.UNAVAILABLE_OFFLINE || (!isOnline && !isActiveClip)
    val isError = phase == VoicePlaybackPhase.ERROR

    val borderColor = when {
        isError -> palette.danger
        isUnavailable -> palette.warning
        isPlaying -> palette.accent
        else -> palette.border
    }

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, borderColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    imageVector = Icons.Outlined.GraphicEq,
                    contentDescription = null,
                    tint = if (isPlaying) palette.accent else palette.textMuted,
                    modifier = Modifier.size(metrics.glyphSize),
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = descriptor.name,
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Medium,
                        color = palette.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (descriptor.sizeDisplay.isNotBlank()) {
                        Text(
                            text = descriptor.sizeDisplay,
                            style = MaterialTheme.typography.labelSmall,
                            color = palette.textMuted,
                        )
                    }
                }
                PqActionButton(
                    label = when {
                        isLoading -> stringResource(R.string.reader_voice_loading)
                        isPlaying -> stringResource(R.string.reader_voice_pause)
                        else -> stringResource(R.string.reader_voice_play)
                    },
                    onClick = onTogglePlayPause,
                    behavior = ButtonBehavior.TOGGLE,
                    rank = if (isPlaying) ButtonRank.PRIMARY else ButtonRank.ORDINARY,
                    enabled = !isLoading,
                    isSelected = isPlaying,
                    icon = if (isPlaying) Icons.Outlined.Pause else Icons.Outlined.PlayArrow,
                )
            }

            if (isActiveClip && (phase == VoicePlaybackPhase.PLAYING || phase == VoicePlaybackPhase.PAUSED || phase == VoicePlaybackPhase.COMPLETED)) {
                Slider(
                    value = voiceState.progressFraction,
                    onValueChange = onSeek,
                    enabled = voiceState.durationMs > 0L,
                    colors = SliderDefaults.colors(
                        thumbColor = palette.accent,
                        activeTrackColor = palette.accent,
                        inactiveTrackColor = palette.surfaceSunken,
                    ),
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = voiceState.elapsedLabel,
                        style = MaterialTheme.typography.labelSmall,
                        fontFamily = FontFamily.Monospace,
                        color = palette.textMuted,
                    )
                    Text(
                        text = voiceState.totalLabel,
                        style = MaterialTheme.typography.labelSmall,
                        fontFamily = FontFamily.Monospace,
                        color = palette.textMuted,
                    )
                }
            } else if (isUnavailable) {
                Text(
                    text = voiceState.errorMessage.takeIf { isActiveClip && !it.isNullOrBlank() }
                        ?: stringResource(R.string.reader_voice_unavailable_offline),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.warning,
                )
            } else if (isError) {
                Text(
                    text = voiceState.errorMessage ?: stringResource(R.string.reader_voice_error),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.danger,
                )
            }
        }
    }
}

@Composable
private fun PassHistoryTimelineSection(timeline: TicketPassTimeline) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        ReaderSectionHeader(
            title = stringResource(
                R.string.reader_section_timeline,
                timeline.totalPasses,
            ),
        )

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                text = stringResource(
                    R.string.reader_timeline_summary,
                    timeline.shownPasses,
                    timeline.totalPasses,
                    PassTimelineFormatter.formatDurationSeconds(AndroidAppText(LocalContext.current), timeline.totalDurationSeconds),
                ),
                style = MaterialTheme.typography.labelSmall,
                color = palette.textMuted,
            )
        }

        if (timeline.warningBadge.isNotBlank() || timeline.warningText.isNotBlank()) {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                color = palette.surfaceSunken,
                border = BorderStroke(metrics.borderWidth, palette.warning),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Row(
                    modifier = Modifier.padding(10.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Warning,
                        contentDescription = null,
                        tint = palette.warning,
                        modifier = Modifier.size(18.dp),
                    )
                    Text(
                        text = listOf(timeline.warningBadge, timeline.warningText)
                            .filter { it.isNotBlank() }
                            .joinToString(" - "),
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textPrimary,
                    )
                }
            }
        }

        timeline.entries.forEachIndexed { index, entry ->
            TimelineEntryRow(
                entry = entry,
                isLast = index == timeline.entries.lastIndex,
            )
        }
    }
}

@Composable
private fun TimelineEntryRow(
    entry: TicketPassTimelineEntry,
    isLast: Boolean,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val tone = PassTimelineFormatter.classifyOutcomeTone(entry)
    val appText = AndroidAppText(LocalContext.current)
    val badgeColor = when (tone) {
        ReportBadgeTone.DANGER -> palette.danger
        ReportBadgeTone.WARNING -> palette.warning
        ReportBadgeTone.SUCCESS -> palette.success
        ReportBadgeTone.INFO -> palette.info
        ReportBadgeTone.NEUTRAL -> palette.textMuted
    }
    val badgeInk = when (tone) {
        ReportBadgeTone.DANGER -> palette.dangerInk
        ReportBadgeTone.WARNING -> palette.warningInk
        ReportBadgeTone.SUCCESS -> palette.successInk
        ReportBadgeTone.INFO -> palette.accentInk
        ReportBadgeTone.NEUTRAL -> palette.textPrimary
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(IntrinsicSize.Min),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Column(
            modifier = Modifier
                .width(16.dp)
                .fillMaxHeight(),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Spacer(modifier = Modifier.height(6.dp))
            Box(
                modifier = Modifier
                    .size(10.dp)
                    .background(badgeColor, CircleShape),
            )
            if (!isLast) {
                Box(
                    modifier = Modifier
                        .width(2.dp)
                        .weight(1f)
                        .background(palette.border),
                )
            }
        }

        Surface(
            modifier = Modifier
                .weight(1f)
                .padding(bottom = if (isLast) 0.dp else 8.dp),
            color = palette.surfaceRaised,
            border = BorderStroke(metrics.borderWidth, palette.border),
            shape = RoundedCornerShape(metrics.cornerRadius),
        ) {
            Column(
                modifier = Modifier.padding(10.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = PassTimelineFormatter.formatAgentModel(appText, entry),
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    Spacer(modifier = Modifier.width(8.dp))
                    Surface(
                        color = badgeColor,
                        shape = RoundedCornerShape(metrics.cornerRadius),
                    ) {
                        Text(
                            text = entry.outcome.ifBlank { appText.get(if (entry.failed) R.string.rd_outcome_failed else R.string.rd_outcome_ok) },
                            style = MaterialTheme.typography.labelSmall,
                            color = badgeInk,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                }

                val transition = PassTimelineFormatter.formatTransition(entry)
                val metaParts = buildList {
                    entry.timestamp?.takeIf { it.isNotBlank() }?.let { add(formatReaderTimestamp(it)) }
                    add(PassTimelineFormatter.formatDurationSeconds(appText, entry.durationSeconds))
                    if (transition.isNotEmpty()) add(transition)
                    entry.exitCode?.let { add(appText.get(R.string.rd_exit_code, it)) }
                }
                Text(
                    text = metaParts.joinToString(" | "),
                    style = MaterialTheme.typography.labelSmall,
                    color = palette.textMuted,
                )

                if (entry.note.isNotBlank()) {
                    Text(
                        text = entry.note,
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textPrimary,
                    )
                }
            }
        }
    }
}
