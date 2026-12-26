#nullable enable
// CANONR-1149 (child 4/5 of CANONR-1140): horizontal 6-stage lifecycle stepper control
// (Draft -> Approved -> Tactical -> In Progress -> Implemented -> Verified) with completed ticks,
// highlighted active stage, off-track status overlay pills, and prominent stage-entry timestamp
// with relative age and source tooltip. Dual-layer: pure-.NET view-models outside the guard,
// WPF DrawingContext rendering inside #if !PQSHELL_FLOWBOARD_CORE_ONLY.
using System;
using System.Collections.Generic;
using System.Globalization;
#if !PQSHELL_FLOWBOARD_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
#endif

namespace PQShell.Modern.FlowBoard
{
    /// <summary>Pure-.NET view-model for a single node on the 6-stage lifecycle track.</summary>
    public sealed class TicketFlowStageNodeViewModel
    {
        public TicketFlowStage Stage { get; init; }
        public int StepIndex { get; init; }
        public string Label { get; init; } = string.Empty;
        public string ShortLabel { get; init; } = string.Empty;
        public bool IsCompleted { get; init; }
        public bool IsActive { get; init; }
        public bool IsFuture { get; init; }
        public string MarkerText { get; init; } = "[ ]";
        public TicketFlowTone Tone { get; init; } = TicketFlowThemeAdapter.ForStage(TicketFlowStage.Draft, false, false);
        public string AccessibleLabel { get; init; } = string.Empty;
    }

    /// <summary>Pure-.NET view-model for the complete horizontal 6-stage stepper and timestamp readout.</summary>
    public sealed class TicketFlowStepperViewModel
    {
        public static readonly TicketFlowStepperViewModel Empty = Build(null);

        public IReadOnlyList<TicketFlowStageNodeViewModel> Steps { get; init; } = Array.Empty<TicketFlowStageNodeViewModel>();
        public TicketFlowStage ActiveStage { get; init; }
        public int ActiveStepIndex { get; init; }
        public TicketFlowOverlayState OverlayState { get; init; }
        public string OverlayBadgeText { get; init; } = string.Empty;
        public TicketFlowTone OverlayTone { get; init; } = TicketFlowThemeAdapter.ForOverlay(TicketFlowOverlayState.None);
        public bool HasOverlay => OverlayState != TicketFlowOverlayState.None && OverlayBadgeText.Length > 0;
        public string StageEnteredAtText { get; init; } = "--";
        public string StageAgeText { get; init; } = string.Empty;
        public string StageEnteredSource { get; init; } = string.Empty;
        public string TimestampDisplayText { get; init; } = "--";
        public string TimestampTooltip { get; init; } = "Stage entry timestamp unavailable.";
        public string AccessibleSummary { get; init; } = string.Empty;

        public static TicketFlowStepperViewModel Build(TicketFlowItem? item)
        {
            TicketFlowStage activeStage = item?.PrimaryStage ?? TicketFlowStage.Draft;
            int activeIdx = Math.Clamp(item != null ? item.StageStepIndex : 0, 0, TicketFlowStageMapper.AllStages.Length - 1);
            TicketFlowOverlayState overlay = item?.OverlayState ?? TicketFlowOverlayState.None;
            string overlayBadge = !string.IsNullOrWhiteSpace(item?.OverlayBadgeText)
                ? item!.OverlayBadgeText
                : TicketFlowStageMapper.GetOverlayBadgeText(overlay);
            TicketFlowTone overlayTone = TicketFlowThemeAdapter.ForOverlay(overlay);

            var steps = new TicketFlowStageNodeViewModel[TicketFlowStageMapper.AllStages.Length];
            for (int i = 0; i < TicketFlowStageMapper.AllStages.Length; i++)
            {
                TicketFlowStage st = TicketFlowStageMapper.AllStages[i];
                bool completed = i < activeIdx;
                bool active = i == activeIdx;
                bool future = i > activeIdx;
                string label = TicketFlowStageMapper.GetStageLabel(st);
                string marker = completed ? "[v]" : (active ? "[*]" : "[ ]");
                string stateWord = completed ? "completed" : (active ? "current" : "pending");
                steps[i] = new TicketFlowStageNodeViewModel
                {
                    Stage = st,
                    StepIndex = i,
                    Label = label,
                    ShortLabel = TicketFlowThemeAdapter.GetStageShortLabel(st),
                    IsCompleted = completed,
                    IsActive = active,
                    IsFuture = future,
                    MarkerText = marker,
                    Tone = TicketFlowThemeAdapter.ForStage(st, active, completed),
                    AccessibleLabel = string.Concat(label, ": ", stateWord)
                };
            }

            string enteredAt = !string.IsNullOrWhiteSpace(item?.StageEnteredAtText)
                ? item!.StageEnteredAtText.Trim()
                : "--";
            string age = (item?.StageAgeText ?? string.Empty).Trim();
            string source = (item?.StageEnteredSource ?? string.Empty).Trim();
            string activeLabel = TicketFlowStageMapper.GetStageLabel(activeStage);

            string displayTs = age.Length > 0 && enteredAt != "--"
                ? string.Concat(enteredAt, " (", age, ")")
                : enteredAt;

            string tooltip;
            if (enteredAt == "--")
            {
                tooltip = source.Length > 0
                    ? string.Format(CultureInfo.InvariantCulture, "Stage: {0} | Entered: unknown | source: {1}", activeLabel, source)
                    : string.Format(CultureInfo.InvariantCulture, "Stage: {0} | Entered: unknown", activeLabel);
            }
            else
            {
                string srcPart = source.Length > 0
                    ? string.Format(CultureInfo.InvariantCulture, " | source: {0} ({1})", source, TicketFlowThemeAdapter.FormatTimestampSourceLabel(source))
                    : " | source: unknown";
                string agePart = age.Length > 0 ? string.Concat(" (", age, ")") : string.Empty;
                tooltip = string.Format(
                    CultureInfo.InvariantCulture,
                    "Stage: {0} | Entered: {1}{2}{3}",
                    activeLabel,
                    enteredAt,
                    agePart,
                    srcPart);
            }

            string overlayPart = overlay != TicketFlowOverlayState.None && overlayBadge.Length > 0
                ? string.Concat(" ", overlayBadge)
                : string.Empty;
            string summary = string.Format(
                CultureInfo.InvariantCulture,
                "Stage {0} of 6: {1}{2}, entered {3}",
                activeIdx + 1,
                activeLabel,
                overlayPart,
                displayTs);

            return new TicketFlowStepperViewModel
            {
                Steps = steps,
                ActiveStage = activeStage,
                ActiveStepIndex = activeIdx,
                OverlayState = overlay,
                OverlayBadgeText = overlayBadge,
                OverlayTone = overlayTone,
                StageEnteredAtText = enteredAt,
                StageAgeText = age,
                StageEnteredSource = source,
                TimestampDisplayText = displayTs,
                TimestampTooltip = tooltip,
                AccessibleSummary = summary
            };
        }
    }

#if !PQSHELL_FLOWBOARD_CORE_ONLY
    /// <summary>
    /// WPF DrawingContext horizontal 6-stage pipeline stepper control using strictly Sza.UiKit
    /// semantic palette roles and zero raw WPF control instantiations.
    /// </summary>
    public sealed class TicketFlowStageStepperControl : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private TicketFlowStepperViewModel _viewModel = TicketFlowStepperViewModel.Empty;
        private Rect _lastTimestampBounds;

        public TicketFlowStageStepperControl(PqKitHost host, RichSurfacePaletteResolver resolver)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            ClipToBounds = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetAutomationId(this, "pq.flow.stepper");
            AutomationProperties.SetName(this, _viewModel.AccessibleSummary);
            ToolTip = _viewModel.TimestampTooltip;

            Loaded += (_, _) => _resolver.ThemeOrScaleChanged += OnAppearanceChanged;
            Unloaded += (_, _) => _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
        }

        public TicketFlowStepperViewModel ViewModel => _viewModel;
        public Rect LastTimestampBounds => _lastTimestampBounds;

        public void Update(TicketFlowItem? item)
        {
            Update(TicketFlowStepperViewModel.Build(item));
        }

        public void Update(TicketFlowStepperViewModel? viewModel)
        {
            _viewModel = viewModel ?? TicketFlowStepperViewModel.Empty;
            AutomationProperties.SetName(this, _viewModel.AccessibleSummary);
            ToolTip = _viewModel.TimestampTooltip;
            InvalidateMeasure();
            InvalidateVisual();
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 620.0 : Math.Max(180.0, availableSize.Width);
            double height = Math.Max(28.0, m.SmallTextSize + 14.0);
            return new Size(width, height);
        }

        protected override void OnRender(DrawingContext dc)
        {
            if (ActualWidth <= 4 || ActualHeight <= 4)
            {
                _lastTimestampBounds = Rect.Empty;
                return;
            }
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            _lastTimestampBounds = RenderStepper(
                dc,
                this,
                _host,
                _resolver,
                _viewModel,
                new Rect(0, 0, ActualWidth, ActualHeight),
                m,
                ppd,
                compactMode: ActualWidth < 460.0);
        }

        /// <summary>
        /// Draws the 6-stage horizontal track, overlay pill, and stage-entry timestamp inside
        /// <paramref name="bounds"/> and returns the timestamp hit rectangle for hover tooltips.
        /// </summary>
        public static Rect RenderStepper(
            DrawingContext dc,
            FrameworkElement scope,
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TicketFlowStepperViewModel vm,
            Rect bounds,
            RichSurfaceMetricsSnapshot m,
            double ppd,
            bool compactMode = false)
        {
            if (bounds.Width <= 20 || bounds.Height <= 10 || vm.Steps.Count == 0)
            {
                return Rect.Empty;
            }

            var bodyFace = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            var boldFace = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var monoFace = new Typeface(new FontFamily("Cascadia Mono, Consolas, Courier New"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

            double gap = Math.Max(3.0, m.Gap * 0.75);
            double pillH = Math.Min(bounds.Height, Math.Max(20.0, m.SmallTextSize + 8.0));
            double pillY = bounds.Y + (bounds.Height - pillH) * 0.5;
            double fontSize = Math.Max(9.5, m.SmallTextSize);

            // Reserve space on the right for the prominent stage-entry timestamp in wide rows.
            double rightLimit = bounds.Right;
            Rect timestampRect = Rect.Empty;

            if (!compactMode && bounds.Width >= 420.0)
            {
                string tsText = vm.TimestampDisplayText;
                Brush? tsInk = resolver.ResolveBrush(scope, "TextPrimary");
                Brush? tsFill = resolver.ResolveBrush(scope, "Band");
                Pen? tsBorder = resolver.CreatePen(scope, "Border", Math.Max(0.75, m.BorderThickness));
                var tsFt = new FormattedText(tsText, host.UiCulture, FlowDirection.LeftToRight, monoFace, Math.Max(9.0, fontSize - 0.5), tsInk, ppd);
                double tsW = Math.Min(Math.Max(96.0, bounds.Width * 0.30), tsFt.Width + gap * 2.5);
                timestampRect = new Rect(bounds.Right - tsW, pillY, tsW, pillH);
                dc.DrawRoundedRectangle(tsFill, tsBorder, timestampRect, m.CornerRadius, m.CornerRadius);
                tsFt.MaxTextWidth = Math.Max(24.0, tsW - gap * 2.0);
                tsFt.MaxLineCount = 1;
                tsFt.Trimming = TextTrimming.CharacterEllipsis;
                dc.DrawText(tsFt, new Point(timestampRect.X + gap * 1.25, pillY + (pillH - tsFt.Height) * 0.5));
                rightLimit = timestampRect.X - gap * 2.0;
            }

            // Reserve space for off-track overlay pill next to the timestamp (if present).
            if (vm.HasOverlay && rightLimit - bounds.X >= 140.0)
            {
                TicketFlowTone ovTone = vm.OverlayTone;
                var ovFt = new FormattedText(vm.OverlayBadgeText, host.UiCulture, FlowDirection.LeftToRight, boldFace, Math.Max(9.0, fontSize - 0.5), resolver.ResolveBrush(scope, ovTone.InkRole), ppd);
                double ovW = ovFt.Width + gap * 2.2;
                double ovX = rightLimit - ovW;
                if (ovX > bounds.X + 90.0)
                {
                    Brush? ovFill = resolver.ResolveBrush(scope, ovTone.FillRole);
                    Pen? ovBorder = resolver.CreatePen(scope, ovTone.BorderRole, Math.Max(0.75, m.BorderThickness));
                    dc.DrawRoundedRectangle(ovFill, ovBorder, new Rect(ovX, pillY, ovW, pillH), m.CornerRadius, m.CornerRadius);
                    dc.DrawText(ovFt, new Point(ovX + gap * 1.1, pillY + (pillH - ovFt.Height) * 0.5));
                    rightLimit = ovX - gap * 2.0;
                }
            }

            // Horizontal 6-stage track.
            int count = vm.Steps.Count;
            double trackWidth = Math.Max(60.0, rightLimit - bounds.X);
            double connectorW = compactMode ? 3.0 : 8.0;
            double totalConnectors = connectorW * (count - 1);
            double slotW = Math.Max(14.0, (trackWidth - totalConnectors) / count);

            Pen? doneLine = resolver.CreatePen(scope, "Success", Math.Max(1.5, m.BorderThickness * 1.5));
            Pen? pendingLine = resolver.CreatePen(scope, "Hairline", Math.Max(1.0, m.BorderThickness));

            double x = bounds.X;
            double midY = pillY + pillH * 0.5;
            for (int i = 0; i < count; i++)
            {
                TicketFlowStageNodeViewModel step = vm.Steps[i];
                var stepRect = new Rect(x, pillY, slotW, pillH);

                Brush? fill = resolver.ResolveBrush(scope, step.Tone.FillRole);
                Brush? ink = resolver.ResolveBrush(scope, step.Tone.InkRole);
                Pen? border = resolver.CreatePen(scope, step.Tone.BorderRole, step.IsActive ? Math.Max(1.5, m.BorderThickness * 1.5) : Math.Max(0.75, m.BorderThickness));
                dc.DrawRoundedRectangle(fill, border, stepRect, m.CornerRadius, m.CornerRadius);

                string caption;
                if (slotW >= 82.0)
                {
                    caption = string.Concat(step.MarkerText, " ", step.Label);
                }
                else if (slotW >= 54.0)
                {
                    caption = string.Concat(step.MarkerText, " ", step.ShortLabel);
                }
                else if (slotW >= 34.0)
                {
                    caption = step.ShortLabel;
                }
                else
                {
                    caption = step.MarkerText;
                }

                var ft = new FormattedText(
                    caption,
                    host.UiCulture,
                    FlowDirection.LeftToRight,
                    step.IsActive ? boldFace : bodyFace,
                    Math.Max(8.5, fontSize - (slotW < 54.0 ? 1.0 : 0.0)),
                    ink,
                    ppd)
                {
                    MaxTextWidth = Math.Max(10.0, slotW - 4.0),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis
                };
                double textX = stepRect.X + Math.Max(2.0, (slotW - ft.Width) * 0.5);
                double textY = stepRect.Y + (pillH - ft.Height) * 0.5;
                dc.DrawText(ft, new Point(textX, textY));

                if (i < count - 1)
                {
                    double lx1 = stepRect.Right;
                    double lx2 = lx1 + connectorW;
                    Pen? linePen = i < vm.ActiveStepIndex ? doneLine : pendingLine;
                    if (linePen != null)
                    {
                        dc.DrawLine(linePen, new Point(lx1, midY), new Point(lx2, midY));
                    }
                }

                x += slotW + connectorW;
            }

            return timestampRect;
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            if (Dispatcher.CheckAccess())
            {
                InvalidateMeasure();
                InvalidateVisual();
            }
            else
            {
                _ = Dispatcher.BeginInvoke(new Action(() =>
                {
                    InvalidateMeasure();
                    InvalidateVisual();
                }));
            }
        }
    }
#endif
}
