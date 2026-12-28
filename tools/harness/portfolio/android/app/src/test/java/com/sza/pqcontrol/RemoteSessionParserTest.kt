package com.sza.pqcontrol

import com.sza.pqcontrol.domain.sessions.DesktopSessionState
import com.sza.pqcontrol.domain.sessions.SessionChatItem
import com.sza.pqcontrol.domain.sessions.SessionErrorSeverity
import com.sza.pqcontrol.domain.sessions.SessionOutputStreamParser
import com.sza.pqcontrol.domain.sessions.TerminalSemanticColor
import com.sza.pqcontrol.domain.sessions.ToolCallStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RemoteSessionParserTest {
    @Test
    fun redrawsPowerShellInputOnceAtEveryChunkBoundary() {
        val csi = "\u001B["
        val redraw = "PS P${csi}4;1HPS P> echo m${csi}6Decho marker123"
        val expected = "PS P> echo marker123"
        for (split in 0..redraw.length) {
            val parser = SessionOutputStreamParser(XmlAppText())
            parser.appendChunk(1L, "", redraw.take(split))
            val partial = parser.appendChunk(2L, "", redraw.drop(split) + "\r")
            assertEquals(expected, partial.rawTerminal.partialLinePlainText)
            assertEquals(expected, partial.chatItems.filterIsInstance<SessionChatItem.AgentMessage>().single().text)

            val done = parser.appendChunk(3L, "", "\nmarker123\r\n")
            assertEquals(listOf(expected, "marker123"), done.rawTerminal.lines.map { it.plainText })
            assertEquals("$expected\nmarker123", done.chatItems.filterIsInstance<SessionChatItem.AgentMessage>().single().text)
        }
    }

    @Test
    fun editsStyledCellsAndErasesStalePromptAcrossChunks() {
        val parser = SessionOutputStreamParser(XmlAppText())
        val csi = "\u001B["
        parser.appendChunk(1L, "", "${csi}1ma${csi}31mZ${csi}0mc${csi}2G")
        val edited = parser.appendChunk(2L, "", "b${csi}CX\b!")
        assertEquals("abc!", edited.rawTerminal.partialLinePlainText)
        assertFalse(edited.rawTerminal.partialLineSpans.any { it.color == TerminalSemanticColor.DANGER })
        assertEquals("a", edited.rawTerminal.partialLineSpans.first().text)
        assertTrue(edited.rawTerminal.partialLineSpans.first().bold)

        val prompt = parser.appendChunk(3L, "", "\rApply? [Y/n] ")
        assertEquals(listOf("y", "n"), prompt.quickPromptChips.map { it.inputText })
        val cleared = parser.appendChunk(4L, "", "${csi}GOK${csi}K")
        assertEquals("OK", cleared.chatItems.filterIsInstance<SessionChatItem.AgentMessage>().single().text)
        assertTrue(cleared.quickPromptChips.isEmpty())
        assertFalse(cleared.waitingForInputHint)

        val blank = parser.appendChunk(5L, "", "${csi}2K")
        assertEquals("", blank.rawTerminal.partialLinePlainText)
        val moved = parser.appendChunk(6L, "", "${csi}3Gx${csi}99D!${csi}999999999C?")
        assertEquals("!?x", moved.rawTerminal.partialLinePlainText)
        parser.reset()
        assertEquals("new", parser.appendChunk(7L, "", "new").rawTerminal.partialLinePlainText)
    }

    @Test
    fun parsesAgentMessagesCollapsibleToolCallPillsAndHighlightedErrorBlocks() {
        val parser = SessionOutputStreamParser(XmlAppText())
        val chunk = buildString {
            append("Starting ticket review.\n")
            append("Reading configuration now.\n")
            append("\n")
            append("[TOOL] read_file: build.gradle.kts\n")
            append("  Lines 1-120 loaded cleanly\n")
            append("  Exit code 0\n")
            append("\n")
            append("\u001B[31mERROR: Build FAILED with exit code 1\u001B[0m\n")
            append("  at TaskRunner.execute(TaskRunner.kt:42)\n")
            append("  Caused by: missing property\n")
            append("\n")
            append("WARN: Deprecated option detected\n")
        }

        val snap = parser.appendChunk(seq = 1L, timestampUtc = "2026-12-25T18:00:00Z", rawText = chunk)

        val messages = snap.chatItems.filterIsInstance<SessionChatItem.AgentMessage>()
        assertEquals(1, messages.size)
        assertTrue(messages[0].text.contains("Starting ticket review."))
        assertTrue(messages[0].text.contains("Reading configuration now."))
        assertFalse(messages[0].isPromptQuestion)

        val pills = snap.chatItems.filterIsInstance<SessionChatItem.ToolCallPill>()
        assertEquals(1, pills.size)
        assertEquals("read_file", pills[0].toolName)
        assertEquals("build.gradle.kts", pills[0].summary)
        assertFalse(pills[0].isExpandedByDefault)
        assertEquals(ToolCallStatus.COMPLETED, pills[0].status)
        assertTrue(pills[0].details.contains("Lines 1-120 loaded cleanly"))

        val errors = snap.chatItems.filterIsInstance<SessionChatItem.ErrorBlock>()
        assertEquals(2, errors.size)
        assertEquals(SessionErrorSeverity.ERROR, errors[0].severity)
        assertTrue(errors[0].body.contains("Build FAILED with exit code 1"))
        assertTrue(errors[0].body.contains("TaskRunner.kt:42"))
        assertEquals(SessionErrorSeverity.WARNING, errors[1].severity)

        val errLine = snap.rawTerminal.lines.first { it.plainText.contains("Build FAILED") }
        assertFalse(errLine.plainText.contains("\u001B"))
        assertTrue(errLine.spans.any { it.color == TerminalSemanticColor.DANGER })
    }

    @Test
    fun preservesExactInteractivePromptTextAcrossChunkBoundariesAndAnsiCodes() {
        val parser = SessionOutputStreamParser(XmlAppText())

        // Split an ANSI SGR sequence and an OSC title sequence across chunk boundaries.
        parser.appendChunk(1L, "2026-12-25T18:01:00Z", "Step 1 done\r\n\u001B]0;PQShell\u0007\u001B[1;")
        val mid = parser.appendChunk(2L, "2026-12-25T18:01:01Z", "33mApply migration? [Y/n] ")

        assertTrue(mid.waitingForInputHint)
        assertEquals("Apply migration? [Y/n] ", mid.rawTerminal.partialLinePlainText)
        assertEquals(2, mid.rawTerminal.visibleLines.size)
        assertTrue(mid.rawTerminal.visibleLines.last().spans.any { it.color == TerminalSemanticColor.WARNING && it.bold })
        assertEquals(listOf("y", "n"), mid.quickPromptChips.map { it.inputText })
        val promptMsg = mid.chatItems.filterIsInstance<SessionChatItem.AgentMessage>().last()
        assertEquals("Apply migration? [Y/n] ", promptMsg.text)
        assertTrue(promptMsg.isPromptQuestion)

        // Commit the prompt line and ensure exact prompt text is retained once, not duplicated.
        val afterNewline = parser.appendChunk(3L, "2026-12-25T18:01:02Z", "\n")
        assertEquals("", afterNewline.rawTerminal.partialLinePlainText)
        val committedPrompts = afterNewline.chatItems
            .filterIsInstance<SessionChatItem.AgentMessage>()
            .filter { it.text.trim() == "Apply migration? [Y/n]" }
        assertEquals(1, committedPrompts.size)

        // Standalone CR redraws progress line cleanly without leaving stale prefix text.
        parser.appendChunk(4L, "2026-12-25T18:01:03Z", "Downloading 20%\rDownloading 100%\n")
        assertEquals("Downloading 100%", parser.snapshot().rawTerminal.lines.last().plainText)
    }

    @Test
    fun enforcesRawTerminalScrollbackBoundsAndTracksDroppedLines() {
        val parser = SessionOutputStreamParser(XmlAppText(), maxTerminalLines = 5, maxChatItems = 50)
        for (i in 1..12) {
            parser.appendChunk(i.toLong(), "2026-12-25T18:02:00Z", "line-$i\n")
        }
        val snap = parser.snapshot()
        assertEquals(5, snap.rawTerminal.lines.size)
        assertEquals(7L, snap.rawTerminal.droppedLineCount)
        assertEquals(listOf("line-8", "line-9", "line-10", "line-11", "line-12"), snap.rawTerminal.lines.map { it.plainText })
    }

    @Test
    fun enforcesChatStreamItemBoundsAndDeterministicReset() {
        val parser = SessionOutputStreamParser(XmlAppText(), maxTerminalLines = 10, maxChatItems = 3)
        for (i in 1..6) {
            parser.appendChunk(i.toLong(), "2026-12-25T18:03:00Z", "Message $i\n\n")
        }
        val bounded = parser.snapshot()
        assertEquals(3, bounded.chatItems.size)
        assertEquals(
            listOf("Message 4", "Message 5", "Message 6"),
            bounded.chatItems.filterIsInstance<SessionChatItem.AgentMessage>().map { it.text },
        )

        parser.appendStatusNotice(7L, "2026-12-25T18:03:01Z", DesktopSessionState.WAITING_FOR_INPUT, "Waiting")
        assertEquals(3, parser.snapshot().chatItems.size)
        assertTrue(parser.snapshot().waitingForInputHint)

        parser.reset()
        val empty = parser.snapshot()
        assertTrue(empty.chatItems.isEmpty())
        assertTrue(empty.rawTerminal.lines.isEmpty())
        assertEquals(0L, empty.rawTerminal.droppedLineCount)
        assertFalse(empty.waitingForInputHint)
    }
}
