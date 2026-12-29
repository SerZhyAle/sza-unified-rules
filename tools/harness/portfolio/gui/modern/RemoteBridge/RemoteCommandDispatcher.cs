#nullable enable
// CANONR-1021 (child 4/6 of CANONR-0943): unified command dispatcher shared by local CLI (APP-COMMANDS)
// and remote TLS requests (REMOTE-CONTROL). Enforces auth -> replay ring -> expiry -> switch/grant/double-confirm
// policy -> optional T2 Ask-on-PC consent -> post-consent re-check -> execution -> replay persist -> redacted audit log.
// Pure .NET: no sockets, no listeners, no process starts, no WPF.
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.Observatory;
using PQShell.Modern.Terminal;

namespace PQShell.Modern.RemoteBridge
{
    public sealed class RemoteHookExecutionResult
    {
        public RemoteHookExecutionResult(RemoteOutcome outcome, string reason, string? dataJson = null)
        {
            Outcome = outcome;
            Reason = reason;
            DataJson = dataJson;
        }

        public RemoteOutcome Outcome { get; }
        public string Reason { get; }
        public string? DataJson { get; }

        public static RemoteHookExecutionResult Ok(string? dataJson = null, string reason = "ok")
        {
            return new RemoteHookExecutionResult(RemoteOutcome.Done, reason, dataJson);
        }

        public static RemoteHookExecutionResult Refuse(RemoteOutcome outcome, string reason)
        {
            return new RemoteHookExecutionResult(outcome, reason, null);
        }
    }

    public interface IRemoteHighRiskHooks
    {
        Task<RemoteHookExecutionResult> ForceKillWorkerAsync(string workerId, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> LaunchSessionAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> RunBuildAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> WakeStageAsync(string stageName, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> SleepStageAsync(string stageName, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> RunScriptPresetAsync(string presetName, IReadOnlyDictionary<string, string> args, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> CaptureScreenshotAsync(string target, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> SubmitVoiceTaskAsync(string text, IReadOnlyDictionary<string, string> args, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> DecideApprovalAsync(string approvalId, string decision, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> AnswerQuizAsync(string questionId, string answer, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> DecideOwnerActionAsync(string target, string decision, IReadOnlyDictionary<string, string> args, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> DecideDeviceTestAsync(string projectKey, string ticketId, string decision, IReadOnlyDictionary<string, string> args, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> ShowReportAsync(string reportName, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> ShowPageAsync(string page, CancellationToken ct = default);
        Task<RemoteHookExecutionResult> RequestQuitAsync(CancellationToken ct = default);
    }

    public sealed class NullRemoteHighRiskHooks : IRemoteHighRiskHooks
    {
        public static readonly NullRemoteHighRiskHooks Instance = new NullRemoteHighRiskHooks();

        public Task<RemoteHookExecutionResult> ForceKillWorkerAsync(string workerId, RemoteDoubleConfirmation? doubleConfirmation, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> LaunchSessionAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> RunBuildAsync(string projectKey, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> WakeStageAsync(string stageName, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> SleepStageAsync(string stageName, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> RunScriptPresetAsync(string presetName, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> CaptureScreenshotAsync(string target, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> SubmitVoiceTaskAsync(string text, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> DecideApprovalAsync(string approvalId, string decision, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> AnswerQuizAsync(string questionId, string answer, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> DecideOwnerActionAsync(string target, string decision, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> DecideDeviceTestAsync(string projectKey, string ticketId, string decision, IReadOnlyDictionary<string, string> args, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> ShowReportAsync(string reportName, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> ShowPageAsync(string page, CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));

        public Task<RemoteHookExecutionResult> RequestQuitAsync(CancellationToken ct = default)
            => Task.FromResult(RemoteHookExecutionResult.Refuse(RemoteOutcome.Refused, "hook-not-wired"));
    }

    public sealed class RemoteDispatchOptions
    {
        public string ProductVersion { get; set; } = "1.0";
        public string CliVersion { get; set; } = "1.0";
        public Func<RemoteHealthStatus?>? HealthProvider { get; set; }
        public RemoteDriveFallbackAdapter? DriveFallback { get; set; }
        public RemoteTriageAndReaderService? TriageAndReader { get; set; }
        public IRemoteSessionLabHooks? SessionLabHooks { get; set; }
        public bool AllowRawShellRemote { get; set; } = false;
        public string? PortfolioRoot { get; set; }
        public Func<DateTimeOffset>? Clock { get; set; }
        public TimeSpan? ConsentTimeoutOverride { get; set; }
        /// <summary>CANONR-1073: build.* stream and delivered debug APK registry; null leaves build run unchanged and refuses build artifact.</summary>
        public RemoteBuildProgressTracker? BuildTracker { get; set; }
        /// <summary>Optional callback invoked after a mutating command succeeds so connected stream subscribers receive fresh deltas.</summary>
        public Func<CancellationToken, Task>? OnPortfolioMutatedAsync { get; set; }
    }

    public sealed class RemoteDispatchOutcome
    {
        public RemoteDispatchOutcome(RemoteCommandResult result, bool silentDrop = false, RemotePermissionDecision? decision = null)
        {
            Result = result;
            SilentDrop = silentDrop;
            Decision = decision;
        }

        public RemoteCommandResult Result { get; }
        public bool SilentDrop { get; }
        public RemotePermissionDecision? Decision { get; }
    }

    public sealed class RemoteCommandDispatcher
    {
        public const string OriginRemote = "remote";
        public const string OriginLocalCli = "local-cli";

        private static readonly Regex ForbiddenReleaseToken = new Regex(
            @"(^|[\s:/._-])(release|publish|tag|push|upload|winget|msstore|google-play|deploy|setup)($|[\s:/._-])",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

        private static readonly HashSet<string> ValidReportNames = new HashSet<string>(
            new[] { "daily", "open-problems", "dry-run", "daily-watch", "nightly", "releases" },
            StringComparer.OrdinalIgnoreCase);

        private static readonly HashSet<string> StructuredReportNames = new HashSet<string>(
            new[] { "daily-watch", "nightly", "releases" },
            StringComparer.OrdinalIgnoreCase);

        private static readonly HashSet<string> ValidApprovalDecisions = new HashSet<string>(
            new[] { "approve", "request-changes", "reject", "decline" },
            StringComparer.OrdinalIgnoreCase);

        private static readonly HashSet<string> ValidOwnerActionDecisions = new HashSet<string>(
            new[] { "done", "defer" },
            StringComparer.OrdinalIgnoreCase);

        private static readonly HashSet<string> ValidDeviceTestDecisions = new HashSet<string>(
            new[] { "pass", "fail" },
            StringComparer.OrdinalIgnoreCase);

        private static readonly Regex AudioSha256Pattern = new Regex("^[0-9a-fA-F]{64}$", RegexOptions.CultureInvariant);
        private static readonly Regex SafePoolTokenPattern = new Regex("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$", RegexOptions.CultureInvariant);
        private static readonly Regex CurrentReleaseMarkerPattern = new Regex(@"current-next-release\s*:\s*(\d+)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        private static readonly Regex ReleaseQueueRowIdPattern = new Regex(@"^(?<id>[A-Za-z][A-Za-z0-9-]*\d+)(?:_[^\s#]*)?\b", RegexOptions.CultureInvariant);
        private static readonly Regex ComplexityGradePattern = new Regex(@"^\s*(\d{1,3})\b", RegexOptions.CultureInvariant);
        private static readonly Regex LanguageTagPattern = new Regex("^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$", RegexOptions.CultureInvariant);
        private static readonly Regex DraftedTicketPattern = new Regex(@"(?m)^\s*drafted\s+(?<proj>[a-zA-Z0-9][a-zA-Z0-9_-]*):(?<id>[A-Za-z][A-Za-z0-9-]*\d+)\b", RegexOptions.CultureInvariant);
        private static readonly Regex FallbackTicketIdPattern = new Regex(@"\b(?:(?<proj>[a-z][a-z0-9_-]*):)?(?<id>[A-Z]{2,8}-\d{4})\b", RegexOptions.CultureInvariant);
        private static readonly HashSet<string> ValidVoiceTaskTypes = new HashSet<string>(new[] { "feature", "bug", "hotfix" }, StringComparer.OrdinalIgnoreCase);
        private static readonly HashSet<string> ValidVoiceSlugPrefixes = new HashSet<string>(new[] { "bugfix-", "hotfix-" }, StringComparer.OrdinalIgnoreCase);
        private static readonly HashSet<string> ValidQueueStopLevels = new HashSet<string>(new[] { "pass", "drain" }, StringComparer.OrdinalIgnoreCase);
        private static readonly HashSet<string> ValidQueueStopTargetKinds = new HashSet<string>(new[] { "worker", "repo", "agent", "ticket" }, StringComparer.OrdinalIgnoreCase);
        private static readonly HashSet<string> ValidQueueSections = new HashSet<string>(new[] { "all", "packages", "release-ready", "waiting" }, StringComparer.OrdinalIgnoreCase);
        private const int DefaultQueuePageLimit = 200;
        private const int MaxQueuePageLimit = 500;
        private const int MaxAudioBase64Length = ((RemoteWireFraming.MaxCommandPayloadBytes + 2) / 3) * 4;

        private const int MaxCachedVoicePackets = 512;
        private readonly object voicePacketGate = new object();
        private readonly Dictionary<string, RemoteCommandResult> completedVoicePackets = new Dictionary<string, RemoteCommandResult>(StringComparer.Ordinal);
        private readonly Queue<string> completedVoicePacketOrder = new Queue<string>();
        private readonly Dictionary<string, Task<RemoteCommandResult>> inFlightVoicePackets = new Dictionary<string, Task<RemoteCommandResult>>(StringComparer.Ordinal);
        private readonly RemoteBridgeConfigStore configStore;
        private readonly RemoteReplayRingStore replayRing;
        private readonly RemoteAuditLogStore auditLog;
        private readonly RemoteConsentQueue consentQueue;
        private readonly IPortfolioDataService? dataService;
        private readonly IWorkerObservatoryFeed? observatoryFeed;
        private readonly ITerminalSessionMirror? terminalMirror;
        private readonly IRemoteHighRiskHooks hooks;
        private readonly IRemoteSessionLabHooks sessionLabHooks;
        private readonly RemoteDispatchOptions options;
        private readonly Func<DateTimeOffset> clock;

        public RemoteCommandDispatcher(
            RemoteBridgeConfigStore configStore,
            RemoteReplayRingStore replayRing,
            RemoteAuditLogStore auditLog,
            RemoteConsentQueue consentQueue,
            IPortfolioDataService? dataService = null,
            IWorkerObservatoryFeed? observatoryFeed = null,
            ITerminalSessionMirror? terminalMirror = null,
            IRemoteHighRiskHooks? hooks = null,
            RemoteDispatchOptions? options = null,
            IRemoteSessionLabHooks? sessionLabHooks = null)
        {
            this.configStore = configStore ?? throw new ArgumentNullException(nameof(configStore));
            this.replayRing = replayRing ?? throw new ArgumentNullException(nameof(replayRing));
            this.auditLog = auditLog ?? throw new ArgumentNullException(nameof(auditLog));
            this.consentQueue = consentQueue ?? throw new ArgumentNullException(nameof(consentQueue));
            this.dataService = dataService;
            this.observatoryFeed = observatoryFeed;
            this.terminalMirror = terminalMirror;
            this.hooks = hooks ?? NullRemoteHighRiskHooks.Instance;
            this.options = options ?? new RemoteDispatchOptions();
            this.sessionLabHooks = sessionLabHooks ?? this.options.SessionLabHooks ?? NullRemoteSessionLabHooks.Instance;
            clock = this.options.Clock ?? (() => DateTimeOffset.UtcNow);
        }

        public async Task<RemoteDispatchOutcome> DispatchSignedRemoteAsync(
            RemoteSignedRequest? signedRequest,
            bool channelIsTls = true,
            CancellationToken ct = default)
        {
            RemoteBridgeConfig config = configStore.Load().Config;
            RemoteCommandEnvelope? rawEnv = signedRequest?.Envelope;
            string reqId = rawEnv?.RequestId ?? "";
            string deviceId = rawEnv?.ControllerDeviceId ?? "";
            string verb = RemoteCommandCatalog.NormalizeVerb(rawEnv?.Verb);

            if (!config.Enabled)
            {
                RemoteCommandResult offRes = RemoteCommandResult.Create(reqId, RemoteOutcome.NotPermitted, "listening-is-off");
                WriteAudit(null, rawEnv, null, offRes, OriginRemote, null);
                return new RemoteDispatchOutcome(offRes);
            }

            if (config.RequireTls && !channelIsTls)
            {
                RemoteCommandResult tlsRes = RemoteCommandResult.Create(reqId, RemoteOutcome.NotPermitted, "tls-required");
                WriteAudit(null, rawEnv, null, tlsRes, OriginRemote, null);
                return new RemoteDispatchOutcome(tlsRes);
            }

            if (rawEnv != null)
            {
                byte[] payloadBytes = JsonSerializer.SerializeToUtf8Bytes(rawEnv, RemoteJson.Options);
                if (payloadBytes.Length > RemoteWireFraming.MaxCommandPayloadBytes)
                {
                    RemoteCommandResult bigRes = RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "payload-too-large");
                    WriteAudit(null, rawEnv, null, bigRes, OriginRemote, null);
                    return new RemoteDispatchOutcome(bigRes);
                }
            }

            RemoteAuthResult auth = RemoteRequestAuthenticator.Authenticate(config, signedRequest);
            if (!auth.Authenticated || auth.Device == null || rawEnv == null)
            {
                RemoteCommandResult authRes = RemoteCommandResult.Create(reqId, auth.Outcome, auth.Reason);
                WriteAudit(null, rawEnv, null, authRes, OriginRemote, null);
                return new RemoteDispatchOutcome(authRes, auth.SilentDrop);
            }

            RemoteReplayCheck replay = replayRing.Check(auth.DeviceId, rawEnv.RequestId, rawEnv.IssuedAtUtc, rawEnv.TtlSeconds);
            if (replay.Verdict == RemoteReplayVerdict.Duplicate && replay.StoredResult != null)
            {
                var dupDecision = new RemotePermissionDecision
                {
                    Kind = RemoteDecisionKind.Allow,
                    Outcome = replay.StoredResult.Outcome,
                    Reason = "replay-duplicate",
                    Verb = verb,
                };
                RemoteAuditEntry dupEntry = auditLog.BuildEntry(auth.Device, rawEnv, dupDecision, replay.StoredResult);
                dupEntry.Reason = "replay-duplicate";
                dupEntry.Origin = OriginRemote;
                auditLog.Append(dupEntry);
                return new RemoteDispatchOutcome(replay.StoredResult, false, dupDecision);
            }

            if (replay.Verdict == RemoteReplayVerdict.Expired || replay.Verdict == RemoteReplayVerdict.FromFuture)
            {
                string expReason = replay.Verdict == RemoteReplayVerdict.FromFuture ? "request-from-future" : "request-expired";
                RemoteCommandResult expRes = RemoteCommandResult.Create(rawEnv.RequestId, RemoteOutcome.Expired, expReason);
                WriteAudit(auth.Device, rawEnv, null, expRes, OriginRemote, null);
                return new RemoteDispatchOutcome(expRes);
            }

            RemotePermissionDecision decision = RemotePermissionEvaluator.Evaluate(config, rawEnv, channelIsTls);
            if (decision.Kind == RemoteDecisionKind.Refuse)
            {
                RemoteCommandResult refuseRes = RemoteCommandResult.Create(rawEnv.RequestId, decision.Outcome, decision.Reason);
                replayRing.Record(auth.DeviceId, rawEnv.RequestId, rawEnv.IssuedAtUtc, rawEnv.TtlSeconds, refuseRes);
                WriteAudit(auth.Device, rawEnv, decision, refuseRes, OriginRemote, null);
                return new RemoteDispatchOutcome(refuseRes, false, decision);
            }

            RemoteCommandResult result = await ExecuteAuthorizedRemoteCoreAsync(rawEnv, auth.Device, decision, ct).ConfigureAwait(false);
            result = ClampResultData(result);
            if (result.Outcome != RemoteOutcome.Busy)
            {
                replayRing.Record(auth.DeviceId, rawEnv.RequestId, rawEnv.IssuedAtUtc, rawEnv.TtlSeconds, result);
            }
            WriteAudit(auth.Device, rawEnv, decision, result, OriginRemote, null);
            return new RemoteDispatchOutcome(result, false, decision);
        }

        /// <summary>
        /// Creates a handler for <see cref="RemoteBridgeServer"/> whose requests are already authenticated,
        /// replay-checked, and persisted/audited by the server.
        /// </summary>
        public Func<RemoteCommandEnvelope, EnrolledDeviceRecord, CancellationToken, Task<RemoteCommandResult>> CreateServerHandler()
        {
            return async (envelope, device, ct) =>
            {
                RemoteBridgeConfig config = configStore.Load().Config;
                RemotePermissionDecision decision = RemotePermissionEvaluator.Evaluate(config, envelope, true);
                if (decision.Kind == RemoteDecisionKind.Refuse)
                {
                    return RemoteCommandResult.Create(envelope.RequestId, decision.Outcome, decision.Reason);
                }
                RemoteCommandResult result = await ExecuteAuthorizedRemoteCoreAsync(envelope, device, decision, ct).ConfigureAwait(false);
                return ClampResultData(result);
            };
        }

        public async Task<RemoteCommandResult> DispatchLocalAsync(
            string verb,
            IDictionary<string, string>? args,
            int callerPid,
            string? requestId = null,
            CancellationToken ct = default)
        {
            string id = string.IsNullOrWhiteSpace(requestId) ? Guid.NewGuid().ToString() : requestId!;
            string normalized = RemoteCommandCatalog.NormalizeVerb(verb);
            var safeArgs = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (args != null)
            {
                foreach (KeyValuePair<string, string> pair in args)
                {
                    safeArgs[pair.Key ?? ""] = pair.Value ?? "";
                }
            }

            var envelope = new RemoteCommandEnvelope
            {
                RequestId = id,
                ControllerDeviceId = "local",
                Verb = normalized,
                Args = safeArgs,
                IssuedAtUtc = clock(),
                TtlSeconds = 60,
            };

            RemoteVerbSpec? spec = RemoteCommandCatalog.Find(normalized);
            if (spec == null)
            {
                RemoteCommandResult unk = RemoteCommandResult.Create(id, RemoteOutcome.UnknownVerb, "unknown-verb");
                WriteAudit(null, envelope, null, unk, OriginLocalCli, callerPid);
                return unk;
            }

            if (RemoteCommandCatalog.IsSetupVerb(normalized))
            {
                RemoteCommandResult setupRes = RemoteCommandResult.Create(id, RemoteOutcome.Refused, "setup-handled-by-local-cli");
                WriteAudit(null, envelope, null, setupRes, OriginLocalCli, callerPid);
                return setupRes;
            }

            RemoteCommandResult? validationError = ValidateArgsAndSafety(spec, safeArgs, isRemote: false, options.AllowRawShellRemote);
            if (validationError != null)
            {
                validationError.RequestId = id;
                WriteAudit(null, envelope, null, validationError, OriginLocalCli, callerPid);
                return validationError;
            }

            RemoteCommandResult result = await ExecuteVerbCoreAsync(spec, envelope, isRemote: false, callerDevice: null, ct).ConfigureAwait(false);
            result = ClampResultData(result);
            WriteAudit(null, envelope, null, result, OriginLocalCli, callerPid);
            return result;
        }

        private async Task<RemoteCommandResult> ExecuteAuthorizedRemoteCoreAsync(
            RemoteCommandEnvelope envelope,
            EnrolledDeviceRecord device,
            RemotePermissionDecision decision,
            CancellationToken ct)
        {
            RemoteVerbSpec? spec = RemoteCommandCatalog.Find(decision.Verb);
            if (spec == null || !spec.IsRemote)
            {
                return RemoteCommandResult.Create(envelope.RequestId, RemoteOutcome.UnknownVerb, "verb-not-remote");
            }

            Dictionary<string, string> args = NormalizeArgsDictionary(envelope.Args);
            RemoteCommandResult? validationError = ValidateArgsAndSafety(spec, args, isRemote: true, options.AllowRawShellRemote);
            if (validationError != null)
            {
                validationError.RequestId = envelope.RequestId;
                return validationError;
            }

            if (decision.NeedsPersonOnPc)
            {
                RemoteConsentResult consent = await consentQueue.RequestConsentAsync(
                    device,
                    envelope,
                    spec,
                    options.ConsentTimeoutOverride,
                    ct).ConfigureAwait(false);

                if (!consent.IsAllowed)
                {
                    return RemoteCommandResult.Create(envelope.RequestId, consent.Outcome, consent.Reason);
                }

                // Re-check live switch, revocation, and grants after waiting on Ask-on-PC (REMOTE-CONTROL rules 9 and 12).
                RemoteBridgeConfig freshConfig = configStore.Load().Config;
                RemotePermissionDecision postDecision = RemotePermissionEvaluator.Evaluate(freshConfig, envelope, true);
                if (postDecision.Kind == RemoteDecisionKind.Refuse)
                {
                    return RemoteCommandResult.Create(envelope.RequestId, postDecision.Outcome, postDecision.Reason);
                }
            }

            RemoteCommandResult executed = await ExecuteVerbCoreAsync(spec, envelope, isRemote: true, callerDevice: device, ct).ConfigureAwait(false);
            return executed;
        }

        private async Task<RemoteCommandResult> ExecuteVerbCoreAsync(
            RemoteVerbSpec spec,
            RemoteCommandEnvelope envelope,
            bool isRemote,
            EnrolledDeviceRecord? callerDevice,
            CancellationToken ct)
        {
            Dictionary<string, string> args = NormalizeArgsDictionary(envelope.Args);
            string reqId = envelope.RequestId;

            try
            {
                switch (spec.Name)
                {
                    case "commands":
                        return ExecuteCommands(reqId, isRemote, callerDevice);
                    case "version":
                        return ExecuteVersion(reqId);
                    case "status":
                        return ExecuteStatus(reqId);
                    case "show":
                        return await ExecuteShowAsync(reqId, args, isRemote, ct).ConfigureAwait(false);
                    case "quit":
                        return await ExecuteQuitAsync(reqId, isRemote, ct).ConfigureAwait(false);
                    case "dashboard summary":
                        return await ExecuteDashboardSummaryAsync(reqId, ct).ConfigureAwait(false);
                    case "queue list":
                        return await ExecuteQueueListAsync(reqId, args, ct).ConfigureAwait(false);
                    case "workers list":
                        return await ExecuteWorkersListAsync(reqId, ct).ConfigureAwait(false);
                    case "report show":
                        return await ExecuteReportShowAsync(reqId, args, ct).ConfigureAwait(false);
                    case "ticket spec":
                        return ExecuteTicketSpec(reqId, args);
                    case "ticket reader":
                        return ExecuteTicketReader(reqId, args);
                    case "ticket attachment":
                        return ExecuteTicketAttachment(reqId, args);
                    case "triage list":
                        return ExecuteTriageList(reqId, args);
                    case "sessions list":
                        return await ExecuteSessionsListAsync(reqId, args, ct).ConfigureAwait(false);
                    case "session attach":
                        return await ExecuteSessionAttachAsync(reqId, args, ct).ConfigureAwait(false);
                    case "skills list":
                        return FromHook(reqId, await sessionLabHooks.ListSkillsAsync(GetArg(args, "project"), ct).ConfigureAwait(false));
                    case "scripts list":
                        return FromHook(reqId, await sessionLabHooks.ListScriptsAsync(GetArg(args, "project"), ct).ConfigureAwait(false));
                    case "lab list":
                        return FromHook(reqId, await sessionLabHooks.ListLabAsync(args, ct).ConfigureAwait(false));
                    case "screenshot capture":
                        return FromHook(reqId, await hooks.CaptureScreenshotAsync(GetArg(args, "target"), ct).ConfigureAwait(false));
                    case "ticket pin":
                        return await ExecuteTicketPinAsync(reqId, args, ct).ConfigureAwait(false);
                    case "ticket hold":
                        return await ExecuteTicketHoldAsync(reqId, args, true, ct).ConfigureAwait(false);
                    case "ticket release":
                        return await ExecuteTicketHoldAsync(reqId, args, false, ct).ConfigureAwait(false);
                    case "queue pause":
                        return await ExecuteQueuePauseResumeAsync(reqId, true, args, ct).ConfigureAwait(false);
                    case "queue resume":
                        return await ExecuteQueuePauseResumeAsync(reqId, false, args, ct).ConfigureAwait(false);
                    case "queue stop": return await ExecuteQueueStopAsync(reqId, args, ct).ConfigureAwait(false);
                    case "voice task":
                        return await ExecuteVoiceTaskAsync(reqId, args, ct).ConfigureAwait(false);
                    case "approval decide":
                        if (options.TriageAndReader != null)
                        {
                            RemoteCommandResult triageRes = await options.TriageAndReader.DecideApprovalAsync(reqId, args, ct).ConfigureAwait(false);
                            if (triageRes.Outcome == RemoteOutcome.Done) await NotifyPortfolioMutatedAsync(ct).ConfigureAwait(false);
                            return triageRes;
                        }
                        return FromHook(reqId, await hooks.DecideApprovalAsync(GetArg(args, "approval"), GetArg(args, "decision").ToLowerInvariant(), ct).ConfigureAwait(false));
                    case "quiz answer":
                        if (options.TriageAndReader != null)
                        {
                            RemoteCommandResult triageRes = await options.TriageAndReader.AnswerQuizAsync(reqId, args, ct).ConfigureAwait(false);
                            if (triageRes.Outcome == RemoteOutcome.Done) await NotifyPortfolioMutatedAsync(ct).ConfigureAwait(false);
                            return triageRes;
                        }
                        return FromHook(reqId, await hooks.AnswerQuizAsync(GetArg(args, "question"), GetArg(args, "answer"), ct).ConfigureAwait(false));
                    case "owner-action decide":
                        if (options.TriageAndReader != null)
                        {
                            RemoteCommandResult triageRes = await options.TriageAndReader.DecideOwnerActionAsync(reqId, args, ct).ConfigureAwait(false);
                            if (triageRes.Outcome == RemoteOutcome.Done) await NotifyPortfolioMutatedAsync(ct).ConfigureAwait(false);
                            return triageRes;
                        }
                        return FromHook(reqId, await hooks.DecideOwnerActionAsync(GetArg(args, "target"), GetArg(args, "decision").ToLowerInvariant(), args, ct).ConfigureAwait(false));
                    case "device-test decide":
                        if (options.TriageAndReader != null)
                        {
                            RemoteCommandResult triageRes = await options.TriageAndReader.DecideDeviceTestAsync(reqId, args, ct).ConfigureAwait(false);
                            if (triageRes.Outcome == RemoteOutcome.Done) await NotifyPortfolioMutatedAsync(ct).ConfigureAwait(false);
                            return triageRes;
                        }
                        return FromHook(reqId, await hooks.DecideDeviceTestAsync(GetArg(args, "project"), GetArg(args, "id"), GetArg(args, "decision").ToLowerInvariant(), args, ct).ConfigureAwait(false));
                    case "lab hold":
                        return await ExecuteLabHoldAsync(reqId, args, ct).ConfigureAwait(false);
                    case "worker kill":
                        return await ExecuteWorkerKillAsync(reqId, args, envelope.DoubleConfirmation, ct).ConfigureAwait(false);
                    case "session launch":
                        return FromHook(reqId, await hooks.LaunchSessionAsync(GetArg(args, "project"), args, ct).ConfigureAwait(false));
                    case "session input":
                        return await ExecuteSessionInputAsync(reqId, args, ct).ConfigureAwait(false);
                    case "session stop":
                        return await ExecuteSessionStopAsync(reqId, args, ct).ConfigureAwait(false);
                    case "skill run":
                        return await ExecuteSkillRunAsync(reqId, envelope, args, isRemote, callerDevice, ct).ConfigureAwait(false);
                    case "build run":
                        return await ExecuteBuildRunAsync(reqId, args, ct).ConfigureAwait(false);
                    case "build artifact":
                        return ExecuteBuildArtifact(reqId, args);
                    case "stage wake":
                        return FromHook(reqId, await hooks.WakeStageAsync(GetArg(args, "stage"), ct).ConfigureAwait(false));
                    case "stage sleep":
                        return FromHook(reqId, await hooks.SleepStageAsync(GetArg(args, "stage"), ct).ConfigureAwait(false));
                    case "script run":
                        return FromHook(reqId, await hooks.RunScriptPresetAsync(GetArg(args, "preset"), args, ct).ConfigureAwait(false));
                    default:
                        return RemoteCommandResult.Create(reqId, RemoteOutcome.UnknownVerb, "unknown-verb");
                }
            }
            catch (OperationCanceledException)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Refused, "cancelled");
            }
            catch (Exception ex)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Failed, RemoteRedactor.RedactText(ex.Message));
            }
        }

        private RemoteCommandResult ExecuteCommands(string reqId, bool isRemote, EnrolledDeviceRecord? callerDevice)
        {
            RemoteBridgeConfig? config = isRemote && callerDevice != null ? configStore.Load().Config : null;
            EnrolledDeviceRecord? liveDevice = config != null && callerDevice != null
                ? (config.FindDevice(callerDevice.DeviceId) ?? callerDevice)
                : callerDevice;
            var list = new List<object>();
            foreach (RemoteVerbSpec spec in RemoteCommandCatalog.All)
            {
                if (isRemote && !spec.IsRemote) continue;
                string? access = null;
                if (isRemote && liveDevice != null)
                {
                    RemoteGrantLevel grant = RemotePermissionEvaluator.EffectiveGrant(config, liveDevice, spec);
                    access = grant switch
                    {
                        RemoteGrantLevel.Always => "always",
                        RemoteGrantLevel.Ask => "ask",
                        _ => "no-access",
                    };
                }
                list.Add(new
                {
                    name = spec.Name,
                    risk = spec.RiskClass,
                    tier = spec.Tier.ToString().ToLowerInvariant(),
                    isRemote = spec.IsRemote,
                    confirm = spec.Confirm.ToString().ToLowerInvariant(),
                    title = spec.Title,
                    requiredArgs = spec.RequiredArgs,
                    access,
                });
            }
            return RemoteCommandResult.Create(
                reqId,
                RemoteOutcome.Done,
                "ok",
                JsonSerializer.Serialize(new { commands = list }, RemoteJson.Options));
        }

        private RemoteCommandResult ExecuteVersion(string reqId)
        {
            var payload = new
            {
                product = "PQShell",
                version = options.ProductVersion,
                cliVersion = options.CliVersion,
                protocolVersion = RemoteWireFraming.ProtocolVersion,
            };
            return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        private RemoteCommandResult ExecuteStatus(string reqId)
        {
            RemoteBridgeConfig config = configStore.Load().Config;
            RemoteHealthStatus? health = options.HealthProvider?.Invoke();
            int trackedSessions = terminalMirror is TerminalMirrorStreamAdapter adapter
                ? adapter.GetTrackedSessions().Count
                : 0;
            var payload = new
            {
                version = options.ProductVersion,
                listening = health != null ? health.Listening : config.Enabled,
                enabled = config.Enabled,
                port = health != null && health.BoundPort > 0 ? health.BoundPort : config.ListenPort,
                activeConnections = health != null ? health.ActiveConnections : 0,
                activeStreams = health != null ? health.ActiveStreams : 0,
                pendingConsentCount = consentQueue.PendingCount,
                trackedTerminalSessions = trackedSessions,
                driveOfflineQueueStatus = health?.DriveOfflineQueueStatus ?? options.DriveFallback?.GetStatus(),
            };
            return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        private async Task<RemoteCommandResult> ExecuteShowAsync(string reqId, Dictionary<string, string> args, bool isRemote, CancellationToken ct)
        {
            if (isRemote) return RemoteCommandResult.Create(reqId, RemoteOutcome.UnknownVerb, "verb-not-remote");
            string page = GetArg(args, "page");
            if (!string.Equals(page, "external-control", StringComparison.OrdinalIgnoreCase))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "unsupported-page");
            }
            return FromHook(reqId, await hooks.ShowPageAsync(page, ct).ConfigureAwait(false));
        }

        private async Task<RemoteCommandResult> ExecuteQuitAsync(string reqId, bool isRemote, CancellationToken ct)
        {
            if (isRemote) return RemoteCommandResult.Create(reqId, RemoteOutcome.UnknownVerb, "verb-not-remote");
            return FromHook(reqId, await hooks.RequestQuitAsync(ct).ConfigureAwait(false));
        }

        private async Task<RemoteCommandResult> ExecuteDashboardSummaryAsync(string reqId, CancellationToken ct)
        {
            if (dataService == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }
            PortfolioSnapshot snap = await dataService.GetSnapshotAsync(10, ct).ConfigureAwait(false);
            ObservatorySnapshot? obs = observatoryFeed?.CurrentSnapshot;
            int trackedSessions = terminalMirror is TerminalMirrorStreamAdapter adapter
                ? adapter.GetTrackedSessions().Count
                : 0;
            var projectReleases = new Dictionary<string, int?>(StringComparer.OrdinalIgnoreCase);
            var projectBlocked = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            var projectOverlay = new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase);
            var projectAndroidBuild = new Dictionary<string, bool?>(StringComparer.OrdinalIgnoreCase);
            foreach (PortfolioRepoItem r in snap.Repositories)
            {
                int heldCount = snap.Queue.Held.Count(h => string.Equals(h.Repo, r.Key, StringComparison.OrdinalIgnoreCase));
                int blockedCount = heldCount;
                int? currentRelease = null;
                string? overlay = null;
                bool? supportsAndroidBuild = null;
                if (!string.IsNullOrWhiteSpace(r.Path) && Directory.Exists(r.Path))
                {
                    RepoQueueCatalogMeta meta = ReadRepoQueueCatalogMeta(r.Path);
                    currentRelease = meta.CurrentRelease;
                    int waitingCatalog = meta.CatalogById.Values.Count(c =>
                        c.Status.StartsWith("Block", StringComparison.OrdinalIgnoreCase));
                    blockedCount = Math.Max(heldCount, waitingCatalog);
                    (overlay, supportsAndroidBuild) = ReadRepoPlatformEligibility(r.Path);
                }
                projectReleases[r.Key] = currentRelease;
                projectBlocked[r.Key] = blockedCount;
                projectOverlay[r.Key] = overlay;
                projectAndroidBuild[r.Key] = supportsAndroidBuild;
            }
            var projects = snap.Repositories
                .Select(r => new
                {
                    key = r.Key,
                    name = r.Key,
                    currentRelease = projectReleases.TryGetValue(r.Key, out int? rel) ? rel : null,
                    isHeld = r.IsHeld,
                    runnableCount = r.RunnableRows,
                    blockedCount = projectBlocked.TryGetValue(r.Key, out int blk) ? blk : 0,
                    platformOverlay = projectOverlay.TryGetValue(r.Key, out string? ov) ? ov : null,
                    supportsAndroidBuild = projectAndroidBuild.TryGetValue(r.Key, out bool? ab) ? ab : null,
                })
                .ToList();
            var payload = new
            {
                capturedAtUtc = snap.CapturedAtUtc,
                queueOrder = snap.QueueOrder,
                repoCount = snap.Repositories.Count,
                queuedRows = snap.Queue.Rows.Count,
                heldRows = snap.Queue.Held.Count,
                activeWorkers = obs != null ? obs.ActiveWorkers.Count : snap.Workers.Count,
                paused = snap.StopState.Paused,
                globalStop = snap.StopState.GlobalStopPresent,
                stopSummary = snap.StopState.SummaryText,
                quietWarningCount = obs != null ? obs.QuietWarningCount : 0,
                thrashDangerCount = obs != null ? obs.ThrashDangerCount : 0,
                trackedTerminalSessions = trackedSessions,
                projects,
                providerLimits = RemoteProviderLimitProjector.Build(snap.Providers),
            };
            return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        private async Task<RemoteCommandResult> ExecuteQueueListAsync(string reqId, Dictionary<string, string> args, CancellationToken ct)
        {
            string offsetRaw = GetArg(args, "offset");
            int offset = 0;
            if (offsetRaw.Length > 0 &&
                (!int.TryParse(offsetRaw, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out offset) || offset < 0))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-offset");
            }

            string limitRaw = GetArg(args, "limit");
            int limit = DefaultQueuePageLimit;
            if (limitRaw.Length > 0)
            {
                if (!int.TryParse(limitRaw, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out int parsedLimit) || parsedLimit < 1)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-limit");
                }
                limit = Math.Min(parsedLimit, MaxQueuePageLimit);
            }

            string sectionRaw = GetArg(args, "section");
            string section = sectionRaw.Length > 0 ? sectionRaw.ToLowerInvariant() : "all";
            if (sectionRaw.Length > 0 && !ValidQueueSections.Contains(section))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-section");
            }

            string query = GetArg(args, "query");
            bool isPagedOrFiltered = offsetRaw.Length > 0 || limitRaw.Length > 0 || sectionRaw.Length > 0 || query.Length > 0;

            if (dataService == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }
            string project = GetArg(args, "project");
            PortfolioQueueSnapshot queue = await dataService.GetQueueAsync(ct).ConfigureAwait(false);
            IReadOnlyList<PortfolioRepoItem> repos = await dataService.GetRepositoriesAsync(ct).ConfigureAwait(false);
            PortfolioRepoItem? repoItem = repos.FirstOrDefault(r => string.Equals(r.Key, project, StringComparison.OrdinalIgnoreCase));
            string resolvedProject = repoItem != null && !string.IsNullOrWhiteSpace(repoItem.Key) ? repoItem.Key : project;
            RepoQueueCatalogMeta? meta = (repoItem != null && !string.IsNullOrWhiteSpace(repoItem.Path) && Directory.Exists(repoItem.Path))
                ? ReadRepoQueueCatalogMeta(repoItem.Path)
                : null;

            bool repoWildcardHeld = queue.Held.Any(h =>
                string.Equals(h.Repo, resolvedProject, StringComparison.OrdinalIgnoreCase) && h.Id == null);

            var byId = new Dictionary<string, MergedQueueRowDto>(StringComparer.OrdinalIgnoreCase);
            var order = new List<string>();

            void UpsertRow(PortfolioQueueRow r, bool heldFromSection)
            {
                if (string.IsNullOrWhiteSpace(r.Id)) return;
                string id = r.Id!.Trim();
                bool isHeld = heldFromSection || r.IsHeld || repoWildcardHeld;
                string pkgLabel = FormatQueuePackageLabel(r.Package);
                CatalogTicketMeta? cat = null;
                if (meta != null && meta.CatalogById.TryGetValue(id, out CatalogTicketMeta? foundCat))
                {
                    cat = foundCat;
                }
                if (meta != null && meta.PackageById.TryGetValue(id, out string? rqPkg) && !string.IsNullOrWhiteSpace(rqPkg))
                {
                    pkgLabel = rqPkg!;
                }
                else if (string.IsNullOrEmpty(pkgLabel) && cat != null && !string.IsNullOrWhiteSpace(cat.Package))
                {
                    pkgLabel = FormatRawPackageString(cat.Package);
                }

                string status = !string.IsNullOrWhiteSpace(r.Status) ? r.Status : (cat?.Status ?? "");
                bool isRunnable = !isHeld && r.IsRunnable && !status.StartsWith("Block", StringComparison.OrdinalIgnoreCase)
                    && !string.Equals(status, "Implemented", StringComparison.OrdinalIgnoreCase)
                    && !string.Equals(status, "Verified", StringComparison.OrdinalIgnoreCase);

                if (byId.TryGetValue(id, out MergedQueueRowDto? existing))
                {
                    existing.isHeld = existing.isHeld || isHeld;
                    existing.isPinned = existing.isPinned || r.IsPinned;
                    existing.isRunnable = !existing.isHeld && (existing.isRunnable || isRunnable);
                    if (string.IsNullOrWhiteSpace(existing.status) && !string.IsNullOrWhiteSpace(status)) existing.status = status;
                    if (string.IsNullOrWhiteSpace(existing.package) && !string.IsNullOrWhiteSpace(pkgLabel)) existing.package = pkgLabel;
                    return;
                }

                byId[id] = new MergedQueueRowDto
                {
                    repo = r.Repo,
                    id = id,
                    target = r.Target,
                    title = cat?.Title,
                    status = status,
                    package = pkgLabel,
                    isHeld = isHeld,
                    isPinned = r.IsPinned,
                    isRunnable = isRunnable,
                    complexity = cat?.Complexity,
                    priority = cat?.Priority ?? 50,
                    blockerSummary = cat?.BlockerSummary,
                };
                order.Add(id);
            }

            foreach (PortfolioQueueRow r in queue.Rows)
            {
                if (string.Equals(r.Repo, resolvedProject, StringComparison.OrdinalIgnoreCase) && r.Id != null)
                {
                    UpsertRow(r, heldFromSection: false);
                }
            }
            foreach (PortfolioQueueRow r in queue.Held)
            {
                if (string.Equals(r.Repo, resolvedProject, StringComparison.OrdinalIgnoreCase) && r.Id != null)
                {
                    UpsertRow(r, heldFromSection: true);
                }
            }

            if (meta != null)
            {
                foreach (string id in meta.OrderedIds)
                {
                    if (byId.ContainsKey(id)) continue;
                    if (!meta.CatalogById.TryGetValue(id, out CatalogTicketMeta? cat)) continue;
                    string pkgLabel = meta.PackageById.TryGetValue(id, out string? rqPkg) && !string.IsNullOrWhiteSpace(rqPkg)
                        ? rqPkg!
                        : FormatRawPackageString(cat.Package);
                    bool isWaiting = cat.Status.StartsWith("Block", StringComparison.OrdinalIgnoreCase);
                    bool isReady = string.Equals(cat.Status, "Implemented", StringComparison.OrdinalIgnoreCase)
                        || string.Equals(cat.Status, "Verified", StringComparison.OrdinalIgnoreCase);
                    byId[id] = new MergedQueueRowDto
                    {
                        repo = resolvedProject,
                        id = cat.Id,
                        target = resolvedProject + ":" + cat.Id,
                        title = cat.Title,
                        status = cat.Status,
                        package = pkgLabel,
                        isHeld = repoWildcardHeld,
                        isPinned = false,
                        isRunnable = !repoWildcardHeld && !isWaiting && !isReady,
                        complexity = cat.Complexity,
                        priority = cat.Priority,
                        blockerSummary = cat.BlockerSummary,
                    };
                    order.Add(id);
                }
            }

            var allRows = order.Select(id => byId[id]).ToList();
            int totalCount = allRows.Count;
            int runnableCount = allRows.Count(r => r.isRunnable && !r.isHeld);
            int waitingCount = allRows.Count(IsWaitingQueueRow);
            int blockedCount = waitingCount;
            int releaseReadyCount = allRows.Count(IsReleaseReadyQueueRow);
            int packageCount = totalCount - waitingCount - releaseReadyCount;

            if (!isPagedOrFiltered)
            {
                string SerializeLegacy(List<MergedQueueRowDto> shown) => JsonSerializer.Serialize(new
                {
                    project = resolvedProject,
                    currentRelease = meta?.CurrentRelease,
                    stamp = queue.Stamp,
                    count = totalCount,
                    totalCount,
                    filteredCount = totalCount,
                    runnableCount,
                    waitingCount,
                    blockedCount,
                    releaseReadyCount,
                    packageCount,
                    pagingSupported = true,
                    offset = 0,
                    limit = shown.Count,
                    nextOffset = (int?)null,
                    hasMore = shown.Count < totalCount,
                    truncated = shown.Count < totalCount,
                    rows = shown,
                }, RemoteJson.Options);

                return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", FitQueuePayload(allRows, SerializeLegacy));
            }

            List<MergedQueueRowDto> filtered = allRows
                .Where(r => MatchesQueueSection(r, section) && MatchesQueueQuery(r, query))
                .ToList();
            int filteredCount = filtered.Count;
            List<MergedQueueRowDto> pageRows = offset >= filteredCount
                ? new List<MergedQueueRowDto>()
                : filtered.Skip(offset).Take(limit).ToList();

            string SerializePaged(List<MergedQueueRowDto> shown)
            {
                bool hasMore = shown.Count > 0 && offset + shown.Count < filteredCount;
                bool truncated = hasMore || shown.Count < pageRows.Count;
                int? nextOffset = hasMore ? offset + shown.Count : (int?)null;
                return JsonSerializer.Serialize(new
                {
                    project = resolvedProject,
                    currentRelease = meta?.CurrentRelease,
                    stamp = queue.Stamp,
                    count = totalCount,
                    totalCount,
                    filteredCount,
                    runnableCount,
                    waitingCount,
                    blockedCount,
                    releaseReadyCount,
                    packageCount,
                    pagingSupported = true,
                    offset,
                    limit,
                    nextOffset,
                    hasMore,
                    truncated,
                    rows = shown,
                }, RemoteJson.Options);
            }

            return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", FitQueuePagePayload(pageRows, SerializePaged));
        }

        private static bool IsWaitingQueueRow(MergedQueueRowDto row) =>
            row.status.StartsWith("Block", StringComparison.OrdinalIgnoreCase);

        private static bool IsReleaseReadyQueueRow(MergedQueueRowDto row) =>
            string.Equals(row.status, "Implemented", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(row.status, "Verified", StringComparison.OrdinalIgnoreCase);

        private static bool MatchesQueueSection(MergedQueueRowDto row, string section) => section switch
        {
            "waiting" => IsWaitingQueueRow(row),
            "release-ready" => IsReleaseReadyQueueRow(row),
            "packages" => !IsWaitingQueueRow(row) && !IsReleaseReadyQueueRow(row),
            _ => true,
        };

        private static bool MatchesQueueQuery(MergedQueueRowDto row, string query)
        {
            if (query.Length == 0) return true;
            return ContainsIgnoreCase(row.id, query)
                || ContainsIgnoreCase(row.title, query)
                || ContainsIgnoreCase(row.status, query)
                || ContainsIgnoreCase(row.package, query)
                || ContainsIgnoreCase(row.blockerSummary, query);
        }

        private static bool ContainsIgnoreCase(string? value, string needle) =>
            !string.IsNullOrEmpty(value) && value.IndexOf(needle, StringComparison.OrdinalIgnoreCase) >= 0;

        private static void ShortenQueueRowTexts(List<MergedQueueRowDto> rows)
        {
            foreach (MergedQueueRowDto row in rows)
            {
                if (row.title != null && row.title.Length > 70) row.title = row.title.Substring(0, 68) + "..";
                if (row.blockerSummary != null && row.blockerSummary.Length > 60) row.blockerSummary = row.blockerSummary.Substring(0, 58) + "..";
            }
        }

        private static string FitQueuePagePayload(List<MergedQueueRowDto> pageRows, Func<List<MergedQueueRowDto>, string> serialize)
        {
            const int Budget = RemoteWireFraming.MaxCommandPayloadBytes - 2048;
            bool Fits(string text) => Encoding.UTF8.GetByteCount(text) <= Budget;

            string json = serialize(pageRows);
            if (Fits(json)) return json;

            ShortenQueueRowTexts(pageRows);
            json = serialize(pageRows);
            if (Fits(json)) return json;

            int low = 1;
            int high = pageRows.Count - 1;
            string best = serialize(new List<MergedQueueRowDto>());
            while (low <= high)
            {
                int mid = low + ((high - low) / 2);
                string candidate = serialize(pageRows.Take(mid).ToList());
                if (Fits(candidate))
                {
                    best = candidate;
                    low = mid + 1;
                }
                else
                {
                    high = mid - 1;
                }
            }
            return best;
        }

        // The wire caps a result and legacy unpaged callers have no paging, so a big queue is shortened, never refused:
        // long texts first, then finished rows, then the tail. The kept rows stay in queue order.
        private static string FitQueuePayload(List<MergedQueueRowDto> rows, Func<List<MergedQueueRowDto>, string> serialize)
        {
            const int Budget = RemoteWireFraming.MaxCommandPayloadBytes - 2048;
            bool Fits(string text) => Encoding.UTF8.GetByteCount(text) <= Budget;

            string json = serialize(rows);
            if (Fits(json)) return json;

            ShortenQueueRowTexts(rows);
            json = serialize(rows);
            if (Fits(json)) return json;

            List<MergedQueueRowDto> preferred = rows.OrderBy(r => IsReleaseReadyQueueRow(r) ? 1 : 0).ToList();

            for (int keep = rows.Count * 9 / 10; keep > 0; keep = keep * 9 / 10)
            {
                var kept = new HashSet<MergedQueueRowDto>(preferred.Take(keep));
                json = serialize(rows.Where(kept.Contains).ToList());
                if (Fits(json)) return json;
            }
            return serialize(new List<MergedQueueRowDto>());
        }

        private async Task<RemoteCommandResult> ExecuteWorkersListAsync(string reqId, CancellationToken ct)
        {
            if (observatoryFeed != null)
            {
                ObservatorySnapshot obs = observatoryFeed.CurrentSnapshot;
                var workers = obs.ActiveWorkers.Select(w => new
                {
                    slot = w.Slot,
                    pid = w.Pid,
                    repo = w.Repo,
                    ticketId = w.TicketId,
                    title = w.Title,
                    provider = w.Provider,
                    model = w.Model,
                    phase = w.PhasePill,
                    stepLine = w.RecentEntries.Count > 0 ? w.RecentEntries[w.RecentEntries.Count - 1].Summary : "",
                    alertLevel = w.AlertLevel.ToString().ToLowerInvariant(),
                    alertReason = w.AlertReason,
                    errorCount = w.ErrorCount,
                    startedAtUtc = obs.CapturedAtUtc != default
                        ? (obs.CapturedAtUtc.ToUniversalTime() - (w.Elapsed > TimeSpan.Zero ? w.Elapsed : TimeSpan.Zero)).ToString("O", System.Globalization.CultureInfo.InvariantCulture)
                        : null,
                    lastHeartbeatUtc = w.LastActivityUtc.HasValue
                        ? w.LastActivityUtc.Value.ToUniversalTime().ToString("O", System.Globalization.CultureInfo.InvariantCulture)
                        : null,
                }).ToList();
                return RemoteCommandResult.Create(
                    reqId,
                    RemoteOutcome.Done,
                    "ok",
                    JsonSerializer.Serialize(new { count = workers.Count, workers }, RemoteJson.Options));
            }

            if (dataService == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }
            IReadOnlyList<PortfolioWorkerItem> items = await dataService.GetWorkersAsync(ct).ConfigureAwait(false);
            var fallback = items.Select(w =>
            {
                bool quietWarning = w.SeenMinutes.HasValue && w.SeenMinutes.Value >= 3;
                return new
                {
                    slot = w.Slot,
                    pid = w.Pid,
                    repo = w.Repository,
                    ticketId = w.Ticket,
                    title = w.Title,
                    provider = w.Agent,
                    model = w.Model,
                    alive = w.Alive,
                    elapsed = w.Elapsed,
                    startedAtUtc = !string.IsNullOrWhiteSpace(w.Since) ? w.Since : null,
                    lastHeartbeatUtc = !string.IsNullOrWhiteSpace(w.Seen) ? w.Seen : (!string.IsNullOrWhiteSpace(w.Since) ? w.Since : null),
                    phase = !string.IsNullOrWhiteSpace(w.Phase) ? w.Phase : (w.Alive ? "Running" : "Stopped"),
                    stepLine = !string.IsNullOrWhiteSpace(w.StepLine) ? w.StepLine : "",
                    alertLevel = !string.IsNullOrWhiteSpace(w.AlertLevel) ? w.AlertLevel : (quietWarning ? "warning" : "normal"),
                    alertReason = !string.IsNullOrWhiteSpace(w.AlertReason) ? w.AlertReason : (quietWarning ? ("Quiet for " + w.SeenMinutes!.Value.ToString(System.Globalization.CultureInfo.InvariantCulture) + "m") : ""),
                };
            }).ToList();
            return RemoteCommandResult.Create(
                reqId,
                RemoteOutcome.Done,
                "ok",
                JsonSerializer.Serialize(new { count = fallback.Count, workers = fallback }, RemoteJson.Options));
        }

        private async Task<RemoteCommandResult> ExecuteReportShowAsync(string reqId, Dictionary<string, string> args, CancellationToken ct)
        {
            string name = GetArg(args, "name").Trim().ToLowerInvariant();
            if (!ValidReportNames.Contains(name))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-report-name");
            }
            if (string.Equals(name, "dry-run", StringComparison.Ordinal) && dataService != null)
            {
                PortfolioDryRunSnapshot dry = await dataService.RunDryRunPreviewAsync(ct).ConfigureAwait(false);
                var payload = new
                {
                    name,
                    ok = dry.Ok,
                    order = dry.Order,
                    rowCount = dry.Rows != null ? dry.Rows.Count : 0,
                    error = dry.ErrorText,
                    text = TruncateUtf8(dry.RawText ?? "", 49152),
                };
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
            }
            if (StructuredReportNames.Contains(name))
            {
                RemoteTriageAndReaderService? reader = ResolveReadOnlyTriageService();
                if (reader == null)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
                }
                return await reader.ShowStructuredReportAsync(reqId, name, ct).ConfigureAwait(false);
            }
            return FromHook(reqId, await hooks.ShowReportAsync(name, ct).ConfigureAwait(false));
        }

        private RemoteCommandResult ExecuteTriageList(string reqId, Dictionary<string, string> args)
        {
            RemoteTriageAndReaderService? service = ResolveReadOnlyTriageService();
            if (service == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }
            return service.ListTriage(reqId, args);
        }

        private RemoteCommandResult ExecuteTicketReader(string reqId, Dictionary<string, string> args)
        {
            RemoteTriageAndReaderService? service = ResolveReadOnlyTriageService();
            if (service == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }
            return service.ReadTicketReader(reqId, args);
        }

        private RemoteCommandResult ExecuteTicketAttachment(string reqId, Dictionary<string, string> args)
        {
            RemoteTriageAndReaderService? service = ResolveReadOnlyTriageService();
            if (service == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }
            return service.ReadTicketAttachment(reqId, args);
        }

        private RemoteTriageAndReaderService? ResolveReadOnlyTriageService()
        {
            if (options.TriageAndReader != null) return options.TriageAndReader;
            string root = !string.IsNullOrWhiteSpace(options.PortfolioRoot)
                ? options.PortfolioRoot!
                : (dataService?.PortfolioRoot ?? "");
            if (string.IsNullOrWhiteSpace(root)) return null;
            return new RemoteTriageAndReaderService(root, dataService: dataService, clock: clock);
        }

        private RemoteCommandResult ExecuteTicketSpec(string reqId, Dictionary<string, string> args)
        {
            if (dataService == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }
            string project = GetArg(args, "project");
            string id = GetArg(args, "id");
            string? path = dataService.FindTicketSpecPath(project, id);
            if (string.IsNullOrEmpty(path) || !File.Exists(path))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "target-missing");
            }

            string text = RemoteFileIo.ReadAllTextShared(path);
            bool truncated = Encoding.UTF8.GetByteCount(text) > 49152;
            if (truncated) text = TruncateUtf8(text, 49152);
            var payload = new { project, id, truncated, content = text };
            return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        private async Task<RemoteCommandResult> ExecuteTicketPinAsync(string reqId, Dictionary<string, string> args, CancellationToken ct)
        {
            if (dataService == null) return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            PortfolioCliResult cli = await dataService.PinTicketAsync(GetArg(args, "project"), GetArg(args, "id"), true, ct).ConfigureAwait(false);
            if (cli.Success) await NotifyPortfolioMutatedAsync(ct).ConfigureAwait(false);
            return FromCliResult(reqId, cli);
        }

        private async Task<RemoteCommandResult> ExecuteTicketHoldAsync(string reqId, Dictionary<string, string> args, bool hold, CancellationToken ct)
        {
            string scope = GetArg(args, "scope");
            string target = GetArg(args, "target");
            if (!hold && (string.Equals(scope, "provider-limit", StringComparison.OrdinalIgnoreCase) ||
                          target.StartsWith("provider:", StringComparison.OrdinalIgnoreCase)))
            {
                return await ExecuteClearProviderLimitAsync(reqId, args, target, ct).ConfigureAwait(false);
            }

            if (dataService == null) return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            PortfolioCliResult cli = await dataService.HoldTargetAsync(target, hold, ct).ConfigureAwait(false);
            if (cli.Success) await NotifyPortfolioMutatedAsync(ct).ConfigureAwait(false);
            return FromCliResult(reqId, cli);
        }

        private async Task<RemoteCommandResult> ExecuteClearProviderLimitAsync(string reqId, Dictionary<string, string> args, string target, CancellationToken ct)
        {
            string provider = GetArg(args, "provider");
            string pool = GetArg(args, "pool");
            if (target.StartsWith("provider:", StringComparison.OrdinalIgnoreCase))
            {
                string[] parts = target.Split(':');
                if (parts.Length >= 2 && provider.Length == 0) provider = parts[1].Trim();
                if (parts.Length >= 3 && pool.Length == 0) pool = parts[2].Trim();
            }
            if (provider.Length == 0 && pool.Length == 0)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-provider-target");
            }
            if (provider.Length > 0 && !SafePoolTokenPattern.IsMatch(provider))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-provider");
            }
            if (pool.Length > 0 && !SafePoolTokenPattern.IsMatch(pool))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-pool");
            }

            string root = !string.IsNullOrWhiteSpace(options.PortfolioRoot)
                ? options.PortfolioRoot!
                : (dataService?.PortfolioRoot ?? "");
            if (string.IsNullOrWhiteSpace(root))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }

            string fullRoot = Path.GetFullPath(root);
            var candidates = new List<string>();
            if (pool.Length > 0 && !string.Equals(pool, "default", StringComparison.OrdinalIgnoreCase))
            {
                candidates.Add(Path.Combine(fullRoot, "holds", pool + ".json"));
                candidates.Add(Path.Combine(fullRoot, "runs", "limit-hold." + pool + ".json"));
            }
            if (provider.Length > 0)
            {
                candidates.Add(Path.Combine(fullRoot, "holds", provider + ".json"));
                if (string.Equals(provider, "claude", StringComparison.OrdinalIgnoreCase))
                {
                    candidates.Add(Path.Combine(fullRoot, "runs", "limit-hold.json"));
                }
                else
                {
                    candidates.Add(Path.Combine(fullRoot, "runs", "limit-hold." + provider + ".json"));
                }
            }

            int removedFiles = 0;
            foreach (string candidate in candidates.Distinct(StringComparer.OrdinalIgnoreCase))
            {
                string fullCandidate = Path.GetFullPath(candidate);
                if (!fullCandidate.StartsWith(fullRoot.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-provider-target");
                }
                if (File.Exists(fullCandidate))
                {
                    File.Delete(fullCandidate);
                    removedFiles++;
                }
            }

            await NotifyPortfolioMutatedAsync(ct).ConfigureAwait(false);
            var payload = new
            {
                cleared = true,
                provider,
                pool,
                removedFiles,
            };
            return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        private async Task<RemoteCommandResult> ExecuteQueuePauseResumeAsync(string reqId, bool pause, Dictionary<string, string> args, CancellationToken ct)
        {
            if (dataService == null) return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            PortfolioCliResult cli;
            if (pause)
            {
                string mode = GetArg(args, "mode");
                string worker = GetArg(args, "worker");
                if (string.Equals(mode, "after-pass", StringComparison.OrdinalIgnoreCase) && worker.Length > 0)
                {
                    cli = await dataService.StopAsync("pass", "worker", worker, ct).ConfigureAwait(false);
                }
                else
                {
                    cli = await dataService.PauseAsync(ct).ConfigureAwait(false);
                }
            }
            else
            {
                cli = await dataService.ResumeAsync(ct).ConfigureAwait(false);
                if (cli.Success)
                {
                    PortfolioStopState stopState = await dataService.GetStopStateAsync(ct).ConfigureAwait(false);
                    if (stopState != null && stopState.GlobalStopPresent)
                    {
                        PortfolioCliResult cancelRes = await dataService.CancelStopAsync(ct: ct).ConfigureAwait(false);
                        if (!cancelRes.Success)
                        {
                            cli = cancelRes;
                        }
                    }
                }
            }
            if (cli.Success) await NotifyPortfolioMutatedAsync(ct).ConfigureAwait(false);
            return FromCliResult(reqId, cli);
        }

        private async Task<RemoteCommandResult> ExecuteQueueStopAsync(string reqId, Dictionary<string, string> args, CancellationToken ct)
        {
            if (dataService == null) return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            string level = GetArg(args, "level").ToLowerInvariant(), target = GetArg(args, "target");
            string targetKind = GetArg(args, "target-kind");
            if (targetKind.Length == 0) targetKind = GetArg(args, "targetKind");
            PortfolioCliResult cli = await dataService.StopAsync(
                level.Length > 0 ? level : null,
                targetKind.Length > 0 ? targetKind.ToLowerInvariant() : null,
                target.Length > 0 ? target : null, ct).ConfigureAwait(false);
            if (cli.Success) await NotifyPortfolioMutatedAsync(ct).ConfigureAwait(false);
            return FromCliResult(reqId, cli);
        }

        private async Task<RemoteCommandResult> ExecuteWorkerKillAsync(
            string reqId,
            Dictionary<string, string> args,
            RemoteDoubleConfirmation? doubleConfirmation,
            CancellationToken ct)
        {
            string workerId = GetArg(args, "worker");
            RemoteHookExecutionResult hookRes = await hooks.ForceKillWorkerAsync(workerId, doubleConfirmation, ct).ConfigureAwait(false);
            if (!string.Equals(hookRes.Reason, "hook-not-wired", StringComparison.Ordinal))
            {
                if (hookRes.Outcome == RemoteOutcome.Done)
                {
                    await NotifyPortfolioMutatedAsync(ct).ConfigureAwait(false);
                }
                return FromHook(reqId, hookRes);
            }
            if (dataService != null && !string.IsNullOrWhiteSpace(dataService.PortfolioRoot) && Directory.Exists(dataService.PortfolioRoot))
            {
                PortfolioCliResult cli = await dataService.StopAsync("kill", "worker", workerId, ct).ConfigureAwait(false);
                if (cli.Success) await NotifyPortfolioMutatedAsync(ct).ConfigureAwait(false);
                return FromCliResult(reqId, cli);
            }
            return FromHook(reqId, hookRes);
        }

        private async Task NotifyPortfolioMutatedAsync(CancellationToken ct)
        {
            Func<CancellationToken, Task>? callback = options.OnPortfolioMutatedAsync;
            if (callback == null) return;
            try
            {
                await callback(ct).ConfigureAwait(false);
            }
            catch
            {
                // Best-effort refresh notification; never mask a completed mutation result.
            }
        }

        private async Task<RemoteCommandResult> ExecuteVoiceTaskAsync(string reqId, Dictionary<string, string> args, CancellationToken ct)
        {
            if (!TryParseVoiceTaskArgs(args, out ParsedVoiceTask? parsed, out RemoteCommandResult? argError))
            {
                argError!.RequestId = reqId;
                return argError;
            }
            string packetId = parsed!.PacketId;
            if (packetId.Length == 0)
            {
                return await ExecuteVoiceTaskCoreAsync(reqId, parsed, args, ct).ConfigureAwait(false);
            }

            Task<RemoteCommandResult>? inFlight = null;
            TaskCompletionSource<RemoteCommandResult>? leaderTcs = null;
            lock (voicePacketGate)
            {
                if (completedVoicePackets.TryGetValue(packetId, out RemoteCommandResult? cached))
                {
                    return CloneResultForRequest(cached, reqId);
                }
                if (inFlightVoicePackets.TryGetValue(packetId, out Task<RemoteCommandResult>? existing))
                {
                    inFlight = existing;
                }
                else
                {
                    leaderTcs = new TaskCompletionSource<RemoteCommandResult>(TaskCreationOptions.RunContinuationsAsynchronously);
                    inFlightVoicePackets[packetId] = leaderTcs.Task;
                }
            }

            if (inFlight != null)
            {
                RemoteCommandResult shared = await inFlight.WaitAsync(ct).ConfigureAwait(false);
                return CloneResultForRequest(shared, reqId);
            }

            try
            {
                RemoteCommandResult result = await ExecuteVoiceTaskCoreAsync(reqId, parsed, args, ct).ConfigureAwait(false);
                lock (voicePacketGate)
                {
                    inFlightVoicePackets.Remove(packetId);
                    if (result.Outcome == RemoteOutcome.Done)
                    {
                        RecordCompletedVoicePacketUnlocked(packetId, result);
                    }
                }
                leaderTcs!.TrySetResult(CloneResultForRequest(result, ""));
                return result;
            }
            catch (Exception ex)
            {
                lock (voicePacketGate)
                {
                    inFlightVoicePackets.Remove(packetId);
                }
                leaderTcs!.TrySetException(ex);
                _ = leaderTcs.Task.Exception;
                throw;
            }
        }

        private void RecordCompletedVoicePacketUnlocked(string packetId, RemoteCommandResult result)
        {
            RemoteCommandResult stored = CloneResultForRequest(result, "");
            if (!completedVoicePackets.ContainsKey(packetId))
            {
                completedVoicePacketOrder.Enqueue(packetId);
            }
            completedVoicePackets[packetId] = stored;
            while (completedVoicePacketOrder.Count > MaxCachedVoicePackets)
            {
                string oldest = completedVoicePacketOrder.Dequeue();
                completedVoicePackets.Remove(oldest);
            }
        }

        private static RemoteCommandResult CloneResultForRequest(RemoteCommandResult source, string reqId)
        {
            return new RemoteCommandResult
            {
                RequestId = reqId,
                Outcome = source.Outcome,
                ExitCode = source.ExitCode,
                Reason = source.Reason,
                Data = source.Data,
            };
        }

        private async Task<RemoteCommandResult> ExecuteVoiceTaskCoreAsync(string reqId, ParsedVoiceTask parsed, Dictionary<string, string> args, CancellationToken ct)
        {
            RemoteHookExecutionResult hookRes = await hooks.SubmitVoiceTaskAsync(parsed.EffectiveText, args, ct).ConfigureAwait(false);
            if (!string.Equals(hookRes.Reason, "hook-not-wired", StringComparison.Ordinal)) return FromHook(reqId, hookRes);
            if (dataService == null) return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");

            string project = parsed.Project.Length > 0 ? parsed.Project : ResolveDefaultVoiceProject();
            string slug = BuildVoiceSlug(parsed.Text, parsed.EffectiveSlugPrefix, parsed.AudioFileName, parsed.PacketId);
            string? tempDir = null;
            List<string>? attachments = null;
            try
            {
                if (parsed.AudioBytes != null)
                {
                    tempDir = Path.Combine(Path.GetTempPath(), "pqshell-vt-" + Guid.NewGuid().ToString("N"));
                    Directory.CreateDirectory(tempDir);
                    string tempAudioPath = Path.Combine(tempDir, parsed.AudioFileName);
                    RemoteFileIo.WriteAllBytesAtomic(tempAudioPath, parsed.AudioBytes);
                    attachments = new List<string> { tempAudioPath };
                }
                PortfolioCliResult cli = await dataService.DraftSpecAsync(new DraftSpecRequest
                {
                    ProjectKey = project,
                    Slug = slug,
                    TextContent = parsed.EffectiveText,
                    Pin = parsed.Pin,
                    Attachments = attachments,
                }, ct).ConfigureAwait(false);
                if (!cli.Success) return FromCliResult(reqId, cli);
                await NotifyPortfolioMutatedAsync(ct).ConfigureAwait(false);
                (string ticketId, string resolvedProject) = ParseDraftedTicketId(cli.Output, project);
                var payload = new
                {
                    ticketId,
                    project = resolvedProject,
                    audioAttached = parsed.AudioBytes != null,
                    output = TruncateUtf8(cli.Output ?? "", 32768),
                };
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
            }
            finally
            {
                if (tempDir != null && Directory.Exists(tempDir))
                {
                    try { PqFileEngineBridge.DeleteDirectoryRecursive(tempDir, permanent: true, noUndo: true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
                }
            }
        }

        private string ResolveDefaultVoiceProject()
        {
            string root = !string.IsNullOrWhiteSpace(options.PortfolioRoot)
                ? options.PortfolioRoot!
                : (dataService?.PortfolioRoot ?? string.Empty);
            if (string.IsNullOrWhiteSpace(root)) return "canon";
            string reposJson = Path.Combine(root, "repos.json");
            if (!File.Exists(reposJson)) return "canon";
            try
            {
                using JsonDocument doc = JsonDocument.Parse(RemoteFileIo.ReadAllTextShared(reposJson));
                if (doc.RootElement.ValueKind != JsonValueKind.Object
                    || !doc.RootElement.TryGetProperty("repos", out JsonElement arr)
                    || arr.ValueKind != JsonValueKind.Array)
                {
                    return "canon";
                }
                string firstEnabled = string.Empty;
                foreach (JsonElement r in arr.EnumerateArray())
                {
                    if (r.ValueKind != JsonValueKind.Object) continue;
                    string key = r.TryGetProperty("key", out JsonElement keyEl) && keyEl.ValueKind == JsonValueKind.String
                        ? (keyEl.GetString() ?? string.Empty).Trim()
                        : string.Empty;
                    if (key.Length == 0) continue;
                    if (string.Equals(key, "canon", StringComparison.OrdinalIgnoreCase)) return "canon";
                    bool enabled = true;
                    if (r.TryGetProperty("enabled", out JsonElement enEl)
                        && (enEl.ValueKind == JsonValueKind.True || enEl.ValueKind == JsonValueKind.False))
                    {
                        enabled = enEl.GetBoolean();
                    }
                    if (enabled && firstEnabled.Length == 0) firstEnabled = key;
                }
                return firstEnabled.Length > 0 ? firstEnabled : "canon";
            }
            catch (IOException) { return "canon"; }
            catch (JsonException) { return "canon"; }
        }

        private async Task<RemoteCommandResult> ExecuteSessionsListAsync(string reqId, Dictionary<string, string> args, CancellationToken ct)
        {
            string project = GetArg(args, "project");
            RemoteHookExecutionResult hookRes = await sessionLabHooks.ListSessionsAsync(project, ct).ConfigureAwait(false);
            if (!string.Equals(hookRes.Reason, "hook-not-wired", StringComparison.Ordinal))
            {
                return FromHook(reqId, hookRes);
            }

            if (!(terminalMirror is TerminalMirrorStreamAdapter adapter))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }

            IReadOnlyList<TrackedTerminalSessionSummary> tracked = adapter.GetTrackedSessions();
            var sessions = new List<object>();
            int waitingCount = 0;
            foreach (TrackedTerminalSessionSummary s in tracked)
            {
                if (project.Length > 0 && !string.Equals(s.ProjectKey, project, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                if (s.Waiting) waitingCount++;
                sessions.Add(new
                {
                    id = s.SessionId,
                    project = s.ProjectKey,
                    ticket = s.TicketId,
                    runtime = s.Runtime,
                    preset = s.Preset,
                    title = s.Title,
                    sessionType = s.SessionType,
                    state = s.State,
                    waiting = s.Waiting,
                    hostBacked = s.HostBacked,
                    hostSessionId = s.HostSessionId,
                    profile = s.Profile,
                    model = s.Model,
                    startedBy = s.StartedBy,
                    columns = s.Columns,
                    rows = s.Rows,
                    processId = s.ProcessId,
                    exitCode = s.ExitCode,
                    latestSequence = s.LatestSequence,
                    updatedAtUtc = s.UpdatedAtUtc,
                });
            }

            var payload = new
            {
                count = sessions.Count,
                waitingCount,
                sessions,
            };
            return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        private async Task<RemoteCommandResult> ExecuteSessionAttachAsync(string reqId, Dictionary<string, string> args, CancellationToken ct)
        {
            string sessionId = GetArg(args, "session");
            long sinceSeq = 0;
            string sinceRaw = GetArg(args, "since-seq");
            if (sinceRaw.Length > 0 && (!long.TryParse(sinceRaw, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out sinceSeq) || sinceSeq < 0))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-since-seq");
            }

            RemoteHookExecutionResult hookRes = await sessionLabHooks.AttachSessionAsync(sessionId, sinceSeq, ct).ConfigureAwait(false);
            if (!string.Equals(hookRes.Reason, "hook-not-wired", StringComparison.Ordinal))
            {
                return FromHook(reqId, hookRes);
            }

            if (!(terminalMirror is TerminalMirrorStreamAdapter adapter))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }

            TerminalSessionAttachSnapshot? snap = adapter.TryGetSessionCatchUp(sessionId, sinceSeq);
            if (snap == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "target-missing");
            }

            TrackedTerminalSessionSummary s = snap.Session;
            var chunks = new List<object>(snap.Chunks.Count);
            foreach (TerminalCatchUpChunk c in snap.Chunks)
            {
                chunks.Add(new
                {
                    seq = c.Seq,
                    timestampUtc = c.TimestampUtc,
                    text = c.Text,
                });
            }

            var payload = new
            {
                id = s.SessionId,
                project = s.ProjectKey,
                ticket = s.TicketId,
                runtime = s.Runtime,
                preset = s.Preset,
                title = s.Title,
                sessionType = s.SessionType,
                state = s.State,
                waiting = s.Waiting,
                hostBacked = s.HostBacked,
                hostSessionId = s.HostSessionId,
                profile = s.Profile,
                model = s.Model,
                startedBy = s.StartedBy,
                columns = s.Columns,
                rows = s.Rows,
                processId = s.ProcessId,
                exitCode = s.ExitCode,
                sinceSeq = snap.SinceSequence,
                oldestSequence = snap.OldestSequence,
                latestSequence = snap.LatestSequence,
                resyncRequired = snap.ResyncRequired,
                truncated = snap.Truncated,
                chunks,
            };
            return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        private async Task<RemoteCommandResult> ExecuteSessionInputAsync(string reqId, Dictionary<string, string> args, CancellationToken ct)
        {
            string sessionId = GetArg(args, "session");
            string rawText = args.TryGetValue("text", out string? textVal) ? (textVal ?? "") : "";
            string keyRaw = GetArg(args, "key");
            string normalizedKey = "";
            if (keyRaw.Length > 0 && !RemoteSessionLabPolicy.TryNormalizeSessionKey(keyRaw, out normalizedKey))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-session-key");
            }
            if (rawText.Length == 0 && normalizedKey.Length == 0)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "input-required");
            }
            return FromHook(reqId, await sessionLabHooks.SendSessionInputAsync(sessionId, rawText, normalizedKey, args, ct).ConfigureAwait(false));
        }

        private async Task<RemoteCommandResult> ExecuteSessionStopAsync(string reqId, Dictionary<string, string> args, CancellationToken ct)
        {
            string sessionId = GetArg(args, "session");
            string modeRaw = GetArg(args, "mode");
            if (!RemoteSessionLabPolicy.TryNormalizeStopMode(modeRaw, out string normalizedMode))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-stop-mode");
            }
            return FromHook(reqId, await sessionLabHooks.StopSessionAsync(sessionId, normalizedMode, args, ct).ConfigureAwait(false));
        }

        private async Task<RemoteCommandResult> ExecuteSkillRunAsync(
            string reqId,
            RemoteCommandEnvelope envelope,
            Dictionary<string, string> args,
            bool isRemote,
            EnrolledDeviceRecord? callerDevice,
            CancellationToken ct)
        {
            string skillName = GetArg(args, "skill");
            bool requiresDoubleConfirm = RemoteSessionLabPolicy.IsHighImpactSkillName(skillName, args) ||
                sessionLabHooks.RequiresDoubleConfirmation(skillName, args);

            if (isRemote && requiresDoubleConfirm)
            {
                RemoteBridgeConfig config = configStore.Load().Config;
                EnrolledDeviceRecord? liveDevice = callerDevice != null
                    ? (config.FindDevice(callerDevice.DeviceId) ?? callerDevice)
                    : null;
                if (liveDevice == null || RemotePermissionEvaluator.EffectiveGrant(config, liveDevice, RemoteRiskTier.HighRisk) == RemoteGrantLevel.None)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.NotPermitted, "high-risk-grant-required");
                }
                if (!RemotePermissionEvaluator.IsDoubleConfirmationVerifiedForTarget(envelope, "skill", "double-confirmation-wrong-skill", out string proofReason))
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.Refused, proofReason);
                }
            }

            return FromHook(reqId, await sessionLabHooks.RunSkillAsync(skillName, args, envelope.DoubleConfirmation, ct).ConfigureAwait(false));
        }

        private async Task<RemoteCommandResult> ExecuteLabHoldAsync(string reqId, Dictionary<string, string> args, CancellationToken ct)
        {
            string target = GetArg(args, "target");
            string state = GetArg(args, "state").ToLowerInvariant();
            bool holdOn = string.Equals(state, "on", StringComparison.Ordinal);
            string note = GetArg(args, "note");
            return FromHook(reqId, await sessionLabHooks.SetLabHoldAsync(target, holdOn, note, args, ct).ConfigureAwait(false));
        }

        private static RemoteCommandResult? ValidateArgsAndSafety(RemoteVerbSpec spec, Dictionary<string, string> args, bool isRemote, bool allowRawShellRemote)
        {
            if (isRemote && RemoteCommandCatalog.IsSetupVerb(spec.Name))
            {
                return RemoteCommandResult.Create("", RemoteOutcome.NotPermitted, "setup-is-local-only");
            }

            foreach (string required in spec.RequiredArgs)
            {
                if (!args.TryGetValue(required, out string? val) || string.IsNullOrWhiteSpace(val))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "missing-arg-" + required);
                }
            }

            if (string.Equals(spec.Name, "queue stop", StringComparison.Ordinal))
            {
                string level = GetArg(args, "level"), target = GetArg(args, "target");
                if (level.Length > 0 && !ValidQueueStopLevels.Contains(level)) return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-stop-level");
                string targetKind = GetArg(args, "target-kind");
                if (targetKind.Length == 0) targetKind = GetArg(args, "targetKind");
                if ((targetKind.Length > 0) != (target.Length > 0)) return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "target-kind-and-target-must-be-paired");
                if (targetKind.Length > 0 && !ValidQueueStopTargetKinds.Contains(targetKind)) return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-stop-target-kind");
            }
            else if (string.Equals(spec.Name, "report show", StringComparison.Ordinal))
            {
                string name = GetArg(args, "name");
                if (!ValidReportNames.Contains(name))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-report-name");
                }
            }
            else if (string.Equals(spec.Name, "approval decide", StringComparison.Ordinal))
            {
                string approvalTarget = GetArg(args, "approval");
                if (RemoteTriageAndReaderService.IsBatchApprovalTarget(approvalTarget))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "batch-approval-forbidden");
                }
                string dec = GetArg(args, "decision");
                if (!ValidApprovalDecisions.Contains(dec))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-decision");
                }
                if (string.Equals(dec, "request-changes", StringComparison.OrdinalIgnoreCase))
                {
                    string fb = GetArg(args, "feedback");
                    if (fb.Length == 0) fb = GetArg(args, "note");
                    if (fb.Length == 0)
                    {
                        return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "feedback-required");
                    }
                }
                else if (string.Equals(dec, "reject", StringComparison.OrdinalIgnoreCase))
                {
                    string rsn = GetArg(args, "reason");
                    if (rsn.Length == 0) rsn = GetArg(args, "note");
                    if (rsn.Length == 0)
                    {
                        return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "reason-required");
                    }
                }
            }
            else if (string.Equals(spec.Name, "owner-action decide", StringComparison.Ordinal))
            {
                string dec = GetArg(args, "decision");
                if (!ValidOwnerActionDecisions.Contains(dec))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-decision");
                }
                if (string.Equals(dec, "done", StringComparison.OrdinalIgnoreCase))
                {
                    string obs = GetArg(args, "observed");
                    if (obs.Length == 0) obs = GetArg(args, "note");
                    if (obs.Length == 0)
                    {
                        return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "observed-required");
                    }
                }
            }
            else if (string.Equals(spec.Name, "device-test decide", StringComparison.Ordinal))
            {
                string dec = GetArg(args, "decision");
                if (!ValidDeviceTestDecisions.Contains(dec))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-decision");
                }
            }
            else if (string.Equals(spec.Name, "ticket attachment", StringComparison.Ordinal))
            {
                string name = GetArg(args, "name");
                if (!RemoteTriageAndReaderService.ValidateSafeFileName(name, out _, out string nameReason))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, nameReason);
                }
            }
            else if (string.Equals(spec.Name, "voice task", StringComparison.Ordinal))
            {
                if (!TryParseVoiceTaskArgs(args, out _, out RemoteCommandResult? voiceError))
                {
                    return voiceError;
                }
            }
            else if (string.Equals(spec.Name, "show", StringComparison.Ordinal))
            {
                string page = GetArg(args, "page");
                if (!string.Equals(page, "external-control", StringComparison.OrdinalIgnoreCase))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "unsupported-page");
                }
            }
            else if (string.Equals(spec.Name, "session attach", StringComparison.Ordinal))
            {
                string sinceRaw = GetArg(args, "since-seq");
                if (sinceRaw.Length > 0 &&
                    (!long.TryParse(sinceRaw, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out long sinceSeq) || sinceSeq < 0))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-since-seq");
                }
            }
            else if (string.Equals(spec.Name, "session input", StringComparison.Ordinal))
            {
                string rawText = args.TryGetValue("text", out string? textVal) ? (textVal ?? "") : "";
                string keyRaw = GetArg(args, "key");
                if (keyRaw.Length > 0 && !RemoteSessionLabPolicy.TryNormalizeSessionKey(keyRaw, out _))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-session-key");
                }
                if (rawText.Length == 0 && keyRaw.Length == 0)
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "input-required");
                }
            }
            else if (string.Equals(spec.Name, "session stop", StringComparison.Ordinal))
            {
                string sessionId = GetArg(args, "session");
                if (string.Equals(sessionId, "*", StringComparison.Ordinal) ||
                    string.Equals(sessionId, "all", StringComparison.OrdinalIgnoreCase))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-session-id");
                }
                string modeRaw = GetArg(args, "mode");
                if (!RemoteSessionLabPolicy.TryNormalizeStopMode(modeRaw, out _))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-stop-mode");
                }
            }
            else if (string.Equals(spec.Name, "lab hold", StringComparison.Ordinal))
            {
                string target = GetArg(args, "target");
                if (!RemoteSessionLabPolicy.IsValidLabTarget(target))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-lab-target");
                }
                string state = GetArg(args, "state").ToLowerInvariant();
                if (!string.Equals(state, "on", StringComparison.Ordinal) &&
                    !string.Equals(state, "off", StringComparison.Ordinal))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-hold-state");
                }
            }
            else if (string.Equals(spec.Name, "skill run", StringComparison.Ordinal))
            {
                foreach (KeyValuePair<string, string> pair in args)
                {
                    if (string.Equals(pair.Key, "confirm-first", StringComparison.OrdinalIgnoreCase) ||
                        string.Equals(pair.Key, "confirm-second", StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }
                    if (ForbiddenReleaseToken.IsMatch(pair.Value ?? ""))
                    {
                        return RemoteCommandResult.Create("", RemoteOutcome.Refused, "one-way-release-forbidden");
                    }
                }
                if (!allowRawShellRemote && RemoteSessionLabPolicy.IsRawShellSkillRequest(args, out string rawReason))
                {
                    return RemoteCommandResult.Create("", RemoteOutcome.Refused, rawReason);
                }
            }
            else if (string.Equals(spec.Name, "build run", StringComparison.Ordinal) ||
                     string.Equals(spec.Name, "script run", StringComparison.Ordinal))
            {
                // Preserve one-way release protections and forbid setup/publish invocations through build/script verbs.
                foreach (KeyValuePair<string, string> pair in args)
                {
                    if (string.Equals(pair.Key, "confirm-first", StringComparison.OrdinalIgnoreCase) ||
                        string.Equals(pair.Key, "confirm-second", StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }
                    if (ForbiddenReleaseToken.IsMatch(pair.Value ?? ""))
                    {
                        return RemoteCommandResult.Create("", RemoteOutcome.Refused, "one-way-release-forbidden");
                    }
                }
            }

            return null;
        }

        private void WriteAudit(
            EnrolledDeviceRecord? device,
            RemoteCommandEnvelope? envelope,
            RemotePermissionDecision? decision,
            RemoteCommandResult result,
            string origin,
            int? callerPid)
        {
            RemoteCommandEnvelope safeEnv = envelope ?? new RemoteCommandEnvelope();
            RemotePermissionDecision safeDecision = decision ?? new RemotePermissionDecision { Verb = safeEnv.Verb };
            RemoteAuditEntry entry = auditLog.BuildEntry(device, safeEnv, safeDecision, result);
            entry.Origin = origin;
            entry.CallerPid = callerPid;
            auditLog.Append(entry);
        }

        private async Task<RemoteCommandResult> ExecuteBuildRunAsync(string reqId, Dictionary<string, string> args, CancellationToken ct)
        {
            string project = GetArg(args, "project");
            RemoteBuildProgressTracker? tracker = options.BuildTracker;
            if (tracker == null)
            {
                return FromHook(reqId, await hooks.RunBuildAsync(project, args, ct).ConfigureAwait(false));
            }

            string buildId = tracker.NewBuildId();
            tracker.Report(buildId, project, RemoteBuildProgressTracker.StageQueued);
            args["build-id"] = buildId;
            RemoteHookExecutionResult hookResult;
            try
            {
                hookResult = await hooks.RunBuildAsync(project, args, ct).ConfigureAwait(false);
            }
            catch (Exception ex)
            {
                tracker.Report(buildId, project, RemoteBuildProgressTracker.StageFailed, ex.GetType().Name);
                throw;
            }
            if (hookResult.Outcome != RemoteOutcome.Done)
            {
                tracker.Report(buildId, project, RemoteBuildProgressTracker.StageFailed, hookResult.Reason);
            }

            string data = hookResult.DataJson ?? "";
            System.Text.Json.Nodes.JsonObject merged;
            try
            {
                merged = (data.Length > 0 ? System.Text.Json.Nodes.JsonNode.Parse(data) as System.Text.Json.Nodes.JsonObject : null)
                    ?? new System.Text.Json.Nodes.JsonObject();
            }
            catch (JsonException)
            {
                merged = new System.Text.Json.Nodes.JsonObject();
            }
            merged["buildId"] = buildId;
            merged["buildStage"] = tracker.GetStage(buildId);
            return RemoteCommandResult.Create(reqId, hookResult.Outcome, hookResult.Reason, merged.ToJsonString(RemoteJson.Options));
        }

        /// <summary>
        /// CANONR-1073: the delivered debug APK of a ready build as chunked Base64, in the ticket attachment chunk shape,
        /// with the .sha256 sidecar value inline on the final chunk. Release or non-debug outputs are refused (Invariant 4).
        /// </summary>
        private RemoteCommandResult ExecuteBuildArtifact(string reqId, Dictionary<string, string> args)
        {
            string project = GetArg(args, "project");
            string buildId = GetArg(args, "build");
            RemoteBuildProgressTracker? tracker = options.BuildTracker;
            if (tracker == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Refused, "build-tracking-off");
            }

            long offset = 0;
            string offsetRaw = GetArg(args, "offset");
            if (offsetRaw.Length > 0 &&
                (!long.TryParse(offsetRaw, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out offset) || offset < 0))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-offset");
            }
            int maxBytes = RemoteTriageAndReaderService.MaxAttachmentChunkRawBytes;
            string maxRaw = GetArg(args, "max-bytes");
            if (maxRaw.Length > 0)
            {
                if (!int.TryParse(maxRaw, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out int parsedMax) || parsedMax < 1)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-max-bytes");
                }
                maxBytes = Math.Min(parsedMax, RemoteTriageAndReaderService.MaxAttachmentChunkRawBytes);
            }

            if (!tracker.TryGetReadyArtifact(buildId, project, out string artifactPath))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "target-missing");
            }
            string name = Path.GetFileName(artifactPath);
            if (!RemoteBuildProgressTracker.IsDebugApkName(name))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Refused, "release-artifact-refused");
            }
            if (!File.Exists(artifactPath))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "target-missing");
            }

            byte[] allBytes = RemoteFileIo.ReadAllBytesShared(artifactPath);
            if (offset > allBytes.LongLength)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-offset");
            }
            string sha256 = Convert.ToHexString(SHA256.HashData(allBytes)).ToLowerInvariant();
            string sidecarPath = artifactPath + ".sha256";
            if (File.Exists(sidecarPath))
            {
                string sidecarText = File.ReadAllText(sidecarPath).Trim();
                string declared = sidecarText.Split(new[] { ' ', '\t', '\r', '\n', '*' }, StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? "";
                if (!string.Equals(declared, sha256, StringComparison.OrdinalIgnoreCase))
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.Failed, "sidecar-mismatch");
                }
            }

            int start = (int)offset;
            int length = (int)Math.Min(maxBytes, allBytes.LongLength - start);
            string dataBase64 = Convert.ToBase64String(allBytes, start, length);
            bool hasMore = start + length < allBytes.Length;
            var payload = new
            {
                project,
                build = buildId,
                name,
                mimeType = "application/vnd.android.package-archive",
                kind = "apk",
                totalBytes = allBytes.LongLength,
                offset = start,
                length,
                hasMore,
                truncated = hasMore,
                sha256,
                dataBase64,
                sidecarName = name + ".sha256",
                sidecarSha256 = hasMore ? null : sha256,
            };
            return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        private static RemoteCommandResult FromHook(string reqId, RemoteHookExecutionResult hookResult)
        {
            return RemoteCommandResult.Create(reqId, hookResult.Outcome, hookResult.Reason, hookResult.DataJson);
        }

        private static RemoteCommandResult FromCliResult(string reqId, PortfolioCliResult cli)
        {
            if (cli.Success)
            {
                var payload = new { output = TruncateUtf8(cli.Output ?? "", 32768) };
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
            }
            string reason = string.IsNullOrWhiteSpace(cli.Message) ? "command-failed" : cli.Message;
            return RemoteCommandResult.Create(reqId, RemoteOutcome.Failed, RemoteRedactor.RedactText(reason));
        }

        private static RemoteCommandResult ClampResultData(RemoteCommandResult result)
        {
            if (string.IsNullOrEmpty(result.Data)) return result;
            if (Encoding.UTF8.GetByteCount(result.Data) <= RemoteWireFraming.MaxCommandPayloadBytes) return result;
            return RemoteCommandResult.Create(result.RequestId, RemoteOutcome.Refused, "response-too-large");
        }

        private static Dictionary<string, string> NormalizeArgsDictionary(IDictionary<string, string>? args)
        {
            var copy = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (args == null) return copy;
            foreach (KeyValuePair<string, string> pair in args)
            {
                copy[pair.Key ?? ""] = pair.Value ?? "";
            }
            return copy;
        }

        private static string GetArg(Dictionary<string, string> args, string name)
        {
            return args.TryGetValue(name, out string? value) ? (value ?? "").Trim() : "";
        }

        private sealed class ParsedVoiceTask
        {
            public string Text = "", EffectiveText = "", Project = "", PacketId = "", TaskType = "", EffectiveSlugPrefix = "", Language = "", AudioFileName = "", AudioMimeType = "", AudioSha256 = "";
            public bool VoiceOnly, Pin;
            public byte[]? AudioBytes;
        }

        private static bool TryParseOptionalBool(string raw, out bool value)
        {
            value = false;
            if (raw.Length == 0) return true;
            if (string.Equals(raw, "true", StringComparison.OrdinalIgnoreCase)) { value = true; return true; }
            return string.Equals(raw, "false", StringComparison.OrdinalIgnoreCase);
        }

        private static bool TryParseVoiceTaskArgs(Dictionary<string, string> args, out ParsedVoiceTask? parsed, out RemoteCommandResult? error)
        {
            parsed = null; error = null;
            string text = GetArg(args, "text"), project = GetArg(args, "project"), packetId = GetArg(args, "packetId");
            string taskType = GetArg(args, "taskType"), slugPrefix = GetArg(args, "slugPrefix"), language = GetArg(args, "language");
            string audioFileName = GetArg(args, "audioFileName"), audioMimeType = GetArg(args, "audioMimeType");
            string audioSha256 = GetArg(args, "audioSha256"), audioBase64 = GetArg(args, "audioBase64");
            if (!TryParseOptionalBool(GetArg(args, "voiceOnly"), out bool voiceOnly)) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-voice-only"); return false; }
            if (!TryParseOptionalBool(GetArg(args, "pin"), out bool pin)) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-pin"); return false; }
            if (taskType.Length > 0 && !ValidVoiceTaskTypes.Contains(taskType)) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-task-type"); return false; }
            if (slugPrefix.Length > 0 && !ValidVoiceSlugPrefixes.Contains(slugPrefix)) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-slug-prefix"); return false; }
            if (language.Length > 0 && !LanguageTagPattern.IsMatch(language)) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-language"); return false; }
            string effectiveSlugPrefix = slugPrefix.Length > 0 ? slugPrefix.ToLowerInvariant()
                : string.Equals(taskType, "hotfix", StringComparison.OrdinalIgnoreCase) ? "hotfix-"
                : string.Equals(taskType, "bug", StringComparison.OrdinalIgnoreCase) ? "bugfix-" : "";

            bool hasAnyAudio = audioFileName.Length > 0 || audioMimeType.Length > 0 || audioSha256.Length > 0 || audioBase64.Length > 0;
            string cleanName = "";
            byte[]? audioBytes = null;
            if (hasAnyAudio)
            {
                if (audioFileName.Length == 0) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "missing-arg-audioFileName"); return false; }
                if (!RemoteTriageAndReaderService.ValidateSafeFileName(audioFileName, out cleanName, out string nameReason)) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, nameReason); return false; }
                if (cleanName.Length > 128) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-audio-file-name"); return false; }
                if (audioMimeType.Length > 0 && (!audioMimeType.StartsWith("audio/", StringComparison.OrdinalIgnoreCase) || audioMimeType.Length > 100 || audioMimeType.Any(c => c <= 0x20 || char.IsWhiteSpace(c) || char.IsControl(c))))
                { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-audio-mime-type"); return false; }
                if (audioBase64.Length == 0) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "missing-arg-audioBase64"); return false; }
                if (audioBase64.Length > MaxAudioBase64Length) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "audio-too-large"); return false; }
                try { audioBytes = Convert.FromBase64String(audioBase64); }
                catch (FormatException) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-audio-base64"); return false; }
                if (audioBytes.Length == 0) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "empty-audio"); return false; }
                if (audioBytes.Length > RemoteWireFraming.MaxCommandPayloadBytes) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "audio-too-large"); return false; }
                if (audioSha256.Length == 0) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "missing-arg-audioSha256"); return false; }
                if (!AudioSha256Pattern.IsMatch(audioSha256)) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "invalid-audio-sha256"); return false; }
                string actualSha256 = Convert.ToHexStringLower(SHA256.HashData(audioBytes));
                if (!string.Equals(actualSha256, audioSha256.ToLowerInvariant(), StringComparison.Ordinal)) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "audio-sha256-mismatch"); return false; }
            }
            if (voiceOnly && !hasAnyAudio) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "audio-required-for-voice-only"); return false; }
            if (!voiceOnly && text.Length == 0) { error = RemoteCommandResult.Create("", RemoteOutcome.BadArgument, "missing-arg-text"); return false; }
            string effectiveText = text.Length > 0 ? text : "Voice note (audio-only, no transcript). Attachment: " + cleanName
                + (language.Length > 0 ? $" [language: {language}]" : "") + (packetId.Length > 0 ? $" [packet: {packetId}]" : "");
            parsed = new ParsedVoiceTask
            {
                Text = text, EffectiveText = effectiveText, Project = project, PacketId = packetId, VoiceOnly = voiceOnly,
                Pin = pin, TaskType = taskType, EffectiveSlugPrefix = effectiveSlugPrefix, Language = language,
                AudioFileName = cleanName, AudioMimeType = audioMimeType, AudioSha256 = audioSha256.ToLowerInvariant(), AudioBytes = audioBytes,
            };
            return true;
        }

        private static (string TicketId, string Project) ParseDraftedTicketId(string? output, string fallbackProject)
        {
            string text = output ?? "";
            Match drafted = DraftedTicketPattern.Match(text);
            if (drafted.Success)
            {
                string proj = drafted.Groups["proj"].Value;
                return (proj + ":" + drafted.Groups["id"].Value, proj);
            }
            Match fallback = FallbackTicketIdPattern.Match(text);
            if (fallback.Success)
            {
                string proj = fallback.Groups["proj"].Success ? fallback.Groups["proj"].Value : fallbackProject;
                return (proj + ":" + fallback.Groups["id"].Value, proj);
            }
            return ("", fallbackProject);
        }

        private static string BuildVoiceSlug(string text, string slugPrefix, string audioFileName, string packetId)
        {
            if (text.Length > 0)
            {
                // Delegate text naming to spec-draft.ps1 (ConvertTo-SlugFromText transliterates Cyrillic
                // and falls back to a timestamp when no words remain), matching VoiceTaskSubmissionService.SlugFor.
                return slugPrefix;
            }
            string raw = BuildSlug(Path.GetFileNameWithoutExtension(audioFileName));
            string baseSlug = (raw.Length == 0 || string.Equals(raw, "voice-task", StringComparison.Ordinal)) ? "voice-note" : "voice-" + raw;
            if (packetId.Length > 0)
            {
                string suffix = BuildSlug(packetId);
                if (suffix.Length > 16) suffix = suffix.Substring(suffix.Length - 16).TrimStart('-');
                if (suffix.Length > 0) baseSlug = baseSlug + "-" + suffix;
            }
            if (slugPrefix.Length > 0 && !baseSlug.StartsWith(slugPrefix, StringComparison.Ordinal))
            {
                baseSlug = slugPrefix + baseSlug;
            }
            return baseSlug.Length > 56 ? baseSlug.Substring(0, 56).TrimEnd('-') : baseSlug;
        }

        private static string BuildSlug(string text)
        {
            var sb = new StringBuilder();
            bool lastDash = false;
            foreach (char c in (text ?? "").ToLowerInvariant())
            {
                if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))
                {
                    sb.Append(c);
                    lastDash = false;
                }
                else if (!lastDash && sb.Length > 0)
                {
                    sb.Append('-');
                    lastDash = true;
                }
                if (sb.Length >= 40) break;
            }
            return sb.ToString().Trim('-');
        }

        private static string TruncateUtf8(string text, int maxBytes)
        {
            if (string.IsNullOrEmpty(text)) return "";
            if (Encoding.UTF8.GetByteCount(text) <= maxBytes) return text;
            int len = Math.Min(text.Length, maxBytes);
            while (len > 0 && Encoding.UTF8.GetByteCount(text.Substring(0, len)) > maxBytes)
            {
                len = Math.Max(0, len - 16);
            }
            return text.Substring(0, len);
        }

        private sealed class MergedQueueRowDto
        {
            public string repo { get; set; } = "";
            public string id { get; set; } = "";
            public string target { get; set; } = "";
            public string? title { get; set; }
            public string status { get; set; } = "";
            public string package { get; set; } = "";
            public bool isHeld { get; set; }
            public bool isPinned { get; set; }
            public bool isRunnable { get; set; }
            public int? complexity { get; set; }
            public int priority { get; set; } = 50;
            public string? blockerSummary { get; set; }
        }

        private sealed class CatalogTicketMeta
        {
            public string Id { get; set; } = "";
            public string Title { get; set; } = "";
            public string Status { get; set; } = "";
            public string Package { get; set; } = "";
            public int Priority { get; set; } = 50;
            public int? Complexity { get; set; }
            public string? BlockerSummary { get; set; }
        }

        private sealed class RepoQueueCatalogMeta
        {
            public int? CurrentRelease { get; set; }
            public List<string> OrderedIds { get; } = new List<string>();
            public Dictionary<string, string> PackageById { get; } = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            public Dictionary<string, CatalogTicketMeta> CatalogById { get; } = new Dictionary<string, CatalogTicketMeta>(StringComparer.OrdinalIgnoreCase);
        }

        private static string FormatQueuePackageLabel(long package)
        {
            if (package <= 0) return "";
            if (package == PortfolioQueueRow.Unscheduled) return "--";
            return "Package " + package.ToString(System.Globalization.CultureInfo.InvariantCulture);
        }

        private static string FormatRawPackageString(string? raw)
        {
            string trimmed = (raw ?? "").Trim();
            if (trimmed.Length == 0 || string.Equals(trimmed, "--", StringComparison.Ordinal)) return trimmed;
            if (int.TryParse(trimmed, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out int num) && num > 0)
            {
                return "Package " + num.ToString(System.Globalization.CultureInfo.InvariantCulture);
            }
            return trimmed;
        }

        private static RepoQueueCatalogMeta ReadRepoQueueCatalogMeta(string repoPath)
        {
            var meta = new RepoQueueCatalogMeta();
            var seenOrdered = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            string planDir = Path.Combine(repoPath, "PLAN");
            string rqPath = Path.Combine(planDir, "RELEASE_QUEUE.md");
            if (File.Exists(rqPath))
            {
                try
                {
                    string currentPkg = "";
                    string rqText = RemoteFileIo.ReadAllTextShared(rqPath);
                    foreach (string rawLine in rqText.Split(new[] { "\r\n", "\n" }, StringSplitOptions.None))
                    {
                        Match relMatch = CurrentReleaseMarkerPattern.Match(rawLine);
                        if (relMatch.Success && int.TryParse(relMatch.Groups[1].Value, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out int rel))
                        {
                            meta.CurrentRelease = rel;
                            continue;
                        }
                        string trimmed = rawLine.Trim();
                        if (trimmed.Length == 0 || trimmed.StartsWith("#", StringComparison.Ordinal)) continue;
                        if (Regex.IsMatch(trimmed, @"^\d+$"))
                        {
                            currentPkg = "Package " + trimmed;
                            continue;
                        }
                        if (string.Equals(trimmed, "--", StringComparison.Ordinal))
                        {
                            currentPkg = "--";
                            continue;
                        }
                        if (trimmed.StartsWith("ticket", StringComparison.OrdinalIgnoreCase) && trimmed.Contains("status", StringComparison.OrdinalIgnoreCase))
                        {
                            continue;
                        }
                        Match idMatch = ReleaseQueueRowIdPattern.Match(trimmed);
                        if (idMatch.Success)
                        {
                            string id = idMatch.Groups["id"].Value;
                            if (!string.IsNullOrEmpty(currentPkg)) meta.PackageById[id] = currentPkg;
                            if (seenOrdered.Add(id)) meta.OrderedIds.Add(id);
                        }
                    }
                }
                catch
                {
                    // Fail-soft on unreadable RELEASE_QUEUE.md.
                }
            }

            string catalogPath = Path.Combine(planDir, "spec-catalog.jsonl");
            if (File.Exists(catalogPath))
            {
                try
                {
                    string catText = RemoteFileIo.ReadAllTextShared(catalogPath);
                    foreach (string rawLine in catText.Split(new[] { "\r\n", "\n" }, StringSplitOptions.RemoveEmptyEntries))
                    {
                        string line = rawLine.Trim();
                        if (line.Length == 0) continue;
                        try
                        {
                            using JsonDocument doc = JsonDocument.Parse(line);
                            JsonElement el = doc.RootElement;
                            if (el.ValueKind != JsonValueKind.Object) continue;
                            string id = el.TryGetProperty("id", out JsonElement idEl) && idEl.ValueKind == JsonValueKind.String ? (idEl.GetString() ?? "").Trim() : "";
                            if (id.Length == 0) continue;
                            string title = el.TryGetProperty("title", out JsonElement tEl) && tEl.ValueKind == JsonValueKind.String ? (tEl.GetString() ?? "").Trim() : "";
                            string name = el.TryGetProperty("name", out JsonElement nEl) && nEl.ValueKind == JsonValueKind.String ? (nEl.GetString() ?? "").Trim() : "";
                            string status = el.TryGetProperty("status", out JsonElement sEl) && sEl.ValueKind == JsonValueKind.String ? (sEl.GetString() ?? "").Trim() : "";
                            string pkg = el.TryGetProperty("package", out JsonElement pEl)
                                ? (pEl.ValueKind == JsonValueKind.String ? (pEl.GetString() ?? "").Trim() : pEl.GetRawText().Trim())
                                : "";
                            int priority = el.TryGetProperty("priority", out JsonElement prEl) && prEl.ValueKind == JsonValueKind.Number && prEl.TryGetInt32(out int prVal) ? prVal : 50;
                            string statusNote = el.TryGetProperty("statusNote", out JsonElement snEl) && snEl.ValueKind == JsonValueKind.String ? (snEl.GetString() ?? "").Trim() : "";
                            int? complexity = null;
                            if (el.TryGetProperty("complexity", out JsonElement cxEl))
                            {
                                if (cxEl.ValueKind == JsonValueKind.Number && cxEl.TryGetInt32(out int cxInt)) complexity = cxInt;
                                else if (cxEl.ValueKind == JsonValueKind.String)
                                {
                                    Match cxm = ComplexityGradePattern.Match(cxEl.GetString() ?? "");
                                    if (cxm.Success && int.TryParse(cxm.Groups[1].Value, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out int parsedCx))
                                    {
                                        complexity = parsedCx;
                                    }
                                }
                            }
                            string? blockerSummary = (status.StartsWith("Block", StringComparison.OrdinalIgnoreCase) && statusNote.Length > 0)
                                ? statusNote
                                : null;
                            meta.CatalogById[id] = new CatalogTicketMeta
                            {
                                Id = id,
                                Title = title.Length > 0 ? title : (name.Length > 0 ? name : id),
                                Status = status,
                                Package = pkg,
                                Priority = priority,
                                Complexity = complexity,
                                BlockerSummary = blockerSummary,
                            };
                            if (seenOrdered.Add(id)) meta.OrderedIds.Add(id);
                        }
                        catch
                        {
                            // Skip malformed JSONL line.
                        }
                    }
                }
                catch
                {
                    // Fail-soft on unreadable spec-catalog.jsonl.
                }
            }

            return meta;
        }

        private static (string? PlatformOverlay, bool? SupportsAndroidBuild) ReadRepoPlatformEligibility(string repoPath)
        {
            string? platformOverlay = null;
            bool? supportsAndroidBuild = null;

            string profilePath = Path.Combine(repoPath, ".sza-profile.json");
            if (File.Exists(profilePath))
            {
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(RemoteFileIo.ReadAllTextShared(profilePath));
                    if (doc.RootElement.ValueKind == JsonValueKind.Object &&
                        doc.RootElement.TryGetProperty("android", out JsonElement androidEl) &&
                        androidEl.ValueKind == JsonValueKind.Object)
                    {
                        supportsAndroidBuild = true;
                        platformOverlay = "android";
                    }
                }
                catch
                {
                    // Fail-soft on unreadable .sza-profile.json.
                }
            }

            string canonPath = Path.Combine(repoPath, ".sza-canon.json");
            if (File.Exists(canonPath))
            {
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(RemoteFileIo.ReadAllTextShared(canonPath));
                    if (doc.RootElement.ValueKind == JsonValueKind.Object)
                    {
                        string role = doc.RootElement.TryGetProperty("role", out JsonElement roleEl) && roleEl.ValueKind == JsonValueKind.String
                            ? (roleEl.GetString() ?? "").Trim().ToLowerInvariant()
                            : "";
                        var overlays = new List<string>();
                        if (doc.RootElement.TryGetProperty("overlay", out JsonElement ovEl))
                        {
                            if (ovEl.ValueKind == JsonValueKind.Array)
                            {
                                foreach (JsonElement item in ovEl.EnumerateArray())
                                {
                                    if (item.ValueKind == JsonValueKind.String)
                                    {
                                        string v = (item.GetString() ?? "").Trim().ToLowerInvariant();
                                        if (v.Length > 0) overlays.Add(v);
                                    }
                                }
                            }
                            else if (ovEl.ValueKind == JsonValueKind.String)
                            {
                                string v = (ovEl.GetString() ?? "").Trim().ToLowerInvariant();
                                if (v.Length > 0) overlays.Add(v);
                            }
                        }

                        bool hasAndroid = overlays.Any(o =>
                            o == "a" || o == "android" || o == "android-app" || o == "android-companion" || o == "wear" || o == "wear-os");
                        if (hasAndroid)
                        {
                            supportsAndroidBuild = true;
                            if (platformOverlay == null)
                            {
                                platformOverlay = overlays.Any(o => o == "wear" || o == "wear-os") ? "wear-os" : "android";
                            }
                        }
                        else if (supportsAndroidBuild == null)
                        {
                            if (role == "canon-home")
                            {
                                platformOverlay = "canon-home";
                                supportsAndroidBuild = false;
                            }
                            else if (overlays.Any(o => o == "w" || o == "windows" || o == "windows-desktop" || o == "windows-store"))
                            {
                                platformOverlay = "windows-desktop";
                                supportsAndroidBuild = false;
                            }
                            else if (overlays.Any(o => o == "s" || o == "web" || o == "web-site"))
                            {
                                platformOverlay = "web-site";
                                supportsAndroidBuild = false;
                            }
                            else if (overlays.Any(o => o == "e" || o == "browser-extension"))
                            {
                                platformOverlay = "browser-extension";
                                supportsAndroidBuild = false;
                            }
                        }
                    }
                }
                catch
                {
                    // Fail-soft on unreadable .sza-canon.json.
                }
            }

            return (platformOverlay, supportsAndroidBuild);
        }
    }
}
