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
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;

namespace PQShell.Modern.CodeChanges
{
    public sealed class SafetyNetHealthService
    {
        public const string SnapshotRefsRoot = "refs/backup/autosnap";
        public const double AmberThresholdFraction = 0.75;
        public static readonly TimeSpan DefaultCommandTimeout = TimeSpan.FromSeconds(10);

        private readonly string? _portfolioRootOverride;
        private readonly IPortfolioDataService? _dataService;
        private readonly Func<DateTimeOffset> _clock;
        private readonly string _gitExecutable;
        private readonly TimeSpan _commandTimeout;
        private readonly int _maxConcurrency;

        public SafetyNetHealthService(
            string? portfolioRoot = null,
            IPortfolioDataService? dataService = null,
            Func<DateTimeOffset>? clock = null,
            string? gitExecutable = null,
            TimeSpan? commandTimeout = null,
            int maxConcurrency = 4)
        {
            _portfolioRootOverride = string.IsNullOrWhiteSpace(portfolioRoot)
                ? null
                : Path.GetFullPath(portfolioRoot);
            _dataService = dataService;
            _clock = clock ?? (() => DateTimeOffset.UtcNow);
            _gitExecutable = string.IsNullOrWhiteSpace(gitExecutable) ? "git" : gitExecutable.Trim();
            _commandTimeout = commandTimeout.HasValue && commandTimeout.Value > TimeSpan.Zero
                ? commandTimeout.Value
                : DefaultCommandTimeout;
            _maxConcurrency = Math.Clamp(maxConcurrency, 1, 8);
        }

        public string PortfolioRoot => ResolvePortfolioRoot();

        public SafetyNetConfig LoadConfig()
        {
            string root = ResolvePortfolioRoot();
            string configPath = Path.Combine(root, "safety-net.json");
            if (!File.Exists(configPath))
            {
                return new SafetyNetConfig(configPath, string.Empty);
            }

            string raw;
            try
            {
                raw = ReadSharedText(configPath);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return new SafetyNetConfig(
                    configPath,
                    string.Empty,
                    configError: $"Could not read {configPath}: {ex.Message}");
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(raw);
                JsonElement rootEl = doc.RootElement;
                if (rootEl.ValueKind != JsonValueKind.Object)
                {
                    return new SafetyNetConfig(
                        configPath,
                        string.Empty,
                        configError: $"{configPath} is not a JSON object");
                }

                string backupDir = GetStringProperty(rootEl, "backupDir");
                double maxAgeDays = GetDoubleProperty(rootEl, "maxAgeDays", SafetyNetConfig.DefaultMaxAgeDays);
                if (maxAgeDays <= 0 || !double.IsFinite(maxAgeDays))
                {
                    maxAgeDays = SafetyNetConfig.DefaultMaxAgeDays;
                }

                int keepDays = (int)Math.Round(GetDoubleProperty(rootEl, "keepDays", SafetyNetConfig.DefaultKeepDays));
                if (keepDays <= 0)
                {
                    keepDays = SafetyNetConfig.DefaultKeepDays;
                }

                var noBackup = new List<string>();
                if (rootEl.TryGetProperty("noBackup", out JsonElement nbEl) && nbEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement item in nbEl.EnumerateArray())
                    {
                        if (item.ValueKind == JsonValueKind.String)
                        {
                            string? val = item.GetString();
                            if (!string.IsNullOrWhiteSpace(val))
                            {
                                noBackup.Add(val.Trim());
                            }
                        }
                    }
                }

                var forceInclude = new Dictionary<string, IReadOnlyList<string>>(StringComparer.Ordinal);
                if (rootEl.TryGetProperty("forceInclude", out JsonElement fiEl) && fiEl.ValueKind == JsonValueKind.Object)
                {
                    foreach (JsonProperty prop in fiEl.EnumerateObject())
                    {
                        var values = new List<string>();
                        if (prop.Value.ValueKind == JsonValueKind.Array)
                        {
                            foreach (JsonElement item in prop.Value.EnumerateArray())
                            {
                                if (item.ValueKind == JsonValueKind.String)
                                {
                                    string? v = item.GetString();
                                    if (!string.IsNullOrWhiteSpace(v))
                                    {
                                        values.Add(v.Trim());
                                    }
                                }
                            }
                        }
                        else if (prop.Value.ValueKind == JsonValueKind.String)
                        {
                            string? v = prop.Value.GetString();
                            if (!string.IsNullOrWhiteSpace(v))
                            {
                                values.Add(v.Trim());
                            }
                        }

                        forceInclude[prop.Name] = values;
                    }
                }

                var extraRepos = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                if (rootEl.TryGetProperty("extraRepos", out JsonElement exEl) && exEl.ValueKind == JsonValueKind.Object)
                {
                    foreach (JsonProperty prop in exEl.EnumerateObject())
                    {
                        if (prop.Value.ValueKind == JsonValueKind.String)
                        {
                            string? path = prop.Value.GetString();
                            if (!string.IsNullOrWhiteSpace(prop.Name) && !string.IsNullOrWhiteSpace(path))
                            {
                                extraRepos[prop.Name.Trim()] = path.Trim();
                            }
                        }
                    }
                }

                bool backupDirExists = false;
                if (!string.IsNullOrWhiteSpace(backupDir))
                {
                    try
                    {
                        backupDirExists = Directory.Exists(backupDir);
                    }
                    catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException)
                    {
                        backupDirExists = false;
                    }
                }

                return new SafetyNetConfig(
                    configPath,
                    backupDir,
                    maxAgeDays,
                    keepDays,
                    noBackup,
                    forceInclude,
                    extraRepos,
                    configError: null,
                    backupDirExists: backupDirExists);
            }
            catch (JsonException)
            {
                return new SafetyNetConfig(
                    configPath,
                    string.Empty,
                    configError: $"{configPath} is not JSON");
            }
        }

        public IReadOnlyDictionary<string, DateTimeOffset> LoadSeenMap()
        {
            string root = ResolvePortfolioRoot();
            string seenPath = Path.Combine(root, "safety-net-seen.json");
            var map = new Dictionary<string, DateTimeOffset>(StringComparer.OrdinalIgnoreCase);
            if (!File.Exists(seenPath))
            {
                return map;
            }

            try
            {
                string raw = ReadSharedText(seenPath);
                using JsonDocument doc = JsonDocument.Parse(raw);
                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    return map;
                }

                foreach (JsonProperty prop in doc.RootElement.EnumerateObject())
                {
                    if (prop.Value.ValueKind != JsonValueKind.String)
                    {
                        continue;
                    }

                    string? text = prop.Value.GetString();
                    if (TryParseSeenTimestamp(text, out DateTimeOffset parsed))
                    {
                        map[prop.Name] = parsed;
                    }
                }
            }
            catch
            {
                // Return empty map on malformed or unreadable seen file (parity with safety-net.ps1).
                return new Dictionary<string, DateTimeOffset>(StringComparer.OrdinalIgnoreCase);
            }

            return map;
        }

        public async Task<SafetyNetBoardSnapshot> ScanAllAsync(
            IReadOnlyList<PortfolioRepoItem>? registeredRepos = null,
            CancellationToken ct = default)
        {
            DateTimeOffset now = _clock();
            SafetyNetConfig config = LoadConfig();
            if (!string.IsNullOrEmpty(config.ConfigError))
            {
                return new SafetyNetBoardSnapshot(
                    now,
                    config,
                    Array.Empty<SafetyNetRepoHealth>(),
                    config.ConfigError);
            }

            IReadOnlyDictionary<string, DateTimeOffset> seenMap = LoadSeenMap();
            string globalWarning = string.Empty;
            string[]? backupFiles = null;
            bool backupDirReadable = false;

            if (!config.BackupDirConfigured)
            {
                globalWarning = "No backupDir in safety-net.json; whole backups are not checked.";
            }
            else if (!config.BackupDirExists)
            {
                globalWarning = $"Backup folder does not exist: {config.BackupDir}";
            }
            else
            {
                try
                {
                    backupFiles = PqFileEngineBridge.ListFiles(config.BackupDir);
                    backupDirReadable = true;
                }
                catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException)
                {
                    globalWarning = $"Backup folder cannot be read: {config.BackupDir} ({ex.Message})";
                    backupFiles = Array.Empty<string>();
                }
            }

            IReadOnlyList<PortfolioRepoItem> effectiveRegistered = registeredRepos != null
                ? registeredRepos
                : await LoadRegisteredReposAsync(ct).ConfigureAwait(false);

            var targets = new List<(string Key, string Path, bool IsExtra)>();
            var seenKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (PortfolioRepoItem repo in effectiveRegistered)
            {
                if (repo == null || string.IsNullOrWhiteSpace(repo.Key))
                {
                    continue;
                }

                string key = repo.Key.Trim();
                if (seenKeys.Add(key))
                {
                    targets.Add((key, repo.Path ?? string.Empty, false));
                }
            }

            foreach (KeyValuePair<string, string> extra in config.ExtraRepos.OrderBy(kv => kv.Key, StringComparer.OrdinalIgnoreCase))
            {
                if (seenKeys.Add(extra.Key))
                {
                    targets.Add((extra.Key, extra.Value, true));
                }
            }

            using var gate = new SemaphoreSlim(_maxConcurrency, _maxConcurrency);
            Task<SafetyNetRepoHealth>[] tasks = targets.Select(async t =>
            {
                await gate.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    return await InspectRepoCoreAsync(
                        t.Key,
                        t.Path,
                        t.IsExtra,
                        config,
                        seenMap,
                        backupFiles,
                        backupDirReadable,
                        now,
                        ct).ConfigureAwait(false);
                }
                finally
                {
                    gate.Release();
                }
            }).ToArray();

            SafetyNetRepoHealth[] results = await Task.WhenAll(tasks).ConfigureAwait(false);
            return new SafetyNetBoardSnapshot(now, config, results, globalWarning);
        }

        public async Task<SafetyNetRepoHealth> InspectRepoAsync(
            string repoKey,
            string repoPath,
            bool isExtraRepo = false,
            SafetyNetConfig? config = null,
            IReadOnlyDictionary<string, DateTimeOffset>? seenMap = null,
            CancellationToken ct = default)
        {
            DateTimeOffset now = _clock();
            SafetyNetConfig effectiveConfig = config ?? LoadConfig();
            IReadOnlyDictionary<string, DateTimeOffset> effectiveSeen = seenMap ?? LoadSeenMap();

            string[]? backupFiles = null;
            bool backupDirReadable = false;
            if (effectiveConfig.BackupDirConfigured && effectiveConfig.BackupDirExists)
            {
                try
                {
                    backupFiles = PqFileEngineBridge.ListFiles(effectiveConfig.BackupDir);
                    backupDirReadable = true;
                }
                catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException)
                {
                    backupFiles = null;
                    backupDirReadable = false;
                }
            }

            return await InspectRepoCoreAsync(
                repoKey,
                repoPath,
                isExtraRepo,
                effectiveConfig,
                effectiveSeen,
                backupFiles,
                backupDirReadable,
                now,
                ct).ConfigureAwait(false);
        }

        public async Task<(bool Found, string RepoPath, bool IsExtraRepo)> ResolveRepoTargetAsync(
            string repoKey,
            SafetyNetConfig? config = null,
            CancellationToken ct = default)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return (false, string.Empty, false);
            }

            string key = repoKey.Trim();
            IReadOnlyList<PortfolioRepoItem> registered = await LoadRegisteredReposAsync(ct).ConfigureAwait(false);
            PortfolioRepoItem? match = registered.FirstOrDefault(r =>
                r != null && string.Equals(r.Key, key, StringComparison.OrdinalIgnoreCase));
            if (match != null)
            {
                return (true, match.Path ?? string.Empty, false);
            }

            SafetyNetConfig effectiveConfig = config ?? LoadConfig();
            foreach (KeyValuePair<string, string> kv in effectiveConfig.ExtraRepos)
            {
                if (string.Equals(kv.Key, key, StringComparison.OrdinalIgnoreCase))
                {
                    return (true, kv.Value, true);
                }
            }

            return (false, string.Empty, false);
        }

        public static FreshnessSeverity ClassifyFreshness(double? ageDays, double maxAgeDays)
        {
            if (!ageDays.HasValue || !double.IsFinite(ageDays.Value))
            {
                return FreshnessSeverity.Red;
            }

            double effectiveMax = double.IsFinite(maxAgeDays) && maxAgeDays > 0
                ? maxAgeDays
                : SafetyNetConfig.DefaultMaxAgeDays;
            double amberStart = effectiveMax * AmberThresholdFraction;

            if (ageDays.Value > effectiveMax)
            {
                return FreshnessSeverity.Red;
            }

            if (ageDays.Value > amberStart)
            {
                return FreshnessSeverity.Amber;
            }

            return FreshnessSeverity.Fresh;
        }

        public static ParsedBackupState ParseBackupFiles(IEnumerable<string> filePaths, string repoPath)
        {
            if (filePaths == null || string.IsNullOrWhiteSpace(repoPath))
            {
                return ParsedBackupState.Empty;
            }

            string trimmedRepo = repoPath.TrimEnd('\\', '/');
            string leaf = Path.GetFileName(trimmedRepo).Replace('_', '-');
            if (string.IsNullOrEmpty(leaf))
            {
                return ParsedBackupState.Empty;
            }

            // An archive that left files out carries no time in its name since 2026-12-31: <leaf>[-<8 hex>]-incomplete.zip.
            string pattern = "^" + Regex.Escape(leaf) + @"(-[0-9a-f]{8})?-(?:(\d{10})(_incomplete)?|(?<untimed>incomplete))\.zip(\.filedo-partial)?$";
            var rx = new Regex(pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

            DateTimeOffset? wholeTime = null;
            string? wholeFile = null;
            string? wholePath = null;
            DateTimeOffset? partialTime = null;
            string? partialFile = null;

            foreach (string rawPath in filePaths)
            {
                if (string.IsNullOrWhiteSpace(rawPath))
                {
                    continue;
                }

                string fileName = Path.GetFileName(rawPath);
                string normalizedName = Regex.Replace(fileName, @"_(?!incomplete)", "-");
                Match m = rx.Match(normalizedName);
                if (!m.Success)
                {
                    continue;
                }

                if (m.Groups["untimed"].Success)
                {
                    var written = new DateTimeOffset(File.GetLastWriteTime(rawPath));
                    if (!partialTime.HasValue || written > partialTime.Value)
                    {
                        partialTime = written;
                        partialFile = fileName;
                    }

                    continue;
                }

                if (!DateTime.TryParseExact(
                    m.Groups[2].Value,
                    "yyMMddHHmm",
                    CultureInfo.InvariantCulture,
                    DateTimeStyles.None,
                    out DateTime parsedLocal))
                {
                    continue;
                }

                TimeSpan offset = TimeZoneInfo.Local.GetUtcOffset(parsedLocal);
                var stamp = new DateTimeOffset(DateTime.SpecifyKind(parsedLocal, DateTimeKind.Unspecified), offset);
                bool isIncomplete = m.Groups[3].Success || m.Groups[4].Success;

                if (isIncomplete)
                {
                    if (!partialTime.HasValue || stamp > partialTime.Value)
                    {
                        partialTime = stamp;
                        partialFile = fileName;
                    }
                }
                else
                {
                    if (!wholeTime.HasValue || stamp > wholeTime.Value)
                    {
                        wholeTime = stamp;
                        wholeFile = fileName;
                        wholePath = rawPath;
                    }
                }
            }

            bool hasNewerUnfinished = partialTime.HasValue && (!wholeTime.HasValue || partialTime.Value > wholeTime.Value);
            bool hasOlderUnfinished = partialTime.HasValue && wholeTime.HasValue && partialTime.Value <= wholeTime.Value;

            return new ParsedBackupState(
                wholeFile,
                wholePath,
                wholeTime,
                partialFile,
                partialTime,
                hasNewerUnfinished,
                hasOlderUnfinished);
        }

        private async Task<SafetyNetRepoHealth> InspectRepoCoreAsync(
            string repoKey,
            string repoPath,
            bool isExtraRepo,
            SafetyNetConfig config,
            IReadOnlyDictionary<string, DateTimeOffset> seenMap,
            string[]? backupFiles,
            bool backupDirReadable,
            DateTimeOffset now,
            CancellationToken ct)
        {
            string key = (repoKey ?? string.Empty).Trim();
            string path = (repoPath ?? string.Empty).Trim();
            bool noBackup = config.IsNoBackup(key);
            bool backupConfigured = config.BackupDirConfigured && !noBackup;
            var warnings = new List<string>();

            if (string.IsNullOrWhiteSpace(path))
            {
                warnings.Add("Folder path is not configured.");
                return new SafetyNetRepoHealth(
                    key, path, isExtraRepo, false, false, noBackup, backupConfigured,
                    null, null, null, null, null, FreshnessSeverity.Unreadable,
                    null, null, null, null, null, null, false, false, FreshnessSeverity.NotConfigured,
                    FreshnessSeverity.Unreadable, warnings, "Empty repository path.", now);
            }

            bool folderExists;
            try
            {
                folderExists = Directory.Exists(path);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException)
            {
                warnings.Add($"Folder is unreadable: {ex.Message}");
                return new SafetyNetRepoHealth(
                    key, path, isExtraRepo, false, false, noBackup, backupConfigured,
                    null, null, null, null, null, FreshnessSeverity.Unreadable,
                    null, null, null, null, null, null, false, false, FreshnessSeverity.NotConfigured,
                    FreshnessSeverity.Unreadable, warnings, ex.Message, now);
            }

            if (!folderExists)
            {
                warnings.Add("Folder not found.");
                return new SafetyNetRepoHealth(
                    key, path, isExtraRepo, false, false, noBackup, backupConfigured,
                    null, null, null, null, null, FreshnessSeverity.Unreadable,
                    null, null, null, null, null, null, false, false, FreshnessSeverity.NotConfigured,
                    FreshnessSeverity.Unreadable, warnings, "Directory does not exist on disk.", now);
            }

            bool isGitRepo = false;
            try
            {
                string gitEntry = Path.Combine(path, ".git");
                isGitRepo = Directory.Exists(gitEntry) || File.Exists(gitEntry);
            }
            catch
            {
                isGitRepo = false;
            }

            DateTimeOffset? seenCovered = null;
            if (seenMap.TryGetValue(key, out DateTimeOffset foundSeen))
            {
                seenCovered = foundSeen;
            }

            string? newestSnapRef = null;
            DateTimeOffset? newestSnapTime = null;
            DateTimeOffset? effectiveCovered = null;
            TimeSpan? snapshotAge = null;
            FreshnessSeverity snapshotSeverity = FreshnessSeverity.NotConfigured;
            string errorDetail = string.Empty;

            if (isGitRepo)
            {
                (bool ok, string? snapRef, DateTimeOffset? snapTime, string snapErr) =
                    await ReadNewestSnapshotAsync(path, ct).ConfigureAwait(false);
                if (!ok)
                {
                    snapshotSeverity = FreshnessSeverity.Unreadable;
                    errorDetail = snapErr;
                    warnings.Add($"Could not read snapshots: {snapErr}");
                }
                else if (!snapTime.HasValue)
                {
                    snapshotSeverity = FreshnessSeverity.Red;
                    warnings.Add("No automatic snapshot yet.");
                }
                else
                {
                    newestSnapRef = snapRef;
                    newestSnapTime = snapTime;
                    effectiveCovered = snapTime;
                    if (seenCovered.HasValue && seenCovered.Value > effectiveCovered.Value)
                    {
                        effectiveCovered = seenCovered.Value;
                    }

                    TimeSpan age = now - effectiveCovered.Value;
                    snapshotAge = age < TimeSpan.Zero ? TimeSpan.Zero : age;
                    double ageDays = snapshotAge.Value.TotalDays;
                    snapshotSeverity = ClassifyFreshness(ageDays, config.MaxAgeDays);

                    if (snapshotSeverity == FreshnessSeverity.Red)
                    {
                        warnings.Add(FormatOverdueText("Newest snapshot", snapshotAge.Value, effectiveCovered.Value));
                    }
                    else if (snapshotSeverity == FreshnessSeverity.Amber)
                    {
                        warnings.Add(FormatApproachingText("Newest snapshot", snapshotAge.Value, config.MaxAgeDays));
                    }
                }
            }

            string? wholeFile = null;
            string? wholePath = null;
            DateTimeOffset? wholeTime = null;
            TimeSpan? wholeAge = null;
            string? unfinishedFile = null;
            DateTimeOffset? unfinishedTime = null;
            bool hasNewerUnfinished = false;
            bool hasOlderUnfinished = false;
            FreshnessSeverity backupSeverity = FreshnessSeverity.NotConfigured;

            if (!noBackup && config.BackupDirConfigured)
            {
                if (!config.BackupDirExists || !backupDirReadable || backupFiles == null)
                {
                    backupSeverity = FreshnessSeverity.Unreadable;
                    warnings.Add("Backup folder is unavailable or unreadable.");
                }
                else
                {
                    ParsedBackupState b = ParseBackupFiles(backupFiles, path);
                    wholeFile = b.WholeFile;
                    wholePath = b.WholePath;
                    wholeTime = b.WholeTime;
                    unfinishedFile = b.UnfinishedFile;
                    unfinishedTime = b.UnfinishedTime;
                    hasNewerUnfinished = b.HasNewerUnfinished;
                    hasOlderUnfinished = b.HasOlderUnfinished;

                    if (!wholeTime.HasValue)
                    {
                        backupSeverity = FreshnessSeverity.Red;
                        warnings.Add("No whole backup archive found.");
                    }
                    else
                    {
                        TimeSpan age = now - wholeTime.Value;
                        wholeAge = age < TimeSpan.Zero ? TimeSpan.Zero : age;
                        backupSeverity = ClassifyFreshness(wholeAge.Value.TotalDays, config.MaxAgeDays);

                        if (backupSeverity == FreshnessSeverity.Red)
                        {
                            warnings.Add(FormatOverdueText("Newest whole backup", wholeAge.Value, wholeTime.Value));
                        }
                        else if (backupSeverity == FreshnessSeverity.Amber)
                        {
                            warnings.Add(FormatApproachingText("Newest whole backup", wholeAge.Value, config.MaxAgeDays));
                        }
                    }

                    if (hasNewerUnfinished && unfinishedTime.HasValue)
                    {
                        backupSeverity = CombineSeverity(backupSeverity, FreshnessSeverity.Red);
                        string stamp = unfinishedTime.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
                        warnings.Add($"Unfinished backup from {stamp} with no whole backup since.");
                    }
                    else if (hasOlderUnfinished && unfinishedTime.HasValue)
                    {
                        backupSeverity = CombineSeverity(backupSeverity, FreshnessSeverity.Amber);
                        string stamp = unfinishedTime.Value.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
                        warnings.Add($"Older unfinished backup file left from {stamp}.");
                    }
                }
            }

            FreshnessSeverity overall = CombineSeverity(snapshotSeverity, backupSeverity);

            return new SafetyNetRepoHealth(
                key,
                path,
                isExtraRepo,
                isGitRepo,
                folderExists: true,
                noBackup,
                backupConfigured,
                newestSnapRef,
                newestSnapTime,
                seenCovered,
                effectiveCovered,
                snapshotAge,
                snapshotSeverity,
                wholeFile,
                wholePath,
                wholeTime,
                wholeAge,
                unfinishedFile,
                unfinishedTime,
                hasNewerUnfinished,
                hasOlderUnfinished,
                backupSeverity,
                overall,
                warnings,
                errorDetail,
                now);
        }

        private async Task<(bool Ok, string? RefName, DateTimeOffset? Time, string Error)> ReadNewestSnapshotAsync(
            string repoPath,
            CancellationToken ct)
        {
            var psi = new ProcessStartInfo
            {
                FileName = _gitExecutable,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };
            psi.ArgumentList.Add("--no-optional-locks");
            psi.ArgumentList.Add("-C");
            psi.ArgumentList.Add(repoPath);
            psi.ArgumentList.Add("for-each-ref");
            psi.ArgumentList.Add("--sort=-refname");
            psi.ArgumentList.Add("--count=1");
            psi.ArgumentList.Add("--format=%(committerdate:unix) %(tree) %(refname)");
            psi.ArgumentList.Add(SnapshotRefsRoot);

            using var proc = new Process { StartInfo = psi };
            try
            {
                if (!proc.Start())
                {
                    return (false, null, null, "Git process failed to start.");
                }
            }
            catch (Exception ex)
            {
                return (false, null, null, ex.Message);
            }

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(_commandTimeout);

            Task<string> outTask = proc.StandardOutput.ReadToEndAsync(timeoutCts.Token);
            Task<string> errTask = proc.StandardError.ReadToEndAsync(timeoutCts.Token);
            try
            {
                await proc.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                TryKill(proc);
                if (ct.IsCancellationRequested)
                {
                    throw;
                }

                return (false, null, null, $"Git for-each-ref timed out after {_commandTimeout.TotalSeconds:0.#} s.");
            }

            string stdOut = (await outTask.ConfigureAwait(false)).Trim();
            string stdErr = (await errTask.ConfigureAwait(false)).Trim();
            if (proc.ExitCode != 0)
            {
                return (false, null, null, string.IsNullOrEmpty(stdErr) ? $"Git exited {proc.ExitCode}." : stdErr);
            }

            if (string.IsNullOrWhiteSpace(stdOut))
            {
                return (true, null, null, string.Empty);
            }

            string[] parts = stdOut.Split(new[] { ' ' }, 3, StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length < 3 || !long.TryParse(parts[0], NumberStyles.Integer, CultureInfo.InvariantCulture, out long unixSeconds))
            {
                return (false, null, null, "Unexpected snapshot ref output format.");
            }

            DateTimeOffset snapTime = DateTimeOffset.FromUnixTimeSeconds(unixSeconds).ToLocalTime();
            return (true, parts[2].Trim(), snapTime, string.Empty);
        }

        private async Task<IReadOnlyList<PortfolioRepoItem>> LoadRegisteredReposAsync(CancellationToken ct)
        {
            if (_dataService != null)
            {
                return await _dataService.GetRepositoriesAsync(ct).ConfigureAwait(false);
            }

            string root = ResolvePortfolioRoot();
            string reposPath = Path.Combine(root, "repos.json");
            string legacyPath = Path.Combine(root, "registry.json");
            string? path = File.Exists(reposPath) ? reposPath : (File.Exists(legacyPath) ? legacyPath : null);
            if (path == null)
            {
                return Array.Empty<PortfolioRepoItem>();
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(ReadSharedText(path));
                if (doc.RootElement.ValueKind != JsonValueKind.Object ||
                    !doc.RootElement.TryGetProperty("repos", out JsonElement reposEl) ||
                    reposEl.ValueKind != JsonValueKind.Array)
                {
                    return Array.Empty<PortfolioRepoItem>();
                }

                var list = new List<PortfolioRepoItem>();
                foreach (JsonElement el in reposEl.EnumerateArray())
                {
                    if (el.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    string key = GetStringProperty(el, "key");
                    if (string.IsNullOrWhiteSpace(key))
                    {
                        continue;
                    }

                    bool enabled = el.TryGetProperty("enabled", out JsonElement enEl) && enEl.ValueKind == JsonValueKind.True;
                    list.Add(new PortfolioRepoItem
                    {
                        Key = key.Trim(),
                        Path = GetStringProperty(el, "path"),
                        Enabled = enabled
                    });
                }

                return list;
            }
            catch
            {
                return Array.Empty<PortfolioRepoItem>();
            }
        }

        private string ResolvePortfolioRoot()
        {
            if (!string.IsNullOrEmpty(_portfolioRootOverride))
            {
                return _portfolioRootOverride;
            }

            if (_dataService != null && !string.IsNullOrWhiteSpace(_dataService.PortfolioRoot))
            {
                return Path.GetFullPath(_dataService.PortfolioRoot);
            }

            string? envRoot = Environment.GetEnvironmentVariable("SZA_PORTFOLIO_ROOT");
            if (!string.IsNullOrWhiteSpace(envRoot))
            {
                return Path.GetFullPath(envRoot);
            }

            string userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            return Path.Combine(userProfile, ".sza", "portfolio");
        }

        private static FreshnessSeverity CombineSeverity(FreshnessSeverity a, FreshnessSeverity b)
        {
            return SeverityRank(a) >= SeverityRank(b) ? a : b;
        }

        private static int SeverityRank(FreshnessSeverity severity)
        {
            return severity switch
            {
                FreshnessSeverity.Red => 4,
                FreshnessSeverity.Unreadable => 3,
                FreshnessSeverity.Amber => 2,
                FreshnessSeverity.Fresh => 1,
                _ => 0
            };
        }

        private static string FormatOverdueText(string label, TimeSpan age, DateTimeOffset timestamp)
        {
            return string.Format(
                CultureInfo.InvariantCulture,
                "{0} is overdue ({1:0.0} days old, {2:yyyy-MM-dd HH:mm}).",
                label,
                age.TotalDays,
                timestamp.ToLocalTime());
        }

        private static string FormatApproachingText(string label, TimeSpan age, double maxAgeDays)
        {
            return string.Format(
                CultureInfo.InvariantCulture,
                "{0} is approaching limit ({1:0.0} of {2:0.#} days).",
                label,
                age.TotalDays,
                maxAgeDays);
        }

        private static bool TryParseSeenTimestamp(string? text, out DateTimeOffset parsed)
        {
            parsed = default;
            if (string.IsNullOrWhiteSpace(text))
            {
                return false;
            }

            return DateTimeOffset.TryParse(
                text.Trim(),
                CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeLocal,
                out parsed);
        }

        private static string ReadSharedText(string path)
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            return reader.ReadToEnd();
        }

        private static string GetStringProperty(JsonElement obj, string name)
        {
            if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(name, out JsonElement el))
            {
                return string.Empty;
            }

            return el.ValueKind == JsonValueKind.String ? (el.GetString() ?? string.Empty) : string.Empty;
        }

        private static double GetDoubleProperty(JsonElement obj, string name, double defaultValue)
        {
            if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(name, out JsonElement el))
            {
                return defaultValue;
            }

            if (el.ValueKind == JsonValueKind.Number && el.TryGetDouble(out double value))
            {
                return value;
            }

            return defaultValue;
        }

        private static void TryKill(Process proc)
        {
            try
            {
                if (!proc.HasExited)
                {
                    proc.Kill(entireProcessTree: true);
                }
            }
            catch
            {
                // Best effort process cleanup on timeout.
            }
        }

        public readonly struct ParsedBackupState
        {
            public static readonly ParsedBackupState Empty = new ParsedBackupState(null, null, null, null, null, false, false);

            public readonly string? WholeFile;
            public readonly string? WholePath;
            public readonly DateTimeOffset? WholeTime;
            public readonly string? UnfinishedFile;
            public readonly DateTimeOffset? UnfinishedTime;
            public readonly bool HasNewerUnfinished;
            public readonly bool HasOlderUnfinished;

            public ParsedBackupState(
                string? wholeFile,
                string? wholePath,
                DateTimeOffset? wholeTime,
                string? unfinishedFile,
                DateTimeOffset? unfinishedTime,
                bool hasNewerUnfinished,
                bool hasOlderUnfinished)
            {
                WholeFile = wholeFile;
                WholePath = wholePath;
                WholeTime = wholeTime;
                UnfinishedFile = unfinishedFile;
                UnfinishedTime = unfinishedTime;
                HasNewerUnfinished = hasNewerUnfinished;
                HasOlderUnfinished = hasOlderUnfinished;
            }
        }
    }
}
