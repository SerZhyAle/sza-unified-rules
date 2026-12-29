using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using PQShell.Modern.CodeChanges;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.FlowBoard;
using PQShell.Modern.Health;
using PQShell.Modern.Host;
using PQShell.Modern.InboxQuiz;
using PQShell.Modern.Lab;
using PQShell.Modern.Observatory;
using PQShell.Modern.Releases;
using PQShell.Modern.RemoteBridge;
using PQShell.Modern.State;
using PQShell.Modern.Tables;
using PQShell.Modern.Telemetry;
using PQShell.Modern.Terminal;
using PQShell.Modern.Ui;
using PQShell.Modern.Ui.Dashboard;
using PQShell.Modern.Ui.Panels;
using PQShell.Modern.Voice;
using PQShell.Modern.Workbench;
using Sza.UiKit.Model;

namespace PQShell.Modern.Modules
{
    /// <summary>
    /// Central registry of modular PQShell panel surfaces. Supports lazy replacement by Wave 2-3
    /// feature slices (<see cref="Register"/> with <c>replace: true</c>).
    /// </summary>
    public sealed class PqModuleRegistry
    {
        private readonly Dictionary<string, IPqPanelModule> _modules =
            new Dictionary<string, IPqPanelModule>(StringComparer.Ordinal);

        public event EventHandler? Changed;

        public CommandLogConsoleController? ConsoleController { get; private set; }
        public DashboardSteeringState? SteeringState { get; private set; }
        public DashboardActionCoordinator? ActionCoordinator { get; private set; }
        public CommandLogConsoleHost? ConsoleHost { get; private set; }
        public TerminalSessionManager? TerminalSessionManager { get; private set; }
        public TerminalDeckModule? TerminalDeckModule { get; private set; }
        public WorkerDeckLaunchPolicy? WorkerLaunchPolicy { get; private set; }
        public DashboardPanelModule? DashboardModule { get; private set; }
        public WorkerObservatoryPanelModule? WorkerObservatoryModule { get; private set; }
        public IWorkerObservatoryFeed? WorkerObservatoryFeed => WorkerObservatoryModule?.Feed;
        public HealthHubPanelModule? HealthHubModule { get; private set; }
        public IHealthHubFeed? HealthHubFeed => HealthHubModule?.Feed;
        public LabManagerPanelModule? LabManagerModule { get; private set; }
        public ILabManagerFeed? LabManagerFeed => LabManagerModule?.Feed;
        public CodeChangesPanelModule? CodeChangesModule { get; private set; }
        public ICodeChangesFeed? CodeChangesFeed => CodeChangesModule?.Feed;
        public ReleaseCommandCenterPanelModule? ReleaseCenterModule { get; private set; }
        public IReleaseCommandCenterFeed? ReleaseCenterFeed => ReleaseCenterModule?.Feed;
        public TelemetryObservabilityPanelModule? TelemetryModule { get; private set; }
        public TicketFlowBoardPanelModule? TicketFlowBoardModule { get; private set; }
        public TicketWorkbenchModule? TicketWorkbenchModule { get; private set; }
        public DependencyGraphModule? DependencyGraphModule { get; private set; }
        public InboxQuizPanelModule? InboxQuizModule { get; private set; }
        public ITicketWorkbenchOpener? TicketWorkbenchOpener => TicketWorkbenchModule;
        public DesktopVoiceInputProvider? VoiceInputProvider { get; private set; }
        public ITicketVoiceNoteProvider? TicketVoiceNoteProvider { get; private set; }
        public IModernRemarksVoiceService? RemarksVoiceService { get; private set; }
        public RemoteBridgeRuntime? RemoteBridgeRuntime { get; private set; }
        public ExternalControlViewModel? ExternalControlViewModel => RemoteBridgeRuntime?.ViewModel;
        public IDisposable? TerminalRemoteMirrorSubscription { get; private set; }

        public int Count => _modules.Count;

        public IReadOnlyList<IPqPanelModule> Modules =>
            _modules.Values
                .OrderBy(m => m.Order)
                .ThenBy(m => m.Title, StringComparer.OrdinalIgnoreCase)
                .ToArray();

        public void Register(IPqPanelModule module, bool replace = false)
        {
            if (module == null)
            {
                throw new ArgumentNullException(nameof(module));
            }
            if (string.IsNullOrWhiteSpace(module.Id))
            {
                throw new ArgumentException("Module Id is required.", nameof(module));
            }
            if (!replace && _modules.ContainsKey(module.Id))
            {
                throw new InvalidOperationException($"Module '{module.Id}' is already registered.");
            }
            _modules[module.Id] = module;
            if (module is DashboardPanelModule dashboardModule)
            {
                DashboardModule = dashboardModule;
            }
            if (module is WorkerObservatoryPanelModule obsModule)
            {
                WorkerObservatoryModule = obsModule;
            }
            if (module is HealthHubPanelModule healthHubModule)
            {
                HealthHubModule = healthHubModule;
            }
            if (module is LabManagerPanelModule labManagerModule)
            {
                LabManagerModule = labManagerModule;
            }
            if (module is CodeChangesPanelModule codeChangesModule)
            {
                CodeChangesModule = codeChangesModule;
            }
            if (module is ReleaseCommandCenterPanelModule releaseCenterModule)
            {
                ReleaseCenterModule = releaseCenterModule;
            }
            if (module is TelemetryObservabilityPanelModule telemetryModule)
            {
                TelemetryModule = telemetryModule;
            }
            if (module is TicketFlowBoardPanelModule flowBoardModule)
            {
                TicketFlowBoardModule = flowBoardModule;
            }
            if (module is InboxQuizPanelModule inboxQuizModule)
            {
                InboxQuizModule = inboxQuizModule;
            }
            Changed?.Invoke(this, EventArgs.Empty);
        }

        public bool Unregister(string moduleId)
        {
            if (string.IsNullOrWhiteSpace(moduleId) || !_modules.Remove(moduleId))
            {
                return false;
            }
            Changed?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public IPqPanelModule? Find(string moduleId)
        {
            if (string.IsNullOrWhiteSpace(moduleId))
            {
                return null;
            }
            return _modules.TryGetValue(moduleId, out IPqPanelModule? module) ? module : null;
        }

        public bool Contains(string moduleId)
        {
            return !string.IsNullOrWhiteSpace(moduleId) && _modules.ContainsKey(moduleId);
        }

        public IReadOnlyList<IPqPanelModule> GetBySection(string sectionId)
        {
            return Modules
                .Where(m => string.Equals(m.SectionId, sectionId, StringComparison.Ordinal))
                .ToArray();
        }

        public static PqModuleRegistry CreateDefault(PqKitHost host, IPortfolioDataService dataService)
        {
            return CreateDefault(host, dataService, onOpenConsoleWindow: null);
        }

        public static PqModuleRegistry CreateDefault(
            PqKitHost host,
            IPortfolioDataService dataService,
            Action? onOpenConsoleWindow)
        {
            if (host == null)
            {
                throw new ArgumentNullException(nameof(host));
            }
            if (dataService == null)
            {
                throw new ArgumentNullException(nameof(dataService));
            }

            var consoleController = new CommandLogConsoleController(
                () => (host.ConsoleCollapsed, host.ConsoleHeight),
                (collapsed, height) =>
                {
                    host.SetConsoleCollapsed(collapsed, persist: false);
                    host.SetConsoleHeight(height, persist: true);
                });
            var steering = new DashboardSteeringState();
            var coordinator = new DashboardActionCoordinator(dataService, consoleController, steering);
            var consoleHost = new CommandLogConsoleHost(host, consoleController, onOpenConsoleWindow);

            var voiceProvider = new DesktopVoiceInputProvider();
            var ticketVoiceNoteProvider = new ModernTicketVoiceNoteProvider(voiceProvider);
            var remarksVoiceService = new ModernRemarksVoiceService(voiceProvider);

            var registry = new PqModuleRegistry
            {
                ConsoleController = consoleController,
                SteeringState = steering,
                ActionCoordinator = coordinator,
                ConsoleHost = consoleHost,
                VoiceInputProvider = voiceProvider,
                TicketVoiceNoteProvider = ticketVoiceNoteProvider,
                RemarksVoiceService = remarksVoiceService
            };

            IReadOnlyList<PqModuleDescriptor> waveDescriptors = PqModuleDescriptor.CreateDefaultWaveDescriptors();
            PqModuleDescriptor? workbenchDescriptor = waveDescriptors.FirstOrDefault(
                d => string.Equals(d.Id, PqSurfaceIds.TicketWorkbench, StringComparison.Ordinal));
            var workbenchModule = new TicketWorkbenchModule(
                host,
                dataService,
                coordinator,
                voiceNoteProvider: ticketVoiceNoteProvider,
                descriptor: workbenchDescriptor,
                reportStatus: (msg, ok) => consoleController.Append(msg, ok ? CommandLogTone.Success : CommandLogTone.Warning));
            registry.TicketWorkbenchModule = workbenchModule;

            PqModuleDescriptor? codeChangesDescriptor = waveDescriptors.FirstOrDefault(
                d => string.Equals(d.Id, PqSurfaceIds.CodeChanges, StringComparison.Ordinal));
            CodeChangesPanelModule? codeChangesModule = codeChangesDescriptor != null
                ? CreateCodeChangesModule(registry, codeChangesDescriptor, host, dataService)
                : null;

            foreach (PqModuleDescriptor desc in waveDescriptors)
            {
                PqModuleDescriptor captured = desc;
                IPqPanelModule module = captured.Id switch
                {
                    PqSurfaceIds.Dashboard => new DashboardPanelModule(captured, host, coordinator, consoleHost, workbenchModule, codeChangesModule),
                    PqSurfaceIds.ProjectWorkspace => new ProjectsPanelModule(captured, host, coordinator, consoleHost, workbenchModule, codeChangesModule),
                    PqSurfaceIds.TicketFlowBoard => CreateTicketFlowBoardModule(registry, captured, host, dataService, coordinator, workbenchModule, consoleController),
                    PqSurfaceIds.TicketWorkbench => workbenchModule,
                    PqSurfaceIds.InboxQuiz => CreateInboxQuizModule(registry, captured, host, coordinator, consoleHost, workbenchModule),
                    PqSurfaceIds.DependencyGraph => CreateDependencyGraphModule(registry, captured, host, dataService, coordinator, workbenchModule, consoleController),
                    PqSurfaceIds.Releases => CreateReleasesModule(registry, captured, host, coordinator, consoleHost),
                    PqSurfaceIds.HealthHub => CreateHealthHubModule(registry, captured, host, dataService, consoleController),
                    PqSurfaceIds.LabManager => CreateLabManagerModule(registry, captured, host, dataService, consoleController),
                    PqSurfaceIds.WorkerObservatory => CreateWorkerObservatoryModule(registry, captured, host, coordinator, consoleHost, workbenchModule, codeChangesModule),
                    PqSurfaceIds.CodeChanges => codeChangesModule ?? CreateCodeChangesModule(registry, captured, host, dataService),
                    PqSurfaceIds.Telemetry => CreateTelemetryObservabilityModule(registry, captured, host, coordinator, consoleHost, workbenchModule, codeChangesModule),
                    PqSurfaceIds.TerminalDeck => CreateTerminalDeckModule(registry, captured, host, dataService, workbenchModule),
                    _ => new DelegatePqPanelModule(
                        captured,
                        mode => BuildDefaultSurfacePage(captured, host, dataService, mode))
                };
                registry.Register(module);
            }

            registry.Register(new DelegatePqPanelModule(
                new PqModuleDescriptor
                {
                    Id = PqSurfaceIds.Appearance,
                    Title = "Appearance",
                    IconId = "app.settings",
                    HelpTopicKey = "module." + PqSurfaceIds.Appearance,
                    SectionId = "shell",
                    SectionTitle = "Shell",
                    IdentityInk = "pq.shell",
                    Purpose = "Configure theme, display density, and verify the modern desktop host.",
                    SupportedHostModes = PqModuleHostMode.Both,
                    Order = 900
                },
                _ => BootstrapShellSpec.BuildAppearancePage(host)));

            var triageAndReader = RemoteTriageAndReaderService.CreateDefault(
                dataService.PortfolioRoot,
                dataService: dataService,
                scanner: registry.InboxQuizModule?.Scanner,
                decisionService: registry.InboxQuizModule?.DecisionService);
            triageAndReader.MutationApplied += (_, _) =>
            {
                _ = registry.InboxQuizModule?.RefreshAsync(announceToast: false);
            };
            var remoteBridge = new RemoteBridgeRuntime(
                dataService,
                registry.WorkerObservatoryFeed,
                options: new RemoteBridgeRuntimeOptions
                {
                    PortfolioRoot = dataService.PortfolioRoot,
                    DispatchOptions = new RemoteDispatchOptions
                    {
                        PortfolioRoot = dataService.PortfolioRoot,
                        TriageAndReader = triageAndReader,
                    },
                });
            registry.RemoteBridgeRuntime = remoteBridge;
            registry.TerminalRemoteMirrorSubscription = registry.TerminalDeckModule?.AttachRemoteMirror(remoteBridge.StreamAdapters.Terminal);

            if (registry.TicketFlowBoardModule != null)
            {
                registry.TicketFlowBoardModule.SetSessionLauncher(
                    new SelectiveSessionLauncher(external: registry.TerminalDeckModule?.Runtime.ExternalLauncher));
                registry.TicketFlowBoardModule.SetObservatoryOpener(
                    new RegistryWorkerObservatoryOpener(registry));
            }

            return registry;
        }

        private static TicketFlowBoardPanelModule CreateTicketFlowBoardModule(
            PqModuleRegistry registry,
            PqModuleDescriptor descriptor,
            PqKitHost host,
            IPortfolioDataService dataService,
            DashboardActionCoordinator coordinator,
            ITicketWorkbenchOpener workbenchOpener,
            CommandLogConsoleController consoleController)
        {
            var module = new TicketFlowBoardPanelModule(
                descriptor,
                host,
                dataService,
                coordinator: coordinator,
                workbenchOpener: workbenchOpener,
                reportStatus: (msg, ok) => consoleController.Append(msg, ok ? CommandLogTone.Success : CommandLogTone.Warning));
            registry.TicketFlowBoardModule = module;
            return module;
        }

        private sealed class RegistryWorkerObservatoryOpener : IWorkerObservatoryOpener
        {
            private readonly PqModuleRegistry _registry;

            public RegistryWorkerObservatoryOpener(PqModuleRegistry registry)
            {
                _registry = registry;
            }

            public bool OpenWorker(int slot, string? repoKey = null, string? ticketId = null)
            {
                _ = slot;
                if (!string.IsNullOrWhiteSpace(repoKey) && !string.IsNullOrWhiteSpace(ticketId))
                {
                    _registry.SteeringState?.SelectTicket(repoKey, ticketId);
                }
                else if (!string.IsNullOrWhiteSpace(repoKey))
                {
                    _registry.SteeringState?.SelectProject(repoKey);
                }
                if (_registry.WorkerObservatoryModule == null)
                {
                    return false;
                }
                _registry.WorkerObservatoryModule.SetActiveViewMode(ModernUiStateStore.ObservatoryViewTiles, persist: false);
                return true;
            }
        }

        private static WorkerObservatoryPanelModule CreateWorkerObservatoryModule(
            PqModuleRegistry registry,
            PqModuleDescriptor descriptor,
            PqKitHost host,
            DashboardActionCoordinator coordinator,
            CommandLogConsoleHost consoleHost,
            ITicketWorkbenchOpener workbenchOpener,
            ICodeChangesNavigator? codeChangesNavigator)
        {
            var legacyWorkers = new ActiveWorkersPanelModule(descriptor, host, coordinator, consoleHost, workbenchOpener, codeChangesNavigator);
            var module = new WorkerObservatoryPanelModule(descriptor, host, coordinator, consoleHost, legacyWorkers, codeChangesNavigator: codeChangesNavigator);
            registry.WorkerObservatoryModule = module;
            return module;
        }

        private static CodeChangesPanelModule CreateCodeChangesModule(
            PqModuleRegistry registry,
            PqModuleDescriptor descriptor,
            PqKitHost host,
            IPortfolioDataService dataService)
        {
            var module = new CodeChangesPanelModule(descriptor, host, dataService);
            registry.CodeChangesModule = module;
            return module;
        }

        private static ReleaseCommandCenterPanelModule CreateReleasesModule(
            PqModuleRegistry registry,
            PqModuleDescriptor descriptor,
            PqKitHost host,
            DashboardActionCoordinator coordinator,
            CommandLogConsoleHost consoleHost)
        {
            var legacyReleases = new ReleasesPanelModule(descriptor, host, coordinator, consoleHost);
            var module = new ReleaseCommandCenterPanelModule(descriptor, host, coordinator, consoleHost, legacyReleases);
            registry.ReleaseCenterModule = module;
            return module;
        }

        private static HealthHubPanelModule CreateHealthHubModule(
            PqModuleRegistry registry,
            PqModuleDescriptor descriptor,
            PqKitHost host,
            IPortfolioDataService dataService,
            CommandLogConsoleController consoleController)
        {
            var module = new HealthHubPanelModule(
                descriptor,
                host,
                dataService,
                reportStatus: (msg, ok) => consoleController.Append(msg, ok ? CommandLogTone.Success : CommandLogTone.Warning));
            registry.HealthHubModule = module;
            return module;
        }

        private static LabManagerPanelModule CreateLabManagerModule(
            PqModuleRegistry registry,
            PqModuleDescriptor descriptor,
            PqKitHost host,
            IPortfolioDataService dataService,
            CommandLogConsoleController consoleController)
        {
            string devicesScriptsDir = string.Empty;
            if (dataService is FilePortfolioDataService fileService && !string.IsNullOrWhiteSpace(fileService.PqScriptPath))
            {
                string? pqDir = Path.GetDirectoryName(fileService.PqScriptPath);
                if (!string.IsNullOrWhiteSpace(pqDir))
                {
                    devicesScriptsDir = Path.GetFullPath(Path.Combine(pqDir, "..", "devices"));
                }
            }

            var module = new LabManagerPanelModule(
                descriptor,
                host,
                dataService.PortfolioRoot,
                devicesScriptsDir,
                reportStatus: (msg, ok) => consoleController.Append(msg, ok ? CommandLogTone.Success : CommandLogTone.Warning));
            registry.LabManagerModule = module;
            return module;
        }

        private static TelemetryObservabilityPanelModule CreateTelemetryObservabilityModule(
            PqModuleRegistry registry,
            PqModuleDescriptor descriptor,
            PqKitHost host,
            DashboardActionCoordinator coordinator,
            CommandLogConsoleHost consoleHost,
            ITicketWorkbenchOpener workbenchOpener,
            ICodeChangesNavigator? codeChangesNavigator)
        {
            var legacyRecentPasses = new RecentPassesPanelModule(descriptor, host, coordinator, consoleHost, workbenchOpener, codeChangesNavigator);
            var module = new TelemetryObservabilityPanelModule(descriptor, host, coordinator, consoleHost, legacyRecentPasses, workbenchOpener, codeChangesNavigator: codeChangesNavigator);
            registry.TelemetryModule = module;
            return module;
        }

        private static InboxQuizPanelModule CreateInboxQuizModule(
            PqModuleRegistry registry,
            PqModuleDescriptor descriptor,
            PqKitHost host,
            DashboardActionCoordinator coordinator,
            CommandLogConsoleHost consoleHost,
            ITicketWorkbenchOpener workbenchOpener)
        {
            var legacyQueue = new QueuePanelModule(descriptor, host, coordinator, consoleHost, workbenchOpener);
            var module = new InboxQuizPanelModule(descriptor, host, coordinator, consoleHost, legacyQueue);
            registry.InboxQuizModule = module;
            return module;
        }

        private static DependencyGraphModule CreateDependencyGraphModule(
            PqModuleRegistry registry,
            PqModuleDescriptor descriptor,
            PqKitHost host,
            IPortfolioDataService dataService,
            DashboardActionCoordinator coordinator,
            ITicketWorkbenchOpener workbenchOpener,
            CommandLogConsoleController consoleController)
        {
            var module = new DependencyGraphModule(
                host,
                dataService,
                coordinator,
                workbenchOpener: workbenchOpener,
                descriptor: descriptor,
                reportStatus: (msg, ok) => consoleController.Append(msg, ok ? CommandLogTone.Success : CommandLogTone.Warning));
            registry.DependencyGraphModule = module;
            return module;
        }

        private static TerminalDeckModule CreateTerminalDeckModule(
            PqModuleRegistry registry,
            PqModuleDescriptor descriptor,
            PqKitHost host,
            IPortfolioDataService dataService,
            ITicketWorkbenchOpener workbenchOpener)
        {
            var module = new TerminalDeckModule(descriptor, host, voiceInputProvider: registry.VoiceInputProvider);
            module.RegisterTicketWorkbenchOpener(workbenchOpener, () => dataService.PortfolioRoot);
            registry.TerminalDeckModule = module;
            registry.TerminalSessionManager = module.SessionManager;
            registry.WorkerLaunchPolicy = module.WorkerLaunchPolicy;
            return module;
        }

        private static PageContent BuildDefaultSurfacePage(
            PqModuleDescriptor desc,
            PqKitHost host,
            IPortfolioDataService dataService,
            PqModuleHostMode mode)
        {
            string contextKey = mode == PqModuleHostMode.TearOffWindow ? "module." + desc.Id : ModernShellWindow.MainWindowId;
            return desc.Id switch
            {
                PqSurfaceIds.TerminalDeck => new TerminalSurfaceHost(host, PqSurfaceIds.TerminalDeck, desc.Title).BuildPage(),
                PqSurfaceIds.HealthHub => BuildProvidersTablePage(host, dataService, contextKey),
                PqSurfaceIds.CodeChanges => new CodeDiffViewerHost(host, PqSurfaceIds.CodeChanges, desc.Title).BuildPage(),
                _ => BuildPlaceholderInfoPage(desc, dataService)
            };
        }

        private static PageContent BuildProvidersTablePage(PqKitHost host, IPortfolioDataService dataService, string contextKey)
        {
            var table = PqDataTableHost.Create(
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

            return table.BuildListPage(
                ct => dataService.GetProvidersAsync(ct),
                emptyText: "No providers configured");
        }

        private static PageContent BuildPlaceholderInfoPage(PqModuleDescriptor desc, IPortfolioDataService dataService)
        {
            return new SettingsPage
            {
                ShowRowCounts = false,
                Groups = new[]
                {
                    new SettingGroup(desc.Id + ".info", desc.Title)
                    {
                        InitiallyOpen = true,
                        Collapsible = false,
                        Rows = new SettingBase[]
                        {
                            new InfoSetting(desc.Id + ".purpose", "Surface")
                            {
                                Value = () => desc.Purpose
                            },
                            new InfoSetting(desc.Id + ".source", "Data adapter")
                            {
                                Value = () => dataService.DataSourceName,
                                IsData = true
                            },
                            new InfoSetting(desc.Id + ".help", "Help topic")
                            {
                                Value = () => desc.HelpTopicKey,
                                Monospace = true,
                                IsData = true
                            }
                        }
                    }
                }
            };
        }
    }
}
