#nullable enable
// CANONR-1017 (child 5/5 of CANONR-0936): modular Worker Observatory panel implementing
// IPqPanelModule for both docked Tab and independent secondary-monitor TearOffWindow hosting.
// Hosts the default live tile wall alongside switchable Active Workers and Recent Passes tables.
// Strictly read-only observation (apart from explicit user-initiated stop/halt and start actions),
// zero listening network ports (invariant 11), zero raw hex/color literals, and zero W2/W8 violations.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using PQShell.Modern.CodeChanges;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.State;
using PQShell.Modern.Ui;
using PQShell.Modern.Ui.Panels;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;

namespace PQShell.Modern.Observatory
{
    public sealed class WorkerObservatoryPanelModule : IPqPanelModule, IDisposable
    {
        private sealed class HostSlotViews
        {
            public Grid Root { get; }
            public WorkerObservatoryView TileView { get; }
            public KitList WorkersList { get; }
            public KitList PassesList { get; }

            public HostSlotViews(
                Grid root,
                WorkerObservatoryView tileView,
                KitList workersList,
                KitList passesList)
            {
                Root = root;
                TileView = tileView;
                WorkersList = workersList;
                PassesList = passesList;
            }
        }

        private sealed class DashboardWorkerStopSink : IWorkerStopSink
        {
            private readonly DashboardActionCoordinator _coordinator;

            public DashboardWorkerStopSink(DashboardActionCoordinator coordinator)
            {
                _coordinator = coordinator;
            }

            public void RequestStop(WorkerStopRequest request)
            {
                if (request == null)
                {
                    return;
                }
                _ = DispatchAsync(request);
            }

            private async Task DispatchAsync(WorkerStopRequest request)
            {
                try
                {
                    await _coordinator.StopTargetAsync(
                        request.Level,
                        request.TargetKind,
                        request.Target).ConfigureAwait(false);
                }
                catch (Exception ex)
                {
                    _coordinator.Console.Append(
                        $"Stop request failed for {request.Marker}: {ex.Message}",
                        CommandLogTone.Error);
                }
            }
        }

        private readonly PqModuleDescriptor _descriptor;
        private readonly PqKitHost _host;
        private readonly DashboardActionCoordinator _actionCoordinator;
        private readonly ActiveWorkersPanelModule _legacyWorkersModule;
        private readonly ICodeChangesNavigator? _codeChangesNavigator;
        private readonly WorkerObservatoryCoordinator _observatoryCoordinator;
        private readonly bool _ownsCoordinator;
        private readonly IWorkerStopSink _stopSink;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly List<HostSlotViews> _slotViews = new List<HostSlotViews>(2);

        private ObservatoryNavigationHooks _navigationHooks;
        private string _activeViewMode;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;
        private bool _disposed;

        public WorkerObservatoryPanelModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            DashboardActionCoordinator actionCoordinator,
            CommandLogConsoleHost consoleHost,
            ActiveWorkersPanelModule? legacyWorkersModule = null,
            WorkerObservatoryCoordinator? observatoryCoordinator = null,
            ObservatoryNavigationHooks? navigationHooks = null,
            ICodeChangesNavigator? codeChangesNavigator = null)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _actionCoordinator = actionCoordinator ?? throw new ArgumentNullException(nameof(actionCoordinator));
            if (consoleHost == null)
            {
                throw new ArgumentNullException(nameof(consoleHost));
            }
            _codeChangesNavigator = codeChangesNavigator;

            _legacyWorkersModule = legacyWorkersModule
                ?? new ActiveWorkersPanelModule(_descriptor, _host, _actionCoordinator, consoleHost, codeChangesNavigator: _codeChangesNavigator);

            if (observatoryCoordinator != null)
            {
                _observatoryCoordinator = observatoryCoordinator;
                _ownsCoordinator = false;
            }
            else
            {
                var options = new ObservatoryCoordinatorOptions
                {
                    StallOptions = new WorkerStallDetectorOptions
                    {
                        QuietThreshold = TimeSpan.FromSeconds(_host.ObservatoryQuietWarningSeconds)
                    }
                };
                _observatoryCoordinator = new WorkerObservatoryCoordinator(_actionCoordinator.DataService, options);
                _ownsCoordinator = true;
            }

            _stopSink = new DashboardWorkerStopSink(_actionCoordinator);
            _resolver = new RichSurfacePaletteResolver(_host);
            _navigationHooks = navigationHooks ?? ObservatoryNavigationHooks.Empty;
            _activeViewMode = ModernUiStateStore.NormalizeObservatoryViewMode(_host.ObservatoryViewMode);

            _host.ObservatorySettingsChanged += OnHostObservatorySettingsChanged;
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

        public IWorkerObservatoryFeed Feed => _observatoryCoordinator;
        public WorkerObservatoryCoordinator Coordinator => _observatoryCoordinator;
        public ActiveWorkersPanelModule LegacyWorkersModule => _legacyWorkersModule;
        public string ActiveViewMode => _activeViewMode;
        public ObservatoryNavigationHooks NavigationHooks => _navigationHooks;

        public void SetNavigationHooks(ObservatoryNavigationHooks? hooks)
        {
            _navigationHooks = hooks ?? ObservatoryNavigationHooks.Empty;
            for (int i = 0; i < _slotViews.Count; i++)
            {
                _slotViews[i].TileView.SetNavigationHooks(_navigationHooks);
            }
        }

        public void SetActiveViewMode(string mode, bool persist = true)
        {
            string normalized = ModernUiStateStore.NormalizeObservatoryViewMode(mode);
            _activeViewMode = normalized;
            if (persist)
            {
                _host.SetObservatoryViewMode(normalized, persist: true);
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
                DefaultWidth = Math.Max(1280, _descriptor.DefaultTearOffWidth),
                DefaultHeight = Math.Max(820, _descriptor.DefaultTearOffHeight),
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
            _host.ObservatorySettingsChanged -= OnHostObservatorySettingsChanged;
            _slotViews.Clear();
            _resolver.Dispose();
            if (_ownsCoordinator)
            {
                _observatoryCoordinator.Dispose();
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
            FeedVerbosity defaultVerbosity = _host.ObservatoryRawDetailsDefault
                ? FeedVerbosity.RawDetails
                : FeedVerbosity.Detailed;

            var tileView = new WorkerObservatoryView(
                _host,
                _resolver,
                _observatoryCoordinator,
                _stopSink,
                _navigationHooks,
                _host.ObservatoryRecentStripCollapsed,
                collapsed => _host.SetObservatoryRecentStripCollapsed(collapsed, persist: true),
                defaultVerbosity,
                confirmHalt: null,
                onDefaultVerbosityChanged: verbosity =>
                    _host.SetObservatoryRawDetailsDefault(verbosity == FeedVerbosity.RawDetails, persist: true));

            tileView.Loaded += (_, _) => _observatoryCoordinator.Start();

            (PqDataTableHost<PortfolioWorkerItem> workersHost, ListSpec<PortfolioWorkerItem> workersSpec) =
                _legacyWorkersModule.BuildWorkersTable(contextKey);
            KitList workersList = workersHost.CreateKitList(workersSpec, session);

            PqDataTableHost<PortfolioPassItem> passesHost =
                RecentPassesPanelModule.BuildPassesTableHost(_host, _actionCoordinator, contextKey);
            ListSpec<PortfolioPassItem> passesSpec = passesHost.BuildListSpec(
                ct => _actionCoordinator.DataService.GetRecentPassesAsync(30, ct),
                commands: RecentPassesPanelModule.BuildPassCommands(_actionCoordinator, codeChangesNavigator: _codeChangesNavigator),
                emptyText: "No pass history yet",
                emptyDetail: "Completed worker passes from runs.jsonl and runs-*.jsonl appear here.",
                filterText: p => $"{p.Repo}:{p.Id} {p.Outcome} {p.Agent} {p.Model} {p.StatusBefore} {p.StatusAfter}",
                rowTone: p => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatPassOutcome(p.Outcome, p.Moved).Tone),
                defaultCommand: "passes.open-spec");
            KitList passesList = passesHost.CreateKitList(passesSpec, session);

            var root = new Grid();
            root.Children.Add(tileView);
            root.Children.Add(workersList);
            root.Children.Add(passesList);

            var slot = new HostSlotViews(root, tileView, workersList, passesList);
            _slotViews.Add(slot);

            // The tiles follow the coordinator; the two tables have no feed and must be re-read.
            var tableTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(8) };
            tableTimer.Tick += (_, _) =>
            {
                if (!PQShell.Modern.Host.ShellActivity.OnScreen) return;

                if (workersList.IsVisible)
                {
                    _ = workersList.RefreshAsync();
                }
                else if (passesList.IsVisible)
                {
                    _ = passesList.RefreshAsync();
                }
            };
            root.Loaded += (_, _) => tableTimer.Start();
            root.Unloaded += (_, _) => tableTimer.Stop();
            ApplySlotVisibility(slot, refreshTable: true);
            return root;
        }

        private KitCommand[] BuildPageCommands()
        {
            var commands = new[]
            {
                new KitCommand("observatory.start-worker", "Start worker", ctx =>
                {
                    ObservatoryJumpResult result = _navigationHooks.StartWorker();
                    ctx.Session.Notify(result.Message, result.Handled ? Tone.Ok : Tone.Warning);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.play",
                    Place = CommandPlace.Bar,
                    Description = "Start one more portfolio worker ('pq start'); it takes the next free slot."
                },
                new KitCommand("observatory.start-project-worker", "Start for project", _ => Task.CompletedTask)
                {
                    Glyph = "action.play",
                    Place = CommandPlace.Bar,
                    Description = "Start a worker that prioritizes one project and takes work from the general queue when nothing there is ready, returning automatically when ready tickets appear ('pq start -Repo <key>'; add -StrictRepo for strict one-project mode).",
                    Submenu = BuildProjectWorkerCommands
                },
                new KitCommand("observatory.start-one-pass", "1 Pass", ctx =>
                {
                    ObservatoryJumpResult result = _navigationHooks.StartSinglePass();
                    ctx.Session.Notify(result.Message, result.Handled ? Tone.Ok : Tone.Warning);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.play",
                    Place = CommandPlace.Bar,
                    Description = "Run one ticket pass and stop ('pq start -MaxTickets 1')."
                },
                new KitCommand("observatory.start-drain", "Drain", ctx =>
                {
                    ObservatoryJumpResult result = _navigationHooks.StartDrain();
                    ctx.Session.Notify(result.Message, result.Handled ? Tone.Ok : Tone.Warning);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.play",
                    Place = CommandPlace.Bar,
                    Description = "Process every dispatchable ticket until the queue is empty ('pq start -Drain')."
                },
                new KitCommand("observatory.stop-all", "Stop all", ctx => StopAllAsync(ctx, "drain",
                    "Stop requested: each worker finishes its current ticket and takes no new one."))
                {
                    Glyph = "action.stop",
                    Place = CommandPlace.Bar,
                    Description = "Every worker finishes its current ticket and takes no new one ('pq stop -Level drain')."
                },
                new KitCommand("observatory.abort-all", "Abort all", ctx => StopAllAsync(ctx, "halt",
                    "Abort requested: every running pass is cut off now."))
                {
                    Glyph = "action.stop",
                    Place = CommandPlace.Bar,
                    Description = "Cut off every running pass now and stop all workers ('pq stop -Level halt').",
                    Confirm = _ => DashboardUiHelpers.BuildStopConfirmDialog(
                        "observatory.abort-all.confirm",
                        "Abort all workers",
                        "Abort every worker now? Each running pass is cut off without finishing.",
                        "halt",
                        destructive: true,
                        confirmCaption: "Abort all")
                },
                // The view switches share one menu: side by side they push Shell and help off a 1200 px window.
                new KitCommand("observatory.view", "View", _ => Task.CompletedTask)
                {
                    Glyph = "action.observatory-tiles",
                    Place = CommandPlace.Bar,
                    Description = "Choose the worker view and what it shows.",
                    Submenu = BuildViewCommands
                }
            };

            // A torn-off window's header does not pass through the shell's own wiring.
            return commands.Select(ModernShellWindow.OpenSubmenuOnClick).ToArray();
        }

        private async Task StopAllAsync(CommandContext ctx, string level, string requested)
        {
            PortfolioCliResult res = await _actionCoordinator.StopPortfolioAsync(level).ConfigureAwait(true);
            // 'pq stop' answers 3 when there is no worker to stop.
            string message = res.Success
                ? requested
                : res.ExitCode == 3
                    ? "No worker is running - nothing to stop."
                    : $"Stop request failed (exit {res.ExitCode}): {res.ErrorOutput}";
            ctx.Session.Notify(message, res.Success ? Tone.Ok : Tone.Warning);
        }

        private KitCommand[] BuildViewCommands()
        {
            return new[]
            {
                new KitCommand("observatory.view.tiles", "Live Observatory", _ =>
                {
                    SetActiveViewMode(ModernUiStateStore.ObservatoryViewTiles, persist: true);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.observatory-tiles",
                    Place = CommandPlace.Bar,
                    Checked = () => string.Equals(_activeViewMode, ModernUiStateStore.ObservatoryViewTiles, StringComparison.Ordinal),
                    Description = "Show the live multi-worker tile wall."
                },
                new KitCommand("observatory.view.workers", "Active Workers", _ =>
                {
                    SetActiveViewMode(ModernUiStateStore.ObservatoryViewWorkers, persist: true);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.workers",
                    Place = CommandPlace.Bar,
                    Checked = () => string.Equals(_activeViewMode, ModernUiStateStore.ObservatoryViewWorkers, StringComparison.Ordinal),
                    Description = "Switch to the Active Workers table view."
                },
                new KitCommand("observatory.view.recent-passes", "Recent Passes", _ =>
                {
                    SetActiveViewMode(ModernUiStateStore.ObservatoryViewRecentPasses, persist: true);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.telemetry",
                    Place = CommandPlace.Bar,
                    Checked = () => string.Equals(_activeViewMode, ModernUiStateStore.ObservatoryViewRecentPasses, StringComparison.Ordinal),
                    Description = "Switch to the Recent Passes table view."
                },
                new KitCommand("observatory.toggle-raw", "Raw details", _ =>
                {
                    _host.SetObservatoryRawDetailsDefault(!_host.ObservatoryRawDetailsDefault, persist: true);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.observatory-raw",
                    Place = CommandPlace.More,
                    Checked = () => _host.ObservatoryRawDetailsDefault,
                    LiveCaption = () => _host.ObservatoryRawDetailsDefault ? "Verbosity: Raw details" : "Verbosity: Detailed",
                    Description = "Toggle detailed activity lines versus raw record details."
                },
                new KitCommand("observatory.toggle-recent-strip", "Recently Finished", _ =>
                {
                    _host.SetObservatoryRecentStripCollapsed(!_host.ObservatoryRecentStripCollapsed, persist: true);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.observatory-strip",
                    Place = CommandPlace.More,
                    Checked = () => !_host.ObservatoryRecentStripCollapsed,
                    LiveCaption = () => _host.ObservatoryRecentStripCollapsed ? "Recently Finished: Show" : "Recently Finished: Hide",
                    Description = "Collapse or expand the 10-minute Recently Finished strip."
                }
            };
        }

        private KitCommand[] BuildProjectWorkerCommands()
        {
            // The file data service answers synchronously, so the menu can be built in place.
            return _actionCoordinator.DataService.GetRepositoriesAsync().GetAwaiter().GetResult()
                .Where(r => r.Enabled)
                .OrderByDescending(r => r.RunnableRows > 0 && !r.IsHeld)
                .ThenBy(r => r.Rank)
                .ThenBy(r => r.Key, StringComparer.OrdinalIgnoreCase)
                .Select(r => new KitCommand(
                    "observatory.start-project-worker." + r.Key,
                    r.IsHeld ? $"{r.Key} - on hold" : $"{r.Key} - {r.RunnableRows} ready",
                    ctx =>
                    {
                        ObservatoryJumpResult result = _navigationHooks.StartWorker(
                            new ObservatoryJumpTarget { Repo = r.Key });
                        ctx.Session.Notify(result.Message, result.Handled ? Tone.Ok : Tone.Warning);
                        return Task.CompletedTask;
                    }))
                .ToArray();
        }

        private StatusLine BuildTearOffStatusLine(PqKitHost host)
        {
            ObservatorySnapshot snap = _observatoryCoordinator.CurrentSnapshot;
            int active = snap.ActiveWorkers.Count;
            int quiet = snap.QuietWarningCount;
            int thrash = snap.ThrashDangerCount;

            Tone tone = thrash > 0
                ? Tone.Danger
                : (quiet > 0 ? Tone.Warning : (active > 0 ? Tone.Info : Tone.Neutral));

            string theme = host.IsHighContrast ? "High Contrast" : host.ThemeMode;
            string alerts = thrash > 0 || quiet > 0
                ? $" | Quiet: {quiet} | Thrash: {thrash}"
                : string.Empty;

            return new StatusLine
            {
                Tone = tone,
                Text = string.Format(
                    CultureInfo.InvariantCulture,
                    "{0} | Active: {1}{2} | Theme: {3} | Density: {4}",
                    Title,
                    active,
                    alerts,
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
            bool showTiles = string.Equals(_activeViewMode, ModernUiStateStore.ObservatoryViewTiles, StringComparison.Ordinal);
            bool showWorkers = string.Equals(_activeViewMode, ModernUiStateStore.ObservatoryViewWorkers, StringComparison.Ordinal);
            bool showPasses = string.Equals(_activeViewMode, ModernUiStateStore.ObservatoryViewRecentPasses, StringComparison.Ordinal);

            slot.TileView.Visibility = showTiles ? Visibility.Visible : Visibility.Collapsed;
            slot.WorkersList.Visibility = showWorkers ? Visibility.Visible : Visibility.Collapsed;
            slot.PassesList.Visibility = showPasses ? Visibility.Visible : Visibility.Collapsed;

            if (refreshTable && showWorkers)
            {
                _ = slot.WorkersList.RefreshAsync();
            }
            else if (refreshTable && showPasses)
            {
                _ = slot.PassesList.RefreshAsync();
            }
        }

        private void OnHostObservatorySettingsChanged(object? sender, EventArgs e)
        {
            _observatoryCoordinator.StallDetector.SetQuietThreshold(
                TimeSpan.FromSeconds(_host.ObservatoryQuietWarningSeconds));

            FeedVerbosity verbosity = _host.ObservatoryRawDetailsDefault
                ? FeedVerbosity.RawDetails
                : FeedVerbosity.Detailed;

            bool stripCollapsed = _host.ObservatoryRecentStripCollapsed;
            string nextMode = ModernUiStateStore.NormalizeObservatoryViewMode(_host.ObservatoryViewMode);
            bool modeChanged = !string.Equals(_activeViewMode, nextMode, StringComparison.Ordinal);
            _activeViewMode = nextMode;

            for (int i = 0; i < _slotViews.Count; i++)
            {
                HostSlotViews slot = _slotViews[i];
                void Sync()
                {
                    slot.TileView.SetDefaultVerbosity(verbosity);
                    slot.TileView.ViewController.RecentStrip.SetCollapsed(stripCollapsed);
                    if (modeChanged)
                    {
                        ApplySlotVisibility(slot, refreshTable: true);
                    }
                }
                if (slot.Root.Dispatcher.CheckAccess())
                {
                    Sync();
                }
                else
                {
                    slot.Root.Dispatcher.BeginInvoke(new Action(Sync));
                }
            }
        }
    }
}
