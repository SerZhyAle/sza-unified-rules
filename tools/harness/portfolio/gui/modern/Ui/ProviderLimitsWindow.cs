#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.Dialogs;
using PQShell.Modern.Host;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Modeless <c>Sza.UiKit</c> window spec for Subscriptions &amp; Limits with persistent
    /// splitter (<c>DetailsHeightUnits</c>), persistent columns (<see cref="PqDataTableHost{TRow}"/>),
    /// non-color status cues, and auto-refresh toggle.
    /// </summary>
    public sealed class ProviderLimitsWindow
    {
        private readonly PqKitHost _host;
        private readonly IPortfolioDataService _dataService;
        private readonly Action? _openProviders;
        private readonly string? _rootOverride;
        private readonly PqDataTableHost<ProviderPoolSnapshotItem> _table;

        private ProviderLimitsSnapshot _snapshot = new ProviderLimitsSnapshot();
        private string _lastAgentsJson = string.Empty;
        private bool _autoRefresh = true;
        private double _detailsHeightUnits = ProviderLimitsController.DefaultDetailsHeightUnits;
        private string _actionNote = string.Empty;

        public ProviderLimitsWindow(
            PqKitHost host,
            IPortfolioDataService dataService,
            Action? openProviders = null,
            string? rootOverride = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _openProviders = openProviders;
            _rootOverride = rootOverride;

            ProviderLimitsViewState persisted = ProviderLimitsController.LoadPersistedViewState(_rootOverride);
            _autoRefresh = persisted.AutoRefresh;
            _detailsHeightUnits = persisted.DetailsHeightUnits;

            _table = PqDataTableHost.Create(
                _host,
                OperationalDialogIds.ProviderLimits,
                ProviderLimitsController.TableId,
                "Provider subscriptions and limits",
                BuildColumns(),
                p => p.Agent,
                defaultSortColumn: "order");
        }

        public PqDataTableHost<ProviderPoolSnapshotItem> Table => _table;
        public bool AutoRefresh => _autoRefresh;
        public double DetailsHeightUnits => _detailsHeightUnits;

        public void SetDetailsHeightUnits(double heightUnits)
        {
            _detailsHeightUnits = ProviderLimitsController.ClampDetailsHeightUnits(heightUnits);
            PersistViewPreferences();
        }

        public WindowSpec CreateWindowSpec()
        {
            return new WindowSpec(
                OperationalDialogIds.ProviderLimits,
                () => "Subscriptions & Limits",
                () => NavTree.Single(new PageNode(
                    OperationalDialogIds.ProviderLimits,
                    "Subscriptions & Limits",
                    "action.limits")
                {
                    Purpose = "Inspect subscription plans, quota pools, active limit holds, reset countdowns, and 24-hour activity.",
                    HelpId = OperationalDialogIds.HelpLimits,
                    Content = BuildPageContent
                }))
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                CloseOnEscape = true,
                DefaultWidth = 980,
                DefaultHeight = 620,
                MinWidth = 720,
                MinHeight = 440,
                PlacementKey = OperationalDialogIds.ProviderLimits,
                ContextKey = OperationalDialogIds.ProviderLimits,
                HelpSurface = OperationalDialogIds.HelpLimits,
                Searchable = true,
                FirstPage = OperationalDialogIds.ProviderLimits,
                StatusLine = BuildStatusLine
            };
        }

        private ListPage BuildPageContent()
        {
            ListSpec<ProviderPoolSnapshotItem> listSpec = _table.BuildListSpec(
                LoadPoolsAsync,
                commands: BuildCommands(),
                emptyText: "No provider pools found",
                emptyDetail: "Check repos.json or providers.json to configure AI providers.",
                multiSelect: false,
                filterText: p => $"{p.ProviderLabel} {p.Agent} {ProviderLimitsController.ClassifyPoolState(p).Label}",
                rowTone: p => ParseTone(ProviderLimitsController.ClassifyPoolState(p).ToneName),
                details: BuildDetailsGroups);

            listSpec.DetailsPlace = DetailsPlace.Below;

            var page = new ListPage
            {
                List = listSpec,
                ToolsInHeader = true
            };
            page.RefreshEvery = _autoRefresh ? TimeSpan.FromSeconds(4) : TimeSpan.Zero;
            return page;
        }

        private IReadOnlyList<PqTableColumn<ProviderPoolSnapshotItem>> BuildColumns()
        {
            var metas = ProviderLimitsController.CreateDefaultColumns()
                .ToDictionary(m => m.Id, StringComparer.Ordinal);

            return new[]
            {
                new PqTableColumn<ProviderPoolSnapshotItem>(
                    metas["order"],
                    p => p.OrderPosition > 0 ? p.OrderPosition.ToString(CultureInfo.InvariantCulture) : "-")
                {
                    Align = ColumnAlign.End,
                    SortKey = p => p.OrderPosition > 0 ? p.OrderPosition : int.MaxValue
                },
                new PqTableColumn<ProviderPoolSnapshotItem>(
                    metas["provider"],
                    p => p.ProviderLabel),
                new PqTableColumn<ProviderPoolSnapshotItem>(
                    metas["pool"],
                    p => p.Agent),
                new PqTableColumn<ProviderPoolSnapshotItem>(
                    metas["plan"],
                    p => ProviderLimitsController.FormatPlanLabel(p.CostTier, p.Agent)),
                new PqTableColumn<ProviderPoolSnapshotItem>(
                    metas["status"],
                    p => ProviderLimitsController.ClassifyPoolState(p).DisplayWithCue)
                {
                    Tone = p => ParseTone(ProviderLimitsController.ClassifyPoolState(p).ToneName)
                },
                new PqTableColumn<ProviderPoolSnapshotItem>(
                    metas["limit"],
                    ProviderLimitsController.FormatLimitCell),
                new PqTableColumn<ProviderPoolSnapshotItem>(
                    metas["reset"],
                    p => ProviderLimitsController.FormatResetCell(p, DateTimeOffset.UtcNow)),
                new PqTableColumn<ProviderPoolSnapshotItem>(
                    metas["workers"],
                    p => p.HasRecord ? $"{p.LiveWorkers}/{p.MaxParallel}" : "-")
                {
                    Align = ColumnAlign.End
                },
                new PqTableColumn<ProviderPoolSnapshotItem>(
                    metas["activity"],
                    ProviderLimitsController.FormatActivityCell)
            };
        }

        private KitCommand[] BuildCommands()
        {
            return new[]
            {
                new KitCommand(
                    "limits.refresh",
                    "Refresh",
                    async ctx =>
                    {
                        await RefreshFromCliAsync().ConfigureAwait(false);
                        await ctx.Session.RefreshAsync().ConfigureAwait(false);
                    })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    Shortcut = "F5",
                    Description = "Refresh local and CLI provider limits."
                },
                new KitCommand(
                    "limits.clear-hold",
                    "Clear limit",
                    async ctx =>
                    {
                        ProviderPoolSnapshotItem? pool = ctx.SelectedRows?.OfType<ProviderPoolSnapshotItem>().FirstOrDefault();
                        if (pool == null || !pool.Held) return;
                        PortfolioCliResult res = await _dataService.RunPqCommandAsync(ProvidersController.BuildReleaseHoldArgs(pool.ProviderId)).ConfigureAwait(false);
                        if (res.Success)
                        {
                            _actionNote = $"Cleared limit hold for {pool.ProviderLabel}.";
                            ctx.Session.Notify(_actionNote, Tone.Ok);
                            await RefreshFromCliAsync().ConfigureAwait(false);
                            await ctx.Session.RefreshAsync().ConfigureAwait(false);
                        }
                        else
                        {
                            string msg = string.IsNullOrWhiteSpace(res.Message) ? "Could not clear limit hold." : res.Message;
                            ctx.Session.Notify(msg, Tone.Danger);
                        }
                    })
                {
                    Glyph = "action.release",
                    Place = CommandPlace.Bar,
                    NeedsSelection = true,
                    SingleSelection = true,
                    CanRun = ctx => ctx.SelectedRows?.OfType<ProviderPoolSnapshotItem>().FirstOrDefault()?.Held == true,
                    DisabledReason = _ => "Select a provider pool that currently has an active limit hold."
                },
                new KitCommand(
                    "limits.check-claude",
                    "Check Claude week",
                    async ctx =>
                    {
                        PortfolioCliResult res = await _dataService.RunPqCommandAsync(new[] { "reserve", "-Json" }).ConfigureAwait(false);
                        if (!res.Success)
                        {
                            ctx.Session.Notify(string.IsNullOrWhiteSpace(res.Message) ? "Could not check Claude weekly quota." : res.Message, Tone.Warning);
                            return;
                        }
                        WeeklyReserveReading reading = ProviderRoutesController.ParseWeeklyReserveJson(res.Output);
                        ctx.Session.Notify(
                            string.IsNullOrEmpty(reading.SummaryText) ? "Claude weekly check finished." : reading.SummaryText,
                            ParseTone(reading.ToneName));
                        await RefreshFromCliAsync().ConfigureAwait(false);
                        await ctx.Session.RefreshAsync().ConfigureAwait(false);
                    })
                {
                    Glyph = "action.limits",
                    Place = CommandPlace.Bar,
                    Description = "Read Claude weekly subscription quota now."
                },
                new KitCommand(
                    "limits.providers",
                    "Providers..",
                    _ =>
                    {
                        _openProviders?.Invoke();
                        return Task.CompletedTask;
                    })
                {
                    Glyph = "action.providers",
                    Place = CommandPlace.Bar,
                    Description = "Open the model providers ordering window."
                },
                new KitCommand(
                    "limits.auto-refresh",
                    "Auto-refresh (4s)",
                    ctx =>
                    {
                        _autoRefresh = !_autoRefresh;
                        PersistViewPreferences();
                        ctx.Session.Notify(_autoRefresh ? "Auto-refresh enabled (4 s)." : "Auto-refresh paused.", Tone.Neutral);
                        return ctx.Session.RefreshAsync();
                    })
                {
                    Place = CommandPlace.More,
                    Checked = () => _autoRefresh,
                    Description = "Automatically refresh local provider state every 4 seconds."
                }
            };
        }

        private async Task<IReadOnlyList<ProviderPoolSnapshotItem>> LoadPoolsAsync(CancellationToken ct)
        {
            ct.ThrowIfCancellationRequested();
            ProviderLimitsSnapshot local = ProviderLimitsController.LoadLocalSnapshot(_dataService.PortfolioRoot);
            if (!string.IsNullOrWhiteSpace(_lastAgentsJson))
            {
                try
                {
                    local = ProviderLimitsController.MergeAgentsJson(local, _lastAgentsJson);
                }
                catch
                {
                    // Keep local snapshot if cached CLI payload cannot be merged.
                }
            }
            else
            {
                await RefreshFromCliAsync(ct).ConfigureAwait(false);
                if (!string.IsNullOrWhiteSpace(_lastAgentsJson))
                {
                    try
                    {
                        local = ProviderLimitsController.MergeAgentsJson(local, _lastAgentsJson);
                    }
                    catch
                    {
                        // Keep local snapshot if CLI payload cannot be merged.
                    }
                }
            }

            _snapshot = local;
            return _snapshot.Pools;
        }

        private async Task RefreshFromCliAsync(CancellationToken ct = default)
        {
            PortfolioCliResult res = await _dataService.RunPqCommandAsync(new[] { "agents", "-Json" }, ct).ConfigureAwait(false);
            if (res.Success && !string.IsNullOrWhiteSpace(res.Output))
            {
                _lastAgentsJson = res.Output.Trim();
            }
        }

        private SettingGroup[] BuildDetailsGroups(ProviderPoolSnapshotItem pool)
        {
            string detailsText = ProviderLimitsController.FormatPoolDetails(pool, DateTimeOffset.UtcNow);
            ProviderPoolStateVerdict verdict = ProviderLimitsController.ClassifyPoolState(pool);

            return new[]
            {
                new SettingGroup("limits.details", $"{pool.ProviderLabel} ({pool.Agent})")
                {
                    InitiallyOpen = true,
                    Collapsible = false,
                    Rows = new SettingBase[]
                    {
                        new InfoSetting("limits.details.status", "Status")
                        {
                            Value = () => verdict.DisplayWithCue,
                            Tone = () => ParseTone(verdict.ToneName)
                        },
                        new InfoSetting("limits.details.body", "Details")
                        {
                            Value = () => detailsText,
                            Monospace = true,
                            IsData = true
                        }
                    }
                }
            };
        }

        private StatusLine BuildStatusLine()
        {
            ProviderLimitsSummary summary = ProviderLimitsController.BuildSummary(_snapshot);
            string suffix = string.IsNullOrEmpty(_actionNote) ? string.Empty : $" | {_actionNote}";
            return new StatusLine
            {
                Tone = ParseTone(summary.BadgeTone),
                Text = $"{summary.BadgeText} | {summary.SummaryText}{suffix}"
            };
        }

        private void PersistViewPreferences()
        {
            ProviderLimitsController.SaveSplitterAndAutoRefresh(_detailsHeightUnits, _autoRefresh, _rootOverride);
        }

        private static Tone ParseTone(string toneName)
        {
            return toneName switch
            {
                "Ok" => Tone.Ok,
                "Info" => Tone.Info,
                "Warning" => Tone.Warning,
                "Danger" => Tone.Danger,
                _ => Tone.Neutral
            };
        }
    }
}
