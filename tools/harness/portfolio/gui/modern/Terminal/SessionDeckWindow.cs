#nullable enable
using System;
using System.Collections.Generic;
#if !PQSHELL_TERMINAL_CORE_ONLY
using System.Windows;
using System.Windows.Controls;
using PQShell.Modern.Host;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;
#endif

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Hosting mode for the Session Deck (embedded docked panel or standalone resizable window).
    /// </summary>
    public enum DeckHostPresentationMode
    {
        DockedPanel = 0,
        StandaloneWindow = 1
    }

    /// <summary>
    /// Pure-.NET window and presentation-mode controller for the Session Deck.
    /// Keeps bounds clamped safely to visible monitors and coordinates full redock.
    /// </summary>
    public sealed class SessionDeckWindowController
    {
        public const double DefaultWidth = 1120.0;
        public const double DefaultHeight = 680.0;
        public const double MinWidth = 640.0;
        public const double MinHeight = 380.0;

        private readonly SessionDeckController _deckController;
        private DeckHostPresentationMode _presentationMode = DeckHostPresentationMode.StandaloneWindow;
        private ScreenRect _windowBounds = new ScreenRect(80.0, 60.0, DefaultWidth, DefaultHeight);

        public SessionDeckWindowController(SessionDeckController deckController)
        {
            _deckController = deckController ?? throw new ArgumentNullException(nameof(deckController));
        }

        public SessionDeckController DeckController => _deckController;
        public DeckHostPresentationMode PresentationMode => _presentationMode;
        public ScreenRect WindowBounds => _windowBounds;

        public event EventHandler<DeckHostPresentationMode>? PresentationModeChanged;
        public event EventHandler<ScreenRect>? WindowBoundsChanged;

        public void SetPresentationMode(DeckHostPresentationMode mode)
        {
            if (_presentationMode == mode)
            {
                return;
            }
            _presentationMode = mode;
            PresentationModeChanged?.Invoke(this, mode);
        }

        public ScreenRect UpdateWindowBounds(ScreenRect desired, IReadOnlyList<ScreenRect>? visibleWorkAreas)
        {
            ScreenRect clamped = FloatingWindowBoundsClamper.ClampToWorkAreas(
                desired, visibleWorkAreas, MinWidth, MinHeight);
            if (_windowBounds != clamped)
            {
                _windowBounds = clamped;
                WindowBoundsChanged?.Invoke(this, clamped);
            }
            return clamped;
        }

        public string BuildWindowTitle()
        {
            int count = _deckController.TabCount;
            return count == 0
                ? "PQShell - Session Deck"
                : count == 1
                    ? "PQShell - Session Deck (1 session)"
                    : $"PQShell - Session Deck ({count} sessions)";
        }

        public string BuildStatusSummary()
        {
            string layout = SplitPaneLayoutController.GetLayoutDisplayName(_deckController.SplitLayout.LayoutMode);
            string group = _deckController.GroupMode == DeckGroupMode.ByProject ? "Project" : "Type";
            return $"Sessions: {_deckController.TabCount} | Docked: {_deckController.DockedTabCount} | Floating: {_deckController.FloatingTabCount} | Layout: {layout} | Group: {group}";
        }

        public int RedockAllFloatingTabs()
        {
            IReadOnlyList<FloatingWindowState> floating = _deckController.GetFloatingWindows();
            int redocked = 0;
            for (int i = 0; i < floating.Count; i++)
            {
                if (_deckController.RedockTab(floating[i].SessionId))
                {
                    redocked++;
                }
            }
            return redocked;
        }
    }

#if !PQSHELL_TERMINAL_CORE_ONLY
    /// <summary>
    /// Resizable standalone window and docked-panel host for <see cref="SessionDeckControl"/>
    /// using composition over <see cref="KitWindow"/> and <see cref="WindowSpec"/>
    /// (never subclassing <c>Window</c> or <c>KitWindow</c>).
    /// </summary>
    public sealed class SessionDeckWindow : IDisposable
    {
        public const string DeckWindowId = "pqshell-session-deck";
        public const string DeckPageId = "session-deck";

        private readonly PqKitHost _host;
        private readonly TerminalThemePalette _palette;
        private readonly bool _ownsPalette;
        private readonly SessionDeckController _deckController;
        private readonly bool _ownsDeckController;
        private readonly SessionDeckWindowController _windowController;
        private readonly SessionDeckControl _deckControl;
        private KitWindow? _window;
        private bool _closeConfirmed;
        private bool _disposed;

        public SessionDeckWindow(
            PqKitHost host,
            TerminalSessionManager sessionManager,
            TerminalThemePalette? palette = null,
            SessionDeckController? controller = null,
            SessionStateDetector? stateDetector = null,
            SessionAlertService? alertService = null,
            ExternalTerminalLauncher? externalLauncher = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            if (sessionManager == null)
            {
                throw new ArgumentNullException(nameof(sessionManager));
            }

            if (palette != null)
            {
                _palette = palette;
                _ownsPalette = false;
            }
            else
            {
                _palette = new TerminalThemePalette(_host);
                _ownsPalette = true;
            }

            if (controller != null)
            {
                _deckController = controller;
                _ownsDeckController = false;
            }
            else
            {
                _deckController = new SessionDeckController(sessionManager);
                _ownsDeckController = true;
            }

            _windowController = new SessionDeckWindowController(_deckController);
            _deckControl = new SessionDeckControl(
                _deckController,
                _palette,
                _host,
                stateDetector: stateDetector,
                alertService: alertService,
                externalLauncher: externalLauncher);
            _deckControl.SetDeckWindowProvider(() => _window);
        }

        public SessionDeckController DeckController => _deckController;
        public SessionDeckWindowController WindowController => _windowController;
        public SessionDeckControl DeckControl => _deckControl;
        public TerminalThemePalette Palette => _palette;
        public KitWindow? Window => _window;
        public bool IsWindowOpen => _window != null;

        public WindowSpec CreateWindowSpec()
        {
            return new WindowSpec(
                DeckWindowId,
                () => _windowController.BuildWindowTitle(),
                () => new NavTree
                {
                    Sections = new[]
                    {
                        new NavSection("sessions", "Sessions")
                        {
                            Collapsible = false,
                            InitiallyOpen = true,
                            Entries = new NavEntry[]
                            {
                                new PageNode(DeckPageId, "Session Deck", "pq.terminal")
                                {
                                    IdentityInk = "pq.shell",
                                    Purpose = "Grouped multi-tab, split-pane, and tear-off terminal deck.",
                                    HelpId = "module.terminal-deck",
                                    Content = BuildStandalonePage
                                }
                            }
                        }
                    }
                })
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                DefaultWidth = (int)Math.Round(SessionDeckWindowController.DefaultWidth),
                DefaultHeight = (int)Math.Round(SessionDeckWindowController.DefaultHeight),
                MinWidth = (int)Math.Round(SessionDeckWindowController.MinWidth),
                MinHeight = (int)Math.Round(SessionDeckWindowController.MinHeight),
                PlacementKey = DeckPageId,
                ContextKey = DeckWindowId,
                HelpSurface = "module.terminal-deck",
                Searchable = false,
                FirstPage = DeckPageId,
                StatusLine = () => new StatusLine
                {
                    Tone = Tone.Info,
                    Text = _windowController.BuildStatusSummary()
                }
            };
        }

        public CustomPage BuildDockedPage()
        {
            _windowController.SetPresentationMode(DeckHostPresentationMode.DockedPanel);
            return new CustomPage
            {
                Create = _ => DetachAndReturnDeckControl()
            };
        }

        public KitWindow OpenWindow(IntPtr ownerHandle = default)
        {
            if (_window != null)
            {
                _window.Activate();
                return _window;
            }

            _windowController.SetPresentationMode(DeckHostPresentationMode.StandaloneWindow);
            IReadOnlyList<ScreenRect> workAreas = FloatingTabWindow.GetVisibleMonitorWorkAreas(1.0);
            ScreenRect clamped = _windowController.UpdateWindowBounds(_windowController.WindowBounds, workAreas);

            WindowSpec spec = CreateWindowSpec();
            var catalog = new KitCatalog("pqshell-modern", new[] { spec }, Array.Empty<DialogScene>());
            KitApp.Ensure(_host, catalog);

            KitWindow win = KitApp.OpenWindow(spec, ownerHandle);
            _window = win;
            _closeConfirmed = false;
            win.Left = clamped.Left;
            win.Top = clamped.Top;
            win.Width = clamped.Width;
            win.Height = clamped.Height;
            win.LocationChanged += OnWindowBoundsChanged;
            win.SizeChanged += OnWindowSizeChanged;
            win.Closing += OnWindowClosing;
            win.Activated += OnWindowActivated;
            win.Deactivated += OnWindowDeactivated;
            win.Closed += OnWindowClosed;
            _deckControl.AlertService.NotifyWindowFocusChanged(isDeckWindowActive: true, activeFloatingSessionId: null);
            return win;
        }

        public int RedockAllFloatingWindows()
        {
            int count = _windowController.RedockAllFloatingTabs();
            _window?.RefreshStatus();
            return count;
        }

        public void CloseWindow()
        {
            KitWindow? win = _window;
            if (win == null)
            {
                return;
            }

            _closeConfirmed = true;
            win.LocationChanged -= OnWindowBoundsChanged;
            win.SizeChanged -= OnWindowSizeChanged;
            win.Closing -= OnWindowClosing;
            win.Activated -= OnWindowActivated;
            win.Deactivated -= OnWindowDeactivated;
            win.Closed -= OnWindowClosed;
            _window = null;
            _deckControl.AlertService.NotifyWindowFocusChanged(isDeckWindowActive: false, activeFloatingSessionId: null);
            try
            {
                win.Close();
            }
            catch
            {
                // Window may already be closing.
            }
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            CloseWindow();
            _deckControl.Dispose();
            if (_ownsDeckController)
            {
                _deckController.Dispose();
            }
            if (_ownsPalette)
            {
                _palette.Dispose();
            }
        }

        private CustomPage BuildStandalonePage()
        {
            return new CustomPage
            {
                Create = _ => DetachAndReturnDeckControl()
            };
        }

        private FrameworkElement DetachAndReturnDeckControl()
        {
            if (_deckControl.Parent is Panel parent)
            {
                parent.Children.Remove(_deckControl);
            }
            return _deckControl;
        }

        private void OnWindowBoundsChanged(object? sender, EventArgs e)
        {
            RecordBounds();
        }

        private void OnWindowSizeChanged(object sender, SizeChangedEventArgs e)
        {
            RecordBounds();
        }

        private void RecordBounds()
        {
            if (_window == null)
            {
                return;
            }
            var rect = new ScreenRect(_window.Left, _window.Top, _window.Width, _window.Height);
            if (!rect.IsValid)
            {
                return;
            }
            double ppd = System.Windows.Media.VisualTreeHelper.GetDpi(_window).PixelsPerDip;
            _ = _windowController.UpdateWindowBounds(rect, FloatingTabWindow.GetVisibleMonitorWorkAreas(ppd));
        }

        private void OnWindowClosing(object? sender, System.ComponentModel.CancelEventArgs e)
        {
            if (_closeConfirmed || _disposed || _window == null)
            {
                return;
            }
            if (!_deckControl.SafeCloseCoordinator.RequiresConfirmationForDeck(_deckController))
            {
                _ = _deckControl.SafeCloseCoordinator.DetachHostSessionsForWindowClose(_deckController);
                return;
            }
            e.Cancel = true;
            _ = HandleSafeWindowCloseAsync();
        }

        private async System.Threading.Tasks.Task HandleSafeWindowCloseAsync()
        {
            try
            {
                SafeCloseExecutionResult result = await _deckControl.SafeCloseCoordinator.GuardCloseDeckWindowAsync(
                    _deckController,
                    _deckControl.SafeClosePresenter);
                if (!result.AllowCloseUi || _window == null)
                {
                    return;
                }
                await _window.Dispatcher.InvokeAsync(() =>
                {
                    if (_window != null)
                    {
                        _closeConfirmed = true;
                        _window.Close();
                    }
                });
            }
            catch
            {
                // Keep window open if confirmation fails.
            }
        }

        private void OnWindowActivated(object? sender, EventArgs e)
        {
            _deckControl.AlertService.NotifyWindowFocusChanged(isDeckWindowActive: true, activeFloatingSessionId: null);
        }

        private void OnWindowDeactivated(object? sender, EventArgs e)
        {
            _deckControl.AlertService.NotifyWindowFocusChanged(isDeckWindowActive: false, activeFloatingSessionId: null);
        }

        private void OnWindowClosed(object? sender, EventArgs e)
        {
            if (_window != null)
            {
                _window.LocationChanged -= OnWindowBoundsChanged;
                _window.SizeChanged -= OnWindowSizeChanged;
                _window.Closing -= OnWindowClosing;
                _window.Activated -= OnWindowActivated;
                _window.Deactivated -= OnWindowDeactivated;
                _window.Closed -= OnWindowClosed;
                _window = null;
            }
            _deckControl.AlertService.NotifyWindowFocusChanged(isDeckWindowActive: false, activeFloatingSessionId: null);
        }
    }
#endif
}
