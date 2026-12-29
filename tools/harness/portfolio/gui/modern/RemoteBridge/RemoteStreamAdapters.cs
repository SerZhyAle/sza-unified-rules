#nullable enable
// CANONR-1021 (child 4/6 of CANONR-0943): coalescing adapters translating IWorkerObservatoryFeed,
// ITerminalSessionMirror, and portfolio state refreshes into compact delta envelopes on RemoteStreamHub.
// Pure .NET: no sockets, no listeners, no process starts, no WPF.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Threading;
using PQShell.Modern.Data;
using PQShell.Modern.Observatory;
using PQShell.Modern.Terminal;

namespace PQShell.Modern.RemoteBridge
{
    public sealed class RemoteStreamAdapterOptions
    {
        public TimeSpan WorkerCoalesceWindow { get; set; } = TimeSpan.FromMilliseconds(100);
        public TimeSpan TerminalCoalesceWindow { get; set; } = TimeSpan.FromMilliseconds(75);
        public TimeSpan PortfolioCoalesceWindow { get; set; } = TimeSpan.FromMilliseconds(150);
        public int MaxCoalescedTerminalBytes { get; set; } = 8192;
    }

    public sealed class TrackedTerminalSessionSummary
    {
        public string SessionId { get; set; } = "";
        public string ProjectKey { get; set; } = "";
        public string TicketId { get; set; } = "";
        public string Runtime { get; set; } = "";
        public string Preset { get; set; } = "";
        public string SessionType { get; set; } = "";
        public string Title { get; set; } = "";
        public string State { get; set; } = "";
        public bool Waiting { get; set; }
        public bool HostBacked { get; set; }
        public string HostSessionId { get; set; } = "";
        public string Profile { get; set; } = "";
        public string Model { get; set; } = "";
        public string StartedBy { get; set; } = "";
        public int Columns { get; set; }
        public int Rows { get; set; }
        public int ProcessId { get; set; }
        public int? ExitCode { get; set; }
        public long LatestSequence { get; set; }
        public DateTimeOffset UpdatedAtUtc { get; set; } = DateTimeOffset.MinValue;
    }

    public sealed class TerminalCatchUpChunk
    {
        public long Seq { get; set; }
        public DateTimeOffset TimestampUtc { get; set; } = DateTimeOffset.MinValue;
        public string Text { get; set; } = "";
    }

    public sealed class TerminalSessionAttachSnapshot
    {
        public TrackedTerminalSessionSummary Session { get; set; } = new TrackedTerminalSessionSummary();
        public long SinceSequence { get; set; }
        public long OldestSequence { get; set; }
        public long LatestSequence { get; set; }
        public bool ResyncRequired { get; set; }
        public bool Truncated { get; set; }
        public List<TerminalCatchUpChunk> Chunks { get; set; } = new List<TerminalCatchUpChunk>();
    }

    public sealed class ObservatoryStreamAdapter : IDisposable
    {
        private readonly object gate = new object();
        private readonly RemoteStreamHub hub;
        private readonly IWorkerObservatoryFeed feed;
        private readonly TimeSpan coalesceWindow;
        private readonly Timer flushTimer;

        private ObservatorySnapshot? pendingSnapshot;
        private ObservatorySnapshot? lastPublishedSnapshot;
        private int timerScheduled;
        private int disposed;

        public ObservatoryStreamAdapter(
            RemoteStreamHub hub,
            IWorkerObservatoryFeed feed,
            TimeSpan? coalesceWindow = null)
        {
            this.hub = hub ?? throw new ArgumentNullException(nameof(hub));
            this.feed = feed ?? throw new ArgumentNullException(nameof(feed));
            TimeSpan window = coalesceWindow ?? TimeSpan.FromMilliseconds(100);
            this.coalesceWindow = window >= TimeSpan.Zero ? window : TimeSpan.Zero;
            flushTimer = new Timer(_ => FlushNow(), null, Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan);

            this.feed.SnapshotUpdated += OnSnapshotUpdated;
        }

        private void OnSnapshotUpdated(object? sender, ObservatorySnapshotEventArgs e)
        {
            if (Volatile.Read(ref disposed) != 0 || e == null || e.Snapshot == null) return;

            bool flushImmediately = false;
            lock (gate)
            {
                if (Volatile.Read(ref disposed) != 0) return;
                pendingSnapshot = e.Snapshot;
                if (coalesceWindow == TimeSpan.Zero)
                {
                    flushImmediately = true;
                }
                else if (Interlocked.CompareExchange(ref timerScheduled, 1, 0) == 0)
                {
                    try
                    {
                        flushTimer.Change(coalesceWindow, Timeout.InfiniteTimeSpan);
                    }
                    catch (ObjectDisposedException)
                    {
                        Interlocked.Exchange(ref timerScheduled, 0);
                    }
                }
            }

            if (flushImmediately)
            {
                FlushNow();
            }
        }

        public void FlushNow()
        {
            ObservatorySnapshot? next;
            ObservatorySnapshot? prev;
            lock (gate)
            {
                Interlocked.Exchange(ref timerScheduled, 0);
                if (pendingSnapshot == null) return;
                next = pendingSnapshot;
                prev = lastPublishedSnapshot;
                pendingSnapshot = null;
                lastPublishedSnapshot = next;
            }

            PublishDelta(prev, next);
        }

        private void PublishDelta(ObservatorySnapshot? prev, ObservatorySnapshot next)
        {
            var prevWorkers = new Dictionary<int, WorkerCardSnapshot>();
            if (prev != null)
            {
                foreach (WorkerCardSnapshot w in prev.ActiveWorkers) prevWorkers[w.Slot] = w;
            }

            var currentSlots = new HashSet<int>();
            var changed = new List<object>();
            var removedSlots = new List<int>();
            var alertDeltas = new List<object>();

            foreach (WorkerCardSnapshot w in next.ActiveWorkers)
            {
                currentSlots.Add(w.Slot);
                bool hasPrev = prevWorkers.TryGetValue(w.Slot, out WorkerCardSnapshot? old);
                if (!hasPrev || !WorkerStateEquals(old!, w))
                {
                    changed.Add(new
                    {
                        slot = w.Slot,
                        pid = w.Pid,
                        repo = w.Repo,
                        ticketId = w.TicketId,
                        title = w.Title,
                        provider = w.Provider,
                        model = w.Model,
                        phase = w.PhasePill,
                        alertLevel = w.AlertLevel.ToString().ToLowerInvariant(),
                        alertReason = w.AlertReason,
                        errorCount = w.ErrorCount,
                        startedAtUtc = next.CapturedAtUtc != default
                            ? (next.CapturedAtUtc.ToUniversalTime() - (w.Elapsed > TimeSpan.Zero ? w.Elapsed : TimeSpan.Zero)).ToString("O", System.Globalization.CultureInfo.InvariantCulture)
                            : null,
                        streamMode = w.StreamMode.ToString().ToLowerInvariant(),
                        estimatedCostUsd = w.EstimatedCostUsd,
                    });
                }

                if (hasPrev && (old!.AlertLevel != w.AlertLevel || !string.Equals(old.AlertReason, w.AlertReason, StringComparison.Ordinal)))
                {
                    alertDeltas.Add(new
                    {
                        slot = w.Slot,
                        repo = w.Repo,
                        ticketId = w.TicketId,
                        level = w.AlertLevel.ToString().ToLowerInvariant(),
                        reason = w.AlertReason,
                    });
                }
                else if (!hasPrev && w.AlertLevel != ObservatoryAlertLevel.Normal)
                {
                    alertDeltas.Add(new
                    {
                        slot = w.Slot,
                        repo = w.Repo,
                        ticketId = w.TicketId,
                        level = w.AlertLevel.ToString().ToLowerInvariant(),
                        reason = w.AlertReason,
                    });
                }
            }

            if (prev != null)
            {
                foreach (int oldSlot in prevWorkers.Keys)
                {
                    if (!currentSlots.Contains(oldSlot)) removedSlots.Add(oldSlot);
                }
            }

            var workerPayload = new
            {
                seq = next.Sequence,
                activeCount = next.ActiveWorkers.Count,
                finishedCount = next.RecentlyFinished.Count,
                paused = next.Paused,
                globalStop = next.GlobalStopPresent,
                changed,
                removedSlots,
            };
            hub.Publish(
                RemoteStreamTopics.Workers,
                "workers.delta",
                JsonSerializer.Serialize(workerPayload, RemoteJson.Options));

            bool countsChanged = prev == null
                ? (next.QuietWarningCount > 0 || next.ThrashDangerCount > 0)
                : (prev.QuietWarningCount != next.QuietWarningCount || prev.ThrashDangerCount != next.ThrashDangerCount);

            if (alertDeltas.Count > 0 || countsChanged)
            {
                var alertsPayload = new
                {
                    quietWarningCount = next.QuietWarningCount,
                    thrashDangerCount = next.ThrashDangerCount,
                    changes = alertDeltas,
                };
                hub.Publish(
                    RemoteStreamTopics.Alerts,
                    "alerts.updated",
                    JsonSerializer.Serialize(alertsPayload, RemoteJson.Options));
            }

            if (prev == null || prev.Paused != next.Paused || prev.GlobalStopPresent != next.GlobalStopPresent)
            {
                var stopPayload = new
                {
                    paused = next.Paused,
                    globalStop = next.GlobalStopPresent,
                    activeWorkers = next.ActiveWorkers.Count,
                };
                hub.Publish(
                    RemoteStreamTopics.Portfolio,
                    "portfolio.stop-state",
                    JsonSerializer.Serialize(stopPayload, RemoteJson.Options));
            }
        }

        private static bool WorkerStateEquals(WorkerCardSnapshot a, WorkerCardSnapshot b)
        {
            return a.Pid == b.Pid &&
                string.Equals(a.Repo, b.Repo, StringComparison.Ordinal) &&
                string.Equals(a.TicketId, b.TicketId, StringComparison.Ordinal) &&
                string.Equals(a.PhasePill, b.PhasePill, StringComparison.Ordinal) &&
                a.AlertLevel == b.AlertLevel &&
                string.Equals(a.AlertReason, b.AlertReason, StringComparison.Ordinal) &&
                a.ErrorCount == b.ErrorCount &&
                a.StreamMode == b.StreamMode &&
                a.EstimatedCostUsd == b.EstimatedCostUsd;
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0) return;
            feed.SnapshotUpdated -= OnSnapshotUpdated;
            try { flushTimer.Change(Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan); } catch (ObjectDisposedException) { }
            try { flushTimer.Dispose(); } catch (ObjectDisposedException) { }
            lock (gate)
            {
                pendingSnapshot = null;
            }
        }
    }

    public sealed class TerminalMirrorStreamAdapter : ITerminalSessionMirror, IDisposable
    {
        public const int MaxCatchUpChunksPerSession = 256;
        public const int MaxCatchUpBytesPerSession = 49152;

        private sealed class PendingOutputBatch
        {
            public readonly StringBuilder Text = new StringBuilder();
            public string ProjectKey = "";
            public int ByteCount;
            public int ChunkCount;
            public long FirstSequence;
            public long LastSequence;
            public DateTimeOffset LastTimestampUtc;
        }

        private sealed class SessionCatchUpBuffer
        {
            public readonly Queue<TerminalCatchUpChunk> Chunks = new Queue<TerminalCatchUpChunk>();
            public int TotalBytes;
        }

        private readonly object gate = new object();
        private readonly RemoteStreamHub hub;
        private readonly TimeSpan coalesceWindow;
        private readonly int maxCoalescedBytes;
        private readonly Timer flushTimer;
        private readonly Dictionary<string, TrackedTerminalSessionSummary> sessions =
            new Dictionary<string, TrackedTerminalSessionSummary>(StringComparer.Ordinal);
        private readonly Dictionary<string, SessionCatchUpBuffer> catchUpBuffers =
            new Dictionary<string, SessionCatchUpBuffer>(StringComparer.Ordinal);
        private readonly Dictionary<string, PendingOutputBatch> pendingOutputs =
            new Dictionary<string, PendingOutputBatch>(StringComparer.Ordinal);
        private int timerScheduled;
        private int disposed;

        public TerminalMirrorStreamAdapter(
            RemoteStreamHub hub,
            TimeSpan? coalesceWindow = null,
            int maxCoalescedBytes = 8192)
        {
            this.hub = hub ?? throw new ArgumentNullException(nameof(hub));
            TimeSpan window = coalesceWindow ?? TimeSpan.FromMilliseconds(75);
            this.coalesceWindow = window >= TimeSpan.Zero ? window : TimeSpan.Zero;
            this.maxCoalescedBytes = Math.Max(256, maxCoalescedBytes);
            flushTimer = new Timer(_ => FlushNow(), null, Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan);
        }

        public IReadOnlyList<TrackedTerminalSessionSummary> GetTrackedSessions()
        {
            lock (gate)
            {
                if (sessions.Count == 0) return Array.Empty<TrackedTerminalSessionSummary>();
                var list = new List<TrackedTerminalSessionSummary>(sessions.Count);
                foreach (TrackedTerminalSessionSummary s in sessions.Values)
                {
                    list.Add(CloneSummary(s));
                }
                return list;
            }
        }

        public bool UpdateSessionMetadata(
            string sessionId,
            string? ticketId = null,
            string? runtime = null,
            string? preset = null,
            bool? waiting = null,
            bool? hostBacked = null,
            string? hostSessionId = null,
            string? profile = null,
            string? model = null,
            string? startedBy = null,
            string? title = null,
            string? state = null,
            int? exitCode = null)
        {
            if (string.IsNullOrWhiteSpace(sessionId)) return false;
            lock (gate)
            {
                if (!sessions.TryGetValue(sessionId, out TrackedTerminalSessionSummary? summary))
                {
                    return false;
                }
                if (ticketId != null) summary.TicketId = ticketId;
                if (runtime != null) summary.Runtime = runtime;
                if (preset != null) summary.Preset = preset;
                if (waiting.HasValue) summary.Waiting = waiting.Value;
                if (hostBacked.HasValue) summary.HostBacked = hostBacked.Value;
                if (hostSessionId != null) summary.HostSessionId = hostSessionId;
                if (profile != null) summary.Profile = profile;
                if (model != null) summary.Model = model;
                if (startedBy != null) summary.StartedBy = startedBy;
                if (!string.IsNullOrWhiteSpace(title)) summary.Title = title.Trim();
                if (!string.IsNullOrWhiteSpace(state)) summary.State = state.Trim().ToLowerInvariant();
                if (exitCode.HasValue) summary.ExitCode = exitCode;
                return true;
            }
        }

        public TerminalSessionAttachSnapshot? TryGetSessionCatchUp(
            string sessionId,
            long sinceSequence = 0,
            int maxResponseTextBytes = 40960)
        {
            if (string.IsNullOrWhiteSpace(sessionId)) return null;
            if (sinceSequence < 0) sinceSequence = 0;
            if (maxResponseTextBytes < 256) maxResponseTextBytes = 256;

            lock (gate)
            {
                if (!sessions.TryGetValue(sessionId, out TrackedTerminalSessionSummary? summary))
                {
                    return null;
                }

                long latestSeq = summary.LatestSequence;
                long oldestBuffered = 0;
                var candidates = new List<TerminalCatchUpChunk>();
                if (catchUpBuffers.TryGetValue(sessionId, out SessionCatchUpBuffer? buffer) && buffer.Chunks.Count > 0)
                {
                    bool first = true;
                    foreach (TerminalCatchUpChunk chunk in buffer.Chunks)
                    {
                        if (first)
                        {
                            oldestBuffered = chunk.Seq;
                            first = false;
                        }
                        if (chunk.Seq > latestSeq) latestSeq = chunk.Seq;
                        if (chunk.Seq > sinceSequence)
                        {
                            candidates.Add(new TerminalCatchUpChunk
                            {
                                Seq = chunk.Seq,
                                TimestampUtc = chunk.TimestampUtc,
                                Text = chunk.Text,
                            });
                        }
                    }
                }

                bool resyncRequired = sinceSequence > 0 &&
                    (sinceSequence > latestSeq || (oldestBuffered > 0 && sinceSequence + 1 < oldestBuffered));

                bool truncated = false;
                int usedBytes = 0;
                var selected = new List<TerminalCatchUpChunk>(candidates.Count);
                for (int i = candidates.Count - 1; i >= 0; i--)
                {
                    TerminalCatchUpChunk chunk = candidates[i];
                    int bytes = Encoding.UTF8.GetByteCount(chunk.Text ?? "");
                    if (usedBytes + bytes > maxResponseTextBytes)
                    {
                        truncated = true;
                        break;
                    }
                    usedBytes += bytes;
                    selected.Add(chunk);
                }
                selected.Reverse();

                return new TerminalSessionAttachSnapshot
                {
                    Session = CloneSummary(summary),
                    SinceSequence = sinceSequence,
                    OldestSequence = oldestBuffered,
                    LatestSequence = latestSeq,
                    ResyncRequired = resyncRequired,
                    Truncated = truncated,
                    Chunks = selected,
                };
            }
        }

        private static TrackedTerminalSessionSummary CloneSummary(TrackedTerminalSessionSummary s)
        {
            return new TrackedTerminalSessionSummary
            {
                SessionId = s.SessionId,
                ProjectKey = s.ProjectKey,
                TicketId = s.TicketId,
                Runtime = s.Runtime,
                Preset = s.Preset,
                SessionType = s.SessionType,
                Title = s.Title,
                State = s.State,
                Waiting = s.Waiting,
                HostBacked = s.HostBacked,
                HostSessionId = s.HostSessionId,
                Profile = s.Profile,
                Model = s.Model,
                StartedBy = s.StartedBy,
                Columns = s.Columns,
                Rows = s.Rows,
                ProcessId = s.ProcessId,
                ExitCode = s.ExitCode,
                LatestSequence = s.LatestSequence,
                UpdatedAtUtc = s.UpdatedAtUtc,
            };
        }

        private void AppendCatchUpChunkUnlocked(string sessionId, long seq, DateTimeOffset timestampUtc, string text)
        {
            if (string.IsNullOrEmpty(sessionId)) return;
            if (!catchUpBuffers.TryGetValue(sessionId, out SessionCatchUpBuffer? buffer))
            {
                buffer = new SessionCatchUpBuffer();
                catchUpBuffers[sessionId] = buffer;
            }

            string safeText = text ?? "";
            int chunkBytes = Encoding.UTF8.GetByteCount(safeText);
            if (chunkBytes > MaxCatchUpBytesPerSession)
            {
                safeText = safeText.Substring(Math.Max(0, safeText.Length - MaxCatchUpBytesPerSession));
                chunkBytes = Encoding.UTF8.GetByteCount(safeText);
                while (chunkBytes > MaxCatchUpBytesPerSession && safeText.Length > 0)
                {
                    safeText = safeText.Substring(Math.Min(safeText.Length, 16));
                    chunkBytes = Encoding.UTF8.GetByteCount(safeText);
                }
            }

            buffer.Chunks.Enqueue(new TerminalCatchUpChunk
            {
                Seq = seq,
                TimestampUtc = timestampUtc,
                Text = safeText,
            });
            buffer.TotalBytes += chunkBytes;

            while (buffer.Chunks.Count > MaxCatchUpChunksPerSession || buffer.TotalBytes > MaxCatchUpBytesPerSession)
            {
                TerminalCatchUpChunk dropped = buffer.Chunks.Dequeue();
                buffer.TotalBytes = Math.Max(0, buffer.TotalBytes - Encoding.UTF8.GetByteCount(dropped.Text ?? ""));
            }
        }

        public void OnSnapshot(TerminalSessionSnapshot snapshot)
        {
            if (Volatile.Read(ref disposed) != 0 || snapshot == null || snapshot.Metadata == null) return;
            TerminalSessionMetadata meta = snapshot.Metadata;
            lock (gate)
            {
                string existingTicket = "";
                string existingRuntime = "";
                string existingPreset = "";
                bool existingWaiting = false;
                if (sessions.TryGetValue(meta.SessionId, out TrackedTerminalSessionSummary? prev))
                {
                    existingTicket = prev.TicketId;
                    existingRuntime = prev.Runtime;
                    existingPreset = prev.Preset;
                    existingWaiting = prev.Waiting;
                }

                sessions[meta.SessionId] = new TrackedTerminalSessionSummary
                {
                    SessionId = meta.SessionId,
                    ProjectKey = meta.ProjectKey,
                    TicketId = existingTicket,
                    Runtime = string.IsNullOrEmpty(existingRuntime) && meta.IsHostBacked ? meta.Profile : existingRuntime,
                    Preset = existingPreset,
                    SessionType = meta.SessionType.ToString().ToLowerInvariant(),
                    Title = meta.Title,
                    State = snapshot.State.ToString().ToLowerInvariant(),
                    Waiting = existingWaiting,
                    HostBacked = meta.IsHostBacked,
                    HostSessionId = meta.HostSessionId,
                    Profile = meta.Profile,
                    Model = meta.Model,
                    StartedBy = meta.StartedBy,
                    Columns = snapshot.Columns,
                    Rows = snapshot.Rows,
                    ProcessId = snapshot.ProcessId,
                    ExitCode = snapshot.ExitCode,
                    LatestSequence = snapshot.LatestSequence,
                    UpdatedAtUtc = snapshot.SnapshotAtUtc,
                };

                if (snapshot.RecentChunks != null && snapshot.RecentChunks.Count > 0)
                {
                    var buffer = new SessionCatchUpBuffer();
                    catchUpBuffers[meta.SessionId] = buffer;
                    foreach (TerminalMirrorChunk chunk in snapshot.RecentChunks)
                    {
                        if (chunk == null) continue;
                        AppendCatchUpChunkUnlocked(meta.SessionId, chunk.Sequence, chunk.TimestampUtc, chunk.Text);
                        if (chunk.Sequence > sessions[meta.SessionId].LatestSequence)
                        {
                            sessions[meta.SessionId].LatestSequence = chunk.Sequence;
                        }
                    }
                }
            }

            var payload = new
            {
                sessionId = meta.SessionId,
                project = meta.ProjectKey,
                sessionType = meta.SessionType.ToString().ToLowerInvariant(),
                title = meta.Title,
                state = snapshot.State.ToString().ToLowerInvariant(),
                hostBacked = meta.IsHostBacked,
                hostSessionId = meta.HostSessionId,
                profile = meta.Profile,
                model = meta.Model,
                startedBy = meta.StartedBy,
                columns = snapshot.Columns,
                rows = snapshot.Rows,
                processId = snapshot.ProcessId,
                exitCode = snapshot.ExitCode,
                latestSequence = snapshot.LatestSequence,
                recentChunkCount = snapshot.RecentChunks != null ? snapshot.RecentChunks.Count : 0,
            };
            hub.Publish(
                RemoteStreamTopics.Terminal,
                "terminal.snapshot",
                JsonSerializer.Serialize(payload, RemoteJson.Options),
                meta.ProjectKey,
                meta.SessionId);
        }

        public void OnOutputChunk(TerminalMirrorChunk chunk)
        {
            if (Volatile.Read(ref disposed) != 0 || chunk == null || string.IsNullOrEmpty(chunk.SessionId)) return;

            bool flushImmediately = false;
            lock (gate)
            {
                if (Volatile.Read(ref disposed) != 0) return;

                string projectKey = "";
                if (sessions.TryGetValue(chunk.SessionId, out TrackedTerminalSessionSummary? summary))
                {
                    projectKey = summary.ProjectKey;
                    if (chunk.Sequence > summary.LatestSequence) summary.LatestSequence = chunk.Sequence;
                    summary.UpdatedAtUtc = chunk.TimestampUtc;
                }

                if (!pendingOutputs.TryGetValue(chunk.SessionId, out PendingOutputBatch? batch))
                {
                    batch = new PendingOutputBatch
                    {
                        ProjectKey = projectKey,
                        FirstSequence = chunk.Sequence,
                    };
                    pendingOutputs[chunk.SessionId] = batch;
                }

                string text = chunk.Text ?? "";
                AppendCatchUpChunkUnlocked(chunk.SessionId, chunk.Sequence, chunk.TimestampUtc, text);
                batch.Text.Append(text);
                batch.ByteCount += Encoding.UTF8.GetByteCount(text);
                batch.ChunkCount++;
                batch.LastSequence = chunk.Sequence;
                batch.LastTimestampUtc = chunk.TimestampUtc;

                if (coalesceWindow == TimeSpan.Zero || batch.ByteCount >= maxCoalescedBytes)
                {
                    flushImmediately = true;
                }
                else if (Interlocked.CompareExchange(ref timerScheduled, 1, 0) == 0)
                {
                    try
                    {
                        flushTimer.Change(coalesceWindow, Timeout.InfiniteTimeSpan);
                    }
                    catch (ObjectDisposedException)
                    {
                        Interlocked.Exchange(ref timerScheduled, 0);
                    }
                }
            }

            if (flushImmediately)
            {
                FlushNow();
            }
        }

        public void OnResized(TerminalMirrorResizeEvent resizeEvent)
        {
            if (Volatile.Read(ref disposed) != 0 || resizeEvent == null) return;
            string projectKey = "";
            lock (gate)
            {
                if (sessions.TryGetValue(resizeEvent.SessionId, out TrackedTerminalSessionSummary? summary))
                {
                    projectKey = summary.ProjectKey;
                    summary.Columns = resizeEvent.Columns;
                    summary.Rows = resizeEvent.Rows;
                    if (resizeEvent.Sequence > summary.LatestSequence) summary.LatestSequence = resizeEvent.Sequence;
                    summary.UpdatedAtUtc = resizeEvent.TimestampUtc;
                }
            }

            var payload = new
            {
                sessionId = resizeEvent.SessionId,
                sequence = resizeEvent.Sequence,
                columns = resizeEvent.Columns,
                rows = resizeEvent.Rows,
            };
            hub.Publish(
                RemoteStreamTopics.Terminal,
                "terminal.resized",
                JsonSerializer.Serialize(payload, RemoteJson.Options),
                projectKey,
                resizeEvent.SessionId);
        }

        public void OnInput(TerminalMirrorInputEvent inputEvent)
        {
            if (Volatile.Read(ref disposed) != 0 || inputEvent == null) return;
            lock (gate)
            {
                if (sessions.TryGetValue(inputEvent.SessionId, out TrackedTerminalSessionSummary? summary))
                {
                    if (inputEvent.Sequence > summary.LatestSequence) summary.LatestSequence = inputEvent.Sequence;
                    summary.UpdatedAtUtc = inputEvent.TimestampUtc;
                }
            }
        }

        public void OnStateChanged(TerminalMirrorStateEvent stateEvent)
        {
            if (Volatile.Read(ref disposed) != 0 || stateEvent == null) return;
            FlushNow();

            string projectKey = "";
            lock (gate)
            {
                if (sessions.TryGetValue(stateEvent.SessionId, out TrackedTerminalSessionSummary? summary))
                {
                    projectKey = summary.ProjectKey;
                    summary.State = stateEvent.CurrentState.ToString().ToLowerInvariant();
                    summary.ExitCode = stateEvent.ExitCode;
                    if (!string.IsNullOrEmpty(stateEvent.Reason) &&
                        stateEvent.Reason!.IndexOf("waiting", StringComparison.OrdinalIgnoreCase) >= 0)
                    {
                        summary.Waiting = true;
                    }
                    else if (stateEvent.CurrentState == TerminalSessionState.Exited ||
                             stateEvent.CurrentState == TerminalSessionState.Failed ||
                             stateEvent.CurrentState == TerminalSessionState.Terminated ||
                             stateEvent.CurrentState == TerminalSessionState.Stopping)
                    {
                        summary.Waiting = false;
                    }
                    if (stateEvent.Sequence > summary.LatestSequence) summary.LatestSequence = stateEvent.Sequence;
                    summary.UpdatedAtUtc = stateEvent.TimestampUtc;
                }
            }

            var payload = new
            {
                sessionId = stateEvent.SessionId,
                sequence = stateEvent.Sequence,
                previousState = stateEvent.PreviousState.ToString().ToLowerInvariant(),
                state = stateEvent.CurrentState.ToString().ToLowerInvariant(),
                exitCode = stateEvent.ExitCode,
                reason = stateEvent.Reason ?? "",
            };
            hub.Publish(
                RemoteStreamTopics.Terminal,
                "terminal.state",
                JsonSerializer.Serialize(payload, RemoteJson.Options),
                projectKey,
                stateEvent.SessionId);

            if (stateEvent.CurrentState == TerminalSessionState.Failed ||
                stateEvent.CurrentState == TerminalSessionState.Terminated)
            {
                hub.Publish(
                    RemoteStreamTopics.Alerts,
                    "terminal.alert",
                    JsonSerializer.Serialize(payload, RemoteJson.Options),
                    projectKey,
                    stateEvent.SessionId);
            }
        }

        public void FlushNow()
        {
            List<KeyValuePair<string, PendingOutputBatch>> batches;
            lock (gate)
            {
                Interlocked.Exchange(ref timerScheduled, 0);
                if (pendingOutputs.Count == 0) return;
                batches = new List<KeyValuePair<string, PendingOutputBatch>>(pendingOutputs);
                pendingOutputs.Clear();
            }

            foreach (KeyValuePair<string, PendingOutputBatch> pair in batches)
            {
                PendingOutputBatch batch = pair.Value;
                string text = batch.Text.ToString();
                if (text.Length > maxCoalescedBytes)
                {
                    text = text.Substring(text.Length - maxCoalescedBytes);
                }

                var payload = new
                {
                    sessionId = pair.Key,
                    firstSequence = batch.FirstSequence,
                    lastSequence = batch.LastSequence,
                    chunkCount = batch.ChunkCount,
                    byteCount = batch.ByteCount,
                    text,
                };
                hub.Publish(
                    RemoteStreamTopics.Terminal,
                    "terminal.output",
                    JsonSerializer.Serialize(payload, RemoteJson.Options),
                    batch.ProjectKey,
                    pair.Key);
            }
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0) return;
            try { flushTimer.Change(Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan); } catch (ObjectDisposedException) { }
            try { flushTimer.Dispose(); } catch (ObjectDisposedException) { }
            lock (gate)
            {
                pendingOutputs.Clear();
                catchUpBuffers.Clear();
            }
        }
    }

    public sealed class RemoteProviderLimitItem
    {
        public string Provider { get; set; } = "";
        public string Pool { get; set; } = "";
        public string Status { get; set; } = "ready";
        public string? Reason { get; set; }
        public string? ResetAtUtc { get; set; }
    }

    public static class RemoteProviderLimitProjector
    {
        public static List<RemoteProviderLimitItem> Build(IReadOnlyList<PortfolioProviderItem>? providers)
        {
            var items = new List<RemoteProviderLimitItem>();
            if (providers == null || providers.Count == 0) return items;

            foreach (PortfolioProviderItem p in providers)
            {
                if (p == null) continue;
                string provider = FirstNonEmpty(p.ProviderId, p.Agent, p.ProviderLabel);
                if (provider.Length == 0) continue;
                string pool = string.IsNullOrWhiteSpace(p.Agent) ? "default" : p.Agent.Trim();

                string status;
                string? reason = null;
                string? resetAtUtc = null;
                if (p.Stopped || p.MaxParallel <= 0)
                {
                    status = "off";
                    reason = p.Stopped
                        ? (!string.IsNullOrWhiteSpace(p.StopLevel) ? "stopped (" + p.StopLevel.Trim() + ")" : "stopped")
                        : "disabled (maxParallel=0)";
                }
                else if (p.Held)
                {
                    status = "limit-held";
                    string resetSrc = (p.ResetSource ?? "").Trim();
                    string srcSuffix = resetSrc.Length > 0 ? ", " + resetSrc : "";
                    if (string.Equals((p.HoldKind ?? "").Trim(), "probe", StringComparison.OrdinalIgnoreCase))
                    {
                        reason = "quota limit (probe" + srcSuffix + ")";
                    }
                    else
                    {
                        reason = resetSrc.Length > 0 ? "quota limit (" + resetSrc + ")" : "quota limit";
                    }
                    if (p.HoldUntil.HasValue)
                    {
                        resetAtUtc = p.HoldUntil.Value.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture);
                    }
                }
                else
                {
                    status = "ready";
                }

                items.Add(new RemoteProviderLimitItem
                {
                    Provider = provider,
                    Pool = pool,
                    Status = status,
                    Reason = reason,
                    ResetAtUtc = resetAtUtc,
                });
            }

            items.Sort((a, b) =>
            {
                int cmp = StringComparer.OrdinalIgnoreCase.Compare(a.Provider, b.Provider);
                if (cmp != 0) return cmp;
                cmp = StringComparer.Ordinal.Compare(a.Provider, b.Provider);
                if (cmp != 0) return cmp;
                cmp = StringComparer.OrdinalIgnoreCase.Compare(a.Pool, b.Pool);
                if (cmp != 0) return cmp;
                return StringComparer.Ordinal.Compare(a.Pool, b.Pool);
            });
            return items;
        }

        private static string FirstNonEmpty(string? a, string? b, string? c)
        {
            if (!string.IsNullOrWhiteSpace(a)) return a!.Trim();
            if (!string.IsNullOrWhiteSpace(b)) return b!.Trim();
            if (!string.IsNullOrWhiteSpace(c)) return c!.Trim();
            return "";
        }
    }

    public sealed class PortfolioStateStreamAdapter : IDisposable
    {
        private sealed class PortfolioDigest
        {
            public int RepoCount;
            public int HeldRepoCount;
            public int QueueCount;
            public int PinnedCount;
            public int WorkerCount;
            public bool Paused;
            public bool GlobalStop;
            public string StopSummary = "";
            public string QueueStamp = "";
            public string QueueOrder = "";
            public Dictionary<string, int> RepoQueueCounts = new Dictionary<string, int>(StringComparer.Ordinal);
            public List<RemoteProviderLimitItem> ProviderLimits = new List<RemoteProviderLimitItem>();
        }

        private readonly object gate = new object();
        private readonly RemoteStreamHub hub;
        private readonly TimeSpan coalesceWindow;
        private readonly Timer flushTimer;

        private PortfolioSnapshot? pendingSnapshot;
        private PortfolioDigest? lastDigest;
        private int timerScheduled;
        private int disposed;

        public PortfolioStateStreamAdapter(RemoteStreamHub hub, TimeSpan? coalesceWindow = null)
        {
            this.hub = hub ?? throw new ArgumentNullException(nameof(hub));
            TimeSpan window = coalesceWindow ?? TimeSpan.FromMilliseconds(150);
            this.coalesceWindow = window >= TimeSpan.Zero ? window : TimeSpan.Zero;
            flushTimer = new Timer(_ => FlushNow(), null, Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan);
        }

        public void PublishPortfolioRefresh(PortfolioSnapshot snapshot)
        {
            if (Volatile.Read(ref disposed) != 0 || snapshot == null) return;

            bool flushImmediately = false;
            lock (gate)
            {
                if (Volatile.Read(ref disposed) != 0) return;
                pendingSnapshot = snapshot;
                if (coalesceWindow == TimeSpan.Zero)
                {
                    flushImmediately = true;
                }
                else if (Interlocked.CompareExchange(ref timerScheduled, 1, 0) == 0)
                {
                    try
                    {
                        flushTimer.Change(coalesceWindow, Timeout.InfiniteTimeSpan);
                    }
                    catch (ObjectDisposedException)
                    {
                        Interlocked.Exchange(ref timerScheduled, 0);
                    }
                }
            }

            if (flushImmediately)
            {
                FlushNow();
            }
        }

        public void FlushNow()
        {
            PortfolioSnapshot? snapshot;
            PortfolioDigest? prev;
            PortfolioDigest next;

            lock (gate)
            {
                Interlocked.Exchange(ref timerScheduled, 0);
                if (pendingSnapshot == null) return;
                snapshot = pendingSnapshot;
                pendingSnapshot = null;
                prev = lastDigest;
                next = BuildDigest(snapshot);
                lastDigest = next;
            }

            if (prev == null ||
                prev.RepoCount != next.RepoCount ||
                prev.HeldRepoCount != next.HeldRepoCount ||
                prev.WorkerCount != next.WorkerCount ||
                prev.Paused != next.Paused ||
                prev.GlobalStop != next.GlobalStop ||
                !string.Equals(prev.QueueOrder, next.QueueOrder, StringComparison.Ordinal))
            {
                var summaryPayload = new
                {
                    repoCount = next.RepoCount,
                    heldRepoCount = next.HeldRepoCount,
                    queueCount = next.QueueCount,
                    pinnedCount = next.PinnedCount,
                    workerCount = next.WorkerCount,
                    queueOrder = next.QueueOrder,
                    paused = next.Paused,
                    globalStop = next.GlobalStop,
                    stopSummary = next.StopSummary,
                    providerLimits = next.ProviderLimits,
                };
                hub.Publish(
                    RemoteStreamTopics.Portfolio,
                    "portfolio.summary",
                    JsonSerializer.Serialize(summaryPayload, RemoteJson.Options));
            }

            if ((prev == null && next.ProviderLimits.Count > 0) ||
                (prev != null && !ProviderLimitsEqual(prev.ProviderLimits, next.ProviderLimits)))
            {
                int readyCount = 0;
                int limitHeldCount = 0;
                int offCount = 0;
                foreach (RemoteProviderLimitItem item in next.ProviderLimits)
                {
                    if (string.Equals(item.Status, "ready", StringComparison.Ordinal)) readyCount++;
                    else if (string.Equals(item.Status, "limit-held", StringComparison.Ordinal)) limitHeldCount++;
                    else if (string.Equals(item.Status, "off", StringComparison.Ordinal)) offCount++;
                }
                var limitsPayload = new
                {
                    capturedAtUtc = snapshot.CapturedAtUtc,
                    readyCount,
                    limitHeldCount,
                    offCount,
                    providerLimits = next.ProviderLimits,
                };
                hub.Publish(
                    RemoteStreamTopics.Portfolio,
                    "limits.delta",
                    JsonSerializer.Serialize(limitsPayload, RemoteJson.Options));
            }

            if (prev == null ||
                prev.QueueCount != next.QueueCount ||
                prev.PinnedCount != next.PinnedCount ||
                !string.Equals(prev.QueueStamp, next.QueueStamp, StringComparison.Ordinal) ||
                !DictionaryEquals(prev.RepoQueueCounts, next.RepoQueueCounts))
            {
                var queuePayload = new
                {
                    stamp = next.QueueStamp,
                    totalRows = next.QueueCount,
                    pinnedRows = next.PinnedCount,
                    byRepo = next.RepoQueueCounts,
                };
                hub.Publish(
                    RemoteStreamTopics.Queues,
                    "queues.delta",
                    JsonSerializer.Serialize(queuePayload, RemoteJson.Options));
            }

            if (prev == null ||
                prev.Paused != next.Paused ||
                prev.GlobalStop != next.GlobalStop ||
                !string.Equals(prev.StopSummary, next.StopSummary, StringComparison.Ordinal))
            {
                var alertPayload = new
                {
                    paused = next.Paused,
                    globalStop = next.GlobalStop,
                    summary = next.StopSummary,
                };
                hub.Publish(
                    RemoteStreamTopics.Alerts,
                    "alerts.stop-state",
                    JsonSerializer.Serialize(alertPayload, RemoteJson.Options));
            }
        }

        private static PortfolioDigest BuildDigest(PortfolioSnapshot snapshot)
        {
            var digest = new PortfolioDigest
            {
                RepoCount = snapshot.Repositories != null ? snapshot.Repositories.Count : 0,
                QueueCount = snapshot.Queue != null && snapshot.Queue.Rows != null ? snapshot.Queue.Rows.Count : 0,
                WorkerCount = snapshot.Workers != null ? snapshot.Workers.Count : 0,
                Paused = snapshot.StopState != null && snapshot.StopState.Paused,
                GlobalStop = snapshot.StopState != null && snapshot.StopState.GlobalStopPresent,
                StopSummary = snapshot.StopState != null ? snapshot.StopState.SummaryText : "",
                QueueStamp = snapshot.Queue != null ? snapshot.Queue.Stamp : "",
                QueueOrder = snapshot.QueueOrder ?? "",
                ProviderLimits = RemoteProviderLimitProjector.Build(snapshot.Providers),
            };

            if (snapshot.Repositories != null)
            {
                foreach (PortfolioRepoItem repo in snapshot.Repositories)
                {
                    if (repo.IsHeld) digest.HeldRepoCount++;
                }
            }

            if (snapshot.Queue != null && snapshot.Queue.Rows != null)
            {
                foreach (PortfolioQueueRow row in snapshot.Queue.Rows)
                {
                    if (row.IsPinned) digest.PinnedCount++;
                    string key = row.Repo ?? "";
                    digest.RepoQueueCounts.TryGetValue(key, out int existing);
                    digest.RepoQueueCounts[key] = existing + 1;
                }
            }

            return digest;
        }

        private static bool DictionaryEquals(Dictionary<string, int> a, Dictionary<string, int> b)
        {
            if (a.Count != b.Count) return false;
            foreach (KeyValuePair<string, int> pair in a)
            {
                if (!b.TryGetValue(pair.Key, out int val) || val != pair.Value) return false;
            }
            return true;
        }

        private static bool ProviderLimitsEqual(List<RemoteProviderLimitItem> a, List<RemoteProviderLimitItem> b)
        {
            if (a.Count != b.Count) return false;
            for (int i = 0; i < a.Count; i++)
            {
                RemoteProviderLimitItem x = a[i];
                RemoteProviderLimitItem y = b[i];
                if (!string.Equals(x.Provider, y.Provider, StringComparison.Ordinal) ||
                    !string.Equals(x.Pool, y.Pool, StringComparison.Ordinal) ||
                    !string.Equals(x.Status, y.Status, StringComparison.Ordinal) ||
                    !string.Equals(x.Reason, y.Reason, StringComparison.Ordinal) ||
                    !string.Equals(x.ResetAtUtc, y.ResetAtUtc, StringComparison.Ordinal))
                {
                    return false;
                }
            }
            return true;
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0) return;
            try { flushTimer.Change(Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan); } catch (ObjectDisposedException) { }
            try { flushTimer.Dispose(); } catch (ObjectDisposedException) { }
            lock (gate)
            {
                pendingSnapshot = null;
            }
        }
    }

    /// <summary>
    /// CANONR-1073: tracks remote debug APK builds and publishes build.queued, build.waiting-token, build.building,
    /// build.delivering, build.ready and build.failed on the builds topic. Stages only move forward, each once;
    /// failed may follow any non-final stage. Only a debug APK is ever recorded as the delivered artifact (Invariant 4).
    /// </summary>
    public sealed class RemoteBuildProgressTracker
    {
        public const string StageQueued = "queued";
        public const string StageWaitingToken = "waiting-token";
        public const string StageBuilding = "building";
        public const string StageDelivering = "delivering";
        public const string StageReady = "ready";
        public const string StageFailed = "failed";
        public const int MaxTrackedBuilds = 64;

        private static readonly string[] StageOrder = new string[]
        {
            StageQueued, StageWaitingToken, StageBuilding, StageDelivering, StageReady, StageFailed,
        };

        private sealed class BuildState
        {
            public string Project = "";
            public int StageIndex = -1;
            public string? ArtifactPath;
        }

        private readonly RemoteStreamHub? hub;
        private readonly object gate = new object();
        private readonly Dictionary<string, BuildState> builds = new Dictionary<string, BuildState>(StringComparer.Ordinal);
        private readonly Queue<string> order = new Queue<string>();

        public RemoteBuildProgressTracker(RemoteStreamHub? hub)
        {
            this.hub = hub;
        }

        public static IReadOnlyList<string> Stages { get { return StageOrder; } }

        public static string EventTypeOf(string stage)
        {
            return "build." + stage;
        }

        /// <summary>A debug APK by name: .apk, names debug, never release (Invariant 4).</summary>
        public static bool IsDebugApkName(string? fileName)
        {
            string name = fileName ?? "";
            return name.EndsWith(".apk", StringComparison.OrdinalIgnoreCase) &&
                name.IndexOf("debug", StringComparison.OrdinalIgnoreCase) >= 0 &&
                name.IndexOf("release", StringComparison.OrdinalIgnoreCase) < 0;
        }

        public string NewBuildId()
        {
            return Guid.NewGuid().ToString("N").Substring(0, 16);
        }

        /// <summary>Moves one build to a stage and publishes build.&lt;stage&gt;. False when the move is unknown, repeated or backwards.</summary>
        public bool Report(string buildId, string project, string stage, string? detail = null, string? artifactPath = null)
        {
            string id = (buildId ?? "").Trim();
            int idx = Array.IndexOf(StageOrder, (stage ?? "").Trim().ToLowerInvariant());
            if (id.Length == 0 || idx < 0) return false;
            string? artifactName = null;
            lock (gate)
            {
                if (!builds.TryGetValue(id, out BuildState? state))
                {
                    if (idx != 0 && idx != StageOrder.Length - 1) return false;
                    state = new BuildState { Project = project ?? "" };
                    builds[id] = state;
                    order.Enqueue(id);
                    while (order.Count > MaxTrackedBuilds) builds.Remove(order.Dequeue());
                }
                if (state.StageIndex >= 4) return false;
                if (idx <= state.StageIndex) return false;
                if (!string.IsNullOrWhiteSpace(artifactPath))
                {
                    if (!IsDebugApkName(System.IO.Path.GetFileName(artifactPath))) return false;
                    state.ArtifactPath = artifactPath;
                }
                if (idx == 4 && state.ArtifactPath == null) return false;
                state.StageIndex = idx;
                if (state.ArtifactPath != null) artifactName = System.IO.Path.GetFileName(state.ArtifactPath);
            }

            if (hub != null)
            {
                string data = JsonSerializer.Serialize(new
                {
                    buildId = id,
                    project = project ?? "",
                    stage = StageOrder[idx],
                    detail = string.IsNullOrWhiteSpace(detail) ? null : RemoteRedactor.RedactText(detail!),
                    artifactName,
                }, RemoteJson.Options);
                hub.Publish(RemoteStreamTopics.Builds, EventTypeOf(StageOrder[idx]), data, project, id);
            }
            return true;
        }

        public string? GetStage(string buildId)
        {
            lock (gate)
            {
                return builds.TryGetValue(buildId ?? "", out BuildState? s) && s.StageIndex >= 0 ? StageOrder[s.StageIndex] : null;
            }
        }

        /// <summary>The delivered debug APK of a ready build of that project, or false.</summary>
        public bool TryGetReadyArtifact(string buildId, string project, out string artifactPath)
        {
            artifactPath = "";
            lock (gate)
            {
                if (!builds.TryGetValue(buildId ?? "", out BuildState? s)) return false;
                if (s.StageIndex != 4 || s.ArtifactPath == null) return false;
                if (!string.Equals(s.Project, project ?? "", StringComparison.Ordinal)) return false;
                artifactPath = s.ArtifactPath;
                return true;
            }
        }
    }

    public sealed class RemoteStreamAdapters : IDisposable
    {
        public RemoteStreamAdapters(
            RemoteStreamHub hub,
            IWorkerObservatoryFeed? observatoryFeed = null,
            RemoteStreamAdapterOptions? options = null)
        {
            if (hub == null) throw new ArgumentNullException(nameof(hub));
            RemoteStreamAdapterOptions opts = options ?? new RemoteStreamAdapterOptions();

            Hub = hub;
            if (observatoryFeed != null)
            {
                Observatory = new ObservatoryStreamAdapter(hub, observatoryFeed, opts.WorkerCoalesceWindow);
            }
            Terminal = new TerminalMirrorStreamAdapter(hub, opts.TerminalCoalesceWindow, opts.MaxCoalescedTerminalBytes);
            Portfolio = new PortfolioStateStreamAdapter(hub, opts.PortfolioCoalesceWindow);
            Builds = new RemoteBuildProgressTracker(hub);
        }

        public RemoteStreamHub Hub { get; }
        public ObservatoryStreamAdapter? Observatory { get; }
        public TerminalMirrorStreamAdapter Terminal { get; }
        public PortfolioStateStreamAdapter Portfolio { get; }
        public RemoteBuildProgressTracker Builds { get; }

        public void FlushAll()
        {
            Observatory?.FlushNow();
            Terminal.FlushNow();
            Portfolio.FlushNow();
        }

        public void Dispose()
        {
            Observatory?.Dispose();
            Terminal.Dispose();
            Portfolio.Dispose();
        }
    }
}
