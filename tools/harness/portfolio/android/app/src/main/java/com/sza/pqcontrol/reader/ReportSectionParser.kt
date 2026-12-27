package com.sza.pqcontrol.reader

import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.R
import java.util.Locale

enum class ReportBadgeTone {
    NEUTRAL,
    INFO,
    SUCCESS,
    WARNING,
    DANGER,
}

data class ReportSummaryChip(
    val label: String,
    val count: Int,
    val tone: ReportBadgeTone,
)

data class ReportTableColumn(
    val title: String,
    val minWidthDp: Int = 110,
)

data class ReportTableCell(
    val text: String,
    val tone: ReportBadgeTone = ReportBadgeTone.NEUTRAL,
    val isBadge: Boolean = false,
)

data class ReportTableModel(
    val columns: List<ReportTableColumn>,
    val rows: List<List<ReportTableCell>>,
)

data class DailyWatchAlertView(
    val dedupKey: String,
    val repo: String,
    val productChannel: String,
    val title: String,
    val detail: String,
    val severityLabel: String,
    val tone: ReportBadgeTone,
    val ageLabel: String?,
    val isNewToday: Boolean,
    val sourceFeed: String,
    val linkedTickets: List<ReportLinkedTicket>,
)

data class DailyWatchCategorySection(
    val category: String,
    val count: Int,
    val highestTone: ReportBadgeTone,
    val alerts: List<DailyWatchAlertView>,
)

data class ParsedDailyWatchReport(
    val evaluatedAtUtc: String,
    val freshnessHeadline: String,
    val freshnessTone: ReportBadgeTone,
    val isOverdueOrMissing: Boolean,
    val summaryChips: List<ReportSummaryChip>,
    val sections: List<DailyWatchCategorySection>,
    val unreadableSources: List<ReportSourceWarning>,
    val ledgerBehind: List<String>,
    val recentChanges: List<String>,
    val limits: List<String>,
)

data class NightlyFailureView(
    val repo: String,
    val stateLabel: String,
    val tone: ReportBadgeTone,
    val isRed: Boolean,
    val isStale: Boolean,
    val streakLabel: String?,
    val ticketId: String,
    val statusSummary: String,
    val failures: List<String>,
    val diagnostic: String,
    val lastRunAtUtc: String?,
)

data class ParsedNightlyReport(
    val evaluatedAtUtc: String,
    val isUnreadable: Boolean,
    val unreadableReason: String,
    val summaryChips: List<ReportSummaryChip>,
    val table: ReportTableModel,
    val items: List<NightlyFailureView>,
    val warnings: List<ReportSourceWarning>,
)

data class ReleaseRepoDetailView(
    val key: String,
    val currentRelease: String,
    val lastBuild: String,
    val lastBuildAt: String,
    val unpublished: List<String>,
    val warnings: List<String>,
    val errorText: String,
)

data class ParsedReleasesReport(
    val ok: Boolean,
    val errorText: String,
    val readAtUtc: String,
    val probed: Boolean,
    val summary: String,
    val repoCount: Int,
    val summaryChips: List<ReportSummaryChip>,
    val table: ReportTableModel,
    val repoDetails: List<ReleaseRepoDetailView>,
)

sealed interface ParsedMobileReport {
    data class DailyWatch(val report: ParsedDailyWatchReport) : ParsedMobileReport
    data class Nightly(val report: ParsedNightlyReport) : ParsedMobileReport
    data class Releases(val report: ParsedReleasesReport) : ParsedMobileReport
    data class Empty(val kind: MobileReportKind, val reason: String) : ParsedMobileReport
}

/**
 * Pure-Kotlin transformer mapping CANONR-1059 structured report payloads
 * into readable dark/light mobile sections, alert badges, and horizontally-scrollable tables.
 */
object ReportSectionParser {
    fun parse(appText: AppText, document: MobileReportDocument): ParsedMobileReport = when (document.kind) {
        MobileReportKind.DAILY_WATCH -> {
            val payload = document.dailyWatch
            if (payload == null) {
                ParsedMobileReport.Empty(document.kind, appText.get(R.string.rd_report_daily_missing))
            } else {
                ParsedMobileReport.DailyWatch(parseDailyWatch(appText, payload))
            }
        }

        MobileReportKind.NIGHTLY -> {
            val payload = document.nightly
            if (payload == null) {
                ParsedMobileReport.Empty(document.kind, appText.get(R.string.rd_report_nightly_missing))
            } else {
                ParsedMobileReport.Nightly(parseNightly(appText, payload))
            }
        }

        MobileReportKind.RELEASES -> {
            val payload = document.releases
            if (payload == null) {
                ParsedMobileReport.Empty(document.kind, appText.get(R.string.rd_report_releases_missing))
            } else {
                ParsedMobileReport.Releases(parseReleases(appText, payload))
            }
        }
    }

    fun parseDailyWatch(appText: AppText, payload: DailyWatchReportPayload): ParsedDailyWatchReport {
        val freshness = payload.freshness
        val isOverdueOrMissing = freshness.isOverdue || freshness.isMissingRecord || !freshness.hasRunRecord
        val freshnessTone = when {
            freshness.isMissingRecord || !freshness.hasRunRecord -> ReportBadgeTone.WARNING
            freshness.isOverdue -> ReportBadgeTone.WARNING
            freshness.exitCode != null && freshness.exitCode != 0 -> ReportBadgeTone.DANGER
            else -> ReportBadgeTone.SUCCESS
        }
        val freshnessHeadline = when {
            freshness.summaryLine.isNotBlank() -> freshness.summaryLine.trim()
            freshness.isMissingRecord || !freshness.hasRunRecord -> appText.get(R.string.rd_daily_no_record)
            freshness.isOverdue -> {
                val hours = freshness.wholeHoursSinceFinished
                if (hours != null) appText.get(R.string.rd_daily_overdue_hours, hours) else appText.get(R.string.rd_daily_overdue)
            }

            freshness.wholeHoursSinceFinished != null -> appText.get(R.string.rd_daily_last_run, freshness.wholeHoursSinceFinished)
            else -> appText.get(R.string.rd_daily_synced)
        }

        val sections = payload.categories
            .map { category ->
                val sortedAlerts = category.alerts
                    .map { alert ->
                        val tone = severityToTone(alert.severity)
                        DailyWatchAlertView(
                            dedupKey = alert.dedupKey,
                            repo = alert.repo,
                            productChannel = alert.productChannel,
                            title = alert.title.ifBlank { alert.dedupKey.ifBlank { appText.get(R.string.rd_alert) } },
                            detail = alert.detail,
                            severityLabel = severityLabel(appText, alert.severity),
                            tone = tone,
                            ageLabel = alert.ageDays?.let { if (it <= 0) appText.get(R.string.rd_today) else appText.get(R.string.rd_days_short, it.toString()) },
                            isNewToday = alert.isNewToday,
                            sourceFeed = alert.sourceFeed,
                            linkedTickets = alert.linkedTickets,
                        )
                    }
                    .sortedWith(
                        compareByDescending<DailyWatchAlertView> { toneRank(it.tone) }
                            .thenByDescending { it.isNewToday }
                            .thenByDescending { parseAgeDays(appText, it.ageLabel) }
                            .thenBy { it.title.lowercase(Locale.US) },
                    )
                val highestTone = sortedAlerts.maxByOrNull { toneRank(it.tone) }?.tone ?: ReportBadgeTone.NEUTRAL
                DailyWatchCategorySection(
                    category = category.category.ifBlank { appText.get(R.string.rd_general) },
                    count = if (category.count > 0) category.count else sortedAlerts.size,
                    highestTone = highestTone,
                    alerts = sortedAlerts,
                )
            }
            .sortedWith(
                compareByDescending<DailyWatchCategorySection> { toneRank(it.highestTone) }
                    .thenByDescending { it.count }
                    .thenBy { it.category.lowercase(Locale.US) },
            )

        val summaryChips = listOf(
            ReportSummaryChip(appText.get(R.string.rd_total), payload.counts.totalAlerts, ReportBadgeTone.INFO),
            ReportSummaryChip(appText.get(R.string.rd_critical_count), payload.counts.critical, if (payload.counts.critical > 0) ReportBadgeTone.DANGER else ReportBadgeTone.NEUTRAL),
            ReportSummaryChip(appText.get(R.string.rd_warnings_short), payload.counts.warning, if (payload.counts.warning > 0) ReportBadgeTone.WARNING else ReportBadgeTone.NEUTRAL),
            ReportSummaryChip(appText.get(R.string.rd_info_chip), payload.counts.info, ReportBadgeTone.INFO),
            ReportSummaryChip(
                appText.get(R.string.rd_unreadable),
                maxOf(payload.counts.unreadableSources, payload.unreadableSources.size),
                if (payload.counts.unreadableSources > 0 || payload.unreadableSources.isNotEmpty()) ReportBadgeTone.WARNING else ReportBadgeTone.NEUTRAL,
            ),
        )

        return ParsedDailyWatchReport(
            evaluatedAtUtc = payload.evaluatedAtUtc,
            freshnessHeadline = freshnessHeadline,
            freshnessTone = freshnessTone,
            isOverdueOrMissing = isOverdueOrMissing,
            summaryChips = summaryChips,
            sections = sections,
            unreadableSources = payload.unreadableSources,
            ledgerBehind = payload.ledgerBehind,
            recentChanges = payload.recentChanges,
            limits = payload.limits,
        )
    }

    fun parseNightly(appText: AppText, payload: NightlyReportPayload): ParsedNightlyReport {
        val items = payload.rows
            .map { row ->
                val stateNorm = row.state.trim().lowercase(Locale.US)
                val isRed = row.isLastResultRed || stateNorm == "red" || stateNorm == "fail" || stateNorm == "failed"
                val tone = when {
                    isRed -> ReportBadgeTone.DANGER
                    row.isStale || stateNorm == "stale" -> ReportBadgeTone.WARNING
                    stateNorm == "running" -> ReportBadgeTone.INFO
                    stateNorm == "green" || stateNorm == "ok" || stateNorm == "pass" -> ReportBadgeTone.SUCCESS
                    else -> ReportBadgeTone.NEUTRAL
                }
                val stateLabel = when {
                    stateNorm == "red" || stateNorm == "fail" || stateNorm == "failed" -> appText.get(R.string.rd_state_red)
                    stateNorm == "stale" -> appText.get(R.string.rd_state_stale)
                    stateNorm == "running" -> appText.get(R.string.rd_state_running)
                    stateNorm == "green" || stateNorm == "ok" || stateNorm == "pass" -> appText.get(R.string.rd_state_green)
                    row.state.isNotBlank() -> row.state.uppercase(Locale.US)
                    isRed -> appText.get(R.string.rd_state_red)
                    row.isStale -> appText.get(R.string.rd_state_stale)
                    else -> appText.get(R.string.rd_state_unknown)
                }
                val streakLabel = row.redStreakHours?.takeIf { it > 0.0 }?.let { hours ->
                    if (hours >= 24.0) {
                        appText.get(R.string.rd_days_short, String.format(Locale.US, "%.1f", hours / 24.0))
                    } else {
                        appText.get(R.string.rd_hours_short, String.format(Locale.US, "%.1f", hours))
                    }
                }
                NightlyFailureView(
                    repo = row.repo,
                    stateLabel = stateLabel,
                    tone = tone,
                    isRed = isRed,
                    isStale = row.isStale,
                    streakLabel = streakLabel,
                    ticketId = row.ticketId,
                    statusSummary = row.statusSummary,
                    failures = row.failures,
                    diagnostic = row.diagnostic,
                    lastRunAtUtc = row.lastRunAtUtc,
                )
            }
            .sortedWith(
                compareByDescending<NightlyFailureView> { it.isRed }
                    .thenByDescending { it.isStale }
                    .thenByDescending { streakHoursSortValue(appText, it.streakLabel) }
                    .thenBy { it.repo.lowercase(Locale.US) },
            )

        val columns = listOf(
            ReportTableColumn(appText.get(R.string.rd_col_project), minWidthDp = 120),
            ReportTableColumn(appText.get(R.string.rd_col_status), minWidthDp = 88),
            ReportTableColumn(appText.get(R.string.rd_col_streak), minWidthDp = 76),
            ReportTableColumn(appText.get(R.string.rd_col_failures), minWidthDp = 84),
            ReportTableColumn(appText.get(R.string.rd_col_summary), minWidthDp = 220),
        )
        val tableRows = items.map { item ->
            listOf(
                ReportTableCell(item.repo.ifBlank { "-" }),
                ReportTableCell(item.stateLabel, tone = item.tone, isBadge = true),
                ReportTableCell(item.streakLabel ?: "-"),
                ReportTableCell(
                    text = item.failures.size.toString(),
                    tone = if (item.failures.isNotEmpty()) ReportBadgeTone.DANGER else ReportBadgeTone.NEUTRAL,
                    isBadge = item.failures.isNotEmpty(),
                ),
                ReportTableCell(item.statusSummary.ifBlank { item.diagnostic.ifBlank { "-" } }),
            )
        }

        val summaryChips = listOf(
            ReportSummaryChip(appText.get(R.string.rd_total), payload.counts.total, ReportBadgeTone.INFO),
            ReportSummaryChip(appText.get(R.string.rd_red_count), payload.counts.red, if (payload.counts.red > 0) ReportBadgeTone.DANGER else ReportBadgeTone.NEUTRAL),
            ReportSummaryChip(appText.get(R.string.rd_stale_count), payload.counts.stale, if (payload.counts.stale > 0) ReportBadgeTone.WARNING else ReportBadgeTone.NEUTRAL),
            ReportSummaryChip(appText.get(R.string.rd_green_count), payload.counts.green, ReportBadgeTone.SUCCESS),
            ReportSummaryChip(appText.get(R.string.rd_running_count), payload.counts.running, ReportBadgeTone.INFO),
            ReportSummaryChip(appText.get(R.string.rd_warnings_short), payload.counts.warnings, if (payload.counts.warnings > 0) ReportBadgeTone.WARNING else ReportBadgeTone.NEUTRAL),
        )

        return ParsedNightlyReport(
            evaluatedAtUtc = payload.evaluatedAtUtc,
            isUnreadable = payload.isUnreadable,
            unreadableReason = payload.unreadableReason,
            summaryChips = summaryChips,
            table = ReportTableModel(columns = columns, rows = tableRows),
            items = items,
            warnings = payload.warnings,
        )
    }

    fun parseReleases(appText: AppText, payload: ReleasesReportPayload): ParsedReleasesReport {
        val channelKinds = linkedSetOf<String>()
        for (repo in payload.repos) {
            for (cell in repo.channels) {
                if (cell.kind.isNotBlank()) {
                    channelKinds.add(cell.kind.trim())
                }
            }
        }
        val orderedChannels = channelKinds.toList()

        val columns = buildList {
            add(ReportTableColumn(appText.get(R.string.rd_col_project), minWidthDp = 120))
            add(ReportTableColumn(appText.get(R.string.rd_col_current), minWidthDp = 104))
            add(ReportTableColumn(appText.get(R.string.rd_col_last_build), minWidthDp = 112))
            for (kind in orderedChannels) {
                add(ReportTableColumn(kind, minWidthDp = 128))
            }
        }

        var warningRepoCount = 0
        var errorRepoCount = 0
        var unpublishedCount = 0

        val sortedRepos = payload.repos.sortedWith(
            compareByDescending<ReleaseRepoSummary> { it.errorText.isNotBlank() }
                .thenByDescending { it.warnings.isNotEmpty() || it.unpublished.isNotEmpty() }
                .thenBy { it.key.lowercase(Locale.US) },
        )

        val rows = sortedRepos.map { repo ->
            if (repo.errorText.isNotBlank()) errorRepoCount++
            if (repo.warnings.isNotEmpty()) warningRepoCount++
            unpublishedCount += repo.unpublished.size

            val cellMap = repo.channels.associateBy { it.kind.trim().lowercase(Locale.US) }
            buildList {
                add(
                    ReportTableCell(
                        text = repo.key.ifBlank { "-" },
                        tone = if (repo.errorText.isNotBlank()) ReportBadgeTone.DANGER else ReportBadgeTone.NEUTRAL,
                    ),
                )
                add(ReportTableCell(repo.currentRelease.ifBlank { "-" }))
                add(ReportTableCell(repo.lastBuild.ifBlank { "-" }))
                for (kind in orderedChannels) {
                    val cell = cellMap[kind.lowercase(Locale.US)]
                    if (cell == null) {
                        add(ReportTableCell("-"))
                    } else {
                        val tone = when {
                            cell.severity >= 2 -> ReportBadgeTone.DANGER
                            cell.severity == 1 -> ReportBadgeTone.WARNING
                            cell.statusBadge.isNotBlank() -> ReportBadgeTone.SUCCESS
                            else -> ReportBadgeTone.NEUTRAL
                        }
                        val displayText = buildString {
                            if (cell.statusBadge.isNotBlank()) append(cell.statusBadge.trim())
                            if (cell.text.isNotBlank()) {
                                if (isNotEmpty()) append(" - ")
                                append(cell.text.trim())
                            }
                        }.ifBlank { "-" }
                        add(
                            ReportTableCell(
                                text = displayText,
                                tone = tone,
                                isBadge = cell.severity >= 1 || cell.statusBadge.isNotBlank(),
                            ),
                        )
                    }
                }
            }
        }

        val details = sortedRepos.map { repo ->
            ReleaseRepoDetailView(
                key = repo.key,
                currentRelease = repo.currentRelease,
                lastBuild = repo.lastBuild,
                lastBuildAt = repo.lastBuildAt,
                unpublished = repo.unpublished,
                warnings = repo.warnings,
                errorText = repo.errorText,
            )
        }

        val summaryChips = listOf(
            ReportSummaryChip(appText.get(R.string.rd_projects_count), if (payload.repoCount > 0) payload.repoCount else payload.repos.size, ReportBadgeTone.INFO),
            ReportSummaryChip(appText.get(R.string.rd_unpublished_count), unpublishedCount, if (unpublishedCount > 0) ReportBadgeTone.WARNING else ReportBadgeTone.NEUTRAL),
            ReportSummaryChip(appText.get(R.string.rd_warnings_short), warningRepoCount, if (warningRepoCount > 0) ReportBadgeTone.WARNING else ReportBadgeTone.NEUTRAL),
            ReportSummaryChip(appText.get(R.string.rd_errors_count), errorRepoCount, if (errorRepoCount > 0) ReportBadgeTone.DANGER else ReportBadgeTone.NEUTRAL),
        )

        return ParsedReleasesReport(
            ok = payload.ok,
            errorText = payload.errorText,
            readAtUtc = payload.readAtUtc,
            probed = payload.probed,
            summary = payload.summary,
            repoCount = if (payload.repoCount > 0) payload.repoCount else payload.repos.size,
            summaryChips = summaryChips,
            table = ReportTableModel(columns = columns, rows = rows),
            repoDetails = details,
        )
    }

    private fun severityToTone(raw: String): ReportBadgeTone = when (raw.trim().lowercase(Locale.US)) {
        "critical", "error", "danger", "red" -> ReportBadgeTone.DANGER
        "warning", "warn", "amber", "stale" -> ReportBadgeTone.WARNING
        "ok", "success", "green", "resolved" -> ReportBadgeTone.SUCCESS
        "info", "notice" -> ReportBadgeTone.INFO
        else -> ReportBadgeTone.NEUTRAL
    }

    private fun severityLabel(appText: AppText, raw: String): String {
        val clean = raw.trim()
        return when (clean.lowercase(Locale.US)) {
            "critical" -> appText.get(R.string.rd_sev_critical)
            "error", "danger", "red" -> appText.get(R.string.rd_sev_error)
            "warning", "warn", "amber", "stale" -> appText.get(R.string.rd_sev_warning)
            "ok", "success", "green", "resolved" -> appText.get(R.string.rd_sev_ok)
            "", "info", "notice" -> appText.get(R.string.rd_sev_info)
            else -> clean.uppercase(Locale.US)
        }
    }

    private fun toneRank(tone: ReportBadgeTone): Int = when (tone) {
        ReportBadgeTone.DANGER -> 4
        ReportBadgeTone.WARNING -> 3
        ReportBadgeTone.INFO -> 2
        ReportBadgeTone.SUCCESS -> 1
        ReportBadgeTone.NEUTRAL -> 0
    }

    private fun parseAgeDays(appText: AppText, ageLabel: String?): Int {
        if (ageLabel.isNullOrBlank()) return -1
        if (ageLabel == appText.get(R.string.rd_today)) return 0
        return ageLabel.removeSuffix(appText.get(R.string.rd_days_short, "")).toIntOrNull() ?: -1
    }

    private fun streakHoursSortValue(appText: AppText, streakLabel: String?): Double {
        if (streakLabel.isNullOrBlank()) return 0.0
        val daySuffix = appText.get(R.string.rd_days_short, "")
        val hourSuffix = appText.get(R.string.rd_hours_short, "")
        return when {
            streakLabel.endsWith(daySuffix) -> (streakLabel.removeSuffix(daySuffix).toDoubleOrNull() ?: 0.0) * 24.0
            streakLabel.endsWith(hourSuffix) -> streakLabel.removeSuffix(hourSuffix).toDoubleOrNull() ?: 0.0
            else -> 0.0
        }
    }
}
