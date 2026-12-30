#nullable enable
// CANONR-1009 (child 2/5 of CANONR-0936): live multi-worker observatory state coordinator, phase pill derivation,
// events.jsonl pass.beat fallback heartbeats, 10-minute Recently Finished retention, calm empty-state diagnosis,
// and strictly read-only in-process IWorkerObservatoryFeed seam (zero listening network ports, invariant 11).
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;

namespace PQShell.Modern.Observatory
{
    public static class ObservatoryPhasePills
    {
        public const string Starting = "Starting";
        public const string Planning = "Planning";
        public const string Reading = "Reading";
        public const string Editing = "Editing";
        public const string RunningTests = "Running tests";
        public const string Auditing = "Auditing";
        public const string Draining = "Draining";
        public const string Idle = "Idle";
        public const string HeartbeatOnly = "Heartbeat only";

        public static readonly IReadOnlyList<string> All = new[]
        {
            Starting,
            Planning,
            Reading,
            Editing,
            RunningTests,
            Auditing,
            Draining,
            Idle,
            HeartbeatOnly,
        };
    }

    public sealed class ObservatoryQueuedTicket
    {
        public string Repo { get; init; } = "";
        public string TicketId { get; init; } = "";
        public string Target { get; init; } = "";
        public string Status { get; init; } = "";
        public long Package { get; init; }
        public bool IsPinned { get; init; }
    }

    public sealed class ObservatoryEmptyState
    {
        public ObservatoryEmptyReason Reason { get; init; }
        public string Headline { get; init; } = "";
        public string Detail { get; init; } = "";
        public IReadOnlyList<ObservatoryQueuedTicket> UpcomingTickets { get; init; } = Array.Empty<ObservatoryQueuedTicket>();
    }

    public sealed class ObservatorySnapshot
    {
        public long Sequence { get; init; }
        public DateTime CapturedAtUtc { get; init; }
        public IReadOnlyList<WorkerCardSnapshot> ActiveWorkers { get; init; } = Array.Empty<WorkerCardSnapshot>();
        public IReadOnlyList<FinishedWorkerSummary> RecentlyFinished { get; init; } = Array.Empty<FinishedWorkerSummary>();
        public ObservatoryEmptyState? EmptyState { get; init; }
        public bool IsEmpty => ActiveWorkers.Count == 0;
        public bool GlobalStopPresent { get; init; }
        public bool Paused { get; init; }
        public int QuietWarningCount { get; init; }
        public int ThrashDangerCount { get; init; }

        public static ObservatorySnapshot CreateInitial(DateTime capturedAtUtc) => new ObservatorySnapshot
        {
            Sequence = 0,
            CapturedAtUtc = capturedAtUtc,
            EmptyState = new ObservatoryEmptyState
            {
                Reason = ObservatoryEmptyReason.Idle,
                Headline = "Idle",
                Detail = "No active workers running.",
            },
        };
    }

    public sealed class ObservatorySnapshotEventArgs : EventArgs
    {
        public ObservatorySnapshotEventArgs(ObservatorySnapshot snapshot)
        {
            Snapshot = snapshot ?? throw new ArgumentNullException(nameof(snapshot));
        }

        public ObservatorySnapshot Snapshot { get; }
    }

    /// <summary>
    /// Strictly read-only in-process feed seam for Observatory views and future Remote Bridge streaming
    /// (CANONR-0943/CANONR-0944). Zero mutation methods and zero listening network ports.
    /// </summary>
    public interface IWorkerObservatoryFeed
    {
        ObservatorySnapshot CurrentSnapshot { get; }
        event EventHandler<ObservatorySnapshotEventArgs>? SnapshotUpdated;
        IReadOnlyList<WorkerActivityEntry> GetWorkerEntries(int slot, int max = WorkerActivityRingBuffer.DefaultCapacity);
    }

    public sealed class ObservatoryCoordinatorOptions
    {
        public WorkerStallDetectorOptions StallOptions { get; init; } = new WorkerStallDetectorOptions();
        public TimeSpan RecentlyFinishedRetention { get; init; } = TimeSpan.FromMinutes(10);
        public TimeSpan PollInterval { get; init; } = TimeSpan.FromSeconds(4);
        public TimeSpan StartingGrace { get; init; } = TimeSpan.FromSeconds(30);
        public int RingCapacity { get; init; } = WorkerActivityRingBuffer.DefaultCapacity;
        public int RecentPassFetchLimit { get; init; } = 30;
        public int TopQueuedLimit { get; init; } = 5;
        public string? ModelPricesPath { get; init; }
        public string? HomeDir { get; init; }
        public Func<string, string?>? RepoPathResolver { get; init; }
    }

    public sealed class WorkerObservatoryCoordinator : IWorkerObservatoryFeed, IDisposable
    {
        private const int MaxRetainedFinished = 100;
        private static readonly TimeSpan BeatMatchSlack = TimeSpan.FromSeconds(15);

        private static readonly Regex AuditCommandRegex = new Regex(
            @"\b(check-rules|check-contracts|check-compliance|assert-portable|spec_catalog[/\\](validate|update)|audit)\b",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);
        private static readonly Regex TestOrBuildCommandRegex = new Regex(
            @"\b(pytest|jest|vitest|mocha|phpunit|Invoke-Pester|run-tier)\b|\b(dotnet|go|cargo|npm|pnpm|yarn)\s+(test|build)\b|\.tests?\.(ps1|py)\b",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);
        private static readonly Regex ReadCommandRegex = new Regex(
            @"(^|[\s;|&""'])(Get-Content|cat|rg|Select-String|git\s+(status|diff|log)|filedo\s+(list|find|read))\b",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);
        private static readonly Regex AuditNoteRegex = new Regex(
            @"\b(self-audit|cross-audit|auditing|audit verdict|last audit|stage 5)\b",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);
        private static readonly Regex PlanningNoteRegex = new Regex(
            @"\b(plan|planning|design|approach|triage|architecture|spec|stage 1|stage 2)\b",
            RegexOptions.IgnoreCase | RegexOptions.Compiled);

        private readonly IPortfolioDataService dataService;
        private readonly ObservatoryCoordinatorOptions options;
        private readonly Func<DateTimeOffset> clock;
        private readonly WorkerStallDetector stallDetector;
        private readonly ModelPrices? prices;
        private readonly EventBeatTailReader beatReader = new EventBeatTailReader();

        private readonly object stateGate = new object();
        private readonly object pollGate = new object();
        private readonly Dictionary<int, SlotTracker> trackers = new Dictionary<int, SlotTracker>();
        private readonly Dictionary<string, FinishedEntryRecord> retainedFinished = new Dictionary<string, FinishedEntryRecord>(StringComparer.Ordinal);
        private readonly Dictionary<string, SlotExitHint> exitHints = new Dictionary<string, SlotExitHint>(StringComparer.OrdinalIgnoreCase);

        private ObservatorySnapshot currentSnapshot;
        private long sequence;
        private Task<ObservatorySnapshot>? inFlightPoll;
        private Timer? timer;
        private CancellationTokenSource? timerCts;
        private bool disposed;

        public WorkerObservatoryCoordinator(
            IPortfolioDataService dataService,
            ObservatoryCoordinatorOptions? options = null,
            Func<DateTimeOffset>? clock = null,
            WorkerStallDetector? stallDetector = null)
        {
            this.dataService = dataService ?? throw new ArgumentNullException(nameof(dataService));
            this.options = options ?? new ObservatoryCoordinatorOptions();
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);
            this.stallDetector = stallDetector ?? new WorkerStallDetector(this.options.StallOptions, this.clock);
            prices = LoadModelPrices(this.options.ModelPricesPath);
            currentSnapshot = ObservatorySnapshot.CreateInitial(this.clock().ToUniversalTime().UtcDateTime);
        }

        public WorkerStallDetector StallDetector => stallDetector;

        public ObservatorySnapshot CurrentSnapshot
        {
            get { lock (stateGate) return currentSnapshot; }
        }

        public event EventHandler<ObservatorySnapshotEventArgs>? SnapshotUpdated;

        public IReadOnlyList<WorkerActivityEntry> GetWorkerEntries(int slot, int max = WorkerActivityRingBuffer.DefaultCapacity)
        {
            lock (stateGate)
            {
                return trackers.TryGetValue(slot, out SlotTracker? tracker)
                    ? tracker.Buffer.Snapshot(max)
                    : Array.Empty<WorkerActivityEntry>();
            }
        }

        public void Start()
        {
            lock (pollGate)
            {
                if (disposed || timer != null) return;
                timerCts = new CancellationTokenSource();
                TimeSpan interval = options.PollInterval >= TimeSpan.FromMilliseconds(100)
                    ? options.PollInterval
                    : TimeSpan.FromSeconds(4);
                CancellationToken token = timerCts.Token;
                timer = new Timer(_ => OnTimerTick(token), null, TimeSpan.Zero, interval);
            }
        }

        public void Stop()
        {
            Timer? t;
            CancellationTokenSource? cts;
            lock (pollGate)
            {
                t = timer;
                timer = null;
                cts = timerCts;
                timerCts = null;
            }
            if (cts != null)
            {
                try { cts.Cancel(); } catch (ObjectDisposedException) { }
                cts.Dispose();
            }
            t?.Dispose();
        }

        public void Dispose()
        {
            lock (pollGate)
            {
                if (disposed) return;
                disposed = true;
            }
            Stop();
        }

        /// <summary>
        /// Coalesced single-flight poll: concurrent callers share the active poll task instead of
        /// issuing overlapping reads against <see cref="IPortfolioDataService"/>.
        /// </summary>
        public Task<ObservatorySnapshot> PollOnceAsync(CancellationToken ct = default)
        {
            lock (pollGate)
            {
                if (inFlightPoll != null && !inFlightPoll.IsCompleted)
                {
                    return inFlightPoll;
                }
                Task<ObservatorySnapshot> task = RunPollWithCleanupAsync(ct);
                inFlightPoll = task;
                return task;
            }
        }

        /// <summary>False skips a timer tick; the shell sets it so an unseen panel reads nothing.</summary>
        public static Func<bool> PollDue { get; set; } = static () => true;

        private void OnTimerTick(CancellationToken ct)
        {
            if (ct.IsCancellationRequested) return;
            if (!PollDue()) return;
            try
            {
                _ = PollOnceAsync(ct).ContinueWith(
                    _ => { },
                    CancellationToken.None,
                    TaskContinuationOptions.OnlyOnFaulted | TaskContinuationOptions.ExecuteSynchronously,
                    TaskScheduler.Default);
            }
            catch (ObjectDisposedException) { }
            catch (OperationCanceledException) { }
        }

        private async Task<ObservatorySnapshot> RunPollWithCleanupAsync(CancellationToken ct)
        {
            try
            {
                return await RunPollCoreAsync(ct).ConfigureAwait(false);
            }
            finally
            {
                lock (pollGate)
                {
                    inFlightPoll = null;
                }
            }
        }

        private async Task<ObservatorySnapshot> RunPollCoreAsync(CancellationToken ct)
        {
            IReadOnlyList<PortfolioWorkerItem> workers = await dataService.GetWorkersAsync(ct).ConfigureAwait(false);
            PortfolioStopState stopState = await dataService.GetStopStateAsync(ct).ConfigureAwait(false);
            IReadOnlyList<PortfolioProviderItem> providers = await dataService.GetProvidersAsync(ct).ConfigureAwait(false);
            PortfolioQueueSnapshot queue = await dataService.GetQueueAsync(ct).ConfigureAwait(false);
            IReadOnlyList<PortfolioPassItem> recentPasses = await dataService.GetRecentPassesAsync(
                Math.Max(1, options.RecentPassFetchLimit), ct).ConfigureAwait(false);
            IReadOnlyList<PortfolioRepoItem> repos = await dataService.GetRepositoriesAsync(ct).ConfigureAwait(false);

            DateTimeOffset nowDto = clock().ToUniversalTime();
            DateTime nowUtc = nowDto.UtcDateTime;

            var repoPaths = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < repos.Count; i++)
            {
                PortfolioRepoItem r = repos[i];
                if (!string.IsNullOrWhiteSpace(r.Key) && !string.IsNullOrWhiteSpace(r.Path))
                {
                    repoPaths[r.Key] = r.Path;
                }
            }

            IReadOnlyList<BeatRecord> newBeats = beatReader.Poll(dataService.PortfolioRoot, nowUtc);

            var aliveWorkers = new List<PortfolioWorkerItem>();
            for (int i = 0; i < workers.Count; i++)
            {
                if (workers[i] != null && workers[i].Alive) aliveWorkers.Add(workers[i]);
            }
            aliveWorkers.Sort((a, b) => a.Slot.CompareTo(b.Slot));

            var cards = new List<WorkerCardSnapshot>(aliveWorkers.Count);
            int quietCount = 0;
            int thrashCount = 0;
            ObservatorySnapshot snapshot;

            lock (stateGate)
            {
                var aliveBySlot = new Dictionary<int, PortfolioWorkerItem>(aliveWorkers.Count);
                foreach (PortfolioWorkerItem w in aliveWorkers) aliveBySlot[w.Slot] = w;

                // Detect exited slots or slots that moved to a different pass.
                var exitedSlots = new List<int>();
                foreach (KeyValuePair<int, SlotTracker> kv in trackers)
                {
                    SlotTracker prev = kv.Value;
                    if (!aliveBySlot.TryGetValue(kv.Key, out PortfolioWorkerItem? current)
                        || !string.Equals(prev.PassKey, BuildPassKey(current), StringComparison.Ordinal))
                    {
                        RecordExitedSlot(prev, recentPasses, nowUtc);
                        exitedSlots.Add(kv.Key);
                    }
                }
                foreach (int slot in exitedSlots) trackers.Remove(slot);

                // Ingest recent finished passes and prune expired retention records.
                IngestRecentPasses(recentPasses, nowUtc);
                PruneExpiredFinished(nowUtc);

                // Update active slots and assemble cards.
                foreach (PortfolioWorkerItem w in aliveWorkers)
                {
                    string passKey = BuildPassKey(w);
                    if (!trackers.TryGetValue(w.Slot, out SlotTracker? tracker))
                    {
                        DateTime? parsedSince = ParseUtc(w.Since) ?? ParseUtc(w.StartedAt);
                        tracker = new SlotTracker
                        {
                            Slot = w.Slot,
                            PassKey = passKey,
                            Repo = w.Repository ?? "",
                            TicketId = w.Ticket ?? "",
                            Title = w.Title ?? "",
                            StartedAtUtc = parsedSince ?? nowUtc,
                            FirstObservedAtUtc = nowUtc,
                            TranscriptKind = TranscriptFileLocator.KindOfProvider(w.Agent),
                            StreamMode = WorkerStreamMode.HeartbeatOnly,
                            Buffer = new WorkerActivityRingBuffer(Math.Max(1, options.RingCapacity)),
                        };
                        trackers[w.Slot] = tracker;
                    }
                    else
                    {
                        tracker.Repo = w.Repository ?? tracker.Repo;
                        tracker.TicketId = w.Ticket ?? tracker.TicketId;
                        if (!string.IsNullOrEmpty(w.Title)) tracker.Title = w.Title;
                    }

                    // Locate live transcript when not attached yet.
                    if (!string.IsNullOrEmpty(w.Ticket) && tracker.StreamMode != WorkerStreamMode.LiveTranscript)
                    {
                        string? repoPath = ResolveRepoPath(w.Repository, repoPaths);
                        if (tracker.TranscriptKind == TranscriptKind.None)
                        {
                            string prov = string.IsNullOrWhiteSpace(w.Agent) ? "this provider" : w.Agent.Trim();
                            tracker.StreamReason = prov + " writes no live intermediate transcript";
                        }
                        else if (!string.IsNullOrEmpty(repoPath))
                        {
                            TranscriptLocation loc = TranscriptFileLocator.Locate(
                                w.Agent, repoPath!, w.Ticket, tracker.StartedAtUtc, options.HomeDir);
                            tracker.StreamMode = loc.Mode;
                            tracker.StreamReason = loc.Reason;
                            if (loc.Mode == WorkerStreamMode.LiveTranscript && !string.IsNullOrEmpty(loc.Path))
                            {
                                tracker.TranscriptPath = loc.Path;
                                tracker.Parser = new StructuredTranscriptParser(loc.Kind, prices);
                                tracker.StreamReason = "";
                            }
                        }
                        else
                        {
                            tracker.StreamReason = "repository path unavailable for transcript lookup";
                        }
                    }

                    // Poll appended live transcript entries.
                    if (tracker.StreamMode == WorkerStreamMode.LiveTranscript
                        && tracker.Parser != null
                        && !string.IsNullOrEmpty(tracker.TranscriptPath))
                    {
                        try
                        {
                            IReadOnlyList<WorkerActivityEntry> appended = tracker.Parser.Poll(tracker.TranscriptPath!);
                            for (int j = 0; j < appended.Count; j++)
                            {
                                WorkerActivityEntry entry = appended[j];
                                tracker.Buffer.Add(entry);
                                DateTime entryUtc = ToUtc(entry.TimestampUtc);
                                if (!tracker.LastTranscriptActivityUtc.HasValue || entryUtc > tracker.LastTranscriptActivityUtc.Value)
                                {
                                    tracker.LastTranscriptActivityUtc = entryUtc;
                                }
                            }
                        }
                        catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
                        {
                            // Keep existing state and retry on the next poll.
                        }
                    }

                    // Apply events.jsonl pass.beat fallback heartbeats matching this slot/pass.
                    ApplyMatchingBeats(tracker, w, newBeats);

                    // Merge last-activity timestamp; fall back to FirstObservedAtUtc only when no signal exists.
                    DateTime? lastActivityUtc = MaxUtc(
                        tracker.LastTranscriptActivityUtc,
                        tracker.LastBeatUtc,
                        ParseUtc(w.Seen),
                        ParseUtc(w.Since));
                    if (!lastActivityUtc.HasValue) lastActivityUtc = tracker.FirstObservedAtUtc;

                    IReadOnlyList<WorkerActivityEntry> allEntries = tracker.Buffer.Snapshot(tracker.Buffer.Capacity);
                    TimeSpan elapsed = nowUtc - tracker.StartedAtUtc;
                    if (elapsed < TimeSpan.Zero) elapsed = TimeSpan.Zero;

                    string phasePill = DerivePhasePill(
                        w,
                        stopState,
                        tracker.StreamMode,
                        tracker.TranscriptKind,
                        elapsed,
                        allEntries,
                        tracker.LastBeatUtc.HasValue,
                        options.StartingGrace);

                    WorkerStallAssessment assessment = stallDetector.Evaluate(true, lastActivityUtc, allEntries);
                    if (assessment.Level == ObservatoryAlertLevel.QuietWarning) quietCount++;
                    else if (assessment.Level == ObservatoryAlertLevel.ThrashDanger) thrashCount++;

                    string model = tracker.Parser != null && !string.IsNullOrEmpty(tracker.Parser.Model)
                        ? tracker.Parser.Model
                        : (w.Model ?? "");

                    cards.Add(new WorkerCardSnapshot
                    {
                        Slot = w.Slot,
                        Pid = w.Pid,
                        Repo = w.Repository ?? "",
                        TicketId = w.Ticket ?? "",
                        Title = w.Title ?? "",
                        Provider = w.Agent ?? "",
                        Model = model,
                        PinnedRepo = w.PinnedRepo ?? "",
                        StrictRepo = w.StrictRepo,
                        WorkMode = w.WorkMode ?? "",
                        PhasePill = phasePill,
                        StreamMode = tracker.StreamMode,
                        StreamReason = tracker.StreamReason,
                        Elapsed = elapsed,
                        LastActivityUtc = lastActivityUtc,
                        LastActivityAge = assessment.LastActivityAge,
                        EstimatedCostUsd = tracker.Parser?.EstimatedCostUsd,
                        AlertLevel = assessment.Level,
                        AlertReason = assessment.Reason,
                        ErrorCount = tracker.Buffer.ErrorCount,
                        RecentEntries = allEntries,
                    });
                }

                List<FinishedWorkerSummary> finishedList = retainedFinished.Values
                    .OrderByDescending(r => r.Summary.FinishedAtUtc)
                    .Take(MaxRetainedFinished)
                    .Select(r => r.Summary)
                    .ToList();

                ObservatoryEmptyState? emptyState = cards.Count == 0
                    ? DiagnoseEmptyState(stopState, providers, queue, repos, nowDto, options.TopQueuedLimit)
                    : null;

                sequence++;
                snapshot = new ObservatorySnapshot
                {
                    Sequence = sequence,
                    CapturedAtUtc = nowUtc,
                    ActiveWorkers = cards,
                    RecentlyFinished = finishedList,
                    EmptyState = emptyState,
                    GlobalStopPresent = stopState.GlobalStopPresent,
                    Paused = stopState.Paused,
                    QuietWarningCount = quietCount,
                    ThrashDangerCount = thrashCount,
                };
                currentSnapshot = snapshot;
            }

            SnapshotUpdated?.Invoke(this, new ObservatorySnapshotEventArgs(snapshot));
            return snapshot;
        }

        public static string DerivePhasePill(
            PortfolioWorkerItem worker,
            PortfolioStopState? stopState,
            WorkerStreamMode streamMode,
            TranscriptKind transcriptKind,
            TimeSpan elapsed,
            IReadOnlyList<WorkerActivityEntry>? entries,
            bool hasBeat,
            TimeSpan startingGrace)
        {
            if (worker == null) return ObservatoryPhasePills.Idle;

            if (PqStopGrammar.GetApplicableStop(stopState, worker.Slot, worker.Repository, worker.Agent, worker.Target) != null
                || !string.IsNullOrWhiteSpace(worker.DrainCarry))
            {
                return ObservatoryPhasePills.Draining;
            }

            if (string.IsNullOrWhiteSpace(worker.Repository) && string.IsNullOrWhiteSpace(worker.Ticket))
            {
                return ObservatoryPhasePills.Idle;
            }

            int count = entries?.Count ?? 0;
            if (streamMode == WorkerStreamMode.HeartbeatOnly)
            {
                if (transcriptKind != TranscriptKind.None && elapsed < startingGrace && count == 0 && !hasBeat)
                {
                    return ObservatoryPhasePills.Starting;
                }
                return ObservatoryPhasePills.HeartbeatOnly;
            }

            if (count == 0) return ObservatoryPhasePills.Starting;

            bool hasAnyToolEntry = false;
            bool sawNonHeartbeat = false;
            for (int i = 0; i < count; i++)
            {
                WorkerActivityKind k = entries![i].Kind;
                if (k != WorkerActivityKind.Heartbeat) sawNonHeartbeat = true;
                if (k == WorkerActivityKind.FileRead
                    || k == WorkerActivityKind.FileEdit
                    || k == WorkerActivityKind.CommandRun
                    || k == WorkerActivityKind.TestOutcome)
                {
                    hasAnyToolEntry = true;
                }
            }
            if (!sawNonHeartbeat) return ObservatoryPhasePills.Starting;

            for (int i = count - 1; i >= 0; i--)
            {
                WorkerActivityEntry e = entries![i];
                switch (e.Kind)
                {
                    case WorkerActivityKind.Heartbeat:
                        continue;
                    case WorkerActivityKind.StageChange:
                        string? stagePill = MatchKnownPill(e.Summary);
                        if (stagePill != null) return stagePill;
                        continue;
                    case WorkerActivityKind.TestOutcome:
                        return ObservatoryPhasePills.RunningTests;
                    case WorkerActivityKind.FileEdit:
                        return ObservatoryPhasePills.Editing;
                    case WorkerActivityKind.FileRead:
                        return ObservatoryPhasePills.Reading;
                    case WorkerActivityKind.CommandRun:
                        return ClassifyCommandPhase(e.Target, e.Summary);
                    case WorkerActivityKind.ToolError:
                        string? errPill = ClassifyToolErrorPhase(e);
                        if (errPill != null) return errPill;
                        continue;
                    case WorkerActivityKind.AgentNote:
                        string noteText = (e.Summary ?? "") + " " + (e.RawDetail ?? "");
                        if (AuditNoteRegex.IsMatch(noteText)) return ObservatoryPhasePills.Auditing;
                        if (PlanningNoteRegex.IsMatch(noteText)) return ObservatoryPhasePills.Planning;
                        if (!hasAnyToolEntry) return ObservatoryPhasePills.Planning;
                        continue;
                }
            }

            return ObservatoryPhasePills.RunningTests;
        }

        public static ObservatoryEmptyState DiagnoseEmptyState(
            PortfolioStopState? stopState,
            IReadOnlyList<PortfolioProviderItem>? providers,
            PortfolioQueueSnapshot? queue,
            IReadOnlyList<PortfolioRepoItem>? repos,
            DateTimeOffset nowUtc,
            int maxUpcoming = 5)
        {
            var upcoming = SelectUpcomingTickets(queue, repos, Math.Max(0, maxUpcoming));

            if (stopState != null && stopState.GlobalStopPresent)
            {
                string level = string.IsNullOrWhiteSpace(stopState.GlobalStopLevel) ? "pass" : stopState.GlobalStopLevel.Trim();
                return new ObservatoryEmptyState
                {
                    Reason = ObservatoryEmptyReason.Stopped,
                    Headline = "Stopped",
                    Detail = $"Global stop ({level}) is active. Clear STOP before starting new workers.",
                    UpcomingTickets = upcoming,
                };
            }

            if (stopState != null && stopState.Paused)
            {
                return new ObservatoryEmptyState
                {
                    Reason = ObservatoryEmptyReason.Paused,
                    Headline = "Paused",
                    Detail = "Portfolio dispatch is paused (PAUSE). Resume to pick the next queued ticket.",
                    UpcomingTickets = upcoming,
                };
            }

            if (providers != null && providers.Count > 0)
            {
                int enabledCount = 0;
                int blockedCount = 0;
                for (int i = 0; i < providers.Count; i++)
                {
                    PortfolioProviderItem? p = providers[i];
                    if (p == null || p.MaxParallel <= 0) continue;
                    enabledCount++;
                    bool held = p.Held && (!p.HoldUntil.HasValue || p.HoldUntil.Value > nowUtc);
                    if (p.Stopped || held) blockedCount++;
                }

                if (enabledCount > 0 && blockedCount == enabledCount)
                {
                    return new ObservatoryEmptyState
                    {
                        Reason = ObservatoryEmptyReason.ProviderLimit,
                        Headline = "Provider limit",
                        Detail = "All enabled providers are currently held or stopped.",
                        UpcomingTickets = upcoming,
                    };
                }
            }

            return new ObservatoryEmptyState
            {
                Reason = ObservatoryEmptyReason.Idle,
                Headline = "Idle",
                Detail = upcoming.Count > 0
                    ? "No active workers running. Queued tickets are ready to start."
                    : "No active workers running and no runnable tickets in the queue.",
                UpcomingTickets = upcoming,
            };
        }

        private static List<ObservatoryQueuedTicket> SelectUpcomingTickets(
            PortfolioQueueSnapshot? queue,
            IReadOnlyList<PortfolioRepoItem>? repos,
            int maxUpcoming)
        {
            var result = new List<ObservatoryQueuedTicket>();
            if (queue == null || maxUpcoming <= 0) return result;

            var blockedRepos = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (repos != null)
            {
                for (int i = 0; i < repos.Count; i++)
                {
                    PortfolioRepoItem r = repos[i];
                    if (r != null && !string.IsNullOrEmpty(r.Key) && (r.IsHeld || !r.Enabled))
                    {
                        blockedRepos.Add(r.Key);
                    }
                }
            }

            var seenTargets = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < queue.Rows.Count && result.Count < maxUpcoming; i++)
            {
                PortfolioQueueRow row = queue.Rows[i];
                if (row == null || !row.IsRunnable || row.IsHeld) continue;
                if (blockedRepos.Contains(row.Repo)) continue;
                string target = row.Target;
                if (!seenTargets.Add(target)) continue;

                result.Add(new ObservatoryQueuedTicket
                {
                    Repo = row.Repo,
                    TicketId = row.Id ?? "",
                    Target = target,
                    Status = row.Status,
                    Package = row.Package,
                    IsPinned = row.IsPinned,
                });
            }
            return result;
        }

        private void RecordExitedSlot(SlotTracker prev, IReadOnlyList<PortfolioPassItem> recentPasses, DateTime nowUtc)
        {
            if (string.IsNullOrWhiteSpace(prev.TicketId)) return;

            string ticketKey = TicketPairKey(prev.Repo, prev.TicketId);
            exitHints[ticketKey] = new SlotExitHint
            {
                Slot = prev.Slot,
                Title = prev.Title,
                CostUsd = prev.Parser?.EstimatedCostUsd,
                RecordedAtUtc = nowUtc,
            };

            // If runs.jsonl already holds the finished record for this pass, let IngestRecentPasses record it cleanly.
            for (int i = 0; i < recentPasses.Count; i++)
            {
                PortfolioPassItem p = recentPasses[i];
                if (!MatchesRepoTicket(p.Repo, p.Id, prev.Repo, prev.TicketId)) continue;
                DateTime? fin = ParseUtc(p.FinishedAt);
                if (fin.HasValue && fin.Value >= prev.StartedAtUtc - TimeSpan.FromSeconds(5))
                {
                    return;
                }
            }

            // Skip provisional entry if a matching real record was already retained recently.
            foreach (FinishedEntryRecord rec in retainedFinished.Values)
            {
                if (!rec.IsProvisional
                    && MatchesRepoTicket(rec.Summary.Repo, rec.Summary.TicketId, prev.Repo, prev.TicketId)
                    && rec.Summary.FinishedAtUtc >= prev.StartedAtUtc - TimeSpan.FromSeconds(5))
                {
                    return;
                }
            }

            TimeSpan duration = nowUtc - prev.StartedAtUtc;
            if (duration < TimeSpan.Zero) duration = TimeSpan.Zero;
            string provisionalKey = $"provisional:{prev.Slot}:{prev.Repo}:{prev.TicketId}:{prev.PassKey}";
            retainedFinished[provisionalKey] = new FinishedEntryRecord
            {
                IsProvisional = true,
                Summary = new FinishedWorkerSummary
                {
                    Slot = prev.Slot,
                    Repo = prev.Repo,
                    TicketId = prev.TicketId,
                    Title = prev.Title,
                    Agent = "",
                    Model = prev.Parser?.Model ?? "",
                    Outcome = "exited",
                    StatusBefore = "",
                    StatusAfter = "",
                    Duration = duration,
                    CostUsd = prev.Parser?.EstimatedCostUsd,
                    FinishedAtUtc = nowUtc,
                },
            };
        }

        private void IngestRecentPasses(IReadOnlyList<PortfolioPassItem> recentPasses, DateTime nowUtc)
        {
            TimeSpan retention = options.RecentlyFinishedRetention > TimeSpan.Zero
                ? options.RecentlyFinishedRetention
                : TimeSpan.FromMinutes(10);

            for (int i = 0; i < recentPasses.Count; i++)
            {
                PortfolioPassItem p = recentPasses[i];
                if (p == null) continue;
                DateTime? finishedAt = ParseUtc(p.FinishedAt);
                if (!finishedAt.HasValue) continue;
                DateTime finUtc = finishedAt.Value;
                if (nowUtc - finUtc > retention) continue;
                if (finUtc > nowUtc + TimeSpan.FromMinutes(5)) continue;

                string realKey = !string.IsNullOrEmpty(p.Pass)
                    ? "pass:" + p.Pass
                    : $"pass:{p.Repo}|{p.Id}|{finUtc:O}";

                int slot = 0;
                string title = "";
                decimal? fallbackCost = null;

                // Upgrade and remove any matching provisional record.
                List<string>? toRemove = null;
                foreach (KeyValuePair<string, FinishedEntryRecord> kv in retainedFinished)
                {
                    if (!kv.Value.IsProvisional) continue;
                    FinishedWorkerSummary prov = kv.Value.Summary;
                    if (!MatchesRepoTicket(prov.Repo, prov.TicketId, p.Repo, p.Id)) continue;
                    TimeSpan delta = (finUtc - prov.FinishedAtUtc).Duration();
                    if (delta > TimeSpan.FromMinutes(5)) continue;

                    if (slot == 0) slot = prov.Slot;
                    if (title.Length == 0) title = prov.Title;
                    if (!fallbackCost.HasValue) fallbackCost = prov.CostUsd;
                    toRemove ??= new List<string>();
                    toRemove.Add(kv.Key);
                }
                if (toRemove != null)
                {
                    for (int r = 0; r < toRemove.Count; r++) retainedFinished.Remove(toRemove[r]);
                }

                string ticketKey = TicketPairKey(p.Repo, p.Id);
                if (exitHints.TryGetValue(ticketKey, out SlotExitHint? hint))
                {
                    if (slot == 0) slot = hint.Slot;
                    if (title.Length == 0) title = hint.Title;
                    if (!fallbackCost.HasValue) fallbackCost = hint.CostUsd;
                }

                if (retainedFinished.TryGetValue(realKey, out FinishedEntryRecord? existing))
                {
                    if (slot == 0) slot = existing.Summary.Slot;
                    if (title.Length == 0) title = existing.Summary.Title;
                    if (!fallbackCost.HasValue) fallbackCost = existing.Summary.CostUsd;
                }

                decimal? costUsd = p.CostUsd.HasValue && p.CostUsd.Value >= 0
                    ? (decimal)p.CostUsd.Value
                    : fallbackCost;

                retainedFinished[realKey] = new FinishedEntryRecord
                {
                    IsProvisional = false,
                    Summary = new FinishedWorkerSummary
                    {
                        Slot = slot,
                        Repo = p.Repo ?? "",
                        TicketId = p.Id ?? "",
                        Title = title,
                        Agent = p.Agent ?? "",
                        Model = p.Model ?? "",
                        Outcome = p.Outcome ?? "",
                        StatusBefore = p.StatusBefore ?? "",
                        StatusAfter = p.StatusAfter ?? "",
                        Duration = TimeSpan.FromSeconds(Math.Max(0, p.Seconds)),
                        CostUsd = costUsd,
                        FinishedAtUtc = finUtc,
                    },
                };
            }
        }

        private void PruneExpiredFinished(DateTime nowUtc)
        {
            TimeSpan retention = options.RecentlyFinishedRetention > TimeSpan.Zero
                ? options.RecentlyFinishedRetention
                : TimeSpan.FromMinutes(10);

            List<string>? expired = null;
            foreach (KeyValuePair<string, FinishedEntryRecord> kv in retainedFinished)
            {
                if (nowUtc - kv.Value.Summary.FinishedAtUtc > retention)
                {
                    expired ??= new List<string>();
                    expired.Add(kv.Key);
                }
            }
            if (expired != null)
            {
                for (int i = 0; i < expired.Count; i++) retainedFinished.Remove(expired[i]);
            }

            List<string>? staleHints = null;
            foreach (KeyValuePair<string, SlotExitHint> kv in exitHints)
            {
                if (nowUtc - kv.Value.RecordedAtUtc > retention)
                {
                    staleHints ??= new List<string>();
                    staleHints.Add(kv.Key);
                }
            }
            if (staleHints != null)
            {
                for (int i = 0; i < staleHints.Count; i++) exitHints.Remove(staleHints[i]);
            }
        }

        private void ApplyMatchingBeats(SlotTracker tracker, PortfolioWorkerItem w, IReadOnlyList<BeatRecord> newBeats)
        {
            for (int i = 0; i < newBeats.Count; i++)
            {
                BeatRecord b = newBeats[i];
                bool exactPair = !string.IsNullOrEmpty(b.Repo)
                    && !string.IsNullOrEmpty(b.TicketId)
                    && MatchesRepoTicket(b.Repo, b.TicketId, w.Repository, w.Ticket);
                bool slotMatch = b.Slot == w.Slot
                    && (string.IsNullOrEmpty(b.TicketId) || string.Equals(b.TicketId, w.Ticket, StringComparison.OrdinalIgnoreCase))
                    && b.TimestampUtc >= tracker.StartedAtUtc - BeatMatchSlack;
                if (!exactPair && !slotMatch) continue;

                if (tracker.LastBeatUtc.HasValue && b.TimestampUtc <= tracker.LastBeatUtc.Value) continue;
                tracker.LastBeatUtc = b.TimestampUtc;
                string liveness = string.IsNullOrWhiteSpace(b.Liveness) ? "working" : b.Liveness;
                string summary = b.ElapsedSeconds.HasValue
                    ? $"Heartbeat ({liveness}, {WorkerStallDetector.FormatAge(TimeSpan.FromSeconds(b.ElapsedSeconds.Value))})"
                    : $"Heartbeat ({liveness})";
                tracker.Buffer.Add(new WorkerActivityEntry
                {
                    TimestampUtc = b.TimestampUtc,
                    Kind = WorkerActivityKind.Heartbeat,
                    Summary = summary,
                    RawDetail = b.RawLine,
                    ToolName = "pass.beat",
                    Target = string.IsNullOrEmpty(b.Pass) ? "" : b.Pass,
                    IsError = false,
                });
            }
        }

        private string? ResolveRepoPath(string? repoKey, Dictionary<string, string> repoPaths)
        {
            if (string.IsNullOrWhiteSpace(repoKey)) return null;
            string key = repoKey.Trim();
            if (options.RepoPathResolver != null)
            {
                string? resolved = options.RepoPathResolver(key);
                if (!string.IsNullOrWhiteSpace(resolved)) return resolved;
            }
            if (repoPaths.TryGetValue(key, out string? mapped) && !string.IsNullOrWhiteSpace(mapped))
            {
                return mapped;
            }
            return Directory.Exists(key) ? key : null;
        }

        private static string? MatchKnownPill(string? text)
        {
            if (string.IsNullOrWhiteSpace(text)) return null;
            string s = text.Trim();
            for (int i = 0; i < ObservatoryPhasePills.All.Count; i++)
            {
                string pill = ObservatoryPhasePills.All[i];
                if (s.IndexOf(pill, StringComparison.OrdinalIgnoreCase) >= 0) return pill;
            }
            return null;
        }

        private static string ClassifyCommandPhase(string? target, string? summary)
        {
            string cmd = !string.IsNullOrWhiteSpace(target) ? target : (summary ?? "");
            if (AuditCommandRegex.IsMatch(cmd)) return ObservatoryPhasePills.Auditing;
            if (TestOrBuildCommandRegex.IsMatch(cmd)) return ObservatoryPhasePills.RunningTests;
            if (ReadCommandRegex.IsMatch(cmd)) return ObservatoryPhasePills.Reading;
            return ObservatoryPhasePills.RunningTests;
        }

        private static string? ClassifyToolErrorPhase(WorkerActivityEntry e)
        {
            string tool = (e.ToolName ?? "").Trim().ToLowerInvariant();
            string target = e.Target ?? "";
            if (TestOrBuildCommandRegex.IsMatch(target) || (e.Summary ?? "").StartsWith("Tests failed", StringComparison.OrdinalIgnoreCase))
            {
                return ObservatoryPhasePills.RunningTests;
            }
            if (tool == "edit" || tool == "write" || tool == "multiedit" || tool == "apply_patch" || tool == "edit_file" || tool == "write_file")
            {
                return ObservatoryPhasePills.Editing;
            }
            if (tool == "read" || tool == "grep" || tool == "glob" || tool == "read_file" || tool == "find_text")
            {
                return ObservatoryPhasePills.Reading;
            }
            return null;
        }

        private static ModelPrices? LoadModelPrices(string? explicitPath)
        {
            if (!string.IsNullOrWhiteSpace(explicitPath))
            {
                return ModelPrices.TryLoad(explicitPath);
            }
            string? harnessRoot = PQShell.Modern.Data.PqCheckout.HarnessRoot();
            if (!string.IsNullOrWhiteSpace(harnessRoot))
            {
                return ModelPrices.TryLoad(Path.Combine(harnessRoot, "batch", "model-prices.json"));
            }
            return null;
        }

        private static string BuildPassKey(PortfolioWorkerItem w) =>
            string.Concat(w.Repository ?? "", "|", w.Ticket ?? "", "|", w.Since ?? "");

        private static string TicketPairKey(string? repo, string? ticketId) =>
            string.Concat(repo ?? "", ":", ticketId ?? "");

        private static bool MatchesRepoTicket(string? r1, string? t1, string? r2, string? t2) =>
            string.Equals(r1 ?? "", r2 ?? "", StringComparison.OrdinalIgnoreCase)
            && string.Equals(t1 ?? "", t2 ?? "", StringComparison.OrdinalIgnoreCase);

        private static DateTime? ParseUtc(string? text)
        {
            if (string.IsNullOrWhiteSpace(text)) return null;
            return DateTimeOffset.TryParse(
                text,
                CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
                out DateTimeOffset dto)
                ? dto.UtcDateTime
                : (DateTime?)null;
        }

        private static DateTime ToUtc(DateTime dt)
        {
            if (dt.Kind == DateTimeKind.Utc) return dt;
            if (dt.Kind == DateTimeKind.Local) return dt.ToUniversalTime();
            return DateTime.SpecifyKind(dt, DateTimeKind.Utc);
        }

        private static DateTime? MaxUtc(params DateTime?[] values)
        {
            DateTime? best = null;
            for (int i = 0; i < values.Length; i++)
            {
                if (!values[i].HasValue) continue;
                DateTime v = ToUtc(values[i]!.Value);
                if (!best.HasValue || v > best.Value) best = v;
            }
            return best;
        }

        private sealed class SlotTracker
        {
            public int Slot { get; init; }
            public string PassKey { get; init; } = "";
            public string Repo { get; set; } = "";
            public string TicketId { get; set; } = "";
            public string Title { get; set; } = "";
            public DateTime StartedAtUtc { get; init; }
            public DateTime FirstObservedAtUtc { get; init; }
            public TranscriptKind TranscriptKind { get; init; }
            public WorkerStreamMode StreamMode { get; set; }
            public string StreamReason { get; set; } = "";
            public string? TranscriptPath { get; set; }
            public StructuredTranscriptParser? Parser { get; set; }
            public DateTime? LastTranscriptActivityUtc { get; set; }
            public DateTime? LastBeatUtc { get; set; }
            public WorkerActivityRingBuffer Buffer { get; init; } = new WorkerActivityRingBuffer();
        }

        private sealed class FinishedEntryRecord
        {
            public bool IsProvisional { get; init; }
            public FinishedWorkerSummary Summary { get; init; } = new FinishedWorkerSummary();
        }

        private sealed class SlotExitHint
        {
            public int Slot { get; init; }
            public string Title { get; init; } = "";
            public decimal? CostUsd { get; init; }
            public DateTime RecordedAtUtc { get; init; }
        }

        private sealed class BeatRecord
        {
            public DateTime TimestampUtc { get; init; }
            public int Slot { get; init; }
            public string Repo { get; init; } = "";
            public string TicketId { get; init; } = "";
            public string Pass { get; init; } = "";
            public string Liveness { get; init; } = "";
            public double? ElapsedSeconds { get; init; }
            public string RawLine { get; init; } = "";
        }

        private sealed class EventBeatTailReader
        {
            private readonly Dictionary<string, JsonlTailReader> readers = new Dictionary<string, JsonlTailReader>(StringComparer.OrdinalIgnoreCase);

            public List<BeatRecord> Poll(string? portfolioRoot, DateTime nowUtc)
            {
                var beats = new List<BeatRecord>();
                if (string.IsNullOrWhiteSpace(portfolioRoot) || !Directory.Exists(portfolioRoot)) return beats;

                var candidateFiles = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                string rootEvents = Path.Combine(portfolioRoot, "events.jsonl");
                if (File.Exists(rootEvents)) candidateFiles.Add(rootEvents);

                string logDir = Path.Combine(portfolioRoot, "log");
                if (Directory.Exists(logDir))
                {
                    string logEvents = Path.Combine(logDir, "events.jsonl");
                    if (File.Exists(logEvents)) candidateFiles.Add(logEvents);

                    AddDailyWorkerLogs(logDir, nowUtc, candidateFiles);
                    AddDailyWorkerLogs(logDir, nowUtc.AddDays(-1), candidateFiles);
                }

                foreach (string path in candidateFiles)
                {
                    if (!readers.TryGetValue(path, out JsonlTailReader? reader))
                    {
                        reader = new JsonlTailReader();
                        readers[path] = reader;
                    }

                    List<string> lines;
                    try
                    {
                        lines = reader.ReadNewLines(path);
                    }
                    catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
                    {
                        continue;
                    }

                    for (int i = 0; i < lines.Count; i++)
                    {
                        BeatRecord? beat = TryParseBeat(lines[i]);
                        if (beat != null) beats.Add(beat);
                    }
                }

                return beats;
            }

            private static void AddDailyWorkerLogs(string logDir, DateTime utcDay, HashSet<string> target)
            {
                string pattern = $"events-{utcDay:yyyy-MM-dd}.w*.jsonl";
                try
                {
                    string[] files = PqFileEngineBridge.ListFiles(logDir, pattern);
                    for (int i = 0; i < files.Length; i++) target.Add(files[i]);
                }
                catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
                {
                }
            }

            private static BeatRecord? TryParseBeat(string line)
            {
                if (string.IsNullOrWhiteSpace(line) || line.IndexOf("pass.beat", StringComparison.Ordinal) < 0)
                {
                    return null;
                }
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(line);
                    JsonElement root = doc.RootElement;
                    if (root.ValueKind != JsonValueKind.Object) return null;
                    if (!TryGetString(root, "ev", out string ev) || !string.Equals(ev, "pass.beat", StringComparison.Ordinal))
                    {
                        return null;
                    }
                    if (!TryGetString(root, "ts", out string tsText)) return null;
                    DateTime? ts = ParseUtc(tsText);
                    if (!ts.HasValue) return null;

                    int slot = 0;
                    if (root.TryGetProperty("worker", out JsonElement wEl) && wEl.ValueKind == JsonValueKind.Number)
                    {
                        wEl.TryGetInt32(out slot);
                    }
                    TryGetString(root, "repo", out string repo);
                    TryGetString(root, "id", out string id);
                    TryGetString(root, "pass", out string pass);

                    string liveness = "";
                    double? elapsed = null;
                    if (root.TryGetProperty("d", out JsonElement dEl) && dEl.ValueKind == JsonValueKind.Object)
                    {
                        TryGetString(dEl, "liveness", out liveness);
                        if (dEl.TryGetProperty("elapsed", out JsonElement elEl)
                            && elEl.ValueKind == JsonValueKind.Number
                            && elEl.TryGetDouble(out double elVal)
                            && elVal >= 0)
                        {
                            elapsed = elVal;
                        }
                    }

                    return new BeatRecord
                    {
                        TimestampUtc = ts.Value,
                        Slot = slot,
                        Repo = repo,
                        TicketId = id,
                        Pass = pass,
                        Liveness = liveness,
                        ElapsedSeconds = elapsed,
                        RawLine = line,
                    };
                }
                catch (JsonException)
                {
                    return null;
                }
            }

            private static bool TryGetString(JsonElement obj, string name, out string value)
            {
                if (obj.TryGetProperty(name, out JsonElement el) && el.ValueKind == JsonValueKind.String)
                {
                    value = el.GetString() ?? "";
                    return true;
                }
                value = "";
                return false;
            }
        }
    }
}
