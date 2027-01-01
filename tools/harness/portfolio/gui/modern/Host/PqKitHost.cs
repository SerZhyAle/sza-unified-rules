using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Media;
using Microsoft.Win32;
using PQShell.Modern.Help;
using PQShell.Modern.State;
using Sza.UiKit.Help;
using Sza.UiKit.Host;
using Sza.UiKit.Theme;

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
        private readonly KitPaletteBridge _paletteBridge;
        private readonly KitHelpMap _helpMap;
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
            _paletteBridge = PqThemePalette.CreateBridge(PopulateHeldAndHighContrastResources);
            _helpMap = KitHelpMap.Parse(PqContextHelpCatalog.Default.ExportHelpMapJson());
            SyncPaletteBridge();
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

        public bool HostWorkersInDeck => _state.HostWorkersInDeck;

        public int TerminalScrollbackLines => _state.TerminalScrollbackLines;

        public bool TerminalWaitingInputAlerts => _state.TerminalWaitingInputAlerts;

        public bool TerminalWaitingInputChime => _state.TerminalWaitingInputChime;

        public bool VoiceHotkeyEnabled => _state.VoiceHotkeyEnabled;

        public string VoiceHotkeySpec => _state.VoiceHotkeySpec;

        public bool ObservatoryRawDetailsDefault => _state.ObservatoryRawDetailsDefault;

        public bool ObservatoryRecentStripCollapsed => _state.ObservatoryRecentStripCollapsed;

        public int ObservatoryQuietWarningSeconds => _state.ObservatoryQuietWarningSeconds;

        public string ObservatoryViewMode => _state.ObservatoryViewMode;

        public string TelemetryDefaultWindow => _state.TelemetryDefaultWindow;

        public string TelemetryActiveTab => _state.TelemetryActiveTab;

        public string TelemetryCompareBy => _state.TelemetryCompareBy;

        public string TelemetryChatRepo => _state.TelemetryChatRepo;

        public string HealthHubViewMode => _state.HealthHubViewMode;

        public string HealthHubFilterMode => _state.HealthHubFilterMode;

        public string HealthHubProjectFilter => _state.HealthHubProjectFilter;

        public string CodeChangesActiveTab => _state.CodeChangesActiveTab;

        public string CodeChangesDiffLayoutMode => _state.CodeChangesDiffLayoutMode;

        public bool CodeChangesIgnoreWhitespace => _state.CodeChangesIgnoreWhitespace;

        public bool CodeChangesWordWrap => _state.CodeChangesWordWrap;

        public string CodeChangesSelectedRepo => _state.CodeChangesSelectedRepo;

        public string LabGroupFilter => _state.LabGroupFilter;

        public bool LabPreviewPaneVisible => _state.LabPreviewPaneVisible;

        public int LabPreviewPaneWidth => _state.LabPreviewPaneWidth;

        public string LabSelectedTargetKey => _state.LabSelectedTargetKey;

        public string ReleasesViewMode => _state.ReleasesViewMode;

        public int ReleasesOverdueBacklogThreshold => _state.ReleasesOverdueBacklogThreshold;

        public bool ReleasesPrepPaneVisible => _state.ReleasesPrepPaneVisible;

        public int ReleasesPrepPaneWidth => _state.ReleasesPrepPaneWidth;

        public string ReleasesSelectedRepo => _state.ReleasesSelectedRepo;

        public string ReleasesFilterMode => _state.ReleasesFilterMode;

        public string FlowBoardViewMode => _state.FlowBoardViewMode;

        public bool FlowBoardShowReady24h => _state.FlowBoardShowReady24h;

        public bool FlowBoardRobotsOnly => _state.FlowBoardRobotsOnly;

        public string FlowBoardProjectFilter => _state.FlowBoardProjectFilter;

        public WorkbenchPreferencesRecord WorkbenchPreferences => _state.Workbench;

        public InboxQuizPreferencesRecord InboxQuizPreferences => _state.InboxQuiz;

        public Func<bool>? ExternalControlEnabledReader { get; set; }
        public Func<bool, bool>? ExternalControlToggleHandler { get; set; }
        public Action<bool>? ExternalControlOpenHandler { get; set; }
        public Func<string>? ExternalControlStatusReader { get; set; }

        public bool IsExternalControlEnabled => ExternalControlEnabledReader?.Invoke() ?? false;

        public string ExternalControlStatusText => ExternalControlStatusReader?.Invoke() ?? "Off";

        public string StateFilePath => ModernUiStateStore.GetModernStatePath(_rootOverride);

        public KitProfile Profile =>
            string.Equals(_state.Density, ModernUiStateStore.DensityComfortable, StringComparison.Ordinal)
                ? KitProfile.Ordinary
                : KitProfile.Compact;

        public event EventHandler? LanguageChanged;
        public event EventHandler? ThemeChanged;
        public event EventHandler? ScaleChanged;
        public event EventHandler? PartsChanged;
        public event EventHandler? TerminalSettingsChanged;
        public event EventHandler? VoiceSettingsChanged;
        public event EventHandler? ObservatorySettingsChanged;
        public event EventHandler? TelemetrySettingsChanged;
        public event EventHandler? HealthHubSettingsChanged;
        public event EventHandler? LabSettingsChanged;
        public event EventHandler? ReleasesSettingsChanged;
        public event EventHandler? FlowBoardSettingsChanged;
        public event EventHandler? AutoRefreshChanged;
        public event EventHandler? CodeChangesSettingsChanged;
        public event EventHandler? WorkbenchPreferencesChanged;
        public event EventHandler? InboxQuizPreferencesChanged;
        public event EventHandler? ExternalControlChanged;

        public void SetThemeMode(string mode, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeTheme(mode);
            if (string.Equals(_state.Theme, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.Theme = normalized;
            SyncPaletteBridge();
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
            AutoRefreshChanged?.Invoke(this, EventArgs.Empty);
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

        public void SetHostWorkersInDeck(bool enabled, bool persist = true)
        {
            if (_state.HostWorkersInDeck == enabled)
            {
                return;
            }
            _state.HostWorkersInDeck = enabled;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            TerminalSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetTerminalScrollbackLines(int lines, bool persist = true)
        {
            int normalized = ModernUiStateStore.NormalizeTerminalScrollbackLines(lines);
            if (_state.TerminalScrollbackLines == normalized)
            {
                return;
            }
            _state.TerminalScrollbackLines = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            TerminalSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetTerminalWaitingInputAlerts(bool enabled, bool persist = true)
        {
            if (_state.TerminalWaitingInputAlerts == enabled)
            {
                return;
            }
            _state.TerminalWaitingInputAlerts = enabled;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            TerminalSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetTerminalWaitingInputChime(bool enabled, bool persist = true)
        {
            if (_state.TerminalWaitingInputChime == enabled)
            {
                return;
            }
            _state.TerminalWaitingInputChime = enabled;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            TerminalSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public NotificationPreferencesRecord Notifications => ModernUiStateStore.NormalizeNotifications(_state.Notifications);

        public void SetNotifications(NotificationPreferencesRecord value, bool persist = true)
        {
            NotificationPreferencesRecord normalized = ModernUiStateStore.NormalizeNotifications(value);
            if (normalized == _state.Notifications)
            {
                return;
            }
            _state.Notifications = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
        }

        public void SetVoiceHotkeyEnabled(bool enabled, bool persist = true)
        {
            if (_state.VoiceHotkeyEnabled == enabled)
            {
                return;
            }
            _state.VoiceHotkeyEnabled = enabled;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            VoiceSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetVoiceHotkeySpec(string spec, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeVoiceHotkeySpec(spec);
            if (string.Equals(_state.VoiceHotkeySpec, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.VoiceHotkeySpec = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            VoiceSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetObservatoryRawDetailsDefault(bool enabled, bool persist = true)
        {
            if (_state.ObservatoryRawDetailsDefault == enabled)
            {
                return;
            }
            _state.ObservatoryRawDetailsDefault = enabled;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            ObservatorySettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetObservatoryRecentStripCollapsed(bool collapsed, bool persist = true)
        {
            if (_state.ObservatoryRecentStripCollapsed == collapsed)
            {
                return;
            }
            _state.ObservatoryRecentStripCollapsed = collapsed;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            ObservatorySettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetObservatoryQuietWarningSeconds(int seconds, bool persist = true)
        {
            int normalized = ModernUiStateStore.NormalizeObservatoryQuietWarningSeconds(seconds);
            if (_state.ObservatoryQuietWarningSeconds == normalized)
            {
                return;
            }
            _state.ObservatoryQuietWarningSeconds = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            ObservatorySettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetObservatoryViewMode(string mode, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeObservatoryViewMode(mode);
            if (string.Equals(_state.ObservatoryViewMode, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.ObservatoryViewMode = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            ObservatorySettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetTelemetryDefaultWindow(string window, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeTelemetryDefaultWindow(window);
            if (string.Equals(_state.TelemetryDefaultWindow, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.TelemetryDefaultWindow = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            TelemetrySettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetTelemetryActiveTab(string tab, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeTelemetryActiveTab(tab);
            if (string.Equals(_state.TelemetryActiveTab, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.TelemetryActiveTab = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            TelemetrySettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetTelemetryCompareBy(string compareBy, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeTelemetryCompareBy(compareBy);
            if (string.Equals(_state.TelemetryCompareBy, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.TelemetryCompareBy = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            TelemetrySettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetTelemetryChatRepo(string? repoKey, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeTelemetryChatRepo(repoKey);
            if (string.Equals(_state.TelemetryChatRepo, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.TelemetryChatRepo = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            TelemetrySettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetCodeChangesActiveTab(string tab, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeCodeChangesActiveTab(tab);
            if (string.Equals(_state.CodeChangesActiveTab, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.CodeChangesActiveTab = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            CodeChangesSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetCodeChangesDiffLayoutMode(string layoutMode, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeCodeChangesDiffLayoutMode(layoutMode);
            if (string.Equals(_state.CodeChangesDiffLayoutMode, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.CodeChangesDiffLayoutMode = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            CodeChangesSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetCodeChangesIgnoreWhitespace(bool ignore, bool persist = true)
        {
            if (_state.CodeChangesIgnoreWhitespace == ignore)
            {
                return;
            }
            _state.CodeChangesIgnoreWhitespace = ignore;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            CodeChangesSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetCodeChangesWordWrap(bool wrap, bool persist = true)
        {
            if (_state.CodeChangesWordWrap == wrap)
            {
                return;
            }
            _state.CodeChangesWordWrap = wrap;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            CodeChangesSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetCodeChangesSelectedRepo(string? repoKey, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeCodeChangesSelectedRepo(repoKey);
            if (string.Equals(_state.CodeChangesSelectedRepo, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.CodeChangesSelectedRepo = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            CodeChangesSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetLabGroupFilter(string? filter, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeLabGroupFilter(filter);
            if (string.Equals(_state.LabGroupFilter, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.LabGroupFilter = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            LabSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetLabPreviewPaneVisible(bool visible, bool persist = true)
        {
            if (_state.LabPreviewPaneVisible == visible)
            {
                return;
            }
            _state.LabPreviewPaneVisible = visible;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            LabSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetLabPreviewPaneWidth(int width, bool persist = true)
        {
            int normalized = ModernUiStateStore.NormalizeLabPreviewPaneWidth(width);
            if (_state.LabPreviewPaneWidth == normalized)
            {
                return;
            }
            _state.LabPreviewPaneWidth = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            LabSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetLabSelectedTargetKey(string? targetKey, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeLabSelectedTargetKey(targetKey);
            if (string.Equals(_state.LabSelectedTargetKey, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.LabSelectedTargetKey = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            LabSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetReleasesViewMode(string? mode, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeReleasesViewMode(mode);
            if (string.Equals(_state.ReleasesViewMode, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.ReleasesViewMode = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            ReleasesSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetReleasesOverdueBacklogThreshold(int threshold, bool persist = true)
        {
            int normalized = ModernUiStateStore.NormalizeReleasesOverdueBacklogThreshold(threshold);
            if (_state.ReleasesOverdueBacklogThreshold == normalized)
            {
                return;
            }
            _state.ReleasesOverdueBacklogThreshold = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            ReleasesSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetReleasesPrepPaneVisible(bool visible, bool persist = true)
        {
            if (_state.ReleasesPrepPaneVisible == visible)
            {
                return;
            }
            _state.ReleasesPrepPaneVisible = visible;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            ReleasesSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetReleasesPrepPaneWidth(int width, bool persist = true)
        {
            int normalized = ModernUiStateStore.NormalizeReleasesPrepPaneWidth(width);
            if (_state.ReleasesPrepPaneWidth == normalized)
            {
                return;
            }
            _state.ReleasesPrepPaneWidth = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            ReleasesSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetReleasesSelectedRepo(string? repoKey, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeReleasesSelectedRepo(repoKey);
            if (string.Equals(_state.ReleasesSelectedRepo, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.ReleasesSelectedRepo = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            ReleasesSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetReleasesFilterMode(string? filterMode, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeReleasesFilterMode(filterMode);
            if (string.Equals(_state.ReleasesFilterMode, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.ReleasesFilterMode = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            ReleasesSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetFlowBoardViewMode(string? mode, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeFlowBoardViewMode(mode);
            if (string.Equals(_state.FlowBoardViewMode, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.FlowBoardViewMode = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            FlowBoardSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetFlowBoardShowReady24h(bool showReady24h, bool persist = true)
        {
            if (_state.FlowBoardShowReady24h == showReady24h)
            {
                return;
            }
            _state.FlowBoardShowReady24h = showReady24h;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            FlowBoardSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetFlowBoardRobotsOnly(bool robotsOnly, bool persist = true)
        {
            if (_state.FlowBoardRobotsOnly == robotsOnly)
            {
                return;
            }
            _state.FlowBoardRobotsOnly = robotsOnly;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            FlowBoardSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetFlowBoardProjectFilter(string? projectFilter, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeFlowBoardProjectFilter(projectFilter);
            if (string.Equals(_state.FlowBoardProjectFilter, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.FlowBoardProjectFilter = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            FlowBoardSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetHealthHubViewMode(string mode, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeHealthHubViewMode(mode);
            if (string.Equals(_state.HealthHubViewMode, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _state.HealthHubViewMode = normalized;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            HealthHubSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetHealthHubFilterMode(string mode, bool persist = true)
        {
            SetHealthHubFilter(mode, _state.HealthHubProjectFilter, persist);
        }

        public void SetHealthHubProjectFilter(string projectFilter, bool persist = true)
        {
            SetHealthHubFilter(_state.HealthHubFilterMode, projectFilter, persist);
        }

        public void SetHealthHubFilter(string mode, string projectFilter, bool persist = true)
        {
            string normalizedMode = ModernUiStateStore.NormalizeHealthHubFilterMode(mode);
            string normalizedProject = ModernUiStateStore.NormalizeHealthHubProjectFilter(projectFilter);
            if (string.Equals(_state.HealthHubFilterMode, normalizedMode, StringComparison.Ordinal)
                && string.Equals(_state.HealthHubProjectFilter, normalizedProject, StringComparison.Ordinal))
            {
                return;
            }
            _state.HealthHubFilterMode = normalizedMode;
            _state.HealthHubProjectFilter = normalizedProject;
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            HealthHubSettingsChanged?.Invoke(this, EventArgs.Empty);
        }

        public void UpdateWorkbenchPreferences(Action<WorkbenchPreferencesRecord> mutator, bool persist = true)
        {
            if (mutator == null)
            {
                return;
            }
            _state.Workbench ??= new WorkbenchPreferencesRecord();
            mutator(_state.Workbench);
            _state.Workbench = ModernUiStateStore.NormalizeWorkbench(_state.Workbench);
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            WorkbenchPreferencesChanged?.Invoke(this, EventArgs.Empty);
        }

        public void UpdateInboxQuizPreferences(Action<InboxQuizPreferencesRecord> mutator, bool persist = true)
        {
            if (mutator == null)
            {
                return;
            }
            _state.InboxQuiz ??= new InboxQuizPreferencesRecord();
            mutator(_state.InboxQuiz);
            _state.InboxQuiz = ModernUiStateStore.NormalizeInboxQuiz(_state.InboxQuiz);
            if (persist)
            {
                ModernUiStateStore.Save(_state, _rootOverride);
            }
            InboxQuizPreferencesChanged?.Invoke(this, EventArgs.Empty);
        }

        public PlacementRecord? GetTicketTearOffBounds(string tabKey)
        {
            WorkbenchPreferencesRecord wb = _state.Workbench ?? new WorkbenchPreferencesRecord();
            if (!string.IsNullOrWhiteSpace(tabKey)
                && wb.TicketTearOffBounds != null
                && wb.TicketTearOffBounds.TryGetValue(tabKey.Trim(), out PlacementRecord? perTab))
            {
                return ModernUiStateStore.NormalizeWorkbenchPlacement(perTab);
            }
            return ModernUiStateStore.NormalizeWorkbenchPlacement(wb.TearOffBounds);
        }

        public void SaveTicketTearOffBounds(string tabKey, PlacementRecord bounds, bool persist = true)
        {
            PlacementRecord? normalized = ModernUiStateStore.NormalizeWorkbenchPlacement(bounds);
            if (normalized == null)
            {
                return;
            }
            UpdateWorkbenchPreferences(wb =>
            {
                wb.TearOffBounds = normalized;
                if (!string.IsNullOrWhiteSpace(tabKey))
                {
                    wb.TicketTearOffBounds ??= new Dictionary<string, PlacementRecord>(StringComparer.OrdinalIgnoreCase);
                    wb.TicketTearOffBounds[tabKey.Trim()] = normalized;
                }
            }, persist);
        }

        public void NotifyExternalControlChanged() => ExternalControlChanged?.Invoke(this, EventArgs.Empty);

        public bool SetExternalControlEnabledFromSettings(bool enabled)
        {
            bool applied = ExternalControlToggleHandler?.Invoke(enabled) ?? false;
            if (enabled)
            {
                ExternalControlOpenHandler?.Invoke(true);
            }
            NotifyExternalControlChanged();
            return applied;
        }

        public void OpenExternalControl(bool focusT3 = false)
        {
            ExternalControlOpenHandler?.Invoke(focusT3);
        }

        public PlacementRecord? GetExternalControlPlacement()
        {
            return ModernUiStateStore.GetExternalControlPlacement(_state);
        }

        public void SaveExternalControlPlacement(PlacementRecord bounds, bool persist = true)
        {
            PlacementRecord? normalized = ModernUiStateStore.NormalizeExternalControlPlacement(bounds);
            if (normalized == null)
            {
                return;
            }
            ModernUiStateStore.SetExternalControlPlacement(_state, normalized);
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
            SyncPaletteBridge();
            if (IsHighContrast)
            {
                return PqThemePalette.BuildSystemHighContrastPalette();
            }
            return _paletteBridge.Palette();
        }

        public IReadOnlyDictionary<string, string>? PaletteKeyMap() => _paletteBridge.PaletteKeyMap();

        public void PopulateExtraResources(KitPalette palette, ResourceDictionary target)
        {
            _paletteBridge.PopulateExtraResources(palette, target);
        }

        private void SyncPaletteBridge()
        {
            _paletteBridge.SetState(
                PqThemePalette.ParseKitThemeMode(_state.Theme),
                !PqThemePalette.SystemPrefersDark(),
                IsHighContrast);
        }

        private static void PopulateHeldAndHighContrastResources(KitPalette palette, ResourceDictionary target)
        {
            PqThemePalette.PopulateExtraResources(palette, target);
            if (palette != null && target != null && palette.IsHighContrast)
            {
                Color gray = palette.ColorOf("TextDisabled");
                target["Theme.BorderDim"] = PqThemePalette.CreateFrozenBrush(gray);
                target["Theme.BorderDim.Color"] = gray;
            }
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

        public PqContextHelpCatalog HelpCatalog => PqContextHelpCatalog.Default;

        public KitHelpMap HelpMap => _helpMap;

        public Func<string, string?, bool>? HelpOpener { get; set; }

        public bool HelpExists(string surfaceId, string anchor)
        {
            if (_helpMap.IsLoaded && _helpMap.HasTarget(surfaceId, anchor))
            {
                return true;
            }
            return HelpCatalog.HelpExists(surfaceId, anchor);
        }

        public void OpenHelp(string surfaceId, string anchor)
        {
            string lookupSurface = surfaceId;
            string lookupAnchor = anchor;
            if (_helpMap.IsLoaded)
            {
                KitHelpTarget? mapped = _helpMap.Resolve(surfaceId, anchor);
                if (mapped != null)
                {
                    lookupSurface = mapped.HelpId;
                    if (string.IsNullOrWhiteSpace(lookupAnchor) && !string.IsNullOrEmpty(mapped.Anchor))
                    {
                        lookupAnchor = mapped.Anchor;
                    }
                }
            }

            PqHelpResolution resolution = HelpCatalog.Resolve(lookupSurface, lookupAnchor);
            if (!resolution.Found)
            {
                resolution = HelpCatalog.Resolve(PqContextHelpCatalog.IndexTopicId, string.Empty);
            }
            if (!resolution.Found)
            {
                return;
            }

            if (HelpOpener != null)
            {
                try
                {
                    if (HelpOpener(resolution.TopicId, resolution.Anchor))
                    {
                        return;
                    }
                }
                catch
                {
                    // Fall through to offline HTML fallback.
                }
            }

            try
            {
                string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                string fallbackDir = Path.Combine(
                    string.IsNullOrWhiteSpace(localAppData) ? Path.GetTempPath() : localAppData,
                    "PQShell",
                    "help");
                string version = typeof(PqKitHost).Assembly.GetName().Version?.ToString() ?? string.Empty;
                PqContextHelpHtmlRenderer.OpenOfflineFallback(resolution, HelpCatalog, fallbackDir, _state.Theme, version);
            }
            catch
            {
                // Help fallback must never crash the host.
            }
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

            if (string.Equals(placementKey, ModernUiStateStore.ExternalControlPlacementKey, StringComparison.Ordinal))
            {
                rec = ModernUiStateStore.NormalizeExternalControlPlacement(rec);
                if (rec == null)
                {
                    return new KitPlacement { IsEmpty = true };
                }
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

            var record = new PlacementRecord
            {
                Left = placement.Left,
                Top = placement.Top,
                Width = placement.Width,
                Height = placement.Height,
                Maximized = placement.Maximized
            };

            if (string.Equals(placementKey, ModernUiStateStore.ExternalControlPlacementKey, StringComparison.Ordinal))
            {
                PlacementRecord? normalized = ModernUiStateStore.NormalizeExternalControlPlacement(record);
                if (normalized == null)
                {
                    return;
                }
                record = normalized;
            }

            _state.Placements[placementKey] = record;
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
