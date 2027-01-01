#nullable enable
// CANONR-1041 (child 4/5 of CANONR-0939): composite Portfolio Health Hub view combining the
// header bar (Run Daily Watch Now read-only refresh button with live running indicator and
// last-checked timestamp), shared Unreadable Source / Overdue Watch banner, Nightly Runs Matrix,
// and Daily Watch Alert Feed wired to HealthHubCoordinator and HealthActionBridgeService.
// Zero hardcoded hex colors, zero raw WPF control instantiations, zero WinForms, zero network APIs.
using System;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
#if !PQSHELL_HEALTH_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Health
{
    /// <summary>
    /// Pure-.NET composite controller wiring <see cref="HealthHubCoordinator"/> and
    /// <see cref="HealthActionBridgeService"/> into synchronized Nightly Matrix and Daily Watch Feed controllers.
    /// </summary>
    public sealed class HealthHubViewController : IDisposable
    {
        public const string DefaultHeaderTitle = "Portfolio Health Hub";

        private readonly HealthHubCoordinator coordinator;
        private readonly HealthActionBridgeService actionBridge;
        private readonly NightlyMatrixController matrix;
        private readonly DailyWatchFeedController feed;
        private readonly Func<DateTimeOffset> clock;
        private readonly object cancelGate = new object();

        private CancellationTokenSource? activeRefreshCts;
        private bool isDailyWatchRunning;
        private string runningStatusText = string.Empty;
        private string lastCheckedText = "Not checked yet";
        private string actionableSummaryText = "0 actionable";
        private HealthHubTone actionableBadgeTone = HealthHubThemeAdapter.ForActionableBadge(false, false);
        private int primaryActionableCount;
        private string lastFeedbackText = string.Empty;
        private UnreadableSourceBannerViewModel banner = UnreadableSourceBannerViewModel.Empty;
        private int disposed;

        public HealthHubViewController(
            HealthHubCoordinator coordinator,
            HealthActionBridgeService actionBridge,
            HealthHubFilterCriteria? initialCriteria = null,
            Action<string>? copyToClipboard = null,
            Func<DateTimeOffset>? clock = null)
        {
            this.coordinator = coordinator ?? throw new ArgumentNullException(nameof(coordinator));
            this.actionBridge = actionBridge ?? throw new ArgumentNullException(nameof(actionBridge));
            this.clock = clock ?? (() => DateTimeOffset.Now);

            matrix = new NightlyMatrixController(this.actionBridge, copyToClipboard);
            feed = new DailyWatchFeedController(
                this.coordinator,
                this.actionBridge,
                this.coordinator.FilterEngine,
                initialCriteria,
                this.clock);

            this.coordinator.SnapshotChanged += OnCoordinatorSnapshotChanged;
            this.actionBridge.DailyWatchProgressChanged += OnDailyWatchProgressChanged;
            feed.FilterCriteriaChanged += OnFeedFilterCriteriaChanged;
            matrix.ActionCompleted += OnMatrixActionCompleted;
            feed.ActionCompleted += OnFeedActionCompleted;

            ApplyFeedState(this.coordinator.CurrentState);
        }

        public event EventHandler? StateChanged;
        public event EventHandler<HealthHubFilterCriteria>? FilterCriteriaChanged;
        public event EventHandler<string>? StatusFeedbackRaised;

        public HealthHubCoordinator Coordinator => coordinator;
        public HealthActionBridgeService ActionBridge => actionBridge;
        public NightlyMatrixController Matrix => matrix;
        public DailyWatchFeedController Feed => feed;
        public HealthHubFilterCriteria FilterCriteria => feed.Criteria;

        public string HeaderTitle => DefaultHeaderTitle;
        public string LastCheckedText => lastCheckedText;
        public string ActionableSummaryText => actionableSummaryText;
        public HealthHubTone ActionableBadgeTone => actionableBadgeTone;
        public int PrimaryActionableCount => primaryActionableCount;
        public bool IsDailyWatchRunning => isDailyWatchRunning || actionBridge.IsDailyWatchRunning;
        public string RunningStatusText => runningStatusText;
        public string LastFeedbackText => lastFeedbackText;
        public UnreadableSourceBannerViewModel Banner => banner;

        public void ApplyCurrentState()
        {
            ThrowIfDisposed();
            ApplyFeedState(coordinator.CurrentState);
            RaiseStateChanged();
        }

        public void SetFilterCriteria(HealthHubFilterCriteria? criteria)
        {
            ThrowIfDisposed();
            feed.SetCriteria(criteria);
        }

        public void ApplyFilterState(string? modeToken, string? projectKey)
        {
            ThrowIfDisposed();
            var next = new HealthHubFilterCriteria
            {
                Mode = HealthHubFilterCriteria.ParseStateToken(modeToken),
                ProjectKey = (projectKey ?? string.Empty).Trim(),
            };
            feed.SetCriteria(next);
        }

        public void RefreshView()
        {
            ThrowIfDisposed();
            HealthHubFeedState state = coordinator.ForceRefresh(clock());
            ApplyFeedState(state);
            SetFeedback("Health Hub snapshot refreshed.");
            RaiseStateChanged();
        }

        public async Task<DailyWatchRefreshResult> RunDailyWatchNowAsync(CancellationToken ct = default)
        {
            ThrowIfDisposed();
            CancellationTokenSource linkedCts;
            lock (cancelGate)
            {
                if (activeRefreshCts != null || actionBridge.IsDailyWatchRunning)
                {
                    return new DailyWatchRefreshResult
                    {
                        Executed = false,
                        AlreadyRunning = true,
                        Success = false,
                        Summary = "Daily Watch refresh is already running.",
                        StartedAt = clock(),
                        FinishedAt = clock(),
                    };
                }

                linkedCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                activeRefreshCts = linkedCts;
                isDailyWatchRunning = true;
                runningStatusText = "Running Daily Watch..";
            }

            RaiseStateChanged();

            try
            {
                var progress = new InlineProgress(update =>
                {
                    if (!string.IsNullOrWhiteSpace(update.Message))
                    {
                        runningStatusText = update.Message;
                        RaiseStateChanged();
                    }
                });

                DailyWatchRefreshResult result = await actionBridge
                    .RunDailyWatchNowAsync(progress, linkedCts.Token)
                    .ConfigureAwait(false);

                if (result.RefreshedState != null)
                {
                    ApplyFeedState(result.RefreshedState);
                }
                else
                {
                    ApplyFeedState(coordinator.CurrentState);
                }

                string feedback = !string.IsNullOrWhiteSpace(result.Summary)
                    ? result.Summary
                    : (result.Success ? "Daily Watch refresh completed." : "Daily Watch refresh ended with warnings.");
                SetFeedback(feedback);
                return result;
            }
            finally
            {
                lock (cancelGate)
                {
                    if (ReferenceEquals(activeRefreshCts, linkedCts))
                    {
                        activeRefreshCts = null;
                    }

                    isDailyWatchRunning = false;
                    runningStatusText = string.Empty;
                }

                linkedCts.Dispose();
                RaiseStateChanged();
            }
        }

        public void CancelDailyWatchRefresh()
        {
            CancellationTokenSource? toCancel;
            lock (cancelGate)
            {
                toCancel = activeRefreshCts;
            }

            if (toCancel != null && !toCancel.IsCancellationRequested)
            {
                runningStatusText = "Cancelling Daily Watch..";
                RaiseStateChanged();
                try
                {
                    toCancel.Cancel();
                }
                catch (ObjectDisposedException)
                {
                    // Refresh completed concurrently.
                }
            }
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0)
            {
                return;
            }

            CancelDailyWatchRefresh();
            coordinator.SnapshotChanged -= OnCoordinatorSnapshotChanged;
            actionBridge.DailyWatchProgressChanged -= OnDailyWatchProgressChanged;
            feed.FilterCriteriaChanged -= OnFeedFilterCriteriaChanged;
            matrix.ActionCompleted -= OnMatrixActionCompleted;
            feed.ActionCompleted -= OnFeedActionCompleted;
        }

        private void OnCoordinatorSnapshotChanged(object? sender, HealthHubSnapshotChangedEventArgs e)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            ApplyFeedState(e.State);
            RaiseStateChanged();
        }

        private void OnDailyWatchProgressChanged(object? sender, DailyWatchRunProgress e)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            if (string.Equals(e.Phase, "completed", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(e.Phase, "cancelled", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(e.Phase, "failed", StringComparison.OrdinalIgnoreCase))
            {
                runningStatusText = string.Empty;
                if (!string.IsNullOrWhiteSpace(e.Message))
                {
                    SetFeedback(e.Message);
                }
            }
            else if (!string.IsNullOrWhiteSpace(e.Message))
            {
                runningStatusText = e.Message;
            }

            RaiseStateChanged();
        }

        private void OnFeedFilterCriteriaChanged(object? sender, HealthHubFilterCriteria nextCriteria)
        {
            matrix.UpdateRows(feed.FilteredView.VisibleNightlyRows);
            FilterCriteriaChanged?.Invoke(this, nextCriteria);
            RaiseStateChanged();
        }

        private void OnMatrixActionCompleted(object? sender, NightlyMatrixActionEventArgs e)
        {
            if (!string.IsNullOrWhiteSpace(e.Message))
            {
                SetFeedback(e.Message);
                RaiseStateChanged();
            }
        }

        private void OnFeedActionCompleted(object? sender, DailyWatchFeedActionEventArgs e)
        {
            if (!string.IsNullOrWhiteSpace(e.Message))
            {
                SetFeedback(e.Message);
                RaiseStateChanged();
            }
        }

        private void ApplyFeedState(HealthHubFeedState state)
        {
            HealthHubSnapshot snapshot = state.Snapshot ?? new HealthHubSnapshot();
            HealthSnoozeState snooze = state.SnoozeState ?? HealthSnoozeState.Empty;
            DateTimeOffset evaluatedAt = state.UpdatedAt != default ? state.UpdatedAt : clock();

            feed.UpdateState(snapshot, snooze, evaluatedAt);
            matrix.UpdateRows(feed.FilteredView.VisibleNightlyRows);

            banner = feed.Banner;
            HealthBadgeSummary badge = state.Badge ?? feed.FilteredView.Badge;
            primaryActionableCount = badge.PrimaryActionableCount;
            actionableBadgeTone = HealthHubThemeAdapter.ForActionableBadge(badge.HasPrimaryActionable, snapshot.HasUnreadableSources);

            if (badge.PrimaryActionableCount > 0)
            {
                actionableSummaryText = string.Format(
                    CultureInfo.InvariantCulture,
                    "{0} actionable",
                    badge.PrimaryActionableCount);
            }
            else if (snapshot.HasUnreadableSources)
            {
                actionableSummaryText = string.Format(
                    CultureInfo.InvariantCulture,
                    "0 actionable ({0} gap)",
                    snapshot.UnreadableSources.Count);
            }
            else
            {
                actionableSummaryText = "0 actionable";
            }

            DailyWatchFreshness freshness = snapshot.Freshness ?? new DailyWatchFreshness();
            if (freshness.FinishedAt.HasValue)
            {
                lastCheckedText = "Last checked: " + HealthFileIo.FormatLocalStamp(freshness.FinishedAt.Value);
            }
            else if (state.Sequence > 0 && state.UpdatedAt != default)
            {
                lastCheckedText = "Loaded: " + HealthFileIo.FormatLocalStamp(state.UpdatedAt);
            }
            else
            {
                lastCheckedText = "Not checked yet";
            }
        }

        private void SetFeedback(string message)
        {
            lastFeedbackText = message ?? string.Empty;
            if (lastFeedbackText.Length > 0)
            {
                StatusFeedbackRaised?.Invoke(this, lastFeedbackText);
            }
        }

        private void RaiseStateChanged()
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        private void ThrowIfDisposed()
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                throw new ObjectDisposedException(nameof(HealthHubViewController));
            }
        }

        private sealed class InlineProgress : IProgress<DailyWatchRunProgress>
        {
            private readonly Action<DailyWatchRunProgress> handler;

            public InlineProgress(Action<DailyWatchRunProgress> handler)
            {
                this.handler = handler;
            }

            public void Report(DailyWatchRunProgress value) => handler(value);
        }
    }

#if !PQSHELL_HEALTH_CORE_ONLY
    internal sealed class HealthHubHeaderElement : FrameworkElement
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly HealthHubViewController controller;

        public HealthHubHeaderElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            HealthHubViewController controller)
        {
            this.host = host;
            this.resolver = resolver;
            this.controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Portfolio Health Hub header");
            AutomationProperties.SetAutomationId(this, "pq.health.header");
        }

        /// <summary>The state of the resident ticket program; empty until asked.</summary>
        public string ProgramLine { get; set; } = string.Empty;

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 640.0 : availableSize.Width;
            int rows = 1;
            if (!string.IsNullOrWhiteSpace(controller.RunningStatusText) || !string.IsNullOrWhiteSpace(controller.LastFeedbackText))
            {
                rows = 2;
            }
            if (ProgramLine.Length > 0) rows++;

            double height = m.Gap * 2 + rows * Math.Max(20.0, m.LineHeight + 2.0);
            return new Size(width, height);
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 4 || height <= 4)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            Brush? textPrimary = resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = resolver.ResolveBrush(this, "TextMuted");
            Brush? infoInk = resolver.ResolveBrush(this, "InfoInk");

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface titleFace = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface body = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            double rowH = Math.Max(20.0, m.LineHeight + 2.0);
            double x = m.Gutter;
            double y = m.Gap;

            var titleFt = new FormattedText(controller.HeaderTitle, host.UiCulture, FlowDirection.LeftToRight, titleFace, m.TitleTextSize, textPrimary, ppd);
            dc.DrawText(titleFt, new Point(x, y + (rowH - titleFt.Height) / 2.0));
            x += titleFt.Width + m.Gutter;

            // Actionable count badge pill with non-color label.
            HealthHubTone badgeTone = controller.ActionableBadgeTone;
            Brush? pillFill = resolver.ResolveBrush(this, badgeTone.FillRole);
            Brush? pillInk = resolver.ResolveBrush(this, badgeTone.InkRole);
            Pen? pillBorder = resolver.CreatePen(this, badgeTone.BorderRole, m.BorderThickness);
            string badgeText = string.Concat(badgeTone.Badge, " ", controller.ActionableSummaryText);
            var badgeFt = new FormattedText(badgeText, host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, pillInk, ppd);
            double pillH = Math.Max(18.0, m.SmallTextSize + 6.0);
            double pillW = badgeFt.Width + m.Gap * 2;
            double pillY = y + (rowH - pillH) / 2.0;
            dc.DrawRoundedRectangle(pillFill, pillBorder, new Rect(x, pillY, pillW, pillH), m.CornerRadius, m.CornerRadius);
            dc.DrawText(badgeFt, new Point(x + m.Gap, pillY + (pillH - badgeFt.Height) / 2.0));
            x += pillW + m.Gutter;

            if (x < width - 80)
            {
                var checkedFt = new FormattedText(controller.LastCheckedText, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                {
                    MaxTextWidth = Math.Max(20.0, width - x - m.Gutter),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis,
                };
                dc.DrawText(checkedFt, new Point(x, y + (rowH - checkedFt.Height) / 2.0));
            }

            string statusLine = !string.IsNullOrWhiteSpace(controller.RunningStatusText)
                ? "[RUNNING] " + controller.RunningStatusText
                : controller.LastFeedbackText;
            if (!string.IsNullOrWhiteSpace(statusLine))
            {
                y += rowH;
                Brush? statusBrush = !string.IsNullOrWhiteSpace(controller.RunningStatusText) ? infoInk : textMuted;
                var stFt = new FormattedText(statusLine, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, statusBrush, ppd)
                {
                    MaxTextWidth = Math.Max(20.0, width - m.Gutter * 2),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis,
                };
                dc.DrawText(stFt, new Point(m.Gutter, y + (rowH - stFt.Height) / 2.0));
            }

            if (ProgramLine.Length > 0)
            {
                y += rowH;
                var programFt = new FormattedText(ProgramLine, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                {
                    MaxTextWidth = Math.Max(20.0, width - m.Gutter * 2),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis,
                };
                dc.DrawText(programFt, new Point(m.Gutter, y + (rowH - programFt.Height) / 2.0));
            }
        }
    }

    /// <summary>Composite WPF + Sza.UiKit 0.19.1 Portfolio Health Hub view.</summary>
    public sealed class HealthHubView : DockPanel, IDisposable
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly HealthHubViewController controller;
        private readonly Action<HealthHubFilterCriteria>? onFilterCriteriaChanged;
        private readonly HealthHubHeaderElement headerElement;
        private readonly KitCommandBar headerCommands;
        private readonly UnreadableSourceBannerElement sharedBanner;
        private readonly NightlyMatrixControl matrixControl;
        private readonly DailyWatchFeedControl feedControl;
        private bool disposed;

        public HealthHubView(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            HealthHubCoordinator coordinator,
            HealthActionBridgeService actionBridge,
            HealthHubFilterCriteria? initialCriteria = null,
            Action<HealthHubFilterCriteria>? onFilterCriteriaChanged = null,
            Action<string>? copyToClipboard = null)
        {
            this.host = host ?? throw new ArgumentNullException(nameof(host));
            this.resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            this.onFilterCriteriaChanged = onFilterCriteriaChanged;

            Action<string> safeCopy = copyToClipboard ?? DefaultCopyToClipboard;
            controller = new HealthHubViewController(
                coordinator,
                actionBridge,
                initialCriteria,
                safeCopy);

            LastChildFill = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Portfolio Health Hub view");
            AutomationProperties.SetAutomationId(this, "pq.health.hub");

            headerElement = new HealthHubHeaderElement(this.host, this.resolver, controller);

            Action? refreshProgramLine = null;
            var commands = new[]
            {
                new KitCommand("health.hub.run-watch", "Run Daily Watch Now", async ctx =>
                {
                    _ = await controller.RunDailyWatchNowAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.play",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    LiveCaption = () => controller.IsDailyWatchRunning ? "Running Daily Watch.." : "Run Daily Watch Now",
                    CanRun = _ => !controller.IsDailyWatchRunning,
                    Description = "Run a read-only Daily Watch refresh and reload the hub live on completion.",
                },
                new KitCommand("health.hub.refresh", "Refresh View", ctx =>
                {
                    controller.RefreshView();
                    refreshProgramLine?.Invoke();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    CanRun = _ => !controller.IsDailyWatchRunning,
                    Description = "Reload canonical nightly, Daily Watch, outreach, and snooze files.",
                },
                new KitCommand("health.hub.cancel-watch", "Cancel Watch", ctx =>
                {
                    controller.CancelDailyWatchRefresh();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.close",
                    Place = CommandPlace.Bar,
                    Visible = () => controller.IsDailyWatchRunning,
                    Description = "Cancel the active Daily Watch refresh.",
                },
            };

            headerCommands = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true,
            };
            AutomationProperties.SetName(headerCommands, "Health Hub actions");
            AutomationProperties.SetAutomationId(headerCommands, "pq.health.header.commands");

            var headerDock = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(headerCommands, Dock.Right);
            headerDock.Children.Add(headerCommands);
            headerDock.Children.Add(headerElement);

            var headerSurface = new KitBarSurface(hairlineAtTop: false) { Child = headerDock };
            DockPanel.SetDock(headerSurface, Dock.Top);
            Children.Add(headerSurface);

            void ShowProgramLine() => _ = System.Threading.Tasks.Task.Run(PQShell.Modern.Data.TicketLedgerSource.DescribeProgram)
                .ContinueWith(t => Dispatcher.BeginInvoke(new Action(() =>
                {
                    headerElement.ProgramLine = t.IsCompletedSuccessfully ? t.Result : "Ticket program: state unknown";
                    headerElement.InvalidateMeasure();
                    headerElement.InvalidateVisual();
                })), System.Threading.Tasks.TaskScheduler.Default);
            refreshProgramLine = ShowProgramLine;
            Loaded += (_, _) => ShowProgramLine();

            sharedBanner = new UnreadableSourceBannerElement(this.host, this.resolver);
            DockPanel.SetDock(sharedBanner, Dock.Top);
            Children.Add(sharedBanner);

            matrixControl = new NightlyMatrixControl(this.host, this.resolver, controller.Matrix);
            feedControl = new DailyWatchFeedControl(this.host, this.resolver, controller.Feed, showUnreadableBanner: false);

            var bodyGrid = new Grid();
            bodyGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(0.40, GridUnitType.Star), MinHeight = 140 });
            bodyGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(0.60, GridUnitType.Star), MinHeight = 180 });
            Grid.SetRow(matrixControl, 0);
            Grid.SetRow(feedControl, 1);
            bodyGrid.Children.Add(matrixControl);
            bodyGrid.Children.Add(feedControl);
            Children.Add(bodyGrid);

            controller.StateChanged += OnControllerStateChanged;
            controller.FilterCriteriaChanged += OnFilterCriteriaChanged;
            this.resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
            SyncView();
        }

        public HealthHubViewController Controller => controller;
        public NightlyMatrixControl MatrixControl => matrixControl;
        public DailyWatchFeedControl FeedControl => feedControl;

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncView);
        }

        private void OnFilterCriteriaChanged(object? sender, HealthHubFilterCriteria criteria)
        {
            onFilterCriteriaChanged?.Invoke(criteria);
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                headerElement.InvalidateMeasure();
                headerElement.InvalidateVisual();
                sharedBanner.InvalidateMeasure();
                sharedBanner.InvalidateVisual();
            });
        }

        private void SyncView()
        {
            headerElement.InvalidateMeasure();
            headerElement.InvalidateVisual();
            sharedBanner.Update(controller.Banner);
            headerCommands.Refresh();
        }

        private void RunOnUi(Action action)
        {
            if (disposed)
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

        private static void DefaultCopyToClipboard(string text)
        {
            try
            {
                Clipboard.SetText(text);
            }
            catch (ExternalException)
            {
                // Clipboard temporarily held by another process.
            }
        }

        public void Dispose()
        {
            if (disposed)
            {
                return;
            }

            disposed = true;
            controller.StateChanged -= OnControllerStateChanged;
            controller.FilterCriteriaChanged -= OnFilterCriteriaChanged;
            resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
            matrixControl.Dispose();
            feedControl.Dispose();
            controller.Dispose();
        }
    }
#endif
}
