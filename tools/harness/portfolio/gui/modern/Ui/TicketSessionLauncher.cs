#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;
using PQShell.Modern.Data;
using PQShell.Modern.Dialogs;
using PQShell.Modern.Host;
using PQShell.Modern.Sessions;
using PQShell.Modern.Terminal;
using PQShell.Modern.Workbench;
using Sza.UiKit.Shell;

namespace PQShell.Modern.Ui
{
    /// <summary>What <see cref="TicketSessionLauncher"/> needs from the shell.</summary>
    public sealed class TicketSessionLauncherHost
    {
        public IPortfolioDataService DataService { get; set; } = null!;
        public string PqScriptPath { get; set; } = string.Empty;
        public Func<string, string?> ResolveRepoRoot { get; set; } = static _ => null;

        /// <summary>Null when the shell has no Session Deck.</summary>
        public TerminalSessionManager? DeckSessions { get; set; }
        public Func<TerminalSessionStartRequest, TerminalSession>? StartInDeck { get; set; }
        public Action<string> ShowDeckTab { get; set; } = static _ => { };
        public ExternalTerminalLauncher External { get; set; } = new ExternalTerminalLauncher();
        public Action<string> ReportWarning { get; set; } = static _ => { };
    }

    /// <summary>Starts a manual session for a whole project, without a ticket.</summary>
    public interface IProjectSessionLauncher
    {
        /// <summary>Opens the launch window for the project and completes when it closes.</summary>
        Task<SelectiveSessionLaunchResult> OpenProjectSessionAsync(string repoKey, string repoPath, CancellationToken ct);

        /// <summary>Starts Claude in the project folder at once, without a window.</summary>
        Task<SelectiveSessionLaunchResult> StartClaudeTerminalAsync(string repoKey, string repoPath, CancellationToken ct);
    }

    /// <summary>
    /// The one way a ticket or project view starts a manual session: opens <see cref="SessionLaunchDialog"/>, then
    /// runs the chosen agent in the Session Deck, or in a console window when the deck cannot take it.
    /// </summary>
    public sealed class TicketSessionLauncher : ISelectiveSessionLauncher, IProjectSessionLauncher, IDisposable
    {
        private readonly TicketSessionLauncherHost _host;
        private readonly SessionPresetStore _presets;
        private readonly SessionRobotHold _hold;
        private readonly SessionLaunchRunner _runner;
        private KitWindow? _open;
        private string _openFor = string.Empty;
        private bool _swept;
        private bool _startingDirect;

        public TicketSessionLauncher(TicketSessionLauncherHost host)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            string root = host.DataService.PortfolioRoot;
            _presets = new SessionPresetStore(root);
            _hold = new SessionRobotHold(root);
            _runner = new SessionLaunchRunner(_hold, StartInDeck, StartInWindow, host.ReportWarning);
        }

        /// <summary>
        /// Opens the launch window and completes when it closes. Callers come from any thread; the window belongs to
        /// the interface thread.
        /// </summary>
        public Task<SelectiveSessionLaunchResult> LaunchAsync(SelectiveSessionRequest request, CancellationToken ct)
        {
            if (request == null) throw new ArgumentNullException(nameof(request));
            var target = new SessionLaunchTarget
            {
                Scope = SessionScopeKind.Ticket,
                RepoKey = request.RepoKey.Trim(),
                RepoPath = !string.IsNullOrWhiteSpace(request.WorkingDirectory)
                    ? request.WorkingDirectory
                    : _host.ResolveRepoRoot(request.RepoKey) ?? string.Empty,
                TicketId = request.TicketId.Trim(),
                SpecPath = request.SpecPath
            };
            return LaunchAsync(target, ct);
        }

        public Task<SelectiveSessionLaunchResult> OpenProjectSessionAsync(string repoKey, string repoPath, CancellationToken ct)
        {
            return LaunchAsync(ProjectSessionCommands.CreateTarget(repoKey, repoPath), ct);
        }

        public Task<SelectiveSessionLaunchResult> StartClaudeTerminalAsync(string repoKey, string repoPath, CancellationToken ct)
        {
            SessionLaunchTarget target = ProjectSessionCommands.CreateTarget(repoKey, repoPath);
            return OnInterfaceThreadAsync(() => StartDirectAsync(target, ct));
        }

        public Task<SelectiveSessionLaunchResult> LaunchAsync(SessionLaunchTarget target, CancellationToken ct)
        {
            return OnInterfaceThreadAsync(() => OpenAsync(target, ct));
        }

        private static async Task<SelectiveSessionLaunchResult> OnInterfaceThreadAsync(Func<Task<SelectiveSessionLaunchResult>> start)
        {
            Dispatcher? dispatcher = Application.Current?.Dispatcher;
            if (dispatcher == null)
            {
                return NotStarted("The panel is closing.");
            }
            if (dispatcher.CheckAccess())
            {
                return await start().ConfigureAwait(true);
            }
            Task<SelectiveSessionLaunchResult> opened = await dispatcher.InvokeAsync(start).Task.ConfigureAwait(false);
            return await opened.ConfigureAwait(false);
        }

        private async Task<SelectiveSessionLaunchResult> OpenAsync(SessionLaunchTarget target, CancellationToken ct)
        {
            ct.ThrowIfCancellationRequested();
            if (_open != null)
            {
                _open.Activate();
                return NotStarted($"The start window for {_openFor} is still open. Start or close it first.");
            }
            SessionLaunchModel model = CreateModel(target);
            var dialog = new SessionLaunchDialog(model, CheckAsync, _runner.Start);
            var closed = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            KitWindow window = KitApp.OpenWindow(dialog.CreateWindowSpec(), ActiveWindowHandle());
            _open = window;
            _openFor = target.DisplayName;
            window.Closed += (_, _) =>
            {
                _open = null;
                closed.TrySetResult(true);
            };
            using (ct.Register(() => window.Dispatcher.BeginInvoke(new Action(window.Close))))
            {
                await closed.Task.ConfigureAwait(true);
            }
            return dialog.Outcome == null
                ? NotStarted($"No session was started for {target.DisplayName}.")
                : new SelectiveSessionLaunchResult { Launched = true, Message = dialog.Outcome.Message };
        }

        private async Task<SelectiveSessionLaunchResult> StartDirectAsync(SessionLaunchTarget target, CancellationToken ct)
        {
            if (_startingDirect)
            {
                return NotStarted("Another session is being started. Wait for it first.");
            }
            _startingDirect = true;
            try
            {
                SessionLaunchOutcome outcome = await _runner.StartDirectAsync(CreateModel(target), CheckAsync, ct).ConfigureAwait(true);
                return new SelectiveSessionLaunchResult { Launched = outcome.Launched, Message = outcome.Message };
            }
            finally
            {
                _startingDirect = false;
            }
        }

        private SessionLaunchModel CreateModel(SessionLaunchTarget target)
        {
            if (!_swept)
            {
                _swept = true;
                _ = Task.Run(_hold.SweepDead);
            }
            return new SessionLaunchModel(target, _presets, SessionRobotHold.ReadDefault(_host.DataService.PortfolioRoot), _host.PqScriptPath);
        }

        private async Task<SessionPreflightReport> CheckAsync(SessionLaunchRequest request, CancellationToken ct)
        {
            try
            {
                SessionActiveState[] active = ReadActiveSessions();
                IReadOnlyList<PortfolioWorkerItem> workers = await _host.DataService.GetWorkersAsync(ct).ConfigureAwait(false);
                string root = _host.DataService.PortfolioRoot;
                return await Task.Run(() => SessionPreflight.Evaluate(request, new SessionPreflightInputs
                {
                    PortfolioRoot = root,
                    ActiveSessions = active,
                    Workers = workers.Where(w => w.Alive).Select(w => new SessionWorkerState
                    {
                        Slot = w.Slot,
                        ProcessId = w.Pid,
                        RepoKey = w.Repository ?? string.Empty,
                        TicketId = w.Ticket ?? string.Empty,
                        Agent = w.Agent ?? string.Empty
                    }).ToArray(),
                    Providers = ProviderLimitsController.LoadLocalSnapshot(root).Pools.Select(ToProviderState).ToArray()
                }), ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex)
            {
                PqTraceLogListener.LogException("session-launch.preflight", ex);
                return new SessionPreflightReport
                {
                    Findings = new[]
                    {
                        new SessionFinding(SessionFindingKind.InvalidRequest, SessionFindingSeverity.Blocking, "The check could not run", ex.Message)
                    }
                };
            }
        }

        private SessionActiveState[] ReadActiveSessions()
        {
            if (_host.DeckSessions == null)
            {
                return Array.Empty<SessionActiveState>();
            }
            return _host.DeckSessions.GetActiveSessions()
                .Select(s => s.Metadata)
                .Where(m => m.SessionType == TerminalSessionType.Agent || m.SessionType == TerminalSessionType.Worker)
                .Select(m =>
                {
                    SessionLaunchPlan? plan = _runner.FindRunning(m.SessionId);
                    return new SessionActiveState
                    {
                        SessionId = m.SessionId,
                        RepoKey = m.ProjectKey,
                        TicketId = plan?.Target.TicketId ?? string.Empty,
                        RuntimeSessionId = plan?.RuntimeSessionId ?? string.Empty,
                        Title = m.Title
                    };
                })
                .ToArray();
        }

        private static SessionProviderState ToProviderState(ProviderPoolSnapshotItem pool)
        {
            return new SessionProviderState
            {
                Agent = pool.Agent,
                Label = pool.ProviderLabel,
                Position = pool.OrderPosition,
                Held = pool.Held,
                HoldUntil = pool.HoldUntil,
                ReserveBlocked = pool.ReserveBlocked,
                ReserveMark = pool.ReserveMark,
                WeeklyUsed = pool.WeeklyUsed,
                WeeklyUntil = pool.WeeklyUntil,
                Stopped = pool.Stopped,
                StopLevel = pool.StopLevel
            };
        }

        private SessionStarted? StartInDeck(SessionLaunchPlan plan)
        {
            if (_host.StartInDeck == null || _host.DeckSessions == null)
            {
                return null;
            }

            TerminalSession session = _host.StartInDeck(new TerminalSessionStartRequest
            {
                SessionId = plan.SessionId,
                ProjectKey = plan.Target.RepoKey,
                SessionType = plan.Runtime == SessionRuntimeKind.RobotPass ? TerminalSessionType.Worker : TerminalSessionType.Agent,
                Title = plan.Title,
                WorkingDirectory = plan.Target.RepoPath,
                Command = plan.Command.DeckCommandLine,
                EnvironmentVariables = plan.Environment,
                HostFactory = plan.NeedsLocalTerminal ? static () => new ConPtyProcess() : null,
                Profile = SessionRuntimes.ProgramName(plan.Runtime),
                Model = plan.Command.Model,
                Prompt = plan.Command.Prompt
            });
            try
            {
                _host.ShowDeckTab(session.SessionId);
            }
            catch (Exception ex)
            {
                // The agent already runs; only its tab was not brought forward. Starting it again would make two.
                _host.ReportWarning("The session runs, but its Session Deck tab could not be shown: " + ex.Message);
            }
            return new SessionStarted
            {
                SessionId = session.SessionId,
                ProcessId = session.ProcessId,
                Place = "Session Deck",
                HostBacked = session.IsHostBacked,
                SurvivesPanel = session.IsHostBacked,
                WhenEnded = ended => WatchDeckSession(_host.DeckSessions, session, ended)
            };
        }

        private static void WatchDeckSession(TerminalSessionManager sessions, TerminalSession session, Action ended)
        {
            string sessionId = session.SessionId;
            int processId = session.ProcessId;
            bool hostBacked = session.IsHostBacked;
            int done = 0;

            void Finish()
            {
                if (Interlocked.Exchange(ref done, 1) == 0)
                {
                    session.StateChanged -= OnStateChanged;
                    sessions.SessionRemoved -= OnRemoved;
                    ended();
                }
            }

            void OnStateChanged(object? sender, TerminalMirrorStateEvent e)
            {
                if (IsOver(e.CurrentState))
                {
                    Finish();
                }
            }

            void OnRemoved(object? sender, string removedId)
            {
                // A host session goes on after its tab is detached; its marker then lives as long as its process.
                if (string.Equals(removedId, sessionId, StringComparison.Ordinal)
                    && !(hostBacked && SessionRobotHold.IsProcessAlive(processId, 0)))
                {
                    Finish();
                }
            }

            session.StateChanged += OnStateChanged;
            sessions.SessionRemoved += OnRemoved;
            if (IsOver(session.State))
            {
                Finish();
            }
        }

        private static bool IsOver(TerminalSessionState state)
        {
            return state == TerminalSessionState.Exited || state == TerminalSessionState.Failed || state == TerminalSessionState.Terminated;
        }

        private SessionStarted StartInWindow(SessionLaunchPlan plan)
        {
            ExternalTerminalLaunchResult result = _host.External.PopOut(new ExternalTerminalPopOutRequest
            {
                SessionId = plan.SessionId,
                ProjectKey = plan.Target.RepoKey,
                SessionType = TerminalSessionType.Agent,
                Title = plan.Title,
                WorkingDirectory = plan.Target.RepoPath,
                SessionCommand = plan.Command.ExternalScript,
                ExecuteCommand = true,
                KeepOpenAfterCommand = false,
                OwnWindow = true,
                EnvironmentVariables = plan.Environment
            });
            if (!result.Launched)
            {
                throw new InvalidOperationException(result.Error ?? "No terminal could be opened.");
            }
            int processId = result.ProcessId ?? 0;
            return new SessionStarted
            {
                SessionId = plan.SessionId,
                ProcessId = processId,
                Place = "a terminal window",
                SurvivesPanel = true,
                WhenEnded = ended => WatchProcess(processId, ended)
            };
        }

        private static void WatchProcess(int processId, Action ended)
        {
            int done = 0;
            void Finish()
            {
                if (Interlocked.Exchange(ref done, 1) == 0)
                {
                    ended();
                }
            }

            try
            {
                Process process = Process.GetProcessById(processId);
                process.Exited += (_, _) =>
                {
                    Finish();
                    process.Dispose();
                };
                process.EnableRaisingEvents = true;
            }
            catch (Exception ex) when (ex is ArgumentException || ex is InvalidOperationException || ex is System.ComponentModel.Win32Exception)
            {
                Finish(); // Already gone.
            }
        }

        private static IntPtr ActiveWindowHandle()
        {
            Window? owner = Application.Current?.Windows.OfType<Window>().FirstOrDefault(w => w.IsActive) ?? Application.Current?.MainWindow;
            return owner == null ? IntPtr.Zero : new WindowInteropHelper(owner).Handle;
        }

        private static SelectiveSessionLaunchResult NotStarted(string message)
        {
            return new SelectiveSessionLaunchResult { Launched = false, Message = message };
        }

        public void Dispose()
        {
            _open?.Close();
            _runner.Shutdown();
        }
    }
}
