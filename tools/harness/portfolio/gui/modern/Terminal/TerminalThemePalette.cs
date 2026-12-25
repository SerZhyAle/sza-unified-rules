#nullable enable
using System;
using System.Collections.Generic;
using System.Linq;
#if !PQSHELL_TERMINAL_CORE_ONLY
using System.Windows;
using System.Windows.Media;
using PQShell.Modern.Host;
using Sza.UiKit.Host;
using Sza.UiKit.Theme;
#endif

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Visual chrome tokens used by the terminal viewport and search bar.
    /// Every token maps strictly onto a <c>Sza.UiKit</c> <c>KitPalette</c> role name.
    /// </summary>
    public enum TerminalChromeToken : byte
    {
        Background = 0,
        Foreground = 1,
        MutedForeground = 2,
        CursorFill = 3,
        CursorText = 4,
        SelectionBackground = 5,
        SelectionForeground = 6,
        SearchMatchBackground = 7,
        SearchMatchForeground = 8,
        SearchActiveMatchBackground = 9,
        SearchActiveMatchForeground = 10,
        SearchBarBackground = 11,
        SearchBarBorder = 12,
        FocusRing = 13,
        ScrollIndicatorTrack = 14,
        ScrollIndicatorThumb = 15
    }

    /// <summary>
    /// Pure-.NET RGB triplet used for theme-token contrast math without requiring WPF types.
    /// </summary>
    public readonly struct TerminalRgbColor : IEquatable<TerminalRgbColor>
    {
        public TerminalRgbColor(byte r, byte g, byte b)
        {
            R = r;
            G = g;
            B = b;
        }

        public byte R { get; }
        public byte G { get; }
        public byte B { get; }

        public bool Equals(TerminalRgbColor other) => R == other.R && G == other.G && B == other.B;
        public override bool Equals(object? obj) => obj is TerminalRgbColor other && Equals(other);
        public override int GetHashCode() => HashCode.Combine(R, G, B);
        public static bool operator ==(TerminalRgbColor left, TerminalRgbColor right) => left.Equals(right);
        public static bool operator !=(TerminalRgbColor left, TerminalRgbColor right) => !left.Equals(right);
        public override string ToString() => $"RGB({R},{G},{B})";
    }

    /// <summary>
    /// Declarative mapping from one <see cref="TerminalSemanticPaletteSlot"/> to <c>Sza.UiKit</c> roles.
    /// </summary>
    public sealed class TerminalSlotRoleSpec
    {
        public TerminalSlotRoleSpec(
            TerminalSemanticPaletteSlot slot,
            string primaryKitRole,
            string? secondaryKitRole = null,
            double secondaryBlendShare = 0.0,
            string? highContrastKitRole = null)
        {
            Slot = slot;
            PrimaryKitRole = primaryKitRole ?? throw new ArgumentNullException(nameof(primaryKitRole));
            SecondaryKitRole = secondaryKitRole;
            SecondaryBlendShare = Math.Clamp(secondaryBlendShare, 0.0, 1.0);
            HighContrastKitRole = highContrastKitRole ?? primaryKitRole;
        }

        public TerminalSemanticPaletteSlot Slot { get; }
        public string PrimaryKitRole { get; }
        public string? SecondaryKitRole { get; }
        public double SecondaryBlendShare { get; }
        public string HighContrastKitRole { get; }
    }

    /// <summary>
    /// Framework-independent mapping table from terminal semantic slots and chrome tokens onto
    /// <c>Sza.UiKit</c> <c>KitPalette</c> role names, plus WCAG AA contrast and blending helpers.
    /// Contains zero raw hex or RGB literals.
    /// </summary>
    public static class TerminalThemeTokenTable
    {
        public const double WcagAaContrastRatio = 4.5;

        private static readonly IReadOnlyDictionary<TerminalSemanticPaletteSlot, TerminalSlotRoleSpec> SlotSpecs =
            new Dictionary<TerminalSemanticPaletteSlot, TerminalSlotRoleSpec>
            {
                [TerminalSemanticPaletteSlot.DefaultForeground] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.DefaultForeground, "TextPrimary", null, 0.0, "TextPrimary"),
                [TerminalSemanticPaletteSlot.DefaultBackground] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.DefaultBackground, "SurfaceSunken", null, 0.0, "SurfaceSunken"),
                [TerminalSemanticPaletteSlot.AnsiBlack] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiBlack, "SurfaceWindow", "TextMuted", 0.15, "SurfaceSunken"),
                [TerminalSemanticPaletteSlot.AnsiRed] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiRed, "DangerInk", null, 0.0, "Danger"),
                [TerminalSemanticPaletteSlot.AnsiGreen] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiGreen, "SuccessInk", null, 0.0, "Success"),
                [TerminalSemanticPaletteSlot.AnsiYellow] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiYellow, "WarningInk", null, 0.0, "Warning"),
                [TerminalSemanticPaletteSlot.AnsiBlue] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiBlue, "InfoInk", null, 0.0, "Link"),
                [TerminalSemanticPaletteSlot.AnsiMagenta] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiMagenta, "AccentRing", "DangerInk", 0.35, "Link"),
                [TerminalSemanticPaletteSlot.AnsiCyan] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiCyan, "Link", "SuccessInk", 0.25, "Link"),
                [TerminalSemanticPaletteSlot.AnsiWhite] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiWhite, "TextMuted", "TextPrimary", 0.45, "TextPrimary"),
                [TerminalSemanticPaletteSlot.AnsiBrightBlack] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiBrightBlack, "TextMuted", null, 0.0, "TextMuted"),
                [TerminalSemanticPaletteSlot.AnsiBrightRed] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiBrightRed, "DangerInk", "TextPrimary", 0.2, "Danger"),
                [TerminalSemanticPaletteSlot.AnsiBrightGreen] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiBrightGreen, "SuccessInk", "TextPrimary", 0.2, "Success"),
                [TerminalSemanticPaletteSlot.AnsiBrightYellow] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiBrightYellow, "WarningInk", "TextPrimary", 0.2, "Warning"),
                [TerminalSemanticPaletteSlot.AnsiBrightBlue] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiBrightBlue, "Link", "TextPrimary", 0.15, "Link"),
                [TerminalSemanticPaletteSlot.AnsiBrightMagenta] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiBrightMagenta, "AccentRing", "TextPrimary", 0.25, "Link"),
                [TerminalSemanticPaletteSlot.AnsiBrightCyan] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiBrightCyan, "InfoInk", "TextPrimary", 0.25, "Link"),
                [TerminalSemanticPaletteSlot.AnsiBrightWhite] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.AnsiBrightWhite, "TextPrimary", null, 0.0, "TextPrimary"),
                [TerminalSemanticPaletteSlot.Surface] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.Surface, "SurfaceRaised", null, 0.0, "SurfaceRaised"),
                [TerminalSemanticPaletteSlot.Muted] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.Muted, "TextMuted", null, 0.0, "TextMuted"),
                [TerminalSemanticPaletteSlot.Accent] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.Accent, "Link", null, 0.0, "Link"),
                [TerminalSemanticPaletteSlot.Success] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.Success, "SuccessInk", null, 0.0, "Success"),
                [TerminalSemanticPaletteSlot.Warning] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.Warning, "WarningInk", null, 0.0, "Warning"),
                [TerminalSemanticPaletteSlot.Danger] = new TerminalSlotRoleSpec(
                    TerminalSemanticPaletteSlot.Danger, "DangerInk", null, 0.0, "Danger")
            };

        private static readonly IReadOnlyDictionary<TerminalChromeToken, string> ChromeRoles =
            new Dictionary<TerminalChromeToken, string>
            {
                [TerminalChromeToken.Background] = "SurfaceSunken",
                [TerminalChromeToken.Foreground] = "TextPrimary",
                [TerminalChromeToken.MutedForeground] = "TextMuted",
                [TerminalChromeToken.CursorFill] = "Accent",
                [TerminalChromeToken.CursorText] = "AccentInk",
                [TerminalChromeToken.SelectionBackground] = "SelectionFill",
                [TerminalChromeToken.SelectionForeground] = "SelectionInk",
                [TerminalChromeToken.SearchMatchBackground] = "MarkBack",
                [TerminalChromeToken.SearchMatchForeground] = "TextPrimary",
                [TerminalChromeToken.SearchActiveMatchBackground] = "Accent",
                [TerminalChromeToken.SearchActiveMatchForeground] = "AccentInk",
                [TerminalChromeToken.SearchBarBackground] = "SurfaceRaised",
                [TerminalChromeToken.SearchBarBorder] = "Border",
                [TerminalChromeToken.FocusRing] = "AccentRing",
                [TerminalChromeToken.ScrollIndicatorTrack] = "SurfaceWindow",
                [TerminalChromeToken.ScrollIndicatorThumb] = "BorderDim"
            };

        public static IReadOnlyDictionary<TerminalSemanticPaletteSlot, TerminalSlotRoleSpec> AllSlotSpecs => SlotSpecs;
        public static IReadOnlyDictionary<TerminalChromeToken, string> AllChromeRoles => ChromeRoles;

        public static TerminalSlotRoleSpec GetSlotSpec(TerminalSemanticPaletteSlot slot)
        {
            if (SlotSpecs.TryGetValue(slot, out TerminalSlotRoleSpec? spec))
            {
                return spec;
            }
            return SlotSpecs[TerminalSemanticPaletteSlot.DefaultForeground];
        }

        public static string GetChromeRole(TerminalChromeToken token)
        {
            if (ChromeRoles.TryGetValue(token, out string? role))
            {
                return role;
            }
            return "TextPrimary";
        }

        /// <summary>
        /// Validates that every mapped terminal slot and chrome role exists in the supplied
        /// <c>Sza.UiKit</c> role set and contains no raw hex color literal.
        /// </summary>
        public static IReadOnlyList<string> ValidateAgainstRoles(IEnumerable<string> validUiKitRoles)
        {
            var errors = new List<string>();
            if (validUiKitRoles == null)
            {
                errors.Add("validUiKitRoles must not be null.");
                return errors;
            }

            var roleSet = new HashSet<string>(validUiKitRoles, StringComparer.Ordinal);
            foreach (TerminalSemanticPaletteSlot slot in Enum.GetValues<TerminalSemanticPaletteSlot>())
            {
                if (!SlotSpecs.TryGetValue(slot, out TerminalSlotRoleSpec? spec))
                {
                    errors.Add($"Missing slot mapping for {slot}.");
                    continue;
                }

                CheckRole(errors, $"Slot.{slot}.Primary", spec.PrimaryKitRole, roleSet);
                if (spec.SecondaryKitRole != null)
                {
                    CheckRole(errors, $"Slot.{slot}.Secondary", spec.SecondaryKitRole, roleSet);
                }
                CheckRole(errors, $"Slot.{slot}.HighContrast", spec.HighContrastKitRole, roleSet);
            }

            foreach (TerminalChromeToken token in Enum.GetValues<TerminalChromeToken>())
            {
                if (!ChromeRoles.TryGetValue(token, out string? role))
                {
                    errors.Add($"Missing chrome token mapping for {token}.");
                    continue;
                }

                CheckRole(errors, $"Chrome.{token}", role, roleSet);
            }

            return errors;
        }

        public static double ComputeRelativeLuminance(TerminalRgbColor color)
        {
            return 0.2126 * Linearize(color.R) + 0.7152 * Linearize(color.G) + 0.0722 * Linearize(color.B);
        }

        public static double ComputeContrastRatio(TerminalRgbColor a, TerminalRgbColor b)
        {
            double l1 = ComputeRelativeLuminance(a);
            double l2 = ComputeRelativeLuminance(b);
            if (l1 < l2)
            {
                double temp = l1;
                l1 = l2;
                l2 = temp;
            }
            return (l1 + 0.05) / (l2 + 0.05);
        }

        public static TerminalRgbColor BlendRgb(TerminalRgbColor top, TerminalRgbColor bottom, double topShare)
        {
            double t = Math.Clamp(topShare, 0.0, 1.0);
            double b = 1.0 - t;
            byte r = (byte)Math.Clamp((int)Math.Round(top.R * t + bottom.R * b), 0, 255);
            byte g = (byte)Math.Clamp((int)Math.Round(top.G * t + bottom.G * b), 0, 255);
            byte bl = (byte)Math.Clamp((int)Math.Round(top.B * t + bottom.B * b), 0, 255);
            return new TerminalRgbColor(r, g, bl);
        }

        /// <summary>
        /// Ensures <paramref name="foreground"/> meets <paramref name="minRatio"/> against
        /// <paramref name="background"/> by blending minimally toward whichever theme anchor
        /// provides stronger contrast.
        /// </summary>
        public static TerminalRgbColor EnsureWcagAaContrast(
            TerminalRgbColor foreground,
            TerminalRgbColor background,
            TerminalRgbColor primaryAnchor,
            TerminalRgbColor fallbackAnchor,
            double minRatio = WcagAaContrastRatio)
        {
            if (ComputeContrastRatio(foreground, background) >= minRatio)
            {
                return foreground;
            }

            TerminalRgbColor targetAnchor =
                ComputeContrastRatio(primaryAnchor, background) >= ComputeContrastRatio(fallbackAnchor, background)
                    ? primaryAnchor
                    : fallbackAnchor;

            if (ComputeContrastRatio(targetAnchor, background) < minRatio)
            {
                return targetAnchor;
            }

            double lo = 0.0;
            double hi = 1.0;
            TerminalRgbColor best = targetAnchor;
            for (int i = 0; i < 12; i++)
            {
                double mid = (lo + hi) * 0.5;
                TerminalRgbColor candidate = BlendRgb(targetAnchor, foreground, mid);
                if (ComputeContrastRatio(candidate, background) >= minRatio)
                {
                    best = candidate;
                    hi = mid;
                }
                else
                {
                    lo = mid;
                }
            }

            return best;
        }

        /// <summary>
        /// Resolves a semantic slot using a dictionary of <c>Sza.UiKit</c> role RGB values,
        /// honoring High Contrast collapse and WCAG AA foreground readability.
        /// </summary>
        public static TerminalRgbColor ResolveSlotRgb(
            TerminalSemanticPaletteSlot slot,
            IReadOnlyDictionary<string, TerminalRgbColor> kitRoleColors,
            bool isDark,
            bool isHighContrast,
            bool isBackground = false)
        {
            if (kitRoleColors == null)
            {
                throw new ArgumentNullException(nameof(kitRoleColors));
            }

            _ = isDark;
            TerminalRgbColor bg = LookupRole(kitRoleColors, "SurfaceSunken");
            TerminalRgbColor textPrimary = LookupRole(kitRoleColors, "TextPrimary");
            TerminalSlotRoleSpec spec = GetSlotSpec(slot);

            if (isHighContrast)
            {
                TerminalRgbColor hcColor = LookupRole(kitRoleColors, spec.HighContrastKitRole);
                if (isBackground || slot == TerminalSemanticPaletteSlot.DefaultBackground || slot == TerminalSemanticPaletteSlot.Surface)
                {
                    return hcColor;
                }
                return EnsureWcagAaContrast(hcColor, bg, textPrimary, bg, WcagAaContrastRatio);
            }

            TerminalRgbColor resolved = LookupRole(kitRoleColors, spec.PrimaryKitRole);
            if (!string.IsNullOrEmpty(spec.SecondaryKitRole) && spec.SecondaryBlendShare > 0.0)
            {
                TerminalRgbColor secondary = LookupRole(kitRoleColors, spec.SecondaryKitRole);
                resolved = BlendRgb(secondary, resolved, spec.SecondaryBlendShare);
            }

            if (isBackground || slot == TerminalSemanticPaletteSlot.DefaultBackground || slot == TerminalSemanticPaletteSlot.Surface)
            {
                return resolved;
            }

            return EnsureWcagAaContrast(resolved, bg, textPrimary, LookupRole(kitRoleColors, "SurfaceRaised"), WcagAaContrastRatio);
        }

        private static TerminalRgbColor LookupRole(IReadOnlyDictionary<string, TerminalRgbColor> map, string role)
        {
            if (map.TryGetValue(role, out TerminalRgbColor color))
            {
                return color;
            }
            if (map.TryGetValue("TextPrimary", out TerminalRgbColor fallback))
            {
                return fallback;
            }
            return map.Values.First();
        }

        private static void CheckRole(List<string> errors, string label, string role, HashSet<string> validRoles)
        {
            if (string.IsNullOrWhiteSpace(role))
            {
                errors.Add($"{label} role is empty.");
                return;
            }
            if (role.Contains('#'))
            {
                errors.Add($"{label} contains forbidden hex literal '{role}'.");
                return;
            }
            if (!validRoles.Contains(role))
            {
                errors.Add($"{label} references unknown Sza.UiKit role '{role}'.");
            }
        }

        private static double Linearize(byte channel)
        {
            double s = channel / 255.0;
            return s <= 0.03928 ? s / 12.92 : Math.Pow((s + 0.055) / 1.055, 2.4);
        }
    }

    /// <summary>
    /// Density- and text-scale-aware terminal layout metrics derived from <c>KitMetrics</c>.
    /// </summary>
    public sealed class TerminalMetricsSnapshot
    {
        public const string DefaultMonospaceFontFamily = "Cascadia Mono, Consolas, Courier New";

        public bool IsComfortable { get; init; }
        public double TextScaleFactor { get; init; } = 1.0;
        public double FontSize { get; init; } = 12.5;
        public double LineHeight { get; init; } = 18.0;
        public double CellWidth { get; init; } = 7.5;
        public double PaddingX { get; init; } = 8.0;
        public double PaddingY { get; init; } = 6.0;
        public double SearchBarHeight { get; init; } = 32.0;
        public double SearchBarGap { get; init; } = 6.0;
        public double BorderThickness { get; init; } = 1.0;
        public double CornerRadius { get; init; } = 4.0;
        public double ScrollbarWidth { get; init; } = 6.0;
        public double FocusRingThickness { get; init; } = 1.5;
        public string MonospaceFontFamily { get; init; } = DefaultMonospaceFontFamily;

        public static TerminalMetricsSnapshot FromDensity(bool isComfortable, double textScaleFactor = 1.0)
        {
            double scale = Math.Clamp(textScaleFactor <= 0.0 ? 1.0 : textScaleFactor, 1.0, 2.25);
            double baseFont = isComfortable ? 13.5 : 12.5;
            double fontSize = Math.Round(baseFont * scale, 1);
            double lineHeight = Math.Ceiling(fontSize * (isComfortable ? 1.48 : 1.38));
            double cellWidth = Math.Round(fontSize * 0.6, 2);

            return new TerminalMetricsSnapshot
            {
                IsComfortable = isComfortable,
                TextScaleFactor = scale,
                FontSize = fontSize,
                LineHeight = Math.Max(14.0, lineHeight),
                CellWidth = Math.Max(6.0, cellWidth),
                PaddingX = isComfortable ? 12.0 : 8.0,
                PaddingY = isComfortable ? 8.0 : 6.0,
                SearchBarHeight = Math.Round((isComfortable ? 38.0 : 32.0) * Math.Max(1.0, (scale + 1.0) * 0.5)),
                SearchBarGap = isComfortable ? 8.0 : 6.0,
                BorderThickness = 1.0,
                CornerRadius = isComfortable ? 6.0 : 4.0,
                ScrollbarWidth = isComfortable ? 8.0 : 6.0,
                FocusRingThickness = 1.5,
                MonospaceFontFamily = DefaultMonospaceFontFamily
            };
        }

        public (int Columns, int Rows) ComputeGridDimensions(double viewportWidthDip, double viewportHeightDip)
        {
            double usableW = Math.Max(CellWidth, viewportWidthDip - (PaddingX * 2.0) - ScrollbarWidth);
            double usableH = Math.Max(LineHeight, viewportHeightDip - (PaddingY * 2.0));
            int cols = Math.Max(1, (int)Math.Floor(usableW / Math.Max(1.0, CellWidth)));
            int rows = Math.Max(1, (int)Math.Floor(usableH / Math.Max(1.0, LineHeight)));
            return (cols, rows);
        }

        /// <summary>
        /// Snaps a DIP coordinate or size to the nearest device pixel boundary at the given DPI scale
        /// (for example 1.0, 1.25, 1.5, 1.75, or 2.0).
        /// </summary>
        public static double SnapToDevicePixels(double dipValue, double pixelsPerDip)
        {
            double ppd = pixelsPerDip <= 0.0 || double.IsNaN(pixelsPerDip) || double.IsInfinity(pixelsPerDip)
                ? 1.0
                : pixelsPerDip;
            return Math.Round(dipValue * ppd, MidpointRounding.AwayFromZero) / ppd;
        }
    }

#if !PQSHELL_TERMINAL_CORE_ONLY
    /// <summary>
    /// WPF theme adapter mapping <see cref="TerminalSemanticPaletteSlot"/> and
    /// <see cref="TerminalChromeToken"/> onto frozen <c>Sza.UiKit</c> <c>KitPalette</c> brushes
    /// and <c>KitMetrics</c> density metrics. Constructs zero raw hex or RGB color literals.
    /// </summary>
    public sealed class TerminalThemePalette : IDisposable
    {
        private readonly PqKitHost? _host;
        private readonly IKitPaletteBridge? _bridge;
        private readonly Dictionary<TerminalSemanticPaletteSlot, Color> _fgColors = new Dictionary<TerminalSemanticPaletteSlot, Color>();
        private readonly Dictionary<TerminalSemanticPaletteSlot, Color> _bgColors = new Dictionary<TerminalSemanticPaletteSlot, Color>();
        private readonly Dictionary<TerminalSemanticPaletteSlot, SolidColorBrush> _fgBrushes = new Dictionary<TerminalSemanticPaletteSlot, SolidColorBrush>();
        private readonly Dictionary<TerminalSemanticPaletteSlot, SolidColorBrush> _bgBrushes = new Dictionary<TerminalSemanticPaletteSlot, SolidColorBrush>();
        private readonly Dictionary<TerminalChromeToken, SolidColorBrush> _chromeBrushes = new Dictionary<TerminalChromeToken, SolidColorBrush>();
        private readonly Dictionary<(Color Fg, Color Bg), SolidColorBrush> _dynamicBrushCache = new Dictionary<(Color, Color), SolidColorBrush>();

        private KitPalette _palette;
        private ResourceDictionary _themeDict;
        private ResourceDictionary _metricDict;
        private TerminalMetricsSnapshot _metrics;
        private Pen _focusRingPen;
        private Pen _searchBarBorderPen;
        private bool _disposed;

        public TerminalThemePalette(PqKitHost host)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _bridge = host;
            _palette = host.Palette();
            _themeDict = ThemeResources.Build(_palette, _bridge);
            _metricDict = MetricResources.Build(host.Metrics());
            _metrics = BuildMetricsSnapshot(host.Metrics());
            _focusRingPen = CreateFrozenPen(GetRoleColor("AccentRing"), _metrics.FocusRingThickness);
            _searchBarBorderPen = CreateFrozenPen(GetRoleColor("Border"), _metrics.BorderThickness);
            RebuildCaches();

            _host.ThemeChanged += OnHostThemeOrScaleChanged;
            _host.ScaleChanged += OnHostThemeOrScaleChanged;
        }

        public TerminalThemePalette(KitPalette palette, KitMetrics metrics, IKitPaletteBridge? bridge = null)
        {
            _palette = palette ?? throw new ArgumentNullException(nameof(palette));
            _bridge = bridge;
            _themeDict = _bridge != null ? ThemeResources.Build(_palette, _bridge) : ThemeResources.Build(_palette);
            _metricDict = MetricResources.Build(metrics ?? throw new ArgumentNullException(nameof(metrics)));
            _metrics = BuildMetricsSnapshot(metrics);
            _focusRingPen = CreateFrozenPen(GetRoleColor("AccentRing"), _metrics.FocusRingThickness);
            _searchBarBorderPen = CreateFrozenPen(GetRoleColor("Border"), _metrics.BorderThickness);
            RebuildCaches();
        }

        public event EventHandler? Changed;

        public KitPalette Palette => _palette;
        public bool IsDark => _palette.IsDark;
        public bool IsHighContrast => _palette.IsHighContrast;
        public TerminalMetricsSnapshot Metrics => _metrics;
        public Pen FocusRingPen => _focusRingPen;
        public Pen SearchBarBorderPen => _searchBarBorderPen;
        public ResourceDictionary ThemeDictionary => _themeDict;
        public ResourceDictionary MetricDictionary => _metricDict;

        public Color GetSlotColor(TerminalSemanticPaletteSlot slot, bool isBackground = false)
        {
            Dictionary<TerminalSemanticPaletteSlot, Color> map = isBackground ? _bgColors : _fgColors;
            if (map.TryGetValue(slot, out Color color))
            {
                return color;
            }
            return isBackground ? GetRoleColor("SurfaceSunken") : GetRoleColor("TextPrimary");
        }

        public SolidColorBrush GetSlotBrush(TerminalSemanticPaletteSlot slot, bool isBackground = false)
        {
            Dictionary<TerminalSemanticPaletteSlot, SolidColorBrush> map = isBackground ? _bgBrushes : _fgBrushes;
            if (map.TryGetValue(slot, out SolidColorBrush? brush))
            {
                return brush;
            }
            return GetChromeBrush(isBackground ? TerminalChromeToken.Background : TerminalChromeToken.Foreground);
        }

        public SolidColorBrush GetChromeBrush(TerminalChromeToken token)
        {
            if (_chromeBrushes.TryGetValue(token, out SolidColorBrush? brush))
            {
                return brush;
            }
            return PqThemePalette.CreateFrozenBrush(GetRoleColor(TerminalThemeTokenTable.GetChromeRole(token)));
        }

        /// <summary>
        /// Resolves foreground and background brushes for a single terminal cell style,
        /// honoring High Contrast semantic collapse, <see cref="TerminalCellAttributes.Inverse"/>,
        /// <see cref="TerminalCellAttributes.Dim"/>, <see cref="TerminalCellAttributes.Hidden"/>,
        /// and WCAG AA contrast checks.
        /// </summary>
        public void ResolveCellBrushes(TerminalCellStyle style, out Brush foreground, out Brush background)
        {
            TerminalSemanticPaletteSlot fgSlot = _palette.IsHighContrast
                ? style.Foreground.ToSemanticRole()
                : style.Foreground.SemanticSlot;
            TerminalSemanticPaletteSlot bgSlot = _palette.IsHighContrast
                ? style.Background.ToSemanticRole()
                : style.Background.SemanticSlot;

            Color fgColor = style.Foreground.IsDefault
                ? GetSlotColor(TerminalSemanticPaletteSlot.DefaultForeground, isBackground: false)
                : GetSlotColor(fgSlot, isBackground: false);
            Color bgColor = style.Background.IsDefault
                ? GetSlotColor(TerminalSemanticPaletteSlot.DefaultBackground, isBackground: true)
                : GetSlotColor(bgSlot, isBackground: true);

            if ((style.Attributes & TerminalCellAttributes.Inverse) != 0)
            {
                Color swap = fgColor;
                fgColor = bgColor;
                bgColor = swap;
            }

            if ((style.Attributes & TerminalCellAttributes.Hidden) != 0)
            {
                foreground = GetOrCreateFrozenBrush(bgColor, bgColor);
                background = GetOrCreateFrozenBrush(bgColor, bgColor);
                return;
            }

            if ((style.Attributes & TerminalCellAttributes.Dim) != 0)
            {
                fgColor = KitPalette.Blend(fgColor, bgColor, 0.65);
            }

            // Guarantee readable contrast even when explicit SGR fg/bg colors collide.
            double contrast = KitPalette.Contrast(fgColor, bgColor);
            double minContrast = (style.Attributes & TerminalCellAttributes.Dim) != 0 ? 3.5 : TerminalThemeTokenTable.WcagAaContrastRatio;
            if (contrast < minContrast)
            {
                Color textAnchor = GetRoleColor("TextPrimary");
                Color surfaceAnchor = GetRoleColor("SurfaceSunken");
                TerminalRgbColor fixedFg = TerminalThemeTokenTable.EnsureWcagAaContrast(
                    ToRgb(fgColor),
                    ToRgb(bgColor),
                    ToRgb(textAnchor),
                    ToRgb(surfaceAnchor),
                    minContrast);
                fgColor = fixedFg == ToRgb(textAnchor)
                    ? textAnchor
                    : fixedFg == ToRgb(surfaceAnchor)
                        ? surfaceAnchor
                        : KitPalette.Blend(textAnchor, fgColor, 0.55);
                if (KitPalette.Contrast(fgColor, bgColor) < minContrast)
                {
                    fgColor = KitPalette.Contrast(textAnchor, bgColor) >= KitPalette.Contrast(surfaceAnchor, bgColor)
                        ? textAnchor
                        : surfaceAnchor;
                }
            }

            foreground = GetOrCreateFrozenBrush(fgColor, bgColor);
            background = GetOrCreateFrozenBrush(bgColor, bgColor);
        }

        public void Refresh()
        {
            if (_host == null)
            {
                return;
            }
            Apply(_host.Palette(), _host.Metrics());
        }

        public void Apply(KitPalette palette, KitMetrics metrics)
        {
            _palette = palette ?? throw new ArgumentNullException(nameof(palette));
            _themeDict = _bridge != null ? ThemeResources.Build(_palette, _bridge) : ThemeResources.Build(_palette);
            _metricDict = MetricResources.Build(metrics ?? throw new ArgumentNullException(nameof(metrics)));
            _metrics = BuildMetricsSnapshot(metrics);
            RebuildCaches();
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            if (_host != null)
            {
                _host.ThemeChanged -= OnHostThemeOrScaleChanged;
                _host.ScaleChanged -= OnHostThemeOrScaleChanged;
            }
        }

        private void OnHostThemeOrScaleChanged(object? sender, EventArgs e)
        {
            Refresh();
        }

        private void RebuildCaches()
        {
            _fgColors.Clear();
            _bgColors.Clear();
            _fgBrushes.Clear();
            _bgBrushes.Clear();
            _chromeBrushes.Clear();
            _dynamicBrushCache.Clear();

            Color defaultBg = GetRoleColor("SurfaceSunken");
            Color textPrimary = GetRoleColor("TextPrimary");
            Color surfaceRaised = GetRoleColor("SurfaceRaised");

            foreach (TerminalSemanticPaletteSlot slot in Enum.GetValues<TerminalSemanticPaletteSlot>())
            {
                TerminalSlotRoleSpec spec = TerminalThemeTokenTable.GetSlotSpec(slot);
                Color fgColor = ResolveKitColor(spec, _palette.IsHighContrast, isBackground: false, defaultBg, textPrimary, surfaceRaised);
                Color bgColor = ResolveKitColor(spec, _palette.IsHighContrast, isBackground: true, defaultBg, textPrimary, surfaceRaised);
                _fgColors[slot] = fgColor;
                _bgColors[slot] = bgColor;
                _fgBrushes[slot] = PqThemePalette.CreateFrozenBrush(fgColor);
                _bgBrushes[slot] = PqThemePalette.CreateFrozenBrush(bgColor);
            }

            foreach (TerminalChromeToken token in Enum.GetValues<TerminalChromeToken>())
            {
                string role = TerminalThemeTokenTable.GetChromeRole(token);
                Color color = GetRoleColor(role);
                _chromeBrushes[token] = PqThemePalette.CreateFrozenBrush(color);
            }

            _focusRingPen = CreateFrozenPen(GetRoleColor("AccentRing"), _metrics.FocusRingThickness);
            _searchBarBorderPen = CreateFrozenPen(GetRoleColor("Border"), _metrics.BorderThickness);
        }

        private Color ResolveKitColor(
            TerminalSlotRoleSpec spec,
            bool isHighContrast,
            bool isBackground,
            Color defaultBg,
            Color textPrimary,
            Color surfaceRaised)
        {
            if (isHighContrast)
            {
                Color hc = GetRoleColor(spec.HighContrastKitRole);
                if (isBackground || spec.Slot == TerminalSemanticPaletteSlot.DefaultBackground || spec.Slot == TerminalSemanticPaletteSlot.Surface)
                {
                    return hc;
                }
                return EnsureKitContrast(hc, defaultBg, textPrimary, defaultBg, TerminalThemeTokenTable.WcagAaContrastRatio);
            }

            Color c = GetRoleColor(spec.PrimaryKitRole);
            if (!string.IsNullOrEmpty(spec.SecondaryKitRole) && spec.SecondaryBlendShare > 0.0)
            {
                Color secondary = GetRoleColor(spec.SecondaryKitRole);
                c = KitPalette.Blend(secondary, c, spec.SecondaryBlendShare);
            }

            if (isBackground || spec.Slot == TerminalSemanticPaletteSlot.DefaultBackground || spec.Slot == TerminalSemanticPaletteSlot.Surface)
            {
                return c;
            }

            return EnsureKitContrast(c, defaultBg, textPrimary, surfaceRaised, TerminalThemeTokenTable.WcagAaContrastRatio);
        }

        private static Color EnsureKitContrast(Color fg, Color bg, Color primaryAnchor, Color fallbackAnchor, double minRatio)
        {
            if (KitPalette.Contrast(fg, bg) >= minRatio)
            {
                return fg;
            }

            Color target = KitPalette.Contrast(primaryAnchor, bg) >= KitPalette.Contrast(fallbackAnchor, bg)
                ? primaryAnchor
                : fallbackAnchor;
            if (KitPalette.Contrast(target, bg) < minRatio)
            {
                return target;
            }

            double lo = 0.0;
            double hi = 1.0;
            Color best = target;
            for (int i = 0; i < 12; i++)
            {
                double mid = (lo + hi) * 0.5;
                Color candidate = KitPalette.Blend(target, fg, mid);
                if (KitPalette.Contrast(candidate, bg) >= minRatio)
                {
                    best = candidate;
                    hi = mid;
                }
                else
                {
                    lo = mid;
                }
            }
            return best;
        }

        private Color GetRoleColor(string role)
        {
            Color c = default;
            if (_palette.TryGetColor(role, ref c))
            {
                return c;
            }
            if (_themeDict.Contains(ThemeResources.Key(role)) && _themeDict[ThemeResources.Key(role)] is SolidColorBrush b)
            {
                return b.Color;
            }
            return _palette.ColorOf("TextPrimary");
        }

        private SolidColorBrush GetOrCreateFrozenBrush(Color primary, Color keyBg)
        {
            var key = (primary, keyBg);
            if (_dynamicBrushCache.TryGetValue(key, out SolidColorBrush? cached))
            {
                return cached;
            }
            SolidColorBrush created = PqThemePalette.CreateFrozenBrush(primary);
            if (_dynamicBrushCache.Count < 256)
            {
                _dynamicBrushCache[key] = created;
            }
            return created;
        }

        private static Pen CreateFrozenPen(Color color, double thickness)
        {
            var pen = new Pen(PqThemePalette.CreateFrozenBrush(color), Math.Max(0.5, thickness));
            pen.Freeze();
            return pen;
        }

        private static TerminalRgbColor ToRgb(Color c) => new TerminalRgbColor(c.R, c.G, c.B);

        private static TerminalMetricsSnapshot BuildMetricsSnapshot(KitMetrics metrics)
        {
            bool comfortable = metrics.Profile == KitProfile.Ordinary;
            TerminalMetricsSnapshot snap = TerminalMetricsSnapshot.FromDensity(comfortable, metrics.TextScaleFactor);
            double fontSize = metrics.Text > 0 ? Math.Round(metrics.Text, 1) : snap.FontSize;
            double lineHeight = Math.Max(14.0, Math.Ceiling(fontSize * (comfortable ? 1.48 : 1.38)));
            double cellWidth = Math.Max(6.0, Math.Round(fontSize * 0.6, 2));

            return new TerminalMetricsSnapshot
            {
                IsComfortable = comfortable,
                TextScaleFactor = metrics.TextScaleFactor > 0 ? metrics.TextScaleFactor : snap.TextScaleFactor,
                FontSize = fontSize,
                LineHeight = lineHeight,
                CellWidth = cellWidth,
                PaddingX = metrics.Gutter > 0 ? metrics.Gutter : snap.PaddingX,
                PaddingY = metrics.Gap > 0 ? metrics.Gap : snap.PaddingY,
                SearchBarHeight = metrics.ControlHeight > 0 ? Math.Max(snap.SearchBarHeight, metrics.ControlHeight + metrics.Gap) : snap.SearchBarHeight,
                SearchBarGap = metrics.Gap > 0 ? metrics.Gap : snap.SearchBarGap,
                BorderThickness = metrics.Border > 0 ? metrics.Border : snap.BorderThickness,
                CornerRadius = metrics.Radius >= 0 ? metrics.Radius : snap.CornerRadius,
                ScrollbarWidth = snap.ScrollbarWidth,
                FocusRingThickness = snap.FocusRingThickness,
                MonospaceFontFamily = snap.MonospaceFontFamily
            };
        }
    }
#endif
}
