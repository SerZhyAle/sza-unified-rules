#nullable enable
// CANONR-1054 (child 1/5 of CANONR-0942): injectable-clock O(n) single-pass telemetry
// trends/cost aggregator and Compare-PqRuns parity engine matching lib/analysis.ps1.
// Zero WPF, zero UiKit, zero WinForms, zero network calls, zero file I/O.
using System;
using System.Collections.Generic;
using System.Globalization;
using PQShell.Modern.Surfaces;

namespace PQShell.Modern.Telemetry
{
    public sealed class TelemetryAnalyticsEngine
    {
        public const int MinSample = 5;
        public const double CompareVerdictThresholdPct = 15.0;

        private readonly Func<DateTimeOffset> _clock;

        private sealed class DailyAccumulator
        {
            public DateOnly Date { get; init; }
            public int TotalPasses { get; set; }
            public int OkPasses { get; set; }
            public int MovedPasses { get; set; }
            public int StalledPasses { get; set; }
            public int LimitHitPasses { get; set; }
            public int FailedPasses { get; set; }
            public int NeutralPasses { get; set; }
            public double MinutesSum { get; set; }
            public List<double> MinutesList { get; } = new List<double>();
            public double PricedCostUsd { get; set; }
            public int PricedPasses { get; set; }
            public int UnknownCostPasses { get; set; }
        }

        private sealed class ProviderCostAccumulator
        {
            public string Agent { get; init; } = string.Empty;
            public string Model { get; init; } = string.Empty;
            public int Passes { get; set; }
            public int PricedPasses { get; set; }
            public int UnknownCostPasses { get; set; }
            public double TotalCostUsd { get; set; }
            public long TotalInputTokens { get; set; }
            public long TotalOutputTokens { get; set; }
            public long TotalCacheReadTokens { get; set; }
            public long TotalCacheWriteTokens { get; set; }
        }

        private sealed class CompareAccumulator
        {
            public string Value { get; init; } = string.Empty;
            public int SampleCount { get; set; }
            public int NeutralCount { get; set; }
            public int OkCount { get; set; }
            public int MovedCount { get; set; }
            public List<double> MinutesList { get; } = new List<double>();
            public double EstimatedCostUsd { get; set; }
            public int PricedPasses { get; set; }
            public int UnknownCostPasses { get; set; }
        }

        public TelemetryAnalyticsEngine(Func<DateTimeOffset>? clock = null)
        {
            _clock = clock ?? (() => DateTimeOffset.Now);
        }

        public static DateTimeOffset? ResolveWindowStart(TelemetryTimeWindow window, DateTimeOffset now)
        {
            return window switch
            {
                TelemetryTimeWindow.Last24Hours => now.AddHours(-24),
                TelemetryTimeWindow.Last7Days => now.AddDays(-7),
                TelemetryTimeWindow.Last30Days => now.AddDays(-30),
                TelemetryTimeWindow.AllTime => null,
                _ => now.AddDays(-7)
            };
        }

        public static double? ComputePercentile(IReadOnlyList<double>? values, double percentile)
        {
            if (values == null || values.Count == 0)
            {
                return null;
            }

            var sorted = new List<double>(values.Count);
            for (int i = 0; i < values.Count; i++)
            {
                sorted.Add(values[i]);
            }

            sorted.Sort();
            return ComputePercentileFromSorted(sorted, percentile);
        }

        internal static double? ComputePercentileFromSorted(List<double> sorted, double percentile)
        {
            if (sorted.Count == 0)
            {
                return null;
            }

            int rank = (int)Math.Ceiling(percentile / 100.0 * sorted.Count);
            int idx = Math.Min(sorted.Count, Math.Max(1, rank)) - 1;
            return sorted[idx];
        }

        public TelemetryTrendsSnapshot ComputeTrends(
            IReadOnlyList<TelemetryRunRecord>? runs,
            TelemetryFilter? filter = null,
            DateTimeOffset? now = null)
        {
            TelemetryFilter effectiveFilter = filter ?? TelemetryFilter.Default;
            DateTimeOffset evalNow = now ?? _clock();
            DateTimeOffset? windowSince = ResolveWindowStart(effectiveFilter.Window, evalNow);

            bool hasRepoFilter = effectiveFilter.HasRepoFilter;
            string repoFilter = hasRepoFilter ? effectiveFilter.RepoKey!.Trim() : string.Empty;
            bool hasProviderFilter = effectiveFilter.HasProviderFilter;
            string providerFilter = hasProviderFilter ? effectiveFilter.ProviderKey!.Trim() : string.Empty;

            var repoSet = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var providerSet = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var dailyMap = new Dictionary<DateOnly, DailyAccumulator>();
            var providerCostMap = new Dictionary<(string Agent, string Model), ProviderCostAccumulator>();
            var allMinutes = new List<double>();

            int totalPasses = 0;
            int okPasses = 0;
            int rawMovedPasses = 0;
            int stalledPasses = 0;
            int limitHitPasses = 0;
            int failedPasses = 0;
            int neutralPasses = 0;
            double totalMinutesSum = 0.0;
            double totalEstimatedCost = 0.0;
            int pricedPasses = 0;
            int unknownCostPasses = 0;

            if (runs != null)
            {
                for (int i = 0; i < runs.Count; i++)
                {
                    TelemetryRunRecord row = runs[i];
                    if (row == null)
                    {
                        continue;
                    }

                    if (windowSince.HasValue && row.HasFinishedAt && row.FinishedAt < windowSince.Value)
                    {
                        continue;
                    }

                    if (!string.IsNullOrWhiteSpace(row.Repo))
                    {
                        repoSet.Add(row.Repo);
                    }

                    if (!string.IsNullOrWhiteSpace(row.Agent))
                    {
                        providerSet.Add(row.Agent);
                    }

                    if (hasRepoFilter && !string.Equals(row.Repo, repoFilter, StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }

                    if (hasProviderFilter && !string.Equals(row.Agent, providerFilter, StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }

                    totalPasses++;
                    if (row.Moved)
                    {
                        rawMovedPasses++;
                    }

                    bool isOk = TelemetryOutcomeClassifier.IsOk(row.Outcome);
                    if (isOk)
                    {
                        okPasses++;
                    }

                    int bucketKind = ClassifyBucketKind(row);
                    switch (bucketKind)
                    {
                        case BucketNeutral:
                            neutralPasses++;
                            break;
                        case BucketLimitHit:
                            limitHitPasses++;
                            break;
                        case BucketStalled:
                            stalledPasses++;
                            break;
                        case BucketFailed:
                            failedPasses++;
                            break;
                    }

                    double mins = row.Minutes;
                    totalMinutesSum += mins;
                    allMinutes.Add(mins);

                    bool hasPrice = row.HasPrice;
                    double cost = hasPrice ? row.CostUsd!.Value : 0.0;
                    if (hasPrice)
                    {
                        pricedPasses++;
                        totalEstimatedCost += cost;
                    }
                    else
                    {
                        unknownCostPasses++;
                    }

                    if (row.HasFinishedAt)
                    {
                        DateOnly date = DateOnly.FromDateTime(row.FinishedAt.ToLocalTime().DateTime);
                        if (!dailyMap.TryGetValue(date, out DailyAccumulator? daily))
                        {
                            daily = new DailyAccumulator { Date = date };
                            dailyMap[date] = daily;
                        }

                        daily.TotalPasses++;
                        if (isOk)
                        {
                            daily.OkPasses++;
                        }

                        switch (bucketKind)
                        {
                            case BucketNeutral:
                                daily.NeutralPasses++;
                                break;
                            case BucketLimitHit:
                                daily.LimitHitPasses++;
                                break;
                            case BucketStalled:
                                daily.StalledPasses++;
                                break;
                            case BucketFailed:
                                daily.FailedPasses++;
                                break;
                            case BucketMoved:
                                daily.MovedPasses++;
                                break;
                        }

                        daily.MinutesSum += mins;
                        daily.MinutesList.Add(mins);
                        if (hasPrice)
                        {
                            daily.PricedPasses++;
                            daily.PricedCostUsd += cost;
                        }
                        else
                        {
                            daily.UnknownCostPasses++;
                        }
                    }

                    string agentKey = string.IsNullOrWhiteSpace(row.Agent) ? "(unknown)" : row.Agent;
                    string effectiveModel = row.EffectiveModel;
                    string modelKey = string.IsNullOrWhiteSpace(effectiveModel) ? "(unknown)" : effectiveModel;
                    var routeKey = (agentKey, modelKey);
                    if (!providerCostMap.TryGetValue(routeKey, out ProviderCostAccumulator? provAcc))
                    {
                        provAcc = new ProviderCostAccumulator
                        {
                            Agent = agentKey,
                            Model = modelKey
                        };
                        providerCostMap[routeKey] = provAcc;
                    }

                    provAcc.Passes++;
                    if (hasPrice)
                    {
                        provAcc.PricedPasses++;
                        provAcc.TotalCostUsd += cost;
                    }
                    else
                    {
                        provAcc.UnknownCostPasses++;
                    }

                    if (row.Usage != null)
                    {
                        provAcc.TotalInputTokens += row.Usage.Input;
                        provAcc.TotalOutputTokens += row.Usage.Output;
                        provAcc.TotalCacheReadTokens += row.Usage.CacheRead;
                        provAcc.TotalCacheWriteTokens += row.Usage.CacheWrite;
                    }
                }
            }

            var availableRepos = new List<string>(repoSet);
            availableRepos.Sort(StringComparer.OrdinalIgnoreCase);

            var availableProviders = new List<string>(providerSet);
            availableProviders.Sort(StringComparer.OrdinalIgnoreCase);

            var dailyKeys = new List<DateOnly>(dailyMap.Keys);
            dailyKeys.Sort();

            var dailyBuckets = new TelemetryDailyBucket[dailyKeys.Count];
            var totalPts = new TelemetryDataPoint[dailyKeys.Count];
            var movedPts = new TelemetryDataPoint[dailyKeys.Count];
            var stalledPts = new TelemetryDataPoint[dailyKeys.Count];
            var limitPts = new TelemetryDataPoint[dailyKeys.Count];
            var failedPts = new TelemetryDataPoint[dailyKeys.Count];
            var neutralPts = new TelemetryDataPoint[dailyKeys.Count];
            var avgDurPts = new TelemetryDataPoint[dailyKeys.Count];
            var p50DurPts = new TelemetryDataPoint[dailyKeys.Count];
            var p90DurPts = new TelemetryDataPoint[dailyKeys.Count];

            for (int i = 0; i < dailyKeys.Count; i++)
            {
                DailyAccumulator acc = dailyMap[dailyKeys[i]];
                acc.MinutesList.Sort();
                double avg = acc.TotalPasses > 0 ? Math.Round(acc.MinutesSum / acc.TotalPasses, 2) : 0.0;
                double? p50 = ComputePercentileFromSorted(acc.MinutesList, 50.0);
                double? p90 = ComputePercentileFromSorted(acc.MinutesList, 90.0);

                var bucket = new TelemetryDailyBucket
                {
                    Date = acc.Date,
                    TotalPasses = acc.TotalPasses,
                    OkPasses = acc.OkPasses,
                    MovedPasses = acc.MovedPasses,
                    StalledPasses = acc.StalledPasses,
                    LimitHitPasses = acc.LimitHitPasses,
                    FailedPasses = acc.FailedPasses,
                    NeutralPasses = acc.NeutralPasses,
                    AverageDurationMinutes = acc.TotalPasses > 0 ? avg : null,
                    DurationP50Minutes = p50,
                    DurationP90Minutes = p90,
                    PricedCostUsd = Math.Round(acc.PricedCostUsd, 4),
                    PricedPasses = acc.PricedPasses,
                    UnknownCostPasses = acc.UnknownCostPasses
                };
                dailyBuckets[i] = bucket;

                string label = bucket.DateIso;
                totalPts[i] = new TelemetryDataPoint(label, bucket.TotalPasses);
                movedPts[i] = new TelemetryDataPoint(label, bucket.MovedPasses);
                stalledPts[i] = new TelemetryDataPoint(label, bucket.StalledPasses);
                limitPts[i] = new TelemetryDataPoint(label, bucket.LimitHitPasses);
                failedPts[i] = new TelemetryDataPoint(label, bucket.FailedPasses);
                neutralPts[i] = new TelemetryDataPoint(label, bucket.NeutralPasses);
                avgDurPts[i] = new TelemetryDataPoint(label, avg);
                p50DurPts[i] = new TelemetryDataPoint(label, p50 ?? 0.0);
                p90DurPts[i] = new TelemetryDataPoint(label, p90 ?? 0.0);
            }

            var providerCosts = new List<TelemetryProviderCostSummary>(providerCostMap.Count);
            foreach (ProviderCostAccumulator acc in providerCostMap.Values)
            {
                providerCosts.Add(new TelemetryProviderCostSummary
                {
                    Agent = acc.Agent,
                    Model = acc.Model,
                    Passes = acc.Passes,
                    PricedPasses = acc.PricedPasses,
                    UnknownCostPasses = acc.UnknownCostPasses,
                    TotalCostUsd = Math.Round(acc.TotalCostUsd, 4),
                    CostDisclaimer = TelemetryProviderCostSummary.ListPriceDisclaimer,
                    TotalInputTokens = acc.TotalInputTokens,
                    TotalOutputTokens = acc.TotalOutputTokens,
                    TotalCacheReadTokens = acc.TotalCacheReadTokens,
                    TotalCacheWriteTokens = acc.TotalCacheWriteTokens
                });
            }

            providerCosts.Sort((a, b) =>
            {
                int costCmp = b.TotalCostUsd.CompareTo(a.TotalCostUsd);
                if (costCmp != 0)
                {
                    return costCmp;
                }
                return string.Compare(a.RouteLabel, b.RouteLabel, StringComparison.OrdinalIgnoreCase);
            });

            var pricedCostPoints = new List<TelemetryDataPoint>(providerCosts.Count);
            for (int i = 0; i < providerCosts.Count; i++)
            {
                TelemetryProviderCostSummary summary = providerCosts[i];
                if (summary.PricedPasses > 0)
                {
                    pricedCostPoints.Add(new TelemetryDataPoint(summary.RouteLabel, summary.TotalCostUsd));
                }
            }

            allMinutes.Sort();
            int judgedPasses = totalPasses - neutralPasses;
            double? okSharePct = judgedPasses > 0 ? Math.Round(100.0 * okPasses / judgedPasses, 1) : null;
            double? movedSharePct = totalPasses > 0 ? Math.Round(100.0 * rawMovedPasses / totalPasses, 1) : null;
            double? avgMinutes = totalPasses > 0 ? Math.Round(totalMinutesSum / totalPasses, 2) : null;
            double? p50Minutes = ComputePercentileFromSorted(allMinutes, 50.0);
            double? p90Minutes = ComputePercentileFromSorted(allMinutes, 90.0);

            TelemetrySeries[] dailyPassSeries =
            {
                new TelemetrySeries("Total", totalPts, seriesIndex: 0, roleKey: "Accent", marker: ChartPointMarker.Circle, strokeStyle: ChartStrokeStyle.Solid),
                new TelemetrySeries("Moved", movedPts, seriesIndex: 1, roleKey: "Success", marker: ChartPointMarker.Square, strokeStyle: ChartStrokeStyle.Solid),
                new TelemetrySeries("Stalled", stalledPts, seriesIndex: 2, roleKey: "Warning", marker: ChartPointMarker.Diamond, strokeStyle: ChartStrokeStyle.Dashed),
                new TelemetrySeries("Limit-hit", limitPts, seriesIndex: 3, roleKey: "Info", marker: ChartPointMarker.Triangle, strokeStyle: ChartStrokeStyle.Dotted),
                new TelemetrySeries("Failed", failedPts, seriesIndex: 4, roleKey: "Danger", marker: ChartPointMarker.Cross, strokeStyle: ChartStrokeStyle.DashDot),
                new TelemetrySeries("Neutral", neutralPts, seriesIndex: 5, roleKey: "Link", marker: ChartPointMarker.Circle, strokeStyle: ChartStrokeStyle.Dotted)
            };

            TelemetrySeries[] dailyDurationSeries =
            {
                new TelemetrySeries("Avg min", avgDurPts, seriesIndex: 0, roleKey: "Accent", marker: ChartPointMarker.Circle, strokeStyle: ChartStrokeStyle.Solid),
                new TelemetrySeries("Median (p50) min", p50DurPts, seriesIndex: 1, roleKey: "Success", marker: ChartPointMarker.Square, strokeStyle: ChartStrokeStyle.Dashed),
                new TelemetrySeries("p90 min", p90DurPts, seriesIndex: 2, roleKey: "Warning", marker: ChartPointMarker.Diamond, strokeStyle: ChartStrokeStyle.Dotted)
            };

            TelemetrySeries[] providerCostSeries =
            {
                new TelemetrySeries("Estimated cost (USD, list-price)", pricedCostPoints.ToArray(), seriesIndex: 0, roleKey: "Accent", marker: ChartPointMarker.Square, strokeStyle: ChartStrokeStyle.Solid)
            };

            return new TelemetryTrendsSnapshot
            {
                Filter = effectiveFilter,
                EvaluatedAt = evalNow,
                WindowSince = windowSince,
                TotalPasses = totalPasses,
                JudgedPasses = judgedPasses,
                OkPasses = okPasses,
                MovedPasses = rawMovedPasses,
                StalledPasses = stalledPasses,
                LimitHitPasses = limitHitPasses,
                FailedPasses = failedPasses,
                NeutralPasses = neutralPasses,
                OkSharePct = okSharePct,
                MovedSharePct = movedSharePct,
                AverageDurationMinutes = avgMinutes,
                DurationP50Minutes = p50Minutes,
                DurationP90Minutes = p90Minutes,
                TotalEstimatedCostUsd = Math.Round(totalEstimatedCost, 4),
                PricedPasses = pricedPasses,
                UnknownCostPasses = unknownCostPasses,
                CostDisclaimer = TelemetryProviderCostSummary.ListPriceDisclaimer,
                DailyBuckets = dailyBuckets,
                ProviderCosts = providerCosts.ToArray(),
                AvailableRepos = availableRepos.ToArray(),
                AvailableProviders = availableProviders.ToArray(),
                DailyPassSeries = dailyPassSeries,
                DailyDurationSeries = dailyDurationSeries,
                ProviderCostSeries = providerCostSeries
            };
        }

        public TelemetryCompareResult CompareRuns(
            IReadOnlyList<TelemetryRunRecord>? runs,
            TelemetryCompareDimension dimension,
            TelemetryFilter? filter = null,
            DateTimeOffset? now = null)
        {
            TelemetryFilter effectiveFilter = filter ?? TelemetryFilter.Default;
            DateTimeOffset evalNow = now ?? _clock();
            DateTimeOffset? windowSince = ResolveWindowStart(effectiveFilter.Window, evalNow);

            bool hasRepoFilter = effectiveFilter.HasRepoFilter;
            string repoFilter = hasRepoFilter ? effectiveFilter.RepoKey!.Trim() : string.Empty;
            bool hasProviderFilter = effectiveFilter.HasProviderFilter;
            string providerFilter = hasProviderFilter ? effectiveFilter.ProviderKey!.Trim() : string.Empty;

            var groupMap = new Dictionary<string, CompareAccumulator>(StringComparer.Ordinal);
            var orderedGroups = new List<CompareAccumulator>();

            if (runs != null)
            {
                for (int i = 0; i < runs.Count; i++)
                {
                    TelemetryRunRecord row = runs[i];
                    if (row == null)
                    {
                        continue;
                    }

                    if (windowSince.HasValue && row.HasFinishedAt && row.FinishedAt < windowSince.Value)
                    {
                        continue;
                    }

                    if (hasRepoFilter && !string.Equals(row.Repo, repoFilter, StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }

                    if (hasProviderFilter && !string.Equals(row.Agent, providerFilter, StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }

                    string key = ExtractDimensionValue(row, dimension);
                    if (!groupMap.TryGetValue(key, out CompareAccumulator? acc))
                    {
                        acc = new CompareAccumulator { Value = key };
                        groupMap[key] = acc;
                        orderedGroups.Add(acc);
                    }

                    acc.SampleCount++;
                    if (row.IsNeutralOutcome)
                    {
                        acc.NeutralCount++;
                    }

                    if (TelemetryOutcomeClassifier.IsOk(row.Outcome))
                    {
                        acc.OkCount++;
                    }

                    if (row.Moved)
                    {
                        acc.MovedCount++;
                    }

                    acc.MinutesList.Add(row.Minutes);
                    if (row.HasPrice)
                    {
                        acc.PricedPasses++;
                        acc.EstimatedCostUsd += row.CostUsd!.Value;
                    }
                    else
                    {
                        acc.UnknownCostPasses++;
                    }
                }
            }

            var groups = new TelemetryCompareGroup[orderedGroups.Count];
            for (int i = 0; i < orderedGroups.Count; i++)
            {
                CompareAccumulator acc = orderedGroups[i];
                acc.MinutesList.Sort();
                int judged = acc.SampleCount - acc.NeutralCount;
                double? okShare = judged > 0 ? Math.Round(100.0 * acc.OkCount / judged, 1) : null;
                double? movedShare = acc.SampleCount > 0 ? Math.Round(100.0 * acc.MovedCount / acc.SampleCount, 1) : null;
                double? p50 = ComputePercentileFromSorted(acc.MinutesList, 50.0);

                groups[i] = new TelemetryCompareGroup
                {
                    Value = acc.Value,
                    SampleCount = acc.SampleCount,
                    JudgedCount = judged,
                    OkCount = acc.OkCount,
                    MovedCount = acc.MovedCount,
                    OkSharePct = okShare,
                    MovedSharePct = movedShare,
                    MinutesP50 = p50,
                    EstimatedCostUsd = Math.Round(acc.EstimatedCostUsd, 4),
                    PricedPasses = acc.PricedPasses,
                    UnknownCostPasses = acc.UnknownCostPasses,
                    HasSufficientSample = acc.SampleCount >= MinSample
                };
            }

            string? fromValue = groups.Length >= 2 ? groups[groups.Length - 2].Value : null;
            string? toValue = groups.Length >= 1 ? groups[groups.Length - 1].Value : null;
            double? deltaPct = null;
            TelemetryCompareVerdict verdict = TelemetryCompareVerdict.NoEvidence;
            string verdictLabel = "No evidence";

            if (groups.Length >= 2)
            {
                TelemetryCompareGroup a = groups[groups.Length - 2];
                TelemetryCompareGroup b = groups[groups.Length - 1];
                if (!a.HasSufficientSample || !b.HasSufficientSample)
                {
                    verdictLabel = string.Concat("No evidence (n < ", MinSample.ToString(CultureInfo.InvariantCulture), ")");
                }
                else if (a.OkSharePct.HasValue && b.OkSharePct.HasValue)
                {
                    deltaPct = Math.Round(b.OkSharePct.Value - a.OkSharePct.Value, 1);
                    if (deltaPct.Value >= CompareVerdictThresholdPct)
                    {
                        verdict = TelemetryCompareVerdict.Better;
                        verdictLabel = "Better";
                    }
                    else if (deltaPct.Value <= -CompareVerdictThresholdPct)
                    {
                        verdict = TelemetryCompareVerdict.Worse;
                        verdictLabel = "Worse";
                    }
                }
            }

            return new TelemetryCompareResult
            {
                Dimension = dimension,
                Filter = effectiveFilter,
                EvaluatedAt = evalNow,
                MinSample = MinSample,
                Groups = groups,
                FromValue = fromValue,
                ToValue = toValue,
                OkShareDeltaPct = deltaPct,
                Verdict = verdict,
                VerdictLabel = verdictLabel
            };
        }

        private const int BucketOther = 0;
        private const int BucketNeutral = 1;
        private const int BucketLimitHit = 2;
        private const int BucketStalled = 3;
        private const int BucketFailed = 4;
        private const int BucketMoved = 5;

        private static int ClassifyBucketKind(TelemetryRunRecord row)
        {
            if (row.IsNeutralOutcome)
            {
                return BucketNeutral;
            }

            if (TelemetryOutcomeClassifier.IsLimitHit(row.Outcome))
            {
                return BucketLimitHit;
            }

            if (TelemetryOutcomeClassifier.IsStalledOrNoProgress(row.Outcome))
            {
                return BucketStalled;
            }

            if (TelemetryOutcomeClassifier.IsFailed(row.Outcome))
            {
                return BucketFailed;
            }

            if (row.Moved)
            {
                return BucketMoved;
            }

            return BucketOther;
        }

        private static string ExtractDimensionValue(TelemetryRunRecord row, TelemetryCompareDimension dimension)
        {
            if (dimension == TelemetryCompareDimension.ComplexityBand)
            {
                return row.ComplexityBand;
            }

            string raw = dimension switch
            {
                TelemetryCompareDimension.Canon => row.Canon,
                TelemetryCompareDimension.Plugin => row.Plugin,
                TelemetryCompareDimension.Agent => row.Agent,
                TelemetryCompareDimension.Model => row.Model,
                TelemetryCompareDimension.Repo => row.Repo,
                _ => string.Empty
            };

            return string.IsNullOrWhiteSpace(raw) ? "(none)" : raw;
        }
    }
}
