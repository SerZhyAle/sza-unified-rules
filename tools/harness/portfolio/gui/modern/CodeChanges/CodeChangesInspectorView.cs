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
using PQShell.Modern.Host;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.CodeChanges
{
    public enum CodeChangesInspectorTab
    {
        LiveChanges = 0,
        SafetyNet = 1
    }

    /// <summary>
    /// Pure-.NET composite controller uniting <see cref="CodeChangesDiffTabController"/>,
    /// <see cref="SafetyNetBoardController"/>, <see cref="SnapshotTimelineController"/>, and
    /// <see cref="GuardedCommitDialogController"/> under a single two-tab inspector contract.
    /// </summary>
    public sealed class CodeChangesInspectorController : IDisposable
    {
        public const string LiveChangesTabKey = "changes";
        public const string SafetyNetTabKey = "safety-net";

        private readonly CodeChangesCoordinator _coordinator;
        private readonly SafetyNetHealthService _safetyNetService;
        private readonly SnapshotRestoreService _snapshotService;
        private readonly GuardedCommitService _commitService;

        private readonly CodeChangesDiffTabController _diffTab;
        private readonly bool _ownsDiffTab;
        private readonly SafetyNetBoardController _safetyNetBoard;
        private readonly bool _ownsSafetyNetBoard;
        private readonly SnapshotTimelineController _snapshotTimeline;
        private readonly bool _ownsSnapshotTimeline;
        private readonly GuardedCommitDialogController _commitDialog;

        private CodeChangesInspectorTab _activeTab = CodeChangesInspectorTab.LiveChanges;
        private string _statusMessage = string.Empty;
        private bool _statusIsError;
        private bool _disposed;

        public CodeChangesInspectorController(
            CodeChangesCoordinator coordinator,
            SafetyNetHealthService safetyNetService,
            SnapshotRestoreService snapshotService,
            GuardedCommitService commitService,
            CodeChangesDiffTabController? diffTab = null,
            SafetyNetBoardController? safetyNetBoard = null,
            SnapshotTimelineController? snapshotTimeline = null,
            GuardedCommitDialogController? commitDialog = null)
        {
            _coordinator = coordinator ?? throw new ArgumentNullException(nameof(coordinator));
            _safetyNetService = safetyNetService ?? throw new ArgumentNullException(nameof(safetyNetService));
            _snapshotService = snapshotService ?? throw new ArgumentNullException(nameof(snapshotService));
            _commitService = commitService ?? throw new ArgumentNullException(nameof(commitService));

            if (diffTab != null)
            {
                _diffTab = diffTab;
                _ownsDiffTab = false;
            }
            else
            {
                _diffTab = new CodeChangesDiffTabController(_coordinator);
                _ownsDiffTab = true;
            }

            if (safetyNetBoard != null)
            {
                _safetyNetBoard = safetyNetBoard;
                _ownsSafetyNetBoard = false;
            }
            else
            {
                _safetyNetBoard = new SafetyNetBoardController(_safetyNetService, _snapshotService);
                _ownsSafetyNetBoard = true;
            }

            if (snapshotTimeline != null)
            {
                _snapshotTimeline = snapshotTimeline;
                _ownsSnapshotTimeline = false;
            }
            else
            {
                _snapshotTimeline = new SnapshotTimelineController(_snapshotService);
                _ownsSnapshotTimeline = true;
            }

            _commitDialog = commitDialog ?? new GuardedCommitDialogController(_commitService);

            _diffTab.SetCommitHandler((repoKey, summary) =>
            {
                _ = summary;
                RequestCommitDialog(repoKey);
                return Task.CompletedTask;
            });

            _coordinator.SnapshotChanged += OnCoordinatorSnapshotChanged;
            _safetyNetBoard.RepoSelected += OnSafetyNetRepoSelected;
            _safetyNetBoard.StateChanged += OnChildStateChanged;
            _diffTab.StateChanged += OnChildStateChanged;
            _snapshotTimeline.StateChanged += OnChildStateChanged;
            _commitDialog.CommitCompleted += OnCommitCompleted;
        }

        public event EventHandler? StateChanged;
        public event EventHandler<CodeChangesInspectorTab>? ActiveTabChanged;
        public event EventHandler<RepoChangeSummary>? CommitDialogRequested;

        public CodeChangesCoordinator Coordinator => _coordinator;
        public SafetyNetHealthService SafetyNetService => _safetyNetService;
        public SnapshotRestoreService SnapshotService => _snapshotService;
        public GuardedCommitService CommitService => _commitService;

        public CodeChangesDiffTabController DiffTab => _diffTab;
        public SafetyNetBoardController SafetyNetBoard => _safetyNetBoard;
        public SnapshotTimelineController SnapshotTimeline => _snapshotTimeline;
        public GuardedCommitDialogController CommitDialog => _commitDialog;

        public CodeChangesInspectorTab ActiveTab => _activeTab;
        public string ActiveTabKey => _activeTab == CodeChangesInspectorTab.SafetyNet ? SafetyNetTabKey : LiveChangesTabKey;

        public string? SelectedRepoKey =>
            _coordinator.SelectedRepoKey ??
            _diffTab.Tree.SelectedRepoKey ??
            _safetyNetBoard.SelectedRepoKey;

        public IReadOnlyList<string> AvailableProjects
        {
            get
            {
                var keys = new List<string>();
                var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                IReadOnlyList<RepoChangeSummary> liveRepos = _coordinator.CurrentSnapshot.Repositories;
                for (int i = 0; i < liveRepos.Count; i++)
                {
                    if (!string.IsNullOrWhiteSpace(liveRepos[i].RepoKey) && seen.Add(liveRepos[i].RepoKey))
                    {
                        keys.Add(liveRepos[i].RepoKey);
                    }
                }

                SafetyNetBoardSnapshot? snSnap = _safetyNetBoard.CurrentSnapshot;
                if (snSnap != null)
                {
                    for (int i = 0; i < snSnap.Repositories.Count; i++)
                    {
                        if (!string.IsNullOrWhiteSpace(snSnap.Repositories[i].RepoKey) && seen.Add(snSnap.Repositories[i].RepoKey))
                        {
                            keys.Add(snSnap.Repositories[i].RepoKey);
                        }
                    }
                }

                return keys.OrderBy(k => k, StringComparer.OrdinalIgnoreCase).ToArray();
            }
        }

        public PassChangeContext? ActivePassContext => _coordinator.ActivePassContext;
        public bool HasPassContext => ActivePassContext != null;
        public string PassPillText => ActivePassContext != null ? ActivePassContext.BannerSummary : string.Empty;

        public bool IsBusy =>
            _diffTab.IsBusy ||
            _diffTab.Tree.IsRefreshing ||
            _diffTab.Tree.IsScanningAll ||
            _safetyNetBoard.IsRefreshingAll ||
            _snapshotTimeline.IsLoadingSnapshots ||
            _snapshotTimeline.IsComparing ||
            _snapshotTimeline.IsRestoring ||
            _commitDialog.IsSubmitting;

        public bool CanTakeSnapshotNow
        {
            get
            {
                string? key = SelectedRepoKey;
                if (string.IsNullOrWhiteSpace(key) || _safetyNetBoard.IsTakingSnapshot(key))
                {
                    return false;
                }

                RepoChangeSummary? summary = _coordinator.GetRepoSummary(key);
                if (summary != null && summary.State == RepoWorkingTreeState.NotGit)
                {
                    return false;
                }

                SafetyNetBoardRow? row = _safetyNetBoard.Rows.FirstOrDefault(r =>
                    string.Equals(r.RepoKey, key, StringComparison.OrdinalIgnoreCase));
                if (row != null)
                {
                    return row.CanTakeSnapshot;
                }

                return true;
            }
        }

        public bool CanOpenCommitDialog
        {
            get
            {
                string? key = SelectedRepoKey;
                if (string.IsNullOrWhiteSpace(key))
                {
                    return false;
                }

                RepoChangeSummary? summary = _coordinator.GetRepoSummary(key);
                return summary != null && summary.State == RepoWorkingTreeState.Dirty && summary.TotalCount > 0;
            }
        }

        public string StatusMessage => _statusMessage;
        public bool StatusIsError => _statusIsError;

        public void SetActiveTab(CodeChangesInspectorTab tab)
        {
            if (_activeTab == tab)
            {
                return;
            }

            _activeTab = tab;
            ActiveTabChanged?.Invoke(this, tab);
            RaiseStateChanged();
        }

        public void SetActiveTabByKey(string? tabKey)
        {
            if (string.Equals(tabKey?.Trim(), SafetyNetTabKey, StringComparison.OrdinalIgnoreCase))
            {
                SetActiveTab(CodeChangesInspectorTab.SafetyNet);
            }
            else
            {
                SetActiveTab(CodeChangesInspectorTab.LiveChanges);
            }
        }

        public void SelectProject(string? repoKey)
        {
            string? clean = string.IsNullOrWhiteSpace(repoKey) ? null : repoKey.Trim();
            _coordinator.SetSelectedRepo(clean);
            _safetyNetBoard.SelectRepo(clean);

            if (_activeTab == CodeChangesInspectorTab.SafetyNet && !string.IsNullOrWhiteSpace(clean))
            {
                string? path = ResolveKnownRepoPath(clean);
                if (!string.IsNullOrWhiteSpace(path))
                {
                    _ = _snapshotTimeline.LoadRepositoryAsync(clean, path);
                }
            }

            RaiseStateChanged();
        }

        public void FocusProject(string repoKey)
        {
            SetActiveTab(CodeChangesInspectorTab.LiveChanges);
            SelectProject(repoKey);
            if (!string.IsNullOrWhiteSpace(repoKey))
            {
                _ = _coordinator.RefreshActiveAndSelectedAsync(force: true);
            }
        }

        public void FocusPass(PortfolioPassItem pass)
        {
            if (pass == null)
            {
                throw new ArgumentNullException(nameof(pass));
            }

            SetActiveTab(CodeChangesInspectorTab.LiveChanges);
            _coordinator.SetPassContext(pass);
            if (!string.IsNullOrWhiteSpace(pass.Repo))
            {
                _safetyNetBoard.SelectRepo(pass.Repo);
            }

            RaiseStateChanged();
        }

        public void FocusSafetyNet(string? repoKey = null)
        {
            SetActiveTab(CodeChangesInspectorTab.SafetyNet);
            if (!string.IsNullOrWhiteSpace(repoKey))
            {
                SelectProject(repoKey);
            }
            else
            {
                RaiseStateChanged();
            }
        }

        public void ClearPassContext()
        {
            _coordinator.ClearPassContext();
            RaiseStateChanged();
        }

        public async Task RefreshAsync(CancellationToken ct = default)
        {
            if (_activeTab == CodeChangesInspectorTab.SafetyNet)
            {
                _ = await _safetyNetBoard.RefreshAllAsync(ct: ct).ConfigureAwait(false);
                string? key = SelectedRepoKey;
                string? path = ResolveKnownRepoPath(key);
                if (!string.IsNullOrWhiteSpace(key) && !string.IsNullOrWhiteSpace(path))
                {
                    await _snapshotTimeline.LoadRepositoryAsync(key, path, ct: ct).ConfigureAwait(false);
                }
            }
            else
            {
                _ = await _diffTab.RefreshAsync(ct).ConfigureAwait(false);
            }
        }

        public async Task ScanAllAsync(CancellationToken ct = default)
        {
            _ = await _diffTab.ScanAllAsync(ct).ConfigureAwait(false);
            _ = await _safetyNetBoard.RefreshAllAsync(ct: ct).ConfigureAwait(false);
            _statusMessage = "Scanned live changes and Safety-Net backup health across repositories.";
            _statusIsError = false;
            RaiseStateChanged();
        }

        public async Task<TakeSnapshotResult> TakeSnapshotNowAsync(string? repoKey = null, CancellationToken ct = default)
        {
            string key = (repoKey ?? SelectedRepoKey ?? string.Empty).Trim();
            TakeSnapshotResult result = await _safetyNetBoard.TakeSnapshotNowAsync(key, ct).ConfigureAwait(false);
            _statusMessage = _safetyNetBoard.StatusMessage;
            _statusIsError = _safetyNetBoard.StatusIsError;

            if (result.Succeeded &&
                !string.IsNullOrWhiteSpace(_snapshotTimeline.RepoPath) &&
                string.Equals(_snapshotTimeline.RepoKey, key, StringComparison.OrdinalIgnoreCase))
            {
                await _snapshotTimeline.LoadRepositoryAsync(key, _snapshotTimeline.RepoPath, ct: ct).ConfigureAwait(false);
            }

            RaiseStateChanged();
            return result;
        }

        public bool RequestCommitDialog(string? repoKey = null)
        {
            string? key = string.IsNullOrWhiteSpace(repoKey) ? SelectedRepoKey : repoKey.Trim();
            if (string.IsNullOrWhiteSpace(key))
            {
                _statusMessage = "Select a repository with uncommitted changes before opening the commit helper.";
                _statusIsError = true;
                RaiseStateChanged();
                return false;
            }

            RepoChangeSummary? summary = _coordinator.GetRepoSummary(key);
            if (summary == null || summary.State != RepoWorkingTreeState.Dirty || summary.TotalCount == 0)
            {
                _statusMessage = $"Repository '{key}' has no uncommitted changes to commit.";
                _statusIsError = false;
                RaiseStateChanged();
                return false;
            }

            _commitDialog.LoadRepository(summary);
            _statusMessage = string.Empty;
            _statusIsError = false;
            CommitDialogRequested?.Invoke(this, summary);
            RaiseStateChanged();
            return true;
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _coordinator.SnapshotChanged -= OnCoordinatorSnapshotChanged;
            _safetyNetBoard.RepoSelected -= OnSafetyNetRepoSelected;
            _safetyNetBoard.StateChanged -= OnChildStateChanged;
            _diffTab.StateChanged -= OnChildStateChanged;
            _snapshotTimeline.StateChanged -= OnChildStateChanged;
            _commitDialog.CommitCompleted -= OnCommitCompleted;

            if (_ownsDiffTab)
            {
                _diffTab.Dispose();
            }

            if (_ownsSafetyNetBoard)
            {
                _safetyNetBoard.Dispose();
            }

            if (_ownsSnapshotTimeline)
            {
                _snapshotTimeline.Dispose();
            }
        }

        private string? ResolveKnownRepoPath(string? repoKey)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return null;
            }

            RepoChangeSummary? summary = _coordinator.GetRepoSummary(repoKey);
            if (summary != null && !string.IsNullOrWhiteSpace(summary.RepoPath))
            {
                return summary.RepoPath;
            }

            SafetyNetBoardSnapshot? snSnap = _safetyNetBoard.CurrentSnapshot;
            SafetyNetRepoHealth? health = snSnap?.Repositories.FirstOrDefault(r =>
                string.Equals(r.RepoKey, repoKey, StringComparison.OrdinalIgnoreCase));
            return health?.RepoPath;
        }

        private void OnCoordinatorSnapshotChanged(object? sender, CodeChangesSnapshotChangedEventArgs e)
        {
            RaiseStateChanged();
        }

        private void OnSafetyNetRepoSelected(object? sender, SafetyNetRepoHealth health)
        {
            if (health != null && health.FolderExists && health.IsGitRepository)
            {
                _ = _snapshotTimeline.LoadRepositoryAsync(health.RepoKey, health.RepoPath);
            }

            RaiseStateChanged();
        }

        private void OnCommitCompleted(object? sender, GuardedCommitResult result)
        {
            if (result.Succeeded)
            {
                _ = _coordinator.RefreshActiveAndSelectedAsync(force: true);
            }

            RaiseStateChanged();
        }

        private void OnChildStateChanged(object? sender, EventArgs e)
        {
            RaiseStateChanged();
        }

        private void RaiseStateChanged()
        {
            if (!_disposed)
            {
                StateChanged?.Invoke(this, EventArgs.Empty);
            }
        }
    }

#if !PQSHELL_CODECHANGES_CORE_ONLY
    /// <summary>
    /// Composite two-tab Code Changes &amp; Safety-Net Inspector view combining Live Changes
    /// (<see cref="CodeChangesDiffTabControl"/>) and Safety-Net (<see cref="SafetyNetBoardControl"/>
    /// + <see cref="SnapshotTimelinePane"/>) with a unified toolbar and opt-in commit dialog.
    /// </summary>
    public sealed class CodeChangesInspectorView : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly Func<IntPtr>? _ownerHandleProvider;
        private readonly CodeChangesDiffTabControl _diffTabControl;
        private readonly SafetyNetBoardControl _safetyNetBoardControl;
        private readonly SnapshotTimelinePane _snapshotTimelinePane;
        private readonly GuardedCommitDialog _commitDialog;
        private readonly CodeChangesInspectorController _controller;
        private readonly KitChipStrip _tabStrip;
        private readonly KitChipStrip _passPillStrip;
        private readonly KitCommandBar _toolbar;
        private readonly KitSplit _safetyNetSplit;
        private bool _disposed;

        public CodeChangesInspectorView(
            PqKitHost host,
            CodeChangesCoordinator coordinator,
            SafetyNetHealthService safetyNetService,
            SnapshotRestoreService snapshotService,
            GuardedCommitService commitService,
            Func<IntPtr>? ownerHandleProvider = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            if (coordinator == null) throw new ArgumentNullException(nameof(coordinator));
            if (safetyNetService == null) throw new ArgumentNullException(nameof(safetyNetService));
            if (snapshotService == null) throw new ArgumentNullException(nameof(snapshotService));
            if (commitService == null) throw new ArgumentNullException(nameof(commitService));

            _ownerHandleProvider = ownerHandleProvider;
            _diffTabControl = new CodeChangesDiffTabControl(_host, coordinator);
            _safetyNetBoardControl = new SafetyNetBoardControl(_host, safetyNetService, snapshotService);
            _snapshotTimelinePane = new SnapshotTimelinePane(_host, snapshotService);
            _commitDialog = new GuardedCommitDialog(_host, commitService);
            _controller = new CodeChangesInspectorController(
                coordinator,
                safetyNetService,
                snapshotService,
                commitService,
                _diffTabControl.Controller,
                _safetyNetBoardControl.Controller,
                _snapshotTimelinePane.Controller,
                _commitDialog.Controller);

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Code Changes and Safety-Net Inspector");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.inspector");

            _tabStrip = new KitChipStrip(BuildTabChips);
            AutomationProperties.SetName(_tabStrip, "Inspector tabs");
            AutomationProperties.SetAutomationId(_tabStrip, "pq.codechanges.inspector.tabs");

            _passPillStrip = new KitChipStrip(BuildPassPillChips);
            AutomationProperties.SetName(_passPillStrip, "Active pass context");
            AutomationProperties.SetAutomationId(_passPillStrip, "pq.codechanges.inspector.pass-pill");

            _toolbar = new KitCommandBar(BuildToolbarCommands(), () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_toolbar, "Code Changes toolbar");
            AutomationProperties.SetAutomationId(_toolbar, "pq.codechanges.inspector.toolbar");

            var topGrid = new Grid();
            topGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            topGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            topGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetColumn(_tabStrip, 0);
            Grid.SetColumn(_passPillStrip, 1);
            Grid.SetColumn(_toolbar, 2);
            topGrid.Children.Add(_tabStrip);
            topGrid.Children.Add(_passPillStrip);
            topGrid.Children.Add(_toolbar);

            var topSurface = new KitBarSurface(hairlineAtTop: false) { Child = topGrid };
            DockPanel.SetDock(topSurface, Dock.Top);
            Children.Add(topSurface);

            _safetyNetSplit = new KitSplit
            {
                First = _safetyNetBoardControl,
                Second = _snapshotTimelinePane,
                Ratio = 0.46,
                SecondVisible = true,
                Visibility = Visibility.Collapsed
            };

            var body = new Grid();
            body.Children.Add(_diffTabControl);
            body.Children.Add(_safetyNetSplit);
            Children.Add(body);

            _controller.StateChanged += OnControllerStateChanged;
            _controller.CommitDialogRequested += OnCommitDialogRequested;
            SyncView();
        }

        public CodeChangesInspectorController Controller => _controller;
        public CodeChangesDiffTabControl DiffTabControl => _diffTabControl;
        public SafetyNetBoardControl SafetyNetBoardControl => _safetyNetBoardControl;
        public SnapshotTimelinePane SnapshotTimelinePane => _snapshotTimelinePane;
        public GuardedCommitDialog CommitDialog => _commitDialog;

        public void FocusProject(string repoKey) => _controller.FocusProject(repoKey);
        public void FocusPass(PortfolioPassItem pass) => _controller.FocusPass(pass);
        public void FocusSafetyNet(string? repoKey = null) => _controller.FocusSafetyNet(repoKey);

        public CustomPage BuildPage()
        {
            return new CustomPage
            {
                Create = _ => this
            };
        }

        private KitChip[] BuildTabChips()
        {
            bool liveActive = _controller.ActiveTab == CodeChangesInspectorTab.LiveChanges;
            SafetyNetSummaryCounts s = _controller.SafetyNetBoard.Summary;
            int alerts = s.AmberCount + s.RedCount + s.UnreadableCount;
            string safetyCaption = alerts > 0
                ? string.Format(CultureInfo.InvariantCulture, "Safety-Net ({0})", alerts)
                : "Safety-Net";

            return new[]
            {
                new KitChip("tab-live", string.Empty, liveActive ? "[x] Live Changes" : "Live Changes")
                {
                    Tone = liveActive ? Tone.Info : Tone.Neutral,
                    ToolTip = "Inspect modified, added, deleted, renamed, and untracked files per repository.",
                    Command = new KitCommand("inspector.tab.live", "Live Changes", _ =>
                    {
                        _controller.SetActiveTab(CodeChangesInspectorTab.LiveChanges);
                        return Task.CompletedTask;
                    })
                },
                new KitChip("tab-safetynet", string.Empty, !liveActive ? $"[x] {safetyCaption}" : safetyCaption)
                {
                    Tone = !liveActive
                        ? Tone.Info
                        : (s.RedCount > 0 ? Tone.Danger : (alerts > 0 ? Tone.Warning : Tone.Neutral)),
                    ToolTip = "Inspect automatic snapshot and whole-backup freshness across all repositories.",
                    Command = new KitCommand("inspector.tab.safetynet", safetyCaption, _ =>
                    {
                        _controller.SetActiveTab(CodeChangesInspectorTab.SafetyNet);
                        return Task.CompletedTask;
                    })
                }
            };
        }

        private KitChip[] BuildPassPillChips()
        {
            if (!_controller.HasPassContext)
            {
                return Array.Empty<KitChip>();
            }

            string text = _controller.PassPillText;
            return new[]
            {
                new KitChip("pass-pill", string.Empty, $"[PASS] {text} [x]")
                {
                    Tone = Tone.Info,
                    ToolTip = "Click to clear the active pass context.",
                    Command = new KitCommand("inspector.clear-pass", "Clear pass", _ =>
                    {
                        _controller.ClearPassContext();
                        return Task.CompletedTask;
                    })
                }
            };
        }

        private KitCommand[] BuildToolbarCommands()
        {
            return new[]
            {
                new KitCommand("inspector.project", "Project", _ => Task.CompletedTask)
                {
                    Glyph = "pq.workspace",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => string.IsNullOrWhiteSpace(_controller.SelectedRepoKey)
                        ? "Project"
                        : $"Project: {_controller.SelectedRepoKey}",
                    Submenu = BuildProjectMenu,
                    Description = "Switch the selected repository."
                },
                new KitCommand("inspector.refresh", "Refresh", async _ =>
                {
                    await _controller.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    CanRun = _ => !_controller.IsBusy,
                    Description = "Refresh the active inspector tab."
                },
                new KitCommand("inspector.scan-all", "Scan all", async _ =>
                {
                    await _controller.ScanAllAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "nav.search",
                    Place = CommandPlace.Bar,
                    CanRun = _ => !_controller.IsBusy,
                    Description = "Scan live changes and Safety-Net backup health across all repositories."
                },
                new KitCommand("inspector.snapshot-now", "Take Snapshot Now", async _ =>
                {
                    await _controller.TakeSnapshotNowAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.add",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.CanTakeSnapshotNow,
                    DisabledReason = _ => "Select a readable git repository first.",
                    Description = "Take an automatic tree snapshot for the selected repository."
                },
                new KitCommand("inspector.commit", "Commit..", _ =>
                {
                    _controller.RequestCommitDialog();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.edit",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.CanOpenCommitDialog,
                    DisabledReason = _ => "Select a repository with uncommitted changes first.",
                    Description = "Open the opt-in local commit helper."
                }
            };
        }

        private KitCommand[] BuildProjectMenu()
        {
            IReadOnlyList<string> keys = _controller.AvailableProjects;
            var items = new KitCommand[keys.Count];
            for (int i = 0; i < keys.Count; i++)
            {
                string captured = keys[i];
                items[i] = new KitCommand("inspector.project." + captured, captured, _ =>
                {
                    _controller.SelectProject(captured);
                    return Task.CompletedTask;
                });
            }

            return items;
        }

        private void OnCommitDialogRequested(object? sender, RepoChangeSummary summary)
        {
            RunOnUi(() =>
            {
                IntPtr owner = _ownerHandleProvider?.Invoke() ?? IntPtr.Zero;
                _ = _commitDialog.ShowOrActivate(summary, ownerHandle: owner);
            });
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncView);
        }

        private void SyncView()
        {
            bool showSafetyNet = _controller.ActiveTab == CodeChangesInspectorTab.SafetyNet;
            _diffTabControl.Visibility = showSafetyNet ? Visibility.Collapsed : Visibility.Visible;
            _safetyNetSplit.Visibility = showSafetyNet ? Visibility.Visible : Visibility.Collapsed;
            _passPillStrip.Visibility = _controller.HasPassContext ? Visibility.Visible : Visibility.Collapsed;
            _tabStrip.Refresh();
            _passPillStrip.Refresh();
            _toolbar.Refresh();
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
            _controller.CommitDialogRequested -= OnCommitDialogRequested;
            _controller.Dispose();
            _commitDialog.Dispose();
            _snapshotTimelinePane.Dispose();
            _safetyNetBoardControl.Dispose();
            _diffTabControl.Dispose();
        }
    }
#endif
}
