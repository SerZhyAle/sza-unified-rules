#nullable enable
// CANONR-1037 (child 1/5 of CANONR-0939): pure-.NET read-only DTOs and shared I/O helpers
// for the PQShell Portfolio Health Hub (nightly runs, Daily Watch, and outreach feeds).
// Zero WPF, zero network/sockets, zero process launches, zero file writes.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Health
{
    public enum NightlyRunState
    {
        Green,
        Red,
        Stale,
        Running,
        StuckRunning,
        OldTree,
        NeverRan,
        Unreadable,
    }

    public enum HealthAlertCategory
    {
        ReadyToPublish,
        StuckReviews,
        StoreCrashesAnrs,
        UnrepliedUserReviews,
        ForumsDueForUpdate,
        CommunityMentions,
    }

    public enum HealthAlertSeverity
    {
        Critical,
        Warning,
        Info,
    }

    public enum UnreadableSourceStatus
    {
        Partial,
        Failed,
        NotRun,
        Unavailable,
        AccessRestricted,
        Overdue,
        Missing,
        Unreadable,
    }

    /// <summary>One watched project row derived from nightly.json (reporter rows or watch result files).</summary>
    public sealed class NightlyProjectRow
    {
        public string RepoKey { get; init; } = string.Empty;
        public string RepoPath { get; init; } = string.Empty;
        public NightlyRunState State { get; init; } = NightlyRunState.NeverRan;
        public bool IsFromReporterRow { get; init; }
        public bool IsStale { get; init; }
        public bool IsLastResultRed { get; init; }
        public bool IsAwaitingNextNightRun { get; init; }
        public DateTimeOffset? LastRunAt { get; init; }
        public DateTimeOffset? RedSince { get; init; }
        public TimeSpan? RedStreak { get; init; }
        public string TicketId { get; init; } = string.Empty;
        public IReadOnlyList<string> Failures { get; init; } = Array.Empty<string>();
        public string ResultFilePath { get; init; } = string.Empty;
        public string RelativeWatchPath { get; init; } = string.Empty;
        public string StatusSummary { get; init; } = string.Empty;
        public string Diagnostic { get; init; } = string.Empty;
    }

    /// <summary>A ticket linked from a Daily Watch finding in daily-watch-report.md.</summary>
    public sealed class HealthLinkedTicket
    {
        public string RepoKey { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string Status { get; init; } = string.Empty;
        public string Note { get; init; } = string.Empty;

        public string Pair =>
            string.IsNullOrEmpty(RepoKey) ? TicketId : string.Concat(RepoKey, ":", TicketId);
    }

    /// <summary>A single deduplicated alert card grouped into one of the six Daily Watch categories.</summary>
    public sealed class HealthAlertCard
    {
        public string DedupKey { get; init; } = string.Empty;
        public HealthAlertCategory Category { get; init; }
        public string RepoKey { get; init; } = string.Empty;
        public string ProductChannel { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string Detail { get; init; } = string.Empty;
        public string SourceUrl { get; init; } = string.Empty;
        public string ReplyDraft { get; init; } = string.Empty;
        public IReadOnlyList<HealthLinkedTicket> LinkedTickets { get; init; } = Array.Empty<HealthLinkedTicket>();
        public HealthAlertSeverity Severity { get; init; } = HealthAlertSeverity.Info;
        public DateOnly? FirstSeenDate { get; init; }
        public string FirstSeenIso { get; init; } = string.Empty;
        public int AgeDays { get; init; }
        public bool IsNewToday { get; init; }
        public string SourceFeed { get; init; } = string.Empty;

        /// <summary>True for alert categories counted in the primary actionable badge (Section 7.3).</summary>
        public bool IsActionableForPrimaryBadge =>
            Category == HealthAlertCategory.StoreCrashesAnrs ||
            Category == HealthAlertCategory.UnrepliedUserReviews;
    }

    /// <summary>An explicit warning for any source, console, watcher, or file that could not be read cleanly.</summary>
    public sealed class UnreadableSourceItem
    {
        public string SourceKey { get; init; } = string.Empty;
        public string SourceName { get; init; } = string.Empty;
        public UnreadableSourceStatus Status { get; init; } = UnreadableSourceStatus.Unreadable;
        public string Reason { get; init; } = string.Empty;
        public DateTimeOffset? LastReadAt { get; init; }
        public string Origin { get; init; } = string.Empty;
    }

    /// <summary>Freshness summary of the scheduled Daily Watch routine (overdue threshold matches lib/brief.ps1).</summary>
    public sealed class DailyWatchFreshness
    {
        public const double OverdueThresholdHours = 26.0;

        public bool HasRunRecord { get; init; }
        public bool HasStateSummary { get; init; }
        public DateTimeOffset? StartedAt { get; init; }
        public DateTimeOffset? FinishedAt { get; init; }
        public double? HoursSinceFinished { get; init; }
        public int WholeHoursSinceFinished { get; init; }
        public bool IsOverdue { get; init; }
        public bool IsMissingRecord { get; init; }
        public int ExitCode { get; init; }
        public int Attempts { get; init; }
        public string ReportPath { get; init; } = string.Empty;
        public string SummaryLine { get; init; } = string.Empty;
    }

    /// <summary>Result of reading nightly.json and any watched repo-relative result files.</summary>
    public sealed class NightlyStateSnapshot
    {
        public DateTimeOffset EvaluatedAt { get; init; }
        public string NightlyFilePath { get; init; } = string.Empty;
        public bool FileExists { get; init; }
        public bool IsUnreadable { get; init; }
        public string UnreadableReason { get; init; } = string.Empty;
        public IReadOnlyList<NightlyProjectRow> Rows { get; init; } = Array.Empty<NightlyProjectRow>();
        public IReadOnlyList<UnreadableSourceItem> Warnings { get; init; } = Array.Empty<UnreadableSourceItem>();
    }

    /// <summary>Result of reading canonical Daily Watch and outreach feeds.</summary>
    public sealed class DailyWatchFeedSnapshot
    {
        public static readonly IReadOnlyList<HealthAlertCategory> AllCategories = new[]
        {
            HealthAlertCategory.ReadyToPublish,
            HealthAlertCategory.StuckReviews,
            HealthAlertCategory.StoreCrashesAnrs,
            HealthAlertCategory.UnrepliedUserReviews,
            HealthAlertCategory.ForumsDueForUpdate,
            HealthAlertCategory.CommunityMentions,
        };

        public DateTimeOffset EvaluatedAt { get; init; }
        public DailyWatchFreshness Freshness { get; init; } = new DailyWatchFreshness();
        public IReadOnlyList<HealthAlertCard> Alerts { get; init; } = Array.Empty<HealthAlertCard>();
        public IReadOnlyDictionary<HealthAlertCategory, IReadOnlyList<HealthAlertCard>> AlertsByCategory { get; init; } =
            BuildCategoryMap(Array.Empty<HealthAlertCard>());
        public IReadOnlyList<UnreadableSourceItem> UnreadableSources { get; init; } = Array.Empty<UnreadableSourceItem>();
        public IReadOnlyList<string> LedgerBehind { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> RecentChanges { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> Limits { get; init; } = Array.Empty<string>();

        public static IReadOnlyDictionary<HealthAlertCategory, IReadOnlyList<HealthAlertCard>> BuildCategoryMap(
            IEnumerable<HealthAlertCard> alerts)
        {
            var buckets = new Dictionary<HealthAlertCategory, List<HealthAlertCard>>(AllCategories.Count);
            foreach (HealthAlertCategory category in AllCategories)
            {
                buckets[category] = new List<HealthAlertCard>();
            }

            if (alerts != null)
            {
                foreach (HealthAlertCard alert in alerts)
                {
                    if (alert != null && buckets.TryGetValue(alert.Category, out List<HealthAlertCard>? list))
                    {
                        list.Add(alert);
                    }
                }
            }

            var result = new Dictionary<HealthAlertCategory, IReadOnlyList<HealthAlertCard>>(AllCategories.Count);
            foreach (HealthAlertCategory category in AllCategories)
            {
                result[category] = buckets[category].ToArray();
            }

            return result;
        }
    }

    /// <summary>Combined read-only snapshot of nightly runs and Daily Watch alerts for one portfolio root.</summary>
    public sealed class HealthHubSnapshot
    {
        public DateTimeOffset CapturedAt { get; init; }
        public string PortfolioRoot { get; init; } = string.Empty;
        public NightlyStateSnapshot Nightly { get; init; } = new NightlyStateSnapshot();
        public DailyWatchFeedSnapshot DailyWatch { get; init; } = new DailyWatchFeedSnapshot();

        public IReadOnlyList<NightlyProjectRow> NightlyRows => Nightly.Rows;
        public IReadOnlyList<HealthAlertCard> Alerts => DailyWatch.Alerts;
        public IReadOnlyDictionary<HealthAlertCategory, IReadOnlyList<HealthAlertCard>> AlertsByCategory =>
            DailyWatch.AlertsByCategory;
        public DailyWatchFreshness Freshness => DailyWatch.Freshness;
        public IReadOnlyList<UnreadableSourceItem> UnreadableSources { get; init; } = Array.Empty<UnreadableSourceItem>();
        public bool HasUnreadableSources => UnreadableSources.Count > 0;

        public static HealthHubSnapshot Combine(
            string portfolioRoot,
            NightlyStateSnapshot nightly,
            DailyWatchFeedSnapshot dailyWatch,
            DateTimeOffset? capturedAt = null)
        {
            NightlyStateSnapshot safeNightly = nightly ?? new NightlyStateSnapshot();
            DailyWatchFeedSnapshot safeDaily = dailyWatch ?? new DailyWatchFeedSnapshot();
            var combinedWarnings = new List<UnreadableSourceItem>();
            var seenKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            foreach (UnreadableSourceItem item in safeDaily.UnreadableSources.Concat(safeNightly.Warnings))
            {
                if (item == null)
                {
                    continue;
                }

                string key = string.IsNullOrWhiteSpace(item.SourceKey)
                    ? string.Concat(item.Origin, "|", item.SourceName, "|", item.Reason)
                    : item.SourceKey;
                if (seenKeys.Add(key))
                {
                    combinedWarnings.Add(item);
                }
            }

            return new HealthHubSnapshot
            {
                CapturedAt = capturedAt ?? DateTimeOffset.Now,
                PortfolioRoot = portfolioRoot ?? string.Empty,
                Nightly = safeNightly,
                DailyWatch = safeDaily,
                UnreadableSources = combinedWarnings.ToArray(),
            };
        }
    }

    internal static class HealthFileIo
    {
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(false);
        private static readonly Regex UnixSecondsPattern = new Regex(@"^\d{9,11}$", RegexOptions.CultureInvariant | RegexOptions.Compiled);

        internal static string ReadAllTextShared(string path)
        {
            using (var stream = new FileStream(
                path,
                FileMode.Open,
                FileAccess.Read,
                FileShare.ReadWrite | FileShare.Delete))
            using (var reader = new StreamReader(stream, Utf8NoBom, detectEncodingFromByteOrderMarks: true))
            {
                return reader.ReadToEnd();
            }
        }

        internal static bool TryParseTimestamp(string? text, out DateTimeOffset result)
        {
            result = default;
            if (string.IsNullOrWhiteSpace(text))
            {
                return false;
            }

            string trimmed = text.Trim();
            if (UnixSecondsPattern.IsMatch(trimmed) && long.TryParse(trimmed, NumberStyles.None, CultureInfo.InvariantCulture, out long seconds))
            {
                try
                {
                    result = DateTimeOffset.FromUnixTimeSeconds(seconds);
                    return true;
                }
                catch (ArgumentOutOfRangeException)
                {
                    return false;
                }
            }

            return DateTimeOffset.TryParse(
                trimmed,
                CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeLocal,
                out result);
        }

        internal static bool TryParseDateOnly(string? text, out DateOnly result)
        {
            result = default;
            if (string.IsNullOrWhiteSpace(text))
            {
                return false;
            }

            string trimmed = text.Trim();
            if (DateOnly.TryParseExact(trimmed, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out result))
            {
                return true;
            }

            if (TryParseTimestamp(trimmed, out DateTimeOffset dto))
            {
                result = DateOnly.FromDateTime(dto.LocalDateTime);
                return true;
            }

            return false;
        }

        internal static string FormatLocalStamp(DateTimeOffset value)
        {
            return value.LocalDateTime.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
        }

        internal static string FormatIsoDate(DateOnly value)
        {
            return value.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        }

        internal static Dictionary<string, string> ReadRepoPathMap(string portfolioRoot)
        {
            var map = new Dictionary<string, string>(StringComparer.Ordinal);
            if (string.IsNullOrWhiteSpace(portfolioRoot))
            {
                return map;
            }

            string reposPath = Path.Combine(portfolioRoot, "repos.json");
            if (!File.Exists(reposPath))
            {
                return map;
            }

            try
            {
                string raw = ReadAllTextShared(reposPath);
                using (JsonDocument doc = JsonDocument.Parse(raw))
                {
                    if (doc.RootElement.ValueKind != JsonValueKind.Object)
                    {
                        return map;
                    }

                    if (!TryGetProperty(doc.RootElement, "repos", out JsonElement reposEl) ||
                        reposEl.ValueKind != JsonValueKind.Array)
                    {
                        return map;
                    }

                    foreach (JsonElement repo in reposEl.EnumerateArray())
                    {
                        if (repo.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string key = GetString(repo, "key");
                        string path = GetString(repo, "path");
                        if (!string.IsNullOrWhiteSpace(key) && !string.IsNullOrWhiteSpace(path))
                        {
                            map[key] = path;
                        }
                    }
                }
            }
            catch (IOException)
            {
                return map;
            }
            catch (UnauthorizedAccessException)
            {
                return map;
            }
            catch (JsonException)
            {
                return map;
            }

            return map;
        }

        internal static bool TryGetProperty(JsonElement obj, string name, out JsonElement value)
        {
            value = default;
            if (obj.ValueKind != JsonValueKind.Object)
            {
                return false;
            }

            if (obj.TryGetProperty(name, out value))
            {
                return true;
            }

            foreach (JsonProperty prop in obj.EnumerateObject())
            {
                if (string.Equals(prop.Name, name, StringComparison.OrdinalIgnoreCase))
                {
                    value = prop.Value;
                    return true;
                }
            }

            return false;
        }

        internal static string GetString(JsonElement obj, string name)
        {
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return string.Empty;
            }

            return value.ValueKind switch
            {
                JsonValueKind.String => value.GetString() ?? string.Empty,
                JsonValueKind.Number => value.GetRawText(),
                JsonValueKind.True => "true",
                JsonValueKind.False => "false",
                _ => string.Empty,
            };
        }

        internal static bool GetBool(JsonElement obj, string name, bool defaultValue = false)
        {
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return defaultValue;
            }

            return value.ValueKind switch
            {
                JsonValueKind.True => true,
                JsonValueKind.False => false,
                JsonValueKind.Number => value.TryGetInt64(out long num) ? num != 0 : defaultValue,
                JsonValueKind.String => bool.TryParse(value.GetString(), out bool parsed) ? parsed : defaultValue,
                _ => defaultValue,
            };
        }

        internal static int GetInt(JsonElement obj, string name, int defaultValue = 0)
        {
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return defaultValue;
            }

            if (value.ValueKind == JsonValueKind.Number && value.TryGetInt32(out int num))
            {
                return num;
            }

            if (value.ValueKind == JsonValueKind.Number && value.TryGetDouble(out double dbl))
            {
                return (int)Math.Truncate(dbl);
            }

            if (value.ValueKind == JsonValueKind.String &&
                int.TryParse(value.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out int parsed))
            {
                return parsed;
            }

            return defaultValue;
        }

        internal static IReadOnlyList<string> GetStringList(JsonElement obj, string name)
        {
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return Array.Empty<string>();
            }

            if (value.ValueKind == JsonValueKind.String)
            {
                string single = value.GetString() ?? string.Empty;
                return string.IsNullOrWhiteSpace(single) ? Array.Empty<string>() : new[] { single };
            }

            if (value.ValueKind != JsonValueKind.Array)
            {
                return Array.Empty<string>();
            }

            var list = new List<string>();
            foreach (JsonElement item in value.EnumerateArray())
            {
                string text = item.ValueKind switch
                {
                    JsonValueKind.String => item.GetString() ?? string.Empty,
                    JsonValueKind.Number => item.GetRawText(),
                    JsonValueKind.True => "true",
                    JsonValueKind.False => "false",
                    _ => string.Empty,
                };
                if (!string.IsNullOrWhiteSpace(text))
                {
                    list.Add(text);
                }
            }

            return list.Count == 0 ? Array.Empty<string>() : list.ToArray();
        }
    }
}
