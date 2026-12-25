#nullable enable
using System;
using System.Collections.Generic;
#if !PQSHELL_TERMINAL_CORE_ONLY
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using Sza.UiKit.Dialogs;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;
#endif

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Options governing background waiting-for-input alerts and subtle chime playback.
    /// </summary>
    public sealed class SessionAlertOptions
    {
        public bool AlertsEnabled { get; set; } = true;
        public bool ChimeEnabled { get; set; } = true;
        public TimeSpan FlapCooldown { get; set; } = TimeSpan.FromSeconds(2);
    }

    /// <summary>
    /// Point-in-time focus snapshot determining whether a terminal tab is already directly focused.
    /// </summary>
    public readonly struct SessionFocusSnapshot
    {
        public SessionFocusSnapshot(
            bool isDeckWindowActive,
            string? focusedDeckSessionId,
            string? activeFloatingSessionId)
        {
            IsDeckWindowActive = isDeckWindowActive;
            FocusedDeckSessionId = string.IsNullOrWhiteSpace(focusedDeckSessionId) ? null : focusedDeckSessionId.Trim();
            ActiveFloatingSessionId = string.IsNullOrWhiteSpace(activeFloatingSessionId) ? null : activeFloatingSessionId.Trim();
        }

        public bool IsDeckWindowActive { get; }
        public string? FocusedDeckSessionId { get; }
        public string? ActiveFloatingSessionId { get; }

        public bool IsSessionFocused(string sessionId)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return false;
            }
            string id = sessionId.Trim();
            if (ActiveFloatingSessionId != null && string.Equals(ActiveFloatingSessionId, id, StringComparison.Ordinal))
            {
                return true;
            }
            return IsDeckWindowActive
                && FocusedDeckSessionId != null
                && string.Equals(FocusedDeckSessionId, id, StringComparison.Ordinal);
        }
    }

    /// <summary>
    /// Raised attention notification describing a background session paused waiting for input.
    /// </summary>
    public sealed class SessionAttentionAlert
    {
        public SessionAttentionAlert(
            string alertId,
            string sessionId,
            string sessionTitle,
            string projectKey,
            string message,
            string? promptSnippet,
            DateTimeOffset raisedAtUtc,
            bool chimePlayed)
        {
            AlertId = alertId;
            SessionId = sessionId;
            SessionTitle = sessionTitle;
            ProjectKey = projectKey;
            Message = message;
            PromptSnippet = promptSnippet;
            RaisedAtUtc = raisedAtUtc;
            ChimePlayed = chimePlayed;
        }

        public string AlertId { get; }
        public string SessionId { get; }
        public string SessionTitle { get; }
        public string ProjectKey { get; }
        public string Message { get; }
        public string? PromptSnippet { get; }
        public DateTimeOffset RaisedAtUtc { get; }
        public bool ChimePlayed { get; }
    }

    /// <summary>
    /// Focus navigation request fired when the owner clicks a waiting-for-input alert.
    /// </summary>
    public sealed class SessionFocusRequest
    {
        public SessionFocusRequest(
            string sessionId,
            string? alertId,
            bool isFloatingWindow,
            string? floatingWindowId)
        {
            SessionId = sessionId;
            AlertId = alertId;
            IsFloatingWindow = isFloatingWindow;
            FloatingWindowId = floatingWindowId;
        }

        public string SessionId { get; }
        public string? AlertId { get; }
        public bool IsFloatingWindow { get; }
        public string? FloatingWindowId { get; }
    }

    public interface ISessionAlertChimePlayer
    {
        void PlayWaitingInputChime();
    }

    public interface ISessionAlertNotificationSink
    {
        IDisposable? ShowWaitingInputAlert(SessionAttentionAlert alert, Action onActivate);
    }

    public interface ISessionFocusNavigator
    {
        bool FocusSession(SessionFocusRequest request);
    }

    /// <summary>
    /// Coordinates deduplicated attention notifications, optional subtle chimes, focus muting,
    /// and click-to-focus routing when background sessions enter
    /// <see cref="TerminalBadgeState.WaitingForInput"/>.
    /// </summary>
    public sealed class SessionAlertService : IDisposable
    {
        private sealed class ActiveAlertRecord
        {
            public ActiveAlertRecord(SessionAttentionAlert alert, IDisposable? handle)
            {
                Alert = alert;
                Handle = handle;
            }

            public SessionAttentionAlert Alert { get; }
            public IDisposable? Handle { get; }
        }

        private readonly object _syncRoot = new object();
        private readonly SessionStateDetector _detector;
        private readonly SessionDeckController _deckController;
        private readonly SessionAlertOptions _options;
        private readonly Func<SessionFocusSnapshot>? _focusSnapshotProvider;
        private readonly ISessionAlertChimePlayer? _chimePlayer;
        private readonly ISessionAlertNotificationSink? _notificationSink;
        private readonly ISessionFocusNavigator? _focusNavigator;
        private readonly Func<DateTimeOffset> _clock;

        private readonly Dictionary<string, ActiveAlertRecord> _activeAlertsBySession =
            new Dictionary<string, ActiveAlertRecord>(StringComparer.Ordinal);
        private readonly Dictionary<string, string> _sessionByAlertId =
            new Dictionary<string, string>(StringComparer.Ordinal);
        private readonly HashSet<string> _notifiedWaitingEpisodes =
            new HashSet<string>(StringComparer.Ordinal);
        private readonly Dictionary<string, DateTimeOffset> _lastAlertUtcBySession =
            new Dictionary<string, DateTimeOffset>(StringComparer.Ordinal);

        private bool _isDeckWindowActive;
        private string? _focusedDeckSessionId;
        private string? _activeFloatingSessionId;
        private long _nextAlertSeq;
        private bool _disposed;

        public SessionAlertService(
            SessionStateDetector detector,
            SessionDeckController deckController,
            SessionAlertOptions? options = null,
            Func<SessionFocusSnapshot>? focusSnapshotProvider = null,
            ISessionAlertChimePlayer? chimePlayer = null,
            ISessionAlertNotificationSink? notificationSink = null,
            ISessionFocusNavigator? focusNavigator = null,
            Func<DateTimeOffset>? clock = null)
        {
            _detector = detector ?? throw new ArgumentNullException(nameof(detector));
            _deckController = deckController ?? throw new ArgumentNullException(nameof(deckController));
            _options = options ?? new SessionAlertOptions();
            _focusSnapshotProvider = focusSnapshotProvider;
            _chimePlayer = chimePlayer;
            _notificationSink = notificationSink;
            _focusNavigator = focusNavigator;
            _clock = clock ?? (() => DateTimeOffset.UtcNow);
            _focusedDeckSessionId = _deckController.ActiveSessionId;

            _detector.StateChanged += OnDetectorStateChanged;
            _deckController.ActiveSessionChanged += OnDeckActiveSessionChanged;
        }

        public SessionAlertOptions Options => _options;

        public event EventHandler<SessionAttentionAlert>? AlertRaised;
        public event EventHandler<SessionFocusRequest>? AlertClicked;
        public event EventHandler<string>? AlertDismissed;

        public void NotifyWindowFocusChanged(bool isDeckWindowActive, string? activeFloatingSessionId = null)
        {
            string? toDismiss = null;
            lock (_syncRoot)
            {
                _isDeckWindowActive = isDeckWindowActive;
                _activeFloatingSessionId = string.IsNullOrWhiteSpace(activeFloatingSessionId)
                    ? null
                    : activeFloatingSessionId.Trim();

                if (_activeFloatingSessionId != null && _activeAlertsBySession.ContainsKey(_activeFloatingSessionId))
                {
                    toDismiss = _activeFloatingSessionId;
                }
                else if (_isDeckWindowActive && _focusedDeckSessionId != null && _activeAlertsBySession.ContainsKey(_focusedDeckSessionId))
                {
                    toDismiss = _focusedDeckSessionId;
                }
            }

            if (toDismiss != null)
            {
                DismissAlert(toDismiss);
            }
        }

        public void NotifyTabFocused(string sessionId)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return;
            }

            string id = sessionId.Trim();
            lock (_syncRoot)
            {
                _focusedDeckSessionId = id;
            }

            DismissAlert(id);
        }

        public IReadOnlyList<SessionAttentionAlert> GetActiveAlerts()
        {
            lock (_syncRoot)
            {
                var list = new List<SessionAttentionAlert>(_activeAlertsBySession.Count);
                foreach (ActiveAlertRecord record in _activeAlertsBySession.Values)
                {
                    list.Add(record.Alert);
                }
                return list;
            }
        }

        public bool HandleAlertClicked(string alertId)
        {
            if (string.IsNullOrWhiteSpace(alertId))
            {
                return false;
            }

            string? sessionId;
            lock (_syncRoot)
            {
                if (!_sessionByAlertId.TryGetValue(alertId.Trim(), out sessionId))
                {
                    return false;
                }
            }

            return FocusSessionCore(sessionId, alertId.Trim());
        }

        public bool FocusSessionFromAlert(string sessionId)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return false;
            }

            string id = sessionId.Trim();
            string? alertId = null;
            lock (_syncRoot)
            {
                if (_activeAlertsBySession.TryGetValue(id, out ActiveAlertRecord? record))
                {
                    alertId = record.Alert.AlertId;
                }
            }

            return FocusSessionCore(id, alertId);
        }

        public void DismissAlert(string sessionId)
        {
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return;
            }

            ActiveAlertRecord? removed;
            lock (_syncRoot)
            {
                string id = sessionId.Trim();
                if (!_activeAlertsBySession.TryGetValue(id, out removed))
                {
                    return;
                }
                _activeAlertsBySession.Remove(id);
                _sessionByAlertId.Remove(removed.Alert.AlertId);
            }

            SafeDispose(removed.Handle);
            AlertDismissed?.Invoke(this, removed.Alert.SessionId);
        }

        public void DismissAllAlerts()
        {
            List<ActiveAlertRecord> removed;
            lock (_syncRoot)
            {
                if (_activeAlertsBySession.Count == 0)
                {
                    return;
                }
                removed = new List<ActiveAlertRecord>(_activeAlertsBySession.Values);
                _activeAlertsBySession.Clear();
                _sessionByAlertId.Clear();
            }

            for (int i = 0; i < removed.Count; i++)
            {
                SafeDispose(removed[i].Handle);
                AlertDismissed?.Invoke(this, removed[i].Alert.SessionId);
            }
        }

        public void Dispose()
        {
            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }
                _disposed = true;
            }

            _detector.StateChanged -= OnDetectorStateChanged;
            _deckController.ActiveSessionChanged -= OnDeckActiveSessionChanged;
            DismissAllAlerts();
        }

        private void OnDeckActiveSessionChanged(object? sender, string? sessionId)
        {
            bool shouldDismiss;
            lock (_syncRoot)
            {
                _focusedDeckSessionId = string.IsNullOrWhiteSpace(sessionId) ? null : sessionId.Trim();
                shouldDismiss = _isDeckWindowActive
                    && _focusedDeckSessionId != null
                    && _activeAlertsBySession.ContainsKey(_focusedDeckSessionId);
            }

            if (shouldDismiss && sessionId != null)
            {
                DismissAlert(sessionId);
            }
        }

        private void OnDetectorStateChanged(object? sender, SessionBadgeStateChangedEventArgs e)
        {
            if (e == null)
            {
                return;
            }

            if (e.CurrentState != TerminalBadgeState.WaitingForInput)
            {
                lock (_syncRoot)
                {
                    _notifiedWaitingEpisodes.Remove(e.SessionId);
                }
                DismissAlert(e.SessionId);
                return;
            }

            if (!_options.AlertsEnabled)
            {
                return;
            }

            SessionFocusSnapshot focus = GetFocusSnapshot();
            if (focus.IsSessionFocused(e.SessionId))
            {
                return;
            }

            DateTimeOffset now = _clock();
            SessionAttentionAlert alert;

            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }

                if (_notifiedWaitingEpisodes.Contains(e.SessionId) || _activeAlertsBySession.ContainsKey(e.SessionId))
                {
                    return;
                }

                if (_lastAlertUtcBySession.TryGetValue(e.SessionId, out DateTimeOffset prevUtc)
                    && _options.FlapCooldown > TimeSpan.Zero
                    && (now - prevUtc) < _options.FlapCooldown)
                {
                    return;
                }

                string title = e.SessionId;
                string projectKey = string.Empty;
                if (_deckController.TryGetBinding(e.SessionId, out SessionTabBinding? binding) && binding != null)
                {
                    title = binding.DisplayTitle;
                    projectKey = binding.ProjectKey;
                }

                long seq = ++_nextAlertSeq;
                string alertId = $"alert-{e.SessionId}-{seq}";
                string? snippet = e.Snapshot.PromptSnippet;
                string message = string.IsNullOrWhiteSpace(snippet)
                    ? $"{title} is waiting for input."
                    : $"{title} is waiting for input: {snippet}";

                bool playChime = _options.ChimeEnabled && _chimePlayer != null;
                alert = new SessionAttentionAlert(
                    alertId,
                    e.SessionId,
                    title,
                    projectKey,
                    message,
                    snippet,
                    now,
                    playChime);

                _notifiedWaitingEpisodes.Add(e.SessionId);
                _lastAlertUtcBySession[e.SessionId] = now;
                _activeAlertsBySession[e.SessionId] = new ActiveAlertRecord(alert, null);
                _sessionByAlertId[alertId] = e.SessionId;
            }

            if (alert.ChimePlayed)
            {
                try
                {
                    _chimePlayer?.PlayWaitingInputChime();
                }
                catch
                {
                    // Fault-isolate audio playback errors.
                }
            }

            IDisposable? handle = null;
            if (_notificationSink != null)
            {
                string capturedAlertId = alert.AlertId;
                try
                {
                    handle = _notificationSink.ShowWaitingInputAlert(alert, () => HandleAlertClicked(capturedAlertId));
                }
                catch
                {
                    // Fault-isolate notification sink errors.
                }
            }

            bool disposeHandleImmediately = false;
            lock (_syncRoot)
            {
                if (_activeAlertsBySession.TryGetValue(e.SessionId, out ActiveAlertRecord? current)
                    && string.Equals(current.Alert.AlertId, alert.AlertId, StringComparison.Ordinal))
                {
                    _activeAlertsBySession[e.SessionId] = new ActiveAlertRecord(alert, handle);
                }
                else
                {
                    disposeHandleImmediately = true;
                }
            }

            if (disposeHandleImmediately)
            {
                SafeDispose(handle);
            }

            AlertRaised?.Invoke(this, alert);
        }

        private bool FocusSessionCore(string sessionId, string? alertId)
        {
            if (!_deckController.TryGetBinding(sessionId, out SessionTabBinding? binding) || binding == null)
            {
                return false;
            }

            DismissAlert(binding.SessionId);
            _deckController.ActivateTab(binding.SessionId);

            var request = new SessionFocusRequest(
                binding.SessionId,
                alertId,
                binding.IsFloating,
                binding.FloatingWindowId);

            try
            {
                _focusNavigator?.FocusSession(request);
            }
            catch
            {
                // Fault-isolate window activation failures.
            }

            AlertClicked?.Invoke(this, request);
            return true;
        }

        private SessionFocusSnapshot GetFocusSnapshot()
        {
            if (_focusSnapshotProvider != null)
            {
                return _focusSnapshotProvider();
            }

            lock (_syncRoot)
            {
                return new SessionFocusSnapshot(_isDeckWindowActive, _focusedDeckSessionId, _activeFloatingSessionId);
            }
        }

        private static void SafeDispose(IDisposable? disposable)
        {
            try
            {
                disposable?.Dispose();
            }
            catch
            {
                // Ignore disposal faults.
            }
        }
    }

#if !PQSHELL_TERMINAL_CORE_ONLY
    /// <summary>
    /// Plays a subtle system chime via Win32 <c>user32.dll</c> <c>MessageBeep</c>.
    /// </summary>
    public sealed class Win32SubtleChimePlayer : ISessionAlertChimePlayer
    {
        private const uint MbIconAsterisk = 0x00000040;

        [DllImport("user32.dll")]
        private static extern bool MessageBeep(uint uType);

        public void PlayWaitingInputChime()
        {
            _ = MessageBeep(MbIconAsterisk);
        }
    }

    /// <summary>
    /// Displays clickable waiting-for-input alerts via <c>Sza.UiKit</c> <see cref="KitNotices"/>
    /// and optionally mirrors them to a <see cref="KitTrayIcon"/> balloon.
    /// </summary>
    public sealed class KitNoticeAlertSink : ISessionAlertNotificationSink
    {
        private readonly Func<IntPtr>? _ownerHandleProvider;
        private readonly KitTrayIcon? _trayIcon;

        public KitNoticeAlertSink(Func<IntPtr>? ownerHandleProvider = null, KitTrayIcon? trayIcon = null)
        {
            _ownerHandleProvider = ownerHandleProvider;
            _trayIcon = trayIcon;
        }

        public IDisposable? ShowWaitingInputAlert(SessionAttentionAlert alert, Action onActivate)
        {
            if (alert == null)
            {
                return null;
            }

            var spec = new NoticeSpec(
                alert.AlertId,
                NoticeKind.Toast,
                () => alert.Message)
            {
                Tone = Tone.Warning,
                Glyph = "status.warning",
                Look = NoticeLook.Card,
                Timeout = TimeSpan.FromSeconds(12),
                OwnerHandle = _ownerHandleProvider?.Invoke() ?? IntPtr.Zero,
                Commands = new[]
                {
                    new KitCommand("terminal.alert.focus", "Focus tab", _ =>
                    {
                        onActivate?.Invoke();
                        return Task.CompletedTask;
                    })
                    {
                        Glyph = "pq.terminal",
                        Place = CommandPlace.Bar,
                        Description = "Activate this waiting terminal tab and window."
                    }
                }
            };

            try
            {
                _trayIcon?.ShowBalloon("Session waiting for input", alert.Message, Tone.Warning);
            }
            catch
            {
                // Tray icon balloon is optional best-effort feedback.
            }

            return KitNotices.Show(spec);
        }
    }

    /// <summary>
    /// Restores and activates the exact Session Deck or floating tab <see cref="KitWindow"/>
    /// and focuses its terminal viewport.
    /// </summary>
    public sealed class DeckWindowFocusNavigator : ISessionFocusNavigator
    {
        private readonly SessionDeckController _deckController;
        private readonly Func<KitWindow?> _deckWindowProvider;
        private readonly Func<string, FloatingTabWindow?> _floatingWindowProvider;
        private readonly Action<string>? _viewportFocusAction;

        public DeckWindowFocusNavigator(
            SessionDeckController deckController,
            Func<KitWindow?> deckWindowProvider,
            Func<string, FloatingTabWindow?> floatingWindowProvider,
            Action<string>? viewportFocusAction = null)
        {
            _deckController = deckController ?? throw new ArgumentNullException(nameof(deckController));
            _deckWindowProvider = deckWindowProvider ?? throw new ArgumentNullException(nameof(deckWindowProvider));
            _floatingWindowProvider = floatingWindowProvider ?? throw new ArgumentNullException(nameof(floatingWindowProvider));
            _viewportFocusAction = viewportFocusAction;
        }

        public bool FocusSession(SessionFocusRequest request)
        {
            if (request == null || string.IsNullOrWhiteSpace(request.SessionId))
            {
                return false;
            }

            if (request.IsFloatingWindow)
            {
                FloatingTabWindow? floating = _floatingWindowProvider(request.SessionId);
                if (floating?.Window != null)
                {
                    ActivateKitWindow(floating.Window);
                    _viewportFocusAction?.Invoke(request.SessionId);
                    return true;
                }
            }

            _deckController.ActivateTab(request.SessionId);
            KitWindow? deckWindow = _deckWindowProvider();
            if (deckWindow != null)
            {
                ActivateKitWindow(deckWindow);
            }

            _viewportFocusAction?.Invoke(request.SessionId);
            return deckWindow != null;
        }

        private static void ActivateKitWindow(KitWindow window)
        {
            if (window.WindowState == WindowState.Minimized)
            {
                window.WindowState = WindowState.Normal;
            }
            window.Activate();
            window.Focus();
        }
    }
#endif
}
