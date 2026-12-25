using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Media;
using Microsoft.Win32;
using PQShell.Modern.State;
using Sza.UiKit.Host;

namespace PQShell.Modern.Host
{
    /// <summary>
    /// Host adapter connecting PQShell.Modern to <see cref="Sza.UiKit"/> services: themes,
    /// High Contrast palette, Compact/Comfortable density, Windows text scaling, and
    /// side-by-side <c>modern-ui-state.json</c> persistence.
    /// </summary>
    public sealed class PqKitHost : IKitHost, IKitGlyphProvider, IKitPaletteBridge, IDisposable
    {
        private readonly string? _rootOverride;
        private readonly PqKitStrings _strings = new PqKitStrings();
        private readonly PqKitGlyphs _glyphs = new PqKitGlyphs();
        private readonly IInstalledParts _parts = new AllInstalledParts();
        private readonly string _fontFamilyName;
        private ModernUiStateData _state;
        private bool _lastHighContrast;
        private double _lastTextScale;
        private bool _disposed;

        public PqKitHost(string? rootOverride = null)
        {
            _rootOverride = rootOverride;
            _state = ModernUiStateStore.Load(_rootOverride);
            _fontFamilyName = ResolveUiFontFamily();
            _lastHighContrast = SystemParameters.HighContrast;
            _lastTextScale = ReadTextScaleFactor();
            SystemEvents.UserPreferenceChanged += OnUserPreferenceChanged;
        }

        public IKitStrings Strings => _strings;
        public string LanguageCode => "en";
        public CultureInfo UiCulture => CultureInfo.GetCultureInfo("en-US");
        public bool IsRightToLeft => false;
        public string FontFamilyName => _fontFamilyName;
        public IInstalledParts Parts => _parts;

        public bool? HighContrastOverride { get; set; }

        public bool IsHighContrast => HighContrastOverride ?? SystemParameters.HighContrast;

        public string ThemeMode => _state.Theme;

        public string DensityMode => _state.Density;

        public bool AutoRefresh => _state.AutoRefresh;

        public bool ConsoleCollapsed => _state.ConsoleCollapsed;

        public int ConsoleHeight => _state.ConsoleHeight;

        public string StateFilePath => ModernUiStateStore.GetModernStatePath(_rootOverride);

        public KitProfile Profile =>
            string.Equals(_state.Density, ModernUiStateStore.DensityComfortable, StringComparison.Ordinal)
                ? KitProfile.Ordinary
                : KitProfile.Compact;

        public event EventHandler? LanguageChanged;
        public event EventHandler? ThemeChanged;
        public event EventHandler? ScaleChanged;
        public event EventHandler? PartsChanged;

        public void SetThemeMode(string mode, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeTheme(mode);
            if (string.Equals(_state.Theme, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.Theme = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            ThemeChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetDensityMode(string density, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeDensity(density);
            if (string.Equals(_state.Density, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.Density = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            ScaleChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetAutoRefresh(bool enabled, bool persist = true)
        {
            if (_state.AutoRefresh == enabled)
            {
                return;
            }
            _state.AutoRefresh = enabled;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
        }

        public void SetConsoleCollapsed(bool collapsed, bool persist = true)
        {
            if (_state.ConsoleCollapsed == collapsed)
            {
                return;
            }
            _state.ConsoleCollapsed = collapsed;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
        }

        public void SetConsoleHeight(int height, bool persist = true)
        {
            int clamped = Math.Max(ModernUiStateStore.MinConsoleExpandedHeight, height);
            if (_state.ConsoleHeight == clamped)
            {
                return;
            }
            _state.ConsoleHeight = clamped;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
        }

        public void NotifyThemeChanged() => ThemeChanged?.Invoke(this, EventArgs.Empty);
        public void NotifyScaleChanged() => ScaleChanged?.Invoke(this, EventArgs.Empty);
        public void NotifyLanguageChanged() => LanguageChanged?.Invoke(this, EventArgs.Empty);
        public void NotifyPartsChanged() => PartsChanged?.Invoke(this, EventArgs.Empty);

        public KitPalette Palette()
        {
            bool isDark = PqThemePalette.ResolveIsDark(_state.Theme);
            return PqThemePalette.Build(isDark, IsHighContrast);
        }

        public IReadOnlyDictionary<string, string>? PaletteKeyMap() => null;

        public void PopulateExtraResources(KitPalette palette, ResourceDictionary target)
        {
            if (palette == null || target == null)
            {
                return;
            }

            (Color heldBack, Color heldFore, Color heldSelBack, Color heldSelFore) =
                PqThemePalette.GetHeldColors(palette.IsDark, palette.IsHighContrast);
            target["Theme.HeldSurface"] = PqThemePalette.CreateFrozenBrush(heldBack);
            target["Theme.HeldSurface.Color"] = heldBack;
            target["Theme.HeldInk"] = PqThemePalette.CreateFrozenBrush(heldFore);
            target["Theme.HeldInk.Color"] = heldFore;
            target["Theme.HeldSelectedSurface"] = PqThemePalette.CreateFrozenBrush(heldSelBack);
            target["Theme.HeldSelectedSurface.Color"] = heldSelBack;
            target["Theme.HeldSelectedInk"] = PqThemePalette.CreateFrozenBrush(heldSelFore);
            target["Theme.HeldSelectedInk.Color"] = heldSelFore;

            if (!palette.IsHighContrast)
            {
                return;
            }
            Color gray = palette.ColorOf("TextDisabled");
            target["Theme.BorderDim"] = PqThemePalette.CreateFrozenBrush(gray);
            target["Theme.BorderDim.Color"] = gray;
        }

        public KitMetrics Metrics()
        {
            return KitMetrics.ForProfile(Profile, 1.0, ReadTextScaleFactor());
        }

        public Stream? OpenAsset(string logicalName)
        {
            if (string.IsNullOrEmpty(logicalName))
            {
                return null;
            }
            return typeof(PqKitHost).Assembly.GetManifestResourceStream(logicalName);
        }

        public bool HelpExists(string surfaceId, string anchor) => false;

        public void OpenHelp(string surfaceId, string anchor)
        {
            // Context help wiring lands in follow-on slice CANONR-0963.
        }

        public NavState LoadNavState(string contextKey)
        {
            if (string.IsNullOrWhiteSpace(contextKey) || !_state.NavStates.TryGetValue(contextKey, out NavStateRecord? rec))
            {
                return new NavState();
            }

            var pages = new Dictionary<string, PageState>(StringComparer.Ordinal);
            foreach (KeyValuePair<string, PageStateRecord> pair in rec.Pages)
            {
                pages[pair.Key] = new PageState
                {
                    Groups = new Dictionary<string, bool>(pair.Value.Groups, StringComparer.Ordinal),
                    AnchorId = pair.Value.AnchorId,
                    AnchorOffset = pair.Value.AnchorOffset,
                    FocusId = pair.Value.FocusId,
                    View = pair.Value.View
                };
            }

            return new NavState
            {
                LastPageId = rec.LastPageId,
                RailWidthUnits = rec.RailWidthUnits,
                Sections = new Dictionary<string, bool>(rec.Sections, StringComparer.Ordinal),
                Pages = pages
            };
        }

        public void SaveNavState(string contextKey, NavState state)
        {
            if (string.IsNullOrWhiteSpace(contextKey) || state == null)
            {
                return;
            }

            var pages = new Dictionary<string, PageStateRecord>(StringComparer.Ordinal);
            if (state.Pages != null)
            {
                foreach (KeyValuePair<string, PageState> pair in state.Pages)
                {
                    if (pair.Value == null)
                    {
                        continue;
                    }
                    pages[pair.Key] = new PageStateRecord
                    {
                        Groups = pair.Value.Groups != null
                            ? new Dictionary<string, bool>(pair.Value.Groups, StringComparer.Ordinal)
                            : new Dictionary<string, bool>(StringComparer.Ordinal),
                        AnchorId = pair.Value.AnchorId,
                        AnchorOffset = pair.Value.AnchorOffset,
                        FocusId = pair.Value.FocusId,
                        View = pair.Value.View
                    };
                }
            }

            _state.NavStates[contextKey] = new NavStateRecord
            {
                LastPageId = state.LastPageId,
                RailWidthUnits = state.RailWidthUnits,
                Sections = state.Sections != null
                    ? new Dictionary<string, bool>(state.Sections, StringComparer.Ordinal)
                    : new Dictionary<string, bool>(StringComparer.Ordinal),
                Pages = pages
            };
            ModernUiStateStore.Save(_state, _rootOverride);
        }

        public ListState LoadListState(string contextKey, string listId)
        {
            string key = string.Concat(contextKey ?? "", "|", listId ?? "");
            if (!_state.ListStates.TryGetValue(key, out ListStateRecord? rec))
            {
                return new ListState();
            }

            return new ListState
            {
                Visible = rec.Visible,
                Order = rec.Order,
                Widths = new Dictionary<string, double>(rec.Widths, StringComparer.Ordinal),
                SortColumn = rec.SortColumn,
                SortDescending = rec.SortDescending,
                Presentation = rec.Presentation,
                Facets = new Dictionary<string, string>(rec.Facets, StringComparer.Ordinal),
                DetailsHeightUnits = rec.DetailsHeightUnits,
                DetailsWidthUnits = rec.DetailsWidthUnits
            };
        }

        public void SaveListState(string contextKey, string listId, ListState state)
        {
            if (state == null)
            {
                return;
            }
            string key = string.Concat(contextKey ?? "", "|", listId ?? "");
            _state.ListStates[key] = new ListStateRecord
            {
                Visible = state.Visible,
                Order = state.Order,
                Widths = state.Widths != null
                    ? new Dictionary<string, double>(state.Widths, StringComparer.Ordinal)
                    : new Dictionary<string, double>(StringComparer.Ordinal),
                SortColumn = state.SortColumn,
                SortDescending = state.SortDescending,
                Presentation = state.Presentation,
                Facets = state.Facets != null
                    ? new Dictionary<string, string>(state.Facets, StringComparer.Ordinal)
                    : new Dictionary<string, string>(StringComparer.Ordinal),
                DetailsHeightUnits = state.DetailsHeightUnits,
                DetailsWidthUnits = state.DetailsWidthUnits
            };
            ModernUiStateStore.Save(_state, _rootOverride);
        }

        public KitPlacement LoadPlacement(string placementKey)
        {
            if (string.IsNullOrWhiteSpace(placementKey) || !_state.Placements.TryGetValue(placementKey, out PlacementRecord? rec))
            {
                return new KitPlacement { IsEmpty = true };
            }

            return new KitPlacement
            {
                IsEmpty = false,
                Left = rec.Left,
                Top = rec.Top,
                Width = rec.Width,
                Height = rec.Height,
                Maximized = rec.Maximized
            };
        }

        public void SavePlacement(string placementKey, KitPlacement placement)
        {
            if (string.IsNullOrWhiteSpace(placementKey) || placement == null || placement.IsEmpty)
            {
                return;
            }

            _state.Placements[placementKey] = new PlacementRecord
            {
                Left = placement.Left,
                Top = placement.Top,
                Width = placement.Width,
                Height = placement.Height,
                Maximized = placement.Maximized
            };
            ModernUiStateStore.Save(_state, _rootOverride);
        }

        public bool SearchMatches(string query, string caption, string hint, IEnumerable<string> options)
        {
            if (string.IsNullOrWhiteSpace(query))
            {
                return true;
            }
            string needle = query.Trim();
            CompareInfo compare = UiCulture.CompareInfo;
            if (!string.IsNullOrEmpty(caption) && compare.IndexOf(caption, needle, CompareOptions.IgnoreCase) >= 0)
            {
                return true;
            }
            if (!string.IsNullOrEmpty(hint) && compare.IndexOf(hint, needle, CompareOptions.IgnoreCase) >= 0)
            {
                return true;
            }
            if (options != null)
            {
                foreach (string opt in options)
                {
                    if (!string.IsNullOrEmpty(opt) && compare.IndexOf(opt, needle, CompareOptions.IgnoreCase) >= 0)
                    {
                        return true;
                    }
                }
            }
            return false;
        }

        public long TimingBegin() => Stopwatch.GetTimestamp();

        public void TimingComplete(string name, KitTimingKind kind, long startTicks)
        {
            // Timing sink hook for diagnostics in follow-on slices.
        }

        public void ApplyTitleBar(IntPtr hwnd)
        {
            PqThemePalette.ApplyTitleBar(hwnd, PqThemePalette.ResolveIsDark(_state.Theme));
        }

        public void EnableModelessKeyboard(Window window)
        {
            // Pure WPF process: no WinForms ElementHost interop is required.
        }

        public void PrepareDialog(IntPtr dialogHwnd, IntPtr ownerHwnd)
        {
            ApplyTitleBar(dialogHwnd);
        }

        public Color? IdentityInk(string name)
        {
            return PqThemePalette.IdentityInk(name, PqThemePalette.ResolveIsDark(_state.Theme), IsHighContrast);
        }

        public Geometry? TryGetGlyphGeometry(string glyphId)
        {
            return _glyphs.TryGetGlyphGeometry(glyphId);
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            SystemEvents.UserPreferenceChanged -= OnUserPreferenceChanged;
        }

        private void OnUserPreferenceChanged(object sender, UserPreferenceChangedEventArgs e)
        {
            bool hcNow = SystemParameters.HighContrast;
            if (hcNow != _lastHighContrast)
            {
                _lastHighContrast = hcNow;
                ThemeChanged?.Invoke(this, EventArgs.Empty);
            }
            else if (string.Equals(_state.Theme, ModernUiStateStore.ThemeSystem, StringComparison.Ordinal)
                && (e.Category == UserPreferenceCategory.General || e.Category == UserPreferenceCategory.Color))
            {
                ThemeChanged?.Invoke(this, EventArgs.Empty);
            }

            double textScaleNow = ReadTextScaleFactor();
            if (Math.Abs(textScaleNow - _lastTextScale) > 0.001)
            {
                _lastTextScale = textScaleNow;
                ScaleChanged?.Invoke(this, EventArgs.Empty);
            }
        }

        private static double ReadTextScaleFactor()
        {
            try
            {
                using RegistryKey? key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Accessibility");
                if (key?.GetValue("TextScaleFactor") is int pct && pct >= 100 && pct <= 225)
                {
                    return pct / 100.0;
                }
            }
            catch
            {
                // Ignore inaccessible registry key.
            }
            return 1.0;
        }

        private static string ResolveUiFontFamily()
        {
            foreach (FontFamily family in Fonts.SystemFontFamilies)
            {
                if (string.Equals(family.Source, "Segoe UI Variable Text", StringComparison.OrdinalIgnoreCase))
                {
                    return "Segoe UI Variable Text";
                }
            }
            return "Segoe UI";
        }

        private sealed class AllInstalledParts : IInstalledParts
        {
            public string SetId => "pqshell-modern";
            public bool Has(string partId) => true;
        }
    }
}
