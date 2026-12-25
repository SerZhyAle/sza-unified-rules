#nullable enable
using System;
using System.Collections.Generic;
#if !PQSHELL_TERMINAL_CORE_ONLY
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using PQShell.Modern.Host;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;
#endif

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Framework-independent rectangle in screen DIP coordinates for multi-monitor clamping and hit testing.
    /// </summary>
    public readonly struct ScreenRect : IEquatable<ScreenRect>
    {
        public ScreenRect(double left, double top, double width, double height)
        {
            Left = left;
            Top = top;
            Width = width;
            Height = height;
        }

        public double Left { get; }
        public double Top { get; }
        public double Width { get; }
        public double Height { get; }
        public double Right => Left + Width;
        public double Bottom => Top + Height;
        public double CenterX => Left + (Width * 0.5);
        public double CenterY => Top + (Height * 0.5);

        public bool IsValid =>
            !double.IsNaN(Left) && !double.IsInfinity(Left) &&
            !double.IsNaN(Top) && !double.IsInfinity(Top) &&
            !double.IsNaN(Width) && !double.IsInfinity(Width) &&
            !double.IsNaN(Height) && !double.IsInfinity(Height) &&
            Width > 0.0 && Height > 0.0;

        public bool Contains(double x, double y)
        {
            return IsValid && x >= Left && y >= Top && x <= Right && y <= Bottom;
        }

        public bool Intersects(ScreenRect other)
        {
            return IsValid && other.IsValid
                && Left < other.Right
                && Right > other.Left
                && Top < other.Bottom
                && Bottom > other.Top;
        }

        public double IntersectionArea(ScreenRect other)
        {
            if (!Intersects(other))
            {
                return 0.0;
            }
            double ix = Math.Min(Right, other.Right) - Math.Max(Left, other.Left);
            double iy = Math.Min(Bottom, other.Bottom) - Math.Max(Top, other.Top);
            return ix > 0.0 && iy > 0.0 ? ix * iy : 0.0;
        }

        public ScreenRect Expand(double margin)
        {
            double m = double.IsNaN(margin) || double.IsInfinity(margin) ? 0.0 : margin;
            return new ScreenRect(Left - m, Top - m, Math.Max(0.0, Width + (m * 2.0)), Math.Max(0.0, Height + (m * 2.0)));
        }

        public bool Equals(ScreenRect other)
        {
            return Left.Equals(other.Left)
                && Top.Equals(other.Top)
                && Width.Equals(other.Width)
                && Height.Equals(other.Height);
        }

        public override bool Equals(object? obj) => obj is ScreenRect other && Equals(other);
        public override int GetHashCode() => HashCode.Combine(Left, Top, Width, Height);
        public static bool operator ==(ScreenRect left, ScreenRect right) => left.Equals(right);
        public static bool operator !=(ScreenRect left, ScreenRect right) => !left.Equals(right);
        public override string ToString() => $"({Left:0.#}, {Top:0.#}, {Width:0.#}x{Height:0.#})";
    }

    /// <summary>
    /// Pure-.NET multi-monitor window bounds clamper keeping floating tab windows safely inside visible working areas.
    /// </summary>
    public static class FloatingWindowBoundsClamper
    {
        public const double DefaultWidth = 920.0;
        public const double DefaultHeight = 560.0;
        public const double MinWidth = 420.0;
        public const double MinHeight = 240.0;
        public const double DefaultRedockToleranceDip = 24.0;

        private static readonly ScreenRect FallbackWorkArea = new ScreenRect(0.0, 0.0, 1920.0, 1080.0);

        public static ScreenRect ClampToWorkAreas(
            ScreenRect desired,
            IReadOnlyList<ScreenRect>? visibleWorkAreas,
            double minWidth = MinWidth,
            double minHeight = MinHeight)
        {
            List<ScreenRect> validAreas = CollectValidAreas(visibleWorkAreas);
            if (validAreas.Count == 0)
            {
                validAreas.Add(FallbackWorkArea);
            }

            double safeWidth = IsFinitePositive(desired.Width) ? desired.Width : DefaultWidth;
            double safeHeight = IsFinitePositive(desired.Height) ? desired.Height : DefaultHeight;
            double safeLeft = IsFinite(desired.Left) ? desired.Left : validAreas[0].Left;
            double safeTop = IsFinite(desired.Top) ? desired.Top : validAreas[0].Top;
            var normalized = new ScreenRect(safeLeft, safeTop, safeWidth, safeHeight);

            ScreenRect target = SelectTargetMonitor(normalized, validAreas);

            double effectiveMinW = Math.Min(IsFinitePositive(minWidth) ? minWidth : MinWidth, target.Width);
            double effectiveMinH = Math.Min(IsFinitePositive(minHeight) ? minHeight : MinHeight, target.Height);
            double width = Math.Clamp(safeWidth, effectiveMinW, target.Width);
            double height = Math.Clamp(safeHeight, effectiveMinH, target.Height);

            double maxLeft = target.Right - width;
            double maxTop = target.Bottom - height;
            double left = Math.Clamp(safeLeft, target.Left, maxLeft);
            double top = Math.Clamp(safeTop, target.Top, maxTop);

            return new ScreenRect(left, top, width, height);
        }

        public static ScreenRect ComputeTearOffBounds(
            double dropScreenX,
            double dropScreenY,
            double desiredWidth,
            double desiredHeight,
            IReadOnlyList<ScreenRect>? visibleWorkAreas)
        {
            double width = IsFinitePositive(desiredWidth) ? desiredWidth : DefaultWidth;
            double height = IsFinitePositive(desiredHeight) ? desiredHeight : DefaultHeight;
            double x = IsFinite(dropScreenX) ? dropScreenX - (width * 0.5) : 0.0;
            double y = IsFinite(dropScreenY) ? dropScreenY - 18.0 : 0.0;
            return ClampToWorkAreas(new ScreenRect(x, y, width, height), visibleWorkAreas);
        }

        public static bool ShouldRedockAtPoint(
            double screenX,
            double screenY,
            ScreenRect dockTargetBounds,
            double toleranceDip = DefaultRedockToleranceDip)
        {
            if (!dockTargetBounds.IsValid || !IsFinite(screenX) || !IsFinite(screenY))
            {
                return false;
            }
            double tol = IsFinite(toleranceDip) && toleranceDip > 0.0 ? toleranceDip : 0.0;
            return dockTargetBounds.Expand(tol).Contains(screenX, screenY);
        }

        private static List<ScreenRect> CollectValidAreas(IReadOnlyList<ScreenRect>? areas)
        {
            var valid = new List<ScreenRect>();
            if (areas == null)
            {
                return valid;
            }

            for (int i = 0; i < areas.Count; i++)
            {
                if (areas[i].IsValid)
                {
                    valid.Add(areas[i]);
                }
            }
            return valid;
        }

        private static ScreenRect SelectTargetMonitor(ScreenRect desired, List<ScreenRect> areas)
        {
            // Prefer the monitor with the largest overlap area.
            double bestArea = 0.0;
            int bestIndex = -1;
            for (int i = 0; i < areas.Count; i++)
            {
                double area = desired.IntersectionArea(areas[i]);
                if (area > bestArea)
                {
                    bestArea = area;
                    bestIndex = i;
                }
            }
            if (bestIndex >= 0)
            {
                return areas[bestIndex];
            }

            // Off-screen / disconnected monitor fallback: choose the nearest monitor to the desired center.
            double cx = desired.CenterX;
            double cy = desired.CenterY;
            double bestDistSq = double.MaxValue;
            bestIndex = 0;
            for (int i = 0; i < areas.Count; i++)
            {
                ScreenRect m = areas[i];
                double nearestX = Math.Clamp(cx, m.Left, m.Right);
                double nearestY = Math.Clamp(cy, m.Top, m.Bottom);
                double dx = cx - nearestX;
                double dy = cy - nearestY;
                double distSq = (dx * dx) + (dy * dy);
                if (distSq < bestDistSq)
                {
                    bestDistSq = distSq;
                    bestIndex = i;
                }
            }
            return areas[bestIndex];
        }

        private static bool IsFinite(double v) => !double.IsNaN(v) && !double.IsInfinity(v);
        private static bool IsFinitePositive(double v) => IsFinite(v) && v > 0.0;
    }

    /// <summary>
    /// Mutable tracked state for one torn-off floating terminal tab window.
    /// </summary>
    public sealed class FloatingWindowState
    {
        public FloatingWindowState(
            string windowId,
            string sessionId,
            string viewId,
            ScreenRect bounds,
            DateTimeOffset? openedAtUtc = null)
        {
            if (string.IsNullOrWhiteSpace(windowId))
            {
                throw new ArgumentException("Window ID must not be empty.", nameof(windowId));
            }
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                throw new ArgumentException("Session ID must not be empty.", nameof(sessionId));
            }
            if (string.IsNullOrWhiteSpace(viewId))
            {
                throw new ArgumentException("View ID must not be empty.", nameof(viewId));
            }

            WindowId = windowId.Trim();
            SessionId = sessionId.Trim();
            ViewId = viewId.Trim();
            Bounds = bounds;
            IsOpen = true;
            OpenedAtUtc = openedAtUtc ?? DateTimeOffset.UtcNow;
        }

        public string WindowId { get; }
        public string SessionId { get; }
        public string ViewId { get; }
        public ScreenRect Bounds { get; private set; }
        public bool IsOpen { get; set; }
        public DateTimeOffset OpenedAtUtc { get; }

        public event EventHandler<ScreenRect>? BoundsChanged;

        public ScreenRect UpdateBounds(ScreenRect desired, IReadOnlyList<ScreenRect>? visibleWorkAreas)
        {
            ScreenRect clamped = FloatingWindowBoundsClamper.ClampToWorkAreas(desired, visibleWorkAreas);
            if (Bounds != clamped)
            {
                Bounds = clamped;
                BoundsChanged?.Invoke(this, clamped);
            }
            return clamped;
        }

        public bool TryRedockAt(
            double screenX,
            double screenY,
            ScreenRect dockTargetBounds,
            double toleranceDip = FloatingWindowBoundsClamper.DefaultRedockToleranceDip)
        {
            return FloatingWindowBoundsClamper.ShouldRedockAtPoint(screenX, screenY, dockTargetBounds, toleranceDip);
        }
    }

#if !PQSHELL_TERMINAL_CORE_ONLY
    /// <summary>
    /// Modeless floating window hosting a torn-off terminal tab via composition over
    /// <see cref="KitWindow"/> and <see cref="WindowSpec"/> (never subclassing <c>Window</c>
    /// or <c>KitWindow</c>). Clamps bounds to visible monitors using Win32 <c>user32.dll</c>
    /// enumeration (zero <c>System.Windows.Forms</c> dependency) and supports drag-back redock.
    /// </summary>
    public sealed class FloatingTabWindow : IDisposable
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct NativeRect
        {
            public int Left;
            public int Top;
            public int Right;
            public int Bottom;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct MonitorInfo
        {
            public int CbSize;
            public NativeRect RcMonitor;
            public NativeRect RcWork;
            public uint DwFlags;
        }

        private delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdcMonitor, ref NativeRect lprcMonitor, IntPtr dwData);

        [DllImport("user32.dll")]
        private static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr lprcClip, MonitorEnumProc lpfnEnum, IntPtr dwData);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern bool GetMonitorInfoW(IntPtr hMonitor, ref MonitorInfo lpmi);

        private readonly PqKitHost _host;
        private readonly TerminalThemePalette _palette;
        private readonly FloatingWindowState _state;
        private readonly string _title;
        private readonly Func<FrameworkElement> _contentFactory;
        private readonly Action<string, int?> _onRedockRequested;
        private readonly Func<ScreenRect>? _deckDropBoundsProvider;
        private readonly Action<string>? _onClosedWithoutRedock;
        private readonly Func<double, IReadOnlyList<ScreenRect>> _monitorWorkAreaProvider;
        private readonly Action<string, bool>? _onFocusChanged;
        private KitWindow? _window;
        private bool _closingForRedock;
        private bool _redockTriggered;
        private bool _disposed;

        public FloatingTabWindow(
            PqKitHost host,
            TerminalThemePalette palette,
            FloatingWindowState state,
            string title,
            Func<FrameworkElement> contentFactory,
            Action<string, int?> onRedockRequested,
            Func<ScreenRect>? deckDropBoundsProvider = null,
            Action<string>? onClosedWithoutRedock = null,
            Func<double, IReadOnlyList<ScreenRect>>? monitorWorkAreaProvider = null,
            Action<string, bool>? onFocusChanged = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _palette = palette ?? throw new ArgumentNullException(nameof(palette));
            _state = state ?? throw new ArgumentNullException(nameof(state));
            _title = string.IsNullOrWhiteSpace(title) ? "Terminal session" : title.Trim();
            _contentFactory = contentFactory ?? throw new ArgumentNullException(nameof(contentFactory));
            _onRedockRequested = onRedockRequested ?? throw new ArgumentNullException(nameof(onRedockRequested));
            _deckDropBoundsProvider = deckDropBoundsProvider;
            _onClosedWithoutRedock = onClosedWithoutRedock;
            _monitorWorkAreaProvider = monitorWorkAreaProvider ?? GetVisibleMonitorWorkAreas;
            _onFocusChanged = onFocusChanged;
        }

        public FloatingWindowState State => _state;
        public TerminalThemePalette Palette => _palette;
        public string WindowId => _state.WindowId;
        public string SessionId => _state.SessionId;
        public KitWindow? Window => _window;
        public bool IsOpen => _window != null && _state.IsOpen;

        public static IReadOnlyList<ScreenRect> GetVisibleMonitorWorkAreas(double pixelsPerDip = 1.0)
        {
            double scale = pixelsPerDip <= 0.0 || double.IsNaN(pixelsPerDip) || double.IsInfinity(pixelsPerDip)
                ? 1.0
                : pixelsPerDip;
            var results = new List<ScreenRect>();

            try
            {
                bool Callback(IntPtr hMonitor, IntPtr hdcMonitor, ref NativeRect lprcMonitor, IntPtr dwData)
                {
                    var info = new MonitorInfo { CbSize = Marshal.SizeOf<MonitorInfo>() };
                    if (GetMonitorInfoW(hMonitor, ref info))
                    {
                        double left = info.RcWork.Left / scale;
                        double top = info.RcWork.Top / scale;
                        double width = (info.RcWork.Right - info.RcWork.Left) / scale;
                        double height = (info.RcWork.Bottom - info.RcWork.Top) / scale;
                        var rect = new ScreenRect(left, top, width, height);
                        if (rect.IsValid)
                        {
                            results.Add(rect);
                        }
                    }
                    return true;
                }

                _ = EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, Callback, IntPtr.Zero);
            }
            catch
            {
                // Fall back to WPF primary working area if monitor enumeration fails.
            }

            if (results.Count == 0)
            {
                Rect wa = SystemParameters.WorkArea;
                if (wa.Width > 0.0 && wa.Height > 0.0)
                {
                    results.Add(new ScreenRect(wa.Left, wa.Top, wa.Width, wa.Height));
                }
            }

            return results;
        }

        public WindowSpec CreateWindowSpec()
        {
            string pageId = $"terminal-float-page-{_state.SessionId}";
            return new WindowSpec(
                _state.WindowId,
                () => _title,
                () => new NavTree
                {
                    Sections = new[]
                    {
                        new NavSection("floating", "Floating tab")
                        {
                            Collapsible = false,
                            InitiallyOpen = true,
                            Entries = new NavEntry[]
                            {
                                new PageNode(pageId, _title, "pq.terminal")
                                {
                                    IdentityInk = "pq.shell",
                                    Purpose = "Floating terminal tab window.",
                                    HelpId = "module.terminal-deck",
                                    Content = BuildPageContent
                                }
                            }
                        }
                    }
                })
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                DefaultWidth = (int)Math.Round(_state.Bounds.IsValid ? _state.Bounds.Width : FloatingWindowBoundsClamper.DefaultWidth),
                DefaultHeight = (int)Math.Round(_state.Bounds.IsValid ? _state.Bounds.Height : FloatingWindowBoundsClamper.DefaultHeight),
                MinWidth = (int)Math.Round(FloatingWindowBoundsClamper.MinWidth),
                MinHeight = (int)Math.Round(FloatingWindowBoundsClamper.MinHeight),
                PlacementKey = $"terminal-float-{_state.SessionId}",
                ContextKey = _state.WindowId,
                HelpSurface = "module.terminal-deck",
                Searchable = false,
                FirstPage = pageId,
                StatusLine = () => new StatusLine
                {
                    Tone = Tone.Info,
                    Text = $"Floating tab: {_title} - drag back over the deck or click Redock to dock."
                }
            };
        }

        public KitWindow Open(IntPtr ownerHandle = default)
        {
            if (_window != null)
            {
                _window.Activate();
                return _window;
            }

            IReadOnlyList<ScreenRect> workAreas = _monitorWorkAreaProvider(1.0);
            ScreenRect clamped = _state.UpdateBounds(_state.Bounds, workAreas);

            WindowSpec spec = CreateWindowSpec();
            var catalog = new KitCatalog("pqshell-modern", new[] { spec }, Array.Empty<DialogScene>());
            KitApp.Ensure(_host, catalog);

            KitWindow win = KitApp.OpenWindow(spec, ownerHandle);
            _window = win;
            _state.IsOpen = true;

            win.Left = clamped.Left;
            win.Top = clamped.Top;
            win.Width = clamped.Width;
            win.Height = clamped.Height;

            win.LocationChanged += OnWindowLocationChanged;
            win.SizeChanged += OnWindowSizeChanged;
            win.Activated += OnWindowActivated;
            win.Deactivated += OnWindowDeactivated;
            win.Closed += OnWindowClosed;
            _onFocusChanged?.Invoke(_state.SessionId, true);
            return win;
        }

        public void ClampToVisibleMonitors()
        {
            if (_window == null)
            {
                return;
            }
            double ppd = System.Windows.Media.VisualTreeHelper.GetDpi(_window).PixelsPerDip;
            IReadOnlyList<ScreenRect> areas = _monitorWorkAreaProvider(ppd);
            var desired = new ScreenRect(_window.Left, _window.Top, _window.Width, _window.Height);
            ScreenRect clamped = _state.UpdateBounds(desired, areas);
            _window.Left = clamped.Left;
            _window.Top = clamped.Top;
            _window.Width = clamped.Width;
            _window.Height = clamped.Height;
        }

        public bool CheckRedockDrop(double screenX, double screenY)
        {
            if (_redockTriggered || _deckDropBoundsProvider == null)
            {
                return false;
            }

            ScreenRect deckBounds = _deckDropBoundsProvider();
            if (_state.TryRedockAt(screenX, screenY, deckBounds))
            {
                _redockTriggered = true;
                _onRedockRequested(_state.SessionId, null);
                return true;
            }
            return false;
        }

        public void CloseForRedock()
        {
            _closingForRedock = true;
            CloseWindowCore();
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            CloseWindowCore();
        }

        private CustomPage BuildPageContent()
        {
            return new CustomPage
            {
                Create = _ =>
                {
                    FrameworkElement element = _contentFactory();
                    if (element.Parent is System.Windows.Controls.Panel oldParent)
                    {
                        oldParent.Children.Remove(element);
                    }
                    return element;
                },
                Commands = new[]
                {
                    new KitCommand("float.redock", "Redock to deck", _ =>
                    {
                        _onRedockRequested(_state.SessionId, null);
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = "action.attach",
                        Place = CommandPlace.Bar,
                        Description = "Return this floating terminal tab to the Session Deck without interrupting it."
                    },
                    new KitCommand("float.clamp", "Fit to screen", _ =>
                    {
                        ClampToVisibleMonitors();
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = "action.fit",
                        Place = CommandPlace.Bar,
                        Description = "Keep this floating window completely inside the nearest visible monitor."
                    }
                }
            };
        }

        private void OnWindowLocationChanged(object? sender, EventArgs e)
        {
            if (_window == null || _closingForRedock)
            {
                return;
            }

            var current = new ScreenRect(_window.Left, _window.Top, _window.Width, _window.Height);
            if (!current.IsValid)
            {
                return;
            }

            double ppd = System.Windows.Media.VisualTreeHelper.GetDpi(_window).PixelsPerDip;
            _ = _state.UpdateBounds(current, _monitorWorkAreaProvider(ppd));

            // Allow drag-back redock when the floating window title bar enters the deck drop region.
            if (!_redockTriggered && _deckDropBoundsProvider != null)
            {
                double dragCenterX = current.Left + (current.Width * 0.5);
                double dragTitleY = current.Top + 18.0;
                _ = CheckRedockDrop(dragCenterX, dragTitleY);
            }
        }

        private void OnWindowSizeChanged(object sender, SizeChangedEventArgs e)
        {
            if (_window == null || _closingForRedock)
            {
                return;
            }

            var current = new ScreenRect(_window.Left, _window.Top, _window.Width, _window.Height);
            if (current.IsValid)
            {
                double ppd = System.Windows.Media.VisualTreeHelper.GetDpi(_window).PixelsPerDip;
                _ = _state.UpdateBounds(current, _monitorWorkAreaProvider(ppd));
            }
        }

        private void OnWindowActivated(object? sender, EventArgs e)
        {
            _onFocusChanged?.Invoke(_state.SessionId, true);
        }

        private void OnWindowDeactivated(object? sender, EventArgs e)
        {
            _onFocusChanged?.Invoke(_state.SessionId, false);
        }

        private void OnWindowClosed(object? sender, EventArgs e)
        {
            bool wasRedock = _closingForRedock;
            if (_window != null)
            {
                _window.LocationChanged -= OnWindowLocationChanged;
                _window.SizeChanged -= OnWindowSizeChanged;
                _window.Activated -= OnWindowActivated;
                _window.Deactivated -= OnWindowDeactivated;
                _window.Closed -= OnWindowClosed;
                _window = null;
            }
            _state.IsOpen = false;
            _onFocusChanged?.Invoke(_state.SessionId, false);
            if (!wasRedock && !_disposed)
            {
                _onClosedWithoutRedock?.Invoke(_state.SessionId);
            }
        }

        private void CloseWindowCore()
        {
            KitWindow? win = _window;
            if (win == null)
            {
                _state.IsOpen = false;
                return;
            }

            win.LocationChanged -= OnWindowLocationChanged;
            win.SizeChanged -= OnWindowSizeChanged;
            win.Activated -= OnWindowActivated;
            win.Deactivated -= OnWindowDeactivated;
            win.Closed -= OnWindowClosed;
            _window = null;
            _state.IsOpen = false;
            _onFocusChanged?.Invoke(_state.SessionId, false);
            try
            {
                win.Close();
            }
            catch
            {
                // Window may already be closing.
            }
        }
    }
#endif
}
