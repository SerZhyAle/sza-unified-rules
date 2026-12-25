#nullable enable
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Surfaces
{
    public enum DiffViewMode
    {
        Unified = 0,
        SideBySide = 1
    }

    public enum DiffLayoutPreference
    {
        Auto = 0,
        SideBySide = 1,
        Unified = 2
    }

    public enum DiffLineKind
    {
        Context = 0,
        Added = 1,
        Removed = 2,
        HunkHeader = 3,
        FileHeader = 4,
        Meta = 5
    }

    public enum CodeSyntaxTokenKind
    {
        Plain = 0,
        Keyword = 1,
        StringLiteral = 2,
        Comment = 3,
        Number = 4,
        Identifier = 5,
        TypeName = 6,
        Punctuation = 7
    }

    public sealed class CodeSyntaxToken
    {
        public string Text { get; }
        public CodeSyntaxTokenKind Kind { get; }
        public string InkRole { get; }

        public CodeSyntaxToken(string text, CodeSyntaxTokenKind kind)
        {
            Text = text ?? string.Empty;
            Kind = kind;
            InkRole = RoleFor(kind);
        }

        public static string RoleFor(CodeSyntaxTokenKind kind)
        {
            return kind switch
            {
                CodeSyntaxTokenKind.Keyword => "Accent",
                CodeSyntaxTokenKind.StringLiteral => "SuccessInk",
                CodeSyntaxTokenKind.Comment => "TextMuted",
                CodeSyntaxTokenKind.Number => "WarningInk",
                CodeSyntaxTokenKind.TypeName => "InfoInk",
                CodeSyntaxTokenKind.Punctuation => "Link",
                _ => "TextPrimary"
            };
        }
    }

    public sealed class UnifiedDiffLine
    {
        public DiffLineKind Kind { get; }
        public string Marker { get; }
        public int? OldLineNumber { get; }
        public int? NewLineNumber { get; }
        public string Text { get; }
        public IReadOnlyList<CodeSyntaxToken> Tokens { get; }
        public string BackgroundRole { get; }
        public string MarkerInkRole { get; }

        public UnifiedDiffLine(
            DiffLineKind kind,
            int? oldLineNumber,
            int? newLineNumber,
            string text,
            IReadOnlyList<CodeSyntaxToken> tokens)
        {
            Kind = kind;
            Marker = MarkerFor(kind);
            OldLineNumber = oldLineNumber;
            NewLineNumber = newLineNumber;
            Text = text ?? string.Empty;
            Tokens = tokens;
            BackgroundRole = BackgroundRoleFor(kind);
            MarkerInkRole = MarkerInkRoleFor(kind);
        }

        public static string MarkerFor(DiffLineKind kind)
        {
            return kind switch
            {
                DiffLineKind.Added => "+",
                DiffLineKind.Removed => "-",
                DiffLineKind.HunkHeader => "@",
                DiffLineKind.FileHeader => "#",
                DiffLineKind.Meta => "\\",
                _ => " "
            };
        }

        public static string BackgroundRoleFor(DiffLineKind kind)
        {
            return kind switch
            {
                DiffLineKind.Added => "SuccessTint",
                DiffLineKind.Removed => "DangerTint",
                DiffLineKind.HunkHeader => "InfoTint",
                DiffLineKind.FileHeader => "Band",
                _ => "SurfaceRaised"
            };
        }

        public static string MarkerInkRoleFor(DiffLineKind kind)
        {
            return kind switch
            {
                DiffLineKind.Added => "SuccessInk",
                DiffLineKind.Removed => "DangerInk",
                DiffLineKind.HunkHeader => "InfoInk",
                _ => "TextMuted"
            };
        }
    }

    public sealed class SideBySideDiffRow
    {
        public UnifiedDiffLine? Left { get; }
        public UnifiedDiffLine? Right { get; }

        public SideBySideDiffRow(UnifiedDiffLine? left, UnifiedDiffLine? right)
        {
            Left = left;
            Right = right;
        }
    }

    public sealed class DiffHunk
    {
        public int Index { get; }
        public int StartLineIndex { get; }
        public string Header { get; }

        public DiffHunk(int index, int startLineIndex, string header)
        {
            Index = index;
            StartLineIndex = startLineIndex;
            Header = header ?? string.Empty;
        }
    }

    public sealed class DiffSearchHit
    {
        public int LineIndex { get; }
        public int StartColumn { get; }
        public int Length { get; }

        public DiffSearchHit(int lineIndex, int startColumn, int length)
        {
            LineIndex = lineIndex;
            StartColumn = startColumn;
            Length = length;
        }
    }

    public static class CodeSyntaxTokenizer
    {
        private static readonly HashSet<string> Keywords = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "using", "namespace", "public", "private", "protected", "internal", "sealed", "static",
            "readonly", "class", "struct", "interface", "enum", "void", "bool", "int", "long", "double",
            "string", "var", "new", "return", "if", "else", "for", "foreach", "while", "switch", "case",
            "default", "try", "catch", "finally", "throw", "null", "true", "false", "async", "await",
            "function", "param", "begin", "process", "end", "def", "import", "from", "const", "let",
            "exports", "module", "dim", "sub", "then", "endif", "property"
        };

        private static readonly Regex TokenPattern = new Regex(
            @"(?<comment>//.*$|#.*$|'.*$)|(?<string>""(?:\\.|[^""\\])*""|'(?:''|[^'])*')|(?<number>\b\d+(?:\.\d+)?\b)|(?<word>[A-Za-z_][A-Za-z0-9_]*)|(?<punct>[{}()\[\];:,.+\-*/=<>&|!?]+)",
            RegexOptions.Compiled);

        public static IReadOnlyList<CodeSyntaxToken> Tokenize(string? line, string? languageHint = null)
        {
            string text = line ?? string.Empty;
            if (text.Length == 0)
            {
                return Array.Empty<CodeSyntaxToken>();
            }

            string lang = (languageHint ?? string.Empty).Trim().ToLowerInvariant();
            bool hashComments = lang == "ps1" || lang == "powershell" || lang == "py" || lang == "python" || lang == "sh" || lang == "bash";
            bool apostropheComments = lang == "vb" || lang == "vbnet";
            bool slashComments = lang == "cs" || lang == "csharp" || lang == "js" || lang == "javascript" || lang == "ts" || lang == "json" || lang == "cpp" || lang.Length == 0;

            var tokens = new List<CodeSyntaxToken>();
            int cursor = 0;

            foreach (Match m in TokenPattern.Matches(text))
            {
                if (m.Index > cursor)
                {
                    tokens.Add(new CodeSyntaxToken(text.Substring(cursor, m.Index - cursor), CodeSyntaxTokenKind.Plain));
                }

                string value = m.Value;
                if (m.Groups["comment"].Success)
                {
                    bool isComment = (slashComments && value.StartsWith("//", StringComparison.Ordinal))
                        || (hashComments && value.StartsWith("#", StringComparison.Ordinal))
                        || (apostropheComments && value.StartsWith("'", StringComparison.Ordinal));
                    if (isComment)
                    {
                        tokens.Add(new CodeSyntaxToken(value, CodeSyntaxTokenKind.Comment));
                        cursor = m.Index + m.Length;
                        continue;
                    }
                    tokens.Add(new CodeSyntaxToken(value, CodeSyntaxTokenKind.Plain));
                }
                else if (m.Groups["string"].Success)
                {
                    tokens.Add(new CodeSyntaxToken(value, CodeSyntaxTokenKind.StringLiteral));
                }
                else if (m.Groups["number"].Success)
                {
                    tokens.Add(new CodeSyntaxToken(value, CodeSyntaxTokenKind.Number));
                }
                else if (m.Groups["word"].Success)
                {
                    if (Keywords.Contains(value))
                    {
                        tokens.Add(new CodeSyntaxToken(value, CodeSyntaxTokenKind.Keyword));
                    }
                    else if (char.IsUpper(value[0]) && value.Length > 1)
                    {
                        tokens.Add(new CodeSyntaxToken(value, CodeSyntaxTokenKind.TypeName));
                    }
                    else
                    {
                        tokens.Add(new CodeSyntaxToken(value, CodeSyntaxTokenKind.Identifier));
                    }
                }
                else
                {
                    tokens.Add(new CodeSyntaxToken(value, CodeSyntaxTokenKind.Punctuation));
                }

                cursor = m.Index + m.Length;
            }

            if (cursor < text.Length)
            {
                tokens.Add(new CodeSyntaxToken(text.Substring(cursor), CodeSyntaxTokenKind.Plain));
            }
            return tokens;
        }
    }

    public static class CodeDiffParser
    {
        public const int MaxLcsCells = 1_000_000;
        public const int MaxDiffLines = 4_000;
        private static readonly Regex HunkHeaderRegex = new Regex(@"^@@\s*-(\d+)(?:,\d+)?\s+\+(\d+)(?:,\d+)?\s*@@", RegexOptions.Compiled);
        private static readonly Regex WhitespaceRunRegex = new Regex(@"\s+", RegexOptions.Compiled);

        public static (IReadOnlyList<UnifiedDiffLine> Unified, IReadOnlyList<SideBySideDiffRow> SideBySide, IReadOnlyList<DiffHunk> Hunks)
            ParseUnifiedDiff(string? diffText, string? languageHint = null)
        {
            string normalized = (diffText ?? string.Empty).Replace("\r\n", "\n").Replace('\r', '\n');
            string[] rawLines = normalized.Length == 0 ? Array.Empty<string>() : normalized.Split('\n');
            var unified = new List<UnifiedDiffLine>();
            var hunks = new List<DiffHunk>();

            int oldLine = 1;
            int newLine = 1;

            foreach (string raw in rawLines)
            {
                if (raw.StartsWith("diff ", StringComparison.Ordinal) ||
                    raw.StartsWith("index ", StringComparison.Ordinal) ||
                    raw.StartsWith("--- ", StringComparison.Ordinal) ||
                    raw.StartsWith("+++ ", StringComparison.Ordinal))
                {
                    unified.Add(new UnifiedDiffLine(DiffLineKind.FileHeader, null, null, raw,
                        new[] { new CodeSyntaxToken(raw, CodeSyntaxTokenKind.Comment) }));
                    continue;
                }

                if (raw.StartsWith("@@", StringComparison.Ordinal))
                {
                    Match m = HunkHeaderRegex.Match(raw);
                    if (m.Success)
                    {
                        oldLine = int.Parse(m.Groups[1].Value);
                        newLine = int.Parse(m.Groups[2].Value);
                    }
                    hunks.Add(new DiffHunk(hunks.Count, unified.Count, raw));
                    unified.Add(new UnifiedDiffLine(DiffLineKind.HunkHeader, null, null, raw,
                        new[] { new CodeSyntaxToken(raw, CodeSyntaxTokenKind.TypeName) }));
                    continue;
                }

                if (raw.StartsWith("\\", StringComparison.Ordinal))
                {
                    unified.Add(new UnifiedDiffLine(DiffLineKind.Meta, null, null, raw,
                        new[] { new CodeSyntaxToken(raw, CodeSyntaxTokenKind.Comment) }));
                    continue;
                }

                if (raw.StartsWith("+", StringComparison.Ordinal))
                {
                    string content = raw.Substring(1);
                    unified.Add(new UnifiedDiffLine(DiffLineKind.Added, null, newLine++, content, CodeSyntaxTokenizer.Tokenize(content, languageHint)));
                    continue;
                }

                if (raw.StartsWith("-", StringComparison.Ordinal))
                {
                    string content = raw.Substring(1);
                    unified.Add(new UnifiedDiffLine(DiffLineKind.Removed, oldLine++, null, content, CodeSyntaxTokenizer.Tokenize(content, languageHint)));
                    continue;
                }

                string ctx = raw.StartsWith(" ", StringComparison.Ordinal) ? raw.Substring(1) : raw;
                unified.Add(new UnifiedDiffLine(DiffLineKind.Context, oldLine++, newLine++, ctx, CodeSyntaxTokenizer.Tokenize(ctx, languageHint)));
            }

            return (unified, BuildSideBySide(unified), hunks);
        }

        public static (IReadOnlyList<UnifiedDiffLine> Unified, IReadOnlyList<SideBySideDiffRow> SideBySide, IReadOnlyList<DiffHunk> Hunks)
            BuildFromTexts(
                string? oldText,
                string? newText,
                string oldLabel = "old",
                string newLabel = "new",
                string? languageHint = null,
                bool ignoreWhitespace = false)
        {
            string[] a = SplitLines(oldText);
            string[] b = SplitLines(newText);

            var unified = new List<UnifiedDiffLine>
            {
                new UnifiedDiffLine(DiffLineKind.FileHeader, null, null, $"--- {oldLabel}",
                    new[] { new CodeSyntaxToken($"--- {oldLabel}", CodeSyntaxTokenKind.Comment) }),
                new UnifiedDiffLine(DiffLineKind.FileHeader, null, null, $"+++ {newLabel}",
                    new[] { new CodeSyntaxToken($"+++ {newLabel}", CodeSyntaxTokenKind.Comment) })
            };

            var hunks = new List<DiffHunk>
            {
                new DiffHunk(0, unified.Count, $"@@ -1,{a.Length} +1,{b.Length} @@")
            };
            unified.Add(new UnifiedDiffLine(DiffLineKind.HunkHeader, null, null, hunks[0].Header,
                new[] { new CodeSyntaxToken(hunks[0].Header, CodeSyntaxTokenKind.TypeName) }));

            int m = a.Length;
            int n = b.Length;

            // Trim common prefix and suffix in O(min(m, n)) before evaluating LCS DP bounds.
            int prefix = 0;
            while (prefix < m && prefix < n && LinesEqual(a[prefix], b[prefix], ignoreWhitespace))
            {
                prefix++;
            }

            int suffix = 0;
            while (suffix < (m - prefix) && suffix < (n - prefix) &&
                   LinesEqual(a[m - 1 - suffix], b[n - 1 - suffix], ignoreWhitespace))
            {
                suffix++;
            }

            int coreM = m - prefix - suffix;
            int coreN = n - prefix - suffix;

            if (m > MaxDiffLines || n > MaxDiffLines || (long)coreM * coreN > MaxLcsCells)
            {
                return BuildGuardedLinearDiff(unified, hunks, a, b, prefix, suffix, languageHint, ignoreWhitespace);
            }

            int lineCap = MaxDiffLines;
            bool truncated = false;
            for (int i = 0; i < prefix; i++)
            {
                if (unified.Count >= lineCap) { truncated = true; break; }
                unified.Add(new UnifiedDiffLine(DiffLineKind.Context, i + 1, i + 1, a[i], CodeSyntaxTokenizer.Tokenize(a[i], languageHint)));
            }

            // LCS DP on the trimmed core for clean minimal diffs on bounded inputs
            if (!truncated && (coreM > 0 || coreN > 0))
            {
                int[,] dp = new int[coreM + 1, coreN + 1];
                for (int i = coreM - 1; i >= 0; i--)
                {
                    for (int j = coreN - 1; j >= 0; j--)
                    {
                        dp[i, j] = LinesEqual(a[prefix + i], b[prefix + j], ignoreWhitespace)
                            ? 1 + dp[i + 1, j + 1]
                            : Math.Max(dp[i + 1, j], dp[i, j + 1]);
                    }
                }

                int ai = 0;
                int bj = 0;
                while (ai < coreM && bj < coreN)
                {
                    if (unified.Count >= lineCap) { truncated = true; break; }
                    if (LinesEqual(a[prefix + ai], b[prefix + bj], ignoreWhitespace))
                    {
                        unified.Add(new UnifiedDiffLine(DiffLineKind.Context, prefix + ai + 1, prefix + bj + 1, a[prefix + ai], CodeSyntaxTokenizer.Tokenize(a[prefix + ai], languageHint)));
                        ai++;
                        bj++;
                    }
                    else if (dp[ai + 1, bj] >= dp[ai, bj + 1])
                    {
                        unified.Add(new UnifiedDiffLine(DiffLineKind.Removed, prefix + ai + 1, null, a[prefix + ai], CodeSyntaxTokenizer.Tokenize(a[prefix + ai], languageHint)));
                        ai++;
                    }
                    else
                    {
                        unified.Add(new UnifiedDiffLine(DiffLineKind.Added, null, prefix + bj + 1, b[prefix + bj], CodeSyntaxTokenizer.Tokenize(b[prefix + bj], languageHint)));
                        bj++;
                    }
                }
                while (!truncated && ai < coreM)
                {
                    if (unified.Count >= lineCap) { truncated = true; break; }
                    unified.Add(new UnifiedDiffLine(DiffLineKind.Removed, prefix + ai + 1, null, a[prefix + ai], CodeSyntaxTokenizer.Tokenize(a[prefix + ai], languageHint)));
                    ai++;
                }
                while (!truncated && bj < coreN)
                {
                    if (unified.Count >= lineCap) { truncated = true; break; }
                    unified.Add(new UnifiedDiffLine(DiffLineKind.Added, null, prefix + bj + 1, b[prefix + bj], CodeSyntaxTokenizer.Tokenize(b[prefix + bj], languageHint)));
                    bj++;
                }
            }

            for (int i = 0; !truncated && i < suffix; i++)
            {
                if (unified.Count >= lineCap) { truncated = true; break; }
                int oldIdx = m - suffix + i;
                int newIdx = n - suffix + i;
                unified.Add(new UnifiedDiffLine(DiffLineKind.Context, oldIdx + 1, newIdx + 1, a[oldIdx], CodeSyntaxTokenizer.Tokenize(a[oldIdx], languageHint)));
            }

            if (truncated)
            {
                AppendTruncationMeta(unified, m, n);
            }

            return (unified, BuildSideBySide(unified), hunks);
        }

        public static bool IsGuardedTruncation(IReadOnlyList<UnifiedDiffLine>? unified)
        {
            if (unified == null)
            {
                return false;
            }

            for (int i = unified.Count - 1; i >= 0; i--)
            {
                if (unified[i].Kind == DiffLineKind.Meta &&
                    unified[i].Text.StartsWith(@"\ Diff simplified and capped", StringComparison.Ordinal))
                {
                    return true;
                }
            }

            return false;
        }

        private static (IReadOnlyList<UnifiedDiffLine> Unified, IReadOnlyList<SideBySideDiffRow> SideBySide, IReadOnlyList<DiffHunk> Hunks)
            BuildGuardedLinearDiff(
                List<UnifiedDiffLine> unified,
                List<DiffHunk> hunks,
                string[] a,
                string[] b,
                int prefix,
                int suffix,
                string? languageHint,
                bool ignoreWhitespace)
        {
            int m = a.Length;
            int n = b.Length;
            int coreEndOld = m - suffix;
            int coreEndNew = n - suffix;
            int lineCap = MaxDiffLines;

            for (int i = 0; i < prefix && unified.Count < lineCap; i++)
            {
                unified.Add(new UnifiedDiffLine(DiffLineKind.Context, i + 1, i + 1, a[i], CodeSyntaxTokenizer.Tokenize(a[i], languageHint)));
            }

            int ai = prefix;
            int bj = prefix;
            while ((ai < coreEndOld || bj < coreEndNew) && unified.Count < lineCap)
            {
                if (ai < coreEndOld && bj < coreEndNew && LinesEqual(a[ai], b[bj], ignoreWhitespace))
                {
                    unified.Add(new UnifiedDiffLine(DiffLineKind.Context, ai + 1, bj + 1, a[ai], CodeSyntaxTokenizer.Tokenize(a[ai], languageHint)));
                    ai++;
                    bj++;
                    continue;
                }

                if (ai < coreEndOld && unified.Count < lineCap)
                {
                    unified.Add(new UnifiedDiffLine(DiffLineKind.Removed, ai + 1, null, a[ai], CodeSyntaxTokenizer.Tokenize(a[ai], languageHint)));
                    ai++;
                }

                if (bj < coreEndNew && unified.Count < lineCap)
                {
                    unified.Add(new UnifiedDiffLine(DiffLineKind.Added, null, bj + 1, b[bj], CodeSyntaxTokenizer.Tokenize(b[bj], languageHint)));
                    bj++;
                }
            }

            for (int i = 0; i < suffix && unified.Count < lineCap; i++)
            {
                int oldIdx = m - suffix + i;
                int newIdx = n - suffix + i;
                unified.Add(new UnifiedDiffLine(DiffLineKind.Context, oldIdx + 1, newIdx + 1, a[oldIdx], CodeSyntaxTokenizer.Tokenize(a[oldIdx], languageHint)));
            }

            AppendTruncationMeta(unified, m, n);
            return (unified, BuildSideBySide(unified), hunks);
        }

        private static void AppendTruncationMeta(List<UnifiedDiffLine> unified, int oldLines, int newLines)
        {
            string note = $"\\ Diff simplified and capped at {MaxDiffLines:N0} lines to keep PQShell responsive (old: {oldLines:N0} lines, new: {newLines:N0} lines).";
            unified.Add(new UnifiedDiffLine(DiffLineKind.Meta, null, null, note,
                new[] { new CodeSyntaxToken(note, CodeSyntaxTokenKind.Comment) }));
        }

        private static bool LinesEqual(string left, string right, bool ignoreWhitespace)
        {
            if (string.Equals(left, right, StringComparison.Ordinal))
            {
                return true;
            }

            if (!ignoreWhitespace)
            {
                return false;
            }

            string nl = WhitespaceRunRegex.Replace(left.Trim(), " ");
            string nr = WhitespaceRunRegex.Replace(right.Trim(), " ");
            return string.Equals(nl, nr, StringComparison.Ordinal);
        }

        private static IReadOnlyList<SideBySideDiffRow> BuildSideBySide(IReadOnlyList<UnifiedDiffLine> unified)
        {
            var rows = new List<SideBySideDiffRow>();
            int i = 0;
            while (i < unified.Count)
            {
                UnifiedDiffLine line = unified[i];
                if (line.Kind == DiffLineKind.Removed)
                {
                    var removed = new List<UnifiedDiffLine>();
                    while (i < unified.Count && unified[i].Kind == DiffLineKind.Removed)
                    {
                        removed.Add(unified[i++]);
                    }
                    var added = new List<UnifiedDiffLine>();
                    while (i < unified.Count && unified[i].Kind == DiffLineKind.Added)
                    {
                        added.Add(unified[i++]);
                    }
                    int pairs = Math.Max(removed.Count, added.Count);
                    for (int p = 0; p < pairs; p++)
                    {
                        rows.Add(new SideBySideDiffRow(
                            p < removed.Count ? removed[p] : null,
                            p < added.Count ? added[p] : null));
                    }
                }
                else if (line.Kind == DiffLineKind.Added)
                {
                    rows.Add(new SideBySideDiffRow(null, line));
                    i++;
                }
                else
                {
                    rows.Add(new SideBySideDiffRow(line, line));
                    i++;
                }
            }
            return rows;
        }

        private static string[] SplitLines(string? text)
        {
            string normalized = (text ?? string.Empty).Replace("\r\n", "\n").Replace('\r', '\n');
            return normalized.Length == 0 ? Array.Empty<string>() : normalized.Split('\n');
        }
    }

    public sealed class CodeDiffSurfaceController : IRichSurfaceHost
    {
        public const double DefaultAutoSideBySideMinWidth = 860.0;

        private IReadOnlyList<UnifiedDiffLine> _unified = Array.Empty<UnifiedDiffLine>();
        private IReadOnlyList<SideBySideDiffRow> _sideBySide = Array.Empty<SideBySideDiffRow>();
        private IReadOnlyList<DiffHunk> _hunks = Array.Empty<DiffHunk>();
        private readonly List<DiffSearchHit> _matches = new List<DiffSearchHit>();
        private int _activeHunkIndex = -1;
        private int _activeMatchIndex = -1;
        private int _scrollOffsetLines;
        private string _searchQuery = string.Empty;

        public CodeDiffSurfaceController(string surfaceId = "code-diff-viewer", string title = "Code diff viewer")
        {
            SurfaceId = string.IsNullOrWhiteSpace(surfaceId) ? "code-diff-viewer" : surfaceId;
            Accessibility = new RichSurfaceAccessibility
            {
                AccessibleName = string.IsNullOrWhiteSpace(title) ? "Code diff viewer" : title,
                AutomationId = "pq.surface." + SurfaceId,
                HelpTopicKey = "surface.diff",
                KeyboardHint = "Up/Down/PageUp/PageDown scroll, F7/Shift+F7 next/previous hunk, Ctrl+F search, M toggle Unified/Side-by-Side."
            };
        }

        public string SurfaceId { get; }
        public RichSurfaceKind Kind => RichSurfaceKind.CodeDiff;
        public RichSurfaceAccessibility Accessibility { get; }
        public RichSurfaceThemeTokenMap ThemeTokens { get; private set; } = RichSurfaceThemeTokenMap.CreateDefault();
        public RichSurfaceMetricsSnapshot Metrics { get; private set; } = RichSurfaceMetricsSnapshot.Compact();
        public bool SupportsSearch => true;

        public DiffViewMode ViewMode { get; set; } = DiffViewMode.Unified;
        public DiffLayoutPreference LayoutPreference { get; set; } = DiffLayoutPreference.Auto;
        public double AutoSideBySideMinWidth { get; set; } = DefaultAutoSideBySideMinWidth;
        public bool IgnoreWhitespace { get; set; }
        public bool WordWrap { get; set; }
        public bool IsBinary { get; private set; }
        public bool IsTruncated { get; private set; }
        public string GuardNotice { get; private set; } = string.Empty;
        public IReadOnlyList<UnifiedDiffLine> UnifiedLines => _unified;
        public IReadOnlyList<SideBySideDiffRow> SideBySideRows => _sideBySide;
        public IReadOnlyList<DiffHunk> Hunks => _hunks;
        public IReadOnlyList<DiffSearchHit> Matches => _matches;
        public int ActiveHunkIndex => _activeHunkIndex;
        public int ActiveMatchIndex => _activeMatchIndex;
        public int ScrollOffsetLines => _scrollOffsetLines;
        public string SearchQuery => _searchQuery;
        public int AddedCount => _unified.Count(l => l.Kind == DiffLineKind.Added);
        public int RemovedCount => _unified.Count(l => l.Kind == DiffLineKind.Removed);

        public event EventHandler? ContentChanged;

        public void LoadUnifiedDiff(string? diffText, string? languageHint = null)
        {
            IsBinary = false;
            IsTruncated = false;
            GuardNotice = string.Empty;
            (_unified, _sideBySide, _hunks) = CodeDiffParser.ParseUnifiedDiff(diffText, languageHint);
            ResetNavigation();
        }

        public void LoadTexts(string? oldText, string? newText, string oldLabel = "old", string newLabel = "new", string? languageHint = null)
        {
            LoadTexts(oldText, newText, oldLabel, newLabel, languageHint, IgnoreWhitespace);
        }

        public void LoadTexts(string? oldText, string? newText, string oldLabel, string newLabel, string? languageHint, bool ignoreWhitespace)
        {
            IsBinary = false;
            (_unified, _sideBySide, _hunks) = CodeDiffParser.BuildFromTexts(oldText, newText, oldLabel, newLabel, languageHint, ignoreWhitespace);
            IsTruncated = CodeDiffParser.IsGuardedTruncation(_unified);
            GuardNotice = IsTruncated
                ? _unified.LastOrDefault(l => l.Kind == DiffLineKind.Meta)?.Text.TrimStart('\\', ' ') ?? string.Empty
                : string.Empty;
            ResetNavigation();
        }

        public DiffViewMode ResolveEffectiveViewMode(double availableWidth)
        {
            if (LayoutPreference == DiffLayoutPreference.SideBySide)
            {
                return DiffViewMode.SideBySide;
            }

            if (LayoutPreference == DiffLayoutPreference.Unified)
            {
                return DiffViewMode.Unified;
            }

            if (!double.IsFinite(availableWidth) || availableWidth <= 0)
            {
                return DiffViewMode.Unified;
            }

            double threshold = double.IsFinite(AutoSideBySideMinWidth) && AutoSideBySideMinWidth > 0
                ? AutoSideBySideMinWidth
                : DefaultAutoSideBySideMinWidth;
            return availableWidth >= threshold ? DiffViewMode.SideBySide : DiffViewMode.Unified;
        }

        public DiffViewMode ApplyAvailableWidth(double availableWidth)
        {
            DiffViewMode resolved = ResolveEffectiveViewMode(availableWidth);
            if (ViewMode != resolved)
            {
                ViewMode = resolved;
                _scrollOffsetLines = Math.Clamp(_scrollOffsetLines, 0, Math.Max(0, CurrentLineCount - 1));
                UpdateLiveStatus();
                ContentChanged?.Invoke(this, EventArgs.Empty);
            }

            return ViewMode;
        }

        public void SetLayoutPreference(DiffLayoutPreference preference, double? availableWidth = null)
        {
            LayoutPreference = preference;
            if (availableWidth.HasValue)
            {
                ApplyAvailableWidth(availableWidth.Value);
                return;
            }

            if (preference == DiffLayoutPreference.SideBySide)
            {
                ViewMode = DiffViewMode.SideBySide;
            }
            else if (preference == DiffLayoutPreference.Unified)
            {
                ViewMode = DiffViewMode.Unified;
            }

            _scrollOffsetLines = Math.Clamp(_scrollOffsetLines, 0, Math.Max(0, CurrentLineCount - 1));
            UpdateLiveStatus();
            ContentChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetGuardState(bool isBinary, bool isTruncated, string? notice = null)
        {
            IsBinary = isBinary;
            IsTruncated = isTruncated;
            GuardNotice = notice ?? string.Empty;
            UpdateLiveStatus();
            ContentChanged?.Invoke(this, EventArgs.Empty);
        }

        public DiffViewMode ToggleViewMode()
        {
            ViewMode = ViewMode == DiffViewMode.Unified ? DiffViewMode.SideBySide : DiffViewMode.Unified;
            _scrollOffsetLines = Math.Clamp(_scrollOffsetLines, 0, Math.Max(0, CurrentLineCount - 1));
            ContentChanged?.Invoke(this, EventArgs.Empty);
            return ViewMode;
        }

        public DiffHunk? NextHunk()
        {
            if (_hunks.Count == 0)
            {
                return null;
            }
            _activeHunkIndex = (_activeHunkIndex + 1) % _hunks.Count;
            _scrollOffsetLines = _hunks[_activeHunkIndex].StartLineIndex;
            UpdateLiveStatus();
            return _hunks[_activeHunkIndex];
        }

        public DiffHunk? PreviousHunk()
        {
            if (_hunks.Count == 0)
            {
                return null;
            }
            _activeHunkIndex = _activeHunkIndex <= 0 ? _hunks.Count - 1 : _activeHunkIndex - 1;
            _scrollOffsetLines = _hunks[_activeHunkIndex].StartLineIndex;
            UpdateLiveStatus();
            return _hunks[_activeHunkIndex];
        }

        public int NextChange()
        {
            for (int i = Math.Min(_scrollOffsetLines + 1, _unified.Count); i < _unified.Count; i++)
            {
                if (_unified[i].Kind == DiffLineKind.Added || _unified[i].Kind == DiffLineKind.Removed)
                {
                    _scrollOffsetLines = i;
                    return i;
                }
            }
            return -1;
        }

        public int PreviousChange()
        {
            for (int i = Math.Min(_scrollOffsetLines - 1, _unified.Count - 1); i >= 0; i--)
            {
                if (_unified[i].Kind == DiffLineKind.Added || _unified[i].Kind == DiffLineKind.Removed)
                {
                    _scrollOffsetLines = i;
                    return i;
                }
            }
            return -1;
        }

        public void ScrollByLines(int deltaLines)
        {
            _scrollOffsetLines = Math.Clamp(_scrollOffsetLines + deltaLines, 0, Math.Max(0, CurrentLineCount - 1));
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
            for (int i = 0; i < _unified.Count; i++)
            {
                string text = _unified[i].Text;
                int pos = 0;
                while ((pos = text.IndexOf(_searchQuery, pos, cmp)) >= 0)
                {
                    _matches.Add(new DiffSearchHit(i, pos, _searchQuery.Length));
                    pos += Math.Max(1, _searchQuery.Length);
                }
            }
            if (_matches.Count > 0)
            {
                _activeMatchIndex = 0;
                _scrollOffsetLines = _matches[0].LineIndex;
            }
            UpdateLiveStatus();
            return _matches.Count;
        }

        public DiffSearchHit? NextMatch()
        {
            if (_matches.Count == 0)
            {
                return null;
            }
            _activeMatchIndex = (_activeMatchIndex + 1) % _matches.Count;
            _scrollOffsetLines = _matches[_activeMatchIndex].LineIndex;
            UpdateLiveStatus();
            return _matches[_activeMatchIndex];
        }

        public DiffSearchHit? PreviousMatch()
        {
            if (_matches.Count == 0)
            {
                return null;
            }
            _activeMatchIndex = _activeMatchIndex <= 0 ? _matches.Count - 1 : _activeMatchIndex - 1;
            _scrollOffsetLines = _matches[_activeMatchIndex].LineIndex;
            UpdateLiveStatus();
            return _matches[_activeMatchIndex];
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
            return $"{Accessibility.AccessibleName} ({ViewMode}): +{AddedCount} added, -{RemovedCount} removed, {_hunks.Count} hunk(s).";
        }

        private int CurrentLineCount => ViewMode == DiffViewMode.Unified ? _unified.Count : _sideBySide.Count;

        private void ResetNavigation()
        {
            _scrollOffsetLines = 0;
            _activeHunkIndex = _hunks.Count > 0 ? 0 : -1;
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

        private void UpdateLiveStatus()
        {
            Accessibility.LiveStatusText = _matches.Count > 0 && _activeMatchIndex >= 0
                ? $"Match {_activeMatchIndex + 1} of {_matches.Count} for '{_searchQuery}'."
                : GetAccessibleSummary();
        }
    }
}
