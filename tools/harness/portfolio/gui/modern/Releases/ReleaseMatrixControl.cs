#nullable enable
// CANONR-1086 (child 4/5 of CANONR-0938): multi-channel release matrix. A pure-.NET controller
// (channel cells, closed-without-build backlog, filter chips, overdue threshold, probes) and a
// Sza.UiKit table with user-resizable columns.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
#if !PQSHELL_RELEASES_CORE_ONLY
using System.Windows.Automation;
using System.Windows.Controls;
using PQShell.Modern.Host;
using PQShell.Modern.Tables;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Releases
{
    public enum ReleaseMatrixFilter
    {
        All,
        Overdue,
        InFlight,
        BlockedOrError,
        InPrep,
    }

    public sealed class ReleaseMatrixCell
    {
        public ReleaseMatrixCell(string text, ReleaseTone tone)
        {
            Text = text;
            Tone = tone;
        }

        public string Text { get; }
        public ReleaseTone Tone { get; }
    }

    public sealed class ReleaseMatrixRowItem
    {
        public ReleaseMatrixRowItem(ReleaseProjectMatrixRow source)
        {
            Source = source ?? throw new ArgumentNullException(nameof(source));

            var cells = new Dictionary<string, ReleaseMatrixCell>(StringComparer.Ordinal);
            foreach (string column in ReleaseProjectMatrixRow.MatrixColumns)
            {
                source.ChannelsByColumn.TryGetValue(column, out IReadOnlyList<ReleaseChannelEntry>? entries);
                cells[column] = BuildCell(source, entries ?? Array.Empty<ReleaseChannelEntry>());
            }

            Cells = cells;
        }

        public ReleaseProjectMatrixRow Source { get; }
        public string Key => Source.Key;
        public IReadOnlyDictionary<string, ReleaseMatrixCell> Cells { get; }
        public bool IsOverdue => Source.IsBacklogOverdue;

        /// <summary>Overdue rows first, then by count; an unknown count sorts below zero.</summary>
        public int BacklogSortKey => (IsOverdue ? 1000000 : 0) + (Source.ClosedWithoutBuildCount ?? -1);

        public ReleaseTone BacklogTone => ReleaseCenterThemeAdapter.ForBacklog(IsOverdue);

        public string BacklogText => Source.ClosedWithoutBuildCount.HasValue
            ? BacklogTone.Compose(Source.ClosedWithoutBuildCount.Value.ToString(CultureInfo.InvariantCulture))
            : "unknown";

        /// <summary>Why the release records cannot be trusted; empty when they were read.</summary>
        public static string LedgerProblem(ReleaseProjectMatrixRow row) =>
            row.ErrorText.Length > 0
                ? row.ErrorText
                : row.Warnings.FirstOrDefault(w => w.StartsWith("channels.json does not parse", StringComparison.Ordinal)) ?? string.Empty;

        public ReleaseTone ProjectTone =>
            LedgerProblem(Source).Length > 0 ? ReleaseCenterThemeAdapter.ForLedgerError()
            : !Source.HasLedger ? ReleaseCenterThemeAdapter.ForNoLedger()
            : Source.PrepChecklist.FreezeActive ? ReleaseCenterThemeAdapter.ForFreeze()
            : ReleaseCenterThemeAdapter.Plain;

        /// <summary>Plain explanation under the project key; empty when the row needs none.</summary>
        public string ProjectNote
        {
            get
            {
                if (LedgerProblem(Source).Length > 0)
                {
                    return ProjectTone.Compose("release records cannot be read: " + LedgerProblem(Source));
                }

                if (!Source.HasLedger)
                {
                    return ProjectTone.Compose("no ledger - this project records no releases yet");
                }

                if (!Source.PrepChecklist.Open)
                {
                    return string.Empty;
                }

                string phase = "release prep: " + Source.PrepChecklist.Phase;
                return Source.PrepChecklist.FreezeActive ? ProjectTone.Compose(phase) : phase;
            }
        }

        public bool Matches(ReleaseMatrixFilter filter)
        {
            return filter switch
            {
                ReleaseMatrixFilter.Overdue => IsOverdue,
                ReleaseMatrixFilter.InFlight => Entries().Any(e => e.State == ReleaseChannelState.InReview),
                ReleaseMatrixFilter.BlockedOrError => LedgerProblem(Source).Length > 0 || Entries().Any(
                    e => e.State == ReleaseChannelState.Blocked || e.State == ReleaseChannelState.Error),
                ReleaseMatrixFilter.InPrep => Source.PrepChecklist.Exists && Source.PrepChecklist.Open,
                _ => true,
            };
        }

        private IEnumerable<ReleaseChannelEntry> Entries() => Source.ChannelsByColumn.Values.SelectMany(v => v);

        private static ReleaseMatrixCell BuildCell(ReleaseProjectMatrixRow row, IReadOnlyList<ReleaseChannelEntry> entries)
        {
            if (LedgerProblem(row).Length > 0)
            {
                ReleaseTone error = ReleaseCenterThemeAdapter.ForLedgerError();
                return new ReleaseMatrixCell(error.Compose(error.Label), error);
            }

            if (!row.HasLedger)
            {
                ReleaseTone none = ReleaseCenterThemeAdapter.ForNoLedger();
                return new ReleaseMatrixCell(none.Compose(none.Label), none);
            }

            if (entries.Count == 0)
            {
                return new ReleaseMatrixCell("-", ReleaseCenterThemeAdapter.Plain);
            }

            ReleaseChannelEntry worst = entries.OrderByDescending(e => Priority(e.State)).First();
            ReleaseTone tone = ReleaseCenterThemeAdapter.ForChannelState(worst.State);
            string caption = tone.Label;
            if (worst.State == ReleaseChannelState.InReview && worst.InFlight.Count > 0)
            {
                caption = worst.InFlight.OrderByDescending(v => v.At, StringComparer.Ordinal).First().Version;
                if (worst.LiveVersion.Length > 0)
                {
                    caption += " (live " + worst.LiveVersion + ")";
                }
            }
            else if (worst.State == ReleaseChannelState.Live && worst.LiveVersion.Length > 0)
            {
                caption = worst.LiveVersion;
            }

            if (entries.Count > 1)
            {
                caption += " +" + (entries.Count - 1).ToString(CultureInfo.InvariantCulture);
            }

            return new ReleaseMatrixCell(tone.Compose(caption), tone);
        }

        private static int Priority(ReleaseChannelState state)
        {
            return state switch
            {
                ReleaseChannelState.Error => 7,
                ReleaseChannelState.Blocked => 6,
                ReleaseChannelState.InReview => 5,
                ReleaseChannelState.Unverified => 4,
                ReleaseChannelState.Live => 3,
                ReleaseChannelState.Superseded => 2,
                ReleaseChannelState.Withdrawn => 1,
                _ => 0,
            };
        }
    }

    public sealed class ReleaseMatrixFilterChip
    {
        public ReleaseMatrixFilterChip(ReleaseMatrixFilter filter, string label, int count, bool active)
        {
            Filter = filter;
            Label = label;
            Count = count;
            IsActive = active;
        }

        public ReleaseMatrixFilter Filter { get; }
        public string Label { get; }
        public int Count { get; }
        public bool IsActive { get; }

        public string Caption => string.Format(
            CultureInfo.InvariantCulture, "{0}{1} ({2})", IsActive ? "[x] " : string.Empty, Label, Count);
    }

    public sealed class ReleaseMatrixController : IDisposable
    {
        public const string ProjectColumnId = "project";
        public const string BacklogColumnId = "closed";
        public const string BacklogColumnHeader = "Closed without build";

        public static readonly IReadOnlyList<int> ThresholdPresets = new[] { 1, 3, 5, 10, 20, 50 };

        private static readonly IReadOnlyDictionary<string, string> Headers = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["github"] = "GitHub",
            ["winget"] = "winget",
            ["msstore"] = "MS Store",
            ["play"] = "Play",
            ["chrome"] = "Chrome",
            ["edge"] = "Edge",
            ["vscode"] = "VS Code",
            ["other"] = "Other",
        };

        private readonly IReleaseCommandCenterFeed _feed;
        private ReleaseMatrixRowItem[] _rows = Array.Empty<ReleaseMatrixRowItem>();
        private ReleaseMatrixFilter _filter = ReleaseMatrixFilter.All;
        private int _disposed;

        public ReleaseMatrixController(IReleaseCommandCenterFeed feed)
        {
            _feed = feed ?? throw new ArgumentNullException(nameof(feed));
            _feed.SnapshotUpdated += OnSnapshotUpdated;
            _feed.ProbeCompleted += OnProbeCompleted;
            Rebuild(_feed.LatestSnapshot);
        }

        public event EventHandler? StateChanged;
        public event EventHandler? SelectionChanged;

        public string SelectedProjectKey { get; private set; } = string.Empty;
        public string StatusText { get; private set; } = string.Empty;
        public bool IsProbingAll { get; private set; }

        public IReadOnlyList<ReleaseMatrixRowItem> AllRows => _rows;

        public IReadOnlyList<ReleaseMatrixRowItem> VisibleRows => _rows.Where(r => r.Matches(_filter)).ToArray();

        public static string ColumnHeader(string column) => Headers.TryGetValue(column, out string? header) ? header : column;

        public ReleaseMatrixFilter Filter
        {
            get => _filter;
            set
            {
                if (_filter != value)
                {
                    _filter = value;
                    Raise(StateChanged);
                }
            }
        }

        public int OverdueThreshold
        {
            get => _feed.OverdueThreshold;
            set
            {
                _feed.OverdueThreshold = ReleaseCenterSnapshot.ClampOverdueThreshold(value);
                Rebuild(_feed.LatestSnapshot);
                Raise(StateChanged);
            }
        }

        public IReadOnlyList<ReleaseMatrixFilterChip> FilterChips
        {
            get
            {
                ReleaseMatrixRowItem[] rows = _rows;
                ReleaseMatrixFilterChip Chip(ReleaseMatrixFilter filter, string label) =>
                    new ReleaseMatrixFilterChip(filter, label, rows.Count(r => r.Matches(filter)), filter == _filter);

                return new[]
                {
                    Chip(ReleaseMatrixFilter.All, "All"),
                    Chip(ReleaseMatrixFilter.Overdue, "Overdue"),
                    Chip(ReleaseMatrixFilter.InFlight, "In Flight"),
                    Chip(ReleaseMatrixFilter.BlockedOrError, "Blocked/Error"),
                    Chip(ReleaseMatrixFilter.InPrep, "In Prep"),
                };
            }
        }

        public ReleaseMatrixRowItem? SelectedRow => _rows.FirstOrDefault(
            r => string.Equals(r.Key, SelectedProjectKey, StringComparison.OrdinalIgnoreCase));

        public void Select(string? projectKey)
        {
            string key = (projectKey ?? string.Empty).Trim();
            if (key.Length == 0 || string.Equals(key, SelectedProjectKey, StringComparison.Ordinal))
            {
                return;
            }

            SelectedProjectKey = key;
            Raise(SelectionChanged);
        }

        public void Refresh()
        {
            Rebuild(_feed.RefreshNow());
            Raise(StateChanged);
        }

        public async Task<ReleaseProbeRunResult> ProbeAllAsync(CancellationToken ct = default)
        {
            IsProbingAll = true;
            StatusText = "Probing all channels..";
            Raise(StateChanged);
            try
            {
                return await _feed.ProbeAllChannelsAsync(null, false, ct).ConfigureAwait(false);
            }
            finally
            {
                IsProbingAll = false;
                Raise(StateChanged);
            }
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0)
            {
                return;
            }

            _feed.SnapshotUpdated -= OnSnapshotUpdated;
            _feed.ProbeCompleted -= OnProbeCompleted;
        }

        private void Rebuild(ReleaseCenterSnapshot snapshot)
        {
            _rows = snapshot.Repos.Select(r => new ReleaseMatrixRowItem(r)).ToArray();
        }

        private void OnSnapshotUpdated(object? sender, ReleaseSnapshotUpdatedEventArgs e)
        {
            Rebuild(e.Snapshot);
            Raise(StateChanged);
        }

        private void OnProbeCompleted(object? sender, ReleaseProbeCompletedEventArgs e)
        {
            StatusText = e.Result.Summary.Length > 0 ? e.Result.Summary : e.Result.Message;
            Raise(StateChanged);
        }

        private void Raise(EventHandler? handler) => handler?.Invoke(this, EventArgs.Empty);
    }

#if !PQSHELL_RELEASES_CORE_ONLY
    /// <summary>Command bar, filter chips and the release table.</summary>
    public sealed class ReleaseMatrixControl : DockPanel, IDisposable
    {
        public const string TableId = "releases-command-center";

        private readonly ReleaseMatrixController _controller;
        private readonly KitCommandBar _commandBar;
        private readonly KitChipStrip _filterStrip;
        private readonly KitList _list;
        private bool _disposed;

        public ReleaseMatrixControl(
            PqKitHost host,
            ReleaseMatrixController controller,
            IPageSession session,
            string contextKey,
            IEnumerable<KitCommand>? extraCommands = null)
        {
            if (host == null) throw new ArgumentNullException(nameof(host));
            _controller = controller ?? throw new ArgumentNullException(nameof(controller));

            LastChildFill = true;
            AutomationProperties.SetName(this, "Release matrix");
            AutomationProperties.SetAutomationId(this, "pq.releases.matrix");

            var commands = new List<KitCommand>
            {
                new KitCommand("releases.probe-all", "Probe All Channels", async ctx =>
                {
                    ReleaseProbeRunResult result = await _controller.ProbeAllAsync().ConfigureAwait(true);
                    ctx.Session.Notify(_controller.StatusText, result.Ok ? Sza.UiKit.Model.Tone.Ok : Sza.UiKit.Model.Tone.Warning);
                })
                {
                    Glyph = "action.preview",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    CanRun = _ => !_controller.IsProbingAll,
                    Description = "Read-only probe of every declared channel."
                },
                new KitCommand("releases.refresh", "Refresh", _ =>
                {
                    _controller.Refresh();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    Description = "Reread the release records from disk without probing stores."
                },
                new KitCommand("releases.threshold", "Overdue threshold", _ => Task.CompletedTask)
                {
                    Place = CommandPlace.Bar,
                    LiveCaption = () => string.Format(CultureInfo.InvariantCulture, "Overdue at {0}+", _controller.OverdueThreshold),
                    Submenu = BuildThresholdCommands,
                    Description = "Tickets closed without a build from which a project is highlighted."
                }
            };
            if (extraCommands != null)
            {
                commands.AddRange(extraCommands);
            }

            _commandBar = new KitCommandBar(commands.ToArray(), () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), session)) { Wraps = true };
            AutomationProperties.SetName(_commandBar, "Release matrix actions");
            var barSurface = new KitBarSurface(hairlineAtTop: false) { Child = _commandBar };
            SetDock(barSurface, Dock.Top);
            Children.Add(barSurface);

            _filterStrip = new KitChipStrip(BuildFilterChips);
            AutomationProperties.SetName(_filterStrip, "Release matrix filter");
            var chipSurface = new KitBarSurface(hairlineAtTop: false) { Child = _filterStrip };
            SetDock(chipSurface, Dock.Top);
            Children.Add(chipSurface);

            PqDataTableHost<ReleaseMatrixRowItem> table = PqDataTableHost.Create(
                host,
                contextKey,
                TableId,
                "Release matrix",
                BuildColumns(),
                r => r.Key,
                defaultSortColumn: ReleaseMatrixController.BacklogColumnId,
                defaultSortDescending: true);
            ListSpec<ReleaseMatrixRowItem> spec = table.BuildListSpec(
                _ => Task.FromResult(_controller.VisibleRows),
                emptyText: "No projects match this filter",
                emptyDetail: "Choose All, or register a project to see its releases.",
                filterText: r => r.Key + " " + r.ProjectNote);
            _list = table.CreateKitList(spec, session);
            _list.CursorChanged += OnCursorChanged;
            Children.Add(_list);

            _controller.StateChanged += OnStateChanged;
            _ = _list.RefreshAsync();
        }

        public void RefreshCommands() => _commandBar.Refresh();

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _controller.StateChanged -= OnStateChanged;
            _list.CursorChanged -= OnCursorChanged;
        }

        private static IReadOnlyList<PqTableColumn<ReleaseMatrixRowItem>> BuildColumns()
        {
            var columns = new List<PqTableColumn<ReleaseMatrixRowItem>>
            {
                new PqTableColumn<ReleaseMatrixRowItem>(
                    new PqTableColumnMeta { Id = ReleaseMatrixController.ProjectColumnId, Header = "Project", Required = true, MinWidth = 110, DefaultWidth = 190, Priority = 1 },
                    r => r.Key)
                {
                    Secondary = r => r.ProjectNote,
                    MaxLines = 2,
                    Tone = r => ToKitTone(r.ProjectTone)
                },
                new PqTableColumn<ReleaseMatrixRowItem>(
                    new PqTableColumnMeta { Id = ReleaseMatrixController.BacklogColumnId, Header = ReleaseMatrixController.BacklogColumnHeader, MinWidth = 90, DefaultWidth = 150, Priority = 2 },
                    r => r.BacklogText)
                {
                    Tone = r => ToKitTone(r.BacklogTone),
                    SortKey = r => r.BacklogSortKey
                }
            };

            int priority = 3;
            foreach (string column in ReleaseProjectMatrixRow.MatrixColumns)
            {
                string captured = column;
                columns.Add(new PqTableColumn<ReleaseMatrixRowItem>(
                    new PqTableColumnMeta { Id = captured, Header = ReleaseMatrixController.ColumnHeader(captured), MinWidth = 80, DefaultWidth = 140, Priority = priority++ },
                    r => r.Cells[captured].Text)
                {
                    Tone = r => ToKitTone(r.Cells[captured].Tone)
                });
            }

            return columns;
        }

        internal static Tone ToKitTone(ReleaseTone tone)
        {
            return tone.Kind switch
            {
                ReleaseToneKind.Ok => Sza.UiKit.Model.Tone.Ok,
                ReleaseToneKind.Info => Sza.UiKit.Model.Tone.Info,
                ReleaseToneKind.Warning => Sza.UiKit.Model.Tone.Warning,
                ReleaseToneKind.Danger => Sza.UiKit.Model.Tone.Danger,
                _ => Sza.UiKit.Model.Tone.Neutral
            };
        }

        private KitCommand[] BuildThresholdCommands()
        {
            KitCommand Set(string id, string caption, Func<int> value) => new KitCommand(id, caption, _ =>
            {
                _controller.OverdueThreshold = value();
                return Task.CompletedTask;
            });

            var items = ReleaseMatrixController.ThresholdPresets.Select(preset =>
            {
                KitCommand command = Set(
                    "releases.threshold." + preset.ToString(CultureInfo.InvariantCulture),
                    preset.ToString(CultureInfo.InvariantCulture) + " tickets",
                    () => preset);
                command.Checked = () => _controller.OverdueThreshold == preset;
                return command;
            }).ToList();
            items.Add(Set("releases.threshold.lower", "One lower", () => _controller.OverdueThreshold - 1));
            items.Add(Set("releases.threshold.raise", "One higher", () => _controller.OverdueThreshold + 1));
            return items.ToArray();
        }

        private KitChip[] BuildFilterChips()
        {
            return _controller.FilterChips.Select(chip =>
            {
                ReleaseMatrixFilter filter = chip.Filter;
                string id = "releases.filter." + filter.ToString().ToLowerInvariant();
                return new KitChip(id, chip.Caption, chip.Caption)
                {
                    Tone = chip.IsActive ? Sza.UiKit.Model.Tone.Info : Sza.UiKit.Model.Tone.Neutral,
                    ToolTip = "Show " + chip.Label + " projects.",
                    Command = new KitCommand(id, chip.Caption, _ =>
                    {
                        _controller.Filter = filter;
                        return Task.CompletedTask;
                    })
                };
            }).ToArray();
        }

        private void OnCursorChanged(object? sender, EventArgs e)
        {
            _controller.Select(_list.Selection.CursorKey);
        }

        private void OnStateChanged(object? sender, EventArgs e)
        {
            if (!Dispatcher.CheckAccess())
            {
                _ = Dispatcher.BeginInvoke(new Action(() => OnStateChanged(sender, e)));
                return;
            }

            if (_disposed)
            {
                return;
            }

            _filterStrip.Refresh();
            _commandBar.Refresh();
            _ = _list.RefreshAsync();
        }
    }
#endif
}
