#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Raised when <see cref="TerminalLinkDetector"/> routes a clicked terminal reference.
    /// </summary>
    public sealed class TerminalReferenceRoutedEventArgs : EventArgs
    {
        public TerminalReferenceRoutedEventArgs(
            TerminalReferenceMatch match,
            TerminalReferenceContext? context,
            TerminalReferenceRouteResult result)
        {
            Match = match;
            Context = context;
            Result = result;
        }

        public TerminalReferenceMatch Match { get; }
        public TerminalReferenceContext? Context { get; }
        public TerminalReferenceRouteResult Result { get; }
    }

    /// <summary>
    /// Detects clickable portfolio ticket IDs (<c>[A-Z]{2,10}-\d{4}</c>, <c>S\d{4}</c>)
    /// and file references (<c>path:line</c>, <c>path:line:col</c>, <c>path#L123</c>)
    /// inside terminal output lines and dispatches clicks through <see cref="ITerminalReferenceRouter"/>.
    /// </summary>
    public sealed class TerminalLinkDetector
    {
        private static readonly Regex FileReferenceRegex = new Regex(
            @"(?<![A-Za-z0-9_:/\\])(?:file:///)?(?<path>(?:[A-Za-z]:[\\/]|(?:\.\.?[\\/]))?[A-Za-z0-9_.\-\\/\p{L}]+?\.[A-Za-z][A-Za-z0-9]{0,11})(?:(?:#L(?<hashLine>\d{1,7})(?:-L?(?<hashEndLine>\d{1,7}))?)|(?::(?<colonLine>\d{1,7})(?::(?<colonCol>\d{1,5}))?))(?![A-Za-z0-9_])",
            RegexOptions.Compiled | RegexOptions.CultureInvariant);

        private static readonly Regex TicketIdRegex = new Regex(
            @"(?<![A-Za-z0-9])(?:[A-Z]{2,10}-\d{4}|S\d{4})(?![A-Za-z0-9])",
            RegexOptions.Compiled | RegexOptions.CultureInvariant);

        private ITerminalReferenceRouter _router;

        public TerminalLinkDetector(ITerminalReferenceRouter? router = null)
        {
            _router = router ?? new DefaultTerminalReferenceRouter();
        }

        public ITerminalReferenceRouter Router
        {
            get => _router;
            set => _router = value ?? throw new ArgumentNullException(nameof(value));
        }

        public event EventHandler<TerminalReferenceRoutedEventArgs>? ReferenceRouted;

        public static IReadOnlyList<TerminalReferenceMatch> DetectInLine(string? lineText)
        {
            if (string.IsNullOrEmpty(lineText))
            {
                return Array.Empty<TerminalReferenceMatch>();
            }

            return DetectInternal(lineText, charStartCol: null, charEndCol: null);
        }

        public static IReadOnlyList<TerminalReferenceMatch> DetectInLine(TerminalLineSnapshot line)
        {
            if (line == null || line.Cells.Count == 0)
            {
                return Array.Empty<TerminalReferenceMatch>();
            }

            IReadOnlyList<TerminalCell> cells = line.Cells;
            var textSb = new StringBuilder(cells.Count);
            var charStartCol = new List<int>(cells.Count);
            var charEndCol = new List<int>(cells.Count);

            for (int c = 0; c < cells.Count; c++)
            {
                TerminalCell cell = cells[c];
                if (cell.IsWideContinuation)
                {
                    continue;
                }

                string cellText = cell.Text;
                int width = cell.DisplayWidth == 2 ? 2 : 1;
                int endCol = c + width - 1;
                for (int k = 0; k < cellText.Length; k++)
                {
                    textSb.Append(cellText[k]);
                    charStartCol.Add(c);
                    charEndCol.Add(endCol);
                }
            }

            string lineText = textSb.ToString().TrimEnd(' ');
            if (lineText.Length == 0)
            {
                return Array.Empty<TerminalReferenceMatch>();
            }

            return DetectInternal(lineText, charStartCol, charEndCol);
        }

        public static TerminalReferenceMatch? FindAtCharIndex(string? lineText, int charIndex)
        {
            if (string.IsNullOrEmpty(lineText) || charIndex < 0 || charIndex >= lineText.Length)
            {
                return null;
            }

            IReadOnlyList<TerminalReferenceMatch> matches = DetectInLine(lineText);
            for (int i = 0; i < matches.Count; i++)
            {
                if (matches[i].ContainsCharIndex(charIndex))
                {
                    return matches[i];
                }
            }
            return null;
        }

        public static TerminalReferenceMatch? FindAtColumn(TerminalLineSnapshot line, int column)
        {
            if (line == null || column < 0)
            {
                return null;
            }

            IReadOnlyList<TerminalReferenceMatch> matches = DetectInLine(line);
            for (int i = 0; i < matches.Count; i++)
            {
                if (matches[i].ContainsColumn(column))
                {
                    return matches[i];
                }
            }
            return null;
        }

        public TerminalReferenceRouteResult? HandleClick(
            TerminalLinkClickEventArgs clickArgs,
            TerminalReferenceContext? context = null)
        {
            if (clickArgs == null)
            {
                return null;
            }

            TerminalReferenceContext effective = context ?? new TerminalReferenceContext();
            effective.AbsoluteLineIndex = clickArgs.AbsoluteLine;
            effective.Column = clickArgs.Column;
            return HandleClick(clickArgs.LineText, clickArgs.Column, effective);
        }

        public TerminalReferenceRouteResult? HandleClick(
            TerminalLineSnapshot line,
            int column,
            TerminalReferenceContext? context = null)
        {
            TerminalReferenceMatch? match = FindAtColumn(line, column);
            if (match == null)
            {
                return null;
            }

            return DispatchMatch(match, context);
        }

        public TerminalReferenceRouteResult? HandleClick(
            string? lineText,
            int charIndex,
            TerminalReferenceContext? context = null)
        {
            TerminalReferenceMatch? match = FindAtCharIndex(lineText, charIndex);
            if (match == null)
            {
                return null;
            }

            return DispatchMatch(match, context);
        }

        private TerminalReferenceRouteResult DispatchMatch(TerminalReferenceMatch match, TerminalReferenceContext? context)
        {
            TerminalReferenceRouteResult result = _router.Route(match, context);
            ReferenceRouted?.Invoke(this, new TerminalReferenceRoutedEventArgs(match, context, result));
            return result;
        }

        private static IReadOnlyList<TerminalReferenceMatch> DetectInternal(
            string lineText,
            List<int>? charStartCol,
            List<int>? charEndCol)
        {
            var results = new List<TerminalReferenceMatch>();
            var occupiedSpans = new List<(int Start, int End)>();

            // Match file references first so ticket IDs embedded inside spec filenames (e.g. PLAN/CANONR-0986_slug.md:42)
            // resolve as the full file reference rather than a competing partial ticket hit.
            foreach (Match m in FileReferenceRegex.Matches(lineText))
            {
                if (!m.Success || m.Length == 0)
                {
                    continue;
                }

                if (IsInsideUriScheme(lineText, m.Index))
                {
                    continue;
                }

                string rawPath = m.Groups["path"].Value;
                if (string.IsNullOrWhiteSpace(rawPath) || (rawPath.Contains("..", StringComparison.Ordinal) && !IsRelativeDotPrefix(rawPath)))
                {
                    continue;
                }

                int? lineNum = null;
                int? endLineNum = null;
                int? colNum = null;

                if (m.Groups["hashLine"].Success)
                {
                    if (!TryParsePositiveInt(m.Groups["hashLine"].Value, out int hl))
                    {
                        continue;
                    }
                    lineNum = hl;
                    if (m.Groups["hashEndLine"].Success && TryParsePositiveInt(m.Groups["hashEndLine"].Value, out int hel))
                    {
                        endLineNum = hel;
                    }
                }
                else if (m.Groups["colonLine"].Success)
                {
                    if (!TryParsePositiveInt(m.Groups["colonLine"].Value, out int cl))
                    {
                        continue;
                    }
                    lineNum = cl;
                    if (m.Groups["colonCol"].Success && TryParsePositiveInt(m.Groups["colonCol"].Value, out int cc))
                    {
                        colNum = cc;
                    }
                }

                string target = m.Value.StartsWith("file:///", StringComparison.OrdinalIgnoreCase)
                    ? "file:///" + rawPath
                    : rawPath;

                (int startCol, int colLen) = MapColumns(m.Index, m.Length, charStartCol, charEndCol);
                results.Add(new TerminalReferenceMatch(
                    TerminalReferenceKind.FilePath,
                    m.Value,
                    m.Index,
                    m.Length,
                    startCol,
                    colLen,
                    target,
                    lineNum,
                    endLineNum,
                    colNum));
                occupiedSpans.Add((m.Index, m.Index + m.Length));
            }

            foreach (Match m in TicketIdRegex.Matches(lineText))
            {
                if (!m.Success || m.Length == 0)
                {
                    continue;
                }

                int start = m.Index;
                int end = start + m.Length;
                if (OverlapsAny(occupiedSpans, start, end))
                {
                    continue;
                }

                (int startCol, int colLen) = MapColumns(start, m.Length, charStartCol, charEndCol);
                results.Add(new TerminalReferenceMatch(
                    TerminalReferenceKind.TicketId,
                    m.Value,
                    start,
                    m.Length,
                    startCol,
                    colLen,
                    m.Value));
            }

            if (results.Count > 1)
            {
                results.Sort((a, b) => a.StartIndex.CompareTo(b.StartIndex));
            }

            return results;
        }

        private static bool IsInsideUriScheme(string text, int matchIndex)
        {
            if (matchIndex <= 0)
            {
                return false;
            }

            int windowStart = Math.Max(0, matchIndex - 16);
            string prefix = text.Substring(windowStart, matchIndex - windowStart);
            return prefix.EndsWith("http://", StringComparison.OrdinalIgnoreCase)
                || prefix.EndsWith("https://", StringComparison.OrdinalIgnoreCase)
                || prefix.EndsWith("ftp://", StringComparison.OrdinalIgnoreCase)
                || prefix.EndsWith("mailto:", StringComparison.OrdinalIgnoreCase)
                || prefix.Contains("http://", StringComparison.OrdinalIgnoreCase) && !prefix.Contains(' ')
                || prefix.Contains("https://", StringComparison.OrdinalIgnoreCase) && !prefix.Contains(' ');
        }

        private static bool IsRelativeDotPrefix(string path)
        {
            return path.StartsWith("./", StringComparison.Ordinal)
                || path.StartsWith(".\\", StringComparison.Ordinal)
                || path.StartsWith("../", StringComparison.Ordinal)
                || path.StartsWith("..\\", StringComparison.Ordinal);
        }

        private static bool OverlapsAny(List<(int Start, int End)> spans, int start, int end)
        {
            for (int i = 0; i < spans.Count; i++)
            {
                if (start < spans[i].End && end > spans[i].Start)
                {
                    return true;
                }
            }
            return false;
        }

        private static bool TryParsePositiveInt(string raw, out int value)
        {
            return int.TryParse(raw, NumberStyles.None, CultureInfo.InvariantCulture, out value) && value >= 1;
        }

        private static (int StartColumn, int ColumnLength) MapColumns(
            int charStart,
            int charLength,
            List<int>? charStartCol,
            List<int>? charEndCol)
        {
            if (charStartCol == null || charEndCol == null || charStart >= charStartCol.Count)
            {
                return (charStart, Math.Max(1, charLength));
            }

            int lastChar = Math.Min(charStart + charLength - 1, charEndCol.Count - 1);
            int startCol = charStartCol[charStart];
            int endCol = charEndCol[lastChar];
            return (startCol, Math.Max(1, endCol - startCol + 1));
        }
    }
}
