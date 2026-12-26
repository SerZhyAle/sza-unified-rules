#nullable enable
// CANONR-1057 (child 4/5 of CANONR-0942): interactive Version & Model Comparison view showing
// honest sample sizes, non-color verdict badges (Better / Worse / No evidence), and "List-price
// estimate" + Unknown counts across all 6 CompareRuns dimensions.
// Zero XAML, zero raw WPF control instantiations, zero hex/color literals, zero WinForms.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;

namespace PQShell.Modern.Telemetry
{
    public sealed class TelemetryCompareView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;
        private readonly KitCommandBar _dimensionBar;
        private readonly CompareVerdictBannerElement _verdictBanner;
        private readonly CompareTableElement _tableElement;
        private readonly KitEmptyState _emptyState;
        private bool _disposed;

        public TelemetryCompareView(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            _coordinator = coordinator ?? throw new ArgumentNullException(nameof(coordinator));

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Telemetry version and model comparison");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.compare");

            var commands = new[]
            {
                BuildDimCommand("telemetry.compare.canon", TelemetryCompareDimension.Canon),
                BuildDimCommand("telemetry.compare.plugin", TelemetryCompareDimension.Plugin),
                BuildDimCommand("telemetry.compare.agent", TelemetryCompareDimension.Agent),
                BuildDimCommand("telemetry.compare.model", TelemetryCompareDimension.Model),
                BuildDimCommand("telemetry.compare.complexity", TelemetryCompareDimension.ComplexityBand),
                BuildDimCommand("telemetry.compare.repo", TelemetryCompareDimension.Repo)
            };

            _dimensionBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_dimensionBar, "Comparison dimensions");
            AutomationProperties.SetAutomationId(_dimensionBar, "pq.telemetry.compare.dimensions");

            var topBar = new KitBarSurface(hairlineAtTop: false) { Child = _dimensionBar };
            DockPanel.SetDock(topBar, Dock.Top);
            Children.Add(topBar);

            _verdictBanner = new CompareVerdictBannerElement(_host, _resolver, _coordinator);
            DockPanel.SetDock(_verdictBanner, Dock.Top);
            Children.Add(_verdictBanner);

            _emptyState = new KitEmptyState
            {
                State = new EmptyState("No groups available for comparison.")
                {
                    Detail = "Load passes in a wider window or choose another comparison dimension."
                },
                Visibility = Visibility.Visible
            };
            AutomationProperties.SetAutomationId(_emptyState, "pq.telemetry.compare.empty");

            _tableElement = new CompareTableElement(_host, _resolver, _coordinator)
            {
                Visibility = Visibility.Collapsed
            };

            var hostGrid = new Grid();
            hostGrid.Children.Add(_emptyState);
            hostGrid.Children.Add(_tableElement);
            Children.Add(hostGrid);

            _coordinator.StateChanged += OnCoordinatorStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;

            SyncFromCoordinator();
        }

        private KitCommand BuildDimCommand(string id, TelemetryCompareDimension dimension)
        {
            return new KitCommand(id, TelemetryObservabilityCoordinator.GetCompareDimensionLabel(dimension), _ =>
            {
                _coordinator.SetCompareDimension(dimension);
                return Task.CompletedTask;
            })
            {
                Place = CommandPlace.Bar,
                Checked = () => _coordinator.CompareDimension == dimension,
                Description = "Compare pass outcomes by " + TelemetryObservabilityCoordinator.GetCompareDimensionLabel(dimension) + "."
            };
        }

        private void OnCoordinatorStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncFromCoordinator);
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                _verdictBanner.InvalidateVisual();
                _tableElement.InvalidateVisual();
            });
        }

        private void SyncFromCoordinator()
        {
            bool hasGroups = _coordinator.CompareResult.Groups.Count > 0;
            _emptyState.Visibility = hasGroups ? Visibility.Collapsed : Visibility.Visible;
            _tableElement.Visibility = hasGroups ? Visibility.Visible : Visibility.Collapsed;
            _verdictBanner.InvalidateVisual();
            _tableElement.InvalidateVisual();
            _dimensionBar.Refresh();
        }

        private void RunOnUi(Action action)
        {
            if (_disposed)
            {
                return;
            }

            if (Dispatcher.CheckAccess())
            {
                action();
            }
            else
            {
                _ = Dispatcher.BeginInvoke(action);
            }
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _coordinator.StateChanged -= OnCoordinatorStateChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
        }
    }

    internal sealed class CompareVerdictBannerElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public CompareVerdictBannerElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host;
            _resolver = resolver;
            _coordinator = coordinator;
            ClipToBounds = true;
            Height = Math.Max(46.0, _resolver.BuildMetricsSnapshot().LineHeight * 2.5);
            AutomationProperties.SetName(this, "Comparison verdict summary");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.compare.verdict");
        }

        protected override AutomationPeer OnCreateAutomationPeer()
        {
            return new CompareVerdictAutomationPeer(this, _coordinator);
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 12 || height <= 12)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            TelemetryCompareResult res = _coordinator.CompareResult;
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;

            Brush? surface = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? accentInk = _resolver.ResolveBrush(this, "AccentInk");
            Pen? borderPen = _resolver.CreatePen(this, "Border", Math.Max(1.0, m.BorderThickness));

            string roleKey = res.Verdict switch
            {
                TelemetryCompareVerdict.Better => "Success",
                TelemetryCompareVerdict.Worse => "Danger",
                _ => "Warning"
            };
            string pillText = res.Verdict switch
            {
                TelemetryCompareVerdict.Better => "[BETTER]",
                TelemetryCompareVerdict.Worse => "[WORSE]",
                _ => "[NO EVIDENCE]"
            };
            Brush? badgeBg = _resolver.ResolveBrush(this, roleKey);

            dc.DrawRectangle(surface, borderPen, new Rect(0, 0, width, height));

            FormattedText pillFt = CreateText(pillText, m.SmallTextSize, accentInk, FontWeights.SemiBold, ppd);
            double pillPadX = 8.0;
            double pillH = Math.Max(22.0, pillFt.Height + 6.0);
            double pillW = pillFt.Width + pillPadX * 2;
            double pillY = (height - pillH) / 2.0;

            dc.DrawRoundedRectangle(badgeBg, null, new Rect(m.Gutter, pillY, pillW, pillH), 3.0, 3.0);
            dc.DrawText(pillFt, new Point(m.Gutter + pillPadX, pillY + (pillH - pillFt.Height) / 2.0));

            string dimLabel = TelemetryObservabilityCoordinator.GetCompareDimensionLabel(res.Dimension);
            string headline;
            if (!string.IsNullOrEmpty(res.FromValue) && !string.IsNullOrEmpty(res.ToValue))
            {
                string delta = res.OkShareDeltaPct.HasValue
                    ? string.Format(CultureInfo.InvariantCulture, " ({0:+0.0;-0.0;0.0} pp OK share)", res.OkShareDeltaPct.Value)
                    : string.Empty;
                headline = $"{dimLabel}: {res.FromValue} -> {res.ToValue}{delta} - {res.VerdictLabel}";
            }
            else
            {
                headline = $"{dimLabel}: {res.VerdictLabel} (need at least 2 groups)";
            }

            string caveat = $"Sample rule: n >= {res.MinSample} judged passes, +/-{TelemetryAnalyticsEngine.CompareVerdictThresholdPct:0.#} pp threshold. Cost column is {TelemetryProviderCostSummary.ListPriceDisclaimer}.";
            double tx = m.Gutter + pillW + m.Gap * 2;
            double avail = Math.Max(40.0, width - tx - m.Gutter);

            FormattedText headFt = CreateText(headline, m.TextSize, textPrimary, FontWeights.SemiBold, ppd, avail);
            FormattedText cavFt = CreateText(caveat, m.SmallTextSize, textMuted, FontWeights.Normal, ppd, avail);

            dc.DrawText(headFt, new Point(tx, Math.Max(4.0, (height - headFt.Height - cavFt.Height - 2) / 2.0)));
            dc.DrawText(cavFt, new Point(tx, Math.Max(4.0, (height - headFt.Height - cavFt.Height - 2) / 2.0) + headFt.Height + 2));
        }

        private FormattedText CreateText(string text, double size, Brush? brush, FontWeight weight, double ppd, double maxWidth = 0)
        {
            var ft = new FormattedText(
                text ?? string.Empty,
                _host.UiCulture,
                FlowDirection.LeftToRight,
                new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, weight, FontStretches.Normal),
                Math.Max(9.0, size),
                brush,
                ppd);
            if (maxWidth > 0)
            {
                ft.MaxTextWidth = maxWidth;
                ft.MaxLineCount = 1;
                ft.Trimming = TextTrimming.CharacterEllipsis;
            }
            return ft;
        }
    }

    internal sealed class CompareVerdictAutomationPeer : FrameworkElementAutomationPeer
    {
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public CompareVerdictAutomationPeer(FrameworkElement owner, TelemetryObservabilityCoordinator coordinator)
            : base(owner)
        {
            _coordinator = coordinator;
        }

        protected override string GetNameCore() => "Comparison verdict summary";
        protected override string GetAutomationIdCore() => "pq.telemetry.compare.verdict";
        protected override string GetItemStatusCore() => _coordinator.CompareResult.VerdictLabel;
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Text;
    }

    internal sealed class CompareTableElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;
        private double _scrollOffset;
        private int _selectedIndex = -1;

        private static readonly (string Header, double Weight, bool RightAlign)[] Columns =
        {
            ("Value", 2.0, false),
            ("Passes (n)", 0.8, true),
            ("OK %", 0.75, true),
            ("Moved %", 0.8, true),
            ("Median min", 0.9, true),
            ("Est. cost (List-price)", 1.35, true),
            ("Unknown", 0.75, true),
            ("Evidence", 1.55, false)
        };

        public CompareTableElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host;
            _resolver = resolver;
            _coordinator = coordinator;
            Focusable = true;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Comparison groups table");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.compare.table");

            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0.0, _scrollOffset + (e.Delta > 0 ? -36.0 : 36.0));
                InvalidateVisual();
                e.Handled = true;
            };
            MouseLeftButtonDown += OnMouseDown;
            KeyDown += OnKeyDown;
        }

        protected override AutomationPeer OnCreateAutomationPeer()
        {
            return new CompareTableAutomationPeer(this, _coordinator);
        }

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            double headerH = Math.Max(28.0, _host.Metrics().RowHeight);
            double rowH = Math.Max(28.0, _host.Metrics().RowHeight);
            double y = e.GetPosition(this).Y - headerH + _scrollOffset;
            if (y >= 0)
            {
                int idx = (int)Math.Floor(y / rowH);
                if (idx >= 0 && idx < _coordinator.CompareResult.Groups.Count)
                {
                    _selectedIndex = idx;
                    InvalidateVisual();
                }
            }
            e.Handled = true;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            int count = _coordinator.CompareResult.Groups.Count;
            if (count == 0)
            {
                return;
            }

            if (e.Key == Key.Down) { _selectedIndex = Math.Min(count - 1, Math.Max(0, _selectedIndex + 1)); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.Up) { _selectedIndex = Math.Max(0, _selectedIndex - 1); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.Home) { _selectedIndex = 0; InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.End) { _selectedIndex = count - 1; InvalidateVisual(); e.Handled = true; }
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 20 || height <= 20)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            IReadOnlyList<TelemetryCompareGroup> groups = _coordinator.CompareResult.Groups;
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;

            Brush? bg = _resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? headerBg = _resolver.ResolveBrush(this, "SurfaceSunken");
            Brush? rowBg = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? selBg = _resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? okBrush = _resolver.ResolveBrush(this, "Success");
            Brush? warnBrush = _resolver.ResolveBrush(this, "Warning");
            Brush? accentInk = _resolver.ResolveBrush(this, "AccentInk");
            Pen? hairlinePen = _resolver.CreatePen(this, "Hairline", 1.0);
            Pen? focusPen = _resolver.CreatePen(this, "AccentRing", 1.5);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double totalWeight = 0.0;
            for (int c = 0; c < Columns.Length; c++)
            {
                totalWeight += Columns[c].Weight;
            }

            double usableW = Math.Max(100.0, width - m.Gutter * 2);
            var colX = new double[Columns.Length];
            var colW = new double[Columns.Length];
            double cx = m.Gutter;
            for (int c = 0; c < Columns.Length; c++)
            {
                colX[c] = cx;
                colW[c] = usableW * (Columns[c].Weight / totalWeight);
                cx += colW[c];
            }

            double headerH = Math.Max(28.0, m.RowHeight);
            double rowH = Math.Max(28.0, m.RowHeight);
            dc.DrawRectangle(headerBg, null, new Rect(0, 0, width, headerH));
            for (int c = 0; c < Columns.Length; c++)
            {
                FormattedText hFt = MakeText(Columns[c].Header, m.SmallTextSize, textMuted, FontWeights.SemiBold, ppd, Math.Max(12.0, colW[c] - 8.0));
                double hx = Columns[c].RightAlign ? colX[c] + colW[c] - hFt.Width - 6.0 : colX[c] + 4.0;
                dc.DrawText(hFt, new Point(hx, (headerH - hFt.Height) / 2.0));
            }
            if (hairlinePen != null)
            {
                dc.DrawLine(hairlinePen, new Point(0, headerH), new Point(width, headerH));
            }

            double totalBodyH = groups.Count * rowH;
            double viewBodyH = Math.Max(0.0, height - headerH);
            _scrollOffset = Math.Clamp(_scrollOffset, 0.0, Math.Max(0.0, totalBodyH - viewBodyH));

            double y = headerH - _scrollOffset;
            for (int i = 0; i < groups.Count; i++)
            {
                if (y + rowH >= headerH && y <= height)
                {
                    TelemetryCompareGroup g = groups[i];
                    bool selected = i == _selectedIndex;
                    var rowRect = new Rect(0, y, width, rowH);
                    dc.DrawRectangle(selected ? selBg : (i % 2 == 0 ? rowBg : bg), null, rowRect);

                    string okText = g.OkSharePct.HasValue ? g.OkSharePct.Value.ToString("0.0", CultureInfo.InvariantCulture) + "%" : "-";
                    string movedText = g.MovedSharePct.HasValue ? g.MovedSharePct.Value.ToString("0.0", CultureInfo.InvariantCulture) + "%" : "-";
                    string p50Text = g.MinutesP50.HasValue ? g.MinutesP50.Value.ToString("0.0", CultureInfo.InvariantCulture) : "-";
                    string costText = g.PricedPasses > 0
                        ? "$" + g.EstimatedCostUsd.ToString("0.00", CultureInfo.InvariantCulture)
                        : "Unknown";

                    string[] cells =
                    {
                        g.Value,
                        g.SampleCount.ToString(CultureInfo.InvariantCulture),
                        okText,
                        movedText,
                        p50Text,
                        costText,
                        g.UnknownCostPasses.ToString(CultureInfo.InvariantCulture),
                        g.EvidenceBadge
                    };

                    for (int c = 0; c < Columns.Length - 1; c++)
                    {
                        FontWeight w = c == 0 ? FontWeights.SemiBold : FontWeights.Normal;
                        Brush? b = (c == 6 && g.UnknownCostPasses > 0) ? warnBrush : textPrimary;
                        FormattedText ft = MakeText(cells[c], m.SmallTextSize, b, w, ppd, Math.Max(12.0, colW[c] - 8.0));
                        double tx = Columns[c].RightAlign ? colX[c] + colW[c] - ft.Width - 6.0 : colX[c] + 4.0;
                        dc.DrawText(ft, new Point(tx, y + (rowH - ft.Height) / 2.0));
                    }

                    // Non-color Evidence pill in last column
                    int lastCol = Columns.Length - 1;
                    bool sufficient = g.HasSufficientSample && g.JudgedCount > 0;
                    Brush? pillBg = sufficient ? okBrush : warnBrush;
                    string pillText = sufficient ? "[SUFFICIENT] " + g.EvidenceBadge : "[NO EVIDENCE] " + g.EvidenceBadge;
                    FormattedText badgeFt = MakeText(pillText, m.SmallTextSize, accentInk, FontWeights.SemiBold, ppd, Math.Max(20.0, colW[lastCol] - 16.0));
                    double pillH = Math.Min(rowH - 6.0, badgeFt.Height + 4.0);
                    double pillW = Math.Min(colW[lastCol] - 4.0, badgeFt.Width + 10.0);
                    double pillY = y + (rowH - pillH) / 2.0;
                    dc.DrawRoundedRectangle(pillBg, null, new Rect(colX[lastCol] + 2.0, pillY, pillW, pillH), 3.0, 3.0);
                    dc.DrawText(badgeFt, new Point(colX[lastCol] + 7.0, pillY + (pillH - badgeFt.Height) / 2.0));

                    if (hairlinePen != null)
                    {
                        dc.DrawLine(hairlinePen, new Point(0, y + rowH), new Point(width, y + rowH));
                    }
                }

                y += rowH;
            }

            if (IsKeyboardFocused && focusPen != null)
            {
                dc.DrawRectangle(null, focusPen, new Rect(1, 1, width - 2, height - 2));
            }
        }

        private FormattedText MakeText(string text, double size, Brush? brush, FontWeight weight, double ppd, double maxWidth)
        {
            return new FormattedText(
                text ?? string.Empty,
                _host.UiCulture,
                FlowDirection.LeftToRight,
                new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, weight, FontStretches.Normal),
                Math.Max(9.0, size),
                brush,
                ppd)
            {
                MaxTextWidth = maxWidth,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
        }
    }

    internal sealed class CompareTableAutomationPeer : FrameworkElementAutomationPeer
    {
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public CompareTableAutomationPeer(FrameworkElement owner, TelemetryObservabilityCoordinator coordinator)
            : base(owner)
        {
            _coordinator = coordinator;
        }

        protected override string GetNameCore() => "Comparison groups table";
        protected override string GetAutomationIdCore() => "pq.telemetry.compare.table";
        protected override string GetItemStatusCore() => $"{_coordinator.CompareResult.Groups.Count} group(s).";
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Table;
    }
}
