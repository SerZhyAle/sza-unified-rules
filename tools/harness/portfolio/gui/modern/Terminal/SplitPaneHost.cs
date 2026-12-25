#nullable enable
using System;
using System.Collections.Generic;
#if !PQSHELL_TERMINAL_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
#endif

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Supported split-pane arrangements inside the Session Deck.
    /// </summary>
    public enum SplitLayoutMode
    {
        Single = 0,
        Horizontal2 = 1,
        Vertical2 = 2,
        Grid2x2 = 3
    }

    /// <summary>
    /// Computed pane rectangle for one visible split slot.
    /// </summary>
    public readonly struct SplitPaneRect : IEquatable<SplitPaneRect>
    {
        public SplitPaneRect(
            int slotIndex,
            string? sessionId,
            double x,
            double y,
            double width,
            double height,
            bool isActive)
        {
            SlotIndex = slotIndex;
            SessionId = sessionId;
            X = x;
            Y = y;
            Width = width;
            Height = height;
            IsActive = isActive;
        }

        public int SlotIndex { get; }
        public string? SessionId { get; }
        public double X { get; }
        public double Y { get; }
        public double Width { get; }
        public double Height { get; }
        public bool IsActive { get; }

        public bool Contains(double px, double py)
        {
            return px >= X && py >= Y && px < X + Width && py < Y + Height;
        }

        public bool Equals(SplitPaneRect other)
        {
            return SlotIndex == other.SlotIndex
                && string.Equals(SessionId, other.SessionId, StringComparison.Ordinal)
                && X.Equals(other.X)
                && Y.Equals(other.Y)
                && Width.Equals(other.Width)
                && Height.Equals(other.Height)
                && IsActive == other.IsActive;
        }

        public override bool Equals(object? obj) => obj is SplitPaneRect other && Equals(other);

        public override int GetHashCode() =>
            HashCode.Combine(SlotIndex, SessionId, X, Y, Width, Height, IsActive);

        public static bool operator ==(SplitPaneRect left, SplitPaneRect right) => left.Equals(right);
        public static bool operator !=(SplitPaneRect left, SplitPaneRect right) => !left.Equals(right);
    }

    /// <summary>
    /// Event payload raised when split layout mode, slot assignments, active slot, or ratios change.
    /// </summary>
    public sealed class SplitLayoutChangedEventArgs : EventArgs
    {
        public SplitLayoutChangedEventArgs(
            SplitLayoutMode layoutMode,
            int activeSlotIndex,
            IReadOnlyList<string?> visibleSlotSessionIds,
            double horizontalRatio,
            double verticalRatio)
        {
            LayoutMode = layoutMode;
            ActiveSlotIndex = activeSlotIndex;
            VisibleSlotSessionIds = visibleSlotSessionIds ?? Array.Empty<string?>();
            HorizontalRatio = horizontalRatio;
            VerticalRatio = verticalRatio;
        }

        public SplitLayoutMode LayoutMode { get; }
        public int ActiveSlotIndex { get; }
        public IReadOnlyList<string?> VisibleSlotSessionIds { get; }
        public double HorizontalRatio { get; }
        public double VerticalRatio { get; }
    }

    /// <summary>
    /// Pure-.NET layout state machine for arranging 1, 2 (horizontal or vertical), or 4 (2x2 grid)
    /// live terminal tabs side by side with duplicate-free slot assignment and proportional resizing.
    /// </summary>
    public sealed class SplitPaneLayoutController
    {
        public const int MaxSlots = 4;
        public const double MinSplitRatio = 0.15;
        public const double MaxSplitRatio = 0.85;
        public const double DefaultSplitRatio = 0.5;
        public const double DefaultSplitterThickness = 4.0;

        private readonly object _syncRoot = new object();
        private readonly string?[] _slots = new string?[MaxSlots];
        private SplitLayoutMode _layoutMode = SplitLayoutMode.Single;
        private int _activeSlotIndex;
        private double _horizontalRatio = DefaultSplitRatio;
        private double _verticalRatio = DefaultSplitRatio;
        private double _splitterThickness = DefaultSplitterThickness;

        public event EventHandler<SplitLayoutChangedEventArgs>? LayoutChanged;
        public event EventHandler<int>? ActiveSlotChanged;

        public SplitLayoutMode LayoutMode
        {
            get { lock (_syncRoot) { return _layoutMode; } }
        }

        public int VisibleSlotCount
        {
            get { lock (_syncRoot) { return GetVisibleSlotCount(_layoutMode); } }
        }

        public int ActiveSlotIndex
        {
            get { lock (_syncRoot) { return _activeSlotIndex; } }
        }

        public string? ActiveSessionId
        {
            get
            {
                lock (_syncRoot)
                {
                    return _activeSlotIndex >= 0 && _activeSlotIndex < MaxSlots
                        ? _slots[_activeSlotIndex]
                        : null;
                }
            }
        }

        public double HorizontalRatio
        {
            get { lock (_syncRoot) { return _horizontalRatio; } }
        }

        public double VerticalRatio
        {
            get { lock (_syncRoot) { return _verticalRatio; } }
        }

        public double SplitterThickness
        {
            get { lock (_syncRoot) { return _splitterThickness; } }
            set
            {
                double clamped = double.IsNaN(value) || double.IsInfinity(value)
                    ? DefaultSplitterThickness
                    : Math.Max(0.0, Math.Min(24.0, value));
                bool changed;
                SplitLayoutChangedEventArgs? args = null;
                lock (_syncRoot)
                {
                    changed = Math.Abs(_splitterThickness - clamped) > 1e-9;
                    if (changed)
                    {
                        _splitterThickness = clamped;
                        args = CreateArgsLocked();
                    }
                }
                if (changed && args != null)
                {
                    LayoutChanged?.Invoke(this, args);
                }
            }
        }

        public IReadOnlyList<string?> VisibleSlotSessionIds
        {
            get
            {
                lock (_syncRoot)
                {
                    return CopyVisibleSlotsLocked();
                }
            }
        }

        public IReadOnlyList<string?> AllSlotSessionIds
        {
            get
            {
                lock (_syncRoot)
                {
                    var copy = new string?[MaxSlots];
                    Array.Copy(_slots, copy, MaxSlots);
                    return copy;
                }
            }
        }

        public static int GetVisibleSlotCount(SplitLayoutMode mode)
        {
            return mode switch
            {
                SplitLayoutMode.Single => 1,
                SplitLayoutMode.Horizontal2 => 2,
                SplitLayoutMode.Vertical2 => 2,
                SplitLayoutMode.Grid2x2 => 4,
                _ => 1
            };
        }

        public static string GetLayoutDisplayName(SplitLayoutMode mode)
        {
            return mode switch
            {
                SplitLayoutMode.Single => "Single pane",
                SplitLayoutMode.Horizontal2 => "2 panes (side by side)",
                SplitLayoutMode.Vertical2 => "2 panes (stacked)",
                SplitLayoutMode.Grid2x2 => "4 panes (2x2 grid)",
                _ => "Single pane"
            };
        }

        public void SetLayoutMode(SplitLayoutMode mode, IReadOnlyList<string>? availableSessionIds = null)
        {
            SplitLayoutChangedEventArgs args;
            bool activeChanged = false;
            int newActive;

            lock (_syncRoot)
            {
                _layoutMode = mode;
                int visibleCount = GetVisibleSlotCount(mode);

                // Collect session IDs already placed in visible slots to prevent duplicates.
                var used = new HashSet<string>(StringComparer.Ordinal);
                for (int i = 0; i < visibleCount; i++)
                {
                    string? existing = _slots[i];
                    if (!string.IsNullOrWhiteSpace(existing))
                    {
                        if (!used.Add(existing))
                        {
                            _slots[i] = null;
                        }
                    }
                }

                // Auto-fill newly exposed empty slots from available docked sessions.
                if (availableSessionIds != null && availableSessionIds.Count > 0)
                {
                    int candidateIdx = 0;
                    for (int slot = 0; slot < visibleCount; slot++)
                    {
                        if (!string.IsNullOrWhiteSpace(_slots[slot]))
                        {
                            continue;
                        }

                        while (candidateIdx < availableSessionIds.Count)
                        {
                            string candidate = availableSessionIds[candidateIdx++];
                            if (!string.IsNullOrWhiteSpace(candidate) && used.Add(candidate))
                            {
                                _slots[slot] = candidate;
                                break;
                            }
                        }
                    }
                }

                if (_activeSlotIndex >= visibleCount)
                {
                    _activeSlotIndex = Math.Max(0, visibleCount - 1);
                    activeChanged = true;
                }

                newActive = _activeSlotIndex;
                args = CreateArgsLocked();
            }

            if (activeChanged)
            {
                ActiveSlotChanged?.Invoke(this, newActive);
            }
            LayoutChanged?.Invoke(this, args);
        }

        public void AssignSessionToSlot(int slotIndex, string? sessionId)
        {
            if (slotIndex < 0 || slotIndex >= MaxSlots)
            {
                throw new ArgumentOutOfRangeException(nameof(slotIndex), slotIndex, $"Slot index must be 0..{MaxSlots - 1}.");
            }

            string? normalized = string.IsNullOrWhiteSpace(sessionId) ? null : sessionId.Trim();
            SplitLayoutChangedEventArgs? args = null;

            lock (_syncRoot)
            {
                string? previousInTarget = _slots[slotIndex];
                if (string.Equals(previousInTarget, normalized, StringComparison.Ordinal))
                {
                    return;
                }

                if (normalized != null)
                {
                    // Swap slots if the requested session already occupies another slot.
                    for (int i = 0; i < MaxSlots; i++)
                    {
                        if (i != slotIndex && string.Equals(_slots[i], normalized, StringComparison.Ordinal))
                        {
                            _slots[i] = previousInTarget;
                            break;
                        }
                    }
                }

                _slots[slotIndex] = normalized;
                args = CreateArgsLocked();
            }

            LayoutChanged?.Invoke(this, args);
        }

        public void AssignSessionToActiveSlot(string? sessionId)
        {
            int slot;
            lock (_syncRoot)
            {
                slot = _activeSlotIndex;
            }
            AssignSessionToSlot(slot, sessionId);
        }

        public void FocusSlot(int slotIndex)
        {
            int newActive;
            bool changed;
            SplitLayoutChangedEventArgs? args = null;

            lock (_syncRoot)
            {
                int visibleCount = GetVisibleSlotCount(_layoutMode);
                if (slotIndex < 0 || slotIndex >= visibleCount)
                {
                    throw new ArgumentOutOfRangeException(nameof(slotIndex), slotIndex, $"Visible slot index must be 0..{visibleCount - 1}.");
                }

                changed = _activeSlotIndex != slotIndex;
                _activeSlotIndex = slotIndex;
                newActive = _activeSlotIndex;
                if (changed)
                {
                    args = CreateArgsLocked();
                }
            }

            if (changed && args != null)
            {
                ActiveSlotChanged?.Invoke(this, newActive);
                LayoutChanged?.Invoke(this, args);
            }
        }

        public void FocusSession(string sessionId)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return;
            }

            string trimmed = sessionId.Trim();
            int existingSlot;
            int visibleCount;
            lock (_syncRoot)
            {
                visibleCount = GetVisibleSlotCount(_layoutMode);
                existingSlot = FindSlotLocked(trimmed);
            }

            if (existingSlot >= 0 && existingSlot < visibleCount)
            {
                FocusSlot(existingSlot);
                return;
            }

            AssignSessionToActiveSlot(trimmed);
        }

        public bool RemoveSession(string sessionId, string? replacementSessionId = null)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return false;
            }

            string trimmed = sessionId.Trim();
            string? replacement = string.IsNullOrWhiteSpace(replacementSessionId)
                ? null
                : replacementSessionId.Trim();

            bool removed = false;
            SplitLayoutChangedEventArgs? args = null;

            lock (_syncRoot)
            {
                int visibleCount = GetVisibleSlotCount(_layoutMode);
                for (int i = 0; i < MaxSlots; i++)
                {
                    if (string.Equals(_slots[i], trimmed, StringComparison.Ordinal))
                    {
                        _slots[i] = null;
                        removed = true;

                        if (i < visibleCount && replacement != null &&
                            !string.Equals(replacement, trimmed, StringComparison.Ordinal) &&
                            FindSlotLocked(replacement, visibleCount) < 0)
                        {
                            _slots[i] = replacement;
                            replacement = null;
                        }
                    }
                }

                if (removed)
                {
                    args = CreateArgsLocked();
                }
            }

            if (removed && args != null)
            {
                LayoutChanged?.Invoke(this, args);
            }
            return removed;
        }

        public bool ContainsSession(string sessionId)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return false;
            }
            lock (_syncRoot)
            {
                int visibleCount = GetVisibleSlotCount(_layoutMode);
                return FindSlotLocked(sessionId.Trim(), visibleCount) >= 0;
            }
        }

        public int FindSlotForSession(string sessionId)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return -1;
            }
            lock (_syncRoot)
            {
                return FindSlotLocked(sessionId.Trim());
            }
        }

        public void SetHorizontalRatio(double ratio)
        {
            double clamped = ClampRatio(ratio);
            SplitLayoutChangedEventArgs? args = null;
            lock (_syncRoot)
            {
                if (Math.Abs(_horizontalRatio - clamped) > 1e-9)
                {
                    _horizontalRatio = clamped;
                    args = CreateArgsLocked();
                }
            }
            if (args != null)
            {
                LayoutChanged?.Invoke(this, args);
            }
        }

        public void SetVerticalRatio(double ratio)
        {
            double clamped = ClampRatio(ratio);
            SplitLayoutChangedEventArgs? args = null;
            lock (_syncRoot)
            {
                if (Math.Abs(_verticalRatio - clamped) > 1e-9)
                {
                    _verticalRatio = clamped;
                    args = CreateArgsLocked();
                }
            }
            if (args != null)
            {
                LayoutChanged?.Invoke(this, args);
            }
        }

        public void ResetRatios()
        {
            SplitLayoutChangedEventArgs? args = null;
            lock (_syncRoot)
            {
                if (Math.Abs(_horizontalRatio - DefaultSplitRatio) > 1e-9 ||
                    Math.Abs(_verticalRatio - DefaultSplitRatio) > 1e-9)
                {
                    _horizontalRatio = DefaultSplitRatio;
                    _verticalRatio = DefaultSplitRatio;
                    args = CreateArgsLocked();
                }
            }
            if (args != null)
            {
                LayoutChanged?.Invoke(this, args);
            }
        }

        public void ResizeByDelta(bool isHorizontalDivider, double deltaPixels, double totalExtentPixels)
        {
            if (double.IsNaN(deltaPixels) || double.IsInfinity(deltaPixels) ||
                double.IsNaN(totalExtentPixels) || double.IsInfinity(totalExtentPixels) ||
                totalExtentPixels <= 0.0)
            {
                return;
            }

            double usable = Math.Max(1.0, totalExtentPixels - _splitterThickness);
            double ratioDelta = deltaPixels / usable;

            if (isHorizontalDivider)
            {
                double next;
                lock (_syncRoot)
                {
                    next = ClampRatio(_horizontalRatio + ratioDelta);
                }
                SetHorizontalRatio(next);
            }
            else
            {
                double next;
                lock (_syncRoot)
                {
                    next = ClampRatio(_verticalRatio + ratioDelta);
                }
                SetVerticalRatio(next);
            }
        }

        public IReadOnlyList<SplitPaneRect> ComputePaneBounds(double totalWidth, double totalHeight)
        {
            double w = double.IsNaN(totalWidth) || double.IsInfinity(totalWidth) ? 0.0 : Math.Max(0.0, totalWidth);
            double h = double.IsNaN(totalHeight) || double.IsInfinity(totalHeight) ? 0.0 : Math.Max(0.0, totalHeight);

            lock (_syncRoot)
            {
                double split = Math.Min(_splitterThickness, Math.Min(w, h) * 0.25);
                var result = new List<SplitPaneRect>(GetVisibleSlotCount(_layoutMode));

                switch (_layoutMode)
                {
                    case SplitLayoutMode.Single:
                        result.Add(new SplitPaneRect(0, _slots[0], 0.0, 0.0, w, h, _activeSlotIndex == 0));
                        break;

                    case SplitLayoutMode.Horizontal2:
                    {
                        double usableW = Math.Max(0.0, w - split);
                        double leftW = usableW * _horizontalRatio;
                        double rightW = usableW - leftW;
                        result.Add(new SplitPaneRect(0, _slots[0], 0.0, 0.0, leftW, h, _activeSlotIndex == 0));
                        result.Add(new SplitPaneRect(1, _slots[1], leftW + split, 0.0, rightW, h, _activeSlotIndex == 1));
                        break;
                    }

                    case SplitLayoutMode.Vertical2:
                    {
                        double usableH = Math.Max(0.0, h - split);
                        double topH = usableH * _verticalRatio;
                        double bottomH = usableH - topH;
                        result.Add(new SplitPaneRect(0, _slots[0], 0.0, 0.0, w, topH, _activeSlotIndex == 0));
                        result.Add(new SplitPaneRect(1, _slots[1], 0.0, topH + split, w, bottomH, _activeSlotIndex == 1));
                        break;
                    }

                    case SplitLayoutMode.Grid2x2:
                    {
                        double usableW = Math.Max(0.0, w - split);
                        double usableH = Math.Max(0.0, h - split);
                        double leftW = usableW * _horizontalRatio;
                        double rightW = usableW - leftW;
                        double topH = usableH * _verticalRatio;
                        double bottomH = usableH - topH;
                        result.Add(new SplitPaneRect(0, _slots[0], 0.0, 0.0, leftW, topH, _activeSlotIndex == 0));
                        result.Add(new SplitPaneRect(1, _slots[1], leftW + split, 0.0, rightW, topH, _activeSlotIndex == 1));
                        result.Add(new SplitPaneRect(2, _slots[2], 0.0, topH + split, leftW, bottomH, _activeSlotIndex == 2));
                        result.Add(new SplitPaneRect(3, _slots[3], leftW + split, topH + split, rightW, bottomH, _activeSlotIndex == 3));
                        break;
                    }
                }

                return result;
            }
        }

        public int HitTestSlot(double x, double y, double totalWidth, double totalHeight)
        {
            IReadOnlyList<SplitPaneRect> bounds = ComputePaneBounds(totalWidth, totalHeight);
            for (int i = 0; i < bounds.Count; i++)
            {
                if (bounds[i].Contains(x, y))
                {
                    return bounds[i].SlotIndex;
                }
            }
            return -1;
        }

        private static double ClampRatio(double ratio)
        {
            if (double.IsNaN(ratio) || double.IsInfinity(ratio))
            {
                return DefaultSplitRatio;
            }
            return Math.Clamp(ratio, MinSplitRatio, MaxSplitRatio);
        }

        private int FindSlotLocked(string sessionId, int maxCount = MaxSlots)
        {
            int limit = Math.Min(maxCount, MaxSlots);
            for (int i = 0; i < limit; i++)
            {
                if (string.Equals(_slots[i], sessionId, StringComparison.Ordinal))
                {
                    return i;
                }
            }
            return -1;
        }

        private string?[] CopyVisibleSlotsLocked()
        {
            int count = GetVisibleSlotCount(_layoutMode);
            var copy = new string?[count];
            Array.Copy(_slots, copy, count);
            return copy;
        }

        private SplitLayoutChangedEventArgs CreateArgsLocked()
        {
            return new SplitLayoutChangedEventArgs(
                _layoutMode,
                _activeSlotIndex,
                CopyVisibleSlotsLocked(),
                _horizontalRatio,
                _verticalRatio);
        }
    }

#if !PQSHELL_TERMINAL_CORE_ONLY
    /// <summary>
    /// Responsive WPF split-pane container rendering 1, 2 (horizontal or vertical), or 4 (2x2 grid)
    /// live terminal panes with draggable <see cref="TerminalThemePalette"/>-themed dividers.
    /// Uses zero raw WPF controls or hardcoded colors.
    /// </summary>
    public sealed class SplitPaneHost : Grid, IDisposable
    {
        private readonly SplitPaneLayoutController _controller;
        private readonly TerminalThemePalette _palette;
        private readonly Func<string, FrameworkElement?> _paneElementProvider;
        private SplitLayoutMode? _renderedMode;
        private int _renderedActiveSlot = -1;
        private string?[] _renderedSlots = Array.Empty<string?>();
        private bool _disposed;

        public SplitPaneHost(
            SplitPaneLayoutController controller,
            TerminalThemePalette palette,
            Func<string, FrameworkElement?> paneElementProvider)
        {
            _controller = controller ?? throw new ArgumentNullException(nameof(controller));
            _palette = palette ?? throw new ArgumentNullException(nameof(palette));
            _paneElementProvider = paneElementProvider ?? throw new ArgumentNullException(nameof(paneElementProvider));

            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            ClipToBounds = true;

            AutomationProperties.SetName(this, "Terminal split pane host");
            AutomationProperties.SetAutomationId(this, "pqshell.terminal.splithost");

            _controller.LayoutChanged += OnLayoutChanged;
            _palette.Changed += OnPaletteChanged;

            RebuildLayout();
        }

        public SplitPaneLayoutController Controller => _controller;

        public void RefreshLayout()
        {
            if (_disposed)
            {
                return;
            }
            RebuildLayout();
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _controller.LayoutChanged -= OnLayoutChanged;
            _palette.Changed -= OnPaletteChanged;
            DetachAllChildElements();
        }

        private void OnLayoutChanged(object? sender, SplitLayoutChangedEventArgs e)
        {
            if (_disposed)
            {
                return;
            }
            if (Dispatcher.CheckAccess())
            {
                ApplyLayoutChange(e);
            }
            else
            {
                _ = Dispatcher.BeginInvoke(new Action(() => ApplyLayoutChange(e)));
            }
        }

        private void ApplyLayoutChange(SplitLayoutChangedEventArgs e)
        {
            if (_disposed)
            {
                return;
            }
            if (CanUpdateRatiosInPlace(e))
            {
                UpdateGridRatiosInPlace(e.LayoutMode, e.HorizontalRatio, e.VerticalRatio);
                return;
            }
            RebuildLayout();
        }

        private bool CanUpdateRatiosInPlace(SplitLayoutChangedEventArgs e)
        {
            if (_renderedMode != e.LayoutMode || _renderedActiveSlot != e.ActiveSlotIndex)
            {
                return false;
            }
            if (_renderedSlots.Length != e.VisibleSlotSessionIds.Count)
            {
                return false;
            }
            for (int i = 0; i < _renderedSlots.Length; i++)
            {
                if (!string.Equals(_renderedSlots[i], e.VisibleSlotSessionIds[i], StringComparison.Ordinal))
                {
                    return false;
                }
            }
            return e.LayoutMode switch
            {
                SplitLayoutMode.Single => RowDefinitions.Count == 1 && ColumnDefinitions.Count == 1,
                SplitLayoutMode.Horizontal2 => RowDefinitions.Count == 1 && ColumnDefinitions.Count == 3,
                SplitLayoutMode.Vertical2 => RowDefinitions.Count == 3 && ColumnDefinitions.Count == 1,
                SplitLayoutMode.Grid2x2 => RowDefinitions.Count == 3 && ColumnDefinitions.Count == 3,
                _ => false
            };
        }

        private void UpdateGridRatiosInPlace(SplitLayoutMode mode, double hRatio, double vRatio)
        {
            if (mode == SplitLayoutMode.Horizontal2 || mode == SplitLayoutMode.Grid2x2)
            {
                ColumnDefinitions[0].Width = new GridLength(hRatio, GridUnitType.Star);
                ColumnDefinitions[2].Width = new GridLength(1.0 - hRatio, GridUnitType.Star);
            }
            if (mode == SplitLayoutMode.Vertical2 || mode == SplitLayoutMode.Grid2x2)
            {
                RowDefinitions[0].Height = new GridLength(vRatio, GridUnitType.Star);
                RowDefinitions[2].Height = new GridLength(1.0 - vRatio, GridUnitType.Star);
            }
        }

        private void OnPaletteChanged(object? sender, EventArgs e)
        {
            if (_disposed)
            {
                return;
            }
            if (Dispatcher.CheckAccess())
            {
                RebuildLayout();
            }
            else
            {
                _ = Dispatcher.BeginInvoke(new Action(RebuildLayout));
            }
        }

        private void DetachAllChildElements()
        {
            foreach (UIElement child in Children)
            {
                if (child is SplitPaneSlotContainer slot)
                {
                    slot.DetachContent();
                }
            }
            Children.Clear();
        }

        private void RebuildLayout()
        {
            DetachAllChildElements();
            RowDefinitions.Clear();
            ColumnDefinitions.Clear();

            double thickness = Math.Max(2.0, _controller.SplitterThickness);
            SplitLayoutMode mode = _controller.LayoutMode;
            IReadOnlyList<string?> visible = _controller.VisibleSlotSessionIds;
            int activeSlot = _controller.ActiveSlotIndex;

            switch (mode)
            {
                case SplitLayoutMode.Single:
                    RowDefinitions.Add(new RowDefinition { Height = new GridLength(1.0, GridUnitType.Star) });
                    ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
                    AddSlot(0, 0, 0, visible.Count > 0 ? visible[0] : null, activeSlot == 0);
                    break;

                case SplitLayoutMode.Horizontal2:
                    RowDefinitions.Add(new RowDefinition { Height = new GridLength(1.0, GridUnitType.Star) });
                    ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(_controller.HorizontalRatio, GridUnitType.Star) });
                    ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(thickness, GridUnitType.Pixel) });
                    ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0 - _controller.HorizontalRatio, GridUnitType.Star) });
                    AddSlot(0, 0, 0, visible.Count > 0 ? visible[0] : null, activeSlot == 0);
                    AddDivider(isHorizontalDivider: true, row: 0, column: 1, rowSpan: 1, columnSpan: 1);
                    AddSlot(1, 0, 2, visible.Count > 1 ? visible[1] : null, activeSlot == 1);
                    break;

                case SplitLayoutMode.Vertical2:
                    RowDefinitions.Add(new RowDefinition { Height = new GridLength(_controller.VerticalRatio, GridUnitType.Star) });
                    RowDefinitions.Add(new RowDefinition { Height = new GridLength(thickness, GridUnitType.Pixel) });
                    RowDefinitions.Add(new RowDefinition { Height = new GridLength(1.0 - _controller.VerticalRatio, GridUnitType.Star) });
                    ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
                    AddSlot(0, 0, 0, visible.Count > 0 ? visible[0] : null, activeSlot == 0);
                    AddDivider(isHorizontalDivider: false, row: 1, column: 0, rowSpan: 1, columnSpan: 1);
                    AddSlot(1, 2, 0, visible.Count > 1 ? visible[1] : null, activeSlot == 1);
                    break;

                case SplitLayoutMode.Grid2x2:
                    RowDefinitions.Add(new RowDefinition { Height = new GridLength(_controller.VerticalRatio, GridUnitType.Star) });
                    RowDefinitions.Add(new RowDefinition { Height = new GridLength(thickness, GridUnitType.Pixel) });
                    RowDefinitions.Add(new RowDefinition { Height = new GridLength(1.0 - _controller.VerticalRatio, GridUnitType.Star) });
                    ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(_controller.HorizontalRatio, GridUnitType.Star) });
                    ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(thickness, GridUnitType.Pixel) });
                    ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0 - _controller.HorizontalRatio, GridUnitType.Star) });
                    AddSlot(0, 0, 0, visible.Count > 0 ? visible[0] : null, activeSlot == 0);
                    AddSlot(1, 0, 2, visible.Count > 1 ? visible[1] : null, activeSlot == 1);
                    AddSlot(2, 2, 0, visible.Count > 2 ? visible[2] : null, activeSlot == 2);
                    AddSlot(3, 2, 2, visible.Count > 3 ? visible[3] : null, activeSlot == 3);
                    AddDivider(isHorizontalDivider: true, row: 0, column: 1, rowSpan: 3, columnSpan: 1);
                    AddDivider(isHorizontalDivider: false, row: 1, column: 0, rowSpan: 1, columnSpan: 3);
                    break;
            }

            _renderedMode = mode;
            _renderedActiveSlot = activeSlot;
            var snapshot = new string?[visible.Count];
            for (int i = 0; i < visible.Count; i++)
            {
                snapshot[i] = visible[i];
            }
            _renderedSlots = snapshot;
        }

        private void AddSlot(int slotIndex, int row, int column, string? sessionId, bool isActive)
        {
            FrameworkElement? content = null;
            if (!string.IsNullOrWhiteSpace(sessionId))
            {
                content = _paneElementProvider(sessionId);
                if (content != null && content.Parent is Panel oldParent)
                {
                    oldParent.Children.Remove(content);
                }
            }

            var container = new SplitPaneSlotContainer(slotIndex, _palette, isActive, content, () => _controller.FocusSlot(slotIndex));
            SetRow(container, row);
            SetColumn(container, column);
            Children.Add(container);
        }

        private void AddDivider(bool isHorizontalDivider, int row, int column, int rowSpan, int columnSpan)
        {
            var divider = new SplitPaneDividerElement(
                _palette,
                isHorizontalDivider,
                delta =>
                {
                    double extent = isHorizontalDivider ? ActualWidth : ActualHeight;
                    _controller.ResizeByDelta(isHorizontalDivider, delta, extent);
                },
                () => _controller.ResetRatios(),
                () => this);
            SetRow(divider, row);
            SetColumn(divider, column);
            SetRowSpan(divider, rowSpan);
            SetColumnSpan(divider, columnSpan);
            Panel.SetZIndex(divider, 10);
            Children.Add(divider);
        }
    }

    internal sealed class SplitPaneSlotContainer : DockPanel
    {
        private readonly SplitPaneFocusBar _focusBar;
        private FrameworkElement? _content;

        public SplitPaneSlotContainer(
            int slotIndex,
            TerminalThemePalette palette,
            bool isActive,
            FrameworkElement? content,
            Action onActivate)
        {
            LastChildFill = true;
            ClipToBounds = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;

            AutomationProperties.SetName(this, $"Terminal pane slot {slotIndex + 1}");
            AutomationProperties.SetAutomationId(this, $"pqshell.terminal.slot.{slotIndex}");

            _focusBar = new SplitPaneFocusBar(palette, isActive);
            DockPanel.SetDock(_focusBar, Dock.Top);
            Children.Add(_focusBar);

            if (content != null)
            {
                _content = content;
                Children.Add(content);
            }
            else
            {
                Children.Add(new SplitPaneEmptyPlaceholder(palette, slotIndex));
            }

            PreviewMouseDown += (_, _) => onActivate();
        }

        public void DetachContent()
        {
            if (_content != null)
            {
                Children.Remove(_content);
                _content = null;
            }
        }
    }

    internal sealed class SplitPaneFocusBar : FrameworkElement
    {
        private readonly TerminalThemePalette _palette;
        private readonly bool _isActive;

        public SplitPaneFocusBar(TerminalThemePalette palette, bool isActive)
        {
            _palette = palette;
            _isActive = isActive;
            Height = isActive ? 2.0 : 1.0;
        }

        protected override void OnRender(DrawingContext dc)
        {
            if (ActualWidth <= 0.0 || ActualHeight <= 0.0)
            {
                return;
            }
            Brush brush = _palette.GetChromeBrush(_isActive ? TerminalChromeToken.FocusRing : TerminalChromeToken.SearchBarBorder);
            dc.DrawRectangle(brush, null, new Rect(0.0, 0.0, ActualWidth, ActualHeight));
        }
    }

    internal sealed class SplitPaneEmptyPlaceholder : FrameworkElement
    {
        private readonly TerminalThemePalette _palette;
        private readonly int _slotIndex;

        public SplitPaneEmptyPlaceholder(TerminalThemePalette palette, int slotIndex)
        {
            _palette = palette;
            _slotIndex = slotIndex;
        }

        protected override void OnRender(DrawingContext dc)
        {
            double w = ActualWidth;
            double h = ActualHeight;
            if (w <= 1.0 || h <= 1.0)
            {
                return;
            }

            dc.DrawRectangle(_palette.GetChromeBrush(TerminalChromeToken.Background), null, new Rect(0.0, 0.0, w, h));
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var tf = new Typeface(new FontFamily(_palette.Metrics.MonospaceFontFamily), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            var label = new FormattedText(
                $"Empty pane {_slotIndex + 1} - select a tab to display it here",
                System.Globalization.CultureInfo.CurrentUICulture,
                FlowDirection.LeftToRight,
                tf,
                Math.Max(10.0, _palette.Metrics.FontSize),
                _palette.GetChromeBrush(TerminalChromeToken.MutedForeground),
                ppd);
            double x = Math.Max(8.0, (w - label.Width) * 0.5);
            double y = Math.Max(8.0, (h - label.Height) * 0.5);
            dc.DrawText(label, new Point(x, y));
        }
    }

    internal sealed class SplitPaneDividerElement : FrameworkElement
    {
        private readonly TerminalThemePalette _palette;
        private readonly bool _isHorizontalDivider;
        private readonly Action<double> _onDelta;
        private readonly Action _onReset;
        private readonly Func<IInputElement> _coordinateRootProvider;
        private bool _dragging;
        private Point _lastPos;

        public SplitPaneDividerElement(
            TerminalThemePalette palette,
            bool isHorizontalDivider,
            Action<double> onDelta,
            Action onReset,
            Func<IInputElement> coordinateRootProvider)
        {
            _palette = palette;
            _isHorizontalDivider = isHorizontalDivider;
            _onDelta = onDelta;
            _onReset = onReset;
            _coordinateRootProvider = coordinateRootProvider;

            Cursor = isHorizontalDivider ? Cursors.SizeWE : Cursors.SizeNS;
            AutomationProperties.SetName(this, isHorizontalDivider ? "Vertical split divider" : "Horizontal split divider");
            AutomationProperties.SetAutomationId(
                this,
                isHorizontalDivider ? "pqshell.terminal.splitter.horizontal" : "pqshell.terminal.splitter.vertical");
        }

        protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
        {
            if (e.ClickCount >= 2)
            {
                _onReset();
                e.Handled = true;
                return;
            }

            _dragging = true;
            _lastPos = e.GetPosition(_coordinateRootProvider());
            CaptureMouse();
            e.Handled = true;
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            if (_dragging && e.LeftButton == MouseButtonState.Pressed)
            {
                Point current = e.GetPosition(_coordinateRootProvider());
                double delta = _isHorizontalDivider ? current.X - _lastPos.X : current.Y - _lastPos.Y;
                _lastPos = current;
                if (Math.Abs(delta) > 0.25)
                {
                    _onDelta(delta);
                }
                e.Handled = true;
            }
        }

        protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
        {
            if (_dragging)
            {
                _dragging = false;
                ReleaseMouseCapture();
                e.Handled = true;
            }
        }

        protected override void OnRender(DrawingContext dc)
        {
            double w = ActualWidth;
            double h = ActualHeight;
            if (w <= 0.0 || h <= 0.0)
            {
                return;
            }
            dc.DrawRectangle(_palette.GetChromeBrush(TerminalChromeToken.SearchBarBorder), null, new Rect(0.0, 0.0, w, h));
        }
    }
#endif
}
