#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Workbench;
using Sza.UiKit.Controls;
using Sza.UiKit.Dialogs;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// <c>Sza.UiKit</c> <see cref="QuestionDialog"/> prompt displayed before closing a Ticket
    /// Workbench tab with unsaved changes (W2/W3/W8 compliant, zero WinForms dialogs).
    /// </summary>
    public sealed class WpfTicketWorkbenchClosePrompt : ITicketWorkbenchClosePrompt
    {
        public const string SaveAnswerId = "save-and-close";
        public const string DiscardAnswerId = "discard-and-close";
        public const string CancelAnswerId = "cancel";

        private readonly Func<Window?>? _ownerProvider;

        public WpfTicketWorkbenchClosePrompt(Func<Window?>? ownerProvider = null)
        {
            _ownerProvider = ownerProvider;
        }

        public static QuestionDialog CreateDialog(TicketWorkbenchClosePromptRequest request)
        {
            if (request == null)
            {
                throw new ArgumentNullException(nameof(request));
            }

            return new QuestionDialog(
                "pqshell-workbench-unsaved-close",
                "Unsaved changes",
                request.Message)
            {
                Detail = request.Detail,
                Severity = request.HasConflict || request.HasStatusEditBlock ? Tone.Warning : Tone.Info,
                Modal = true,
                Width = DialogWidth.Medium,
                Answers = new[]
                {
                    new DialogAnswer(SaveAnswerId, "Save and close", AnswerRole.Affirmative)
                    {
                        IsDefault = !request.HasConflict && !request.HasStatusEditBlock
                    },
                    new DialogAnswer(DiscardAnswerId, "Discard changes", AnswerRole.Destructive),
                    new DialogAnswer(CancelAnswerId, "Cancel", AnswerRole.Cancel)
                    {
                        IsDefault = request.HasConflict || request.HasStatusEditBlock
                    }
                }
            };
        }

        public static TicketWorkbenchUnsavedCloseChoice MapOutcome(DialogOutcome? outcome)
        {
            if (outcome == null || string.IsNullOrWhiteSpace(outcome.AnswerId))
            {
                return TicketWorkbenchUnsavedCloseChoice.Cancel;
            }

            return outcome.AnswerId switch
            {
                SaveAnswerId => TicketWorkbenchUnsavedCloseChoice.SaveAndClose,
                DiscardAnswerId => TicketWorkbenchUnsavedCloseChoice.DiscardAndClose,
                _ => TicketWorkbenchUnsavedCloseChoice.Cancel
            };
        }

        public async Task<TicketWorkbenchUnsavedCloseChoice> ConfirmUnsavedCloseAsync(
            TicketWorkbenchClosePromptRequest request,
            CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            QuestionDialog dialog = CreateDialog(request);
            Window? owner = _ownerProvider?.Invoke();
            DialogOutcome outcome = await KitDialogs.ShowAsync(owner, dialog).ConfigureAwait(true);
            return MapOutcome(outcome);
        }
    }

    /// <summary>
    /// Reusable Ticket Workbench surface combining a docked tab strip, metadata header,
    /// Action Strip, catalog-routed Status transition control, Preview/Split/Edit workspace
    /// (reusing <see cref="MarkdownViewerHost"/> and <see cref="CodeDiffViewerHost"/>),
    /// collapsible <see cref="TicketAttachmentGalleryControl"/> with drag-drop and <c>Ctrl+V</c>,
    /// and toggleable <see cref="TicketTimelinePane"/>.
    /// </summary>
    public sealed class TicketWorkbenchView : IRichSurfaceHost, IDisposable
    {
        private const string SurfaceKey = "ticket-workbench";

        private readonly PqKitHost _host;
        private readonly IPortfolioDataService _dataService;
        private readonly TicketWorkbenchTabManager _tabManager;
        private readonly TicketCatalogStatusAction _statusAction;
        private readonly TicketActionStripController _actionStripController;
        private readonly TicketTimelineService _timelineService;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly MarkdownViewerHost _markdownPreview;
        private readonly CodeDiffViewerHost _diffViewer;
        private readonly TicketAttachmentGalleryControl _gallery;
        private readonly TicketTimelinePane _timeline;
        private readonly TicketActionStripBar _actionStripBar;
        private readonly WpfTicketWorkbenchClosePrompt _closePrompt;
        private readonly string? _singleTabKey;
        private readonly Action<string>? _onTearOffRequested;
        private readonly Action<string>? _onRedockRequested;
        private readonly Action<string, bool>? _reportStatus;

        private RichSurfaceThemeTokenMap _tokens;
        private RichSurfaceMetricsSnapshot _metrics;
        private DockPanel? _root;
        private WorkbenchTabStripElement? _tabStrip;
        private DockPanel? _commandBarHost;
        private WorkbenchHeaderBannerElement? _headerBanner;
        private DockPanel? _conflictBarHost;
        private DockPanel? _statusLockBarHost;
        private FrameworkElement? _actionStripElement;
        private WorkbenchEmptyStateElement? _emptyState;
        private Grid? _contentGrid;
        private Grid? _centerGrid;
        private Grid? _editorSplitGrid;
        private FrameworkElement? _previewElement;
        private GridSplitter? _editorSplitter;
        private DockPanel? _editorPane;
        private DockPanel? _findBar;
        private KitTextBox? _findBox;
        private WorkbenchFindStatusElement? _findStatus;
        private KitTextBox? _editorBox;
        private FrameworkElement? _diffHost;
        private GridSplitter? _gallerySplitter;
        private FrameworkElement? _galleryElement;
        private GridSplitter? _timelineSplitter;
        private FrameworkElement? _timelineElement;
        private ColumnDefinition? _previewCol;
        private ColumnDefinition? _editorSplitterCol;
        private ColumnDefinition? _editorCol;
        private RowDefinition? _gallerySplitterRow;
        private RowDefinition? _galleryRow;
        private ColumnDefinition? _timelineSplitterCol;
        private ColumnDefinition? _timelineCol;

        private TicketWorkbenchTabEntry? _boundEntry;
        private string? _lastLoadedTargetKey;
        private string _noticeMessage = string.Empty;
        private bool _noticeIsError;
        private bool _suppressEditorTextSync;
        private bool _findCaseSensitive;
        private bool _diffVisible;
        private bool _disposed;

        public TicketWorkbenchView(
            PqKitHost host,
            IPortfolioDataService dataService,
            TicketWorkbenchTabManager tabManager,
            ITicketQueueActions queueActions,
            ITicketShellServices shellServices,
            ISelectiveSessionLauncher? sessionLauncher = null,
            ITicketVoiceNoteProvider? voiceNoteProvider = null,
            string? singleTabKey = null,
            Action<string>? onTearOffRequested = null,
            Action<string>? onRedockRequested = null,
            Action<string, bool>? reportStatus = null,
            Func<Window?>? ownerProvider = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _tabManager = tabManager ?? throw new ArgumentNullException(nameof(tabManager));
            if (queueActions == null) throw new ArgumentNullException(nameof(queueActions));
            if (shellServices == null) throw new ArgumentNullException(nameof(shellServices));

            _singleTabKey = string.IsNullOrWhiteSpace(singleTabKey) ? null : singleTabKey.Trim();
            _onTearOffRequested = onTearOffRequested;
            _onRedockRequested = onRedockRequested;
            _reportStatus = reportStatus;

            _statusAction = new TicketCatalogStatusAction(_dataService);
            _actionStripController = new TicketActionStripController(queueActions, shellServices, sessionLauncher, voiceNoteProvider);
            _timelineService = new TicketTimelineService(_dataService.PortfolioRoot);
            _resolver = new RichSurfacePaletteResolver(_host);
            _tokens = _resolver.BuildTokenMap();
            _metrics = _resolver.BuildMetricsSnapshot();

            _markdownPreview = new MarkdownViewerHost(_host, SurfaceKey + "-preview", "Ticket preview");
            _diffViewer = new CodeDiffViewerHost(_host, SurfaceKey + "-conflict-diff", "Conflict diff");
            _gallery = new TicketAttachmentGalleryControl(_host);
            _gallery.AttachmentsImported += OnAttachmentsImported;
            _timeline = new TicketTimelinePane(_host, _timelineService);
            _actionStripBar = new TicketActionStripBar(_host, _actionStripController, Report);
            _closePrompt = new WpfTicketWorkbenchClosePrompt(ownerProvider ?? (() => _root != null ? Window.GetWindow(_root) : null));

            _tabManager.StateChanged += OnTabManagerStateChanged;
            _resolver.ThemeOrScaleChanged += OnAppearanceChanged;
        }

        public string SurfaceId => _singleTabKey == null ? SurfaceKey : SurfaceKey + "-float-" + _singleTabKey;
        public RichSurfaceKind Kind => RichSurfaceKind.Markdown;
        public RichSurfaceAccessibility Accessibility { get; } = new RichSurfaceAccessibility
        {
            AccessibleName = "Ticket Workbench",
            AutomationId = "pq.workbench",
            HelpTopicKey = "module.ticket-workbench",
            KeyboardHint = "Ctrl+S saves, Ctrl+Z undoes, Ctrl+Y redoes, Ctrl+F finds, Ctrl+V pastes an attachment."
        };
        public RichSurfaceThemeTokenMap ThemeTokens => _tokens;
        public RichSurfaceMetricsSnapshot Metrics => _metrics;
        public bool SupportsSearch => true;

        public TicketWorkbenchTabEntry? ActiveEntry =>
            _singleTabKey != null ? _tabManager.FindTab(_singleTabKey) : _tabManager.ActiveTab;

        public void SetSessionLauncher(ISelectiveSessionLauncher? launcher) => _actionStripController.SetSessionLauncher(launcher);

        public void ApplyTheme(RichSurfaceThemeTokenMap tokens) => _tokens = tokens ?? _tokens;
        public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics) => _metrics = metrics ?? _metrics;

        public string GetAccessibleSummary()
        {
            TicketWorkbenchTabEntry? entry = ActiveEntry;
            if (entry == null)
            {
                return TicketWorkbenchTabManager.EmptyStateMessage;
            }
            return entry.AccessibleLabel;
        }

        public FrameworkElement CreateElement(IPageSession? session = null)
        {
            _ = session;
            _root = new DockPanel { LastChildFill = true, AllowDrop = true };
            AutomationProperties.SetName(_root, Accessibility.AccessibleName);
            AutomationProperties.SetAutomationId(_root, Accessibility.AutomationId + ".root");

            _root.PreviewKeyDown += OnRootPreviewKeyDown;
            _root.DragOver += OnRootDragOver;
            _root.Drop += OnRootDrop;

            if (_singleTabKey == null)
            {
                _tabStrip = new WorkbenchTabStripElement(_host, _resolver, this, _tabManager, HandleTabCloseRequested);
                DockPanel.SetDock(_tabStrip, Dock.Top);
                _root.Children.Add(_tabStrip);
            }

            _commandBarHost = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(_commandBarHost, Dock.Top);
            _root.Children.Add(_commandBarHost);

            _headerBanner = new WorkbenchHeaderBannerElement(_host, _resolver, this);
            DockPanel.SetDock(_headerBanner, Dock.Top);
            _root.Children.Add(_headerBanner);

            _conflictBarHost = new DockPanel { LastChildFill = true, Visibility = Visibility.Collapsed };
            DockPanel.SetDock(_conflictBarHost, Dock.Top);
            _root.Children.Add(_conflictBarHost);

            _statusLockBarHost = new DockPanel { LastChildFill = true, Visibility = Visibility.Collapsed };
            DockPanel.SetDock(_statusLockBarHost, Dock.Top);
            _root.Children.Add(_statusLockBarHost);

            _actionStripElement = _actionStripBar.Element;
            DockPanel.SetDock(_actionStripElement, Dock.Top);
            _root.Children.Add(_actionStripElement);

            _emptyState = new WorkbenchEmptyStateElement(_host, _resolver, this);
            _contentGrid = BuildContentGrid();

            _root.Children.Add(_emptyState);
            _root.Children.Add(_contentGrid);

            ApplyEditorAppearance();
            SyncFromActiveTab(forceReloadRelated: true);
            return _root;
        }

        public CustomPage BuildPage()
        {
            return new CustomPage
            {
                Create = session => CreateElement(session)
            };
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _tabManager.StateChanged -= OnTabManagerStateChanged;
            _resolver.ThemeOrScaleChanged -= OnAppearanceChanged;
            _gallery.AttachmentsImported -= OnAttachmentsImported;
            if (_boundEntry != null)
            {
                _boundEntry.Changed -= OnBoundEntryChanged;
                _boundEntry = null;
            }
            _markdownPreview.Dispose();
            _diffViewer.Dispose();
            _gallery.Dispose();
            _resolver.Dispose();
        }

        private Grid BuildContentGrid()
        {
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            _timelineSplitterCol = new ColumnDefinition { Width = new GridLength(5) };
            _timelineCol = new ColumnDefinition { Width = new GridLength(_tabManager.TimelineWidth) };
            grid.ColumnDefinitions.Add(_timelineSplitterCol);
            grid.ColumnDefinitions.Add(_timelineCol);

            _centerGrid = new Grid();
            _centerGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            _gallerySplitterRow = new RowDefinition { Height = new GridLength(5) };
            _galleryRow = new RowDefinition { Height = new GridLength(_tabManager.GalleryHeight) };
            _centerGrid.RowDefinitions.Add(_gallerySplitterRow);
            _centerGrid.RowDefinitions.Add(_galleryRow);

            _editorSplitGrid = BuildEditorSplitGrid();
            Grid.SetRow(_editorSplitGrid, 0);
            _centerGrid.Children.Add(_editorSplitGrid);

            _gallerySplitter = new GridSplitter
            {
                Height = 5,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                VerticalAlignment = VerticalAlignment.Center,
                ShowsPreview = false
            };
            _gallerySplitter.DragCompleted += (_, _) =>
            {
                if (_galleryRow != null && _galleryRow.Height.IsAbsolute)
                {
                    _tabManager.SetGalleryHeight((int)Math.Round(_galleryRow.Height.Value));
                }
            };
            Grid.SetRow(_gallerySplitter, 1);
            _centerGrid.Children.Add(_gallerySplitter);

            _galleryElement = _gallery.CreateElement();
            Grid.SetRow(_galleryElement, 2);
            _centerGrid.Children.Add(_galleryElement);

            Grid.SetColumn(_centerGrid, 0);
            grid.Children.Add(_centerGrid);

            _timelineSplitter = new GridSplitter
            {
                Width = 5,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Stretch,
                ShowsPreview = false
            };
            _timelineSplitter.DragCompleted += (_, _) =>
            {
                if (_timelineCol != null && _timelineCol.Width.IsAbsolute)
                {
                    _tabManager.SetTimelineWidth((int)Math.Round(_timelineCol.Width.Value));
                }
            };
            Grid.SetColumn(_timelineSplitter, 1);
            grid.Children.Add(_timelineSplitter);

            _timelineElement = _timeline.CreateElement();
            Grid.SetColumn(_timelineElement, 2);
            grid.Children.Add(_timelineElement);

            return grid;
        }

        private Grid BuildEditorSplitGrid()
        {
            var grid = new Grid();
            _previewCol = new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) };
            _editorSplitterCol = new ColumnDefinition { Width = new GridLength(5) };
            _editorCol = new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) };
            grid.ColumnDefinitions.Add(_previewCol);
            grid.ColumnDefinitions.Add(_editorSplitterCol);
            grid.ColumnDefinitions.Add(_editorCol);

            _previewElement = _markdownPreview.CreateElement();
            Grid.SetColumn(_previewElement, 0);
            grid.Children.Add(_previewElement);

            _editorSplitter = new GridSplitter
            {
                Width = 5,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Stretch,
                ShowsPreview = false
            };
            Grid.SetColumn(_editorSplitter, 1);
            grid.Children.Add(_editorSplitter);

            _editorPane = BuildEditorPane();
            Grid.SetColumn(_editorPane, 2);
            grid.Children.Add(_editorPane);

            return grid;
        }

        private DockPanel BuildEditorPane()
        {
            var pane = new DockPanel { LastChildFill = true };

            _findBar = new DockPanel { LastChildFill = true, Visibility = Visibility.Collapsed };
            var findCommands = new[]
            {
                new KitCommand("wb.find.prev", "Prev", ctx =>
                {
                    MoveFindMatch(next: false);
                    return Task.CompletedTask;
                }) { Glyph = "action.prev", Place = CommandPlace.Bar, Shortcut = "Shift+F3" },
                new KitCommand("wb.find.next", "Next", ctx =>
                {
                    MoveFindMatch(next: true);
                    return Task.CompletedTask;
                }) { Glyph = "action.next", Place = CommandPlace.Bar, Shortcut = "F3" },
                new KitCommand("wb.find.case", "Case", ctx =>
                {
                    _findCaseSensitive = !_findCaseSensitive;
                    RunEditorFind(_findBox?.Text);
                    return Task.CompletedTask;
                })
                {
                    Place = CommandPlace.Bar,
                    LiveCaption = () => _findCaseSensitive ? "Aa: On" : "Aa: Off"
                },
                new KitCommand("wb.find.close", "Close", ctx =>
                {
                    CloseFindBar();
                    return Task.CompletedTask;
                }) { Glyph = "nav.close", Place = CommandPlace.Bar, Shortcut = "Esc" }
            };
            var findCmdBar = new KitCommandBar(findCommands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            DockPanel.SetDock(findCmdBar, Dock.Right);
            _findBar.Children.Add(findCmdBar);

            _findStatus = new WorkbenchFindStatusElement(_host, _resolver, this);
            DockPanel.SetDock(_findStatus, Dock.Right);
            _findBar.Children.Add(_findStatus);

            _findBox = new KitTextBox
            {
                Placeholder = "Find in ticket.. (Ctrl+F, Enter/Shift+Enter)"
            };
            AutomationProperties.SetName(_findBox, "Find in ticket editor");
            AutomationProperties.SetAutomationId(_findBox, "pq.workbench.editor.find");
            _findBox.TextChanged += (_, _) => RunEditorFind(_findBox.Text);
            _findBox.KeyDown += (_, e) =>
            {
                if (e.Key == Key.Enter)
                {
                    MoveFindMatch(next: (Keyboard.Modifiers & ModifierKeys.Shift) == 0);
                    e.Handled = true;
                }
                else if (e.Key == Key.Escape)
                {
                    CloseFindBar();
                    e.Handled = true;
                }
            };
            _findBar.Children.Add(_findBox);
            DockPanel.SetDock(_findBar, Dock.Top);
            pane.Children.Add(_findBar);

            _diffHost = _diffViewer.CreateElement();
            _diffHost.Visibility = Visibility.Collapsed;
            DockPanel.SetDock(_diffHost, Dock.Bottom);
            pane.Children.Add(_diffHost);

            _editorBox = new KitTextBox
            {
                AcceptsReturn = true,
                AcceptsTab = true,
                TextWrapping = TextWrapping.NoWrap,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Placeholder = "Ticket specification text.."
            };
            AutomationProperties.SetName(_editorBox, "Ticket specification editor");
            AutomationProperties.SetAutomationId(_editorBox, "pq.workbench.editor");
            _editorBox.TextChanged += OnEditorBoxTextChanged;
            pane.Children.Add(_editorBox);

            return pane;
        }

        private void OnTabManagerStateChanged(object? sender, EventArgs e)
        {
            Dispatch(() => SyncFromActiveTab(forceReloadRelated: false));
        }

        private void OnBoundEntryChanged(object? sender, EventArgs e)
        {
            Dispatch(() => SyncFromActiveTab(forceReloadRelated: false));
        }

        private void OnAppearanceChanged(object? sender, EventArgs e)
        {
            Dispatch(() =>
            {
                ApplyTheme(_resolver.BuildTokenMap());
                ApplyMetrics(_resolver.BuildMetricsSnapshot());
                ApplyEditorAppearance();
                _tabStrip?.InvalidateVisual();
                _headerBanner?.InvalidateVisual();
                _emptyState?.InvalidateVisual();
                _findStatus?.InvalidateVisual();
            });
        }

        private void ApplyEditorAppearance()
        {
            double monoSize = Math.Max(10.0, _metrics.MonospaceTextSize);
            Brush? raised = _resolver.ResolveBrush(_root, "SurfaceRaised");
            Brush? sunken = _resolver.ResolveBrush(_root, "SurfaceSunken");
            Brush? ink = _resolver.ResolveBrush(_root, "TextPrimary");
            Brush? hairline = _resolver.ResolveBrush(_root, "Hairline");

            if (_editorBox != null)
            {
                _editorBox.FontFamily = new FontFamily("Cascadia Mono, Consolas, Courier New");
                _editorBox.FontSize = monoSize;
                if (raised != null) _editorBox.Background = raised;
                if (ink != null) _editorBox.Foreground = ink;
            }
            if (_findBox != null)
            {
                if (sunken != null) _findBox.Background = sunken;
                if (ink != null) _findBox.Foreground = ink;
            }
            if (_editorSplitter != null && hairline != null)
            {
                _editorSplitter.Background = hairline;
            }
            if (_gallerySplitter != null && hairline != null)
            {
                _gallerySplitter.Background = hairline;
            }
            if (_timelineSplitter != null && hairline != null)
            {
                _timelineSplitter.Background = hairline;
            }
        }

        private void SyncFromActiveTab(bool forceReloadRelated)
        {
            if (_root == null) return;

            TicketWorkbenchTabEntry? entry = ActiveEntry;
            if (!ReferenceEquals(_boundEntry, entry))
            {
                if (_boundEntry != null) _boundEntry.Changed -= OnBoundEntryChanged;
                _boundEntry = entry;
                if (_boundEntry != null) _boundEntry.Changed += OnBoundEntryChanged;
                _diffVisible = false;
            }

            if (_tabStrip != null)
            {
                _tabStrip.Visibility = _tabManager.HasDockedTabs ? Visibility.Visible : Visibility.Collapsed;
                _tabStrip.InvalidateVisual();
            }

            RebuildCommandBar(entry);
            RebuildConflictBar(entry);
            RebuildStatusLockBar(entry);
            _headerBanner?.InvalidateVisual();

            bool hasEntry = entry != null && entry.Document != null;
            if (_emptyState != null) _emptyState.Visibility = hasEntry ? Visibility.Collapsed : Visibility.Visible;
            if (_contentGrid != null) _contentGrid.Visibility = hasEntry ? Visibility.Visible : Visibility.Collapsed;
            if (_headerBanner != null) _headerBanner.Visibility = hasEntry ? Visibility.Visible : Visibility.Collapsed;
            if (_actionStripElement != null) _actionStripElement.Visibility = hasEntry ? Visibility.Visible : Visibility.Collapsed;

            if (!hasEntry || entry == null || entry.Document == null)
            {
                if (_lastLoadedTargetKey != null)
                {
                    _lastLoadedTargetKey = null;
                    _actionStripController.SetTicket(null);
                    _gallery.SetDocument(null);
                    _timeline.SetDocument(null);
                    _markdownPreview.LoadMarkdown(string.Empty);
                }
                return;
            }

            string targetKey = entry.TabKey + "|" + entry.Document.Fingerprint.Sha256Hex;
            bool docChanged = forceReloadRelated || !string.Equals(_lastLoadedTargetKey, targetKey, StringComparison.Ordinal);
            if (docChanged)
            {
                _lastLoadedTargetKey = targetKey;
                _actionStripController.SetTicket(entry.Document);
                _gallery.SetDocument(entry.Document);
                _timeline.SetDocument(entry.Document);
            }

            if (_editorBox != null)
            {
                _editorBox.IsReadOnly = entry.IsReadOnly;
                if (!string.Equals(_editorBox.Text, entry.Editor.Text, StringComparison.Ordinal))
                {
                    _suppressEditorTextSync = true;
                    try
                    {
                        int caret = _editorBox.CaretIndex;
                        _editorBox.Text = entry.Editor.Text;
                        _editorBox.CaretIndex = Math.Min(Math.Max(0, caret), _editorBox.Text.Length);
                    }
                    finally
                    {
                        _suppressEditorTextSync = false;
                    }
                }
            }

            _markdownPreview.LoadMarkdown(entry.Editor.Text);
            ApplyViewModeLayout(entry.Editor.ViewMode);
            ApplyPaneVisibility();

            if (_diffHost != null)
            {
                _diffHost.Visibility = (_diffVisible && entry.HasConflict) ? Visibility.Visible : Visibility.Collapsed;
            }
            _findStatus?.InvalidateVisual();
        }

        private void ApplyViewModeLayout(TicketWorkbenchViewMode mode)
        {
            if (_previewElement == null || _editorSplitter == null || _editorPane == null
                || _previewCol == null || _editorSplitterCol == null || _editorCol == null)
            {
                return;
            }

            switch (mode)
            {
                case TicketWorkbenchViewMode.Preview:
                    _previewElement.Visibility = Visibility.Visible;
                    _editorSplitter.Visibility = Visibility.Collapsed;
                    _editorPane.Visibility = Visibility.Collapsed;
                    _previewCol.Width = new GridLength(1, GridUnitType.Star);
                    _editorSplitterCol.Width = new GridLength(0);
                    _editorCol.Width = new GridLength(0);
                    break;
                case TicketWorkbenchViewMode.Edit:
                    _previewElement.Visibility = Visibility.Collapsed;
                    _editorSplitter.Visibility = Visibility.Collapsed;
                    _editorPane.Visibility = Visibility.Visible;
                    _previewCol.Width = new GridLength(0);
                    _editorSplitterCol.Width = new GridLength(0);
                    _editorCol.Width = new GridLength(1, GridUnitType.Star);
                    break;
                default:
                    _previewElement.Visibility = Visibility.Visible;
                    _editorSplitter.Visibility = Visibility.Visible;
                    _editorPane.Visibility = Visibility.Visible;
                    _previewCol.Width = new GridLength(1, GridUnitType.Star);
                    _editorSplitterCol.Width = new GridLength(5);
                    _editorCol.Width = new GridLength(1, GridUnitType.Star);
                    break;
            }
        }

        private void ApplyPaneVisibility()
        {
            if (_galleryElement != null && _gallerySplitter != null && _galleryRow != null && _gallerySplitterRow != null)
            {
                bool showGallery = _tabManager.GalleryVisible;
                _galleryElement.Visibility = showGallery ? Visibility.Visible : Visibility.Collapsed;
                _gallerySplitter.Visibility = showGallery ? Visibility.Visible : Visibility.Collapsed;
                _gallerySplitterRow.Height = new GridLength(showGallery ? 5 : 0);
                _galleryRow.Height = new GridLength(showGallery ? _tabManager.GalleryHeight : 0);
            }

            if (_timelineElement != null && _timelineSplitter != null && _timelineCol != null && _timelineSplitterCol != null)
            {
                bool showTimeline = _tabManager.TimelineVisible;
                _timelineElement.Visibility = showTimeline ? Visibility.Visible : Visibility.Collapsed;
                _timelineSplitter.Visibility = showTimeline ? Visibility.Visible : Visibility.Collapsed;
                _timelineSplitterCol.Width = new GridLength(showTimeline ? 5 : 0);
                _timelineCol.Width = new GridLength(showTimeline ? _tabManager.TimelineWidth : 0);
            }
        }

        private void RebuildCommandBar(TicketWorkbenchTabEntry? entry)
        {
            if (_commandBarHost == null) return;
            _commandBarHost.Children.Clear();

            bool hasEntry = entry != null && entry.Document != null;
            bool readOnly = entry?.IsReadOnly ?? true;
            TicketWorkbenchViewMode mode = entry?.Editor.ViewMode ?? _tabManager.DefaultViewMode;

            var commands = new List<KitCommand>
            {
                new KitCommand("wb.view.preview", mode == TicketWorkbenchViewMode.Preview ? "[Preview]" : "Preview", ctx =>
                {
                    SetViewMode(TicketWorkbenchViewMode.Preview);
                    return Task.CompletedTask;
                }) { Glyph = "action.preview", Place = CommandPlace.Bar, CanRun = _ => hasEntry },
                new KitCommand("wb.view.split", mode == TicketWorkbenchViewMode.Split ? "[Split]" : "Split", ctx =>
                {
                    SetViewMode(TicketWorkbenchViewMode.Split);
                    return Task.CompletedTask;
                }) { Glyph = "action.view-split", Place = CommandPlace.Bar, CanRun = _ => hasEntry },
                new KitCommand("wb.view.edit", mode == TicketWorkbenchViewMode.Edit ? "[Edit]" : "Edit", ctx =>
                {
                    SetViewMode(TicketWorkbenchViewMode.Edit);
                    return Task.CompletedTask;
                }) { Glyph = "action.edit", Place = CommandPlace.Bar, CanRun = _ => hasEntry },
                new KitCommand("wb.save", "Save", ctx =>
                {
                    SaveActiveTab();
                    return Task.CompletedTask;
                })
                {
                    Place = CommandPlace.Bar,
                    Shortcut = "Ctrl+S",
                    CanRun = _ => hasEntry && !readOnly && (entry?.IsDirty ?? false),
                    DisabledReason = _ => !hasEntry ? "No ticket open." : (readOnly ? TicketWorkbenchTabManager.ArchivedReadOnlyBadge : "No unsaved changes.")
                },
                new KitCommand("wb.undo", "Undo", ctx =>
                {
                    ActiveEntry?.Editor.Undo();
                    return Task.CompletedTask;
                }) { Glyph = "nav.back", Place = CommandPlace.More, Shortcut = "Ctrl+Z", CanRun = _ => hasEntry && !readOnly && (entry?.Editor.CanUndo ?? false) },
                new KitCommand("wb.redo", "Redo", ctx =>
                {
                    ActiveEntry?.Editor.Redo();
                    return Task.CompletedTask;
                }) { Glyph = "nav.forward", Place = CommandPlace.More, Shortcut = "Ctrl+Y", CanRun = _ => hasEntry && !readOnly && (entry?.Editor.CanRedo ?? false) },
                new KitCommand("wb.find", "Find", ctx =>
                {
                    OpenFindBar();
                    return Task.CompletedTask;
                }) { Glyph = "nav.search", Place = CommandPlace.Bar, Shortcut = "Ctrl+F", CanRun = _ => hasEntry },
                new KitCommand("wb.status", "Status..", ctx => Task.CompletedTask)
                {
                    Place = CommandPlace.Bar,
                    Submenu = () => BuildStatusTransitionCommands(entry),
                    CanRun = _ => hasEntry && !readOnly,
                    DisabledReason = _ => !hasEntry ? "No ticket open." : TicketWorkbenchTabManager.ArchivedReadOnlyBadge
                },
                new KitCommand("wb.toggle-gallery", _tabManager.GalleryVisible ? "Attachments: On" : "Attachments: Off", ctx =>
                {
                    _tabManager.SetGalleryVisible(!_tabManager.GalleryVisible);
                    return Task.CompletedTask;
                }) { Glyph = "action.attach", Place = CommandPlace.Bar },
                new KitCommand("wb.toggle-timeline", _tabManager.TimelineVisible ? "Timeline: On" : "Timeline: Off", ctx =>
                {
                    _tabManager.SetTimelineVisible(!_tabManager.TimelineVisible);
                    return Task.CompletedTask;
                }) { Glyph = "action.report", Place = CommandPlace.Bar },
                new KitCommand("wb.reload", "Reload", ctx =>
                {
                    if (entry != null) _tabManager.ReloadTab(entry.TabKey);
                    return Task.CompletedTask;
                }) { Glyph = "action.refresh", Place = CommandPlace.More, CanRun = _ => hasEntry }
            };

            if (_singleTabKey == null)
            {
                if (_onTearOffRequested != null)
                {
                    commands.Add(new KitCommand("wb.tearoff", "Tear Off", ctx =>
                    {
                        if (entry != null) _onTearOffRequested(entry.TabKey);
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = "action.tearoff",
                        Place = CommandPlace.Bar,
                        CanRun = _ => hasEntry,
                        DisabledReason = _ => "No ticket open."
                    });
                }

                commands.Add(new KitCommand("wb.close-tab", "Close Tab", async ctx =>
                {
                    if (entry != null) await HandleTabCloseRequested(entry.TabKey).ConfigureAwait(true);
                })
                {
                    Glyph = "nav.close",
                    Place = CommandPlace.More,
                    CanRun = _ => hasEntry
                });
            }
            else if (_onRedockRequested != null)
            {
                commands.Add(new KitCommand("wb.redock", "Re-dock", ctx =>
                {
                    _onRedockRequested(_singleTabKey);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.attach",
                    Place = CommandPlace.Bar,
                    CanRun = _ => hasEntry
                });
            }

            var bar = new KitCommandBar(commands.ToArray(), () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            AutomationProperties.SetName(bar, "Ticket Workbench commands");
            AutomationProperties.SetAutomationId(bar, "pq.workbench.commands");
            _commandBarHost.Children.Add(bar);
        }

        private KitCommand[] BuildStatusTransitionCommands(TicketWorkbenchTabEntry? entry)
        {
            if (entry?.Document == null)
            {
                return Array.Empty<KitCommand>();
            }

            string current = entry.Document.Metadata.Status;
            var items = new List<KitCommand>();
            foreach (string status in TicketStatusEditGuard.KnownStatuses)
            {
                if (string.Equals(status, current, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                string capturedStatus = status;
                string capturedTabKey = entry.TabKey;
                TicketWorkbenchDocument capturedDoc = entry.Document;
                items.Add(new KitCommand("wb.status." + capturedStatus.Replace(' ', '-').ToLowerInvariant(), capturedStatus, async ctx =>
                {
                    PortfolioCliResult result = await _statusAction.ChangeStatusAsync(capturedDoc, capturedStatus).ConfigureAwait(true);
                    Report(result.Message, result.Success);
                    if (result.Success)
                    {
                        string? relocated = null;
                        if (TicketWorkbenchSpecResolver.TryResolveSpecPath(_dataService.PortfolioRoot, capturedDoc.Metadata.RepoKey, capturedDoc.Metadata.TicketId, out string resolved, out _))
                        {
                            relocated = resolved;
                        }
                        Dispatch(() => _tabManager.ReloadTab(capturedTabKey, relocated));
                    }
                }));
            }
            return items.ToArray();
        }

        private void RebuildConflictBar(TicketWorkbenchTabEntry? entry)
        {
            if (_conflictBarHost == null) return;
            _conflictBarHost.Children.Clear();
            bool show = entry != null && entry.HasConflict;
            _conflictBarHost.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            if (!show || entry == null) return;

            var commands = new[]
            {
                new KitCommand("wb.conflict.diff", _diffVisible ? "Hide Diff" : "Inspect Diff", ctx =>
                {
                    ToggleConflictDiff(entry);
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar },
                new KitCommand("wb.conflict.backup", "Save Backup Copy", ctx =>
                {
                    TicketConflictResolutionResult res = entry.Editor.ResolveConflict(_tabManager.PersistenceService, TicketConflictResolution.SaveBackupCopy);
                    Report(res.Message, res.Success);
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar },
                new KitCommand("wb.conflict.reload", "Reload From Disk", ctx =>
                {
                    TicketConflictResolutionResult res = entry.Editor.ResolveConflict(_tabManager.PersistenceService, TicketConflictResolution.ReloadFromDisk);
                    _diffVisible = false;
                    Report(res.Message, res.Success);
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar },
                new KitCommand("wb.conflict.overwrite", "Overwrite Deliberately", ctx =>
                {
                    TicketConflictResolutionResult res = entry.Editor.ResolveConflict(_tabManager.PersistenceService, TicketConflictResolution.OverwriteDeliberately);
                    if (res.Success) _diffVisible = false;
                    Report(res.Message, res.Success);
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar }
            };

            var bar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            DockPanel.SetDock(bar, Dock.Right);
            _conflictBarHost.Children.Add(bar);

            var banner = new WorkbenchBannerElement(
                _host, _resolver, this,
                "[CONFLICT] File changed externally on disk while editing. Save paused to prevent data loss.",
                "DangerTint", "DangerFrame", "DangerInk");
            _conflictBarHost.Children.Add(banner);
        }

        private void RebuildStatusLockBar(TicketWorkbenchTabEntry? entry)
        {
            if (_statusLockBarHost == null) return;
            _statusLockBarHost.Children.Clear();
            bool show = entry != null && entry.HasStatusEditBlock;
            _statusLockBarHost.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            if (!show || entry == null) return;

            var commands = new[]
            {
                new KitCommand("wb.status.revert", "Revert Status Line", ctx =>
                {
                    entry.Editor.RevertStatusHeaderEdit();
                    Report("Restored header **Status:** line. Use Status.. to run update.ps1.", true);
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar }
            };
            var bar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!));
            DockPanel.SetDock(bar, Dock.Right);
            _statusLockBarHost.Children.Add(bar);

            var banner = new WorkbenchBannerElement(
                _host, _resolver, this,
                "[STATUS LOCK] " + entry.Editor.StatusEditCheck.Message,
                "WarningTint", "WarningInk", "WarningInk");
            _statusLockBarHost.Children.Add(banner);
        }

        private void ToggleConflictDiff(TicketWorkbenchTabEntry entry)
        {
            if (!entry.HasConflict || entry.Editor.ActiveConflict == null)
            {
                _diffVisible = false;
                return;
            }
            _diffVisible = !_diffVisible;
            if (_diffVisible)
            {
                TicketConflictResolutionResult diffRes = entry.Editor.ResolveConflict(
                    _tabManager.PersistenceService,
                    TicketConflictResolution.InspectDiff);
                if (diffRes.Success && entry.Editor.ActiveConflict != null)
                {
                    _diffViewer.LoadTexts(
                        entry.Editor.ActiveConflict.DiskText,
                        entry.Editor.ActiveConflict.ProposedText,
                        "Disk",
                        "Editor",
                        "markdown");
                }
            }
            SyncFromActiveTab(forceReloadRelated: false);
        }

        private void SetViewMode(TicketWorkbenchViewMode mode)
        {
            TicketWorkbenchTabEntry? entry = ActiveEntry;
            if (entry != null)
            {
                entry.Editor.SetViewMode(mode);
            }
            _tabManager.SetDefaultViewMode(mode);
        }

        private void SaveActiveTab()
        {
            TicketWorkbenchTabEntry? entry = ActiveEntry;
            if (entry == null) return;
            TicketSaveResult res = entry.Editor.Save(_tabManager.PersistenceService);
            Report(res.Message, res.Success);
        }

        private void OnEditorBoxTextChanged(object sender, TextChangedEventArgs e)
        {
            if (_suppressEditorTextSync || _editorBox == null) return;
            TicketWorkbenchTabEntry? entry = ActiveEntry;
            if (entry == null || entry.IsReadOnly) return;
            entry.Editor.ApplyEdit(_editorBox.Text);
        }

        private void OnAttachmentsImported(object? sender, TicketAttachmentIntakeResult result)
        {
            TicketWorkbenchTabEntry? entry = ActiveEntry;
            if (entry == null || entry.IsReadOnly || result.MarkdownLinks.Count == 0)
            {
                return;
            }
            string updated = TicketAttachmentIntakeService.AppendAttachmentLinks(entry.Editor.Text, result.MarkdownLinks);
            entry.Editor.ApplyEdit(updated);
            Report($"Attached {result.MarkdownLinks.Count} file(s).", true);
        }

        private void OpenFindBar()
        {
            if (_findBar == null || _findBox == null) return;
            TicketWorkbenchTabEntry? entry = ActiveEntry;
            if (entry != null && entry.Editor.ViewMode == TicketWorkbenchViewMode.Preview)
            {
                SetViewMode(TicketWorkbenchViewMode.Split);
            }
            _findBar.Visibility = Visibility.Visible;
            _findBox.Focus();
            _findBox.SelectAll();
        }

        private void CloseFindBar()
        {
            if (_findBar == null) return;
            _findBar.Visibility = Visibility.Collapsed;
            ActiveEntry?.Editor.ClearFind();
            _editorBox?.Focus();
        }

        private void RunEditorFind(string? query)
        {
            TicketWorkbenchTabEntry? entry = ActiveEntry;
            if (entry == null) return;
            entry.Editor.Find(query, _findCaseSensitive);
            SelectActiveFindMatch(entry);
            _findStatus?.InvalidateVisual();
        }

        private void MoveFindMatch(bool next)
        {
            TicketWorkbenchTabEntry? entry = ActiveEntry;
            if (entry == null) return;
            _ = next ? entry.Editor.FindNext() : entry.Editor.FindPrevious();
            SelectActiveFindMatch(entry);
            _findStatus?.InvalidateVisual();
        }

        private void SelectActiveFindMatch(TicketWorkbenchTabEntry entry)
        {
            TicketEditorFindMatch? match = entry.Editor.ActiveFindMatch;
            if (_editorBox == null || match == null) return;
            if (match.StartOffset >= 0 && match.StartOffset + match.Length <= _editorBox.Text.Length)
            {
                _editorBox.Select(match.StartOffset, match.Length);
                _editorBox.Focus();
            }
        }

        private void OnRootPreviewKeyDown(object sender, KeyEventArgs e)
        {
            ModifierKeys mods = Keyboard.Modifiers;
            bool ctrl = (mods & ModifierKeys.Control) == ModifierKeys.Control;
            bool shift = (mods & ModifierKeys.Shift) == ModifierKeys.Shift;
            if (!ctrl) return;

            if (e.Key == Key.S)
            {
                SaveActiveTab();
                e.Handled = true;
            }
            else if (e.Key == Key.F)
            {
                OpenFindBar();
                e.Handled = true;
            }
            else if (e.Key == Key.Z && shift)
            {
                ActiveEntry?.Editor.Redo();
                e.Handled = true;
            }
            else if (e.Key == Key.Z && _editorBox != null && _editorBox.IsKeyboardFocusWithin)
            {
                if (ActiveEntry?.Editor.Undo() == true) e.Handled = true;
            }
            else if (e.Key == Key.Y)
            {
                if (ActiveEntry?.Editor.Redo() == true) e.Handled = true;
            }
            else if (e.Key == Key.V)
            {
                bool clipboardHasAttachment = false;
                try
                {
                    clipboardHasAttachment = Clipboard.ContainsFileDropList() || Clipboard.ContainsImage();
                }
                catch
                {
                    clipboardHasAttachment = false;
                }
                if (clipboardHasAttachment)
                {
                    TicketAttachmentIntakeResult? pasted = _gallery.PasteFromClipboard();
                    if (pasted != null) Report(pasted.Message, pasted.Success);
                    e.Handled = true;
                }
            }
        }

        private void OnRootDragOver(object sender, DragEventArgs e)
        {
            TicketWorkbenchTabEntry? entry = ActiveEntry;
            bool canDrop = entry != null && !entry.IsReadOnly && e.Data.GetDataPresent(DataFormats.FileDrop);
            e.Effects = canDrop ? DragDropEffects.Copy : DragDropEffects.None;
            e.Handled = true;
        }

        private void OnRootDrop(object sender, DragEventArgs e)
        {
            if (e.Data.GetData(DataFormats.FileDrop) is string[] files)
            {
                TicketAttachmentIntakeResult? res = _gallery.ImportDroppedFiles(files);
                if (res != null) Report(res.Message, res.Success);
                e.Handled = true;
            }
        }

        private async Task HandleTabCloseRequested(string tabKey)
        {
            TicketWorkbenchCloseResult result = await _tabManager.CloseTabAsync(tabKey, _closePrompt).ConfigureAwait(true);
            Report(result.Message, result.Closed || result.Choice == TicketWorkbenchUnsavedCloseChoice.Cancel);
        }

        private void Report(string message, bool success)
        {
            _noticeMessage = message ?? string.Empty;
            _noticeIsError = !success;
            _reportStatus?.Invoke(_noticeMessage, success);
            _headerBanner?.InvalidateVisual();
        }

        private void Dispatch(Action action)
        {
            if (_root == null || _root.Dispatcher.CheckAccess())
            {
                action();
            }
            else
            {
                _root.Dispatcher.BeginInvoke(action);
            }
        }

        private sealed class WorkbenchTabStripElement : RichSurfaceElementBase
        {
            private readonly TicketWorkbenchTabManager _manager;
            private readonly Func<string, Task> _closeTab;
            private readonly List<(Rect Pill, Rect CloseHit, string TabKey)> _hits = new List<(Rect, Rect, string)>();

            public WorkbenchTabStripElement(
                PqKitHost host,
                RichSurfacePaletteResolver resolver,
                IRichSurfaceHost surface,
                TicketWorkbenchTabManager manager,
                Func<string, Task> closeTab)
                : base(host, resolver, surface)
            {
                _manager = manager;
                _closeTab = closeTab;
                MouseLeftButtonDown += OnMouseDown;
                MouseDown += OnMiddleMouseDown;
            }

            protected override Size MeasureOverride(Size availableSize)
            {
                double h = Math.Max(28.0, Resolver.BuildMetricsSnapshot().ControlHeight + 4.0);
                return new Size(double.IsInfinity(availableSize.Width) ? 400 : availableSize.Width, h);
            }

            private void OnMouseDown(object sender, MouseButtonEventArgs e)
            {
                Point pt = e.GetPosition(this);
                for (int i = 0; i < _hits.Count; i++)
                {
                    if (_hits[i].CloseHit.Contains(pt))
                    {
                        _ = _closeTab(_hits[i].TabKey);
                        e.Handled = true;
                        return;
                    }
                    if (_hits[i].Pill.Contains(pt))
                    {
                        _manager.FocusTab(_hits[i].TabKey);
                        e.Handled = true;
                        return;
                    }
                }
            }

            private void OnMiddleMouseDown(object sender, MouseButtonEventArgs e)
            {
                if (e.ChangedButton != MouseButton.Middle) return;
                Point pt = e.GetPosition(this);
                for (int i = 0; i < _hits.Count; i++)
                {
                    if (_hits[i].Pill.Contains(pt))
                    {
                        _ = _closeTab(_hits[i].TabKey);
                        e.Handled = true;
                        return;
                    }
                }
            }

            protected override void OnRender(DrawingContext dc)
            {
                _hits.Clear();
                double width = ActualWidth;
                double height = ActualHeight;
                if (width <= 2 || height <= 2) return;

                RichSurfaceMetricsSnapshot m = Resolver.BuildMetricsSnapshot();
                Brush? band = Resolver.ResolveBrush(this, "Band");
                Brush? raised = Resolver.ResolveBrush(this, "SurfaceRaised");
                Brush? selected = Resolver.ResolveBrush(this, "SurfaceSelected");
                Brush? ink = Resolver.ResolveBrush(this, "TextPrimary");
                Brush? muted = Resolver.ResolveBrush(this, "TextMuted");
                Brush? warnInk = Resolver.ResolveBrush(this, "WarningInk");
                Brush? dangerInk = Resolver.ResolveBrush(this, "DangerInk");
                Pen? hairline = Resolver.CreatePen(this, "Hairline", m.BorderThickness);
                Pen? accentPen = Resolver.CreatePen(this, "Accent", 1.5);

                dc.DrawRectangle(band, hairline, new Rect(0, 0, width, height));

                IReadOnlyList<TicketWorkbenchTabEntry> tabs = _manager.DockedTabs;
                double x = m.Gap;
                double pillH = Math.Max(20.0, height - 6.0);
                double y = (height - pillH) * 0.5;

                for (int i = 0; i < tabs.Count; i++)
                {
                    TicketWorkbenchTabEntry tab = tabs[i];
                    bool isActive = string.Equals(tab.TabKey, _manager.ActiveTabKey, StringComparison.OrdinalIgnoreCase);
                    string badge = tab.BadgeText;
                    string caption = (badge.Length > 0 ? badge + " " : string.Empty) + tab.DisplayTitle;
                    Brush? fg = tab.HasConflict ? dangerInk : (tab.HasStatusEditBlock || tab.IsDirty ? warnInk : (isActive ? ink : muted));
                    FormattedText ft = CreateText(caption, m.SmallTextSize, fg, weight: isActive ? FontWeights.SemiBold : FontWeights.Normal);
                    FormattedText closeFt = CreateText("x", m.SmallTextSize, muted, weight: FontWeights.Bold);
                    double pillW = Math.Min(320.0, ft.WidthIncludingTrailingWhitespace + closeFt.WidthIncludingTrailingWhitespace + 26.0);
                    if (x + pillW > width - m.Gap) break;

                    var pillRect = new Rect(x, y, pillW, pillH);
                    dc.DrawRectangle(isActive ? selected : raised, isActive ? accentPen : hairline, pillRect);
                    ft.MaxTextWidth = Math.Max(16.0, pillW - closeFt.WidthIncludingTrailingWhitespace - 18.0);
                    ft.MaxLineCount = 1;
                    ft.Trimming = TextTrimming.CharacterEllipsis;
                    double ty = y + (pillH - ft.Height) * 0.5;
                    dc.DrawText(ft, new Point(x + 8.0, ty));

                    var closeRect = new Rect(pillRect.Right - 20.0, y, 20.0, pillH);
                    dc.DrawText(closeFt, new Point(closeRect.Left + 6.0, y + (pillH - closeFt.Height) * 0.5));
                    _hits.Add((pillRect, closeRect, tab.TabKey));
                    x += pillW + 4.0;
                }
            }
        }

        private sealed class WorkbenchHeaderBannerElement : RichSurfaceElementBase
        {
            private readonly TicketWorkbenchView _owner;

            public WorkbenchHeaderBannerElement(PqKitHost host, RichSurfacePaletteResolver resolver, TicketWorkbenchView owner)
                : base(host, resolver, owner)
            {
                _owner = owner;
            }

            protected override Size MeasureOverride(Size availableSize)
            {
                RichSurfaceMetricsSnapshot m = Resolver.BuildMetricsSnapshot();
                double h = m.LineHeight * 2.0 + m.Gap * 2.0 + 4.0;
                return new Size(double.IsInfinity(availableSize.Width) ? 400 : availableSize.Width, h);
            }

            protected override void OnRender(DrawingContext dc)
            {
                double width = ActualWidth;
                double height = ActualHeight;
                if (width <= 2 || height <= 2) return;

                TicketWorkbenchTabEntry? entry = _owner.ActiveEntry;
                if (entry?.Document == null) return;

                TicketHeaderMetadata meta = entry.Document.Metadata;
                RichSurfaceMetricsSnapshot m = Resolver.BuildMetricsSnapshot();
                Brush? band = Resolver.ResolveBrush(this, "SurfaceSunken");
                Brush? primary = Resolver.ResolveBrush(this, "TextPrimary");
                Brush? muted = Resolver.ResolveBrush(this, "TextMuted");
                Pen? hairline = Resolver.CreatePen(this, "Hairline", m.BorderThickness);

                dc.DrawRectangle(band, hairline, new Rect(0, 0, width, height));

                double x = m.Gutter;
                double row1Y = m.Gap;
                TicketWorkbenchStatusBadge badge = TicketWorkbenchStatusBadge.FromStatus(meta.Status, meta.IsArchived);
                Brush? badgeFill = Resolver.ResolveBrush(this, badge.FillRole);
                Brush? badgeInk = Resolver.ResolveBrush(this, badge.ToneRole);
                FormattedText badgeFt = CreateText(badge.Label, m.SmallTextSize, badgeInk, weight: FontWeights.SemiBold);
                var badgeRect = new Rect(x, row1Y, badgeFt.WidthIncludingTrailingWhitespace + 12.0, m.LineHeight);
                dc.DrawRectangle(badgeFill, hairline, badgeRect);
                dc.DrawText(badgeFt, new Point(x + 6.0, row1Y + (m.LineHeight - badgeFt.Height) * 0.5));
                x = badgeRect.Right + m.Gap;

                if (meta.IsReadOnly)
                {
                    Brush? lockFill = Resolver.ResolveBrush(this, "LockTint");
                    Brush? warnInk = Resolver.ResolveBrush(this, "WarningInk");
                    FormattedText roFt = CreateText(TicketWorkbenchTabManager.ArchivedReadOnlyBadge, m.SmallTextSize, warnInk, weight: FontWeights.Bold);
                    var roRect = new Rect(x, row1Y, roFt.WidthIncludingTrailingWhitespace + 12.0, m.LineHeight);
                    dc.DrawRectangle(lockFill, hairline, roRect);
                    dc.DrawText(roFt, new Point(x + 6.0, row1Y + (m.LineHeight - roFt.Height) * 0.5));
                    x = roRect.Right + m.Gap;
                }

                string titleText = string.IsNullOrWhiteSpace(meta.Title) ? entry.DisplayTitle : (entry.DisplayTitle + " - " + meta.Title);
                FormattedText titleFt = CreateText(titleText, m.TitleTextSize, primary, weight: FontWeights.SemiBold);
                titleFt.MaxTextWidth = Math.Max(40.0, width - x - m.Gutter);
                titleFt.MaxLineCount = 1;
                titleFt.Trimming = TextTrimming.CharacterEllipsis;
                dc.DrawText(titleFt, new Point(x, row1Y + (m.LineHeight - titleFt.Height) * 0.5));

                string priority = meta.Priority.HasValue ? meta.Priority.Value.ToString(CultureInfo.InvariantCulture) : "-";
                string complexity = meta.ComplexityGrade.HasValue ? meta.ComplexityGrade.Value.ToString(CultureInfo.InvariantCulture) : "-";
                string age = string.IsNullOrWhiteSpace(meta.AgeDisplay) ? "-" : meta.AgeDisplay;
                string pkg = string.IsNullOrWhiteSpace(meta.ReleasePackage) ? "-" : meta.ReleasePackage;
                string metaLine = $"Priority: {priority}  |  Complexity: {complexity}  |  Age: {age}  |  Package: {pkg}";
                if (meta.IsReadOnly && !string.IsNullOrWhiteSpace(meta.ReadOnlyReason))
                {
                    metaLine += "  |  " + meta.ReadOnlyReason;
                }
                else if (!string.IsNullOrWhiteSpace(_owner._noticeMessage))
                {
                    metaLine += "  |  " + _owner._noticeMessage;
                }

                Brush? line2Brush = _owner._noticeIsError && !meta.IsReadOnly
                    ? Resolver.ResolveBrush(this, "DangerInk")
                    : muted;
                FormattedText metaFt = CreateText(metaLine, m.SmallTextSize, line2Brush);
                metaFt.MaxTextWidth = Math.Max(40.0, width - 2.0 * m.Gutter);
                metaFt.MaxLineCount = 1;
                metaFt.Trimming = TextTrimming.CharacterEllipsis;
                dc.DrawText(metaFt, new Point(m.Gutter, row1Y + m.LineHeight + 2.0));
            }
        }

        private sealed class WorkbenchBannerElement : RichSurfaceElementBase
        {
            private readonly string _text;
            private readonly string _fillRole;
            private readonly string _borderRole;
            private readonly string _inkRole;

            public WorkbenchBannerElement(
                PqKitHost host,
                RichSurfacePaletteResolver resolver,
                IRichSurfaceHost surface,
                string text,
                string fillRole,
                string borderRole,
                string inkRole)
                : base(host, resolver, surface)
            {
                _text = text;
                _fillRole = fillRole;
                _borderRole = borderRole;
                _inkRole = inkRole;
            }

            protected override Size MeasureOverride(Size availableSize)
            {
                RichSurfaceMetricsSnapshot m = Resolver.BuildMetricsSnapshot();
                return new Size(double.IsInfinity(availableSize.Width) ? 200 : availableSize.Width, Math.Max(26.0, m.LineHeight + 10.0));
            }

            protected override void OnRender(DrawingContext dc)
            {
                double w = ActualWidth;
                double h = ActualHeight;
                if (w <= 2 || h <= 2) return;
                RichSurfaceMetricsSnapshot m = Resolver.BuildMetricsSnapshot();
                Brush? fill = Resolver.ResolveBrush(this, _fillRole);
                Brush? ink = Resolver.ResolveBrush(this, _inkRole);
                Pen? border = Resolver.CreatePen(this, _borderRole, m.BorderThickness);
                dc.DrawRectangle(fill, border, new Rect(0, 0, w, h));
                FormattedText ft = CreateText(_text, m.SmallTextSize, ink, weight: FontWeights.SemiBold);
                ft.MaxTextWidth = Math.Max(20.0, w - 2.0 * m.Gutter);
                ft.MaxLineCount = 1;
                ft.Trimming = TextTrimming.CharacterEllipsis;
                dc.DrawText(ft, new Point(m.Gutter, (h - ft.Height) * 0.5));
            }
        }

        private sealed class WorkbenchFindStatusElement : RichSurfaceElementBase
        {
            private readonly TicketWorkbenchView _owner;

            public WorkbenchFindStatusElement(PqKitHost host, RichSurfacePaletteResolver resolver, TicketWorkbenchView owner)
                : base(host, resolver, owner)
            {
                _owner = owner;
            }

            protected override Size MeasureOverride(Size availableSize)
            {
                return new Size(92.0, Math.Max(22.0, Resolver.BuildMetricsSnapshot().ControlHeight));
            }

            protected override void OnRender(DrawingContext dc)
            {
                TicketWorkbenchTabEntry? entry = _owner.ActiveEntry;
                string label = "0 / 0";
                if (entry != null && entry.Editor.FindMatchCount > 0)
                {
                    label = $"{entry.Editor.ActiveFindMatchIndex + 1} / {entry.Editor.FindMatchCount}";
                }
                RichSurfaceMetricsSnapshot m = Resolver.BuildMetricsSnapshot();
                Brush? muted = Resolver.ResolveBrush(this, "TextMuted");
                FormattedText ft = CreateText(label, m.SmallTextSize, muted);
                dc.DrawText(ft, new Point(6.0, Math.Max(0.0, (ActualHeight - ft.Height) * 0.5)));
            }
        }

        private sealed class WorkbenchEmptyStateElement : RichSurfaceElementBase
        {
            public WorkbenchEmptyStateElement(PqKitHost host, RichSurfacePaletteResolver resolver, IRichSurfaceHost surface)
                : base(host, resolver, surface)
            {
            }

            protected override void OnRender(DrawingContext dc)
            {
                double w = ActualWidth;
                double h = ActualHeight;
                if (w <= 2 || h <= 2) return;
                RichSurfaceMetricsSnapshot m = Resolver.BuildMetricsSnapshot();
                Brush? bg = Resolver.ResolveBrush(this, "SurfaceRaised");
                Brush? ink = Resolver.ResolveBrush(this, "TextMuted");
                dc.DrawRectangle(bg, null, new Rect(0, 0, w, h));
                FormattedText ft = CreateText(TicketWorkbenchTabManager.EmptyStateMessage, m.TextSize, ink);
                ft.MaxTextWidth = Math.Max(120.0, w - 4.0 * m.Gutter);
                double x = Math.Max(m.Gutter, (w - ft.Width) * 0.5);
                double y = Math.Max(m.Gutter, (h - ft.Height) * 0.5);
                dc.DrawText(ft, new Point(x, y));
            }
        }
    }
}
