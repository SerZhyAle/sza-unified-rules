#nullable enable
// CANONR-1052 (child 4/5 of CANONR-0940): top summary strip showing Shared Resource Tokens
// (Build/Emulator/Stage held/cap with active holder tooltips), explicit stale-lease counter badge
// with one-click Sweep Stale, passive Refresh, and global Rest All Idle Targets.
// Zero hardcoded hex colors, zero raw WPF control instantiations, zero WinForms, zero network APIs.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
#if !PQSHELL_LAB_CORE_ONLY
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

namespace PQShell.Modern.Lab
{
    /// <summary>Event raised when a resource-strip action completes.</summary>
    public sealed class LabResourceStripActionEventArgs : EventArgs
    {
        public LabResourceStripActionEventArgs(string actionName, bool succeeded, string message)
        {
            ActionName = actionName ?? string.Empty;
            Succeeded = succeeded;
            Message = message ?? string.Empty;
        }

        public string ActionName { get; }
        public bool Succeeded { get; }
        public string Message { get; }
    }

    /// <summary>View-model for one shared resource token pool chip in the top strip.</summary>
    public sealed class LabTokenChipViewModel
    {
        public string Token { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string DisplayLabel { get; init; } = string.Empty;
        public int HeldCount { get; init; }
        public int Capacity { get; init; }
        public int StaleCount { get; init; }
        public LabResourcePressureLevel Pressure { get; init; } = LabResourcePressureLevel.Unconfigured;
        public LabTone Tone { get; init; } = LabThemeAdapter.ForResourcePressure(LabResourcePressureLevel.Unconfigured);
        public string TooltipText { get; init; } = string.Empty;
        public IReadOnlyList<LabResourceTokenHolder> Holders { get; init; } = Array.Empty<LabResourceTokenHolder>();
    }

    /// <summary>Immutable state snapshot rendered by the resource summary strip.</summary>
    public sealed class LabResourceStripState
    {
        public static readonly LabResourceStripState Empty = new LabResourceStripState();

        public IReadOnlyList<LabTokenChipViewModel> TokenChips { get; init; } = Array.Empty<LabTokenChipViewModel>();
        public int StaleLeaseCount { get; init; }
        public string StaleBadgeText { get; init; } = "[OK] 0 stale";
        public LabTone StaleTone { get; init; } = LabThemeAdapter.ForStaleCounter(0);
        public string StaleTooltipText { get; init; } = "No stale device leases detected.";
        public string SweepButtonCaption { get; init; } = "Sweep Stale";
        public bool CanSweepStale { get; init; }
        public bool CanRestIdle { get; init; } = true;
        public bool IsBusy { get; init; }
        public string BusyStatusText { get; init; } = string.Empty;
        public string LastFeedbackText { get; init; } = string.Empty;
        public string LastUpdatedText { get; init; } = "Not refreshed yet";
    }

    /// <summary>
    /// Pure-.NET controller for the Lab Control Center top resource strip.
    /// Keeps stale-lease cleanup strictly explicit (never auto-sweeps on refresh).
    /// </summary>
    public sealed class LabResourceStripController : IDisposable
    {
        private static readonly string[] CanonicalTokenOrder = { "build", "emulator", "stage" };

        private readonly ILabManagerFeed feed;
        private readonly object gate = new object();

        private LabResourceStripState state = LabResourceStripState.Empty;
        private bool isBusy;
        private string busyStatusText = string.Empty;
        private string lastFeedbackText = string.Empty;
        private LabInventorySnapshot latestSnapshot = new LabInventorySnapshot();
        private int disposed;

        public LabResourceStripController(ILabManagerFeed feed)
        {
            this.feed = feed ?? throw new ArgumentNullException(nameof(feed));
            this.feed.SnapshotUpdated += OnFeedSnapshotUpdated;
            ApplySnapshot(this.feed.LatestSnapshot, raiseEvent: false);
        }

        public event EventHandler? StateChanged;
        public event EventHandler<LabResourceStripActionEventArgs>? ActionCompleted;

        public LabResourceStripState State
        {
            get
            {
                lock (gate)
                {
                    return state;
                }
            }
        }

        public void UpdateFromSnapshot(LabInventorySnapshot? snapshot)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            ApplySnapshot(snapshot ?? new LabInventorySnapshot(), raiseEvent: true);
        }

        public LabInventorySnapshot RefreshPassive()
        {
            ThrowIfDisposed();
            LabInventorySnapshot refreshed = feed.RefreshNow();
            lock (gate)
            {
                lastFeedbackText = "Lab inventory refreshed (passive, no sleeping stages woken).";
            }

            ApplySnapshot(refreshed, raiseEvent: true);
            RaiseActionCompleted("refresh", true, "Lab inventory refreshed (passive, no sleeping stages woken).");
            return refreshed;
        }

        public async Task<LabSweepStaleResult> SweepStaleAsync(CancellationToken ct = default)
        {
            ThrowIfDisposed();
            SetBusy(true, "Sweeping stale leases..");
            try
            {
                LabSweepStaleResult result = await feed.SweepStaleLeasesAsync(ct).ConfigureAwait(false);
                string message = !string.IsNullOrWhiteSpace(result.Message)
                    ? result.Message
                    : (result.Ok
                        ? string.Format(CultureInfo.InvariantCulture, "Swept {0} stale lease(s).", result.SweptCount)
                        : "Could not sweep stale leases.");

                lock (gate)
                {
                    lastFeedbackText = message;
                }

                ApplySnapshot(feed.LatestSnapshot, raiseEvent: false);
                RaiseActionCompleted("sweep-stale", result.Ok, message);
                return result;
            }
            finally
            {
                SetBusy(false, string.Empty);
            }
        }

        public async Task<LabRestAllResult> RestAllIdleTargetsAsync(CancellationToken ct = default)
        {
            ThrowIfDisposed();
            SetBusy(true, "Resting idle targets..");
            try
            {
                LabRestAllResult result = await feed.RestAllIdleTargetsAsync(ct).ConfigureAwait(false);
                string message = !string.IsNullOrWhiteSpace(result.Message)
                    ? result.Message
                    : (result.Ok ? "Idle targets rested." : "Could not rest idle targets.");

                lock (gate)
                {
                    lastFeedbackText = message;
                }

                ApplySnapshot(feed.LatestSnapshot, raiseEvent: false);
                RaiseActionCompleted("rest-idle", result.Ok, message);
                return result;
            }
            finally
            {
                SetBusy(false, string.Empty);
            }
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0)
            {
                return;
            }

            feed.SnapshotUpdated -= OnFeedSnapshotUpdated;
        }

        private void OnFeedSnapshotUpdated(object? sender, LabSnapshotUpdatedEventArgs e)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            ApplySnapshot(e.Snapshot, raiseEvent: true);
        }

        private void SetBusy(bool busy, string statusText)
        {
            lock (gate)
            {
                isBusy = busy;
                busyStatusText = statusText ?? string.Empty;
                state = BuildStateLocked(latestSnapshot);
            }

            RaiseStateChanged();
        }

        private void ApplySnapshot(LabInventorySnapshot snapshot, bool raiseEvent)
        {
            lock (gate)
            {
                latestSnapshot = snapshot;
                state = BuildStateLocked(snapshot);
            }

            if (raiseEvent)
            {
                RaiseStateChanged();
            }
        }

        private LabResourceStripState BuildStateLocked(LabInventorySnapshot snapshot)
        {
            var tokenMap = new Dictionary<string, LabResourceTokenSummary>(StringComparer.OrdinalIgnoreCase);
            foreach (LabResourceTokenSummary summary in snapshot.Tokens)
            {
                if (!string.IsNullOrWhiteSpace(summary.Token))
                {
                    tokenMap[summary.Token] = summary;
                }
            }

            var chips = new List<LabTokenChipViewModel>(CanonicalTokenOrder.Length);
            foreach (string key in CanonicalTokenOrder)
            {
                tokenMap.TryGetValue(key, out LabResourceTokenSummary? summary);
                chips.Add(BuildTokenChip(key, summary));
            }

            foreach (LabResourceTokenSummary extra in snapshot.Tokens)
            {
                if (string.IsNullOrWhiteSpace(extra.Token))
                {
                    continue;
                }

                if (!CanonicalTokenOrder.Contains(extra.Token, StringComparer.OrdinalIgnoreCase))
                {
                    chips.Add(BuildTokenChip(extra.Token, extra));
                }
            }

            int staleCount = snapshot.StaleLeaseCount;
            LabTone staleTone = LabThemeAdapter.ForStaleCounter(staleCount);
            string staleBadgeText = staleCount > 0
                ? string.Format(CultureInfo.InvariantCulture, "{0} {1} stale", staleTone.Badge, staleCount)
                : string.Format(CultureInfo.InvariantCulture, "{0} 0 stale", staleTone.Badge);

            string sweepCaption = staleCount > 0
                ? string.Format(CultureInfo.InvariantCulture, "Sweep Stale ({0})", staleCount)
                : "Sweep Stale";

            string updatedText = snapshot.CapturedAt != default
                ? "Updated: " + snapshot.CapturedAt.ToLocalTime().ToString("HH:mm:ss", CultureInfo.InvariantCulture)
                : "Not refreshed yet";

            return new LabResourceStripState
            {
                TokenChips = chips.ToArray(),
                StaleLeaseCount = staleCount,
                StaleBadgeText = staleBadgeText,
                StaleTone = staleTone,
                StaleTooltipText = BuildStaleTooltip(snapshot.StaleLeases),
                SweepButtonCaption = sweepCaption,
                CanSweepStale = !isBusy && staleCount > 0,
                CanRestIdle = !isBusy,
                IsBusy = isBusy,
                BusyStatusText = busyStatusText,
                LastFeedbackText = lastFeedbackText,
                LastUpdatedText = updatedText,
            };
        }

        private static LabTokenChipViewModel BuildTokenChip(string tokenKey, LabResourceTokenSummary? summary)
        {
            string title = LabThemeAdapter.TokenTitle(tokenKey);
            int held = summary?.HeldCount ?? 0;
            int cap = summary?.Capacity ?? 0;
            int stale = summary?.StaleCount ?? 0;
            IReadOnlyList<LabResourceTokenHolder> holders = summary?.Holders ?? Array.Empty<LabResourceTokenHolder>();
            LabResourcePressureLevel pressure = LabThemeAdapter.ComputeResourcePressure(held, cap, stale);
            LabTone tone = LabThemeAdapter.ForResourcePressure(pressure);

            string label = stale > 0
                ? string.Format(CultureInfo.InvariantCulture, "{0} {1} {2}/{3} ({4} stale)", tone.Badge, title, held, cap, stale)
                : string.Format(CultureInfo.InvariantCulture, "{0} {1} {2}/{3}", tone.Badge, title, held, cap);

            return new LabTokenChipViewModel
            {
                Token = tokenKey,
                Title = title,
                DisplayLabel = label,
                HeldCount = held,
                Capacity = cap,
                StaleCount = stale,
                Pressure = pressure,
                Tone = tone,
                TooltipText = BuildTokenTooltip(title, held, cap, stale, summary, holders),
                Holders = holders,
            };
        }

        private static string BuildTokenTooltip(
            string title,
            int held,
            int cap,
            int stale,
            LabResourceTokenSummary? summary,
            IReadOnlyList<LabResourceTokenHolder> holders)
        {
            var sb = new StringBuilder();
            sb.AppendFormat(CultureInfo.InvariantCulture, "{0} slots: {1}/{2}", title, held, cap);
            if (summary != null && (summary.LiveTokenFileCount > 0 || summary.LiveLeaseCount > 0))
            {
                sb.AppendFormat(
                    CultureInfo.InvariantCulture,
                    " (token files: {0}, active leases: {1})",
                    summary.LiveTokenFileCount,
                    summary.LiveLeaseCount);
            }

            if (stale > 0)
            {
                sb.AppendFormat(CultureInfo.InvariantCulture, " | {0} stale token file(s)", stale);
            }

            if (holders.Count == 0)
            {
                sb.AppendLine();
                sb.Append("No active holders.");
                return sb.ToString();
            }

            int limit = Math.Min(holders.Count, 8);
            for (int i = 0; i < limit; i++)
            {
                LabResourceTokenHolder h = holders[i];
                sb.AppendLine();
                sb.Append("- ");
                string label = string.IsNullOrWhiteSpace(h.RepoKey) ? "unknown" : h.RepoKey;
                if (!string.IsNullOrWhiteSpace(h.TicketId))
                {
                    label += ":" + h.TicketId;
                }

                sb.Append(label);
                if (h.Pid > 0)
                {
                    sb.AppendFormat(CultureInfo.InvariantCulture, " (PID {0})", h.Pid);
                }

                if (!string.IsNullOrWhiteSpace(h.PassId))
                {
                    sb.Append(" [").Append(h.PassId).Append(']');
                }

                if (h.IsStale)
                {
                    sb.Append(" [STALE]");
                }
            }

            if (holders.Count > limit)
            {
                sb.AppendLine();
                sb.AppendFormat(CultureInfo.InvariantCulture, ".. and {0} more holder(s).", holders.Count - limit);
            }

            return sb.ToString();
        }

        private static string BuildStaleTooltip(IReadOnlyList<LabLeaseInfo> staleLeases)
        {
            if (staleLeases.Count == 0)
            {
                return "No stale device leases detected.";
            }

            var sb = new StringBuilder();
            sb.AppendFormat(CultureInfo.InvariantCulture, "{0} stale lease(s) awaiting manual Sweep Stale:", staleLeases.Count);
            int limit = Math.Min(staleLeases.Count, 6);
            for (int i = 0; i < limit; i++)
            {
                LabLeaseInfo lease = staleLeases[i];
                sb.AppendLine();
                sb.Append("- ").Append(lease.Key).Append(": ").Append(LabThemeAdapter.FormatLeaseSummary(lease));
            }

            if (staleLeases.Count > limit)
            {
                sb.AppendLine();
                sb.AppendFormat(CultureInfo.InvariantCulture, ".. and {0} more stale lease(s).", staleLeases.Count - limit);
            }

            return sb.ToString();
        }

        private void RaiseStateChanged()
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        private void RaiseActionCompleted(string actionName, bool succeeded, string message)
        {
            ActionCompleted?.Invoke(this, new LabResourceStripActionEventArgs(actionName, succeeded, message));
        }

        private void ThrowIfDisposed()
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                throw new ObjectDisposedException(nameof(LabResourceStripController));
            }
        }
    }

#if !PQSHELL_LAB_CORE_ONLY
    internal sealed class LabResourceStripStatusElement : FrameworkElement
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private LabResourceStripState model = LabResourceStripState.Empty;

        public LabResourceStripStatusElement(PqKitHost host, RichSurfacePaletteResolver resolver)
        {
            this.host = host;
            this.resolver = resolver;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Lab resource strip status");
            AutomationProperties.SetAutomationId(this, "pq.lab.resource-strip.status");
        }

        public void Update(LabResourceStripState nextModel)
        {
            model = nextModel ?? LabResourceStripState.Empty;
            InvalidateMeasure();
            InvalidateVisual();
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 480.0 : availableSize.Width;
            double height = Math.Max(18.0, m.SmallTextSize + 8.0);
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
            string statusText = model.IsBusy && !string.IsNullOrWhiteSpace(model.BusyStatusText)
                ? "[RUNNING] " + model.BusyStatusText
                : (!string.IsNullOrWhiteSpace(model.LastFeedbackText)
                    ? model.LastFeedbackText + " | " + model.LastUpdatedText
                    : model.LastUpdatedText);

            string role = model.IsBusy ? "InfoInk" : "TextMuted";
            Brush? brush = resolver.ResolveBrush(this, role);
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var face = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            var ft = new FormattedText(statusText, host.UiCulture, FlowDirection.LeftToRight, face, m.SmallTextSize, brush, ppd)
            {
                MaxTextWidth = Math.Max(20.0, width - m.Gutter * 2),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(ft, new Point(m.Gutter, Math.Max(0, (height - ft.Height) / 2.0)));
        }
    }

    /// <summary>WPF + Sza.UiKit 0.19.1 top summary strip for Shared Resource Tokens and global actions.</summary>
    public sealed class LabResourceStripControl : DockPanel, IDisposable
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly ILabManagerFeed? feed;
        private readonly LabResourceStripController controller;
        private readonly bool ownsController;
        private readonly Func<bool>? isPreviewVisible;
        private readonly Action? onTogglePreview;
        private readonly KitChipStrip tokenChipStrip;
        private readonly KitCommandBar commandBar;
        private readonly LabResourceStripStatusElement statusElement;
        private bool disposed;

        public LabResourceStripControl(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            ILabManagerFeed feed,
            Func<bool>? isPreviewVisible = null,
            Action? onTogglePreview = null,
            LabResourceStripController? controller = null)
        {
            this.host = host ?? throw new ArgumentNullException(nameof(host));
            this.resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            this.feed = feed;
            this.isPreviewVisible = isPreviewVisible;
            this.onTogglePreview = onTogglePreview;

            if (controller != null)
            {
                this.controller = controller;
                ownsController = false;
            }
            else
            {
                this.controller = new LabResourceStripController(feed);
                ownsController = true;
            }

            LastChildFill = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Shared resource tokens and lab actions");
            AutomationProperties.SetAutomationId(this, "pq.lab.resource-strip");

            tokenChipStrip = new KitChipStrip(BuildChips);
            AutomationProperties.SetName(tokenChipStrip, "Shared resource token counters");
            AutomationProperties.SetAutomationId(tokenChipStrip, "pq.lab.resource-strip.chips");

            var commands = new List<KitCommand>
            {
                new KitCommand("lab.strip.sweep-stale", "Sweep Stale", async ctx =>
                {
                    _ = await this.controller.SweepStaleAsync().ConfigureAwait(true);
                })
                {
                    Glyph = LabThemeAdapter.GlyphSweep,
                    Place = CommandPlace.Bar,
                    LiveCaption = () => this.controller.State.SweepButtonCaption,
                    CanRun = _ => this.controller.State.CanSweepStale,
                    DisabledReason = _ => this.controller.State.IsBusy
                        ? "Another global lab action is running."
                        : "No stale device leases to sweep.",
                    Description = "Clean up stale device leases via device-lease.ps1 -Verb Sweep -Json.",
                },
                new KitCommand("lab.strip.refresh", "Refresh", ctx =>
                {
                    _ = this.controller.RefreshPassive();
                    if (this.feed is LabCoordinator coord)
                    {
                        coord.TriggerAndroidRefreshBackground();
                    }
                    return Task.CompletedTask;
                })
                {
                    Glyph = LabThemeAdapter.GlyphRefresh,
                    Place = CommandPlace.Bar,
                    CanRun = _ => !this.controller.State.IsBusy,
                    Description = "Passive refresh of lab inventory without waking sleeping stages.",
                },
                new KitCommand("lab.strip.rest-idle", "Rest All Idle Targets", async ctx =>
                {
                    _ = await this.controller.RestAllIdleTargetsAsync().ConfigureAwait(true);
                })
                {
                    Glyph = LabThemeAdapter.GlyphSleep,
                    Place = CommandPlace.Bar,
                    CanRun = _ => this.controller.State.CanRestIdle,
                    Description = "Save unleased virtual stages to reclaim PC memory while skipping leased targets.",
                },
            };

            if (this.onTogglePreview != null)
            {
                commands.Add(new KitCommand("lab.strip.toggle-preview", "Preview", ctx =>
                {
                    this.onTogglePreview();
                    return Task.CompletedTask;
                })
                {
                    Glyph = LabThemeAdapter.GlyphPreview,
                    Place = CommandPlace.Bar,
                    LiveCaption = () => this.isPreviewVisible?.Invoke() == true ? "Hide Preview" : "Show Preview",
                    Checked = () => this.isPreviewVisible?.Invoke() == true,
                    Description = "Show or collapse the live screenshot preview pane.",
                });
            }

            commandBar = new KitCommandBar(
                commands.ToArray(),
                () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true,
            };
            AutomationProperties.SetName(commandBar, "Lab strip actions");
            AutomationProperties.SetAutomationId(commandBar, "pq.lab.resource-strip.commands");

            statusElement = new LabResourceStripStatusElement(this.host, this.resolver);

            var topRow = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(commandBar, Dock.Right);
            topRow.Children.Add(commandBar);
            topRow.Children.Add(tokenChipStrip);

            var innerStack = new StackPanel { Orientation = Orientation.Vertical };
            innerStack.Children.Add(topRow);
            innerStack.Children.Add(statusElement);

            var surface = new KitBarSurface(hairlineAtTop: false) { Child = innerStack };
            Children.Add(surface);

            this.controller.StateChanged += OnControllerStateChanged;
            this.resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
            SyncView();
        }

        public LabResourceStripController Controller => controller;

        public void RefreshCommands()
        {
            commandBar.Refresh();
        }

        public void Dispose()
        {
            if (disposed)
            {
                return;
            }

            disposed = true;
            controller.StateChanged -= OnControllerStateChanged;
            resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
            if (ownsController)
            {
                controller.Dispose();
            }
        }

        private KitChip[] BuildChips()
        {
            LabResourceStripState current = controller.State;
            var chips = new List<KitChip>(current.TokenChips.Count + 1);
            foreach (LabTokenChipViewModel vm in current.TokenChips)
            {
                Tone chipTone = vm.Pressure switch
                {
                    LabResourcePressureLevel.AtCapacity => Tone.Danger,
                    LabResourcePressureLevel.High => Tone.Warning,
                    LabResourcePressureLevel.Normal => Tone.Info,
                    LabResourcePressureLevel.Idle => Tone.Ok,
                    _ => Tone.Neutral,
                };
                chips.Add(new KitChip("token-" + vm.Token, vm.DisplayLabel, vm.DisplayLabel)
                {
                    Tone = chipTone,
                    ToolTip = vm.TooltipText,
                });
            }

            Tone staleTone = current.StaleLeaseCount > 0 ? Tone.Warning : Tone.Neutral;
            chips.Add(new KitChip("stale-leases", current.StaleBadgeText, current.StaleBadgeText)
            {
                Tone = staleTone,
                ToolTip = current.StaleTooltipText,
            });

            return chips.ToArray();
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncView);
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                statusElement.InvalidateMeasure();
                statusElement.InvalidateVisual();
                tokenChipStrip.Refresh();
            });
        }

        private void SyncView()
        {
            tokenChipStrip.Refresh();
            statusElement.Update(controller.State);
            commandBar.Refresh();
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
    }
#endif
}
