#nullable enable
// CANONR-1014 (child 4/5 of CANONR-0936): pure-.NET responsive tile grid calculator for the
// multi-worker observatory (Section 7.1). Chooses clean column/row counts automatically across
// main-window, narrow, and secondary-monitor viewports with DPI scaling conversion.
using System;
using System.Globalization;

namespace PQShell.Modern.Observatory
{
    public sealed class ObservatoryGridLayoutOptions
    {
        public double MinCardWidthDips { get; init; } = 320.0;
        public double MinCardHeightDips { get; init; } = 220.0;
        public double CardGapDips { get; init; } = 8.0;
        public int MaxColumns { get; init; } = 4;
    }

    public sealed class ObservatoryGridLayoutResult
    {
        public int WorkerCount { get; init; }
        public int Columns { get; init; }
        public int Rows { get; init; }
        public double TileWidthDips { get; init; }
        public double TileHeightDips { get; init; }
        public bool RequiresVerticalScroll { get; init; }
        public string Label => Columns > 0 && Rows > 0
            ? string.Format(CultureInfo.InvariantCulture, "{0}x{1}", Columns, Rows)
            : "0x0";
    }

    public static class ObservatoryGridLayoutCalculator
    {
        public static ObservatoryGridLayoutResult Calculate(
            int workerCount,
            double viewportWidthDips,
            double viewportHeightDips,
            ObservatoryGridLayoutOptions? options = null)
        {
            var opts = options ?? new ObservatoryGridLayoutOptions();
            double minW = Math.Max(1.0, opts.MinCardWidthDips);
            double minH = Math.Max(1.0, opts.MinCardHeightDips);
            double gap = Math.Max(0.0, opts.CardGapDips);
            int configuredMaxCols = Math.Max(1, opts.MaxColumns);

            if (workerCount <= 0)
            {
                return new ObservatoryGridLayoutResult
                {
                    WorkerCount = 0,
                    Columns = 0,
                    Rows = 0,
                    TileWidthDips = 0.0,
                    TileHeightDips = 0.0,
                    RequiresVerticalScroll = false,
                };
            }

            double safeW = IsFinitePositive(viewportWidthDips) ? viewportWidthDips : 0.0;
            double safeH = IsFinitePositive(viewportHeightDips) ? viewportHeightDips : 0.0;

            int maxFitCols = safeW <= 0.0
                ? 1
                : Math.Max(1, (int)Math.Floor((safeW + gap) / (minW + gap)));
            int maxCols = Math.Max(1, Math.Min(configuredMaxCols, maxFitCols));

            int desiredCols = workerCount switch
            {
                1 => 1,
                2 => 2,
                3 => 3,
                4 => (safeH > 0.0 && safeH < (2.0 * minH + gap) && maxCols >= 4) ? 4 : 2,
                5 or 6 => 3,
                7 or 8 => 4,
                _ => configuredMaxCols,
            };

            int cols = Math.Max(1, Math.Min(desiredCols, maxCols));
            int rows = (workerCount + cols - 1) / cols;

            double tileW = safeW > 0.0
                ? Math.Max(minW, (safeW - (cols - 1) * gap) / cols)
                : minW;
            double tileH = safeH > 0.0
                ? Math.Max(minH, (safeH - (rows - 1) * gap) / rows)
                : minH;
            bool requiresScroll = safeH > 0.0 && (rows * minH + (rows - 1) * gap) > safeH;

            return new ObservatoryGridLayoutResult
            {
                WorkerCount = workerCount,
                Columns = cols,
                Rows = rows,
                TileWidthDips = tileW,
                TileHeightDips = tileH,
                RequiresVerticalScroll = requiresScroll,
            };
        }

        public static ObservatoryGridLayoutResult CalculateForPhysicalViewport(
            int workerCount,
            double physicalWidthPx,
            double physicalHeightPx,
            double dpiScale,
            ObservatoryGridLayoutOptions? options = null)
        {
            double clampedScale = double.IsNaN(dpiScale) || double.IsInfinity(dpiScale)
                ? 1.0
                : Math.Max(0.5, Math.Min(4.0, dpiScale));
            double widthDips = IsFinitePositive(physicalWidthPx) ? physicalWidthPx / clampedScale : 0.0;
            double heightDips = IsFinitePositive(physicalHeightPx) ? physicalHeightPx / clampedScale : 0.0;
            return Calculate(workerCount, widthDips, heightDips, options);
        }

        private static bool IsFinitePositive(double value)
        {
            return !double.IsNaN(value) && !double.IsInfinity(value) && value > 0.0;
        }
    }
}
