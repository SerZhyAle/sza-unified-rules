package com.sza.pqcontrol.ui.sessions

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Clear
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Terminal
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.sessions.AdaptiveSessionsLayoutResolver
import com.sza.pqcontrol.domain.sessions.AttachedSessionState
import com.sza.pqcontrol.domain.sessions.LiveDesktopSessionsProjector
import com.sza.pqcontrol.domain.sessions.LiveSessionRowModel
import com.sza.pqcontrol.domain.sessions.LiveSessionsFilter
import com.sza.pqcontrol.domain.sessions.LiveSessionsPanelState
import com.sza.pqcontrol.domain.sessions.RemoteAgentRuntime
import com.sza.pqcontrol.domain.sessions.SessionAccessGate
import com.sza.pqcontrol.domain.sessions.SessionChatItem
import com.sza.pqcontrol.domain.sessions.SessionSyncStatus
import com.sza.pqcontrol.domain.sessions.SessionWorkflowPreset
import com.sza.pqcontrol.domain.sessions.SessionsFeedbackTone
import com.sza.pqcontrol.domain.sessions.SessionsPaneMode
import com.sza.pqcontrol.domain.sessions.SessionsUiFeedback
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import com.sza.pqcontrol.ui.text.rememberAppText
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import kotlinx.coroutines.delay

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun LiveDesktopSessionsScreen(
    panelState: LiveSessionsPanelState,
    accessGate: SessionAccessGate,
    isOnline: Boolean,
    widthBucket: WindowWidthBucket,
    defaultProjectKey: String?,
    isInlineVoiceAvailable: Boolean,
    onClose: () -> Unit,
    onRefresh: () -> Unit,
    onSelectFilter: (LiveSessionsFilter) -> Unit,
    onSearchChange: (String) -> Unit,
    onAttachSession: (String) -> Unit,
    onDetachLocalView: () -> Unit,
    onOpenLauncher: (projectKey: String) -> Unit,
    onDismissLauncher: () -> Unit,
    onSelectLauncherRuntime: (RemoteAgentRuntime) -> Unit,
    onSelectLauncherPreset: (SessionWorkflowPreset) -> Unit,
    onLauncherPromptChange: (String) -> Unit,
    onInvokeLauncherVoice: () -> Unit,
    onSubmitLauncher: () -> Unit,
    onDismissFeedback: () -> Unit,
    attachedSessionContent: (@Composable (AttachedSessionState) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val appText = rememberAppText()
    val paneMode = AdaptiveSessionsLayoutResolver.resolve(widthBucket)
    val activeAttached = panelState.activeAttachedSessionId?.let { panelState.attachedSessions[it] }

    // On a phone an open session owns the screen: the list controls would squeeze its output.
    val sessionFocused = paneMode == SessionsPaneMode.STACKED_LIST &&
        activeAttached != null &&
        attachedSessionContent != null

    BackHandler(onBack = onClose)
    BackHandler(
        enabled = paneMode == SessionsPaneMode.STACKED_LIST &&
            activeAttached != null &&
            attachedSessionContent != null,
        onBack = onDetachLocalView,
    )

    var nowEpochMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(panelState.sessions.isNotEmpty()) {
        if (panelState.sessions.isNotEmpty()) {
            while (true) {
                delay(15_000L)
                nowEpochMs = System.currentTimeMillis()
            }
        }
    }

    val waitingCount = remember(panelState.sessions) {
        LiveDesktopSessionsProjector.waitingCount(panelState.sessions)
    }
    val projectedRows = remember(
        appText,
        panelState.sessions,
        panelState.filter,
        panelState.projectFilterKey,
        panelState.searchQuery,
        nowEpochMs,
        isOnline,
    ) {
        LiveDesktopSessionsProjector.project(
            sessions = panelState.sessions,
            filter = panelState.filter,
            projectFilterKey = panelState.projectFilterKey,
            searchQuery = panelState.searchQuery,
            nowEpochMs = nowEpochMs,
            isOnline = isOnline,
            text = appText,
        )
    }
    val launchProjectKey = panelState.projectFilterKey ?: defaultProjectKey

    val controlsBlock: @Composable () -> Unit = {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                PqActionButton(
                    label = stringResource(R.string.queue_action_refresh),
                    enabled = isOnline && !panelState.isRefreshing,
                    icon = Icons.Outlined.Refresh,
                    onClick = onRefresh,
                )
                if (!launchProjectKey.isNullOrBlank()) {
                    PqActionButton(
                        label = stringResource(R.string.action_start_session),
                        rank = ButtonRank.PRIMARY,
                        behavior = ButtonBehavior.PARAMETERIZED,
                        icon = Icons.Outlined.Terminal,
                        onClick = { onOpenLauncher(launchProjectKey) },
                    )
                }
            }

            if (accessGate !is SessionAccessGate.Ready) {
                SessionAccessGateBanner(gate = accessGate)
            }

            panelState.feedback?.let { feedback ->
                SessionsFeedbackBanner(feedback = feedback, onDismiss = onDismissFeedback)
            }

            OutlinedTextField(
                value = panelState.searchQuery,
                onValueChange = onSearchChange,
                placeholder = { Text(stringResource(R.string.sessions_search_hint)) },
                leadingIcon = {
                    Icon(
                        imageVector = Icons.Outlined.Search,
                        contentDescription = stringResource(R.string.sessions_search_hint),
                    )
                },
                trailingIcon = {
                    if (panelState.searchQuery.isNotEmpty()) {
                        IconButton(onClick = { onSearchChange("") }) {
                            Icon(
                                imageVector = Icons.Outlined.Clear,
                                contentDescription = stringResource(R.string.action_close),
                            )
                        }
                    }
                },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                LiveSessionsFilter.entries.forEach { filter ->
                    if (filter == LiveSessionsFilter.CURRENT_PROJECT && panelState.projectFilterKey.isNullOrBlank()) {
                        return@forEach
                    }
                    val baseLabel = stringResource(filter.labelRes)
                    val label = if (filter == LiveSessionsFilter.WAITING_ONLY && waitingCount > 0) {
                        "$baseLabel ($waitingCount)"
                    } else {
                        baseLabel
                    }
                    PqActionButton(
                        label = label,
                        behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                        isSelected = panelState.filter == filter,
                        onClick = { onSelectFilter(filter) },
                    )
                }
            }
        }
    }

    Column(
        modifier = modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (!sessionFocused) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                PqActionButton(
                    label = stringResource(R.string.triage_action_back),
                    behavior = ButtonBehavior.CHILD_NAVIGATION,
                    icon = Icons.AutoMirrored.Outlined.ArrowBack,
                    onClick = onClose,
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = stringResource(R.string.sessions_screen_title),
                        style = MaterialTheme.typography.titleMedium,
                        color = palette.textPrimary,
                    )
                    val projectFilterKey = panelState.projectFilterKey
                    if (!projectFilterKey.isNullOrBlank()) {
                        Text(
                            text = stringResource(R.string.sessions_filter_project_label, projectFilterKey),
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textMuted,
                        )
                    }
                }
                if (waitingCount > 0) {
                    WaitingAmberBadge(
                        text = stringResource(R.string.sessions_waiting_count_pill, waitingCount),
                        contentDesc = stringResource(R.string.sessions_waiting_count_a11y, waitingCount),
                    )
                }
            }
        }

        if (paneMode == SessionsPaneMode.TWO_PANE) {
            controlsBlock()
        }

        val listPane: @Composable (Modifier, (@Composable () -> Unit)?) -> Unit = { listModifier, scrollingControls ->
            LazyColumn(
                modifier = listModifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (scrollingControls != null) {
                    item(key = "controls") { scrollingControls() }
                }
                if (projectedRows.isEmpty()) {
                    item(key = "empty") {
                        Surface(
                            modifier = Modifier.fillMaxWidth(),
                            color = palette.surfaceRaised,
                            border = BorderStroke(metrics.borderWidth, palette.border),
                            shape = RoundedCornerShape(metrics.cornerRadius),
                        ) {
                            Text(
                                text = if (panelState.sessions.isEmpty()) {
                                    stringResource(R.string.sessions_empty_active)
                                } else {
                                    stringResource(R.string.sessions_empty_filtered)
                                },
                                style = MaterialTheme.typography.bodyMedium,
                                color = palette.textMuted,
                                modifier = Modifier.padding(14.dp),
                            )
                        }
                    }
                } else {
                    items(projectedRows, key = { it.session.sessionId }) { row ->
                        LiveDesktopSessionCard(
                            row = row,
                            isAttaching = panelState.attachingSessionId == row.session.sessionId,
                            isAttached = panelState.activeAttachedSessionId == row.session.sessionId,
                            onAttach = { onAttachSession(row.session.sessionId) },
                        )
                    }
                }
            }
        }

        when (paneMode) {
            SessionsPaneMode.TWO_PANE -> {
                Row(
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    listPane(Modifier.weight(0.48f).fillMaxHeight(), null)
                    Box(modifier = Modifier.weight(0.52f).fillMaxHeight()) {
                        val draft = panelState.launcherDraft
                        when {
                            draft != null -> {
                                Surface(
                                    modifier = Modifier.fillMaxSize(),
                                    color = palette.surfaceRaised,
                                    border = BorderStroke(metrics.borderWidth, palette.border),
                                    shape = RoundedCornerShape(metrics.cornerRadius),
                                ) {
                                    SelectiveSessionLauncherContent(
                                        draft = draft,
                                        accessGate = accessGate,
                                        isOnline = isOnline,
                                        isInlineVoiceAvailable = isInlineVoiceAvailable,
                                        onSelectRuntime = onSelectLauncherRuntime,
                                        onSelectPreset = onSelectLauncherPreset,
                                        onPromptChange = onLauncherPromptChange,
                                        onInvokeInlineVoice = onInvokeLauncherVoice,
                                        onSubmit = onSubmitLauncher,
                                        onDismiss = onDismissLauncher,
                                        modifier = Modifier
                                            .fillMaxSize()
                                            .verticalScroll(rememberScrollState())
                                            .padding(14.dp),
                                    )
                                }
                            }

                            activeAttached != null -> {
                                if (attachedSessionContent != null) {
                                    attachedSessionContent(activeAttached)
                                } else {
                                    AttachedSessionPreviewPane(
                                        attached = activeAttached,
                                        onDetachLocalView = onDetachLocalView,
                                    )
                                }
                            }

                            else -> {
                                Surface(
                                    modifier = Modifier.fillMaxWidth(),
                                    color = palette.surfaceRaised,
                                    border = BorderStroke(metrics.borderWidth, palette.border),
                                    shape = RoundedCornerShape(metrics.cornerRadius),
                                ) {
                                    Text(
                                        text = stringResource(R.string.sessions_two_pane_hint),
                                        style = MaterialTheme.typography.bodyMedium,
                                        color = palette.textMuted,
                                        modifier = Modifier.padding(16.dp),
                                    )
                                }
                            }
                        }
                    }
                }
            }

            SessionsPaneMode.STACKED_LIST -> {
                if (activeAttached != null && attachedSessionContent != null) {
                    Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
                        attachedSessionContent(activeAttached)
                    }
                } else {
                    if (activeAttached != null) {
                        AttachedSessionPreviewPane(
                            attached = activeAttached,
                            onDetachLocalView = onDetachLocalView,
                        )
                    }
                    listPane(Modifier.weight(1f), controlsBlock)
                }
                val draft = panelState.launcherDraft
                if (draft != null) {
                    SelectiveSessionLauncherSheet(
                        draft = draft,
                        accessGate = accessGate,
                        isOnline = isOnline,
                        isInlineVoiceAvailable = isInlineVoiceAvailable,
                        onSelectRuntime = onSelectLauncherRuntime,
                        onSelectPreset = onSelectLauncherPreset,
                        onPromptChange = onLauncherPromptChange,
                        onInvokeInlineVoice = onInvokeLauncherVoice,
                        onSubmit = onSubmitLauncher,
                        onDismiss = onDismissLauncher,
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LiveDesktopSessionCard(
    row: LiveSessionRowModel,
    isAttaching: Boolean,
    isAttached: Boolean,
    onAttach: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    val borderColor = when {
        row.isWaitingForInput -> palette.warning
        isAttached -> palette.accent
        else -> palette.border
    }
    val containerColor = when {
        isAttached -> palette.surfaceSelected
        else -> palette.surfaceRaised
    }

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .semantics { contentDescription = row.accessibleStatusCue },
        color = containerColor,
        border = BorderStroke(
            width = if (row.isWaitingForInput || isAttached) 2.dp else metrics.borderWidth,
            color = borderColor,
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
                    text = row.displayTitle,
                    style = MaterialTheme.typography.titleSmall,
                    color = palette.textPrimary,
                    fontWeight = if (row.isWaitingForInput) FontWeight.SemiBold else FontWeight.Medium,
                    modifier = Modifier.weight(1f),
                )
                Spacer(modifier = Modifier.size(6.dp))
                if (row.isWaitingForInput) {
                    WaitingAmberBadge(
                        text = stringResource(R.string.sessions_waiting_badge),
                        contentDesc = row.accessibleStatusCue,
                    )
                } else {
                    SessionMetaChip(
                        text = row.statusBadgeText,
                        tint = if (row.session.state.isActive) palette.info else palette.textMuted,
                    )
                }
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                SessionMetaChip(text = row.projectKey, tint = palette.accent)
                if (row.ticketId.isNotBlank()) {
                    SessionMetaChip(text = row.ticketId, tint = palette.textPrimary)
                }
                SessionMetaChip(text = row.runtimeLabel, tint = palette.textMuted)
                if (row.presetLabel.isNotBlank()) {
                    SessionMetaChip(text = row.presetLabel, tint = palette.textMuted)
                }
                SessionMetaChip(text = row.elapsedLabel, tint = palette.textMuted)
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End,
            ) {
                val attachLabel = when {
                    isAttaching -> stringResource(R.string.sessions_action_attaching)
                    isAttached -> stringResource(R.string.sessions_action_attached)
                    else -> stringResource(R.string.sessions_action_attach)
                }
                PqActionButton(
                    label = attachLabel,
                    rank = if (row.isWaitingForInput) ButtonRank.PRIMARY else ButtonRank.ORDINARY,
                    enabled = row.canAttach && !isAttaching,
                    icon = Icons.Outlined.PlayArrow,
                    onClick = onAttach,
                )
            }
        }
    }
}

@Composable
fun WaitingAmberBadge(
    text: String,
    contentDesc: String,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        modifier = modifier.semantics { contentDescription = contentDesc },
        color = palette.warning,
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = Icons.Outlined.WarningAmber,
                contentDescription = null,
                tint = palette.warningInk,
                modifier = Modifier.size(14.dp),
            )
            Text(
                text = text,
                style = MaterialTheme.typography.labelSmall,
                color = palette.warningInk,
                fontWeight = FontWeight.SemiBold,
            )
        }
    }
}

@Composable
private fun AttachedSessionPreviewPane(
    attached: AttachedSessionState,
    onDetachLocalView: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, palette.accent),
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
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = stringResource(R.string.sessions_attached_preview_heading),
                        style = MaterialTheme.typography.labelMedium,
                        color = palette.accent,
                    )
                    Text(
                        text = attached.session.displayTitle,
                        style = MaterialTheme.typography.titleSmall,
                        color = palette.textPrimary,
                    )
                }
                PqActionButton(
                    label = stringResource(R.string.sessions_action_detach_view),
                    icon = Icons.Outlined.Close,
                    onClick = onDetachLocalView,
                )
            }

            Text(
                text = stringResource(
                    R.string.sessions_sync_status_line,
                    sessionSyncStatusLabel(attached.syncStatus),
                    attached.lastAppliedSeq,
                ),
                style = MaterialTheme.typography.labelSmall,
                color = palette.textMuted,
            )

            val recentLines = remember(attached.chatItems, attached.rawTerminal) {
                val chatSnippets = attached.chatItems.takeLast(3).mapNotNull { item ->
                    when (item) {
                        is SessionChatItem.AgentMessage -> item.text
                        is SessionChatItem.ToolCallPill -> "${item.toolName}: ${item.summary}"
                        is SessionChatItem.ErrorBlock -> item.title
                        is SessionChatItem.StatusNotice -> item.message
                        is SessionChatItem.QuickPromptChip -> null
                    }
                }
                if (chatSnippets.isNotEmpty()) {
                    chatSnippets
                } else {
                    attached.rawTerminal.visibleLines.takeLast(3).map { it.plainText }
                }
            }
            if (recentLines.isNotEmpty()) {
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    color = palette.surfaceSunken,
                    shape = RoundedCornerShape(metrics.cornerRadius),
                ) {
                    Column(
                        modifier = Modifier.padding(8.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        recentLines.forEach { line ->
                            Text(
                                text = line,
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.textPrimary,
                            )
                        }
                    }
                }
            }

            Text(
                text = stringResource(R.string.sessions_desktop_stays_alive_note),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textMuted,
            )
        }
    }
}

@Composable
private fun sessionSyncStatusLabel(status: SessionSyncStatus): String = stringResource(
    when (status) {
        SessionSyncStatus.IDLE -> R.string.sessions_sync_idle
        SessionSyncStatus.ATTACHING -> R.string.sessions_sync_attaching
        SessionSyncStatus.LIVE -> R.string.sessions_sync_live
        SessionSyncStatus.RECONNECTING_CATCH_UP -> R.string.sessions_sync_catching_up
        SessionSyncStatus.RESYNC_GAP_DETECTED -> R.string.sessions_sync_gap
        SessionSyncStatus.OFFLINE_DESKTOP_ALIVE -> R.string.sessions_sync_offline_alive
        SessionSyncStatus.AUTH_REJECTED -> R.string.sessions_sync_auth_rejected
        SessionSyncStatus.MISSING_GRANT -> R.string.sessions_sync_missing_grant
    },
)

@Composable
private fun SessionMetaChip(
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
private fun SessionsFeedbackBanner(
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
        SessionsFeedbackTone.INFO -> Icons.Outlined.Schedule
    }
    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, accentColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = icon,
                contentDescription = feedback.message,
                tint = accentColor,
                modifier = Modifier.size(18.dp),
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
