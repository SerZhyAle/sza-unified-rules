using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Tables;
using PQShell.Modern.Ui;
using PQShell.Modern.Ui.Panels;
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

            var registry = new PqModuleRegistry
            {
                ConsoleController = consoleController,
                SteeringState = steering,
                ActionCoordinator = coordinator,
                ConsoleHost = consoleHost
            };

            foreach (PqModuleDescriptor desc in PqModuleDescriptor.CreateDefaultWaveDescriptors())
            {
                PqModuleDescriptor captured = desc;
                IPqPanelModule module = captured.Id switch
                {
                    PqSurfaceIds.ProjectWorkspace => new ProjectsPanelModule(captured, host, coordinator, consoleHost),
                    PqSurfaceIds.InboxQuiz => new QueuePanelModule(captured, host, coordinator, consoleHost),
                    PqSurfaceIds.Releases => new ReleasesPanelModule(captured, host, coordinator, consoleHost),
                    PqSurfaceIds.WorkerObservatory => new ActiveWorkersPanelModule(captured, host, coordinator, consoleHost),
                    PqSurfaceIds.Telemetry => new RecentPassesPanelModule(captured, host, coordinator, consoleHost),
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

            return registry;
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
