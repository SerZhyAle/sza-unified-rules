#nullable enable
// CANONR-1050 (child 3/5 of CANONR-0940): preview state controller with strictly opt-in
// 5-second auto-preview (default OFF), non-overlapping single-shot scheduling, automatic pause
// on pane close / window deactivate / target switch / sleeping or error states, and Copy/Save helpers.
// Pure .NET, strictly read-only on disk: zero WPF, zero network/sockets, zero direct file writes,
// zero process launches.
using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Surfaces;

namespace PQShell.Modern.Lab
{
    /// <summary>One-shot timer handle returned by <see cref="ILabPreviewTimerFactory"/>.</summary>
    public interface ILabPreviewTimer : IDisposable
    {
    }

    /// <summary>Injectable single-shot timer factory for deterministic auto-preview lifecycle testing.</summary>
    public interface ILabPreviewTimerFactory
    {
        IDisposable ScheduleOnce(TimeSpan delay, Action callback);
    }

    /// <summary>Default single-shot timer factory backed by <see cref="Timer"/>.</summary>
    public sealed class SystemLabPreviewTimerFactory : ILabPreviewTimerFactory
    {
        private sealed class OneShotHandle : ILabPreviewTimer
        {
            private Timer? timer;

            public OneShotHandle(TimeSpan delay, Action callback)
            {
                timer = new Timer(_ =>
                {
                    Timer? current = Interlocked.Exchange(ref timer, null);
                    current?.Dispose();
                    callback();
                }, null, delay, Timeout.InfiniteTimeSpan);
            }

            public void Dispose()
            {
                Timer? current = Interlocked.Exchange(ref timer, null);
                current?.Dispose();
            }
        }

        public IDisposable ScheduleOnce(TimeSpan delay, Action callback)
        {
            if (callback == null)
            {
                throw new ArgumentNullException(nameof(callback));
            }

            TimeSpan safeDelay = delay > TimeSpan.Zero ? delay : TimeSpan.FromMilliseconds(1);
            return new OneShotHandle(safeDelay, callback);
        }
    }

    /// <summary>Snapshot payload published when <see cref="LabPreviewController.StateChanged"/> fires.</summary>
    public sealed class LabPreviewStateChangedEventArgs : EventArgs
    {
        public LabPreviewStateChangedEventArgs(
            string reason,
            LabTargetCard? selectedTarget,
            LabScreenshotResult? latestResult,
            bool isCapturing,
            bool autoPreviewEnabled,
            string autoPreviewPauseReason)
        {
            Reason = reason ?? string.Empty;
            SelectedTarget = selectedTarget;
            LatestResult = latestResult;
            IsCapturing = isCapturing;
            AutoPreviewEnabled = autoPreviewEnabled;
            AutoPreviewPauseReason = autoPreviewPauseReason ?? string.Empty;
        }

        public string Reason { get; }
        public LabTargetCard? SelectedTarget { get; }
        public LabScreenshotResult? LatestResult { get; }
        public bool IsCapturing { get; }
        public bool AutoPreviewEnabled { get; }
        public string AutoPreviewPauseReason { get; }
    }

    /// <summary>Optional configuration for <see cref="LabPreviewController"/>.</summary>
    public sealed class LabPreviewControllerOptions
    {
        public ImagePreviewSurfaceController? SurfaceController { get; init; }
        public ILabPreviewTimerFactory? TimerFactory { get; init; }
        public Func<string, ImageMetadata?, bool>? CopyImageToClipboard { get; init; }
        public bool OwnsScreenshotService { get; init; }
        public bool InitialPaneVisible { get; init; } = true;
        public bool InitialWindowActive { get; init; } = true;
    }

    /// <summary>
    /// Coordinates the Lab live screenshot preview pane and its opt-in 5-second auto-preview toggle.
    /// Auto-preview always starts OFF, schedules the next tick only after the active capture ends,
    /// and pauses automatically when hidden, deactivated, retargeted, or encountering offline/sleeping errors.
    /// </summary>
    public sealed class LabPreviewController : IDisposable
    {
        public const int AutoPreviewIntervalMs = 5000;

        private readonly object gate = new object();
        private readonly LabScreenshotService screenshotService;
        private readonly ImagePreviewSurfaceController surfaceController;
        private readonly ILabPreviewTimerFactory timerFactory;
        private readonly Func<string, ImageMetadata?, bool>? defaultClipboardWriter;
        private readonly bool ownsScreenshotService;

        private LabTargetCard? selectedTarget;
        private LabScreenshotResult? latestResult;
        private bool isCapturing;
        private bool autoPreviewEnabled;
        private bool isPaneVisible;
        private bool isWindowActive;
        private string autoPreviewPauseReason = string.Empty;
        private string statusMessage = "Select a running stage or online Android device to capture a screenshot.";
        private long targetGeneration;
        private IDisposable? pendingTimer;
        private CancellationTokenSource? activeCaptureCts;
        private Task activeCaptureTask = Task.CompletedTask;
        private int disposed;

        public LabPreviewController(
            LabScreenshotService screenshotService,
            LabPreviewControllerOptions? options = null)
        {
            this.screenshotService = screenshotService ?? throw new ArgumentNullException(nameof(screenshotService));
            LabPreviewControllerOptions cfg = options ?? new LabPreviewControllerOptions();
            surfaceController = cfg.SurfaceController ?? new ImagePreviewSurfaceController("lab-preview", "Lab screenshot preview");
            timerFactory = cfg.TimerFactory ?? new SystemLabPreviewTimerFactory();
            defaultClipboardWriter = cfg.CopyImageToClipboard;
            ownsScreenshotService = cfg.OwnsScreenshotService;
            isPaneVisible = cfg.InitialPaneVisible;
            isWindowActive = cfg.InitialWindowActive;
            autoPreviewEnabled = false;
        }

        public TimeSpan AutoPreviewInterval => TimeSpan.FromMilliseconds(AutoPreviewIntervalMs);
        public ImagePreviewSurfaceController SurfaceController => surfaceController;

        public LabTargetCard? SelectedTarget
        {
            get { lock (gate) { return selectedTarget; } }
        }

        public LabScreenshotResult? LatestResult
        {
            get { lock (gate) { return latestResult; } }
        }

        public bool IsCapturing
        {
            get { lock (gate) { return isCapturing; } }
        }

        public bool AutoPreviewEnabled
        {
            get { lock (gate) { return autoPreviewEnabled; } }
        }

        public bool IsPaneVisible
        {
            get { lock (gate) { return isPaneVisible; } }
        }

        public bool IsWindowActive
        {
            get { lock (gate) { return isWindowActive; } }
        }

        public string AutoPreviewPauseReason
        {
            get { lock (gate) { return autoPreviewPauseReason; } }
        }

        public string StatusMessage
        {
            get { lock (gate) { return statusMessage; } }
        }

        public bool CanCopyOrSave
        {
            get
            {
                lock (gate)
                {
                    return latestResult != null &&
                           latestResult.Ok &&
                           !string.IsNullOrWhiteSpace(latestResult.ImagePath);
                }
            }
        }

        public Task ActiveCaptureTask
        {
            get { lock (gate) { return activeCaptureTask; } }
        }

        public event EventHandler<LabPreviewStateChangedEventArgs>? StateChanged;
        public event EventHandler<LabScreenshotResult>? CaptureCompleted;

        public void SelectTarget(LabTargetCard? target)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            IDisposable? timerToDispose = null;
            CancellationTokenSource? ctsToCancel = null;
            bool clearSurface = false;
            LabPreviewStateChangedEventArgs? args;

            lock (gate)
            {
                string oldKey = selectedTarget?.Key ?? string.Empty;
                string newKey = target?.Key ?? string.Empty;
                bool keyChanged = !string.Equals(oldKey, newKey, StringComparison.OrdinalIgnoreCase);

                if (keyChanged)
                {
                    targetGeneration++;
                    selectedTarget = target;
                    latestResult = null;
                    clearSurface = true;
                    timerToDispose = DetachPendingTimerLocked();
                    ctsToCancel = activeCaptureCts;
                    activeCaptureCts = null;

                    if (autoPreviewEnabled)
                    {
                        autoPreviewEnabled = false;
                        autoPreviewPauseReason = "Auto-preview paused because the selected target changed.";
                    }
                    else
                    {
                        autoPreviewPauseReason = string.Empty;
                    }

                    statusMessage = target == null
                        ? "Select a running stage or online Android device to capture a screenshot."
                        : $"Ready to capture '{DisplayTargetName(target)}'.";

                    args = BuildEventArgsLocked("target-changed");
                }
                else
                {
                    selectedTarget = target;
                    string? pauseReason = target == null ? "No target is selected." : GetAutoPreviewBlockReason(target);
                    if (autoPreviewEnabled && pauseReason != null)
                    {
                        autoPreviewEnabled = false;
                        autoPreviewPauseReason = $"Auto-preview paused: {pauseReason}";
                        statusMessage = autoPreviewPauseReason;
                        timerToDispose = DetachPendingTimerLocked();
                        ctsToCancel = activeCaptureCts;
                        activeCaptureCts = null;
                        args = BuildEventArgsLocked("target-state-paused");
                    }
                    else
                    {
                        args = null;
                    }
                }
            }

            timerToDispose?.Dispose();
            TryCancel(ctsToCancel);
            if (clearSurface)
            {
                surfaceController.SetMetadata(new ImageMetadata());
            }

            if (args != null)
            {
                RaiseStateChanged(args);
            }
        }

        public void SetPaneVisible(bool visible)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            IDisposable? timerToDispose = null;
            CancellationTokenSource? ctsToCancel = null;
            LabPreviewStateChangedEventArgs args;

            lock (gate)
            {
                if (isPaneVisible == visible)
                {
                    return;
                }

                isPaneVisible = visible;
                if (!visible)
                {
                    timerToDispose = DetachPendingTimerLocked();
                    ctsToCancel = activeCaptureCts;
                    activeCaptureCts = null;
                    if (autoPreviewEnabled)
                    {
                        autoPreviewEnabled = false;
                        autoPreviewPauseReason = "Auto-preview paused because the preview pane was closed.";
                        statusMessage = autoPreviewPauseReason;
                    }
                }

                args = BuildEventArgsLocked(visible ? "pane-shown" : "pane-hidden");
            }

            timerToDispose?.Dispose();
            TryCancel(ctsToCancel);
            RaiseStateChanged(args);
        }

        public void NotifyPaneClosed()
        {
            SetPaneVisible(false);
        }

        public void SetWindowActive(bool active)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            IDisposable? timerToDispose = null;
            CancellationTokenSource? ctsToCancel = null;
            LabPreviewStateChangedEventArgs args;

            lock (gate)
            {
                if (isWindowActive == active)
                {
                    return;
                }

                isWindowActive = active;
                if (!active)
                {
                    timerToDispose = DetachPendingTimerLocked();
                    ctsToCancel = activeCaptureCts;
                    activeCaptureCts = null;
                    if (autoPreviewEnabled)
                    {
                        autoPreviewEnabled = false;
                        autoPreviewPauseReason = "Auto-preview paused because the window is inactive.";
                        statusMessage = autoPreviewPauseReason;
                    }
                }

                args = BuildEventArgsLocked(active ? "window-activated" : "window-deactivated");
            }

            timerToDispose?.Dispose();
            TryCancel(ctsToCancel);
            RaiseStateChanged(args);
        }

        public void SetAutoPreviewEnabled(bool enabled)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            IDisposable? timerToDispose = null;
            CancellationTokenSource? ctsToCancel = null;
            IDisposable? newTimer = null;
            bool scheduleNow = false;
            long scheduledGeneration = 0;
            LabPreviewStateChangedEventArgs args;

            lock (gate)
            {
                if (!enabled)
                {
                    timerToDispose = DetachPendingTimerLocked();
                    ctsToCancel = activeCaptureCts;
                    activeCaptureCts = null;
                    autoPreviewEnabled = false;
                    autoPreviewPauseReason = string.Empty;
                    args = BuildEventArgsLocked("auto-preview-disabled");
                }
                else
                {
                    string? blockReason = GetEnableBlockReasonLocked();
                    if (blockReason != null)
                    {
                        timerToDispose = DetachPendingTimerLocked();
                        autoPreviewEnabled = false;
                        autoPreviewPauseReason = blockReason;
                        statusMessage = blockReason;
                        args = BuildEventArgsLocked("auto-preview-refused");
                    }
                    else
                    {
                        timerToDispose = DetachPendingTimerLocked();
                        autoPreviewEnabled = true;
                        autoPreviewPauseReason = string.Empty;
                        statusMessage = "Auto-preview enabled (5 s interval).";
                        if (!isCapturing)
                        {
                            scheduleNow = true;
                            scheduledGeneration = targetGeneration;
                        }

                        args = BuildEventArgsLocked("auto-preview-enabled");
                    }
                }
            }

            timerToDispose?.Dispose();
            TryCancel(ctsToCancel);

            if (scheduleNow)
            {
                newTimer = timerFactory.ScheduleOnce(AutoPreviewInterval, () => OnAutoPreviewTick(scheduledGeneration));
                AttachPendingTimer(newTimer, scheduledGeneration);
            }

            RaiseStateChanged(args);
        }

        public Task<LabScreenshotResult> CaptureNowAsync(
            bool isManualOwnerCapture = true,
            CancellationToken ct = default)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                throw new ObjectDisposedException(nameof(LabPreviewController));
            }

            return ExecuteCaptureAsync(isManualOwnerCapture, fromAutoTimer: false, ct);
        }

        public LabImageSaveResult SaveLatestImage(string destinationPath)
        {
            LabScreenshotResult? snapshot;
            lock (gate)
            {
                snapshot = latestResult;
            }

            if (snapshot == null || !snapshot.Ok || string.IsNullOrWhiteSpace(snapshot.ImagePath))
            {
                return new LabImageSaveResult
                {
                    Ok = false,
                    DestinationPath = destinationPath ?? string.Empty,
                    Message = "Capture a screenshot first before saving.",
                };
            }

            return LabScreenshotService.SaveImageToFile(snapshot.ImagePath, destinationPath);
        }

        public LabImageCopyResult CopyLatestImage(Func<string, ImageMetadata?, bool>? clipboardWriter = null)
        {
            LabScreenshotResult? snapshot;
            lock (gate)
            {
                snapshot = latestResult;
            }

            if (snapshot == null || !snapshot.Ok || string.IsNullOrWhiteSpace(snapshot.ImagePath))
            {
                return new LabImageCopyResult
                {
                    Ok = false,
                    Message = "Capture a screenshot first before copying.",
                };
            }

            if (!File.Exists(snapshot.ImagePath))
            {
                return new LabImageCopyResult
                {
                    Ok = false,
                    ImagePath = snapshot.ImagePath,
                    Metadata = snapshot.Metadata,
                    Message = "The captured screenshot file is no longer available. Capture a new screenshot first.",
                };
            }

            Func<string, ImageMetadata?, bool>? writer = clipboardWriter ?? defaultClipboardWriter;
            if (writer == null)
            {
                return new LabImageCopyResult
                {
                    Ok = false,
                    ImagePath = snapshot.ImagePath,
                    Metadata = snapshot.Metadata,
                    Message = "No clipboard handler is configured for image copy.",
                };
            }

            try
            {
                bool copied = writer(snapshot.ImagePath, snapshot.Metadata);
                return new LabImageCopyResult
                {
                    Ok = copied,
                    ImagePath = snapshot.ImagePath,
                    Metadata = snapshot.Metadata,
                    Message = copied
                        ? "Copied screenshot to clipboard."
                        : "Could not copy the screenshot to the clipboard.",
                };
            }
            catch (Exception ex)
            {
                return new LabImageCopyResult
                {
                    Ok = false,
                    ImagePath = snapshot.ImagePath,
                    Metadata = snapshot.Metadata,
                    Message = $"Could not copy the screenshot to the clipboard: {ex.Message}",
                };
            }
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0)
            {
                return;
            }

            IDisposable? timerToDispose;
            CancellationTokenSource? ctsToCancel;
            lock (gate)
            {
                targetGeneration++;
                autoPreviewEnabled = false;
                autoPreviewPauseReason = "Preview controller was disposed.";
                timerToDispose = DetachPendingTimerLocked();
                ctsToCancel = activeCaptureCts;
                activeCaptureCts = null;
            }

            timerToDispose?.Dispose();
            TryCancel(ctsToCancel);
            if (ownsScreenshotService)
            {
                screenshotService.Dispose();
            }
        }

        private void OnAutoPreviewTick(long expectedGeneration)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            lock (gate)
            {
                if (!autoPreviewEnabled ||
                    !isPaneVisible ||
                    !isWindowActive ||
                    expectedGeneration != targetGeneration ||
                    isCapturing)
                {
                    return;
                }
            }

            Task<LabScreenshotResult> tickTask = ExecuteCaptureAsync(isManualOwnerCapture: false, fromAutoTimer: true, CancellationToken.None);
            _ = tickTask.ContinueWith(t =>
            {
                _ = t.Exception;
            }, CancellationToken.None, TaskContinuationOptions.OnlyOnFaulted, TaskScheduler.Default);
        }

        private async Task<LabScreenshotResult> ExecuteCaptureAsync(
            bool isManualOwnerCapture,
            bool fromAutoTimer,
            CancellationToken externalCt)
        {
            IDisposable? timerToDispose = null;
            LabTargetCard? target;
            long captureGeneration;
            CancellationTokenSource linkedCts;
            LabPreviewStateChangedEventArgs startArgs;

            lock (gate)
            {
                if (Volatile.Read(ref disposed) != 0)
                {
                    return new LabScreenshotResult
                    {
                        Ok = false,
                        Cancelled = true,
                        ErrorMessage = "Preview controller was disposed.",
                    };
                }

                target = selectedTarget;
                if (target == null)
                {
                    if (fromAutoTimer && autoPreviewEnabled)
                    {
                        autoPreviewEnabled = false;
                        autoPreviewPauseReason = "Auto-preview paused because no target is selected.";
                        statusMessage = autoPreviewPauseReason;
                    }

                    return new LabScreenshotResult
                    {
                        Ok = false,
                        ErrorMessage = "No target is selected for screenshot capture.",
                        RetrySuggested = false,
                    };
                }

                if (isCapturing)
                {
                    return new LabScreenshotResult
                    {
                        Ok = false,
                        TargetKey = target.Key,
                        AlreadyInFlight = true,
                        ErrorMessage = $"A screenshot capture for '{DisplayTargetName(target)}' is already running.",
                        RetrySuggested = false,
                    };
                }

                timerToDispose = DetachPendingTimerLocked();
                isCapturing = true;
                captureGeneration = targetGeneration;
                linkedCts = externalCt.CanBeCanceled
                    ? CancellationTokenSource.CreateLinkedTokenSource(externalCt)
                    : new CancellationTokenSource();
                activeCaptureCts = linkedCts;
                statusMessage = $"Capturing '{DisplayTargetName(target)}' ..";
                startArgs = BuildEventArgsLocked("capture-started");
            }

            timerToDispose?.Dispose();
            RaiseStateChanged(startArgs);

            LabScreenshotResult result;
            var completionSource = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            lock (gate)
            {
                activeCaptureTask = completionSource.Task;
            }

            try
            {
                result = await screenshotService
                    .CaptureAsync(target, isManualOwnerCapture, linkedCts.Token)
                    .ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                result = new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = target.Key,
                    Cancelled = true,
                    ErrorMessage = "Screenshot capture was cancelled.",
                    RetrySuggested = false,
                };
            }
            catch (ObjectDisposedException)
            {
                result = new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = target.Key,
                    Cancelled = true,
                    ErrorMessage = "Screenshot service was disposed.",
                    RetrySuggested = false,
                };
            }
            catch (Exception ex)
            {
                result = new LabScreenshotResult
                {
                    Ok = false,
                    TargetKey = target.Key,
                    ErrorMessage = $"Screenshot capture failed: {ex.Message}",
                    RetrySuggested = true,
                };
            }

            bool applyState;
            bool rearmTimer = false;
            long rearmGeneration = 0;
            bool updateSurfaceMetadata = false;
            ImageMetadata? newMetadata = null;
            LabPreviewStateChangedEventArgs? doneArgs = null;

            lock (gate)
            {
                if (ReferenceEquals(activeCaptureCts, linkedCts))
                {
                    activeCaptureCts = null;
                }

                isCapturing = false;
                applyState = Volatile.Read(ref disposed) == 0 && captureGeneration == targetGeneration;

                if (applyState)
                {
                    if (result.Ok)
                    {
                        latestResult = result;
                        newMetadata = result.Metadata ?? new ImageMetadata();
                        updateSurfaceMetadata = true;
                        statusMessage = string.IsNullOrWhiteSpace(newMetadata.FormatSummary())
                            ? $"Captured '{DisplayTargetName(target)}'."
                            : newMetadata.FormatSummary();
                    }
                    else
                    {
                        latestResult = result;
                        if (autoPreviewEnabled && !result.Cancelled)
                        {
                            autoPreviewEnabled = false;
                            autoPreviewPauseReason = BuildPauseReasonFromFailure(result);
                            statusMessage = autoPreviewPauseReason;
                        }
                        else if (!string.IsNullOrWhiteSpace(result.ErrorMessage))
                        {
                            statusMessage = result.ErrorMessage;
                        }
                    }

                    if (autoPreviewEnabled && isPaneVisible && isWindowActive)
                    {
                        rearmTimer = true;
                        rearmGeneration = targetGeneration;
                    }

                    doneArgs = BuildEventArgsLocked(result.Ok ? "capture-succeeded" : "capture-failed");
                }
            }

            linkedCts.Dispose();

            if (updateSurfaceMetadata)
            {
                surfaceController.SetMetadata(newMetadata);
            }

            if (rearmTimer)
            {
                IDisposable nextTimer = timerFactory.ScheduleOnce(AutoPreviewInterval, () => OnAutoPreviewTick(rearmGeneration));
                AttachPendingTimer(nextTimer, rearmGeneration);
            }

            completionSource.TrySetResult(true);

            if (applyState)
            {
                CaptureCompleted?.Invoke(this, result);
                if (doneArgs != null)
                {
                    RaiseStateChanged(doneArgs);
                }
            }

            return result;
        }

        private string? GetEnableBlockReasonLocked()
        {
            if (!isPaneVisible)
            {
                return "Open the preview pane before turning on auto-preview.";
            }

            if (!isWindowActive)
            {
                return "Activate the Lab Manager window before turning on auto-preview.";
            }

            if (selectedTarget == null)
            {
                return "Select a running stage or online Android device first.";
            }

            return GetAutoPreviewBlockReason(selectedTarget);
        }

        private static string? GetAutoPreviewBlockReason(LabTargetCard target)
        {
            if (!target.SupportsScreenshot || target.Group == LabTargetGroup.BrowserProfiles)
            {
                return $"'{DisplayTargetName(target)}' does not support live screenshots.";
            }

            if (target.State == LabTargetState.Sleeping)
            {
                return $"'{DisplayTargetName(target)}' is sleeping. Auto-preview never wakes sleeping VMs.";
            }

            if (target.State == LabTargetState.Offline)
            {
                return $"'{DisplayTargetName(target)}' is offline.";
            }

            if (target.State == LabTargetState.Unreachable)
            {
                return $"'{DisplayTargetName(target)}' is unreachable.";
            }

            if (target.State == LabTargetState.OwnerHeld || (target.Lease != null && target.Lease.IsOwnerHold))
            {
                return $"'{DisplayTargetName(target)}' is under Owner Hold.";
            }

            return null;
        }

        private static string BuildPauseReasonFromFailure(LabScreenshotResult result)
        {
            if (result.ObservedTargetState == LabTargetState.Sleeping)
            {
                return "Auto-preview paused because the target is sleeping.";
            }

            if (result.ObservedTargetState == LabTargetState.Offline)
            {
                return "Auto-preview paused because the target is offline.";
            }

            if (result.ObservedTargetState == LabTargetState.Unreachable)
            {
                return "Auto-preview paused because the target is unreachable.";
            }

            if (result.ObservedTargetState == LabTargetState.OwnerHeld)
            {
                return "Auto-preview paused because the target is under Owner Hold.";
            }

            string detail = string.IsNullOrWhiteSpace(result.ErrorMessage)
                ? "capture failed."
                : result.ErrorMessage;
            return $"Auto-preview paused: {detail}";
        }

        private void AttachPendingTimer(IDisposable newTimer, long expectedGeneration)
        {
            bool discard = false;
            IDisposable? previous = null;
            lock (gate)
            {
                if (Volatile.Read(ref disposed) != 0 ||
                    !autoPreviewEnabled ||
                    !isPaneVisible ||
                    !isWindowActive ||
                    expectedGeneration != targetGeneration ||
                    isCapturing)
                {
                    discard = true;
                }
                else
                {
                    previous = pendingTimer;
                    pendingTimer = newTimer;
                }
            }

            previous?.Dispose();
            if (discard)
            {
                newTimer.Dispose();
            }
        }

        private IDisposable? DetachPendingTimerLocked()
        {
            IDisposable? current = pendingTimer;
            pendingTimer = null;
            return current;
        }

        private LabPreviewStateChangedEventArgs BuildEventArgsLocked(string reason)
        {
            return new LabPreviewStateChangedEventArgs(
                reason,
                selectedTarget,
                latestResult,
                isCapturing,
                autoPreviewEnabled,
                autoPreviewPauseReason);
        }

        private void RaiseStateChanged(LabPreviewStateChangedEventArgs args)
        {
            StateChanged?.Invoke(this, args);
        }

        private static string DisplayTargetName(LabTargetCard target)
        {
            return !string.IsNullOrWhiteSpace(target.DisplayName) ? target.DisplayName.Trim() : target.Key.Trim();
        }

        private static void TryCancel(CancellationTokenSource? cts)
        {
            if (cts == null)
            {
                return;
            }

            try
            {
                cts.Cancel();
            }
            catch (ObjectDisposedException)
            {
                // Already disposed by completing capture.
            }
        }
    }
}
