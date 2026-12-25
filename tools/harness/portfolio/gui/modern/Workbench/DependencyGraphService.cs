#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using PQShell.Modern.Data;

namespace PQShell.Modern.Workbench
{
    /// <summary>
    /// Constructs the active cross-project blocker graph via non-locking shared reads of
    /// <c>repos.json</c>/<c>registry.json</c>, <c>PORTFOLIO_QUEUE.md</c>, per-repo
    /// <c>spec-catalog.jsonl</c>, and spec blocker tokens matching <c>lib/queue-order.ps1</c>,
    /// <c>lib/inbox.ps1</c>, <c>_blocker-links.ps1</c>, and <c>_status-sets.ps1</c>.
    /// </summary>
    public sealed class DependencyGraphService
    {
        private const string DefaultSpecsDir = "PLAN";
        private const string DefaultArchiveDir = "PLAN/DONE";
        private const string DefaultJournalPath = "PLAN/spec-catalog.jsonl";
        private const string DefaultTicketIdPattern = @"^[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*$";

        private static readonly HashSet<string> ReleaseReadyStatuses = new HashSet<string>(
            new[] { "Implemented", "Verified", "BlockNeedUserTest" },
            StringComparer.Ordinal);

        private static readonly Regex FenceLinePattern = new Regex(
            @"^\s*(`{3,}|~{3,})",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex DependsOnPattern = new Regex(
            @"(?m)\*\*Depends on:\*\*[ \t]*(?<v>[^\r\n]*(?:\r?\n(?![ \t]*(?:\r?$|#|\*\*|[-*+][ \t]|\||>))[^\r\n]*)*)",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex DependsOnListPattern = new Regex(
            @"(?m)\*\*Depends on:\*\*[ \t]*\r?\n(?:[ \t]*\r?\n)*(?<v>(?:[ \t]*[-*+][ \t][^\r\n]*(?:\r?\n|$))+)",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private const string BlockerItemPattern = @"(?:[A-Za-z][A-Za-z0-9-]*:)?[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*";
        private const string BlockerSepPattern = @"\**(?:[ \t]*(?:[,;+&]|\band\b)[ \t]*(?:\r?\n[ \t]*)?|[ \t]+)\**";
        private static readonly string BlockerListPattern = BlockerItemPattern + "(?:" + BlockerSepPattern + BlockerItemPattern + ")*";

        private static readonly Regex BlockerTokenRegex = new Regex(
            @"(?i)(?<![`<])(?:Blocker|Блокер)\s*:\s*\**\s*(?<list>" + BlockerListPattern + ")",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex BlockerOneRegex = new Regex(
            @"(?<![A-Za-z0-9_:-])(?:(?<k>[A-Za-z][A-Za-z0-9-]*):)?(?<i>[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex Section10Regex = new Regex(
            @"(?ms)^##\s+10\.[^\n]*\n(?<body>.+?)(?:\r?\n##\s|\z)",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex WaitUntilRegex = new Regex(
            @"(?mi)^(?:\*\*)?Wait until:(?:\*\*)?[ \t]*(?<mode>implemented|published)\b",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex TacticalPhasesRegex = new Regex(
            @"(?m)^\*\*Phases:\*\*\s*(?<done>\d+)\s*/\s*(?<total>\d+)\s*done",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex PinCommentRegex = new Regex(
            @"(?:^|\s)#\s*pin\b",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex QueueRowRegex = new Regex(
            @"^(?<repo>[a-z][a-z0-9-]*)(?::(?<id>\*|[^\s:#_]+)(?:_[^\s#]*)?)?$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex QueueHeaderRegex = new Regex(
            @"^ticket\s+changed\s+status$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private static readonly Regex AnyQualifiedRefRegex = new Regex(
            @"(?<![A-Za-z0-9_:-])(?<k>[A-Za-z][A-Za-z0-9-]*):(?<i>[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        public DependencyGraphSnapshot BuildFromPortfolio(
            string portfolioRoot,
            DependencyGraphFilter? filter = null,
            DependencyGraphEnrichment? enrichment = null)
        {
            var effectiveFilter = filter ?? new DependencyGraphFilter();
            var skippedRepos = new List<string>();
            var repos = new List<DependencyGraphRepoInput>();
            var tickets = new List<DependencyGraphTicketInput>();
            var queueHolds = new List<DependencyGraphQueueHold>();
            var pinnedKeys = new HashSet<string>(StringComparer.Ordinal);

            if (string.IsNullOrWhiteSpace(portfolioRoot) || !Directory.Exists(portfolioRoot))
            {
                return new DependencyGraphSnapshot
                {
                    CapturedAtUtc = DateTimeOffset.UtcNow,
                    SkippedRepos = string.IsNullOrWhiteSpace(portfolioRoot)
                        ? Array.Empty<string>()
                        : new[] { portfolioRoot }
                };
            }

            string fullRoot = Path.GetFullPath(portfolioRoot);
            ReadRegistryRepos(fullRoot, repos);
            ReadQueueMetadata(fullRoot, pinnedKeys, queueHolds);

            var repoProfiles = new Dictionary<string, RepoProfilePaths>(StringComparer.Ordinal);
            foreach (DependencyGraphRepoInput repo in repos)
            {
                if (string.IsNullOrWhiteSpace(repo.Path) || !Directory.Exists(repo.Path))
                {
                    skippedRepos.Add($"{repo.Key} - folder missing");
                    continue;
                }

                try
                {
                    RepoProfilePaths profile = ReadRepoProfile(repo);
                    repoProfiles[repo.Key] = profile;
                    string ledgerPath = ResolveRepoRelativePath(repo.Path, profile.JournalPath);
                    if (!File.Exists(ledgerPath))
                    {
                        skippedRepos.Add($"{repo.Key} - ledger missing");
                        continue;
                    }

                    ReadLedgerTickets(repo, profile, ledgerPath, pinnedKeys, tickets);
                }
                catch (Exception ex)
                {
                    skippedRepos.Add($"{repo.Key} - {ex.Message}");
                }
            }

            // Lazy spec text loader for open tickets and referenced blockers only.
            var specCache = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            var tacticalCache = new Dictionary<string, (int Done, int Total)?>(StringComparer.OrdinalIgnoreCase);

            string LoadSpec(DependencyGraphTicketInput t)
            {
                if (!string.IsNullOrEmpty(t.SpecText)) return t.SpecText;
                if (string.IsNullOrWhiteSpace(t.SpecPath)) return string.Empty;
                if (specCache.TryGetValue(t.SpecPath, out string? cached)) return cached;
                string text = ReadSharedTextOrEmpty(t.SpecPath);
                specCache[t.SpecPath] = text;
                t.SpecText = text;
                return text;
            }

            (int Done, int Total)? LoadTacticalPhases(DependencyGraphTicketInput t)
            {
                if (t.TacticalPhasesDone.HasValue && t.TacticalPhasesTotal.HasValue)
                {
                    return (t.TacticalPhasesDone.Value, t.TacticalPhasesTotal.Value);
                }
                if (string.IsNullOrWhiteSpace(t.SpecPath)) return null;
                if (tacticalCache.TryGetValue(t.SpecPath, out var cached)) return cached;

                (int Done, int Total)? parsed = ReadTacticalPhaseCounter(t.SpecPath);
                tacticalCache[t.SpecPath] = parsed;
                if (parsed.HasValue)
                {
                    t.TacticalPhasesDone = parsed.Value.Done;
                    t.TacticalPhasesTotal = parsed.Value.Total;
                }
                return parsed;
            }

            // Preload spec text only for open tickets (never scanning thousands of archived/completed tickets).
            var ticketsByKey = new Dictionary<string, DependencyGraphTicketInput>(StringComparer.Ordinal);
            var idAliasesByRepo = new Dictionary<string, Dictionary<string, string>>(StringComparer.Ordinal);
            foreach (DependencyGraphTicketInput t in tickets)
            {
                string key = MakeKey(t.RepoKey, t.TicketId);
                ticketsByKey[key] = t;
                RegisterAliases(idAliasesByRepo, t);

                if (IsOpenTicket(t.Status) || effectiveFilter.IncludeArchivedOrReleased)
                {
                    LoadSpec(t);
                }
            }

            // Resolve tactical phases lazily only for blockers actually referenced by an edge.
            return BuildInternal(
                repos,
                tickets,
                queueHolds,
                effectiveFilter,
                enrichment,
                skippedRepos,
                t => LoadSpec(t),
                t => LoadTacticalPhases(t));
        }

        public DependencyGraphSnapshot BuildFromInputs(
            IEnumerable<DependencyGraphRepoInput> repos,
            IEnumerable<DependencyGraphTicketInput> tickets,
            IEnumerable<DependencyGraphQueueHold>? queueHolds = null,
            DependencyGraphFilter? filter = null,
            DependencyGraphEnrichment? enrichment = null,
            IReadOnlyList<string>? skippedRepos = null)
        {
            var repoList = repos?.ToList() ?? new List<DependencyGraphRepoInput>();
            var ticketList = tickets?.ToList() ?? new List<DependencyGraphTicketInput>();
            var holdList = queueHolds?.ToList() ?? new List<DependencyGraphQueueHold>();

            return BuildInternal(
                repoList,
                ticketList,
                holdList,
                filter ?? new DependencyGraphFilter(),
                enrichment,
                skippedRepos ?? Array.Empty<string>(),
                t => t.SpecText ?? string.Empty,
                t => (t.TacticalPhasesDone.HasValue && t.TacticalPhasesTotal.HasValue)
                    ? (t.TacticalPhasesDone.Value, t.TacticalPhasesTotal.Value)
                    : null);
        }

        private DependencyGraphSnapshot BuildInternal(
            IReadOnlyList<DependencyGraphRepoInput> repos,
            IReadOnlyList<DependencyGraphTicketInput> tickets,
            IReadOnlyList<DependencyGraphQueueHold> queueHolds,
            DependencyGraphFilter filter,
            DependencyGraphEnrichment? enrichment,
            IReadOnlyList<string> skippedRepos,
            Func<DependencyGraphTicketInput, string> specTextLoader,
            Func<DependencyGraphTicketInput, (int Done, int Total)?> tacticalCounterLoader)
        {
            var reposByKey = new Dictionary<string, DependencyGraphRepoInput>(StringComparer.Ordinal);
            var idMatchersByRepo = new Dictionary<string, Regex>(StringComparer.Ordinal);
            foreach (DependencyGraphRepoInput repo in repos)
            {
                if (string.IsNullOrWhiteSpace(repo.Key)) continue;
                reposByKey[repo.Key] = repo;
                idMatchersByRepo[repo.Key] = CompileTicketIdRegex(repo);
            }

            var ticketsByKey = new Dictionary<string, DependencyGraphTicketInput>(StringComparer.Ordinal);
            var aliasesByRepo = new Dictionary<string, Dictionary<string, string>>(StringComparer.Ordinal);
            foreach (DependencyGraphTicketInput t in tickets)
            {
                if (string.IsNullOrWhiteSpace(t.RepoKey) || string.IsNullOrWhiteSpace(t.TicketId)) continue;
                string key = MakeKey(t.RepoKey, t.TicketId);
                ticketsByKey[key] = t;
                RegisterAliases(aliasesByRepo, t);
            }

            // Parse optional enrichments (dry-run & inbox JSON).
            var dryRunByKey = new Dictionary<string, PortfolioWalkRow>(StringComparer.Ordinal);
            if (enrichment?.DryRun != null)
            {
                foreach (PortfolioWalkRow row in enrichment.DryRun.Rows)
                {
                    if (!string.IsNullOrWhiteSpace(row.Repo) && !string.IsNullOrWhiteSpace(row.Id))
                    {
                        dryRunByKey[MakeKey(row.Repo, row.Id)] = row;
                    }
                }
            }

            var inboxHeldReasons = new Dictionary<string, string>(StringComparer.Ordinal);
            if (!string.IsNullOrWhiteSpace(enrichment?.InboxJson))
            {
                ParseInboxHeldReasons(enrichment!.InboxJson!, inboxHeldReasons);
            }

            // Build active unreleased edges (blocker -> dependent).
            var edgeMap = new Dictionary<(string Blocker, string Dependent), DependencyGraphEdge>();
            var activeReferencedKeys = new HashSet<string>(StringComparer.Ordinal);
            var allNodeRecords = new Dictionary<string, DependencyGraphTicketInput>(StringComparer.Ordinal);
            foreach (var kv in ticketsByKey) allNodeRecords[kv.Key] = kv.Value;

            foreach (DependencyGraphTicketInput ticket in tickets)
            {
                string depKey = MakeKey(ticket.RepoKey, ticket.TicketId);
                bool open = IsOpenTicket(ticket.Status);
                if (!open && !filter.IncludeArchivedOrReleased)
                {
                    continue;
                }

                string rawSpec = specTextLoader(ticket);
                string spec = StripFencedCodeBlocks(rawSpec);
                string waitFor = ExtractWaitFor(spec);
                Regex idRegex = idMatchersByRepo.TryGetValue(ticket.RepoKey, out Regex? compiled)
                    ? compiled
                    : CompileTicketIdRegex(null);

                var rawBlockers = ExtractAllBlockers(ticket.RepoKey, ticket.TicketId, ticket.FormerIds, spec, ticket.StatusNote, idRegex);
                foreach ((string bRepo, string bId, string sourceToken) in rawBlockers)
                {
                    string canonicalId = ResolveCanonicalId(aliasesByRepo, bRepo, bId);
                    string blockerKey = MakeKey(bRepo, canonicalId);
                    if (string.Equals(blockerKey, depKey, StringComparison.Ordinal))
                    {
                        continue;
                    }

                    if (!allNodeRecords.TryGetValue(blockerKey, out DependencyGraphTicketInput? blockerTicket))
                    {
                        // Referenced blocker missing or unreadable: keep visible so the wait is honest.
                        if (!reposByKey.ContainsKey(bRepo))
                        {
                            continue;
                        }
                        blockerTicket = new DependencyGraphTicketInput
                        {
                            RepoKey = bRepo,
                            TicketId = canonicalId,
                            Status = "unknown",
                            IsUnreadable = true
                        };
                        allNodeRecords[blockerKey] = blockerTicket;
                    }
                    else
                    {
                        var phases = tacticalCounterLoader(blockerTicket);
                        if (IsBlockerReleased(blockerTicket.Status, waitFor, blockerTicket.HasPublishedShipment, phases))
                        {
                            continue;
                        }
                    }

                    activeReferencedKeys.Add(blockerKey);
                    activeReferencedKeys.Add(depKey);
                    var ek = (blockerKey, depKey);
                    if (!edgeMap.ContainsKey(ek))
                    {
                        edgeMap[ek] = new DependencyGraphEdge
                        {
                            BlockerKey = blockerKey,
                            DependentKey = depKey,
                            IsCrossProject = !string.Equals(bRepo, ticket.RepoKey, StringComparison.Ordinal),
                            SourceToken = sourceToken
                        };
                    }
                }
            }

            // Compute ExcludedCompletedCount (archived/release-ready tickets not kept active).
            int excludedCompleted = 0;
            foreach (DependencyGraphTicketInput t in tickets)
            {
                string key = MakeKey(t.RepoKey, t.TicketId);
                if (!IsOpenTicket(t.Status) && !activeReferencedKeys.Contains(key) && !filter.IncludeArchivedOrReleased)
                {
                    excludedCompleted++;
                }
            }

            // Select full active candidate set before user filter scoping.
            var fullCandidateKeys = new HashSet<string>(activeReferencedKeys, StringComparer.Ordinal);
            bool hasSearch = !string.IsNullOrWhiteSpace(filter.SearchQuery);
            if (filter.IncludeIsolatedOpenTickets || hasSearch)
            {
                foreach (DependencyGraphTicketInput t in tickets)
                {
                    string key = MakeKey(t.RepoKey, t.TicketId);
                    bool open = IsOpenTicket(t.Status);
                    if (open || filter.IncludeArchivedOrReleased)
                    {
                        fullCandidateKeys.Add(key);
                    }
                }
            }

            // Build node objects and compute held reasons over full active edges first.
            var nodesByKey = new Dictionary<string, DependencyGraphNode>(StringComparer.Ordinal);
            foreach (string key in fullCandidateKeys)
            {
                DependencyGraphTicketInput rec = allNodeRecords[key];
                dryRunByKey.TryGetValue(key, out PortfolioWalkRow? walk);
                string title = !string.IsNullOrWhiteSpace(rec.Title)
                    ? rec.Title
                    : (!string.IsNullOrWhiteSpace(walk?.Title) ? walk!.Title : rec.Name);

                string holdReason = ComputeHoldReason(rec.RepoKey, rec.TicketId, reposByKey, queueHolds);
                if (string.IsNullOrEmpty(holdReason) && inboxHeldReasons.TryGetValue(key, out string? inboxWhy))
                {
                    holdReason = inboxWhy;
                }

                bool isArchived = string.Equals(rec.Status, "Archived", StringComparison.OrdinalIgnoreCase);
                bool isOpen = IsOpenTicket(rec.Status);

                nodesByKey[key] = new DependencyGraphNode
                {
                    Key = key,
                    RepoKey = rec.RepoKey,
                    TicketId = rec.TicketId,
                    Title = title ?? string.Empty,
                    Status = rec.Status ?? string.Empty,
                    StatusNote = rec.StatusNote ?? string.Empty,
                    SpecPath = rec.SpecPath ?? string.Empty,
                    FormerIds = rec.FormerIds ?? Array.Empty<string>(),
                    IsOpen = isOpen,
                    IsArchived = isArchived,
                    IsUnreadable = rec.IsUnreadable,
                    IsPinned = rec.IsPinned || (walk?.Pinned ?? false),
                    IsHeld = holdReason.Length > 0 || (walk?.Held ?? false),
                    HoldReason = holdReason.Length > 0 ? holdReason : ((walk?.Held ?? false) ? "queue hold" : string.Empty),
                    DryRunState = walk?.State ?? string.Empty,
                    DryRunStateText = walk?.StateText ?? string.Empty
                };
            }

            var fullEdges = edgeMap.Values
                .Where(e => nodesByKey.ContainsKey(e.BlockerKey) && nodesByKey.ContainsKey(e.DependentKey))
                .OrderBy(e => e.BlockerKey, StringComparer.Ordinal)
                .ThenBy(e => e.DependentKey, StringComparer.Ordinal)
                .ToList();

            // Populate analytics on the full active candidate graph (so counts remain accurate under filters).
            var fullCycles = ComputeGraphAnalytics(nodesByKey, fullEdges);

            // Apply filter scoping.
            var keptKeys = FilterNodeKeys(nodesByKey, fullEdges, filter);
            var finalNodes = keptKeys
                .Select(k => nodesByKey[k])
                .OrderBy(n => n.Key, StringComparer.Ordinal)
                .ToList();

            var finalEdges = fullEdges
                .Where(e => keptKeys.Contains(e.BlockerKey) && keptKeys.Contains(e.DependentKey))
                .ToList();

            var finalCycles = fullCycles
                .Where(c => c.Members.Any(m => keptKeys.Contains(m)))
                .ToList();

            var topRoots = finalNodes
                .Where(n => n.IsChainRoot && n.UnblocksCount > 0)
                .OrderByDescending(n => n.UnblocksCount)
                .ThenByDescending(n => n.CrossProjectUnblocksCount)
                .ThenByDescending(n => n.IsHeldBlocker)
                .ThenBy(n => n.Key, StringComparer.Ordinal)
                .Select(n => new DependencyGraphRootSummary
                {
                    Key = n.Key,
                    RepoKey = n.RepoKey,
                    TicketId = n.TicketId,
                    Title = n.Title,
                    Status = n.Status,
                    UnblocksCount = n.UnblocksCount,
                    CrossProjectUnblocksCount = n.CrossProjectUnblocksCount,
                    IsHeldBlocker = n.IsHeldBlocker,
                    IsHeldBlockingOtherProjects = n.IsHeldBlockingOtherProjects,
                    HoldReason = n.HoldReason,
                    HeldBadge = n.HeldBadge,
                    IsInCycle = n.IsInCycle
                })
                .ToList();

            var heldBlockers = finalNodes
                .Where(n => n.IsHeldBlocker)
                .OrderByDescending(n => n.CrossProjectUnblocksCount)
                .ThenByDescending(n => n.UnblocksCount)
                .ThenBy(n => n.Key, StringComparer.Ordinal)
                .ToList();

            var availableProjects = repos
                .Select(r => r.Key)
                .Concat(finalNodes.Select(n => n.RepoKey))
                .Where(k => !string.IsNullOrWhiteSpace(k))
                .Distinct(StringComparer.Ordinal)
                .OrderBy(k => k, StringComparer.Ordinal)
                .ToList();

            return new DependencyGraphSnapshot
            {
                CapturedAtUtc = DateTimeOffset.UtcNow,
                Nodes = finalNodes,
                Edges = finalEdges,
                TopRoots = topRoots,
                HeldBlockers = heldBlockers,
                Cycles = finalCycles,
                AvailableProjects = availableProjects,
                SkippedRepos = skippedRepos,
                TotalScannedTickets = tickets.Count,
                ExcludedCompletedCount = excludedCompleted
            };
        }

        private static List<DependencyGraphCycle> ComputeGraphAnalytics(
            Dictionary<string, DependencyGraphNode> nodesByKey,
            List<DependencyGraphEdge> edges)
        {
            var keys = nodesByKey.Keys.OrderBy(k => k, StringComparer.Ordinal).ToList();
            int n = keys.Count;
            var indexByKey = new Dictionary<string, int>(n, StringComparer.Ordinal);
            for (int i = 0; i < n; i++) indexByKey[keys[i]] = i;

            var dependents = new List<int>[n];
            var blockers = new List<int>[n];
            var dependentEdgeList = new List<DependencyGraphEdge>[n];
            for (int i = 0; i < n; i++)
            {
                dependents[i] = new List<int>();
                blockers[i] = new List<int>();
                dependentEdgeList[i] = new List<DependencyGraphEdge>();
            }

            foreach (DependencyGraphEdge edge in edges)
            {
                int b = indexByKey[edge.BlockerKey];
                int d = indexByKey[edge.DependentKey];
                dependents[b].Add(d);
                blockers[d].Add(b);
                dependentEdgeList[b].Add(edge);
            }

            // Populate direct links on nodes.
            for (int i = 0; i < n; i++)
            {
                DependencyGraphNode node = nodesByKey[keys[i]];
                node.DirectBlockers = blockers[i].Select(idx => keys[idx]).OrderBy(k => k, StringComparer.Ordinal).ToArray();
                node.DirectDependents = dependents[i].Select(idx => keys[idx]).OrderBy(k => k, StringComparer.Ordinal).ToArray();
            }

            // Iterative Tarjan SCC.
            int[] comp = ComputeTarjanScc(n, dependents);
            var compMembers = new Dictionary<int, List<int>>();
            for (int i = 0; i < n; i++)
            {
                if (!compMembers.TryGetValue(comp[i], out List<int>? list))
                {
                    list = new List<int>();
                    compMembers[comp[i]] = list;
                }
                list.Add(i);
            }

            var cycles = new List<DependencyGraphCycle>();
            foreach (var kv in compMembers.OrderBy(p => p.Value.Min()))
            {
                List<int> members = kv.Value;
                bool isCycle = members.Count > 1;
                if (!isCycle && members.Count == 1)
                {
                    int only = members[0];
                    isCycle = dependents[only].Contains(only);
                }
                if (!isCycle) continue;

                var memberSet = new HashSet<int>(members);
                foreach (int m in members)
                {
                    nodesByKey[keys[m]].IsInCycle = true;
                    foreach (DependencyGraphEdge edge in dependentEdgeList[m])
                    {
                        if (memberSet.Contains(indexByKey[edge.DependentKey]))
                        {
                            edge.IsCyclic = true;
                        }
                    }
                }

                List<string> memberKeys = members.Select(idx => keys[idx]).OrderBy(k => k, StringComparer.Ordinal).ToList();
                List<string> cyclePath = ExtractCyclePath(members, dependents, keys);
                cycles.Add(new DependencyGraphCycle
                {
                    Members = memberKeys,
                    Path = cyclePath
                });
            }

            // Transitive downstream unblock counts (BFS per node, excluding self).
            for (int i = 0; i < n; i++)
            {
                if (dependents[i].Count == 0) continue;
                var seen = new HashSet<int>();
                var queue = new Queue<int>();
                foreach (int d in dependents[i])
                {
                    if (d != i && seen.Add(d)) queue.Enqueue(d);
                }
                while (queue.Count > 0)
                {
                    int curr = queue.Dequeue();
                    foreach (int next in dependents[curr])
                    {
                        if (next != i && seen.Add(next)) queue.Enqueue(next);
                    }
                }

                string ownRepo = nodesByKey[keys[i]].RepoKey;
                int crossCount = 0;
                foreach (int reached in seen)
                {
                    if (!string.Equals(nodesByKey[keys[reached]].RepoKey, ownRepo, StringComparison.Ordinal))
                    {
                        crossCount++;
                    }
                }

                nodesByKey[keys[i]].UnblocksCount = seen.Count;
                nodesByKey[keys[i]].CrossProjectUnblocksCount = crossCount;
            }

            // Chain root: unblocks at least 1 downstream ticket and has zero non-cyclic upstream blockers.
            for (int i = 0; i < n; i++)
            {
                DependencyGraphNode node = nodesByKey[keys[i]];
                if (node.UnblocksCount <= 0)
                {
                    node.IsChainRoot = false;
                    continue;
                }
                bool hasExternalUpstream = false;
                foreach (int b in blockers[i])
                {
                    if (comp[b] != comp[i])
                    {
                        hasExternalUpstream = true;
                        break;
                    }
                }
                node.IsChainRoot = !hasExternalUpstream;
            }

            return cycles;
        }

        private static int[] ComputeTarjanScc(int n, List<int>[] next)
        {
            int index = 0;
            int nComp = 0;
            var order = new int[n];
            var low = new int[n];
            var comp = new int[n];
            var onStack = new bool[n];
            for (int i = 0; i < n; i++)
            {
                order[i] = -1;
                comp[i] = -1;
            }

            var stack = new Stack<int>();
            for (int root = 0; root < n; root++)
            {
                if (order[root] >= 0) continue;
                var frames = new Stack<(int Node, int ChildIdx)>();
                frames.Push((root, 0));
                order[root] = index;
                low[root] = index;
                index++;
                stack.Push(root);
                onStack[root] = true;

                while (frames.Count > 0)
                {
                    (int v, int ci) = frames.Pop();
                    List<int> children = next[v];
                    if (ci < children.Count)
                    {
                        frames.Push((v, ci + 1));
                        int w = children[ci];
                        if (order[w] < 0)
                        {
                            order[w] = index;
                            low[w] = index;
                            index++;
                            stack.Push(w);
                            onStack[w] = true;
                            frames.Push((w, 0));
                        }
                        else if (onStack[w])
                        {
                            low[v] = Math.Min(low[v], order[w]);
                        }
                        continue;
                    }

                    if (frames.Count > 0)
                    {
                        int p = frames.Peek().Node;
                        low[p] = Math.Min(low[p], low[v]);
                    }

                    if (low[v] == order[v])
                    {
                        while (true)
                        {
                            int w = stack.Pop();
                            onStack[w] = false;
                            comp[w] = nComp;
                            if (w == v) break;
                        }
                        nComp++;
                    }
                }
            }
            return comp;
        }

        private static List<string> ExtractCyclePath(List<int> members, List<int>[] dependents, List<string> keys)
        {
            var memberSet = new HashSet<int>(members);
            int start = members.OrderBy(i => keys[i], StringComparer.Ordinal).First();

            if (dependents[start].Contains(start))
            {
                return new List<string> { keys[start], keys[start] };
            }

            // BFS shortest non-trivial path from start back to start inside SCC.
            var parent = new Dictionary<int, int>();
            var queue = new Queue<int>();
            foreach (int d in dependents[start].Where(memberSet.Contains).OrderBy(i => keys[i], StringComparer.Ordinal))
            {
                if (d == start) continue;
                if (!parent.ContainsKey(d))
                {
                    parent[d] = start;
                    queue.Enqueue(d);
                }
            }

            int hitPrev = -1;
            while (queue.Count > 0 && hitPrev < 0)
            {
                int curr = queue.Dequeue();
                foreach (int d in dependents[curr].Where(memberSet.Contains).OrderBy(i => keys[i], StringComparer.Ordinal))
                {
                    if (d == start)
                    {
                        hitPrev = curr;
                        break;
                    }
                    if (!parent.ContainsKey(d))
                    {
                        parent[d] = curr;
                        queue.Enqueue(d);
                    }
                }
            }

            if (hitPrev < 0)
            {
                return members.Select(i => keys[i]).OrderBy(k => k, StringComparer.Ordinal).ToList();
            }

            var reversed = new List<int> { start };
            int walk = hitPrev;
            while (walk != start)
            {
                reversed.Add(walk);
                walk = parent[walk];
            }
            reversed.Add(start);
            reversed.Reverse();
            return reversed.Select(i => keys[i]).ToList();
        }

        private static HashSet<string> FilterNodeKeys(
            Dictionary<string, DependencyGraphNode> nodesByKey,
            List<DependencyGraphEdge> edges,
            DependencyGraphFilter filter)
        {
            var kept = new HashSet<string>(nodesByKey.Keys, StringComparer.Ordinal);
            var adjUndirected = new Dictionary<string, List<string>>(StringComparer.Ordinal);
            var adjDownstream = new Dictionary<string, List<string>>(StringComparer.Ordinal);
            foreach (DependencyGraphEdge e in edges)
            {
                AddEdgeList(adjUndirected, e.BlockerKey, e.DependentKey);
                AddEdgeList(adjUndirected, e.DependentKey, e.BlockerKey);
                AddEdgeList(adjDownstream, e.BlockerKey, e.DependentKey);
            }

            // Without search or IncludeIsolatedOpenTickets, only nodes participating in active chains remain.
            bool hasSearch = !string.IsNullOrWhiteSpace(filter.SearchQuery);
            if (!filter.IncludeIsolatedOpenTickets && !hasSearch)
            {
                kept.RemoveWhere(k =>
                    nodesByKey[k].DirectBlockers.Count == 0 && nodesByKey[k].DirectDependents.Count == 0);
            }

            // Project filter.
            if (!string.IsNullOrWhiteSpace(filter.ProjectKey))
            {
                string proj = filter.ProjectKey.Trim();
                var seeds = kept.Where(k => string.Equals(nodesByKey[k].RepoKey, proj, StringComparison.OrdinalIgnoreCase)).ToList();
                var next = new HashSet<string>(seeds, StringComparer.Ordinal);
                if (filter.IncludeConnectedContext)
                {
                    ExpandReachable(seeds, adjUndirected, next, kept);
                }
                kept = next;
            }

            // Search query filter.
            if (hasSearch)
            {
                string q = filter.SearchQuery.Trim();
                var seeds = kept.Where(k => MatchesSearch(nodesByKey[k], q)).ToList();
                var next = new HashSet<string>(seeds, StringComparer.Ordinal);
                if (filter.IncludeConnectedContext)
                {
                    ExpandReachable(seeds, adjUndirected, next, kept);
                }
                kept = next;
            }

            // Only cross-project chains.
            if (filter.OnlyCrossProjectChains)
            {
                var crossSeeds = new HashSet<string>(StringComparer.Ordinal);
                foreach (DependencyGraphEdge e in edges)
                {
                    if (e.IsCrossProject && kept.Contains(e.BlockerKey) && kept.Contains(e.DependentKey))
                    {
                        crossSeeds.Add(e.BlockerKey);
                        crossSeeds.Add(e.DependentKey);
                    }
                }
                var next = new HashSet<string>(crossSeeds, StringComparer.Ordinal);
                ExpandReachable(crossSeeds, adjUndirected, next, kept);
                kept = next;
            }

            // Only held blockers + downstream dependents.
            if (filter.OnlyHeldBlockers)
            {
                var heldSeeds = kept.Where(k => nodesByKey[k].IsHeldBlocker).ToList();
                var next = new HashSet<string>(heldSeeds, StringComparer.Ordinal);
                ExpandReachable(heldSeeds, adjDownstream, next, kept);
                kept = next;
            }

            return kept;
        }

        private static bool MatchesSearch(DependencyGraphNode node, string query)
        {
            if (node.Key.Contains(query, StringComparison.OrdinalIgnoreCase)) return true;
            if (node.TicketId.Contains(query, StringComparison.OrdinalIgnoreCase)) return true;
            if (node.RepoKey.Contains(query, StringComparison.OrdinalIgnoreCase)) return true;
            if (node.Title.Contains(query, StringComparison.OrdinalIgnoreCase)) return true;
            if (node.Status.Contains(query, StringComparison.OrdinalIgnoreCase)) return true;
            if (node.StatusNote.Contains(query, StringComparison.OrdinalIgnoreCase)) return true;
            if (node.HoldReason.Contains(query, StringComparison.OrdinalIgnoreCase)) return true;
            for (int i = 0; i < node.FormerIds.Count; i++)
            {
                if (node.FormerIds[i].Contains(query, StringComparison.OrdinalIgnoreCase)) return true;
            }
            return false;
        }

        private static void ExpandReachable(
            IEnumerable<string> seeds,
            Dictionary<string, List<string>> adj,
            HashSet<string> target,
            HashSet<string> allowed)
        {
            var queue = new Queue<string>(seeds);
            while (queue.Count > 0)
            {
                string curr = queue.Dequeue();
                if (!adj.TryGetValue(curr, out List<string>? nextList)) continue;
                foreach (string next in nextList)
                {
                    if (allowed.Contains(next) && target.Add(next))
                    {
                        queue.Enqueue(next);
                    }
                }
            }
        }

        private static void AddEdgeList(Dictionary<string, List<string>> map, string from, string to)
        {
            if (!map.TryGetValue(from, out List<string>? list))
            {
                list = new List<string>();
                map[from] = list;
            }
            list.Add(to);
        }

        public static bool IsOpenTicket(string? status)
        {
            if (string.IsNullOrWhiteSpace(status)) return true;
            return !string.Equals(status, "Archived", StringComparison.OrdinalIgnoreCase)
                && !ReleaseReadyStatuses.Contains(status);
        }

        public static bool IsBlockerReleased(
            string? blockerStatus,
            string? waitForMode,
            bool blockerHasPublishedShipment,
            (int Done, int Total)? tacticalPhases)
        {
            if (string.Equals(blockerStatus, "Archived", StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
            if (string.IsNullOrWhiteSpace(blockerStatus) || !ReleaseReadyStatuses.Contains(blockerStatus))
            {
                return false;
            }
            if (string.Equals(waitForMode, "implemented", StringComparison.OrdinalIgnoreCase)
                && string.Equals(blockerStatus, "BlockNeedUserTest", StringComparison.Ordinal))
            {
                return false;
            }
            if (string.Equals(waitForMode, "published", StringComparison.OrdinalIgnoreCase)
                && !blockerHasPublishedShipment)
            {
                return false;
            }
            if (tacticalPhases.HasValue && tacticalPhases.Value.Total > 0 && tacticalPhases.Value.Done < tacticalPhases.Value.Total)
            {
                return false;
            }
            return true;
        }

        public static string ComputeHoldReason(
            string repoKey,
            string ticketId,
            IReadOnlyDictionary<string, DependencyGraphRepoInput> reposByKey,
            IReadOnlyList<DependencyGraphQueueHold> queueHolds)
        {
            var reasons = new List<string>();
            if (reposByKey.TryGetValue(repoKey, out DependencyGraphRepoInput? repo))
            {
                if (!repo.Enabled) reasons.Add("project disabled");
                if (repo.RegistryHold) reasons.Add("registry hold");
            }

            foreach (DependencyGraphQueueHold h in queueHolds)
            {
                if (!string.Equals(h.RepoKey, repoKey, StringComparison.Ordinal)) continue;
                if (string.IsNullOrEmpty(h.TicketId))
                {
                    if (!reasons.Contains("project under queue hold")) reasons.Add("project under queue hold");
                }
                else if (string.Equals(h.TicketId, ticketId, StringComparison.Ordinal))
                {
                    if (!reasons.Contains("queue hold")) reasons.Add("queue hold");
                }
            }
            return string.Join(", ", reasons);
        }

        public static string StripFencedCodeBlocks(string? text)
        {
            if (string.IsNullOrEmpty(text)) return string.Empty;
            var sb = new StringBuilder(text.Length);
            bool inFence = false;
            char fenceChar = '\0';
            int fenceLen = 0;

            string[] lines = text.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n');
            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i];
                Match m = FenceLinePattern.Match(line);
                if (m.Success)
                {
                    string marker = m.Groups[1].Value;
                    if (!inFence)
                    {
                        inFence = true;
                        fenceChar = marker[0];
                        fenceLen = marker.Length;
                        continue;
                    }
                    if (marker[0] == fenceChar && marker.Length >= fenceLen)
                    {
                        inFence = false;
                        continue;
                    }
                }
                if (!inFence)
                {
                    sb.Append(line).Append('\n');
                }
            }
            return sb.ToString();
        }

        public static string? ExtractDependsOnValue(string specNoFences)
        {
            if (string.IsNullOrEmpty(specNoFences)) return null;
            Match line = DependsOnPattern.Match(specNoFences);
            if (!line.Success) return null;
            string value = line.Groups["v"].Value;
            if (!string.IsNullOrWhiteSpace(value)) return value;
            Match list = DependsOnListPattern.Match(specNoFences);
            return list.Success ? list.Groups["v"].Value : string.Empty;
        }

        public static string ExtractWaitFor(string specNoFences)
        {
            if (string.IsNullOrEmpty(specNoFences)) return string.Empty;
            Match m = WaitUntilRegex.Match(specNoFences);
            return m.Success ? m.Groups["mode"].Value.ToLowerInvariant() : string.Empty;
        }

        public static IReadOnlyList<(string RepoKey, string TicketId, string SourceToken)> ExtractAllBlockers(
            string selfRepoKey,
            string selfTicketId,
            IReadOnlyList<string>? selfFormerIds,
            string specNoFences,
            string? statusNote,
            Regex localIdRegex)
        {
            var results = new List<(string RepoKey, string TicketId, string SourceToken)>();
            var seen = new HashSet<string>(StringComparer.Ordinal);
            var selfIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { selfTicketId };
            if (selfFormerIds != null)
            {
                foreach (string fid in selfFormerIds)
                {
                    if (!string.IsNullOrWhiteSpace(fid)) selfIds.Add(fid);
                }
            }

            void TryAdd(string repo, string id, string source)
            {
                if (string.IsNullOrWhiteSpace(repo) || string.IsNullOrWhiteSpace(id)) return;
                if (string.Equals(repo, selfRepoKey, StringComparison.OrdinalIgnoreCase) && selfIds.Contains(id)) return;
                string key = MakeKey(repo, id);
                if (seen.Add(key))
                {
                    results.Add((repo, id, source));
                }
            }

            string note = statusNote ?? string.Empty;

            // 1. **Depends on:** line (local ids matching repo id regex + qualified repo:id refs).
            string? dependsOn = ExtractDependsOnValue(specNoFences);
            if (!string.IsNullOrEmpty(dependsOn))
            {
                foreach (Match qm in AnyQualifiedRefRegex.Matches(dependsOn))
                {
                    TryAdd(qm.Groups["k"].Value.ToLowerInvariant(), qm.Groups["i"].Value, "**Depends on:**");
                }
                string strippedDependsOn = AnyQualifiedRefRegex.Replace(dependsOn, " ");
                foreach (Match lm in Regex.Matches(strippedDependsOn, @"\b[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*\b"))
                {
                    if (localIdRegex.IsMatch(lm.Value))
                    {
                        TryAdd(selfRepoKey, lm.Value, "**Depends on:**");
                    }
                }
            }

            // 2. Unqualified Blocker:/Блокер: tokens in ## 10. and statusNote.
            string localTokenText = note;
            Match sec10 = Section10Regex.Match(specNoFences);
            if (sec10.Success)
            {
                localTokenText = sec10.Groups["body"].Value + "\n" + localTokenText;
            }
            foreach (Match tokenMatch in BlockerTokenRegex.Matches(localTokenText))
            {
                foreach (Match item in BlockerOneRegex.Matches(tokenMatch.Groups["list"].Value))
                {
                    string k = item.Groups["k"].Value;
                    string id = item.Groups["i"].Value;
                    if (string.IsNullOrEmpty(k) && localIdRegex.IsMatch(id))
                    {
                        TryAdd(selfRepoKey, id, "Blocker:");
                    }
                }
            }

            // 3. Qualified Blocker:/Блокер: <repo>:<id> tokens across the whole spec (outside fences) and statusNote.
            foreach (string src in new[] { specNoFences, note })
            {
                if (string.IsNullOrEmpty(src)) continue;
                foreach (Match tokenMatch in BlockerTokenRegex.Matches(src))
                {
                    foreach (Match item in BlockerOneRegex.Matches(tokenMatch.Groups["list"].Value))
                    {
                        string k = item.Groups["k"].Value;
                        string id = item.Groups["i"].Value;
                        if (!string.IsNullOrEmpty(k))
                        {
                            TryAdd(k.ToLowerInvariant(), id, "Blocker:");
                        }
                    }
                }
            }

            return results;
        }

        private static string MakeKey(string repoKey, string ticketId) => string.Concat(repoKey, ":", ticketId);

        private static void RegisterAliases(Dictionary<string, Dictionary<string, string>> aliasesByRepo, DependencyGraphTicketInput t)
        {
            if (t.FormerIds == null || t.FormerIds.Count == 0) return;
            if (!aliasesByRepo.TryGetValue(t.RepoKey, out Dictionary<string, string>? map))
            {
                map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                aliasesByRepo[t.RepoKey] = map;
            }
            foreach (string fid in t.FormerIds)
            {
                if (!string.IsNullOrWhiteSpace(fid))
                {
                    map[fid] = t.TicketId;
                }
            }
        }

        private static string ResolveCanonicalId(Dictionary<string, Dictionary<string, string>> aliasesByRepo, string repoKey, string id)
        {
            if (aliasesByRepo.TryGetValue(repoKey, out Dictionary<string, string>? map) && map.TryGetValue(id, out string? canonical))
            {
                return canonical;
            }
            return id;
        }

        private static Regex CompileTicketIdRegex(DependencyGraphRepoInput? repo)
        {
            var cores = new List<string>();
            if (repo != null)
            {
                if (!string.IsNullOrWhiteSpace(repo.TicketIdPattern))
                {
                    cores.Add(StripAnchors(repo.TicketIdPattern));
                }
                foreach (string legacy in repo.LegacyTicketIdPatterns)
                {
                    if (!string.IsNullOrWhiteSpace(legacy))
                    {
                        cores.Add(StripAnchors(legacy));
                    }
                }
            }
            if (cores.Count == 0)
            {
                cores.Add(StripAnchors(DefaultTicketIdPattern));
            }

            string pattern = cores.Count == 1
                ? "^" + cores[0] + "$"
                : "^(?:" + string.Join("|", cores.Distinct(StringComparer.Ordinal).Select(c => "(?:" + c + ")")) + ")$";

            try
            {
                return new Regex(pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
            }
            catch
            {
                return new Regex(DefaultTicketIdPattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
            }
        }

        private static string StripAnchors(string pattern)
        {
            string s = pattern.Trim();
            if (s.StartsWith("^", StringComparison.Ordinal)) s = s.Substring(1);
            if (s.EndsWith("$", StringComparison.Ordinal)) s = s.Substring(0, s.Length - 1);
            return s;
        }

        private static void ReadRegistryRepos(string portfolioRoot, List<DependencyGraphRepoInput> repos)
        {
            string reposPath = Path.Combine(portfolioRoot, "repos.json");
            if (!File.Exists(reposPath))
            {
                reposPath = Path.Combine(portfolioRoot, "registry.json");
            }
            if (!File.Exists(reposPath)) return;

            string json = ReadSharedTextOrEmpty(reposPath);
            if (string.IsNullOrWhiteSpace(json)) return;

            try
            {
                using JsonDocument doc = JsonDocument.Parse(json);
                if (!doc.RootElement.TryGetProperty("repos", out JsonElement reposEl) || reposEl.ValueKind != JsonValueKind.Array)
                {
                    return;
                }
                foreach (JsonElement el in reposEl.EnumerateArray())
                {
                    if (el.ValueKind != JsonValueKind.Object) continue;
                    string key = GetStringProp(el, "key");
                    string path = GetStringProp(el, "path");
                    if (string.IsNullOrWhiteSpace(key)) continue;
                    bool enabled = true;
                    if (el.TryGetProperty("enabled", out JsonElement enEl) && enEl.ValueKind == JsonValueKind.False)
                    {
                        enabled = false;
                    }
                    bool hold = el.TryGetProperty("hold", out JsonElement holdEl) && holdEl.ValueKind == JsonValueKind.True;
                    repos.Add(new DependencyGraphRepoInput
                    {
                        Key = key,
                        Path = path,
                        Enabled = enabled,
                        RegistryHold = hold
                    });
                }
            }
            catch
            {
                // Ignore malformed registry gracefully.
            }
        }

        private static void ReadQueueMetadata(
            string portfolioRoot,
            HashSet<string> pinnedKeys,
            List<DependencyGraphQueueHold> queueHolds)
        {
            string queuePath = Path.Combine(portfolioRoot, "PORTFOLIO_QUEUE.md");
            if (!File.Exists(queuePath)) return;
            string text = ReadSharedTextOrEmpty(queuePath);
            if (string.IsNullOrWhiteSpace(text)) return;

            bool inHold = false;
            string[] lines = text.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n');
            foreach (string rawLine in lines)
            {
                string trimmed = rawLine.Trim();
                if (trimmed.Length == 0) continue;
                if (string.Equals(trimmed, "hold", StringComparison.Ordinal))
                {
                    inHold = true;
                    continue;
                }
                if (trimmed.StartsWith("#", StringComparison.Ordinal)) continue;
                if (QueueHeaderRegex.IsMatch(trimmed)) continue;
                if (long.TryParse(trimmed, out _)) continue;

                int hashIdx = trimmed.IndexOf('#');
                string body = (hashIdx >= 0 ? trimmed.Substring(0, hashIdx) : trimmed).Trim();
                string token = body.Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? string.Empty;
                Match rm = QueueRowRegex.Match(token);
                if (!rm.Success) continue;

                string repo = rm.Groups["repo"].Value;
                string id = rm.Groups["id"].Success ? rm.Groups["id"].Value : string.Empty;
                if (id == "*") id = string.Empty;

                if (inHold)
                {
                    queueHolds.Add(new DependencyGraphQueueHold
                    {
                        RepoKey = repo,
                        TicketId = id.Length > 0 ? id : null
                    });
                }
                else if (id.Length > 0 && PinCommentRegex.IsMatch(rawLine))
                {
                    pinnedKeys.Add(MakeKey(repo, id));
                }
            }
        }

        private static RepoProfilePaths ReadRepoProfile(DependencyGraphRepoInput repo)
        {
            var result = new RepoProfilePaths();
            string profilePath = Path.Combine(repo.Path, ".sza-profile.json");
            if (!File.Exists(profilePath)) return result;

            string json = ReadSharedTextOrEmpty(profilePath);
            if (string.IsNullOrWhiteSpace(json)) return result;

            try
            {
                using JsonDocument doc = JsonDocument.Parse(json);
                JsonElement root = doc.RootElement;
                if (root.TryGetProperty("paths", out JsonElement pathsEl) && pathsEl.ValueKind == JsonValueKind.Object)
                {
                    string specsDir = GetStringProp(pathsEl, "specsDir");
                    string archiveDir = GetStringProp(pathsEl, "specArchiveDir");
                    string journal = GetStringProp(pathsEl, "journal");
                    if (!string.IsNullOrWhiteSpace(specsDir)) result.SpecsDir = specsDir;
                    if (!string.IsNullOrWhiteSpace(archiveDir)) result.ArchiveDir = archiveDir;
                    if (!string.IsNullOrWhiteSpace(journal)) result.JournalPath = journal;
                }
                if (root.TryGetProperty("grammar", out JsonElement gramEl) && gramEl.ValueKind == JsonValueKind.Object)
                {
                    string tid = GetStringProp(gramEl, "ticketIdPattern");
                    if (!string.IsNullOrWhiteSpace(tid)) repo.TicketIdPattern = tid;
                    if (gramEl.TryGetProperty("legacyTicketIdPatterns", out JsonElement legEl) && legEl.ValueKind == JsonValueKind.Array)
                    {
                        var legacy = new List<string>();
                        foreach (JsonElement item in legEl.EnumerateArray())
                        {
                            if (item.ValueKind == JsonValueKind.String)
                            {
                                string s = item.GetString() ?? string.Empty;
                                if (!string.IsNullOrWhiteSpace(s)) legacy.Add(s);
                            }
                        }
                        repo.LegacyTicketIdPatterns = legacy;
                    }
                }
            }
            catch
            {
                // Keep defaults on malformed profile.
            }
            return result;
        }

        private static void ReadLedgerTickets(
            DependencyGraphRepoInput repo,
            RepoProfilePaths profile,
            string ledgerPath,
            HashSet<string> pinnedKeys,
            List<DependencyGraphTicketInput> tickets)
        {
            using var fs = new FileStream(ledgerPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var sr = new StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);

            string? rawLine;
            while ((rawLine = sr.ReadLine()) != null)
            {
                string line = rawLine.Trim();
                if (line.Length == 0) continue;

                try
                {
                    using JsonDocument doc = JsonDocument.Parse(line);
                    JsonElement el = doc.RootElement;
                    if (el.ValueKind != JsonValueKind.Object) continue;
                    string id = GetStringProp(el, "id");
                    if (string.IsNullOrWhiteSpace(id)) continue;

                    string status = GetStringProp(el, "status");
                    string fileRel = GetStringProp(el, "file");
                    string specPath = string.IsNullOrWhiteSpace(fileRel)
                        ? string.Empty
                        : ResolveRepoRelativePath(repo.Path, fileRel);

                    var formerIds = new List<string>();
                    if (el.TryGetProperty("formerIds", out JsonElement fEl) && fEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement item in fEl.EnumerateArray())
                        {
                            if (item.ValueKind == JsonValueKind.String)
                            {
                                string fid = item.GetString() ?? string.Empty;
                                if (!string.IsNullOrWhiteSpace(fid)) formerIds.Add(fid);
                            }
                        }
                    }

                    bool hasPublished = false;
                    if (el.TryGetProperty("shipments", out JsonElement shipEl) && shipEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement s in shipEl.EnumerateArray())
                        {
                            if (s.ValueKind == JsonValueKind.Object && !string.IsNullOrWhiteSpace(GetStringProp(s, "version")))
                            {
                                hasPublished = true;
                                break;
                            }
                        }
                    }

                    string key = MakeKey(repo.Key, id);
                    tickets.Add(new DependencyGraphTicketInput
                    {
                        RepoKey = repo.Key,
                        TicketId = id,
                        Name = GetStringProp(el, "name"),
                        Title = GetStringProp(el, "title"),
                        Status = status,
                        StatusNote = Regex.Replace(GetStringProp(el, "statusNote"), @"\s*[\r\n]+\s*", " ").Trim(),
                        SpecPath = specPath,
                        FormerIds = formerIds,
                        HasPublishedShipment = hasPublished,
                        IsPinned = pinnedKeys.Contains(key)
                    });
                }
                catch
                {
                    // Skip malformed JSONL lines gracefully.
                }
            }

            _ = profile;
        }

        private static (int Done, int Total)? ReadTacticalPhaseCounter(string specPath)
        {
            if (!specPath.EndsWith(".md", StringComparison.OrdinalIgnoreCase)) return null;
            string folder = specPath.Substring(0, specPath.Length - 3);
            string indexPath = Path.Combine(folder, "INDEX.md");
            if (!File.Exists(indexPath)) return null;
            string text = ReadSharedTextOrEmpty(indexPath);
            if (string.IsNullOrWhiteSpace(text)) return null;
            Match m = TacticalPhasesRegex.Match(text);
            if (!m.Success) return null;
            if (int.TryParse(m.Groups["done"].Value, out int done) && int.TryParse(m.Groups["total"].Value, out int total))
            {
                return (done, total);
            }
            return null;
        }

        private static void ParseInboxHeldReasons(string inboxJson, Dictionary<string, string> heldReasons)
        {
            try
            {
                using JsonDocument doc = JsonDocument.Parse(inboxJson);
                JsonElement root = doc.RootElement;
                if (root.TryGetProperty("heldBlockers", out JsonElement hb) && hb.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement item in hb.EnumerateArray())
                    {
                        if (item.ValueKind != JsonValueKind.Object) continue;
                        string pair = GetStringProp(item, "pair");
                        string why = GetStringProp(item, "why");
                        if (!string.IsNullOrWhiteSpace(pair) && !string.IsNullOrWhiteSpace(why))
                        {
                            heldReasons[pair] = why;
                        }
                    }
                }
            }
            catch
            {
                // Ignore malformed optional inbox JSON.
            }
        }

        private static string ReadSharedTextOrEmpty(string path)
        {
            try
            {
                if (!File.Exists(path)) return string.Empty;
                using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                using var sr = new StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
                return sr.ReadToEnd();
            }
            catch
            {
                return string.Empty;
            }
        }

        private static string ResolveRepoRelativePath(string repoPath, string relOrAbs)
        {
            string normalized = relOrAbs.Replace('/', Path.DirectorySeparatorChar);
            return Path.IsPathRooted(normalized) ? Path.GetFullPath(normalized) : Path.GetFullPath(Path.Combine(repoPath, normalized));
        }

        private static string GetStringProp(JsonElement obj, string propName)
        {
            if (obj.TryGetProperty(propName, out JsonElement val) && val.ValueKind == JsonValueKind.String)
            {
                return val.GetString() ?? string.Empty;
            }
            return string.Empty;
        }

        private sealed class RepoProfilePaths
        {
            public string SpecsDir { get; set; } = DefaultSpecsDir;
            public string ArchiveDir { get; set; } = DefaultArchiveDir;
            public string JournalPath { get; set; } = DefaultJournalPath;
        }
    }
}
