#nullable enable
// CANONR-1055 (child 2/5 of CANONR-0942): pure-.NET read-only Route Circuit Breaker replay engine
// matching tools/harness/portfolio/lib/breaker.ps1 (Get-PqBreakerSettings, Invoke-PqBreakerReplay,
// 7-day live lookback). Zero WPF, zero UiKit, zero WinForms, zero network calls, zero file writes.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;

namespace PQShell.Modern.Telemetry
{
    public enum RouteBreakerStatus
    {
        Open = 0,
        Tripped = 1,
        Probing = 2
    }

    public enum RouteBreakerStepAction
    {
        Judged = 0,
        Tripped = 1,
        ProbePassed = 2,
        ProbeTripped = 3,
        HeldBack = 4
    }

    public sealed class RouteBreakerSettings
    {
        public static readonly RouteBreakerSettings Default = new RouteBreakerSettings();

        public bool Enabled { get; init; } = true;
        public int Window { get; init; } = 20;
        public double NoProgressShare { get; init; } = 0.35;
        public double SelfYieldShare { get; init; } = 0.5;
        public double HoldHours { get; init; } = 6.0;

        public static RouteBreakerSettings LoadFromPortfolio(string? portfolioRoot)
        {
            if (string.IsNullOrWhiteSpace(portfolioRoot))
            {
                return Default;
            }

            string reposPath = Path.Combine(portfolioRoot, "repos.json");
            if (File.Exists(reposPath))
            {
                return LoadFromFile(reposPath);
            }

            string legacyRegistryPath = Path.Combine(portfolioRoot, "registry.json");
            if (File.Exists(legacyRegistryPath))
            {
                return LoadFromFile(legacyRegistryPath);
            }

            return Default;
        }

        public static RouteBreakerSettings LoadFromFile(string? registryPath)
        {
            if (string.IsNullOrWhiteSpace(registryPath) || !File.Exists(registryPath))
            {
                return Default;
            }

            try
            {
                string json = ReadSharedText(registryPath);
                return ParseFromRegistryJson(json);
            }
            catch (IOException)
            {
                return Default;
            }
            catch (UnauthorizedAccessException)
            {
                return Default;
            }
        }

        public static RouteBreakerSettings ParseFromRegistryJson(string? json)
        {
            if (string.IsNullOrWhiteSpace(json))
            {
                return Default;
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(StripBom(json));
                return ParseFromRegistryElement(doc.RootElement);
            }
            catch (JsonException)
            {
                return Default;
            }
        }

        public static RouteBreakerSettings ParseFromRegistryElement(JsonElement root)
        {
            if (root.ValueKind != JsonValueKind.Object)
            {
                return Default;
            }

            if (!root.TryGetProperty("routeBreaker", out JsonElement cfg) || cfg.ValueKind != JsonValueKind.Object)
            {
                return Default;
            }

            bool enabled = true;
            int window = 20;
            double noProgressShare = 0.35;
            double selfYieldShare = 0.5;
            double holdHours = 6.0;

            if (cfg.TryGetProperty("enabled", out JsonElement enabledEl))
            {
                if (enabledEl.ValueKind == JsonValueKind.True)
                {
                    enabled = true;
                }
                else if (enabledEl.ValueKind == JsonValueKind.False)
                {
                    enabled = false;
                }
            }

            if (cfg.TryGetProperty("window", out JsonElement windowEl) &&
                TryParsePositiveDouble(windowEl, out double windowDouble))
            {
                double rounded = Math.Round(windowDouble, MidpointRounding.ToEven);
                if (rounded >= 1.0 && rounded <= int.MaxValue)
                {
                    window = (int)rounded;
                }
            }

            if (cfg.TryGetProperty("noProgressShare", out JsonElement npEl) &&
                TryParsePositiveDouble(npEl, out double npDouble) &&
                npDouble <= 1.0)
            {
                noProgressShare = npDouble;
            }

            if (cfg.TryGetProperty("selfYieldShare", out JsonElement syEl) &&
                TryParsePositiveDouble(syEl, out double syDouble) &&
                syDouble <= 1.0)
            {
                selfYieldShare = syDouble;
            }

            if (cfg.TryGetProperty("holdHours", out JsonElement holdEl) &&
                TryParsePositiveDouble(holdEl, out double holdDouble))
            {
                holdHours = holdDouble;
            }

            return new RouteBreakerSettings
            {
                Enabled = enabled,
                Window = window,
                NoProgressShare = noProgressShare,
                SelfYieldShare = selfYieldShare,
                HoldHours = holdHours
            };
        }

        private static bool TryParsePositiveDouble(JsonElement element, out double value)
        {
            value = 0.0;
            if (element.ValueKind == JsonValueKind.Number)
            {
                if (!element.TryGetDouble(out double parsed))
                {
                    return false;
                }

                if (double.IsNaN(parsed) || double.IsInfinity(parsed) || parsed <= 0.0)
                {
                    return false;
                }

                value = parsed;
                return true;
            }

            if (element.ValueKind == JsonValueKind.String)
            {
                string? raw = element.GetString();
                if (string.IsNullOrWhiteSpace(raw))
                {
                    return false;
                }

                if (!double.TryParse(raw.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out double parsed))
                {
                    return false;
                }

                if (double.IsNaN(parsed) || double.IsInfinity(parsed) || parsed <= 0.0)
                {
                    return false;
                }

                value = parsed;
                return true;
            }

            return false;
        }

        private static string ReadSharedText(string path)
        {
            using var stream = new FileStream(
                path,
                FileMode.Open,
                FileAccess.Read,
                FileShare.ReadWrite | FileShare.Delete,
                bufferSize: 16384,
                useAsync: false);
            using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            return reader.ReadToEnd();
        }

        private static string StripBom(string text)
        {
            return text.Length > 0 && text[0] == '\uFEFF' ? text.Substring(1) : text;
        }
    }

    public sealed class RouteBreakerTripEvent
    {
        public string Agent { get; init; } = string.Empty;
        public string Model { get; init; } = string.Empty;
        public string RouteKey { get; init; } = string.Empty;
        public DateTimeOffset At { get; init; }
        public DateTimeOffset Until { get; init; }
        public string Why { get; init; } = string.Empty;
    }

    public sealed class RouteBreakerRouteState
    {
        public string Agent { get; init; } = string.Empty;
        public string Model { get; init; } = string.Empty;
        public string RouteKey { get; init; } = string.Empty;
        public string RouteLabel { get; init; } = string.Empty;
        public RouteBreakerStatus Status { get; init; } = RouteBreakerStatus.Open;
        public string StatusLabel => Status switch
        {
            RouteBreakerStatus.Tripped => "Tripped",
            RouteBreakerStatus.Probing => "Probing",
            _ => "Open"
        };
        public string Why { get; init; } = string.Empty;
        public DateTimeOffset? TripAt { get; init; }
        public DateTimeOffset? HoldUntil { get; init; }
        public bool IsHeld => Status == RouteBreakerStatus.Tripped;
        public bool IsProbing => Status == RouteBreakerStatus.Probing;
        public int WindowCount { get; init; }
        public int WindowCapacity { get; init; }
        public int NoProgressCount { get; init; }
        public int SelfYieldCount { get; init; }
        public double NoProgressShare { get; init; }
        public double SelfYieldShare { get; init; }
        public int TripCount { get; init; }
        public int HeldPasses { get; init; }
        public double HeldMinutes { get; init; }
        public double HeldMinutesExact { get; init; }
        public DateTimeOffset? LastPassAt { get; init; }
    }

    public sealed class RouteBreakerReplayStep
    {
        public int StepIndex { get; init; }
        public DateTimeOffset Timestamp { get; init; }
        public string Agent { get; init; } = string.Empty;
        public string Model { get; init; } = string.Empty;
        public string RouteKey { get; init; } = string.Empty;
        public string RouteLabel { get; init; } = string.Empty;
        public string Repo { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string Pass { get; init; } = string.Empty;
        public string Outcome { get; init; } = string.Empty;
        public RouteBreakerStepAction Action { get; init; }
        public RouteBreakerStatus StatusAfter { get; init; }
        public string Why { get; init; } = string.Empty;
        public string Summary { get; init; } = string.Empty;
        public DateTimeOffset? HoldUntil { get; init; }
        public DateTimeOffset? TripAt { get; init; }
        public int WindowCount { get; init; }
        public int WindowCapacity { get; init; }
        public int NoProgressCount { get; init; }
        public int SelfYieldCount { get; init; }
        public double NoProgressShare { get; init; }
        public double SelfYieldShare { get; init; }
        public int RouteHeldPasses { get; init; }
        public double RouteHeldMinutes { get; init; }
        public int TotalTripsSoFar { get; init; }
        public int TotalHeldPassesSoFar { get; init; }
        public double TotalHeldMinutesSoFar { get; init; }
        public IReadOnlyList<RouteBreakerRouteState> RouteStatesAtStep { get; init; } = Array.Empty<RouteBreakerRouteState>();
    }

    public sealed class RouteBreakerReplayResult
    {
        public RouteBreakerSettings Settings { get; init; } = RouteBreakerSettings.Default;
        public bool BreakerEnabled { get; init; } = true;
        public DateTimeOffset EvaluatedAt { get; init; }
        public DateTimeOffset? LookbackSince { get; init; }
        public bool NoProbe { get; init; }
        public IReadOnlyList<RouteBreakerRouteState> Routes { get; init; } = Array.Empty<RouteBreakerRouteState>();
        public IReadOnlyDictionary<string, RouteBreakerRouteState> RoutesByKey { get; init; } =
            new Dictionary<string, RouteBreakerRouteState>(StringComparer.Ordinal);
        public IReadOnlyList<RouteBreakerTripEvent> Trips { get; init; } = Array.Empty<RouteBreakerTripEvent>();
        public IReadOnlyList<RouteBreakerReplayStep> Steps { get; init; } = Array.Empty<RouteBreakerReplayStep>();
        public int StepCount => Steps.Count;
        public int HeldPasses { get; init; }
        public double HeldMinutes { get; init; }
        public double HeldMinutesExact { get; init; }
        public int TrippedCount { get; init; }
        public int ProbingCount { get; init; }
        public int OpenCount { get; init; }

        public RouteBreakerReplayStep? GetStep(int index)
        {
            if (Steps.Count == 0)
            {
                return null;
            }

            if (index <= 0)
            {
                return Steps[0];
            }

            if (index >= Steps.Count)
            {
                return Steps[Steps.Count - 1];
            }

            return Steps[index];
        }

        public bool TryGetStep(int index, out RouteBreakerReplayStep? step)
        {
            if (index < 0 || index >= Steps.Count)
            {
                step = null;
                return false;
            }

            step = Steps[index];
            return true;
        }
    }

    public sealed class RouteBreakerEngine
    {
        public const int LookbackDays = 7;

        private static readonly HashSet<string> NoProgressOutcomes = new HashSet<string>(StringComparer.Ordinal)
        {
            "no-progress",
            "no-progress-or-claim-lost"
        };

        private static readonly HashSet<string> JudgedOutcomes = new HashSet<string>(StringComparer.Ordinal)
        {
            "ok",
            "self-yield",
            "child-failed",
            "no-progress",
            "no-progress-or-claim-lost"
        };

        private readonly Func<DateTimeOffset> _clock;

        private sealed class MutableRoute
        {
            public string Agent { get; init; } = string.Empty;
            public string Model { get; init; } = string.Empty;
            public string RouteKey { get; init; } = string.Empty;
            public string RouteLabel { get; init; } = string.Empty;
            public List<string> Window { get; } = new List<string>();
            public DateTimeOffset? Until { get; set; }
            public bool Probing { get; set; }
            public string Why { get; set; } = string.Empty;
            public DateTimeOffset? TripAt { get; set; }
            public int TripCount { get; set; }
            public int HeldPasses { get; set; }
            public double HeldMinutesExact { get; set; }
            public DateTimeOffset? LastPassAt { get; set; }
        }

        private readonly struct TimedRow
        {
            public TimedRow(DateTimeOffset finishedAt, int originalIndex, TelemetryRunRecord row)
            {
                FinishedAt = finishedAt;
                OriginalIndex = originalIndex;
                Row = row;
            }

            public DateTimeOffset FinishedAt { get; }
            public int OriginalIndex { get; }
            public TelemetryRunRecord Row { get; }
        }

        public RouteBreakerEngine(Func<DateTimeOffset>? clock = null)
        {
            _clock = clock ?? (() => DateTimeOffset.Now);
        }

        public static string GetRouteKey(string agent, string model)
        {
            return string.Concat(agent, "|", model);
        }

        public static bool IsNoProgressOutcome(string? outcome)
        {
            return outcome != null && NoProgressOutcomes.Contains(outcome);
        }

        public static bool IsJudgedOutcome(string? outcome)
        {
            return outcome != null && JudgedOutcomes.Contains(outcome);
        }

        public RouteBreakerReplayResult EvaluateLive(
            IReadOnlyList<TelemetryRunRecord>? runs,
            RouteBreakerSettings? settings = null,
            DateTimeOffset? now = null)
        {
            RouteBreakerSettings effectiveSettings = settings ?? RouteBreakerSettings.Default;
            DateTimeOffset evalNow = now ?? _clock();
            DateTimeOffset lookbackSince = evalNow.AddDays(-LookbackDays);

            if (!effectiveSettings.Enabled)
            {
                return BuildDisabledResult(runs, effectiveSettings, evalNow, lookbackSince);
            }

            List<TelemetryRunRecord> recentRuns = FilterSince(runs, lookbackSince);
            return ReplayInternal(
                recentRuns,
                effectiveSettings,
                evalNow,
                lookbackSince,
                noProbe: false,
                from: null,
                to: null);
        }

        public RouteBreakerReplayResult Replay(
            IReadOnlyList<TelemetryRunRecord>? runs,
            RouteBreakerSettings? settings = null,
            DateTimeOffset? now = null,
            bool noProbe = false,
            DateTimeOffset? from = null,
            DateTimeOffset? to = null)
        {
            RouteBreakerSettings effectiveSettings = settings ?? RouteBreakerSettings.Default;
            DateTimeOffset evalNow = now ?? _clock();
            return ReplayInternal(runs, effectiveSettings, evalNow, lookbackSince: null, noProbe, from, to);
        }

        private static List<TelemetryRunRecord> FilterSince(IReadOnlyList<TelemetryRunRecord>? runs, DateTimeOffset since)
        {
            var filtered = new List<TelemetryRunRecord>();
            if (runs == null)
            {
                return filtered;
            }

            for (int i = 0; i < runs.Count; i++)
            {
                TelemetryRunRecord row = runs[i];
                if (row != null && row.HasFinishedAt && row.FinishedAt >= since)
                {
                    filtered.Add(row);
                }
            }

            return filtered;
        }

        private static RouteBreakerReplayResult BuildDisabledResult(
            IReadOnlyList<TelemetryRunRecord>? runs,
            RouteBreakerSettings settings,
            DateTimeOffset evalNow,
            DateTimeOffset lookbackSince)
        {
            var lastPassByRoute = new Dictionary<string, (string Agent, string Model, DateTimeOffset LastAt)>(StringComparer.Ordinal);
            if (runs != null)
            {
                for (int i = 0; i < runs.Count; i++)
                {
                    TelemetryRunRecord row = runs[i];
                    if (row == null || !row.HasFinishedAt || row.FinishedAt < lookbackSince)
                    {
                        continue;
                    }

                    if (string.IsNullOrEmpty(row.Agent) || string.IsNullOrEmpty(row.Model))
                    {
                        continue;
                    }

                    string key = GetRouteKey(row.Agent, row.Model);
                    if (!lastPassByRoute.TryGetValue(key, out var existing) || row.FinishedAt > existing.LastAt)
                    {
                        lastPassByRoute[key] = (row.Agent, row.Model, row.FinishedAt);
                    }
                }
            }

            var states = new List<RouteBreakerRouteState>(lastPassByRoute.Count);
            var byKey = new Dictionary<string, RouteBreakerRouteState>(lastPassByRoute.Count, StringComparer.Ordinal);
            foreach (KeyValuePair<string, (string Agent, string Model, DateTimeOffset LastAt)> kv in lastPassByRoute)
            {
                var state = new RouteBreakerRouteState
                {
                    Agent = kv.Value.Agent,
                    Model = kv.Value.Model,
                    RouteKey = kv.Key,
                    RouteLabel = string.Concat(kv.Value.Agent, " | ", kv.Value.Model),
                    Status = RouteBreakerStatus.Open,
                    WindowCapacity = settings.Window,
                    LastPassAt = kv.Value.LastAt
                };
                states.Add(state);
                byKey[kv.Key] = state;
            }

            states.Sort(CompareRouteStates);

            return new RouteBreakerReplayResult
            {
                Settings = settings,
                BreakerEnabled = false,
                EvaluatedAt = evalNow,
                LookbackSince = lookbackSince,
                NoProbe = false,
                Routes = states,
                RoutesByKey = byKey,
                Trips = Array.Empty<RouteBreakerTripEvent>(),
                Steps = Array.Empty<RouteBreakerReplayStep>(),
                HeldPasses = 0,
                HeldMinutes = 0.0,
                HeldMinutesExact = 0.0,
                TrippedCount = 0,
                ProbingCount = 0,
                OpenCount = states.Count
            };
        }

        private static RouteBreakerReplayResult ReplayInternal(
            IReadOnlyList<TelemetryRunRecord>? runs,
            RouteBreakerSettings settings,
            DateTimeOffset evalNow,
            DateTimeOffset? lookbackSince,
            bool noProbe,
            DateTimeOffset? from,
            DateTimeOffset? to)
        {
            var timed = new List<TimedRow>(runs?.Count ?? 0);
            if (runs != null)
            {
                for (int i = 0; i < runs.Count; i++)
                {
                    TelemetryRunRecord row = runs[i];
                    if (row == null || !row.HasFinishedAt)
                    {
                        continue;
                    }

                    timed.Add(new TimedRow(row.FinishedAt, i, row));
                }
            }

            timed.Sort(static (a, b) =>
            {
                int cmp = a.FinishedAt.CompareTo(b.FinishedAt);
                return cmp != 0 ? cmp : a.OriginalIndex.CompareTo(b.OriginalIndex);
            });

            DateTimeOffset reportFrom = from ?? DateTimeOffset.MinValue;
            DateTimeOffset reportTo = to ?? DateTimeOffset.MaxValue;

            var routes = new Dictionary<string, MutableRoute>(StringComparer.Ordinal);
            var routeSnapshots = new Dictionary<string, RouteBreakerRouteState>(StringComparer.Ordinal);
            var trips = new List<RouteBreakerTripEvent>();
            var steps = new List<RouteBreakerReplayStep>();
            int heldPasses = 0;
            double heldMinutesExact = 0.0;

            for (int i = 0; i < timed.Count; i++)
            {
                TimedRow entry = timed[i];
                TelemetryRunRecord row = entry.Row;
                string agent = row.Agent ?? string.Empty;
                string model = row.Model ?? string.Empty;
                if (agent.Length == 0 || model.Length == 0)
                {
                    continue;
                }

                string key = GetRouteKey(agent, model);
                if (!routes.TryGetValue(key, out MutableRoute? route))
                {
                    route = new MutableRoute
                    {
                        Agent = agent,
                        Model = model,
                        RouteKey = key,
                        RouteLabel = string.Concat(agent, " | ", model)
                    };
                    routes[key] = route;
                }

                bool inReportRange = entry.FinishedAt >= reportFrom && entry.FinishedAt <= reportTo;
                double seconds = double.IsNaN(row.Seconds) || double.IsInfinity(row.Seconds) ? 0.0 : row.Seconds;
                double minutes = double.IsNaN(row.Minutes) || double.IsInfinity(row.Minutes) ? 0.0 : row.Minutes;

                if (route.Until.HasValue && entry.FinishedAt.AddSeconds(-seconds) < route.Until.Value)
                {
                    route.LastPassAt = entry.FinishedAt;
                    if (inReportRange)
                    {
                        heldPasses++;
                        heldMinutesExact += minutes;
                        route.HeldPasses++;
                        route.HeldMinutesExact += minutes;
                    }

                    CountWindowOutcomes(route.Window, out int heldNp, out int heldSy);
                    double heldNpShare = route.Window.Count > 0 ? (double)heldNp / route.Window.Count : 0.0;
                    double heldSyShare = route.Window.Count > 0 ? (double)heldSy / route.Window.Count : 0.0;
                    RouteBreakerRouteState heldSnapshot = CreateSnapshot(
                        route,
                        settings.Window,
                        entry.FinishedAt,
                        route.Window.Count,
                        heldNp,
                        heldSy,
                        heldNpShare,
                        heldSyShare);
                    routeSnapshots[key] = heldSnapshot;

                    string heldSummary = string.Concat(
                        route.RouteLabel,
                        ": held back during trip (",
                        route.Why,
                        ") until ",
                        route.Until.Value.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture));

                    steps.Add(new RouteBreakerReplayStep
                    {
                        StepIndex = steps.Count,
                        Timestamp = entry.FinishedAt,
                        Agent = agent,
                        Model = model,
                        RouteKey = key,
                        RouteLabel = route.RouteLabel,
                        Repo = row.Repo ?? string.Empty,
                        TicketId = row.Id ?? string.Empty,
                        Pass = row.Pass ?? string.Empty,
                        Outcome = row.Outcome ?? string.Empty,
                        Action = RouteBreakerStepAction.HeldBack,
                        StatusAfter = heldSnapshot.Status,
                        Why = route.Why,
                        Summary = heldSummary,
                        HoldUntil = route.Until,
                        TripAt = route.TripAt,
                        WindowCount = route.Window.Count,
                        WindowCapacity = settings.Window,
                        NoProgressCount = heldNp,
                        SelfYieldCount = heldSy,
                        NoProgressShare = heldNpShare,
                        SelfYieldShare = heldSyShare,
                        RouteHeldPasses = route.HeldPasses,
                        RouteHeldMinutes = Math.Round(route.HeldMinutesExact),
                        TotalTripsSoFar = trips.Count,
                        TotalHeldPassesSoFar = heldPasses,
                        TotalHeldMinutesSoFar = Math.Round(heldMinutesExact),
                        RouteStatesAtStep = BuildOrderedSnapshotList(routeSnapshots)
                    });
                    continue;
                }

                string outcome = row.Outcome ?? string.Empty;
                if (!IsJudgedOutcome(outcome))
                {
                    continue;
                }

                route.LastPassAt = entry.FinishedAt;
                string why = string.Empty;
                bool wasProbing = route.Probing;
                bool probePassed = false;
                bool probeTripped = false;

                if (wasProbing)
                {
                    route.Probing = false;
                    if (IsNoProgressOutcome(outcome))
                    {
                        why = "probe no-progress";
                        probeTripped = true;
                    }
                    else if (string.Equals(outcome, "self-yield", StringComparison.Ordinal))
                    {
                        why = "probe self-yield";
                        probeTripped = true;
                    }
                    else
                    {
                        route.Window.Clear();
                        route.Why = string.Empty;
                        probePassed = true;
                    }
                }

                int stepWindowCount;
                int stepNp;
                int stepSy;

                if (why.Length == 0)
                {
                    route.Window.Add(outcome);
                    while (route.Window.Count > settings.Window)
                    {
                        route.Window.RemoveAt(0);
                    }

                    CountWindowOutcomes(route.Window, out stepNp, out stepSy);
                    stepWindowCount = route.Window.Count;

                    if (stepWindowCount >= settings.Window)
                    {
                        double npRatio = (double)stepNp / stepWindowCount;
                        double syRatio = (double)stepSy / stepWindowCount;
                        if (npRatio >= settings.NoProgressShare)
                        {
                            why = string.Format(CultureInfo.InvariantCulture, "no-progress {0} of {1}", stepNp, stepWindowCount);
                        }
                        else if (syRatio >= settings.SelfYieldShare)
                        {
                            why = string.Format(CultureInfo.InvariantCulture, "self-yield {0} of {1}", stepSy, stepWindowCount);
                        }
                    }
                }
                else
                {
                    CountWindowOutcomes(route.Window, out stepNp, out stepSy);
                    stepWindowCount = route.Window.Count;
                }

                double stepNpShare = stepWindowCount > 0 ? (double)stepNp / stepWindowCount : 0.0;
                double stepSyShare = stepWindowCount > 0 ? (double)stepSy / stepWindowCount : 0.0;

                RouteBreakerStepAction action;
                string summary;
                if (why.Length > 0)
                {
                    route.Window.Clear();
                    DateTimeOffset until = entry.FinishedAt.AddHours(settings.HoldHours);
                    route.Until = until;
                    route.Probing = !noProbe;
                    route.Why = why;
                    route.TripAt = entry.FinishedAt;
                    route.TripCount++;
                    if (inReportRange)
                    {
                        trips.Add(new RouteBreakerTripEvent
                        {
                            Agent = agent,
                            Model = model,
                            RouteKey = key,
                            At = entry.FinishedAt,
                            Until = until,
                            Why = why
                        });
                    }

                    action = probeTripped ? RouteBreakerStepAction.ProbeTripped : RouteBreakerStepAction.Tripped;
                    summary = string.Concat(
                        route.RouteLabel,
                        probeTripped ? ": probe failed (" : ": tripped (",
                        why,
                        "), held until ",
                        until.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture));
                }
                else if (probePassed)
                {
                    action = RouteBreakerStepAction.ProbePassed;
                    summary = string.Concat(route.RouteLabel, ": probe passed (", outcome, "), route reopened with empty window");
                }
                else
                {
                    action = RouteBreakerStepAction.Judged;
                    summary = string.Format(
                        CultureInfo.InvariantCulture,
                        "{0}: {1} (window {2}/{3}, no-progress {4}, self-yield {5})",
                        route.RouteLabel,
                        outcome,
                        stepWindowCount,
                        settings.Window,
                        stepNp,
                        stepSy);
                }

                int snapWindowCount = why.Length > 0 ? 0 : stepWindowCount;
                int snapNp = why.Length > 0 ? 0 : stepNp;
                int snapSy = why.Length > 0 ? 0 : stepSy;
                double snapNpShare = why.Length > 0 ? 0.0 : stepNpShare;
                double snapSyShare = why.Length > 0 ? 0.0 : stepSyShare;

                RouteBreakerRouteState updatedSnapshot = CreateSnapshot(
                    route,
                    settings.Window,
                    entry.FinishedAt,
                    snapWindowCount,
                    snapNp,
                    snapSy,
                    snapNpShare,
                    snapSyShare);
                routeSnapshots[key] = updatedSnapshot;

                steps.Add(new RouteBreakerReplayStep
                {
                    StepIndex = steps.Count,
                    Timestamp = entry.FinishedAt,
                    Agent = agent,
                    Model = model,
                    RouteKey = key,
                    RouteLabel = route.RouteLabel,
                    Repo = row.Repo ?? string.Empty,
                    TicketId = row.Id ?? string.Empty,
                    Pass = row.Pass ?? string.Empty,
                    Outcome = outcome,
                    Action = action,
                    StatusAfter = updatedSnapshot.Status,
                    Why = why.Length > 0 ? why : route.Why,
                    Summary = summary,
                    HoldUntil = route.Until,
                    TripAt = route.TripAt,
                    WindowCount = stepWindowCount,
                    WindowCapacity = settings.Window,
                    NoProgressCount = stepNp,
                    SelfYieldCount = stepSy,
                    NoProgressShare = stepNpShare,
                    SelfYieldShare = stepSyShare,
                    RouteHeldPasses = route.HeldPasses,
                    RouteHeldMinutes = Math.Round(route.HeldMinutesExact),
                    TotalTripsSoFar = trips.Count,
                    TotalHeldPassesSoFar = heldPasses,
                    TotalHeldMinutesSoFar = Math.Round(heldMinutesExact),
                    RouteStatesAtStep = BuildOrderedSnapshotList(routeSnapshots)
                });
            }

            var finalStates = new List<RouteBreakerRouteState>(routes.Count);
            var finalByKey = new Dictionary<string, RouteBreakerRouteState>(routes.Count, StringComparer.Ordinal);
            int trippedCount = 0;
            int probingCount = 0;
            int openCount = 0;

            foreach (KeyValuePair<string, MutableRoute> kv in routes)
            {
                MutableRoute route = kv.Value;
                CountWindowOutcomes(route.Window, out int np, out int sy);
                double npShare = route.Window.Count > 0 ? (double)np / route.Window.Count : 0.0;
                double syShare = route.Window.Count > 0 ? (double)sy / route.Window.Count : 0.0;
                RouteBreakerRouteState snapshot = CreateSnapshot(
                    route,
                    settings.Window,
                    evalNow,
                    route.Window.Count,
                    np,
                    sy,
                    npShare,
                    syShare);

                finalStates.Add(snapshot);
                finalByKey[kv.Key] = snapshot;

                switch (snapshot.Status)
                {
                    case RouteBreakerStatus.Tripped:
                        trippedCount++;
                        break;
                    case RouteBreakerStatus.Probing:
                        probingCount++;
                        break;
                    default:
                        openCount++;
                        break;
                }
            }

            finalStates.Sort(CompareRouteStates);

            return new RouteBreakerReplayResult
            {
                Settings = settings,
                BreakerEnabled = settings.Enabled,
                EvaluatedAt = evalNow,
                LookbackSince = lookbackSince,
                NoProbe = noProbe,
                Routes = finalStates,
                RoutesByKey = finalByKey,
                Trips = trips,
                Steps = steps,
                HeldPasses = heldPasses,
                HeldMinutes = Math.Round(heldMinutesExact),
                HeldMinutesExact = heldMinutesExact,
                TrippedCount = trippedCount,
                ProbingCount = probingCount,
                OpenCount = openCount
            };
        }

        private static void CountWindowOutcomes(List<string> window, out int noProgressCount, out int selfYieldCount)
        {
            int np = 0;
            int sy = 0;
            for (int i = 0; i < window.Count; i++)
            {
                string outcome = window[i];
                if (IsNoProgressOutcome(outcome))
                {
                    np++;
                }
                else if (string.Equals(outcome, "self-yield", StringComparison.Ordinal))
                {
                    sy++;
                }
            }

            noProgressCount = np;
            selfYieldCount = sy;
        }

        private static RouteBreakerRouteState CreateSnapshot(
            MutableRoute route,
            int windowCapacity,
            DateTimeOffset asOf,
            int windowCount,
            int noProgressCount,
            int selfYieldCount,
            double noProgressShare,
            double selfYieldShare)
        {
            RouteBreakerStatus status;
            if (route.Until.HasValue && asOf < route.Until.Value)
            {
                status = RouteBreakerStatus.Tripped;
            }
            else if (route.Probing)
            {
                status = RouteBreakerStatus.Probing;
            }
            else
            {
                status = RouteBreakerStatus.Open;
            }

            return new RouteBreakerRouteState
            {
                Agent = route.Agent,
                Model = route.Model,
                RouteKey = route.RouteKey,
                RouteLabel = route.RouteLabel,
                Status = status,
                Why = route.Why,
                TripAt = route.TripAt,
                HoldUntil = route.Until,
                WindowCount = windowCount,
                WindowCapacity = windowCapacity,
                NoProgressCount = noProgressCount,
                SelfYieldCount = selfYieldCount,
                NoProgressShare = noProgressShare,
                SelfYieldShare = selfYieldShare,
                TripCount = route.TripCount,
                HeldPasses = route.HeldPasses,
                HeldMinutes = Math.Round(route.HeldMinutesExact),
                HeldMinutesExact = route.HeldMinutesExact,
                LastPassAt = route.LastPassAt
            };
        }

        private static RouteBreakerRouteState[] BuildOrderedSnapshotList(Dictionary<string, RouteBreakerRouteState> snapshots)
        {
            var list = new RouteBreakerRouteState[snapshots.Count];
            int idx = 0;
            foreach (RouteBreakerRouteState state in snapshots.Values)
            {
                list[idx++] = state;
            }

            Array.Sort(list, CompareRouteStates);
            return list;
        }

        private static int CompareRouteStates(RouteBreakerRouteState a, RouteBreakerRouteState b)
        {
            int rankA = GetStatusSortRank(a.Status);
            int rankB = GetStatusSortRank(b.Status);
            if (rankA != rankB)
            {
                return rankA.CompareTo(rankB);
            }

            return StringComparer.OrdinalIgnoreCase.Compare(a.RouteKey, b.RouteKey);
        }

        private static int GetStatusSortRank(RouteBreakerStatus status)
        {
            return status switch
            {
                RouteBreakerStatus.Tripped => 0,
                RouteBreakerStatus.Probing => 1,
                _ => 2
            };
        }
    }
}
