#nullable enable
// CANONR-1037 (child 1/5 of CANONR-0939): pure-.NET read-only reader for canonical
// Daily Watch feeds (daily-watch-run.json, daily-watch-state.json, daily-watch-report.md)
// and outreach-registry.json. Zero network calls, zero listening ports, zero writes.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Health
{
    public sealed class DailyWatchFeedReader
    {
        private static readonly Dictionary<string, string> PartDisplayNames = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            ["play"] = "Play Console",
            ["microsoft"] = "Partner Center",
            ["forums"] = "forums",
            ["mail"] = "Reddit letters",
            ["console"] = "consoles",
            ["store"] = "store watch",
            ["forum"] = "forum watch",
            ["releases"] = "release probe",
            ["externalBlocks"] = "external waits",
        };

        private static readonly Regex ReportBulletRegex = new Regex(
            @"^-\s+(?<new>\*\*NEW\*\*\s+)?\*\*(?<title>[^*]+)\*\*\s*(?:-\s*(?<rest>.*))?$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex TrailingLinkRegex = new Regex(
            @"\s*\[[^\]]+\]\((?<url>[^)\s]+)\)\s*$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex TrailingSinceRegex = new Regex(
            @"\s*\(since\s+(?<since>[^)]+)\)\s*$",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex LinkedTicketRegex = new Regex(
            @"^\s{2,}-\s+ticket\s+(?:(?<repo>[^\s:]+):)?(?<id>\S+)\s+(?<status>\S+)(?:\s+-\s+(?<note>.+))?$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex DraftLineRegex = new Regex(
            @"^\s{2,}-\s+draft,\s+not\s+checked\s+against\s+the\s+product:\s*(?<draft>.+)$",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex LastReadSuffixRegex = new Regex(
            @"\s*\(last\s+read\s+(?<at>\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}(?::\d{2})?)\)\s*$",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex StateAlertMessageRegex = new Regex(
            @"^(?<repo>[a-zA-Z0-9._-]+)\s+\((?<channel>[^:)]+):(?<ext>[^)]+)\):\s*(?<detail>.+)$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex LowStarRegex = new Regex(
            @"\b[12]\s+stars?\b",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex ForumDueRegex = new Regex(
            @"due\s+for\s+an\s+update|thread\s+update\s+due|\bdue\s+since\b|behind\s+release",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex StoreReviewRegex = new Regex(
            @"\breview\s+by\b|\breviews?\b|\bstars?\s+on\b|without\s+a\s+reply\s+on|new\s+rating\(s\)",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex RejectedOrPolicyRegex = new Regex(
            @"rejected|removed|policy\s+issue|not\s+approved",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex OnChannelRegex = new Regex(
            @"\bon\s+(?<ch>Google Play|Microsoft Store|Edge Add-ons|Chrome Web Store|VS Code Marketplace|winget)\b",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex RedditTitleRegex = new Regex(
            @"^(?<ch>Reddit\s+r/\w+):",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex TopicIdRegex = new Regex(
            @"\btopic\s+(?<id>\S+)",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        public DailyWatchFeedSnapshot Read(string portfolioRoot, DateTimeOffset? now = null)
        {
            string safeRoot = portfolioRoot ?? string.Empty;
            if (string.IsNullOrWhiteSpace(safeRoot))
            {
                return ReadFromFiles(string.Empty, string.Empty, null, string.Empty, now);
            }

            string runPath = Path.Combine(safeRoot, "daily-watch-run.json");
            string statePath = Path.Combine(safeRoot, "daily-watch-state.json");
            string outreachPath = Path.Combine(safeRoot, "outreach-registry.json");
            string defaultReportPath = Path.Combine(safeRoot, "daily-watch-report.md");
            return ReadFromFiles(runPath, statePath, null, outreachPath, now, defaultReportPath);
        }

        public DailyWatchFeedSnapshot ReadFromFiles(
            string runJsonPath,
            string stateJsonPath,
            string? reportPathOverride,
            string outreachRegistryPath,
            DateTimeOffset? now = null)
        {
            return ReadFromFiles(runJsonPath, stateJsonPath, reportPathOverride, outreachRegistryPath, now, null);
        }

        private DailyWatchFeedSnapshot ReadFromFiles(
            string runJsonPath,
            string stateJsonPath,
            string? reportPathOverride,
            string outreachRegistryPath,
            DateTimeOffset? now,
            string? fallbackReportPath)
        {
            DateTimeOffset evaluatedAt = now ?? DateTimeOffset.Now;
            DateOnly today = DateOnly.FromDateTime(evaluatedAt.LocalDateTime);

            var warnings = new List<UnreadableSourceItem>();
            var alertsByKey = new Dictionary<string, HealthAlertCard>(StringComparer.OrdinalIgnoreCase);

            ParsedRunRecord run = ReadRunRecord(runJsonPath, warnings);
            ParsedStateSummary state = ReadStateSummary(stateJsonPath, warnings);

            string resolvedReportPath = string.Empty;
            bool reportExplicit = false;
            if (!string.IsNullOrWhiteSpace(reportPathOverride))
            {
                resolvedReportPath = reportPathOverride;
                reportExplicit = true;
            }
            else if (!string.IsNullOrWhiteSpace(run.ReportPath))
            {
                resolvedReportPath = run.ReportPath;
                reportExplicit = true;
            }
            else if (!string.IsNullOrWhiteSpace(fallbackReportPath) && File.Exists(fallbackReportPath))
            {
                resolvedReportPath = fallbackReportPath;
            }

            ParsedReport report = ReadReport(resolvedReportPath, reportExplicit, warnings);
            DailyWatchFreshness freshness = BuildFreshness(run, state, resolvedReportPath, evaluatedAt, warnings);

            foreach (UnreadableSourceItem partGap in run.PartGaps)
            {
                warnings.Add(partGap);
            }

            foreach (UnreadableSourceItem notReadItem in report.NotReadItems)
            {
                warnings.Add(notReadItem);
            }

            var usedReportBullets = new HashSet<ParsedReportBullet>();

            // 1. Primary findings from daily-watch-run.json open[] joined with daily-watch-report.md bullets.
            foreach (ParsedOpenEntry open in run.OpenEntries)
            {
                SplitOpenKey(open.Key, out string repo, out string title);
                ParsedReportBullet? bullet = FindMatchingBullet(report.Bullets, open.Section, title, usedReportBullets);
                if (bullet != null)
                {
                    usedReportBullets.Add(bullet);
                }

                string effectiveTitle = string.IsNullOrWhiteSpace(title)
                    ? (bullet?.Title ?? open.Key)
                    : title;
                string detail = bullet?.Detail ?? string.Empty;
                string sourceUrl = bullet?.Url ?? string.Empty;
                string replyDraft = bullet?.Draft ?? string.Empty;
                IReadOnlyList<HealthLinkedTicket> tickets = bullet != null
                    ? (IReadOnlyList<HealthLinkedTicket>)bullet.Tickets.ToArray()
                    : Array.Empty<HealthLinkedTicket>();

                string firstSeenIso = !string.IsNullOrWhiteSpace(open.FirstSeen)
                    ? open.FirstSeen
                    : (bullet?.Since ?? string.Empty);
                DateOnly? firstSeenDate = HealthFileIo.TryParseDateOnly(firstSeenIso, out DateOnly parsedDate)
                    ? parsedDate
                    : (DateOnly?)null;
                int ageDays = firstSeenDate.HasValue
                    ? Math.Max(0, today.DayNumber - firstSeenDate.Value.DayNumber)
                    : 0;
                bool isNewToday = open.IsNew && (!firstSeenDate.HasValue || firstSeenDate.Value == today);

                HealthAlertCategory category = ClassifyCategory(open.Section, effectiveTitle, detail);
                HealthAlertSeverity severity = ClassifySeverity(open.Section, category, effectiveTitle, detail);
                string productChannel = ExtractProductChannel(effectiveTitle, detail, sourceUrl);

                AddOrKeepAlert(alertsByKey, new HealthAlertCard
                {
                    DedupKey = string.IsNullOrWhiteSpace(open.Key)
                        ? string.Concat(repo, "|", effectiveTitle)
                        : open.Key,
                    Category = category,
                    RepoKey = repo,
                    ProductChannel = productChannel,
                    Title = effectiveTitle,
                    Detail = detail,
                    SourceUrl = sourceUrl,
                    ReplyDraft = replyDraft,
                    LinkedTickets = tickets,
                    Severity = severity,
                    FirstSeenDate = firstSeenDate,
                    FirstSeenIso = firstSeenDate.HasValue ? HealthFileIo.FormatIsoDate(firstSeenDate.Value) : firstSeenIso,
                    AgeDays = ageDays,
                    IsNewToday = isNewToday,
                    SourceFeed = "daily-watch-run",
                });
            }

            // 2. Any report bullets not present in run.open[] (for example report-only or older run records).
            foreach (ParsedReportBullet bullet in report.Bullets)
            {
                if (usedReportBullets.Contains(bullet))
                {
                    continue;
                }

                string repo = InferRepoFromTickets(bullet.Tickets);
                string dedupKey = string.Concat(repo, "|", bullet.Title);
                if (alertsByKey.ContainsKey(dedupKey) || HasMatchingTitle(alertsByKey.Values, bullet.Title))
                {
                    continue;
                }

                DateOnly? firstSeenDate = HealthFileIo.TryParseDateOnly(bullet.Since, out DateOnly parsedDate)
                    ? parsedDate
                    : (DateOnly?)null;
                int ageDays = firstSeenDate.HasValue
                    ? Math.Max(0, today.DayNumber - firstSeenDate.Value.DayNumber)
                    : 0;
                bool isNewToday = bullet.IsNew && (!firstSeenDate.HasValue || firstSeenDate.Value == today);

                HealthAlertCategory category = ClassifyCategory(bullet.Section, bullet.Title, bullet.Detail);
                HealthAlertSeverity severity = ClassifySeverity(bullet.Section, category, bullet.Title, bullet.Detail);
                string productChannel = ExtractProductChannel(bullet.Title, bullet.Detail, bullet.Url);

                AddOrKeepAlert(alertsByKey, new HealthAlertCard
                {
                    DedupKey = dedupKey,
                    Category = category,
                    RepoKey = repo,
                    ProductChannel = productChannel,
                    Title = bullet.Title,
                    Detail = bullet.Detail,
                    SourceUrl = bullet.Url,
                    ReplyDraft = bullet.Draft,
                    LinkedTickets = bullet.Tickets,
                    Severity = severity,
                    FirstSeenDate = firstSeenDate,
                    FirstSeenIso = firstSeenDate.HasValue ? HealthFileIo.FormatIsoDate(firstSeenDate.Value) : bullet.Since,
                    AgeDays = ageDays,
                    IsNewToday = isNewToday,
                    SourceFeed = "daily-watch-report",
                });
            }

            // 3. forumOpen[] items from daily-watch-run.json not already represented.
            foreach (ParsedForumOpen fo in run.ForumOpenEntries)
            {
                string topicTitle = string.IsNullOrWhiteSpace(fo.Product)
                    ? string.Concat("topic ", fo.Id)
                    : string.Concat(fo.Product.Trim(), " topic ", fo.Id);
                string dedupKey = string.Concat(fo.Repo, "|", topicTitle);
                if (alertsByKey.ContainsKey(dedupKey) || HasTopicId(alertsByKey.Values, fo.Id))
                {
                    continue;
                }

                DateOnly? firstSeenDate = HealthFileIo.TryParseDateOnly(fo.Since, out DateOnly parsedDate)
                    ? parsedDate
                    : (DateOnly?)null;
                int ageDays = firstSeenDate.HasValue
                    ? Math.Max(0, today.DayNumber - firstSeenDate.Value.DayNumber)
                    : 0;
                bool isNewToday = firstSeenDate.HasValue && firstSeenDate.Value == today;
                HealthAlertCategory category = ForumDueRegex.IsMatch(fo.Text)
                    ? HealthAlertCategory.ForumsDueForUpdate
                    : HealthAlertCategory.CommunityMentions;

                AddOrKeepAlert(alertsByKey, new HealthAlertCard
                {
                    DedupKey = dedupKey,
                    Category = category,
                    RepoKey = fo.Repo,
                    ProductChannel = ExtractForumChannelFromId(fo.Id),
                    Title = topicTitle,
                    Detail = fo.Text,
                    SourceUrl = fo.Url,
                    Severity = HealthAlertSeverity.Warning,
                    FirstSeenDate = firstSeenDate,
                    FirstSeenIso = firstSeenDate.HasValue ? HealthFileIo.FormatIsoDate(firstSeenDate.Value) : fo.Since,
                    AgeDays = ageDays,
                    IsNewToday = isNewToday,
                    SourceFeed = "daily-watch-run",
                });
            }

            // 4. daily-watch-state.json alerts[] only when not already represented (prevents duplicate crash cards).
            DateOnly? stateDate = HealthFileIo.TryParseDateOnly(state.CheckedDate, out DateOnly parsedStateDate)
                ? parsedStateDate
                : (state.CheckedAt.HasValue ? DateOnly.FromDateTime(state.CheckedAt.Value.LocalDateTime) : (DateOnly?)null);
            foreach (ParsedStateAlert sa in state.Alerts)
            {
                AddStateAlertIfUncovered(alertsByKey, sa, stateDate, today);
            }

            // 5. outreach-registry.json unavailable/access-restricted gaps and due/unreplied/waiting records.
            ReadOutreachRegistry(outreachRegistryPath, alertsByKey, warnings, today);

            List<HealthAlertCard> orderedAlerts = alertsByKey.Values
                .OrderByDescending(a => a.IsNewToday)
                .ThenBy(a => a.Severity)
                .ThenByDescending(a => a.AgeDays)
                .ThenBy(a => a.Title, StringComparer.OrdinalIgnoreCase)
                .ThenBy(a => a.DedupKey, StringComparer.Ordinal)
                .ToList();

            List<UnreadableSourceItem> dedupWarnings = DeduplicateWarnings(warnings);

            return new DailyWatchFeedSnapshot
            {
                EvaluatedAt = evaluatedAt,
                Freshness = freshness,
                Alerts = orderedAlerts.ToArray(),
                AlertsByCategory = DailyWatchFeedSnapshot.BuildCategoryMap(orderedAlerts),
                UnreadableSources = dedupWarnings.ToArray(),
                LedgerBehind = report.LedgerBehind.ToArray(),
                RecentChanges = run.Changes.Count > 0 ? run.Changes.ToArray() : report.Changes.ToArray(),
                Limits = report.Limits.ToArray(),
            };
        }

        private static ParsedRunRecord ReadRunRecord(string path, List<UnreadableSourceItem> warnings)
        {
            var result = new ParsedRunRecord();
            if (string.IsNullOrWhiteSpace(path) || !File.Exists(path))
            {
                return result;
            }

            string raw;
            try
            {
                raw = HealthFileIo.ReadAllTextShared(path);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "daily-watch:run-record",
                    SourceName = "daily-watch-run.json",
                    Status = UnreadableSourceStatus.Unreadable,
                    Reason = ex.Message,
                    Origin = "daily-watch-run.json",
                });
                return result;
            }

            JsonDocument doc;
            try
            {
                doc = JsonDocument.Parse(raw);
            }
            catch (JsonException ex)
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "daily-watch:run-record",
                    SourceName = "daily-watch-run.json",
                    Status = UnreadableSourceStatus.Unreadable,
                    Reason = ex.Message,
                    Origin = "daily-watch-run.json",
                });
                return result;
            }

            using (doc)
            {
                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    warnings.Add(new UnreadableSourceItem
                    {
                        SourceKey = "daily-watch:run-record",
                        SourceName = "daily-watch-run.json",
                        Status = UnreadableSourceStatus.Unreadable,
                        Reason = "run record root must be a JSON object",
                        Origin = "daily-watch-run.json",
                    });
                    return result;
                }

                JsonElement root = doc.RootElement;
                result.Present = true;
                result.ReportPath = HealthFileIo.GetString(root, "reportPath");
                result.ExitCode = HealthFileIo.GetInt(root, "exitCode");
                result.Attempts = HealthFileIo.GetInt(root, "attempts");
                result.Changes = HealthFileIo.GetStringList(root, "changes").ToList();

                if (HealthFileIo.TryParseTimestamp(HealthFileIo.GetString(root, "startedAt"), out DateTimeOffset started))
                {
                    result.StartedAt = started;
                }

                if (HealthFileIo.TryParseTimestamp(HealthFileIo.GetString(root, "finishedAt"), out DateTimeOffset finished))
                {
                    result.FinishedAt = finished;
                }

                if (HealthFileIo.TryGetProperty(root, "parts", out JsonElement partsEl) &&
                    partsEl.ValueKind == JsonValueKind.Object)
                {
                    foreach (JsonProperty prop in partsEl.EnumerateObject())
                    {
                        if (prop.Value.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string statusText = HealthFileIo.GetString(prop.Value, "status");
                        if (string.Equals(statusText, "ok", StringComparison.Ordinal))
                        {
                            continue;
                        }

                        string reason = HealthFileIo.GetString(prop.Value, "reason");
                        string displayName = PartDisplayNames.TryGetValue(prop.Name, out string? friendly)
                            ? friendly
                            : prop.Name;
                        if (string.IsNullOrWhiteSpace(reason))
                        {
                            reason = string.IsNullOrWhiteSpace(statusText) ? "not read" : statusText;
                        }

                        result.PartGaps.Add(new UnreadableSourceItem
                        {
                            SourceKey = "part:" + prop.Name.ToLowerInvariant(),
                            SourceName = displayName,
                            Status = ParsePartStatus(statusText),
                            Reason = reason,
                            LastReadAt = result.FinishedAt,
                            Origin = "daily-watch-run.json",
                        });
                    }
                }

                if (HealthFileIo.TryGetProperty(root, "open", out JsonElement openEl) &&
                    openEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement item in openEl.EnumerateArray())
                    {
                        if (item.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string key = HealthFileIo.GetString(item, "key");
                        if (string.IsNullOrWhiteSpace(key))
                        {
                            continue;
                        }

                        result.OpenEntries.Add(new ParsedOpenEntry
                        {
                            Key = key,
                            Section = HealthFileIo.GetString(item, "section"),
                            FirstSeen = HealthFileIo.GetString(item, "firstSeen"),
                            IsNew = HealthFileIo.GetBool(item, "new"),
                        });
                    }
                }

                if (HealthFileIo.TryGetProperty(root, "forumOpen", out JsonElement forumOpenEl) &&
                    forumOpenEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement item in forumOpenEl.EnumerateArray())
                    {
                        if (item.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string id = HealthFileIo.GetString(item, "id");
                        if (string.IsNullOrWhiteSpace(id))
                        {
                            continue;
                        }

                        result.ForumOpenEntries.Add(new ParsedForumOpen
                        {
                            Id = id,
                            Repo = HealthFileIo.GetString(item, "repo"),
                            Product = HealthFileIo.GetString(item, "product"),
                            Url = HealthFileIo.GetString(item, "url"),
                            Text = HealthFileIo.GetString(item, "text"),
                            Since = HealthFileIo.GetString(item, "since"),
                        });
                    }
                }
            }

            return result;
        }

        private static ParsedStateSummary ReadStateSummary(string path, List<UnreadableSourceItem> warnings)
        {
            var result = new ParsedStateSummary();
            if (string.IsNullOrWhiteSpace(path) || !File.Exists(path))
            {
                return result;
            }

            string raw;
            try
            {
                raw = HealthFileIo.ReadAllTextShared(path);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "daily-watch:state-summary",
                    SourceName = "daily-watch-state.json",
                    Status = UnreadableSourceStatus.Unreadable,
                    Reason = ex.Message,
                    Origin = "daily-watch-state.json",
                });
                return result;
            }

            JsonDocument doc;
            try
            {
                doc = JsonDocument.Parse(raw);
            }
            catch (JsonException ex)
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "daily-watch:state-summary",
                    SourceName = "daily-watch-state.json",
                    Status = UnreadableSourceStatus.Unreadable,
                    Reason = ex.Message,
                    Origin = "daily-watch-state.json",
                });
                return result;
            }

            using (doc)
            {
                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    return result;
                }

                JsonElement root = doc.RootElement;
                result.Present = true;
                result.CheckedDate = HealthFileIo.GetString(root, "checkedDate");
                if (HealthFileIo.TryParseTimestamp(HealthFileIo.GetString(root, "checkedAt"), out DateTimeOffset checkedAt))
                {
                    result.CheckedAt = checkedAt;
                }

                if (HealthFileIo.TryGetProperty(root, "alerts", out JsonElement alertsEl) &&
                    alertsEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement item in alertsEl.EnumerateArray())
                    {
                        if (item.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string message = HealthFileIo.GetString(item, "message");
                        if (string.IsNullOrWhiteSpace(message))
                        {
                            continue;
                        }

                        result.Alerts.Add(new ParsedStateAlert
                        {
                            Source = HealthFileIo.GetString(item, "source"),
                            Severity = HealthFileIo.GetString(item, "severity"),
                            Kind = HealthFileIo.GetString(item, "kind"),
                            Message = message,
                        });
                    }
                }
            }

            return result;
        }

        private static ParsedReport ReadReport(
            string reportPath,
            bool explicitReference,
            List<UnreadableSourceItem> warnings)
        {
            var result = new ParsedReport();
            if (string.IsNullOrWhiteSpace(reportPath))
            {
                return result;
            }

            if (!File.Exists(reportPath))
            {
                if (explicitReference)
                {
                    warnings.Add(new UnreadableSourceItem
                    {
                        SourceKey = "daily-watch:report",
                        SourceName = "daily-watch-report.md",
                        Status = UnreadableSourceStatus.Missing,
                        Reason = "report file not found: " + reportPath,
                        Origin = reportPath,
                    });
                }

                return result;
            }

            string raw;
            try
            {
                raw = HealthFileIo.ReadAllTextShared(reportPath);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "daily-watch:report",
                    SourceName = "daily-watch-report.md",
                    Status = UnreadableSourceStatus.Unreadable,
                    Reason = ex.Message,
                    Origin = reportPath,
                });
                return result;
            }

            string currentSection = string.Empty;
            ParsedReportBullet? currentBullet = null;

            foreach (string rawLine in raw.Split('\n'))
            {
                string line = rawLine.TrimEnd('\r');
                if (line.StartsWith("## ", StringComparison.Ordinal))
                {
                    currentSection = MapReportHeading(line.Substring(3).Trim());
                    currentBullet = null;
                    continue;
                }

                if (string.IsNullOrEmpty(currentSection) || string.IsNullOrWhiteSpace(line))
                {
                    continue;
                }

                if (currentSection == "not-read")
                {
                    if (line.StartsWith("- ", StringComparison.Ordinal))
                    {
                        string text = line.Substring(2).Trim();
                        if (!string.IsNullOrEmpty(text))
                        {
                            result.NotReadItems.Add(ParseNotReadLine(text, reportPath));
                        }
                    }

                    continue;
                }

                if (currentSection == "behind")
                {
                    if (line.StartsWith("- ", StringComparison.Ordinal))
                    {
                        result.LedgerBehind.Add(line.Substring(2).Trim());
                    }

                    continue;
                }

                if (currentSection == "changes")
                {
                    if (line.StartsWith("- ", StringComparison.Ordinal))
                    {
                        result.Changes.Add(line.Substring(2).Trim());
                    }

                    continue;
                }

                if (currentSection == "limits")
                {
                    if (line.StartsWith("- ", StringComparison.Ordinal))
                    {
                        result.Limits.Add(line.Substring(2).Trim());
                    }

                    continue;
                }

                if (currentSection == "notes")
                {
                    continue;
                }

                if (currentBullet != null)
                {
                    Match ticketMatch = LinkedTicketRegex.Match(line);
                    if (ticketMatch.Success)
                    {
                        currentBullet.Tickets.Add(new HealthLinkedTicket
                        {
                            RepoKey = ticketMatch.Groups["repo"].Value,
                            TicketId = ticketMatch.Groups["id"].Value,
                            Status = ticketMatch.Groups["status"].Value,
                            Note = ticketMatch.Groups["note"].Value.Trim(),
                        });
                        continue;
                    }

                    Match draftMatch = DraftLineRegex.Match(line);
                    if (draftMatch.Success)
                    {
                        currentBullet.Draft = draftMatch.Groups["draft"].Value.Trim();
                        continue;
                    }
                }

                Match bulletMatch = ReportBulletRegex.Match(line);
                if (bulletMatch.Success)
                {
                    string rest = bulletMatch.Groups["rest"].Value.Trim();
                    string url = string.Empty;
                    string since = string.Empty;

                    Match linkMatch = TrailingLinkRegex.Match(rest);
                    if (linkMatch.Success)
                    {
                        url = linkMatch.Groups["url"].Value.Trim();
                        rest = rest.Substring(0, linkMatch.Index).Trim();
                    }

                    Match sinceMatch = TrailingSinceRegex.Match(rest);
                    if (sinceMatch.Success)
                    {
                        since = sinceMatch.Groups["since"].Value.Trim();
                        rest = rest.Substring(0, sinceMatch.Index).Trim();
                    }

                    currentBullet = new ParsedReportBullet
                    {
                        Section = currentSection,
                        IsNew = bulletMatch.Groups["new"].Success,
                        Title = bulletMatch.Groups["title"].Value.Trim(),
                        Detail = rest,
                        Since = since,
                        Url = url,
                    };
                    result.Bullets.Add(currentBullet);
                }
            }

            return result;
        }

        private static string MapReportHeading(string heading)
        {
            if (heading.StartsWith("Ready to publish", StringComparison.OrdinalIgnoreCase))
            {
                return "publish";
            }

            if (heading.StartsWith("Stuck", StringComparison.OrdinalIgnoreCase))
            {
                return "stuck";
            }

            if (heading.StartsWith("Waiting for an answer", StringComparison.OrdinalIgnoreCase))
            {
                return "answer";
            }

            if (heading.StartsWith("Crashes and hangs", StringComparison.OrdinalIgnoreCase))
            {
                return "crash";
            }

            if (heading.StartsWith("In review", StringComparison.OrdinalIgnoreCase))
            {
                return "review";
            }

            if (heading.StartsWith("Forums due", StringComparison.OrdinalIgnoreCase))
            {
                return "forum-due";
            }

            if (heading.StartsWith("Changed since", StringComparison.OrdinalIgnoreCase))
            {
                return "changes";
            }

            if (heading.StartsWith("Already public", StringComparison.OrdinalIgnoreCase))
            {
                return "behind";
            }

            if (heading.StartsWith("Not read", StringComparison.OrdinalIgnoreCase))
            {
                return "not-read";
            }

            if (heading.StartsWith("Look there yourself", StringComparison.OrdinalIgnoreCase))
            {
                return "limits";
            }

            if (heading.StartsWith("Notes of the browser reader", StringComparison.OrdinalIgnoreCase))
            {
                return "notes";
            }

            return string.Empty;
        }

        private static UnreadableSourceItem ParseNotReadLine(string text, string reportPath)
        {
            DateTimeOffset? lastReadAt = null;
            string cleaned = text;

            Match lastReadMatch = LastReadSuffixRegex.Match(cleaned);
            if (lastReadMatch.Success)
            {
                if (HealthFileIo.TryParseTimestamp(lastReadMatch.Groups["at"].Value, out DateTimeOffset parsed))
                {
                    lastReadAt = parsed;
                }

                cleaned = cleaned.Substring(0, lastReadMatch.Index).Trim();
            }

            string sourceName = cleaned;
            string reason = cleaned;
            int colon = cleaned.IndexOf(':');
            if (colon > 0 && colon < cleaned.Length - 1)
            {
                sourceName = cleaned.Substring(0, colon).Trim();
                reason = cleaned.Substring(colon + 1).Trim();
            }

            UnreadableSourceStatus status =
                reason.IndexOf("access", StringComparison.OrdinalIgnoreCase) >= 0 ||
                reason.IndexOf("denied", StringComparison.OrdinalIgnoreCase) >= 0 ||
                reason.IndexOf("login", StringComparison.OrdinalIgnoreCase) >= 0 ||
                reason.IndexOf("sign-in", StringComparison.OrdinalIgnoreCase) >= 0
                    ? UnreadableSourceStatus.AccessRestricted
                    : UnreadableSourceStatus.Unavailable;

            return new UnreadableSourceItem
            {
                SourceKey = "not-read:" + sourceName.ToLowerInvariant(),
                SourceName = sourceName,
                Status = status,
                Reason = reason,
                LastReadAt = lastReadAt,
                Origin = reportPath,
            };
        }

        private static DailyWatchFreshness BuildFreshness(
            ParsedRunRecord run,
            ParsedStateSummary state,
            string reportPath,
            DateTimeOffset evaluatedAt,
            List<UnreadableSourceItem> warnings)
        {
            DateTimeOffset? finishedAt = run.FinishedAt ?? state.CheckedAt;
            double? rawHours = finishedAt.HasValue ? (evaluatedAt - finishedAt.Value).TotalHours : (double?)null;
            double? clampedHours = rawHours.HasValue ? Math.Max(0.0, rawHours.Value) : (double?)null;
            int wholeHours = rawHours.HasValue ? Math.Max(0, (int)Math.Floor(rawHours.Value)) : 0;
            bool isOverdue = rawHours.HasValue && rawHours.Value >= DailyWatchFreshness.OverdueThresholdHours;
            bool isMissingRecord = !run.Present;

            string summaryLine;
            if (isMissingRecord && !finishedAt.HasValue)
            {
                summaryLine = "Daily watch run record is missing";
            }
            else if (isOverdue && finishedAt.HasValue)
            {
                summaryLine = string.Concat(
                    "Daily watch did not run for ",
                    wholeHours.ToString(CultureInfo.InvariantCulture),
                    " h, last run ",
                    HealthFileIo.FormatLocalStamp(finishedAt.Value));
            }
            else if (finishedAt.HasValue)
            {
                summaryLine = string.Concat("Daily watch ", HealthFileIo.FormatLocalStamp(finishedAt.Value));
            }
            else
            {
                summaryLine = "Daily watch has no readable finish timestamp";
            }

            if (isMissingRecord)
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "daily-watch:missing-record",
                    SourceName = "Daily Watch",
                    Status = UnreadableSourceStatus.Missing,
                    Reason = "daily-watch-run.json is missing",
                    LastReadAt = finishedAt,
                    Origin = "daily-watch-run.json",
                });
            }

            if (isOverdue && finishedAt.HasValue)
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "daily-watch:overdue",
                    SourceName = "Daily Watch",
                    Status = UnreadableSourceStatus.Overdue,
                    Reason = summaryLine,
                    LastReadAt = finishedAt.Value,
                    Origin = run.Present ? "daily-watch-run.json" : "daily-watch-state.json",
                });
            }

            return new DailyWatchFreshness
            {
                HasRunRecord = run.Present,
                HasStateSummary = state.Present,
                StartedAt = run.StartedAt,
                FinishedAt = finishedAt,
                HoursSinceFinished = clampedHours,
                WholeHoursSinceFinished = wholeHours,
                IsOverdue = isOverdue,
                IsMissingRecord = isMissingRecord,
                ExitCode = run.ExitCode,
                Attempts = run.Attempts,
                ReportPath = reportPath,
                SummaryLine = summaryLine,
            };
        }

        private static void AddStateAlertIfUncovered(
            Dictionary<string, HealthAlertCard> alertsByKey,
            ParsedStateAlert alert,
            DateOnly? stateDate,
            DateOnly today)
        {
            string source = alert.Source.ToLowerInvariant();
            string repo = string.Empty;
            string channel = string.Empty;
            string extId = string.Empty;
            string detail = alert.Message;

            Match msgMatch = StateAlertMessageRegex.Match(alert.Message);
            if (msgMatch.Success)
            {
                repo = msgMatch.Groups["repo"].Value;
                channel = msgMatch.Groups["channel"].Value;
                extId = msgMatch.Groups["ext"].Value;
                detail = msgMatch.Groups["detail"].Value.Trim();
            }

            HealthAlertCategory category;
            HealthAlertSeverity severity;
            string friendlyChannel = NormalizeChannelName(channel);
            if (source == "store" || alert.Kind.IndexOf("crash", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                category = HealthAlertCategory.StoreCrashesAnrs;
                severity = HealthAlertSeverity.Critical;
                if (IsStoreCrashAlreadyCovered(alertsByKey.Values, repo, friendlyChannel))
                {
                    return;
                }
            }
            else if (source == "forum")
            {
                category = ForumDueRegex.IsMatch(alert.Kind + " " + alert.Message)
                    ? HealthAlertCategory.ForumsDueForUpdate
                    : HealthAlertCategory.CommunityMentions;
                severity = HealthAlertSeverity.Warning;
                string topicToken = string.IsNullOrWhiteSpace(extId) ? string.Empty : string.Concat(channel, ":", extId);
                if (!string.IsNullOrWhiteSpace(topicToken) && HasTopicId(alertsByKey.Values, topicToken))
                {
                    return;
                }
            }
            else if (source == "external-blocks")
            {
                category = HealthAlertCategory.StuckReviews;
                severity = HealthAlertSeverity.Warning;
            }
            else
            {
                return;
            }

            string dedupKey = !string.IsNullOrWhiteSpace(channel) && !string.IsNullOrWhiteSpace(extId)
                ? string.Concat(repo, "|", channel.ToLowerInvariant(), ":", extId)
                : string.Concat(source, "|", repo, "|", alert.Message);
            if (alertsByKey.ContainsKey(dedupKey))
            {
                return;
            }

            int ageDays = stateDate.HasValue ? Math.Max(0, today.DayNumber - stateDate.Value.DayNumber) : 0;
            bool isNewToday = stateDate.HasValue && stateDate.Value == today;
            string title = !string.IsNullOrWhiteSpace(repo) && !string.IsNullOrWhiteSpace(friendlyChannel)
                ? string.Concat(repo, " on ", friendlyChannel)
                : alert.Message;

            AddOrKeepAlert(alertsByKey, new HealthAlertCard
            {
                DedupKey = dedupKey,
                Category = category,
                RepoKey = repo,
                ProductChannel = friendlyChannel,
                Title = title,
                Detail = detail,
                Severity = severity,
                FirstSeenDate = stateDate,
                FirstSeenIso = stateDate.HasValue ? HealthFileIo.FormatIsoDate(stateDate.Value) : string.Empty,
                AgeDays = ageDays,
                IsNewToday = isNewToday,
                SourceFeed = "daily-watch-state",
            });
        }

        private static void ReadOutreachRegistry(
            string path,
            Dictionary<string, HealthAlertCard> alertsByKey,
            List<UnreadableSourceItem> warnings,
            DateOnly today)
        {
            if (string.IsNullOrWhiteSpace(path) || !File.Exists(path))
            {
                return;
            }

            string raw;
            try
            {
                raw = HealthFileIo.ReadAllTextShared(path);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "outreach:registry-file",
                    SourceName = "outreach-registry.json",
                    Status = UnreadableSourceStatus.Unreadable,
                    Reason = ex.Message,
                    Origin = "outreach-registry.json",
                });
                return;
            }

            JsonDocument doc;
            try
            {
                doc = JsonDocument.Parse(raw);
            }
            catch (JsonException ex)
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "outreach:registry-file",
                    SourceName = "outreach-registry.json",
                    Status = UnreadableSourceStatus.Unreadable,
                    Reason = ex.Message,
                    Origin = "outreach-registry.json",
                });
                return;
            }

            using (doc)
            {
                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    return;
                }

                JsonElement root = doc.RootElement;
                var sourceStatusMap = new Dictionary<string, (string LastState, DateTimeOffset? LastSuccessAt, DateTimeOffset? LastObservedAt)>(
                    StringComparer.OrdinalIgnoreCase);

                if (HealthFileIo.TryGetProperty(root, "sourceStatus", out JsonElement statusEl) &&
                    statusEl.ValueKind == JsonValueKind.Object)
                {
                    foreach (JsonProperty prop in statusEl.EnumerateObject())
                    {
                        if (prop.Value.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string lastState = HealthFileIo.GetString(prop.Value, "lastState");
                        DateTimeOffset? lastSuccess = HealthFileIo.TryParseTimestamp(
                            HealthFileIo.GetString(prop.Value, "lastSuccessfulObservedAt"),
                            out DateTimeOffset succDto)
                            ? succDto
                            : (DateTimeOffset?)null;
                        DateTimeOffset? lastObserved = HealthFileIo.TryParseTimestamp(
                            HealthFileIo.GetString(prop.Value, "lastObservedAt"),
                            out DateTimeOffset obsDto)
                            ? obsDto
                            : (DateTimeOffset?)null;
                        sourceStatusMap[prop.Name] = (lastState, lastSuccess, lastObserved);
                    }
                }

                var coveredStatusKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

                if (HealthFileIo.TryGetProperty(root, "records", out JsonElement recordsEl) &&
                    recordsEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement rec in recordsEl.EnumerateArray())
                    {
                        if (rec.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string platform = string.Empty;
                        string srcKind = HealthFileIo.GetString(rec, "kind");
                        string externalId = string.Empty;
                        if (HealthFileIo.TryGetProperty(rec, "sourceId", out JsonElement srcEl) &&
                            srcEl.ValueKind == JsonValueKind.Object)
                        {
                            platform = HealthFileIo.GetString(srcEl, "platform");
                            string sk = HealthFileIo.GetString(srcEl, "kind");
                            if (!string.IsNullOrWhiteSpace(sk))
                            {
                                srcKind = sk;
                            }

                            externalId = HealthFileIo.GetString(srcEl, "externalId");
                        }

                        string canonicalKey = BuildCanonicalSourceId(platform, srcKind, externalId);
                        coveredStatusKeys.Add(canonicalKey);

                        string state = HealthFileIo.GetString(rec, "state");
                        string product = HealthFileIo.GetString(rec, "product");
                        string note = HealthFileIo.GetString(rec, "note");
                        string title = HealthFileIo.GetString(rec, "title");
                        string text = HealthFileIo.GetString(rec, "text");
                        string url = HealthFileIo.GetString(rec, "url");
                        string replyDraft = HealthFileIo.GetString(rec, "replyDraft");
                        string observedRaw = HealthFileIo.GetString(rec, "observedAt");
                        DateTimeOffset? observedAt = HealthFileIo.TryParseTimestamp(observedRaw, out DateTimeOffset parsedObs)
                            ? parsedObs
                            : (DateTimeOffset?)null;

                        sourceStatusMap.TryGetValue(canonicalKey, out var statusInfo);
                        DateTimeOffset? lastReadAt = statusInfo.LastSuccessAt ?? observedAt;

                        if (string.Equals(state, "unavailable", StringComparison.OrdinalIgnoreCase) ||
                            string.Equals(state, "access-restricted", StringComparison.OrdinalIgnoreCase))
                        {
                            bool isRestricted = string.Equals(state, "access-restricted", StringComparison.OrdinalIgnoreCase);
                            warnings.Add(new UnreadableSourceItem
                            {
                                SourceKey = "outreach:" + canonicalKey,
                                SourceName = string.IsNullOrWhiteSpace(externalId) ? product : string.Concat(platform, ":", externalId),
                                Status = isRestricted
                                    ? UnreadableSourceStatus.AccessRestricted
                                    : UnreadableSourceStatus.Unavailable,
                                Reason = string.IsNullOrWhiteSpace(note) ? state : note,
                                LastReadAt = lastReadAt,
                                Origin = "outreach-registry.json",
                            });
                            continue;
                        }

                        DateOnly? firstSeenDate = HealthFileIo.TryParseDateOnly(observedRaw, out DateOnly parsedDate)
                            ? parsedDate
                            : (DateOnly?)null;
                        int ageDays = firstSeenDate.HasValue
                            ? Math.Max(0, today.DayNumber - firstSeenDate.Value.DayNumber)
                            : 0;
                        bool isNewToday = firstSeenDate.HasValue && firstSeenDate.Value == today;
                        string displayChannel = NormalizeChannelName(platform);

                        // Forums/promotions/release posts explicitly marked due for update.
                        if (string.Equals(srcKind, "forum-thread", StringComparison.OrdinalIgnoreCase) ||
                            string.Equals(srcKind, "promotion", StringComparison.OrdinalIgnoreCase) ||
                            string.Equals(srcKind, "release-post", StringComparison.OrdinalIgnoreCase))
                        {
                            bool updateDue = HealthFileIo.GetBool(rec, "updateDue") ||
                                !string.IsNullOrWhiteSpace(HealthFileIo.GetString(rec, "dueOn")) ||
                                string.Equals(state, "due", StringComparison.OrdinalIgnoreCase) ||
                                (!string.IsNullOrWhiteSpace(note) && ForumDueRegex.IsMatch(note));
                            if (updateDue)
                            {
                                string dueTitle = !string.IsNullOrWhiteSpace(title)
                                    ? title
                                    : string.Concat(product, " ", externalId).Trim();
                                if (!alertsByKey.ContainsKey(canonicalKey) &&
                                    !HasTopicId(alertsByKey.Values, externalId))
                                {
                                    AddOrKeepAlert(alertsByKey, new HealthAlertCard
                                    {
                                        DedupKey = canonicalKey,
                                        Category = HealthAlertCategory.ForumsDueForUpdate,
                                        RepoKey = product,
                                        ProductChannel = displayChannel,
                                        Title = dueTitle,
                                        Detail = !string.IsNullOrWhiteSpace(note) ? note : "forum thread update due",
                                        SourceUrl = url,
                                        ReplyDraft = replyDraft,
                                        Severity = HealthAlertSeverity.Warning,
                                        FirstSeenDate = firstSeenDate,
                                        FirstSeenIso = firstSeenDate.HasValue ? HealthFileIo.FormatIsoDate(firstSeenDate.Value) : observedRaw,
                                        AgeDays = ageDays,
                                        IsNewToday = isNewToday,
                                        SourceFeed = "outreach-registry",
                                    });
                                }

                                continue;
                            }
                        }

                        // Active review records with unrepliedCount > 0 not already covered.
                        if (string.Equals(srcKind, "review", StringComparison.OrdinalIgnoreCase))
                        {
                            int unreplied = HealthFileIo.GetInt(rec, "unrepliedCount");
                            if (unreplied > 0 && !IsReviewAlreadyCovered(alertsByKey.Values, product, displayChannel, canonicalKey))
                            {
                                string reviewTitle = !string.IsNullOrWhiteSpace(title)
                                    ? title
                                    : string.Concat(product, " reviews on ", displayChannel);
                                string reviewDetail = !string.IsNullOrWhiteSpace(text)
                                    ? text
                                    : string.Concat(unreplied.ToString(CultureInfo.InvariantCulture), " unreplied review(s) on ", displayChannel);
                                AddOrKeepAlert(alertsByKey, new HealthAlertCard
                                {
                                    DedupKey = canonicalKey,
                                    Category = HealthAlertCategory.UnrepliedUserReviews,
                                    RepoKey = product,
                                    ProductChannel = displayChannel,
                                    Title = reviewTitle,
                                    Detail = reviewDetail,
                                    SourceUrl = url,
                                    ReplyDraft = replyDraft,
                                    Severity = LowStarRegex.IsMatch(reviewDetail)
                                        ? HealthAlertSeverity.Critical
                                        : HealthAlertSeverity.Warning,
                                    FirstSeenDate = firstSeenDate,
                                    FirstSeenIso = firstSeenDate.HasValue ? HealthFileIo.FormatIsoDate(firstSeenDate.Value) : observedRaw,
                                    AgeDays = ageDays,
                                    IsNewToday = isNewToday,
                                    SourceFeed = "outreach-registry",
                                });
                            }

                            continue;
                        }

                        // Active forum-thread records waiting for answer, flagged as mention, or awaiting reply approval.
                        if (string.Equals(srcKind, "forum-thread", StringComparison.OrdinalIgnoreCase))
                        {
                            bool needsAttention = HealthFileIo.GetBool(rec, "waitingForAnswer") ||
                                HealthFileIo.GetBool(rec, "mention") ||
                                string.Equals(state, "pending-approval", StringComparison.OrdinalIgnoreCase) ||
                                string.Equals(state, "drafted", StringComparison.OrdinalIgnoreCase);
                            if (needsAttention &&
                                !alertsByKey.ContainsKey(canonicalKey) &&
                                !HasTopicId(alertsByKey.Values, externalId))
                            {
                                string mentionTitle = !string.IsNullOrWhiteSpace(title)
                                    ? title
                                    : string.Concat(product, " ", externalId).Trim();
                                string mentionDetail = !string.IsNullOrWhiteSpace(text)
                                    ? text
                                    : (!string.IsNullOrWhiteSpace(note) ? note : state);
                                AddOrKeepAlert(alertsByKey, new HealthAlertCard
                                {
                                    DedupKey = canonicalKey,
                                    Category = HealthAlertCategory.CommunityMentions,
                                    RepoKey = product,
                                    ProductChannel = displayChannel,
                                    Title = mentionTitle,
                                    Detail = mentionDetail,
                                    SourceUrl = url,
                                    ReplyDraft = replyDraft,
                                    Severity = HealthAlertSeverity.Warning,
                                    FirstSeenDate = firstSeenDate,
                                    FirstSeenIso = firstSeenDate.HasValue ? HealthFileIo.FormatIsoDate(firstSeenDate.Value) : observedRaw,
                                    AgeDays = ageDays,
                                    IsNewToday = isNewToday,
                                    SourceFeed = "outreach-registry",
                                });
                            }
                        }
                    }
                }

                // Include sourceStatus entries flagged unavailable/access-restricted with no corresponding record row.
                foreach (KeyValuePair<string, (string LastState, DateTimeOffset? LastSuccessAt, DateTimeOffset? LastObservedAt)> pair in sourceStatusMap)
                {
                    if (coveredStatusKeys.Contains(pair.Key))
                    {
                        continue;
                    }

                    bool isUnavailable = string.Equals(pair.Value.LastState, "unavailable", StringComparison.OrdinalIgnoreCase);
                    bool isRestricted = string.Equals(pair.Value.LastState, "access-restricted", StringComparison.OrdinalIgnoreCase);
                    if (!isUnavailable && !isRestricted)
                    {
                        continue;
                    }

                    warnings.Add(new UnreadableSourceItem
                    {
                        SourceKey = "outreach:" + pair.Key,
                        SourceName = pair.Key,
                        Status = isRestricted
                            ? UnreadableSourceStatus.AccessRestricted
                            : UnreadableSourceStatus.Unavailable,
                        Reason = pair.Value.LastState,
                        LastReadAt = pair.Value.LastSuccessAt ?? pair.Value.LastObservedAt,
                        Origin = "outreach-registry.json",
                    });
                }
            }
        }

        private static string BuildCanonicalSourceId(string platform, string kind, string externalId)
        {
            return string.Concat(
                (platform ?? string.Empty).Trim().ToLowerInvariant(),
                "|",
                (kind ?? string.Empty).Trim().ToLowerInvariant(),
                "|",
                (externalId ?? string.Empty).Trim());
        }

        private static void SplitOpenKey(string key, out string repo, out string title)
        {
            int idx = key.IndexOf('|');
            if (idx < 0)
            {
                repo = string.Empty;
                title = key.Trim();
                return;
            }

            repo = key.Substring(0, idx).Trim();
            title = key.Substring(idx + 1).Trim();
        }

        private static ParsedReportBullet? FindMatchingBullet(
            List<ParsedReportBullet> bullets,
            string section,
            string title,
            HashSet<ParsedReportBullet> used)
        {
            foreach (ParsedReportBullet bullet in bullets)
            {
                if (used.Contains(bullet))
                {
                    continue;
                }

                if (string.Equals(bullet.Section, section, StringComparison.OrdinalIgnoreCase) &&
                    string.Equals(bullet.Title, title, StringComparison.OrdinalIgnoreCase))
                {
                    return bullet;
                }
            }

            foreach (ParsedReportBullet bullet in bullets)
            {
                if (used.Contains(bullet))
                {
                    continue;
                }

                if (string.Equals(bullet.Title, title, StringComparison.OrdinalIgnoreCase))
                {
                    return bullet;
                }
            }

            return null;
        }

        private static HealthAlertCategory ClassifyCategory(string section, string title, string detail)
        {
            switch ((section ?? string.Empty).Trim().ToLowerInvariant())
            {
                case "publish":
                    return HealthAlertCategory.ReadyToPublish;
                case "stuck":
                case "review":
                    return HealthAlertCategory.StuckReviews;
                case "crash":
                    return HealthAlertCategory.StoreCrashesAnrs;
                case "forum-due":
                    return HealthAlertCategory.ForumsDueForUpdate;
                case "answer":
                    string combined = string.Concat(title, " ", detail);
                    if (ForumDueRegex.IsMatch(combined))
                    {
                        return HealthAlertCategory.ForumsDueForUpdate;
                    }

                    bool isForumOrReddit =
                        title.IndexOf("topic ", StringComparison.OrdinalIgnoreCase) >= 0 ||
                        title.StartsWith("Reddit r/", StringComparison.OrdinalIgnoreCase);
                    if (!isForumOrReddit && StoreReviewRegex.IsMatch(combined))
                    {
                        return HealthAlertCategory.UnrepliedUserReviews;
                    }

                    return HealthAlertCategory.CommunityMentions;
                default:
                    return HealthAlertCategory.CommunityMentions;
            }
        }

        private static HealthAlertSeverity ClassifySeverity(
            string section,
            HealthAlertCategory category,
            string title,
            string detail)
        {
            string normalizedSection = (section ?? string.Empty).Trim().ToLowerInvariant();
            if (category == HealthAlertCategory.StoreCrashesAnrs)
            {
                return HealthAlertSeverity.Critical;
            }

            if (category == HealthAlertCategory.StuckReviews)
            {
                if (normalizedSection == "review")
                {
                    return HealthAlertSeverity.Info;
                }

                return RejectedOrPolicyRegex.IsMatch(string.Concat(title, " ", detail))
                    ? HealthAlertSeverity.Critical
                    : HealthAlertSeverity.Warning;
            }

            if (category == HealthAlertCategory.UnrepliedUserReviews)
            {
                return LowStarRegex.IsMatch(string.Concat(title, " ", detail))
                    ? HealthAlertSeverity.Critical
                    : HealthAlertSeverity.Warning;
            }

            return HealthAlertSeverity.Warning;
        }

        private static string ExtractProductChannel(string title, string detail, string url)
        {
            Match reddit = RedditTitleRegex.Match(title);
            if (reddit.Success)
            {
                return reddit.Groups["ch"].Value;
            }

            Match channelMatch = OnChannelRegex.Match(string.Concat(title, " ", detail));
            if (channelMatch.Success)
            {
                return NormalizeChannelName(channelMatch.Groups["ch"].Value);
            }

            Match topicMatch = TopicIdRegex.Match(title);
            if (topicMatch.Success)
            {
                return ExtractForumChannelFromId(topicMatch.Groups["id"].Value);
            }

            if (title.IndexOf("Partner Center", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                return "Partner Center";
            }

            if (!string.IsNullOrWhiteSpace(url))
            {
                if (url.IndexOf("play.google.com", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    return "Google Play";
                }

                if (url.IndexOf("winget-pkgs", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    return "winget";
                }
            }

            return string.Empty;
        }

        private static string ExtractForumChannelFromId(string id)
        {
            if (string.IsNullOrWhiteSpace(id))
            {
                return "forum";
            }

            int colon = id.IndexOf(':');
            return colon > 0 ? id.Substring(0, colon) : "forum";
        }

        private static string NormalizeChannelName(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw))
            {
                return string.Empty;
            }

            string trimmed = raw.Trim();
            switch (trimmed.ToLowerInvariant())
            {
                case "play":
                case "google play":
                    return "Google Play";
                case "msstore":
                case "microsoft store":
                    return "Microsoft Store";
                case "edge":
                case "edge add-ons":
                    return "Edge Add-ons";
                case "chrome":
                case "chrome web store":
                    return "Chrome Web Store";
                case "vscode":
                case "vs code marketplace":
                    return "VS Code Marketplace";
                case "winget":
                    return "winget";
                default:
                    return trimmed;
            }
        }

        private static UnreadableSourceStatus ParsePartStatus(string statusText)
        {
            switch ((statusText ?? string.Empty).Trim().ToLowerInvariant())
            {
                case "partial":
                    return UnreadableSourceStatus.Partial;
                case "failed":
                    return UnreadableSourceStatus.Failed;
                case "not-run":
                    return UnreadableSourceStatus.NotRun;
                case "access-restricted":
                    return UnreadableSourceStatus.AccessRestricted;
                case "unavailable":
                    return UnreadableSourceStatus.Unavailable;
                default:
                    return UnreadableSourceStatus.Unreadable;
            }
        }

        private static void AddOrKeepAlert(Dictionary<string, HealthAlertCard> alertsByKey, HealthAlertCard card)
        {
            if (!alertsByKey.ContainsKey(card.DedupKey))
            {
                alertsByKey[card.DedupKey] = card;
            }
        }

        private static bool IsStoreCrashAlreadyCovered(
            IEnumerable<HealthAlertCard> existing,
            string repo,
            string friendlyChannel)
        {
            foreach (HealthAlertCard card in existing)
            {
                if (card.Category != HealthAlertCategory.StoreCrashesAnrs)
                {
                    continue;
                }

                if (!string.IsNullOrWhiteSpace(repo) &&
                    !string.Equals(card.RepoKey, repo, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                if (string.IsNullOrWhiteSpace(friendlyChannel) ||
                    string.Equals(card.ProductChannel, friendlyChannel, StringComparison.OrdinalIgnoreCase) ||
                    card.Title.IndexOf(friendlyChannel, StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    return true;
                }
            }

            return false;
        }

        private static bool IsReviewAlreadyCovered(
            IEnumerable<HealthAlertCard> existing,
            string product,
            string displayChannel,
            string canonicalKey)
        {
            foreach (HealthAlertCard card in existing)
            {
                if (card.Category != HealthAlertCategory.UnrepliedUserReviews)
                {
                    continue;
                }

                if (string.Equals(card.DedupKey, canonicalKey, StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }

                bool repoMatch = !string.IsNullOrWhiteSpace(product) &&
                    (string.Equals(card.RepoKey, product, StringComparison.OrdinalIgnoreCase) ||
                     card.Title.IndexOf(product, StringComparison.OrdinalIgnoreCase) >= 0);
                bool channelMatch = string.IsNullOrWhiteSpace(displayChannel) ||
                    string.Equals(card.ProductChannel, displayChannel, StringComparison.OrdinalIgnoreCase);
                if (repoMatch && channelMatch)
                {
                    return true;
                }
            }

            return false;
        }

        private static bool HasTopicId(IEnumerable<HealthAlertCard> existing, string topicId)
        {
            if (string.IsNullOrWhiteSpace(topicId))
            {
                return false;
            }

            foreach (HealthAlertCard card in existing)
            {
                if (card.Title.IndexOf(topicId, StringComparison.OrdinalIgnoreCase) >= 0 ||
                    card.DedupKey.IndexOf(topicId, StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    return true;
                }
            }

            return false;
        }

        private static bool HasMatchingTitle(IEnumerable<HealthAlertCard> existing, string title)
        {
            foreach (HealthAlertCard card in existing)
            {
                if (string.Equals(card.Title, title, StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }

            return false;
        }

        private static string InferRepoFromTickets(IReadOnlyList<HealthLinkedTicket> tickets)
        {
            foreach (HealthLinkedTicket ticket in tickets)
            {
                if (!string.IsNullOrWhiteSpace(ticket.RepoKey))
                {
                    return ticket.RepoKey;
                }
            }

            return string.Empty;
        }

        private static List<UnreadableSourceItem> DeduplicateWarnings(List<UnreadableSourceItem> warnings)
        {
            var result = new List<UnreadableSourceItem>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (UnreadableSourceItem item in warnings)
            {
                string key = string.IsNullOrWhiteSpace(item.SourceKey)
                    ? string.Concat(item.Origin, "|", item.SourceName, "|", item.Reason)
                    : item.SourceKey;
                if (seen.Add(key))
                {
                    result.Add(item);
                }
            }

            return result;
        }

        private sealed class ParsedRunRecord
        {
            public bool Present { get; set; }
            public DateTimeOffset? StartedAt { get; set; }
            public DateTimeOffset? FinishedAt { get; set; }
            public int ExitCode { get; set; }
            public int Attempts { get; set; }
            public string ReportPath { get; set; } = string.Empty;
            public List<UnreadableSourceItem> PartGaps { get; } = new List<UnreadableSourceItem>();
            public List<ParsedOpenEntry> OpenEntries { get; } = new List<ParsedOpenEntry>();
            public List<ParsedForumOpen> ForumOpenEntries { get; } = new List<ParsedForumOpen>();
            public List<string> Changes { get; set; } = new List<string>();
        }

        private sealed class ParsedOpenEntry
        {
            public string Key { get; init; } = string.Empty;
            public string Section { get; init; } = string.Empty;
            public string FirstSeen { get; init; } = string.Empty;
            public bool IsNew { get; init; }
        }

        private sealed class ParsedForumOpen
        {
            public string Id { get; init; } = string.Empty;
            public string Repo { get; init; } = string.Empty;
            public string Product { get; init; } = string.Empty;
            public string Url { get; init; } = string.Empty;
            public string Text { get; init; } = string.Empty;
            public string Since { get; init; } = string.Empty;
        }

        private sealed class ParsedStateSummary
        {
            public bool Present { get; set; }
            public string CheckedDate { get; set; } = string.Empty;
            public DateTimeOffset? CheckedAt { get; set; }
            public List<ParsedStateAlert> Alerts { get; } = new List<ParsedStateAlert>();
        }

        private sealed class ParsedStateAlert
        {
            public string Source { get; init; } = string.Empty;
            public string Severity { get; init; } = string.Empty;
            public string Kind { get; init; } = string.Empty;
            public string Message { get; init; } = string.Empty;
        }

        private sealed class ParsedReport
        {
            public List<ParsedReportBullet> Bullets { get; } = new List<ParsedReportBullet>();
            public List<UnreadableSourceItem> NotReadItems { get; } = new List<UnreadableSourceItem>();
            public List<string> LedgerBehind { get; } = new List<string>();
            public List<string> Changes { get; } = new List<string>();
            public List<string> Limits { get; } = new List<string>();
        }

        private sealed class ParsedReportBullet
        {
            public string Section { get; init; } = string.Empty;
            public bool IsNew { get; init; }
            public string Title { get; init; } = string.Empty;
            public string Detail { get; init; } = string.Empty;
            public string Since { get; init; } = string.Empty;
            public string Url { get; init; } = string.Empty;
            public string Draft { get; set; } = string.Empty;
            public List<HealthLinkedTicket> Tickets { get; } = new List<HealthLinkedTicket>();
        }
    }
}
