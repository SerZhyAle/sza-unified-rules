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
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Workbench;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Interactive zoomable WPF Cross-Project Dependency Graph canvas honoring <c>Sza.UiKit</c>
    /// semantic palette roles (Light/Dark/High Contrast) and metrics (zero raw hex, zero raw WPF
    /// controls, W2/W3/W8 compliant).
    /// </summary>
    public sealed class DependencyGraphCanvas : IRichSurfaceHost, IDisposable
    {
        public const string EmptyStateText = "No active blocker chains match the current filter.";

        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly DependencyGraphController _controller;
        private readonly Func<Task>? _refreshAsync;
        private readonly Action<string, bool>? _reportStatus;
        private DockPanel? _shell;
        private KitCommandBar? _commandBar;
        private KitTextBox? _searchBox;
        private DependencyGraphCanvasElement? _canvas;
        private bool _disposed;

        public DependencyGraphCanvas(
            PqKitHost host,
            DependencyGraphController controller,
            Func<Task>? refreshAsync = null,
            Action<string, bool>? reportStatus = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _controller = controller ?? throw new ArgumentNullException(nameof(controller));
            _refreshAsync = refreshAsync;
            _reportStatus = reportStatus;
            _resolver = new RichSurfacePaletteResolver(_host);

            _controller.ApplyTheme(_resolver.BuildTokenMap());
            _controller.ApplyMetrics(_resolver.BuildMetricsSnapshot());
            _controller.StateChanged += OnControllerStateChanged;
        }

        public string SurfaceId => _controller.SurfaceId;
        public RichSurfaceKind Kind => _controller.Kind;
        public RichSurfaceAccessibility Accessibility => _controller.Accessibility;
        public RichSurfaceThemeTokenMap ThemeTokens => _controller.ThemeTokens;
        public RichSurfaceMetricsSnapshot Metrics => _controller.Metrics;
        public bool SupportsSearch => _controller.SupportsSearch;
        public DependencyGraphController Controller => _controller;

        public void ApplyTheme(RichSurfaceThemeTokenMap tokens) => _controller.ApplyTheme(tokens);
        public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics) => _controller.ApplyMetrics(metrics);
        public string GetAccessibleSummary() => _controller.GetAccessibleSummary();

        public FrameworkElement CreateElement(IPageSession? session = null)
        {
            _ = session;
            _searchBox = new KitTextBox
            {
                Placeholder = "Filter tickets, repos, titles, or former ids.."
            };
            AutomationProperties.SetName(_searchBox, "Search dependency graph");
            AutomationProperties.SetAutomationId(_searchBox, "pq.dependency-graph.search");
            _searchBox.TextChanged += (_, _) =>
            {
                _controller.SetSearchQuery(_searchBox.Text);
                _canvas?.InvalidateVisual();
            };

            _canvas = new DependencyGraphCanvasElement(_host, _resolver, _controller, _reportStatus);
            _shell = new DockPanel { LastChildFill = true };
            AutomationProperties.SetName(_shell, Accessibility.AccessibleName);
            AutomationProperties.SetAutomationId(_shell, Accessibility.AutomationId + ".shell");

            RebuildCommandBar();

            var metrics = _host.Metrics();
            _searchBox.Margin = new Thickness(metrics.Gap, metrics.Gap / 2.0, metrics.Gap, metrics.Gap / 2.0);
            DockPanel.SetDock(_searchBox, Dock.Top);
            _shell.Children.Add(_searchBox);
            _shell.Children.Add(_canvas);
            return _shell;
        }

        public CustomPage BuildPage()
        {
            return new CustomPage
            {
                Create = session => CreateElement(session)
            };
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            if (_shell == null) return;
            if (_shell.Dispatcher.CheckAccess())
            {
                RebuildCommandBar();
                _canvas?.InvalidateVisual();
            }
            else
            {
                _shell.Dispatcher.BeginInvoke(new Action(() =>
                {
                    RebuildCommandBar();
                    _canvas?.InvalidateVisual();
                }));
            }
        }

        private void RebuildCommandBar()
        {
            if (_shell == null) return;
            if (_commandBar != null)
            {
                _shell.Children.Remove(_commandBar);
            }

            KitCommand[] commands = BuildCommands();
            _commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            AutomationProperties.SetName(_commandBar, "Dependency graph commands");
            AutomationProperties.SetAutomationId(_commandBar, "pq.dependency-graph.commands");
            DockPanel.SetDock(_commandBar, Dock.Top);
            _shell.Children.Insert(0, _commandBar);
        }

        private KitCommand[] BuildCommands()
        {
            DependencyGraphNode? selected = _controller.SelectedNode;
            bool hasSelection = selected != null;
            string projectCaption = string.IsNullOrEmpty(_controller.Filter.ProjectKey)
                ? "Project: All"
                : "Project: " + _controller.Filter.ProjectKey;

            var list = new List<KitCommand>
            {
                new KitCommand("graph.fit", "Fit", _ =>
                {
                    _controller.Viewport.FitToGraph(_controller.Layout);
                    _canvas?.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.fit", Place = CommandPlace.Bar, Shortcut = "F" },
                new KitCommand("graph.actual", "100%", _ =>
                {
                    _controller.Viewport.SetActualSize();
                    _canvas?.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar, Shortcut = "1" },
                new KitCommand("graph.zoom-in", "Zoom in", _ =>
                {
                    _controller.Viewport.ZoomIn();
                    _canvas?.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.zoom-in", Place = CommandPlace.Bar, Shortcut = "+" },
                new KitCommand("graph.zoom-out", "Zoom out", _ =>
                {
                    _controller.Viewport.ZoomOut();
                    _canvas?.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.zoom-out", Place = CommandPlace.Bar, Shortcut = "-" },
                new KitCommand("graph.reset", "Reset Zoom", _ =>
                {
                    _controller.Viewport.ResetZoom(_controller.Layout);
                    _canvas?.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.refresh", Place = CommandPlace.Bar, Shortcut = "R" },
                new KitCommand("graph.project", projectCaption, _ => Task.CompletedTask)
                {
                    Place = CommandPlace.Bar,
                    Submenu = BuildProjectFilterMenu
                }
            };

            if (_refreshAsync != null)
            {
                list.Add(new KitCommand("graph.refresh", "Refresh", async _ =>
                {
                    await _refreshAsync().ConfigureAwait(true);
                    _canvas?.InvalidateVisual();
                }) { Glyph = "action.refresh", Place = CommandPlace.Bar });
            }

            list.Add(new KitCommand("graph.open-workbench", "Open in Workbench", _ =>
            {
                bool ok = _controller.OpenSelectedInWorkbench();
                if (!ok && hasSelection)
                {
                    _reportStatus?.Invoke("Ticket Workbench opener is not wired yet.", false);
                }
                return Task.CompletedTask;
            })
            {
                Glyph = "action.open",
                Place = CommandPlace.Bar,
                CanRun = _ => hasSelection,
                DisabledReason = _ => "Select a ticket node first."
            });

            if (_controller.HasQueueActions)
            {
                string pinLabel = selected != null && selected.IsPinned ? "Unpin" : "Pin";
                string holdLabel = selected != null && selected.IsHeld ? "Release" : "Hold";
                list.Add(new KitCommand("graph.pin", pinLabel, async _ =>
                {
                    PortfolioCliResult r = await _controller.PinSelectedAsync().ConfigureAwait(true);
                    _reportStatus?.Invoke(r.Message, r.Success);
                })
                {
                    Glyph = "action.pin",
                    Place = CommandPlace.Bar,
                    CanRun = _ => hasSelection,
                    DisabledReason = _ => "Select a ticket node first."
                });
                list.Add(new KitCommand("graph.hold", holdLabel, async _ =>
                {
                    PortfolioCliResult r = await _controller.HoldOrReleaseSelectedAsync().ConfigureAwait(true);
                    _reportStatus?.Invoke(r.Message, r.Success);
                })
                {
                    Glyph = selected != null && selected.IsHeld ? "action.release" : "action.hold",
                    Place = CommandPlace.Bar,
                    CanRun = _ => hasSelection,
                    DisabledReason = _ => "Select a ticket node first."
                });
                list.Add(new KitCommand("graph.run-now", "Run Now", async _ =>
                {
                    PortfolioCliResult r = await _controller.RunSelectedNowAsync().ConfigureAwait(true);
                    _reportStatus?.Invoke(r.Message, r.Success);
                })
                {
                    Glyph = "action.play",
                    Place = CommandPlace.More,
                    CanRun = _ => hasSelection,
                    DisabledReason = _ => "Select a ticket node first."
                });
            }

            if (_controller.HasSessionLauncher)
            {
                list.Add(new KitCommand("graph.launch", "Launch", async _ =>
                {
                    SelectiveSessionLaunchResult r = await _controller.LaunchSelectedSessionAsync().ConfigureAwait(true);
                    _reportStatus?.Invoke(r.Message, r.Launched);
                })
                {
                    Glyph = "pq.terminal",
                    Place = CommandPlace.More,
                    CanRun = _ => hasSelection,
                    DisabledReason = _ => "Select a ticket node first."
                });
            }

            return list.ToArray();
        }

        private KitCommand[] BuildProjectFilterMenu()
        {
            var items = new List<KitCommand>
            {
                new KitCommand("graph.project.all", "All projects", _ =>
                {
                    _controller.SetProjectFilter(string.Empty);
                    return Task.CompletedTask;
                })
            };

            foreach (string key in _controller.Snapshot.AvailableProjects)
            {
                string captured = key;
                items.Add(new KitCommand("graph.project." + captured, captured, _ =>
                {
                    _controller.SetProjectFilter(captured);
                    return Task.CompletedTask;
                }));
            }
            return items.ToArray();
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _controller.StateChanged -= OnControllerStateChanged;
            _resolver.Dispose();
        }

        private sealed class DependencyGraphCanvasElement : RichSurfaceElementBase
        {
            private readonly DependencyGraphController _controller;
            private readonly Action<string, bool>? _reportStatus;
            private readonly List<(Rect Rect, string NodeKey)> _rootPills = new List<(Rect, string)>();
            private Point? _lastDragScreen;
            private bool _fittedOnce;
            private double _stripHeight;
            private double _detailsHeight;

            public DependencyGraphCanvasElement(
                PqKitHost host,
                RichSurfacePaletteResolver resolver,
                DependencyGraphController controller,
                Action<string, bool>? reportStatus)
                : base(host, resolver, controller)
            {
                _controller = controller;
                _reportStatus = reportStatus;

                SizeChanged += (_, _) =>
                {
                    double graphH = Math.Max(40.0, ActualHeight - _stripHeight - _detailsHeight);
                    _controller.Viewport.SetViewportSize(ActualWidth, graphH);
                    if (!_fittedOnce && _controller.Layout.Nodes.Count > 0 && ActualWidth > 40.0 && graphH > 40.0)
                    {
                        _controller.Viewport.FitToGraph(_controller.Layout);
                        _fittedOnce = true;
                    }
                    InvalidateVisual();
                };

                MouseWheel += (_, e) =>
                {
                    Point p = e.GetPosition(this);
                    if (p.Y <= _stripHeight) return;
                    double factor = e.Delta > 0 ? 1.15 : (1.0 / 1.15);
                    _controller.Viewport.ZoomAt(factor, p.X, p.Y - _stripHeight);
                    InvalidateVisual();
                    e.Handled = true;
                };

                MouseLeftButtonDown += (_, e) =>
                {
                    Focus();
                    Point p = e.GetPosition(this);

                    // Top-roots pill click focuses that chain root.
                    if (p.Y <= _stripHeight)
                    {
                        foreach ((Rect rect, string key) in _rootPills)
                        {
                            if (rect.Contains(p))
                            {
                                _controller.FocusNode(key);
                                InvalidateVisual();
                                e.Handled = true;
                                return;
                            }
                        }
                        return;
                    }

                    if (p.Y >= ActualHeight - _detailsHeight)
                    {
                        return;
                    }

                    DependencyGraphNode? hit = _controller.SelectNodeAtScreenPoint(p.X, p.Y - _stripHeight);
                    if (e.ClickCount >= 2 && hit != null)
                    {
                        bool opened = _controller.OpenNodeInWorkbench(hit.Key);
                        if (!opened)
                        {
                            _reportStatus?.Invoke("Ticket Workbench opener is not wired yet.", false);
                        }
                        e.Handled = true;
                        return;
                    }

                    if (hit == null)
                    {
                        _lastDragScreen = p;
                        CaptureMouse();
                    }
                    InvalidateVisual();
                };

                MouseMove += (_, e) =>
                {
                    Point p = e.GetPosition(this);
                    if (_lastDragScreen.HasValue && e.LeftButton == MouseButtonState.Pressed)
                    {
                        _controller.Viewport.PanBy(p.X - _lastDragScreen.Value.X, p.Y - _lastDragScreen.Value.Y);
                        _lastDragScreen = p;
                        InvalidateVisual();
                        return;
                    }

                    if (p.Y > _stripHeight && p.Y < ActualHeight - _detailsHeight)
                    {
                        GraphPoint w = _controller.Viewport.ScreenToWorld(p.X, p.Y - _stripHeight);
                        DependencyGraphNodeLayout? hover = _controller.Layout.HitTestNode(w.X, w.Y);
                        _controller.SetHoveredNode(hover?.Node.Key);
                    }
                };

                MouseLeftButtonUp += (_, _) =>
                {
                    if (_lastDragScreen.HasValue)
                    {
                        _lastDragScreen = null;
                        ReleaseMouseCapture();
                    }
                };

                KeyDown += (_, e) =>
                {
                    switch (e.Key)
                    {
                        case Key.F:
                            _controller.Viewport.FitToGraph(_controller.Layout);
                            break;
                        case Key.D1:
                        case Key.NumPad1:
                            _controller.Viewport.SetActualSize();
                            break;
                        case Key.R:
                            _controller.Viewport.ResetZoom(_controller.Layout);
                            break;
                        case Key.OemPlus:
                        case Key.Add:
                            _controller.Viewport.ZoomIn();
                            break;
                        case Key.OemMinus:
                        case Key.Subtract:
                            _controller.Viewport.ZoomOut();
                            break;
                        case Key.Tab:
                            _controller.SelectNextNode((Keyboard.Modifiers & ModifierKeys.Shift) != 0);
                            break;
                        case Key.Enter:
                            _controller.OpenSelectedInWorkbench();
                            break;
                        case Key.Left:
                            _controller.Viewport.PanBy(40.0, 0.0);
                            break;
                        case Key.Right:
                            _controller.Viewport.PanBy(-40.0, 0.0);
                            break;
                        case Key.Up:
                            _controller.Viewport.PanBy(0.0, 40.0);
                            break;
                        case Key.Down:
                            _controller.Viewport.PanBy(0.0, -40.0);
                            break;
                        default:
                            return;
                    }
                    InvalidateVisual();
                    e.Handled = true;
                };
            }

            protected override void OnRender(DrawingContext dc)
            {
                double width = ActualWidth;
                double height = ActualHeight;
                if (width <= 8 || height <= 8) return;

                RichSurfaceMetricsSnapshot m = _controller.Metrics;
                _stripHeight = Math.Max(28.0, m.LineHeight + 12.0);
                _detailsHeight = Math.Max(32.0, m.LineHeight + 16.0);
                double graphHeight = Math.Max(20.0, height - _stripHeight - _detailsHeight);
                _controller.Viewport.SetViewportSize(width, graphHeight);

                Brush? bgSunken = Resolver.ResolveBrush(this, "SurfaceSunken");
                Brush? bandBg = Resolver.ResolveBrush(this, "Band");
                Brush? textPrimary = Resolver.ResolveBrush(this, "TextPrimary");
                Brush? textMuted = Resolver.ResolveBrush(this, "TextMuted");
                Brush? dangerInk = Resolver.ResolveBrush(this, "DangerInk");
                Brush? dangerTint = Resolver.ResolveBrush(this, "DangerTint");
                Brush? infoTint = Resolver.ResolveBrush(this, "InfoTint");
                Brush? accentInk = Resolver.ResolveBrush(this, "Accent");
                Brush? warningTint = Resolver.ResolveBrush(this, "WarningTint");
                Brush? warningInk = Resolver.ResolveBrush(this, "WarningInk");
                Pen? hairline = Resolver.CreatePen(this, "Hairline", m.BorderThickness);
                Pen? dangerPen = Resolver.CreatePen(this, "DangerFrame", Math.Max(1.0, m.BorderThickness));

                dc.DrawRectangle(bgSunken, null, new Rect(0, 0, width, height));

                // Top roots summary strip.
                DrawTopRootsStrip(dc, width, m, bandBg, hairline, textPrimary, textMuted, infoTint, accentInk, warningTint, warningInk, dangerTint, dangerInk, dangerPen);

                // Main zoomable graph viewport.
                DependencyGraphSnapshot snap = _controller.Snapshot;
                if (snap.IsEmpty)
                {
                    FormattedText emptyFt = CreateText(EmptyStateText, m.TextSize, textMuted);
                    emptyFt.MaxTextWidth = Math.Max(80.0, width - m.Gutter * 2.0);
                    dc.DrawText(emptyFt, new Point(m.Gutter, _stripHeight + m.Gutter));

                    if (snap.ExcludedCompletedCount > 0)
                    {
                        string hint = $"{snap.ExcludedCompletedCount} archived/completed ticket(s) excluded by default. Use Search to inspect specific tickets.";
                        dc.DrawText(CreateText(hint, m.SmallTextSize, textMuted), new Point(m.Gutter, _stripHeight + m.Gutter + m.LineHeight + 6.0));
                    }
                }
                else
                {
                    dc.PushClip(new RectangleGeometry(new Rect(0, _stripHeight, width, graphHeight)));
                    dc.PushTransform(new TranslateTransform(0, _stripHeight));
                    dc.PushTransform(new TranslateTransform(_controller.Viewport.PanX, _controller.Viewport.PanY));
                    dc.PushTransform(new ScaleTransform(_controller.Viewport.Zoom, _controller.Viewport.Zoom));

                    DrawEdges(dc);
                    DrawNodes(dc, m);

                    dc.Pop();
                    dc.Pop();
                    dc.Pop();
                    dc.Pop();
                }

                // Bottom quick-details strip.
                DrawDetailsStrip(dc, width, height, m, bandBg, hairline, textPrimary, textMuted, dangerInk, warningInk);
                DrawFocusRing(dc, new Rect(0, 0, width, height));
            }

            private void DrawTopRootsStrip(
                DrawingContext dc,
                double width,
                RichSurfaceMetricsSnapshot m,
                Brush? bandBg,
                Pen? hairline,
                Brush? textPrimary,
                Brush? textMuted,
                Brush? infoTint,
                Brush? accentInk,
                Brush? warningTint,
                Brush? warningInk,
                Brush? dangerTint,
                Brush? dangerInk,
                Pen? dangerPen)
            {
                _rootPills.Clear();
                dc.DrawRectangle(bandBg, hairline, new Rect(0, 0, width, _stripHeight));

                double x = m.Gutter;
                double y = 4.0;
                double pillH = Math.Max(18.0, _stripHeight - 8.0);

                DependencyGraphSnapshot snap = _controller.Snapshot;
                if (snap.HasCycles)
                {
                    string cycleText = $"[CYCLE x{snap.Cycles.Count}]";
                    FormattedText cft = CreateText(cycleText, m.SmallTextSize, dangerInk, weight: FontWeights.SemiBold);
                    double pw = cft.Width + 12.0;
                    dc.DrawRoundedRectangle(dangerTint, dangerPen, new Rect(x, y, pw, pillH), 3.0, 3.0);
                    dc.DrawText(cft, new Point(x + 6.0, y + (pillH - cft.Height) / 2.0));
                    x += pw + 6.0;
                }

                FormattedText labelFt = CreateText("Top roots:", m.SmallTextSize, textMuted);
                dc.DrawText(labelFt, new Point(x, y + (pillH - labelFt.Height) / 2.0));
                x += labelFt.Width + 8.0;

                if (snap.TopRoots.Count == 0)
                {
                    FormattedText noneFt = CreateText("none", m.SmallTextSize, textMuted);
                    dc.DrawText(noneFt, new Point(x, y + (pillH - noneFt.Height) / 2.0));
                    return;
                }

                int maxPills = Math.Min(6, snap.TopRoots.Count);
                for (int i = 0; i < maxPills; i++)
                {
                    DependencyGraphRootSummary root = snap.TopRoots[i];
                    string badge = root.IsHeldBlocker ? " " + root.HeldBadge : string.Empty;
                    string text = $"{root.Key} (+{root.UnblocksCount}){badge}";
                    Brush? fg = root.IsHeldBlockingOtherProjects ? dangerInk : (root.IsHeldBlocker ? warningInk : accentInk);
                    Brush? bg = root.IsHeldBlockingOtherProjects ? dangerTint : (root.IsHeldBlocker ? warningTint : infoTint);
                    FormattedText ft = CreateText(text, m.SmallTextSize, fg, weight: FontWeights.SemiBold);
                    double pw = ft.Width + 12.0;
                    if (x + pw > width - m.Gutter) break;

                    var rect = new Rect(x, y, pw, pillH);
                    dc.DrawRoundedRectangle(bg, hairline, rect, 3.0, 3.0);
                    dc.DrawText(ft, new Point(x + 6.0, y + (pillH - ft.Height) / 2.0));
                    _rootPills.Add((rect, root.Key));
                    x += pw + 6.0;
                }
            }

            private void DrawEdges(DrawingContext dc)
            {
                Pen? normalPen = Resolver.CreatePen(this, "Border", 1.5);
                Pen? crossPen = Resolver.CreatePen(this, "Accent", 1.75);
                Pen? cyclePen = Resolver.CreatePen(this, "DangerInk", 2.25, ChartStrokeStyle.Dashed);
                Brush? normalArrow = Resolver.ResolveBrush(this, "Border");
                Brush? crossArrow = Resolver.ResolveBrush(this, "Accent");
                Brush? cycleArrow = Resolver.ResolveBrush(this, "DangerInk");

                foreach (DependencyGraphEdgeLayout el in _controller.Layout.Edges)
                {
                    if (el.Points.Count < 2) continue;
                    bool isCycle = el.Edge.IsCyclic || el.IsBackEdge;
                    Pen? pen = isCycle ? cyclePen : (el.Edge.IsCrossProject ? crossPen : normalPen);
                    Brush? arrowBrush = isCycle ? cycleArrow : (el.Edge.IsCrossProject ? crossArrow : normalArrow);

                    var geo = new StreamGeometry();
                    using (StreamGeometryContext ctx = geo.Open())
                    {
                        ctx.BeginFigure(new Point(el.Points[0].X, el.Points[0].Y), false, false);
                        for (int i = 1; i < el.Points.Count; i++)
                        {
                            ctx.LineTo(new Point(el.Points[i].X, el.Points[i].Y), true, false);
                        }
                    }
                    geo.Freeze();
                    dc.DrawGeometry(null, pen, geo);

                    GraphPoint prev = el.Points[el.Points.Count - 2];
                    GraphPoint end = el.Points[el.Points.Count - 1];
                    DrawArrowHead(dc, prev, end, arrowBrush);
                }
            }

            private static void DrawArrowHead(DrawingContext dc, GraphPoint from, GraphPoint to, Brush? brush)
            {
                if (brush == null) return;
                double dx = to.X - from.X;
                double dy = to.Y - from.Y;
                double len = Math.Sqrt(dx * dx + dy * dy);
                if (len < 0.001) return;
                double ux = dx / len;
                double uy = dy / len;
                const double size = 7.0;
                double px = -uy * (size * 0.55);
                double py = ux * (size * 0.55);

                var geo = new StreamGeometry();
                using (StreamGeometryContext ctx = geo.Open())
                {
                    ctx.BeginFigure(new Point(to.X, to.Y), true, true);
                    ctx.LineTo(new Point(to.X - ux * size + px, to.Y - uy * size + py), true, false);
                    ctx.LineTo(new Point(to.X - ux * size - px, to.Y - uy * size - py), true, false);
                }
                geo.Freeze();
                dc.DrawGeometry(brush, null, geo);
            }

            private void DrawNodes(DrawingContext dc, RichSurfaceMetricsSnapshot m)
            {
                Brush? textPrimary = Resolver.ResolveBrush(this, "TextPrimary");
                Brush? textMuted = Resolver.ResolveBrush(this, "TextMuted");
                Pen? focusPen = Resolver.CreatePen(this, "AccentRing", 2.5);

                foreach (DependencyGraphNodeLayout nl in _controller.Layout.Nodes)
                {
                    DependencyGraphNode node = nl.Node;
                    (string fillRole, string borderRole, string inkRole) = node.GetSurfaceToneRoles();
                    bool selected = string.Equals(node.Key, _controller.SelectedNodeKey, StringComparison.Ordinal);
                    bool hovered = string.Equals(node.Key, _controller.HoveredNodeKey, StringComparison.Ordinal);

                    Brush? fill = Resolver.ResolveBrush(this, selected ? "SurfaceSelected" : fillRole);
                    Brush? accent = Resolver.ResolveBrush(this, inkRole);
                    Pen? border = selected
                        ? focusPen
                        : Resolver.CreatePen(this, borderRole, hovered ? 2.0 : (node.IsInCycle || node.IsHeldBlocker ? 1.75 : 1.0));

                    var rect = new Rect(nl.Bounds.X, nl.Bounds.Y, nl.Bounds.Width, nl.Bounds.Height);
                    dc.DrawRoundedRectangle(fill, border, rect, m.CornerRadius, m.CornerRadius);

                    double padX = 8.0;
                    double innerW = Math.Max(40.0, rect.Width - padX * 2.0);
                    double cy = rect.Y + 6.0;

                    FormattedText keyFt = CreateText(node.Key, m.SmallTextSize, accent ?? textPrimary, weight: FontWeights.SemiBold);
                    keyFt.MaxTextWidth = innerW;
                    keyFt.MaxLineCount = 1;
                    keyFt.Trimming = TextTrimming.CharacterEllipsis;
                    dc.DrawText(keyFt, new Point(rect.X + padX, cy));
                    cy += keyFt.Height + 2.0;

                    string titleText = string.IsNullOrWhiteSpace(node.Title) ? node.Status : node.Title;
                    FormattedText titleFt = CreateText(titleText, m.SmallTextSize, textPrimary);
                    titleFt.MaxTextWidth = innerW;
                    titleFt.MaxLineCount = 1;
                    titleFt.Trimming = TextTrimming.CharacterEllipsis;
                    dc.DrawText(titleFt, new Point(rect.X + padX, cy));
                    cy += titleFt.Height + 3.0;

                    string badges = node.DisplayBadgeSummary;
                    string metaLine = badges.Length > 0 ? $"{node.Status}  {badges}" : node.Status;
                    FormattedText metaFt = CreateText(metaLine, Math.Max(9.0, m.SmallTextSize - 1.0), node.IsInCycle || node.IsHeldBlocker ? accent : textMuted);
                    metaFt.MaxTextWidth = innerW;
                    metaFt.MaxLineCount = 2;
                    metaFt.Trimming = TextTrimming.CharacterEllipsis;
                    dc.DrawText(metaFt, new Point(rect.X + padX, cy));
                }
            }

            private void DrawDetailsStrip(
                DrawingContext dc,
                double width,
                double height,
                RichSurfaceMetricsSnapshot m,
                Brush? bandBg,
                Pen? hairline,
                Brush? textPrimary,
                Brush? textMuted,
                Brush? dangerInk,
                Brush? warningInk)
            {
                double top = height - _detailsHeight;
                dc.DrawRectangle(bandBg, hairline, new Rect(0, top, width, _detailsHeight));

                DependencyGraphNode? sel = _controller.SelectedNode;
                string zoomText = Math.Round(_controller.Viewport.Zoom * 100.0).ToString(CultureInfo.InvariantCulture) + "%";
                string text;
                Brush? ink = textMuted;

                if (sel == null)
                {
                    DependencyGraphSnapshot s = _controller.Snapshot;
                    text = $"Nodes: {s.Nodes.Count} | Links: {s.Edges.Count} | Excluded completed: {s.ExcludedCompletedCount} | Zoom: {zoomText} | Click a node for details, double-click to open in Workbench.";
                }
                else
                {
                    var parts = new List<string> { sel.Key, sel.Status };
                    if (!string.IsNullOrWhiteSpace(sel.Title)) parts.Add(sel.Title);
                    if (sel.UnblocksCount > 0) parts.Add($"unblocks {sel.UnblocksCount} ({sel.CrossProjectUnblocksCount} cross-project)");
                    if (sel.IsHeld) parts.Add($"{sel.HeldBadge} {sel.HoldReason}");
                    if (sel.IsInCycle) parts.Add("[CYCLE]");
                    parts.Add("Zoom: " + zoomText);
                    text = string.Join(" | ", parts);
                    ink = sel.IsInCycle || sel.IsHeldBlockingOtherProjects ? dangerInk : (sel.IsHeldBlocker ? warningInk : textPrimary);
                }

                FormattedText ft = CreateText(text, m.SmallTextSize, ink);
                ft.MaxTextWidth = Math.Max(40.0, width - m.Gutter * 2.0);
                ft.MaxLineCount = 1;
                ft.Trimming = TextTrimming.CharacterEllipsis;
                dc.DrawText(ft, new Point(m.Gutter, top + (_detailsHeight - ft.Height) / 2.0));
            }
        }
    }
}
