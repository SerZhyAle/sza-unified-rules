package com.sza.pqcontrol.reader

import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.R

enum class SpecChipKind {
    STATUS,
    COMPLEXITY,
    CREATED,
    STAGE,
    TRUNCATED,
    OTHER,
}

data class SpecMetadataChip(
    val label: String,
    val value: String,
    val kind: SpecChipKind,
)

sealed interface MarkdownInlineSpan {
    data class Plain(val text: String) : MarkdownInlineSpan
    data class Bold(val text: String) : MarkdownInlineSpan
    data class Italic(val text: String) : MarkdownInlineSpan
    data class Code(val text: String) : MarkdownInlineSpan
    data class Link(val label: String, val target: String) : MarkdownInlineSpan
}

enum class MarkdownTableAlignment {
    LEFT,
    CENTER,
    RIGHT,
}

data class MarkdownListItem(
    val spans: List<MarkdownInlineSpan>,
    val checked: Boolean? = null,
    val indentLevel: Int = 0,
)

data class MarkdownNumberedItem(
    val number: Int,
    val spans: List<MarkdownInlineSpan>,
)

sealed interface MarkdownBlock {
    data class Heading(
        val level: Int,
        val text: String,
        val spans: List<MarkdownInlineSpan>,
    ) : MarkdownBlock

    data class Paragraph(
        val spans: List<MarkdownInlineSpan>,
    ) : MarkdownBlock

    data class BulletList(
        val items: List<MarkdownListItem>,
    ) : MarkdownBlock

    data class NumberedList(
        val items: List<MarkdownNumberedItem>,
    ) : MarkdownBlock

    data class Blockquote(
        val lines: List<List<MarkdownInlineSpan>>,
    ) : MarkdownBlock

    data class CodeBlock(
        val language: String,
        val code: String,
    ) : MarkdownBlock

    data class Table(
        val headers: List<String>,
        val alignments: List<MarkdownTableAlignment>,
        val rows: List<List<String>>,
    ) : MarkdownBlock

    data object HorizontalRule : MarkdownBlock
}

data class ParsedMarkdownSpec(
    val title: String,
    val metadataChips: List<SpecMetadataChip>,
    val blocks: List<MarkdownBlock>,
    val wasLineCapped: Boolean = false,
)

/**
 * Pure-Kotlin read-only Markdown AST and GFM table parser for ticket specifications.
 * Keeps mobile spec viewing fast and bounded without exposing raw editing.
 */
object MarkdownSpecParser {
    const val MAX_PARSED_LINES = 4000

    private val headingRegex = Regex("""^(#{1,6})\s+(.+?)\s*#*\s*$""")
    private val metadataRegex = Regex("""^\*\*([^*:]+?):\*\*\s*(.+?)\s*$""")
    private val fenceOpenRegex = Regex("""^(`{3,}|~{3,})(.*)$""")
    private val horizontalRuleRegex = Regex("""^\s*(?:-\s*){3,}$|^\s*(?:\*\s*){3,}$|^\s*(?:_\s*){3,}$""")
    private val bulletRegex = Regex("""^(\s*)[-*+]\s+(.*)$""")
    private val checkboxRegex = Regex("""^\[([ xX])\]\s+(.*)$""")
    private val numberedRegex = Regex("""^\s*(\d+)[.)]\s+(.*)$""")
    private val blockquoteRegex = Regex("""^\s*>\s?(.*)$""")
    private val separatorCellRegex = Regex("""^:?-{1,}:?$""")

    fun parse(
        appText: AppText,
        markdown: String,
        fallbackTitle: String = "",
        fallbackStatus: String = "",
        isTruncated: Boolean = false,
    ): ParsedMarkdownSpec {
        val normalized = markdown.replace("\r\n", "\n").replace('\r', '\n')
        val allLines = if (normalized.isEmpty()) emptyList() else normalized.split('\n')
        val wasLineCapped = allLines.size > MAX_PARSED_LINES
        val lines = if (wasLineCapped) allLines.take(MAX_PARSED_LINES) else allLines

        var extractedTitle = ""
        val chips = mutableListOf<SpecMetadataChip>()
        val seenChipKeys = mutableSetOf<String>()
        val blocks = mutableListOf<MarkdownBlock>()

        fun addChip(label: String, value: String, kind: SpecChipKind) {
            val cleanLabel = label.trim()
            val cleanValue = value.trim()
            if (cleanLabel.isEmpty() || cleanValue.isEmpty()) return
            val key = cleanLabel.lowercase()
            if (seenChipKeys.add(key)) {
                chips.add(
                    SpecMetadataChip(
                        label = localizeHeaderChipLabel(appText, cleanLabel),
                        value = cleanValue,
                        kind = kind,
                    ),
                )
            }
        }

        var inHeaderZone = true
        var index = 0

        while (index < lines.size) {
            val line = lines[index]
            val trimmed = line.trim()

            if (trimmed.isEmpty()) {
                index++
                continue
            }

            // Capture leading H1 as document title when not already extracted.
            if (inHeaderZone && extractedTitle.isEmpty()) {
                val hMatch = headingRegex.matchEntire(trimmed)
                if (hMatch != null && hMatch.groupValues[1].length == 1) {
                    extractedTitle = hMatch.groupValues[2].trim()
                    index++
                    continue
                }
            }

            // Capture leading metadata lines (**Status:**, **Complexity:**, etc.) as chips.
            if (inHeaderZone) {
                val metaMatch = metadataRegex.matchEntire(trimmed)
                if (metaMatch != null) {
                    val label = metaMatch.groupValues[1].trim()
                    val value = metaMatch.groupValues[2].trim()
                    val kind = classifyChipKind(label)
                    if (kind != SpecChipKind.OTHER || isKnownHeaderLabel(label)) {
                        addChip(label, value, kind)
                        index++
                        continue
                    }
                }
                inHeaderZone = false
            }

            // Fenced code block.
            val fenceMatch = fenceOpenRegex.matchEntire(trimmed)
            if (fenceMatch != null) {
                val fence = fenceMatch.groupValues[1]
                val fenceChar = fence[0]
                val fenceLen = fence.length
                val language = fenceMatch.groupValues[2].trim()
                val codeLines = mutableListOf<String>()
                index++
                while (index < lines.size) {
                    val candidate = lines[index]
                    val candidateTrimmed = candidate.trim()
                    val isClose = candidateTrimmed.length >= fenceLen &&
                        candidateTrimmed.all { it == fenceChar }
                    if (isClose) {
                        index++
                        break
                    }
                    codeLines.add(candidate)
                    index++
                }
                blocks.add(
                    MarkdownBlock.CodeBlock(
                        language = language,
                        code = codeLines.joinToString("\n"),
                    ),
                )
                continue
            }

            // Horizontal rule.
            if (horizontalRuleRegex.matches(trimmed)) {
                blocks.add(MarkdownBlock.HorizontalRule)
                index++
                continue
            }

            // ATX heading.
            val headingMatch = headingRegex.matchEntire(trimmed)
            if (headingMatch != null) {
                val level = headingMatch.groupValues[1].length.coerceIn(1, 6)
                val rawText = headingMatch.groupValues[2].trim()
                blocks.add(
                    MarkdownBlock.Heading(
                        level = level,
                        text = rawText,
                        spans = parseInline(rawText),
                    ),
                )
                index++
                continue
            }

            // GFM pipe table (header row + separator row).
            if (line.contains('|') && index + 1 < lines.size) {
                val headerCells = splitTableCells(line)
                if (headerCells.isNotEmpty()) {
                    val alignments = parseTableSeparator(lines[index + 1], headerCells.size)
                    if (alignments != null) {
                        index += 2
                        val rows = mutableListOf<List<String>>()
                        while (index < lines.size) {
                            val rowLine = lines[index]
                            if (rowLine.isBlank() || !rowLine.contains('|')) break
                            val rawCells = splitTableCells(rowLine)
                            if (rawCells.isEmpty()) break
                            rows.add(normalizeRow(rawCells, headerCells.size))
                            index++
                        }
                        blocks.add(
                            MarkdownBlock.Table(
                                headers = headerCells,
                                alignments = alignments,
                                rows = rows,
                            ),
                        )
                        continue
                    }
                }
            }

            // Blockquote.
            if (blockquoteRegex.matches(line)) {
                val quoteLines = mutableListOf<List<MarkdownInlineSpan>>()
                while (index < lines.size) {
                    val bqMatch = blockquoteRegex.matchEntire(lines[index]) ?: break
                    quoteLines.add(parseInline(bqMatch.groupValues[1]))
                    index++
                }
                blocks.add(MarkdownBlock.Blockquote(lines = quoteLines))
                continue
            }

            // Bullet list (including task checkboxes).
            if (bulletRegex.matches(line)) {
                val items = mutableListOf<MarkdownListItem>()
                while (index < lines.size) {
                    val bMatch = bulletRegex.matchEntire(lines[index]) ?: break
                    val leadingSpaces = bMatch.groupValues[1].replace("\t", "  ").length
                    val indentLevel = (leadingSpaces / 2).coerceAtMost(4)
                    val body = bMatch.groupValues[2]
                    val cbMatch = checkboxRegex.matchEntire(body)
                    if (cbMatch != null) {
                        val isChecked = cbMatch.groupValues[1].equals("x", ignoreCase = true)
                        items.add(
                            MarkdownListItem(
                                spans = parseInline(cbMatch.groupValues[2]),
                                checked = isChecked,
                                indentLevel = indentLevel,
                            ),
                        )
                    } else {
                        items.add(
                            MarkdownListItem(
                                spans = parseInline(body),
                                checked = null,
                                indentLevel = indentLevel,
                            ),
                        )
                    }
                    index++
                }
                blocks.add(MarkdownBlock.BulletList(items = items))
                continue
            }

            // Numbered list.
            if (numberedRegex.matches(line)) {
                val items = mutableListOf<MarkdownNumberedItem>()
                while (index < lines.size) {
                    val nMatch = numberedRegex.matchEntire(lines[index]) ?: break
                    val number = nMatch.groupValues[1].toIntOrNull() ?: (items.size + 1)
                    items.add(
                        MarkdownNumberedItem(
                            number = number,
                            spans = parseInline(nMatch.groupValues[2]),
                        ),
                    )
                    index++
                }
                blocks.add(MarkdownBlock.NumberedList(items = items))
                continue
            }

            // Paragraph (collect contiguous ordinary text lines).
            val paragraphLines = mutableListOf<String>()
            while (index < lines.size) {
                val pLine = lines[index]
                val pTrimmed = pLine.trim()
                if (pTrimmed.isEmpty()) break
                if (paragraphLines.isNotEmpty() && isBlockStart(lines, index)) break
                paragraphLines.add(pTrimmed)
                index++
            }
            if (paragraphLines.isNotEmpty()) {
                blocks.add(MarkdownBlock.Paragraph(spans = parseInline(paragraphLines.joinToString(" "))))
            }
        }

        if (fallbackStatus.isNotBlank() && "status" !in seenChipKeys) {
            addChip("Status", fallbackStatus, SpecChipKind.STATUS)
        }
        if (isTruncated || wasLineCapped) {
            addChip("View", appText.get(R.string.rd_truncated), SpecChipKind.TRUNCATED)
        }

        val finalTitle = extractedTitle.ifBlank { fallbackTitle.trim() }
        return ParsedMarkdownSpec(
            title = finalTitle,
            metadataChips = chips,
            blocks = blocks,
            wasLineCapped = wasLineCapped,
        )
    }

    fun parseInline(text: String): List<MarkdownInlineSpan> {
        if (text.isEmpty()) return emptyList()
        val spans = mutableListOf<MarkdownInlineSpan>()
        val plain = StringBuilder()

        fun flushPlain() {
            if (plain.isNotEmpty()) {
                spans.add(MarkdownInlineSpan.Plain(plain.toString()))
                plain.setLength(0)
            }
        }

        var i = 0
        while (i < text.length) {
            val ch = text[i]
            when {
                ch == '`' -> {
                    val close = text.indexOf('`', startIndex = i + 1)
                    if (close > i + 1) {
                        flushPlain()
                        spans.add(MarkdownInlineSpan.Code(text.substring(i + 1, close)))
                        i = close + 1
                    } else {
                        plain.append(ch)
                        i++
                    }
                }

                ch == '*' && i + 1 < text.length && text[i + 1] == '*' -> {
                    val close = text.indexOf("**", startIndex = i + 2)
                    if (close > i + 2) {
                        flushPlain()
                        spans.add(MarkdownInlineSpan.Bold(text.substring(i + 2, close)))
                        i = close + 2
                    } else {
                        plain.append("**")
                        i += 2
                    }
                }

                ch == '*' -> {
                    val close = text.indexOf('*', startIndex = i + 1)
                    if (close > i + 1) {
                        flushPlain()
                        spans.add(MarkdownInlineSpan.Italic(text.substring(i + 1, close)))
                        i = close + 1
                    } else {
                        plain.append(ch)
                        i++
                    }
                }

                ch == '[' -> {
                    val closeBracket = text.indexOf(']', startIndex = i + 1)
                    if (closeBracket > i + 1 && closeBracket + 1 < text.length && text[closeBracket + 1] == '(') {
                        val closeParen = text.indexOf(')', startIndex = closeBracket + 2)
                        if (closeParen > closeBracket + 2) {
                            flushPlain()
                            val label = text.substring(i + 1, closeBracket)
                            val target = text.substring(closeBracket + 2, closeParen)
                            spans.add(MarkdownInlineSpan.Link(label = label, target = target))
                            i = closeParen + 1
                        } else {
                            plain.append(ch)
                            i++
                        }
                    } else {
                        plain.append(ch)
                        i++
                    }
                }

                else -> {
                    plain.append(ch)
                    i++
                }
            }
        }
        flushPlain()
        return spans
    }

    fun splitTableCells(line: String): List<String> {
        var trimmed = line.trim()
        if (!trimmed.contains('|')) return emptyList()
        if (trimmed.startsWith('|')) {
            trimmed = trimmed.substring(1)
        }
        if (trimmed.endsWith('|') && !isEscapedPipeAtEnd(trimmed)) {
            trimmed = trimmed.substring(0, trimmed.length - 1)
        }

        val cells = mutableListOf<String>()
        val current = StringBuilder()
        var i = 0
        while (i < trimmed.length) {
            val ch = trimmed[i]
            if (ch == '\\' && i + 1 < trimmed.length && trimmed[i + 1] == '|') {
                current.append('|')
                i += 2
            } else if (ch == '|') {
                cells.add(current.toString().trim())
                current.setLength(0)
                i++
            } else {
                current.append(ch)
                i++
            }
        }
        cells.add(current.toString().trim())
        return cells
    }

    fun parseTableSeparator(
        line: String,
        expectedColumns: Int,
    ): List<MarkdownTableAlignment>? {
        if (expectedColumns <= 0) return null
        val cells = splitTableCells(line)
        if (cells.size < expectedColumns) return null
        val alignments = mutableListOf<MarkdownTableAlignment>()
        for (i in 0 until expectedColumns) {
            val token = cells[i].replace(" ", "")
            if (!separatorCellRegex.matches(token)) return null
            val startsColon = token.startsWith(':')
            val endsColon = token.endsWith(':')
            alignments.add(
                when {
                    startsColon && endsColon -> MarkdownTableAlignment.CENTER
                    endsColon -> MarkdownTableAlignment.RIGHT
                    else -> MarkdownTableAlignment.LEFT
                },
            )
        }
        return alignments
    }

    private fun isEscapedPipeAtEnd(text: String): Boolean {
        var slashCount = 0
        var i = text.length - 2
        while (i >= 0 && text[i] == '\\') {
            slashCount++
            i--
        }
        return slashCount % 2 == 1
    }

    private fun normalizeRow(rawCells: List<String>, columnCount: Int): List<String> {
        if (rawCells.size == columnCount) return rawCells
        if (rawCells.size > columnCount) return rawCells.take(columnCount)
        return rawCells + List(columnCount - rawCells.size) { "" }
    }

    private fun isBlockStart(lines: List<String>, index: Int): Boolean {
        val line = lines[index]
        val trimmed = line.trim()
        if (fenceOpenRegex.matches(trimmed)) return true
        if (horizontalRuleRegex.matches(trimmed)) return true
        if (headingRegex.matches(trimmed)) return true
        if (blockquoteRegex.matches(line)) return true
        if (bulletRegex.matches(line)) return true
        if (numberedRegex.matches(line)) return true
        if (line.contains('|') && index + 1 < lines.size) {
            val headerCells = splitTableCells(line)
            if (headerCells.isNotEmpty() && parseTableSeparator(lines[index + 1], headerCells.size) != null) {
                return true
            }
        }
        return false
    }

    private fun classifyChipKind(label: String): SpecChipKind = when (label.lowercase()) {
        "status" -> SpecChipKind.STATUS
        "complexity" -> SpecChipKind.COMPLEXITY
        "created" -> SpecChipKind.CREATED
        "stage" -> SpecChipKind.STAGE
        else -> SpecChipKind.OTHER
    }

    private fun isKnownHeaderLabel(label: String): Boolean = when (label.lowercase()) {
        "status note", "priority", "tier", "type", "owner", "package" -> true
        else -> false
    }

    private fun localizeHeaderChipLabel(appText: AppText, label: String): String = when (label.lowercase()) {
        "status" -> appText.get(R.string.rd_chip_status)
        "complexity" -> appText.get(R.string.rd_chip_complexity)
        "created" -> appText.get(R.string.rd_chip_created)
        "stage" -> appText.get(R.string.rd_chip_stage)
        "status note" -> appText.get(R.string.rd_chip_status_note)
        "priority" -> appText.get(R.string.rd_chip_priority)
        "tier" -> appText.get(R.string.rd_chip_tier)
        "type" -> appText.get(R.string.rd_chip_type)
        "owner" -> appText.get(R.string.rd_chip_owner)
        "package" -> appText.get(R.string.rd_chip_package)
        "view" -> appText.get(R.string.rd_chip_view)
        else -> label
    }
}
