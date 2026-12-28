#nullable enable
using System;
using System.Collections.Generic;
using PQShell.Modern.State;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Host target selected when launching a robot worker pass.
    /// </summary>
    public enum WorkerLaunchTarget
    {
        SessionDeck = 0,
        ExternalTerminal = 1
    }

    /// <summary>
    /// Bounded run selected for a robot worker launch.
    /// </summary>
    public enum WorkerStartMode
    {
        Standard = 0,
        SinglePass = 1,
        Drain = 2
    }

    /// <summary>
    /// Parameters describing a robot worker launch routed through <see cref="WorkerDeckLaunchPolicy"/>.
    /// </summary>
    public sealed class WorkerDeckLaunchRequest
    {
        public string? SessionId { get; set; }
        public string ProjectKey { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;
        public string WorkingDirectory { get; set; } = string.Empty;
        public string Command { get; set; } = string.Empty;
        public int Columns { get; set; } = 120;
        public int Rows { get; set; } = 30;
        public WorkerLaunchTarget? OverrideTarget { get; set; }
        public IReadOnlyDictionary<string, string>? EnvironmentVariables { get; set; }

        public static WorkerDeckLaunchRequest ForPqWorker(
            string pqScriptPath,
            string workingDirectory,
            string? projectKey = null,
            string? ticketTarget = null,
            string? title = null,
            IReadOnlyDictionary<string, string>? extraEnv = null,
            WorkerStartMode mode = WorkerStartMode.Standard)
        {
            if (string.IsNullOrWhiteSpace(pqScriptPath))
            {
                throw new ArgumentException("Queue script path is required.", nameof(pqScriptPath));
            }

            string trimmedScript = pqScriptPath.Trim().Replace("\"", string.Empty);
            // "portfolio" is the label of an untargeted worker, not a registry key.
            string repo = (projectKey ?? string.Empty).Trim();
            if (repo == "portfolio" || !System.Text.RegularExpressions.Regex.IsMatch(repo, @"^[\w.-]+$"))
            {
                repo = string.Empty;
            }

            string start = $"pwsh -NoLogo -NoProfile -File \"{trimmedScript}\" start";
            if (mode == WorkerStartMode.SinglePass)
            {
                start += " -MaxTickets 1";
            }
            else if (mode == WorkerStartMode.Drain)
            {
                start += " -Drain";
            }
            string command = !string.IsNullOrWhiteSpace(ticketTarget)
                ? $"{start} -Ticket {ticketTarget.Trim()}"
                : repo.Length > 0 ? $"{start} -Repo {repo}" : start;

            string modeSuffix = mode == WorkerStartMode.SinglePass ? " (1 Pass)"
                : mode == WorkerStartMode.Drain ? " (Drain)" : string.Empty;
            string resolvedTitle = !string.IsNullOrWhiteSpace(title)
                ? title.Trim()
                : !string.IsNullOrWhiteSpace(ticketTarget)
                    ? $"Worker {ticketTarget.Trim()}{modeSuffix}"
                    : repo.Length > 0 ? $"Worker {repo}{modeSuffix}" : $"Portfolio Worker{modeSuffix}";

            return new WorkerDeckLaunchRequest
            {
                ProjectKey = string.IsNullOrWhiteSpace(projectKey) ? "portfolio" : projectKey.Trim(),
                Title = resolvedTitle,
                WorkingDirectory = workingDirectory ?? string.Empty,
                Command = command,
                EnvironmentVariables = extraEnv
            };
        }
    }

    /// <summary>
    /// Outcome produced by <see cref="WorkerDeckLaunchPolicy.LaunchWorker"/>.
    /// </summary>
    public sealed class WorkerDeckLaunchResult
    {
        private WorkerDeckLaunchResult(
            bool launched,
            WorkerLaunchTarget target,
            TerminalSession? deckSession,
            ExternalTerminalLaunchResult? externalResult,
            string? error)
        {
            Launched = launched;
            Target = target;
            DeckSession = deckSession;
            ExternalResult = externalResult;
            Error = error;
        }

        public bool Launched { get; }
        public WorkerLaunchTarget Target { get; }
        public TerminalSession? DeckSession { get; }
        public ExternalTerminalLaunchResult? ExternalResult { get; }
        public string? Error { get; }

        public static WorkerDeckLaunchResult FromDeck(TerminalSession session)
        {
            return new WorkerDeckLaunchResult(true, WorkerLaunchTarget.SessionDeck, session, null, null);
        }

        public static WorkerDeckLaunchResult FromExternal(ExternalTerminalLaunchResult external)
        {
            return new WorkerDeckLaunchResult(
                external.Launched,
                WorkerLaunchTarget.ExternalTerminal,
                null,
                external,
                external.Launched ? null : external.Error);
        }

        public static WorkerDeckLaunchResult Failure(WorkerLaunchTarget target, string error)
        {
            return new WorkerDeckLaunchResult(false, target, null, null, error);
        }
    }

    /// <summary>
    /// Implements the owner-approved worker launch policy (CANONR-0931 section 7):
    /// newly started robot workers open inside the embedded Session Deck by default
    /// (<c>HostWorkersInDeck = true</c>), with an explicit toggle for external consoles and
    /// one-click Pop out without killing the running deck session.
    /// </summary>
    public sealed class WorkerDeckLaunchPolicy
    {
        private readonly TerminalSessionManager _sessionManager;
        private readonly ExternalTerminalLauncher _externalLauncher;
        private readonly Func<bool> _readHostWorkersInDeck;
        private readonly Action<bool> _writeHostWorkersInDeck;
        private bool _fallbackHostInDeck = ModernUiStateStore.DefaultHostWorkersInDeck;

        public WorkerDeckLaunchPolicy(
            TerminalSessionManager sessionManager,
            ExternalTerminalLauncher? externalLauncher = null,
            Func<bool>? readHostWorkersInDeck = null,
            Action<bool>? writeHostWorkersInDeck = null)
        {
            _sessionManager = sessionManager ?? throw new ArgumentNullException(nameof(sessionManager));
            _externalLauncher = externalLauncher ?? new ExternalTerminalLauncher();
            _readHostWorkersInDeck = readHostWorkersInDeck ?? (() => _fallbackHostInDeck);
            _writeHostWorkersInDeck = writeHostWorkersInDeck ?? (value => _fallbackHostInDeck = value);
        }

        public TerminalSessionManager SessionManager => _sessionManager;
        public ExternalTerminalLauncher ExternalLauncher => _externalLauncher;

        public bool HostWorkersInDeck => _readHostWorkersInDeck();

        public WorkerLaunchTarget DefaultTarget =>
            HostWorkersInDeck ? WorkerLaunchTarget.SessionDeck : WorkerLaunchTarget.ExternalTerminal;

        public event EventHandler<bool>? HostWorkersInDeckChanged;
        public event EventHandler<WorkerDeckLaunchResult>? WorkerLaunched;

        public static WorkerDeckLaunchPolicy FromStateStore(
            TerminalSessionManager sessionManager,
            string? portfolioRootOverride = null,
            ExternalTerminalLauncher? externalLauncher = null)
        {
            if (sessionManager == null)
            {
                throw new ArgumentNullException(nameof(sessionManager));
            }

            return new WorkerDeckLaunchPolicy(
                sessionManager,
                externalLauncher,
                () => ModernUiStateStore.Load(portfolioRootOverride).HostWorkersInDeck,
                enabled =>
                {
                    ModernUiStateData state = ModernUiStateStore.Load(portfolioRootOverride);
                    state.HostWorkersInDeck = enabled;
                    ModernUiStateStore.Save(state, portfolioRootOverride);
                });
        }

        public void SetHostWorkersInDeck(bool enabled)
        {
            bool previous = HostWorkersInDeck;
            _writeHostWorkersInDeck(enabled);
            if (previous != enabled)
            {
                HostWorkersInDeckChanged?.Invoke(this, enabled);
            }
        }

        public bool ToggleHostWorkersInDeck()
        {
            bool next = !HostWorkersInDeck;
            SetHostWorkersInDeck(next);
            return next;
        }

        public WorkerLaunchTarget ResolveTarget(WorkerDeckLaunchRequest request)
        {
            if (request == null)
            {
                throw new ArgumentNullException(nameof(request));
            }
            return request.OverrideTarget ?? DefaultTarget;
        }

        public WorkerDeckLaunchResult LaunchWorker(WorkerDeckLaunchRequest request)
        {
            if (request == null)
            {
                throw new ArgumentNullException(nameof(request));
            }

            WorkerLaunchTarget target = ResolveTarget(request);
            if (string.IsNullOrWhiteSpace(request.Command))
            {
                return WorkerDeckLaunchResult.Failure(target, "Worker command must not be empty.");
            }

            WorkerDeckLaunchResult result;
            if (target == WorkerLaunchTarget.SessionDeck)
            {
                try
                {
                    var startReq = new TerminalSessionStartRequest
                    {
                        SessionId = request.SessionId,
                        ProjectKey = string.IsNullOrWhiteSpace(request.ProjectKey) ? "portfolio" : request.ProjectKey.Trim(),
                        SessionType = TerminalSessionType.Worker,
                        Title = string.IsNullOrWhiteSpace(request.Title) ? "Worker" : request.Title.Trim(),
                        WorkingDirectory = request.WorkingDirectory ?? string.Empty,
                        Command = request.Command,
                        Columns = request.Columns > 0 ? request.Columns : 120,
                        Rows = request.Rows > 0 ? request.Rows : 30,
                        EnvironmentVariables = request.EnvironmentVariables,
                        EnableUtf8Environment = true
                    };
                    TerminalSession session = _sessionManager.CreateAndStartSession(startReq);
                    result = WorkerDeckLaunchResult.FromDeck(session);
                }
                catch (Exception ex)
                {
                    result = WorkerDeckLaunchResult.Failure(target, ex.Message);
                }
            }
            else
            {
                var popReq = new ExternalTerminalPopOutRequest
                {
                    SessionId = string.IsNullOrWhiteSpace(request.SessionId) ? Guid.NewGuid().ToString("N") : request.SessionId.Trim(),
                    ProjectKey = string.IsNullOrWhiteSpace(request.ProjectKey) ? "portfolio" : request.ProjectKey.Trim(),
                    SessionType = TerminalSessionType.Worker,
                    Title = string.IsNullOrWhiteSpace(request.Title) ? "Worker" : request.Title.Trim(),
                    WorkingDirectory = request.WorkingDirectory ?? string.Empty,
                    SessionCommand = request.Command,
                    ExecuteCommand = true,
                    KeepOpenAfterCommand = true,
                    EnvironmentVariables = request.EnvironmentVariables
                };
                ExternalTerminalLaunchResult extResult = _externalLauncher.PopOut(popReq);
                result = WorkerDeckLaunchResult.FromExternal(extResult);
            }

            WorkerLaunched?.Invoke(this, result);
            return result;
        }

        public ExternalTerminalLaunchResult PopOutWorkerToExternalTerminal(string sessionId, bool executeCommand = false)
        {
            if (string.IsNullOrWhiteSpace(sessionId) || !_sessionManager.TryGetSession(sessionId, out TerminalSession? session) || session == null)
            {
                return ExternalTerminalLaunchResult.Failure($"Terminal session '{sessionId}' was not found.");
            }
            return PopOutSessionToExternalTerminal(session, executeCommand);
        }

        public ExternalTerminalLaunchResult PopOutSessionToExternalTerminal(TerminalSession session, bool executeCommand = false)
        {
            if (session == null)
            {
                throw new ArgumentNullException(nameof(session));
            }
            ExternalTerminalPopOutRequest req = ExternalTerminalPopOutRequest.FromSession(session);
            req.ExecuteCommand = executeCommand;
            return _externalLauncher.PopOut(req);
        }
    }
}
