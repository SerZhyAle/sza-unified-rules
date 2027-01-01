#nullable enable
// CANONR-1463: the Dashboard screen. Regions follow the original PQ Control Panel: worker toolbar,
// steering row and Projects / Queue / Releases on the left, workers above passes on the right, command
// log at the bottom. Tables, commands and dialogs are the ones the other pages use.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Dialogs;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.Observatory;
using PQShell.Modern.Ui.Panels;
using Sza.UiKit.Controls;
using Sza.UiKit.Host;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui.Dashboard
{
    internal sealed class DashboardView : DockPanel
    {
        private const string LayoutStateId = "layout";
        private const string TabProjects = "projects";
        private const string TabQueue = "queue";
        private const string TabReleases = "releases";
        private const double SplitterSize = 5;
        private const double LogBarAllowance = 40;
        private const double DefaultLeftShare = 0.56;
        private const double DefaultWorkersShare = 0.35;

        // Commands the steering row already offers for the whole queue.
        private static readonly string[] QueueWideCommands = { "queue.dry-run", "queue.open-file", "queue.arrange" };

        private readonly DashboardPanelModule _module;
        private readonly PqKitHost _host;
        private readonly DashboardActionCoordinator _coordinator;
        private readonly string _contextKey;
        private readonly IPageSession _session;
        private readonly DispatcherTimer _timer;
        private readonly Dictionary<string, KitList> _tabLists = new Dictionary<string, KitList>(StringComparer.Ordinal);
        private readonly List<KitCommandBar> _bars = new List<KitCommandBar>();
        private readonly List<GridSplitter> _splitters = new List<GridSplitter>(3);
        private readonly KitChipStrip _statusChips;
        private readonly KitCommandBar _tabBar;
        private readonly KitCommandBar _logBar;
        private readonly KitChipStrip _workersHeading;
        private readonly KitTextBox _target;
        private readonly Grid _tabHost;
        private readonly KitList _workersList;
        private readonly KitList _passesList;
        private readonly ColumnDefinition _leftColumn;
        private readonly ColumnDefinition _rightColumn;
        private readonly RowDefinition _workersRow;
        private readonly RowDefinition _passesRow;
        private readonly RowDefinition _logSplitterRow;
        private readonly RowDefinition _logRow;
        private readonly FrameworkElement _console;
        private readonly GridSplitter _logSplitter;

        private PortfolioSnapshot _snapshot = new PortfolioSnapshot();
        private string _activeTab;
        private string _workersState = string.Empty;
        private bool _refreshing;
        private bool _refreshAgain;
        private bool _releasesRequested;
        private bool _releasesTableRead;
        private bool _syncingTarget;
        private int _logBarPending;

        public DashboardView(DashboardPanelModule module, string contextKey, IPageSession session)
        {
            _module = module ?? throw new ArgumentNullException(nameof(module));
            _contextKey = contextKey ?? throw new ArgumentNullException(nameof(contextKey));
            _host = module.Host;
            _coordinator = module.Coordinator;
            _session = new DashboardPageSession(session, RefreshAllAsync);

            Dictionary<string, string> layout = LoadLayout();
            _activeTab = layout.TryGetValue("tab", out string? tab) && tab is TabQueue or TabReleases ? tab! : TabProjects;
            double leftShare = ReadShare(layout, "left", DefaultLeftShare);
            double workersShare = ReadShare(layout, "workers", DefaultWorkersShare);

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Dashboard");
            AutomationProperties.SetAutomationId(this, "pq.dashboard");

            KitCommandBar toolbar = CreateBar("toolbar", "Dashboard toolbar", BuildToolbarCommands());
            _statusChips = CreateChips("status", "Queue state", BuildStatusChips);
            _tabBar = CreateBar("tabs", "Dashboard tables", BuildTabCommands());
            _workersHeading = CreateChips("workers-heading", "Active workers", BuildWorkersHeading);

            var top = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(_statusChips, Dock.Bottom);
            top.Children.Add(_statusChips);
            top.Children.Add(toolbar);
            var topSurface = new KitBarSurface(hairlineAtTop: false) { Child = top };
            SetDock(topSurface, Dock.Top);
            Children.Add(topSurface);

            var body = new Grid();
            body.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star), MinHeight = 180 });
            _logSplitterRow = new RowDefinition { Height = new GridLength(SplitterSize) };
            _logRow = new RowDefinition();
            body.RowDefinitions.Add(_logSplitterRow);
            body.RowDefinitions.Add(_logRow);
            Children.Add(body);

            var main = new Grid();
            _leftColumn = new ColumnDefinition { Width = new GridLength(leftShare, GridUnitType.Star), MinWidth = 260 };
            _rightColumn = new ColumnDefinition { Width = new GridLength(1 - leftShare, GridUnitType.Star), MinWidth = 220 };
            main.ColumnDefinitions.Add(_leftColumn);
            main.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(SplitterSize) });
            main.ColumnDefinitions.Add(_rightColumn);
            body.Children.Add(main);

            // Left: steering row, tab chips, the active table.
            _target = new KitTextBox
            {
                Placeholder = "repo or repo:ticket",
                Text = _coordinator.Steering.SelectedTarget,
                MinWidth = 170,
                VerticalAlignment = VerticalAlignment.Center
            };
            AutomationProperties.SetName(_target, "Steering target");
            AutomationProperties.SetAutomationId(_target, "pq.dashboard.target");
            _target.TextChanged += (_, _) =>
            {
                if (!_syncingTarget)
                {
                    _coordinator.Steering.SelectedTarget = _target.Text.Trim();
                }
            };

            var left = new DockPanel { LastChildFill = true };
            var steeringRow = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(_target, Dock.Left);
            steeringRow.Children.Add(_target);
            steeringRow.Children.Add(CreateBar("steering", "Steering", BuildSteeringCommands()));
            AddTop(left, new KitBarSurface(hairlineAtTop: false) { Child = steeringRow });
            AddTop(left, BuildHeading(_tabBar, "tab-window", OpenActiveTabWindow));
            _tabHost = new Grid();
            left.Children.Add(_tabHost);
            main.Children.Add(left);

            GridSplitter columnSplitter = CreateSplitter(vertical: true, "Resize the left and right halves");
            Grid.SetColumn(columnSplitter, 1);
            main.Children.Add(columnSplitter);

            // Right: workers above passes.
            (PqDataTableHost<PortfolioWorkerItem> workersHost, ListSpec<PortfolioWorkerItem> workersSpec) =
                module.Workers.BuildWorkersTable(contextKey, forDashboard: true);
            _workersList = CreateList(workersHost, workersSpec);
            PqDataTableHost<PortfolioPassItem> passesHost =
                RecentPassesPanelModule.BuildPassesTableHost(_host, _coordinator, contextKey, forDashboard: true);
            _passesList = CreateList(passesHost, passesHost.BuildListSpec(
                ct => _coordinator.DataService.GetRecentPassesAsync(30, ct),
                commands: RecentPassesPanelModule.BuildPassCommands(_coordinator, module.WorkbenchOpener, module.CodeChangesNavigator),
                emptyText: "No pass history yet",
                filterText: p => $"{p.Repo}:{p.Id} {p.Outcome} {p.Agent} {p.Model} {p.StatusBefore} {p.StatusAfter}",
                rowTone: p => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatPassOutcome(p.Outcome, p.Moved).Tone),
                defaultCommand: "passes.open-spec"));

            var right = new Grid();
            _workersRow = new RowDefinition { Height = new GridLength(workersShare, GridUnitType.Star), MinHeight = 80 };
            _passesRow = new RowDefinition { Height = new GridLength(1 - workersShare, GridUnitType.Star), MinHeight = 80 };
            right.RowDefinitions.Add(_workersRow);
            right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(SplitterSize) });
            right.RowDefinitions.Add(_passesRow);

            var workersPane = new DockPanel { LastChildFill = true };
            AddTop(workersPane, BuildHeading(_workersHeading, "workers-window", () => _module.Hooks.OpenWorkersWindow?.Invoke()));
            workersPane.Children.Add(_workersList);
            right.Children.Add(workersPane);

            GridSplitter rowSplitter = CreateSplitter(vertical: false, "Resize workers and passes");
            Grid.SetRow(rowSplitter, 1);
            right.Children.Add(rowSplitter);

            var passesPane = new DockPanel { LastChildFill = true };
            KitChipStrip passesHeading = CreateChips("passes-heading", "Recent passes", () => new[]
            {
                new KitChip("passes", string.Empty, "Recent Passes") { ToolTip = "The last 30 finished passes." }
            });
            AddTop(passesPane, BuildHeading(passesHeading, "passes-window", () => _module.Hooks.OpenPassesWindow?.Invoke()));
            passesPane.Children.Add(_passesList);
            Grid.SetRow(passesPane, 2);
            right.Children.Add(passesPane);
            Grid.SetColumn(right, 2);
            main.Children.Add(right);

            // Bottom: command log.
            _logSplitter = CreateSplitter(vertical: false, "Resize the command log");
            Grid.SetRow(_logSplitter, 1);
            body.Children.Add(_logSplitter);
            var log = new DockPanel { LastChildFill = true };
            _console = module.ConsoleHost.CreateConsoleElement(out Action openLogSearch);
            _logBar = CreateBar("log", "Command log actions", BuildLogCommands(openLogSearch));
            AddTop(log, new KitBarSurface(hairlineAtTop: true) { Child = _logBar });
            log.Children.Add(_console);
            Grid.SetRow(log, 2);
            body.Children.Add(log);

            columnSplitter.DragCompleted += (_, _) => SaveLayout();
            rowSplitter.DragCompleted += (_, _) => SaveLayout();
            _logSplitter.DragCompleted += (_, _) =>
                _host.SetConsoleHeight((int)Math.Round(Math.Max(0, _logRow.ActualHeight - LogBarAllowance)), persist: true);

            ApplyConsoleLayout();
            ShowTab(_activeTab, persist: false);

            _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(8) };
            _timer.Tick += (_, _) =>
            {
                if (_host.AutoRefresh && IsVisible && PQShell.Modern.Host.ShellActivity.OnScreen)
                {
                    _ = RefreshAllAsync();
                }
            };
            Loaded += OnLoaded;
            Unloaded += OnUnloaded;
        }

        private void OnLoaded(object sender, RoutedEventArgs e)
        {
            _coordinator.Steering.Changed -= OnSteeringChanged;
            _coordinator.Steering.Changed += OnSteeringChanged;
            _module.Resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _module.Resolver.ThemeOrScaleChanged += OnAppearanceChanged;
            _host.AutoRefreshChanged -= OnAutoRefreshChanged;
            _host.AutoRefreshChanged += OnAutoRefreshChanged;
            _coordinator.Console.LogChanged -= OnLogChanged;
            _coordinator.Console.LogChanged += OnLogChanged;
            OnAppearanceChanged(this, EventArgs.Empty);
            ApplyConsoleLayout();
            PQShell.Modern.Data.TicketLedgerSource.Changed -= OnLedgerChanged;
            PQShell.Modern.Data.TicketLedgerSource.Changed += OnLedgerChanged;
            _timer.Start();
            _ = RefreshAllAsync();
            if (!_releasesRequested && _activeTab != TabReleases && _coordinator.Steering.LastReleases == null)
            {
                _releasesRequested = true;
                _ = LoadReleasesForProjectsAsync();
            }
        }

        private void OnUnloaded(object sender, RoutedEventArgs e)
        {
            _timer.Stop();
            PQShell.Modern.Data.TicketLedgerSource.Changed -= OnLedgerChanged;
            _coordinator.Steering.Changed -= OnSteeringChanged;
            _module.Resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _host.AutoRefreshChanged -= OnAutoRefreshChanged;
            _coordinator.Console.LogChanged -= OnLogChanged;
        }

        // The timer covers runs and workers; a ticket change told by the program refreshes at once.
        private void OnLedgerChanged()
        {
            Dispatcher.BeginInvoke(DispatcherPriority.Background, new Action(() =>
            {
                if (_host.AutoRefresh && IsVisible && PQShell.Modern.Host.ShellActivity.OnScreen) _ = RefreshAllAsync();
            }));
        }

        // The button carries the line count. Commands write to the log from any thread, often many lines at once.
        private void OnLogChanged(object? sender, EventArgs e)
        {
            if (System.Threading.Interlocked.Exchange(ref _logBarPending, 1) == 0)
            {
                Dispatcher.BeginInvoke(DispatcherPriority.Background, new Action(() =>
                {
                    System.Threading.Interlocked.Exchange(ref _logBarPending, 0);
                    _logBar.Refresh();
                }));
            }
        }

        // Last build and GitHub of the Projects table come from 'pq releases', which is too slow for the timer.
        private async Task LoadReleasesForProjectsAsync()
        {
            try
            {
                await Task.Run(() => _coordinator.RefreshReleasesAsync()).ConfigureAwait(true);
                await RefreshAllAsync().ConfigureAwait(true);
            }
            catch (Exception ex)
            {
                _coordinator.Console.Append($"Release ledger read failed: {ex.Message}", CommandLogTone.Warning);
            }
        }

        // The Releases table is read once when it is first shown, on its own: the other tables do not wait for it.
        private async Task ReadReleasesTableAsync()
        {
            if (_releasesTableRead || !_tabLists.TryGetValue(TabReleases, out KitList? releases))
            {
                return;
            }
            _releasesTableRead = true;
            try
            {
                await releases.RefreshAsync().ConfigureAwait(true);
            }
            catch (Exception ex)
            {
                PqDataTableHost.NotifyLoadFailed("dashboard.releases", ex);
            }
        }

        private async Task RefreshAllAsync()
        {
            if (_activeTab == TabReleases)
            {
                _ = ReadReleasesTableAsync();
            }
            if (_refreshing)
            {
                _refreshAgain = true;
                return;
            }
            _refreshing = true;
            try
            {
                do
                {
                    _refreshAgain = false;
                    // Side by side: one after another left the tables empty for a moment on every visit.
                    Task<PortfolioSnapshot> snapshot = Task.Run(() => _coordinator.DataService.GetSnapshotAsync(recentPassLimit: 1));
                    var reads = new List<Task> { snapshot };
                    // Releases are re-read only on request: every read starts 'pq releases'.
                    if (_activeTab != TabReleases && _tabLists.TryGetValue(_activeTab, out KitList? active))
                    {
                        reads.Add(active.RefreshAsync());
                    }
                    reads.Add(_workersList.RefreshAsync());
                    reads.Add(_passesList.RefreshAsync());
                    await Task.WhenAll(reads).ConfigureAwait(true);
                    _snapshot = await snapshot.ConfigureAwait(true);
                    UpdateChrome();
                    RefreshStatusWhenWorkersChanged();
                }
                while (_refreshAgain);
            }
            catch (Exception ex)
            {
                // The next tick tries again; the screen keeps the last good values.
                PqDataTableHost.NotifyLoadFailed("dashboard", ex);
            }
            finally
            {
                _refreshing = false;
            }
        }

        // The shell reads its status text again only when told to; tell it when the workers changed.
        private void RefreshStatusWhenWorkersChanged()
        {
            string state = PqDashboardFormatters.FormatWorkerBanner(_snapshot.StopState, _snapshot.Workers).Text;
            if (!string.Equals(state, _workersState, StringComparison.Ordinal))
            {
                _workersState = state;
                _module.Hooks.RefreshStatus?.Invoke();
            }
        }

        private void UpdateChrome()
        {
            ApplyConsoleLayout();
            _statusChips.Refresh();
            _workersHeading.Refresh();
            foreach (KitCommandBar bar in _bars)
            {
                bar.Refresh();
            }
        }

        // ---- Toolbar -------------------------------------------------------------------------------

        private KitCommand[] BuildToolbarCommands()
        {
            return new[]
            {
                new KitCommand("dashboard.start", "Start worker", ctx => Report(ctx, _module.Hooks.Workers.StartWorker()))
                {
                    Glyph = "action.play",
                    Rank = CommandRank.Primary,
                    Place = CommandPlace.Bar,
                    Description = "Start one more portfolio worker ('pq start'); it takes the next free slot."
                },
                new KitCommand("dashboard.start-menu", "Start..", _ => Task.CompletedTask)
                {
                    Glyph = "action.play",
                    Place = CommandPlace.Bar,
                    Submenu = BuildStartCommands,
                    Description = "Start one pass, drain the queue, or start a worker for one project."
                },
                new KitCommand("dashboard.stop", "Stop workers", ctx => StopAsync(ctx, "drain",
                    "Stop requested: each worker finishes its current ticket and takes no new one."))
                {
                    Glyph = "action.stop",
                    Place = CommandPlace.Bar,
                    StartsGroup = true,
                    Description = "Every worker finishes its current ticket and takes no new one ('pq stop -Level drain')."
                },
                new KitCommand("dashboard.kill", "Force kill", ctx => StopAsync(ctx, "kill",
                    "Force kill requested: every worker is terminated now."))
                {
                    Glyph = "action.stop",
                    Rank = CommandRank.Destructive,
                    Place = CommandPlace.Bar,
                    Description = "Terminate every worker now ('pq stop -Level kill'). Tickets in flight are abandoned.",
                    Confirm = _ => DashboardUiHelpers.BuildStopConfirmDialog(
                        "dashboard.kill.confirm",
                        "Force kill all workers",
                        "Terminate every worker now? Each ticket in flight is abandoned mid-pass.",
                        "kill",
                        destructive: true,
                        confirmCaption: "Force kill")
                },
                new KitCommand("dashboard.pause", "Pause", ctx => WorkerCommandAsync(ctx, () => _coordinator.PauseAsync()))
                {
                    Glyph = "action.pause",
                    Place = CommandPlace.Bar,
                    Visible = () => !_snapshot.StopState.Paused,
                    Description = "No worker starts a new pass; passes in flight finish ('pq pause')."
                },
                new KitCommand("dashboard.resume", "Resume", ctx => WorkerCommandAsync(ctx, () => _coordinator.ResumeAsync()))
                {
                    Glyph = "action.play",
                    Place = CommandPlace.Bar,
                    Visible = () => _snapshot.StopState.Paused,
                    Description = "Workers take new passes again ('pq resume')."
                },
                Shell("dashboard.questions", "Answer questions", "pq.inbox",
                    "Open the tickets that wait for your answer.",
                    h => h.OpenQuestions,
                    startsGroup: true,
                    liveCaption: () =>
                    {
                        int open = _module.Projects.OpenQuestionCount;
                        return open > 0
                            ? string.Format(CultureInfo.InvariantCulture, "Answer questions ({0})", open)
                            : "Answer questions";
                    }),
                Shell("dashboard.new-spec", "New Spec..", "action.add", "Write a new ticket.", h => h.OpenNewSpec),
                new KitCommand("dashboard.dictate", "Dictate", _ => _module.Hooks.DictateAsync?.Invoke() ?? Task.CompletedTask)
                {
                    Glyph = "action.mic",
                    Place = CommandPlace.Bar,
                    Description = "Dictate a new ticket."
                },
                Shell("dashboard.problems", "Problems", "status.warning", "Open problems of all projects.",
                    h => h.OpenReport == null ? null : () => h.OpenReport(ReportViewKind.OpenProblems), startsGroup: true),
                Shell("dashboard.report", "Report", "action.report", "What the workers did today.",
                    h => h.OpenReport == null ? null : () => h.OpenReport(ReportViewKind.DailyReport)),
                new KitCommand("dashboard.charts", "Charts", ctx => ExportAsync(ctx, _module.Hooks.ExportChartsAsync))
                {
                    Glyph = "pq.telemetry",
                    Place = CommandPlace.Bar,
                    Description = "Build the charts page and open it in the browser."
                },
                new KitCommand("dashboard.stats", "Stats", ctx => ExportAsync(ctx, _module.Hooks.ExportStatsAsync))
                {
                    Glyph = "pq.telemetry",
                    Place = CommandPlace.Bar,
                    Description = "Build the project statistics page and open it in the browser."
                },
                Shell("dashboard.providers", "Providers..", "action.providers", "Choose which AI providers may work.",
                    h => h.OpenProviders, startsGroup: true),
                Shell("dashboard.limits", "Limits..", "action.limits", "Usage limits of each provider.", h => h.OpenProviderLimits),
                Shell("dashboard.sessions", "Sessions", "pq.terminal", "Open the terminal sessions.",
                    h => h.OpenModule == null ? null : () => h.OpenModule(PqSurfaceIds.TerminalDeck), startsGroup: true),
                Shell("dashboard.workspaces", "Workspaces", "pq.workspace", "Open Project Workspace.",
                    h => h.OpenModule == null ? null : () => h.OpenModule(PqSurfaceIds.ProjectWorkspace)),
                new KitCommand("dashboard.more", "Tools", _ => Task.CompletedTask)
                {
                    Glyph = "app.settings",
                    Place = CommandPlace.Bar,
                    Submenu = BuildToolCommands,
                    Description = "Register a project, check the setup, grade routes, voice, theme, guide, about."
                }
            };
        }

        private KitCommand[] BuildStartCommands()
        {
            var commands = new List<KitCommand>
            {
                new KitCommand("dashboard.start.one-pass", "1 Pass", ctx => Report(ctx, _module.Hooks.Workers.StartSinglePass()))
                {
                    Glyph = "action.play",
                    Description = "Run one ticket pass and stop ('pq start -MaxTickets 1')."
                },
                new KitCommand("dashboard.start.drain", "Drain", ctx => Report(ctx, _module.Hooks.Workers.StartDrain()))
                {
                    Glyph = "action.play",
                    Description = "Process every ready ticket until the queue is empty ('pq start -Drain')."
                }
            };
            bool first = true;
            foreach (PortfolioRepoItem repo in _snapshot.Repositories
                .Where(r => r.Enabled)
                .OrderByDescending(r => r.RunnableRows > 0 && !r.IsHeld)
                .ThenBy(r => r.Rank))
            {
                string key = repo.Key;
                commands.Add(new KitCommand(
                    "dashboard.start.project." + key,
                    repo.IsHeld ? $"{key} - on hold" : $"{key} - {repo.RunnableRows} ready",
                    ctx => Report(ctx, _module.Hooks.Workers.StartWorker(new ObservatoryJumpTarget { Repo = key })))
                {
                    StartsGroup = first
                });
                first = false;
            }
            return commands.ToArray();
        }

        private KitCommand[] BuildToolCommands()
        {
            return new[]
            {
                Shell("dashboard.tools.register", "Register project..", "action.register", "Add a project folder to the portfolio.", h => h.OpenRegisterProject),
                Shell("dashboard.tools.doctor", "Doctor..", "action.doctor", "Check the setup of the portfolio.", h => h.OpenDoctor),
                Shell("dashboard.tools.routes", "Grade routes..", "action.routes", "Which model takes which ticket grade.", h => h.OpenGradeRoutes),
                Shell("dashboard.tools.health", "Health Hub", "pq.health", "Open the health page.",
                    h => h.OpenModule == null ? null : () => h.OpenModule(PqSurfaceIds.HealthHub), startsGroup: true),
                Shell("dashboard.tools.voice", "Voice settings", "app.settings", "Open the Appearance page with the voice settings.",
                    h => h.OpenModule == null ? null : () => h.OpenModule(PqSurfaceIds.Appearance)),
                Shell("dashboard.tools.theme", "Theme", "action.theme", "Switch between System, Light and Dark.",
                    h => h.CycleTheme, liveCaption: () => "Theme: " + _host.ThemeMode),
                Shell("dashboard.tools.guide", "Guide", "app.help", "Open the help of this page.", h => h.OpenGuide, startsGroup: true),
                Shell("dashboard.tools.about", "About", "app.info", "Version and paths of the program.", h => h.OpenAbout)
            };
        }

        // ---- Steering row --------------------------------------------------------------------------

        private KitCommand[] BuildSteeringCommands()
        {
            return new[]
            {
                new KitCommand("dashboard.pin-top", "Pin Top", ctx => SteerAsync(ctx,
                    () => _coordinator.SteerPinTopAsync(_target.Text, _snapshot.Repositories, _snapshot.QueueOrder)))
                {
                    Glyph = "action.pin",
                    Place = CommandPlace.Bar,
                    Description = "Put the ticket first in its project's queue."
                },
                new KitCommand("dashboard.run-now", "Run now", ctx => SteerAsync(ctx,
                    () => _coordinator.RunTicketNowAsync(_target.Text, _snapshot.Repositories)))
                {
                    Glyph = "action.play",
                    Place = CommandPlace.Bar,
                    Description = "Run one pass on the ticket now ('pq start -Ticket repo:id')."
                },
                new KitCommand("dashboard.hold", "Hold", ctx => SteerAsync(ctx,
                    () => _coordinator.SteerHoldAsync(_target.Text, _snapshot.Repositories)))
                {
                    Glyph = "action.hold",
                    Place = CommandPlace.Bar,
                    StartsGroup = true,
                    Description = "Workers leave this ticket or project alone until you release it."
                },
                new KitCommand("dashboard.release", "Release", ctx => SteerAsync(ctx,
                    () => _coordinator.SteerReleaseAsync(_target.Text, _snapshot.Repositories)))
                {
                    Glyph = "action.release",
                    Place = CommandPlace.Bar,
                    Description = "Remove the hold from this ticket or project."
                },
                new KitCommand("dashboard.up", "Up", ctx => MoveAsync(ctx, -1))
                {
                    Glyph = "action.up",
                    Place = CommandPlace.Bar,
                    StartsGroup = true,
                    Description = "Move the ticket one row up, or the project one rank up."
                },
                new KitCommand("dashboard.down", "Down", ctx => MoveAsync(ctx, 1))
                {
                    Glyph = "action.down",
                    Place = CommandPlace.Bar,
                    Description = "Move the ticket one row down, or the project one rank down."
                },
                new KitCommand("dashboard.queue", "Queue", _ => Task.CompletedTask)
                {
                    Glyph = "pq.inbox",
                    Place = CommandPlace.Bar,
                    StartsGroup = true,
                    Submenu = BuildQueueCommands,
                    Description = "Sort the queue, preview the plan, or open the queue file."
                }
            };
        }

        private KitCommand[] BuildQueueCommands()
        {
            return new[]
            {
                new KitCommand("dashboard.queue.sort", "Sort", ctx => SteerAsync(ctx, () => _coordinator.ArrangeQueueAsync()))
                {
                    Glyph = "action.density",
                    Description = "Line the queue file up by project rank ('pq arrange')."
                },
                new KitCommand("dashboard.queue.preview", "Preview plan", PreviewPlanAsync)
                {
                    Glyph = "action.preview",
                    Description = "Work out which tickets run next ('pq dry-run -All -Json')."
                },
                new KitCommand("dashboard.queue.open", "Open queue file", OpenQueueFileAsync)
                {
                    Glyph = "action.open",
                    Description = "Sync and open PORTFOLIO_QUEUE.md ('pq queue')."
                }
            };
        }

        private async Task PreviewPlanAsync(CommandContext ctx)
        {
            PortfolioDryRunSnapshot plan = await _coordinator.RunDryRunPreviewAsync().ConfigureAwait(true);
            if (!plan.Ok)
            {
                Warn(plan.ErrorText);
            }
            await RefreshAllAsync().ConfigureAwait(true);
        }

        private async Task OpenQueueFileAsync(CommandContext ctx)
        {
            OpenPortfolioQueueResult result = await _coordinator.OpenPortfolioQueueAsync(
                confirmInitAsync: async queuePath =>
                {
                    DialogOutcome outcome = await _session.ShowAsync(QueuePanelModule.BuildInitQueueConfirmDialog(queuePath)).ConfigureAwait(true);
                    return outcome.IsAffirmative;
                }).ConfigureAwait(true);
            if (result.Outcome == OpenPortfolioQueueOutcome.Failed)
            {
                Warn(result.Message);
            }
            await RefreshAllAsync().ConfigureAwait(true);
        }

        private async Task MoveAsync(CommandContext ctx, int delta)
        {
            if (!_coordinator.Steering.ResolveTarget(_target.Text, _snapshot.Repositories, requireTicket: false, out string target, out string error))
            {
                Warn(error);
                return;
            }
            await SteerAsync(ctx, () => target.Contains(':')
                ? _coordinator.SteerMoveRowAsync(target, delta < 0 ? "Up" : "Down", null, _snapshot.QueueOrder)
                : _coordinator.MoveProjectRankAsync(_snapshot.Repositories, target, delta)).ConfigureAwait(true);
        }

        private async Task SteerAsync(CommandContext ctx, Func<Task<PortfolioCliResult>> action)
        {
            _ = ctx;
            PortfolioCliResult result = await action().ConfigureAwait(true);
            if (!result.Success)
            {
                Warn(result.Message);
            }
            await RefreshAllAsync().ConfigureAwait(true);
        }

        // ---- Worker actions ------------------------------------------------------------------------

        private Task Report(CommandContext ctx, ObservatoryJumpResult result)
        {
            _ = ctx;
            _session.Notify(result.Message, result.Handled ? Tone.Ok : Tone.Warning);
            _module.Hooks.RefreshStatus?.Invoke();
            return Task.CompletedTask;
        }

        private async Task StopAsync(CommandContext ctx, string level, string requested)
        {
            _ = ctx;
            PortfolioCliResult result = await _coordinator.StopPortfolioAsync(level).ConfigureAwait(true);
            if (result.Success)
            {
                _session.Notify(requested, Tone.Ok);
            }
            else
            {
                // 'pq stop' answers 3 when there is no worker to stop.
                Warn(result.ExitCode == 3 ? "No worker is running - nothing to stop." : result.Message);
            }
            _module.Hooks.RefreshStatus?.Invoke();
            await RefreshAllAsync().ConfigureAwait(true);
        }

        private async Task WorkerCommandAsync(CommandContext ctx, Func<Task<PortfolioCliResult>> action)
        {
            await SteerAsync(ctx, action).ConfigureAwait(true);
            _module.Hooks.RefreshStatus?.Invoke();
        }

        private async Task ExportAsync(CommandContext ctx, Func<Task<PortfolioCliResult>>? export)
        {
            _ = ctx;
            if (export == null)
            {
                return;
            }
            PortfolioCliResult result = await export().ConfigureAwait(true);
            if (!result.Success)
            {
                Warn(result.Message);
            }
        }

        private void Warn(string? message)
        {
            string line = FilePortfolioDataService.StripAnsi(message ?? string.Empty)
                .Split('\n')
                .Select(l => l.Trim())
                .FirstOrDefault(l => l.Length > 0) ?? "The command failed - see the Command Log.";
            _session.Notify(line.Length > 240 ? line.Substring(0, 238) + ".." : line, Tone.Warning);
        }

        // ---- Chips ---------------------------------------------------------------------------------

        private KitChip[] BuildStatusChips()
        {
            var chips = new List<KitChip>();
            PortfolioStopState stop = _snapshot.StopState;
            if (stop.Paused || stop.GlobalStopPresent)
            {
                DashboardCue banner = PqDashboardFormatters.FormatWorkerBanner(stop, _snapshot.Workers);
                chips.Add(new KitChip("workers-state", string.Empty, banner.Text)
                {
                    Tone = DashboardUiHelpers.ToUiTone(banner.Tone)
                });
            }
            chips.Add(new KitChip("next-up", string.Empty, FormatNextUp())
            {
                ToolTip = "The tickets the workers take next. Click to work the plan out again.",
                Command = new KitCommand("dashboard.next-up", "Preview plan", PreviewPlanAsync)
            });
            string notice = _coordinator.Steering.LastPinRankNotice;
            if (!string.IsNullOrEmpty(notice))
            {
                chips.Add(new KitChip("pin-notice", string.Empty, notice + " [x]")
                {
                    Tone = Tone.Warning,
                    ToolTip = "Click to hide this note.",
                    Command = new KitCommand("dashboard.dismiss-notice", "Dismiss", _ =>
                    {
                        _coordinator.Steering.DismissPinNotice();
                        return Task.CompletedTask;
                    })
                });
            }
            return chips.ToArray();
        }

        private string FormatNextUp()
        {
            PortfolioDryRunSnapshot? plan = _coordinator.Steering.LastDryRun;
            if (plan == null || !plan.Ok)
            {
                return "Next up: click to work out the plan";
            }
            string next = string.Join(", ", plan.Rows
                .Where(w => string.Equals(w.State, "planned", StringComparison.OrdinalIgnoreCase))
                .Take(3)
                .Select(w => w.Target));
            return next.Length == 0 ? "Next up: nothing is ready" : "Next up: " + next;
        }

        private KitChip[] BuildWorkersHeading()
        {
            int live = _snapshot.Workers.Count(w => w.Alive);
            return new[]
            {
                new KitChip("workers", string.Empty, string.Format(CultureInfo.InvariantCulture, "Active Workers ({0})", live))
                {
                    Tone = live > 0 ? Tone.Ok : Tone.Neutral
                }
            };
        }

        private KitCommand[] BuildTabCommands()
        {
            return new[]
            {
                TabCommand(TabProjects, "Projects", "Every registered project with its counts."),
                TabCommand(TabQueue, "Queue", "The tickets of all projects in the order the workers take them."),
                TabCommand(TabReleases, "Releases", "The last build of each project and where it is published.")
            };
        }

        private KitCommand TabCommand(string tab, string caption, string description)
        {
            return new KitCommand("dashboard.tab." + tab, caption, _ =>
            {
                ShowTab(tab, persist: true);
                return RefreshAllAsync();
            })
            {
                Place = CommandPlace.Bar,
                Checked = () => _activeTab == tab,
                Description = description
            };
        }

        // ---- Tables --------------------------------------------------------------------------------

        private void ShowTab(string tab, bool persist)
        {
            _activeTab = tab;
            if (!_tabLists.ContainsKey(tab))
            {
                KitList created = tab switch
                {
                    TabQueue => CreateQueueList(),
                    TabReleases => CreateReleasesList(),
                    _ => CreateProjectsList()
                };
                _tabLists[tab] = created;
                _tabHost.Children.Add(created);
            }
            foreach (KeyValuePair<string, KitList> pair in _tabLists)
            {
                pair.Value.Visibility = pair.Key == tab ? Visibility.Visible : Visibility.Collapsed;
            }
            _tabBar.Refresh();
            if (persist)
            {
                SaveLayout();
            }
        }

        private KitList CreateProjectsList()
        {
            (PqDataTableHost<PortfolioRepoItem> table, ListSpec<PortfolioRepoItem> spec) =
                _module.Projects.BuildProjectsTable(_contextKey, _module.Metrics);
            KitList list = CreateList(table, spec);
            FollowCursor(list, key => _coordinator.Steering.SelectProject(key));
            return list;
        }

        private KitList CreateQueueList()
        {
            (PqDataTableHost<QueueDisplayRow> table, ListSpec<QueueDisplayRow> spec) =
                _module.Queue.BuildQueueTable(_contextKey, forDashboard: true);
            spec.Commands = spec.Commands?.Where(c => !QueueWideCommands.Contains(c.Id, StringComparer.Ordinal)).ToArray();
            KitList list = CreateList(table, spec);
            FollowCursor(list, key =>
            {
                string[] target = QueueDisplayRow.TargetOfKey(key).Split(new[] { ':' }, 2);
                _coordinator.Steering.SelectTicket(target[0], target.Length > 1 ? target[1] : null);
            });
            return list;
        }

        private KitList CreateReleasesList()
        {
            (PqDataTableHost<PortfolioReleaseRepoItem> table, ListSpec<PortfolioReleaseRepoItem> spec) =
                _module.Releases.BuildReleasesTable(_contextKey, forDashboard: true);
            KitList list = CreateList(table, spec);
            FollowCursor(list, key => _coordinator.Steering.SelectProject(key));
            return list;
        }

        private KitList CreateList<TRow>(PqDataTableHost<TRow> table, ListSpec<TRow> spec)
        {
            // The steering row and the toolbar carry the buttons, so row commands live in the row menu.
            foreach (KitCommand command in spec.Commands ?? Array.Empty<KitCommand>())
            {
                command.Place = CommandPlace.RowMenu;
            }
            KitList list = table.CreateKitList(spec, _session);
            table.State.StateChanged += (_, _) =>
            {
                foreach (string id in table.State.ColumnOrder)
                {
                    bool visible = table.State.IsColumnVisible(id);
                    if (list.IsColumnVisible(id) != visible)
                    {
                        list.SetColumnVisible(id, visible);
                    }
                }
            };
            return list;
        }

        // Only the user's own move sets the target; a refresh that restores the cursor must not.
        private static void FollowCursor(KitList list, Action<string> select)
        {
            string last = string.Empty;
            list.CursorChanged += (_, _) =>
            {
                string key = list.Selection.CursorKey ?? string.Empty;
                if (key.Length == 0 || key == last || !(list.IsKeyboardFocusWithin || list.IsMouseOver))
                {
                    return;
                }
                last = key;
                select(key);
            };
        }

        private void OpenActiveTabWindow()
        {
            switch (_activeTab)
            {
                case TabQueue:
                    _module.Hooks.OpenQueueWindow?.Invoke();
                    break;
                case TabReleases:
                    _module.Hooks.OpenModuleWindow?.Invoke(PqSurfaceIds.Releases);
                    break;
                default:
                    _module.Hooks.OpenModuleWindow?.Invoke(PqSurfaceIds.ProjectWorkspace);
                    break;
            }
        }

        // ---- Command log ---------------------------------------------------------------------------

        private KitCommand[] BuildLogCommands(Action openLogSearch)
        {
            CommandLogConsoleController console = _coordinator.Console;
            return new[]
            {
                new KitCommand("dashboard.log.toggle", "Command Log", _ =>
                {
                    console.ToggleCollapsed();
                    _host.SetConsoleCollapsed(console.IsCollapsed, persist: true);
                    ApplyConsoleLayout();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.console",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => console.HeaderCaption,
                    Checked = () => !console.IsCollapsed,
                    Description = "Show or hide the command log."
                },
                new KitCommand("dashboard.log.live", "Live updates", _ =>
                {
                    _host.SetAutoRefresh(!_host.AutoRefresh);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    StartsGroup = true,
                    LiveCaption = () => _host.AutoRefresh ? "Live updates: on" : "Live updates: off",
                    Checked = () => _host.AutoRefresh,
                    Description = "Read the tables again every 4 seconds."
                },
                new KitCommand("dashboard.log.refresh", "Refresh", async _ =>
                {
                    if (_activeTab == TabReleases && _tabLists.TryGetValue(TabReleases, out KitList? releases))
                    {
                        await releases.RefreshAsync().ConfigureAwait(true);
                    }
                    await RefreshAllAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    Description = "Read the tables again now."
                },
                new KitCommand("dashboard.log.find", "Find", _ =>
                {
                    openLogSearch();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.search",
                    Place = CommandPlace.Bar,
                    StartsGroup = true,
                    Visible = () => !console.IsCollapsed,
                    Description = "Show only the log lines with a text."
                },
                new KitCommand("dashboard.log.copy", "Copy", _ =>
                {
                    string text = console.FormatCopyText();
                    if (!string.IsNullOrEmpty(text))
                    {
                        Clipboard.SetText(text);
                    }
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.copy",
                    Place = CommandPlace.Bar,
                    Description = "Copy the whole command log."
                },
                new KitCommand("dashboard.log.clear", "Clear", _ =>
                {
                    console.Clear();
                    UpdateChrome();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.clear",
                    Place = CommandPlace.Bar,
                    Description = "Empty the command log."
                },
                Shell("dashboard.log.window", "Open window", "action.tearoff", "Open the command log in its own window.", h => h.OpenConsoleWindow),
                new KitCommand("dashboard.log.folder", "Portfolio folder", _ =>
                {
                    PqShellLauncher.OpenFolder(_coordinator.DataService.PortfolioRoot, console);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.open",
                    Place = CommandPlace.Bar,
                    StartsGroup = true,
                    Description = _coordinator.DataService.PortfolioRoot
                }
            };
        }

        private void ApplyConsoleLayout()
        {
            bool open = !_coordinator.Console.IsCollapsed;
            bool shown = _console.Visibility == Visibility.Visible && _logRow.Height.IsAbsolute;
            if (open == shown)
            {
                return;
            }
            _console.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
            _logSplitter.Visibility = _console.Visibility;
            _logSplitterRow.Height = new GridLength(open ? SplitterSize : 0);
            _logRow.MinHeight = open ? LogBarAllowance * 2 : 0;
            _logRow.Height = open ? new GridLength(_host.ConsoleHeight + LogBarAllowance) : GridLength.Auto;
        }

        // ---- Building blocks -----------------------------------------------------------------------

        private KitCommand Shell(
            string id,
            string caption,
            string glyph,
            string description,
            Func<DashboardShellHooks, Action?> pick,
            bool startsGroup = false,
            Func<string>? liveCaption = null)
        {
            var command = new KitCommand(id, caption, _ =>
            {
                pick(_module.Hooks)?.Invoke();
                return Task.CompletedTask;
            })
            {
                Glyph = glyph,
                Place = CommandPlace.Bar,
                StartsGroup = startsGroup,
                Description = description
            };
            if (liveCaption != null)
            {
                command.LiveCaption = liveCaption;
            }
            return command;
        }

        private KitCommandBar CreateBar(string id, string name, KitCommand[] commands)
        {
            var bar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), _session))
            {
                Wraps = true
            };
            AutomationProperties.SetName(bar, name);
            AutomationProperties.SetAutomationId(bar, "pq.dashboard." + id);
            _bars.Add(bar);
            return bar;
        }

        private static KitChipStrip CreateChips(string id, string name, Func<KitChip[]> build)
        {
            var strip = new KitChipStrip(build);
            AutomationProperties.SetName(strip, name);
            AutomationProperties.SetAutomationId(strip, "pq.dashboard." + id);
            return strip;
        }

        private KitBarSurface BuildHeading(UIElement heading, string id, Action openWindow)
        {
            var row = new DockPanel { LastChildFill = true };
            KitCommandBar bar = CreateBar(id, "Open in a window", new[]
            {
                new KitCommand("dashboard." + id, "Open window", _ =>
                {
                    openWindow();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.tearoff",
                    Place = CommandPlace.Bar,
                    Description = "Open this table in its own window."
                }
            });
            DockPanel.SetDock(bar, Dock.Right);
            row.Children.Add(bar);
            row.Children.Add(heading);
            return new KitBarSurface(hairlineAtTop: false) { Child = row };
        }

        private static void AddTop(DockPanel panel, UIElement element)
        {
            DockPanel.SetDock(element, Dock.Top);
            panel.Children.Add(element);
        }

        private GridSplitter CreateSplitter(bool vertical, string name)
        {
            var splitter = new GridSplitter
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                VerticalAlignment = VerticalAlignment.Stretch,
                ResizeDirection = vertical ? GridResizeDirection.Columns : GridResizeDirection.Rows,
                ResizeBehavior = GridResizeBehavior.PreviousAndNext,
                ShowsPreview = false,
                KeyboardIncrement = 20,
                Cursor = vertical ? Cursors.SizeWE : Cursors.SizeNS
            };
            AutomationProperties.SetName(splitter, name);
            _splitters.Add(splitter);
            return splitter;
        }

        // ---- State ---------------------------------------------------------------------------------

        private Dictionary<string, string> LoadLayout()
        {
            ListState state = _host.LoadListState(_contextKey, LayoutStateId);
            return state.Facets != null
                ? new Dictionary<string, string>(state.Facets, StringComparer.Ordinal)
                : new Dictionary<string, string>(StringComparer.Ordinal);
        }

        private void SaveLayout()
        {
            Dictionary<string, string> layout = LoadLayout();
            layout["tab"] = _activeTab;
            WriteShare(layout, "left", _leftColumn.ActualWidth, _rightColumn.ActualWidth);
            WriteShare(layout, "workers", _workersRow.ActualHeight, _passesRow.ActualHeight);
            _host.SaveListState(_contextKey, LayoutStateId, new ListState { Facets = layout });
        }

        private static double ReadShare(IReadOnlyDictionary<string, string> layout, string key, double fallback)
        {
            return layout.TryGetValue(key, out string? text)
                && double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out double share)
                && share > 0.05 && share < 0.95
                    ? share
                    : fallback;
        }

        private static void WriteShare(IDictionary<string, string> layout, string key, double first, double second)
        {
            if (first > 0 && second > 0)
            {
                layout[key] = (first / (first + second)).ToString("0.###", CultureInfo.InvariantCulture);
            }
        }

        private void OnSteeringChanged(object? sender, EventArgs e)
        {
            if (!Dispatcher.CheckAccess())
            {
                Dispatcher.BeginInvoke(new Action(() => OnSteeringChanged(sender, e)));
                return;
            }
            string target = _coordinator.Steering.SelectedTarget;
            if (!string.Equals(_target.Text.Trim(), target, StringComparison.Ordinal))
            {
                _syncingTarget = true;
                _target.Text = target;
                _syncingTarget = false;
            }
            _statusChips.Refresh();
        }

        private void OnAutoRefreshChanged(object? sender, EventArgs e)
        {
            Dispatcher.BeginInvoke(new Action(UpdateChrome));
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            foreach (GridSplitter splitter in _splitters)
            {
                splitter.Background = _module.Resolver.ResolveBrush(this, "Hairline");
            }
        }
    }
}
