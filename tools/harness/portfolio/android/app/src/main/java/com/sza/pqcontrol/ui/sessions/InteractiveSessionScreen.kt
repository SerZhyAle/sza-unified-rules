package com.sza.pqcontrol.ui.sessions

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Send
import androidx.compose.material.icons.outlined.ArrowDownward
import androidx.compose.material.icons.outlined.Build
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Clear
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.Stop
import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material.icons.outlined.Terminal
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.sessions.AttachedSessionState
import com.sza.pqcontrol.domain.sessions.InteractiveSessionPerSessionUi
import com.sza.pqcontrol.domain.sessions.RawTerminalLine
import com.sza.pqcontrol.domain.sessions.ReconnectBannerKind
import com.sza.pqcontrol.domain.sessions.RemoteSessionSpecialKey
import com.sza.pqcontrol.domain.sessions.SessionAccessGate
import com.sza.pqcontrol.domain.sessions.SessionChatItem
import com.sza.pqcontrol.domain.sessions.SessionReconnectBanner
import com.sza.pqcontrol.domain.sessions.SessionReconnectBannerResolver
import com.sza.pqcontrol.domain.sessions.SessionSpecialKeyBarOrder
import com.sza.pqcontrol.domain.sessions.SessionStopConfirmState
import com.sza.pqcontrol.domain.sessions.SessionViewMode
import com.sza.pqcontrol.domain.sessions.SessionsFeedbackTone
import com.sza.pqcontrol.domain.sessions.SessionsUiFeedback
import com.sza.pqcontrol.domain.sessions.TerminalSemanticColor
import com.sza.pqcontrol.domain.sessions.ToolCallStatus
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.text.rememberAppText
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import com.sza.pqcontrol.ui.theme.PqColorPalette
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun InteractiveSessionScreen(
    attached: AttachedSessionState,
    ui: InteractiveSessionPerSessionUi,
    connectionState: ConnectionState,
    accessGate: SessionAccessGate,
    isOnline: Boolean,
    isInlineVoiceAvailable: Boolean,
    onDetachLocalView: () -> Unit,
    onSelectViewMode: (SessionViewMode) -> Unit,
    onToggleToolCall: (String) -> Unit,
    onUserScrolledUp: (SessionViewMode) -> Unit,
    onReachedBottom: (SessionViewMode, Long, Int) -> Unit,
    onJumpToLatest: (SessionViewMode, Long, Int) -> Unit,
    onReplyDraftChange: (String) -> Unit,
    onSendReply: () -> Unit,
    onInvokeReplyVoice: () -> Unit,
    onSendQuickChip: (SessionChatItem.QuickPromptChip) -> Unit,
    onSendSpecialKey: (RemoteSessionSpecialKey) -> Unit,
    onInterruptSession: () -> Unit,
    onRequestStopSession: () -> Unit,
    onConfirmStopSession: () -> Unit,
    onCancelStopSession: () -> Unit,
    onDismissFeedback: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val appText = rememberAppText()
    val session = attached.session
    val isWaiting = session.state.isAmberWaiting || attached.waitingForInputHint
    val reconnectBanner = remember(
        appText,
        attached.syncStatus,
        ui.isCatchingUpOnResume,
        connectionState,
        attached.lastErrorNotice,
    ) {
        SessionReconnectBannerResolver.resolve(
            syncStatus = attached.syncStatus,
            isCatchingUpOnResume = ui.isCatchingUpOnResume,
            connectionState = connectionState,
            text = appText,
            lastErrorNotice = attached.lastErrorNotice,
        )
    }

    Surface(
        modifier = modifier.fillMaxSize(),
        color = palette.surfaceRaised,
        border = BorderStroke(
            width = metrics.borderWidth,
            color = if (isWaiting) palette.warning else palette.border,
        ),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        text = session.displayTitle,
                        style = MaterialTheme.typography.titleSmall,
                        color = palette.textPrimary,
                        fontWeight = FontWeight.SemiBold,
                    )
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        InteractiveMetaChip(text = session.projectKey, tint = palette.accent)
                        if (session.ticketId.isNotBlank()) {
                            InteractiveMetaChip(text = session.ticketId, tint = palette.textPrimary)
                        }
                        val runtimeText = session.runtime?.displayName(appText)
                            ?: session.runtimeLabel.takeIf { it.isNotBlank() }
                        if (!runtimeText.isNullOrBlank()) {
                            InteractiveMetaChip(text = runtimeText, tint = palette.textMuted)
                        }
                        if (isWaiting) {
                            WaitingAmberBadge(
                                text = stringResource(R.string.sessions_waiting_badge),
                                contentDesc = stringResource(R.string.sessions_waiting_badge),
                            )
                        }
                    }
                }
                PqActionButton(
                    label = stringResource(R.string.sessions_action_detach_view),
                    icon = Icons.Outlined.Close,
                    onClick = onDetachLocalView,
                )
            }

            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                PqActionButton(
                    label = stringResource(R.string.sessions_view_chat_stream),
                    behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                    isSelected = ui.viewMode == SessionViewMode.CHAT_STREAM,
                    onClick = { onSelectViewMode(SessionViewMode.CHAT_STREAM) },
                )
                PqActionButton(
                    label = stringResource(R.string.sessions_view_raw_terminal),
                    behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                    isSelected = ui.viewMode == SessionViewMode.RAW_TERMINAL,
                    icon = Icons.Outlined.Terminal,
                    onClick = { onSelectViewMode(SessionViewMode.RAW_TERMINAL) },
                )
            }

            if (reconnectBanner.kind != ReconnectBannerKind.NONE) {
                SessionReconnectBannerBar(banner = reconnectBanner)
            }

            if (accessGate is SessionAccessGate.MissingHighRiskGrant) {
                SessionAccessGateBanner(gate = accessGate)
            }

            ui.feedback?.let { feedback ->
                InteractiveFeedbackBar(feedback = feedback, onDismiss = onDismissFeedback)
            }

            Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
                when (ui.viewMode) {
                    SessionViewMode.CHAT_STREAM -> {
                        ChatStreamFeedView(
                            items = attached.chatItems,
                            lastSeq = attached.lastAppliedSeq,
                            expandedToolCallIds = ui.expandedToolCallIds,
                            autoScroll = ui.chatAutoScroll,
                            onToggleToolCall = onToggleToolCall,
                            onUserScrolledUp = { onUserScrolledUp(SessionViewMode.CHAT_STREAM) },
                            onReachedBottom = { seq, count ->
                                onReachedBottom(SessionViewMode.CHAT_STREAM, seq, count)
                            },
                            onJumpToLatest = { seq, count ->
                                onJumpToLatest(SessionViewMode.CHAT_STREAM, seq, count)
                            },
                        )
                    }

                    SessionViewMode.RAW_TERMINAL -> {
                        Column(
                            modifier = Modifier.fillMaxSize(),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            RawTerminalViewport(
                                lines = attached.rawTerminal.visibleLines,
                                droppedLineCount = attached.rawTerminal.droppedLineCount,
                                lastSeq = attached.lastAppliedSeq,
                                autoScroll = ui.rawAutoScroll,
                                onUserScrolledUp = { onUserScrolledUp(SessionViewMode.RAW_TERMINAL) },
                                onReachedBottom = { seq, count ->
                                    onReachedBottom(SessionViewMode.RAW_TERMINAL, seq, count)
                                },
                                onJumpToLatest = { seq, count ->
                                    onJumpToLatest(SessionViewMode.RAW_TERMINAL, seq, count)
                                },
                                modifier = Modifier.weight(1f).fillMaxWidth(),
                            )
                            SpecialKeyBar(
                                enabled = isOnline && !ui.isSendingInput,
                                onSendSpecialKey = onSendSpecialKey,
                            )
                        }
                    }
                }
            }

            if (attached.quickPromptChips.isNotEmpty()) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    attached.quickPromptChips.forEach { chip ->
                        PqActionButton(
                            label = chip.label,
                            behavior = ButtonBehavior.IMMEDIATE,
                            enabled = isOnline && !ui.isSendingInput,
                            onClick = { onSendQuickChip(chip) },
                        )
                    }
                }
            }

            SessionReplyBar(
                draft = ui.replyDraft,
                isOnline = isOnline,
                isSending = ui.isSendingInput,
                isStopping = ui.isStopping,
                isInlineVoiceAvailable = isInlineVoiceAvailable,
                inlineVoiceMessage = ui.inlineVoiceMessage,
                onDraftChange = onReplyDraftChange,
                onSend = onSendReply,
                onInvokeVoice = onInvokeReplyVoice,
                onInterrupt = onInterruptSession,
                onRequestStop = onRequestStopSession,
            )
        }
    }

    val confirm = ui.stopConfirm
    if (confirm is SessionStopConfirmState.AwaitingConfirm) {
        AlertDialog(
            onDismissRequest = onCancelStopSession,
            title = {
                Text(
                    text = stringResource(R.string.sessions_stop_confirm_title),
                    color = palette.textPrimary,
                )
            },
            text = {
                Text(
                    text = stringResource(R.string.sessions_stop_confirm_body, confirm.sessionTitle),
                    color = palette.textPrimary,
                )
            },
            dismissButton = {
                PqActionButton(
                    label = stringResource(R.string.action_cancel),
                    onClick = onCancelStopSession,
                )
            },
            confirmButton = {
                PqActionButton(
                    label = stringResource(R.string.sessions_stop_confirm_button),
                    rank = ButtonRank.DESTRUCTIVE,
                    icon = Icons.Outlined.Stop,
                    onClick = onConfirmStopSession,
                )
            },
            containerColor = palette.surfaceRaised,
        )
    }
}

@Composable
private fun SessionReconnectBannerBar(banner: SessionReconnectBanner) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val tint = when (banner.kind) {
        ReconnectBannerKind.AUTH_REJECTED -> palette.danger
        ReconnectBannerKind.OFFLINE_DESKTOP_ALIVE,
        ReconnectBannerKind.MISSING_GRANT,
        ReconnectBannerKind.ATTACH_FAILED,
        -> palette.warning
        ReconnectBannerKind.ATTACHING,
        ReconnectBannerKind.RECONNECTING_CATCH_UP,
        ReconnectBannerKind.RESYNC_GAP_NOTICE,
        -> palette.info
        ReconnectBannerKind.NONE -> palette.border
    }
    val icon = when (banner.kind) {
        ReconnectBannerKind.AUTH_REJECTED -> Icons.Outlined.ErrorOutline
        ReconnectBannerKind.OFFLINE_DESKTOP_ALIVE -> Icons.Outlined.CloudOff
        ReconnectBannerKind.MISSING_GRANT,
        ReconnectBannerKind.ATTACH_FAILED,
        -> Icons.Outlined.WarningAmber
        ReconnectBannerKind.RESYNC_GAP_NOTICE -> Icons.Outlined.Info
        else -> Icons.Outlined.Sync
    }

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .semantics { contentDescription = banner.message },
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, tint),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = banner.message,
                    tint = tint,
                    modifier = Modifier.size(16.dp),
                )
                Text(
                    text = banner.message,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textPrimary,
                )
            }
            if (banner.isProgressIndeterminate) {
                LinearProgressIndicator(
                    modifier = Modifier.fillMaxWidth(),
                    color = tint,
                    trackColor = palette.surfaceWindow,
                )
            }
        }
    }
}

@Composable
private fun ChatStreamFeedView(
    items: List<SessionChatItem>,
    lastSeq: Long,
    expandedToolCallIds: Set<String>,
    autoScroll: com.sza.pqcontrol.domain.sessions.InteractiveAutoScrollState,
    onToggleToolCall: (String) -> Unit,
    onUserScrolledUp: () -> Unit,
    onReachedBottom: (Long, Int) -> Unit,
    onJumpToLatest: (Long, Int) -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val listState = rememberLazyListState()
    val scope = rememberCoroutineScope()

    val renderedItems = remember(items) {
        items.filterNot { it is SessionChatItem.QuickPromptChip }
    }

    LaunchedEffect(renderedItems.size, autoScroll.isFollowingBottom) {
        if (autoScroll.isFollowingBottom && renderedItems.isNotEmpty()) {
            listState.animateScrollToItem(renderedItems.lastIndex)
        }
    }

    LaunchedEffect(listState, renderedItems.size, lastSeq) {
        snapshotFlow {
            val total = listState.layoutInfo.totalItemsCount
            val lastVisible = listState.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: -1
            val atBottom = total == 0 || lastVisible >= total - 1
            Triple(listState.isScrollInProgress, atBottom, total)
        }
            .distinctUntilChanged()
            .collect { (inProgress, atBottom, total) ->
                if (total == 0) return@collect
                if (inProgress && !atBottom) {
                    onUserScrolledUp()
                } else if (atBottom && !autoScroll.isFollowingBottom) {
                    onReachedBottom(lastSeq, items.size)
                }
            }
    }

    Column(
        modifier = Modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (renderedItems.isEmpty()) {
            Surface(
                modifier = Modifier.fillMaxWidth().weight(1f),
                color = palette.surfaceSunken,
                border = BorderStroke(metrics.borderWidth, palette.border),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Box(modifier = Modifier.fillMaxSize().padding(16.dp), contentAlignment = Alignment.Center) {
                    Text(
                        text = stringResource(R.string.sessions_chat_empty),
                        style = MaterialTheme.typography.bodyMedium,
                        color = palette.textMuted,
                    )
                }
            }
        } else {
            Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
                LazyColumn(
                    state = listState,
                    modifier = Modifier.fillMaxSize(),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    items(renderedItems, key = { it.id }) { item ->
                        when (item) {
                            is SessionChatItem.AgentMessage -> AgentMessageCard(item = item)
                            is SessionChatItem.ToolCallPill -> ToolCallPillCard(
                                item = item,
                                isExpanded = item.id in expandedToolCallIds,
                                onToggle = { onToggleToolCall(item.id) },
                            )
                            is SessionChatItem.ErrorBlock -> ErrorBlockCard(item = item)
                            is SessionChatItem.StatusNotice -> StatusNoticeRow(item = item)
                            is SessionChatItem.QuickPromptChip -> Unit
                        }
                    }
                }

                if (!autoScroll.isFollowingBottom && listState.canScrollForward) {
                    val jumpLabel = if (autoScroll.unreadCount > 0) {
                        stringResource(R.string.sessions_jump_to_latest_unread, autoScroll.unreadCount)
                    } else {
                        stringResource(R.string.sessions_jump_to_latest)
                    }
                    PqActionButton(
                        label = jumpLabel,
                        rank = ButtonRank.PRIMARY,
                        icon = Icons.Outlined.ArrowDownward,
                        onClick = {
                            onJumpToLatest(lastSeq, items.size)
                            if (renderedItems.isNotEmpty()) {
                                scope.launch { listState.animateScrollToItem(renderedItems.lastIndex) }
                            }
                        },
                        modifier = Modifier
                            .align(Alignment.BottomEnd)
                            .padding(8.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun AgentMessageCard(item: SessionChatItem.AgentMessage) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = if (item.isPromptQuestion) palette.surfaceSelected else palette.surfaceWindow,
        border = BorderStroke(
            width = metrics.borderWidth,
            color = if (item.isPromptQuestion) palette.warning else palette.border,
        ),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        SelectionContainer {
            Text(
                text = item.text,
                style = MaterialTheme.typography.bodyMedium,
                color = palette.textPrimary,
                modifier = Modifier.padding(10.dp),
            )
        }
    }
}

@Composable
private fun ToolCallPillCard(
    item: SessionChatItem.ToolCallPill,
    isExpanded: Boolean,
    onToggle: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val statusTint = when (item.status) {
        ToolCallStatus.RUNNING -> palette.info
        ToolCallStatus.COMPLETED -> palette.success
        ToolCallStatus.FAILED -> palette.danger
    }
    val statusWord = stringResource(
        when (item.status) {
            ToolCallStatus.RUNNING -> R.string.sessions_tool_status_running
            ToolCallStatus.COMPLETED -> R.string.sessions_tool_status_completed
            ToolCallStatus.FAILED -> R.string.sessions_tool_status_failed
        },
    )
    val actionHint = if (isExpanded) {
        stringResource(R.string.sessions_tool_pill_collapse)
    } else {
        stringResource(R.string.sessions_tool_pill_expand)
    }

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = metrics.minTouchHeight)
            .clickable(onClick = onToggle)
            .semantics { contentDescription = "${item.toolName} $statusWord: ${item.summary}. $actionHint" },
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, statusTint),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(
                    imageVector = Icons.Outlined.Build,
                    contentDescription = null,
                    tint = statusTint,
                    modifier = Modifier.size(16.dp),
                )
                Text(
                    text = item.toolName,
                    style = MaterialTheme.typography.labelLarge,
                    color = statusTint,
                    fontWeight = FontWeight.SemiBold,
                )
                Text(
                    text = item.summary,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                Icon(
                    imageVector = if (isExpanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                    contentDescription = actionHint,
                    tint = palette.textMuted,
                    modifier = Modifier.size(18.dp),
                )
            }
            if (isExpanded && item.details.isNotBlank()) {
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    color = palette.surfaceWindow,
                    shape = RoundedCornerShape(metrics.cornerRadius),
                ) {
                    SelectionContainer {
                        Text(
                            text = item.details,
                            style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                            color = palette.textPrimary,
                            modifier = Modifier.padding(8.dp),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ErrorBlockCard(item: SessionChatItem.ErrorBlock) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val tint = when (item.severity) {
        com.sza.pqcontrol.domain.sessions.SessionErrorSeverity.WARNING -> palette.warning
        com.sza.pqcontrol.domain.sessions.SessionErrorSeverity.ERROR -> palette.danger
    }
    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .semantics { contentDescription = "${item.title}: ${item.body}" },
        color = palette.surfaceSunken,
        border = BorderStroke(width = 2.dp, color = tint),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.Top,
        ) {
            Icon(
                imageVector = Icons.Outlined.ErrorOutline,
                contentDescription = item.title,
                tint = tint,
                modifier = Modifier.size(18.dp),
            )
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(
                    text = item.title,
                    style = MaterialTheme.typography.labelLarge,
                    color = tint,
                    fontWeight = FontWeight.SemiBold,
                )
                if (item.body.isNotBlank()) {
                    SelectionContainer {
                        Text(
                            text = item.body,
                            style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                            color = palette.textPrimary,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun StatusNoticeRow(item: SessionChatItem.StatusNotice) {
    val palette = LocalPqPalette.current
    Row(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 2.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            imageVector = Icons.Outlined.Info,
            contentDescription = null,
            tint = palette.textMuted,
            modifier = Modifier.size(14.dp),
        )
        Text(
            text = item.message,
            style = MaterialTheme.typography.labelSmall,
            color = palette.textMuted,
        )
    }
}

@Composable
private fun RawTerminalViewport(
    lines: List<RawTerminalLine>,
    droppedLineCount: Long,
    lastSeq: Long,
    autoScroll: com.sza.pqcontrol.domain.sessions.InteractiveAutoScrollState,
    onUserScrolledUp: () -> Unit,
    onReachedBottom: (Long, Int) -> Unit,
    onJumpToLatest: (Long, Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val listState = rememberLazyListState()
    val horizontalScrollState = rememberScrollState()
    val scope = rememberCoroutineScope()

    LaunchedEffect(lines.size, autoScroll.isFollowingBottom) {
        if (autoScroll.isFollowingBottom && lines.isNotEmpty()) {
            listState.animateScrollToItem(lines.lastIndex)
        }
    }

    LaunchedEffect(listState, lines.size, lastSeq) {
        snapshotFlow {
            val total = listState.layoutInfo.totalItemsCount
            val lastVisible = listState.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: -1
            val atBottom = total == 0 || lastVisible >= total - 1
            Triple(listState.isScrollInProgress, atBottom, total)
        }
            .distinctUntilChanged()
            .collect { (inProgress, atBottom, total) ->
                if (total == 0) return@collect
                if (inProgress && !atBottom) {
                    onUserScrolledUp()
                } else if (atBottom && !autoScroll.isFollowingBottom) {
                    onReachedBottom(lastSeq, lines.size)
                }
            }
    }

    Surface(
        modifier = modifier,
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Box(modifier = Modifier.fillMaxSize()) {
            Column(modifier = Modifier.fillMaxSize()) {
                if (droppedLineCount > 0L) {
                    Text(
                        text = stringResource(R.string.sessions_raw_dropped_notice, droppedLineCount),
                        style = MaterialTheme.typography.labelSmall,
                        color = palette.textMuted,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                    )
                }
                if (lines.isEmpty()) {
                    Box(modifier = Modifier.fillMaxSize().padding(16.dp), contentAlignment = Alignment.Center) {
                        Text(
                            text = stringResource(R.string.sessions_raw_empty),
                            style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                            color = palette.textMuted,
                        )
                    }
                } else {
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .horizontalScroll(horizontalScrollState),
                    ) {
                        SelectionContainer {
                            LazyColumn(
                                state = listState,
                                modifier = Modifier.fillMaxSize().padding(8.dp),
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                            ) {
                                items(lines, key = { it.lineNumber }) { line ->
                                    val annotated = remember(line, palette) {
                                        buildTerminalAnnotatedLine(line, palette)
                                    }
                                    Text(
                                        text = annotated,
                                        style = MaterialTheme.typography.bodySmall.copy(
                                            fontFamily = FontFamily.Monospace,
                                        ),
                                        softWrap = false,
                                    )
                                }
                            }
                        }
                    }
                }
            }

            if (!autoScroll.isFollowingBottom && listState.canScrollForward) {
                val jumpLabel = if (autoScroll.unreadCount > 0) {
                    stringResource(R.string.sessions_jump_to_latest_unread, autoScroll.unreadCount)
                } else {
                    stringResource(R.string.sessions_jump_to_latest)
                }
                PqActionButton(
                    label = jumpLabel,
                    rank = ButtonRank.PRIMARY,
                    icon = Icons.Outlined.ArrowDownward,
                    onClick = {
                        onJumpToLatest(lastSeq, lines.size)
                        if (lines.isNotEmpty()) {
                            scope.launch { listState.animateScrollToItem(lines.lastIndex) }
                        }
                    },
                    modifier = Modifier
                        .align(Alignment.BottomEnd)
                        .padding(8.dp),
                )
            }
        }
    }
}

private fun buildTerminalAnnotatedLine(line: RawTerminalLine, palette: PqColorPalette) =
    buildAnnotatedString {
        if (line.spans.isEmpty()) {
            withStyle(SpanStyle(color = palette.textPrimary)) {
                append(line.plainText)
            }
            return@buildAnnotatedString
        }
        line.spans.forEach { span ->
            val fg = when (span.color) {
                TerminalSemanticColor.DEFAULT -> palette.textPrimary
                TerminalSemanticColor.MUTED -> palette.textMuted
                TerminalSemanticColor.PRIMARY -> palette.textPrimary
                TerminalSemanticColor.ACCENT -> palette.accent
                TerminalSemanticColor.INFO -> palette.info
                TerminalSemanticColor.SUCCESS -> palette.success
                TerminalSemanticColor.WARNING -> palette.warning
                TerminalSemanticColor.DANGER -> palette.danger
            }
            withStyle(
                SpanStyle(
                    color = fg,
                    fontWeight = if (span.bold) FontWeight.Bold else null,
                    textDecoration = if (span.underline) TextDecoration.Underline else null,
                ),
            ) {
                append(span.text)
            }
        }
    }

@Composable
private fun SpecialKeyBar(
    enabled: Boolean,
    onSendSpecialKey: (RemoteSessionSpecialKey) -> Unit,
) {
    val metrics = LocalPqMetrics.current
    val appText = rememberAppText()
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        SessionSpecialKeyBarOrder.keys(appText).forEach { spec ->
            PqActionButton(
                label = spec.label,
                rank = if (spec.isInterruptKey) ButtonRank.DESTRUCTIVE else ButtonRank.ORDINARY,
                enabled = enabled,
                onClick = { onSendSpecialKey(spec.key) },
                modifier = Modifier.semantics { contentDescription = spec.contentDescription },
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SessionReplyBar(
    draft: String,
    isOnline: Boolean,
    isSending: Boolean,
    isStopping: Boolean,
    isInlineVoiceAvailable: Boolean,
    inlineVoiceMessage: String?,
    onDraftChange: (String) -> Unit,
    onSend: () -> Unit,
    onInvokeVoice: () -> Unit,
    onInterrupt: () -> Unit,
    onRequestStop: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        OutlinedTextField(
            value = draft,
            onValueChange = onDraftChange,
            placeholder = { Text(stringResource(R.string.sessions_reply_hint)) },
            maxLines = 3,
            enabled = !isSending,
            modifier = Modifier.fillMaxWidth(),
        )

        if (!inlineVoiceMessage.isNullOrBlank()) {
            Text(
                text = inlineVoiceMessage,
                style = MaterialTheme.typography.bodySmall,
                color = palette.warning,
            )
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            PqActionButton(
                label = if (isSending) {
                    stringResource(R.string.sessions_reply_sending)
                } else {
                    stringResource(R.string.sessions_reply_send)
                },
                rank = ButtonRank.PRIMARY,
                enabled = isOnline && !isSending && draft.isNotBlank(),
                icon = Icons.AutoMirrored.Outlined.Send,
                onClick = onSend,
            )
            if (isInlineVoiceAvailable) {
                PqActionButton(
                    label = stringResource(R.string.sessions_reply_dictate),
                    behavior = ButtonBehavior.PARAMETERIZED,
                    enabled = !isSending,
                    icon = Icons.Outlined.Mic,
                    onClick = onInvokeVoice,
                )
            }
            PqActionButton(
                label = stringResource(R.string.sessions_action_interrupt),
                enabled = isOnline && !isStopping,
                onClick = onInterrupt,
            )
            PqActionButton(
                label = stringResource(R.string.sessions_action_stop),
                rank = ButtonRank.DESTRUCTIVE,
                enabled = isOnline && !isStopping,
                icon = Icons.Outlined.Stop,
                onClick = onRequestStop,
            )
        }
    }
}

@Composable
private fun InteractiveMetaChip(
    text: String,
    tint: androidx.compose.ui.graphics.Color,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.labelSmall,
            color = tint,
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
        )
    }
}

@Composable
private fun InteractiveFeedbackBar(
    feedback: SessionsUiFeedback,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val accentColor = when (feedback.tone) {
        SessionsFeedbackTone.SUCCESS -> palette.success
        SessionsFeedbackTone.WARNING -> palette.warning
        SessionsFeedbackTone.ERROR -> palette.danger
        SessionsFeedbackTone.INFO -> palette.info
    }
    val icon = when (feedback.tone) {
        SessionsFeedbackTone.SUCCESS -> Icons.Outlined.CheckCircle
        SessionsFeedbackTone.WARNING -> Icons.Outlined.WarningAmber
        SessionsFeedbackTone.ERROR -> Icons.Outlined.ErrorOutline
        SessionsFeedbackTone.INFO -> Icons.Outlined.Info
    }
    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, accentColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = icon,
                contentDescription = feedback.message,
                tint = accentColor,
                modifier = Modifier.size(16.dp),
            )
            Text(
                text = feedback.message,
                style = MaterialTheme.typography.bodySmall,
                color = palette.textPrimary,
                modifier = Modifier.weight(1f),
            )
            IconButton(onClick = onDismiss) {
                Icon(
                    imageVector = Icons.Outlined.Clear,
                    contentDescription = stringResource(R.string.action_close),
                    tint = palette.textMuted,
                )
            }
        }
    }
}
