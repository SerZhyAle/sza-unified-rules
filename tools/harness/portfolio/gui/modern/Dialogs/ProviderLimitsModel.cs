#nullable enable
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using PQShell.Modern.State;
using PQShell.Modern.Tables;

namespace PQShell.Modern.Dialogs
{
    public sealed class ProviderPoolSnapshotItem
    {
        public string ProviderId { get; set; } = string.Empty;
        public string ProviderLabel { get; set; } = string.Empty;
        public string Agent { get; set; } = string.Empty;
        public int OrderPosition { get; set; }
        public bool HasRecord { get; set; }
        public string CostTier { get; set; } = string.Empty;
        public int MaxParallel { get; set; } = 1;
        public int LiveWorkers { get; set; }
        public List<string> ActiveTargets { get; set; } = new List<string>();
        public int LimitPollMinutes { get; set; } = 30;
        public int Ceiling { get; set; } = 100;
        public bool NoOpus { get; set; }
        public int ReservePercent { get; set; }
        public int ReserveMark { get; set; } = 100;
        public bool ReserveBlocked { get; set; }
        public bool Stopped { get; set; }
        public string StopLevel { get; set; } = string.Empty;
        public bool Held { get; set; }
        public DateTimeOffset? HoldUntil { get; set; }
        public string HoldKind { get; set; } = string.Empty;
        public string ResetSource { get; set; } = string.Empty;
        public DateTimeOffset? HoldWrittenAt { get; set; }
        public string HoldPass { get; set; } = string.Empty;
        public bool? CliFound { get; set; }
        public string CliNote { get; set; } = string.Empty;
        public double? WeeklyUsed { get; set; }
        public DateTimeOffset? WeeklyUntil { get; set; }
        public DateTimeOffset? WeeklyReadAt { get; set; }
        public bool WeeklyUnread { get; set; }
        public string WeeklyWhy { get; set; } = string.Empty;
        public int Passes24h { get; set; }
        public int LimitHits24h { get; set; }
        public double CostUsd24h { get; set; }
    }

    public sealed class ProviderLimitsSnapshot
    {
        public DateTimeOffset ReadAtUtc { get; set; } = DateTimeOffset.UtcNow;
        public List<ProviderPoolSnapshotItem> Pools { get; set; } = new List<ProviderPoolSnapshotItem>();
    }

    public sealed class ProviderPoolStateVerdict
    {
        public string Label { get; }
        public string NonColorCue { get; }
        public string ToneName { get; }
        public string DisplayWithCue => string.Concat(NonColorCue, " ", Label);

        public ProviderPoolStateVerdict(string label, string nonColorCue, string toneName)
        {
            Label = label;
            NonColorCue = nonColorCue;
            ToneName = toneName;
        }
    }

    public sealed class ProviderLimitsSummary
    {
        public string SummaryText { get; set; } = string.Empty;
        public string BadgeText { get; set; } = string.Empty;
        public string BadgeTone { get; set; } = "Neutral";
        public int ReadyCount { get; set; }
        public int BusyCount { get; set; }
        public int HeldCount { get; set; }
        public int MissingCount { get; set; }
    }

    public sealed class ProviderLimitsViewState
    {
        public double DetailsHeightUnits { get; set; } = ProviderLimitsController.DefaultDetailsHeightUnits;
        public bool AutoRefresh { get; set; } = true;
    }

    /// <summary>
    /// Pure-.NET controller for the modeless Subscriptions &amp; Limits window: local file snapshot
    /// loading, <c>pq agents -Json</c> merging, non-color state classification, details formatting,
    /// and persistent splitter/column/auto-refresh settings in <c>modern-ui-state.json</c>.
    /// </summary>
    public static class ProviderLimitsController
    {
        public const string ContextKey = OperationalDialogIds.ProviderLimits;
        public const string TableId = "provider-limits";
        public const string ListStateKey = ContextKey + "|" + TableId;
        public const string AutoRefreshFacetKey = "autoRefresh";
        public const double DefaultDetailsHeightUnits = 200.0;
        public const double MinDetailsHeightUnits = 96.0;
        public const double MaxDetailsHeightUnits = 600.0;

        private static readonly string[] KnownAgents =
        {
            "codex", "claude", "claude-api", "gemini-claude", "gemini", "zai", "mistral", "muse", "gemini-plan"
        };

        private static readonly Regex WorkerFilePattern = new Regex(
            @"^worker-(\d+)\.json$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex AgentStopPattern = new Regex(
            @"^STOP-agent__(.+)$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        public static IReadOnlyList<PqTableColumnMeta> CreateDefaultColumns()
        {
            return new[]
            {
                new PqTableColumnMeta { Id = "order", Header = "#", MinWidth = 40, MaxWidth = 80, DefaultWidth = 46, Priority = 1, Sortable = true },
                new PqTableColumnMeta { Id = "provider", Header = "Provider", Required = true, MinWidth = 110, MaxWidth = 320, DefaultWidth = 175, Priority = 1, Sortable = true },
                new PqTableColumnMeta { Id = "pool", Header = "Pool", MinWidth = 80, MaxWidth = 220, DefaultWidth = 105, Priority = 2, Sortable = true },
                new PqTableColumnMeta { Id = "plan", Header = "Plan", MinWidth = 75, MaxWidth = 180, DefaultWidth = 98, Priority = 3, Sortable = true },
                new PqTableColumnMeta { Id = "status", Header = "Status", MinWidth = 95, MaxWidth = 220, DefaultWidth = 135, Priority = 1, Sortable = true },
                new PqTableColumnMeta { Id = "limit", Header = "Limit / Quota", MinWidth = 110, MaxWidth = 280, DefaultWidth = 165, Priority = 2, Sortable = true },
                new PqTableColumnMeta { Id = "reset", Header = "Resets / Next check", MinWidth = 110, MaxWidth = 280, DefaultWidth = 165, Priority = 3, Sortable = true },
                new PqTableColumnMeta { Id = "workers", Header = "Workers", MinWidth = 60, MaxWidth = 120, DefaultWidth = 72, Priority = 4, Sortable = false },
                new PqTableColumnMeta { Id = "activity", Header = "Last 24h", MinWidth = 80, MaxWidth = 220, DefaultWidth = 120, Priority = 4, Sortable = false }
            };
        }

        public static double ClampDetailsHeightUnits(double value)
        {
            if (double.IsNaN(value) || double.IsInfinity(value) || value <= 0)
            {
                return DefaultDetailsHeightUnits;
            }
            return Math.Clamp(value, MinDetailsHeightUnits, MaxDetailsHeightUnits);
        }

        public static ProviderLimitsViewState LoadPersistedViewState(string? rootOverride = null)
        {
            ModernUiStateData data = ModernUiStateStore.Load(rootOverride);
            var view = new ProviderLimitsViewState();
            if (data.ListStates.TryGetValue(ListStateKey, out ListStateRecord? rec) && rec != null)
            {
                view.DetailsHeightUnits = ClampDetailsHeightUnits(rec.DetailsHeightUnits);
                if (rec.Facets != null && rec.Facets.TryGetValue(AutoRefreshFacetKey, out string? autoRaw))
                {
                    if (bool.TryParse(autoRaw, out bool autoVal))
                    {
                        view.AutoRefresh = autoVal;
                    }
                }
            }
            return view;
        }

        public static void SaveSplitterAndAutoRefresh(double detailsHeightUnits, bool autoRefresh, string? rootOverride = null)
        {
            ModernUiStateData data = ModernUiStateStore.Load(rootOverride);
            if (!data.ListStates.TryGetValue(ListStateKey, out ListStateRecord? rec) || rec == null)
            {
                rec = new ListStateRecord();
                data.ListStates[ListStateKey] = rec;
            }
            rec.DetailsHeightUnits = ClampDetailsHeightUnits(detailsHeightUnits);
            rec.Facets ??= new Dictionary<string, string>(StringComparer.Ordinal);
            rec.Facets[AutoRefreshFacetKey] = autoRefresh ? "true" : "false";
            ModernUiStateStore.Save(data, rootOverride);
        }

        public static ProviderPoolStateVerdict ClassifyPoolState(ProviderPoolSnapshotItem? pool)
        {
            if (pool == null)
            {
                return new ProviderPoolStateVerdict("Unknown", "[OFF]", "Neutral");
            }
            if (pool.CliFound.HasValue && !pool.CliFound.Value)
            {
                return new ProviderPoolStateVerdict("CLI missing", "[MISSING]", "Danger");
            }
            if (pool.Stopped)
            {
                string suffix = string.IsNullOrEmpty(pool.StopLevel) ? string.Empty : $" ({pool.StopLevel})";
                return new ProviderPoolStateVerdict("Stopped" + suffix, "[STOP]", "Warning");
            }
            if (pool.Held)
            {
                return new ProviderPoolStateVerdict("Limit reached", "[LIMIT]", "Warning");
            }
            if (pool.ReserveBlocked)
            {
                return new ProviderPoolStateVerdict("Owner reserve", "[RESERVE]", "Warning");
            }
            if (pool.OrderPosition <= 0)
            {
                return new ProviderPoolStateVerdict("Off", "[OFF]", "Neutral");
            }
            if (pool.LiveWorkers > 0)
            {
                return new ProviderPoolStateVerdict("Busy", "[BUSY]", "Info");
            }
            return new ProviderPoolStateVerdict("Ready", "[OK]", "Ok");
        }

        public static string FormatPlanLabel(string? costTier, string? agentName)
        {
            return (costTier ?? string.Empty).Trim().ToLowerInvariant() switch
            {
                "metered" => "API credits",
                "subscription" => "Subscription",
                "flat" => "Flat plan",
                _ => GetKnownProviderMeta(agentName ?? string.Empty).DefaultPlan
            };
        }

        public static string FormatCountdown(DateTimeOffset target, DateTimeOffset now)
        {
            TimeSpan remaining = target - now;
            if (remaining.TotalSeconds <= 0)
            {
                return "now";
            }
            int totalMinutes = (int)Math.Ceiling(remaining.TotalMinutes);
            if (totalMinutes < 60)
            {
                return $"in {totalMinutes.ToString(CultureInfo.InvariantCulture)}m";
            }
            int totalHours = (int)Math.Floor(remaining.TotalHours);
            int mins = (int)Math.Floor(remaining.TotalMinutes) % 60;
            if (totalHours < 24)
            {
                return $"in {totalHours.ToString(CultureInfo.InvariantCulture)}h {mins.ToString(CultureInfo.InvariantCulture)}m";
            }
            int days = (int)Math.Floor(remaining.TotalDays);
            int hrs = totalHours % 24;
            return $"in {days.ToString(CultureInfo.InvariantCulture)}d {hrs.ToString(CultureInfo.InvariantCulture)}h";
        }

        public static string FormatLimitCell(ProviderPoolSnapshotItem pool)
        {
            if (pool.Held)
            {
                if (string.Equals(pool.HoldKind, "probe", StringComparison.Ordinal))
                {
                    return "Spent (probing)";
                }
                return string.Equals(pool.ResetSource, "guessed", StringComparison.Ordinal)
                    ? "Spent (est. reset)"
                    : "Spent";
            }
            if (string.Equals(pool.Agent, "claude", StringComparison.Ordinal))
            {
                if (pool.ReserveBlocked)
                {
                    string usedTxt = pool.WeeklyUsed.HasValue
                        ? pool.WeeklyUsed.Value.ToString("0.#", CultureInfo.InvariantCulture)
                        : "?";
                    return $"Week {usedTxt}%, {pool.ReservePercent}% kept";
                }
                if (pool.WeeklyUsed.HasValue)
                {
                    string reserveSuffix = pool.ReservePercent > 0 ? $" (keep {pool.ReservePercent}%)" : string.Empty;
                    return $"Week {pool.WeeklyUsed.Value.ToString("0.#", CultureInfo.InvariantCulture)}%{reserveSuffix}";
                }
                if (pool.WeeklyUnread)
                {
                    return "Week unread";
                }
            }
            if (pool.CliFound.HasValue && !pool.CliFound.Value)
            {
                return "Unavailable";
            }
            return "No active hold";
        }

        public static string FormatResetCell(ProviderPoolSnapshotItem pool, DateTimeOffset nowUtc)
        {
            if (pool.Held && pool.HoldUntil.HasValue)
            {
                return $"{pool.HoldUntil.Value.ToLocalTime().ToString("MM-dd HH:mm", CultureInfo.InvariantCulture)} ({FormatCountdown(pool.HoldUntil.Value, nowUtc)})";
            }
            if (string.Equals(pool.Agent, "claude", StringComparison.Ordinal) && pool.WeeklyUntil.HasValue)
            {
                return $"{pool.WeeklyUntil.Value.ToLocalTime().ToString("MM-dd HH:mm", CultureInfo.InvariantCulture)} ({FormatCountdown(pool.WeeklyUntil.Value, nowUtc)})";
            }
            return "-";
        }

        public static string FormatActivityCell(ProviderPoolSnapshotItem pool)
        {
            if (pool.Passes24h == 0 && pool.LimitHits24h == 0)
            {
                return "-";
            }
            string text = $"{pool.Passes24h.ToString(CultureInfo.InvariantCulture)}p";
            if (pool.LimitHits24h > 0)
            {
                text += $", {pool.LimitHits24h.ToString(CultureInfo.InvariantCulture)} lim";
            }
            if (pool.CostUsd24h > 0)
            {
                text += $" ${pool.CostUsd24h.ToString("0.00", CultureInfo.InvariantCulture)}";
            }
            return text;
        }

        public static string FormatPoolDetails(ProviderPoolSnapshotItem? pool, DateTimeOffset nowUtc)
        {
            if (pool == null)
            {
                return "Select a provider pool row to inspect its subscription, hold, and activity details.";
            }

            ProviderPoolStateVerdict verdict = ClassifyPoolState(pool);
            var sb = new StringBuilder();
            sb.AppendLine($"Provider:   {pool.ProviderLabel} ({pool.ProviderId})");
            string orderText = pool.OrderPosition > 0 ? pool.OrderPosition.ToString(CultureInfo.InvariantCulture) : "off";
            sb.AppendLine($"Pool:       {pool.Agent}   |   Order: {orderText}   |   Ceiling: {pool.Ceiling.ToString(CultureInfo.InvariantCulture)}");
            sb.AppendLine($"Plan:       {FormatPlanLabel(pool.CostTier, pool.Agent)}");
            sb.AppendLine($"Status:     {verdict.DisplayWithCue}");

            if (pool.CliFound.HasValue)
            {
                if (pool.CliFound.Value)
                {
                    sb.AppendLine("CLI:        installed and ready");
                }
                else
                {
                    string hint = string.IsNullOrEmpty(pool.CliNote) ? "not found" : ProvidersController.ExtractInstallHint(pool.CliNote);
                    sb.AppendLine($"CLI:        missing - {hint}");
                }
            }

            if (pool.Stopped)
            {
                string lvl = string.IsNullOrEmpty(pool.StopLevel) ? "pass" : pool.StopLevel;
                sb.AppendLine($"Stop flag:  active (level: {lvl})");
            }

            if (pool.Held)
            {
                string kindText = string.Equals(pool.HoldKind, "probe", StringComparison.Ordinal)
                    ? "probe hold (no reset time given)"
                    : "reset hold";
                string src = string.IsNullOrEmpty(pool.ResetSource) ? "unknown" : pool.ResetSource;
                sb.AppendLine($"Hold:       {kindText} (source: {src})");
                if (pool.HoldUntil.HasValue)
                {
                    sb.AppendLine($"Back at:    {pool.HoldUntil.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)} ({FormatCountdown(pool.HoldUntil.Value, nowUtc)})");
                }
                if (pool.HoldWrittenAt.HasValue)
                {
                    sb.AppendLine($"Written:    {pool.HoldWrittenAt.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)}");
                }
                if (!string.IsNullOrEmpty(pool.HoldPass))
                {
                    sb.AppendLine($"Pass:       {pool.HoldPass}");
                }
                sb.AppendLine($"Poll wait:  {pool.LimitPollMinutes.ToString(CultureInfo.InvariantCulture)} min");
            }

            if (string.Equals(pool.Agent, "claude", StringComparison.Ordinal))
            {
                sb.AppendLine();
                string weekLine;
                if (pool.WeeklyUsed.HasValue)
                {
                    string resetTxt = pool.WeeklyUntil.HasValue
                        ? $"{pool.WeeklyUntil.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)} ({FormatCountdown(pool.WeeklyUntil.Value, nowUtc)})"
                        : "unknown";
                    weekLine = $"{pool.WeeklyUsed.Value.ToString("0.#", CultureInfo.InvariantCulture)}% used, resets {resetTxt}";
                }
                else if (pool.WeeklyUnread)
                {
                    weekLine = $"not read ({ProviderRoutesController.FormatWeeklyUnreadReason(pool.WeeklyWhy)})";
                }
                else
                {
                    weekLine = "no cached reading yet (click Check Claude week)";
                }
                sb.AppendLine($"Weekly:     {weekLine}");
                if (pool.WeeklyReadAt.HasValue)
                {
                    int ageMin = Math.Max(0, (int)Math.Floor((nowUtc - pool.WeeklyReadAt.Value).TotalMinutes));
                    sb.AppendLine($"Read at:    {pool.WeeklyReadAt.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)} ({ageMin.ToString(CultureInfo.InvariantCulture)} min ago)");
                }
                string reserveTxt = pool.ReservePercent > 0
                    ? $"{pool.ReservePercent.ToString(CultureInfo.InvariantCulture)}% kept for you (robots stop at {pool.ReserveMark.ToString(CultureInfo.InvariantCulture)}%)"
                    : "off";
                sb.AppendLine($"Reserve:    {reserveTxt}   |   No Opus: {(pool.NoOpus ? "on" : "off")}");
            }

            sb.AppendLine();
            string workersText = pool.HasRecord
                ? $"{pool.LiveWorkers.ToString(CultureInfo.InvariantCulture)} / {pool.MaxParallel.ToString(CultureInfo.InvariantCulture)}"
                : pool.LiveWorkers.ToString(CultureInfo.InvariantCulture);
            if (pool.ActiveTargets.Count > 0)
            {
                workersText += $" ({string.Join(", ", pool.ActiveTargets)})";
            }
            sb.AppendLine($"Workers:    {workersText}");
            string costTxt = pool.CostUsd24h > 0
                ? $"  (${pool.CostUsd24h.ToString("0.00", CultureInfo.InvariantCulture)})"
                : string.Empty;
            sb.AppendLine($"Last 24h:   {pool.Passes24h.ToString(CultureInfo.InvariantCulture)} pass(es), {pool.LimitHits24h.ToString(CultureInfo.InvariantCulture)} limit hit(s){costTxt}");
            return sb.ToString().TrimEnd();
        }

        public static ProviderLimitsSummary BuildSummary(ProviderLimitsSnapshot? snapshot)
        {
            var summary = new ProviderLimitsSummary();
            if (snapshot == null || snapshot.Pools.Count == 0)
            {
                summary.SummaryText = "No providers configured.";
                summary.BadgeText = "[OFF] No providers";
                summary.BadgeTone = "Neutral";
                return summary;
            }

            string claudeWeeklySnippet = string.Empty;
            foreach (ProviderPoolSnapshotItem pool in snapshot.Pools)
            {
                ProviderPoolStateVerdict verdict = ClassifyPoolState(pool);
                if (verdict.Label == "Ready")
                {
                    summary.ReadyCount++;
                }
                else if (verdict.Label == "Busy")
                {
                    summary.ReadyCount++;
                    summary.BusyCount++;
                }
                else if (verdict.Label == "Limit reached" || verdict.Label == "Owner reserve")
                {
                    summary.HeldCount++;
                }
                else if (verdict.Label == "CLI missing")
                {
                    summary.MissingCount++;
                }

                if (string.Equals(pool.Agent, "claude", StringComparison.Ordinal) && pool.WeeklyUsed.HasValue)
                {
                    claudeWeeklySnippet = $"  |  Claude week: {pool.WeeklyUsed.Value.ToString("0.#", CultureInfo.InvariantCulture)}%";
                }
            }

            summary.SummaryText = $"{summary.ReadyCount} ready ({summary.BusyCount} busy)  |  {summary.HeldCount} held  |  {summary.MissingCount} CLI missing{claudeWeeklySnippet}";
            if (summary.ReadyCount == 0 && summary.HeldCount > 0)
            {
                summary.BadgeTone = "Danger";
                summary.BadgeText = "[LIMIT] All active pools limited";
            }
            else if (summary.MissingCount > 0 || summary.HeldCount > 0)
            {
                summary.BadgeTone = "Warning";
                summary.BadgeText = $"[WARN] {summary.HeldCount} limited, {summary.ReadyCount} ready";
            }
            else
            {
                summary.BadgeTone = "Ok";
                summary.BadgeText = $"[OK] {summary.ReadyCount} pool(s) ready";
            }
            return summary;
        }

        public static ProviderLimitsSnapshot LoadLocalSnapshot(string portfolioRoot, DateTimeOffset? nowUtc = null)
        {
            DateTimeOffset now = nowUtc ?? DateTimeOffset.UtcNow;
            var snapshot = new ProviderLimitsSnapshot { ReadAtUtc = now };
            if (string.IsNullOrWhiteSpace(portfolioRoot) || !Directory.Exists(portfolioRoot))
            {
                return snapshot;
            }

            string root = Path.GetFullPath(portfolioRoot);
            var agentOrder = new List<string>();
            var rawByName = new Dictionary<string, RawAgentRecord>(StringComparer.Ordinal);
            ReadRegistryAgents(root, agentOrder, rawByName);
            ReadProvidersOverlay(root, rawByName);

            Dictionary<string, string> agentStops = ReadAgentStops(root);
            Dictionary<string, List<string>> liveByAgent = ReadLiveWorkersByAgent(root);
            WeeklyCacheReading weekly = ReadClaudeWeeklyCache(root);

            var orderedNames = new List<string>();
            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (string n in agentOrder)
            {
                if (seen.Add(n)) orderedNames.Add(n);
            }
            foreach (string n in rawByName.Keys)
            {
                if (seen.Add(n)) orderedNames.Add(n);
            }
            foreach (string n in KnownAgents)
            {
                if (seen.Add(n)) orderedNames.Add(n);
            }

            var byAgent = new Dictionary<string, ProviderPoolSnapshotItem>(StringComparer.Ordinal);
            foreach (string name in orderedNames)
            {
                ProviderMetaInfo meta = GetKnownProviderMeta(name);
                bool hasRec = rawByName.TryGetValue(name, out RawAgentRecord? raw);
                int orderPos = agentOrder.IndexOf(name) + 1;
                int reservePct = hasRec ? raw!.ReservePercent : 0;

                var pool = new ProviderPoolSnapshotItem
                {
                    ProviderId = hasRec && !string.IsNullOrEmpty(raw!.ProviderId) ? raw.ProviderId : meta.ProviderId,
                    ProviderLabel = hasRec && !string.IsNullOrEmpty(raw!.ProviderLabel) ? raw.ProviderLabel : meta.ProviderLabel,
                    Agent = name,
                    OrderPosition = orderPos,
                    HasRecord = hasRec,
                    CostTier = hasRec ? raw!.CostTier : string.Empty,
                    MaxParallel = hasRec ? raw!.MaxParallel : 1,
                    LimitPollMinutes = hasRec ? raw!.LimitPollMinutes : 30,
                    Ceiling = hasRec ? raw!.Ceiling : 100,
                    NoOpus = hasRec && raw!.NoOpus,
                    ReservePercent = reservePct,
                    ReserveMark = 100 - reservePct
                };

                if (liveByAgent.TryGetValue(name, out List<string>? targets))
                {
                    pool.LiveWorkers = targets.Count;
                    pool.ActiveTargets = targets;
                }
                if (agentStops.TryGetValue(name, out string? stopLevel))
                {
                    pool.Stopped = true;
                    pool.StopLevel = stopLevel;
                }

                ApplyHoldFile(root, pool, now);

                if (string.Equals(name, "claude", StringComparison.Ordinal) && weekly.HasCache)
                {
                    pool.WeeklyReadAt = weekly.ReadAt;
                    if (weekly.Ok)
                    {
                        pool.WeeklyUsed = weekly.Used;
                        pool.WeeklyUntil = weekly.ResetsAt;
                        pool.WeeklyUnread = false;
                        pool.WeeklyWhy = string.Empty;
                        if (pool.ReservePercent > 0
                            && weekly.Used.HasValue
                            && weekly.ResetsAt.HasValue
                            && weekly.Used.Value >= pool.ReserveMark
                            && weekly.ResetsAt.Value > now)
                        {
                            pool.ReserveBlocked = true;
                        }
                    }
                    else
                    {
                        pool.WeeklyUnread = true;
                        pool.WeeklyWhy = weekly.Why;
                    }
                }

                byAgent[name] = pool;
                snapshot.Pools.Add(pool);
            }

            Populate24hAgentStats(root, byAgent, now);
            SortPools(snapshot.Pools);
            return snapshot;
        }

        public static ProviderLimitsSnapshot MergeAgentsJson(ProviderLimitsSnapshot? snapshot, string? agentsJson)
        {
            ProviderLimitsSnapshot target = snapshot ?? new ProviderLimitsSnapshot();
            if (string.IsNullOrWhiteSpace(agentsJson))
            {
                return target;
            }

            var byAgent = target.Pools
                .GroupBy(p => p.Agent, StringComparer.Ordinal)
                .ToDictionary(g => g.Key, g => g.First(), StringComparer.Ordinal);

            using JsonDocument doc = JsonDocument.Parse(agentsJson.Trim());
            if (doc.RootElement.ValueKind != JsonValueKind.Array)
            {
                return target;
            }

            foreach (JsonElement item in doc.RootElement.EnumerateArray())
            {
                string provId = JsonHelpers.GetString(item, "id");
                string provLabel = JsonHelpers.GetString(item, "label");
                bool cliFound = JsonHelpers.GetBool(item, "cliFound", false);
                string cliNote = JsonHelpers.GetString(item, "cliNote");

                bool hasReserve = item.TryGetProperty("reserve", out JsonElement reserveEl)
                    && reserveEl.ValueKind == JsonValueKind.Object;

                if (item.TryGetProperty("pools", out JsonElement poolsEl) && poolsEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement pe in poolsEl.EnumerateArray())
                    {
                        string agentName = JsonHelpers.GetString(pe, "agent");
                        if (string.IsNullOrEmpty(agentName)) continue;

                        if (!byAgent.TryGetValue(agentName, out ProviderPoolSnapshotItem? pool))
                        {
                            pool = new ProviderPoolSnapshotItem { Agent = agentName };
                            byAgent[agentName] = pool;
                            target.Pools.Add(pool);
                        }
                        if (!string.IsNullOrEmpty(provId)) pool.ProviderId = provId;
                        if (!string.IsNullOrEmpty(provLabel)) pool.ProviderLabel = provLabel;
                        pool.CliFound = cliFound;
                        pool.CliNote = cliNote;
                        pool.HasRecord = JsonHelpers.GetBool(pe, "record", pool.HasRecord);
                        pool.OrderPosition = JsonHelpers.GetInt(pe, "orderPosition", pool.OrderPosition);
                        string ct = JsonHelpers.GetString(pe, "costTier");
                        if (!string.IsNullOrEmpty(ct)) pool.CostTier = ct;
                        int mp = JsonHelpers.GetInt(pe, "maxParallel", pool.MaxParallel);
                        if (mp >= 0) pool.MaxParallel = mp;
                        pool.LiveWorkers = JsonHelpers.GetInt(pe, "liveWorkers", pool.LiveWorkers);
                        pool.Stopped = JsonHelpers.GetBool(pe, "stopped", pool.Stopped);
                        pool.StopLevel = JsonHelpers.GetString(pe, "stopLevel");
                        pool.Held = JsonHelpers.GetBool(pe, "held", false);
                        pool.HoldUntil = pool.Held ? JsonHelpers.ParseOptionalIso(JsonHelpers.GetString(pe, "holdUntil")) : null;
                        pool.HoldKind = pool.Held ? JsonHelpers.GetString(pe, "holdKind") : string.Empty;
                        pool.ResetSource = pool.Held ? JsonHelpers.GetString(pe, "resetSource") : string.Empty;
                        pool.HoldWrittenAt = pool.Held ? JsonHelpers.ParseOptionalIso(JsonHelpers.GetString(pe, "holdWrittenAt")) : null;
                        pool.HoldPass = pool.Held ? JsonHelpers.GetString(pe, "holdPass") : string.Empty;
                        int pollMin = JsonHelpers.GetInt(pe, "limitPollMinutes", pool.LimitPollMinutes);
                        if (pollMin > 0) pool.LimitPollMinutes = pollMin;
                        pool.Ceiling = JsonHelpers.GetInt(pe, "ceiling", pool.Ceiling);
                        pool.NoOpus = JsonHelpers.GetBool(pe, "noOpus", pool.NoOpus);
                        if (hasReserve && string.Equals(agentName, "claude", StringComparison.Ordinal))
                        {
                            ApplyReserveJson(pool, reserveEl);
                        }
                    }
                }
                else
                {
                    string fallbackAgent = JsonHelpers.GetString(item, "agent");
                    if (string.IsNullOrEmpty(fallbackAgent)) continue;
                    if (!byAgent.TryGetValue(fallbackAgent, out ProviderPoolSnapshotItem? pool))
                    {
                        pool = new ProviderPoolSnapshotItem { Agent = fallbackAgent };
                        byAgent[fallbackAgent] = pool;
                        target.Pools.Add(pool);
                    }
                    if (!string.IsNullOrEmpty(provId)) pool.ProviderId = provId;
                    if (!string.IsNullOrEmpty(provLabel)) pool.ProviderLabel = provLabel;
                    pool.CliFound = cliFound;
                    pool.CliNote = cliNote;
                    pool.HasRecord = JsonHelpers.GetBool(item, "record", pool.HasRecord);
                    pool.Held = JsonHelpers.GetBool(item, "held", false);
                    pool.HoldUntil = pool.Held ? JsonHelpers.ParseOptionalIso(JsonHelpers.GetString(item, "holdUntil")) : null;
                    pool.HoldKind = pool.Held ? JsonHelpers.GetString(item, "holdKind") : string.Empty;
                    if (hasReserve && string.Equals(fallbackAgent, "claude", StringComparison.Ordinal))
                    {
                        ApplyReserveJson(pool, reserveEl);
                    }
                }
            }

            SortPools(target.Pools);
            return target;
        }

        private static void ApplyReserveJson(ProviderPoolSnapshotItem pool, JsonElement reserveEl)
        {
            pool.ReserveBlocked = JsonHelpers.GetBool(reserveEl, "blocked", pool.ReserveBlocked);
            pool.ReservePercent = JsonHelpers.GetInt(reserveEl, "percent", pool.ReservePercent);
            pool.ReserveMark = JsonHelpers.GetInt(reserveEl, "mark", 100 - pool.ReservePercent);
            if (reserveEl.TryGetProperty("used", out JsonElement usedEl) && usedEl.ValueKind == JsonValueKind.Number && usedEl.TryGetDouble(out double usedVal))
            {
                pool.WeeklyUsed = usedVal;
            }
            DateTimeOffset? until = JsonHelpers.ParseOptionalIso(JsonHelpers.GetString(reserveEl, "until"));
            if (until.HasValue)
            {
                pool.WeeklyUntil = until;
            }
            pool.WeeklyUnread = JsonHelpers.GetBool(reserveEl, "unread", false);
            pool.WeeklyWhy = JsonHelpers.GetString(reserveEl, "why");
        }

        private static void ReadRegistryAgents(
            string root,
            List<string> agentOrder,
            Dictionary<string, RawAgentRecord> rawByName)
        {
            string reposPath = Path.Combine(root, "repos.json");
            string legacyPath = Path.Combine(root, "registry.json");
            string? path = File.Exists(reposPath) ? reposPath : (File.Exists(legacyPath) ? legacyPath : null);
            if (path == null) return;

            try
            {
                using JsonDocument doc = JsonDocument.Parse(JsonHelpers.ReadSharedText(path));
                if (doc.RootElement.ValueKind != JsonValueKind.Object) return;
                JsonElement el = doc.RootElement;

                if (el.TryGetProperty("agentOrder", out JsonElement orderEl) && orderEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement item in orderEl.EnumerateArray())
                    {
                        if (item.ValueKind == JsonValueKind.String)
                        {
                            string n = item.GetString() ?? string.Empty;
                            if (!string.IsNullOrWhiteSpace(n)) agentOrder.Add(n);
                        }
                    }
                }
                if (el.TryGetProperty("agents", out JsonElement agentsEl) && agentsEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement a in agentsEl.EnumerateArray())
                    {
                        ParseRawAgent(a, rawByName);
                    }
                }
            }
            catch
            {
                // Best-effort read of registry.
            }
        }

        private static void ReadProvidersOverlay(string root, Dictionary<string, RawAgentRecord> rawByName)
        {
            string path = Path.Combine(root, "providers.json");
            if (!File.Exists(path)) return;
            try
            {
                using JsonDocument doc = JsonDocument.Parse(JsonHelpers.ReadSharedText(path));
                JsonElement el = doc.RootElement;
                if (el.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement item in el.EnumerateArray()) ParseRawAgent(item, rawByName);
                }
                else if (el.ValueKind == JsonValueKind.Object)
                {
                    if (el.TryGetProperty("providers", out JsonElement provEl) && provEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement item in provEl.EnumerateArray()) ParseRawAgent(item, rawByName);
                    }
                    if (el.TryGetProperty("agents", out JsonElement agEl) && agEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement item in agEl.EnumerateArray()) ParseRawAgent(item, rawByName);
                    }
                }
            }
            catch
            {
                // Best-effort read of providers overlay.
            }
        }

        private static void ParseRawAgent(JsonElement el, Dictionary<string, RawAgentRecord> target)
        {
            if (el.ValueKind != JsonValueKind.Object) return;
            string name = JsonHelpers.GetString(el, "name");
            if (string.IsNullOrWhiteSpace(name)) name = JsonHelpers.GetString(el, "agent");
            if (string.IsNullOrWhiteSpace(name)) return;

            bool noOpus = string.Equals(name, "claude", StringComparison.Ordinal) && JsonHelpers.GetBool(el, "noOpus", false);
            int maxParallel = JsonHelpers.GetInt(el, "maxParallel", 1);
            int poll = JsonHelpers.GetInt(el, "limitPollMinutes", 30);
            int reserve = Math.Clamp(JsonHelpers.GetInt(el, "weeklyReservePercent", 0), 0, 95);
            int ceiling = ComputeCeiling(el, noOpus);

            target[name] = new RawAgentRecord
            {
                Name = name,
                ProviderId = JsonHelpers.GetString(el, "providerId"),
                ProviderLabel = JsonHelpers.GetString(el, "label"),
                CostTier = JsonHelpers.GetString(el, "costTier"),
                MaxParallel = maxParallel > 0 ? maxParallel : 1,
                LimitPollMinutes = poll > 0 ? poll : 30,
                ReservePercent = reserve,
                NoOpus = noOpus,
                Ceiling = ceiling
            };
        }

        private static int ComputeCeiling(JsonElement agentEl, bool noOpus)
        {
            if (!agentEl.TryGetProperty("routes", out JsonElement routesEl) || routesEl.ValueKind != JsonValueKind.Array)
            {
                return 100;
            }
            int total = 0;
            bool hasKept = false;
            int lastMax = 100;
            foreach (JsonElement row in routesEl.EnumerateArray())
            {
                total++;
                string model = JsonHelpers.GetString(row, "model");
                if (noOpus && model.IndexOf("opus", StringComparison.OrdinalIgnoreCase) >= 0) continue;
                hasKept = true;
                lastMax = JsonHelpers.GetInt(row, "max", 100);
            }
            if (total == 0) return 100;
            return hasKept ? lastMax : -1;
        }

        private static Dictionary<string, string> ReadAgentStops(string root)
        {
            var result = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (string file in PqFileEngineBridge.ListFiles(root, "STOP-agent__*"))
            {
                Match m = AgentStopPattern.Match(Path.GetFileName(file));
                if (!m.Success) continue;
                string level = "pass";
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(JsonHelpers.ReadSharedText(file));
                    string parsed = JsonHelpers.GetString(doc.RootElement, "level");
                    if (parsed == "drain" || parsed == "pass" || parsed == "halt" || parsed == "kill")
                    {
                        level = parsed;
                    }
                }
                catch
                {
                    // Default to pass level on unreadable stop file.
                }
                result[m.Groups[1].Value] = level;
            }
            return result;
        }

        private static Dictionary<string, List<string>> ReadLiveWorkersByAgent(string root)
        {
            var result = new Dictionary<string, List<string>>(StringComparer.Ordinal);
            string runDir = Path.Combine(root, "run");
            string[] files = Directory.Exists(runDir)
                ? PqFileEngineBridge.ListFiles(runDir, "worker-*.json")
                : PqFileEngineBridge.ListFiles(root, "worker-*.json");

            foreach (string file in files)
            {
                Match m = WorkerFilePattern.Match(Path.GetFileName(file));
                if (!m.Success) continue;
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(JsonHelpers.ReadSharedText(file));
                    JsonElement el = doc.RootElement;
                    int pid = JsonHelpers.GetInt(el, "pid", 0);
                    string startedAt = JsonHelpers.GetString(el, "startedAt");
                    if (!IsPidAlive(pid, startedAt)) continue;

                    string agent = JsonHelpers.GetString(el, "agent");
                    if (string.IsNullOrEmpty(agent)) agent = JsonHelpers.GetString(el, "carryAgent");
                    if (string.IsNullOrWhiteSpace(agent)) continue;

                    string repo = JsonHelpers.GetString(el, "repository");
                    string ticket = JsonHelpers.GetString(el, "ticket");
                    string drain = JsonHelpers.GetString(el, "drainCarry");
                    string target = !string.IsNullOrEmpty(repo) && !string.IsNullOrEmpty(ticket)
                        ? $"{repo}:{ticket}"
                        : (!string.IsNullOrEmpty(drain) ? drain : $"slot {m.Groups[1].Value}");

                    if (!result.TryGetValue(agent, out List<string>? list))
                    {
                        list = new List<string>();
                        result[agent] = list;
                    }
                    list.Add(target);
                }
                catch
                {
                    // Skip unreadable worker file.
                }
            }
            return result;
        }

        private static bool IsPidAlive(int pid, string startedAt)
        {
            if (pid <= 0) return false;
            try
            {
                using Process proc = Process.GetProcessById(pid);
                if (proc.HasExited) return false;
                if (string.IsNullOrWhiteSpace(startedAt)) return true;
                string actual = proc.StartTime.ToUniversalTime().ToString("o", CultureInfo.InvariantCulture);
                return string.Equals(actual, startedAt, StringComparison.Ordinal);
            }
            catch
            {
                return false;
            }
        }

        private static void ApplyHoldFile(string root, ProviderPoolSnapshotItem pool, DateTimeOffset nowUtc)
        {
            string holdFile = Path.Combine(root, "holds", pool.Agent + ".json");
            if (!File.Exists(holdFile)) return;
            try
            {
                using JsonDocument doc = JsonDocument.Parse(JsonHelpers.ReadSharedText(holdFile));
                if (doc.RootElement.ValueKind != JsonValueKind.Object) return;
                JsonElement hr = doc.RootElement;
                DateTimeOffset? untilDt = JsonHelpers.ParseOptionalIso(JsonHelpers.GetString(hr, "until"));
                DateTimeOffset? writtenDt = JsonHelpers.ParseOptionalIso(JsonHelpers.GetString(hr, "writtenAt"));
                string resetSrc = JsonHelpers.GetString(hr, "resetSource");
                if (resetSrc != "log" && resetSrc != "guessed")
                {
                    resetSrc = untilDt.HasValue ? "log" : "guessed";
                }

                if (untilDt.HasValue && untilDt.Value > nowUtc)
                {
                    pool.Held = true;
                    pool.HoldUntil = untilDt;
                    pool.HoldKind = "resets";
                    pool.ResetSource = resetSrc;
                    pool.HoldWrittenAt = writtenDt;
                    pool.HoldPass = JsonHelpers.GetString(hr, "pass");
                }
                else if (!untilDt.HasValue && writtenDt.HasValue)
                {
                    DateTimeOffset probeAt = writtenDt.Value.AddMinutes(pool.LimitPollMinutes);
                    if (probeAt > nowUtc || pool.LiveWorkers > 0)
                    {
                        pool.Held = true;
                        pool.HoldUntil = probeAt;
                        pool.HoldKind = "probe";
                        pool.ResetSource = resetSrc;
                        pool.HoldWrittenAt = writtenDt;
                        pool.HoldPass = JsonHelpers.GetString(hr, "pass");
                    }
                }
            }
            catch
            {
                // Ignore unreadable hold file.
            }
        }

        private static WeeklyCacheReading ReadClaudeWeeklyCache(string root)
        {
            string cachePath = Path.Combine(root, "run", "claude-weekly.json");
            if (!File.Exists(cachePath))
            {
                return default;
            }
            try
            {
                using JsonDocument doc = JsonDocument.Parse(JsonHelpers.ReadSharedText(cachePath));
                if (doc.RootElement.ValueKind != JsonValueKind.Object) return default;
                JsonElement r = doc.RootElement;
                bool ok = JsonHelpers.GetBool(r, "ok", false);
                string why = JsonHelpers.GetString(r, "why");
                long readUnix = JsonHelpers.GetLong(r, "readAtUnix", 0);
                DateTimeOffset? readAt = readUnix > 0 ? DateTimeOffset.FromUnixTimeSeconds(readUnix) : null;
                double? used = null;
                DateTimeOffset? resetsAt = null;
                if (ok)
                {
                    if (r.TryGetProperty("used", out JsonElement usedEl) && usedEl.ValueKind == JsonValueKind.Number && usedEl.TryGetDouble(out double uv))
                    {
                        used = uv;
                    }
                    long resetUnix = JsonHelpers.GetLong(r, "resetsAtUnix", 0);
                    if (resetUnix > 0) resetsAt = DateTimeOffset.FromUnixTimeSeconds(resetUnix);
                }
                return new WeeklyCacheReading(true, ok, used, resetsAt, readAt, why);
            }
            catch
            {
                return default;
            }
        }

        private static void Populate24hAgentStats(
            string root,
            Dictionary<string, ProviderPoolSnapshotItem> byAgent,
            DateTimeOffset nowUtc)
        {
            string runsFile = Path.Combine(root, "runs.jsonl");
            if (!File.Exists(runsFile)) return;
            DateTimeOffset cutoff = nowUtc.AddHours(-24);
            string[] lines;
            try
            {
                lines = JsonHelpers.ReadTailLines(runsFile, 256 * 1024);
            }
            catch
            {
                return;
            }

            foreach (string raw in lines)
            {
                string line = raw.Trim();
                if (line.Length == 0) continue;
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(line);
                    JsonElement r = doc.RootElement;
                    string agent = JsonHelpers.GetString(r, "agent");
                    if (string.IsNullOrEmpty(agent) || !byAgent.TryGetValue(agent, out ProviderPoolSnapshotItem? pool)) continue;
                    DateTimeOffset? fin = JsonHelpers.ParseOptionalIso(JsonHelpers.GetString(r, "finishedAt"));
                    if (!fin.HasValue || fin.Value < cutoff) continue;
                    pool.Passes24h++;
                    if (string.Equals(JsonHelpers.GetString(r, "outcome"), "limit-hit", StringComparison.OrdinalIgnoreCase))
                    {
                        pool.LimitHits24h++;
                    }
                    if (r.TryGetProperty("costUsd", out JsonElement costEl) && costEl.ValueKind == JsonValueKind.Number && costEl.TryGetDouble(out double cv) && cv >= 0)
                    {
                        pool.CostUsd24h += cv;
                    }
                }
                catch
                {
                    // Ignore malformed JSONL line.
                }
            }
        }

        private static void SortPools(List<ProviderPoolSnapshotItem> pools)
        {
            pools.Sort((a, b) =>
            {
                int ao = a.OrderPosition > 0 ? a.OrderPosition : int.MaxValue;
                int bo = b.OrderPosition > 0 ? b.OrderPosition : int.MaxValue;
                int cmp = ao.CompareTo(bo);
                return cmp != 0 ? cmp : string.Compare(a.Agent, b.Agent, StringComparison.OrdinalIgnoreCase);
            });
        }

        private static ProviderMetaInfo GetKnownProviderMeta(string agentName)
        {
            return (agentName ?? string.Empty).Trim() switch
            {
                "codex" => new ProviderMetaInfo("openai", "OpenAI (Codex)", "Subscription"),
                "claude" => new ProviderMetaInfo("anthropic", "Anthropic (Claude)", "Subscription"),
                "claude-api" => new ProviderMetaInfo("anthropic-api", "Anthropic API credits (Claude)", "API credits"),
                "gemini" => new ProviderMetaInfo("gemini", "Google (Gemini)", "Subscription"),
                "gemini-claude" => new ProviderMetaInfo("gemini", "Google (Gemini)", "Subscription"),
                "gemini-plan" => new ProviderMetaInfo("gemini", "Google (Gemini)", "Subscription"),
                "zai" => new ProviderMetaInfo("zai", "z.ai (GLM)", "Flat plan"),
                "mistral" => new ProviderMetaInfo("mistral", "Mistral (Vibe, GLM)", "Flat plan"),
                "muse" => new ProviderMetaInfo("meta", "Meta (Muse Code)", "Subscription"),
                _ => new ProviderMetaInfo((agentName ?? string.Empty).Trim(), (agentName ?? string.Empty).Trim(), "Unknown")
            };
        }

        private readonly struct ProviderMetaInfo
        {
            public string ProviderId { get; }
            public string ProviderLabel { get; }
            public string DefaultPlan { get; }

            public ProviderMetaInfo(string providerId, string providerLabel, string defaultPlan)
            {
                ProviderId = providerId;
                ProviderLabel = providerLabel;
                DefaultPlan = defaultPlan;
            }
        }

        private readonly struct WeeklyCacheReading
        {
            public bool HasCache { get; }
            public bool Ok { get; }
            public double? Used { get; }
            public DateTimeOffset? ResetsAt { get; }
            public DateTimeOffset? ReadAt { get; }
            public string Why { get; }

            public WeeklyCacheReading(bool hasCache, bool ok, double? used, DateTimeOffset? resetsAt, DateTimeOffset? readAt, string why)
            {
                HasCache = hasCache;
                Ok = ok;
                Used = used;
                ResetsAt = resetsAt;
                ReadAt = readAt;
                Why = why;
            }
        }

        private sealed class RawAgentRecord
        {
            public string Name { get; set; } = string.Empty;
            public string ProviderId { get; set; } = string.Empty;
            public string ProviderLabel { get; set; } = string.Empty;
            public string CostTier { get; set; } = string.Empty;
            public int MaxParallel { get; set; } = 1;
            public int LimitPollMinutes { get; set; } = 30;
            public int ReservePercent { get; set; }
            public bool NoOpus { get; set; }
            public int Ceiling { get; set; } = 100;
        }
    }

    internal static class JsonHelpers
    {
        public static string GetString(JsonElement el, string name)
        {
            if (el.ValueKind != JsonValueKind.Object || !el.TryGetProperty(name, out JsonElement v))
            {
                return string.Empty;
            }
            return v.ValueKind switch
            {
                JsonValueKind.String => v.GetString() ?? string.Empty,
                JsonValueKind.Number => v.GetRawText(),
                _ => string.Empty
            };
        }

        public static bool GetBool(JsonElement el, string name, bool fallback)
        {
            if (el.ValueKind != JsonValueKind.Object || !el.TryGetProperty(name, out JsonElement v))
            {
                return fallback;
            }
            if (v.ValueKind == JsonValueKind.True) return true;
            if (v.ValueKind == JsonValueKind.False) return false;
            return fallback;
        }

        public static int GetInt(JsonElement el, string name, int fallback)
        {
            if (el.ValueKind != JsonValueKind.Object || !el.TryGetProperty(name, out JsonElement v))
            {
                return fallback;
            }
            if (v.ValueKind == JsonValueKind.Number && v.TryGetInt32(out int i)) return i;
            if (v.ValueKind == JsonValueKind.Number && v.TryGetDouble(out double d)) return (int)Math.Round(d);
            return fallback;
        }

        public static long GetLong(JsonElement el, string name, long fallback)
        {
            if (el.ValueKind != JsonValueKind.Object || !el.TryGetProperty(name, out JsonElement v))
            {
                return fallback;
            }
            if (v.ValueKind == JsonValueKind.Number && v.TryGetInt64(out long l)) return l;
            return fallback;
        }

        public static DateTimeOffset? ParseOptionalIso(string text)
        {
            if (string.IsNullOrWhiteSpace(text)) return null;
            if (DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out DateTimeOffset parsed))
            {
                return parsed;
            }
            return null;
        }

        public static string ReadSharedText(string path)
        {
            using FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using StreamReader reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            return reader.ReadToEnd();
        }

        public static string[] ReadTailLines(string path, int maxBytes)
        {
            using FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            long start = Math.Max(0L, stream.Length - maxBytes);
            stream.Seek(start, SeekOrigin.Begin);
            using StreamReader reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: start == 0);
            string[] lines = reader.ReadToEnd().Split(new[] { "\r\n", "\n" }, StringSplitOptions.None);
            if (start > 0 && lines.Length > 0)
            {
                return lines.Skip(1).ToArray();
            }
            return lines;
        }
    }
}
