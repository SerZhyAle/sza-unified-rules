#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Surfaces;
#if !PQSHELL_CODECHANGES_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Microsoft.Win32;
using PQShell.Modern.Host;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.CodeChanges
{
    public sealed class SnapshotRestoreWorkflowResult
    {
        public SnapshotRestoreWorkflowResult(
            bool succeeded,
            bool cancelled,
            bool comparedFirst,
            SnapshotFileDiffResult? comparison,
            SafeRestoreResult? restoreResult,
            string message,
            string errorDetail)
        {
            Succeeded = succeeded;
            Cancelled = cancelled;
            ComparedFirst = comparedFirst;
            Comparison = comparison;
            RestoreResult = restoreResult;
            Message = message ?? string.Empty;
            ErrorDetail = errorDetail ?? string.Empty;
        }

        public bool Succeeded { get; }
        public bool Cancelled { get; }
        public bool ComparedFirst { get; }
        public SnapshotFileDiffResult? Comparison { get; }
        public SafeRestoreResult? RestoreResult { get; }
        public string Message { get; }
        public string ErrorDetail { get; }
    }

    /// <summary>
    /// Pure-.NET controller for the repository snapshot timeline, snapshot file browser, inline
    /// compare-with-current diff flow, and non-destructive compare-first copy recovery workflow.
    /// </summary>
    public sealed class SnapshotTimelineController : IDisposable
    {
        private readonly SnapshotRestoreService _snapshotService;
        private readonly CodeDiffSurfaceController _diffController;
        private readonly List<SnapshotEntry> _snapshots = new List<SnapshotEntry>();
        private readonly List<string> _snapshotFiles = new List<string>();
        private readonly List<string> _filteredFiles = new List<string>();

        private string _repoKey = string.Empty;
        private string _repoPath = string.Empty;
        private int _selectedSnapshotIndex = -1;
        private string _filePathFilter = string.Empty;
        private int _selectedFileIndex = -1;
        private SnapshotFileDiffResult? _lastComparison;
        private SafeRestoreResult? _lastRestoreResult;
        private bool _isLoadingSnapshots;
        private bool _isLoadingFiles;
        private bool _isComparing;
        private bool _isRestoring;
        private string _statusMessage = string.Empty;
        private bool _statusIsError;
        private int _loadSequence;
        private bool _disposed;

        public SnapshotTimelineController(
            SnapshotRestoreService snapshotService,
            CodeDiffSurfaceController? diffController = null)
        {
            _snapshotService = snapshotService ?? throw new ArgumentNullException(nameof(snapshotService));
            _diffController = diffController ?? new CodeDiffSurfaceController("snapshot-compare-diff", "Snapshot compare diff");
        }

        public event EventHandler? StateChanged;
        public event EventHandler<SnapshotFileDiffResult>? ComparisonLoaded;
        public event EventHandler<SafeRestoreResult>? CopyRestored;

        public string RepoKey => _repoKey;
        public string RepoPath => _repoPath;
        public IReadOnlyList<SnapshotEntry> Snapshots => _snapshots;
        public int SelectedSnapshotIndex => _selectedSnapshotIndex;
        public SnapshotEntry? SelectedSnapshot =>
            _selectedSnapshotIndex >= 0 && _selectedSnapshotIndex < _snapshots.Count
                ? _snapshots[_selectedSnapshotIndex]
                : null;

        public IReadOnlyList<string> SnapshotFiles => _snapshotFiles;
        public IReadOnlyList<string> FilteredFiles => _filteredFiles;
        public int SelectedFileIndex => _selectedFileIndex;
        public string? SelectedFilePath =>
            _selectedFileIndex >= 0 && _selectedFileIndex < _filteredFiles.Count
                ? _filteredFiles[_selectedFileIndex]
                : null;

        public CodeDiffSurfaceController DiffController => _diffController;
        public SnapshotFileDiffResult? LastComparison => _lastComparison;
        public SafeRestoreResult? LastRestoreResult => _lastRestoreResult;
        public bool IsLoadingSnapshots => _isLoadingSnapshots;
        public bool IsLoadingFiles => _isLoadingFiles;
        public bool IsComparing => _isComparing;
        public bool IsRestoring => _isRestoring;
        public string StatusMessage => _statusMessage;
        public bool StatusIsError => _statusIsError;

        public bool IgnoreWhitespace
        {
            get => _diffController.IgnoreWhitespace;
            set => _diffController.IgnoreWhitespace = value;
        }

        public string FilePathFilter
        {
            get => _filePathFilter;
            set
            {
                string next = value ?? string.Empty;
                if (!string.Equals(_filePathFilter, next, StringComparison.Ordinal))
                {
                    _filePathFilter = next;
                    ApplyFileFilter();
                    RaiseStateChanged();
                }
            }
        }

        public bool HasComparedSelectedFile
        {
            get
            {
                SnapshotEntry? snap = SelectedSnapshot;
                string? rel = SelectedFilePath;
                return _lastComparison != null &&
                       _lastComparison.Succeeded &&
                       snap != null &&
                       !string.IsNullOrWhiteSpace(rel) &&
                       string.Equals(_lastComparison.SnapshotRef, snap.RefName, StringComparison.Ordinal) &&
                       string.Equals(_lastComparison.RelativePath, rel, StringComparison.OrdinalIgnoreCase);
            }
        }

        public bool CanCompareWithCurrent =>
            !string.IsNullOrWhiteSpace(_repoPath) &&
            SelectedSnapshot != null &&
            !string.IsNullOrWhiteSpace(SelectedFilePath) &&
            !_isComparing &&
            !_isLoadingFiles;

        public bool CanRestoreCopy =>
            !string.IsNullOrWhiteSpace(_repoPath) &&
            SelectedSnapshot != null &&
            !string.IsNullOrWhiteSpace(SelectedFilePath) &&
            !_isRestoring &&
            !_isComparing;

        public async Task LoadRepositoryAsync(
            string repoKey,
            string repoPath,
            int maxSnapshots = 50,
            CancellationToken ct = default)
        {
            int seq = Interlocked.Increment(ref _loadSequence);
            _repoKey = (repoKey ?? string.Empty).Trim();
            _repoPath = (repoPath ?? string.Empty).Trim();
            _snapshots.Clear();
            _snapshotFiles.Clear();
            _filteredFiles.Clear();
            _selectedSnapshotIndex = -1;
            _selectedFileIndex = -1;
            _lastComparison = null;
            _lastRestoreResult = null;
            _diffController.LoadUnifiedDiff(string.Empty, null);
            _diffController.SetGuardState(isBinary: false, isTruncated: false, notice: string.Empty);

            if (string.IsNullOrWhiteSpace(_repoPath) || !Directory.Exists(_repoPath))
            {
                _statusMessage = string.IsNullOrWhiteSpace(_repoPath)
                    ? "Select a repository to view automatic snapshots."
                    : "Repository folder is unavailable.";
                _statusIsError = !string.IsNullOrWhiteSpace(_repoPath);
                RaiseStateChanged();
                return;
            }

            _isLoadingSnapshots = true;
            _statusMessage = $"Loading snapshots for {_repoKey}..";
            _statusIsError = false;
            RaiseStateChanged();
            try
            {
                IReadOnlyList<SnapshotEntry> list = await _snapshotService
                    .ListSnapshotsAsync(_repoPath, _repoKey, maxSnapshots, ct)
                    .ConfigureAwait(false);
                if (seq != Volatile.Read(ref _loadSequence))
                {
                    return;
                }

                _snapshots.AddRange(list);
                if (_snapshots.Count == 0)
                {
                    _statusMessage = $"No automatic snapshots found for {_repoKey}.";
                    _statusIsError = false;
                    return;
                }

                _selectedSnapshotIndex = 0;
                _statusMessage = string.Format(
                    CultureInfo.InvariantCulture,
                    "Loaded {0} snapshot(s) for {1}.",
                    _snapshots.Count,
                    _repoKey);
                _statusIsError = false;
            }
            finally
            {
                if (seq == Volatile.Read(ref _loadSequence))
                {
                    _isLoadingSnapshots = false;
                    RaiseStateChanged();
                }
            }

            if (_selectedSnapshotIndex == 0 && seq == Volatile.Read(ref _loadSequence))
            {
                await LoadFilesForSelectedSnapshotAsync(seq, ct).ConfigureAwait(false);
            }
        }

        public async Task SelectSnapshotIndexAsync(int index, CancellationToken ct = default)
        {
            if (index < 0 || index >= _snapshots.Count)
            {
                return;
            }

            int seq = Interlocked.Increment(ref _loadSequence);
            _selectedSnapshotIndex = index;
            _lastComparison = null;
            _diffController.LoadUnifiedDiff(string.Empty, null);
            _diffController.SetGuardState(isBinary: false, isTruncated: false, notice: string.Empty);
            RaiseStateChanged();

            await LoadFilesForSelectedSnapshotAsync(seq, ct).ConfigureAwait(false);
        }

        public bool SelectFileIndex(int index)
        {
            if (index < 0 || index >= _filteredFiles.Count)
            {
                return false;
            }

            _selectedFileIndex = index;
            if (!HasComparedSelectedFile)
            {
                _lastComparison = null;
            }

            RaiseStateChanged();
            return true;
        }

        public bool SelectFilePath(string? relativePath)
        {
            if (string.IsNullOrWhiteSpace(relativePath))
            {
                return false;
            }

            string normalized = ChangedFileEntry.NormalizeRelativePath(relativePath);
            int idx = _filteredFiles.FindIndex(f => string.Equals(f, normalized, StringComparison.OrdinalIgnoreCase));
            if (idx < 0)
            {
                return false;
            }

            return SelectFileIndex(idx);
        }

        public string BuildSuggestedRestorePath()
        {
            SnapshotEntry? snap = SelectedSnapshot;
            string? rel = SelectedFilePath;
            if (snap == null || string.IsNullOrWhiteSpace(rel) || string.IsNullOrWhiteSpace(_repoPath))
            {
                return string.Empty;
            }

            return SnapshotRestoreService.BuildDefaultRestoreCopyPath(_repoPath, rel, snap.RefName);
        }

        public async Task<SnapshotFileDiffResult?> CompareSelectedWithCurrentAsync(CancellationToken ct = default)
        {
            SnapshotEntry? snap = SelectedSnapshot;
            string? rel = SelectedFilePath;
            if (snap == null || string.IsNullOrWhiteSpace(rel) || string.IsNullOrWhiteSpace(_repoPath))
            {
                _statusMessage = "Select a snapshot and a file before comparing.";
                _statusIsError = true;
                RaiseStateChanged();
                return null;
            }

            _isComparing = true;
            _statusMessage = $"Comparing {rel} with {snap.ShortName}..";
            _statusIsError = false;
            RaiseStateChanged();
            try
            {
                SnapshotFileDiffResult result = await _snapshotService
                    .CompareFileWithSnapshotAsync(_repoKey, _repoPath, snap.RefName, rel, _diffController.IgnoreWhitespace, ct)
                    .ConfigureAwait(false);

                _lastComparison = result;
                ApplyComparisonToDiffController(result);

                if (!result.Succeeded)
                {
                    _statusMessage = string.IsNullOrWhiteSpace(result.ErrorDetail)
                        ? "Snapshot comparison failed."
                        : result.ErrorDetail;
                    _statusIsError = true;
                }
                else if (result.IsBinary)
                {
                    _statusMessage = string.IsNullOrWhiteSpace(result.GuardNotice)
                        ? "Binary file detected - text diff preview skipped."
                        : result.GuardNotice;
                    _statusIsError = false;
                }
                else if (!result.HasDifferences)
                {
                    _statusMessage = string.IsNullOrWhiteSpace(result.GuardNotice)
                        ? "Current file matches the snapshot."
                        : result.GuardNotice;
                    _statusIsError = false;
                }
                else
                {
                    _statusMessage = string.Format(
                        CultureInfo.InvariantCulture,
                        "Compared {0} against {1} (+{2} / -{3}).",
                        result.RelativePath,
                        snap.ShortName,
                        _diffController.AddedCount,
                        _diffController.RemovedCount);
                    _statusIsError = false;
                }

                ComparisonLoaded?.Invoke(this, result);
                return result;
            }
            finally
            {
                _isComparing = false;
                RaiseStateChanged();
            }
        }

        public async Task<SnapshotRestoreWorkflowResult> RestoreSelectedCopyAsync(
            Func<SnapshotFileDiffResult, string, Task<string?>> destinationPromptAsync,
            CancellationToken ct = default)
        {
            if (destinationPromptAsync == null)
            {
                throw new ArgumentNullException(nameof(destinationPromptAsync));
            }

            SnapshotEntry? snap = SelectedSnapshot;
            string? rel = SelectedFilePath;
            if (snap == null || string.IsNullOrWhiteSpace(rel) || string.IsNullOrWhiteSpace(_repoPath))
            {
                const string err = "Select a snapshot and a file before saving a copy.";
                _statusMessage = err;
                _statusIsError = true;
                RaiseStateChanged();
                return new SnapshotRestoreWorkflowResult(false, false, false, null, null, err, err);
            }

            bool comparedFirst = false;
            SnapshotFileDiffResult? comparison = HasComparedSelectedFile ? _lastComparison : null;
            if (comparison == null)
            {
                comparedFirst = true;
                comparison = await CompareSelectedWithCurrentAsync(ct).ConfigureAwait(false);
                if (comparison == null || !comparison.Succeeded)
                {
                    string cmpErr = comparison?.ErrorDetail ?? "Could not compare file with snapshot before copying.";
                    _statusMessage = cmpErr;
                    _statusIsError = true;
                    RaiseStateChanged();
                    return new SnapshotRestoreWorkflowResult(false, false, comparedFirst, comparison, null, cmpErr, cmpErr);
                }
            }

            string suggestedPath = SnapshotRestoreService.BuildDefaultRestoreCopyPath(_repoPath, rel, snap.RefName);
            string? chosenPath = await destinationPromptAsync(comparison, suggestedPath).ConfigureAwait(false);
            if (string.IsNullOrWhiteSpace(chosenPath))
            {
                const string cancelMsg = "Copy cancelled; no files were modified.";
                _statusMessage = cancelMsg;
                _statusIsError = false;
                RaiseStateChanged();
                return new SnapshotRestoreWorkflowResult(false, cancelled: true, comparedFirst, comparison, null, cancelMsg, string.Empty);
            }

            _isRestoring = true;
            _statusMessage = $"Saving snapshot copy of {rel}..";
            _statusIsError = false;
            RaiseStateChanged();
            try
            {
                var request = new SafeRestoreRequest
                {
                    RepoKey = _repoKey,
                    RepoPath = _repoPath,
                    SnapshotRef = snap.RefName,
                    RelativePath = rel,
                    DestinationPath = chosenPath.Trim()
                };
                SafeRestoreResult copyRes = await _snapshotService.RestoreFileCopyAsync(request, ct).ConfigureAwait(false);
                _lastRestoreResult = copyRes;

                if (copyRes.Succeeded)
                {
                    _statusMessage = copyRes.Message;
                    _statusIsError = false;
                    CopyRestored?.Invoke(this, copyRes);
                    return new SnapshotRestoreWorkflowResult(true, false, comparedFirst, comparison, copyRes, copyRes.Message, string.Empty);
                }

                string err = string.IsNullOrWhiteSpace(copyRes.ErrorDetail) ? "Could not save snapshot copy." : copyRes.ErrorDetail;
                _statusMessage = err;
                _statusIsError = true;
                return new SnapshotRestoreWorkflowResult(false, false, comparedFirst, comparison, copyRes, err, err);
            }
            finally
            {
                _isRestoring = false;
                RaiseStateChanged();
            }
        }

        public void Dispose()
        {
            _disposed = true;
        }

        private async Task LoadFilesForSelectedSnapshotAsync(int seq, CancellationToken ct)
        {
            SnapshotEntry? snap = SelectedSnapshot;
            if (snap == null || string.IsNullOrWhiteSpace(_repoPath))
            {
                return;
            }

            _isLoadingFiles = true;
            RaiseStateChanged();
            try
            {
                IReadOnlyList<string> files = await _snapshotService
                    .ListSnapshotFilesAsync(_repoPath, snap.RefName, ct)
                    .ConfigureAwait(false);
                if (seq != Volatile.Read(ref _loadSequence))
                {
                    return;
                }

                _snapshotFiles.Clear();
                _snapshotFiles.AddRange(files);
                ApplyFileFilter();
            }
            finally
            {
                if (seq == Volatile.Read(ref _loadSequence))
                {
                    _isLoadingFiles = false;
                    RaiseStateChanged();
                }
            }
        }

        private void ApplyFileFilter()
        {
            string? previous = SelectedFilePath;
            _filteredFiles.Clear();

            IEnumerable<string> query = _snapshotFiles;
            if (!string.IsNullOrWhiteSpace(_filePathFilter))
            {
                string filter = _filePathFilter.Trim();
                query = query.Where(f => f.IndexOf(filter, StringComparison.OrdinalIgnoreCase) >= 0);
            }

            _filteredFiles.AddRange(query);
            if (_filteredFiles.Count == 0)
            {
                _selectedFileIndex = -1;
            }
            else if (!string.IsNullOrWhiteSpace(previous))
            {
                int found = _filteredFiles.FindIndex(f => string.Equals(f, previous, StringComparison.OrdinalIgnoreCase));
                _selectedFileIndex = found >= 0 ? found : 0;
            }
            else
            {
                _selectedFileIndex = 0;
            }
        }

        private void ApplyComparisonToDiffController(SnapshotFileDiffResult result)
        {
            if (!result.Succeeded)
            {
                _diffController.LoadUnifiedDiff(string.Empty, result.LanguageHint);
                _diffController.SetGuardState(isBinary: false, isTruncated: result.IsTruncated, result.ErrorDetail);
                return;
            }

            if (result.IsBinary)
            {
                _diffController.LoadUnifiedDiff(string.Empty, result.LanguageHint);
                string notice = string.IsNullOrWhiteSpace(result.GuardNotice)
                    ? "Binary file detected - text diff preview skipped."
                    : result.GuardNotice;
                _diffController.SetGuardState(isBinary: true, isTruncated: result.IsTruncated, notice);
                return;
            }

            _diffController.LoadTexts(
                result.SnapshotText,
                result.CurrentText,
                oldLabel: $"snapshot:{result.RelativePath}",
                newLabel: $"current:{result.RelativePath}",
                languageHint: result.LanguageHint,
                ignoreWhitespace: _diffController.IgnoreWhitespace);

            if (result.IsTruncated || !string.IsNullOrWhiteSpace(result.GuardNotice))
            {
                _diffController.SetGuardState(
                    isBinary: false,
                    isTruncated: result.IsTruncated || _diffController.IsTruncated,
                    notice: string.IsNullOrWhiteSpace(result.GuardNotice) ? _diffController.GuardNotice : result.GuardNotice);
            }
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
    /// Repository snapshot timeline and non-destructive copy-restore pane pairing recent
    /// automatic snapshots, a filterable file browser, inline <see cref="CodeDiffViewerHost"/>
    /// comparison, and compare-first <c>Restore Copy..</c> recovery.
    /// </summary>
    public sealed class SnapshotTimelinePane : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly CodeDiffViewerHost _diffHost;
        private readonly SnapshotTimelineController _controller;
        private readonly KitCommandBar _commandBar;
        private readonly SnapshotTimelineListElement _snapshotList;
        private readonly KitTextBox _fileFilterBox;
        private readonly SnapshotFileBrowserElement _fileBrowser;
        private readonly SnapshotStatusStripElement _statusStrip;
        private readonly KitSplit _split;
        private bool _disposed;

        public SnapshotTimelinePane(
            PqKitHost host,
            SnapshotRestoreService snapshotService,
            SnapshotTimelineController? controller = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            if (snapshotService == null) throw new ArgumentNullException(nameof(snapshotService));

            _resolver = new RichSurfacePaletteResolver(_host);
            _diffHost = new CodeDiffViewerHost(_host, "snapshot-compare-diff", "Snapshot compare diff");
            _controller = controller ?? new SnapshotTimelineController(snapshotService, _diffHost.Controller);

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Snapshot timeline and copy recovery");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.timeline");

            var commands = new[]
            {
                new KitCommand("timeline.refresh", "Refresh snapshots", async _ =>
                {
                    if (!string.IsNullOrWhiteSpace(_controller.RepoPath))
                    {
                        await _controller.LoadRepositoryAsync(_controller.RepoKey, _controller.RepoPath).ConfigureAwait(true);
                    }
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    CanRun = _ => !string.IsNullOrWhiteSpace(_controller.RepoPath) && !_controller.IsLoadingSnapshots,
                    Description = "Reload recent automatic snapshots for the selected repository."
                },
                new KitCommand("timeline.compare", "Compare with Current", async _ =>
                {
                    await _controller.CompareSelectedWithCurrentAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.preview",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.CanCompareWithCurrent,
                    DisabledReason = _ => "Select a snapshot and a file first.",
                    Description = "Compare the selected snapshot file against the current file on disk."
                },
                new KitCommand("timeline.restore-copy", "Restore Copy..", async _ =>
                {
                    await _controller.RestoreSelectedCopyAsync(PromptDestinationPathAsync).ConfigureAwait(true);
                })
                {
                    Glyph = "action.copy",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.CanRestoreCopy,
                    DisabledReason = _ => "Select a snapshot and a file first.",
                    Description = "Compare first, then save a safe non-overwriting copy without altering current work."
                }
            };

            _commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_commandBar, "Snapshot timeline actions");
            AutomationProperties.SetAutomationId(_commandBar, "pq.codechanges.timeline.commands");
            var barSurface = new KitBarSurface(hairlineAtTop: false) { Child = _commandBar };
            DockPanel.SetDock(barSurface, Dock.Top);
            Children.Add(barSurface);

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            _snapshotList = new SnapshotTimelineListElement(_host, _resolver, _controller);
            _fileFilterBox = new KitTextBox
            {
                Placeholder = "Filter snapshot files..",
                Margin = new Thickness(m.Gap, m.Gap / 2.0, m.Gap, m.Gap / 2.0)
            };
            AutomationProperties.SetName(_fileFilterBox, "Filter snapshot files");
            AutomationProperties.SetAutomationId(_fileFilterBox, "pq.codechanges.timeline.filter");
            _fileFilterBox.TextChanged += (_, _) => _controller.FilePathFilter = _fileFilterBox.Text ?? string.Empty;

            _fileBrowser = new SnapshotFileBrowserElement(_host, _resolver, _controller);

            var leftGrid = new Grid();
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(0.42, GridUnitType.Star) });
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(0.58, GridUnitType.Star) });
            Grid.SetRow(_snapshotList, 0);
            Grid.SetRow(_fileFilterBox, 1);
            Grid.SetRow(_fileBrowser, 2);
            leftGrid.Children.Add(_snapshotList);
            leftGrid.Children.Add(_fileFilterBox);
            leftGrid.Children.Add(_fileBrowser);

            _statusStrip = new SnapshotStatusStripElement(_host, _resolver, _controller);
            FrameworkElement diffElement = _diffHost.CreateElement();

            var rightPane = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(_statusStrip, Dock.Top);
            rightPane.Children.Add(_statusStrip);
            rightPane.Children.Add(diffElement);

            _split = new KitSplit
            {
                First = leftGrid,
                Second = rightPane,
                Ratio = 0.38,
                SecondVisible = true
            };
            Children.Add(_split);

            _diffHost.IgnoreWhitespaceChanged += OnIgnoreWhitespaceChanged;
            _controller.ComparisonLoaded += OnComparisonLoaded;
            _controller.StateChanged += OnControllerStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;
            SyncView();
        }

        public SnapshotTimelineController Controller => _controller;
        public CodeDiffViewerHost DiffViewerHost => _diffHost;

        public Task LoadRepositoryAsync(string repoKey, string repoPath, int maxSnapshots = 50, CancellationToken ct = default)
        {
            return _controller.LoadRepositoryAsync(repoKey, repoPath, maxSnapshots, ct);
        }

        private Task<string?> PromptDestinationPathAsync(SnapshotFileDiffResult comparison, string suggestedPath)
        {
            string initialDir = Path.GetDirectoryName(suggestedPath) ?? comparison.RelativePath;
            string initialFile = Path.GetFileName(suggestedPath);
            if (string.IsNullOrWhiteSpace(initialDir) || !Directory.Exists(initialDir))
            {
                initialDir = _controller.RepoPath;
            }

            var dlg = new SaveFileDialog
            {
                Title = "Restore Snapshot Copy (non-destructive)",
                InitialDirectory = initialDir,
                FileName = initialFile,
                OverwritePrompt = false,
                CheckFileExists = false,
                AddExtension = false
            };

            bool? ok = dlg.ShowDialog();
            string? chosen = ok == true ? dlg.FileName : null;
            return Task.FromResult(chosen);
        }

        private void OnIgnoreWhitespaceChanged(object? sender, bool ignore)
        {
            _ = ignore;
            if (_controller.HasComparedSelectedFile || _controller.LastComparison != null)
            {
                _ = _controller.CompareSelectedWithCurrentAsync();
            }
        }

        private void OnComparisonLoaded(object? sender, SnapshotFileDiffResult result)
        {
            RunOnUi(() =>
            {
                bool isError = !result.Succeeded;
                string notice = isError ? result.ErrorDetail : result.GuardNotice;
                _diffHost.SetGuardBanner(result.IsBinary, result.IsTruncated, notice, isError);
            });
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncView);
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
                _fileFilterBox.Margin = new Thickness(m.Gap, m.Gap / 2.0, m.Gap, m.Gap / 2.0);
                _snapshotList.InvalidateVisual();
                _fileBrowser.InvalidateVisual();
                _statusStrip.InvalidateMeasure();
                _statusStrip.InvalidateVisual();
            });
        }

        private void SyncView()
        {
            _snapshotList.InvalidateVisual();
            _fileBrowser.InvalidateVisual();
            _statusStrip.InvalidateMeasure();
            _statusStrip.InvalidateVisual();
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
            _diffHost.IgnoreWhitespaceChanged -= OnIgnoreWhitespaceChanged;
            _controller.ComparisonLoaded -= OnComparisonLoaded;
            _controller.StateChanged -= OnControllerStateChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _diffHost.Dispose();
            _resolver.Dispose();
            _controller.Dispose();
        }
    }

    internal sealed class SnapshotStatusStripElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly SnapshotTimelineController _controller;

        public SnapshotStatusStripElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            SnapshotTimelineController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Snapshot comparison status");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.timeline.status");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 400.0 : availableSize.Width;
            double height = Math.Max(28.0, m.LineHeight + (m.Gap * 2.0));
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
            string bgRole = _controller.StatusIsError ? "DangerTint" : "SurfaceSunken";
            string inkRole = _controller.StatusIsError ? "DangerInk" : "TextMuted";
            Brush? bg = _resolver.ResolveBrush(this, bgRole);
            Brush? ink = _resolver.ResolveBrush(this, inkRole);
            Pen? hairline = _resolver.CreatePen(this, "Hairline", m.BorderThickness);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));
            if (hairline != null)
            {
                dc.DrawLine(hairline, new Point(0, height - 0.5), new Point(width, height - 0.5));
            }

            string text = string.IsNullOrWhiteSpace(_controller.StatusMessage)
                ? "Select a snapshot and file to compare or save a safe copy."
                : _controller.StatusMessage;
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            var ft = new FormattedText(text, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, ink, ppd)
            {
                MaxTextWidth = Math.Max(20.0, width - (m.Gutter * 2.0)),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
            dc.DrawText(ft, new Point(m.Gutter, Math.Max(2.0, (height - ft.Height) / 2.0)));
        }
    }

    internal sealed class SnapshotTimelineListElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly SnapshotTimelineController _controller;
        private double _scrollOffset;

        public SnapshotTimelineListElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            SnapshotTimelineController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            FocusVisualStyle = null;
            AutomationProperties.SetName(this, "Recent automatic snapshots");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.timeline.snapshots");

            MouseLeftButtonDown += OnMouseDown;
            MouseWheel += (_, e) =>
            {
                _scrollOffset = Math.Max(0, _scrollOffset + (e.Delta > 0 ? -32 : 32));
                InvalidateVisual();
                e.Handled = true;
            };
            KeyDown += OnKeyDown;
            GotKeyboardFocus += (_, _) => InvalidateVisual();
            LostKeyboardFocus += (_, _) => InvalidateVisual();
        }

        private double HeaderHeight => Math.Max(24.0, _resolver.BuildMetricsSnapshot().LineHeight + 8.0);
        private double RowHeight => Math.Max(24.0, _resolver.BuildMetricsSnapshot().RowHeight);

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            double y = e.GetPosition(this).Y - HeaderHeight + _scrollOffset;
            if (y >= 0)
            {
                int idx = (int)Math.Floor(y / RowHeight);
                if (idx >= 0 && idx < _controller.Snapshots.Count)
                {
                    _ = _controller.SelectSnapshotIndexAsync(idx);
                }
            }

            e.Handled = true;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            if (_controller.Snapshots.Count == 0)
            {
                return;
            }

            int idx = Math.Max(0, _controller.SelectedSnapshotIndex);
            if (e.Key == Key.Down)
            {
                _ = _controller.SelectSnapshotIndexAsync(Math.Min(_controller.Snapshots.Count - 1, idx + 1));
                e.Handled = true;
            }
            else if (e.Key == Key.Up)
            {
                _ = _controller.SelectSnapshotIndexAsync(Math.Max(0, idx - 1));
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

            double hdrH = HeaderHeight;
            dc.DrawRectangle(band, null, new Rect(0, 0, width, hdrH));
            if (hairline != null)
            {
                dc.DrawLine(hairline, new Point(0, hdrH - 0.5), new Point(width, hdrH - 0.5));
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            var hdrFt = new FormattedText($"Snapshots ({_controller.Snapshots.Count})", _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, textPrimary, ppd);
            dc.DrawText(hdrFt, new Point(m.Gutter, Math.Max(2.0, (hdrH - hdrFt.Height) / 2.0)));

            double bodyH = Math.Max(0, height - hdrH);
            IReadOnlyList<SnapshotEntry> snaps = _controller.Snapshots;
            if (snaps.Count == 0)
            {
                string msg = _controller.IsLoadingSnapshots ? "Loading snapshots.." : "No automatic snapshots yet.";
                var emptyFt = new FormattedText(msg, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd);
                dc.DrawText(emptyFt, new Point(m.Gutter, hdrH + m.Gap));
                return;
            }

            double rowH = RowHeight;
            double totalH = snaps.Count * rowH;
            _scrollOffset = Math.Clamp(_scrollOffset, 0, Math.Max(0, totalH - bodyH));

            int first = Math.Max(0, (int)Math.Floor(_scrollOffset / rowH));
            int last = Math.Min(snaps.Count, first + (int)Math.Ceiling(bodyH / rowH) + 2);
            for (int i = first; i < last; i++)
            {
                double y = hdrH + (i * rowH) - _scrollOffset;
                if (y + rowH < hdrH || y > height)
                {
                    continue;
                }

                bool selected = i == _controller.SelectedSnapshotIndex;
                if (selected)
                {
                    dc.DrawRectangle(selBg, null, new Rect(0, y, width, rowH));
                }

                var ft = new FormattedText(snaps[i].DisplaySummary, _host.UiCulture, FlowDirection.LeftToRight, selected ? bold : body, m.SmallTextSize, textPrimary, ppd)
                {
                    MaxTextWidth = Math.Max(20.0, width - (m.Gutter * 2.0)),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis
                };
                dc.DrawText(ft, new Point(m.Gutter, y + ((rowH - ft.Height) / 2.0)));
            }

            if (IsKeyboardFocused && focusPen != null)
            {
                dc.DrawRectangle(null, focusPen, new Rect(1, 1, width - 2, height - 2));
            }
        }
    }

    internal sealed class SnapshotFileBrowserElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly SnapshotTimelineController _controller;
        private double _scrollOffset;

        public SnapshotFileBrowserElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            SnapshotTimelineController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            FocusVisualStyle = null;
            AutomationProperties.SetName(this, "Snapshot file browser");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.timeline.files");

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

        private double RowHeight => Math.Max(22.0, _resolver.BuildMetricsSnapshot().RowHeight);

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            double y = e.GetPosition(this).Y + _scrollOffset;
            int idx = (int)Math.Floor(y / RowHeight);
            if (idx >= 0 && idx < _controller.FilteredFiles.Count)
            {
                _controller.SelectFileIndex(idx);
                if (e.ClickCount >= 2)
                {
                    _ = _controller.CompareSelectedWithCurrentAsync();
                }
            }

            e.Handled = true;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            if (_controller.FilteredFiles.Count == 0)
            {
                return;
            }

            int idx = Math.Max(0, _controller.SelectedFileIndex);
            if (e.Key == Key.Down)
            {
                _controller.SelectFileIndex(Math.Min(_controller.FilteredFiles.Count - 1, idx + 1));
                e.Handled = true;
            }
            else if (e.Key == Key.Up)
            {
                _controller.SelectFileIndex(Math.Max(0, idx - 1));
                e.Handled = true;
            }
            else if (e.Key == Key.Enter && _controller.CanCompareWithCurrent)
            {
                _ = _controller.CompareSelectedWithCurrentAsync();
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
            Brush? selBg = _resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Pen? focusPen = _resolver.CreatePen(this, "AccentRing", 1.5);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

            IReadOnlyList<string> files = _controller.FilteredFiles;
            if (files.Count == 0)
            {
                string msg = _controller.IsLoadingFiles
                    ? "Loading snapshot files.."
                    : (_controller.SelectedSnapshot == null ? "Select a snapshot above." : "No files match the current filter.");
                var emptyFt = new FormattedText(msg, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd);
                dc.DrawText(emptyFt, new Point(m.Gutter, m.Gap));
                return;
            }

            double rowH = RowHeight;
            double totalH = files.Count * rowH;
            _scrollOffset = Math.Clamp(_scrollOffset, 0, Math.Max(0, totalH - height));

            int first = Math.Max(0, (int)Math.Floor(_scrollOffset / rowH));
            int last = Math.Min(files.Count, first + (int)Math.Ceiling(height / rowH) + 2);
            for (int i = first; i < last; i++)
            {
                double y = (i * rowH) - _scrollOffset;
                bool selected = i == _controller.SelectedFileIndex;
                if (selected)
                {
                    dc.DrawRectangle(selBg, null, new Rect(0, y, width, rowH));
                }

                var ft = new FormattedText(files[i], _host.UiCulture, FlowDirection.LeftToRight, selected ? bold : body, m.SmallTextSize, textPrimary, ppd)
                {
                    MaxTextWidth = Math.Max(20.0, width - (m.Gutter * 2.0)),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis
                };
                dc.DrawText(ft, new Point(m.Gutter, y + ((rowH - ft.Height) / 2.0)));
            }

            if (IsKeyboardFocused && focusPen != null)
            {
                dc.DrawRectangle(null, focusPen, new Rect(1, 1, width - 2, height - 2));
            }
        }
    }
#endif
}
