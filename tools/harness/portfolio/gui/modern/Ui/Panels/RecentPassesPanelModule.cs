using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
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
    /// Modular Recent Passes live monitoring panel (<see cref="IPqPanelModule"/>) backed by
    /// <see cref="IPortfolioDataService"/> and <see cref="PqDataTableHost"/>.
    /// </summary>
    public sealed class RecentPassesPanelModule : IPqPanelModule
    {
        private readonly PqKitHost _host;
        private readonly DashboardActionCoordinator _coordinator;
        private readonly CommandLogConsoleHost _consoleHost;
        private readonly PqModuleDescriptor _descriptor;
        private readonly ITicketWorkbenchOpener? _workbenchOpener;
        private readonly ICodeChangesNavigator? _codeChangesNavigator;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;

        public RecentPassesPanelModule(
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

        internal static PqDataTableHost<PortfolioPassItem> BuildPassesTableHost(
            PqKitHost host,
            DashboardActionCoordinator coordinator,
            string contextKey,
            bool forDashboard = false)
        {
            _ = coordinator;
            PqTableColumnMeta[] meta = PqDashboardColumns.GetRecentPassesColumns();
            if (forDashboard)
            {
                PqDashboardColumns.ShowByDefault(meta, "finished", "cost", "exitCode");
            }
            var byId = meta.ToDictionary(m => m.Id, StringComparer.Ordinal);

            return PqDataTableHost.Create(
                host,
                contextKey,
                PqDashboardTableIds.RecentPasses,
                "Recent worker passes",
                new[]
                {
                    new PqTableColumn<PortfolioPassItem>(byId["ticket"], p => string.IsNullOrEmpty(p.Repo) ? p.Id : $"{p.Repo}:{p.Id}"),
                    new PqTableColumn<PortfolioPassItem>(byId["outcome"], p => PqDashboardFormatters.FormatPassOutcome(p.Outcome, p.Moved).Text)
                    {
                        Glyph = p => PqDashboardFormatters.FormatPassOutcome(p.Outcome, p.Moved).GlyphId,
                        Tone = p => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatPassOutcome(p.Outcome, p.Moved).Tone)
                    },
                    new PqTableColumn<PortfolioPassItem>(byId["move"], p =>
                        string.IsNullOrEmpty(p.StatusBefore) && string.IsNullOrEmpty(p.StatusAfter)
                            ? string.Empty
                            : $"{p.StatusBefore} -> {p.StatusAfter}"),
                    new PqTableColumn<PortfolioPassItem>(byId["agent"], p => PqDashboardFormatters.FormatAgentModel(p.Agent, p.Model)),
                    new PqTableColumn<PortfolioPassItem>(byId["seconds"], p => p.Seconds.ToString("0.0", CultureInfo.InvariantCulture))
                    {
                        Align = ColumnAlign.End,
                        SortKey = p => p.Seconds
                    },
                    new PqTableColumn<PortfolioPassItem>(byId["cost"], p => p.CostUsd.HasValue ? $"${p.CostUsd.Value.ToString("0.00", CultureInfo.InvariantCulture)}" : string.Empty)
                    {
                        Align = ColumnAlign.End
                    },
                    new PqTableColumn<PortfolioPassItem>(byId["exitCode"], p => p.ExitCode >= 0 ? p.ExitCode.ToString(CultureInfo.InvariantCulture) : string.Empty)
                    {
                        Align = ColumnAlign.End,
                        SortKey = p => p.ExitCode
                    },
                    new PqTableColumn<PortfolioPassItem>(byId["finished"], p => FormatShortFinished(p.FinishedAt))
                },
                p => string.IsNullOrEmpty(p.Pass) ? $"{p.Repo}:{p.Id}:{p.FinishedAt}" : p.Pass);
        }

        internal static KitCommand[] BuildPassCommands(
            DashboardActionCoordinator coordinator,
            ITicketWorkbenchOpener? workbenchOpener = null,
            ICodeChangesNavigator? codeChangesNavigator = null)
        {
            return new[]
            {
                DashboardUiHelpers.CreateOpenSpecCommand<PortfolioPassItem>(
                    "passes.open-spec",
                    coordinator,
                    coordinator.Console,
                    p => (p.Repo, p.Id),
                    workbenchOpener),
                DashboardUiHelpers.CreateOpenExternalEditorCommand<PortfolioPassItem>(
                    "passes.open-external",
                    coordinator,
                    coordinator.Console,
                    p => (p.Repo, p.Id)),
                new KitCommand("passes.inspect-code-changes", "Inspect Code Changes", ctx =>
                {
                    if (ctx.SelectedRows.Count == 0 || ctx.SelectedRows[0] is not PortfolioPassItem pass || codeChangesNavigator == null)
                    {
                        return Task.CompletedTask;
                    }
                    if (!string.IsNullOrWhiteSpace(pass.Repo) && !string.IsNullOrWhiteSpace(pass.Id))
                    {
                        coordinator.Steering.SelectTicket(pass.Repo, pass.Id);
                    }
                    else if (!string.IsNullOrWhiteSpace(pass.Repo))
                    {
                        coordinator.Steering.SelectProject(pass.Repo);
                    }
                    codeChangesNavigator.FocusPass(pass);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.changes",
                    Place = CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Visible = () => codeChangesNavigator != null,
                    Description = "Open Code Changes scoped to this pass's repository, ticket, and timestamp."
                },
                new KitCommand("passes.select-steer", "Select for steering", ctx =>
                {
                    if (ctx.SelectedRows.Count == 0 || ctx.SelectedRows[0] is not PortfolioPassItem pass)
                    {
                        return Task.CompletedTask;
                    }
                    coordinator.Steering.SelectTicket(pass.Repo, pass.Id);
                    ctx.Session.Notify($"Steering target set to '{pass.Repo}:{pass.Id}'.", Tone.Info);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.pin",
                    Place = CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Set this pass's ticket as the active steering target."
                }
            };
        }

        private PageContent BuildPage(string contextKey)
        {
            PqDataTableHost<PortfolioPassItem> table = BuildPassesTableHost(_host, _coordinator, contextKey);
            return table.BuildListPage(
                ct => _coordinator.DataService.GetRecentPassesAsync(30, ct),
                commands: BuildPassCommands(_coordinator, _workbenchOpener, _codeChangesNavigator),
                emptyText: "No pass history yet",
                emptyDetail: "Completed worker passes from runs.jsonl and runs-*.jsonl appear here.",
                filterText: p => $"{p.Repo}:{p.Id} {p.Outcome} {p.Agent} {p.Model} {p.StatusBefore} {p.StatusAfter}",
                rowTone: p => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatPassOutcome(p.Outcome, p.Moved).Tone),
                defaultCommand: "passes.open-spec",
                refreshEvery: TimeSpan.FromSeconds(4),
                shared: new[] { _consoleHost.BuildCollapsibleGroup() });
        }

        private static string FormatShortFinished(string? raw)
        {
            if (string.IsNullOrEmpty(raw))
            {
                return string.Empty;
            }
            return raw.Length >= 16 ? raw.Substring(5, 11).Replace("T", " ") : raw;
        }
    }
}
