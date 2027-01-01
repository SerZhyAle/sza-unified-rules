#nullable enable
// CANONR-1150 (child 5/5 of CANONR-1140): modular Ticket Flow Board panel implementing
// IPqPanelModule for both docked Tab and wide independent TearOffWindow (KitWindow) hosting.
// Connects TicketFlowBoardView to persisted ModernUiState preferences via PqKitHost,
// single-flight 4 s auto-refresh gated by Host.AutoRefresh and view load state,
// and Workbench/Session/Observatory navigation hooks.
using System;
#if !PQSHELL_FLOWBOARD_CORE_ONLY
using System.Collections.Generic;
using System.Globalization;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.Ui;
using PQShell.Modern.Workbench;
using Sza.UiKit.Model;

namespace PQShell.Modern.FlowBoard
{
    /// <summary>
    /// Modular Portfolio Ticket Flow Board surface (<see cref="IPqPanelModule"/>) supporting both
    /// docked <see cref="PqModuleHostMode.Tab"/> and wide <see cref="PqModuleHostMode.TearOffWindow"/>
    /// hosting with persisted preferences and live 4-second auto-refresh.
    /// </summary>
    public sealed class TicketFlowBoardPanelModule : IPqPanelModule, IDisposable
    {
        private static readonly TimeSpan AutoRefreshInterval = TimeSpan.FromSeconds(10);

        private sealed class ViewSlot
        {
            public TicketFlowBoardView View { get; }
            public RoutedEventHandler LoadedHandler { get; }
            public RoutedEventHandler UnloadedHandler { get; }
            public bool IsLoaded { get; set; }

            public ViewSlot(
                TicketFlowBoardView view,
                RoutedEventHandler loadedHandler,
                RoutedEventHandler unloadedHandler)
            {
                View = view;
                LoadedHandler = loadedHandler;
                UnloadedHandler = unloadedHandler;
            }
        }

        private readonly PqModuleDescriptor _descriptor;
        private readonly PqKitHost _host;
        private readonly IPortfolioDataService _dataService;
        private readonly TicketFlowBoardService _boardService;
        private readonly TicketFlowActionController _actionController;
        private readonly TicketFlowBoardViewController _viewController;
        private readonly Action<string, bool>? _reportStatus;
        private readonly List<ViewSlot> _viewSlots = new List<ViewSlot>(2);

        private DispatcherTimer? _refreshTimer;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;
        private int _loadedViewCount;
        private int _refreshInFlight;
        private bool _syncingPrefs;
        private bool _disposed;

        public TicketFlowBoardPanelModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            IPortfolioDataService dataService,
            DashboardActionCoordinator? coordinator = null,
            ITicketWorkbenchOpener? workbenchOpener = null,
            ISelectiveSessionLauncher? sessionLauncher = null,
            IWorkerObservatoryOpener? observatoryOpener = null,
            TicketFlowBoardService? boardService = null,
            Action<string, bool>? reportStatus = null)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _reportStatus = reportStatus;
            _boardService = boardService ?? new TicketFlowBoardService();

            _actionController = new TicketFlowActionController(
                _dataService,
                coordinator?.Console,
                coordinator?.Steering,
                workbenchOpener,
                sessionLauncher,
                observatoryOpener);

            var initialPrefs = new TicketFlowBoardPreferences
            {
                ViewMode = TicketFlowBoardPreferences.ParseViewMode(_host.FlowBoardViewMode),
                ShowReady24h = _host.FlowBoardShowReady24h,
                RobotsOnly = _host.FlowBoardRobotsOnly,
                ProjectFilter = _host.FlowBoardProjectFilter ?? string.Empty
            };

            _viewController = new TicketFlowBoardViewController(
                _actionController,
                _boardService,
                _dataService.PortfolioRoot ?? string.Empty,
                initialPrefs);

            _viewController.PreferencesChanged += OnViewPreferencesChanged;
            _viewController.RefreshRequested += OnViewRefreshRequested;
            _host.FlowBoardSettingsChanged += OnHostFlowBoardSettingsChanged;
            _host.AutoRefreshChanged += OnHostAutoRefreshChanged;
        }

        public static PqModuleDescriptor CreateDefaultDescriptor()
        {
            return new PqModuleDescriptor
            {
                Id = PqSurfaceIds.TicketFlowBoard,
                Title = "Ticket Flow",
                IconId = "pq.flow",
                HelpTopicKey = "module." + PqSurfaceIds.TicketFlowBoard,
                SectionId = "workspace",
                SectionTitle = "Workspace",
                IdentityInk = "pq.workspace",
                Purpose = "Monitor and steer queued, active-robot, held, and recent ready tickets across all projects on one canvas.",
                SupportedHostModes = PqModuleHostMode.Both,
                Order = 12,
                DefaultTearOffWidth = 1280,
                DefaultTearOffHeight = 760,
                MinTearOffWidth = 760,
                MinTearOffHeight = 480
            };
        }

        public event EventHandler<TicketFlowBoardSnapshot>? SnapshotUpdated;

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

        public TicketFlowBoardService BoardService => _boardService;
        public TicketFlowActionController ActionController => _actionController;
        public TicketFlowBoardViewController ViewController => _viewController;

        public void SetWorkbenchOpener(ITicketWorkbenchOpener? opener)
        {
            _actionController.SetWorkbenchOpener(opener);
        }

        public void SetSessionLauncher(ISelectiveSessionLauncher? launcher)
        {
            _actionController.SetSessionLauncher(launcher);
        }

        public void SetObservatoryOpener(IWorkerObservatoryOpener? opener)
        {
            _actionController.SetObservatoryOpener(opener);
        }

        public async Task RefreshAsync(CancellationToken ct = default)
        {
            if (_disposed)
            {
                return;
            }
            if (Interlocked.CompareExchange(ref _refreshInFlight, 1, 0) != 0)
            {
                return;
            }

            try
            {
                await _viewController.RefreshAsync(ct).ConfigureAwait(false);
                SnapshotUpdated?.Invoke(this, _viewController.RawSnapshot);
            }
            catch (OperationCanceledException)
            {
                // Ignore cancellation during shutdown or tear-down.
            }
            catch (Exception ex)
            {
                _reportStatus?.Invoke($"Ticket Flow refresh failed: {ex.Message}", false);
            }
            finally
            {
                Interlocked.Exchange(ref _refreshInFlight, 0);
            }
        }

        public PageContent GetOrCreateContent(PqModuleHostMode hostMode)
        {
            if (hostMode == PqModuleHostMode.TearOffWindow)
            {
                if (!SupportsTearOffWindow)
                {
                    throw new NotSupportedException($"Module '{Id}' does not support tear-off window hosting.");
                }
                _tearOffContent ??= BuildPage(PqModuleHostMode.TearOffWindow);
                return _tearOffContent;
            }

            if (!SupportsTabHost)
            {
                throw new NotSupportedException($"Module '{Id}' does not support tab hosting.");
            }
            _tabContent ??= BuildPage(PqModuleHostMode.Tab);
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
                DefaultWidth = _descriptor.DefaultTearOffWidth,
                DefaultHeight = _descriptor.DefaultTearOffHeight,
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
            StopRefreshTimer();
            for (int i = 0; i < _viewSlots.Count; i++)
            {
                ViewSlot slot = _viewSlots[i];
                slot.View.Loaded -= slot.LoadedHandler;
                slot.View.Unloaded -= slot.UnloadedHandler;
                if (slot.IsLoaded)
                {
                    slot.IsLoaded = false;
                }
                slot.View.Dispose();
            }
            _viewSlots.Clear();
            _loadedViewCount = 0;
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
            _viewController.PreferencesChanged -= OnViewPreferencesChanged;
            _viewController.RefreshRequested -= OnViewRefreshRequested;
            _host.FlowBoardSettingsChanged -= OnHostFlowBoardSettingsChanged;
            _host.AutoRefreshChanged -= OnHostAutoRefreshChanged;
            ResetView();
            if (_refreshTimer != null)
            {
                _refreshTimer.Tick -= OnRefreshTimerTick;
                _refreshTimer = null;
            }
            _viewController.Dispose();
        }

        private PageContent BuildPage(PqModuleHostMode hostMode)
        {
            return new CustomPage
            {
                Create = _ => CreateViewElement(hostMode)
            };
        }

        private FrameworkElement CreateViewElement(PqModuleHostMode hostMode)
        {
            _ = hostMode;
            // TicketFlowBoardView.Dispose() disposes its injected resolver, so every view slot
            // gets a dedicated RichSurfacePaletteResolver instance.
            var resolver = new RichSurfacePaletteResolver(_host);
            var view = new TicketFlowBoardView(_host, resolver, _viewController, ownsController: false);

            ViewSlot? slot = null;
            RoutedEventHandler onLoaded = (_, _) =>
            {
                if (_disposed || slot == null || slot.IsLoaded)
                {
                    return;
                }
                slot.IsLoaded = true;
                _loadedViewCount++;
                SyncRefreshTimer();
                _ = RefreshAsync();
            };
            RoutedEventHandler onUnloaded = (_, _) =>
            {
                if (slot == null || !slot.IsLoaded)
                {
                    return;
                }
                slot.IsLoaded = false;
                _loadedViewCount = Math.Max(0, _loadedViewCount - 1);
                SyncRefreshTimer();
            };
            slot = new ViewSlot(view, onLoaded, onUnloaded);
            view.Loaded += onLoaded;
            view.Unloaded += onUnloaded;
            _viewSlots.Add(slot);
            return view;
        }

        private StatusLine BuildTearOffStatusLine(PqKitHost host)
        {
            TicketFlowSummaryCounters c = _viewController.Counters;
            Tone tone = c.GlobalStopPresent
                ? Tone.Danger
                : (c.IsPaused || c.BlockedOrHeld > 0
                    ? Tone.Warning
                    : (c.ActiveRobots > 0 ? Tone.Info : Tone.Neutral));
            string theme = host.IsHighContrast ? "High Contrast" : host.ThemeMode;

            return new StatusLine
            {
                Tone = tone,
                Text = string.Format(
                    CultureInfo.InvariantCulture,
                    "{0} | Queued: {1} | Robots: {2} | Blocked/Held: {3} | {4} | Theme: {5} | Density: {6}",
                    Title,
                    c.Queued,
                    c.ActiveRobots,
                    c.BlockedOrHeld,
                    c.QueueOrderCueText,
                    theme,
                    host.DensityMode)
            };
        }

        private void OnViewPreferencesChanged(object? sender, TicketFlowBoardPreferences prefs)
        {
            if (_disposed || _syncingPrefs || prefs == null)
            {
                return;
            }
            _syncingPrefs = true;
            try
            {
                _host.SetFlowBoardViewMode(TicketFlowBoardPreferences.FormatViewMode(prefs.ViewMode), persist: true);
                _host.SetFlowBoardShowReady24h(prefs.ShowReady24h, persist: true);
                _host.SetFlowBoardRobotsOnly(prefs.RobotsOnly, persist: true);
                _host.SetFlowBoardProjectFilter(prefs.ProjectFilter, persist: true);
            }
            finally
            {
                _syncingPrefs = false;
            }
        }

        private void OnHostFlowBoardSettingsChanged(object? sender, EventArgs e)
        {
            if (_disposed || _syncingPrefs)
            {
                return;
            }
            _syncingPrefs = true;
            try
            {
                TicketFlowBoardPreferences updated = _viewController.ExportPreferences();
                updated.ViewMode = TicketFlowBoardPreferences.ParseViewMode(_host.FlowBoardViewMode);
                updated.ShowReady24h = _host.FlowBoardShowReady24h;
                updated.RobotsOnly = _host.FlowBoardRobotsOnly;
                updated.ProjectFilter = _host.FlowBoardProjectFilter ?? string.Empty;
                _viewController.ApplyPreferences(updated, raisePreferencesChanged: false);
            }
            finally
            {
                _syncingPrefs = false;
            }
        }

        private void OnViewRefreshRequested(object? sender, EventArgs e)
        {
            if (!_disposed)
            {
                _ = RefreshAsync();
            }
        }

        private void OnHostAutoRefreshChanged(object? sender, EventArgs e)
        {
            if (!_disposed)
            {
                SyncRefreshTimer();
            }
        }

        private void SyncRefreshTimer()
        {
            if (_refreshTimer != null && !_refreshTimer.Dispatcher.CheckAccess())
            {
                _ = _refreshTimer.Dispatcher.BeginInvoke(new Action(SyncRefreshTimer));
                return;
            }
            if (_disposed || !_host.AutoRefresh || _loadedViewCount <= 0)
            {
                StopRefreshTimer();
                return;
            }

            if (_refreshTimer == null)
            {
                _refreshTimer = new DispatcherTimer { Interval = AutoRefreshInterval };
                _refreshTimer.Tick += OnRefreshTimerTick;
            }
            if (!_refreshTimer.IsEnabled)
            {
                _refreshTimer.Start();
            }
            // The timer covers runs and workers; a ticket change told by the program refreshes at once.
            PQShell.Modern.Data.TicketLedgerSource.Changed -= OnLedgerChanged;
            PQShell.Modern.Data.TicketLedgerSource.Changed += OnLedgerChanged;
        }

        private void OnLedgerChanged()
        {
            _refreshTimer?.Dispatcher.BeginInvoke(new Action(() => OnRefreshTimerTick(this, EventArgs.Empty)));
        }

        private void StopRefreshTimer()
        {
            PQShell.Modern.Data.TicketLedgerSource.Changed -= OnLedgerChanged;
            if (_refreshTimer == null)
            {
                return;
            }
            _refreshTimer.Stop();
        }

        private void OnRefreshTimerTick(object? sender, EventArgs e)
        {
            if (_disposed || !_host.AutoRefresh || _loadedViewCount <= 0)
            {
                StopRefreshTimer();
                return;
            }
            if (PQShell.Modern.Host.ShellActivity.OnScreen) _ = RefreshAsync();
        }
    }
}
#endif
