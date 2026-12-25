#nullable enable
// CANONR-1051 (child 5/5 of CANONR-0941): modular Code Changes & Safety-Net Inspector panel
// implementing IPqPanelModule for both docked Tab and independent TearOffWindow hosting.
// Exposes FocusProject, FocusPass, FocusSafetyNet, and a read-only ICodeChangesFeed accessor.
// Persists preferences through PqKitHost and modern-ui-state.json.
// Strictly zero XAML, zero raw WPF controls, zero hex/color literals, zero WinForms, and zero
// listening network ports (invariant 11).
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using PQShell.Modern.Data;
using PQShell.Modern.Surfaces;
#if !PQSHELL_CODECHANGES_CORE_ONLY
using System.Windows;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.State;
using PQShell.Modern.Ui;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.CodeChanges
{
    /// <summary>
    /// Decoupled navigation contract used by Project Workspace, Worker Observatory, and Recent
    /// Passes panels to jump directly into the Code Changes &amp; Safety-Net Inspector.
    /// </summary>
    public interface ICodeChangesNavigator
    {
        void FocusProject(string repoKey);
        void FocusPass(PortfolioPassItem pass);
        void FocusSafetyNet(string? repoKey = null);
    }

    /// <summary>
    /// Pure-.NET mapping helpers between persisted UI state tokens and Code Changes enums.
    /// </summary>
    public static class CodeChangesStateMapper
    {
        public const string TabChangesToken = "changes";
        public const string TabSafetyNetToken = "safety-net";
        public const string LayoutAutoToken = "auto";
        public const string LayoutSideBySideToken = "side-by-side";
        public const string LayoutUnifiedToken = "unified";

        public static string ToTabToken(CodeChangesInspectorTab tab)
        {
            return tab == CodeChangesInspectorTab.SafetyNet ? TabSafetyNetToken : TabChangesToken;
        }

        public static CodeChangesInspectorTab ParseTabToken(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "safety-net" or "safetynet" or "safety_net" or "backups" => CodeChangesInspectorTab.SafetyNet,
                _ => CodeChangesInspectorTab.LiveChanges
            };
        }

        public static string ToLayoutModeToken(DiffLayoutPreference preference)
        {
            return preference switch
            {
                DiffLayoutPreference.SideBySide => LayoutSideBySideToken,
                DiffLayoutPreference.Unified => LayoutUnifiedToken,
                _ => LayoutAutoToken
            };
        }

        public static DiffLayoutPreference ParseLayoutModeToken(string? raw)
        {
            return (raw ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "side-by-side" or "sidebyside" or "side_by_side" or "split" => DiffLayoutPreference.SideBySide,
                "unified" or "inline" => DiffLayoutPreference.Unified,
                _ => DiffLayoutPreference.Auto
            };
        }
    }

#if !PQSHELL_CODECHANGES_CORE_ONLY
    public sealed class CodeChangesPanelModule : IPqPanelModule, ICodeChangesNavigator, IDisposable
    {
        private readonly PqModuleDescriptor _descriptor;
        private readonly PqKitHost _host;
        private readonly CodeChangesCoordinator _coordinator;
        private readonly bool _ownsCoordinator;
        private readonly SafetyNetHealthService _safetyNetService;
        private readonly SnapshotRestoreService _snapshotService;
        private readonly GuardedCommitService _commitService;
        private readonly List<CodeChangesInspectorView> _views = new List<CodeChangesInspectorView>(2);

        private Func<IntPtr>? _ownerHandleProvider;
        private CodeChangesInspectorTab _activeTab;
        private DiffLayoutPreference _layoutPreference;
        private bool _ignoreWhitespace;
        private bool _wordWrap;
        private string _selectedRepoKey;
        private bool _syncingPreferences;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;
        private bool _disposed;

        public CodeChangesPanelModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            IPortfolioDataService dataService,
            CodeChangesCoordinator? coordinator = null,
            SafetyNetHealthService? safetyNetService = null,
            SnapshotRestoreService? snapshotService = null,
            GuardedCommitService? commitService = null,
            Func<IntPtr>? ownerHandleProvider = null)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _host = host ?? throw new ArgumentNullException(nameof(host));
            if (dataService == null)
            {
                throw new ArgumentNullException(nameof(dataService));
            }

            if (coordinator != null)
            {
                _coordinator = coordinator;
                _ownsCoordinator = false;
            }
            else
            {
                _coordinator = new CodeChangesCoordinator(new GitWorkingTreeScanner(), dataService);
                _ownsCoordinator = true;
            }

            _safetyNetService = safetyNetService ?? new SafetyNetHealthService(dataService.PortfolioRoot, dataService);
            string? snapshotScriptPath = ResolveSnapshotScriptPath(dataService);
            _snapshotService = snapshotService ?? new SnapshotRestoreService(_safetyNetService, snapshotScriptPath);
            _commitService = commitService ?? new GuardedCommitService();
            _ownerHandleProvider = ownerHandleProvider;

            _activeTab = CodeChangesStateMapper.ParseTabToken(_host.CodeChangesActiveTab);
            _layoutPreference = CodeChangesStateMapper.ParseLayoutModeToken(_host.CodeChangesDiffLayoutMode);
            _ignoreWhitespace = _host.CodeChangesIgnoreWhitespace;
            _wordWrap = _host.CodeChangesWordWrap;
            _selectedRepoKey = ModernUiStateStore.NormalizeCodeChangesSelectedRepo(_host.CodeChangesSelectedRepo);

            if (!string.IsNullOrEmpty(_selectedRepoKey))
            {
                _coordinator.SetSelectedRepo(_selectedRepoKey);
            }

            _host.CodeChangesSettingsChanged += OnHostCodeChangesSettingsChanged;
        }

        public event EventHandler? FocusCodeChangesRequested;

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

        public ICodeChangesFeed Feed => _coordinator;
        public CodeChangesCoordinator Coordinator => _coordinator;
        public SafetyNetHealthService SafetyNetService => _safetyNetService;
        public SnapshotRestoreService SnapshotService => _snapshotService;
        public GuardedCommitService CommitService => _commitService;
        public CodeChangesInspectorTab ActiveTab => _activeTab;

        public void SetOwnerHandleProvider(Func<IntPtr>? provider)
        {
            _ownerHandleProvider = provider;
        }

        public PageContent GetOrCreateContent(PqModuleHostMode hostMode)
        {
            if (hostMode == PqModuleHostMode.TearOffWindow)
            {
                if (!SupportsTearOffWindow)
                {
                    throw new NotSupportedException($"Module '{Id}' does not support tear-off window hosting.");
                }

                _tearOffContent ??= BuildPage();
                return _tearOffContent;
            }

            if (!SupportsTabHost)
            {
                throw new NotSupportedException($"Module '{Id}' does not support tab hosting.");
            }

            _tabContent ??= BuildPage();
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

        public void FocusProject(string repoKey)
        {
            string cleanKey = ModernUiStateStore.NormalizeCodeChangesSelectedRepo(repoKey);
            _activeTab = CodeChangesInspectorTab.LiveChanges;
            _syncingPreferences = true;
            try
            {
                _host.SetCodeChangesActiveTab(CodeChangesStateMapper.ToTabToken(_activeTab), persist: true);
                if (!string.IsNullOrEmpty(cleanKey))
                {
                    _selectedRepoKey = cleanKey;
                    _host.SetCodeChangesSelectedRepo(cleanKey, persist: true);
                }
            }
            finally
            {
                _syncingPreferences = false;
            }

            if (!string.IsNullOrEmpty(cleanKey))
            {
                _coordinator.SetSelectedRepo(cleanKey);
                _ = _coordinator.RefreshActiveAndSelectedAsync(force: true);
            }

            DispatchToViews(view => view.FocusProject(cleanKey));
            FocusCodeChangesRequested?.Invoke(this, EventArgs.Empty);
        }

        public void FocusPass(PortfolioPassItem pass)
        {
            if (pass == null)
            {
                throw new ArgumentNullException(nameof(pass));
            }

            string cleanRepo = ModernUiStateStore.NormalizeCodeChangesSelectedRepo(pass.Repo);
            _activeTab = CodeChangesInspectorTab.LiveChanges;
            _syncingPreferences = true;
            try
            {
                _host.SetCodeChangesActiveTab(CodeChangesStateMapper.ToTabToken(_activeTab), persist: true);
                if (!string.IsNullOrEmpty(cleanRepo))
                {
                    _selectedRepoKey = cleanRepo;
                    _host.SetCodeChangesSelectedRepo(cleanRepo, persist: true);
                }
            }
            finally
            {
                _syncingPreferences = false;
            }

            _coordinator.SetPassContext(pass);
            _ = _coordinator.RefreshActiveAndSelectedAsync(force: true);
            DispatchToViews(view => view.FocusPass(pass));
            FocusCodeChangesRequested?.Invoke(this, EventArgs.Empty);
        }

        public void FocusSafetyNet(string? repoKey = null)
        {
            string cleanKey = ModernUiStateStore.NormalizeCodeChangesSelectedRepo(repoKey);
            _activeTab = CodeChangesInspectorTab.SafetyNet;
            _syncingPreferences = true;
            try
            {
                _host.SetCodeChangesActiveTab(CodeChangesStateMapper.ToTabToken(_activeTab), persist: true);
                if (!string.IsNullOrEmpty(cleanKey))
                {
                    _selectedRepoKey = cleanKey;
                    _host.SetCodeChangesSelectedRepo(cleanKey, persist: true);
                }
            }
            finally
            {
                _syncingPreferences = false;
            }

            if (!string.IsNullOrEmpty(cleanKey))
            {
                _coordinator.SetSelectedRepo(cleanKey);
            }

            DispatchToViews(view => view.FocusSafetyNet(string.IsNullOrEmpty(cleanKey) ? null : cleanKey));
            FocusCodeChangesRequested?.Invoke(this, EventArgs.Empty);
        }

        public void ResetView()
        {
            for (int i = 0; i < _views.Count; i++)
            {
                DetachViewHandlers(_views[i]);
                _views[i].Dispose();
            }

            _views.Clear();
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
            _host.CodeChangesSettingsChanged -= OnHostCodeChangesSettingsChanged;
            ResetView();
            if (_ownsCoordinator)
            {
                _coordinator.Dispose();
            }
        }

        private PageContent BuildPage()
        {
            return new CustomPage
            {
                Create = _ => CreateView(),
                Commands = Array.Empty<KitCommand>()
            };
        }

        private CodeChangesInspectorView CreateView()
        {
            var view = new CodeChangesInspectorView(
                _host,
                _coordinator,
                _safetyNetService,
                _snapshotService,
                _commitService,
                () => _ownerHandleProvider?.Invoke() ?? IntPtr.Zero);

            ApplyPreferencesToView(view);

            view.Controller.ActiveTabChanged += OnViewActiveTabChanged;
            view.Controller.StateChanged += OnViewControllerStateChanged;
            view.DiffTabControl.DiffViewerHost.LayoutPreferenceChanged += OnViewLayoutPreferenceChanged;
            view.DiffTabControl.DiffViewerHost.IgnoreWhitespaceChanged += OnViewIgnoreWhitespaceChanged;
            view.DiffTabControl.DiffViewerHost.WordWrapChanged += OnViewWordWrapChanged;
            view.Loaded += OnViewLoaded;

            _views.Add(view);
            return view;
        }

        private void DetachViewHandlers(CodeChangesInspectorView view)
        {
            view.Controller.ActiveTabChanged -= OnViewActiveTabChanged;
            view.Controller.StateChanged -= OnViewControllerStateChanged;
            view.DiffTabControl.DiffViewerHost.LayoutPreferenceChanged -= OnViewLayoutPreferenceChanged;
            view.DiffTabControl.DiffViewerHost.IgnoreWhitespaceChanged -= OnViewIgnoreWhitespaceChanged;
            view.DiffTabControl.DiffViewerHost.WordWrapChanged -= OnViewWordWrapChanged;
            view.Loaded -= OnViewLoaded;
        }

        private void OnViewLoaded(object sender, RoutedEventArgs e)
        {
            if (_disposed || sender is not CodeChangesInspectorView view)
            {
                return;
            }

            _coordinator.Start();
            _ = view.Controller.RefreshAsync();
        }

        private void OnViewActiveTabChanged(object? sender, CodeChangesInspectorTab tab)
        {
            if (_disposed || _syncingPreferences)
            {
                return;
            }

            _activeTab = tab;
            _syncingPreferences = true;
            try
            {
                _host.SetCodeChangesActiveTab(CodeChangesStateMapper.ToTabToken(tab), persist: true);
                SyncAllViews();
            }
            finally
            {
                _syncingPreferences = false;
            }
        }

        private void OnViewControllerStateChanged(object? sender, EventArgs e)
        {
            if (_disposed || _syncingPreferences || sender is not CodeChangesInspectorController controller)
            {
                return;
            }

            string currentRepo = ModernUiStateStore.NormalizeCodeChangesSelectedRepo(controller.SelectedRepoKey);
            if (string.Equals(_selectedRepoKey, currentRepo, StringComparison.Ordinal))
            {
                return;
            }

            _selectedRepoKey = currentRepo;
            _syncingPreferences = true;
            try
            {
                _host.SetCodeChangesSelectedRepo(currentRepo, persist: true);
            }
            finally
            {
                _syncingPreferences = false;
            }
        }

        private void OnViewLayoutPreferenceChanged(object? sender, DiffLayoutPreference preference)
        {
            if (_disposed || _syncingPreferences)
            {
                return;
            }

            _layoutPreference = preference;
            _syncingPreferences = true;
            try
            {
                _host.SetCodeChangesDiffLayoutMode(CodeChangesStateMapper.ToLayoutModeToken(preference), persist: true);
                SyncAllViews();
            }
            finally
            {
                _syncingPreferences = false;
            }
        }

        private void OnViewIgnoreWhitespaceChanged(object? sender, bool ignore)
        {
            if (_disposed || _syncingPreferences)
            {
                return;
            }

            _ignoreWhitespace = ignore;
            _syncingPreferences = true;
            try
            {
                _host.SetCodeChangesIgnoreWhitespace(ignore, persist: true);
                SyncAllViews();
            }
            finally
            {
                _syncingPreferences = false;
            }
        }

        private void OnViewWordWrapChanged(object? sender, bool wrap)
        {
            if (_disposed || _syncingPreferences)
            {
                return;
            }

            _wordWrap = wrap;
            _syncingPreferences = true;
            try
            {
                _host.SetCodeChangesWordWrap(wrap, persist: true);
                SyncAllViews();
            }
            finally
            {
                _syncingPreferences = false;
            }
        }

        private void OnHostCodeChangesSettingsChanged(object? sender, EventArgs e)
        {
            if (_disposed || _syncingPreferences)
            {
                return;
            }

            _syncingPreferences = true;
            try
            {
                _activeTab = CodeChangesStateMapper.ParseTabToken(_host.CodeChangesActiveTab);
                _layoutPreference = CodeChangesStateMapper.ParseLayoutModeToken(_host.CodeChangesDiffLayoutMode);
                _ignoreWhitespace = _host.CodeChangesIgnoreWhitespace;
                _wordWrap = _host.CodeChangesWordWrap;
                _selectedRepoKey = ModernUiStateStore.NormalizeCodeChangesSelectedRepo(_host.CodeChangesSelectedRepo);
                SyncAllViews();
            }
            finally
            {
                _syncingPreferences = false;
            }
        }

        private void SyncAllViews()
        {
            for (int i = 0; i < _views.Count; i++)
            {
                CodeChangesInspectorView view = _views[i];
                if (view.Dispatcher.CheckAccess())
                {
                    ApplyPreferencesToView(view);
                }
                else
                {
                    _ = view.Dispatcher.BeginInvoke(new Action(() => ApplyPreferencesToView(view)));
                }
            }
        }

        private void ApplyPreferencesToView(CodeChangesInspectorView view)
        {
            bool previousSync = _syncingPreferences;
            _syncingPreferences = true;
            try
            {
                view.Controller.SetActiveTab(_activeTab);
                if (view.DiffTabControl.DiffViewerHost.Controller.LayoutPreference != _layoutPreference)
                {
                    view.DiffTabControl.DiffViewerHost.SetLayoutPreference(_layoutPreference);
                }

                if (view.DiffTabControl.DiffViewerHost.Controller.IgnoreWhitespace != _ignoreWhitespace)
                {
                    view.DiffTabControl.DiffViewerHost.SetIgnoreWhitespace(_ignoreWhitespace);
                }

                if (view.DiffTabControl.DiffViewerHost.Controller.WordWrap != _wordWrap)
                {
                    view.DiffTabControl.DiffViewerHost.SetWordWrap(_wordWrap);
                }

                if (!string.IsNullOrEmpty(_selectedRepoKey) &&
                    !string.Equals(view.Controller.SelectedRepoKey, _selectedRepoKey, StringComparison.OrdinalIgnoreCase))
                {
                    view.Controller.SelectProject(_selectedRepoKey);
                }
            }
            finally
            {
                _syncingPreferences = previousSync;
            }
        }

        private void DispatchToViews(Action<CodeChangesInspectorView> action)
        {
            for (int i = 0; i < _views.Count; i++)
            {
                CodeChangesInspectorView view = _views[i];
                if (view.Dispatcher.CheckAccess())
                {
                    action(view);
                }
                else
                {
                    _ = view.Dispatcher.BeginInvoke(new Action(() => action(view)));
                }
            }
        }

        private StatusLine BuildTearOffStatusLine(PqKitHost host)
        {
            CodeChangesSnapshot snap = _coordinator.CurrentSnapshot;
            string tabLabel = _activeTab == CodeChangesInspectorTab.SafetyNet ? "Safety-Net" : "Live Changes";
            string theme = host.IsHighContrast ? "High Contrast" : host.ThemeMode;
            Tone tone = snap.DirtyRepoCount > 0 ? Tone.Info : Tone.Neutral;

            return new StatusLine
            {
                Tone = tone,
                Text = string.Format(
                    CultureInfo.InvariantCulture,
                    "{0} | {1} | Dirty: {2} ({3} files) | Theme: {4} | Density: {5}",
                    Title,
                    tabLabel,
                    snap.DirtyRepoCount,
                    snap.TotalChangedFileCount,
                    theme,
                    host.DensityMode)
            };
        }

        private static string? ResolveSnapshotScriptPath(IPortfolioDataService dataService)
        {
            if (dataService is FilePortfolioDataService fileSvc && !string.IsNullOrWhiteSpace(fileSvc.PqScriptPath))
            {
                string? dir = Path.GetDirectoryName(fileSvc.PqScriptPath);
                if (!string.IsNullOrEmpty(dir))
                {
                    string candidate = Path.Combine(dir, "snapshot-repos.ps1");
                    if (File.Exists(candidate))
                    {
                        return candidate;
                    }
                }
            }

            return null;
        }
    }
#endif
}
