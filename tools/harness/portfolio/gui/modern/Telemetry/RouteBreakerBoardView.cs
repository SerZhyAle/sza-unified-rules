#nullable enable
// CANONR-1057 (child 4/5 of CANONR-0942): Route Circuit Breaker health board and strictly
// read-only replay slider scrubbing RouteBreakerReplayStep snapshots (zero disable/override/reset).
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
    public sealed class RouteBreakerBoardView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;
        private readonly KitCommandBar _replayBar;
        private readonly BreakerReplaySliderElement _sliderElement;
        private readonly BreakerRouteBoardElement _boardElement;
        private readonly KitEmptyState _emptyState;
        private bool _disposed;

        public RouteBreakerBoardView(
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
            AutomationProperties.SetName(this, "Route circuit breaker board");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.breakers");

            var commands = new[]
            {
                new KitCommand("telemetry.breakers.start", "Start (0)", _ =>
                {
                    _coordinator.SetBreakerReplayIndex(0);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.prev",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _coordinator.BreakerReplayStepCount > 0 && _coordinator.BreakerReplayIndex > 0,
                    Description = "Scrub read-only replay to initial state (step 0)."
                },
                new KitCommand("telemetry.breakers.prev", "Prev step", _ =>
                {
                    _coordinator.StepBreakerReplay(-1);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.back",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _coordinator.BreakerReplayStepCount > 0 && _coordinator.BreakerReplayIndex > 0,
                    Description = "Move replay back one judged pass."
                },
                new KitCommand("telemetry.breakers.next", "Next step", _ =>
                {
                    _coordinator.StepBreakerReplay(1);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.forward",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _coordinator.BreakerReplayStepCount > 0 && _coordinator.BreakerReplayIndex < _coordinator.BreakerReplayStepCount,
                    Description = "Move replay forward one judged pass."
                },
                new KitCommand("telemetry.breakers.live", "Live end", _ =>
                {
                    _coordinator.SetBreakerReplayIndex(_coordinator.BreakerReplayStepCount);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.next",
                    Place = CommandPlace.Bar,
                    Checked = () => _coordinator.BreakerReplayFollowLive,
                    CanRun = _ => _coordinator.BreakerReplayStepCount > 0,
                    Description = "Return read-only replay to the latest live state."
                }
            };

            _replayBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_replayBar, "Circuit breaker replay controls");
            AutomationProperties.SetAutomationId(_replayBar, "pq.telemetry.breakers.controls");

            var topBar = new KitBarSurface(hairlineAtTop: false) { Child = _replayBar };
            DockPanel.SetDock(topBar, Dock.Top);
            Children.Add(topBar);

            _sliderElement = new BreakerReplaySliderElement(_host, _resolver, _coordinator);
            DockPanel.SetDock(_sliderElement, Dock.Top);
            Children.Add(_sliderElement);

            _emptyState = new KitEmptyState
            {
                State = new EmptyState("No active agent | model routes in the 7-day breaker window.")
                {
                    Detail = "Routes appear here once passes finish within the lookback window."
                },
                Visibility = Visibility.Visible
            };
            AutomationProperties.SetAutomationId(_emptyState, "pq.telemetry.breakers.empty");

            _boardElement = new BreakerRouteBoardElement(_host, _resolver, _coordinator)
            {
                Visibility = Visibility.Collapsed
            };

            var hostGrid = new Grid();
            hostGrid.Children.Add(_emptyState);
            hostGrid.Children.Add(_boardElement);
            Children.Add(hostGrid);

            _coordinator.StateChanged += OnCoordinatorStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;

            SyncFromCoordinator();
        }

        private void OnCoordinatorStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncFromCoordinator);
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                _sliderElement.InvalidateVisual();
                _boardElement.InvalidateVisual();
            });
        }

        private void SyncFromCoordinator()
        {
            bool hasRoutes = _coordinator.DisplayedBreakerRoutes.Count > 0;
            _emptyState.Visibility = hasRoutes ? Visibility.Collapsed : Visibility.Visible;
            _boardElement.Visibility = hasRoutes ? Visibility.Visible : Visibility.Collapsed;
            _sliderElement.InvalidateVisual();
            _boardElement.InvalidateVisual();
            _replayBar.Refresh();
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

    internal sealed class BreakerReplaySliderElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;
        private bool _dragging;

        public BreakerReplaySliderElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host;
            _resolver = resolver;
            _coordinator = coordinator;
            Focusable = true;
            ClipToBounds = true;
            Height = Math.Max(94.0, _resolver.BuildMetricsSnapshot().LineHeight * 5.1);
            AutomationProperties.SetName(this, "Read-only circuit breaker replay slider");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.breakers.slider");
            AutomationProperties.SetHelpText(this, "Drag or press Left/Right/PageUp/PageDown/Home/End to scrub replay snapshots.");

            MouseLeftButtonDown += OnMouseDown;
            MouseMove += OnMouseMove;
            MouseLeftButtonUp += OnMouseUp;
            LostMouseCapture += (_, _) => _dragging = false;
            KeyDown += OnKeyDown;
        }

        protected override AutomationPeer OnCreateAutomationPeer()
        {
            return new BreakerSliderAutomationPeer(this, _coordinator);
        }

        private (double Left, double Width, double TrackY) GetTrackGeometry()
        {
            double gutter = Math.Max(10.0, _resolver.BuildMetricsSnapshot().Gutter);
            double w = Math.Max(60.0, ActualWidth - gutter * 2);
            double trackY = Math.Max(46.0, ActualHeight * 0.50);
            return (gutter, w, trackY);
        }

        private void ScrubToPoint(Point pt)
        {
            int max = _coordinator.BreakerReplayStepCount;
            if (max <= 0)
            {
                return;
            }

            (double left, double width, _) = GetTrackGeometry();
            double ratio = Math.Clamp((pt.X - left) / width, 0.0, 1.0);
            int idx = (int)Math.Round(ratio * max, MidpointRounding.AwayFromZero);
            _coordinator.SetBreakerReplayIndex(idx);
        }

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            _dragging = true;
            CaptureMouse();
            ScrubToPoint(e.GetPosition(this));
            e.Handled = true;
        }

        private void OnMouseMove(object sender, MouseEventArgs e)
        {
            if (_dragging && e.LeftButton == MouseButtonState.Pressed)
            {
                ScrubToPoint(e.GetPosition(this));
                e.Handled = true;
            }
        }

        private void OnMouseUp(object sender, MouseButtonEventArgs e)
        {
            if (_dragging)
            {
                _dragging = false;
                ReleaseMouseCapture();
                e.Handled = true;
            }
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            if (_coordinator.BreakerReplayStepCount <= 0)
            {
                return;
            }

            if (e.Key == Key.Left) { _coordinator.StepBreakerReplay(-1); e.Handled = true; }
            else if (e.Key == Key.Right) { _coordinator.StepBreakerReplay(1); e.Handled = true; }
            else if (e.Key == Key.PageDown) { _coordinator.StepBreakerReplay(-5); e.Handled = true; }
            else if (e.Key == Key.PageUp) { _coordinator.StepBreakerReplay(5); e.Handled = true; }
            else if (e.Key == Key.Home) { _coordinator.SetBreakerReplayIndex(0); e.Handled = true; }
            else if (e.Key == Key.End) { _coordinator.SetBreakerReplayIndex(_coordinator.BreakerReplayStepCount); e.Handled = true; }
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
            RouteBreakerReplayResult replay = _coordinator.BreakerResult;
            RouteBreakerSettings cfg = _coordinator.BreakerSettings;
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;

            Brush? surface = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? trackBg = _resolver.ResolveBrush(this, "SurfaceSunken");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? accent = _resolver.ResolveBrush(this, "Accent");
            Brush? danger = _resolver.ResolveBrush(this, "Danger");
            Brush? warning = _resolver.ResolveBrush(this, "Warning");
            Brush? success = _resolver.ResolveBrush(this, "Success");
            Pen? borderPen = _resolver.CreatePen(this, "Border", Math.Max(1.0, m.BorderThickness));
            Pen? focusPen = _resolver.CreatePen(this, "AccentRing", 1.5);

            dc.DrawRectangle(surface, borderPen, new Rect(0, 0, width, height));

            string enabledBadge = cfg.Enabled ? "[POLICY ACTIVE]" : "[POLICY DISABLED]";
            string summary = $"{enabledBadge} Read-only replay | Window {cfg.Window}, No-progress >= {cfg.NoProgressShare * 100:0.#}%, Self-yield >= {cfg.SelfYieldShare * 100:0.#}%, Hold {cfg.HoldHours:0.#}h | Open {replay.OpenCount}, Tripped {replay.TrippedCount}, Probing {replay.ProbingCount} | Held {replay.HeldPasses} pass(es) ({replay.HeldMinutes:0.0} min)";
            FormattedText sumFt = MakeText(summary, m.SmallTextSize, textPrimary, FontWeights.SemiBold, ppd, Math.Max(40.0, width - m.Gutter * 2));
            dc.DrawText(sumFt, new Point(m.Gutter, m.Gap));

            (double left, double trackW, double trackY) = GetTrackGeometry();
            int max = _coordinator.BreakerReplayStepCount;
            int current = Math.Clamp(_coordinator.BreakerReplayIndex, 0, max);

            double trackH = 8.0;
            dc.DrawRoundedRectangle(trackBg, borderPen, new Rect(left, trackY - trackH / 2.0, trackW, trackH), 4.0, 4.0);

            if (max > 0)
            {
                double filledW = trackW * (current / (double)max);
                if (filledW > 1.0)
                {
                    dc.DrawRoundedRectangle(accent, null, new Rect(left, trackY - trackH / 2.0, filledW, trackH), 4.0, 4.0);
                }

                // Draw event markers for trip and probe steps.
                IReadOnlyList<RouteBreakerReplayStep> steps = replay.Steps;
                for (int i = 0; i < steps.Count; i++)
                {
                    RouteBreakerReplayStep s = steps[i];
                    Brush? markerBrush = s.Action switch
                    {
                        RouteBreakerStepAction.Tripped => danger,
                        RouteBreakerStepAction.ProbeTripped => warning,
                        RouteBreakerStepAction.ProbePassed => success,
                        _ => null
                    };
                    if (markerBrush == null)
                    {
                        continue;
                    }

                    double mx = left + trackW * ((i + 1) / (double)max);
                    dc.DrawRectangle(markerBrush, null, new Rect(mx - 1.5, trackY - 9.0, 3.0, 18.0));
                }

                double thumbX = left + trackW * (current / (double)max);
                dc.DrawEllipse(accent, borderPen, new Point(thumbX, trackY), 7.0, 7.0);
            }

            RouteBreakerReplayStep? step = _coordinator.SelectedReplayStep;
            string stepLine;
            if (max == 0)
            {
                stepLine = "Read-only replay: no judged steps inside the 7-day lookback window.";
            }
            else if (step == null)
            {
                stepLine = $"Step 0/{max}: initial state (all routes Open before first judged pass).";
            }
            else
            {
                string whyText = string.IsNullOrWhiteSpace(step.Why) ? string.Empty : " | Why: " + step.Why;
                stepLine = $"Step {current}/{max} ({step.Timestamp.ToLocalTime():MM-dd HH:mm}) | {step.RouteLabel} | {step.TicketId} [{step.Outcome}] -> {step.Action} ({step.StatusAfter}) | NP {step.NoProgressCount}/{step.WindowCount} ({step.NoProgressShare * 100:0.#}%), SY {step.SelfYieldCount}/{step.WindowCount} ({step.SelfYieldShare * 100:0.#}%){whyText}";
            }

            FormattedText stepFt = MakeText(stepLine, m.SmallTextSize, textMuted, FontWeights.Normal, ppd, Math.Max(40.0, width - m.Gutter * 2));
            dc.DrawText(stepFt, new Point(m.Gutter, height - stepFt.Height - m.Gap));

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

    internal sealed class BreakerSliderAutomationPeer : FrameworkElementAutomationPeer
    {
        private readonly TelemetryObservabilityCoordinator _coordinator;

        public BreakerSliderAutomationPeer(FrameworkElement owner, TelemetryObservabilityCoordinator coordinator)
            : base(owner)
        {
            _coordinator = coordinator;
        }

        protected override string GetNameCore() => "Read-only circuit breaker replay slider";
        protected override string GetAutomationIdCore() => "pq.telemetry.breakers.slider";
        protected override string GetItemStatusCore() => $"Step {_coordinator.BreakerReplayIndex} of {_coordinator.BreakerReplayStepCount}.";
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Slider;
    }

    internal sealed class BreakerRouteBoardElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TelemetryObservabilityCoordinator _coordinator;
        private double _scrollOffset;

        public BreakerRouteBoardElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TelemetryObservabilityCoordinator coordinator)
        {
            _host = host;
            _resolver = resolver;
            _coordinator = coordinator;
            Focusable = true;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Route breaker health list");
            AutomationProperties.SetAutomationId(this, "pq.telemetry.breakers.list");

            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0.0, _scrollOffset + (e.Delta > 0 ? -44.0 : 44.0));
                InvalidateVisual();
                e.Handled = true;
            };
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
            IReadOnlyList<RouteBreakerRouteState> routes = _coordinator.DisplayedBreakerRoutes;
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;

            Brush? bg = _resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? cardBg = _resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? accentInk = _resolver.ResolveBrush(this, "AccentInk");
            Brush? okBrush = _resolver.ResolveBrush(this, "Success");
            Brush? warnBrush = _resolver.ResolveBrush(this, "Warning");
            Brush? dangerBrush = _resolver.ResolveBrush(this, "Danger");
            Pen? borderPen = _resolver.CreatePen(this, "Border", Math.Max(1.0, m.BorderThickness));

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double gap = Math.Max(6.0, m.Gap);
            double cardH = Math.Max(60.0, m.LineHeight * 3.1);
            double totalH = gap + routes.Count * (cardH + gap);
            _scrollOffset = Math.Clamp(_scrollOffset, 0.0, Math.Max(0.0, totalH - height));

            double cardW = Math.Max(80.0, width - gap * 2);
            double y = gap - _scrollOffset;

            for (int i = 0; i < routes.Count; i++)
            {
                if (y + cardH >= 0 && y <= height)
                {
                    RouteBreakerRouteState r = routes[i];
                    var rect = new Rect(gap, y, cardW, cardH);
                    dc.DrawRoundedRectangle(cardBg, borderPen, rect, m.CornerRadius, m.CornerRadius);

                    var (pillText, pillBg) = r.Status switch
                    {
                        RouteBreakerStatus.Tripped => ("[TRIPPED] Tripped", (Brush?)dangerBrush),
                        RouteBreakerStatus.Probing => ("[PROBING] Probing", (Brush?)warnBrush),
                        _ => ("[OPEN] Open", (Brush?)okBrush)
                    };

                    FormattedText pillFt = MakeText(pillText, m.SmallTextSize, accentInk, FontWeights.SemiBold, ppd, 160.0);
                    double pillH = Math.Max(20.0, pillFt.Height + 4.0);
                    double pillW = pillFt.Width + 14.0;
                    double pillX = gap + m.Gutter;
                    double pillY = y + m.Gap;
                    dc.DrawRoundedRectangle(pillBg, null, new Rect(pillX, pillY, pillW, pillH), 3.0, 3.0);
                    dc.DrawText(pillFt, new Point(pillX + 7.0, pillY + (pillH - pillFt.Height) / 2.0));

                    double routeX = pillX + pillW + gap * 1.5;
                    double routeMaxW = Math.Max(40.0, cardW - (routeX - gap) - m.Gutter);
                    FormattedText routeFt = MakeText(r.RouteLabel, m.TextSize, textPrimary, FontWeights.SemiBold, ppd, routeMaxW);
                    dc.DrawText(routeFt, new Point(routeX, pillY + (pillH - routeFt.Height) / 2.0));

                    string holdText = r.HoldUntil.HasValue ? r.HoldUntil.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture) : "none";
                    string line2 = $"Window {r.WindowCount}/{r.WindowCapacity} | No-progress {r.NoProgressCount} ({r.NoProgressShare * 100:0.#}%) | Self-yield {r.SelfYieldCount} ({r.SelfYieldShare * 100:0.#}%) | Trips {r.TripCount} | Held {r.HeldPasses} pass(es) ({r.HeldMinutes:0.0} min) | Hold until: {holdText}";
                    FormattedText line2Ft = MakeText(line2, m.SmallTextSize, textMuted, FontWeights.Normal, ppd, Math.Max(40.0, cardW - m.Gutter * 2));
                    dc.DrawText(line2Ft, new Point(pillX, pillY + pillH + 4.0));

                    if (!string.IsNullOrWhiteSpace(r.Why))
                    {
                        FormattedText whyFt = MakeText("Trip reason: " + r.Why, m.SmallTextSize, r.Status == RouteBreakerStatus.Tripped ? dangerBrush : textMuted, FontWeights.Normal, ppd, Math.Max(40.0, cardW - m.Gutter * 2));
                        dc.DrawText(whyFt, new Point(pillX, y + cardH - whyFt.Height - 4.0));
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
}
