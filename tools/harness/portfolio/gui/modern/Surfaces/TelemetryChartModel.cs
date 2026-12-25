#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace PQShell.Modern.Surfaces
{
    public enum ChartKind
    {
        Line = 0,
        Bar = 1
    }

    public enum ChartPointMarker
    {
        Circle = 0,
        Square = 1,
        Diamond = 2,
        Triangle = 3,
        Cross = 4
    }

    public enum ChartStrokeStyle
    {
        Solid = 0,
        Dashed = 1,
        Dotted = 2,
        DashDot = 3
    }

    public sealed class TelemetryDataPoint
    {
        public string Label { get; }
        public double Value { get; }

        public TelemetryDataPoint(string label, double value)
        {
            Label = label ?? string.Empty;
            Value = value;
        }
    }

    public sealed class TelemetrySeries
    {
        private static readonly string[] DefaultRoleSequence = { "Accent", "Success", "Warning", "Danger", "Info", "Link" };
        private static readonly ChartPointMarker[] DefaultMarkers =
        {
            ChartPointMarker.Circle,
            ChartPointMarker.Square,
            ChartPointMarker.Diamond,
            ChartPointMarker.Triangle,
            ChartPointMarker.Cross
        };
        private static readonly ChartStrokeStyle[] DefaultStrokes =
        {
            ChartStrokeStyle.Solid,
            ChartStrokeStyle.Dashed,
            ChartStrokeStyle.Dotted,
            ChartStrokeStyle.DashDot
        };

        public string Name { get; }
        public string RoleKey { get; }
        public ChartPointMarker Marker { get; }
        public ChartStrokeStyle StrokeStyle { get; }
        public IReadOnlyList<TelemetryDataPoint> Points { get; }

        public TelemetrySeries(
            string name,
            IReadOnlyList<TelemetryDataPoint> points,
            int seriesIndex = 0,
            string? roleKey = null,
            ChartPointMarker? marker = null,
            ChartStrokeStyle? strokeStyle = null)
        {
            Name = string.IsNullOrWhiteSpace(name) ? $"Series {seriesIndex + 1}" : name;
            Points = points ?? Array.Empty<TelemetryDataPoint>();
            RoleKey = string.IsNullOrWhiteSpace(roleKey)
                ? DefaultRoleSequence[Math.Abs(seriesIndex) % DefaultRoleSequence.Length]
                : roleKey;
            Marker = marker ?? DefaultMarkers[Math.Abs(seriesIndex) % DefaultMarkers.Length];
            StrokeStyle = strokeStyle ?? DefaultStrokes[Math.Abs(seriesIndex) % DefaultStrokes.Length];
        }
    }

    public sealed class ChartAxisTick
    {
        public double Value { get; }
        public string Label { get; }
        public double Y { get; }

        public ChartAxisTick(double value, string label, double y)
        {
            Value = value;
            Label = label;
            Y = y;
        }
    }

    public sealed class ChartPlottedPoint
    {
        public int SeriesIndex { get; }
        public int PointIndex { get; }
        public string Label { get; }
        public double Value { get; }
        public double X { get; }
        public double Y { get; }
        public string RoleKey { get; }
        public ChartPointMarker Marker { get; }

        public ChartPlottedPoint(int seriesIndex, int pointIndex, string label, double value, double x, double y, string roleKey, ChartPointMarker marker)
        {
            SeriesIndex = seriesIndex;
            PointIndex = pointIndex;
            Label = label;
            Value = value;
            X = x;
            Y = y;
            RoleKey = roleKey;
            Marker = marker;
        }
    }

    public sealed class ChartPlottedBar
    {
        public int SeriesIndex { get; }
        public int PointIndex { get; }
        public string Label { get; }
        public double Value { get; }
        public double X { get; }
        public double Y { get; }
        public double Width { get; }
        public double Height { get; }
        public string RoleKey { get; }

        public ChartPlottedBar(int seriesIndex, int pointIndex, string label, double value, double x, double y, double width, double height, string roleKey)
        {
            SeriesIndex = seriesIndex;
            PointIndex = pointIndex;
            Label = label;
            Value = value;
            X = x;
            Y = y;
            Width = width;
            Height = height;
            RoleKey = roleKey;
        }
    }

    public sealed class ChartLayoutResult
    {
        public double PlotLeft { get; init; }
        public double PlotTop { get; init; }
        public double PlotWidth { get; init; }
        public double PlotHeight { get; init; }
        public double MinValue { get; init; }
        public double MaxValue { get; init; }
        public double ZeroY { get; init; }
        public IReadOnlyList<ChartAxisTick> YTicks { get; init; } = Array.Empty<ChartAxisTick>();
        public IReadOnlyList<ChartPlottedPoint> Points { get; init; } = Array.Empty<ChartPlottedPoint>();
        public IReadOnlyList<ChartPlottedBar> Bars { get; init; } = Array.Empty<ChartPlottedBar>();
    }

    public static class TelemetryChartLayoutEngine
    {
        public static ChartLayoutResult ComputeLayout(
            IReadOnlyList<TelemetrySeries> series,
            ChartKind kind,
            double width,
            double height,
            RichSurfaceMetricsSnapshot metrics)
        {
            double leftPad = Math.Max(48.0, metrics.Gutter * 5.5);
            double rightPad = Math.Max(16.0, metrics.Gutter * 1.5);
            double topPad = Math.Max(16.0, metrics.Gutter * 1.5);
            double bottomPad = Math.Max(28.0, metrics.LineHeight + metrics.Gap * 2);

            double plotWidth = Math.Max(10.0, width - leftPad - rightPad);
            double plotHeight = Math.Max(10.0, height - topPad - bottomPad);

            var allValues = new List<double>();
            int maxPoints = 0;
            foreach (TelemetrySeries s in series)
            {
                maxPoints = Math.Max(maxPoints, s.Points.Count);
                foreach (TelemetryDataPoint pt in s.Points)
                {
                    if (!double.IsNaN(pt.Value) && !double.IsInfinity(pt.Value))
                    {
                        allValues.Add(pt.Value);
                    }
                }
            }

            if (allValues.Count == 0 || maxPoints == 0)
            {
                return new ChartLayoutResult
                {
                    PlotLeft = leftPad,
                    PlotTop = topPad,
                    PlotWidth = plotWidth,
                    PlotHeight = plotHeight,
                    MinValue = 0,
                    MaxValue = 1,
                    ZeroY = topPad + plotHeight
                };
            }

            double minVal = allValues.Min();
            double maxVal = allValues.Max();
            if (kind == ChartKind.Bar)
            {
                minVal = Math.Min(0.0, minVal);
                maxVal = Math.Max(0.0, maxVal);
            }
            if (Math.Abs(maxVal - minVal) < 1e-9)
            {
                double pad = Math.Abs(maxVal) > 1e-6 ? Math.Abs(maxVal) * 0.25 : 1.0;
                minVal = kind == ChartKind.Bar && minVal >= 0 ? 0.0 : minVal - pad;
                maxVal += pad;
            }

            double range = maxVal - minVal;
            double MapY(double v) => topPad + plotHeight - ((v - minVal) / range) * plotHeight;
            double zeroY = Math.Clamp(MapY(0.0), topPad, topPad + plotHeight);

            var ticks = new List<ChartAxisTick>();
            for (int t = 0; t <= 4; t++)
            {
                double val = minVal + (range * t / 4.0);
                ticks.Add(new ChartAxisTick(val, val.ToString("0.#", CultureInfo.InvariantCulture), MapY(val)));
            }

            var plottedPoints = new List<ChartPlottedPoint>();
            var plottedBars = new List<ChartPlottedBar>();

            if (kind == ChartKind.Line)
            {
                for (int si = 0; si < series.Count; si++)
                {
                    TelemetrySeries s = series[si];
                    for (int pi = 0; pi < s.Points.Count; pi++)
                    {
                        TelemetryDataPoint pt = s.Points[pi];
                        double x = s.Points.Count == 1
                            ? leftPad + plotWidth / 2.0
                            : leftPad + (plotWidth * pi / (s.Points.Count - 1));
                        double y = MapY(pt.Value);
                        plottedPoints.Add(new ChartPlottedPoint(si, pi, pt.Label, pt.Value, x, y, s.RoleKey, s.Marker));
                    }
                }
            }
            else
            {
                double groupWidth = plotWidth / Math.Max(1, maxPoints);
                double innerPad = Math.Min(8.0, groupWidth * 0.15);
                double usableGroup = Math.Max(2.0, groupWidth - innerPad * 2);
                double barWidth = Math.Max(2.0, usableGroup / Math.Max(1, series.Count));

                for (int si = 0; si < series.Count; si++)
                {
                    TelemetrySeries s = series[si];
                    for (int pi = 0; pi < s.Points.Count; pi++)
                    {
                        TelemetryDataPoint pt = s.Points[pi];
                        double groupLeft = leftPad + pi * groupWidth + innerPad;
                        double bx = groupLeft + si * barWidth;
                        double valY = MapY(pt.Value);
                        double topY = Math.Min(valY, zeroY);
                        double bh = Math.Max(1.0, Math.Abs(zeroY - valY));
                        plottedBars.Add(new ChartPlottedBar(si, pi, pt.Label, pt.Value, bx, topY, Math.Max(1.0, barWidth - 1.0), bh, s.RoleKey));
                        plottedPoints.Add(new ChartPlottedPoint(si, pi, pt.Label, pt.Value, bx + barWidth / 2.0, valY, s.RoleKey, s.Marker));
                    }
                }
            }

            return new ChartLayoutResult
            {
                PlotLeft = leftPad,
                PlotTop = topPad,
                PlotWidth = plotWidth,
                PlotHeight = plotHeight,
                MinValue = minVal,
                MaxValue = maxVal,
                ZeroY = zeroY,
                YTicks = ticks,
                Points = plottedPoints,
                Bars = plottedBars
            };
        }
    }

    public sealed class TelemetryChartSurfaceController : IRichSurfaceHost
    {
        private readonly List<TelemetrySeries> _series = new List<TelemetrySeries>();

        public TelemetryChartSurfaceController(string surfaceId = "telemetry-chart", string title = "Telemetry chart")
        {
            SurfaceId = string.IsNullOrWhiteSpace(surfaceId) ? "telemetry-chart" : surfaceId;
            Accessibility = new RichSurfaceAccessibility
            {
                AccessibleName = string.IsNullOrWhiteSpace(title) ? "Telemetry chart" : title,
                AutomationId = "pq.surface." + SurfaceId,
                HelpTopicKey = "surface.chart",
                KeyboardHint = "Left/Right move between data points, Up/Down switch series, L/B toggle Line and Bar views."
            };
        }

        public string SurfaceId { get; }
        public RichSurfaceKind Kind => RichSurfaceKind.Chart;
        public RichSurfaceAccessibility Accessibility { get; }
        public RichSurfaceThemeTokenMap ThemeTokens { get; private set; } = RichSurfaceThemeTokenMap.CreateDefault();
        public RichSurfaceMetricsSnapshot Metrics { get; private set; } = RichSurfaceMetricsSnapshot.Compact();
        public bool SupportsSearch => false;

        public ChartKind ChartKind { get; set; } = ChartKind.Line;
        public IReadOnlyList<TelemetrySeries> Series => _series;
        public int FocusedSeriesIndex { get; private set; }
        public int FocusedPointIndex { get; private set; }

        public event EventHandler? DataChanged;

        public void SetSeries(IEnumerable<TelemetrySeries>? series)
        {
            _series.Clear();
            if (series != null)
            {
                _series.AddRange(series);
            }
            FocusedSeriesIndex = 0;
            FocusedPointIndex = 0;
            Accessibility.LiveStatusText = GetFocusedPointAnnouncement();
            DataChanged?.Invoke(this, EventArgs.Empty);
        }

        public ChartKind ToggleChartKind()
        {
            ChartKind = ChartKind == ChartKind.Line ? ChartKind.Bar : ChartKind.Line;
            Accessibility.LiveStatusText = GetAccessibleSummary();
            DataChanged?.Invoke(this, EventArgs.Empty);
            return ChartKind;
        }

        public void MoveNextPoint()
        {
            if (_series.Count == 0 || _series[FocusedSeriesIndex].Points.Count == 0)
            {
                return;
            }
            FocusedPointIndex = (FocusedPointIndex + 1) % _series[FocusedSeriesIndex].Points.Count;
            Accessibility.LiveStatusText = GetFocusedPointAnnouncement();
        }

        public void MovePreviousPoint()
        {
            if (_series.Count == 0 || _series[FocusedSeriesIndex].Points.Count == 0)
            {
                return;
            }
            int count = _series[FocusedSeriesIndex].Points.Count;
            FocusedPointIndex = FocusedPointIndex <= 0 ? count - 1 : FocusedPointIndex - 1;
            Accessibility.LiveStatusText = GetFocusedPointAnnouncement();
        }

        public void MoveNextSeries()
        {
            if (_series.Count == 0)
            {
                return;
            }
            FocusedSeriesIndex = (FocusedSeriesIndex + 1) % _series.Count;
            int count = _series[FocusedSeriesIndex].Points.Count;
            FocusedPointIndex = count == 0 ? 0 : Math.Clamp(FocusedPointIndex, 0, count - 1);
            Accessibility.LiveStatusText = GetFocusedPointAnnouncement();
        }

        public void MovePreviousSeries()
        {
            if (_series.Count == 0)
            {
                return;
            }
            FocusedSeriesIndex = FocusedSeriesIndex <= 0 ? _series.Count - 1 : FocusedSeriesIndex - 1;
            int count = _series[FocusedSeriesIndex].Points.Count;
            FocusedPointIndex = count == 0 ? 0 : Math.Clamp(FocusedPointIndex, 0, count - 1);
            Accessibility.LiveStatusText = GetFocusedPointAnnouncement();
        }

        public ChartLayoutResult ComputeLayout(double width, double height)
        {
            return TelemetryChartLayoutEngine.ComputeLayout(_series, ChartKind, width, height, Metrics);
        }

        public string GetFocusedPointAnnouncement()
        {
            if (_series.Count == 0)
            {
                return "No telemetry series loaded.";
            }
            TelemetrySeries s = _series[Math.Clamp(FocusedSeriesIndex, 0, _series.Count - 1)];
            if (s.Points.Count == 0)
            {
                return $"{s.Name}: no data points.";
            }
            TelemetryDataPoint pt = s.Points[Math.Clamp(FocusedPointIndex, 0, s.Points.Count - 1)];
            return $"{s.Name} ({s.Marker}, {s.StrokeStyle}) - {pt.Label}: {pt.Value.ToString("0.##", CultureInfo.InvariantCulture)}";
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
            int totalPoints = _series.Sum(s => s.Points.Count);
            return $"{Accessibility.AccessibleName} ({ChartKind}): {_series.Count} series, {totalPoints} point(s).";
        }
    }
}
