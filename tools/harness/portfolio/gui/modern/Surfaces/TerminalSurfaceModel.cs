#nullable enable
using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Surfaces
{
    /// <summary>
    /// Pure-.NET implementation of <see cref="ITerminalSurfaceHost"/> providing bounded scrollback
    /// (default 10,000 lines), ANSI escape stripping, non-color tone badges, search navigation,
    /// and event seams ready for <c>CANONR-0931</c> ConPTY integration.
    /// </summary>
    public sealed class TerminalSurfaceController : ITerminalSurfaceHost
    {
        public const int DefaultMaxScrollbackLines = 10000;
        private const int MinScrollback = 100;
        private const int MaxScrollback = 200000;

        private static readonly Regex AnsiEscapeRegex = new Regex(
            @"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07]*(?:\x07|\x1B\\)|[@-Z\\-_])",
            RegexOptions.Compiled);

        private readonly List<TerminalSurfaceLine> _lines = new List<TerminalSurfaceLine>();
        private readonly List<TerminalSearchMatch> _matches = new List<TerminalSearchMatch>();
        private int _maxScrollbackLines = DefaultMaxScrollbackLines;
        private int _columns = 120;
        private int _rows = 30;
        private int _scrollOffsetLines;
        private bool _followTail = true;
        private long _nextSequence = 1;
        private int _activeMatchIndex = -1;
        private string _searchQuery = string.Empty;

        public TerminalSurfaceController(string surfaceId = "terminal-surface", string title = "Terminal console")
        {
            SurfaceId = string.IsNullOrWhiteSpace(surfaceId) ? "terminal-surface" : surfaceId;
            SessionTitle = string.IsNullOrWhiteSpace(title) ? "Terminal console" : title;
            Accessibility = new RichSurfaceAccessibility
            {
                AccessibleName = SessionTitle,
                AutomationId = "pq.surface." + SurfaceId,
                HelpTopicKey = "surface.terminal",
                KeyboardHint = "Type command and press Enter, Ctrl+C sends interrupt, Ctrl+F searches scrollback, PageUp/PageDown scroll."
            };
        }

        public string SurfaceId { get; }
        public RichSurfaceKind Kind => RichSurfaceKind.Terminal;
        public RichSurfaceAccessibility Accessibility { get; }
        public RichSurfaceThemeTokenMap ThemeTokens { get; private set; } = RichSurfaceThemeTokenMap.CreateDefault();
        public RichSurfaceMetricsSnapshot Metrics { get; private set; } = RichSurfaceMetricsSnapshot.Compact();
        public bool SupportsSearch => true;

        public string? AttachedSessionId { get; private set; }
        public string SessionTitle { get; private set; }
        public int Columns => _columns;
        public int Rows => _rows;
        public int ScrollOffsetLines => _scrollOffsetLines;
        public int LineCount => _lines.Count;
        public string SearchQuery => _searchQuery;
        public int ActiveMatchIndex => _activeMatchIndex;
        public IReadOnlyList<TerminalSearchMatch> Matches => _matches;

        public int MaxScrollbackLines
        {
            get => _maxScrollbackLines;
            set
            {
                _maxScrollbackLines = Math.Clamp(value, MinScrollback, MaxScrollback);
                TrimScrollback();
            }
        }

        public bool FollowTail
        {
            get => _followTail;
            set
            {
                _followTail = value;
                if (_followTail)
                {
                    ScrollToEnd();
                }
            }
        }

        public IReadOnlyList<TerminalSurfaceLine> VisibleLines
        {
            get
            {
                if (_lines.Count == 0)
                {
                    return Array.Empty<TerminalSurfaceLine>();
                }
                int start = Math.Clamp(_scrollOffsetLines, 0, Math.Max(0, _lines.Count - 1));
                int count = Math.Min(_rows, _lines.Count - start);
                var slice = new TerminalSurfaceLine[count];
                _lines.CopyTo(start, slice, 0, count);
                return slice;
            }
        }

        public event EventHandler<TerminalInputEventArgs>? InputSubmitted;
        public event EventHandler<TerminalControlSignalEventArgs>? ControlSignalRequested;
        public event EventHandler<TerminalResizeEventArgs>? ViewportResized;
        public event EventHandler<TerminalSessionEventArgs>? SessionAttached;
        public event EventHandler<TerminalSessionEventArgs>? SessionDetached;
        public event EventHandler? BufferChanged;

        public static string StripAnsi(string? text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return string.Empty;
            }
            return AnsiEscapeRegex.Replace(text, string.Empty);
        }

        public void AttachSession(string sessionId, string title)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                throw new ArgumentException("Session id is required.", nameof(sessionId));
            }
            AttachedSessionId = sessionId;
            SessionTitle = string.IsNullOrWhiteSpace(title) ? sessionId : title;
            Accessibility.AccessibleName = SessionTitle;
            UpdateLiveStatus();
            SessionAttached?.Invoke(this, new TerminalSessionEventArgs(sessionId, SessionTitle));
        }

        public void DetachSession()
        {
            if (AttachedSessionId == null)
            {
                return;
            }
            string oldId = AttachedSessionId;
            string oldTitle = SessionTitle;
            AttachedSessionId = null;
            UpdateLiveStatus();
            SessionDetached?.Invoke(this, new TerminalSessionEventArgs(oldId, oldTitle));
        }

        public void AppendOutput(string text, TerminalSurfaceTone tone = TerminalSurfaceTone.Neutral)
        {
            string cleaned = StripAnsi(text).Replace("\r\n", "\n").Replace('\r', '\n');
            if (cleaned.Length == 0)
            {
                return;
            }
            AppendLines(cleaned.Split('\n'), tone);
        }

        public void AppendLines(IEnumerable<string> lines, TerminalSurfaceTone tone = TerminalSurfaceTone.Neutral)
        {
            if (lines == null)
            {
                return;
            }
            DateTimeOffset now = DateTimeOffset.UtcNow;
            bool added = false;
            foreach (string raw in lines)
            {
                string cleaned = StripAnsi(raw);
                _lines.Add(new TerminalSurfaceLine(_nextSequence++, cleaned, tone, now));
                added = true;
            }
            if (!added)
            {
                return;
            }
            TrimScrollback();
            if (_followTail)
            {
                ScrollToEndInternal();
            }
            UpdateLiveStatus();
            BufferChanged?.Invoke(this, EventArgs.Empty);
        }

        public void Clear()
        {
            _lines.Clear();
            _matches.Clear();
            _activeMatchIndex = -1;
            _scrollOffsetLines = 0;
            UpdateLiveStatus();
            BufferChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SendInput(string text, bool appendNewline = true)
        {
            string sessionId = AttachedSessionId ?? string.Empty;
            InputSubmitted?.Invoke(this, new TerminalInputEventArgs(sessionId, text ?? string.Empty, appendNewline));
        }

        public void SendControlSignal(string signalName)
        {
            if (string.IsNullOrWhiteSpace(signalName))
            {
                return;
            }
            string sessionId = AttachedSessionId ?? string.Empty;
            ControlSignalRequested?.Invoke(this, new TerminalControlSignalEventArgs(sessionId, signalName));
        }

        public void Resize(int columns, int rows)
        {
            int c = Math.Clamp(columns, 20, 500);
            int r = Math.Clamp(rows, 5, 200);
            if (c == _columns && r == _rows)
            {
                return;
            }
            _columns = c;
            _rows = r;
            if (_followTail)
            {
                ScrollToEndInternal();
            }
            else
            {
                _scrollOffsetLines = Math.Clamp(_scrollOffsetLines, 0, Math.Max(0, _lines.Count - _rows));
            }
            ViewportResized?.Invoke(this, new TerminalResizeEventArgs(AttachedSessionId ?? string.Empty, _columns, _rows));
        }

        public void ScrollByLines(int deltaLines)
        {
            int maxStart = Math.Max(0, _lines.Count - _rows);
            _scrollOffsetLines = Math.Clamp(_scrollOffsetLines + deltaLines, 0, maxStart);
            _followTail = _scrollOffsetLines >= maxStart;
            BufferChanged?.Invoke(this, EventArgs.Empty);
        }

        public void ScrollToEnd()
        {
            _followTail = true;
            ScrollToEndInternal();
            BufferChanged?.Invoke(this, EventArgs.Empty);
        }

        public int Search(string query, bool caseSensitive = false)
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
            for (int i = 0; i < _lines.Count; i++)
            {
                string text = _lines[i].Text;
                int pos = 0;
                while ((pos = text.IndexOf(_searchQuery, pos, cmp)) >= 0)
                {
                    _matches.Add(new TerminalSearchMatch(i, pos, _searchQuery.Length));
                    pos += Math.Max(1, _searchQuery.Length);
                }
            }
            if (_matches.Count > 0)
            {
                _activeMatchIndex = 0;
                ScrollToMatch(_matches[0]);
            }
            UpdateLiveStatus();
            return _matches.Count;
        }

        public TerminalSearchMatch? NextSearchMatch()
        {
            if (_matches.Count == 0)
            {
                return null;
            }
            _activeMatchIndex = (_activeMatchIndex + 1) % _matches.Count;
            ScrollToMatch(_matches[_activeMatchIndex]);
            UpdateLiveStatus();
            return _matches[_activeMatchIndex];
        }

        public TerminalSearchMatch? PreviousSearchMatch()
        {
            if (_matches.Count == 0)
            {
                return null;
            }
            _activeMatchIndex = _activeMatchIndex <= 0 ? _matches.Count - 1 : _activeMatchIndex - 1;
            ScrollToMatch(_matches[_activeMatchIndex]);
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
            string sessionState = AttachedSessionId == null ? "detached" : $"attached to {AttachedSessionId}";
            return $"{SessionTitle} ({sessionState}): {_lines.Count} line(s), {_columns}x{_rows}, follow tail: {(_followTail ? "on" : "off")}.";
        }

        private void TrimScrollback()
        {
            if (_lines.Count <= _maxScrollbackLines)
            {
                return;
            }
            int excess = _lines.Count - _maxScrollbackLines;
            _lines.RemoveRange(0, excess);
            _scrollOffsetLines = Math.Max(0, _scrollOffsetLines - excess);
        }

        private void ScrollToEndInternal()
        {
            _scrollOffsetLines = Math.Max(0, _lines.Count - _rows);
        }

        private void ScrollToMatch(TerminalSearchMatch match)
        {
            int maxStart = Math.Max(0, _lines.Count - _rows);
            _scrollOffsetLines = Math.Clamp(match.LineIndex, 0, maxStart);
            _followTail = false;
            BufferChanged?.Invoke(this, EventArgs.Empty);
        }

        private void UpdateLiveStatus()
        {
            Accessibility.LiveStatusText = _matches.Count > 0 && _activeMatchIndex >= 0
                ? $"Match {_activeMatchIndex + 1} of {_matches.Count} for '{_searchQuery}'."
                : GetAccessibleSummary();
        }
    }
}
