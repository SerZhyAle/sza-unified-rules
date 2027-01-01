#nullable enable
// CANONR-1083 (child 1/5 of CANONR-0938): passive, read-only, non-locking readers aligned with
// tools/harness/releases/_lib.ps1, tools/harness/portfolio/lib/releases.ps1,
// tools/harness/spec_catalog/_release-prep.ps1, and tools/harness/portfolio/lib/delivery.ps1.
// Zero WPF, zero network/sockets, zero process launches, zero file writes.
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Releases
{
    /// <summary>Minimal registered repository entry used when scanning release ledgers directly.</summary>
    public sealed class ReleaseRepoDescriptor
    {
        public string Key { get; init; } = string.Empty;
        public string Path { get; init; } = string.Empty;
        public long Rank { get; init; } = 100;
    }

    public sealed class ReleaseLedgerAndPrepReader
    {
        public const int SupportedSchemaMajor = 1;
        public const string DefaultReleasesRelativeDir = "docs/releases";
        public const string DefaultSpecsRelativeDir = "PLAN";
        public const string DefaultJournalFileName = "spec-catalog.jsonl";
        public const string DefaultReleaseQueueFileName = "RELEASE_QUEUE.md";
        public const string DefaultReleasePrepFileName = "release-prep.json";
        public const string DefaultDeliveryRootFallback = @"C:\GD\tc\SZA\_APP";

        private static readonly HashSet<string> KnownChannelKinds = new HashSet<string>(
            new[] { "github", "winget", "msstore", "play", "chrome", "edge", "vscode", "url", "manual" },
            StringComparer.Ordinal);

        private static readonly HashSet<string> InFlightStates = new HashSet<string>(
            new[] { "pending", "submitted", "blocked", "rejected" },
            StringComparer.Ordinal);

        private static readonly HashSet<string> SupersedingStates = new HashSet<string>(
            new[] { "pending", "submitted", "live" },
            StringComparer.Ordinal);

        private static readonly string[] InFlightPriority = { "rejected", "blocked", "submitted", "pending" };
        private static readonly string[] RequiredHistoryFields = { "at", "key", "package", "version", "state", "source" };

        private static readonly HashSet<string> PrepEligibleStatuses = new HashSet<string>(
            new[] { "Draft", "Approved", "Tactical", "In Progress", "Partial", "Broken", "BlockByOtherTask" },
            StringComparer.Ordinal);

        private static readonly HashSet<string> ReleaseReadyStatuses = new HashSet<string>(
            new[] { "Implemented", "Verified", "BlockNeedUserTest" },
            StringComparer.Ordinal);

        private static readonly HashSet<string> ClosedStatuses = new HashSet<string>(
            new[] { "Implemented", "Verified", "BlockNeedUserTest", "Archived" },
            StringComparer.Ordinal);

        private static readonly HashSet<string> BlockingStatuses = new HashSet<string>(
            new[] { "Broken", "BlockExternal", "BlockQuestions", "BlockByOtherTask" },
            StringComparer.Ordinal);

        private static readonly Regex IdPattern = new Regex(
            @"^[a-z0-9][a-z0-9-]*$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex SchemaPattern = new Regex(
            @"^(\d+)(\.\d+)?$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex LegacyPlayNotePattern = new Regex(
            @"^(?:channel shows .*?; )?Play status(?: [^\s,]+)?(?:, versionCodes \S+)?$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex CurrentReleaseMarkerPattern = new Regex(
            @"current-next-release\s*:\s*(\d+)",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex SectionHeadingPattern = new Regex(
            @"^##\s",
            RegexOptions.Multiline | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex StageHeaderPattern = new Regex(
            @"^\*\*Stage:\*\*[ \t]*([^\r\n]+?)[ \t]*\r?$",
            RegexOptions.Multiline | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex YamlFrontmatterPattern = new Regex(
            @"^---\s*\r?\n(.*?)\r?\n---\s*(?:\r?\n|$)",
            RegexOptions.Singleline | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex YamlStagePattern = new Regex(
            @"^\s*stage\s*:\s*([^\r\n#]+?)\s*$",
            RegexOptions.Multiline | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex NumericPackageHeadingPattern = new Regex(
            @"^(\d+)\s*$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex TicketRowIdPattern = new Regex(
            @"^([A-Z][A-Z0-9]*-\d+|S\d{4})(?:_|\s|$)",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex Sha256SidecarPattern = new Regex(
            @"^([0-9a-fA-F]{64})(?:\s+\*?(.+))?$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        /// <summary>Reads all registered repositories directly from disk without spawning any subprocess.</summary>
        public ReleaseCenterSnapshot ReadFromPortfolio(
            string portfolioRoot,
            string? deliveryRoot = null,
            int overdueThreshold = ReleaseCenterSnapshot.DefaultOverdueThreshold,
            ReleaseMatrixSortMode sortMode = ReleaseMatrixSortMode.Rank,
            DateTimeOffset? nowUtc = null)
        {
            int threshold = ReleaseCenterSnapshot.ClampOverdueThreshold(overdueThreshold);
            DateTimeOffset capturedAt = nowUtc ?? DateTimeOffset.UtcNow;
            var warnings = new List<string>();
            DateTimeOffset? lastDailyWatch = ReadLastDailyWatchAt(portfolioRoot, warnings);

            if (string.IsNullOrWhiteSpace(portfolioRoot))
            {
                warnings.Add("portfolio root is empty");
                return new ReleaseCenterSnapshot
                {
                    CapturedAtUtc = capturedAt,
                    Probed = false,
                    OverdueThreshold = threshold,
                    LastDailyWatchAt = lastDailyWatch,
                    Repos = Array.Empty<ReleaseProjectMatrixRow>(),
                    Warnings = warnings.ToArray(),
                };
            }

            List<ReleaseRepoDescriptor> repos = ReadPortfolioRepos(portfolioRoot, warnings);
            var rows = new List<ReleaseProjectMatrixRow>(repos.Count);
            foreach (ReleaseRepoDescriptor repo in repos)
            {
                rows.Add(ReadRepoDirect(repo, deliveryRoot, threshold, capturedAt));
            }

            var unsorted = new ReleaseCenterSnapshot
            {
                CapturedAtUtc = capturedAt,
                Probed = false,
                OverdueThreshold = threshold,
                LastDailyWatchAt = lastDailyWatch,
                Repos = rows.ToArray(),
                Warnings = warnings.ToArray(),
            };

            return new ReleaseCenterSnapshot
            {
                CapturedAtUtc = unsorted.CapturedAtUtc,
                Probed = unsorted.Probed,
                OverdueThreshold = unsorted.OverdueThreshold,
                LastDailyWatchAt = unsorted.LastDailyWatchAt,
                Repos = unsorted.SortRepos(sortMode),
                Warnings = unsorted.Warnings,
            };
        }

        /// <summary>Parses pq releases -Json output and enriches rows with prep, backlog, and delivery metadata when repo paths exist.</summary>
        public ReleaseCenterSnapshot ParsePqReleasesJson(
            string? pqReleasesJson,
            string? portfolioRoot = null,
            string? deliveryRoot = null,
            int overdueThreshold = ReleaseCenterSnapshot.DefaultOverdueThreshold,
            bool probed = false,
            ReleaseMatrixSortMode sortMode = ReleaseMatrixSortMode.Rank,
            DateTimeOffset? nowUtc = null)
        {
            int threshold = ReleaseCenterSnapshot.ClampOverdueThreshold(overdueThreshold);
            DateTimeOffset capturedAt = nowUtc ?? DateTimeOffset.UtcNow;
            var warnings = new List<string>();
            DateTimeOffset? lastDailyWatch = !string.IsNullOrWhiteSpace(portfolioRoot)
                ? ReadLastDailyWatchAt(portfolioRoot, warnings)
                : null;

            if (string.IsNullOrWhiteSpace(pqReleasesJson))
            {
                warnings.Add("pq releases -Json returned empty output");
                return new ReleaseCenterSnapshot
                {
                    CapturedAtUtc = capturedAt,
                    Probed = probed,
                    OverdueThreshold = threshold,
                    LastDailyWatchAt = lastDailyWatch,
                    Repos = Array.Empty<ReleaseProjectMatrixRow>(),
                    Warnings = warnings.ToArray(),
                };
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(pqReleasesJson);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object ||
                    !ReleaseCenterFileIo.TryGetProperty(root, "repos", out JsonElement reposEl) ||
                    reposEl.ValueKind != JsonValueKind.Array)
                {
                    warnings.Add("pq releases -Json gave no 'repos' array");
                    return new ReleaseCenterSnapshot
                    {
                        CapturedAtUtc = capturedAt,
                        Probed = probed,
                        OverdueThreshold = threshold,
                        LastDailyWatchAt = lastDailyWatch,
                        Repos = Array.Empty<ReleaseProjectMatrixRow>(),
                        Warnings = warnings.ToArray(),
                    };
                }

                var rows = new List<ReleaseProjectMatrixRow>();
                foreach (JsonElement el in reposEl.EnumerateArray())
                {
                    if (el.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    rows.Add(ParsePqReleaseRepoElement(el, deliveryRoot, threshold));
                }

                var unsorted = new ReleaseCenterSnapshot
                {
                    CapturedAtUtc = capturedAt,
                    Probed = probed,
                    OverdueThreshold = threshold,
                    LastDailyWatchAt = lastDailyWatch,
                    Repos = rows.ToArray(),
                    Warnings = warnings.ToArray(),
                };

                return new ReleaseCenterSnapshot
                {
                    CapturedAtUtc = unsorted.CapturedAtUtc,
                    Probed = unsorted.Probed,
                    OverdueThreshold = unsorted.OverdueThreshold,
                    LastDailyWatchAt = unsorted.LastDailyWatchAt,
                    Repos = unsorted.SortRepos(sortMode),
                    Warnings = unsorted.Warnings,
                };
            }
            catch (JsonException ex)
            {
                warnings.Add($"pq releases -Json gave unreadable JSON ({ex.Message})");
                return new ReleaseCenterSnapshot
                {
                    CapturedAtUtc = capturedAt,
                    Probed = probed,
                    OverdueThreshold = threshold,
                    LastDailyWatchAt = lastDailyWatch,
                    Repos = Array.Empty<ReleaseProjectMatrixRow>(),
                    Warnings = warnings.ToArray(),
                };
            }
        }

        /// <summary>Reads one repository's release ledger, release-prep checklist, backlog count, and last delivery summary.</summary>
        public ReleaseProjectMatrixRow ReadRepoDirect(
            ReleaseRepoDescriptor repo,
            string? deliveryRoot = null,
            int overdueThreshold = ReleaseCenterSnapshot.DefaultOverdueThreshold,
            DateTimeOffset? nowUtc = null)
        {
            int threshold = ReleaseCenterSnapshot.ClampOverdueThreshold(overdueThreshold);
            string key = repo?.Key ?? string.Empty;
            string repoPath = repo?.Path ?? string.Empty;
            long rank = repo?.Rank ?? 100;
            _ = nowUtc;

            var rowWarnings = new List<string>();
            RepoProfilePaths paths = ResolveRepoPaths(repoPath, rowWarnings);
            string relDir = ReleaseCenterFileIo.ToRepoRelativePath(repoPath, paths.ReleasesDir);

            ReleaseDeliverySummary delivery = ReadDeliverySummary(key, deliveryRoot);
            if (string.IsNullOrWhiteSpace(repoPath) || !Directory.Exists(repoPath))
            {
                string err = "the repository path does not exist";
                return new ReleaseProjectMatrixRow
                {
                    Key = key,
                    Path = repoPath,
                    Rank = rank,
                    Dir = relDir,
                    HasLedger = false,
                    ErrorText = err,
                    Warnings = rowWarnings.ToArray(),
                    ClosedWithoutBuildCount = null,
                    ClosedWithoutBuildReason = $"release ledger not read: {err}",
                    IsBacklogOverdue = false,
                    ChannelsByColumn = ReleaseProjectMatrixRow.CreateEmptyColumnMap(),
                    PrepChecklist = new ReleasePrepChecklist
                    {
                        Exists = false,
                        Valid = true,
                        Open = false,
                        Warning = string.Empty,
                    },
                    LastDelivery = delivery,
                };
            }

            string currentRelease = ReadCurrentReleaseNumber(repoPath, paths.ReleaseQueuePath);
            ReleasePrepChecklist prep = ReadPrepChecklist(repoPath, paths.SpecsDir, paths.JournalPath);
            if (!string.IsNullOrEmpty(prep.Warning))
            {
                rowWarnings.Add(prep.Warning);
            }

            if (!Directory.Exists(paths.ReleasesDir))
            {
                return new ReleaseProjectMatrixRow
                {
                    Key = key,
                    Path = repoPath,
                    Rank = rank,
                    Dir = relDir,
                    HasLedger = false,
                    ErrorText = string.Empty,
                    CurrentRelease = currentRelease,
                    Warnings = rowWarnings.ToArray(),
                    ClosedWithoutBuildCount = null,
                    ClosedWithoutBuildReason = "no release ledger",
                    IsBacklogOverdue = false,
                    ChannelsByColumn = ReleaseProjectMatrixRow.CreateEmptyColumnMap(),
                    PrepChecklist = prep,
                    LastDelivery = delivery,
                };
            }

            string ledgerError = string.Empty;
            var builds = new List<ParsedBuildRecord>();
            var channelEntries = new List<ReleaseChannelEntry>();
            var unpublished = new List<string>();
            string lastBuildText = string.Empty;
            string lastBuildAt = string.Empty;
            string lastBuildKind = string.Empty;
            string buildsTip = string.Empty;

            try
            {
                ParsedChannels channels = ReadChannelsFile(paths.ReleasesDir, rowWarnings);
                builds = ReadBuildsFiles(paths.ReleasesDir, rowWarnings);
                ParsedHistory history = ReadHistoryFile(paths.ReleasesDir, rowWarnings);

                var allChannels = new List<DeclaredChannel>(channels.Channels);
                var knownPairs = new HashSet<string>(StringComparer.Ordinal);
                foreach (DeclaredChannel dc in channels.Channels)
                {
                    knownPairs.Add(MakeChannelPairKey(dc.Key, dc.Package));
                }

                foreach (ParsedHistoryEvent ev in history.Events)
                {
                    string pair = MakeChannelPairKey(ev.Key, ev.Package);
                    if (knownPairs.Add(pair))
                    {
                        allChannels.Add(new DeclaredChannel
                        {
                            Key = ev.Key,
                            Channel = "manual",
                            Kind = "manual",
                            Package = ev.Package,
                            Title = "not declared in channels.json",
                        });
                    }
                }

                var foldedStates = new List<FoldedChannelState>(allChannels.Count);
                foreach (DeclaredChannel dc in allChannels)
                {
                    FoldedChannelState state = FoldChannelState(dc, history.Events);
                    foldedStates.Add(state);
                    channelEntries.Add(ToChannelEntry(state, repoPath));
                }

                unpublished = ComputeUnpublishedBuilds(builds, foldedStates);
                ApplyBuildSummary(builds, out lastBuildText, out lastBuildAt, out lastBuildKind, out buildsTip);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is JsonException || ex is InvalidDataException)
            {
                ledgerError = ex.Message;
            }

            int? closedCount;
            string closedReason;
            if (!string.IsNullOrEmpty(ledgerError))
            {
                closedCount = null;
                closedReason = $"release ledger not read: {ledgerError}";
            }
            else
            {
                ComputeClosedSinceBuild(
                    builds.Select(b => b.BuiltAt).ToArray(),
                    paths.JournalPath,
                    out closedCount,
                    out closedReason);
            }

            bool isOverdue = closedCount.HasValue && closedCount.Value >= threshold;

            return new ReleaseProjectMatrixRow
            {
                Key = key,
                Path = repoPath,
                Rank = rank,
                Dir = relDir,
                HasLedger = true,
                ErrorText = ledgerError,
                CurrentRelease = currentRelease,
                LastBuild = lastBuildText,
                LastBuildAt = lastBuildAt,
                LastBuildKind = lastBuildKind,
                BuildsTip = buildsTip,
                UnpublishedBuilds = unpublished.ToArray(),
                Warnings = rowWarnings.ToArray(),
                ClosedWithoutBuildCount = closedCount,
                ClosedWithoutBuildReason = closedReason,
                IsBacklogOverdue = isOverdue,
                ChannelsByColumn = GroupChannelsByColumn(channelEntries),
                PrepChecklist = prep,
                LastDelivery = delivery,
            };
        }

        /// <summary>Reads release-prep.json, RELEASE_QUEUE.md, and spec-catalog.jsonl without throwing on corrupt inputs.</summary>
        public ReleasePrepChecklist ReadPrepChecklist(
            string repoPath,
            string? specsDirOverride = null,
            string? journalPathOverride = null)
        {
            if (string.IsNullOrWhiteSpace(repoPath))
            {
                return new ReleasePrepChecklist
                {
                    Exists = false,
                    Valid = true,
                    Open = false,
                };
            }

            string specsDir = !string.IsNullOrWhiteSpace(specsDirOverride)
                ? specsDirOverride
                : Path.Combine(repoPath, DefaultSpecsRelativeDir);
            string journalPath = !string.IsNullOrWhiteSpace(journalPathOverride)
                ? journalPathOverride
                : Path.Combine(specsDir, DefaultJournalFileName);
            string queuePath = Path.Combine(specsDir, DefaultReleaseQueueFileName);
            string statePath = Path.Combine(specsDir, DefaultReleasePrepFileName);

            bool exists = false;
            bool valid = true;
            bool open = false;
            string phase = string.Empty;
            string note = string.Empty;
            string openedAt = string.Empty;
            string updatedAt = string.Empty;
            string warning = string.Empty;
            var docsAllowed = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            if (File.Exists(statePath))
            {
                exists = true;
                if (!ReleaseCenterFileIo.TryReadAllTextShared(statePath, out string raw, out string ioErr))
                {
                    valid = false;
                    warning = $"release-prep state unreadable ({statePath}): {ioErr} - treating as ordinary work";
                }
                else if (string.IsNullOrWhiteSpace(raw))
                {
                    valid = false;
                    warning = $"release-prep state unreadable ({statePath}): file is empty - treating as ordinary work";
                }
                else
                {
                    try
                    {
                        using JsonDocument doc = JsonDocument.Parse(raw);
                        JsonElement root = doc.RootElement;
                        if (root.ValueKind != JsonValueKind.Object)
                        {
                            valid = false;
                            warning = $"release-prep state unreadable ({statePath}): root value is not a JSON object - treating as ordinary work";
                        }
                        else if (!ReleaseCenterFileIo.TryGetProperty(root, "open", out JsonElement openEl) ||
                                 (openEl.ValueKind != JsonValueKind.True && openEl.ValueKind != JsonValueKind.False))
                        {
                            valid = false;
                            warning = $"release-prep state unreadable ({statePath}): 'open' must be a boolean - treating as ordinary work";
                        }
                        else
                        {
                            bool parsedOpen = openEl.GetBoolean();
                            string parsedPhase = ReleaseCenterFileIo.GetString(root, "phase").Trim().ToLowerInvariant();
                            if (parsedOpen && (string.IsNullOrEmpty(parsedPhase) ||
                                !ReleasePrepChecklist.ValidPhases.Contains(parsedPhase, StringComparer.Ordinal)))
                            {
                                valid = false;
                                warning = $"release-prep state unreadable ({statePath}): unknown or missing phase '{parsedPhase}' while open (expected: {string.Join(", ", ReleasePrepChecklist.ValidPhases)}) - treating as ordinary work";
                            }
                            else
                            {
                                open = parsedOpen;
                                phase = open ? parsedPhase : string.Empty;
                                note = ReleaseCenterFileIo.GetString(root, "note");
                                openedAt = ReleaseCenterFileIo.GetString(root, "openedAt");
                                updatedAt = ReleaseCenterFileIo.GetString(root, "updatedAt");
                                if (ReleaseCenterFileIo.TryGetProperty(root, "docsAllowed", out JsonElement allowedEl) &&
                                    allowedEl.ValueKind == JsonValueKind.Array)
                                {
                                    foreach (JsonElement item in allowedEl.EnumerateArray())
                                    {
                                        if (item.ValueKind == JsonValueKind.String)
                                        {
                                            string id = item.GetString() ?? string.Empty;
                                            if (!string.IsNullOrWhiteSpace(id))
                                            {
                                                docsAllowed.Add(id.Trim());
                                            }
                                        }
                                        else if (item.ValueKind == JsonValueKind.Object)
                                        {
                                            string id = ReleaseCenterFileIo.GetString(item, "id").Trim();
                                            if (!string.IsNullOrEmpty(id))
                                            {
                                                docsAllowed.Add(id);
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    catch (JsonException ex)
                    {
                        valid = false;
                        warning = $"release-prep state unreadable ({statePath}): invalid JSON ({ex.Message}) - treating as ordinary work";
                    }
                }
            }

            bool freezeActive = open && ReleasePrepChecklist.FreezePhases.Contains(phase);
            string currentReleaseText = ReadCurrentReleaseNumber(repoPath, queuePath);
            int? currentReleaseNum = int.TryParse(currentReleaseText, NumberStyles.Integer, CultureInfo.InvariantCulture, out int parsedRel)
                ? parsedRel
                : (int?)null;
            HashSet<string> queueInCurrentRelease = ReadQueueIdsAtOrBelow(queuePath, currentReleaseNum);

            var heldReleasePrepIds = new List<string>();
            var heldAfterReleaseIds = new List<string>();
            var openBlockers = new List<ReleasePrepBlockerItem>();
            int releaseReadyCount = 0;

            if (File.Exists(journalPath) && TryReadLedger(journalPath, out string journalRaw))
            {
                foreach (string line in journalRaw.TrimStart('\uFEFF').Split('\n'))
                {
                    if (string.IsNullOrWhiteSpace(line))
                    {
                        continue;
                    }

                    try
                    {
                        using JsonDocument rowDoc = JsonDocument.Parse(line);
                        JsonElement rec = rowDoc.RootElement;
                        if (rec.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string id = ReleaseCenterFileIo.GetString(rec, "id").Trim();
                        string status = ReleaseCenterFileIo.GetString(rec, "status").Trim();
                        string title = ReleaseCenterFileIo.GetString(rec, "title").Trim();
                        if (string.IsNullOrEmpty(title))
                        {
                            title = ReleaseCenterFileIo.GetString(rec, "name").Trim();
                        }

                        bool hasPackage = !string.IsNullOrWhiteSpace(ReleaseCenterFileIo.GetString(rec, "package"));
                        bool hasShipments = ReleaseCenterFileIo.TryGetProperty(rec, "shipments", out JsonElement shipEl) &&
                            shipEl.ValueKind == JsonValueKind.Array &&
                            shipEl.GetArrayLength() > 0;

                        if (ReleaseReadyStatuses.Contains(status) && (hasPackage || !hasShipments))
                        {
                            releaseReadyCount++;
                        }

                        bool needsStage = PrepEligibleStatuses.Contains(status) ||
                            (!ClosedStatuses.Contains(status) && BlockingStatuses.Contains(status)) ||
                            (!ClosedStatuses.Contains(status) && queueInCurrentRelease.Contains(id));

                        string stage = string.Empty;
                        if (needsStage)
                        {
                            stage = ResolveTicketStage(rec, repoPath);
                        }

                        if (PrepEligibleStatuses.Contains(status))
                        {
                            if (string.Equals(stage, "release-prep", StringComparison.Ordinal) && !open)
                            {
                                heldReleasePrepIds.Add(id);
                            }
                            else if (string.Equals(stage, "release-prep-docs", StringComparison.Ordinal) &&
                                     !freezeActive &&
                                     !docsAllowed.Contains(id))
                            {
                                heldReleasePrepIds.Add(id);
                            }
                            else if (string.Equals(stage, "after-release", StringComparison.Ordinal) && freezeActive)
                            {
                                heldAfterReleaseIds.Add(id);
                            }
                        }

                        if (!ClosedStatuses.Contains(status) && !string.IsNullOrEmpty(id))
                        {
                            bool isPrepStage = string.Equals(stage, "release-prep", StringComparison.Ordinal) ||
                                string.Equals(stage, "release-prep-docs", StringComparison.Ordinal);
                            bool isAfterRelease = string.Equals(stage, "after-release", StringComparison.Ordinal);
                            bool isBlocker = isPrepStage ||
                                (BlockingStatuses.Contains(status) && !isAfterRelease) ||
                                (queueInCurrentRelease.Contains(id) && !isAfterRelease);

                            if (isBlocker)
                            {
                                openBlockers.Add(new ReleasePrepBlockerItem
                                {
                                    Id = id,
                                    Status = status,
                                    Title = title,
                                    Stage = stage,
                                });
                            }
                        }
                    }
                    catch (JsonException)
                    {
                        // Skip malformed catalog row without crashing the checklist reader.
                    }
                }
            }

            return new ReleasePrepChecklist
            {
                Exists = exists,
                Valid = valid,
                Open = open,
                Phase = phase,
                FreezeActive = freezeActive,
                Note = note,
                OpenedAt = openedAt,
                UpdatedAt = updatedAt,
                Warning = warning,
                HeldReleasePrepCount = heldReleasePrepIds.Count,
                HeldAfterReleaseCount = heldAfterReleaseIds.Count,
                HeldReleasePrepIds = heldReleasePrepIds.ToArray(),
                HeldAfterReleaseIds = heldAfterReleaseIds.ToArray(),
                OpenPreReleaseBlockers = openBlockers.ToArray(),
                ReleaseReadyTicketCount = releaseReadyCount,
            };
        }

        /// <summary>Reads the active numeric current-next-release marker from RELEASE_QUEUE.md.</summary>
        public string ReadCurrentReleaseNumber(string repoPath, string? releaseQueuePathOverride = null)
        {
            string queuePath = !string.IsNullOrWhiteSpace(releaseQueuePathOverride)
                ? releaseQueuePathOverride
                : (string.IsNullOrWhiteSpace(repoPath)
                    ? string.Empty
                    : Path.Combine(repoPath, DefaultSpecsRelativeDir, DefaultReleaseQueueFileName));

            if (string.IsNullOrWhiteSpace(queuePath) || !File.Exists(queuePath))
            {
                return string.Empty;
            }

            if (!ReleaseCenterFileIo.TryReadAllTextShared(queuePath, out string text, out _))
            {
                return string.Empty;
            }

            foreach (string line in text.Split(new[] { "\r\n", "\n" }, StringSplitOptions.RemoveEmptyEntries))
            {
                Match match = CurrentReleaseMarkerPattern.Match(line);
                if (match.Success)
                {
                    return match.Groups[1].Value;
                }
            }

            return string.Empty;
        }

        /// <summary>Reads last delivery metadata from SZA_DELIVERY_ROOT/&lt;key&gt;/LATEST and *.sha256 sidecars without creating any folder.</summary>
        public ReleaseDeliverySummary ReadDeliverySummary(string repoKey, string? deliveryRoot = null)
        {
            if (string.IsNullOrWhiteSpace(repoKey) || !IsSafeSingleSegment(repoKey))
            {
                return new ReleaseDeliverySummary
                {
                    Available = false,
                    ErrorText = "invalid project key for delivery lookup",
                };
            }

            string root = ResolveDeliveryRoot(deliveryRoot);
            if (!Directory.Exists(root))
            {
                return new ReleaseDeliverySummary
                {
                    Available = false,
                    ErrorText = $"delivery root unavailable ({root})",
                };
            }

            string keyDir = Path.Combine(root, repoKey);
            string latestPath = Path.Combine(keyDir, "LATEST");
            if (!Directory.Exists(keyDir) || !File.Exists(latestPath))
            {
                return new ReleaseDeliverySummary
                {
                    Available = false,
                    LatestPointerPath = latestPath,
                    ErrorText = "no delivery recorded",
                };
            }

            if (!ReleaseCenterFileIo.TryReadAllTextShared(latestPath, out string latestRaw, out string readErr))
            {
                return new ReleaseDeliverySummary
                {
                    Available = false,
                    LatestPointerPath = latestPath,
                    ErrorText = $"delivery pointer unreadable ({readErr})",
                };
            }

            string version = latestRaw.Trim();
            if (string.IsNullOrEmpty(version) || !IsSafeSingleSegment(version))
            {
                return new ReleaseDeliverySummary
                {
                    Available = false,
                    LatestPointerPath = latestPath,
                    ErrorText = "LATEST pointer is empty or invalid",
                };
            }

            string versionDir = Path.Combine(keyDir, version);
            if (!Directory.Exists(versionDir))
            {
                return new ReleaseDeliverySummary
                {
                    Available = false,
                    Version = version,
                    DeliveryDir = versionDir,
                    LatestPointerPath = latestPath,
                    ErrorText = $"delivered version folder missing ({version})",
                };
            }

            var shaByArtifact = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            var artifactNames = new List<string>();
            DateTimeOffset? latestTime = ReleaseCenterFileIo.TryGetLastWriteTimeUtc(latestPath);

            try
            {
                foreach (string filePath in PqFileEngineBridge.ListFiles(versionDir))
                {
                    string fileName = Path.GetFileName(filePath);
                    DateTimeOffset? fileTime = ReleaseCenterFileIo.TryGetLastWriteTimeUtc(filePath);
                    if (fileTime.HasValue && (!latestTime.HasValue || fileTime.Value > latestTime.Value))
                    {
                        latestTime = fileTime;
                    }

                    if (fileName.EndsWith(".sha256", StringComparison.OrdinalIgnoreCase))
                    {
                        if (ReleaseCenterFileIo.TryReadAllTextShared(filePath, out string sidecarText, out _))
                        {
                            string firstLine = sidecarText
                                .Split(new[] { "\r\n", "\n" }, StringSplitOptions.RemoveEmptyEntries)
                                .FirstOrDefault() ?? string.Empty;
                            Match m = Sha256SidecarPattern.Match(firstLine.Trim());
                            if (m.Success)
                            {
                                string hash = m.Groups[1].Value.ToLowerInvariant();
                                string artifact = m.Groups[2].Success && !string.IsNullOrWhiteSpace(m.Groups[2].Value)
                                    ? Path.GetFileName(m.Groups[2].Value.Trim())
                                    : fileName.Substring(0, fileName.Length - ".sha256".Length);
                                if (!string.IsNullOrEmpty(artifact))
                                {
                                    shaByArtifact[artifact] = hash;
                                }
                            }
                        }
                        continue;
                    }

                    if (fileName.EndsWith(".tmp", StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }

                    artifactNames.Add(fileName);
                }
            }
            catch (IOException ex)
            {
                return new ReleaseDeliverySummary
                {
                    Available = false,
                    Version = version,
                    DeliveryDir = versionDir,
                    LatestPointerPath = latestPath,
                    ErrorText = $"delivery folder unreadable ({ex.Message})",
                };
            }
            catch (UnauthorizedAccessException ex)
            {
                return new ReleaseDeliverySummary
                {
                    Available = false,
                    Version = version,
                    DeliveryDir = versionDir,
                    LatestPointerPath = latestPath,
                    ErrorText = $"delivery folder unreadable ({ex.Message})",
                };
            }

            artifactNames.Sort(StringComparer.OrdinalIgnoreCase);

            return new ReleaseDeliverySummary
            {
                Available = true,
                Version = version,
                DeliveredAt = latestTime,
                ArtifactNames = artifactNames.ToArray(),
                Sha256ByArtifact = shaByArtifact,
                DeliveryDir = versionDir,
                LatestPointerPath = latestPath,
                ErrorText = string.Empty,
            };
        }

        /// <summary>Reads the timestamp of the last scheduled Daily Watch run without throwing on missing or corrupt files.</summary>
        public DateTimeOffset? ReadLastDailyWatchAt(string portfolioRoot, IList<string>? warnings = null)
        {
            if (string.IsNullOrWhiteSpace(portfolioRoot))
            {
                return null;
            }

            string path = Path.Combine(portfolioRoot, "daily-watch-run.json");
            if (!File.Exists(path))
            {
                return null;
            }

            if (!ReleaseCenterFileIo.TryReadAllTextShared(path, out string raw, out string readErr))
            {
                warnings?.Add($"daily-watch-run.json unreadable ({readErr})");
                return null;
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(raw);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    warnings?.Add("daily-watch-run.json root is not a JSON object");
                    return null;
                }

                foreach (string field in new[] { "finishedAt", "startedAt", "checkedAt" })
                {
                    string text = ReleaseCenterFileIo.GetString(root, field);
                    if (ReleaseCenterFileIo.TryParseTimestamp(text, out DateTimeOffset parsed))
                    {
                        return parsed;
                    }
                }

                warnings?.Add("daily-watch-run.json contains no readable timestamp");
                return null;
            }
            catch (JsonException ex)
            {
                warnings?.Add($"daily-watch-run.json does not parse ({ex.Message})");
                return null;
            }
        }

        private ReleaseProjectMatrixRow ParsePqReleaseRepoElement(
            JsonElement el,
            string? deliveryRoot,
            int threshold)
        {
            string key = ReleaseCenterFileIo.GetString(el, "key");
            string repoPath = ReleaseCenterFileIo.GetString(el, "path");
            long rank = ReleaseCenterFileIo.GetLong(el, "rank", 100);
            string dir = ReleaseCenterFileIo.GetString(el, "dir");
            bool hasLedger = ReleaseCenterFileIo.GetBool(el, "hasLedger", false);
            string errorText = ReleaseCenterFileIo.GetString(el, "error");

            var rowWarnings = new List<string>();
            if (ReleaseCenterFileIo.TryGetProperty(el, "warnings", out JsonElement warnEl) &&
                warnEl.ValueKind == JsonValueKind.Array)
            {
                foreach (JsonElement w in warnEl.EnumerateArray())
                {
                    if (w.ValueKind == JsonValueKind.String)
                    {
                        string text = w.GetString() ?? string.Empty;
                        if (!string.IsNullOrEmpty(text))
                        {
                            rowWarnings.Add(text);
                        }
                    }
                }
            }

            var buildInstants = new List<string>();
            var tipBuilder = new StringBuilder();
            if (ReleaseCenterFileIo.TryGetProperty(el, "builds", out JsonElement buildsEl) &&
                buildsEl.ValueKind == JsonValueKind.Array)
            {
                foreach (JsonElement b in buildsEl.EnumerateArray())
                {
                    if (b.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    string builtAt = ReleaseCenterFileIo.GetString(b, "builtAt");
                    if (!string.IsNullOrWhiteSpace(builtAt))
                    {
                        buildInstants.Add(builtAt);
                    }

                    if (tipBuilder.Length > 0)
                    {
                        tipBuilder.AppendLine();
                    }
                    tipBuilder.Append(
                        $"{ReleaseCenterFileIo.GetString(b, "package")}/{ReleaseCenterFileIo.GetString(b, "flavor")} " +
                        $"{ReleaseCenterFileIo.GetString(b, "kind")} {ReleaseCenterFileIo.GetString(b, "version")}  " +
                        $"{builtAt.Replace("T", " ")}");
                }
            }

            string lastBuild = string.Empty;
            string lastBuildAt = string.Empty;
            string lastBuildKind = string.Empty;
            if (ReleaseCenterFileIo.TryGetProperty(el, "lastBuild", out JsonElement lbEl) &&
                lbEl.ValueKind == JsonValueKind.Object)
            {
                string ver = ReleaseCenterFileIo.GetString(lbEl, "version");
                lastBuildKind = ReleaseCenterFileIo.GetString(lbEl, "kind");
                lastBuild = $"{ver} {lastBuildKind}".Trim();
                string rawBuiltAt = ReleaseCenterFileIo.GetString(lbEl, "builtAt");
                lastBuildAt = ReleaseCenterFileIo.FormatDay(rawBuiltAt);
                if (!string.IsNullOrWhiteSpace(rawBuiltAt) && !buildInstants.Contains(rawBuiltAt))
                {
                    buildInstants.Add(rawBuiltAt);
                }
            }

            var unpublished = new List<string>();
            if (ReleaseCenterFileIo.TryGetProperty(el, "unpublished", out JsonElement unpubEl) &&
                unpubEl.ValueKind == JsonValueKind.Array)
            {
                foreach (JsonElement u in unpubEl.EnumerateArray())
                {
                    if (u.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    unpublished.Add(
                        $"{ReleaseCenterFileIo.GetString(u, "package")}/{ReleaseCenterFileIo.GetString(u, "flavor")} " +
                        $"{ReleaseCenterFileIo.GetString(u, "version")} built " +
                        $"{ReleaseCenterFileIo.FormatDay(ReleaseCenterFileIo.GetString(u, "builtAt"))}");
                }
            }

            var channelEntries = new List<ReleaseChannelEntry>();
            if (ReleaseCenterFileIo.TryGetProperty(el, "channels", out JsonElement channelsEl) &&
                channelsEl.ValueKind == JsonValueKind.Array)
            {
                foreach (JsonElement c in channelsEl.EnumerateArray())
                {
                    if (c.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    channelEntries.Add(ParsePqChannelElement(c, repoPath));
                }
            }

            bool repoExists = !string.IsNullOrWhiteSpace(repoPath) && Directory.Exists(repoPath);
            RepoProfilePaths paths = repoExists
                ? ResolveRepoPaths(repoPath, rowWarnings)
                : new RepoProfilePaths();
            string currentRelease = repoExists ? ReadCurrentReleaseNumber(repoPath, paths.ReleaseQueuePath) : string.Empty;
            ReleasePrepChecklist prep = repoExists
                ? ReadPrepChecklist(repoPath, paths.SpecsDir, paths.JournalPath)
                : new ReleasePrepChecklist { Exists = false, Valid = true, Open = false };
            if (!string.IsNullOrEmpty(prep.Warning))
            {
                rowWarnings.Add(prep.Warning);
            }

            int? closedCount;
            string closedReason;
            if (!string.IsNullOrEmpty(errorText))
            {
                closedCount = null;
                closedReason = $"release ledger not read: {errorText}";
            }
            else if (!hasLedger)
            {
                closedCount = null;
                closedReason = "no release ledger";
            }
            else if (!repoExists)
            {
                closedCount = null;
                closedReason = "ticket ledger not read";
            }
            else
            {
                ComputeClosedSinceBuild(buildInstants.ToArray(), paths.JournalPath, out closedCount, out closedReason);
            }

            ReleaseDeliverySummary delivery = ReadDeliverySummary(key, deliveryRoot);

            return new ReleaseProjectMatrixRow
            {
                Key = key,
                Path = repoPath,
                Rank = rank,
                Dir = dir,
                HasLedger = hasLedger,
                ErrorText = errorText,
                CurrentRelease = currentRelease,
                LastBuild = lastBuild,
                LastBuildAt = lastBuildAt,
                LastBuildKind = lastBuildKind,
                BuildsTip = tipBuilder.ToString(),
                UnpublishedBuilds = unpublished.ToArray(),
                Warnings = rowWarnings.ToArray(),
                ClosedWithoutBuildCount = closedCount,
                ClosedWithoutBuildReason = closedReason,
                IsBacklogOverdue = closedCount.HasValue && closedCount.Value >= threshold,
                ChannelsByColumn = GroupChannelsByColumn(channelEntries),
                PrepChecklist = prep,
                LastDelivery = delivery,
            };
        }

        private static ReleaseChannelEntry ParsePqChannelElement(JsonElement c, string repoPath)
        {
            string chKey = ReleaseCenterFileIo.GetString(c, "key");
            string channel = ReleaseCenterFileIo.GetString(c, "channel");
            string kind = ReleaseCenterFileIo.GetString(c, "kind");
            if (string.IsNullOrWhiteSpace(kind))
            {
                kind = KnownChannelKinds.Contains(channel) ? channel : "manual";
            }

            string pkg = ReleaseCenterFileIo.GetString(c, "package");
            string title = ReleaseCenterFileIo.GetString(c, "title");
            string rawStatus = ReleaseCenterFileIo.GetString(c, "status");
            if (string.IsNullOrWhiteSpace(rawStatus))
            {
                rawStatus = "none";
            }

            string liveVer = string.Empty;
            string liveAt = string.Empty;
            if (ReleaseCenterFileIo.TryGetProperty(c, "live", out JsonElement liveEl) &&
                liveEl.ValueKind == JsonValueKind.Object)
            {
                liveVer = ReleaseCenterFileIo.GetString(liveEl, "version");
                liveAt = ReleaseCenterFileIo.GetString(liveEl, "at");
            }

            IReadOnlyList<ReleaseVersionEvent> inFlight = ParseVersionEventArray(c, "inFlight");
            IReadOnlyList<ReleaseVersionEvent> superseded = ParseVersionEventArray(c, "superseded");
            int legacyApi = ReleaseCenterFileIo.GetInt(c, "legacyApi", 0);
            bool isPlay = string.Equals(kind, "play", StringComparison.OrdinalIgnoreCase);

            return new ReleaseChannelEntry
            {
                Key = chKey,
                Channel = channel,
                Kind = kind,
                Package = pkg,
                Title = title,
                State = MapChannelState(rawStatus, superseded.Count),
                RawStatus = rawStatus,
                LiveVersion = liveVer,
                LiveAt = liveAt,
                InFlight = inFlight,
                Superseded = superseded,
                LegacyApiCount = legacyApi,
                RequiresOwnerConfirm = isPlay,
                PlayManualConfirmCommand = isPlay ? BuildPlayManualConfirmCommand(repoPath, chKey, inFlight) : string.Empty,
            };
        }

        private static IReadOnlyList<ReleaseVersionEvent> ParseVersionEventArray(JsonElement parent, string name)
        {
            if (!ReleaseCenterFileIo.TryGetProperty(parent, name, out JsonElement arr) ||
                arr.ValueKind != JsonValueKind.Array)
            {
                return Array.Empty<ReleaseVersionEvent>();
            }

            var list = new List<ReleaseVersionEvent>();
            foreach (JsonElement item in arr.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object)
                {
                    continue;
                }

                list.Add(new ReleaseVersionEvent
                {
                    Version = ReleaseCenterFileIo.GetString(item, "version"),
                    State = ReleaseCenterFileIo.GetString(item, "state"),
                    At = ReleaseCenterFileIo.GetString(item, "at"),
                    Source = ReleaseCenterFileIo.GetString(item, "source"),
                    Ref = ReleaseCenterFileIo.GetString(item, "ref"),
                    Url = ReleaseCenterFileIo.GetString(item, "url"),
                    Note = ReleaseCenterFileIo.GetString(item, "note"),
                    Track = ReleaseCenterFileIo.GetString(item, "track"),
                });
            }

            return list.Count == 0 ? Array.Empty<ReleaseVersionEvent>() : list.ToArray();
        }

        private static List<ReleaseRepoDescriptor> ReadPortfolioRepos(string portfolioRoot, List<string> warnings)
        {
            string reposPath = Path.Combine(portfolioRoot, "repos.json");
            if (!File.Exists(reposPath))
            {
                warnings.Add($"repos.json missing in {portfolioRoot}");
                return new List<ReleaseRepoDescriptor>();
            }

            if (!ReleaseCenterFileIo.TryReadAllTextShared(reposPath, out string raw, out string readErr))
            {
                warnings.Add($"repos.json unreadable ({readErr})");
                return new List<ReleaseRepoDescriptor>();
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(raw);
                if (doc.RootElement.ValueKind != JsonValueKind.Object ||
                    !ReleaseCenterFileIo.TryGetProperty(doc.RootElement, "repos", out JsonElement reposEl) ||
                    reposEl.ValueKind != JsonValueKind.Array)
                {
                    warnings.Add("repos.json gave no 'repos' array");
                    return new List<ReleaseRepoDescriptor>();
                }

                var list = new List<(ReleaseRepoDescriptor Desc, int Index)>();
                int idx = 0;
                foreach (JsonElement item in reposEl.EnumerateArray())
                {
                    if (item.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    string key = ReleaseCenterFileIo.GetString(item, "key");
                    if (string.IsNullOrWhiteSpace(key))
                    {
                        continue;
                    }

                    list.Add((new ReleaseRepoDescriptor
                    {
                        Key = key,
                        Path = ReleaseCenterFileIo.GetString(item, "path"),
                        Rank = ReleaseCenterFileIo.GetLong(item, "rank", 100),
                    }, idx++));
                }

                return list
                    .OrderBy(x => x.Desc.Rank)
                    .ThenBy(x => x.Index)
                    .Select(x => x.Desc)
                    .ToList();
            }
            catch (JsonException ex)
            {
                warnings.Add($"repos.json does not parse ({ex.Message})");
                return new List<ReleaseRepoDescriptor>();
            }
        }

        /// <summary>Resolves the repository's configured releases directory (paths.releasesDir or default docs/releases).</summary>
        internal static string ResolveReleasesDir(string? repoPath)
        {
            string root = (repoPath ?? string.Empty).Trim();
            if (root.Length == 0)
            {
                return string.Empty;
            }

            return ResolveRepoPaths(root, new List<string>()).ReleasesDir;
        }

        private static RepoProfilePaths ResolveRepoPaths(string repoPath, List<string> warnings)
        {
            string releasesRel = DefaultReleasesRelativeDir;
            string specsRel = DefaultSpecsRelativeDir;
            string journalRel = string.Empty;
            string queueRel = string.Empty;

            if (!string.IsNullOrWhiteSpace(repoPath))
            {
                string profilePath = Path.Combine(repoPath, ".sza-profile.json");
                if (File.Exists(profilePath))
                {
                    if (!ReleaseCenterFileIo.TryReadAllTextShared(profilePath, out string raw, out string ioErr))
                    {
                        warnings.Add($".sza-profile.json unreadable ({ioErr}); using defaults");
                    }
                    else
                    {
                        try
                        {
                            using JsonDocument doc = JsonDocument.Parse(raw);
                            if (doc.RootElement.ValueKind == JsonValueKind.Object &&
                                ReleaseCenterFileIo.TryGetProperty(doc.RootElement, "paths", out JsonElement pathsEl) &&
                                pathsEl.ValueKind == JsonValueKind.Object)
                            {
                                string r = ReleaseCenterFileIo.GetString(pathsEl, "releasesDir");
                                if (!string.IsNullOrWhiteSpace(r))
                                {
                                    releasesRel = r;
                                }

                                string s = ReleaseCenterFileIo.GetString(pathsEl, "specsDir");
                                if (!string.IsNullOrWhiteSpace(s))
                                {
                                    specsRel = s;
                                }

                                string j = ReleaseCenterFileIo.GetString(pathsEl, "journal");
                                if (!string.IsNullOrWhiteSpace(j))
                                {
                                    journalRel = j;
                                }

                                string q = ReleaseCenterFileIo.GetString(pathsEl, "releaseQueue");
                                if (!string.IsNullOrWhiteSpace(q))
                                {
                                    queueRel = q;
                                }
                            }
                        }
                        catch (JsonException ex)
                        {
                            warnings.Add($".sza-profile.json does not parse ({ex.Message}); using defaults");
                        }
                    }
                }
            }

            string baseRoot = string.IsNullOrWhiteSpace(repoPath) ? string.Empty : repoPath;
            string specsDir = ResolveRepoOrAbsolute(baseRoot, specsRel);
            return new RepoProfilePaths
            {
                ReleasesDir = ResolveRepoOrAbsolute(baseRoot, releasesRel),
                SpecsDir = specsDir,
                JournalPath = string.IsNullOrWhiteSpace(journalRel)
                    ? (string.IsNullOrWhiteSpace(specsDir) ? string.Empty : Path.Combine(specsDir, DefaultJournalFileName))
                    : ResolveRepoOrAbsolute(baseRoot, journalRel),
                ReleaseQueuePath = string.IsNullOrWhiteSpace(queueRel)
                    ? (string.IsNullOrWhiteSpace(specsDir) ? string.Empty : Path.Combine(specsDir, DefaultReleaseQueueFileName))
                    : ResolveRepoOrAbsolute(baseRoot, queueRel),
            };
        }

        private static string ResolveRepoOrAbsolute(string repoRoot, string pathValue)
        {
            if (string.IsNullOrWhiteSpace(pathValue))
            {
                return string.Empty;
            }

            string normalized = pathValue.Replace('/', Path.DirectorySeparatorChar);
            if (Path.IsPathRooted(normalized))
            {
                return Path.GetFullPath(normalized);
            }

            if (string.IsNullOrWhiteSpace(repoRoot))
            {
                return normalized;
            }

            return Path.GetFullPath(Path.Combine(repoRoot, normalized));
        }

        private static void AssertSupportedSchema(JsonElement obj, string fileName)
        {
            string schema = ReleaseCenterFileIo.GetString(obj, "schema");
            if (string.IsNullOrWhiteSpace(schema))
            {
                return;
            }

            Match m = SchemaPattern.Match(schema.Trim());
            if (!m.Success)
            {
                throw new InvalidDataException($"release-ledger: {fileName} carries schema '{schema}', which is not a version");
            }

            int major = int.Parse(m.Groups[1].Value, CultureInfo.InvariantCulture);
            if (major > SupportedSchemaMajor)
            {
                throw new InvalidDataException($"release-ledger: {fileName} carries schema '{schema}'; this reader knows schema {SupportedSchemaMajor}.x");
            }
        }

        private static ParsedChannels ReadChannelsFile(string ledgerDir, List<string> warnings)
        {
            var result = new ParsedChannels();
            string path = Path.Combine(ledgerDir, "channels.json");
            if (!File.Exists(path))
            {
                return result;
            }

            string raw = ReleaseCenterFileIo.ReadAllTextShared(path);
            JsonDocument doc;
            try
            {
                doc = JsonDocument.Parse(raw);
            }
            catch (JsonException ex)
            {
                warnings.Add($"channels.json does not parse: {ex.Message}");
                return result;
            }

            using (doc)
            {
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    warnings.Add("channels.json does not parse: root value is not a JSON object");
                    return result;
                }

                AssertSupportedSchema(root, "channels.json");

                var packageIds = new List<string>();
                if (ReleaseCenterFileIo.TryGetProperty(root, "packages", out JsonElement pkgsEl) &&
                    pkgsEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement p in pkgsEl.EnumerateArray())
                    {
                        if (p.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string id = ReleaseCenterFileIo.GetString(p, "id");
                        if (!IdPattern.IsMatch(id))
                        {
                            warnings.Add($"package id '{id}' does not match {IdPattern}");
                            continue;
                        }

                        if (packageIds.Contains(id, StringComparer.Ordinal))
                        {
                            warnings.Add($"package id '{id}' is declared twice");
                            continue;
                        }

                        packageIds.Add(id);
                    }
                }

                var channelKeys = new HashSet<string>(StringComparer.Ordinal);
                if (ReleaseCenterFileIo.TryGetProperty(root, "channels", out JsonElement chEl) &&
                    chEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement c in chEl.EnumerateArray())
                    {
                        if (c.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        string key = ReleaseCenterFileIo.GetString(c, "key");
                        string channel = ReleaseCenterFileIo.GetString(c, "channel");
                        string pkg = ReleaseCenterFileIo.GetString(c, "package");

                        if (!IdPattern.IsMatch(key))
                        {
                            warnings.Add($"channel key '{key}' does not match {IdPattern}");
                            continue;
                        }

                        if (channelKeys.Contains(key))
                        {
                            warnings.Add($"channel key '{key}' is declared twice");
                            continue;
                        }

                        if (string.IsNullOrWhiteSpace(channel))
                        {
                            warnings.Add($"channel '{key}' names no channel kind");
                            continue;
                        }

                        if (string.IsNullOrWhiteSpace(pkg))
                        {
                            if (packageIds.Count != 1)
                            {
                                warnings.Add($"channel '{key}' names no package and the file declares {packageIds.Count}");
                                continue;
                            }
                            pkg = packageIds[0];
                        }
                        else if (!packageIds.Contains(pkg, StringComparer.Ordinal))
                        {
                            warnings.Add($"channel '{key}' names package '{pkg}', which the file does not declare");
                            continue;
                        }

                        channelKeys.Add(key);
                        string kind = KnownChannelKinds.Contains(channel) ? channel : "manual";
                        result.Channels.Add(new DeclaredChannel
                        {
                            Key = key,
                            Channel = channel,
                            Kind = kind,
                            Package = pkg,
                            Title = ReleaseCenterFileIo.GetString(c, "title"),
                        });
                    }
                }
            }

            return result;
        }

        private static List<ParsedBuildRecord> ReadBuildsFiles(string ledgerDir, List<string> warnings)
        {
            var list = new List<ParsedBuildRecord>();
            string buildsJsonPath = Path.Combine(ledgerDir, "builds.json");
            if (File.Exists(buildsJsonPath))
            {
                string raw = ReleaseCenterFileIo.ReadAllTextShared(buildsJsonPath);
                using JsonDocument doc = JsonDocument.Parse(raw);
                JsonElement root = doc.RootElement;
                if (root.ValueKind == JsonValueKind.Object)
                {
                    AssertSupportedSchema(root, "builds.json");
                    if (ReleaseCenterFileIo.TryGetProperty(root, "builds", out JsonElement arr) &&
                        arr.ValueKind == JsonValueKind.Array)
                    {
                        AppendBuildsFromArray(arr, list);
                    }
                }
                else if (root.ValueKind == JsonValueKind.Array)
                {
                    AppendBuildsFromArray(root, list);
                }
                return list;
            }

            string buildsJsonlPath = Path.Combine(ledgerDir, "builds.jsonl");
            if (!File.Exists(buildsJsonlPath))
            {
                return list;
            }

            string jsonlRaw = ReleaseCenterFileIo.ReadAllTextShared(buildsJsonlPath);
            string trimmed = jsonlRaw.TrimStart('\uFEFF').Trim();
            if (trimmed.StartsWith("{", StringComparison.Ordinal) || trimmed.StartsWith("[", StringComparison.Ordinal))
            {
                try
                {
                    using JsonDocument wholeDoc = JsonDocument.Parse(trimmed);
                    if (wholeDoc.RootElement.ValueKind == JsonValueKind.Object &&
                        ReleaseCenterFileIo.TryGetProperty(wholeDoc.RootElement, "builds", out JsonElement arr) &&
                        arr.ValueKind == JsonValueKind.Array)
                    {
                        AssertSupportedSchema(wholeDoc.RootElement, "builds.jsonl");
                        AppendBuildsFromArray(arr, list);
                        return list;
                    }
                    if (wholeDoc.RootElement.ValueKind == JsonValueKind.Array)
                    {
                        AppendBuildsFromArray(wholeDoc.RootElement, list);
                        return list;
                    }
                }
                catch (JsonException)
                {
                    // Fall through to line-by-line JSONL parsing.
                }
            }

            int lineNo = 0;
            foreach (string line in jsonlRaw.TrimStart('\uFEFF').Split('\n'))
            {
                lineNo++;
                if (string.IsNullOrWhiteSpace(line))
                {
                    continue;
                }

                try
                {
                    using JsonDocument lineDoc = JsonDocument.Parse(line);
                    if (lineDoc.RootElement.ValueKind == JsonValueKind.Object)
                    {
                        list.Add(ParseBuildObject(lineDoc.RootElement));
                    }
                    else
                    {
                        warnings.Add($"builds.jsonl line {lineNo}: does not parse");
                    }
                }
                catch (JsonException)
                {
                    warnings.Add($"builds.jsonl line {lineNo}: does not parse");
                }
            }

            return list;
        }

        private static void AppendBuildsFromArray(JsonElement arr, List<ParsedBuildRecord> target)
        {
            foreach (JsonElement item in arr.EnumerateArray())
            {
                if (item.ValueKind == JsonValueKind.Object)
                {
                    target.Add(ParseBuildObject(item));
                }
            }
        }

        private static ParsedBuildRecord ParseBuildObject(JsonElement el)
        {
            return new ParsedBuildRecord
            {
                Package = ReleaseCenterFileIo.GetString(el, "package"),
                Flavor = ReleaseCenterFileIo.GetString(el, "flavor"),
                Kind = ReleaseCenterFileIo.GetString(el, "kind"),
                Version = ReleaseCenterFileIo.GetString(el, "version"),
                BuiltAt = ReleaseCenterFileIo.GetString(el, "builtAt"),
            };
        }

        private static ParsedHistory ReadHistoryFile(string ledgerDir, List<string> warnings)
        {
            var result = new ParsedHistory();
            string path = Path.Combine(ledgerDir, "history.jsonl");
            if (!File.Exists(path))
            {
                return result;
            }

            string raw = ReleaseCenterFileIo.ReadAllTextShared(path);
            int lineNo = 0;
            foreach (string line in raw.TrimStart('\uFEFF').Split('\n'))
            {
                lineNo++;
                if (string.IsNullOrWhiteSpace(line))
                {
                    continue;
                }

                JsonDocument lineDoc;
                try
                {
                    lineDoc = JsonDocument.Parse(line);
                }
                catch (JsonException)
                {
                    warnings.Add($"history.jsonl line {lineNo}: does not parse");
                    continue;
                }

                using (lineDoc)
                {
                    JsonElement ev = lineDoc.RootElement;
                    if (ev.ValueKind != JsonValueKind.Object)
                    {
                        warnings.Add($"history.jsonl line {lineNo}: does not parse");
                        continue;
                    }

                    var missing = new List<string>();
                    foreach (string field in RequiredHistoryFields)
                    {
                        if (string.IsNullOrWhiteSpace(ReleaseCenterFileIo.GetString(ev, field)))
                        {
                            missing.Add(field);
                        }
                    }

                    if (missing.Count > 0)
                    {
                        warnings.Add($"history.jsonl line {lineNo}: lacks {string.Join(", ", missing)}");
                        continue;
                    }

                    string atText = ReleaseCenterFileIo.GetString(ev, "at");
                    if (!ReleaseCenterFileIo.TryParseTimestamp(atText, out DateTimeOffset parsedAt))
                    {
                        warnings.Add($"history.jsonl line {lineNo}: 'at' is not a date: {atText}");
                        continue;
                    }

                    result.Events.Add(new ParsedHistoryEvent
                    {
                        Line = lineNo,
                        AtUtcTicks = parsedAt.UtcTicks,
                        At = atText,
                        Key = ReleaseCenterFileIo.GetString(ev, "key"),
                        Package = ReleaseCenterFileIo.GetString(ev, "package"),
                        Version = ReleaseCenterFileIo.GetString(ev, "version"),
                        State = ReleaseCenterFileIo.GetString(ev, "state"),
                        Source = ReleaseCenterFileIo.GetString(ev, "source"),
                        Ref = ReleaseCenterFileIo.GetString(ev, "ref"),
                        Url = ReleaseCenterFileIo.GetString(ev, "url"),
                        Note = ReleaseCenterFileIo.GetString(ev, "note"),
                        Track = ReleaseCenterFileIo.GetString(ev, "track"),
                    });
                }
            }

            return result;
        }

        private static bool IsLegacyPlayApiEvent(ParsedHistoryEvent ev, string kind)
        {
            if (!string.Equals(kind, "play", StringComparison.Ordinal))
            {
                return false;
            }

            if (!string.Equals(ev.Source, "probe", StringComparison.Ordinal) &&
                !string.Equals(ev.Source, "import", StringComparison.Ordinal))
            {
                return false;
            }

            return LegacyPlayNotePattern.IsMatch(ev.Note);
        }

        private static bool IsNewerEvent(ParsedHistoryEvent? a, ParsedHistoryEvent? b)
        {
            if (b == null)
            {
                return true;
            }
            if (a == null)
            {
                return false;
            }
            if (a.AtUtcTicks != b.AtUtcTicks)
            {
                return a.AtUtcTicks > b.AtUtcTicks;
            }
            return a.Line > b.Line;
        }

        private static FoldedChannelState FoldChannelState(DeclaredChannel channel, List<ParsedHistoryEvent> allEvents)
        {
            var own = allEvents
                .Where(e => string.Equals(e.Key, channel.Key, StringComparison.Ordinal) &&
                            string.Equals(e.Package, channel.Package, StringComparison.Ordinal))
                .ToList();

            var mine = own
                .Where(e => !IsLegacyPlayApiEvent(e, channel.Kind))
                .OrderBy(e => e.AtUtcTicks)
                .ThenBy(e => e.Line)
                .ToList();

            int legacyApiCount = own.Count - mine.Count;
            var byVersion = new Dictionary<string, ParsedHistoryEvent>(StringComparer.Ordinal);
            foreach (ParsedHistoryEvent ev in mine)
            {
                byVersion[ev.Version] = ev;
            }

            ParsedHistoryEvent? live = null;
            ParsedHistoryEvent? top = null;
            foreach (ParsedHistoryEvent ev in byVersion.Values)
            {
                if (string.Equals(ev.State, "live", StringComparison.Ordinal) && IsNewerEvent(ev, live))
                {
                    live = ev;
                }
                if (SupersedingStates.Contains(ev.State) && IsNewerEvent(ev, top))
                {
                    top = ev;
                }
            }

            var flightAll = byVersion.Values
                .Where(ev => InFlightStates.Contains(ev.State) && IsNewerEvent(ev, live))
                .OrderByDescending(ev => ev.AtUtcTicks)
                .ThenByDescending(ev => ev.Line)
                .ToList();

            var inFlight = flightAll.Where(ev => !IsNewerEvent(top, ev)).ToList();
            var superseded = flightAll.Where(ev => IsNewerEvent(top, ev)).ToList();
            ParsedHistoryEvent? last = mine.Count > 0 ? mine[mine.Count - 1] : null;

            string status = "none";
            if (inFlight.Count > 0)
            {
                var flightStates = new HashSet<string>(inFlight.Select(x => x.State), StringComparer.Ordinal);
                foreach (string s in InFlightPriority)
                {
                    if (flightStates.Contains(s))
                    {
                        status = s;
                        break;
                    }
                }
            }
            else if (live != null)
            {
                status = "live";
            }
            else if (last != null)
            {
                status = last.State;
            }

            return new FoldedChannelState
            {
                Channel = channel,
                Status = status,
                Live = live,
                InFlight = inFlight,
                Superseded = superseded,
                LegacyApiCount = legacyApiCount,
            };
        }

        private static ReleaseChannelEntry ToChannelEntry(FoldedChannelState folded, string repoPath)
        {
            IReadOnlyList<ReleaseVersionEvent> inFlight = folded.InFlight.Count == 0
                ? Array.Empty<ReleaseVersionEvent>()
                : folded.InFlight.Select(ToVersionEvent).ToArray();
            IReadOnlyList<ReleaseVersionEvent> superseded = folded.Superseded.Count == 0
                ? Array.Empty<ReleaseVersionEvent>()
                : folded.Superseded.Select(ToVersionEvent).ToArray();
            bool isPlay = string.Equals(folded.Channel.Kind, "play", StringComparison.OrdinalIgnoreCase);

            return new ReleaseChannelEntry
            {
                Key = folded.Channel.Key,
                Channel = folded.Channel.Channel,
                Kind = folded.Channel.Kind,
                Package = folded.Channel.Package,
                Title = folded.Channel.Title,
                State = MapChannelState(folded.Status, superseded.Count),
                RawStatus = folded.Status,
                LiveVersion = folded.Live?.Version ?? string.Empty,
                LiveAt = folded.Live?.At ?? string.Empty,
                InFlight = inFlight,
                Superseded = superseded,
                LegacyApiCount = folded.LegacyApiCount,
                RequiresOwnerConfirm = isPlay,
                PlayManualConfirmCommand = isPlay ? BuildPlayManualConfirmCommand(repoPath, folded.Channel.Key, inFlight) : string.Empty,
            };
        }

        private static ReleaseVersionEvent ToVersionEvent(ParsedHistoryEvent ev)
        {
            return new ReleaseVersionEvent
            {
                Version = ev.Version,
                State = ev.State,
                At = ev.At,
                Source = ev.Source,
                Ref = ev.Ref,
                Url = ev.Url,
                Note = ev.Note,
                Track = ev.Track,
            };
        }

        private static ReleaseChannelState MapChannelState(string rawStatus, int supersededCount)
        {
            string normalized = (rawStatus ?? string.Empty).Trim().ToLowerInvariant();
            return normalized switch
            {
                "live" => ReleaseChannelState.Live,
                "pending" or "submitted" => ReleaseChannelState.InReview,
                "blocked" or "rejected" => ReleaseChannelState.Blocked,
                "withdrawn" or "n/a" => ReleaseChannelState.Withdrawn,
                "unverified" => ReleaseChannelState.Unverified,
                "error" or "failed" => ReleaseChannelState.Error,
                "superseded" => ReleaseChannelState.Superseded,
                "none" => supersededCount > 0 ? ReleaseChannelState.Superseded : ReleaseChannelState.None,
                _ => ReleaseChannelState.None,
            };
        }

        private static string BuildPlayManualConfirmCommand(
            string repoPath,
            string channelKey,
            IReadOnlyList<ReleaseVersionEvent> inFlight)
        {
            string version = inFlight.Count > 0 && !string.IsNullOrWhiteSpace(inFlight[0].Version)
                ? inFlight[0].Version
                : "<version>";
            return $"pwsh -NoProfile -File \"tools/harness/releases/release-ledger.ps1\" confirm -RepoRoot \"{repoPath}\" -Key {channelKey} -Version {version} -State live";
        }

        private static List<string> ComputeUnpublishedBuilds(
            List<ParsedBuildRecord> builds,
            List<FoldedChannelState> states)
        {
            var list = new List<string>();
            foreach (ParsedBuildRecord b in builds)
            {
                if (!string.Equals(b.Kind, "release", StringComparison.Ordinal))
                {
                    continue;
                }

                var pkgChannels = states
                    .Where(s => string.Equals(s.Channel.Package, b.Package, StringComparison.Ordinal) &&
                                !string.Equals(s.Status, "n/a", StringComparison.Ordinal))
                    .ToList();
                if (pkgChannels.Count == 0)
                {
                    continue;
                }

                bool carried = false;
                foreach (FoldedChannelState s in pkgChannels)
                {
                    if (s.Live != null && ReleaseCenterFileIo.VersionsMatch(s.Live.Version, b.Version))
                    {
                        carried = true;
                        break;
                    }

                    if (s.InFlight.Any(f => ReleaseCenterFileIo.VersionsMatch(f.Version, b.Version)) ||
                        s.Superseded.Any(f => ReleaseCenterFileIo.VersionsMatch(f.Version, b.Version)))
                    {
                        carried = true;
                        break;
                    }
                }

                if (!carried)
                {
                    list.Add($"{b.Package}/{b.Flavor} {b.Version} built {ReleaseCenterFileIo.FormatDay(b.BuiltAt)}");
                }
            }

            return list;
        }

        private static void ApplyBuildSummary(
            List<ParsedBuildRecord> builds,
            out string lastBuildText,
            out string lastBuildAt,
            out string lastBuildKind,
            out string buildsTip)
        {
            lastBuildText = string.Empty;
            lastBuildAt = string.Empty;
            lastBuildKind = string.Empty;

            var tip = new StringBuilder();
            foreach (ParsedBuildRecord b in builds)
            {
                if (tip.Length > 0)
                {
                    tip.AppendLine();
                }
                tip.Append($"{b.Package}/{b.Flavor} {b.Kind} {b.Version}  {b.BuiltAt.Replace("T", " ")}");
            }
            buildsTip = tip.ToString();

            ParsedBuildRecord? newest = null;
            long newestTicks = long.MinValue;
            foreach (ParsedBuildRecord b in builds)
            {
                long ticks = ReleaseCenterFileIo.TryParseTimestamp(b.BuiltAt, out DateTimeOffset parsed)
                    ? parsed.UtcTicks
                    : 0;
                if (newest == null || ticks > newestTicks)
                {
                    newest = b;
                    newestTicks = ticks;
                }
            }

            if (newest != null)
            {
                lastBuildKind = newest.Kind;
                lastBuildText = $"{newest.Version} {newest.Kind}".Trim();
                lastBuildAt = ReleaseCenterFileIo.FormatDay(newest.BuiltAt);
            }
        }

        private static bool TryReadLedger(string journalPath, out string text)
        {
            try
            {
                text = PQShell.Modern.Data.TicketLedgerSource.ReadText(journalPath);
                return true;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                text = string.Empty;
                return false;
            }
        }

        private static void ComputeClosedSinceBuild(
            string[] builtAtTexts,
            string journalPath,
            out int? count,
            out string reason)
        {
            count = null;
            reason = string.Empty;

            if (string.IsNullOrWhiteSpace(journalPath) || !File.Exists(journalPath))
            {
                reason = "ticket ledger not read";
                return;
            }

            if (!TryReadLedger(journalPath, out string journalRaw))
            {
                reason = "ticket ledger not read";
                return;
            }

            DateTimeOffset? newest = null;
            foreach (string text in builtAtTexts)
            {
                if (ReleaseCenterFileIo.TryParseTimestamp(text, out DateTimeOffset parsed) &&
                    (!newest.HasValue || parsed > newest.Value))
                {
                    newest = parsed;
                }
            }

            if (!newest.HasValue)
            {
                reason = "no build recorded";
                return;
            }

            DateTimeOffset floor = newest.Value.AddTicks(-(newest.Value.Ticks % TimeSpan.TicksPerMinute));
            int sinceCount = 0;

            foreach (string line in journalRaw.TrimStart('\uFEFF').Split('\n'))
            {
                if (string.IsNullOrWhiteSpace(line))
                {
                    continue;
                }

                try
                {
                    using JsonDocument doc = JsonDocument.Parse(line);
                    JsonElement row = doc.RootElement;
                    if (row.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    if (!string.Equals(ReleaseCenterFileIo.GetString(row, "status"), "Implemented", StringComparison.Ordinal))
                    {
                        continue;
                    }

                    string updatedText = ReleaseCenterFileIo.GetString(row, "updated");
                    if (!ReleaseCenterFileIo.TryParseTimestamp(updatedText, out DateTimeOffset updatedAt) ||
                        updatedAt >= floor)
                    {
                        sinceCount++;
                    }
                }
                catch (JsonException)
                {
                    // Skip malformed row.
                }
            }

            count = sinceCount;
        }

        private static IReadOnlyDictionary<string, IReadOnlyList<ReleaseChannelEntry>> GroupChannelsByColumn(
            List<ReleaseChannelEntry> entries)
        {
            var buckets = new Dictionary<string, List<ReleaseChannelEntry>>(
                ReleaseProjectMatrixRow.MatrixColumns.Count,
                StringComparer.Ordinal);
            foreach (string column in ReleaseProjectMatrixRow.MatrixColumns)
            {
                buckets[column] = new List<ReleaseChannelEntry>();
            }

            foreach (ReleaseChannelEntry entry in entries)
            {
                string col = ReleaseProjectMatrixRow.ResolveMatrixColumn(entry.Kind);
                buckets[col].Add(entry);
            }

            var result = new Dictionary<string, IReadOnlyList<ReleaseChannelEntry>>(
                ReleaseProjectMatrixRow.MatrixColumns.Count,
                StringComparer.Ordinal);
            foreach (string column in ReleaseProjectMatrixRow.MatrixColumns)
            {
                List<ReleaseChannelEntry> list = buckets[column];
                result[column] = list.Count == 0 ? Array.Empty<ReleaseChannelEntry>() : list.ToArray();
            }

            return result;
        }

        private static HashSet<string> ReadQueueIdsAtOrBelow(string queuePath, int? currentReleaseNum)
        {
            var ids = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (!currentReleaseNum.HasValue || string.IsNullOrWhiteSpace(queuePath) || !File.Exists(queuePath))
            {
                return ids;
            }

            if (!ReleaseCenterFileIo.TryReadAllTextShared(queuePath, out string raw, out _))
            {
                return ids;
            }

            int? activePackage = null;
            foreach (string rawLine in raw.Split(new[] { "\r\n", "\n" }, StringSplitOptions.None))
            {
                string line = rawLine.Trim();
                if (string.IsNullOrEmpty(line))
                {
                    continue;
                }

                if (string.Equals(line, "--", StringComparison.Ordinal))
                {
                    activePackage = null;
                    continue;
                }

                Match pkgMatch = NumericPackageHeadingPattern.Match(line);
                if (pkgMatch.Success && int.TryParse(pkgMatch.Groups[1].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out int pkgNum))
                {
                    activePackage = pkgNum;
                    continue;
                }

                if (activePackage.HasValue && activePackage.Value <= currentReleaseNum.Value)
                {
                    Match idMatch = TicketRowIdPattern.Match(line);
                    if (idMatch.Success)
                    {
                        ids.Add(idMatch.Groups[1].Value);
                    }
                }
            }

            return ids;
        }

        private static string ResolveTicketStage(JsonElement rec, string repoPath)
        {
            string directStage = ReleaseCenterFileIo.GetString(rec, "stage").Trim().ToLowerInvariant();
            if (!string.IsNullOrEmpty(directStage))
            {
                return directStage;
            }

            string fileRel = ReleaseCenterFileIo.GetString(rec, "file").Trim();
            if (string.IsNullOrEmpty(fileRel) || string.IsNullOrWhiteSpace(repoPath))
            {
                return string.Empty;
            }

            string fullPath = ResolveRepoOrAbsolute(repoPath, fileRel);
            if (!File.Exists(fullPath))
            {
                return string.Empty;
            }

            if (!ReleaseCenterFileIo.TryReadAllTextShared(fullPath, out string specText, out _))
            {
                return string.Empty;
            }

            string normalized = specText.Replace("\r\n", "\n");
            Match headingMatch = SectionHeadingPattern.Match(normalized);
            string header = headingMatch.Success ? normalized.Substring(0, headingMatch.Index) : normalized;
            if (header.Length > 8192)
            {
                header = header.Substring(0, 8192);
            }

            Match stageMatch = StageHeaderPattern.Match(header);
            if (stageMatch.Success)
            {
                return stageMatch.Groups[1].Value.Trim().ToLowerInvariant();
            }

            Match yamlMatch = YamlFrontmatterPattern.Match(header);
            if (yamlMatch.Success)
            {
                Match ys = YamlStagePattern.Match(yamlMatch.Groups[1].Value);
                if (ys.Success)
                {
                    return ys.Groups[1].Value.Trim().ToLowerInvariant();
                }
            }

            return string.Empty;
        }

        private static string ResolveDeliveryRoot(string? overrideRoot)
        {
            if (!string.IsNullOrWhiteSpace(overrideRoot))
            {
                return Path.GetFullPath(overrideRoot);
            }

            string? envRoot = Environment.GetEnvironmentVariable("SZA_DELIVERY_ROOT");
            if (!string.IsNullOrWhiteSpace(envRoot))
            {
                return Path.GetFullPath(envRoot);
            }

            return DefaultDeliveryRootFallback;
        }

        private static bool IsSafeSingleSegment(string value)
        {
            if (string.IsNullOrWhiteSpace(value))
            {
                return false;
            }

            if (value == "." || value == "..")
            {
                return false;
            }

            if (value.Contains("..", StringComparison.Ordinal))
            {
                return false;
            }

            char[] invalid = Path.GetInvalidFileNameChars();
            foreach (char ch in value)
            {
                if (ch == '/' || ch == '\\' || ch == '\0' || Array.IndexOf(invalid, ch) >= 0)
                {
                    return false;
                }
            }

            return true;
        }

        private static string MakeChannelPairKey(string key, string package)
        {
            return string.Concat(key, "\0", package);
        }

        private sealed class RepoProfilePaths
        {
            public string ReleasesDir { get; init; } = string.Empty;
            public string SpecsDir { get; init; } = string.Empty;
            public string JournalPath { get; init; } = string.Empty;
            public string ReleaseQueuePath { get; init; } = string.Empty;
        }

        private sealed class ParsedChannels
        {
            public List<DeclaredChannel> Channels { get; } = new List<DeclaredChannel>();
        }

        private sealed class DeclaredChannel
        {
            public string Key { get; init; } = string.Empty;
            public string Channel { get; init; } = string.Empty;
            public string Kind { get; init; } = string.Empty;
            public string Package { get; init; } = string.Empty;
            public string Title { get; init; } = string.Empty;
        }

        private sealed class ParsedBuildRecord
        {
            public string Package { get; init; } = string.Empty;
            public string Flavor { get; init; } = string.Empty;
            public string Kind { get; init; } = string.Empty;
            public string Version { get; init; } = string.Empty;
            public string BuiltAt { get; init; } = string.Empty;
        }

        private sealed class ParsedHistory
        {
            public List<ParsedHistoryEvent> Events { get; } = new List<ParsedHistoryEvent>();
        }

        private sealed class ParsedHistoryEvent
        {
            public int Line { get; init; }
            public long AtUtcTicks { get; init; }
            public string At { get; init; } = string.Empty;
            public string Key { get; init; } = string.Empty;
            public string Package { get; init; } = string.Empty;
            public string Version { get; init; } = string.Empty;
            public string State { get; init; } = string.Empty;
            public string Source { get; init; } = string.Empty;
            public string Ref { get; init; } = string.Empty;
            public string Url { get; init; } = string.Empty;
            public string Note { get; init; } = string.Empty;
            public string Track { get; init; } = string.Empty;
        }

        private sealed class FoldedChannelState
        {
            public DeclaredChannel Channel { get; init; } = new DeclaredChannel();
            public string Status { get; init; } = "none";
            public ParsedHistoryEvent? Live { get; init; }
            public List<ParsedHistoryEvent> InFlight { get; init; } = new List<ParsedHistoryEvent>();
            public List<ParsedHistoryEvent> Superseded { get; init; } = new List<ParsedHistoryEvent>();
            public int LegacyApiCount { get; init; }
        }
    }
}
