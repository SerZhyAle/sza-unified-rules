#nullable enable
using System;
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
    /// Built-in themed Markdown specification/document viewer host honoring <c>Sza.UiKit</c>
    /// <c>KitPalette</c> (Light/Dark/High Contrast) and <c>KitMetrics</c> (Compact/Comfortable).
    /// </summary>
    public sealed class MarkdownViewerHost : IRichSurfaceHost, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly MarkdownSurfaceController _controller;
        private MarkdownCanvasElement? _canvas;
        private KitTextBox? _searchBox;
        private bool _disposed;

        public MarkdownViewerHost(PqKitHost host, string surfaceId = "markdown-viewer", string title = "Document viewer")
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _resolver = new RichSurfacePaletteResolver(_host);
            _controller = new MarkdownSurfaceController(surfaceId, title);
            _controller.ApplyTheme(_resolver.BuildTokenMap());
            _controller.ApplyMetrics(_resolver.BuildMetricsSnapshot());
        }

        public string SurfaceId => _controller.SurfaceId;
        public RichSurfaceKind Kind => _controller.Kind;
        public RichSurfaceAccessibility Accessibility => _controller.Accessibility;
        public RichSurfaceThemeTokenMap ThemeTokens => _controller.ThemeTokens;
        public RichSurfaceMetricsSnapshot Metrics => _controller.Metrics;
        public bool SupportsSearch => _controller.SupportsSearch;
        public MarkdownSurfaceController Controller => _controller;

        public event EventHandler<MarkdownLinkActivatedEventArgs>? LinkActivated
        {
            add => _controller.LinkActivated += value;
            remove => _controller.LinkActivated -= value;
        }

        public void LoadMarkdown(string? markdown)
        {
            _controller.LoadMarkdown(markdown);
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
                Placeholder = "Search document.. (Ctrl+F, F3/Shift+F3)",
                Visibility = Visibility.Collapsed
            };
            AutomationProperties.SetName(_searchBox, "Search " + Accessibility.AccessibleName);
            AutomationProperties.SetAutomationId(_searchBox, Accessibility.AutomationId + ".search");

            _canvas = new MarkdownCanvasElement(_host, _resolver, _controller, ToggleSearchBox);
            _searchBox.TextChanged += (_, _) =>
            {
                _controller.Search(_searchBox.Text);
                _canvas.InvalidateVisual();
            };
            _searchBox.KeyDown += (_, e) =>
            {
                if (e.Key == Key.Enter)
                {
                    if ((Keyboard.Modifiers & ModifierKeys.Shift) != 0)
                    {
                        _controller.PreviousMatch();
                    }
                    else
                    {
                        _controller.NextMatch();
                    }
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
                new KitCommand("md.search", "Find", _ =>
                {
                    ToggleSearchBox();
                    return Task.CompletedTask;
                }) { Glyph = "nav.search", Place = CommandPlace.Bar, Shortcut = "Ctrl+F" },
                new KitCommand("md.prev-match", "Prev", _ =>
                {
                    _controller.PreviousMatch();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.prev", Place = CommandPlace.Bar, Shortcut = "Shift+F3" },
                new KitCommand("md.next-match", "Next", _ =>
                {
                    _controller.NextMatch();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.next", Place = CommandPlace.Bar, Shortcut = "F3" }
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
            if (_searchBox == null)
            {
                return;
            }
            if (_searchBox.Visibility == Visibility.Visible)
            {
                _searchBox.Focus();
                _searchBox.SelectAll();
            }
            else
            {
                _searchBox.Visibility = Visibility.Visible;
                _searchBox.Focus();
            }
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _resolver.Dispose();
        }
    }

    internal sealed class MarkdownCanvasElement : RichSurfaceElementBase
    {
        private readonly MarkdownSurfaceController _controller;
        private readonly Action _openSearch;

        public MarkdownCanvasElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            MarkdownSurfaceController controller,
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

            if (ctrl && e.Key == Key.F)
            {
                _openSearch();
                e.Handled = true;
            }
            else if (e.Key == Key.F3)
            {
                if (shift) _controller.PreviousMatch(); else _controller.NextMatch();
                InvalidateVisual();
                e.Handled = true;
            }
            else if (e.Key == Key.Down) { _controller.ScrollByLines(1); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.Up) { _controller.ScrollByLines(-1); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.PageDown) { _controller.PageDown(); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.PageUp) { _controller.PageUp(); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.Home) { _controller.ScrollToTop(); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.End) { _controller.ScrollToBottom(); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.Tab)
            {
                if (shift) _controller.FocusPreviousLink(); else _controller.FocusNextLink();
                InvalidateVisual();
                e.Handled = true;
            }
            else if (e.Key == Key.Enter && _controller.ActivateFocusedLink())
            {
                e.Handled = true;
            }
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 2 || height <= 2)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _controller.Metrics;
            Brush? bg = Resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? sunken = Resolver.ResolveBrush(this, "SurfaceSunken");
            Brush? band = Resolver.ResolveBrush(this, "Band");
            Brush? textPrimary = Resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = Resolver.ResolveBrush(this, "TextMuted");
            Brush? linkBrush = Resolver.ResolveBrush(this, "Link");
            Brush? markBack = Resolver.ResolveBrush(this, "MarkBack");
            Pen? borderPen = Resolver.CreatePen(this, "Hairline", m.BorderThickness);
            Pen? quotePen = Resolver.CreatePen(this, "Accent", 3.0);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double y = m.Gutter - (_controller.ScrollOffsetLines * m.LineHeight);
            double xBase = m.Gutter;
            double contentW = Math.Max(40, width - m.Gutter * 2);
            bool hasQuery = !string.IsNullOrWhiteSpace(_controller.SearchQuery);

            var blocks = _controller.Document.Blocks;
            if (blocks.Count == 0)
            {
                FormattedText emptyFt = CreateText("No document content loaded.", m.TextSize, textMuted);
                dc.DrawText(emptyFt, new Point(xBase, m.Gutter));
                DrawFocusRing(dc, new Rect(0, 0, width, height));
                return;
            }

            for (int bi = 0; bi < blocks.Count; bi++)
            {
                MarkdownBlock block = blocks[bi];
                if (block.Kind == MarkdownBlockKind.HorizontalRule)
                {
                    if (y >= -m.LineHeight && y <= height + m.LineHeight && borderPen != null)
                    {
                        dc.DrawLine(borderPen, new Point(xBase, y + m.Gap), new Point(xBase + contentW, y + m.Gap));
                    }
                    y += m.LineHeight;
                    continue;
                }

                if (block.Kind == MarkdownBlockKind.CodeBlock)
                {
                    string[] lines = block.RawText.Split('\n');
                    double boxH = Math.Max(m.LineHeight, lines.Length * m.LineHeight + m.Gap * 2);
                    if (y + boxH >= 0 && y <= height)
                    {
                        dc.DrawRectangle(sunken, borderPen, new Rect(xBase, y, contentW, boxH));
                        double ly = y + m.Gap;
                        foreach (string codeLine in lines)
                        {
                            FormattedText ft = CreateText(codeLine, m.MonospaceTextSize, textPrimary, monospace: true);
                            dc.DrawText(ft, new Point(xBase + m.Gap, ly));
                            ly += m.LineHeight;
                        }
                    }
                    y += boxH + m.Gap;
                    continue;
                }

                if (block.Kind == MarkdownBlockKind.Table && block.Table != null)
                {
                    int cols = Math.Max(1, block.Table.Headers.Count);
                    double colW = contentW / cols;
                    double rowH = Math.Max(m.LineHeight + 4, m.RowHeight);
                    double tableH = (1 + block.Table.Rows.Count) * rowH;
                    if (y + tableH >= 0 && y <= height)
                    {
                        dc.DrawRectangle(band, borderPen, new Rect(xBase, y, contentW, rowH));
                        for (int c = 0; c < cols; c++)
                        {
                            FormattedText hf = CreateText(block.Table.Headers[c], m.TextSize, textPrimary, weight: FontWeights.SemiBold);
                            dc.DrawText(hf, new Point(xBase + c * colW + m.Gap, y + 3));
                        }
                        double ry = y + rowH;
                        for (int r = 0; r < block.Table.Rows.Count; r++)
                        {
                            Brush? rBg = (r % 2 == 1) ? Resolver.ResolveBrush(this, "RowAlternate") : bg;
                            dc.DrawRectangle(rBg, borderPen, new Rect(xBase, ry, contentW, rowH));
                            for (int c = 0; c < cols; c++)
                            {
                                string cell = c < block.Table.Rows[r].Count ? block.Table.Rows[r][c] : string.Empty;
                                FormattedText cf = CreateText(cell, m.TextSize, textPrimary);
                                dc.DrawText(cf, new Point(xBase + c * colW + m.Gap, ry + 3));
                            }
                            ry += rowH;
                        }
                    }
                    y += tableH + m.Gap;
                    continue;
                }

                double fontSize = block.Kind == MarkdownBlockKind.Heading
                    ? Math.Max(m.TextSize, m.TitleTextSize + Math.Max(0, 3 - block.Level) * 2.0)
                    : m.TextSize;
                FontWeight weight = block.Kind == MarkdownBlockKind.Heading ? FontWeights.SemiBold : FontWeights.Normal;
                double indent = block.Kind == MarkdownBlockKind.ListItem ? (block.IndentLevel + 1) * m.Gutter * 1.5 : 0;
                string prefix = block.Kind == MarkdownBlockKind.ListItem
                    ? (block.IsChecked.HasValue ? (block.IsChecked.Value ? "[x] " : "[ ] ") : (block.IsOrdered ? $"{block.OrderedIndex ?? 1}. " : "- "))
                    : string.Empty;

                string displayText = prefix + block.RawText;
                bool hasLink = block.Inlines.Count == 1 && block.Inlines[0].Kind == MarkdownInlineKind.Link;
                Brush? fg = hasLink ? linkBrush : (block.Kind == MarkdownBlockKind.BlockQuote ? textMuted : textPrimary);
                double blockIndent = indent + (block.Kind == MarkdownBlockKind.BlockQuote && quotePen != null ? m.Gutter : 0);
                FormattedText blockFt = CreateText(displayText, fontSize, fg, weight: weight);
                blockFt.MaxTextWidth = Math.Max(20, contentW - blockIndent);
                double blockHeight = Math.Max(m.LineHeight, blockFt.Height);
                if (y + blockHeight >= -m.LineHeight && y <= height + m.LineHeight)
                {
                    if (block.Kind == MarkdownBlockKind.BlockQuote && quotePen != null)
                    {
                        dc.DrawLine(quotePen, new Point(xBase + 2, y), new Point(xBase + 2, y + blockHeight));
                    }
                    if (hasQuery && displayText.IndexOf(_controller.SearchQuery, StringComparison.OrdinalIgnoreCase) >= 0)
                    {
                        dc.DrawRectangle(markBack, null, new Rect(xBase + blockIndent, y, Math.Max(20, contentW - blockIndent), blockHeight));
                    }
                    dc.DrawText(blockFt, new Point(xBase + blockIndent, y));
                }
                y += blockHeight + (block.Kind == MarkdownBlockKind.Heading ? m.Gap : 4);
            }

            DrawFocusRing(dc, new Rect(0, 0, width, height));
        }
    }
}
