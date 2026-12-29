#nullable enable
// CANONR-1075: pure-.NET adapter wiring PQShell.Modern RemoteBridge session, waiting-state,
// skill, and script preset hooks to TerminalSessionManager, TerminalMirrorStreamAdapter, and
// RemoteStreamHub without WPF, direct sockets, or process starts (invariant 11).
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.Terminal;

namespace PQShell.Modern.RemoteBridge
{
    public sealed class RemoteSkillParameterSchema
    {
        public string Name { get; set; } = "";
        public string Label { get; set; } = "";
        public string Kind { get; set; } = "string";
        public bool Required { get; set; }
        public string Default { get; set; } = "";
        public List<string> Options { get; set; } = new List<string>();
        public string Description { get; set; } = "";
    }

    public sealed class RemoteDiscoveredSkill
    {
        public string Id { get; set; } = "";
        public string Name { get; set; } = "";
        public string DisplayName { get; set; } = "";
        public string Description { get; set; } = "";
        public string Category { get; set; } = "Skill";
        public string Project { get; set; } = "";
        public bool RequiresDoubleConfirmation { get; set; }
        public bool RequiresPcConfirm { get; set; }
        public bool IsOneWayRelease { get; set; }
        public List<RemoteSkillParameterSchema> Parameters { get; set; } = new List<RemoteSkillParameterSchema>();
    }

    public sealed class RemoteDiscoveredScriptPreset
    {
        public string Id { get; set; } = "";
        public string Preset { get; set; } = "";
        public string Name { get; set; } = "";
        public string DisplayName { get; set; } = "";
        public string Description { get; set; } = "";
        public string Category { get; set; } = "Script Preset";
        public string Project { get; set; } = "";

        [JsonIgnore]
        public string Command { get; set; } = "";

        public bool RequiresDoubleConfirmation { get; set; }
        public bool RequiresPcConfirm { get; set; } = true;
        public bool IsOneWayRelease { get; set; }
        public List<RemoteSkillParameterSchema> Parameters { get; set; } = new List<RemoteSkillParameterSchema>();
    }

    public sealed class SessionSkillRemoteHookOptions
    {
        public string? PortfolioRoot { get; set; }
        public string? PqScriptPath { get; set; }
        public IReadOnlyList<string>? SkillsRoots { get; set; }
        public IReadOnlyList<RemoteDiscoveredScriptPreset>? CustomScriptPresets { get; set; }
        public IReadOnlyCollection<string>? ExtraHighImpactSkills { get; set; }
        public Func<string, string?>? RepoRootResolver { get; set; }
        public bool AllowRawShellRemote { get; set; } = false;
        public TimeSpan GracefulStopTimeout { get; set; } = TimeSpan.FromSeconds(3);
        public Func<DateTimeOffset>? Clock { get; set; }
        public Func<TerminalSessionStartRequest, CancellationToken, Task<TerminalSession>>? SessionLauncherAsync { get; set; }
    }

    public sealed class SessionSkillRemoteHookAdapter : IDisposable
    {
        public const int MaxLaunchPromptChars = 16384;
        public const int MaxParamValueChars = 512;

        private sealed class TrackedRunnerSession
        {
            public string RunId = "";
            public string KindPrefix = "skill";
            public string TargetId = "";
            public string ProjectKey = "";
            public string SessionId = "";
        }

        private static readonly Regex ForbiddenReleaseToken = new Regex(
            @"(^|[\s:/._-])(release|publish|tag|push|upload|winget|msstore|google-play|deploy|setup)($|[\s:/._-])",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

        private static readonly Regex SafeIdPattern = new Regex(
            @"^[a-zA-Z0-9][a-zA-Z0-9:/._-]{0,63}$",
            RegexOptions.CultureInvariant);

        private static readonly Regex SafeSuitePattern = new Regex(
            @"^[a-zA-Z0-9._-]{1,64}$",
            RegexOptions.CultureInvariant);

        private static readonly HashSet<string> SafePackageScriptKeys = new HashSet<string>(
            new[] { "test", "lint", "check", "typecheck", "build" },
            StringComparer.OrdinalIgnoreCase);

        private static readonly HashSet<string> ShellInterpreterNames = new HashSet<string>(
            new[]
            {
                "pwsh", "pwsh.exe", "powershell", "powershell.exe",
                "cmd", "cmd.exe", "bash", "sh", "zsh", "wsl", "wsl.exe",
                "shell", "raw-shell", "exec", "eval", "run-shell",
            },
            StringComparer.OrdinalIgnoreCase);

        private static readonly Dictionary<string, string> EmptyArgs =
            new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        private static readonly string[] BuiltInSafeSkills = new[]
        {
            "spec-to-audit",
            "spec-all",
            "spec-draft",
            "spec-quiz",
            "spec-next",
            "scen",
            "consolidate",
            "portfolio-queue",
            "contract-sync",
            "site-audit",
            "agent-cost",
            "device-lease",
            "android-device",
            "windows-stage",
            "app-commands",
        };

        private readonly object _gate = new object();
        private readonly TerminalSessionManager _sessionManager;
        private readonly TerminalMirrorStreamAdapter _terminalMirror;
        private readonly RemoteStreamHub? _streamHub;
        private readonly IPortfolioDataService? _dataService;
        private readonly SessionSkillRemoteHookOptions _options;
        private readonly Func<DateTimeOffset> _clock;
        private readonly HashSet<string> _extraHighImpactSkills;
        private readonly HashSet<string> _discoveredHighImpactSkills =
            new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, TrackedRunnerSession> _trackedRuns =
            new Dictionary<string, TrackedRunnerSession>(StringComparer.Ordinal);
        private readonly Dictionary<string, TerminalSession> _metadataTrackedSessions =
            new Dictionary<string, TerminalSession>(StringComparer.Ordinal);
        private int _disposed;

        public SessionSkillRemoteHookAdapter(
            TerminalSessionManager sessionManager,
            TerminalMirrorStreamAdapter terminalMirror,
            RemoteStreamHub? streamHub = null,
            IPortfolioDataService? dataService = null,
            SessionSkillRemoteHookOptions? options = null)
        {
            _sessionManager = sessionManager ?? throw new ArgumentNullException(nameof(sessionManager));
            _terminalMirror = terminalMirror ?? throw new ArgumentNullException(nameof(terminalMirror));
            _streamHub = streamHub;
            _dataService = dataService;
            _options = options ?? new SessionSkillRemoteHookOptions();
            _clock = _options.Clock ?? (() => DateTimeOffset.UtcNow);
            _extraHighImpactSkills = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (_options.ExtraHighImpactSkills != null)
            {
                foreach (string name in _options.ExtraHighImpactSkills)
                {
                    if (!string.IsNullOrWhiteSpace(name))
                    {
                        _extraHighImpactSkills.Add(name.Trim());
                    }
                }
            }

            IReadOnlyList<TerminalSession> existing = _sessionManager.GetAllSessions();
            for (int i = 0; i < existing.Count; i++)
            {
                TrackSessionMetadata(existing[i]);
            }

            _sessionManager.SessionAdded += OnSessionAdded;
            _sessionManager.SessionRemoved += OnSessionRemoved;
            _sessionManager.SessionStateChanged += OnSessionStateChanged;
        }

        public async Task<RemoteHookExecutionResult> LaunchSessionAsync(
            string projectKey,
            IReadOnlyDictionary<string, string> args,
            CancellationToken ct = default)
        {
            string project = (projectKey ?? "").Trim();
            if (!IsValidIdentifierToken(project))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-project");
            }

            string rawRuntime = GetArg(args, "runtime");
            if (!TryNormalizeRuntime(rawRuntime, out string runtime))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-runtime");
            }

            string ticket = GetArg(args, "ticket");
            if (ticket.Length > 0 && (!IsValidSafeValueToken(ticket) || ContainsShellMetacharacter(ticket)))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-ticket");
            }

            string preset = GetArg(args, "preset");
            if (preset.Length > 0)
            {
                if (!SafeIdPattern.IsMatch(preset) || ContainsShellMetacharacter(preset))
                {
                    return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-preset");
                }
                if (ForbiddenReleaseToken.IsMatch(preset))
                {
                    return RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "one-way-release-forbidden");
                }
            }

            string prompt = args != null && TryGetArgRaw(args, "prompt", out string rawPrompt)
                ? rawPrompt
                : "";
            if (prompt.Length > MaxLaunchPromptChars)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "prompt-too-long");
            }

            string workDir = await ResolveWorkingDirectoryAsync(project, ct).ConfigureAwait(false);
            var env = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                ["SZA_REMOTE_PROJECT"] = project,
                ["SZA_REMOTE_RUNTIME"] = runtime,
            };
            if (ticket.Length > 0)
            {
                env["SZA_REMOTE_TICKET"] = ticket;
                env["SZA_TICKET_TARGET"] = project + ":" + ticket;
            }
            if (preset.Length > 0)
            {
                env["SZA_REMOTE_PRESET"] = preset;
            }
            if (prompt.Length > 0)
            {
                env["SZA_REMOTE_PROMPT"] = prompt;
                env["SZA_REMOTE_INITIAL_PROMPT"] = prompt;
            }

            TerminalSessionType sessionType = string.Equals(runtime, "single-pass-robot", StringComparison.Ordinal)
                ? TerminalSessionType.Worker
                : TerminalSessionType.Agent;

            string title = BuildSessionTitle(runtime, project, ticket, preset);
            string command = BuildRuntimeLaunchCommand(runtime, ticket);

            TerminalSession session;
            try
            {
                var startReq = new TerminalSessionStartRequest
                {
                    ProjectKey = project,
                    SessionType = sessionType,
                    Title = title,
                    WorkingDirectory = workDir,
                    Command = command,
                    EnvironmentVariables = env,
                    EnableUtf8Environment = true,
                    Profile = runtime,
                    Prompt = prompt,
                    StartedBy = sessionType == TerminalSessionType.Worker ? "pq-remote" : "remote",
                };
                session = _options.SessionLauncherAsync != null
                    ? await _options.SessionLauncherAsync(startReq, ct).ConfigureAwait(false)
                    : _sessionManager.CreateAndStartSession(startReq);
            }
            catch (Exception ex)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.Failed, RemoteRedactor.RedactText(ex.Message));
            }

            _terminalMirror.UpdateSessionMetadata(
                session.SessionId,
                ticketId: ticket,
                runtime: runtime,
                preset: preset,
                waiting: false);

            TerminalSessionSnapshot snap = session.GetSnapshot();
            var payload = new
            {
                id = session.SessionId,
                sessionId = session.SessionId,
                project = snap.Metadata.ProjectKey,
                ticket,
                runtime,
                preset,
                title = snap.Metadata.Title,
                sessionType = snap.Metadata.SessionType.ToString().ToLowerInvariant(),
                state = snap.State.ToString().ToLowerInvariant(),
                waiting = false,
                hostBacked = session.IsHostBacked,
                hostSessionId = session.Metadata.HostSessionId,
                latestSequence = snap.LatestSequence,
                updatedAtUtc = snap.SnapshotAtUtc,
            };
            return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        public async Task<RemoteHookExecutionResult> SendSessionInputAsync(
            string sessionId,
            string text,
            string key,
            IReadOnlyDictionary<string, string> args,
            CancellationToken ct = default)
        {
            _ = args;
            string id = (sessionId ?? "").Trim();
            if (id.Length == 0)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "missing-arg-session");
            }

            if (!TryResolveSession(id, out TerminalSession? session) || session == null)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.Busy, "target-missing");
            }

            if (!session.IsAlive)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "session-not-running");
            }

            string normalizedKey = "";
            string vtSequence = "";
            if (!string.IsNullOrWhiteSpace(key))
            {
                if (!RemoteSessionLabPolicy.TryNormalizeSessionKey(key, out normalizedKey) ||
                    !RemoteSessionLabPolicy.TryTranslateSessionKeyToVt(normalizedKey, out vtSequence))
                {
                    return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-session-key");
                }
            }

            string safeText = text ?? "";
            if (safeText.Length == 0 && vtSequence.Length == 0)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "input-required");
            }

            if (session.IsHostBacked && session.ManagedHost is IExternalControllableTerminalHost)
            {
                int hostBytes = 0;
                if (safeText.Length > 0)
                {
                    ExternalHostMessageDeliveryResult? delivery = await session
                        .SendHostMessageAsync(safeText, "remote", ct)
                        .ConfigureAwait(false);
                    if (delivery == null || !delivery.Ok)
                    {
                        string failReason = !string.IsNullOrWhiteSpace(delivery?.Reason)
                            ? delivery!.Reason
                            : "delivery-failed";
                        return RemoteHookExecutionResult.Refuse(RemoteOutcome.Failed, failReason);
                    }

                    hostBytes += Encoding.UTF8.GetByteCount(safeText);
                    if (string.Equals(vtSequence, "\u0003", StringComparison.Ordinal))
                    {
                        _ = await session.InterruptHostAsync("remote", ct).ConfigureAwait(false);
                        hostBytes += 1;
                    }

                    var hostMsgPayload = new
                    {
                        sent = true,
                        session = session.SessionId,
                        hostBacked = true,
                        hostSessionId = session.Metadata.HostSessionId,
                        key = normalizedKey,
                        hasText = true,
                        bytes = hostBytes,
                        deliveryMode = delivery.DeliveryMode,
                        state = delivery.SessionState,
                        reason = delivery.Reason,
                    };
                    return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(hostMsgPayload, RemoteJson.Options));
                }

                if (string.Equals(vtSequence, "\u0003", StringComparison.Ordinal))
                {
                    ExternalHostInterruptResult? intRes = await session
                        .InterruptHostAsync("remote", ct)
                        .ConfigureAwait(false);
                    if (intRes == null || !intRes.Ok)
                    {
                        string failReason = !string.IsNullOrWhiteSpace(intRes?.Reason)
                            ? intRes!.Reason
                            : "interrupt-failed";
                        return RemoteHookExecutionResult.Refuse(RemoteOutcome.Failed, failReason);
                    }

                    var hostIntPayload = new
                    {
                        sent = true,
                        session = session.SessionId,
                        hostBacked = true,
                        hostSessionId = session.Metadata.HostSessionId,
                        key = normalizedKey,
                        hasText = false,
                        bytes = 1,
                        supported = intRes.Supported,
                        state = intRes.SessionState,
                    };
                    return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(hostIntPayload, RemoteJson.Options));
                }

                session.WriteInput(vtSequence, "remote");
                var hostKeyPayload = new
                {
                    sent = true,
                    session = session.SessionId,
                    hostBacked = true,
                    hostSessionId = session.Metadata.HostSessionId,
                    key = normalizedKey,
                    hasText = false,
                    bytes = Encoding.UTF8.GetByteCount(vtSequence),
                };
                return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(hostKeyPayload, RemoteJson.Options));
            }

            int totalBytes = 0;
            if (safeText.Length > 0)
            {
                session.WriteInput(safeText, "remote");
                totalBytes += Encoding.UTF8.GetByteCount(safeText);
            }
            if (vtSequence.Length > 0)
            {
                session.WriteInput(vtSequence, "remote");
                totalBytes += Encoding.UTF8.GetByteCount(vtSequence);
            }

            var payload = new
            {
                sent = true,
                session = session.SessionId,
                key = normalizedKey,
                hasText = safeText.Length > 0,
                bytes = totalBytes,
            };
            return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        public async Task<RemoteHookExecutionResult> StopSessionAsync(
            string sessionId,
            string mode,
            IReadOnlyDictionary<string, string> args,
            CancellationToken ct = default)
        {
            _ = args;
            string id = (sessionId ?? "").Trim();
            if (id.Length == 0 ||
                string.Equals(id, "*", StringComparison.Ordinal) ||
                string.Equals(id, "all", StringComparison.OrdinalIgnoreCase))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-session-id");
            }

            if (!RemoteSessionLabPolicy.TryNormalizeStopMode(mode, out string normalizedMode))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-stop-mode");
            }

            if (!TryResolveSession(id, out TerminalSession? session) || session == null)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.Busy, "target-missing");
            }

            if (string.Equals(normalizedMode, "interrupt", StringComparison.Ordinal))
            {
                if (session.IsHostBacked && session.ManagedHost is IExternalControllableTerminalHost)
                {
                    if (!session.IsAlive)
                    {
                        var deadIntPayload = new
                        {
                            stopped = false,
                            session = session.SessionId,
                            hostBacked = true,
                            hostSessionId = session.Metadata.HostSessionId,
                            mode = "interrupt",
                            signal = "host-interrupt",
                            state = session.State.ToString().ToLowerInvariant(),
                        };
                        return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(deadIntPayload, RemoteJson.Options));
                    }

                    ExternalHostInterruptResult? intRes = await session
                        .InterruptHostAsync("remote", ct)
                        .ConfigureAwait(false);
                    if (intRes == null || !intRes.Ok)
                    {
                        string failReason = !string.IsNullOrWhiteSpace(intRes?.Reason)
                            ? intRes!.Reason
                            : "interrupt-failed";
                        return RemoteHookExecutionResult.Refuse(RemoteOutcome.Failed, failReason);
                    }

                    var hostIntPayload = new
                    {
                        stopped = true,
                        session = session.SessionId,
                        hostBacked = true,
                        hostSessionId = session.Metadata.HostSessionId,
                        mode = "interrupt",
                        signal = "host-interrupt",
                        supported = intRes.Supported,
                        state = intRes.SessionState,
                    };
                    return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(hostIntPayload, RemoteJson.Options));
                }

                if (session.IsAlive)
                {
                    session.WriteInput("\u0003", "remote");
                }
                var interruptPayload = new
                {
                    stopped = true,
                    session = session.SessionId,
                    mode = "interrupt",
                    signal = "ctrl-c",
                    state = session.State.ToString().ToLowerInvariant(),
                };
                return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(interruptPayload, RemoteJson.Options));
            }

            TimeSpan timeout = _options.GracefulStopTimeout > TimeSpan.Zero
                ? _options.GracefulStopTimeout
                : TimeSpan.FromSeconds(3);
            bool stoppedGracefully = await session
                .StopGracefullyAsync(timeout, forceOnTimeout: false, cancellationToken: ct)
                .ConfigureAwait(false);

            if (stoppedGracefully || !session.IsAlive)
            {
                _terminalMirror.UpdateSessionMetadata(session.SessionId, waiting: false);
            }

            var gracefulPayload = new
            {
                stopped = stoppedGracefully,
                session = session.SessionId,
                hostBacked = session.IsHostBacked,
                hostSessionId = session.Metadata.HostSessionId,
                mode = "graceful",
                state = session.State.ToString().ToLowerInvariant(),
                exitCode = session.ExitCode,
            };
            return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(gracefulPayload, RemoteJson.Options));
        }

        public bool MirrorWaitingState(
            string sessionId,
            bool isWaiting,
            string? reason = null,
            string? state = null,
            int? exitCode = null)
        {
            if (Volatile.Read(ref _disposed) != 0 || string.IsNullOrWhiteSpace(sessionId))
            {
                return false;
            }

            string trimmedId = sessionId.Trim();
            TrackedTerminalSessionSummary? current = null;
            IReadOnlyList<TrackedTerminalSessionSummary> tracked = _terminalMirror.GetTrackedSessions();
            for (int i = 0; i < tracked.Count; i++)
            {
                if (string.Equals(tracked[i].SessionId, trimmedId, StringComparison.Ordinal))
                {
                    current = tracked[i];
                    break;
                }
            }

            bool updated = _terminalMirror.UpdateSessionMetadata(
                trimmedId,
                waiting: isWaiting,
                state: state,
                exitCode: exitCode);
            if (!updated)
            {
                return false;
            }

            if (_streamHub != null)
            {
                string rawReason = (reason ?? "").Trim();
                string wireReason;
                if (isWaiting)
                {
                    wireReason = rawReason.IndexOf("waiting", StringComparison.OrdinalIgnoreCase) >= 0
                        ? rawReason
                        : (rawReason.Length > 0 ? "waiting-for-input: " + rawReason : "waiting-for-input");
                }
                else
                {
                    wireReason = rawReason.IndexOf("resumed", StringComparison.OrdinalIgnoreCase) >= 0
                        ? rawReason
                        : (rawReason.Length > 0 ? "output-resumed: " + rawReason : "output-resumed");
                }

                string stateText = !string.IsNullOrWhiteSpace(state)
                    ? state.Trim().ToLowerInvariant()
                    : (current != null && current.State.Length > 0 ? current.State : "running");
                var payload = new
                {
                    sessionId = trimmedId,
                    sequence = current != null ? current.LatestSequence : 0L,
                    previousState = current != null && current.State.Length > 0 ? current.State : stateText,
                    state = stateText,
                    waiting = isWaiting,
                    exitCode = exitCode ?? current?.ExitCode,
                    reason = wireReason,
                };
                _streamHub.Publish(
                    RemoteStreamTopics.Terminal,
                    "terminal.state",
                    JsonSerializer.Serialize(payload, RemoteJson.Options),
                    current?.ProjectKey ?? "",
                    trimmedId);
            }

            return true;
        }

        public async Task<RemoteHookExecutionResult> ListSkillsAsync(
            string projectKey,
            CancellationToken ct = default)
        {
            string project = (projectKey ?? "").Trim();
            if (project.Length > 0 && !IsValidIdentifierToken(project))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-project");
            }

            string workDir = project.Length > 0
                ? await ResolveWorkingDirectoryAsync(project, ct).ConfigureAwait(false)
                : (_options.PortfolioRoot ?? "");
            List<RemoteDiscoveredSkill> skills = DiscoverSkills(project, workDir);

            var payload = new
            {
                project,
                allowRawShellRemote = _options.AllowRawShellRemote,
                count = skills.Count,
                skills,
            };
            return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        public async Task<RemoteHookExecutionResult> ListScriptsAsync(
            string projectKey,
            CancellationToken ct = default)
        {
            string project = (projectKey ?? "").Trim();
            if (project.Length > 0 && !IsValidIdentifierToken(project))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-project");
            }

            string workDir = project.Length > 0
                ? await ResolveWorkingDirectoryAsync(project, ct).ConfigureAwait(false)
                : (_options.PortfolioRoot ?? "");
            List<RemoteDiscoveredScriptPreset> scripts = DiscoverScripts(project, workDir);

            var payload = new
            {
                project,
                allowRawShellRemote = _options.AllowRawShellRemote,
                count = scripts.Count,
                scripts,
            };
            return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        public bool RequiresDoubleConfirmation(string skillName, IReadOnlyDictionary<string, string> args)
        {
            if (RemoteSessionLabPolicy.IsHighImpactSkillName(skillName, args))
            {
                return true;
            }
            string trimmed = (skillName ?? "").Trim();
            if (trimmed.Length == 0)
            {
                return false;
            }
            lock (_gate)
            {
                if (_extraHighImpactSkills.Contains(trimmed) || _discoveredHighImpactSkills.Contains(trimmed))
                {
                    return true;
                }
            }
            return false;
        }

        public async Task<RemoteHookExecutionResult> RunSkillAsync(
            string skillName,
            IReadOnlyDictionary<string, string> args,
            RemoteDoubleConfirmation? doubleConfirmation,
            CancellationToken ct = default)
        {
            string skillId = (skillName ?? "").Trim();
            if (skillId.Length == 0)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "missing-arg-skill");
            }

            if (HasForbiddenReleaseToken(skillId, args))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "one-way-release-forbidden");
            }

            var effectiveArgs = CloneArgsWithKey(args, "skill", skillId);
            if (!_options.AllowRawShellRemote &&
                RemoteSessionLabPolicy.IsRawShellSkillRequest(effectiveArgs, out string rawReason))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, rawReason);
            }

            string project = GetArg(effectiveArgs, "project");
            if (project.Length > 0 && !IsValidIdentifierToken(project))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-project");
            }

            string workDir = project.Length > 0
                ? await ResolveWorkingDirectoryAsync(project, ct).ConfigureAwait(false)
                : (_options.PortfolioRoot ?? "");
            List<RemoteDiscoveredSkill> discovered = DiscoverSkills(project, workDir);
            RemoteDiscoveredSkill? target = discovered.FirstOrDefault(
                s => string.Equals(s.Id, skillId, StringComparison.OrdinalIgnoreCase));

            if (!_options.AllowRawShellRemote && target == null)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "target-not-in-discovered-catalog");
            }

            if (!TryParseAndValidateParams(
                GetArg(effectiveArgs, "params"),
                target?.Parameters,
                _options.AllowRawShellRemote,
                out Dictionary<string, string> validatedParams,
                out RemoteHookExecutionResult? paramError))
            {
                return paramError!;
            }

            bool requiresDoubleConfirm = (target != null && target.RequiresDoubleConfirmation) ||
                RequiresDoubleConfirmation(skillId, effectiveArgs);
            if (requiresDoubleConfirm)
            {
                var verifyEnv = new RemoteCommandEnvelope
                {
                    Verb = RemoteCommandCatalog.SkillRunVerb,
                    Args = effectiveArgs,
                    IssuedAtUtc = _clock(),
                    DoubleConfirmation = doubleConfirmation,
                };
                if (!RemotePermissionEvaluator.IsDoubleConfirmationVerifiedForTarget(
                    verifyEnv,
                    "skill",
                    "double-confirmation-wrong-skill",
                    out string proofReason))
                {
                    return RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, proofReason);
                }
            }

            string runId = "run-" + Guid.NewGuid().ToString("N").Substring(0, 12);
            string resolvedSkillId = target != null ? target.Id : skillId;
            string resolvedProject = project.Length > 0 ? project : "portfolio";
            string ticketParam = validatedParams.TryGetValue("ticket", out string? tVal) ? tVal : "";
            string paramsJson = validatedParams.Count > 0
                ? JsonSerializer.Serialize(validatedParams, RemoteJson.Options)
                : "";

            string suggestedCommand = ticketParam.Length > 0
                ? "/sza:" + resolvedSkillId + " " + ticketParam
                : "/sza:" + resolvedSkillId;
            string openMessage = "Opened console for skill " + resolvedSkillId +
                " (agent not started; run " + suggestedCommand + " manually).";

            var env = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                ["SZA_REMOTE_RUN_ID"] = runId,
                ["SZA_REMOTE_SKILL"] = resolvedSkillId,
                ["SZA_REMOTE_PROJECT"] = resolvedProject,
                ["SZA_REMOTE_SKILL_COMMAND"] = suggestedCommand,
            };
            if (paramsJson.Length > 0)
            {
                env["SZA_REMOTE_PARAMS_JSON"] = paramsJson;
            }
            if (ticketParam.Length > 0)
            {
                env["SZA_REMOTE_TICKET"] = ticketParam;
            }

            string command = BuildSkillConsoleCommand();
            TerminalSession session;
            try
            {
                session = _sessionManager.CreateAndStartSession(new TerminalSessionStartRequest
                {
                    ProjectKey = resolvedProject,
                    SessionType = TerminalSessionType.Shell,
                    Title = "Skill console - " + resolvedSkillId,
                    WorkingDirectory = workDir,
                    Command = command,
                    EnvironmentVariables = env,
                    EnableUtf8Environment = true,
                });
            }
            catch (Exception ex)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.Failed, RemoteRedactor.RedactText(ex.Message));
            }

            _terminalMirror.UpdateSessionMetadata(
                session.SessionId,
                ticketId: ticketParam,
                runtime: "console",
                preset: resolvedSkillId,
                waiting: false);

            RegisterAndPublishRunStart(runId, "skill", resolvedSkillId, resolvedProject, session.SessionId, suggestedCommand, openMessage);

            var payload = new
            {
                runId,
                id = runId,
                skill = resolvedSkillId,
                sessionId = session.SessionId,
                project = resolvedProject,
                status = "console-opened",
                agentStarted = false,
                executionMode = "console-only",
                suggestedCommand,
                message = openMessage,
            };
            return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        public async Task<RemoteHookExecutionResult> RunScriptPresetAsync(
            string presetName,
            IReadOnlyDictionary<string, string> args,
            CancellationToken ct = default)
        {
            string presetId = (presetName ?? "").Trim();
            if (presetId.Length == 0)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "missing-arg-preset");
            }

            if (HasForbiddenReleaseToken(presetId, args))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "one-way-release-forbidden");
            }

            var effectiveArgs = CloneArgsWithKey(args, "preset", presetId);
            if (!_options.AllowRawShellRemote &&
                RemoteSessionLabPolicy.IsRawShellSkillRequest(effectiveArgs, out string rawReason))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, rawReason);
            }

            string project = GetArg(effectiveArgs, "project");
            if (project.Length > 0 && !IsValidIdentifierToken(project))
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-project");
            }

            string workDir = project.Length > 0
                ? await ResolveWorkingDirectoryAsync(project, ct).ConfigureAwait(false)
                : (_options.PortfolioRoot ?? "");
            List<RemoteDiscoveredScriptPreset> scripts = DiscoverScripts(project, workDir);
            RemoteDiscoveredScriptPreset? target = scripts.FirstOrDefault(
                s => string.Equals(s.Id, presetId, StringComparison.OrdinalIgnoreCase) ||
                     string.Equals(s.Preset, presetId, StringComparison.OrdinalIgnoreCase));

            if (target == null)
            {
                return RemoteHookExecutionResult.Refuse(
                    RemoteOutcome.Refused,
                    _options.AllowRawShellRemote ? "preset-not-found" : "target-not-in-discovered-catalog");
            }

            if (!TryParseAndValidateParams(
                GetArg(effectiveArgs, "params"),
                target.Parameters,
                _options.AllowRawShellRemote,
                out Dictionary<string, string> validatedParams,
                out RemoteHookExecutionResult? paramError))
            {
                return paramError!;
            }

            bool requiresDoubleConfirm = target.RequiresDoubleConfirmation ||
                RemoteSessionLabPolicy.IsHighImpactSkillName(target.Id, effectiveArgs);
            if (requiresDoubleConfirm)
            {
                string first = GetArg(effectiveArgs, "confirm-first");
                string second = GetArg(effectiveArgs, "confirm-second");
                if (first.Length == 0 || second.Length == 0 || string.Equals(first, second, StringComparison.Ordinal))
                {
                    return RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "double-confirmation-required");
                }
            }

            string command = target.Command;
            if (string.Equals(target.Id, "check-fast-suite", StringComparison.OrdinalIgnoreCase) &&
                validatedParams.TryGetValue("suite", out string? suiteVal) &&
                suiteVal.Length > 0)
            {
                if (!SafeSuitePattern.IsMatch(suiteVal))
                {
                    return RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-suite-name");
                }
                command = command + " -Suite " + suiteVal;
            }

            string runId = "run-" + Guid.NewGuid().ToString("N").Substring(0, 12);
            string resolvedProject = project.Length > 0 ? project : "portfolio";
            string paramsJson = validatedParams.Count > 0
                ? JsonSerializer.Serialize(validatedParams, RemoteJson.Options)
                : "";

            var env = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                ["SZA_REMOTE_RUN_ID"] = runId,
                ["SZA_REMOTE_PRESET"] = target.Id,
                ["SZA_REMOTE_PROJECT"] = resolvedProject,
            };
            if (paramsJson.Length > 0)
            {
                env["SZA_REMOTE_PARAMS_JSON"] = paramsJson;
            }

            TerminalSession session;
            try
            {
                session = _sessionManager.CreateAndStartSession(new TerminalSessionStartRequest
                {
                    ProjectKey = resolvedProject,
                    SessionType = TerminalSessionType.Build,
                    Title = "Script - " + target.DisplayName,
                    WorkingDirectory = workDir,
                    Command = command,
                    EnvironmentVariables = env,
                    EnableUtf8Environment = true,
                });
            }
            catch (Exception ex)
            {
                return RemoteHookExecutionResult.Refuse(RemoteOutcome.Failed, RemoteRedactor.RedactText(ex.Message));
            }

            _terminalMirror.UpdateSessionMetadata(
                session.SessionId,
                runtime: "script",
                preset: target.Id,
                waiting: false);

            RegisterAndPublishRunStart(runId, "script", target.Id, resolvedProject, session.SessionId);

            var payload = new
            {
                runId,
                id = runId,
                preset = target.Id,
                sessionId = session.SessionId,
                project = resolvedProject,
                status = "running",
                message = "Started script " + target.DisplayName + ".",
            };
            return RemoteHookExecutionResult.Ok(JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0)
            {
                return;
            }
            _sessionManager.SessionAdded -= OnSessionAdded;
            _sessionManager.SessionRemoved -= OnSessionRemoved;
            _sessionManager.SessionStateChanged -= OnSessionStateChanged;

            List<TerminalSession> trackedSessions;
            lock (_gate)
            {
                _trackedRuns.Clear();
                trackedSessions = new List<TerminalSession>(_metadataTrackedSessions.Values);
                _metadataTrackedSessions.Clear();
            }

            for (int i = 0; i < trackedSessions.Count; i++)
            {
                trackedSessions[i].MetadataChanged -= OnTrackedSessionMetadataChanged;
            }
        }

        private bool TryResolveSession(string id, out TerminalSession? session)
        {
            if (_sessionManager.TryGetSession(id, out session) && session != null)
            {
                return true;
            }

            return _sessionManager.TryGetSessionByHostId(id, out session) && session != null;
        }

        private void TrackSessionMetadata(TerminalSession session)
        {
            if (session == null)
            {
                return;
            }

            bool added = false;
            lock (_gate)
            {
                if (Volatile.Read(ref _disposed) == 0 && !_metadataTrackedSessions.ContainsKey(session.SessionId))
                {
                    _metadataTrackedSessions[session.SessionId] = session;
                    added = true;
                }
            }

            if (added)
            {
                session.MetadataChanged += OnTrackedSessionMetadataChanged;
                PushSessionMetadataToMirror(session.Metadata);
            }
        }

        private void OnSessionAdded(object? sender, TerminalSession session)
        {
            TrackSessionMetadata(session);
        }

        private void OnSessionRemoved(object? sender, string sessionId)
        {
            TerminalSession? removed = null;
            lock (_gate)
            {
                if (_metadataTrackedSessions.TryGetValue(sessionId, out removed))
                {
                    _metadataTrackedSessions.Remove(sessionId);
                }
            }

            if (removed != null)
            {
                removed.MetadataChanged -= OnTrackedSessionMetadataChanged;
            }
        }

        private void OnTrackedSessionMetadataChanged(object? sender, TerminalSessionMetadata metadata)
        {
            if (Volatile.Read(ref _disposed) != 0 || metadata == null)
            {
                return;
            }

            PushSessionMetadataToMirror(metadata);
        }

        private void PushSessionMetadataToMirror(TerminalSessionMetadata metadata)
        {
            _ = _terminalMirror.UpdateSessionMetadata(
                metadata.SessionId,
                hostBacked: metadata.IsHostBacked,
                hostSessionId: metadata.HostSessionId,
                profile: metadata.Profile,
                model: metadata.Model,
                startedBy: metadata.StartedBy,
                title: metadata.Title);
        }

        private void RegisterAndPublishRunStart(
            string runId,
            string kindPrefix,
            string targetId,
            string projectKey,
            string sessionId,
            string? suggestedCommand = null,
            string? statusMessage = null)
        {
            var record = new TrackedRunnerSession
            {
                RunId = runId,
                KindPrefix = kindPrefix,
                TargetId = targetId,
                ProjectKey = projectKey,
                SessionId = sessionId,
            };
            lock (_gate)
            {
                _trackedRuns[sessionId] = record;
            }

            if (_streamHub != null)
            {
                string resolvedSuggested = string.IsNullOrEmpty(suggestedCommand) ? "/sza:" + targetId : suggestedCommand;
                string resolvedSkillMessage = string.IsNullOrEmpty(statusMessage)
                    ? "Opened console for skill " + targetId + " (agent not started; run " + resolvedSuggested + " manually)."
                    : statusMessage;
                object startPayload = string.Equals(kindPrefix, "skill", StringComparison.Ordinal)
                    ? new
                    {
                        runId,
                        id = runId,
                        skill = targetId,
                        sessionId,
                        project = projectKey,
                        status = "console-opened",
                        agentStarted = false,
                        executionMode = "console-only",
                        suggestedCommand = resolvedSuggested,
                        message = resolvedSkillMessage,
                    }
                    : (object)new
                    {
                        runId,
                        id = runId,
                        preset = targetId,
                        sessionId,
                        project = projectKey,
                        status = "running",
                        message = "Started script " + targetId + ".",
                    };
                _streamHub.Publish(
                    RemoteStreamTopics.Terminal,
                    kindPrefix + ".started",
                    JsonSerializer.Serialize(startPayload, RemoteJson.Options),
                    projectKey,
                    runId);
            }
        }

        private void OnSessionStateChanged(object? sender, TerminalMirrorStateEvent e)
        {
            if (Volatile.Read(ref _disposed) != 0 || e == null)
            {
                return;
            }

            bool isTerminal = e.CurrentState == TerminalSessionState.Exited ||
                              e.CurrentState == TerminalSessionState.Failed ||
                              e.CurrentState == TerminalSessionState.Terminated;
            if (!isTerminal)
            {
                return;
            }

            TrackedRunnerSession? tracked;
            lock (_gate)
            {
                if (!_trackedRuns.TryGetValue(e.SessionId, out tracked))
                {
                    return;
                }
                _trackedRuns.Remove(e.SessionId);
            }

            if (_streamHub == null || tracked == null)
            {
                return;
            }

            bool ok = e.CurrentState == TerminalSessionState.Exited && (!e.ExitCode.HasValue || e.ExitCode.Value == 0);
            bool isSkill = string.Equals(tracked.KindPrefix, "skill", StringComparison.Ordinal);
            string eventType = tracked.KindPrefix + (ok ? ".completed" : ".failed");
            string status = ok ? "completed" : "failed";
            string message = ok
                ? (isSkill
                    ? "Console for skill " + tracked.TargetId + " closed cleanly."
                    : tracked.TargetId + " finished cleanly.")
                : (isSkill
                    ? "Console for skill " + tracked.TargetId + " ended with state " + e.CurrentState.ToString().ToLowerInvariant() +
                      (e.ExitCode.HasValue ? " (exit " + e.ExitCode.Value.ToString(CultureInfo.InvariantCulture) + ")." : ".")
                    : tracked.TargetId + " ended with state " + e.CurrentState.ToString().ToLowerInvariant() +
                      (e.ExitCode.HasValue ? " (exit " + e.ExitCode.Value.ToString(CultureInfo.InvariantCulture) + ")." : "."));

            var payload = new
            {
                runId = tracked.RunId,
                id = tracked.RunId,
                sessionId = tracked.SessionId,
                project = tracked.ProjectKey,
                status,
                exitCode = e.ExitCode,
                message,
            };
            _streamHub.Publish(
                RemoteStreamTopics.Terminal,
                eventType,
                JsonSerializer.Serialize(payload, RemoteJson.Options),
                tracked.ProjectKey,
                tracked.RunId);
        }

        private List<RemoteDiscoveredSkill> DiscoverSkills(string projectKey, string workDir)
        {
            var found = new Dictionary<string, RemoteDiscoveredSkill>(StringComparer.OrdinalIgnoreCase);
            var roots = new List<string>();
            bool explicitRoots = _options.SkillsRoots != null;

            if (_options.SkillsRoots != null)
            {
                foreach (string r in _options.SkillsRoots)
                {
                    if (!string.IsNullOrWhiteSpace(r))
                    {
                        roots.Add(r.Trim());
                    }
                }
            }
            else
            {
                string? canonSkills = ResolveCanonSkillsRoot();
                if (!string.IsNullOrEmpty(canonSkills))
                {
                    roots.Add(canonSkills!);
                }
            }

            if (!string.IsNullOrWhiteSpace(workDir))
            {
                string projectSkills = Path.Combine(workDir, ".claude", "skills");
                if (Directory.Exists(projectSkills))
                {
                    roots.Add(projectSkills);
                }
            }

            foreach (string root in roots)
            {
                if (!Directory.Exists(root))
                {
                    continue;
                }
                string[] subDirs;
                try
                {
                    subDirs = PqFileEngineBridge.ListDirectories(root);
                }
                catch (IOException)
                {
                    continue;
                }
                catch (UnauthorizedAccessException)
                {
                    continue;
                }

                Array.Sort(subDirs, StringComparer.OrdinalIgnoreCase);
                foreach (string subDir in subDirs)
                {
                    string skillMd = Path.Combine(subDir, "SKILL.md");
                    if (!File.Exists(skillMd))
                    {
                        continue;
                    }
                    string dirName = Path.GetFileName(subDir) ?? "";
                    string rawText;
                    try
                    {
                        rawText = RemoteFileIo.ReadAllTextShared(skillMd);
                    }
                    catch (IOException)
                    {
                        continue;
                    }
                    catch (UnauthorizedAccessException)
                    {
                        continue;
                    }

                    ParseSkillFrontmatter(rawText, dirName, out string skillId, out string description);
                    TryAddDiscoveredSkill(found, skillId, description, projectKey);
                }
            }

            if (found.Count == 0 && !explicitRoots)
            {
                foreach (string builtIn in BuiltInSafeSkills)
                {
                    TryAddDiscoveredSkill(found, builtIn, "Pre-approved workflow skill.", projectKey);
                }
            }

            lock (_gate)
            {
                foreach (RemoteDiscoveredSkill skill in found.Values)
                {
                    if (skill.RequiresDoubleConfirmation)
                    {
                        _discoveredHighImpactSkills.Add(skill.Id);
                    }
                }
            }

            return found.Values
                .OrderBy(s => s.Id, StringComparer.OrdinalIgnoreCase)
                .ToList();
        }

        private void TryAddDiscoveredSkill(
            Dictionary<string, RemoteDiscoveredSkill> found,
            string skillId,
            string description,
            string projectKey)
        {
            string id = (skillId ?? "").Trim();
            if (id.Length == 0 || !SafeIdPattern.IsMatch(id))
            {
                return;
            }
            if (ShellInterpreterNames.Contains(id) || ForbiddenReleaseToken.IsMatch(id))
            {
                return;
            }
            if (found.ContainsKey(id))
            {
                return;
            }

            bool highImpact = RemoteSessionLabPolicy.IsHighImpactSkillName(id, null);
            if (!highImpact)
            {
                lock (_gate)
                {
                    highImpact = _extraHighImpactSkills.Contains(id);
                }
            }

            found[id] = new RemoteDiscoveredSkill
            {
                Id = id,
                Name = id,
                DisplayName = FormatDisplayTitle(id),
                Description = description ?? "",
                Category = highImpact ? "High-Impact Skill" : "Safe Skill",
                Project = projectKey,
                RequiresDoubleConfirmation = highImpact,
                RequiresPcConfirm = false,
                IsOneWayRelease = false,
                Parameters = BuildSkillParameters(id, projectKey),
            };
        }

        private List<RemoteDiscoveredScriptPreset> DiscoverScripts(string projectKey, string workDir)
        {
            var found = new Dictionary<string, RemoteDiscoveredScriptPreset>(StringComparer.OrdinalIgnoreCase);

            if (!string.IsNullOrWhiteSpace(workDir) && Directory.Exists(workDir))
            {
                TryAddFileScript(found, projectKey, workDir, Path.Combine("tools", "check-rules.ps1"),
                    "check-rules", "Check rules", "Validate canon text, skill frontmatter, and budgets.",
                    "pwsh -NoProfile -File tools/check-rules.ps1", null);
                TryAddFileScript(found, projectKey, workDir, Path.Combine("tools", "docs", "check-documents.py"),
                    "check-documents", "Check documents", "Validate documentation corpora and links.",
                    "python tools/docs/check-documents.py", null);
                TryAddFileScript(found, projectKey, workDir, Path.Combine("tools", "harness", "assert-portable.ps1"),
                    "check-portable", "Check portability", "Verify shipped harness scripts carry no product literals.",
                    "pwsh -NoProfile -File tools/harness/assert-portable.ps1", null);
                TryAddFileScript(found, projectKey, workDir, Path.Combine("tools", "check-contracts.ps1"),
                    "check-contracts", "Check contracts", "Validate shared contracts catalog.",
                    "pwsh -NoProfile -File tools/check-contracts.ps1", null);
                TryAddFileScript(found, projectKey, workDir, Path.Combine("tools", "check-compliance.ps1"),
                    "check-compliance", "Check compliance", "Run repository compliance checks.",
                    "pwsh -NoProfile -File tools/check-compliance.ps1", null);
                TryAddFileScript(found, projectKey, workDir, Path.Combine("tools", "harness", "spec_catalog", "validate.ps1"),
                    "validate-catalog", "Validate catalog", "Validate the ticket ledger and specs.",
                    "pwsh -NoProfile -File tools/harness/spec_catalog/validate.ps1", null);
                TryAddFileScript(found, projectKey, workDir, Path.Combine("tools", "tests", "run-tier.ps1"),
                    "check-fast-suite", "Run fast suite", "Run a fast check suite from tools/tests/tiers.json.",
                    "pwsh -NoProfile -File tools/tests/run-tier.ps1",
                    new List<RemoteSkillParameterSchema>
                    {
                        new RemoteSkillParameterSchema
                        {
                            Name = "suite",
                            Label = "Suite",
                            Kind = "string",
                            Required = false,
                            Default = "",
                            Description = "Fast suite name from tools/tests/tiers.json",
                        },
                    });
                TryAddFileScript(found, projectKey, workDir, "build.ps1",
                    "build-project", "Build project", "Run the local project build script.",
                    "pwsh -NoProfile -File build.ps1", null);
                TryAddFileScript(found, projectKey, workDir, "gradlew.bat",
                    "gradle-test", "Gradle test", "Run Gradle unit tests locally.",
                    ".\\gradlew.bat test", null);
                TryAddFileScript(found, projectKey, workDir, "gradlew.bat",
                    "gradle-check", "Gradle check", "Run Gradle checks locally.",
                    ".\\gradlew.bat check", null);

                DiscoverPackageJsonScripts(found, projectKey, workDir);
            }

            if (_options.CustomScriptPresets != null)
            {
                foreach (RemoteDiscoveredScriptPreset custom in _options.CustomScriptPresets)
                {
                    if (custom == null)
                    {
                        continue;
                    }
                    string id = (string.IsNullOrWhiteSpace(custom.Id) ? custom.Preset : custom.Id).Trim();
                    if (id.Length == 0 || !SafeIdPattern.IsMatch(id) || ShellInterpreterNames.Contains(id))
                    {
                        continue;
                    }
                    if (ForbiddenReleaseToken.IsMatch(id) || ForbiddenReleaseToken.IsMatch(custom.Command ?? ""))
                    {
                        continue;
                    }
                    if (string.IsNullOrWhiteSpace(custom.Command))
                    {
                        continue;
                    }
                    bool highImpact = custom.RequiresDoubleConfirmation || RemoteSessionLabPolicy.IsHighImpactSkillName(id, null);
                    found[id] = new RemoteDiscoveredScriptPreset
                    {
                        Id = id,
                        Preset = id,
                        Name = string.IsNullOrWhiteSpace(custom.Name) ? id : custom.Name.Trim(),
                        DisplayName = string.IsNullOrWhiteSpace(custom.DisplayName) ? FormatDisplayTitle(id) : custom.DisplayName.Trim(),
                        Description = custom.Description ?? "",
                        Category = string.IsNullOrWhiteSpace(custom.Category) ? "Script Preset" : custom.Category.Trim(),
                        Project = string.IsNullOrWhiteSpace(custom.Project) ? projectKey : custom.Project.Trim(),
                        Command = custom.Command,
                        RequiresDoubleConfirmation = highImpact,
                        RequiresPcConfirm = true,
                        IsOneWayRelease = false,
                        Parameters = custom.Parameters != null
                            ? new List<RemoteSkillParameterSchema>(custom.Parameters)
                            : new List<RemoteSkillParameterSchema>(),
                    };
                }
            }

            return found.Values
                .OrderBy(s => s.Id, StringComparer.OrdinalIgnoreCase)
                .ToList();
        }

        private static void TryAddFileScript(
            Dictionary<string, RemoteDiscoveredScriptPreset> found,
            string projectKey,
            string workDir,
            string relativePath,
            string id,
            string displayName,
            string description,
            string command,
            List<RemoteSkillParameterSchema>? parameters)
        {
            if (found.ContainsKey(id))
            {
                return;
            }
            if (ForbiddenReleaseToken.IsMatch(id) || ForbiddenReleaseToken.IsMatch(relativePath))
            {
                return;
            }
            string fullPath = Path.Combine(workDir, relativePath);
            if (!File.Exists(fullPath))
            {
                return;
            }
            found[id] = new RemoteDiscoveredScriptPreset
            {
                Id = id,
                Preset = id,
                Name = id,
                DisplayName = displayName,
                Description = description,
                Category = "Script Preset",
                Project = projectKey,
                Command = command,
                RequiresDoubleConfirmation = RemoteSessionLabPolicy.IsHighImpactSkillName(id, null),
                RequiresPcConfirm = true,
                IsOneWayRelease = false,
                Parameters = parameters ?? new List<RemoteSkillParameterSchema>(),
            };
        }

        private static void DiscoverPackageJsonScripts(
            Dictionary<string, RemoteDiscoveredScriptPreset> found,
            string projectKey,
            string workDir)
        {
            string packageJsonPath = Path.Combine(workDir, "package.json");
            if (!File.Exists(packageJsonPath))
            {
                return;
            }

            try
            {
                string raw = RemoteFileIo.ReadAllTextShared(packageJsonPath);
                using JsonDocument doc = JsonDocument.Parse(raw);
                if (!doc.RootElement.TryGetProperty("scripts", out JsonElement scriptsEl) ||
                    scriptsEl.ValueKind != JsonValueKind.Object)
                {
                    return;
                }
                foreach (JsonProperty prop in scriptsEl.EnumerateObject())
                {
                    string key = (prop.Name ?? "").Trim();
                    string cmdVal = prop.Value.ValueKind == JsonValueKind.String ? (prop.Value.GetString() ?? "") : "";
                    if (!SafePackageScriptKeys.Contains(key))
                    {
                        continue;
                    }
                    if (ForbiddenReleaseToken.IsMatch(key) || ForbiddenReleaseToken.IsMatch(cmdVal))
                    {
                        continue;
                    }
                    string presetId = "npm-" + key.ToLowerInvariant();
                    if (found.ContainsKey(presetId) || !SafeIdPattern.IsMatch(presetId))
                    {
                        continue;
                    }
                    found[presetId] = new RemoteDiscoveredScriptPreset
                    {
                        Id = presetId,
                        Preset = presetId,
                        Name = presetId,
                        DisplayName = "npm " + key,
                        Description = "Run package script " + key + ".",
                        Category = "Script Preset",
                        Project = projectKey,
                        Command = "npm run " + key,
                        RequiresDoubleConfirmation = RemoteSessionLabPolicy.IsHighImpactSkillName(key, null),
                        RequiresPcConfirm = true,
                        IsOneWayRelease = false,
                        Parameters = new List<RemoteSkillParameterSchema>(),
                    };
                }
            }
            catch (JsonException)
            {
            }
            catch (IOException)
            {
            }
            catch (UnauthorizedAccessException)
            {
            }
        }

        private async Task<string> ResolveWorkingDirectoryAsync(string projectKey, CancellationToken ct)
        {
            if (_options.RepoRootResolver != null)
            {
                string? resolved = _options.RepoRootResolver(projectKey);
                if (!string.IsNullOrWhiteSpace(resolved))
                {
                    return resolved!.Trim();
                }
            }

            if (_dataService != null)
            {
                try
                {
                    IReadOnlyList<PortfolioRepoItem> repos = await _dataService.GetRepositoriesAsync(ct).ConfigureAwait(false);
                    for (int i = 0; i < repos.Count; i++)
                    {
                        if (string.Equals(repos[i].Key, projectKey, StringComparison.OrdinalIgnoreCase) &&
                            !string.IsNullOrWhiteSpace(repos[i].Path))
                        {
                            return repos[i].Path.Trim();
                        }
                    }
                }
                catch
                {
                }
            }

            if (!string.IsNullOrWhiteSpace(_options.PortfolioRoot))
            {
                return _options.PortfolioRoot!.Trim();
            }

            return "";
        }

        private string? ResolveCanonSkillsRoot()
        {
            if (string.IsNullOrWhiteSpace(_options.PqScriptPath))
            {
                return null;
            }
            try
            {
                string? pqDir = Path.GetDirectoryName(_options.PqScriptPath);
                if (string.IsNullOrWhiteSpace(pqDir))
                {
                    return null;
                }
                string candidate = Path.GetFullPath(Path.Combine(pqDir, "..", "..", "..", "skills"));
                return Directory.Exists(candidate) ? candidate : null;
            }
            catch
            {
                return null;
            }
        }

        private static string BuildSkillConsoleCommand()
        {
            return "pwsh -NoLogo -NoProfile -NoExit -Command \"" +
                   "Write-Host ('Console opened for skill ' + $env:SZA_REMOTE_SKILL + ' (no agent started; no provider quota used).') -ForegroundColor Yellow; " +
                   "Write-Host ('Project: ' + $env:SZA_REMOTE_PROJECT) -ForegroundColor Cyan; " +
                   "if ($env:SZA_REMOTE_TICKET) { Write-Host ('Ticket: ' + $env:SZA_REMOTE_TICKET) }; " +
                   "if ($env:SZA_REMOTE_PARAMS_JSON) { Write-Host ('Params: ' + $env:SZA_REMOTE_PARAMS_JSON) }; " +
                   "Write-Host ('Run manually in an agent session: ' + $env:SZA_REMOTE_SKILL_COMMAND) -ForegroundColor Cyan" +
                   "\"";
        }

        private static string BuildRuntimeLaunchCommand(string runtime, string ticket)
        {
            if (string.Equals(runtime, "single-pass-robot", StringComparison.Ordinal))
            {
                string ticketArg = ticket.Length > 0 ? " -Ticket " + ticket : "";
                return "pwsh -NoLogo -NoProfile -Command \"Write-Host ('Single-pass robot session for ' + $env:SZA_REMOTE_PROJECT + '" +
                       ticketArg + "') -ForegroundColor Cyan\"";
            }

            return "pwsh -NoLogo -NoProfile -NoExit -Command \"Write-Host ('Remote ' + $env:SZA_REMOTE_RUNTIME + ' session for ' + $env:SZA_REMOTE_PROJECT) -ForegroundColor Cyan; if ($env:SZA_REMOTE_INITIAL_PROMPT) { Write-Host $env:SZA_REMOTE_INITIAL_PROMPT }\"";
        }

        private static string BuildSessionTitle(string runtime, string project, string ticket, string preset)
        {
            var sb = new StringBuilder();
            sb.Append(FormatDisplayTitle(runtime));
            sb.Append(" - ");
            sb.Append(project);
            if (ticket.Length > 0)
            {
                sb.Append(':');
                sb.Append(ticket);
            }
            if (preset.Length > 0)
            {
                sb.Append(" (");
                sb.Append(preset);
                sb.Append(')');
            }
            return sb.ToString();
        }

        private static List<RemoteSkillParameterSchema> BuildSkillParameters(string skillId, string projectKey)
        {
            var list = new List<RemoteSkillParameterSchema>
            {
                new RemoteSkillParameterSchema
                {
                    Name = "project",
                    Label = "Project",
                    Kind = "project",
                    Required = false,
                    Default = projectKey,
                    Description = "Registered project key.",
                },
            };

            string lower = skillId.ToLowerInvariant();
            if (lower == "spec-to-audit" || lower == "spec-all" || lower == "spec-quiz" || lower == "spec-next")
            {
                list.Add(new RemoteSkillParameterSchema
                {
                    Name = "ticket",
                    Label = "Ticket",
                    Kind = "ticket",
                    Required = false,
                    Default = "",
                    Description = "Optional ticket id.",
                });
            }
            else if (lower == "spec-draft")
            {
                list.Add(new RemoteSkillParameterSchema
                {
                    Name = "text",
                    Label = "Idea or bug",
                    Kind = "string",
                    Required = false,
                    Default = "",
                    Description = "Draft ticket text.",
                });
            }
            else if (lower == "scen")
            {
                list.Add(new RemoteSkillParameterSchema
                {
                    Name = "scenario",
                    Label = "Scenario",
                    Kind = "string",
                    Required = false,
                    Default = "",
                    Description = "Scenario description.",
                });
            }

            return list;
        }

        private static void ParseSkillFrontmatter(string content, string fallbackDirName, out string skillId, out string description)
        {
            skillId = (fallbackDirName ?? "").Trim();
            description = "";
            if (string.IsNullOrEmpty(content))
            {
                return;
            }

            string normalized = content.Replace("\r\n", "\n").Replace('\r', '\n');
            if (!normalized.StartsWith("---\n", StringComparison.Ordinal))
            {
                return;
            }
            int endIdx = normalized.IndexOf("\n---", 4, StringComparison.Ordinal);
            if (endIdx < 0)
            {
                return;
            }

            string block = normalized.Substring(4, endIdx - 4);
            string[] lines = block.Split('\n');
            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i].Trim();
                if (line.Length == 0 || line.StartsWith("#", StringComparison.Ordinal))
                {
                    continue;
                }
                int colon = line.IndexOf(':');
                if (colon <= 0)
                {
                    continue;
                }
                string key = line.Substring(0, colon).Trim();
                string val = UnquoteYamlScalar(line.Substring(colon + 1).Trim());
                if (string.Equals(key, "name", StringComparison.OrdinalIgnoreCase) && val.Length > 0)
                {
                    skillId = val;
                }
                else if (string.Equals(key, "description", StringComparison.OrdinalIgnoreCase) && val.Length > 0)
                {
                    description = val;
                }
            }
        }

        private static string UnquoteYamlScalar(string raw)
        {
            if (raw.Length >= 2)
            {
                if ((raw[0] == '\'' && raw[raw.Length - 1] == '\'') ||
                    (raw[0] == '"' && raw[raw.Length - 1] == '"'))
                {
                    return raw.Substring(1, raw.Length - 2).Trim();
                }
            }
            return raw;
        }

        private static bool TryParseAndValidateParams(
            string rawJson,
            IReadOnlyList<RemoteSkillParameterSchema>? schemas,
            bool allowRawShell,
            out Dictionary<string, string> values,
            out RemoteHookExecutionResult? error)
        {
            values = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            error = null;

            if (!string.IsNullOrWhiteSpace(rawJson))
            {
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(rawJson);
                    if (doc.RootElement.ValueKind != JsonValueKind.Object)
                    {
                        error = RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-params");
                        return false;
                    }
                    foreach (JsonProperty prop in doc.RootElement.EnumerateObject())
                    {
                        string key = (prop.Name ?? "").Trim();
                        string val = prop.Value.ValueKind == JsonValueKind.String
                            ? (prop.Value.GetString() ?? "")
                            : prop.Value.GetRawText();
                        if (val.Length > MaxParamValueChars)
                        {
                            error = RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "param-too-long");
                            return false;
                        }
                        if (ForbiddenReleaseToken.IsMatch(val))
                        {
                            error = RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "one-way-release-forbidden");
                            return false;
                        }
                        if (!allowRawShell && ContainsShellMetacharacter(val))
                        {
                            error = RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "raw-shell-forbidden");
                            return false;
                        }
                        values[key] = val.Trim();
                    }
                }
                catch (JsonException)
                {
                    error = RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-params");
                    return false;
                }
            }

            if (schemas != null)
            {
                for (int i = 0; i < schemas.Count; i++)
                {
                    RemoteSkillParameterSchema schema = schemas[i];
                    values.TryGetValue(schema.Name, out string? rawVal);
                    string val = (rawVal ?? "").Trim();
                    if (schema.Required && val.Length == 0)
                    {
                        error = RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "missing-param-" + schema.Name);
                        return false;
                    }
                    if (val.Length == 0)
                    {
                        continue;
                    }
                    if (string.Equals(schema.Kind, "enum", StringComparison.OrdinalIgnoreCase) &&
                        schema.Options.Count > 0 &&
                        !schema.Options.Any(o => string.Equals(o, val, StringComparison.OrdinalIgnoreCase)))
                    {
                        error = RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-param-" + schema.Name);
                        return false;
                    }
                    if (string.Equals(schema.Kind, "boolean", StringComparison.OrdinalIgnoreCase) &&
                        !string.Equals(val, "true", StringComparison.OrdinalIgnoreCase) &&
                        !string.Equals(val, "false", StringComparison.OrdinalIgnoreCase))
                    {
                        error = RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-param-" + schema.Name);
                        return false;
                    }
                    if (string.Equals(schema.Kind, "integer", StringComparison.OrdinalIgnoreCase) &&
                        !long.TryParse(val, NumberStyles.Integer, CultureInfo.InvariantCulture, out _))
                    {
                        error = RemoteHookExecutionResult.Refuse(RemoteOutcome.BadArgument, "invalid-param-" + schema.Name);
                        return false;
                    }
                }
            }

            return true;
        }

        private static bool HasForbiddenReleaseToken(string targetId, IReadOnlyDictionary<string, string>? args)
        {
            if (ForbiddenReleaseToken.IsMatch(targetId ?? ""))
            {
                return true;
            }
            if (args == null)
            {
                return false;
            }
            foreach (KeyValuePair<string, string> pair in args)
            {
                string key = (pair.Key ?? "").Trim();
                if (string.Equals(key, "confirm-first", StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(key, "confirm-second", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                if (ForbiddenReleaseToken.IsMatch(pair.Value ?? ""))
                {
                    return true;
                }
            }
            return false;
        }

        private static bool TryNormalizeRuntime(string raw, out string normalized)
        {
            string value = (raw ?? "").Trim().ToLowerInvariant();
            if (value.Length == 0 || string.Equals(value, "claude", StringComparison.Ordinal))
            {
                normalized = "claude";
                return true;
            }
            switch (value)
            {
                case "codex":
                    normalized = "codex";
                    return true;
                case "gemini":
                    normalized = "gemini";
                    return true;
                case "antigravity":
                case "agy":
                    normalized = "antigravity";
                    return true;
                case "single-pass-robot":
                case "single_pass_robot":
                case "robot":
                    normalized = "single-pass-robot";
                    return true;
                default:
                    normalized = "";
                    return false;
            }
        }

        private static bool IsValidIdentifierToken(string value)
        {
            if (string.IsNullOrWhiteSpace(value))
            {
                return false;
            }
            if (string.Equals(value, "*", StringComparison.Ordinal) ||
                string.Equals(value, "all", StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }
            return IsValidSafeValueToken(value);
        }

        private static bool IsValidSafeValueToken(string value)
        {
            if (value.Contains("..", StringComparison.Ordinal) ||
                value.Contains('/', StringComparison.Ordinal) ||
                value.Contains('\\', StringComparison.Ordinal))
            {
                return false;
            }
            for (int i = 0; i < value.Length; i++)
            {
                if (char.IsControl(value[i]))
                {
                    return false;
                }
            }
            return true;
        }

        private static bool ContainsShellMetacharacter(string value)
        {
            if (string.IsNullOrEmpty(value))
            {
                return false;
            }
            if (value.Contains("$(", StringComparison.Ordinal))
            {
                return true;
            }
            for (int i = 0; i < value.Length; i++)
            {
                char c = value[i];
                if (c == ';' || c == '|' || c == '&' || c == '`' || c == '\r' || c == '\n' || c == '>' || c == '<')
                {
                    return true;
                }
            }
            return false;
        }

        private static Dictionary<string, string> CloneArgsWithKey(
            IReadOnlyDictionary<string, string>? args,
            string key,
            string value)
        {
            var copy = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (args != null)
            {
                foreach (KeyValuePair<string, string> pair in args)
                {
                    copy[pair.Key ?? ""] = pair.Value ?? "";
                }
            }
            copy[key] = value;
            return copy;
        }

        private static string GetArg(IReadOnlyDictionary<string, string>? args, string name)
        {
            return args != null && TryGetArgRaw(args, name, out string raw)
                ? raw.Trim()
                : "";
        }

        private static bool TryGetArgRaw(IReadOnlyDictionary<string, string> args, string name, out string value)
        {
            if (args.TryGetValue(name, out string? direct))
            {
                value = direct ?? "";
                return true;
            }
            foreach (KeyValuePair<string, string> pair in args)
            {
                if (string.Equals(pair.Key, name, StringComparison.OrdinalIgnoreCase))
                {
                    value = pair.Value ?? "";
                    return true;
                }
            }
            value = "";
            return false;
        }

        private static string FormatDisplayTitle(string id)
        {
            if (string.IsNullOrWhiteSpace(id))
            {
                return "";
            }
            string[] parts = id.Split(new[] { '-', '_', '/' }, StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < parts.Length; i++)
            {
                string p = parts[i];
                if (p.Length > 0)
                {
                    parts[i] = char.ToUpperInvariant(p[0]) + (p.Length > 1 ? p.Substring(1) : "");
                }
            }
            return string.Join(" ", parts);
        }
    }
}
