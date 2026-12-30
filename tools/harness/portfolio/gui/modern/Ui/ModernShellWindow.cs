using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using PQShell.Modern.CodeChanges;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Dialogs;
using PQShell.Modern.FlowBoard;
using PQShell.Modern.Health;
using PQShell.Modern.Host;
using PQShell.Modern.InboxQuiz;
using PQShell.Modern.Lab;
using PQShell.Modern.Modules;
using PQShell.Modern.Observatory;
using PQShell.Modern.Releases;
using PQShell.Modern.RemoteBridge;
using PQShell.Modern.State;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Telemetry;
using PQShell.Modern.Terminal;
using PQShell.Modern.Ui.Dashboard;
using PQShell.Modern.Ui.Panels;
using PQShell.Modern.Voice;
using PQShell.Modern.Workbench;
using Sza.UiKit.Lists;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Modular desktop shell coordinator using composition over <see cref="KitWindow"/> and
    /// <see cref="WindowSpec"/> (zero raw WPF controls or window subclassing).
    /// </summary>
    public sealed class ModernShellWindow : IDisposable
    {
        public const string MainWindowId = "pqshell-main";

        private readonly Dictionary<string, KitWindow> _tearOffWindows =
            new Dictionary<string, KitWindow>(StringComparer.Ordinal);
        private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<PageContent, object> s_wiredTearOffPages =
            new System.Runtime.CompilerServices.ConditionalWeakTable<PageContent, object>();
        private readonly DashboardActionCoordinator _coordinator;
        private readonly CommandLogConsoleHost _consoleHost;
        private readonly bool _ownsConsoleHost;
        private readonly IVoiceInputProvider _voiceProvider;
        private readonly bool _ownsVoiceProvider;
        private readonly ITicketVoiceNoteProvider _ticketVoiceNoteProvider;
        private readonly IModernRemarksVoiceService _remarksVoiceService;
        private readonly bool _ownsRemarksVoiceService;
        private readonly ISelectiveSessionLauncher _selectiveSessionLauncher;
        private readonly RemoteBridgeRuntime _remoteBridge;
        private readonly ExternalControlWindow _externalControlWindow;
        private readonly SessionSkillRemoteHookAdapter? _sessionSkillHooks;
        private SessionStateDetector? _subscribedStateDetector;
        private TerminalDeckRuntime? _subscribedDeckRuntime;
        private bool _mainCloseConfirmed;
        private IDisposable? _terminalMirrorSubscription;
        private KitWindow? _consoleWindow;
        private bool _disposed;
        private int _cachedRepoCount;
        private string _cachedProvidersSegment = "Providers: none";
        private IReadOnlyList<PortfolioWorkerItem> _cachedWorkers = Array.Empty<PortfolioWorkerItem>();
        private PortfolioStopState _cachedStopState = new PortfolioStopState();
        private readonly PanelFreshnessResult _panelFreshness;
        private bool _staleBuildWarned;

        public ModernShellWindow(
            PqKitHost host,
            IPortfolioDataService dataService,
            PqModuleRegistry registry)
        {
            Host = host ?? throw new ArgumentNullException(nameof(host));
            DataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            Registry = registry ?? throw new ArgumentNullException(nameof(registry));

            if (Registry.VoiceInputProvider != null)
            {
                _voiceProvider = Registry.VoiceInputProvider;
                _ownsVoiceProvider = false;
            }
            else
            {
                _voiceProvider = new DesktopVoiceInputProvider();
                _ownsVoiceProvider = true;
            }

            _ticketVoiceNoteProvider = Registry.TicketVoiceNoteProvider ?? new ModernTicketVoiceNoteProvider(_voiceProvider);
            if (Registry.RemarksVoiceService != null)
            {
                _remarksVoiceService = Registry.RemarksVoiceService;
                _ownsRemarksVoiceService = false;
            }
            else
            {
                _remarksVoiceService = new ModernRemarksVoiceService(_voiceProvider);
                _ownsRemarksVoiceService = true;
            }

            Registry.TerminalDeckModule?.RegisterVoiceInputProvider(_voiceProvider);
            if (Registry.TicketWorkbenchModule != null)
            {
                Registry.TicketWorkbenchModule.FocusWorkbenchRequested += OnWorkbenchFocusRequested;
            }
            if (Registry.CodeChangesModule != null)
            {
                Registry.CodeChangesModule.FocusCodeChangesRequested += OnCodeChangesFocusRequested;
            }

            if (Registry.ActionCoordinator != null && Registry.ConsoleHost != null)
            {
                _coordinator = Registry.ActionCoordinator;
                _consoleHost = Registry.ConsoleHost;
                _ownsConsoleHost = false;
            }
            else
            {
                var consoleController = Registry.ConsoleController ?? new CommandLogConsoleController(
                    () => (Host.ConsoleCollapsed, Host.ConsoleHeight),
                    (collapsed, height) =>
                    {
                        Host.SetConsoleCollapsed(collapsed, persist: false);
                        Host.SetConsoleHeight(height, persist: true);
                    });
                var steering = Registry.SteeringState ?? new DashboardSteeringState();
                _coordinator = new DashboardActionCoordinator(DataService, consoleController, steering);
                _consoleHost = new CommandLogConsoleHost(Host, consoleController, () => OpenConsoleWindow());
                _ownsConsoleHost = true;
            }

            _selectiveSessionLauncher = CreateSelectiveSessionLauncher();
            Registry.TicketWorkbenchModule?.SetSessionLauncher(_selectiveSessionLauncher);
            Registry.DependencyGraphModule?.SetSessionLauncher(_selectiveSessionLauncher);
            if (Registry.TicketFlowBoardModule != null)
            {
                Registry.TicketFlowBoardModule.SetSessionLauncher(_selectiveSessionLauncher);
                Registry.TicketFlowBoardModule.SetObservatoryOpener(new ShellWorkerObservatoryOpener(this));
                Registry.TicketFlowBoardModule.SnapshotUpdated += OnFlowBoardSnapshotUpdated;
            }

            Registry.WorkerObservatoryModule?.SetNavigationHooks(BuildObservatoryNavigationHooks());
            if (DataService is FilePortfolioDataService windowedService)
            {
                windowedService.TicketWindowLauncher = target => LaunchTicketWindow(windowedService, target);
            }
            Registry.HealthHubModule?.SetNavigationHooks(BuildHealthNavigationHooks());
            if (Registry.InboxQuizModule != null)
            {
                Registry.InboxQuizModule.SetHooks(BuildInboxQuizHooks());
                Registry.InboxQuizModule.SnapshotUpdated += OnInboxQuizSnapshotUpdated;
            }
            if (Registry.HealthHubFeed != null)
            {
                Registry.HealthHubFeed.SnapshotChanged += OnHealthHubSnapshotChanged;
            }
            try
            {
                _ = Registry.HealthHubModule?.Coordinator.RefreshIfChanged();
            }
            catch
            {
                // Startup badge read must never fail opening the shell on transient I/O errors.
            }
            if (Registry.LabManagerFeed != null)
            {
                Registry.LabManagerFeed.SnapshotUpdated += OnLabSnapshotUpdated;
            }
            try
            {
                _ = Registry.LabManagerModule?.Coordinator.RefreshIfChanged();
            }
            catch
            {
                // Startup passive lab badge read must never fail opening the shell or wake stages.
            }
            try
            {
                _panelFreshness = AboutDialogModel.EvaluatePanelFreshness();
            }
            catch
            {
                _panelFreshness = new PanelFreshnessResult();
            }

            Dialogs = new OperationalDialogCoordinator(Host, DataService, _voiceProvider);
            Registry.Register(new DelegatePqPanelModule(
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.Providers,
                    Title = "Providers",
                    IconId = "action.providers",
                    HelpTopicKey = OperationalDialogIds.HelpProviders,
                    SectionId = "operations",
                    SectionTitle = "Operations",
                    IdentityInk = "pq.workers",
                    Purpose = "Choose which providers may spend tokens and the order in which they take tickets.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 55
                },
                _ => Dialogs.CreateProvidersPage()), replace: true);
            HelpWindow = new ContextHelpWindow(Host);
            Host.HelpOpener = (topicId, anchor) => HelpWindow.TryShowTopic(topicId, anchor);
            Registry.DashboardModule?.SetShellHooks(BuildDashboardHooks());

            if (Registry.RemoteBridgeRuntime != null)
            {
                _remoteBridge = Registry.RemoteBridgeRuntime;
            }
            else
            {
                var triageAndReader = RemoteTriageAndReaderService.CreateDefault(
                    DataService.PortfolioRoot,
                    dataService: DataService,
                    scanner: Registry.InboxQuizModule?.Scanner,
                    decisionService: Registry.InboxQuizModule?.DecisionService);
                triageAndReader.MutationApplied += (_, _) =>
                {
                    _ = Registry.InboxQuizModule?.RefreshAsync(announceToast: false);
                };
                _remoteBridge = new RemoteBridgeRuntime(
                    DataService,
                    Registry.WorkerObservatoryFeed,
                    options: new RemoteBridgeRuntimeOptions
                    {
                        PortfolioRoot = DataService.PortfolioRoot,
                        DispatchOptions = new RemoteDispatchOptions
                        {
                            PortfolioRoot = DataService.PortfolioRoot,
                            TriageAndReader = triageAndReader,
                        },
                    });
            }
            if (Registry.TerminalRemoteMirrorSubscription == null)
            {
                _terminalMirrorSubscription = AttachTerminalSessionMirror(_remoteBridge.StreamAdapters.Terminal);
            }
            if (Registry.TerminalDeckModule != null)
            {
                _sessionSkillHooks = new SessionSkillRemoteHookAdapter(
                    Registry.TerminalDeckModule.SessionManager,
                    _remoteBridge.StreamAdapters.Terminal,
                    _remoteBridge.StreamHub,
                    DataService,
                    new SessionSkillRemoteHookOptions
                    {
                        PortfolioRoot = DataService.PortfolioRoot,
                        PqScriptPath = (DataService as FilePortfolioDataService)?.PqScriptPath,
                        RepoRootResolver = ResolveRepoRootForKey,
                        SkillsRoots = ResolveDefaultSkillsRoots(),
                        SessionLauncherAsync = async (startReq, ct) =>
                        {
                            TerminalSessionLaunchResult launched = await Registry.TerminalDeckModule
                                .LaunchSessionAsync(startReq, ct)
                                .ConfigureAwait(false);
                            return launched.Session;
                        },
                    });
                TerminalDeckRuntime deckRuntime = Registry.TerminalDeckModule.Runtime;
                deckRuntime.HostLaunchFallback += OnTerminalHostLaunchFallback;
                _subscribedDeckRuntime = deckRuntime;
                SessionStateDetector detector = deckRuntime.StateDetector;
                detector.StateChanged += OnTerminalBadgeStateChanged;
                _subscribedStateDetector = detector;
            }
            _remoteBridge.SetHighRiskHooks(new ShellRemoteHighRiskHooks(this));
            _remoteBridge.SetSessionLabHooks(new ShellRemoteSessionLabHooks(this));
            Registry.ReleaseCenterModule?.SetNavigationHooks(BuildReleaseCenterNavigationHooks());
            if (Registry.ReleaseCenterFeed != null)
            {
                Registry.ReleaseCenterFeed.SnapshotUpdated += OnReleaseCenterSnapshotUpdated;
            }
            try
            {
                _ = Registry.ReleaseCenterModule?.Coordinator.RefreshIfChanged();
            }
            catch
            {
                // Startup passive releases badge read must never fail opening the shell or probe stores.
            }
            _externalControlWindow = new ExternalControlWindow(Host, _remoteBridge.ViewModel);

            Host.ExternalControlEnabledReader = () => _remoteBridge.IsEnabled;
            Host.ExternalControlStatusReader = () => _remoteBridge.FormatShellStatusBadge();
            Host.ExternalControlToggleHandler = enabled => _remoteBridge.SetListeningFromSettings(enabled).Succeeded;
            Host.ExternalControlOpenHandler = focusT3 => OpenExternalControlWindow(focusT3: focusT3);
            _remoteBridge.StatusChanged += OnRemoteBridgeStatusChanged;

            Catalog = BuildCatalog();

            Dialogs.PortfolioMutated += (_, _) => _ = RefreshStatusSnapshotAsync();
            Host.ThemeChanged += OnHostStateChanged;
            Host.ScaleChanged += OnHostStateChanged;
        }

        public PqKitHost Host { get; }
        public IPortfolioDataService DataService { get; }
        public PqModuleRegistry Registry { get; }
        public DashboardActionCoordinator ActionCoordinator => _coordinator;
        public CommandLogConsoleHost ConsoleHost => _consoleHost;
        public OperationalDialogCoordinator Dialogs { get; }
        public ContextHelpWindow HelpWindow { get; }
        public TerminalDeckModule? TerminalDeckModule => Registry.TerminalDeckModule;
        public TerminalSessionManager? TerminalSessionManager => Registry.TerminalSessionManager;
        public ITerminalSurfaceHost? TerminalSurfaceHost => Registry.TerminalDeckModule?.SurfaceAdapter;
        public WorkerDeckLaunchPolicy? WorkerLaunchPolicy => Registry.WorkerLaunchPolicy;
        public WorkerObservatoryPanelModule? WorkerObservatoryModule => Registry.WorkerObservatoryModule;
        public IWorkerObservatoryFeed? WorkerObservatoryFeed => Registry.WorkerObservatoryFeed;
        public HealthHubPanelModule? HealthHubModule => Registry.HealthHubModule;
        public IHealthHubFeed? HealthHubFeed => Registry.HealthHubFeed;
        public LabManagerPanelModule? LabManagerModule => Registry.LabManagerModule;
        public ILabManagerFeed? LabManagerFeed => Registry.LabManagerFeed;
        public CodeChangesPanelModule? CodeChangesModule => Registry.CodeChangesModule;
        public ICodeChangesFeed? CodeChangesFeed => Registry.CodeChangesFeed;
        public ReleaseCommandCenterPanelModule? ReleaseCenterModule => Registry.ReleaseCenterModule;
        public IReleaseCommandCenterFeed? ReleaseCenterFeed => Registry.ReleaseCenterFeed;
        public TelemetryObservabilityPanelModule? TelemetryModule => Registry.TelemetryModule;
        public TicketWorkbenchModule? TicketWorkbenchModule => Registry.TicketWorkbenchModule;
        public TicketFlowBoardPanelModule? TicketFlowBoardModule => Registry.TicketFlowBoardModule;
        public DependencyGraphModule? DependencyGraphModule => Registry.DependencyGraphModule;
        public InboxQuizPanelModule? InboxQuizModule => Registry.InboxQuizModule;
        public InboxWorkbenchSnapshot? GetCurrentInboxSnapshot() => Registry.InboxQuizModule?.GetCurrentSnapshot();
        public InboxSummarySnapshot GetInboxSummary()
        {
            InboxQuizPanelModule? module = Registry.InboxQuizModule;
            if (module == null)
            {
                return InboxSummarySnapshot.Empty;
            }
            return InboxSummarySnapshot.FromSnapshot(
                module.GetCurrentSnapshot(),
                module.ActiveViewMode,
                module.WorkbenchController.ActiveTab);
        }
        public IVoiceInputProvider VoiceInputProvider => _voiceProvider;
        public ITicketVoiceNoteProvider TicketVoiceNoteProvider => _ticketVoiceNoteProvider;
        public IModernRemarksVoiceService RemarksVoiceService => _remarksVoiceService;
        public RemoteBridgeRuntime RemoteBridge => _remoteBridge;
        public ExternalControlWindow ExternalControl => _externalControlWindow;
        public Func<Task>? DictationHotkeyHandler { get; set; }
        public Func<HealthNightlyCheckRequest, HealthHookResult>? NightlyCheckLauncherHandler { get; set; }
        public KitCatalog Catalog { get; private set; }
        public KitWindow? MainWindow { get; private set; }

        /// <summary>
        /// Attaches an in-process <see cref="ITerminalSessionMirror"/> to every session in the
        /// embedded Session Deck for future remote mirroring (CANONR-0943/CANONR-0946) without
        /// opening any listening network port (invariant 11).
        /// </summary>
        public IDisposable? AttachTerminalSessionMirror(ITerminalSessionMirror mirror)
        {
            return Registry.TerminalDeckModule?.AttachRemoteMirror(mirror);
        }

        /// <summary>
        /// Attaches an in-process <see cref="ITerminalSessionMirror"/> to a specific Session Deck
        /// session without opening any listening network port (invariant 11).
        /// </summary>
        public IDisposable? AttachTerminalSessionMirror(string sessionId, ITerminalSessionMirror mirror)
        {
            return Registry.TerminalDeckModule?.AttachSessionMirror(sessionId, mirror);
        }

        private IReadOnlyList<string>? ResolveDefaultSkillsRoots()
        {
            string? pqPath = (DataService as FilePortfolioDataService)?.PqScriptPath;
            if (string.IsNullOrWhiteSpace(pqPath))
            {
                return null;
            }
            try
            {
                string? pqDir = Path.GetDirectoryName(pqPath);
                if (string.IsNullOrWhiteSpace(pqDir))
                {
                    return null;
                }
                string candidate = Path.GetFullPath(Path.Combine(pqDir, "..", "..", "..", "skills"));
                if (Directory.Exists(candidate))
                {
                    return new[] { candidate };
                }
            }
            catch
            {
            }
            return null;
        }

        private void OnTerminalBadgeStateChanged(object? sender, SessionBadgeStateChangedEventArgs e)
        {
            if (_disposed || e == null)
            {
                return;
            }
            _sessionSkillHooks?.MirrorWaitingState(
                e.SessionId,
                e.CurrentState == TerminalBadgeState.WaitingForInput,
                e.Snapshot?.Reason,
                e.Snapshot != null ? e.Snapshot.LifecycleState.ToString().ToLowerInvariant() : null,
                e.Snapshot?.ExitCode);
        }

        private ISelectiveSessionLauncher CreateSelectiveSessionLauncher()
        {
            return new SelectiveSessionLauncher(
                deckRoute: req =>
                {
                    if (Registry.TerminalDeckModule == null)
                    {
                        return null;
                    }
                    try
                    {
                        string workDir = !string.IsNullOrWhiteSpace(req.WorkingDirectory)
                            ? req.WorkingDirectory
                            : (ResolveRepoRootForKey(req.RepoKey) ?? DataService.PortfolioRoot);
                        var env = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
                        {
                            ["SZA_TICKET_TARGET"] = req.Target,
                            ["SZA_TICKET_SPEC"] = req.SpecPath
                        };
                        var startReq = new TerminalSessionStartRequest
                        {
                            ProjectKey = string.IsNullOrWhiteSpace(req.RepoKey) ? "portfolio" : req.RepoKey.Trim(),
                            SessionType = TerminalSessionType.Agent,
                            Title = "Session - " + req.Target,
                            WorkingDirectory = workDir,
                            Command = "pwsh -NoLogo -NoProfile -NoExit -Command \"Write-Host ('Selective session for ' + $env:SZA_TICKET_TARGET) -ForegroundColor Cyan\"",
                            EnvironmentVariables = env
                        };
                        TerminalSession session = LaunchDeckSession(startReq).Session;
                        Registry.TerminalDeckModule.DeckController.ActivateTab(session.SessionId);
                        NavigateToModule(PqSurfaceIds.TerminalDeck);
                        return new SelectiveSessionLaunchResult
                        {
                            Launched = true,
                            Message = $"Opened selective session for {req.Target} in Session Deck."
                        };
                    }
                    catch (Exception ex)
                    {
                        _coordinator.Console.Append($"Session Deck selective launch failed: {ex.Message}", CommandLogTone.Warning);
                        return null;
                    }
                },
                external: Registry.TerminalDeckModule?.Runtime.ExternalLauncher);
        }

        private InboxQuizHooks BuildInboxQuizHooks()
        {
            var aiQuizEscalator = new InboxAiQuizEscalator(
                deckLauncher: plan =>
                {
                    if (Registry.TerminalDeckModule == null)
                    {
                        return InboxAiQuizEscalationResult.Failed("Session Deck is not registered.");
                    }

                    var startReq = new TerminalSessionStartRequest
                    {
                        ProjectKey = plan.ProjectKey,
                        SessionType = TerminalSessionType.Agent,
                        Title = plan.Title,
                        WorkingDirectory = plan.WorkingDirectory,
                        Command = plan.ShellCommand,
                        Prompt = plan.SlashCommand,
                        EnvironmentVariables = new Dictionary<string, string>(plan.EnvironmentVariables, StringComparer.OrdinalIgnoreCase)
                    };

                    TerminalSession session = LaunchDeckSession(startReq).Session;
                    Registry.TerminalDeckModule.DeckController.ActivateTab(session.SessionId);
                    NavigateToModule(PqSurfaceIds.TerminalDeck);
                    return InboxAiQuizEscalationResult.Succeeded(
                        $"Opened AI Quiz session ({plan.SlashCommand}) in Session Deck.",
                        session.SessionId,
                        usedFallback: false);
                },
                externalFallbackLauncher: plan =>
                {
                    ExternalTerminalLauncher external = Registry.TerminalDeckModule?.Runtime.ExternalLauncher
                        ?? new ExternalTerminalLauncher();
                    ExternalTerminalLaunchResult res = external.PopOut(new ExternalTerminalPopOutRequest
                    {
                        WorkingDirectory = plan.WorkingDirectory,
                        Title = plan.Title,
                        ProjectKey = plan.ProjectKey,
                        SessionType = TerminalSessionType.Agent,
                        SessionCommand = plan.SlashCommand,
                        ExecuteCommand = false,
                        KeepOpenAfterCommand = true,
                        EnvironmentVariables = plan.EnvironmentVariables
                    });
                    return res.Launched
                        ? InboxAiQuizEscalationResult.Succeeded(
                            $"Opened AI Quiz session ({plan.SlashCommand}) in external terminal.",
                            plan.Target,
                            usedFallback: true)
                        : InboxAiQuizEscalationResult.Failed(res.Error ?? "Could not open an external terminal.");
                },
                repoPathResolver: ResolveRepoRootForKey,
                fallbackWorkingDirectory: DataService.PortfolioRoot);

            var workbenchOpener = new InboxTicketWorkbenchOpenerAdapter(
                primaryOpener: (repo, id, specPath) =>
                {
                    foreach (IPqPanelModule module in Registry.Modules)
                    {
                        if (module is ITicketWorkbenchOpener opener
                            && opener.OpenTicket(repo, id, specPath))
                        {
                            NavigateToModule(module.Id);
                            return true;
                        }
                    }
                    return false;
                },
                specPathResolver: (repo, id) => DataService.FindTicketSpecPath(repo, id),
                fallbackOpenFile: path => PqShellLauncher.OpenFile(path, _coordinator.Console));

            var buildLauncher = new InboxBuildLauncher(
                ResolveRepoRootForKey,
                path => PqShellLauncher.OpenFile(path, _coordinator.Console),
                path => PqShellLauncher.OpenFolder(path, _coordinator.Console));

            return new InboxQuizHooks
            {
                AiQuizEscalator = aiQuizEscalator,
                TicketWorkbenchOpener = workbenchOpener,
                SelectiveSessionLauncher = _selectiveSessionLauncher,
                BuildLauncher = buildLauncher,
                VoiceInputProvider = _voiceProvider,
                CopyTextHandler = text =>
                {
                    if (string.IsNullOrEmpty(text))
                    {
                        return;
                    }
                    try
                    {
                        void Copy() => Clipboard.SetText(text);
                        if (MainWindow != null && !MainWindow.Dispatcher.CheckAccess())
                        {
                            _ = MainWindow.Dispatcher.BeginInvoke(new Action(Copy));
                        }
                        else
                        {
                            Copy();
                        }
                    }
                    catch
                    {
                        // Clipboard access is best-effort when running headless or locked.
                    }
                }
            };
        }

        private string? ResolveRepoRootForKey(string repoKey)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return null;
            }
            try
            {
                string? queuePath = DataService.GetProjectTicketQueuePath(repoKey.Trim());
                if (string.IsNullOrWhiteSpace(queuePath))
                {
                    return null;
                }
                string? planDir = Path.GetDirectoryName(queuePath);
                return !string.IsNullOrWhiteSpace(planDir) ? Path.GetDirectoryName(planDir) : null;
            }
            catch
            {
                return null;
            }
        }

        private void OnInboxQuizSnapshotUpdated(object? sender, InboxWorkbenchSnapshot snapshot)
        {
            _ = snapshot;
            Action refresh = () =>
            {
                MainWindow?.RefreshStatus();
                if (_tearOffWindows.TryGetValue(PqSurfaceIds.InboxQuiz, out KitWindow? tearOff))
                {
                    tearOff.RefreshStatus();
                }
            };
            if (MainWindow != null && !MainWindow.Dispatcher.CheckAccess())
            {
                _ = MainWindow.Dispatcher.BeginInvoke(refresh);
                return;
            }
            refresh();
        }

        private void OnFlowBoardSnapshotUpdated(object? sender, TicketFlowBoardSnapshot snapshot)
        {
            _ = snapshot;
            Action refresh = () =>
            {
                MainWindow?.RefreshStatus();
                if (_tearOffWindows.TryGetValue(PqSurfaceIds.TicketFlowBoard, out KitWindow? tearOff))
                {
                    tearOff.RefreshStatus();
                }
            };
            if (MainWindow != null && !MainWindow.Dispatcher.CheckAccess())
            {
                _ = MainWindow.Dispatcher.BeginInvoke(refresh);
                return;
            }
            refresh();
        }

        private sealed class ShellWorkerObservatoryOpener : IWorkerObservatoryOpener
        {
            private readonly ModernShellWindow _shell;

            public ShellWorkerObservatoryOpener(ModernShellWindow shell)
            {
                _shell = shell;
            }

            public bool OpenWorker(int slot, string? repoKey = null, string? ticketId = null)
            {
                _ = slot;
                if (!_shell.Registry.Contains(PqSurfaceIds.WorkerObservatory))
                {
                    return false;
                }
                if (!string.IsNullOrWhiteSpace(repoKey) && !string.IsNullOrWhiteSpace(ticketId))
                {
                    _shell._coordinator.Steering.SelectTicket(repoKey, ticketId);
                }
                else if (!string.IsNullOrWhiteSpace(repoKey))
                {
                    _shell._coordinator.Steering.SelectProject(repoKey);
                }
                _shell.Registry.WorkerObservatoryModule?.SetActiveViewMode(ModernUiStateStore.ObservatoryViewTiles, persist: false);
                if (_shell._tearOffWindows.TryGetValue(PqSurfaceIds.WorkerObservatory, out KitWindow? tearOff))
                {
                    tearOff.Activate();
                }
                else
                {
                    _shell.NavigateToModule(PqSurfaceIds.WorkerObservatory);
                    _shell.MainWindow?.Activate();
                }
                return true;
            }
        }

        private ReleaseCenterNavigationHooks BuildReleaseCenterNavigationHooks()
        {
            return new ReleaseCenterNavigationHooks
            {
                OpenGuidedReleaseSessionHandler = (request, ct) =>
                {
                    if (ct.IsCancellationRequested)
                    {
                        return Task.FromResult(ReleaseHookResult.Unavailable("Guided release session launch was cancelled."));
                    }
                    if (Registry.TerminalDeckModule == null)
                    {
                        return Task.FromResult(ReleaseHookResult.Unavailable("Session Deck is not registered."));
                    }

                    string workDir = !string.IsNullOrWhiteSpace(request.RepoPath)
                        ? request.RepoPath
                        : (ResolveRepoRootForKey(request.ProjectKey) ?? DataService.PortfolioRoot);
                    var env = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
                    {
                        ["SZA_RELEASE_PROJECT"] = request.ProjectKey,
                        ["SZA_RELEASE_VERSION"] = request.Version,
                        ["SZA_RELEASE_PREFLIGHT"] = request.PreflightVerdict,
                        ["SZA_RELEASE_GO_PROMPT"] = request.Prompt
                    };
                    var startReq = new TerminalSessionStartRequest
                    {
                        ProjectKey = request.ProjectKey,
                        SessionType = TerminalSessionType.Agent,
                        Title = string.IsNullOrWhiteSpace(request.Title)
                            ? $"Guided Release - {request.ProjectKey} {request.Version}"
                            : request.Title,
                        WorkingDirectory = workDir,
                        Command = "pwsh -NoLogo -NoProfile -NoExit -Command \"Write-Host ('GUIDED RELEASE: ' + $env:SZA_RELEASE_PROJECT + ' ' + $env:SZA_RELEASE_VERSION + ' (preflight ' + $env:SZA_RELEASE_PREFLIGHT + ')') -ForegroundColor Yellow; Write-Host $env:SZA_RELEASE_GO_PROMPT\"",
                        Prompt = request.Prompt,
                        EnvironmentVariables = env
                    };

                    TerminalSession session = LaunchDeckSession(startReq).Session;
                    Registry.TerminalDeckModule.DeckController.ActivateTab(session.SessionId);
                    NavigateToModule(PqSurfaceIds.TerminalDeck);
                    return Task.FromResult(ReleaseHookResult.Success(
                        $"Opened guided release session for {request.ProjectKey} {request.Version} in Session Deck."));
                },
                FallbackOpenGuidedReleaseSessionHandler = async (request, ct) =>
                {
                    _coordinator.Console.Append(
                        $"Guided release prompt ({request.ProjectKey} {request.Version}):{Environment.NewLine}{request.Prompt}",
                        CommandLogTone.Info);
                    string workDir = !string.IsNullOrWhiteSpace(request.RepoPath)
                        ? request.RepoPath
                        : (ResolveRepoRootForKey(request.ProjectKey) ?? DataService.PortfolioRoot);
                    SelectiveSessionLaunchResult launched = await _selectiveSessionLauncher.LaunchAsync(
                        new SelectiveSessionRequest
                        {
                            RepoKey = request.ProjectKey,
                            TicketId = request.Version,
                            Target = $"{request.ProjectKey}:{request.Version}",
                            WorkingDirectory = workDir
                        },
                        ct).ConfigureAwait(false);
                    return launched.Launched
                        ? ReleaseHookResult.Fallback(launched.Message)
                        : ReleaseHookResult.Unavailable(launched.Message);
                },
                OpenTicketWorkbenchHandler = target =>
                {
                    foreach (IPqPanelModule module in Registry.Modules)
                    {
                        if (module is ITicketWorkbenchOpener opener
                            && opener.OpenTicket(target.RepoKey, target.TicketId, string.IsNullOrWhiteSpace(target.SpecPath) ? null : target.SpecPath))
                        {
                            NavigateToModule(module.Id);
                            return ReleaseHookResult.Success($"Opened {target.TargetKey} in {module.Title}.");
                        }
                    }
                    return ReleaseHookResult.Unavailable("Ticket Workbench is not registered.");
                },
                FallbackOpenSpecHandler = target =>
                {
                    string? path = !string.IsNullOrWhiteSpace(target.SpecPath)
                        ? target.SpecPath
                        : DataService.FindTicketSpecPath(target.RepoKey, target.TicketId);
                    if (string.IsNullOrWhiteSpace(path))
                    {
                        _coordinator.Console.Append($"No spec file found for {target.TargetKey}.", CommandLogTone.Warning);
                        return ReleaseHookResult.Unavailable($"No spec file found for {target.TargetKey}.");
                    }
                    PqShellLauncher.OpenFile(path, _coordinator.Console);
                    return ReleaseHookResult.Fallback($"Opened spec file for {target.TargetKey}.");
                },
                OpenReleaseNotesHandler = target =>
                {
                    string? path = !string.IsNullOrWhiteSpace(target.FilePath) ? target.FilePath : null;
                    if (string.IsNullOrWhiteSpace(path) && !string.IsNullOrWhiteSpace(target.RepoPath))
                    {
                        string candidate = Path.Combine(target.RepoPath, "docs", "releases", "RELEASES.md");
                        if (File.Exists(candidate))
                        {
                            path = candidate;
                        }
                    }
                    if (string.IsNullOrWhiteSpace(path))
                    {
                        path = DataService.GetProjectReleaseNotesPath(new PortfolioReleaseRepoItem
                        {
                            Key = target.RepoKey,
                            Path = target.RepoPath
                        });
                    }
                    if (string.IsNullOrWhiteSpace(path))
                    {
                        return ReleaseHookResult.Unavailable($"No RELEASES.md found for '{target.RepoKey}'.");
                    }
                    PqShellLauncher.OpenFile(path, _coordinator.Console);
                    return ReleaseHookResult.Success($"Opened RELEASES.md for {target.RepoKey}.");
                },
                NotifyAndroidDeliveryHandler = delivery =>
                {
                    bool connected = _remoteBridge.IsListening
                        || _remoteBridge.ActiveConnectionCount > 0
                        || _remoteBridge.ActiveStreamCount > 0;
                    if (!connected)
                    {
                        return ReleaseHookResult.Unavailable("RemoteBridge is offline; Android companion was not notified.");
                    }

                    string? debugApkPath = delivery.Artifacts.FirstOrDefault(
                        a => RemoteBuildProgressTracker.IsDebugApkName(Path.GetFileName(a)));
                    if (!string.IsNullOrWhiteSpace(debugApkPath))
                    {
                        string buildId = _remoteBridge.StreamAdapters.Builds.NewBuildId();
                        _ = _remoteBridge.StreamAdapters.Builds.Report(buildId, delivery.ProjectKey, RemoteBuildProgressTracker.StageQueued, delivery.Version);
                        _ = _remoteBridge.StreamAdapters.Builds.Report(buildId, delivery.ProjectKey, RemoteBuildProgressTracker.StageDelivering, delivery.Version);
                        _ = _remoteBridge.StreamAdapters.Builds.Report(buildId, delivery.ProjectKey, RemoteBuildProgressTracker.StageReady, delivery.Version, debugApkPath);
                    }

                    var alertPayload = new
                    {
                        project = delivery.ProjectKey,
                        version = delivery.Version,
                        deliveredAtUtc = delivery.DeliveredAtUtc,
                        artifacts = delivery.ArtifactNames,
                        sha256ByArtifact = delivery.Sha256ByArtifact
                    };
                    _remoteBridge.StreamHub.Publish(
                        RemoteStreamTopics.Alerts,
                        "alerts.build-delivered",
                        JsonSerializer.Serialize(alertPayload, RemoteJson.Options),
                        delivery.ProjectKey,
                        delivery.Version);

                    return ReleaseHookResult.Success($"Notified connected Android companion for {delivery.ProjectKey} {delivery.Version}.");
                }
            };
        }

        private HealthNavigationHooks BuildHealthNavigationHooks()
        {
            return new HealthNavigationHooks
            {
                OpenTicketHandler = target =>
                {
                    foreach (IPqPanelModule module in Registry.Modules)
                    {
                        if (module is ITicketWorkbenchOpener opener
                            && opener.OpenTicket(target.RepoKey, target.TicketId, string.IsNullOrWhiteSpace(target.SpecPath) ? null : target.SpecPath))
                        {
                            NavigateToModule(module.Id);
                            return HealthHookResult.Success($"Opened {target.TargetKey} in {module.Title}.");
                        }
                    }
                    return HealthHookResult.Unavailable("Ticket Workbench is not registered.");
                },
                FallbackOpenSpecHandler = target =>
                {
                    string? path = !string.IsNullOrWhiteSpace(target.SpecPath)
                        ? target.SpecPath
                        : DataService.FindTicketSpecPath(target.RepoKey, target.TicketId);
                    if (string.IsNullOrWhiteSpace(path))
                    {
                        _coordinator.Console.Append($"No spec file found for {target.TargetKey}.", CommandLogTone.Warning);
                        return HealthHookResult.Unavailable($"No spec file found for {target.TargetKey}.");
                    }
                    PqShellLauncher.OpenFile(path, _coordinator.Console);
                    return HealthHookResult.Fallback($"Opened spec file for {target.TargetKey}.");
                },
                OpenDraftSpecDialogHandler = request =>
                {
                    void OpenDialog() => Dialogs.OpenNewSpec(request);
                    if (MainWindow != null && !MainWindow.Dispatcher.CheckAccess())
                    {
                        _ = MainWindow.Dispatcher.BeginInvoke(new Action(OpenDialog));
                    }
                    else
                    {
                        OpenDialog();
                    }
                    return HealthHookResult.Success($"Opened New Specification prefilled for {request.ProjectKey}.");
                },
                LaunchAiSessionHandler = request =>
                {
                    if (Registry.TerminalDeckModule == null)
                    {
                        return HealthHookResult.Unavailable("Session Deck is not registered.");
                    }

                    string workDir = !string.IsNullOrWhiteSpace(request.WorkingDirectory)
                        ? request.WorkingDirectory
                        : DataService.PortfolioRoot;
                    string projectKey = string.IsNullOrWhiteSpace(request.RepoKey) ? "portfolio" : request.RepoKey.Trim();
                    string title = string.IsNullOrWhiteSpace(request.Title)
                        ? (request.Kind == HealthAiSessionKind.DraftPublicReply ? "Draft Reply (no auto-post)" : $"Fix {projectKey}")
                        : request.Title.Trim();

                    var env = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
                    {
                        ["SZA_HEALTH_DRAFT_PROMPT"] = request.Prompt
                    };
                    string notice = request.Kind == HealthAiSessionKind.DraftPublicReply
                        ? "Write-Host 'DRAFT ONLY: Review and post any public reply manually.' -ForegroundColor Yellow; "
                        : string.Empty;
                    var startReq = new TerminalSessionStartRequest
                    {
                        ProjectKey = projectKey,
                        SessionType = TerminalSessionType.Agent,
                        Title = title,
                        WorkingDirectory = workDir,
                        Command = "pwsh -NoLogo -NoProfile -NoExit -Command \"" + notice + "Write-Host $env:SZA_HEALTH_DRAFT_PROMPT\"",
                        Prompt = request.Prompt,
                        EnvironmentVariables = env
                    };

                    try
                    {
                        TerminalSession session = LaunchDeckSession(startReq).Session;
                        Registry.TerminalDeckModule.DeckController.ActivateTab(session.SessionId);
                        NavigateToModule(PqSurfaceIds.TerminalDeck);
                        return HealthHookResult.Success($"Opened draft AI session '{title}' in Session Deck.");
                    }
                    catch (Exception ex)
                    {
                        _coordinator.Console.Append($"Session Deck draft launch failed: {ex.Message}", CommandLogTone.Warning);
                        return HealthHookResult.Unavailable(ex.Message);
                    }
                },
                FallbackLaunchAiSessionHandler = request =>
                {
                    _coordinator.Console.Append($"AI session draft ({request.Title}):{Environment.NewLine}{request.Prompt}", CommandLogTone.Info);
                    try
                    {
                        void Copy() => Clipboard.SetText(request.Prompt);
                        if (MainWindow != null && !MainWindow.Dispatcher.CheckAccess())
                        {
                            _ = MainWindow.Dispatcher.BeginInvoke(new Action(Copy));
                        }
                        else
                        {
                            Copy();
                        }
                    }
                    catch
                    {
                        // Clipboard copy is best-effort when Session Deck is unavailable.
                    }
                    return HealthHookResult.Fallback("Draft prompt logged to Command Log console.");
                },
                TriggerNightlyCheckHandler = request =>
                {
                    if (NightlyCheckLauncherHandler != null)
                    {
                        return NightlyCheckLauncherHandler(request);
                    }
                    return HealthHookResult.Unavailable("Build Launcher nightly hook is not attached.");
                },
                FallbackTriggerNightlyCheckHandler = request =>
                {
                    if (!string.IsNullOrWhiteSpace(request.RepoKey))
                    {
                        _coordinator.Steering.SelectProject(request.RepoKey);
                        if (Registry.Contains(PqSurfaceIds.ProjectWorkspace))
                        {
                            NavigateToModule(PqSurfaceIds.ProjectWorkspace);
                        }
                    }
                    _coordinator.Console.Append($"Nightly check requested for {request.RepoKey} ({request.RepoPath}).", CommandLogTone.Info);
                    return HealthHookResult.Fallback($"Selected {request.RepoKey} in Project Workspace for nightly check.");
                },
                UseDefaultShellUrlOpener = true
            };
        }

        private DashboardShellHooks BuildDashboardHooks()
        {
            void ShowInMainWindow(string moduleId)
            {
                NavigateToModule(moduleId);
                MainWindow?.Activate();
            }

            void OpenObservatoryWindow(string viewMode)
            {
                Registry.WorkerObservatoryModule?.SetActiveViewMode(viewMode);
                OpenTearOffWindow(PqSurfaceIds.WorkerObservatory);
            }

            return new DashboardShellHooks
            {
                Workers = BuildObservatoryNavigationHooks(),
                OpenModule = ShowInMainWindow,
                OpenModuleWindow = moduleId => OpenTearOffWindow(moduleId),
                OpenQuestions = () =>
                {
                    Registry.InboxQuizModule?.SetActiveViewMode(ModernUiStateStore.InboxQuizViewWorkbench);
                    ShowInMainWindow(PqSurfaceIds.InboxQuiz);
                },
                OpenQueueWindow = () =>
                {
                    Registry.InboxQuizModule?.SetActiveViewMode(ModernUiStateStore.InboxQuizViewPortfolioQueue);
                    OpenTearOffWindow(PqSurfaceIds.InboxQuiz);
                },
                OpenWorkersWindow = () => OpenObservatoryWindow(ModernUiStateStore.ObservatoryViewWorkers),
                OpenPassesWindow = () => OpenObservatoryWindow(ModernUiStateStore.ObservatoryViewRecentPasses),
                OpenConsoleWindow = () => OpenConsoleWindow(),
                OpenNewSpec = () => Dialogs.OpenNewSpec(),
                DictateAsync = TriggerDictationHotkeyAsync,
                OpenReport = kind => Dialogs.OpenReport(kind),
                ExportChartsAsync = Registry.TelemetryModule == null ? null : () => Registry.TelemetryModule.Coordinator.ExportWebReportAsync(),
                ExportStatsAsync = Registry.TelemetryModule == null ? null : () => Registry.TelemetryModule.Coordinator.ExportProjectStatsReportAsync(),
                OpenProviders = () => Dialogs.OpenProviders(),
                OpenProviderLimits = () => Dialogs.OpenProviderLimits(),
                OpenGradeRoutes = () => Dialogs.OpenProviderRoutes(),
                OpenRegisterProject = () => Dialogs.OpenRegisterProject(),
                OpenDoctor = () => Dialogs.OpenDoctor(),
                OpenGuide = () => Host.OpenHelp("module." + PqSurfaceIds.Dashboard, string.Empty),
                OpenAbout = () => Dialogs.OpenAbout(),
                CycleTheme = () => CycleTheme(),
                StatusLine = BuildStatusLine,
                RefreshStatus = () => _ = RefreshStatusSnapshotAsync()
            };
        }

        private ObservatoryNavigationHooks BuildObservatoryNavigationHooks()
        {
            return new ObservatoryNavigationHooks
            {
                OpenTicketWorkbenchHandler = target =>
                {
                    foreach (IPqPanelModule module in Registry.Modules)
                    {
                        if (module is ITicketWorkbenchOpener opener
                            && opener.OpenTicket(target.Repo, target.TicketId, string.IsNullOrWhiteSpace(target.SpecPath) ? null : target.SpecPath))
                        {
                            NavigateToModule(module.Id);
                            return ObservatoryJumpResult.Success($"Opened {target.TargetKey} in {module.Title}.");
                        }
                    }
                    return ObservatoryJumpResult.Unavailable("Ticket Workbench is not registered.");
                },
                FallbackOpenSpecHandler = target =>
                {
                    string? path = !string.IsNullOrWhiteSpace(target.SpecPath)
                        ? target.SpecPath
                        : DataService.FindTicketSpecPath(target.Repo, target.TicketId);
                    if (string.IsNullOrWhiteSpace(path))
                    {
                        _coordinator.Console.Append($"No spec file found for {target.TargetKey}.", CommandLogTone.Warning);
                        return ObservatoryJumpResult.Unavailable($"No spec file found for {target.TargetKey}.");
                    }
                    PqShellLauncher.OpenFile(path, _coordinator.Console);
                    return ObservatoryJumpResult.Fallback($"Opened spec file for {target.TargetKey}.");
                },
                OpenCodeChangesDiffHandler = target =>
                {
                    if (!Registry.Contains(PqSurfaceIds.CodeChanges))
                    {
                        return ObservatoryJumpResult.Unavailable("Code Changes module is not registered.");
                    }
                    if (!string.IsNullOrWhiteSpace(target.Repo) && !string.IsNullOrWhiteSpace(target.TicketId))
                    {
                        _coordinator.Steering.SelectTicket(target.Repo, target.TicketId);
                    }
                    else if (!string.IsNullOrWhiteSpace(target.Repo))
                    {
                        _coordinator.Steering.SelectProject(target.Repo);
                    }

                    if (Registry.CodeChangesModule != null)
                    {
                        if (!string.IsNullOrWhiteSpace(target.TicketId))
                        {
                            FinishedWorkerSummary? matchedPass = Registry.WorkerObservatoryFeed?.CurrentSnapshot.RecentlyFinished
                                .FirstOrDefault(p =>
                                    string.Equals(p.Repo, target.Repo, StringComparison.OrdinalIgnoreCase) &&
                                    string.Equals(p.TicketId, target.TicketId, StringComparison.OrdinalIgnoreCase));
                            PortfolioPassItem passItem = matchedPass != null
                                ? new PortfolioPassItem
                                {
                                    Repo = matchedPass.Repo,
                                    Id = matchedPass.TicketId,
                                    Agent = matchedPass.Agent,
                                    Model = matchedPass.Model,
                                    Outcome = matchedPass.Outcome,
                                    StatusBefore = matchedPass.StatusBefore,
                                    StatusAfter = matchedPass.StatusAfter,
                                    Moved = !string.IsNullOrWhiteSpace(matchedPass.StatusBefore)
                                        && !string.IsNullOrWhiteSpace(matchedPass.StatusAfter)
                                        && !string.Equals(matchedPass.StatusBefore, matchedPass.StatusAfter, StringComparison.Ordinal),
                                    Seconds = matchedPass.Duration.TotalSeconds,
                                    CostUsd = matchedPass.CostUsd.HasValue ? (double)matchedPass.CostUsd.Value : null,
                                    FinishedAt = matchedPass.FinishedAtUtc == default ? string.Empty : matchedPass.FinishedAtUtc.ToString("O")
                                }
                                : new PortfolioPassItem
                                {
                                    Repo = target.Repo,
                                    Id = target.TicketId
                                };
                            Registry.CodeChangesModule.FocusPass(passItem);
                        }
                        else if (!string.IsNullOrWhiteSpace(target.Repo))
                        {
                            Registry.CodeChangesModule.FocusProject(target.Repo);
                        }
                        else
                        {
                            NavigateToModule(PqSurfaceIds.CodeChanges);
                        }
                    }
                    else
                    {
                        NavigateToModule(PqSurfaceIds.CodeChanges);
                    }
                    return ObservatoryJumpResult.Success("Opened Code Changes.");
                },
                OpenProjectWorkspaceHandler = target =>
                {
                    if (!Registry.Contains(PqSurfaceIds.ProjectWorkspace))
                    {
                        return ObservatoryJumpResult.Unavailable("Project Workspace module is not registered.");
                    }
                    if (!string.IsNullOrWhiteSpace(target.Repo))
                    {
                        _coordinator.Steering.SelectProject(target.Repo);
                    }
                    NavigateToModule(PqSurfaceIds.ProjectWorkspace);
                    return ObservatoryJumpResult.Success($"Opened Project Workspace for {target.Repo}.");
                },
                StartWorkerHandler = target => LaunchPqWorkerMode(WorkerStartMode.Standard, target),
                StartSinglePassHandler = target => LaunchPqWorkerMode(WorkerStartMode.SinglePass, target),
                StartDrainHandler = target => LaunchPqWorkerMode(WorkerStartMode.Drain, target),
                FallbackStartWorkerHandler = target =>
                {
                    string ticketTarget = target != null && !string.IsNullOrWhiteSpace(target.TicketId)
                        ? target.TargetKey
                        : string.Empty;
                    if (!string.IsNullOrWhiteSpace(ticketTarget))
                    {
                        _ = _coordinator.RunTicketNowAsync(ticketTarget, null);
                        return ObservatoryJumpResult.Fallback($"Requested start for {ticketTarget}.");
                    }
                    // Never start an untargeted worker hidden: the owner could not watch or close it.
                    return ObservatoryJumpResult.Unavailable("Could not open a worker window - see the Command Log.");
                }
            };
        }

        private ObservatoryJumpResult LaunchPqWorkerMode(WorkerStartMode mode, ObservatoryJumpTarget? target)
        {
            if (Registry.WorkerLaunchPolicy != null
                && DataService is FilePortfolioDataService fileSvc
                && !string.IsNullOrWhiteSpace(fileSvc.PqScriptPath))
            {
                string? ticketTarget = target != null && !string.IsNullOrWhiteSpace(target.TicketId)
                    ? target.TargetKey
                    : null;
                string? projectKey = target != null && !string.IsNullOrWhiteSpace(target.Repo)
                    ? target.Repo
                    : null;
                var request = WorkerDeckLaunchRequest.ForPqWorker(
                    fileSvc.PqScriptPath,
                    DataService.PortfolioRoot,
                    projectKey,
                    ticketTarget,
                    mode: mode);
                WorkerDeckLaunchResult result = Registry.WorkerLaunchPolicy.LaunchWorker(request);
                if (result.Launched)
                {
                    if (string.IsNullOrWhiteSpace(ticketTarget))
                    {
                        return ObservatoryJumpResult.Success(mode == WorkerStartMode.SinglePass
                            ? "Started 1-pass portfolio worker."
                            : mode == WorkerStartMode.Drain
                                ? "Started drain portfolio worker."
                                : "Started portfolio worker.");
                    }
                    return ObservatoryJumpResult.Success(mode == WorkerStartMode.SinglePass
                        ? $"Started 1-pass worker for {ticketTarget}."
                        : mode == WorkerStartMode.Drain
                            ? $"Started drain worker for {ticketTarget}."
                            : $"Started worker for {ticketTarget}.");
                }
                _coordinator.Console.Append(
                    $"Worker launch failed: {result.Error}",
                    CommandLogTone.Warning);
            }
            return ObservatoryJumpResult.Unavailable("WorkerDeckLaunchPolicy unavailable.");
        }

        private PortfolioCliResult LaunchTicketWindow(FilePortfolioDataService service, string target)
        {
            WorkerDeckLaunchResult? result = Registry.WorkerLaunchPolicy?.LaunchWorker(
                WorkerDeckLaunchRequest.ForPqWorker(
                    service.PqScriptPath,
                    service.PortfolioRoot,
                    target.Split(':')[0],
                    target));
            return result is { Launched: true }
                ? new PortfolioCliResult { ExitCode = 0, Output = $"Started {target} in its own window." }
                : new PortfolioCliResult { ExitCode = 1, ErrorOutput = result?.Error ?? "Worker launcher is unavailable." };
        }

        public WindowSpec CreateMainWindowSpec()
        {
            string firstPage = Registry.Contains(PqSurfaceIds.ProjectWorkspace)
                ? PqSurfaceIds.ProjectWorkspace
                : (Registry.Modules.FirstOrDefault(m => m.SupportsTabHost)?.Id ?? PqSurfaceIds.Appearance);

            return new WindowSpec(
                MainWindowId,
                () => "PQShell",
                BuildNavTree)
            {
                Kind = WindowKind.Shell,
                Modal = false,
                DefaultWidth = 1200,
                DefaultHeight = 760,
                MinWidth = 760,
                MinHeight = 480,
                PlacementKey = "main",
                ContextKey = MainWindowId,
                HelpSurface = MainWindowId,
                Searchable = true,
                FirstPage = firstPage,
                StatusLine = BuildStatusLine,
                CloseToTray = () => CloseToTrayPolicy?.Invoke() ?? false
            };
        }

        public NavTree BuildNavTree()
        {
            var sections = new List<NavSection>();
            var sectionOrder = new List<string>();
            var grouped = new Dictionary<string, (string Title, List<NavEntry> Entries)>(StringComparer.Ordinal);

            foreach (IPqPanelModule module in Registry.Modules)
            {
                if (!module.SupportsTabHost)
                {
                    continue;
                }

                if (!grouped.TryGetValue(module.SectionId, out (string Title, List<NavEntry> Entries) bucket))
                {
                    bucket = (module.SectionTitle, new List<NavEntry>());
                    grouped[module.SectionId] = bucket;
                    sectionOrder.Add(module.SectionId);
                }

                IPqPanelModule captured = module;
                bool isHealthHub = string.Equals(captured.Id, PqSurfaceIds.HealthHub, StringComparison.Ordinal);
                bool isLabManager = string.Equals(captured.Id, PqSurfaceIds.LabManager, StringComparison.Ordinal);
                bool isInboxQuiz = string.Equals(captured.Id, PqSurfaceIds.InboxQuiz, StringComparison.Ordinal);
                bool isReleases = string.Equals(captured.Id, PqSurfaceIds.Releases, StringComparison.Ordinal);
                bucket.Entries.Add(new PageNode(captured.Id, captured.Title, captured.IconId)
                {
                    IdentityInk = captured.IdentityInk,
                    Purpose = captured.Purpose,
                    HelpId = captured.HelpTopicKey,
                    Badge = isHealthHub
                        ? () => HealthHubBadgeFormatter.Format(Registry.HealthHubFeed?.CurrentBadge).NavBadgeText
                        : (isLabManager
                            ? () => LabShellBadgeFormatter.Format(Registry.LabManagerFeed?.LatestSnapshot).NavBadgeText
                            : (isReleases
                                ? () => ReleaseShellBadgeFormatter.Format(Registry.ReleaseCenterFeed?.LatestSnapshot).NavBadgeText
                                : (isInboxQuiz
                                    ? () =>
                                    {
                                        int waiting = Registry.InboxQuizModule?.GetCurrentSnapshot().Counts.TotalWaiting ?? 0;
                                        return waiting > 0 ? waiting.ToString(CultureInfo.InvariantCulture) : string.Empty;
                                    }
                                    : null))),
                    BadgeTone = isHealthHub
                        ? () => ToKitBadgeTone(HealthHubBadgeFormatter.Format(Registry.HealthHubFeed?.CurrentBadge).VisualTone)
                        : (isLabManager
                            ? () => ToKitLabBadgeTone(LabShellBadgeFormatter.Format(Registry.LabManagerFeed?.LatestSnapshot).VisualTone)
                            : (isReleases
                                ? () => ToKitReleaseBadgeTone(ReleaseShellBadgeFormatter.Format(Registry.ReleaseCenterFeed?.LatestSnapshot).VisualTone)
                                : (isInboxQuiz
                                    ? () => (Registry.InboxQuizModule?.GetCurrentSnapshot().Counts.TotalWaiting ?? 0) > 0 ? Tone.Info : Tone.Neutral
                                    : null))),
                    Content = () => AttachShellCommands(captured, captured.GetOrCreateContent(PqModuleHostMode.Tab))
                });
            }

            foreach (string sectionId in sectionOrder)
            {
                (string Title, List<NavEntry> Entries) bucket = grouped[sectionId];
                sections.Add(new NavSection(sectionId, bucket.Title)
                {
                    Collapsible = true,
                    InitiallyOpen = true,
                    Entries = bucket.Entries.ToArray()
                });
            }

            return new NavTree { Sections = sections.ToArray() };
        }

        public KitCatalog BuildCatalog()
        {
            var windows = new List<WindowSpec> { CreateMainWindowSpec() };
            foreach (IPqPanelModule module in Registry.Modules)
            {
                if (module.SupportsTearOffWindow)
                {
                    windows.Add(module.CreateTearOffWindowSpec(Host));
                }
            }
            windows.Add(_consoleHost.CreateWindowSpec());
            windows.Add(_externalControlWindow.CreateWindowSpec());
            windows.Add(HelpWindow.CreateWindowSpec());
            windows.AddRange(Dialogs.CreateAllWindowSpecs());
            return new KitCatalog("pqshell-modern", windows.ToArray(), Array.Empty<DialogScene>());
        }

        private void EnsureKitAppInitialized()
        {
            if (KitApp.Host == null)
            {
                Catalog = BuildCatalog();
                KitApp.Ensure(Host, Catalog);
            }
            else if (KitApp.Catalog != null)
            {
                Catalog = KitApp.Catalog;
            }
        }

        public KitWindow OpenMainWindow(IntPtr ownerHandle = default)
        {
            EnsureKitAppInitialized();

            WindowSpec? mainSpec = Catalog.Find(MainWindowId);
            if (mainSpec == null)
            {
                throw new InvalidOperationException($"Window spec '{MainWindowId}' is missing from catalog.");
            }

            _ = RefreshStatusSnapshotAsync();
            _ = _remoteBridge.StartIfEnabledAsync();
            Registry.HealthHubModule?.Coordinator.Start();
            // The phone reads workers from this feed; the worker page alone would start it only when opened.
            Registry.WorkerObservatoryModule?.Coordinator.Start();
            KitWindow window = KitApp.OpenWindow(mainSpec, ownerHandle);
            MainWindow = window;
            PQShell.Modern.Host.ShellActivity.RemoteReader = () => _remoteBridge.IsListening;
            PQShell.Modern.Host.ShellActivity.Watch(window.Dispatcher);
            Func<bool> seen = () => PQShell.Modern.Host.ShellActivity.OnScreen;
            PQShell.Modern.Observatory.WorkerObservatoryCoordinator.PollDue = PQShell.Modern.Host.ShellActivity.Feed(TimeSpan.FromSeconds(10));
            PQShell.Modern.Health.HealthHubCoordinator.PollDue = PQShell.Modern.Host.ShellActivity.Feed(TimeSpan.FromSeconds(60));
            PQShell.Modern.CodeChanges.CodeChangesCoordinator.PollDue = seen;
            PQShell.Modern.Lab.LabCoordinator.PollDue = seen;
            PQShell.Modern.Terminal.FileDoSessionSyncCoordinator.OnScreen = seen;
            _mainCloseConfirmed = false;
            if (_panelFreshness.IsStale && !_staleBuildWarned)
            {
                _staleBuildWarned = true;
                window.Session.Notify(_panelFreshness.WarningText, Tone.Warning);
            }
            window.PreviewKeyDown += OnWindowPreviewKeyDown;
            window.Closing += OnMainWindowClosing;
            window.Closed += (_, _) =>
            {
                window.PreviewKeyDown -= OnWindowPreviewKeyDown;
                window.Closing -= OnMainWindowClosing;
                StopRemoteBridgeSync();
                CloseAllTearOffWindows();
                MainWindow = null;
            };
            return window;
        }

        private TerminalSessionLaunchResult LaunchDeckSession(TerminalSessionStartRequest startReq)
        {
            TerminalDeckModule deckModule = Registry.TerminalDeckModule
                ?? throw new InvalidOperationException("Session Deck is not registered.");
            return deckModule.LaunchSession(startReq);
        }

        private void OnTerminalHostLaunchFallback(object? sender, TerminalSessionLaunchFallbackEventArgs e)
        {
            if (_disposed || e == null)
            {
                return;
            }
            _coordinator.Console.Append(e.FormatLogLine(), CommandLogTone.Warning);
        }

        private void OnMainWindowClosing(object? sender, System.ComponentModel.CancelEventArgs e)
        {
            if (_mainCloseConfirmed || _disposed || MainWindow == null)
            {
                return;
            }
            if (CloseToTrayPolicy?.Invoke() == true)
            {
                return;
            }
            TerminalDeckModule? deckModule = Registry.TerminalDeckModule;
            if (deckModule == null)
            {
                return;
            }
            SafeCloseSessionCoordinator coord = deckModule.DeckWindow.DeckControl.SafeCloseCoordinator;
            if (!coord.RequiresConfirmationForDeck(deckModule.DeckController))
            {
                _ = coord.DetachHostSessionsForWindowClose(deckModule.DeckController);
                return;
            }
            e.Cancel = true;
            _ = HandleMainWindowSafeCloseAsync(MainWindow, deckModule);
        }

        private async Task HandleMainWindowSafeCloseAsync(KitWindow window, TerminalDeckModule deckModule)
        {
            try
            {
                var presenter = new SafeCloseSessionDialog(() => MainWindow);
                SafeCloseExecutionResult result = await deckModule.DeckWindow.DeckControl.SafeCloseCoordinator
                    .GuardCloseDeckWindowAsync(deckModule.DeckController, presenter);
                if (!result.AllowCloseUi || MainWindow == null)
                {
                    return;
                }
                await window.Dispatcher.InvokeAsync(() =>
                {
                    if (MainWindow != null)
                    {
                        _mainCloseConfirmed = true;
                        window.Close();
                    }
                });
            }
            catch
            {
                // Keep window open if confirmation fails.
            }
        }

        /// <summary>Set by the tray icon: true hides the main window on close. Unset, close really closes.</summary>
        public Func<bool>? CloseToTrayPolicy { get; set; }

        public PortfolioStopState CachedStopState => _cachedStopState;

        public int CachedAliveWorkerCount => _cachedWorkers.Count(w => w.Alive);

        /// <summary>Bring the open main window back from the tray or the taskbar.</summary>
        public void ShowMainWindow()
        {
            KitWindow? window = MainWindow;
            WindowSpec? spec = Catalog.Find(MainWindowId);
            if (window == null || spec == null)
            {
                return;
            }
            KitApp.OpenWindow(spec, IntPtr.Zero);
            if (!window.IsVisible)
            {
                window.Show();
            }
            if (window.WindowState == WindowState.Minimized)
            {
                SystemCommands.RestoreWindow(window);
            }
            window.Activate();
        }

        public KitWindow OpenExternalControlWindow(IntPtr ownerHandle = default, bool focusT3 = false)
        {
            EnsureKitAppInitialized();
            return _externalControlWindow.ShowOrActivate(ownerHandle, focusT3);
        }

        public bool HandleShowPage(string? page)
        {
            if (string.IsNullOrWhiteSpace(page))
            {
                return false;
            }
            string normalized = page.Trim();
            if (string.Equals(normalized, "external-control", StringComparison.OrdinalIgnoreCase))
            {
                OpenExternalControlWindow(focusT3: false);
                return true;
            }
            if (Registry.Contains(normalized))
            {
                NavigateToModule(normalized);
                return true;
            }
            return false;
        }

        public static string? TryParseStartupShowPage(string[]? args)
        {
            if (args == null || args.Length < 2)
            {
                return null;
            }
            if (!string.Equals((args[0] ?? string.Empty).Trim(), "show", StringComparison.OrdinalIgnoreCase))
            {
                return null;
            }
            for (int i = 1; i < args.Length; i++)
            {
                string token = args[i] ?? string.Empty;
                if (string.Equals(token, "--page", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    string val = (args[i + 1] ?? string.Empty).Trim();
                    return val.Length > 0 ? val : null;
                }
                if (token.StartsWith("--page=", StringComparison.OrdinalIgnoreCase))
                {
                    string val = token.Substring("--page=".Length).Trim();
                    return val.Length > 0 ? val : null;
                }
            }
            return null;
        }

        public void StopRemoteBridgeSync()
        {
            try
            {
                _remoteBridge.StopAsync().GetAwaiter().GetResult();
            }
            catch
            {
                // Ensure shutdown never throws while tearing down remote listener.
            }
        }

        public KitWindow OpenTearOffWindow(string moduleId, IntPtr ownerHandle = default)
        {
            IPqPanelModule? module = Registry.Find(moduleId);
            if (module == null)
            {
                throw new KeyNotFoundException($"Module '{moduleId}' is not registered.");
            }
            if (!module.SupportsTearOffWindow)
            {
                throw new NotSupportedException($"Module '{moduleId}' cannot open in a tear-off window.");
            }

            if (_tearOffWindows.TryGetValue(moduleId, out KitWindow? existing))
            {
                existing.Activate();
                return existing;
            }

            EnsureKitAppInitialized();

            WireTearOffHeaderCommands(module.GetOrCreateContent(PqModuleHostMode.TearOffWindow));
            WindowSpec tearOffSpec = module.CreateTearOffWindowSpec(Host);
            KitWindow window = KitApp.OpenWindow(tearOffSpec, ownerHandle);
            _tearOffWindows[moduleId] = window;
            window.PreviewKeyDown += OnWindowPreviewKeyDown;
            window.Closed += (_, _) =>
            {
                window.PreviewKeyDown -= OnWindowPreviewKeyDown;
                _tearOffWindows.Remove(moduleId);
            };
            return window;
        }

        public KitWindow OpenConsoleWindow(IntPtr ownerHandle = default)
        {
            if (_consoleWindow != null)
            {
                _consoleWindow.Activate();
                return _consoleWindow;
            }

            EnsureKitAppInitialized();

            WindowSpec consoleSpec = _consoleHost.CreateWindowSpec();
            KitWindow window = KitApp.OpenWindow(consoleSpec, ownerHandle);
            _consoleWindow = window;
            window.Closed += (_, _) => _consoleWindow = null;
            return window;
        }

        public void NavigateToModule(string moduleId)
        {
            if (MainWindow != null && Registry.Contains(moduleId))
            {
                MainWindow.Navigate(moduleId, null);
            }
        }

        public bool OpenTicketInWorkbench(string repoKey, string ticketId, string? specPath = null)
        {
            return Registry.TicketWorkbenchModule?.OpenTicket(repoKey, ticketId, specPath) ?? false;
        }

        public string CycleTheme()
        {
            string next = Host.ThemeMode switch
            {
                ModernUiStateStore.ThemeSystem => ModernUiStateStore.ThemeLight,
                ModernUiStateStore.ThemeLight => ModernUiStateStore.ThemeDark,
                _ => ModernUiStateStore.ThemeSystem
            };
            Host.SetThemeMode(next);
            return next;
        }

        public string ToggleDensity()
        {
            string next = string.Equals(Host.DensityMode, ModernUiStateStore.DensityCompact, StringComparison.Ordinal)
                ? ModernUiStateStore.DensityComfortable
                : ModernUiStateStore.DensityCompact;
            Host.SetDensityMode(next);
            return next;
        }

        public IReadOnlyCollection<string> GetOpenTearOffIds()
        {
            return _tearOffWindows.Keys.ToArray();
        }

        public StatusLine BuildStatusLine()
        {
            string theme = Host.IsHighContrast ? "High Contrast" : Host.ThemeMode;
            DashboardCue banner = PqDashboardFormatters.FormatWorkerBanner(_cachedStopState, _cachedWorkers);
            HealthShellBadgeSnapshot healthBadge = HealthHubBadgeFormatter.Format(Registry.HealthHubFeed?.CurrentBadge);
            LabShellBadgeSnapshot labBadge = LabShellBadgeFormatter.Format(Registry.LabManagerFeed?.LatestSnapshot);
            ReleaseShellBadgeSnapshot releaseBadge = ReleaseShellBadgeFormatter.Format(Registry.ReleaseCenterFeed?.LatestSnapshot);
            Tone baseTone = DashboardUiHelpers.ToUiTone(banner.Tone);
            Tone healthTone = ToKitBadgeTone(healthBadge.VisualTone);
            Tone labTone = ToKitLabBadgeTone(labBadge.VisualTone);
            Tone releaseTone = ToKitReleaseBadgeTone(releaseBadge.VisualTone);
            Tone combinedTone = (healthTone == Tone.Danger || releaseTone == Tone.Danger)
                ? Tone.Danger
                : ((healthTone == Tone.Warning || releaseTone == Tone.Warning || labTone == Tone.Warning || _panelFreshness.IsStale) && baseTone != Tone.Danger
                    ? Tone.Warning
                    : baseTone);

            return new StatusLine
            {
                Tone = combinedTone,
                Text = $"{banner.Text} | {healthBadge.StatusSegmentText} | {releaseBadge.StatusSegmentText} | {labBadge.StatusSegmentText} | {_cachedProvidersSegment} | Repos: {_cachedRepoCount} | External control: {_remoteBridge.FormatShellStatusBadge()} | {_panelFreshness.StatusSegmentText} | Theme: {theme} | Density: {Host.DensityMode}",
                Command = new KitCommand(
                    "shell.health-hub.badge",
                    healthBadge.CommandCaption,
                    _ =>
                    {
                        NavigateToModule(PqSurfaceIds.HealthHub);
                        return Task.CompletedTask;
                    })
                {
                    Glyph = "pq.health",
                    Description = "Open Portfolio Health Hub."
                }
            };
        }

        private static Tone ToKitBadgeTone(HealthBadgeVisualTone visualTone)
        {
            return visualTone switch
            {
                HealthBadgeVisualTone.Danger => Tone.Danger,
                HealthBadgeVisualTone.Warning => Tone.Warning,
                HealthBadgeVisualTone.Info => Tone.Info,
                _ => Tone.Neutral
            };
        }

        private static Tone ToKitLabBadgeTone(LabBadgeVisualTone visualTone)
        {
            return visualTone switch
            {
                LabBadgeVisualTone.Warning => Tone.Warning,
                LabBadgeVisualTone.Info => Tone.Info,
                _ => Tone.Neutral
            };
        }

        private static Tone ToKitReleaseBadgeTone(ReleaseBadgeVisualTone visualTone)
        {
            return visualTone switch
            {
                ReleaseBadgeVisualTone.Danger => Tone.Danger,
                ReleaseBadgeVisualTone.Warning => Tone.Warning,
                ReleaseBadgeVisualTone.Info => Tone.Info,
                _ => Tone.Neutral
            };
        }

        private void OnReleaseCenterSnapshotUpdated(object? sender, ReleaseSnapshotUpdatedEventArgs e)
        {
            Action refresh = () =>
            {
                MainWindow?.RefreshStatus();
                if (_tearOffWindows.TryGetValue(PqSurfaceIds.Releases, out KitWindow? tearOff))
                {
                    tearOff.RefreshStatus();
                }
            };
            if (MainWindow != null && !MainWindow.Dispatcher.CheckAccess())
            {
                _ = MainWindow.Dispatcher.BeginInvoke(refresh);
                return;
            }
            refresh();
        }

        private void OnLabSnapshotUpdated(object? sender, LabSnapshotUpdatedEventArgs e)
        {
            Action refresh = () =>
            {
                MainWindow?.RefreshStatus();
                if (_tearOffWindows.TryGetValue(PqSurfaceIds.LabManager, out KitWindow? tearOff))
                {
                    tearOff.RefreshStatus();
                }
            };
            if (MainWindow != null && !MainWindow.Dispatcher.CheckAccess())
            {
                _ = MainWindow.Dispatcher.BeginInvoke(refresh);
                return;
            }
            refresh();
        }

        private void OnHealthHubSnapshotChanged(object? sender, HealthHubSnapshotChangedEventArgs e)
        {
            Action refresh = () =>
            {
                MainWindow?.RefreshStatus();
                if (_tearOffWindows.TryGetValue(PqSurfaceIds.HealthHub, out KitWindow? tearOff))
                {
                    tearOff.RefreshStatus();
                }
            };
            if (MainWindow != null && !MainWindow.Dispatcher.CheckAccess())
            {
                _ = MainWindow.Dispatcher.BeginInvoke(refresh);
                return;
            }
            refresh();
        }

        public async Task RefreshStatusSnapshotAsync()
        {
            try
            {
                PortfolioSnapshot snapshot = await DataService.GetSnapshotAsync(recentPassLimit: 1).ConfigureAwait(true);
                _cachedRepoCount = snapshot.Repositories.Count;
                _cachedWorkers = snapshot.Workers;
                _cachedStopState = snapshot.StopState;
                _cachedProvidersSegment = ProvidersController.FormatStatusSummary(snapshot.Providers, DateTimeOffset.UtcNow);
                _remoteBridge.PublishPortfolioSnapshot(snapshot);
                try
                {
                    _ = Registry.LabManagerModule?.Coordinator.RefreshIfChanged();
                }
                catch
                {
                    // Passive lab badge refresh must never block status snapshot updates.
                }
                try
                {
                    _ = Registry.ReleaseCenterModule?.Coordinator.RefreshIfChanged();
                }
                catch
                {
                    // Passive releases badge refresh must never block status snapshot updates.
                }
                try
                {
                    if (Registry.TicketFlowBoardModule?.IsViewCreated == true)
                    {
                        _ = Registry.TicketFlowBoardModule.RefreshAsync();
                    }
                }
                catch
                {
                    // Flow board refresh must never block status snapshot updates.
                }
                MainWindow?.RefreshStatus();
                if (_tearOffWindows.TryGetValue(PqSurfaceIds.Dashboard, out KitWindow? dashboardWindow))
                {
                    dashboardWindow.RefreshStatus();
                }
            }
            catch
            {
                // Keep previous status values if snapshot read fails transiently.
            }
        }

        private PageContent AttachShellCommands(IPqPanelModule module, PageContent content)
        {
            var merged = new List<KitCommand>();
            if (content.Commands != null)
            {
                merged.AddRange(content.Commands);
            }

            // Group shell-wide actions into a single compact header menu so the ListPage header bar
            // never overflows horizontally or hides the '?' context-help button at 1200px / 150% DPI.
            var shellMenuItems = new List<KitCommand>
            {
                new KitCommand(
                    "shell.pause",
                    "Pause",
                    async ctx =>
                    {
                        await _coordinator.PauseAsync().ConfigureAwait(true);
                        await RefreshStatusSnapshotAsync().ConfigureAwait(true);
                        await ctx.Session.RefreshAsync().ConfigureAwait(true);
                    })
                {
                    Glyph = "action.pause",
                    Visible = () => !_cachedStopState.Paused,
                    Description = "Pause launching new worker passes ('pq pause')."
                },
                new KitCommand(
                    "shell.resume",
                    "Resume",
                    async ctx =>
                    {
                        await _coordinator.ResumeAsync().ConfigureAwait(true);
                        await RefreshStatusSnapshotAsync().ConfigureAwait(true);
                        await ctx.Session.RefreshAsync().ConfigureAwait(true);
                    })
                {
                    Glyph = "action.play",
                    Visible = () => _cachedStopState.Paused,
                    Description = "Resume portfolio dispatching ('pq resume')."
                },
                new KitCommand(
                    "shell.stop",
                    "Stop",
                    _ => Task.CompletedTask)
                {
                    Glyph = "action.stop",
                    Submenu = () => DashboardUiHelpers.BuildStopSubmenuCommands("shell.stop", _coordinator, null, _ => null),
                    Description = "Stop portfolio workers with pass, drain, halt, or kill (matching lib/stop.ps1)."
                },
                new KitCommand(
                    "shell.console",
                    "Console",
                    ctx =>
                    {
                        _consoleHost.Controller.ToggleCollapsed();
                        Host.SetConsoleCollapsed(_consoleHost.Controller.IsCollapsed, persist: true);
                        return ctx.Session.RefreshAsync();
                    })
                {
                    Glyph = "action.console",
                    LiveCaption = () => _consoleHost.Controller.IsCollapsed ? "Console: Expand" : "Console: Collapse",
                    Description = "Toggle the collapsible ANSI-stripped command log console."
                },
                new KitCommand(
                    "shell.refresh",
                    "Refresh",
                    async ctx =>
                    {
                        await RefreshStatusSnapshotAsync().ConfigureAwait(true);
                        await ctx.Session.RefreshAsync().ConfigureAwait(true);
                    })
                {
                    Glyph = "action.refresh",
                    Shortcut = "F5",
                    Description = "Reload portfolio data for this view."
                }
            };

            if (module.SupportsTearOffWindow)
            {
                shellMenuItems.Add(new KitCommand(
                    "shell.tear-off",
                    "Open window",
                    _ =>
                    {
                        OpenTearOffWindow(module.Id);
                        return Task.CompletedTask;
                    })
                {
                    Glyph = "action.tearoff",
                    Description = $"Open {module.Title} in an independent window."
                });
            }

            shellMenuItems.Add(new KitCommand(
                "shell.toggle-theme",
                "Theme",
                _ =>
                {
                    CycleTheme();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.theme",
                LiveCaption = () => $"Theme: {Host.ThemeMode}",
                Description = "Cycle System, Light, and Dark themes."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.toggle-density",
                "Density",
                _ =>
                {
                    ToggleDensity();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.density",
                LiveCaption = () => $"Density: {Host.DensityMode}",
                Description = "Toggle Compact and Comfortable spacing."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.health-hub",
                "Health Hub",
                _ =>
                {
                    NavigateToModule(PqSurfaceIds.HealthHub);
                    return Task.CompletedTask;
                })
            {
                Glyph = "pq.health",
                LiveCaption = () => HealthHubBadgeFormatter.Format(Registry.HealthHubFeed?.CurrentBadge).CommandCaption,
                Description = "Open Portfolio Health Hub for nightly runs and Daily Watch alerts."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.external-control",
                "External control",
                _ =>
                {
                    OpenExternalControlWindow(focusT3: false);
                    return Task.CompletedTask;
                })
            {
                Glyph = "status.locked",
                LiveCaption = () => $"External control ({_remoteBridge.FormatShellStatusBadge()})",
                Description = "Open External control to configure direct TLS listening, pair devices, and manage grants."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.voice.dictate",
                "Dictate..",
                async _ =>
                {
                    await TriggerDictationHotkeyAsync().ConfigureAwait(true);
                })
            {
                Glyph = "action.mic",
                Description = "Dictate into the active Session Deck prompt or open New Specification."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.dialog.new-spec",
                "New Spec..",
                _ =>
                {
                    Dialogs.OpenNewSpec();
                    return Task.CompletedTask;
                })
            {
                StartsGroup = true,
                Glyph = "action.add",
                Description = "Capture a new Draft specification."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.dialog.register",
                "Register..",
                _ =>
                {
                    Dialogs.OpenRegisterProject();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.register",
                Description = "Register an initialized project folder."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.dialog.limits",
                "Limits..",
                _ =>
                {
                    Dialogs.OpenProviderLimits();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.limits",
                Description = "Open Subscriptions & Limits window."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.dialog.providers",
                "Providers..",
                _ =>
                {
                    Dialogs.OpenProviders();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.providers",
                Description = "Order enabled model providers and release holds."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.dialog.routes",
                "Grade Routes..",
                _ =>
                {
                    Dialogs.OpenProviderRoutes();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.routes",
                Description = "Edit 0-100 grade routes and raters."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.dialog.doctor",
                "Doctor..",
                _ =>
                {
                    Dialogs.OpenDoctor();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.doctor",
                Description = "Run PQ Doctor health checks."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.dialog.daily-report",
                "Daily Report..",
                _ =>
                {
                    Dialogs.OpenReport(ReportViewKind.DailyReport);
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.report",
                Description = "Open Daily Activity Report (last 24 hours)."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.dialog.problems",
                "Open Problems..",
                _ =>
                {
                    Dialogs.OpenReport(ReportViewKind.OpenProblems);
                    return Task.CompletedTask;
                })
            {
                Glyph = "status.warning",
                Description = "Open Open Problems (last 7 days)."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.dialog.dry-run",
                "Dry-Run..",
                _ =>
                {
                    Dialogs.OpenReport(ReportViewKind.DryRunPreview);
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.preview",
                Description = "Open Execution Plan Preview."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.dialog.about",
                "About..",
                _ =>
                {
                    Dialogs.OpenAbout();
                    return Task.CompletedTask;
                })
            {
                Glyph = "app.info",
                Description = "About PQ Control Panel."
            });

            shellMenuItems.Add(new KitCommand(
                "shell.help",
                "Help",
                _ =>
                {
                    Host.OpenHelp(module.HelpTopicKey, string.Empty);
                    return Task.CompletedTask;
                })
            {
                Glyph = "app.help",
                Shortcut = "F1",
                Description = "Open context help for this view (F1)."
            });

            if (!merged.Any(c => string.Equals(c.Id, "shell.phone-server", StringComparison.Ordinal)))
            {
                merged.Add(new KitCommand(
                    "shell.phone-server",
                    "Phone",
                    _ =>
                    {
                        OpenExternalControlWindow(focusT3: false);
                        return Task.CompletedTask;
                    })
                {
                    Glyph = "status.locked",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _remoteBridge.IsListening ? "Phone: on" : "Phone: off",
                    Description = "The server your phone connects to. Click to set it up."
                });
                merged.Add(new KitCommand(
                    "shell.ticket-inbox",
                    "Inbox",
                    context =>
                    {
                        if (InboxWatcherProbe.IsRunning())
                        {
                            context.Session.Notify($"Listening for tickets in {InboxWatcherProbe.ResolveRoot()}", Tone.Ok);
                        }
                        else if (DataService is FilePortfolioDataService files && InboxWatcherProbe.TryStart(files.PqScriptPath))
                        {
                            context.Session.Notify("Starting the ticket inbox listener.", Tone.Info);
                        }
                        else
                        {
                            context.Session.Notify("Could not start watch-inbox.ps1.", Tone.Warning);
                        }
                        return Task.CompletedTask;
                    })
                {
                    Glyph = "pq.workspace",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => InboxWatcherProbe.IsRunning() ? "Inbox: on" : "Inbox: off",
                    Description = "The listener for tickets sent from the phone. Click to start it if it is off."
                });
            }

            if (!merged.Any(c => string.Equals(c.Id, "shell.menu", StringComparison.Ordinal)))
            {
                merged.Add(new KitCommand(
                    "shell.menu",
                    "Shell",
                    _ => Task.CompletedTask)
                {
                    Glyph = "app.settings",
                    Place = CommandPlace.Bar,
                    Submenu = () => shellMenuItems.ToArray(),
                    Description = "Pause/Resume, Stop, Console, Theme, Density, Tools, and Help."
                });
            }

            content.Commands = merged.Select(OpenSubmenuOnClick).ToArray();
            return content;
        }

        // Central tear-off wiring: a torn-off window's header runs a command instead of
        // opening its Submenu, so every submenu-backed header command opens its menu on click.
        // Idempotent across reopen/resume via the wired-page table; tab hosting is untouched.
        internal static PageContent WireTearOffHeaderCommands(PageContent content)
        {
            if (content == null || content.Commands == null)
            {
                return content;
            }
            if (s_wiredTearOffPages.TryGetValue(content, out _))
            {
                return content;
            }
            content.Commands = content.Commands.Select(OpenSubmenuOnClick).ToArray();
            s_wiredTearOffPages.Add(content, new object());
            return content;
        }

        // Sza.UiKit's page header runs a command and never reads its Submenu, so the click opens the menu here.
        internal static KitCommand OpenSubmenuOnClick(KitCommand command)
        {
            if (command.Submenu == null)
            {
                return command;
            }

            var wired = new KitCommand(command.Id, command.Caption, context =>
            {
                KitMenus.Create(command.Submenu(), () => context).IsOpen = true;
                return Task.CompletedTask;
            });
            foreach (System.Reflection.PropertyInfo property in typeof(KitCommand).GetProperties())
            {
                if (property.CanWrite)
                {
                    property.SetValue(wired, property.GetValue(command));
                }
            }
            return wired;
        }

        private void CloseAllTearOffWindows()
        {
            if (_consoleWindow != null)
            {
                try
                {
                    _consoleWindow.Close();
                }
                catch
                {
                    // Ignore already-closing console window during shutdown.
                }
                _consoleWindow = null;
            }
            foreach (KitWindow window in _tearOffWindows.Values.ToArray())
            {
                try
                {
                    window.Close();
                }
                catch
                {
                    // Ignore already-closing window during shutdown.
                }
            }
            HelpWindow.CloseWindow();
            _externalControlWindow.CloseWindow();
            _tearOffWindows.Clear();
        }

        private void OnRemoteBridgeStatusChanged(object? sender, EventArgs e)
        {
            Action update = () =>
            {
                Host.NotifyExternalControlChanged();
                MainWindow?.RefreshStatus();
            };

            if (MainWindow != null && !MainWindow.Dispatcher.CheckAccess())
            {
                _ = MainWindow.Dispatcher.BeginInvoke(update);
                return;
            }
            update();
        }

        private void OnWorkbenchFocusRequested(object? sender, EventArgs e)
        {
            if (_tearOffWindows.TryGetValue(PqSurfaceIds.TicketWorkbench, out KitWindow? tearOff))
            {
                tearOff.Activate();
                return;
            }
            NavigateToModule(PqSurfaceIds.TicketWorkbench);
            MainWindow?.Activate();
        }

        private void OnCodeChangesFocusRequested(object? sender, EventArgs e)
        {
            if (_tearOffWindows.TryGetValue(PqSurfaceIds.CodeChanges, out KitWindow? tearOff))
            {
                tearOff.Activate();
                return;
            }
            NavigateToModule(PqSurfaceIds.CodeChanges);
            MainWindow?.Activate();
        }

        private void OnHostStateChanged(object? sender, EventArgs e)
        {
            MainWindow?.RefreshStatus();
            foreach (KitWindow window in _tearOffWindows.Values.ToArray())
            {
                window.RefreshStatus();
            }
        }

        public async Task TriggerDictationHotkeyAsync()
        {
            if (DictationHotkeyHandler != null)
            {
                await DictationHotkeyHandler().ConfigureAwait(false);
                return;
            }

            if (MainWindow != null
                && string.Equals(MainWindow.CurrentPageId, PqSurfaceIds.TerminalDeck, StringComparison.Ordinal)
                && Registry.TerminalDeckModule?.VoiceReplyController.AttachedSession != null
                && Registry.TerminalDeckModule.VoiceReplyController.IsVoiceButtonVisible)
            {
                _ = await Registry.TerminalDeckModule.VoiceReplyController.StartOrStopDictationAsync().ConfigureAwait(false);
                return;
            }

            Dialogs.OpenNewSpec();
        }

        private void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (!Host.VoiceHotkeyEnabled)
            {
                return;
            }

            Key effectiveKey = e.Key == Key.System ? e.SystemKey : e.Key;
            bool ctrl = (Keyboard.Modifiers & ModifierKeys.Control) != 0;
            bool alt = (Keyboard.Modifiers & ModifierKeys.Alt) != 0;
            bool shift = (Keyboard.Modifiers & ModifierKeys.Shift) != 0;
            string keyName = effectiveKey.ToString();

            if (ModernVoiceHotkeyParser.Matches(Host.VoiceHotkeySpec, ctrl, alt, shift, keyName))
            {
                e.Handled = true;
                _ = TriggerDictationHotkeyAsync();
            }
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            Host.ThemeChanged -= OnHostStateChanged;
            Host.ScaleChanged -= OnHostStateChanged;
            Host.HelpOpener = null;
            if (Registry.HealthHubFeed != null)
            {
                Registry.HealthHubFeed.SnapshotChanged -= OnHealthHubSnapshotChanged;
            }
            if (Registry.LabManagerFeed != null)
            {
                Registry.LabManagerFeed.SnapshotUpdated -= OnLabSnapshotUpdated;
            }
            if (Registry.ReleaseCenterFeed != null)
            {
                Registry.ReleaseCenterFeed.SnapshotUpdated -= OnReleaseCenterSnapshotUpdated;
            }
            if (Registry.InboxQuizModule != null)
            {
                Registry.InboxQuizModule.SnapshotUpdated -= OnInboxQuizSnapshotUpdated;
            }
            if (Registry.TicketFlowBoardModule != null)
            {
                Registry.TicketFlowBoardModule.SnapshotUpdated -= OnFlowBoardSnapshotUpdated;
            }
            _remoteBridge.StatusChanged -= OnRemoteBridgeStatusChanged;
            Host.ExternalControlEnabledReader = null;
            Host.ExternalControlStatusReader = null;
            Host.ExternalControlToggleHandler = null;
            Host.ExternalControlOpenHandler = null;
            if (Registry.TicketWorkbenchModule != null)
            {
                Registry.TicketWorkbenchModule.FocusWorkbenchRequested -= OnWorkbenchFocusRequested;
            }
            if (Registry.CodeChangesModule != null)
            {
                Registry.CodeChangesModule.FocusCodeChangesRequested -= OnCodeChangesFocusRequested;
            }
            if (MainWindow != null)
            {
                MainWindow.PreviewKeyDown -= OnWindowPreviewKeyDown;
                MainWindow.Closing -= OnMainWindowClosing;
            }
            StopRemoteBridgeSync();
            _externalControlWindow.Dispose();
            if (_subscribedDeckRuntime != null)
            {
                _subscribedDeckRuntime.HostLaunchFallback -= OnTerminalHostLaunchFallback;
                _subscribedDeckRuntime = null;
            }
            if (_subscribedStateDetector != null)
            {
                _subscribedStateDetector.StateChanged -= OnTerminalBadgeStateChanged;
                _subscribedStateDetector = null;
            }
            _sessionSkillHooks?.Dispose();
            _terminalMirrorSubscription?.Dispose();
            _terminalMirrorSubscription = null;
            Registry.TerminalRemoteMirrorSubscription?.Dispose();
            _remoteBridge.Dispose();
            Dialogs.Dispose();
            HelpWindow.Dispose();
            CloseAllTearOffWindows();
            Registry.DependencyGraphModule?.Dispose();
            Registry.InboxQuizModule?.Dispose();
            Registry.TicketFlowBoardModule?.Dispose();
            Registry.TicketWorkbenchModule?.Dispose();
            Registry.HealthHubModule?.Dispose();
            Registry.LabManagerModule?.Dispose();
            Registry.ReleaseCenterModule?.Dispose();
            Registry.CodeChangesModule?.Dispose();
            Registry.TelemetryModule?.Dispose();
            Registry.WorkerObservatoryModule?.Dispose();
            Registry.DashboardModule?.Dispose();
            Registry.TerminalDeckModule?.Dispose();
            if (_ownsRemarksVoiceService)
            {
                (_remarksVoiceService as IDisposable)?.Dispose();
            }
            if (_ownsVoiceProvider)
            {
                (_voiceProvider as IDisposable)?.Dispose();
            }
            if (_ownsConsoleHost)
            {
                _consoleHost.Dispose();
            }
        }

        private sealed class ShellRemoteHighRiskHooks : IRemoteHighRiskHooks
        {
            private readonly ModernShellWindow _shell;

            public ShellRemoteHighRiskHooks(ModernShellWindow shell)
            {
                _shell = shell;
            }

            public Task<RemoteHookExecutionResult> ForceKillWorkerAsync(string workerId, RemoteDoubleConfirmation? doubleConfirmation, System.Threading.CancellationToken ct = default)
                => NullRemoteHighRiskHooks.Instance.ForceKillWorkerAsync(workerId, doubleConfirmation, ct);

            public Task<RemoteHookExecutionResult> LaunchSessionAsync(string projectKey, IReadOnlyDictionary<string, string> args, System.Threading.CancellationToken ct = default)
            {
                SessionSkillRemoteHookAdapter? adapter = _shell._sessionSkillHooks;
                if (adapter == null)
                {
                    return NullRemoteHighRiskHooks.Instance.LaunchSessionAsync(projectKey, args, ct);
                }
                return adapter.LaunchSessionAsync(projectKey, args, ct);
            }

            public Task<RemoteHookExecutionResult> RunBuildAsync(string projectKey, IReadOnlyDictionary<string, string> args, System.Threading.CancellationToken ct = default)
                => NullRemoteHighRiskHooks.Instance.RunBuildAsync(projectKey, args, ct);

            public Task<RemoteHookExecutionResult> WakeStageAsync(string stageName, System.Threading.CancellationToken ct = default)
            {
                LabRemoteHookAdapter? adapter = _shell.Registry.LabManagerModule?.RemoteHookAdapter;
                if (adapter == null)
                {
                    return NullRemoteHighRiskHooks.Instance.WakeStageAsync(stageName, ct);
                }
                return ConvertLabResultAsync(adapter.WakeStageAsync(stageName, ct));
            }

            public Task<RemoteHookExecutionResult> SleepStageAsync(string stageName, System.Threading.CancellationToken ct = default)
            {
                LabRemoteHookAdapter? adapter = _shell.Registry.LabManagerModule?.RemoteHookAdapter;
                if (adapter == null)
                {
                    return NullRemoteHighRiskHooks.Instance.SleepStageAsync(stageName, ct);
                }
                return ConvertLabResultAsync(adapter.SleepStageAsync(stageName, ct));
            }

            public Task<RemoteHookExecutionResult> RunScriptPresetAsync(string presetName, IReadOnlyDictionary<string, string> args, System.Threading.CancellationToken ct = default)
            {
                SessionSkillRemoteHookAdapter? adapter = _shell._sessionSkillHooks;
                if (adapter == null)
                {
                    return NullRemoteHighRiskHooks.Instance.RunScriptPresetAsync(presetName, args, ct);
                }
                return adapter.RunScriptPresetAsync(presetName, args, ct);
            }

            public Task<RemoteHookExecutionResult> CaptureScreenshotAsync(string target, System.Threading.CancellationToken ct = default)
            {
                LabRemoteHookAdapter? adapter = _shell.Registry.LabManagerModule?.RemoteHookAdapter;
                if (adapter == null)
                {
                    return NullRemoteHighRiskHooks.Instance.CaptureScreenshotAsync(target, ct);
                }
                return ConvertLabResultAsync(adapter.CaptureScreenshotAsync(target, ct));
            }

            public Task<RemoteHookExecutionResult> SubmitVoiceTaskAsync(string text, IReadOnlyDictionary<string, string> args, System.Threading.CancellationToken ct = default)
                => NullRemoteHighRiskHooks.Instance.SubmitVoiceTaskAsync(text, args, ct);

            public Task<RemoteHookExecutionResult> DecideApprovalAsync(string approvalId, string decision, System.Threading.CancellationToken ct = default)
                => NullRemoteHighRiskHooks.Instance.DecideApprovalAsync(approvalId, decision, ct);

            public Task<RemoteHookExecutionResult> AnswerQuizAsync(string questionId, string answer, System.Threading.CancellationToken ct = default)
                => NullRemoteHighRiskHooks.Instance.AnswerQuizAsync(questionId, answer, ct);

            public Task<RemoteHookExecutionResult> DecideOwnerActionAsync(string target, string decision, IReadOnlyDictionary<string, string> args, System.Threading.CancellationToken ct = default)
                => NullRemoteHighRiskHooks.Instance.DecideOwnerActionAsync(target, decision, args, ct);

            public Task<RemoteHookExecutionResult> DecideDeviceTestAsync(string projectKey, string ticketId, string decision, IReadOnlyDictionary<string, string> args, System.Threading.CancellationToken ct = default)
                => NullRemoteHighRiskHooks.Instance.DecideDeviceTestAsync(projectKey, ticketId, decision, args, ct);

            public Task<RemoteHookExecutionResult> ShowReportAsync(string reportName, System.Threading.CancellationToken ct = default)
            {
                ReportViewKind? kind = reportName.Trim().ToLowerInvariant() switch
                {
                    "daily" => ReportViewKind.DailyReport,
                    "open-problems" => ReportViewKind.OpenProblems,
                    "dry-run" => ReportViewKind.DryRunPreview,
                    _ => null
                };
                if (!kind.HasValue)
                {
                    return Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-report-name"));
                }
                RunOnUiThread(() => _shell.Dialogs.OpenReport(kind.Value));
                return Task.FromResult(RemoteHookExecutionResult.Ok("{\"report\":\"" + reportName.Trim().ToLowerInvariant() + "\"}"));
            }

            public Task<RemoteHookExecutionResult> ShowPageAsync(string page, System.Threading.CancellationToken ct = default)
            {
                string trimmed = (page ?? string.Empty).Trim();
                bool handled = false;
                RunOnUiThread(() => handled = _shell.HandleShowPage(trimmed));
                if (!handled)
                {
                    return Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "unsupported-page"));
                }
                return Task.FromResult(RemoteHookExecutionResult.Ok("{\"page\":\"" + trimmed.ToLowerInvariant() + "\"}"));
            }

            public Task<RemoteHookExecutionResult> RequestQuitAsync(System.Threading.CancellationToken ct = default)
            {
                RunOnUiThread(() => _shell.MainWindow?.Close());
                return Task.FromResult(RemoteHookExecutionResult.Ok("{\"quitting\":true}"));
            }

            private void RunOnUiThread(Action action)
            {
                KitWindow? win = _shell.MainWindow;
                if (win != null && !win.Dispatcher.CheckAccess())
                {
                    win.Dispatcher.Invoke(action);
                    return;
                }
                action();
            }
        }

        private static async Task<RemoteHookExecutionResult> ConvertLabResultAsync(Task<LabRemoteHookResult> task)
        {
            LabRemoteHookResult res = await task.ConfigureAwait(false);
            RemoteOutcome outcome = res.Outcome switch
            {
                LabRemoteOutcomeKind.Done => RemoteOutcome.Done,
                LabRemoteOutcomeKind.BadArgument => RemoteOutcome.BadArgument,
                LabRemoteOutcomeKind.Busy => RemoteOutcome.Busy,
                LabRemoteOutcomeKind.Failed => RemoteOutcome.Failed,
                _ => RemoteOutcome.Refused,
            };
            return new RemoteHookExecutionResult(outcome, res.Reason, res.DataJson);
        }

        private sealed class ShellRemoteSessionLabHooks : IRemoteSessionLabHooks
        {
            private readonly ModernShellWindow _shell;

            public ShellRemoteSessionLabHooks(ModernShellWindow shell)
            {
                _shell = shell;
            }

            public Task<RemoteHookExecutionResult> ListSessionsAsync(string projectKey, System.Threading.CancellationToken ct = default)
                => NullRemoteSessionLabHooks.Instance.ListSessionsAsync(projectKey, ct);

            public Task<RemoteHookExecutionResult> AttachSessionAsync(string sessionId, long sinceSequence, System.Threading.CancellationToken ct = default)
                => NullRemoteSessionLabHooks.Instance.AttachSessionAsync(sessionId, sinceSequence, ct);

            public Task<RemoteHookExecutionResult> SendSessionInputAsync(string sessionId, string text, string key, IReadOnlyDictionary<string, string> args, System.Threading.CancellationToken ct = default)
            {
                SessionSkillRemoteHookAdapter? adapter = _shell._sessionSkillHooks;
                if (adapter == null)
                {
                    return NullRemoteSessionLabHooks.Instance.SendSessionInputAsync(sessionId, text, key, args, ct);
                }
                return adapter.SendSessionInputAsync(sessionId, text, key, args, ct);
            }

            public Task<RemoteHookExecutionResult> StopSessionAsync(string sessionId, string mode, IReadOnlyDictionary<string, string> args, System.Threading.CancellationToken ct = default)
            {
                SessionSkillRemoteHookAdapter? adapter = _shell._sessionSkillHooks;
                if (adapter == null)
                {
                    return NullRemoteSessionLabHooks.Instance.StopSessionAsync(sessionId, mode, args, ct);
                }
                return adapter.StopSessionAsync(sessionId, mode, args, ct);
            }

            public Task<RemoteHookExecutionResult> ListSkillsAsync(string projectKey, System.Threading.CancellationToken ct = default)
            {
                SessionSkillRemoteHookAdapter? adapter = _shell._sessionSkillHooks;
                if (adapter == null)
                {
                    return NullRemoteSessionLabHooks.Instance.ListSkillsAsync(projectKey, ct);
                }
                return adapter.ListSkillsAsync(projectKey, ct);
            }

            public Task<RemoteHookExecutionResult> ListScriptsAsync(string projectKey, System.Threading.CancellationToken ct = default)
            {
                SessionSkillRemoteHookAdapter? adapter = _shell._sessionSkillHooks;
                if (adapter == null)
                {
                    return NullRemoteSessionLabHooks.Instance.ListScriptsAsync(projectKey, ct);
                }
                return adapter.ListScriptsAsync(projectKey, ct);
            }

            public Task<RemoteHookExecutionResult> RunSkillAsync(string skillName, IReadOnlyDictionary<string, string> args, RemoteDoubleConfirmation? doubleConfirmation, System.Threading.CancellationToken ct = default)
            {
                SessionSkillRemoteHookAdapter? adapter = _shell._sessionSkillHooks;
                if (adapter == null)
                {
                    return NullRemoteSessionLabHooks.Instance.RunSkillAsync(skillName, args, doubleConfirmation, ct);
                }
                return adapter.RunSkillAsync(skillName, args, doubleConfirmation, ct);
            }

            public Task<RemoteHookExecutionResult> ListLabAsync(IReadOnlyDictionary<string, string> args, System.Threading.CancellationToken ct = default)
            {
                LabRemoteHookAdapter? adapter = _shell.Registry.LabManagerModule?.RemoteHookAdapter;
                if (adapter == null)
                {
                    return NullRemoteSessionLabHooks.Instance.ListLabAsync(args, ct);
                }
                return ConvertLabResultAsync(adapter.ListLabAsync(args, ct));
            }

            public Task<RemoteHookExecutionResult> SetLabHoldAsync(string target, bool holdOn, string note, IReadOnlyDictionary<string, string> args, System.Threading.CancellationToken ct = default)
            {
                _ = args;
                LabRemoteHookAdapter? adapter = _shell.Registry.LabManagerModule?.RemoteHookAdapter;
                if (adapter == null)
                {
                    return NullRemoteSessionLabHooks.Instance.SetLabHoldAsync(target, holdOn, note, args, ct);
                }
                return ConvertLabResultAsync(adapter.SetLabHoldAsync(target, holdOn, note, ct));
            }

            public bool RequiresDoubleConfirmation(string skillName, IReadOnlyDictionary<string, string> args)
                => _shell._sessionSkillHooks?.RequiresDoubleConfirmation(skillName, args) ?? false;
        }
    }
}
