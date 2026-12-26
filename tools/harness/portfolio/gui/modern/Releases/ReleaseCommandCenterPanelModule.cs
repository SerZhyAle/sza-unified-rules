#nullable enable
// CANONR-1087 (child 5/5 of CANONR-0938): modular Releases Command Center panel implementing
// IPqPanelModule for both docked Tab and independent TearOffWindow hosting, plus pure-.NET
// shell badge formatter and persisted state mapper.
// Wraps ReleasesPanelModule as a switchable classic-table mode.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
#if !PQSHELL_RELEASES_CORE_ONLY
using System.Windows;
using System.Windows.Controls;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.State;
using PQShell.Modern.Ui;
using PQShell.Modern.Ui.Panels;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Releases
{
    public enum ReleaseBadgeVisualTone
    {
        Neutral = 0,
        Info = 1,
        Warning = 2,
        Danger = 3,
    }

    /// <summary>Formatted summary of overdue, blocked, in-flight, and in-prep counts for shell navigation and status bars.</summary>
    public sealed class ReleaseShellBadgeSnapshot
    {
        public int OverdueCount { get; init; }
        public int BlockedOrErrorCount { get; init; }
        public int InFlightCount { get; init; }
        public int InPrepCount { get; init; }
        public string NavBadgeText { get; init; } = string.Empty;
        public string StatusSegmentText { get; init; } = "Releases: Clear";
        public string CommandCaption { get; init; } = "Releases";
        public ReleaseBadgeVisualTone VisualTone { get; init; } = ReleaseBadgeVisualTone.Neutral;
    }

    /// <summary>Pure-.NET formatter summarizing overdue and blocked releases for the shell rail and status line.</summary>
    public static class ReleaseShellBadgeFormatter
    {
        public static ReleaseShellBadgeSnapshot Format(ReleaseCenterSnapshot? snapshot)
        {
            int overdue = 0;
            int blocked = 0;
            int inFlight = 0;
            int inPrep = 0;

            if (snapshot?.Repos != null)
            {
                foreach (ReleaseProjectMatrixRow row in snapshot.Repos)
                {
                    if (row == null)
                    {
                        continue;
                    }

                    if (row.IsBacklogOverdue)
                    {
                        overdue++;
                    }

                    bool hasLedgerProblem = ReleaseMatrixRowItem.LedgerProblem(row).Length > 0;
                    bool hasBlocked = hasLedgerProblem;
                    bool hasInFlight = false;

                    if (row.ChannelsByColumn != null)
                    {
                        foreach (IReadOnlyList<ReleaseChannelEntry> entries in row.ChannelsByColumn.Values)
                        {
                            if (entries == null)
                            {
                                continue;
                            }

                            foreach (ReleaseChannelEntry entry in entries)
                            {
                                if (entry == null)
                                {
                                    continue;
                                }

                                if (entry.State == ReleaseChannelState.Blocked || entry.State == ReleaseChannelState.Error)
                                {
                                    hasBlocked = true;
                                }
                                else if (entry.State == ReleaseChannelState.InReview)
                                {
                                    hasInFlight = true;
                                }
                            }
                        }
                    }

                    if (hasBlocked)
                    {
                        blocked++;
                    }

                    if (hasInFlight)
                    {
                        inFlight++;
                    }

                    if (row.PrepChecklist != null && row.PrepChecklist.Exists && row.PrepChecklist.Open)
                    {
                        inPrep++;
                    }
                }
            }

            string navBadgeText;
            if (overdue > 0 && blocked > 0)
            {
                navBadgeText = string.Format(CultureInfo.InvariantCulture, "{0}+{1}!", overdue, blocked);
            }
            else if (blocked > 0)
            {
                navBadgeText = string.Format(CultureInfo.InvariantCulture, "{0}!", blocked);
            }
            else if (overdue > 0)
            {
                navBadgeText = overdue.ToString(CultureInfo.InvariantCulture);
            }
            else if (inFlight > 0)
            {
                navBadgeText = inFlight.ToString(CultureInfo.InvariantCulture);
            }
            else
            {
                navBadgeText = string.Empty;
            }

            var parts = new List<string>(3);
            if (blocked > 0)
            {
                parts.Add(string.Format(CultureInfo.InvariantCulture, "{0} blocked", blocked));
            }
            if (overdue > 0)
            {
                parts.Add(string.Format(CultureInfo.InvariantCulture, "{0} overdue", overdue));
            }
            if (inFlight > 0)
            {
                parts.Add(string.Format(CultureInfo.InvariantCulture, "{0} in review", inFlight));
            }
            if (parts.Count == 0 && inPrep > 0)
            {
                parts.Add(string.Format(CultureInfo.InvariantCulture, "{0} in prep", inPrep));
            }

            string statusSegment = parts.Count == 0
                ? "Releases: Clear"
                : "Releases: " + string.Join(", ", parts);
            string commandCaption = parts.Count == 0 ? "Releases" : statusSegment;

            ReleaseBadgeVisualTone tone;
            if (blocked > 0)
            {
                tone = ReleaseBadgeVisualTone.Danger;
            }
            else if (overdue > 0)
            {
                tone = ReleaseBadgeVisualTone.Warning;
            }
            else if (inFlight > 0 || inPrep > 0)
            {
                tone = ReleaseBadgeVisualTone.Info;
            }
            else
            {
                tone = ReleaseBadgeVisualTone.Neutral;
            }

            return new ReleaseShellBadgeSnapshot
            {
                OverdueCount = overdue,
                BlockedOrErrorCount = blocked,
                InFlightCount = inFlight,
                InPrepCount = inPrep,
                NavBadgeText = navBadgeText,
                StatusSegmentText = statusSegment,
                CommandCaption = commandCaption,
                VisualTone = tone,
            };
        }
    }

    /// <summary>Pure-.NET normalization and enum mapping helpers for persisted Releases preferences.</summary>
    public static class ReleaseCenterStateMapper
    {
        public const string ViewCommandCenter = "command-center";
        public const string ViewClassicTable = "classic-table";

        public const string FilterAll = "all";
        public const string FilterOverdue = "overdue";
        public const string FilterInFlight = "in-flight";
        public const string FilterBlocked = "blocked";
        public const string FilterInPrep = "in-prep";

        public static string NormalizeViewMode(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "classic-table" or "classic" or "table" or "legacy" => ViewClassicTable,
                _ => ViewCommandCenter,
            };
        }

        public static string NormalizeFilterMode(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "overdue" => FilterOverdue,
                "in-flight" or "inflight" or "in_flight" or "review" => FilterInFlight,
                "blocked" or "blocked-or-error" or "blocked_or_error" or "blocked/error" or "error" => FilterBlocked,
                "in-prep" or "inprep" or "in_prep" or "prep" => FilterInPrep,
                _ => FilterAll,
            };
        }

        public static ReleaseMatrixFilter ParseFilter(string? raw)
        {
            return NormalizeFilterMode(raw) switch
            {
                FilterOverdue => ReleaseMatrixFilter.Overdue,
                FilterInFlight => ReleaseMatrixFilter.InFlight,
                FilterBlocked => ReleaseMatrixFilter.BlockedOrError,
                FilterInPrep => ReleaseMatrixFilter.InPrep,
                _ => ReleaseMatrixFilter.All,
            };
        }

        public static string ToFilterToken(ReleaseMatrixFilter filter)
        {
            return filter switch
            {
                ReleaseMatrixFilter.Overdue => FilterOverdue,
                ReleaseMatrixFilter.InFlight => FilterInFlight,
                ReleaseMatrixFilter.BlockedOrError => FilterBlocked,
                ReleaseMatrixFilter.InPrep => FilterInPrep,
                _ => FilterAll,
            };
        }
    }

#if !PQSHELL_RELEASES_CORE_ONLY
    /// <summary>
    /// Modular Releases surface hosting the interactive Command Center as default and wrapping
    /// the classic read-only table as a switchable view in both Tab and TearOffWindow modes.
    /// </summary>
    public sealed class ReleaseCommandCenterPanelModule : IPqPanelModule, IDisposable
    {
        private sealed class HostSlotViews
        {
            public Grid Root { get; }
            public ReleaseCommandCenterView CommandCenterView { get; }
            public KitList ClassicList { get; }
            public EventHandler MatrixStateHandler { get; }
            public EventHandler MatrixSelectionHandler { get; }
            public EventHandler ViewStateHandler { get; }

            public HostSlotViews(
                Grid root,
                ReleaseCommandCenterView commandCenterView,
                KitList classicList,
                EventHandler matrixStateHandler,
                EventHandler matrixSelectionHandler,
                EventHandler viewStateHandler)
            {
                Root = root;
                CommandCenterView = commandCenterView;
                ClassicList = classicList;
                MatrixStateHandler = matrixStateHandler;
                MatrixSelectionHandler = matrixSelectionHandler;
                ViewStateHandler = viewStateHandler;
            }
        }

        private readonly PqModuleDescriptor _descriptor;
        private readonly PqKitHost _host;
        private readonly DashboardActionCoordinator _actionCoordinator;
        private readonly ReleasesPanelModule _legacyReleasesModule;
        private readonly ReleaseCommandCenterCoordinator _coordinator;
        private readonly bool _ownsCoordinator;
        private readonly List<HostSlotViews> _slotViews = new List<HostSlotViews>(2);

        private string _activeViewMode;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;
        private bool _syncingFromHost;
        private bool _disposed;

        public ReleaseCommandCenterPanelModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            DashboardActionCoordinator actionCoordinator,
            CommandLogConsoleHost consoleHost,
            ReleasesPanelModule? legacyReleasesModule = null,
            ReleaseCommandCenterCoordinator? coordinator = null,
            ReleaseCenterNavigationHooks? navigationHooks = null,
            string? harnessRoot = null)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _actionCoordinator = actionCoordinator ?? throw new ArgumentNullException(nameof(actionCoordinator));
            if (consoleHost == null)
            {
                throw new ArgumentNullException(nameof(consoleHost));
            }

            _legacyReleasesModule = legacyReleasesModule
                ?? new ReleasesPanelModule(_descriptor, _host, _actionCoordinator, consoleHost);

            if (coordinator != null)
            {
                _coordinator = coordinator;
                _ownsCoordinator = false;
                if (navigationHooks != null)
                {
                    _coordinator.NavigationHooks = navigationHooks;
                }
            }
            else
            {
                string resolvedHarness = ResolveHarnessRoot(harnessRoot, _actionCoordinator.DataService);
                string portfolioRoot = _actionCoordinator.DataService.PortfolioRoot ?? string.Empty;
                string? deliveryRoot = Environment.GetEnvironmentVariable("SZA_DELIVERY_ROOT");
                _coordinator = new ReleaseCommandCenterCoordinator(
                    resolvedHarness,
                    portfolioRoot,
                    deliveryRoot,
                    navigationHooks: navigationHooks,
                    overdueThreshold: _host.ReleasesOverdueBacklogThreshold);
                _ownsCoordinator = true;
            }

            _activeViewMode = ModernUiStateStore.NormalizeReleasesViewMode(_host.ReleasesViewMode);
            _host.ReleasesSettingsChanged += OnHostReleasesSettingsChanged;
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

        public IReleaseCommandCenterFeed Feed => _coordinator;
        public ReleaseCommandCenterCoordinator Coordinator => _coordinator;
        public ReleasesPanelModule LegacyReleasesModule => _legacyReleasesModule;
        public string ActiveViewMode => _activeViewMode;
        public ReleaseCenterNavigationHooks NavigationHooks => _coordinator.NavigationHooks;

        public void SetNavigationHooks(ReleaseCenterNavigationHooks? hooks)
        {
            _coordinator.NavigationHooks = hooks ?? ReleaseCenterNavigationHooks.Empty;
        }

        public void SetActiveViewMode(string mode, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeReleasesViewMode(mode);
            _activeViewMode = normalized;
            if (persist)
            {
                _host.SetReleasesViewMode(normalized, persist: true);
            }
            ApplyActiveViewVisibility(refreshClassicTable: true);
        }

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
                DetachSlot(_slotViews[i]);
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
            _host.ReleasesSettingsChanged -= OnHostReleasesSettingsChanged;
            ResetView();
            if (_ownsCoordinator)
            {
                _coordinator.Dispose();
            }
        }

        private PageContent BuildPage(string contextKey)
        {
            return new CustomPage
            {
                Create = session => BuildHostElement(contextKey, session),
                Commands = BuildPageCommands()
            };
        }

        private FrameworkElement BuildHostElement(string contextKey, IPageSession session)
        {
            var centerView = new ReleaseCommandCenterView(_host, _coordinator, session, contextKey);
            ApplyHostPreferencesToView(centerView);

            (PqDataTableHost<PortfolioReleaseRepoItem> classicHost, ListSpec<PortfolioReleaseRepoItem> classicSpec) =
                _legacyReleasesModule.BuildReleasesTable(contextKey);
            KitList classicList = classicHost.CreateKitList(classicSpec, session);

            var root = new Grid();
            root.Children.Add(centerView);
            root.Children.Add(classicList);

            EventHandler matrixStateHandler = (_, _) =>
            {
                if (_disposed || _syncingFromHost)
                {
                    return;
                }

                string filterToken = ReleaseCenterStateMapper.ToFilterToken(centerView.Controller.Matrix.Filter);
                int threshold = centerView.Controller.Matrix.OverdueThreshold;
                _syncingFromHost = true;
                try
                {
                    _host.SetReleasesFilterMode(filterToken, persist: true);
                    _host.SetReleasesOverdueBacklogThreshold(threshold, persist: true);
                }
                finally
                {
                    _syncingFromHost = false;
                }
            };

            EventHandler matrixSelectionHandler = (_, _) =>
            {
                if (_disposed || _syncingFromHost)
                {
                    return;
                }

                _syncingFromHost = true;
                try
                {
                    _host.SetReleasesSelectedRepo(centerView.Controller.Matrix.SelectedProjectKey, persist: true);
                }
                finally
                {
                    _syncingFromHost = false;
                }
            };

            EventHandler viewStateHandler = (_, _) =>
            {
                if (_disposed || _syncingFromHost)
                {
                    return;
                }

                _syncingFromHost = true;
                try
                {
                    _host.SetReleasesPrepPaneVisible(centerView.Controller.IsPaneVisible, persist: true);
                }
                finally
                {
                    _syncingFromHost = false;
                }
            };

            centerView.Controller.Matrix.StateChanged += matrixStateHandler;
            centerView.Controller.Matrix.SelectionChanged += matrixSelectionHandler;
            centerView.Controller.StateChanged += viewStateHandler;

            var slot = new HostSlotViews(
                root,
                centerView,
                classicList,
                matrixStateHandler,
                matrixSelectionHandler,
                viewStateHandler);
            _slotViews.Add(slot);
            ApplySlotVisibility(slot, refreshClassicTable: true);
            return root;
        }

        private void ApplyHostPreferencesToView(ReleaseCommandCenterView view)
        {
            _syncingFromHost = true;
            try
            {
                view.SetPaneWidth(_host.ReleasesPrepPaneWidth);
                view.Controller.SetPaneVisible(_host.ReleasesPrepPaneVisible);
                view.Controller.Matrix.OverdueThreshold = _host.ReleasesOverdueBacklogThreshold;
                view.Controller.Matrix.Filter = ReleaseCenterStateMapper.ParseFilter(_host.ReleasesFilterMode);
                if (!string.IsNullOrWhiteSpace(_host.ReleasesSelectedRepo))
                {
                    view.Controller.Matrix.Select(_host.ReleasesSelectedRepo);
                }
            }
            finally
            {
                _syncingFromHost = false;
            }
        }

        private static void DetachSlot(HostSlotViews slot)
        {
            slot.CommandCenterView.Controller.Matrix.StateChanged -= slot.MatrixStateHandler;
            slot.CommandCenterView.Controller.Matrix.SelectionChanged -= slot.MatrixSelectionHandler;
            slot.CommandCenterView.Controller.StateChanged -= slot.ViewStateHandler;
            slot.CommandCenterView.Dispose();
        }

        private KitCommand[] BuildPageCommands()
        {
            return new[]
            {
                new KitCommand("releases.view.command-center", "Release Command Center", _ =>
                {
                    SetActiveViewMode(ModernUiStateStore.ReleasesViewCommandCenter, persist: true);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.releases",
                    Place = CommandPlace.Bar,
                    Checked = () => string.Equals(_activeViewMode, ModernUiStateStore.ReleasesViewCommandCenter, StringComparison.Ordinal),
                    Description = "Show the multi-channel matrix, prep panel, build delivery, probe, and staging controls."
                },
                new KitCommand("releases.view.classic-table", "Classic Table", _ =>
                {
                    SetActiveViewMode(ModernUiStateStore.ReleasesViewClassicTable, persist: true);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.density",
                    Place = CommandPlace.Bar,
                    Checked = () => string.Equals(_activeViewMode, ModernUiStateStore.ReleasesViewClassicTable, StringComparison.Ordinal),
                    Description = "Switch to the classic read-only ledger table view."
                }
            };
        }

        private StatusLine BuildTearOffStatusLine(PqKitHost host)
        {
            ReleaseShellBadgeSnapshot badge = ReleaseShellBadgeFormatter.Format(_coordinator.LatestSnapshot);
            Tone tone = badge.VisualTone switch
            {
                ReleaseBadgeVisualTone.Danger => Tone.Danger,
                ReleaseBadgeVisualTone.Warning => Tone.Warning,
                ReleaseBadgeVisualTone.Info => Tone.Info,
                _ => Tone.Neutral,
            };
            string theme = host.IsHighContrast ? "High Contrast" : host.ThemeMode;
            return new StatusLine
            {
                Tone = tone,
                Text = string.Format(
                    CultureInfo.InvariantCulture,
                    "{0} | {1} | Theme: {2} | Density: {3}",
                    Title,
                    badge.StatusSegmentText,
                    theme,
                    host.DensityMode)
            };
        }

        private void ApplyActiveViewVisibility(bool refreshClassicTable)
        {
            for (int i = 0; i < _slotViews.Count; i++)
            {
                ApplySlotVisibility(_slotViews[i], refreshClassicTable);
            }
        }

        private void ApplySlotVisibility(HostSlotViews slot, bool refreshClassicTable)
        {
            bool showClassic = string.Equals(_activeViewMode, ModernUiStateStore.ReleasesViewClassicTable, StringComparison.Ordinal);
            slot.CommandCenterView.Visibility = showClassic ? Visibility.Collapsed : Visibility.Visible;
            slot.ClassicList.Visibility = showClassic ? Visibility.Visible : Visibility.Collapsed;
            if (showClassic && refreshClassicTable)
            {
                _ = slot.ClassicList.RefreshAsync();
            }
        }

        private void OnHostReleasesSettingsChanged(object? sender, EventArgs e)
        {
            if (_disposed || _syncingFromHost)
            {
                return;
            }

            string normalizedView = ModernUiStateStore.NormalizeReleasesViewMode(_host.ReleasesViewMode);
            if (!string.Equals(_activeViewMode, normalizedView, StringComparison.Ordinal))
            {
                _activeViewMode = normalizedView;
                ApplyActiveViewVisibility(refreshClassicTable: true);
            }

            for (int i = 0; i < _slotViews.Count; i++)
            {
                ApplyHostPreferencesToView(_slotViews[i].CommandCenterView);
            }
        }

        private static string ResolveHarnessRoot(string? explicitRoot, IPortfolioDataService dataService)
        {
            if (!string.IsNullOrWhiteSpace(explicitRoot))
            {
                return Path.GetFullPath(explicitRoot.Trim());
            }

            if (dataService is FilePortfolioDataService fileService && !string.IsNullOrWhiteSpace(fileService.PqScriptPath))
            {
                string? pqDir = Path.GetDirectoryName(fileService.PqScriptPath);
                if (!string.IsNullOrWhiteSpace(pqDir))
                {
                    return Path.GetFullPath(Path.Combine(pqDir, ".."));
                }
            }

            return string.Empty;
        }
    }
#endif
}
