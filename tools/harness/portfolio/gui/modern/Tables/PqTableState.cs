using System;
using System.Collections.Generic;
using System.Linq;
using PQShell.Modern.State;

namespace PQShell.Modern.Tables
{
    public sealed class PqTableColumnMeta
    {
        public string Id { get; set; } = string.Empty;
        public string Header { get; set; } = string.Empty;
        public string AccessibleDescription { get; set; } = string.Empty;
        public double MinWidth { get; set; } = 60;
        public double MaxWidth { get; set; } = 600;
        public double DefaultWidth { get; set; } = 120;
        public double Weight { get; set; } = 1.0;
        public int Priority { get; set; }
        public bool DefaultVisible { get; set; } = true;
        public bool Required { get; set; }
        public bool Sortable { get; set; } = true;
        public bool LtrValue { get; set; }

        public double ClampWidth(double rawWidth)
        {
            double min = MinWidth > 0 ? MinWidth : 24;
            double value = double.IsNaN(rawWidth) || double.IsInfinity(rawWidth) || rawWidth <= 0
                ? DefaultWidth
                : rawWidth;
            if (value < min)
            {
                value = min;
            }
            if (MaxWidth > 0 && value > MaxWidth)
            {
                value = MaxWidth;
            }
            return value;
        }
    }

    public sealed class PqTableColumnChooserItem
    {
        public string ColumnId { get; set; } = string.Empty;
        public string Header { get; set; } = string.Empty;
        public bool IsVisible { get; set; }
        public bool IsRequired { get; set; }
        public int DisplayIndex { get; set; }
        public double Width { get; set; }
    }

    /// <summary>
    /// Pure-.NET persistence and normalization engine for table column widths, drag-reorder order,
    /// visibility chooser state, and sort preference, backed by <see cref="ListStateRecord"/> inside
    /// <c>modern-ui-state.json</c>.
    /// </summary>
    public sealed class PqTableStateController
    {
        private readonly List<PqTableColumnMeta> _columns;
        private readonly Dictionary<string, PqTableColumnMeta> _columnMap;
        private readonly Func<ListStateRecord?> _loadRecord;
        private readonly Action<ListStateRecord> _saveRecord;
        private readonly string? _defaultSortColumn;
        private readonly bool _defaultSortDescending;

        private List<string> _columnOrder = new List<string>();
        private HashSet<string> _visibleColumns = new HashSet<string>(StringComparer.Ordinal);
        private Dictionary<string, double> _columnWidths = new Dictionary<string, double>(StringComparer.Ordinal);
        private string? _sortColumn;
        private bool _sortDescending;

        public PqTableStateController(
            string contextKey,
            string tableId,
            IReadOnlyList<PqTableColumnMeta> columns,
            Func<ListStateRecord?> loadRecord,
            Action<ListStateRecord> saveRecord,
            string? defaultSortColumn = null,
            bool defaultSortDescending = false)
        {
            if (string.IsNullOrWhiteSpace(tableId))
            {
                throw new ArgumentException("Table id is required.", nameof(tableId));
            }
            if (columns == null || columns.Count == 0)
            {
                throw new ArgumentException("At least one column definition is required.", nameof(columns));
            }

            ContextKey = contextKey ?? string.Empty;
            TableId = tableId;
            _columns = new List<PqTableColumnMeta>(columns.Count);
            _columnMap = new Dictionary<string, PqTableColumnMeta>(StringComparer.Ordinal);
            foreach (PqTableColumnMeta col in columns)
            {
                if (col == null || string.IsNullOrWhiteSpace(col.Id))
                {
                    throw new ArgumentException("Every column must have a non-empty id.", nameof(columns));
                }
                if (_columnMap.ContainsKey(col.Id))
                {
                    throw new ArgumentException($"Duplicate column id '{col.Id}'.", nameof(columns));
                }
                _columns.Add(col);
                _columnMap[col.Id] = col;
            }

            _loadRecord = loadRecord ?? throw new ArgumentNullException(nameof(loadRecord));
            _saveRecord = saveRecord ?? throw new ArgumentNullException(nameof(saveRecord));
            _defaultSortColumn = defaultSortColumn;
            _defaultSortDescending = defaultSortDescending;

            Load();
        }

        public string ContextKey { get; }
        public string TableId { get; }
        public string StateKey => string.Concat(ContextKey, "|", TableId);

        public IReadOnlyList<PqTableColumnMeta> Columns => _columns;
        public IReadOnlyList<string> ColumnOrder => _columnOrder;
        public IReadOnlyList<string> VisibleColumns => _columnOrder.Where(id => _visibleColumns.Contains(id)).ToArray();
        public IReadOnlyList<string> HiddenColumns => _columnOrder.Where(id => !_visibleColumns.Contains(id)).ToArray();
        public IReadOnlyDictionary<string, double> ColumnWidths => _columnWidths;
        public string? SortColumn => _sortColumn;
        public bool SortDescending => _sortDescending;

        public event EventHandler? StateChanged;

        public static PqTableStateController CreateForStore(
            string contextKey,
            string tableId,
            IReadOnlyList<PqTableColumnMeta> columns,
            string? rootOverride = null,
            string? defaultSortColumn = null,
            bool defaultSortDescending = false)
        {
            string key = string.Concat(contextKey ?? string.Empty, "|", tableId ?? string.Empty);
            return new PqTableStateController(
                contextKey ?? string.Empty,
                tableId ?? string.Empty,
                columns,
                () =>
                {
                    ModernUiStateData data = ModernUiStateStore.Load(rootOverride);
                    return data.ListStates.TryGetValue(key, out ListStateRecord? rec) ? rec : null;
                },
                rec =>
                {
                    ModernUiStateData data = ModernUiStateStore.Load(rootOverride);
                    data.ListStates[key] = rec;
                    ModernUiStateStore.Save(data, rootOverride);
                },
                defaultSortColumn,
                defaultSortDescending);
        }

        public void Load()
        {
            ApplyListStateRecord(_loadRecord());
        }

        public void Save()
        {
            _saveRecord(ToListStateRecord());
        }

        public void ApplyListStateRecord(ListStateRecord? record)
        {
            var order = new List<string>(_columns.Count);
            var seen = new HashSet<string>(StringComparer.Ordinal);
            if (record?.Order != null)
            {
                foreach (string id in record.Order)
                {
                    if (_columnMap.ContainsKey(id) && seen.Add(id))
                    {
                        order.Add(id);
                    }
                }
            }
            foreach (PqTableColumnMeta col in _columns)
            {
                if (seen.Add(col.Id))
                {
                    order.Add(col.Id);
                }
            }

            var visible = new HashSet<string>(StringComparer.Ordinal);
            if (record?.Visible != null)
            {
                foreach (string id in record.Visible)
                {
                    if (_columnMap.ContainsKey(id))
                    {
                        visible.Add(id);
                    }
                }
                // Newly added columns not present in a persisted Order array inherit DefaultVisible.
                var persistedKnownOrder = new HashSet<string>(
                    (record.Order ?? Array.Empty<string>()).Where(id => _columnMap.ContainsKey(id)),
                    StringComparer.Ordinal);
                foreach (PqTableColumnMeta col in _columns)
                {
                    if (col.Required || (col.DefaultVisible && !persistedKnownOrder.Contains(col.Id)))
                    {
                        visible.Add(col.Id);
                    }
                }
            }
            else
            {
                foreach (PqTableColumnMeta col in _columns)
                {
                    if (col.Required || col.DefaultVisible)
                    {
                        visible.Add(col.Id);
                    }
                }
            }

            if (visible.Count == 0)
            {
                visible.Add(order[0]);
            }

            var widths = new Dictionary<string, double>(StringComparer.Ordinal);
            foreach (PqTableColumnMeta col in _columns)
            {
                double raw = col.DefaultWidth;
                if (record?.Widths != null && record.Widths.TryGetValue(col.Id, out double savedWidth))
                {
                    raw = savedWidth;
                }
                widths[col.Id] = col.ClampWidth(raw);
            }

            string? sortCol = record?.SortColumn;
            bool sortDesc = record?.SortDescending ?? _defaultSortDescending;
            if (record == null)
            {
                sortCol = _defaultSortColumn;
                sortDesc = _defaultSortDescending;
            }
            if (string.IsNullOrWhiteSpace(sortCol)
                || !_columnMap.TryGetValue(sortCol, out PqTableColumnMeta? sortMeta)
                || !sortMeta.Sortable)
            {
                sortCol = null;
                sortDesc = false;
            }

            _columnOrder = order;
            _visibleColumns = visible;
            _columnWidths = widths;
            _sortColumn = sortCol;
            _sortDescending = sortDesc;
        }

        public ListStateRecord ToListStateRecord()
        {
            return new ListStateRecord
            {
                Order = _columnOrder.ToArray(),
                Visible = VisibleColumns.ToArray(),
                Widths = new Dictionary<string, double>(_columnWidths, StringComparer.Ordinal),
                SortColumn = _sortColumn,
                SortDescending = _sortDescending
            };
        }

        public bool IsColumnVisible(string columnId)
        {
            return _visibleColumns.Contains(columnId);
        }

        public double GetColumnWidth(string columnId)
        {
            if (_columnWidths.TryGetValue(columnId, out double width))
            {
                return width;
            }
            return _columnMap.TryGetValue(columnId, out PqTableColumnMeta? meta) ? meta.ClampWidth(meta.DefaultWidth) : 120;
        }

        public void SetColumnWidth(string columnId, double width, bool persist = true)
        {
            if (!_columnMap.TryGetValue(columnId, out PqTableColumnMeta? meta))
            {
                return;
            }
            double clamped = meta.ClampWidth(width);
            if (_columnWidths.TryGetValue(columnId, out double existing) && Math.Abs(existing - clamped) < 0.01)
            {
                return;
            }
            _columnWidths[columnId] = clamped;
            if (persist)
            {
                Save();
            }
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        public bool ReorderColumn(string columnId, int targetIndex, bool persist = true)
        {
            int currentIndex = _columnOrder.IndexOf(columnId);
            if (currentIndex < 0)
            {
                return false;
            }
            int clampedTarget = Math.Max(0, Math.Min(_columnOrder.Count - 1, targetIndex));
            if (clampedTarget == currentIndex)
            {
                return false;
            }

            _columnOrder.RemoveAt(currentIndex);
            _columnOrder.Insert(clampedTarget, columnId);
            if (persist)
            {
                Save();
            }
            StateChanged?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public bool SetColumnVisibility(string columnId, bool visible, bool persist = true)
        {
            if (!_columnMap.TryGetValue(columnId, out PqTableColumnMeta? meta))
            {
                return false;
            }
            if (!visible)
            {
                if (meta.Required)
                {
                    return false;
                }
                if (_visibleColumns.Contains(columnId) && _visibleColumns.Count <= 1)
                {
                    return false;
                }
                if (!_visibleColumns.Remove(columnId))
                {
                    return false;
                }
            }
            else
            {
                if (!_visibleColumns.Add(columnId))
                {
                    return false;
                }
            }

            if (persist)
            {
                Save();
            }
            StateChanged?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public bool ToggleColumnVisibility(string columnId, bool persist = true)
        {
            return SetColumnVisibility(columnId, !IsColumnVisible(columnId), persist);
        }

        public IReadOnlyList<PqTableColumnChooserItem> GetColumnChooserItems()
        {
            var items = new List<PqTableColumnChooserItem>(_columnOrder.Count);
            for (int i = 0; i < _columnOrder.Count; i++)
            {
                string id = _columnOrder[i];
                PqTableColumnMeta meta = _columnMap[id];
                items.Add(new PqTableColumnChooserItem
                {
                    ColumnId = id,
                    Header = meta.Header,
                    IsVisible = _visibleColumns.Contains(id),
                    IsRequired = meta.Required,
                    DisplayIndex = i,
                    Width = GetColumnWidth(id)
                });
            }
            return items;
        }

        public bool SetSort(string? columnId, bool descending, bool persist = true)
        {
            if (string.IsNullOrWhiteSpace(columnId))
            {
                if (_sortColumn == null && !_sortDescending)
                {
                    return false;
                }
                _sortColumn = null;
                _sortDescending = false;
            }
            else
            {
                if (!_columnMap.TryGetValue(columnId, out PqTableColumnMeta? meta) || !meta.Sortable)
                {
                    return false;
                }
                if (string.Equals(_sortColumn, columnId, StringComparison.Ordinal) && _sortDescending == descending)
                {
                    return false;
                }
                _sortColumn = columnId;
                _sortDescending = descending;
            }

            if (persist)
            {
                Save();
            }
            StateChanged?.Invoke(this, EventArgs.Empty);
            return true;
        }

        public bool ToggleSort(string columnId, bool persist = true)
        {
            if (!_columnMap.TryGetValue(columnId, out PqTableColumnMeta? meta) || !meta.Sortable)
            {
                return false;
            }
            bool nextDesc = string.Equals(_sortColumn, columnId, StringComparison.Ordinal) && !_sortDescending;
            return SetSort(columnId, nextDesc, persist);
        }

        public void ResetToDefaults(bool persist = true)
        {
            ApplyListStateRecord(null);
            if (persist)
            {
                Save();
            }
            StateChanged?.Invoke(this, EventArgs.Empty);
        }
    }
}
