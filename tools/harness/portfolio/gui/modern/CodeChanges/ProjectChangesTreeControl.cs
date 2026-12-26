#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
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
    public enum ProjectChangesTreeRowKind
    {
        RepositoryHeader = 0,
        ChangedFile = 1,
        RepoMessage = 2
    }

    public sealed class ProjectChangesTreeRow
    {
        public ProjectChangesTreeRow(
            ProjectChangesTreeRowKind rowKind,
            string repoKey,
            RepoChangeSummary? repoSummary,
            ChangedFileEntry? file,
            CodeChangesTone tone,
            string badge,
            string primaryText,
            string secondaryText,
            bool isExpanded,
            bool isActiveLive,
            bool isSelected)
        {
            RowKind = rowKind;
            RepoKey = repoKey ?? string.Empty;
            RepoSummary = repoSummary;
            File = file;
            Tone = tone;
            Badge = badge ?? string.Empty;
            PrimaryText = primaryText ?? string.Empty;
            SecondaryText = secondaryText ?? string.Empty;
            IsExpanded = isExpanded;
            IsActiveLive = isActiveLive;
            IsSelected = isSelected;
        }

        public ProjectChangesTreeRowKind RowKind { get; }
        public string RepoKey { get; }
        public RepoChangeSummary? RepoSummary { get; }
        public ChangedFileEntry? File { get; }
        public CodeChangesTone Tone { get; }
        public string Badge { get; }
        public string PrimaryText { get; }
        public string SecondaryText { get; }
        public bool IsExpanded { get; }
        public bool IsActiveLive { get; }
        public bool IsSelected { get; }
    }

    public sealed class PassBannerViewModel
    {
        public static readonly PassBannerViewModel Hidden = new PassBannerViewModel(
            isVisible: false,
            ticketId: string.Empty,
            repoKey: string.Empty,
            finishedAt: string.Empty,
            outcome: string.Empty,
            statusMoveSummary: string.Empty,
            bannerSummary: string.Empty,
            tone: CodeChangesThemeAdapter.ForPassBanner());

        public PassBannerViewModel(
            bool isVisible,
            string ticketId,
            string repoKey,
            string finishedAt,
            string outcome,
            string statusMoveSummary,
            string bannerSummary,
            CodeChangesTone tone)
        {
            IsVisible = isVisible;
            TicketId = ticketId ?? string.Empty;
            RepoKey = repoKey ?? string.Empty;
            FinishedAt = finishedAt ?? string.Empty;
            Outcome = outcome ?? string.Empty;
            StatusMoveSummary = statusMoveSummary ?? string.Empty;
            BannerSummary = bannerSummary ?? string.Empty;
            Tone = tone;
        }

        public bool IsVisible { get; }
        public string TicketId { get; }
        public string RepoKey { get; }
        public string FinishedAt { get; }
        public string Outcome { get; }
        public string StatusMoveSummary { get; }
        public string BannerSummary { get; }
        public CodeChangesTone Tone { get; }
    }

    public sealed class ChangedFileSelectionEventArgs : EventArgs
    {
        public ChangedFileSelectionEventArgs(string repoKey, RepoChangeSummary? repoSummary, ChangedFileEntry file)
        {
            RepoKey = repoKey ?? string.Empty;
            RepoSummary = repoSummary;
            File = file ?? throw new ArgumentNullException(nameof(file));
        }

        public string RepoKey { get; }
        public RepoChangeSummary? RepoSummary { get; }
        public ChangedFileEntry File { get; }
    }

    /// <summary>
    /// Pure-.NET controller for the grouped per-project live change tree, pass-scoped context
    /// banner, count/error badges, filtering, and explicit on-demand full repository scans.
    /// </summary>
    public sealed class ProjectChangesTreeController : IDisposable
    {
        private readonly CodeChangesCoordinator? _coordinator;
        private readonly ICodeChangesFeed? _feed;
        private readonly HashSet<string> _expandedRepos = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> _seenRepos = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly List<ProjectChangesTreeRow> _rows = new List<ProjectChangesTreeRow>();

        private CodeChangesSnapshot _currentSnapshot;
        private string? _selectedRepoKey;
        private ChangedFileEntry? _selectedFile;
        private int _selectedRowIndex = -1;
        private string _pathFilter = string.Empty;
        private FileChangeKind? _kindFilter;
        private bool _isRefreshing;
        private bool _isScanningAll;
        private PassBannerViewModel _passBanner = PassBannerViewModel.Hidden;
        private bool _disposed;

        public ProjectChangesTreeController(
            CodeChangesCoordinator? coordinator = null,
            ICodeChangesFeed? feed = null)
        {
            _coordinator = coordinator;
            _feed = feed ?? coordinator;
            _currentSnapshot = _feed?.CurrentSnapshot ?? CodeChangesSnapshot.CreateEmpty(DateTimeOffset.UtcNow);
            if (_feed != null)
            {
                _feed.SnapshotChanged += OnSnapshotChanged;
            }

            ApplySnapshot(_currentSnapshot);
        }

        public event EventHandler? StateChanged;
        public event EventHandler<string>? RepoSelected;
        public event EventHandler<ChangedFileSelectionEventArgs>? FileSelected;
        public event EventHandler? PassContextCleared;

        public CodeChangesSnapshot CurrentSnapshot => _currentSnapshot;
        public IReadOnlyList<ProjectChangesTreeRow> Rows => _rows;
        public string? SelectedRepoKey => _selectedRepoKey;
        public ChangedFileEntry? SelectedFile => _selectedFile;
        public int SelectedRowIndex => _selectedRowIndex;
        public bool IsRefreshing => _isRefreshing;
        public bool IsScanningAll => _isScanningAll;
        public PassBannerViewModel PassBanner => _passBanner;

        public string PathFilter
        {
            get => _pathFilter;
            set
            {
                string next = value ?? string.Empty;
                if (!string.Equals(_pathFilter, next, StringComparison.Ordinal))
                {
                    _pathFilter = next;
                    RebuildRows();
                    RaiseStateChanged();
                }
            }
        }

        public FileChangeKind? KindFilter
        {
            get => _kindFilter;
            set
            {
                if (_kindFilter != value)
                {
                    _kindFilter = value;
                    RebuildRows();
                    RaiseStateChanged();
                }
            }
        }

        public static string FormatRepoCountBadges(RepoChangeSummary summary)
        {
            if (summary == null)
            {
                return string.Empty;
            }

            if (summary.State == RepoWorkingTreeState.Clean)
            {
                return summary.ScannedAt == DateTimeOffset.MinValue ? "Not scanned yet" : "Clean";
            }

            if (summary.State == RepoWorkingTreeState.NotGit)
            {
                return string.IsNullOrWhiteSpace(summary.StatusText) ? "Not a git repository" : summary.StatusText;
            }

            if (summary.State == RepoWorkingTreeState.Unreadable)
            {
                return string.IsNullOrWhiteSpace(summary.StatusText) ? "Unreadable folder" : summary.StatusText;
            }

            var parts = new List<string>(5);
            if (summary.ModifiedCount > 0) parts.Add(string.Format(CultureInfo.InvariantCulture, "M:{0}", summary.ModifiedCount));
            if (summary.AddedCount > 0) parts.Add(string.Format(CultureInfo.InvariantCulture, "A:{0}", summary.AddedCount));
            if (summary.DeletedCount > 0) parts.Add(string.Format(CultureInfo.InvariantCulture, "D:{0}", summary.DeletedCount));
            if (summary.RenamedCount > 0) parts.Add(string.Format(CultureInfo.InvariantCulture, "R:{0}", summary.RenamedCount));
            if (summary.UntrackedCount > 0) parts.Add(string.Format(CultureInfo.InvariantCulture, "?:{0}", summary.UntrackedCount));

            if (parts.Count == 0)
            {
                return "Clean";
            }

            return string.Format(
                CultureInfo.InvariantCulture,
                "{0} ({1})",
                string.Join("  ", parts),
                summary.TotalCount);
        }

        public static string FormatFileMetaFlags(ChangedFileEntry file)
        {
            if (file == null)
            {
                return string.Empty;
            }

            var flags = new List<string>(4);
            if (file.IsStaged) flags.Add("[staged]");
            if (file.IsBinary) flags.Add("[bin]");
            if (file.IsGenerated) flags.Add("[gen]");
            if (file.ExceedsSizeCap) flags.Add("[large]");
            return flags.Count == 0 ? string.Empty : string.Join(" ", flags);
        }

        public void ApplySnapshot(CodeChangesSnapshot snapshot)
        {
            if (snapshot == null)
            {
                return;
            }

            _currentSnapshot = snapshot;
            if (!string.IsNullOrWhiteSpace(snapshot.SelectedRepoKey) && string.IsNullOrWhiteSpace(_selectedRepoKey))
            {
                _selectedRepoKey = snapshot.SelectedRepoKey;
            }

            PassChangeContext? ctx = snapshot.ActivePassContext;
            if (ctx != null)
            {
                _passBanner = new PassBannerViewModel(
                    isVisible: true,
                    ticketId: ctx.TicketId,
                    repoKey: ctx.RepoKey,
                    finishedAt: ctx.FinishedAt,
                    outcome: ctx.Outcome,
                    statusMoveSummary: ctx.StatusMoveSummary,
                    bannerSummary: ctx.BannerSummary,
                    tone: CodeChangesThemeAdapter.ForPassBanner());
            }
            else
            {
                _passBanner = PassBannerViewModel.Hidden;
            }

            RebuildRows();
            RaiseStateChanged();
        }

        public bool IsRepoExpanded(string repoKey)
        {
            return !string.IsNullOrWhiteSpace(repoKey) && _expandedRepos.Contains(repoKey.Trim());
        }

        public void SetRepoExpanded(string repoKey, bool expanded)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return;
            }

            string clean = repoKey.Trim();
            _seenRepos.Add(clean);
            bool changed = expanded ? _expandedRepos.Add(clean) : _expandedRepos.Remove(clean);
            if (changed)
            {
                RebuildRows();
                RaiseStateChanged();
            }
        }

        public void ToggleRepoExpanded(string repoKey)
        {
            SetRepoExpanded(repoKey, !IsRepoExpanded(repoKey));
        }

        public bool SelectRowIndex(int index)
        {
            if (index < 0 || index >= _rows.Count)
            {
                return false;
            }

            ProjectChangesTreeRow row = _rows[index];
            _selectedRepoKey = row.RepoKey;

            if (row.RowKind == ProjectChangesTreeRowKind.RepositoryHeader)
            {
                _selectedFile = null;
                ToggleRepoExpanded(row.RepoKey);
                _selectedRowIndex = FindRowIndex(ProjectChangesTreeRowKind.RepositoryHeader, row.RepoKey, null);
                _coordinator?.SetSelectedRepo(row.RepoKey);
                RepoSelected?.Invoke(this, row.RepoKey);
                RaiseStateChanged();
                return true;
            }

            if (row.RowKind == ProjectChangesTreeRowKind.ChangedFile && row.File != null)
            {
                _selectedFile = row.File;
                _selectedRowIndex = index;
                RebuildRows();
                _coordinator?.SetSelectedRepo(row.RepoKey);
                FileSelected?.Invoke(this, new ChangedFileSelectionEventArgs(row.RepoKey, row.RepoSummary, row.File));
                RaiseStateChanged();
                return true;
            }

            _selectedFile = null;
            _selectedRowIndex = index;
            RebuildRows();
            RepoSelected?.Invoke(this, row.RepoKey);
            RaiseStateChanged();
            return true;
        }

        public bool MoveSelection(int delta)
        {
            if (_rows.Count == 0)
            {
                return false;
            }

            int start = _selectedRowIndex < 0 ? 0 : _selectedRowIndex;
            int target = Math.Clamp(start + delta, 0, _rows.Count - 1);
            ProjectChangesTreeRow row = _rows[target];
            _selectedRepoKey = row.RepoKey;
            _selectedFile = row.RowKind == ProjectChangesTreeRowKind.ChangedFile ? row.File : null;
            _selectedRowIndex = target;
            RebuildRows();

            if (row.RowKind == ProjectChangesTreeRowKind.ChangedFile && row.File != null)
            {
                FileSelected?.Invoke(this, new ChangedFileSelectionEventArgs(row.RepoKey, row.RepoSummary, row.File));
            }
            else
            {
                RepoSelected?.Invoke(this, row.RepoKey);
            }

            RaiseStateChanged();
            return true;
        }

        public async Task<CodeChangesSnapshot?> RefreshActiveAsync(CancellationToken ct = default)
        {
            if (_coordinator == null || _isRefreshing)
            {
                return null;
            }

            _isRefreshing = true;
            RaiseStateChanged();
            try
            {
                return await _coordinator.RefreshActiveAndSelectedAsync(force: true, ct).ConfigureAwait(false);
            }
            finally
            {
                _isRefreshing = false;
                RaiseStateChanged();
            }
        }

        public async Task<CodeChangesSnapshot?> ScanAllReposAsync(CancellationToken ct = default)
        {
            if (_coordinator == null || _isScanningAll)
            {
                return null;
            }

            _isScanningAll = true;
            RaiseStateChanged();
            try
            {
                return await _coordinator.ScanAllOnDemandAsync(ct).ConfigureAwait(false);
            }
            finally
            {
                _isScanningAll = false;
                RaiseStateChanged();
            }
        }

        public void ClearPassContext()
        {
            if (_coordinator != null)
            {
                _coordinator.ClearPassContext();
            }
            else
            {
                _passBanner = PassBannerViewModel.Hidden;
                RaiseStateChanged();
            }

            PassContextCleared?.Invoke(this, EventArgs.Empty);
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            if (_feed != null)
            {
                _feed.SnapshotChanged -= OnSnapshotChanged;
            }
        }

        private void OnSnapshotChanged(object? sender, CodeChangesSnapshotChangedEventArgs e)
        {
            ApplySnapshot(e.Snapshot);
        }

        private void RebuildRows()
        {
            _rows.Clear();
            IReadOnlyList<RepoChangeSummary> repos = _currentSnapshot.Repositories;
            string? stillSelectedPath = _selectedFile?.RelativePath;
            ChangedFileEntry? reResolvedFile = null;

            for (int r = 0; r < repos.Count; r++)
            {
                RepoChangeSummary repo = repos[r];
                if (repo.ScannedAt != DateTimeOffset.MinValue && _seenRepos.Add(repo.RepoKey))
                {
                    if (repo.State == RepoWorkingTreeState.Dirty ||
                        repo.State == RepoWorkingTreeState.Unreadable ||
                        repo.State == RepoWorkingTreeState.NotGit)
                    {
                        _expandedRepos.Add(repo.RepoKey);
                    }
                }

                bool expanded = _expandedRepos.Contains(repo.RepoKey);
                CodeChangesTone repoTone = CodeChangesThemeAdapter.ForRepoState(repo.State);
                string countText = FormatRepoCountBadges(repo);
                bool headerSelected = string.Equals(_selectedRepoKey, repo.RepoKey, StringComparison.OrdinalIgnoreCase) && _selectedFile == null;

                _rows.Add(new ProjectChangesTreeRow(
                    ProjectChangesTreeRowKind.RepositoryHeader,
                    repo.RepoKey,
                    repo,
                    file: null,
                    tone: repoTone,
                    badge: repoTone.Badge,
                    primaryText: repo.RepoKey,
                    secondaryText: countText,
                    isExpanded: expanded,
                    isActiveLive: repo.IsActiveOrSelected,
                    isSelected: headerSelected));

                if (!expanded)
                {
                    continue;
                }

                if (repo.State == RepoWorkingTreeState.Unreadable || repo.State == RepoWorkingTreeState.NotGit)
                {
                    string message = string.IsNullOrWhiteSpace(repo.ErrorDetail)
                        ? repo.StatusText
                        : $"{repo.StatusText} - {repo.ErrorDetail}";
                    if (!string.IsNullOrWhiteSpace(message))
                    {
                        _rows.Add(new ProjectChangesTreeRow(
                            ProjectChangesTreeRowKind.RepoMessage,
                            repo.RepoKey,
                            repo,
                            file: null,
                            tone: repoTone,
                            badge: repoTone.Badge,
                            primaryText: message,
                            secondaryText: repo.RepoPath,
                            isExpanded: false,
                            isActiveLive: repo.IsActiveOrSelected,
                            isSelected: false));
                    }

                    continue;
                }

                if (repo.State == RepoWorkingTreeState.Clean)
                {
                    continue;
                }

                IReadOnlyList<ChangedFileEntry> filtered = FilterFiles(repo);
                if (filtered.Count == 0 && (!string.IsNullOrWhiteSpace(_pathFilter) || _kindFilter.HasValue))
                {
                    _rows.Add(new ProjectChangesTreeRow(
                        ProjectChangesTreeRowKind.RepoMessage,
                        repo.RepoKey,
                        repo,
                        file: null,
                        tone: CodeChangesThemeAdapter.ForRepoState(RepoWorkingTreeState.Clean),
                        badge: string.Empty,
                        primaryText: "No files match the current filter.",
                        secondaryText: string.Empty,
                        isExpanded: false,
                        isActiveLive: repo.IsActiveOrSelected,
                        isSelected: false));
                    continue;
                }

                for (int f = 0; f < filtered.Count; f++)
                {
                    ChangedFileEntry entry = filtered[f];
                    bool fileSelected = string.Equals(_selectedRepoKey, repo.RepoKey, StringComparison.OrdinalIgnoreCase) &&
                                        !string.IsNullOrEmpty(stillSelectedPath) &&
                                        string.Equals(entry.RelativePath, stillSelectedPath, StringComparison.OrdinalIgnoreCase);
                    if (fileSelected)
                    {
                        reResolvedFile = entry;
                    }

                    string displayPath = !string.IsNullOrWhiteSpace(entry.OriginalPath)
                        ? $"{entry.OriginalPath} -> {entry.RelativePath}"
                        : entry.RelativePath;
                    CodeChangesTone fileTone = CodeChangesThemeAdapter.ForFileChange(entry.Kind);
                    _rows.Add(new ProjectChangesTreeRow(
                        ProjectChangesTreeRowKind.ChangedFile,
                        repo.RepoKey,
                        repo,
                        file: entry,
                        tone: fileTone,
                        badge: entry.Badge,
                        primaryText: displayPath,
                        secondaryText: FormatFileMetaFlags(entry),
                        isExpanded: false,
                        isActiveLive: repo.IsActiveOrSelected,
                        isSelected: fileSelected));
                }
            }

            _selectedFile = reResolvedFile;
            _selectedRowIndex = FindRowIndex(
                _selectedFile != null ? ProjectChangesTreeRowKind.ChangedFile : ProjectChangesTreeRowKind.RepositoryHeader,
                _selectedRepoKey,
                _selectedFile?.RelativePath);
        }

        private IReadOnlyList<ChangedFileEntry> FilterFiles(RepoChangeSummary repo)
        {
            if (_feed != null && !ReferenceEquals(_feed, _coordinator))
            {
                return _feed.GetFilteredFiles(repo.RepoKey, _pathFilter, _kindFilter);
            }

            IEnumerable<ChangedFileEntry> query = repo.Files;
            if (_kindFilter.HasValue)
            {
                FileChangeKind kind = _kindFilter.Value;
                query = query.Where(f => f.Kind == kind);
            }

            if (!string.IsNullOrWhiteSpace(_pathFilter))
            {
                string filter = _pathFilter.Trim();
                query = query.Where(f =>
                    f.RelativePath.IndexOf(filter, StringComparison.OrdinalIgnoreCase) >= 0 ||
                    (f.OriginalPath != null && f.OriginalPath.IndexOf(filter, StringComparison.OrdinalIgnoreCase) >= 0));
            }

            return query.ToArray();
        }

        private int FindRowIndex(ProjectChangesTreeRowKind kind, string? repoKey, string? relativePath)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return -1;
            }

            for (int i = 0; i < _rows.Count; i++)
            {
                ProjectChangesTreeRow row = _rows[i];
                if (row.RowKind != kind)
                {
                    continue;
                }

                if (!string.Equals(row.RepoKey, repoKey, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                if (kind == ProjectChangesTreeRowKind.ChangedFile)
                {
                    if (row.File != null && string.Equals(row.File.RelativePath, relativePath, StringComparison.OrdinalIgnoreCase))
                    {
                        return i;
                    }
                }
                else
                {
                    return i;
                }
            }

            return -1;
        }

        private void RaiseStateChanged()
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }
    }

#if !PQSHELL_CODECHANGES_CORE_ONLY
    /// <summary>
    /// Grouped per-project live change tree built with <c>Sza.UiKit 0.19.1</c> controls and theme
    /// token renderers (zero hardcoded hex, zero raw WPF control instantiations).
    /// </summary>
    public sealed class ProjectChangesTreeControl : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ProjectChangesTreeController _controller;
        private readonly bool _ownsController;
        private readonly KitCommandBar _commandBar;
        private readonly PassContextBannerElement _passBanner;
        private readonly KitTextBox _filterBox;
        private readonly KitEmptyState _emptyState;
        private readonly ProjectChangesTreeCanvasElement _canvas;
        private bool _disposed;

        public ProjectChangesTreeControl(
            PqKitHost host,
            CodeChangesCoordinator? coordinator = null,
            ProjectChangesTreeController? controller = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _resolver = new RichSurfacePaletteResolver(_host);
            if (controller != null)
            {
                _controller = controller;
                _ownsController = false;
            }
            else
            {
                _controller = new ProjectChangesTreeController(coordinator, coordinator);
                _ownsController = true;
            }

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Project code changes tree");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.tree");

            var commands = new[]
            {
                new KitCommand("changes.tree.refresh", "Refresh", async ctx =>
                {
                    _ = await _controller.RefreshActiveAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    CanRun = _ => !_controller.IsRefreshing && !_controller.IsScanningAll,
                    Description = "Refresh active and selected repositories."
                },
                new KitCommand("changes.tree.scan-all", "Scan all repos", async ctx =>
                {
                    _ = await _controller.ScanAllReposAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "nav.search",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.IsScanningAll ? "Scanning.." : "Scan all repos",
                    CanRun = _ => !_controller.IsScanningAll,
                    Description = "Scan every registered repository on demand."
                },
                new KitCommand("changes.tree.clear-pass", "Clear pass", ctx =>
                {
                    _controller.ClearPassContext();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.close",
                    Place = CommandPlace.Bar,
                    Visible = () => _controller.PassBanner.IsVisible,
                    Description = "Clear the active pass-scoped filter context."
                }
            };

            _commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_commandBar, "Project changes commands");
            AutomationProperties.SetAutomationId(_commandBar, "pq.codechanges.tree.commands");
            var barSurface = new KitBarSurface(hairlineAtTop: false) { Child = _commandBar };
            DockPanel.SetDock(barSurface, Dock.Top);
            Children.Add(barSurface);

            _passBanner = new PassContextBannerElement(_host, _resolver, _controller);
            DockPanel.SetDock(_passBanner, Dock.Top);
            Children.Add(_passBanner);

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            _filterBox = new KitTextBox
            {
                Placeholder = "Filter changed files..",
                Margin = new Thickness(m.Gap, m.Gap / 2.0, m.Gap, m.Gap / 2.0)
            };
            AutomationProperties.SetName(_filterBox, "Filter changed files");
            AutomationProperties.SetAutomationId(_filterBox, "pq.codechanges.tree.filter");
            _filterBox.TextChanged += (_, _) => _controller.PathFilter = _filterBox.Text ?? string.Empty;
            DockPanel.SetDock(_filterBox, Dock.Top);
            Children.Add(_filterBox);

            _emptyState = new KitEmptyState
            {
                State = new EmptyState("No repositories loaded. Click Scan all repos or open a project."),
                Visibility = Visibility.Collapsed
            };
            AutomationProperties.SetAutomationId(_emptyState, "pq.codechanges.tree.empty");

            _canvas = new ProjectChangesTreeCanvasElement(_host, _resolver, _controller);
            var body = new Grid();
            body.Children.Add(_canvas);
            body.Children.Add(_emptyState);
            Children.Add(body);

            _controller.StateChanged += OnControllerStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;
            SyncView();
        }

        public ProjectChangesTreeController Controller => _controller;

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncView);
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
                _filterBox.Margin = new Thickness(m.Gap, m.Gap / 2.0, m.Gap, m.Gap / 2.0);
                _passBanner.InvalidateMeasure();
                _passBanner.InvalidateVisual();
                _canvas.InvalidateVisual();
            });
        }

        private void SyncView()
        {
            bool hasRepos = _controller.CurrentSnapshot.Repositories.Count > 0;
            _emptyState.Visibility = hasRepos ? Visibility.Collapsed : Visibility.Visible;
            _canvas.Visibility = hasRepos ? Visibility.Visible : Visibility.Collapsed;
            _passBanner.Visibility = _controller.PassBanner.IsVisible ? Visibility.Visible : Visibility.Collapsed;
            _passBanner.InvalidateMeasure();
            _passBanner.InvalidateVisual();
            _canvas.InvalidateVisual();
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

    internal sealed class PassContextBannerElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ProjectChangesTreeController _controller;
        private Rect _clearHitRect;

        public PassContextBannerElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            ProjectChangesTreeController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Pass-scoped change context banner");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.tree.pass-banner");
            MouseLeftButtonDown += OnMouseDown;
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            if (!_controller.PassBanner.IsVisible)
            {
                return new Size(0, 0);
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 320.0 : availableSize.Width;
            double height = Math.Max(30.0, m.LineHeight + m.Gap * 2.5);
            return new Size(width, height);
        }

        protected override void OnRender(DrawingContext dc)
        {
            PassBannerViewModel banner = _controller.PassBanner;
            if (!banner.IsVisible || ActualWidth <= 2 || ActualHeight <= 2)
            {
                _clearHitRect = Rect.Empty;
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            Brush? bg = _resolver.ResolveBrush(this, banner.Tone.FillRole);
            Brush? ink = _resolver.ResolveBrush(this, banner.Tone.InkRole);
            Pen? borderPen = _resolver.CreatePen(this, banner.Tone.BorderRole, m.BorderThickness);

            dc.DrawRectangle(bg, null, new Rect(0, 0, ActualWidth, ActualHeight));
            if (borderPen != null)
            {
                dc.DrawLine(borderPen, new Point(0, ActualHeight - 0.5), new Point(ActualWidth, ActualHeight - 0.5));
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            var clearFt = new FormattedText("[Clear]", _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, ink, ppd);
            double clearW = clearFt.Width + m.Gutter;
            double clearX = Math.Max(m.Gutter, ActualWidth - clearW - m.Gap);
            _clearHitRect = new Rect(clearX, 2, clearW, Math.Max(18, ActualHeight - 4));
            dc.DrawText(clearFt, new Point(clearX + m.Gap, Math.Max(2.0, (ActualHeight - clearFt.Height) / 2.0)));

            double x = m.Gutter;
            var badgeFt = new FormattedText(banner.Tone.Badge, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, ink, ppd);
            dc.DrawText(badgeFt, new Point(x, Math.Max(2.0, (ActualHeight - badgeFt.Height) / 2.0)));
            x += badgeFt.Width + m.Gap;

            var textFt = new FormattedText(banner.BannerSummary, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, ink, ppd)
            {
                MaxTextWidth = Math.Max(20.0, clearX - x - m.Gap),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
            dc.DrawText(textFt, new Point(x, Math.Max(2.0, (ActualHeight - textFt.Height) / 2.0)));
        }

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            if (!_clearHitRect.IsEmpty && _clearHitRect.Contains(e.GetPosition(this)))
            {
                _controller.ClearPassContext();
                e.Handled = true;
            }
        }
    }

    internal sealed class ProjectChangesTreeCanvasElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ProjectChangesTreeController _controller;
        private double _scrollOffset;

        public ProjectChangesTreeCanvasElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            ProjectChangesTreeController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            FocusVisualStyle = null;
            AutomationProperties.SetName(this, "Changed repositories and files");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.tree.list");

            MouseLeftButtonDown += OnMouseDown;
            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0, _scrollOffset + (e.Delta > 0 ? -36 : 36));
                InvalidateVisual();
                e.Handled = true;
            };
            KeyDown += OnKeyDown;
            GotKeyboardFocus += (_, _) => InvalidateVisual();
            LostKeyboardFocus += (_, _) => InvalidateVisual();
        }

        private double RowHeight => Math.Max(24.0, _resolver.BuildMetricsSnapshot().RowHeight);

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            double y = e.GetPosition(this).Y + _scrollOffset;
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
            else if (e.Key == Key.Right && !string.IsNullOrWhiteSpace(_controller.SelectedRepoKey))
            {
                _controller.SetRepoExpanded(_controller.SelectedRepoKey, true);
                e.Handled = true;
            }
            else if (e.Key == Key.Left && !string.IsNullOrWhiteSpace(_controller.SelectedRepoKey))
            {
                _controller.SetRepoExpanded(_controller.SelectedRepoKey, false);
                e.Handled = true;
            }
            else if (e.Key == Key.Enter && _controller.SelectedRowIndex >= 0)
            {
                _controller.SelectRowIndex(_controller.SelectedRowIndex);
                e.Handled = true;
            }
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
            Brush? bg = _resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? band = _resolver.ResolveBrush(this, "Band");
            Brush? selBg = _resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Pen? hairline = _resolver.CreatePen(this, "Hairline", m.BorderThickness);
            Pen? focusPen = _resolver.CreatePen(this, "AccentRing", 1.5);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            IReadOnlyList<ProjectChangesTreeRow> rows = _controller.Rows;
            double rowH = RowHeight;
            double totalH = rows.Count * rowH;
            _scrollOffset = Math.Clamp(_scrollOffset, 0, Math.Max(0, totalH - height));

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface mono = new Typeface(new FontFamily("Cascadia Mono, Consolas, Courier New"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

            int first = Math.Max(0, (int)Math.Floor(_scrollOffset / rowH));
            int last = Math.Min(rows.Count, first + (int)Math.Ceiling(height / rowH) + 2);
            CodeChangesTone liveTone = CodeChangesThemeAdapter.ForActiveLiveBadge();
            Brush? liveInk = _resolver.ResolveBrush(this, liveTone.InkRole);

            for (int i = first; i < last; i++)
            {
                ProjectChangesTreeRow row = rows[i];
                double y = (i * rowH) - _scrollOffset;
                Rect rect = new Rect(0, y, width, rowH);

                if (row.IsSelected)
                {
                    dc.DrawRectangle(selBg, null, rect);
                }
                else if (row.RowKind == ProjectChangesTreeRowKind.RepositoryHeader)
                {
                    dc.DrawRectangle(band, null, rect);
                }

                Brush? toneInk = _resolver.ResolveBrush(this, row.Tone.InkRole);
                double x = m.Gutter;

                if (row.RowKind == ProjectChangesTreeRowKind.RepositoryHeader)
                {
                    string chevron = row.IsExpanded ? "v" : ">";
                    var chevFt = new FormattedText(chevron, _host.UiCulture, FlowDirection.LeftToRight, mono, m.SmallTextSize, textMuted, ppd);
                    dc.DrawText(chevFt, new Point(x, y + (rowH - chevFt.Height) / 2.0));
                    x += 14.0;

                    double rightX = width - m.Gutter;
                    if (!string.IsNullOrEmpty(row.SecondaryText))
                    {
                        var countFt = new FormattedText(row.SecondaryText, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, toneInk, ppd);
                        rightX = Math.Max(x + 20.0, rightX - countFt.Width);
                        dc.DrawText(countFt, new Point(rightX, y + (rowH - countFt.Height) / 2.0));
                        rightX -= m.Gap;
                    }

                    if (row.IsActiveLive)
                    {
                        var liveFt = new FormattedText(liveTone.Badge, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, liveInk, ppd);
                        if (rightX - liveFt.Width > x + 40.0)
                        {
                            rightX -= liveFt.Width;
                            dc.DrawText(liveFt, new Point(rightX, y + (rowH - liveFt.Height) / 2.0));
                            rightX -= m.Gap;
                        }
                    }

                    var nameFt = new FormattedText(row.PrimaryText, _host.UiCulture, FlowDirection.LeftToRight, bold, m.TextSize, textPrimary, ppd)
                    {
                        MaxTextWidth = Math.Max(20.0, rightX - x),
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis
                    };
                    dc.DrawText(nameFt, new Point(x, y + (rowH - nameFt.Height) / 2.0));

                    if (hairline != null)
                    {
                        dc.DrawLine(hairline, new Point(0, y + rowH - 0.5), new Point(width, y + rowH - 0.5));
                    }
                }
                else if (row.RowKind == ProjectChangesTreeRowKind.ChangedFile)
                {
                    x += 18.0;
                    var badgeFt = new FormattedText(row.Badge, _host.UiCulture, FlowDirection.LeftToRight, mono, m.SmallTextSize, toneInk, ppd);
                    dc.DrawText(badgeFt, new Point(x, y + (rowH - badgeFt.Height) / 2.0));
                    x += 18.0;

                    double rightX = width - m.Gutter;
                    if (!string.IsNullOrEmpty(row.SecondaryText))
                    {
                        var metaFt = new FormattedText(row.SecondaryText, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd);
                        if (rightX - metaFt.Width > x + 40.0)
                        {
                            rightX -= metaFt.Width;
                            dc.DrawText(metaFt, new Point(rightX, y + (rowH - metaFt.Height) / 2.0));
                            rightX -= m.Gap;
                        }
                    }

                    var pathFt = new FormattedText(row.PrimaryText, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textPrimary, ppd)
                    {
                        MaxTextWidth = Math.Max(20.0, rightX - x),
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis
                    };
                    dc.DrawText(pathFt, new Point(x, y + (rowH - pathFt.Height) / 2.0));
                }
                else
                {
                    x += 18.0;
                    var msgFt = new FormattedText(row.PrimaryText, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, toneInk, ppd)
                    {
                        MaxTextWidth = Math.Max(20.0, width - x - m.Gutter),
                        MaxLineCount = 1,
                        Trimming = TextTrimming.CharacterEllipsis
                    };
                    dc.DrawText(msgFt, new Point(x, y + (rowH - msgFt.Height) / 2.0));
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
