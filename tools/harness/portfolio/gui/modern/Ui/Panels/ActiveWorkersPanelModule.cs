using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.CodeChanges;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.Tables;
using PQShell.Modern.Workbench;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui.Panels
{
    /// <summary>
    /// Modular Active Workers live monitoring panel (<see cref="IPqPanelModule"/>) with top-level
    /// Pause/Resume/Stop controls matching <c>lib/stop.ps1</c>, a combined Recent Passes view tab,
    /// and the collapsible ANSI-stripped command log console.
    /// </summary>
    public sealed class ActiveWorkersPanelModule : IPqPanelModule
    {
        private readonly PqKitHost _host;
        private readonly DashboardActionCoordinator _coordinator;
        private readonly CommandLogConsoleHost _consoleHost;
        private readonly PqModuleDescriptor _descriptor;
        private readonly ITicketWorkbenchOpener? _workbenchOpener;
        private readonly ICodeChangesNavigator? _codeChangesNavigator;
        private PortfolioStopState _latestStopState = new PortfolioStopState();
        private IReadOnlyList<PortfolioWorkerItem> _latestWorkers = Array.Empty<PortfolioWorkerItem>();
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;

        public ActiveWorkersPanelModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            DashboardActionCoordinator coordinator,
            CommandLogConsoleHost consoleHost,
            ITicketWorkbenchOpener? workbenchOpener = null,
            ICodeChangesNavigator? codeChangesNavigator = null)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _coordinator = coordinator ?? throw new ArgumentNullException(nameof(coordinator));
            _consoleHost = consoleHost ?? throw new ArgumentNullException(nameof(consoleHost));
            _workbenchOpener = workbenchOpener;
            _codeChangesNavigator = codeChangesNavigator;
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

        public PageContent GetOrCreateContent(PqModuleHostMode hostMode)
        {
            if (hostMode == PqModuleHostMode.TearOffWindow)
            {
                _tearOffContent ??= BuildPage("module." + Id);
                return _tearOffContent;
            }
            _tabContent ??= BuildPage(ModernShellWindow.MainWindowId);
            return _tabContent;
        }

        public WindowSpec CreateTearOffWindowSpec(PqKitHost host)
        {
            var delegateModule = new DelegatePqPanelModule(_descriptor, GetOrCreateContent);
            return delegateModule.CreateTearOffWindowSpec(host);
        }

        public void ResetView()
        {
            _tabContent = null;
            _tearOffContent = null;
        }

        internal (PqDataTableHost<PortfolioWorkerItem> Host, ListSpec<PortfolioWorkerItem> Spec) BuildWorkersTable(string contextKey, bool forDashboard = false)
        {
            PqTableColumnMeta[] workerMeta = PqDashboardColumns.GetWorkersColumns();
            if (forDashboard)
            {
                PqDashboardColumns.ShowByDefault(workerMeta, "title", "seen");
            }
            var wById = workerMeta.ToDictionary(m => m.Id, StringComparer.Ordinal);

            var workersTable = PqDataTableHost.Create(
                _host,
                contextKey,
                PqDashboardTableIds.Workers,
                "Active portfolio workers",
                new[]
                {
                    new PqTableColumn<PortfolioWorkerItem>(wById["slot"], w => w.Slot.ToString(CultureInfo.InvariantCulture))
                    {
                        Align = ColumnAlign.End,
                        SortKey = w => w.Slot
                    },
                    new PqTableColumn<PortfolioWorkerItem>(wById["state"], w => PqDashboardFormatters.FormatWorkerState(w, _latestStopState).Text)
                    {
                        Glyph = w => PqDashboardFormatters.FormatWorkerState(w, _latestStopState).GlyphId,
                        Tone = w => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatWorkerState(w, _latestStopState).Tone)
                    },
                    new PqTableColumn<PortfolioWorkerItem>(wById["target"], w =>
                    {
                        string pinLabel = w.FormatPinLabel();
                        return string.IsNullOrEmpty(pinLabel) ? w.Target : $"{w.Target} ({pinLabel})";
                    }),
                    new PqTableColumn<PortfolioWorkerItem>(wById["agent"], w => PqDashboardFormatters.FormatAgentModel(w.Agent, w.Model)),
                    new PqTableColumn<PortfolioWorkerItem>(wById["elapsed"], w => w.Alive ? w.Elapsed : "Stopped"),
                    new PqTableColumn<PortfolioWorkerItem>(wById["seen"], w => w.SeenMinutes.HasValue ? $"{w.SeenMinutes.Value}m ago" : string.Empty),
                    new PqTableColumn<PortfolioWorkerItem>(wById["title"], w => string.IsNullOrEmpty(w.Title) && w.Alive ? "idle - waiting for work" : w.Title),
                    new PqTableColumn<PortfolioWorkerItem>(wById["pid"], w => w.Pid.ToString(CultureInfo.InvariantCulture))
                    {
                        Align = ColumnAlign.End,
                        SortKey = w => w.Pid
                    }
                },
                w => w.Slot.ToString(CultureInfo.InvariantCulture),
                defaultSortColumn: "slot");

            var workerCommands = new[]
            {
                new KitCommand("workers.stop-drain", "Stop", async ctx =>
                {
                    string? slot = SelectedWorkerSlot(ctx);
                    if (slot == null) return;
                    await _coordinator.StopTargetAsync("drain", "worker", slot).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.pause",
                    Place = CommandPlace.Bar | CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Let the selected worker finish its current ticket, then exit without taking another ('pq stop -Worker <slot> -Level drain')."
                },
                new KitCommand("workers.stop-cancel", "Cancel stop", async ctx =>
                {
                    string? slot = SelectedWorkerSlot(ctx);
                    if (slot == null) return;
                    await _coordinator.CancelTargetStopAsync("worker", slot).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.play",
                    Place = CommandPlace.Bar | CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Cancel a pending stop file for the selected worker ('pq stop -Worker <slot> -Cancel')."
                },
                new KitCommand("workers.stop-pass", "Stop after pass", async ctx =>
                {
                    string? slot = SelectedWorkerSlot(ctx);
                    if (slot == null) return;
                    await _coordinator.StopTargetAsync("pass", "worker", slot).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.stop",
                    Place = CommandPlace.More,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Write STOP-worker__<slot> with level 'pass'."
                },
                new KitCommand("workers.stop-halt", "Abort", async ctx =>
                {
                    string? slot = SelectedWorkerSlot(ctx);
                    if (slot == null) return;
                    await _coordinator.StopTargetAsync("halt", "worker", slot).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.stop",
                    Place = CommandPlace.More | CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Cut off the running pass of the selected worker now ('pq stop -Worker <slot> -Level halt').",
                    Confirm = ctx => DashboardUiHelpers.BuildStopConfirmDialog(
                        "workers.halt.confirm",
                        "Abort worker",
                        $"Abort worker slot {SelectedWorkerSlot(ctx)} now? The running pass is cut off without finishing.",
                        "halt",
                        destructive: false,
                        confirmCaption: "Abort")
                },
                new KitCommand("workers.stop-kill", "Kill worker", async ctx =>
                {
                    string? slot = SelectedWorkerSlot(ctx);
                    if (slot == null) return;
                    await _coordinator.StopTargetAsync("kill", "worker", slot).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.stop",
                    Rank = CommandRank.Destructive,
                    Place = CommandPlace.More,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Confirm = ctx => DashboardUiHelpers.BuildStopConfirmDialog(
                        "workers.kill.confirm",
                        "Confirm force kill",
                        $"Forcibly terminate worker slot {SelectedWorkerSlot(ctx)}? The ticket in flight is abandoned mid-pass.",
                        "kill",
                        destructive: true)
                },
                DashboardUiHelpers.CreateOpenSpecCommand<PortfolioWorkerItem>(
                    "workers.open-spec",
                    _coordinator,
                    _coordinator.Console,
                    w => (w.Repository, w.Ticket),
                    _workbenchOpener),
                DashboardUiHelpers.CreateOpenExternalEditorCommand<PortfolioWorkerItem>(
                    "workers.open-external",
                    _coordinator,
                    _coordinator.Console,
                    w => (w.Repository, w.Ticket))
            };

            ListSpec<PortfolioWorkerItem> workersSpec = workersTable.BuildListSpec(
                LoadWorkersAsync,
                commands: workerCommands,
                emptyText: "No active workers",
                emptyDetail: "Start the portfolio runner to observe live worker slots here.",
                filterText: w => $"{w.Slot} {w.Target} {w.FormatPinLabel()} {w.Agent} {w.Model} {w.Title}",
                rowTone: w => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatWorkerState(w, _latestStopState).Tone),
                defaultCommand: "workers.open-spec");

            return (workersTable, workersSpec);
        }

        private PageContent BuildPage(string contextKey)
        {
            (_, ListSpec<PortfolioWorkerItem> workersSpec) = BuildWorkersTable(contextKey);

            SettingGroup bannerGroup = new SettingGroup("workers.banner", "Worker controls")
            {
                InitiallyOpen = true,
                Collapsible = false,
                Rows = new SettingBase[]
                {
                    new InfoSetting("workers.state", "Dispatcher")
                    {
                        Value = () => PqDashboardFormatters.FormatWorkerBanner(_latestStopState, _latestWorkers).Text,
                        Tone = () => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatWorkerBanner(_latestStopState, _latestWorkers).Tone)
                    },
                    new ActionSetting("workers.controls", "PAUSE / STOP")
                    {
                        Commands = new[]
                        {
                            new KitCommand("workers.ctrl.pause", "Pause", async ctx =>
                            {
                                await _coordinator.PauseAsync().ConfigureAwait(true);
                                await ctx.Session.RefreshAsync().ConfigureAwait(true);
                            })
                            {
                                Glyph = "action.pause",
                                Visible = () => !_latestStopState.Paused
                            },
                            new KitCommand("workers.ctrl.resume", "Resume", async ctx =>
                            {
                                await _coordinator.ResumeAsync().ConfigureAwait(true);
                                await ctx.Session.RefreshAsync().ConfigureAwait(true);
                            })
                            {
                                Glyph = "action.play",
                                Visible = () => _latestStopState.Paused
                            },
                            new KitCommand("workers.ctrl.stop", "Stop", _ => Task.CompletedTask)
                            {
                                Glyph = "action.stop",
                                Submenu = () => DashboardUiHelpers.BuildStopSubmenuCommands("workers.ctrl.stop", _coordinator, null, _ => null)
                            }
                        }
                    }
                }
            };

            ListSpec<PortfolioPassItem> passesViewSpec = RecentPassesPanelModule.BuildPassesTableHost(_host, _coordinator, contextKey)
                .BuildListSpec(
                    ct => _coordinator.DataService.GetRecentPassesAsync(30, ct),
                    commands: RecentPassesPanelModule.BuildPassCommands(_coordinator, _workbenchOpener, _codeChangesNavigator),
                    emptyText: "No pass history yet",
                    filterText: p => $"{p.Repo}:{p.Id} {p.Outcome} {p.Agent} {p.Model}",
                    rowTone: p => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatPassOutcome(p.Outcome, p.Moved).Tone),
                    defaultCommand: "passes.open-spec");

            return new ListPage
            {
                List = workersSpec,
                ToolsInHeader = true,
                RefreshEvery = TimeSpan.FromSeconds(8),
                Above = new[] { bannerGroup },
                Views = new[]
                {
                    new ListPageView("workers", "Active Workers", workersSpec) { Glyph = "pq.workers" },
                    new ListPageView("recent-passes", "Recent Passes", passesViewSpec) { Glyph = "pq.telemetry" }
                },
                Shared = new[] { _consoleHost.BuildCollapsibleGroup() }
            };
        }

        private async Task<IReadOnlyList<PortfolioWorkerItem>> LoadWorkersAsync(CancellationToken ct)
        {
            _latestStopState = await _coordinator.DataService.GetStopStateAsync(ct).ConfigureAwait(false);
            IReadOnlyList<PortfolioWorkerItem> workers = await _coordinator.DataService.GetWorkersAsync(ct).ConfigureAwait(false);
            _latestWorkers = workers;
            return workers;
        }

        private static string? SelectedWorkerSlot(CommandContext ctx)
        {
            return ctx.SelectedRows.Count > 0 && ctx.SelectedRows[0] is PortfolioWorkerItem w
                ? w.Slot.ToString(CultureInfo.InvariantCulture)
                : null;
        }
    }
}
