#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using PQShell.Modern.Data;

namespace PQShell.Modern.Dialogs
{
    public sealed class ProviderOrderItem
    {
        public string Id { get; set; } = string.Empty;
        public string Label { get; set; } = string.Empty;
        public bool CliFound { get; set; }
        public string CliNote { get; set; } = string.Empty;
        public int Position { get; set; }
        public bool Enabled { get; set; }
        public bool Held { get; set; }
        public string HoldKind { get; set; } = string.Empty;
        public string HoldUntil { get; set; } = string.Empty;
        public bool ReserveBlocked { get; set; }
        public int ReservePercent { get; set; }
        public string ReserveUntil { get; set; } = string.Empty;
    }

    public readonly struct ProviderStatusBadge
    {
        public string Label { get; }
        public string NonColorCue { get; }
        public string ToneName { get; }
        public string DisplayText => string.Concat(NonColorCue, " ", Label);

        public ProviderStatusBadge(string label, string nonColorCue, string toneName)
        {
            Label = label;
            NonColorCue = nonColorCue;
            ToneName = toneName;
        }
    }

    /// <summary>
    /// Pure-.NET controller for the Model Providers ordering window (<c>pq agents -Json</c>,
    /// <c>-Order</c>, and <c>-Release</c>).
    /// </summary>
    public sealed class ProvidersController
    {
        private readonly List<ProviderOrderItem> _items = new List<ProviderOrderItem>();

        public IReadOnlyList<ProviderOrderItem> Items => _items;

        public void LoadFromAgentsJson(string json)
        {
            _items.Clear();
            _items.AddRange(ParseAgentsJson(json));
        }

        public static List<ProviderOrderItem> ParseAgentsJson(string? json)
        {
            var rows = new List<ProviderOrderItem>();
            if (string.IsNullOrWhiteSpace(json))
            {
                return rows;
            }

            using JsonDocument doc = JsonDocument.Parse(json.Trim());
            if (doc.RootElement.ValueKind != JsonValueKind.Array)
            {
                return rows;
            }

            foreach (JsonElement item in doc.RootElement.EnumerateArray())
            {
                bool hasReserve = item.TryGetProperty("reserve", out JsonElement reserveEl)
                    && reserveEl.ValueKind == JsonValueKind.Object;
                int position = JsonHelpers.GetInt(item, "position", 0);
                rows.Add(new ProviderOrderItem
                {
                    Id = JsonHelpers.GetString(item, "id"),
                    Label = JsonHelpers.GetString(item, "label"),
                    CliFound = JsonHelpers.GetBool(item, "cliFound", false),
                    CliNote = JsonHelpers.GetString(item, "cliNote"),
                    Position = position,
                    Enabled = position > 0,
                    Held = JsonHelpers.GetBool(item, "held", false),
                    HoldKind = JsonHelpers.GetString(item, "holdKind"),
                    HoldUntil = JsonHelpers.GetString(item, "holdUntil"),
                    ReserveBlocked = hasReserve && JsonHelpers.GetBool(reserveEl, "blocked", false),
                    ReservePercent = hasReserve ? JsonHelpers.GetInt(reserveEl, "percent", 0) : 0,
                    ReserveUntil = hasReserve ? JsonHelpers.GetString(reserveEl, "until") : string.Empty
                });
            }

            return rows
                .Where(r => r.Position > 0)
                .OrderBy(r => r.Position)
                .Concat(rows.Where(r => r.Position == 0))
                .ToList();
        }

        public static string ExtractInstallHint(string? cliNote)
        {
            string text = (cliNote ?? string.Empty).Trim();
            if (text.Length == 0)
            {
                return string.Empty;
            }
            int openIdx = text.IndexOf('(');
            int closeIdx = text.LastIndexOf(')');
            if (openIdx >= 0 && closeIdx > openIdx + 1)
            {
                string inner = text.Substring(openIdx + 1, closeIdx - openIdx - 1).Trim();
                if (inner.Length > 0)
                {
                    return inner;
                }
            }
            return text;
        }

        public static ProviderStatusBadge FormatStatus(ProviderOrderItem item)
        {
            if (item == null)
            {
                return new ProviderStatusBadge("Unknown", "[OFF]", "Neutral");
            }
            if (!item.CliFound)
            {
                return new ProviderStatusBadge("Not installed (select to view install command)", "[MISSING]", "Danger");
            }
            if (item.Held)
            {
                string whenText = FormatLocalWhen(item.HoldUntil);
                string detail = string.Equals(item.HoldKind, "resets", StringComparison.Ordinal)
                    ? $"Usage limit spent, back at {whenText}"
                    : $"Usage limit spent, probed again at {whenText}";
                return new ProviderStatusBadge(detail, "[LIMIT]", "Warning");
            }
            if (item.ReserveBlocked)
            {
                string whenText = FormatLocalWhen(item.ReserveUntil);
                return new ProviderStatusBadge(
                    $"Weekly reserve {item.ReservePercent}% kept for you, robots stopped until {whenText}",
                    "[RESERVE]",
                    "Warning");
            }
            return new ProviderStatusBadge(item.Enabled ? "Ready" : "Off", item.Enabled ? "[OK]" : "[OFF]", item.Enabled ? "Ok" : "Neutral");
        }

        /// <summary>
        /// Compact <c>Providers: A > B > C</c> status summary mirroring the legacy
        /// <c>PortfolioState.GetProviderLine(compact:=True)</c> hold cues. Enabled providers
        /// (<c>OrderPosition &gt; 0</c>) are listed in priority order; a limit-held provider
        /// keeps its position with a compact cue. Never fails: null or empty reads
        /// <c>Providers: none</c>.
        /// </summary>
        public static string FormatStatusSummary(IReadOnlyList<PortfolioProviderItem>? providers, DateTimeOffset nowUtc)
        {
            var ordered = (providers ?? Array.Empty<PortfolioProviderItem>())
                .Where(p => p != null && p.OrderPosition > 0 && !string.IsNullOrWhiteSpace(p.Agent))
                .OrderBy(p => p.OrderPosition)
                .ThenBy(p => p.Agent, StringComparer.OrdinalIgnoreCase)
                .ToList();
            if (ordered.Count == 0)
            {
                return "Providers: none";
            }
            var parts = new List<string>(ordered.Count);
            foreach (PortfolioProviderItem item in ordered)
            {
                string mark = string.Empty;
                if (item.Held && item.HoldUntil.HasValue && item.HoldUntil.Value > nowUtc)
                {
                    string hhmm = item.HoldUntil.Value.LocalDateTime.ToString("HH:mm", CultureInfo.InvariantCulture);
                    mark = string.Equals(item.HoldKind, "probe", StringComparison.OrdinalIgnoreCase)
                        ? $" (probe {hhmm})"
                        : $" (until {hhmm})";
                }
                parts.Add(item.Agent + mark);
            }
            return "Providers: " + string.Join(" > ", parts);
        }

        public bool TryToggleEnabled(int index, bool enable, out string? message)
        {
            message = null;
            if (index < 0 || index >= _items.Count)
            {
                message = "Select a provider first.";
                return false;
            }
            ProviderOrderItem row = _items[index];
            if (enable && !row.CliFound)
            {
                message = $"{row.Label} is not installed. Copy the install command, install it, then reopen this window.";
                return false;
            }
            row.Enabled = enable;
            RenumberPositions();
            return true;
        }

        public int MoveItem(int index, int delta)
        {
            int target = index + delta;
            if (index < 0 || index >= _items.Count || target < 0 || target >= _items.Count || index == target)
            {
                return index;
            }
            ProviderOrderItem item = _items[index];
            _items.RemoveAt(index);
            _items.Insert(target, item);
            RenumberPositions();
            return target;
        }

        public bool TryBuildApplyOrderArgs(out string[] args, out string? error)
        {
            string[] ids = _items.Where(i => i.Enabled && !string.IsNullOrWhiteSpace(i.Id)).Select(i => i.Id).ToArray();
            if (ids.Length == 0)
            {
                args = Array.Empty<string>();
                error = "Check at least one provider.";
                return false;
            }
            args = new[] { "agents", "-Order", string.Join(",", ids) };
            error = null;
            return true;
        }

        public static string[] BuildReleaseHoldArgs(string providerId)
        {
            return new[] { "agents", "-Release", (providerId ?? string.Empty).Trim() };
        }

        private void RenumberPositions()
        {
            int pos = 1;
            foreach (ProviderOrderItem item in _items)
            {
                item.Position = item.Enabled ? pos++ : 0;
            }
        }

        private static string FormatLocalWhen(string? raw)
        {
            if (DateTimeOffset.TryParse(raw, CultureInfo.InvariantCulture, DateTimeStyles.None, out DateTimeOffset parsed))
            {
                return parsed.LocalDateTime.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
            }
            return raw ?? string.Empty;
        }
    }

    public sealed class ProviderRouteRow
    {
        public string Id { get; set; } = Guid.NewGuid().ToString("N");
        public string Agent { get; set; } = string.Empty;
        public string MaxGrade { get; set; } = string.Empty;
        public string Model { get; set; } = string.Empty;
        public string Effort { get; set; } = string.Empty;
        public string Parallel { get; set; } = string.Empty;
    }

    public sealed class RaterRow
    {
        public string Id { get; set; } = Guid.NewGuid().ToString("N");
        public string Name { get; set; } = string.Empty;
        public string Command { get; set; } = string.Empty;
        public string Model { get; set; } = string.Empty;
        public string TimeoutSeconds { get; set; } = string.Empty;
    }

    public sealed class WeeklyReserveReading
    {
        public bool Unread { get; set; }
        public string Why { get; set; } = string.Empty;
        public string UsedText { get; set; } = string.Empty;
        public string ResetsText { get; set; } = string.Empty;
        public bool Blocked { get; set; }
        public string SummaryText { get; set; } = string.Empty;
        public string ToneName { get; set; } = "Neutral";
    }

    public sealed class ProviderRoutesDocument
    {
        public List<string> Agents { get; set; } = new List<string>();
        public List<ProviderRouteRow> Routes { get; set; } = new List<ProviderRouteRow>();
        public List<RaterRow> Raters { get; set; } = new List<RaterRow>();
        public int EscalateBy { get; set; } = 20;
        public int EscalateByLoaded { get; set; } = 20;
        public bool EscalateBySet { get; set; }
        public bool HasClaude { get; set; }
        public int ClaudeReservePercent { get; set; }
        public int ClaudeReserveLoaded { get; set; }
        public bool ClaudeNoOpus { get; set; }
        public bool ClaudeNoOpusLoaded { get; set; }
    }

    /// <summary>
    /// Pure-.NET controller for the Grade Routes dialog preserving the <c>0-100</c> grade scale
    /// (<c>gradeScale: 100</c>) per TASK-FLOW 0.70/0.71.
    /// </summary>
    public static class ProviderRoutesController
    {
        public const int GradeScale = 100;
        public const string ParallelDisplayOn = "On";
        public const string ParallelWireValue = "ultracode";

        private static readonly Regex RaterNamePattern = new Regex(
            @"^[a-z][a-z0-9-]*$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        public static string FormatWeeklyUnreadReason(string? why)
        {
            return (why ?? string.Empty).Trim() switch
            {
                "noEvent" => "no recent Claude usage recorded yet",
                "noWeeklyWindow" => "no weekly limit window reported by Claude",
                "unreadable" => "could not read Claude's weekly usage response",
                "noCli" => "Claude CLI is not installed",
                "timeout" => "Claude took too long to respond",
                "launchFailed" => "could not start the Claude CLI",
                "probing" => "another usage check is already running",
                _ => "weekly usage could not be read right now"
            };
        }

        public static WeeklyReserveReading ParseWeeklyReserveJson(string? json)
        {
            if (string.IsNullOrWhiteSpace(json))
            {
                return new WeeklyReserveReading { Unread = true, ToneName = "Neutral", SummaryText = string.Empty };
            }

            using JsonDocument doc = JsonDocument.Parse(json.Trim());
            JsonElement root = doc.RootElement;
            bool unread = JsonHelpers.GetBool(root, "unread", false);
            if (unread)
            {
                string why = JsonHelpers.GetString(root, "why");
                return new WeeklyReserveReading
                {
                    Unread = true,
                    Why = why,
                    ToneName = "Neutral",
                    SummaryText = $"This week: {FormatWeeklyUnreadReason(why)}; the robots are not stopped."
                };
            }

            string used = JsonHelpers.GetString(root, "used");
            string untilRaw = JsonHelpers.GetString(root, "until");
            string resetsText = DateTimeOffset.TryParse(untilRaw, CultureInfo.InvariantCulture, DateTimeStyles.None, out DateTimeOffset resets)
                ? resets.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)
                : untilRaw;
            bool blocked = JsonHelpers.GetBool(root, "blocked", false);
            string suffix = blocked ? " The robots are stopped on the subscription until then." : string.Empty;
            return new WeeklyReserveReading
            {
                Unread = false,
                UsedText = used,
                ResetsText = resetsText,
                Blocked = blocked,
                ToneName = blocked ? "Warning" : "Neutral",
                SummaryText = $"This week: {used}% used, resets {resetsText}.{suffix}"
            };
        }

        public static ProviderRoutesDocument ParseSettingsJson(string json)
        {
            var result = new ProviderRoutesDocument();
            using JsonDocument doc = JsonDocument.Parse((json ?? string.Empty).Trim());
            JsonElement root = doc.RootElement;
            var agents = root.GetProperty("agents").EnumerateArray().ToList();
            List<JsonElement> ordered = agents
                .Where(a => JsonHelpers.GetInt(a, "position", 0) > 0)
                .OrderBy(a => JsonHelpers.GetInt(a, "position", 0))
                .Concat(agents.Where(a => JsonHelpers.GetInt(a, "position", 0) == 0))
                .ToList();

            result.Agents = ordered
                .Select(a => JsonHelpers.GetString(a, "name"))
                .Where(n => !string.IsNullOrEmpty(n))
                .ToList();

            foreach (JsonElement a in ordered)
            {
                string agentName = JsonHelpers.GetString(a, "name");
                if (!a.TryGetProperty("routes", out JsonElement routesEl) || routesEl.ValueKind != JsonValueKind.Array)
                {
                    continue;
                }
                foreach (JsonElement r in routesEl.EnumerateArray())
                {
                    string parallelWire = JsonHelpers.GetString(r, "parallel");
                    string parallelDisplay = string.Equals(parallelWire, ParallelWireValue, StringComparison.Ordinal)
                        ? ParallelDisplayOn
                        : parallelWire;
                    result.Routes.Add(new ProviderRouteRow
                    {
                        Agent = agentName,
                        MaxGrade = JsonHelpers.GetString(r, "max"),
                        Model = JsonHelpers.GetString(r, "model"),
                        Effort = JsonHelpers.GetString(r, "effort"),
                        Parallel = parallelDisplay
                    });
                }
            }

            if (root.TryGetProperty("raters", out JsonElement ratersEl) && ratersEl.ValueKind == JsonValueKind.Array)
            {
                foreach (JsonElement r in ratersEl.EnumerateArray())
                {
                    result.Raters.Add(new RaterRow
                    {
                        Name = JsonHelpers.GetString(r, "name"),
                        Command = JsonHelpers.GetString(r, "command"),
                        Model = JsonHelpers.GetString(r, "model"),
                        TimeoutSeconds = JsonHelpers.GetString(r, "timeoutSeconds")
                    });
                }
            }

            int esc = Math.Clamp(JsonHelpers.GetInt(root, "escalateBy", 20), 0, 100);
            result.EscalateByLoaded = esc;
            result.EscalateBy = esc;
            result.EscalateBySet = JsonHelpers.GetBool(root, "escalateBySet", false);

            JsonElement claude = agents.FirstOrDefault(a => string.Equals(JsonHelpers.GetString(a, "name"), "claude", StringComparison.Ordinal));
            if (claude.ValueKind == JsonValueKind.Object)
            {
                result.HasClaude = true;
                int reserve = Math.Clamp(JsonHelpers.GetInt(claude, "reservePercent", 0), 0, 95);
                bool noOpus = JsonHelpers.GetBool(claude, "noOpus", false);
                result.ClaudeReserveLoaded = reserve;
                result.ClaudeReservePercent = reserve;
                result.ClaudeNoOpusLoaded = noOpus;
                result.ClaudeNoOpus = noOpus;
            }

            return result;
        }

        public static string Validate(ProviderRoutesDocument doc)
        {
            if (doc == null)
            {
                return "Route settings are missing.";
            }

            var prevMaxByAgent = new Dictionary<string, int>(StringComparer.Ordinal);
            for (int i = 0; i < doc.Routes.Count; i++)
            {
                ProviderRouteRow row = doc.Routes[i];
                int rowNum = i + 1;
                string agent = (row.Agent ?? string.Empty).Trim();
                if (agent.Length == 0 || !doc.Agents.Contains(agent))
                {
                    return $"Row {rowNum}, Agent: choose a provider.";
                }

                string maxText = (row.MaxGrade ?? string.Empty).Trim();
                if (!int.TryParse(maxText, NumberStyles.Integer, CultureInfo.InvariantCulture, out int maxVal)
                    || maxVal < 0
                    || maxVal > 100)
                {
                    return $"Row {rowNum} ({agent}), Max grade: enter a whole number from 0 to 100.";
                }

                if (prevMaxByAgent.TryGetValue(agent, out int prevMax) && maxVal <= prevMax)
                {
                    return $"Row {rowNum} ({agent}), Max grade: enter a number higher than the previous row for {agent} ({prevMax}).";
                }
                prevMaxByAgent[agent] = maxVal;

                string parallel = (row.Parallel ?? string.Empty).Trim();
                if (parallel.Length > 0)
                {
                    if (!string.Equals(parallel, ParallelDisplayOn, StringComparison.Ordinal)
                        && !string.Equals(parallel, ParallelWireValue, StringComparison.Ordinal))
                    {
                        return $"Row {rowNum} ({agent}), Parallel: leave empty or choose {ParallelDisplayOn}.";
                    }
                    if (!string.Equals(agent, "claude", StringComparison.Ordinal))
                    {
                        return $"Row {rowNum} ({agent}), Parallel: parallel mode is available for claude only.";
                    }
                }
            }

            var seenRaters = new HashSet<string>(StringComparer.Ordinal);
            for (int i = 0; i < doc.Raters.Count; i++)
            {
                RaterRow r = doc.Raters[i];
                string rName = (r.Name ?? string.Empty).Trim();
                string rCmd = (r.Command ?? string.Empty).Trim();
                string rModel = (r.Model ?? string.Empty).Trim();
                string rTimeout = (r.TimeoutSeconds ?? string.Empty).Trim();
                if (rName.Length == 0 && rCmd.Length == 0 && rModel.Length == 0 && rTimeout.Length == 0)
                {
                    continue;
                }

                int rowNum = i + 1;
                if (rName.Length == 0)
                {
                    return $"Raters row {rowNum}, Name: enter a name.";
                }
                if (!RaterNamePattern.IsMatch(rName) || (rName.Length > 1 && char.IsDigit(rName[1])))
                {
                    return $"Raters row {rowNum} ({rName}), Name: use lowercase letters, digits, or hyphens (start with a letter; second character cannot be a digit).";
                }
                if (!seenRaters.Add(rName))
                {
                    return $"Raters row {rowNum} ({rName}), Name: already used in another row.";
                }
                if (rCmd.Length == 0)
                {
                    return $"Raters row {rowNum} ({rName}), Command: enter a command.";
                }
                if (rModel.Length == 0)
                {
                    return $"Raters row {rowNum} ({rName}), Model: enter a model name.";
                }
                if (rTimeout.Length > 0)
                {
                    if (!int.TryParse(rTimeout, NumberStyles.Integer, CultureInfo.InvariantCulture, out int tVal)
                        || tVal < 10
                        || tVal > 600)
                    {
                        return $"Raters row {rowNum} ({rName}), Timeout, s: enter a whole number from 10 to 600.";
                    }
                }
            }

            return string.Empty;
        }

        public static string BuildSettingsJson(ProviderRoutesDocument doc)
        {
            using var ms = new MemoryStream();
            using (var w = new Utf8JsonWriter(ms, new JsonWriterOptions { Indented = true }))
            {
                w.WriteStartObject();
                w.WriteNumber("gradeScale", GradeScale);

                w.WriteStartObject("routes");
                foreach (string agentName in doc.Agents)
                {
                    w.WriteStartArray(agentName);
                    foreach (ProviderRouteRow row in doc.Routes)
                    {
                        if (!string.Equals((row.Agent ?? string.Empty).Trim(), agentName, StringComparison.Ordinal))
                        {
                            continue;
                        }
                        w.WriteStartObject();
                        WriteNumberOrText(w, "max", (row.MaxGrade ?? string.Empty).Trim());
                        string model = (row.Model ?? string.Empty).Trim();
                        if (model.Length > 0) w.WriteString("model", model);
                        string effort = (row.Effort ?? string.Empty).Trim();
                        if (effort.Length > 0) w.WriteString("effort", effort);
                        string parallel = (row.Parallel ?? string.Empty).Trim();
                        if (parallel.Length > 0)
                        {
                            string wireParallel = string.Equals(parallel, ParallelDisplayOn, StringComparison.Ordinal)
                                ? ParallelWireValue
                                : parallel;
                            w.WriteString("parallel", wireParallel);
                        }
                        w.WriteEndObject();
                    }
                    w.WriteEndArray();
                }
                w.WriteEndObject();

                w.WriteStartArray("raters");
                foreach (RaterRow r in doc.Raters)
                {
                    string rName = (r.Name ?? string.Empty).Trim();
                    string rCmd = (r.Command ?? string.Empty).Trim();
                    string rModel = (r.Model ?? string.Empty).Trim();
                    string rTimeout = (r.TimeoutSeconds ?? string.Empty).Trim();
                    if (rName.Length == 0 && rCmd.Length == 0 && rModel.Length == 0) continue;

                    w.WriteStartObject();
                    w.WriteString("name", rName);
                    w.WriteString("command", rCmd);
                    w.WriteString("model", rModel);
                    if (rTimeout.Length > 0) WriteNumberOrText(w, "timeoutSeconds", rTimeout);
                    w.WriteEndObject();
                }
                w.WriteEndArray();

                int esc = Math.Clamp(doc.EscalateBy, 0, 100);
                if (doc.EscalateBySet || esc != doc.EscalateByLoaded)
                {
                    w.WriteNumber("escalateBy", esc);
                }

                if (doc.HasClaude
                    && (Math.Clamp(doc.ClaudeReservePercent, 0, 95) != doc.ClaudeReserveLoaded
                        || doc.ClaudeNoOpus != doc.ClaudeNoOpusLoaded))
                {
                    w.WriteStartObject("reserve");
                    w.WriteStartObject("claude");
                    w.WriteNumber("percent", Math.Clamp(doc.ClaudeReservePercent, 0, 95));
                    w.WriteBoolean("noOpus", doc.ClaudeNoOpus);
                    w.WriteEndObject();
                    w.WriteEndObject();
                }

                w.WriteEndObject();
            }
            return Encoding.UTF8.GetString(ms.ToArray());
        }

        private static void WriteNumberOrText(Utf8JsonWriter w, string name, string text)
        {
            if (int.TryParse(text, NumberStyles.Integer, CultureInfo.InvariantCulture, out int n))
            {
                w.WriteNumber(name, n);
            }
            else
            {
                w.WriteString(name, text);
            }
        }
    }
}
