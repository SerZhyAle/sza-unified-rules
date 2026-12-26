#nullable enable
// CANONR-1042 (child 5/5 of CANONR-0939): modular Portfolio Health Hub panel implementing
// IPqPanelModule for both docked Tab and independent TearOffWindow hosting, plus pure-.NET
// shell/nav actionable badge formatter (Section 7.3).
// Hosts the default Portfolio Health Hub view alongside a switchable Providers & Limits table view.
// Zero raw WPF control instantiations (W2), zero hardcoded hex/color literals (W3),
// zero WinForms (W8), zero listening network ports (invariant 11).
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Threading.Tasks;
#if !PQSHELL_HEALTH_CORE_ONLY
using System.Windows;
using System.Windows.Controls;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.State;
using PQShell.Modern.Tables;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Health
{
    public enum HealthBadgeVisualTone
    {
        Neutral = 0,
        Info = 1,
        Warning = 2,
        Danger = 3,
    }

    /// <summary>
    /// Formatted snapshot of the primary actionable Health Trend Badge (Section 7.3)
    /// used by the main dashboard status line, navigation rail, and shell menu.
    /// </summary>
    public sealed class HealthShellBadgeSnapshot
    {
        public int PrimaryActionableCount { get; init; }
        public int RedNightlyCount { get; init; }
        public int ActiveStoreCrashCount { get; init; }
        public int ActiveUnrepliedReviewCount { get; init; }
        public bool IsDailyWatchOverdue { get; init; }
        public int StuckExternalWaitCount { get; init; }
        public int UnreadableSourceCount { get; init; }
        public string NavBadgeText { get; init; } = string.Empty;
        public string StatusSegmentText { get; init; } = "Health: Clear";
        public string CommandCaption { get; init; } = "Health Hub";
        public HealthBadgeVisualTone VisualTone { get; init; } = HealthBadgeVisualTone.Neutral;
    }

    /// <summary>
    /// Pure-.NET formatter producing consistent actionable Health Hub badge text and tone
    /// excluding stuck external waits from the primary count (Section 7.3).
    /// </summary>
    public static class HealthHubBadgeFormatter
    {
        public static HealthShellBadgeSnapshot Format(HealthBadgeSummary? badge)
        {
            HealthBadgeSummary safe = badge ?? HealthBadgeSummary.Empty;
            int primary = Math.Max(0, safe.PrimaryActionableCount);
            int gaps = Math.Max(0, safe.UnreadableSourceCount);

            string navBadgeText = primary > 0
                ? primary.ToString(CultureInfo.InvariantCulture)
                : (gaps > 0 ? "!" : string.Empty);

            HealthBadgeVisualTone tone;
            if (safe.RedNightlyCount > 0 || safe.ActiveStoreCrashCount > 0)
            {
                tone = HealthBadgeVisualTone.Danger;
            }
            else if (safe.ActiveUnrepliedReviewCount > 0 || safe.IsDailyWatchOverdue || gaps > 0)
            {
                tone = HealthBadgeVisualTone.Warning;
            }
            else
            {
                tone = HealthBadgeVisualTone.Neutral;
            }

            string statusSegment;
            if (primary > 0 && gaps > 0)
            {
                statusSegment = string.Format(
                    CultureInfo.InvariantCulture,
                    "Health: {0} actionable ({1} gap)",
                    primary,
                    gaps);
            }
            else if (primary > 0)
            {
                statusSegment = string.Format(
                    CultureInfo.InvariantCulture,
                    "Health: {0} actionable",
                    primary);
            }
            else if (gaps > 0)
            {
                statusSegment = string.Format(
                    CultureInfo.InvariantCulture,
                    "Health: 0 actionable ({0} gap)",
                    gaps);
            }
            else
            {
                statusSegment = "Health: Clear";
            }

            string commandCaption;
            if (primary > 0)
            {
                commandCaption = string.Format(
                    CultureInfo.InvariantCulture,
                    "Health: {0} actionable",
                    primary);
            }
            else if (gaps > 0)
            {
                commandCaption = string.Format(
                    CultureInfo.InvariantCulture,
                    "Health: {0} gap",
                    gaps);
            }
            else
            {
                commandCaption = "Health Hub";
            }

            return new HealthShellBadgeSnapshot
            {
                PrimaryActionableCount = primary,
                RedNightlyCount = Math.Max(0, safe.RedNightlyCount),
                ActiveStoreCrashCount = Math.Max(0, safe.ActiveStoreCrashCount),
                ActiveUnrepliedReviewCount = Math.Max(0, safe.ActiveUnrepliedReviewCount),
                IsDailyWatchOverdue = safe.IsDailyWatchOverdue,
                StuckExternalWaitCount = Math.Max(0, safe.StuckExternalWaitCount),
                UnreadableSourceCount = gaps,
                NavBadgeText = navBadgeText,
                StatusSegmentText = statusSegment,
                CommandCaption = commandCaption,
                VisualTone = tone,
            };
        }
    }

#if !PQSHELL_HEALTH_CORE_ONLY
    public sealed class HealthHubPanelModule : IPqPanelModule, IDisposable
    {
        private sealed class HostSlotViews
        {
            public Grid Root { get; }
            public HealthHubView HubView { get; }
            public KitList ProvidersList { get; }

            public HostSlotViews(Grid root, HealthHubView hubView, KitList providersList)
            {
                Root = root;
                HubView = hubView;
                ProvidersList = providersList;
            }
        }

        private readonly PqModuleDescriptor _descriptor;
        private readonly PqKitHost _host;
        private readonly IPortfolioDataService _dataService;
        private readonly HealthHubCoordinator _coordinator;
        private readonly bool _ownsCoordinator;
        private readonly HealthActionBridgeService _actionBridge;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly Action<string, bool>? _reportStatus;
        private readonly List<HostSlotViews> _slotViews = new List<HostSlotViews>(2);

        private HealthNavigationHooks _navigationHooks;
        private string _activeViewMode;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;
        private bool _syncingFromHost;
        private bool _disposed;

        public HealthHubPanelModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            IPortfolioDataService dataService,
            HealthHubCoordinator? coordinator = null,
            HealthNavigationHooks? navigationHooks = null,
            IDailyWatchRunner? dailyWatchRunner = null,
            string? dailyWatchScriptPath = null,
            Action<string, bool>? reportStatus = null)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _reportStatus = reportStatus;

            if (coordinator != null)
            {
                _coordinator = coordinator;
                _ownsCoordinator = false;
            }
            else
            {
                _coordinator = new HealthHubCoordinator(_dataService.PortfolioRoot);
                _ownsCoordinator = true;
            }

            _navigationHooks = navigationHooks ?? HealthNavigationHooks.Empty;
            _actionBridge = new HealthActionBridgeService(
                _coordinator,
                _navigationHooks,
                dailyWatchRunner,
                dailyWatchScriptPath,
                _dataService.PortfolioRoot);
            _resolver = new RichSurfacePaletteResolver(_host);
            _activeViewMode = ModernUiStateStore.NormalizeHealthHubViewMode(_host.HealthHubViewMode);

            _host.HealthHubSettingsChanged += OnHostHealthHubSettingsChanged;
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

        public IHealthHubFeed Feed => _coordinator;
        public HealthHubCoordinator Coordinator => _coordinator;
        public HealthActionBridgeService ActionBridge => _actionBridge;
        public string ActiveViewMode => _activeViewMode;
        public HealthNavigationHooks NavigationHooks => _navigationHooks;

        public void SetNavigationHooks(HealthNavigationHooks? hooks)
        {
            _navigationHooks = hooks ?? HealthNavigationHooks.Empty;
            _actionBridge.SetHooks(_navigationHooks);
        }

        public void SetActiveViewMode(string mode, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeHealthHubViewMode(mode);
            _activeViewMode = normalized;
            if (persist)
            {
                _host.SetHealthHubViewMode(normalized, persist: true);
            }
            ApplyActiveViewVisibility(refreshTable: true);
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
                DefaultHeight = Math.Max(780, _descriptor.DefaultTearOffHeight),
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
            foreach (HostSlotViews slot in _slotViews)
            {
                slot.HubView.Dispose();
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
            _host.HealthHubSettingsChanged -= OnHostHealthHubSettingsChanged;
            foreach (HostSlotViews slot in _slotViews)
            {
                slot.HubView.Dispose();
            }
            _slotViews.Clear();
            _resolver.Dispose();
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
            var initialCriteria = new HealthHubFilterCriteria
            {
                Mode = HealthHubFilterCriteria.ParseStateToken(_host.HealthHubFilterMode),
                ProjectKey = _host.HealthHubProjectFilter
            };

            var hubView = new HealthHubView(
                _host,
                _resolver,
                _coordinator,
                _actionBridge,
                initialCriteria,
                onFilterCriteriaChanged: criteria =>
                {
                    if (_syncingFromHost)
                    {
                        return;
                    }
                    string modeToken = HealthHubFilterCriteria.ToStateToken(criteria.Mode);
                    string project = (criteria.ProjectKey ?? string.Empty).Trim();
                    _host.SetHealthHubFilter(modeToken, project, persist: true);
                });

            hubView.Loaded += (_, _) =>
            {
                try
                {
                    _ = _coordinator.RefreshIfChanged();
                    _coordinator.Start();
                }
                catch
                {
                    // Initial passive refresh must never crash the view on transient file locks.
                }
            };

            PqDataTableHost<PortfolioProviderItem> providersHost = CreateProvidersTableHost(_host, contextKey);
            ListSpec<PortfolioProviderItem> providersSpec = providersHost.BuildListSpec(
                ct => _dataService.GetProvidersAsync(ct),
                emptyText: "No providers configured");
            KitList providersList = providersHost.CreateKitList(providersSpec, session);

            var root = new Grid();
            root.Children.Add(hubView);
            root.Children.Add(providersList);

            var slot = new HostSlotViews(root, hubView, providersList);
            _slotViews.Add(slot);
            ApplySlotVisibility(slot, refreshTable: true);
            return root;
        }

        internal static PqDataTableHost<PortfolioProviderItem> CreateProvidersTableHost(PqKitHost host, string contextKey)
        {
            return PqDataTableHost.Create(
                host,
                contextKey,
                "providers",
                "AI providers and limit status",
                new[]
                {
                    new PqTableColumn<PortfolioProviderItem>(
                        new PqTableColumnMeta { Id = "agent", Header = "Agent", Required = true, MinWidth = 90, DefaultWidth = 135, Priority = 1 },
                        p => p.Agent),
                    new PqTableColumn<PortfolioProviderItem>(
                        new PqTableColumnMeta { Id = "provider", Header = "Provider", MinWidth = 110, DefaultWidth = 180, Priority = 2 },
                        p => p.ProviderLabel),
                    new PqTableColumn<PortfolioProviderItem>(
                        new PqTableColumnMeta { Id = "state", Header = "State", MinWidth = 85, DefaultWidth = 120, Priority = 3 },
                        p => p.Stopped ? $"Stopped ({p.StopLevel})" : (p.Held ? "Limit hold" : "Available")),
                    new PqTableColumn<PortfolioProviderItem>(
                        new PqTableColumnMeta { Id = "workers", Header = "Live", MinWidth = 55, DefaultWidth = 70, Priority = 4 },
                        p => $"{p.LiveWorkers}/{p.MaxParallel}")
                    { Align = ColumnAlign.End },
                    new PqTableColumn<PortfolioProviderItem>(
                        new PqTableColumnMeta { Id = "ceiling", Header = "Ceiling", MinWidth = 65, DefaultWidth = 80, DefaultVisible = false },
                        p => p.Ceiling.ToString(CultureInfo.InvariantCulture))
                    { Align = ColumnAlign.End, SortKey = p => p.Ceiling }
                },
                p => p.Agent);
        }

        private KitCommand[] BuildPageCommands()
        {
            return new[]
            {
                new KitCommand("health.view.hub", "Portfolio Health Hub", _ =>
                {
                    SetActiveViewMode(ModernUiStateStore.HealthHubViewHub, persist: true);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.health",
                    Place = CommandPlace.Bar,
                    Checked = () => string.Equals(_activeViewMode, ModernUiStateStore.HealthHubViewHub, StringComparison.Ordinal),
                    Description = "Show the Nightly Runs Matrix and Daily Watch Alert Feed."
                },
                new KitCommand("health.view.providers", "Providers & Limits", _ =>
                {
                    SetActiveViewMode(ModernUiStateStore.HealthHubViewProviders, persist: true);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.providers",
                    Place = CommandPlace.Bar,
                    Checked = () => string.Equals(_activeViewMode, ModernUiStateStore.HealthHubViewProviders, StringComparison.Ordinal),
                    Description = "Switch to the AI providers and limit status table view."
                },
                new KitCommand("health.action.run-watch", "Run Daily Watch Now", async _ =>
                {
                    DailyWatchRefreshResult result = await _actionBridge.RunDailyWatchNowAsync().ConfigureAwait(false);
                    if (!string.IsNullOrWhiteSpace(result.Summary))
                    {
                        _reportStatus?.Invoke(result.Summary, result.Success);
                    }
                })
                {
                    Glyph = "action.health-watch",
                    Place = CommandPlace.More,
                    CanRun = _ => !_actionBridge.IsDailyWatchRunning,
                    Description = "Run a single-flight read-only Daily Watch refresh and reload the hub live."
                }
            };
        }

        private StatusLine BuildTearOffStatusLine(PqKitHost host)
        {
            HealthShellBadgeSnapshot badge = HealthHubBadgeFormatter.Format(_coordinator.CurrentBadge);
            Tone tone = badge.VisualTone switch
            {
                HealthBadgeVisualTone.Danger => Tone.Danger,
                HealthBadgeVisualTone.Warning => Tone.Warning,
                HealthBadgeVisualTone.Info => Tone.Info,
                _ => Tone.Neutral
            };
            string theme = host.IsHighContrast ? "High Contrast" : host.ThemeMode;
            string externalNote = badge.StuckExternalWaitCount > 0
                ? $" | External waits: {badge.StuckExternalWaitCount}"
                : string.Empty;

            return new StatusLine
            {
                Tone = tone,
                Text = string.Format(
                    CultureInfo.InvariantCulture,
                    "{0} | {1}{2} | Theme: {3} | Density: {4}",
                    Title,
                    badge.StatusSegmentText,
                    externalNote,
                    theme,
                    host.DensityMode)
            };
        }

        private void ApplyActiveViewVisibility(bool refreshTable)
        {
            for (int i = 0; i < _slotViews.Count; i++)
            {
                ApplySlotVisibility(_slotViews[i], refreshTable);
            }
        }

        private void ApplySlotVisibility(HostSlotViews slot, bool refreshTable)
        {
            bool showHub = string.Equals(_activeViewMode, ModernUiStateStore.HealthHubViewHub, StringComparison.Ordinal);
            slot.HubView.Visibility = showHub ? Visibility.Visible : Visibility.Collapsed;
            slot.ProvidersList.Visibility = showHub ? Visibility.Collapsed : Visibility.Visible;

            if (refreshTable && !showHub)
            {
                _ = slot.ProvidersList.RefreshAsync();
            }
        }

        private void OnHostHealthHubSettingsChanged(object? sender, EventArgs e)
        {
            string nextMode = ModernUiStateStore.NormalizeHealthHubViewMode(_host.HealthHubViewMode);
            bool modeChanged = !string.Equals(_activeViewMode, nextMode, StringComparison.Ordinal);
            _activeViewMode = nextMode;

            string filterMode = _host.HealthHubFilterMode;
            string projectFilter = _host.HealthHubProjectFilter;

            for (int i = 0; i < _slotViews.Count; i++)
            {
                HostSlotViews slot = _slotViews[i];
                void Sync()
                {
                    if (modeChanged)
                    {
                        ApplySlotVisibility(slot, refreshTable: true);
                    }

                    bool prevSync = _syncingFromHost;
                    _syncingFromHost = true;
                    try
                    {
                        slot.HubView.Controller.ApplyFilterState(filterMode, projectFilter);
                    }
                    finally
                    {
                        _syncingFromHost = prevSync;
                    }
                }

                if (slot.Root.Dispatcher.CheckAccess())
                {
                    Sync();
                }
                else
                {
                    _ = slot.Root.Dispatcher.BeginInvoke(new Action(Sync));
                }
            }
        }
    }
#endif
}
