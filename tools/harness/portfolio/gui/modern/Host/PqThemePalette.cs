using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Media;
using Microsoft.Win32;
using PQShell.Modern.State;
using Sza.UiKit.Host;

namespace PQShell.Modern.Host
{
    /// <summary>
    /// Sole module in PQShell.Modern permitted to construct <see cref="Color"/> or read <see cref="SystemColors"/>.
    /// Builds Light, Dark, and High Contrast <see cref="KitPalette"/> instances per APP-STYLE and WCAG AA.
    /// </summary>
    public static class PqThemePalette
    {
        private const int DwmwaUseImmersiveDarkMode = 20;
        private const int DwmwaUseImmersiveDarkModeLegacy = 19;

        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

        private static readonly Dictionary<string, (Color Light, Color Dark)> IdentityTones =
            new Dictionary<string, (Color Light, Color Dark)>(StringComparer.Ordinal)
            {
                ["pq.shell"] = (Color.FromRgb(0x09, 0x69, 0xDA), Color.FromRgb(0x58, 0xA6, 0xFF)),
                ["pq.workspace"] = (Color.FromRgb(0x1A, 0x7F, 0x37), Color.FromRgb(0x3F, 0xB9, 0x50)),
                ["pq.workers"] = (Color.FromRgb(0x82, 0x50, 0xDF), Color.FromRgb(0xBC, 0x8C, 0xFF)),
                ["pq.releases"] = (Color.FromRgb(0x9A, 0x67, 0x00), Color.FromRgb(0xD2, 0x99, 0x22)),
                ["pq.health"] = (Color.FromRgb(0xCF, 0x22, 0x2E), Color.FromRgb(0xF8, 0x51, 0x49))
            };

        // Amber warning highlight pairs for Held rows/status cells (WCAG AA >= 4.5:1 contrast).
        public static readonly Color HeldLightBack = Color.FromRgb(255, 243, 205);
        public static readonly Color HeldLightFore = Color.FromRgb(124, 82, 0);
        public static readonly Color HeldLightSelBack = Color.FromRgb(254, 232, 165);
        public static readonly Color HeldLightSelFore = Color.FromRgb(106, 68, 0);
        public static readonly Color HeldDarkBack = Color.FromRgb(68, 48, 12);
        public static readonly Color HeldDarkFore = Color.FromRgb(255, 206, 86);
        public static readonly Color HeldDarkSelBack = Color.FromRgb(92, 65, 16);
        public static readonly Color HeldDarkSelFore = Color.FromRgb(255, 218, 117);

        public static (Color Back, Color Fore, Color SelBack, Color SelFore) GetHeldColors(bool isDark, bool isHighContrast)
        {
            if (isHighContrast)
            {
                return (
                    SystemColors.WindowColor,
                    SystemColors.WindowTextColor,
                    SystemColors.HighlightColor,
                    SystemColors.HighlightTextColor);
            }
            return isDark
                ? (HeldDarkBack, HeldDarkFore, HeldDarkSelBack, HeldDarkSelFore)
                : (HeldLightBack, HeldLightFore, HeldLightSelBack, HeldLightSelFore);
        }

        public static bool SystemPrefersDark()
        {
            try
            {
                using RegistryKey? key = Registry.CurrentUser.OpenSubKey(
                    @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
                if (key?.GetValue("AppsUseLightTheme") is int value)
                {
                    return value == 0;
                }
            }
            catch
            {
                // Default to light if personalization registry key is unavailable.
            }
            return false;
        }

        public static bool ResolveIsDark(string? themeMode)
        {
            string normalized = ModernUiStateStore.NormalizeTheme(themeMode);
            if (string.Equals(normalized, ModernUiStateStore.ThemeDark, StringComparison.Ordinal))
            {
                return true;
            }
            if (string.Equals(normalized, ModernUiStateStore.ThemeLight, StringComparison.Ordinal))
            {
                return false;
            }
            return SystemPrefersDark();
        }

        public static KitPalette Build(bool isDark, bool isHighContrast)
        {
            if (isHighContrast)
            {
                Color hcWin = SystemColors.WindowColor;
                Color hcText = SystemColors.WindowTextColor;
                Color hcCtrl = SystemColors.ControlColor;
                var hcBase = new Dictionary<string, Color>(18, StringComparer.Ordinal)
                {
                    ["SurfaceWindow"] = hcWin,
                    ["SurfaceRaised"] = hcWin,
                    ["SurfaceSunken"] = hcWin,
                    ["SurfaceSelected"] = SystemColors.HighlightColor,
                    ["Control"] = hcCtrl,
                    ["ControlHover"] = hcCtrl,
                    ["ControlPressed"] = hcCtrl,
                    ["Border"] = hcText,
                    ["TextPrimary"] = hcText,
                    ["TextMuted"] = hcText,
                    ["TextDisabled"] = SystemColors.GrayTextColor,
                    ["Accent"] = SystemColors.HighlightColor,
                    ["AccentInk"] = SystemColors.HighlightTextColor,
                    ["Link"] = SystemColors.HotTrackColor,
                    ["Info"] = hcText,
                    ["Success"] = hcText,
                    ["Warning"] = hcText,
                    ["Danger"] = hcText
                };
                bool hcIsDark = RelativeLuminance(hcWin) < 0.5;
                return new KitPalette(hcIsDark, true, KitPalette.HighContrastBase(hcBase));
            }

            if (isDark)
            {
                Color surfaceWindow = Color.FromRgb(18, 21, 26);
                Color surfaceRaised = Color.FromRgb(26, 31, 38);
                Color surfaceSunken = Color.FromRgb(33, 38, 45);
                Color border = Color.FromRgb(48, 54, 61);
                Color textPrimary = Color.FromRgb(240, 246, 252);
                Color textMuted = Color.FromRgb(155, 164, 174);
                Color textDisabled = Color.FromRgb(134, 144, 156);
                Color accent = Color.FromRgb(31, 111, 235);
                Color accentInk = Color.FromRgb(255, 255, 255);
                Color control = Color.FromRgb(33, 38, 45);
                Color controlHover = Color.FromRgb(48, 54, 61);
                Color controlPressed = Color.FromRgb(64, 72, 82);

                var darkBase = new Dictionary<string, Color>(18, StringComparer.Ordinal)
                {
                    ["SurfaceWindow"] = surfaceWindow,
                    ["SurfaceRaised"] = surfaceRaised,
                    ["SurfaceSunken"] = surfaceSunken,
                    ["SurfaceSelected"] = KitPalette.Blend(accent, surfaceSunken, 0.28),
                    ["Control"] = control,
                    ["ControlHover"] = controlHover,
                    ["ControlPressed"] = controlPressed,
                    ["Border"] = border,
                    ["TextPrimary"] = textPrimary,
                    ["TextMuted"] = textMuted,
                    ["TextDisabled"] = textDisabled,
                    ["Accent"] = accent,
                    ["AccentInk"] = accentInk,
                    ["Link"] = Color.FromRgb(88, 166, 255),
                    ["Info"] = Color.FromRgb(88, 166, 255),
                    ["Success"] = Color.FromRgb(63, 185, 80),
                    ["Warning"] = Color.FromRgb(210, 153, 34),
                    ["Danger"] = Color.FromRgb(248, 81, 73)
                };
                return new KitPalette(true, false, darkBase);
            }

            Color lWindow = Color.FromRgb(248, 249, 250);
            Color lRaised = Color.FromRgb(255, 255, 255);
            Color lSunken = Color.FromRgb(240, 243, 246);
            Color lBorder = Color.FromRgb(218, 222, 229);
            Color lText = Color.FromRgb(27, 31, 36);
            Color lMuted = Color.FromRgb(87, 96, 106);
            Color lDisabled = Color.FromRgb(110, 119, 129);
            Color lAccent = Color.FromRgb(9, 105, 218);
            Color lAccentInk = Color.FromRgb(255, 255, 255);
            Color lControl = Color.FromRgb(243, 244, 246);
            Color lControlHover = Color.FromRgb(229, 231, 235);
            Color lControlPressed = Color.FromRgb(209, 213, 219);

            var lightBase = new Dictionary<string, Color>(18, StringComparer.Ordinal)
            {
                ["SurfaceWindow"] = lWindow,
                ["SurfaceRaised"] = lRaised,
                ["SurfaceSunken"] = lSunken,
                ["SurfaceSelected"] = KitPalette.LightSelectedSurface,
                ["Control"] = lControl,
                ["ControlHover"] = lControlHover,
                ["ControlPressed"] = lControlPressed,
                ["Border"] = lBorder,
                ["TextPrimary"] = lText,
                ["TextMuted"] = lMuted,
                ["TextDisabled"] = lDisabled,
                ["Accent"] = lAccent,
                ["AccentInk"] = lAccentInk,
                ["Link"] = lAccent,
                ["Info"] = lAccent,
                ["Success"] = Color.FromRgb(26, 127, 55),
                ["Warning"] = Color.FromRgb(154, 103, 0),
                ["Danger"] = Color.FromRgb(207, 34, 46)
            };
            return new KitPalette(false, false, lightBase);
        }

        public static void ApplyTitleBar(IntPtr hwnd, bool isDark)
        {
            if (hwnd == IntPtr.Zero)
            {
                return;
            }
            int value = isDark ? 1 : 0;
            try
            {
                if (DwmSetWindowAttribute(hwnd, DwmwaUseImmersiveDarkMode, ref value, Marshal.SizeOf<int>()) != 0)
                {
                    DwmSetWindowAttribute(hwnd, DwmwaUseImmersiveDarkModeLegacy, ref value, Marshal.SizeOf<int>());
                }
            }
            catch
            {
                // Non-fatal on older Windows builds without DWM dark title bar support.
            }
        }

        public static Color? IdentityInk(string? name, bool isDark, bool isHighContrast)
        {
            if (string.IsNullOrEmpty(name))
            {
                return null;
            }
            if (isHighContrast)
            {
                return SystemColors.WindowTextColor;
            }
            if (IdentityTones.TryGetValue(name, out (Color Light, Color Dark) pair))
            {
                return isDark ? pair.Dark : pair.Light;
            }
            return null;
        }

        public static SolidColorBrush CreateFrozenBrush(Color color)
        {
            SolidColorBrush brush = new SolidColorBrush(color);
            brush.Freeze();
            return brush;
        }

        private static double RelativeLuminance(Color c)
        {
            return 0.2126 * Linearize(c.R) + 0.7152 * Linearize(c.G) + 0.0722 * Linearize(c.B);
        }

        private static double Linearize(byte channel)
        {
            double s = channel / 255.0;
            return s <= 0.03928 ? s / 12.92 : Math.Pow((s + 0.055) / 1.055, 2.4);
        }
    }
}
