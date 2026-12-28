#nullable enable
// CANONR-1037 (child 1/5 of CANONR-0939): pure-.NET read-only reader for nightly.json
// with exact threshold and state parity to tools/harness/portfolio/lib/night.ps1.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Health
{
    public sealed class NightlyStateReader
    {
        public const double StaleThresholdHours = 30.0;
        public const double RunningThresholdHours = 6.0;

        private static readonly string[] WatchTimestampFields = new[]
        {
            "finishedUtc",
            "finishedAtUtc",
            "finishedAt",
            "utc",
            "at",
            "checkedAt",
            "date",
        };

        private static readonly Regex VerdictFailRegex = new Regex(
            @"^(fail|red)",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex StatusFailRegex = new Regex(
            @"^(fail|red|findings)",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        public NightlyStateSnapshot Read(
            string portfolioRoot,
            DateTimeOffset? now = null,
            IReadOnlyDictionary<string, string>? repoPathOverrides = null)
        {
            string safeRoot = portfolioRoot ?? string.Empty;
            string nightlyPath = string.IsNullOrWhiteSpace(safeRoot)
                ? string.Empty
                : Path.Combine(safeRoot, "nightly.json");
            IReadOnlyDictionary<string, string> repoPaths = repoPathOverrides ?? HealthFileIo.ReadRepoPathMap(safeRoot);
            return ReadFromFiles(nightlyPath, repoPaths, now);
        }

        public NightlyStateSnapshot ReadFromFiles(
            string nightlyJsonPath,
            IReadOnlyDictionary<string, string>? repoPaths = null,
            DateTimeOffset? now = null)
        {
            DateTimeOffset evaluatedAt = now ?? DateTimeOffset.Now;
            var warnings = new List<UnreadableSourceItem>();

            if (string.IsNullOrWhiteSpace(nightlyJsonPath) || !File.Exists(nightlyJsonPath))
            {
                return new NightlyStateSnapshot
                {
                    EvaluatedAt = evaluatedAt,
                    NightlyFilePath = nightlyJsonPath ?? string.Empty,
                    FileExists = false,
                    IsUnreadable = false,
                    Rows = Array.Empty<NightlyProjectRow>(),
                    Warnings = Array.Empty<UnreadableSourceItem>(),
                };
            }

            string raw;
            try
            {
                raw = HealthFileIo.ReadAllTextShared(nightlyJsonPath);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return BuildUnreadableSnapshot(evaluatedAt, nightlyJsonPath, ex.Message);
            }

            JsonDocument doc;
            try
            {
                doc = JsonDocument.Parse(raw);
            }
            catch (JsonException ex)
            {
                return BuildUnreadableSnapshot(evaluatedAt, nightlyJsonPath, ex.Message);
            }

            using (doc)
            {
                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    return BuildUnreadableSnapshot(evaluatedAt, nightlyJsonPath, "nightly.json root must be a JSON object");
                }

                var reporterRows = new Dictionary<string, JsonElement>(StringComparer.Ordinal);
                var watchEntries = new Dictionary<string, string>(StringComparer.Ordinal);

                if (HealthFileIo.TryGetProperty(doc.RootElement, "rows", out JsonElement rowsEl) &&
                    rowsEl.ValueKind == JsonValueKind.Object)
                {
                    foreach (JsonProperty prop in rowsEl.EnumerateObject())
                    {
                        reporterRows[prop.Name] = prop.Value;
                    }
                }

                if (HealthFileIo.TryGetProperty(doc.RootElement, "watch", out JsonElement watchEl) &&
                    watchEl.ValueKind == JsonValueKind.Object)
                {
                    foreach (JsonProperty prop in watchEl.EnumerateObject())
                    {
                        if (prop.Value.ValueKind == JsonValueKind.String)
                        {
                            watchEntries[prop.Name] = prop.Value.GetString() ?? string.Empty;
                        }
                    }
                }

                var allKeys = new HashSet<string>(reporterRows.Keys, StringComparer.Ordinal);
                foreach (string watchKey in watchEntries.Keys)
                {
                    allKeys.Add(watchKey);
                }

                List<string> sortedKeys = allKeys
                    .OrderBy(k => k, StringComparer.OrdinalIgnoreCase)
                    .ThenBy(k => k, StringComparer.Ordinal)
                    .ToList();

                var rows = new List<NightlyProjectRow>(sortedKeys.Count);
                foreach (string key in sortedKeys)
                {
                    string repoPath = ResolveRepoPath(key, repoPaths);
                    watchEntries.TryGetValue(key, out string? relWatch);
                    relWatch ??= string.Empty;

                    if (reporterRows.TryGetValue(key, out JsonElement rowElement))
                    {
                        NightlyProjectRow parsedRow = EvaluateReporterRow(
                            key,
                            repoPath,
                            relWatch,
                            rowElement,
                            evaluatedAt,
                            warnings);
                        rows.Add(parsedRow);
                    }
                    else
                    {
                        NightlyProjectRow watchRow = EvaluateWatchFile(
                            key,
                            repoPath,
                            relWatch,
                            evaluatedAt,
                            warnings);
                        rows.Add(watchRow);
                    }
                }

                return new NightlyStateSnapshot
                {
                    EvaluatedAt = evaluatedAt,
                    NightlyFilePath = nightlyJsonPath,
                    FileExists = true,
                    IsUnreadable = false,
                    Rows = rows.ToArray(),
                    Warnings = warnings.ToArray(),
                };
            }
        }

        private static NightlyStateSnapshot BuildUnreadableSnapshot(
            DateTimeOffset evaluatedAt,
            string nightlyJsonPath,
            string reason)
        {
            string safeReason = string.IsNullOrWhiteSpace(reason) ? "state file unreadable" : reason.Trim();
            return new NightlyStateSnapshot
            {
                EvaluatedAt = evaluatedAt,
                NightlyFilePath = nightlyJsonPath,
                FileExists = true,
                IsUnreadable = true,
                UnreadableReason = safeReason,
                Rows = Array.Empty<NightlyProjectRow>(),
                Warnings = new[]
                {
                    new UnreadableSourceItem
                    {
                        SourceKey = "nightly:state-file",
                        SourceName = "nightly.json",
                        Status = UnreadableSourceStatus.Unreadable,
                        Reason = safeReason,
                        Origin = "nightly.json",
                    },
                },
            };
        }

        private static string ResolveRepoPath(string key, IReadOnlyDictionary<string, string>? repoPaths)
        {
            if (repoPaths == null || repoPaths.Count == 0)
            {
                return string.Empty;
            }

            if (repoPaths.TryGetValue(key, out string? exact) && !string.IsNullOrWhiteSpace(exact))
            {
                return exact;
            }

            foreach (KeyValuePair<string, string> pair in repoPaths)
            {
                if (string.Equals(pair.Key, key, StringComparison.OrdinalIgnoreCase) &&
                    !string.IsNullOrWhiteSpace(pair.Value))
                {
                    return pair.Value;
                }
            }

            return string.Empty;
        }

        private static bool IsAwaitingNextNightRun(string repoPath, string ticket)
        {
            if (string.IsNullOrWhiteSpace(ticket) || !Directory.Exists(repoPath))
            {
                return false;
            }

            try
            {
                string journal = string.Empty;
                string specsDir = "PLAN";
                string profile = Path.Combine(repoPath, ".sza-profile.json");
                if (File.Exists(profile))
                {
                    using var doc = JsonDocument.Parse(HealthFileIo.ReadAllTextShared(profile));
                    if (doc.RootElement.TryGetProperty("paths", out JsonElement paths))
                    {
                        journal = HealthFileIo.GetString(paths, "journal");
                        string configured = HealthFileIo.GetString(paths, "specsDir");
                        if (!string.IsNullOrWhiteSpace(configured))
                        {
                            specsDir = configured;
                        }
                    }
                }

                string ledger = Path.Combine(repoPath, string.IsNullOrWhiteSpace(journal)
                    ? Path.Combine(specsDir, "spec-catalog.jsonl")
                    : journal);
                if (!File.Exists(ledger))
                {
                    return false;
                }

                using var stream = File.Open(ledger, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                using var reader = new StreamReader(stream);
                while (reader.ReadLine() is string line)
                {
                    if (!line.Contains(ticket, StringComparison.Ordinal))
                    {
                        continue;
                    }

                    try
                    {
                        using var row = JsonDocument.Parse(line);
                        if (HealthFileIo.GetString(row.RootElement, "id") == ticket)
                        {
                            return HealthFileIo.GetString(row.RootElement, "status") is "Implemented" or "Verified";
                        }
                    }
                    catch (JsonException)
                    {
                        // A writer may have left an incomplete line.
                        continue;
                    }
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException or ArgumentException or NotSupportedException)
            {
                // Optional ticket metadata must never hide the reported red result.
                return false;
            }

            return false;
        }

        private static NightlyProjectRow EvaluateReporterRow(
            string key,
            string repoPath,
            string relWatch,
            JsonElement rowElement,
            DateTimeOffset now,
            List<UnreadableSourceItem> warnings)
        {
            string resultFilePath = BuildResultFilePath(repoPath, relWatch);
            if (rowElement.ValueKind != JsonValueKind.Object)
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "nightly:" + key,
                    SourceName = "Nightly " + key,
                    Status = UnreadableSourceStatus.Unreadable,
                    Reason = "row is not a JSON object",
                    Origin = "nightly.json",
                });
                return new NightlyProjectRow
                {
                    RepoKey = key,
                    RepoPath = repoPath,
                    State = NightlyRunState.Unreadable,
                    IsFromReporterRow = true,
                    RelativeWatchPath = relWatch,
                    ResultFilePath = resultFilePath,
                    StatusSummary = "row has no readable time",
                    Diagnostic = "row is not a JSON object",
                };
            }

            string rawAt = HealthFileIo.GetString(rowElement, "at");
            if (!HealthFileIo.TryParseTimestamp(rawAt, out DateTimeOffset at))
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "nightly:" + key,
                    SourceName = "Nightly " + key,
                    Status = UnreadableSourceStatus.Unreadable,
                    Reason = "row has no readable time",
                    Origin = "nightly.json",
                });
                return new NightlyProjectRow
                {
                    RepoKey = key,
                    RepoPath = repoPath,
                    State = NightlyRunState.Unreadable,
                    IsFromReporterRow = true,
                    TicketId = HealthFileIo.GetString(rowElement, "ticket"),
                    Failures = HealthFileIo.GetStringList(rowElement, "failures"),
                    RelativeWatchPath = relWatch,
                    ResultFilePath = resultFilePath,
                    StatusSummary = "row has no readable time",
                    Diagnostic = string.IsNullOrWhiteSpace(rawAt) ? "missing 'at'" : "invalid 'at': " + rawAt,
                };
            }

            string stateText = HealthFileIo.GetString(rowElement, "state");
            string ticket = HealthFileIo.GetString(rowElement, "ticket");
            IReadOnlyList<string> failures = HealthFileIo.GetStringList(rowElement, "failures");
            double hours = (now - at).TotalHours;
            string atStamp = HealthFileIo.FormatLocalStamp(at);

            if (string.Equals(stateText, "started", StringComparison.Ordinal))
            {
                bool stuck = hours >= RunningThresholdHours;
                return new NightlyProjectRow
                {
                    RepoKey = key,
                    RepoPath = repoPath,
                    State = stuck ? NightlyRunState.StuckRunning : NightlyRunState.Running,
                    IsFromReporterRow = true,
                    LastRunAt = at,
                    TicketId = ticket,
                    Failures = failures,
                    RelativeWatchPath = relWatch,
                    ResultFilePath = resultFilePath,
                    StatusSummary = stuck
                        ? string.Concat("did not finish (started ", atStamp, ")")
                        : string.Concat("running since ", atStamp),
                };
            }

            bool isStale = hours >= StaleThresholdHours;
            string ticketPart = string.IsNullOrWhiteSpace(ticket) ? ", no ticket" : string.Concat(", ", ticket);
            string oldPart = isStale ? string.Concat(" - no run since ", atStamp) : string.Empty;

            if (string.Equals(stateText, "red", StringComparison.Ordinal))
            {
                bool awaiting = IsAwaitingNextNightRun(repoPath, ticket);
                string rawRedSince = HealthFileIo.GetString(rowElement, "redSince");
                DateTimeOffset effectiveRedSince = HealthFileIo.TryParseTimestamp(rawRedSince, out DateTimeOffset parsedRedSince)
                    ? parsedRedSince
                    : at;
                TimeSpan streak = now > effectiveRedSince ? now - effectiveRedSince : TimeSpan.Zero;

                return new NightlyProjectRow
                {
                    RepoKey = key,
                    RepoPath = repoPath,
                    State = NightlyRunState.Red,
                    IsFromReporterRow = true,
                    IsStale = isStale,
                    IsLastResultRed = true,
                    LastRunAt = at,
                    IsAwaitingNextNightRun = awaiting,
                    RedSince = effectiveRedSince,
                    RedStreak = streak,
                    TicketId = ticket,
                    Failures = failures,
                    RelativeWatchPath = relWatch,
                    ResultFilePath = resultFilePath,
                    StatusSummary = string.Concat("red since ", HealthFileIo.FormatLocalStamp(effectiveRedSince), ticketPart, oldPart,
                        awaiting ? " (fix closed, awaiting next night run)" : string.Empty),
                };
            }

            if (string.Equals(stateText, "oldTree", StringComparison.Ordinal))
            {
                return new NightlyProjectRow
                {
                    RepoKey = key,
                    RepoPath = repoPath,
                    State = NightlyRunState.OldTree,
                    IsFromReporterRow = true,
                    IsStale = isStale,
                    LastRunAt = at,
                    TicketId = ticket,
                    Failures = failures,
                    RelativeWatchPath = relWatch,
                    ResultFilePath = resultFilePath,
                    StatusSummary = string.Concat("tested an old tree (", atStamp, ")", oldPart),
                };
            }

            if (isStale && (string.IsNullOrEmpty(stateText) || string.Equals(stateText, "green", StringComparison.Ordinal)))
            {
                return new NightlyProjectRow
                {
                    RepoKey = key,
                    RepoPath = repoPath,
                    State = NightlyRunState.Stale,
                    IsFromReporterRow = true,
                    IsStale = true,
                    LastRunAt = at,
                    TicketId = ticket,
                    Failures = failures,
                    RelativeWatchPath = relWatch,
                    ResultFilePath = resultFilePath,
                    StatusSummary = string.Concat("did not run since ", atStamp),
                };
            }

            if (string.IsNullOrEmpty(stateText) || string.Equals(stateText, "green", StringComparison.Ordinal))
            {
                return new NightlyProjectRow
                {
                    RepoKey = key,
                    RepoPath = repoPath,
                    State = NightlyRunState.Green,
                    IsFromReporterRow = true,
                    LastRunAt = at,
                    TicketId = ticket,
                    Failures = failures,
                    RelativeWatchPath = relWatch,
                    ResultFilePath = resultFilePath,
                    StatusSummary = string.Concat("green (", atStamp, ")"),
                };
            }

            string unknownReason = string.Concat("unrecognized row state '", stateText, "'");
            warnings.Add(new UnreadableSourceItem
            {
                SourceKey = "nightly:" + key,
                SourceName = "Nightly " + key,
                Status = UnreadableSourceStatus.Unreadable,
                Reason = unknownReason,
                LastReadAt = at,
                Origin = "nightly.json",
            });
            return new NightlyProjectRow
            {
                RepoKey = key,
                RepoPath = repoPath,
                State = NightlyRunState.Unreadable,
                IsFromReporterRow = true,
                LastRunAt = at,
                TicketId = ticket,
                Failures = failures,
                RelativeWatchPath = relWatch,
                ResultFilePath = resultFilePath,
                StatusSummary = unknownReason,
                Diagnostic = unknownReason,
            };
        }

        private static NightlyProjectRow EvaluateWatchFile(
            string key,
            string repoPath,
            string relWatch,
            DateTimeOffset now,
            List<UnreadableSourceItem> warnings)
        {
            if (string.IsNullOrWhiteSpace(repoPath))
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "nightly-watch:" + key,
                    SourceName = "Nightly " + key,
                    Status = UnreadableSourceStatus.Unreadable,
                    Reason = "not a registered project",
                    Origin = "nightly.json",
                });
                return new NightlyProjectRow
                {
                    RepoKey = key,
                    State = NightlyRunState.Unreadable,
                    IsFromReporterRow = false,
                    RelativeWatchPath = relWatch,
                    StatusSummary = "not a registered project",
                    Diagnostic = "project key missing from repos.json",
                };
            }

            string resultFilePath = BuildResultFilePath(repoPath, relWatch);
            if (string.IsNullOrWhiteSpace(resultFilePath) || !File.Exists(resultFilePath))
            {
                return new NightlyProjectRow
                {
                    RepoKey = key,
                    RepoPath = repoPath,
                    State = NightlyRunState.NeverRan,
                    IsFromReporterRow = false,
                    RelativeWatchPath = relWatch,
                    ResultFilePath = resultFilePath,
                    StatusSummary = "never ran (no result file)",
                };
            }

            string raw;
            try
            {
                raw = HealthFileIo.ReadAllTextShared(resultFilePath);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                warnings.Add(new UnreadableSourceItem
                {
                    SourceKey = "nightly-watch:" + key,
                    SourceName = "Nightly " + key,
                    Status = UnreadableSourceStatus.Unreadable,
                    Reason = "result file is unreadable: " + ex.Message,
                    Origin = resultFilePath,
                });
                return new NightlyProjectRow
                {
                    RepoKey = key,
                    RepoPath = repoPath,
                    State = NightlyRunState.Unreadable,
                    IsFromReporterRow = false,
                    RelativeWatchPath = relWatch,
                    ResultFilePath = resultFilePath,
                    StatusSummary = "result file is unreadable",
                    Diagnostic = ex.Message,
                };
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
                    SourceKey = "nightly-watch:" + key,
                    SourceName = "Nightly " + key,
                    Status = UnreadableSourceStatus.Unreadable,
                    Reason = "result file is unreadable: " + ex.Message,
                    Origin = resultFilePath,
                });
                return new NightlyProjectRow
                {
                    RepoKey = key,
                    RepoPath = repoPath,
                    State = NightlyRunState.Unreadable,
                    IsFromReporterRow = false,
                    RelativeWatchPath = relWatch,
                    ResultFilePath = resultFilePath,
                    StatusSummary = "result file is unreadable",
                    Diagnostic = ex.Message,
                };
            }

            using (doc)
            {
                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    warnings.Add(new UnreadableSourceItem
                    {
                        SourceKey = "nightly-watch:" + key,
                        SourceName = "Nightly " + key,
                        Status = UnreadableSourceStatus.Unreadable,
                        Reason = "result file is unreadable",
                        Origin = resultFilePath,
                    });
                    return new NightlyProjectRow
                    {
                        RepoKey = key,
                        RepoPath = repoPath,
                        State = NightlyRunState.Unreadable,
                        IsFromReporterRow = false,
                        RelativeWatchPath = relWatch,
                        ResultFilePath = resultFilePath,
                        StatusSummary = "result file is unreadable",
                        Diagnostic = "result JSON root must be an object",
                    };
                }

                JsonElement root = doc.RootElement;
                DateTimeOffset? at = null;
                foreach (string field in WatchTimestampFields)
                {
                    string candidate = HealthFileIo.GetString(root, field);
                    if (HealthFileIo.TryParseTimestamp(candidate, out DateTimeOffset parsed))
                    {
                        at = parsed;
                        break;
                    }
                }

                if (!at.HasValue)
                {
                    warnings.Add(new UnreadableSourceItem
                    {
                        SourceKey = "nightly-watch:" + key,
                        SourceName = "Nightly " + key,
                        Status = UnreadableSourceStatus.Unreadable,
                        Reason = "result file has no readable time",
                        Origin = resultFilePath,
                    });
                    return new NightlyProjectRow
                    {
                        RepoKey = key,
                        RepoPath = repoPath,
                        State = NightlyRunState.Unreadable,
                        IsFromReporterRow = false,
                        RelativeWatchPath = relWatch,
                        ResultFilePath = resultFilePath,
                        StatusSummary = "result file has no readable time",
                        Diagnostic = "none of finishedUtc/finishedAtUtc/finishedAt/utc/at/checkedAt/date was readable",
                    };
                }

                bool red = IsWatchResultRed(root);
                string ticket = HealthFileIo.GetString(root, "ticket");
                IReadOnlyList<string> failures = HealthFileIo.GetStringList(root, "failures");
                string stamp = HealthFileIo.FormatLocalStamp(at.Value);
                double hours = (now - at.Value).TotalHours;

                if (hours >= StaleThresholdHours)
                {
                    return new NightlyProjectRow
                    {
                        RepoKey = key,
                        RepoPath = repoPath,
                        State = NightlyRunState.Stale,
                        IsFromReporterRow = false,
                        IsStale = true,
                        IsLastResultRed = red,
                        LastRunAt = at.Value,
                        TicketId = ticket,
                        Failures = failures,
                        RelativeWatchPath = relWatch,
                        ResultFilePath = resultFilePath,
                        StatusSummary = string.Concat("no result since ", stamp, " (last: ", red ? "red" : "green", ")"),
                    };
                }

                if (red)
                {
                    TimeSpan streak = now > at.Value ? now - at.Value : TimeSpan.Zero;
                    return new NightlyProjectRow
                    {
                        RepoKey = key,
                        RepoPath = repoPath,
                        State = NightlyRunState.Red,
                        IsFromReporterRow = false,
                        IsLastResultRed = true,
                        LastRunAt = at.Value,
                        RedSince = at.Value,
                        RedStreak = streak,
                        TicketId = ticket,
                        Failures = failures,
                        RelativeWatchPath = relWatch,
                        ResultFilePath = resultFilePath,
                        StatusSummary = string.Concat("red (", stamp, ")"),
                    };
                }

                string isolationMode = HealthFileIo.GetString(root, "isolationMode");
                if (string.Equals(isolationMode, "git-clone", StringComparison.Ordinal))
                {
                    return new NightlyProjectRow
                    {
                        RepoKey = key,
                        RepoPath = repoPath,
                        State = NightlyRunState.OldTree,
                        IsFromReporterRow = false,
                        LastRunAt = at.Value,
                        TicketId = ticket,
                        Failures = failures,
                        RelativeWatchPath = relWatch,
                        ResultFilePath = resultFilePath,
                        StatusSummary = string.Concat("tested an old tree (last commit, ", stamp, ")"),
                    };
                }

                return new NightlyProjectRow
                {
                    RepoKey = key,
                    RepoPath = repoPath,
                    State = NightlyRunState.Green,
                    IsFromReporterRow = false,
                    LastRunAt = at.Value,
                    TicketId = ticket,
                    Failures = failures,
                    RelativeWatchPath = relWatch,
                    ResultFilePath = resultFilePath,
                    StatusSummary = string.Concat("green (", stamp, ")"),
                };
            }
        }

        private static bool IsWatchResultRed(JsonElement root)
        {
            if (HealthFileIo.TryGetProperty(root, "ok", out JsonElement okEl))
            {
                bool isTruthy = okEl.ValueKind switch
                {
                    JsonValueKind.True => true,
                    JsonValueKind.False => false,
                    JsonValueKind.Number => okEl.TryGetDouble(out double d) && d != 0.0,
                    JsonValueKind.String => !string.IsNullOrEmpty(okEl.GetString()) &&
                        !string.Equals(okEl.GetString(), "false", StringComparison.OrdinalIgnoreCase) &&
                        !string.Equals(okEl.GetString(), "0", StringComparison.Ordinal),
                    _ => false,
                };
                if (!isTruthy)
                {
                    return true;
                }
            }

            if (HealthFileIo.TryGetProperty(root, "exitCode", out JsonElement exitEl))
            {
                string exitText = exitEl.ValueKind switch
                {
                    JsonValueKind.String => exitEl.GetString() ?? string.Empty,
                    JsonValueKind.Number => exitEl.GetRawText(),
                    JsonValueKind.True => "True",
                    JsonValueKind.False => "False",
                    _ => string.Empty,
                };
                if (!string.Equals(exitText, "0", StringComparison.Ordinal))
                {
                    return true;
                }
            }

            string verdict = HealthFileIo.GetString(root, "verdict");
            if (!string.IsNullOrEmpty(verdict) && VerdictFailRegex.IsMatch(verdict))
            {
                return true;
            }

            string status = HealthFileIo.GetString(root, "status");
            if (!string.IsNullOrEmpty(status) && StatusFailRegex.IsMatch(status))
            {
                return true;
            }

            return false;
        }

        private static string BuildResultFilePath(string repoPath, string relWatch)
        {
            if (string.IsNullOrWhiteSpace(relWatch))
            {
                return string.Empty;
            }

            if (Path.IsPathRooted(relWatch))
            {
                return Path.GetFullPath(relWatch);
            }

            if (string.IsNullOrWhiteSpace(repoPath))
            {
                return string.Empty;
            }

            try
            {
                return Path.GetFullPath(Path.Combine(repoPath, relWatch));
            }
            catch (ArgumentException)
            {
                return string.Empty;
            }
            catch (PathTooLongException)
            {
                return string.Empty;
            }
        }
    }
}
