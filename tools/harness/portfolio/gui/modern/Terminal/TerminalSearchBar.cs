#nullable enable
using System;
using System.Collections.Generic;
using System.Text;
#if !PQSHELL_TERMINAL_CORE_ONLY
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Immutable search match located inside terminal scrollback or visible screen rows.
    /// </summary>
    public readonly struct TerminalScrollbackSearchMatch : IEquatable<TerminalScrollbackSearchMatch>
    {
        public TerminalScrollbackSearchMatch(
            long absoluteLineIndex,
            int startColumn,
            int columnLength,
            int charStartIndex,
            int charLength,
            string matchedText)
        {
            AbsoluteLineIndex = absoluteLineIndex;
            StartColumn = startColumn;
            ColumnLength = columnLength;
            CharStartIndex = charStartIndex;
            CharLength = charLength;
            MatchedText = matchedText ?? string.Empty;
        }

        public long AbsoluteLineIndex { get; }
        public int StartColumn { get; }
        public int ColumnLength { get; }
        public int CharStartIndex { get; }
        public int CharLength { get; }
        public string MatchedText { get; }

        public bool Equals(TerminalScrollbackSearchMatch other)
        {
            return AbsoluteLineIndex == other.AbsoluteLineIndex
                && StartColumn == other.StartColumn
                && ColumnLength == other.ColumnLength
                && CharStartIndex == other.CharStartIndex
                && CharLength == other.CharLength;
        }

        public override bool Equals(object? obj) => obj is TerminalScrollbackSearchMatch other && Equals(other);
        public override int GetHashCode() => HashCode.Combine(AbsoluteLineIndex, StartColumn, ColumnLength, CharStartIndex, CharLength);
        public static bool operator ==(TerminalScrollbackSearchMatch left, TerminalScrollbackSearchMatch right) => left.Equals(right);
        public static bool operator !=(TerminalScrollbackSearchMatch left, TerminalScrollbackSearchMatch right) => !left.Equals(right);
    }

    /// <summary>
    /// Pure-.NET incremental search engine scanning both scrollback and active screen rows,
    /// mapping character match offsets accurately onto display columns across ASCII,
    /// Cyrillic/Ukrainian, combining marks, and wide CJK/emoji cells.
    /// </summary>
    public sealed class TerminalScrollbackSearchEngine
    {
        private readonly TerminalScreenBuffer _buffer;
        private readonly List<TerminalScrollbackSearchMatch> _matches = new List<TerminalScrollbackSearchMatch>();
        private readonly Dictionary<long, List<TerminalScrollbackSearchMatch>> _matchesByLine =
            new Dictionary<long, List<TerminalScrollbackSearchMatch>>();

        private string _query = string.Empty;
        private bool _caseSensitive;
        private int _activeIndex = -1;

        public TerminalScrollbackSearchEngine(TerminalScreenBuffer buffer)
        {
            _buffer = buffer ?? throw new ArgumentNullException(nameof(buffer));
        }

        public string Query => _query;
        public bool CaseSensitive => _caseSensitive;
        public IReadOnlyList<TerminalScrollbackSearchMatch> Matches => _matches;
        public int MatchCount => _matches.Count;
        public int ActiveMatchIndex => _activeIndex;

        public TerminalScrollbackSearchMatch? ActiveMatch =>
            (_activeIndex >= 0 && _activeIndex < _matches.Count) ? _matches[_activeIndex] : null;

        public string StatusText
        {
            get
            {
                if (string.IsNullOrEmpty(_query))
                {
                    return string.Empty;
                }
                if (_matches.Count == 0)
                {
                    return "No matches";
                }
                return $"{_activeIndex + 1} of {_matches.Count}";
            }
        }

        public event EventHandler? ResultsChanged;
        public event EventHandler<TerminalScrollbackSearchMatch?>? ActiveMatchChanged;

        public int Search(string? query, bool? caseSensitive = null)
        {
            _query = query ?? string.Empty;
            if (caseSensitive.HasValue)
            {
                _caseSensitive = caseSensitive.Value;
            }

            _matches.Clear();
            _matchesByLine.Clear();

            if (string.IsNullOrEmpty(_query))
            {
                _activeIndex = -1;
                ResultsChanged?.Invoke(this, EventArgs.Empty);
                ActiveMatchChanged?.Invoke(this, null);
                return 0;
            }

            StringComparison comparison = _caseSensitive
                ? StringComparison.Ordinal
                : StringComparison.OrdinalIgnoreCase;

            IReadOnlyList<TerminalLineSnapshot> lines = _buffer.GetAllLinesSnapshot(includeAlternateWhenActive: true);
            for (int i = 0; i < lines.Count; i++)
            {
                ScanLine(lines[i], _query, comparison);
            }

            if (_matches.Count > 0)
            {
                // Start at the latest (bottom-most) match, matching standard terminal search UX.
                _activeIndex = _matches.Count - 1;
            }
            else
            {
                _activeIndex = -1;
            }

            ResultsChanged?.Invoke(this, EventArgs.Empty);
            ActiveMatchChanged?.Invoke(this, ActiveMatch);
            return _matches.Count;
        }

        public int Refresh()
        {
            if (string.IsNullOrEmpty(_query))
            {
                return 0;
            }

            int previousIndex = _activeIndex;
            TerminalScrollbackSearchMatch? previousMatch = ActiveMatch;
            int count = Search(_query, _caseSensitive);
            if (count > 0 && previousMatch.HasValue)
            {
                int found = _matches.FindIndex(m => m.Equals(previousMatch.Value));
                if (found >= 0)
                {
                    _activeIndex = found;
                    ActiveMatchChanged?.Invoke(this, ActiveMatch);
                }
                else if (previousIndex >= 0)
                {
                    _activeIndex = Math.Clamp(previousIndex, 0, count - 1);
                    ActiveMatchChanged?.Invoke(this, ActiveMatch);
                }
            }
            return count;
        }

        public void SetCaseSensitive(bool caseSensitive)
        {
            if (_caseSensitive == caseSensitive)
            {
                return;
            }
            _caseSensitive = caseSensitive;
            _ = Search(_query, _caseSensitive);
        }

        public TerminalScrollbackSearchMatch? NextMatch()
        {
            if (_matches.Count == 0)
            {
                return null;
            }
            _activeIndex = (_activeIndex + 1) % _matches.Count;
            TerminalScrollbackSearchMatch active = _matches[_activeIndex];
            ActiveMatchChanged?.Invoke(this, active);
            return active;
        }

        public TerminalScrollbackSearchMatch? PreviousMatch()
        {
            if (_matches.Count == 0)
            {
                return null;
            }
            _activeIndex = (_activeIndex - 1 + _matches.Count) % _matches.Count;
            TerminalScrollbackSearchMatch active = _matches[_activeIndex];
            ActiveMatchChanged?.Invoke(this, active);
            return active;
        }

        public IReadOnlyList<TerminalScrollbackSearchMatch> GetMatchesForLine(long absoluteLineIndex)
        {
            if (_matchesByLine.TryGetValue(absoluteLineIndex, out List<TerminalScrollbackSearchMatch>? list))
            {
                return list;
            }
            return Array.Empty<TerminalScrollbackSearchMatch>();
        }

        public void Clear()
        {
            bool hadState = _query.Length > 0 || _matches.Count > 0 || _activeIndex != -1;
            _query = string.Empty;
            _matches.Clear();
            _matchesByLine.Clear();
            _activeIndex = -1;
            if (hadState)
            {
                ResultsChanged?.Invoke(this, EventArgs.Empty);
                ActiveMatchChanged?.Invoke(this, null);
            }
        }

        private void ScanLine(TerminalLineSnapshot line, string needle, StringComparison comparison)
        {
            IReadOnlyList<TerminalCell> cells = line.Cells;
            if (cells.Count == 0)
            {
                return;
            }

            // Build line text alongside per-char start and end column maps to honor combining marks & wide cells.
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

            string haystack = textSb.ToString().TrimEnd(' ');
            if (haystack.Length == 0 || haystack.Length < needle.Length)
            {
                return;
            }

            int pos = 0;
            while (pos <= haystack.Length - needle.Length)
            {
                int idx = haystack.IndexOf(needle, pos, comparison);
                if (idx < 0)
                {
                    break;
                }

                int lastCharIdx = Math.Min(idx + needle.Length - 1, charEndCol.Count - 1);
                int startCol = charStartCol[idx];
                int endCol = charEndCol[lastCharIdx];
                int colLen = Math.Max(1, endCol - startCol + 1);
                string matched = haystack.Substring(idx, needle.Length);

                var match = new TerminalScrollbackSearchMatch(
                    line.AbsoluteLineIndex,
                    startCol,
                    colLen,
                    idx,
                    needle.Length,
                    matched);

                _matches.Add(match);
                if (!_matchesByLine.TryGetValue(line.AbsoluteLineIndex, out List<TerminalScrollbackSearchMatch>? lineList))
                {
                    lineList = new List<TerminalScrollbackSearchMatch>();
                    _matchesByLine[line.AbsoluteLineIndex] = lineList;
                }
                lineList.Add(match);

                pos = idx + Math.Max(1, needle.Length);
            }
        }
    }

#if !PQSHELL_TERMINAL_CORE_ONLY
    /// <summary>
    /// Compact incremental <c>Ctrl+F</c> scrollback search bar built strictly from
    /// <c>Sza.UiKit</c> chrome (<c>KitTextBox</c>, <c>KitCommandBar</c>) and a custom
    /// <c>FrameworkElement</c> status indicator honoring <see cref="TerminalThemePalette"/>.
    /// </summary>
    public sealed class TerminalSearchBar : DockPanel, IDisposable
    {
        private readonly TerminalThemePalette _palette;
        private readonly KitTextBox _queryBox;
        private readonly TerminalSearchStatusElement _statusElement;
        private readonly KitCommandBar _commandBar;
        private TerminalViewportControl? _viewport;
        private TerminalScrollbackSearchEngine? _engine;
        private bool _isOpen;
        private bool _disposed;

        public TerminalSearchBar(TerminalThemePalette palette, TerminalViewportControl? viewport = null)
        {
            _palette = palette ?? throw new ArgumentNullException(nameof(palette));

            LastChildFill = true;
            Visibility = Visibility.Collapsed;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;

            AutomationProperties.SetName(this, "Terminal search bar");
            AutomationProperties.SetAutomationId(this, "pqshell.terminal.searchbar");

            _queryBox = new KitTextBox
            {
                Placeholder = "Search terminal.. (Ctrl+F)"
            };
            AutomationProperties.SetName(_queryBox, "Search terminal scrollback");
            AutomationProperties.SetAutomationId(_queryBox, "pqshell.terminal.search.query");

            _statusElement = new TerminalSearchStatusElement(_palette);

            var commands = new[]
            {
                new KitCommand("term.search.case", "Aa", _ =>
                {
                    if (_engine != null)
                    {
                        _engine.SetCaseSensitive(!_engine.CaseSensitive);
                        UpdateStatus();
                        _commandBar!.Refresh();
                    }
                    return Task.CompletedTask;
                })
                {
                    Place = CommandPlace.Bar,
                    Checked = () => _engine?.CaseSensitive == true,
                    Hint = "Match case"
                },
                new KitCommand("term.search.prev", "Previous", _ =>
                {
                    NavigatePrevious();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.prev",
                    Place = CommandPlace.Bar,
                    Shortcut = "Shift+Enter",
                    CanRun = _ => _engine != null && _engine.MatchCount > 0
                },
                new KitCommand("term.search.next", "Next", _ =>
                {
                    NavigateNext();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.next",
                    Place = CommandPlace.Bar,
                    Shortcut = "Enter",
                    CanRun = _ => _engine != null && _engine.MatchCount > 0
                },
                new KitCommand("term.search.close", "Close", _ =>
                {
                    Close();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.close",
                    Place = CommandPlace.Bar,
                    Shortcut = "Escape"
                }
            };

            _commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            AutomationProperties.SetName(_commandBar, "Terminal search actions");
            AutomationProperties.SetAutomationId(_commandBar, "pqshell.terminal.search.actions");

            DockPanel.SetDock(_commandBar, Dock.Right);
            DockPanel.SetDock(_statusElement, Dock.Right);
            Children.Add(_commandBar);
            Children.Add(_statusElement);
            Children.Add(_queryBox);

            ApplyMetricsAndTheme();

            _queryBox.TextChanged += OnQueryTextChanged;
            _queryBox.PreviewKeyDown += OnQueryPreviewKeyDown;
            _palette.Changed += OnPaletteChanged;

            if (viewport != null)
            {
                AttachViewport(viewport);
            }
        }

        public bool IsSearchOpen => _isOpen;
        public string QueryText => _queryBox.Text ?? string.Empty;
        public string StatusText => _engine?.StatusText ?? string.Empty;

        public event EventHandler? Closed;

        public void AttachViewport(TerminalViewportControl? viewport)
        {
            if (_engine != null)
            {
                _engine.ResultsChanged -= OnSearchResultsChanged;
                _engine.ActiveMatchChanged -= OnActiveMatchChanged;
            }
            if (_viewport != null)
            {
                _viewport.Controller.SearchRequested -= OnViewportSearchRequested;
            }

            _viewport = viewport;
            _engine = viewport?.SearchEngine;

            if (_viewport != null)
            {
                _viewport.Controller.SearchRequested += OnViewportSearchRequested;
            }
            if (_engine != null)
            {
                _engine.ResultsChanged += OnSearchResultsChanged;
                _engine.ActiveMatchChanged += OnActiveMatchChanged;
            }

            UpdateStatus();
            _commandBar.Refresh();
        }

        public void Open(string? initialQuery = null)
        {
            _isOpen = true;
            Visibility = Visibility.Visible;
            if (initialQuery != null)
            {
                _queryBox.Text = initialQuery;
            }
            _queryBox.Focus();
            _queryBox.SelectAll();
            if (!string.IsNullOrEmpty(_queryBox.Text))
            {
                _engine?.Search(_queryBox.Text);
            }
            UpdateStatus();
            _commandBar.Refresh();
        }

        public void Close()
        {
            if (!_isOpen && Visibility == Visibility.Collapsed)
            {
                return;
            }
            _isOpen = false;
            Visibility = Visibility.Collapsed;
            _engine?.Clear();
            UpdateStatus();
            _commandBar.Refresh();
            _viewport?.Focus();
            Closed?.Invoke(this, EventArgs.Empty);
        }

        public void RefreshSearch()
        {
            if (!_isOpen || _engine == null)
            {
                return;
            }
            _engine.Refresh();
            UpdateStatus();
            _commandBar.Refresh();
        }

        public void NavigateNext()
        {
            if (_engine == null)
            {
                return;
            }
            _ = _engine.NextMatch();
            UpdateStatus();
        }

        public void NavigatePrevious()
        {
            if (_engine == null)
            {
                return;
            }
            _ = _engine.PreviousMatch();
            UpdateStatus();
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            AttachViewport(null);
            _queryBox.TextChanged -= OnQueryTextChanged;
            _queryBox.PreviewKeyDown -= OnQueryPreviewKeyDown;
            _palette.Changed -= OnPaletteChanged;
        }

        protected override void OnRender(DrawingContext dc)
        {
            double w = ActualWidth;
            double h = ActualHeight;
            if (w > 1.0 && h > 1.0)
            {
                dc.DrawRectangle(_palette.GetChromeBrush(TerminalChromeToken.SearchBarBackground), null, new Rect(0, 0, w, h));
                double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
                double yBottom = TerminalMetricsSnapshot.SnapToDevicePixels(h - 0.5, ppd);
                dc.DrawLine(_palette.SearchBarBorderPen, new Point(0, yBottom), new Point(w, yBottom));
            }
            base.OnRender(dc);
        }

        private void ApplyMetricsAndTheme()
        {
            TerminalMetricsSnapshot m = _palette.Metrics;
            double gap = m.SearchBarGap;
            MinHeight = m.SearchBarHeight;
            _queryBox.Margin = new Thickness(gap, gap * 0.5, gap * 0.5, gap * 0.5);
            _statusElement.Margin = new Thickness(gap * 0.5, gap * 0.5, gap * 0.5, gap * 0.5);
            _commandBar.Margin = new Thickness(0, gap * 0.25, gap * 0.5, gap * 0.25);
            InvalidateVisual();
            _statusElement.InvalidateVisual();
        }

        private void UpdateStatus()
        {
            string text = _engine?.StatusText ?? string.Empty;
            _statusElement.StatusText = text;
            AutomationProperties.SetItemStatus(_queryBox, text);
        }

        private void OnQueryTextChanged(object sender, TextChangedEventArgs e)
        {
            _engine?.Search(_queryBox.Text);
            UpdateStatus();
            _commandBar.Refresh();
        }

        private void OnQueryPreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Enter || e.Key == Key.F3)
            {
                if ((Keyboard.Modifiers & ModifierKeys.Shift) != 0)
                {
                    NavigatePrevious();
                }
                else
                {
                    NavigateNext();
                }
                e.Handled = true;
            }
            else if (e.Key == Key.Escape)
            {
                Close();
                e.Handled = true;
            }
        }

        private void OnViewportSearchRequested(object? sender, EventArgs e)
        {
            Open();
        }

        private void OnSearchResultsChanged(object? sender, EventArgs e)
        {
            UpdateStatus();
            _commandBar.Refresh();
        }

        private void OnActiveMatchChanged(object? sender, TerminalScrollbackSearchMatch? match)
        {
            _ = match;
            UpdateStatus();
        }

        private void OnPaletteChanged(object? sender, EventArgs e)
        {
            ApplyMetricsAndTheme();
        }
    }

    internal sealed class TerminalSearchStatusElement : FrameworkElement
    {
        private readonly TerminalThemePalette _palette;
        private string _statusText = string.Empty;

        public TerminalSearchStatusElement(TerminalThemePalette palette)
        {
            _palette = palette;
            MinWidth = 76.0;
            VerticalAlignment = VerticalAlignment.Center;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Search match count");
            AutomationProperties.SetAutomationId(this, "pqshell.terminal.search.status");
        }

        public string StatusText
        {
            get => _statusText;
            set
            {
                if (!string.Equals(_statusText, value, StringComparison.Ordinal))
                {
                    _statusText = value ?? string.Empty;
                    AutomationProperties.SetName(this, string.IsNullOrEmpty(_statusText) ? "Search match count" : _statusText);
                    InvalidateVisual();
                }
            }
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            TerminalMetricsSnapshot m = _palette.Metrics;
            return new Size(Math.Max(76.0, m.FontSize * 6.5), Math.Max(18.0, m.LineHeight));
        }

        protected override void OnRender(DrawingContext dc)
        {
            if (string.IsNullOrEmpty(_statusText))
            {
                return;
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            TerminalMetricsSnapshot m = _palette.Metrics;
            var tf = new Typeface(new FontFamily("Segoe UI Variable Text, Segoe UI"), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Brush brush = _palette.GetChromeBrush(TerminalChromeToken.MutedForeground);
            var ft = new FormattedText(
                _statusText,
                System.Globalization.CultureInfo.CurrentUICulture,
                FlowDirection.LeftToRight,
                tf,
                Math.Max(10.0, m.FontSize - 1.0),
                brush,
                ppd);

            double x = Math.Max(0.0, ActualWidth - ft.Width - 4.0);
            double y = Math.Max(0.0, (ActualHeight - ft.Height) * 0.5);
            dc.DrawText(ft, new Point(TerminalMetricsSnapshot.SnapToDevicePixels(x, ppd), TerminalMetricsSnapshot.SnapToDevicePixels(y, ppd)));
        }
    }
#endif
}
