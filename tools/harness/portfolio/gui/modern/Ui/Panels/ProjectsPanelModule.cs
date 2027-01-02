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
using PQShell.Modern.Sessions;
using PQShell.Modern.Tables;
using PQShell.Modern.Workbench;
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
        private readonly ITicketWorkbenchOpener? _workbenchOpener;
        private readonly ICodeChangesNavigator? _codeChangesNavigator;
        private IProjectSessionLauncher? _sessionLauncher;
        private List<PortfolioRepoItem> _lastRepos = new List<PortfolioRepoItem>();
        private Dictionary<string, string> _lastQueueTopTickets = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        private IReadOnlyDictionary<string, DashboardProjectMetrics> _metrics = new Dictionary<string, DashboardProjectMetrics>(StringComparer.Ordinal);
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;

        public ProjectsPanelModule(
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
        public PqTableStateController? TabTableState { get; private set; }

        /// <summary>Tickets of all projects that wait for the owner's answer; 0 until a wide table was read.</summary>
        internal int OpenQuestionCount => _metrics.Values.Sum(m => m.Questions);

        public void SetSessionLauncher(IProjectSessionLauncher? launcher)
        {
            _sessionLauncher = launcher;
        }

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

        /// <summary>
        /// Builds the Projects table for one host. With a <paramref name="metricsReader"/> it carries the
        /// Dashboard's wide column set and has no details pane.
        /// </summary>
        internal (PqDataTableHost<PortfolioRepoItem> Host, ListSpec<PortfolioRepoItem> Spec) BuildProjectsTable(
            string contextKey,
            DashboardProjectMetricsReader? metricsReader = null)
        {
            bool wide = metricsReader != null;
            PqTableColumnMeta[] meta = wide
                ? PqDashboardColumns.GetDashboardProjectsColumns()
                : PqDashboardColumns.GetProjectsColumns();
            var byId = meta.ToDictionary(m => m.Id, StringComparer.Ordinal);

            var columns = new List<PqTableColumn<PortfolioRepoItem>>
                {
                    new PqTableColumn<PortfolioRepoItem>(byId["key"], r => r.Key)
                    {
                        // The wide table shows the hold in its Status column.
                        Secondary = r => r.IsHeld && !wide ? "[HELD]" : string.Empty,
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
                };
            if (wide)
            {
                columns.AddRange(BuildMetricColumns(byId));
                columns = meta.Select(m => columns.First(c => string.Equals(c.Meta.Id, m.Id, StringComparison.Ordinal))).ToList();
            }

            var table = PqDataTableHost.Create(
                _host,
                contextKey,
                PqDashboardTableIds.Projects,
                "Registered portfolio repositories",
                columns,
                r => r.Key,
                defaultSortColumn: "order");

            if (string.Equals(contextKey, ModernShellWindow.MainWindowId, StringComparison.Ordinal))
            {
                TabTableState = table.State;
            }

            var commands = new[]
            {
                new KitCommand("projects.hold", "Hold project", async ctx =>
                {
                    string? key = SelectedRepoKey(ctx);
                    if (string.IsNullOrEmpty(key)) return;
                    await _coordinator.HoldOrReleaseRepoAsync(key, hold: true).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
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
                    await _coordinator.HoldOrReleaseRepoAsync(key, hold: false).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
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
                    await _coordinator.MoveProjectRankAsync(_lastRepos, key, -1).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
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
                    await _coordinator.MoveProjectRankAsync(_lastRepos, key, 1).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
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
                DashboardUiHelpers.CreateOpenSpecCommand<PortfolioRepoItem>(
                    "projects.open-spec",
                    _coordinator,
                    _coordinator.Console,
                    r => (r.Key, FindTopTicketForRepo(r.Key)),
                    _workbenchOpener),
                DashboardUiHelpers.CreateOpenExternalEditorCommand<PortfolioRepoItem>(
                    "projects.open-external",
                    _coordinator,
                    _coordinator.Console,
                    r => (r.Key, FindTopTicketForRepo(r.Key))),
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
                CreateSessionCommand(
                    ProjectSessionCommands.NewSessionId,
                    "New project session..",
                    "action.add",
                    "Choose an agent and what it is asked to do in this project, then start it in the Session Deck.",
                    (launcher, repo) => launcher.OpenProjectSessionAsync(repo.Key, repo.Path, CancellationToken.None)),
                CreateSessionCommand(
                    ProjectSessionCommands.ClaudeTerminalId,
                    "Open Claude terminal here",
                    "pq.terminal",
                    "Start Claude in this project folder at once, in a Session Deck tab.",
                    (launcher, repo) => launcher.StartClaudeTerminalAsync(repo.Key, repo.Path, CancellationToken.None)),
                new KitCommand("projects.local-chat", "Chat with local models", ctx =>
                {
                    PortfolioRepoItem? repo = SelectedRepo(ctx);
                    if (repo != null) PqShellLauncher.OpenLocalChat(repo.Path, _coordinator.Console);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.chat",
                    Place = CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Open VS Code on this project with a local model in the Claude Code panel. Robots leave the model to you while that window is open."
                },
                new KitCommand("projects.code-changes", "Inspect Code Changes", ctx =>
                {
                    string? key = SelectedRepoKey(ctx);
                    if (!string.IsNullOrEmpty(key) && _codeChangesNavigator != null)
                    {
                        _coordinator.Steering.SelectProject(key);
                        _codeChangesNavigator.FocusProject(key);
                    }
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.changes",
                    Place = CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Visible = () => _codeChangesNavigator != null,
                    Description = "Open live working-tree diffs for this repository in Code Changes."
                },
                new KitCommand("projects.safety-net", "Inspect Safety-Net", ctx =>
                {
                    string? key = SelectedRepoKey(ctx);
                    if (!string.IsNullOrEmpty(key) && _codeChangesNavigator != null)
                    {
                        _coordinator.Steering.SelectProject(key);
                        _codeChangesNavigator.FocusSafetyNet(key);
                    }
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.snapshot",
                    Place = CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Visible = () => _codeChangesNavigator != null,
                    Description = "Open Safety-Net backup health and snapshot timeline for this repository."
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

            ListSpec<PortfolioRepoItem> spec = table.BuildListSpec(
                async ct =>
                {
                    IReadOnlyList<PortfolioRepoItem> repos = await _coordinator.DataService.GetRepositoriesAsync(ct).ConfigureAwait(false);
                    _lastRepos = repos.ToList();
                    if (metricsReader != null)
                    {
                        // The first read parses every ledger, so it never runs on the UI thread.
                        _metrics = await Task.Run(() => metricsReader.Read(repos), ct).ConfigureAwait(false);
                    }
                    try
                    {
                        PortfolioQueueSnapshot queue = await _coordinator.DataService.GetQueueAsync(ct).ConfigureAwait(false);
                        var topByRepo = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                        foreach (PortfolioQueueRow row in queue.Rows.Concat(queue.Held))
                        {
                            if (!string.IsNullOrWhiteSpace(row.Repo)
                                && !string.IsNullOrWhiteSpace(row.Id)
                                && !topByRepo.ContainsKey(row.Repo))
                            {
                                topByRepo[row.Repo] = row.Id;
                            }
                        }
                        _lastQueueTopTickets = topByRepo;
                    }
                    catch
                    {
                        // Leave top-ticket cache empty if queue snapshot is unavailable.
                    }
                    return repos;
                },
                commands: commands,
                emptyText: "No repositories registered",
                emptyDetail: $"Data source: {_coordinator.DataService.DataSourceName} ({_coordinator.DataService.PortfolioRoot})",
                filterText: r => $"{r.Key} {r.Role} {r.Path} {PqDashboardFormatters.FormatProjectStatus(r).Text}",
                rowTone: r => DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatProjectStatus(r).Tone),
                details: wide ? null : BuildRepoDetails,
                defaultCommand: "projects.open-queue");
            return (table, spec);
        }

        private KitCommand CreateSessionCommand(
            string id,
            string caption,
            string glyph,
            string description,
            Func<IProjectSessionLauncher, PortfolioRepoItem, Task<SelectiveSessionLaunchResult>> start)
        {
            return new KitCommand(id, caption, async ctx =>
            {
                PortfolioRepoItem? repo = SelectedRepo(ctx);
                IProjectSessionLauncher? launcher = _sessionLauncher;
                if (repo == null || launcher == null) return;
                SelectiveSessionLaunchResult result = await start(launcher, repo).ConfigureAwait(true);
                _coordinator.Console.Append(result.Message, result.Launched ? CommandLogTone.Success : CommandLogTone.Warning);
                // A cancelled launch window needs no message on top; a start without a window does.
                if (!result.Launched && id == ProjectSessionCommands.ClaudeTerminalId)
                {
                    ctx.Session.Notify(result.Message, Tone.Warning);
                }
            })
            {
                Glyph = glyph,
                Place = CommandPlace.RowMenu,
                NeedsSelection = true,
                SingleSelection = true,
                CanRun = ctx => SessionDisabledReason(ctx).Length == 0,
                DisabledReason = SessionDisabledReason,
                Description = description
            };
        }

        private string SessionDisabledReason(CommandContext ctx)
        {
            PortfolioRepoItem? repo = SelectedRepo(ctx);
            return ProjectSessionCommands.DisabledReason(repo?.Key, repo?.Path, _sessionLauncher != null);
        }

        private PageContent BuildPage(string contextKey)
        {
            (_, ListSpec<PortfolioRepoItem> spec) = BuildProjectsTable(contextKey);
            return new ListPage
            {
                List = spec,
                // ToolsInHeader = true measures the command bar unbounded in PageHeader, preventing
                // overflow into More and squeezing PART_Title at 1200 px beside the shell buttons.
                ToolsInHeader = false,
                Shared = new[] { _consoleHost.BuildCollapsibleGroup() }
            };
        }

        private IEnumerable<PqTableColumn<PortfolioRepoItem>> BuildMetricColumns(IReadOnlyDictionary<string, PqTableColumnMeta> byId)
        {
            yield return new PqTableColumn<PortfolioRepoItem>(byId["release"], r => MetricsFor(r).Release)
            {
                Align = ColumnAlign.End
            };
            yield return CountColumn(byId["questions"], m => m.Questions, Tone.Info);
            yield return CountColumn(byId["manualTests"], m => m.ManualTests, Tone.Info);
            yield return CountColumn(byId["external"], m => m.External, Tone.Neutral);
            yield return CountColumn(byId["blocked"], m => m.Blocked, Tone.Neutral);
            yield return CountColumn(byId["toVerify"], m => m.ToVerify, Tone.Neutral);
            yield return new PqTableColumn<PortfolioRepoItem>(byId["lastBuild"], r => ReleaseFor(r)?.LastBuild ?? string.Empty);
            yield return new PqTableColumn<PortfolioRepoItem>(byId["github"], r =>
                ReleaseFor(r) is { } release && release.Channels.TryGetValue("github", out PortfolioReleaseChannelCell? cell)
                    ? PqDashboardFormatters.FormatReleaseCell(cell).Text
                    : string.Empty);
        }

        private PqTableColumn<PortfolioRepoItem> CountColumn(PqTableColumnMeta meta, Func<DashboardProjectMetrics, int> count, Tone tone)
        {
            return new PqTableColumn<PortfolioRepoItem>(meta, r => MetricsFor(r).FormatCount(count(MetricsFor(r))))
            {
                Align = ColumnAlign.End,
                SortKey = r => count(MetricsFor(r)),
                Tone = r => count(MetricsFor(r)) > 0 ? tone : Tone.Neutral
            };
        }

        private DashboardProjectMetrics MetricsFor(PortfolioRepoItem repo)
        {
            return _metrics.TryGetValue(repo.Key, out DashboardProjectMetrics? found) ? found : DashboardProjectMetrics.Empty;
        }

        private PortfolioReleaseRepoItem? ReleaseFor(PortfolioRepoItem repo)
        {
            return _coordinator.Steering.LastReleases?.Repos.FirstOrDefault(
                r => string.Equals(r.Key, repo.Key, StringComparison.Ordinal));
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
                            Commands = BuildRepoDetailCommands(repo)
                        }
                    }
                }
            };
        }

        private KitCommand[] BuildRepoDetailCommands(PortfolioRepoItem repo)
        {
            var commands = new List<KitCommand>();
            string topTicket = FindTopTicketForRepo(repo.Key);
            if (!string.IsNullOrEmpty(topTicket) && _workbenchOpener != null)
            {
                commands.Add(new KitCommand("repo.detail.open-ticket", "Open ticket", _ =>
                {
                    string? path = _coordinator.DataService.FindTicketSpecPath(repo.Key, topTicket);
                    if (!_workbenchOpener.OpenTicket(repo.Key, topTicket, path))
                    {
                        _coordinator.Console.Append($"Could not open {repo.Key}:{topTicket} in Ticket Workbench.", CommandLogTone.Warning);
                    }
                    return Task.CompletedTask;
                }) { Glyph = "pq.workbench" });
            }

            commands.Add(new KitCommand("repo.detail.folder", "Folder", _ =>
            {
                PqShellLauncher.OpenFolder(repo.Path, _coordinator.Console);
                return Task.CompletedTask;
            }) { Glyph = "action.open" });

            commands.Add(new KitCommand("repo.detail.queue", "Queue", _ =>
            {
                PqShellLauncher.OpenFile(_coordinator.DataService.GetProjectTicketQueuePath(repo.Key), _coordinator.Console);
                return Task.CompletedTask;
            }) { Glyph = "pq.inbox" });

            commands.Add(new KitCommand("repo.detail.vscode", "VS Code", _ =>
            {
                PqShellLauncher.OpenInVsCode(repo.Path, _coordinator.Console);
                return Task.CompletedTask;
            }) { Glyph = "nav.open-external" });

            if (_codeChangesNavigator != null)
            {
                commands.Add(new KitCommand("repo.detail.code-changes", "Code Changes", _ =>
                {
                    _codeChangesNavigator.FocusProject(repo.Key);
                    return Task.CompletedTask;
                }) { Glyph = "pq.changes" });

                commands.Add(new KitCommand("repo.detail.safety-net", "Safety-Net", _ =>
                {
                    _codeChangesNavigator.FocusSafetyNet(repo.Key);
                    return Task.CompletedTask;
                }) { Glyph = "action.snapshot" });
            }

            return commands.ToArray();
        }

        private string FindTopTicketForRepo(string repoKey)
        {
            return !string.IsNullOrWhiteSpace(repoKey) && _lastQueueTopTickets.TryGetValue(repoKey, out string? id)
                ? id
                : string.Empty;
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
