#nullable enable
// CANONR-1058 (child 5/5 of CANONR-0942): modular Telemetry Observability & Agent-Chat panel
// implementing IPqPanelModule for both docked Tab and independent TearOffWindow hosting.
// Wraps RecentPassesPanelModule as a switchable sub-view alongside Trends, Compare, Circuit
// Breakers, Cross-Audit & Adoption, and Agent Chat. Persists preferences through PqKitHost.
// Strictly zero XAML, zero raw WPF control instantiations, zero hex/color literals, zero WinForms,
// and zero listening network ports (invariant 11).
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Windows;
using PQShell.Modern.CodeChanges;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.State;
using PQShell.Modern.Ui;
using PQShell.Modern.Ui.Panels;
using PQShell.Modern.Workbench;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;

namespace PQShell.Modern.Telemetry
{
    public sealed class TelemetryObservabilityPanelModule : IPqPanelModule, IDisposable
    {
        private sealed class HostSlotViews
        {
            public TelemetryObservabilityView ObservabilityView { get; }
            public KitList PassesList { get; }

            public HostSlotViews(TelemetryObservabilityView observabilityView, KitList passesList)
            {
                ObservabilityView = observabilityView;
                PassesList = passesList;
            }
        }

        private readonly PqModuleDescriptor _descriptor;
        private readonly PqKitHost _host;
        private readonly DashboardActionCoordinator _actionCoordinator;
        private readonly CommandLogConsoleHost _consoleHost;
        private readonly ITicketWorkbenchOpener? _workbenchOpener;
        private readonly ICodeChangesNavigator? _codeChangesNavigator;
        private readonly RecentPassesPanelModule _recentPassesModule;
        private readonly TelemetryObservabilityCoordinator _telemetryCoordinator;
        private readonly bool _ownsCoordinator;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly List<HostSlotViews> _slotViews = new List<HostSlotViews>(2);

        private TelemetrySubSection _lastActiveSubSection;
        private bool _syncingPreferences;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;
        private bool _disposed;

        public TelemetryObservabilityPanelModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            DashboardActionCoordinator actionCoordinator,
            CommandLogConsoleHost consoleHost,
            RecentPassesPanelModule? recentPassesModule = null,
            ITicketWorkbenchOpener? workbenchOpener = null,
            TelemetryObservabilityCoordinator? telemetryCoordinator = null,
            ICodeChangesNavigator? codeChangesNavigator = null)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _actionCoordinator = actionCoordinator ?? throw new ArgumentNullException(nameof(actionCoordinator));
            _consoleHost = consoleHost ?? throw new ArgumentNullException(nameof(consoleHost));
            _workbenchOpener = workbenchOpener;
            _codeChangesNavigator = codeChangesNavigator;

            _recentPassesModule = recentPassesModule
                ?? new RecentPassesPanelModule(_descriptor, _host, _actionCoordinator, _consoleHost, _workbenchOpener, _codeChangesNavigator);

            if (telemetryCoordinator != null)
            {
                _telemetryCoordinator = telemetryCoordinator;
                _ownsCoordinator = false;
            }
            else
            {
                _telemetryCoordinator = new TelemetryObservabilityCoordinator(_actionCoordinator.DataService);
                _ownsCoordinator = true;
            }

            _resolver = new RichSurfacePaletteResolver(_host);

            ApplyHostPreferencesToCoordinator();
            _lastActiveSubSection = _telemetryCoordinator.ActiveSubSection;

            _telemetryCoordinator.StateChanged += OnCoordinatorStateChanged;
            _host.TelemetrySettingsChanged += OnHostTelemetrySettingsChanged;
        }

        public string Id => _descriptor.Id;
        public string Title => _descriptor.Title;
        public string IconId => _descriptor.IconId;
        public string HelpTopicKey => _descriptor.HelpTopicKey;
        public string SectionId => _descriptor.SectionId;
        public string SectionTitle => _descriptor.SectionTitle;
        public string IdentityInk => _descriptor.IdentityInk;
        public string Purpose => _descriptor.Purpose;
        public int Order => _descriptor.Order;
        public PqModuleHostMode SupportedHostModes => _descriptor.SupportedHostModes;
        public bool SupportsTabHost => _descriptor.SupportsTabHost;
        public bool SupportsTearOffWindow => _descriptor.SupportsTearOffWindow;
        public bool IsViewCreated => _tabContent != null || _tearOffContent != null;

        public TelemetryObservabilityCoordinator Coordinator => _telemetryCoordinator;
        public RecentPassesPanelModule RecentPassesModule => _recentPassesModule;
        public TelemetrySubSection ActiveSubSection => _telemetryCoordinator.ActiveSubSection;

        public PageContent GetOrCreateContent(PqModuleHostMode hostMode)
        {
            if (hostMode == PqModuleHostMode.TearOffWindow)
            {
                if (!SupportsTearOffWindow)
                {
                    throw new NotSupportedException($"Module '{Id}' does not support tear-off window hosting.");
                }
                _tearOffContent ??= BuildPage("module." + Id);
                return _tearOffContent;
            }

            if (!SupportsTabHost)
            {
                throw new NotSupportedException($"Module '{Id}' does not support tab hosting.");
            }
            _tabContent ??= BuildPage(ModernShellWindow.MainWindowId);
            return _tabContent;
        }

        public WindowSpec CreateTearOffWindowSpec(PqKitHost host)
        {
            if (host == null)
            {
                throw new ArgumentNullException(nameof(host));
            }
            if (!SupportsTearOffWindow)
            {
                throw new NotSupportedException($"Module '{Id}' does not support tear-off window hosting.");
            }

            string windowId = "pqshell-module-" + Id;
            return new WindowSpec(
                windowId,
                () => $"PQShell - {Title}",
                () => new NavTree
                {
                    Sections = new[]
                    {
                        new NavSection(SectionId, SectionTitle)
                        {
                            Collapsible = false,
                            InitiallyOpen = true,
                            Entries = new NavEntry[]
                            {
                                new PageNode(Id, Title, IconId)
                                {
                                    IdentityInk = IdentityInk,
                                    Purpose = Purpose,
                                    HelpId = HelpTopicKey,
                                    Content = () => GetOrCreateContent(PqModuleHostMode.TearOffWindow)
                                }
                            }
                        }
                    }
                })
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                DefaultWidth = Math.Max(1180, _descriptor.DefaultTearOffWidth),
                DefaultHeight = Math.Max(760, _descriptor.DefaultTearOffHeight),
                MinWidth = _descriptor.MinTearOffWidth,
                MinHeight = _descriptor.MinTearOffHeight,
                PlacementKey = "module." + Id,
                ContextKey = "module." + Id,
                HelpSurface = HelpTopicKey,
                Searchable = true,
                FirstPage = Id,
                StatusLine = () => BuildTearOffStatusLine(host)
            };
        }

        public void ResetView()
        {
            for (int i = 0; i < _slotViews.Count; i++)
            {
                _slotViews[i].ObservabilityView.Dispose();
            }
            _slotViews.Clear();
            _tabContent = null;
            _tearOffContent = null;
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _host.TelemetrySettingsChanged -= OnHostTelemetrySettingsChanged;
            _telemetryCoordinator.StateChanged -= OnCoordinatorStateChanged;
            ResetView();
            _resolver.Dispose();
            if (_ownsCoordinator)
            {
                _telemetryCoordinator.Dispose();
            }
        }

        private PageContent BuildPage(string contextKey)
        {
            return new CustomPage
            {
                Create = session => BuildHostElement(contextKey, session),
                Commands = Array.Empty<KitCommand>()
            };
        }

        private FrameworkElement BuildHostElement(string contextKey, IPageSession session)
        {
            PqDataTableHost<PortfolioPassItem> passesHost =
                RecentPassesPanelModule.BuildPassesTableHost(_host, _actionCoordinator, contextKey);
            ListSpec<PortfolioPassItem> passesSpec = passesHost.BuildListSpec(
                ct => _actionCoordinator.DataService.GetRecentPassesAsync(30, ct),
                commands: RecentPassesPanelModule.BuildPassCommands(_actionCoordinator, _workbenchOpener, _codeChangesNavigator),
                emptyText: "No pass history yet",
                emptyDetail: "Completed worker passes from runs.jsonl and runs-*.jsonl appear here.",
                filterText: p => $"{p.Repo}:{p.Id} {p.Outcome} {p.Agent} {p.Model} {p.StatusBefore} {p.StatusAfter}",
                rowTone: p => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatPassOutcome(p.Outcome, p.Moved).Tone),
                defaultCommand: "passes.open-spec");
            KitList passesList = passesHost.CreateKitList(passesSpec, session);

            var view = new TelemetryObservabilityView(_host, _telemetryCoordinator, passesList, _resolver);
            view.Loaded += (_, _) =>
            {
                if (_disposed)
                {
                    return;
                }
                if (!_telemetryCoordinator.LastRefreshedAtUtc.HasValue)
                {
                    _ = _telemetryCoordinator.RefreshAllAsync();
                }
                if (_telemetryCoordinator.ActiveSubSection == TelemetrySubSection.RecentPasses)
                {
                    _ = passesList.RefreshAsync();
                }
            };

            _slotViews.Add(new HostSlotViews(view, passesList));
            return view;
        }

        private StatusLine BuildTearOffStatusLine(PqKitHost host)
        {
            string sectionLabel = TelemetryObservabilityCoordinator.GetSubSectionLabel(_telemetryCoordinator.ActiveSubSection);
            string windowToken = TelemetryFilter.ToWindowToken(_telemetryCoordinator.Filter.Window);
            int runCount = _telemetryCoordinator.AllRuns.Count;
            string theme = host.IsHighContrast ? "High Contrast" : host.ThemeMode;

            return new StatusLine
            {
                Tone = Tone.Neutral,
                Text = string.Format(
                    CultureInfo.InvariantCulture,
                    "{0} | {1} | Window: {2} | Runs: {3} | Theme: {4} | Density: {5}",
                    Title,
                    sectionLabel,
                    windowToken,
                    runCount,
                    theme,
                    host.DensityMode)
            };
        }

        private void ApplyHostPreferencesToCoordinator()
        {
            _syncingPreferences = true;
            try
            {
                _telemetryCoordinator.SetTimeWindow(TelemetryFilter.ParseWindowToken(_host.TelemetryDefaultWindow));
                _telemetryCoordinator.SetActiveSubSection(TelemetryObservabilityCoordinator.ParseSubSectionToken(_host.TelemetryActiveTab));
                _telemetryCoordinator.SetCompareDimension(TelemetryObservabilityCoordinator.ParseCompareDimensionToken(_host.TelemetryCompareBy));
                if (!string.IsNullOrWhiteSpace(_host.TelemetryChatRepo))
                {
                    _telemetryCoordinator.SelectChatRepo(_host.TelemetryChatRepo);
                }
            }
            finally
            {
                _syncingPreferences = false;
            }
        }

        private void OnCoordinatorStateChanged(object? sender, EventArgs e)
        {
            if (_disposed || _syncingPreferences)
            {
                return;
            }

            TelemetrySubSection currentSection = _telemetryCoordinator.ActiveSubSection;
            bool enteredRecentPasses = currentSection == TelemetrySubSection.RecentPasses
                && _lastActiveSubSection != TelemetrySubSection.RecentPasses;
            _lastActiveSubSection = currentSection;

            _syncingPreferences = true;
            try
            {
                _host.SetTelemetryDefaultWindow(TelemetryFilter.ToWindowToken(_telemetryCoordinator.Filter.Window), persist: true);
                _host.SetTelemetryActiveTab(TelemetryObservabilityCoordinator.ToSubSectionToken(currentSection), persist: true);
                _host.SetTelemetryCompareBy(TelemetryObservabilityCoordinator.ToCompareDimensionToken(_telemetryCoordinator.CompareDimension), persist: true);
                if (!string.IsNullOrWhiteSpace(_telemetryCoordinator.SelectedChatRepoKey))
                {
                    _host.SetTelemetryChatRepo(_telemetryCoordinator.SelectedChatRepoKey, persist: true);
                }
            }
            finally
            {
                _syncingPreferences = false;
            }

            if (enteredRecentPasses)
            {
                for (int i = 0; i < _slotViews.Count; i++)
                {
                    KitList passesList = _slotViews[i].PassesList;
                    if (passesList.Dispatcher.CheckAccess())
                    {
                        _ = passesList.RefreshAsync();
                    }
                    else
                    {
                        _ = passesList.Dispatcher.BeginInvoke(new Action(() => _ = passesList.RefreshAsync()));
                    }
                }
            }
        }

        private void OnHostTelemetrySettingsChanged(object? sender, EventArgs e)
        {
            if (_disposed || _syncingPreferences)
            {
                return;
            }

            ApplyHostPreferencesToCoordinator();
            TelemetrySubSection currentSection = _telemetryCoordinator.ActiveSubSection;
            bool enteredRecentPasses = currentSection == TelemetrySubSection.RecentPasses
                && _lastActiveSubSection != TelemetrySubSection.RecentPasses;
            _lastActiveSubSection = currentSection;

            if (enteredRecentPasses)
            {
                for (int i = 0; i < _slotViews.Count; i++)
                {
                    KitList passesList = _slotViews[i].PassesList;
                    if (passesList.Dispatcher.CheckAccess())
                    {
                        _ = passesList.RefreshAsync();
                    }
                    else
                    {
                        _ = passesList.Dispatcher.BeginInvoke(new Action(() => _ = passesList.RefreshAsync()));
                    }
                }
            }
        }
    }
}
