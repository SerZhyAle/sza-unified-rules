using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace PQShell.Modern.State
{
    public sealed class PlacementRecord
    {
        public int Left { get; set; }
        public int Top { get; set; }
        public int Width { get; set; }
        public int Height { get; set; }
        public bool Maximized { get; set; }
    }

    public sealed class PageStateRecord
    {
        public Dictionary<string, bool> Groups { get; set; } = new Dictionary<string, bool>(StringComparer.Ordinal);
        public string? AnchorId { get; set; }
        public double AnchorOffset { get; set; }
        public string? FocusId { get; set; }
        public string? View { get; set; }
    }

    public sealed class NavStateRecord
    {
        public string? LastPageId { get; set; }
        public int RailWidthUnits { get; set; }
        public Dictionary<string, bool> Sections { get; set; } = new Dictionary<string, bool>(StringComparer.Ordinal);
        public Dictionary<string, PageStateRecord> Pages { get; set; } = new Dictionary<string, PageStateRecord>(StringComparer.Ordinal);
    }

    public sealed class ListStateRecord
    {
        public string[]? Visible { get; set; }
        public string[]? Order { get; set; }
        public Dictionary<string, double> Widths { get; set; } = new Dictionary<string, double>(StringComparer.Ordinal);
        public string? SortColumn { get; set; }
        public bool SortDescending { get; set; }
        public string? Presentation { get; set; }
        public Dictionary<string, string> Facets { get; set; } = new Dictionary<string, string>(StringComparer.Ordinal);
        public double DetailsHeightUnits { get; set; }
        public double DetailsWidthUnits { get; set; }
    }

    public sealed class ModernUiStateData
    {
        public int SchemaVersion { get; set; } = 1;
        public string Theme { get; set; } = ModernUiStateStore.ThemeSystem;
        public string Density { get; set; } = ModernUiStateStore.DensityCompact;
        public bool AutoRefresh { get; set; } = true;
        public int ConsoleHeight { get; set; } = ModernUiStateStore.MinConsoleExpandedHeight;
        public bool ConsoleCollapsed { get; set; }
        public int TerminalScrollbackLines { get; set; } = ModernUiStateStore.DefaultTerminalScrollbackLines;
        public bool SeededFromLegacy { get; set; }
        public Dictionary<string, PlacementRecord> Placements { get; set; } = new Dictionary<string, PlacementRecord>(StringComparer.Ordinal);
        public Dictionary<string, NavStateRecord> NavStates { get; set; } = new Dictionary<string, NavStateRecord>(StringComparer.Ordinal);
        public Dictionary<string, ListStateRecord> ListStates { get; set; } = new Dictionary<string, ListStateRecord>(StringComparer.Ordinal);
    }

    /// <summary>
    /// Persists side-by-side modern PQShell UI state in <c>modern-ui-state.json</c> and performs a
    /// read-only, one-way seed of compatible preferences from legacy <c>ui-state.json</c> on first run.
    /// </summary>
    public static class ModernUiStateStore
    {
        public const string ModernFileName = "modern-ui-state.json";
        public const string LegacyFileName = "ui-state.json";
        public const int MinConsoleExpandedHeight = 140;
        public const int DefaultTerminalScrollbackLines = 10000;
        public const int MinTerminalScrollbackLines = 100;
        public const int MaxTerminalScrollbackLines = 200000;

        public const string ThemeSystem = "System";
        public const string ThemeLight = "Light";
        public const string ThemeDark = "Dark";

        public const string DensityCompact = "Compact";
        public const string DensityComfortable = "Comfortable";

        private static readonly JsonSerializerOptions SerializerOptions = new JsonSerializerOptions
        {
            WriteIndented = true,
            DefaultIgnoreCondition = JsonIgnoreCondition.Never
        };

        public static string ResolvePortfolioRoot()
        {
            string? envRoot = Environment.GetEnvironmentVariable("SZA_PORTFOLIO_ROOT");
            if (!string.IsNullOrWhiteSpace(envRoot))
            {
                return Path.GetFullPath(envRoot);
            }

            string userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            return Path.Combine(userProfile, ".sza", "portfolio");
        }

        public static string GetModernStatePath(string? rootOverride = null)
        {
            string root = string.IsNullOrWhiteSpace(rootOverride) ? ResolvePortfolioRoot() : Path.GetFullPath(rootOverride);
            return Path.Combine(root, ModernFileName);
        }

        public static string GetLegacyStatePath(string? rootOverride = null)
        {
            string root = string.IsNullOrWhiteSpace(rootOverride) ? ResolvePortfolioRoot() : Path.GetFullPath(rootOverride);
            return Path.Combine(root, LegacyFileName);
        }

        public static string NormalizeTheme(string? raw)
        {
            if (string.Equals(raw, ThemeLight, StringComparison.OrdinalIgnoreCase))
            {
                return ThemeLight;
            }
            if (string.Equals(raw, ThemeDark, StringComparison.OrdinalIgnoreCase))
            {
                return ThemeDark;
            }
            return ThemeSystem;
        }

        public static string NormalizeDensity(string? raw)
        {
            if (string.Equals(raw, DensityComfortable, StringComparison.OrdinalIgnoreCase)
                || string.Equals(raw, "Ordinary", StringComparison.OrdinalIgnoreCase))
            {
                return DensityComfortable;
            }
            return DensityCompact;
        }

        public static int NormalizeTerminalScrollbackLines(int value)
        {
            if (value <= 0)
            {
                return DefaultTerminalScrollbackLines;
            }
            return Math.Clamp(value, MinTerminalScrollbackLines, MaxTerminalScrollbackLines);
        }

        public static ModernUiStateData Normalize(ModernUiStateData? data)
        {
            ModernUiStateData state = data ?? new ModernUiStateData();
            state.SchemaVersion = state.SchemaVersion <= 0 ? 1 : state.SchemaVersion;
            state.Theme = NormalizeTheme(state.Theme);
            state.Density = NormalizeDensity(state.Density);
            if (state.ConsoleHeight < MinConsoleExpandedHeight)
            {
                state.ConsoleHeight = MinConsoleExpandedHeight;
            }
            state.TerminalScrollbackLines = NormalizeTerminalScrollbackLines(state.TerminalScrollbackLines);
            state.Placements ??= new Dictionary<string, PlacementRecord>(StringComparer.Ordinal);
            state.NavStates ??= new Dictionary<string, NavStateRecord>(StringComparer.Ordinal);
            state.ListStates ??= new Dictionary<string, ListStateRecord>(StringComparer.Ordinal);
            return state;
        }

        public static ModernUiStateData Load(string? rootOverride = null)
        {
            string modernPath = GetModernStatePath(rootOverride);
            if (File.Exists(modernPath))
            {
                try
                {
                    string json = ReadSharedText(modernPath);
                    ModernUiStateData? parsed = JsonSerializer.Deserialize<ModernUiStateData>(json, SerializerOptions);
                    if (parsed != null)
                    {
                        return Normalize(parsed);
                    }
                }
                catch
                {
                    // Fall back to safe defaults on malformed JSON without overwriting legacy state.
                }
                return Normalize(new ModernUiStateData());
            }

            ModernUiStateData initial = new ModernUiStateData();
            string legacyPath = GetLegacyStatePath(rootOverride);
            if (File.Exists(legacyPath))
            {
                TrySeedFromLegacy(legacyPath, initial);
                initial = Normalize(initial);
                Save(initial, rootOverride);
            }
            return Normalize(initial);
        }

        public static void Save(ModernUiStateData data, string? rootOverride = null)
        {
            if (data == null)
            {
                return;
            }

            ModernUiStateData normalized = Normalize(data);
            string modernPath = GetModernStatePath(rootOverride);
            string? directory = Path.GetDirectoryName(modernPath);
            if (!string.IsNullOrEmpty(directory) && !Directory.Exists(directory))
            {
                Directory.CreateDirectory(directory);
            }

            string json = JsonSerializer.Serialize(normalized, SerializerOptions);
            string tempPath = modernPath + ".tmp";
            File.WriteAllText(tempPath, json, new System.Text.UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
            File.Move(tempPath, modernPath, overwrite: true);
        }

        private static void TrySeedFromLegacy(string legacyPath, ModernUiStateData target)
        {
            try
            {
                string json = ReadSharedText(legacyPath);
                using JsonDocument doc = JsonDocument.Parse(json);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    return;
                }

                if (root.TryGetProperty("Theme", out JsonElement themeEl) && themeEl.ValueKind == JsonValueKind.String)
                {
                    target.Theme = NormalizeTheme(themeEl.GetString());
                }

                if (root.TryGetProperty("AutoRefresh", out JsonElement autoRefreshEl)
                    && (autoRefreshEl.ValueKind == JsonValueKind.True || autoRefreshEl.ValueKind == JsonValueKind.False))
                {
                    target.AutoRefresh = autoRefreshEl.GetBoolean();
                }

                if (root.TryGetProperty("ConsoleHeight", out JsonElement consoleHeightEl)
                    && consoleHeightEl.TryGetInt32(out int consoleHeight))
                {
                    target.ConsoleHeight = Math.Max(MinConsoleExpandedHeight, consoleHeight);
                }

                if (root.TryGetProperty("ConsoleCollapsed", out JsonElement collapsedEl)
                    && (collapsedEl.ValueKind == JsonValueKind.True || collapsedEl.ValueKind == JsonValueKind.False))
                {
                    target.ConsoleCollapsed = collapsedEl.GetBoolean();
                }

                if (TryReadInt(root, "WindowX", out int wx)
                    && TryReadInt(root, "WindowY", out int wy)
                    && TryReadInt(root, "WindowWidth", out int ww)
                    && TryReadInt(root, "WindowHeight", out int wh)
                    && ww > 0
                    && wh > 0)
                {
                    bool maximized = false;
                    if (root.TryGetProperty("WindowMaximized", out JsonElement maxEl)
                        && (maxEl.ValueKind == JsonValueKind.True || maxEl.ValueKind == JsonValueKind.False))
                    {
                        maximized = maxEl.GetBoolean();
                    }

                    target.Placements["main"] = new PlacementRecord
                    {
                        Left = wx,
                        Top = wy,
                        Width = ww,
                        Height = wh,
                        Maximized = maximized
                    };
                }

                target.SeededFromLegacy = true;
            }
            catch
            {
                // Ignore unreadable legacy ui-state.json; start with defaults.
            }
        }

        private static bool TryReadInt(JsonElement obj, string propertyName, out int value)
        {
            value = 0;
            if (!obj.TryGetProperty(propertyName, out JsonElement el))
            {
                return false;
            }
            return el.ValueKind == JsonValueKind.Number && el.TryGetInt32(out value);
        }

        private static string ReadSharedText(string path)
        {
            using FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using StreamReader reader = new StreamReader(stream, System.Text.Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            return reader.ReadToEnd();
        }
    }
}
