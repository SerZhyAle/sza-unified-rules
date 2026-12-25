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
using Sza.UiKit.Shell;
#endif

namespace PQShell.Modern.CodeChanges
{
    public sealed class CommitFileSelectionItem
    {
        public CommitFileSelectionItem(ChangedFileEntry file, bool isSelected)
        {
            File = file ?? throw new ArgumentNullException(nameof(file));
            RelativePath = file.RelativePath;
            Badge = file.Badge;
            StatusLabel = ChangedFileEntry.KindLabel(file.Kind);
            Tone = CodeChangesThemeAdapter.ForFileChange(file.Kind);
            IsSelected = isSelected;
            MetaFlags = ProjectChangesTreeController.FormatFileMetaFlags(file);
        }

        public ChangedFileEntry File { get; }
        public string RelativePath { get; }
        public string Badge { get; }
        public string StatusLabel { get; }
        public CodeChangesTone Tone { get; }
        public bool IsSelected { get; }
        public string MetaFlags { get; }
    }

    /// <summary>
    /// Pure-.NET controller for the strictly opt-in local commit helper. Enforces explicit file
    /// selection, non-empty commit message, and local-only checked-out branch execution.
    /// </summary>
    public sealed class GuardedCommitDialogController
    {
        public const string LocalOnlyNoticeTitle = "Local commit only";
        public const string LocalOnlyNoticeText =
            "Commits only the checked files to the checked-out branch on this machine. Never pushes, never updates history, never amends, and never bypasses git hooks.";

        private readonly GuardedCommitService _commitService;
        private readonly List<CommitFileSelectionItem> _items = new List<CommitFileSelectionItem>();

        private string _repoKey = string.Empty;
        private string _repoPath = string.Empty;
        private string _branchName = string.Empty;
        private string _commitMessage = string.Empty;
        private bool _isSubmitting;
        private GuardedCommitResult? _lastResult;
        private string _feedbackMessage = string.Empty;
        private bool _feedbackIsError;

        public GuardedCommitDialogController(GuardedCommitService commitService)
        {
            _commitService = commitService ?? throw new ArgumentNullException(nameof(commitService));
        }

        public event EventHandler? StateChanged;
        public event EventHandler<GuardedCommitResult>? CommitCompleted;

        public string RepoKey => _repoKey;
        public string RepoPath => _repoPath;
        public string BranchName => _branchName;
        public IReadOnlyList<CommitFileSelectionItem> Items => _items;
        public int SelectedCount => _items.Count(i => i.IsSelected);
        public int TotalCount => _items.Count;
        public bool IsSubmitting => _isSubmitting;
        public GuardedCommitResult? LastResult => _lastResult;
        public string FeedbackMessage => _feedbackMessage;
        public bool FeedbackIsError => _feedbackIsError;
        public bool HasFeedback => !string.IsNullOrWhiteSpace(_feedbackMessage);

        public string SelectionSummaryText => string.Format(
            CultureInfo.InvariantCulture,
            "{0} of {1} file(s) selected",
            SelectedCount,
            TotalCount);

        public string CommitMessage
        {
            get => _commitMessage;
            set
            {
                string next = value ?? string.Empty;
                if (!string.Equals(_commitMessage, next, StringComparison.Ordinal))
                {
                    _commitMessage = next;
                    RaiseStateChanged();
                }
            }
        }

        public string ValidationMessage
        {
            get
            {
                if (_isSubmitting)
                {
                    return "Creating local commit..";
                }

                if (string.IsNullOrWhiteSpace(_repoPath))
                {
                    return "No repository is loaded.";
                }

                if (TotalCount == 0 || SelectedCount == 0)
                {
                    return "Select at least one changed file to commit.";
                }

                if (string.IsNullOrWhiteSpace(_commitMessage))
                {
                    return "Enter a commit message before committing.";
                }

                return string.Empty;
            }
        }

        public bool CanSubmit =>
            !_isSubmitting &&
            !string.IsNullOrWhiteSpace(_repoPath) &&
            SelectedCount > 0 &&
            !string.IsNullOrWhiteSpace(_commitMessage);

        public void LoadRepository(RepoChangeSummary summary, string? branchName = null, bool selectAllByDefault = true)
        {
            if (summary == null)
            {
                throw new ArgumentNullException(nameof(summary));
            }

            _repoKey = summary.RepoKey;
            _repoPath = summary.RepoPath;
            _branchName = (branchName ?? string.Empty).Trim();
            _commitMessage = string.Empty;
            _lastResult = null;
            _feedbackMessage = string.Empty;
            _feedbackIsError = false;
            _items.Clear();

            for (int i = 0; i < summary.Files.Count; i++)
            {
                _items.Add(new CommitFileSelectionItem(summary.Files[i], selectAllByDefault));
            }

            RaiseStateChanged();
        }

        public bool ToggleFile(int index)
        {
            if (index < 0 || index >= _items.Count)
            {
                return false;
            }

            CommitFileSelectionItem cur = _items[index];
            _items[index] = new CommitFileSelectionItem(cur.File, !cur.IsSelected);
            RaiseStateChanged();
            return true;
        }

        public bool SetFileSelected(string relativePath, bool selected)
        {
            if (string.IsNullOrWhiteSpace(relativePath))
            {
                return false;
            }

            string normalized = ChangedFileEntry.NormalizeRelativePath(relativePath);
            int idx = _items.FindIndex(i => string.Equals(i.RelativePath, normalized, StringComparison.OrdinalIgnoreCase));
            if (idx < 0)
            {
                return false;
            }

            CommitFileSelectionItem cur = _items[idx];
            if (cur.IsSelected == selected)
            {
                return true;
            }

            _items[idx] = new CommitFileSelectionItem(cur.File, selected);
            RaiseStateChanged();
            return true;
        }

        public void SelectAll()
        {
            for (int i = 0; i < _items.Count; i++)
            {
                if (!_items[i].IsSelected)
                {
                    _items[i] = new CommitFileSelectionItem(_items[i].File, true);
                }
            }

            RaiseStateChanged();
        }

        public void SelectNone()
        {
            for (int i = 0; i < _items.Count; i++)
            {
                if (_items[i].IsSelected)
                {
                    _items[i] = new CommitFileSelectionItem(_items[i].File, false);
                }
            }

            RaiseStateChanged();
        }

        public IReadOnlyList<string> GetSelectedPaths()
        {
            return _items
                .Where(i => i.IsSelected)
                .Select(i => i.RelativePath)
                .ToArray();
        }

        public async Task<GuardedCommitResult> SubmitCommitAsync(CancellationToken ct = default)
        {
            IReadOnlyList<string> selectedPaths = GetSelectedPaths();
            if (!CanSubmit)
            {
                string validation = string.IsNullOrWhiteSpace(ValidationMessage)
                    ? "Select files and enter a commit message first."
                    : ValidationMessage;
                var rejected = new GuardedCommitResult(
                    succeeded: false,
                    _repoKey,
                    _repoPath,
                    _branchName,
                    commitHash: string.Empty,
                    selectedPaths,
                    exitCode: -1,
                    output: string.Empty,
                    validation,
                    DateTimeOffset.UtcNow);
                _lastResult = rejected;
                _feedbackMessage = validation;
                _feedbackIsError = true;
                RaiseStateChanged();
                return rejected;
            }

            _isSubmitting = true;
            _feedbackMessage = "Creating local commit on the checked-out branch..";
            _feedbackIsError = false;
            RaiseStateChanged();
            try
            {
                var request = new GuardedCommitRequest
                {
                    RepoKey = _repoKey,
                    RepoPath = _repoPath,
                    CommitMessage = _commitMessage.Trim(),
                    RelativePaths = selectedPaths,
                    ExplicitUserOptIn = true
                };

                GuardedCommitResult result = await _commitService.CommitInspectedFilesAsync(request, ct).ConfigureAwait(false);
                _lastResult = result;
                if (!string.IsNullOrWhiteSpace(result.BranchName))
                {
                    _branchName = result.BranchName;
                }

                if (result.Succeeded)
                {
                    string hashLabel = string.IsNullOrWhiteSpace(result.CommitHash) ? "local" : result.CommitHash;
                    _feedbackMessage = string.Format(
                        CultureInfo.InvariantCulture,
                        "Committed {0} file(s) to branch '{1}' ({2}). Local only - nothing was pushed.",
                        result.CommittedPaths.Count,
                        string.IsNullOrWhiteSpace(_branchName) ? "HEAD" : _branchName,
                        hashLabel);
                    _feedbackIsError = false;
                }
                else
                {
                    _feedbackMessage = string.IsNullOrWhiteSpace(result.ErrorDetail)
                        ? "Local commit failed."
                        : result.ErrorDetail;
                    _feedbackIsError = true;
                }

                CommitCompleted?.Invoke(this, result);
                return result;
            }
            finally
            {
                _isSubmitting = false;
                RaiseStateChanged();
            }
        }

        private void RaiseStateChanged()
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }
    }

#if !PQSHELL_CODECHANGES_CORE_ONLY
    /// <summary>
    /// Strictly opt-in <c>KitWindow</c> local commit helper hosted via <see cref="KitApp.OpenWindow"/>
    /// (does not subclass <c>KitWindow</c> or <c>Window</c>). Displays inspectable file checkboxes,
    /// message input with validation, local-only notice, and inline result feedback.
    /// </summary>
    public sealed class GuardedCommitDialog : IDisposable
    {
        public const string WindowId = "pqshell-guarded-commit";
        public const string HelpSurfaceId = "module.code-changes";
        public const int DefaultWidth = 680;
        public const int DefaultHeight = 560;
        public const int MinWidth = 520;
        public const int MinHeight = 420;

        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly GuardedCommitDialogController _controller;
        private KitWindow? _window;
        private bool _disposed;

        public GuardedCommitDialog(
            PqKitHost host,
            GuardedCommitService commitService,
            GuardedCommitDialogController? controller = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            if (commitService == null) throw new ArgumentNullException(nameof(commitService));

            _resolver = new RichSurfacePaletteResolver(_host);
            _controller = controller ?? new GuardedCommitDialogController(commitService);
        }

        public GuardedCommitDialogController Controller => _controller;
        public KitWindow? Window => _window;

        public WindowSpec CreateWindowSpec()
        {
            return new WindowSpec(
                WindowId,
                () => string.IsNullOrWhiteSpace(_controller.RepoKey)
                    ? "Local Commit Helper"
                    : $"Local Commit - {_controller.RepoKey}",
                () => NavTree.Single(new PageNode(
                    WindowId,
                    "Local Commit Helper",
                    "action.edit")
                {
                    IdentityInk = "pq.shell",
                    Purpose = "Opt-in local commit for explicitly inspected files on the checked-out branch.",
                    HelpId = HelpSurfaceId,
                    Content = BuildPage
                }))
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                CloseOnEscape = true,
                DefaultWidth = DefaultWidth,
                DefaultHeight = DefaultHeight,
                MinWidth = MinWidth,
                MinHeight = MinHeight,
                PlacementKey = WindowId,
                ContextKey = WindowId,
                HelpSurface = HelpSurfaceId,
                Searchable = false,
                FirstPage = WindowId
            };
        }

        public KitWindow ShowOrActivate(RepoChangeSummary summary, string? branchName = null, IntPtr ownerHandle = default)
        {
            _controller.LoadRepository(summary, branchName);
            if (_window != null)
            {
                if (_window.WindowState == WindowState.Minimized)
                {
                    _window.WindowState = WindowState.Normal;
                }

                _window.Activate();
                return _window;
            }

            if (KitApp.Host == null)
            {
                var catalog = new KitCatalog("pqshell-guarded-commit-host", new[] { CreateWindowSpec() }, Array.Empty<DialogScene>());
                KitApp.Ensure(_host, catalog);
            }

            WindowSpec spec = CreateWindowSpec();
            _window = KitApp.OpenWindow(spec, ownerHandle);
            _window.Closed += (_, _) => _window = null;
            return _window;
        }

        public void CloseWindow()
        {
            if (_window == null)
            {
                return;
            }

            try
            {
                _window.Close();
            }
            catch
            {
                // Ignore already-closing window during shutdown.
            }

            _window = null;
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            CloseWindow();
            _resolver.Dispose();
        }

        private CustomPage BuildPage()
        {
            return new CustomPage
            {
                Create = _ => new GuardedCommitDialogSurface(_host, _resolver, _controller, CloseWindow)
            };
        }
    }

    internal sealed class GuardedCommitDialogSurface : DockPanel
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly GuardedCommitDialogController _controller;
        private readonly CommitNoticeBannerElement _noticeBanner;
        private readonly KitCommandBar _selectionBar;
        private readonly CommitFileChecklistElement _checklist;
        private readonly KitTextBox _messageBox;
        private readonly CommitFeedbackBannerElement _feedbackBanner;
        private readonly KitCommandBar _footerBar;
        private bool _syncingMessage;

        public GuardedCommitDialogSurface(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            GuardedCommitDialogController controller,
            Action closeAction)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;

            LastChildFill = true;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Local commit helper dialog");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.commit");

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();

            _noticeBanner = new CommitNoticeBannerElement(_host, _resolver, _controller);
            DockPanel.SetDock(_noticeBanner, Dock.Top);
            Children.Add(_noticeBanner);

            var selectCommands = new[]
            {
                new KitCommand("commit.select-all", "Select all", _ =>
                {
                    _controller.SelectAll();
                    return Task.CompletedTask;
                })
                {
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.TotalCount > 0 && _controller.SelectedCount < _controller.TotalCount
                },
                new KitCommand("commit.select-none", "Select none", _ =>
                {
                    _controller.SelectNone();
                    return Task.CompletedTask;
                })
                {
                    Place = CommandPlace.Bar,
                    CanRun = _ => _controller.SelectedCount > 0
                }
            };
            _selectionBar = new KitCommandBar(selectCommands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            var selSurface = new KitBarSurface(hairlineAtTop: false) { Child = _selectionBar };
            DockPanel.SetDock(selSurface, Dock.Top);
            Children.Add(selSurface);

            var footerCommands = new[]
            {
                new KitCommand("commit.submit", "Commit selected files", async _ =>
                {
                    await _controller.SubmitCommitAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "status.ok",
                    Place = CommandPlace.Bar,
                    Rank = CommandRank.Primary,
                    LiveCaption = () => _controller.IsSubmitting ? "Committing.." : "Commit selected files",
                    CanRun = _ => _controller.CanSubmit,
                    DisabledReason = _ => _controller.ValidationMessage,
                    Description = "Stage and create a local commit containing only the checked files."
                },
                new KitCommand("commit.close", "Close", _ =>
                {
                    closeAction();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "nav.close",
                    Place = CommandPlace.Bar,
                    Description = "Close without committing."
                }
            };
            _footerBar = new KitCommandBar(footerCommands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true
            };
            AutomationProperties.SetName(_footerBar, "Local commit actions");
            AutomationProperties.SetAutomationId(_footerBar, "pq.codechanges.commit.actions");
            var footerSurface = new KitBarSurface(hairlineAtTop: true) { Child = _footerBar };
            DockPanel.SetDock(footerSurface, Dock.Bottom);
            Children.Add(footerSurface);

            _feedbackBanner = new CommitFeedbackBannerElement(_host, _resolver, _controller);
            DockPanel.SetDock(_feedbackBanner, Dock.Bottom);
            Children.Add(_feedbackBanner);

            _messageBox = new KitTextBox
            {
                Placeholder = "Enter a commit message for the selected files..",
                Margin = new Thickness(m.Gutter, m.Gap, m.Gutter, m.Gap)
            };
            AutomationProperties.SetName(_messageBox, "Commit message");
            AutomationProperties.SetAutomationId(_messageBox, "pq.codechanges.commit.message");
            _messageBox.TextChanged += (_, _) =>
            {
                if (!_syncingMessage)
                {
                    _controller.CommitMessage = _messageBox.Text ?? string.Empty;
                }
            };
            DockPanel.SetDock(_messageBox, Dock.Bottom);
            Children.Add(_messageBox);

            _checklist = new CommitFileChecklistElement(_host, _resolver, _controller);
            Children.Add(_checklist);

            _controller.StateChanged += OnStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;
            Unloaded += (_, _) =>
            {
                _controller.StateChanged -= OnStateChanged;
                _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            };
            SyncView();
        }

        private void OnStateChanged(object? sender, EventArgs e)
        {
            if (Dispatcher.CheckAccess())
            {
                SyncView();
            }
            else
            {
                _ = Dispatcher.BeginInvoke(SyncView);
            }
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            if (Dispatcher.CheckAccess())
            {
                _noticeBanner.InvalidateMeasure();
                _noticeBanner.InvalidateVisual();
                _checklist.InvalidateVisual();
                _feedbackBanner.InvalidateMeasure();
                _feedbackBanner.InvalidateVisual();
            }
            else
            {
                _ = Dispatcher.BeginInvoke(() => OnAppearanceChanged(sender, e));
            }
        }

        private void SyncView()
        {
            if (!string.Equals(_messageBox.Text, _controller.CommitMessage, StringComparison.Ordinal))
            {
                _syncingMessage = true;
                try
                {
                    _messageBox.Text = _controller.CommitMessage;
                }
                finally
                {
                    _syncingMessage = false;
                }
            }

            _noticeBanner.InvalidateMeasure();
            _noticeBanner.InvalidateVisual();
            _checklist.InvalidateVisual();
            _feedbackBanner.InvalidateMeasure();
            _feedbackBanner.InvalidateVisual();
            _selectionBar.Refresh();
            _footerBar.Refresh();
        }
    }

    internal sealed class CommitNoticeBannerElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly GuardedCommitDialogController _controller;

        public CommitNoticeBannerElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            GuardedCommitDialogController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Local-only commit notice");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.commit.notice");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 520.0 : availableSize.Width;
            double height = Math.Max(54.0, (m.LineHeight * 2.5) + (m.Gap * 2.5));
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
            Brush? bg = _resolver.ResolveBrush(this, "InfoTint");
            Brush? ink = _resolver.ResolveBrush(this, "InfoInk");
            Brush? textPrimary = _resolver.ResolveBrush(this, "TextPrimary");
            Pen? borderPen = _resolver.CreatePen(this, "Info", m.BorderThickness);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));
            if (borderPen != null)
            {
                dc.DrawLine(borderPen, new Point(0, height - 0.5), new Point(width, height - 0.5));
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            string branchInfo = string.IsNullOrWhiteSpace(_controller.BranchName)
                ? "checked-out branch"
                : $"branch '{_controller.BranchName}'";
            string headline = $"{GuardedCommitDialogController.LocalOnlyNoticeTitle} - {branchInfo}  |  {_controller.SelectionSummaryText}";
            var headFt = new FormattedText(headline, _host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, ink, ppd)
            {
                MaxTextWidth = Math.Max(20.0, width - (m.Gutter * 2.0)),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
            dc.DrawText(headFt, new Point(m.Gutter, m.Gap));

            var bodyFt = new FormattedText(GuardedCommitDialogController.LocalOnlyNoticeText, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textPrimary, ppd)
            {
                MaxTextWidth = Math.Max(20.0, width - (m.Gutter * 2.0)),
                MaxLineCount = 2,
                Trimming = TextTrimming.CharacterEllipsis
            };
            dc.DrawText(bodyFt, new Point(m.Gutter, m.Gap + headFt.Height + 2.0));
        }
    }

    internal sealed class CommitFileChecklistElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly GuardedCommitDialogController _controller;
        private int _focusedIndex;
        private double _scrollOffset;

        public CommitFileChecklistElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            GuardedCommitDialogController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            Focusable = true;
            ClipToBounds = true;
            FocusVisualStyle = null;
            AutomationProperties.SetName(this, "Changed files to include in local commit");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.commit.files");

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

        private double RowHeight => Math.Max(26.0, _resolver.BuildMetricsSnapshot().RowHeight);

        private void OnMouseDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            double y = e.GetPosition(this).Y + _scrollOffset;
            int idx = (int)Math.Floor(y / RowHeight);
            if (idx >= 0 && idx < _controller.Items.Count)
            {
                _focusedIndex = idx;
                _controller.ToggleFile(idx);
            }

            e.Handled = true;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            if (_controller.Items.Count == 0)
            {
                return;
            }

            if (e.Key == Key.Down)
            {
                _focusedIndex = Math.Min(_controller.Items.Count - 1, _focusedIndex + 1);
                InvalidateVisual();
                e.Handled = true;
            }
            else if (e.Key == Key.Up)
            {
                _focusedIndex = Math.Max(0, _focusedIndex - 1);
                InvalidateVisual();
                e.Handled = true;
            }
            else if (e.Key == Key.Space || e.Key == Key.Enter)
            {
                _controller.ToggleFile(_focusedIndex);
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
            Pen? hairline = _resolver.CreatePen(this, "Hairline", m.BorderThickness);
            Pen? focusPen = _resolver.CreatePen(this, "AccentRing", 1.5);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            IReadOnlyList<CommitFileSelectionItem> items = _controller.Items;
            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface mono = new Typeface(new FontFamily("Cascadia Mono, Consolas, Courier New"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

            if (items.Count == 0)
            {
                var emptyFt = new FormattedText("No changed files in this repository.", _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd);
                dc.DrawText(emptyFt, new Point(m.Gutter, m.Gutter));
                return;
            }

            double rowH = RowHeight;
            double totalH = items.Count * rowH;
            _scrollOffset = Math.Clamp(_scrollOffset, 0, Math.Max(0, totalH - height));

            int first = Math.Max(0, (int)Math.Floor(_scrollOffset / rowH));
            int last = Math.Min(items.Count, first + (int)Math.Ceiling(height / rowH) + 2);

            for (int i = first; i < last; i++)
            {
                CommitFileSelectionItem item = items[i];
                double y = (i * rowH) - _scrollOffset;
                if (IsKeyboardFocused && i == _focusedIndex)
                {
                    dc.DrawRectangle(selBg, null, new Rect(0, y, width, rowH));
                }

                double x = m.Gutter;
                string box = item.IsSelected ? "[x]" : "[ ]";
                var boxFt = new FormattedText(box, _host.UiCulture, FlowDirection.LeftToRight, mono, m.SmallTextSize, textPrimary, ppd);
                dc.DrawText(boxFt, new Point(x, y + ((rowH - boxFt.Height) / 2.0)));
                x += 28.0;

                Brush? toneInk = _resolver.ResolveBrush(this, item.Tone.InkRole);
                var badgeFt = new FormattedText(item.Badge, _host.UiCulture, FlowDirection.LeftToRight, mono, m.SmallTextSize, toneInk, ppd);
                dc.DrawText(badgeFt, new Point(x, y + ((rowH - badgeFt.Height) / 2.0)));
                x += 18.0;

                double rightX = width - m.Gutter;
                if (!string.IsNullOrEmpty(item.MetaFlags))
                {
                    var metaFt = new FormattedText(item.MetaFlags, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textMuted, ppd);
                    if (rightX - metaFt.Width > x + 60.0)
                    {
                        rightX -= metaFt.Width;
                        dc.DrawText(metaFt, new Point(rightX, y + ((rowH - metaFt.Height) / 2.0)));
                        rightX -= m.Gap;
                    }
                }

                var pathFt = new FormattedText(item.RelativePath, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, textPrimary, ppd)
                {
                    MaxTextWidth = Math.Max(20.0, rightX - x),
                    MaxLineCount = 1,
                    Trimming = TextTrimming.CharacterEllipsis
                };
                dc.DrawText(pathFt, new Point(x, y + ((rowH - pathFt.Height) / 2.0)));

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

    internal sealed class CommitFeedbackBannerElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly GuardedCommitDialogController _controller;

        public CommitFeedbackBannerElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            GuardedCommitDialogController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            ClipToBounds = true;
            AutomationProperties.SetName(this, "Local commit feedback");
            AutomationProperties.SetAutomationId(this, "pq.codechanges.commit.feedback");
        }

        protected override Size MeasureOverride(Size availableSize)
        {
            string message = _controller.HasFeedback ? _controller.FeedbackMessage : _controller.ValidationMessage;
            if (string.IsNullOrWhiteSpace(message))
            {
                return new Size(0, 0);
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            double width = double.IsInfinity(availableSize.Width) ? 520.0 : availableSize.Width;
            double height = Math.Max(30.0, m.LineHeight + (m.Gap * 2.0));
            return new Size(width, height);
        }

        protected override void OnRender(DrawingContext dc)
        {
            string message = _controller.HasFeedback ? _controller.FeedbackMessage : _controller.ValidationMessage;
            if (string.IsNullOrWhiteSpace(message) || ActualWidth <= 2 || ActualHeight <= 2)
            {
                return;
            }

            bool isSuccess = _controller.HasFeedback && !_controller.FeedbackIsError && _controller.LastResult != null && _controller.LastResult.Succeeded;
            bool isError = _controller.HasFeedback && _controller.FeedbackIsError;
            string bgRole = isSuccess ? "SuccessTint" : (isError ? "DangerTint" : "Band");
            string inkRole = isSuccess ? "SuccessInk" : (isError ? "DangerInk" : "TextMuted");

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            Brush? bg = _resolver.ResolveBrush(this, bgRole);
            Brush? ink = _resolver.ResolveBrush(this, inkRole);
            Pen? hairline = _resolver.CreatePen(this, isSuccess ? "Success" : (isError ? "DangerFrame" : "Hairline"), m.BorderThickness);

            dc.DrawRectangle(bg, null, new Rect(0, 0, ActualWidth, ActualHeight));
            if (hairline != null)
            {
                dc.DrawLine(hairline, new Point(0, 0.5), new Point(ActualWidth, 0.5));
            }

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var ft = new FormattedText(message, _host.UiCulture, FlowDirection.LeftToRight, body, m.SmallTextSize, ink, ppd)
            {
                MaxTextWidth = Math.Max(20.0, ActualWidth - (m.Gutter * 2.0)),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis
            };
            dc.DrawText(ft, new Point(m.Gutter, Math.Max(2.0, (ActualHeight - ft.Height) / 2.0)));
        }
    }
#endif
}
