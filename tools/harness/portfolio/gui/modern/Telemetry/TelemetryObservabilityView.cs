#nullable enable
// CANONR-1057 (child 4/5 of CANONR-0942): composite Telemetry Observability & Monitor container
// hosting the keyboard-accessible view switcher across Trends, Compare, Circuit Breakers,
// Cross-Audit & Adoption, Agent Chat, and embedded Recent Passes, plus Refresh & Export actions.
// Zero XAML, zero raw WPF control instantiations, zero hex/color literals, zero WinForms.
using System;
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
    public sealed class TelemetryObservabilityView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly bool _ownsResolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;
        private readonly KitCommandBar _switcherBar;
        private readonly TelemetrySectionStatusElement _statusStrip;
        private readonly Grid _contentHost;
        private readonly TelemetryTrendsView _trendsView;
        private readonly TelemetryCompareView _compareView;
        private readonly RouteBreakerBoardView _breakerBoardView;
        private readonly CrossAuditAdoptionView _crossAuditAdoptionView;
        private readonly AgentChatStreamView _agentChatStreamView;
        private readonly Grid _recentPassesHost;
        private readonly KitEmptyState _recentPassesEmpty;
        private bool _disposed;

        public TelemetryObservabilityView(
            PqKitHost host,
            TelemetryObservabilityCoordinator coordinator,
            FrameworkElement? recentPassesView = null,
            RichSurfacePaletteResolver? resolver = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _coordinator = coordinator ?? throw new ArgumentNullException(nameof(coordinator));

            if (resolver != null)
            {
                _resolver = resolver;
                _ownsResolver = false;
            }
            else
            {
                _resolver = new RichSurfacePaletteResolver(_host);
                _ownsResolver = true;
            }

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            Focusable = true;
            AutomationProperties.SetName(this, "Telemetry observability and monitor views");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.observability");

            _switcherBar = new KitCommandBar(BuildSwitcherCommands(), () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_switcherBar, "Telemetry section switcher");
            AutomationProperties.SetAutomationId(_switcherBar, "pq.telemetry.switcher");

            var topBar = new KitBarSurface(hairlineAtTop: false) { Child = _switcherBar };
            DockPanel.SetDock(topBar, Dock.Top);
            Children.Add(topBar);

            _statusStrip = new TelemetrySectionStatusElement(_host, _resolver, _coordinator);
            DockPanel.SetDock(_statusStrip, Dock.Top);
            Children.Add(_statusStrip);

            _trendsView = new TelemetryTrendsView(_host, _resolver, _coordinator);
            _compareView = new TelemetryCompareView(_host, _resolver, _coordinator);
            _breakerBoardView = new RouteBreakerBoardView(_host, _resolver, _coordinator);
            _crossAuditAdoptionView = new CrossAuditAdoptionView(_host, _resolver, _coordinator);
            _agentChatStreamView = new AgentChatStreamView(_host, _resolver, _coordinator);

            _recentPassesEmpty = new KitEmptyState
            {
                State = new EmptyState("Recent Passes view is not attached yet.")
                {
                    Detail = "Open through the shell module to inspect completed worker passes."
                }
            };
            _recentPassesHost = new Grid();
            SetRecentPassesView(recentPassesView);

            _contentHost = new Grid();
            _contentHost.Children.Add(_trendsView);
            _contentHost.Children.Add(_compareView);
            _contentHost.Children.Add(_breakerBoardView);
            _contentHost.Children.Add(_crossAuditAdoptionView);
            _contentHost.Children.Add(_agentChatStreamView);
            _contentHost.Children.Add(_recentPassesHost);
            Children.Add(_contentHost);

            KeyDown += OnKeyDown;
            _coordinator.StateChanged += OnCoordinatorStateChanged;
            _coordinator.ActionFeedbackRaised += OnActionFeedbackRaised;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;

            SyncActiveSection();
        }

        public TelemetryObservabilityCoordinator Coordinator => _coordinator;
        public TelemetryTrendsView TrendsView => _trendsView;
        public TelemetryCompareView CompareView => _compareView;
        public RouteBreakerBoardView BreakerBoardView => _breakerBoardView;
        public CrossAuditAdoptionView CrossAuditAdoptionView => _crossAuditAdoptionView;
        public AgentChatStreamView AgentChatStreamView => _agentChatStreamView;

        public void SetRecentPassesView(FrameworkElement? view)
        {
            _recentPassesHost.Children.Clear();
            if (view != null)
            {
                _recentPassesHost.Children.Add(view);
            }
            else
            {
                _recentPassesHost.Children.Add(_recentPassesEmpty);
            }
        }

        public Task RefreshAsync()
        {
            return _coordinator.RefreshAllAsync();
        }

        private KitCommand[] BuildSwitcherCommands()
        {
            return new[]
            {
                BuildTabCommand("telemetry.tab.trends", "Trends", "pq.telemetry", TelemetrySubSection.Trends, "Ctrl+1"),
                BuildTabCommand("telemetry.tab.compare", "Compare", "action.compare", TelemetrySubSection.Compare, "Ctrl+2"),
                BuildTabCommand("telemetry.tab.breakers", "Circuit Breakers", "action.breaker", TelemetrySubSection.Breakers, "Ctrl+3"),
                BuildTabCommand("telemetry.tab.audit", "Cross-Audit & Adoption", "action.audit", TelemetrySubSection.AuditAdoption, "Ctrl+4"),
                BuildTabCommand("telemetry.tab.chat", "Agent Chat", "action.chat", TelemetrySubSection.AgentChat, "Ctrl+5"),
                BuildTabCommand("telemetry.tab.recent", "Recent Passes", "action.report", TelemetrySubSection.RecentPasses, "Ctrl+6"),
                new KitCommand("telemetry.refresh", "Refresh", async ctx =>
                {
                    await _coordinator.RefreshAllAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    StartsGroup = true,
                    Shortcut = "F5",
                    CanRun = _ => !_coordinator.IsBusy,
                    LiveCaption = () => _coordinator.IsBusy ? "Refreshing.." : "Refresh",
                    Description = "Reload telemetry runs, breakers, cross-audit queue, adoption snapshot, and agent chat."
                },
                new KitCommand("telemetry.export", "Export Web Report..", async ctx =>
                {
                    _ = await _coordinator.ExportWebReportAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.export",
                    Place = CommandPlace.Bar,
                    CanRun = _ => !_coordinator.IsExportingWebReport,
                    LiveCaption = () => _coordinator.IsExportingWebReport ? "Exporting.." : "Export Web Report..",
                    Description = "Export and open the offline HTML dashboard via pq charts."
                },
                new KitCommand("telemetry.project-stats", "Project Stats..", async ctx =>
                {
                    _ = await _coordinator.ExportProjectStatsReportAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.report",
                    Place = CommandPlace.Bar,
                    Shortcut = "Ctrl+T",
                    CanRun = _ => !_coordinator.IsExportingProjectStats,
                    LiveCaption = () => _coordinator.IsExportingProjectStats ? "Collecting Stats.." : "Project Stats..",
                    Description = "Collect today's project statistics and open the offline HTML report via pq project-stats (Ctrl+T)."
                }
            };
        }

        private KitCommand BuildTabCommand(
            string id,
            string caption,
            string glyph,
            TelemetrySubSection section,
            string shortcut)
        {
            return new KitCommand(id, caption, ctx =>
            {
                _coordinator.SetActiveSubSection(section);
                return Task.CompletedTask;
            })
            {
                Glyph = glyph,
                Place = CommandPlace.Bar,
                Shortcut = shortcut,
                Checked = () => _coordinator.ActiveSubSection == section,
                Description = $"Switch to {caption} ({shortcut})."
            };
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.F5)
            {
                _ = _coordinator.RefreshAllAsync();
                e.Handled = true;
                return;
            }

            if ((Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control)
            {
                switch (e.Key)
                {
                    case Key.D1: _coordinator.SetActiveSubSection(TelemetrySubSection.Trends); e.Handled = true; break;
                    case Key.D2: _coordinator.SetActiveSubSection(TelemetrySubSection.Compare); e.Handled = true; break;
                    case Key.D3: _coordinator.SetActiveSubSection(TelemetrySubSection.Breakers); e.Handled = true; break;
                    case Key.D4: _coordinator.SetActiveSubSection(TelemetrySubSection.AuditAdoption); e.Handled = true; break;
                    case Key.D5: _coordinator.SetActiveSubSection(TelemetrySubSection.AgentChat); e.Handled = true; break;
                    case Key.D6: _coordinator.SetActiveSubSection(TelemetrySubSection.RecentPasses); e.Handled = true; break;
                    case Key.T:
                        if (!_coordinator.IsExportingProjectStats)
                        {
                            _ = _coordinator.ExportProjectStatsReportAsync();
                        }
                        e.Handled = true;
                        break;
                }
            }
        }

        private void OnCoordinatorStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncActiveSection);
        }

        private void OnActionFeedbackRaised(object? sender, TelemetryActionFeedback feedback)
        {
            _ = feedback;
            RunOnUi(() => _statusStrip.InvalidateVisual());
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() => _statusStrip.InvalidateVisual());
        }

        private void SyncActiveSection()
        {
            TelemetrySubSection active = _coordinator.ActiveSubSection;
            _trendsView.Visibility = active == TelemetrySubSection.Trends ? Visibility.Visible : Visibility.Collapsed;
            _compareView.Visibility = active == TelemetrySubSection.Compare ? Visibility.Visible : Visibility.Collapsed;
            _breakerBoardView.Visibility = active == TelemetrySubSection.Breakers ? Visibility.Visible : Visibility.Collapsed;
            _crossAuditAdoptionView.Visibility = active == TelemetrySubSection.AuditAdoption ? Visibility.Visible : Visibility.Collapsed;
            _agentChatStreamView.Visibility = active == TelemetrySubSection.AgentChat ? Visibility.Visible : Visibility.Collapsed;
            _recentPassesHost.Visibility = active == TelemetrySubSection.RecentPasses ? Visibility.Visible : Visibility.Collapsed;

            _statusStrip.InvalidateVisual();
            _switcherBar.Refresh();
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
            KeyDown -= OnKeyDown;
            _coordinator.StateChanged -= OnCoordinatorStateChanged;
            _coordinator.ActionFeedbackRaised -= OnActionFeedbackRaised;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;

            _trendsView.Dispose();
            _compareView.Dispose();
            _breakerBoardView.Dispose();
            _crossAuditAdoptionView.Dispose();
            _agentChatStreamView.Dispose();

            if (_ownsResolver)
            {
                _resolver.Dispose();
            }
        }
    }

    internal sealed class TelemetrySectionStatusElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public TelemetrySectionStatusElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host;
            _resolver = resolver;
            _coordinator = coordinator;
            ClipToBounds = true;
            Height = Math.Max(26.0, _resolver.BuildMetricsSnapshot().LineHeight * 1.45);
            AutomationProperties.SetName(this, "Active telemetry section status");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.status");
        }

        protected override AutomationPeer OnCreateAutomationPeer()
        {
            return new TelemetrySectionStatusAutomationPeer(this);
        }

        internal string BuildStatusText()
        {
            string refreshed = _coordinator.LastRefreshedAtUtc.HasValue
                ? _coordinator.LastRefreshedAtUtc.Value.ToLocalTime().ToString("HH:mm:ss", CultureInfo.InvariantCulture)
                : "not loaded";
            string windowLabel = TelemetryFilter.GetWindowLabel(_coordinator.Filter.Window);

            if (_coordinator.IsExportingProjectStats)
            {
                return $"[BUSY] Collecting project statistics..  |  Window: {windowLabel}  |  Refreshed: {refreshed}";
            }

            if (_coordinator.IsExportingWebReport)
            {
                return $"[BUSY] Exporting web telemetry report..  |  Window: {windowLabel}  |  Refreshed: {refreshed}";
            }

            TelemetryActionFeedback? fb = _coordinator.LastFeedback;
            return fb != null
                ? $"{(fb.Success ? "[OK]" : "[ERROR]")} {fb.Message}  |  Window: {windowLabel}  |  Refreshed: {refreshed}"
                : $"Window: {windowLabel}  |  Runs: {_coordinator.AllRuns.Count}  |  Refreshed: {refreshed}";
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 20 || height <= 10)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;

            Brush? bg = _resolver.ResolveBrush(this, "SurfaceSunken");
            Brush? accentInk = _resolver.ResolveBrush(this, "AccentInk");
            Brush? accent = _resolver.ResolveBrush(this, "Accent");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? infoBrush = _resolver.ResolveBrush(this, "Info");
            Brush? okBrush = _resolver.ResolveBrush(this, "Success");
            Brush? dangerBrush = _resolver.ResolveBrush(this, "Danger");
            Pen? hairlinePen = _resolver.CreatePen(this, "Hairline", 1.0);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));
            if (hairlinePen != null)
            {
                dc.DrawLine(hairlinePen, new Point(0, height - 0.5), new Point(width, height - 0.5));
            }

            string sectionName = TelemetryObservabilityCoordinator.GetSubSectionLabel(_coordinator.ActiveSubSection);
            FormattedText pillFt = MakeText("[ACTIVE] " + sectionName, m.SmallTextSize, accentInk, FontWeights.SemiBold, ppd, 240.0);
            double pillH = Math.Min(height - 4.0, pillFt.Height + 3.0);
            double pillW = pillFt.Width + 12.0;
            double pillY = (height - pillH) / 2.0;

            dc.DrawRoundedRectangle(accent, null, new Rect(m.Gutter, pillY, pillW, pillH), 3.0, 3.0);
            dc.DrawText(pillFt, new Point(m.Gutter + 6.0, pillY + (pillH - pillFt.Height) / 2.0));

            TelemetryActionFeedback? fb = _coordinator.LastFeedback;
            string statusText = BuildStatusText();
            Brush? statusBrush = (_coordinator.IsExportingProjectStats || _coordinator.IsExportingWebReport)
                ? (infoBrush ?? accent)
                : (fb != null ? (fb.Success ? okBrush : dangerBrush) : textMuted);

            double tx = m.Gutter + pillW + m.Gap * 2;
            FormattedText stFt = MakeText(statusText, m.SmallTextSize, statusBrush, FontWeights.Normal, ppd, Math.Max(40.0, width - tx - m.Gutter));
            dc.DrawText(stFt, new Point(tx, (height - stFt.Height) / 2.0));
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

    internal sealed class TelemetrySectionStatusAutomationPeer : FrameworkElementAutomationPeer
    {
        private readonly TelemetrySectionStatusElement _owner;

        public TelemetrySectionStatusAutomationPeer(TelemetrySectionStatusElement owner)
            : base(owner)
        {
            _owner = owner;
        }

        protected override string GetNameCore() => "Active telemetry section status";
        protected override string GetAutomationIdCore() => "pq.telemetry.status";
        protected override string GetItemStatusCore() => _owner.BuildStatusText();
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.StatusBar;
    }
}
