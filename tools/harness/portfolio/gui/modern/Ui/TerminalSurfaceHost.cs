#nullable enable
using System;
using System.Collections.Generic;
using System.Text;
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
    /// Themed interactive terminal pane host implementing <see cref="ITerminalSurfaceHost"/> and
    /// honoring <c>Sza.UiKit</c> <c>KitPalette</c> and <c>KitMetrics</c>, ready for
    /// <c>CANONR-0931</c> ConPTY integration (<c>CANONR-0987</c>).
    /// </summary>
    public sealed class TerminalSurfaceHost : ITerminalSurfaceHost, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TerminalSurfaceController _controller;
        private TerminalCanvasElement? _canvas;
        private KitTextBox? _inputBox;
        private KitTextBox? _searchBox;
        private bool _disposed;

        public TerminalSurfaceHost(PqKitHost host, string surfaceId = "terminal-surface", string title = "Terminal console")
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _resolver = new RichSurfacePaletteResolver(_host);
            _controller = new TerminalSurfaceController(surfaceId, title);
            _controller.ApplyTheme(_resolver.BuildTokenMap());
            _controller.ApplyMetrics(_resolver.BuildMetricsSnapshot());
        }

        public string SurfaceId => _controller.SurfaceId;
        public RichSurfaceKind Kind => _controller.Kind;
        public RichSurfaceAccessibility Accessibility => _controller.Accessibility;
        public RichSurfaceThemeTokenMap ThemeTokens => _controller.ThemeTokens;
        public RichSurfaceMetricsSnapshot Metrics => _controller.Metrics;
        public bool SupportsSearch => _controller.SupportsSearch;
        public TerminalSurfaceController Controller => _controller;

        public string? AttachedSessionId => _controller.AttachedSessionId;
        public string SessionTitle => _controller.SessionTitle;
        public int Columns => _controller.Columns;
        public int Rows => _controller.Rows;
        public int MaxScrollbackLines
        {
            get => _controller.MaxScrollbackLines;
            set => _controller.MaxScrollbackLines = value;
        }
        public bool FollowTail
        {
            get => _controller.FollowTail;
            set => _controller.FollowTail = value;
        }
        public int ScrollOffsetLines => _controller.ScrollOffsetLines;
        public int LineCount => _controller.LineCount;
        public IReadOnlyList<TerminalSurfaceLine> VisibleLines => _controller.VisibleLines;

        public event EventHandler<TerminalInputEventArgs>? InputSubmitted
        {
            add => _controller.InputSubmitted += value;
            remove => _controller.InputSubmitted -= value;
        }
        public event EventHandler<TerminalControlSignalEventArgs>? ControlSignalRequested
        {
            add => _controller.ControlSignalRequested += value;
            remove => _controller.ControlSignalRequested -= value;
        }
        public event EventHandler<TerminalResizeEventArgs>? ViewportResized
        {
            add => _controller.ViewportResized += value;
            remove => _controller.ViewportResized -= value;
        }
        public event EventHandler<TerminalSessionEventArgs>? SessionAttached
        {
            add => _controller.SessionAttached += value;
            remove => _controller.SessionAttached -= value;
        }
        public event EventHandler<TerminalSessionEventArgs>? SessionDetached
        {
            add => _controller.SessionDetached += value;
            remove => _controller.SessionDetached -= value;
        }
        public event EventHandler? BufferChanged
        {
            add => _controller.BufferChanged += value;
            remove => _controller.BufferChanged -= value;
        }

        public void AttachSession(string sessionId, string title) => _controller.AttachSession(sessionId, title);
        public void DetachSession() => _controller.DetachSession();
        public void AppendOutput(string text, TerminalSurfaceTone tone = TerminalSurfaceTone.Neutral) => _controller.AppendOutput(text, tone);
        public void AppendLines(IEnumerable<string> lines, TerminalSurfaceTone tone = TerminalSurfaceTone.Neutral) => _controller.AppendLines(lines, tone);
        public void Clear() => _controller.Clear();
        public void SendInput(string text, bool appendNewline = true) => _controller.SendInput(text, appendNewline);
        public void SendControlSignal(string signalName) => _controller.SendControlSignal(signalName);
        public void Resize(int columns, int rows) => _controller.Resize(columns, rows);
        public void ScrollByLines(int deltaLines) => _controller.ScrollByLines(deltaLines);
        public void ScrollToEnd() => _controller.ScrollToEnd();
        public int Search(string query, bool caseSensitive = false) => _controller.Search(query, caseSensitive);
        public TerminalSearchMatch? NextSearchMatch() => _controller.NextSearchMatch();
        public TerminalSearchMatch? PreviousSearchMatch() => _controller.PreviousSearchMatch();
        public void ApplyTheme(RichSurfaceThemeTokenMap tokens) => _controller.ApplyTheme(tokens);
        public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics) => _controller.ApplyMetrics(metrics);
        public string GetAccessibleSummary() => _controller.GetAccessibleSummary();

        public FrameworkElement CreateElement(IPageSession? session = null)
        {
            _ = session;
            _searchBox = new KitTextBox
            {
                Placeholder = "Search terminal output.. (Ctrl+F)",
                Visibility = Visibility.Collapsed
            };
            AutomationProperties.SetName(_searchBox, "Search " + Accessibility.AccessibleName);
            AutomationProperties.SetAutomationId(_searchBox, Accessibility.AutomationId + ".search");

            _inputBox = new KitTextBox
            {
                Placeholder = "Type command or input and press Enter.."
            };
            AutomationProperties.SetName(_inputBox, Accessibility.AccessibleName + " input");
            AutomationProperties.SetAutomationId(_inputBox, Accessibility.AutomationId + ".input");

            _canvas = new TerminalCanvasElement(_host, _resolver, _controller, ToggleSearchBox);
            _controller.BufferChanged += OnBufferChanged;

            _searchBox.TextChanged += (_, _) =>
            {
                _controller.Search(_searchBox.Text);
                _canvas.InvalidateVisual();
            };
            _searchBox.KeyDown += (_, e) =>
            {
                if (e.Key == Key.Enter)
                {
                    if ((Keyboard.Modifiers & ModifierKeys.Shift) != 0) _controller.PreviousSearchMatch(); else _controller.NextSearchMatch();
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
            _inputBox.KeyDown += (_, e) =>
            {
                if (e.Key == Key.Enter)
                {
                    string cmd = _inputBox.Text ?? string.Empty;
                    _inputBox.Clear();
                    _controller.SendInput(cmd, appendNewline: true);
                    e.Handled = true;
                }
            };

            var commands = new[]
            {
                new KitCommand("term.follow", "Follow tail", _ =>
                {
                    _controller.FollowTail = !_controller.FollowTail;
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                })
                {
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.FollowTail ? "Tail: on" : "Tail: off"
                },
                new KitCommand("term.search", "Find", _ =>
                {
                    ToggleSearchBox();
                    return Task.CompletedTask;
                }) { Glyph = "nav.search", Place = CommandPlace.Bar, Shortcut = "Ctrl+F" },
                new KitCommand("term.copy", "Copy visible", _ =>
                {
                    var sb = new StringBuilder();
                    foreach (TerminalSurfaceLine line in _controller.VisibleLines)
                    {
                        if (line.ToneBadge.Length > 0) sb.Append(line.ToneBadge).Append(' ');
                        sb.AppendLine(line.Text);
                    }
                    Clipboard.SetText(sb.ToString());
                    return Task.CompletedTask;
                }) { Glyph = "action.copy", Place = CommandPlace.Bar },
                new KitCommand("term.sigint", "Ctrl+C", _ =>
                {
                    _controller.SendControlSignal("SIGINT");
                    return Task.CompletedTask;
                }) { Glyph = "action.stop", Place = CommandPlace.Bar },
                new KitCommand("term.clear", "Clear", _ =>
                {
                    _controller.Clear();
                    return Task.CompletedTask;
                }) { Glyph = "action.clear", Place = CommandPlace.Bar }
            };

            var shell = new System.Windows.Controls.DockPanel { LastChildFill = true };
            AutomationProperties.SetName(shell, Accessibility.AccessibleName);
            AutomationProperties.SetAutomationId(shell, Accessibility.AutomationId + ".shell");

            var bar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), session!));
            AutomationProperties.SetName(bar, Accessibility.AccessibleName + " commands");
            System.Windows.Controls.DockPanel.SetDock(bar, System.Windows.Controls.Dock.Top);
            shell.Children.Add(bar);

            var m = _host.Metrics();
            _searchBox.Margin = new Thickness(m.Gap, m.Gap / 2.0, m.Gap, m.Gap / 2.0);
            System.Windows.Controls.DockPanel.SetDock(_searchBox, System.Windows.Controls.Dock.Top);
            shell.Children.Add(_searchBox);

            _inputBox.Margin = new Thickness(m.Gap, m.Gap / 2.0, m.Gap, m.Gap);
            System.Windows.Controls.DockPanel.SetDock(_inputBox, System.Windows.Controls.Dock.Bottom);
            shell.Children.Add(_inputBox);

            shell.Children.Add(_canvas);
            return shell;
        }

        public CustomPage BuildPage()
        {
            return new CustomPage
            {
                Create = session => CreateElement(session)
            };
        }

        private void OnBufferChanged(object? sender, EventArgs e)
        {
            _canvas?.Dispatcher.BeginInvoke(new Action(() => _canvas?.InvalidateVisual()));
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
            _controller.BufferChanged -= OnBufferChanged;
            _resolver.Dispose();
        }
    }

    internal sealed class TerminalCanvasElement : RichSurfaceElementBase
    {
        private readonly TerminalSurfaceController _controller;
        private readonly Action _openSearch;

        public TerminalCanvasElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TerminalSurfaceController controller,
            Action openSearch)
            : base(host, resolver, controller)
        {
            _controller = controller;
            _openSearch = openSearch;

            SizeChanged += (_, _) => UpdateGridSize();
            MouseWheel += (_, e) =>
            {
                _controller.ScrollByLines(e.Delta > 0 ? -3 : 3);
                InvalidateVisual();
                e.Handled = true;
            };
            MouseDown += (_, _) => Focus();
            KeyDown += OnCanvasKeyDown;
        }

        private void UpdateGridSize()
        {
            RichSurfaceMetricsSnapshot m = _controller.Metrics;
            double charW = Math.Max(6.0, m.MonospaceTextSize * 0.6);
            double lineH = Math.Max(12.0, m.LineHeight);
            int cols = (int)Math.Floor(Math.Max(20, ActualWidth - m.Gutter * 2) / charW);
            int rows = (int)Math.Floor(Math.Max(5, ActualHeight - m.Gap * 2) / lineH);
            _controller.Resize(cols, rows);
        }

        private void OnCanvasKeyDown(object sender, KeyEventArgs e)
        {
            bool ctrl = (Keyboard.Modifiers & ModifierKeys.Control) != 0;
            bool shift = (Keyboard.Modifiers & ModifierKeys.Shift) != 0;

            if (ctrl && e.Key == Key.F) { _openSearch(); e.Handled = true; }
            else if (ctrl && e.Key == Key.C) { _controller.SendControlSignal("SIGINT"); e.Handled = true; }
            else if (e.Key == Key.F3) { if (shift) _controller.PreviousSearchMatch(); else _controller.NextSearchMatch(); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.PageUp) { _controller.ScrollByLines(-Math.Max(1, _controller.Rows - 2)); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.PageDown) { _controller.ScrollByLines(Math.Max(1, _controller.Rows - 2)); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.End) { _controller.ScrollToEnd(); InvalidateVisual(); e.Handled = true; }
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 2 || height <= 2) return;

            RichSurfaceMetricsSnapshot m = _controller.Metrics;
            Brush? bg = Resolver.ResolveBrush(this, "SurfaceSunken");
            Brush? mutedInk = Resolver.ResolveBrush(this, "TextMuted");
            Brush? markBack = Resolver.ResolveBrush(this, "MarkBack");

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            IReadOnlyList<TerminalSurfaceLine> lines = _controller.VisibleLines;
            if (lines.Count == 0)
            {
                string emptyMsg = _controller.AttachedSessionId == null
                    ? "Ready for terminal session (ConPTY host attaches in CANONR-0987)."
                    : $"Attached to {_controller.SessionTitle}. Waiting for output..";
                dc.DrawText(CreateText(emptyMsg, m.MonospaceTextSize, mutedInk, monospace: true), new Point(m.Gutter, m.Gutter));
                DrawFocusRing(dc, new Rect(0, 0, width, height));
                return;
            }

            double y = m.Gap;
            double lineH = Math.Max(12.0, m.LineHeight);
            bool hasQuery = !string.IsNullOrWhiteSpace(_controller.SearchQuery);

            foreach (TerminalSurfaceLine line in lines)
            {
                if (y > height) break;
                if (hasQuery && line.Text.IndexOf(_controller.SearchQuery, StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    dc.DrawRectangle(markBack, null, new Rect(m.Gutter - 2, y, Math.Max(10, width - m.Gutter * 2 + 4), lineH));
                }

                Brush? lineBrush = Resolver.ResolveBrush(this, line.PaletteRole);
                string text = line.ToneBadge.Length > 0 ? $"{line.ToneBadge} {line.Text}" : line.Text;
                dc.DrawText(CreateText(text, m.MonospaceTextSize, lineBrush, monospace: true), new Point(m.Gutter, y));
                y += lineH;
            }

            DrawFocusRing(dc, new Rect(0, 0, width, height));
        }
    }
}
