package com.sza.pqcontrol.ui.reader

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Assessment
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Warning
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.PrimaryScrollableTabRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.reader.DailyWatchAlertView
import com.sza.pqcontrol.reader.MobileReportKind
import com.sza.pqcontrol.reader.NightlyFailureView
import com.sza.pqcontrol.reader.ParsedDailyWatchReport
import com.sza.pqcontrol.reader.ParsedMobileReport
import com.sza.pqcontrol.reader.ParsedNightlyReport
import com.sza.pqcontrol.reader.ParsedReleasesReport
import com.sza.pqcontrol.reader.ReportBadgeTone
import com.sza.pqcontrol.reader.ReportSourceWarning
import com.sza.pqcontrol.reader.ReportSummaryChip
import com.sza.pqcontrol.reader.ReportTableModel
import com.sza.pqcontrol.reader.formatReaderTimestamp
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette
import com.sza.pqcontrol.ui.theme.PqColorPalette

/**
 * Clean read-only dark/light mobile report reader for Daily Watch alerts,
 * Nightly failure lists, and Release summaries.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MobileReportReaderScreen(
    state: MobileReportReaderUiState,
    onSelectKind: (MobileReportKind) -> Unit,
    onRefresh: () -> Unit,
    onOpenTicket: (project: String, id: String) -> Unit,
    onBack: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    val tabs = listOf(
        MobileReportKind.DAILY_WATCH to stringResource(R.string.reader_report_tab_daily_watch),
        MobileReportKind.NIGHTLY to stringResource(R.string.reader_report_tab_nightly),
        MobileReportKind.RELEASES to stringResource(R.string.reader_report_tab_releases),
    )
    val selectedTabIndex = tabs.indexOfFirst { it.first == state.selectedKind }.coerceAtLeast(0)

    Surface(
        modifier = modifier.fillMaxSize(),
        color = palette.surfaceWindow,
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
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
                        Text(
                            text = stringResource(R.string.reader_reports_title),
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                            color = palette.textPrimary,
                            modifier = Modifier.weight(1f),
                        )
                        IconButton(
                            onClick = onRefresh,
                            enabled = !state.isLoading,
                            modifier = Modifier.defaultMinSize(
                                minWidth = metrics.minTouchHeight,
                                minHeight = metrics.minTouchHeight,
                            ),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.Refresh,
                                contentDescription = stringResource(R.string.reader_action_refresh),
                                tint = if (state.isLoading) palette.textDisabled else palette.textPrimary,
                            )
                        }
                    }

                    PrimaryScrollableTabRow(
                        selectedTabIndex = selectedTabIndex,
                        containerColor = palette.surfaceRaised,
                        contentColor = palette.accent,
                        edgePadding = 12.dp,
                    ) {
                        tabs.forEachIndexed { index, (kind, label) ->
                            Tab(
                                selected = index == selectedTabIndex,
                                onClick = { onSelectKind(kind) },
                                modifier = Modifier.defaultMinSize(minHeight = metrics.minTouchHeight),
                                text = {
                                    Text(
                                        text = label,
                                        style = MaterialTheme.typography.labelLarge,
                                        color = if (index == selectedTabIndex) palette.accent else palette.textMuted,
                                    )
                                },
                            )
                        }
                    }
                    HorizontalDivider(color = palette.border)
                }
            }

            if (state.isCurrentFromCache || !state.isOnline) {
                ReaderOfflineBanner(
                    headline = stringResource(R.string.reader_offline_badge),
                    detail = state.offlineNotice ?: stringResource(R.string.reader_offline_report_notice),
                    modifier = Modifier.padding(horizontal = metrics.horizontalPadding, vertical = metrics.buttonGap),
                )
            }

            val parsed = state.currentParsedReport
            when {
                state.isLoading && parsed == null -> {
                    Box(
                        modifier = Modifier.fillMaxSize(),
                        contentAlignment = Alignment.Center,
                    ) {
                        CircularProgressIndicator(color = palette.accent)
                    }
                }

                state.errorMessage != null && parsed == null -> {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(metrics.horizontalPadding),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center,
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Assessment,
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

                parsed is ParsedMobileReport.DailyWatch -> {
                    DailyWatchReportBody(
                        report = parsed.report,
                        onOpenTicket = onOpenTicket,
                    )
                }

                parsed is ParsedMobileReport.Nightly -> {
                    NightlyReportBody(
                        report = parsed.report,
                        onOpenTicket = onOpenTicket,
                    )
                }

                parsed is ParsedMobileReport.Releases -> {
                    ReleasesReportBody(
                        report = parsed.report,
                    )
                }

                parsed is ParsedMobileReport.Empty -> {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(metrics.horizontalPadding),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = parsed.reason,
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.textMuted,
                            textAlign = TextAlign.Center,
                        )
                    }
                }

                else -> {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(metrics.horizontalPadding),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = stringResource(R.string.reader_report_empty),
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.textMuted,
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DailyWatchReportBody(
    report: ParsedDailyWatchReport,
    onOpenTicket: (project: String, id: String) -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(metrics.horizontalPadding),
        verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
    ) {
        item(key = "dw_freshness") {
            val border = toneContainerColor(report.freshnessTone, palette)
            Surface(
                modifier = Modifier.fillMaxWidth(),
                color = palette.surfaceRaised,
                border = BorderStroke(metrics.borderWidth, border),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(
                        text = report.freshnessHeadline,
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.textPrimary,
                    )
                    if (report.evaluatedAtUtc.isNotBlank()) {
                        Text(
                            text = stringResource(R.string.reader_report_evaluated_at, formatReaderTimestamp(report.evaluatedAtUtc)),
                            style = MaterialTheme.typography.labelSmall,
                            color = palette.textMuted,
                        )
                    }
                }
            }
        }

        item(key = "dw_counts") {
            SummaryChipsRow(chips = report.summaryChips)
        }

        if (report.unreadableSources.isNotEmpty()) {
            item(key = "dw_unreadable") {
                UnreadableWarningsCard(warnings = report.unreadableSources)
            }
        }

        if (report.sections.isEmpty()) {
            item(key = "dw_empty") {
                Text(
                    text = stringResource(R.string.reader_report_no_alerts),
                    style = MaterialTheme.typography.bodyMedium,
                    color = palette.textMuted,
                )
            }
        } else {
            for (section in report.sections) {
                item(key = "dw_cat_${section.category}") {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(top = 6.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = section.category,
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                            color = palette.textPrimary,
                        )
                        ReportBadgePill(
                            text = section.count.toString(),
                            tone = section.highestTone,
                        )
                    }
                }
                items(
                    items = section.alerts,
                    key = { "dw_alert_${section.category}_${it.dedupKey}_${it.title}" },
                ) { alert ->
                    DailyWatchAlertCard(alert = alert, onOpenTicket = onOpenTicket)
                }
            }
        }

        if (report.ledgerBehind.isNotEmpty()) {
            item(key = "dw_ledger_behind") {
                BulletNoteCard(
                    title = stringResource(R.string.reader_report_ledger_behind),
                    lines = report.ledgerBehind,
                    accentColor = palette.warning,
                )
            }
        }
        if (report.recentChanges.isNotEmpty()) {
            item(key = "dw_recent_changes") {
                BulletNoteCard(
                    title = stringResource(R.string.reader_report_recent_changes),
                    lines = report.recentChanges,
                    accentColor = palette.info,
                )
            }
        }
        if (report.limits.isNotEmpty()) {
            item(key = "dw_limits") {
                BulletNoteCard(
                    title = stringResource(R.string.reader_report_limits),
                    lines = report.limits,
                    accentColor = palette.border,
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DailyWatchAlertCard(
    alert: DailyWatchAlertView,
    onOpenTicket: (project: String, id: String) -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, toneContainerColor(alert.tone, palette)),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                ReportBadgePill(text = alert.severityLabel, tone = alert.tone)
                if (alert.isNewToday) {
                    ReportBadgePill(
                        text = stringResource(R.string.reader_report_new_badge),
                        tone = ReportBadgeTone.INFO,
                    )
                }
                if (!alert.ageLabel.isNullOrBlank()) {
                    ReportBadgePill(text = alert.ageLabel, tone = ReportBadgeTone.NEUTRAL)
                }
                if (alert.repo.isNotBlank()) {
                    ReportBadgePill(text = alert.repo, tone = ReportBadgeTone.NEUTRAL)
                }
                if (alert.productChannel.isNotBlank()) {
                    ReportBadgePill(text = alert.productChannel, tone = ReportBadgeTone.NEUTRAL)
                }
            }
            Text(
                text = alert.title,
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.SemiBold,
                color = palette.textPrimary,
            )
            if (alert.detail.isNotBlank()) {
                Text(
                    text = alert.detail,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }
            if (alert.linkedTickets.isNotEmpty()) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    for (ticket in alert.linkedTickets) {
                        val ref = if (ticket.repo.isNotBlank() && ticket.id.isNotBlank()) {
                            "${ticket.repo}:${ticket.id}"
                        } else {
                            ticket.id
                        }
                        Surface(
                            color = palette.surfaceSunken,
                            border = BorderStroke(metrics.borderWidth, palette.accent),
                            shape = RoundedCornerShape(metrics.cornerRadius),
                            modifier = Modifier
                                .defaultMinSize(minHeight = metrics.minTouchHeight)
                                .clickable(enabled = ticket.repo.isNotBlank() && ticket.id.isNotBlank()) {
                                    onOpenTicket(ticket.repo, ticket.id)
                                },
                        ) {
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                            ) {
                                Text(
                                    text = ref,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = palette.link,
                                    fontWeight = FontWeight.SemiBold,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun NightlyReportBody(
    report: ParsedNightlyReport,
    onOpenTicket: (project: String, id: String) -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(metrics.horizontalPadding),
        verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
    ) {
        if (report.evaluatedAtUtc.isNotBlank()) {
            item(key = "n_eval") {
                Text(
                    text = stringResource(R.string.reader_report_evaluated_at, formatReaderTimestamp(report.evaluatedAtUtc)),
                    style = MaterialTheme.typography.labelSmall,
                    color = palette.textMuted,
                )
            }
        }

        if (report.isUnreadable) {
            item(key = "n_unreadable") {
                ReaderOfflineBanner(
                    headline = stringResource(R.string.reader_report_unreadable_title),
                    detail = report.unreadableReason.ifBlank {
                        stringResource(R.string.reader_report_empty)
                    },
                )
            }
        }

        item(key = "n_counts") {
            SummaryChipsRow(chips = report.summaryChips)
        }

        if (report.warnings.isNotEmpty()) {
            item(key = "n_warnings") {
                UnreadableWarningsCard(warnings = report.warnings)
            }
        }

        if (report.table.rows.isNotEmpty()) {
            item(key = "n_table") {
                HorizontallyScrollableReportTable(table = report.table)
            }
        }

        val attentionItems = report.items.filter { it.isRed || it.isStale || it.failures.isNotEmpty() }
        if (attentionItems.isNotEmpty()) {
            item(key = "n_failures_hdr") {
                Text(
                    text = stringResource(R.string.reader_report_nightly_failures),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.textPrimary,
                    modifier = Modifier.padding(top = 6.dp),
                )
            }
            items(
                items = attentionItems,
                key = { "n_item_${it.repo}" },
            ) { item ->
                NightlyFailureCard(item = item, onOpenTicket = onOpenTicket)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun NightlyFailureCard(
    item: NightlyFailureView,
    onOpenTicket: (project: String, id: String) -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, toneContainerColor(item.tone, palette)),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = item.repo,
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.textPrimary,
                )
                FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    ReportBadgePill(text = item.stateLabel, tone = item.tone)
                    if (!item.streakLabel.isNullOrBlank()) {
                        ReportBadgePill(text = item.streakLabel, tone = ReportBadgeTone.WARNING)
                    }
                }
            }
            if (item.statusSummary.isNotBlank()) {
                Text(
                    text = item.statusSummary,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }
            if (item.failures.isNotEmpty()) {
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    for (failure in item.failures) {
                        Text(
                            text = "- $failure",
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textPrimary,
                        )
                    }
                }
            }
            if (item.diagnostic.isNotBlank()) {
                Text(
                    text = item.diagnostic,
                    style = MaterialTheme.typography.labelSmall,
                    color = palette.textMuted,
                )
            }
            if (item.ticketId.isNotBlank() && item.repo.isNotBlank()) {
                Surface(
                    color = palette.surfaceSunken,
                    border = BorderStroke(metrics.borderWidth, palette.accent),
                    shape = RoundedCornerShape(metrics.cornerRadius),
                    modifier = Modifier
                        .defaultMinSize(minHeight = metrics.minTouchHeight)
                        .clickable { onOpenTicket(item.repo, item.ticketId) },
                ) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                    ) {
                        Text(
                            text = "${item.repo}:${item.ticketId}",
                            style = MaterialTheme.typography.labelSmall,
                            color = palette.link,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ReleasesReportBody(
    report: ParsedReleasesReport,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(metrics.horizontalPadding),
        verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
    ) {
        if (report.errorText.isNotBlank() || !report.ok) {
            item(key = "rel_err") {
                ReaderOfflineBanner(
                    headline = stringResource(R.string.reader_report_unreadable_title),
                    detail = report.errorText.ifBlank { stringResource(R.string.reader_report_empty) },
                )
            }
        }

        if (report.summary.isNotBlank() || report.readAtUtc.isNotBlank()) {
            item(key = "rel_summary") {
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    color = palette.surfaceRaised,
                    border = BorderStroke(metrics.borderWidth, palette.border),
                    shape = RoundedCornerShape(metrics.cornerRadius),
                ) {
                    Column(
                        modifier = Modifier.padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        if (report.summary.isNotBlank()) {
                            Text(
                                text = report.summary,
                                style = MaterialTheme.typography.bodyMedium,
                                color = palette.textPrimary,
                            )
                        }
                        if (report.readAtUtc.isNotBlank()) {
                            Text(
                                text = stringResource(R.string.reader_report_evaluated_at, formatReaderTimestamp(report.readAtUtc)),
                                style = MaterialTheme.typography.labelSmall,
                                color = palette.textMuted,
                            )
                        }
                    }
                }
            }
        }

        item(key = "rel_counts") {
            SummaryChipsRow(chips = report.summaryChips)
        }

        if (report.table.rows.isNotEmpty()) {
            item(key = "rel_table") {
                HorizontallyScrollableReportTable(table = report.table)
            }
        }

        val flaggedRepos = report.repoDetails.filter {
            it.unpublished.isNotEmpty() || it.warnings.isNotEmpty() || it.errorText.isNotBlank()
        }
        items(
            items = flaggedRepos,
            key = { "rel_detail_${it.key}" },
        ) { repo ->
            Surface(
                modifier = Modifier.fillMaxWidth(),
                color = palette.surfaceRaised,
                border = BorderStroke(
                    metrics.borderWidth,
                    if (repo.errorText.isNotBlank()) palette.danger else palette.warning,
                ),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(
                        text = repo.key,
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.textPrimary,
                    )
                    if (repo.errorText.isNotBlank()) {
                        Text(
                            text = repo.errorText,
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.danger,
                        )
                    }
                    for (entry in repo.unpublished) {
                        Text(
                            text = stringResource(R.string.reader_report_unpublished_prefix, entry),
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.warning,
                        )
                    }
                    for (warn in repo.warnings) {
                        Text(
                            text = "- $warn",
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textMuted,
                        )
                    }
                }
            }
        }
    }
}

@Composable
internal fun HorizontallyScrollableReportTable(
    table: ReportTableModel,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val scrollState = rememberScrollState()

    Surface(
        modifier = modifier.fillMaxWidth(),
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
                verticalAlignment = Alignment.CenterVertically,
            ) {
                table.columns.forEach { col ->
                    Text(
                        text = col.title,
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier
                            .width(col.minWidthDp.dp)
                            .padding(horizontal = 10.dp),
                    )
                }
            }
            HorizontalDivider(color = palette.border)
            table.rows.forEachIndexed { rowIndex, row ->
                val bg = if (rowIndex % 2 == 0) palette.surfaceWindow else palette.surfaceAlternate
                Row(
                    modifier = Modifier
                        .background(bg)
                        .padding(vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    table.columns.forEachIndexed { colIndex, col ->
                        val cell = row.getOrNull(colIndex)
                        Box(
                            modifier = Modifier
                                .width(col.minWidthDp.dp)
                                .padding(horizontal = 10.dp),
                        ) {
                            if (cell != null && cell.isBadge) {
                                ReportBadgePill(
                                    text = cell.text,
                                    tone = cell.tone,
                                    maxLines = Int.MAX_VALUE,
                                )
                            } else {
                                Text(
                                    text = cell?.text ?: "-",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = palette.textPrimary,
                                )
                            }
                        }
                    }
                }
                if (rowIndex < table.rows.lastIndex) {
                    HorizontalDivider(color = palette.border)
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SummaryChipsRow(chips: List<ReportSummaryChip>) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    FlowRow(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        for (chip in chips) {
            Surface(
                color = palette.surfaceRaised,
                border = BorderStroke(metrics.borderWidth, toneContainerColor(chip.tone, palette)),
                shape = RoundedCornerShape(metrics.cornerRadius),
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = chip.label,
                        style = MaterialTheme.typography.labelSmall,
                        color = palette.textMuted,
                    )
                    Text(
                        text = chip.count.toString(),
                        style = MaterialTheme.typography.labelSmall,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.textPrimary,
                    )
                }
            }
        }
    }
}

@Composable
private fun UnreadableWarningsCard(warnings: List<ReportSourceWarning>) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, palette.warning),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(
                    imageVector = Icons.Outlined.Warning,
                    contentDescription = null,
                    tint = palette.warning,
                    modifier = Modifier.size(18.dp),
                )
                Text(
                    text = stringResource(R.string.reader_report_unreadable_title),
                    style = MaterialTheme.typography.labelLarge,
                    color = palette.textPrimary,
                )
            }
            for (w in warnings) {
                val label = w.sourceName.ifBlank { w.sourceKey }
                val detail = listOf(w.status, w.reason).filter { it.isNotBlank() }.joinToString(" - ")
                Text(
                    text = if (detail.isNotBlank()) "$label: $detail" else label,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }
        }
    }
}

@Composable
private fun BulletNoteCard(
    title: String,
    lines: List<String>,
    accentColor: Color,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, accentColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.labelLarge,
                color = palette.textPrimary,
            )
            for (line in lines) {
                Text(
                    text = "- $line",
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
            }
        }
    }
}

@Composable
private fun ReportBadgePill(
    text: String,
    tone: ReportBadgeTone,
    maxLines: Int = 1,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Surface(
        color = toneContainerColor(tone, palette),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.labelSmall,
            color = toneInkColor(tone, palette),
            fontWeight = FontWeight.SemiBold,
            maxLines = maxLines,
            overflow = if (maxLines == 1) TextOverflow.Ellipsis else TextOverflow.Clip,
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
        )
    }
}

private fun toneContainerColor(tone: ReportBadgeTone, palette: PqColorPalette): Color = when (tone) {
    ReportBadgeTone.DANGER -> palette.danger
    ReportBadgeTone.WARNING -> palette.warning
    ReportBadgeTone.SUCCESS -> palette.success
    ReportBadgeTone.INFO -> palette.info
    ReportBadgeTone.NEUTRAL -> palette.surfaceSunken
}

private fun toneInkColor(tone: ReportBadgeTone, palette: PqColorPalette): Color = when (tone) {
    ReportBadgeTone.DANGER -> palette.dangerInk
    ReportBadgeTone.WARNING -> palette.warningInk
    ReportBadgeTone.SUCCESS -> palette.successInk
    ReportBadgeTone.INFO -> palette.accentInk
    ReportBadgeTone.NEUTRAL -> palette.textPrimary
}
