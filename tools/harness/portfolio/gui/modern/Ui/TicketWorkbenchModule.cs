#nullable enable
using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using System.Windows;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.State;
using PQShell.Modern.Workbench;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Modular Ticket Workbench panel (<see cref="IPqPanelModule"/>) implementing
    /// <see cref="ITicketWorkbenchOpener"/>, hosting multiple open tickets in tabs inside one
    /// reusable workbench view plus one-click Tear Off / Re-dock into floating <c>KitWindow</c>s.
    /// </summary>
    public sealed class TicketWorkbenchModule : IPqPanelModule, ITicketWorkbenchOpener, IDisposable
    {
        public const string ModuleId = PqSurfaceIds.TicketWorkbench;

        private readonly PqModuleDescriptor _descriptor;
        private readonly PqKitHost _host;
        private readonly IPortfolioDataService _dataService;
        private readonly ITicketQueueActions _queueActions;
        private readonly ITicketShellServices _shellServices;
        private ISelectiveSessionLauncher? _sessionLauncher;
        private readonly ITicketVoiceNoteProvider? _voiceNoteProvider;
        private readonly Action<string, bool>? _reportStatus;
        private readonly TicketWorkbenchTabManager _tabManager;

        private readonly Dictionary<string, KitWindow> _floatingWindows =
            new Dictionary<string, KitWindow>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, TicketWorkbenchView> _floatingViews =
            new Dictionary<string, TicketWorkbenchView>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> _bypassClosePrompt =
            new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> _redockingTabs =
            new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        private TicketWorkbenchView? _tabView;
        private TicketWorkbenchView? _tearOffHostView;
        private PageContent? _tabContent;
        private PageContent? _tearOffHostContent;
        private bool _disposed;

        public TicketWorkbenchModule(
            PqKitHost host,
            IPortfolioDataService dataService,
            DashboardActionCoordinator? coordinator = null,
            ITicketShellServices? shellServices = null,
            ISelectiveSessionLauncher? sessionLauncher = null,
            ITicketVoiceNoteProvider? voiceNoteProvider = null,
            PqModuleDescriptor? descriptor = null,
            Action<string, bool>? reportStatus = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            _descriptor = descriptor ?? CreateDefaultDescriptor();
            _reportStatus = reportStatus;

            _queueActions = coordinator != null
                ? new CoordinatorTicketQueueActions(coordinator)
                : new DataServiceTicketQueueActions(_dataService);
            _shellServices = shellServices ?? new WpfTicketShellServices();
            _sessionLauncher = sessionLauncher;
            _voiceNoteProvider = voiceNoteProvider;

            _tabManager = new TicketWorkbenchTabManager(
                new TicketFilePersistenceService(),
                _host.WorkbenchPreferences,
                prefs => _host.UpdateWorkbenchPreferences(wb =>
                {
                    wb.DefaultViewMode = prefs.DefaultViewMode;
                    wb.TimelineVisible = prefs.TimelineVisible;
                    wb.TimelineWidth = prefs.TimelineWidth;
                    wb.GalleryVisible = prefs.GalleryVisible;
                    wb.GalleryHeight = prefs.GalleryHeight;
                    wb.TearOffBounds = prefs.TearOffBounds;
                    wb.TicketTearOffBounds = prefs.TicketTearOffBounds;
                }, persist: true));
        }

        public event EventHandler? FocusWorkbenchRequested;

        public static PqModuleDescriptor CreateDefaultDescriptor()
        {
            return new PqModuleDescriptor
            {
                Id = ModuleId,
                Title = "Ticket Workbench",
                IconId = "pq.workbench",
                HelpTopicKey = "module." + ModuleId,
                SectionId = "workspace",
                SectionTitle = "Workspace",
                IdentityInk = "pq.workspace",
                Purpose = "Read, edit, attach evidence to, and inspect pass history for open tickets in tabs or floating windows.",
                SupportedHostModes = PqModuleHostMode.Both,
                Order = 15,
                DefaultTearOffWidth = ModernUiStateStore.DefaultWorkbenchTearOffWidth,
                DefaultTearOffHeight = ModernUiStateStore.DefaultWorkbenchTearOffHeight,
                MinTearOffWidth = ModernUiStateStore.MinWorkbenchTearOffWidth,
                MinTearOffHeight = ModernUiStateStore.MinWorkbenchTearOffHeight
            };
        }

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
        public bool IsViewCreated => _tabContent != null || _tearOffHostContent != null;

        public TicketWorkbenchTabManager TabManager => _tabManager;

        public void SetSessionLauncher(ISelectiveSessionLauncher? launcher)
        {
            _sessionLauncher = launcher;
            _tabView?.SetSessionLauncher(launcher);
            _tearOffHostView?.SetSessionLauncher(launcher);
            foreach (TicketWorkbenchView fv in _floatingViews.Values)
            {
                fv.SetSessionLauncher(launcher);
            }
        }

        public bool OpenTicket(string repoKey, string ticketId, string? specPath = null)
        {
            if (string.IsNullOrWhiteSpace(ticketId) && string.IsNullOrWhiteSpace(specPath))
            {
                return false;
            }

            string tabKey = TicketWorkbenchTabManager.NormalizeTabKey(repoKey, ticketId);
            TicketWorkbenchTabEntry? existing = _tabManager.FindTab(tabKey);
            if (existing != null)
            {
                _ = _tabManager.FocusTab(existing.TabKey);
                if (existing.HostState == TicketWorkbenchTabHostState.TornOff
                    && _floatingWindows.TryGetValue(existing.TabKey, out KitWindow? floating))
                {
                    floating.Activate();
                }
                else
                {
                    FocusWorkbenchRequested?.Invoke(this, EventArgs.Empty);
                }
                return true;
            }

            string resolvedPath = (specPath ?? string.Empty).Trim();
            string resolvedRepoRoot = string.Empty;
            if (string.IsNullOrWhiteSpace(resolvedPath))
            {
                if (!TicketWorkbenchSpecResolver.TryResolveSpecPath(
                    _dataService.PortfolioRoot,
                    repoKey,
                    ticketId,
                    out resolvedPath,
                    out resolvedRepoRoot))
                {
                    _reportStatus?.Invoke($"Could not locate specification for {tabKey}.", false);
                    return false;
                }
            }

            TicketWorkbenchOpenResult opened = _tabManager.OpenOrFocusFromPath(
                resolvedPath,
                repoKey,
                string.IsNullOrWhiteSpace(resolvedRepoRoot) ? null : resolvedRepoRoot,
                ticketId);

            if (opened.WasTornOff && _floatingWindows.TryGetValue(opened.Entry.TabKey, out KitWindow? floatWin))
            {
                floatWin.Activate();
            }
            else
            {
                FocusWorkbenchRequested?.Invoke(this, EventArgs.Empty);
            }
            return true;
        }

        public PageContent GetOrCreateContent(PqModuleHostMode hostMode)
        {
            if (hostMode == PqModuleHostMode.TearOffWindow)
            {
                if (_tearOffHostContent == null)
                {
                    _tearOffHostView = CreateView(singleTabKey: null);
                    _tearOffHostContent = _tearOffHostView.BuildPage();
                }
                return _tearOffHostContent;
            }

            if (_tabContent == null)
            {
                _tabView = CreateView(singleTabKey: null);
                _tabContent = _tabView.BuildPage();
            }
            return _tabContent;
        }

        public WindowSpec CreateTearOffWindowSpec(PqKitHost host)
        {
            var delegateModule = new DelegatePqPanelModule(_descriptor, GetOrCreateContent);
            return delegateModule.CreateTearOffWindowSpec(host);
        }

        public WindowSpec CreateTicketTearOffWindowSpec(TicketWorkbenchTabEntry entry)
        {
            if (entry == null)
            {
                throw new ArgumentNullException(nameof(entry));
            }

            PlacementRecord? bounds = entry.TearOffBounds ?? _tabManager.ResolveSavedTearOffBounds(entry.TabKey);
            string windowId = "pqshell-ticket-" + entry.TabKey.Replace(':', '-');
            string pageId = "ticket-page-" + entry.TabKey.Replace(':', '-');

            return new WindowSpec(
                windowId,
                () => entry.DisplayTitle + (entry.IsDirty ? " *" : string.Empty) + " - Ticket Workbench",
                () => new NavTree
                {
                    Sections = new[]
                    {
                        new NavSection("ticket", "Ticket")
                        {
                            Collapsible = false,
                            InitiallyOpen = true,
                            Entries = new NavEntry[]
                            {
                                new PageNode(pageId, entry.DisplayTitle, _descriptor.IconId)
                                {
                                    IdentityInk = _descriptor.IdentityInk,
                                    Purpose = "Detached Ticket Workbench window.",
                                    HelpId = _descriptor.HelpTopicKey,
                                    Content = () => GetOrCreateFloatingView(entry.TabKey).BuildPage()
                                }
                            }
                        }
                    }
                })
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                DefaultWidth = bounds?.Width ?? _descriptor.DefaultTearOffWidth,
                DefaultHeight = bounds?.Height ?? _descriptor.DefaultTearOffHeight,
                MinWidth = _descriptor.MinTearOffWidth,
                MinHeight = _descriptor.MinTearOffHeight,
                PlacementKey = "workbench.ticket." + entry.TabKey,
                ContextKey = windowId,
                HelpSurface = _descriptor.HelpTopicKey,
                Searchable = false,
                FirstPage = pageId,
                StatusLine = () => new StatusLine
                {
                    Tone = entry.HasConflict ? Tone.Danger : (entry.IsDirty ? Tone.Warning : Tone.Neutral),
                    Text = $"{entry.AccessibleLabel} | Theme: {(_host.IsHighContrast ? "High Contrast" : _host.ThemeMode)} | Density: {_host.DensityMode}"
                }
            };
        }

        public KitWindow? TearOffTabToWindow(string tabKey, IntPtr ownerHandle = default)
        {
            TicketWorkbenchTabEntry? entry = _tabManager.FindTab(tabKey);
            if (entry == null)
            {
                return null;
            }

            if (_floatingWindows.TryGetValue(entry.TabKey, out KitWindow? existing))
            {
                existing.Activate();
                return existing;
            }

            PlacementRecord? savedBounds = _tabManager.ResolveSavedTearOffBounds(entry.TabKey);
            _tabManager.TearOffTab(entry.TabKey, savedBounds);

            WindowSpec spec = CreateTicketTearOffWindowSpec(entry);
            var catalog = new KitCatalog("pqshell-modern", new[] { spec }, Array.Empty<DialogScene>());
            KitApp.Ensure(_host, catalog);

            KitWindow win = KitApp.OpenWindow(spec, ownerHandle);
            _floatingWindows[entry.TabKey] = win;
            if (savedBounds != null)
            {
                win.Left = savedBounds.Left;
                win.Top = savedBounds.Top;
                win.Width = savedBounds.Width;
                win.Height = savedBounds.Height;
            }

            string capturedKey = entry.TabKey;
            win.LocationChanged += (_, _) => PersistFloatingBounds(capturedKey, win);
            win.SizeChanged += (_, _) => PersistFloatingBounds(capturedKey, win);
            win.Closing += (_, e) => OnFloatingWindowClosing(capturedKey, win, e);
            win.Closed += (_, _) => CleanupFloatingWindow(capturedKey);
            return win;
        }

        public void RedockFloatingTab(string tabKey)
        {
            TicketWorkbenchTabEntry? entry = _tabManager.FindTab(tabKey);
            if (entry == null)
            {
                return;
            }

            PlacementRecord? bounds = null;
            if (_floatingWindows.TryGetValue(entry.TabKey, out KitWindow? win))
            {
                bounds = CaptureBounds(win);
                _bypassClosePrompt.Add(entry.TabKey);
                _redockingTabs.Add(entry.TabKey);
                try
                {
                    win.Close();
                }
                finally
                {
                    _redockingTabs.Remove(entry.TabKey);
                }
            }

            _tabManager.RedockTab(entry.TabKey, bounds);
            FocusWorkbenchRequested?.Invoke(this, EventArgs.Empty);
        }

        public void ResetView()
        {
            foreach (KitWindow win in new List<KitWindow>(_floatingWindows.Values))
            {
                try
                {
                    win.Close();
                }
                catch
                {
                    // Window may already be closing.
                }
            }
            _floatingWindows.Clear();
            foreach (TicketWorkbenchView fv in _floatingViews.Values)
            {
                fv.Dispose();
            }
            _floatingViews.Clear();

            _tabView?.Dispose();
            _tearOffHostView?.Dispose();
            _tabView = null;
            _tearOffHostView = null;
            _tabContent = null;
            _tearOffHostContent = null;
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            ResetView();
        }

        private TicketWorkbenchView CreateView(string? singleTabKey)
        {
            return new TicketWorkbenchView(
                _host,
                _dataService,
                _tabManager,
                _queueActions,
                _shellServices,
                _sessionLauncher,
                _voiceNoteProvider,
                singleTabKey,
                onTearOffRequested: key => _ = TearOffTabToWindow(key),
                onRedockRequested: RedockFloatingTab,
                reportStatus: _reportStatus);
        }

        private TicketWorkbenchView GetOrCreateFloatingView(string tabKey)
        {
            if (!_floatingViews.TryGetValue(tabKey, out TicketWorkbenchView? view))
            {
                view = CreateView(tabKey);
                _floatingViews[tabKey] = view;
            }
            return view;
        }

        private void PersistFloatingBounds(string tabKey, KitWindow win)
        {
            PlacementRecord? bounds = CaptureBounds(win);
            if (bounds != null)
            {
                _tabManager.RecordTearOffBounds(tabKey, bounds);
            }
        }

        private void OnFloatingWindowClosing(string tabKey, KitWindow win, System.ComponentModel.CancelEventArgs e)
        {
            if (_bypassClosePrompt.Remove(tabKey))
            {
                return;
            }

            TicketWorkbenchTabEntry? entry = _tabManager.FindTab(tabKey);
            if (entry == null || !entry.IsDirty)
            {
                return;
            }

            e.Cancel = true;
            _ = PromptAndCloseFloatingAsync(tabKey, win);
        }

        private async Task PromptAndCloseFloatingAsync(string tabKey, KitWindow win)
        {
            var prompt = new WpfTicketWorkbenchClosePrompt(() => win);
            TicketWorkbenchCloseResult result = await _tabManager.CloseTabAsync(tabKey, prompt).ConfigureAwait(true);
            _reportStatus?.Invoke(result.Message, result.Closed || result.Choice == TicketWorkbenchUnsavedCloseChoice.Cancel);
            if (result.Closed)
            {
                _bypassClosePrompt.Add(tabKey);
                win.Close();
            }
        }

        private void CleanupFloatingWindow(string tabKey)
        {
            bool wasRedocking = _redockingTabs.Remove(tabKey);
            _floatingWindows.Remove(tabKey);
            if (_floatingViews.TryGetValue(tabKey, out TicketWorkbenchView? view))
            {
                view.Dispose();
                _floatingViews.Remove(tabKey);
            }
            _bypassClosePrompt.Remove(tabKey);

            if (!wasRedocking && !_disposed)
            {
                TicketWorkbenchTabEntry? entry = _tabManager.FindTab(tabKey);
                if (entry != null && entry.HostState == TicketWorkbenchTabHostState.TornOff && !entry.IsDirty)
                {
                    _ = _tabManager.CloseTabAsync(tabKey, prompt: null);
                }
            }
        }

        private static PlacementRecord? CaptureBounds(KitWindow win)
        {
            if (double.IsNaN(win.Left) || double.IsNaN(win.Top) || double.IsNaN(win.Width) || double.IsNaN(win.Height))
            {
                return null;
            }
            if (win.Width <= 0 || win.Height <= 0)
            {
                return null;
            }
            return new PlacementRecord
            {
                Left = (int)Math.Round(win.Left),
                Top = (int)Math.Round(win.Top),
                Width = (int)Math.Round(win.Width),
                Height = (int)Math.Round(win.Height),
                Maximized = win.WindowState == WindowState.Maximized
            };
        }
    }
}
