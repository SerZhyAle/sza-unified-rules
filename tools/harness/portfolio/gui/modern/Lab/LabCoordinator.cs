#nullable enable
// CANONR-1048 (child 2/5 of CANONR-0940): stamp-gated passive coordinator implementing
// ILabManagerFeed with single-flight operation guards and in-memory cached stage probe metadata.
// Never wakes sleeping stages during background polling and never auto-sweeps stale leases.
// Pure .NET: zero WPF, zero network/sockets, zero direct file writes, zero Process.Start calls.
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Lab
{
    /// <summary>Optional passive Android snapshot payload injected into <see cref="LabCoordinator"/>.</summary>
    public sealed class LabAndroidPassiveInput
    {
        public string? AndroidDevicesJson { get; init; }
        public string? AdbDevicesLongOutput { get; init; }
        public bool AdbMissing { get; init; }
    }

    /// <summary>Configuration options for <see cref="LabCoordinator"/>.</summary>
    public sealed class LabCoordinatorOptions
    {
        public string PortfolioRoot { get; init; } = string.Empty;
        public string? StageConfigPath { get; init; }
        public string? DeliveryRoot { get; init; }
        public string? NodeMapPath { get; init; }
        public string? CurrentSessionId { get; init; }
        public string? CurrentHolder { get; init; }
        public IReadOnlyList<string>? ConfiguredBrowserProfiles { get; init; }
        public Func<DateTimeOffset>? Clock { get; init; }
        public Func<int, DateTimeOffset?, bool>? IsProcessAlive { get; init; }
        public Func<string, DateTimeOffset?>? GetTranscriptLastWrite { get; init; }
        public Func<LabAndroidPassiveInput?>? ReadAndroidPassiveInput { get; init; }
        public TimeSpan PollInterval { get; init; } = TimeSpan.FromSeconds(15);
    }

    /// <summary>
    /// Stamp-gated lab coordinator implementing <see cref="ILabManagerFeed"/> with passive
    /// directory/file mtime watching, single-flight action guards, and in-memory stage health cache.
    /// </summary>
    public sealed class LabCoordinator : ILabManagerFeed, IDisposable
    {
        private const string SweepGuardKey = "__sweep__";
        private const string RestAllGuardKey = "__rest-all__";
        private static readonly string[] ResourceSubDirs = new[] { "build", "emulator", "stage" };

        private readonly object gate = new object();
        private readonly string portfolioRoot;
        private readonly LabCoordinatorOptions options;
        private readonly LabInventoryReader reader;
        private readonly LabControlService controlService;
        private readonly Func<DateTimeOffset> clock;

        private readonly Dictionary<string, LabStageProbeMetadata> cachedStageProbes =
            new Dictionary<string, LabStageProbeMetadata>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, LabStageProbeMetadata> cachedHostProbes =
            new Dictionary<string, LabStageProbeMetadata>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> inFlightKeys =
            new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        private LabInventorySnapshot latestSnapshot;
        private Dictionary<string, StampEntry> lastStamp =
            new Dictionary<string, StampEntry>(StringComparer.OrdinalIgnoreCase);
        private long sequence;
        private bool initialized;
        private int reloadCount;
        private int stampCheckCount;
        private int timerInFlight;
        private readonly CancellationTokenSource disposeCts = new CancellationTokenSource();
        private LabAndroidPassiveInput? cachedAndroidInput;
        private int androidRefreshInFlight;
        private Timer? pollTimer;
        private int disposed;

        private readonly struct StampEntry : IEquatable<StampEntry>
        {
            public StampEntry(bool exists, long lastWriteUtcTicks, long length)
            {
                Exists = exists;
                LastWriteUtcTicks = lastWriteUtcTicks;
                Length = length;
            }

            public bool Exists { get; }
            public long LastWriteUtcTicks { get; }
            public long Length { get; }

            public bool Equals(StampEntry other)
            {
                return Exists == other.Exists &&
                       LastWriteUtcTicks == other.LastWriteUtcTicks &&
                       Length == other.Length;
            }

            public override bool Equals(object? obj) => obj is StampEntry other && Equals(other);

            public override int GetHashCode() => HashCode.Combine(Exists, LastWriteUtcTicks, Length);
        }

        public LabCoordinator(
            LabCoordinatorOptions options,
            LabControlService controlService,
            LabInventoryReader? reader = null)
        {
            this.options = options ?? throw new ArgumentNullException(nameof(options));
            this.controlService = controlService ?? throw new ArgumentNullException(nameof(controlService));
            this.reader = reader ?? new LabInventoryReader();

            portfolioRoot = string.IsNullOrWhiteSpace(options.PortfolioRoot)
                ? controlService.PortfolioRoot
                : Path.GetFullPath(options.PortfolioRoot);
            clock = options.Clock ?? (() => DateTimeOffset.Now);

            latestSnapshot = new LabInventorySnapshot
            {
                CapturedAt = clock(),
                PortfolioRoot = portfolioRoot,
            };
        }

        public string PortfolioRoot => portfolioRoot;
        public int ReloadCount => Volatile.Read(ref reloadCount);
        public int StampCheckCount => Volatile.Read(ref stampCheckCount);

        public LabInventorySnapshot LatestSnapshot
        {
            get
            {
                lock (gate)
                {
                    return latestSnapshot;
                }
            }
        }

        public event EventHandler<LabSnapshotUpdatedEventArgs>? SnapshotUpdated;

        public IReadOnlyDictionary<string, LabStageProbeMetadata> GetCachedStageProbes()
        {
            lock (gate)
            {
                return new Dictionary<string, LabStageProbeMetadata>(cachedStageProbes, StringComparer.OrdinalIgnoreCase);
            }
        }

        public void UpdateCachedStageProbe(LabStageProbeMetadata probe)
        {
            if (probe == null || string.IsNullOrWhiteSpace(probe.StageKey))
            {
                return;
            }

            lock (gate)
            {
                cachedStageProbes[probe.StageKey] = probe;
            }
        }

        public IReadOnlyDictionary<string, LabStageProbeMetadata> GetCachedHostProbes()
        {
            lock (gate)
            {
                return new Dictionary<string, LabStageProbeMetadata>(cachedHostProbes, StringComparer.OrdinalIgnoreCase);
            }
        }

        public void UpdateCachedHostProbe(LabStageProbeMetadata probe)
        {
            if (probe == null || string.IsNullOrWhiteSpace(probe.StageKey))
            {
                return;
            }

            lock (gate)
            {
                cachedHostProbes[probe.StageKey] = probe;
            }
        }

        public bool RefreshIfChanged(DateTimeOffset? now = null)
        {
            ThrowIfDisposed();
            DateTimeOffset evaluatedAt = now ?? clock();
            Interlocked.Increment(ref stampCheckCount);

            Dictionary<string, StampEntry> currentStamp = ComputeStamp();
            bool changed;
            lock (gate)
            {
                changed = !initialized || !StampsEqual(lastStamp, currentStamp);
            }

            if (!changed)
            {
                return false;
            }

            ExecutePassiveRefresh(evaluatedAt, initialized ? "stamp-changed" : "initial", currentStamp);
            return true;
        }

        public LabInventorySnapshot RefreshNow(DateTimeOffset? now = null)
        {
            ThrowIfDisposed();
            DateTimeOffset evaluatedAt = now ?? clock();
            Dictionary<string, StampEntry> currentStamp = ComputeStamp();
            return ExecutePassiveRefresh(evaluatedAt, initialized ? "refresh" : "initial", currentStamp);
        }

        public void Start(TimeSpan? pollInterval = null)
        {
            ThrowIfDisposed();
            TimeSpan interval = pollInterval.HasValue && pollInterval.Value > TimeSpan.Zero
                ? pollInterval.Value
                : (options.PollInterval > TimeSpan.Zero ? options.PollInterval : TimeSpan.FromSeconds(15));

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
            Timer? toDispose;
            lock (gate)
            {
                toDispose = pollTimer;
                pollTimer = null;
            }

            toDispose?.Dispose();
        }

        public async Task<LabActionResult> WakeStageAsync(
            string stageNameOrKey,
            bool confirmForeignOverride = false,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            LabInventorySnapshot snap = LatestSnapshot;
            string guardKey = TargetGuardKey(ResolveStageKeyOrRaw(snap, stageNameOrKey));
            if (!TryAcquireGuard(guardKey))
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    TargetKey = stageNameOrKey ?? string.Empty,
                    AlreadyInFlight = true,
                    Message = $"An operation for '{stageNameOrKey}' is already running.",
                    ExecutedAt = clock(),
                };
            }

            try
            {
                LabActionResult result = await controlService
                    .WakeStageAsync(stageNameOrKey, confirmForeignOverride, snap, ct)
                    .ConfigureAwait(false);
                if (result.Ok)
                {
                    MergeStageObservedState(result.TargetKey, LabTargetState.Running, result.ExecutedAt, result.Message);
                }

                SafeRefreshAfterAction("wake-stage");
                return result;
            }
            finally
            {
                ReleaseGuard(guardKey);
            }
        }

        public async Task<LabActionResult> SleepStageAsync(
            string stageNameOrKey,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            LabInventorySnapshot snap = LatestSnapshot;
            string guardKey = TargetGuardKey(ResolveStageKeyOrRaw(snap, stageNameOrKey));
            if (!TryAcquireGuard(guardKey))
            {
                return new LabActionResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    TargetKey = stageNameOrKey ?? string.Empty,
                    AlreadyInFlight = true,
                    Message = $"An operation for '{stageNameOrKey}' is already running.",
                    ExecutedAt = clock(),
                };
            }

            try
            {
                LabActionResult result = await controlService
                    .SleepStageAsync(stageNameOrKey, snap, ct)
                    .ConfigureAwait(false);
                if (result.Ok)
                {
                    MergeStageObservedState(result.TargetKey, LabTargetState.Sleeping, result.ExecutedAt, result.Message);
                }

                SafeRefreshAfterAction("sleep-stage");
                return result;
            }
            finally
            {
                ReleaseGuard(guardKey);
            }
        }

        public async Task<LabStageHealthResult> CheckStageHealthAsync(
            string stageNameOrKey,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            LabInventorySnapshot snap = LatestSnapshot;
            string guardKey = TargetGuardKey(ResolveStageKeyOrRaw(snap, stageNameOrKey));
            if (!TryAcquireGuard(guardKey))
            {
                return new LabStageHealthResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    StageKey = stageNameOrKey ?? string.Empty,
                    StageName = stageNameOrKey ?? string.Empty,
                    AlreadyInFlight = true,
                    Message = $"An operation for '{stageNameOrKey}' is already running.",
                    ExecutedAt = clock(),
                };
            }

            try
            {
                LabStageHealthResult result = await controlService
                    .CheckStageHealthAsync(stageNameOrKey, snap, ct)
                    .ConfigureAwait(false);
                if (!result.SkippedOwnerHold && result.Probe != null && !string.IsNullOrWhiteSpace(result.Probe.StageKey))
                {
                    UpdateCachedStageProbe(result.Probe);
                }

                SafeRefreshAfterAction("check-stage-health");
                return result;
            }
            finally
            {
                ReleaseGuard(guardKey);
            }
        }

        public async Task<LabStageHealthResult> CheckHostAsync(
            string hostNameOrKey,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            LabInventorySnapshot snap = LatestSnapshot;
            string guardKey = TargetGuardKey(ResolveHostKeyOrRaw(snap, hostNameOrKey));
            if (!TryAcquireGuard(guardKey))
            {
                return new LabStageHealthResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    StageKey = hostNameOrKey ?? string.Empty,
                    StageName = hostNameOrKey ?? string.Empty,
                    AlreadyInFlight = true,
                    Message = $"An operation for '{hostNameOrKey}' is already running.",
                    ExecutedAt = clock(),
                };
            }

            try
            {
                LabStageHealthResult result = await controlService
                    .CheckHostAsync(hostNameOrKey, snap, ct)
                    .ConfigureAwait(false);
                if (!result.SkippedOwnerHold && result.Probe != null && !string.IsNullOrWhiteSpace(result.Probe.StageKey))
                {
                    UpdateCachedHostProbe(result.Probe);
                }

                SafeRefreshAfterAction("check-host");
                return result;
            }
            finally
            {
                ReleaseGuard(guardKey);
            }
        }

        public async Task<LabRestAllResult> RestAllIdleTargetsAsync(CancellationToken ct = default)
        {
            ThrowIfDisposed();
            if (!TryAcquireGuard(RestAllGuardKey))
            {
                return new LabRestAllResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    AlreadyInFlight = true,
                    Message = "Rest All Idle Targets is already running.",
                    ExecutedAt = clock(),
                };
            }

            try
            {
                LabRestAllResult result = await controlService
                    .RestAllIdleTargetsAsync(ct)
                    .ConfigureAwait(false);

                if (result.RestedKeys.Count > 0)
                {
                    LabInventorySnapshot snap = LatestSnapshot;
                    var stageKeys = new HashSet<string>(
                        snap.Targets.Where(t => t.Group == LabTargetGroup.WindowsStages).Select(t => t.Key),
                        StringComparer.OrdinalIgnoreCase);

                    foreach (string restedKey in result.RestedKeys)
                    {
                        if (stageKeys.Contains(restedKey))
                        {
                            MergeStageObservedState(restedKey, LabTargetState.Sleeping, result.ExecutedAt, "VM saved cleanly.");
                        }
                    }
                }

                SafeRefreshAfterAction("rest-all-idle");
                return result;
            }
            finally
            {
                ReleaseGuard(RestAllGuardKey);
            }
        }

        public async Task<LabOwnerHoldResult> SetOwnerHoldAsync(
            string targetKey,
            bool enabled,
            string? reason = null,
            bool confirmForeignOverride = false,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            string guardKey = TargetGuardKey(targetKey ?? string.Empty);
            if (!TryAcquireGuard(guardKey))
            {
                return new LabOwnerHoldResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    TargetKey = targetKey ?? string.Empty,
                    AlreadyInFlight = true,
                    Message = $"An operation for '{targetKey}' is already running.",
                    ExecutedAt = clock(),
                };
            }

            try
            {
                LabOwnerHoldResult result = await controlService
                    .SetOwnerHoldAsync(targetKey ?? string.Empty, enabled, reason, confirmForeignOverride, ct)
                    .ConfigureAwait(false);
                SafeRefreshAfterAction("owner-hold");
                return result;
            }
            finally
            {
                ReleaseGuard(guardKey);
            }
        }

        public async Task<LabSweepStaleResult> SweepStaleLeasesAsync(CancellationToken ct = default)
        {
            ThrowIfDisposed();
            if (!TryAcquireGuard(SweepGuardKey))
            {
                return new LabSweepStaleResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    AlreadyInFlight = true,
                    Message = "Stale-lease sweep is already running.",
                    ExecutedAt = clock(),
                };
            }

            try
            {
                LabSweepStaleResult result = await controlService
                    .SweepStaleLeasesAsync(ct)
                    .ConfigureAwait(false);
                SafeRefreshAfterAction("sweep-stale");
                return result;
            }
            finally
            {
                ReleaseGuard(SweepGuardKey);
            }
        }

        public async Task<LabApkInstallResult> InstallAndLaunchApkAsync(
            string deviceSerial,
            string apkPath,
            string? packageId = null,
            bool allowOwnerHoldTarget = false,
            CancellationToken ct = default)
        {
            ThrowIfDisposed();
            string guardKey = TargetGuardKey(deviceSerial ?? string.Empty);
            if (!TryAcquireGuard(guardKey))
            {
                return new LabApkInstallResult
                {
                    Ok = false,
                    Outcome = LabActionOutcome.Refused,
                    DeviceSerial = deviceSerial ?? string.Empty,
                    ApkPath = apkPath ?? string.Empty,
                    PackageId = packageId ?? string.Empty,
                    AlreadyInFlight = true,
                    Message = $"An operation for '{deviceSerial}' is already running.",
                    ExecutedAt = clock(),
                };
            }

            try
            {
                LabInventorySnapshot snap = LatestSnapshot;
                LabApkInstallResult result = await controlService
                    .InstallAndLaunchApkAsync(deviceSerial ?? string.Empty, apkPath ?? string.Empty, packageId, allowOwnerHoldTarget, snap, ct)
                    .ConfigureAwait(false);
                SafeRefreshAfterAction("apk-install");
                return result;
            }
            finally
            {
                ReleaseGuard(guardKey);
            }
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0)
            {
                return;
            }

            Stop();
            try
            {
                disposeCts.Cancel();
            }
            catch (ObjectDisposedException)
            {
                // Already disposed.
            }
            try
            {
                disposeCts.Dispose();
            }
            catch (ObjectDisposedException)
            {
                // Already disposed.
            }
        }

        public async Task<LabInventorySnapshot> RefreshAndroidDevicesAsync(CancellationToken ct = default)
        {
            ThrowIfDisposed();
            if (options.ReadAndroidPassiveInput != null)
            {
                return RefreshNow();
            }

            if (Interlocked.CompareExchange(ref androidRefreshInFlight, 1, 0) != 0)
            {
                return LatestSnapshot;
            }

            try
            {
                CancellationTokenSource linkedCts;
                try
                {
                    linkedCts = CancellationTokenSource.CreateLinkedTokenSource(ct, disposeCts.Token);
                }
                catch (ObjectDisposedException)
                {
                    return LatestSnapshot;
                }

                using (linkedCts)
                {
                    LabAndroidPassiveInput input = await controlService
                        .ProbeAndroidDevicesAsync(linkedCts.Token)
                        .ConfigureAwait(false);
                    if (Volatile.Read(ref disposed) != 0)
                    {
                        return LatestSnapshot;
                    }

                    lock (gate)
                    {
                        cachedAndroidInput = input;
                    }

                    SafeRefreshAfterAction("android-devices");
                    return LatestSnapshot;
                }
            }
            finally
            {
                Interlocked.Exchange(ref androidRefreshInFlight, 0);
            }
        }

        public void TriggerAndroidRefreshBackground()
        {
            if (Volatile.Read(ref disposed) != 0 || options.ReadAndroidPassiveInput != null)
            {
                return;
            }

            _ = Task.Run(async () =>
            {
                try
                {
                    await RefreshAndroidDevicesAsync(disposeCts.Token).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    // Cancelled during shutdown.
                }
                catch (ObjectDisposedException)
                {
                    // Disposed during shutdown.
                }
            });
        }

        private LabAndroidPassiveInput? GetCachedAndroidInput()
        {
            lock (gate)
            {
                return cachedAndroidInput;
            }
        }

        private LabInventorySnapshot ExecutePassiveRefresh(
            DateTimeOffset evaluatedAt,
            string reason,
            Dictionary<string, StampEntry> currentStamp)
        {
            Dictionary<string, LabStageProbeMetadata> probeCopy;
            Dictionary<string, LabStageProbeMetadata> hostProbeCopy;
            lock (gate)
            {
                probeCopy = new Dictionary<string, LabStageProbeMetadata>(cachedStageProbes, StringComparer.OrdinalIgnoreCase);
                hostProbeCopy = new Dictionary<string, LabStageProbeMetadata>(cachedHostProbes, StringComparer.OrdinalIgnoreCase);
            }

            LabAndroidPassiveInput? androidInput = options.ReadAndroidPassiveInput != null
                ? options.ReadAndroidPassiveInput()
                : GetCachedAndroidInput();
            LabInventorySnapshot snapshot = reader.Read(portfolioRoot, new LabInventoryReadOptions
            {
                StageConfigPath = options.StageConfigPath,
                DeliveryRoot = options.DeliveryRoot,
                NodeMapPath = options.NodeMapPath,
                CurrentSessionId = options.CurrentSessionId,
                CurrentHolder = options.CurrentHolder,
                ConfiguredBrowserProfiles = options.ConfiguredBrowserProfiles,
                CachedStageProbes = probeCopy,
                CachedHostProbes = hostProbeCopy,
                Now = evaluatedAt,
                IsProcessAlive = options.IsProcessAlive,
                GetTranscriptLastWrite = options.GetTranscriptLastWrite,
                AndroidDevicesJson = androidInput?.AndroidDevicesJson,
                AdbDevicesLongOutput = androidInput?.AdbDevicesLongOutput,
                AdbMissing = androidInput?.AdbMissing ?? false,
            });

            long nextSequence;
            lock (gate)
            {
                latestSnapshot = snapshot;
                lastStamp = currentStamp;
                initialized = true;
                nextSequence = ++sequence;
            }

            Interlocked.Increment(ref reloadCount);
            RaiseSnapshotUpdated(snapshot, nextSequence, reason, evaluatedAt);
            return snapshot;
        }

        private void SafeRefreshAfterAction(string reason)
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                return;
            }

            DateTimeOffset now = clock();
            Dictionary<string, StampEntry> currentStamp = ComputeStamp();
            ExecutePassiveRefresh(now, reason, currentStamp);
        }

        private void MergeStageObservedState(
            string stageKey,
            LabTargetState observedState,
            DateTimeOffset probedAt,
            string diagnostic)
        {
            if (string.IsNullOrWhiteSpace(stageKey))
            {
                return;
            }

            lock (gate)
            {
                cachedStageProbes.TryGetValue(stageKey, out LabStageProbeMetadata? existing);
                cachedStageProbes[stageKey] = new LabStageProbeMetadata
                {
                    StageKey = stageKey,
                    ObservedState = observedState,
                    Resolution = existing?.Resolution ?? string.Empty,
                    DisplayScale = existing?.DisplayScale ?? string.Empty,
                    FreeDiskText = existing?.FreeDiskText ?? string.Empty,
                    Diagnostic = diagnostic ?? existing?.Diagnostic ?? string.Empty,
                    ProbedAt = probedAt,
                };
            }
        }

        private Dictionary<string, StampEntry> ComputeStamp()
        {
            var stamps = new Dictionary<string, StampEntry>(StringComparer.OrdinalIgnoreCase);

            AddFileStamp(stamps, ResolveStageConfigPath());
            AddFileStamp(stamps, Path.Combine(portfolioRoot, "registry.json"));
            AddFileStamp(stamps, Path.Combine(portfolioRoot, "repos.json"));
            if (!string.IsNullOrWhiteSpace(options.NodeMapPath))
            {
                AddFileStamp(stamps, options.NodeMapPath);
            }

            AddDirectoryJsonStamps(stamps, Path.Combine(portfolioRoot, "devices"));
            string resourcesRoot = Path.Combine(portfolioRoot, "resources");
            foreach (string subDir in ResourceSubDirs)
            {
                AddDirectoryJsonStamps(stamps, Path.Combine(resourcesRoot, subDir));
            }

            if (!string.IsNullOrWhiteSpace(options.DeliveryRoot) && Directory.Exists(options.DeliveryRoot))
            {
                AddDirStamp(stamps, options.DeliveryRoot);
                try
                {
                    foreach (string dir in PqFileEngineBridge.ListDirectories(options.DeliveryRoot))
                    {
                        AddFileStamp(stamps, Path.Combine(dir, "LATEST"));
                    }
                }
                catch (Exception)
                {
                    // Ignore unreadable delivery root entries.
                }
            }

            return stamps;
        }

        private string ResolveStageConfigPath()
        {
            if (!string.IsNullOrWhiteSpace(options.StageConfigPath))
            {
                return options.StageConfigPath.Trim();
            }

            string? envPath = Environment.GetEnvironmentVariable("SZA_STAGE_CONFIG");
            if (!string.IsNullOrWhiteSpace(envPath))
            {
                return envPath.Trim();
            }

            return Path.Combine(portfolioRoot, "stage.json");
        }

        private static void AddDirectoryJsonStamps(Dictionary<string, StampEntry> stamps, string dirPath)
        {
            AddDirStamp(stamps, dirPath);
            if (!Directory.Exists(dirPath))
            {
                return;
            }

            try
            {
                foreach (string file in PqFileEngineBridge.ListFiles(dirPath, "*.json"))
                {
                    AddFileStamp(stamps, file);
                }
            }
            catch (Exception)
            {
                // Ignore unreadable directory entries; passive reader reports warnings.
            }
        }

        private static void AddDirStamp(Dictionary<string, StampEntry> stamps, string dirPath)
        {
            try
            {
                if (!Directory.Exists(dirPath))
                {
                    stamps["dir:" + dirPath] = new StampEntry(exists: false, 0, 0);
                    return;
                }

                DateTime utc = Directory.GetLastWriteTimeUtc(dirPath);
                stamps["dir:" + dirPath] = new StampEntry(exists: true, utc.Ticks, 0);
            }
            catch (Exception)
            {
                stamps["dir:" + dirPath] = new StampEntry(exists: false, -1, 0);
            }
        }

        private static void AddFileStamp(Dictionary<string, StampEntry> stamps, string filePath)
        {
            if (string.IsNullOrWhiteSpace(filePath))
            {
                return;
            }

            try
            {
                var info = new FileInfo(filePath);
                if (!info.Exists)
                {
                    stamps["file:" + filePath] = new StampEntry(exists: false, 0, 0);
                    return;
                }

                stamps["file:" + filePath] = new StampEntry(exists: true, info.LastWriteTimeUtc.Ticks, info.Length);
            }
            catch (Exception)
            {
                stamps["file:" + filePath] = new StampEntry(exists: false, -1, 0);
            }
        }

        private static bool StampsEqual(
            Dictionary<string, StampEntry> a,
            Dictionary<string, StampEntry> b)
        {
            if (a.Count != b.Count)
            {
                return false;
            }

            foreach (KeyValuePair<string, StampEntry> pair in a)
            {
                if (!b.TryGetValue(pair.Key, out StampEntry other) || !pair.Value.Equals(other))
                {
                    return false;
                }
            }

            return true;
        }

        private static string ResolveStageKeyOrRaw(LabInventorySnapshot snap, string? stageNameOrKey)
        {
            if (string.IsNullOrWhiteSpace(stageNameOrKey))
            {
                return string.Empty;
            }

            string needle = stageNameOrKey.Trim();
            LabTargetCard? match = snap.Targets.FirstOrDefault(t =>
                t.Group == LabTargetGroup.WindowsStages &&
                (string.Equals(t.Key, needle, StringComparison.OrdinalIgnoreCase) ||
                 string.Equals(t.DisplayName, needle, StringComparison.OrdinalIgnoreCase) ||
                 string.Equals(t.SshAlias, needle, StringComparison.OrdinalIgnoreCase) ||
                 string.Equals(t.VmName, needle, StringComparison.OrdinalIgnoreCase)));
            return match?.Key ?? needle;
        }

        private static string ResolveHostKeyOrRaw(LabInventorySnapshot snap, string? hostNameOrKey)
        {
            if (string.IsNullOrWhiteSpace(hostNameOrKey))
            {
                return string.Empty;
            }

            string needle = hostNameOrKey.Trim();
            LabTargetCard? match = snap.Targets.FirstOrDefault(t =>
                t.Group == LabTargetGroup.Computers &&
                (string.Equals(t.Key, needle, StringComparison.OrdinalIgnoreCase) ||
                 string.Equals(t.DisplayName, needle, StringComparison.OrdinalIgnoreCase) ||
                 string.Equals(t.SshAlias, needle, StringComparison.OrdinalIgnoreCase)));
            return match?.Key ?? needle;
        }

        private static string TargetGuardKey(string rawKey)
        {
            return "target:" + rawKey.Trim();
        }

        private bool TryAcquireGuard(string guardKey)
        {
            lock (gate)
            {
                return inFlightKeys.Add(guardKey);
            }
        }

        private void ReleaseGuard(string guardKey)
        {
            lock (gate)
            {
                inFlightKeys.Remove(guardKey);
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
                if (Volatile.Read(ref disposed) == 0)
                {
                    RefreshIfChanged();
                }
            }
            catch (ObjectDisposedException)
            {
                // Ignore race with Dispose().
            }
            finally
            {
                Interlocked.Exchange(ref timerInFlight, 0);
            }
        }

        private void RaiseSnapshotUpdated(
            LabInventorySnapshot snapshot,
            long seq,
            string reason,
            DateTimeOffset updatedAt)
        {
            EventHandler<LabSnapshotUpdatedEventArgs>? handler = SnapshotUpdated;
            if (handler != null)
            {
                handler(this, new LabSnapshotUpdatedEventArgs(snapshot, seq, reason, updatedAt));
            }
        }

        private void ThrowIfDisposed()
        {
            if (Volatile.Read(ref disposed) != 0)
            {
                throw new ObjectDisposedException(nameof(LabCoordinator));
            }
        }
    }
}
