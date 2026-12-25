#nullable enable
// CANONR-1056 (child 3/5 of CANONR-0942): strictly read-only Agent-Chat monitor service
// matching tools/harness/chat/agent-chat-store.ps1 schema 1.
// Zero WPF, zero UiKit, zero WinForms, zero network calls, zero file writes or sweeps.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Telemetry
{
    public sealed class AgentChatMonitorService
    {
        public const string DefaultAgentChatRelativeDir = "temp/AGENT-CHAT";
        public const int ExpectedSchema = 1;

        public static readonly Regex MessageFileNameRegex = new Regex(
            @"^(?<stamp>\d{8}T\d{9})Z_(?<kind>[a-z]+)_(?<agent>[A-Za-z0-9\-]+)_(?<rand>[0-9a-f]{4})\.json$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex SafeNameRegex = new Regex(
            @"[^A-Za-z0-9\-]",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly EnumerationOptions RecursiveFileOptions = new EnumerationOptions
        {
            RecurseSubdirectories = true,
            IgnoreInaccessible = true,
            AttributesToSkip = FileAttributes.ReparsePoint
        };

        private readonly Func<DateTimeOffset> _clock;

        private sealed class ParsedEntry
        {
            public required AgentChatMessage Message { get; init; }
            public required string Stamp { get; init; }
        }

        public AgentChatMonitorService(Func<DateTimeOffset>? clock = null)
        {
            _clock = clock ?? (() => DateTimeOffset.UtcNow);
        }

        public AgentChatSnapshot ReadSnapshot(
            string repoRoot,
            AgentChatFilter? filter = null,
            DateTimeOffset? nowOverride = null)
        {
            string repoKey = filter?.RepoKey ?? string.Empty;
            return ReadSnapshot(repoKey, repoRoot, filter, nowOverride);
        }

        public AgentChatSnapshot ReadSnapshot(
            string repoKey,
            string repoRoot,
            AgentChatFilter? filter = null,
            DateTimeOffset? nowOverride = null)
        {
            AgentChatFilter applied = filter ?? AgentChatFilter.Default;
            DateTimeOffset evaluatedAtUtc = (nowOverride ?? _clock()).ToUniversalTime();

            if (string.IsNullOrWhiteSpace(repoRoot))
            {
                return BuildSnapshot(
                    repoKey,
                    string.Empty,
                    string.Empty,
                    false,
                    0,
                    Array.Empty<AgentChatMessage>(),
                    applied,
                    evaluatedAtUtc);
            }

            string normalizedRepoRoot;
            try
            {
                normalizedRepoRoot = Path.GetFullPath(repoRoot);
            }
            catch (Exception ex) when (ex is ArgumentException || ex is NotSupportedException || ex is PathTooLongException)
            {
                return BuildSnapshot(
                    repoKey,
                    repoRoot,
                    string.Empty,
                    false,
                    0,
                    Array.Empty<AgentChatMessage>(),
                    applied,
                    evaluatedAtUtc);
            }

            string chatRoot = ResolveChatRoot(normalizedRepoRoot);
            bool chatDirExists = Directory.Exists(chatRoot);
            if (!chatDirExists)
            {
                return BuildSnapshot(
                    repoKey,
                    normalizedRepoRoot,
                    chatRoot,
                    false,
                    0,
                    Array.Empty<AgentChatMessage>(),
                    applied,
                    evaluatedAtUtc);
            }

            var scopeMtimeCache = new Dictionary<string, DateTimeOffset?>(StringComparer.OrdinalIgnoreCase);
            var nameCache = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            var parsed = new List<ParsedEntry>();
            int skipped = 0;

            skipped += ReadStreamDirectory(
                Path.Combine(chatRoot, "progress"),
                AgentChatStreamKind.Progress,
                normalizedRepoRoot,
                chatRoot,
                evaluatedAtUtc,
                scopeMtimeCache,
                nameCache,
                parsed);

            skipped += ReadStreamDirectory(
                Path.Combine(chatRoot, "findings"),
                AgentChatStreamKind.Finding,
                normalizedRepoRoot,
                chatRoot,
                evaluatedAtUtc,
                scopeMtimeCache,
                nameCache,
                parsed);

            parsed.Sort(CompareEntriesNewestFirst);

            var allMessages = new List<AgentChatMessage>(parsed.Count);
            foreach (ParsedEntry entry in parsed)
            {
                allMessages.Add(entry.Message);
            }

            return BuildSnapshot(
                repoKey,
                normalizedRepoRoot,
                chatRoot,
                true,
                skipped,
                allMessages,
                applied,
                evaluatedAtUtc);
        }

        public static string ResolveChatRoot(string repoRoot)
        {
            string repoRootFull = Path.GetFullPath(repoRoot);
            string configured = DefaultAgentChatRelativeDir;

            string profilePath = Path.Combine(repoRootFull, ".sza-profile.json");
            if (TryReadTextShared(profilePath, out string profileJson) && !string.IsNullOrWhiteSpace(profileJson))
            {
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(profileJson);
                    if (doc.RootElement.ValueKind == JsonValueKind.Object &&
                        doc.RootElement.TryGetProperty("paths", out JsonElement pathsEl) &&
                        pathsEl.ValueKind == JsonValueKind.Object &&
                        pathsEl.TryGetProperty("agentChatDir", out JsonElement dirEl) &&
                        dirEl.ValueKind == JsonValueKind.String)
                    {
                        string? rawDir = dirEl.GetString();
                        if (!string.IsNullOrWhiteSpace(rawDir))
                        {
                            configured = rawDir.Trim();
                        }
                    }
                }
                catch (JsonException)
                {
                    // Fall back to default agent chat directory when profile JSON is malformed.
                }
            }

            try
            {
                string combined = Path.IsPathRooted(configured)
                    ? configured
                    : Path.Combine(repoRootFull, configured);
                return Path.GetFullPath(combined);
            }
            catch (Exception ex) when (ex is ArgumentException || ex is NotSupportedException || ex is PathTooLongException)
            {
                return Path.GetFullPath(Path.Combine(repoRootFull, DefaultAgentChatRelativeDir));
            }
        }

        public static bool TryResolveSafeScopePath(
            string repoRootFull,
            string rawScopePath,
            out string resolvedFullPath)
        {
            resolvedFullPath = string.Empty;

            if (string.IsNullOrWhiteSpace(repoRootFull) || string.IsNullOrWhiteSpace(rawScopePath))
            {
                return false;
            }

            string trimmed = rawScopePath.Trim();
            if (trimmed.IndexOf('\0') >= 0 || trimmed.IndexOfAny(Path.GetInvalidPathChars()) >= 0)
            {
                return false;
            }

            if (Path.IsPathRooted(trimmed) && !Path.IsPathFullyQualified(trimmed))
            {
                return false;
            }

            string normalizedRoot;
            string candidate;
            try
            {
                normalizedRoot = Path.GetFullPath(repoRootFull)
                    .TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                candidate = Path.IsPathRooted(trimmed)
                    ? Path.GetFullPath(trimmed)
                    : Path.GetFullPath(Path.Combine(normalizedRoot, trimmed));
            }
            catch (Exception ex) when (ex is ArgumentException || ex is NotSupportedException || ex is PathTooLongException)
            {
                return false;
            }

            string rootPrefix = normalizedRoot + Path.DirectorySeparatorChar;
            if (!IsPathInsideRoot(candidate, normalizedRoot, rootPrefix))
            {
                return false;
            }

            if (!CheckReparseTargetInsideRoot(candidate, normalizedRoot, rootPrefix))
            {
                return false;
            }

            resolvedFullPath = candidate;
            return true;
        }

        public static IReadOnlyList<AgentChatMessage> FilterMessages(
            IEnumerable<AgentChatMessage> messages,
            AgentChatFilter? filter)
        {
            AgentChatFilter applied = filter ?? AgentChatFilter.Default;
            string ticketFilter = (applied.Ticket ?? string.Empty).Trim();
            string agentFilter = (applied.Agent ?? string.Empty).Trim();
            string kindFilter = (applied.Kind ?? string.Empty).Trim();

            var result = new List<AgentChatMessage>();
            foreach (AgentChatMessage msg in messages)
            {
                if (applied.Stream.HasValue && msg.Stream != applied.Stream.Value)
                {
                    continue;
                }

                if (!applied.IncludeExpired &&
                    msg.Stream == AgentChatStreamKind.Finding &&
                    msg.ValidityState != AgentChatValidityState.Active)
                {
                    continue;
                }

                if (ticketFilter.Length > 0 &&
                    !string.Equals(msg.Ticket.Trim(), ticketFilter, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                if (agentFilter.Length > 0 &&
                    !string.Equals(msg.AgentId, agentFilter, StringComparison.OrdinalIgnoreCase) &&
                    !string.Equals(msg.AgentName, agentFilter, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                if (kindFilter.Length > 0 &&
                    !string.Equals(msg.Kind, kindFilter, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                result.Add(msg);
            }

            return result;
        }

        public static AgentChatSnapshot BuildSnapshot(
            string repoKey,
            string repoRootPath,
            string chatRootPath,
            bool chatDirectoryExists,
            int skippedFileCount,
            IReadOnlyList<AgentChatMessage> allMessages,
            AgentChatFilter? filter,
            DateTimeOffset evaluatedAtUtc)
        {
            AgentChatFilter applied = filter ?? AgentChatFilter.Default;

            var tickets = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var agents = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var kinds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            int totalActiveFindings = 0;

            foreach (AgentChatMessage msg in allMessages)
            {
                if (!string.IsNullOrWhiteSpace(msg.Ticket))
                {
                    tickets.Add(msg.Ticket.Trim());
                }

                string agentFacet = !string.IsNullOrWhiteSpace(msg.AgentName) ? msg.AgentName : msg.AgentId;
                if (!string.IsNullOrWhiteSpace(agentFacet))
                {
                    agents.Add(agentFacet);
                }

                if (!string.IsNullOrWhiteSpace(msg.Kind))
                {
                    kinds.Add(msg.Kind);
                }

                if (msg.IsActiveFinding)
                {
                    totalActiveFindings++;
                }
            }

            IReadOnlyList<AgentChatMessage> filtered = FilterMessages(allMessages, applied);
            int filteredActiveFindings = 0;
            foreach (AgentChatMessage msg in filtered)
            {
                if (msg.IsActiveFinding)
                {
                    filteredActiveFindings++;
                }
            }

            return new AgentChatSnapshot
            {
                RepoKey = repoKey,
                RepoRootPath = repoRootPath,
                ChatRootPath = chatRootPath,
                EvaluatedAtUtc = evaluatedAtUtc,
                AppliedFilter = applied,
                Messages = filtered,
                AvailableTickets = ToSortedList(tickets),
                AvailableAgents = ToSortedList(agents),
                AvailableKinds = ToSortedList(kinds),
                ActiveFindingCount = filteredActiveFindings,
                TotalActiveFindingCount = totalActiveFindings,
                TotalMessageCount = allMessages.Count,
                SkippedFileCount = skippedFileCount,
                ChatDirectoryExists = chatDirectoryExists,
                TrustNotice = AgentChatSnapshot.DefaultTrustNotice
            };
        }

        private static int ReadStreamDirectory(
            string streamDir,
            AgentChatStreamKind streamKind,
            string repoRootFull,
            string chatRoot,
            DateTimeOffset nowUtc,
            Dictionary<string, DateTimeOffset?> scopeMtimeCache,
            Dictionary<string, string> nameCache,
            List<ParsedEntry> output)
        {
            if (!Directory.Exists(streamDir))
            {
                return 0;
            }

            int skipped = 0;
            IEnumerable<string> files;
            try
            {
                files = Directory.EnumerateFiles(streamDir, "*.json", SearchOption.TopDirectoryOnly);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return 0;
            }

            foreach (string filePath in files)
            {
                string fileName = Path.GetFileName(filePath);
                Match nameMatch = MessageFileNameRegex.Match(fileName);
                if (!nameMatch.Success)
                {
                    skipped++;
                    continue;
                }

                if (!TryReadTextShared(filePath, out string json) || string.IsNullOrWhiteSpace(json))
                {
                    skipped++;
                    continue;
                }

                string stamp = nameMatch.Groups["stamp"].Value;
                string fileKind = nameMatch.Groups["kind"].Value;
                string fileAgent = nameMatch.Groups["agent"].Value;

                AgentChatMessage? message = TryParseMessage(
                    json,
                    filePath,
                    fileName,
                    fileKind,
                    fileAgent,
                    streamKind,
                    repoRootFull,
                    chatRoot,
                    nowUtc,
                    scopeMtimeCache,
                    nameCache);

                if (message == null)
                {
                    skipped++;
                    continue;
                }

                output.Add(new ParsedEntry
                {
                    Message = message,
                    Stamp = stamp
                });
            }

            return skipped;
        }

        private static AgentChatMessage? TryParseMessage(
            string json,
            string filePath,
            string fileName,
            string fileKind,
            string fileAgent,
            AgentChatStreamKind streamKind,
            string repoRootFull,
            string chatRoot,
            DateTimeOffset nowUtc,
            Dictionary<string, DateTimeOffset?> scopeMtimeCache,
            Dictionary<string, string> nameCache)
        {
            try
            {
                using JsonDocument doc = JsonDocument.Parse(json);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    return null;
                }

                if (!TryGetInt32(root, "schema", out int schema) || schema != ExpectedSchema)
                {
                    return null;
                }

                string streamText = GetString(root, "stream");
                if (!string.IsNullOrWhiteSpace(streamText))
                {
                    string expectedStream = streamKind == AgentChatStreamKind.Progress ? "progress" : "finding";
                    if (!string.Equals(streamText.Trim(), expectedStream, StringComparison.OrdinalIgnoreCase))
                    {
                        return null;
                    }
                }

                string atRaw = GetString(root, "at");
                if (string.IsNullOrWhiteSpace(atRaw) ||
                    !DateTimeOffset.TryParse(
                        atRaw,
                        CultureInfo.InvariantCulture,
                        DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
                        out DateTimeOffset timestampUtc))
                {
                    return null;
                }

                string jsonKind = GetString(root, "kind");
                string effectiveKind = AgentChatKinds.Normalize(
                    string.IsNullOrWhiteSpace(jsonKind) ? fileKind : jsonKind);
                if (effectiveKind.Length == 0)
                {
                    return null;
                }

                string agentId = fileAgent;
                string agentName = string.Empty;
                string agentRuntime = string.Empty;
                string agentModel = string.Empty;
                string agentInstance = string.Empty;
                string agentEntrypoint = string.Empty;
                string explicitRole = string.Empty;

                if (root.TryGetProperty("agent", out JsonElement agentEl) && agentEl.ValueKind == JsonValueKind.Object)
                {
                    string parsedId = GetString(agentEl, "id");
                    if (!string.IsNullOrWhiteSpace(parsedId))
                    {
                        agentId = parsedId.Trim();
                    }

                    agentName = GetString(agentEl, "name").Trim();
                    agentRuntime = GetString(agentEl, "runtime").Trim();
                    agentModel = GetString(agentEl, "model").Trim();
                    agentInstance = GetString(agentEl, "instance").Trim();
                    agentEntrypoint = GetString(agentEl, "entrypoint").Trim();
                    explicitRole = GetString(agentEl, "role").Trim();
                }

                if (string.IsNullOrWhiteSpace(agentName) && !string.IsNullOrWhiteSpace(agentId))
                {
                    agentName = ResolveDisplayName(chatRoot, agentId, nameCache);
                }

                string agentRole = BuildAgentRole(explicitRole, agentRuntime, agentModel, agentEntrypoint);
                string ticket = GetString(root, "ticket").Trim();
                string phase = GetString(root, "phase").Trim();
                string note = GetString(root, "note");
                IReadOnlyList<string> domains = ReadStringList(root, "domains");

                if (streamKind == AgentChatStreamKind.Progress)
                {
                    return new AgentChatMessage
                    {
                        Stream = AgentChatStreamKind.Progress,
                        TimestampUtc = timestampUtc,
                        AgentId = agentId,
                        AgentName = agentName,
                        AgentRole = agentRole,
                        AgentRuntime = agentRuntime,
                        AgentModel = agentModel,
                        AgentInstance = agentInstance,
                        Kind = effectiveKind,
                        Ticket = ticket,
                        Phase = phase,
                        Domains = domains,
                        Note = note,
                        ValidityState = AgentChatValidityState.NotApplicable,
                        FilePath = filePath,
                        FileName = fileName
                    };
                }

                string topic = GetString(root, "topic").Trim();
                string device = GetString(root, "device").Trim();
                IReadOnlyList<string> scopePaths = ReadStringList(root, "scope");
                int? ttlMinutes = TryGetInt32(root, "ttlMinutes", out int ttl) ? ttl : (int?)null;
                string expiresAtRaw = GetString(root, "expiresAt");
                AgentChatEvidence? evidence = ReadEvidence(root);

                (AgentChatValidityState validityState, string validityReason, DateTimeOffset? expiresAtUtc, TimeSpan? remaining) =
                    EvaluateFindingValidity(
                        repoRootFull,
                        timestampUtc,
                        nowUtc,
                        scopePaths,
                        ttlMinutes,
                        expiresAtRaw,
                        device,
                        scopeMtimeCache);

                return new AgentChatMessage
                {
                    Stream = AgentChatStreamKind.Finding,
                    TimestampUtc = timestampUtc,
                    AgentId = agentId,
                    AgentName = agentName,
                    AgentRole = agentRole,
                    AgentRuntime = agentRuntime,
                    AgentModel = agentModel,
                    AgentInstance = agentInstance,
                    Kind = effectiveKind,
                    Ticket = ticket,
                    Phase = phase,
                    Domains = domains,
                    Note = note,
                    FindingTopic = topic,
                    ScopePaths = scopePaths,
                    TtlMinutes = ttlMinutes,
                    ExpiresAtUtc = expiresAtUtc,
                    RemainingValidity = remaining,
                    ValidityState = validityState,
                    ValidityReason = validityReason,
                    Evidence = evidence,
                    Device = device,
                    FilePath = filePath,
                    FileName = fileName
                };
            }
            catch (JsonException)
            {
                return null;
            }
        }

        private static (AgentChatValidityState State, string Reason, DateTimeOffset? ExpiresAtUtc, TimeSpan? Remaining)
            EvaluateFindingValidity(
                string repoRootFull,
                DateTimeOffset atUtc,
                DateTimeOffset nowUtc,
                IReadOnlyList<string> scopePaths,
                int? ttlMinutes,
                string expiresAtRaw,
                string device,
                Dictionary<string, DateTimeOffset?> scopeMtimeCache)
        {
            DateTimeOffset? expiresAtUtc = null;
            if (!string.IsNullOrWhiteSpace(expiresAtRaw))
            {
                if (!DateTimeOffset.TryParse(
                        expiresAtRaw,
                        CultureInfo.InvariantCulture,
                        DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
                        out DateTimeOffset parsedExpiry))
                {
                    return (AgentChatValidityState.Expired, "unreadable expiry", null, TimeSpan.Zero);
                }

                expiresAtUtc = parsedExpiry;
            }
            else if (ttlMinutes.HasValue && ttlMinutes.Value >= 0)
            {
                expiresAtUtc = atUtc.AddMinutes(ttlMinutes.Value);
            }

            if (expiresAtUtc.HasValue && expiresAtUtc.Value <= nowUtc)
            {
                return (AgentChatValidityState.Expired, "expired", expiresAtUtc, TimeSpan.Zero);
            }

            foreach (string rel in scopePaths)
            {
                if (!TryResolveSafeScopePath(repoRootFull, rel, out string fullPath))
                {
                    return (
                        AgentChatValidityState.ScopeMissing,
                        string.Concat("scope path outside repository: ", rel),
                        expiresAtUtc,
                        TimeSpan.Zero);
                }

                if (!scopeMtimeCache.TryGetValue(fullPath, out DateTimeOffset? latestUtc))
                {
                    latestUtc = MeasureLatestWriteTimeUtc(fullPath);
                    scopeMtimeCache[fullPath] = latestUtc;
                }

                if (!latestUtc.HasValue)
                {
                    return (
                        AgentChatValidityState.ScopeMissing,
                        string.Concat("scope path gone: ", rel),
                        expiresAtUtc,
                        TimeSpan.Zero);
                }

                if (latestUtc.Value > atUtc)
                {
                    return (
                        AgentChatValidityState.ScopeChanged,
                        string.Concat("scope changed: ", rel),
                        expiresAtUtc,
                        TimeSpan.Zero);
                }
            }

            TimeSpan? remaining = null;
            if (expiresAtUtc.HasValue)
            {
                remaining = expiresAtUtc.Value > nowUtc ? expiresAtUtc.Value - nowUtc : TimeSpan.Zero;
            }

            string aliveReason = string.IsNullOrWhiteSpace(device)
                ? "alive"
                : string.Concat("alive (device: ", device, ", live adb not probed)");

            return (AgentChatValidityState.Active, aliveReason, expiresAtUtc, remaining);
        }

        private static DateTimeOffset? MeasureLatestWriteTimeUtc(string fullPath)
        {
            try
            {
                if (File.Exists(fullPath))
                {
                    return new DateTimeOffset(File.GetLastWriteTimeUtc(fullPath), TimeSpan.Zero);
                }

                if (!Directory.Exists(fullPath))
                {
                    return null;
                }

                DateTime latest = Directory.GetLastWriteTimeUtc(fullPath);
                foreach (string child in Directory.EnumerateFiles(fullPath, "*", RecursiveFileOptions))
                {
                    try
                    {
                        DateTime childTime = File.GetLastWriteTimeUtc(child);
                        if (childTime > latest)
                        {
                            latest = childTime;
                        }
                    }
                    catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
                    {
                        // Skip unreadable child while evaluating directory freshness.
                    }
                }

                return new DateTimeOffset(latest, TimeSpan.Zero);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return null;
            }
        }

        private static bool IsPathInsideRoot(string candidatePath, string normalizedRoot, string rootPrefix)
        {
            string trimmedCandidate = candidatePath.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            return string.Equals(trimmedCandidate, normalizedRoot, StringComparison.OrdinalIgnoreCase) ||
                   candidatePath.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase);
        }

        private static bool CheckReparseTargetInsideRoot(string candidatePath, string normalizedRoot, string rootPrefix)
        {
            try
            {
                FileSystemInfo? info = null;
                if (Directory.Exists(candidatePath))
                {
                    info = new DirectoryInfo(candidatePath);
                }
                else if (File.Exists(candidatePath))
                {
                    info = new FileInfo(candidatePath);
                }

                if (info == null || string.IsNullOrEmpty(info.LinkTarget))
                {
                    return true;
                }

                FileSystemInfo? target = info.ResolveLinkTarget(returnFinalTarget: true);
                if (target == null)
                {
                    return false;
                }

                string targetFull = Path.GetFullPath(target.FullName);
                return IsPathInsideRoot(targetFull, normalizedRoot, rootPrefix);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is System.Security.SecurityException)
            {
                return false;
            }
        }

        private static string ResolveDisplayName(
            string chatRoot,
            string agentId,
            Dictionary<string, string> nameCache)
        {
            if (nameCache.TryGetValue(agentId, out string? cached))
            {
                return cached;
            }

            string safeId = SafeNameRegex.Replace(agentId, "-");
            if (string.IsNullOrWhiteSpace(safeId))
            {
                safeId = "unknown";
            }

            string fallback = agentId.Length > 8 ? agentId.Substring(0, 8) : agentId;
            string namePath = Path.Combine(chatRoot, "names", string.Concat(safeId, ".json"));
            string resolved = fallback;

            if (TryReadTextShared(namePath, out string nameJson) && !string.IsNullOrWhiteSpace(nameJson))
            {
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(nameJson);
                    if (doc.RootElement.ValueKind == JsonValueKind.Object)
                    {
                        string parsedName = GetString(doc.RootElement, "name").Trim();
                        if (!string.IsNullOrWhiteSpace(parsedName))
                        {
                            resolved = parsedName;
                        }
                    }
                }
                catch (JsonException)
                {
                    // Fall back to short agent id when nickname file is malformed.
                }
            }

            nameCache[agentId] = resolved;
            return resolved;
        }

        private static string BuildAgentRole(
            string explicitRole,
            string runtime,
            string model,
            string entrypoint)
        {
            if (!string.IsNullOrWhiteSpace(explicitRole))
            {
                return explicitRole;
            }

            bool hasRuntime = !string.IsNullOrWhiteSpace(runtime) && !string.Equals(runtime, "unknown", StringComparison.OrdinalIgnoreCase);
            bool hasModel = !string.IsNullOrWhiteSpace(model) && !string.Equals(model, "unknown", StringComparison.OrdinalIgnoreCase);

            if (hasRuntime && hasModel)
            {
                return string.Concat(runtime, "/", model);
            }

            if (hasRuntime)
            {
                return runtime;
            }

            if (hasModel)
            {
                return model;
            }

            if (!string.IsNullOrWhiteSpace(entrypoint) && !string.Equals(entrypoint, "-", StringComparison.Ordinal))
            {
                return entrypoint;
            }

            return "unknown";
        }

        private static AgentChatEvidence? ReadEvidence(JsonElement root)
        {
            if (!root.TryGetProperty("evidence", out JsonElement evEl) || evEl.ValueKind != JsonValueKind.Object)
            {
                return null;
            }

            string command = GetString(evEl, "command").Trim();
            int? exitCode = TryGetInt32(evEl, "exitCode", out int code) ? code : (int?)null;
            string artifact = GetString(evEl, "artifact").Trim();

            return new AgentChatEvidence
            {
                Command = command,
                ExitCode = exitCode,
                Artifact = artifact
            };
        }

        private static IReadOnlyList<string> ReadStringList(JsonElement root, string propertyName)
        {
            if (!root.TryGetProperty(propertyName, out JsonElement el) || el.ValueKind != JsonValueKind.Array)
            {
                return Array.Empty<string>();
            }

            var list = new List<string>();
            foreach (JsonElement item in el.EnumerateArray())
            {
                if (item.ValueKind == JsonValueKind.String)
                {
                    string? value = item.GetString();
                    if (!string.IsNullOrWhiteSpace(value))
                    {
                        list.Add(value.Trim());
                    }
                }
            }

            return list.Count == 0 ? Array.Empty<string>() : list;
        }

        private static string GetString(JsonElement obj, string propertyName)
        {
            if (obj.TryGetProperty(propertyName, out JsonElement el) && el.ValueKind == JsonValueKind.String)
            {
                return el.GetString() ?? string.Empty;
            }

            return string.Empty;
        }

        private static bool TryGetInt32(JsonElement obj, string propertyName, out int value)
        {
            value = 0;
            if (!obj.TryGetProperty(propertyName, out JsonElement el))
            {
                return false;
            }

            if (el.ValueKind == JsonValueKind.Number && el.TryGetInt32(out value))
            {
                return true;
            }

            if (el.ValueKind == JsonValueKind.String &&
                int.TryParse(el.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out value))
            {
                return true;
            }

            return false;
        }

        private static bool TryReadTextShared(string path, out string content)
        {
            content = string.Empty;
            try
            {
                using var stream = new FileStream(
                    path,
                    FileMode.Open,
                    FileAccess.Read,
                    FileShare.ReadWrite | FileShare.Delete);
                using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
                content = reader.ReadToEnd();
                return true;
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException)
            {
                return false;
            }
        }

        private static int CompareEntriesNewestFirst(ParsedEntry a, ParsedEntry b)
        {
            int cmp = b.Message.TimestampUtc.CompareTo(a.Message.TimestampUtc);
            if (cmp != 0)
            {
                return cmp;
            }

            cmp = string.CompareOrdinal(b.Stamp, a.Stamp);
            if (cmp != 0)
            {
                return cmp;
            }

            return string.CompareOrdinal(b.Message.FileName, a.Message.FileName);
        }

        private static IReadOnlyList<string> ToSortedList(HashSet<string> values)
        {
            if (values.Count == 0)
            {
                return Array.Empty<string>();
            }

            var list = new List<string>(values);
            list.Sort(StringComparer.OrdinalIgnoreCase);
            return list;
        }
    }
}
