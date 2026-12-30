#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Configuration options for <see cref="FileDoSessionSyncCoordinator"/>.
    /// </summary>
    public sealed class FileDoSessionSyncOptions
    {
        public TimeSpan BasePollInterval { get; set; } = TimeSpan.FromSeconds(2);
        public TimeSpan MaxBackoffInterval { get; set; } = TimeSpan.FromSeconds(30);
        public TimeSpan HostOutputPollInterval { get; set; } = TimeSpan.FromMilliseconds(250);
        public int OutputReadMaxBytes { get; set; } = 65536;
        public bool EnableHostBackgroundPolling { get; set; } = true;
        public string DefaultSender { get; set; } = "owner";
        public TimeSpan DefaultStopGrace { get; set; } = TimeSpan.FromSeconds(5);
        public Func<string, string?>? ProjectKeyResolver { get; set; }
        public Func<FileDoSessionRecord, TerminalSessionType>? SessionTypeClassifier { get; set; }
        public int MaxInitialReplayChunks { get; set; } = 32;
    }

    /// <summary>
    /// Immutable outcome of a single <see cref="FileDoSessionSyncCoordinator.SyncOnceAsync"/> pass.
    /// </summary>
    public sealed class FileDoSessionSyncResult
    {
        public FileDoSessionSyncResult(
            bool ok,
            bool skippedForBackoff,
            bool hostRunning,
            int discoveredCount,
            int attachedCount,
            int updatedCount,
            int consecutiveFailures,
            TimeSpan nextRetryDelay,
            string reason,
            string error,
            DateTimeOffset syncedAtUtc)
        {
            Ok = ok;
            SkippedForBackoff = skippedForBackoff;
            HostRunning = hostRunning;
            DiscoveredCount = discoveredCount;
            AttachedCount = attachedCount;
            UpdatedCount = updatedCount;
            ConsecutiveFailures = consecutiveFailures;
            NextRetryDelay = nextRetryDelay;
            Reason = reason ?? string.Empty;
            Error = error ?? string.Empty;
            SyncedAtUtc = syncedAtUtc;
        }

        public bool Ok { get; }
        public bool SkippedForBackoff { get; }
        public bool HostRunning { get; }
        public int DiscoveredCount { get; }
        public int AttachedCount { get; }
        public int UpdatedCount { get; }
        public int ConsecutiveFailures { get; }
        public TimeSpan NextRetryDelay { get; }
        public string Reason { get; }
        public string Error { get; }
        public DateTimeOffset SyncedAtUtc { get; }
    }

    /// <summary>
    /// Point-in-time health snapshot of <see cref="FileDoSessionSyncCoordinator"/>.
    /// </summary>
    public sealed class FileDoSessionSyncStatus
    {
        public FileDoSessionSyncStatus(
            bool isRunning,
            bool hostAvailable,
            bool hostRunning,
            int consecutiveFailures,
            DateTimeOffset? lastSyncAtUtc,
            DateTimeOffset? nextPollAtUtc,
            string lastErrorReason,
            string lastError)
        {
            IsRunning = isRunning;
            HostAvailable = hostAvailable;
            HostRunning = hostRunning;
            ConsecutiveFailures = consecutiveFailures;
            LastSyncAtUtc = lastSyncAtUtc;
            NextPollAtUtc = nextPollAtUtc;
            LastErrorReason = lastErrorReason ?? string.Empty;
            LastError = lastError ?? string.Empty;
        }

        public bool IsRunning { get; }
        public bool HostAvailable { get; }
        public bool HostRunning { get; }
        public int ConsecutiveFailures { get; }
        public DateTimeOffset? LastSyncAtUtc { get; }
        public DateTimeOffset? NextPollAtUtc { get; }
        public string LastErrorReason { get; }
        public string LastError { get; }
    }

    /// <summary>
    /// Pure-.NET coordinator reconciling all shared FileDO host sessions into
    /// <see cref="TerminalSessionManager"/> regardless of starter, reattaching across restarts
    /// from byte offset 0 without duplicating tabs, mapping authoritative host states into
    /// <see cref="SessionStateDetector"/>, and backing off gracefully when unavailable.
    /// Zero WPF dependencies, zero listening network ports (Invariant 11).
    /// </summary>
    public sealed class FileDoSessionSyncCoordinator : IDisposable
    {
        private sealed class HostSubscriptionEntry
        {
            public HostSubscriptionEntry(string hostSessionId, string sessionId, IFileDoManagedHost host)
            {
                HostSessionId = hostSessionId;
                SessionId = sessionId;
                Host = host;
            }

            public string HostSessionId { get; }
            public string SessionId { get; }
            public IFileDoManagedHost Host { get; }
        }

        private readonly IFileDoSessionHostClient _client;
        private readonly TerminalSessionManager _sessionManager;
        private readonly SessionStateDetector? _stateDetector;
        private readonly FileDoSessionSyncOptions _options;
        private readonly Func<DateTimeOffset> _clock;
        private readonly object _stateLock = new object();
        private readonly SemaphoreSlim _syncGate = new SemaphoreSlim(1, 1);
        private readonly Dictionary<string, HostSubscriptionEntry> _subscriptions =
            new Dictionary<string, HostSubscriptionEntry>(StringComparer.Ordinal);
        private readonly Dictionary<string, string> _sessionIdByHostId =
            new Dictionary<string, string>(StringComparer.Ordinal);

        private Func<string, string?>? _projectKeyResolver;
        private Timer? _pollTimer;
        private CancellationTokenSource? _lifecycleCts;
        private bool _isRunning;
        private bool _hostAvailable;
        private bool _hostRunning;
        private int _consecutiveFailures;
        private DateTimeOffset? _lastSyncAtUtc;
        private DateTimeOffset? _nextPollAtUtc;
        private string _lastErrorReason = string.Empty;
        private string _lastError = string.Empty;
        private bool _disposed;

        public FileDoSessionSyncCoordinator(
            IFileDoSessionHostClient client,
            TerminalSessionManager sessionManager,
            SessionStateDetector? stateDetector = null,
            FileDoSessionSyncOptions? options = null,
            Func<DateTimeOffset>? clock = null)
        {
            _client = client ?? throw new ArgumentNullException(nameof(client));
            _sessionManager = sessionManager ?? throw new ArgumentNullException(nameof(sessionManager));
            _stateDetector = stateDetector;
            _options = options ?? new FileDoSessionSyncOptions();
            _clock = clock ?? (() => DateTimeOffset.UtcNow);
            _projectKeyResolver = _options.ProjectKeyResolver;
        }

        public Func<string, string?>? ProjectKeyResolver
        {
            get { lock (_stateLock) { return _projectKeyResolver; } }
            set { lock (_stateLock) { _projectKeyResolver = value; } }
        }

        public event EventHandler<FileDoSessionSyncResult>? SyncCompleted;
        public event EventHandler<TerminalSession>? HostSessionAttached;
        public event EventHandler<TerminalSession>? HostSessionMetadataUpdated;
        public event EventHandler<FileDoMessageDeliveryFeedback>? MessageDelivered;

        /// <summary>
        /// Registers a host-backed session that was started directly by PQShell so delivery
        /// feedback, host-state events, and initial authoritative badge state are wired
        /// immediately without waiting for the next poll cycle.
        /// </summary>
        public void RegisterLaunchedHostSession(
            TerminalSession session,
            IFileDoManagedHost host,
            FileDoSessionRecord? initialRecord = null)
        {
            if (session == null)
            {
                throw new ArgumentNullException(nameof(session));
            }
            if (host == null)
            {
                throw new ArgumentNullException(nameof(host));
            }

            string hostId = !string.IsNullOrWhiteSpace(initialRecord?.Id)
                ? initialRecord.Id.Trim()
                : (!string.IsNullOrWhiteSpace(host.HostSessionId)
                    ? host.HostSessionId.Trim()
                    : (session.Metadata.HostSessionId ?? string.Empty).Trim());
            if (hostId.Length == 0)
            {
                return;
            }

            EnsureHostSubscribed(hostId, session.SessionId, host);
            if (initialRecord != null)
            {
                ApplyAuthoritativeStateFromRecord(session.SessionId, initialRecord, _clock());
            }
        }

        public FileDoSessionSyncStatus GetStatus()
        {
            lock (_stateLock)
            {
                return new FileDoSessionSyncStatus(
                    _isRunning,
                    _hostAvailable,
                    _hostRunning,
                    _consecutiveFailures,
                    _lastSyncAtUtc,
                    _nextPollAtUtc,
                    _lastErrorReason,
                    _lastError);
            }
        }

        public void Start()
        {
            Timer timer;
            lock (_stateLock)
            {
                if (_disposed || _isRunning)
                {
                    return;
                }

                _isRunning = true;
                _lifecycleCts = new CancellationTokenSource();
                timer = new Timer(OnPollTimerTick, null, TimeSpan.Zero, Timeout.InfiniteTimeSpan);
                _pollTimer = timer;
            }
        }

        public void Stop()
        {
            Timer? timer;
            CancellationTokenSource? cts;
            lock (_stateLock)
            {
                if (!_isRunning && _pollTimer == null && _lifecycleCts == null)
                {
                    return;
                }

                _isRunning = false;
                timer = _pollTimer;
                _pollTimer = null;
                cts = _lifecycleCts;
                _lifecycleCts = null;
            }

            SafeCancel(cts);
            SafeDispose(timer);
            SafeDispose(cts);
        }

        public async Task<FileDoSessionSyncResult> SyncOnceAsync(
            bool force = false,
            CancellationToken cancellationToken = default)
        {
            bool gateEntered = false;
            try
            {
                await _syncGate.WaitAsync(cancellationToken).ConfigureAwait(false);
                gateEntered = true;
            }
            catch (ObjectDisposedException)
            {
                return CreateFailureResult(
                    skippedForBackoff: false,
                    reason: "disposed",
                    error: "Session sync coordinator is disposed.",
                    nowUtc: _clock(),
                    nextDelay: TimeSpan.Zero,
                    failures: GetConsecutiveFailures());
            }

            try
            {
                DateTimeOffset now = _clock();
                lock (_stateLock)
                {
                    if (_disposed)
                    {
                        return new FileDoSessionSyncResult(
                            ok: false,
                            skippedForBackoff: false,
                            hostRunning: false,
                            discoveredCount: 0,
                            attachedCount: 0,
                            updatedCount: 0,
                            consecutiveFailures: _consecutiveFailures,
                            nextRetryDelay: TimeSpan.Zero,
                            reason: "disposed",
                            error: "Session sync coordinator is disposed.",
                            syncedAtUtc: now);
                    }

                    if (!force && _nextPollAtUtc.HasValue && now < _nextPollAtUtc.Value)
                    {
                        TimeSpan remaining = _nextPollAtUtc.Value - now;
                        return new FileDoSessionSyncResult(
                            ok: false,
                            skippedForBackoff: true,
                            hostRunning: _hostRunning,
                            discoveredCount: 0,
                            attachedCount: 0,
                            updatedCount: 0,
                            consecutiveFailures: _consecutiveFailures,
                            nextRetryDelay: remaining,
                            reason: _lastErrorReason.Length > 0 ? _lastErrorReason : "backoff",
                            error: _lastError,
                            syncedAtUtc: now);
                    }
                }

                FileDoSessionListResult listResult;
                try
                {
                    listResult = await _client.ListSessionsAsync(includeAll: true, cancellationToken)
                        .ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    throw;
                }
                catch (Exception ex)
                {
                    return RecordFailure(now, "sync-exception", ex.Message);
                }

                if (!listResult.Ok)
                {
                    string reason = string.IsNullOrWhiteSpace(listResult.Reason) ? "host-unavailable" : listResult.Reason;
                    string error = string.IsNullOrWhiteSpace(listResult.Error) ? "FileDO session host is unavailable." : listResult.Error;
                    return RecordFailure(now, reason, error);
                }

                TimeSpan baseInterval = GetEffectiveBaseInterval();
                lock (_stateLock)
                {
                    _consecutiveFailures = 0;
                    _hostAvailable = true;
                    _hostRunning = listResult.HostRunning;
                    _lastSyncAtUtc = now;
                    _nextPollAtUtc = now + baseInterval;
                    _lastErrorReason = string.Empty;
                    _lastError = string.Empty;
                }

                int discoveredCount = 0;
                int attachedCount = 0;
                int updatedCount = 0;
                IReadOnlyList<FileDoSessionRecord> records = listResult.Sessions ?? Array.Empty<FileDoSessionRecord>();

                for (int i = 0; i < records.Count; i++)
                {
                    FileDoSessionRecord? record = records[i];
                    if (record == null || string.IsNullOrWhiteSpace(record.Id))
                    {
                        continue;
                    }

                    discoveredCount++;
                    string hostId = record.Id.Trim();

                    TerminalSession? existing = FindExistingHostSession(hostId);
                    if (existing == null)
                    {
                        TerminalSession? attached = await AttachNewHostSessionAsync(record, now, cancellationToken)
                            .ConfigureAwait(false);
                        if (attached != null)
                        {
                            attachedCount++;
                            RaiseHostSessionAttached(attached);
                        }
                    }
                    else
                    {
                        bool changed = await UpdateExistingHostSessionAsync(existing, record, now, cancellationToken)
                            .ConfigureAwait(false);
                        if (changed)
                        {
                            updatedCount++;
                            RaiseHostSessionMetadataUpdated(existing);
                        }
                    }
                }

                var result = new FileDoSessionSyncResult(
                    ok: true,
                    skippedForBackoff: false,
                    hostRunning: listResult.HostRunning,
                    discoveredCount: discoveredCount,
                    attachedCount: attachedCount,
                    updatedCount: updatedCount,
                    consecutiveFailures: 0,
                    nextRetryDelay: baseInterval,
                    reason: string.Empty,
                    error: string.Empty,
                    syncedAtUtc: now);
                RaiseSyncCompleted(result);
                return result;
            }
            finally
            {
                if (gateEntered)
                {
                    try
                    {
                        _syncGate.Release();
                    }
                    catch (ObjectDisposedException)
                    {
                        // Coordinator disposed during active sync.
                    }
                }
            }
        }

        public static TerminalSessionType ClassifySessionType(
            FileDoSessionRecord record,
            Func<FileDoSessionRecord, TerminalSessionType>? overrideClassifier = null)
        {
            if (record == null)
            {
                return TerminalSessionType.Agent;
            }

            if (overrideClassifier != null)
            {
                return overrideClassifier(record);
            }

            string startedBy = (record.StartedBy ?? string.Empty).Trim();
            if (startedBy.Length > 0)
            {
                if (string.Equals(startedBy, "pq", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(startedBy, "robot", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(startedBy, "worker", StringComparison.OrdinalIgnoreCase)
                    || startedBy.StartsWith("pq-", StringComparison.OrdinalIgnoreCase)
                    || startedBy.StartsWith("pq:", StringComparison.OrdinalIgnoreCase)
                    || startedBy.StartsWith("pq_", StringComparison.OrdinalIgnoreCase)
                    || startedBy.StartsWith("pq/", StringComparison.OrdinalIgnoreCase))
                {
                    return TerminalSessionType.Worker;
                }
            }

            string profile = (record.Profile ?? string.Empty).Trim();
            if (profile.Length > 0)
            {
                if (string.Equals(profile, "pq", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(profile, "single-pass-robot", StringComparison.OrdinalIgnoreCase)
                    || profile.EndsWith("-pq", StringComparison.OrdinalIgnoreCase)
                    || profile.EndsWith("_pq", StringComparison.OrdinalIgnoreCase)
                    || profile.EndsWith("-worker", StringComparison.OrdinalIgnoreCase))
                {
                    return TerminalSessionType.Worker;
                }
            }

            return TerminalSessionType.Agent;
        }

        public static string InferProjectKey(
            FileDoSessionRecord record,
            Func<string, string?>? resolver = null)
        {
            if (record == null)
            {
                return "host";
            }

            string cwd = (record.WorkingDirectory ?? string.Empty).Trim();
            if (cwd.Length > 0 && resolver != null)
            {
                try
                {
                    string? resolved = resolver(cwd);
                    if (!string.IsNullOrWhiteSpace(resolved))
                    {
                        return resolved.Trim();
                    }
                }
                catch
                {
                    // Fall back to leaf directory inference.
                }
            }

            if (cwd.Length > 0)
            {
                string trimmed = cwd.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                if (trimmed.Length > 0)
                {
                    string leaf = Path.GetFileName(trimmed);
                    if (!string.IsNullOrWhiteSpace(leaf))
                    {
                        return leaf.Trim();
                    }
                }
            }

            if (!string.IsNullOrWhiteSpace(record.Profile))
            {
                return record.Profile.Trim();
            }

            return "host";
        }

        public static (TerminalBadgeState BadgeState, TerminalSessionState LifecycleState) MapAuthoritativeHostState(
            string? hostState,
            int? exitCode = null)
        {
            string normalized = (hostState ?? string.Empty).Trim().ToLowerInvariant();
            return normalized switch
            {
                "waiting_input" or "waiting-input" or "waiting" or "needs_input" =>
                    (TerminalBadgeState.WaitingForInput, TerminalSessionState.Running),

                "ended" or "done" or "completed" or "stopped" =>
                    (exitCode.HasValue && exitCode.Value != 0
                        ? TerminalBadgeState.Failed
                        : TerminalBadgeState.Finished,
                     TerminalSessionState.Exited),

                "failed" or "error" or "crashed" =>
                    (TerminalBadgeState.Failed, TerminalSessionState.Failed),

                "terminated" or "killed" =>
                    (TerminalBadgeState.Failed, TerminalSessionState.Terminated),

                "stopping" =>
                    (TerminalBadgeState.Working, TerminalSessionState.Stopping),

                "starting" =>
                    (TerminalBadgeState.Working, TerminalSessionState.Starting),

                _ =>
                    (TerminalBadgeState.Working, TerminalSessionState.Running)
            };
        }

        public static bool IsTerminalHostState(string? hostState)
        {
            string normalized = (hostState ?? string.Empty).Trim().ToLowerInvariant();
            return normalized is "ended" or "done" or "completed" or "stopped" or "failed" or "error" or "crashed" or "terminated" or "killed";
        }

        public void Dispose()
        {
            List<HostSubscriptionEntry> toDetach;
            lock (_stateLock)
            {
                if (_disposed)
                {
                    return;
                }
                _disposed = true;
                toDetach = new List<HostSubscriptionEntry>(_subscriptions.Values);
                _subscriptions.Clear();
                _sessionIdByHostId.Clear();
            }

            Stop();

            // Unsubscribe only; never stop or terminate host-backed sessions on coordinator dispose.
            for (int i = 0; i < toDetach.Count; i++)
            {
                HostSubscriptionEntry entry = toDetach[i];
                entry.Host.MessageDelivered -= OnHostMessageDelivered;
                entry.Host.HostStateObserved -= OnHostStateObserved;
            }
        }

        private TerminalSession? FindExistingHostSession(string hostId)
        {
            if (_sessionManager.TryGetSessionByHostId(hostId, out TerminalSession? byHost) && byHost != null)
            {
                return byHost;
            }

            if (_sessionManager.TryGetSession(hostId, out TerminalSession? byId) && byId != null && byId.IsHostBacked)
            {
                return byId;
            }

            return null;
        }

        private async Task<TerminalSession?> AttachNewHostSessionAsync(
            FileDoSessionRecord record,
            DateTimeOffset nowUtc,
            CancellationToken cancellationToken)
        {
            string hostId = record.Id.Trim();
            string sessionId = ChooseSessionId(hostId);
            Func<string, string?>? resolver = ProjectKeyResolver;
            string projectKey = InferProjectKey(record, resolver);
            TerminalSessionType sessionType = ClassifySessionType(record, _options.SessionTypeClassifier);
            string profile = (record.Profile ?? string.Empty).Trim();
            string title = ResolveSessionTitle(record, profile, projectKey, hostId);

            var hostOptions = new FileDoSessionHostOptions
            {
                ExistingSessionId = hostId,
                ExistingSession = record,
                InitialOutputOffset = 0,
                PollInterval = _options.HostOutputPollInterval,
                OutputReadMaxBytes = _options.OutputReadMaxBytes,
                EnableBackgroundPolling = _options.EnableHostBackgroundPolling,
                DefaultSender = _options.DefaultSender,
                DefaultStopGrace = _options.DefaultStopGrace
            };
            var host = new FileDoSessionHost(_client, hostOptions);

            var request = new TerminalSessionStartRequest
            {
                SessionId = sessionId,
                ProjectKey = projectKey,
                SessionType = sessionType,
                Title = title,
                WorkingDirectory = record.WorkingDirectory ?? string.Empty,
                IsHostBacked = true,
                HostSessionId = hostId,
                Profile = profile,
                Model = record.Model ?? string.Empty,
                LogPath = record.LogPath ?? string.Empty,
                StartedBy = record.StartedBy ?? string.Empty,
                HostFactory = () => host
            };

            TerminalSession session;
            try
            {
                session = _sessionManager.CreateAndStartSession(request);
            }
            catch (InvalidOperationException)
            {
                host.Dispose();
                return null;
            }

            EnsureHostSubscribed(hostId, session.SessionId, host);

            int maxChunks = _options.MaxInitialReplayChunks > 0 ? _options.MaxInitialReplayChunks : 1;
            try
            {
                for (int i = 0; i < maxChunks; i++)
                {
                    int bytesRead = await host.PollOutputOnceAsync(cancellationToken).ConfigureAwait(false);
                    if (bytesRead <= 0)
                    {
                        break;
                    }
                }

                if (IsTerminalHostState(record.State) && session.IsAlive)
                {
                    _ = await host.PollOutputOnceAsync(cancellationToken).ConfigureAwait(false);
                }
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch
            {
                // Keep the attached session alive even if initial output replay fails.
            }

            ApplyAuthoritativeStateFromRecord(session.SessionId, record, nowUtc);
            return session;
        }

        private async Task<bool> UpdateExistingHostSessionAsync(
            TerminalSession existing,
            FileDoSessionRecord record,
            DateTimeOffset nowUtc,
            CancellationToken cancellationToken)
        {
            string hostId = record.Id.Trim();
            IFileDoManagedHost? managedHost = existing.ManagedHost as IFileDoManagedHost;
            if (managedHost != null)
            {
                EnsureHostSubscribed(hostId, existing.SessionId, managedHost);
            }

            TerminalSessionMetadata before = existing.Metadata;
            bool metadataChanged = false;

            if (!string.IsNullOrWhiteSpace(record.Title))
            {
                string nextTitle = record.Title.Trim();
                if (!string.Equals(before.Title, nextTitle, StringComparison.Ordinal))
                {
                    existing.UpdateTitle(nextTitle);
                    metadataChanged = true;
                }
            }

            string? nextProfile = !string.IsNullOrWhiteSpace(record.Profile) ? record.Profile.Trim() : null;
            string? nextModel = !string.IsNullOrWhiteSpace(record.Model) ? record.Model.Trim() : null;
            string? nextLogPath = !string.IsNullOrWhiteSpace(record.LogPath) ? record.LogPath.Trim() : null;
            string? nextStartedBy = !string.IsNullOrWhiteSpace(record.StartedBy) ? record.StartedBy.Trim() : null;

            bool hostMetaChanged = (nextProfile != null && !string.Equals(before.Profile, nextProfile, StringComparison.Ordinal))
                || (nextModel != null && !string.Equals(before.Model, nextModel, StringComparison.Ordinal))
                || (nextLogPath != null && !string.Equals(before.LogPath, nextLogPath, StringComparison.Ordinal))
                || (nextStartedBy != null && !string.Equals(before.StartedBy, nextStartedBy, StringComparison.Ordinal))
                || !string.Equals(before.HostSessionId, hostId, StringComparison.Ordinal);

            if (hostMetaChanged)
            {
                existing.UpdateHostMetadata(
                    hostSessionId: hostId,
                    profile: nextProfile,
                    model: nextModel,
                    logPath: nextLogPath,
                    startedBy: nextStartedBy);
                metadataChanged = true;
            }

            managedHost?.ApplyExternalRecord(record);

            if (IsTerminalHostState(record.State) && existing.IsAlive && managedHost != null)
            {
                try
                {
                    _ = await managedHost.PollOutputOnceAsync(cancellationToken).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    throw;
                }
                catch
                {
                    // Best-effort tail drain on terminal transition.
                }
            }

            ApplyAuthoritativeStateFromRecord(existing.SessionId, record, nowUtc);
            return metadataChanged;
        }

        private string ChooseSessionId(string hostId)
        {
            if (!_sessionManager.TryGetSession(hostId, out _))
            {
                return hostId;
            }
            return $"filedo:{hostId}";
        }

        private void EnsureHostSubscribed(string hostId, string sessionId, IFileDoManagedHost host)
        {
            HostSubscriptionEntry? oldEntry = null;
            lock (_stateLock)
            {
                if (_disposed)
                {
                    return;
                }

                _sessionIdByHostId[hostId] = sessionId;
                if (_subscriptions.TryGetValue(hostId, out HostSubscriptionEntry? existing))
                {
                    if (ReferenceEquals(existing.Host, host))
                    {
                        return;
                    }
                    oldEntry = existing;
                }

                _subscriptions[hostId] = new HostSubscriptionEntry(hostId, sessionId, host);
            }

            if (oldEntry != null)
            {
                oldEntry.Host.MessageDelivered -= OnHostMessageDelivered;
                oldEntry.Host.HostStateObserved -= OnHostStateObserved;
            }

            host.MessageDelivered += OnHostMessageDelivered;
            host.HostStateObserved += OnHostStateObserved;
        }

        private void ApplyAuthoritativeStateFromRecord(
            string sessionId,
            FileDoSessionRecord record,
            DateTimeOffset observedAtUtc)
        {
            if (_stateDetector == null)
            {
                return;
            }

            (TerminalBadgeState badgeState, TerminalSessionState lifecycleState) =
                MapAuthoritativeHostState(record.State, record.ExitCode);
            string reason = BuildAuthoritativeReason(record.State, record.StopReason, record.ExitCode);
            _stateDetector.ApplyAuthoritativeState(
                sessionId,
                badgeState,
                lifecycleState,
                record.ExitCode,
                reason,
                promptSnippet: null,
                utcNow: observedAtUtc);
        }

        private void OnHostMessageDelivered(object? sender, FileDoMessageDeliveryFeedback feedback)
        {
            if (feedback == null)
            {
                return;
            }

            try
            {
                MessageDelivered?.Invoke(this, feedback);
            }
            catch
            {
                // Fault-isolate delivery subscribers.
            }
        }

        private void OnHostStateObserved(object? sender, FileDoHostStateSnapshot snapshot)
        {
            if (snapshot == null || _stateDetector == null)
            {
                return;
            }

            string? sessionId = null;
            lock (_stateLock)
            {
                if (_disposed)
                {
                    return;
                }
                _sessionIdByHostId.TryGetValue(snapshot.HostSessionId, out sessionId);
            }

            if (string.IsNullOrWhiteSpace(sessionId))
            {
                if (_sessionManager.TryGetSessionByHostId(snapshot.HostSessionId, out TerminalSession? found) && found != null)
                {
                    sessionId = found.SessionId;
                }
            }

            if (string.IsNullOrWhiteSpace(sessionId))
            {
                return;
            }

            (TerminalBadgeState badgeState, TerminalSessionState lifecycleState) =
                MapAuthoritativeHostState(snapshot.HostState, snapshot.ExitCode);
            string reason = BuildAuthoritativeReason(snapshot.HostState, snapshot.StopReason, snapshot.ExitCode);
            _stateDetector.ApplyAuthoritativeState(
                sessionId,
                badgeState,
                lifecycleState,
                snapshot.ExitCode,
                reason,
                promptSnippet: null,
                utcNow: snapshot.ObservedAtUtc);
        }

        private FileDoSessionSyncResult RecordFailure(DateTimeOffset now, string reason, string error)
        {
            int failures;
            TimeSpan delay;
            lock (_stateLock)
            {
                _consecutiveFailures++;
                failures = _consecutiveFailures;
                delay = ComputeBackoffDelay(failures);
                _hostAvailable = false;
                _hostRunning = false;
                _lastSyncAtUtc = now;
                _nextPollAtUtc = now + delay;
                _lastErrorReason = reason;
                _lastError = error;
            }

            var result = CreateFailureResult(
                skippedForBackoff: false,
                reason: reason,
                error: error,
                nowUtc: now,
                nextDelay: delay,
                failures: failures);
            RaiseSyncCompleted(result);
            return result;
        }

        private TimeSpan ComputeBackoffDelay(int consecutiveFailures)
        {
            TimeSpan baseInterval = GetEffectiveBaseInterval();
            TimeSpan maxInterval = _options.MaxBackoffInterval > baseInterval
                ? _options.MaxBackoffInterval
                : baseInterval;

            int exponent = Math.Min(Math.Max(0, consecutiveFailures - 1), 10);
            double factor = Math.Pow(2.0, exponent);
            double ticks = baseInterval.Ticks * factor;
            if (ticks >= maxInterval.Ticks || double.IsInfinity(ticks) || double.IsNaN(ticks))
            {
                return maxInterval;
            }

            return TimeSpan.FromTicks((long)ticks);
        }

        /// <summary>False while nobody sees the panel: the poll slows down.</summary>
        public static Func<bool> OnScreen { get; set; } = static () => true;

        private TimeSpan GetEffectiveBaseInterval()
        {
            TimeSpan interval = _options.BasePollInterval > TimeSpan.Zero
                ? _options.BasePollInterval
                : TimeSpan.FromSeconds(2);
            // Never stopped: the waiting-for-input alert has to reach a hidden panel.
            return OnScreen() ? interval : interval * 5;
        }

        private int GetConsecutiveFailures()
        {
            lock (_stateLock)
            {
                return _consecutiveFailures;
            }
        }

        private void OnPollTimerTick(object? state)
        {
            CancellationTokenSource? cts;
            lock (_stateLock)
            {
                if (_disposed || !_isRunning || _lifecycleCts == null)
                {
                    return;
                }
                cts = _lifecycleCts;
            }

            _ = RunScheduledPollAsync(cts.Token);
        }

        private async Task RunScheduledPollAsync(CancellationToken cancellationToken)
        {
            TimeSpan nextDelay = GetEffectiveBaseInterval();
            try
            {
                FileDoSessionSyncResult res = await SyncOnceAsync(force: false, cancellationToken)
                    .ConfigureAwait(false);
                if (res.NextRetryDelay > TimeSpan.Zero)
                {
                    nextDelay = res.NextRetryDelay;
                }
            }
            catch (OperationCanceledException)
            {
                return;
            }
            catch
            {
                nextDelay = ComputeBackoffDelay(Math.Max(1, GetConsecutiveFailures()));
            }

            lock (_stateLock)
            {
                if (_disposed || !_isRunning || _pollTimer == null || cancellationToken.IsCancellationRequested)
                {
                    return;
                }

                try
                {
                    _pollTimer.Change(nextDelay, Timeout.InfiniteTimeSpan);
                }
                catch (ObjectDisposedException)
                {
                    // Timer disposed concurrently.
                }
            }
        }

        private static string ResolveSessionTitle(
            FileDoSessionRecord record,
            string profile,
            string projectKey,
            string hostId)
        {
            if (!string.IsNullOrWhiteSpace(record.Title))
            {
                return record.Title.Trim();
            }
            if (profile.Length > 0)
            {
                return $"{profile}: {projectKey}";
            }
            return hostId;
        }

        private static string BuildAuthoritativeReason(string? hostState, string? stopReason, int? exitCode)
        {
            if (!string.IsNullOrWhiteSpace(stopReason))
            {
                return $"host-{stopReason.Trim().ToLowerInvariant()}";
            }

            string normalized = (hostState ?? string.Empty).Trim().ToLowerInvariant();
            if (normalized.Length == 0)
            {
                return "host-working";
            }

            if (normalized is "ended" or "done" or "completed" or "stopped" && exitCode.HasValue && exitCode.Value != 0)
            {
                return $"host-exit-{exitCode.Value}";
            }

            return $"host-{normalized.Replace('_', '-')}";
        }

        private static FileDoSessionSyncResult CreateFailureResult(
            bool skippedForBackoff,
            string reason,
            string error,
            DateTimeOffset nowUtc,
            TimeSpan nextDelay,
            int failures)
        {
            return new FileDoSessionSyncResult(
                ok: false,
                skippedForBackoff: skippedForBackoff,
                hostRunning: false,
                discoveredCount: 0,
                attachedCount: 0,
                updatedCount: 0,
                consecutiveFailures: failures,
                nextRetryDelay: nextDelay,
                reason: reason,
                error: error,
                syncedAtUtc: nowUtc);
        }

        private void RaiseSyncCompleted(FileDoSessionSyncResult result)
        {
            try
            {
                SyncCompleted?.Invoke(this, result);
            }
            catch
            {
                // Fault-isolate subscribers.
            }
        }

        private void RaiseHostSessionAttached(TerminalSession session)
        {
            try
            {
                HostSessionAttached?.Invoke(this, session);
            }
            catch
            {
                // Fault-isolate subscribers.
            }
        }

        private void RaiseHostSessionMetadataUpdated(TerminalSession session)
        {
            try
            {
                HostSessionMetadataUpdated?.Invoke(this, session);
            }
            catch
            {
                // Fault-isolate subscribers.
            }
        }

        private static void SafeCancel(CancellationTokenSource? cts)
        {
            if (cts == null)
            {
                return;
            }
            try
            {
                cts.Cancel();
            }
            catch
            {
                // Ignore cancellation faults during stop/dispose.
            }
        }

        private static void SafeDispose(IDisposable? disposable)
        {
            if (disposable == null)
            {
                return;
            }
            try
            {
                disposable.Dispose();
            }
            catch
            {
                // Ignore disposal faults.
            }
        }
    }
}
