#nullable enable
// CANONR-1057 (child 4/5 of CANONR-0942): interactive native Trends & Cost view reusing
// TelemetryChartHost, summary KPI cards with explicit "List-price estimate" and "Unknown"
// labeling, instant window/project/provider filters, and one-click "Export Web Report..".
// Zero XAML, zero raw WPF control instantiations, zero hex/color literals, zero WinForms.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;

namespace PQShell.Modern.Telemetry
{
    public sealed class TelemetryTrendsView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;
        private readonly KitCommandBar _filterBar;
        private readonly TrendsKpiStripElement _kpiStrip;
        private readonly KitEmptyState _emptyState;
        private readonly Grid _chartsGrid;
        private readonly TelemetryChartHost _dailyChartHost;
        private readonly TelemetryChartHost _costChartHost;
        private readonly TelemetryChartHost _durationChartHost;
        private bool _disposed;

        public TelemetryTrendsView(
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
            AutomationProperties.SetName(this, "Telemetry trends and cost");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.trends");

            var commands = BuildCommands();
            _filterBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_filterBar, "Trends filters and export");
            AutomationProperties.SetAutomationId(_filterBar, "pq.telemetry.trends.bar");

            var topBarSurface = new KitBarSurface(hairlineAtTop: false) { Child = _filterBar };
            DockPanel.SetDock(topBarSurface, Dock.Top);
            Children.Add(topBarSurface);

            _kpiStrip = new TrendsKpiStripElement(_host, _resolver, _coordinator);
            DockPanel.SetDock(_kpiStrip, Dock.Top);
            Children.Add(_kpiStrip);

            _emptyState = new KitEmptyState
            {
                State = new EmptyState("No pass records in this window.")
                {
                    Detail = "Select a wider time range, clear filters, or refresh after worker passes finish."
                },
                Visibility = Visibility.Visible
            };
            AutomationProperties.SetAutomationId(_emptyState, "pq.telemetry.trends.empty");

            _dailyChartHost = new TelemetryChartHost(_host, "telemetry-daily-passes", "Daily passes and outcomes");
            _costChartHost = new TelemetryChartHost(_host, "telemetry-provider-cost", "Estimated cost by provider/model (List-price estimate)");
            _costChartHost.Controller.ChartKind = ChartKind.Bar;
            _durationChartHost = new TelemetryChartHost(_host, "telemetry-duration", "Pass duration (minutes)");

            _chartsGrid = new Grid { Visibility = Visibility.Collapsed };
            _chartsGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1.15, GridUnitType.Star) });
            _chartsGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1.0, GridUnitType.Star) });
            _chartsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            _chartsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });

            FrameworkElement dailyEl = _dailyChartHost.CreateElement();
            Grid.SetRow(dailyEl, 0);
            Grid.SetColumn(dailyEl, 0);
            Grid.SetColumnSpan(dailyEl, 2);
            _chartsGrid.Children.Add(dailyEl);

            FrameworkElement costEl = _costChartHost.CreateElement();
            Grid.SetRow(costEl, 1);
            Grid.SetColumn(costEl, 0);
            _chartsGrid.Children.Add(costEl);

            FrameworkElement durationEl = _durationChartHost.CreateElement();
            Grid.SetRow(durationEl, 1);
            Grid.SetColumn(durationEl, 1);
            _chartsGrid.Children.Add(durationEl);

            var contentHost = new Grid();
            contentHost.Children.Add(_emptyState);
            contentHost.Children.Add(_chartsGrid);
            Children.Add(contentHost);

            ApplySpacing();

            _coordinator.StateChanged += OnCoordinatorStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;

            SyncFromCoordinator();
        }

        private KitCommand[] BuildCommands()
        {
            return new[]
            {
                BuildWindowCommand("telemetry.trends.win.24h", "24h", TelemetryTimeWindow.Last24Hours),
                BuildWindowCommand("telemetry.trends.win.7d", "7d", TelemetryTimeWindow.Last7Days),
                BuildWindowCommand("telemetry.trends.win.30d", "30d", TelemetryTimeWindow.Last30Days),
                BuildWindowCommand("telemetry.trends.win.all", "All", TelemetryTimeWindow.AllTime),
                new KitCommand("telemetry.trends.repo", "Project: All", ctx => Task.CompletedTask)
                {
                    Glyph = "pq.workspace",
                    Place = CommandPlace.Bar,
                    StartsGroup = true,
                    LiveCaption = () => _coordinator.Filter.HasRepoFilter ? "Project: " + _coordinator.Filter.RepoKey : "Project: All",
                    Submenu = BuildRepoSubmenu,
                    Description = "Filter trends and costs to one project."
                },
                new KitCommand("telemetry.trends.provider", "Provider: All", ctx => Task.CompletedTask)
                {
                    Glyph = "pq.workers",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _coordinator.Filter.HasProviderFilter ? "Provider: " + _coordinator.Filter.ProviderKey : "Provider: All",
                    Submenu = BuildProviderSubmenu,
                    Description = "Filter trends and costs to one agent provider."
                },
                new KitCommand("telemetry.trends.clear", "Clear filters", ctx =>
                {
                    _coordinator.ClearTrendsFilters();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.clear",
                    Place = CommandPlace.Bar,
                    Visible = () => _coordinator.Filter.HasRepoFilter || _coordinator.Filter.HasProviderFilter,
                    Description = "Clear project and provider filters."
                },
                new KitCommand("telemetry.trends.export", "Export Web Report..", async ctx =>
                {
                    _ = await _coordinator.ExportWebReportAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.export",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    StartsGroup = true,
                    CanRun = _ => !_coordinator.IsExportingWebReport,
                    LiveCaption = () => _coordinator.IsExportingWebReport ? "Exporting.." : "Export Web Report..",
                    Description = "Export and open the offline HTML telemetry report via pq charts."
                }
            };
        }

        private KitCommand BuildWindowCommand(string id, string caption, TelemetryTimeWindow window)
        {
            return new KitCommand(id, caption, ctx =>
            {
                _coordinator.SetTimeWindow(window);
                return Task.CompletedTask;
            })
            {
                Place = CommandPlace.Bar,
                Checked = () => _coordinator.Filter.Window == window,
                Description = "Show passes in " + TelemetryFilter.GetWindowLabel(window) + "."
            };
        }

        private KitCommand[] BuildRepoSubmenu()
        {
            IReadOnlyList<string> repos = _coordinator.TrendsSnapshot.AvailableRepos;
            var items = new List<KitCommand>(repos.Count + 1)
            {
                new KitCommand("telemetry.trends.repo.all", "All projects", ctx =>
                {
                    _coordinator.SetRepoFilter(null);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => !_coordinator.Filter.HasRepoFilter
                }
            };

            for (int i = 0; i < repos.Count; i++)
            {
                string repo = repos[i];
                items.Add(new KitCommand("telemetry.trends.repo." + repo, repo, ctx =>
                {
                    _coordinator.SetRepoFilter(repo);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => string.Equals(_coordinator.Filter.RepoKey, repo, StringComparison.OrdinalIgnoreCase)
                });
            }

            return items.ToArray();
        }

        private KitCommand[] BuildProviderSubmenu()
        {
            IReadOnlyList<string> providers = _coordinator.TrendsSnapshot.AvailableProviders;
            var items = new List<KitCommand>(providers.Count + 1)
            {
                new KitCommand("telemetry.trends.provider.all", "All providers", ctx =>
                {
                    _coordinator.SetProviderFilter(null);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => !_coordinator.Filter.HasProviderFilter
                }
            };

            for (int i = 0; i < providers.Count; i++)
            {
                string provider = providers[i];
                items.Add(new KitCommand("telemetry.trends.provider." + provider, provider, ctx =>
                {
                    _coordinator.SetProviderFilter(provider);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => string.Equals(_coordinator.Filter.ProviderKey, provider, StringComparison.OrdinalIgnoreCase)
                });
            }

            return items.ToArray();
        }

        private void OnCoordinatorStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncFromCoordinator);
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                ApplySpacing();
                _kpiStrip.InvalidateVisual();
            });
        }

        private void ApplySpacing()
        {
            double gap = Math.Max(4.0, _host.Metrics().Gap);
            _chartsGrid.Margin = new Thickness(gap, 0, gap, gap);
        }

        private void SyncFromCoordinator()
        {
            TelemetryTrendsSnapshot snap = _coordinator.TrendsSnapshot;
            bool hasData = snap.TotalPasses > 0;
            _emptyState.Visibility = hasData ? Visibility.Collapsed : Visibility.Visible;
            _chartsGrid.Visibility = hasData ? Visibility.Visible : Visibility.Collapsed;

            _dailyChartHost.SetSeries(snap.DailyPassSeries);
            _costChartHost.SetSeries(snap.ProviderCostSeries);
            _durationChartHost.SetSeries(snap.DailyDurationSeries);

            _kpiStrip.InvalidateVisual();
            _filterBar.Refresh();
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
            _dailyChartHost.Dispose();
            _costChartHost.Dispose();
            _durationChartHost.Dispose();
        }
    }

    internal sealed class TrendsKpiStripElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public TrendsKpiStripElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host;
            _resolver = resolver;
            _coordinator = coordinator;
            Focusable = false;
            ClipToBounds = true;
            Height = Math.Max(68.0, _resolver.BuildMetricsSnapshot().LineHeight * 3.8);
            AutomationProperties.SetName(this, "Telemetry summary KPIs");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.trends.kpis");
        }

        protected override AutomationPeer OnCreateAutomationPeer()
        {
            return new TrendsKpiAutomationPeer(this, _coordinator);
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
            TelemetryTrendsSnapshot snap = _coordinator.TrendsSnapshot;
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;

            Brush? bg = _resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? cardBg = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? okBrush = _resolver.ResolveBrush(this, "Success");
            Brush? warnBrush = _resolver.ResolveBrush(this, "Warning");
            Brush? infoBrush = _resolver.ResolveBrush(this, "Info");
            Pen? borderPen = _resolver.CreatePen(this, "Border", Math.Max(1.0, m.BorderThickness));

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double gap = Math.Max(6.0, m.Gap);
            const int cardCount = 5;
            double cardW = Math.Max(60.0, (width - gap * (cardCount + 1)) / cardCount);
            double cardH = Math.Max(48.0, height - gap * 2);

            string okPct = snap.OkSharePct.HasValue ? snap.OkSharePct.Value.ToString("0.0", CultureInfo.InvariantCulture) + "%" : "-";
            string movedPct = snap.MovedSharePct.HasValue ? snap.MovedSharePct.Value.ToString("0.0", CultureInfo.InvariantCulture) + "%" : "-";
            string avgMin = snap.AverageDurationMinutes.HasValue ? snap.AverageDurationMinutes.Value.ToString("0.0", CultureInfo.InvariantCulture) + "m" : "-";
            string p50Min = snap.DurationP50Minutes.HasValue ? snap.DurationP50Minutes.Value.ToString("0.0", CultureInfo.InvariantCulture) + "m" : "-";
            string p90Min = snap.DurationP90Minutes.HasValue ? snap.DurationP90Minutes.Value.ToString("0.0", CultureInfo.InvariantCulture) + "m" : "-";
            string costText = "$" + snap.TotalEstimatedCostUsd.ToString("0.00", CultureInfo.InvariantCulture);

            string unknownTitle = snap.UnknownCostPasses > 0
                ? string.Concat("[UNKNOWN] ", snap.UnknownCostPasses.ToString(CultureInfo.InvariantCulture))
                : "[ALL PRICED] 0";
            Brush? unknownBrush = snap.UnknownCostPasses > 0 ? warnBrush : okBrush;

            var cards = new[]
            {
                (
                    Title: "Passes (" + TelemetryFilter.ToWindowToken(snap.Filter.Window) + ")",
                    Value: snap.TotalPasses.ToString(CultureInfo.InvariantCulture),
                    Detail: $"OK {snap.OkPasses} | Stalled {snap.StalledPasses} | Limit {snap.LimitHitPasses} | Fail {snap.FailedPasses}",
                    Accent: infoBrush
                ),
                (
                    Title: "Success Rate",
                    Value: okPct,
                    Detail: $"Moved {movedPct} | Neutral {snap.NeutralPasses}",
                    Accent: okBrush
                ),
                (
                    Title: "Duration",
                    Value: avgMin,
                    Detail: $"P50 {p50Min} | P90 {p90Min}",
                    Accent: textPrimary
                ),
                (
                    Title: TelemetryProviderCostSummary.ListPriceDisclaimer,
                    Value: costText,
                    Detail: $"List-price estimate ({snap.PricedPasses} priced)",
                    Accent: infoBrush
                ),
                (
                    Title: "Unknown Cost Passes",
                    Value: unknownTitle,
                    Detail: snap.UnknownCostPasses > 0 ? "Missing usage or price data" : "Every pass in window priced",
                    Accent: unknownBrush
                )
            };

            double x = gap;
            for (int i = 0; i < cards.Length; i++)
            {
                var card = cards[i];
                var rect = new Rect(x, gap, cardW, cardH);
                dc.DrawRoundedRectangle(cardBg, borderPen, rect, m.CornerRadius, m.CornerRadius);

                double tx = x + m.Gutter;
                double maxTextW = Math.Max(20.0, cardW - m.Gutter * 2);

                FormattedText titleFt = MakeText(card.Title, m.SmallTextSize, textMuted, FontWeights.Normal, ppd, maxTextW);
                FormattedText valueFt = MakeText(card.Value, m.TitleTextSize, card.Accent ?? textPrimary, FontWeights.SemiBold, ppd, maxTextW);
                FormattedText detailFt = MakeText(card.Detail, m.SmallTextSize, textMuted, FontWeights.Normal, ppd, maxTextW);

                dc.DrawText(titleFt, new Point(tx, gap + m.Gap));
                dc.DrawText(valueFt, new Point(tx, gap + m.Gap + titleFt.Height + 1));
                dc.DrawText(detailFt, new Point(tx, gap + cardH - detailFt.Height - m.Gap));

                x += cardW + gap;
            }
        }

        private FormattedText MakeText(string text, double size, Brush? brush, FontWeight weight, double ppd, double maxWidth)
        {
            var ft = new FormattedText(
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
            return ft;
        }
    }

    internal sealed class TrendsKpiAutomationPeer : FrameworkElementAutomationPeer
    {
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public TrendsKpiAutomationPeer(FrameworkElement owner, TelemetryObservabilityCoordinator coordinator)
            : base(owner)
        {
            _coordinator = coordinator;
        }

        protected override string GetNameCore() => "Telemetry summary KPIs";
        protected override string GetAutomationIdCore() => "pq.telemetry.trends.kpis";
        protected override string GetItemStatusCore()
        {
            TelemetryTrendsSnapshot s = _coordinator.TrendsSnapshot;
            return $"{s.TotalPasses} passes, ${s.TotalEstimatedCostUsd:0.00} ({TelemetryProviderCostSummary.ListPriceDisclaimer}), {s.UnknownCostPasses} Unknown.";
        }
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Group;
    }
}
