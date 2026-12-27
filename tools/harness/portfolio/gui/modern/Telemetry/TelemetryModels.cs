#nullable enable
// CANONR-1054 (child 1/5 of CANONR-0942): pure-.NET read-only telemetry DTOs, time windows,
// complexity band bucketing, outcome classification, and comparison verdict models.
// Zero WPF, zero UiKit, zero WinForms, zero network calls, zero color literals.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text.RegularExpressions;
using PQShell.Modern.Surfaces;

namespace PQShell.Modern.Telemetry
{
    public enum TelemetryTimeWindow
    {
        Last24Hours = 0,
        Last7Days = 1,
        Last30Days = 2,
        AllTime = 3
    }

    public enum TelemetryCompareDimension
    {
        Canon = 0,
        Plugin = 1,
        Agent = 2,
        Model = 3,
        ComplexityBand = 4,
        Repo = 5
    }

    public enum TelemetryCompareVerdict
    {
        NoEvidence = 0,
        Better = 1,
        Worse = 2
    }

    public sealed class TelemetryFilter
    {
        public static readonly TelemetryFilter Default = new TelemetryFilter();

        public TelemetryTimeWindow Window { get; init; } = TelemetryTimeWindow.Last7Days;
        public string? RepoKey { get; init; }
        public string? ProviderKey { get; init; }

        public bool HasRepoFilter => !string.IsNullOrWhiteSpace(RepoKey);
        public bool HasProviderFilter => !string.IsNullOrWhiteSpace(ProviderKey);

        public static string ToWindowToken(TelemetryTimeWindow window)
        {
            return window switch
            {
                TelemetryTimeWindow.Last24Hours => "24h",
                TelemetryTimeWindow.Last7Days => "7d",
                TelemetryTimeWindow.Last30Days => "30d",
                TelemetryTimeWindow.AllTime => "all",
                _ => "7d"
            };
        }

        public static TelemetryTimeWindow ParseWindowToken(string? token)
        {
            return (token ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "24h" or "1d" or "last24hours" => TelemetryTimeWindow.Last24Hours,
                "30d" or "last30days" => TelemetryTimeWindow.Last30Days,
                "all" or "alltime" => TelemetryTimeWindow.AllTime,
                _ => TelemetryTimeWindow.Last7Days
            };
        }

        public static int? GetWindowDays(TelemetryTimeWindow window)
        {
            return window switch
            {
                TelemetryTimeWindow.Last24Hours => 1,
                TelemetryTimeWindow.Last7Days => 7,
                TelemetryTimeWindow.Last30Days => 30,
                TelemetryTimeWindow.AllTime => null,
                _ => 7
            };
        }

        public static string GetWindowLabel(TelemetryTimeWindow window)
        {
            return window switch
            {
                TelemetryTimeWindow.Last24Hours => "Last 24 Hours",
                TelemetryTimeWindow.Last7Days => "Last 7 Days",
                TelemetryTimeWindow.Last30Days => "Last 30 Days",
                TelemetryTimeWindow.AllTime => "All Time",
                _ => "Last 7 Days"
            };
        }
    }

    public sealed class TelemetryUsageTokens
    {
        public long Input { get; init; }
        public long Output { get; init; }
        public long CacheRead { get; init; }
        public long CacheWrite { get; init; }
        public bool Complete { get; init; }
        public string Model { get; init; } = string.Empty;

        public long TotalTokens => Input + Output + CacheRead + CacheWrite;
    }

    public static class TelemetryComplexity
    {
        public const string BandLow = "0-35";
        public const string BandMid = "36-50";
        public const string BandHigh = "51-70";
        public const string BandVeryHigh = "71-100";
        public const string BandUnknown = "Unknown";

        private static readonly Regex NumericGradePattern = new Regex(
            @"^(?<n>[0-9]{1,3})(?:\s+pinned)?(?:\s+-(?:\s.*)?)?$",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex LightWordPattern = new Regex(
            @"^(?:light|\u043B\u0451\u0433\u043A\u0438\u0439|\u043B\u0435\u0433\u043A\u0438\u0439)\b",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex MediumWordPattern = new Regex(
            @"^(?:medium|\u0441\u0440\u0435\u0434\u043D\u0438\u0439)\b",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex HardWordPattern = new Regex(
            @"^(?:hard|heavy|\u0441\u043B\u043E\u0436\u043D\u044B\u0439)\b",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        public static int? ParseGrade(string? raw)
        {
            if (string.IsNullOrWhiteSpace(raw))
            {
                return null;
            }

            string trimmed = raw.Trim();
            Match match = NumericGradePattern.Match(trimmed);
            if (match.Success && int.TryParse(match.Groups["n"].Value, NumberStyles.None, CultureInfo.InvariantCulture, out int grade))
            {
                return grade <= 100 ? grade : null;
            }

            if (LightWordPattern.IsMatch(trimmed))
            {
                return 15;
            }

            if (MediumWordPattern.IsMatch(trimmed))
            {
                return 50;
            }

            if (HardWordPattern.IsMatch(trimmed))
            {
                return 80;
            }

            return null;
        }

        public static string GetBand(int? grade)
        {
            if (!grade.HasValue || grade.Value < 0 || grade.Value > 100)
            {
                return BandUnknown;
            }

            if (grade.Value <= 35)
            {
                return BandLow;
            }

            if (grade.Value <= 50)
            {
                return BandMid;
            }

            if (grade.Value <= 70)
            {
                return BandHigh;
            }

            return BandVeryHigh;
        }
    }

    public static class TelemetryOutcomeClassifier
    {
        public static bool IsNeutral(string? outcome, string? passKind = null)
        {
            if (string.Equals(passKind, "cross-audit", StringComparison.Ordinal))
            {
                return true;
            }

            return string.Equals(outcome, "self-yield", StringComparison.Ordinal) ||
                   string.Equals(outcome, "drift-requeue", StringComparison.Ordinal) ||
                   string.Equals(outcome, "cross-audit-pass", StringComparison.Ordinal) ||
                   string.Equals(outcome, "cross-audit-bounce", StringComparison.Ordinal);
        }

        public static bool IsOk(string? outcome)
        {
            return string.Equals(outcome, "ok", StringComparison.Ordinal);
        }

        public static bool IsLimitHit(string? outcome)
        {
            return string.Equals(outcome, "limit-hit", StringComparison.Ordinal);
        }

        public static bool IsStalledOrNoProgress(string? outcome)
        {
            return string.Equals(outcome, "no-progress", StringComparison.Ordinal) ||
                   string.Equals(outcome, "no-progress-or-claim-lost", StringComparison.Ordinal) ||
                   string.Equals(outcome, "idle-stall", StringComparison.Ordinal) ||
                   string.Equals(outcome, "ceiling-hit", StringComparison.Ordinal);
        }

        public static bool IsFailed(string? outcome)
        {
            return string.Equals(outcome, "child-failed", StringComparison.Ordinal) ||
                   string.Equals(outcome, "launch-failed", StringComparison.Ordinal) ||
                   string.Equals(outcome, "provider-error", StringComparison.Ordinal) ||
                   string.Equals(outcome, "timeout", StringComparison.Ordinal) ||
                   string.Equals(outcome, "killed", StringComparison.Ordinal) ||
                   string.Equals(outcome, "halted", StringComparison.Ordinal) ||
                   string.Equals(outcome, "orphaned", StringComparison.Ordinal) ||
                   string.Equals(outcome, "claim-lost", StringComparison.Ordinal) ||
                   string.Equals(outcome, "claim-lost-before-launch", StringComparison.Ordinal) ||
                   string.Equals(outcome, "error", StringComparison.Ordinal);
        }
    }

    public sealed class TelemetryRunRecord
    {
        public string Run { get; init; } = string.Empty;
        public string Pass { get; init; } = string.Empty;
        public DateTimeOffset FinishedAt { get; init; }
        public bool HasFinishedAt { get; init; }
        public string FinishedAtRaw { get; init; } = string.Empty;
        public string Repo { get; init; } = string.Empty;
        public string Id { get; init; } = string.Empty;
        public string Agent { get; init; } = string.Empty;
        public string Model { get; init; } = string.Empty;
        public string ComplexityRaw { get; init; } = string.Empty;
        public int? ComplexityGrade { get; init; }
        public string ComplexityBand => TelemetryComplexity.GetBand(ComplexityGrade);
        public string StatusBefore { get; init; } = string.Empty;
        public string StatusAfter { get; init; } = string.Empty;
        public bool Moved { get; init; }
        public bool Progressed { get; init; }
        public string Outcome { get; init; } = string.Empty;
        public string PassKind { get; init; } = string.Empty;
        public int ExitCode { get; init; } = -1;
        public double Seconds { get; init; }
        public double Minutes { get; init; }
        public string Canon { get; init; } = string.Empty;
        public string Plugin { get; init; } = string.Empty;
        public string RegistryHash { get; init; } = string.Empty;
        public string ProfileHash { get; init; } = string.Empty;
        public TelemetryUsageTokens? Usage { get; init; }
        public long InputTokens => Usage?.Input ?? 0;
        public long OutputTokens => Usage?.Output ?? 0;
        public long CacheReadTokens => Usage?.CacheRead ?? 0;
        public long CacheWriteTokens => Usage?.CacheWrite ?? 0;
        public double? CostUsd { get; init; }
        public bool HasUsage => Usage != null;
        public bool HasPrice =>
            HasUsage &&
            CostUsd.HasValue &&
            !double.IsNaN(CostUsd.Value) &&
            !double.IsInfinity(CostUsd.Value) &&
            CostUsd.Value >= 0.0;
        public bool IsNeutralOutcome => TelemetryOutcomeClassifier.IsNeutral(Outcome, PassKind);
        public string EffectiveModel =>
            !string.IsNullOrWhiteSpace(Model) ? Model : (Usage?.Model ?? string.Empty);
    }

    public sealed class TelemetryDailyBucket
    {
        public DateOnly Date { get; init; }
        public string DateIso => Date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        public int TotalPasses { get; init; }
        public int OkPasses { get; init; }
        public int MovedPasses { get; init; }
        public int StalledPasses { get; init; }
        public int LimitHitPasses { get; init; }
        public int FailedPasses { get; init; }
        public int NeutralPasses { get; init; }
        public double? AverageDurationMinutes { get; init; }
        public double? DurationP50Minutes { get; init; }
        public double? DurationP90Minutes { get; init; }
        public double PricedCostUsd { get; init; }
        public int PricedPasses { get; init; }
        public int UnknownCostPasses { get; init; }
    }

    public sealed class TelemetryProviderCostSummary
    {
        public const string ListPriceDisclaimer = "List-price estimate";

        public string Agent { get; init; } = string.Empty;
        public string Model { get; init; } = string.Empty;
        public string RouteLabel => string.Concat(Agent, " | ", Model);
        public int Passes { get; init; }
        public int PricedPasses { get; init; }
        public int UnknownCostPasses { get; init; }
        public double TotalCostUsd { get; init; }
        public string CostDisclaimer { get; init; } = ListPriceDisclaimer;
        public long TotalInputTokens { get; init; }
        public long TotalOutputTokens { get; init; }
        public long TotalCacheReadTokens { get; init; }
        public long TotalCacheWriteTokens { get; init; }
    }

    public sealed class TelemetryTrendsSnapshot
    {
        public TelemetryFilter Filter { get; init; } = TelemetryFilter.Default;
        public DateTimeOffset EvaluatedAt { get; init; }
        public DateTimeOffset? WindowSince { get; init; }
        public int TotalPasses { get; init; }
        public int JudgedPasses { get; init; }
        public int OkPasses { get; init; }
        public int MovedPasses { get; init; }
        public int StalledPasses { get; init; }
        public int LimitHitPasses { get; init; }
        public int FailedPasses { get; init; }
        public int NeutralPasses { get; init; }
        public double? OkSharePct { get; init; }
        public double? MovedSharePct { get; init; }
        public double? AverageDurationMinutes { get; init; }
        public double? DurationP50Minutes { get; init; }
        public double? DurationP90Minutes { get; init; }
        public double TotalEstimatedCostUsd { get; init; }
        public int PricedPasses { get; init; }
        public int UnknownCostPasses { get; init; }
        public string CostDisclaimer { get; init; } = TelemetryProviderCostSummary.ListPriceDisclaimer;
        public IReadOnlyList<TelemetryDailyBucket> DailyBuckets { get; init; } = Array.Empty<TelemetryDailyBucket>();
        public IReadOnlyList<TelemetryProviderCostSummary> ProviderCosts { get; init; } = Array.Empty<TelemetryProviderCostSummary>();
        public IReadOnlyList<string> AvailableRepos { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> AvailableProviders { get; init; } = Array.Empty<string>();
        public IReadOnlyList<TelemetrySeries> DailyPassSeries { get; init; } = Array.Empty<TelemetrySeries>();
        public IReadOnlyList<TelemetrySeries> DailyDurationSeries { get; init; } = Array.Empty<TelemetrySeries>();
        public IReadOnlyList<TelemetrySeries> ProviderCostSeries { get; init; } = Array.Empty<TelemetrySeries>();
    }

    public sealed class TelemetryCompareGroup
    {
        public string Value { get; init; } = string.Empty;
        public int SampleCount { get; init; }
        public int JudgedCount { get; init; }
        public int OkCount { get; init; }
        public int MovedCount { get; init; }
        public double? OkSharePct { get; init; }
        public double? MovedSharePct { get; init; }
        public double? MinutesP50 { get; init; }
        public double EstimatedCostUsd { get; init; }
        public int PricedPasses { get; init; }
        public int UnknownCostPasses { get; init; }
        public bool HasSufficientSample { get; init; }

        public string EvidenceBadge
        {
            get
            {
                if (!HasSufficientSample)
                {
                    return "No evidence (n < 5)";
                }

                if (JudgedCount == 0)
                {
                    return "No judged passes";
                }

                return "Sufficient";
            }
        }
    }

    public sealed class TelemetryCompareResult
    {
        public TelemetryCompareDimension Dimension { get; init; }
        public TelemetryFilter Filter { get; init; } = TelemetryFilter.Default;
        public DateTimeOffset EvaluatedAt { get; init; }
        public int MinSample { get; init; } = 5;
        public IReadOnlyList<TelemetryCompareGroup> Groups { get; init; } = Array.Empty<TelemetryCompareGroup>();
        public string? FromValue { get; init; }
        public string? ToValue { get; init; }
        public double? OkShareDeltaPct { get; init; }
        public TelemetryCompareVerdict Verdict { get; init; } = TelemetryCompareVerdict.NoEvidence;
        public string VerdictLabel { get; init; } = "No evidence";
    }
}
