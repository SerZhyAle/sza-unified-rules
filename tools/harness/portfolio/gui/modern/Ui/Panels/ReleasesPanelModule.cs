using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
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
    /// Modular Releases dashboard panel (<see cref="IPqPanelModule"/>) displaying the release
    /// ledger table across all channel kinds, non-color status badges, and probe summary.
    /// </summary>
    public sealed class ReleasesPanelModule : IPqPanelModule
    {
        private readonly PqKitHost _host;
        private readonly DashboardActionCoordinator _coordinator;
        private readonly CommandLogConsoleHost _consoleHost;
        private readonly PqModuleDescriptor _descriptor;
        private PortfolioReleasesSnapshot? _latestSnapshot;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;

        public ReleasesPanelModule(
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

        internal (PqDataTableHost<PortfolioReleaseRepoItem> Host, ListSpec<PortfolioReleaseRepoItem> Spec) BuildReleasesTable(string contextKey, bool forDashboard = false)
        {
            PqTableColumnMeta[] meta = PqDashboardColumns.GetReleasesColumns();
            var byId = meta.ToDictionary(m => m.Id, StringComparer.Ordinal);

            var columns = new List<PqTableColumn<PortfolioReleaseRepoItem>>
            {
                new PqTableColumn<PortfolioReleaseRepoItem>(byId["repo"], r => r.Key)
                {
                    Glyph = r => !string.IsNullOrEmpty(r.ErrorText) ? "status.error" : (r.HasLedger ? "pq.releases" : "status.info"),
                    Tone = r => !string.IsNullOrEmpty(r.ErrorText) ? Tone.Danger : (r.HasLedger ? Tone.Neutral : Tone.Neutral)
                },
                new PqTableColumn<PortfolioReleaseRepoItem>(byId["release"], r => string.IsNullOrEmpty(r.CurrentRelease) ? "-" : r.CurrentRelease)
                {
                    Align = ColumnAlign.End
                },
                new PqTableColumn<PortfolioReleaseRepoItem>(byId["lastBuild"], r =>
                    !string.IsNullOrEmpty(r.ErrorText)
                        ? "[ERR] error"
                        : (!r.HasLedger ? "no ledger" : (string.IsNullOrEmpty(r.LastBuild) ? "-" : r.LastBuild)))
                {
                    Tone = r => !string.IsNullOrEmpty(r.ErrorText) ? Tone.Danger : (r.Unpublished.Count > 0 ? Tone.Warning : Tone.Neutral)
                },
                new PqTableColumn<PortfolioReleaseRepoItem>(byId["builtAt"], r => r.LastBuildAt)
            };

            foreach ((string kind, string _) in PortfolioReleasesSnapshot.ChannelColumns)
            {
                string capturedKind = kind;
                columns.Add(new PqTableColumn<PortfolioReleaseRepoItem>(byId[capturedKind], r =>
                {
                    r.Channels.TryGetValue(capturedKind, out PortfolioReleaseChannelCell? cell);
                    return PqDashboardFormatters.FormatReleaseCell(cell).Text;
                })
                {
                    Glyph = r =>
                    {
                        r.Channels.TryGetValue(capturedKind, out PortfolioReleaseChannelCell? cell);
                        return cell != null ? PqDashboardFormatters.FormatReleaseCell(cell).GlyphId : string.Empty;
                    },
                    Tone = r =>
                    {
                        r.Channels.TryGetValue(capturedKind, out PortfolioReleaseChannelCell? cell);
                        return DashboardUiHelpers.ToUiTone(PqDashboardFormatters.FormatReleaseCell(cell).Tone);
                    }
                });
            }

            var table = PqDataTableHost.Create(
                _host,
                contextKey,
                PqDashboardTableIds.Releases,
                "Release ledger and channel status",
                columns,
                r => r.Key,
                defaultSortColumn: "repo");

            var commands = BuildTableCommands();
            ListSpec<PortfolioReleaseRepoItem> spec = table.BuildListSpec(
                LoadReleasesAsync,
                commands: commands,
                emptyText: "No release targets found",
                emptyDetail: "Run 'pq releases -Json' or register repositories to inspect release ledgers.",
                filterText: r => $"{r.Key} {r.LastBuild} {r.ErrorText}",
                details: forDashboard ? null : BuildReleaseDetails,
                defaultCommand: "releases.open-notes");
            return (table, spec);
        }

        private KitCommand[] BuildTableCommands()
        {
            return new[]
            {
                new KitCommand("releases.probe", "Probe channels", async ctx =>
                {
                    PortfolioReleasesSnapshot snap = await _coordinator.RefreshReleasesAsync(probe: true).ConfigureAwait(true);
                    _latestSnapshot = snap;
                    ctx.Session.Notify(snap.BuildProbeSummary(), snap.Ok ? Tone.Ok : Tone.Warning);
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.preview",
                    Place = CommandPlace.Bar,
                    Description = "Probe live release channels via 'pq releases -Probe -Json'."
                },
                new KitCommand("releases.open-notes", "Open RELEASES.md", ctx =>
                {
                    PortfolioReleaseRepoItem? item = ctx.SelectedRows.Count > 0 ? ctx.SelectedRows[0] as PortfolioReleaseRepoItem : null;
                    if (item == null) return Task.CompletedTask;
                    string? path = _coordinator.DataService.GetProjectReleaseNotesPath(item);
                    if (string.IsNullOrEmpty(path))
                    {
                        _coordinator.Console.Append($"'{item.Key}' has no release ledger yet ({item.Dir}).", CommandLogTone.Info);
                        return Task.CompletedTask;
                    }
                    PqShellLauncher.OpenFile(path, _coordinator.Console);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.open",
                    Place = CommandPlace.RowMenu,
                    NeedsSelection = true,
                    SingleSelection = true,
                    Description = "Open the project's rendered RELEASES.md file."
                }
            };
        }

        private PageContent BuildPage(string contextKey)
        {
            (PqDataTableHost<PortfolioReleaseRepoItem> table, _) = BuildReleasesTable(contextKey);
            var commands = BuildTableCommands();

            SettingGroup probeGroup = new SettingGroup("releases.probe-summary", "Probe summary")
            {
                InitiallyOpen = true,
                Collapsible = false,
                Rows = new SettingBase[]
                {
                    new InfoSetting("releases.summary", "Status")
                    {
                        Value = () => _latestSnapshot != null
                            ? _latestSnapshot.BuildProbeSummary()
                            : "Loading release ledger..",
                        Tone = () => _latestSnapshot == null
                            ? Tone.Neutral
                            : (_latestSnapshot.Ok ? Tone.Ok : Tone.Warning)
                    }
                }
            };

            return table.BuildListPage(
                LoadReleasesAsync,
                commands: commands,
                emptyText: "No release targets found",
                emptyDetail: "Run 'pq releases -Json' or register repositories to inspect release ledgers.",
                filterText: r => $"{r.Key} {r.LastBuild} {r.ErrorText}",
                details: BuildReleaseDetails,
                defaultCommand: "releases.open-notes",
                above: new[] { probeGroup },
                shared: new[] { _consoleHost.BuildCollapsibleGroup() });
        }

        private async Task<IReadOnlyList<PortfolioReleaseRepoItem>> LoadReleasesAsync(CancellationToken ct)
        {
            PortfolioReleasesSnapshot snap = _latestSnapshot != null && _latestSnapshot.Probed
                ? _latestSnapshot
                : await _coordinator.RefreshReleasesAsync(probe: false, ct).ConfigureAwait(false);
            _latestSnapshot = snap;

            if (snap.Ok)
            {
                return snap.Repos;
            }

            // Fail-soft fallback so registered projects still appear if pq releases is unavailable.
            IReadOnlyList<PortfolioRepoItem> repos = await _coordinator.DataService.GetRepositoriesAsync(ct).ConfigureAwait(false);
            return repos.Select(r => new PortfolioReleaseRepoItem
            {
                Key = r.Key,
                Path = r.Path,
                HasLedger = false,
                ErrorText = string.Empty
            }).ToArray();
        }

        private SettingGroup[] BuildReleaseDetails(PortfolioReleaseRepoItem repo)
        {
            var rows = new List<SettingBase>
            {
                new InfoSetting("rel.build", "Last build")
                {
                    Value = () => string.IsNullOrEmpty(repo.LastBuild) ? "-" : $"{repo.LastBuild} ({repo.LastBuildAt})"
                },
                new InfoSetting("rel.unpub", "Unpublished")
                {
                    VisibleWhen = () => repo.Unpublished.Count > 0,
                    Value = () => string.Join("; ", repo.Unpublished),
                    Tone = () => Tone.Warning
                },
                new InfoSetting("rel.warn", "Warnings")
                {
                    VisibleWhen = () => repo.Warnings.Count > 0,
                    Value = () => string.Join("; ", repo.Warnings),
                    Tone = () => Tone.Warning
                }
            };

            foreach (KeyValuePair<string, PortfolioReleaseChannelCell> kv in repo.Channels)
            {
                PortfolioReleaseChannelCell cell = kv.Value;
                DashboardCue cue = PqDashboardFormatters.FormatReleaseCell(cell);
                rows.Add(new InfoSetting($"rel.ch.{kv.Key}", kv.Key)
                {
                    Value = () => string.IsNullOrEmpty(cell.Tip) ? cue.Text : $"{cue.Text} - {cell.Tip}",
                    Tone = () => DashboardUiHelpers.ToUiTone(cue.Tone)
                });
            }

            return new[]
            {
                new SettingGroup("rel.detail", repo.Key)
                {
                    InitiallyOpen = true,
                    Collapsible = false,
                    Rows = rows.ToArray()
                }
            };
        }
    }
}
