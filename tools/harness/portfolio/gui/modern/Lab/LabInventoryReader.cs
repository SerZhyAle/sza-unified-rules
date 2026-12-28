#nullable enable
// CANONR-1045 (child 1/5 of CANONR-0940): passive, non-waking inventory readers for
// Windows stages, device leases, shared resource tokens, Android devices/emulators,
// browser profiles, and delivered Android APKs.
// Strictly read-only: never wakes sleeping VMs, never invokes SSH or adb, never deletes stale files.
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Lab
{
    public sealed class LabInventoryReader
    {
        public const int DeviceSessionStaleMinutes = 45;
        public const int DeviceTicketCeilingMinutes = 120;
        public const int DeviceDeadOwnerGraceMinutes = 10;
        public const int DefaultBuildCapacity = 3;
        public const int DefaultEmulatorCapacity = 1;
        public const string OwnerHoldSessionId = "owner-hold";
        public const string DefaultDeliveryRoot = @"C:\GD\tc\SZA\_APP";

        private const int DefaultStageWidth = 1920;
        private const int DefaultStageHeight = 1080;

        private static readonly string[] ResourceTokenNames = new[] { "build", "emulator", "stage" };
        private static readonly Regex EmulatorSerialRegex = new Regex(@"^emulator-\d+$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex EmulatorLeaseKeyRegex = new Regex(@"^(avd:|emulator-)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex SafeSegmentRegex = new Regex(@"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$", RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private sealed class RegistryInfo
        {
            public int BuildCapacity { get; set; } = DefaultBuildCapacity;
            public int EmulatorCapacity { get; set; } = DefaultEmulatorCapacity;
            public Dictionary<string, string> RepoPaths { get; } = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        }

        private sealed class StageConfigEntry
        {
            public string Name { get; init; } = string.Empty;
            public string LeaseKey { get; init; } = string.Empty;
            public string Ssh { get; init; } = string.Empty;
            public string Vm { get; init; } = string.Empty;
            public string Root { get; init; } = string.Empty;
            public int Width { get; init; } = DefaultStageWidth;
            public int Height { get; init; } = DefaultStageHeight;
        }

        private sealed class HostConfigEntry
        {
            public string Name { get; init; } = string.Empty;
            public string LeaseKey { get; init; } = string.Empty;
            public string Ssh { get; init; } = string.Empty;
            public string Role { get; init; } = string.Empty;
            public bool Restart { get; init; }
            public IReadOnlyList<string> ReadOnly { get; init; } = Array.Empty<string>();
            public string Note { get; init; } = string.Empty;
        }

        private sealed class StageConfigCatalog
        {
            public List<StageConfigEntry> Stages { get; } = new List<StageConfigEntry>();
            public List<HostConfigEntry> Hosts { get; } = new List<HostConfigEntry>();
        }

        public LabInventorySnapshot Read(string portfolioRoot, LabInventoryReadOptions? options = null)
        {
            LabInventoryReadOptions opts = options ?? new LabInventoryReadOptions();
            DateTimeOffset now = opts.Now ?? DateTimeOffset.Now;
            string safeRoot = portfolioRoot ?? string.Empty;
            var warnings = new List<LabWarning>();

            string? callerSessionId = ResolveCallerSessionId(opts.CurrentSessionId, out bool callerUndetermined);
            string callerHolder = opts.CurrentHolder ?? Environment.GetEnvironmentVariable("SZA_DEVICE_HOLDER") ?? string.Empty;

            Func<int, DateTimeOffset?, bool> leaseAlive = opts.IsProcessAlive ??
                ((pid, refTime) => LabFileIo.DefaultIsProcessAlive(pid, refTime, exactProcStart: false));
            Func<int, DateTimeOffset?, bool> tokenAlive = opts.IsProcessAlive ??
                ((pid, refTime) => LabFileIo.DefaultIsProcessAlive(pid, refTime, exactProcStart: true));
            Func<string, DateTimeOffset?> getTranscriptLastWrite = opts.GetTranscriptLastWrite ??
                LabFileIo.DefaultGetTranscriptLastWrite;

            List<LabLeaseInfo> allLeases = ReadDeviceLeases(
                safeRoot,
                now,
                callerSessionId,
                callerUndetermined,
                callerHolder,
                leaseAlive,
                getTranscriptLastWrite,
                warnings);

            var leaseByKey = new Dictionary<string, LabLeaseInfo>(StringComparer.OrdinalIgnoreCase);
            foreach (LabLeaseInfo lease in allLeases)
            {
                if (!string.IsNullOrWhiteSpace(lease.Key) && !leaseByKey.ContainsKey(lease.Key))
                {
                    leaseByKey[lease.Key] = lease;
                }
            }

            List<LabLeaseInfo> staleLeases = allLeases
                .Where(l => l.IsStale)
                .OrderBy(l => l.Key, StringComparer.OrdinalIgnoreCase)
                .ThenBy(l => l.Key, StringComparer.Ordinal)
                .ToList();

            RegistryInfo registry = ReadRegistryInfo(safeRoot, warnings);
            StageConfigCatalog stageCatalog = ReadStageConfigCatalog(safeRoot, opts.StageConfigPath, warnings);

            var targets = new List<LabTargetCard>();
            List<LabTargetCard> stageCards = BuildWindowsStageCards(stageCatalog.Stages, leaseByKey, opts.CachedStageProbes);
            targets.AddRange(stageCards);

            List<LabTargetCard> hostCards = BuildHostCards(stageCatalog.Hosts, leaseByKey, opts.CachedHostProbes);
            targets.AddRange(hostCards);

            List<LabTargetCard> androidAndEmulatorCards = BuildAndroidAndEmulatorCards(opts, allLeases, leaseByKey, warnings);
            targets.AddRange(androidAndEmulatorCards);

            List<LabTargetCard> browserCards = BuildBrowserProfileCards(opts, allLeases, leaseByKey, warnings);
            targets.AddRange(browserCards);

            List<LabTargetCard> sortedTargets = targets
                .OrderBy(t => GroupSortOrder(t.Group))
                .ThenBy(t => t.DisplayName, StringComparer.OrdinalIgnoreCase)
                .ThenBy(t => t.Key, StringComparer.OrdinalIgnoreCase)
                .ToList();

            // Hosts stay strictly outside stage pool capacity.
            var stageLeaseKeys = new HashSet<string>(
                stageCatalog.Stages.Select(s => s.LeaseKey).Where(k => !string.IsNullOrWhiteSpace(k)),
                StringComparer.OrdinalIgnoreCase);

            List<LabResourceTokenSummary> tokens = ReadResourceTokens(
                safeRoot,
                registry,
                stageLeaseKeys,
                allLeases,
                tokenAlive,
                warnings);

            List<LabDeliveredApkOption> deliveredApks = ReadDeliveredApks(
                opts.DeliveryRoot,
                registry.RepoPaths,
                warnings);

            return new LabInventorySnapshot
            {
                CapturedAt = now,
                PortfolioRoot = safeRoot,
                Targets = sortedTargets.ToArray(),
                Tokens = tokens.ToArray(),
                StaleLeases = staleLeases.ToArray(),
                AllLeases = allLeases.ToArray(),
                DeliveredApks = deliveredApks.ToArray(),
                Warnings = warnings.ToArray(),
            };
        }

        private static int GroupSortOrder(LabTargetGroup group)
        {
            return group switch
            {
                LabTargetGroup.AndroidDevices => 0,
                LabTargetGroup.Emulators => 1,
                LabTargetGroup.WindowsStages => 2,
                LabTargetGroup.Computers => 3,
                LabTargetGroup.BrowserProfiles => 4,
                _ => 9,
            };
        }

        private static string? ResolveCallerSessionId(string? explicitSessionId, out bool undetermined)
        {
            if (explicitSessionId != null)
            {
                if (string.IsNullOrWhiteSpace(explicitSessionId))
                {
                    undetermined = true;
                    return null;
                }

                undetermined = false;
                return explicitSessionId.Trim();
            }

            string? agentId = Environment.GetEnvironmentVariable("SZA_AGENT_ID");
            if (!string.IsNullOrWhiteSpace(agentId))
            {
                undetermined = false;
                return agentId.Trim();
            }

            string? claudeId = Environment.GetEnvironmentVariable("CLAUDE_CODE_SESSION_ID");
            if (!string.IsNullOrWhiteSpace(claudeId))
            {
                undetermined = false;
                return claudeId.Trim();
            }

            string? codexId = Environment.GetEnvironmentVariable("CODEX_SESSION_ID");
            if (!string.IsNullOrWhiteSpace(codexId))
            {
                undetermined = false;
                return codexId.Trim();
            }

            undetermined = false;
            return "pqshell-" + Environment.ProcessId.ToString(CultureInfo.InvariantCulture);
        }

        private static List<LabLeaseInfo> ReadDeviceLeases(
            string portfolioRoot,
            DateTimeOffset now,
            string? callerSessionId,
            bool callerUndetermined,
            string callerHolder,
            Func<int, DateTimeOffset?, bool> isProcessAlive,
            Func<string, DateTimeOffset?> getTranscriptLastWrite,
            List<LabWarning> warnings)
        {
            var leases = new List<LabLeaseInfo>();
            if (string.IsNullOrWhiteSpace(portfolioRoot))
            {
                return leases;
            }

            string devicesDir = Path.Combine(portfolioRoot, "devices");
            if (!Directory.Exists(devicesDir))
            {
                return leases;
            }

            string[] files;
            try
            {
                files = PqFileEngineBridge.ListFiles(devicesDir, "*.json");
            }
            catch (Exception ex)
            {
                AddWarning(warnings, "devices", "io-error", "Could not list device leases: " + ex.Message, devicesDir, retrySuggested: true);
                return leases;
            }

            Array.Sort(files, StringComparer.OrdinalIgnoreCase);

            foreach (string file in files)
            {
                string raw;
                try
                {
                    raw = LabFileIo.ReadAllTextShared(file);
                }
                catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
                {
                    AddWarning(warnings, "devices", "io-error", "Could not read device lease file: " + ex.Message, file, retrySuggested: true);
                    continue;
                }

                JsonDocument doc;
                try
                {
                    doc = JsonDocument.Parse(raw);
                }
                catch (JsonException ex)
                {
                    AddWarning(warnings, "devices", "malformed-json", "Ignored malformed device lease file: " + ex.Message, file, retrySuggested: false);
                    continue;
                }

                using (doc)
                {
                    if (doc.RootElement.ValueKind != JsonValueKind.Object)
                    {
                        AddWarning(warnings, "devices", "malformed-json", "Device lease file must contain a JSON object.", file, retrySuggested: false);
                        continue;
                    }

                    JsonElement root = doc.RootElement;
                    string key = LabFileIo.GetString(root, "id");
                    if (string.IsNullOrWhiteSpace(key))
                    {
                        key = Path.GetFileNameWithoutExtension(file);
                    }

                    string sessionId = LabFileIo.GetString(root, "sessionId").Trim();
                    string holder = LabFileIo.GetString(root, "holder").Trim();
                    string project = LabFileIo.GetString(root, "project").Trim();
                    string host = LabFileIo.GetString(root, "host").Trim();
                    int pid = LabFileIo.GetInt32(root, "pid", 0);
                    string reason = LabFileIo.GetString(root, "reason").Trim();
                    string transcriptPath = LabFileIo.GetString(root, "transcriptPath").Trim();

                    DateTimeOffset? claimedAt = null;
                    if (LabFileIo.TryParseUnixMillis(root, "claimedAt", out DateTimeOffset parsedClaimed))
                    {
                        claimedAt = parsedClaimed;
                    }

                    DateTimeOffset? lastSeenAt = null;
                    if (LabFileIo.TryParseUnixMillis(root, "lastSeenAt", out DateTimeOffset parsedSeen))
                    {
                        lastSeenAt = parsedSeen;
                    }

                    DateTimeOffset? transcriptWrite = null;
                    if (!string.IsNullOrWhiteSpace(transcriptPath))
                    {
                        transcriptWrite = getTranscriptLastWrite(transcriptPath);
                    }

                    DateTimeOffset? freshestActivity = lastSeenAt;
                    if (transcriptWrite.HasValue && (!freshestActivity.HasValue || transcriptWrite.Value > freshestActivity.Value))
                    {
                        freshestActivity = transcriptWrite.Value;
                    }

                    double ageMinutes = claimedAt.HasValue
                        ? Math.Max(0.0, Math.Round((now - claimedAt.Value).TotalMinutes, 1))
                        : 0.0;
                    double? lastSeenMinutes = freshestActivity.HasValue
                        ? Math.Max(0.0, Math.Round((now - freshestActivity.Value).TotalMinutes, 1))
                        : (double?)null;

                    LabLeaseLiveness liveness;
                    bool isStale;
                    bool isOwnerHold = false;

                    if (string.Equals(sessionId, OwnerHoldSessionId, StringComparison.OrdinalIgnoreCase))
                    {
                        liveness = LabLeaseLiveness.OwnerHold;
                        isOwnerHold = true;
                        isStale = false;
                    }
                    else if (string.IsNullOrWhiteSpace(sessionId))
                    {
                        liveness = LabLeaseLiveness.ForeignStale;
                        isStale = true;
                    }
                    else if (callerUndetermined || string.IsNullOrWhiteSpace(callerSessionId))
                    {
                        liveness = LabLeaseLiveness.Undetermined;
                        isStale = false;
                    }
                    else if (string.Equals(sessionId, callerSessionId, StringComparison.OrdinalIgnoreCase) &&
                             string.Equals(holder, callerHolder, StringComparison.OrdinalIgnoreCase))
                    {
                        liveness = LabLeaseLiveness.Mine;
                        isStale = claimedAt.HasValue && ageMinutes > DeviceTicketCeilingMinutes;
                    }
                    else
                    {
                        double? quietMinutes = lastSeenMinutes ?? (claimedAt.HasValue ? ageMinutes : (double?)null);
                        if (!claimedAt.HasValue && !freshestActivity.HasValue)
                        {
                            liveness = LabLeaseLiveness.Undetermined;
                            isStale = false;
                        }
                        else if ((claimedAt.HasValue && ageMinutes > DeviceTicketCeilingMinutes) ||
                                 (quietMinutes.HasValue && quietMinutes.Value > DeviceSessionStaleMinutes))
                        {
                            liveness = LabLeaseLiveness.ForeignStale;
                            isStale = true;
                        }
                        else if (pid > 0 && !isProcessAlive(pid, claimedAt))
                        {
                            if (quietMinutes.HasValue && quietMinutes.Value > DeviceDeadOwnerGraceMinutes)
                            {
                                liveness = LabLeaseLiveness.ForeignStale;
                                isStale = true;
                            }
                            else
                            {
                                liveness = LabLeaseLiveness.ForeignLive;
                                isStale = false;
                            }
                        }
                        else
                        {
                            liveness = LabLeaseLiveness.ForeignLive;
                            isStale = false;
                        }
                    }

                    leases.Add(new LabLeaseInfo
                    {
                        Key = key,
                        SessionId = sessionId,
                        Holder = holder,
                        Project = project,
                        Host = host,
                        Pid = pid,
                        Reason = reason,
                        ClaimedAt = claimedAt,
                        AgeMinutes = ageMinutes,
                        LastSeenMinutes = lastSeenMinutes,
                        Liveness = liveness,
                        IsStale = isStale,
                        IsOwnerHold = isOwnerHold,
                        FilePath = file,
                    });
                }
            }

            return leases
                .OrderBy(l => l.Key, StringComparer.OrdinalIgnoreCase)
                .ThenBy(l => l.Key, StringComparer.Ordinal)
                .ToList();
        }

        private static RegistryInfo ReadRegistryInfo(string portfolioRoot, List<LabWarning> warnings)
        {
            var info = new RegistryInfo();
            if (string.IsNullOrWhiteSpace(portfolioRoot))
            {
                return info;
            }

            string reposPath = Path.Combine(portfolioRoot, "repos.json");
            string registryPath = Path.Combine(portfolioRoot, "registry.json");
            bool readResourcesFromPrimary = false;

            if (File.Exists(reposPath))
            {
                readResourcesFromPrimary = ParseRegistryFile(reposPath, info, readResources: true, readRepos: true, warnings);
            }

            if (File.Exists(registryPath))
            {
                bool needResources = !readResourcesFromPrimary;
                bool needRepos = info.RepoPaths.Count == 0;
                if (needResources || needRepos)
                {
                    ParseRegistryFile(registryPath, info, readResources: needResources, readRepos: needRepos, warnings);
                }
            }

            return info;
        }

        private static bool ParseRegistryFile(
            string path,
            RegistryInfo info,
            bool readResources,
            bool readRepos,
            List<LabWarning> warnings)
        {
            bool foundResources = false;
            string raw;
            try
            {
                raw = LabFileIo.ReadAllTextShared(path);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                AddWarning(warnings, "registry", "io-error", "Could not read portfolio registry: " + ex.Message, path, retrySuggested: true);
                return false;
            }

            JsonDocument doc;
            try
            {
                doc = JsonDocument.Parse(raw);
            }
            catch (JsonException ex)
            {
                AddWarning(warnings, "registry", "malformed-json", "Portfolio registry JSON is unreadable; using default resource limits: " + ex.Message, path, retrySuggested: false);
                return false;
            }

            using (doc)
            {
                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    AddWarning(warnings, "registry", "malformed-json", "Portfolio registry root must be a JSON object.", path, retrySuggested: false);
                    return false;
                }

                if (readResources && LabFileIo.TryGetProperty(doc.RootElement, "resources", out JsonElement resEl) &&
                    resEl.ValueKind == JsonValueKind.Object)
                {
                    foundResources = true;
                    int? buildCap = LabFileIo.GetNullableInt32(resEl, "build");
                    if (buildCap.HasValue && buildCap.Value > 0)
                    {
                        info.BuildCapacity = buildCap.Value;
                    }

                    int? emuCap = LabFileIo.GetNullableInt32(resEl, "emulator");
                    if (emuCap.HasValue && emuCap.Value > 0)
                    {
                        info.EmulatorCapacity = emuCap.Value;
                    }
                }

                if (readRepos && LabFileIo.TryGetProperty(doc.RootElement, "repos", out JsonElement reposEl) &&
                    reposEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement repo in reposEl.EnumerateArray())
                    {
                        if (repo.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string key = LabFileIo.GetString(repo, "key").Trim();
                        string repoPath = LabFileIo.GetString(repo, "path").Trim();
                        if (!string.IsNullOrWhiteSpace(key) && !string.IsNullOrWhiteSpace(repoPath) && !info.RepoPaths.ContainsKey(key))
                        {
                            info.RepoPaths[key] = repoPath;
                        }
                    }
                }
            }

            return foundResources;
        }

        private static StageConfigCatalog ReadStageConfigCatalog(
            string portfolioRoot,
            string? explicitStageConfigPath,
            List<LabWarning> warnings)
        {
            var catalog = new StageConfigCatalog();
            string configPath = ResolveStageConfigPath(portfolioRoot, explicitStageConfigPath);
            if (string.IsNullOrWhiteSpace(configPath) || !File.Exists(configPath))
            {
                AddWarning(
                    warnings,
                    "stage.json",
                    "missing-config",
                    "No Windows stage configuration file found; add stage.json to see configured stages.",
                    configPath,
                    retrySuggested: false);
                return catalog;
            }

            string raw;
            try
            {
                raw = LabFileIo.ReadAllTextShared(configPath);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                AddWarning(warnings, "stage.json", "io-error", "Could not read stage configuration: " + ex.Message, configPath, retrySuggested: true);
                return catalog;
            }

            JsonDocument doc;
            try
            {
                doc = JsonDocument.Parse(raw);
            }
            catch (JsonException ex)
            {
                AddWarning(warnings, "stage.json", "malformed-json", "Stage configuration is not valid JSON: " + ex.Message, configPath, retrySuggested: false);
                return catalog;
            }

            using (doc)
            {
                string defaultRoot = string.Empty;
                int defaultWidth = DefaultStageWidth;
                int defaultHeight = DefaultStageHeight;
                var rawStages = new List<JsonElement>();
                var rawHosts = new List<JsonElement>();

                if (doc.RootElement.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement el in doc.RootElement.EnumerateArray())
                    {
                        rawStages.Add(el);
                    }

                    if (rawStages.Count == 0)
                    {
                        AddWarning(warnings, "stage.json", "malformed-json", "Stage array in stage.json is empty.", configPath, retrySuggested: false);
                        return catalog;
                    }
                }
                else if (doc.RootElement.ValueKind == JsonValueKind.Object)
                {
                    bool hasStages = LabFileIo.TryGetProperty(doc.RootElement, "stages", out JsonElement stagesEl);
                    bool hasHosts = LabFileIo.TryGetProperty(doc.RootElement, "hosts", out JsonElement hostsEl);

                    if (hasStages)
                    {
                        if (stagesEl.ValueKind != JsonValueKind.Array)
                        {
                            AddWarning(warnings, "stage.json", "malformed-json", "Field 'stages' in stage.json must be an array.", configPath, retrySuggested: false);
                        }
                        else
                        {
                            defaultRoot = LabFileIo.GetString(doc.RootElement, "root").Trim();
                            int? w = LabFileIo.GetNullableInt32(doc.RootElement, "width");
                            int? h = LabFileIo.GetNullableInt32(doc.RootElement, "height");
                            if (w.HasValue && w.Value > 0)
                            {
                                defaultWidth = w.Value;
                            }

                            if (h.HasValue && h.Value > 0)
                            {
                                defaultHeight = h.Value;
                            }

                            foreach (JsonElement el in stagesEl.EnumerateArray())
                            {
                                rawStages.Add(el);
                            }

                            if (rawStages.Count == 0 && !hasHosts)
                            {
                                AddWarning(warnings, "stage.json", "malformed-json", "Field 'stages' in stage.json must be a non-empty array.", configPath, retrySuggested: false);
                                return catalog;
                            }
                        }
                    }

                    if (hasHosts)
                    {
                        if (hostsEl.ValueKind != JsonValueKind.Array)
                        {
                            AddWarning(warnings, "stage.json", "malformed-json", "Field 'hosts' in stage.json must be an array.", configPath, retrySuggested: false);
                        }
                        else
                        {
                            foreach (JsonElement el in hostsEl.EnumerateArray())
                            {
                                rawHosts.Add(el);
                            }
                        }
                    }

                    if (!hasStages && !hasHosts)
                    {
                        rawStages.Add(doc.RootElement);
                    }
                }
                else
                {
                    AddWarning(warnings, "stage.json", "malformed-json", "Stage configuration must be a JSON object or array.", configPath, retrySuggested: false);
                    return catalog;
                }

                var seenNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                var seenKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

                for (int i = 0; i < rawStages.Count; i++)
                {
                    JsonElement item = rawStages[i];
                    if (item.ValueKind != JsonValueKind.Object)
                    {
                        AddWarning(warnings, "stage.json", "malformed-entry", $"Skipped non-object stage entry at index {i}.", configPath, retrySuggested: false);
                        continue;
                    }

                    string ssh = LabFileIo.GetString(item, "ssh").Trim();
                    string leaseKey = LabFileIo.GetString(item, "leaseKey").Trim();
                    if (string.IsNullOrWhiteSpace(ssh) || string.IsNullOrWhiteSpace(leaseKey))
                    {
                        AddWarning(warnings, "stage.json", "malformed-entry", $"Skipped stage entry at index {i} missing 'ssh' or 'leaseKey'.", configPath, retrySuggested: false);
                        continue;
                    }

                    string name = LabFileIo.GetString(item, "name").Trim();
                    if (string.IsNullOrWhiteSpace(name))
                    {
                        name = ssh;
                    }

                    string vm = LabFileIo.GetString(item, "vm").Trim();
                    string root = LabFileIo.GetString(item, "root").Trim();
                    if (string.IsNullOrWhiteSpace(root))
                    {
                        root = defaultRoot;
                    }

                    int width = LabFileIo.GetInt32(item, "width", defaultWidth);
                    int height = LabFileIo.GetInt32(item, "height", defaultHeight);
                    if (width <= 0)
                    {
                        width = defaultWidth;
                    }

                    if (height <= 0)
                    {
                        height = defaultHeight;
                    }

                    if (!seenNames.Add(name))
                    {
                        AddWarning(warnings, "stage.json", "duplicate-stage", $"Skipped duplicate stage name '{name}'.", configPath, retrySuggested: false);
                        continue;
                    }

                    if (!seenKeys.Add(leaseKey))
                    {
                        AddWarning(warnings, "stage.json", "duplicate-stage", $"Skipped duplicate stage leaseKey '{leaseKey}'.", configPath, retrySuggested: false);
                        continue;
                    }

                    catalog.Stages.Add(new StageConfigEntry
                    {
                        Name = name,
                        LeaseKey = leaseKey,
                        Ssh = ssh,
                        Vm = vm,
                        Root = root.Replace('\\', '/').TrimEnd('/'),
                        Width = width,
                        Height = height,
                    });
                }

                for (int i = 0; i < rawHosts.Count; i++)
                {
                    JsonElement item = rawHosts[i];
                    if (item.ValueKind != JsonValueKind.Object)
                    {
                        AddWarning(warnings, "stage.json", "malformed-entry", $"Skipped non-object host entry at index {i}.", configPath, retrySuggested: false);
                        continue;
                    }

                    string ssh = LabFileIo.GetString(item, "ssh").Trim();
                    string leaseKey = LabFileIo.GetString(item, "leaseKey").Trim();
                    if (string.IsNullOrWhiteSpace(ssh) || string.IsNullOrWhiteSpace(leaseKey))
                    {
                        AddWarning(warnings, "stage.json", "malformed-entry", $"Skipped host entry at index {i} missing 'ssh' or 'leaseKey'.", configPath, retrySuggested: false);
                        continue;
                    }

                    string name = LabFileIo.GetString(item, "name").Trim();
                    if (string.IsNullOrWhiteSpace(name))
                    {
                        name = ssh;
                    }

                    if (!seenNames.Add(name))
                    {
                        AddWarning(warnings, "stage.json", "duplicate-host", $"Skipped duplicate host name '{name}'.", configPath, retrySuggested: false);
                        continue;
                    }

                    if (!seenKeys.Add(leaseKey))
                    {
                        AddWarning(warnings, "stage.json", "duplicate-host", $"Skipped duplicate host leaseKey '{leaseKey}'.", configPath, retrySuggested: false);
                        continue;
                    }

                    string role = LabFileIo.GetString(item, "role").Trim();
                    string note = LabFileIo.GetString(item, "note").Trim();
                    bool restart = LabFileIo.TryGetProperty(item, "restart", out _) &&
                                   LabFileIo.GetBool(item, "restart", defaultValue: false);

                    var readOnlyFolders = new List<string>();
                    if (LabFileIo.TryGetProperty(item, "readOnly", out JsonElement roEl))
                    {
                        if (roEl.ValueKind == JsonValueKind.Array)
                        {
                            foreach (JsonElement roItem in roEl.EnumerateArray())
                            {
                                if (roItem.ValueKind != JsonValueKind.String)
                                {
                                    continue;
                                }

                                string normalized = (roItem.GetString() ?? string.Empty).Trim().Replace('\\', '/').TrimEnd('/');
                                if (normalized.Length > 0)
                                {
                                    readOnlyFolders.Add(normalized);
                                }
                            }
                        }
                        else if (roEl.ValueKind == JsonValueKind.String)
                        {
                            string normalized = (roEl.GetString() ?? string.Empty).Trim().Replace('\\', '/').TrimEnd('/');
                            if (normalized.Length > 0)
                            {
                                readOnlyFolders.Add(normalized);
                            }
                        }
                    }

                    catalog.Hosts.Add(new HostConfigEntry
                    {
                        Name = name,
                        LeaseKey = leaseKey,
                        Ssh = ssh,
                        Role = role,
                        Restart = restart,
                        ReadOnly = readOnlyFolders.ToArray(),
                        Note = note,
                    });
                }
            }

            return catalog;
        }

        private static string ResolveStageConfigPath(string portfolioRoot, string? explicitStageConfigPath)
        {
            if (!string.IsNullOrWhiteSpace(explicitStageConfigPath))
            {
                return explicitStageConfigPath.Trim();
            }

            string? envPath = Environment.GetEnvironmentVariable("SZA_STAGE_CONFIG");
            if (!string.IsNullOrWhiteSpace(envPath))
            {
                return envPath.Trim();
            }

            if (string.IsNullOrWhiteSpace(portfolioRoot))
            {
                return string.Empty;
            }

            return Path.Combine(portfolioRoot, "stage.json");
        }

        private static List<LabTargetCard> BuildWindowsStageCards(
            List<StageConfigEntry> entries,
            Dictionary<string, LabLeaseInfo> leaseByKey,
            IReadOnlyDictionary<string, LabStageProbeMetadata>? cachedProbes)
        {
            var cards = new List<LabTargetCard>(entries.Count);
            foreach (StageConfigEntry entry in entries)
            {
                leaseByKey.TryGetValue(entry.LeaseKey, out LabLeaseInfo? lease);
                LabStageProbeMetadata? probe = FindCachedProbe(cachedProbes, entry);

                LabTargetState state;
                if (lease != null && lease.IsOwnerHold)
                {
                    state = LabTargetState.OwnerHeld;
                }
                else if (probe != null && probe.ObservedState.HasValue)
                {
                    state = probe.ObservedState.Value;
                }
                else if (lease != null && !lease.IsStale)
                {
                    state = LabTargetState.Running;
                }
                else
                {
                    state = LabTargetState.Unknown;
                }

                string resolution = probe != null && !string.IsNullOrWhiteSpace(probe.Resolution)
                    ? probe.Resolution
                    : $"{entry.Width}x{entry.Height}";
                string displayScale = probe?.DisplayScale ?? string.Empty;
                string freeDiskText = probe?.FreeDiskText ?? string.Empty;

                string diagnostic;
                if (lease != null && lease.IsOwnerHold)
                {
                    diagnostic = string.IsNullOrWhiteSpace(lease.Reason)
                        ? "Protected by Owner Hold; automated checks are skipped."
                        : "Protected by Owner Hold: " + lease.Reason;
                }
                else if (probe != null && !string.IsNullOrWhiteSpace(probe.Diagnostic))
                {
                    diagnostic = probe.Diagnostic;
                }
                else if (state == LabTargetState.Unknown)
                {
                    diagnostic = "Status not yet checked; passive refresh never wakes sleeping stages.";
                }
                else
                {
                    diagnostic = string.Empty;
                }

                cards.Add(new LabTargetCard
                {
                    Key = entry.LeaseKey,
                    DisplayName = entry.Name,
                    Group = LabTargetGroup.WindowsStages,
                    State = state,
                    Transport = !string.IsNullOrWhiteSpace(entry.Vm) ? "Hyper-V / SSH" : "SSH",
                    OsVersion = "Windows",
                    FormFactor = "stage",
                    Resolution = resolution,
                    DisplayScale = displayScale,
                    FreeDiskText = freeDiskText,
                    VmName = entry.Vm,
                    SshAlias = entry.Ssh,
                    SupportsWakeSleep = !string.IsNullOrWhiteSpace(entry.Vm),
                    SupportsScreenshot = true,
                    SupportsApkInstall = false,
                    Lease = lease,
                    Diagnostic = diagnostic,
                    LastProbeAt = probe?.ProbedAt,
                });
            }

            return cards;
        }

        private static List<LabTargetCard> BuildHostCards(
            List<HostConfigEntry> entries,
            Dictionary<string, LabLeaseInfo> leaseByKey,
            IReadOnlyDictionary<string, LabStageProbeMetadata>? cachedProbes)
        {
            var cards = new List<LabTargetCard>(entries.Count);
            foreach (HostConfigEntry entry in entries)
            {
                leaseByKey.TryGetValue(entry.LeaseKey, out LabLeaseInfo? lease);
                LabStageProbeMetadata? probe = FindCachedProbe(cachedProbes, entry.LeaseKey, entry.Name, entry.Ssh);

                LabTargetState state;
                if (lease != null && lease.IsOwnerHold)
                {
                    state = LabTargetState.OwnerHeld;
                }
                else if (probe != null && probe.ObservedState.HasValue)
                {
                    state = probe.ObservedState.Value;
                }
                else
                {
                    state = LabTargetState.Unknown;
                }

                string statusDiag;
                if (lease != null && lease.IsOwnerHold)
                {
                    statusDiag = string.IsNullOrWhiteSpace(lease.Reason)
                        ? "Protected by Owner Hold; automated checks are skipped."
                        : "Protected by Owner Hold: " + lease.Reason;
                }
                else if (probe != null && !string.IsNullOrWhiteSpace(probe.Diagnostic))
                {
                    statusDiag = probe.Diagnostic;
                }
                else if (state == LabTargetState.Unknown)
                {
                    statusDiag = "Not checked yet; click Check Health.";
                }
                else
                {
                    statusDiag = string.Empty;
                }

                string diagnostic = string.IsNullOrWhiteSpace(entry.Note)
                    ? statusDiag
                    : (string.IsNullOrWhiteSpace(statusDiag) || string.Equals(entry.Note, statusDiag, StringComparison.OrdinalIgnoreCase)
                        ? entry.Note
                        : entry.Note + " | " + statusDiag);

                cards.Add(new LabTargetCard
                {
                    Key = entry.LeaseKey,
                    DisplayName = entry.Name,
                    Group = LabTargetGroup.Computers,
                    State = state,
                    Transport = "SSH",
                    OsVersion = probe?.OsVersion ?? string.Empty,
                    FormFactor = "computer",
                    FreeDiskText = probe?.FreeDiskText ?? string.Empty,
                    VmName = string.Empty,
                    SshAlias = entry.Ssh,
                    Role = entry.Role,
                    Note = entry.Note,
                    AllowRestart = entry.Restart,
                    ReadOnlyFolders = entry.ReadOnly,
                    SupportsWakeSleep = false,
                    SupportsScreenshot = false,
                    SupportsApkInstall = false,
                    Lease = lease,
                    Diagnostic = diagnostic,
                    LastProbeAt = probe?.ProbedAt,
                });
            }

            return cards;
        }

        private static LabStageProbeMetadata? FindCachedProbe(
            IReadOnlyDictionary<string, LabStageProbeMetadata>? cachedProbes,
            StageConfigEntry entry)
        {
            return FindCachedProbe(cachedProbes, entry.LeaseKey, entry.Name, entry.Ssh, entry.Vm);
        }

        private static LabStageProbeMetadata? FindCachedProbe(
            IReadOnlyDictionary<string, LabStageProbeMetadata>? cachedProbes,
            params string[] candidates)
        {
            if (cachedProbes == null || cachedProbes.Count == 0)
            {
                return null;
            }

            foreach (string candidate in candidates)
            {
                if (string.IsNullOrWhiteSpace(candidate))
                {
                    continue;
                }

                if (cachedProbes.TryGetValue(candidate, out LabStageProbeMetadata? direct))
                {
                    return direct;
                }

                foreach (KeyValuePair<string, LabStageProbeMetadata> kv in cachedProbes)
                {
                    if (string.Equals(kv.Key, candidate, StringComparison.OrdinalIgnoreCase))
                    {
                        return kv.Value;
                    }
                }
            }

            return null;
        }

        private static List<LabResourceTokenSummary> ReadResourceTokens(
            string portfolioRoot,
            RegistryInfo registry,
            HashSet<string> stageLeaseKeys,
            List<LabLeaseInfo> allLeases,
            Func<int, DateTimeOffset?, bool> isProcessAlive,
            List<LabWarning> warnings)
        {
            var summaries = new List<LabResourceTokenSummary>(ResourceTokenNames.Length);
            int liveEmulatorLeases = allLeases.Count(l => !l.IsStale && EmulatorLeaseKeyRegex.IsMatch(l.Key));
            int liveStageLeases = allLeases.Count(l => !l.IsStale && stageLeaseKeys.Contains(l.Key));

            foreach (string token in ResourceTokenNames)
            {
                int capacity = token switch
                {
                    "build" => registry.BuildCapacity,
                    "emulator" => registry.EmulatorCapacity,
                    "stage" => stageLeaseKeys.Count,
                    _ => 0,
                };

                var holders = new List<LabResourceTokenHolder>();
                int staleCount = 0;
                int liveFileCount = 0;

                if (!string.IsNullOrWhiteSpace(portfolioRoot))
                {
                    string tokenDir = Path.Combine(Path.Combine(portfolioRoot, "resources"), token);
                    if (Directory.Exists(tokenDir))
                    {
                        string[] files;
                        try
                        {
                            files = PqFileEngineBridge.ListFiles(tokenDir, "*.json");
                        }
                        catch (Exception ex)
                        {
                            AddWarning(warnings, "resources", "io-error", $"Could not list '{token}' resource tokens: {ex.Message}", tokenDir, retrySuggested: true);
                            files = Array.Empty<string>();
                        }

                        Array.Sort(files, StringComparer.OrdinalIgnoreCase);

                        foreach (string file in files)
                        {
                            string raw;
                            try
                            {
                                raw = LabFileIo.ReadAllTextShared(file);
                            }
                            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
                            {
                                AddWarning(warnings, "resources", "io-error", $"Could not read '{token}' token file: {ex.Message}", file, retrySuggested: true);
                                staleCount++;
                                continue;
                            }

                            JsonDocument doc;
                            try
                            {
                                doc = JsonDocument.Parse(raw);
                            }
                            catch (JsonException ex)
                            {
                                AddWarning(warnings, "resources", "malformed-json", $"Ignored malformed '{token}' token file: {ex.Message}", file, retrySuggested: false);
                                staleCount++;
                                continue;
                            }

                            using (doc)
                            {
                                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                                {
                                    AddWarning(warnings, "resources", "malformed-json", $"Resource token file for '{token}' must contain a JSON object.", file, retrySuggested: false);
                                    staleCount++;
                                    continue;
                                }

                                JsonElement root = doc.RootElement;
                                string repoKey = LabFileIo.GetString(root, "repo").Trim();
                                string ticketId = LabFileIo.GetString(root, "id").Trim();
                                int pid = LabFileIo.GetInt32(root, "pid", 0);
                                string passId = LabFileIo.GetString(root, "pass").Trim();

                                DateTimeOffset? procStart = null;
                                string procStartText = LabFileIo.GetString(root, "procStart");
                                if (LabFileIo.TryParseTimestamp(procStartText, out DateTimeOffset parsedProcStart))
                                {
                                    procStart = parsedProcStart;
                                }

                                DateTimeOffset? heldSince = null;
                                string atText = LabFileIo.GetString(root, "at");
                                if (LabFileIo.TryParseTimestamp(atText, out DateTimeOffset parsedAt))
                                {
                                    heldSince = parsedAt;
                                }
                                else if (procStart.HasValue)
                                {
                                    heldSince = procStart;
                                }

                                bool alive = pid > 0 && isProcessAlive(pid, procStart);
                                if (alive)
                                {
                                    liveFileCount++;
                                }
                                else
                                {
                                    staleCount++;
                                }

                                holders.Add(new LabResourceTokenHolder
                                {
                                    RepoKey = repoKey,
                                    TicketId = ticketId,
                                    Pid = pid,
                                    PassId = passId,
                                    HeldSince = heldSince,
                                    IsStale = !alive,
                                    FilePath = file,
                                });
                            }
                        }
                    }
                }

                int liveLeaseCount = token switch
                {
                    "emulator" => liveEmulatorLeases,
                    "stage" => liveStageLeases,
                    _ => 0,
                };

                int heldCount = token switch
                {
                    "emulator" => Math.Max(liveFileCount, liveEmulatorLeases),
                    "stage" => Math.Max(liveFileCount, liveStageLeases),
                    _ => liveFileCount,
                };

                summaries.Add(new LabResourceTokenSummary
                {
                    Token = token,
                    HeldCount = heldCount,
                    Capacity = capacity,
                    Holders = holders.ToArray(),
                    StaleCount = staleCount,
                    LiveTokenFileCount = liveFileCount,
                    LiveLeaseCount = liveLeaseCount,
                });
            }

            return summaries;
        }

        private static List<LabTargetCard> BuildAndroidAndEmulatorCards(
            LabInventoryReadOptions opts,
            List<LabLeaseInfo> allLeases,
            Dictionary<string, LabLeaseInfo> leaseByKey,
            List<LabWarning> warnings)
        {
            var cardsBySerial = new Dictionary<string, LabTargetCard>(StringComparer.OrdinalIgnoreCase);
            var claimedLeaseKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            bool hasAndroidJson = !string.IsNullOrWhiteSpace(opts.AndroidDevicesJson);
            bool hasAdbLong = !string.IsNullOrWhiteSpace(opts.AdbDevicesLongOutput);

            if (hasAndroidJson)
            {
                foreach (LabTargetCard card in ParseAndroidDevicesJson(opts.AndroidDevicesJson!, leaseByKey, warnings))
                {
                    cardsBySerial[card.Key] = card;
                    if (card.Lease != null)
                    {
                        claimedLeaseKeys.Add(card.Lease.Key);
                    }
                }
            }

            if (hasAdbLong)
            {
                foreach (LabTargetCard card in ParseAdbDevicesLong(opts.AdbDevicesLongOutput!, leaseByKey))
                {
                    if (!cardsBySerial.ContainsKey(card.Key))
                    {
                        cardsBySerial[card.Key] = card;
                        if (card.Lease != null)
                        {
                            claimedLeaseKeys.Add(card.Lease.Key);
                        }
                    }
                }
            }

            if (opts.AdbMissing && !hasAndroidJson && !hasAdbLong)
            {
                AddWarning(
                    warnings,
                    "adb",
                    "adb-missing",
                    "Android debug bridge (adb) was not found; physical devices and running emulators cannot be listed.",
                    string.Empty,
                    retrySuggested: true);
            }

            // Surface leased-only emulator keys (avd:<name> or emulator-<port>) that are not currently online in adb output.
            foreach (LabLeaseInfo lease in allLeases)
            {
                if (!EmulatorLeaseKeyRegex.IsMatch(lease.Key))
                {
                    continue;
                }

                if (cardsBySerial.ContainsKey(lease.Key) || claimedLeaseKeys.Contains(lease.Key))
                {
                    continue;
                }

                string displayName = lease.Key.StartsWith("avd:", StringComparison.OrdinalIgnoreCase)
                    ? lease.Key.Substring(4)
                    : lease.Key;
                LabTargetState state = lease.IsOwnerHold
                    ? LabTargetState.OwnerHeld
                    : (lease.IsStale ? LabTargetState.Offline : LabTargetState.Unknown);
                string diagnostic = lease.IsOwnerHold
                    ? "Protected by Owner Hold."
                    : (lease.IsStale ? "Stale emulator lease; emulator is not currently online." : "Emulator lease held; live adb status unavailable.");

                cardsBySerial[lease.Key] = new LabTargetCard
                {
                    Key = lease.Key,
                    DisplayName = displayName,
                    Group = LabTargetGroup.Emulators,
                    State = state,
                    Transport = "Emulator",
                    FormFactor = "emulator",
                    SupportsWakeSleep = false,
                    SupportsScreenshot = false,
                    SupportsApkInstall = false,
                    Lease = lease,
                    Diagnostic = diagnostic,
                };
            }

            return cardsBySerial.Values.ToList();
        }

        public static IReadOnlyList<LabTargetCard> ParseAndroidDevicesJson(
            string json,
            IReadOnlyDictionary<string, LabLeaseInfo>? leasesByKey = null,
            IList<LabWarning>? warnings = null)
        {
            var results = new List<LabTargetCard>();
            if (string.IsNullOrWhiteSpace(json))
            {
                return results;
            }

            JsonDocument doc;
            try
            {
                doc = JsonDocument.Parse(json);
            }
            catch (JsonException ex)
            {
                if (warnings != null)
                {
                    AddWarning(warnings, "android-device", "malformed-json", "Could not parse android-device output: " + ex.Message, string.Empty, retrySuggested: true);
                }

                return results;
            }

            using (doc)
            {
                JsonElement rowsElement;
                if (doc.RootElement.ValueKind == JsonValueKind.Array)
                {
                    rowsElement = doc.RootElement;
                }
                else if (doc.RootElement.ValueKind == JsonValueKind.Object)
                {
                    if (LabFileIo.TryGetProperty(doc.RootElement, "ok", out JsonElement okEl) &&
                        okEl.ValueKind == JsonValueKind.False)
                    {
                        string reason = LabFileIo.GetString(doc.RootElement, "reason");
                        if (string.IsNullOrWhiteSpace(reason))
                        {
                            reason = "Android device listing reported failure.";
                        }

                        if (warnings != null)
                        {
                            AddWarning(warnings, "android-device", "command-failed", reason, string.Empty, retrySuggested: true);
                        }

                        return results;
                    }

                    if (!LabFileIo.TryGetProperty(doc.RootElement, "data", out rowsElement) ||
                        rowsElement.ValueKind != JsonValueKind.Array)
                    {
                        if (warnings != null)
                        {
                            AddWarning(warnings, "android-device", "malformed-json", "android-device JSON envelope is missing a 'data' array.", string.Empty, retrySuggested: true);
                        }

                        return results;
                    }
                }
                else
                {
                    if (warnings != null)
                    {
                        AddWarning(warnings, "android-device", "malformed-json", "android-device JSON must be an object or array.", string.Empty, retrySuggested: true);
                    }

                    return results;
                }

                foreach (JsonElement row in rowsElement.EnumerateArray())
                {
                    if (row.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    string id = LabFileIo.GetString(row, "id").Trim();
                    if (string.IsNullOrWhiteSpace(id))
                    {
                        continue;
                    }

                    bool isEmulator = EmulatorSerialRegex.IsMatch(id) ||
                                      (LabFileIo.TryGetProperty(row, "physical", out JsonElement physEl) &&
                                       physEl.ValueKind == JsonValueKind.False);
                    string rawState = LabFileIo.GetString(row, "state").Trim().ToLowerInvariant();
                    LabTargetState state = rawState switch
                    {
                        "ok" or "online" or "device" => LabTargetState.Online,
                        "unresponsive" => LabTargetState.Unreachable,
                        "offline" or "unauthorized" => LabTargetState.Offline,
                        _ => LabTargetState.Unknown,
                    };

                    string avdName = LabFileIo.GetString(row, "avdName").Trim();
                    if (string.IsNullOrWhiteSpace(avdName))
                    {
                        avdName = LabFileIo.GetString(row, "avd").Trim();
                    }

                    LabLeaseInfo? lease = MatchAndroidLease(leasesByKey, id, avdName);
                    if (lease != null && lease.IsOwnerHold)
                    {
                        state = LabTargetState.OwnerHeld;
                    }

                    string formFactor = LabFileIo.GetString(row, "formFactor").Trim().ToLowerInvariant();
                    if (string.IsNullOrWhiteSpace(formFactor) || formFactor == "unknown")
                    {
                        formFactor = isEmulator ? "emulator" : "phone";
                    }

                    string model = LabFileIo.GetString(row, "model").Trim();
                    string android = LabFileIo.GetString(row, "android").Trim();
                    string sdk = LabFileIo.GetString(row, "sdk").Trim();
                    int? battery = LabFileIo.GetNullableInt32(row, "batteryPercent") ?? LabFileIo.GetNullableInt32(row, "battery");
                    string screenState = LabFileIo.GetString(row, "screenState").Trim();
                    if (string.IsNullOrWhiteSpace(screenState))
                    {
                        screenState = LabFileIo.GetString(row, "screen").Trim();
                    }

                    string transport = isEmulator
                        ? "Emulator"
                        : (IsWifiSerial(id) ? "Wi-Fi" : "USB");

                    string displayName;
                    if (!string.IsNullOrWhiteSpace(avdName))
                    {
                        displayName = avdName;
                    }
                    else if (!string.IsNullOrWhiteSpace(model))
                    {
                        displayName = model;
                    }
                    else
                    {
                        displayName = id;
                    }

                    string diagnostic = string.Empty;
                    if (lease != null && lease.IsOwnerHold)
                    {
                        diagnostic = string.IsNullOrWhiteSpace(lease.Reason)
                            ? "Protected by Owner Hold."
                            : "Protected by Owner Hold: " + lease.Reason;
                    }
                    else if (rawState == "unauthorized")
                    {
                        diagnostic = "Device requires USB debugging authorization on screen.";
                    }
                    else if (rawState == "unresponsive")
                    {
                        diagnostic = "Device is connected but did not respond to status query.";
                    }
                    else if (rawState == "offline")
                    {
                        diagnostic = "Device is offline; reconnect cable or restart adb.";
                    }

                    bool isOnline = state == LabTargetState.Online;
                    results.Add(new LabTargetCard
                    {
                        Key = id,
                        DisplayName = displayName,
                        Group = isEmulator ? LabTargetGroup.Emulators : LabTargetGroup.AndroidDevices,
                        State = state,
                        Transport = transport,
                        DeviceModel = model,
                        OsVersion = !string.IsNullOrWhiteSpace(android) ? "Android " + android : string.Empty,
                        SdkVersion = sdk,
                        FormFactor = formFactor,
                        BatteryPercent = battery,
                        ScreenState = screenState,
                        SupportsWakeSleep = false,
                        SupportsScreenshot = isOnline,
                        SupportsApkInstall = isOnline,
                        Lease = lease,
                        Diagnostic = diagnostic,
                    });
                }
            }

            return results;
        }

        public static IReadOnlyList<LabTargetCard> ParseAdbDevicesLong(
            string output,
            IReadOnlyDictionary<string, LabLeaseInfo>? leasesByKey = null)
        {
            var results = new List<LabTargetCard>();
            if (string.IsNullOrWhiteSpace(output))
            {
                return results;
            }

            string[] lines = output.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
            foreach (string rawLine in lines)
            {
                string line = rawLine.Trim();
                if (line.Length == 0 ||
                    line.StartsWith("List of devices", StringComparison.OrdinalIgnoreCase) ||
                    line.StartsWith("* daemon", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                string[] tokens = line.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
                if (tokens.Length < 2)
                {
                    continue;
                }

                string serial = tokens[0];
                string rawState = tokens[1].ToLowerInvariant();
                string model = string.Empty;
                string product = string.Empty;
                string device = string.Empty;
                string avdName = string.Empty;

                for (int i = 2; i < tokens.Length; i++)
                {
                    string tok = tokens[i];
                    int colon = tok.IndexOf(':');
                    if (colon <= 0 || colon == tok.Length - 1)
                    {
                        continue;
                    }

                    string k = tok.Substring(0, colon);
                    string v = tok.Substring(colon + 1);
                    if (string.Equals(k, "model", StringComparison.OrdinalIgnoreCase))
                    {
                        model = v.Replace('_', ' ');
                    }
                    else if (string.Equals(k, "product", StringComparison.OrdinalIgnoreCase))
                    {
                        product = v;
                    }
                    else if (string.Equals(k, "device", StringComparison.OrdinalIgnoreCase))
                    {
                        device = v;
                    }
                    else if (string.Equals(k, "avd", StringComparison.OrdinalIgnoreCase))
                    {
                        avdName = v;
                    }
                }

                bool isEmulator = EmulatorSerialRegex.IsMatch(serial) || !string.IsNullOrWhiteSpace(avdName);
                string transport = isEmulator
                    ? "Emulator"
                    : (IsWifiSerial(serial) ? "Wi-Fi" : "USB");

                string combinedHint = string.Concat(model, " ", product, " ", device);
                bool looksWatch = combinedHint.IndexOf("watch", StringComparison.OrdinalIgnoreCase) >= 0 ||
                                  combinedHint.IndexOf("wear", StringComparison.OrdinalIgnoreCase) >= 0;
                string formFactor = looksWatch ? "watch" : (isEmulator ? "emulator" : "phone");

                LabTargetState state = rawState switch
                {
                    "device" => LabTargetState.Online,
                    "offline" => LabTargetState.Offline,
                    "unauthorized" => LabTargetState.Offline,
                    "unresponsive" => LabTargetState.Unreachable,
                    _ => LabTargetState.Unknown,
                };

                LabLeaseInfo? lease = MatchAndroidLease(leasesByKey, serial, avdName);
                if (lease != null && lease.IsOwnerHold)
                {
                    state = LabTargetState.OwnerHeld;
                }

                string diagnostic = string.Empty;
                if (lease != null && lease.IsOwnerHold)
                {
                    diagnostic = string.IsNullOrWhiteSpace(lease.Reason)
                        ? "Protected by Owner Hold."
                        : "Protected by Owner Hold: " + lease.Reason;
                }
                else if (rawState == "unauthorized")
                {
                    diagnostic = "Device requires USB debugging authorization on screen.";
                }
                else if (rawState == "offline")
                {
                    diagnostic = "Device is offline; reconnect cable or restart adb.";
                }

                string displayName = !string.IsNullOrWhiteSpace(avdName)
                    ? avdName
                    : (!string.IsNullOrWhiteSpace(model) ? model : serial);
                bool isOnline = state == LabTargetState.Online;

                results.Add(new LabTargetCard
                {
                    Key = serial,
                    DisplayName = displayName,
                    Group = isEmulator ? LabTargetGroup.Emulators : LabTargetGroup.AndroidDevices,
                    State = state,
                    Transport = transport,
                    DeviceModel = model,
                    FormFactor = formFactor,
                    SupportsWakeSleep = false,
                    SupportsScreenshot = isOnline,
                    SupportsApkInstall = isOnline,
                    Lease = lease,
                    Diagnostic = diagnostic,
                });
            }

            return results;
        }

        private static bool IsWifiSerial(string serial)
        {
            return serial.IndexOf(':') >= 0 || serial.StartsWith("adb-", StringComparison.OrdinalIgnoreCase);
        }

        private static LabLeaseInfo? MatchAndroidLease(
            IReadOnlyDictionary<string, LabLeaseInfo>? leasesByKey,
            string serial,
            string avdName)
        {
            if (leasesByKey == null || leasesByKey.Count == 0)
            {
                return null;
            }

            if (TryGetLeaseIgnoreCase(leasesByKey, serial, out LabLeaseInfo? bySerial))
            {
                return bySerial;
            }

            if (!string.IsNullOrWhiteSpace(avdName))
            {
                string avdKey = avdName.StartsWith("avd:", StringComparison.OrdinalIgnoreCase)
                    ? avdName
                    : "avd:" + avdName;
                if (TryGetLeaseIgnoreCase(leasesByKey, avdKey, out LabLeaseInfo? byAvd))
                {
                    return byAvd;
                }
            }

            return null;
        }

        private static bool TryGetLeaseIgnoreCase(
            IReadOnlyDictionary<string, LabLeaseInfo> leasesByKey,
            string key,
            out LabLeaseInfo? lease)
        {
            if (leasesByKey.TryGetValue(key, out lease))
            {
                return true;
            }

            foreach (KeyValuePair<string, LabLeaseInfo> kv in leasesByKey)
            {
                if (string.Equals(kv.Key, key, StringComparison.OrdinalIgnoreCase))
                {
                    lease = kv.Value;
                    return true;
                }
            }

            lease = null;
            return false;
        }

        private static List<LabTargetCard> BuildBrowserProfileCards(
            LabInventoryReadOptions opts,
            List<LabLeaseInfo> allLeases,
            Dictionary<string, LabLeaseInfo> leaseByKey,
            List<LabWarning> warnings)
        {
            var browserKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            foreach (LabLeaseInfo lease in allLeases)
            {
                if (lease.Key.StartsWith("browser:", StringComparison.OrdinalIgnoreCase))
                {
                    browserKeys.Add(lease.Key);
                }
            }

            if (opts.ConfiguredBrowserProfiles != null)
            {
                foreach (string rawProfile in opts.ConfiguredBrowserProfiles)
                {
                    if (string.IsNullOrWhiteSpace(rawProfile))
                    {
                        continue;
                    }

                    string trimmed = rawProfile.Trim();
                    string key = trimmed.StartsWith("browser:", StringComparison.OrdinalIgnoreCase)
                        ? trimmed
                        : "browser:" + trimmed;
                    browserKeys.Add(key);
                }
            }

            if (!string.IsNullOrWhiteSpace(opts.NodeMapPath))
            {
                ReadBrowserProfilesFromNodeMap(opts.NodeMapPath.Trim(), browserKeys, warnings);
            }

            var cards = new List<LabTargetCard>(browserKeys.Count);
            foreach (string key in browserKeys.OrderBy(k => k, StringComparer.OrdinalIgnoreCase))
            {
                leaseByKey.TryGetValue(key, out LabLeaseInfo? lease);
                string displayName = key.StartsWith("browser:", StringComparison.OrdinalIgnoreCase)
                    ? key.Substring(8)
                    : key;
                LabTargetState state;
                string diagnostic;

                if (lease != null && lease.IsOwnerHold)
                {
                    state = LabTargetState.OwnerHeld;
                    diagnostic = string.IsNullOrWhiteSpace(lease.Reason)
                        ? "Protected by Owner Hold."
                        : "Protected by Owner Hold: " + lease.Reason;
                }
                else if (lease != null && !lease.IsStale)
                {
                    state = LabTargetState.Running;
                    diagnostic = string.Empty;
                }
                else if (lease != null && lease.IsStale)
                {
                    state = LabTargetState.Offline;
                    diagnostic = "Stale browser profile lease detected.";
                }
                else
                {
                    state = LabTargetState.Online;
                    diagnostic = "Available browser profile.";
                }

                cards.Add(new LabTargetCard
                {
                    Key = key,
                    DisplayName = displayName,
                    Group = LabTargetGroup.BrowserProfiles,
                    State = state,
                    Transport = "Browser",
                    FormFactor = "browser",
                    SupportsWakeSleep = false,
                    SupportsScreenshot = false,
                    SupportsApkInstall = false,
                    Lease = lease,
                    Diagnostic = diagnostic,
                });
            }

            return cards;
        }

        private static void ReadBrowserProfilesFromNodeMap(
            string nodeMapPath,
            HashSet<string> browserKeys,
            List<LabWarning> warnings)
        {
            if (!File.Exists(nodeMapPath))
            {
                AddWarning(warnings, "nodeMap", "missing-config", "Configured node map file was not found.", nodeMapPath, retrySuggested: false);
                return;
            }

            string raw;
            try
            {
                raw = LabFileIo.ReadAllTextShared(nodeMapPath);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                AddWarning(warnings, "nodeMap", "io-error", "Could not read node map file: " + ex.Message, nodeMapPath, retrySuggested: true);
                return;
            }

            JsonDocument doc;
            try
            {
                doc = JsonDocument.Parse(raw);
            }
            catch (JsonException ex)
            {
                AddWarning(warnings, "nodeMap", "malformed-json", "Node map JSON is unreadable: " + ex.Message, nodeMapPath, retrySuggested: false);
                return;
            }

            using (doc)
            {
                if (!LabFileIo.TryGetProperty(doc.RootElement, "nodes", out JsonElement nodesEl) ||
                    nodesEl.ValueKind != JsonValueKind.Array)
                {
                    AddWarning(warnings, "nodeMap", "malformed-json", "Node map JSON is missing a 'nodes' array.", nodeMapPath, retrySuggested: false);
                    return;
                }

                foreach (JsonElement node in nodesEl.EnumerateArray())
                {
                    if (node.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    string kind = LabFileIo.GetString(node, "kind").Trim();
                    string leaseKey = LabFileIo.GetString(node, "leaseKey").Trim();
                    string id = LabFileIo.GetString(node, "id").Trim();

                    if (leaseKey.StartsWith("browser:", StringComparison.OrdinalIgnoreCase))
                    {
                        browserKeys.Add(leaseKey);
                    }
                    else if (string.Equals(kind, "browser", StringComparison.OrdinalIgnoreCase) && !string.IsNullOrWhiteSpace(id))
                    {
                        browserKeys.Add("browser:" + id);
                    }
                }
            }
        }

        private static List<LabDeliveredApkOption> ReadDeliveredApks(
            string? explicitDeliveryRoot,
            Dictionary<string, string> repoPaths,
            List<LabWarning> warnings)
        {
            var results = new List<LabDeliveredApkOption>();
            string deliveryRoot = ResolveDeliveryRoot(explicitDeliveryRoot);
            if (string.IsNullOrWhiteSpace(deliveryRoot) || !Directory.Exists(deliveryRoot))
            {
                AddWarning(
                    warnings,
                    "delivery",
                    "empty-delivery",
                    "Delivery folder was not found; no delivered Android APKs are available yet.",
                    deliveryRoot,
                    retrySuggested: false);
                return results;
            }

            Dictionary<string, (string PackageId, string DebugPackageId)> profilePackages =
                ReadRepoAndroidPackages(repoPaths, warnings);

            string[] projectDirs;
            try
            {
                projectDirs = PqFileEngineBridge.ListDirectories(deliveryRoot);
            }
            catch (Exception ex)
            {
                AddWarning(warnings, "delivery", "io-error", "Could not list delivery folder: " + ex.Message, deliveryRoot, retrySuggested: true);
                return results;
            }

            Array.Sort(projectDirs, StringComparer.OrdinalIgnoreCase);

            foreach (string projectDir in projectDirs)
            {
                string repoKey = Path.GetFileName(projectDir);
                if (string.IsNullOrWhiteSpace(repoKey))
                {
                    continue;
                }

                string latestPath = Path.Combine(projectDir, "LATEST");
                if (!File.Exists(latestPath))
                {
                    continue;
                }

                string version;
                try
                {
                    version = LabFileIo.ReadAllTextShared(latestPath).Trim();
                }
                catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
                {
                    AddWarning(warnings, "delivery", "io-error", $"Could not read LATEST pointer for '{repoKey}': {ex.Message}", latestPath, retrySuggested: true);
                    continue;
                }

                if (string.IsNullOrWhiteSpace(version) || !IsSafePathSegment(version))
                {
                    AddWarning(warnings, "delivery", "invalid-version", $"Ignored unsafe or empty LATEST pointer for '{repoKey}'.", latestPath, retrySuggested: false);
                    continue;
                }

                string versionDir = Path.Combine(projectDir, version);
                if (!Directory.Exists(versionDir))
                {
                    AddWarning(warnings, "delivery", "missing-version", $"LATEST version '{version}' folder is missing for '{repoKey}'.", versionDir, retrySuggested: false);
                    continue;
                }

                string[] apkFiles;
                try
                {
                    apkFiles = PqFileEngineBridge.ListFiles(versionDir, "*.apk");
                }
                catch (Exception ex)
                {
                    AddWarning(warnings, "delivery", "io-error", $"Could not list APKs for '{repoKey}' version '{version}': {ex.Message}", versionDir, retrySuggested: true);
                    continue;
                }

                Array.Sort(apkFiles, StringComparer.OrdinalIgnoreCase);
                profilePackages.TryGetValue(repoKey, out (string PackageId, string DebugPackageId) pkgPair);

                foreach (string apkPath in apkFiles)
                {
                    string fileName = Path.GetFileName(apkPath);
                    string sha256 = ReadSha256Sidecar(apkPath + ".sha256");
                    bool isDebugApk = fileName.IndexOf("debug", StringComparison.OrdinalIgnoreCase) >= 0;
                    string packageId = isDebugApk
                        ? (!string.IsNullOrWhiteSpace(pkgPair.DebugPackageId) ? pkgPair.DebugPackageId : pkgPair.PackageId)
                        : (!string.IsNullOrWhiteSpace(pkgPair.PackageId) ? pkgPair.PackageId : pkgPair.DebugPackageId);

                    results.Add(new LabDeliveredApkOption
                    {
                        RepoKey = repoKey,
                        Version = version,
                        ApkPath = apkPath,
                        ApkFileName = fileName,
                        Sha256 = sha256,
                        PackageId = packageId ?? string.Empty,
                    });
                }
            }

            if (results.Count == 0)
            {
                AddWarning(
                    warnings,
                    "delivery",
                    "empty-delivery",
                    "No delivered Android APK packages were found under the delivery folder.",
                    deliveryRoot,
                    retrySuggested: false);
            }

            return results;
        }

        private static string ResolveDeliveryRoot(string? explicitDeliveryRoot)
        {
            if (!string.IsNullOrWhiteSpace(explicitDeliveryRoot))
            {
                return explicitDeliveryRoot.Trim();
            }

            string? envRoot = Environment.GetEnvironmentVariable("SZA_DELIVERY_ROOT");
            if (!string.IsNullOrWhiteSpace(envRoot))
            {
                return envRoot.Trim();
            }

            return DefaultDeliveryRoot;
        }

        private static bool IsSafePathSegment(string value)
        {
            if (value.Contains("..", StringComparison.Ordinal) ||
                value.IndexOfAny(new[] { '/', '\\' }) >= 0)
            {
                return false;
            }

            return SafeSegmentRegex.IsMatch(value);
        }

        private static string ReadSha256Sidecar(string sidecarPath)
        {
            if (!File.Exists(sidecarPath))
            {
                return string.Empty;
            }

            try
            {
                string raw = LabFileIo.ReadAllTextShared(sidecarPath).Trim();
                if (raw.Length == 0)
                {
                    return string.Empty;
                }

                string[] parts = raw.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
                return parts.Length > 0 ? parts[0].Trim().ToLowerInvariant() : string.Empty;
            }
            catch (Exception)
            {
                return string.Empty;
            }
        }

        private static Dictionary<string, (string PackageId, string DebugPackageId)> ReadRepoAndroidPackages(
            Dictionary<string, string> repoPaths,
            List<LabWarning> warnings)
        {
            var map = new Dictionary<string, (string PackageId, string DebugPackageId)>(StringComparer.OrdinalIgnoreCase);
            foreach (KeyValuePair<string, string> kv in repoPaths)
            {
                if (string.IsNullOrWhiteSpace(kv.Value) || !Directory.Exists(kv.Value))
                {
                    continue;
                }

                string profilePath = Path.Combine(kv.Value, ".sza-profile.json");
                if (!File.Exists(profilePath))
                {
                    continue;
                }

                string raw;
                try
                {
                    raw = LabFileIo.ReadAllTextShared(profilePath);
                }
                catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
                {
                    AddWarning(warnings, "profile", "io-error", $"Could not read .sza-profile.json for '{kv.Key}': {ex.Message}", profilePath, retrySuggested: true);
                    continue;
                }

                JsonDocument doc;
                try
                {
                    doc = JsonDocument.Parse(raw);
                }
                catch (JsonException ex)
                {
                    AddWarning(warnings, "profile", "malformed-json", $"Malformed .sza-profile.json for '{kv.Key}': {ex.Message}", profilePath, retrySuggested: false);
                    continue;
                }

                using (doc)
                {
                    if (!LabFileIo.TryGetProperty(doc.RootElement, "android", out JsonElement androidEl) ||
                        androidEl.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    string packageId = LabFileIo.GetString(androidEl, "packageId").Trim();
                    string debugPackageId = LabFileIo.GetString(androidEl, "debugPackageId").Trim();
                    if (string.IsNullOrWhiteSpace(debugPackageId) && !string.IsNullOrWhiteSpace(packageId))
                    {
                        debugPackageId = packageId + ".debug";
                    }

                    if (!string.IsNullOrWhiteSpace(packageId) || !string.IsNullOrWhiteSpace(debugPackageId))
                    {
                        map[kv.Key] = (packageId, debugPackageId);
                    }
                }
            }

            return map;
        }

        private static void AddWarning(
            IList<LabWarning> warnings,
            string source,
            string code,
            string message,
            string path,
            bool retrySuggested)
        {
            warnings.Add(new LabWarning
            {
                Source = source,
                Code = code,
                Message = message,
                Path = path,
                RetrySuggested = retrySuggested,
            });
        }
    }
}
