#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using PQShell.Modern.Engine;

namespace PQShell.Modern.FlowBoard
{
    /// <summary>
    /// Resolved stage-entry timestamp with display text, precedence source, and relative age.
    /// </summary>
    public sealed class TicketFlowTimestampResult
    {
        public DateTimeOffset? EnteredAt { get; init; }
        public string EnteredAtText { get; init; } = string.Empty;
        public string Source { get; init; } = TicketFlowTimestampSources.None;
        public string AgeText { get; init; } = string.Empty;

        public static readonly TicketFlowTimestampResult Empty = new TicketFlowTimestampResult();
    }

    /// <summary>
    /// Latest pass summary recorded in <c>runs.jsonl</c> for one ticket.
    /// </summary>
    public sealed class TicketFlowPassSummary
    {
        public DateTimeOffset? Timestamp { get; init; }
        public string Outcome { get; init; } = string.Empty;
        public string Complexity { get; init; } = string.Empty;
        public string StatusBefore { get; init; } = string.Empty;
        public string StatusAfter { get; init; } = string.Empty;
        public long Sequence { get; init; }
    }

    /// <summary>
    /// Pre-indexed stage-entry timestamp sources loaded once per board refresh using non-locking shared reads.
    /// </summary>
    public sealed class TicketFlowTimestampIndex
    {
        internal Dictionary<string, Dictionary<string, LedgerWatchEntry>> LedgerWatchByRepo { get; } =
            new Dictionary<string, Dictionary<string, LedgerWatchEntry>>(StringComparer.OrdinalIgnoreCase);

        internal Dictionary<string, DateTimeOffset> EventTransitionTimes { get; } =
            new Dictionary<string, DateTimeOffset>(StringComparer.OrdinalIgnoreCase);

        internal Dictionary<string, StatusCandidate> EventPriorPrimary { get; } =
            new Dictionary<string, StatusCandidate>(StringComparer.OrdinalIgnoreCase);

        internal Dictionary<string, DateTimeOffset> RunAdvancingTimes { get; } =
            new Dictionary<string, DateTimeOffset>(StringComparer.OrdinalIgnoreCase);

        internal Dictionary<string, TicketFlowPassSummary> LatestPassByTicket { get; } =
            new Dictionary<string, TicketFlowPassSummary>(StringComparer.OrdinalIgnoreCase);

        internal Dictionary<string, StatusCandidate> RunPriorPrimary { get; } =
            new Dictionary<string, StatusCandidate>(StringComparer.OrdinalIgnoreCase);

        public string? GetPriorPrimaryStatus(string repoKey, string ticketId, IEnumerable<string>? formerIds = null)
        {
            StatusCandidate? best = null;
            foreach (string id in TicketFlowTimestampResolver.EnumerateCandidateIds(ticketId, formerIds))
            {
                string key = TicketFlowTimestampResolver.MakeTicketKey(repoKey, id);
                if (EventPriorPrimary.TryGetValue(key, out StatusCandidate? ev))
                {
                    best = PickNewer(best, ev);
                }
                if (RunPriorPrimary.TryGetValue(key, out StatusCandidate? run))
                {
                    best = PickNewer(best, run);
                }
            }
            return best?.Status;
        }

        public TicketFlowPassSummary? GetLatestPass(string repoKey, string ticketId, IEnumerable<string>? formerIds = null)
        {
            TicketFlowPassSummary? best = null;
            foreach (string id in TicketFlowTimestampResolver.EnumerateCandidateIds(ticketId, formerIds))
            {
                string key = TicketFlowTimestampResolver.MakeTicketKey(repoKey, id);
                if (!LatestPassByTicket.TryGetValue(key, out TicketFlowPassSummary? candidate))
                {
                    continue;
                }
                if (best == null || IsLater(candidate.Timestamp, candidate.Sequence, best.Timestamp, best.Sequence))
                {
                    best = candidate;
                }
            }
            return best;
        }

        private static StatusCandidate PickNewer(StatusCandidate? current, StatusCandidate candidate)
        {
            if (current == null)
            {
                return candidate;
            }
            return IsLater(candidate.Timestamp, candidate.Sequence, current.Timestamp, current.Sequence)
                ? candidate
                : current;
        }

        internal static bool IsLater(
            DateTimeOffset? candidateTs,
            long candidateSeq,
            DateTimeOffset? currentTs,
            long currentSeq)
        {
            if (candidateTs.HasValue && currentTs.HasValue)
            {
                int cmp = candidateTs.Value.CompareTo(currentTs.Value);
                return cmp > 0 || (cmp == 0 && candidateSeq >= currentSeq);
            }
            if (candidateTs.HasValue)
            {
                return true;
            }
            if (currentTs.HasValue)
            {
                return false;
            }
            return candidateSeq >= currentSeq;
        }

        internal sealed class LedgerWatchEntry
        {
            public string AtRaw { get; set; } = string.Empty;
            public string? SnapshotStatus { get; set; }
        }

        internal sealed class StatusCandidate
        {
            public string Status { get; init; } = string.Empty;
            public DateTimeOffset? Timestamp { get; init; }
            public long Sequence { get; init; }
        }
    }

    /// <summary>
    /// Strict 4-tier stage-entry timestamp resolver:
    /// (1) <c>run/ledger-&lt;repo&gt;.json</c> <c>enteredAt[id]</c>
    /// (2) latest matching <c>ticket.transition</c> event (<c>to == currentStatus</c>)
    /// (3) latest advancing <c>runs.jsonl</c> pass (<c>statusAfter == currentStatus &amp;&amp; statusBefore != currentStatus</c>)
    /// (4) <c>spec-catalog.jsonl</c> <c>updated</c> (fallback to <c>created</c> for <c>Draft</c> when <c>updated</c> is absent).
    /// </summary>
    public static class TicketFlowTimestampResolver
    {
        private static readonly Regex LedgerFilePattern = new Regex(
            @"^ledger-(.+)\.json$",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly string[] LocalTimestampFormats =
        {
            "yyyy-MM-dd HH:mm",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm",
            "yyyy-MM-dd'T'HH:mm:ss.FFFFFFF",
            "yyyy-MM-dd",
            "yy-MM-dd HH:mm"
        };

        private static readonly string[] ZonedTimestampFormats =
        {
            "yyyy-MM-dd'T'HH:mm:ssK",
            "yyyy-MM-dd'T'HH:mm:ss.FFFFFFFK",
            "yyyy-MM-dd'T'HH:mmK"
        };

        public static TicketFlowTimestampIndex LoadPortfolioIndex(
            string portfolioRoot,
            IEnumerable<string>? repoKeys = null)
        {
            var index = new TicketFlowTimestampIndex();
            if (string.IsNullOrWhiteSpace(portfolioRoot) || !Directory.Exists(portfolioRoot))
            {
                return index;
            }

            string fullRoot = Path.GetFullPath(portfolioRoot);
            LoadLedgerWatchFiles(fullRoot, repoKeys, index);
            LoadEventFiles(fullRoot, index);
            LoadRunFiles(fullRoot, index);
            return index;
        }

        public static TicketFlowTimestampResult Resolve(
            TicketFlowTimestampIndex? index,
            string repoKey,
            string ticketId,
            string? currentStatus,
            string? catalogUpdatedRaw,
            string? catalogCreatedRaw,
            DateTimeOffset nowUtc,
            IEnumerable<string>? formerIds = null)
        {
            string status = (currentStatus ?? string.Empty).Trim();
            IReadOnlyList<string> candidates = EnumerateCandidateIds(ticketId, formerIds);

            if (index != null)
            {
                // Tier 1: run/ledger-<repo>.json enteredAt (ignored when snapshot status disagrees).
                if (index.LedgerWatchByRepo.TryGetValue(repoKey ?? string.Empty, out var repoEntries))
                {
                    foreach (string id in candidates)
                    {
                        if (!repoEntries.TryGetValue(id, out var entry))
                        {
                            continue;
                        }
                        if (!string.IsNullOrWhiteSpace(entry.SnapshotStatus)
                            && status.Length > 0
                            && !string.Equals(entry.SnapshotStatus, status, StringComparison.OrdinalIgnoreCase))
                        {
                            continue;
                        }
                        DateTimeOffset? parsed = ParseTimestamp(entry.AtRaw);
                        if (parsed.HasValue)
                        {
                            return BuildResult(parsed.Value, TicketFlowTimestampSources.LedgerWatch, nowUtc);
                        }
                    }
                }

                // Tier 2: latest matching ticket.transition event (to == currentStatus).
                if (status.Length > 0)
                {
                    DateTimeOffset? bestEvent = null;
                    foreach (string id in candidates)
                    {
                        string key = MakeStatusKey(repoKey, id, status);
                        if (index.EventTransitionTimes.TryGetValue(key, out DateTimeOffset ts))
                        {
                            if (!bestEvent.HasValue || ts >= bestEvent.Value)
                            {
                                bestEvent = ts;
                            }
                        }
                    }
                    if (bestEvent.HasValue)
                    {
                        return BuildResult(bestEvent.Value, TicketFlowTimestampSources.Events, nowUtc);
                    }

                    // Tier 3: latest advancing runs.jsonl pass (statusAfter == currentStatus && statusBefore != currentStatus).
                    DateTimeOffset? bestRun = null;
                    foreach (string id in candidates)
                    {
                        string key = MakeStatusKey(repoKey, id, status);
                        if (index.RunAdvancingTimes.TryGetValue(key, out DateTimeOffset ts))
                        {
                            if (!bestRun.HasValue || ts >= bestRun.Value)
                            {
                                bestRun = ts;
                            }
                        }
                    }
                    if (bestRun.HasValue)
                    {
                        return BuildResult(bestRun.Value, TicketFlowTimestampSources.Runs, nowUtc);
                    }
                }
            }

            // Tier 4a: spec-catalog.jsonl updated.
            DateTimeOffset? updated = ParseTimestamp(catalogUpdatedRaw);
            if (updated.HasValue)
            {
                return BuildResult(updated.Value, TicketFlowTimestampSources.CatalogUpdated, nowUtc);
            }

            // Tier 4b: spec-catalog.jsonl created (Draft fallback only when updated is absent).
            if (string.Equals(status, "Draft", StringComparison.OrdinalIgnoreCase))
            {
                DateTimeOffset? created = ParseTimestamp(catalogCreatedRaw);
                if (created.HasValue)
                {
                    return BuildResult(created.Value, TicketFlowTimestampSources.CatalogCreated, nowUtc);
                }
            }

            return TicketFlowTimestampResult.Empty;
        }

        public static DateTimeOffset? ParseTimestamp(string? raw)
        {
            if (string.IsNullOrWhiteSpace(raw))
            {
                return null;
            }
            string text = raw.Trim();
            CultureInfo inv = CultureInfo.InvariantCulture;

            if (DateTime.TryParseExact(text, LocalTimestampFormats, inv, DateTimeStyles.AssumeLocal, out DateTime localDt))
            {
                return new DateTimeOffset(localDt);
            }
            if (DateTimeOffset.TryParseExact(text, ZonedTimestampFormats, inv, DateTimeStyles.None, out DateTimeOffset zonedDto))
            {
                return zonedDto;
            }
            if (DateTimeOffset.TryParse(text, inv, DateTimeStyles.AssumeLocal, out DateTimeOffset parsedDto))
            {
                return parsedDto;
            }
            return null;
        }

        public static string FormatEnteredAt(DateTimeOffset? dt)
        {
            if (!dt.HasValue)
            {
                return string.Empty;
            }
            return dt.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
        }

        public static string FormatAge(DateTimeOffset? dt, DateTimeOffset nowUtc)
        {
            if (!dt.HasValue)
            {
                return string.Empty;
            }
            TimeSpan age = nowUtc.ToUniversalTime() - dt.Value.ToUniversalTime();
            if (age < TimeSpan.Zero)
            {
                age = TimeSpan.Zero;
            }
            if (age.TotalMinutes < 1)
            {
                return "<1m";
            }
            if (age.TotalHours < 1)
            {
                return $"{(int)age.TotalMinutes}m";
            }
            if (age.TotalDays < 1)
            {
                return $"{(int)age.TotalHours}h {age.Minutes}m";
            }
            if (age.TotalDays < 30)
            {
                return $"{(int)age.TotalDays}d {age.Hours}h";
            }
            return $"{(int)age.TotalDays}d";
        }

        public static string ReadSharedTextOrEmpty(string path)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(path) || !File.Exists(path))
                {
                    return string.Empty;
                }
                using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
                return reader.ReadToEnd();
            }
            catch
            {
                return string.Empty;
            }
        }

        internal static IReadOnlyList<string> EnumerateCandidateIds(string? ticketId, IEnumerable<string>? formerIds)
        {
            var result = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (!string.IsNullOrWhiteSpace(ticketId))
            {
                string trimmed = ticketId.Trim();
                if (seen.Add(trimmed))
                {
                    result.Add(trimmed);
                }
            }
            if (formerIds != null)
            {
                foreach (string fid in formerIds)
                {
                    if (string.IsNullOrWhiteSpace(fid))
                    {
                        continue;
                    }
                    string trimmed = fid.Trim();
                    if (seen.Add(trimmed))
                    {
                        result.Add(trimmed);
                    }
                }
            }
            return result;
        }

        internal static string MakeTicketKey(string? repoKey, string? ticketId)
        {
            return string.Concat((repoKey ?? string.Empty).Trim(), "|", (ticketId ?? string.Empty).Trim());
        }

        internal static string MakeStatusKey(string? repoKey, string? ticketId, string? status)
        {
            return string.Concat(
                (repoKey ?? string.Empty).Trim(),
                "|",
                (ticketId ?? string.Empty).Trim(),
                "|",
                (status ?? string.Empty).Trim());
        }

        private static TicketFlowTimestampResult BuildResult(DateTimeOffset dt, string source, DateTimeOffset nowUtc)
        {
            return new TicketFlowTimestampResult
            {
                EnteredAt = dt,
                EnteredAtText = FormatEnteredAt(dt),
                Source = source,
                AgeText = FormatAge(dt, nowUtc)
            };
        }

        private static void LoadLedgerWatchFiles(
            string portfolioRoot,
            IEnumerable<string>? repoKeys,
            TicketFlowTimestampIndex index)
        {
            string runDir = Path.Combine(portfolioRoot, "run");
            if (!Directory.Exists(runDir))
            {
                return;
            }

            var files = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (repoKeys != null)
            {
                foreach (string key in repoKeys)
                {
                    if (string.IsNullOrWhiteSpace(key))
                    {
                        continue;
                    }
                    string path = Path.Combine(runDir, $"ledger-{key.Trim()}.json");
                    if (File.Exists(path))
                    {
                        files.Add(path);
                    }
                }
            }

            try
            {
                foreach (string file in PqFileEngineBridge.ListFiles(runDir, "ledger-*.json"))
                {
                    files.Add(file);
                }
            }
            catch
            {
                // Ignore unreadable run folder.
            }

            foreach (string file in files)
            {
                Match m = LedgerFilePattern.Match(Path.GetFileName(file));
                string fileRepoKey = m.Success ? m.Groups[1].Value : string.Empty;
                string raw = ReadSharedTextOrEmpty(file);
                if (string.IsNullOrWhiteSpace(raw))
                {
                    continue;
                }

                try
                {
                    using JsonDocument doc = JsonDocument.Parse(raw);
                    JsonElement root = doc.RootElement;
                    if (root.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    string repoKey = GetStringProp(root, "repo");
                    if (string.IsNullOrWhiteSpace(repoKey))
                    {
                        repoKey = fileRepoKey;
                    }
                    if (string.IsNullOrWhiteSpace(repoKey))
                    {
                        continue;
                    }

                    if (!index.LedgerWatchByRepo.TryGetValue(repoKey, out var entries))
                    {
                        entries = new Dictionary<string, TicketFlowTimestampIndex.LedgerWatchEntry>(StringComparer.OrdinalIgnoreCase);
                        index.LedgerWatchByRepo[repoKey] = entries;
                    }

                    if (root.TryGetProperty("enteredAt", out JsonElement enteredEl))
                    {
                        if (enteredEl.ValueKind == JsonValueKind.Array)
                        {
                            foreach (JsonElement item in enteredEl.EnumerateArray())
                            {
                                if (item.ValueKind != JsonValueKind.Object)
                                {
                                    continue;
                                }
                                string id = GetStringProp(item, "id");
                                string at = GetStringProp(item, "at");
                                if (id.Length == 0 || at.Length == 0)
                                {
                                    continue;
                                }
                                GetOrCreateEntry(entries, id).AtRaw = at;
                            }
                        }
                        else if (enteredEl.ValueKind == JsonValueKind.Object)
                        {
                            foreach (JsonProperty prop in enteredEl.EnumerateObject())
                            {
                                if (prop.Value.ValueKind != JsonValueKind.String)
                                {
                                    continue;
                                }
                                string id = prop.Name.Trim();
                                string at = (prop.Value.GetString() ?? string.Empty).Trim();
                                if (id.Length == 0 || at.Length == 0)
                                {
                                    continue;
                                }
                                GetOrCreateEntry(entries, id).AtRaw = at;
                            }
                        }
                    }

                    if (root.TryGetProperty("tickets", out JsonElement ticketsEl) && ticketsEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement t in ticketsEl.EnumerateArray())
                        {
                            if (t.ValueKind != JsonValueKind.Object)
                            {
                                continue;
                            }
                            string id = GetStringProp(t, "id");
                            string st = GetStringProp(t, "status");
                            if (id.Length == 0 || st.Length == 0)
                            {
                                continue;
                            }
                            if (entries.TryGetValue(id, out var existing))
                            {
                                existing.SnapshotStatus = st;
                            }
                        }
                    }

                    // Ensure file-key lookup also works when JSON "repo" differs only in casing or alias.
                    if (!string.IsNullOrWhiteSpace(fileRepoKey)
                        && !string.Equals(fileRepoKey, repoKey, StringComparison.OrdinalIgnoreCase))
                    {
                        index.LedgerWatchByRepo[fileRepoKey] = entries;
                    }
                }
                catch
                {
                    // Skip malformed or half-written ledger watch JSON.
                }
            }
        }

        private static TicketFlowTimestampIndex.LedgerWatchEntry GetOrCreateEntry(
            Dictionary<string, TicketFlowTimestampIndex.LedgerWatchEntry> map,
            string id)
        {
            if (!map.TryGetValue(id, out var entry))
            {
                entry = new TicketFlowTimestampIndex.LedgerWatchEntry();
                map[id] = entry;
            }
            return entry;
        }

        private static void LoadEventFiles(string portfolioRoot, TicketFlowTimestampIndex index)
        {
            var files = new List<string>();
            string logDir = Path.Combine(portfolioRoot, "log");
            if (Directory.Exists(logDir))
            {
                try
                {
                    string[] daily = PqFileEngineBridge.ListFiles(logDir, "events-*.jsonl");
                    Array.Sort(daily, StringComparer.OrdinalIgnoreCase);
                    files.AddRange(daily);
                }
                catch
                {
                    // Ignore unreadable log folder.
                }

                string logEvents = Path.Combine(logDir, "events.jsonl");
                if (File.Exists(logEvents))
                {
                    files.Add(logEvents);
                }
            }

            string rootEvents = Path.Combine(portfolioRoot, "events.jsonl");
            if (File.Exists(rootEvents))
            {
                files.Add(rootEvents);
            }

            long seq = 0;
            foreach (string file in files)
            {
                string text = ReadSharedTextOrEmpty(file);
                if (string.IsNullOrEmpty(text))
                {
                    continue;
                }

                foreach (string rawLine in text.Split('\n'))
                {
                    string line = rawLine.Trim().TrimStart('\uFEFF');
                    if (line.Length == 0
                        || line.IndexOf("ticket.transition", StringComparison.OrdinalIgnoreCase) < 0)
                    {
                        continue;
                    }

                    try
                    {
                        using JsonDocument doc = JsonDocument.Parse(line);
                        JsonElement el = doc.RootElement;
                        if (el.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }
                        if (!string.Equals(GetStringProp(el, "ev"), "ticket.transition", StringComparison.OrdinalIgnoreCase))
                        {
                            continue;
                        }

                        string repo = GetStringProp(el, "repo");
                        string id = GetStringProp(el, "id");
                        if (repo.Length == 0 || id.Length == 0)
                        {
                            continue;
                        }

                        string toStatus = string.Empty;
                        string fromStatus = string.Empty;
                        if (el.TryGetProperty("d", out JsonElement dEl) && dEl.ValueKind == JsonValueKind.Object)
                        {
                            toStatus = GetStringProp(dEl, "to");
                            fromStatus = GetStringProp(dEl, "from");
                        }
                        if (toStatus.Length == 0)
                        {
                            toStatus = GetStringProp(el, "to");
                        }
                        if (fromStatus.Length == 0)
                        {
                            fromStatus = GetStringProp(el, "from");
                        }

                        string tsRaw = GetStringProp(el, "ts");
                        if (tsRaw.Length == 0)
                        {
                            tsRaw = GetStringProp(el, "at");
                        }
                        if (tsRaw.Length == 0)
                        {
                            tsRaw = GetStringProp(el, "timestamp");
                        }
                        DateTimeOffset? ts = ParseTimestamp(tsRaw);
                        seq++;

                        if (toStatus.Length > 0 && ts.HasValue)
                        {
                            string key = MakeStatusKey(repo, id, toStatus);
                            if (!index.EventTransitionTimes.TryGetValue(key, out DateTimeOffset existing)
                                || ts.Value >= existing)
                            {
                                index.EventTransitionTimes[key] = ts.Value;
                            }
                        }

                        if (fromStatus.Length > 0 && TicketFlowStageMapper.TryParsePrimaryStage(fromStatus, out _))
                        {
                            string ticketKey = MakeTicketKey(repo, id);
                            var candidate = new TicketFlowTimestampIndex.StatusCandidate
                            {
                                Status = fromStatus,
                                Timestamp = ts,
                                Sequence = seq
                            };
                            if (!index.EventPriorPrimary.TryGetValue(ticketKey, out var existing)
                                || TicketFlowTimestampIndex.IsLater(candidate.Timestamp, candidate.Sequence, existing.Timestamp, existing.Sequence))
                            {
                                index.EventPriorPrimary[ticketKey] = candidate;
                            }
                        }
                    }
                    catch
                    {
                        // Skip malformed or half-written event lines.
                    }
                }
            }
        }

        private static void LoadRunFiles(string portfolioRoot, TicketFlowTimestampIndex index)
        {
            var files = new List<string>();
            try
            {
                string[] rotated = PqFileEngineBridge.ListFiles(portfolioRoot, "runs-*.jsonl");
                Array.Sort(rotated, StringComparer.OrdinalIgnoreCase);
                files.AddRange(rotated);

                string runsDir = Path.Combine(portfolioRoot, "runs");
                if (Directory.Exists(runsDir))
                {
                    string[] archived = PqFileEngineBridge.ListFiles(runsDir, "*.jsonl");
                    Array.Sort(archived, StringComparer.OrdinalIgnoreCase);
                    files.AddRange(archived);
                }

                string mainRuns = Path.Combine(portfolioRoot, "runs.jsonl");
                if (File.Exists(mainRuns))
                {
                    files.Add(mainRuns);
                }
            }
            catch
            {
                // Ignore unreadable runs folders.
            }

            long seq = 0;
            foreach (string file in files)
            {
                string text = ReadSharedTextOrEmpty(file);
                if (string.IsNullOrEmpty(text))
                {
                    continue;
                }

                foreach (string rawLine in text.Split('\n'))
                {
                    string line = rawLine.Trim().TrimStart('\uFEFF');
                    if (line.Length == 0)
                    {
                        continue;
                    }

                    try
                    {
                        using JsonDocument doc = JsonDocument.Parse(line);
                        JsonElement el = doc.RootElement;
                        if (el.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string repo = GetStringProp(el, "repo");
                        string id = GetStringProp(el, "id");
                        if (repo.Length == 0 || id.Length == 0)
                        {
                            continue;
                        }

                        string before = GetStringProp(el, "statusBefore");
                        string after = GetStringProp(el, "statusAfter");
                        string finishedRaw = GetStringProp(el, "finishedAt");
                        string outcome = GetStringProp(el, "outcome");
                        string complexity = GetScalarStringProp(el, "complexity");
                        DateTimeOffset? finishedAt = ParseTimestamp(finishedRaw);
                        seq++;

                        string ticketKey = MakeTicketKey(repo, id);
                        var summary = new TicketFlowPassSummary
                        {
                            Timestamp = finishedAt,
                            Outcome = outcome,
                            Complexity = complexity,
                            StatusBefore = before,
                            StatusAfter = after,
                            Sequence = seq
                        };
                        if (!index.LatestPassByTicket.TryGetValue(ticketKey, out var existingPass)
                            || TicketFlowTimestampIndex.IsLater(summary.Timestamp, summary.Sequence, existingPass.Timestamp, existingPass.Sequence))
                        {
                            index.LatestPassByTicket[ticketKey] = summary;
                        }

                        bool advancing = after.Length > 0
                            && !string.Equals(before, after, StringComparison.OrdinalIgnoreCase);
                        if (advancing && finishedAt.HasValue)
                        {
                            string key = MakeStatusKey(repo, id, after);
                            if (!index.RunAdvancingTimes.TryGetValue(key, out DateTimeOffset existingTs)
                                || finishedAt.Value >= existingTs)
                            {
                                index.RunAdvancingTimes[key] = finishedAt.Value;
                            }
                        }

                        if (before.Length > 0 && TicketFlowStageMapper.TryParsePrimaryStage(before, out _))
                        {
                            var candidate = new TicketFlowTimestampIndex.StatusCandidate
                            {
                                Status = before,
                                Timestamp = finishedAt,
                                Sequence = seq
                            };
                            if (!index.RunPriorPrimary.TryGetValue(ticketKey, out var existingPrior)
                                || TicketFlowTimestampIndex.IsLater(candidate.Timestamp, candidate.Sequence, existingPrior.Timestamp, existingPrior.Sequence))
                            {
                                index.RunPriorPrimary[ticketKey] = candidate;
                            }
                        }
                    }
                    catch
                    {
                        // Skip malformed or half-written runs lines.
                    }
                }
            }
        }

        private static string GetStringProp(JsonElement obj, string name)
        {
            if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(name, out JsonElement val))
            {
                return string.Empty;
            }
            return val.ValueKind == JsonValueKind.String ? (val.GetString() ?? string.Empty).Trim() : string.Empty;
        }

        private static string GetScalarStringProp(JsonElement obj, string name)
        {
            if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(name, out JsonElement val))
            {
                return string.Empty;
            }
            return val.ValueKind switch
            {
                JsonValueKind.String => (val.GetString() ?? string.Empty).Trim(),
                JsonValueKind.Number => val.GetRawText(),
                _ => string.Empty
            };
        }
    }
}
