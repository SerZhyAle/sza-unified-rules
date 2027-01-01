#nullable enable
// CANONR-1583: carries the readings of the existing feeds to PanelNotificationService and shows what comes back through
// the panel's tray icon. It owns no timer and reads no file.
using System;
using System.Collections.Generic;
using System.Windows.Threading;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Data;
using PQShell.Modern.Health;
using PQShell.Modern.Host;
using PQShell.Modern.Modules;
using PQShell.Modern.Notifications;
using PQShell.Modern.Observatory;
using PQShell.Modern.Releases;
using PQShell.Modern.Terminal;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;

namespace PQShell.Modern.Ui
{
    public sealed class PqNotificationPresenter : IDisposable
    {
        private readonly ModernShellWindow _shell;
        private readonly KitTrayIcon _tray;
        private readonly Dispatcher _dispatcher;
        private readonly PanelNotificationService _service;
        private readonly SessionAlertService? _sessions;
        private readonly Win32SubtleChimePlayer _chime = new Win32SubtleChimePlayer();
        private PanelAlert? _clickTarget;
        private bool _disposed;

        public PqNotificationPresenter(ModernShellWindow shell, PqKitHost host, KitTrayIcon tray, Dispatcher dispatcher)
        {
            _shell = shell ?? throw new ArgumentNullException(nameof(shell));
            _tray = tray ?? throw new ArgumentNullException(nameof(tray));
            _dispatcher = dispatcher ?? throw new ArgumentNullException(nameof(dispatcher));
            ArgumentNullException.ThrowIfNull(host);
            _service = new PanelNotificationService(() => host.Notifications);
            _sessions = shell.TerminalDeckModule?.Runtime.AlertService;

            _tray.BalloonClick += OnBalloonClick;
            _shell.StatusSnapshotRead += OnStatusSnapshotRead;
            if (shell.Registry.WorkerObservatoryFeed is { } workers)
            {
                workers.SnapshotUpdated += OnWorkersRead;
            }
            if (shell.Registry.HealthHubFeed is { } health)
            {
                health.SnapshotChanged += OnHealthRead;
                // This feed speaks only on a change, and its first reading came before this object.
                Present(_service.ObserveNightly(health.CurrentSnapshot.NightlyRows));
            }
            if (shell.Registry.ReleaseCenterFeed is { } releases)
            {
                releases.SnapshotUpdated += OnReleasesRead;
                Present(_service.ObserveReleases(releases.LatestSnapshot.Repos));
            }
            if (_sessions != null)
            {
                _sessions.AlertRaised += OnSessionWaiting;
                _sessions.AlertDismissed += OnSessionAnswered;
            }
            ShellActivity.AlertReader = () => host.Notifications.Enabled;
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            ShellActivity.AlertReader = () => false;
            _tray.BalloonClick -= OnBalloonClick;
            _shell.StatusSnapshotRead -= OnStatusSnapshotRead;
            if (_shell.Registry.WorkerObservatoryFeed is { } workers)
            {
                workers.SnapshotUpdated -= OnWorkersRead;
            }
            if (_shell.Registry.HealthHubFeed is { } health)
            {
                health.SnapshotChanged -= OnHealthRead;
            }
            if (_shell.Registry.ReleaseCenterFeed is { } releases)
            {
                releases.SnapshotUpdated -= OnReleasesRead;
            }
            if (_sessions != null)
            {
                _sessions.AlertRaised -= OnSessionWaiting;
                _sessions.AlertDismissed -= OnSessionAnswered;
            }
        }

        private void OnStatusSnapshotRead(object? sender, PortfolioSnapshot snapshot) =>
            Present(_service.ObserveProviders(snapshot.Providers));

        private void OnWorkersRead(object? sender, ObservatorySnapshotEventArgs e) =>
            Present(_service.ObserveWorkers(e.Snapshot.ActiveWorkers));

        private void OnHealthRead(object? sender, HealthHubSnapshotChangedEventArgs e) =>
            Present(_service.ObserveNightly(e.State.Snapshot.NightlyRows));

        private void OnReleasesRead(object? sender, ReleaseSnapshotUpdatedEventArgs e) =>
            Present(_service.ObserveReleases(e.Snapshot.Repos));

        private void OnSessionWaiting(object? sender, SessionAttentionAlert alert) => OnUi(() =>
        {
            if (!IsInView(alert.SessionId))
            {
                Present(_service.ObserveWaitingSession(alert.SessionId, alert.SessionTitle, alert.Message));
            }
        });

        private void OnSessionAnswered(object? sender, string sessionId) =>
            OnUi(() => _service.ClearWaitingSession(sessionId));

        // The deck reports focus only for its own window; on the shell's page the owner may be looking right at it.
        private bool IsInView(string sessionId)
        {
            KitWindow? window = _shell.MainWindow;
            return window != null
                && window.IsActive
                && string.Equals(window.CurrentPageId, PqSurfaceIds.TerminalDeck, StringComparison.Ordinal)
                && string.Equals(
                    _shell.TerminalDeckModule?.DeckController.ActiveSessionId, sessionId, StringComparison.Ordinal);
        }

        // Feeds answer on their own threads.
        private void OnUi(Action action)
        {
            if (!_dispatcher.CheckAccess())
            {
                _ = _dispatcher.BeginInvoke(() => OnUi(action));
                return;
            }
            if (!_disposed)
            {
                action();
            }
        }

        private void Present(IReadOnlyList<PanelAlert> alerts)
        {
            if (alerts.Count > 0)
            {
                OnUi(() => Show(alerts));
            }
        }

        private void Show(IReadOnlyList<PanelAlert> alerts)
        {
            CommandLogConsoleController log = _shell.ActionCoordinator.Console;
            foreach (PanelAlert alert in alerts)
            {
                log.Append(PanelNotificationService.FormatLogLine(alert));
            }
            PanelBalloon? balloon = PanelNotificationService.Compose(alerts);
            if (balloon == null)
            {
                return;
            }
            _clickTarget = balloon.Target;
            _tray.ShowBalloon(balloon.Title, balloon.Text, ToneOf(balloon.Target.Kind));
            if (balloon.Target.Kind == PanelAlertKind.SessionWaiting && _sessions?.Options.ChimeEnabled == true)
            {
                _chime.PlayWaitingInputChime();
            }
        }

        private static Tone ToneOf(PanelAlertKind kind)
        {
            return kind switch
            {
                PanelAlertKind.RedNightly => Tone.Danger,
                PanelAlertKind.WorkerStall or PanelAlertKind.ProviderLimit => Tone.Warning,
                _ => Tone.Info
            };
        }

        private void OnBalloonClick(object? sender, EventArgs e)
        {
            PanelAlert? target = _clickTarget;
            if (target == null)
            {
                return;
            }
            _shell.ShowMainWindow();
            if (target.Kind == PanelAlertKind.ProviderLimit)
            {
                _ = _shell.Dialogs.OpenProviderLimits();
                return;
            }
            _shell.NavigateToModule(PanelNotificationService.TargetSurface(target.Kind));
            if (target.Kind == PanelAlertKind.SessionWaiting)
            {
                _ = _sessions?.FocusSessionFromAlert(target.SessionId);
            }
        }
    }
}
