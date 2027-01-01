using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;
using Sza.AtomicFile;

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

    public sealed class WorkbenchPreferencesRecord
    {
        public string DefaultViewMode { get; set; } = ModernUiStateStore.WorkbenchViewSplit;
        public bool TimelineVisible { get; set; } = true;
        public int TimelineWidth { get; set; } = ModernUiStateStore.DefaultWorkbenchTimelineWidth;
        public bool GalleryVisible { get; set; } = true;
        public int GalleryHeight { get; set; } = ModernUiStateStore.DefaultWorkbenchGalleryHeight;
        public PlacementRecord? TearOffBounds { get; set; }
        public Dictionary<string, PlacementRecord> TicketTearOffBounds { get; set; } = new Dictionary<string, PlacementRecord>(StringComparer.OrdinalIgnoreCase);
    }

    public sealed class InboxQuizPreferencesRecord
    {
        public string DefaultSort { get; set; } = ModernUiStateStore.InboxQuizSortImpact;
        public string LastTab { get; set; } = ModernUiStateStore.InboxQuizTabSpecApprovals;
        public string ViewMode { get; set; } = ModernUiStateStore.InboxQuizViewWorkbench;
        public string PlatformFilter { get; set; } = ModernUiStateStore.InboxQuizPlatformAll;
    }

    /// <summary>Desktop notification switches. Immutable, because the feeds read it from their own threads.</summary>
    public sealed record NotificationPreferencesRecord
    {
        public bool Enabled { get; init; } = true;
        public bool MuteNonCritical { get; init; }
        public bool QuietHoursEnabled { get; init; }
        public int QuietStartHour { get; init; } = ModernUiStateStore.DefaultQuietStartHour;
        public int QuietEndHour { get; init; } = ModernUiStateStore.DefaultQuietEndHour;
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
        // Stored under a new key: the old "HostWorkersInDeck": true was only the saved former default.
        [JsonPropertyName("DeckHostedWorkers")]
        public bool HostWorkersInDeck { get; set; } = ModernUiStateStore.DefaultHostWorkersInDeck;
        public bool TerminalWaitingInputAlerts { get; set; } = ModernUiStateStore.DefaultTerminalWaitingInputAlerts;
        public bool TerminalWaitingInputChime { get; set; } = ModernUiStateStore.DefaultTerminalWaitingInputChime;
        public bool VoiceHotkeyEnabled { get; set; } = ModernUiStateStore.DefaultVoiceHotkeyEnabled;
        public string VoiceHotkeySpec { get; set; } = ModernUiStateStore.DefaultVoiceHotkeySpec;
        public bool ObservatoryRawDetailsDefault { get; set; } = ModernUiStateStore.DefaultObservatoryRawDetailsDefault;
        public bool ObservatoryRecentStripCollapsed { get; set; } = ModernUiStateStore.DefaultObservatoryRecentStripCollapsed;
        public int ObservatoryQuietWarningSeconds { get; set; } = ModernUiStateStore.DefaultObservatoryQuietWarningSeconds;
        public string ObservatoryViewMode { get; set; } = ModernUiStateStore.ObservatoryViewTiles;
        public string TelemetryDefaultWindow { get; set; } = ModernUiStateStore.TelemetryWindow7d;
        public string TelemetryActiveTab { get; set; } = ModernUiStateStore.TelemetryTabTrends;
        public string TelemetryCompareBy { get; set; } = ModernUiStateStore.TelemetryCompareCanon;
        public string TelemetryChatRepo { get; set; } = string.Empty;
        public string HealthHubViewMode { get; set; } = ModernUiStateStore.HealthHubViewHub;
        public string HealthHubFilterMode { get; set; } = ModernUiStateStore.HealthHubFilterAll;
        public string HealthHubProjectFilter { get; set; } = string.Empty;
        public string CodeChangesActiveTab { get; set; } = ModernUiStateStore.CodeChangesTabChanges;
        public string CodeChangesDiffLayoutMode { get; set; } = ModernUiStateStore.CodeChangesLayoutAuto;
        public bool CodeChangesIgnoreWhitespace { get; set; } = ModernUiStateStore.DefaultCodeChangesIgnoreWhitespace;
        public bool CodeChangesWordWrap { get; set; } = ModernUiStateStore.DefaultCodeChangesWordWrap;
        public string CodeChangesSelectedRepo { get; set; } = string.Empty;
        public string LabGroupFilter { get; set; } = ModernUiStateStore.LabGroupAll;
        public bool LabPreviewPaneVisible { get; set; } = ModernUiStateStore.DefaultLabPreviewPaneVisible;
        public int LabPreviewPaneWidth { get; set; } = ModernUiStateStore.DefaultLabPreviewPaneWidth;
        public string LabSelectedTargetKey { get; set; } = string.Empty;
        public string ReleasesViewMode { get; set; } = ModernUiStateStore.ReleasesViewCommandCenter;
        public int ReleasesOverdueBacklogThreshold { get; set; } = ModernUiStateStore.DefaultReleasesOverdueBacklogThreshold;
        public bool ReleasesPrepPaneVisible { get; set; } = ModernUiStateStore.DefaultReleasesPrepPaneVisible;
        public int ReleasesPrepPaneWidth { get; set; } = ModernUiStateStore.DefaultReleasesPrepPaneWidth;
        public string ReleasesSelectedRepo { get; set; } = string.Empty;
        public string ReleasesFilterMode { get; set; } = ModernUiStateStore.ReleasesFilterAll;
        public string FlowBoardViewMode { get; set; } = ModernUiStateStore.FlowBoardViewFlowCanvas;
        public bool FlowBoardShowReady24h { get; set; } = ModernUiStateStore.DefaultFlowBoardShowReady24h;
        public bool FlowBoardRobotsOnly { get; set; } = ModernUiStateStore.DefaultFlowBoardRobotsOnly;
        public string FlowBoardProjectFilter { get; set; } = string.Empty;
        public bool SeededFromLegacy { get; set; }
        public WorkbenchPreferencesRecord Workbench { get; set; } = new WorkbenchPreferencesRecord();
        public InboxQuizPreferencesRecord InboxQuiz { get; set; } = new InboxQuizPreferencesRecord();
        /// <summary>Null only in a file older than the setting; loading fills it from the classic panel.</summary>
        public NotificationPreferencesRecord? Notifications { get; set; }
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
        // Owner order 2026-12-28: every agent opens in its own console window.
        public const bool DefaultHostWorkersInDeck = false;
        public const bool DefaultTerminalWaitingInputAlerts = true;
        public const bool DefaultTerminalWaitingInputChime = true;
        public const bool DefaultVoiceHotkeyEnabled = false;
        public const string DefaultVoiceHotkeySpec = "Ctrl+Shift+V";
        public const bool DefaultObservatoryRawDetailsDefault = false;
        public const bool DefaultObservatoryRecentStripCollapsed = false;
        public const int DefaultObservatoryQuietWarningSeconds = 180;
        public const int MinObservatoryQuietWarningSeconds = 15;
        public const int MaxObservatoryQuietWarningSeconds = 3600;
        public const string ObservatoryViewTiles = "tiles";
        public const string ObservatoryViewWorkers = "workers";
        public const string ObservatoryViewRecentPasses = "recent-passes";

        public const string HealthHubViewHub = "hub";
        public const string HealthHubViewProviders = "providers";
        public const string HealthHubFilterAll = "all";
        public const string HealthHubFilterCritical = "critical";
        public const string HealthHubFilterNewToday = "new-today";
        public const string HealthHubFilterSnoozed = "snoozed";

        public const string CodeChangesTabChanges = "changes";
        public const string CodeChangesTabSafetyNet = "safety-net";
        public const string CodeChangesLayoutAuto = "auto";
        public const string CodeChangesLayoutSideBySide = "side-by-side";
        public const string CodeChangesLayoutUnified = "unified";
        public const bool DefaultCodeChangesIgnoreWhitespace = false;
        public const bool DefaultCodeChangesWordWrap = false;

        public const string LabGroupAll = "all";
        public const string LabGroupAndroid = "android";
        public const string LabGroupEmulators = "emulators";
        public const string LabGroupStages = "stages";
        public const string LabGroupComputers = "computers";
        public const string LabGroupBrowsers = "browsers";
        public const bool DefaultLabPreviewPaneVisible = true;
        public const int DefaultLabPreviewPaneWidth = 420;
        public const int MinLabPreviewPaneWidth = 260;
        public const int MaxLabPreviewPaneWidth = 900;

        public const string ReleasesViewCommandCenter = "command-center";
        public const string ReleasesViewClassicTable = "classic-table";
        public const int DefaultReleasesOverdueBacklogThreshold = 10;
        public const int MinReleasesOverdueBacklogThreshold = 1;
        public const int MaxReleasesOverdueBacklogThreshold = 500;
        public const bool DefaultReleasesPrepPaneVisible = true;
        public const int DefaultReleasesPrepPaneWidth = 420;
        public const int MinReleasesPrepPaneWidth = 280;
        public const int MaxReleasesPrepPaneWidth = 900;
        public const string ReleasesFilterAll = "all";
        public const string ReleasesFilterOverdue = "overdue";
        public const string ReleasesFilterInFlight = "in-flight";
        public const string ReleasesFilterBlocked = "blocked";
        public const string ReleasesFilterInPrep = "in-prep";

        public const string FlowBoardViewFlowCanvas = "flow-canvas";
        public const string FlowBoardViewStageColumns = "stage-columns";
        public const bool DefaultFlowBoardShowReady24h = true;
        public const bool DefaultFlowBoardRobotsOnly = false;

        public const string TelemetryWindow24h = "24h";
        public const string TelemetryWindow7d = "7d";
        public const string TelemetryWindow30d = "30d";
        public const string TelemetryWindowAll = "all";

        public const string TelemetryTabTrends = "trends";
        public const string TelemetryTabCompare = "compare";
        public const string TelemetryTabBreakers = "breakers";
        public const string TelemetryTabAudit = "audit";
        public const string TelemetryTabChat = "chat";
        public const string TelemetryTabRecentPasses = "recent-passes";

        public const string TelemetryCompareCanon = "canon";
        public const string TelemetryComparePlugin = "plugin";
        public const string TelemetryCompareAgent = "agent";
        public const string TelemetryCompareModel = "model";
        public const string TelemetryCompareComplexity = "complexity";
        public const string TelemetryCompareRepo = "repo";

        public const int DefaultQuietStartHour = 22;
        public const int DefaultQuietEndHour = 8;

        public const string InboxQuizSortImpact = "Impact";
        public const string InboxQuizSortOldest = "Oldest";
        public const string InboxQuizSortProject = "Project";
        public const string InboxQuizTabSpecApprovals = "SpecApprovals";
        public const string InboxQuizTabQuestions = "Questions";
        public const string InboxQuizTabOwnerActions = "OwnerActions";
        public const string InboxQuizTabManualTests = "ManualTests";
        public const string InboxQuizTabExternalAndStalled = "ExternalAndStalled";
        public const string InboxQuizViewWorkbench = "workbench";
        public const string InboxQuizViewPortfolioQueue = "queue";
        public const string InboxQuizPlatformAll = "All";
        public const string InboxQuizPlatformAndroid = "Android";
        public const string InboxQuizPlatformWindows = "Windows";
        public const string InboxQuizPlatformWeb = "Web";
        public const string InboxQuizPlatformOther = "Other";

        public const string ThemeSystem = "System";
        public const string ThemeLight = "Light";
        public const string ThemeDark = "Dark";

        public const string DensityCompact = "Compact";
        public const string DensityComfortable = "Comfortable";

        public const string WorkbenchViewPreview = "Preview";
        public const string WorkbenchViewSplit = "Split";
        public const string WorkbenchViewEdit = "Edit";
        public const int DefaultWorkbenchTimelineWidth = 320;
        public const int MinWorkbenchTimelineWidth = 220;
        public const int MaxWorkbenchTimelineWidth = 640;
        public const int DefaultWorkbenchGalleryHeight = 160;
        public const int MinWorkbenchGalleryHeight = 96;
        public const int MaxWorkbenchGalleryHeight = 420;
        public const int DefaultWorkbenchTearOffWidth = 1040;
        public const int DefaultWorkbenchTearOffHeight = 720;
        public const int MinWorkbenchTearOffWidth = 560;
        public const int MinWorkbenchTearOffHeight = 400;

        public const string ExternalControlPlacementKey = "pqshell-external-control";
        public const int DefaultExternalControlWidth = 720;
        public const int DefaultExternalControlHeight = 600;
        public const int MinExternalControlWidth = 560;
        public const int MinExternalControlHeight = 480;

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

        public static string NormalizeVoiceHotkeySpec(string? raw)
        {
            if (string.IsNullOrWhiteSpace(raw))
            {
                return DefaultVoiceHotkeySpec;
            }
            string candidate = raw.Trim();
            string[] parts = candidate.Split('+', StringSplitOptions.RemoveEmptyEntries);
            bool ctrl = false;
            bool alt = false;
            bool shift = false;
            string keyName = string.Empty;
            foreach (string rawPart in parts)
            {
                string part = rawPart.Trim();
                if (part.Length == 0)
                {
                    return DefaultVoiceHotkeySpec;
                }
                if (string.Equals(part, "Ctrl", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(part, "Control", StringComparison.OrdinalIgnoreCase))
                {
                    ctrl = true;
                }
                else if (string.Equals(part, "Alt", StringComparison.OrdinalIgnoreCase))
                {
                    alt = true;
                }
                else if (string.Equals(part, "Shift", StringComparison.OrdinalIgnoreCase))
                {
                    shift = true;
                }
                else if (keyName.Length == 0 && System.Text.RegularExpressions.Regex.IsMatch(part, @"^(?:[A-Za-z0-9]|F(?:[1-9]|1[0-2])|Space)$"))
                {
                    keyName = part.Length == 1
                        ? part.ToUpperInvariant()
                        : char.ToUpperInvariant(part[0]) + part.Substring(1).ToLowerInvariant();
                }
                else
                {
                    return DefaultVoiceHotkeySpec;
                }
            }
            bool isFunctionKey = keyName.Length >= 2 && keyName[0] == 'F';
            if (keyName.Length == 0 || (!ctrl && !alt && !shift && !isFunctionKey))
            {
                return DefaultVoiceHotkeySpec;
            }
            var tokens = new List<string>(4);
            if (ctrl) tokens.Add("Ctrl");
            if (alt) tokens.Add("Alt");
            if (shift) tokens.Add("Shift");
            tokens.Add(keyName);
            return string.Join("+", tokens);
        }

        public static string NormalizeWorkbenchViewMode(string? raw)
        {
            if (string.Equals(raw, WorkbenchViewPreview, StringComparison.OrdinalIgnoreCase))
            {
                return WorkbenchViewPreview;
            }
            if (string.Equals(raw, WorkbenchViewEdit, StringComparison.OrdinalIgnoreCase))
            {
                return WorkbenchViewEdit;
            }
            return WorkbenchViewSplit;
        }

        public static int NormalizeObservatoryQuietWarningSeconds(int value)
        {
            if (value <= 0)
            {
                return DefaultObservatoryQuietWarningSeconds;
            }
            return Math.Clamp(value, MinObservatoryQuietWarningSeconds, MaxObservatoryQuietWarningSeconds);
        }

        public static string NormalizeObservatoryViewMode(string? raw)
        {
            if (string.Equals(raw, ObservatoryViewWorkers, StringComparison.OrdinalIgnoreCase))
            {
                return ObservatoryViewWorkers;
            }
            if (string.Equals(raw, ObservatoryViewRecentPasses, StringComparison.OrdinalIgnoreCase))
            {
                return ObservatoryViewRecentPasses;
            }
            return ObservatoryViewTiles;
        }

        public static string NormalizeHealthHubViewMode(string? raw)
        {
            if (string.Equals(raw, HealthHubViewProviders, StringComparison.OrdinalIgnoreCase)
                || string.Equals(raw, "providers-limits", StringComparison.OrdinalIgnoreCase)
                || string.Equals(raw, "table", StringComparison.OrdinalIgnoreCase))
            {
                return HealthHubViewProviders;
            }
            return HealthHubViewHub;
        }

        public static string NormalizeHealthHubFilterMode(string? raw)
        {
            string token = (raw ?? string.Empty).Trim().ToLowerInvariant();
            if (token == "critical" || token == "criticalonly" || token == "critical-only")
            {
                return HealthHubFilterCritical;
            }
            if (token == "new-today" || token == "newtoday" || token == "new")
            {
                return HealthHubFilterNewToday;
            }
            if (token == "snoozed" || token == "showsnoozed" || token == "show-snoozed")
            {
                return HealthHubFilterSnoozed;
            }
            return HealthHubFilterAll;
        }

        public static string NormalizeHealthHubProjectFilter(string? raw)
        {
            return (raw ?? string.Empty).Trim();
        }

        public static string NormalizeCodeChangesActiveTab(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "safety-net" or "safetynet" or "safety_net" or "backups" => CodeChangesTabSafetyNet,
                _ => CodeChangesTabChanges
            };
        }

        public static string NormalizeCodeChangesDiffLayoutMode(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "side-by-side" or "sidebyside" or "side_by_side" or "split" => CodeChangesLayoutSideBySide,
                "unified" or "inline" => CodeChangesLayoutUnified,
                _ => CodeChangesLayoutAuto
            };
        }

        public static string NormalizeCodeChangesSelectedRepo(string? raw)
        {
            return string.IsNullOrWhiteSpace(raw) ? string.Empty : raw.Trim();
        }

        public static string NormalizeTelemetryDefaultWindow(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "24h" or "1d" or "last24hours" => TelemetryWindow24h,
                "30d" or "last30days" => TelemetryWindow30d,
                "all" or "alltime" => TelemetryWindowAll,
                _ => TelemetryWindow7d
            };
        }

        public static string NormalizeTelemetryActiveTab(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "compare" or "comparison" => TelemetryTabCompare,
                "breakers" or "breaker" or "circuit-breakers" => TelemetryTabBreakers,
                "audit" or "audit-adoption" or "cross-audit" => TelemetryTabAudit,
                "chat" or "agent-chat" => TelemetryTabChat,
                "recent" or "recent-passes" or "passes" => TelemetryTabRecentPasses,
                _ => TelemetryTabTrends
            };
        }

        public static string NormalizeTelemetryCompareBy(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "plugin" or "plugin-version" => TelemetryComparePlugin,
                "agent" or "provider" => TelemetryCompareAgent,
                "model" => TelemetryCompareModel,
                "complexity" or "complexity-band" or "complexityband" => TelemetryCompareComplexity,
                "repo" or "project" => TelemetryCompareRepo,
                _ => TelemetryCompareCanon
            };
        }

        public static string NormalizeTelemetryChatRepo(string? raw)
        {
            return string.IsNullOrWhiteSpace(raw) ? string.Empty : raw.Trim();
        }

        public static string NormalizeLabGroupFilter(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "android" or "androiddevices" or "phones" => LabGroupAndroid,
                "emulators" or "emulator" or "avd" => LabGroupEmulators,
                "stages" or "windowsstages" or "windows" => LabGroupStages,
                "computers" or "computer" or "hosts" or "host" => LabGroupComputers,
                "browsers" or "browserprofiles" or "browser" => LabGroupBrowsers,
                _ => LabGroupAll
            };
        }

        public static int NormalizeLabPreviewPaneWidth(int value)
        {
            if (value <= 0)
            {
                return DefaultLabPreviewPaneWidth;
            }
            return Math.Clamp(value, MinLabPreviewPaneWidth, MaxLabPreviewPaneWidth);
        }

        public static string NormalizeLabSelectedTargetKey(string? raw)
        {
            return string.IsNullOrWhiteSpace(raw) ? string.Empty : raw.Trim();
        }

        public static string NormalizeReleasesViewMode(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "classic-table" or "classic" or "table" or "legacy" => ReleasesViewClassicTable,
                _ => ReleasesViewCommandCenter
            };
        }

        public static int NormalizeReleasesOverdueBacklogThreshold(int value)
        {
            if (value <= 0)
            {
                return DefaultReleasesOverdueBacklogThreshold;
            }
            return Math.Clamp(value, MinReleasesOverdueBacklogThreshold, MaxReleasesOverdueBacklogThreshold);
        }

        public static int NormalizeReleasesPrepPaneWidth(int value)
        {
            if (value <= 0)
            {
                return DefaultReleasesPrepPaneWidth;
            }
            return Math.Clamp(value, MinReleasesPrepPaneWidth, MaxReleasesPrepPaneWidth);
        }

        public static string NormalizeReleasesSelectedRepo(string? raw)
        {
            return string.IsNullOrWhiteSpace(raw) ? string.Empty : raw.Trim();
        }

        public static string NormalizeReleasesFilterMode(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "overdue" => ReleasesFilterOverdue,
                "in-flight" or "inflight" or "in_flight" or "review" => ReleasesFilterInFlight,
                "blocked" or "blocked-or-error" or "blocked_or_error" or "blocked/error" or "error" => ReleasesFilterBlocked,
                "in-prep" or "inprep" or "in_prep" or "prep" => ReleasesFilterInPrep,
                _ => ReleasesFilterAll
            };
        }

        public static string NormalizeFlowBoardViewMode(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "stage-columns" or "stagecolumns" or "columns" or "kanban" => FlowBoardViewStageColumns,
                _ => FlowBoardViewFlowCanvas
            };
        }

        public static string NormalizeFlowBoardProjectFilter(string? raw)
        {
            return string.IsNullOrWhiteSpace(raw) ? string.Empty : raw.Trim();
        }

        public static string NormalizeInboxQuizSort(string? raw)
        {
            if (string.Equals(raw, InboxQuizSortOldest, StringComparison.OrdinalIgnoreCase))
            {
                return InboxQuizSortOldest;
            }
            if (string.Equals(raw, InboxQuizSortProject, StringComparison.OrdinalIgnoreCase))
            {
                return InboxQuizSortProject;
            }
            return InboxQuizSortImpact;
        }

        public static string NormalizeInboxQuizTab(string? raw)
        {
            if (string.Equals(raw, InboxQuizTabQuestions, StringComparison.OrdinalIgnoreCase))
            {
                return InboxQuizTabQuestions;
            }
            if (string.Equals(raw, InboxQuizTabOwnerActions, StringComparison.OrdinalIgnoreCase))
            {
                return InboxQuizTabOwnerActions;
            }
            if (string.Equals(raw, InboxQuizTabManualTests, StringComparison.OrdinalIgnoreCase))
            {
                return InboxQuizTabManualTests;
            }
            if (string.Equals(raw, InboxQuizTabExternalAndStalled, StringComparison.OrdinalIgnoreCase)
                || string.Equals(raw, "ExternalStalled", StringComparison.OrdinalIgnoreCase)
                || string.Equals(raw, "External", StringComparison.OrdinalIgnoreCase))
            {
                return InboxQuizTabExternalAndStalled;
            }
            return InboxQuizTabSpecApprovals;
        }

        public static string NormalizeInboxQuizViewMode(string? raw)
        {
            if (string.Equals(raw, InboxQuizViewPortfolioQueue, StringComparison.OrdinalIgnoreCase)
                || string.Equals(raw, "portfolio-queue", StringComparison.OrdinalIgnoreCase)
                || string.Equals(raw, "portfolioqueue", StringComparison.OrdinalIgnoreCase))
            {
                return InboxQuizViewPortfolioQueue;
            }
            return InboxQuizViewWorkbench;
        }

        public static string NormalizeInboxQuizPlatformFilter(string? raw)
        {
            if (string.Equals(raw, InboxQuizPlatformAndroid, StringComparison.OrdinalIgnoreCase))
            {
                return InboxQuizPlatformAndroid;
            }
            if (string.Equals(raw, InboxQuizPlatformWindows, StringComparison.OrdinalIgnoreCase))
            {
                return InboxQuizPlatformWindows;
            }
            if (string.Equals(raw, InboxQuizPlatformWeb, StringComparison.OrdinalIgnoreCase))
            {
                return InboxQuizPlatformWeb;
            }
            if (string.Equals(raw, InboxQuizPlatformOther, StringComparison.OrdinalIgnoreCase))
            {
                return InboxQuizPlatformOther;
            }
            return InboxQuizPlatformAll;
        }

        public static InboxQuizPreferencesRecord NormalizeInboxQuiz(InboxQuizPreferencesRecord? rec)
        {
            InboxQuizPreferencesRecord iq = rec ?? new InboxQuizPreferencesRecord();
            iq.DefaultSort = NormalizeInboxQuizSort(iq.DefaultSort);
            iq.LastTab = NormalizeInboxQuizTab(iq.LastTab);
            iq.ViewMode = NormalizeInboxQuizViewMode(iq.ViewMode);
            iq.PlatformFilter = NormalizeInboxQuizPlatformFilter(iq.PlatformFilter);
            return iq;
        }

        public static int NormalizeHour(int hour) => ((hour % 24) + 24) % 24;

        public static NotificationPreferencesRecord NormalizeNotifications(NotificationPreferencesRecord? rec)
        {
            NotificationPreferencesRecord value = rec ?? new NotificationPreferencesRecord();
            return value with
            {
                QuietStartHour = NormalizeHour(value.QuietStartHour),
                QuietEndHour = NormalizeHour(value.QuietEndHour)
            };
        }

        public static int NormalizeWorkbenchTimelineWidth(int value)
        {
            if (value <= 0)
            {
                return DefaultWorkbenchTimelineWidth;
            }
            return Math.Clamp(value, MinWorkbenchTimelineWidth, MaxWorkbenchTimelineWidth);
        }

        public static int NormalizeWorkbenchGalleryHeight(int value)
        {
            if (value <= 0)
            {
                return DefaultWorkbenchGalleryHeight;
            }
            return Math.Clamp(value, MinWorkbenchGalleryHeight, MaxWorkbenchGalleryHeight);
        }

        public static PlacementRecord? NormalizeWorkbenchPlacement(PlacementRecord? bounds)
        {
            if (bounds == null || bounds.Width <= 0 || bounds.Height <= 0)
            {
                return null;
            }
            return new PlacementRecord
            {
                Left = bounds.Left,
                Top = bounds.Top,
                Width = Math.Max(MinWorkbenchTearOffWidth, bounds.Width),
                Height = Math.Max(MinWorkbenchTearOffHeight, bounds.Height),
                Maximized = bounds.Maximized
            };
        }

        public static WorkbenchPreferencesRecord NormalizeWorkbench(WorkbenchPreferencesRecord? rec)
        {
            WorkbenchPreferencesRecord wb = rec ?? new WorkbenchPreferencesRecord();
            wb.DefaultViewMode = NormalizeWorkbenchViewMode(wb.DefaultViewMode);
            wb.TimelineWidth = NormalizeWorkbenchTimelineWidth(wb.TimelineWidth);
            wb.GalleryHeight = NormalizeWorkbenchGalleryHeight(wb.GalleryHeight);
            wb.TearOffBounds = NormalizeWorkbenchPlacement(wb.TearOffBounds);

            var cleanTicketBounds = new Dictionary<string, PlacementRecord>(StringComparer.OrdinalIgnoreCase);
            if (wb.TicketTearOffBounds != null)
            {
                foreach (KeyValuePair<string, PlacementRecord> pair in wb.TicketTearOffBounds)
                {
                    if (string.IsNullOrWhiteSpace(pair.Key))
                    {
                        continue;
                    }
                    PlacementRecord? normalizedBounds = NormalizeWorkbenchPlacement(pair.Value);
                    if (normalizedBounds != null)
                    {
                        cleanTicketBounds[pair.Key.Trim()] = normalizedBounds;
                    }
                }
            }
            wb.TicketTearOffBounds = cleanTicketBounds;
            return wb;
        }

        public static PlacementRecord? NormalizeExternalControlPlacement(PlacementRecord? bounds)
        {
            if (bounds == null || bounds.Width <= 0 || bounds.Height <= 0)
            {
                return null;
            }
            return new PlacementRecord
            {
                Left = bounds.Left,
                Top = bounds.Top,
                Width = Math.Max(MinExternalControlWidth, bounds.Width),
                Height = Math.Max(MinExternalControlHeight, bounds.Height),
                Maximized = bounds.Maximized
            };
        }

        public static PlacementRecord? GetExternalControlPlacement(ModernUiStateData? data)
        {
            if (data?.Placements == null)
            {
                return null;
            }
            return data.Placements.TryGetValue(ExternalControlPlacementKey, out PlacementRecord? bounds)
                ? NormalizeExternalControlPlacement(bounds)
                : null;
        }

        public static void SetExternalControlPlacement(ModernUiStateData data, PlacementRecord? bounds)
        {
            if (data == null)
            {
                return;
            }
            data.Placements ??= new Dictionary<string, PlacementRecord>(StringComparer.Ordinal);
            PlacementRecord? normalized = NormalizeExternalControlPlacement(bounds);
            if (normalized == null)
            {
                data.Placements.Remove(ExternalControlPlacementKey);
                return;
            }
            data.Placements[ExternalControlPlacementKey] = normalized;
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
            state.VoiceHotkeySpec = NormalizeVoiceHotkeySpec(state.VoiceHotkeySpec);
            state.ObservatoryQuietWarningSeconds = NormalizeObservatoryQuietWarningSeconds(state.ObservatoryQuietWarningSeconds);
            state.ObservatoryViewMode = NormalizeObservatoryViewMode(state.ObservatoryViewMode);
            state.TelemetryDefaultWindow = NormalizeTelemetryDefaultWindow(state.TelemetryDefaultWindow);
            state.TelemetryActiveTab = NormalizeTelemetryActiveTab(state.TelemetryActiveTab);
            state.TelemetryCompareBy = NormalizeTelemetryCompareBy(state.TelemetryCompareBy);
            state.TelemetryChatRepo = NormalizeTelemetryChatRepo(state.TelemetryChatRepo);
            state.HealthHubViewMode = NormalizeHealthHubViewMode(state.HealthHubViewMode);
            state.HealthHubFilterMode = NormalizeHealthHubFilterMode(state.HealthHubFilterMode);
            state.HealthHubProjectFilter = NormalizeHealthHubProjectFilter(state.HealthHubProjectFilter);
            state.CodeChangesActiveTab = NormalizeCodeChangesActiveTab(state.CodeChangesActiveTab);
            state.CodeChangesDiffLayoutMode = NormalizeCodeChangesDiffLayoutMode(state.CodeChangesDiffLayoutMode);
            state.CodeChangesSelectedRepo = NormalizeCodeChangesSelectedRepo(state.CodeChangesSelectedRepo);
            state.LabGroupFilter = NormalizeLabGroupFilter(state.LabGroupFilter);
            state.LabPreviewPaneWidth = NormalizeLabPreviewPaneWidth(state.LabPreviewPaneWidth);
            state.LabSelectedTargetKey = NormalizeLabSelectedTargetKey(state.LabSelectedTargetKey);
            state.ReleasesViewMode = NormalizeReleasesViewMode(state.ReleasesViewMode);
            state.ReleasesOverdueBacklogThreshold = NormalizeReleasesOverdueBacklogThreshold(state.ReleasesOverdueBacklogThreshold);
            state.ReleasesPrepPaneWidth = NormalizeReleasesPrepPaneWidth(state.ReleasesPrepPaneWidth);
            state.ReleasesSelectedRepo = NormalizeReleasesSelectedRepo(state.ReleasesSelectedRepo);
            state.ReleasesFilterMode = NormalizeReleasesFilterMode(state.ReleasesFilterMode);
            state.FlowBoardViewMode = NormalizeFlowBoardViewMode(state.FlowBoardViewMode);
            state.FlowBoardProjectFilter = NormalizeFlowBoardProjectFilter(state.FlowBoardProjectFilter);
            state.Workbench = NormalizeWorkbench(state.Workbench);
            state.InboxQuiz = NormalizeInboxQuiz(state.InboxQuiz);
            state.Notifications = NormalizeNotifications(state.Notifications);
            state.Placements ??= new Dictionary<string, PlacementRecord>(StringComparer.Ordinal);
            if (state.Placements.TryGetValue(ExternalControlPlacementKey, out PlacementRecord? extBounds))
            {
                PlacementRecord? normalizedExt = NormalizeExternalControlPlacement(extBounds);
                if (normalizedExt == null)
                {
                    state.Placements.Remove(ExternalControlPlacementKey);
                }
                else
                {
                    state.Placements[ExternalControlPlacementKey] = normalizedExt;
                }
            }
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
                        if (parsed.Notifications == null)
                        {
                            SeedNotifications(parsed, rootOverride);
                        }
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
            AtomicFile.WriteAllBytes(modernPath, new System.Text.UTF8Encoding(encoderShouldEmitUTF8Identifier: false).GetBytes(json));
        }

        // The file is older than the notification settings: take the classic panel's once and keep them here.
        private static void SeedNotifications(ModernUiStateData target, string? rootOverride)
        {
            string legacyPath = GetLegacyStatePath(rootOverride);
            if (!File.Exists(legacyPath))
            {
                return;
            }
            try
            {
                using JsonDocument doc = JsonDocument.Parse(ReadSharedText(legacyPath));
                target.Notifications = ReadLegacyNotifications(doc.RootElement);
                Save(target, rootOverride);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is JsonException)
            {
                // The next start reads the classic file again.
            }
        }

        private static NotificationPreferencesRecord ReadLegacyNotifications(JsonElement root)
        {
            var defaults = new NotificationPreferencesRecord();
            if (root.ValueKind != JsonValueKind.Object)
            {
                return defaults;
            }
            return new NotificationPreferencesRecord
            {
                Enabled = ReadBool(root, "NotificationsEnabled", defaults.Enabled),
                MuteNonCritical = ReadBool(root, "MuteNonCritical", defaults.MuteNonCritical),
                QuietHoursEnabled = ReadBool(root, "QuietHoursEnabled", defaults.QuietHoursEnabled),
                QuietStartHour = TryReadInt(root, "QuietStartHour", out int start) ? start : defaults.QuietStartHour,
                QuietEndHour = TryReadInt(root, "QuietEndHour", out int end) ? end : defaults.QuietEndHour
            };
        }

        private static bool ReadBool(JsonElement obj, string propertyName, bool fallback)
        {
            return obj.TryGetProperty(propertyName, out JsonElement el)
                && (el.ValueKind == JsonValueKind.True || el.ValueKind == JsonValueKind.False)
                    ? el.GetBoolean()
                    : fallback;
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

                target.Notifications = ReadLegacyNotifications(root);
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
