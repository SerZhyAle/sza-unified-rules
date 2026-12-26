#nullable enable
// CANONR-1057 (child 4/5 of CANONR-0942): Cross-Model Audit toggle, queue filter & one-click
// "Re-queue Audit" view paired with Own-Program Adoption snapshot card.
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
    public sealed class CrossAuditAdoptionView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;
        private readonly KitCommandBar _commandBar;
        private readonly CrossAuditHeaderElement _headerElement;
        private readonly CrossAuditQueueListElement _queueList;
        private readonly KitEmptyState _queueEmptyState;
        private readonly OwnProgramsAdoptionCardElement _adoptionCard;
        private readonly KitSplit _split;
        private bool _disposed;

        public CrossAuditAdoptionView(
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
            AutomationProperties.SetName(this, "Cross-model audit and own-program adoption");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.audit-adoption");

            _commandBar = new KitCommandBar(BuildCommands(), () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_commandBar, "Cross-model audit controls");
            AutomationProperties.SetAutomationId(_commandBar, "pq.telemetry.audit.bar");

            var topBar = new KitBarSurface(hairlineAtTop: false) { Child = _commandBar };
            DockPanel.SetDock(topBar, Dock.Top);
            Children.Add(topBar);

            _headerElement = new CrossAuditHeaderElement(_host, _resolver, _coordinator);
            DockPanel.SetDock(_headerElement, Dock.Top);
            Children.Add(_headerElement);

            _queueEmptyState = new KitEmptyState
            {
                State = new EmptyState("No cross-model audit entries match this filter.")
                {
                    Detail = "Switch to All or refresh after qualified passes close."
                },
                Visibility = Visibility.Visible
            };
            AutomationProperties.SetAutomationId(_queueEmptyState, "pq.telemetry.audit.empty");

            _queueList = new CrossAuditQueueListElement(_host, _resolver, _coordinator)
            {
                Visibility = Visibility.Collapsed
            };
            _queueList.SelectionChanged += (_, _) => _commandBar.Refresh();

            var queueHost = new Grid();
            queueHost.Children.Add(_queueEmptyState);
            queueHost.Children.Add(_queueList);

            _adoptionCard = new OwnProgramsAdoptionCardElement(_host, _resolver, _coordinator);

            _split = new KitSplit
            {
                First = queueHost,
                Second = _adoptionCard,
                Ratio = 0.62,
                SecondVisible = true
            };
            Children.Add(_split);

            _coordinator.StateChanged += OnCoordinatorStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;

            SyncFromCoordinator();
        }

        private KitCommand[] BuildCommands()
        {
            return new[]
            {
                new KitCommand("telemetry.audit.toggle", "Cross-Model Audit: OFF", async ctx =>
                {
                    bool nextEnabled = !_coordinator.CrossAuditSnapshot.Config.Enabled;
                    _ = await _coordinator.SetCrossAuditEnabledAsync(nextEnabled).ConfigureAwait(true);
                })
                {
                    Glyph = "pq.health",
                    Place = CommandPlace.Bar,
                    Checked = () => _coordinator.CrossAuditSnapshot.Config.Enabled,
                    CanRun = _ => !_coordinator.IsMutatingCrossAudit,
                    LiveCaption = () => _coordinator.CrossAuditSnapshot.Config.Enabled
                        ? "Cross-Model Audit: ON"
                        : "Cross-Model Audit: OFF",
                    Description = "Toggle crossModelAudit.enabled in repos.json via pq cross-audit on|off."
                },
                BuildFilterCommand("telemetry.audit.filter.pending", "Pending", CrossAuditQueueFilter.Pending, () => _coordinator.CrossAuditSnapshot.PendingCount, startsGroup: true),
                BuildFilterCommand("telemetry.audit.filter.skipped", "Skipped", CrossAuditQueueFilter.Skipped, () => _coordinator.CrossAuditSnapshot.SkippedCount, startsGroup: false),
                BuildFilterCommand("telemetry.audit.filter.capped", "Capped", CrossAuditQueueFilter.Capped, () => _coordinator.CrossAuditSnapshot.CappedCount, startsGroup: false),
                BuildFilterCommand("telemetry.audit.filter.all", "All", CrossAuditQueueFilter.All, () => _coordinator.CrossAuditSnapshot.TotalCount, startsGroup: false),
                new KitCommand("telemetry.audit.requeue", "Re-queue Audit", async ctx =>
                {
                    CrossAuditEntry? selected = _queueList.SelectedEntry;
                    if (selected != null && selected.CanRequeue)
                    {
                        _ = await _coordinator.RequeueCrossAuditTicketAsync(selected.Repo, selected.Id).ConfigureAwait(true);
                    }
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    StartsGroup = true,
                    CanRun = _ => !_coordinator.IsMutatingCrossAudit && _queueList.SelectedEntry != null && _queueList.SelectedEntry.CanRequeue,
                    DisabledReason = _ => _coordinator.IsMutatingCrossAudit
                        ? "Another cross-audit command is running."
                        : "Select a ticket entry to re-queue.",
                    Description = "Manually re-queue the selected ticket via pq cross-audit <repo>:<id>."
                }
            };
        }

        private KitCommand BuildFilterCommand(
            string id,
            string label,
            CrossAuditQueueFilter filter,
            Func<int> countSelector,
            bool startsGroup)
        {
            return new KitCommand(id, label, ctx =>
            {
                _coordinator.SetAuditQueueFilter(filter);
                return Task.CompletedTask;
            })
            {
                Place = CommandPlace.Bar,
                StartsGroup = startsGroup,
                Checked = () => _coordinator.AuditQueueFilter == filter,
                LiveCaption = () => $"{label} ({countSelector()})",
                Description = $"Show {label.ToLowerInvariant()} cross-model audit entries."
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
                _headerElement.InvalidateVisual();
                _queueList.InvalidateVisual();
                _adoptionCard.InvalidateVisual();
            });
        }

        private void SyncFromCoordinator()
        {
            _queueList.ClampSelection();
            bool hasItems = _coordinator.FilteredAuditItems.Count > 0;
            _queueEmptyState.Visibility = hasItems ? Visibility.Collapsed : Visibility.Visible;
            _queueList.Visibility = hasItems ? Visibility.Visible : Visibility.Collapsed;

            _headerElement.InvalidateVisual();
            _queueList.InvalidateVisual();
            _adoptionCard.InvalidateVisual();
            _commandBar.Refresh();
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

    internal sealed class CrossAuditHeaderElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public CrossAuditHeaderElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host;
            _resolver = resolver;
            _coordinator = coordinator;
            ClipToBounds = true;
            Height = Math.Max(46.0, _resolver.BuildMetricsSnapshot().LineHeight * 2.5);
            AutomationProperties.SetName(this, "Cross-model audit configuration readout");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.audit.config");
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 20 || height <= 12)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            CrossAuditSnapshot snap = _coordinator.CrossAuditSnapshot;
            CrossAuditConfig cfg = snap.Config;
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;

            Brush? surface = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? accentInk = _resolver.ResolveBrush(this, "AccentInk");
            Brush? okBrush = _resolver.ResolveBrush(this, "Success");
            Brush? warnBrush = _resolver.ResolveBrush(this, "Warning");
            Pen? borderPen = _resolver.CreatePen(this, "Border", Math.Max(1.0, m.BorderThickness));

            dc.DrawRectangle(surface, borderPen, new Rect(0, 0, width, height));

            string pillText = cfg.Enabled ? "[AUDIT ON]" : "[AUDIT OFF]";
            Brush? pillBg = cfg.Enabled ? okBrush : warnBrush;
            FormattedText pillFt = MakeText(pillText, m.SmallTextSize, accentInk, FontWeights.SemiBold, ppd, 130.0);
            double pillH = Math.Max(22.0, pillFt.Height + 6.0);
            double pillW = pillFt.Width + 14.0;
            double pillY = (height - pillH) / 2.0;

            dc.DrawRoundedRectangle(pillBg, null, new Rect(m.Gutter, pillY, pillW, pillH), 3.0, 3.0);
            dc.DrawText(pillFt, new Point(m.Gutter + 7.0, pillY + (pillH - pillFt.Height) / 2.0));

            double tx = m.Gutter + pillW + m.Gap * 2;
            double avail = Math.Max(40.0, width - tx - m.Gutter);

            string line1 = $"minGrade: {cfg.MinGrade} | maxBounces: {cfg.MaxBounces} | checkFreeImplemented: {cfg.AuditCheckFreeImplemented} | sameProviderStronger: {cfg.AllowSameProviderStronger} | allowMetered: {cfg.AllowMetered}";
            string line2 = !string.IsNullOrEmpty(snap.Error)
                ? "Read error: " + snap.Error
                : $"Queue: Pending {snap.PendingCount}, Skipped {snap.SkippedCount} (noReviewer {snap.SkippedNoReviewerCount}, failed {snap.SkippedFailedCount}, reopened {snap.SkippedReopenedCount}), Capped {snap.CappedCount}, Passed {snap.PassedCount}, Bounced {snap.BouncedCount}";

            FormattedText l1 = MakeText(line1, m.SmallTextSize, textPrimary, FontWeights.SemiBold, ppd, avail);
            FormattedText l2 = MakeText(line2, m.SmallTextSize, !string.IsNullOrEmpty(snap.Error) ? warnBrush : textMuted, FontWeights.Normal, ppd, avail);

            double topY = Math.Max(4.0, (height - l1.Height - l2.Height - 2) / 2.0);
            dc.DrawText(l1, new Point(tx, topY));
            dc.DrawText(l2, new Point(tx, topY + l1.Height + 2));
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

    internal sealed class CrossAuditQueueListElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;
        private readonly List<(int Index, Rect Rect)> _requeueHitTargets = new List<(int, Rect)>();
        private double _scrollOffset;
        private int _selectedIndex = -1;

        public CrossAuditQueueListElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host;
            _resolver = resolver;
            _coordinator = coordinator;
            Focusable = true;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Cross-model audit queue");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.audit.queue");

            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0.0, _scrollOffset + (e.Delta > 0 ? -44.0 : 44.0));
                InvalidateVisual();
                e.Handled = true;
            };
            MouseLeftButtonDown += OnMouseDown;
            KeyDown += OnKeyDown;
        }

        public event EventHandler? SelectionChanged;

        public CrossAuditEntry? SelectedEntry
        {
            get
            {
                IReadOnlyList<CrossAuditEntry> items = _coordinator.FilteredAuditItems;
                return _selectedIndex >= 0 && _selectedIndex < items.Count ? items[_selectedIndex] : null;
            }
        }

        public void ClampSelection()
        {
            int count = _coordinator.FilteredAuditItems.Count;
            if (count == 0)
            {
                _selectedIndex = -1;
            }
            else if (_selectedIndex < 0)
            {
                _selectedIndex = 0;
            }
            else if (_selectedIndex >= count)
            {
                _selectedIndex = count - 1;
            }
        }

        protected override AutomationPeer OnCreateAutomationPeer()
        {
            return new CrossAuditQueueAutomationPeer(this, _coordinator);
        }

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            Point pos = e.GetPosition(this);

            // Check inline per-row "Re-queue Audit" hit rectangles first.
            for (int i = 0; i < _requeueHitTargets.Count; i++)
            {
                if (_requeueHitTargets[i].Rect.Contains(pos))
                {
                    int idx = _requeueHitTargets[i].Index;
                    IReadOnlyList<CrossAuditEntry> items = _coordinator.FilteredAuditItems;
                    if (idx >= 0 && idx < items.Count)
                    {
                        _selectedIndex = idx;
                        SelectionChanged?.Invoke(this, EventArgs.Empty);
                        CrossAuditEntry entry = items[idx];
                        if (entry.CanRequeue && !_coordinator.IsMutatingCrossAudit)
                        {
                            _ = _coordinator.RequeueCrossAuditTicketAsync(entry.Repo, entry.Id);
                        }
                        InvalidateVisual();
                        e.Handled = true;
                        return;
                    }
                }
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double gap = Math.Max(6.0, m.Gap);
            double cardH = Math.Max(62.0, m.LineHeight * 3.2);
            double y = pos.Y + _scrollOffset - gap;
            if (y >= 0)
            {
                int idx = (int)Math.Floor(y / (cardH + gap));
                if (idx >= 0 && idx < _coordinator.FilteredAuditItems.Count)
                {
                    _selectedIndex = idx;
                    SelectionChanged?.Invoke(this, EventArgs.Empty);
                    InvalidateVisual();
                }
            }

            e.Handled = true;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            IReadOnlyList<CrossAuditEntry> items = _coordinator.FilteredAuditItems;
            if (items.Count == 0)
            {
                return;
            }

            if (e.Key == Key.Down) { _selectedIndex = Math.Min(items.Count - 1, Math.Max(0, _selectedIndex + 1)); SelectionChanged?.Invoke(this, EventArgs.Empty); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.Up) { _selectedIndex = Math.Max(0, _selectedIndex - 1); SelectionChanged?.Invoke(this, EventArgs.Empty); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.Home) { _selectedIndex = 0; SelectionChanged?.Invoke(this, EventArgs.Empty); InvalidateVisual(); e.Handled = true; }
            else if (e.Key == Key.End) { _selectedIndex = items.Count - 1; SelectionChanged?.Invoke(this, EventArgs.Empty); InvalidateVisual(); e.Handled = true; }
            else if ((e.Key == Key.Enter || e.Key == Key.Space) && SelectedEntry is CrossAuditEntry sel && sel.CanRequeue && !_coordinator.IsMutatingCrossAudit)
            {
                _ = _coordinator.RequeueCrossAuditTicketAsync(sel.Repo, sel.Id);
                e.Handled = true;
            }
        }

        protected override void OnRender(DrawingContext dc)
        {
            _requeueHitTargets.Clear();
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 20 || height <= 20)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            IReadOnlyList<CrossAuditEntry> items = _coordinator.FilteredAuditItems;
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;

            Brush? bg = _resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? cardBg = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? selBg = _resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? accent = _resolver.ResolveBrush(this, "Accent");
            Brush? accentInk = _resolver.ResolveBrush(this, "AccentInk");
            Brush? okBrush = _resolver.ResolveBrush(this, "Success");
            Brush? warnBrush = _resolver.ResolveBrush(this, "Warning");
            Brush? dangerBrush = _resolver.ResolveBrush(this, "Danger");
            Brush? infoBrush = _resolver.ResolveBrush(this, "Info");
            Pen? borderPen = _resolver.CreatePen(this, "Border", Math.Max(1.0, m.BorderThickness));
            Pen? focusPen = _resolver.CreatePen(this, "AccentRing", 1.5);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double gap = Math.Max(6.0, m.Gap);
            double cardH = Math.Max(62.0, m.LineHeight * 3.2);
            double totalH = gap + items.Count * (cardH + gap);
            _scrollOffset = Math.Clamp(_scrollOffset, 0.0, Math.Max(0.0, totalH - height));

            double cardW = Math.Max(80.0, width - gap * 2);
            double y = gap - _scrollOffset;

            for (int i = 0; i < items.Count; i++)
            {
                if (y + cardH >= 0 && y <= height)
                {
                    CrossAuditEntry entry = items[i];
                    bool selected = i == _selectedIndex;
                    var rect = new Rect(gap, y, cardW, cardH);
                    dc.DrawRoundedRectangle(selected ? selBg : cardBg, selected ? focusPen : borderPen, rect, m.CornerRadius, m.CornerRadius);

                    (string statusLabel, Brush? statusBg) = entry.StatusKind switch
                    {
                        CrossAuditEntryStatus.Pending => ("[PENDING]", infoBrush),
                        CrossAuditEntryStatus.Skipped => ("[SKIPPED]", warnBrush),
                        CrossAuditEntryStatus.Capped => ("[CAPPED]", dangerBrush),
                        CrossAuditEntryStatus.Passed => ("[PASSED]", okBrush),
                        CrossAuditEntryStatus.Bounced => ("[BOUNCED]", warnBrush),
                        _ => ("[UNKNOWN]", warnBrush)
                    };

                    FormattedText pillFt = MakeText(statusLabel, m.SmallTextSize, accentInk, FontWeights.SemiBold, ppd, 110.0);
                    double pillH = Math.Max(20.0, pillFt.Height + 4.0);
                    double pillW = pillFt.Width + 12.0;
                    double px = gap + m.Gutter;
                    double py = y + m.Gap;
                    dc.DrawRoundedRectangle(statusBg, null, new Rect(px, py, pillW, pillH), 3.0, 3.0);
                    dc.DrawText(pillFt, new Point(px + 6.0, py + (pillH - pillFt.Height) / 2.0));

                    double btnW = 0.0;
                    if (entry.CanRequeue)
                    {
                        FormattedText btnFt = MakeText("Re-queue Audit", m.SmallTextSize, accentInk, FontWeights.SemiBold, ppd, 130.0);
                        btnW = btnFt.Width + 16.0;
                        double btnH = Math.Max(22.0, btnFt.Height + 6.0);
                        var btnRect = new Rect(gap + cardW - btnW - m.Gutter, py, btnW, btnH);
                        dc.DrawRoundedRectangle(accent, null, btnRect, 3.0, 3.0);
                        dc.DrawText(btnFt, new Point(btnRect.X + 8.0, btnRect.Y + (btnRect.Height - btnFt.Height) / 2.0));
                        _requeueHitTargets.Add((i, btnRect));
                    }

                    double titleX = px + pillW + gap * 1.5;
                    double titleMaxW = Math.Max(40.0, cardW - (titleX - gap) - m.Gutter - (btnW > 0 ? btnW + gap : 0.0));
                    string target = string.IsNullOrWhiteSpace(entry.Key) ? $"{entry.Repo}:{entry.Id}" : entry.Key;
                    FormattedText titleFt = MakeText($"{target}  (grade {entry.Grade}, trigger: {entry.Trigger})", m.TextSize, textPrimary, FontWeights.SemiBold, ppd, titleMaxW);
                    dc.DrawText(titleFt, new Point(titleX, py + (pillH - titleFt.Height) / 2.0));

                    string impl = string.IsNullOrWhiteSpace(entry.ImplementerAgent) ? "-" : $"{entry.ImplementerAgent}/{entry.ImplementerModel}";
                    string rev = string.IsNullOrWhiteSpace(entry.ReviewerAgent) ? "unassigned" : $"{entry.ReviewerAgent}/{entry.ReviewerModel}";
                    string detail = $"Author: {impl} | Reviewer: {rev} | Bounces: {entry.Bounces} | Attempts: {entry.AuditAttempts}";
                    FormattedText detailFt = MakeText(detail, m.SmallTextSize, textMuted, FontWeights.Normal, ppd, Math.Max(40.0, cardW - m.Gutter * 2));
                    dc.DrawText(detailFt, new Point(px, py + pillH + 4.0));

                    if (!string.IsNullOrWhiteSpace(entry.SkipReason))
                    {
                        FormattedText skipFt = MakeText("Skip reason: " + entry.SkipReason, m.SmallTextSize, warnBrush, FontWeights.Normal, ppd, Math.Max(40.0, cardW - m.Gutter * 2));
                        dc.DrawText(skipFt, new Point(px, y + cardH - skipFt.Height - 4.0));
                    }
                }

                y += cardH + gap;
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

    internal sealed class CrossAuditQueueAutomationPeer : FrameworkElementAutomationPeer
    {
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public CrossAuditQueueAutomationPeer(FrameworkElement owner, TelemetryObservabilityCoordinator coordinator)
            : base(owner)
        {
            _coordinator = coordinator;
        }

        protected override string GetNameCore() => "Cross-model audit queue";
        protected override string GetAutomationIdCore() => "pq.telemetry.audit.queue";
        protected override string GetItemStatusCore() => $"{_coordinator.FilteredAuditItems.Count} item(s).";
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.List;
    }

    internal sealed class OwnProgramsAdoptionCardElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;
        private double _scrollOffset;

        public OwnProgramsAdoptionCardElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host;
            _resolver = resolver;
            _coordinator = coordinator;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Own-program adoption snapshot");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.adoption.card");

            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0.0, _scrollOffset + (e.Delta > 0 ? -32.0 : 32.0));
                InvalidateVisual();
                e.Handled = true;
            };
        }

        protected override AutomationPeer OnCreateAutomationPeer()
        {
            return new AdoptionCardAutomationPeer(this, _coordinator);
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
            OwnProgramsAdoptionSnapshot snap = _coordinator.AdoptionSnapshot;
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;

            Brush? bg = _resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? cardBg = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? barTrack = _resolver.ResolveBrush(this, "SurfaceSunken");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? okBrush = _resolver.ResolveBrush(this, "Success");
            Brush? warnBrush = _resolver.ResolveBrush(this, "Warning");
            Pen? borderPen = _resolver.CreatePen(this, "Border", Math.Max(1.0, m.BorderThickness));
            Pen? hairlinePen = _resolver.CreatePen(this, "Hairline", 1.0);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double gap = Math.Max(6.0, m.Gap);
            var cardRect = new Rect(gap, gap, Math.Max(40.0, width - gap * 2), Math.Max(40.0, height - gap * 2));
            dc.DrawRoundedRectangle(cardBg, borderPen, cardRect, m.CornerRadius, m.CornerRadius);

            double lx = cardRect.X + m.Gutter;
            double availW = Math.Max(40.0, cardRect.Width - m.Gutter * 2);
            double y = cardRect.Y + m.Gutter;

            FormattedText headFt = MakeText("Own-Program Adoption", m.TitleTextSize, textPrimary, FontWeights.SemiBold, ppd, availW);
            dc.DrawText(headFt, new Point(lx, y));
            y += headFt.Height + m.Gap;

            if (!snap.Present)
            {
                FormattedText emptyFt = MakeText("No own-programs-adoption.json snapshot found yet.", m.SmallTextSize, textMuted, FontWeights.Normal, ppd, availW);
                dc.DrawText(emptyFt, new Point(lx, y));
                return;
            }

            string periodText = string.IsNullOrEmpty(snap.PeriodDisplay) ? "-" : snap.PeriodDisplay;
            FormattedText metaFt = MakeText($"Date: {snap.Date} | Period: {periodText}", m.SmallTextSize, textMuted, FontWeights.Normal, ppd, availW);
            dc.DrawText(metaFt, new Point(lx, y));
            y += metaFt.Height + m.Gap;

            Brush? shareBrush = snap.SharePct >= 80.0 ? okBrush : warnBrush;
            string shareText = $"{snap.SharePct:0.0}% ({snap.Own} own / {snap.Bypass} bypass)";
            FormattedText shareFt = MakeText(shareText, m.TextSize, shareBrush, FontWeights.SemiBold, ppd, availW);
            dc.DrawText(shareFt, new Point(lx, y));
            y += shareFt.Height + 4.0;

            double barH = 8.0;
            dc.DrawRoundedRectangle(barTrack, null, new Rect(lx, y, availW, barH), 3.0, 3.0);
            double fillW = availW * Math.Clamp(snap.SharePct / 100.0, 0.0, 1.0);
            if (fillW > 1.0)
            {
                dc.DrawRoundedRectangle(shareBrush, null, new Rect(lx, y, fillW, barH), 3.0, 3.0);
            }
            y += barH + m.Gap;

            string missLabel = snap.MissingReason > 0
                ? $"[WARN] Missing fallback reasons: {snap.MissingReason}"
                : "Missing fallback reasons: 0";
            FormattedText missFt = MakeText(missLabel, m.SmallTextSize, snap.MissingReason > 0 ? warnBrush : okBrush, FontWeights.SemiBold, ppd, availW);
            dc.DrawText(missFt, new Point(lx, y));
            y += missFt.Height + m.Gap;

            if (hairlinePen != null)
            {
                dc.DrawLine(hairlinePen, new Point(lx, y), new Point(lx + availW, y));
            }
            y += m.Gap;

            double rowH = Math.Max(22.0, m.RowHeight * 0.85);
            double listTop = y;
            double listH = Math.Max(0.0, cardRect.Bottom - listTop - m.Gap);
            double totalRowsH = snap.Projects.Count * rowH;
            _scrollOffset = Math.Clamp(_scrollOffset, 0.0, Math.Max(0.0, totalRowsH - listH));

            double ry = listTop - _scrollOffset;
            for (int i = 0; i < snap.Projects.Count; i++)
            {
                if (ry + rowH >= listTop && ry <= cardRect.Bottom - m.Gap)
                {
                    OwnProgramsProjectAdoption p = snap.Projects[i];
                    string missPart = p.MissingReason > 0 ? $" | miss {p.MissingReason}" : string.Empty;
                    string rowText = $"{p.Project}: {p.SharePct:0.0}% ({p.Own}/{p.Total}){missPart}";
                    FormattedText rFt = MakeText(rowText, m.SmallTextSize, p.SharePct < 80.0 ? warnBrush : textPrimary, FontWeights.Normal, ppd, availW);
                    dc.DrawText(rFt, new Point(lx, ry + (rowH - rFt.Height) / 2.0));
                }
                ry += rowH;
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

    internal sealed class AdoptionCardAutomationPeer : FrameworkElementAutomationPeer
    {
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public AdoptionCardAutomationPeer(FrameworkElement owner, TelemetryObservabilityCoordinator coordinator)
            : base(owner)
        {
            _coordinator = coordinator;
        }

        protected override string GetNameCore() => "Own-program adoption snapshot";
        protected override string GetAutomationIdCore() => "pq.telemetry.adoption.card";
        protected override string GetItemStatusCore()
        {
            OwnProgramsAdoptionSnapshot s = _coordinator.AdoptionSnapshot;
            return s.Present ? $"{s.SharePct:0.0}% ({s.Own}/{s.Total}), {s.MissingReason} missing reason." : "Not present.";
        }
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Group;
    }
}
