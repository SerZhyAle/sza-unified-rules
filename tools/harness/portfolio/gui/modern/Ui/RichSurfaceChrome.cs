#nullable enable
using System;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using Sza.UiKit.Controls;
using Sza.UiKit.Host;
using Sza.UiKit.Model;
using Sza.UiKit.Theme;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Resolves <see cref="Sza.UiKit"/> theme brushes and metrics strictly through
    /// <see cref="ThemeResources"/> and <see cref="MetricResources"/> (zero color construction
    /// or hex literals in UI code).
    /// </summary>
    public sealed class RichSurfacePaletteResolver : IDisposable
    {
        private readonly PqKitHost _host;
        private ResourceDictionary _themeDict;
        private ResourceDictionary _metricDict;
        private bool _disposed;

        public RichSurfacePaletteResolver(PqKitHost host)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _themeDict = ThemeResources.Build(_host.Palette(), _host);
            _metricDict = MetricResources.Build(_host.Metrics());
            _host.ThemeChanged += OnThemeChanged;
            _host.ScaleChanged += OnScaleChanged;
        }

        public PqKitHost Host => _host;

        public event EventHandler? ThemeOrScaleChanged;

        public RichSurfaceThemeTokenMap BuildTokenMap()
        {
            KitPalette palette = _host.Palette();
            string profile = _host.Profile == KitProfile.Ordinary ? "Comfortable" : "Compact";
            return RichSurfaceThemeTokenMap.CreateDefault(palette.IsDark, palette.IsHighContrast, profile);
        }

        public RichSurfaceMetricsSnapshot BuildMetricsSnapshot()
        {
            KitMetrics m = _host.Metrics();
            bool comfortable = _host.Profile == KitProfile.Ordinary;
            RichSurfaceMetricsSnapshot snap = comfortable
                ? RichSurfaceMetricsSnapshot.Comfortable(m.TextScaleFactor)
                : RichSurfaceMetricsSnapshot.Compact(m.TextScaleFactor);
            snap.TextSize = m.Text > 0 ? m.Text : snap.TextSize;
            snap.SmallTextSize = m.TextSmall > 0 ? m.TextSmall : snap.SmallTextSize;
            snap.TitleTextSize = m.TitleText > 0 ? m.TitleText : snap.TitleTextSize;
            snap.ControlHeight = m.ControlHeight > 0 ? m.ControlHeight : snap.ControlHeight;
            snap.RowHeight = m.RowHeight > 0 ? m.RowHeight : snap.RowHeight;
            snap.Gap = m.Gap > 0 ? m.Gap : snap.Gap;
            snap.Gutter = m.Gutter > 0 ? m.Gutter : snap.Gutter;
            snap.BorderThickness = m.Border > 0 ? m.Border : snap.BorderThickness;
            snap.CornerRadius = m.Radius >= 0 ? m.Radius : snap.CornerRadius;
            return snap;
        }

        public Brush? ResolveBrush(FrameworkElement? scope, string roleKey)
        {
            string resKey = ThemeResources.Key(roleKey);
            if (scope != null && scope.TryFindResource(resKey) is Brush scopedBrush)
            {
                return scopedBrush;
            }
            if (_themeDict.Contains(resKey) && _themeDict[resKey] is Brush cachedBrush)
            {
                return cachedBrush;
            }
            return null;
        }

        public double ResolveMetric(string memberName, double fallback)
        {
            string key = MetricResources.Key(memberName);
            if (_metricDict.Contains(key) && _metricDict[key] is double val)
            {
                return val;
            }
            return fallback;
        }

        public Pen? CreatePen(FrameworkElement? scope, string roleKey, double thickness = 1.0, ChartStrokeStyle strokeStyle = ChartStrokeStyle.Solid)
        {
            Brush? brush = ResolveBrush(scope, roleKey);
            if (brush == null)
            {
                return null;
            }
            var pen = new Pen(brush, Math.Max(0.5, thickness));
            switch (strokeStyle)
            {
                case ChartStrokeStyle.Dashed:
                    pen.DashStyle = new DashStyle(new[] { 6.0, 3.0 }, 0);
                    break;
                case ChartStrokeStyle.Dotted:
                    pen.DashStyle = new DashStyle(new[] { 1.5, 2.5 }, 0);
                    break;
                case ChartStrokeStyle.DashDot:
                    pen.DashStyle = new DashStyle(new[] { 6.0, 2.5, 1.5, 2.5 }, 0);
                    break;
            }
            pen.Freeze();
            return pen;
        }

        public void RefreshCaches()
        {
            _themeDict = ThemeResources.Build(_host.Palette(), _host);
            _metricDict = MetricResources.Build(_host.Metrics());
        }

        private void OnThemeChanged(object? sender, EventArgs e)
        {
            _themeDict = ThemeResources.Build(_host.Palette(), _host);
            ThemeOrScaleChanged?.Invoke(this, EventArgs.Empty);
        }

        private void OnScaleChanged(object? sender, EventArgs e)
        {
            _metricDict = MetricResources.Build(_host.Metrics());
            ThemeOrScaleChanged?.Invoke(this, EventArgs.Empty);
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _host.ThemeChanged -= OnThemeChanged;
            _host.ScaleChanged -= OnScaleChanged;
        }
    }

    /// <summary>
    /// Base DPI-aware <see cref="FrameworkElement"/> renderer for rich surfaces, keeping UI chrome
    /// free of raw WPF control instantiations and color literals while providing keyboard focus cues
    /// and UI Automation peers.
    /// </summary>
    public abstract class RichSurfaceElementBase : FrameworkElement
    {
        protected RichSurfaceElementBase(PqKitHost host, RichSurfacePaletteResolver resolver, IRichSurfaceHost surface)
        {
            Host = host ?? throw new ArgumentNullException(nameof(host));
            Resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            Surface = surface ?? throw new ArgumentNullException(nameof(surface));

            Focusable = true;
            ClipToBounds = true;
            FocusVisualStyle = null;

            AutomationProperties.SetName(this, surface.Accessibility.AccessibleName);
            AutomationProperties.SetAutomationId(this, surface.Accessibility.AutomationId);
            AutomationProperties.SetHelpText(this, surface.Accessibility.KeyboardHint);

            Loaded += OnLoaded;
            Unloaded += OnUnloaded;
            GotKeyboardFocus += (_, _) => InvalidateVisual();
            LostKeyboardFocus += (_, _) => InvalidateVisual();
        }

        protected PqKitHost Host { get; }
        protected RichSurfacePaletteResolver Resolver { get; }
        protected IRichSurfaceHost Surface { get; }

        protected double PixelsPerDip => VisualTreeHelper.GetDpi(this).PixelsPerDip;

        protected FormattedText CreateText(
            string text,
            double fontSize,
            Brush? foreground,
            bool monospace = false,
            FontWeight? weight = null,
            FontStyle? style = null)
        {
            string familyName = monospace ? "Cascadia Mono, Consolas, Courier New" : Host.FontFamilyName;
            var typeface = new Typeface(
                new FontFamily(familyName),
                style ?? FontStyles.Normal,
                weight ?? FontWeights.Normal,
                FontStretches.Normal);

            return new FormattedText(
                text ?? string.Empty,
                Host.UiCulture,
                FlowDirection.LeftToRight,
                typeface,
                Math.Max(8.0, fontSize),
                foreground,
                PixelsPerDip);
        }

        protected void DrawFocusRing(DrawingContext dc, Rect bounds)
        {
            if (!IsKeyboardFocused)
            {
                return;
            }
            Pen? ringPen = Resolver.CreatePen(this, "AccentRing", 1.5);
            if (ringPen != null && bounds.Width > 4 && bounds.Height > 4)
            {
                dc.DrawRectangle(null, ringPen, new Rect(1, 1, bounds.Width - 2, bounds.Height - 2));
            }
        }

        protected override AutomationPeer OnCreateAutomationPeer()
        {
            return new RichSurfaceAutomationPeer(this, Surface);
        }

        private void OnLoaded(object sender, RoutedEventArgs e)
        {
            Resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
            SyncHostAppearance();
        }

        private void OnUnloaded(object sender, RoutedEventArgs e)
        {
            Resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            Dispatcher.BeginInvoke(new Action(SyncHostAppearance));
        }

        private void SyncHostAppearance()
        {
            Surface.ApplyTheme(Resolver.BuildTokenMap());
            Surface.ApplyMetrics(Resolver.BuildMetricsSnapshot());
            InvalidateMeasure();
            InvalidateVisual();
        }
    }

    internal sealed class RichSurfaceAutomationPeer : FrameworkElementAutomationPeer
    {
        private readonly IRichSurfaceHost _surface;

        public RichSurfaceAutomationPeer(FrameworkElement owner, IRichSurfaceHost surface)
            : base(owner)
        {
            _surface = surface;
        }

        protected override string GetNameCore() => _surface.Accessibility.AccessibleName;
        protected override string GetAutomationIdCore() => _surface.Accessibility.AutomationId;
        protected override string GetHelpTextCore() => _surface.Accessibility.KeyboardHint;
        protected override string GetItemStatusCore() => _surface.GetAccessibleSummary();
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Document;
    }

    internal static class RichSurfaceLayoutHelper
    {
        public static FrameworkElement CreateSurfaceShell(
            PqKitHost host,
            KitCommand[] commands,
            KitTextBox? searchBox,
            FrameworkElement viewport,
            string accessibleName,
            string automationId)
        {
            var root = new DockPanel { LastChildFill = true };
            AutomationProperties.SetName(root, accessibleName);
            AutomationProperties.SetAutomationId(root, automationId + ".shell");

            if (commands.Length > 0)
            {
                var bar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
                AutomationProperties.SetName(bar, accessibleName + " commands");
                AutomationProperties.SetAutomationId(bar, automationId + ".commands");
                DockPanel.SetDock(bar, Dock.Top);
                root.Children.Add(bar);
            }

            if (searchBox != null)
            {
                var metrics = host.Metrics();
                searchBox.Margin = new Thickness(metrics.Gap, metrics.Gap / 2.0, metrics.Gap, metrics.Gap / 2.0);
                DockPanel.SetDock(searchBox, Dock.Top);
                root.Children.Add(searchBox);
            }

            root.Children.Add(viewport);
            return root;
        }
    }
}
