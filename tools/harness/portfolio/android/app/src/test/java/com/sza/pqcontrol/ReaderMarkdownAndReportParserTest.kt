package com.sza.pqcontrol

import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.reader.AtomicFileTriageAndReaderCacheStore
import com.sza.pqcontrol.reader.DailyWatchAlert
import com.sza.pqcontrol.reader.DailyWatchCategory
import com.sza.pqcontrol.reader.DailyWatchCounts
import com.sza.pqcontrol.reader.DailyWatchFreshness
import com.sza.pqcontrol.reader.DailyWatchReportPayload
import com.sza.pqcontrol.reader.MarkdownBlock
import com.sza.pqcontrol.reader.MarkdownInlineSpan
import com.sza.pqcontrol.reader.MarkdownSpecParser
import com.sza.pqcontrol.reader.MarkdownTableAlignment
import com.sza.pqcontrol.reader.MobileReportKind
import com.sza.pqcontrol.reader.NightlyReportCounts
import com.sza.pqcontrol.reader.NightlyReportPayload
import com.sza.pqcontrol.reader.NightlyReportRow
import com.sza.pqcontrol.reader.ParsedMobileReport
import com.sza.pqcontrol.reader.ReleaseChannelCell
import com.sza.pqcontrol.reader.ReleaseRepoSummary
import com.sza.pqcontrol.reader.ReleasesReportPayload
import com.sza.pqcontrol.reader.ReportBadgeTone
import com.sza.pqcontrol.reader.ReportLinkedTicket
import com.sza.pqcontrol.reader.ReportSectionParser
import com.sza.pqcontrol.reader.ReportSourceWarning
import com.sza.pqcontrol.reader.SpecChipKind
import com.sza.pqcontrol.reader.TicketReaderDocument
import com.sza.pqcontrol.triage.AtomicFileOfflineDeviceTestQueueStore
import com.sza.pqcontrol.triage.TriageBridgeRepository
import com.sza.pqcontrol.triage.TriageCommandTransport
import com.sza.pqcontrol.ui.reader.MobileReportReaderController
import com.sza.pqcontrol.ui.reader.SpecReaderController
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

private class FakeReaderTransport(online: Boolean = true) : TriageCommandTransport {
    private val _connectionState = MutableStateFlow<ConnectionState>(
        if (online) {
            ConnectionState.Connected(EndpointKind.LAN, "192.168.1.20", 8443, 1_000L)
        } else {
            ConnectionState.Offline(1_000L, OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        },
    )
    override val connectionState: StateFlow<ConnectionState> = _connectionState.asStateFlow()
    override val isOnline: Boolean
        get() = _connectionState.value is ConnectionState.Connected

    var handler: (String, Map<String, String>) -> BridgeCommandOutcome = { verb, _ ->
        BridgeCommandOutcome.BridgeError("failed", 1, "Unhandled: $verb")
    }

    fun setOnline(online: Boolean) {
        _connectionState.value = if (online) {
            ConnectionState.Connected(EndpointKind.LAN, "192.168.1.20", 8443, 2_000L)
        } else {
            ConnectionState.Offline(2_000L, OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        }
    }

    override suspend fun sendCommand(verb: String, args: Map<String, String>): BridgeCommandOutcome {
        if (!isOnline) {
            return BridgeCommandOutcome.Offline(OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        }
        return handler(verb, args)
    }
}

class ReaderMarkdownAndReportParserTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun parsesHeadingsMetadataChipsParagraphsListsCodeAndBlockquotes() {
        val md = """
            # ALP-0001 Sample Feature
            **Status:** Approved
            **Complexity:** 35 - Reader module
            **Created:** 2026-12-25
            **Stage:** release-prep

            ## 1. Overview
            Paragraph with **bold**, *italic*, `inlineCode`, and [docs](https://example.org).

            > Quoted note line one
            > Quoted note line two

            - [x] Finished item
            - [ ] Pending item
              - Nested bullet

            1. First step
            2. Second step

            ```kotlin
            val answer = 42
            ```

            ---
        """.trimIndent()

        val parsed = MarkdownSpecParser.parse(appText = XmlAppText("values-ru"), md, fallbackTitle = "Fallback", isTruncated = true)
        assertEquals("ALP-0001 Sample Feature", parsed.title)
        assertTrue(parsed.metadataChips.any { it.kind == SpecChipKind.STATUS && it.value == "Approved" })
        assertTrue(parsed.metadataChips.any { it.kind == SpecChipKind.COMPLEXITY })
        assertTrue(parsed.metadataChips.any { it.kind == SpecChipKind.CREATED && it.value == "2026-12-25" })
        assertTrue(parsed.metadataChips.any { it.kind == SpecChipKind.STAGE && it.value == "release-prep" })
        assertTrue(parsed.metadataChips.any { it.kind == SpecChipKind.TRUNCATED })

        val heading = parsed.blocks.filterIsInstance<MarkdownBlock.Heading>().single()
        assertEquals(2, heading.level)
        assertEquals("1. Overview", heading.text)

        val paragraph = parsed.blocks.filterIsInstance<MarkdownBlock.Paragraph>().single()
        assertTrue(paragraph.spans.any { it == MarkdownInlineSpan.Bold("bold") })
        assertTrue(paragraph.spans.any { it == MarkdownInlineSpan.Italic("italic") })
        assertTrue(paragraph.spans.any { it == MarkdownInlineSpan.Code("inlineCode") })
        assertTrue(paragraph.spans.any { it == MarkdownInlineSpan.Link("docs", "https://example.org") })

        val quote = parsed.blocks.filterIsInstance<MarkdownBlock.Blockquote>().single()
        assertEquals(2, quote.lines.size)

        val bullets = parsed.blocks.filterIsInstance<MarkdownBlock.BulletList>().single()
        assertEquals(3, bullets.items.size)
        assertEquals(true, bullets.items[0].checked)
        assertEquals(false, bullets.items[1].checked)
        assertEquals(1, bullets.items[2].indentLevel)

        val numbered = parsed.blocks.filterIsInstance<MarkdownBlock.NumberedList>().single()
        assertEquals(listOf(1, 2), numbered.items.map { it.number })

        val code = parsed.blocks.filterIsInstance<MarkdownBlock.CodeBlock>().single()
        assertEquals("kotlin", code.language)
        assertEquals("val answer = 42", code.code)
        assertTrue(parsed.blocks.any { it is MarkdownBlock.HorizontalRule })
    }

    @Test
    fun parsesGfmTablesWithAlignmentsEscapedPipesAndRaggedRows() {
        val md = """
            | Column A | Column B | Column C |
            | :--- | :---: | ---: |
            | left \| val | center | 42 |
            | short |
            | one | two | three | extra |
        """.trimIndent()

        val parsed = MarkdownSpecParser.parse(appText = XmlAppText("values-ru"), md, fallbackTitle = "Table Spec")
        val table = parsed.blocks.filterIsInstance<MarkdownBlock.Table>().single()
        assertEquals(listOf("Column A", "Column B", "Column C"), table.headers)
        assertEquals(
            listOf(
                MarkdownTableAlignment.LEFT,
                MarkdownTableAlignment.CENTER,
                MarkdownTableAlignment.RIGHT,
            ),
            table.alignments,
        )
        assertEquals(3, table.rows.size)
        assertEquals(listOf("left | val", "center", "42"), table.rows[0])
        assertEquals(listOf("short", "", ""), table.rows[1])
        assertEquals(listOf("one", "two", "three"), table.rows[2])
    }

    @Test
    fun parsesDailyWatchReportSortingBySeverityAndSurfacingUnreadableWarnings() {
        val payload = DailyWatchReportPayload(
            evaluatedAtUtc = "2026-12-25T18:00:00Z",
            freshness = DailyWatchFreshness(
                hasRunRecord = true,
                isOverdue = true,
                wholeHoursSinceFinished = 31L,
            ),
            counts = DailyWatchCounts(totalAlerts = 3, critical = 1, warning = 1, info = 1, unreadableSources = 1),
            categories = listOf(
                DailyWatchCategory(
                    category = "Reviews",
                    count = 1,
                    alerts = listOf(
                        DailyWatchAlert(dedupKey = "rev1", title = "Info review", severity = "info", ageDays = 4),
                    ),
                ),
                DailyWatchCategory(
                    category = "Crashes",
                    count = 2,
                    alerts = listOf(
                        DailyWatchAlert(dedupKey = "w1", title = "Warning spike", severity = "warning", ageDays = 2),
                        DailyWatchAlert(
                            dedupKey = "c1",
                            repo = "alpha",
                            title = "Critical crash",
                            severity = "critical",
                            ageDays = 0,
                            isNewToday = true,
                            linkedTickets = listOf(ReportLinkedTicket(repo = "alpha", id = "ALP-0001")),
                        ),
                    ),
                ),
            ),
            unreadableSources = listOf(
                ReportSourceWarning(sourceKey = "store", sourceName = "Store Feed", status = "degraded", reason = "timeout"),
            ),
        )

        val parsed = ReportSectionParser.parseDailyWatch(XmlAppText("values-ru"), payload)
        assertTrue(parsed.isOverdueOrMissing)
        assertEquals(ReportBadgeTone.WARNING, parsed.freshnessTone)
        assertEquals("Crashes", parsed.sections.first().category)
        assertEquals("Critical crash", parsed.sections.first().alerts.first().title)
        assertEquals(ReportBadgeTone.DANGER, parsed.sections.first().alerts.first().tone)
        assertEquals("Сегодня", parsed.sections.first().alerts.first().ageLabel)
        assertEquals(1, parsed.unreadableSources.size)
    }

    @Test
    fun parsesNightlyReportSortingRedFirstWithStreaksFailuresAndTable() {
        val payload = NightlyReportPayload(
            evaluatedAtUtc = "2026-12-25T05:00:00Z",
            fileExists = true,
            counts = NightlyReportCounts(total = 3, green = 1, red = 1, stale = 1),
            rows = listOf(
                NightlyReportRow(repo = "gamma", state = "green", statusSummary = "All green"),
                NightlyReportRow(repo = "beta", state = "stale", isStale = true, statusSummary = "36h old"),
                NightlyReportRow(
                    repo = "alpha",
                    state = "red",
                    isLastResultRed = true,
                    redStreakHours = 28.5,
                    ticketId = "ALP-0099",
                    failures = listOf("SuiteA.case1", "SuiteB.case2"),
                ),
            ),
        )

        val parsed = ReportSectionParser.parseNightly(XmlAppText("values-ru"), payload)
        assertEquals(listOf("alpha", "beta", "gamma"), parsed.items.map { it.repo })
        assertTrue(parsed.items[0].isRed)
        assertEquals("1.2 д", parsed.items[0].streakLabel)
        assertEquals(5, parsed.table.columns.size)
        assertEquals(3, parsed.table.rows.size)
        assertEquals("2", parsed.table.rows[0][3].text)
    }

    @Test
    fun parsesReleasesReportMatrixWithChannelSeveritiesUnpublishedAndWarnings() {
        val payload = ReleasesReportPayload(
            ok = true,
            readAtUtc = "2026-12-25T17:00:00Z",
            summary = "2 repos tracked",
            repoCount = 2,
            repos = listOf(
                ReleaseRepoSummary(
                    key = "alpha",
                    currentRelease = "1.2.3",
                    lastBuild = "ok",
                    channels = listOf(
                        ReleaseChannelCell(kind = "desktop", text = "1.2.3", severity = 0, statusBadge = "LIVE"),
                        ReleaseChannelCell(kind = "store", text = "pending", severity = 1, statusBadge = "WARN"),
                    ),
                ),
                ReleaseRepoSummary(
                    key = "beta",
                    currentRelease = "2.0.0",
                    lastBuild = "fail",
                    unpublished = listOf("BET-0101"),
                    warnings = listOf("checksum missing"),
                    channels = listOf(
                        ReleaseChannelCell(kind = "desktop", text = "broken", severity = 2, statusBadge = "FAIL"),
                    ),
                ),
            ),
        )

        val parsed = ReportSectionParser.parseReleases(XmlAppText("values-ru"), payload)
        assertEquals(listOf("Проект", "Текущая", "Посл. сборка", "desktop", "store"), parsed.table.columns.map { it.title })
        assertEquals("beta", parsed.table.rows[0][0].text)
        assertEquals(ReportBadgeTone.DANGER, parsed.table.rows[0][3].tone)
        assertEquals(ReportBadgeTone.WARNING, parsed.table.rows[1][4].tone)
        assertEquals(1, parsed.summaryChips.first { it.label == "Не опубл." }.count)
        assertEquals(1, parsed.summaryChips.first { it.label == "Предупр." }.count)
    }

    @Test
    fun specAndReportControllersLoadLiveFallbackOfflineAndStayReadOnly() = runTest {
        val dir = tempFolder.newFolder("reader_ctrl")
        val cache = AtomicFileTriageAndReaderCacheStore(File(dir, "cache.json"))
        val queue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(dir, "queue.json"))
        val transport = FakeReaderTransport(online = true)
        val doc = TicketReaderDocument(
            project = "alpha",
            id = "ALP-0001",
            title = "Reader Spec",
            status = "Approved",
            content = "# Reader Spec\n**Status:** Approved\n\nBody text.",
        )
        transport.handler = { verb, _ ->
            when (verb) {
                "ticket reader" -> BridgeCommandOutcome.Done(
                    "r1",
                    AtomicJsonFileSupport.json.encodeToString(TicketReaderDocument.serializer(), doc),
                    "ok",
                )

                "report show" -> BridgeCommandOutcome.Done(
                    "rep1",
                    AtomicJsonFileSupport.json.encodeToString(
                        NightlyReportPayload.serializer(),
                        NightlyReportPayload(
                            evaluatedAtUtc = "2026-12-25T05:00:00Z",
                            counts = NightlyReportCounts(total = 1, green = 1),
                            rows = listOf(NightlyReportRow(repo = "alpha", state = "green")),
                        ),
                    ),
                    "ok",
                )

                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected: $verb")
            }
        }

        val repo = TriageBridgeRepository(XmlAppText("values-ru"), transport, cache, queue, clockMs = { 9_000L })
        val specController = SpecReaderController(XmlAppText("values-ru"), repo, initialOnline = true)
        val reportController = MobileReportReaderController(XmlAppText("values-ru"), repo, initialOnline = true)

        specController.openTicket("alpha", "ALP-0001")
        assertFalse(specController.state.value.isFromCache)
        assertEquals("Reader Spec", specController.state.value.parsedSpec?.title)

        reportController.selectKind(MobileReportKind.NIGHTLY)
        assertTrue(reportController.state.value.currentParsedReport is ParsedMobileReport.Nightly)
        assertFalse(reportController.state.value.isCurrentFromCache)

        transport.setOnline(false)
        specController.setOnlineState(false)
        reportController.setOnlineState(false)

        specController.openTicket("alpha", "ALP-0001")
        assertTrue(specController.state.value.isFromCache)
        assertEquals("Reader Spec", specController.state.value.parsedSpec?.title)

        reportController.refreshCurrent()
        assertTrue(reportController.state.value.isCurrentFromCache)
        assertTrue(reportController.state.value.currentParsedReport is ParsedMobileReport.Nightly)

        val specMethods = SpecReaderController::class.java.declaredMethods.map { it.name.lowercase() }
        assertFalse(specMethods.any { it.contains("save") || it.contains("edit") || it.contains("writespec") })
    }
}
