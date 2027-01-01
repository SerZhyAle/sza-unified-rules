#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using PQShell.Modern.Data;
using PQShell.Modern.Engine;

namespace PQShell.Modern.FlowBoard
{
    /// <summary>
    /// Non-locking, read-only cross-project aggregator building <see cref="TicketFlowBoardSnapshot"/>
    /// from portfolio queue, worker, stop, quarantine, ledger-watch, event, run, and per-repo catalog files.
    /// Every file is opened with <see cref="FileShare.ReadWrite"/> | <see cref="FileShare.Delete"/>.
    /// </summary>
    public sealed class TicketFlowBoardService
    {
        private const string DefaultJournalPath = "PLAN/spec-catalog.jsonl";
        private const string DefaultJournalArchivePath = "PLAN/spec-catalog-archive.jsonl";
        private const string DefaultQueueRunsDir = "temp/spec-queue";
        private const string DefaultLeasesDir = "temp/SPEC-TICKET.LEASES";
        private const int DefaultIdleThreshold = 2;
        private const double IdleLiftGraceSeconds = 60.0;

        private static readonly HashSet<string> ValidStopLevels = new HashSet<string>(
            new[] { "drain", "pass", "halt", "kill" },
            StringComparer.Ordinal);

        private static readonly HashSet<string> IdleNeutralOutcomes = new HashSet<string>(
            new[] { "limit-hit", "claim-lost-before-launch", "launch-failed", "idle-stall", "self-yield", "drift-requeue", "cross-audit-pass", "cross-audit-bounce" },
            StringComparer.Ordinal);

        private static readonly HashSet<string> DefaultIdleOutcomes = new HashSet<string>(
            new[] { "ok", "timeout", "ceiling-hit", "claim-lost", "no-progress", "no-progress-or-claim-lost" },
            StringComparer.Ordinal);

        private static readonly HashSet<string> RepeatParkStatuses = new HashSet<string>(
            new[] { "BlockQuestions", "BlockExternal", "BlockByOtherTask" },
            StringComparer.Ordinal);

        private static readonly Regex RowPattern = new Regex(
            @"^(?<repo>[a-z][a-z0-9-]*)(?::(?<id>\*|[^\s:#_]+)(?:_[^\s#]*)?)?$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex HeaderPattern = new Regex(
            @"^ticket\s+changed\s+status$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex StatusPattern = new Regex(
            @"^(?:(?:\d{4}|\d{2})-\d{2}-\d{2}(?:\s+\d{2}:\d{2})?\s+)?(?<status>In Progress|[A-Za-z]+)",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex TargetStopPattern = new Regex(
            @"^STOP-(worker|repo|agent)__(.+)$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex TicketStopPattern = new Regex(
            @"^STOP-ticket__(.+?)__(.+)$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex WorkerFilePattern = new Regex(
            @"^worker-(\d+)\.json$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex BlockerTokenRegex = new Regex(
            @"(?i)(?<![`<])(?:Blocker|Блокер)\s*:\s*\**\s*(?<list>(?:[A-Za-z][A-Za-z0-9-]*:)?[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*(?:\**(?:[ \t]*(?:[,;+&]|\band\b)[ \t]*|[ \t]+)\**(?:[A-Za-z][A-Za-z0-9-]*:)?[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)*)",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex BlockerOneRegex = new Regex(
            @"(?<![A-Za-z0-9_:-])(?:(?<k>[A-Za-z][A-Za-z0-9-]*):)?(?<i>[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex OwnerHashSkipLineRegex = new Regex(
            @"^(?:\*\*Status:\*\*|\*\*Status note:\*\*|\*\*Updated:\*\*|Updated:|\*\*Complexity:\*\*|<!--\s*BlockQuestions entered:.*-->$|[ \t]*-\s+Blocks:\s)",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        public static Func<string, JsonObject?>? DefaultProjectNextProvider { get; set; }

        private static readonly Regex IsoDateRegex = new Regex(
            @"\b(?<date>\d{4}-\d{2}-\d{2})\b",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex NotBeforeLineRegex = new Regex(
            @"^(?:\*\*)?Not before:(?:\*\*)?[ \t]*(?<date>\d{4}-\d{2}-\d{2})\b",
            RegexOptions.Multiline | RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private readonly Func<DateTimeOffset> _clockUtc;
        private readonly Func<int, string, bool> _processAliveChecker;
        private readonly int _quietThresholdMinutes;
        private readonly Func<string, JsonObject?>? _projectNextProvider;

        public TicketFlowBoardService(
            Func<DateTimeOffset>? clockUtc = null,
            Func<int, string, bool>? processAliveChecker = null,
            int quietThresholdMinutes = 3,
            Func<string, JsonObject?>? projectNextProvider = null)
        {
            _clockUtc = clockUtc ?? (() => DateTimeOffset.UtcNow);
            _processAliveChecker = processAliveChecker ?? IsStateOwnerAlive;
            _quietThresholdMinutes = Math.Max(1, quietThresholdMinutes);
            _projectNextProvider = projectNextProvider;
        }

        public TicketFlowBoardSnapshot LoadBoard(string portfolioRoot, TicketFlowFilterOptions? filter = null)
        {
            DateTimeOffset nowUtc = _clockUtc();
            TicketFlowFilterOptions effectiveFilter = NormalizeFilter(filter);

            if (string.IsNullOrWhiteSpace(portfolioRoot) || !Directory.Exists(portfolioRoot))
            {
                return BuildEmptySnapshot(
                    portfolioRoot ?? string.Empty,
                    nowUtc,
                    effectiveFilter,
                    string.IsNullOrWhiteSpace(portfolioRoot) ? Array.Empty<string>() : new[] { portfolioRoot });
            }

            string fullRoot = Path.GetFullPath(portfolioRoot);
            ParsedRegistry registry = ReadRegistry(fullRoot);
            ParsedQueue queue = ReadQueue(fullRoot, registry.PortfolioQueueOverride);
            PortfolioStopState stopState = ReadStopState(fullRoot);
            List<TicketFlowWorkerRecord> liveWorkers = ReadLiveWorkers(fullRoot, stopState, nowUtc);
            QuarantineData quarantine = ReadQuarantine(fullRoot);

            var skippedRepos = new List<string>();
            var repoByKey = new Dictionary<string, RawRepoRecord>(StringComparer.OrdinalIgnoreCase);
            var availableRepos = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var heldRepoKeys = new HashSet<string>(queue.HeldRepos, StringComparer.OrdinalIgnoreCase);

            foreach (RawRepoRecord repo in registry.Repos)
            {
                if (string.IsNullOrWhiteSpace(repo.Key))
                {
                    continue;
                }
                repoByKey[repo.Key] = repo;
                availableRepos.Add(repo.Key);
                if (repo.RegistryHold)
                {
                    heldRepoKeys.Add(repo.Key);
                }
            }

            var catalogByKey = new Dictionary<string, CatalogTicketRecord>(StringComparer.OrdinalIgnoreCase);
            var aliasToCanonicalByRepo = new Dictionary<string, Dictionary<string, string>>(StringComparer.OrdinalIgnoreCase);
            var idleByRepo = new Dictionary<string, Dictionary<string, IdleSeries>>(StringComparer.OrdinalIgnoreCase);

            foreach (RawRepoRecord repo in registry.Repos)
            {
                if (string.IsNullOrWhiteSpace(repo.Key))
                {
                    continue;
                }
                if (string.IsNullOrWhiteSpace(repo.Path) || !Directory.Exists(repo.Path))
                {
                    skippedRepos.Add($"{repo.Key} - folder missing");
                    continue;
                }

                ReadRepoProfile(repo);
                string ledgerPath = ResolveRepoRelativePath(repo.Path, repo.JournalPath);
                string archivePath = ResolveRepoRelativePath(repo.Path, repo.JournalArchivePath);
                bool hasLedger = File.Exists(ledgerPath);
                bool hasArchive = File.Exists(archivePath);
                if (!hasLedger && !hasArchive)
                {
                    skippedRepos.Add($"{repo.Key} - ledger missing");
                    continue;
                }

                if (hasLedger)
                {
                    LoadCatalogFile(repo, ledgerPath, isArchive: false, catalogByKey, aliasToCanonicalByRepo);
                }
                if (hasArchive)
                {
                    LoadCatalogFile(repo, archivePath, isArchive: true, catalogByKey, aliasToCanonicalByRepo);
                }
                idleByRepo[repo.Key] = ReadRepoIdleSeries(repo);
            }

            var workerByKey = new Dictionary<string, TicketFlowWorkerRecord>(StringComparer.OrdinalIgnoreCase);
            foreach (TicketFlowWorkerRecord worker in liveWorkers)
            {
                if (string.IsNullOrWhiteSpace(worker.Repository) || string.IsNullOrWhiteSpace(worker.Ticket))
                {
                    continue;
                }
                availableRepos.Add(worker.Repository);
                string canonicalId = ResolveAlias(aliasToCanonicalByRepo, worker.Repository, worker.Ticket);
                string key = MakeTicketKey(worker.Repository, canonicalId);
                if (!workerByKey.ContainsKey(key))
                {
                    workerByKey[key] = worker;
                }
            }

            TicketFlowTimestampIndex tsIndex = TicketFlowTimestampResolver.LoadPortfolioIndex(
                fullRoot,
                availableRepos);

            Dictionary<string, int> freesCounts = ComputeFreesCounts(catalogByKey, aliasToCanonicalByRepo);

            var activeQueueByKey = new Dictionary<string, QueueTicketRecord>(StringComparer.OrdinalIgnoreCase);
            foreach (QueueTicketRecord qr in queue.ActiveTickets)
            {
                string canonicalId = ResolveAlias(aliasToCanonicalByRepo, qr.Repo, qr.Id);
                string key = MakeTicketKey(qr.Repo, canonicalId);
                if (!activeQueueByKey.ContainsKey(key))
                {
                    activeQueueByKey[key] = qr;
                }
            }

            var heldTicketByKey = new Dictionary<string, QueueTicketRecord>(StringComparer.OrdinalIgnoreCase);
            foreach (QueueTicketRecord hr in queue.HeldTickets)
            {
                string canonicalId = ResolveAlias(aliasToCanonicalByRepo, hr.Repo, hr.Id);
                string key = MakeTicketKey(hr.Repo, canonicalId);
                if (!heldTicketByKey.ContainsKey(key))
                {
                    heldTicketByKey[key] = hr;
                }
            }

            var includedKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var allItems = new List<TicketFlowItem>();

            // 1. Active queued tickets
            foreach (KeyValuePair<string, QueueTicketRecord> kv in activeQueueByKey)
            {
                string key = kv.Key;
                QueueTicketRecord qr = kv.Value;
                catalogByKey.TryGetValue(key, out CatalogTicketRecord? cat);
                workerByKey.TryGetValue(key, out TicketFlowWorkerRecord? worker);
                string status = PickStatus(cat?.Status, qr.Status);
                if (TicketFlowStageMapper.IsArchivedStatus(status) && worker == null)
                {
                    continue;
                }
                if (!includedKeys.Add(key))
                {
                    continue;
                }
                bool repoHeld = heldRepoKeys.Contains(qr.Repo);
                allItems.Add(BuildItem(
                    qr.Repo,
                    cat?.Id ?? qr.Id,
                    cat,
                    qr,
                    worker,
                    ticketHeld: false,
                    repoHeld: repoHeld,
                    isInActiveQueue: true,
                    isRecentReady: false,
                    statusOverride: status,
                    repoByKey,
                    quarantine,
                    idleByRepo,
                    tsIndex,
                    freesCounts,
                    nowUtc));
            }

            // 2. Ticket-held rows in PORTFOLIO_QUEUE.md hold section
            foreach (KeyValuePair<string, QueueTicketRecord> kv in heldTicketByKey)
            {
                string key = kv.Key;
                if (includedKeys.Contains(key))
                {
                    continue;
                }
                QueueTicketRecord hr = kv.Value;
                catalogByKey.TryGetValue(key, out CatalogTicketRecord? cat);
                workerByKey.TryGetValue(key, out TicketFlowWorkerRecord? worker);
                string status = PickStatus(cat?.Status, hr.Status);
                if (TicketFlowStageMapper.IsArchivedStatus(status) && worker == null)
                {
                    continue;
                }
                includedKeys.Add(key);
                bool repoHeld = heldRepoKeys.Contains(hr.Repo);
                allItems.Add(BuildItem(
                    hr.Repo,
                    cat?.Id ?? hr.Id,
                    cat,
                    hr,
                    worker,
                    ticketHeld: true,
                    repoHeld: repoHeld,
                    isInActiveQueue: false,
                    isRecentReady: false,
                    statusOverride: status,
                    repoByKey,
                    quarantine,
                    idleByRepo,
                    tsIndex,
                    freesCounts,
                    nowUtc));
            }

            // 3. Any active-worker ticket not yet included (even if missing from queue or repos.json)
            foreach (KeyValuePair<string, TicketFlowWorkerRecord> kv in workerByKey)
            {
                if (!includedKeys.Add(kv.Key))
                {
                    continue;
                }
                TicketFlowWorkerRecord worker = kv.Value;
                catalogByKey.TryGetValue(kv.Key, out CatalogTicketRecord? cat);
                string status = PickStatus(cat?.Status, "In Progress");
                bool repoHeld = heldRepoKeys.Contains(worker.Repository);
                allItems.Add(BuildItem(
                    worker.Repository,
                    cat?.Id ?? worker.Ticket,
                    cat,
                    queueRow: null,
                    worker,
                    ticketHeld: false,
                    repoHeld: repoHeld,
                    isInActiveQueue: false,
                    isRecentReady: false,
                    statusOverride: status,
                    repoByKey,
                    quarantine,
                    idleByRepo,
                    tsIndex,
                    freesCounts,
                    nowUtc));
            }

            // 4. Held-repo open tickets + 5. Recent-ready tickets within RecentReadyWindow
            TimeSpan readyWindow = effectiveFilter.RecentReadyWindow > TimeSpan.Zero
                ? effectiveFilter.RecentReadyWindow
                : TimeSpan.FromHours(24);
            DateTimeOffset readyCutoff = nowUtc.ToUniversalTime() - readyWindow;

            foreach (KeyValuePair<string, CatalogTicketRecord> kv in catalogByKey)
            {
                if (includedKeys.Contains(kv.Key))
                {
                    continue;
                }
                CatalogTicketRecord cat = kv.Value;
                if (TicketFlowStageMapper.IsArchivedStatus(cat.Status))
                {
                    continue;
                }

                bool isReadyStatus = TicketFlowStageMapper.IsRecentReadyStatus(cat.Status);
                bool repoHeld = heldRepoKeys.Contains(cat.RepoKey);

                if (repoHeld && !isReadyStatus)
                {
                    includedKeys.Add(kv.Key);
                    allItems.Add(BuildItem(
                        cat.RepoKey,
                        cat.Id,
                        cat,
                        queueRow: null,
                        worker: null,
                        ticketHeld: false,
                        repoHeld: true,
                        isInActiveQueue: false,
                        isRecentReady: false,
                        statusOverride: cat.Status,
                        repoByKey,
                        quarantine,
                        idleByRepo,
                        tsIndex,
                        freesCounts,
                        nowUtc));
                    continue;
                }

                if (isReadyStatus)
                {
                    TicketFlowTimestampResult ts = TicketFlowTimestampResolver.Resolve(
                        tsIndex,
                        cat.RepoKey,
                        cat.Id,
                        cat.Status,
                        cat.UpdatedRaw,
                        cat.CreatedRaw,
                        nowUtc,
                        cat.FormerIds);
                    DateTimeOffset? candidateTime = ts.EnteredAt ?? TicketFlowTimestampResolver.ParseTimestamp(cat.UpdatedRaw);
                    if (candidateTime.HasValue && candidateTime.Value.ToUniversalTime() >= readyCutoff)
                    {
                        includedKeys.Add(kv.Key);
                        allItems.Add(BuildItem(
                            cat.RepoKey,
                            cat.Id,
                            cat,
                            queueRow: null,
                            worker: null,
                            ticketHeld: false,
                            repoHeld: repoHeld,
                            isInActiveQueue: false,
                            isRecentReady: true,
                            statusOverride: cat.Status,
                            repoByKey,
                            quarantine,
                            idleByRepo,
                            tsIndex,
                            freesCounts,
                            nowUtc,
                            preResolvedTimestamp: ts));
                    }
                }
            }

            Dictionary<string, PickerProjectVerdict> pickerByRepo = ReadPickerVerdicts(availableRepos);
            ApplyRunHoldStates(allItems, repoByKey, stopState, pickerByRepo, _quietThresholdMinutes, nowUtc);

            allItems.Sort(CompareFlowItems);

            var baseSnapshot = new TicketFlowBoardSnapshot
            {
                PortfolioRoot = fullRoot,
                CapturedAtUtc = nowUtc,
                QueueOrder = registry.QueueOrder,
                IsPaused = stopState.Paused,
                GlobalStopPresent = stopState.GlobalStopPresent,
                GlobalStopLevel = stopState.GlobalStopLevel,
                StopState = stopState,
                AvailableRepos = availableRepos.OrderBy(k => k, StringComparer.OrdinalIgnoreCase).ToArray(),
                SkippedRepos = skippedRepos,
                AllItems = allItems
            };

            return ApplyFilter(baseSnapshot, effectiveFilter);
        }

        public static TicketFlowBoardSnapshot ApplyFilter(
            TicketFlowBoardSnapshot source,
            TicketFlowFilterOptions? filter)
        {
            if (source == null)
            {
                throw new ArgumentNullException(nameof(source));
            }

            TicketFlowFilterOptions effective = NormalizeFilter(filter);
            HashSet<TicketFlowStage>? stageSet = null;
            if (effective.Stages != null && effective.Stages.Count > 0)
            {
                stageSet = new HashSet<TicketFlowStage>(effective.Stages);
            }
            string repoFilter = (effective.RepoKey ?? string.Empty).Trim();
            string search = (effective.SearchText ?? string.Empty).Trim();

            var filtered = new List<TicketFlowItem>(source.AllItems.Count);
            foreach (TicketFlowItem item in source.AllItems)
            {
                if (!effective.IncludeRecentReady && item.IsRecentReady && !item.IsRobotActive && !item.IsInActiveQueue)
                {
                    continue;
                }
                if (!effective.IncludeHeld && item.IsHeld && !item.IsRobotActive)
                {
                    continue;
                }
                if (effective.ActiveRobotsOnly && !item.IsRobotActive)
                {
                    continue;
                }
                if (repoFilter.Length > 0 && !string.Equals(item.RepoKey, repoFilter, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                if (effective.Stage.HasValue && item.PrimaryStage != effective.Stage.Value)
                {
                    continue;
                }
                if (stageSet != null && !stageSet.Contains(item.PrimaryStage))
                {
                    continue;
                }
                if (effective.OverlayState.HasValue && item.OverlayState != effective.OverlayState.Value)
                {
                    continue;
                }
                if (search.Length > 0 && !MatchesSearch(item, search))
                {
                    continue;
                }
                filtered.Add(item);
            }

            var stageCounts = new Dictionary<TicketFlowStage, int>();
            foreach (TicketFlowStage stage in TicketFlowStageMapper.AllStages)
            {
                stageCounts[stage] = 0;
            }

            int queued = 0;
            int activeRobots = 0;
            int recentReady = 0;
            int blockedOrHeld = 0;
            int partialOrBroken = 0;

            foreach (TicketFlowItem item in filtered)
            {
                stageCounts[item.PrimaryStage] = stageCounts[item.PrimaryStage] + 1;
                if (item.IsInActiveQueue && !item.IsHeld && !item.IsRecentReady)
                {
                    queued++;
                }
                if (item.IsRobotActive)
                {
                    activeRobots++;
                }
                if (item.IsRecentReady)
                {
                    recentReady++;
                }
                if (TicketFlowStageMapper.IsBlockedOrHeld(item.OverlayState, item.IsHeld))
                {
                    blockedOrHeld++;
                }
                if (item.OverlayState == TicketFlowOverlayState.Partial
                    || item.OverlayState == TicketFlowOverlayState.Broken)
                {
                    partialOrBroken++;
                }
            }

            return new TicketFlowBoardSnapshot
            {
                PortfolioRoot = source.PortfolioRoot,
                CapturedAtUtc = source.CapturedAtUtc,
                QueueOrder = source.QueueOrder,
                IsPaused = source.IsPaused,
                GlobalStopPresent = source.GlobalStopPresent,
                GlobalStopLevel = source.GlobalStopLevel,
                StopState = source.StopState,
                AvailableRepos = source.AvailableRepos,
                SkippedRepos = source.SkippedRepos,
                Items = filtered,
                AllItems = source.AllItems,
                TotalCount = filtered.Count,
                QueuedCount = queued,
                ActiveRobotsCount = activeRobots,
                RecentReadyCount = recentReady,
                BlockedOrHeldCount = blockedOrHeld,
                PartialOrBrokenCount = partialOrBroken,
                StageCounts = stageCounts,
                AppliedFilter = effective
            };
        }

        private static TicketFlowItem BuildItem(
            string repoKey,
            string ticketId,
            CatalogTicketRecord? cat,
            QueueTicketRecord? queueRow,
            TicketFlowWorkerRecord? worker,
            bool ticketHeld,
            bool repoHeld,
            bool isInActiveQueue,
            bool isRecentReady,
            string statusOverride,
            Dictionary<string, RawRepoRecord> repoByKey,
            QuarantineData quarantine,
            Dictionary<string, Dictionary<string, IdleSeries>> idleByRepo,
            TicketFlowTimestampIndex tsIndex,
            Dictionary<string, int> freesCounts,
            DateTimeOffset nowUtc,
            TicketFlowTimestampResult? preResolvedTimestamp = null)
        {
            string rawStatus = (statusOverride ?? string.Empty).Trim();
            IReadOnlyList<string> formerIds = cat?.FormerIds ?? Array.Empty<string>();
            string specPath = cat?.SpecPath ?? string.Empty;
            string canonicalRepo = repoByKey.TryGetValue(repoKey, out RawRepoRecord? repo) ? repo.Key : repoKey;
            bool isHeld = ticketHeld || repoHeld;

            bool isQuarantined = IsTicketQuarantined(quarantine, canonicalRepo, ticketId, formerIds, specPath);
            bool isIdleStalled = false;
            if (!isQuarantined
                && !TicketFlowStageMapper.IsRecentReadyStatus(rawStatus)
                && !TicketFlowStageMapper.IsArchivedStatus(rawStatus)
                && repo != null
                && idleByRepo.TryGetValue(repo.Key, out var idleMap)
                && TryFindIdleSeries(idleMap, ticketId, formerIds, out IdleSeries? series)
                && series!.Count >= repo.IdleThreshold
                && !IsSpecOwnerEdited(specPath, series.LastFinishedLocal, series.LastSpecHash))
            {
                isIdleStalled = true;
            }

            string? priorPrimary = tsIndex.GetPriorPrimaryStatus(canonicalRepo, ticketId, formerIds);
            TicketFlowStageMapping mapping = TicketFlowStageMapper.Map(
                rawStatus,
                isHeld: isHeld,
                isIdleStalled: isIdleStalled,
                isQuarantined: isQuarantined,
                priorPrimaryStatus: priorPrimary);

            TicketFlowTimestampResult ts = preResolvedTimestamp ?? TicketFlowTimestampResolver.Resolve(
                tsIndex,
                canonicalRepo,
                ticketId,
                rawStatus,
                cat?.UpdatedRaw,
                cat?.CreatedRaw,
                nowUtc,
                formerIds);

            TicketFlowPassSummary? latestPass = tsIndex.GetLatestPass(canonicalRepo, ticketId, formerIds);
            string complexity = !string.IsNullOrWhiteSpace(cat?.Complexity)
                ? cat!.Complexity
                : (latestPass?.Complexity ?? string.Empty);

            string title = !string.IsNullOrWhiteSpace(cat?.Title)
                ? cat!.Title
                : (!string.IsNullOrWhiteSpace(cat?.Name)
                    ? cat!.Name
                    : (worker?.Title ?? string.Empty));

            int frees = 0;
            if (freesCounts.TryGetValue(MakeTicketKey(canonicalRepo, ticketId), out int fc))
            {
                frees = fc;
            }

            return new TicketFlowItem
            {
                RepoKey = canonicalRepo,
                TicketId = ticketId,
                Title = title,
                QueuePosition = isInActiveQueue && queueRow != null ? queueRow.QueuePosition : 0,
                Package = queueRow?.Package ?? 0,
                IsPinned = queueRow?.IsPinned ?? false,
                IsHeld = isHeld,
                TicketHeld = ticketHeld,
                RepoHeld = repoHeld,
                IsInActiveQueue = isInActiveQueue,
                IsRecentReady = isRecentReady,
                RawStatus = rawStatus,
                PrimaryStage = mapping.PrimaryStage,
                StageStepIndex = mapping.StageStepIndex,
                OverlayState = mapping.OverlayState,
                OverlayBadgeText = mapping.OverlayBadgeText,
                StatusNote = cat?.StatusNote ?? string.Empty,
                StageEnteredAt = ts.EnteredAt,
                StageEnteredAtText = ts.EnteredAtText,
                StageEnteredSource = ts.Source,
                StageAgeText = ts.AgeText,
                IsRobotActive = worker != null,
                ActiveRobot = worker?.Info,
                FreesCount = frees,
                Priority = cat?.Priority ?? 0,
                Complexity = complexity,
                SpecPath = specPath,
                LastPassOutcome = latestPass?.Outcome ?? string.Empty,
                FormerIds = formerIds,
                IsIdleStalled = isIdleStalled,
                IsQuarantined = isQuarantined
            };
        }

        private sealed class PickerSkipEntry
        {
            public string Reason { get; init; } = string.Empty;
            public string Detail { get; init; } = string.Empty;
        }

        private sealed class PickerLeaseEntry
        {
            public string SessionId { get; init; } = string.Empty;
            public string Host { get; init; } = string.Empty;
            public string Reason { get; init; } = string.Empty;
            public double? LastSeenMinutes { get; init; }
        }

        private sealed class PickerProjectVerdict
        {
            public Dictionary<string, PickerSkipEntry> AutoSkipped { get; } = new Dictionary<string, PickerSkipEntry>(StringComparer.OrdinalIgnoreCase);
            public Dictionary<string, PickerLeaseEntry> Leased { get; } = new Dictionary<string, PickerLeaseEntry>(StringComparer.OrdinalIgnoreCase);
        }

        private Dictionary<string, PickerProjectVerdict> ReadPickerVerdicts(IEnumerable<string> repoKeys)
        {
            var result = new Dictionary<string, PickerProjectVerdict>(StringComparer.OrdinalIgnoreCase);
            Func<string, JsonObject?>? provider = _projectNextProvider ?? DefaultProjectNextProvider;
            if (provider == null)
            {
                return result;
            }

            foreach (string repoKey in repoKeys)
            {
                if (string.IsNullOrWhiteSpace(repoKey) || result.ContainsKey(repoKey))
                {
                    continue;
                }
                try
                {
                    JsonObject? payload = provider(repoKey);
                    if (payload == null)
                    {
                        continue;
                    }
                    if (payload["supported"] is JsonValue sv && sv.TryGetValue<bool>(out bool supported) && !supported)
                    {
                        continue;
                    }
                    result[repoKey] = ParsePickerVerdict(payload);
                }
                catch
                {
                    // Fail-soft: fall back to local hold/stop/overlay state when pqtickets is unavailable.
                }
            }
            return result;
        }

        private static PickerProjectVerdict ParsePickerVerdict(JsonObject payload)
        {
            var verdict = new PickerProjectVerdict();
            if (payload["auto_skipped"] is JsonArray skipped)
            {
                foreach (JsonNode? node in skipped)
                {
                    if (node is not JsonObject obj) continue;
                    string id = (obj["id"]?.ToString() ?? string.Empty).Trim();
                    if (id.Length == 0) continue;
                    verdict.AutoSkipped[id] = new PickerSkipEntry
                    {
                        Reason = (obj["reason"]?.ToString() ?? string.Empty).Trim(),
                        Detail = (obj["detail"]?.ToString() ?? string.Empty).Trim()
                    };
                }
            }
            if (payload["leased_ids"] is JsonArray leased)
            {
                foreach (JsonNode? node in leased)
                {
                    if (node is not JsonObject obj) continue;
                    string id = (obj["id"]?.ToString() ?? string.Empty).Trim();
                    if (id.Length == 0) continue;
                    double? lastSeen = null;
                    if (obj["last_seen_minutes"] is JsonValue lv)
                    {
                        if (lv.TryGetValue<double>(out double d)) lastSeen = d;
                        else if (lv.TryGetValue<int>(out int i)) lastSeen = i;
                    }
                    verdict.Leased[id] = new PickerLeaseEntry
                    {
                        SessionId = (obj["sessionId"]?.ToString() ?? string.Empty).Trim(),
                        Host = (obj["host"]?.ToString() ?? string.Empty).Trim(),
                        Reason = (obj["reason"]?.ToString() ?? string.Empty).Trim(),
                        LastSeenMinutes = lastSeen
                    };
                }
            }
            return verdict;
        }

        private static void ApplyRunHoldStates(
            List<TicketFlowItem> items,
            Dictionary<string, RawRepoRecord> repoByKey,
            PortfolioStopState stopState,
            Dictionary<string, PickerProjectVerdict> pickerByRepo,
            int quietThresholdMinutes,
            DateTimeOffset nowUtc)
        {
            var fallbackLeasesByRepo = new Dictionary<string, Dictionary<string, PickerLeaseEntry>>(StringComparer.OrdinalIgnoreCase);
            string todayIso = nowUtc.ToLocalTime().ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

            foreach (TicketFlowItem item in items)
            {
                if (item.IsRobotActive || TicketFlowStageMapper.IsArchivedStatus(item.RawStatus))
                {
                    continue;
                }

                if (stopState.GlobalStopPresent)
                {
                    item.RunHoldKind = TicketFlowRunHoldKind.StopFile;
                    item.RunHoldReason = string.IsNullOrWhiteSpace(stopState.GlobalStopLevel)
                        ? "Stopped by portfolio STOP file"
                        : $"Stopped by portfolio STOP file ({stopState.GlobalStopLevel})";
                    continue;
                }

                if (repoByKey.TryGetValue(item.RepoKey, out RawRepoRecord? repo)
                    && !string.IsNullOrWhiteSpace(repo.Path)
                    && File.Exists(Path.Combine(repo.Path, "STOP")))
                {
                    item.RunHoldKind = TicketFlowRunHoldKind.StopFile;
                    item.RunHoldReason = $"Stopped by repository STOP file ({item.RepoKey})";
                    continue;
                }

                if (item.RepoHeld)
                {
                    item.RunHoldKind = TicketFlowRunHoldKind.ProjectHold;
                    item.RunHoldReason = $"Project '{item.RepoKey}' is held";
                    continue;
                }

                if (item.TicketHeld)
                {
                    item.RunHoldKind = TicketFlowRunHoldKind.TicketHold;
                    item.RunHoldReason = "Ticket is held in the portfolio queue";
                    continue;
                }

                if (pickerByRepo.TryGetValue(item.RepoKey, out PickerProjectVerdict? verdict))
                {
                    if (verdict.Leased.TryGetValue(item.TicketId, out PickerLeaseEntry? lease))
                    {
                        string holder = !string.IsNullOrWhiteSpace(lease.SessionId)
                            ? lease.SessionId
                            : (!string.IsNullOrWhiteSpace(lease.Host) ? lease.Host : "another session");
                        bool isSilent = lease.LastSeenMinutes.HasValue && lease.LastSeenMinutes.Value >= Math.Max(15, quietThresholdMinutes * 5);
                        item.RunHoldKind = TicketFlowRunHoldKind.LiveLease;
                        item.RunHoldLeaseHolder = holder;
                        item.RunHoldLeaseLastSeenMinutes = lease.LastSeenMinutes;
                        item.RunHoldLeaseIsSilent = isSilent;
                        item.RunHoldReason = FormatLeaseHoldReason(holder, lease.LastSeenMinutes);
                        continue;
                    }

                    if (verdict.AutoSkipped.TryGetValue(item.TicketId, out PickerSkipEntry? skip))
                    {
                        ApplyPickerSkipHold(item, skip.Reason, skip.Detail);
                        continue;
                    }
                }

                // Fail-soft fallback when pqtickets is unavailable, in files mode, or declined (e.g. stale lease > 45 min).
                if (!pickerByRepo.ContainsKey(item.RepoKey) && repoByKey.TryGetValue(item.RepoKey, out RawRepoRecord? fallbackRepo))
                {
                    if (!fallbackLeasesByRepo.TryGetValue(item.RepoKey, out Dictionary<string, PickerLeaseEntry>? repoLeases))
                    {
                        repoLeases = ReadFallbackLeases(fallbackRepo, nowUtc);
                        fallbackLeasesByRepo[item.RepoKey] = repoLeases;
                    }
                    if (repoLeases.TryGetValue(item.TicketId, out PickerLeaseEntry? fbLease))
                    {
                        string holder = !string.IsNullOrWhiteSpace(fbLease.SessionId)
                            ? fbLease.SessionId
                            : (!string.IsNullOrWhiteSpace(fbLease.Host) ? fbLease.Host : "another session");
                        bool isSilent = fbLease.LastSeenMinutes.HasValue && fbLease.LastSeenMinutes.Value >= Math.Max(15, quietThresholdMinutes * 5);
                        item.RunHoldKind = TicketFlowRunHoldKind.LiveLease;
                        item.RunHoldLeaseHolder = holder;
                        item.RunHoldLeaseLastSeenMinutes = fbLease.LastSeenMinutes;
                        item.RunHoldLeaseIsSilent = isSilent;
                        item.RunHoldReason = FormatLeaseHoldReason(holder, fbLease.LastSeenMinutes);
                        continue;
                    }

                    string? fallbackNotBefore = ReadFallbackFutureNotBefore(item.SpecPath, todayIso);
                    if (!string.IsNullOrWhiteSpace(fallbackNotBefore))
                    {
                        ApplyPickerSkipHold(item, "not-before", "Not before " + fallbackNotBefore);
                        continue;
                    }
                }

                switch (item.OverlayState)
                {
                    case TicketFlowOverlayState.BlockByOtherTask:
                        item.RunHoldKind = TicketFlowRunHoldKind.OpenBlockers;
                        item.RunHoldReason = string.IsNullOrWhiteSpace(item.StatusNote)
                            ? "Waits for open blockers"
                            : $"Waits for blockers ({item.StatusNote.Trim()})";
                        break;
                    case TicketFlowOverlayState.BlockQuestions:
                        item.RunHoldKind = TicketFlowRunHoldKind.PickerSkipped;
                        item.RunHoldReason = "Waiting for owner answers (BlockQuestions)";
                        break;
                    case TicketFlowOverlayState.BlockExternal:
                        item.RunHoldKind = TicketFlowRunHoldKind.PickerSkipped;
                        item.RunHoldReason = "Blocked externally (BlockExternal)";
                        break;
                    case TicketFlowOverlayState.BlockNeedUserTest:
                        item.RunHoldKind = TicketFlowRunHoldKind.PickerSkipped;
                        item.RunHoldReason = "Waiting for manual user test (BlockNeedUserTest)";
                        break;
                }
            }
        }

        private static string FormatLeaseHoldReason(string holder, double? lastSeenMinutes)
        {
            if (!lastSeenMinutes.HasValue)
            {
                return $"Leased by {holder}";
            }
            double mins = Math.Max(0.0, lastSeenMinutes.Value);
            if (mins < 1.0)
            {
                return $"Leased by {holder}, last seen <1 min ago";
            }
            int rounded = (int)Math.Round(mins, MidpointRounding.AwayFromZero);
            return string.Format(CultureInfo.InvariantCulture, "Leased by {0}, last seen {1} min ago", holder, rounded);
        }

        private static void ApplyPickerSkipHold(TicketFlowItem item, string reason, string detail)
        {
            string norm = (reason ?? string.Empty).Trim().ToLowerInvariant();
            if (norm == "not-before")
            {
                Match m = IsoDateRegex.Match(detail ?? string.Empty);
                string date = m.Success ? m.Groups["date"].Value : (detail ?? string.Empty).Trim();
                item.RunHoldKind = TicketFlowRunHoldKind.NotBefore;
                item.RunHoldNotBefore = date;
                item.RunHoldReason = date.Length > 0
                    ? $"Held until {date} (Not before)"
                    : "Held (Not before)";
                return;
            }

            if (norm == "blocker-not-verified" || norm == "blocker-cross-repo")
            {
                bool crossRepo = norm == "blocker-cross-repo";
                var blockers = new List<string>();
                foreach (Match bm in BlockerOneRegex.Matches(detail ?? string.Empty))
                {
                    string id = bm.Value.Trim();
                    if (id.Length > 0 && !blockers.Contains(id, StringComparer.OrdinalIgnoreCase))
                    {
                        blockers.Add(id);
                    }
                }
                item.RunHoldKind = TicketFlowRunHoldKind.OpenBlockers;
                item.RunHoldOpenBlockers = blockers;
                item.RunHoldOpenBlockerCount = blockers.Count;
                string nounSingular = crossRepo ? "cross-repo blocker" : "blocker";
                string nounPlural = crossRepo ? "cross-repo blockers" : "blockers";
                if (blockers.Count == 1)
                {
                    item.RunHoldReason = $"Waits for 1 {nounSingular} ({blockers[0]})";
                }
                else if (blockers.Count > 1)
                {
                    item.RunHoldReason = string.Format(CultureInfo.InvariantCulture, "Waits for {0} {1}", blockers.Count, nounPlural);
                }
                else
                {
                    item.RunHoldReason = string.IsNullOrWhiteSpace(detail)
                        ? (crossRepo ? "Waits for cross-repo blockers" : "Waits for open blockers")
                        : $"Waits for {nounPlural} ({detail.Trim()})";
                }
                return;
            }

            if (norm == "blocker-unresolvable")
            {
                item.RunHoldKind = TicketFlowRunHoldKind.OpenBlockers;
                item.RunHoldOpenBlockers = Array.Empty<string>();
                item.RunHoldOpenBlockerCount = 0;
                item.RunHoldReason = string.IsNullOrWhiteSpace(detail)
                    ? "Blocker link is missing"
                    : $"Blocker link is missing ({detail.Trim()})";
                return;
            }

            item.RunHoldKind = TicketFlowRunHoldKind.PickerSkipped;
            if (string.IsNullOrWhiteSpace(reason))
            {
                item.RunHoldReason = string.IsNullOrWhiteSpace(detail) ? "Held by picker" : detail.Trim();
            }
            else if (string.IsNullOrWhiteSpace(detail))
            {
                item.RunHoldReason = $"Held by picker ({reason})";
            }
            else
            {
                item.RunHoldReason = $"Held by picker ({reason}: {detail.Trim()})";
            }
        }

        private static Dictionary<string, PickerLeaseEntry> ReadFallbackLeases(RawRepoRecord repo, DateTimeOffset nowUtc)
        {
            var result = new Dictionary<string, PickerLeaseEntry>(StringComparer.OrdinalIgnoreCase);
            if (string.IsNullOrWhiteSpace(repo.Path))
            {
                return result;
            }
            string leasesRel = string.IsNullOrWhiteSpace(repo.LeasesDir) ? DefaultLeasesDir : repo.LeasesDir;
            string leasesDir = Path.IsPathFullyQualified(leasesRel)
                ? leasesRel
                : Path.Combine(repo.Path, leasesRel);
            if (!Directory.Exists(leasesDir))
            {
                return result;
            }

            string[] files;
            try
            {
                files = Directory.GetFiles(leasesDir, "*.json");
            }
            catch
            {
                return result;
            }

            foreach (string file in files)
            {
                string raw = TicketFlowTimestampResolver.ReadSharedTextOrEmpty(file);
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
                    string id = GetString(root, "id");
                    if (string.IsNullOrWhiteSpace(id))
                    {
                        id = Path.GetFileNameWithoutExtension(file);
                    }
                    if (string.IsNullOrWhiteSpace(id))
                    {
                        continue;
                    }
                    double? lastSeenMin = null;
                    long lastMs = ReadUnixMs(root, "lastSeenAt");
                    if (lastMs <= 0)
                    {
                        lastMs = ReadUnixMs(root, "claimedAt");
                    }
                    if (lastMs > 0)
                    {
                        DateTimeOffset seenUtc = DateTimeOffset.FromUnixTimeMilliseconds(lastMs);
                        lastSeenMin = Math.Round(Math.Max(0.0, (nowUtc - seenUtc).TotalMinutes), 1);
                    }
                    result[id.Trim()] = new PickerLeaseEntry
                    {
                        SessionId = GetString(root, "sessionId"),
                        Host = GetString(root, "host"),
                        Reason = GetString(root, "reason"),
                        LastSeenMinutes = lastSeenMin
                    };
                }
                catch
                {
                    // Skip unreadable or half-written lease files.
                }
            }
            return result;
        }

        private static long ReadUnixMs(JsonElement obj, string propertyName)
        {
            if (!obj.TryGetProperty(propertyName, out JsonElement el))
            {
                return 0;
            }
            if (el.ValueKind == JsonValueKind.Number && el.TryGetInt64(out long ms))
            {
                return ms;
            }
            if (el.ValueKind == JsonValueKind.String && long.TryParse(el.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out long parsed))
            {
                return parsed;
            }
            return 0;
        }

        private static string? ReadFallbackFutureNotBefore(string specPath, string todayIso)
        {
            if (string.IsNullOrWhiteSpace(specPath) || !File.Exists(specPath))
            {
                return null;
            }
            string raw = TicketFlowTimestampResolver.ReadSharedTextOrEmpty(specPath);
            if (string.IsNullOrWhiteSpace(raw))
            {
                return null;
            }
            Match m = NotBeforeLineRegex.Match(raw);
            if (!m.Success)
            {
                return null;
            }
            string date = m.Groups["date"].Value;
            return string.CompareOrdinal(date, todayIso) > 0 ? date : null;
        }

        private static int CompareFlowItems(TicketFlowItem a, TicketFlowItem b)
        {
            int ga = GetSortGroup(a);
            int gb = GetSortGroup(b);
            if (ga != gb)
            {
                return ga.CompareTo(gb);
            }

            switch (ga)
            {
                case 0: // Active queue order
                    return a.QueuePosition.CompareTo(b.QueuePosition);
                case 1: // Non-queued active robots
                    int slotA = a.ActiveRobot?.Slot ?? int.MaxValue;
                    int slotB = b.ActiveRobot?.Slot ?? int.MaxValue;
                    int sc = slotA.CompareTo(slotB);
                    return sc != 0 ? sc : string.Compare(a.Target, b.Target, StringComparison.OrdinalIgnoreCase);
                case 2: // Held tickets
                    int rc = string.Compare(a.RepoKey, b.RepoKey, StringComparison.OrdinalIgnoreCase);
                    return rc != 0 ? rc : string.Compare(a.TicketId, b.TicketId, StringComparison.OrdinalIgnoreCase);
                default: // Recent ready: newest first
                    if (a.StageEnteredAt.HasValue && b.StageEnteredAt.HasValue)
                    {
                        int tc = b.StageEnteredAt.Value.CompareTo(a.StageEnteredAt.Value);
                        if (tc != 0)
                        {
                            return tc;
                        }
                    }
                    else if (a.StageEnteredAt.HasValue)
                    {
                        return -1;
                    }
                    else if (b.StageEnteredAt.HasValue)
                    {
                        return 1;
                    }
                    int rr = string.Compare(a.RepoKey, b.RepoKey, StringComparison.OrdinalIgnoreCase);
                    return rr != 0 ? rr : string.Compare(a.TicketId, b.TicketId, StringComparison.OrdinalIgnoreCase);
            }
        }

        private static int GetSortGroup(TicketFlowItem item)
        {
            if (item.IsInActiveQueue)
            {
                return 0;
            }
            if (item.IsRobotActive)
            {
                return 1;
            }
            if (item.IsHeld)
            {
                return 2;
            }
            return 3;
        }

        private static bool MatchesSearch(TicketFlowItem item, string search)
        {
            return item.Target.Contains(search, StringComparison.OrdinalIgnoreCase)
                || item.TicketId.Contains(search, StringComparison.OrdinalIgnoreCase)
                || item.RepoKey.Contains(search, StringComparison.OrdinalIgnoreCase)
                || item.Title.Contains(search, StringComparison.OrdinalIgnoreCase)
                || item.RawStatus.Contains(search, StringComparison.OrdinalIgnoreCase)
                || item.OverlayBadgeText.Contains(search, StringComparison.OrdinalIgnoreCase)
                || item.StatusNote.Contains(search, StringComparison.OrdinalIgnoreCase)
                || (item.ActiveRobot != null && (
                    item.ActiveRobot.Agent.Contains(search, StringComparison.OrdinalIgnoreCase)
                    || item.ActiveRobot.Model.Contains(search, StringComparison.OrdinalIgnoreCase)));
        }

        private static TicketFlowFilterOptions NormalizeFilter(TicketFlowFilterOptions? filter)
        {
            if (filter == null)
            {
                return new TicketFlowFilterOptions();
            }
            return new TicketFlowFilterOptions
            {
                RepoKey = filter.RepoKey,
                Stage = filter.Stage,
                Stages = filter.Stages,
                OverlayState = filter.OverlayState,
                ActiveRobotsOnly = filter.ActiveRobotsOnly,
                IncludeRecentReady = filter.IncludeRecentReady,
                RecentReadyWindow = filter.RecentReadyWindow > TimeSpan.Zero
                    ? filter.RecentReadyWindow
                    : TimeSpan.FromHours(24),
                IncludeHeld = filter.IncludeHeld,
                SearchText = filter.SearchText
            };
        }

        private static TicketFlowBoardSnapshot BuildEmptySnapshot(
            string root,
            DateTimeOffset nowUtc,
            TicketFlowFilterOptions filter,
            IReadOnlyList<string> skipped)
        {
            var stageCounts = new Dictionary<TicketFlowStage, int>();
            foreach (TicketFlowStage stage in TicketFlowStageMapper.AllStages)
            {
                stageCounts[stage] = 0;
            }
            return new TicketFlowBoardSnapshot
            {
                PortfolioRoot = root,
                CapturedAtUtc = nowUtc,
                SkippedRepos = skipped,
                StageCounts = stageCounts,
                AppliedFilter = filter
            };
        }

        private static ParsedRegistry ReadRegistry(string portfolioRoot)
        {
            var registry = new ParsedRegistry();
            string reposPath = Path.Combine(portfolioRoot, "repos.json");
            string legacyPath = Path.Combine(portfolioRoot, "registry.json");
            string path = File.Exists(reposPath) ? reposPath : legacyPath;
            string raw = TicketFlowTimestampResolver.ReadSharedTextOrEmpty(path);
            if (string.IsNullOrWhiteSpace(raw))
            {
                return registry;
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(raw);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    return registry;
                }
                string qo = GetString(root, "queueOrder");
                registry.QueueOrder = string.Equals(qo, "list", StringComparison.OrdinalIgnoreCase) ? "list" : "rank";

                if (root.TryGetProperty("paths", out JsonElement pathsEl) && pathsEl.ValueKind == JsonValueKind.Object)
                {
                    registry.PortfolioQueueOverride = GetString(pathsEl, "portfolioQueue");
                }

                if (root.TryGetProperty("repos", out JsonElement reposEl) && reposEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement el in reposEl.EnumerateArray())
                    {
                        if (el.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }
                        registry.Repos.Add(new RawRepoRecord
                        {
                            Key = GetString(el, "key"),
                            Path = GetString(el, "path"),
                            Enabled = GetBool(el, "enabled", false),
                            RegistryHold = GetBool(el, "hold", false),
                            Rank = (long)GetDouble(el, "rank", 100)
                        });
                    }
                }
            }
            catch
            {
                // Return best-effort empty registry on malformed JSON.
            }

            return registry;
        }

        private static ParsedQueue ReadQueue(string portfolioRoot, string queueOverride)
        {
            var result = new ParsedQueue();
            string queuePath;
            if (!string.IsNullOrWhiteSpace(queueOverride))
            {
                queuePath = Path.IsPathFullyQualified(queueOverride)
                    ? queueOverride
                    : Path.GetFullPath(Path.Combine(portfolioRoot, queueOverride));
            }
            else
            {
                queuePath = Path.Combine(portfolioRoot, "PORTFOLIO_QUEUE.md");
            }

            string text = TicketFlowTimestampResolver.ReadSharedTextOrEmpty(queuePath);
            if (string.IsNullOrEmpty(text))
            {
                return result;
            }

            long package = -1;
            bool inHold = false;
            int lineNo = 0;
            var activeRows = new List<QueueTicketRecord>();
            var seenActive = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var seenHeld = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            foreach (string rawLine in text.Split(new[] { "\r\n", "\n" }, StringSplitOptions.None))
            {
                lineNo++;
                int hashAt = rawLine.IndexOf('#');
                string comment = hashAt >= 0 ? rawLine.Substring(hashAt + 1) : string.Empty;
                string body = (hashAt >= 0 ? rawLine.Substring(0, hashAt) : rawLine).Trim();
                bool isPinned = !string.IsNullOrEmpty(comment)
                    && Regex.IsMatch(comment, @"\bpin\b", RegexOptions.IgnoreCase);
                if (body.Length == 0)
                {
                    continue;
                }

                if (Regex.IsMatch(body, @"^\d+$"))
                {
                    if (!long.TryParse(body, NumberStyles.None, CultureInfo.InvariantCulture, out package)
                        || package >= PortfolioQueueRow.Unscheduled)
                    {
                        package = PortfolioQueueRow.Unscheduled - 1;
                    }
                    inHold = false;
                    continue;
                }

                if (string.Equals(body, "--", StringComparison.Ordinal))
                {
                    package = PortfolioQueueRow.Unscheduled;
                    inHold = false;
                    continue;
                }

                if (string.Equals(body, "hold", StringComparison.OrdinalIgnoreCase))
                {
                    inHold = true;
                    continue;
                }

                if (HeaderPattern.IsMatch(body))
                {
                    continue;
                }

                string[] parts = Regex.Split(body, @"\s+");
                Match m = RowPattern.Match(parts[0]);
                if (!m.Success)
                {
                    continue;
                }

                string repo = m.Groups["repo"].Value;
                Group idGroup = m.Groups["id"];
                string? id = idGroup.Success && idGroup.Value != "*" ? idGroup.Value : null;

                if (id == null)
                {
                    if (inHold)
                    {
                        result.HeldRepos.Add(repo);
                    }
                    continue;
                }

                string status = string.Empty;
                if (parts.Length > 1)
                {
                    Match sm = StatusPattern.Match(string.Join(" ", parts.Skip(1)));
                    if (sm.Success)
                    {
                        status = sm.Groups["status"].Value;
                    }
                }

                string key = MakeTicketKey(repo, id);
                if (inHold)
                {
                    if (seenHeld.Add(key))
                    {
                        result.HeldTickets.Add(new QueueTicketRecord
                        {
                            Repo = repo,
                            Id = id,
                            Package = package,
                            Line = lineNo,
                            Status = status,
                            IsPinned = isPinned
                        });
                    }
                }
                else
                {
                    if (seenActive.Add(key))
                    {
                        activeRows.Add(new QueueTicketRecord
                        {
                            Repo = repo,
                            Id = id,
                            Package = package,
                            Line = lineNo,
                            Status = status,
                            IsPinned = isPinned
                        });
                    }
                }
            }

            activeRows.Sort((a, b) =>
            {
                int pc = a.Package.CompareTo(b.Package);
                return pc != 0 ? pc : a.Line.CompareTo(b.Line);
            });

            for (int i = 0; i < activeRows.Count; i++)
            {
                activeRows[i].QueuePosition = i + 1;
            }
            result.ActiveTickets = activeRows;
            return result;
        }

        private static void ReadRepoProfile(RawRepoRecord repo)
        {
            string raw = TicketFlowTimestampResolver.ReadSharedTextOrEmpty(Path.Combine(repo.Path, ".sza-profile.json"));
            if (string.IsNullOrWhiteSpace(raw))
            {
                return;
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(raw);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    return;
                }

                if (root.TryGetProperty("paths", out JsonElement pathsEl) && pathsEl.ValueKind == JsonValueKind.Object)
                {
                    string journal = GetString(pathsEl, "journal");
                    if (!string.IsNullOrWhiteSpace(journal))
                    {
                        repo.JournalPath = journal;
                    }
                    string archive = GetString(pathsEl, "journalArchive");
                    if (!string.IsNullOrWhiteSpace(archive))
                    {
                        repo.JournalArchivePath = archive;
                    }
                    string runsDir = GetString(pathsEl, "queueRunsDir");
                    if (!string.IsNullOrWhiteSpace(runsDir))
                    {
                        repo.QueueRunsDir = runsDir;
                    }
                    string leasesDir = GetString(pathsEl, "leasesDir");
                    if (!string.IsNullOrWhiteSpace(leasesDir))
                    {
                        repo.LeasesDir = leasesDir;
                    }
                }

                if (root.TryGetProperty("runner", out JsonElement runEl) && runEl.ValueKind == JsonValueKind.Object)
                {
                    if (runEl.TryGetProperty("idleRunThreshold", out JsonElement thrEl)
                        && thrEl.TryGetInt32(out int thr)
                        && thr >= 1)
                    {
                        repo.IdleThreshold = thr;
                    }
                    if (runEl.TryGetProperty("idleOutcomes", out JsonElement ocEl) && ocEl.ValueKind == JsonValueKind.Array)
                    {
                        var outcomes = new HashSet<string>(StringComparer.Ordinal);
                        foreach (JsonElement item in ocEl.EnumerateArray())
                        {
                            if (item.ValueKind == JsonValueKind.String)
                            {
                                string s = (item.GetString() ?? string.Empty).Trim();
                                if (s.Length > 0)
                                {
                                    outcomes.Add(s);
                                }
                            }
                        }
                        if (outcomes.Count > 0)
                        {
                            if (outcomes.Contains("no-progress") || outcomes.Contains("no-progress-or-claim-lost"))
                            {
                                outcomes.Add("no-progress");
                                outcomes.Add("no-progress-or-claim-lost");
                            }
                            if (outcomes.Contains("timeout"))
                            {
                                outcomes.Add("ceiling-hit");
                            }
                            repo.IdleOutcomes = outcomes;
                        }
                    }
                }
            }
            catch
            {
                // Keep defaults on unreadable .sza-profile.json.
            }
        }

        private static void LoadCatalogFile(
            RawRepoRecord repo,
            string catalogPath,
            bool isArchive,
            Dictionary<string, CatalogTicketRecord> catalogByKey,
            Dictionary<string, Dictionary<string, string>> aliasToCanonicalByRepo)
        {
            // ReadSharedTextOrEmpty reads through TicketLedgerSource.
            string text = TicketFlowTimestampResolver.ReadSharedTextOrEmpty(catalogPath);
            if (string.IsNullOrEmpty(text))
            {
                return;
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

                    string id = GetString(el, "id");
                    if (id.Length == 0)
                    {
                        continue;
                    }

                    string key = MakeTicketKey(repo.Key, id);
                    if (isArchive && catalogByKey.ContainsKey(key))
                    {
                        continue;
                    }

                    string status = GetString(el, "status");
                    if (status.Length == 0 && isArchive)
                    {
                        status = "Archived";
                    }

                    var formerIds = new List<string>();
                    if (el.TryGetProperty("formerIds", out JsonElement fEl) && fEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement item in fEl.EnumerateArray())
                        {
                            if (item.ValueKind == JsonValueKind.String)
                            {
                                string fid = (item.GetString() ?? string.Empty).Trim();
                                if (fid.Length > 0)
                                {
                                    formerIds.Add(fid);
                                }
                            }
                        }
                    }

                    string fileRel = GetString(el, "file");
                    string specPath = fileRel.Length > 0 ? ResolveRepoRelativePath(repo.Path, fileRel) : string.Empty;
                    string statusNote = Regex.Replace(GetString(el, "statusNote"), @"\s*[\r\n]+\s*", " ").Trim();

                    var rec = new CatalogTicketRecord
                    {
                        RepoKey = repo.Key,
                        Id = id,
                        Name = GetString(el, "name"),
                        Title = GetString(el, "title"),
                        Status = status,
                        StatusNote = statusNote,
                        Priority = (int)GetDouble(el, "priority", 0),
                        Complexity = GetScalarString(el, "complexity"),
                        CreatedRaw = GetString(el, "created"),
                        UpdatedRaw = GetString(el, "updated"),
                        SpecPath = specPath,
                        FormerIds = formerIds
                    };

                    if (!catalogByKey.ContainsKey(key))
                    {
                        catalogByKey[key] = rec;
                        if (formerIds.Count > 0)
                        {
                            if (!aliasToCanonicalByRepo.TryGetValue(repo.Key, out var map))
                            {
                                map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                                aliasToCanonicalByRepo[repo.Key] = map;
                            }
                            foreach (string fid in formerIds)
                            {
                                map[fid] = id;
                            }
                        }
                    }
                }
                catch
                {
                    // Skip malformed or half-written catalog JSONL line.
                }
            }
        }

        private List<TicketFlowWorkerRecord> ReadLiveWorkers(
            string portfolioRoot,
            PortfolioStopState stopState,
            DateTimeOffset nowUtc)
        {
            var workers = new List<TicketFlowWorkerRecord>();
            var files = new List<string>();
            string runDir = Path.Combine(portfolioRoot, "run");
            try
            {
                if (Directory.Exists(runDir))
                {
                    files.AddRange(PqFileEngineBridge.ListFiles(runDir, "worker-*.json"));
                }
                if (files.Count == 0 && Directory.Exists(portfolioRoot))
                {
                    files.AddRange(PqFileEngineBridge.ListFiles(portfolioRoot, "worker-*.json"));
                }
            }
            catch
            {
                return workers;
            }

            foreach (string file in files)
            {
                Match match = WorkerFilePattern.Match(Path.GetFileName(file));
                if (!match.Success)
                {
                    continue;
                }

                string raw = TicketFlowTimestampResolver.ReadSharedTextOrEmpty(file);
                if (string.IsNullOrWhiteSpace(raw))
                {
                    continue;
                }

                try
                {
                    using JsonDocument doc = JsonDocument.Parse(raw);
                    JsonElement el = doc.RootElement;
                    if (el.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    int slot = int.Parse(match.Groups[1].Value, CultureInfo.InvariantCulture);
                    int pid = (int)GetDouble(el, "pid", 0);
                    string startedAt = GetString(el, "startedAt");
                    bool alive = _processAliveChecker(pid, startedAt);
                    if (!alive)
                    {
                        continue;
                    }

                    string repo = GetString(el, "repository");
                    string ticket = GetString(el, "ticket");
                    string agent = GetString(el, "agent");
                    if (agent.Length == 0)
                    {
                        agent = GetString(el, "carryAgent");
                    }
                    string model = GetString(el, "model");
                    string title = GetString(el, "title");
                    string sinceRaw = GetString(el, "since");
                    string seenRaw = GetString(el, "seen");

                    string elapsedText = string.Empty;
                    double? elapsedSec = null;
                    DateTimeOffset? sinceDt = TicketFlowTimestampResolver.ParseTimestamp(sinceRaw);
                    if (sinceDt.HasValue)
                    {
                        TimeSpan elapsed = nowUtc.ToUniversalTime() - sinceDt.Value.ToUniversalTime();
                        if (elapsed < TimeSpan.Zero)
                        {
                            elapsed = TimeSpan.Zero;
                        }
                        elapsedSec = elapsed.TotalSeconds;
                        elapsedText = $"{Math.Floor(elapsed.TotalMinutes):00}m {elapsed.Seconds:00}s";
                    }

                    int? seenMinutes = null;
                    DateTimeOffset? seenDt = TicketFlowTimestampResolver.ParseTimestamp(seenRaw.Length > 0 ? seenRaw : sinceRaw);
                    if (seenDt.HasValue)
                    {
                        seenMinutes = Math.Max(0, (int)Math.Floor((nowUtc.ToUniversalTime() - seenDt.Value.ToUniversalTime()).TotalMinutes));
                    }

                    bool isQuiet = seenMinutes.HasValue && seenMinutes.Value >= _quietThresholdMinutes;
                    string target = repo.Length > 0 && ticket.Length > 0 ? string.Concat(repo, ":", ticket) : string.Empty;
                    PortfolioTargetStop? appliedStop = PqStopGrammar.GetApplicableStop(stopState, slot, repo, agent, target);

                    workers.Add(new TicketFlowWorkerRecord
                    {
                        Repository = repo,
                        Ticket = ticket,
                        Title = title,
                        Info = new TicketFlowActiveRobotInfo
                        {
                            Slot = slot,
                            Pid = pid,
                            Agent = agent,
                            Model = model,
                            Elapsed = elapsedText,
                            ElapsedSeconds = elapsedSec,
                            SeenMinutes = seenMinutes,
                            IsQuiet = isQuiet,
                            PendingStopLevel = appliedStop?.Level ?? string.Empty,
                            PendingStopKind = appliedStop?.Kind ?? string.Empty,
                            IsAlive = true,
                            StartedAt = startedAt,
                            Since = sinceRaw,
                            Seen = seenRaw
                        }
                    });
                }
                catch
                {
                    // Skip malformed or half-written worker JSON.
                }
            }

            workers.Sort((a, b) => a.Info.Slot.CompareTo(b.Info.Slot));
            return workers;
        }

        private static PortfolioStopState ReadStopState(string portfolioRoot)
        {
            var state = new PortfolioStopState();
            if (!Directory.Exists(portfolioRoot))
            {
                return state;
            }

            state.Paused = File.Exists(Path.Combine(portfolioRoot, "PAUSE"));
            string[] files;
            try
            {
                files = PqFileEngineBridge.ListFiles(portfolioRoot, "STOP*");
            }
            catch
            {
                return state;
            }

            foreach (string file in files)
            {
                string name = Path.GetFileName(file);
                if (string.Equals(name, "STOP", StringComparison.Ordinal))
                {
                    state.GlobalStopPresent = true;
                    state.GlobalStopLevel = ReadStopFile(file).Level;
                    continue;
                }

                Match mTarget = TargetStopPattern.Match(name);
                if (mTarget.Success)
                {
                    var info = ReadStopFile(file);
                    state.TargetStops.Add(new PortfolioTargetStop
                    {
                        Kind = mTarget.Groups[1].Value,
                        Target = mTarget.Groups[2].Value,
                        Level = info.Level,
                        By = info.By,
                        At = info.At,
                        Reason = info.Reason
                    });
                    continue;
                }

                Match mTicket = TicketStopPattern.Match(name);
                if (mTicket.Success)
                {
                    var info = ReadStopFile(file);
                    state.TargetStops.Add(new PortfolioTargetStop
                    {
                        Kind = "ticket",
                        Target = $"{mTicket.Groups[1].Value}:{mTicket.Groups[2].Value}",
                        Level = info.Level,
                        By = info.By,
                        At = info.At,
                        Reason = info.Reason
                    });
                }
            }

            state.TargetStops.Sort((a, b) =>
            {
                int cmp = string.Compare(a.Kind, b.Kind, StringComparison.Ordinal);
                return cmp != 0 ? cmp : string.Compare(a.Target, b.Target, StringComparison.OrdinalIgnoreCase);
            });
            return state;
        }

        private static (string Level, string By, string At, string Reason) ReadStopFile(string filePath)
        {
            string raw = TicketFlowTimestampResolver.ReadSharedTextOrEmpty(filePath);
            if (!string.IsNullOrWhiteSpace(raw))
            {
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(raw);
                    if (doc.RootElement.ValueKind == JsonValueKind.Object)
                    {
                        JsonElement el = doc.RootElement;
                        string level = GetString(el, "level").ToLowerInvariant();
                        if (!ValidStopLevels.Contains(level))
                        {
                            level = "pass";
                        }
                        return (level, GetString(el, "by"), GetString(el, "at"), GetString(el, "reason"));
                    }
                }
                catch
                {
                    // Fall back to default stop level.
                }
            }
            return ("pass", string.Empty, string.Empty, string.Empty);
        }

        private static QuarantineData ReadQuarantine(string portfolioRoot)
        {
            var data = new QuarantineData();
            string path = Path.Combine(portfolioRoot, "run", "quarantine.json");
            if (!File.Exists(path))
            {
                path = Path.Combine(portfolioRoot, "quarantine.json");
            }
            string raw = TicketFlowTimestampResolver.ReadSharedTextOrEmpty(path);
            if (string.IsNullOrWhiteSpace(raw))
            {
                return data;
            }

            try
            {
                using JsonDocument doc = JsonDocument.Parse(raw);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    return data;
                }
                if (root.TryGetProperty("entries", out JsonElement entriesEl) && entriesEl.ValueKind == JsonValueKind.Object)
                {
                    foreach (JsonProperty prop in entriesEl.EnumerateObject())
                    {
                        if (prop.Value.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }
                        data.Entries[prop.Name] = new QuarantineEntry
                        {
                            NewestLocal = ParseLocalDateTime(GetString(prop.Value, "newest")),
                            SpecHash = GetString(prop.Value, "specHash")
                        };
                    }
                }
                if (root.TryGetProperty("released", out JsonElement relEl) && relEl.ValueKind == JsonValueKind.Object)
                {
                    foreach (JsonProperty prop in relEl.EnumerateObject())
                    {
                        if (prop.Value.ValueKind != JsonValueKind.String)
                        {
                            continue;
                        }
                        DateTime dt = ParseLocalDateTime(prop.Value.GetString() ?? string.Empty);
                        if (dt > DateTime.MinValue)
                        {
                            data.ReleasedCutoffs[prop.Name] = dt;
                        }
                    }
                }
            }
            catch
            {
                // Ignore malformed quarantine.json.
            }

            return data;
        }

        private static bool IsTicketQuarantined(
            QuarantineData quarantine,
            string repoKey,
            string ticketId,
            IReadOnlyList<string> formerIds,
            string specPath)
        {
            QuarantineEntry? entry = null;
            foreach (string id in TicketFlowTimestampResolver.EnumerateCandidateIds(ticketId, formerIds))
            {
                if (quarantine.Entries.TryGetValue(MakeTicketKey(repoKey, id), out QuarantineEntry? hit))
                {
                    entry = hit;
                    break;
                }
            }
            if (entry == null)
            {
                return false;
            }

            DateTime cutoff = DateTime.MinValue;
            foreach (string id in TicketFlowTimestampResolver.EnumerateCandidateIds(ticketId, formerIds))
            {
                if (quarantine.ReleasedCutoffs.TryGetValue(MakeTicketKey(repoKey, id), out DateTime c) && c > cutoff)
                {
                    cutoff = c;
                }
            }

            if (cutoff > DateTime.MinValue && entry.NewestLocal > DateTime.MinValue && cutoff >= entry.NewestLocal)
            {
                return false;
            }
            return !IsSpecOwnerEdited(specPath, entry.NewestLocal, entry.SpecHash);
        }

        private static Dictionary<string, IdleSeries> ReadRepoIdleSeries(RawRepoRecord repo)
        {
            var map = new Dictionary<string, IdleSeries>(StringComparer.OrdinalIgnoreCase);
            string runsDir = ResolveRepoRelativePath(repo.Path, repo.QueueRunsDir);
            if (!Directory.Exists(runsDir))
            {
                return map;
            }

            string[] files;
            try
            {
                files = PqFileEngineBridge.ListFiles(runsDir, "runs-*.jsonl");
            }
            catch
            {
                return map;
            }

            var byId = new Dictionary<string, List<IdleRunRow>>(StringComparer.OrdinalIgnoreCase);
            foreach (string file in files)
            {
                string text = TicketFlowTimestampResolver.ReadSharedTextOrEmpty(file);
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
                        string id = GetString(el, "id");
                        if (id.Length == 0)
                        {
                            continue;
                        }
                        if (!byId.TryGetValue(id, out var list))
                        {
                            list = new List<IdleRunRow>();
                            byId[id] = list;
                        }
                        list.Add(new IdleRunRow
                        {
                            FinishedLocal = ParseLocalDateTime(GetString(el, "finishedAt")),
                            Outcome = GetString(el, "outcome"),
                            Moved = GetBool(el, "moved", false),
                            Progressed = GetBool(el, "progressed", false),
                            StatusBefore = GetString(el, "statusBefore"),
                            StatusAfter = GetString(el, "statusAfter"),
                            SpecHash = GetString(el, "specHash")
                        });
                    }
                    catch
                    {
                        // Skip malformed idle-run lines.
                    }
                }
            }

            foreach (KeyValuePair<string, List<IdleRunRow>> kv in byId)
            {
                List<IdleRunRow> ordered = kv.Value.OrderBy(r => r.FinishedLocal).ToList();
                int count = 0;
                string lastSpecHash = string.Empty;
                DateTime lastFinished = DateTime.MinValue;
                for (int i = ordered.Count - 1; i >= 0; i--)
                {
                    IdleRunRow rec = ordered[i];
                    bool repeatPark = false;
                    if (rec.Moved || rec.Progressed)
                    {
                        if (RepeatParkStatuses.Contains(rec.StatusAfter))
                        {
                            for (int j = i - 1; j >= Math.Max(0, i - 3); j--)
                            {
                                if (ordered[j].StatusBefore == rec.StatusAfter || ordered[j].StatusAfter == rec.StatusAfter)
                                {
                                    repeatPark = true;
                                    break;
                                }
                            }
                        }
                        if (!repeatPark)
                        {
                            break;
                        }
                    }
                    if (!repeatPark && IdleNeutralOutcomes.Contains(rec.Outcome))
                    {
                        continue;
                    }
                    if (!repeatPark && !repo.IdleOutcomes.Contains(rec.Outcome))
                    {
                        break;
                    }
                    if (count == 0)
                    {
                        lastFinished = rec.FinishedLocal;
                        lastSpecHash = rec.SpecHash;
                    }
                    count++;
                }
                map[kv.Key] = new IdleSeries
                {
                    Count = count,
                    LastFinishedLocal = lastFinished,
                    LastSpecHash = lastSpecHash
                };
            }

            return map;
        }

        private static bool TryFindIdleSeries(
            Dictionary<string, IdleSeries> map,
            string ticketId,
            IReadOnlyList<string> formerIds,
            out IdleSeries? series)
        {
            foreach (string id in TicketFlowTimestampResolver.EnumerateCandidateIds(ticketId, formerIds))
            {
                if (map.TryGetValue(id, out IdleSeries? hit))
                {
                    series = hit;
                    return true;
                }
            }
            series = null;
            return false;
        }

        private static bool IsSpecOwnerEdited(string specPath, DateTime finishedLocal, string storedHash)
        {
            if (string.IsNullOrWhiteSpace(specPath) || finishedLocal == DateTime.MinValue)
            {
                return false;
            }
            try
            {
                if (!File.Exists(specPath) || File.GetLastWriteTimeUtc(specPath).ToLocalTime() <= finishedLocal.AddSeconds(IdleLiftGraceSeconds))
                {
                    return false;
                }
                if (!string.IsNullOrWhiteSpace(storedHash))
                {
                    string raw = TicketFlowTimestampResolver.ReadSharedTextOrEmpty(specPath);
                    if (!string.IsNullOrEmpty(raw))
                    {
                        string[] kept = raw
                            .Replace("\r\n", "\n", StringComparison.Ordinal)
                            .Replace("\r", "\n", StringComparison.Ordinal)
                            .Split('\n')
                            .Where(l => !OwnerHashSkipLineRegex.IsMatch(l))
                            .ToArray();
                        string curHash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(string.Join("\n", kept)))).ToLowerInvariant();
                        if (string.Equals(curHash, storedHash, StringComparison.Ordinal))
                        {
                            return false;
                        }
                    }
                }
                return true;
            }
            catch
            {
                return false;
            }
        }

        private static Dictionary<string, int> ComputeFreesCounts(
            Dictionary<string, CatalogTicketRecord> catalogByKey,
            Dictionary<string, Dictionary<string, string>> aliasToCanonicalByRepo)
        {
            var dependents = new Dictionary<string, HashSet<string>>(StringComparer.OrdinalIgnoreCase);
            foreach (CatalogTicketRecord ticket in catalogByKey.Values)
            {
                if (!string.Equals(ticket.Status, "BlockByOtherTask", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                if (string.IsNullOrWhiteSpace(ticket.StatusNote))
                {
                    continue;
                }

                string blockedKey = MakeTicketKey(ticket.RepoKey, ticket.Id);
                foreach (Match bm in BlockerTokenRegex.Matches(ticket.StatusNote))
                {
                    string list = bm.Groups["list"].Value;
                    foreach (Match om in BlockerOneRegex.Matches(list))
                    {
                        string bRepo = om.Groups["k"].Success ? om.Groups["k"].Value : ticket.RepoKey;
                        string bId = ResolveAlias(aliasToCanonicalByRepo, bRepo, om.Groups["i"].Value);
                        string bKey = MakeTicketKey(bRepo, bId);
                        if (string.Equals(bKey, blockedKey, StringComparison.OrdinalIgnoreCase))
                        {
                            continue;
                        }
                        if (!dependents.TryGetValue(bKey, out var set))
                        {
                            set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                            dependents[bKey] = set;
                        }
                        set.Add(blockedKey);
                    }
                }
            }

            var counts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            foreach (string seed in dependents.Keys)
            {
                var visited = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { seed };
                var stack = new Stack<string>();
                stack.Push(seed);
                while (stack.Count > 0)
                {
                    string cur = stack.Pop();
                    if (!dependents.TryGetValue(cur, out var nextSet))
                    {
                        continue;
                    }
                    foreach (string next in nextSet)
                    {
                        if (visited.Add(next))
                        {
                            stack.Push(next);
                        }
                    }
                }
                counts[seed] = Math.Max(0, visited.Count - 1);
            }
            return counts;
        }

        private static string ResolveAlias(
            Dictionary<string, Dictionary<string, string>> aliasToCanonicalByRepo,
            string repoKey,
            string ticketId)
        {
            if (aliasToCanonicalByRepo.TryGetValue(repoKey, out var map)
                && map.TryGetValue(ticketId, out string? canonical))
            {
                return canonical;
            }
            return ticketId;
        }

        private static string PickStatus(string? catalogStatus, string? queueStatus)
        {
            if (!string.IsNullOrWhiteSpace(catalogStatus))
            {
                return catalogStatus.Trim();
            }
            return (queueStatus ?? string.Empty).Trim();
        }

        private static string MakeTicketKey(string repoKey, string ticketId)
        {
            return string.Concat((repoKey ?? string.Empty).Trim(), ":", (ticketId ?? string.Empty).Trim());
        }

        private static string ResolveRepoRelativePath(string repoPath, string relOrAbs)
        {
            string norm = relOrAbs.Replace('/', Path.DirectorySeparatorChar);
            return Path.IsPathRooted(norm) ? Path.GetFullPath(norm) : Path.GetFullPath(Path.Combine(repoPath, norm));
        }

        private static bool IsStateOwnerAlive(int pid, string startedAt)
        {
            if (pid <= 0)
            {
                return false;
            }
            try
            {
                using Process proc = Process.GetProcessById(pid);
                if (proc.HasExited)
                {
                    return false;
                }
                if (string.IsNullOrWhiteSpace(startedAt))
                {
                    return true;
                }
                string actual = proc.StartTime.ToUniversalTime().ToString("o", CultureInfo.InvariantCulture);
                return string.Equals(actual, startedAt, StringComparison.Ordinal);
            }
            catch
            {
                return false;
            }
        }

        private static DateTime ParseLocalDateTime(string raw)
        {
            if (!string.IsNullOrWhiteSpace(raw)
                && DateTime.TryParse(raw, CultureInfo.InvariantCulture, DateTimeStyles.None, out DateTime dt))
            {
                return dt;
            }
            return DateTime.MinValue;
        }

        private static string GetString(JsonElement obj, string name)
        {
            if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(name, out JsonElement val))
            {
                return string.Empty;
            }
            return val.ValueKind == JsonValueKind.String ? (val.GetString() ?? string.Empty).Trim() : string.Empty;
        }

        private static string GetScalarString(JsonElement obj, string name)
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

        private static bool GetBool(JsonElement obj, string name, bool defaultValue)
        {
            if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(name, out JsonElement val))
            {
                return defaultValue;
            }
            return val.ValueKind switch
            {
                JsonValueKind.True => true,
                JsonValueKind.False => false,
                _ => defaultValue
            };
        }

        private static double GetDouble(JsonElement obj, string name, double defaultValue)
        {
            if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(name, out JsonElement val))
            {
                return defaultValue;
            }
            if (val.ValueKind == JsonValueKind.Number && val.TryGetDouble(out double d))
            {
                return d;
            }
            return defaultValue;
        }

        private sealed class ParsedRegistry
        {
            public string QueueOrder { get; set; } = "rank";
            public string PortfolioQueueOverride { get; set; } = string.Empty;
            public List<RawRepoRecord> Repos { get; } = new List<RawRepoRecord>();
        }

        private sealed class RawRepoRecord
        {
            public string Key { get; set; } = string.Empty;
            public string Path { get; set; } = string.Empty;
            public bool Enabled { get; set; }
            public bool RegistryHold { get; set; }
            public long Rank { get; set; } = 100;
            public string JournalPath { get; set; } = DefaultJournalPath;
            public string JournalArchivePath { get; set; } = DefaultJournalArchivePath;
            public string QueueRunsDir { get; set; } = DefaultQueueRunsDir;
            public string LeasesDir { get; set; } = DefaultLeasesDir;
            public int IdleThreshold { get; set; } = DefaultIdleThreshold;
            public HashSet<string> IdleOutcomes { get; set; } = new HashSet<string>(DefaultIdleOutcomes, StringComparer.Ordinal);
        }

        private sealed class ParsedQueue
        {
            public List<QueueTicketRecord> ActiveTickets { get; set; } = new List<QueueTicketRecord>();
            public List<QueueTicketRecord> HeldTickets { get; } = new List<QueueTicketRecord>();
            public HashSet<string> HeldRepos { get; } = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        }

        private sealed class QueueTicketRecord
        {
            public string Repo { get; set; } = string.Empty;
            public string Id { get; set; } = string.Empty;
            public long Package { get; set; }
            public int Line { get; set; }
            public int QueuePosition { get; set; }
            public string Status { get; set; } = string.Empty;
            public bool IsPinned { get; set; }
        }

        private sealed class CatalogTicketRecord
        {
            public string RepoKey { get; init; } = string.Empty;
            public string Id { get; init; } = string.Empty;
            public string Name { get; init; } = string.Empty;
            public string Title { get; init; } = string.Empty;
            public string Status { get; init; } = string.Empty;
            public string StatusNote { get; init; } = string.Empty;
            public int Priority { get; init; }
            public string Complexity { get; init; } = string.Empty;
            public string CreatedRaw { get; init; } = string.Empty;
            public string UpdatedRaw { get; init; } = string.Empty;
            public string SpecPath { get; init; } = string.Empty;
            public IReadOnlyList<string> FormerIds { get; init; } = Array.Empty<string>();
        }

        private sealed class TicketFlowWorkerRecord
        {
            public string Repository { get; init; } = string.Empty;
            public string Ticket { get; init; } = string.Empty;
            public string Title { get; init; } = string.Empty;
            public TicketFlowActiveRobotInfo Info { get; init; } = new TicketFlowActiveRobotInfo();
        }

        private sealed class QuarantineData
        {
            public Dictionary<string, QuarantineEntry> Entries { get; } =
                new Dictionary<string, QuarantineEntry>(StringComparer.OrdinalIgnoreCase);
            public Dictionary<string, DateTime> ReleasedCutoffs { get; } =
                new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
        }

        private sealed class QuarantineEntry
        {
            public DateTime NewestLocal { get; init; } = DateTime.MinValue;
            public string SpecHash { get; init; } = string.Empty;
        }

        private sealed class IdleRunRow
        {
            public DateTime FinishedLocal { get; init; }
            public string Outcome { get; init; } = string.Empty;
            public bool Moved { get; init; }
            public bool Progressed { get; init; }
            public string StatusBefore { get; init; } = string.Empty;
            public string StatusAfter { get; init; } = string.Empty;
            public string SpecHash { get; init; } = string.Empty;
        }

        private sealed class IdleSeries
        {
            public int Count { get; init; }
            public DateTime LastFinishedLocal { get; init; } = DateTime.MinValue;
            public string LastSpecHash { get; init; } = string.Empty;
        }
    }
}
