package com.sza.pqcontrol.domain.sessions

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import java.util.Locale

data class ParsedSessionOutputSnapshot(
    val chatItems: List<SessionChatItem>,
    val quickPromptChips: List<SessionChatItem.QuickPromptChip>,
    val rawTerminal: RawTerminalBufferSnapshot,
    val waitingForInputHint: Boolean,
)

/**
 * Deterministic stateful streaming parser translating coalesced desktop terminal/agent output
 * into both a structured mobile Chat Stream feed (default view, Section 7.1) and a bounded
 * ANSI-stripped / semantic-color-tagged raw monospace terminal line buffer.
 * Preserves exact interactive prompt text across split chunks and partial lines without newlines.
 */
class SessionOutputStreamParser(
    private val text: AppText,
    private val maxTerminalLines: Int = DEFAULT_MAX_TERMINAL_LINES,
    private val maxChatItems: Int = DEFAULT_MAX_CHAT_ITEMS,
    private val maxToolDetailLines: Int = DEFAULT_MAX_TOOL_DETAIL_LINES,
) {
    private data class AnsiStyle(
        val color: TerminalSemanticColor = TerminalSemanticColor.DEFAULT,
        val bold: Boolean = false,
        val dim: Boolean = false,
        val underline: Boolean = false,
    )

    private data class StyledChar(
        val ch: Char,
        val style: AnsiStyle,
    )

    private enum class EscapeParseState {
        NORMAL,
        ESC_SEEN,
        CSI,
        OSC,
        OSC_ESC_SEEN,
    }

    private val lock = Any()

    // Terminal line ring state
    private val terminalLines = ArrayDeque<RawTerminalLine>()
    private val currentLineChars = mutableListOf<StyledChar>()
    private var cursorColumn = 0
    private var currentStyle = AnsiStyle()
    private var escapeState = EscapeParseState.NORMAL
    private val escapeBuffer = StringBuilder()
    private var pendingCarriageReturn = false
    private var droppedLineCount = 0L
    private var nextLineNumber = 1L
    private var lastSeq = 0L
    private var lastTimestampUtc = ""

    // Chat stream builder state
    private val chatItems = ArrayDeque<SessionChatItem>()
    private val pendingProseLines = mutableListOf<String>()
    private var pendingProseSeq = 0L
    private var pendingProseTimestamp = ""
    private var activeToolPillIndex: Int? = null
    private var activeToolDetailLines = 0
    private var activeErrorBlockIndex: Int? = null
    private var activePromptChips = mutableListOf<SessionChatItem.QuickPromptChip>()
    private val activeNumberedOptions = mutableListOf<SessionChatItem.QuickPromptChip>()
    private var waitingForInputHint = false
    private var nextChatId = 1L

    init {
        require(maxTerminalLines >= 1) { "maxTerminalLines must be at least 1." }
        require(maxChatItems >= 1) { "maxChatItems must be at least 1." }
        require(maxToolDetailLines >= 0) { "maxToolDetailLines must be non-negative." }
    }

    fun appendChunk(
        seq: Long,
        timestampUtc: String,
        rawText: String,
    ): ParsedSessionOutputSnapshot = synchronized(lock) {
        if (seq > lastSeq) lastSeq = seq
        if (timestampUtc.isNotBlank()) lastTimestampUtc = timestampUtc

        var i = 0
        while (i < rawText.length) {
            val ch = rawText[i]
            i++

            if (pendingCarriageReturn) {
                pendingCarriageReturn = false
                if (ch == '\n') {
                    commitCurrentLineLocked(seq, timestampUtc)
                    continue
                }
                cursorColumn = 0
            }

            when (escapeState) {
                EscapeParseState.NORMAL -> when (ch) {
                    '\u001B' -> {
                        escapeState = EscapeParseState.ESC_SEEN
                        escapeBuffer.setLength(0)
                    }

                    '\r' -> pendingCarriageReturn = true

                    '\n' -> commitCurrentLineLocked(seq, timestampUtc)

                    '\b' -> if (cursorColumn > 0) cursorColumn--

                    else -> if (ch == '\t' || ch.code >= 0x20 && ch.code != 0x7F) {
                        writeCharLocked(ch)
                    }
                }

                EscapeParseState.ESC_SEEN -> when (ch) {
                    '[' -> {
                        escapeState = EscapeParseState.CSI
                        escapeBuffer.setLength(0)
                    }

                    ']' -> {
                        escapeState = EscapeParseState.OSC
                        escapeBuffer.setLength(0)
                    }

                    else -> {
                        // Two-byte escape sequence (e.g. ESC =, ESC >, ESC c): ignore cleanly.
                        escapeState = EscapeParseState.NORMAL
                    }
                }

                EscapeParseState.CSI -> {
                    if (escapeBuffer.length >= MAX_ESCAPE_SEQUENCE_CHARS) {
                        escapeState = EscapeParseState.NORMAL
                        escapeBuffer.setLength(0)
                    } else if (ch in '@'..'~') {
                        applyCsiLocked(ch, escapeBuffer.toString())
                        escapeState = EscapeParseState.NORMAL
                        escapeBuffer.setLength(0)
                    } else {
                        escapeBuffer.append(ch)
                    }
                }

                EscapeParseState.OSC -> {
                    if (ch == '\u0007') {
                        escapeState = EscapeParseState.NORMAL
                        escapeBuffer.setLength(0)
                    } else if (ch == '\u001B') {
                        escapeState = EscapeParseState.OSC_ESC_SEEN
                    } else if (escapeBuffer.length >= MAX_ESCAPE_SEQUENCE_CHARS) {
                        escapeState = EscapeParseState.NORMAL
                        escapeBuffer.setLength(0)
                    } else {
                        escapeBuffer.append(ch)
                    }
                }

                EscapeParseState.OSC_ESC_SEEN -> {
                    if (ch == '\\') {
                        escapeState = EscapeParseState.NORMAL
                        escapeBuffer.setLength(0)
                    } else {
                        escapeState = EscapeParseState.OSC
                    }
                }
            }
        }

        return buildSnapshotLocked()
    }

    fun appendStatusNotice(
        seq: Long,
        timestampUtc: String,
        state: DesktopSessionState,
        message: String,
    ): ParsedSessionOutputSnapshot = synchronized(lock) {
        if (seq > lastSeq) lastSeq = seq
        if (timestampUtc.isNotBlank()) lastTimestampUtc = timestampUtc
        flushProseLocked()
        activeToolPillIndex = null
        activeErrorBlockIndex = null
        appendChatItemLocked(
            SessionChatItem.StatusNotice(
                id = nextIdLocked("status"),
                seq = seq,
                timestampUtc = timestampUtc,
                state = state,
                message = message,
            ),
        )
        if (state == DesktopSessionState.WAITING_FOR_INPUT) {
            waitingForInputHint = true
        } else if (state.isTerminal || state == DesktopSessionState.STOPPING) {
            waitingForInputHint = false
            activePromptChips.clear()
        }
        return buildSnapshotLocked()
    }

    fun snapshot(): ParsedSessionOutputSnapshot = synchronized(lock) {
        buildSnapshotLocked()
    }

    fun reset() = synchronized(lock) {
        terminalLines.clear()
        currentLineChars.clear()
        cursorColumn = 0
        currentStyle = AnsiStyle()
        escapeState = EscapeParseState.NORMAL
        escapeBuffer.setLength(0)
        pendingCarriageReturn = false
        droppedLineCount = 0L
        nextLineNumber = 1L
        lastSeq = 0L
        lastTimestampUtc = ""

        chatItems.clear()
        pendingProseLines.clear()
        pendingProseSeq = 0L
        pendingProseTimestamp = ""
        activeToolPillIndex = null
        activeToolDetailLines = 0
        activeErrorBlockIndex = null
        activePromptChips.clear()
        activeNumberedOptions.clear()
        waitingForInputHint = false
        nextChatId = 1L
    }

    private fun commitCurrentLineLocked(seq: Long, timestampUtc: String) {
        val plain = buildPlainText(currentLineChars)
        val spans = buildSpans(currentLineChars)
        val hasDangerColor = spans.any { it.color == TerminalSemanticColor.DANGER && it.text.isNotBlank() }
        currentLineChars.clear()
        cursorColumn = 0

        val line = RawTerminalLine(
            lineNumber = nextLineNumber++,
            seq = seq,
            plainText = plain,
            spans = spans,
        )
        terminalLines.addLast(line)
        while (terminalLines.size > maxTerminalLines) {
            terminalLines.removeFirst()
            droppedLineCount++
        }

        processCommittedChatLineLocked(plain, hasDangerColor, seq, timestampUtc)
    }

    private fun processCommittedChatLineLocked(
        plain: String,
        hasDangerColor: Boolean,
        seq: Long,
        timestampUtc: String,
    ) {
        val trimmed = plain.trim()

        // Blank line closes prose and error blocks cleanly.
        if (trimmed.isEmpty()) {
            flushProseLocked()
            activeErrorBlockIndex = null
            if (activeToolPillIndex != null && activeToolDetailLines == 0) {
                // Keep tool open only for immediate continuation; blank closes it.
                activeToolPillIndex = null
            } else {
                activeToolPillIndex = null
            }
            return
        }

        // 1. Continuation lines for an active tool-call pill.
        val openToolIdx = activeToolPillIndex
        if (openToolIdx != null && isToolContinuationLine(plain, trimmed)) {
            if (activeToolDetailLines < maxToolDetailLines) {
                updateToolPillLocked(openToolIdx, trimmed)
                activeToolDetailLines++
            }
            return
        }

        // 2. Continuation lines for an active error block.
        val openErrIdx = activeErrorBlockIndex
        if (openErrIdx != null && isErrorContinuationLine(plain, trimmed)) {
            updateErrorBlockLocked(openErrIdx, trimmed)
            return
        }

        // 3. New tool-call pill header.
        val toolMatch = matchToolHeader(trimmed)
        if (toolMatch != null) {
            flushProseLocked()
            activeErrorBlockIndex = null
            activePromptChips.clear()
            activeNumberedOptions.clear()
            waitingForInputHint = false

            val pill = SessionChatItem.ToolCallPill(
                id = nextIdLocked("tool"),
                seq = seq,
                timestampUtc = timestampUtc,
                toolName = toolMatch.first,
                summary = toolMatch.second,
                details = "",
                status = inferInitialToolStatus(toolMatch.second),
                isExpandedByDefault = false,
            )
            appendChatItemLocked(pill)
            activeToolPillIndex = chatItems.lastIndex
            activeToolDetailLines = 0
            return
        }

        // 4. Error / warning blocks.
        val errHeader = matchErrorOrWarning(trimmed, hasDangerColor)
        if (errHeader != null) {
            flushProseLocked()
            activeToolPillIndex = null
            activePromptChips.clear()
            activeNumberedOptions.clear()
            waitingForInputHint = false

            val block = SessionChatItem.ErrorBlock(
                id = nextIdLocked("err"),
                seq = seq,
                timestampUtc = timestampUtc,
                title = errHeader.first,
                body = trimmed,
                severity = errHeader.second,
            )
            appendChatItemLocked(block)
            activeErrorBlockIndex = chatItems.lastIndex
            return
        }

        // 5. Numbered interactive menu options (e.g., "1. Continue", "2) Cancel").
        val numberedOption = NUMBERED_OPTION_REGEX.matchEntire(trimmed)
        if (numberedOption != null && activeNumberedOptions.size < MAX_QUICK_CHIPS) {
            val key = numberedOption.groupValues[1]
            val desc = numberedOption.groupValues[2].trim()
            val chipLabel = if (desc.length <= 28) "$key. $desc" else "$key. ${desc.take(25)}.."
            val chip = SessionChatItem.QuickPromptChip(
                id = nextIdLocked("chip"),
                seq = seq,
                timestampUtc = timestampUtc,
                label = chipLabel,
                inputText = key,
                specialKey = null,
            )
            activeNumberedOptions.add(chip)
            activePromptChips = activeNumberedOptions.toMutableList()
            waitingForInputHint = true
            flushProseLocked()
            activeToolPillIndex = null
            activeErrorBlockIndex = null
            appendChatItemLocked(
                SessionChatItem.AgentMessage(
                    id = nextIdLocked("msg"),
                    seq = seq,
                    timestampUtc = timestampUtc,
                    text = trimmed,
                    isPromptQuestion = true,
                ),
            )
            return
        }

        // 6. Explicit inline prompt line with options (Y/n, yes/no, Press Enter).
        val inlineChips = extractInlinePromptChips(trimmed, seq, timestampUtc)
        if (inlineChips.isNotEmpty()) {
            flushProseLocked()
            activeToolPillIndex = null
            activeErrorBlockIndex = null
            activeNumberedOptions.clear()
            activePromptChips = inlineChips.toMutableList()
            waitingForInputHint = true
            appendChatItemLocked(
                SessionChatItem.AgentMessage(
                    id = nextIdLocked("msg"),
                    seq = seq,
                    timestampUtc = timestampUtc,
                    text = trimmed,
                    isPromptQuestion = true,
                ),
            )
            return
        }

        // 7. Plain agent prose line (clears previous transient tool/error/prompt state).
        activeToolPillIndex = null
        activeErrorBlockIndex = null
        if (trimmed.endsWith("?")) {
            flushProseLocked()
            waitingForInputHint = true
            appendChatItemLocked(
                SessionChatItem.AgentMessage(
                    id = nextIdLocked("msg"),
                    seq = seq,
                    timestampUtc = timestampUtc,
                    text = trimmed,
                    isPromptQuestion = true,
                ),
            )
            return
        }

        // Regular prose output arrives: clear stale waiting hint.
        waitingForInputHint = false
        activePromptChips.clear()
        activeNumberedOptions.clear()

        if (pendingProseLines.isEmpty()) {
            pendingProseSeq = seq
            pendingProseTimestamp = timestampUtc
        }
        val currentChars = pendingProseLines.sumOf { it.length + 1 }
        if (currentChars + trimmed.length > MAX_PROSE_MESSAGE_CHARS && pendingProseLines.isNotEmpty()) {
            flushProseLocked()
            pendingProseSeq = seq
            pendingProseTimestamp = timestampUtc
        }
        pendingProseLines.add(plain.trimEnd())
    }

    private fun updateToolPillLocked(index: Int, detailLine: String) {
        if (index !in chatItems.indices) return
        val existing = chatItems[index] as? SessionChatItem.ToolCallPill ?: return
        val newDetails = if (existing.details.isEmpty()) detailLine else "${existing.details}\n$detailLine"
        val lower = detailLine.lowercase(Locale.US)
        val newStatus = when {
            lower.contains("exit code 0") || lower.contains("exit 0") -> ToolCallStatus.COMPLETED
            lower.contains("error") || lower.contains("failed") || Regex("""exit(?: code)? [1-9]\d*""").containsMatchIn(lower) -> ToolCallStatus.FAILED
            else -> existing.status
        }
        chatItems[index] = existing.copy(details = newDetails, status = newStatus)
    }

    private fun updateErrorBlockLocked(index: Int, stackLine: String) {
        if (index !in chatItems.indices) return
        val existing = chatItems[index] as? SessionChatItem.ErrorBlock ?: return
        val newBody = "${existing.body}\n$stackLine"
        chatItems[index] = existing.copy(body = newBody)
    }

    private fun flushProseLocked() {
        if (pendingProseLines.isEmpty()) return
        val text = pendingProseLines.joinToString("\n")
        pendingProseLines.clear()
        appendChatItemLocked(
            SessionChatItem.AgentMessage(
                id = nextIdLocked("msg"),
                seq = pendingProseSeq,
                timestampUtc = pendingProseTimestamp,
                text = text,
                isPromptQuestion = false,
            ),
        )
    }

    private fun appendChatItemLocked(item: SessionChatItem) {
        chatItems.addLast(item)
        while (chatItems.size > maxChatItems) {
            chatItems.removeFirst()
            activeToolPillIndex = activeToolPillIndex?.let { if (it > 0) it - 1 else null }
            activeErrorBlockIndex = activeErrorBlockIndex?.let { if (it > 0) it - 1 else null }
        }
    }

    private fun buildSnapshotLocked(): ParsedSessionOutputSnapshot {
        val partialPlain = buildPlainText(currentLineChars)
        val partialSpans = buildSpans(currentLineChars)

        val terminalSnapshot = RawTerminalBufferSnapshot(
            lines = terminalLines.toList(),
            maxLines = maxTerminalLines,
            droppedLineCount = droppedLineCount,
            partialLinePlainText = partialPlain,
            partialLineSpans = partialSpans,
        )

        val effectiveChat = ArrayList<SessionChatItem>(chatItems.size + 2)
        effectiveChat.addAll(chatItems)
        if (pendingProseLines.isNotEmpty()) {
            effectiveChat.add(
                SessionChatItem.AgentMessage(
                    id = "pending-prose",
                    seq = pendingProseSeq,
                    timestampUtc = pendingProseTimestamp,
                    text = pendingProseLines.joinToString("\n"),
                    isPromptQuestion = false,
                ),
            )
        }

        val partialTrimmed = partialPlain.trim()
        val partialChips = if (partialTrimmed.isNotEmpty()) {
            extractInlinePromptChips(partialTrimmed, lastSeq, lastTimestampUtc, idPrefix = "partial-chip")
        } else {
            emptyList()
        }
        val partialLooksLikePrompt = partialTrimmed.isNotEmpty() && (
            partialChips.isNotEmpty() ||
                partialTrimmed.endsWith("?") ||
                partialTrimmed.endsWith(":") ||
                partialTrimmed.endsWith(">")
            )

        if (partialTrimmed.isNotEmpty()) {
            effectiveChat.add(
                SessionChatItem.AgentMessage(
                    id = "partial-line",
                    seq = lastSeq,
                    timestampUtc = lastTimestampUtc,
                    text = partialPlain,
                    isPromptQuestion = partialLooksLikePrompt,
                ),
            )
        }

        val effectiveChips = when {
            partialChips.isNotEmpty() -> partialChips
            activePromptChips.isNotEmpty() -> activePromptChips.toList()
            else -> emptyList()
        }

        val effectiveWaiting = waitingForInputHint || partialLooksLikePrompt || effectiveChips.isNotEmpty()

        return ParsedSessionOutputSnapshot(
            chatItems = effectiveChat,
            quickPromptChips = effectiveChips,
            rawTerminal = terminalSnapshot,
            waitingForInputHint = effectiveWaiting,
        )
    }

    private fun writeCharLocked(ch: Char) {
        while (currentLineChars.size < cursorColumn) {
            currentLineChars.add(StyledChar(' ', currentStyle))
        }
        val cell = StyledChar(ch, currentStyle)
        if (cursorColumn == currentLineChars.size) {
            currentLineChars.add(cell)
        } else {
            currentLineChars[cursorColumn] = cell
        }
        cursorColumn++
    }

    private fun applyCsiLocked(command: Char, params: String) {
        if (command == 'm') {
            applySgrSequenceLocked(params)
            return
        }
        // Only the open line is editable. CUP/HVP supply a row as well as a column.
        val column = when (command) {
            'H', 'f' -> params.substringAfter(';', "")
            'G', 'C', 'D', 'K' -> params
            else -> return
        }
        val value = if (column.isEmpty()) 0 else column.toIntOrNull() ?: return
        if (value !in 0..MAX_CURSOR_PARAMETER) return
        val count = value.coerceAtLeast(1)
        when (command) {
            'G', 'H', 'f' -> cursorColumn = count - 1
            'D' -> cursorColumn = (cursorColumn - count).coerceAtLeast(0)
            'C' -> {
                // A remote cursor jump must not allocate an arbitrary gap on the next write.
                val limit = maxOf(currentLineChars.size, MAX_CURSOR_PARAMETER)
                cursorColumn = (cursorColumn + count).coerceAtMost(limit)
            }
            'K' -> when (value) {
                0 -> if (cursorColumn < currentLineChars.size) {
                    currentLineChars.subList(cursorColumn, currentLineChars.size).clear()
                }
                1 -> for (i in 0..minOf(cursorColumn, currentLineChars.lastIndex)) {
                    currentLineChars[i] = StyledChar(' ', currentStyle)
                }
                2 -> currentLineChars.clear()
            }
        }
    }

    private fun applySgrSequenceLocked(paramsText: String) {
        if (paramsText.isBlank()) {
            currentStyle = AnsiStyle()
            return
        }
        val parts = paramsText.split(';')
        var idx = 0
        while (idx < parts.size) {
            val code = parts[idx].trim().toIntOrNull() ?: 0
            when (code) {
                0 -> currentStyle = AnsiStyle()
                1 -> currentStyle = currentStyle.copy(bold = true)
                2 -> currentStyle = currentStyle.copy(dim = true)
                4 -> currentStyle = currentStyle.copy(underline = true)
                22 -> currentStyle = currentStyle.copy(bold = false, dim = false)
                24 -> currentStyle = currentStyle.copy(underline = false)
                30, 90 -> currentStyle = currentStyle.copy(color = TerminalSemanticColor.MUTED)
                31, 91 -> currentStyle = currentStyle.copy(color = TerminalSemanticColor.DANGER)
                32, 92 -> currentStyle = currentStyle.copy(color = TerminalSemanticColor.SUCCESS)
                33, 93 -> currentStyle = currentStyle.copy(color = TerminalSemanticColor.WARNING)
                34, 94, 35, 95 -> currentStyle = currentStyle.copy(color = TerminalSemanticColor.ACCENT)
                36, 96 -> currentStyle = currentStyle.copy(color = TerminalSemanticColor.INFO)
                37, 97 -> currentStyle = currentStyle.copy(color = TerminalSemanticColor.PRIMARY)
                39 -> currentStyle = currentStyle.copy(color = TerminalSemanticColor.DEFAULT)
                38 -> {
                    val mode = parts.getOrNull(idx + 1)?.trim()?.toIntOrNull()
                    if (mode == 5 && idx + 2 < parts.size) {
                        val colorIndex = parts[idx + 2].trim().toIntOrNull() ?: 7
                        currentStyle = currentStyle.copy(color = map256ColorToSemantic(colorIndex))
                        idx += 2
                    } else if (mode == 2 && idx + 4 < parts.size) {
                        val r = parts[idx + 2].trim().toIntOrNull() ?: 128
                        val g = parts[idx + 3].trim().toIntOrNull() ?: 128
                        val b = parts[idx + 4].trim().toIntOrNull() ?: 128
                        currentStyle = currentStyle.copy(color = mapRgbToSemantic(r, g, b))
                        idx += 4
                    }
                }
                48 -> {
                    // Skip extended background colors cleanly.
                    val mode = parts.getOrNull(idx + 1)?.trim()?.toIntOrNull()
                    if (mode == 5) idx += 2 else if (mode == 2) idx += 4
                }
                // Standard background colors (40..49, 100..107) and other attributes are ignored.
            }
            idx++
        }
    }

    private fun map256ColorToSemantic(index: Int): TerminalSemanticColor = when (index) {
        0, 8 -> TerminalSemanticColor.MUTED
        1, 9, 160, 196 -> TerminalSemanticColor.DANGER
        2, 10, 34, 40, 46 -> TerminalSemanticColor.SUCCESS
        3, 11, 178, 214, 220, 226 -> TerminalSemanticColor.WARNING
        4, 5, 12, 13 -> TerminalSemanticColor.ACCENT
        6, 14, 37, 45, 51 -> TerminalSemanticColor.INFO
        7, 15 -> TerminalSemanticColor.PRIMARY
        in 232..246 -> TerminalSemanticColor.MUTED
        in 247..255 -> TerminalSemanticColor.PRIMARY
        else -> {
            val cube = index - 16
            if (cube in 0..215) {
                val r = (cube / 36) * 51
                val g = ((cube / 6) % 6) * 51
                val b = (cube % 6) * 51
                mapRgbToSemantic(r, g, b)
            } else {
                TerminalSemanticColor.DEFAULT
            }
        }
    }

    private fun mapRgbToSemantic(r: Int, g: Int, b: Int): TerminalSemanticColor {
        val maxVal = maxOf(r, g, b)
        val minVal = minOf(r, g, b)
        if (maxVal - minVal < 30) {
            return if (maxVal < 120) TerminalSemanticColor.MUTED else TerminalSemanticColor.PRIMARY
        }
        return when {
            r > 180 && g > 140 && b < 110 -> TerminalSemanticColor.WARNING
            r >= g && r >= b && r > 140 -> TerminalSemanticColor.DANGER
            g >= r && g >= b && g > 130 -> TerminalSemanticColor.SUCCESS
            b >= r && b >= g && g > 150 -> TerminalSemanticColor.INFO
            else -> TerminalSemanticColor.ACCENT
        }
    }

    private fun nextIdLocked(prefix: String): String = "$prefix-${nextChatId++}"

    private fun buildPlainText(chars: List<StyledChar>): String {
        if (chars.isEmpty()) return ""
        val sb = StringBuilder(chars.size)
        for (item in chars) sb.append(item.ch)
        return sb.toString()
    }

    private fun buildSpans(chars: List<StyledChar>): List<TerminalTextSpan> {
        if (chars.isEmpty()) return emptyList()
        val spans = mutableListOf<TerminalTextSpan>()
        var activeStyle = chars[0].style
        val sb = StringBuilder()
        for (item in chars) {
            if (item.style == activeStyle) {
                sb.append(item.ch)
            } else {
                spans.add(
                    TerminalTextSpan(
                        text = sb.toString(),
                        color = activeStyle.color,
                        bold = activeStyle.bold,
                        dim = activeStyle.dim,
                        underline = activeStyle.underline,
                    ),
                )
                sb.setLength(0)
                activeStyle = item.style
                sb.append(item.ch)
            }
        }
        if (sb.isNotEmpty()) {
            spans.add(
                TerminalTextSpan(
                    text = sb.toString(),
                    color = activeStyle.color,
                    bold = activeStyle.bold,
                    dim = activeStyle.dim,
                    underline = activeStyle.underline,
                ),
            )
        }
        return spans
    }

    private fun matchToolHeader(trimmed: String): Pair<String, String>? {
        val m = TOOL_HEADER_REGEX.matchEntire(trimmed)
        if (m != null) {
            val name = m.groupValues[1].trim()
            val summary = m.groupValues[2].trim().ifEmpty { name }
            if (name.isNotEmpty()) return name to summary
        }
        val sym = TOOL_SYMBOL_REGEX.matchEntire(trimmed)
        if (sym != null) {
            val name = sym.groupValues[1].trim()
            val summary = sym.groupValues[2].trim().ifEmpty { trimmed }
            if (name.isNotEmpty()) return name to summary
        }
        return null
    }

    private fun inferInitialToolStatus(summary: String): ToolCallStatus {
        val lower = summary.lowercase(Locale.US)
        return when {
            lower.contains("failed") || lower.contains("error") -> ToolCallStatus.FAILED
            lower.contains("running") || lower.contains("starting") -> ToolCallStatus.RUNNING
            else -> ToolCallStatus.COMPLETED
        }
    }

    private fun isToolContinuationLine(raw: String, trimmed: String): Boolean {
        return raw.startsWith("  ") ||
            raw.startsWith("\t") ||
            trimmed.startsWith("\u23BF") ||
            trimmed.startsWith("| ")
    }

    private fun matchErrorOrWarning(
        trimmed: String,
        hasDangerColor: Boolean,
    ): Pair<String, SessionErrorSeverity>? {
        if (WARNING_LINE_REGEX.containsMatchIn(trimmed)) {
            val title = trimmed.substringBefore(':').ifBlank { text.get(R.string.sessions_parser_warning) }.take(64)
            return title to SessionErrorSeverity.WARNING
        }
        if (ERROR_LINE_REGEX.containsMatchIn(trimmed) || hasDangerColor) {
            val errorLabel = text.get(R.string.sessions_parser_error)
            val title = when {
                trimmed.startsWith("[ERR]") -> errorLabel
                trimmed.contains(':') -> trimmed.substringBefore(':').trim().ifBlank { errorLabel }.take(64)
                else -> errorLabel
            }
            return title to SessionErrorSeverity.ERROR
        }
        return null
    }

    private fun isErrorContinuationLine(raw: String, trimmed: String): Boolean {
        return raw.startsWith("  ") ||
            raw.startsWith("\t") ||
            trimmed.startsWith("at ") ||
            trimmed.startsWith("File \"") ||
            trimmed.startsWith("Caused by:")
    }

    private fun extractInlinePromptChips(
        trimmed: String,
        seq: Long,
        timestampUtc: String,
        idPrefix: String = "chip",
    ): List<SessionChatItem.QuickPromptChip> {
        val lower = trimmed.lowercase(Locale.US)
        return when {
            lower.contains("[y/n/a]") || lower.contains("(y/n/a)") -> listOf(
                SessionChatItem.QuickPromptChip("$idPrefix-y", seq, timestampUtc, text.get(R.string.sessions_parser_chip_yes), "y"),
                SessionChatItem.QuickPromptChip("$idPrefix-n", seq, timestampUtc, text.get(R.string.sessions_parser_chip_no), "n"),
                SessionChatItem.QuickPromptChip("$idPrefix-a", seq, timestampUtc, text.get(R.string.sessions_parser_chip_all), "a"),
            )

            lower.contains("[y/n]") || lower.contains("(y/n)") -> listOf(
                SessionChatItem.QuickPromptChip("$idPrefix-y", seq, timestampUtc, text.get(R.string.sessions_parser_chip_yes), "y"),
                SessionChatItem.QuickPromptChip("$idPrefix-n", seq, timestampUtc, text.get(R.string.sessions_parser_chip_no), "n"),
            )

            lower.contains("(yes/no)") || lower.contains("[yes/no]") -> listOf(
                SessionChatItem.QuickPromptChip("$idPrefix-yes", seq, timestampUtc, text.get(R.string.sessions_parser_chip_yes), "yes"),
                SessionChatItem.QuickPromptChip("$idPrefix-no", seq, timestampUtc, text.get(R.string.sessions_parser_chip_no), "no"),
            )

            lower.contains("press enter") || lower.contains("hit enter") -> listOf(
                SessionChatItem.QuickPromptChip(
                    id = "$idPrefix-enter",
                    seq = seq,
                    timestampUtc = timestampUtc,
                    label = "Enter",
                    inputText = "",
                    specialKey = RemoteSessionSpecialKey.ENTER,
                ),
            )

            else -> emptyList()
        }
    }

    companion object {
        private const val MAX_CURSOR_PARAMETER = 32_767
        private const val MAX_ESCAPE_SEQUENCE_CHARS = 512
        private const val MAX_PROSE_MESSAGE_CHARS = 2_000
        private const val MAX_QUICK_CHIPS = 6

        private val TOOL_HEADER_REGEX = Regex(
            """^(?:\[TOOL]|Tool call:|Tool:|Running tool:|Calling)\s+([A-Za-z0-9_./-]+(?::[A-Za-z0-9_./-]+)*)(?:\s*[:(-]\s*(.*)|\s+(.*))?$""",
            RegexOption.IGNORE_CASE,
        )
        private val TOOL_SYMBOL_REGEX = Regex(
            """^[\u25CF\u25B6\u2699]\s*([A-Za-z0-9_.:/-]+)\s*(?:\((.*)\)|[:\s]+(.*))?$""",
        )
        private val ERROR_LINE_REGEX = Regex(
            """^(?:\[ERR]|ERROR:|Error:|FATAL:|Exception:|Traceback \(most recent call last\):|FAIL:|FAILED:|Build FAILED|Unhandled exception|[\u2717\u2716]\s)""",
        )
        private val WARNING_LINE_REGEX = Regex(
            """^(?:\[WARN]|WARN:|Warning:)""",
        )
        private val NUMBERED_OPTION_REGEX = Regex(
            """^([1-9])[.)]\s+(.+)$""",
        )
    }
}
