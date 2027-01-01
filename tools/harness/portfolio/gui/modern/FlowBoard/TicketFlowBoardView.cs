#nullable enable
// CANONR-1149 (child 4/5 of CANONR-1140): composite large-canvas Ticket Flow Board view combining
// top summary & filter bar, non-blocking reorder notice banner, Flow Canvas (queue-ordered rows) vs
// Stage Columns (cross-project 6-column board), selected-ticket steering bar, calm empty state,
// and scroll/selection preservation across 4 s background refreshes.
// Dual-layer: pure-.NET view-models and controller outside #if !PQSHELL_FLOWBOARD_CORE_ONLY;
// WPF + Sza.UiKit 0.19.1 chrome inside. Zero raw hex colors, zero raw WPF control instantiations.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
#if !PQSHELL_FLOWBOARD_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.FlowBoard
{
    /// <summary>Display layout modes supported by the Ticket Flow Board canvas.</summary>
    public enum TicketFlowViewMode
    {
        FlowCanvas = 0,
        StageColumns = 1
    }

    /// <summary>Persistable user preferences for the Ticket Flow Board view.</summary>
    public sealed class TicketFlowBoardPreferences
    {
        public const string FlowCanvasToken = "flow-canvas";
        public const string StageColumnsToken = "stage-columns";

        public TicketFlowViewMode ViewMode { get; set; } = TicketFlowViewMode.FlowCanvas;
        public bool ShowReady24h { get; set; } = true;
        public bool RobotsOnly { get; set; }
        public string ProjectFilter { get; set; } = string.Empty;
        public TicketFlowStage? StageFilter { get; set; }
        public string SearchText { get; set; } = string.Empty;

        public static TicketFlowViewMode ParseViewMode(string? token)
        {
            string norm = (token ?? string.Empty).Trim().ToLowerInvariant();
            if (norm == StageColumnsToken || norm == "columns" || norm == "stagecolumns" || norm == "kanban")
            {
                return TicketFlowViewMode.StageColumns;
            }
            return TicketFlowViewMode.FlowCanvas;
        }

        public static string FormatViewMode(TicketFlowViewMode mode)
        {
            return mode == TicketFlowViewMode.StageColumns ? StageColumnsToken : FlowCanvasToken;
        }

        public TicketFlowBoardPreferences Clone()
        {
            return new TicketFlowBoardPreferences
            {
                ViewMode = ViewMode,
                ShowReady24h = ShowReady24h,
                RobotsOnly = RobotsOnly,
                ProjectFilter = ProjectFilter ?? string.Empty,
                StageFilter = StageFilter,
                SearchText = SearchText ?? string.Empty
            };
        }
    }

    /// <summary>Live top-bar summary counters and queue-order cue.</summary>
    public sealed class TicketFlowSummaryCounters
    {
        public int Queued { get; init; }
        public int ActiveRobots { get; init; }
        public int Ready24h { get; init; }
        public int BlockedOrHeld { get; init; }
        public int TotalVisible { get; init; }
        public int TotalUnfiltered { get; init; }
        public string QueueOrder { get; init; } = "rank";
        public string QueueOrderCueText => string.Equals(QueueOrder, "list", StringComparison.OrdinalIgnoreCase)
            ? "order=list"
            : "order=rank";
        public bool IsPaused { get; init; }
        public bool GlobalStopPresent { get; init; }
        public string GlobalStopLevel { get; init; } = string.Empty;
        public IReadOnlyDictionary<TicketFlowStage, int> StageCounts { get; init; } =
            new Dictionary<TicketFlowStage, int>();
    }

    /// <summary>One column in the cross-project Stage Columns view mode.</summary>
    public sealed class TicketFlowStageColumnModel
    {
        public TicketFlowStage Stage { get; init; }
        public string Title { get; init; } = string.Empty;
        public string Badge { get; init; } = string.Empty;
        public int Count { get; init; }
        public IReadOnlyList<TicketFlowCardViewModel> Cards { get; init; } = Array.Empty<TicketFlowCardViewModel>();
    }

    /// <summary>Calm empty-state descriptor shown when no tickets match filters or the queue is empty.</summary>
    public sealed class TicketFlowEmptyStateModel
    {
        public bool IsEmpty { get; init; }
        public string Headline { get; init; } = string.Empty;
        public string Detail { get; init; } = string.Empty;
        public bool HasActiveFilters { get; init; }
    }

    /// <summary>
    /// Pure-.NET controller for <see cref="TicketFlowBoardView"/> coordinating snapshot refreshes,
    /// filters, view mode switching, summary counters, calm empty state, scroll and selection
    /// preservation across 4 s background refreshes, and steering actions.
    /// </summary>
    public sealed class TicketFlowBoardViewController : IDisposable
    {
        private readonly TicketFlowActionController _actions;
        private readonly TicketFlowBoardService? _boardService;
        private readonly string _portfolioRoot;
        private TicketFlowBoardSnapshot _rawSnapshot = new TicketFlowBoardSnapshot();
        private TicketFlowBoardSnapshot _filteredSnapshot = new TicketFlowBoardSnapshot();
        private TicketFlowBoardPreferences _preferences = new TicketFlowBoardPreferences();
        private TicketFlowSummaryCounters _counters = new TicketFlowSummaryCounters();
        private IReadOnlyList<TicketFlowCardViewModel> _visibleCards = Array.Empty<TicketFlowCardViewModel>();
        private IReadOnlyList<TicketFlowStageColumnModel> _stageColumns = Array.Empty<TicketFlowStageColumnModel>();
        private TicketFlowEmptyStateModel _emptyState = new TicketFlowEmptyStateModel
        {
            IsEmpty = true,
            Headline = "No tickets on the flow board.",
            Detail = "Queued, held, active-robot, and recent 24h ready tickets will appear here."
        };
        private string _selectedTarget = string.Empty;
        private double _verticalScrollOffset;
        private double _horizontalScrollOffset;
        private string _lastActionFeedback = string.Empty;
        private bool _isRefreshing;
        private int _disposed;

        public TicketFlowBoardViewController(
            TicketFlowActionController actions,
            TicketFlowBoardService? boardService = null,
            string portfolioRoot = "",
            TicketFlowBoardPreferences? initialPreferences = null)
        {
            _actions = actions ?? throw new ArgumentNullException(nameof(actions));
            _boardService = boardService;
            _portfolioRoot = portfolioRoot ?? string.Empty;
            if (initialPreferences != null)
            {
                _preferences = initialPreferences.Clone();
            }
            _actions.StateChanged += OnActionsStateChanged;
            RebuildDerivedState(raiseSelection: false);
        }

        public event EventHandler? StateChanged;
        public event EventHandler<string>? SelectionChanged;
        public event EventHandler<TicketFlowBoardPreferences>? PreferencesChanged;
        public event EventHandler? RefreshRequested;

        public TicketFlowActionController Actions => _actions;
        public TicketFlowBoardSnapshot RawSnapshot => _rawSnapshot;
        public TicketFlowBoardSnapshot FilteredSnapshot => _filteredSnapshot;
        public TicketFlowSummaryCounters Counters => _counters;
        public IReadOnlyList<TicketFlowCardViewModel> VisibleCards => _visibleCards;
        public IReadOnlyList<TicketFlowStageColumnModel> StageColumns => _stageColumns;
        public IReadOnlyList<string> AvailableRepos => _rawSnapshot.AvailableRepos;
        public string ReorderNoticeText => _actions.LastReorderNotice;
        public string RunRefusalBannerText => _actions.LastRunRefusalBanner;
        public TicketFlowItem? RunRefusalItem => _actions.LastRunRefusalItem;
        public TicketFlowEmptyStateModel EmptyState => _emptyState;

        public TicketFlowViewMode ViewMode => _preferences.ViewMode;
        public string ProjectFilter => _preferences.ProjectFilter;
        public TicketFlowStage? StageFilter => _preferences.StageFilter;
        public bool RobotsOnly => _preferences.RobotsOnly;
        public bool ShowReady24h => _preferences.ShowReady24h;
        public string SearchText => _preferences.SearchText;
        public bool HasActiveFilters =>
            !string.IsNullOrWhiteSpace(_preferences.ProjectFilter)
            || _preferences.StageFilter.HasValue
            || _preferences.RobotsOnly
            || !_preferences.ShowReady24h
            || !string.IsNullOrWhiteSpace(_preferences.SearchText);

        public string SelectedTarget => _selectedTarget;
        public TicketFlowItem? SelectedItem => string.IsNullOrEmpty(_selectedTarget)
            ? null
            : _filteredSnapshot.Items.FirstOrDefault(i => string.Equals(i.Target, _selectedTarget, StringComparison.OrdinalIgnoreCase));

        public double VerticalScrollOffset => _verticalScrollOffset;
        public double HorizontalScrollOffset => _horizontalScrollOffset;
        public string LastActionFeedback => _lastActionFeedback;
        public bool IsRefreshing => _isRefreshing;

        /// <summary>
        /// Applies a new snapshot (for example from a 4 s background refresh) while preserving
        /// both the current scroll offsets and selected target whenever that target remains visible.
        /// </summary>
        public void ApplySnapshot(TicketFlowBoardSnapshot snapshot)
        {
            if (snapshot == null) throw new ArgumentNullException(nameof(snapshot));
            _rawSnapshot = snapshot;
            RebuildDerivedState(raiseSelection: true);
            RaiseStateChanged();
        }

        public void RefreshFromDisk()
        {
            if (_boardService == null || string.IsNullOrWhiteSpace(_portfolioRoot))
            {
                RefreshRequested?.Invoke(this, EventArgs.Empty);
                return;
            }
            _isRefreshing = true;
            RaiseStateChanged();
            try
            {
                TicketFlowBoardSnapshot snap = _boardService.LoadBoard(_portfolioRoot, BuildFilterOptions());
                _rawSnapshot = snap;
                RebuildDerivedState(raiseSelection: true);
            }
            finally
            {
                _isRefreshing = false;
                RaiseStateChanged();
            }
        }

        public async Task RefreshAsync(CancellationToken ct = default)
        {
            if (_boardService == null || string.IsNullOrWhiteSpace(_portfolioRoot))
            {
                RefreshRequested?.Invoke(this, EventArgs.Empty);
                return;
            }
            _isRefreshing = true;
            RaiseStateChanged();
            try
            {
                TicketFlowFilterOptions filter = BuildFilterOptions();
                TicketFlowBoardSnapshot snap = await Task.Run(() => _boardService.LoadBoard(_portfolioRoot, filter), ct).ConfigureAwait(false);
                _rawSnapshot = snap;
                RebuildDerivedState(raiseSelection: true);
            }
            finally
            {
                _isRefreshing = false;
                RaiseStateChanged();
            }
        }

        public void ApplyPreferences(TicketFlowBoardPreferences? prefs, bool raisePreferencesChanged = false)
        {
            _preferences = prefs != null ? prefs.Clone() : new TicketFlowBoardPreferences();
            RebuildDerivedState(raiseSelection: true);
            if (raisePreferencesChanged)
            {
                PreferencesChanged?.Invoke(this, ExportPreferences());
            }
            RaiseStateChanged();
        }

        public TicketFlowBoardPreferences ExportPreferences() => _preferences.Clone();

        public void SetViewMode(TicketFlowViewMode mode)
        {
            if (_preferences.ViewMode == mode) return;
            _preferences.ViewMode = mode;
            PreferencesChanged?.Invoke(this, ExportPreferences());
            RaiseStateChanged();
        }

        public void SetProjectFilter(string? repoKey)
        {
            string norm = (repoKey ?? string.Empty).Trim();
            if (string.Equals(_preferences.ProjectFilter, norm, StringComparison.Ordinal)) return;
            _preferences.ProjectFilter = norm;
            RebuildDerivedState(raiseSelection: true);
            PreferencesChanged?.Invoke(this, ExportPreferences());
            RaiseStateChanged();
        }

        public void SetStageFilter(TicketFlowStage? stage)
        {
            if (_preferences.StageFilter == stage) return;
            _preferences.StageFilter = stage;
            RebuildDerivedState(raiseSelection: true);
            PreferencesChanged?.Invoke(this, ExportPreferences());
            RaiseStateChanged();
        }

        public void ToggleStageFilter(TicketFlowStage stage)
        {
            SetStageFilter(_preferences.StageFilter == stage ? null : stage);
        }

        public void SetRobotsOnly(bool robotsOnly)
        {
            if (_preferences.RobotsOnly == robotsOnly) return;
            _preferences.RobotsOnly = robotsOnly;
            RebuildDerivedState(raiseSelection: true);
            PreferencesChanged?.Invoke(this, ExportPreferences());
            RaiseStateChanged();
        }

        public void SetShowReady24h(bool showReady24h)
        {
            if (_preferences.ShowReady24h == showReady24h) return;
            _preferences.ShowReady24h = showReady24h;
            RebuildDerivedState(raiseSelection: true);
            PreferencesChanged?.Invoke(this, ExportPreferences());
            RaiseStateChanged();
        }

        public void SetSearchText(string? searchText)
        {
            string norm = searchText ?? string.Empty;
            if (string.Equals(_preferences.SearchText, norm, StringComparison.Ordinal)) return;
            _preferences.SearchText = norm;
            RebuildDerivedState(raiseSelection: true);
            PreferencesChanged?.Invoke(this, ExportPreferences());
            RaiseStateChanged();
        }

        public void ClearFilters()
        {
            bool changed = HasActiveFilters;
            _preferences.ProjectFilter = string.Empty;
            _preferences.StageFilter = null;
            _preferences.RobotsOnly = false;
            _preferences.ShowReady24h = true;
            _preferences.SearchText = string.Empty;
            RebuildDerivedState(raiseSelection: true);
            if (changed)
            {
                PreferencesChanged?.Invoke(this, ExportPreferences());
            }
            RaiseStateChanged();
        }

        public void SelectTarget(string? target)
        {
            string norm = (target ?? string.Empty).Trim();
            if (string.Equals(_selectedTarget, norm, StringComparison.OrdinalIgnoreCase)) return;
            _selectedTarget = norm;
            RebuildCardSelectionFlags();
            SelectionChanged?.Invoke(this, _selectedTarget);
            RaiseStateChanged();
        }

        public void MoveSelection(int delta)
        {
            if (_visibleCards.Count == 0) return;
            int idx = -1;
            for (int i = 0; i < _visibleCards.Count; i++)
            {
                if (string.Equals(_visibleCards[i].Target, _selectedTarget, StringComparison.OrdinalIgnoreCase))
                {
                    idx = i;
                    break;
                }
            }
            int next = idx < 0
                ? (delta >= 0 ? 0 : _visibleCards.Count - 1)
                : Math.Clamp(idx + delta, 0, _visibleCards.Count - 1);
            SelectTarget(_visibleCards[next].Target);
        }

        public void SetScrollOffsets(double verticalOffset, double horizontalOffset)
        {
            _verticalScrollOffset = Math.Max(0.0, verticalOffset);
            _horizontalScrollOffset = Math.Max(0.0, horizontalOffset);
        }

        public void DismissReorderNotice()
        {
            _actions.DismissReorderNotice();
            RaiseStateChanged();
        }

        public void DismissRunRefusalBanner()
        {
            _actions.DismissRunRefusalBanner();
            RaiseStateChanged();
        }

        public TicketFlowCancelDialogController CreateCancelDialogController(TicketFlowItem item)
        {
            return new TicketFlowCancelDialogController(_actions, item);
        }

        public async Task<TicketFlowActionResult> MoveUpAsync(TicketFlowItem item, CancellationToken ct = default)
            => HandleActionResult(await _actions.MoveUpAsync(item, _rawSnapshot.QueueOrder, ct).ConfigureAwait(false));

        public async Task<TicketFlowActionResult> MoveDownAsync(TicketFlowItem item, CancellationToken ct = default)
            => HandleActionResult(await _actions.MoveDownAsync(item, _rawSnapshot.QueueOrder, ct).ConfigureAwait(false));

        public async Task<TicketFlowActionResult> MoveTopAsync(TicketFlowItem item, CancellationToken ct = default)
            => HandleActionResult(await _actions.MoveTopAsync(item, _rawSnapshot.QueueOrder, ct).ConfigureAwait(false));

        public async Task<TicketFlowActionResult> MoveBottomAsync(TicketFlowItem item, CancellationToken ct = default)
            => HandleActionResult(await _actions.MoveBottomAsync(item, _rawSnapshot.QueueOrder, ct).ConfigureAwait(false));

        public async Task<TicketFlowActionResult> MoveBeforeAsync(TicketFlowItem item, string anchorTarget, CancellationToken ct = default)
            => HandleActionResult(await _actions.MoveBeforeAsync(item, anchorTarget, _rawSnapshot.QueueOrder, ct).ConfigureAwait(false));

        public async Task<TicketFlowActionResult> MoveAfterAsync(TicketFlowItem item, string anchorTarget, CancellationToken ct = default)
            => HandleActionResult(await _actions.MoveAfterAsync(item, anchorTarget, _rawSnapshot.QueueOrder, ct).ConfigureAwait(false));

        /// <summary>Targets a Before/After move may anchor on: the other movable tickets the current filters show.</summary>
        public IReadOnlyList<string> GetMoveAnchorTargets(TicketFlowItem? item)
            => item == null
                ? Array.Empty<string>()
                : _filteredSnapshot.Items
                    .Where(i => !string.Equals(i.Target, item.Target, StringComparison.OrdinalIgnoreCase)
                        && _actions.GetItemActionState(i).CanMove)
                    .Select(i => i.Target)
                    .ToArray();

        public async Task<TicketFlowActionResult> PinOrUnpinAsync(TicketFlowItem item, CancellationToken ct = default)
        {
            TicketFlowActionResult res = item.IsPinned
                ? await _actions.UnpinAsync(item, ct).ConfigureAwait(false)
                : await _actions.PinAsync(item, _rawSnapshot.QueueOrder, ct).ConfigureAwait(false);
            return HandleActionResult(res);
        }

        public async Task<TicketFlowActionResult> RunNowAsync(TicketFlowItem item, CancellationToken ct = default)
            => HandleActionResult(await _actions.RunNowAsync(item, ct).ConfigureAwait(false));

        public async Task<TicketFlowActionResult> RunAnywayClearNotBeforeAsync(TicketFlowItem item, CancellationToken ct = default)
            => HandleActionResult(await _actions.RunAnywayClearNotBeforeAsync(item, ct).ConfigureAwait(false));

        public async Task<TicketFlowActionResult> ReleaseStaleLeaseAsync(TicketFlowItem item, CancellationToken ct = default)
            => HandleActionResult(await _actions.ReleaseStaleLeaseAsync(item, ct).ConfigureAwait(false));

        public bool OpenBlockers(TicketFlowItem? item) => _actions.OpenBlockers(item);

        public async Task<TicketFlowActionResult> LaunchSelectiveSessionAsync(TicketFlowItem item, CancellationToken ct = default)
            => HandleActionResult(await _actions.LaunchSelectiveSessionAsync(item, ct: ct).ConfigureAwait(false));

        public async Task<TicketFlowActionResult> StopTicketAsync(TicketFlowItem item, string level, bool confirmed, CancellationToken ct = default)
            => HandleActionResult(await _actions.StopTicketAsync(item, level, confirmed, ct).ConfigureAwait(false));

        public async Task<TicketFlowActionResult> ToggleHoldAsync(TicketFlowItem item, CancellationToken ct = default)
            => HandleActionResult(await _actions.ToggleHoldAsync(item, ct).ConfigureAwait(false));

        public async Task<TicketFlowActionResult> CancelTicketAsync(
            TicketFlowItem item,
            string reason,
            bool stopActiveRobotFirst = false,
            bool confirmWhileRobotActive = false,
            string stopLevel = "halt",
            CancellationToken ct = default)
            => HandleActionResult(await _actions.CancelTicketAsync(item, reason, stopActiveRobotFirst, confirmWhileRobotActive, stopLevel, ct).ConfigureAwait(false));

        public bool OpenInWorkbench(TicketFlowItem? item) => _actions.OpenInWorkbench(item);

        public bool OpenInObservatory(TicketFlowItem? item) => _actions.OpenInObservatory(item);

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
            _actions.StateChanged -= OnActionsStateChanged;
        }

        private TicketFlowActionResult HandleActionResult(TicketFlowActionResult result)
        {
            if (!string.IsNullOrWhiteSpace(result.Message))
            {
                _lastActionFeedback = result.Message;
            }
            if (result.RefreshRecommended)
            {
                RefreshRequested?.Invoke(this, EventArgs.Empty);
            }
            RaiseStateChanged();
            return result;
        }

        private TicketFlowFilterOptions BuildFilterOptions()
        {
            return new TicketFlowFilterOptions
            {
                RepoKey = string.IsNullOrWhiteSpace(_preferences.ProjectFilter) ? null : _preferences.ProjectFilter,
                Stage = _preferences.StageFilter,
                ActiveRobotsOnly = _preferences.RobotsOnly,
                IncludeRecentReady = _preferences.ShowReady24h,
                IncludeHeld = true,
                SearchText = string.IsNullOrWhiteSpace(_preferences.SearchText) ? null : _preferences.SearchText
            };
        }

        private void RebuildDerivedState(bool raiseSelection)
        {
            // Support snapshots whose callers populated Items directly without AllItems.
            TicketFlowBoardSnapshot filterSource = _rawSnapshot;
            if (filterSource.AllItems.Count == 0 && filterSource.Items.Count > 0)
            {
                filterSource = new TicketFlowBoardSnapshot
                {
                    PortfolioRoot = filterSource.PortfolioRoot,
                    CapturedAtUtc = filterSource.CapturedAtUtc,
                    QueueOrder = filterSource.QueueOrder,
                    IsPaused = filterSource.IsPaused,
                    GlobalStopPresent = filterSource.GlobalStopPresent,
                    GlobalStopLevel = filterSource.GlobalStopLevel,
                    StopState = filterSource.StopState,
                    AvailableRepos = filterSource.AvailableRepos,
                    SkippedRepos = filterSource.SkippedRepos,
                    AllItems = filterSource.Items,
                    Items = filterSource.Items
                };
            }

            _filteredSnapshot = TicketFlowBoardService.ApplyFilter(filterSource, BuildFilterOptions());

            // Live top-bar counters reflect the full unfiltered portfolio so toggling filters never hides real activity.
            IReadOnlyList<TicketFlowItem> universe = filterSource.AllItems;
            int queued = 0;
            int robots = 0;
            int ready = 0;
            int blockedOrHeld = 0;
            var stageCounts = new Dictionary<TicketFlowStage, int>(TicketFlowStageMapper.AllStages.Length);
            foreach (TicketFlowStage s in TicketFlowStageMapper.AllStages)
            {
                stageCounts[s] = 0;
            }
            for (int i = 0; i < universe.Count; i++)
            {
                TicketFlowItem it = universe[i];
                if (it.IsInActiveQueue) queued++;
                if (it.IsRobotActive) robots++;
                if (it.IsRecentReady) ready++;
                if (TicketFlowStageMapper.IsBlockedOrHeld(it.OverlayState, it.IsHeld)) blockedOrHeld++;
                stageCounts[it.PrimaryStage] = stageCounts[it.PrimaryStage] + 1;
            }

            _counters = new TicketFlowSummaryCounters
            {
                Queued = queued,
                ActiveRobots = robots,
                Ready24h = ready,
                BlockedOrHeld = blockedOrHeld,
                TotalVisible = _filteredSnapshot.Items.Count,
                TotalUnfiltered = universe.Count,
                QueueOrder = string.IsNullOrWhiteSpace(_rawSnapshot.QueueOrder) ? "rank" : _rawSnapshot.QueueOrder,
                IsPaused = _rawSnapshot.IsPaused,
                GlobalStopPresent = _rawSnapshot.GlobalStopPresent,
                GlobalStopLevel = _rawSnapshot.GlobalStopLevel,
                StageCounts = stageCounts
            };

            // Preserve selected target across 4 s refreshes when it remains visible; clear only if gone.
            string prevSelected = _selectedTarget;
            if (!string.IsNullOrEmpty(_selectedTarget))
            {
                bool stillVisible = _filteredSnapshot.Items.Any(i => string.Equals(i.Target, _selectedTarget, StringComparison.OrdinalIgnoreCase));
                if (!stillVisible)
                {
                    _selectedTarget = string.Empty;
                }
            }

            var cards = new List<TicketFlowCardViewModel>(_filteredSnapshot.Items.Count);
            for (int i = 0; i < _filteredSnapshot.Items.Count; i++)
            {
                TicketFlowItem item = _filteredSnapshot.Items[i];
                bool selected = !string.IsNullOrEmpty(_selectedTarget)
                    && string.Equals(item.Target, _selectedTarget, StringComparison.OrdinalIgnoreCase);
                TicketFlowItemActionState actState = _actions.GetItemActionState(item);
                cards.Add(TicketFlowCardViewModel.Build(item, actState, selected));
            }
            _visibleCards = cards;

            var cols = new List<TicketFlowStageColumnModel>(TicketFlowStageMapper.AllStages.Length);
            for (int s = 0; s < TicketFlowStageMapper.AllStages.Length; s++)
            {
                TicketFlowStage stage = TicketFlowStageMapper.AllStages[s];
                var colCards = cards.Where(c => c.Item.PrimaryStage == stage).ToArray();
                cols.Add(new TicketFlowStageColumnModel
                {
                    Stage = stage,
                    Title = TicketFlowStageMapper.GetStageLabel(stage),
                    Badge = TicketFlowThemeAdapter.GetStageBadge(stage),
                    Count = colCards.Length,
                    Cards = colCards
                });
            }
            _stageColumns = cols;

            if (cards.Count == 0)
            {
                bool filtered = HasActiveFilters && universe.Count > 0;
                _emptyState = new TicketFlowEmptyStateModel
                {
                    IsEmpty = true,
                    HasActiveFilters = filtered,
                    Headline = filtered
                        ? "No tickets match the current filters."
                        : "The flow board is clear.",
                    Detail = filtered
                        ? "Clear filters or enable 'Show Ready (24h)' to see more tickets."
                        : "No queued, held, active-robot, or recent 24h ready tickets were found across registered projects."
                };
            }
            else
            {
                _emptyState = new TicketFlowEmptyStateModel { IsEmpty = false, HasActiveFilters = HasActiveFilters };
            }

            if (raiseSelection && !string.Equals(prevSelected, _selectedTarget, StringComparison.OrdinalIgnoreCase))
            {
                SelectionChanged?.Invoke(this, _selectedTarget);
            }
        }

        private void RebuildCardSelectionFlags()
        {
            var nextCards = new List<TicketFlowCardViewModel>(_visibleCards.Count);
            for (int i = 0; i < _visibleCards.Count; i++)
            {
                TicketFlowItem item = _visibleCards[i].Item;
                bool selected = !string.IsNullOrEmpty(_selectedTarget)
                    && string.Equals(item.Target, _selectedTarget, StringComparison.OrdinalIgnoreCase);
                nextCards.Add(TicketFlowCardViewModel.Build(item, _visibleCards[i].ActionState, selected));
            }
            _visibleCards = nextCards;

            var cols = new List<TicketFlowStageColumnModel>(TicketFlowStageMapper.AllStages.Length);
            for (int s = 0; s < TicketFlowStageMapper.AllStages.Length; s++)
            {
                TicketFlowStage stage = TicketFlowStageMapper.AllStages[s];
                var colCards = nextCards.Where(c => c.Item.PrimaryStage == stage).ToArray();
                cols.Add(new TicketFlowStageColumnModel
                {
                    Stage = stage,
                    Title = TicketFlowStageMapper.GetStageLabel(stage),
                    Badge = TicketFlowThemeAdapter.GetStageBadge(stage),
                    Count = colCards.Length,
                    Cards = colCards
                });
            }
            _stageColumns = cols;
        }

        private void OnActionsStateChanged(object? sender, EventArgs e)
        {
            RaiseStateChanged();
        }

        private void RaiseStateChanged()
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }
    }

#if !PQSHELL_FLOWBOARD_CORE_ONLY
    internal sealed class FlowSummaryBarElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TicketFlowBoardViewController _controller;

        public FlowSummaryBarElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TicketFlowBoardViewController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Ticket flow summary counters");
            AutomationProperties.SetAutomationId(this, "pq.flow.summary");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double w = double.IsInfinity(availableSize.Width) ? 640.0 : availableSize.Width;
            double h = Math.Max(30.0, m.SmallTextSize + 16.0);
            return new Size(w, h);
        }

        protected override void OnRender(DrawingContext dc)
        {
            if (ActualWidth <= 20 || ActualHeight <= 10) return;
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            double gap = Math.Max(6.0, m.Gap);
            double pillH = Math.Max(20.0, m.SmallTextSize + 8.0);
            double y = (ActualHeight - pillH) * 0.5;
            double x = gap;

            TicketFlowSummaryCounters c = _controller.Counters;
            x = DrawCounterPill(dc, "Queued: " + c.Queued.ToString(CultureInfo.InvariantCulture), TicketFlowThemeAdapter.ForCounter("queued", c.Queued), x, y, pillH, m, bold, ppd) + gap;
            x = DrawCounterPill(dc, "Active robots: " + c.ActiveRobots.ToString(CultureInfo.InvariantCulture), TicketFlowThemeAdapter.ForCounter("robots", c.ActiveRobots), x, y, pillH, m, bold, ppd) + gap;
            x = DrawCounterPill(dc, "Ready (24h): " + c.Ready24h.ToString(CultureInfo.InvariantCulture), TicketFlowThemeAdapter.ForCounter("ready", c.Ready24h), x, y, pillH, m, bold, ppd) + gap;
            x = DrawCounterPill(dc, "Blocked/Held: " + c.BlockedOrHeld.ToString(CultureInfo.InvariantCulture), TicketFlowThemeAdapter.ForCounter("blocked", c.BlockedOrHeld), x, y, pillH, m, bold, ppd) + gap;

            TicketFlowTone orderTone = TicketFlowThemeAdapter.ForOrderCue(c.QueueOrder);
            x = DrawCounterPill(dc, orderTone.Compose(c.QueueOrderCueText), orderTone, x, y, pillH, m, bold, ppd) + gap;

            if (c.GlobalStopPresent || c.IsPaused)
            {
                TicketFlowTone psTone = TicketFlowThemeAdapter.ForPauseStopBanner(c.IsPaused, c.GlobalStopPresent);
                string psText = c.GlobalStopPresent
                    ? psTone.Compose("STOP=" + c.GlobalStopLevel)
                    : psTone.Compose("Paused");
                _ = DrawCounterPill(dc, psText, psTone, x, y, pillH, m, bold, ppd);
            }
        }

        private double DrawCounterPill(
            DrawingContext dc,
            string text,
            TicketFlowTone tone,
            double x,
            double y,
            double h,
            RichSurfaceMetricsSnapshot m,
            Typeface bold,
            double ppd)
        {
            if (x > ActualWidth - 40.0) return ActualWidth;
            Brush? fill = _resolver.ResolveBrush(this, tone.FillRole);
            Brush? ink = _resolver.ResolveBrush(this, tone.InkRole);
            Pen? border = _resolver.CreatePen(this, tone.BorderRole, Math.Max(0.75, m.BorderThickness));
            double pad = Math.Max(6.0, m.Gap);
            var ft = new FormattedText(text, _host.UiCulture, FlowDirection.LeftToRight, bold, Math.Max(9.5, m.SmallTextSize), ink, ppd);
            double w = Math.Min(Math.Max(32.0, ActualWidth - x - pad), ft.Width + pad * 2.0);
            dc.DrawRoundedRectangle(fill, border, new Rect(x, y, w, h), m.CornerRadius, m.CornerRadius);
            ft.MaxTextWidth = Math.Max(16.0, w - pad * 2.0);
            ft.MaxLineCount = 1;
            ft.Trimming = TextTrimming.CharacterEllipsis;
            dc.DrawText(ft, new Point(x + pad, y + (h - ft.Height) * 0.5));
            return x + w;
        }
    }

    internal sealed class FlowReorderNoticeElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TicketFlowBoardViewController _controller;

        public FlowReorderNoticeElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TicketFlowBoardViewController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Queue reorder notice");
            AutomationProperties.SetAutomationId(this, "pq.flow.reorder-notice");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            if (string.IsNullOrWhiteSpace(_controller.ReorderNoticeText)) return new Size(0, 0);
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double w = double.IsInfinity(availableSize.Width) ? 640.0 : availableSize.Width;
            return new Size(w, Math.Max(28.0, m.SmallTextSize + 14.0));
        }

        protected override void OnRender(DrawingContext dc)
        {
            string msg = _controller.ReorderNoticeText;
            if (string.IsNullOrWhiteSpace(msg) || ActualWidth <= 10 || ActualHeight <= 10) return;
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            TicketFlowTone tone = TicketFlowThemeAdapter.ForReorderNotice();
            Brush? fill = _resolver.ResolveBrush(this, tone.FillRole);
            Brush? ink = _resolver.ResolveBrush(this, tone.InkRole);
            Pen? border = _resolver.CreatePen(this, tone.BorderRole, Math.Max(1.0, m.BorderThickness));
            dc.DrawRoundedRectangle(fill, border, new Rect(4, 2, Math.Max(10, ActualWidth - 8), Math.Max(10, ActualHeight - 4)), m.CornerRadius, m.CornerRadius);

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var ft = new FormattedText(tone.Compose(msg), _host.UiCulture, FlowDirection.LeftToRight, bold, Math.Max(9.5, m.SmallTextSize), ink, ppd)
            {
                MaxTextWidth = Math.Max(40.0, ActualWidth - 24.0),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
            dc.DrawText(ft, new Point(12.0, (ActualHeight - ft.Height) * 0.5));
        }
    }

    internal sealed class FlowRunRefusalBannerElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TicketFlowBoardViewController _controller;

        public FlowRunRefusalBannerElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TicketFlowBoardViewController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Run refusal banner");
            AutomationProperties.SetAutomationId(this, "pq.flow.run-refusal-banner");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            if (string.IsNullOrWhiteSpace(_controller.RunRefusalBannerText)) return new Size(0, 0);
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double w = double.IsInfinity(availableSize.Width) ? 640.0 : availableSize.Width;
            return new Size(w, Math.Max(28.0, m.SmallTextSize + 14.0));
        }

        protected override void OnRender(DrawingContext dc)
        {
            string msg = _controller.RunRefusalBannerText;
            if (string.IsNullOrWhiteSpace(msg) || ActualWidth <= 10 || ActualHeight <= 10) return;
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            TicketFlowTone tone = TicketFlowThemeAdapter.ForReorderNotice();
            Brush? fill = _resolver.ResolveBrush(this, tone.FillRole);
            Brush? ink = _resolver.ResolveBrush(this, tone.InkRole);
            Pen? border = _resolver.CreatePen(this, tone.BorderRole, Math.Max(1.0, m.BorderThickness));
            dc.DrawRoundedRectangle(fill, border, new Rect(4, 2, Math.Max(10, ActualWidth - 8), Math.Max(10, ActualHeight - 4)), m.CornerRadius, m.CornerRadius);

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var ft = new FormattedText(tone.Compose(msg), _host.UiCulture, FlowDirection.LeftToRight, bold, Math.Max(9.5, m.SmallTextSize), ink, ppd)
            {
                MaxTextWidth = Math.Max(40.0, ActualWidth - 24.0),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
            dc.DrawText(ft, new Point(12.0, (ActualHeight - ft.Height) * 0.5));
        }
    }

    internal sealed class FlowBoardCanvasElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TicketFlowBoardViewController _controller;
        private readonly List<TicketFlowCardHitTarget> _hitTargets = new List<TicketFlowCardHitTarget>();
        private double _contentHeight;
        private double _contentWidth;

        public FlowBoardCanvasElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TicketFlowBoardViewController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Ticket flow board canvas");
            AutomationProperties.SetAutomationId(this, "pq.flow.canvas");

            MouseWheel += OnMouseWheel;
            MouseLeftButtonDown += OnMouseLeftButtonDown;
            MouseMove += OnMouseMove;
            KeyDown += OnKeyDown;
        }

        public event EventHandler<(TicketFlowItem Item, string ActionId)>? CardActionRequested;
        public event EventHandler<TicketFlowItem>? OpenWorkbenchRequested;
        public event EventHandler<TicketFlowItem>? OpenObservatoryRequested;

        private void OnMouseWheel(object sender, MouseWheelEventArgs e)
        {
            double step = e.Delta > 0 ? -64.0 : 64.0;
            bool horizontal = (Keyboard.Modifiers & ModifierKeys.Shift) == ModifierKeys.Shift
                && _controller.ViewMode == TicketFlowViewMode.StageColumns;
            double maxV = Math.Max(0.0, _contentHeight - ActualHeight);
            double maxH = Math.Max(0.0, _contentWidth - ActualWidth);
            if (horizontal)
            {
                _controller.SetScrollOffsets(
                    _controller.VerticalScrollOffset,
                    Math.Clamp(_controller.HorizontalScrollOffset + step, 0.0, maxH));
            }
            else
            {
                _controller.SetScrollOffsets(
                    Math.Clamp(_controller.VerticalScrollOffset + step, 0.0, maxV),
                    _controller.HorizontalScrollOffset);
            }
            InvalidateVisual();
            e.Handled = true;
        }

        private void OnMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            Point pt = e.GetPosition(this);
            for (int i = _hitTargets.Count - 1; i >= 0; i--)
            {
                TicketFlowCardHitTarget hit = _hitTargets[i];
                if (!hit.Bounds.Contains(pt)) continue;

                TicketFlowItem? item = _controller.VisibleCards
                    .FirstOrDefault(c => string.Equals(c.Target, hit.Target, StringComparison.OrdinalIgnoreCase))?.Item;
                if (item == null) continue;

                _controller.SelectTarget(item.Target);
                if (hit.ActionId == TicketFlowCardActionIds.OpenObservatory)
                {
                    OpenObservatoryRequested?.Invoke(this, item);
                    e.Handled = true;
                    return;
                }
                if (hit.ActionId != TicketFlowCardActionIds.Select
                    && hit.ActionId != TicketFlowCardActionIds.StepperTimestamp
                    && hit.ActionId.Length > 0)
                {
                    CardActionRequested?.Invoke(this, (item, hit.ActionId));
                    e.Handled = true;
                    return;
                }
                if (e.ClickCount == 2)
                {
                    OpenWorkbenchRequested?.Invoke(this, item);
                }
                e.Handled = true;
                return;
            }
        }

        private void OnMouseMove(object sender, MouseEventArgs e)
        {
            Point pt = e.GetPosition(this);
            for (int i = _hitTargets.Count - 1; i >= 0; i--)
            {
                TicketFlowCardHitTarget hit = _hitTargets[i];
                if (hit.Bounds.Contains(pt) && hit.ToolTip.Length > 0)
                {
                    ToolTip = hit.ToolTip;
                    return;
                }
            }
            ToolTip = null;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Down) { _controller.MoveSelection(1); e.Handled = true; }
            else if (e.Key == Key.Up) { _controller.MoveSelection(-1); e.Handled = true; }
            else if (e.Key == Key.Enter && _controller.SelectedItem != null)
            {
                OpenWorkbenchRequested?.Invoke(this, _controller.SelectedItem);
                e.Handled = true;
            }
        }

        protected override void OnRender(DrawingContext dc)
        {
            _hitTargets.Clear();
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 10 || height <= 10) return;

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            Brush? bg = _resolver.ResolveBrush(this, "SurfaceWindow");
            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            if (_controller.ViewMode == TicketFlowViewMode.StageColumns)
            {
                RenderStageColumns(dc, width, height, m, ppd);
            }
            else
            {
                RenderFlowCanvas(dc, width, height, m, ppd);
            }
        }

        private void RenderFlowCanvas(DrawingContext dc, double width, double height, RichSurfaceMetricsSnapshot m, double ppd)
        {
            double gap = Math.Max(6.0, m.Gap);
            double cardW = Math.Max(220.0, width - gap * 2.0);
            IReadOnlyList<TicketFlowCardViewModel> cards = _controller.VisibleCards;

            double totalH = gap;
            for (int i = 0; i < cards.Count; i++)
            {
                totalH += TicketFlowCardControl.EstimateCardHeight(cards[i], m, compactColumnMode: false) + gap;
            }
            _contentHeight = totalH;
            _contentWidth = width;

            double maxV = Math.Max(0.0, _contentHeight - height);
            double scrollY = Math.Clamp(_controller.VerticalScrollOffset, 0.0, maxV);
            _controller.SetScrollOffsets(scrollY, 0.0);

            double y = gap - scrollY;
            for (int i = 0; i < cards.Count; i++)
            {
                TicketFlowCardViewModel vm = cards[i];
                double ch = TicketFlowCardControl.EstimateCardHeight(vm, m, compactColumnMode: false);
                if (y + ch >= 0 && y <= height)
                {
                    TicketFlowCardControl.RenderCard(
                        dc,
                        this,
                        _host,
                        _resolver,
                        vm,
                        new Rect(gap, y, cardW, ch),
                        m,
                        ppd,
                        compactColumnMode: false,
                        _hitTargets);
                }
                y += ch + gap;
            }
        }

        private void RenderStageColumns(DrawingContext dc, double width, double height, RichSurfaceMetricsSnapshot m, double ppd)
        {
            IReadOnlyList<TicketFlowStageColumnModel> cols = _controller.StageColumns;
            double gap = Math.Max(6.0, m.Gap);
            double headerH = Math.Max(28.0, m.TextSize + 12.0);
            double colW = Math.Max(240.0, (width - gap * (cols.Count + 1)) / Math.Max(1, cols.Count));
            double totalW = gap + cols.Count * (colW + gap);

            double maxColH = headerH + gap;
            for (int c = 0; c < cols.Count; c++)
            {
                double h = headerH + gap;
                for (int i = 0; i < cols[c].Cards.Count; i++)
                {
                    h += TicketFlowCardControl.EstimateCardHeight(cols[c].Cards[i], m, compactColumnMode: true) + gap;
                }
                if (h > maxColH) maxColH = h;
            }
            _contentWidth = totalW;
            _contentHeight = maxColH;

            double scrollY = Math.Clamp(_controller.VerticalScrollOffset, 0.0, Math.Max(0.0, _contentHeight - height));
            double scrollX = Math.Clamp(_controller.HorizontalScrollOffset, 0.0, Math.Max(0.0, _contentWidth - width));
            _controller.SetScrollOffsets(scrollY, scrollX);

            var bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Brush? colFill = _resolver.ResolveBrush(this, "Band");
            Brush? colInk = _resolver.ResolveBrush(this, "TextPrimary");
            Pen? colBorder = _resolver.CreatePen(this, "Border", Math.Max(0.75, m.BorderThickness));

            double x = gap - scrollX;
            for (int c = 0; c < cols.Count; c++)
            {
                TicketFlowStageColumnModel col = cols[c];
                if (x + colW >= 0 && x <= width)
                {
                    var headRect = new Rect(x, gap, colW, headerH);
                    dc.DrawRoundedRectangle(colFill, colBorder, headRect, m.CornerRadius, m.CornerRadius);
                    string headText = string.Format(CultureInfo.InvariantCulture, "{0} {1} ({2})", col.Badge, col.Title, col.Count);
                    var headFt = new FormattedText(headText, _host.UiCulture, FlowDirection.LeftToRight, bold, Math.Max(10.0, m.SmallTextSize + 0.5), colInk, ppd)
                    {
                        MaxTextWidth = Math.Max(20.0, colW - gap * 2.0),
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis
                    };
                    dc.DrawText(headFt, new Point(headRect.X + gap, headRect.Y + (headerH - headFt.Height) * 0.5));

                    double y = gap + headerH + gap - scrollY;
                    for (int i = 0; i < col.Cards.Count; i++)
                    {
                        TicketFlowCardViewModel vm = col.Cards[i];
                        double ch = TicketFlowCardControl.EstimateCardHeight(vm, m, compactColumnMode: true);
                        if (y + ch >= headerH && y <= height)
                        {
                            TicketFlowCardControl.RenderCard(
                                dc,
                                this,
                                _host,
                                _resolver,
                                vm,
                                new Rect(x, y, colW, ch),
                                m,
                                ppd,
                                compactColumnMode: true,
                                _hitTargets);
                        }
                        y += ch + gap;
                    }
                }
                x += colW + gap;
            }
        }
    }

    /// <summary>
    /// Composite WPF + Sza.UiKit 0.19.1 large-canvas Ticket Flow Board view hosting live counters,
    /// order cue + dismissible reorder notice, filter bar, view mode switch, selected-ticket actions,
    /// scrolling canvas, and calm empty state.
    /// </summary>
    public sealed class TicketFlowBoardView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TicketFlowBoardViewController _controller;
        private readonly bool _ownsController;
        private readonly FlowSummaryBarElement _summaryBar;
        private readonly KitCommandBar _topModeBar;
        private readonly KitBarSurface _noticeSurface;
        private readonly FlowReorderNoticeElement _noticeElement;
        private readonly KitBarSurface _refusalSurface;
        private readonly FlowRunRefusalBannerElement _refusalElement;
        private readonly KitCommandBar _refusalCommandBar;
        private readonly KitCommandBar _filterCommands;
        private readonly KitChipStrip _stageChips;
        private readonly KitTextBox _searchBox;
        private readonly KitCommandBar _selectedActionBar;
        private readonly FlowBoardCanvasElement _canvas;
        private readonly KitEmptyState _emptyState;
        private bool _syncingSearch;
        private bool _disposed;

        public TicketFlowBoardView(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            TicketFlowBoardViewController controller,
            bool ownsController = false)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            _controller = controller ?? throw new ArgumentNullException(nameof(controller));
            _ownsController = ownsController;

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Portfolio Ticket Flow Board");
            AutomationProperties.SetAutomationId(this, "pq.flow.board");

            // 1. Top summary counters + View Mode switch + Refresh button.
            _summaryBar = new FlowSummaryBarElement(_host, _resolver, _controller);
            _topModeBar = new KitCommandBar(
                new[]
                {
                    new KitCommand("flow.view.canvas", "Flow Canvas", _ =>
                    {
                        _controller.SetViewMode(TicketFlowViewMode.FlowCanvas);
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = TicketFlowThemeAdapter.GlyphViewSplit,
                        Place = CommandPlace.Bar,
                        Checked = () => _controller.ViewMode == TicketFlowViewMode.FlowCanvas,
                        Description = "Queue-ordered rows with horizontal 6-stage steppers."
                    },
                    new KitCommand("flow.view.columns", "Stage Columns", _ =>
                    {
                        _controller.SetViewMode(TicketFlowViewMode.StageColumns);
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = TicketFlowThemeAdapter.GlyphColumns,
                        Place = CommandPlace.Bar,
                        Checked = () => _controller.ViewMode == TicketFlowViewMode.StageColumns,
                        Description = "Cross-project 6-column lifecycle board."
                    },
                    new KitCommand("flow.refresh", "Refresh", async _ =>
                    {
                        await _controller.RefreshAsync().ConfigureAwait(true);
                    })
                    {
                        Glyph = TicketFlowThemeAdapter.GlyphRefresh,
                        Place = CommandPlace.Bar,
                        Shortcut = "F5",
                        LiveCaption = () => _controller.IsRefreshing ? "Refreshing.." : "Refresh",
                        CanRun = _ => !_controller.IsRefreshing,
                        Description = "Reload portfolio queue, active robots, and stage timestamps (F5)."
                    }
                },
                () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = false
            };
            AutomationProperties.SetName(_topModeBar, "Flow board view mode and refresh");
            AutomationProperties.SetAutomationId(_topModeBar, "pq.flow.mode-bar");

            var topDock = new DockPanel { LastChildFill = true };
            SetDock(_topModeBar, Dock.Right);
            topDock.Children.Add(_topModeBar);
            topDock.Children.Add(_summaryBar);
            var topSurface = new KitBarSurface(hairlineAtTop: false) { Child = topDock };
            SetDock(topSurface, Dock.Top);
            Children.Add(topSurface);

            // 2. Non-blocking reorder notice banner (shown only when order=rank notice is active).
            _noticeElement = new FlowReorderNoticeElement(_host, _resolver, _controller);
            var dismissBar = new KitCommandBar(
                new[]
                {
                    new KitCommand("flow.notice.dismiss", "Dismiss", _ =>
                    {
                        _controller.DismissReorderNotice();
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = TicketFlowThemeAdapter.GlyphClear,
                        Place = CommandPlace.Bar,
                        Description = "Dismiss queue order notice."
                    }
                },
                () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            AutomationProperties.SetName(dismissBar, "Dismiss queue order notice");
            AutomationProperties.SetAutomationId(dismissBar, "pq.flow.reorder-notice.dismiss");

            var noticeDock = new DockPanel { LastChildFill = true };
            SetDock(dismissBar, Dock.Right);
            noticeDock.Children.Add(dismissBar);
            noticeDock.Children.Add(_noticeElement);
            _noticeSurface = new KitBarSurface(hairlineAtTop: false)
            {
                Child = noticeDock,
                Visibility = Visibility.Collapsed
            };
            SetDock(_noticeSurface, Dock.Top);
            Children.Add(_noticeSurface);

            // 2b. Non-blocking Run refusal banner (shown when Run pre-check or worker exit 3 refuses).
            _refusalElement = new FlowRunRefusalBannerElement(_host, _resolver, _controller);
            _refusalCommandBar = new KitCommandBar(
                new[]
                {
                    new KitCommand("flow.refusal.clear-not-before", "Run anyway (clear Not before)", async _ =>
                    {
                        TicketFlowItem? refused = _controller.RunRefusalItem;
                        if (refused != null) await _controller.RunAnywayClearNotBeforeAsync(refused).ConfigureAwait(true);
                    })
                    {
                        Glyph = TicketFlowThemeAdapter.GlyphPlay,
                        Place = CommandPlace.Bar,
                        Visible = () => _controller.RunRefusalItem != null && _controller.Actions.GetItemActionState(_controller.RunRefusalItem).CanRunAnywayClearNotBefore,
                        Description = "Remove the Not before line from this ticket spec and start it now."
                    },
                    new KitCommand("flow.refusal.release-stale-lease", "Release stale lease", async _ =>
                    {
                        TicketFlowItem? refused = _controller.RunRefusalItem;
                        if (refused != null) await _controller.ReleaseStaleLeaseAsync(refused).ConfigureAwait(true);
                    })
                    {
                        Glyph = TicketFlowThemeAdapter.GlyphRelease,
                        Place = CommandPlace.Bar,
                        Visible = () => _controller.RunRefusalItem != null && _controller.Actions.GetItemActionState(_controller.RunRefusalItem).CanReleaseStaleLease,
                        Description = "Release the stale lease held by a silent session."
                    },
                    new KitCommand("flow.refusal.open-blockers", "Open blockers", _ =>
                    {
                        _controller.OpenBlockers(_controller.RunRefusalItem);
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = TicketFlowThemeAdapter.GlyphOpen,
                        Place = CommandPlace.Bar,
                        Visible = () => _controller.RunRefusalItem != null && _controller.Actions.GetItemActionState(_controller.RunRefusalItem).CanOpenBlockers,
                        Description = "Open the blockers and dependency view for this ticket."
                    },
                    new KitCommand("flow.refusal.dismiss", "Dismiss", _ =>
                    {
                        _controller.DismissRunRefusalBanner();
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = TicketFlowThemeAdapter.GlyphClear,
                        Place = CommandPlace.Bar,
                        Description = "Dismiss run refusal banner."
                    }
                },
                () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            AutomationProperties.SetName(_refusalCommandBar, "Dismiss run refusal banner");
            AutomationProperties.SetAutomationId(_refusalCommandBar, "pq.flow.run-refusal-banner.dismiss");

            var refusalDock = new DockPanel { LastChildFill = true };
            SetDock(_refusalCommandBar, Dock.Right);
            refusalDock.Children.Add(_refusalCommandBar);
            refusalDock.Children.Add(_refusalElement);
            _refusalSurface = new KitBarSurface(hairlineAtTop: false)
            {
                Child = refusalDock,
                Visibility = Visibility.Collapsed
            };
            SetDock(_refusalSurface, Dock.Top);
            Children.Add(_refusalSurface);

            // 3. Filter bar: Project selector, Robots active only, Show Ready (24h), Clear, Stage chips, Search box.
            _filterCommands = new KitCommandBar(BuildFilterCommands(), () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_filterCommands, "Ticket flow filters");
            AutomationProperties.SetAutomationId(_filterCommands, "pq.flow.filters");

            _stageChips = new KitChipStrip(BuildStageChips);
            AutomationProperties.SetName(_stageChips, "Stage filter chips");
            AutomationProperties.SetAutomationId(_stageChips, "pq.flow.stage-chips");

            _searchBox = new KitTextBox { Placeholder = "Search tickets, projects, models (Ctrl+F).." };
            AutomationProperties.SetName(_searchBox, "Search tickets on the flow board");
            AutomationProperties.SetAutomationId(_searchBox, "pq.flow.search");

            var filterGrid = new Grid();
            filterGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            filterGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            filterGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(240, GridUnitType.Pixel) });
            Grid.SetColumn(_filterCommands, 0);
            Grid.SetColumn(_stageChips, 1);
            Grid.SetColumn(_searchBox, 2);
            filterGrid.Children.Add(_filterCommands);
            filterGrid.Children.Add(_stageChips);
            filterGrid.Children.Add(_searchBox);
            var filterSurface = new KitBarSurface(hairlineAtTop: false) { Child = filterGrid };
            SetDock(filterSurface, Dock.Top);
            Children.Add(filterSurface);

            // 4. Selected-ticket steering command bar (full Stop submenu, Workbench, Observatory, Cancel..).
            _selectedActionBar = new KitCommandBar(BuildSelectedItemCommands(), () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_selectedActionBar, "Selected ticket actions");
            AutomationProperties.SetAutomationId(_selectedActionBar, "pq.flow.selected-actions");
            var actionSurface = new KitBarSurface(hairlineAtTop: false) { Child = _selectedActionBar };
            SetDock(actionSurface, Dock.Top);
            Children.Add(actionSurface);

            // 5. Large scrollable canvas + calm empty state.
            _canvas = new FlowBoardCanvasElement(_host, _resolver, _controller);
            _emptyState = new KitEmptyState
            {
                State = new EmptyState(_controller.EmptyState.Headline),
                Visibility = Visibility.Collapsed
            };
            AutomationProperties.SetName(_emptyState, "Empty flow board state");
            AutomationProperties.SetAutomationId(_emptyState, "pq.flow.empty");

            var body = new Grid();
            body.Children.Add(_canvas);
            body.Children.Add(_emptyState);
            Children.Add(body);

            _searchBox.TextChanged += OnSearchTextChanged;
            PreviewKeyDown += OnPreviewKeyDown;
            _canvas.CardActionRequested += OnCardActionRequested;
            _canvas.OpenWorkbenchRequested += (_, item) => _controller.OpenInWorkbench(item);
            _canvas.OpenObservatoryRequested += (_, item) => _controller.OpenInObservatory(item);
            _controller.StateChanged += OnControllerStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;

            SyncView();
        }

        public TicketFlowBoardViewController Controller => _controller;

        private KitCommand[] BuildFilterCommands() => new[]
        {
            new KitCommand("flow.filter.project", "Project", _ => Task.CompletedTask)
            {
                Glyph = TicketFlowThemeAdapter.GlyphWorkspace,
                Place = CommandPlace.Bar,
                LiveCaption = () => string.IsNullOrWhiteSpace(_controller.ProjectFilter) ? "Project: All" : "Project: " + _controller.ProjectFilter,
                Submenu = BuildProjectSubmenu,
                Description = "Filter the flow board to a single registered project."
            },
            new KitCommand("flow.filter.robots-only", "Robots active only", _ =>
            {
                _controller.SetRobotsOnly(!_controller.RobotsOnly);
                return Task.CompletedTask;
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphRobot,
                Place = CommandPlace.Bar,
                Checked = () => _controller.RobotsOnly,
                Description = "Show only tickets currently worked by a live robot."
            },
            new KitCommand("flow.filter.ready-24h", "Show Ready (24h)", _ =>
            {
                _controller.SetShowReady24h(!_controller.ShowReady24h);
                return Task.CompletedTask;
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphOk,
                Place = CommandPlace.Bar,
                Checked = () => _controller.ShowReady24h,
                Description = "Include Implemented, Verified, and BlockNeedUserTest tickets from the last 24 hours."
            },
            new KitCommand("flow.filter.clear", "Clear filters", _ =>
            {
                _controller.ClearFilters();
                return Task.CompletedTask;
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphClear,
                Place = CommandPlace.Bar,
                Visible = () => _controller.HasActiveFilters,
                Description = "Reset project, stage, robot, ready-24h, and search filters (Esc)."
            }
        };

        private KitCommand[] BuildProjectSubmenu()
        {
            var items = new List<KitCommand>
            {
                new KitCommand("flow.filter.project.all", "All projects", _ =>
                {
                    _controller.SetProjectFilter(string.Empty);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => string.IsNullOrWhiteSpace(_controller.ProjectFilter)
                }
            };
            IReadOnlyList<string> repos = _controller.AvailableRepos;
            for (int i = 0; i < repos.Count; i++)
            {
                string key = repos[i];
                items.Add(new KitCommand("flow.filter.project." + key, key, _ =>
                {
                    _controller.SetProjectFilter(key);
                    return Task.CompletedTask;
                })
                {
                    Checked = () => string.Equals(_controller.ProjectFilter, key, StringComparison.OrdinalIgnoreCase)
                });
            }
            return items.ToArray();
        }

        private KitChip[] BuildStageChips()
        {
            var chips = new List<KitChip>(TicketFlowStageMapper.AllStages.Length + 1);
            bool allActive = !_controller.StageFilter.HasValue;
            int allCount = _controller.Counters.TotalUnfiltered;
            chips.Add(new KitChip("flow.stage.all", string.Empty, allActive ? "[x] All (" + allCount + ")" : "All (" + allCount + ")")
            {
                Tone = allActive ? Tone.Info : Tone.Neutral,
                ToolTip = "Show tickets from all 6 stages.",
                Command = new KitCommand("flow.stage.select.all", "All stages", _ =>
                {
                    _controller.SetStageFilter(null);
                    return Task.CompletedTask;
                })
            });

            for (int i = 0; i < TicketFlowStageMapper.AllStages.Length; i++)
            {
                TicketFlowStage st = TicketFlowStageMapper.AllStages[i];
                string label = TicketFlowStageMapper.GetStageLabel(st);
                int count = _controller.Counters.StageCounts.TryGetValue(st, out int n) ? n : 0;
                bool active = _controller.StageFilter == st;
                string text = string.Format(CultureInfo.InvariantCulture, "{0}{1} ({2})", active ? "[x] " : string.Empty, label, count);
                chips.Add(new KitChip("flow.stage." + st, string.Empty, text)
                {
                    Tone = active ? Tone.Info : Tone.Neutral,
                    ToolTip = "Filter to stage: " + label,
                    Command = new KitCommand("flow.stage.select." + st, label, _ =>
                    {
                        _controller.ToggleStageFilter(st);
                        return Task.CompletedTask;
                    })
                });
            }
            return chips.ToArray();
        }

        private KitCommand[] BuildSelectedItemCommands() => new[]
        {
            new KitCommand("flow.item.up", "Move Up", async _ =>
            {
                if (_controller.SelectedItem != null) await _controller.MoveUpAsync(_controller.SelectedItem).ConfigureAwait(true);
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphUp,
                Place = CommandPlace.Bar,
                CanRun = _ => _controller.SelectedItem != null && _controller.Actions.GetItemActionState(_controller.SelectedItem).CanMove,
                Description = "Move selected ticket up in the queue."
            },
            new KitCommand("flow.item.down", "Move Down", async _ =>
            {
                if (_controller.SelectedItem != null) await _controller.MoveDownAsync(_controller.SelectedItem).ConfigureAwait(true);
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphDown,
                Place = CommandPlace.Bar,
                CanRun = _ => _controller.SelectedItem != null && _controller.Actions.GetItemActionState(_controller.SelectedItem).CanMove,
                Description = "Move selected ticket down in the queue."
            },
            new KitCommand("flow.item.pin", "Pin", async _ =>
            {
                if (_controller.SelectedItem != null) await _controller.PinOrUnpinAsync(_controller.SelectedItem).ConfigureAwait(true);
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphPin,
                Place = CommandPlace.Bar,
                LiveCaption = () => _controller.SelectedItem?.IsPinned == true ? "Unpin" : "Pin",
                CanRun = _ =>
                {
                    TicketFlowItem? sel = _controller.SelectedItem;
                    if (sel == null) return false;
                    TicketFlowItemActionState st = _controller.Actions.GetItemActionState(sel);
                    return sel.IsPinned ? st.CanUnpin : st.CanPin;
                },
                Description = "Pin or unpin the selected ticket."
            },
            new KitCommand("flow.item.run", "Run", async _ =>
            {
                if (_controller.SelectedItem != null) await _controller.RunNowAsync(_controller.SelectedItem).ConfigureAwait(true);
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphPlay,
                Place = CommandPlace.Bar,
                Rank = CommandRank.Primary,
                Visible = () => _controller.SelectedItem?.IsRobotActive != true,
                CanRun = _ => _controller.SelectedItem != null && _controller.Actions.GetItemActionState(_controller.SelectedItem).CanRunNow,
                Description = "Start a robot pass on the selected ticket."
            },
            new KitCommand("flow.item.stop", "Stop..", _ => Task.CompletedTask)
            {
                Glyph = TicketFlowThemeAdapter.GlyphStop,
                Place = CommandPlace.Bar,
                Visible = () => _controller.SelectedItem?.IsRobotActive == true,
                CanRun = _ => _controller.SelectedItem?.IsRobotActive == true,
                Submenu = BuildStopSubmenu,
                Description = "Stop the active robot (pass, drain, halt, or kill)."
            },
            new KitCommand("flow.item.hold", "Hold", async _ =>
            {
                if (_controller.SelectedItem != null) await _controller.ToggleHoldAsync(_controller.SelectedItem).ConfigureAwait(true);
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphHold,
                Place = CommandPlace.Bar,
                LiveCaption = () => _controller.SelectedItem?.IsHeld == true ? "Release" : "Hold",
                CanRun = _ =>
                {
                    TicketFlowItem? sel = _controller.SelectedItem;
                    if (sel == null) return false;
                    TicketFlowItemActionState st = _controller.Actions.GetItemActionState(sel);
                    return sel.IsHeld ? st.CanRelease : st.CanHold;
                },
                Description = "Hold or release the selected ticket."
            },
            new KitCommand("flow.item.cancel", "Cancel..", async _ =>
            {
                if (_controller.SelectedItem != null) await OpenCancelDialogAsync(_controller.SelectedItem).ConfigureAwait(true);
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphDelete,
                Place = CommandPlace.Bar,
                CanRun = _ => _controller.SelectedItem != null && _controller.Actions.GetItemActionState(_controller.SelectedItem).CanCancel,
                Description = "Cancel and archive the selected ticket with a required reason."
            },
            new KitCommand("flow.item.workbench", "Open Workbench", _ =>
            {
                _controller.OpenInWorkbench(_controller.SelectedItem);
                return Task.CompletedTask;
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphOpen,
                Place = CommandPlace.Bar,
                CanRun = _ => _controller.SelectedItem != null && _controller.Actions.GetItemActionState(_controller.SelectedItem).CanOpenWorkbench,
                Description = "Open the selected ticket in Ticket Workbench (double-click card)."
            },
            new KitCommand("flow.item.observatory", "Open Observatory", _ =>
            {
                _controller.OpenInObservatory(_controller.SelectedItem);
                return Task.CompletedTask;
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphRobot,
                Place = CommandPlace.Bar,
                Visible = () => _controller.SelectedItem?.IsRobotActive == true,
                CanRun = _ => _controller.SelectedItem != null && _controller.Actions.GetItemActionState(_controller.SelectedItem).CanOpenObservatory,
                Description = "Jump to this live worker inside Worker Observatory."
            },
            new KitCommand("flow.item.top", "Move to Top", async _ =>
            {
                if (_controller.SelectedItem != null) await _controller.MoveTopAsync(_controller.SelectedItem).ConfigureAwait(true);
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphUp,
                Place = CommandPlace.More,
                CanRun = _ => _controller.SelectedItem != null && _controller.Actions.GetItemActionState(_controller.SelectedItem).CanMove,
                Description = "Move selected ticket to the top of the queue."
            },
            new KitCommand("flow.item.bottom", "Move to Bottom", async _ =>
            {
                if (_controller.SelectedItem != null) await _controller.MoveBottomAsync(_controller.SelectedItem).ConfigureAwait(true);
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphDown,
                Place = CommandPlace.More,
                CanRun = _ => _controller.SelectedItem != null && _controller.Actions.GetItemActionState(_controller.SelectedItem).CanMove,
                Description = "Move selected ticket to the bottom of the queue."
            },
            new KitCommand("flow.item.before", "Move Before..", _ => Task.CompletedTask)
            {
                Glyph = TicketFlowThemeAdapter.GlyphUp,
                Place = CommandPlace.More,
                CanRun = _ => CanMoveToAnchor(),
                Submenu = () => BuildAnchorSubmenu(before: true),
                Description = "Move selected ticket right before another ticket. Project filter and search shorten the list."
            },
            new KitCommand("flow.item.after", "Move After..", _ => Task.CompletedTask)
            {
                Glyph = TicketFlowThemeAdapter.GlyphDown,
                Place = CommandPlace.More,
                CanRun = _ => CanMoveToAnchor(),
                Submenu = () => BuildAnchorSubmenu(before: false),
                Description = "Move selected ticket right after another ticket. Project filter and search shorten the list."
            },
            new KitCommand("flow.item.session", "Open Session", async _ =>
            {
                if (_controller.SelectedItem != null) await _controller.LaunchSelectiveSessionAsync(_controller.SelectedItem).ConfigureAwait(true);
            })
            {
                Glyph = TicketFlowThemeAdapter.GlyphPlay,
                Place = CommandPlace.More,
                CanRun = _ => _controller.SelectedItem != null && _controller.Actions.GetItemActionState(_controller.SelectedItem).CanLaunchSelectiveSession,
                Description = "Start your own agent session on the selected ticket."
            }
        };

        private bool CanMoveToAnchor()
        {
            TicketFlowItem? sel = _controller.SelectedItem;
            return sel != null
                && _controller.Actions.GetItemActionState(sel).CanMove
                && _controller.GetMoveAnchorTargets(sel).Count > 0;
        }

        private KitCommand[] BuildAnchorSubmenu(bool before)
        {
            IReadOnlyList<string> anchors = _controller.GetMoveAnchorTargets(_controller.SelectedItem);
            var items = new KitCommand[anchors.Count];
            for (int i = 0; i < anchors.Count; i++)
            {
                string anchor = anchors[i];
                string id = (before ? "flow.item.before." : "flow.item.after.") + anchor;
                items[i] = new KitCommand(id, anchor, async _ =>
                {
                    TicketFlowItem? sel = _controller.SelectedItem;
                    if (sel == null) return;
                    if (before) await _controller.MoveBeforeAsync(sel, anchor).ConfigureAwait(true);
                    else await _controller.MoveAfterAsync(sel, anchor).ConfigureAwait(true);
                });
            }
            return items;
        }

        private KitCommand[] BuildStopSubmenu()
        {
            IReadOnlyList<TicketFlowStopOption> opts = TicketFlowActionController.GetStopOptions();
            var items = new KitCommand[opts.Count];
            for (int i = 0; i < opts.Count; i++)
            {
                TicketFlowStopOption opt = opts[i];
                string level = opt.Level;
                string caption = opt.RequiresConfirmation ? opt.Label + ".." : opt.Label;
                items[i] = new KitCommand("flow.item.stop." + level, caption, async _ =>
                {
                    TicketFlowItem? sel = _controller.SelectedItem;
                    if (sel == null) return;
                    bool confirmed = true;
                    if (TicketFlowActionController.RequiresStopConfirmation(level))
                    {
                        confirmed = TicketFlowDialogs.ConfirmStop(Window.GetWindow(this), sel, level);
                    }
                    if (confirmed)
                    {
                        await _controller.StopTicketAsync(sel, level, confirmed: true).ConfigureAwait(true);
                    }
                })
                {
                    Description = opt.Description
                };
            }
            return items;
        }

        private async void OnCardActionRequested(object? sender, (TicketFlowItem Item, string ActionId) args)
        {
            TicketFlowItem item = args.Item;
            switch (args.ActionId)
            {
                case TicketFlowCardActionIds.MoveUp:
                    _ = await _controller.MoveUpAsync(item).ConfigureAwait(true);
                    break;
                case TicketFlowCardActionIds.MoveDown:
                    _ = await _controller.MoveDownAsync(item).ConfigureAwait(true);
                    break;
                case TicketFlowCardActionIds.Pin:
                case TicketFlowCardActionIds.Unpin:
                    _ = await _controller.PinOrUnpinAsync(item).ConfigureAwait(true);
                    break;
                case TicketFlowCardActionIds.Run:
                    _ = await _controller.RunNowAsync(item).ConfigureAwait(true);
                    break;
                case TicketFlowCardActionIds.Stop:
                    string? chosen = TicketFlowDialogs.ChooseStopLevel(Window.GetWindow(this), item);
                    if (!string.IsNullOrEmpty(chosen))
                    {
                        _ = await _controller.StopTicketAsync(item, chosen, confirmed: true).ConfigureAwait(true);
                    }
                    break;
                case TicketFlowCardActionIds.Hold:
                case TicketFlowCardActionIds.Release:
                    _ = await _controller.ToggleHoldAsync(item).ConfigureAwait(true);
                    break;
                case TicketFlowCardActionIds.Cancel:
                    await OpenCancelDialogAsync(item).ConfigureAwait(true);
                    break;
                case TicketFlowCardActionIds.RunAnywayClearNotBefore:
                    _ = await _controller.RunAnywayClearNotBeforeAsync(item).ConfigureAwait(true);
                    break;
                case TicketFlowCardActionIds.ReleaseStaleLease:
                    _ = await _controller.ReleaseStaleLeaseAsync(item).ConfigureAwait(true);
                    break;
                case TicketFlowCardActionIds.OpenBlockers:
                    _ = _controller.OpenBlockers(item);
                    break;
            }
        }

        private async Task OpenCancelDialogAsync(TicketFlowItem item)
        {
            TicketFlowCancelDialogController dlgCtrl = _controller.CreateCancelDialogController(item);
            _ = await TicketFlowDialogs.ShowCancelDialogAsync(Window.GetWindow(this), dlgCtrl).ConfigureAwait(true);
        }

        private void OnSearchTextChanged(object sender, TextChangedEventArgs e)
        {
            if (!_syncingSearch)
            {
                _controller.SetSearchText(_searchBox.Text ?? string.Empty);
            }
        }

        private void OnPreviewKeyDown(object sender, KeyEventArgs e)
        {
            ModifierKeys mods = Keyboard.Modifiers;
            if (e.Key == Key.F && (mods & ModifierKeys.Control) == ModifierKeys.Control)
            {
                _searchBox.Focus();
                e.Handled = true;
            }
            else if (e.Key == Key.F5)
            {
                _ = _controller.RefreshAsync();
                e.Handled = true;
            }
            else if (e.Key == Key.Escape)
            {
                if (!string.IsNullOrWhiteSpace(_controller.RunRefusalBannerText))
                {
                    _controller.DismissRunRefusalBanner();
                    e.Handled = true;
                }
                else if (!string.IsNullOrWhiteSpace(_controller.ReorderNoticeText))
                {
                    _controller.DismissReorderNotice();
                    e.Handled = true;
                }
                else if (_controller.HasActiveFilters)
                {
                    _controller.ClearFilters();
                    e.Handled = true;
                }
            }
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncView);
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncView);
        }

        private void SyncView()
        {
            _syncingSearch = true;
            try
            {
                string desired = _controller.SearchText ?? string.Empty;
                if (!string.Equals(_searchBox.Text, desired, StringComparison.Ordinal))
                {
                    _searchBox.Text = desired;
                    _searchBox.CaretIndex = desired.Length;
                }
            }
            finally
            {
                _syncingSearch = false;
            }

            _noticeSurface.Visibility = string.IsNullOrWhiteSpace(_controller.ReorderNoticeText)
                ? Visibility.Collapsed
                : Visibility.Visible;
            _refusalSurface.Visibility = string.IsNullOrWhiteSpace(_controller.RunRefusalBannerText)
                ? Visibility.Collapsed
                : Visibility.Visible;

            bool isEmpty = _controller.EmptyState.IsEmpty;
            _canvas.Visibility = isEmpty ? Visibility.Collapsed : Visibility.Visible;
            _emptyState.Visibility = isEmpty ? Visibility.Visible : Visibility.Collapsed;
            if (isEmpty)
            {
                _emptyState.State = new EmptyState(_controller.EmptyState.Headline + " " + _controller.EmptyState.Detail);
            }

            _summaryBar.InvalidateMeasure();
            _summaryBar.InvalidateVisual();
            _noticeElement.InvalidateMeasure();
            _noticeElement.InvalidateVisual();
            _refusalElement.InvalidateMeasure();
            _refusalElement.InvalidateVisual();
            _refusalCommandBar.Refresh();
            _topModeBar.Refresh();
            _filterCommands.Refresh();
            _stageChips.Refresh();
            _selectedActionBar.Refresh();
            _canvas.InvalidateVisual();
        }

        private void RunOnUi(Action action)
        {
            if (_disposed) return;
            if (Dispatcher.CheckAccess()) action();
            else _ = Dispatcher.BeginInvoke(action);
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _searchBox.TextChanged -= OnSearchTextChanged;
            PreviewKeyDown -= OnPreviewKeyDown;
            _canvas.CardActionRequested -= OnCardActionRequested;
            _controller.StateChanged -= OnControllerStateChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _resolver.Dispose();
            if (_ownsController)
            {
                _controller.Dispose();
            }
        }
    }
#endif
}
