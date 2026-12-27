package com.sza.pqcontrol.ui.triage

import androidx.compose.ui.platform.LocalContext
import com.sza.pqcontrol.data.text.AndroidAppText
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.PrimaryScrollableTabRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.triage.DeviceTestCard
import com.sza.pqcontrol.triage.OwnerActionCard
import com.sza.pqcontrol.triage.QuizOptionCard
import com.sza.pqcontrol.triage.SharedQuizQuestionGroup
import com.sza.pqcontrol.triage.SpecApprovalCard
import com.sza.pqcontrol.triage.TriageTabKind
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TriageDeckScreen(
    state: TriageDeckUiState,
    onSelectTab: (TriageTabKind) -> Unit,
    onSelectProjectFilter: (String?) -> Unit,
    onRefresh: () -> Unit,
    onOpenSpecReader: (project: String, id: String) -> Unit,
    onRequestApprove: (SpecApprovalCard) -> Unit,
    onConfirmApprove: () -> Unit,
    onOpenRequestChanges: (SpecApprovalCard) -> Unit,
    onUpdateRequestChangesText: (String) -> Unit,
    onSubmitRequestChanges: () -> Unit,
    onOpenReject: (SpecApprovalCard) -> Unit,
    onUpdateRejectReasonText: (String) -> Unit,
    onSubmitReject: () -> Unit,
    onAnswerQuestion: (SharedQuizQuestionGroup, QuizOptionCard) -> Unit,
    onOpenOwnerActionDone: (OwnerActionCard) -> Unit,
    onUpdateOwnerActionObservedText: (String) -> Unit,
    onSubmitOwnerActionDone: () -> Unit,
    onDeferOwnerAction: (OwnerActionCard) -> Unit,
    onStartInlineDictation: () -> Unit,
    onDismissSheet: () -> Unit,
    onDismissFeedback: () -> Unit,
    onBack: (() -> Unit)? = null,
    deviceTestsContent: (@Composable (List<DeviceTestCard>) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Column(
        modifier = modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
    ) {
        TriageHeaderBar(
            isLoading = state.isLoading,
            onBack = onBack,
            onRefresh = onRefresh,
        )

        if (!state.isOnline) {
            TriageOfflineGuardBanner()
        }

        state.feedback?.let { feedback ->
            TriageFeedbackBanner(
                feedback = feedback,
                onDismiss = onDismissFeedback,
            )
        }

        if (state.availableProjects.isNotEmpty()) {
            ProjectFilterStrip(
                projects = state.availableProjects,
                selectedProject = state.selectedProject,
                onSelectProject = onSelectProjectFilter,
            )
        }

        val selectedTabIndex = state.tabBadges.indexOfFirst { it.tab == state.selectedTab }.coerceAtLeast(0)
        PrimaryScrollableTabRow(
            selectedTabIndex = selectedTabIndex,
            containerColor = palette.surfaceRaised,
            contentColor = palette.textPrimary,
            edgePadding = 4.dp,
        ) {
            state.tabBadges.forEach { badge ->
                val selected = badge.tab == state.selectedTab
                val labelText = tabLabel(badge.tab)
                val cdText = if (badge.tab == TriageTabKind.QUESTIONS && badge.secondaryCount > badge.count) {
                    stringResource(R.string.tr_tab_cd_groups, labelText, badge.count, badge.secondaryCount)
                } else {
                    "$labelText, ${badge.count}"
                }
                Tab(
                    selected = selected,
                    onClick = { onSelectTab(badge.tab) },
                    modifier = Modifier
                        .defaultMinSize(minHeight = metrics.minTouchHeight)
                        .semantics { contentDescription = cdText },
                    text = {
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(metrics.glyphGap),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = labelText,
                                color = if (selected) palette.accent else palette.textMuted,
                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                            )
                            TriageCountBadge(
                                count = badge.count,
                                isSelected = selected,
                            )
                        }
                    },
                )
            }
        }

        Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
            when (state.selectedTab) {
                TriageTabKind.APPROVALS -> ApprovalsListPane(
                    cards = state.filteredSnapshot.approvals,
                    isOnline = state.isOnline,
                    busyTargetKey = state.busyTargetKey,
                    onOpenSpecReader = onOpenSpecReader,
                    onRequestApprove = onRequestApprove,
                    onOpenRequestChanges = onOpenRequestChanges,
                    onOpenReject = onOpenReject,
                )

                TriageTabKind.QUESTIONS -> QuestionsListPane(
                    groups = state.filteredSnapshot.questions,
                    isOnline = state.isOnline,
                    busyTargetKey = state.busyTargetKey,
                    onOpenSpecReader = onOpenSpecReader,
                    onAnswerQuestion = onAnswerQuestion,
                )

                TriageTabKind.OWNER_ACTIONS -> OwnerActionsListPane(
                    cards = state.filteredSnapshot.ownerActions,
                    isOnline = state.isOnline,
                    busyTargetKey = state.busyTargetKey,
                    onOpenSpecReader = onOpenSpecReader,
                    onOpenDoneSheet = onOpenOwnerActionDone,
                    onDefer = onDeferOwnerAction,
                )

                TriageTabKind.DEVICE_TESTS -> {
                    if (deviceTestsContent != null) {
                        deviceTestsContent(state.filteredSnapshot.deviceTests)
                    } else {
                        DeviceTestsPreviewPane(
                            cards = state.filteredSnapshot.deviceTests,
                            onOpenSpecReader = onOpenSpecReader,
                        )
                    }
                }
            }
        }
    }

    when (val sheet = state.activeSheet) {
        TriageSheetState.Hidden -> Unit

        is TriageSheetState.ApproveConfirm -> ApproveConfirmBottomSheet(
            card = sheet.card,
            isOnline = state.isOnline,
            isBusy = state.busyTargetKey == sheet.card.ticketRef,
            onConfirm = onConfirmApprove,
            onDismiss = onDismissSheet,
        )

        is TriageSheetState.RequestChanges -> DictatableInputBottomSheet(
            title = stringResource(R.string.triage_request_changes_title),
            ticketLine = "${sheet.card.ticketRef} - ${sheet.card.title}",
            helperNote = stringResource(R.string.triage_request_changes_note),
            fieldLabel = stringResource(R.string.triage_action_request_changes),
            placeholder = stringResource(R.string.triage_request_changes_hint),
            text = sheet.feedbackText,
            validationError = sheet.validationError,
            dictationMessage = sheet.dictationMessage,
            submitLabel = stringResource(R.string.triage_request_changes_submit),
            submitRank = ButtonRank.PRIMARY,
            isOnline = state.isOnline,
            isBusy = state.busyTargetKey == sheet.card.ticketRef,
            onTextChange = onUpdateRequestChangesText,
            onStartDictation = onStartInlineDictation,
            onSubmit = onSubmitRequestChanges,
            onDismiss = onDismissSheet,
        )

        is TriageSheetState.RejectSpec -> DictatableInputBottomSheet(
            title = stringResource(R.string.triage_reject_title),
            ticketLine = "${sheet.card.ticketRef} - ${sheet.card.title}",
            helperNote = null,
            fieldLabel = stringResource(R.string.triage_action_reject),
            placeholder = stringResource(R.string.triage_reject_hint),
            text = sheet.reasonText,
            validationError = sheet.validationError,
            dictationMessage = sheet.dictationMessage,
            submitLabel = stringResource(R.string.triage_reject_submit),
            submitRank = ButtonRank.DESTRUCTIVE,
            isOnline = state.isOnline,
            isBusy = state.busyTargetKey == sheet.card.ticketRef,
            onTextChange = onUpdateRejectReasonText,
            onStartDictation = onStartInlineDictation,
            onSubmit = onSubmitReject,
            onDismiss = onDismissSheet,
        )

        is TriageSheetState.OwnerActionDone -> DictatableInputBottomSheet(
            title = stringResource(R.string.triage_owner_done_title),
            ticketLine = "${sheet.card.ticketRef} - ${sheet.card.title}",
            helperNote = sheet.card.primaryActionText.takeIf { it.isNotBlank() },
            fieldLabel = stringResource(R.string.triage_owner_done_label),
            placeholder = stringResource(R.string.triage_owner_done_hint),
            text = sheet.observedText,
            validationError = sheet.validationError,
            dictationMessage = sheet.dictationMessage,
            submitLabel = stringResource(R.string.triage_owner_done_submit),
            submitRank = ButtonRank.PRIMARY,
            isOnline = state.isOnline,
            isBusy = state.busyTargetKey == sheet.card.ticketRef,
            onTextChange = onUpdateOwnerActionObservedText,
            onStartDictation = onStartInlineDictation,
            onSubmit = onSubmitOwnerActionDone,
            onDismiss = onDismissSheet,
        )
    }
}

@Composable
private fun TriageHeaderBar(
    isLoading: Boolean,
    onBack: (() -> Unit)?,
    onRefresh: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(metrics.glyphGap),
            verticalAlignment = Alignment.CenterVertically,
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
                        contentDescription = stringResource(R.string.triage_action_back),
                        tint = palette.textPrimary,
                    )
                }
            }
            Text(
                text = stringResource(R.string.triage_screen_title),
                style = MaterialTheme.typography.titleLarge,
                color = palette.textPrimary,
            )
        }
        PqActionButton(
            label = stringResource(R.string.triage_action_refresh),
            icon = Icons.Outlined.Refresh,
            enabled = !isLoading,
            onClick = onRefresh,
        )
    }
}

@Composable
private fun TriageOfflineGuardBanner() {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Surface(
        modifier = Modifier.fillMaxWidth(),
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
                contentDescription = stringResource(R.string.triage_offline_required),
                tint = palette.warning,
            )
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = stringResource(R.string.triage_offline_required),
                    style = MaterialTheme.typography.labelLarge,
                    color = palette.textPrimary,
                )
                Text(
                    text = stringResource(R.string.triage_offline_banner_detail),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }
        }
    }
}

@Composable
private fun TriageFeedbackBanner(
    feedback: TriageDeckFeedback,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val borderColor = if (feedback.isError) palette.danger else palette.success

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, borderColor),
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
                onClick = onDismiss,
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

@Composable
private fun ProjectFilterStrip(
    projects: List<String>,
    selectedProject: String?,
    onSelectProject: (String?) -> Unit,
) {
    val metrics = LocalPqMetrics.current

    LazyRow(
        horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
        contentPadding = PaddingValues(vertical = 2.dp),
    ) {
        item {
            PqActionButton(
                label = stringResource(R.string.triage_filter_all),
                behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                isSelected = selectedProject == null,
                onClick = { onSelectProject(null) },
            )
        }
        items(projects, key = { it.lowercase() }) { key ->
            PqActionButton(
                label = key,
                behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                isSelected = selectedProject.equals(key, ignoreCase = true),
                onClick = { onSelectProject(key) },
            )
        }
    }
}

@Composable
private fun ApprovalsListPane(
    cards: List<SpecApprovalCard>,
    isOnline: Boolean,
    busyTargetKey: String?,
    onOpenSpecReader: (String, String) -> Unit,
    onRequestApprove: (SpecApprovalCard) -> Unit,
    onOpenRequestChanges: (SpecApprovalCard) -> Unit,
    onOpenReject: (SpecApprovalCard) -> Unit,
) {
    if (cards.isEmpty()) {
        TriageEmptyState(stringResource(R.string.triage_empty_approvals))
        return
    }
    val metrics = LocalPqMetrics.current
    LazyColumn(
        contentPadding = PaddingValues(vertical = metrics.buttonGap),
        verticalArrangement = Arrangement.spacedBy(metrics.groupGap),
    ) {
        // Individual specification approval cards only (no batch approval action).
        items(cards, key = { it.ticketRef }) { card ->
            SpecApprovalCardItem(
                card = card,
                isOnline = isOnline,
                isBusy = busyTargetKey == card.ticketRef,
                onOpenSpecReader = { onOpenSpecReader(card.repo, card.id) },
                onRequestApprove = { onRequestApprove(card) },
                onOpenRequestChanges = { onOpenRequestChanges(card) },
                onOpenReject = { onOpenReject(card) },
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SpecApprovalCardItem(
    card: SpecApprovalCard,
    isOnline: Boolean,
    isBusy: Boolean,
    onOpenSpecReader: () -> Unit,
    onRequestApprove: () -> Unit,
    onOpenRequestChanges: () -> Unit,
    onOpenReject: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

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
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable(onClick = onOpenSpecReader)
                    .semantics { role = Role.Button },
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = card.ticketRef,
                        style = MaterialTheme.typography.labelLarge,
                        color = palette.accent,
                    )
                    UnblockImpactPill(freesCount = card.freesCount)
                }
                Text(
                    text = card.title,
                    style = MaterialTheme.typography.titleMedium,
                    color = palette.textPrimary,
                )

                val hasSixLines = listOf(
                    card.whatItIs,
                    card.whoNeedsIt,
                    card.whatUserWillSee,
                    card.notIncluded,
                    card.sizeAndRisk,
                    card.openChoices,
                ).any { it.isNotBlank() }

                if (hasSixLines) {
                    SixLineRow(stringResource(R.string.triage_label_what_it_is), card.whatItIs)
                    SixLineRow(stringResource(R.string.triage_label_who_needs_it), card.whoNeedsIt)
                    SixLineRow(stringResource(R.string.triage_label_what_user_will_see), card.whatUserWillSee)
                    SixLineRow(stringResource(R.string.triage_label_not_included), card.notIncluded)
                    SixLineRow(stringResource(R.string.triage_label_size_and_risk), card.sizeAndRisk)
                    SixLineRow(stringResource(R.string.triage_label_open_choices), card.openChoices)
                } else if (card.summaryLine.isNotBlank()) {
                    Text(
                        text = card.summaryLine,
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textMuted,
                    )
                }
            }

            if (card.unblockChain.isNotEmpty()) {
                UnblockChainChips(card.unblockChain)
            }

            PqActionButton(
                label = stringResource(R.string.triage_read_full_spec),
                icon = Icons.Outlined.Description,
                rank = ButtonRank.SECONDARY,
                behavior = ButtonBehavior.CHILD_NAVIGATION,
                onClick = onOpenSpecReader,
            )

            if (!isOnline) {
                Text(
                    text = stringResource(R.string.triage_offline_required),
                    style = MaterialTheme.typography.labelMedium,
                    color = palette.warning,
                )
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            ) {
                PqActionButton(
                    label = stringResource(R.string.triage_action_approve),
                    rank = ButtonRank.PRIMARY,
                    behavior = ButtonBehavior.PARAMETERIZED,
                    enabled = isOnline && !isBusy,
                    onClick = onRequestApprove,
                )
                PqActionButton(
                    label = stringResource(R.string.triage_action_request_changes),
                    rank = ButtonRank.ORDINARY,
                    behavior = ButtonBehavior.PARAMETERIZED,
                    enabled = isOnline && !isBusy,
                    onClick = onOpenRequestChanges,
                )
                PqActionButton(
                    label = stringResource(R.string.triage_action_reject),
                    rank = ButtonRank.DESTRUCTIVE,
                    behavior = ButtonBehavior.PARAMETERIZED,
                    enabled = isOnline && !isBusy,
                    onClick = onOpenReject,
                )
            }
        }
    }
}

@Composable
private fun SixLineRow(label: String, value: String) {
    if (value.isBlank()) return
    val palette = LocalPqPalette.current
    Column(verticalArrangement = Arrangement.spacedBy(1.dp)) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = palette.textMuted,
            fontWeight = FontWeight.SemiBold,
        )
        Text(
            text = value,
            style = MaterialTheme.typography.bodySmall,
            color = palette.textPrimary,
        )
    }
}

@Composable
private fun QuestionsListPane(
    groups: List<SharedQuizQuestionGroup>,
    isOnline: Boolean,
    busyTargetKey: String?,
    onOpenSpecReader: (String, String) -> Unit,
    onAnswerQuestion: (SharedQuizQuestionGroup, QuizOptionCard) -> Unit,
) {
    if (groups.isEmpty()) {
        TriageEmptyState(stringResource(R.string.triage_empty_questions))
        return
    }
    val metrics = LocalPqMetrics.current
    LazyColumn(
        contentPadding = PaddingValues(vertical = metrics.buttonGap),
        verticalArrangement = Arrangement.spacedBy(metrics.groupGap),
    ) {
        items(groups, key = { it.shareKey.ifBlank { it.affectedTickets.joinToString(",") } }) { group ->
            val targetKey = group.shareKey.ifBlank { group.affectedTickets.firstOrNull().orEmpty() }
            SharedQuizQuestionCardItem(
                group = group,
                isOnline = isOnline,
                isBusy = busyTargetKey == targetKey,
                onOpenSpecReader = onOpenSpecReader,
                onAnswerOption = { option -> onAnswerQuestion(group, option) },
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SharedQuizQuestionCardItem(
    group: SharedQuizQuestionGroup,
    isOnline: Boolean,
    isBusy: Boolean,
    onOpenSpecReader: (String, String) -> Unit,
    onAnswerOption: (QuizOptionCard) -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val linkedRefs = group.affectedTickets.ifEmpty {
        group.items.mapNotNull { it.ticketRef.ifBlank { "${it.repo}:${it.id}" }.takeIf { r -> r != ":" } }
    }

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
                Text(
                    text = if (group.isShared || linkedRefs.size > 1) {
                        stringResource(R.string.triage_shared_question_banner, linkedRefs.size)
                    } else {
                        linkedRefs.firstOrNull().orEmpty()
                    },
                    style = MaterialTheme.typography.labelMedium,
                    color = palette.accent,
                    modifier = Modifier.weight(1f),
                )
                UnblockImpactPill(freesCount = group.freesCount)
            }

            Text(
                text = group.questionText,
                style = MaterialTheme.typography.titleMedium,
                color = palette.textPrimary,
            )

            if (linkedRefs.isNotEmpty()) {
                Text(
                    text = stringResource(R.string.triage_label_linked_tickets),
                    style = MaterialTheme.typography.labelSmall,
                    color = palette.textMuted,
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    linkedRefs.forEach { ref ->
                        val parts = ref.split(":", limit = 2)
                        val repo = parts.getOrElse(0) { "" }
                        val id = parts.getOrElse(1) { "" }
                        Surface(
                            color = palette.surfaceSunken,
                            border = BorderStroke(metrics.borderWidth, palette.border),
                            shape = RoundedCornerShape(metrics.cornerRadius),
                            modifier = Modifier
                                .defaultMinSize(minHeight = metrics.minTouchHeight)
                                .clickable(enabled = repo.isNotBlank() && id.isNotBlank()) {
                                    onOpenSpecReader(repo, id)
                                },
                        ) {
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                            ) {
                                Text(
                                    text = ref,
                                    style = MaterialTheme.typography.labelMedium,
                                    color = palette.link,
                                )
                            }
                        }
                    }
                }
            }

            if (!isOnline) {
                Text(
                    text = stringResource(R.string.triage_offline_required),
                    style = MaterialTheme.typography.labelMedium,
                    color = palette.warning,
                )
            }

            Column(verticalArrangement = Arrangement.spacedBy(metrics.buttonGap)) {
                group.options.forEach { option ->
                    QuizOptionRowCard(
                        option = option,
                        enabled = isOnline && !isBusy,
                        onClick = { onAnswerOption(option) },
                    )
                }
            }
        }
    }
}

@Composable
private fun QuizOptionRowCard(
    option: QuizOptionCard,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    val containerColor = when {
        !enabled -> palette.surfaceSunken
        option.isRecommended -> palette.surfaceSelected
        else -> palette.control
    }
    val borderColor = when {
        !enabled -> palette.border
        option.isRecommended -> palette.accent
        else -> palette.border
    }

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = metrics.minTouchHeight)
            .clickable(enabled = enabled, onClick = onClick)
            .semantics { role = Role.Button },
        color = containerColor,
        border = BorderStroke(metrics.borderWidth, borderColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = option.label.ifBlank { option.rawText },
                    style = MaterialTheme.typography.labelLarge,
                    color = if (enabled) palette.textPrimary else palette.textDisabled,
                    modifier = Modifier.weight(1f),
                )
                if (option.isRecommended) {
                    Surface(
                        color = if (enabled) palette.accent else palette.surfaceSunken,
                        shape = RoundedCornerShape(metrics.cornerRadius),
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.CheckCircle,
                                contentDescription = null,
                                tint = if (enabled) palette.accentInk else palette.textDisabled,
                                modifier = Modifier.size(14.dp),
                            )
                            Text(
                                text = stringResource(R.string.triage_badge_recommended),
                                style = MaterialTheme.typography.labelSmall,
                                color = if (enabled) palette.accentInk else palette.textDisabled,
                            )
                        }
                    }
                }
            }
            if (option.consequence.isNotBlank()) {
                Text(
                    text = option.consequence,
                    style = MaterialTheme.typography.bodySmall,
                    color = if (enabled) palette.textMuted else palette.textDisabled,
                )
            }
        }
    }
}

@Composable
private fun OwnerActionsListPane(
    cards: List<OwnerActionCard>,
    isOnline: Boolean,
    busyTargetKey: String?,
    onOpenSpecReader: (String, String) -> Unit,
    onOpenDoneSheet: (OwnerActionCard) -> Unit,
    onDefer: (OwnerActionCard) -> Unit,
) {
    if (cards.isEmpty()) {
        TriageEmptyState(stringResource(R.string.triage_empty_owner_actions))
        return
    }
    val metrics = LocalPqMetrics.current
    LazyColumn(
        contentPadding = PaddingValues(vertical = metrics.buttonGap),
        verticalArrangement = Arrangement.spacedBy(metrics.groupGap),
    ) {
        items(cards, key = { it.ticketRef }) { card ->
            OwnerActionCardItem(
                card = card,
                isOnline = isOnline,
                isBusy = busyTargetKey == card.ticketRef,
                onOpenSpecReader = { onOpenSpecReader(card.repo, card.id) },
                onOpenDoneSheet = { onOpenDoneSheet(card) },
                onDefer = { onDefer(card) },
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun OwnerActionCardItem(
    card: OwnerActionCard,
    isOnline: Boolean,
    isBusy: Boolean,
    onOpenSpecReader: () -> Unit,
    onOpenDoneSheet: () -> Unit,
    onDefer: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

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
                Row(
                    horizontalArrangement = Arrangement.spacedBy(metrics.glyphGap),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = card.ticketRef,
                        style = MaterialTheme.typography.labelLarge,
                        color = palette.accent,
                    )
                    if (card.isDeferred) {
                        Surface(
                            color = palette.surfaceSunken,
                            border = BorderStroke(metrics.borderWidth, palette.warning),
                            shape = RoundedCornerShape(metrics.cornerRadius),
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.Schedule,
                                    contentDescription = null,
                                    tint = palette.warning,
                                    modifier = Modifier.size(14.dp),
                                )
                                Text(
                                    text = stringResource(R.string.triage_badge_deferred),
                                    style = MaterialTheme.typography.labelSmall,
                                    color = palette.warning,
                                )
                            }
                        }
                    }
                }
                UnblockImpactPill(freesCount = card.freesCount)
            }

            Text(
                text = card.title,
                style = MaterialTheme.typography.titleMedium,
                color = palette.textPrimary,
            )

            if (card.primaryActionText.isNotBlank()) {
                Text(
                    text = card.primaryActionText,
                    style = MaterialTheme.typography.bodyMedium,
                    color = palette.textPrimary,
                )
            }
            card.actionTexts
                .filter { it.isNotBlank() && it != card.primaryActionText }
                .forEach { extra ->
                    Text(
                        text = "- $extra",
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textMuted,
                    )
                }

            if (card.ownerClassWhy.isNotBlank()) {
                Text(
                    text = card.ownerClassWhy,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }

            if (card.unblockChain.isNotEmpty() || card.freesCount > 0) {
                Text(
                    text = stringResource(R.string.triage_label_what_unlocks),
                    style = MaterialTheme.typography.labelSmall,
                    color = palette.textMuted,
                    fontWeight = FontWeight.SemiBold,
                )
                if (card.unblockChain.isNotEmpty()) {
                    UnblockChainChips(card.unblockChain)
                } else {
                    Text(
                        text = stringResource(R.string.triage_unblocks_count, card.freesCount),
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textPrimary,
                    )
                }
            }

            if (!isOnline) {
                Text(
                    text = stringResource(R.string.triage_offline_required),
                    style = MaterialTheme.typography.labelMedium,
                    color = palette.warning,
                )
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            ) {
                PqActionButton(
                    label = stringResource(R.string.triage_action_done),
                    rank = ButtonRank.PRIMARY,
                    behavior = ButtonBehavior.PARAMETERIZED,
                    enabled = isOnline && !isBusy,
                    onClick = onOpenDoneSheet,
                )
                PqActionButton(
                    label = stringResource(R.string.triage_action_defer),
                    rank = ButtonRank.ORDINARY,
                    behavior = ButtonBehavior.IMMEDIATE,
                    enabled = isOnline && !isBusy && !card.isDeferred,
                    onClick = onDefer,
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
private fun DeviceTestsPreviewPane(
    cards: List<DeviceTestCard>,
    onOpenSpecReader: (String, String) -> Unit,
) {
    if (cards.isEmpty()) {
        TriageEmptyState(stringResource(R.string.triage_empty_device_tests))
        return
    }
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    LazyColumn(
        contentPadding = PaddingValues(vertical = metrics.buttonGap),
        verticalArrangement = Arrangement.spacedBy(metrics.groupGap),
    ) {
        items(cards, key = { it.ticketRef }) { card ->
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
                        Text(
                            text = "${card.ticketRef} - ${card.formattedPlatformLabel(AndroidAppText(LocalContext.current))}",
                            style = MaterialTheme.typography.labelLarge,
                            color = palette.accent,
                        )
                        UnblockImpactPill(freesCount = card.freesCount)
                    }
                    Text(
                        text = card.title,
                        style = MaterialTheme.typography.titleMedium,
                        color = palette.textPrimary,
                    )
                    card.deviceChecks.forEach { check ->
                        Text(
                            text = "- $check",
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textMuted,
                        )
                    }
                    PqActionButton(
                        label = stringResource(R.string.triage_read_spec),
                        rank = ButtonRank.SECONDARY,
                        behavior = ButtonBehavior.CHILD_NAVIGATION,
                        onClick = { onOpenSpecReader(card.repo, card.id) },
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ApproveConfirmBottomSheet(
    card: SpecApprovalCard,
    isOnline: Boolean,
    isBusy: Boolean,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = palette.surfaceRaised,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = metrics.horizontalPadding, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
        ) {
            Text(
                text = stringResource(R.string.triage_confirm_approve_title),
                style = MaterialTheme.typography.titleMedium,
                color = palette.textPrimary,
            )
            Text(
                text = card.ticketRef,
                style = MaterialTheme.typography.labelLarge,
                color = palette.accent,
            )
            Text(
                text = card.title,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.SemiBold,
                color = palette.textPrimary,
            )
            Text(
                text = stringResource(R.string.triage_confirm_approve_body, card.freesCount),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textMuted,
            )
            if (!isOnline) {
                Text(
                    text = stringResource(R.string.triage_offline_required),
                    style = MaterialTheme.typography.labelMedium,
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
                    onClick = onDismiss,
                )
                PqActionButton(
                    label = stringResource(R.string.triage_confirm_approve_button),
                    rank = ButtonRank.PRIMARY,
                    enabled = isOnline && !isBusy,
                    onClick = onConfirm,
                )
            }
            Spacer(modifier = Modifier.height(8.dp))
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DictatableInputBottomSheet(
    title: String,
    ticketLine: String,
    helperNote: String?,
    fieldLabel: String,
    placeholder: String,
    text: String,
    validationError: String?,
    dictationMessage: String?,
    submitLabel: String,
    submitRank: ButtonRank,
    isOnline: Boolean,
    isBusy: Boolean,
    onTextChange: (String) -> Unit,
    onStartDictation: () -> Unit,
    onSubmit: () -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = palette.surfaceRaised,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = metrics.horizontalPadding, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium,
                color = palette.textPrimary,
            )
            Text(
                text = ticketLine,
                style = MaterialTheme.typography.bodySmall,
                color = palette.textMuted,
            )
            if (!helperNote.isNullOrBlank()) {
                Text(
                    text = helperNote,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textPrimary,
                )
            }

            OutlinedTextField(
                value = text,
                onValueChange = onTextChange,
                label = { Text(fieldLabel) },
                placeholder = { Text(placeholder) },
                isError = validationError != null,
                minLines = 3,
                maxLines = 6,
                trailingIcon = {
                    IconButton(
                        onClick = onStartDictation,
                        enabled = !isBusy,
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

            if (!validationError.isNullOrBlank()) {
                Text(
                    text = validationError,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.danger,
                )
            }
            if (!dictationMessage.isNullOrBlank()) {
                Text(
                    text = dictationMessage,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.warning,
                )
            }
            if (!isOnline) {
                Text(
                    text = stringResource(R.string.triage_offline_required),
                    style = MaterialTheme.typography.labelMedium,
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
                    onClick = onDismiss,
                )
                PqActionButton(
                    label = submitLabel,
                    rank = submitRank,
                    enabled = isOnline && !isBusy,
                    onClick = onSubmit,
                )
            }
            Spacer(modifier = Modifier.height(8.dp))
        }
    }
}

@Composable
private fun TriageCountBadge(count: Int, isSelected: Boolean) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        color = if (isSelected) palette.accent else palette.surfaceSunken,
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Text(
            text = count.toString(),
            style = MaterialTheme.typography.labelSmall,
            color = if (isSelected) palette.accentInk else palette.textMuted,
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
        )
    }
}

@Composable
private fun UnblockImpactPill(freesCount: Int) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val isHighImpact = freesCount >= 3
    Surface(
        color = if (isHighImpact) palette.surfaceSelected else palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, if (isHighImpact) palette.accent else palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Text(
            text = stringResource(R.string.triage_unblocks_count, freesCount),
            style = MaterialTheme.typography.labelSmall,
            color = palette.textPrimary,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun UnblockChainChips(chain: List<String>) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    FlowRow(
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        chain.forEach { target ->
            Surface(
                color = palette.surfaceSunken,
                border = BorderStroke(metrics.borderWidth, palette.border),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Text(
                    text = target,
                    style = MaterialTheme.typography.labelSmall,
                    color = palette.textMuted,
                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
        }
    }
}

@Composable
private fun TriageEmptyState(message: String) {
    val palette = LocalPqPalette.current
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 32.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = message,
            style = MaterialTheme.typography.bodyMedium,
            color = palette.textMuted,
        )
    }
}

@Composable
private fun tabLabel(tab: TriageTabKind): String = when (tab) {
    TriageTabKind.APPROVALS -> stringResource(R.string.triage_tab_approvals)
    TriageTabKind.QUESTIONS -> stringResource(R.string.triage_tab_questions)
    TriageTabKind.OWNER_ACTIONS -> stringResource(R.string.triage_tab_owner_actions)
    TriageTabKind.DEVICE_TESTS -> stringResource(R.string.triage_tab_device_tests)
}
