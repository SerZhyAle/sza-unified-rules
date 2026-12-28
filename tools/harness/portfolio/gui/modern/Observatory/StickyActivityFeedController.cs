#nullable enable
// CANONR-1012 (child 3/5 of CANONR-0936): pure-.NET scroll and batching state machine of one worker card's activity feed,
// plus the card's text formatting and stop-action delegation. No WPF, no timers: the control calls Flush on its own
// render tick, so many verbose workers cost one batched update per card per tick instead of one per entry.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace PQShell.Modern.Observatory
{
    public enum FeedVerbosity
    {
        /// <summary>One line per entry.</summary>
        Concise,
        /// <summary>Summary line plus a short wrapped preview of the record text (default).</summary>
        Detailed,
        /// <summary>Concise line followed by the raw record text.</summary>
        RawDetails,
    }

    public enum FeedCategory
    {
        All,
        Notes,
        Tools,
        Errors,
    }

    public sealed class FeedLine
    {
        /// <summary>Stable position of the entry in the stream (1 = first ever added); survives filtering and trimming.</summary>
        public long Sequence { get; init; }
        public WorkerActivityEntry Entry { get; init; } = new WorkerActivityEntry();
        public string Badge { get; init; } = "";
        public string Text { get; init; } = "";
        public bool IsError { get; init; }
    }

    public sealed class StickyActivityFeedController
    {
        /// <summary>Distance from the bottom, in device-independent pixels, that still counts as pinned.</summary>
        public const double PinToleranceDips = 4.0;

        private readonly object gate = new object();
        private readonly WorkerActivityRingBuffer buffer;
        private readonly List<WorkerActivityEntry> pending = new List<WorkerActivityEntry>();
        private bool pinned = true;
        private long firstUnreadSequence = long.MaxValue;
        private long droppedBeforeFlush;
        private bool hasLastKey;
        private long lastTicks;
        private WorkerActivityKind lastKind;
        private string lastSummary = "";
        private FeedVerbosity verbosity = FeedVerbosity.Detailed;
        private FeedCategory category = FeedCategory.All;

        public StickyActivityFeedController(int capacity = WorkerActivityRingBuffer.DefaultCapacity)
        {
            buffer = new WorkerActivityRingBuffer(capacity);
        }

        /// <summary>Raised after Flush or a state change that alters what the view shows.</summary>
        public event EventHandler? Changed;

        /// <summary>Raised by JumpToLatest so the view scrolls to the last line.</summary>
        public event EventHandler? ScrollToLatestRequested;

        public bool UseLocalTime { get; set; }

        public bool IsPinnedToBottom { get { lock (gate) return pinned; } }

        public int PendingCount { get { lock (gate) return pending.Count; } }

        /// <summary>Entries discarded before they were applied because a burst exceeded the buffer capacity.</summary>
        public long DroppedCount { get { lock (gate) return droppedBeforeFlush; } }

        public FeedVerbosity Verbosity
        {
            get { lock (gate) return verbosity; }
            set { bool changed; lock (gate) { changed = verbosity != value; verbosity = value; } if (changed) RaiseChanged(); }
        }

        public FeedCategory Category
        {
            get { lock (gate) return category; }
            set { bool changed; lock (gate) { changed = category != value; category = value; } if (changed) RaiseChanged(); }
        }

        /// <summary>Newer entries, matching the category filter, that arrived while auto-follow was paused.</summary>
        public int UnreadCount
        {
            get
            {
                lock (gate)
                {
                    if (pinned) return 0;
                    int unread = 0;
                    var all = buffer.Snapshot();
                    long total = buffer.TotalAdded;
                    for (int i = 0; i < all.Count; i++)
                    {
                        long seq = total - all.Count + 1 + i;
                        if (seq >= firstUnreadSequence && Matches(all[i], category)) unread++;
                    }
                    return unread;
                }
            }
        }

        /// <summary>Queue one entry; safe from any thread and cheap, the view changes only on Flush.</summary>
        public void Append(WorkerActivityEntry entry)
        {
            if (entry == null) throw new ArgumentNullException(nameof(entry));
            lock (gate)
            {
                pending.Add(entry);
                TrimPendingLocked();
            }
        }

        public void AppendBatch(IEnumerable<WorkerActivityEntry> entries)
        {
            if (entries == null) throw new ArgumentNullException(nameof(entries));
            lock (gate)
            {
                foreach (var e in entries)
                {
                    if (e != null) pending.Add(e);
                }
                TrimPendingLocked();
            }
        }

        /// <summary>
        /// Queue only the entries of a fresh snapshot window that this feed has not seen yet. The window is the newest
        /// entries of the worker; the last entry queued before is found again by timestamp, kind and summary.
        /// </summary>
        public int SyncFromSnapshot(IReadOnlyList<WorkerActivityEntry> recent)
        {
            if (recent == null) throw new ArgumentNullException(nameof(recent));
            if (recent.Count == 0) return 0;
            int from = 0;
            lock (gate)
            {
                if (hasLastKey)
                {
                    int found = -1;
                    for (int i = recent.Count - 1; i >= 0; i--)
                    {
                        if (SameKey(recent[i], lastTicks, lastKind, lastSummary)) { found = i; break; }
                    }
                    if (found >= 0)
                    {
                        from = found + 1;
                    }
                    else
                    {
                        while (from < recent.Count && recent[from].TimestampUtc.Ticks <= lastTicks) from++;
                    }
                }
                var tail = recent[recent.Count - 1];
                hasLastKey = true;
                lastTicks = tail.TimestampUtc.Ticks;
                lastKind = tail.Kind;
                lastSummary = tail.Summary;
            }
            int added = 0;
            for (int i = from; i < recent.Count; i++)
            {
                Append(recent[i]);
                added++;
            }
            return added;
        }

        private static bool SameKey(WorkerActivityEntry e, long ticks, WorkerActivityKind kind, string summary)
        {
            return e.TimestampUtc.Ticks == ticks && e.Kind == kind && string.Equals(e.Summary, summary, StringComparison.Ordinal);
        }

        /// <summary>Apply everything queued in one step. Returns true when the view has something new to show.</summary>
        public bool Flush()
        {
            bool any;
            lock (gate)
            {
                any = pending.Count > 0;
                if (any)
                {
                    buffer.AddRange(pending);
                    pending.Clear();
                }
            }
            if (any) RaiseChanged();
            return any;
        }

        /// <summary>The owner scrolled upward: stop following at once so a new entry never moves the line being read.</summary>
        public void NotifyUserScrolledUp()
        {
            bool changed;
            lock (gate) changed = PauseLocked();
            if (changed) RaiseChanged();
        }

        /// <summary>Report a user-driven scroll position. Far from the bottom pauses, back at the bottom resumes.</summary>
        public void ReportScroll(double verticalOffset, double viewportHeight, double extentHeight)
        {
            double distance = extentHeight - (verticalOffset + viewportHeight);
            bool atBottom = viewportHeight >= extentHeight || distance <= PinToleranceDips;
            bool changed;
            lock (gate)
            {
                if (atBottom)
                {
                    changed = !pinned;
                    pinned = true;
                    firstUnreadSequence = long.MaxValue;
                }
                else
                {
                    changed = PauseLocked();
                }
            }
            if (changed) RaiseChanged();
        }

        /// <summary>Resume live tailing: apply queued entries, clear the unread count and ask the view to scroll to the end.</summary>
        public void JumpToLatest()
        {
            lock (gate)
            {
                if (pending.Count > 0)
                {
                    buffer.AddRange(pending);
                    pending.Clear();
                }
                pinned = true;
                firstUnreadSequence = long.MaxValue;
            }
            RaiseChanged();
            ScrollToLatestRequested?.Invoke(this, EventArgs.Empty);
        }

        /// <summary>Lines the view shows now: category filter applied, text shaped by the verbosity.</summary>
        public IReadOnlyList<FeedLine> VisibleLines()
        {
            FeedCategory cat;
            FeedVerbosity verb;
            IReadOnlyList<WorkerActivityEntry> all;
            long total;
            lock (gate)
            {
                cat = category;
                verb = verbosity;
                all = buffer.Snapshot();
                total = buffer.TotalAdded;
            }
            var lines = new List<FeedLine>(all.Count);
            for (int i = 0; i < all.Count; i++)
            {
                var entry = all[i];
                if (!Matches(entry, cat)) continue;
                lines.Add(new FeedLine
                {
                    Sequence = total - all.Count + 1 + i,
                    Entry = entry,
                    Badge = ObservatoryThemeAdapter.ActivityBadge(entry.Kind, entry.IsError),
                    Text = FormatEntry(entry, verb, UseLocalTime),
                    IsError = entry.IsError || entry.Kind == WorkerActivityKind.ToolError,
                });
            }
            return lines;
        }

        public static bool Matches(WorkerActivityEntry entry, FeedCategory category)
        {
            switch (category)
            {
                case FeedCategory.Notes:
                    return entry.Kind == WorkerActivityKind.AgentNote || entry.Kind == WorkerActivityKind.StageChange;
                case FeedCategory.Tools:
                    return entry.Kind == WorkerActivityKind.FileRead || entry.Kind == WorkerActivityKind.FileEdit
                        || entry.Kind == WorkerActivityKind.CommandRun || entry.Kind == WorkerActivityKind.TestOutcome;
                case FeedCategory.Errors:
                    return entry.IsError || entry.Kind == WorkerActivityKind.ToolError;
                default:
                    return true;
            }
        }

        /// <summary>Short wrapped preview of the record text: first lines, about 600 characters, never the whole record.</summary>
        public const int DetailPreviewMax = 600;

        public static string DetailPreview(string? text)
        {
            string s = (text ?? "").Replace("\r\n", "\n").Replace('\r', '\n');
            var kept = new List<string>();
            int used = 0;
            foreach (var part in s.Split('\n'))
            {
                string t = part.TrimEnd();
                if (t.Length == 0) continue;
                if (kept.Count >= 3) break;
                if (used + t.Length > DetailPreviewMax)
                {
                    t = t.Substring(0, Math.Max(0, DetailPreviewMax - used - 2)) + "..";
                    kept.Add(t);
                    break;
                }
                kept.Add(t);
                used += t.Length + 1;
                if (used >= DetailPreviewMax) break;
            }
            string joined = string.Join("\n", kept);
            if (joined.Length > DetailPreviewMax) joined = joined.Substring(0, DetailPreviewMax - 2) + "..";
            return joined;
        }

        public static string FormatEntry(WorkerActivityEntry entry, FeedVerbosity verbosity, bool localTime = false)
        {
            DateTime stamp = localTime ? entry.TimestampUtc.ToLocalTime() : entry.TimestampUtc;
            string badge = ObservatoryThemeAdapter.ActivityBadge(entry.Kind, entry.IsError);
            string line = stamp.ToString("HH:mm:ss", CultureInfo.InvariantCulture) + " " + badge + " " + entry.Summary;
            if (verbosity == FeedVerbosity.RawDetails && !string.IsNullOrEmpty(entry.RawDetail)
                && !string.Equals(entry.RawDetail, entry.Summary, StringComparison.Ordinal))
            {
                return line + "\n" + entry.RawDetail;
            }
            if (verbosity == FeedVerbosity.Detailed && !string.IsNullOrEmpty(entry.RawDetail)
                && !string.Equals(entry.RawDetail, entry.Summary, StringComparison.Ordinal))
            {
                string preview = DetailPreview(entry.RawDetail);
                if (preview.Length > 0 && !string.Equals(preview, entry.Summary, StringComparison.Ordinal))
                {
                    return line + "\n" + preview;
                }
            }
            return line;
        }

        private bool PauseLocked()
        {
            if (!pinned) return false;
            pinned = false;
            firstUnreadSequence = buffer.TotalAdded + 1;
            return true;
        }

        private void TrimPendingLocked()
        {
            int overflow = pending.Count - buffer.Capacity;
            if (overflow > 0)
            {
                pending.RemoveRange(0, overflow);
                droppedBeforeFlush += overflow;
            }
        }

        private void RaiseChanged()
        {
            Changed?.Invoke(this, EventArgs.Empty);
        }
    }

    /// <summary>Text shown on a worker card header and heartbeat block.</summary>
    public static class WorkerCardText
    {
        public static string FormatElapsed(TimeSpan elapsed)
        {
            if (elapsed < TimeSpan.Zero) elapsed = TimeSpan.Zero;
            int hours = (int)elapsed.TotalHours;
            return hours > 0
                ? string.Format(CultureInfo.InvariantCulture, "{0}h {1:00}m {2:00}s", hours, elapsed.Minutes, elapsed.Seconds)
                : string.Format(CultureInfo.InvariantCulture, "{0:00}m {1:00}s", elapsed.Minutes, elapsed.Seconds);
        }

        /// <summary>Exact age of the last activity or heartbeat, for example "last activity 12s ago".</summary>
        public static string FormatAge(string label, TimeSpan? age)
        {
            if (age == null) return label + " none yet";
            var span = age.Value < TimeSpan.Zero ? TimeSpan.Zero : age.Value;
            string text = span.TotalSeconds < 60
                ? string.Format(CultureInfo.InvariantCulture, "{0}s", (int)span.TotalSeconds)
                : FormatElapsed(span);
            return label + " " + text + " ago";
        }

        public static string FormatCost(decimal? costUsd)
        {
            return costUsd == null
                ? "cost n/a"
                : "~$" + costUsd.Value.ToString("0.00", CultureInfo.InvariantCulture);
        }

        public static string FormatSlot(int slot)
        {
            return "Slot " + slot.ToString(CultureInfo.InvariantCulture);
        }

        /// <summary>Honest block for a provider that streams only heartbeats: stage label and last-beat age.</summary>
        public static string FormatHeartbeatBlock(WorkerCardSnapshot card)
        {
            if (card == null) throw new ArgumentNullException(nameof(card));
            var sb = new StringBuilder();
            sb.Append(ObservatoryThemeAdapter.BadgeHeartbeat).Append(" Heartbeat only");
            if (!string.IsNullOrEmpty(card.StreamReason)) sb.Append(": ").Append(card.StreamReason);
            sb.Append('\n').Append("Stage: ").Append(string.IsNullOrEmpty(card.PhasePill) ? "unknown" : card.PhasePill);
            sb.Append('\n').Append(FormatAge("Last beat", card.LastActivityAge));
            return sb.ToString();
        }
    }

    /// <summary>One stop request a card raises; the host turns it into the STOP marker through the portfolio data service.</summary>
    public sealed class WorkerStopRequest
    {
        public const string LevelDrain = "drain";
        public const string LevelPass = "pass";
        public const string LevelHalt = "halt";

        public WorkerStopRequest(int slot, string level)
        {
            Slot = slot;
            Level = level;
        }

        public int Slot { get; }
        public string Level { get; }
        public string TargetKind => "worker";
        public string Target => Slot.ToString(CultureInfo.InvariantCulture);
        /// <summary>Marker name the stop writes, for example STOP-worker__3.</summary>
        public string Marker => "STOP-worker__" + Target;
        public bool RequiresConfirmation => string.Equals(Level, LevelHalt, StringComparison.Ordinal);
    }

    public interface IWorkerStopSink
    {
        void RequestStop(WorkerStopRequest request);
    }

    public static class WorkerCardActions
    {
        public static bool ShowsActions(ObservatoryAlertLevel level)
        {
            return level == ObservatoryAlertLevel.QuietWarning || level == ObservatoryAlertLevel.ThrashDanger;
        }

        /// <summary>Finish the current ticket, then take no new one.</summary>
        public static WorkerStopRequest Stop(int slot)
        {
            return new WorkerStopRequest(slot, WorkerStopRequest.LevelDrain);
        }

        public static WorkerStopRequest StopAfterPass(int slot)
        {
            return new WorkerStopRequest(slot, WorkerStopRequest.LevelPass);
        }

        public static WorkerStopRequest Halt(int slot)
        {
            return new WorkerStopRequest(slot, WorkerStopRequest.LevelHalt);
        }

        /// <summary>Send the request to the sink; a halt goes out only when the confirmation callback answers yes.</summary>
        public static bool Dispatch(IWorkerStopSink? sink, WorkerStopRequest request, Func<WorkerStopRequest, bool>? confirm)
        {
            if (sink == null) throw new ArgumentNullException(nameof(sink));
            if (request == null) throw new ArgumentNullException(nameof(request));
            if (request.RequiresConfirmation && (confirm == null || !confirm(request))) return false;
            sink.RequestStop(request);
            return true;
        }
    }
}
