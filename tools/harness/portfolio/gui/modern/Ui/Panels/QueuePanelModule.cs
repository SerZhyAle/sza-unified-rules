using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.Tables;
using PQShell.Modern.Workbench;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui.Panels
{
    public sealed class QueueDisplayRow
    {
        public int Position { get; set; }
        public PortfolioQueueRow Row { get; set; } = new PortfolioQueueRow();
        public PortfolioWalkRow? WalkRow { get; set; }
        public bool RepoHeld { get; set; }

        public string Key => $"{(Row.IsHeld ? "H" : "A")}:{Row.Line}:{Row.Target}";
        public string Target => Row.Target;

        /// <summary>The queue target ('repo' or 'repo:ticket') a row <see cref="Key"/> was built from.</summary>
        public static string TargetOfKey(string key)
        {
            string[] parts = (key ?? string.Empty).Split(new[] { ':' }, 3);
            return parts.Length == 3 ? parts[2] : string.Empty;
        }

        public string Repo => Row.Repo;
        public string? TicketId => Row.Id;
        public string Title => WalkRow?.Title ?? string.Empty;
        public string Status => !string.IsNullOrEmpty(WalkRow?.Status) ? WalkRow.Status : Row.Status;
        public int Frees => WalkRow?.Frees ?? 0;
        public DashboardCue Cue => PqDashboardFormatters.FormatQueueRowState(Row, WalkRow, RepoHeld);
    }

    /// <summary>
    /// Modular Queue dashboard panel (<see cref="IPqPanelModule"/>) with single-click steering,
    /// Pin Top, held row highlights using WCAG AA contrast and non-color glyph/word cues, and
    /// dry-run preview trigger.
    /// </summary>
    public sealed class QueuePanelModule : IPqPanelModule
    {
        private readonly PqKitHost _host;
        private readonly DashboardActionCoordinator _coordinator;
        private readonly CommandLogConsoleHost _consoleHost;
        private readonly PqModuleDescriptor _descriptor;
        private readonly ITicketWorkbenchOpener? _workbenchOpener;
        private List<PortfolioRepoItem> _lastRepos = new List<PortfolioRepoItem>();
        private string _lastQueueOrder = "rank";
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;

        public QueuePanelModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            DashboardActionCoordinator coordinator,
            CommandLogConsoleHost consoleHost,
            ITicketWorkbenchOpener? workbenchOpener = null)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _coordinator = coordinator ?? throw new ArgumentNullException(nameof(coordinator));
            _consoleHost = consoleHost ?? throw new ArgumentNullException(nameof(consoleHost));
            _workbenchOpener = workbenchOpener;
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

        internal (PqDataTableHost<QueueDisplayRow> Host, ListSpec<QueueDisplayRow> Spec) BuildQueueTable(string contextKey, bool forDashboard = false)
        {
            PqTableColumnMeta[] meta = PqDashboardColumns.GetQueueColumns();
            if (forDashboard)
            {
                PqDashboardColumns.ShowByDefault(meta, "title", "frees");
                // Half a window wide: the ticket id must stay readable.
                meta.First(m => m.Id == "target").MinWidth = 180;
            }
            var byId = meta.ToDictionary(m => m.Id, StringComparer.Ordinal);

            var table = PqDataTableHost.Create(
                _host,
                contextKey,
                PqDashboardTableIds.Queue,
                "Portfolio queue rows",
                new[]
                {
                    new PqTableColumn<QueueDisplayRow>(byId["target"], q => q.Target)
                    {
                        Secondary = q => q.Row.IsHeld || q.RepoHeld ? "[HELD]" : (q.Row.IsPinned ? "[PIN]" : string.Empty),
                        Glyph = q => q.Cue.GlyphId,
                        Tone = q => DashboardUiHelpers.ToUiTone(q.Cue.Tone)
                    },
                    new PqTableColumn<QueueDisplayRow>(byId["pos"], q => q.Position.ToString(CultureInfo.InvariantCulture))
                    {
                        Align = ColumnAlign.End,
                        SortKey = q => q.Position
                    },
                    new PqTableColumn<QueueDisplayRow>(byId["package"], q => q.Row.Package == PortfolioQueueRow.Unscheduled ? "--" : q.Row.Package.ToString(CultureInfo.InvariantCulture))
                    {
                        Align = ColumnAlign.End,
                        SortKey = q => q.Row.Package
                    },
                    new PqTableColumn<QueueDisplayRow>(byId["status"], q => q.Status),
                    new PqTableColumn<QueueDisplayRow>(byId["state"], q => q.Cue.Text)
                    {
                        Glyph = q => q.Cue.GlyphId,
                        Tone = q => DashboardUiHelpers.ToUiTone(q.Cue.Tone)
                    },
                    new PqTableColumn<QueueDisplayRow>(byId["title"], q => q.Title),
                    new PqTableColumn<QueueDisplayRow>(byId["frees"], q => q.Frees > 0 ? q.Frees.ToString(CultureInfo.InvariantCulture) : string.Empty)
                    {
                        Align = ColumnAlign.End,
                        SortKey = q => q.Frees
                    },
                    new PqTableColumn<QueueDisplayRow>(byId["line"], q => q.Row.Line.ToString(CultureInfo.InvariantCulture))
                    {
                        Align = ColumnAlign.End,
                        SortKey = q => q.Row.Line
                    }
                },
                q => q.Key,
                defaultSortColumn: "pos");

            var commands = BuildQueueCommands();

            ListSpec<QueueDisplayRow> spec = table.BuildListSpec(
                LoadRowsAsync,
                commands: commands,
                emptyText: "Queue is empty",
                emptyDetail: "No active or held rows found in PORTFOLIO_QUEUE.md.",
                filterText: q => $"{q.Target} {q.Status} {q.Title} {q.Cue.Text}",
                rowTone: q => DashboardUiHelpers.ToUiTone(q.Cue.Tone),
                details: forDashboard ? null : BuildRowDetails,
                defaultCommand: "queue.open-spec");

            return (table, spec);
        }

        private KitCommand[] BuildQueueCommands()
        {
            return new[]
            {
                new KitCommand("queue.pin-top", "Pin Top", async ctx =>
                {
                    string raw = ResolveCommandTarget(ctx);
                    await _coordinator.SteerPinTopAsync(raw, _lastRepos, _lastQueueOrder).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.pin",
                    Rank = CommandRank.Primary,
                    Place = CommandPlace.Bar,
                    Description = "Pin the selected or entered ticket ('repo:ticket') at the top of its project queue."
                },
                new KitCommand("queue.unpin", "Unpin", async ctx =>
                {
                    QueueDisplayRow? row = SelectedRow(ctx);
                    if (row != null && !string.IsNullOrEmpty(row.TicketId))
                    {
                        _coordinator.Steering.SelectFromQueueRow(row.Row);
                        await _coordinator.SteerUnpinAsync(row.Repo, row.TicketId).ConfigureAwait(true);
                        await ctx.Session.RefreshAsync().ConfigureAwait(true);
                    }
                })
                {
                    Glyph = "action.clear",
                    Place = CommandPlace.More,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Remove the pin marker from this queued ticket."
                },
                new KitCommand("queue.hold", "Hold", async ctx =>
                {
                    string raw = ResolveCommandTarget(ctx);
                    await _coordinator.SteerHoldAsync(raw, _lastRepos).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.hold",
                    Place = CommandPlace.Bar,
                    Description = "Hold the target ticket or project in PORTFOLIO_QUEUE.md."
                },
                new KitCommand("queue.release", "Release", async ctx =>
                {
                    string raw = ResolveCommandTarget(ctx);
                    await _coordinator.SteerReleaseAsync(raw, _lastRepos).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.release",
                    Place = CommandPlace.Bar,
                    Description = "Release the hold on the target ticket or project."
                },
                new KitCommand("queue.dry-run", "Preview Plan", async ctx =>
                {
                    PortfolioDryRunSnapshot snap = await _coordinator.RunDryRunPreviewAsync().ConfigureAwait(true);
                    ctx.Session.Notify(
                        snap.Ok ? $"Dry-run ready: {snap.Rows.Count} row(s), order={snap.Order}." : snap.ErrorText,
                        snap.Ok ? Tone.Ok : Tone.Danger);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.preview",
                    Place = CommandPlace.Bar,
                    Description = "Run 'pq dry-run -All -Json' and overlay planned walk state on the queue."
                },
                new KitCommand("queue.open-file", "Open Queue", async ctx =>
                {
                    OpenPortfolioQueueResult result = await _coordinator.OpenPortfolioQueueAsync(
                        confirmInitAsync: async queuePath =>
                        {
                            QuestionDialog dialog = BuildInitQueueConfirmDialog(queuePath);
                            DialogOutcome outcome = await ctx.Session.ShowAsync(dialog).ConfigureAwait(true);
                            return outcome.IsAffirmative;
                        }).ConfigureAwait(true);

                    if (result.Outcome == OpenPortfolioQueueOutcome.Failed)
                    {
                        ctx.Session.Notify(result.Message, Tone.Danger);
                    }
                    else if (result.Succeeded)
                    {
                        ctx.Session.Notify(result.Message, Tone.Ok);
                    }

                    if (result.Outcome != OpenPortfolioQueueOutcome.Cancelled)
                    {
                        await ctx.Session.RefreshAsync().ConfigureAwait(true);
                    }
                })
                {
                    Glyph = "action.open",
                    Place = CommandPlace.Bar,
                    Description = "Sync and open PORTFOLIO_QUEUE.md ('pq queue'), or offer to create it ('pq queue -Init') when missing."
                },
                new KitCommand("queue.arrange", "Sort Queue", async ctx =>
                {
                    await _coordinator.ArrangeQueueAsync().ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.density",
                    Place = CommandPlace.More,
                    Description = "Line PORTFOLIO_QUEUE.md up by project rank ('pq arrange')."
                },
                new KitCommand("queue.run-now", "Run now", async ctx =>
                {
                    string raw = ResolveCommandTarget(ctx);
                    await _coordinator.RunTicketNowAsync(raw, _lastRepos).ConfigureAwait(true);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.play",
                    Place = CommandPlace.More,
                    Description = "Run a single pass on the selected ticket ('pq start -Ticket repo:id')."
                },
                new KitCommand("queue.stop-ticket", "Stop ticket", _ => Task.CompletedTask)
                {
                    Glyph = "action.stop",
                    Place = CommandPlace.More,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Submenu = () => DashboardUiHelpers.BuildStopSubmenuCommands("queue.stop", _coordinator, "ticket", ctx =>
                    {
                        QueueDisplayRow? row = SelectedRow(ctx);
                        return row != null && !string.IsNullOrEmpty(row.TicketId) ? row.Target : null;
                    }),
                    Description = "Write STOP-ticket__<repo>__<id> with drain, pass, halt, or kill."
                },
                DashboardUiHelpers.CreateOpenSpecCommand<QueueDisplayRow>(
                    "queue.open-spec",
                    _coordinator,
                    _coordinator.Console,
                    row => (row.Repo, row.TicketId ?? string.Empty),
                    _workbenchOpener),
                DashboardUiHelpers.CreateOpenExternalEditorCommand<QueueDisplayRow>(
                    "queue.open-external",
                    _coordinator,
                    _coordinator.Console,
                    row => (row.Repo, row.TicketId ?? string.Empty))
            };
        }

        private PageContent BuildPage(string contextKey)
        {
            (_, ListSpec<QueueDisplayRow> queueSpec) = BuildQueueTable(contextKey);

            SettingGroup steerGroup = new SettingGroup("queue.steer", "Single-click steering")
            {
                InitiallyOpen = true,
                Collapsible = true,
                Rows = new SettingBase[]
                {
                    new TextSetting("queue.steer.target", "Target")
                    {
                        Placeholder = "repo or repo:ticket",
                        Monospace = true,
                        LtrValue = true,
                        Description = "Select a row or enter 'repo:ticket' for Pin Top, Hold, Release, or Run now.",
                        Read = () => _coordinator.Steering.SelectedTarget,
                        Write = value => _coordinator.Steering.SelectedTarget = (value ?? string.Empty).Trim()
                    },
                    new InfoSetting("queue.steer.summary", "Plan order")
                    {
                        Value = () =>
                        {
                            PortfolioDryRunSnapshot? walk = _coordinator.Steering.LastDryRun;
                            if (walk != null && walk.Ok)
                            {
                                string next = string.Join(", ", walk.Rows.Where(w => string.Equals(w.State, "planned", StringComparison.OrdinalIgnoreCase)).Take(3).Select(w => w.Target));
                                return string.IsNullOrEmpty(next)
                                    ? $"Order: {walk.Order} - nothing planned ({walk.Rows.Count} rows)"
                                    : $"Order: {walk.Order} - next: {next}";
                            }
                            return $"Order: {_lastQueueOrder} - click Preview Plan for full execution order.";
                        }
                    },
                    new InfoSetting("queue.steer.pin-notice", "Pin notice")
                    {
                        VisibleWhen = () => !string.IsNullOrEmpty(_coordinator.Steering.LastPinRankNotice),
                        Value = () => _coordinator.Steering.LastPinRankNotice,
                        Tone = () => Tone.Warning,
                        Command = new KitCommand("queue.steer.dismiss-notice", "Dismiss", ctx =>
                        {
                            _coordinator.Steering.DismissPinNotice();
                            return ctx.Session.RefreshAsync();
                        })
                    }
                }
            };

            return new ListPage
            {
                List = queueSpec,
                ToolsInHeader = true,
                Above = new[] { steerGroup },
                Shared = new[] { _consoleHost.BuildCollapsibleGroup() }
            };
        }

        private async Task<IReadOnlyList<QueueDisplayRow>> LoadRowsAsync(CancellationToken ct)
        {
            PortfolioSnapshot snap = await _coordinator.DataService.GetSnapshotAsync(recentPassLimit: 1, ct).ConfigureAwait(false);
            _lastRepos = snap.Repositories.ToList();
            _lastQueueOrder = snap.QueueOrder;

            var heldRepos = new HashSet<string>(
                snap.Repositories.Where(r => r.IsHeld).Select(r => r.Key),
                StringComparer.Ordinal);
            var walkByTarget = new Dictionary<string, PortfolioWalkRow>(StringComparer.Ordinal);
            if (_coordinator.Steering.LastDryRun is { Ok: true } dryRun)
            {
                foreach (PortfolioWalkRow w in dryRun.Rows)
                {
                    if (!walkByTarget.ContainsKey(w.Target))
                    {
                        walkByTarget[w.Target] = w;
                    }
                }
            }

            var display = new List<QueueDisplayRow>(snap.Queue.Rows.Count + snap.Queue.Held.Count);
            int pos = 0;
            foreach (PortfolioQueueRow row in snap.Queue.Rows.Concat(snap.Queue.Held))
            {
                pos++;
                walkByTarget.TryGetValue(row.Target, out PortfolioWalkRow? walk);
                display.Add(new QueueDisplayRow
                {
                    Position = walk != null && walk.N > 0 ? walk.N : pos,
                    Row = row,
                    WalkRow = walk,
                    RepoHeld = heldRepos.Contains(row.Repo)
                });
            }
            return display;
        }

        private SettingGroup[] BuildRowDetails(QueueDisplayRow item)
        {
            _coordinator.Steering.SelectFromQueueRow(item.Row);
            DashboardCue cue = item.Cue;
            return new[]
            {
                new SettingGroup("queue.detail", item.Target)
                {
                    InitiallyOpen = true,
                    Collapsible = false,
                    Rows = new SettingBase[]
                    {
                        new InfoSetting("queue.detail.state", "State")
                        {
                            Value = () => cue.Text,
                            Tone = () => DashboardUiHelpers.ToUiTone(cue.Tone)
                        },
                        new InfoSetting("queue.detail.status", "Status")
                        {
                            Value = () => string.IsNullOrEmpty(item.Status) ? "-" : item.Status
                        },
                        new InfoSetting("queue.detail.title", "Title")
                        {
                            VisibleWhen = () => !string.IsNullOrEmpty(item.Title),
                            Value = () => item.Title
                        },
                        new ActionSetting("queue.detail.actions", "Quick steering")
                        {
                            Commands = BuildQueueDetailCommands(item)
                        }
                    }
                }
            };
        }

        private KitCommand[] BuildQueueDetailCommands(QueueDisplayRow item)
        {
            var commands = new List<KitCommand>();
            if (!string.IsNullOrEmpty(item.TicketId) && _workbenchOpener != null)
            {
                commands.Add(new KitCommand("queue.detail.open", "Open ticket", _ =>
                {
                    string? path = _coordinator.DataService.FindTicketSpecPath(item.Repo, item.TicketId);
                    if (!_workbenchOpener.OpenTicket(item.Repo, item.TicketId, path))
                    {
                        _coordinator.Console.Append($"Could not open {item.Repo}:{item.TicketId} in Ticket Workbench.", CommandLogTone.Warning);
                    }
                    return Task.CompletedTask;
                }) { Glyph = "pq.workbench" });
            }

            commands.Add(new KitCommand("queue.detail.pin", "Pin Top", async ctx =>
            {
                await _coordinator.SteerPinTopAsync(item.Target, _lastRepos, _lastQueueOrder).ConfigureAwait(true);
                await ctx.Session.RefreshAsync().ConfigureAwait(true);
            }) { Glyph = "action.pin", CanRun = _ => !string.IsNullOrEmpty(item.TicketId) });

            commands.Add(new KitCommand("queue.detail.hold", item.Row.IsHeld ? "Release" : "Hold", async ctx =>
            {
                if (item.Row.IsHeld)
                {
                    await _coordinator.SteerReleaseAsync(item.Target, _lastRepos).ConfigureAwait(true);
                }
                else
                {
                    await _coordinator.SteerHoldAsync(item.Target, _lastRepos).ConfigureAwait(true);
                }
                await ctx.Session.RefreshAsync().ConfigureAwait(true);
            }) { Glyph = item.Row.IsHeld ? "action.release" : "action.hold" });

            return commands.ToArray();
        }

        private string ResolveCommandTarget(CommandContext ctx)
        {
            QueueDisplayRow? row = SelectedRow(ctx);
            if (row != null)
            {
                _coordinator.Steering.SelectFromQueueRow(row.Row);
                return row.Target;
            }
            return _coordinator.Steering.SelectedTarget;
        }

        internal static QuestionDialog BuildInitQueueConfirmDialog(string queuePath)
        {
            string displayPath = string.IsNullOrWhiteSpace(queuePath) ? "PORTFOLIO_QUEUE.md" : queuePath;
            return new QuestionDialog(
                "queue.open-file.init-confirm",
                "Create portfolio queue?",
                $"No portfolio queue file exists yet at:\n{displayPath}\n\nCreate it now with 'pq queue -Init' and open it?")
            {
                Severity = Tone.Info,
                Width = DialogWidth.Medium,
                Answers = new[]
                {
                    new DialogAnswer("init", "Create & Open", AnswerRole.Affirmative) { IsDefault = true },
                    new DialogAnswer("cancel", "Cancel", AnswerRole.Cancel)
                }
            };
        }

        private static QueueDisplayRow? SelectedRow(CommandContext ctx)
        {
            return ctx.SelectedRows.Count > 0 ? ctx.SelectedRows[0] as QueueDisplayRow : null;
        }
    }
}
