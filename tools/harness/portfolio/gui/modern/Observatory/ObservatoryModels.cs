#nullable enable
// CANONR-1006 (child 1/5 of CANONR-0936): read-only data models of the live worker observatory.
// Pure .NET - no WPF, no file or process access - so the fast test suite compiles this file on its own.
using System;
using System.Collections.Generic;

namespace PQShell.Modern.Observatory
{
    public enum WorkerActivityKind
    {
        AgentNote,
        FileRead,
        FileEdit,
        CommandRun,
        TestOutcome,
        ToolError,
        Heartbeat,
        StageChange,
    }

    public enum ObservatoryAlertLevel
    {
        Normal,
        QuietWarning,
        ThrashDanger,
    }

    public enum WorkerStreamMode
    {
        LiveTranscript,
        HeartbeatOnly,
    }

    public enum ObservatoryEmptyReason
    {
        Idle,
        Paused,
        Stopped,
        ProviderLimit,
    }

    /// <summary>One line of worker activity: a concise summary for the card, the raw text for the expander.</summary>
    public sealed class WorkerActivityEntry
    {
        public DateTime TimestampUtc { get; init; }
        public WorkerActivityKind Kind { get; init; }
        /// <summary>One line, no line breaks, cut to a fixed length.</summary>
        public string Summary { get; init; } = "";
        /// <summary>Full text of the record part (capped by the parser); shown only when the owner expands the entry.</summary>
        public string RawDetail { get; init; } = "";
        public string ToolName { get; init; } = "";
        /// <summary>File path or command the entry is about; empty when it has none.</summary>
        public string Target { get; init; } = "";
        public bool IsError { get; init; }
    }

    public sealed class WorkerCardSnapshot
    {
        public int Slot { get; init; }
        public int Pid { get; init; }
        public string Repo { get; init; } = "";
        public string TicketId { get; init; } = "";
        public string Title { get; init; } = "";
        public string Provider { get; init; } = "";
        public string Model { get; init; } = "";
        public string PinnedRepo { get; init; } = "";
        public bool StrictRepo { get; init; }
        public string WorkMode { get; init; } = "";
        public string PhasePill { get; init; } = "";
        public WorkerStreamMode StreamMode { get; init; }
        /// <summary>Why the card has no live stream (empty while LiveTranscript).</summary>
        public string StreamReason { get; init; } = "";
        public TimeSpan Elapsed { get; init; }
        public DateTime? LastActivityUtc { get; init; }
        public TimeSpan? LastActivityAge { get; init; }
        public decimal? EstimatedCostUsd { get; init; }
        public ObservatoryAlertLevel AlertLevel { get; init; }
        public string AlertReason { get; init; } = "";
        public int ErrorCount { get; init; }
        public IReadOnlyList<WorkerActivityEntry> RecentEntries { get; init; } = Array.Empty<WorkerActivityEntry>();
    }

    public sealed class FinishedWorkerSummary
    {
        public int Slot { get; init; }
        public string Repo { get; init; } = "";
        public string TicketId { get; init; } = "";
        public string Title { get; init; } = "";
        public string Agent { get; init; } = "";
        public string Model { get; init; } = "";
        public string Outcome { get; init; } = "";
        public string StatusBefore { get; init; } = "";
        public string StatusAfter { get; init; } = "";
        public TimeSpan Duration { get; init; }
        public decimal? CostUsd { get; init; }
        public DateTime FinishedAtUtc { get; init; }
    }

    /// <summary>
    /// Fixed-capacity, oldest-out buffer of one card's activity. The raw transcript stays in the provider's file;
    /// PQShell keeps only this many entries in memory and writes none of them to disk.
    /// </summary>
    public sealed class WorkerActivityRingBuffer
    {
        public const int DefaultCapacity = 200;
        private readonly object gate = new object();
        private readonly WorkerActivityEntry?[] items;
        private int start;
        private int count;
        private long totalAdded;
        private int errorsInWindow;

        public WorkerActivityRingBuffer(int capacity = DefaultCapacity)
        {
            if (capacity < 1) throw new ArgumentOutOfRangeException(nameof(capacity), "capacity must be at least 1");
            items = new WorkerActivityEntry?[capacity];
        }

        public int Capacity => items.Length;

        public int Count { get { lock (gate) return count; } }

        /// <summary>Every entry ever added, including those already pushed out.</summary>
        public long TotalAdded { get { lock (gate) return totalAdded; } }

        /// <summary>Errors among the entries still held.</summary>
        public int ErrorCount { get { lock (gate) return errorsInWindow; } }

        public void Add(WorkerActivityEntry entry)
        {
            if (entry == null) throw new ArgumentNullException(nameof(entry));
            lock (gate)
            {
                if (count == items.Length)
                {
                    if (items[start]!.IsError) errorsInWindow--;
                    items[start] = entry;
                    start = (start + 1) % items.Length;
                }
                else
                {
                    items[(start + count) % items.Length] = entry;
                    count++;
                }
                if (entry.IsError) errorsInWindow++;
                totalAdded++;
            }
        }

        public void AddRange(IEnumerable<WorkerActivityEntry> entries)
        {
            foreach (var e in entries) Add(e);
        }

        /// <summary>Entries oldest first; <paramref name="max"/> keeps only the newest ones.</summary>
        public IReadOnlyList<WorkerActivityEntry> Snapshot(int max = int.MaxValue)
        {
            lock (gate)
            {
                int take = Math.Min(count, Math.Max(0, max));
                var list = new List<WorkerActivityEntry>(take);
                for (int i = count - take; i < count; i++) list.Add(items[(start + i) % items.Length]!);
                return list;
            }
        }

        public void Clear()
        {
            lock (gate)
            {
                Array.Clear(items, 0, items.Length);
                start = 0;
                count = 0;
                errorsInWindow = 0;
            }
        }
    }
}
