#nullable enable
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.State;
using PQShell.Modern.Surfaces;
#if !PQSHELL_TERMINAL_CORE_ONLY
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.Voice;
using PQShell.Modern.Workbench;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Snapshot of persisted Terminal &amp; Session Deck preferences stored in
    /// <c>modern-ui-state.json</c>.
    /// </summary>
    public sealed class TerminalDeckSettingsSnapshot
    {
        public bool HostWorkersInDeck { get; set; } = ModernUiStateStore.DefaultHostWorkersInDeck;
        public int TerminalScrollbackLines { get; set; } = ModernUiStateStore.DefaultTerminalScrollbackLines;
        public bool WaitingInputAlertsEnabled { get; set; } = ModernUiStateStore.DefaultTerminalWaitingInputAlerts;
        public bool WaitingInputChimeEnabled { get; set; } = ModernUiStateStore.DefaultTerminalWaitingInputChime;

        public static TerminalDeckSettingsSnapshot FromState(ModernUiStateData? state)
        {
            ModernUiStateData normalized = ModernUiStateStore.Normalize(state);
            return new TerminalDeckSettingsSnapshot
            {
                HostWorkersInDeck = normalized.HostWorkersInDeck,
                TerminalScrollbackLines = normalized.TerminalScrollbackLines,
                WaitingInputAlertsEnabled = normalized.TerminalWaitingInputAlerts,
                WaitingInputChimeEnabled = normalized.TerminalWaitingInputChime
            };
        }

        public void ApplyToState(ModernUiStateData state)
        {
            if (state == null)
            {
                throw new ArgumentNullException(nameof(state));
            }
            state.HostWorkersInDeck = HostWorkersInDeck;
            state.TerminalScrollbackLines = ModernUiStateStore.NormalizeTerminalScrollbackLines(TerminalScrollbackLines);
            state.TerminalWaitingInputAlerts = WaitingInputAlertsEnabled;
            state.TerminalWaitingInputChime = WaitingInputChimeEnabled;
        }
    }

    /// <summary>
    /// Pure-.NET runtime composing the ConPTY session manager, deck controller, state detector,
    /// waiting-input alert service, <see cref="ITerminalSurfaceHost"/> adapter, worker launch
    /// policy, and in-process <see cref="ITerminalSessionMirror"/> attachment hub (zero listening
    /// network ports, invariant 11).
    /// </summary>
    public sealed class TerminalDeckRuntime : IDisposable
    {
        private readonly object _mirrorLock = new object();
        private readonly TerminalSessionManager _sessionManager;
        private readonly bool _ownsSessionManager;
        private readonly SessionDeckController _deckController;
        private readonly SessionDeckWindowController _windowController;
        private readonly SessionStateDetector _stateDetector;
        private readonly SessionAlertService _alertService;
        private readonly TerminalSurfaceHostAdapter _surfaceAdapter;
        private readonly ExternalTerminalLauncher _externalLauncher;
        private readonly WorkerDeckLaunchPolicy _workerLaunchPolicy;
        private readonly TerminalVoiceReplyController _voiceReplyController;
        private readonly IFileDoSessionHostClient _fileDoHostClient;
        private readonly FileDoSessionSyncCoordinator _fileDoSyncCoordinator;
        private int _activeMirrorCount;
        private bool _disposed;

        public TerminalDeckRuntime(
            TerminalSessionManager? sessionManager = null,
            ExternalTerminalLauncher? externalLauncher = null,
            TerminalDeckSettingsSnapshot? initialSettings = null,
            Func<bool>? readHostWorkersInDeck = null,
            Action<bool>? writeHostWorkersInDeck = null,
            ISessionAlertChimePlayer? chimePlayer = null,
            ISessionAlertNotificationSink? notificationSink = null,
            ISessionFocusNavigator? focusNavigator = null,
            Func<DateTimeOffset>? clock = null,
            IVoiceInputProvider? voiceInputProvider = null,
            IFileDoSessionHostClient? fileDoHostClient = null,
            FileDoSessionSyncOptions? fileDoSyncOptions = null,
            bool autoStartFileDoSync = false,
            FileDoHostLaunchOptions? fileDoLaunchOptions = null)
        {
            TerminalDeckSettingsSnapshot settings = initialSettings ?? new TerminalDeckSettingsSnapshot();
            int scrollback = ModernUiStateStore.NormalizeTerminalScrollbackLines(settings.TerminalScrollbackLines);

            if (sessionManager != null)
            {
                _sessionManager = sessionManager;
                _ownsSessionManager = false;
            }
            else
            {
                _sessionManager = new TerminalSessionManager();
                _ownsSessionManager = true;
            }

            _deckController = new SessionDeckController(
                _sessionManager,
                deckViewId: "deck-main",
                defaultScrollbackLines: scrollback);
            _windowController = new SessionDeckWindowController(_deckController);

            _stateDetector = new SessionStateDetector();
            _stateDetector.AttachManager(_sessionManager);

            var alertOptions = new SessionAlertOptions
            {
                AlertsEnabled = settings.WaitingInputAlertsEnabled,
                ChimeEnabled = settings.WaitingInputChimeEnabled
            };
            _alertService = new SessionAlertService(
                _stateDetector,
                _deckController,
                alertOptions,
                focusSnapshotProvider: null,
                chimePlayer: chimePlayer,
                notificationSink: notificationSink,
                focusNavigator: focusNavigator,
                clock: clock);

            _surfaceAdapter = new TerminalSurfaceHostAdapter(
                _sessionManager,
                _deckController,
                surfaceId: "terminal-deck",
                title: "Terminal Deck",
                maxScrollbackLines: scrollback);

            _externalLauncher = externalLauncher ?? new ExternalTerminalLauncher();
            _voiceReplyController = new TerminalVoiceReplyController(session: null, provider: voiceInputProvider);
            _fileDoHostClient = fileDoHostClient ?? new FileDoSessionHostClient();
            _fileDoSyncCoordinator = new FileDoSessionSyncCoordinator(
                _fileDoHostClient,
                _sessionManager,
                _stateDetector,
                fileDoSyncOptions,
                clock);
            _fileDoSyncCoordinator.MessageDelivered += OnHostMessageDelivered;

            _workerLaunchPolicy = new WorkerDeckLaunchPolicy(
                _sessionManager,
                _externalLauncher,
                readHostWorkersInDeck,
                writeHostWorkersInDeck,
                _fileDoHostClient,
                fileDoLaunchOptions,
                _fileDoSyncCoordinator.RegisterLaunchedHostSession);
            if (writeHostWorkersInDeck == null)
            {
                _workerLaunchPolicy.SetHostWorkersInDeck(settings.HostWorkersInDeck);
            }
            _workerLaunchPolicy.HostLaunchFallback += OnWorkerHostLaunchFallback;

            _deckController.ActiveSessionChanged += OnDeckActiveSessionChanged;
            if (!string.IsNullOrWhiteSpace(_deckController.ActiveSessionId))
            {
                SyncSurfaceAdapterToActiveSession(_deckController.ActiveSessionId);
            }

            if (autoStartFileDoSync)
            {
                _fileDoSyncCoordinator.Start();
            }
        }

        public TerminalSessionManager SessionManager => _sessionManager;
        public SessionDeckController DeckController => _deckController;
        public SessionDeckWindowController WindowController => _windowController;
        public SessionStateDetector StateDetector => _stateDetector;
        public SessionAlertService AlertService => _alertService;
        public TerminalSurfaceHostAdapter SurfaceAdapter => _surfaceAdapter;
        public ITerminalSurfaceHost SurfaceHost => _surfaceAdapter;
        public ExternalTerminalLauncher ExternalLauncher => _externalLauncher;
        public WorkerDeckLaunchPolicy WorkerLaunchPolicy => _workerLaunchPolicy;
        public TerminalVoiceReplyController VoiceReplyController => _voiceReplyController;
        public IVoiceInputProvider? VoiceInputProvider => _voiceReplyController.Provider;
        public IFileDoSessionHostClient FileDoHostClient => _fileDoHostClient;
        public FileDoSessionSyncCoordinator FileDoSyncCoordinator => _fileDoSyncCoordinator;
        public FileDoHostLaunchOptions FileDoLaunchOptions => _workerLaunchPolicy.FileDoLaunchOptions;

        public bool IsFileDoHostLaunchEnabled
        {
            get => _workerLaunchPolicy.FileDoHostLaunchEnabled;
            set => _workerLaunchPolicy.FileDoHostLaunchEnabled = value;
        }

        public int ActiveMirrorCount
        {
            get { return Volatile.Read(ref _activeMirrorCount); }
        }

        public event EventHandler<int>? MirrorCountChanged;
        public event EventHandler<IVoiceInputProvider?>? VoiceInputProviderChanged;
        public event EventHandler<FileDoMessageDeliveryFeedback>? HostMessageDelivered;
        public event EventHandler<TerminalSessionLaunchFallbackEventArgs>? HostLaunchFallback;

        public Task<FileDoSessionSyncResult> SyncHostSessionsOnceAsync(
            bool force = false,
            CancellationToken cancellationToken = default)
        {
            return _fileDoSyncCoordinator.SyncOnceAsync(force, cancellationToken);
        }

        public void RegisterVoiceInputProvider(IVoiceInputProvider? provider)
        {
            _voiceReplyController.RegisterProvider(provider);
            VoiceInputProviderChanged?.Invoke(this, provider);
        }

        public void ApplySettings(TerminalDeckSettingsSnapshot settings)
        {
            if (settings == null)
            {
                throw new ArgumentNullException(nameof(settings));
            }

            int scrollback = ModernUiStateStore.NormalizeTerminalScrollbackLines(settings.TerminalScrollbackLines);
            _deckController.SetDefaultScrollbackLines(scrollback, applyToExisting: true);
            _surfaceAdapter.MaxScrollbackLines = scrollback;
            _alertService.Options.AlertsEnabled = settings.WaitingInputAlertsEnabled;
            _alertService.Options.ChimeEnabled = settings.WaitingInputChimeEnabled;
            _workerLaunchPolicy.SetHostWorkersInDeck(settings.HostWorkersInDeck);
        }

        /// <summary>
        /// Attaches an in-process <see cref="ITerminalSessionMirror"/> to every existing and
        /// future terminal session (for future CANONR-0943/CANONR-0946 remote attachment)
        /// without opening any listening network port.
        /// </summary>
        public IDisposable AttachRemoteMirror(ITerminalSessionMirror mirror)
        {
            if (mirror == null)
            {
                throw new ArgumentNullException(nameof(mirror));
            }

            IDisposable inner = _sessionManager.SubscribeAllMirrors(mirror);
            return TrackMirrorHandle(inner);
        }

        /// <summary>
        /// Attaches an in-process <see cref="ITerminalSessionMirror"/> to one session
        /// without opening any listening network port.
        /// </summary>
        public IDisposable AttachSessionMirror(string sessionId, ITerminalSessionMirror mirror)
        {
            if (mirror == null)
            {
                throw new ArgumentNullException(nameof(mirror));
            }

            IDisposable inner = _sessionManager.SubscribeMirror(sessionId, mirror);
            return TrackMirrorHandle(inner);
        }

        public WorkerDeckLaunchResult LaunchWorker(WorkerDeckLaunchRequest request)
        {
            return _workerLaunchPolicy.LaunchWorker(request);
        }

        public TerminalSessionLaunchResult LaunchSession(TerminalSessionStartRequest request)
        {
            return _workerLaunchPolicy.LaunchSession(request);
        }

        public Task<TerminalSessionLaunchResult> LaunchSessionAsync(
            TerminalSessionStartRequest request,
            CancellationToken cancellationToken = default)
        {
            return _workerLaunchPolicy.LaunchSessionAsync(request, cancellationToken);
        }

        public ExternalTerminalLaunchResult PopOutActiveSessionToExternalTerminal()
        {
            string? activeId = _deckController.ActiveSessionId;
            if (string.IsNullOrWhiteSpace(activeId))
            {
                return ExternalTerminalLaunchResult.Failure("No active terminal session to pop out.");
            }
            return _workerLaunchPolicy.PopOutWorkerToExternalTerminal(activeId, executeCommand: false);
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;

            _deckController.ActiveSessionChanged -= OnDeckActiveSessionChanged;
            _workerLaunchPolicy.HostLaunchFallback -= OnWorkerHostLaunchFallback;
            _fileDoSyncCoordinator.MessageDelivered -= OnHostMessageDelivered;
            _fileDoSyncCoordinator.Dispose();
            _voiceReplyController.Dispose();
            _surfaceAdapter.Dispose();
            _alertService.Dispose();
            _stateDetector.Dispose();
            _deckController.Dispose();
            if (_ownsSessionManager)
            {
                _sessionManager.Dispose();
            }
        }

        private void OnWorkerHostLaunchFallback(object? sender, TerminalSessionLaunchFallbackEventArgs e)
        {
            HostLaunchFallback?.Invoke(this, e);
        }

        private void OnHostMessageDelivered(object? sender, FileDoMessageDeliveryFeedback feedback)
        {
            if (feedback == null)
            {
                return;
            }

            TerminalSession? active = _voiceReplyController.AttachedSession;
            if (active != null && active.IsHostBacked &&
                string.Equals(active.Metadata.HostSessionId, feedback.HostSessionId, StringComparison.Ordinal))
            {
                _voiceReplyController.ReportDeliveryFeedback(
                    feedback.Ok,
                    feedback.DeliveryMode,
                    feedback.Reason,
                    feedback.Error);
            }

            HostMessageDelivered?.Invoke(this, feedback);
        }

        private void OnDeckActiveSessionChanged(object? sender, string? sessionId)
        {
            SyncSurfaceAdapterToActiveSession(sessionId);
        }

        private void SyncSurfaceAdapterToActiveSession(string? sessionId)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                _surfaceAdapter.DetachSession();
                _voiceReplyController.AttachSession(null);
                _voiceReplyController.SetHostBackedMode(false);
                _voiceReplyController.ClearDeliveryFeedback();
                return;
            }

            TerminalSession? resolvedSession = null;
            if (_deckController.TryGetBinding(sessionId, out SessionTabBinding? binding) && binding != null)
            {
                _surfaceAdapter.AttachSession(binding.SessionId, binding.DisplayTitle);
                resolvedSession = binding.Session;
            }
            else if (_sessionManager.TryGetSession(sessionId, out TerminalSession? session) && session != null)
            {
                _surfaceAdapter.AttachSession(session);
                resolvedSession = session;
            }

            _voiceReplyController.AttachSession(resolvedSession);
            _voiceReplyController.SetHostBackedMode(resolvedSession?.IsHostBacked ?? false);
            FileDoMessageDeliveryFeedback? lastDelivery = (resolvedSession?.ManagedHost as IFileDoManagedHost)?.LastMessageDelivery;
            if (lastDelivery != null)
            {
                _voiceReplyController.ReportDeliveryFeedback(
                    lastDelivery.Ok,
                    lastDelivery.DeliveryMode,
                    lastDelivery.Reason,
                    lastDelivery.Error);
            }
            else
            {
                _voiceReplyController.ClearDeliveryFeedback();
            }
        }

        private IDisposable TrackMirrorHandle(IDisposable inner)
        {
            int count = Interlocked.Increment(ref _activeMirrorCount);
            MirrorCountChanged?.Invoke(this, count);
            return new TrackedMirrorHandle(this, inner);
        }

        private void ReleaseMirrorHandle()
        {
            int count;
            lock (_mirrorLock)
            {
                count = Math.Max(0, Interlocked.Decrement(ref _activeMirrorCount));
                Volatile.Write(ref _activeMirrorCount, count);
            }
            MirrorCountChanged?.Invoke(this, count);
        }

        private sealed class TrackedMirrorHandle : IDisposable
        {
            private readonly TerminalDeckRuntime _owner;
            private readonly IDisposable _inner;
            private int _disposed;

            public TrackedMirrorHandle(TerminalDeckRuntime owner, IDisposable inner)
            {
                _owner = owner;
                _inner = inner;
            }

            public void Dispose()
            {
                if (Interlocked.Exchange(ref _disposed, 1) != 0)
                {
                    return;
                }
                _inner.Dispose();
                _owner.ReleaseMirrorHandle();
            }
        }
    }

#if !PQSHELL_TERMINAL_CORE_ONLY
    /// <summary>
    /// Modular PQShell panel mounting the ConPTY Session Deck inside
    /// <see cref="ModernShellWindow"/> (<see cref="IPqPanelModule"/> from CANONR-0959) and
    /// exposing <see cref="ITerminalSurfaceHost"/> (CANONR-0962), worker launch policy,
    /// Terminal settings sync, and zero-port <see cref="ITerminalSessionMirror"/> attachment.
    /// </summary>
    public sealed class TerminalDeckModule : IPqPanelModule, IDisposable
    {
        private readonly PqModuleDescriptor _descriptor;
        private readonly PqKitHost _host;
        private readonly TerminalDeckRuntime _runtime;
        private readonly TerminalThemePalette _palette;
        private readonly SessionDeckWindow _deckWindow;
        private readonly IVoiceInputProvider? _ownedVoiceProvider;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;
        private bool _disposed;

        public TerminalDeckModule(
            PqModuleDescriptor descriptor,
            PqKitHost host,
            TerminalSessionManager? sessionManager = null,
            ExternalTerminalLauncher? externalLauncher = null,
            IVoiceInputProvider? voiceInputProvider = null,
            IFileDoSessionHostClient? fileDoHostClient = null,
            FileDoSessionSyncOptions? fileDoSyncOptions = null,
            FileDoHostLaunchOptions? fileDoLaunchOptions = null)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _host = host ?? throw new ArgumentNullException(nameof(host));

            IVoiceInputProvider effectiveVoice;
            if (voiceInputProvider != null)
            {
                effectiveVoice = voiceInputProvider;
                _ownedVoiceProvider = null;
            }
            else
            {
                effectiveVoice = new DesktopVoiceInputProvider();
                _ownedVoiceProvider = effectiveVoice;
            }

            var initialSettings = new TerminalDeckSettingsSnapshot
            {
                HostWorkersInDeck = _host.HostWorkersInDeck,
                TerminalScrollbackLines = _host.TerminalScrollbackLines,
                WaitingInputAlertsEnabled = _host.TerminalWaitingInputAlerts,
                WaitingInputChimeEnabled = _host.TerminalWaitingInputChime
            };

            _runtime = new TerminalDeckRuntime(
                sessionManager: sessionManager,
                externalLauncher: externalLauncher,
                initialSettings: initialSettings,
                readHostWorkersInDeck: () => _host.HostWorkersInDeck,
                writeHostWorkersInDeck: enabled => _host.SetHostWorkersInDeck(enabled, persist: true),
                voiceInputProvider: effectiveVoice,
                fileDoHostClient: fileDoHostClient,
                fileDoSyncOptions: fileDoSyncOptions,
                autoStartFileDoSync: true,
                fileDoLaunchOptions: fileDoLaunchOptions);

            _palette = new TerminalThemePalette(_host);
            _deckWindow = new SessionDeckWindow(
                _host,
                _runtime.SessionManager,
                _palette,
                _runtime.DeckController,
                _runtime.StateDetector,
                _runtime.AlertService,
                _runtime.ExternalLauncher);
            _deckWindow.DeckControl.RegisterVoiceInputProvider(effectiveVoice);

            _host.TerminalSettingsChanged += OnHostTerminalSettingsChanged;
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
        public bool IsViewCreated => _tabContent != null || _tearOffContent != null;

        public TerminalDeckRuntime Runtime => _runtime;
        public TerminalSessionManager SessionManager => _runtime.SessionManager;
        public SessionDeckController DeckController => _runtime.DeckController;
        public FileDoSessionSyncCoordinator FileDoSyncCoordinator => _runtime.FileDoSyncCoordinator;
        public ITerminalSurfaceHost SurfaceAdapter => _runtime.SurfaceAdapter;
        public WorkerDeckLaunchPolicy WorkerLaunchPolicy => _runtime.WorkerLaunchPolicy;
        public TerminalVoiceReplyController VoiceReplyController => _runtime.VoiceReplyController;
        public IVoiceInputProvider? VoiceInputProvider => _runtime.VoiceInputProvider;
        public SessionDeckWindow DeckWindow => _deckWindow;

        public void SetProjectKeyResolver(Func<string, string?>? resolver)
        {
            _runtime.FileDoSyncCoordinator.ProjectKeyResolver = resolver;
        }
        public ITerminalReferenceRouter ReferenceRouter
        {
            get => _deckWindow.DeckControl.ReferenceRouter;
            set => _deckWindow.DeckControl.ReferenceRouter = value;
        }

        public void RegisterTicketWorkbenchOpener(
            ITicketWorkbenchOpener? opener,
            Func<string>? portfolioRootProvider = null)
        {
            if (_deckWindow.DeckControl.ReferenceRouter is DefaultTerminalReferenceRouter defaultRouter)
            {
                if (opener == null)
                {
                    defaultRouter.UnregisterTicketWorkbenchHandler();
                }
                else
                {
                    TicketWorkbenchTerminalRouter.AttachTo(defaultRouter, opener, portfolioRootProvider);
                }
            }
        }

        public PageContent GetOrCreateContent(PqModuleHostMode hostMode)
        {
            if (hostMode == PqModuleHostMode.TearOffWindow)
            {
                _tearOffContent ??= AttachModuleCommands(_deckWindow.BuildDockedPage());
                return _tearOffContent;
            }
            _tabContent ??= AttachModuleCommands(_deckWindow.BuildDockedPage());
            return _tabContent;
        }

        public WindowSpec CreateTearOffWindowSpec(PqKitHost host)
        {
            if (host == null)
            {
                throw new ArgumentNullException(nameof(host));
            }
            return _deckWindow.CreateWindowSpec();
        }

        public void ResetView()
        {
            _tabContent = null;
            _tearOffContent = null;
        }

        public IDisposable AttachRemoteMirror(ITerminalSessionMirror mirror)
        {
            return _runtime.AttachRemoteMirror(mirror);
        }

        public IDisposable AttachSessionMirror(string sessionId, ITerminalSessionMirror mirror)
        {
            return _runtime.AttachSessionMirror(sessionId, mirror);
        }

        public void RegisterVoiceInputProvider(IVoiceInputProvider? provider)
        {
            _runtime.RegisterVoiceInputProvider(provider);
            _deckWindow.DeckControl.RegisterVoiceInputProvider(provider);
        }

        public WorkerDeckLaunchResult LaunchWorker(WorkerDeckLaunchRequest request)
        {
            return _runtime.LaunchWorker(request);
        }

        public TerminalSessionLaunchResult LaunchSession(TerminalSessionStartRequest request)
        {
            return _runtime.LaunchSession(request);
        }

        public Task<TerminalSessionLaunchResult> LaunchSessionAsync(
            TerminalSessionStartRequest request,
            CancellationToken cancellationToken = default)
        {
            return _runtime.LaunchSessionAsync(request, cancellationToken);
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _host.TerminalSettingsChanged -= OnHostTerminalSettingsChanged;
            _deckWindow.Dispose();
            _palette.Dispose();
            _runtime.Dispose();
            (_ownedVoiceProvider as IDisposable)?.Dispose();
        }

        private PageContent AttachModuleCommands(PageContent page)
        {
            var commands = new List<KitCommand>();
            if (page.Commands != null)
            {
                commands.AddRange(page.Commands);
            }

            commands.Add(new KitCommand(
                "deck.host-workers-toggle",
                "Workers in deck",
                _ =>
                {
                    _runtime.WorkerLaunchPolicy.ToggleHostWorkersInDeck();
                    return Task.CompletedTask;
                })
            {
                Glyph = "pq.workers",
                Place = CommandPlace.More,
                Checked = () => _host.HostWorkersInDeck,
                LiveCaption = () => _host.HostWorkersInDeck ? "Workers: In deck" : "Workers: External",
                Description = "Host newly started robot workers inside the Session Deck by default, or switch to external consoles."
            });

            commands.Add(new KitCommand(
                "deck.redock-all",
                "Redock all",
                _ =>
                {
                    _deckWindow.RedockAllFloatingWindows();
                    return Task.CompletedTask;
                })
            {
                Glyph = "action.attach",
                Place = CommandPlace.More,
                CanRun = _ => _runtime.DeckController.FloatingTabCount > 0,
                Description = "Return all floating terminal tabs back into the Session Deck."
            });

            page.Commands = commands.ToArray();
            return page;
        }

        private void OnHostTerminalSettingsChanged(object? sender, EventArgs e)
        {
            var snapshot = new TerminalDeckSettingsSnapshot
            {
                HostWorkersInDeck = _host.HostWorkersInDeck,
                TerminalScrollbackLines = _host.TerminalScrollbackLines,
                WaitingInputAlertsEnabled = _host.TerminalWaitingInputAlerts,
                WaitingInputChimeEnabled = _host.TerminalWaitingInputChime
            };
            _runtime.ApplySettings(snapshot);
            _deckWindow.DeckControl.ApplyAlertSettings(
                snapshot.WaitingInputAlertsEnabled,
                snapshot.WaitingInputChimeEnabled);
        }
    }
#endif
}
