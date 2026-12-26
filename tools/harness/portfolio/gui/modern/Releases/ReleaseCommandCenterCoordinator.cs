#nullable enable
// CANONR-1085 (child 3/5 of CANONR-0938): stamp-gated coordinator implementing
// IReleaseCommandCenterFeed and IDisposable.
// Watches ledger files, release-prep.json, delivery LATEST pointers, daily-watch-run.json,
// and release-approvals.jsonl mtimes/lengths without ever triggering automatic store probes
// (Section 7.3) or running background timers. Provides single-flight guards per project/global
// probe, build, and staging operation, configurable OverdueThreshold (default 10, clamped 1..500),
// overdue-first sorting, and idempotent Dispose().
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Releases
{
    public sealed class ReleaseCommandCenterCoordinator : IReleaseCommandCenterFeed, IDisposable
    {
        private const string ProbeAllKey = "probe:all";
        private const string ProbeProjectPrefix = "probe:project:";
        private const string BuildPrefix = "build:";
        private const string StagePrefix = "stage:";

        private readonly object _stateGate = new object();
        private readonly object _inFlightGate = new object();
        private readonly HashSet<string> _inFlightOps = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly CancellationTokenSource _disposeCts = new CancellationTokenSource();

        private readonly string _harnessRoot;
        private readonly string _portfolioRoot;
        private readonly string? _deliveryRoot;
        private readonly ReleaseLedgerAndPrepReader _reader;
        private readonly ReleaseProbeAndStagingService _probeAndStagingService;
        private readonly BuildDeliveryService _buildDeliveryService;
        private readonly ReleaseGoGateService _goGateService;
        private readonly Func<DateTimeOffset> _clock;

        private ReleaseCenterSnapshot _latestSnapshot;
        private Dictionary<string, FileStamp> _lastStamps = new Dictionary<string, FileStamp>(StringComparer.OrdinalIgnoreCase);
        private List<string> _watchedPaths = new List<string>();
        private ReleaseCenterNavigationHooks _navigationHooks;
        private int _overdueThreshold;
        private ReleaseMatrixSortMode _sortMode;
        private bool _initialized;
        private long _sequence;
        private int _reloadCount;
        private int _stampCheckCount;
        private int _disposed;

        public ReleaseCommandCenterCoordinator(
            string harnessRoot,
            string? portfolioRoot = null,
            string? deliveryRoot = null,
            IReleaseCliRunner? cliRunner = null,
            ReleaseLedgerAndPrepReader? reader = null,
            ReleaseProbeAndStagingService? probeAndStagingService = null,
            BuildDeliveryService? buildDeliveryService = null,
            ReleaseGoGateService? goGateService = null,
            ReleaseCenterNavigationHooks? navigationHooks = null,
            int overdueThreshold = ReleaseCenterSnapshot.DefaultOverdueThreshold,
            ReleaseMatrixSortMode sortMode = ReleaseMatrixSortMode.BacklogOverdueFirst,
            Func<DateTimeOffset>? clock = null)
        {
            _harnessRoot = harnessRoot ?? string.Empty;
            _portfolioRoot = string.IsNullOrWhiteSpace(portfolioRoot)
                ? ReleaseGoGateService.ResolveDefaultPortfolioRoot()
                : Path.GetFullPath(portfolioRoot.Trim());
            _deliveryRoot = string.IsNullOrWhiteSpace(deliveryRoot) ? null : deliveryRoot.Trim();
            _clock = clock ?? (() => DateTimeOffset.UtcNow);
            _reader = reader ?? new ReleaseLedgerAndPrepReader();

            IReleaseCliRunner effectiveRunner = cliRunner ?? new ProcessReleaseCliRunner();
            _probeAndStagingService = probeAndStagingService ?? new ReleaseProbeAndStagingService(
                _harnessRoot,
                _portfolioRoot,
                effectiveRunner,
                _reader,
                _deliveryRoot);
            _buildDeliveryService = buildDeliveryService ?? new BuildDeliveryService(
                _harnessRoot,
                _portfolioRoot,
                effectiveRunner,
                _reader,
                _deliveryRoot);
            _goGateService = goGateService ?? new ReleaseGoGateService(
                _portfolioRoot,
                auditFilePathOverride: null,
                clock: _clock);
            _navigationHooks = navigationHooks ?? ReleaseCenterNavigationHooks.Empty;

            _overdueThreshold = ReleaseCenterSnapshot.ClampOverdueThreshold(overdueThreshold);
            _sortMode = sortMode;
            _latestSnapshot = new ReleaseCenterSnapshot
            {
                CapturedAtUtc = _clock().ToUniversalTime(),
                Probed = false,
                OverdueThreshold = _overdueThreshold,
                Repos = Array.Empty<ReleaseProjectMatrixRow>(),
                Warnings = Array.Empty<string>(),
            };
            _watchedPaths = BuildBaseWatchedPaths();
        }

        public string HarnessRoot => _harnessRoot;
        public string PortfolioRoot => _portfolioRoot;
        public string? DeliveryRoot => _deliveryRoot;
        public ReleaseGoGateService GoGateService => _goGateService;
        public bool IsDisposed => Volatile.Read(ref _disposed) != 0;
        public int ReloadCount => Volatile.Read(ref _reloadCount);
        public int StampCheckCount => Volatile.Read(ref _stampCheckCount);
        public long SnapshotSequence => Interlocked.Read(ref _sequence);

        public ReleaseCenterNavigationHooks NavigationHooks
        {
            get
            {
                lock (_stateGate)
                {
                    return _navigationHooks;
                }
            }
            set
            {
                lock (_stateGate)
                {
                    _navigationHooks = value ?? ReleaseCenterNavigationHooks.Empty;
                }
            }
        }

        public ReleaseCenterSnapshot LatestSnapshot
        {
            get
            {
                lock (_stateGate)
                {
                    return _latestSnapshot;
                }
            }
        }

        public int OverdueThreshold
        {
            get
            {
                lock (_stateGate)
                {
                    return _overdueThreshold;
                }
            }
            set
            {
                int clamped = ReleaseCenterSnapshot.ClampOverdueThreshold(value);
                bool shouldRefresh;
                lock (_stateGate)
                {
                    if (_overdueThreshold == clamped)
                    {
                        return;
                    }

                    _overdueThreshold = clamped;
                    shouldRefresh = _initialized && !IsDisposed;
                }

                if (shouldRefresh)
                {
                    ExecutePassiveReload(_clock().ToUniversalTime(), "threshold-changed");
                }
                else
                {
                    lock (_stateGate)
                    {
                        _latestSnapshot = ReevaluateSnapshotThreshold(_latestSnapshot, clamped, _sortMode);
                    }
                }
            }
        }

        public ReleaseMatrixSortMode SortMode
        {
            get
            {
                lock (_stateGate)
                {
                    return _sortMode;
                }
            }
            set
            {
                ReleaseCenterSnapshot? updated = null;
                long seq = 0;
                DateTimeOffset now = _clock().ToUniversalTime();
                lock (_stateGate)
                {
                    if (_sortMode == value)
                    {
                        return;
                    }

                    _sortMode = value;
                    if (_initialized && !IsDisposed)
                    {
                        updated = new ReleaseCenterSnapshot
                        {
                            CapturedAtUtc = _latestSnapshot.CapturedAtUtc,
                            Probed = _latestSnapshot.Probed,
                            OverdueThreshold = _latestSnapshot.OverdueThreshold,
                            LastDailyWatchAt = _latestSnapshot.LastDailyWatchAt,
                            Repos = _latestSnapshot.SortRepos(_sortMode),
                            Warnings = _latestSnapshot.Warnings,
                        };
                        _latestSnapshot = updated;
                        seq = ++_sequence;
                    }
                }

                if (updated != null)
                {
                    RaiseSnapshotUpdated(updated, seq, "sort-changed", now);
                }
            }
        }

        public IReadOnlyList<string> WatchedFilePaths
        {
            get
            {
                lock (_stateGate)
                {
                    return _watchedPaths.ToArray();
                }
            }
        }

        public event EventHandler<ReleaseSnapshotUpdatedEventArgs>? SnapshotUpdated;
        public event EventHandler<ReleaseProbeCompletedEventArgs>? ProbeCompleted;
        public event EventHandler<ReleaseDeliveryCompletedEventArgs>? DeliveryCompleted;
        public event EventHandler<ReleaseStagingCompletedEventArgs>? StagingCompleted;

        public bool IsOperationInFlight(string operationKey)
        {
            if (string.IsNullOrWhiteSpace(operationKey))
            {
                return false;
            }

            lock (_inFlightGate)
            {
                return _inFlightOps.Contains(operationKey.Trim());
            }
        }

        /// <summary>Performs a passive disk-only reload immediately (never triggers store probes).</summary>
        public ReleaseCenterSnapshot RefreshNow(DateTimeOffset? nowUtc = null)
        {
            ThrowIfDisposed();
            DateTimeOffset evaluatedAt = (nowUtc ?? _clock()).ToUniversalTime();
            string reason;
            lock (_stateGate)
            {
                reason = _initialized ? "forced-refresh" : "initial";
            }

            return ExecutePassiveReload(evaluatedAt, reason);
        }

        /// <summary>
        /// Checks file stamps for watched ledger, release-prep, delivery LATEST, daily-watch-run.json,
        /// and release-approvals.jsonl files. Reloads passively only when a stamp changed; never probes stores.
        /// </summary>
        public bool RefreshIfChanged(DateTimeOffset? nowUtc = null)
        {
            ThrowIfDisposed();
            DateTimeOffset evaluatedAt = (nowUtc ?? _clock()).ToUniversalTime();
            Interlocked.Increment(ref _stampCheckCount);

            string? reason;
            lock (_stateGate)
            {
                reason = DetectChangeReasonLocked();
                if (reason == null)
                {
                    return false;
                }
            }

            ExecutePassiveReload(evaluatedAt, reason);
            return true;
        }

        public IReadOnlyList<ReleaseGoApprovalRecord> ReadRecentApprovals(
            string? projectKey = null,
            int maxCount = ReleaseGoGateService.DefaultRecentLimit)
        {
            return _goGateService.ReadRecentApprovals(projectKey, maxCount);
        }

        public async Task<ReleaseProbeRunResult> ProbeProjectAsync(
            string projectKey,
            bool dryRun = false,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            string key = (projectKey ?? string.Empty).Trim();
            string opKey = ProbeProjectPrefix + key;

            if (key.Length > 0 && !TryBeginProbeProject(opKey))
            {
                var skipped = new ReleaseProbeRunResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Skipped,
                    Scope = "project",
                    ProjectKey = key,
                    DryRun = dryRun,
                    AlreadyInFlight = true,
                    Summary = $"{key}: probe already in progress",
                    Message = $"A channel probe is already in flight for '{key}' or all channels.",
                    ExecutedAtUtc = _clock().ToUniversalTime(),
                };
                RaiseProbeCompleted(skipped);
                return skipped;
            }

            try
            {
                using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, _disposeCts.Token);
                ReleaseProbeRunResult result = await _probeAndStagingService
                    .ProbeProjectAsync(key, dryRun, linked.Token)
                    .ConfigureAwait(false);

                if (!dryRun && result.Ok && !IsDisposed)
                {
                    ExecutePassiveReload(_clock().ToUniversalTime(), "probe-completed");
                }

                RaiseProbeCompleted(result);
                return result;
            }
            finally
            {
                if (key.Length > 0)
                {
                    EndOperation(opKey);
                }
            }
        }

        public async Task<ReleaseProbeRunResult> ProbeAllChannelsAsync(
            string? repoFilterKey = null,
            bool dryRun = false,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            if (!TryBeginProbeAll())
            {
                var skipped = new ReleaseProbeRunResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Skipped,
                    Scope = "all",
                    ProjectKey = (repoFilterKey ?? string.Empty).Trim(),
                    DryRun = dryRun,
                    AlreadyInFlight = true,
                    Summary = "probe already in progress",
                    Message = "A channel probe is already in flight.",
                    ExecutedAtUtc = _clock().ToUniversalTime(),
                };
                RaiseProbeCompleted(skipped);
                return skipped;
            }

            try
            {
                using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, _disposeCts.Token);
                ReleaseProbeRunResult result = await _probeAndStagingService
                    .ProbeAllChannelsAsync(repoFilterKey, dryRun, linked.Token)
                    .ConfigureAwait(false);

                if (!dryRun && result.Ok && !IsDisposed)
                {
                    ExecutePassiveReload(_clock().ToUniversalTime(), "probe-all-completed");
                }

                RaiseProbeCompleted(result);
                return result;
            }
            finally
            {
                EndOperation(ProbeAllKey);
            }
        }

        public async Task<ReleaseDeliveryResult> BuildAndDeliverAsync(
            string projectKey,
            string? ticketId = null,
            string? deliveryRoot = null,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            string key = (projectKey ?? string.Empty).Trim();
            string opKey = BuildPrefix + key;

            if (key.Length > 0 && !TryBeginOperation(opKey))
            {
                var skipped = new ReleaseDeliveryResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Skipped,
                    ProjectKey = key,
                    TicketId = (ticketId ?? string.Empty).Trim(),
                    AlreadyInFlight = true,
                    Message = $"Build & Deliver is already in flight for '{key}'.",
                    ExecutedAtUtc = _clock().ToUniversalTime(),
                };
                RaiseDeliveryCompleted(skipped);
                return skipped;
            }

            try
            {
                ReleaseCenterNavigationHooks hooks = NavigationHooks;
                Action<ReleaseDeliveryResult>? prevNotifier = _buildDeliveryService.AndroidDeliveryNotifier;
                if (hooks.CanNotifyAndroidDelivery)
                {
                    _buildDeliveryService.AndroidDeliveryNotifier = delivery =>
                    {
                        ReleaseHookResult hookRes = hooks.NotifyAndroidDelivery(delivery);
                        if (!hookRes.Handled)
                        {
                            throw new InvalidOperationException(
                                string.IsNullOrWhiteSpace(hookRes.Message)
                                    ? "Android delivery notification was not handled."
                                    : hookRes.Message);
                        }
                    };
                }
                else
                {
                    _buildDeliveryService.AndroidDeliveryNotifier = null;
                }

                ReleaseDeliveryResult result;
                try
                {
                    using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, _disposeCts.Token);
                    result = await _buildDeliveryService
                        .BuildAndDeliverAsync(key, ticketId, deliveryRoot ?? _deliveryRoot, linked.Token)
                        .ConfigureAwait(false);
                }
                finally
                {
                    _buildDeliveryService.AndroidDeliveryNotifier = prevNotifier;
                }

                if (result.Ok && !IsDisposed)
                {
                    ExecutePassiveReload(_clock().ToUniversalTime(), "delivery-completed");
                }

                RaiseDeliveryCompleted(result);
                return result;
            }
            finally
            {
                if (key.Length > 0)
                {
                    EndOperation(opKey);
                }
            }
        }

        public async Task<StoreStagingChecklistResult> StageStoreAsync(
            string projectKey,
            string? version = null,
            string? outDir = null,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            string key = (projectKey ?? string.Empty).Trim();
            string opKey = StagePrefix + key;

            if (key.Length > 0 && !TryBeginOperation(opKey))
            {
                var skipped = new StoreStagingChecklistResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Skipped,
                    OverallVerdict = "MANUAL",
                    ProjectKey = key,
                    Version = (version ?? string.Empty).Trim(),
                    Uploaded = false,
                    AlreadyInFlight = true,
                    Message = $"Store staging is already in flight for '{key}'.",
                    ExecutedAtUtc = _clock().ToUniversalTime(),
                };
                RaiseStagingCompleted(skipped);
                return skipped;
            }

            try
            {
                using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, _disposeCts.Token);
                StoreStagingChecklistResult result = await _probeAndStagingService
                    .StageStoreAsync(key, version, outDir, linked.Token)
                    .ConfigureAwait(false);
                RaiseStagingCompleted(result);
                return result;
            }
            finally
            {
                if (key.Length > 0)
                {
                    EndOperation(opKey);
                }
            }
        }

        public async Task<ReleaseGoResult> RecordOwnerGoApprovalAsync(
            ReleaseGoRequest request,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, _disposeCts.Token);
            ReleaseGoResult result = await _goGateService
                .RecordOwnerGoApprovalAsync(request, linked.Token)
                .ConfigureAwait(false);
            if (result.Ok && !IsDisposed)
            {
                RefreshIfChanged(_clock().ToUniversalTime());
            }

            return result;
        }

        public async Task<ReleaseGoResult> LaunchGuidedReleaseSessionAsync(
            ReleaseGoRequest request,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            string? repoPath = ResolveRepoPathForProject(request?.ProjectKey);
            using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, _disposeCts.Token);
            ReleaseGoResult result = await _goGateService
                .LaunchGuidedReleaseSessionAsync(request!, NavigationHooks, repoPath, linked.Token)
                .ConfigureAwait(false);
            if (result.ApprovalRecord != null && !IsDisposed)
            {
                RefreshIfChanged(_clock().ToUniversalTime());
            }

            return result;
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0)
            {
                return;
            }

            try
            {
                _disposeCts.Cancel();
            }
            catch (ObjectDisposedException)
            {
            }

            _disposeCts.Dispose();
        }

        private ReleaseCenterSnapshot ExecutePassiveReload(DateTimeOffset evaluatedAt, string reason)
        {
            int threshold;
            ReleaseMatrixSortMode sortMode;
            lock (_stateGate)
            {
                threshold = _overdueThreshold;
                sortMode = _sortMode;
            }

            ReleaseCenterSnapshot snapshot = _reader.ReadFromPortfolio(
                _portfolioRoot,
                _deliveryRoot,
                threshold,
                sortMode,
                evaluatedAt);

            List<string> nextWatched = BuildWatchedPathsForSnapshot(snapshot);
            Dictionary<string, FileStamp> nextStamps = CaptureStamps(nextWatched);

            long seq;
            lock (_stateGate)
            {
                _latestSnapshot = snapshot;
                _watchedPaths = nextWatched;
                _lastStamps = nextStamps;
                _initialized = true;
                seq = ++_sequence;
            }

            Interlocked.Increment(ref _reloadCount);
            RaiseSnapshotUpdated(snapshot, seq, reason, evaluatedAt);
            return snapshot;
        }

        private string? DetectChangeReasonLocked()
        {
            if (!_initialized)
            {
                return "initial";
            }

            for (int i = 0; i < _watchedPaths.Count; i++)
            {
                string path = _watchedPaths[i];
                FileStamp current = CaptureStamp(path);
                if (!_lastStamps.TryGetValue(path, out FileStamp previous) || !current.Equals(previous))
                {
                    return "file-stamp-changed:" + Path.GetFileName(path);
                }
            }

            return null;
        }

        private string? ResolveRepoPathForProject(string? projectKey)
        {
            string key = (projectKey ?? string.Empty).Trim();
            if (key.Length == 0)
            {
                return null;
            }

            ReleaseCenterSnapshot snap = LatestSnapshot;
            bool isInit;
            lock (_stateGate)
            {
                isInit = _initialized;
            }

            if (!isInit)
            {
                snap = ExecutePassiveReload(_clock().ToUniversalTime(), "initial");
            }

            foreach (ReleaseProjectMatrixRow row in snap.Repos)
            {
                if (string.Equals(row.Key, key, StringComparison.OrdinalIgnoreCase))
                {
                    return string.IsNullOrWhiteSpace(row.Path) ? null : row.Path;
                }
            }

            return null;
        }

        private List<string> BuildBaseWatchedPaths()
        {
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var list = new List<string>();
            AddUniquePath(list, seen, Path.Combine(_portfolioRoot, "repos.json"));
            AddUniquePath(list, seen, Path.Combine(_portfolioRoot, "daily-watch-run.json"));
            AddUniquePath(list, seen, _goGateService.AuditFilePath);
            return list;
        }

        private List<string> BuildWatchedPathsForSnapshot(ReleaseCenterSnapshot snapshot)
        {
            List<string> list = BuildBaseWatchedPaths();
            var seen = new HashSet<string>(list, StringComparer.OrdinalIgnoreCase);

            string effectiveDeliveryRoot = !string.IsNullOrWhiteSpace(_deliveryRoot)
                ? _deliveryRoot
                : (Environment.GetEnvironmentVariable("SZA_DELIVERY_ROOT") ?? string.Empty);

            for (int i = 0; i < snapshot.Repos.Count; i++)
            {
                ReleaseProjectMatrixRow row = snapshot.Repos[i];
                if (!string.IsNullOrWhiteSpace(row.Path))
                {
                    string ledgerRel = string.IsNullOrWhiteSpace(row.Dir)
                        ? ReleaseLedgerAndPrepReader.DefaultReleasesRelativeDir
                        : row.Dir;
                    string ledgerDir = Path.Combine(row.Path, ledgerRel.Replace('/', Path.DirectorySeparatorChar));
                    AddUniquePath(list, seen, Path.Combine(ledgerDir, "channels.json"));
                    AddUniquePath(list, seen, Path.Combine(ledgerDir, "builds.json"));
                    AddUniquePath(list, seen, Path.Combine(ledgerDir, "builds.jsonl"));
                    AddUniquePath(list, seen, Path.Combine(ledgerDir, "history.jsonl"));
                    AddUniquePath(list, seen, Path.Combine(ledgerDir, "preflight.json"));

                    string planDir = Path.Combine(row.Path, ReleaseLedgerAndPrepReader.DefaultSpecsRelativeDir);
                    AddUniquePath(list, seen, Path.Combine(planDir, ReleaseLedgerAndPrepReader.DefaultReleasePrepFileName));
                    AddUniquePath(list, seen, Path.Combine(planDir, ReleaseLedgerAndPrepReader.DefaultReleaseQueueFileName));
                    AddUniquePath(list, seen, Path.Combine(planDir, ReleaseLedgerAndPrepReader.DefaultJournalFileName));
                }

                if (!string.IsNullOrWhiteSpace(row.LastDelivery.LatestPointerPath))
                {
                    AddUniquePath(list, seen, row.LastDelivery.LatestPointerPath);
                }
                else if (!string.IsNullOrWhiteSpace(effectiveDeliveryRoot) && !string.IsNullOrWhiteSpace(row.Key))
                {
                    AddUniquePath(list, seen, Path.Combine(effectiveDeliveryRoot, row.Key, "LATEST"));
                }
            }

            return list;
        }

        private static void AddUniquePath(List<string> list, HashSet<string> seen, string? path)
        {
            if (string.IsNullOrWhiteSpace(path))
            {
                return;
            }

            string full;
            try
            {
                full = Path.GetFullPath(path);
            }
            catch (ArgumentException)
            {
                return;
            }
            catch (PathTooLongException)
            {
                return;
            }

            if (seen.Add(full))
            {
                list.Add(full);
            }
        }

        private static Dictionary<string, FileStamp> CaptureStamps(IReadOnlyList<string> paths)
        {
            var map = new Dictionary<string, FileStamp>(paths.Count, StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < paths.Count; i++)
            {
                string path = paths[i];
                map[path] = CaptureStamp(path);
            }

            return map;
        }

        private static FileStamp CaptureStamp(string path)
        {
            try
            {
                var info = new FileInfo(path);
                if (!info.Exists)
                {
                    return FileStamp.Missing;
                }

                return new FileStamp(true, info.Length, info.LastWriteTimeUtc.Ticks);
            }
            catch (IOException)
            {
                return FileStamp.Missing;
            }
            catch (UnauthorizedAccessException)
            {
                return FileStamp.Missing;
            }
        }

        private static ReleaseCenterSnapshot ReevaluateSnapshotThreshold(
            ReleaseCenterSnapshot snapshot,
            int threshold,
            ReleaseMatrixSortMode sortMode)
        {
            var updatedRows = new List<ReleaseProjectMatrixRow>(snapshot.Repos.Count);
            for (int i = 0; i < snapshot.Repos.Count; i++)
            {
                ReleaseProjectMatrixRow r = snapshot.Repos[i];
                bool overdue = r.ClosedWithoutBuildCount.HasValue && r.ClosedWithoutBuildCount.Value >= threshold;
                updatedRows.Add(new ReleaseProjectMatrixRow
                {
                    Key = r.Key,
                    Path = r.Path,
                    Rank = r.Rank,
                    Dir = r.Dir,
                    HasLedger = r.HasLedger,
                    ErrorText = r.ErrorText,
                    CurrentRelease = r.CurrentRelease,
                    LastBuild = r.LastBuild,
                    LastBuildAt = r.LastBuildAt,
                    LastBuildKind = r.LastBuildKind,
                    BuildsTip = r.BuildsTip,
                    UnpublishedBuilds = r.UnpublishedBuilds,
                    Warnings = r.Warnings,
                    ClosedWithoutBuildCount = r.ClosedWithoutBuildCount,
                    ClosedWithoutBuildReason = r.ClosedWithoutBuildReason,
                    IsBacklogOverdue = overdue,
                    ChannelsByColumn = r.ChannelsByColumn,
                    PrepChecklist = r.PrepChecklist,
                    LastDelivery = r.LastDelivery,
                });
            }

            var interim = new ReleaseCenterSnapshot
            {
                CapturedAtUtc = snapshot.CapturedAtUtc,
                Probed = snapshot.Probed,
                OverdueThreshold = threshold,
                LastDailyWatchAt = snapshot.LastDailyWatchAt,
                Repos = updatedRows.ToArray(),
                Warnings = snapshot.Warnings,
            };

            return new ReleaseCenterSnapshot
            {
                CapturedAtUtc = interim.CapturedAtUtc,
                Probed = interim.Probed,
                OverdueThreshold = interim.OverdueThreshold,
                LastDailyWatchAt = interim.LastDailyWatchAt,
                Repos = interim.SortRepos(sortMode),
                Warnings = interim.Warnings,
            };
        }

        private bool TryBeginOperation(string opKey)
        {
            lock (_inFlightGate)
            {
                return _inFlightOps.Add(opKey);
            }
        }

        private bool TryBeginProbeProject(string opKey)
        {
            lock (_inFlightGate)
            {
                if (_inFlightOps.Contains(ProbeAllKey) || _inFlightOps.Contains(opKey))
                {
                    return false;
                }

                _inFlightOps.Add(opKey);
                return true;
            }
        }

        private bool TryBeginProbeAll()
        {
            lock (_inFlightGate)
            {
                if (_inFlightOps.Contains(ProbeAllKey))
                {
                    return false;
                }

                foreach (string active in _inFlightOps)
                {
                    if (active.StartsWith(ProbeProjectPrefix, StringComparison.OrdinalIgnoreCase))
                    {
                        return false;
                    }
                }

                _inFlightOps.Add(ProbeAllKey);
                return true;
            }
        }

        private void EndOperation(string opKey)
        {
            lock (_inFlightGate)
            {
                _inFlightOps.Remove(opKey);
            }
        }

        private void RaiseSnapshotUpdated(ReleaseCenterSnapshot snapshot, long seq, string reason, DateTimeOffset updatedAtUtc)
        {
            SnapshotUpdated?.Invoke(this, new ReleaseSnapshotUpdatedEventArgs(snapshot, seq, reason, updatedAtUtc));
        }

        private void RaiseProbeCompleted(ReleaseProbeRunResult result)
        {
            ProbeCompleted?.Invoke(this, new ReleaseProbeCompletedEventArgs(result));
        }

        private void RaiseDeliveryCompleted(ReleaseDeliveryResult result)
        {
            DeliveryCompleted?.Invoke(this, new ReleaseDeliveryCompletedEventArgs(result));
        }

        private void RaiseStagingCompleted(StoreStagingChecklistResult result)
        {
            StagingCompleted?.Invoke(this, new ReleaseStagingCompletedEventArgs(result));
        }

        private void ThrowIfDisposed()
        {
            if (IsDisposed)
            {
                throw new ObjectDisposedException(nameof(ReleaseCommandCenterCoordinator));
            }
        }

        private readonly struct FileStamp : IEquatable<FileStamp>
        {
            public static readonly FileStamp Missing = new FileStamp(false, -1, 0);

            public FileStamp(bool exists, long length, long lastWriteUtcTicks)
            {
                Exists = exists;
                Length = length;
                LastWriteUtcTicks = lastWriteUtcTicks;
            }

            public bool Exists { get; }
            public long Length { get; }
            public long LastWriteUtcTicks { get; }

            public bool Equals(FileStamp other)
            {
                return Exists == other.Exists &&
                    Length == other.Length &&
                    LastWriteUtcTicks == other.LastWriteUtcTicks;
            }

            public override bool Equals(object? obj) => obj is FileStamp other && Equals(other);

            public override int GetHashCode() => HashCode.Combine(Exists, Length, LastWriteUtcTicks);
        }
    }
}
