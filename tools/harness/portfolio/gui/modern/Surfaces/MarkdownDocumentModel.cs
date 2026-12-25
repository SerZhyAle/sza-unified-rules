#nullable enable
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Surfaces
{
    public enum MarkdownBlockKind
    {
        Heading = 0,
        Paragraph = 1,
        ListItem = 2,
        CodeBlock = 3,
        Table = 4,
        BlockQuote = 5,
        HorizontalRule = 6
    }

    public enum MarkdownInlineKind
    {
        Text = 0,
        Bold = 1,
        Italic = 2,
        Code = 3,
        Link = 4
    }

    public enum MarkdownColumnAlign
    {
        Left = 0,
        Center = 1,
        Right = 2
    }

    public sealed class MarkdownInline
    {
        public MarkdownInlineKind Kind { get; }
        public string Text { get; }
        public string? Target { get; }

        public MarkdownInline(MarkdownInlineKind kind, string text, string? target = null)
        {
            Kind = kind;
            Text = text ?? string.Empty;
            Target = target;
        }
    }

    public sealed class MarkdownTable
    {
        public IReadOnlyList<string> Headers { get; }
        public IReadOnlyList<MarkdownColumnAlign> Alignments { get; }
        public IReadOnlyList<IReadOnlyList<string>> Rows { get; }

        public MarkdownTable(
            IReadOnlyList<string> headers,
            IReadOnlyList<MarkdownColumnAlign> alignments,
            IReadOnlyList<IReadOnlyList<string>> rows)
        {
            Headers = headers;
            Alignments = alignments;
            Rows = rows;
        }
    }

    public sealed class MarkdownBlock
    {
        public MarkdownBlockKind Kind { get; init; }
        public int Level { get; init; }
        public int IndentLevel { get; init; }
        public bool IsOrdered { get; init; }
        public int? OrderedIndex { get; init; }
        public bool? IsChecked { get; init; }
        public string Language { get; init; } = string.Empty;
        public string RawText { get; init; } = string.Empty;
        public IReadOnlyList<MarkdownInline> Inlines { get; init; } = Array.Empty<MarkdownInline>();
        public MarkdownTable? Table { get; init; }
    }

    public sealed class MarkdownLinkRef
    {
        public int BlockIndex { get; }
        public string Label { get; }
        public string Target { get; }

        public MarkdownLinkRef(int blockIndex, string label, string target)
        {
            BlockIndex = blockIndex;
            Label = label ?? string.Empty;
            Target = target ?? string.Empty;
        }
    }

    public sealed class MarkdownSearchHit
    {
        public int BlockIndex { get; }
        public int StartOffset { get; }
        public int Length { get; }
        public string Preview { get; }

        public MarkdownSearchHit(int blockIndex, int startOffset, int length, string preview)
        {
            BlockIndex = blockIndex;
            StartOffset = startOffset;
            Length = length;
            Preview = preview ?? string.Empty;
        }
    }

    public sealed class MarkdownDocument
    {
        public string Source { get; }
        public IReadOnlyList<MarkdownBlock> Blocks { get; }
        public IReadOnlyList<MarkdownLinkRef> Links { get; }
        public int HeadingCount => Blocks.Count(b => b.Kind == MarkdownBlockKind.Heading);
        public int TableCount => Blocks.Count(b => b.Kind == MarkdownBlockKind.Table);
        public int CodeBlockCount => Blocks.Count(b => b.Kind == MarkdownBlockKind.CodeBlock);

        public MarkdownDocument(string source, IReadOnlyList<MarkdownBlock> blocks, IReadOnlyList<MarkdownLinkRef> links)
        {
            Source = source ?? string.Empty;
            Blocks = blocks;
            Links = links;
        }
    }

    public sealed class MarkdownLinkActivatedEventArgs : EventArgs
    {
        public MarkdownLinkRef Link { get; }

        public MarkdownLinkActivatedEventArgs(MarkdownLinkRef link)
        {
            Link = link;
        }
    }

    public static class MarkdownDocumentParser
    {
        private static readonly Regex HeadingRegex = new Regex(@"^(#{1,6})\s+(.+?)\s*#*$", RegexOptions.Compiled);
        private static readonly Regex RuleRegex = new Regex(@"^(?:---+|\*\*\*+|___+)\s*$", RegexOptions.Compiled);
        private static readonly Regex FenceRegex = new Regex(@"^(`{3,}|~{3,})\s*([A-Za-z0-9_+#.-]*)\s*$", RegexOptions.Compiled);
        private static readonly Regex TaskListRegex = new Regex(@"^(\s*)[-*+]\s+\[([ xX])\]\s+(.*)$", RegexOptions.Compiled);
        private static readonly Regex UnorderedListRegex = new Regex(@"^(\s*)[-*+]\s+(.*)$", RegexOptions.Compiled);
        private static readonly Regex OrderedListRegex = new Regex(@"^(\s*)(\d+)\.\s+(.*)$", RegexOptions.Compiled);
        private static readonly Regex InlineRegex = new Regex(
            @"`([^`]+)`|\[([^\]]+)\]\(([^)\s]+)\)|\*\*([^*]+)\*\*|\*([^*]+)\*|((?:https?|file)://[^\s<>()]+)",
            RegexOptions.Compiled);

        public static MarkdownDocument Parse(string? markdown)
        {
            string source = (markdown ?? string.Empty).Replace("\r\n", "\n").Replace('\r', '\n');
            string[] lines = source.Length == 0 ? Array.Empty<string>() : source.Split('\n');
            var blocks = new List<MarkdownBlock>();
            var links = new List<MarkdownLinkRef>();

            int i = 0;
            while (i < lines.Length)
            {
                string line = lines[i];
                string trimmed = line.Trim();
                if (trimmed.Length == 0)
                {
                    i++;
                    continue;
                }

                // Fenced code block
                Match fenceMatch = FenceRegex.Match(trimmed);
                if (fenceMatch.Success)
                {
                    string marker = fenceMatch.Groups[1].Value;
                    string language = fenceMatch.Groups[2].Value;
                    var codeLines = new List<string>();
                    i++;
                    while (i < lines.Length && !lines[i].Trim().StartsWith(marker, StringComparison.Ordinal))
                    {
                        codeLines.Add(lines[i]);
                        i++;
                    }
                    if (i < lines.Length)
                    {
                        i++;
                    }
                    blocks.Add(new MarkdownBlock
                    {
                        Kind = MarkdownBlockKind.CodeBlock,
                        Language = language,
                        RawText = string.Join("\n", codeLines)
                    });
                    continue;
                }

                // Horizontal rule
                if (RuleRegex.IsMatch(trimmed))
                {
                    blocks.Add(new MarkdownBlock
                    {
                        Kind = MarkdownBlockKind.HorizontalRule,
                        RawText = trimmed
                    });
                    i++;
                    continue;
                }

                // ATX heading
                Match headingMatch = HeadingRegex.Match(trimmed);
                if (headingMatch.Success)
                {
                    string text = headingMatch.Groups[2].Value.Trim();
                    int blockIndex = blocks.Count;
                    IReadOnlyList<MarkdownInline> inlines = ParseInlines(text, blockIndex, links);
                    blocks.Add(new MarkdownBlock
                    {
                        Kind = MarkdownBlockKind.Heading,
                        Level = headingMatch.Groups[1].Value.Length,
                        RawText = text,
                        Inlines = inlines
                    });
                    i++;
                    continue;
                }

                // GFM pipe table
                if (trimmed.Contains('|') && i + 1 < lines.Length && IsTableSeparator(lines[i + 1]))
                {
                    string[] headers = SplitTableRow(trimmed);
                    MarkdownColumnAlign[] alignments = ParseTableAlignments(lines[i + 1], headers.Length);
                    var rows = new List<IReadOnlyList<string>>();
                    i += 2;
                    while (i < lines.Length)
                    {
                        string rowTrim = lines[i].Trim();
                        if (rowTrim.Length == 0 || !rowTrim.Contains('|'))
                        {
                            break;
                        }
                        string[] cells = SplitTableRow(rowTrim);
                        var padded = new string[headers.Length];
                        for (int c = 0; c < headers.Length; c++)
                        {
                            padded[c] = c < cells.Length ? cells[c] : string.Empty;
                        }
                        rows.Add(padded);
                        i++;
                    }
                    blocks.Add(new MarkdownBlock
                    {
                        Kind = MarkdownBlockKind.Table,
                        RawText = string.Join(" | ", headers) + (rows.Count > 0 ? "\n" + string.Join("\n", rows.Select(r => string.Join(" | ", r))) : string.Empty),
                        Table = new MarkdownTable(headers, alignments, rows)
                    });
                    continue;
                }

                // Block quote
                if (trimmed.StartsWith(">", StringComparison.Ordinal))
                {
                    var quoteLines = new List<string>();
                    while (i < lines.Length && lines[i].Trim().StartsWith(">", StringComparison.Ordinal))
                    {
                        string q = lines[i].Trim().Substring(1).TrimStart();
                        quoteLines.Add(q);
                        i++;
                    }
                    string quoteText = string.Join(" ", quoteLines);
                    int blockIndex = blocks.Count;
                    blocks.Add(new MarkdownBlock
                    {
                        Kind = MarkdownBlockKind.BlockQuote,
                        RawText = quoteText,
                        Inlines = ParseInlines(quoteText, blockIndex, links)
                    });
                    continue;
                }

                // Task list item
                Match taskMatch = TaskListRegex.Match(line);
                if (taskMatch.Success)
                {
                    int indent = taskMatch.Groups[1].Value.Length / 2;
                    bool isChecked = string.Equals(taskMatch.Groups[2].Value, "x", StringComparison.OrdinalIgnoreCase);
                    string text = taskMatch.Groups[3].Value.Trim();
                    int blockIndex = blocks.Count;
                    blocks.Add(new MarkdownBlock
                    {
                        Kind = MarkdownBlockKind.ListItem,
                        IndentLevel = indent,
                        IsChecked = isChecked,
                        RawText = text,
                        Inlines = ParseInlines(text, blockIndex, links)
                    });
                    i++;
                    continue;
                }

                // Unordered list item
                Match ulMatch = UnorderedListRegex.Match(line);
                if (ulMatch.Success)
                {
                    int indent = ulMatch.Groups[1].Value.Length / 2;
                    string text = ulMatch.Groups[2].Value.Trim();
                    int blockIndex = blocks.Count;
                    blocks.Add(new MarkdownBlock
                    {
                        Kind = MarkdownBlockKind.ListItem,
                        IndentLevel = indent,
                        RawText = text,
                        Inlines = ParseInlines(text, blockIndex, links)
                    });
                    i++;
                    continue;
                }

                // Ordered list item
                Match olMatch = OrderedListRegex.Match(line);
                if (olMatch.Success)
                {
                    int indent = olMatch.Groups[1].Value.Length / 2;
                    int number = int.TryParse(olMatch.Groups[2].Value, out int parsed) ? parsed : 1;
                    string text = olMatch.Groups[3].Value.Trim();
                    int blockIndex = blocks.Count;
                    blocks.Add(new MarkdownBlock
                    {
                        Kind = MarkdownBlockKind.ListItem,
                        IndentLevel = indent,
                        IsOrdered = true,
                        OrderedIndex = number,
                        RawText = text,
                        Inlines = ParseInlines(text, blockIndex, links)
                    });
                    i++;
                    continue;
                }

                // Paragraph (accumulate until blank line or block starter)
                var paraLines = new List<string> { trimmed };
                i++;
                while (i < lines.Length)
                {
                    string next = lines[i];
                    string nextTrim = next.Trim();
                    if (nextTrim.Length == 0 || IsBlockStart(next, nextTrim))
                    {
                        break;
                    }
                    paraLines.Add(nextTrim);
                    i++;
                }
                string paraText = string.Join(" ", paraLines);
                int pIndex = blocks.Count;
                blocks.Add(new MarkdownBlock
                {
                    Kind = MarkdownBlockKind.Paragraph,
                    RawText = paraText,
                    Inlines = ParseInlines(paraText, pIndex, links)
                });
            }

            return new MarkdownDocument(source, blocks, links);
        }

        private static bool IsBlockStart(string rawLine, string trimmed)
        {
            return HeadingRegex.IsMatch(trimmed)
                || FenceRegex.IsMatch(trimmed)
                || RuleRegex.IsMatch(trimmed)
                || trimmed.StartsWith(">", StringComparison.Ordinal)
                || TaskListRegex.IsMatch(rawLine)
                || UnorderedListRegex.IsMatch(rawLine)
                || OrderedListRegex.IsMatch(rawLine);
        }

        private static bool IsTableSeparator(string line)
        {
            string trimmed = line.Trim();
            if (!trimmed.Contains('|'))
            {
                return false;
            }
            string[] cells = SplitTableRow(trimmed);
            if (cells.Length == 0)
            {
                return false;
            }
            foreach (string cell in cells)
            {
                if (!Regex.IsMatch(cell, @"^:?-{3,}:?$"))
                {
                    return false;
                }
            }
            return true;
        }

        private static string[] SplitTableRow(string line)
        {
            string trimmed = line.Trim();
            if (trimmed.StartsWith("|", StringComparison.Ordinal))
            {
                trimmed = trimmed.Substring(1);
            }
            if (trimmed.EndsWith("|", StringComparison.Ordinal))
            {
                trimmed = trimmed.Substring(0, trimmed.Length - 1);
            }
            return trimmed.Split('|').Select(c => c.Trim()).ToArray();
        }

        private static MarkdownColumnAlign[] ParseTableAlignments(string line, int count)
        {
            string[] cells = SplitTableRow(line);
            var aligns = new MarkdownColumnAlign[count];
            for (int i = 0; i < count; i++)
            {
                string cell = i < cells.Length ? cells[i] : string.Empty;
                bool left = cell.StartsWith(":", StringComparison.Ordinal);
                bool right = cell.EndsWith(":", StringComparison.Ordinal);
                aligns[i] = (left && right)
                    ? MarkdownColumnAlign.Center
                    : (right ? MarkdownColumnAlign.Right : MarkdownColumnAlign.Left);
            }
            return aligns;
        }

        private static IReadOnlyList<MarkdownInline> ParseInlines(string text, int blockIndex, List<MarkdownLinkRef> links)
        {
            var result = new List<MarkdownInline>();
            int cursor = 0;
            foreach (Match m in InlineRegex.Matches(text))
            {
                if (m.Index > cursor)
                {
                    result.Add(new MarkdownInline(MarkdownInlineKind.Text, text.Substring(cursor, m.Index - cursor)));
                }

                if (m.Groups[1].Success)
                {
                    result.Add(new MarkdownInline(MarkdownInlineKind.Code, m.Groups[1].Value));
                }
                else if (m.Groups[2].Success)
                {
                    string label = m.Groups[2].Value;
                    string target = m.Groups[3].Value;
                    result.Add(new MarkdownInline(MarkdownInlineKind.Link, label, target));
                    links.Add(new MarkdownLinkRef(blockIndex, label, target));
                }
                else if (m.Groups[4].Success)
                {
                    result.Add(new MarkdownInline(MarkdownInlineKind.Bold, m.Groups[4].Value));
                }
                else if (m.Groups[5].Success)
                {
                    result.Add(new MarkdownInline(MarkdownInlineKind.Italic, m.Groups[5].Value));
                }
                else if (m.Groups[6].Success)
                {
                    string url = m.Groups[6].Value;
                    result.Add(new MarkdownInline(MarkdownInlineKind.Link, url, url));
                    links.Add(new MarkdownLinkRef(blockIndex, url, url));
                }

                cursor = m.Index + m.Length;
            }

            if (cursor < text.Length)
            {
                result.Add(new MarkdownInline(MarkdownInlineKind.Text, text.Substring(cursor)));
            }
            return result;
        }
    }

    public sealed class MarkdownSurfaceController : IRichSurfaceHost
    {
        private MarkdownDocument _document = new MarkdownDocument(string.Empty, Array.Empty<MarkdownBlock>(), Array.Empty<MarkdownLinkRef>());
        private readonly List<MarkdownSearchHit> _matches = new List<MarkdownSearchHit>();
        private string _searchQuery = string.Empty;
        private int _activeMatchIndex = -1;
        private int _focusedLinkIndex = -1;
        private int _scrollOffsetLines;
        private int _maxScrollLines;

        public MarkdownSurfaceController(string surfaceId = "markdown-viewer", string title = "Document viewer")
        {
            SurfaceId = string.IsNullOrWhiteSpace(surfaceId) ? "markdown-viewer" : surfaceId;
            Accessibility = new RichSurfaceAccessibility
            {
                AccessibleName = string.IsNullOrWhiteSpace(title) ? "Markdown document viewer" : title,
                AutomationId = "pq.surface." + SurfaceId,
                HelpTopicKey = "surface.markdown",
                KeyboardHint = "Up/Down/PageUp/PageDown scroll, Home/End jump, Ctrl+F search, F3/Shift+F3 next/previous match, Tab/Shift+Tab cycle links, Enter opens link."
            };
        }

        public string SurfaceId { get; }
        public RichSurfaceKind Kind => RichSurfaceKind.Markdown;
        public RichSurfaceAccessibility Accessibility { get; }
        public RichSurfaceThemeTokenMap ThemeTokens { get; private set; } = RichSurfaceThemeTokenMap.CreateDefault();
        public RichSurfaceMetricsSnapshot Metrics { get; private set; } = RichSurfaceMetricsSnapshot.Compact();
        public bool SupportsSearch => true;

        public MarkdownDocument Document => _document;
        public string SearchQuery => _searchQuery;
        public IReadOnlyList<MarkdownSearchHit> Matches => _matches;
        public int ActiveMatchIndex => _activeMatchIndex;
        public IReadOnlyList<MarkdownLinkRef> Links => _document.Links;
        public int FocusedLinkIndex => _focusedLinkIndex;
        public int ScrollOffsetLines => _scrollOffsetLines;

        public event EventHandler<MarkdownLinkActivatedEventArgs>? LinkActivated;
        public event EventHandler? ContentChanged;

        public void LoadMarkdown(string? markdown)
        {
            _document = MarkdownDocumentParser.Parse(markdown);
            _scrollOffsetLines = 0;
            _focusedLinkIndex = -1;
            _maxScrollLines = Math.Max(0, EstimateTotalLines() - 1);
            if (!string.IsNullOrEmpty(_searchQuery))
            {
                Search(_searchQuery);
            }
            else
            {
                _matches.Clear();
                _activeMatchIndex = -1;
            }
            UpdateLiveStatus();
            ContentChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetMaxScrollLines(int maxScrollLines)
        {
            _maxScrollLines = Math.Max(0, maxScrollLines);
            _scrollOffsetLines = Math.Clamp(_scrollOffsetLines, 0, _maxScrollLines);
        }

        public void ScrollByLines(int deltaLines)
        {
            _scrollOffsetLines = Math.Clamp(_scrollOffsetLines + deltaLines, 0, _maxScrollLines);
        }

        public void PageUp(int viewportLines = 20)
        {
            ScrollByLines(-Math.Max(1, viewportLines));
        }

        public void PageDown(int viewportLines = 20)
        {
            ScrollByLines(Math.Max(1, viewportLines));
        }

        public void ScrollToTop()
        {
            _scrollOffsetLines = 0;
        }

        public void ScrollToBottom()
        {
            _scrollOffsetLines = _maxScrollLines;
        }

        public bool ScrollToText(string? needle)
        {
            if (string.IsNullOrWhiteSpace(needle))
            {
                _scrollOffsetLines = 0;
                return false;
            }

            string target = needle.Trim();
            string hashTarget = target.StartsWith("#", StringComparison.Ordinal) ? target : "#" + target;
            int lineOffset = 0;

            foreach (MarkdownBlock block in _document.Blocks)
            {
                if (block.RawText.IndexOf(hashTarget, StringComparison.OrdinalIgnoreCase) >= 0
                    || block.RawText.IndexOf(target, StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    _scrollOffsetLines = Math.Clamp(lineOffset, 0, _maxScrollLines);
                    return true;
                }

                if (block.Kind == MarkdownBlockKind.Table && block.Table != null)
                {
                    lineOffset += 2 + block.Table.Rows.Count;
                }
                else
                {
                    lineOffset += Math.Max(1, block.RawText.Split('\n').Length + 1);
                }
            }

            _scrollOffsetLines = 0;
            return false;
        }

        public int Search(string? query, bool caseSensitive = false)
        {
            _matches.Clear();
            _searchQuery = query ?? string.Empty;
            _activeMatchIndex = -1;
            if (string.IsNullOrWhiteSpace(_searchQuery))
            {
                UpdateLiveStatus();
                return 0;
            }

            StringComparison cmp = caseSensitive ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;
            for (int b = 0; b < _document.Blocks.Count; b++)
            {
                string haystack = _document.Blocks[b].RawText;
                int index = 0;
                while ((index = haystack.IndexOf(_searchQuery, index, cmp)) >= 0)
                {
                    _matches.Add(new MarkdownSearchHit(b, index, _searchQuery.Length, haystack));
                    index += Math.Max(1, _searchQuery.Length);
                }
            }

            if (_matches.Count > 0)
            {
                _activeMatchIndex = 0;
            }
            UpdateLiveStatus();
            return _matches.Count;
        }

        public MarkdownSearchHit? NextMatch()
        {
            if (_matches.Count == 0)
            {
                return null;
            }
            _activeMatchIndex = (_activeMatchIndex + 1) % _matches.Count;
            UpdateLiveStatus();
            return _matches[_activeMatchIndex];
        }

        public MarkdownSearchHit? PreviousMatch()
        {
            if (_matches.Count == 0)
            {
                return null;
            }
            _activeMatchIndex = _activeMatchIndex <= 0 ? _matches.Count - 1 : _activeMatchIndex - 1;
            UpdateLiveStatus();
            return _matches[_activeMatchIndex];
        }

        public MarkdownLinkRef? FocusNextLink()
        {
            if (_document.Links.Count == 0)
            {
                return null;
            }
            _focusedLinkIndex = (_focusedLinkIndex + 1) % _document.Links.Count;
            return _document.Links[_focusedLinkIndex];
        }

        public MarkdownLinkRef? FocusPreviousLink()
        {
            if (_document.Links.Count == 0)
            {
                return null;
            }
            _focusedLinkIndex = _focusedLinkIndex <= 0 ? _document.Links.Count - 1 : _focusedLinkIndex - 1;
            return _document.Links[_focusedLinkIndex];
        }

        public bool ActivateFocusedLink()
        {
            if (_focusedLinkIndex < 0 || _focusedLinkIndex >= _document.Links.Count)
            {
                return false;
            }
            LinkActivated?.Invoke(this, new MarkdownLinkActivatedEventArgs(_document.Links[_focusedLinkIndex]));
            return true;
        }

        public void ApplyTheme(RichSurfaceThemeTokenMap tokens)
        {
            ThemeTokens = tokens ?? throw new ArgumentNullException(nameof(tokens));
        }

        public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics)
        {
            Metrics = metrics ?? throw new ArgumentNullException(nameof(metrics));
        }

        public string GetAccessibleSummary()
        {
            return $"{Accessibility.AccessibleName}: {_document.Blocks.Count} block(s), {_document.HeadingCount} heading(s), {_document.TableCount} table(s), {_document.CodeBlockCount} code block(s), {_document.Links.Count} link(s).";
        }

        private int EstimateTotalLines()
        {
            int lines = 0;
            foreach (MarkdownBlock b in _document.Blocks)
            {
                if (b.Kind == MarkdownBlockKind.Table && b.Table != null)
                {
                    lines += 2 + b.Table.Rows.Count;
                }
                else
                {
                    lines += Math.Max(1, b.RawText.Split('\n').Length + 1);
                }
            }
            return lines;
        }

        private void UpdateLiveStatus()
        {
            if (_matches.Count > 0 && _activeMatchIndex >= 0)
            {
                Accessibility.LiveStatusText = $"Match {_activeMatchIndex + 1} of {_matches.Count} for '{_searchQuery}'.";
            }
            else if (!string.IsNullOrWhiteSpace(_searchQuery))
            {
                Accessibility.LiveStatusText = $"No matches for '{_searchQuery}'.";
            }
            else
            {
                Accessibility.LiveStatusText = GetAccessibleSummary();
            }
        }
    }
}
