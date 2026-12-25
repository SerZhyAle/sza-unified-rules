#nullable enable
using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Lightweight themed telemetry chart surface host (line and bar series) with non-color
    /// markers and stroke styles honoring <c>Sza.UiKit</c> <c>KitPalette</c> and <c>KitMetrics</c>.
    /// </summary>
    public sealed class TelemetryChartHost : IRichSurfaceHost, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryChartSurfaceController _controller;
        private TelemetryChartElement? _canvas;
        private bool _disposed;

        public TelemetryChartHost(PqKitHost host, string surfaceId = "telemetry-chart", string title = "Telemetry chart")
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _resolver = new RichSurfacePaletteResolver(_host);
            _controller = new TelemetryChartSurfaceController(surfaceId, title);
            _controller.ApplyTheme(_resolver.BuildTokenMap());
            _controller.ApplyMetrics(_resolver.BuildMetricsSnapshot());
        }

        public string SurfaceId => _controller.SurfaceId;
        public RichSurfaceKind Kind => _controller.Kind;
        public RichSurfaceAccessibility Accessibility => _controller.Accessibility;
        public RichSurfaceThemeTokenMap ThemeTokens => _controller.ThemeTokens;
        public RichSurfaceMetricsSnapshot Metrics => _controller.Metrics;
        public bool SupportsSearch => _controller.SupportsSearch;
        public TelemetryChartSurfaceController Controller => _controller;

        public void SetSeries(IEnumerable<TelemetrySeries>? series)
        {
            _controller.SetSeries(series);
            _canvas?.InvalidateVisual();
        }

        public void ApplyTheme(RichSurfaceThemeTokenMap tokens) => _controller.ApplyTheme(tokens);
        public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics) => _controller.ApplyMetrics(metrics);
        public string GetAccessibleSummary() => _controller.GetAccessibleSummary();

        public FrameworkElement CreateElement(IPageSession? session = null)
        {
            _ = session;
            _canvas = new TelemetryChartElement(_host, _resolver, _controller);

            var commands = new[]
            {
                new KitCommand("chart.toggle-kind", "Bar chart", _ =>
                {
                    _controller.ToggleChartKind();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.chart",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.ChartKind == ChartKind.Line ? "Bar chart" : "Line chart"
                },
                new KitCommand("chart.prev-point", "Prev point", _ =>
                {
                    _controller.MovePreviousPoint();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.prev", Place = CommandPlace.Bar },
                new KitCommand("chart.next-point", "Next point", _ =>
                {
                    _controller.MoveNextPoint();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.next", Place = CommandPlace.Bar }
            };

            return RichSurfaceLayoutHelper.CreateSurfaceShell(
                _host,
                commands,
                null,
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

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _resolver.Dispose();
        }
    }

    internal sealed class TelemetryChartElement : RichSurfaceElementBase
    {
        private readonly TelemetryChartSurfaceController _controller;

        public TelemetryChartElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryChartSurfaceController controller)
            : base(host, resolver, controller)
        {
            _controller = controller;
            MouseDown += (_, _) => Focus();
            KeyDown += (_, e) =>
            {
                if (e.Key == Key.Right) { _controller.MoveNextPoint(); InvalidateVisual(); e.Handled = true; }
                else if (e.Key == Key.Left) { _controller.MovePreviousPoint(); InvalidateVisual(); e.Handled = true; }
                else if (e.Key == Key.Down) { _controller.MoveNextSeries(); InvalidateVisual(); e.Handled = true; }
                else if (e.Key == Key.Up) { _controller.MovePreviousSeries(); InvalidateVisual(); e.Handled = true; }
                else if (e.Key == Key.L || e.Key == Key.B) { _controller.ToggleChartKind(); InvalidateVisual(); e.Handled = true; }
            };
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 10 || height <= 10) return;

            RichSurfaceMetricsSnapshot m = _controller.Metrics;
            Brush? bg = Resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? mutedInk = Resolver.ResolveBrush(this, "TextMuted");
            Brush? primaryInk = Resolver.ResolveBrush(this, "TextPrimary");
            Pen? gridPen = Resolver.CreatePen(this, "Hairline", 0.75, ChartStrokeStyle.Dotted);
            Pen? axisPen = Resolver.CreatePen(this, "Border", 1.0);
            Pen? focusPen = Resolver.CreatePen(this, "AccentRing", 2.0);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double legendHeight = m.LineHeight + m.Gap;
            double chartHeight = Math.Max(40, height - legendHeight);
            ChartLayoutResult layout = _controller.ComputeLayout(width, chartHeight);

            if (_controller.Series.Count == 0)
            {
                dc.DrawText(CreateText("No telemetry series loaded.", m.TextSize, mutedInk), new Point(m.Gutter, m.Gutter));
                DrawFocusRing(dc, new Rect(0, 0, width, height));
                return;
            }

            foreach (ChartAxisTick tick in layout.YTicks)
            {
                if (gridPen != null)
                {
                    dc.DrawLine(gridPen, new Point(layout.PlotLeft, tick.Y), new Point(layout.PlotLeft + layout.PlotWidth, tick.Y));
                }
                FormattedText tf = CreateText(tick.Label, m.SmallTextSize, mutedInk);
                dc.DrawText(tf, new Point(Math.Max(2, layout.PlotLeft - tf.Width - 6), tick.Y - tf.Height / 2.0));
            }

            if (axisPen != null)
            {
                dc.DrawLine(axisPen, new Point(layout.PlotLeft, layout.PlotTop), new Point(layout.PlotLeft, layout.PlotTop + layout.PlotHeight));
                dc.DrawLine(axisPen, new Point(layout.PlotLeft, layout.ZeroY), new Point(layout.PlotLeft + layout.PlotWidth, layout.ZeroY));
            }

            if (_controller.ChartKind == ChartKind.Bar)
            {
                foreach (ChartPlottedBar bar in layout.Bars)
                {
                    Brush? bBrush = Resolver.ResolveBrush(this, bar.RoleKey);
                    bool focused = bar.SeriesIndex == _controller.FocusedSeriesIndex && bar.PointIndex == _controller.FocusedPointIndex;
                    dc.DrawRectangle(bBrush, focused ? focusPen : null, new Rect(bar.X, bar.Y, bar.Width, bar.Height));
                }
            }
            else
            {
                for (int si = 0; si < _controller.Series.Count; si++)
                {
                    TelemetrySeries series = _controller.Series[si];
                    Pen? linePen = Resolver.CreatePen(this, series.RoleKey, 2.0, series.StrokeStyle);
                    ChartPlottedPoint? prev = null;
                    foreach (ChartPlottedPoint pt in layout.Points)
                    {
                        if (pt.SeriesIndex != si) continue;
                        if (prev != null && linePen != null)
                        {
                            dc.DrawLine(linePen, new Point(prev.X, prev.Y), new Point(pt.X, pt.Y));
                        }
                        prev = pt;
                    }
                }

                foreach (ChartPlottedPoint pt in layout.Points)
                {
                    Brush? pBrush = Resolver.ResolveBrush(this, pt.RoleKey);
                    bool focused = pt.SeriesIndex == _controller.FocusedSeriesIndex && pt.PointIndex == _controller.FocusedPointIndex;
                    DrawMarker(dc, pt.X, pt.Y, pt.Marker, pBrush, focused ? focusPen : axisPen, focused ? 5.5 : 3.5);
                }
            }

            // Legend + active point announcement
            double lx = m.Gutter;
            double ly = chartHeight + 2;
            foreach (TelemetrySeries s in _controller.Series)
            {
                Brush? sBrush = Resolver.ResolveBrush(this, s.RoleKey);
                DrawMarker(dc, lx + 5, ly + m.LineHeight / 2.0, s.Marker, sBrush, axisPen, 4.0);
                FormattedText lf = CreateText($"{s.Name} ({s.Marker})", m.SmallTextSize, primaryInk);
                dc.DrawText(lf, new Point(lx + 14, ly + 1));
                lx += lf.Width + 28;
            }

            string readout = _controller.GetFocusedPointAnnouncement();
            FormattedText rf = CreateText(readout, m.SmallTextSize, mutedInk);
            if (lx + rf.Width < width - m.Gutter)
            {
                dc.DrawText(rf, new Point(width - rf.Width - m.Gutter, ly + 1));
            }

            DrawFocusRing(dc, new Rect(0, 0, width, height));
        }

        private static void DrawMarker(DrawingContext dc, double x, double y, ChartPointMarker marker, Brush? fill, Pen? pen, double r)
        {
            switch (marker)
            {
                case ChartPointMarker.Square:
                    dc.DrawRectangle(fill, pen, new Rect(x - r, y - r, r * 2, r * 2));
                    break;
                case ChartPointMarker.Diamond:
                {
                    var geo = new StreamGeometry();
                    using (var ctx = geo.Open())
                    {
                        ctx.BeginFigure(new Point(x, y - r), true, true);
                        ctx.LineTo(new Point(x + r, y), true, false);
                        ctx.LineTo(new Point(x, y + r), true, false);
                        ctx.LineTo(new Point(x - r, y), true, false);
                    }
                    geo.Freeze();
                    dc.DrawGeometry(fill, pen, geo);
                    break;
                }
                case ChartPointMarker.Triangle:
                {
                    var geo = new StreamGeometry();
                    using (var ctx = geo.Open())
                    {
                        ctx.BeginFigure(new Point(x, y - r), true, true);
                        ctx.LineTo(new Point(x + r, y + r), true, false);
                        ctx.LineTo(new Point(x - r, y + r), true, false);
                    }
                    geo.Freeze();
                    dc.DrawGeometry(fill, pen, geo);
                    break;
                }
                case ChartPointMarker.Cross:
                    if (pen != null)
                    {
                        dc.DrawLine(pen, new Point(x - r, y - r), new Point(x + r, y + r));
                        dc.DrawLine(pen, new Point(x - r, y + r), new Point(x + r, y - r));
                    }
                    break;
                default:
                    dc.DrawEllipse(fill, pen, new Point(x, y), r, r);
                    break;
            }
        }
    }
}
