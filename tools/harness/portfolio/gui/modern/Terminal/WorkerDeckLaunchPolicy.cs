#nullable enable
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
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
    /// Backend selected for a terminal session launched inside the Session Deck.
    /// </summary>
    public enum TerminalSessionLaunchMode
    {
        LocalConPty = 0,
        FileDoHost = 1,
        LocalConPtyFallback = 2
    }

    /// <summary>
    /// Configuration for routing agent and robot worker launches through the FileDO session host.
    /// </summary>
    public sealed class FileDoHostLaunchOptions
    {
        public bool Enabled { get; set; } = true;
        public string DefaultAgentProfile { get; set; } = "claude";
        public string DefaultWorkerProfile { get; set; } = "single-pass-robot";
        public string DefaultSender { get; set; } = "pqshell";
        public string DefaultWorkerSender { get; set; } = "pq-pqshell";
        public string? SettingsPath { get; set; }
        public TimeSpan PollInterval { get; set; } = TimeSpan.FromMilliseconds(250);
        public int OutputReadMaxBytes { get; set; } = 65536;
        public TimeSpan DefaultStopGrace { get; set; } = TimeSpan.FromSeconds(5);
        public bool EnableHostBackgroundPolling { get; set; } = true;
        public Func<TerminalSessionStartRequest, string?>? ProfileResolver { get; set; }
        public Action<string>? FallbackLogger { get; set; }
    }

    /// <summary>
    /// Diagnostic event raised whenever a host-first agent or worker launch falls back to local ConPTY.
    /// </summary>
    public sealed class TerminalSessionLaunchFallbackEventArgs : EventArgs
    {
        public TerminalSessionLaunchFallbackEventArgs(
            TerminalSessionType sessionType,
            string projectKey,
            string title,
            string profile,
            string reason,
            string detail,
            DateTimeOffset timestampUtc)
        {
            SessionType = sessionType;
            ProjectKey = projectKey ?? string.Empty;
            Title = title ?? string.Empty;
            Profile = profile ?? string.Empty;
            Reason = reason ?? string.Empty;
            Detail = detail ?? string.Empty;
            TimestampUtc = timestampUtc;
        }

        public TerminalSessionType SessionType { get; }
        public string ProjectKey { get; }
        public string Title { get; }
        public string Profile { get; }
        public string Reason { get; }
        public string Detail { get; }
        public DateTimeOffset TimestampUtc { get; }

        public string FormatLogLine()
        {
            string label = string.IsNullOrWhiteSpace(Title) ? SessionType.ToString() : Title;
            string prof = string.IsNullOrWhiteSpace(Profile) ? "-" : Profile;
            string suffix = string.IsNullOrWhiteSpace(Detail) ? string.Empty : $" - {Detail}";
            return $"FileDO session host fallback to local ConPTY for '{label}' (type={SessionType}, profile={prof}, reason={Reason}){suffix}";
        }
    }

    /// <summary>
    /// Outcome produced by <see cref="WorkerDeckLaunchPolicy.LaunchSession"/> and
    /// <see cref="WorkerDeckLaunchPolicy.LaunchSessionAsync"/>.
    /// </summary>
    public sealed class TerminalSessionLaunchResult
    {
        public TerminalSessionLaunchResult(
            TerminalSession session,
            TerminalSessionLaunchMode launchMode,
            string? hostSessionId = null,
            string? profile = null,
            string? fallbackReason = null,
            string? fallbackDetail = null)
        {
            Session = session ?? throw new ArgumentNullException(nameof(session));
            LaunchMode = launchMode;
            HostSessionId = hostSessionId ?? string.Empty;
            Profile = profile ?? string.Empty;
            FallbackReason = fallbackReason ?? string.Empty;
            FallbackDetail = fallbackDetail ?? string.Empty;
        }

        public TerminalSession Session { get; }
        public TerminalSessionLaunchMode LaunchMode { get; }
        public bool UsedFileDoHost => LaunchMode == TerminalSessionLaunchMode.FileDoHost;
        public bool UsedFallback => LaunchMode == TerminalSessionLaunchMode.LocalConPtyFallback;
        public string HostSessionId { get; }
        public string Profile { get; }
        public string FallbackReason { get; }
        public string FallbackDetail { get; }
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
        public string? Profile { get; set; }
        public string? Model { get; set; }
        public string? Prompt { get; set; }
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
            string? error,
            TerminalSessionLaunchMode launchMode = TerminalSessionLaunchMode.LocalConPty,
            string? fallbackReason = null,
            string? fallbackDetail = null)
        {
            Launched = launched;
            Target = target;
            DeckSession = deckSession;
            ExternalResult = externalResult;
            Error = error;
            LaunchMode = launchMode;
            FallbackReason = fallbackReason ?? string.Empty;
            FallbackDetail = fallbackDetail ?? string.Empty;
        }

        public bool Launched { get; }
        public WorkerLaunchTarget Target { get; }
        public TerminalSession? DeckSession { get; }
        public ExternalTerminalLaunchResult? ExternalResult { get; }
        public string? Error { get; }
        public TerminalSessionLaunchMode LaunchMode { get; }
        public bool UsedFileDoHost => LaunchMode == TerminalSessionLaunchMode.FileDoHost;
        public string FallbackReason { get; }
        public string FallbackDetail { get; }

        public static WorkerDeckLaunchResult FromDeck(TerminalSession session)
        {
            return new WorkerDeckLaunchResult(
                true,
                WorkerLaunchTarget.SessionDeck,
                session,
                null,
                null,
                session != null && session.IsHostBacked
                    ? TerminalSessionLaunchMode.FileDoHost
                    : TerminalSessionLaunchMode.LocalConPty);
        }

        public static WorkerDeckLaunchResult FromDeck(
            TerminalSession session,
            TerminalSessionLaunchMode launchMode,
            string? fallbackReason = null,
            string? fallbackDetail = null)
        {
            return new WorkerDeckLaunchResult(
                true,
                WorkerLaunchTarget.SessionDeck,
                session,
                null,
                null,
                launchMode,
                fallbackReason,
                fallbackDetail);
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
    /// Implements the owner-approved worker launch policy (CANONR-0931 section 7) and host-first
    /// routing for agent and robot worker launches (CANONR-1459):
    /// Agent and Worker sessions try the shared FileDO session host first when enabled and ready
    /// and automatically fall back to local ConPTY with a redacted diagnostic reason on any
    /// disabled, missing, too-old, refusing, or faulting host. Shell and Build sessions always
    /// remain strictly local ConPTY.
    /// </summary>
    public sealed class WorkerDeckLaunchPolicy
    {
        private readonly TerminalSessionManager _sessionManager;
        private readonly ExternalTerminalLauncher _externalLauncher;
        private readonly Func<bool> _readHostWorkersInDeck;
        private readonly Action<bool> _writeHostWorkersInDeck;
        private readonly IFileDoSessionHostClient? _fileDoHostClient;
        private readonly FileDoHostLaunchOptions _fileDoLaunchOptions;
        private readonly Action<TerminalSession, IFileDoManagedHost, FileDoSessionRecord>? _onHostSessionStarted;
        private bool _fallbackHostInDeck = ModernUiStateStore.DefaultHostWorkersInDeck;

        public WorkerDeckLaunchPolicy(
            TerminalSessionManager sessionManager,
            ExternalTerminalLauncher? externalLauncher = null,
            Func<bool>? readHostWorkersInDeck = null,
            Action<bool>? writeHostWorkersInDeck = null,
            IFileDoSessionHostClient? fileDoHostClient = null,
            FileDoHostLaunchOptions? fileDoLaunchOptions = null,
            Action<TerminalSession, IFileDoManagedHost, FileDoSessionRecord>? onHostSessionStarted = null)
        {
            _sessionManager = sessionManager ?? throw new ArgumentNullException(nameof(sessionManager));
            _externalLauncher = externalLauncher ?? new ExternalTerminalLauncher();
            _readHostWorkersInDeck = readHostWorkersInDeck ?? (() => _fallbackHostInDeck);
            _writeHostWorkersInDeck = writeHostWorkersInDeck ?? (value => _fallbackHostInDeck = value);
            _fileDoHostClient = fileDoHostClient;
            _fileDoLaunchOptions = fileDoLaunchOptions ?? new FileDoHostLaunchOptions();
            _onHostSessionStarted = onHostSessionStarted;
        }

        public TerminalSessionManager SessionManager => _sessionManager;
        public ExternalTerminalLauncher ExternalLauncher => _externalLauncher;
        public FileDoHostLaunchOptions FileDoLaunchOptions => _fileDoLaunchOptions;

        public bool FileDoHostLaunchEnabled
        {
            get => _fileDoLaunchOptions.Enabled;
            set => _fileDoLaunchOptions.Enabled = value;
        }

        public bool HostWorkersInDeck => _readHostWorkersInDeck();

        public WorkerLaunchTarget DefaultTarget =>
            HostWorkersInDeck ? WorkerLaunchTarget.SessionDeck : WorkerLaunchTarget.ExternalTerminal;

        public event EventHandler<bool>? HostWorkersInDeckChanged;
        public event EventHandler<WorkerDeckLaunchResult>? WorkerLaunched;
        public event EventHandler<TerminalSessionLaunchFallbackEventArgs>? HostLaunchFallback;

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

        public TerminalSessionLaunchResult LaunchSession(TerminalSessionStartRequest request)
        {
            if (request == null)
            {
                throw new ArgumentNullException(nameof(request));
            }

            if (SynchronizationContext.Current != null)
            {
                return Task.Run(() => LaunchSessionAsync(request, CancellationToken.None))
                    .GetAwaiter()
                    .GetResult();
            }

            return LaunchSessionAsync(request, CancellationToken.None)
                .ConfigureAwait(false)
                .GetAwaiter()
                .GetResult();
        }

        public async Task<TerminalSessionLaunchResult> LaunchSessionAsync(
            TerminalSessionStartRequest request,
            CancellationToken cancellationToken = default)
        {
            if (request == null)
            {
                throw new ArgumentNullException(nameof(request));
            }

            // Ordinary shells and build scripts stay strictly local ConPTY in PQShell.
            if (request.SessionType == TerminalSessionType.Shell
                || request.SessionType == TerminalSessionType.Build
                || request.HostFactory != null
                || request.IsHostBacked)
            {
                TerminalSession local = _sessionManager.CreateAndStartSession(request);
                return new TerminalSessionLaunchResult(
                    local,
                    local.IsHostBacked ? TerminalSessionLaunchMode.FileDoHost : TerminalSessionLaunchMode.LocalConPty,
                    local.Metadata.HostSessionId,
                    local.Metadata.Profile);
            }

            string profile = ResolveHostProfile(request);
            string sender = ResolveHostSender(request);
            string? prompt = ResolveHostPrompt(request);
            string[] secrets = CollectEnvironmentSecrets(request.EnvironmentVariables);

            if (!_fileDoLaunchOptions.Enabled)
            {
                return LaunchLocalFallback(
                    request,
                    profile,
                    "host-launch-disabled",
                    "FileDO session host launch is disabled");
            }

            if (_fileDoHostClient == null)
            {
                return LaunchLocalFallback(
                    request,
                    profile,
                    "host-client-unavailable",
                    "FileDO session host client is not configured");
            }

            FileDoSessionReadinessResult ready;
            try
            {
                ready = await _fileDoHostClient
                    .ProbeReadinessAsync(profile, _fileDoLaunchOptions.SettingsPath, cancellationToken)
                    .ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex)
            {
                return LaunchLocalFallback(
                    request,
                    profile,
                    "host-exception",
                    FileDoSessionHostClient.RedactSecrets(ex.Message, secrets));
            }

            if (!ready.Ok)
            {
                string reason = string.IsNullOrWhiteSpace(ready.Reason) ? "host-unavailable" : ready.Reason.Trim();
                string detail = FileDoSessionHostClient.RedactSecrets(ready.Error, secrets);
                return LaunchLocalFallback(request, profile, reason, detail);
            }

            var hostStartReq = new FileDoSessionStartRequest
            {
                Profile = profile,
                WorkingDirectory = string.IsNullOrWhiteSpace(request.WorkingDirectory) ? null : request.WorkingDirectory,
                Prompt = string.IsNullOrEmpty(prompt) ? null : prompt,
                Title = string.IsNullOrWhiteSpace(request.Title) ? null : request.Title,
                Model = string.IsNullOrWhiteSpace(request.Model) ? null : request.Model.Trim(),
                EnvironmentVariables = request.EnvironmentVariables,
                Sender = sender
            };

            FileDoSessionStartResult started;
            try
            {
                started = await _fileDoHostClient
                    .StartSessionAsync(hostStartReq, cancellationToken)
                    .ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex)
            {
                return LaunchLocalFallback(
                    request,
                    profile,
                    "host-exception",
                    FileDoSessionHostClient.RedactSecrets(ex.Message, secrets));
            }

            FileDoSessionRecord? record = started.Session;
            if (!started.Ok || record == null || string.IsNullOrWhiteSpace(record.Id))
            {
                string reason = string.IsNullOrWhiteSpace(started.Reason) ? "host-start-failed" : started.Reason.Trim();
                string detail = FileDoSessionHostClient.RedactSecrets(started.Error, secrets);
                return LaunchLocalFallback(request, profile, reason, detail);
            }

            string hostId = record.Id.Trim();
            string sessionId = ChooseHostSessionId(hostId);
            string resolvedProfile = !string.IsNullOrWhiteSpace(record.Profile) ? record.Profile.Trim() : profile;
            string resolvedModel = !string.IsNullOrWhiteSpace(record.Model)
                ? record.Model.Trim()
                : (request.Model ?? string.Empty).Trim();
            string resolvedStartedBy = !string.IsNullOrWhiteSpace(record.StartedBy) ? record.StartedBy.Trim() : sender;

            var hostOptions = new FileDoSessionHostOptions
            {
                ExistingSessionId = hostId,
                ExistingSession = record,
                InitialOutputOffset = 0,
                PollInterval = _fileDoLaunchOptions.PollInterval,
                OutputReadMaxBytes = _fileDoLaunchOptions.OutputReadMaxBytes,
                EnableBackgroundPolling = _fileDoLaunchOptions.EnableHostBackgroundPolling,
                DefaultSender = sender,
                DefaultStopGrace = _fileDoLaunchOptions.DefaultStopGrace
            };
            var host = new FileDoSessionHost(_fileDoHostClient, hostOptions);

            var hostSessionReq = new TerminalSessionStartRequest
            {
                SessionId = sessionId,
                ProjectKey = request.ProjectKey ?? string.Empty,
                SessionType = request.SessionType,
                Title = request.Title ?? string.Empty,
                WorkingDirectory = request.WorkingDirectory ?? string.Empty,
                Command = request.Command ?? string.Empty,
                Columns = request.Columns,
                Rows = request.Rows,
                EnvironmentVariables = request.EnvironmentVariables,
                EnableUtf8Environment = request.EnableUtf8Environment,
                MirrorReplayBufferBytes = request.MirrorReplayBufferBytes,
                HostFactory = () => host,
                IsHostBacked = true,
                HostSessionId = hostId,
                Profile = resolvedProfile,
                Model = resolvedModel,
                LogPath = record.LogPath ?? string.Empty,
                StartedBy = resolvedStartedBy,
                Prompt = request.Prompt
            };

            TerminalSession session;
            try
            {
                session = _sessionManager.CreateAndStartSession(hostSessionReq);
            }
            catch
            {
                host.Dispose();
                throw;
            }

            _onHostSessionStarted?.Invoke(session, host, record);
            return new TerminalSessionLaunchResult(
                session,
                TerminalSessionLaunchMode.FileDoHost,
                hostId,
                resolvedProfile);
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
                        EnableUtf8Environment = true,
                        Profile = (request.Profile ?? string.Empty).Trim(),
                        Model = (request.Model ?? string.Empty).Trim(),
                        Prompt = request.Prompt
                    };
                    TerminalSessionLaunchResult launched = LaunchSession(startReq);
                    result = WorkerDeckLaunchResult.FromDeck(
                        launched.Session,
                        launched.LaunchMode,
                        launched.FallbackReason,
                        launched.FallbackDetail);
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

        private TerminalSessionLaunchResult LaunchLocalFallback(
            TerminalSessionStartRequest request,
            string profile,
            string reason,
            string detail)
        {
            var args = new TerminalSessionLaunchFallbackEventArgs(
                request.SessionType,
                request.ProjectKey ?? string.Empty,
                request.Title ?? string.Empty,
                profile,
                reason,
                detail,
                DateTimeOffset.UtcNow);

            try
            {
                _fileDoLaunchOptions.FallbackLogger?.Invoke(args.FormatLogLine());
            }
            catch
            {
                // Logging must never block local ConPTY fallback.
            }

            try
            {
                HostLaunchFallback?.Invoke(this, args);
            }
            catch
            {
                // Event subscribers must never block local ConPTY fallback.
            }

            var localReq = new TerminalSessionStartRequest
            {
                SessionId = request.SessionId,
                ProjectKey = request.ProjectKey ?? string.Empty,
                SessionType = request.SessionType,
                Title = request.Title ?? string.Empty,
                WorkingDirectory = request.WorkingDirectory ?? string.Empty,
                Command = request.Command ?? string.Empty,
                Columns = request.Columns,
                Rows = request.Rows,
                EnvironmentVariables = request.EnvironmentVariables,
                EnableUtf8Environment = request.EnableUtf8Environment,
                MirrorReplayBufferBytes = request.MirrorReplayBufferBytes,
                HostFactory = null,
                IsHostBacked = false,
                HostSessionId = string.Empty,
                Profile = string.Empty,
                Model = request.Model ?? string.Empty,
                LogPath = string.Empty,
                StartedBy = string.Empty,
                Prompt = request.Prompt
            };

            TerminalSession session = _sessionManager.CreateAndStartSession(localReq);
            return new TerminalSessionLaunchResult(
                session,
                TerminalSessionLaunchMode.LocalConPtyFallback,
                hostSessionId: string.Empty,
                profile: profile,
                fallbackReason: reason,
                fallbackDetail: detail);
        }

        private string ResolveHostProfile(TerminalSessionStartRequest request)
        {
            if (!string.IsNullOrWhiteSpace(request.Profile))
            {
                return request.Profile.Trim();
            }

            string? resolved = _fileDoLaunchOptions.ProfileResolver?.Invoke(request);
            if (!string.IsNullOrWhiteSpace(resolved))
            {
                return resolved.Trim();
            }

            string? remoteRuntime = TryGetEnvValue(request.EnvironmentVariables, "SZA_REMOTE_RUNTIME");
            if (!string.IsNullOrWhiteSpace(remoteRuntime))
            {
                return remoteRuntime.Trim();
            }

            return request.SessionType == TerminalSessionType.Worker
                ? (string.IsNullOrWhiteSpace(_fileDoLaunchOptions.DefaultWorkerProfile) ? "single-pass-robot" : _fileDoLaunchOptions.DefaultWorkerProfile.Trim())
                : (string.IsNullOrWhiteSpace(_fileDoLaunchOptions.DefaultAgentProfile) ? "claude" : _fileDoLaunchOptions.DefaultAgentProfile.Trim());
        }

        private string ResolveHostSender(TerminalSessionStartRequest request)
        {
            if (!string.IsNullOrWhiteSpace(request.StartedBy))
            {
                return request.StartedBy.Trim();
            }

            return request.SessionType == TerminalSessionType.Worker
                ? (string.IsNullOrWhiteSpace(_fileDoLaunchOptions.DefaultWorkerSender) ? "pq-pqshell" : _fileDoLaunchOptions.DefaultWorkerSender.Trim())
                : (string.IsNullOrWhiteSpace(_fileDoLaunchOptions.DefaultSender) ? "pqshell" : _fileDoLaunchOptions.DefaultSender.Trim());
        }

        private static string? ResolveHostPrompt(TerminalSessionStartRequest request)
        {
            if (!string.IsNullOrEmpty(request.Prompt))
            {
                return request.Prompt;
            }

            string[] keys =
            {
                "SZA_REMOTE_INITIAL_PROMPT",
                "SZA_REMOTE_PROMPT",
                "SZA_RELEASE_GO_PROMPT",
                "SZA_HEALTH_DRAFT_PROMPT"
            };
            for (int i = 0; i < keys.Length; i++)
            {
                string? val = TryGetEnvValue(request.EnvironmentVariables, keys[i]);
                if (!string.IsNullOrEmpty(val))
                {
                    return val;
                }
            }

            return string.IsNullOrEmpty(request.Command) ? null : request.Command;
        }

        private static string? TryGetEnvValue(IReadOnlyDictionary<string, string>? env, string name)
        {
            if (env == null || string.IsNullOrWhiteSpace(name))
            {
                return null;
            }

            if (env.TryGetValue(name, out string? exact))
            {
                return exact;
            }

            foreach (KeyValuePair<string, string> pair in env)
            {
                if (string.Equals(pair.Key, name, StringComparison.OrdinalIgnoreCase))
                {
                    return pair.Value;
                }
            }

            return null;
        }

        private static string[] CollectEnvironmentSecrets(IReadOnlyDictionary<string, string>? env)
        {
            if (env == null || env.Count == 0)
            {
                return Array.Empty<string>();
            }

            var secrets = new List<string>();
            foreach (KeyValuePair<string, string> pair in env)
            {
                string key = pair.Key ?? string.Empty;
                string val = pair.Value ?? string.Empty;
                if (val.Length >= 4
                    && !key.StartsWith("SZA_", StringComparison.OrdinalIgnoreCase)
                    && !string.Equals(key, "TEMP", StringComparison.OrdinalIgnoreCase)
                    && !string.Equals(key, "TMP", StringComparison.OrdinalIgnoreCase)
                    && !string.Equals(key, "HOME", StringComparison.OrdinalIgnoreCase)
                    && !string.Equals(key, "USERPROFILE", StringComparison.OrdinalIgnoreCase)
                    && !string.Equals(key, "TERM", StringComparison.OrdinalIgnoreCase)
                    && !string.Equals(key, "LANG", StringComparison.OrdinalIgnoreCase))
                {
                    secrets.Add(val);
                }
            }

            return secrets.Count == 0 ? Array.Empty<string>() : secrets.ToArray();
        }

        private string ChooseHostSessionId(string hostId)
        {
            if (!_sessionManager.TryGetSession(hostId, out _))
            {
                return hostId;
            }
            return $"filedo:{hostId}";
        }
    }
}
