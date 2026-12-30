#nullable enable
// CANONR-1038 (child 2/5 of CANONR-0939): stamp-gated coordinator watching canonical
// nightly/daily-watch/outreach files and local health-hub-snooze.json without polling churn.
// Implements read-only in-process IHealthHubFeed (zero listening ports, zero direct file writes).
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;

namespace PQShell.Modern.Health
{
    public sealed class HealthHubCoordinator : IHealthHubFeed, IDisposable
    {
        public const string NightlyFileName = "nightly.json";
        public const string DailyWatchRunFileName = "daily-watch-run.json";
        public const string DailyWatchStateFileName = "daily-watch-state.json";
        public const string DailyWatchReportFileName = "daily-watch-report.md";
        public const string OutreachRegistryFileName = "outreach-registry.json";
        public const string ReposFileName = "repos.json";

        private static readonly TimeSpan DefaultPollInterval = TimeSpan.FromSeconds(15);

        private readonly object gate = new object();
        private readonly string portfolioRoot;
        private readonly NightlyStateReader nightlyReader;
        private readonly DailyWatchFeedReader dailyWatchReader;
        private readonly HealthSnoozeStore snoozeStore;
        private readonly HealthHubFilterEngine filterEngine;
        private readonly Func<DateTimeOffset> clock;

        private HealthHubFeedState currentState;
        private Dictionary<string, FileStamp> lastStamps = new Dictionary<string, FileStamp>(StringComparer.OrdinalIgnoreCase);
        private List<string> watchedPaths = new List<string>();
        private bool initialized;
        private int reloadCount;
        private int stampCheckCount;
        private int timerInFlight;
        private Timer? pollTimer;
        private int disposed;

        public HealthHubCoordinator(
            string portfolioRoot,
            NightlyStateReader? nightlyReader = null,
            DailyWatchFeedReader? dailyWatchReader = null,
            HealthSnoozeStore? snoozeStore = null,
            HealthHubFilterEngine? filterEngine = null,
            Func<DateTimeOffset>? clock = null)
        {
            this.portfolioRoot = string.IsNullOrWhiteSpace(portfolioRoot)
                ? HealthSnoozeStore.ResolveDefaultPortfolioRoot()
                : Path.GetFullPath(portfolioRoot);
            this.nightlyReader = nightlyReader ?? new NightlyStateReader();
            this.dailyWatchReader = dailyWatchReader ?? new DailyWatchFeedReader();
            this.snoozeStore = snoozeStore ?? new HealthSnoozeStore(this.portfolioRoot);
            this.filterEngine = filterEngine ?? new HealthHubFilterEngine();
            this.clock = clock ?? (() => DateTimeOffset.Now);

            currentState = HealthHubFeedState.CreateEmpty(this.portfolioRoot, this.clock());
            watchedPaths = BuildBaseWatchedPaths();
        }

        public string PortfolioRoot => portfolioRoot;
        public HealthSnoozeStore SnoozeStore => snoozeStore;
        public HealthHubFilterEngine FilterEngine => filterEngine;

        public HealthHubFeedState CurrentState
        {
            get
            {
                lock (gate)
                {
                    return currentState;
                }
            }
        }

        public HealthHubSnapshot CurrentSnapshot => CurrentState.Snapshot;
        public HealthSnoozeState CurrentSnoozeState => CurrentState.SnoozeState;
        public HealthBadgeSummary CurrentBadge => CurrentState.Badge;

        public int ReloadCount => Volatile.Read(ref reloadCount);
        public int StampCheckCount => Volatile.Read(ref stampCheckCount);

        public IReadOnlyList<string> WatchedFilePaths
        {
            get
            {
                lock (gate)
                {
                    return watchedPaths.ToArray();
                }
            }
        }

        public event EventHandler<HealthHubSnapshotChangedEventArgs>? SnapshotChanged;

        public bool RefreshIfChanged(DateTimeOffset? now = null)
        {
            ThrowIfDisposed();
            DateTimeOffset evaluatedAt = now ?? clock();
            Interlocked.Increment(ref stampCheckCount);

            string? reason;
            lock (gate)
            {
                reason = DetectChangeReasonLocked(evaluatedAt);
                if (reason == null)
                {
                    return false;
                }
            }

            ExecuteReload(evaluatedAt, reason);
            return true;
        }

        public HealthHubFeedState ForceRefresh(DateTimeOffset? now = null)
        {
            ThrowIfDisposed();
            DateTimeOffset evaluatedAt = now ?? clock();
            string reason;
            lock (gate)
            {
                reason = initialized ? "forced-refresh" : "initial";
            }

            return ExecuteReload(evaluatedAt, reason);
        }

        public HealthHubFeedState SnoozeUntilTomorrow(string dedupKey, DateTimeOffset? now = null)
        {
            ThrowIfDisposed();
            DateTimeOffset evaluatedAt = now ?? clock();
            HealthSnoozeState updatedSnooze = snoozeStore.SnoozeUntilTomorrow(dedupKey, evaluatedAt);
            return ApplyLocalSnoozeChange(updatedSnooze, evaluatedAt);
        }

        public HealthHubFeedState Unsnooze(string dedupKey, DateTimeOffset? now = null)
        {
            ThrowIfDisposed();
            DateTimeOffset evaluatedAt = now ?? clock();
            HealthSnoozeState updatedSnooze = snoozeStore.Unsnooze(dedupKey, evaluatedAt);
            return ApplyLocalSnoozeChange(updatedSnooze, evaluatedAt);
        }

        public HealthHubFilteredView GetFilteredView(HealthHubFilterCriteria? criteria = null, DateTimeOffset? now = null)
        {
            HealthHubFeedState state = CurrentState;
            DateTimeOffset evaluatedAt = now ?? clock();
            return filterEngine.Apply(state.Snapshot, state.SnoozeState, criteria, evaluatedAt);
        }

        public void Start(TimeSpan? pollInterval = null)
        {
            ThrowIfDisposed();
            TimeSpan interval = pollInterval.HasValue && pollInterval.Value > TimeSpan.Zero
                ? pollInterval.Value
                : DefaultPollInterval;

            lock (gate)
            {
                if (pollTimer != null)
                {
                    pollTimer.Change(interval, interval);
                    return;
                }

                pollTimer = new Timer(OnPollTimerTick, null, interval, interval);
            }
        }

        public void Stop()
        {
            Timer? timerToDispose;
            lock (gate)
            {
                timerToDispose = pollTimer;
                pollTimer = null;
            }

            timerToDispose?.Dispose();
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0)
            {
                return;
            }

            Stop();
        }

        private HealthHubFeedState ExecuteReload(DateTimeOffset evaluatedAt, string reason)
        {
            NightlyStateSnapshot nightly = nightlyReader.Read(portfolioRoot, evaluatedAt);
            DailyWatchFeedSnapshot dailyWatch = dailyWatchReader.Read(portfolioRoot, evaluatedAt);
            HealthHubSnapshot snapshot = HealthHubSnapshot.Combine(portfolioRoot, nightly, dailyWatch, evaluatedAt);

            bool runRecordUnreadable = dailyWatch.UnreadableSources.Any(w =>
                string.Equals(w.SourceKey, "daily-watch:run-record", StringComparison.OrdinalIgnoreCase));

            IEnumerable<string>? activeKeys = runRecordUnreadable
                ? null
                : snapshot.Alerts.Select(a => a.DedupKey);
            HealthSnoozeState snoozeState = snoozeStore.PruneExpiredAndResolved(activeKeys, evaluatedAt);
            HealthBadgeSummary badge = filterEngine.ComputeBadge(snapshot, snoozeState, evaluatedAt);

            List<string> nextWatchedPaths = BuildWatchedPathsForSnapshot(snapshot);
            Dictionary<string, FileStamp> nextStamps = CaptureStamps(nextWatchedPaths);

            HealthHubFeedState nextState;
            lock (gate)
            {
                long nextSeq = currentState.Sequence + 1;
                nextState = new HealthHubFeedState
                {
                    Sequence = nextSeq,
                    UpdatedAt = evaluatedAt,
                    Snapshot = snapshot,
                    SnoozeState = snoozeState,
                    Badge = badge,
                    LastChangeReason = reason,
                };
                currentState = nextState;
                watchedPaths = nextWatchedPaths;
                lastStamps = nextStamps;
                initialized = true;
            }

            Interlocked.Increment(ref reloadCount);
            RaiseSnapshotChanged(nextState, reason);
            return nextState;
        }

        private HealthHubFeedState ApplyLocalSnoozeChange(HealthSnoozeState updatedSnooze, DateTimeOffset evaluatedAt)
        {
            const string reason = "snooze-changed";
            FileStamp updatedSnoozeStamp = CaptureStamp(snoozeStore.StorePath);

            HealthHubFeedState nextState;
            lock (gate)
            {
                HealthBadgeSummary badge = filterEngine.ComputeBadge(currentState.Snapshot, updatedSnooze, evaluatedAt);
                long nextSeq = currentState.Sequence + 1;
                nextState = new HealthHubFeedState
                {
                    Sequence = nextSeq,
                    UpdatedAt = evaluatedAt,
                    Snapshot = currentState.Snapshot,
                    SnoozeState = updatedSnooze,
                    Badge = badge,
                    LastChangeReason = reason,
                };
                currentState = nextState;

                if (initialized)
                {
                    lastStamps[snoozeStore.StorePath] = updatedSnoozeStamp;
                }
            }

            RaiseSnapshotChanged(nextState, reason);
            return nextState;
        }

        private string? DetectChangeReasonLocked(DateTimeOffset evaluatedAt)
        {
            if (!initialized)
            {
                return "initial";
            }

            foreach (string path in watchedPaths)
            {
                FileStamp current = CaptureStamp(path);
                if (!lastStamps.TryGetValue(path, out FileStamp previous) || !current.Equals(previous))
                {
                    return "file-stamp-changed:" + Path.GetFileName(path);
                }
            }

            DateTimeOffset? nextExpiry = currentState.SnoozeState.GetNextExpiry(currentState.UpdatedAt);
            if (nextExpiry.HasValue && evaluatedAt >= nextExpiry.Value)
            {
                return "snooze-expired";
            }

            DailyWatchFreshness freshness = currentState.Snapshot.Freshness;
            if (!freshness.IsOverdue &&
                freshness.HasRunRecord &&
                freshness.FinishedAt.HasValue &&
                (evaluatedAt - freshness.FinishedAt.Value).TotalHours >= DailyWatchFreshness.OverdueThresholdHours)
            {
                return "daily-watch-overdue";
            }

            return null;
        }

        private List<string> BuildBaseWatchedPaths()
        {
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var list = new List<string>();

            void Add(string? path)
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

            Add(Path.Combine(portfolioRoot, NightlyFileName));
            Add(Path.Combine(portfolioRoot, DailyWatchRunFileName));
            Add(Path.Combine(portfolioRoot, DailyWatchStateFileName));
            Add(Path.Combine(portfolioRoot, DailyWatchReportFileName));
            Add(Path.Combine(portfolioRoot, OutreachRegistryFileName));
            Add(snoozeStore.StorePath);
            Add(Path.Combine(portfolioRoot, ReposFileName));

            return list;
        }

        private List<string> BuildWatchedPathsForSnapshot(HealthHubSnapshot snapshot)
        {
            List<string> list = BuildBaseWatchedPaths();
            var seen = new HashSet<string>(list, StringComparer.OrdinalIgnoreCase);

            void Add(string? path)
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

            Add(snapshot.Freshness.ReportPath);
            foreach (NightlyProjectRow row in snapshot.NightlyRows)
            {
                if (row != null)
                {
                    Add(row.ResultFilePath);
                }
            }

            return list;
        }

        private static Dictionary<string, FileStamp> CaptureStamps(IEnumerable<string> paths)
        {
            var map = new Dictionary<string, FileStamp>(StringComparer.OrdinalIgnoreCase);
            foreach (string path in paths)
            {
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

        private void RaiseSnapshotChanged(HealthHubFeedState state, string reason)
        {
            EventHandler<HealthHubSnapshotChangedEventArgs>? handler = SnapshotChanged;
            if (handler != null)
            {
                handler(this, new HealthHubSnapshotChangedEventArgs(state, reason));
            }
        }

        /// <summary>False skips a timer tick; the shell sets it so an unseen panel reads nothing.</summary>
        public static Func<bool> PollDue { get; set; } = static () => true;

        private void OnPollTimerTick(object? state)
        {
            if (!PollDue()) return;

            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            if (Interlocked.CompareExchange(ref timerInFlight, 1, 0) != 0)
            {
                return;
            }

            try
            {
                RefreshIfChanged();
            }
            catch (ObjectDisposedException)
            {
                // Stopped concurrently.
            }
            catch (IOException)
            {
                // Transient filesystem error; next tick retries.
            }
            catch (UnauthorizedAccessException)
            {
                // Transient permission error; next tick retries.
            }
            finally
            {
                Interlocked.Exchange(ref timerInFlight, 0);
            }
        }

        private void ThrowIfDisposed()
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                throw new ObjectDisposedException(nameof(HealthHubCoordinator));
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
