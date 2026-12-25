#nullable enable
using System;
using System.Globalization;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Syntax-highlighted unified and side-by-side code diff viewer surface host honoring
    /// non-color <c>+</c>/<c>-</c>/<c>@</c> markers and <c>Sza.UiKit</c> theme tokens.
    /// </summary>
    public sealed class CodeDiffViewerHost : IRichSurfaceHost, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly CodeDiffSurfaceController _controller;
        private CodeDiffCanvasElement? _canvas;
        private KitTextBox? _searchBox;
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

        public void LoadUnifiedDiff(string? diffText, string? languageHint = null)
        {
            _controller.LoadUnifiedDiff(diffText, languageHint);
            _canvas?.InvalidateVisual();
        }

        public void LoadTexts(string? oldText, string? newText, string oldLabel = "old", string newLabel = "new", string? languageHint = null)
        {
            _controller.LoadTexts(oldText, newText, oldLabel, newLabel, languageHint);
            _canvas?.InvalidateVisual();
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

            _canvas = new CodeDiffCanvasElement(_host, _resolver, _controller, ToggleSearchBox);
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
                new KitCommand("diff.mode", "Side-by-side", _ =>
                {
                    _controller.ToggleViewMode();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.view-split",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.ViewMode == DiffViewMode.Unified ? "Side-by-side" : "Unified",
                    Shortcut = "M"
                },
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

            return RichSurfaceLayoutHelper.CreateSurfaceShell(
                _host,
                commands,
                _searchBox,
                _canvas,
                Accessibility.AccessibleName,
                Accessibility.AutomationId);
        }

        public CustomPage BuildPage()
        {
            return new CustomPage
            {
                Create = session => CreateElement(session)
            };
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

    internal sealed class CodeDiffCanvasElement : RichSurfaceElementBase
    {
        private readonly CodeDiffSurfaceController _controller;
        private readonly Action _openSearch;

        public CodeDiffCanvasElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            CodeDiffSurfaceController controller,
            Action openSearch)
            : base(host, resolver, controller)
        {
            _controller = controller;
            _openSearch = openSearch;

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

            if (ctrl && e.Key == Key.F) { _openSearch(); e.Handled = true; }
            else if (e.Key == Key.M) { _controller.ToggleViewMode(); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.F7) { if (shift) _controller.PreviousHunk(); else _controller.NextHunk(); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.F3) { if (shift) _controller.PreviousMatch(); else _controller.NextMatch(); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.Down) { _controller.ScrollByLines(1); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.Up) { _controller.ScrollByLines(-1); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.PageDown) { _controller.ScrollByLines(20); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.PageUp) { _controller.ScrollByLines(-20); InvalidateVisual(); e.Handled = true; }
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
            int maxVisible = Math.Max(1, (int)Math.Ceiling(height / rowH));

            if (_controller.ViewMode == DiffViewMode.Unified)
            {
                var lines = _controller.UnifiedLines;
                if (lines.Count == 0)
                {
                    dc.DrawText(CreateText("No diff loaded.", m.TextSize, textMuted), new Point(m.Gutter, m.Gutter));
                    DrawFocusRing(dc, new Rect(0, 0, width, height));
                    return;
                }

                for (int i = 0; i < maxVisible; i++)
                {
                    int idx = _controller.ScrollOffsetLines + i;
                    if (idx >= lines.Count) break;
                    DrawDiffLine(dc, lines[idx], 0, i * rowH, width, rowH, m, dualLineNumbers: true);
                }
            }
            else
            {
                var rows = _controller.SideBySideRows;
                if (rows.Count == 0)
                {
                    dc.DrawText(CreateText("No diff loaded.", m.TextSize, textMuted), new Point(m.Gutter, m.Gutter));
                    DrawFocusRing(dc, new Rect(0, 0, width, height));
                    return;
                }

                double halfW = width / 2.0;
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

            double maxX = x + width - 4;
            foreach (CodeSyntaxToken token in line.Tokens)
            {
                if (cx >= maxX) break;
                Brush? tokenBrush = Resolver.ResolveBrush(this, token.InkRole);
                FormattedText ft = CreateText(token.Text, m.MonospaceTextSize, tokenBrush, monospace: true);
                dc.DrawText(ft, new Point(cx, y + 1));
                cx += ft.WidthIncludingTrailingWhitespace;
            }
        }
    }
}
