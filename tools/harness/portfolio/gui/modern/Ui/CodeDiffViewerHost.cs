#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.CodeChanges;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Syntax-highlighted unified and side-by-side code diff viewer surface host honoring
    /// non-color <c>+</c>/<c>-</c>/<c>@</c> markers, responsive auto layout switching,
    /// whitespace/wrap toggles, change/hunk jumps, guard banners, and <c>Sza.UiKit</c> theme tokens.
    /// </summary>
    public sealed class CodeDiffViewerHost : IRichSurfaceHost, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly CodeDiffSurfaceController _controller;
        private CodeDiffCanvasElement? _canvas;
        private CodeDiffGuardBannerElement? _guardBanner;
        private KitCommandBar? _commandBar;
        private KitTextBox? _searchBox;
        private bool _guardIsError;
        private bool _disposed;

        public CodeDiffViewerHost(PqKitHost host, string surfaceId = "code-diff-viewer", string title = "Code diff viewer")
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _resolver = new RichSurfacePaletteResolver(_host);
            _controller = new CodeDiffSurfaceController(surfaceId, title);
            _controller.ApplyTheme(_resolver.BuildTokenMap());
            _controller.ApplyMetrics(_resolver.BuildMetricsSnapshot());
        }

        public string SurfaceId => _controller.SurfaceId;
        public RichSurfaceKind Kind => _controller.Kind;
        public RichSurfaceAccessibility Accessibility => _controller.Accessibility;
        public RichSurfaceThemeTokenMap ThemeTokens => _controller.ThemeTokens;
        public RichSurfaceMetricsSnapshot Metrics => _controller.Metrics;
        public bool SupportsSearch => _controller.SupportsSearch;
        public CodeDiffSurfaceController Controller => _controller;

        public event EventHandler<DiffLayoutPreference>? LayoutPreferenceChanged;
        public event EventHandler<bool>? IgnoreWhitespaceChanged;
        public event EventHandler<bool>? WordWrapChanged;

        public void LoadUnifiedDiff(string? diffText, string? languageHint = null)
        {
            _guardIsError = false;
            _controller.LoadUnifiedDiff(diffText, languageHint);
            RefreshGuardAndCanvas();
        }

        public void LoadTexts(string? oldText, string? newText, string oldLabel = "old", string newLabel = "new", string? languageHint = null)
        {
            _guardIsError = false;
            _controller.LoadTexts(oldText, newText, oldLabel, newLabel, languageHint);
            RefreshGuardAndCanvas();
        }

        public void LoadPayload(FileDiffPayload payload)
        {
            if (payload == null)
            {
                throw new ArgumentNullException(nameof(payload));
            }

            _controller.IgnoreWhitespace = payload.IgnoreWhitespace;
            if (!string.IsNullOrWhiteSpace(payload.ErrorDetail))
            {
                _guardIsError = true;
                _controller.LoadUnifiedDiff(string.Empty, payload.LanguageHint);
                _controller.SetGuardState(isBinary: false, isTruncated: false, payload.ErrorDetail);
            }
            else if (payload.IsBinary)
            {
                _guardIsError = false;
                _controller.LoadUnifiedDiff(string.Empty, payload.LanguageHint);
                string notice = string.IsNullOrWhiteSpace(payload.GuardNotice)
                    ? "Binary file - text diff preview skipped."
                    : payload.GuardNotice;
                _controller.SetGuardState(isBinary: true, isTruncated: false, notice);
            }
            else
            {
                _guardIsError = false;
                _controller.LoadUnifiedDiff(payload.UnifiedDiff, payload.LanguageHint);
                _controller.SetGuardState(isBinary: false, isTruncated: payload.IsTruncated, payload.GuardNotice);
            }

            RefreshGuardAndCanvas();
        }

        public void SetGuardBanner(bool isBinary, bool isTruncated, string? notice, bool isError = false)
        {
            _guardIsError = isError;
            _controller.SetGuardState(isBinary, isTruncated, notice);
            RefreshGuardAndCanvas();
        }

        public void SetLayoutPreference(DiffLayoutPreference preference)
        {
            double? width = _canvas != null && _canvas.ActualWidth > 0 ? _canvas.ActualWidth : (double?)null;
            _controller.SetLayoutPreference(preference, width);
            _commandBar?.Refresh();
            _canvas?.InvalidateVisual();
            LayoutPreferenceChanged?.Invoke(this, preference);
        }

        public DiffLayoutPreference CycleLayoutPreference()
        {
            DiffLayoutPreference next = _controller.LayoutPreference switch
            {
                DiffLayoutPreference.Auto => DiffLayoutPreference.SideBySide,
                DiffLayoutPreference.SideBySide => DiffLayoutPreference.Unified,
                _ => DiffLayoutPreference.Auto
            };
            SetLayoutPreference(next);
            return next;
        }

        public void SetIgnoreWhitespace(bool ignore)
        {
            _controller.IgnoreWhitespace = ignore;
            _commandBar?.Refresh();
            _canvas?.InvalidateVisual();
            IgnoreWhitespaceChanged?.Invoke(this, ignore);
        }

        public void SetWordWrap(bool wrap)
        {
            _controller.WordWrap = wrap;
            _commandBar?.Refresh();
            _canvas?.InvalidateVisual();
            WordWrapChanged?.Invoke(this, wrap);
        }

        public void ApplyTheme(RichSurfaceThemeTokenMap tokens) => _controller.ApplyTheme(tokens);
        public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics) => _controller.ApplyMetrics(metrics);
        public string GetAccessibleSummary() => _controller.GetAccessibleSummary();

        public FrameworkElement CreateElement(IPageSession? session = null)
        {
            _ = session;
            _searchBox = new KitTextBox
            {
                Placeholder = "Search diff.. (Ctrl+F, F3/Shift+F3)",
                Visibility = Visibility.Collapsed
            };
            AutomationProperties.SetName(_searchBox, "Search " + Accessibility.AccessibleName);
            AutomationProperties.SetAutomationId(_searchBox, Accessibility.AutomationId + ".search");

            _guardBanner = new CodeDiffGuardBannerElement(_host, _resolver, _controller, () => _guardIsError);
            _canvas = new CodeDiffCanvasElement(
                _host,
                _resolver,
                _controller,
                ToggleSearchBox,
                () => CycleLayoutPreference(),
                () => SetIgnoreWhitespace(!_controller.IgnoreWhitespace),
                () => SetWordWrap(!_controller.WordWrap));

            _canvas.SizeChanged += (_, e) =>
            {
                if (_controller.LayoutPreference == DiffLayoutPreference.Auto && e.NewSize.Width > 0)
                {
                    _controller.ApplyAvailableWidth(e.NewSize.Width);
                    _commandBar?.Refresh();
                    _canvas.InvalidateVisual();
                }
            };
            _canvas.Loaded += (_, _) =>
            {
                if (_controller.LayoutPreference == DiffLayoutPreference.Auto && _canvas.ActualWidth > 0)
                {
                    _controller.ApplyAvailableWidth(_canvas.ActualWidth);
                    _commandBar?.Refresh();
                    _canvas.InvalidateVisual();
                }
            };

            _searchBox.TextChanged += (_, _) =>
            {
                _controller.Search(_searchBox.Text);
                _canvas.InvalidateVisual();
            };
            _searchBox.KeyDown += (_, e) =>
            {
                if (e.Key == Key.Enter)
                {
                    if ((Keyboard.Modifiers & ModifierKeys.Shift) != 0) _controller.PreviousMatch(); else _controller.NextMatch();
                    _canvas.InvalidateVisual();
                    e.Handled = true;
                }
                else if (e.Key == Key.Escape)
                {
                    _searchBox.Visibility = Visibility.Collapsed;
                    _canvas.Focus();
                    e.Handled = true;
                }
            };

            var commands = new[]
            {
                new KitCommand("diff.mode", "Auto", _ =>
                {
                    CycleLayoutPreference();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.view-split",
                    Place = CommandPlace.Bar,
                    LiveCaption = FormatLayoutCaption,
                    Shortcut = "M"
                },
                new KitCommand("diff.whitespace", "Ignore whitespace", _ =>
                {
                    SetIgnoreWhitespace(!_controller.IgnoreWhitespace);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.edit",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.IgnoreWhitespace ? "Whitespace: Ignored" : "Ignore whitespace",
                    Shortcut = "Alt+W"
                },
                new KitCommand("diff.wordwrap", "Word wrap", _ =>
                {
                    SetWordWrap(!_controller.WordWrap);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.density",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.WordWrap ? "Wrap: On" : "Word wrap",
                    Shortcut = "Alt+Z"
                },
                new KitCommand("diff.prev-change", "Prev change", _ =>
                {
                    _controller.PreviousChange();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.up", Place = CommandPlace.Bar, Shortcut = "Shift+F8" },
                new KitCommand("diff.next-change", "Next change", _ =>
                {
                    _controller.NextChange();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.down", Place = CommandPlace.Bar, Shortcut = "F8" },
                new KitCommand("diff.prev-hunk", "Prev hunk", _ =>
                {
                    _controller.PreviousHunk();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.prev", Place = CommandPlace.Bar, Shortcut = "Shift+F7" },
                new KitCommand("diff.next-hunk", "Next hunk", _ =>
                {
                    _controller.NextHunk();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.next", Place = CommandPlace.Bar, Shortcut = "F7" },
                new KitCommand("diff.search", "Find", _ =>
                {
                    ToggleSearchBox();
                    return Task.CompletedTask;
                }) { Glyph = "nav.search", Place = CommandPlace.Bar, Shortcut = "Ctrl+F" }
            };

            var root = new DockPanel { LastChildFill = true };
            AutomationProperties.SetName(root, Accessibility.AccessibleName);
            AutomationProperties.SetAutomationId(root, Accessibility.AutomationId + ".shell");

            _commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_commandBar, Accessibility.AccessibleName + " commands");
            AutomationProperties.SetAutomationId(_commandBar, Accessibility.AutomationId + ".commands");
            DockPanel.SetDock(_commandBar, Dock.Top);
            root.Children.Add(_commandBar);

            DockPanel.SetDock(_guardBanner, Dock.Top);
            root.Children.Add(_guardBanner);

            RichSurfaceMetricsSnapshot metrics = _controller.Metrics;
            _searchBox.Margin = new Thickness(metrics.Gap, metrics.Gap / 2.0, metrics.Gap, metrics.Gap / 2.0);
            DockPanel.SetDock(_searchBox, Dock.Top);
            root.Children.Add(_searchBox);

            root.Children.Add(_canvas);
            SyncGuardBannerVisibility();
            return root;
        }

        public CustomPage BuildPage()
        {
            return new CustomPage
            {
                Create = session => CreateElement(session)
            };
        }

        private string FormatLayoutCaption()
        {
            return _controller.LayoutPreference switch
            {
                DiffLayoutPreference.SideBySide => "Side-by-side",
                DiffLayoutPreference.Unified => "Unified",
                _ => _controller.ViewMode == DiffViewMode.SideBySide ? "Auto (Side-by-side)" : "Auto (Unified)"
            };
        }

        private void RefreshGuardAndCanvas()
        {
            SyncGuardBannerVisibility();
            _commandBar?.Refresh();
            _guardBanner?.InvalidateVisual();
            _canvas?.InvalidateVisual();
        }

        private void SyncGuardBannerVisibility()
        {
            if (_guardBanner == null)
            {
                return;
            }

            bool show = _controller.IsBinary ||
                        _controller.IsTruncated ||
                        !string.IsNullOrWhiteSpace(_controller.GuardNotice);
            _guardBanner.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            _guardBanner.InvalidateMeasure();
            _guardBanner.InvalidateVisual();
        }

        private void ToggleSearchBox()
        {
            if (_searchBox == null) return;
            _searchBox.Visibility = Visibility.Visible;
            _searchBox.Focus();
            _searchBox.SelectAll();
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _resolver.Dispose();
        }
    }

    internal sealed class CodeDiffGuardBannerElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly CodeDiffSurfaceController _controller;
        private readonly Func<bool> _isError;

        public CodeDiffGuardBannerElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            CodeDiffSurfaceController controller,
            Func<bool> isError)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            _isError = isError;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Diff guard notice");
            AutomationProperties.SetAutomationId(this, controller.Accessibility.AutomationId + ".guard");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            if (Visibility != Visibility.Visible)
            {
                return new Size(0, 0);
            }

            RichSurfaceMetricsSnapshot m = _controller.Metrics;
            double width = double.IsInfinity(availableSize.Width) ? 400.0 : availableSize.Width;
            double height = Math.Max(28.0, m.LineHeight + m.Gap * 2.0);
            return new Size(width, height);
        }

        protected override void OnRender(DrawingContext dc)
        {
            if (Visibility != Visibility.Visible || ActualWidth <= 2 || ActualHeight <= 2)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _controller.Metrics;
            CodeChangesTone tone = CodeChangesThemeAdapter.ForGuardBanner(_controller.IsBinary, _isError());
            Brush? bg = _resolver.ResolveBrush(this, tone.FillRole);
            Brush? ink = _resolver.ResolveBrush(this, tone.InkRole);
            Pen? borderPen = _resolver.CreatePen(this, tone.BorderRole, m.BorderThickness);

            dc.DrawRectangle(bg, null, new Rect(0, 0, ActualWidth, ActualHeight));
            if (borderPen != null)
            {
                dc.DrawLine(borderPen, new Point(0, ActualHeight - 0.5), new Point(ActualWidth, ActualHeight - 0.5));
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            double x = m.Gutter;
            var badgeFt = new FormattedText(tone.Badge, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, ink, ppd);
            double textY = Math.Max(2.0, (ActualHeight - badgeFt.Height) / 2.0);
            dc.DrawText(badgeFt, new Point(x, textY));
            x += badgeFt.Width + m.Gutter;

            string message = string.IsNullOrWhiteSpace(_controller.GuardNotice)
                ? tone.AccessibleLabel
                : _controller.GuardNotice;
            var msgFt = new FormattedText(message, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, ink, ppd)
            {
                MaxTextWidth = Math.Max(20.0, ActualWidth - x - m.Gutter),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
            dc.DrawText(msgFt, new Point(x, Math.Max(2.0, (ActualHeight - msgFt.Height) / 2.0)));
        }
    }

    internal sealed class CodeDiffCanvasElement : RichSurfaceElementBase
    {
        private readonly CodeDiffSurfaceController _controller;
        private readonly Action _openSearch;
        private readonly Action _cycleLayout;
        private readonly Action _toggleWhitespace;
        private readonly Action _toggleWordWrap;

        public CodeDiffCanvasElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            CodeDiffSurfaceController controller,
            Action openSearch,
            Action cycleLayout,
            Action toggleWhitespace,
            Action toggleWordWrap)
            : base(host, resolver, controller)
        {
            _controller = controller;
            _openSearch = openSearch;
            _cycleLayout = cycleLayout;
            _toggleWhitespace = toggleWhitespace;
            _toggleWordWrap = toggleWordWrap;

            MouseWheel += (_, e) =>
            {
                _controller.ScrollByLines(e.Delta > 0 ? -3 : 3);
                InvalidateVisual();
                e.Handled = true;
            };
            MouseDown += (_, _) => Focus();
            KeyDown += OnCanvasKeyDown;
        }

        private void OnCanvasKeyDown(object sender, KeyEventArgs e)
        {
            bool ctrl = (Keyboard.Modifiers & ModifierKeys.Control) != 0;
            bool shift = (Keyboard.Modifiers & ModifierKeys.Shift) != 0;
            bool alt = (Keyboard.Modifiers & ModifierKeys.Alt) != 0;
            Key key = e.Key == Key.System ? e.SystemKey : e.Key;

            if (ctrl && key == Key.F) { _openSearch(); e.Handled = true; }
            else if (alt && key == Key.Z) { _toggleWordWrap(); e.Handled = true; }
            else if (alt && key == Key.W) { _toggleWhitespace(); e.Handled = true; }
            else if (key == Key.M) { _cycleLayout(); e.Handled = true; }
            else if (key == Key.F8) { if (shift) _controller.PreviousChange(); else _controller.NextChange(); InvalidateVisual(); e.Handled = true; }
            else if (key == Key.F7) { if (shift) _controller.PreviousHunk(); else _controller.NextHunk(); InvalidateVisual(); e.Handled = true; }
            else if (key == Key.F3) { if (shift) _controller.PreviousMatch(); else _controller.NextMatch(); InvalidateVisual(); e.Handled = true; }
            else if (key == Key.Down) { _controller.ScrollByLines(1); InvalidateVisual(); e.Handled = true; }
            else if (key == Key.Up) { _controller.ScrollByLines(-1); InvalidateVisual(); e.Handled = true; }
            else if (key == Key.PageDown) { _controller.ScrollByLines(20); InvalidateVisual(); e.Handled = true; }
            else if (key == Key.PageUp) { _controller.ScrollByLines(-20); InvalidateVisual(); e.Handled = true; }
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 2 || height <= 2) return;

            RichSurfaceMetricsSnapshot m = _controller.Metrics;
            Brush? bg = Resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? textMuted = Resolver.ResolveBrush(this, "TextMuted");
            Pen? splitPen = Resolver.CreatePen(this, "Hairline", m.BorderThickness);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double rowH = Math.Max(m.LineHeight, m.MonospaceTextSize + 5);
            double charW = Math.Max(6.0, CreateText("M", m.MonospaceTextSize, textMuted, monospace: true).WidthIncludingTrailingWhitespace);
            string emptyText = (_controller.IsBinary || !string.IsNullOrWhiteSpace(_controller.GuardNotice))
                ? (string.IsNullOrWhiteSpace(_controller.GuardNotice) ? "Binary file - text diff preview skipped." : _controller.GuardNotice)
                : "No diff loaded.";

            if (_controller.ViewMode == DiffViewMode.Unified)
            {
                var lines = _controller.UnifiedLines;
                if (lines.Count == 0)
                {
                    dc.DrawText(CreateText(emptyText, m.TextSize, textMuted), new Point(m.Gutter, m.Gutter));
                    DrawFocusRing(dc, new Rect(0, 0, width, height));
                    return;
                }

                if (!_controller.WordWrap)
                {
                    int maxVisible = Math.Max(1, (int)Math.Ceiling(height / rowH));
                    for (int i = 0; i < maxVisible; i++)
                    {
                        int idx = _controller.ScrollOffsetLines + i;
                        if (idx >= lines.Count) break;
                        DrawDiffLine(dc, lines[idx], 0, i * rowH, width, rowH, m, dualLineNumbers: true);
                    }
                }
                else
                {
                    double gutterW = 4 + m.MonospaceTextSize * 7.9;
                    int maxChars = Math.Max(8, (int)Math.Floor((width - gutterW - 6) / charW));
                    double y = 0;
                    int idx = _controller.ScrollOffsetLines;
                    while (idx < lines.Count && y < height)
                    {
                        UnifiedDiffLine line = lines[idx++];
                        IReadOnlyList<IReadOnlyList<CodeSyntaxToken>> subLines = CodeDiffWrapHelper.WrapTokens(line.Tokens, maxChars);
                        double blockH = subLines.Count * rowH;
                        DrawWrappedDiffLine(dc, line, subLines, 0, y, width, rowH, blockH, m, dualLineNumbers: true);
                        y += blockH;
                    }
                }
            }
            else
            {
                var rows = _controller.SideBySideRows;
                if (rows.Count == 0)
                {
                    dc.DrawText(CreateText(emptyText, m.TextSize, textMuted), new Point(m.Gutter, m.Gutter));
                    DrawFocusRing(dc, new Rect(0, 0, width, height));
                    return;
                }

                double halfW = width / 2.0;
                if (!_controller.WordWrap)
                {
                    int maxVisible = Math.Max(1, (int)Math.Ceiling(height / rowH));
                    for (int i = 0; i < maxVisible; i++)
                    {
                        int idx = _controller.ScrollOffsetLines + i;
                        if (idx >= rows.Count) break;
                        SideBySideDiffRow row = rows[idx];
                        if (row.Left != null)
                        {
                            DrawDiffLine(dc, row.Left, 0, i * rowH, halfW, rowH, m, dualLineNumbers: false);
                        }
                        if (row.Right != null)
                        {
                            DrawDiffLine(dc, row.Right, halfW, i * rowH, halfW, rowH, m, dualLineNumbers: false);
                        }
                    }
                }
                else
                {
                    double gutterW = 4 + m.MonospaceTextSize * 4.9;
                    int maxChars = Math.Max(8, (int)Math.Floor((halfW - gutterW - 6) / charW));
                    double y = 0;
                    int idx = _controller.ScrollOffsetLines;
                    while (idx < rows.Count && y < height)
                    {
                        SideBySideDiffRow row = rows[idx++];
                        IReadOnlyList<IReadOnlyList<CodeSyntaxToken>>? leftSub = row.Left != null
                            ? CodeDiffWrapHelper.WrapTokens(row.Left.Tokens, maxChars)
                            : null;
                        IReadOnlyList<IReadOnlyList<CodeSyntaxToken>>? rightSub = row.Right != null
                            ? CodeDiffWrapHelper.WrapTokens(row.Right.Tokens, maxChars)
                            : null;
                        int pairRows = Math.Max(1, Math.Max(leftSub?.Count ?? 1, rightSub?.Count ?? 1));
                        double pairH = pairRows * rowH;

                        if (row.Left != null && leftSub != null)
                        {
                            DrawWrappedDiffLine(dc, row.Left, leftSub, 0, y, halfW, rowH, pairH, m, dualLineNumbers: false);
                        }
                        if (row.Right != null && rightSub != null)
                        {
                            DrawWrappedDiffLine(dc, row.Right, rightSub, halfW, y, halfW, rowH, pairH, m, dualLineNumbers: false);
                        }

                        y += pairH;
                    }
                }

                if (splitPen != null)
                {
                    dc.DrawLine(splitPen, new Point(halfW, 0), new Point(halfW, height));
                }
            }

            DrawFocusRing(dc, new Rect(0, 0, width, height));
        }

        private void DrawDiffLine(
            DrawingContext dc,
            UnifiedDiffLine line,
            double x,
            double y,
            double width,
            double rowH,
            RichSurfaceMetricsSnapshot m,
            bool dualLineNumbers)
        {
            Brush? lineBg = Resolver.ResolveBrush(this, line.BackgroundRole);
            Brush? markerInk = Resolver.ResolveBrush(this, line.MarkerInkRole);
            Brush? mutedInk = Resolver.ResolveBrush(this, "TextMuted");

            dc.DrawRectangle(lineBg, null, new Rect(x, y, width, rowH));
            double textStartX = DrawLineGutter(dc, line, x, y, m, dualLineNumbers, markerInk, mutedInk);

            double maxX = x + width - 4;
            DrawTokenRun(dc, line.Tokens, textStartX, y + 1, maxX, m);
        }

        private void DrawWrappedDiffLine(
            DrawingContext dc,
            UnifiedDiffLine line,
            IReadOnlyList<IReadOnlyList<CodeSyntaxToken>> subLines,
            double x,
            double y,
            double width,
            double rowH,
            double blockH,
            RichSurfaceMetricsSnapshot m,
            bool dualLineNumbers)
        {
            Brush? lineBg = Resolver.ResolveBrush(this, line.BackgroundRole);
            Brush? markerInk = Resolver.ResolveBrush(this, line.MarkerInkRole);
            Brush? mutedInk = Resolver.ResolveBrush(this, "TextMuted");

            dc.DrawRectangle(lineBg, null, new Rect(x, y, width, blockH));
            double textStartX = DrawLineGutter(dc, line, x, y, m, dualLineNumbers, markerInk, mutedInk);
            double maxX = x + width - 4;

            for (int r = 0; r < subLines.Count; r++)
            {
                DrawTokenRun(dc, subLines[r], textStartX, y + (r * rowH) + 1, maxX, m);
            }
        }

        private double DrawLineGutter(
            DrawingContext dc,
            UnifiedDiffLine line,
            double x,
            double y,
            RichSurfaceMetricsSnapshot m,
            bool dualLineNumbers,
            Brush? markerInk,
            Brush? mutedInk)
        {
            double cx = x + 4;
            if (dualLineNumbers)
            {
                string oldNum = line.OldLineNumber.HasValue ? line.OldLineNumber.Value.ToString(CultureInfo.InvariantCulture).PadLeft(4) : "    ";
                string newNum = line.NewLineNumber.HasValue ? line.NewLineNumber.Value.ToString(CultureInfo.InvariantCulture).PadLeft(4) : "    ";
                dc.DrawText(CreateText($"{oldNum} {newNum}", m.SmallTextSize, mutedInk, monospace: true), new Point(cx, y + 2));
                cx += m.MonospaceTextSize * 6.5;
            }
            else
            {
                int? num = line.Kind == DiffLineKind.Removed ? line.OldLineNumber : (line.NewLineNumber ?? line.OldLineNumber);
                string numStr = num.HasValue ? num.Value.ToString(CultureInfo.InvariantCulture).PadLeft(4) : "    ";
                dc.DrawText(CreateText(numStr, m.SmallTextSize, mutedInk, monospace: true), new Point(cx, y + 2));
                cx += m.MonospaceTextSize * 3.5;
            }

            dc.DrawText(CreateText(line.Marker, m.MonospaceTextSize, markerInk, monospace: true, weight: FontWeights.Bold), new Point(cx, y + 1));
            cx += m.MonospaceTextSize * 1.4;
            return cx;
        }

        private void DrawTokenRun(
            DrawingContext dc,
            IReadOnlyList<CodeSyntaxToken> tokens,
            double startX,
            double y,
            double maxX,
            RichSurfaceMetricsSnapshot m)
        {
            double cx = startX;
            for (int i = 0; i < tokens.Count; i++)
            {
                if (cx >= maxX) break;
                CodeSyntaxToken token = tokens[i];
                Brush? tokenBrush = Resolver.ResolveBrush(this, token.InkRole);
                FormattedText ft = CreateText(token.Text, m.MonospaceTextSize, tokenBrush, monospace: true);
                dc.DrawText(ft, new Point(cx, y));
                cx += ft.WidthIncludingTrailingWhitespace;
            }
        }
    }
}
