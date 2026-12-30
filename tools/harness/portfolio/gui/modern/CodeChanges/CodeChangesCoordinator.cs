#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;

namespace PQShell.Modern.CodeChanges
{
    public sealed class CodeChangesCoordinator : ICodeChangesFeed, IDisposable
    {
        private static readonly TimeSpan DefaultDebounceInterval = TimeSpan.FromMilliseconds(500);
        private static readonly TimeSpan DefaultPollInterval = TimeSpan.FromSeconds(15);

        private readonly object _gate = new object();
        private readonly GitWorkingTreeScanner _scanner;
        private readonly IPortfolioDataService? _dataService;
        private readonly Func<DateTimeOffset> _clock;
        private readonly TimeSpan _debounceInterval;
        private readonly int _maxConcurrency;
        private readonly SemaphoreSlim _concurrencyGate;

        private readonly Dictionary<string, string> _registeredPaths = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, RepoChangeSummary> _summaries = new Dictionary<string, RepoChangeSummary>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> _activeRepoKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private Dictionary<string, RepoStamp> _lastLiveStamps = new Dictionary<string, RepoStamp>(StringComparer.OrdinalIgnoreCase);
        private HashSet<string> _lastLiveTargets = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private DateTimeOffset? _lastLiveScanAt;

        private string? _selectedRepoKey;
        private PassChangeContext? _activePassContext;
        private CodeChangesSnapshot _currentSnapshot;
        private IReadOnlyList<string> _lastScannedRepoKeys = Array.Empty<string>();

        private int _liveScanCount;
        private int _onDemandAllScanCount;
        private int _repoScanCallCount;
        private int _skippedByDebounceCount;
        private int _timerInFlight;
        private Timer? _pollTimer;
        private int _disposed;

        public CodeChangesCoordinator(
            GitWorkingTreeScanner? scanner = null,
            IPortfolioDataService? dataService = null,
            Func<DateTimeOffset>? clock = null,
            TimeSpan? debounceInterval = null,
            int maxConcurrency = 4)
        {
            _scanner = scanner ?? new GitWorkingTreeScanner();
            _dataService = dataService;
            _clock = clock ?? (() => DateTimeOffset.UtcNow);
            _debounceInterval = debounceInterval.HasValue && debounceInterval.Value >= TimeSpan.Zero
                ? debounceInterval.Value
                : DefaultDebounceInterval;
            _maxConcurrency = Math.Clamp(maxConcurrency, 1, 8);
            _concurrencyGate = new SemaphoreSlim(_maxConcurrency, _maxConcurrency);
            _currentSnapshot = CodeChangesSnapshot.CreateEmpty(_clock());
        }

        public CodeChangesSnapshot CurrentSnapshot
        {
            get
            {
                lock (_gate)
                {
                    return _currentSnapshot;
                }
            }
        }

        public IReadOnlyList<RepoChangeSummary> Repositories => CurrentSnapshot.Repositories;

        public PassChangeContext? ActivePassContext
        {
            get
            {
                lock (_gate)
                {
                    return _activePassContext;
                }
            }
        }

        public string? SelectedRepoKey
        {
            get
            {
                lock (_gate)
                {
                    return _selectedRepoKey;
                }
            }
        }

        public int LiveScanCount => Volatile.Read(ref _liveScanCount);
        public int OnDemandAllScanCount => Volatile.Read(ref _onDemandAllScanCount);
        public int RepoScanCallCount => Volatile.Read(ref _repoScanCallCount);
        public int SkippedByDebounceCount => Volatile.Read(ref _skippedByDebounceCount);

        public IReadOnlyList<string> LastScannedRepoKeys
        {
            get
            {
                lock (_gate)
                {
                    return _lastScannedRepoKeys;
                }
            }
        }

        public event EventHandler<CodeChangesSnapshotChangedEventArgs>? SnapshotChanged;

        public void SetRegisteredRepositories(IEnumerable<PortfolioRepoItem> repositories)
        {
            if (repositories == null)
            {
                throw new ArgumentNullException(nameof(repositories));
            }

            CodeChangesSnapshot next;
            lock (_gate)
            {
                _registeredPaths.Clear();
                foreach (PortfolioRepoItem repo in repositories)
                {
                    if (repo == null || string.IsNullOrWhiteSpace(repo.Key))
                    {
                        continue;
                    }

                    string key = repo.Key.Trim();
                    _registeredPaths[key] = repo.Path ?? string.Empty;
                }

                // Drop cached summaries for unregistered repos
                var staleKeys = _summaries.Keys.Where(k => !_registeredPaths.ContainsKey(k)).ToList();
                for (int i = 0; i < staleKeys.Count; i++)
                {
                    _summaries.Remove(staleKeys[i]);
                }

                next = BuildSnapshotLocked(_clock(), RepoScanScope.ActiveAndSelected, "repositories-updated");
                _currentSnapshot = next;
            }

            RaiseSnapshotChanged(next, "repositories-updated");
        }

        public void SetActiveRepoKeys(IEnumerable<string> repoKeys)
        {
            if (repoKeys == null)
            {
                throw new ArgumentNullException(nameof(repoKeys));
            }

            CodeChangesSnapshot next;
            lock (_gate)
            {
                _activeRepoKeys.Clear();
                foreach (string raw in repoKeys)
                {
                    if (!string.IsNullOrWhiteSpace(raw))
                    {
                        _activeRepoKeys.Add(raw.Trim());
                    }
                }

                next = BuildSnapshotLocked(_clock(), _currentSnapshot.LastScope, "active-repos-updated");
                _currentSnapshot = next;
            }

            RaiseSnapshotChanged(next, "active-repos-updated");
        }

        public void SetSelectedRepo(string? repoKey)
        {
            string? normalized = string.IsNullOrWhiteSpace(repoKey) ? null : repoKey.Trim();
            CodeChangesSnapshot next;
            lock (_gate)
            {
                if (string.Equals(_selectedRepoKey, normalized, StringComparison.OrdinalIgnoreCase))
                {
                    return;
                }

                _selectedRepoKey = normalized;
                next = BuildSnapshotLocked(_clock(), _currentSnapshot.LastScope, "selection-changed");
                _currentSnapshot = next;
            }

            RaiseSnapshotChanged(next, "selection-changed");
        }

        public void SetPassContext(PortfolioPassItem pass)
        {
            if (pass == null)
            {
                throw new ArgumentNullException(nameof(pass));
            }

            SetPassContext(PassChangeContext.FromPortfolioPass(pass));
        }

        public void SetPassContext(PassChangeContext? context)
        {
            CodeChangesSnapshot next;
            lock (_gate)
            {
                _activePassContext = context;
                if (context != null && !string.IsNullOrWhiteSpace(context.RepoKey))
                {
                    _selectedRepoKey = context.RepoKey.Trim();
                }

                next = BuildSnapshotLocked(_clock(), _currentSnapshot.LastScope, context == null ? "pass-context-cleared" : "pass-context-set");
                _currentSnapshot = next;
            }

            RaiseSnapshotChanged(next, next.LastChangeReason);
        }

        public void ClearPassContext()
        {
            SetPassContext((PassChangeContext?)null);
        }

        public RepoChangeSummary? GetRepoSummary(string repoKey)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return null;
            }

            lock (_gate)
            {
                return _summaries.TryGetValue(repoKey.Trim(), out RepoChangeSummary? summary) ? summary : null;
            }
        }

        public IReadOnlyList<ChangedFileEntry> GetFilteredFiles(
            string repoKey,
            string? pathFilter = null,
            FileChangeKind? kindFilter = null)
        {
            RepoChangeSummary? summary = GetRepoSummary(repoKey);
            if (summary == null || summary.Files.Count == 0)
            {
                return Array.Empty<ChangedFileEntry>();
            }

            IEnumerable<ChangedFileEntry> query = summary.Files;
            if (kindFilter.HasValue)
            {
                FileChangeKind k = kindFilter.Value;
                query = query.Where(f => f.Kind == k);
            }

            if (!string.IsNullOrWhiteSpace(pathFilter))
            {
                string filter = pathFilter.Trim();
                query = query.Where(f =>
                    f.RelativePath.IndexOf(filter, StringComparison.OrdinalIgnoreCase) >= 0 ||
                    (f.OriginalPath != null && f.OriginalPath.IndexOf(filter, StringComparison.OrdinalIgnoreCase) >= 0));
            }

            return query.ToArray();
        }

        public async Task<FileDiffPayload> LoadFileDiffAsync(
            string repoKey,
            string relativePath,
            bool ignoreWhitespace = false,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            string cleanKey = (repoKey ?? string.Empty).Trim();
            string cleanPath = ChangedFileEntry.NormalizeRelativePath(relativePath);
            string? repoPath;
            ChangedFileEntry? existingEntry = null;

            lock (_gate)
            {
                _registeredPaths.TryGetValue(cleanKey, out repoPath);
                if (_summaries.TryGetValue(cleanKey, out RepoChangeSummary? summary))
                {
                    existingEntry = summary.Files.FirstOrDefault(f =>
                        string.Equals(f.RelativePath, cleanPath, StringComparison.OrdinalIgnoreCase));
                }
            }

            if (string.IsNullOrEmpty(repoPath))
            {
                return new FileDiffPayload(
                    cleanKey,
                    cleanPath,
                    existingEntry?.Kind ?? FileChangeKind.Modified,
                    string.Empty,
                    ignoreWhitespace: ignoreWhitespace,
                    guardNotice: "Repository is not registered.",
                    errorDetail: "Unknown repository key.",
                    loadedAt: _clock());
            }

            if (existingEntry != null)
            {
                return await _scanner.GetFileDiffAsync(cleanKey, repoPath, existingEntry, ignoreWhitespace, ct).ConfigureAwait(false);
            }

            return await _scanner.GetFileDiffAsync(
                cleanKey,
                repoPath,
                cleanPath,
                FileChangeKind.Modified,
                ignoreWhitespace,
                null,
                ct).ConfigureAwait(false);
        }

        public async Task<CodeChangesSnapshot> RefreshActiveAndSelectedAsync(bool force = false, CancellationToken ct = default)
        {
            ThrowIfDisposed();
            await SyncFromDataServiceIfAvailableAsync(ct).ConfigureAwait(false);

            DateTimeOffset now = _clock();
            List<(string Key, string Path)> targets;
            HashSet<string> targetKeySet;
            Dictionary<string, RepoStamp> currentStamps;

            lock (_gate)
            {
                targetKeySet = ComputeActiveAndSelectedTargetSetLocked();
                targets = targetKeySet
                    .Where(k => _registeredPaths.ContainsKey(k))
                    .OrderBy(k => k, StringComparer.OrdinalIgnoreCase)
                    .Select(k => (k, _registeredPaths[k]))
                    .ToList();

                currentStamps = new Dictionary<string, RepoStamp>(StringComparer.OrdinalIgnoreCase);
                for (int i = 0; i < targets.Count; i++)
                {
                    currentStamps[targets[i].Key] = CaptureRepoStamp(targets[i].Path);
                }

                if (!force &&
                    _lastLiveScanAt.HasValue &&
                    (now - _lastLiveScanAt.Value) < _debounceInterval &&
                    SetsEqual(_lastLiveTargets, targetKeySet) &&
                    StampsEqual(_lastLiveStamps, currentStamps))
                {
                    Interlocked.Increment(ref _skippedByDebounceCount);
                    return _currentSnapshot;
                }
            }

            List<RepoChangeSummary> scanned = await ScanTargetsBoundedAsync(
                targets,
                RepoScanScope.ActiveAndSelected,
                isActiveOrSelected: true,
                ct).ConfigureAwait(false);

            DateTimeOffset completedAt = _clock();
            CodeChangesSnapshot next;
            lock (_gate)
            {
                for (int i = 0; i < scanned.Count; i++)
                {
                    _summaries[scanned[i].RepoKey] = scanned[i];
                }

                _lastLiveScanAt = completedAt;
                _lastLiveTargets = targetKeySet;
                _lastLiveStamps = currentStamps;
                _lastScannedRepoKeys = scanned.Select(s => s.RepoKey).ToArray();
                next = BuildSnapshotLocked(completedAt, RepoScanScope.ActiveAndSelected, force ? "live-refresh-forced" : "live-refresh");
                _currentSnapshot = next;
            }

            Interlocked.Increment(ref _liveScanCount);
            RaiseSnapshotChanged(next, next.LastChangeReason);
            return next;
        }

        public async Task<CodeChangesSnapshot> ScanAllOnDemandAsync(CancellationToken ct = default)
        {
            ThrowIfDisposed();
            await SyncFromDataServiceIfAvailableAsync(ct).ConfigureAwait(false);

            List<(string Key, string Path)> targets;
            HashSet<string> activeOrSelected;
            lock (_gate)
            {
                activeOrSelected = ComputeActiveAndSelectedTargetSetLocked();
                targets = _registeredPaths
                    .OrderBy(kv => kv.Key, StringComparer.OrdinalIgnoreCase)
                    .Select(kv => (kv.Key, kv.Value))
                    .ToList();
            }

            List<RepoChangeSummary> scanned = new List<RepoChangeSummary>(targets.Count);
            var tasks = targets.Select(async t =>
            {
                bool isActive = activeOrSelected.Contains(t.Key);
                await _concurrencyGate.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    Interlocked.Increment(ref _repoScanCallCount);
                    return await _scanner.ScanRepositoryAsync(
                        t.Key,
                        t.Path,
                        RepoScanScope.AllOnDemand,
                        isActive,
                        ct).ConfigureAwait(false);
                }
                finally
                {
                    _concurrencyGate.Release();
                }
            }).ToArray();

            RepoChangeSummary[] results = await Task.WhenAll(tasks).ConfigureAwait(false);
            scanned.AddRange(results);

            DateTimeOffset completedAt = _clock();
            CodeChangesSnapshot next;
            lock (_gate)
            {
                for (int i = 0; i < scanned.Count; i++)
                {
                    _summaries[scanned[i].RepoKey] = scanned[i];
                }

                _lastScannedRepoKeys = scanned.Select(s => s.RepoKey).ToArray();
                next = BuildSnapshotLocked(completedAt, RepoScanScope.AllOnDemand, "scan-all-on-demand");
                _currentSnapshot = next;
            }

            Interlocked.Increment(ref _onDemandAllScanCount);
            RaiseSnapshotChanged(next, next.LastChangeReason);
            return next;
        }

        public void Start(TimeSpan? pollInterval = null)
        {
            ThrowIfDisposed();
            TimeSpan interval = pollInterval.HasValue && pollInterval.Value > TimeSpan.Zero
                ? pollInterval.Value
                : DefaultPollInterval;

            lock (_gate)
            {
                if (_pollTimer != null)
                {
                    _pollTimer.Change(interval, interval);
                    return;
                }

                _pollTimer = new Timer(OnPollTick, null, interval, interval);
            }
        }

        public void Stop()
        {
            Timer? timerToDispose;
            lock (_gate)
            {
                timerToDispose = _pollTimer;
                _pollTimer = null;
            }

            timerToDispose?.Dispose();
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0)
            {
                return;
            }

            Stop();
            _concurrencyGate.Dispose();
        }

        private async Task<List<RepoChangeSummary>> ScanTargetsBoundedAsync(
            List<(string Key, string Path)> targets,
            RepoScanScope scope,
            bool isActiveOrSelected,
            CancellationToken ct)
        {
            if (targets.Count == 0)
            {
                return new List<RepoChangeSummary>();
            }

            var tasks = targets.Select(async t =>
            {
                await _concurrencyGate.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    Interlocked.Increment(ref _repoScanCallCount);
                    return await _scanner.ScanRepositoryAsync(
                        t.Key,
                        t.Path,
                        scope,
                        isActiveOrSelected,
                        ct).ConfigureAwait(false);
                }
                finally
                {
                    _concurrencyGate.Release();
                }
            }).ToArray();

            RepoChangeSummary[] results = await Task.WhenAll(tasks).ConfigureAwait(false);
            return results.ToList();
        }

        private async Task SyncFromDataServiceIfAvailableAsync(CancellationToken ct)
        {
            if (_dataService == null)
            {
                return;
            }

            try
            {
                bool needsRepos;
                lock (_gate)
                {
                    needsRepos = _registeredPaths.Count == 0;
                }

                if (needsRepos)
                {
                    IReadOnlyList<PortfolioRepoItem> repos = await _dataService.GetRepositoriesAsync(ct).ConfigureAwait(false);
                    lock (_gate)
                    {
                        foreach (PortfolioRepoItem repo in repos)
                        {
                            if (repo != null && !string.IsNullOrWhiteSpace(repo.Key))
                            {
                                _registeredPaths[repo.Key.Trim()] = repo.Path ?? string.Empty;
                            }
                        }
                    }
                }

                IReadOnlyList<PortfolioWorkerItem> workers = await _dataService.GetWorkersAsync(ct).ConfigureAwait(false);
                lock (_gate)
                {
                    _activeRepoKeys.Clear();
                    foreach (PortfolioWorkerItem w in workers)
                    {
                        if (w != null && w.Alive && !string.IsNullOrWhiteSpace(w.Repository))
                        {
                            _activeRepoKeys.Add(w.Repository.Trim());
                        }
                    }
                }
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch
            {
                // Keep cached registration/active sets if data service read fails.
            }
        }

        private HashSet<string> ComputeActiveAndSelectedTargetSetLocked()
        {
            var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string active in _activeRepoKeys)
            {
                if (_registeredPaths.ContainsKey(active))
                {
                    set.Add(active);
                }
            }

            if (!string.IsNullOrWhiteSpace(_selectedRepoKey) && _registeredPaths.ContainsKey(_selectedRepoKey))
            {
                set.Add(_selectedRepoKey);
            }

            if (_activePassContext != null &&
                !string.IsNullOrWhiteSpace(_activePassContext.RepoKey) &&
                _registeredPaths.ContainsKey(_activePassContext.RepoKey))
            {
                set.Add(_activePassContext.RepoKey);
            }

            return set;
        }

        private CodeChangesSnapshot BuildSnapshotLocked(DateTimeOffset updatedAt, RepoScanScope scope, string reason)
        {
            HashSet<string> activeOrSelected = ComputeActiveAndSelectedTargetSetLocked();
            var list = new List<RepoChangeSummary>(_registeredPaths.Count);
            foreach (KeyValuePair<string, string> kv in _registeredPaths.OrderBy(p => p.Key, StringComparer.OrdinalIgnoreCase))
            {
                bool isActive = activeOrSelected.Contains(kv.Key);
                if (_summaries.TryGetValue(kv.Key, out RepoChangeSummary? existing))
                {
                    list.Add(existing.WithSelection(isActive));
                }
                else
                {
                    list.Add(new RepoChangeSummary(
                        kv.Key,
                        kv.Value,
                        RepoWorkingTreeState.Clean,
                        Array.Empty<ChangedFileEntry>(),
                        "Not scanned yet",
                        string.Empty,
                        DateTimeOffset.MinValue,
                        scope,
                        isActive));
                }
            }

            long nextSeq = _currentSnapshot.Sequence + 1;
            return new CodeChangesSnapshot(
                nextSeq,
                updatedAt,
                scope,
                _selectedRepoKey,
                _activePassContext,
                list,
                reason);
        }

        /// <summary>False skips a timer tick; the shell sets it so an unseen panel reads nothing.</summary>
        public static Func<bool> PollDue { get; set; } = static () => true;

        private void OnPollTick(object? state)
        {
            // Git over every repository for a window nobody sees is the dearest read there is.
            if (!PollDue()) return;

            if (Volatile.Read(ref _disposed) != 0)
            {
                return;
            }

            if (Interlocked.CompareExchange(ref _timerInFlight, 1, 0) != 0)
            {
                return;
            }

            _ = Task.Run(async () =>
            {
                try
                {
                    await RefreshActiveAndSelectedAsync(force: false, CancellationToken.None).ConfigureAwait(false);
                }
                catch
                {
                    // Background timer ticks must never throw unhandled exceptions.
                }
                finally
                {
                    Interlocked.Exchange(ref _timerInFlight, 0);
                }
            });
        }

        private void RaiseSnapshotChanged(CodeChangesSnapshot snapshot, string reason)
        {
            EventHandler<CodeChangesSnapshotChangedEventArgs>? handler = SnapshotChanged;
            if (handler != null)
            {
                handler(this, new CodeChangesSnapshotChangedEventArgs(snapshot, reason));
            }
        }

        private void ThrowIfDisposed()
        {
            if (Volatile.Read(ref _disposed) != 0)
            {
                throw new ObjectDisposedException(nameof(CodeChangesCoordinator));
            }
        }

        private static bool SetsEqual(HashSet<string> a, HashSet<string> b)
        {
            if (a.Count != b.Count)
            {
                return false;
            }

            foreach (string item in a)
            {
                if (!b.Contains(item))
                {
                    return false;
                }
            }

            return true;
        }

        private static bool StampsEqual(Dictionary<string, RepoStamp> a, Dictionary<string, RepoStamp> b)
        {
            if (a.Count != b.Count)
            {
                return false;
            }

            foreach (KeyValuePair<string, RepoStamp> kv in a)
            {
                if (!b.TryGetValue(kv.Key, out RepoStamp other) || !kv.Value.Equals(other))
                {
                    return false;
                }
            }

            return true;
        }

        private static RepoStamp CaptureRepoStamp(string repoPath)
        {
            if (string.IsNullOrWhiteSpace(repoPath))
            {
                return default;
            }

            try
            {
                if (!Directory.Exists(repoPath))
                {
                    return new RepoStamp(exists: false, 0, 0, 0, 0);
                }

                long rootTicks = Directory.GetLastWriteTimeUtc(repoPath).Ticks;
                string gitDir = Path.Combine(repoPath, ".git");
                long indexTicks = 0;
                long indexSize = 0;
                long headTicks = 0;

                if (Directory.Exists(gitDir))
                {
                    string indexPath = Path.Combine(gitDir, "index");
                    if (File.Exists(indexPath))
                    {
                        var indexInfo = new FileInfo(indexPath);
                        indexTicks = indexInfo.LastWriteTimeUtc.Ticks;
                        indexSize = indexInfo.Length;
                    }

                    string headPath = Path.Combine(gitDir, "HEAD");
                    if (File.Exists(headPath))
                    {
                        headTicks = File.GetLastWriteTimeUtc(headPath).Ticks;
                    }
                }

                return new RepoStamp(exists: true, rootTicks, indexTicks, indexSize, headTicks);
            }
            catch
            {
                return default;
            }
        }

        private readonly struct RepoStamp : IEquatable<RepoStamp>
        {
            public readonly bool Exists;
            public readonly long RootTicks;
            public readonly long IndexTicks;
            public readonly long IndexSize;
            public readonly long HeadTicks;

            public RepoStamp(bool exists, long rootTicks, long indexTicks, long indexSize, long headTicks)
            {
                Exists = exists;
                RootTicks = rootTicks;
                IndexTicks = indexTicks;
                IndexSize = indexSize;
                HeadTicks = headTicks;
            }

            public bool Equals(RepoStamp other)
            {
                return Exists == other.Exists &&
                       RootTicks == other.RootTicks &&
                       IndexTicks == other.IndexTicks &&
                       IndexSize == other.IndexSize &&
                       HeadTicks == other.HeadTicks;
            }

            public override bool Equals(object? obj) => obj is RepoStamp other && Equals(other);

            public override int GetHashCode() => HashCode.Combine(Exists, RootTicks, IndexTicks, IndexSize, HeadTicks);
        }
    }
}
