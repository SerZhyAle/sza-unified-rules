using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.Tables;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui.Panels
{
    /// <summary>
    /// Modular Projects dashboard panel (<see cref="IPqPanelModule"/>) backed by
    /// <see cref="IPortfolioDataService"/> and <see cref="PqDataTableHost"/>.
    /// </summary>
    public sealed class ProjectsPanelModule : IPqPanelModule
    {
        private readonly PqKitHost _host;
        private readonly DashboardActionCoordinator _coordinator;
        private readonly CommandLogConsoleHost _consoleHost;
        private readonly PqModuleDescriptor _descriptor;
        private List<PortfolioRepoItem> _lastRepos = new List<PortfolioRepoItem>();
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;

        public ProjectsPanelModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            DashboardActionCoordinator coordinator,
            CommandLogConsoleHost consoleHost)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _coordinator = coordinator ?? throw new ArgumentNullException(nameof(coordinator));
            _consoleHost = consoleHost ?? throw new ArgumentNullException(nameof(consoleHost));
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

        private PageContent BuildPage(string contextKey)
        {
            PqTableColumnMeta[] meta = PqDashboardColumns.GetProjectsColumns();
            var byId = meta.ToDictionary(m => m.Id, StringComparer.Ordinal);

            var table = PqDataTableHost.Create(
                _host,
                contextKey,
                PqDashboardTableIds.Projects,
                "Registered portfolio repositories",
                new[]
                {
                    new PqTableColumn<PortfolioRepoItem>(byId["key"], r => r.Key)
                    {
                        Secondary = r => r.IsHeld ? "[HELD]" : string.Empty,
                        Glyph = r => PqDashboardFormatters.FormatProjectStatus(r).GlyphId,
                        Tone = r => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatProjectStatus(r).Tone)
                    },
                    new PqTableColumn<PortfolioRepoItem>(byId["order"], r => (r.Index + 1).ToString(CultureInfo.InvariantCulture))
                    {
                        Align = ColumnAlign.End,
                        SortKey = r => r.Rank
                    },
                    new PqTableColumn<PortfolioRepoItem>(byId["state"], r => PqDashboardFormatters.FormatProjectStatus(r).Text)
                    {
                        Glyph = r => PqDashboardFormatters.FormatProjectStatus(r).GlyphId,
                        Tone = r => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatProjectStatus(r).Tone)
                    },
                    new PqTableColumn<PortfolioRepoItem>(byId["queued"], r => r.QueuedRows.ToString(CultureInfo.InvariantCulture))
                    {
                        Align = ColumnAlign.End,
                        SortKey = r => r.QueuedRows
                    },
                    new PqTableColumn<PortfolioRepoItem>(byId["runnable"], r => r.RunnableRows.ToString(CultureInfo.InvariantCulture))
                    {
                        Align = ColumnAlign.End,
                        SortKey = r => r.RunnableRows
                    },
                    new PqTableColumn<PortfolioRepoItem>(byId["role"], r => r.Role),
                    new PqTableColumn<PortfolioRepoItem>(byId["path"], r => r.Path)
                },
                r => r.Key,
                defaultSortColumn: "order");

            var commands = new[]
            {
                new KitCommand("projects.hold", "Hold project", async ctx =>
                {
                    string? key = SelectedRepoKey(ctx);
                    if (string.IsNullOrEmpty(key)) return;
                    await _coordinator.HoldOrReleaseRepoAsync(key, hold: true).ConfigureAwait(false);
                    await ctx.Session.RefreshAsync().ConfigureAwait(false);
                })
                {
                    Glyph = "action.hold",
                    Place = CommandPlace.Bar,
                    NeedsSelection = true,
                    SingleSelection = true,
                    CanRun = ctx => SelectedRepo(ctx) is { QueueHold: false },
                    Description = "Move this project under hold in PORTFOLIO_QUEUE.md."
                },
                new KitCommand("projects.release", "Release project", async ctx =>
                {
                    string? key = SelectedRepoKey(ctx);
                    if (string.IsNullOrEmpty(key)) return;
                    await _coordinator.HoldOrReleaseRepoAsync(key, hold: false).ConfigureAwait(false);
                    await ctx.Session.RefreshAsync().ConfigureAwait(false);
                })
                {
                    Glyph = "action.release",
                    Place = CommandPlace.Bar,
                    NeedsSelection = true,
                    SingleSelection = true,
                    CanRun = ctx => SelectedRepo(ctx) is { IsHeld: true },
                    Description = "Release the hold on this project and sync the queue."
                },
                new KitCommand("projects.up", "Move up", async ctx =>
                {
                    string? key = SelectedRepoKey(ctx);
                    if (string.IsNullOrEmpty(key)) return;
                    await _coordinator.MoveProjectRankAsync(_lastRepos, key, -1).ConfigureAwait(false);
                    await ctx.Session.RefreshAsync().ConfigureAwait(false);
                })
                {
                    Glyph = "action.up",
                    Place = CommandPlace.Bar,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Move this project higher in rank order."
                },
                new KitCommand("projects.down", "Move down", async ctx =>
                {
                    string? key = SelectedRepoKey(ctx);
                    if (string.IsNullOrEmpty(key)) return;
                    await _coordinator.MoveProjectRankAsync(_lastRepos, key, 1).ConfigureAwait(false);
                    await ctx.Session.RefreshAsync().ConfigureAwait(false);
                })
                {
                    Glyph = "action.down",
                    Place = CommandPlace.Bar,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Move this project lower in rank order."
                },
                new KitCommand("projects.stop", "Stop project", _ => Task.CompletedTask)
                {
                    Glyph = "action.stop",
                    Place = CommandPlace.More,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Submenu = () => DashboardUiHelpers.BuildStopSubmenuCommands("projects.stop", _coordinator, "repo", SelectedRepoKey),
                    Description = "Write STOP-repo__<key> with drain, pass, halt, or kill."
                },
                new KitCommand("projects.open-folder", "Open folder", ctx =>
                {
                    PortfolioRepoItem? repo = SelectedRepo(ctx);
                    if (repo != null) PqShellLauncher.OpenFolder(repo.Path, _coordinator.Console);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.open",
                    Place = CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Open the project folder in File Explorer."
                },
                new KitCommand("projects.open-queue", "Open ticket queue", ctx =>
                {
                    PortfolioRepoItem? repo = SelectedRepo(ctx);
                    if (repo != null)
                    {
                        string? queuePath = _coordinator.DataService.GetProjectTicketQueuePath(repo.Key);
                        PqShellLauncher.OpenFile(queuePath, _coordinator.Console);
                    }
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.inbox",
                    Place = CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Open the project's local RELEASE_QUEUE.md file."
                },
                new KitCommand("projects.open-vscode", "Open in VS Code", ctx =>
                {
                    PortfolioRepoItem? repo = SelectedRepo(ctx);
                    if (repo != null) PqShellLauncher.OpenInVsCode(repo.Path, _coordinator.Console);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.open-external",
                    Place = CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Open this project directory in VS Code."
                },
                new KitCommand("projects.select-steer", "Select for steering", ctx =>
                {
                    string? key = SelectedRepoKey(ctx);
                    if (!string.IsNullOrEmpty(key))
                    {
                        _coordinator.Steering.SelectProject(key);
                        ctx.Session.Notify($"Steering target set to '{key}'.", Tone.Info);
                    }
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.pin",
                    Place = CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Set this project as the active steering target."
                }
            };

            return table.BuildListPage(
                async ct =>
                {
                    IReadOnlyList<PortfolioRepoItem> repos = await _coordinator.DataService.GetRepositoriesAsync(ct).ConfigureAwait(false);
                    _lastRepos = repos.ToList();
                    return repos;
                },
                commands: commands,
                emptyText: "No repositories registered",
                emptyDetail: $"Data source: {_coordinator.DataService.DataSourceName} ({_coordinator.DataService.PortfolioRoot})",
                filterText: r => $"{r.Key} {r.Role} {r.Path} {PqDashboardFormatters.FormatProjectStatus(r).Text}",
                rowTone: r => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatProjectStatus(r).Tone),
                details: BuildRepoDetails,
                defaultCommand: "projects.open-queue",
                shared: new[] { _consoleHost.BuildCollapsibleGroup() });
        }

        private SettingGroup[] BuildRepoDetails(PortfolioRepoItem repo)
        {
            DashboardCue cue = PqDashboardFormatters.FormatProjectStatus(repo);
            return new[]
            {
                new SettingGroup("repo.summary", repo.Key)
                {
                    InitiallyOpen = true,
                    Collapsible = false,
                    Rows = new SettingBase[]
                    {
                        new InfoSetting("repo.state", "Status")
                        {
                            Value = () => cue.Text,
                            Tone = () => DashboardUiHelpers.ToUiTone(cue.Tone)
                        },
                        new InfoSetting("repo.counts", "Queue counts")
                        {
                            Value = () => $"{repo.RunnableRows} ready of {repo.QueuedRows} queued (rank {repo.Rank})"
                        },
                        new InfoSetting("repo.holds", "Holds")
                        {
                            Value = () => repo.IsHeld
                                ? $"Registry hold: {(repo.RegistryHold ? "yes" : "no")}, Queue hold: {(repo.QueueHold ? "yes" : "no")}"
                                : "None"
                        },
                        new InfoSetting("repo.path", "Folder")
                        {
                            Value = () => repo.Path,
                            Monospace = true,
                            LtrValue = true,
                            IsData = true
                        },
                        new ActionSetting("repo.actions", "Open actions")
                        {
                            Commands = new[]
                            {
                                new KitCommand("repo.detail.folder", "Folder", _ =>
                                {
                                    PqShellLauncher.OpenFolder(repo.Path, _coordinator.Console);
                                    return Task.CompletedTask;
                                }) { Glyph = "action.open" },
                                new KitCommand("repo.detail.queue", "Queue", _ =>
                                {
                                    PqShellLauncher.OpenFile(_coordinator.DataService.GetProjectTicketQueuePath(repo.Key), _coordinator.Console);
                                    return Task.CompletedTask;
                                }) { Glyph = "pq.inbox" },
                                new KitCommand("repo.detail.vscode", "VS Code", _ =>
                                {
                                    PqShellLauncher.OpenInVsCode(repo.Path, _coordinator.Console);
                                    return Task.CompletedTask;
                                }) { Glyph = "nav.open-external" }
                            }
                        }
                    }
                }
            };
        }

        private static PortfolioRepoItem? SelectedRepo(CommandContext ctx)
        {
            return ctx.SelectedRows.Count > 0 ? ctx.SelectedRows[0] as PortfolioRepoItem : null;
        }

        private static string? SelectedRepoKey(CommandContext ctx)
        {
            return SelectedRepo(ctx)?.Key;
        }
    }
}
