#nullable enable
// CANONR-1009 (child 2/5 of CANONR-0936): deterministic, read-only advisory stall and thrash detector.
// Pure .NET - no WPF, no file or process access, no network, never auto-stops workers or overrides stops.
using System;
using System.Collections.Generic;

namespace PQShell.Modern.Observatory
{
    public sealed class WorkerStallDetectorOptions
    {
        public const int DefaultQuietThresholdSeconds = 180;
        public const int DefaultThrashErrorCount = 3;
        public const int DefaultThrashWindowSeconds = 300;
        public const int DefaultRepeatedFailureThreshold = 2;

        public TimeSpan QuietThreshold { get; init; } = TimeSpan.FromSeconds(DefaultQuietThresholdSeconds);
        public int ThrashErrorCount { get; init; } = DefaultThrashErrorCount;
        public TimeSpan ThrashWindow { get; init; } = TimeSpan.FromSeconds(DefaultThrashWindowSeconds);
        public int RepeatedFailureThreshold { get; init; } = DefaultRepeatedFailureThreshold;

        public WorkerStallDetectorOptions Normalized()
        {
            return new WorkerStallDetectorOptions
            {
                QuietThreshold = QuietThreshold > TimeSpan.Zero
                    ? QuietThreshold
                    : TimeSpan.FromSeconds(DefaultQuietThresholdSeconds),
                ThrashErrorCount = ThrashErrorCount >= 2
                    ? ThrashErrorCount
                    : DefaultThrashErrorCount,
                ThrashWindow = ThrashWindow >= TimeSpan.FromSeconds(10)
                    ? ThrashWindow
                    : TimeSpan.FromSeconds(DefaultThrashWindowSeconds),
                RepeatedFailureThreshold = RepeatedFailureThreshold >= 2
                    ? RepeatedFailureThreshold
                    : DefaultRepeatedFailureThreshold,
            };
        }
    }

    public sealed class WorkerStallAssessment
    {
        public ObservatoryAlertLevel Level { get; init; }
        public string Reason { get; init; } = "";
        public TimeSpan? LastActivityAge { get; init; }
        public string LastActivityAgeText { get; init; } = "";
        public int RecentErrorCount { get; init; }
        public int RepeatedFailureCount { get; init; }
        public string RepeatedFailureTarget { get; init; } = "";
        /// <summary>Strictly advisory heuristic: never triggers automated worker stops.</summary>
        public bool IsAdvisoryOnly => true;
    }

    /// <summary>
    /// Evaluates active worker freshness and error patterns using an injectable clock.
    /// Emits <see cref="ObservatoryAlertLevel.QuietWarning"/> when silent past the quiet threshold
    /// and <see cref="ObservatoryAlertLevel.ThrashDanger"/> on error bursts or unrecovered failing loops.
    /// </summary>
    public sealed class WorkerStallDetector
    {
        private readonly object gate = new object();
        private readonly Func<DateTimeOffset> clock;
        private WorkerStallDetectorOptions options;

        public WorkerStallDetector(WorkerStallDetectorOptions? options = null, Func<DateTimeOffset>? clock = null)
        {
            this.options = (options ?? new WorkerStallDetectorOptions()).Normalized();
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);
        }

        public WorkerStallDetectorOptions Options
        {
            get { lock (gate) return options; }
        }

        public void SetQuietThreshold(TimeSpan threshold)
        {
            TimeSpan clamped = threshold > TimeSpan.Zero
                ? threshold
                : TimeSpan.FromSeconds(WorkerStallDetectorOptions.DefaultQuietThresholdSeconds);
            lock (gate)
            {
                options = new WorkerStallDetectorOptions
                {
                    QuietThreshold = clamped,
                    ThrashErrorCount = options.ThrashErrorCount,
                    ThrashWindow = options.ThrashWindow,
                    RepeatedFailureThreshold = options.RepeatedFailureThreshold,
                };
            }
        }

        public static string FormatAge(TimeSpan? age)
        {
            if (!age.HasValue) return "unknown";
            TimeSpan t = age.Value < TimeSpan.Zero ? TimeSpan.Zero : age.Value;
            if (t.TotalSeconds < 60) return $"{(int)t.TotalSeconds}s";
            if (t.TotalHours < 1) return $"{(int)t.TotalMinutes}m {t.Seconds:00}s";
            return $"{(int)t.TotalHours}h {t.Minutes:00}m {t.Seconds:00}s";
        }

        public WorkerStallAssessment Evaluate(
            bool isAlive,
            DateTime? lastActivityUtc,
            IReadOnlyList<WorkerActivityEntry>? recentEntries)
        {
            WorkerStallDetectorOptions opts = Options;
            DateTime nowUtc = clock().ToUniversalTime().UtcDateTime;
            TimeSpan? age = null;
            if (lastActivityUtc.HasValue)
            {
                TimeSpan raw = nowUtc - ToUtc(lastActivityUtc.Value);
                age = raw < TimeSpan.Zero ? TimeSpan.Zero : raw;
            }
            string ageText = FormatAge(age);

            if (!isAlive)
            {
                return new WorkerStallAssessment
                {
                    Level = ObservatoryAlertLevel.Normal,
                    Reason = "",
                    LastActivityAge = age,
                    LastActivityAgeText = ageText,
                };
            }

            int recentErrors = 0;
            string streakKey = "";
            string streakTarget = "";
            string streakLabel = "";
            int streakCount = 0;

            if (recentEntries != null)
            {
                for (int i = 0; i < recentEntries.Count; i++)
                {
                    WorkerActivityEntry? e = recentEntries[i];
                    if (e == null) continue;

                    if (!e.IsError)
                    {
                        if (e.Kind == WorkerActivityKind.FileEdit)
                        {
                            streakKey = "";
                            streakTarget = "";
                            streakLabel = "";
                            streakCount = 0;
                        }
                        else if (e.Kind == WorkerActivityKind.TestOutcome)
                        {
                            recentErrors = 0;
                            if (streakCount > 0)
                            {
                                string t = (e.Target ?? "").Trim();
                                if (t.Length == 0 || string.Equals(t, streakTarget, StringComparison.OrdinalIgnoreCase))
                                {
                                    streakKey = "";
                                    streakTarget = "";
                                    streakLabel = "";
                                    streakCount = 0;
                                }
                            }
                        }
                        continue;
                    }

                    TimeSpan entryAge = nowUtc - ToUtc(e.TimestampUtc);
                    if (entryAge < TimeSpan.Zero) entryAge = TimeSpan.Zero;
                    if (entryAge <= opts.ThrashWindow) recentErrors++;

                    string tool = (e.ToolName ?? "").Trim();
                    string target = (e.Target ?? "").Trim();
                    string summary = (e.Summary ?? "").Trim();
                    string key = target.Length > 0 ? tool + "|" + target : tool + "|" + summary;
                    string label = target.Length > 0 ? (tool.Length > 0 ? tool + " " + target : target) : summary;

                    if (string.Equals(key, streakKey, StringComparison.OrdinalIgnoreCase))
                    {
                        streakCount++;
                        streakLabel = label;
                    }
                    else
                    {
                        streakKey = key;
                        streakTarget = target;
                        streakLabel = label;
                        streakCount = 1;
                    }
                }
            }

            bool isQuiet = age.HasValue && age.Value > opts.QuietThreshold;

            if (recentErrors >= opts.ThrashErrorCount)
            {
                string reason = $"Repeated tool errors ({recentErrors} in {FormatAge(opts.ThrashWindow)})"
                    + (isQuiet ? $" - quiet for {ageText}" : "");
                return new WorkerStallAssessment
                {
                    Level = ObservatoryAlertLevel.ThrashDanger,
                    Reason = reason,
                    LastActivityAge = age,
                    LastActivityAgeText = ageText,
                    RecentErrorCount = recentErrors,
                    RepeatedFailureCount = streakCount,
                    RepeatedFailureTarget = streakLabel,
                };
            }

            if (streakCount >= opts.RepeatedFailureThreshold)
            {
                string shortTarget = StructuredTranscriptParser.OneLine(streakLabel, 80);
                string reason = $"Repeated failing loop ({streakCount}x): {shortTarget}"
                    + (isQuiet ? $" - quiet for {ageText}" : "");
                return new WorkerStallAssessment
                {
                    Level = ObservatoryAlertLevel.ThrashDanger,
                    Reason = reason,
                    LastActivityAge = age,
                    LastActivityAgeText = ageText,
                    RecentErrorCount = recentErrors,
                    RepeatedFailureCount = streakCount,
                    RepeatedFailureTarget = streakLabel,
                };
            }

            if (isQuiet)
            {
                return new WorkerStallAssessment
                {
                    Level = ObservatoryAlertLevel.QuietWarning,
                    Reason = $"No activity for {ageText} (threshold {FormatAge(opts.QuietThreshold)})",
                    LastActivityAge = age,
                    LastActivityAgeText = ageText,
                    RecentErrorCount = recentErrors,
                    RepeatedFailureCount = streakCount,
                    RepeatedFailureTarget = streakLabel,
                };
            }

            return new WorkerStallAssessment
            {
                Level = ObservatoryAlertLevel.Normal,
                Reason = "",
                LastActivityAge = age,
                LastActivityAgeText = ageText,
                RecentErrorCount = recentErrors,
                RepeatedFailureCount = streakCount,
                RepeatedFailureTarget = streakLabel,
            };
        }

        private static DateTime ToUtc(DateTime dt)
        {
            if (dt.Kind == DateTimeKind.Utc) return dt;
            if (dt.Kind == DateTimeKind.Local) return dt.ToUniversalTime();
            return DateTime.SpecifyKind(dt, DateTimeKind.Utc);
        }
    }
}
