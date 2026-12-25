using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Dialogs;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.State;
using PQShell.Modern.Ui.Panels;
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
        private readonly DashboardActionCoordinator _coordinator;
        private readonly CommandLogConsoleHost _consoleHost;
        private readonly bool _ownsConsoleHost;
        private KitWindow? _consoleWindow;
        private bool _disposed;
        private int _cachedRepoCount;
        private IReadOnlyList<PortfolioWorkerItem> _cachedWorkers = Array.Empty<PortfolioWorkerItem>();
        private PortfolioStopState _cachedStopState = new PortfolioStopState();

        public ModernShellWindow(
            PqKitHost host,
            IPortfolioDataService dataService,
            PqModuleRegistry registry)
        {
            Host = host ?? throw new ArgumentNullException(nameof(host));
            DataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            Registry = registry ?? throw new ArgumentNullException(nameof(registry));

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

            Dialogs = new OperationalDialogCoordinator(Host, DataService);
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
        public KitCatalog Catalog { get; private set; }
        public KitWindow? MainWindow { get; private set; }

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
                StatusLine = BuildStatusLine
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
                bucket.Entries.Add(new PageNode(captured.Id, captured.Title, captured.IconId)
                {
                    IdentityInk = captured.IdentityInk,
                    Purpose = captured.Purpose,
                    HelpId = captured.HelpTopicKey,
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
            windows.AddRange(Dialogs.CreateAllWindowSpecs());
            return new KitCatalog("pqshell-modern", windows.ToArray(), Array.Empty<DialogScene>());
        }

        public KitWindow OpenMainWindow(IntPtr ownerHandle = default)
        {
            Catalog = BuildCatalog();
            KitApp.Ensure(Host, Catalog);

            WindowSpec? mainSpec = Catalog.Find(MainWindowId);
            if (mainSpec == null)
            {
                throw new InvalidOperationException($"Window spec '{MainWindowId}' is missing from catalog.");
            }

            _ = RefreshStatusSnapshotAsync();
            KitWindow window = KitApp.OpenWindow(mainSpec, ownerHandle);
            MainWindow = window;
            window.Closed += (_, _) =>
            {
                CloseAllTearOffWindows();
                MainWindow = null;
            };
            return window;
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

            Catalog = BuildCatalog();
            KitApp.Ensure(Host, Catalog);

            WindowSpec tearOffSpec = module.CreateTearOffWindowSpec(Host);
            KitWindow window = KitApp.OpenWindow(tearOffSpec, ownerHandle);
            _tearOffWindows[moduleId] = window;
            window.Closed += (_, _) => _tearOffWindows.Remove(moduleId);
            return window;
        }

        public KitWindow OpenConsoleWindow(IntPtr ownerHandle = default)
        {
            if (_consoleWindow != null)
            {
                _consoleWindow.Activate();
                return _consoleWindow;
            }

            Catalog = BuildCatalog();
            KitApp.Ensure(Host, Catalog);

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

            return new StatusLine
            {
                Tone = DashboardUiHelpers.ToUiTone(banner.Tone),
                Text = $"{banner.Text} | Repos: {_cachedRepoCount} | Theme: {theme} | Density: {Host.DensityMode}"
            };
        }

        public async Task RefreshStatusSnapshotAsync()
        {
            try
            {
                PortfolioSnapshot snapshot = await DataService.GetSnapshotAsync(recentPassLimit: 1).ConfigureAwait(false);
                _cachedRepoCount = snapshot.Repositories.Count;
                _cachedWorkers = snapshot.Workers;
                _cachedStopState = snapshot.StopState;
                MainWindow?.RefreshStatus();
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

            void AddIfMissing(KitCommand cmd)
            {
                if (!merged.Any(c => string.Equals(c.Id, cmd.Id, StringComparison.Ordinal)))
                {
                    merged.Add(cmd);
                }
            }

            AddIfMissing(new KitCommand(
                "shell.pause",
                "Pause",
                async ctx =>
                {
                    await _coordinator.PauseAsync().ConfigureAwait(false);
                    await RefreshStatusSnapshotAsync().ConfigureAwait(false);
                    await ctx.Session.RefreshAsync().ConfigureAwait(false);
                })
            {
                Glyph = "action.pause",
                Place = CommandPlace.Bar,
                Visible = () => !_cachedStopState.Paused,
                Description = "Pause launching new worker passes ('pq pause')."
            });

            AddIfMissing(new KitCommand(
                "shell.resume",
                "Resume",
                async ctx =>
                {
                    await _coordinator.ResumeAsync().ConfigureAwait(false);
                    await RefreshStatusSnapshotAsync().ConfigureAwait(false);
                    await ctx.Session.RefreshAsync().ConfigureAwait(false);
                })
            {
                Glyph = "action.play",
                Place = CommandPlace.Bar,
                Visible = () => _cachedStopState.Paused,
                Description = "Resume portfolio dispatching ('pq resume')."
            });

            AddIfMissing(new KitCommand(
                "shell.stop",
                "Stop",
                _ => Task.CompletedTask)
            {
                Glyph = "action.stop",
                Place = CommandPlace.Bar,
                Submenu = () => DashboardUiHelpers.BuildStopSubmenuCommands("shell.stop", _coordinator, null, _ => null),
                Description = "Stop portfolio workers with pass, drain, halt, or kill (matching lib/stop.ps1)."
            });

            AddIfMissing(new KitCommand(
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
                Place = CommandPlace.More,
                LiveCaption = () => _consoleHost.Controller.IsCollapsed ? "Console: Expand" : "Console: Collapse",
                Description = "Toggle the collapsible ANSI-stripped command log console."
            });

            AddIfMissing(new KitCommand(
                "shell.refresh",
                "Refresh",
                async ctx =>
                {
                    await RefreshStatusSnapshotAsync().ConfigureAwait(false);
                    await ctx.Session.RefreshAsync().ConfigureAwait(false);
                })
            {
                Glyph = "action.refresh",
                Place = CommandPlace.Bar,
                Shortcut = "F5",
                Description = "Reload portfolio data for this view."
            });

            if (module.SupportsTearOffWindow)
            {
                AddIfMissing(new KitCommand(
                    "shell.tear-off",
                    "Open window",
                    _ =>
                    {
                        OpenTearOffWindow(module.Id);
                        return Task.CompletedTask;
                    })
                {
                    Glyph = "action.tearoff",
                    Place = CommandPlace.Bar,
                    Description = $"Open {module.Title} in an independent window."
                });
            }

            AddIfMissing(new KitCommand(
                "shell.toggle-theme",
                "Theme",
                _ =>
                {
                    CycleTheme();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.theme",
                Place = CommandPlace.More,
                LiveCaption = () => $"Theme: {Host.ThemeMode}",
                Description = "Cycle System, Light, and Dark themes."
            });

            AddIfMissing(new KitCommand(
                "shell.toggle-density",
                "Density",
                _ =>
                {
                    ToggleDensity();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.density",
                Place = CommandPlace.More,
                LiveCaption = () => $"Density: {Host.DensityMode}",
                Description = "Toggle Compact and Comfortable spacing."
            });

            AddIfMissing(new KitCommand(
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
                Place = CommandPlace.More,
                Description = "Capture a new Draft specification."
            });

            AddIfMissing(new KitCommand(
                "shell.dialog.register",
                "Register..",
                _ =>
                {
                    Dialogs.OpenRegisterProject();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.register",
                Place = CommandPlace.More,
                Description = "Register an initialized project folder."
            });

            AddIfMissing(new KitCommand(
                "shell.dialog.limits",
                "Limits..",
                _ =>
                {
                    Dialogs.OpenProviderLimits();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.limits",
                Place = CommandPlace.More,
                Description = "Open Subscriptions & Limits window."
            });

            AddIfMissing(new KitCommand(
                "shell.dialog.providers",
                "Providers..",
                _ =>
                {
                    Dialogs.OpenProviders();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.providers",
                Place = CommandPlace.More,
                Description = "Order enabled model providers and release holds."
            });

            AddIfMissing(new KitCommand(
                "shell.dialog.routes",
                "Grade Routes..",
                _ =>
                {
                    Dialogs.OpenProviderRoutes();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.routes",
                Place = CommandPlace.More,
                Description = "Edit 0-100 grade routes and raters."
            });

            AddIfMissing(new KitCommand(
                "shell.dialog.doctor",
                "Doctor..",
                _ =>
                {
                    Dialogs.OpenDoctor();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.doctor",
                Place = CommandPlace.More,
                Description = "Run PQ Doctor health checks."
            });

            AddIfMissing(new KitCommand(
                "shell.dialog.daily-report",
                "Daily Report..",
                _ =>
                {
                    Dialogs.OpenReport(ReportViewKind.DailyReport);
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.report",
                Place = CommandPlace.More,
                Description = "Open Daily Activity Report (last 24 hours)."
            });

            AddIfMissing(new KitCommand(
                "shell.dialog.problems",
                "Open Problems..",
                _ =>
                {
                    Dialogs.OpenReport(ReportViewKind.OpenProblems);
                    return Task.CompletedTask;
                })
            {
                Glyph = "status.warning",
                Place = CommandPlace.More,
                Description = "Open Open Problems (last 7 days)."
            });

            AddIfMissing(new KitCommand(
                "shell.dialog.dry-run",
                "Dry-Run..",
                _ =>
                {
                    Dialogs.OpenReport(ReportViewKind.DryRunPreview);
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.preview",
                Place = CommandPlace.More,
                Description = "Open Execution Plan Preview."
            });

            AddIfMissing(new KitCommand(
                "shell.dialog.about",
                "About..",
                _ =>
                {
                    Dialogs.OpenAbout();
                    return Task.CompletedTask;
                })
            {
                Glyph = "app.info",
                Place = CommandPlace.More,
                Description = "About PQ Control Panel."
            });

            content.Commands = merged.ToArray();
            return content;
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
            _tearOffWindows.Clear();
        }

        private void OnHostStateChanged(object? sender, EventArgs e)
        {
            MainWindow?.RefreshStatus();
            foreach (KitWindow window in _tearOffWindows.Values.ToArray())
            {
                window.RefreshStatus();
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
            Dialogs.Dispose();
            CloseAllTearOffWindows();
            if (_ownsConsoleHost)
            {
                _consoleHost.Dispose();
            }
        }
    }
}
