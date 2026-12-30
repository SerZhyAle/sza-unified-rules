using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Automation;
using System.Windows.Input;
using PQShell.Modern.Host;
using PQShell.Modern.State;
using PQShell.Modern.Tables;
using Sza.UiKit.Controls;
using Sza.UiKit.Host;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    public sealed class PqTableColumn<TRow>
    {
        public PqTableColumnMeta Meta { get; }
        public Func<TRow, string> Text { get; }
        public Func<TRow, string>? Secondary { get; set; }
        public Func<TRow, string>? Glyph { get; set; }
        public Func<TRow, Tone>? Tone { get; set; }
        public Func<TRow, IComparable>? SortKey { get; set; }
        public ColumnAlign Align { get; set; } = ColumnAlign.Start;
        public ColumnTrim Trim { get; set; } = ColumnTrim.End;
        public int MaxLines { get; set; } = 1;

        public PqTableColumn(PqTableColumnMeta meta, Func<TRow, string> text)
        {
            Meta = meta ?? throw new ArgumentNullException(nameof(meta));
            Text = text ?? throw new ArgumentNullException(nameof(text));
        }

        public ListColumn<TRow> ToKitColumn(bool visible)
        {
            return new ListColumn<TRow>(Meta.Id, Meta.Header, Text)
            {
                Secondary = Secondary,
                MinWidth = (int)Math.Round(Meta.MinWidth),
                MaxWidth = (int)Math.Round(Meta.MaxWidth),
                Weight = Meta.Weight,
                Priority = Meta.Priority,
                DefaultVisible = visible,
                Required = Meta.Required,
                Trim = Trim,
                MaxLines = MaxLines,
                Align = Align,
                Glyph = Glyph,
                Tone = Tone,
                Sortable = Meta.Sortable,
                SortKey = SortKey,
                LtrValue = Meta.LtrValue
            };
        }
    }

    public static class PqDataTableHost
    {
        public static PqDataTableHost<TRow> Create<TRow>(
            PqKitHost host,
            string contextKey,
            string tableId,
            string accessibleName,
            IReadOnlyList<PqTableColumn<TRow>> columns,
            Func<TRow, string> keySelector,
            string? defaultSortColumn = null,
            bool defaultSortDescending = false)
        {
            return new PqDataTableHost<TRow>(
                host,
                contextKey,
                tableId,
                accessibleName,
                columns,
                keySelector,
                defaultSortColumn,
                defaultSortDescending);
        }

        public static event Action<string, Exception>? LoadFailed;

        internal static void NotifyLoadFailed(string tableId, Exception ex)
        {
            LoadFailed?.Invoke(tableId, ex);
        }

        public static ListStateRecord ToListStateRecord(ListState? state)
        {
            if (state == null)
            {
                return new ListStateRecord();
            }
            return new ListStateRecord
            {
                Visible = state.Visible,
                Order = state.Order,
                Widths = state.Widths != null
                    ? new Dictionary<string, double>(state.Widths, StringComparer.Ordinal)
                    : new Dictionary<string, double>(StringComparer.Ordinal),
                SortColumn = state.SortColumn,
                SortDescending = state.SortDescending,
                Presentation = state.Presentation,
                Facets = state.Facets != null
                    ? new Dictionary<string, string>(state.Facets, StringComparer.Ordinal)
                    : new Dictionary<string, string>(StringComparer.Ordinal),
                DetailsHeightUnits = state.DetailsHeightUnits,
                DetailsWidthUnits = state.DetailsWidthUnits
            };
        }

        public static ListState ToListState(ListStateRecord? record)
        {
            if (record == null)
            {
                return new ListState();
            }
            return new ListState
            {
                Visible = record.Visible,
                Order = record.Order,
                Widths = record.Widths != null
                    ? new Dictionary<string, double>(record.Widths, StringComparer.Ordinal)
                    : new Dictionary<string, double>(StringComparer.Ordinal),
                SortColumn = record.SortColumn,
                SortDescending = record.SortDescending,
                Presentation = record.Presentation,
                Facets = record.Facets != null
                    ? new Dictionary<string, string>(record.Facets, StringComparer.Ordinal)
                    : new Dictionary<string, string>(StringComparer.Ordinal),
                DetailsHeightUnits = record.DetailsHeightUnits,
                DetailsWidthUnits = record.DetailsWidthUnits
            };
        }
    }

    /// <summary>
    /// Reusable <see cref="Sza.UiKit"/> table host supporting user column resize, drag-reorder,
    /// column visibility chooser, sort persistence in <c>modern-ui-state.json</c>, keyboard
    /// navigation, and accessible names/automation ids.
    /// </summary>
    public sealed class PqDataTableHost<TRow>
    {
        private readonly PqKitHost _host;
        private readonly Dictionary<string, PqTableColumn<TRow>> _columnMap;
        private readonly Func<TRow, string> _keySelector;

        public PqDataTableHost(
            PqKitHost host,
            string contextKey,
            string tableId,
            string accessibleName,
            IReadOnlyList<PqTableColumn<TRow>> columns,
            Func<TRow, string> keySelector,
            string? defaultSortColumn = null,
            bool defaultSortDescending = false)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _keySelector = keySelector ?? throw new ArgumentNullException(nameof(keySelector));
            if (columns == null || columns.Count == 0)
            {
                throw new ArgumentException("At least one column is required.", nameof(columns));
            }

            ContextKey = contextKey ?? string.Empty;
            TableId = tableId;
            AccessibleName = string.IsNullOrWhiteSpace(accessibleName) ? tableId : accessibleName;
            _columnMap = columns.ToDictionary(c => c.Meta.Id, StringComparer.Ordinal);

            State = new PqTableStateController(
                ContextKey,
                TableId,
                columns.Select(c => c.Meta).ToArray(),
                () => PqDataTableHost.ToListStateRecord(_host.LoadListState(ContextKey, TableId)),
                rec => _host.SaveListState(ContextKey, TableId, PqDataTableHost.ToListState(rec)),
                defaultSortColumn,
                defaultSortDescending);
        }

        public string ContextKey { get; }
        public string TableId { get; }
        public string AccessibleName { get; }
        public PqTableStateController State { get; }

        public IReadOnlyList<TRow> ApplySort(IEnumerable<TRow> rows)
        {
            IReadOnlyList<TRow> list = rows as IReadOnlyList<TRow> ?? rows.ToArray();
            string? sortId = State.SortColumn;
            if (string.IsNullOrEmpty(sortId) || !_columnMap.TryGetValue(sortId, out PqTableColumn<TRow>? col) || !col.Meta.Sortable)
            {
                return list;
            }

            Func<TRow, IComparable> keyFn = col.SortKey ?? (row => col.Text(row) ?? string.Empty);
            IOrderedEnumerable<TRow> ordered = State.SortDescending
                ? list.OrderByDescending(keyFn)
                : list.OrderBy(keyFn);
            return ordered.ToArray();
        }

        public KitCommand BuildColumnChooserCommand()
        {
            return new KitCommand("table.columns", "Columns", _ => Task.CompletedTask)
            {
                Glyph = "action.columns",
                Place = CommandPlace.More,
                Description = $"Choose visible columns for {AccessibleName}.",
                Submenu = () =>
                {
                    var items = new List<KitCommand>();
                    foreach (PqTableColumnChooserItem chooserItem in State.GetColumnChooserItems())
                    {
                        string colId = chooserItem.ColumnId;
                        bool required = chooserItem.IsRequired;
                        items.Add(new KitCommand(
                            $"table.columns.toggle.{colId}",
                            chooserItem.Header,
                            ctx =>
                            {
                                if (State.ToggleColumnVisibility(colId))
                                {
                                    return ctx.Session.RefreshAsync();
                                }
                                return Task.CompletedTask;
                            })
                        {
                            Checked = () => State.IsColumnVisible(colId),
                            CanRun = _ => !required,
                            DisabledReason = _ => required ? "This column is required." : string.Empty
                        });
                    }

                    items.Add(new KitCommand(
                        "table.columns.reset",
                        "Reset columns",
                        ctx =>
                        {
                            State.ResetToDefaults();
                            return ctx.Session.RefreshAsync();
                        })
                    {
                        StartsGroup = true,
                        Glyph = "action.refresh",
                        Description = "Restore default column order, widths, visibility, and sort."
                    });

                    return items.ToArray();
                }
            };
        }

        public ListSpec<TRow> BuildListSpec(
            Func<CancellationToken, Task<IReadOnlyList<TRow>>> loadRows,
            IEnumerable<KitCommand>? commands = null,
            string? emptyText = null,
            string? emptyDetail = null,
            bool multiSelect = false,
            Func<TRow, string>? filterText = null,
            Func<TRow, Tone>? rowTone = null,
            Func<TRow, SettingGroup[]>? details = null,
            string? defaultCommand = null)
        {
            if (loadRows == null)
            {
                throw new ArgumentNullException(nameof(loadRows));
            }

            ListColumn<TRow>[] orderedKitColumns = State.ColumnOrder
                .Select(id => _columnMap[id].ToKitColumn(State.IsColumnVisible(id)))
                .ToArray();

            var commandList = new List<KitCommand>();
            if (commands != null)
            {
                commandList.AddRange(commands);
            }
            commandList.Add(BuildColumnChooserCommand());

            IReadOnlyList<TRow>? kept = null;
            return new ListSpec<TRow>(TableId, _keySelector, async ct =>
            {
                try
                {
                    // Off screen the timer still ticks; the rows last read answer it.
                    IReadOnlyList<TRow> rows = !PQShell.Modern.Host.ShellActivity.OnScreen && kept != null
                        ? kept
                        : kept = await loadRows(ct).ConfigureAwait(true);
                    return ApplySort(rows);
                }
                catch (Exception ex)
                {
                    PqDataTableHost.NotifyLoadFailed(TableId, ex);
                    throw;
                }
            })
            {
                Columns = orderedKitColumns,
                Commands = commandList.ToArray(),
                DefaultCommand = defaultCommand,
                MultiSelect = multiSelect,
                RowRule = true,
                Filter = true,
                Sizing = ColumnSizing.User,
                Presentations = ListPresentation.Details | ListPresentation.Compact,
                DefaultPresentation = ListPresentation.Details,
                PresentationSwitch = false,
                CheckCaption = AccessibleName,
                DefaultSort = State.SortColumn,
                DefaultSortDescending = State.SortDescending,
                SortChosen = (colId, desc) => State.SetSort(colId, desc),
                Unsorted = () => State.SetSort(null, false),
                FilterText = filterText,
                RowTone = rowTone,
                Details = details,
                Empty = () => new EmptyState(emptyText ?? "Nothing to show")
                {
                    Detail = emptyDetail ?? string.Empty,
                    AutomationId = $"pq.table.{TableId}.empty"
                }
            };
        }

        public ListPage BuildListPage(
            Func<CancellationToken, Task<IReadOnlyList<TRow>>> loadRows,
            IEnumerable<KitCommand>? commands = null,
            string? emptyText = null,
            string? emptyDetail = null,
            bool multiSelect = false,
            Func<TRow, string>? filterText = null,
            Func<TRow, Tone>? rowTone = null,
            Func<TRow, SettingGroup[]>? details = null,
            string? defaultCommand = null,
            SettingGroup[]? above = null,
            SettingGroup[]? shared = null,
            ListPageView[]? views = null,
            TimeSpan refreshEvery = default,
            KitCommand[]? pageCommands = null)
        {
            ListSpec<TRow> spec = BuildListSpec(
                loadRows,
                commands,
                emptyText,
                emptyDetail,
                multiSelect,
                filterText,
                rowTone,
                details,
                defaultCommand);

            return new ListPage
            {
                List = spec,
                ToolsInHeader = true,
                Above = above,
                Shared = shared,
                Views = views,
                RefreshEvery = refreshEvery,
                Commands = pageCommands
            };
        }

        public KitList CreateKitList(ListSpec<TRow> spec, IPageSession session)
        {
            if (spec == null)
            {
                throw new ArgumentNullException(nameof(spec));
            }
            if (session == null)
            {
                throw new ArgumentNullException(nameof(session));
            }

            var list = new KitList(spec, session, TableId);
            AutomationProperties.SetName(list, AccessibleName);
            AutomationProperties.SetAutomationId(list, $"pq.table.{TableId}");

            list.PreviewKeyDown += (_, args) =>
            {
                if (args == null)
                {
                    return;
                }
                if (args.Key == Key.Apps || (args.Key == Key.F10 && Keyboard.Modifiers == ModifierKeys.Shift))
                {
                    list.OpenRowMenu();
                    args.Handled = true;
                }
                else if (args.Key == Key.F5 || (args.Key == Key.R && Keyboard.Modifiers == ModifierKeys.Control))
                {
                    _ = list.RefreshAsync();
                    args.Handled = true;
                }
                else if (args.Key == Key.Escape)
                {
                    list.ResetSelection();
                    args.Handled = true;
                }
            };

            return list;
        }
    }
}
