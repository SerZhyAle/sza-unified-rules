#nullable enable
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;

namespace PQShell.Modern.Workbench
{
    public enum TicketTimelineOrder
    {
        OldestFirst = 0,
        NewestFirst = 1
    }

    /// <summary>One recorded robot pass for a ticket, mapped from a <c>runs.jsonl</c> line.</summary>
    public sealed class TicketPassTimelineEntry
    {
        public DateTimeOffset? Timestamp { get; set; }
        public string TimestampText { get; set; } = string.Empty;
        public string PassId { get; set; } = string.Empty;
        public string Provider { get; set; } = string.Empty;
        public string Model { get; set; } = string.Empty;
        public string StatusBefore { get; set; } = string.Empty;
        public string StatusAfter { get; set; } = string.Empty;
        public string Outcome { get; set; } = string.Empty;
        public double DurationSeconds { get; set; }
        public double? CostUsd { get; set; }
        public int ExitCode { get; set; } = -1;
        public string Note { get; set; } = string.Empty;

        /// <summary>The pass ended in an error-class outcome or a non-zero exit code.</summary>
        public bool Failed { get; set; }

        /// <summary>The pass moved the ticket forward: the status changed and the pass did not fail.</summary>
        public bool Advanced { get; set; }

        public string StatusMove =>
            string.IsNullOrEmpty(StatusBefore) && string.IsNullOrEmpty(StatusAfter)
                ? string.Empty
                : (string.IsNullOrEmpty(StatusBefore) ? "?" : StatusBefore) + " -> " + (string.IsNullOrEmpty(StatusAfter) ? "?" : StatusAfter);
    }

    public sealed class TicketTimelineSummary
    {
        public const string ThrashBadge = "[THRASH]";
        public const string RepeatFailBadge = "[REPEAT FAIL]";
        public const int WarningStreak = 2;

        public int TotalPasses { get; set; }
        public double TotalDurationSeconds { get; set; }
        public double TotalCostUsd { get; set; }

        /// <summary>Passes that carried a recorded cost; a smaller number than <see cref="TotalPasses"/> means the total is an estimate.</summary>
        public int CostedPasses { get; set; }

        /// <summary>Consecutive newest passes that did not advance the ticket (changed nothing, or failed).</summary>
        public int NonAdvancingStreak { get; set; }

        /// <summary>Of those, how many ended as failures.</summary>
        public int FailedInStreak { get; set; }

        public TicketTimelineOrder Order { get; set; } = TicketTimelineOrder.NewestFirst;

        /// <summary>Empty, <see cref="ThrashBadge"/> or <see cref="RepeatFailBadge"/>; text, never color alone.</summary>
        public string WarningBadge { get; set; } = string.Empty;
        public string WarningText { get; set; } = string.Empty;
        public bool HasWarning => WarningBadge.Length > 0;

        /// <summary>Entries in the requested <see cref="Order"/>.</summary>
        public IReadOnlyList<TicketPassTimelineEntry> Entries { get; set; } = Array.Empty<TicketPassTimelineEntry>();
    }

    /// <summary>
    /// Reads the passes recorded for one ticket from the portfolio ledger (<c>runs.jsonl</c>, rotated
    /// <c>runs-*.jsonl</c> and optional <c>runs/*.jsonl</c>) with non-locking shared reads. Matches by repo key and by the
    /// ticket id or any former id; a malformed or half-written line is skipped.
    /// </summary>
    public sealed class TicketTimelineService
    {
        private readonly string _portfolioRoot;

        public TicketTimelineService(string portfolioRoot)
        {
            _portfolioRoot = portfolioRoot ?? string.Empty;
        }

        public TicketTimelineSummary Load(
            string repoKey,
            string ticketId,
            IEnumerable<string>? formerIds = null,
            TicketTimelineOrder order = TicketTimelineOrder.NewestFirst)
        {
            return Summarize(ReadEntries(repoKey, ticketId, formerIds), order);
        }

        /// <summary>Returns the matching passes oldest first.</summary>
        public IReadOnlyList<TicketPassTimelineEntry> ReadEntries(string repoKey, string ticketId, IEnumerable<string>? formerIds = null)
        {
            var ids = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            AddId(ids, ticketId);
            if (formerIds != null)
            {
                foreach (string former in formerIds) AddId(ids, former);
            }
            string repo = (repoKey ?? string.Empty).Trim();
            var found = new List<(TicketPassTimelineEntry Entry, int Order)>();
            var seenPasses = new HashSet<string>(StringComparer.Ordinal);
            int sequence = 0;

            foreach (string file in EnumerateLedgerFiles())
            {
                string text;
                try { text = ReadSharedText(file); }
                catch { continue; }

                foreach (string raw in text.Split('\n'))
                {
                    string line = raw.Trim();
                    if (line.Length == 0) continue;
                    try
                    {
                        using JsonDocument doc = JsonDocument.Parse(line);
                        JsonElement el = doc.RootElement;
                        if (el.ValueKind != JsonValueKind.Object) continue;
                        if (!string.Equals(GetString(el, "repo"), repo, StringComparison.OrdinalIgnoreCase)) continue;
                        if (!ids.Contains(GetString(el, "id"))) continue;
                        TicketPassTimelineEntry entry = MapEntry(el);
                        if (entry.PassId.Length > 0 && !seenPasses.Add(entry.PassId)) continue;
                        found.Add((entry, sequence++));
                    }
                    catch
                    {
                        // A half-written or malformed JSONL line never breaks the timeline.
                    }
                }
            }

            found.Sort((a, b) =>
            {
                if (a.Entry.Timestamp.HasValue && b.Entry.Timestamp.HasValue)
                {
                    int cmp = a.Entry.Timestamp.Value.CompareTo(b.Entry.Timestamp.Value);
                    if (cmp != 0) return cmp;
                }
                return a.Order.CompareTo(b.Order);
            });

            var result = new List<TicketPassTimelineEntry>(found.Count);
            foreach (var item in found) result.Add(item.Entry);
            return result;
        }

        /// <summary>Totals and the thrash cue for passes given oldest first.</summary>
        public static TicketTimelineSummary Summarize(IReadOnlyList<TicketPassTimelineEntry> chronological, TicketTimelineOrder order)
        {
            var summary = new TicketTimelineSummary { Order = order, TotalPasses = chronological.Count };
            foreach (TicketPassTimelineEntry e in chronological)
            {
                summary.TotalDurationSeconds += Math.Max(0, e.DurationSeconds);
                if (e.CostUsd.HasValue)
                {
                    summary.TotalCostUsd += e.CostUsd.Value;
                    summary.CostedPasses++;
                }
            }

            int streak = 0, failed = 0;
            for (int i = chronological.Count - 1; i >= 0; i--)
            {
                if (chronological[i].Advanced) break;
                streak++;
                if (chronological[i].Failed) failed++;
            }
            summary.NonAdvancingStreak = streak;
            summary.FailedInStreak = failed;

            if (streak >= TicketTimelineSummary.WarningStreak)
            {
                if (failed == streak)
                {
                    summary.WarningBadge = TicketTimelineSummary.RepeatFailBadge;
                    summary.WarningText = TicketTimelineSummary.RepeatFailBadge + " The last " + streak + " passes failed.";
                }
                else
                {
                    summary.WarningBadge = TicketTimelineSummary.ThrashBadge;
                    summary.WarningText = TicketTimelineSummary.ThrashBadge + " The last " + streak + " passes did not advance this ticket.";
                }
            }

            var ordered = new List<TicketPassTimelineEntry>(chronological);
            if (order == TicketTimelineOrder.NewestFirst) ordered.Reverse();
            summary.Entries = ordered;
            return summary;
        }

        public static string FormatDuration(double seconds)
        {
            if (seconds < 0) seconds = 0;
            var span = TimeSpan.FromSeconds(Math.Round(seconds));
            if (span.TotalHours >= 1) return ((int)span.TotalHours).ToString(CultureInfo.InvariantCulture) + "h " + span.Minutes.ToString(CultureInfo.InvariantCulture) + "m";
            if (span.TotalMinutes >= 1) return span.Minutes.ToString(CultureInfo.InvariantCulture) + "m " + span.Seconds.ToString(CultureInfo.InvariantCulture) + "s";
            return span.Seconds.ToString(CultureInfo.InvariantCulture) + "s";
        }

        public static string FormatCost(double? costUsd)
        {
            return costUsd.HasValue ? "$" + costUsd.Value.ToString("0.00", CultureInfo.InvariantCulture) : "-";
        }

        private IEnumerable<string> EnumerateLedgerFiles()
        {
            var files = new List<string>();
            if (!Directory.Exists(_portfolioRoot)) return files;
            try
            {
                string[] rotated = PqFileEngineBridge.ListFiles(_portfolioRoot, "runs-*.jsonl");
                Array.Sort(rotated, StringComparer.OrdinalIgnoreCase);
                files.AddRange(rotated);
                string archiveDir = Path.Combine(_portfolioRoot, "runs");
                if (Directory.Exists(archiveDir))
                {
                    string[] archived = PqFileEngineBridge.ListFiles(archiveDir, "*.jsonl");
                    Array.Sort(archived, StringComparer.OrdinalIgnoreCase);
                    files.AddRange(archived);
                }
                string main = Path.Combine(_portfolioRoot, "runs.jsonl");
                if (File.Exists(main)) files.Add(main);
            }
            catch
            {
                // An unreadable folder yields what was already found.
            }
            return files;
        }

        private static TicketPassTimelineEntry MapEntry(JsonElement el)
        {
            string finishedAt = GetString(el, "finishedAt");
            DateTimeOffset? stamp = null;
            if (finishedAt.Length > 0
                && DateTimeOffset.TryParse(finishedAt, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out DateTimeOffset parsed))
            {
                stamp = parsed;
            }

            double? cost = null;
            if (el.TryGetProperty("costUsd", out JsonElement costEl)
                && costEl.ValueKind == JsonValueKind.Number
                && costEl.TryGetDouble(out double costVal)
                && costVal >= 0)
            {
                cost = costVal;
            }

            int exitCode = -1;
            if (el.TryGetProperty("exitCode", out JsonElement exitEl) && exitEl.ValueKind == JsonValueKind.Number && exitEl.TryGetInt32(out int exitVal))
            {
                exitCode = exitVal;
            }

            double seconds = 0;
            if (el.TryGetProperty("seconds", out JsonElement secEl) && secEl.ValueKind == JsonValueKind.Number) secEl.TryGetDouble(out seconds);

            string outcome = GetString(el, "outcome");
            string before = GetString(el, "statusBefore");
            string after = GetString(el, "statusAfter");
            bool failed = IsFailure(outcome, exitCode);
            bool changed = before.Length > 0 && after.Length > 0 && !string.Equals(before, after, StringComparison.OrdinalIgnoreCase);

            string note = string.Empty;
            foreach (string key in new[] { "error", "note", "reason", "message", "detail" })
            {
                note = GetString(el, key);
                if (note.Length > 0) break;
            }
            if (note.Length > 200) note = note.Substring(0, 200) + "..";

            return new TicketPassTimelineEntry
            {
                Timestamp = stamp,
                TimestampText = finishedAt,
                PassId = GetString(el, "pass"),
                Provider = GetString(el, "agent"),
                Model = GetString(el, "model"),
                StatusBefore = before,
                StatusAfter = after,
                Outcome = outcome,
                DurationSeconds = seconds,
                CostUsd = cost,
                ExitCode = exitCode,
                Note = note,
                Failed = failed,
                Advanced = changed && !failed
            };
        }

        private static bool IsFailure(string outcome, int exitCode)
        {
            string norm = outcome.Trim().ToLowerInvariant();
            switch (norm)
            {
                case "ok":
                case "moved":
                case "cross-audit-pass":
                case "self-yield":
                case "drift-requeue":
                case "cross-audit-bounce":
                case "ceiling-hit":
                case "limit-hit":
                case "idle-stall":
                case "drained":
                case "no-op":
                case "skipped":
                case "neutral":
                    return false;
                case "":
                    return exitCode > 0;
                default:
                    return true;
            }
        }

        private static void AddId(HashSet<string> ids, string? id)
        {
            if (!string.IsNullOrWhiteSpace(id)) ids.Add(id.Trim());
        }

        private static string GetString(JsonElement el, string name)
        {
            if (el.TryGetProperty(name, out JsonElement value) && value.ValueKind == JsonValueKind.String)
            {
                return (value.GetString() ?? string.Empty).Trim();
            }
            return string.Empty;
        }

        private static string ReadSharedText(string path)
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            return reader.ReadToEnd();
        }
    }
}
