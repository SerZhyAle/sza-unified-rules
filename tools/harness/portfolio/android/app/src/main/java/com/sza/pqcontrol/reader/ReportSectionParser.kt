package com.sza.pqcontrol.reader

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
    fun parse(document: MobileReportDocument): ParsedMobileReport = when (document.kind) {
        MobileReportKind.DAILY_WATCH -> {
            val payload = document.dailyWatch
            if (payload == null) {
                ParsedMobileReport.Empty(document.kind, "Данные отчёта Ежедневного обзора недоступны.")
            } else {
                ParsedMobileReport.DailyWatch(parseDailyWatch(payload))
            }
        }

        MobileReportKind.NIGHTLY -> {
            val payload = document.nightly
            if (payload == null) {
                ParsedMobileReport.Empty(document.kind, "Данные отчёта ночных прогонов недоступны.")
            } else {
                ParsedMobileReport.Nightly(parseNightly(payload))
            }
        }

        MobileReportKind.RELEASES -> {
            val payload = document.releases
            if (payload == null) {
                ParsedMobileReport.Empty(document.kind, "Данные отчёта релизов недоступны.")
            } else {
                ParsedMobileReport.Releases(parseReleases(payload))
            }
        }
    }

    fun parseDailyWatch(payload: DailyWatchReportPayload): ParsedDailyWatchReport {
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
            freshness.isMissingRecord || !freshness.hasRunRecord -> "Запись о запуске Ежедневного обзора не найдена."
            freshness.isOverdue -> {
                val hours = freshness.wholeHoursSinceFinished
                if (hours != null) "Ежедневный обзор просрочен (${hours} ч назад)." else "Ежедневный обзор просрочен."
            }

            freshness.wholeHoursSinceFinished != null -> "Последний запуск ${freshness.wholeHoursSinceFinished} ч назад."
            else -> "Состояние Ежедневного обзора синхронизировано."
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
                            title = alert.title.ifBlank { alert.dedupKey.ifBlank { "Оповещение" } },
                            detail = alert.detail,
                            severityLabel = severityLabel(alert.severity),
                            tone = tone,
                            ageLabel = alert.ageDays?.let { if (it <= 0) "Сегодня" else "${it} д" },
                            isNewToday = alert.isNewToday,
                            sourceFeed = alert.sourceFeed,
                            linkedTickets = alert.linkedTickets,
                        )
                    }
                    .sortedWith(
                        compareByDescending<DailyWatchAlertView> { toneRank(it.tone) }
                            .thenByDescending { it.isNewToday }
                            .thenByDescending { parseAgeDays(it.ageLabel) }
                            .thenBy { it.title.lowercase(Locale.US) },
                    )
                val highestTone = sortedAlerts.maxByOrNull { toneRank(it.tone) }?.tone ?: ReportBadgeTone.NEUTRAL
                DailyWatchCategorySection(
                    category = category.category.ifBlank { "Общее" },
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
            ReportSummaryChip("Всего", payload.counts.totalAlerts, ReportBadgeTone.INFO),
            ReportSummaryChip("Критичных", payload.counts.critical, if (payload.counts.critical > 0) ReportBadgeTone.DANGER else ReportBadgeTone.NEUTRAL),
            ReportSummaryChip("Предупр.", payload.counts.warning, if (payload.counts.warning > 0) ReportBadgeTone.WARNING else ReportBadgeTone.NEUTRAL),
            ReportSummaryChip("Инфо", payload.counts.info, ReportBadgeTone.INFO),
            ReportSummaryChip(
                "Нечитаемых",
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

    fun parseNightly(payload: NightlyReportPayload): ParsedNightlyReport {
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
                    stateNorm == "red" || stateNorm == "fail" || stateNorm == "failed" -> "КРАСНЫЙ"
                    stateNorm == "stale" -> "УСТАРЕЛ"
                    stateNorm == "running" -> "ИДЁТ"
                    stateNorm == "green" || stateNorm == "ok" || stateNorm == "pass" -> "ЗЕЛЁНЫЙ"
                    row.state.isNotBlank() -> row.state.uppercase(Locale.US)
                    isRed -> "КРАСНЫЙ"
                    row.isStale -> "УСТАРЕЛ"
                    else -> "НЕИЗВ."
                }
                val streakLabel = row.redStreakHours?.takeIf { it > 0.0 }?.let { hours ->
                    if (hours >= 24.0) {
                        String.format(Locale.US, "%.1f д", hours / 24.0)
                    } else {
                        String.format(Locale.US, "%.1f ч", hours)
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
                    .thenByDescending { streakHoursSortValue(it.streakLabel) }
                    .thenBy { it.repo.lowercase(Locale.US) },
            )

        val columns = listOf(
            ReportTableColumn("Проект", minWidthDp = 120),
            ReportTableColumn("Статус", minWidthDp = 88),
            ReportTableColumn("Серия", minWidthDp = 76),
            ReportTableColumn("Сбои", minWidthDp = 84),
            ReportTableColumn("Сводка", minWidthDp = 220),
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
            ReportSummaryChip("Всего", payload.counts.total, ReportBadgeTone.INFO),
            ReportSummaryChip("Красных", payload.counts.red, if (payload.counts.red > 0) ReportBadgeTone.DANGER else ReportBadgeTone.NEUTRAL),
            ReportSummaryChip("Устарело", payload.counts.stale, if (payload.counts.stale > 0) ReportBadgeTone.WARNING else ReportBadgeTone.NEUTRAL),
            ReportSummaryChip("Зелёных", payload.counts.green, ReportBadgeTone.SUCCESS),
            ReportSummaryChip("В работе", payload.counts.running, ReportBadgeTone.INFO),
            ReportSummaryChip("Предупр.", payload.counts.warnings, if (payload.counts.warnings > 0) ReportBadgeTone.WARNING else ReportBadgeTone.NEUTRAL),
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

    fun parseReleases(payload: ReleasesReportPayload): ParsedReleasesReport {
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
            add(ReportTableColumn("Проект", minWidthDp = 120))
            add(ReportTableColumn("Текущая", minWidthDp = 104))
            add(ReportTableColumn("Посл. сборка", minWidthDp = 112))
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
            ReportSummaryChip("Проектов", if (payload.repoCount > 0) payload.repoCount else payload.repos.size, ReportBadgeTone.INFO),
            ReportSummaryChip("Не опубл.", unpublishedCount, if (unpublishedCount > 0) ReportBadgeTone.WARNING else ReportBadgeTone.NEUTRAL),
            ReportSummaryChip("Предупр.", warningRepoCount, if (warningRepoCount > 0) ReportBadgeTone.WARNING else ReportBadgeTone.NEUTRAL),
            ReportSummaryChip("Ошибок", errorRepoCount, if (errorRepoCount > 0) ReportBadgeTone.DANGER else ReportBadgeTone.NEUTRAL),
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

    private fun severityLabel(raw: String): String {
        val clean = raw.trim()
        return when (clean.lowercase(Locale.US)) {
            "critical" -> "КРИТИЧНО"
            "error", "danger", "red" -> "ОШИБКА"
            "warning", "warn", "amber", "stale" -> "ПРЕДУПР."
            "ok", "success", "green", "resolved" -> "ОК"
            "", "info", "notice" -> "ИНФО"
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

    private fun parseAgeDays(ageLabel: String?): Int {
        if (ageLabel.isNullOrBlank()) return -1
        if (ageLabel == "Сегодня" || ageLabel == "Today") return 0
        return ageLabel.removeSuffix(" д").removeSuffix("d").toIntOrNull() ?: -1
    }

    private fun streakHoursSortValue(streakLabel: String?): Double {
        if (streakLabel.isNullOrBlank()) return 0.0
        return when {
            streakLabel.endsWith(" д") -> (streakLabel.removeSuffix(" д").toDoubleOrNull() ?: 0.0) * 24.0
            streakLabel.endsWith(" ч") -> streakLabel.removeSuffix(" ч").toDoubleOrNull() ?: 0.0
            streakLabel.endsWith("d") -> (streakLabel.removeSuffix("d").toDoubleOrNull() ?: 0.0) * 24.0
            streakLabel.endsWith("h") -> streakLabel.removeSuffix("h").toDoubleOrNull() ?: 0.0
            else -> 0.0
        }
    }
}
