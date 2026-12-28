#nullable enable
// CANONR-1035 (child 5/6 of CANONR-0937): modular Inbox & Quiz panel implementing IPqPanelModule
// for both docked Tab and independent TearOffWindow (KitWindow) hosting. Hosts the default
// Inbox & Quiz Workbench alongside a switchable Portfolio Queue table view (preserving existing
// QueuePanelModule behavior with zero regressions) and exposes a read-only GetCurrentSnapshot()
// accessor for future CANONR-0943/CANONR-0945 integration (zero listening network ports).
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.State;
#if !PQSHELL_INBOX_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.Ui;
using PQShell.Modern.Ui.Panels;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.InboxQuiz
{
    /// <summary>
    /// Pure-.NET controller managing view-mode switching between the Inbox &amp; Quiz Workbench
    /// and the Portfolio Queue view, preference export, and read-only snapshot access.
    /// </summary>
    public sealed class InboxQuizModuleController : IDisposable
    {
        private readonly Action<InboxQuizPreferencesRecord>? _onPreferencesChanged;
        private string _activeViewMode;
        private bool _disposed;

        public InboxQuizModuleController(
            InboxWorkbenchController workbench,
            string? initialViewMode = null,
            Action<InboxQuizPreferencesRecord>? onPreferencesChanged = null)
        {
            Workbench = workbench ?? throw new ArgumentNullException(nameof(workbench));
            _onPreferencesChanged = onPreferencesChanged;
            _activeViewMode = ModernUiStateStore.NormalizeInboxQuizViewMode(initialViewMode);

            Workbench.SnapshotChanged += OnWorkbenchSnapshotChanged;
            Workbench.StateChanged += OnWorkbenchStateChanged;
        }

        public event EventHandler<string>? ViewModeChanged;
        public event EventHandler<InboxWorkbenchSnapshot>? SnapshotUpdated;
        public event EventHandler? StateChanged;

        public InboxWorkbenchController Workbench { get; }
        public string ActiveViewMode => _activeViewMode;
        public bool IsWorkbenchView => string.Equals(_activeViewMode, ModernUiStateStore.InboxQuizViewWorkbench, StringComparison.Ordinal);
        public bool IsPortfolioQueueView => string.Equals(_activeViewMode, ModernUiStateStore.InboxQuizViewPortfolioQueue, StringComparison.Ordinal);

        public void SetActiveViewMode(string? mode, bool notifyPreferences = true)
        {
            string normalized = ModernUiStateStore.NormalizeInboxQuizViewMode(mode);
            if (string.Equals(_activeViewMode, normalized, StringComparison.Ordinal))
            {
                return;
            }
            _activeViewMode = normalized;
            if (notifyPreferences)
            {
                _onPreferencesChanged?.Invoke(ExportPreferences());
            }
            ViewModeChanged?.Invoke(this, _activeViewMode);
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        /// <summary>
        /// Returns a read-only point-in-time snapshot of the inbox workbench for future remote
        /// bridge consumers (CANONR-0943 / CANONR-0945). Exposes zero listening network ports.
        /// </summary>
        public InboxWorkbenchSnapshot GetCurrentSnapshot()
        {
            return Workbench.GetCurrentSnapshot();
        }

        public InboxWorkbenchSnapshot Refresh(bool announceToast = false)
        {
            return Workbench.Refresh(announceToast);
        }

        public Task<InboxWorkbenchSnapshot> RefreshAsync(bool announceToast = false, CancellationToken ct = default)
        {
            return Workbench.RefreshAsync(announceToast, ct);
        }

        public InboxQuizPreferencesRecord ExportPreferences()
        {
            return Workbench.ExportPreferences(_activeViewMode);
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            Workbench.SnapshotChanged -= OnWorkbenchSnapshotChanged;
            Workbench.StateChanged -= OnWorkbenchStateChanged;
        }

        private void OnWorkbenchSnapshotChanged(object? sender, InboxWorkbenchSnapshot snapshot)
        {
            SnapshotUpdated?.Invoke(this, snapshot);
        }

        private void OnWorkbenchStateChanged(object? sender, EventArgs e)
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }
    }

#if !PQSHELL_INBOX_CORE_ONLY
    /// <summary>
    /// Modular Inbox &amp; Quiz surface (<see cref="IPqPanelModule"/>) supporting both docked
    /// <see cref="PqModuleHostMode.Tab"/> and independent <see cref="PqModuleHostMode.TearOffWindow"/>
    /// hosting, with seamless switching between the 5-tab Inbox &amp; Quiz Workbench and the
    /// preserved Portfolio Queue table view.
    /// </summary>
    public sealed class InboxQuizPanelModule : IPqPanelModule, IDisposable
    {
        private sealed class HostSlotViews
        {
            public Grid Root { get; }
            public InboxWorkbenchView WorkbenchView { get; }
            public DockPanel QueueHost { get; }
            public KitList QueueList { get; }
            public KitTextBox TargetBox { get; }
            public bool InitialLoadStarted { get; set; }

            public HostSlotViews(
                Grid root,
                InboxWorkbenchView workbenchView,
                DockPanel queueHost,
                KitList queueList,
                KitTextBox targetBox)
            {
                Root = root;
                WorkbenchView = workbenchView;
                QueueHost = queueHost;
                QueueList = queueList;
                TargetBox = targetBox;
            }
        }

        private readonly PqModuleDescriptor _descriptor;
        private readonly PqKitHost _host;
        private readonly DashboardActionCoordinator _actionCoordinator;
        private readonly QueuePanelModule _legacyQueueModule;
        private readonly InboxQuizScanner _scanner;
        private readonly InboxQuizDecisionService _decisionService;
        private readonly string _harnessRoot;
        private readonly string _portfolioRoot;
        private readonly List<HostSlotViews> _slotViews = new List<HostSlotViews>(2);

        private InboxQuizHooks _hooks;
        private InboxWorkbenchController _workbenchController;
        private InboxQuizModuleController _moduleController;
        private bool _syncingPrefs;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;
        private bool _disposed;

        public InboxQuizPanelModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            DashboardActionCoordinator actionCoordinator,
            CommandLogConsoleHost consoleHost,
            QueuePanelModule? legacyQueueModule = null,
            InboxQuizHooks? hooks = null,
            InboxQuizScanner? scanner = null,
            InboxQuizDecisionService? decisionService = null,
            string? harnessRoot = null)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _actionCoordinator = actionCoordinator ?? throw new ArgumentNullException(nameof(actionCoordinator));
            if (consoleHost == null)
            {
                throw new ArgumentNullException(nameof(consoleHost));
            }

            _legacyQueueModule = legacyQueueModule
                ?? new QueuePanelModule(_descriptor, _host, _actionCoordinator, consoleHost);
            _hooks = hooks ?? InboxQuizHooks.Empty;
            _scanner = scanner ?? new InboxQuizScanner();
            _portfolioRoot = _actionCoordinator.DataService.PortfolioRoot ?? string.Empty;
            _harnessRoot = ResolveHarnessRoot(harnessRoot);
            _decisionService = decisionService ?? new InboxQuizDecisionService(
                _harnessRoot,
                _portfolioRoot,
                portfolioDataService: _actionCoordinator.DataService);

            InboxQuizPreferencesRecord initialPrefs = ModernUiStateStore.NormalizeInboxQuiz(_host.InboxQuizPreferences);
            _workbenchController = CreateWorkbenchController(initialPrefs);
            _moduleController = CreateModuleController(_workbenchController, initialPrefs.ViewMode);

            _host.InboxQuizPreferencesChanged += OnHostInboxQuizPreferencesChanged;
        }

        public event EventHandler<InboxWorkbenchSnapshot>? SnapshotUpdated;

        public string Id => _descriptor.Id;
        public string Title => _descriptor.Title;
        public string IconId => _descriptor.IconId;
        public string HelpTopicKey => _descriptor.HelpTopicKey;
        public string SectionId => _descriptor.SectionId;
        public string SectionTitle => _descriptor.SectionTitle;
        public string IdentityInk => _descriptor.IdentityInk;
        public string Purpose => _descriptor.Purpose;
        public int Order => _descriptor.Order;
        public PqModuleHostMode SupportedHostModes => _descriptor.SupportedHostModes;
        public bool SupportsTabHost => _descriptor.SupportsTabHost;
        public bool SupportsTearOffWindow => _descriptor.SupportsTearOffWindow;
        public bool IsViewCreated => _tabContent != null || _tearOffContent != null;

        public InboxQuizModuleController ModuleController => _moduleController;
        public InboxWorkbenchController WorkbenchController => _workbenchController;
        public InboxQuizScanner Scanner => _scanner;
        public InboxQuizDecisionService DecisionService => _decisionService;
        public QueuePanelModule LegacyQueueModule => _legacyQueueModule;
        public string ActiveViewMode => _moduleController.ActiveViewMode;
        public InboxQuizHooks Hooks => _hooks;

        public InboxWorkbenchSnapshot GetCurrentSnapshot()
        {
            return _moduleController.GetCurrentSnapshot();
        }

        public void SetHooks(InboxQuizHooks? hooks)
        {
            InboxQuizHooks next = hooks ?? InboxQuizHooks.Empty;
            if (ReferenceEquals(_hooks, next))
            {
                return;
            }
            _hooks = next;

            InboxWorkbenchSnapshot previous = _workbenchController.GetCurrentSnapshot();
            InboxQuizPreferencesRecord prefs = _moduleController.ExportPreferences();

            DetachControllers();
            _workbenchController = CreateWorkbenchController(prefs);
            _workbenchController.ApplySnapshot(previous, isSourceSnapshot: true);
            _moduleController = CreateModuleController(_workbenchController, prefs.ViewMode);

            ResetView();
        }

        public void SetActiveViewMode(string mode, bool persist = true)
        {
            _moduleController.SetActiveViewMode(mode, notifyPreferences: persist);
            ApplyActiveViewVisibility(refreshQueue: true);
        }

        public Task<InboxWorkbenchSnapshot> RefreshAsync(bool announceToast = false, CancellationToken ct = default)
        {
            return _moduleController.RefreshAsync(announceToast, ct);
        }

        public PageContent GetOrCreateContent(PqModuleHostMode hostMode)
        {
            if (hostMode == PqModuleHostMode.TearOffWindow)
            {
                if (!SupportsTearOffWindow)
                {
                    throw new NotSupportedException($"Module '{Id}' does not support tear-off window hosting.");
                }
                _tearOffContent ??= BuildPage("module." + Id);
                return _tearOffContent;
            }

            if (!SupportsTabHost)
            {
                throw new NotSupportedException($"Module '{Id}' does not support tab hosting.");
            }
            _tabContent ??= BuildPage(ModernShellWindow.MainWindowId);
            return _tabContent;
        }

        public WindowSpec CreateTearOffWindowSpec(PqKitHost host)
        {
            if (host == null)
            {
                throw new ArgumentNullException(nameof(host));
            }
            if (!SupportsTearOffWindow)
            {
                throw new NotSupportedException($"Module '{Id}' does not support tear-off window hosting.");
            }

            string windowId = "pqshell-module-" + Id;
            return new WindowSpec(
                windowId,
                () => $"PQShell - {Title}",
                () => new NavTree
                {
                    Sections = new[]
                    {
                        new NavSection(SectionId, SectionTitle)
                        {
                            Collapsible = false,
                            InitiallyOpen = true,
                            Entries = new NavEntry[]
                            {
                                new PageNode(Id, Title, IconId)
                                {
                                    IdentityInk = IdentityInk,
                                    Purpose = Purpose,
                                    HelpId = HelpTopicKey,
                                    Content = () => GetOrCreateContent(PqModuleHostMode.TearOffWindow)
                                }
                            }
                        }
                    }
                })
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                DefaultWidth = Math.Max(1180, _descriptor.DefaultTearOffWidth),
                DefaultHeight = Math.Max(760, _descriptor.DefaultTearOffHeight),
                MinWidth = _descriptor.MinTearOffWidth,
                MinHeight = _descriptor.MinTearOffHeight,
                PlacementKey = "module." + Id,
                ContextKey = "module." + Id,
                HelpSurface = HelpTopicKey,
                Searchable = true,
                FirstPage = Id,
                StatusLine = () => BuildTearOffStatusLine(host)
            };
        }

        public void ResetView()
        {
            for (int i = 0; i < _slotViews.Count; i++)
            {
                _slotViews[i].WorkbenchView.Dispose();
            }
            _slotViews.Clear();
            _tabContent = null;
            _tearOffContent = null;
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _host.InboxQuizPreferencesChanged -= OnHostInboxQuizPreferencesChanged;
            ResetView();
            DetachControllers();
        }

        private InboxWorkbenchController CreateWorkbenchController(InboxQuizPreferencesRecord prefs)
        {
            return new InboxWorkbenchController(
                _portfolioRoot,
                _scanner,
                _decisionService,
                _hooks,
                prefs,
                PersistPreferences);
        }

        private InboxQuizModuleController CreateModuleController(InboxWorkbenchController workbench, string viewMode)
        {
            var moduleController = new InboxQuizModuleController(workbench, viewMode, PersistPreferences);
            moduleController.SnapshotUpdated += OnModuleSnapshotUpdated;
            moduleController.ViewModeChanged += OnModuleViewModeChanged;
            return moduleController;
        }

        private void DetachControllers()
        {
            _moduleController.SnapshotUpdated -= OnModuleSnapshotUpdated;
            _moduleController.ViewModeChanged -= OnModuleViewModeChanged;
            _moduleController.Dispose();
            _workbenchController.Dispose();
        }

        private void PersistPreferences(InboxQuizPreferencesRecord prefs)
        {
            if (_disposed || _syncingPrefs)
            {
                return;
            }
            _syncingPrefs = true;
            try
            {
                _host.UpdateInboxQuizPreferences(target =>
                {
                    target.DefaultSort = prefs.DefaultSort;
                    target.LastTab = prefs.LastTab;
                    target.ViewMode = _moduleController.ActiveViewMode;
                    target.PlatformFilter = prefs.PlatformFilter;
                }, persist: true);
            }
            finally
            {
                _syncingPrefs = false;
            }
        }

        private PageContent BuildPage(string contextKey)
        {
            return new CustomPage
            {
                Create = session => BuildHostElement(contextKey, session),
                Commands = BuildPageCommands()
            };
        }

        private FrameworkElement BuildHostElement(string contextKey, IPageSession session)
        {
            var workbenchView = new InboxWorkbenchView(_host, _workbenchController, ownsController: false);

            var targetBox = new KitTextBox
            {
                Placeholder = "Steering target (repo or repo:ticket)..",
                Text = _actionCoordinator.Steering.SelectedTarget ?? string.Empty,
            };
            AutomationProperties.SetName(targetBox, "Queue steering target");
            AutomationProperties.SetAutomationId(targetBox, "pq.inbox.queue.target");
            targetBox.TextChanged += (_, _) =>
            {
                _actionCoordinator.Steering.SelectedTarget = (targetBox.Text ?? string.Empty).Trim();
            };

            var queueBarSurface = new KitBarSurface(hairlineAtTop: false) { Child = targetBox };
            DockPanel.SetDock(queueBarSurface, Dock.Top);

            (PqDataTableHost<QueueDisplayRow> queueHost, ListSpec<QueueDisplayRow> queueSpec) =
                _legacyQueueModule.BuildQueueTable(contextKey);
            KitList queueList = queueHost.CreateKitList(queueSpec, session);

            var queueHostPanel = new DockPanel { LastChildFill = true };
            queueHostPanel.Children.Add(queueBarSurface);
            queueHostPanel.Children.Add(queueList);

            var root = new Grid();
            root.Children.Add(workbenchView);
            root.Children.Add(queueHostPanel);

            var slot = new HostSlotViews(root, workbenchView, queueHostPanel, queueList, targetBox);
            _slotViews.Add(slot);

            workbenchView.Loaded += (_, _) =>
            {
                if (!slot.InitialLoadStarted)
                {
                    slot.InitialLoadStarted = true;
                    _ = _moduleController.RefreshAsync(announceToast: false);
                }
            };

            ApplySlotVisibility(slot, refreshQueue: true);
            return root;
        }

        private KitCommand[] BuildPageCommands()
        {
            return new[]
            {
                new KitCommand("inbox.view.workbench", "Inbox & Quiz Workbench", ctx =>
                {
                    SetActiveViewMode(ModernUiStateStore.InboxQuizViewWorkbench, persist: true);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.inbox",
                    Place = CommandPlace.Bar,
                    Checked = () => _moduleController.IsWorkbenchView,
                    Description = "Show the 5-tab Inbox & Quiz Workbench."
                },
                new KitCommand("inbox.view.queue", "Portfolio Queue", ctx =>
                {
                    SetActiveViewMode(ModernUiStateStore.InboxQuizViewPortfolioQueue, persist: true);
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.density",
                    Place = CommandPlace.Bar,
                    Checked = () => _moduleController.IsPortfolioQueueView,
                    Description = "Switch to the Portfolio Queue table and steering view."
                },
                new KitCommand("inbox.refresh", "Refresh", async ctx =>
                {
                    if (_moduleController.IsPortfolioQueueView)
                    {
                        for (int i = 0; i < _slotViews.Count; i++)
                        {
                            _ = _slotViews[i].QueueList.RefreshAsync();
                        }
                    }
                    else
                    {
                        _ = await _moduleController.RefreshAsync(announceToast: true).ConfigureAwait(true);
                    }
                })
                {
                    Glyph = "action.refresh",
                    Place = CommandPlace.Bar,
                    Shortcut = "F5",
                    Description = "Refresh the active Inbox & Quiz or Portfolio Queue view (F5)."
                }
            };
        }

        private StatusLine BuildTearOffStatusLine(PqKitHost host)
        {
            InboxTabCounts counts = _workbenchController.CurrentCounts;
            Tone tone = counts.TotalWaiting > 0 ? Tone.Info : Tone.Neutral;
            string theme = host.IsHighContrast ? "High Contrast" : host.ThemeMode;

            return new StatusLine
            {
                Tone = tone,
                Text = string.Format(
                    CultureInfo.InvariantCulture,
                    "{0} | Waiting: {1} | Approvals: {2} | Questions: {3} | Theme: {4} | Density: {5}",
                    Title,
                    counts.TotalWaiting,
                    counts.SpecApprovals,
                    counts.Questions,
                    theme,
                    host.DensityMode)
            };
        }

        private void ApplyActiveViewVisibility(bool refreshQueue)
        {
            for (int i = 0; i < _slotViews.Count; i++)
            {
                ApplySlotVisibility(_slotViews[i], refreshQueue);
            }
        }

        private void ApplySlotVisibility(HostSlotViews slot, bool refreshQueue)
        {
            bool showWorkbench = _moduleController.IsWorkbenchView;
            bool showQueue = _moduleController.IsPortfolioQueueView;

            slot.WorkbenchView.Visibility = showWorkbench ? Visibility.Visible : Visibility.Collapsed;
            slot.QueueHost.Visibility = showQueue ? Visibility.Visible : Visibility.Collapsed;

            if (showQueue && refreshQueue)
            {
                string target = _actionCoordinator.Steering.SelectedTarget ?? string.Empty;
                if (!string.Equals(slot.TargetBox.Text, target, StringComparison.Ordinal))
                {
                    slot.TargetBox.Text = target;
                }
                _ = slot.QueueList.RefreshAsync();
            }
        }

        private void OnModuleSnapshotUpdated(object? sender, InboxWorkbenchSnapshot snapshot)
        {
            SnapshotUpdated?.Invoke(this, snapshot);
        }

        private void OnModuleViewModeChanged(object? sender, string mode)
        {
            _ = mode;
            for (int i = 0; i < _slotViews.Count; i++)
            {
                HostSlotViews slot = _slotViews[i];
                if (slot.Root.Dispatcher.CheckAccess())
                {
                    ApplySlotVisibility(slot, refreshQueue: true);
                }
                else
                {
                    _ = slot.Root.Dispatcher.BeginInvoke(new Action(() => ApplySlotVisibility(slot, refreshQueue: true)));
                }
            }
        }

        private void OnHostInboxQuizPreferencesChanged(object? sender, EventArgs e)
        {
            if (_syncingPrefs || _disposed)
            {
                return;
            }
            _syncingPrefs = true;
            try
            {
                InboxQuizPreferencesRecord prefs = ModernUiStateStore.NormalizeInboxQuiz(_host.InboxQuizPreferences);
                _workbenchController.SetActiveTab(InboxWorkbenchController.ParseTabKind(prefs.LastTab));
                _workbenchController.SetSortMode(InboxWorkbenchController.ParseSortMode(prefs.DefaultSort));
                _workbenchController.SetPlatformFilter(InboxWorkbenchController.ParsePlatform(prefs.PlatformFilter));
                _moduleController.SetActiveViewMode(prefs.ViewMode, notifyPreferences: false);
            }
            finally
            {
                _syncingPrefs = false;
            }
        }

        private static string ResolveHarnessRoot(string? explicitRoot)
        {
            if (!string.IsNullOrWhiteSpace(explicitRoot) && Directory.Exists(explicitRoot))
            {
                return Path.GetFullPath(explicitRoot);
            }

            string? envRoot = Environment.GetEnvironmentVariable("SZA_HARNESS_ROOT");
            if (!string.IsNullOrWhiteSpace(envRoot) && Directory.Exists(envRoot))
            {
                return Path.GetFullPath(envRoot);
            }

            try
            {
                string? dir = AppContext.BaseDirectory;
                for (int i = 0; i < 10 && !string.IsNullOrWhiteSpace(dir); i++)
                {
                    string direct = Path.Combine(dir, "spec_catalog", "update.ps1");
                    if (File.Exists(direct))
                    {
                        return Path.GetFullPath(dir);
                    }
                    string nested = Path.Combine(dir, "tools", "harness", "spec_catalog", "update.ps1");
                    if (File.Exists(nested))
                    {
                        return Path.GetFullPath(Path.Combine(dir, "tools", "harness"));
                    }
                    dir = Path.GetDirectoryName(dir);
                }
            }
            catch
            {
                // Keep empty fallback when directory probing fails.
            }

            return PQShell.Modern.Data.PqCheckout.HarnessRoot() ?? string.Empty;
        }
    }
#endif
}
