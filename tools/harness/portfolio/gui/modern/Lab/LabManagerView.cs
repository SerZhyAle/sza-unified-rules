#nullable enable
// CANONR-1052 (child 4/5 of CANONR-0940): responsive master-detail Lab Control Center view
// combining LabResourceStripControl, LabTargetCardListControl, and a collapsible right Live
// Screenshot Preview pane hosting existing ImagePreviewHost (fit / 100% / zoom / pan) with
// opt-in Auto-preview (5 s) toggle (default OFF), Copy Image, Save Image.., and metadata strip.
// Zero hardcoded hex colors, zero raw WPF control instantiations, zero WinForms, zero network APIs.
using System;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Surfaces;
#if !PQSHELL_LAB_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Microsoft.Win32;
using PQShell.Modern.Host;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Lab
{
    /// <summary>Snapshot of the collapsible right Live Screenshot Preview pane.</summary>
    public sealed class LabPreviewPaneState
    {
        public static readonly LabPreviewPaneState Empty = new LabPreviewPaneState();

        public bool HasTarget { get; init; }
        public string TargetKey { get; init; } = string.Empty;
        public string TargetDisplayName { get; init; } = string.Empty;
        public bool HasImage { get; init; }
        public string ImagePath { get; init; } = string.Empty;
        public bool IsCapturing { get; init; }
        public bool IsError { get; init; }
        public bool CanRetry { get; init; }
        public bool IsSleeping { get; init; }
        public string Headline { get; init; } = "No screenshot captured yet";
        public string Detail { get; init; } = "Select a running stage or online Android device and click Capture Screenshot.";
        public string MetadataSummary { get; init; } = string.Empty;
        public string CapturedAtText { get; init; } = string.Empty;
        public bool AutoPreviewEnabled { get; init; }
        public string AutoPreviewStatusText { get; init; } = "Auto-preview (5 s): Off";
        public bool CanCapture { get; init; }
        public bool CanToggleAutoPreview { get; init; }
        public bool CanCopyOrSave { get; init; }
        public string LastActionFeedback { get; init; } = string.Empty;
        public LabTone Tone { get; init; } = LabThemeAdapter.ForPreviewError(isSleeping: false);
    }

    /// <summary>
    /// Pure-.NET composite controller synchronizing the resource strip, grouped target cards,
    /// and collapsible Live Screenshot Preview pane with strict default-OFF 5 s auto-preview.
    /// </summary>
    public sealed class LabManagerViewController : IDisposable
    {
        public const int DefaultPreviewPaneWidth = 420;
        public const int MinPreviewPaneWidth = 260;
        public const int MaxPreviewPaneWidth = 900;

        private readonly ILabManagerFeed feed;
        private readonly LabPreviewController previewController;
        private readonly bool ownsPreviewController;
        private readonly LabResourceStripController resourceStrip;
        private readonly LabTargetCardListController cardList;
        private readonly object gate = new object();

        private bool isPreviewPaneVisible;
        private int previewPaneWidth;
        private string lastActionFeedback = string.Empty;
        private LabPreviewPaneState previewState = LabPreviewPaneState.Empty;
        private int disposed;

        public LabManagerViewController(
            ILabManagerFeed feed,
            LabPreviewController previewController,
            ILabForeignOverrideConfirmer? overrideConfirmer = null,
            LabTargetFilter initialFilter = LabTargetFilter.All,
            bool initialPreviewPaneVisible = true,
            int initialPreviewPaneWidth = DefaultPreviewPaneWidth,
            string? initialSelectedTargetKey = null,
            bool ownsPreviewController = false)
        {
            this.feed = feed ?? throw new ArgumentNullException(nameof(feed));
            this.previewController = previewController ?? throw new ArgumentNullException(nameof(previewController));
            this.ownsPreviewController = ownsPreviewController;

            isPreviewPaneVisible = initialPreviewPaneVisible;
            previewPaneWidth = ClampPreviewPaneWidth(initialPreviewPaneWidth);

            // Section 7.1: opt-in 5-second auto-preview must always start OFF on view creation.
            this.previewController.SetAutoPreviewEnabled(false);
            this.previewController.SetPaneVisible(isPreviewPaneVisible);

            resourceStrip = new LabResourceStripController(this.feed);
            cardList = new LabTargetCardListController(this.feed, overrideConfirmer, initialFilter);

            if (!string.IsNullOrWhiteSpace(initialSelectedTargetKey))
            {
                _ = cardList.SelectTarget(initialSelectedTargetKey);
            }

            this.previewController.SelectTarget(cardList.SelectedCard?.Card);

            cardList.SelectedTargetChanged += OnSelectedTargetChanged;
            cardList.CaptureScreenshotRequested += OnCaptureScreenshotRequested;
            cardList.FilterChanged += OnFilterChanged;
            cardList.ActionCompleted += OnCardActionCompleted;
            resourceStrip.ActionCompleted += OnStripActionCompleted;
            this.previewController.StateChanged += OnPreviewStateChanged;
            this.previewController.CaptureCompleted += OnPreviewCaptureCompleted;

            RebuildPreviewState();
        }

        public event EventHandler? StateChanged;
        public event EventHandler<bool>? PreviewPaneVisibilityChanged;
        public event EventHandler<int>? PreviewPaneWidthChanged;
        public event EventHandler<LabTargetFilter>? FilterChanged;
        public event EventHandler<LabTargetCard?>? SelectedTargetChanged;
        public event EventHandler<string>? StatusFeedbackRaised;

        public LabResourceStripController ResourceStrip => resourceStrip;
        public LabTargetCardListController CardList => cardList;
        public LabPreviewController PreviewController => previewController;

        public bool IsPreviewPaneVisible
        {
            get { lock (gate) { return isPreviewPaneVisible; } }
        }

        public int PreviewPaneWidth
        {
            get { lock (gate) { return previewPaneWidth; } }
        }

        public LabPreviewPaneState PreviewState
        {
            get { lock (gate) { return previewState; } }
        }

        public static int ClampPreviewPaneWidth(int width)
        {
            return Math.Clamp(width, MinPreviewPaneWidth, MaxPreviewPaneWidth);
        }

        public void SetPreviewPaneVisible(bool visible)
        {
            ThrowIfDisposed();
            bool changed;
            lock (gate)
            {
                changed = isPreviewPaneVisible != visible;
                isPreviewPaneVisible = visible;
            }

            previewController.SetPaneVisible(visible);
            if (changed)
            {
                PreviewPaneVisibilityChanged?.Invoke(this, visible);
            }

            RebuildPreviewState();
            RaiseStateChanged();
        }

        public void TogglePreviewPane()
        {
            SetPreviewPaneVisible(!IsPreviewPaneVisible);
        }

        public void SetPreviewPaneWidth(int width)
        {
            ThrowIfDisposed();
            int clamped = ClampPreviewPaneWidth(width);
            bool changed;
            lock (gate)
            {
                changed = previewPaneWidth != clamped;
                previewPaneWidth = clamped;
            }

            if (changed)
            {
                PreviewPaneWidthChanged?.Invoke(this, clamped);
                RaiseStateChanged();
            }
        }

        public void SetWindowActive(bool active)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            previewController.SetWindowActive(active);
        }

        public void NotifyClosed()
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            previewController.NotifyPaneClosed();
        }

        public async Task<LabScreenshotResult> CaptureSelectedScreenshotAsync(CancellationToken ct = default)
        {
            ThrowIfDisposed();
            if (!IsPreviewPaneVisible)
            {
                SetPreviewPaneVisible(true);
            }

            LabTargetCard? selected = cardList.SelectedCard?.Card;
            previewController.SelectTarget(selected);
            LabScreenshotResult result = await previewController
                .CaptureNowAsync(isManualOwnerCapture: true, ct)
                .ConfigureAwait(false);

            string message = result.Ok
                ? $"Captured screenshot for '{result.TargetKey}'."
                : (!string.IsNullOrWhiteSpace(result.ErrorMessage) ? result.ErrorMessage : "Screenshot capture failed.");
            SetFeedback(message);
            RebuildPreviewState();
            RaiseStateChanged();
            return result;
        }

        public void SetAutoPreviewEnabled(bool enabled)
        {
            ThrowIfDisposed();
            if (enabled && !IsPreviewPaneVisible)
            {
                SetPreviewPaneVisible(true);
            }

            previewController.SetAutoPreviewEnabled(enabled);
            RebuildPreviewState();
            RaiseStateChanged();
        }

        public void ToggleAutoPreview()
        {
            SetAutoPreviewEnabled(!previewController.AutoPreviewEnabled);
        }

        public LabImageCopyResult CopyLatestImage(Func<string, PQShell.Modern.Surfaces.ImageMetadata?, bool>? clipboardWriter = null)
        {
            ThrowIfDisposed();
            LabImageCopyResult result = previewController.CopyLatestImage(clipboardWriter);
            SetFeedback(result.Message);
            RebuildPreviewState();
            RaiseStateChanged();
            return result;
        }

        public LabImageSaveResult SaveLatestImage(string destinationPath)
        {
            ThrowIfDisposed();
            LabImageSaveResult result = previewController.SaveLatestImage(destinationPath);
            SetFeedback(result.Message);
            RebuildPreviewState();
            RaiseStateChanged();
            return result;
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0)
            {
                return;
            }

            cardList.SelectedTargetChanged -= OnSelectedTargetChanged;
            cardList.CaptureScreenshotRequested -= OnCaptureScreenshotRequested;
            cardList.FilterChanged -= OnFilterChanged;
            cardList.ActionCompleted -= OnCardActionCompleted;
            resourceStrip.ActionCompleted -= OnStripActionCompleted;
            previewController.StateChanged -= OnPreviewStateChanged;
            previewController.CaptureCompleted -= OnPreviewCaptureCompleted;

            previewController.NotifyPaneClosed();
            resourceStrip.Dispose();
            cardList.Dispose();
            if (ownsPreviewController)
            {
                previewController.Dispose();
            }
        }

        private void OnSelectedTargetChanged(object? sender, LabTargetCard? target)
        {
            previewController.SelectTarget(target);
            SelectedTargetChanged?.Invoke(this, target);
            RebuildPreviewState();
            RaiseStateChanged();
        }

        private void OnCaptureScreenshotRequested(object? sender, LabTargetCard target)
        {
            Task<LabScreenshotResult> captureTask = CaptureSelectedScreenshotAsync();
            _ = captureTask.ContinueWith(t =>
            {
                _ = t.Exception;
            }, CancellationToken.None, TaskContinuationOptions.OnlyOnFaulted, TaskScheduler.Default);
        }

        private void OnFilterChanged(object? sender, LabTargetFilter filter)
        {
            FilterChanged?.Invoke(this, filter);
        }

        private void OnCardActionCompleted(object? sender, LabTargetActionEventArgs e)
        {
            if (!string.IsNullOrWhiteSpace(e.Message))
            {
                SetFeedback(e.Message);
                RebuildPreviewState();
                RaiseStateChanged();
            }
        }

        private void OnStripActionCompleted(object? sender, LabResourceStripActionEventArgs e)
        {
            if (!string.IsNullOrWhiteSpace(e.Message))
            {
                SetFeedback(e.Message);
                RebuildPreviewState();
                RaiseStateChanged();
            }
        }

        private void OnPreviewStateChanged(object? sender, LabPreviewStateChangedEventArgs e)
        {
            RebuildPreviewState();
            RaiseStateChanged();
        }

        private void OnPreviewCaptureCompleted(object? sender, LabScreenshotResult result)
        {
            if (!result.Ok && !string.IsNullOrWhiteSpace(result.ErrorMessage))
            {
                SetFeedback(result.ErrorMessage);
            }

            RebuildPreviewState();
            RaiseStateChanged();
        }

        private void RebuildPreviewState()
        {
            LabTargetCard? target = previewController.SelectedTarget ?? cardList.SelectedCard?.Card;
            LabScreenshotResult? latest = previewController.LatestResult;
            bool isCapturing = previewController.IsCapturing;
            bool autoEnabled = previewController.AutoPreviewEnabled;
            string pauseReason = previewController.AutoPreviewPauseReason;

            bool hasTarget = target != null;
            bool hasImage = latest != null && latest.Ok && !string.IsNullOrWhiteSpace(latest.ImagePath);
            bool isError = latest != null && !latest.Ok && !latest.Cancelled;
            bool isSleeping = (latest?.ObservedTargetState == LabTargetState.Sleeping) ||
                              (target != null && target.State == LabTargetState.Sleeping);

            string targetName = target == null
                ? string.Empty
                : (string.IsNullOrWhiteSpace(target.DisplayName) ? target.Key : target.DisplayName);

            bool canCapture = hasTarget &&
                              !isCapturing &&
                              target!.SupportsScreenshot &&
                              target.Group != LabTargetGroup.BrowserProfiles &&
                              target.State != LabTargetState.Sleeping &&
                              target.State != LabTargetState.Offline &&
                              target.State != LabTargetState.Unreachable &&
                              !target.Key.StartsWith("avd:", StringComparison.OrdinalIgnoreCase);

            bool canToggleAuto = hasTarget && canCapture && target!.State != LabTargetState.OwnerHeld;

            string headline;
            string detail;
            if (!hasTarget)
            {
                headline = "No target selected";
                detail = "Select a running Windows stage or online Android device to preview its screen.";
            }
            else if (isCapturing)
            {
                headline = "Capturing screenshot..";
                detail = $"Requesting live image from '{targetName}'.";
            }
            else if (hasImage)
            {
                headline = targetName;
                detail = string.Empty;
            }
            else if (isError)
            {
                headline = isSleeping ? "Target is sleeping" : "Could not capture screenshot";
                detail = !string.IsNullOrWhiteSpace(latest!.ErrorMessage)
                    ? latest.ErrorMessage
                    : "Check that the target is running and connected, then click Retry.";
            }
            else if (isSleeping)
            {
                headline = "Target is sleeping";
                detail = "Screenshot preview never wakes sleeping VMs automatically. Wake the stage first to capture a screen.";
            }
            else if (!target!.SupportsScreenshot || target.Group == LabTargetGroup.BrowserProfiles)
            {
                headline = "Preview not supported";
                detail = $"'{targetName}' does not expose screenshot capture.";
            }
            else
            {
                headline = "No screenshot captured yet";
                detail = $"Click Capture Screenshot to view '{targetName}'.";
            }

            string metaSummary = hasImage && latest!.Metadata != null ? latest.Metadata.FormatSummary() : string.Empty;
            string capturedAt = hasImage && latest!.CapturedAt != default
                ? latest.CapturedAt.ToLocalTime().ToString("HH:mm:ss", CultureInfo.InvariantCulture)
                : string.Empty;

            string autoText = autoEnabled
                ? "Auto-preview (5 s): On"
                : (!string.IsNullOrWhiteSpace(pauseReason)
                    ? "Auto-preview (5 s): Off - " + pauseReason
                    : "Auto-preview (5 s): Off");

            lock (gate)
            {
                previewState = new LabPreviewPaneState
                {
                    HasTarget = hasTarget,
                    TargetKey = target?.Key ?? string.Empty,
                    TargetDisplayName = targetName,
                    HasImage = hasImage,
                    ImagePath = hasImage ? latest!.ImagePath : string.Empty,
                    IsCapturing = isCapturing,
                    IsError = isError,
                    CanRetry = isError && latest!.RetrySuggested && canCapture,
                    IsSleeping = isSleeping,
                    Headline = headline,
                    Detail = detail,
                    MetadataSummary = metaSummary,
                    CapturedAtText = capturedAt,
                    AutoPreviewEnabled = autoEnabled,
                    AutoPreviewStatusText = autoText,
                    CanCapture = canCapture,
                    CanToggleAutoPreview = canToggleAuto || autoEnabled,
                    CanCopyOrSave = previewController.CanCopyOrSave,
                    LastActionFeedback = lastActionFeedback,
                    Tone = LabThemeAdapter.ForPreviewError(isSleeping),
                };
            }
        }

        private void SetFeedback(string message)
        {
            string normalized = message ?? string.Empty;
            lock (gate)
            {
                lastActionFeedback = normalized;
            }

            if (normalized.Length > 0)
            {
                StatusFeedbackRaised?.Invoke(this, normalized);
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
                throw new ObjectDisposedException(nameof(LabManagerViewController));
            }
        }
    }

#if !PQSHELL_LAB_CORE_ONLY
    internal sealed class LabPreviewStatusOverlayElement : FrameworkElement
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private LabPreviewPaneState model = LabPreviewPaneState.Empty;

        public LabPreviewStatusOverlayElement(PqKitHost host, RichSurfacePaletteResolver resolver)
        {
            this.host = host;
            this.resolver = resolver;
            ClipToBounds = true;
            IsHitTestVisible = false;
            AutomationProperties.SetName(this, "Screenshot preview state");
            AutomationProperties.SetAutomationId(this, "pq.lab.preview.status-overlay");
        }

        public void Update(LabPreviewPaneState nextModel)
        {
            model = nextModel ?? LabPreviewPaneState.Empty;
            Visibility = model.HasImage ? Visibility.Collapsed : Visibility.Visible;
            InvalidateVisual();
        }

        protected override void OnRender(DrawingContext dc)
        {
            if (model.HasImage || ActualWidth <= 8 || ActualHeight <= 8)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            Brush? bg = resolver.ResolveBrush(this, "SurfaceSunken");
            Brush? ink = model.IsError
                ? resolver.ResolveBrush(this, model.Tone.InkRole)
                : resolver.ResolveBrush(this, "TextPrimary");
            Brush? muted = resolver.ResolveBrush(this, "TextMuted");

            dc.DrawRectangle(bg, null, new Rect(0, 0, ActualWidth, ActualHeight));

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var bold = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var body = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            double maxW = Math.Max(40.0, ActualWidth - m.Gutter * 2);
            string head = model.IsError ? model.Tone.Badge + " " + model.Headline : model.Headline;
            var headFt = new FormattedText(head, host.UiCulture, FlowDirection.LeftToRight, bold, m.TitleTextSize, ink, ppd)
            {
                MaxTextWidth = maxW,
                TextAlignment = TextAlignment.Center,
            };
            var detailFt = new FormattedText(model.Detail, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, muted, ppd)
            {
                MaxTextWidth = maxW,
                TextAlignment = TextAlignment.Center,
            };

            double totalH = headFt.Height + m.Gap + detailFt.Height;
            double y = Math.Max(m.Gutter, (ActualHeight - totalH) / 2.0);
            dc.DrawText(headFt, new Point(m.Gutter, y));
            dc.DrawText(detailFt, new Point(m.Gutter, y + headFt.Height + m.Gap));
        }
    }

    internal sealed class LabPreviewMetadataElement : FrameworkElement
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private LabPreviewPaneState model = LabPreviewPaneState.Empty;

        public LabPreviewMetadataElement(PqKitHost host, RichSurfacePaletteResolver resolver)
        {
            this.host = host;
            this.resolver = resolver;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Screenshot metadata and auto-preview status");
            AutomationProperties.SetAutomationId(this, "pq.lab.preview.metadata");
        }

        public void Update(LabPreviewPaneState nextModel)
        {
            model = nextModel ?? LabPreviewPaneState.Empty;
            InvalidateMeasure();
            InvalidateVisual();
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 360.0 : availableSize.Width;
            double lineH = Math.Max(16.0, m.SmallTextSize + 4.0);
            int rows = !string.IsNullOrWhiteSpace(model.LastActionFeedback) ? 3 : 2;
            return new Size(width, m.Gap * 2 + rows * lineH);
        }

        protected override void OnRender(DrawingContext dc)
        {
            if (ActualWidth <= 4 || ActualHeight <= 4)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            Brush? textPrimary = resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = resolver.ResolveBrush(this, "TextMuted");
            Brush? infoInk = resolver.ResolveBrush(this, "InfoInk");

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var body = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            double maxW = Math.Max(20.0, ActualWidth - m.Gutter * 2);
            double lineH = Math.Max(16.0, m.SmallTextSize + 4.0);
            double y = m.Gap;

            string line1 = model.HasImage
                ? (string.IsNullOrWhiteSpace(model.MetadataSummary)
                    ? model.TargetDisplayName
                    : $"{model.TargetDisplayName} | {model.MetadataSummary}")
                : (model.HasTarget ? model.TargetDisplayName : "No target selected");
            if (!string.IsNullOrWhiteSpace(model.CapturedAtText))
            {
                line1 += " | " + model.CapturedAtText;
            }

            var ft1 = new FormattedText(line1, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textPrimary, ppd)
            {
                MaxTextWidth = maxW,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(ft1, new Point(m.Gutter, y));
            y += lineH;

            Brush? autoBrush = model.AutoPreviewEnabled ? infoInk : textMuted;
            var ft2 = new FormattedText(model.AutoPreviewStatusText, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, autoBrush, ppd)
            {
                MaxTextWidth = maxW,
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(ft2, new Point(m.Gutter, y));

            if (!string.IsNullOrWhiteSpace(model.LastActionFeedback))
            {
                y += lineH;
                var ft3 = new FormattedText(model.LastActionFeedback, host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                {
                    MaxTextWidth = maxW,
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis,
                };
                dc.DrawText(ft3, new Point(m.Gutter, y));
            }
        }
    }

    /// <summary>
    /// Composite WPF + Sza.UiKit 0.19.1 master-detail Lab Control Center view combining
    /// <see cref="LabResourceStripControl"/>, <see cref="LabTargetCardListControl"/>,
    /// and a collapsible right screenshot preview pane backed by <see cref="ImagePreviewHost"/>.
    /// </summary>
    public sealed class LabManagerView : DockPanel, IDisposable
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly LabManagerViewController controller;
        private readonly bool ownsController;
        private readonly LabResourceStripControl resourceStrip;
        private readonly LabTargetCardListControl cardList;
        private readonly ImagePreviewHost imagePreviewHost;
        private readonly FrameworkElement imagePreviewElement;
        private readonly LabPreviewStatusOverlayElement statusOverlay;
        private readonly LabPreviewMetadataElement metadataElement;
        private readonly KitCommandBar previewCommands;
        private readonly KitSplit split;
        private string loadedImagePath = string.Empty;
        private bool disposed;

        public LabManagerView(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            ILabManagerFeed feed,
            LabPreviewController previewController,
            ILabForeignOverrideConfirmer? overrideConfirmer = null,
            LabTargetFilter initialFilter = LabTargetFilter.All,
            bool initialPreviewPaneVisible = true,
            int initialPreviewPaneWidth = LabManagerViewController.DefaultPreviewPaneWidth,
            string? initialSelectedTargetKey = null,
            LabManagerViewController? controller = null)
        {
            this.host = host ?? throw new ArgumentNullException(nameof(host));
            this.resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));

            if (controller != null)
            {
                this.controller = controller;
                ownsController = false;
            }
            else
            {
                ILabForeignOverrideConfirmer confirmer = overrideConfirmer ?? new LabForeignOverrideDialogConfirmer(() => Window.GetWindow(this));
                this.controller = new LabManagerViewController(
                    feed,
                    previewController,
                    confirmer,
                    initialFilter,
                    initialPreviewPaneVisible,
                    initialPreviewPaneWidth,
                    initialSelectedTargetKey);
                ownsController = true;
            }

            LastChildFill = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Test Lab Control Center");
            AutomationProperties.SetAutomationId(this, "pq.lab.manager-view");

            resourceStrip = new LabResourceStripControl(
                this.host,
                this.resolver,
                feed,
                isPreviewVisible: () => this.controller.IsPreviewPaneVisible,
                onTogglePreview: () => this.controller.TogglePreviewPane(),
                controller: this.controller.ResourceStrip);
            DockPanel.SetDock(resourceStrip, Dock.Top);
            Children.Add(resourceStrip);

            cardList = new LabTargetCardListControl(
                this.host,
                this.resolver,
                feed,
                overrideConfirmer,
                initialFilter,
                controller: this.controller.CardList);

            imagePreviewHost = new ImagePreviewHost(this.host, "lab-live-preview", "Lab screenshot preview");
            imagePreviewElement = imagePreviewHost.CreateElement();
            statusOverlay = new LabPreviewStatusOverlayElement(this.host, this.resolver);
            metadataElement = new LabPreviewMetadataElement(this.host, this.resolver);

            var previewCmdList = new[]
            {
                new KitCommand("lab.preview.capture", "Capture Screenshot", async ctx =>
                {
                    _ = await this.controller.CaptureSelectedScreenshotAsync().ConfigureAwait(true);
                })
                {
                    Glyph = LabThemeAdapter.GlyphScreenshot,
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    CanRun = _ => this.controller.PreviewState.CanCapture,
                    Description = "Capture a live screenshot from the selected target.",
                },
                new KitCommand("lab.preview.auto", "Auto-preview (5 s)", ctx =>
                {
                    this.controller.ToggleAutoPreview();
                    return Task.CompletedTask;
                })
                {
                    Glyph = LabThemeAdapter.GlyphRefresh,
                    Place = CommandPlace.Bar,
                    Checked = () => this.controller.PreviewState.AutoPreviewEnabled,
                    CanRun = _ => this.controller.PreviewState.CanToggleAutoPreview,
                    Description = "Opt-in 5-second auto-refresh while the preview pane stays open (default OFF).",
                },
                new KitCommand("lab.preview.copy", "Copy Image", ctx =>
                {
                    _ = this.controller.CopyLatestImage(CopyPngFileToWpfClipboard);
                    return Task.CompletedTask;
                })
                {
                    Glyph = LabThemeAdapter.GlyphCopy,
                    Place = CommandPlace.Bar,
                    CanRun = _ => this.controller.PreviewState.CanCopyOrSave,
                    Description = "Copy the captured screenshot to the clipboard.",
                },
                new KitCommand("lab.preview.save", "Save Image..", ctx =>
                {
                    SaveLatestImageViaDialog();
                    return Task.CompletedTask;
                })
                {
                    Glyph = LabThemeAdapter.GlyphOpen,
                    Place = CommandPlace.Bar,
                    CanRun = _ => this.controller.PreviewState.CanCopyOrSave,
                    Description = "Save the captured screenshot as a PNG file.",
                },
                new KitCommand("lab.preview.retry", "Retry", async ctx =>
                {
                    _ = await this.controller.CaptureSelectedScreenshotAsync().ConfigureAwait(true);
                })
                {
                    Glyph = LabThemeAdapter.GlyphRefresh,
                    Place = CommandPlace.Bar,
                    Visible = () => this.controller.PreviewState.CanRetry,
                    CanRun = _ => this.controller.PreviewState.CanCapture,
                    Description = "Retry screenshot capture.",
                },
                new KitCommand("lab.preview.hide", "Hide Preview", ctx =>
                {
                    this.controller.SetPreviewPaneVisible(false);
                    return Task.CompletedTask;
                })
                {
                    Glyph = LabThemeAdapter.GlyphClose,
                    Place = CommandPlace.Bar,
                    Description = "Collapse the live screenshot preview pane (pauses auto-preview).",
                },
            };

            previewCommands = new KitCommandBar(
                previewCmdList,
                () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true,
            };
            AutomationProperties.SetName(previewCommands, "Live screenshot preview actions");
            AutomationProperties.SetAutomationId(previewCommands, "pq.lab.preview.commands");

            var previewHeader = new KitBarSurface(hairlineAtTop: false) { Child = previewCommands };
            var previewFooter = new KitBarSurface(hairlineAtTop: true) { Child = metadataElement };

            var previewBody = new Grid();
            previewBody.Children.Add(imagePreviewElement);
            previewBody.Children.Add(statusOverlay);

            var previewPane = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(previewHeader, Dock.Top);
            DockPanel.SetDock(previewFooter, Dock.Bottom);
            previewPane.Children.Add(previewHeader);
            previewPane.Children.Add(previewFooter);
            previewPane.Children.Add(previewBody);
            AutomationProperties.SetName(previewPane, "Live screenshot preview pane");
            AutomationProperties.SetAutomationId(previewPane, "pq.lab.preview.pane");

            double initialRatio = ComputeSplitRatio(this.controller.PreviewPaneWidth, 1080.0);
            split = new KitSplit
            {
                First = cardList,
                Second = previewPane,
                Ratio = initialRatio,
                SecondVisible = this.controller.IsPreviewPaneVisible,
            };
            Children.Add(split);

            this.controller.StateChanged += OnControllerStateChanged;
            this.controller.PreviewPaneVisibilityChanged += OnPreviewVisibilityChanged;
            this.resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
            SyncView();
        }

        public LabManagerViewController Controller => controller;
        public LabResourceStripControl ResourceStripControl => resourceStrip;
        public LabTargetCardListControl CardListControl => cardList;
        public ImagePreviewHost PreviewHost => imagePreviewHost;

        public void Dispose()
        {
            if (disposed)
            {
                return;
            }

            disposed = true;
            controller.StateChanged -= OnControllerStateChanged;
            controller.PreviewPaneVisibilityChanged -= OnPreviewVisibilityChanged;
            resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
            imagePreviewHost.Dispose();
            resourceStrip.Dispose();
            cardList.Dispose();
            if (ownsController)
            {
                controller.Dispose();
            }
        }

        private static double ComputeSplitRatio(int previewWidth, double totalWidth)
        {
            double safeTotal = Math.Max(640.0, totalWidth);
            double clamped = LabManagerViewController.ClampPreviewPaneWidth(previewWidth);
            return Math.Clamp(1.0 - (clamped / safeTotal), 0.35, 0.80);
        }

        private static bool CopyPngFileToWpfClipboard(string imagePath, PQShell.Modern.Surfaces.ImageMetadata? metadata)
        {
            _ = metadata;
            try
            {
                var bmp = new BitmapImage();
                using (var fs = new FileStream(imagePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                {
                    bmp.BeginInit();
                    bmp.CacheOption = BitmapCacheOption.OnLoad;
                    bmp.StreamSource = fs;
                    bmp.EndInit();
                    bmp.Freeze();
                }

                Clipboard.SetImage(bmp);
                return true;
            }
            catch (ExternalException)
            {
                return false;
            }
            catch (IOException)
            {
                return false;
            }
        }

        private void SaveLatestImageViaDialog()
        {
            LabPreviewPaneState state = controller.PreviewState;
            if (!state.CanCopyOrSave)
            {
                return;
            }

            string suggested = string.IsNullOrWhiteSpace(state.TargetDisplayName)
                ? "lab-screenshot.png"
                : state.TargetDisplayName + ".png";
            foreach (char invalid in Path.GetInvalidFileNameChars())
            {
                suggested = suggested.Replace(invalid, '_');
            }

            var dlg = new SaveFileDialog
            {
                Title = "Save screenshot",
                Filter = "PNG image (*.png)|*.png",
                DefaultExt = ".png",
                AddExtension = true,
                FileName = suggested,
            };
            if (dlg.ShowDialog() == true)
            {
                _ = controller.SaveLatestImage(dlg.FileName);
            }
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncView);
        }

        private void OnPreviewVisibilityChanged(object? sender, bool visible)
        {
            RunOnUi(() =>
            {
                split.SecondVisible = visible;
                resourceStrip.RefreshCommands();
            });
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                statusOverlay.InvalidateVisual();
                metadataElement.InvalidateMeasure();
                metadataElement.InvalidateVisual();
            });
        }

        private void SyncView()
        {
            LabPreviewPaneState state = controller.PreviewState;
            split.SecondVisible = controller.IsPreviewPaneVisible;

            if (state.HasImage)
            {
                if (!string.Equals(loadedImagePath, state.ImagePath, StringComparison.OrdinalIgnoreCase))
                {
                    try
                    {
                        imagePreviewHost.LoadFile(state.ImagePath);
                        loadedImagePath = state.ImagePath;
                    }
                    catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is NotSupportedException || ex is InvalidOperationException)
                    {
                        loadedImagePath = string.Empty;
                        imagePreviewHost.SetImage(null, new PQShell.Modern.Surfaces.ImageMetadata());
                    }
                }
            }
            else if (loadedImagePath.Length > 0)
            {
                loadedImagePath = string.Empty;
                imagePreviewHost.SetImage(null, new PQShell.Modern.Surfaces.ImageMetadata());
            }

            statusOverlay.Update(state);
            metadataElement.Update(state);
            previewCommands.Refresh();
            resourceStrip.RefreshCommands();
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
