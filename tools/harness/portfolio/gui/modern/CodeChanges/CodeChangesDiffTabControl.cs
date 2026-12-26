#nullable enable
using System;
using System.Globalization;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Surfaces;
#if !PQSHELL_CODECHANGES_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.CodeChanges
{
    public sealed class DiffFileHeaderState
    {
        public static readonly DiffFileHeaderState Empty = new DiffFileHeaderState(
            hasFile: false,
            repoKey: string.Empty,
            relativePath: string.Empty,
            originalPath: null,
            kind: FileChangeKind.Modified,
            statusBadge: string.Empty,
            statusLabel: string.Empty,
            tone: CodeChangesThemeAdapter.ForRepoState(RepoWorkingTreeState.Clean),
            sizeBytes: 0,
            formattedSize: string.Empty,
            addedLines: 0,
            removedLines: 0,
            isBinary: false,
            isTruncated: false,
            guardNotice: string.Empty,
            errorDetail: string.Empty,
            isLoading: false);

        public DiffFileHeaderState(
            bool hasFile,
            string repoKey,
            string relativePath,
            string? originalPath,
            FileChangeKind kind,
            string statusBadge,
            string statusLabel,
            CodeChangesTone tone,
            long sizeBytes,
            string formattedSize,
            int addedLines,
            int removedLines,
            bool isBinary,
            bool isTruncated,
            string guardNotice,
            string errorDetail,
            bool isLoading)
        {
            HasFile = hasFile;
            RepoKey = repoKey ?? string.Empty;
            RelativePath = relativePath ?? string.Empty;
            OriginalPath = originalPath;
            Kind = kind;
            StatusBadge = statusBadge ?? string.Empty;
            StatusLabel = statusLabel ?? string.Empty;
            Tone = tone;
            SizeBytes = Math.Max(0, sizeBytes);
            FormattedSize = formattedSize ?? string.Empty;
            AddedLines = Math.Max(0, addedLines);
            RemovedLines = Math.Max(0, removedLines);
            LineStatsText = string.Format(CultureInfo.InvariantCulture, "+{0} / -{1}", AddedLines, RemovedLines);
            IsBinary = isBinary;
            IsTruncated = isTruncated;
            GuardNotice = guardNotice ?? string.Empty;
            ErrorDetail = errorDetail ?? string.Empty;
            IsLoading = isLoading;
        }

        public bool HasFile { get; }
        public string RepoKey { get; }
        public string RelativePath { get; }
        public string? OriginalPath { get; }
        public FileChangeKind Kind { get; }
        public string StatusBadge { get; }
        public string StatusLabel { get; }
        public CodeChangesTone Tone { get; }
        public long SizeBytes { get; }
        public string FormattedSize { get; }
        public int AddedLines { get; }
        public int RemovedLines { get; }
        public string LineStatsText { get; }
        public bool IsBinary { get; }
        public bool IsTruncated { get; }
        public string GuardNotice { get; }
        public string ErrorDetail { get; }
        public bool IsLoading { get; }
    }

    public sealed class CommitChangesRequestEventArgs : EventArgs
    {
        public CommitChangesRequestEventArgs(string? repoKey, RepoChangeSummary? repoSummary)
        {
            RepoKey = repoKey;
            RepoSummary = repoSummary;
        }

        public string? RepoKey { get; }
        public RepoChangeSummary? RepoSummary { get; }
    }

    /// <summary>
    /// Pure-.NET controller pairing <see cref="ProjectChangesTreeController"/> with
    /// <see cref="CodeDiffSurfaceController"/>, file header metadata, stale-load suppression,
    /// whitespace-ignore reload, and an opt-in commit hook (never commits directly).
    /// </summary>
    public sealed class CodeChangesDiffTabController : IDisposable
    {
        private readonly CodeChangesCoordinator _coordinator;
        private readonly ProjectChangesTreeController _tree;
        private readonly bool _ownsTree;
        private readonly CodeDiffSurfaceController _diffController;
        private Func<string?, RepoChangeSummary?, Task>? _commitHandler;
        private DiffFileHeaderState _fileHeader = DiffFileHeaderState.Empty;
        private Task<FileDiffPayload?>? _pendingLoadTask;
        private int _diffLoadSequence;
        private bool _isBusy;
        private bool _disposed;

        public CodeChangesDiffTabController(
            CodeChangesCoordinator coordinator,
            CodeDiffSurfaceController? diffController = null,
            Func<string?, RepoChangeSummary?, Task>? commitHandler = null,
            ProjectChangesTreeController? treeController = null)
        {
            _coordinator = coordinator ?? throw new ArgumentNullException(nameof(coordinator));
            _diffController = diffController ?? new CodeDiffSurfaceController("code-changes-diff", "Code changes diff");
            _commitHandler = commitHandler;
            if (treeController != null)
            {
                _tree = treeController;
                _ownsTree = false;
            }
            else
            {
                _tree = new ProjectChangesTreeController(_coordinator, _coordinator);
                _ownsTree = true;
            }

            _tree.FileSelected += OnTreeFileSelected;
            _tree.StateChanged += OnTreeStateChanged;
        }

        public event EventHandler? StateChanged;
        public event EventHandler? FileHeaderChanged;
        public event EventHandler<FileDiffPayload>? DiffPayloadLoaded;
        public event EventHandler<CommitChangesRequestEventArgs>? CommitChangesRequested;

        public ProjectChangesTreeController Tree => _tree;
        public CodeDiffSurfaceController DiffController => _diffController;
        public DiffFileHeaderState FileHeader => _fileHeader;
        public Task<FileDiffPayload?>? PendingLoadTask => _pendingLoadTask;
        public bool AutoLoadOnSelect { get; set; } = true;
        public bool IsBusy => _isBusy;
        public bool HasCommitHandler => _commitHandler != null;

        public bool CanCommitChanges
        {
            get
            {
                if (_commitHandler == null || _isBusy)
                {
                    return false;
                }

                string? repoKey = _tree.SelectedRepoKey ?? _coordinator.SelectedRepoKey;
                if (string.IsNullOrWhiteSpace(repoKey))
                {
                    return false;
                }

                RepoChangeSummary? summary = _coordinator.GetRepoSummary(repoKey);
                return summary != null && summary.State == RepoWorkingTreeState.Dirty && summary.TotalCount > 0;
            }
        }

        public void SetCommitHandler(Func<string?, RepoChangeSummary?, Task>? handler)
        {
            _commitHandler = handler;
            RaiseStateChanged();
        }

        public async Task<FileDiffPayload?> LoadSelectedFileDiffAsync(CancellationToken ct = default)
        {
            string? repoKey = _tree.SelectedRepoKey;
            ChangedFileEntry? file = _tree.SelectedFile;
            if (string.IsNullOrWhiteSpace(repoKey) || file == null)
            {
                Interlocked.Increment(ref _diffLoadSequence);
                _diffController.LoadUnifiedDiff(string.Empty, null);
                _diffController.SetGuardState(isBinary: false, isTruncated: false, notice: string.Empty);
                SetFileHeader(DiffFileHeaderState.Empty);
                return null;
            }

            int seq = Interlocked.Increment(ref _diffLoadSequence);
            CodeChangesTone tone = CodeChangesThemeAdapter.ForFileChange(file.Kind);
            SetFileHeader(new DiffFileHeaderState(
                hasFile: true,
                repoKey: repoKey,
                relativePath: file.RelativePath,
                originalPath: file.OriginalPath,
                kind: file.Kind,
                statusBadge: file.Badge,
                statusLabel: ChangedFileEntry.KindLabel(file.Kind),
                tone: tone,
                sizeBytes: file.SizeBytes,
                formattedSize: CodeChangesThemeAdapter.FormatByteSize(file.SizeBytes),
                addedLines: 0,
                removedLines: 0,
                isBinary: file.IsBinary,
                isTruncated: false,
                guardNotice: string.Empty,
                errorDetail: string.Empty,
                isLoading: true));

            _isBusy = true;
            RaiseStateChanged();
            try
            {
                FileDiffPayload payload = await _coordinator.LoadFileDiffAsync(
                    repoKey,
                    file.RelativePath,
                    _diffController.IgnoreWhitespace,
                    ct).ConfigureAwait(false);

                if (seq != Volatile.Read(ref _diffLoadSequence))
                {
                    return payload;
                }

                ApplyPayloadToController(payload);
                long size = payload.OriginalByteCount > 0 ? payload.OriginalByteCount : file.SizeBytes;
                SetFileHeader(new DiffFileHeaderState(
                    hasFile: true,
                    repoKey: repoKey,
                    relativePath: file.RelativePath,
                    originalPath: file.OriginalPath,
                    kind: file.Kind,
                    statusBadge: file.Badge,
                    statusLabel: ChangedFileEntry.KindLabel(file.Kind),
                    tone: tone,
                    sizeBytes: size,
                    formattedSize: CodeChangesThemeAdapter.FormatByteSize(size),
                    addedLines: _diffController.AddedCount,
                    removedLines: _diffController.RemovedCount,
                    isBinary: payload.IsBinary,
                    isTruncated: payload.IsTruncated,
                    guardNotice: payload.GuardNotice,
                    errorDetail: payload.ErrorDetail,
                    isLoading: false));

                DiffPayloadLoaded?.Invoke(this, payload);
                return payload;
            }
            finally
            {
                if (seq == Volatile.Read(ref _diffLoadSequence))
                {
                    _isBusy = false;
                    RaiseStateChanged();
                }
            }
        }

        public async Task<FileDiffPayload?> SetIgnoreWhitespaceAsync(bool ignore, CancellationToken ct = default)
        {
            _diffController.IgnoreWhitespace = ignore;
            RaiseStateChanged();
            if (_tree.SelectedFile != null && !string.IsNullOrWhiteSpace(_tree.SelectedRepoKey))
            {
                return await LoadSelectedFileDiffAsync(ct).ConfigureAwait(false);
            }

            return null;
        }

        public async Task<CodeChangesSnapshot?> RefreshAsync(CancellationToken ct = default)
        {
            CodeChangesSnapshot? snap = await _tree.RefreshActiveAsync(ct).ConfigureAwait(false);
            if (_tree.SelectedFile != null && !string.IsNullOrWhiteSpace(_tree.SelectedRepoKey))
            {
                _ = await LoadSelectedFileDiffAsync(ct).ConfigureAwait(false);
            }
            else if (_fileHeader.HasFile)
            {
                _ = await LoadSelectedFileDiffAsync(ct).ConfigureAwait(false);
            }

            return snap;
        }

        public Task<CodeChangesSnapshot?> ScanAllAsync(CancellationToken ct = default)
        {
            return _tree.ScanAllReposAsync(ct);
        }

        public async Task<bool> TriggerCommitChangesAsync()
        {
            string? repoKey = _tree.SelectedRepoKey ?? _coordinator.SelectedRepoKey;
            RepoChangeSummary? summary = !string.IsNullOrWhiteSpace(repoKey)
                ? _coordinator.GetRepoSummary(repoKey)
                : null;
            CommitChangesRequested?.Invoke(this, new CommitChangesRequestEventArgs(repoKey, summary));
            if (_commitHandler == null)
            {
                return false;
            }

            await _commitHandler(repoKey, summary).ConfigureAwait(false);
            return true;
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _tree.FileSelected -= OnTreeFileSelected;
            _tree.StateChanged -= OnTreeStateChanged;
            if (_ownsTree)
            {
                _tree.Dispose();
            }
        }

        private void ApplyPayloadToController(FileDiffPayload payload)
        {
            if (!string.IsNullOrWhiteSpace(payload.ErrorDetail))
            {
                _diffController.LoadUnifiedDiff(string.Empty, payload.LanguageHint);
                _diffController.SetGuardState(isBinary: false, isTruncated: false, payload.ErrorDetail);
                return;
            }

            if (payload.IsBinary)
            {
                _diffController.LoadUnifiedDiff(string.Empty, payload.LanguageHint);
                string notice = string.IsNullOrWhiteSpace(payload.GuardNotice)
                    ? "Binary file - text diff preview skipped."
                    : payload.GuardNotice;
                _diffController.SetGuardState(isBinary: true, isTruncated: false, notice);
                return;
            }

            _diffController.LoadUnifiedDiff(payload.UnifiedDiff, payload.LanguageHint);
            _diffController.SetGuardState(isBinary: false, isTruncated: payload.IsTruncated, payload.GuardNotice);
        }

        private void OnTreeFileSelected(object? sender, ChangedFileSelectionEventArgs e)
        {
            if (AutoLoadOnSelect)
            {
                _pendingLoadTask = LoadSelectedFileDiffAsync();
            }
        }

        private void OnTreeStateChanged(object? sender, EventArgs e)
        {
            RaiseStateChanged();
        }

        private void SetFileHeader(DiffFileHeaderState next)
        {
            _fileHeader = next;
            FileHeaderChanged?.Invoke(this, EventArgs.Empty);
        }

        private void RaiseStateChanged()
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }
    }

#if !PQSHELL_CODECHANGES_CORE_ONLY
    /// <summary>
    /// Split-pane Code Changes diff tab pairing <see cref="ProjectChangesTreeControl"/> with the
    /// enhanced <see cref="CodeDiffViewerHost"/>, file header strip, and Refresh / Scan all /
    /// Commit changes.. actions. Zero hardcoded hex, zero raw WPF control instantiations.
    /// </summary>
    public sealed class CodeChangesDiffTabControl : DockPanel, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ProjectChangesTreeControl _treeControl;
        private readonly CodeDiffViewerHost _diffHost;
        private readonly CodeChangesDiffTabController _controller;
        private readonly KitCommandBar _actionBar;
        private readonly DiffFileHeaderStripElement _headerStrip;
        private readonly KitSplit _split;
        private bool _disposed;

        public CodeChangesDiffTabControl(
            PqKitHost host,
            CodeChangesCoordinator coordinator,
            Func<string?, RepoChangeSummary?, Task>? commitHandler = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            if (coordinator == null)
            {
                throw new ArgumentNullException(nameof(coordinator));
            }

            _resolver = new RichSurfacePaletteResolver(_host);
            _diffHost = new CodeDiffViewerHost(_host, "code-changes-diff", "Code changes diff");
            _treeControl = new ProjectChangesTreeControl(_host, coordinator);
            _controller = new CodeChangesDiffTabController(coordinator, _diffHost.Controller, commitHandler, _treeControl.Controller);

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Code changes diff tab");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.tab");

            var actions = new[]
            {
                new KitCommand("changes.tab.refresh", "Refresh", async ctx =>
                {
                    _ = await _controller.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    CanRun = _ => !_controller.Tree.IsRefreshing && !_controller.Tree.IsScanningAll,
                    Description = "Refresh active and selected repositories and reload the current diff."
                },
                new KitCommand("changes.tab.scan-all", "Scan all", async ctx =>
                {
                    _ = await _controller.ScanAllAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "nav.search",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _controller.Tree.IsScanningAll ? "Scanning.." : "Scan all",
                    CanRun = _ => !_controller.Tree.IsScanningAll,
                    Description = "Scan all registered repositories on demand."
                },
                new KitCommand("changes.tab.commit", "Commit changes..", async ctx =>
                {
                    _ = await _controller.TriggerCommitChangesAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.edit",
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.CanCommitChanges,
                    DisabledReason = _ => !_controller.HasCommitHandler
                        ? "Commit dialog is not attached."
                        : "Select a repository with uncommitted changes first.",
                    Description = "Open the opt-in guarded commit dialog for the selected repository."
                }
            };

            _actionBar = new KitCommandBar(actions, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_actionBar, "Code changes actions");
            AutomationProperties.SetAutomationId(_actionBar, "pq.codechanges.tab.actions");
            var actionSurface = new KitBarSurface(hairlineAtTop: false) { Child = _actionBar };

            _headerStrip = new DiffFileHeaderStripElement(_host, _resolver, _controller);
            FrameworkElement diffElement = _diffHost.CreateElement();

            var rightPane = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(actionSurface, Dock.Top);
            DockPanel.SetDock(_headerStrip, Dock.Top);
            rightPane.Children.Add(actionSurface);
            rightPane.Children.Add(_headerStrip);
            rightPane.Children.Add(diffElement);

            _split = new KitSplit
            {
                First = _treeControl,
                Second = rightPane,
                Ratio = 0.34,
                SecondVisible = true
            };
            Children.Add(_split);

            _diffHost.IgnoreWhitespaceChanged += OnIgnoreWhitespaceChanged;
            _controller.DiffPayloadLoaded += OnDiffPayloadLoaded;
            _controller.FileHeaderChanged += OnFileHeaderChanged;
            _controller.StateChanged += OnControllerStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;
        }

        public CodeChangesDiffTabController Controller => _controller;
        public ProjectChangesTreeControl TreeControl => _treeControl;
        public CodeDiffViewerHost DiffViewerHost => _diffHost;

        public void SetCommitHandler(Func<string?, RepoChangeSummary?, Task>? handler)
        {
            _controller.SetCommitHandler(handler);
        }

        private void OnIgnoreWhitespaceChanged(object? sender, bool ignore)
        {
            _ = _controller.SetIgnoreWhitespaceAsync(ignore);
        }

        private void OnDiffPayloadLoaded(object? sender, FileDiffPayload payload)
        {
            RunOnUi(() =>
            {
                bool isError = !string.IsNullOrWhiteSpace(payload.ErrorDetail);
                string notice = isError ? payload.ErrorDetail : payload.GuardNotice;
                _diffHost.SetGuardBanner(payload.IsBinary, payload.IsTruncated, notice, isError);
                _headerStrip.InvalidateVisual();
                _actionBar.Refresh();
            });
        }

        private void OnFileHeaderChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                _headerStrip.InvalidateVisual();
                _actionBar.Refresh();
            });
        }

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(() => _actionBar.Refresh());
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            RunOnUi(() =>
            {
                _headerStrip.InvalidateMeasure();
                _headerStrip.InvalidateVisual();
            });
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
            _controller.DiffPayloadLoaded -= OnDiffPayloadLoaded;
            _controller.FileHeaderChanged -= OnFileHeaderChanged;
            _controller.StateChanged -= OnControllerStateChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _controller.Dispose();
            _treeControl.Dispose();
            _diffHost.Dispose();
            _resolver.Dispose();
        }
    }

    internal sealed class DiffFileHeaderStripElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly CodeChangesDiffTabController _controller;

        public DiffFileHeaderStripElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            CodeChangesDiffTabController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Selected file diff header");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.tab.file-header");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 480.0 : availableSize.Width;
            double height = Math.Max(30.0, m.LineHeight + m.Gap * 2.5);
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
            Brush? bg = _resolver.ResolveBrush(this, "SurfaceSunken");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = _resolver.ResolveBrush(this, "TextMuted");
            Brush? addedInk = _resolver.ResolveBrush(this, "SuccessInk");
            Brush? removedInk = _resolver.ResolveBrush(this, "DangerInk");
            Pen? hairline = _resolver.CreatePen(this, "Hairline", m.BorderThickness);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));
            if (hairline != null)
            {
                dc.DrawLine(hairline, new Point(0, height - 0.5), new Point(width, height - 0.5));
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

            DiffFileHeaderState header = _controller.FileHeader;
            if (!header.HasFile)
            {
                var emptyFt = new FormattedText("Select a changed file to inspect its diff.", _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd);
                dc.DrawText(emptyFt, new Point(m.Gutter, Math.Max(2.0, (height - emptyFt.Height) / 2.0)));
                return;
            }

            double rightX = width - m.Gutter;
            string removedText = string.Format(CultureInfo.InvariantCulture, "-{0}", header.RemovedLines);
            var remFt = new FormattedText(removedText, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, removedInk, ppd);
            rightX = Math.Max(m.Gutter, rightX - remFt.Width);
            dc.DrawText(remFt, new Point(rightX, Math.Max(2.0, (height - remFt.Height) / 2.0)));
            rightX -= m.Gap;

            var slashFt = new FormattedText("/", _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd);
            rightX = Math.Max(m.Gutter, rightX - slashFt.Width);
            dc.DrawText(slashFt, new Point(rightX, Math.Max(2.0, (height - slashFt.Height) / 2.0)));
            rightX -= m.Gap;

            string addedText = string.Format(CultureInfo.InvariantCulture, "+{0}", header.AddedLines);
            var addFt = new FormattedText(addedText, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, addedInk, ppd);
            rightX = Math.Max(m.Gutter, rightX - addFt.Width);
            dc.DrawText(addFt, new Point(rightX, Math.Max(2.0, (height - addFt.Height) / 2.0)));
            rightX -= m.Gutter;

            if (!string.IsNullOrEmpty(header.FormattedSize))
            {
                var sizeFt = new FormattedText(header.FormattedSize, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd);
                if (rightX - sizeFt.Width > 120.0)
                {
                    rightX -= sizeFt.Width;
                    dc.DrawText(sizeFt, new Point(rightX, Math.Max(2.0, (height - sizeFt.Height) / 2.0)));
                    rightX -= m.Gutter;
                }
            }

            double x = m.Gutter;
            Brush? badgeInk = _resolver.ResolveBrush(this, header.Tone.InkRole);
            string badgeText = $"[{header.StatusBadge}] {header.StatusLabel}";
            var badgeFt = new FormattedText(badgeText, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, badgeInk, ppd);
            dc.DrawText(badgeFt, new Point(x, Math.Max(2.0, (height - badgeFt.Height) / 2.0)));
            x += badgeFt.Width + m.Gutter;

            string pathText = !string.IsNullOrWhiteSpace(header.OriginalPath)
                ? $"{header.OriginalPath} -> {header.RelativePath}"
                : header.RelativePath;
            if (header.IsLoading)
            {
                pathText += "  (loading..)";
            }

            var pathFt = new FormattedText(pathText, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, textPrimary, ppd)
            {
                MaxTextWidth = Math.Max(20.0, rightX - x),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
            dc.DrawText(pathFt, new Point(x, Math.Max(2.0, (height - pathFt.Height) / 2.0)));
        }
    }
#endif
}
