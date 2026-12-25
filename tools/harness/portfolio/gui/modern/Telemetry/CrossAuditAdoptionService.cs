#nullable enable
// CANONR-1055 (child 2/5 of CANONR-0942): non-locking readers for run/cross-audit.json,
// repos.json/registry.json crossModelAudit config, and own-programs-adoption.json, plus
// CLI delegation helpers strictly through IPortfolioDataService.RunPqCommandAsync.
// Zero WPF, zero UiKit, zero WinForms, zero network calls, zero direct file writes.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;

namespace PQShell.Modern.Telemetry
{
    public enum CrossAuditEntryStatus
    {
        Unknown = 0,
        Pending = 1,
        Passed = 2,
        Bounced = 3,
        Skipped = 4,
        Capped = 5
    }

    public sealed class CrossAuditConfig
    {
        public static readonly CrossAuditConfig Default = new CrossAuditConfig();

        public bool Enabled { get; init; }
        public int MinGrade { get; init; } = 50;
        public bool AuditCheckFreeImplemented { get; init; } = true;
        public bool AllowSameProviderStronger { get; init; } = true;
        public bool AllowMetered { get; init; }
        public int MaxBounces { get; init; } = 2;

        public static CrossAuditConfig LoadFromPortfolio(string? portfolioRoot)
        {
            if (string.IsNullOrWhiteSpace(portfolioRoot))
            {
                return Default;
            }

            string? path = CrossAuditAdoptionService.ResolveRegistryPath(portfolioRoot);
            if (path == null)
            {
                return Default;
            }

            try
            {
                string json = CrossAuditAdoptionService.ReadSharedText(path);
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

        public static CrossAuditConfig ParseFromRegistryJson(string? json)
        {
            if (string.IsNullOrWhiteSpace(json))
            {
                return Default;
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(CrossAuditAdoptionService.StripBom(json));
                return ParseFromRegistryElement(doc.RootElement);
            }
            catch (JsonException)
            {
                return Default;
            }
        }

        public static CrossAuditConfig ParseFromRegistryElement(JsonElement root)
        {
            if (root.ValueKind != JsonValueKind.Object)
            {
                return Default;
            }

            if (!root.TryGetProperty("crossModelAudit", out JsonElement raw) || raw.ValueKind != JsonValueKind.Object)
            {
                return Default;
            }

            bool enabled = ReadBoolOrDefault(raw, "enabled", defaultValue: false);
            bool auditCheckFree = ReadBoolOrDefault(raw, "auditCheckFreeImplemented", defaultValue: true);
            bool allowSameProviderStronger = ReadBoolOrDefault(raw, "allowSameProviderStronger", defaultValue: true);
            bool allowMetered = ReadBoolOrDefault(raw, "allowMetered", defaultValue: false);

            int minGrade = 50;
            if (raw.TryGetProperty("minGrade", out JsonElement mgEl) &&
                TryReadStrictInt(mgEl, out int mg) &&
                mg >= 0 && mg <= 100)
            {
                minGrade = mg;
            }

            int maxBounces = 2;
            if (raw.TryGetProperty("maxBounces", out JsonElement mbEl) &&
                TryReadStrictInt(mbEl, out int mb) &&
                mb >= 1 && mb <= 5)
            {
                maxBounces = mb;
            }

            return new CrossAuditConfig
            {
                Enabled = enabled,
                MinGrade = minGrade,
                AuditCheckFreeImplemented = auditCheckFree,
                AllowSameProviderStronger = allowSameProviderStronger,
                AllowMetered = allowMetered,
                MaxBounces = maxBounces
            };
        }

        private static bool ReadBoolOrDefault(JsonElement obj, string propertyName, bool defaultValue)
        {
            if (!obj.TryGetProperty(propertyName, out JsonElement el))
            {
                return defaultValue;
            }

            if (el.ValueKind == JsonValueKind.True)
            {
                return true;
            }

            if (el.ValueKind == JsonValueKind.False)
            {
                return false;
            }

            return defaultValue;
        }

        private static bool TryReadStrictInt(JsonElement el, out int value)
        {
            value = 0;
            if (el.ValueKind != JsonValueKind.Number)
            {
                return false;
            }

            return el.TryGetInt32(out value);
        }
    }

    public sealed class CrossAuditEntry
    {
        public string Key { get; init; } = string.Empty;
        public string Repo { get; init; } = string.Empty;
        public string Id { get; init; } = string.Empty;
        public string Status { get; init; } = string.Empty;
        public CrossAuditEntryStatus StatusKind { get; init; } = CrossAuditEntryStatus.Unknown;
        public string Trigger { get; init; } = string.Empty;
        public int Grade { get; init; } = 50;
        public string StatusAtClose { get; init; } = string.Empty;
        public string ImplementerAgent { get; init; } = string.Empty;
        public string ImplementerModel { get; init; } = string.Empty;
        public int ImplementerRouteMax { get; init; } = 100;
        public string ImplementerPass { get; init; } = string.Empty;
        public string ReviewerAgent { get; init; } = string.Empty;
        public string ReviewerModel { get; init; } = string.Empty;
        public int Bounces { get; init; }
        public int AuditAttempts { get; init; }
        public string SkipReason { get; init; } = string.Empty;
        public string QueuedAtRaw { get; init; } = string.Empty;
        public DateTimeOffset? QueuedAt { get; init; }
        public string UpdatedAtRaw { get; init; } = string.Empty;
        public DateTimeOffset? UpdatedAt { get; init; }
        public bool CanRequeue => !string.IsNullOrWhiteSpace(Repo) && !string.IsNullOrWhiteSpace(Id);
    }

    public sealed class CrossAuditSnapshot
    {
        public bool Present { get; init; }
        public string SchemaVersion { get; init; } = "1.0";
        public string Path { get; init; } = string.Empty;
        public string Error { get; init; } = string.Empty;
        public CrossAuditConfig Config { get; init; } = CrossAuditConfig.Default;
        public int PendingCount { get; init; }
        public int PassedCount { get; init; }
        public int BouncedCount { get; init; }
        public int SkippedCount { get; init; }
        public int SkippedNoReviewerCount { get; init; }
        public int SkippedFailedCount { get; init; }
        public int SkippedReopenedCount { get; init; }
        public int CappedCount { get; init; }
        public int TotalCount => AllItems.Count;
        public IReadOnlyList<CrossAuditEntry> PendingItems { get; init; } = Array.Empty<CrossAuditEntry>();
        public IReadOnlyList<CrossAuditEntry> SkippedItems { get; init; } = Array.Empty<CrossAuditEntry>();
        public IReadOnlyList<CrossAuditEntry> CappedItems { get; init; } = Array.Empty<CrossAuditEntry>();
        public IReadOnlyList<CrossAuditEntry> PassedItems { get; init; } = Array.Empty<CrossAuditEntry>();
        public IReadOnlyList<CrossAuditEntry> BouncedItems { get; init; } = Array.Empty<CrossAuditEntry>();
        public IReadOnlyList<CrossAuditEntry> AllItems { get; init; } = Array.Empty<CrossAuditEntry>();
    }

    public sealed class OwnProgramsProjectAdoption
    {
        public string Project { get; init; } = string.Empty;
        public int Own { get; init; }
        public int Bypass { get; init; }
        public int Total { get; init; }
        public double SharePct { get; init; }
        public int MissingReason { get; init; }
    }

    public sealed class OwnProgramsAdoptionSnapshot
    {
        public bool Present { get; init; }
        public string Path { get; init; } = string.Empty;
        public string GeneratedAt { get; init; } = string.Empty;
        public string Date { get; init; } = string.Empty;
        public string PeriodSince { get; init; } = string.Empty;
        public string PeriodUntil { get; init; } = string.Empty;
        public string PeriodDisplay =>
            !string.IsNullOrEmpty(PeriodSince) && !string.IsNullOrEmpty(PeriodUntil)
                ? string.Concat(PeriodSince, "..", PeriodUntil)
                : string.Empty;
        public int Own { get; init; }
        public int Bypass { get; init; }
        public int Total => Own + Bypass;
        public double SharePct { get; init; }
        public int MissingReason { get; init; }
        public IReadOnlyList<OwnProgramsProjectAdoption> Projects { get; init; } = Array.Empty<OwnProgramsProjectAdoption>();
    }

    public sealed class CrossAuditAdoptionService
    {
        private readonly IPortfolioDataService? _dataService;

        public CrossAuditAdoptionService(IPortfolioDataService? dataService = null)
        {
            _dataService = dataService;
        }

        public static IReadOnlyList<string> BuildSetCrossAuditEnabledArguments(bool enabled)
        {
            return new[] { "cross-audit", enabled ? "on" : "off", "-Json" };
        }

        public static IReadOnlyList<string> BuildRequeueTicketArguments(string repo, string id)
        {
            string cleanRepo = (repo ?? string.Empty).Trim();
            string cleanId = (id ?? string.Empty).Trim();
            return new[] { "cross-audit", string.Concat(cleanRepo, ":", cleanId), "-Json" };
        }

        public Task<PortfolioCliResult> SetCrossAuditEnabledAsync(bool enabled, CancellationToken ct = default)
        {
            if (_dataService == null)
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Portfolio data service is not configured."
                });
            }

            return _dataService.RunPqCommandAsync(BuildSetCrossAuditEnabledArguments(enabled), ct);
        }

        public Task<PortfolioCliResult> RequeueTicketAsync(string repo, string id, CancellationToken ct = default)
        {
            string cleanRepo = (repo ?? string.Empty).Trim();
            string cleanId = (id ?? string.Empty).Trim();
            if (!IsValidTargetSegment(cleanRepo) || !IsValidTargetSegment(cleanId))
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Both repository key and ticket id must be non-empty plain identifiers without whitespace, colons, or path separators."
                });
            }

            if (_dataService == null)
            {
                return Task.FromResult(new PortfolioCliResult
                {
                    ExitCode = 2,
                    ErrorOutput = "Portfolio data service is not configured."
                });
            }

            return _dataService.RunPqCommandAsync(BuildRequeueTicketArguments(cleanRepo, cleanId), ct);
        }

        public CrossAuditSnapshot ReadCrossAuditSnapshot(string? portfolioRoot = null)
        {
            string? root = ResolvePortfolioRoot(portfolioRoot);
            if (string.IsNullOrWhiteSpace(root))
            {
                return new CrossAuditSnapshot
                {
                    Present = false,
                    Config = CrossAuditConfig.Default
                };
            }

            CrossAuditConfig config = CrossAuditConfig.LoadFromPortfolio(root);
            string statePath = Path.Combine(root, "run", "cross-audit.json");
            if (!File.Exists(statePath))
            {
                return new CrossAuditSnapshot
                {
                    Present = false,
                    Path = statePath,
                    Config = config
                };
            }

            string json;
            try
            {
                json = ReadSharedText(statePath);
            }
            catch (IOException ex)
            {
                return new CrossAuditSnapshot
                {
                    Present = false,
                    Path = statePath,
                    Error = ex.Message,
                    Config = config
                };
            }
            catch (UnauthorizedAccessException ex)
            {
                return new CrossAuditSnapshot
                {
                    Present = false,
                    Path = statePath,
                    Error = ex.Message,
                    Config = config
                };
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(StripBom(json));
                JsonElement el = doc.RootElement;
                if (el.ValueKind != JsonValueKind.Object)
                {
                    return new CrossAuditSnapshot
                    {
                        Present = false,
                        Path = statePath,
                        Error = "cross-audit.json root must be a JSON object.",
                        Config = config
                    };
                }

                string schemaVersion = GetString(el, "schemaVersion");
                if (string.IsNullOrEmpty(schemaVersion))
                {
                    schemaVersion = "1.0";
                }

                var pending = new List<CrossAuditEntry>();
                var skipped = new List<CrossAuditEntry>();
                var capped = new List<CrossAuditEntry>();
                var passed = new List<CrossAuditEntry>();
                var bounced = new List<CrossAuditEntry>();
                var all = new List<CrossAuditEntry>();
                int skippedNoReviewer = 0;
                int skippedFailed = 0;
                int skippedReopened = 0;

                if (el.TryGetProperty("entries", out JsonElement entriesEl) && entriesEl.ValueKind == JsonValueKind.Object)
                {
                    foreach (JsonProperty prop in entriesEl.EnumerateObject())
                    {
                        if (prop.Value.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        CrossAuditEntry entry = ParseCrossAuditEntry(prop.Name, prop.Value);
                        all.Add(entry);

                        switch (entry.StatusKind)
                        {
                            case CrossAuditEntryStatus.Pending:
                                pending.Add(entry);
                                break;
                            case CrossAuditEntryStatus.Skipped:
                                skipped.Add(entry);
                                if (string.Equals(entry.SkipReason, "noQualifyingReviewer", StringComparison.Ordinal))
                                {
                                    skippedNoReviewer++;
                                }
                                else if (string.Equals(entry.SkipReason, "auditFailed", StringComparison.Ordinal))
                                {
                                    skippedFailed++;
                                }
                                else if (string.Equals(entry.SkipReason, "reopened", StringComparison.Ordinal))
                                {
                                    skippedReopened++;
                                }
                                break;
                            case CrossAuditEntryStatus.Capped:
                                capped.Add(entry);
                                break;
                            case CrossAuditEntryStatus.Passed:
                                passed.Add(entry);
                                break;
                            case CrossAuditEntryStatus.Bounced:
                                bounced.Add(entry);
                                break;
                        }
                    }
                }

                pending.Sort(ComparePendingAsc);
                skipped.Sort(CompareUpdatedDesc);
                capped.Sort(CompareUpdatedDesc);
                passed.Sort(CompareUpdatedDesc);
                bounced.Sort(CompareUpdatedDesc);
                all.Sort(CompareUpdatedDesc);

                return new CrossAuditSnapshot
                {
                    Present = true,
                    SchemaVersion = schemaVersion,
                    Path = statePath,
                    Config = config,
                    PendingCount = pending.Count,
                    PassedCount = passed.Count,
                    BouncedCount = bounced.Count,
                    SkippedCount = skipped.Count,
                    SkippedNoReviewerCount = skippedNoReviewer,
                    SkippedFailedCount = skippedFailed,
                    SkippedReopenedCount = skippedReopened,
                    CappedCount = capped.Count,
                    PendingItems = pending,
                    SkippedItems = skipped,
                    CappedItems = capped,
                    PassedItems = passed,
                    BouncedItems = bounced,
                    AllItems = all
                };
            }
            catch (JsonException ex)
            {
                return new CrossAuditSnapshot
                {
                    Present = false,
                    Path = statePath,
                    Error = ex.Message,
                    Config = config
                };
            }
        }

        public OwnProgramsAdoptionSnapshot ReadOwnProgramsAdoption(string? portfolioRoot = null)
        {
            string? root = ResolvePortfolioRoot(portfolioRoot);
            if (string.IsNullOrWhiteSpace(root))
            {
                return new OwnProgramsAdoptionSnapshot { Present = false };
            }

            string snapshotPath = Path.Combine(root, "own-programs-adoption.json");
            if (!File.Exists(snapshotPath))
            {
                return new OwnProgramsAdoptionSnapshot
                {
                    Present = false,
                    Path = snapshotPath
                };
            }

            string json;
            try
            {
                json = ReadSharedText(snapshotPath);
            }
            catch (IOException)
            {
                return new OwnProgramsAdoptionSnapshot
                {
                    Present = false,
                    Path = snapshotPath
                };
            }
            catch (UnauthorizedAccessException)
            {
                return new OwnProgramsAdoptionSnapshot
                {
                    Present = false,
                    Path = snapshotPath
                };
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(StripBom(json));
                JsonElement rootEl = doc.RootElement;
                if (rootEl.ValueKind != JsonValueKind.Object)
                {
                    return new OwnProgramsAdoptionSnapshot { Present = false, Path = snapshotPath };
                }

                if (!rootEl.TryGetProperty("totals", out JsonElement totalsEl) ||
                    totalsEl.ValueKind != JsonValueKind.Object ||
                    !totalsEl.TryGetProperty("own", out JsonElement ownTotalEl) ||
                    !totalsEl.TryGetProperty("bypass", out JsonElement bypassTotalEl))
                {
                    return new OwnProgramsAdoptionSnapshot { Present = false, Path = snapshotPath };
                }

                int totalOwn = ReadInt(ownTotalEl, 0);
                int totalBypass = ReadInt(bypassTotalEl, 0);
                double shareTotal = GetDouble(totalsEl, "sharePct", 0.0);
                int missingTotal = 0;
                if (totalsEl.TryGetProperty("fallbackReason", out JsonElement missObj) &&
                    missObj.ValueKind == JsonValueKind.Object)
                {
                    missingTotal = GetInt(missObj, "missing", 0);
                }

                Dictionary<string, string> repoByFolder = LoadRepoKeyByFolder(root);
                var merged = new Dictionary<string, (int Own, int Bypass, int Missing)>(StringComparer.OrdinalIgnoreCase);
                if (rootEl.TryGetProperty("byProject", out JsonElement byProjectEl) &&
                    byProjectEl.ValueKind == JsonValueKind.Object)
                {
                    foreach (JsonProperty prop in byProjectEl.EnumerateObject())
                    {
                        if (prop.Value.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        int o = GetInt(prop.Value, "own", 0);
                        int b = GetInt(prop.Value, "bypass", 0);
                        int m = GetInt(prop.Value, "fallbackReasonMissing", 0);
                        if (o + b <= 0)
                        {
                            continue;
                        }

                        string rawName = prop.Name;
                        string key = repoByFolder.TryGetValue(rawName, out string? mapped) ? mapped : rawName;
                        if (merged.TryGetValue(key, out var existing))
                        {
                            merged[key] = (existing.Own + o, existing.Bypass + b, existing.Missing + m);
                        }
                        else
                        {
                            merged[key] = (o, b, m);
                        }
                    }
                }

                var projects = new List<OwnProgramsProjectAdoption>(merged.Count);
                foreach (KeyValuePair<string, (int Own, int Bypass, int Missing)> kv in merged)
                {
                    int tot = kv.Value.Own + kv.Value.Bypass;
                    double share = tot > 0 ? Math.Round((kv.Value.Own * 100.0) / tot, 1) : 0.0;
                    projects.Add(new OwnProgramsProjectAdoption
                    {
                        Project = kv.Key,
                        Own = kv.Value.Own,
                        Bypass = kv.Value.Bypass,
                        Total = tot,
                        SharePct = share,
                        MissingReason = kv.Value.Missing
                    });
                }

                projects.Sort(static (a, b) =>
                {
                    int shareCmp = a.SharePct.CompareTo(b.SharePct);
                    if (shareCmp != 0)
                    {
                        return shareCmp;
                    }

                    int bypassCmp = b.Bypass.CompareTo(a.Bypass);
                    if (bypassCmp != 0)
                    {
                        return bypassCmp;
                    }

                    return StringComparer.OrdinalIgnoreCase.Compare(a.Project, b.Project);
                });

                string generatedAt = GetString(rootEl, "generatedAt");
                string date = generatedAt.Length >= 10 ? generatedAt.Substring(0, 10) : "unknown";
                string since = string.Empty;
                string until = string.Empty;
                if (rootEl.TryGetProperty("period", out JsonElement periodEl) &&
                    periodEl.ValueKind == JsonValueKind.Object)
                {
                    since = GetString(periodEl, "since");
                    until = GetString(periodEl, "until");
                }

                return new OwnProgramsAdoptionSnapshot
                {
                    Present = true,
                    Path = snapshotPath,
                    GeneratedAt = generatedAt,
                    Date = date,
                    PeriodSince = since,
                    PeriodUntil = until,
                    Own = totalOwn,
                    Bypass = totalBypass,
                    SharePct = shareTotal,
                    MissingReason = missingTotal,
                    Projects = projects
                };
            }
            catch (JsonException)
            {
                return new OwnProgramsAdoptionSnapshot
                {
                    Present = false,
                    Path = snapshotPath
                };
            }
        }

        internal static string? ResolveRegistryPath(string portfolioRoot)
        {
            string reposPath = Path.Combine(portfolioRoot, "repos.json");
            if (File.Exists(reposPath))
            {
                return reposPath;
            }

            string legacyRegistryPath = Path.Combine(portfolioRoot, "registry.json");
            if (File.Exists(legacyRegistryPath))
            {
                return legacyRegistryPath;
            }

            return null;
        }

        internal static string ReadSharedText(string path)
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

        internal static string StripBom(string text)
        {
            return text.Length > 0 && text[0] == '\uFEFF' ? text.Substring(1) : text;
        }

        private string? ResolvePortfolioRoot(string? portfolioRoot)
        {
            if (!string.IsNullOrWhiteSpace(portfolioRoot))
            {
                return portfolioRoot;
            }

            return _dataService?.PortfolioRoot;
        }

        private static bool IsValidTargetSegment(string value)
        {
            if (string.IsNullOrEmpty(value))
            {
                return false;
            }

            for (int i = 0; i < value.Length; i++)
            {
                char ch = value[i];
                if (char.IsWhiteSpace(ch) || ch == ':' || ch == '/' || ch == '\\')
                {
                    return false;
                }
            }

            return true;
        }

        private static CrossAuditEntry ParseCrossAuditEntry(string key, JsonElement el)
        {
            string repo = GetString(el, "repo");
            string id = GetString(el, "id");
            if (string.IsNullOrEmpty(repo) || string.IsNullOrEmpty(id))
            {
                int colonIdx = key.IndexOf(':');
                if (colonIdx > 0 && colonIdx < key.Length - 1)
                {
                    if (string.IsNullOrEmpty(repo))
                    {
                        repo = key.Substring(0, colonIdx);
                    }

                    if (string.IsNullOrEmpty(id))
                    {
                        id = key.Substring(colonIdx + 1);
                    }
                }
            }

            string status = GetString(el, "status");
            string queuedRaw = GetString(el, "queuedAt");
            string updatedRaw = GetString(el, "updatedAt");

            return new CrossAuditEntry
            {
                Key = key,
                Repo = repo,
                Id = id,
                Status = status,
                StatusKind = ParseStatusKind(status),
                Trigger = GetString(el, "trigger"),
                Grade = GetInt(el, "grade", 50),
                StatusAtClose = GetString(el, "statusAtClose"),
                ImplementerAgent = GetString(el, "implementerAgent"),
                ImplementerModel = GetString(el, "implementerModel"),
                ImplementerRouteMax = GetInt(el, "implementerRouteMax", 100),
                ImplementerPass = GetString(el, "implementerPass"),
                ReviewerAgent = GetString(el, "reviewerAgent"),
                ReviewerModel = GetString(el, "reviewerModel"),
                Bounces = GetInt(el, "bounces", 0),
                AuditAttempts = GetInt(el, "auditAttempts", 0),
                SkipReason = GetString(el, "skipReason"),
                QueuedAtRaw = queuedRaw,
                QueuedAt = TryParseTimestamp(queuedRaw),
                UpdatedAtRaw = updatedRaw,
                UpdatedAt = TryParseTimestamp(updatedRaw)
            };
        }

        private static CrossAuditEntryStatus ParseStatusKind(string status)
        {
            return status switch
            {
                "pending" => CrossAuditEntryStatus.Pending,
                "passed" => CrossAuditEntryStatus.Passed,
                "bounced" => CrossAuditEntryStatus.Bounced,
                "skipped" => CrossAuditEntryStatus.Skipped,
                "capped" => CrossAuditEntryStatus.Capped,
                _ => CrossAuditEntryStatus.Unknown
            };
        }

        private static int ComparePendingAsc(CrossAuditEntry a, CrossAuditEntry b)
        {
            DateTimeOffset ta = a.QueuedAt ?? DateTimeOffset.MinValue;
            DateTimeOffset tb = b.QueuedAt ?? DateTimeOffset.MinValue;
            int cmp = ta.CompareTo(tb);
            return cmp != 0 ? cmp : StringComparer.Ordinal.Compare(a.Key, b.Key);
        }

        private static int CompareUpdatedDesc(CrossAuditEntry a, CrossAuditEntry b)
        {
            DateTimeOffset ta = a.UpdatedAt ?? DateTimeOffset.MinValue;
            DateTimeOffset tb = b.UpdatedAt ?? DateTimeOffset.MinValue;
            int cmp = tb.CompareTo(ta);
            return cmp != 0 ? cmp : StringComparer.Ordinal.Compare(b.Key, a.Key);
        }

        private static Dictionary<string, string> LoadRepoKeyByFolder(string portfolioRoot)
        {
            var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            string? regPath = ResolveRegistryPath(portfolioRoot);
            if (regPath == null)
            {
                return map;
            }

            try
            {
                string json = ReadSharedText(regPath);
                using JsonDocument doc = JsonDocument.Parse(StripBom(json));
                if (doc.RootElement.ValueKind != JsonValueKind.Object ||
                    !doc.RootElement.TryGetProperty("repos", out JsonElement reposEl) ||
                    reposEl.ValueKind != JsonValueKind.Array)
                {
                    return map;
                }

                foreach (JsonElement r in reposEl.EnumerateArray())
                {
                    if (r.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    string rk = GetString(r, "key");
                    if (!string.IsNullOrEmpty(rk))
                    {
                        map[rk] = rk;
                    }

                    string rp = GetString(r, "path");
                    if (!string.IsNullOrEmpty(rp))
                    {
                        string trimmed = rp.TrimEnd('\\', '/');
                        string leaf = Path.GetFileName(trimmed);
                        if (!string.IsNullOrEmpty(leaf) && !string.IsNullOrEmpty(rk))
                        {
                            map[leaf] = rk;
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

        private static DateTimeOffset? TryParseTimestamp(string? text)
        {
            if (string.IsNullOrWhiteSpace(text))
            {
                return null;
            }

            if (DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out DateTimeOffset parsed))
            {
                return parsed.ToUniversalTime();
            }

            if (DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out parsed))
            {
                return parsed.ToUniversalTime();
            }

            return null;
        }

        private static string GetString(JsonElement obj, string name)
        {
            if (!obj.TryGetProperty(name, out JsonElement el))
            {
                return string.Empty;
            }

            return el.ValueKind == JsonValueKind.String ? (el.GetString() ?? string.Empty) : string.Empty;
        }

        private static int GetInt(JsonElement obj, string name, int defaultValue)
        {
            if (!obj.TryGetProperty(name, out JsonElement el))
            {
                return defaultValue;
            }

            return ReadInt(el, defaultValue);
        }

        private static int ReadInt(JsonElement el, int defaultValue)
        {
            if (el.ValueKind == JsonValueKind.Number)
            {
                if (el.TryGetInt32(out int intVal))
                {
                    return intVal;
                }

                if (el.TryGetDouble(out double dblVal) && !double.IsNaN(dblVal) && !double.IsInfinity(dblVal))
                {
                    return (int)Math.Round(dblVal, MidpointRounding.ToEven);
                }
            }

            if (el.ValueKind == JsonValueKind.String &&
                int.TryParse(el.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out int parsed))
            {
                return parsed;
            }

            return defaultValue;
        }

        private static double GetDouble(JsonElement obj, string name, double defaultValue)
        {
            if (!obj.TryGetProperty(name, out JsonElement el))
            {
                return defaultValue;
            }

            if (el.ValueKind == JsonValueKind.Number && el.TryGetDouble(out double numVal) &&
                !double.IsNaN(numVal) && !double.IsInfinity(numVal))
            {
                return numVal;
            }

            if (el.ValueKind == JsonValueKind.String &&
                double.TryParse(el.GetString(), NumberStyles.Float, CultureInfo.InvariantCulture, out double parsed) &&
                !double.IsNaN(parsed) && !double.IsInfinity(parsed))
            {
                return parsed;
            }

            return defaultValue;
        }
    }
}
