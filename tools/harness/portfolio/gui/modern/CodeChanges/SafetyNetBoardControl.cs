#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
#if !PQSHELL_CODECHANGES_CORE_ONLY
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

namespace PQShell.Modern.CodeChanges
{
    public sealed class SafetyNetSummaryCounts
    {
        public static readonly SafetyNetSummaryCounts Empty = new SafetyNetSummaryCounts(
            totalCount: 0,
            freshCount: 0,
            amberCount: 0,
            redCount: 0,
            unreadableCount: 0,
            notConfiguredCount: 0,
            extraRepoCount: 0,
            globalWarning: string.Empty);

        public SafetyNetSummaryCounts(
            int totalCount,
            int freshCount,
            int amberCount,
            int redCount,
            int unreadableCount,
            int notConfiguredCount,
            int extraRepoCount,
            string? globalWarning)
        {
            TotalCount = Math.Max(0, totalCount);
            FreshCount = Math.Max(0, freshCount);
            AmberCount = Math.Max(0, amberCount);
            RedCount = Math.Max(0, redCount);
            UnreadableCount = Math.Max(0, unreadableCount);
            NotConfiguredCount = Math.Max(0, notConfiguredCount);
            ExtraRepoCount = Math.Max(0, extraRepoCount);
            GlobalWarning = globalWarning ?? string.Empty;
            SummaryText = string.Format(
                CultureInfo.InvariantCulture,
                "Fresh: {0} | Due soon: {1} | Overdue: {2} | Unreadable: {3} | Not configured: {4}",
                FreshCount,
                AmberCount,
                RedCount,
                UnreadableCount,
                NotConfiguredCount);
        }

        public int TotalCount { get; }
        public int FreshCount { get; }
        public int AmberCount { get; }
        public int RedCount { get; }
        public int UnreadableCount { get; }
        public int NotConfiguredCount { get; }
        public int ExtraRepoCount { get; }
        public string GlobalWarning { get; }
        public string SummaryText { get; }
    }

    public sealed class SafetyNetBoardRow
    {
        public SafetyNetBoardRow(
            SafetyNetRepoHealth health,
            CodeChangesTone overallTone,
            CodeChangesTone snapshotTone,
            CodeChangesTone backupTone,
            string snapshotAgeText,
            string wholeBackupAgeText,
            string warningText,
            bool isTakingSnapshot,
            string snapshotProgressText,
            bool isSelected)
        {
            Health = health ?? throw new ArgumentNullException(nameof(health));
            RepoKey = health.RepoKey;
            RepoPath = health.RepoPath;
            IsExtraRepo = health.IsExtraRepo;
            IsGitRepository = health.IsGitRepository;
            NoBackup = health.NoBackup;
            OverallTone = overallTone ?? throw new ArgumentNullException(nameof(overallTone));
            SnapshotTone = snapshotTone ?? throw new ArgumentNullException(nameof(snapshotTone));
            BackupTone = backupTone ?? throw new ArgumentNullException(nameof(backupTone));
            FreshnessBadge = overallTone.Badge;
            SnapshotAgeText = snapshotAgeText ?? string.Empty;
            WholeBackupAgeText = wholeBackupAgeText ?? string.Empty;
            WarningText = warningText ?? string.Empty;
            IsTakingSnapshot = isTakingSnapshot;
            SnapshotProgressText = snapshotProgressText ?? string.Empty;
            CanTakeSnapshot = health.IsGitRepository && health.FolderExists && !isTakingSnapshot;
            IsSelected = isSelected;
        }

        public string RepoKey { get; }
        public string RepoPath { get; }
        public bool IsExtraRepo { get; }
        public bool IsGitRepository { get; }
        public bool NoBackup { get; }
        public SafetyNetRepoHealth Health { get; }
        public CodeChangesTone OverallTone { get; }
        public CodeChangesTone SnapshotTone { get; }
        public CodeChangesTone BackupTone { get; }
        public string FreshnessBadge { get; }
        public string SnapshotAgeText { get; }
        public string WholeBackupAgeText { get; }
        public string WarningText { get; }
        public bool IsTakingSnapshot { get; }
        public string SnapshotProgressText { get; }
        public bool CanTakeSnapshot { get; }
        public bool IsSelected { get; }
    }

    /// <summary>
    /// Pure-.NET controller for the Safety-Net backup health board. Lists every registered
    /// repository plus configured <c>extraRepos</c>, renders exact ages and non-color freshness
    /// badges, filters by severity, and drives per-repo <c>Take Snapshot Now</c> with live
    /// progress and immediate badge refresh.
    /// </summary>
    public sealed class SafetyNetBoardController : IDisposable
    {
        private readonly SafetyNetHealthService _healthService;
        private readonly SnapshotRestoreService _snapshotService;
        private readonly Func<IReadOnlyList<PortfolioRepoItem>?>? _registeredReposProvider;
        private readonly HashSet<string> _inFlightRepos = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, string> _progressByRepo = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        private readonly List<SafetyNetBoardRow> _rows = new List<SafetyNetBoardRow>();
        private readonly object _gate = new object();

        private SafetyNetBoardSnapshot? _currentSnapshot;
        private SafetyNetSummaryCounts _summary = SafetyNetSummaryCounts.Empty;
        private string? _selectedRepoKey;
        private FreshnessSeverity? _severityFilter;
        private bool _isRefreshingAll;
        private string _statusMessage = string.Empty;
        private bool _statusIsError;
        private bool _disposed;

        public SafetyNetBoardController(
            SafetyNetHealthService healthService,
            SnapshotRestoreService snapshotService,
            Func<IReadOnlyList<PortfolioRepoItem>?>? registeredReposProvider = null)
        {
            _healthService = healthService ?? throw new ArgumentNullException(nameof(healthService));
            _snapshotService = snapshotService ?? throw new ArgumentNullException(nameof(snapshotService));
            _registeredReposProvider = registeredReposProvider;
            _snapshotService.RepoHealthRefreshed += OnRepoHealthRefreshed;
        }

        public event EventHandler? StateChanged;
        public event EventHandler<SafetyNetRepoHealth>? RepoSelected;
        public event EventHandler<TakeSnapshotResult>? SnapshotCompleted;

        public SafetyNetBoardSnapshot? CurrentSnapshot
        {
            get { lock (_gate) { return _currentSnapshot; } }
        }

        public IReadOnlyList<SafetyNetBoardRow> Rows
        {
            get { lock (_gate) { return _rows.ToArray(); } }
        }

        public SafetyNetSummaryCounts Summary
        {
            get { lock (_gate) { return _summary; } }
        }

        public string? SelectedRepoKey
        {
            get { lock (_gate) { return _selectedRepoKey; } }
        }

        public SafetyNetBoardRow? SelectedRow
        {
            get
            {
                lock (_gate)
                {
                    return _rows.FirstOrDefault(r => r.IsSelected);
                }
            }
        }

        public FreshnessSeverity? SeverityFilter
        {
            get { lock (_gate) { return _severityFilter; } }
            set
            {
                bool changed;
                lock (_gate)
                {
                    changed = _severityFilter != value;
                    if (changed)
                    {
                        _severityFilter = value;
                        RebuildLocked();
                    }
                }

                if (changed)
                {
                    RaiseStateChanged();
                }
            }
        }

        public bool IsRefreshingAll
        {
            get { lock (_gate) { return _isRefreshingAll; } }
        }

        public string StatusMessage
        {
            get { lock (_gate) { return _statusMessage; } }
        }

        public bool StatusIsError
        {
            get { lock (_gate) { return _statusIsError; } }
        }

        public static SafetyNetFreshnessLevel MapSeverity(FreshnessSeverity severity)
        {
            return severity switch
            {
                FreshnessSeverity.Fresh => SafetyNetFreshnessLevel.Fresh,
                FreshnessSeverity.Amber => SafetyNetFreshnessLevel.Amber,
                FreshnessSeverity.Red => SafetyNetFreshnessLevel.Red,
                FreshnessSeverity.Unreadable => SafetyNetFreshnessLevel.Unreadable,
                FreshnessSeverity.NotConfigured => SafetyNetFreshnessLevel.NotConfigured,
                _ => SafetyNetFreshnessLevel.Unreadable
            };
        }

        public static string FormatSnapshotAgeText(SafetyNetRepoHealth health)
        {
            if (health == null)
            {
                return "none";
            }

            if (!health.FolderExists)
            {
                return "Unreadable";
            }

            if (!health.IsGitRepository)
            {
                return "Not a git repo";
            }

            if (health.SnapshotSeverity == FreshnessSeverity.Unreadable && !health.SnapshotAge.HasValue)
            {
                return "Unreadable";
            }

            if (!health.SnapshotAge.HasValue || !health.EffectiveCoveredTime.HasValue)
            {
                return "No snapshot";
            }

            string age = SafetyNetRepoHealth.FormatAge(health.SnapshotAge);
            string stamp = health.EffectiveCoveredTime.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
            return $"{age} ({stamp})";
        }

        public static string FormatWholeBackupAgeText(SafetyNetRepoHealth health)
        {
            if (health == null)
            {
                return "none";
            }

            if (!health.FolderExists)
            {
                return "Unreadable";
            }

            if (health.NoBackup)
            {
                return "Opted out";
            }

            if (!health.BackupConfigured)
            {
                return "Not configured";
            }

            if (health.BackupSeverity == FreshnessSeverity.Unreadable && !health.WholeBackupAge.HasValue)
            {
                return "Unreadable";
            }

            if (!health.WholeBackupAge.HasValue || !health.NewestWholeBackupTime.HasValue)
            {
                return "No backup";
            }

            string age = SafetyNetRepoHealth.FormatAge(health.WholeBackupAge);
            string stamp = health.NewestWholeBackupTime.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
            return $"{age} ({stamp})";
        }

        public bool IsTakingSnapshot(string? repoKey)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return false;
            }

            lock (_gate)
            {
                return _inFlightRepos.Contains(repoKey.Trim());
            }
        }

        public void ApplyBoardSnapshot(SafetyNetBoardSnapshot snapshot)
        {
            if (snapshot == null)
            {
                throw new ArgumentNullException(nameof(snapshot));
            }

            lock (_gate)
            {
                _currentSnapshot = snapshot;
                if (string.IsNullOrWhiteSpace(_selectedRepoKey) && snapshot.Repositories.Count > 0)
                {
                    _selectedRepoKey = snapshot.Repositories[0].RepoKey;
                }

                RebuildLocked();
            }

            RaiseStateChanged();
        }

        public void ApplySingleRepoHealth(SafetyNetRepoHealth health)
        {
            if (health == null)
            {
                throw new ArgumentNullException(nameof(health));
            }

            lock (_gate)
            {
                if (_currentSnapshot == null)
                {
                    SafetyNetConfig cfg = _healthService.LoadConfig();
                    _currentSnapshot = new SafetyNetBoardSnapshot(
                        health.CheckedAt,
                        cfg,
                        new[] { health },
                        cfg.ConfigError ?? string.Empty);
                }
                else
                {
                    var list = _currentSnapshot.Repositories.ToList();
                    int existingIdx = list.FindIndex(r =>
                        string.Equals(r.RepoKey, health.RepoKey, StringComparison.OrdinalIgnoreCase));
                    if (existingIdx >= 0)
                    {
                        list[existingIdx] = health;
                    }
                    else
                    {
                        list.Add(health);
                    }

                    _currentSnapshot = new SafetyNetBoardSnapshot(
                        health.CheckedAt,
                        _currentSnapshot.Config,
                        list,
                        _currentSnapshot.GlobalWarning);
                }

                RebuildLocked();
            }

            RaiseStateChanged();
        }

        public void SelectRepo(string? repoKey)
        {
            string? normalized = string.IsNullOrWhiteSpace(repoKey) ? null : repoKey.Trim();
            SafetyNetRepoHealth? selectedHealth = null;
            bool changed;

            lock (_gate)
            {
                changed = !string.Equals(_selectedRepoKey, normalized, StringComparison.OrdinalIgnoreCase);
                _selectedRepoKey = normalized;
                RebuildLocked();
                selectedHealth = _rows.FirstOrDefault(r =>
                    string.Equals(r.RepoKey, normalized, StringComparison.OrdinalIgnoreCase))?.Health;
            }

            if (changed)
            {
                RaiseStateChanged();
            }

            if (selectedHealth != null)
            {
                RepoSelected?.Invoke(this, selectedHealth);
            }
        }

        public bool SelectRowIndex(int index)
        {
            SafetyNetRepoHealth? health;
            lock (_gate)
            {
                if (index < 0 || index >= _rows.Count)
                {
                    return false;
                }

                health = _rows[index].Health;
                _selectedRepoKey = health.RepoKey;
                RebuildLocked();
            }

            RaiseStateChanged();
            RepoSelected?.Invoke(this, health);
            return true;
        }

        public bool MoveSelection(int delta)
        {
            int target;
            lock (_gate)
            {
                if (_rows.Count == 0)
                {
                    return false;
                }

                int current = _rows.FindIndex(r => r.IsSelected);
                if (current < 0)
                {
                    current = 0;
                }

                target = Math.Clamp(current + delta, 0, _rows.Count - 1);
            }

            return SelectRowIndex(target);
        }

        public async Task<SafetyNetBoardSnapshot> RefreshAllAsync(
            IReadOnlyList<PortfolioRepoItem>? registeredRepos = null,
            CancellationToken ct = default)
        {
            lock (_gate)
            {
                _isRefreshingAll = true;
                _statusMessage = "Checking Safety-Net backups..";
                _statusIsError = false;
            }

            RaiseStateChanged();
            try
            {
                IReadOnlyList<PortfolioRepoItem>? effectiveRepos = registeredRepos ?? _registeredReposProvider?.Invoke();
                SafetyNetBoardSnapshot snapshot = await _healthService.ScanAllAsync(effectiveRepos, ct).ConfigureAwait(false);
                lock (_gate)
                {
                    _currentSnapshot = snapshot;
                    if (string.IsNullOrWhiteSpace(_selectedRepoKey) && snapshot.Repositories.Count > 0)
                    {
                        _selectedRepoKey = snapshot.Repositories[0].RepoKey;
                    }

                    _statusMessage = string.IsNullOrWhiteSpace(snapshot.GlobalWarning)
                        ? string.Format(CultureInfo.InvariantCulture, "Checked {0} repositories.", snapshot.Repositories.Count)
                        : snapshot.GlobalWarning;
                    _statusIsError = !string.IsNullOrWhiteSpace(snapshot.Config.ConfigError);
                    RebuildLocked();
                }

                RaiseStateChanged();
                return snapshot;
            }
            catch (OperationCanceledException)
            {
                lock (_gate)
                {
                    _statusMessage = "Safety-Net refresh cancelled.";
                    _statusIsError = false;
                }

                RaiseStateChanged();
                throw;
            }
            catch (Exception ex)
            {
                lock (_gate)
                {
                    _statusMessage = $"Safety-Net refresh failed: {ex.Message}";
                    _statusIsError = true;
                }

                RaiseStateChanged();
                throw;
            }
            finally
            {
                lock (_gate)
                {
                    _isRefreshingAll = false;
                }

                RaiseStateChanged();
            }
        }

        public async Task<TakeSnapshotResult> TakeSnapshotNowAsync(string repoKey, CancellationToken ct = default)
        {
            string key = (repoKey ?? string.Empty).Trim();
            if (key.Length == 0)
            {
                var emptyRes = new TakeSnapshotResult(
                    string.Empty,
                    succeeded: false,
                    state: "failed",
                    snapshotRef: null,
                    exitCode: -1,
                    output: string.Empty,
                    errorDetail: "Repository key is required.",
                    updatedHealth: null,
                    completedAt: DateTimeOffset.UtcNow);
                lock (_gate)
                {
                    _statusMessage = emptyRes.ErrorDetail;
                    _statusIsError = true;
                }

                RaiseStateChanged();
                SnapshotCompleted?.Invoke(this, emptyRes);
                return emptyRes;
            }

            lock (_gate)
            {
                _inFlightRepos.Add(key);
                _progressByRepo[key] = "Taking snapshot..";
                _statusMessage = $"Taking snapshot for {key}..";
                _statusIsError = false;
                RebuildLocked();
            }

            RaiseStateChanged();
            TakeSnapshotResult result;
            try
            {
                result = await _snapshotService.TakeSnapshotNowAsync(key, ct).ConfigureAwait(false);
            }
            catch (Exception ex)
            {
                result = new TakeSnapshotResult(
                    key,
                    succeeded: false,
                    state: "failed",
                    snapshotRef: null,
                    exitCode: -1,
                    output: string.Empty,
                    errorDetail: ex.Message,
                    updatedHealth: null,
                    completedAt: DateTimeOffset.UtcNow);
            }

            lock (_gate)
            {
                _inFlightRepos.Remove(key);
                if (result.Succeeded)
                {
                    _progressByRepo[key] = string.Equals(result.State, "unchanged", StringComparison.OrdinalIgnoreCase)
                        ? "No changes since last snapshot"
                        : "Snapshot saved";
                    _statusMessage = string.Equals(result.State, "unchanged", StringComparison.OrdinalIgnoreCase)
                        ? $"{key}: snapshot unchanged."
                        : $"{key}: snapshot created ({result.SnapshotRef ?? "autosnap"}).";
                    _statusIsError = false;
                }
                else
                {
                    string err = string.IsNullOrWhiteSpace(result.ErrorDetail) ? "Snapshot failed." : result.ErrorDetail;
                    _progressByRepo[key] = $"Failed: {err}";
                    _statusMessage = $"{key}: {err}";
                    _statusIsError = true;
                }

                if (result.UpdatedHealth != null)
                {
                    MergeHealthLocked(result.UpdatedHealth);
                }

                RebuildLocked();
            }

            RaiseStateChanged();
            SnapshotCompleted?.Invoke(this, result);
            return result;
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _snapshotService.RepoHealthRefreshed -= OnRepoHealthRefreshed;
        }

        private void OnRepoHealthRefreshed(object? sender, SafetyNetRepoHealth health)
        {
            if (_disposed || health == null)
            {
                return;
            }

            ApplySingleRepoHealth(health);
        }

        private void MergeHealthLocked(SafetyNetRepoHealth health)
        {
            if (_currentSnapshot == null)
            {
                return;
            }

            var list = _currentSnapshot.Repositories.ToList();
            int idx = list.FindIndex(r => string.Equals(r.RepoKey, health.RepoKey, StringComparison.OrdinalIgnoreCase));
            if (idx >= 0)
            {
                list[idx] = health;
                _currentSnapshot = new SafetyNetBoardSnapshot(
                    health.CheckedAt,
                    _currentSnapshot.Config,
                    list,
                    _currentSnapshot.GlobalWarning);
            }
        }

        private void RebuildLocked()
        {
            _rows.Clear();
            SafetyNetBoardSnapshot? snap = _currentSnapshot;
            if (snap == null)
            {
                _summary = SafetyNetSummaryCounts.Empty;
                return;
            }

            IReadOnlyList<SafetyNetRepoHealth> repos = snap.Repositories;
            int extraCount = repos.Count(r => r.IsExtraRepo);
            _summary = new SafetyNetSummaryCounts(
                repos.Count,
                snap.FreshCount,
                snap.AmberCount,
                snap.RedCount,
                snap.UnreadableCount,
                snap.NotConfiguredCount,
                extraCount,
                snap.GlobalWarning);

            IEnumerable<SafetyNetRepoHealth> filtered = repos;
            if (_severityFilter.HasValue)
            {
                FreshnessSeverity target = _severityFilter.Value;
                filtered = filtered.Where(r => r.Severity == target);
            }

            foreach (SafetyNetRepoHealth health in filtered)
            {
                bool inFlight = _inFlightRepos.Contains(health.RepoKey);
                string progress = _progressByRepo.TryGetValue(health.RepoKey, out string? p) ? p : string.Empty;
                bool isSelected = !string.IsNullOrWhiteSpace(_selectedRepoKey) &&
                                  string.Equals(health.RepoKey, _selectedRepoKey, StringComparison.OrdinalIgnoreCase);

                string warning = health.WarningText;
                if (string.IsNullOrWhiteSpace(warning) && !string.IsNullOrWhiteSpace(health.ErrorDetail))
                {
                    warning = health.ErrorDetail;
                }

                _rows.Add(new SafetyNetBoardRow(
                    health,
                    CodeChangesThemeAdapter.ForSafetyNetFreshness(MapSeverity(health.Severity)),
                    CodeChangesThemeAdapter.ForSafetyNetFreshness(MapSeverity(health.SnapshotSeverity)),
                    CodeChangesThemeAdapter.ForSafetyNetFreshness(MapSeverity(health.BackupSeverity)),
                    FormatSnapshotAgeText(health),
                    FormatWholeBackupAgeText(health),
                    warning,
                    inFlight,
                    progress,
                    isSelected));
            }
        }

        private void RaiseStateChanged()
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }
    }

#if !PQSHELL_CODECHANGES_CORE_ONLY
    /// <summary>
    /// Safety-Net backup health board built with <c>Sza.UiKit 0.19.1</c> controls and semantic
    /// theme token renderers (zero hardcoded hex, zero raw WPF control instantiations).
    /// </summary>
    public sealed class SafetyNetBoardControl : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly SafetyNetBoardController _controller;
        private readonly bool _ownsController;
        private readonly KitCommandBar _commandBar;
        private readonly SafetyNetSummaryStripElement _summaryStrip;
        private readonly KitChipStrip _filterStrip;
        private readonly KitEmptyState _emptyState;
        private readonly SafetyNetBoardListElement _listElement;
        private bool _disposed;

        public SafetyNetBoardControl(
            PqKitHost host,
            SafetyNetHealthService healthService,
            SnapshotRestoreService snapshotService,
            Func<IReadOnlyList<PortfolioRepoItem>?>? registeredReposProvider = null,
            SafetyNetBoardController? controller = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            if (healthService == null) throw new ArgumentNullException(nameof(healthService));
            if (snapshotService == null) throw new ArgumentNullException(nameof(snapshotService));

            _resolver = new RichSurfacePaletteResolver(_host);
            if (controller != null)
            {
                _controller = controller;
                _ownsController = false;
            }
            else
            {
                _controller = new SafetyNetBoardController(healthService, snapshotService, registeredReposProvider);
                _ownsController = true;
            }

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Safety-Net backup health board");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.safetynet");

            var commands = new[]
            {
                new KitCommand("safetynet.refresh-all", "Refresh All", async _ =>
                {
                    await _controller.RefreshAllAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.IsRefreshingAll ? "Refreshing.." : "Refresh All",
                    CanRun = _ => !_controller.IsRefreshingAll,
                    Description = "Re-check snapshots and whole backups for all registered and extra repositories."
                },
                new KitCommand("safetynet.snapshot-now", "Take Snapshot Now", async _ =>
                {
                    string? key = _controller.SelectedRepoKey;
                    if (!string.IsNullOrWhiteSpace(key))
                    {
                        await _controller.TakeSnapshotNowAsync(key).ConfigureAwait(true);
                    }
                })
                {
                    Glyph = "action.add",
                    Place = CommandPlace.Bar,
                    LiveCaption = () =>
                    {
                        SafetyNetBoardRow? sel = _controller.SelectedRow;
                        return sel != null && sel.IsTakingSnapshot ? "Snapshotting.." : "Take Snapshot Now";
                    },
                    CanRun = _ => _controller.SelectedRow != null && _controller.SelectedRow.CanTakeSnapshot,
                    DisabledReason = _ => _controller.SelectedRow == null
                        ? "Select a repository first."
                        : (_controller.SelectedRow.IsTakingSnapshot
                            ? "Snapshot already running for this repository."
                            : "Selected folder is not a readable git repository."),
                    Description = "Create an automatic tree snapshot for the selected repository right now."
                }
            };

            _commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_commandBar, "Safety-Net board commands");
            AutomationProperties.SetAutomationId(_commandBar, "pq.codechanges.safetynet.commands");
            var barSurface = new KitBarSurface(hairlineAtTop: false) { Child = _commandBar };
            DockPanel.SetDock(barSurface, Dock.Top);
            Children.Add(barSurface);

            _summaryStrip = new SafetyNetSummaryStripElement(_host, _resolver, _controller);
            DockPanel.SetDock(_summaryStrip, Dock.Top);
            Children.Add(_summaryStrip);

            _filterStrip = new KitChipStrip(BuildFilterChips);
            AutomationProperties.SetName(_filterStrip, "Safety-Net severity filter");
            AutomationProperties.SetAutomationId(_filterStrip, "pq.codechanges.safetynet.filters");
            var filterSurface = new KitBarSurface(hairlineAtTop: false) { Child = _filterStrip };
            DockPanel.SetDock(filterSurface, Dock.Top);
            Children.Add(filterSurface);

            _emptyState = new KitEmptyState
            {
                State = new EmptyState("No repositories checked yet. Click Refresh All to inspect Safety-Net health."),
                Visibility = Visibility.Visible
            };
            AutomationProperties.SetAutomationId(_emptyState, "pq.codechanges.safetynet.empty");

            _listElement = new SafetyNetBoardListElement(_host, _resolver, _controller);
            var body = new Grid();
            body.Children.Add(_listElement);
            body.Children.Add(_emptyState);
            Children.Add(body);

            _controller.StateChanged += OnControllerStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;
            SyncView();
        }

        public SafetyNetBoardController Controller => _controller;

        public Task<SafetyNetBoardSnapshot> RefreshAllAsync(CancellationToken ct = default)
        {
            return _controller.RefreshAllAsync(ct: ct);
        }

        private KitChip[] BuildFilterChips()
        {
            SafetyNetSummaryCounts s = _controller.Summary;
            FreshnessSeverity? current = _controller.SeverityFilter;
            return new[]
            {
                CreateFilterChip("all", "All", s.TotalCount, null, current),
                CreateFilterChip("fresh", "Fresh", s.FreshCount, FreshnessSeverity.Fresh, current),
                CreateFilterChip("amber", "Due soon", s.AmberCount, FreshnessSeverity.Amber, current),
                CreateFilterChip("red", "Overdue", s.RedCount, FreshnessSeverity.Red, current),
                CreateFilterChip("unreadable", "Unreadable", s.UnreadableCount, FreshnessSeverity.Unreadable, current)
            };
        }

        private KitChip CreateFilterChip(
            string id,
            string label,
            int count,
            FreshnessSeverity? target,
            FreshnessSeverity? current)
        {
            bool active = target == current;
            string prefix = active ? "[x] " : string.Empty;
            string text = string.Format(CultureInfo.InvariantCulture, "{0}{1} ({2})", prefix, label, count);
            Tone tone = active
                ? Tone.Info
                : (target == FreshnessSeverity.Red && count > 0
                    ? Tone.Danger
                    : (target == FreshnessSeverity.Amber && count > 0 ? Tone.Warning : Tone.Neutral));
            return new KitChip("sn-filter-" + id, string.Empty, text)
            {
                Tone = tone,
                ToolTip = $"Filter Safety-Net rows by {label}.",
                Command = new KitCommand("safetynet.filter." + id, text, _ =>
                {
                    _controller.SeverityFilter = target;
                    return Task.CompletedTask;
                })
            };
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncView);
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                _summaryStrip.InvalidateMeasure();
                _summaryStrip.InvalidateVisual();
                _listElement.InvalidateVisual();
            });
        }

        private void SyncView()
        {
            bool hasAny = _controller.CurrentSnapshot != null && _controller.CurrentSnapshot.Repositories.Count > 0;
            _emptyState.Visibility = hasAny ? Visibility.Collapsed : Visibility.Visible;
            _listElement.Visibility = hasAny ? Visibility.Visible : Visibility.Collapsed;
            _filterStrip.Refresh();
            _summaryStrip.InvalidateMeasure();
            _summaryStrip.InvalidateVisual();
            _listElement.InvalidateVisual();
            _commandBar.Refresh();
        }

        private void RunOnUi(Action action)
        {
            if (_disposed)
            {
                return;
            }

            if (Dispatcher.CheckAccess())
            {
                action();
            }
            else
            {
                _ = Dispatcher.BeginInvoke(action);
            }
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _controller.StateChanged -= OnControllerStateChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _resolver.Dispose();
            if (_ownsController)
            {
                _controller.Dispose();
            }
        }
    }

    internal sealed class SafetyNetSummaryStripElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly SafetyNetBoardController _controller;

        public SafetyNetSummaryStripElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            SafetyNetBoardController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Safety-Net summary counts");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.safetynet.summary");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            bool hasWarning = !string.IsNullOrWhiteSpace(_controller.Summary.GlobalWarning) ||
                              !string.IsNullOrWhiteSpace(_controller.StatusMessage);
            double width = double.IsInfinity(availableSize.Width) ? 480.0 : availableSize.Width;
            double height = hasWarning
                ? Math.Max(48.0, (m.LineHeight * 2.0) + (m.Gap * 2.5))
                : Math.Max(30.0, m.LineHeight + (m.Gap * 2.0));
            return new Size(width, height);
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 2 || height <= 2)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            SafetyNetSummaryCounts s = _controller.Summary;
            bool hasGlobalWarn = !string.IsNullOrWhiteSpace(s.GlobalWarning);
            string bgRole = hasGlobalWarn ? "WarningTint" : "SurfaceSunken";
            Brush? bg = _resolver.ResolveBrush(this, bgRole);
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? warnInk = _resolver.ResolveBrush(this, _controller.StatusIsError ? "DangerInk" : (hasGlobalWarn ? "WarningInk" : "TextMuted"));
            Pen? hairline = _resolver.CreatePen(this, hasGlobalWarn ? "Warning" : "Hairline", m.BorderThickness);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));
            if (hairline != null)
            {
                dc.DrawLine(hairline, new Point(0, height - 0.5), new Point(width, height - 0.5));
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            string extraNote = s.ExtraRepoCount > 0 ? $"  (includes {s.ExtraRepoCount} extra)" : string.Empty;
            var summaryFt = new FormattedText(s.SummaryText + extraNote, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, textPrimary, ppd)
            {
                MaxTextWidth = Math.Max(20.0, width - (m.Gutter * 2.0)),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
            dc.DrawText(summaryFt, new Point(m.Gutter, m.Gap));

            string secondLine = hasGlobalWarn ? s.GlobalWarning : _controller.StatusMessage;
            if (!string.IsNullOrWhiteSpace(secondLine))
            {
                var statusFt = new FormattedText(secondLine, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, warnInk, ppd)
                {
                    MaxTextWidth = Math.Max(20.0, width - (m.Gutter * 2.0)),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis
                };
                dc.DrawText(statusFt, new Point(m.Gutter, m.Gap + summaryFt.Height + 2.0));
            }
        }
    }

    internal sealed class SafetyNetBoardListElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly SafetyNetBoardController _controller;
        private readonly List<(Rect Rect, string RepoKey)> _snapshotButtons = new List<(Rect, string)>();
        private double _scrollOffset;

        public SafetyNetBoardListElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            SafetyNetBoardController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            FocusVisualStyle = null;
            AutomationProperties.SetName(this, "Safety-Net repository health list");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.safetynet.list");

            MouseLeftButtonDown += OnMouseDown;
            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0, _scrollOffset + (e.Delta > 0 ? -48 : 48));
                InvalidateVisual();
                e.Handled = true;
            };
            KeyDown += OnKeyDown;
            GotKeyboardFocus += (_, _) => InvalidateVisual();
            LostKeyboardFocus += (_, _) => InvalidateVisual();
        }

        private double RowHeight => Math.Max(60.0, (_resolver.BuildMetricsSnapshot().LineHeight * 3.0) + 18.0);

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            Point pos = e.GetPosition(this);
            for (int i = 0; i < _snapshotButtons.Count; i++)
            {
                if (_snapshotButtons[i].Rect.Contains(pos))
                {
                    string key = _snapshotButtons[i].RepoKey;
                    _controller.SelectRepo(key);
                    _ = _controller.TakeSnapshotNowAsync(key);
                    e.Handled = true;
                    return;
                }
            }

            double y = pos.Y + _scrollOffset;
            int idx = (int)Math.Floor(y / RowHeight);
            if (idx >= 0 && idx < _controller.Rows.Count)
            {
                _controller.SelectRowIndex(idx);
            }

            e.Handled = true;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Down) { _controller.MoveSelection(1); e.Handled = true; }
            else if (e.Key == Key.Up) { _controller.MoveSelection(-1); e.Handled = true; }
            else if (e.Key == Key.Home && _controller.Rows.Count > 0) { _controller.SelectRowIndex(0); e.Handled = true; }
            else if (e.Key == Key.End && _controller.Rows.Count > 0) { _controller.SelectRowIndex(_controller.Rows.Count - 1); e.Handled = true; }
            else if (e.Key == Key.Enter)
            {
                SafetyNetBoardRow? sel = _controller.SelectedRow;
                if (sel != null && sel.CanTakeSnapshot)
                {
                    _ = _controller.TakeSnapshotNowAsync(sel.RepoKey);
                }

                e.Handled = true;
            }
        }

        protected override void OnRender(DrawingContext dc)
        {
            _snapshotButtons.Clear();
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 2 || height <= 2)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            Brush? bg = _resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? selBg = _resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? btnBg = _resolver.ResolveBrush(this, "Band");
            Pen? hairline = _resolver.CreatePen(this, "Hairline", m.BorderThickness);
            Pen? btnPen = _resolver.CreatePen(this, "Border", m.BorderThickness);
            Pen? focusPen = _resolver.CreatePen(this, "AccentRing", 1.5);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            IReadOnlyList<SafetyNetBoardRow> rows = _controller.Rows;
            double rowH = RowHeight;
            double totalH = rows.Count * rowH;
            _scrollOffset = Math.Clamp(_scrollOffset, 0, Math.Max(0, totalH - height));

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            if (rows.Count == 0)
            {
                var emptyFt = new FormattedText("No repositories match the active Safety-Net filter.", _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd);
                dc.DrawText(emptyFt, new Point(m.Gutter, m.Gutter));
                return;
            }

            int first = Math.Max(0, (int)Math.Floor(_scrollOffset / rowH));
            int last = Math.Min(rows.Count, first + (int)Math.Ceiling(height / rowH) + 2);

            for (int i = first; i < last; i++)
            {
                SafetyNetBoardRow row = rows[i];
                double y = (i * rowH) - _scrollOffset;
                Rect rowRect = new Rect(0, y, width, rowH);

                if (row.IsSelected)
                {
                    dc.DrawRectangle(selBg, null, rowRect);
                }

                Brush? badgeBg = _resolver.ResolveBrush(this, row.OverallTone.FillRole);
                Brush? badgeInk = _resolver.ResolveBrush(this, row.OverallTone.InkRole);
                Pen? badgePen = _resolver.CreatePen(this, row.OverallTone.BorderRole, m.BorderThickness);

                double rightLimit = width - m.Gutter;
                if (row.IsGitRepository && row.Health.FolderExists)
                {
                    string btnText = row.IsTakingSnapshot ? "Snapshotting.." : "Take Snapshot Now";
                    var btnFt = new FormattedText(btnText, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, textPrimary, ppd);
                    double btnW = btnFt.Width + (m.Gap * 2.5);
                    double btnH = Math.Max(24.0, btnFt.Height + 8.0);
                    double btnX = Math.Max(m.Gutter, width - m.Gutter - btnW);
                    double btnY = y + m.Gap;
                    var btnRect = new Rect(btnX, btnY, btnW, btnH);
                    dc.DrawRoundedRectangle(btnBg, btnPen, btnRect, 3.0, 3.0);
                    dc.DrawText(btnFt, new Point(btnX + ((btnW - btnFt.Width) / 2.0), btnY + ((btnH - btnFt.Height) / 2.0)));
                    if (!row.IsTakingSnapshot)
                    {
                        _snapshotButtons.Add((btnRect, row.RepoKey));
                    }

                    rightLimit = btnX - m.Gap;
                }

                double x = m.Gutter;
                var badgeFt = new FormattedText(row.FreshnessBadge, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, badgeInk, ppd);
                var badgeRect = new Rect(x, y + m.Gap, badgeFt.Width + 12.0, badgeFt.Height + 4.0);
                dc.DrawRoundedRectangle(badgeBg, badgePen, badgeRect, 3.0, 3.0);
                dc.DrawText(badgeFt, new Point(x + 6.0, y + m.Gap + 2.0));
                x += badgeRect.Width + m.Gap;

                string title = row.IsExtraRepo ? $"{row.RepoKey} [extra]" : row.RepoKey;
                var nameFt = new FormattedText(title, _host.UiCulture, FlowDirection.LeftToRight, bold, m.TextSize, textPrimary, ppd)
                {
                    MaxTextWidth = Math.Max(20.0, rightLimit - x),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis
                };
                dc.DrawText(nameFt, new Point(x, y + m.Gap));

                double line2Y = y + m.Gap + badgeRect.Height + 3.0;
                string agesText = $"Snapshot: {row.SnapshotAgeText}   |   Whole backup: {row.WholeBackupAgeText}";
                var agesFt = new FormattedText(agesText, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd)
                {
                    MaxTextWidth = Math.Max(20.0, width - (m.Gutter * 2.0)),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis
                };
                dc.DrawText(agesFt, new Point(m.Gutter, line2Y));

                double line3Y = line2Y + agesFt.Height + 2.0;
                string detailText = !string.IsNullOrWhiteSpace(row.SnapshotProgressText)
                    ? row.SnapshotProgressText
                    : (!string.IsNullOrWhiteSpace(row.WarningText) ? row.WarningText : row.RepoPath);
                Brush? detailInk = !string.IsNullOrWhiteSpace(row.SnapshotProgressText)
                    ? textPrimary
                    : (!string.IsNullOrWhiteSpace(row.WarningText) ? badgeInk : textMuted);
                var detailFt = new FormattedText(detailText, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, detailInk, ppd)
                {
                    MaxTextWidth = Math.Max(20.0, width - (m.Gutter * 2.0)),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis
                };
                dc.DrawText(detailFt, new Point(m.Gutter, line3Y));

                if (hairline != null)
                {
                    dc.DrawLine(hairline, new Point(0, y + rowH - 0.5), new Point(width, y + rowH - 0.5));
                }
            }

            if (IsKeyboardFocused && focusPen != null)
            {
                dc.DrawRectangle(null, focusPen, new Rect(1, 1, width - 2, height - 2));
            }
        }
    }
#endif
}
